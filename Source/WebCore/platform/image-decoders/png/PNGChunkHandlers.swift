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

// The chunk handlers of the PNG reader: IHDR, PLTE, tRNS, sBIT and the start of the image data.

internal import WebCoreImageCodecLibraries

extension PNGImageReader {
    func beginImageData(_ handle: (PNGImageReaderEvent, Span<UInt8>) -> PNGImageReaderReply) -> PNGImageReaderReply {
        guard let header else {
            return .fail
        }
        if header.colorType == PNGImageHeader.colorTypePalette && !hasPLTE {
            return .fail
        }
        imageDataRemaining = chunkLength
        let typeBytes: [UInt8] = [0x49, 0x44, 0x41, 0x54] // "IDAT"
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
        return handle(.header, Span())
    }

    /// png_handle_unknown for a chunk on the keep list: a chunk over the malloc limit is skipped, and one with a bad
    /// CRC is still delivered.
    func deliverKeptChunk(
        _ data: Span<UInt8>,
        _ body: Int,
        _ handle: (PNGImageReaderEvent, Span<UInt8>) -> PNGImageReaderReply
    ) -> ChunkResult {
        let type = chunkType
        guard type == Self.typeacTL || type == Self.typefcTL || type == Self.typefdAT,
            chunkLength <= Self.userChunkMallocMax
        else {
            return .handled
        }
        // Appended into uninitialized capacity: no zero fill, and no index
        // arithmetic per byte.
        let chunk = data.extracting(body..<(body + chunkLength))
        var bytes: [UInt8] = []
        bytes.append(addingCapacity: chunkLength) { output in
            for index in chunk.indices {
                output.append(chunk[index])
            }
        }
        switch handle(.chunk(type: type, data: bytes), Span()) {
        case .proceed, .pause:
            return .handled
        case .fail:
            return .failed
        }
    }

    func handleChunk(
        _ data: Span<UInt8>,
        _ handle: (PNGImageReaderEvent, Span<UInt8>) -> PNGImageReaderReply
    ) -> ChunkResult {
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
                let paletteOK =
                    header.colorType != PNGImageHeader.colorTypePalette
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

    func isKnown(_ type: UInt32) -> Bool {
        [
            Self.typeIHDR, Self.typePLTE, Self.typeIDAT, Self.typeIEND, Self.typetRNS, Self.typegAMA, Self.typesRGB,
            Self.typecHRM, Self.typeiCCP, Self.typesBIT, Self.typebKGD,
        ]
        .contains(type) || Self.otherKnownChunks.contains(type)
    }

    /// The table checks for gAMA, sRGB, cHRM, sBIT and iCCP: before PLTE and IDAT, once, and the length.
    func ancillaryPositionOK(_ type: UInt32, minLength: Int, maxLength: Int) -> Bool {
        !hasPLTE && !hasIDAT && !seenChunks.contains(type) && chunkLength >= minLength && chunkLength <= maxLength
    }

    /// png_handle_IHDR and png_check_IHDR.
    func handleIHDR(_ data: Span<UInt8>, _ body: Int) -> Bool {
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
            width: Int(width),
            height: Int(height),
            bitDepth: bitDepth,
            colorType: colorType,
            interlaced: interlace == 1
        )
        return true
    }

    /// png_handle_PLTE: its errors are critical for a palette image only.
    func handlePLTE(_ data: Span<UInt8>, _ body: Int, _ header: PNGImageHeader, _ crcOK: Bool) -> Bool {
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
    func handletRNS(_ data: Span<UInt8>, _ body: Int, _ header: PNGImageHeader, _ crcOK: Bool) {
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
    func handlesBIT(_ data: Span<UInt8>, _ body: Int, _ header: PNGImageHeader, _ crcOK: Bool) {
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
}
