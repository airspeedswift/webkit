// Copyright (C) 2006 Apple Inc. All rights reserved.
// Copyright (C) 2007-2009 Torch Mobile, Inc.
// Copyright (C) Research In Motion Limited 2009-2010. All rights reserved.
//
// Portions are Copyright (C) 2001 mozilla.org
//
// Other contributors:
//   Stuart Parmenter <stuart@mozilla.com>
//   Max Stepin <maxstepin@gmail.com>
//
// This library is free software; you can redistribute it and/or
// modify it under the terms of the GNU Lesser General Public
// License as published by the Free Software Foundation; either
// version 2.1 of the License, or (at your option) any later version.
//
// This library is distributed in the hope that it will be useful,
// but WITHOUT ANY WARRANTY; without even the implied warranty of
// MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the GNU
// Lesser General Public License for more details.
//
// You should have received a copy of the GNU Lesser General Public
// License along with this library; if not, write to the Free Software
// Foundation, Inc., 51 Franklin Street, Fifth Floor, Boston, MA  02110-1301  USA
//
// Alternatively, the contents of this file may be used under the terms
// of either the Mozilla Public License Version 1.1, found at
// http://www.mozilla.org/MPL/ (the "MPL") or the GNU General Public
// License Version 2.0, found at http://www.fsf.org/copyleft/gpl.html
// (the "GPL"), in which case the provisions of the MPL or the GPL are
// applicable instead of those above.  If you wish to allow use of your
// version of this file only under the terms of one of those two
// licenses (the MPL or the GPL) and not to allow others to use your
// version of this file under the LGPL, indicate your decision by
// deletingthe provisions above and replace them with the notice and
// other provisions required by the MPL or the GPL, as the case may be.
// If you do not delete the provisions above, a recipient may use your
// version of this file under any of the LGPL, the MPL or the GPL.

internal import WebCoreImageCodecLibraries

#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif

// MARK: - The header

/// The IHDR fields (png_get_IHDR).
struct PNGImageHeader {
    static let colorTypeGray = 0
    static let colorTypeRGB = 2
    static let colorTypePalette = 3
    static let colorTypeGrayAlpha = 4
    static let colorTypeRGBAlpha = 6

    let width: Int
    let height: Int
    let bitDepth: Int
    let colorType: Int
    let interlaced: Bool

    /// PNG_COLOR_MASK_COLOR.
    var hasColor: Bool { colorType & 2 != 0 }

    /// The channels of a pixel in the encoded rows (png_ptr->channels).
    var channels: Int {
        switch colorType {
        case Self.colorTypeRGB: 3
        case Self.colorTypeGrayAlpha: 2
        case Self.colorTypeRGBAlpha: 4
        default: 1
        }
    }

    var pixelDepth: Int { channels * bitDepth }

    /// PNG_ROWBYTES.
    func rowBytes(width: Int) -> Int { (width * pixelDepth + 7) / 8 }

    /// The filters' byte distance between corresponding samples of two pixels.
    var filterDistance: Int { max(1, pixelDepth / 8) }
}

// MARK: - Adam7

/// libpng's interlace tables (png_pass_start, png_pass_inc, png_pass_ystart, png_pass_yinc).
enum PNGAdam7 {
    static let start = [0, 4, 0, 2, 0, 1, 0]
    static let increment = [8, 8, 4, 4, 2, 2, 1]
    static let yStart = [0, 0, 4, 0, 2, 0, 1]
    static let yIncrement = [8, 8, 8, 4, 4, 2, 2]
}

// MARK: - The reader

/// What the reader reports while it processes the data.
enum PNGImageReaderEvent {
    /// The first IDAT's header has been read (the info callback).
    case header
    /// A row is in `transformedRow` for image row `index` (the row callback with a non-null row).
    case row(index: Int)
    /// An acTL, fcTL or fdAT chunk, whatever its CRC (the user chunk callback, for the chunks on the keep list).
    case chunk(type: UInt32, data: [UInt8])
}

/// What the decoder answers to an event.
enum PNGImageReaderReply {
    case proceed
    /// png_process_data_pause: stop, keeping the position after what has been read.
    case pause
    /// png_error from a callback: decoding failed.
    case fail
}

/// How a call to `process` ended.
enum PNGImageReaderResult {
    /// Every byte so far has been read (png_process_data returned).
    case needMoreData
    case paused
    /// IEND has been read (the end callback).
    case complete
    case failed
}

/// What libpng's progressive reader does for the C++ (count-png.md), without libpng.
///
/// The chunks are read from `position` on: a chunk other than IDAT once its data and CRC are all there, IDAT data as
/// it arrives. Rows are unfiltered, transformed to 8-bit RGB or RGBA as the C++'s transforms ask, and reported with
/// the image row libpng's push patterns give them.
final class PNGImageReader {
    private enum Phase {
        case signature
        case chunkHeader
        case chunkData
        case imageData
        case imageDataCRC
        case done
    }

    private enum ChunkResult {
        case handled
        case failed
        case complete
    }

    private static let signature: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
    private static let maxChunkLength = 0x7fff_ffff  // PNG_UINT_31_MAX
    private static let userLimit = 1_000_000  // PNG_USER_WIDTH_MAX, PNG_USER_HEIGHT_MAX
    private static let userChunkMallocMax = 1_000_000_000  // pngusr.dfa

    private static func type(_ name: String) -> UInt32 {
        var value: UInt32 = 0
        for byte in name.utf8 {
            value = value << 8 | UInt32(byte)
        }
        return value
    }

    private static let typeIHDR = type("IHDR")
    private static let typePLTE = type("PLTE")
    private static let typeIDAT = type("IDAT")
    private static let typeIEND = type("IEND")
    private static let typetRNS = type("tRNS")
    private static let typegAMA = type("gAMA")
    private static let typesRGB = type("sRGB")
    private static let typecHRM = type("cHRM")
    private static let typeiCCP = type("iCCP")
    private static let typesBIT = type("sBIT")
    private static let typebKGD = type("bKGD")
    static let typeacTL = type("acTL")
    static let typefcTL = type("fcTL")
    static let typefdAT = type("fdAT")

    /// libpng's other known chunks with handlers in this build: they need IHDR first, and have no effect on what
    /// the C++ reads.
    private static let otherKnownChunks: [UInt32] = [
        type("cICP"), type("mDCV"), type("eXIf"), type("cLLI"), type("tEXt"), type("zTXt"), type("iTXt"),
        type("hIST"), type("pHYs"), type("sPLT"), type("tIME"), type("oFFs"), type("pCAL"), type("sCAL"),
    ]

    /// An APNG frame's stream: png_set_crc_action(PNG_CRC_QUIET_USE, PNG_CRC_QUIET_USE) computes no CRC at all.
    private let ignoresCRC: Bool

    init(ignoresCRC: Bool = false) {
        self.ignoresCRC = ignoresCRC
    }

    /// How far the data has been read (the C++'s read offset).
    private(set) var position = 0
    private var phase = Phase.signature
    private var chunkLength = 0
    private var chunkType: UInt32 = 0
    private var imageDataRemaining = 0
    private var imageDataCRC: UInt32 = 0

    private(set) var header: PNGImageHeader?
    /// PLTE, 256 entries of RGB (png_ptr->palette is calloc'd at 256), `paletteCount` of them read.
    private(set) var palette = [UInt8](repeating: 0, count: 3 * 256)
    private(set) var paletteCount = 0
    private(set) var hasTransparency = false
    private(set) var transparencyAlpha = [UInt8](repeating: 0xff, count: 256)
    private(set) var transparencyCount = 0
    private(set) var transparentGray: UInt16 = 0
    private(set) var transparentRed: UInt16 = 0
    private(set) var transparentGreen: UInt16 = 0
    private(set) var transparentBlue: UInt16 = 0
    /// A stored gAMA's value (png_get_gAMA_fixed).
    private(set) var fileGamma: Int?
    /// png_ptr->sig_bit: red, green, blue and gray.
    private var significantBits: (red: Int, green: Int, blue: Int, gray: Int) = (0, 0, 0, 0)
    /// A profile libpng keeps (png_get_iCCP).
    private(set) var iccProfile: [UInt8]?

    private var seenChunks = Set<UInt32>()
    private var hasPLTE = false
    private var hasIDAT = false
    private var afterIDAT = false
    private var streamEnded = false

    private var inflater: Inflater?

    // The row state (png_ptr->pass, row_number, num_rows, iwidth, row_buf, prev_row).
    private var pass = 0
    private var rowNumber = 0
    private var passWidth = 0
    private var rowBuffer: [UInt8] = []
    private var previousRow: [UInt8] = []
    private var rowFill = 0

    // The transforms, set by `startRows`.
    private(set) var outputChannels = 3
    private var gammaTable: [UInt8]?
    private var gamma16Table: [UInt8]?
    private var gammaShift = 0

    /// The transformed row: `passWidth` pixels of `outputChannels` bytes, as png_do_read_interlace leaves it (each
    /// pixel of an interlaced pass repeated over its pass's increment).
    private(set) var transformedRow: [UInt8] = []
    /// The pass `transformedRow` belongs to (png_ptr->pass, at the row callback).
    private(set) var transformedRowPass = 0

    var rowsAreDone: Bool {
        guard let header else {
            return false
        }
        return header.interlaced ? pass > 6 : rowNumber >= header.height
    }

    // MARK: Reading

    /// png_process_data over the bytes past `position`.
    func process(_ data: Span<UInt8>, _ handle: (PNGImageReaderEvent) -> PNGImageReaderReply) -> PNGImageReaderResult {
        while true {
            switch phase {
            case .done:
                // After IEND, all further input is dropped.
                position = data.count
                return .complete
            case .signature:
                while position < Self.signature.count {
                    guard position < data.count else {
                        return .needMoreData
                    }
                    if data[position] != Self.signature[position] {
                        return .failed
                    }
                    position += 1
                }
                phase = .chunkHeader
            case .chunkHeader:
                guard data.count - position >= 8 else {
                    return .needMoreData
                }
                let length = Self.uint32(data, position)
                guard length <= Self.maxChunkLength else {
                    return .failed
                }
                chunkLength = Int(length)
                chunkType = Self.uint32(data, position + 4)
                // png_read_chunk_header checks the type; the header that follows an IDAT is read by
                // png_push_read_IDAT, which does not.
                guard (hasIDAT && !afterIDAT) || Self.isValidType(chunkType) else {
                    return .failed
                }
                position += 8
                if chunkType == Self.typeIDAT {
                    switch beginImageData(handle) {
                    case .proceed:
                        break
                    case .pause:
                        return .paused
                    case .fail:
                        return .failed
                    }
                } else {
                    if hasIDAT && !afterIDAT {
                        // A chunk other than IDAT ends the image data, which must have ended.
                        guard streamEnded else {
                            return .failed
                        }
                        afterIDAT = true
                    }
                    // png_push_read_chunk tests IHDR's length as soon as it has the chunk's header, before its data
                    // and CRC arrive.
                    if chunkType == Self.typeIHDR && chunkLength != 13 {
                        return .failed
                    }
                    phase = .chunkData
                }
            case .chunkData:
                guard data.count - position >= chunkLength + 4 else {
                    return .needMoreData
                }
                let result = handleChunk(data, handle)
                position += chunkLength + 4
                switch result {
                case .handled:
                    phase = .chunkHeader
                case .failed:
                    return .failed
                case .complete:
                    phase = .done
                    position = data.count
                    return .complete
                }
            case .imageData:
                if imageDataRemaining > 0 {
                    guard position < data.count else {
                        return .needMoreData
                    }
                    let end = position + min(imageDataRemaining, data.count - position)
                    let bytes = data.extracting(position..<end)
                    imageDataCRC = CRC32.update(imageDataCRC, with: bytes)
                    if !streamEnded && !inflateImageData(bytes, handle) {
                        return .failed
                    }
                    imageDataRemaining -= end - position
                    position = end
                    continue
                }
                phase = .imageDataCRC
            case .imageDataCRC:
                guard data.count - position >= 4 else {
                    return .needMoreData
                }
                // IDAT is critical: a bad CRC is an error, after its rows have been delivered.
                guard ignoresCRC || Self.uint32(data, position) == imageDataCRC else {
                    return .failed
                }
                position += 4
                phase = .chunkHeader
            }
        }
    }

    private static func uint32(_ data: [UInt8], _ offset: Int) -> UInt32 {
        UInt32(data[offset]) << 24 | UInt32(data[offset + 1]) << 16 | UInt32(data[offset + 2]) << 8
            | UInt32(data[offset + 3])
    }

    private static func uint32(_ data: Span<UInt8>, _ offset: Int) -> UInt32 {
        UInt32(data[offset]) << 24 | UInt32(data[offset + 1]) << 16 | UInt32(data[offset + 2]) << 8
            | UInt32(data[offset + 3])
    }

    private static func uint16(_ data: Span<UInt8>, _ offset: Int) -> UInt16 {
        UInt16(data[offset]) << 8 | UInt16(data[offset + 1])
    }

    /// check_chunk_name: four ASCII letters, the third (the reserved bit) upper case.
    private static func isValidType(_ type: UInt32) -> Bool {
        for shift in stride(from: 24, through: 0, by: -8) {
            let byte = UInt8(truncatingIfNeeded: type >> UInt32(shift))
            guard (0x41...0x5A).contains(byte) || (shift != 8 && (0x61...0x7A).contains(byte)) else {
                return false
            }
        }
        return true
    }

    private static func isCritical(_ type: UInt32) -> Bool {
        type & 0x2000_0000 == 0
    }

    private func crcMatches(_ data: Span<UInt8>) -> Bool {
        if ignoresCRC {
            return true
        }
        var crc = CRC32.update(0, with: data.extracting((position - 4)..<position))
        crc = CRC32.update(crc, with: data.extracting(position..<(position + chunkLength)))
        return Self.uint32(data, position + chunkLength) == crc
    }

    // MARK: Chunks

    private func beginImageData(_ handle: (PNGImageReaderEvent) -> PNGImageReaderReply) -> PNGImageReaderReply {
        guard let header else {
            return .fail
        }
        if header.colorType == PNGImageHeader.colorTypePalette && !hasPLTE {
            return .fail
        }
        imageDataRemaining = chunkLength
        let typeBytes: [UInt8] = [0x49, 0x44, 0x41, 0x54]  // "IDAT"
        imageDataCRC = CRC32.update(0, with: typeBytes.span)
        phase = .imageData
        if afterIDAT {
            // png_push_read_chunk: "Too many IDATs found" is benign, but the IDAT calls the info callback again, and
            // the C++'s second png_read_update_info is an error (png_app_error: "duplicate call").
            return .fail
        }
        if hasIDAT {
            return .proceed
        }
        hasIDAT = true
        return handle(.header)
    }

    /// png_handle_unknown for a chunk on the keep list: a chunk over the malloc limit is skipped, and one with a bad
    /// CRC is still delivered.
    private func deliverKeptChunk(
        _ data: Span<UInt8>, _ body: Int, _ handle: (PNGImageReaderEvent) -> PNGImageReaderReply
    ) -> ChunkResult {
        let type = chunkType
        guard type == Self.typeacTL || type == Self.typefcTL || type == Self.typefdAT,
            chunkLength <= Self.userChunkMallocMax
        else {
            return .handled
        }
        var bytes = [UInt8](repeating: 0, count: chunkLength)
        for index in 0..<chunkLength {
            bytes[index] = data[body + index]
        }
        switch handle(.chunk(type: type, data: bytes)) {
        case .proceed, .pause:
            return .handled
        case .fail:
            return .failed
        }
    }

    private func handleChunk(_ data: Span<UInt8>, _ handle: (PNGImageReaderEvent) -> PNGImageReaderReply) -> ChunkResult {
        let type = chunkType
        let critical = Self.isCritical(type)
        let crcOK = crcMatches(data)
        let body = position

        if type == Self.typeIHDR {
            // The length was tested with the chunk's header.
            guard header == nil, crcOK else {
                return .failed
            }
            return handleIHDR(data, body) ? .handled : .failed
        }

        guard let header else {
            // Unknown chunks before IHDR are accepted; known ones are an error.
            if isKnown(type) || (critical && !crcOK) {
                return .failed
            }
            return deliverKeptChunk(data, body, handle)
        }

        switch type {
        case Self.typeIEND:
            // Out of place before the image data, which is critical; data in IEND and its CRC are ignored.
            return afterIDAT ? .complete : .failed
        case Self.typePLTE:
            return handlePLTE(data, body, header, crcOK) ? .handled : .failed
        case Self.typetRNS:
            if hasIDAT || seenChunks.contains(type) || chunkLength > 256 {
                return .handled
            }
            handletRNS(data, body, header, crcOK)
        case Self.typegAMA:
            if !ancillaryPositionOK(type, minLength: 4, maxLength: 4) {
                return .handled
            }
            guard crcOK else {
                return .handled
            }
            let value = Self.uint32(data, body)
            if value <= UInt32(Self.maxChunkLength) {
                fileGamma = Int(value)
                seenChunks.insert(type)
            }
        case Self.typesRGB:
            if ancillaryPositionOK(type, minLength: 1, maxLength: 1) && crcOK && data[body] <= 3 {
                seenChunks.insert(type)
            }
        case Self.typecHRM:
            if ancillaryPositionOK(type, minLength: 32, maxLength: 32) && crcOK {
                seenChunks.insert(type)
            }
        case Self.typesBIT:
            if ancillaryPositionOK(type, minLength: 1, maxLength: 4) {
                handlesBIT(data, body, header, crcOK)
            }
        case Self.typeiCCP:
            // iCCP's CRC is not checked: a profile with a bad CRC is kept.
            if ancillaryPositionOK(type, minLength: 14, maxLength: Self.maxChunkLength) {
                handleiCCP(data, body, header)
            }
        case Self.typebKGD:
            if !hasIDAT && !seenChunks.contains(type) && crcOK {
                let expected = header.colorType == PNGImageHeader.colorTypePalette ? 1 : (header.hasColor ? 6 : 2)
                let paletteOK = header.colorType != PNGImageHeader.colorTypePalette
                    || (hasPLTE && chunkLength == 1 && Int(data[body]) < paletteCount)
                if chunkLength == expected && paletteOK {
                    seenChunks.insert(type)
                }
            }
        default:
            if critical && !isKnown(type) && !crcOK {
                return .failed
            }
            if !isKnown(type) {
                return deliverKeptChunk(data, body, handle)
            }
        }
        return .handled
    }

    private func isKnown(_ type: UInt32) -> Bool {
        [
            Self.typeIHDR, Self.typePLTE, Self.typeIDAT, Self.typeIEND, Self.typetRNS, Self.typegAMA, Self.typesRGB,
            Self.typecHRM, Self.typeiCCP, Self.typesBIT, Self.typebKGD,
        ].contains(type) || Self.otherKnownChunks.contains(type)
    }

    /// The table checks for gAMA, sRGB, cHRM, sBIT and iCCP: before PLTE and IDAT, once, and the length.
    private func ancillaryPositionOK(_ type: UInt32, minLength: Int, maxLength: Int) -> Bool {
        !hasPLTE && !hasIDAT && !seenChunks.contains(type) && chunkLength >= minLength && chunkLength <= maxLength
    }

    /// png_handle_IHDR and png_check_IHDR.
    private func handleIHDR(_ data: Span<UInt8>, _ body: Int) -> Bool {
        let width = Self.uint32(data, body)
        let height = Self.uint32(data, body + 4)
        let bitDepth = Int(data[body + 8])
        let colorType = Int(data[body + 9])
        let compression = data[body + 10]
        let filter = data[body + 11]
        let interlace = data[body + 12]
        guard width > 0, height > 0, width <= UInt32(Self.maxChunkLength), height <= UInt32(Self.maxChunkLength),
            width <= UInt32(Self.userLimit), height <= UInt32(Self.userLimit)
        else {
            return false
        }
        guard [1, 2, 4, 8, 16].contains(bitDepth), [0, 2, 3, 4, 6].contains(colorType),
            !(colorType == PNGImageHeader.colorTypePalette && bitDepth > 8),
            !((colorType == 2 || colorType == 4 || colorType == 6) && bitDepth < 8),
            interlace < 2, compression == 0, filter == 0
        else {
            return false
        }
        header = PNGImageHeader(
            width: Int(width), height: Int(height), bitDepth: bitDepth, colorType: colorType, interlaced: interlace == 1)
        return true
    }

    /// png_handle_PLTE: its errors are critical for a palette image only.
    private func handlePLTE(_ data: Span<UInt8>, _ body: Int, _ header: PNGImageHeader, _ crcOK: Bool) -> Bool {
        let isPalette = header.colorType == PNGImageHeader.colorTypePalette
        let valid =
            !hasPLTE && !hasIDAT && header.hasColor && chunkLength <= 3 * 256 && chunkLength % 3 == 0
            && (isPalette || (!seenChunks.contains(Self.typetRNS) && !seenChunks.contains(Self.typebKGD)))
        guard valid else {
            return !isPalette
        }
        if isPalette && !crcOK {
            return false
        }
        let maxCount = isPalette ? 1 << header.bitDepth : 256
        let count = chunkLength > 3 * maxCount ? maxCount : chunkLength / 3
        guard count > 0 else {
            // png_set_PLTE: an empty palette is an error ("Invalid palette"), whatever the colour type.
            return false
        }
        for index in 0..<(3 * count) {
            palette[index] = data[body + index]
        }
        paletteCount = count
        hasPLTE = true
        return true
    }

    /// png_handle_tRNS.
    private func handletRNS(_ data: Span<UInt8>, _ body: Int, _ header: PNGImageHeader, _ crcOK: Bool) {
        switch header.colorType {
        case PNGImageHeader.colorTypeGray:
            guard chunkLength == 2, crcOK else {
                return
            }
            transparentGray = Self.uint16(data, body)
            transparencyCount = 1
        case PNGImageHeader.colorTypeRGB:
            guard chunkLength == 6, crcOK else {
                return
            }
            transparentRed = Self.uint16(data, body)
            transparentGreen = Self.uint16(data, body + 2)
            transparentBlue = Self.uint16(data, body + 4)
            transparencyCount = 1
        case PNGImageHeader.colorTypePalette:
            guard hasPLTE, chunkLength <= paletteCount, chunkLength > 0, crcOK else {
                return
            }
            for index in 0..<chunkLength {
                transparencyAlpha[index] = data[body + index]
            }
            transparencyCount = chunkLength
        default:
            return
        }
        hasTransparency = true
        seenChunks.insert(Self.typetRNS)
    }

    /// png_handle_sBIT.
    private func handlesBIT(_ data: Span<UInt8>, _ body: Int, _ header: PNGImageHeader, _ crcOK: Bool) {
        let isPalette = header.colorType == PNGImageHeader.colorTypePalette
        let expected = isPalette ? 3 : header.channels
        let sampleDepth = isPalette ? 8 : header.bitDepth
        guard chunkLength == expected, crcOK else {
            return
        }
        for index in 0..<expected where data[body + index] == 0 || Int(data[body + index]) > sampleDepth {
            return
        }
        if header.hasColor {
            significantBits = (Int(data[body]), Int(data[body + 1]), Int(data[body + 2]), significantBits.gray)
        } else {
            let gray = Int(data[body])
            significantBits = (gray, gray, gray, gray)
        }
        seenChunks.insert(Self.typesBIT)
    }

    /// png_handle_iCCP with png_icc_check_length, png_icc_check_header and png_icc_check_tag_table.
    private func handleiCCP(_ data: Span<UInt8>, _ body: Int, _ header: PNGImageHeader) {
        let readLength = min(81, chunkLength)
        guard chunkLength - readLength >= 2 + 5 + 4 else {  // LZ77Min
            return
        }
        var keywordLength = 0
        while keywordLength < 80 && keywordLength < readLength && data[body + keywordLength] != 0 {
            keywordLength += 1
        }
        guard keywordLength >= 1 && keywordLength <= 79, keywordLength + 1 < readLength,
            data[body + keywordLength + 1] == 0
        else {
            return
        }
        let compressed = data.extracting((body + keywordLength + 2)..<(body + chunkLength))
        guard var profileInflater = Inflater() else {
            return
        }
        var profile = [UInt8](repeating: 0, count: 132)
        var inputUsed = 0
        guard Self.inflateExactly(&profileInflater, compressed, &inputUsed, into: &profile, from: 0, to: 132) else {
            return
        }
        let profileLength = Int(Self.uint32(profile, 0))
        guard profileLength >= 132, profileLength <= Self.userChunkMallocMax else {
            return
        }
        guard !(profile[8] > 3 && profileLength & 3 != 0) else {
            return
        }
        let tagCount = Int(Self.uint32(profile, 128))
        guard tagCount <= 357_913_930, profileLength >= 132 + 12 * tagCount else {
            return
        }
        guard Self.uint32(profile, 64) < 0xffff, Self.uint32(profile, 36) == 0x6163_7370 else {
            return
        }
        switch Self.uint32(profile, 16) {
        case 0x5247_4220:  // 'RGB '
            guard header.hasColor else {
                return
            }
        case 0x4752_4159:  // 'GRAY'
            guard !header.hasColor else {
                return
            }
        default:
            return
        }
        switch Self.uint32(profile, 12) {
        case 0x6162_7374, 0x6c69_6e6b:  // 'abst', 'link'
            return
        default:
            break
        }
        switch Self.uint32(profile, 20) {
        case 0x5859_5a20, 0x4c61_6220:  // 'XYZ ', 'Lab '
            break
        default:
            return
        }
        let tagTableEnd = 132 + 12 * tagCount
        profile += [UInt8](repeating: 0, count: profileLength - 132)
        guard Self.inflateExactly(&profileInflater, compressed, &inputUsed, into: &profile, from: 132, to: tagTableEnd)
        else {
            return
        }
        for tag in 0..<tagCount {
            let tagStart = Int(Self.uint32(profile, 132 + 12 * tag + 4))
            let tagLength = Int(Self.uint32(profile, 132 + 12 * tag + 8))
            guard tagStart <= profileLength, tagLength <= profileLength - tagStart else {
                return
            }
        }
        guard
            Self.inflateExactly(&profileInflater, compressed, &inputUsed, into: &profile, from: tagTableEnd, to: profileLength)
        else {
            return
        }
        iccProfile = profile
        seenChunks.insert(Self.typeiCCP)
    }

    /// png_inflate_read: fills `output[start..<end]`, or returns false when the stream ends or fails first.
    private static func inflateExactly(
        _ inflater: inout Inflater, _ input: Span<UInt8>, _ inputUsed: inout Int, into output: inout [UInt8],
        from start: Int, to end: Int
    ) -> Bool {
        var filled = start
        while filled < end {
            var outputSpan = output.mutableSpan
            var target = outputSpan._mutatingExtracting(filled..<end)
            let result = inflater.inflate(from: input.extracting(inputUsed..<input.count), into: &target)
            inputUsed += result.bytesRead
            filled += result.bytesWritten
            switch result.status {
            case .ok:
                if result.bytesRead == 0 && result.bytesWritten == 0 {
                    return false
                }
            default:
                // png_handle_iCCP tests only that the output was filled: an error past it (the Adler-32 check of a
                // complete profile) keeps the profile.
                return filled == end
            }
        }
        return true
    }

    // MARK: Rows

    /// png_read_update_info and png_read_start_row, with the C++'s transforms: expand, strip 16, gray to RGB and
    /// gamma. `screenGamma` and `fileGamma` are what png_set_gamma stored, or nil when it stored nothing.
    func startRows(gamma: (screen: Int, file: Int)?) {
        guard let header else {
            return
        }
        let hasAlphaChannel = header.colorType & 4 != 0
        outputChannels = hasAlphaChannel || hasTransparency ? 4 : 3
        inflater = Inflater()

        // png_init_gamma_values and png_build_gamma_table.
        if let gamma, Self.isGammaSignificant(screen: gamma.screen, file: gamma.file) {
            let correction = Self.reciprocal2(gamma.screen, gamma.file)
            if header.bitDepth <= 8 {
                var table = [UInt8](repeating: 0, count: 256)
                for index in 0..<256 {
                    table[index] =
                        Self.isSignificant(correction) ? Self.gamma8BitCorrect(index, correction) : UInt8(index)
                }
                if header.colorType == PNGImageHeader.colorTypePalette {
                    // The palette is corrected once, and the rows are not.
                    for index in 0..<(3 * 256) {
                        palette[index] = table[Int(palette[index])]
                    }
                } else {
                    gammaTable = table
                }
            } else {
                var sigBit = header.hasColor
                    ? max(significantBits.red, significantBits.green, significantBits.blue) : significantBits.gray
                sigBit = sigBit > 0 && sigBit < 16 ? 16 - sigBit : 0
                let shift = min(max(sigBit, 16 - 11), 8)  // PNG_MAX_GAMMA_8
                gammaShift = shift
                gamma16Table = Self.build16To8Table(shift: shift, gamma: Self.reciprocal(correction))
            }
        }

        pass = 0
        rowNumber = 0
        passWidth = header.interlaced ? (header.width + PNGAdam7.increment[0] - 1) / PNGAdam7.increment[0] : header.width
        rowBuffer = [UInt8](repeating: 0, count: header.rowBytes(width: header.width) + 1)
        previousRow = rowBuffer
        rowFill = 0
        transformedRow = [UInt8](repeating: 0, count: outputChannels * header.width)
    }

    /// png_gamma_threshold(file, screen): png_muldiv, then png_gamma_significant.
    private static func isGammaSignificant(screen: Int, file: Int) -> Bool {
        let product = (Double(file) * Double(screen) / 100_000 + 0.5).rounded(.down)
        guard product <= 2_147_483_647, product >= -2_147_483_648 else {
            return true
        }
        return isSignificant(Int(product))
    }

    /// png_gamma_significant: PNG_GAMMA_THRESHOLD_FIXED is 5000.
    private static func isSignificant(_ value: Int) -> Bool {
        value < 100_000 - 5000 || value > 100_000 + 5000
    }

    /// png_reciprocal2.
    private static func reciprocal2(_ a: Int, _ b: Int) -> Int {
        guard a != 0 && b != 0 else {
            return 0
        }
        let value = (1e15 / Double(a) / Double(b) + 0.5).rounded(.down)
        return value <= 2_147_483_647 && value >= -2_147_483_648 ? Int(value) : 0
    }

    /// png_reciprocal.
    private static func reciprocal(_ a: Int) -> Int {
        let value = (1e10 / Double(a) + 0.5).rounded(.down)
        return value <= 2_147_483_647 && value >= -2_147_483_648 ? Int(value) : 0
    }

    /// png_gamma_8bit_correct.
    private static func gamma8BitCorrect(_ value: Int, _ gamma: Int) -> UInt8 {
        guard value > 0 && value < 255 else {
            return UInt8(value)
        }
        return UInt8(truncatingIfNeeded: Int((255 * pow(Double(value) / 255, Double(gamma) * 0.00001) + 0.5).rounded(.down)))
    }

    /// png_gamma_16bit_correct.
    private static func gamma16BitCorrect(_ value: Int, _ gamma: Int) -> Int {
        guard value > 0 && value < 65535 else {
            return value
        }
        return Int(UInt16(truncatingIfNeeded: Int((65535 * pow(Double(value) / 65535, Double(gamma) * 0.00001) + 0.5).rounded(.down))))
    }

    /// png_build_16to8_table, flattened: the entry for a 16-bit sample v is at v >> shift, and holds the high byte
    /// of the 16-bit output (png_do_chop takes it).
    private static func build16To8Table(shift: Int, gamma: Int) -> [UInt8] {
        let count = 1 << (16 - shift)
        let maximum = count - 1
        var table = [UInt8](repeating: 0xff, count: count)
        var last = 0
        for index in 0..<255 {
            let output = index * 257
            var bound = gamma16BitCorrect(output + 128, gamma)
            bound = (bound * maximum + 32768) / 65535 + 1
            while last < bound && last < count {
                table[last] = UInt8(output >> 8)
                last += 1
            }
        }
        return table
    }

    /// png_process_IDAT_data.
    private func inflateImageData(_ input: Span<UInt8>, _ handle: (PNGImageReaderEvent) -> PNGImageReaderReply) -> Bool {
        guard let header, var stream = inflater.take() else {
            return false
        }
        let result = inflateImageData(header, &stream, input, handle)
        inflater = consume stream
        return result
    }

    private func inflateImageData(
        _ header: PNGImageHeader, _ stream: inout Inflater, _ input: Span<UInt8>,
        _ handle: (PNGImageReaderEvent) -> PNGImageReaderReply
    ) -> Bool {
        var used = 0
        while used < input.count && !streamEnded {
            let rowLength = header.rowBytes(width: passWidth) + 1
            var buffer = rowBuffer.mutableSpan
            var target = buffer._mutatingExtracting(rowFill..<rowLength)
            let result = stream.inflate(from: input.extracting(used..<input.count), into: &target, flush: .sync)
            used += result.bytesRead
            if result.status != .ok && result.status != .streamEnd {
                streamEnded = true
                // After the last row this is "Truncated compressed data"; before it a data error is benign and
                // any other error fails the image.
                return rowsAreDone || result.status == .dataError
            }
            if result.bytesWritten > 0 || rowFill > 0 {
                if rowsAreDone {
                    // "Extra compressed data".
                    streamEnded = true
                    return true
                }
            }
            rowFill += result.bytesWritten
            if rowFill == rowLength {
                rowFill = 0
                if !processRow(header, handle) {
                    return false
                }
            }
            if result.status == .streamEnd {
                streamEnded = true
            }
        }
        return true
    }

    /// png_push_process_row.
    private func processRow(_ header: PNGImageHeader, _ handle: (PNGImageReaderEvent) -> PNGImageReaderReply) -> Bool {
        let rowBytes = header.rowBytes(width: passWidth)
        let filter = rowBuffer[0]
        if filter > 0 {
            guard filter < 5 else {
                return false
            }
            unfilter(filter, rowBytes, header.filterDistance)
        }
        for index in 0...rowBytes {
            previousRow[index] = rowBuffer[index]
        }
        transform(header)
        transformedRowPass = pass

        guard header.interlaced else {
            return push(handle, row: true)
        }
        // The push patterns of png_push_process_row, kept exactly: which image row each pass's row is reported for.
        switch pass {
        case 0:
            for _ in 0..<8 where pass == 0 {
                guard push(handle, row: true) else { return false }
            }
            if pass == 2 {
                for _ in 0..<4 where pass == 2 {
                    guard push(handle, row: false) else { return false }
                }
            }
            if pass == 4 && header.height <= 4 {
                for _ in 0..<2 where pass == 4 {
                    guard push(handle, row: false) else { return false }
                }
            }
            if pass == 6 && header.height <= 4 {
                guard push(handle, row: false) else { return false }
            }
        case 1:
            for _ in 0..<8 where pass == 1 {
                guard push(handle, row: true) else { return false }
            }
            if pass == 2 {
                for _ in 0..<4 where pass == 2 {
                    guard push(handle, row: false) else { return false }
                }
            }
        case 2:
            for _ in 0..<4 where pass == 2 {
                guard push(handle, row: true) else { return false }
            }
            for _ in 0..<4 where pass == 2 {
                guard push(handle, row: false) else { return false }
            }
            if pass == 4 {
                for _ in 0..<2 where pass == 4 {
                    guard push(handle, row: false) else { return false }
                }
            }
        case 3:
            for _ in 0..<4 where pass == 3 {
                guard push(handle, row: true) else { return false }
            }
            if pass == 4 {
                for _ in 0..<2 where pass == 4 {
                    guard push(handle, row: false) else { return false }
                }
            }
        case 4:
            for _ in 0..<2 where pass == 4 {
                guard push(handle, row: true) else { return false }
            }
            for _ in 0..<2 where pass == 4 {
                guard push(handle, row: false) else { return false }
            }
            if pass == 6 {
                guard push(handle, row: false) else { return false }
            }
        case 5:
            for _ in 0..<2 where pass == 5 {
                guard push(handle, row: true) else { return false }
            }
            if pass == 6 {
                guard push(handle, row: false) else { return false }
            }
        default:
            guard push(handle, row: true) else { return false }
            if pass == 6 {
                guard push(handle, row: false) else { return false }
            }
        }
        return true
    }

    /// png_push_have_row and png_read_push_finish_row.
    private func push(_ handle: (PNGImageReaderEvent) -> PNGImageReaderReply, row: Bool) -> Bool {
        guard let header else {
            return false
        }
        if row {
            switch handle(.row(index: rowNumber)) {
            case .proceed, .pause:
                break
            case .fail:
                return false
            }
        }
        rowNumber += 1
        if rowNumber < header.height || !header.interlaced {
            return true
        }
        rowNumber = 0
        for index in previousRow.indices {
            previousRow[index] = 0
        }
        // With interlace handling every pass has a row for each image row, so the loop libpng has here ends after
        // its first pass.
        pass += 1
        if (pass == 1 && header.width < 5) || (pass == 3 && header.width < 3) || (pass == 5 && header.width < 2) {
            pass += 1
        }
        if pass > 7 {
            pass -= 1
        }
        if pass < 7 {
            passWidth = (header.width + PNGAdam7.increment[pass] - 1 - PNGAdam7.start[pass]) / PNGAdam7.increment[pass]
        }
        return true
    }

    /// png_read_filter_row: sub, up, average and Paeth.
    private func unfilter(_ filter: UInt8, _ rowBytes: Int, _ distance: Int) {
        switch filter {
        case 1:
            if rowBytes > distance {
                for index in (1 + distance)...rowBytes {
                    rowBuffer[index] &+= rowBuffer[index - distance]
                }
            }
        case 2:
            if rowBytes > 0 {
                for index in 1...rowBytes {
                    rowBuffer[index] &+= previousRow[index]
                }
            }
        case 3:
            if rowBytes > 0 {
                for index in 1...rowBytes {
                    let left = index > distance ? Int(rowBuffer[index - distance]) : 0
                    rowBuffer[index] &+= UInt8((left + Int(previousRow[index])) >> 1)
                }
            }
        default:
            if rowBytes > 0 {
                for index in 1...rowBytes {
                    let a = index > distance ? Int(rowBuffer[index - distance]) : 0
                    let b = Int(previousRow[index])
                    let c = index > distance ? Int(previousRow[index - distance]) : 0
                    let p = a + b - c
                    let pa = abs(p - a)
                    let pb = abs(p - b)
                    let pc = abs(p - c)
                    let predictor = pa <= pb && pa <= pc ? a : (pb <= pc ? b : c)
                    rowBuffer[index] &+= UInt8(predictor)
                }
            }
        }
    }

    /// The sample of channel `channel` of pixel `x` at the file's bit depth (16-bit samples whole).
    private func sample(_ header: PNGImageHeader, _ x: Int, _ channel: Int) -> Int {
        let depth = header.bitDepth
        if depth == 16 {
            let offset = 1 + 2 * (x * header.channels + channel)
            return Int(rowBuffer[offset]) << 8 | Int(rowBuffer[offset + 1])
        }
        if depth == 8 {
            return Int(rowBuffer[1 + x * header.channels + channel])
        }
        let bit = x * depth
        let byte = Int(rowBuffer[1 + bit / 8])
        return (byte >> (8 - depth - bit % 8)) & ((1 << depth) - 1)
    }

    /// png_do_read_transformations for the C++'s transforms, then png_do_read_interlace.
    private func transform(_ header: PNGImageHeader) {
        let channels = outputChannels
        let depth = header.bitDepth
        let increment = header.interlaced && pass < 6 ? PNGAdam7.increment[pass] : 1
        for x in 0..<passWidth {
            var red = 0
            var green = 0
            var blue = 0
            var alpha = 255
            switch header.colorType {
            case PNGImageHeader.colorTypePalette:
                let index = sample(header, x, 0)
                red = Int(palette[3 * index])
                green = Int(palette[3 * index + 1])
                blue = Int(palette[3 * index + 2])
                alpha = index < transparencyCount ? Int(transparencyAlpha[index]) : 255
            case PNGImageHeader.colorTypeGray, PNGImageHeader.colorTypeGrayAlpha:
                let gray = sample(header, x, 0)
                if header.colorType == PNGImageHeader.colorTypeGrayAlpha {
                    alpha = sample(header, x, 1)
                } else if hasTransparency {
                    let mask = depth == 16 ? 0xffff : (1 << depth) - 1
                    alpha = gray == Int(transparentGray) & mask ? 0 : (depth == 16 ? 0xffff : 255)
                }
                let expanded = depth == 1 ? gray * 0xff : (depth == 2 ? gray * 0x55 : (depth == 4 ? gray * 0x11 : gray))
                red = expanded
                green = expanded
                blue = expanded
            default:
                red = sample(header, x, 0)
                green = sample(header, x, 1)
                blue = sample(header, x, 2)
                if header.colorType == PNGImageHeader.colorTypeRGBAlpha {
                    alpha = sample(header, x, 3)
                } else if hasTransparency {
                    let mask = depth == 16 ? 0xffff : 0xff
                    let transparent =
                        red == Int(transparentRed) & mask && green == Int(transparentGreen) & mask
                        && blue == Int(transparentBlue) & mask
                    alpha = transparent ? 0 : (depth == 16 ? 0xffff : 255)
                }
            }
            if depth == 16 {
                if let gamma16Table {
                    red = Int(gamma16Table[red >> gammaShift])
                    green = Int(gamma16Table[green >> gammaShift])
                    blue = Int(gamma16Table[blue >> gammaShift])
                } else {
                    red >>= 8
                    green >>= 8
                    blue >>= 8
                }
                alpha = header.colorType & 4 != 0 || hasTransparency ? alpha >> 8 : 255
            } else if let gammaTable {
                red = Int(gammaTable[red])
                green = Int(gammaTable[green])
                blue = Int(gammaTable[blue])
            }
            for repeatIndex in 0..<increment {
                let column = x * increment + repeatIndex
                guard column < header.width else {
                    break
                }
                let offset = column * channels
                transformedRow[offset] = UInt8(red)
                transformedRow[offset + 1] = UInt8(green)
                transformedRow[offset + 2] = UInt8(blue)
                if channels == 4 {
                    transformedRow[offset + 3] = UInt8(alpha)
                }
            }
        }
    }
}
