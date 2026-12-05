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

// The gamma of the PNG reader: the transforms a row gets and the tables that correct it.

internal import WebCoreImageCodecLibraries

#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#elseif hasFeature(Embedded)
// Embedded Swift has no Glibc overlay; the C library is its Clang module.
internal import SwiftGlibc
#endif

extension PNGImageReader {
    /// png_read_update_info and png_read_start_row, with the transforms: expand, strip 16, gray to RGB and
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
                var sigBit =
                    header.hasColor
                    ? max(significantBits.red, significantBits.green, significantBits.blue) : significantBits.gray
                sigBit = sigBit > 0 && sigBit < 16 ? 16 - sigBit : 0
                let shift = min(max(sigBit, 16 - 11), 8) // PNG_MAX_GAMMA_8
                gammaShift = shift
                gamma16Table = Self.build16To8Table(shift: shift, gamma: Self.reciprocal(correction))
            }
        }

        if header.colorType == PNGImageHeader.colorTypePalette {
            // Read once, as locals.
            let colors = palette
            let alphas = transparencyAlpha
            let alphaCount = transparencyCount
            paletteWords = (0..<256)
                .map { index in
                    let alpha: UInt8 = index < alphaCount ? alphas[index] : 255
                    return UInt32(colors[3 * index]) | UInt32(colors[3 * index + 1]) << 8
                        | UInt32(colors[3 * index + 2]) << 16 | UInt32(alpha) << 24
                }
        }

        pass = 0
        rowNumber = 0
        passWidth = header.interlaced ? (header.width + PNGAdam7.increment[0] - 1) / PNGAdam7.increment[0] : header.width
        buffers.row = [UInt8](repeating: 0, count: header.rowBytes(width: header.width) + 1)
        buffers.previous = buffers.row
        rowFill = 0
        buffers.transformed = [UInt8](repeating: 0, count: outputChannels * header.width)
        plan = PNGTransformPlan(self)
    }

    /// png_gamma_threshold(file, screen): png_muldiv, then png_gamma_significant.
    static func isGammaSignificant(screen: Int, file: Int) -> Bool {
        let product = (Double(file) * Double(screen) / 100_000 + 0.5).rounded(.down)
        guard product <= 2_147_483_647, product >= -2_147_483_648 else {
            return true
        }
        return isSignificant(Int(product))
    }

    /// png_gamma_significant: PNG_GAMMA_THRESHOLD_FIXED is 5000.
    static func isSignificant(_ value: Int) -> Bool {
        value < 100_000 - 5000 || value > 100_000 + 5000
    }

    /// png_reciprocal2.
    static func reciprocal2(_ a: Int, _ b: Int) -> Int {
        guard a != 0 && b != 0 else {
            return 0
        }
        let value = (1e15 / Double(a) / Double(b) + 0.5).rounded(.down)
        return value <= 2_147_483_647 && value >= -2_147_483_648 ? Int(value) : 0
    }

    /// png_reciprocal.
    static func reciprocal(_ a: Int) -> Int {
        let value = (1e10 / Double(a) + 0.5).rounded(.down)
        return value <= 2_147_483_647 && value >= -2_147_483_648 ? Int(value) : 0
    }

    /// png_gamma_8bit_correct.
    static func gamma8BitCorrect(_ value: Int, _ gamma: Int) -> UInt8 {
        guard value > 0 && value < 255 else {
            return UInt8(value)
        }
        return UInt8(truncatingIfNeeded: Int((255 * pow(Double(value) / 255, Double(gamma) * 0.00001) + 0.5).rounded(.down)))
    }

    /// png_gamma_16bit_correct.
    static func gamma16BitCorrect(_ value: Int, _ gamma: Int) -> Int {
        guard value > 0 && value < 65535 else {
            return value
        }
        return Int(UInt16(truncatingIfNeeded: Int((65535 * pow(Double(value) / 65535, Double(gamma) * 0.00001) + 0.5).rounded(.down))))
    }

    /// png_build_16to8_table, flattened: the entry for a 16-bit sample v is at v >> shift, and holds the high byte
    /// of the 16-bit output (png_do_chop takes it).
    static func build16To8Table(shift: Int, gamma: Int) -> [UInt8] {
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
}
