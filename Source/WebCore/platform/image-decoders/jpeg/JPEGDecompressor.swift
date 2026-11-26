// Copyright (C) 1991-1998, Thomas G. Lane.
// Modified 2002-2009 by Guido Vollbeding.
// libjpeg-turbo Modifications:
// Copyright (C) 2009-2011, 2014-2016, 2018-2024, D. R. Commander.
// Copyright (C) 2009, 2015, Pierre Ossman for Cendio AB.
// Copyright (C) 2013, MIPS Technologies, Inc., California.
// Copyright (C) 2015, Google, Inc.
// For conditions of distribution and use, see the accompanying README.ijg
// file of libjpeg-turbo.
//
// The libjpeg-turbo 3.1.4.1 decompressor as WebCore's JPEG decoder drives it,
// for sequential (SOF0, SOF1) Huffman-coded files: the marker reader with
// suspension (jdmarker.c, jdinput.c, jdapimin.c), the Huffman decoder
// (jdhuff.c), the coefficient controller in single-pass and buffered-image
// modes (jdcoefct.c), the ISLOW IDCT as libjpeg-turbo's SSE2 kernel computes
// it (jidctint-sse2.asm), the main controller's context rows (jdmainct.c),
// fancy upsampling (jdsample.c) and colour conversion (jdcolor.c,
// jdcolext.c), with the settings every WebCore port uses: JDCT_ISLOW, fancy
// upsampling, block smoothing, JCS_EXT_BGRA or JCS_CMYK output, scale 1/1.
//
// A libjpeg ERREXIT is `JPEGStop.error`, after which the decoder fails; a
// warning changes nothing that WebCore observes, so it is not reported. Every
// read past the bytes received so far is `JPEGStop.suspend`: the source
// manager's fill_input_buffer always returns FALSE.

/// Why a call into the decompressor stopped.
enum JPEGStop: Error {
    /// The bytes received so far end before the call could finish (a libjpeg suspension).
    case suspend
    /// A libjpeg ERREXIT.
    case error(JPEGError)
}

/// The libjpeg error codes the decompressor raises (jerror.h).
enum JPEGError {
    case noSOI, soiDuplicate, sofDuplicate, sofUnsupported, emptyImage, badLength, sosNoSOF
    case badComponentID, badHuffTable, dhtIndex, dqtIndex, unknownMarker, imageTooBig
    case badPrecision, componentCount, badSampling, badMCUSize, eoiExpected, sofNoSOS, noImage
    case noQuantTable, noHuffTable, fractSampleNotImplemented, conversionNotImplemented, badJColorspace
    case dacIndex, dacValue, badProgression, badDCTCoef
    /// JERR_CANT_SUSPEND: the arithmetic decoder reached the end of the bytes received, or a restart marker not yet
    /// received.
    case cantSuspend
    /// JERR_NO_ARITH_TABLE.
    case noArithTable
    /// JERR_ARITH_NOTIMPL: lossless arithmetic coding (SOF11).
    case arithNotImplemented
    /// JERR_BAD_RESTART.
    case badRestart
}

/// J_COLOR_SPACE, the values the decoder can meet.
enum JPEGColorSpace {
    case unknown, grayscale, rgb, yCbCr, cmyk, ycck
}

/// jpeg_component_info.
struct JPEGComponent {
    var componentID = 0
    var componentIndex = 0
    var hSampFactor = 0
    var vSampFactor = 0
    var quantTableNumber = 0
    var dcTableNumber = 0
    var acTableNumber = 0
    var widthInBlocks = 0
    var heightInBlocks = 0
    var downsampledWidth = 0
    var downsampledHeight = 0
    // Per scan (per_scan_setup).
    var mcuWidth = 0
    var mcuHeight = 0
    var mcuBlocks = 0
    var lastColumnWidth = 0
    var lastRowHeight = 0
    /// The quantisation table latched at the component's first scan.
    var quantTable: [UInt16]?
}

/// d_derived_tbl.
struct JPEGDerivedHuffmanTable {
    static let lookahead = 8  // HUFF_LOOKAHEAD
    var maxCode = [Int](repeating: 0, count: 18)
    var valueOffset = [Int](repeating: 0, count: 18)
    var lookup = [Int](repeating: 0, count: 1 << lookahead)
    var values = [UInt8](repeating: 0, count: 256)
}

/// JHUFF_TBL.
struct JPEGHuffmanTable {
    var bits = [UInt8](repeating: 0, count: 17)
    var values = [UInt8](repeating: 0, count: 256)
}

/// A marker saved as jpeg_save_markers(cinfo, marker, 0xFFFF) saves it.
struct JPEGSavedMarker {
    var marker: UInt8
    var data: [UInt8]
}

// @cxx-comment jutils.c: jpeg_natural_order[i] is the natural-order position of the i'th element of zigzag order.
// When reading corrupted data, the Huffman decoders could attempt to reference an entry beyond the end of this
// array (if the decoded zero run length reaches past the end of the block). To prevent wild stores without adding
// an inner-loop test, we put some extra "63"s after the real entries. This will cause the extra coefficient to be
// stored in location 63 of the block, not somewhere random. The worst case would be a run-length of 15, which
// means we need 16 extra entries.
let jpegNaturalOrder: [Int] = [
    0, 1, 8, 16, 9, 2, 3, 10, 17, 24, 32, 25, 18, 11, 4, 5,
    12, 19, 26, 33, 40, 48, 41, 34, 27, 20, 13, 6, 7, 14, 21, 28,
    35, 42, 49, 56, 57, 50, 43, 36, 29, 22, 15, 23, 30, 37, 44, 51,
    58, 59, 52, 45, 38, 31, 39, 46, 53, 60, 61, 54, 47, 55, 62, 63,
    63, 63, 63, 63, 63, 63, 63, 63, 63, 63, 63, 63, 63, 63, 63, 63,
]

// MARK: - The decompressor

/// jpeg_decompress_struct with the modules WebCore's settings select.
///
/// Each call takes the bytes received so far (the whole SharedBuffer) and
/// reads on from where the last call stopped; nothing is copied.
final class JPEGDecompressor {
    static let maxDimension = 65500  // JPEG_MAX_DIMENSION
    static let maxComponents = 10  // MAX_COMPONENTS
    static let maxCompsInScan = 4  // MAX_COMPS_IN_SCAN
    static let maxSampFactor = 4  // MAX_SAMP_FACTOR
    static let maxBlocksInMCU = 10  // D_MAX_BLOCKS_IN_MCU
    static let minGetBits = 57  // MIN_GET_BITS for a 64-bit bit_buf_type

    // MARK: The source

    /// The bytes received so far, for the length of a call.
    private var input: [UInt8] = []
    /// The next byte to read. Past `input.count` when a skip_input_data
    /// reaches past the bytes received (WebCore's m_bytesToSkip).
    private(set) var position = 0

    // MARK: Marker reader state (jpeg_marker_reader)

    private var sawSOI = false
    private var sawSOF = false
    private var nextRestartNumber = 0
    private var discardedBytes = 0
    /// cinfo->unread_marker.
    private var unreadMarker = 0

    // MARK: Header

    private(set) var imageWidth = 0
    private(set) var imageHeight = 0
    private var dataPrecision = 0
    private var progressiveMode = false
    private var arithmeticCode = false
    private var lossless = false
    private(set) var components: [JPEGComponent] = []
    private var quantTables: [[UInt16]?] = [nil, nil, nil, nil]
    private var dcHuffmanTables: [JPEGHuffmanTable?] = [nil, nil, nil, nil]
    private var acHuffmanTables: [JPEGHuffmanTable?] = [nil, nil, nil, nil]
    private var restartInterval = 0
    private var sawJFIFMarker = false
    private var sawAdobeMarker = false
    private var adobeTransform = 0
    private(set) var savedMarkers: [JPEGSavedMarker] = []
    /// Whether jpeg_save_markers(cinfo, JPEG_APP0 + 2, 0xFFFF) was called: WebCore asks for APP2 only when it applies ICC profiles.
    var savesICCMarkers = false
    private(set) var jpegColorSpace = JPEGColorSpace.unknown
    /// out_color_space: JCS_EXT_BGRA (4 bytes, B G R 0xFF) when false, JCS_CMYK when true.
    private(set) var outputCMYK = false

    // MARK: Scan

    private var scanComponents: [Int] = []  // cur_comp_info, as indices into `components`
    private var ss = 0
    private var se = 0
    private var ah = 0
    private var al = 0
    private(set) var inputScanNumber = 0
    private var mcusPerRow = 0
    private var mcuRowsInScan = 0
    private var blocksInMCU = 0
    private var mcuMembership = [Int](repeating: 0, count: 10)

    // MARK: Input controller (jdinput.c)

    private var inHeaders = true
    private(set) var hasMultipleScans = false
    private(set) var eoiReached = false
    /// Whether consume_input is coef->consume_data (in a scan) rather than consume_markers.
    private var inScan = false
    private var maxHSampFactor = 1
    private var maxVSampFactor = 1
    private(set) var totalIMCURows = 0

    // MARK: Huffman decoder (jdhuff.c)

    private var dcDerived: [JPEGDerivedHuffmanTable?] = [nil, nil, nil, nil]
    private var acDerived: [JPEGDerivedHuffmanTable?] = [nil, nil, nil, nil]
    private var getBuffer: UInt64 = 0
    private var bitsLeft = 0
    private var lastDCValue = [Int32](repeating: 0, count: 4)
    private var restartsToGo = 0
    private var insufficientData = false
    /// The progressive decoder's saved EOBRUN (savable_state.EOBRUN).
    private var eobRun = 0
    private var scanDecoder = ScanDecoder.sequential
    /// cinfo->coef_bits: per component, the Al of each coefficient's last scan (-1 not yet seen), then the
    /// same as the scan before.
    private var coefBits: [Int] = []

    // MARK: Arithmetic decoder (jdarith.c)

    /// cinfo->arith_dc_L, arith_dc_U, arith_ac_K: the conditioning values, reset by SOI and set by DAC.
    private var arithDCL = [Int](repeating: 0, count: 16)
    private var arithDCU = [Int](repeating: 1, count: 16)
    private var arithACK = [Int](repeating: 5, count: 16)
    /// The C register (base of the coding interval and input bit buffer), the A register (size of the interval) and
    /// the bit shift counter (-16 initially, 0..7 running, -1 after an error).
    private var arithC = 0
    private var arithA = 0
    private var arithCT = 0
    private var arithLastDCValue = [Int](repeating: 0, count: 4)
    private var arithDCContext = [Int](repeating: 0, count: 4)
    /// The statistics bins: 16 DC tables of 64 at `table * 64`, 16 AC tables of 256 at `1024 + table * 256`, and the
    /// fixed-probability bin last, which starts at state 113 (jinit_arith_decoder's fixed_bin[0]) and never resets.
    private var arithStats: [UInt8] = {
        var stats = [UInt8](repeating: 0, count: 1024 + 16 * 256 + 1)
        stats[1024 + 16 * 256] = 113
        return stats
    }()
    private static let arithFixedBin = 1024 + 16 * 256

    // MARK: Lossless (jdlossls.c, jddiffct.c, jdlhuff.c)

    /// restart_rows_to_go.
    private var restartRowsToGo = 0
    /// Per component, the iMCU row of differences and of undifferenced samples: `vSampFactor` rows of the width
    /// rounded up to the sampling factor.
    private var diffRows: [[Int]] = []
    private var undiffRows: [[Int]] = []
    private var diffRowStride: [Int] = []
    /// Per component, predict_undifference: 0 is the first-row function, 1 to 7 the predictor.
    private var undifferenceMode = [Int](repeating: 0, count: 10)
    /// The multi-scan file's whole-image samples, per component.
    private var wholeSamples: [[UInt8]] = []

    private enum ScanDecoder {
        case sequential, dcFirst, acFirst, dcRefine, acRefine
    }

    // MARK: Coefficient controller (jdcoefct.c)

    private(set) var bufferedImage = false
    private var inputIMCURow = 0
    private var outputIMCURow = 0
    private var mcuCounter = 0
    private var mcuVerticalOffset = 0
    private var mcuRowsPerIMCURow = 0
    private var mcuBuffer = [Int16](repeating: 0, count: 10 * 64)
    /// The whole-image coefficient arrays in buffered-image mode, per component,
    /// block rows and columns padded to the sampling factors.
    private var wholeImage: [[Int16]] = []
    private var wholeImageBlockWidth: [Int] = []
    /// master->last_good_iMCU_row.
    private var lastGoodIMCURow = 0
    /// Whether decompress_smooth_data is this output pass's _decompress_data, and its latched coef_bits
    /// (SAVED_COEFS per component, then the previous scan's).
    private var smoothing = false
    private var coefBitsLatch: [Int] = []

    // MARK: IDCT and sample planes

    /// The ISLOW multiplier tables, per component, as `ISLOW_MULT_TYPE` (short).
    private var multipliers: [[Int16]] = []
    /// Per component, the samples of the iMCU rows decoded in this output pass.
    private var planes: [[UInt8]] = []
    private var planeWidths: [Int] = []
    /// The output pass: the iMCU rows put into the planes, and the rows given out.
    private var decodedIMCURows = 0
    private(set) var outputScanline = 0
    private(set) var outputScanNumber = 0
    private var needContextRows = false
    private var upsampleMethods: [JPEGUpsample] = []
    private var masterInitialized = false

    // MARK: - The source manager

    /// Starts a call over `data`, the bytes received so far.
    func setInput(_ data: [UInt8]) {
        input = data
    }

    /// Ends a call, dropping its reference to the bytes.
    func clearInput() {
        input = []
    }

    // INPUT_BYTE and INPUT_2BYTES over a cursor; INPUT_SYNC is the caller's assignment to `position`.
    private func inputByte(_ cursor: inout Int) throws(JPEGStop) -> Int {
        guard cursor >= 0, cursor < input.count else {
            throw .suspend
        }
        let value = Int(input[cursor])
        cursor += 1
        return value
    }

    private func input2Bytes(_ cursor: inout Int) throws(JPEGStop) -> Int {
        let high = try inputByte(&cursor)
        return high << 8 | (try inputByte(&cursor))
    }

    /// skip_input_data, as WebCore's skipBytes does it: what is not yet received is skipped as it arrives.
    private func skipInputData(_ cursor: Int, _ count: Int) {
        position = cursor + max(count, 0)
    }

    // MARK: - Marker reader (jdmarker.c)

    /// next_marker: skips garbage up to the next marker.
    private func nextMarker() throws(JPEGStop) {
        var cursor = position
        while true {
            var c = try inputByte(&cursor)
            // @cxx-comment Skip any non-FF bytes. This may look a bit inefficient, but it will not occur in a valid
            // file. We sync after each discarded byte so that a suspending data source can discard the byte from
            // its buffer.
            while c != 0xFF {
                discardedBytes += 1
                position = cursor
                c = try inputByte(&cursor)
            }
            // @cxx-comment This loop swallows any duplicate FF bytes. Extra FFs are legal as pad bytes, so don't
            // count them in discarded_bytes. We assume there will not be so many consecutive FF bytes as to
            // overflow a suspending data source's input buffer.
            repeat {
                c = try inputByte(&cursor)
            } while c == 0xFF
            if c != 0 {
                // Found a valid marker.
                unreadMarker = c
                discardedBytes = 0  // JWRN_EXTRANEOUS_DATA when it was not 0.
                position = cursor
                return
            }
            // @cxx-comment Reach here if we found a stuffed-zero data sequence (FF/00). Discard it and loop back
            // to try again.
            discardedBytes += 2
            position = cursor
        }
    }

    /// first_marker: like next_marker, but used to obtain the initial SOI marker.
    private func firstMarker() throws(JPEGStop) {
        var cursor = position
        let c = try inputByte(&cursor)
        let c2 = try inputByte(&cursor)
        if c != 0xFF || c2 != 0xD8 {
            throw .error(.noSOI)
        }
        unreadMarker = c2
        position = cursor
    }

    /// get_soi: process an SOI marker.
    private func getSOI() throws(JPEGStop) {
        if sawSOI {
            throw .error(.soiDuplicate)
        }
        // @cxx-comment Reset all parameters that are defined to be reset by SOI.
        for index in 0..<16 {
            arithDCL[index] = 0
            arithDCU[index] = 1
            arithACK[index] = 5
        }
        restartInterval = 0
        jpegColorSpace = .unknown
        sawJFIFMarker = false
        sawAdobeMarker = false
        adobeTransform = 0
        sawSOI = true
    }

    /// get_sof: process a SOFn marker.
    private func getSOF(progressive: Bool, lossless: Bool, arithmetic: Bool) throws(JPEGStop) {
        if sawSOF {
            throw .error(.sofDuplicate)
        }
        progressiveMode = progressive
        self.lossless = lossless
        arithmeticCode = arithmetic

        var cursor = position
        var length = try input2Bytes(&cursor)
        dataPrecision = try inputByte(&cursor)
        imageHeight = try input2Bytes(&cursor)
        imageWidth = try input2Bytes(&cursor)
        let componentCount = try inputByte(&cursor)
        length -= 8

        if imageHeight <= 0 || imageWidth <= 0 || componentCount <= 0 {
            throw .error(.emptyImage)
        }
        if length != componentCount * 3 {
            throw .error(.badLength)
        }

        var newComponents: [JPEGComponent] = []
        for index in 0..<componentCount {
            var component = JPEGComponent()
            component.componentIndex = index
            component.componentID = try inputByte(&cursor)
            let c = try inputByte(&cursor)
            component.hSampFactor = (c >> 4) & 15
            component.vSampFactor = c & 15
            component.quantTableNumber = try inputByte(&cursor)
            newComponents.append(component)
        }
        components = newComponents
        sawSOF = true
        position = cursor
    }

    /// get_sos: process a SOS marker.
    private func getSOS() throws(JPEGStop) {
        if !sawSOF {
            throw .error(.sosNoSOF)
        }
        var cursor = position
        let length = try input2Bytes(&cursor)
        let n = try inputByte(&cursor)  // Number of components
        if length != n * 2 + 6 || n < 1 || n > Self.maxCompsInScan {
            throw .error(.badLength)
        }

        var current: [Int] = []
        var tables: [(dc: Int, ac: Int)] = []
        for _ in 0..<n {
            let cc = try inputByte(&cursor)
            let c = try inputByte(&cursor)
            var found: Int?
            for index in 0..<min(components.count, Self.maxCompsInScan)
            where cc == components[index].componentID && index >= current.count {
                found = index
                break
            }
            guard let found else {
                throw .error(.badComponentID)
            }
            if current.contains(found) {
                throw .error(.badComponentID)
            }
            current.append(found)
            tables.append((dc: (c >> 4) & 15, ac: c & 15))
        }

        let ss = try inputByte(&cursor)
        // get_sos writes cinfo->Ss as soon as its byte is read, so a header that suspends after it leaves the new
        // scan's Ss in place while the previous scan's data is still being output: decompress_smooth_data reads it
        // to decide how far ahead the input must run.
        self.ss = ss
        let se = try inputByte(&cursor)
        let c = try inputByte(&cursor)

        // The fields are written as the bytes are read; a suspended parse is redone whole, so they are written
        // once it is complete.
        scanComponents = current
        for (index, component) in current.enumerated() {
            components[component].dcTableNumber = tables[index].dc
            components[component].acTableNumber = tables[index].ac
        }
        self.ss = ss
        self.se = se
        ah = (c >> 4) & 15
        al = c & 15

        // @cxx-comment Prepare to scan data & restart markers
        nextRestartNumber = 0
        // @cxx-comment Count another (non-pseudo) SOS marker
        inputScanNumber += 1
        position = cursor
    }

    /// get_dac: process a DAC marker (arithmetic conditioning).
    private func getDAC() throws(JPEGStop) {
        var cursor = position
        var length = try input2Bytes(&cursor) - 2
        while length > 0 {
            let index = try inputByte(&cursor)
            let value = try inputByte(&cursor)
            length -= 2
            if index < 0 || index >= 32 {
                throw .error(.dacIndex)
            }
            if index >= 16 {  // define AC table
                arithACK[index - 16] = value
            } else {  // define DC table
                arithDCL[index] = value & 0x0F
                arithDCU[index] = value >> 4
                if arithDCL[index] > arithDCU[index] {
                    throw .error(.dacValue)
                }
            }
        }
        if length != 0 {
            throw .error(.badLength)
        }
        position = cursor
    }

    /// get_dht: process a DHT marker.
    private func getDHT() throws(JPEGStop) {
        var cursor = position
        var length = try input2Bytes(&cursor) - 2
        while length > 16 {
            var index = try inputByte(&cursor)
            var table = JPEGHuffmanTable()
            var count = 0
            for i in 1...16 {
                table.bits[i] = UInt8(try inputByte(&cursor))
                count += Int(table.bits[i])
            }
            length -= 1 + 16

            // @cxx-comment count must not exceed the size of huffval[] or the remaining marker length
            if count > 256 || count > length {
                throw .error(.badHuffTable)
            }
            for i in 0..<count {
                table.values[i] = UInt8(try inputByte(&cursor))
            }
            length -= count

            if index & 0x10 != 0 {  // AC table definition
                index -= 0x10
                if index < 0 || index >= 4 {
                    throw .error(.dhtIndex)
                }
                acHuffmanTables[index] = table
            } else {  // DC table definition
                if index < 0 || index >= 4 {
                    throw .error(.dhtIndex)
                }
                dcHuffmanTables[index] = table
            }
        }
        if length != 0 {
            throw .error(.badLength)
        }
        position = cursor
    }

    /// get_dqt: process a DQT marker.
    private func getDQT() throws(JPEGStop) {
        var cursor = position
        var length = try input2Bytes(&cursor) - 2
        while length > 0 {
            var n = try inputByte(&cursor)
            let precision = n >> 4
            n &= 0x0F
            if n >= 4 {
                throw .error(.dqtIndex)
            }
            var table = quantTables[n] ?? [UInt16](repeating: 0, count: 64)
            for i in 0..<64 {
                let value = precision != 0 ? try input2Bytes(&cursor) : try inputByte(&cursor)
                table[jpegNaturalOrder[i]] = UInt16(truncatingIfNeeded: value)
            }
            quantTables[n] = table
            length -= 64 + 1
            if precision != 0 {
                length -= 64
            }
        }
        if length != 0 {
            throw .error(.badLength)
        }
        position = cursor
    }

    /// get_dri: process a DRI marker.
    private func getDRI() throws(JPEGStop) {
        var cursor = position
        let length = try input2Bytes(&cursor)
        if length != 4 {
            throw .error(.badLength)
        }
        restartInterval = try input2Bytes(&cursor)
        position = cursor
    }

    /// get_interesting_appn: process an APP0 or APP14 marker without saving it.
    private func getInterestingAPPn(_ marker: Int) throws(JPEGStop) {
        var cursor = position
        var length = try input2Bytes(&cursor) - 2
        // @cxx-comment get the interesting part of the marker data
        let toRead = length >= 14 ? 14 : (length > 0 ? length : 0)
        var data: [UInt8] = []
        for _ in 0..<toRead {
            data.append(UInt8(try inputByte(&cursor)))
        }
        length -= toRead
        if marker == 0xE0 {
            examineAPP0(data)
        } else {
            examineAPP14(data)
        }
        // @cxx-comment skip any remaining data -- could be lots
        position = cursor
        if length > 0 {
            skipInputData(cursor, length)
        }
    }

    /// examine_app0: take appropriate action if it is a JFIF marker.
    private func examineAPP0(_ data: [UInt8]) {
        if data.count >= 14 && data[0] == 0x4A && data[1] == 0x46 && data[2] == 0x49 && data[3] == 0x46
            && data[4] == 0
        {
            // A JFIF major version other than 1 is a warning (JWRN_JFIF_MAJOR).
            sawJFIFMarker = true
        }
    }

    /// examine_app14: take appropriate action if it is an Adobe marker.
    private func examineAPP14(_ data: [UInt8]) {
        if data.count >= 12 && data[0] == 0x41 && data[1] == 0x64 && data[2] == 0x6F && data[3] == 0x62
            && data[4] == 0x65
        {
            sawAdobeMarker = true
            adobeTransform = Int(data[11])
        }
    }

    /// save_marker, with the length limit 0xFFFF (APP1 and APP2).
    private func saveMarker(_ marker: Int) throws(JPEGStop) {
        var cursor = position
        let length = try input2Bytes(&cursor) - 2
        if length < 0 {
            // @cxx-comment deal with bogus length word
            position = cursor
            return
        }
        // The copy resumes where it stopped when it suspends; the bytes are kept, so copying them again is the same.
        guard cursor + length <= input.count else {
            throw .suspend
        }
        savedMarkers.append(JPEGSavedMarker(marker: UInt8(marker), data: Array(input[cursor..<(cursor + length)])))
        position = cursor + length
    }

    /// skip_variable: skip over an unknown or uninteresting variable-length marker.
    private func skipVariable() throws(JPEGStop) {
        var cursor = position
        let length = try input2Bytes(&cursor) - 2
        position = cursor
        if length > 0 {
            skipInputData(cursor, length)
        }
    }

    /// read_markers: read markers until SOS or EOI.
    private enum MarkerResult {
        case reachedSOS
        case reachedEOI
    }

    private func readMarkers() throws(JPEGStop) -> MarkerResult {
        while true {
            // @cxx-comment Collect the marker proper, unless we already did.
            if unreadMarker == 0 {
                if !sawSOI {
                    try firstMarker()
                } else {
                    try nextMarker()
                }
            }
            switch unreadMarker {
            case 0xD8:  // SOI
                try getSOI()
            case 0xC0, 0xC1:  // SOF0 baseline, SOF1 extended sequential, Huffman
                try getSOF(progressive: false, lossless: false, arithmetic: false)
            case 0xC2:  // SOF2 progressive, Huffman
                try getSOF(progressive: true, lossless: false, arithmetic: false)
            case 0xC3:  // SOF3 lossless, Huffman
                try getSOF(progressive: false, lossless: true, arithmetic: false)
            case 0xC9:  // SOF9 extended sequential, arithmetic
                try getSOF(progressive: false, lossless: false, arithmetic: true)
            case 0xCA:  // SOF10 progressive, arithmetic
                try getSOF(progressive: true, lossless: false, arithmetic: true)
            case 0xCB:  // SOF11 lossless, arithmetic
                try getSOF(progressive: false, lossless: true, arithmetic: true)
            // @cxx-comment Currently unsupported SOFn types
            case 0xC5, 0xC6, 0xC7, 0xC8, 0xCD, 0xCE, 0xCF:
                throw .error(.sofUnsupported)
            case 0xDA:  // SOS
                try getSOS()
                unreadMarker = 0
                return .reachedSOS
            case 0xD9:  // EOI
                unreadMarker = 0
                return .reachedEOI
            case 0xCC:  // DAC
                try getDAC()
            case 0xC4:  // DHT
                try getDHT()
            case 0xDB:  // DQT
                try getDQT()
            case 0xDD:  // DRI
                try getDRI()
            case 0xE0, 0xEE:
                try getInterestingAPPn(unreadMarker)
            case 0xE1:
                try saveMarker(unreadMarker)
            case 0xE2:
                if savesICCMarkers {
                    try saveMarker(unreadMarker)
                } else {
                    try skipVariable()
                }
            case 0xE3...0xED, 0xEF, 0xFE:  // Other APPn and COM
                try skipVariable()
            // @cxx-comment these are all parameterless
            case 0xD0...0xD7, 0x01:  // RST0-7, TEM
                break
            case 0xDC:  // @cxx-comment Ignore DNL ... perhaps the wrong thing
                try skipVariable()
            default:  // @cxx-comment must be DHP, EXP, JPGn, or RESn
                throw .error(.unknownMarker)
            }
            // @cxx-comment Successfully processed marker, so reset state variable
            unreadMarker = 0
        }
    }

    /// read_restart_marker.
    private func readRestartMarker() throws(JPEGStop) {
        // @cxx-comment Obtain a marker unless we already did.
        if unreadMarker == 0 {
            try nextMarker()
        }
        if unreadMarker == 0xD0 + nextRestartNumber {
            unreadMarker = 0
        } else {
            // @cxx-comment Uh-oh, the restart markers have been messed up. Let the data source manager
            // determine how to resync.
            try resyncToRestart(nextRestartNumber)
        }
        // @cxx-comment Update next-restart state
        nextRestartNumber = (nextRestartNumber + 1) & 7
    }

    /// jpeg_resync_to_restart, which WebCore installs as the source's resync_to_restart.
    private func resyncToRestart(_ desired: Int) throws(JPEGStop) {
        var marker = unreadMarker
        // Always a warning (JWRN_MUST_RESYNC).
        while true {
            let action: Int
            if marker < 0xC0 {
                action = 2  // invalid marker
            } else if marker < 0xD0 || marker > 0xD7 {
                action = 3  // valid non-restart marker
            } else if marker == 0xD0 + ((desired + 1) & 7) || marker == 0xD0 + ((desired + 2) & 7) {
                action = 3  // one of the next two expected restarts
            } else if marker == 0xD0 + ((desired - 1) & 7) || marker == 0xD0 + ((desired - 2) & 7) {
                action = 2  // a prior restart, so advance
            } else {
                action = 1  // desired restart or too far away
            }
            switch action {
            case 1:
                // @cxx-comment Discard marker and let entropy decoder resume processing.
                unreadMarker = 0
                return
            case 2:
                // @cxx-comment Scan to the next marker, and repeat the decision loop.
                try nextMarker()
                marker = unreadMarker
            default:
                // @cxx-comment Return without advancing past this marker. Entropy decoder will be forced to
                // process an empty segment.
                return
            }
        }
    }

    // MARK: - Input controller (jdinput.c)

    private static func divRoundUp(_ a: Int, _ b: Int) -> Int {
        (a + b - 1) / b
    }

    /// initial_setup: called once, when the first SOS marker is reached.
    private func initialSetup() throws(JPEGStop) {
        // @cxx-comment Make sure image isn't bigger than I can handle
        if imageHeight > Self.maxDimension || imageWidth > Self.maxDimension {
            throw .error(.imageTooBig)
        }
        if lossless {
            if dataPrecision < 2 || dataPrecision > 16 {
                throw .error(.badPrecision)
            }
        } else if dataPrecision != 8 && dataPrecision != 12 {
            throw .error(.badPrecision)
        }
        // @cxx-comment Check that number of components won't exceed internal array sizes
        if components.count > Self.maxComponents {
            throw .error(.componentCount)
        }
        maxHSampFactor = 1
        maxVSampFactor = 1
        for component in components {
            if component.hSampFactor <= 0 || component.hSampFactor > Self.maxSampFactor
                || component.vSampFactor <= 0 || component.vSampFactor > Self.maxSampFactor
            {
                throw .error(.badSampling)
            }
            maxHSampFactor = max(maxHSampFactor, component.hSampFactor)
            maxVSampFactor = max(maxVSampFactor, component.vSampFactor)
        }
        for index in components.indices {
            let h = components[index].hSampFactor
            let v = components[index].vSampFactor
            components[index].widthInBlocks = Self.divRoundUp(imageWidth * h, maxHSampFactor * dataUnit)
            components[index].heightInBlocks = Self.divRoundUp(imageHeight * v, maxVSampFactor * dataUnit)
            components[index].downsampledWidth = Self.divRoundUp(imageWidth * h, maxHSampFactor)
            components[index].downsampledHeight = Self.divRoundUp(imageHeight * v, maxVSampFactor)
        }
        totalIMCURows = Self.divRoundUp(imageHeight, maxVSampFactor * dataUnit)
        // @cxx-comment Decide whether file contains multiple scans
        hasMultipleScans = scanComponents.count < components.count || progressiveMode
    }

    /// The size of a data unit in samples: a block of 8 by 8, or a sample in lossless files.
    private var dataUnit: Int {
        lossless ? 1 : 8
    }

    /// per_scan_setup: do computations that are needed before processing a JPEG scan.
    private func perScanSetup() throws(JPEGStop) {
        if scanComponents.count == 1 {
            // @cxx-comment Noninterleaved (single-component) scan
            let index = scanComponents[0]
            mcusPerRow = components[index].widthInBlocks
            mcuRowsInScan = components[index].heightInBlocks
            components[index].mcuWidth = 1
            components[index].mcuHeight = 1
            components[index].mcuBlocks = 1
            components[index].lastColumnWidth = 1
            let tmp = components[index].heightInBlocks % components[index].vSampFactor
            components[index].lastRowHeight = tmp == 0 ? components[index].vSampFactor : tmp
            blocksInMCU = 1
            mcuMembership[0] = 0
        } else {
            // @cxx-comment Interleaved (multi-component) scan
            mcusPerRow = Self.divRoundUp(imageWidth, maxHSampFactor * dataUnit)
            mcuRowsInScan = Self.divRoundUp(imageHeight, maxVSampFactor * dataUnit)
            blocksInMCU = 0
            for (scanIndex, index) in scanComponents.enumerated() {
                var component = components[index]
                component.mcuWidth = component.hSampFactor
                component.mcuHeight = component.vSampFactor
                component.mcuBlocks = component.mcuWidth * component.mcuHeight
                let tmpWidth = component.widthInBlocks % component.mcuWidth
                component.lastColumnWidth = tmpWidth == 0 ? component.mcuWidth : tmpWidth
                let tmpHeight = component.heightInBlocks % component.mcuHeight
                component.lastRowHeight = tmpHeight == 0 ? component.mcuHeight : tmpHeight
                components[index] = component
                // @cxx-comment Prepare array describing MCU composition
                if blocksInMCU + component.mcuBlocks > Self.maxBlocksInMCU {
                    throw .error(.badMCUSize)
                }
                for _ in 0..<component.mcuBlocks {
                    mcuMembership[blocksInMCU] = scanIndex
                    blocksInMCU += 1
                }
            }
        }
    }

    /// latch_quant_tables: save away a copy of the Q-table referenced by each component present in the current
    /// scan, unless already saved.
    private func latchQuantTables() throws(JPEGStop) {
        for index in scanComponents where components[index].quantTable == nil {
            let number = components[index].quantTableNumber
            guard number >= 0, number < 4, let table = quantTables[number] else {
                throw .error(.noQuantTable)
            }
            components[index].quantTable = table
        }
    }

    /// start_input_pass: initialize the input modules to read a scan of compressed data.
    private func startInputPass() throws(JPEGStop) {
        try perScanSetup()
        if !lossless {
            try latchQuantTables()
        }
        if lossless {
            try startPassLossless()
        } else if arithmeticCode {
            try startPassArithmeticDecoder()
        } else {
            try startPassHuffmanDecoder()
        }
        // start_input_pass of the coefficient controller.
        inputIMCURow = 0
        startIMCURow()
        inScan = true
    }

    /// consume_markers: read JPEG markers before, between, or after compressed-data scans.
    private enum InputResult {
        case reachedSOS, reachedEOI, rowCompleted, scanCompleted
    }

    private func consumeMarkers() throws(JPEGStop) -> InputResult {
        // @cxx-comment After hitting EOI, read no further
        if eoiReached {
            return .reachedEOI
        }
        switch try readMarkers() {
        case .reachedSOS:
            if inHeaders {
                // @cxx-comment 1st SOS
                try initialSetup()
                inHeaders = false
                // @cxx-comment Note: start_input_pass must be called by jdmaster.c before any more input can be
                // consumed. jdapimin.c is responsible for enforcing this sequencing.
            } else {
                // @cxx-comment 2nd or later SOS marker
                if !hasMultipleScans {
                    throw .error(.eoiExpected)
                }
                try startInputPass()
            }
            return .reachedSOS
        case .reachedEOI:
            eoiReached = true
            if inHeaders {
                // @cxx-comment Tables-only datastream, apparently
                if sawSOF {
                    throw .error(.sofNoSOS)
                }
            } else if outputScanNumber > inputScanNumber {
                // @cxx-comment Prevent infinite loop in coef ctlr's decompress_data routine if user set
                // output_scan_number larger than number of scans.
                outputScanNumber = inputScanNumber
            }
            return .reachedEOI
        }
    }

    /// inputctl->consume_input.
    private func consumeInput() throws(JPEGStop) -> InputResult {
        inScan ? try consumeData() : try consumeMarkers()
    }

    // MARK: - The application interface (jdapimin.c, jdapistd.c)

    /// jpeg_read_header(cinfo, TRUE): returns when the first SOS has been read; throws `.suspend` otherwise.
    func readHeader() throws(JPEGStop) {
        switch try consumeMarkers() {
        case .reachedSOS:
            defaultDecompressParameters()
        case .reachedEOI:
            // require_image is TRUE.
            throw .error(.noImage)
        case .rowCompleted, .scanCompleted:
            break
        }
    }

    /// default_decompress_parms, then the out_color_space WebCore chooses; `false` for a colour space WebCore
    /// fails.
    private func defaultDecompressParameters() {
        switch components.count {
        case 1:
            jpegColorSpace = .grayscale
        case 3:
            if sawJFIFMarker {
                jpegColorSpace = .yCbCr  // JFIF implies YCbCr
            } else if sawAdobeMarker {
                // Another transform is a warning (JWRN_ADOBE_XFORM), and YCbCr is assumed.
                jpegColorSpace = adobeTransform == 0 ? .rgb : .yCbCr
            } else {
                let cid0 = components[0].componentID
                let cid1 = components[1].componentID
                let cid2 = components[2].componentID
                if cid0 == 1 && cid1 == 2 && cid2 == 3 {
                    jpegColorSpace = lossless ? .rgb : .yCbCr  // assume RGB w/out marker, or JFIF
                } else if cid0 == 82 && cid1 == 71 && cid2 == 66 {
                    jpegColorSpace = .rgb  // ASCII 'R', 'G', 'B'
                } else {
                    jpegColorSpace = lossless ? .rgb : .yCbCr
                }
            }
        case 4:
            if sawAdobeMarker {
                // Another transform is a warning (JWRN_ADOBE_XFORM), and YCCK is assumed.
                jpegColorSpace = adobeTransform == 0 ? .cmyk : .ycck
            } else {
                jpegColorSpace = .cmyk
            }
        default:
            jpegColorSpace = .unknown
        }
        outputCMYK = jpegColorSpace == .cmyk || jpegColorSpace == .ycck
        // @cxx-comment Decide whether file contains multiple scans; WebCore then sets buffered_image to
        // jpeg_has_multiple_scans.
        bufferedImage = hasMultipleScans
    }

    /// jinit_master_decompress's master_selection, for WebCore's settings.
    private func masterSelection() throws(JPEGStop) {
        // jinit_color_deconverter: the component count must agree with the colour space.
        switch jpegColorSpace {
        case .grayscale:
            if components.count != 1 {
                throw .error(.badJColorspace)
            }
        case .rgb, .yCbCr:
            if components.count != 3 {
                throw .error(.badJColorspace)
            }
        case .cmyk, .ycck:
            if components.count != 4 {
                throw .error(.badJColorspace)
            }
        case .unknown:
            throw .error(.conversionNotImplemented)
        }
        if lossless {
            // @cxx-comment NOTE: We do not allow any lossy color conversion algorithms in lossless mode. Only RGB
            // to BGRA and CMYK to CMYK convert; the 8-bit API takes lossless precisions 2 to 8.
            if outputCMYK ? jpegColorSpace != .cmyk : jpegColorSpace != .rgb {
                throw .error(.conversionNotImplemented)
            }
            if dataPrecision > 8 {
                throw .error(.badPrecision)
            }
        }
        // jinit_upsampler.
        try selectUpsamplers()
        if lossless {
            // jinit_lossless_decompressor, jinit_lhuff_decoder and jinit_d_diff_controller: lossless arithmetic
            // coding is not implemented.
            if arithmeticCode {
                throw .error(.arithNotImplemented)
            }
            diffRowStride = components.map { Self.divRoundUp($0.widthInBlocks, $0.hSampFactor) * $0.hSampFactor }
            diffRows = components.indices.map {
                [Int](repeating: 0, count: components[$0].vSampFactor * diffRowStride[$0])
            }
            undiffRows = diffRows
            if bufferedImage {
                wholeSamples = components.map {
                    [UInt8](repeating: 0, count: $0.widthInBlocks * totalIMCURows * $0.vSampFactor)
                }
            }
        } else if arithmeticCode {
            // jinit_arith_decoder: the progression status starts at -1.
            if progressiveMode {
                coefBits = [Int](repeating: -1, count: components.count * 2 * 64)
            }
        } else if progressiveMode {
            // jinit_phuff_decoder: no standard tables, and the progression status starts at -1.
            coefBits = [Int](repeating: -1, count: components.count * 2 * 64)
        } else {
            // jinit_huff_decoder: the motion-JPEG rule.
            standardHuffmanTables()
        }
        // jinit_d_coef_controller.
        if bufferedImage && !lossless {
            wholeImage = []
            wholeImageBlockWidth = []
            for component in components {
                let width = Self.divRoundUp(component.widthInBlocks, component.hSampFactor) * component.hSampFactor
                let height = Self.divRoundUp(component.heightInBlocks, component.vSampFactor) * component.vSampFactor
                wholeImage.append([Int16](repeating: 0, count: width * height * 64))
                wholeImageBlockWidth.append(width)
            }
        }
        // jinit_inverse_dct: the multiplier tables start zeroed.
        multipliers = [[Int16]](repeating: [Int16](repeating: 0, count: 64), count: components.count)
        planes = components.map { component in
            [UInt8](
                repeating: 0, count: component.widthInBlocks * dataUnit * totalIMCURows * component.vSampFactor * dataUnit)
        }
        planeWidths = components.map { $0.widthInBlocks * dataUnit }
        // @cxx-comment Initialize input side of decompressor to consume first scan.
        try startInputPass()
        masterInitialized = true
    }

    /// std_huff_tables: set the standard Huffman tables for any of tables 0 and 1 not defined.
    private func standardHuffmanTables() {
        func table(_ bits: [UInt8], _ values: [UInt8]) -> JPEGHuffmanTable {
            var table = JPEGHuffmanTable()
            table.bits = bits
            for (index, value) in values.enumerated() {
                table.values[index] = value
            }
            return table
        }
        if dcHuffmanTables[0] == nil {
            dcHuffmanTables[0] = table(JPEGStandardHuffmanTables.bitsDcLuminance, JPEGStandardHuffmanTables.valDcLuminance)
        }
        if acHuffmanTables[0] == nil {
            acHuffmanTables[0] = table(JPEGStandardHuffmanTables.bitsAcLuminance, JPEGStandardHuffmanTables.valAcLuminance)
        }
        if dcHuffmanTables[1] == nil {
            dcHuffmanTables[1] = table(
                JPEGStandardHuffmanTables.bitsDcChrominance, JPEGStandardHuffmanTables.valDcChrominance)
        }
        if acHuffmanTables[1] == nil {
            acHuffmanTables[1] = table(
                JPEGStandardHuffmanTables.bitsAcChrominance, JPEGStandardHuffmanTables.valAcChrominance)
        }
    }

    /// jpeg_start_decompress. In buffered-image mode it only initializes; the output passes are
    /// jpeg_start_output's.
    func startDecompress() throws(JPEGStop) {
        if !masterInitialized {
            try masterSelection()
            if bufferedImage {
                return
            }
        }
        // The single-scan file needs no absorbing pass.
        outputScanNumber = inputScanNumber
        prepareForOutputPass()
    }

    /// prepare_for_output_pass: the IDCT multipliers, and the main controller's and upsampler's start_pass.
    private func prepareForOutputPass() {
        for index in components.indices {
            // @cxx-comment ISLOW: multipliers are equal to raw quantization coefficients
            guard let table = components[index].quantTable else {
                continue
            }
            multipliers[index] = table.map { Int16(truncatingIfNeeded: $0) }
        }
        if lossless {
            // @cxx-comment start_pass_lossless is the inverse DCT's start_pass: every output pass sets the
            // undifferencers back to the first-row function, in the middle of an input scan too.
            for index in 0..<undifferenceMode.count {
                undifferenceMode[index] = 0
            }
        }
        // start_output_pass of the coefficient controller: a multi-pass decode chooses its smoothing.
        if bufferedImage {
            smoothing = smoothingOK()
        }
        outputIMCURow = 0
        decodedIMCURows = 0
        outputScanline = 0
    }

    /// jpeg_consume_input, for the progressive loop.
    enum ConsumeStatus {
        case suspended, reachedSOS, reachedEOI, rowCompleted, scanCompleted
    }

    func consumeInputStep() throws(JPEGStop) -> ConsumeStatus {
        do {
            switch try consumeInput() {
            case .reachedSOS:
                return .reachedSOS
            case .reachedEOI:
                return .reachedEOI
            case .rowCompleted:
                return .rowCompleted
            case .scanCompleted:
                return .scanCompleted
            }
        } catch .suspend {
            return .suspended
        }
    }

    /// jpeg_start_output.
    func startOutput(_ scanNumber: Int) {
        var scan = max(scanNumber, 1)
        // @cxx-comment Limit scan number to valid range
        if eoiReached && scan > inputScanNumber {
            scan = inputScanNumber
        }
        outputScanNumber = scan
        prepareForOutputPass()
    }

    /// WebCore's `m_info.output_scanline = 0`, to output the next pass.
    func resetOutputScanline() {
        outputScanline = 0
    }

    /// jpeg_finish_output: read markers until the next scan starts or EOI; throws `.suspend` otherwise.
    func finishOutput() throws(JPEGStop) {
        while inputScanNumber <= outputScanNumber && !eoiReached {
            _ = try consumeInput()
        }
    }

    /// jpeg_finish_decompress, after every row: reads to EOI; throws `.suspend` until it arrives.
    func finishDecompress() throws(JPEGStop) {
        while !eoiReached {
            _ = try consumeInput()
        }
    }

    // MARK: - Huffman decoder (jdhuff.c)

    /// start_pass_huff_decoder: initialize for a Huffman-compressed scan.
    private func startPassHuffmanDecoder() throws(JPEGStop) {
        if progressiveMode {
            try startPassProgressiveDecoder()
            return
        }
        scanDecoder = .sequential
        // Ss != 0, Se != 63, Ah != 0 or Al != 0 is a warning (JWRN_NOT_SEQUENTIAL).
        for (scanIndex, index) in scanComponents.enumerated() {
            let component = components[index]
            dcDerived[component.dcTableNumber & 3] = try makeDerivedTable(isDC: true, component.dcTableNumber)
            acDerived[component.acTableNumber & 3] = try makeDerivedTable(isDC: false, component.acTableNumber)
            lastDCValue[scanIndex] = 0
        }
        // @cxx-comment Initialize bitread state variables
        bitsLeft = 0
        getBuffer = 0
        insufficientData = false
        // @cxx-comment Initialize restart counter
        restartsToGo = restartInterval
    }

    /// jpeg_make_d_derived_tbl: compute the derived values for a Huffman table.
    private func makeDerivedTable(isDC: Bool, _ number: Int) throws(JPEGStop) -> JPEGDerivedHuffmanTable {
        guard number >= 0, number < 4, let table = isDC ? dcHuffmanTables[number] : acHuffmanTables[number] else {
            throw .error(.noHuffTable)
        }
        var derived = JPEGDerivedHuffmanTable()
        derived.values = table.values

        // @cxx-comment Figure C.1: make table of Huffman code length for each symbol
        var huffSize = [Int](repeating: 0, count: 257)
        var p = 0
        for l in 1...16 {
            let count = Int(table.bits[l])
            if p + count > 256 {
                throw .error(.badHuffTable)
            }
            for _ in 0..<count {
                huffSize[p] = l
                p += 1
            }
        }
        huffSize[p] = 0
        let symbolCount = p

        // @cxx-comment Figure C.2: generate the codes themselves. We also validate that the counts represent a
        // legal Huffman code tree.
        var huffCode = [Int](repeating: 0, count: 257)
        var code = 0
        var si = huffSize[0]
        p = 0
        while huffSize[p] != 0 {
            while huffSize[p] == si {
                huffCode[p] = code
                p += 1
                code += 1
            }
            // @cxx-comment code is now 1 more than the last code used for codelength si; but it must still fit
            // in si bits, since no code is allowed to be all ones.
            if code >= 1 << si {
                throw .error(.badHuffTable)
            }
            code <<= 1
            si += 1
        }

        // @cxx-comment Figure F.15: generate decoding tables for bit-sequential decoding
        p = 0
        for l in 1...16 {
            if table.bits[l] != 0 {
                derived.valueOffset[l] = p - huffCode[p]
                p += Int(table.bits[l])
                derived.maxCode[l] = huffCode[p - 1]
            } else {
                derived.maxCode[l] = -1
            }
        }
        derived.valueOffset[17] = 0
        derived.maxCode[17] = 0xFFFFF  // ensures jpeg_huff_decode terminates

        // @cxx-comment Compute lookahead tables to speed up decoding. First we set all the table entries to 0,
        // indicating "too long"; then we iterate through the Huffman codes that are short enough and fill in all
        // the entries that correspond to bit sequences starting with that code.
        let lookahead = JPEGDerivedHuffmanTable.lookahead
        for i in 0..<(1 << lookahead) {
            derived.lookup[i] = (lookahead + 1) << lookahead
        }
        p = 0
        for l in 1...lookahead {
            for _ in 0..<Int(table.bits[l]) {
                var lookBits = huffCode[p] << (lookahead - l)
                for _ in 0..<(1 << (lookahead - l)) {
                    derived.lookup[lookBits] = l << lookahead | Int(table.values[p])
                    lookBits += 1
                }
                p += 1
            }
        }

        // @cxx-comment Validate symbols as being reasonable. For AC tables, we make no check, but accept all
        // byte values 0..255. For DC tables, we require the symbols to be in range 0..15 (0..16 for lossless).
        if isDC {
            for i in 0..<symbolCount where Int(table.values[i]) > (lossless ? 16 : 15) {
                throw .error(.badHuffTable)
            }
        }
        return derived
    }

    /// jpeg_fill_bit_buffer: load up the bit buffer to a depth of at least `nbits`.
    private func fillBitBuffer(_ cursor: inout Int, _ buffer: inout UInt64, _ bits: inout Int, _ nbits: Int)
        throws(JPEGStop)
    {
        if unreadMarker == 0 {
            // @cxx-comment cannot advance past a marker
            while bits < Self.minGetBits {
                var c = try inputByte(&cursor)
                // @cxx-comment If it's 0xFF, check and discard stuffed zero byte
                if c == 0xFF {
                    // @cxx-comment Loop here to discard any padding FF's on terminating marker, so that we can
                    // save a valid unread_marker value.
                    repeat {
                        c = try inputByte(&cursor)
                    } while c == 0xFF
                    if c == 0 {
                        // @cxx-comment Found FF/00, which represents an FF data byte
                        c = 0xFF
                    } else {
                        // @cxx-comment Oops, it's actually a marker indicating end of compressed data. Save the
                        // marker code for later use.
                        unreadMarker = c
                        noMoreBytes(&buffer, &bits, nbits)
                        return
                    }
                }
                // @cxx-comment OK, load c into get_buffer
                buffer = buffer &<< 8 | UInt64(c)
                bits += 8
            }
        } else {
            noMoreBytes(&buffer, &bits, nbits)
        }
    }

    /// jpeg_fill_bit_buffer's no_more_bytes: past a marker, zeros are inserted, with one warning
    /// (JWRN_HIT_MARKER) per segment.
    private func noMoreBytes(_ buffer: inout UInt64, _ bits: inout Int, _ nbits: Int) {
        // @cxx-comment We get here if we've read the marker that terminates the compressed data segment. There
        // should be enough bits in the buffer register to satisfy the request; if so, no problem.
        if nbits > bits {
            insufficientData = true
            buffer = buffer &<< UInt64(Self.minGetBits - bits)
            bits = Self.minGetBits
        }
    }

    /// The MCU decode's bit-reading state (BITREAD_STATE_VARS).
    private struct BitState {
        var cursor: Int
        var buffer: UInt64
        var bits: Int
    }

    private func checkBitBuffer(_ state: inout BitState, _ nbits: Int) throws(JPEGStop) {
        if state.bits < nbits {
            try fillBitBuffer(&state.cursor, &state.buffer, &state.bits, nbits)
        }
    }

    private func getBits(_ state: inout BitState, _ nbits: Int) -> Int {
        state.bits -= nbits
        return Int(truncatingIfNeeded: state.buffer >> UInt64(state.bits)) & ((1 << nbits) - 1)
    }

    /// HUFF_DECODE, with jpeg_huff_decode as its slow path.
    private func huffDecode(_ state: inout BitState, _ table: borrowing JPEGDerivedHuffmanTable) throws(JPEGStop) -> Int {
        let lookahead = JPEGDerivedHuffmanTable.lookahead
        var nb = 0
        var useSlow = false
        if state.bits < lookahead {
            try fillBitBuffer(&state.cursor, &state.buffer, &state.bits, 0)
            if state.bits < lookahead {
                nb = 1
                useSlow = true
            }
        }
        if !useSlow {
            let look = Int(truncatingIfNeeded: state.buffer >> UInt64(state.bits - lookahead)) & ((1 << lookahead) - 1)
            nb = table.lookup[look] >> lookahead
            if nb <= lookahead {
                state.bits -= nb
                return table.lookup[look] & ((1 << lookahead) - 1)
            }
        }
        // jpeg_huff_decode: out-of-line case for Huffman code fetching.
        var l = nb
        try checkBitBuffer(&state, l)
        var code = getBits(&state, l)
        // @cxx-comment Collect the rest of the Huffman code one bit at a time. This is per Figure F.16.
        while code > table.maxCode[l] {
            code <<= 1
            try checkBitBuffer(&state, 1)
            code |= getBits(&state, 1)
            l += 1
        }
        // @cxx-comment With garbage input we may reach the sentinel value l = 17.
        if l > 16 {
            // JWRN_HUFF_BAD_CODE; fake a zero as the safest result.
            return 0
        }
        return Int(table.values[(code + table.valueOffset[l]) & 0xFF])
    }

    /// HUFF_EXTEND.
    private static func huffExtend(_ x: Int, _ s: Int) -> Int {
        x < 1 << (s - 1) ? x + ((-1 << s) + 1) : x
    }

    /// process_restart: check for a restart marker and resynchronize decoder.
    private func processRestart() throws(JPEGStop) {
        // @cxx-comment Throw away any unused bits remaining in bit buffer; include any full bytes in next_marker's
        // count of discarded bytes
        discardedBytes += bitsLeft / 8
        bitsLeft = 0
        // @cxx-comment Advance past the RSTn marker
        try readRestartMarker()
        // @cxx-comment Re-initialize DC predictions to 0
        for index in 0..<scanComponents.count {
            lastDCValue[index] = 0
        }
        // @cxx-comment Re-init EOB run count, too
        eobRun = 0
        // @cxx-comment Reset restart counter
        restartsToGo = restartInterval
        // @cxx-comment Reset out-of-data flag, unless read_restart_marker left us smack up against a marker. In
        // that case we will end up treating the next data segment as empty, and we can avoid producing bogus
        // output pixels by leaving the flag set.
        if unreadMarker == 0 {
            insufficientData = false
        }
    }

    /// BUFSIZE of jdhuff.c.
    private static let fastBufferSize = 64 * 8

    /// decode_mcu_fast: false when the MCU reached a marker, in which case nothing but coefficients changed.
    private func decodeMCUFast(_ blocks: inout [Int16], _ blockOffsets: [Int]) -> Bool {
        let lookahead = JPEGDerivedHuffmanTable.lookahead
        var cursor = position
        var buffer = getBuffer
        var bits = bitsLeft
        var sawMarker = false
        var dc = lastDCValue
        let count = input.count

        // FILL_BIT_BUFFER_FAST with GET_BYTE: six bytes when 16 bits or fewer are left.
        func fill() {
            if bits <= 16 {
                for _ in 0..<6 {
                    let c0 = cursor < count ? Int(input[cursor]) : 0
                    let c1 = cursor + 1 < count ? Int(input[cursor + 1]) : 0
                    cursor += 1
                    buffer = buffer &<< 8 | UInt64(c0)
                    bits += 8
                    if c0 == 0xFF {
                        cursor += 1
                        if c1 != 0 {
                            sawMarker = true
                            cursor -= 2
                            buffer &= ~0xFF
                        }
                    }
                }
            }
        }
        func getBits(_ n: Int) -> Int {
            bits -= n
            return Int(truncatingIfNeeded: buffer >> UInt64(bits)) & ((1 << n) - 1)
        }
        // HUFF_DECODE_FAST
        func decode(_ table: borrowing JPEGDerivedHuffmanTable) -> Int {
            fill()
            let entry = table.lookup[Int(truncatingIfNeeded: buffer >> UInt64(bits - lookahead)) & ((1 << lookahead) - 1)]
            var nb = entry >> lookahead
            bits -= nb
            var s = entry & ((1 << lookahead) - 1)
            if nb > lookahead {
                s = Int(truncatingIfNeeded: buffer >> UInt64(bits)) & ((1 << nb) - 1)
                while s > table.maxCode[nb] {
                    s <<= 1
                    s |= getBits(1)
                    nb += 1
                }
                s = nb > 16 ? 0 : Int(table.values[(s + table.valueOffset[nb]) & 0xFF])
            }
            return s
        }

        for blkn in 0..<blocksInMCU {
            let scanIndex = mcuMembership[blkn]
            let component = components[scanComponents[scanIndex]]
            let offset = blockOffsets[blkn]
            var s = decode(dcDerived[component.dcTableNumber & 3]!)
            if s != 0 {
                fill()
                s = Self.huffExtend(getBits(s), s)
            }
            let value = Int32(truncatingIfNeeded: s) &+ dc[scanIndex]
            dc[scanIndex] = value
            blocks[offset] = Int16(truncatingIfNeeded: value)

            var k = 1
            while k < 64 {
                s = decode(acDerived[component.acTableNumber & 3]!)
                let r = s >> 4
                s &= 15
                if s != 0 {
                    k += r
                    fill()
                    s = Self.huffExtend(getBits(s), s)
                    blocks[offset + jpegNaturalOrder[k]] = Int16(truncatingIfNeeded: s)
                } else {
                    if r != 15 {
                        break
                    }
                    k += 15
                }
                k += 1
            }
        }
        if sawMarker {
            return false
        }
        position = cursor
        getBuffer = buffer
        bitsLeft = bits
        lastDCValue = dc
        return true
    }

    /// decode_mcu: decode and return one MCU's worth of Huffman-compressed coefficients into `blocks`, the
    /// blocks of the MCU in order, each 64 coefficients at `blockOffsets[blkn]` (zeroed by the caller).
    private func decodeMCU(_ blocks: inout [Int16], _ blockOffsets: [Int]) throws(JPEGStop) {
        if arithmeticCode {
            try decodeArithmeticMCU(&blocks, blockOffsets)
            return
        }
        // @cxx-comment Process restart marker if needed; may have to suspend
        if restartInterval != 0 && restartsToGo == 0 {
            try processRestart()
        }
        // @cxx-comment If we've run out of data, just leave the MCU set to zeroes. This way, we return uniform
        // gray for the remainder of the segment.
        if progressiveMode {
            try decodeProgressiveMCU(&blocks, blockOffsets)
            return
        }
        if !insufficientData {
            // @cxx-comment decode_mcu_fast is used when the MCU cannot need more input than the source holds
            // and no restart interval is set. It decodes the same bits to the same coefficients as
            // decode_mcu_slow, but loads the bit buffer differently, which decides where a suspension falls; an MCU
            // that meets a marker is redone slowly.
            let usesFast = restartInterval == 0 && unreadMarker == 0
                && input.count - position >= Self.fastBufferSize * blocksInMCU
            if usesFast, decodeMCUFast(&blocks, blockOffsets) {
                return
            }
            var state = BitState(cursor: position, buffer: getBuffer, bits: bitsLeft)
            var dc = lastDCValue
            for blkn in 0..<blocksInMCU {
                let scanIndex = mcuMembership[blkn]
                let component = components[scanComponents[scanIndex]]
                let offset = blockOffsets[blkn]
                // @cxx-comment Section F.2.2.1: decode the DC coefficient difference
                var s = try huffDecode(&state, dcDerived[component.dcTableNumber & 3]!)
                if s != 0 {
                    try checkBitBuffer(&state, s)
                    let r = getBits(&state, s)
                    s = Self.huffExtend(r, s)
                }
                // @cxx-comment Convert DC difference to actual value, update last_dc_val
                let value = Int32(truncatingIfNeeded: s) &+ dc[scanIndex]
                dc[scanIndex] = value
                // @cxx-comment Output the DC coefficient
                blocks[offset] = Int16(truncatingIfNeeded: value)

                // @cxx-comment Section F.2.2.2: decode the AC coefficients. Since zeroes are skipped, output area
                // must be cleared beforehand.
                var k = 1
                while k < 64 {
                    s = try huffDecode(&state, acDerived[component.acTableNumber & 3]!)
                    let r = s >> 4
                    s &= 15
                    if s != 0 {
                        k += r
                        try checkBitBuffer(&state, s)
                        let bits = getBits(&state, s)
                        s = Self.huffExtend(bits, s)
                        // @cxx-comment Output coefficient in natural (dezigzagged) order. Note: the extra entries
                        // in jpeg_natural_order[] will save us if k >= DCTSIZE2, which could happen if the data is
                        // corrupted.
                        blocks[offset + jpegNaturalOrder[k]] = Int16(truncatingIfNeeded: s)
                    } else {
                        if r != 15 {
                            break
                        }
                        k += 15
                    }
                    k += 1
                }
            }
            // @cxx-comment Completed MCU, so update state
            position = state.cursor
            getBuffer = state.buffer
            bitsLeft = state.bits
            lastDCValue = dc
        }
        // @cxx-comment Account for restart interval (no-op if not using restarts)
        if restartInterval != 0 {
            restartsToGo -= 1
        }
    }

    // MARK: - Arithmetic decoder (jdarith.c)

    /// start_pass of jdarith.c: initialize for an arithmetic-compressed scan.
    private func startPassArithmeticDecoder() throws(JPEGStop) {
        if progressiveMode {
            try setUpProgressiveScan()
        } else {
            // Ss != 0, Se != 63, Ah != 0 or Al != 0 is a warning (JWRN_NOT_SEQUENTIAL).
            scanDecoder = .sequential
        }
        // @cxx-comment Allocate & initialize requested statistics areas
        for (scanIndex, index) in scanComponents.enumerated() {
            let component = components[index]
            if !progressiveMode || (ss == 0 && ah == 0) {
                let table = component.dcTableNumber
                if table < 0 || table >= 16 {
                    throw .error(.noArithTable)
                }
                for bin in (table * 64)..<(table * 64 + 64) {
                    arithStats[bin] = 0
                }
                // @cxx-comment Initialize DC predictions to 0
                arithLastDCValue[scanIndex] = 0
                arithDCContext[scanIndex] = 0
            }
            if !progressiveMode || ss != 0 {
                let table = component.acTableNumber
                if table < 0 || table >= 16 {
                    throw .error(.noArithTable)
                }
                for bin in (1024 + table * 256)..<(1024 + table * 256 + 256) {
                    arithStats[bin] = 0
                }
            }
        }
        // @cxx-comment Initialize arithmetic decoding variables
        arithC = 0
        arithA = 0
        arithCT = -16  // force reading 2 initial bytes to fill C
        insufficientData = false
        // @cxx-comment Initialize restart counter
        restartsToGo = restartInterval
    }

    /// get_byte: read the next input byte; the arithmetic decoder does not support suspension.
    private func arithmeticByte() throws(JPEGStop) -> Int {
        do {
            return try inputByte(&position)
        } catch {
            throw .error(.cantSuspend)
        }
    }

    /// arith_decode: the core arithmetic decoding routine; `bin` indexes `arithStats`. Returns 0 or 1.
    private func arithmeticDecode(_ bin: Int) throws(JPEGStop) -> Int {
        // @cxx-comment Renormalization & data input per section D.2.6
        while arithA < 0x8000 {
            arithCT -= 1
            if arithCT < 0 {
                // @cxx-comment Need to fetch next data byte
                var data = 0
                if unreadMarker == 0 {
                    data = try arithmeticByte()
                    if data == 0xFF {  // zero stuff or marker code
                        repeat {
                            data = try arithmeticByte()
                        } while data == 0xFF  // swallow extra 0xFF bytes
                        if data == 0 {
                            data = 0xFF  // discard stuffed zero byte
                        } else {
                            // @cxx-comment Different from the Huffman decoder, hitting a marker while processing
                            // the compressed data segment is legal in arithmetic coding. The convention is to
                            // supply zero data then until decoding is complete.
                            unreadMarker = data
                            data = 0
                        }
                    }
                }
                arithC = (arithC &<< 8) | data  // insert data into C register
                arithCT += 8
                if arithCT < 0 {  // need more initial bytes
                    arithCT += 1
                    if arithCT == 0 {
                        // @cxx-comment Got 2 initial bytes -> re-init A and exit loop
                        arithA = 0x8000
                    }
                }
            }
            arithA <<= 1
        }

        // @cxx-comment Fetch values from our compact representation of Table D.2: Qe values and probability
        // estimation state machine
        var sv = Int(arithStats[bin])
        var qe = JPEGArithmeticTable.values[sv & 0x7F]
        let nextLPS = qe & 0xFF  // Next_Index_LPS + Switch_MPS
        qe >>= 8
        let nextMPS = qe & 0xFF  // Next_Index_MPS
        qe >>= 8

        // @cxx-comment Decode & estimation procedures per sections D.2.4 & D.2.5
        var temp = arithA - qe
        arithA = temp
        temp <<= arithCT
        if arithC >= temp {
            arithC -= temp
            // @cxx-comment Conditional LPS (less probable symbol) exchange
            if arithA < qe {
                arithA = qe
                arithStats[bin] = UInt8(truncatingIfNeeded: (sv & 0x80) ^ nextMPS)  // Estimate_after_MPS
            } else {
                arithA = qe
                arithStats[bin] = UInt8(truncatingIfNeeded: (sv & 0x80) ^ nextLPS)  // Estimate_after_LPS
                sv ^= 0x80  // Exchange LPS/MPS
            }
        } else if arithA < 0x8000 {
            // @cxx-comment Conditional MPS (more probable symbol) exchange
            if arithA < qe {
                arithStats[bin] = UInt8(truncatingIfNeeded: (sv & 0x80) ^ nextLPS)  // Estimate_after_LPS
                sv ^= 0x80  // Exchange LPS/MPS
            } else {
                arithStats[bin] = UInt8(truncatingIfNeeded: (sv & 0x80) ^ nextMPS)  // Estimate_after_MPS
            }
        }
        return sv >> 7
    }

    /// process_restart of jdarith.c: advance past the RSTn marker and re-initialize the statistics.
    private func processArithmeticRestart() throws(JPEGStop) {
        do {
            try readRestartMarker()
        } catch .suspend {
            throw .error(.cantSuspend)
        } catch let stop {
            throw stop
        }
        // @cxx-comment Re-initialize statistics areas
        for (scanIndex, index) in scanComponents.enumerated() {
            let component = components[index]
            if !progressiveMode || (ss == 0 && ah == 0) {
                let table = component.dcTableNumber
                for bin in (table * 64)..<(table * 64 + 64) {
                    arithStats[bin] = 0
                }
                // @cxx-comment Reset DC predictions to 0
                arithLastDCValue[scanIndex] = 0
                arithDCContext[scanIndex] = 0
            }
            if !progressiveMode || ss != 0 {
                let table = component.acTableNumber
                for bin in (1024 + table * 256)..<(1024 + table * 256 + 256) {
                    arithStats[bin] = 0
                }
            }
        }
        // @cxx-comment Reset arithmetic decoding variables
        arithC = 0
        arithA = 0
        arithCT = -16
        // @cxx-comment Reset restart counter
        restartsToGo = restartInterval
    }

    /// The DC difference of Figure F.19 for the component at `scanIndex`; `false` when the magnitude overflows
    /// (JWRN_ARITH_BAD_CODE), which ends the decoding of the segment.
    private func decodeArithmeticDC(_ scanIndex: Int, _ table: Int) throws(JPEGStop) -> Bool {
        let base = table * 64
        // @cxx-comment Table F.4: Point to statistics bin S0 for DC coefficient coding
        var bin = base + arithDCContext[scanIndex]
        if try arithmeticDecode(bin) == 0 {
            arithDCContext[scanIndex] = 0
            return true
        }
        // @cxx-comment Figure F.21: Decoding nonzero value v. Figure F.22: Decoding the sign of v
        let sign = try arithmeticDecode(bin + 1)
        bin += 2
        bin += sign
        // @cxx-comment Figure F.23: Decoding the magnitude category of v
        var m = try arithmeticDecode(bin)
        if m != 0 {
            bin = base + 20  // Table F.4: X1 = 20
            while try arithmeticDecode(bin) != 0 {
                m <<= 1
                if m == 0x8000 {
                    arithCT = -1  // magnitude overflow
                    return false
                }
                bin += 1
            }
        }
        // @cxx-comment Section F.1.4.4.1.2: Establish dc_context conditioning category
        if m < ((1 << arithDCL[table]) >> 1) {
            arithDCContext[scanIndex] = 0  // zero diff category
        } else if m > ((1 << arithDCU[table]) >> 1) {
            arithDCContext[scanIndex] = 12 + (sign * 4)  // large diff category
        } else {
            arithDCContext[scanIndex] = 4 + (sign * 4)  // small diff category
        }
        var v = m
        // @cxx-comment Figure F.24: Decoding the magnitude bit pattern of v
        bin += 14
        m >>= 1
        while m != 0 {
            if try arithmeticDecode(bin) != 0 {
                v |= m
            }
            m >>= 1
        }
        v += 1
        if sign != 0 {
            v = -v
        }
        arithLastDCValue[scanIndex] = (arithLastDCValue[scanIndex] + v) & 0xFFFF
        return true
    }

    /// Figure F.20 for the coefficients `first...last` of the block at `offset`, each stored shifted left by
    /// `shift`; `false` after an overflow (JWRN_ARITH_BAD_CODE).
    private func decodeArithmeticAC(
        _ blocks: inout [Int16], _ offset: Int, _ table: Int, first: Int, last: Int, shift: Int
    ) throws(JPEGStop) -> Bool {
        let base = 1024 + table * 256
        var k = first
        while k <= last {
            var bin = base + 3 * (k - 1)
            if try arithmeticDecode(bin) != 0 {
                break  // EOB flag
            }
            while try arithmeticDecode(bin + 1) == 0 {
                bin += 3
                k += 1
                if k > last {
                    arithCT = -1  // spectral overflow
                    return false
                }
            }
            // @cxx-comment Figure F.21: Decoding nonzero value v. Figure F.22: Decoding the sign of v
            let sign = try arithmeticDecode(Self.arithFixedBin)
            bin += 2
            // @cxx-comment Figure F.23: Decoding the magnitude category of v
            var m = try arithmeticDecode(bin)
            if m != 0 {
                if try arithmeticDecode(bin) != 0 {
                    m <<= 1
                    bin = base + (k <= arithACK[table] ? 189 : 217)
                    while try arithmeticDecode(bin) != 0 {
                        m <<= 1
                        if m == 0x8000 {
                            arithCT = -1  // magnitude overflow
                            return false
                        }
                        bin += 1
                    }
                }
            }
            var v = m
            // @cxx-comment Figure F.24: Decoding the magnitude bit pattern of v
            bin += 14
            m >>= 1
            while m != 0 {
                if try arithmeticDecode(bin) != 0 {
                    v |= m
                }
                m >>= 1
            }
            v += 1
            if sign != 0 {
                v = -v
            }
            // @cxx-comment Scale and output coefficient in natural (dezigzagged) order
            blocks[offset + jpegNaturalOrder[k]] = Int16(truncatingIfNeeded: v << shift)
            k += 1
        }
        return true
    }

    /// The decode_mcu routines of jdarith.c: decode one MCU's worth of arithmetic-compressed coefficients into
    /// `blocks` (zeroed by the caller; refinement scans add to what is there). A source that runs out of bytes is an
    /// error: the decoder cannot suspend.
    private func decodeArithmeticMCU(_ blocks: inout [Int16], _ blockOffsets: [Int]) throws(JPEGStop) {
        // @cxx-comment Process restart marker if needed
        if restartInterval != 0 {
            if restartsToGo == 0 {
                try processArithmeticRestart()
            }
            restartsToGo -= 1
        }
        switch scanDecoder {
        case .sequential:
            if arithCT == -1 {
                return  // if error do nothing
            }
            for blkn in 0..<blocksInMCU {
                let scanIndex = mcuMembership[blkn]
                let component = components[scanComponents[scanIndex]]
                guard try decodeArithmeticDC(scanIndex, component.dcTableNumber) else {
                    return
                }
                blocks[blockOffsets[blkn]] = Int16(truncatingIfNeeded: arithLastDCValue[scanIndex])
                guard
                    try decodeArithmeticAC(
                        &blocks, blockOffsets[blkn], component.acTableNumber, first: 1, last: 63, shift: 0)
                else {
                    return
                }
            }
        case .dcFirst:
            if arithCT == -1 {
                return
            }
            for blkn in 0..<blocksInMCU {
                let scanIndex = mcuMembership[blkn]
                let component = components[scanComponents[scanIndex]]
                guard try decodeArithmeticDC(scanIndex, component.dcTableNumber) else {
                    return
                }
                // @cxx-comment Scale and output the DC coefficient
                blocks[blockOffsets[blkn]] = Int16(truncatingIfNeeded: arithLastDCValue[scanIndex] << al)
            }
        case .acFirst:
            if arithCT == -1 {
                return
            }
            // @cxx-comment There is always only one block per MCU
            let component = components[scanComponents[0]]
            _ = try decodeArithmeticAC(
                &blocks, blockOffsets[0], component.acTableNumber, first: ss, last: se, shift: al)
        case .dcRefine:
            // @cxx-comment Use fixed probability estimation. Encoded data is simply the next bit of the
            // two's-complement DC value.
            let p1 = Int16(truncatingIfNeeded: 1 << al)
            for blkn in 0..<blocksInMCU {
                if try arithmeticDecode(Self.arithFixedBin) != 0 {
                    blocks[blockOffsets[blkn]] |= p1
                }
            }
        case .acRefine:
            if arithCT == -1 {
                return
            }
            try decodeArithmeticACRefine(&blocks, blockOffsets[0])
        }
    }

    /// decode_mcu_AC_refine.
    private func decodeArithmeticACRefine(_ blocks: inout [Int16], _ offset: Int) throws(JPEGStop) {
        let component = components[scanComponents[0]]
        let base = 1024 + component.acTableNumber * 256
        let p1 = Int16(truncatingIfNeeded: 1 << al)  // 1 in the bit position being coded
        let m1 = Int16(truncatingIfNeeded: -1 << al)  // -1 in the bit position being coded

        // @cxx-comment Establish EOBx (previous stage end-of-block) index
        var kex = se
        while kex > 0 {
            if blocks[offset + jpegNaturalOrder[kex]] != 0 {
                break
            }
            kex -= 1
        }

        var k = ss
        while k <= se {
            var bin = base + 3 * (k - 1)
            if k > kex {
                if try arithmeticDecode(bin) != 0 {
                    break  // EOB flag
                }
            }
            while true {
                let position = offset + jpegNaturalOrder[k]
                if blocks[position] != 0 {  // previously nonzero coef
                    if try arithmeticDecode(bin + 2) != 0 {
                        if blocks[position] < 0 {
                            blocks[position] = blocks[position] &+ m1
                        } else {
                            blocks[position] = blocks[position] &+ p1
                        }
                    }
                    break
                }
                if try arithmeticDecode(bin + 1) != 0 {  // newly nonzero coef
                    if try arithmeticDecode(Self.arithFixedBin) != 0 {
                        blocks[position] = m1
                    } else {
                        blocks[position] = p1
                    }
                    break
                }
                bin += 3
                k += 1
                if k > se {
                    arithCT = -1  // spectral overflow
                    return
                }
            }
            k += 1
        }
    }

    // MARK: - Lossless (jdlossls.c, jddiffct.c, jdlhuff.c)

    /// start_pass of jdlhuff.c, then start_input_pass of jddiffct.c (with start_pass_lossless): initialize for a
    /// lossless scan.
    private func startPassLossless() throws(JPEGStop) {
        for index in scanComponents {
            let component = components[index]
            dcDerived[component.dcTableNumber & 3] = try makeDerivedTable(isDC: true, component.dcTableNumber)
        }
        // @cxx-comment Initialize bitread state variables
        bitsLeft = 0
        getBuffer = 0
        insufficientData = false

        // @cxx-comment Check that the scan parameters Ss, Se, Ah, Al are OK for lossless JPEG. Ss is the predictor
        // selection value (1 to 7), Se and Ah are not used and should be zero, and Al is the point transform
        // (0 to data precision - 1).
        if ss < 1 || ss > 7 || se != 0 || ah != 0 || al >= dataPrecision {
            throw .error(.badProgression)
        }
        // @cxx-comment Set undifference functions to first row function
        for index in 0..<undifferenceMode.count {
            undifferenceMode[index] = 0
        }
        // @cxx-comment Check that the restart interval is an integer multiple of the number of MCUs in an MCU
        // row.
        if restartInterval % mcusPerRow != 0 {
            throw .error(.badRestart)
        }
        // @cxx-comment Initialize restart counter
        restartRowsToGo = restartInterval / mcusPerRow
    }

    /// decode_mcus of jdlhuff.c for MCU row `row` of the iMCU row: the number of the `count` MCUs from `column`
    /// that were decoded before the source ran out.
    private func decodeLosslessMCUs(row: Int, from column: Int, count: Int) -> Int {
        // @cxx-comment If we've run out of data, zero out the buffers and return. By resetting the undifferencer,
        // the output samples will be CENTERJSAMPLE.
        if insufficientData {
            for index in scanComponents {
                let component = components[index]
                for yIndex in 0..<component.mcuHeight {
                    let start = (row + yIndex) * diffRowStride[index] + column * component.mcuWidth
                    for position in start..<(start + count * component.mcuWidth) {
                        diffRows[index][position] = 0
                    }
                }
            }
            for index in 0..<undifferenceMode.count {
                undifferenceMode[index] = 0
            }
            return count
        }
        var state = BitState(cursor: position, buffer: getBuffer, bits: bitsLeft)
        for mcuNumber in 0..<count {
            let mcuColumn = column + mcuNumber
            do {
                for scanIndex in scanComponents.indices {
                    let index = scanComponents[scanIndex]
                    let component = components[index]
                    let table = dcDerived[component.dcTableNumber & 3]!
                    for yIndex in 0..<component.mcuHeight {
                        var output = (row + yIndex) * diffRowStride[index] + mcuColumn * component.mcuWidth
                        for _ in 0..<component.mcuWidth {
                            // @cxx-comment Section H.2.2: decode the sample difference
                            var s = try huffDecode(&state, table)
                            if s != 0 {
                                if s == 16 {  // special case: always output 32768
                                    s = 32768
                                } else {  // normal case: fetch subsequent bits
                                    try checkBitBuffer(&state, s)
                                    let r = getBits(&state, s)
                                    s = Self.huffExtend(r, s)
                                }
                            }
                            // @cxx-comment Output the sample difference
                            diffRows[index][output] = s
                            output += 1
                        }
                    }
                }
            } catch {
                return mcuNumber
            }
            // @cxx-comment Completed MCU, so update state
            position = state.cursor
            getBuffer = state.buffer
            bitsLeft = state.bits
        }
        return count
    }

    /// The undifferencers of jdlossls.c: the row `row` of the component's differences, undifferenced against the
    /// row `previous` of its samples, into the row `row`.
    private func undifference(_ index: Int, row: Int, previous: Int) {
        let width = components[index].widthInBlocks
        let stride = diffRowStride[index]
        let diffStart = row * stride
        let previousStart = previous * stride
        let start = row * stride
        let mode = undifferenceMode[index]
        if mode == 0 {
            // @cxx-comment The first sample in the row is undifferenced using the special predictor constant
            // x=2^(P-Pt-1). The rest of the samples are undifferenced using the 1-D horizontal predictor (1).
            var ra = (diffRows[index][diffStart] + (1 << (dataPrecision - al - 1))) & 0xFFFF
            undiffRows[index][start] = ra
            for x in 1..<max(width, 1) {
                ra = (diffRows[index][diffStart + x] + ra) & 0xFFFF
                undiffRows[index][start + x] = ra
            }
            // @cxx-comment Now that we have undifferenced the first row, we want to use the undifferencer that
            // corresponds to the predictor specified in the scan header.
            undifferenceMode[index] = ss
            return
        }
        // @cxx-comment The first sample in the row is undifferenced using the vertical predictor (2). The rest of
        // the samples are undifferenced using the predictor specified in the scan header. prev_row and the output
        // may be the same storage, so Rb and Rc are buffered before the sample is written.
        var rb = undiffRows[index][previousStart]
        var ra = (diffRows[index][diffStart] + rb) & 0xFFFF
        undiffRows[index][start] = ra
        var rc = 0
        for x in 1..<max(width, 1) {
            rc = rb
            rb = undiffRows[index][previousStart + x]
            let predictor: Int
            switch mode {
            case 1: predictor = ra
            case 2: predictor = rb
            case 3: predictor = rc
            case 4: predictor = ra + rb - rc
            case 5: predictor = ra + ((rb - rc) >> 1)
            case 6: predictor = rb + ((ra - rc) >> 1)
            default: predictor = (ra + rb) >> 1
            }
            ra = (diffRows[index][diffStart + x] + predictor) & 0xFFFF
            undiffRows[index][start + x] = ra
        }
    }

    /// decompress_data of jddiffct.c: decode, undifference and scale one iMCU row, into the planes (a single-scan
    /// file) or the whole-image samples.
    private func decompressLossless() throws(JPEGStop) -> InputResult {
        let lastIMCURow = totalIMCURows - 1
        // @cxx-comment Loop to process as much as one whole iMCU row
        for yOffset in mcuVerticalOffset..<mcuRowsPerIMCURow {
            // @cxx-comment Process restart marker if needed; may have to suspend
            if restartInterval != 0 && restartRowsToGo == 0 {
                try processRestart()
                for index in 0..<undifferenceMode.count {
                    undifferenceMode[index] = 0
                }
                restartRowsToGo = restartInterval / mcusPerRow
            }
            // @cxx-comment Try to fetch an MCU row (or remaining portion of suspended MCU row).
            let column = mcuCounter
            let count = decodeLosslessMCUs(row: yOffset, from: column, count: mcusPerRow - column)
            if count != mcusPerRow - column {
                // @cxx-comment Suspension forced; update state counters and exit
                mcuVerticalOffset = yOffset
                mcuCounter += count
                throw .suspend
            }
            // @cxx-comment Account for restart interval (no-op if not using restarts)
            if restartInterval != 0 {
                restartRowsToGo -= 1
            }
            // @cxx-comment Completed an MCU row, but perhaps not an iMCU row
            mcuCounter = 0
        }

        // @cxx-comment Undifference and scale each scanline of the disassembled MCU row separately. We do not
        // process dummy samples at the end of a scanline or dummy rows at the end of the image.
        for index in scanComponents {
            let component = components[index]
            let rows = inputIMCURow == lastIMCURow ? component.lastRowHeight : component.vSampFactor
            var previous = component.vSampFactor - 1
            for row in 0..<rows {
                undifference(index, row: row, previous: previous)
                let destination = (inputIMCURow * component.vSampFactor + row) * planeWidths[index]
                let source = row * diffRowStride[index]
                for x in 0..<component.widthInBlocks {
                    // @cxx-comment simple_upscale and noscale: the samples are the differences shifted by the point
                    // transform, with no scaling to 8 bits.
                    let sample = UInt8(truncatingIfNeeded: undiffRows[index][source + x] << al)
                    if bufferedImage {
                        wholeSamples[index][destination + x] = sample
                    } else {
                        planes[index][destination + x] = sample
                    }
                }
                previous = row
            }
        }

        // @cxx-comment Completed the iMCU row, advance counters for next one.
        inputIMCURow += 1
        if inputIMCURow < totalIMCURows {
            startIMCURow()
            return .rowCompleted
        }
        // @cxx-comment Completed the scan
        inScan = false
        return .scanCompleted
    }

    /// output_data of jddiffct.c: output one iMCU row from the whole-image samples of a multi-scan file.
    private func outputLosslessData() throws(JPEGStop) {
        let lastIMCURow = totalIMCURows - 1
        // @cxx-comment Force some input to be done if we are getting ahead of the input.
        while inputScanNumber < outputScanNumber
            || (inputScanNumber == outputScanNumber && inputIMCURow <= outputIMCURow)
        {
            if eoiReached {
                break
            }
            _ = try consumeInput()
        }
        // @cxx-comment OK, output from the virtual arrays.
        for index in components.indices {
            let component = components[index]
            var rows = component.vSampFactor
            if outputIMCURow >= lastIMCURow {
                // @cxx-comment NB: can't use last_row_height here; it is input-side-dependent!
                rows = component.heightInBlocks % component.vSampFactor
                if rows == 0 {
                    rows = component.vSampFactor
                }
            }
            for row in 0..<rows {
                let start = (outputIMCURow * component.vSampFactor + row) * planeWidths[index]
                for x in 0..<component.widthInBlocks {
                    planes[index][start + x] = wholeSamples[index][start + x]
                }
            }
        }
        outputIMCURow += 1
    }

    // MARK: - Progressive Huffman decoder (jdphuff.c)

    /// start_pass_phuff_decoder: initialize for a progressive Huffman-compressed scan.
    private func startPassProgressiveDecoder() throws(JPEGStop) {
        try setUpProgressiveScan()
        let isDCBand = ss == 0
        for (scanIndex, index) in scanComponents.enumerated() {
            let component = components[index]
            if isDCBand {
                // @cxx-comment DC refinement needs no table
                if ah == 0 {
                    dcDerived[component.dcTableNumber & 3] = try makeDerivedTable(isDC: true, component.dcTableNumber)
                }
            } else {
                acDerived[component.acTableNumber & 3] = try makeDerivedTable(isDC: false, component.acTableNumber)
            }
            // @cxx-comment Initialize DC predictions to 0
            lastDCValue[scanIndex] = 0
        }
        bitsLeft = 0
        getBuffer = 0
        insufficientData = false
        eobRun = 0
        restartsToGo = restartInterval
    }

    /// The part of the progressive decoders' start_pass that the Huffman and arithmetic ones share: validate the
    /// scan parameters, update the progression status and select the MCU decoding routine.
    private func setUpProgressiveScan() throws(JPEGStop) {
        let isDCBand = ss == 0
        // @cxx-comment Validate scan parameters
        var bad = false
        if isDCBand {
            if se != 0 {
                bad = true
            }
        } else {
            if ss > se || se >= 64 {
                bad = true
            }
            // @cxx-comment AC scans may have only one component
            if scanComponents.count != 1 {
                bad = true
            }
        }
        if ah != 0 {
            // @cxx-comment Successive approximation refinement scan: must have Al = Ah-1.
            if al != ah - 1 {
                bad = true
            }
        }
        if al > 13 {
            bad = true
        }
        if bad {
            throw .error(.badProgression)
        }
        // @cxx-comment Update progression status. Inter-scan inconsistencies are warnings (JWRN_BOGUS_PROGRESSION),
        // which change nothing here.
        let count = components.count
        for index in scanComponents {
            let current = index * 64
            let previous = (index + count) * 64
            for coefficient in min(ss, 1)...max(se, 9) {
                coefBits[previous + coefficient] = inputScanNumber > 1 ? coefBits[current + coefficient] : 0
            }
            for coefficient in ss...se {
                coefBits[current + coefficient] = al
            }
        }
        // @cxx-comment Select MCU decoding routine
        if ah == 0 {
            scanDecoder = isDCBand ? .dcFirst : .acFirst
        } else {
            scanDecoder = isDCBand ? .dcRefine : .acRefine
        }
    }

    /// The four decode_mcu routines of jdphuff.c. Each suspends with the saved state as it was at the start of the
    /// MCU, except for the coefficients it wrote, which the next call writes again.
    private func decodeProgressiveMCU(_ blocks: inout [Int16], _ blockOffsets: [Int]) throws(JPEGStop) {
        // @cxx-comment Process restart marker if needed; may have to suspend
        if restartInterval != 0 && restartsToGo == 0 {
            try processRestart()
        }
        switch scanDecoder {
        case .dcRefine:
            // @cxx-comment Not worth the cycles to check insufficient_data here, since we will not change the data
            // anyway if we read zeroes.
            var state = BitState(cursor: position, buffer: getBuffer, bits: bitsLeft)
            let p1 = Int16(truncatingIfNeeded: 1 << al)
            for blkn in 0..<blocksInMCU {
                // @cxx-comment Encoded data is simply the next bit of the two's-complement DC value
                try checkBitBuffer(&state, 1)
                if getBits(&state, 1) != 0 {
                    blocks[blockOffsets[blkn]] |= p1
                }
            }
            position = state.cursor
            getBuffer = state.buffer
            bitsLeft = state.bits
        case .sequential:
            break
        case .dcFirst, .acFirst, .acRefine:
            // @cxx-comment If we've run out of data, just leave the MCU set to zeroes (the refinement scan leaves
            // it alone). This way, we return uniform gray for the remainder of the segment.
            if !insufficientData {
                switch scanDecoder {
                case .dcFirst:
                    try decodeDCFirst(&blocks, blockOffsets)
                case .acFirst:
                    try decodeACFirst(&blocks, blockOffsets[0])
                default:
                    try decodeACRefine(&blocks, blockOffsets[0])
                }
            }
        }
        // @cxx-comment Account for restart interval (no-op if not using restarts)
        if restartInterval != 0 {
            restartsToGo -= 1
        }
    }

    /// decode_mcu_DC_first.
    private func decodeDCFirst(_ blocks: inout [Int16], _ blockOffsets: [Int]) throws(JPEGStop) {
        var state = BitState(cursor: position, buffer: getBuffer, bits: bitsLeft)
        var dc = lastDCValue
        for blkn in 0..<blocksInMCU {
            let scanIndex = mcuMembership[blkn]
            let component = components[scanComponents[scanIndex]]
            // @cxx-comment Section F.2.2.1: decode the DC coefficient difference
            var s = try huffDecode(&state, dcDerived[component.dcTableNumber & 3]!)
            if s != 0 {
                try checkBitBuffer(&state, s)
                let r = getBits(&state, s)
                s = Self.huffExtend(r, s)
            }
            // @cxx-comment Convert DC difference to actual value, update last_dc_val
            let sum = s + Int(dc[scanIndex])
            if sum > Int(Int32.max) || sum < Int(Int32.min) {
                throw .error(.badDCTCoef)
            }
            dc[scanIndex] = Int32(sum)
            // @cxx-comment Scale and output the coefficient
            blocks[blockOffsets[blkn]] = Int16(truncatingIfNeeded: sum << al)
        }
        // @cxx-comment Completed MCU, so update state
        position = state.cursor
        getBuffer = state.buffer
        bitsLeft = state.bits
        lastDCValue = dc
    }

    /// decode_mcu_AC_first.
    private func decodeACFirst(_ blocks: inout [Int16], _ offset: Int) throws(JPEGStop) {
        var run = eobRun
        if run > 0 {
            // @cxx-comment if it's a band of zeroes, process it now (we do nothing)
            run -= 1
        } else {
            var state = BitState(cursor: position, buffer: getBuffer, bits: bitsLeft)
            let table = acDerived[components[scanComponents[0]].acTableNumber & 3]!
            var k = ss
            while k <= se {
                var s = try huffDecode(&state, table)
                var r = s >> 4
                s &= 15
                if s != 0 {
                    k += r
                    try checkBitBuffer(&state, s)
                    r = getBits(&state, s)
                    s = Self.huffExtend(r, s)
                    // @cxx-comment Scale and output coefficient in natural (dezigzagged) order
                    blocks[offset + jpegNaturalOrder[k]] = Int16(truncatingIfNeeded: s << al)
                } else if r == 15 {
                    // @cxx-comment ZRL: skip 15 zeroes in band
                    k += 15
                } else {
                    // @cxx-comment EOBr, run length is 2^r + appended bits
                    run = 1 << r
                    if r != 0 {
                        try checkBitBuffer(&state, r)
                        r = getBits(&state, r)
                        run += r
                    }
                    // @cxx-comment this band is processed at this moment; force end-of-band
                    run -= 1
                    break
                }
                k += 1
            }
            position = state.cursor
            getBuffer = state.buffer
            bitsLeft = state.bits
        }
        // @cxx-comment Completed MCU, so update state
        eobRun = run
    }

    /// decode_mcu_AC_refine.
    private func decodeACRefine(_ blocks: inout [Int16], _ offset: Int) throws(JPEGStop) {
        var state = BitState(cursor: position, buffer: getBuffer, bits: bitsLeft)
        var run = eobRun
        let table = acDerived[components[scanComponents[0]].acTableNumber & 3]!
        let p1 = 1 << al  // 1 in the bit position being coded
        let m1 = -1 << al  // -1 in the bit position being coded
        // @cxx-comment If we are forced to suspend, we must undo the assignments to any newly nonzero coefficients
        // in the block, because otherwise we'd get confused next time about which coefficients were already
        // nonzero. But we need not undo addition of bits to already-nonzero coefficients; instead, we can test the
        // current bit to see if we already did it.
        var newNonzero: [Int] = []

        /// Appends a correction bit to the coefficient at `position`, which is already nonzero.
        func correct(_ position: Int) throws(JPEGStop) {
            try checkBitBuffer(&state, 1)
            if getBits(&state, 1) != 0 {
                let value = Int(blocks[position])
                // @cxx-comment do nothing if already set it
                if value & p1 == 0 {
                    blocks[position] = Int16(truncatingIfNeeded: value >= 0 ? value + p1 : value + m1)
                }
            }
        }

        do {
            var k = ss
            if run == 0 {
                while k <= se {
                    var s = try huffDecode(&state, table)
                    var r = s >> 4
                    s &= 15
                    if s != 0 {
                        // @cxx-comment A new coefficient size other than 1 is a warning (JWRN_HUFF_BAD_CODE).
                        try checkBitBuffer(&state, 1)
                        s = getBits(&state, 1) != 0 ? p1 : m1
                    } else if r != 15 {
                        // @cxx-comment EOBr, run length is 2^r + appended bits
                        run = 1 << r
                        if r != 0 {
                            try checkBitBuffer(&state, r)
                            r = getBits(&state, r)
                            run += r
                        }
                        // @cxx-comment rest of block is handled by EOB logic
                        break
                    }
                    // @cxx-comment Advance over already-nonzero coefs and r still-zero coefs, appending correction
                    // bits to the nonzeroes.
                    repeat {
                        let position = offset + jpegNaturalOrder[k]
                        if blocks[position] != 0 {
                            try correct(position)
                        } else {
                            r -= 1
                            if r < 0 {
                                // @cxx-comment reached target zero coefficient
                                break
                            }
                        }
                        k += 1
                    } while k <= se
                    if s != 0 {
                        // @cxx-comment Output newly nonzero coefficient, remembering its position in case we have
                        // to suspend
                        let position = offset + jpegNaturalOrder[k]
                        blocks[position] = Int16(truncatingIfNeeded: s)
                        newNonzero.append(position)
                    }
                    k += 1
                }
            }
            if run > 0 {
                // @cxx-comment Scan any remaining coefficient positions after the end-of-band (the last newly
                // nonzero coefficient, if any). Append a correction bit to each already-nonzero coefficient.
                while k <= se {
                    let position = offset + jpegNaturalOrder[k]
                    if blocks[position] != 0 {
                        try correct(position)
                    }
                    k += 1
                }
                // @cxx-comment Count one block completed in EOB run
                run -= 1
            }
        } catch {
            // @cxx-comment Re-zero any output coefficients that we made newly nonzero
            for position in newNonzero.reversed() {
                blocks[position] = 0
            }
            throw error
        }
        // @cxx-comment Completed MCU, so update state
        position = state.cursor
        getBuffer = state.buffer
        bitsLeft = state.bits
        eobRun = run
    }

    // MARK: - Coefficient controller (jdcoefct.c)

    /// start_iMCU_row: reset within-iMCU-row counters for a new row (input side).
    private func startIMCURow() {
        // @cxx-comment In an interleaved scan, an MCU row is the same as an iMCU row. In a noninterleaved scan,
        // an iMCU row has v_samp_factor MCU rows. But at the bottom of the image, process only what's left.
        if scanComponents.count > 1 {
            mcuRowsPerIMCURow = 1
        } else if inputIMCURow < totalIMCURows - 1 {
            mcuRowsPerIMCURow = components[scanComponents[0]].vSampFactor
        } else {
            mcuRowsPerIMCURow = components[scanComponents[0]].lastRowHeight
        }
        mcuCounter = 0
        mcuVerticalOffset = 0
    }

    /// The offsets of the MCU's blocks in `mcuBuffer`.
    private lazy var mcuBufferOffsets: [Int] = (0..<10).map { $0 * 64 }

    /// decompress_onepass: decompress and return some data in the single-pass case. Puts one iMCU row of
    /// samples into the planes.
    private func decompressOnePass() throws(JPEGStop) {
        let lastMCUColumn = mcusPerRow - 1
        let lastIMCURow = totalIMCURows - 1
        // @cxx-comment Loop to process as much as one whole iMCU row
        for yOffset in mcuVerticalOffset..<mcuRowsPerIMCURow {
            for mcuColumn in mcuCounter...lastMCUColumn {
                // @cxx-comment Try to fetch an MCU. Entropy decoder expects buffer to be zeroed.
                for index in 0..<(blocksInMCU * 64) {
                    mcuBuffer[index] = 0
                }
                do {
                    try decodeMCU(&mcuBuffer, mcuBufferOffsets)
                } catch .suspend {
                    // @cxx-comment Suspension forced; update state counters and exit
                    mcuVerticalOffset = yOffset
                    mcuCounter = mcuColumn
                    throw .suspend
                }
                // @cxx-comment Determine where data should go in output_buf and do the IDCT thing. We skip dummy
                // blocks at the right and bottom edges (but blkn gets incremented past them!).
                var blkn = 0
                for index in scanComponents {
                    let component = components[index]
                    let usefulWidth = mcuColumn < lastMCUColumn ? component.mcuWidth : component.lastColumnWidth
                    let startColumn = mcuColumn * component.mcuWidth * 8
                    var outputRow = (inputIMCURow * component.vSampFactor + yOffset) * 8
                    for yIndex in 0..<component.mcuHeight {
                        if inputIMCURow < lastIMCURow || yOffset + yIndex < component.lastRowHeight {
                            var outputColumn = startColumn
                            for xIndex in 0..<usefulWidth {
                                inverseDCT(index, mcuBuffer, (blkn + xIndex) * 64, outputRow, outputColumn)
                                outputColumn += 8
                            }
                        }
                        blkn += component.mcuWidth
                        outputRow += 8
                    }
                }
            }
            // @cxx-comment Completed an MCU row, but perhaps not an iMCU row
            mcuCounter = 0
        }
        // @cxx-comment Completed the iMCU row, advance counters for next one
        outputIMCURow += 1
        inputIMCURow += 1
        if inputIMCURow < totalIMCURows {
            startIMCURow()
            return
        }
        // @cxx-comment Completed the scan
        inScan = false
    }

    /// consume_data: consume input data and store it in the full-image coefficient buffer. We read as much as
    /// one fully interleaved MCU row ("iMCU" row) per call, ie, v_samp_factor block rows for each component in
    /// the scan.
    private func consumeData() throws(JPEGStop) -> InputResult {
        guard bufferedImage else {
            // A single-scan file's data is consumed by its output pass.
            throw .suspend
        }
        if lossless {
            return try decompressLossless()
        }
        // @cxx-comment Loop to process one whole iMCU row
        for yOffset in mcuVerticalOffset..<mcuRowsPerIMCURow {
            for mcuColumn in mcuCounter..<mcusPerRow {
                // @cxx-comment Construct list of pointers to DCT blocks belonging to this MCU
                var offsets: [Int] = []
                for index in scanComponents {
                    let component = components[index]
                    let startColumn = mcuColumn * component.mcuWidth
                    for yIndex in 0..<component.mcuHeight {
                        let blockRow = inputIMCURow * component.vSampFactor + yIndex + yOffset
                        for xIndex in 0..<component.mcuWidth {
                            offsets.append((blockRow * wholeImageBlockWidth[index] + startColumn + xIndex) * 64)
                        }
                    }
                }
                if !insufficientData {
                    lastGoodIMCURow = inputIMCURow
                }
                // @cxx-comment Try to fetch the MCU.
                do {
                    try decodeMCUIntoWholeImage(offsets)
                } catch .suspend {
                    // @cxx-comment Suspension forced; update state counters and exit
                    mcuVerticalOffset = yOffset
                    mcuCounter = mcuColumn
                    throw .suspend
                }
            }
            // @cxx-comment Completed an MCU row, but perhaps not an iMCU row
            mcuCounter = 0
        }
        // @cxx-comment Completed the iMCU row, advance counters for next one
        inputIMCURow += 1
        if inputIMCURow < totalIMCURows {
            startIMCURow()
            return .rowCompleted
        }
        // @cxx-comment Completed the scan
        inScan = false
        return .scanCompleted
    }

    /// decode_mcu over blocks of the whole-image arrays; each block belongs to the component its MCU
    /// membership names.
    private func decodeMCUIntoWholeImage(_ offsets: [Int]) throws(JPEGStop) {
        // The blocks of one MCU can belong to up to four arrays: decode into the MCU buffer from the arrays'
        // current coefficients, then copy back.
        for blkn in 0..<blocksInMCU {
            let index = scanComponents[mcuMembership[blkn]]
            for k in 0..<64 {
                mcuBuffer[blkn * 64 + k] = wholeImage[index][offsets[blkn] + k]
            }
        }
        // The C++ decodes straight into the arrays, so a suspension in the middle of an MCU leaves the blocks it had
        // decoded so far (the MCU is decoded again from its start when more data arrives); copy back on every exit.
        defer {
            for blkn in 0..<blocksInMCU {
                let index = scanComponents[mcuMembership[blkn]]
                for k in 0..<64 {
                    wholeImage[index][offsets[blkn] + k] = mcuBuffer[blkn * 64 + k]
                }
            }
        }
        try decodeMCU(&mcuBuffer, mcuBufferOffsets)
    }

    /// decompress_data: decompress and return some data in the multi-scan case. Always attempts to emit one
    /// fully interleaved MCU row ("iMCU" row).
    private func decompressData() throws(JPEGStop) {
        if smoothing {
            try decompressSmoothData()
            return
        }
        let lastIMCURow = totalIMCURows - 1
        // @cxx-comment Force some input to be done if we are getting ahead of the input.
        while inputScanNumber < outputScanNumber
            || (inputScanNumber == outputScanNumber && inputIMCURow <= outputIMCURow)
        {
            if eoiReached {
                break
            }
            _ = try consumeInput()
        }
        // @cxx-comment OK, output from the virtual arrays.
        for index in components.indices {
            let component = components[index]
            var blockRows = component.vSampFactor
            if outputIMCURow == lastIMCURow {
                blockRows = component.heightInBlocks % component.vSampFactor
                if blockRows == 0 {
                    blockRows = component.vSampFactor
                }
            }
            for blockRow in 0..<blockRows {
                let arrayRow = outputIMCURow * component.vSampFactor + blockRow
                let outputRow = arrayRow * 8
                for blockNumber in 0..<component.widthInBlocks {
                    let offset = (arrayRow * wholeImageBlockWidth[index] + blockNumber) * 64
                    inverseDCT(index, wholeImage[index], offset, outputRow, blockNumber * 8)
                }
            }
        }
        outputIMCURow += 1
    }

    // MARK: - Block smoothing (jdcoefct.c)

    /// SAVED_COEFS: the coef_bits entries kept for smoothing, per component.
    private static let savedCoefficients = 10
    /// Natural-order positions of the first 9 zigzag-order coefficients and the weights of the 25 DC values that
    /// estimate them, DC01 to DC25 (a 5x5 neighbourhood in reading order).
    private static let ac01Smooth = [-1, -1, 0, 1, 1, -3, 13, 0, -13, 3, -3, 38, 0, -38, 3, -3, 13, 0, -13, 3, -1, -1, 0, 1, 1]
    private static let ac01Plain = [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, -7, 50, 0, -50, 7, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0]
    private static let ac10Smooth = [-1, -3, -3, -3, -1, -1, 13, 38, 13, -1, 0, 0, 0, 0, 0, 1, -13, -38, -13, 1, 1, 3, 3, 3, 1]
    private static let ac10Plain = [0, 0, -7, 0, 0, 0, 0, 50, 0, 0, 0, 0, 0, 0, 0, 0, 0, -50, 0, 0, 0, 0, 7, 0, 0]
    private static let ac20Smooth = [0, 0, 1, 0, 0, 0, 2, 7, 2, 0, 0, -5, -14, -5, 0, 0, 2, 7, 2, 0, 0, 0, 1, 0, 0]
    private static let ac20Plain = [0, 0, -1, 0, 0, 0, 0, 13, 0, 0, 0, 0, -24, 0, 0, 0, 0, 13, 0, 0, 0, 0, -1, 0, 0]
    private static let ac11Smooth = [-1, 0, 0, 0, 1, 0, 9, 0, -9, 0, 0, 0, 0, 0, 0, 0, -9, 0, 9, 0, 1, 0, 0, 0, -1]
    private static let ac11Plain = [0, -1, 0, 1, 0, -1, 10, 0, -10, 1, 0, 0, 0, 0, 0, 1, -10, 0, 10, -1, 0, 1, 0, -1, 0]
    private static let ac02Smooth = [0, 0, 0, 0, 0, 0, 2, -5, 2, 0, 1, 7, -14, 7, 1, 0, 2, -5, 2, 0, 0, 0, 0, 0, 0]
    private static let ac02Plain = [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, -1, 13, -24, 13, -1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0]
    private static let ac03Weights = [0, 0, 0, 0, 0, 0, 1, 0, -1, 0, 0, 2, 0, -2, 0, 0, 1, 0, -1, 0, 0, 0, 0, 0, 0]
    private static let ac12Weights = [0, 0, 0, 0, 0, 0, 1, -3, 1, 0, 0, 0, 0, 0, 0, 0, -1, 3, -1, 0, 0, 0, 0, 0, 0]
    private static let ac21Weights = [0, 0, 0, 0, 0, 0, 1, 0, -1, 0, 0, -3, 0, 3, 0, 0, 1, 0, -1, 0, 0, 0, 0, 0, 0]
    private static let ac30Weights = [0, 0, 0, 0, 0, 0, 1, 2, 1, 0, 0, 0, 0, 0, 0, 0, -1, -2, -1, 0, 0, 0, 0, 0, 0]
    private static let dcWeights = [-2, -6, -8, -6, -2, -6, 6, 42, 6, -6, -8, 42, 152, 42, -8, -6, 6, 42, 6, -6, -2, -6, -8, -6, -2]

    /// smoothing_ok: whether block smoothing is applicable and safe, latching the coef_bits the input has reached.
    private func smoothingOK() -> Bool {
        if !progressiveMode || coefBits.isEmpty {
            return false
        }
        let count = components.count
        let saved = Self.savedCoefficients
        if coefBitsLatch.isEmpty {
            coefBitsLatch = [Int](repeating: 0, count: count * 2 * saved)
        }
        var smoothingUseful = false
        for ci in 0..<count {
            // @cxx-comment All components' quantization values must already be latched.
            guard let quant = components[ci].quantTable else {
                return false
            }
            // @cxx-comment Verify DC & first 9 AC quantizers are nonzero to avoid zero-divide.
            for position in [0, 1, 8, 16, 9, 2, 3, 10, 17, 24] where quant[position] == 0 {
                return false
            }
            // @cxx-comment DC values must be at least partly known for all components.
            let current = ci * 64
            let previous = (ci + count) * 64
            if coefBits[current] < 0 {
                return false
            }
            coefBitsLatch[ci * saved] = coefBits[current]
            // @cxx-comment Block smoothing is helpful if some AC coefficients remain inaccurate.
            for coefficient in 1..<saved {
                coefBitsLatch[(ci + count) * saved + coefficient] =
                    inputScanNumber > 1 ? coefBits[previous + coefficient] : -1
                coefBitsLatch[ci * saved + coefficient] = coefBits[current + coefficient]
                if coefBits[current + coefficient] != 0 {
                    smoothingUseful = true
                }
            }
        }
        return smoothingUseful
    }

    /// The estimate of a coefficient from `numerator` (already times Q00) and its quantizer.
    private static func smoothingPrediction(_ quantizer: Int, _ numerator: Int, _ al: Int) -> Int {
        if numerator >= 0 {
            var prediction = ((quantizer << 7) + numerator) / (quantizer << 8)
            if al > 0 && prediction >= 1 << al {
                prediction = (1 << al) - 1
            }
            return prediction
        }
        var prediction = ((quantizer << 7) - numerator) / (quantizer << 8)
        if al > 0 && prediction >= 1 << al {
            prediction = (1 << al) - 1
        }
        return -prediction
    }

    /// decompress_smooth_data: decompress_data with the first 9 AC coefficients (and the DC, when no AC is known)
    /// estimated from the DC values of a block and its 24 neighbours.
    private func decompressSmoothData() throws(JPEGStop) {
        let lastIMCURow = totalIMCURows - 1
        // @cxx-comment Force some input to be done if we are getting ahead of the input.
        while inputScanNumber <= outputScanNumber && !eoiReached {
            if inputScanNumber == outputScanNumber {
                // @cxx-comment If input is working on current scan, we ordinarily want it to have completed the
                // current row. But if input scan is DC, we want it to keep two rows ahead so that next two block
                // rows' DC values are up to date.
                let delta = ss == 0 ? 2 : 0
                if inputIMCURow > outputIMCURow + delta {
                    break
                }
            }
            _ = try consumeInput()
        }
        let saved = Self.savedCoefficients
        let count = components.count
        let row = outputIMCURow
        var workspace = [Int16](repeating: 0, count: 64)
        var d = [Int](repeating: 0, count: 25)
        // @cxx-comment OK, output from the virtual arrays.
        for ci in 0..<count {
            let component = components[ci]
            let vSamp = component.vSampFactor
            // @cxx-comment Count non-dummy DCT block rows in this iMCU row.
            var blockRows = vSamp
            if row >= lastIMCURow {
                // @cxx-comment NB: can't use last_row_height here; it is input-side-dependent!
                blockRows = component.heightInBlocks % vSamp
                if blockRows == 0 {
                    blockRows = vSamp
                }
            }
            // @cxx-comment If the current scan is incomplete, then we use the component-dependent info from the
            // previous scan.
            let bits = row > lastGoodIMCURow ? (ci + count) * saved : ci * saved
            func coefBit(_ index: Int) -> Int {
                coefBitsLatch[bits + index]
            }
            // @cxx-comment We only do DC interpolation if no AC coefficient data is available.
            var changeDC = true
            for index in 1...9 where coefBit(index) != -1 {
                changeDC = false
            }
            let quant = component.quantTable!
            let q00 = Int(quant[0])
            let q01 = Int(quant[1])
            let q10 = Int(quant[8])
            let q20 = Int(quant[16])
            let q11 = Int(quant[9])
            let q02 = Int(quant[2])
            let q03 = changeDC ? Int(quant[3]) : 0
            let q12 = changeDC ? Int(quant[10]) : 0
            let q21 = changeDC ? Int(quant[17]) : 0
            let q30 = changeDC ? Int(quant[24]) : 0
            let width = wholeImageBlockWidth[ci]
            let imageBlockRows = blockRows * totalIMCURows
            func dcValue(_ blockRow: Int, _ column: Int) -> Int {
                Int(wholeImage[ci][(blockRow * width + column) * 64])
            }
            func dot(_ weights: [Int]) -> Int {
                var sum = 0
                for index in 0..<25 {
                    sum += weights[index] * d[index]
                }
                return sum
            }
            // @cxx-comment Loop over all DCT blocks to be processed.
            for blockRow in 0..<blockRows {
                let imageBlockRow = row * blockRows + blockRow
                // The array row of the iMCU row's block row, and of the neighbours the C pointers pick.
                let current = row * vSamp + blockRow
                let previous = imageBlockRow > 0 ? current - 1 : current
                let previousPrevious = imageBlockRow > 1 ? current - 2 : previous
                let next = imageBlockRow < imageBlockRows - 1 ? current + 1 : current
                let nextNext = imageBlockRow < imageBlockRows - 2 ? current + 2 : next
                // @cxx-comment We fetch the surrounding DC values using a sliding-register approach. Initialize
                // all 25 here so as to do the right thing on narrow pics.
                for index in 0..<5 {
                    d[index] = dcValue(previousPrevious, 0)
                    d[5 + index] = dcValue(previous, 0)
                    d[10 + index] = dcValue(current, 0)
                    d[15 + index] = dcValue(next, 0)
                    d[20 + index] = dcValue(nextNext, 0)
                }
                let lastBlockColumn = component.widthInBlocks - 1
                for blockNum in 0...lastBlockColumn {
                    // @cxx-comment Fetch current DCT block into workspace so we can modify it.
                    let offset = (current * width + blockNum) * 64
                    for index in 0..<64 {
                        workspace[index] = wholeImage[ci][offset + index]
                    }
                    // @cxx-comment Update DC values
                    if blockNum == 0 && blockNum < lastBlockColumn {
                        d[3] = dcValue(previousPrevious, 1)
                        d[4] = d[3]
                        d[8] = dcValue(previous, 1)
                        d[9] = d[8]
                        d[13] = dcValue(current, 1)
                        d[14] = d[13]
                        d[18] = dcValue(next, 1)
                        d[19] = d[18]
                        d[23] = dcValue(nextNext, 1)
                        d[24] = d[23]
                    }
                    if blockNum + 1 < lastBlockColumn {
                        d[4] = dcValue(previousPrevious, blockNum + 2)
                        d[9] = dcValue(previous, blockNum + 2)
                        d[14] = dcValue(current, blockNum + 2)
                        d[19] = dcValue(next, blockNum + 2)
                        d[24] = dcValue(nextNext, blockNum + 2)
                    }
                    // @cxx-comment An estimate is applied only if the coefficient is still zero and is not known
                    // to be fully accurate.
                    func estimate(_ position: Int, _ bit: Int, _ quantizer: Int, _ weights: [Int]) {
                        let al = coefBit(bit)
                        if al != 0 && workspace[position] == 0 {
                            let prediction = Self.smoothingPrediction(quantizer, q00 * dot(weights), al)
                            workspace[position] = Int16(truncatingIfNeeded: prediction)
                        }
                    }
                    estimate(1, 1, q01, changeDC ? Self.ac01Smooth : Self.ac01Plain)
                    estimate(8, 2, q10, changeDC ? Self.ac10Smooth : Self.ac10Plain)
                    estimate(16, 3, q20, changeDC ? Self.ac20Smooth : Self.ac20Plain)
                    estimate(9, 4, q11, changeDC ? Self.ac11Smooth : Self.ac11Plain)
                    estimate(2, 5, q02, changeDC ? Self.ac02Smooth : Self.ac02Plain)
                    if changeDC {
                        estimate(3, 6, q03, Self.ac03Weights)
                        estimate(10, 7, q12, Self.ac12Weights)
                        estimate(17, 8, q21, Self.ac21Weights)
                        estimate(24, 9, q30, Self.ac30Weights)
                        // @cxx-comment coef_bits[0] is non-negative. Otherwise this function would not be called.
                        let prediction = Self.smoothingPrediction(q00, q00 * dot(Self.dcWeights), 0)
                        workspace[0] = Int16(truncatingIfNeeded: prediction)
                    }
                    // @cxx-comment OK, do the IDCT
                    inverseDCT(ci, workspace, 0, current * 8, blockNum * 8)
                    // @cxx-comment Advance for next column
                    for base in stride(from: 0, to: 25, by: 5) {
                        for index in 0..<4 {
                            d[base + index] = d[base + index + 1]
                        }
                    }
                }
            }
        }
        outputIMCURow += 1
    }

    // MARK: - ISLOW IDCT (jidctint-sse2.asm)

    // @cxx-comment This file contains a slower but more accurate integer implementation of the inverse DCT
    // (Discrete Cosine Transform). The following code is based directly on the IJG's original jidctint.c; see
    // the jidctint.c for more details.
    //
    // The kernel works on int16 lanes as SSE2 does: dequantisation keeps the low 16 bits of each product
    // (pmullw), the 16-bit sums wrap (paddw, psubw), pmaddwd sums two 16x16 products in 32 bits, each pass packs
    // its results to int16 with signed saturation (packssdw), and the output is packed to int8 with saturation
    // (packsswb) before CENTERJSAMPLE is added.

    private static let fix0_298 = 2446  // FIX(0.298631336)
    private static let fix0_390 = 3196  // FIX(0.390180644)
    private static let fix0_541 = 4433  // FIX(0.541196100)
    private static let fix0_765 = 6270  // FIX(0.765366865)
    private static let fix0_899 = 7373  // FIX(0.899976223)
    private static let fix1_175 = 9633  // FIX(1.175875602)
    private static let fix1_501 = 12299  // FIX(1.501321110)
    private static let fix1_847 = 15137  // FIX(1.847759065)
    private static let fix1_961 = 16069  // FIX(1.961570560)
    private static let fix2_053 = 16819  // FIX(2.053119869)
    private static let fix2_562 = 20995  // FIX(2.562915447)
    private static let fix3_072 = 25172  // FIX(3.072711026)

    /// pmaddwd of one lane pair: a * c0 + b * c1, the two products and their sum in 32 bits.
    @inline(always)
    private static func madd(_ a: Int16, _ b: Int16, _ c0: Int, _ c1: Int) -> Int32 {
        (Int32(a) &* Int32(truncatingIfNeeded: Int16(truncatingIfNeeded: c0)))
            &+ (Int32(b) &* Int32(truncatingIfNeeded: Int16(truncatingIfNeeded: c1)))
    }

    /// packssdw of one lane.
    @inline(always)
    private static func saturate16(_ value: Int32) -> Int16 {
        Int16(clamping: value)
    }

    /// One 8-point pass over eight int16 inputs, giving eight int16 outputs descaled by `shift` with
    /// saturation, as both passes of the SSE2 kernel compute each lane.
    @inline(always)
    private static func idct8(_ in0: Int16, _ in1: Int16, _ in2: Int16, _ in3: Int16, _ in4: Int16, _ in5: Int16,
        _ in6: Int16, _ in7: Int16, shift: Int32
    ) -> (Int16, Int16, Int16, Int16, Int16, Int16, Int16, Int16) {
        // -- Even part
        let tmp3 = madd(in2, in6, fix0_541 + fix0_765, fix0_541)
        let tmp2 = madd(in2, in6, fix0_541, fix0_541 - fix1_847)
        let tmp0 = Int32(in0 &+ in4) << 13
        let tmp1 = Int32(in0 &- in4) << 13
        let tmp10 = tmp0 &+ tmp3
        let tmp13 = tmp0 &- tmp3
        let tmp11 = tmp1 &+ tmp2
        let tmp12 = tmp1 &- tmp2

        // -- Odd part
        let z3 = in3 &+ in7
        let z4 = in1 &+ in5
        let z3p = madd(z3, z4, fix1_175 - fix1_961, fix1_175)
        let z4p = madd(z3, z4, fix1_175, fix1_175 - fix0_390)
        let otmp0 = madd(in7, in1, fix0_298 - fix0_899, -fix0_899) &+ z3p
        let otmp3 = madd(in7, in1, -fix0_899, fix1_501 - fix0_899) &+ z4p
        let otmp1 = madd(in5, in3, fix2_053 - fix2_562, -fix2_562) &+ z4p
        let otmp2 = madd(in5, in3, -fix2_562, fix3_072 - fix2_562) &+ z3p

        // -- Final output stage
        let round = Int32(1) << (shift - 1)
        func descale(_ value: Int32) -> Int16 {
            saturate16((value &+ round) >> shift)
        }
        return (
            descale(tmp10 &+ otmp3), descale(tmp11 &+ otmp2), descale(tmp12 &+ otmp1), descale(tmp13 &+ otmp0),
            descale(tmp13 &- otmp0), descale(tmp12 &- otmp1), descale(tmp11 &- otmp2), descale(tmp10 &- otmp3)
        )
    }

    /// jsimd_idct_islow_sse2: dequantize and inverse-DCT the block at `coefficients[offset...]` into component
    /// `index`'s plane at (`column`, `row`).
    private func inverseDCT(_ index: Int, _ coefficients: [Int16], _ offset: Int, _ row: Int, _ column: Int) {
        let quant = multipliers[index]
        var workspace = [Int16](repeating: 0, count: 64)

        // ---- Pass 1: process columns from input.
        var acZero = true
        for i in 8..<64 where coefficients[offset + i] != 0 {
            acZero = false
            break
        }
        if acZero {
            // -- AC terms all zero
            for column in 0..<8 {
                let dc = (coefficients[offset + column] &* quant[column]) &<< 2  // pmullw, psllw PASS1_BITS
                for row in 0..<8 {
                    workspace[row * 8 + column] = dc
                }
            }
        } else {
            for column in 0..<8 {
                func input(_ row: Int) -> Int16 {
                    coefficients[offset + row * 8 + column] &* quant[row * 8 + column]
                }
                let out = Self.idct8(
                    input(0), input(1), input(2), input(3), input(4), input(5), input(6), input(7), shift: 11)
                workspace[0 * 8 + column] = out.0
                workspace[1 * 8 + column] = out.1
                workspace[2 * 8 + column] = out.2
                workspace[3 * 8 + column] = out.3
                workspace[4 * 8 + column] = out.4
                workspace[5 * 8 + column] = out.5
                workspace[6 * 8 + column] = out.6
                workspace[7 * 8 + column] = out.7
            }
        }

        // ---- Pass 2: process rows from work array, store into output array.
        let width = planeWidths[index]
        for r in 0..<8 {
            let base = r * 8
            let out = Self.idct8(
                workspace[base], workspace[base + 1], workspace[base + 2], workspace[base + 3], workspace[base + 4],
                workspace[base + 5], workspace[base + 6], workspace[base + 7], shift: 18)
            let values = [out.0, out.1, out.2, out.3, out.4, out.5, out.6, out.7]
            let destination = (row + r) * width + column
            for c in 0..<8 {
                // packsswb, then paddb CENTERJSAMPLE.
                let sample = Int8(clamping: values[c])
                planes[index][destination + c] = UInt8(bitPattern: sample) &+ 128
            }
        }
    }

    // MARK: - Upsampling (jdsample.c) and the main controller (jdmainct.c)

    /// _jinit_upsampler's choice of method per component.
    private func selectUpsamplers() throws(JPEGStop) {
        // @cxx-comment jdmainct.c doesn't support context rows when min_DCT_scaled_size = 1, so don't ask for
        // fancy upsampling in lossless files.
        let doFancy = !lossless
        needContextRows = false
        upsampleMethods = []
        for component in components {
            let hIn = component.hSampFactor
            let vIn = component.vSampFactor
            let hOut = maxHSampFactor
            let vOut = maxVSampFactor
            if hIn == hOut && vIn == vOut {
                upsampleMethods.append(.fullSize)
            } else if hIn * 2 == hOut && vIn == vOut {
                upsampleMethods.append(doFancy && component.downsampledWidth > 2 ? .h2v1Fancy : .integral(h: 2, v: 1))
            } else if hIn == hOut && vIn * 2 == vOut && doFancy {
                upsampleMethods.append(.h1v2Fancy)
                needContextRows = true
            } else if hIn * 2 == hOut && vIn * 2 == vOut {
                if doFancy && component.downsampledWidth > 2 {
                    upsampleMethods.append(.h2v2Fancy)
                    needContextRows = true
                } else {
                    upsampleMethods.append(.integral(h: 2, v: 2))
                }
            } else if hOut % hIn == 0 && vOut % vIn == 0 {
                upsampleMethods.append(.integral(h: hOut / hIn, v: vOut / vIn))
            } else {
                throw .error(.fractSampleNotImplemented)
            }
        }
    }

    /// The output rows the main controller has given the upsampler once `decodedIMCURows` iMCU rows of this
    /// pass are in the planes. With context rows (process_data_context_main), the last row group of each iMCU
    /// row waits for the next iMCU row, and the bottom of the image is replicated (set_bottom_pointers); without
    /// them (process_data_simple_main), each iMCU row's row groups are given out whole.
    private var rowsReady: Int {
        if decodedIMCURows >= totalIMCURows {
            return imageHeight
        }
        let rowGroups = needContextRows ? decodedIMCURows * dataUnit - 1 : decodedIMCURows * dataUnit
        return min(max(rowGroups, 0) * maxVSampFactor, imageHeight)
    }

    /// A component sample of this pass's planes, with the edge rules of the main controller: the row above
    /// the first is the first (make_funny_pointers), and rows past the component's height repeat its last row
    /// (set_bottom_pointers).
    @inline(always)
    private func sample(_ index: Int, _ x: Int, _ y: Int) -> Int {
        let height = components[index].downsampledHeight
        let row = y < 0 ? 0 : (y >= height ? height - 1 : y)
        return Int(planes[index][row * planeWidths[index] + x])
    }

    /// The upsampled row `y` of component `index`, `imageWidth` samples.
    private func upsampledRow(_ index: Int, _ y: Int, into row: inout [Int]) {
        let component = components[index]
        let width = component.downsampledWidth
        switch upsampleMethods[index] {
        case .fullSize:
            for x in 0..<imageWidth {
                row[x] = sample(index, x, y)
            }
        case .integral(let h, let v):
            // int_upsample, h2v1_upsample, h2v2_upsample: box replication.
            for x in 0..<imageWidth {
                row[x] = sample(index, x / h, y / v)
            }
        case .h2v1Fancy:
            // h2v1_fancy_upsample: each output sample is 3/4 the nearer input sample and 1/4 the further one.
            for outputX in 0..<imageWidth {
                let x = outputX >> 1
                let value = sample(index, x, y) * 3
                if outputX & 1 == 0 {
                    // @cxx-comment Special case for first column
                    row[outputX] = x == 0 ? sample(index, 0, y) : (value + sample(index, x - 1, y) + 1) >> 2
                } else {
                    row[outputX] = x == width - 1 ? sample(index, x, y) : (value + sample(index, x + 1, y) + 2) >> 2
                }
            }
        case .h1v2Fancy:
            // h1v2_fancy_upsample: the next nearest is the row above for the upper output row, bias 1, and the
            // row below for the lower one, bias 2.
            let inputRow = y >> 1
            let upper = y & 1 == 0
            let neighbour = upper ? inputRow - 1 : inputRow + 1
            let bias = upper ? 1 : 2
            for x in 0..<imageWidth {
                row[x] = (sample(index, x, inputRow) * 3 + sample(index, x, neighbour) + bias) >> 2
            }
        case .h2v2Fancy:
            // h2v2_fancy_upsample: column sums 3 * nearer row + further row, then horizontally as h2v1.
            let inputRow = y >> 1
            let neighbour = y & 1 == 0 ? inputRow - 1 : inputRow + 1
            func columnSum(_ x: Int) -> Int {
                sample(index, x, inputRow) * 3 + sample(index, x, neighbour)
            }
            for outputX in 0..<imageWidth {
                let x = outputX >> 1
                let thisColumnSum = columnSum(x)
                if outputX & 1 == 0 {
                    // @cxx-comment Special case for first column
                    row[outputX] =
                        x == 0 ? (thisColumnSum * 4 + 8) >> 4 : (thisColumnSum * 3 + columnSum(x - 1) + 8) >> 4
                } else {
                    // @cxx-comment Special case for last column
                    row[outputX] =
                        x == width - 1 ? (thisColumnSum * 4 + 7) >> 4 : (thisColumnSum * 3 + columnSum(x + 1) + 7) >> 4
                }
            }
        }
    }

    // MARK: - Output (jdapistd.c, jdcolor.c)

    /// jpeg_read_scanlines(cinfo, &row, 1) into `output`, 4 bytes per pixel (B, G, R, 0xFF, or C, M, Y, K);
    /// `false` when the pipeline suspends before the row is ready.
    func readScanline(_ output: inout [UInt8]) throws(JPEGStop) -> Bool {
        if dataPrecision != 8 && !lossless {
            throw .error(.badPrecision)
        }
        while outputScanline >= rowsReady {
            do {
                if lossless {
                    if bufferedImage {
                        try outputLosslessData()
                    } else {
                        _ = try decompressLossless()
                    }
                } else if bufferedImage {
                    try decompressData()
                } else {
                    try decompressOnePass()
                }
            } catch .suspend {
                return false
            }
            decodedIMCURows += 1
        }
        colorConvert(outputScanline, &output)
        outputScanline += 1
        return true
    }

    private var componentRows: [[Int]] = []

    /// The colour converter for out_color_space JCS_EXT_BGRA or JCS_CMYK.
    private func colorConvert(_ y: Int, _ output: inout [UInt8]) {
        if componentRows.count != components.count {
            componentRows = [[Int]](repeating: [Int](repeating: 0, count: imageWidth), count: components.count)
        }
        for index in components.indices {
            upsampledRow(index, y, into: &componentRows[index])
        }
        switch jpegColorSpace {
        case .grayscale:
            // gray_rgb_convert
            for x in 0..<imageWidth {
                let value = UInt8(componentRows[0][x])
                output[x * 4] = value
                output[x * 4 + 1] = value
                output[x * 4 + 2] = value
                output[x * 4 + 3] = 0xFF
            }
        case .rgb:
            // rgb_rgb_convert
            for x in 0..<imageWidth {
                output[x * 4] = UInt8(componentRows[2][x])
                output[x * 4 + 1] = UInt8(componentRows[1][x])
                output[x * 4 + 2] = UInt8(componentRows[0][x])
                output[x * 4 + 3] = 0xFF
            }
        case .yCbCr:
            // ycc_rgb_convert (jsimd_ycc_rgb_convert on the host gives the same samples).
            for x in 0..<imageWidth {
                let y = componentRows[0][x]
                let cb = componentRows[1][x]
                let cr = componentRows[2][x]
                let red = JPEGColorTables.rangeLimit(y + JPEGColorTables.crR[cr])
                let green = JPEGColorTables.rangeLimit(
                    y + ((JPEGColorTables.cbG[cb] + JPEGColorTables.crG[cr]) >> 16))
                let blue = JPEGColorTables.rangeLimit(y + JPEGColorTables.cbB[cb])
                output[x * 4] = blue
                output[x * 4 + 1] = green
                output[x * 4 + 2] = red
                output[x * 4 + 3] = 0xFF
            }
        case .cmyk:
            // null_convert
            for x in 0..<imageWidth {
                for c in 0..<4 {
                    output[x * 4 + c] = UInt8(componentRows[c][x])
                }
            }
        case .ycck:
            // ycck_cmyk_convert
            for x in 0..<imageWidth {
                let y = componentRows[0][x]
                let cb = componentRows[1][x]
                let cr = componentRows[2][x]
                // @cxx-comment Range-limiting is essential due to noise introduced by DCT losses.
                output[x * 4] = JPEGColorTables.rangeLimit(255 - (y + JPEGColorTables.crR[cr]))
                output[x * 4 + 1] = JPEGColorTables.rangeLimit(
                    255 - (y + ((JPEGColorTables.cbG[cb] + JPEGColorTables.crG[cr]) >> 16)))
                output[x * 4 + 2] = JPEGColorTables.rangeLimit(255 - (y + JPEGColorTables.cbB[cb]))
                // @cxx-comment K passes through unchanged
                output[x * 4 + 3] = UInt8(componentRows[3][x])
            }
        case .unknown:
            break
        }
    }

    /// The bytes of each saved APPn marker, in file order.
    var hasSavedMarkers: Bool {
        !savedMarkers.isEmpty
    }
}

/// The upsampling method of a component.
enum JPEGUpsample {
    case fullSize
    case h2v1Fancy
    case h1v2Fancy
    case h2v2Fancy
    /// int_upsample, and the box h2v1_upsample and h2v2_upsample, by the integral factors.
    case integral(h: Int, v: Int)
}

/// build_ycc_rgb_table, and the sample range-limit table (prepare_range_limit_table) as the colour converters
/// index it.
enum JPEGColorTables {
    private static let scaleBits = 16
    private static let oneHalf = 1 << (scaleBits - 1)
    private static func fix(_ x: Double) -> Int {
        Int(x * Double(1 << scaleBits) + 0.5)
    }

    // @cxx-comment i is the actual input pixel value, in the range 0..MAXJSAMPLE. The Cb or Cr value we are
    // thinking of is x = i - CENTERJSAMPLE.
    static let crR: [Int] = (0..<256).map { (fix(1.40200) * ($0 - 128) + oneHalf) >> scaleBits }
    static let cbB: [Int] = (0..<256).map { (fix(1.77200) * ($0 - 128) + oneHalf) >> scaleBits }
    static let crG: [Int] = (0..<256).map { -fix(0.71414) * ($0 - 128) }
    // @cxx-comment We also add in ONE_HALF so that need not do it in inner loop
    static let cbG: [Int] = (0..<256).map { -fix(0.34414) * ($0 - 128) + oneHalf }

    /// range_limit[x] for the colour converters' arguments.
    @inline(always)
    static func rangeLimit(_ x: Int) -> UInt8 {
        UInt8(clamping: x)
    }
}

/// jstdhuff.c: the standard Huffman tables (cf. JPEG standard section K.3).
enum JPEGStandardHuffmanTables {
    static let bitsDcLuminance: [UInt8] = [
        0, 0, 1, 5, 1, 1, 1, 1, 1, 1, 0, 0, 0, 0, 0, 0,
        0,
    ]
    static let valDcLuminance: [UInt8] = [
        0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11,
    ]
    static let bitsAcLuminance: [UInt8] = [
        0, 0, 2, 1, 3, 3, 2, 4, 3, 5, 5, 4, 4, 0, 0, 1,
        125,
    ]
    static let valAcLuminance: [UInt8] = [
        1, 2, 3, 0, 4, 17, 5, 18, 33, 49, 65, 6, 19, 81, 97, 7,
        34, 113, 20, 50, 129, 145, 161, 8, 35, 66, 177, 193, 21, 82, 209, 240,
        36, 51, 98, 114, 130, 9, 10, 22, 23, 24, 25, 26, 37, 38, 39, 40,
        41, 42, 52, 53, 54, 55, 56, 57, 58, 67, 68, 69, 70, 71, 72, 73,
        74, 83, 84, 85, 86, 87, 88, 89, 90, 99, 100, 101, 102, 103, 104, 105,
        106, 115, 116, 117, 118, 119, 120, 121, 122, 131, 132, 133, 134, 135, 136, 137,
        138, 146, 147, 148, 149, 150, 151, 152, 153, 154, 162, 163, 164, 165, 166, 167,
        168, 169, 170, 178, 179, 180, 181, 182, 183, 184, 185, 186, 194, 195, 196, 197,
        198, 199, 200, 201, 202, 210, 211, 212, 213, 214, 215, 216, 217, 218, 225, 226,
        227, 228, 229, 230, 231, 232, 233, 234, 241, 242, 243, 244, 245, 246, 247, 248,
        249, 250,
    ]
    static let bitsDcChrominance: [UInt8] = [
        0, 0, 3, 1, 1, 1, 1, 1, 1, 1, 1, 1, 0, 0, 0, 0,
        0,
    ]
    static let valDcChrominance: [UInt8] = [
        0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11,
    ]
    static let bitsAcChrominance: [UInt8] = [
        0, 0, 2, 1, 2, 4, 4, 3, 4, 7, 5, 4, 4, 0, 1, 2,
        119,
    ]
    static let valAcChrominance: [UInt8] = [
        0, 1, 2, 3, 17, 4, 5, 33, 49, 6, 18, 65, 81, 7, 97, 113,
        19, 34, 50, 129, 8, 20, 66, 145, 161, 177, 193, 9, 35, 51, 82, 240,
        21, 98, 114, 209, 10, 22, 36, 52, 225, 37, 241, 23, 24, 25, 26, 38,
        39, 40, 41, 42, 53, 54, 55, 56, 57, 58, 67, 68, 69, 70, 71, 72,
        73, 74, 83, 84, 85, 86, 87, 88, 89, 90, 99, 100, 101, 102, 103, 104,
        105, 106, 115, 116, 117, 118, 119, 120, 121, 122, 130, 131, 132, 133, 134, 135,
        136, 137, 138, 146, 147, 148, 149, 150, 151, 152, 153, 154, 162, 163, 164, 165,
        166, 167, 168, 169, 170, 178, 179, 180, 181, 182, 183, 184, 185, 186, 194, 195,
        196, 197, 198, 199, 200, 201, 202, 210, 211, 212, 213, 214, 215, 216, 217, 218,
        226, 227, 228, 229, 230, 231, 232, 233, 234, 242, 243, 244, 245, 246, 247, 248,
        249, 250,
    ]
}

/// jpeg_aritab: the arithmetic decoder's probability estimation state machine (Table D.2), as
/// `(Qe << 16) | (Next_Index_MPS << 8) | (Switch_MPS << 7) | Next_Index_LPS`.
enum JPEGArithmeticTable {
    static let values: [Int] = [
        0x5a1d0181,
        0x2586020e,
        0x11140310,
        0x80b0412,
        0x3d80514,
        0x1da0617,
        0xe50719,
        0x6f081c,
        0x36091e,
        0x1a0a21,
        0xd0b23,
        0x60c09,
        0x30d0a,
        0x10d0c,
        0x5a7f0f8f,
        0x3f251024,
        0x2cf21126,
        0x207c1227,
        0x17b91328,
        0x1182142a,
        0xcef152b,
        0x9a1162d,
        0x72f172e,
        0x55c1830,
        0x4061931,
        0x3031a33,
        0x2401b34,
        0x1b11c36,
        0x1441d38,
        0xf51e39,
        0xb71f3b,
        0x8a203c,
        0x68213e,
        0x4e223f,
        0x3b2320,
        0x2c0921,
        0x5ae125a5,
        0x484c2640,
        0x3a0d2741,
        0x2ef12843,
        0x261f2944,
        0x1f332a45,
        0x19a82b46,
        0x15182c48,
        0x11772d49,
        0xe742e4a,
        0xbfb2f4b,
        0x9f8304d,
        0x861314e,
        0x706324f,
        0x5cd3330,
        0x4de3432,
        0x40f3532,
        0x3633633,
        0x2d43734,
        0x25c3835,
        0x1f83936,
        0x1a43a37,
        0x1603b38,
        0x1253c39,
        0xf63d3a,
        0xcb3e3b,
        0xab3f3d,
        0x8f203d,
        0x5b1241c1,
        0x4d044250,
        0x412c4351,
        0x37d84452,
        0x2fe84553,
        0x293c4654,
        0x23794756,
        0x1edf4857,
        0x1aa94957,
        0x174e4a48,
        0x14244b48,
        0x119c4c4a,
        0xf6b4d4a,
        0xd514e4b,
        0xbb64f4d,
        0xa40304d,
        0x583251d0,
        0x4d1c5258,
        0x438e5359,
        0x3bdd545a,
        0x34ee555b,
        0x2eae565c,
        0x299a575d,
        0x25164756,
        0x557059d8,
        0x4ca95a5f,
        0x44d95b60,
        0x3e225c61,
        0x38245d63,
        0x32b45e63,
        0x2e17565d,
        0x56a860df,
        0x4f466165,
        0x47e56266,
        0x41cf6367,
        0x3c3d6468,
        0x375e5d63,
        0x52316669,
        0x4c0f676a,
        0x4639686b,
        0x415e6367,
        0x56276ae9,
        0x50e76b6c,
        0x4b85676d,
        0x55976d6e,
        0x504f6b6f,
        0x5a106fee,
        0x55226d70,
        0x59eb6ff0,
        0x5a1d7171,
    ]
}
