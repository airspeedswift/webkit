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
    /// A row is ready for image row `index` (the row callback with a non-null row); the handler's span is the
    /// transformed row, `passWidth` pixels of `outputChannels` bytes (empty for the other events).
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

/// What libpng's progressive reader does without libpng.
///
/// The chunks are read from `position` on: a chunk other than IDAT once its data and CRC are all there, IDAT data as
/// it arrives. Rows are unfiltered, transformed to 8-bit RGB or RGBA as the C++'s transforms ask, and reported with
/// the image row libpng's push patterns give them.
final class PNGImageReader {
    enum Phase {
        case signature
        case chunkHeader
        case chunkData
        case imageData
        case imageDataCRC
        /// An IHDR header with a length other than 13, read after the image data: libpng fails at the next byte.
        case invalidIHDRLength
        case done
    }

    enum ChunkResult {
        case handled
        case failed
        case complete
    }

    static let signature: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
    static let maxChunkLength = 0x7fff_ffff  // PNG_UINT_31_MAX
    static let userLimit = 1_000_000  // PNG_USER_WIDTH_MAX, PNG_USER_HEIGHT_MAX
    static let userChunkMallocMax = 1_000_000_000  // pngusr.dfa

    static func type(_ name: String) -> UInt32 {
        var value: UInt32 = 0
        for byte in name.utf8 {
            value = value << 8 | UInt32(byte)
        }
        return value
    }

    static let typeIHDR = type("IHDR")
    static let typePLTE = type("PLTE")
    static let typeIDAT = type("IDAT")
    static let typeIEND = type("IEND")
    static let typetRNS = type("tRNS")
    static let typegAMA = type("gAMA")
    static let typesRGB = type("sRGB")
    static let typecHRM = type("cHRM")
    static let typeiCCP = type("iCCP")
    static let typesBIT = type("sBIT")
    static let typebKGD = type("bKGD")
    static let typeacTL = type("acTL")
    static let typefcTL = type("fcTL")
    static let typefdAT = type("fdAT")

    /// libpng's other known chunks with handlers in this build: they need IHDR first, and have no effect on what
    /// the C++ reads.
    static let otherKnownChunks: [UInt32] = [
        type("cICP"), type("mDCV"), type("eXIf"), type("cLLI"), type("tEXt"), type("zTXt"), type("iTXt"),
        type("hIST"), type("pHYs"), type("sPLT"), type("tIME"), type("oFFs"), type("pCAL"), type("sCAL"),
    ]

    /// An APNG frame's stream: png_set_crc_action(PNG_CRC_QUIET_USE, PNG_CRC_QUIET_USE) computes no CRC at all.
    let ignoresCRC: Bool

    init(ignoresCRC: Bool = false) {
        self.ignoresCRC = ignoresCRC
    }

    /// How far the data has been read (the C++'s read offset).
    var position = 0
    var phase = Phase.signature
    var chunkLength = 0
    var chunkType: UInt32 = 0
    var imageDataRemaining = 0
    var imageDataCRC: UInt32 = 0

    var header: PNGImageHeader?
    /// PLTE, 256 entries of RGB (png_ptr->palette is calloc'd at 256), `paletteCount` of them read.
    var palette = [UInt8](repeating: 0, count: 3 * 256)
    var paletteCount = 0
    var hasTransparency = false
    var transparencyAlpha = [UInt8](repeating: 0xff, count: 256)
    var transparencyCount = 0
    var transparentGray: UInt16 = 0
    var transparentRed: UInt16 = 0
    var transparentGreen: UInt16 = 0
    var transparentBlue: UInt16 = 0
    /// A stored gAMA's value (png_get_gAMA_fixed).
    var fileGamma: Int?
    /// png_ptr->sig_bit: red, green, blue and gray.
    var significantBits: (red: Int, green: Int, blue: Int, gray: Int) = (0, 0, 0, 0)
    /// A profile libpng keeps (png_get_iCCP).
    var iccProfile: [UInt8]?

    var seenChunks = Set<UInt32>()
    var hasPLTE = false
    var hasIDAT = false
    var afterIDAT = false
    var streamEnded = false

    var inflater: Inflater?

    // The row state (png_ptr->pass, row_number, num_rows, iwidth, row_buf, prev_row).
    var pass = 0
    var rowNumber = 0
    var passWidth = 0
    /// `buffers.row` receives the inflated row, `buffers.previous` is the row before it and `buffers.transformed` the
    /// transformed row.
    var buffers = PNGRowBuffers()
    var rowFill = 0

    // The transforms, set by `startRows`.
    var outputChannels = 3
    var plan = PNGTransformPlan()
    var gammaTable: [UInt8]?
    var gamma16Table: [UInt8]?
    var gammaShift = 0
    /// For a palette image, the 256 entries of the palette as words, R, G, B, A in memory order, gamma and tRNS
    /// applied: what `transform8BitRow` writes for an index.
    var paletteWords: [UInt32] = []

    /// The transformed row: `passWidth` pixels of `outputChannels` bytes, as png_do_read_interlace leaves it (each
    /// pixel of an interlaced pass repeated over its pass's increment).
    /// The pass `transformedRow` belongs to (png_ptr->pass, at the row callback).
    var transformedRowPass = 0
    /// Whether the transforms leave the unfiltered row as it is, so the transformed row is read from the unfiltered
    /// row (`previousRow` after its filter byte, until the next row) and `transformedRow` is not written.
    var transformedRowIsUnfilteredRow = false

    var rowsAreDone: Bool {
        guard let header else {
            return false
        }
        return header.interlaced ? pass > 6 : rowNumber >= header.height
    }

    // MARK: Reading

    /// png_process_data over the bytes past `position`.
    func process(
        _ data: Span<UInt8>, _ handle: (PNGImageReaderEvent, Span<UInt8>) -> PNGImageReaderReply
    ) -> PNGImageReaderResult {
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
                    let readAfterImageData = hasIDAT && !afterIDAT
                    if readAfterImageData {
                        // A chunk other than IDAT ends the image data, which must have ended.
                        guard streamEnded else {
                            return .failed
                        }
                        afterIDAT = true
                    }
                    // png_push_read_chunk tests IHDR's length as soon as it has the chunk's header, before its data
                    // and CRC arrive. The header after the image data was read by png_push_read_IDAT, and the test
                    // runs only when png_process_data has a byte left after it.
                    if chunkType == Self.typeIHDR && chunkLength != 13 {
                        guard readAfterImageData else {
                            return .failed
                        }
                        phase = .invalidIHDRLength
                        continue
                    }
                    phase = .chunkData
                }
            case .invalidIHDRLength:
                guard position < data.count else {
                    return .needMoreData
                }
                return .failed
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

    static func uint32(_ data: [UInt8], _ offset: Int) -> UInt32 {
        UInt32(data[offset]) << 24 | UInt32(data[offset + 1]) << 16 | UInt32(data[offset + 2]) << 8
            | UInt32(data[offset + 3])
    }

    static func uint32(_ data: Span<UInt8>, _ offset: Int) -> UInt32 {
        UInt32(data[offset]) << 24 | UInt32(data[offset + 1]) << 16 | UInt32(data[offset + 2]) << 8
            | UInt32(data[offset + 3])
    }

    static func uint16(_ data: Span<UInt8>, _ offset: Int) -> UInt16 {
        UInt16(data[offset]) << 8 | UInt16(data[offset + 1])
    }

    /// check_chunk_name: four ASCII letters, the third (the reserved bit) upper case.
    static func isValidType(_ type: UInt32) -> Bool {
        for shift in stride(from: 24, through: 0, by: -8) {
            let byte = UInt8(truncatingIfNeeded: type >> UInt32(shift))
            guard (0x41...0x5A).contains(byte) || (shift != 8 && (0x61...0x7A).contains(byte)) else {
                return false
            }
        }
        return true
    }

    static func isCritical(_ type: UInt32) -> Bool {
        type & 0x2000_0000 == 0
    }

    func crcMatches(_ data: Span<UInt8>) -> Bool {
        if ignoresCRC {
            return true
        }
        var crc = CRC32.update(0, with: data.extracting((position - 4)..<position))
        crc = CRC32.update(crc, with: data.extracting(position..<(position + chunkLength)))
        return Self.uint32(data, position + chunkLength) == crc
    }
}

/// The three row arrays of a reader, moved out of it as one value for a row's work.
struct PNGRowBuffers {
    var row: [UInt8] = []
    var previous: [UInt8] = []
    var transformed: [UInt8] = []
}

/// What `transform` reads of the reader, fixed once `startRows` has run: a reference read once per row in place of a
/// dozen stored properties of the reader, each copied (and so retained) per row.
final class PNGTransformPlan {
    let palette: [UInt8]
    let paletteWords: [UInt32]
    let transparencyAlpha: [UInt8]
    let transparencyCount: Int
    let transparentGray: UInt16
    let transparentRed: UInt16
    let transparentGreen: UInt16
    let transparentBlue: UInt16
    let hasTransparency: Bool
    let gammaTable: [UInt8]?
    /// `gammaTable`, or empty without one: read through a span without an optional.
    let gammaLookup: [UInt8]
    let gamma16Table: [UInt8]?
    let gammaShift: Int

    init() {
        palette = []
        paletteWords = []
        transparencyAlpha = []
        transparencyCount = 0
        transparentGray = 0
        transparentRed = 0
        transparentGreen = 0
        transparentBlue = 0
        hasTransparency = false
        gammaTable = nil
        gammaLookup = []
        gamma16Table = nil
        gammaShift = 0
    }

    init(_ reader: PNGImageReader) {
        palette = reader.palette
        paletteWords = reader.paletteWords
        transparencyAlpha = reader.transparencyAlpha
        transparencyCount = reader.transparencyCount
        transparentGray = reader.transparentGray
        transparentRed = reader.transparentRed
        transparentGreen = reader.transparentGreen
        transparentBlue = reader.transparentBlue
        hasTransparency = reader.hasTransparency
        gammaTable = reader.gammaTable
        gammaLookup = reader.gammaTable ?? []
        gamma16Table = reader.gamma16Table
        gammaShift = reader.gammaShift
    }
}
