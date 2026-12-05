// Translated from libjpeg-turbo 3.1.4.1's jpeglib.h and jpegint.h.
//
// Copyright (C) 1991-1998, Thomas G. Lane.
// Modified 2002-2009 by Guido Vollbeding.
// libjpeg-turbo Modifications:
// Copyright (C) 2009-2011, 2014-2016, 2018-2024, D. R. Commander.
// Copyright (C) 2009, 2015, Pierre Ossman for Cendio AB.
// Copyright (C) 2013, MIPS Technologies, Inc., California.
// Copyright (C) 2015, Google, Inc.
//
// libjpeg-turbo is covered by two compatible BSD-style open source licenses: the IJG (Independent JPEG Group)
// License, listed in libjpeg-turbo's README.ijg, which applies to the libjpeg API library, including any code
// inherited from libjpeg and any modifications to that code; and the Modified (3-clause) BSD License below.
// The IJG License follows the BSD License, verbatim from the LEGAL ISSUES section of libjpeg-turbo's README.ijg.
//
// Copyright (C) 2009-2026 D. R. Commander.  All Rights Reserved.
// Copyright (C) 2015 Viktor Szathmáry.  All Rights Reserved.
//
// Redistribution and use in source and binary forms, with or without
// modification, are permitted provided that the following conditions are met:
//
// - Redistributions of source code must retain the above copyright notice,
//   this list of conditions and the following disclaimer.
// - Redistributions in binary form must reproduce the above copyright notice,
//   this list of conditions and the following disclaimer in the documentation
//   and/or other materials provided with the distribution.
// - Neither the name of the libjpeg-turbo Project nor the names of its
//   contributors may be used to endorse or promote products derived from this
//   software without specific prior written permission.
//
// THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS "AS IS",
// AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE
// IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR PURPOSE
// ARE DISCLAIMED.  IN NO EVENT SHALL THE COPYRIGHT HOLDERS OR CONTRIBUTORS BE
// LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR
// CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF
// SUBSTITUTE GOODS OR SERVICES; LOSS OF USE, DATA, OR PROFITS; OR BUSINESS
// INTERRUPTION) HOWEVER CAUSED AND ON ANY THEORY OF LIABILITY, WHETHER IN
// CONTRACT, STRICT LIABILITY, OR TORT (INCLUDING NEGLIGENCE OR OTHERWISE)
// ARISING IN ANY WAY OUT OF THE USE OF THIS SOFTWARE, EVEN IF ADVISED OF THE
// POSSIBILITY OF SUCH DAMAGE.
//
// In plain English:
//
// 1. We don't promise that this software works.  (But if you find any bugs,
//    please let us know!)
// 2. You can use this software for whatever you want.  You don't have to pay us.
// 3. You may not pretend that you wrote this software.  If you use it in a
//    program, you must acknowledge somewhere in your documentation that
//    you've used the IJG code.
//
// In legalese:
//
// The authors make NO WARRANTY or representation, either express or implied,
// with respect to this software, its quality, accuracy, merchantability, or
// fitness for a particular purpose.  This software is provided "AS IS", and you,
// its user, assume the entire risk as to its quality and accuracy.
//
// This software is copyright (C) 1991-2020, Thomas G. Lane, Guido Vollbeding.
// All Rights Reserved except as specified below.
//
// Permission is hereby granted to use, copy, modify, and distribute this
// software (or portions thereof) for any purpose, without fee, subject to these
// conditions:
// (1) If any part of the source code for this software is distributed, then this
// README file must be included, with this copyright and no-warranty notice
// unaltered; and any additions, deletions, or changes to the original files
// must be clearly indicated in accompanying documentation.
// (2) If only executable code is distributed, then the accompanying
// documentation must state that "this software is based in part on the work of
// the Independent JPEG Group".
// (3) Permission for use of this software is granted only if the user accepts
// full responsibility for any undesirable consequences; the authors accept
// NO LIABILITY for damages of any kind.
//
// These conditions apply to any software derived from or based on the IJG code,
// not just to the unmodified library.  If you use our work, you ought to
// acknowledge us.
//
// Permission is NOT granted for the use of any IJG author's name or company name
// in advertising or publicity relating to this software or products derived from
// it.  This software may be referred to only as "the Independent JPEG Group's
// software".
//
// We specifically permit and encourage the use of this software as the basis of
// commercial products, provided that all warranty or liability claims are
// assumed by the product vendor.
//
// The libjpeg-turbo 3.1.4.1 decompressor as WebCore's JPEG decoder drives it: the types the decoder shares and the
// state of one decompression. Its stages are extensions of JPEGDecompressor, one file each: the marker reader
// (jdmarker.c), the input controller and application interface (jdinput.c, jdapimin.c), the sequential, progressive
// and arithmetic entropy decoders (jdhuff.c, jdphuff.c, jdarith.c), the lossless decoder (jdlossls.c), the
// coefficient controller and block smoothing (jdcoefct.c), the ISLOW IDCT as libjpeg-turbo's SSE2 kernel computes it
// (jidctint-sse2.asm), upsampling and the main controller (jdsample.c, jdmainct.c) and colour conversion (jdcolor.c).
// The settings are the ones WebCore uses: JDCT_ISLOW, fancy upsampling, block smoothing, JCS_EXT_BGRA or JCS_CMYK
// output, scale 1/1.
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
    /// JERR_BAD_VIRTUAL_ACCESS: output_data read rows of a component's whole-image samples that no scan has begun
    /// (access_virt_sarray fails on a read of undefined rows of an array allocated without pre-zeroing).
    case badVirtualAccess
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
}

/// d_derived_tbl, in one array so that a table is one reference: the lookahead entries (`nb << 8 | symbol`), then
/// maxcode[0...17], valoffset[0...17] and huffval[0...255].
struct JPEGDerivedHuffmanTable {
    static let lookahead = 8 // HUFF_LOOKAHEAD
    static let maxCodeStart = 1 << lookahead
    static let valueOffsetStart = maxCodeStart + 18
    static let valuesStart = valueOffsetStart + 18
    var entries = [Int32](repeating: 0, count: valuesStart + 256)

    /// The four tables a scan has not set yet, shared until a scan sets one.
    static let unused = [JPEGDerivedHuffmanTable](repeating: JPEGDerivedHuffmanTable(), count: 4)

    @inline(always)
    func lookup(_ index: Int) -> Int {
        Int(entries[index])
    }

    @inline(always)
    func maxCode(_ length: Int) -> Int {
        Int(entries[Self.maxCodeStart + length])
    }

    /// huffval[(code + valoffset[length]) & 0xFF].
    @inline(always)
    func value(_ code: Int, length: Int) -> Int {
        Int(entries[Self.valuesStart + ((code + Int(entries[Self.valueOffsetStart + length])) & 0xFF)])
    }
}

/// JHUFF_TBL.
struct JPEGHuffmanTable {
    var bits = InlineArray<17, UInt8>(repeating: 0)
    var values = InlineArray<256, UInt8>(repeating: 0)
}

/// A marker saved as jpeg_save_markers(cinfo, marker, 0xFFFF) saves it.
struct JPEGSavedMarker {
    var marker: UInt8
    var data: [UInt8]
}

// jutils.c: jpeg_natural_order[i] is the natural-order position of the i'th element of zigzag order.
// When reading corrupted data, the Huffman decoders could attempt to reference an entry beyond the end of this
// array (if the decoded zero run length reaches past the end of the block). To prevent wild stores without adding
// an inner-loop test, we put some extra "63"s after the real entries. This will cause the extra coefficient to be
// stored in location 63 of the block, not somewhere random. The worst case would be a run-length of 15, which
// means we need 16 extra entries.
let jpegNaturalOrder: InlineArray<80, Int> = [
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
    static let maxDimension = 65500 // JPEG_MAX_DIMENSION
    static let maxComponents = 10 // MAX_COMPONENTS
    static let maxCompsInScan = 4 // MAX_COMPS_IN_SCAN
    static let maxSampFactor = 4 // MAX_SAMP_FACTOR
    static let maxBlocksInMCU = 10 // D_MAX_BLOCKS_IN_MCU
    static let minGetBits = 57 // MIN_GET_BITS for a 64-bit bit_buf_type

    // MARK: The source

    /// The next byte to read, an offset into the bytes received so far, which each call passes in (the
    /// source manager's next_input_byte; the decompressor keeps no copy of them).
    ///
    /// Past their count when a
    /// skip_input_data reaches past the bytes received.
    var position = 0

    // MARK: Marker reader state (jpeg_marker_reader)

    var sawSOI = false
    var sawSOF = false
    var nextRestartNumber = 0
    var discardedBytes = 0
    /// cinfo->unread_marker.
    var unreadMarker = 0

    // MARK: Header

    var imageWidth = 0
    var imageHeight = 0
    var dataPrecision = 0
    var progressiveMode = false
    var arithmeticCode = false
    var lossless = false
    var components: [JPEGComponent] = []
    /// The four DQT tables, in natural order; bit `n` of `quantDefined` is set once table `n` has been read.
    var quantTables = InlineArray<4, InlineArray<64, UInt16>>(repeating: InlineArray(repeating: 0))
    var quantDefined = 0
    /// The tables the components use, latched at the first scan of each component.
    ///
    /// That is a component's quantisation table as of its first scan: component `i`'s is at
    /// `latchedQuantTables[i]` once bit `i` of `quantLatched` is set.
    var latchedQuantTables = InlineArray<10, InlineArray<64, UInt16>>(repeating: InlineArray(repeating: 0))
    var quantLatched = 0
    /// The DHT tables as read, in one array: table `slot` (0...3 the DC tables, 4...7 the AC tables) is at
    /// `slot * huffmanTableSize`, its 17 code length counts and then its 256 symbols.
    ///
    /// Bit `slot` of `huffmanDefined` is
    /// set once a DHT marker has defined it, and bit `slot` of `huffmanStandard` when std_huff_tables chose the
    /// standard table for it (which is then not copied in).
    var huffmanTableBytes = InlineArray<2184, UInt8>(repeating: 0)
    var huffmanDefined = 0
    var huffmanStandard = 0
    static let huffmanTableSize = 17 + 256
    var restartInterval = 0
    var sawJFIFMarker = false
    var sawAdobeMarker = false
    var adobeTransform = 0
    var savedMarkers: [JPEGSavedMarker] = []
    /// Whether jpeg_save_markers(cinfo, JPEG_APP0 + 2, 0xFFFF) was called: WebCore asks for APP2 only when it applies ICC profiles.
    var savesICCMarkers = false
    var jpegColorSpace = JPEGColorSpace.unknown
    /// out_color_space: JCS_EXT_BGRA (4 bytes, B G R 0xFF) when false, JCS_CMYK when true.
    var outputCMYK = false

    // MARK: Scan

    var scanComponents: [Int] = [] // cur_comp_info, as indices into `components`
    var ss = 0
    var se = 0
    var ah = 0
    var al = 0
    var inputScanNumber = 0
    var mcusPerRow = 0
    var mcuRowsInScan = 0
    var blocksInMCU = 0
    var mcuMembership = InlineArray<10, Int>(repeating: 0)

    // MARK: Input controller (jdinput.c)

    var inHeaders = true
    var hasMultipleScans = false
    var eoiReached = false
    /// Whether consume_input is coef->consume_data (in a scan) rather than consume_markers.
    var inScan = false
    var maxHSampFactor = 1
    var maxVSampFactor = 1
    var totalIMCURows = 0

    // MARK: Huffman decoder (jdhuff.c)

    /// The tables of the current scan; one that no scan component uses is never read.
    var dcDerived = JPEGDerivedHuffmanTable.unused
    var acDerived = JPEGDerivedHuffmanTable.unused
    /// scanTableNumbers() of the current scan, set at its start_pass.
    var scanTables = (dc: InlineArray<4, Int>(repeating: 0), ac: InlineArray<4, Int>(repeating: 0))
    var getBuffer: UInt64 = 0
    var bitsLeft = 0
    var lastDCValue = InlineArray<4, Int32>(repeating: 0)
    var restartsToGo = 0
    var insufficientData = false
    /// The progressive decoder's saved EOBRUN (savable_state.EOBRUN).
    var eobRun = 0
    var scanDecoder = ScanDecoder.sequential
    /// cinfo->coef_bits: per component, the Al of each coefficient's last scan (-1 not yet seen), then the
    /// same as the scan before.
    var coefBits: [Int] = []

    // MARK: Arithmetic decoder (jdarith.c)

    /// cinfo->arith_dc_L, arith_dc_U, arith_ac_K: the conditioning values, reset by SOI and set by DAC.
    var arithDCL = InlineArray<16, Int>(repeating: 0)
    var arithDCU = InlineArray<16, Int>(repeating: 1)
    var arithACK = InlineArray<16, Int>(repeating: 5)
    /// The C register (base of the coding interval and input bit buffer), the A register (size of the interval) and
    /// the bit shift counter (-16 initially, 0..7 running, -1 after an error).
    var arithC = 0
    var arithA = 0
    var arithCT = 0
    var arithLastDCValue = InlineArray<4, Int>(repeating: 0)
    var arithDCContext = InlineArray<4, Int>(repeating: 0)
    /// The statistics bins: 16 DC tables of 64 at `table * 64`, 16 AC tables of 256 at `1024 + table * 256`, and the
    /// fixed-probability bin last, which starts at state 113 (jinit_arith_decoder's fixed_bin[0]) and never resets.
    ///
    /// Empty until the first arithmetic scan's start_pass.
    var arithStats: [UInt8] = []
    static func initialArithStats() -> [UInt8] {
        var stats = [UInt8](repeating: 0, count: arithFixedBin + 1)
        stats[arithFixedBin] = 113
        return stats
    }
    static let arithFixedBin = 1024 + 16 * 256

    // MARK: Lossless (jdlossls.c, jddiffct.c, jdlhuff.c)

    /// restart_rows_to_go.
    var restartRowsToGo = 0
    /// Per component, the iMCU row of differences and of undifferenced samples: `vSampFactor` rows of the width
    /// rounded up to the sampling factor.
    /// The rows of every component in one array each, component `i`'s `vSampFactor * diffRowStride[i]` entries
    /// starting at `diffRowBase[i]`, so that a sample is written through one span with no per-component array.
    var diffRows: [Int] = []
    var undiffRows: [Int] = []
    var diffRowStride: [Int] = []
    var diffRowBase: [Int] = []
    /// Per component, predict_undifference: 0 is the first-row function, 1 to 7 the predictor.
    var undifferenceMode = InlineArray<10, Int>(repeating: 0)
    /// Whether every decodeLosslessMCUs call of the current iMCU row began with the data already exhausted, so that
    /// every difference of the row is 0 and every sample of it is the first-row value.
    var iMCURowMissing = true
    /// The multi-scan file's whole-image samples, per component.
    var wholeSamples: [[UInt8]] = []
    /// Per component, the iMCU rows of `wholeSamples` that a scan has begun (the first_undef_row of its virtual
    /// array, in iMCU rows).
    var wholeDefinedIMCURows: [Int] = []

    enum ScanDecoder {
        case sequential, dcFirst, acFirst, dcRefine, acRefine
    }

    // MARK: Coefficient controller (jdcoefct.c)

    var bufferedImage = false
    var inputIMCURow = 0
    var outputIMCURow = 0
    var mcuCounter = 0
    var mcuVerticalOffset = 0
    var mcuRowsPerIMCURow = 0
    /// The whole-image coefficients in buffered-image mode, one array for every component.
    ///
    /// Component `i`'s blocks start at `wholeImageBase[i]`, block rows and columns padded to the sampling factors.
    var wholeImage: [Int16] = []
    var wholeImageBase: [Int] = []
    var wholeImageBlockWidth: [Int] = []
    /// master->last_good_iMCU_row.
    var lastGoodIMCURow = 0
    /// Whether decompress_smooth_data is this output pass's _decompress_data, and its latched coef_bits
    /// (SAVED_COEFS per component, then the previous scan's).
    var smoothing = false
    var coefBitsLatch: [Int] = []

    /// The offsets of the MCU's blocks in the MCU's coefficients.
    let mcuBufferOffsets: InlineArray<10, Int> = [0, 64, 128, 192, 256, 320, 384, 448, 512, 576]

    // MARK: IDCT and sample planes

    /// The ISLOW multiplier tables, as `ISLOW_MULT_TYPE` (short).
    ///
    /// The 64 of component `i` are at `multipliers[i * 64]`.
    var multipliers: [Int16] = []
    /// The samples of the iMCU rows decoded in this output pass, the planes of the components one after the other.
    ///
    /// The plane of component `i` is `planes[planeOffsets[i]..<planeOffsets[i + 1]]`, `planeWidths[i]` samples a row.
    var planes: [UInt8] = []
    var planeOffsets: [Int] = []
    var planeWidths: [Int] = []
    /// How many iMCU rows the planes hold, as a ring (iMCU row `r` is in slot `r % ringIMCURows`); 0 when
    /// they hold the whole image or are lossless's one row.
    var ringIMCURows = 0
    /// What `readScanline` reads of each component, built once with the planes.
    var outputGeometry = JPEGOutputGeometry(count: 0, components: InlineArray(repeating: JPEGOutputComponent()))
    /// The output pass: the iMCU rows put into the planes, and the rows given out.
    var decodedIMCURows = 0
    var outputScanline = 0
    var outputScanNumber = 0
    var needContextRows = false
    var upsampleMethods: [JPEGUpsample] = []
    var masterInitialized = false
    /// The colour converter's upsampled rows: `imageWidth` samples per component, one component after the other.
    var componentRows: [UInt8] = []
}

/// What `readScanline` reads of one component, so that it reads no array of the class per scanline.
struct JPEGOutputComponent {
    /// The component's plane in `planes`.
    var planeStart = 0
    var planeEnd = 0
    var stride = 0
    var width = 0
    var height = 0
    var method = JPEGUpsample.fullSize
    /// 0 when the plane holds every row of the component; otherwise it holds this many rows as a ring (one iMCU row
    /// in a lossless file, one or two in a single-scan one), and row r of the component is at row r % ringRows.
    var ringRows = 0
}

/// The components `readScanline` upsamples: one, three or four, as `masterSelection` accepts only the colour spaces
/// of those counts.
final class JPEGOutputGeometry {
    let count: Int
    let components: InlineArray<4, JPEGOutputComponent>

    init(count: Int, components: InlineArray<4, JPEGOutputComponent>) {
        self.count = count
        self.components = components
    }
}
