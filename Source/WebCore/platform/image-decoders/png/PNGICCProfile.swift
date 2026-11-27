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

// The iCCP chunk of the PNG reader: the profile and the header checks libpng makes of it.

internal import WebCoreImageCodecLibraries

extension PNGImageReader {
    /// png_handle_iCCP with png_icc_check_length, png_icc_check_header and png_icc_check_tag_table.
    func handleiCCP(_ data: Span<UInt8>, _ body: Int, _ header: PNGImageHeader) {
        let readLength = min(81, chunkLength)
        guard chunkLength - readLength >= 2 + 5 + 4 else { // LZ77Min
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
        case 0x5247_4220: // 'RGB '
            guard header.hasColor else {
                return
            }
        case 0x4752_4159: // 'GRAY'
            guard !header.hasColor else {
                return
            }
        default:
            return
        }
        switch Self.uint32(profile, 12) {
        case 0x6162_7374, 0x6c69_6e6b: // 'abst', 'link'
            return
        default:
            break
        }
        switch Self.uint32(profile, 20) {
        case 0x5859_5a20, 0x4c61_6220: // 'XYZ ', 'Lab '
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
    static func inflateExactly(
        _ inflater: inout Inflater,
        _ input: Span<UInt8>,
        _ inputUsed: inout Int,
        into output: inout [UInt8],
        from start: Int,
        to end: Int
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
}
