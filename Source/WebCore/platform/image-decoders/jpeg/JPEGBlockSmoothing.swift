// Translated from libjpeg-turbo 3.1.4.1's jdcoefct.c.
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
// Block smoothing (jdcoefct.c).

extension JPEGDecompressor {
    // MARK: - Block smoothing (jdcoefct.c)

    /// SAVED_COEFS: the coef_bits entries kept for smoothing, per component.
    static let savedCoefficients = 10
    /// Natural-order positions of the first 9 zigzag-order coefficients and the weights of the 25 DC values that
    /// estimate them, DC01 to DC25 (a 5x5 neighbourhood in reading order).
    static let ac01Smooth: InlineArray<25, Int> = [
        -1, -1, 0, 1, 1, -3, 13, 0, -13, 3, -3, 38, 0, -38, 3, -3, 13, 0, -13, 3, -1, -1, 0, 1, 1,
    ]
    static let ac01Plain: InlineArray<25, Int> = [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, -7, 50, 0, -50, 7, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0]
    static let ac10Smooth: InlineArray<25, Int> = [
        -1, -3, -3, -3, -1, -1, 13, 38, 13, -1, 0, 0, 0, 0, 0, 1, -13, -38, -13, 1, 1, 3, 3, 3, 1,
    ]
    static let ac10Plain: InlineArray<25, Int> = [0, 0, -7, 0, 0, 0, 0, 50, 0, 0, 0, 0, 0, 0, 0, 0, 0, -50, 0, 0, 0, 0, 7, 0, 0]
    static let ac20Smooth: InlineArray<25, Int> = [0, 0, 1, 0, 0, 0, 2, 7, 2, 0, 0, -5, -14, -5, 0, 0, 2, 7, 2, 0, 0, 0, 1, 0, 0]
    static let ac20Plain: InlineArray<25, Int> = [0, 0, -1, 0, 0, 0, 0, 13, 0, 0, 0, 0, -24, 0, 0, 0, 0, 13, 0, 0, 0, 0, -1, 0, 0]
    static let ac11Smooth: InlineArray<25, Int> = [-1, 0, 0, 0, 1, 0, 9, 0, -9, 0, 0, 0, 0, 0, 0, 0, -9, 0, 9, 0, 1, 0, 0, 0, -1]
    static let ac11Plain: InlineArray<25, Int> = [0, -1, 0, 1, 0, -1, 10, 0, -10, 1, 0, 0, 0, 0, 0, 1, -10, 0, 10, -1, 0, 1, 0, -1, 0]
    static let ac02Smooth: InlineArray<25, Int> = [0, 0, 0, 0, 0, 0, 2, -5, 2, 0, 1, 7, -14, 7, 1, 0, 2, -5, 2, 0, 0, 0, 0, 0, 0]
    static let ac02Plain: InlineArray<25, Int> = [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, -1, 13, -24, 13, -1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0]
    static let ac03Weights: InlineArray<25, Int> = [0, 0, 0, 0, 0, 0, 1, 0, -1, 0, 0, 2, 0, -2, 0, 0, 1, 0, -1, 0, 0, 0, 0, 0, 0]
    static let ac12Weights: InlineArray<25, Int> = [0, 0, 0, 0, 0, 0, 1, -3, 1, 0, 0, 0, 0, 0, 0, 0, -1, 3, -1, 0, 0, 0, 0, 0, 0]
    static let ac21Weights: InlineArray<25, Int> = [0, 0, 0, 0, 0, 0, 1, 0, -1, 0, 0, -3, 0, 3, 0, 0, 1, 0, -1, 0, 0, 0, 0, 0, 0]
    static let ac30Weights: InlineArray<25, Int> = [0, 0, 0, 0, 0, 0, 1, 2, 1, 0, 0, 0, 0, 0, 0, 0, -1, -2, -1, 0, 0, 0, 0, 0, 0]
    static let dcWeights: InlineArray<25, Int> = [
        -2, -6, -8, -6, -2, -6, 6, 42, 6, -6, -8, 42, 152, 42, -8, -6, 6, 42, 6, -6, -2, -6, -8, -6, -2,
    ]

    /// smoothing_ok: whether block smoothing is applicable and safe, latching the coef_bits the input has reached.
    func smoothingOK() -> Bool {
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
            // All components' quantization values must already be latched.
            guard quantLatched & (1 << ci) != 0 else {
                return false
            }
            let quant = latchedQuantTables[ci]
            // Verify DC & first 9 AC quantizers are nonzero to avoid zero-divide.
            for position in [0, 1, 8, 16, 9, 2, 3, 10, 17, 24] where quant[position] == 0 {
                return false
            }
            // DC values must be at least partly known for all components.
            let current = ci * 64
            let previous = (ci + count) * 64
            if coefBits[current] < 0 {
                return false
            }
            coefBitsLatch[ci * saved] = coefBits[current]
            // Block smoothing is helpful if some AC coefficients remain inaccurate.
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

    /// `dividend / divisor` for a dividend >= 0 and a divisor in 1...2^24 (a quantizer, at most 2^16 - 1, times 256):
    /// in 32 bits when the dividend fits, which gives the same quotient and is the cheaper divide; the numerator is
    /// up to 2^44, so a larger dividend takes the 64-bit one.
    @inline(always)
    static func divide(_ dividend: Int, by divisor: Int) -> Int {
        if dividend < 1 << 30 {
            return Int(Int32(truncatingIfNeeded: dividend) / Int32(truncatingIfNeeded: divisor))
        }
        return dividend / divisor
    }

    /// The estimate of a coefficient from `numerator` (already times Q00) and its quantizer.
    static func smoothingPrediction(_ quantizer: Int, _ numerator: Int, _ al: Int) -> Int {
        if numerator >= 0 {
            var prediction = Self.divide((quantizer << 7) + numerator, by: quantizer << 8)
            if al > 0 && prediction >= 1 << al {
                prediction = (1 << al) - 1
            }
            return prediction
        }
        var prediction = Self.divide((quantizer << 7) - numerator, by: quantizer << 8)
        if al > 0 && prediction >= 1 << al {
            prediction = (1 << al) - 1
        }
        return -prediction
    }

    /// The 25-term weighted sum of the DC neighbourhood. |weight| <= 152 and |DC| <= 2^15, so the sum stays under
    /// 2^28 and none of the arithmetic can overflow.
    @inline(always)
    static func dot(_ weights: InlineArray<25, Int>, _ d: InlineArray<25, Int>) -> Int {
        var sum = 0
        for index in 0..<25 {
            sum &+= weights[index] &* d[index]
        }
        return sum
    }

    /// Replaces the coefficient at `position` with its estimate when it is still zero and not known to be fully
    /// accurate (`al` is its coef_bits entry).
    @inline(always)
    static func estimate(
        _ workspace: inout InlineArray<64, Int16>,
        _ position: Int,
        _ al: Int,
        _ quantizer: Int,
        _ q00: Int,
        _ weights: InlineArray<25, Int>,
        _ d: InlineArray<25, Int>
    ) {
        if al != 0 && workspace[position] == 0 {
            // q00 <= 65535 and |dot| < 2^28, so the product cannot overflow.
            let prediction = smoothingPrediction(quantizer, q00 &* dot(weights, d), al)
            workspace[position] = Int16(truncatingIfNeeded: prediction)
        }
    }

    /// decompress_smooth_data: decompress_data with the first 9 AC coefficients (and the DC, when no AC is known)
    /// estimated from the DC values of a block and its 24 neighbours.
    func decompressSmoothData(_ encoded: Span<UInt8>) throws(JPEGStop) {
        let lastIMCURow = totalIMCURows - 1
        // Force some input to be done if we are getting ahead of the input.
        while inputScanNumber <= outputScanNumber && !eoiReached {
            if inputScanNumber == outputScanNumber {
                // If input is working on current scan, we ordinarily want it to have completed the
                // current row. But if input scan is DC, we want it to keep two rows ahead so that next two block
                // rows' DC values are up to date.
                let delta = ss == 0 ? 2 : 0
                if inputIMCURow > outputIMCURow + delta {
                    break
                }
            }
            _ = try consumeInput(encoded)
        }
        let saved = Self.savedCoefficients
        let count = components.count
        let row = outputIMCURow
        let image = wholeImage
        let coefficients = image.span
        var d = InlineArray<25, Int>(repeating: 0)
        // The planes are taken out of the class for all the components' blocks; nothing below reads `planes`.
        var allPlanes = planes
        planes = []
        let offsets = planeOffsets
        var plane = allPlanes.mutableSpan
        // OK, output from the virtual arrays.
        for ci in 0..<count {
            let component = components[ci]
            let vSamp = component.vSampFactor
            // Count non-dummy DCT block rows in this iMCU row.
            var blockRows = vSamp
            if row >= lastIMCURow {
                // NB: can't use last_row_height here; it is input-side-dependent!
                blockRows = component.heightInBlocks % vSamp
                if blockRows == 0 {
                    blockRows = vSamp
                }
            }
            // If the current scan is incomplete, then we use the component-dependent info from the
            // previous scan.
            let bits = row > lastGoodIMCURow ? (ci + count) * saved : ci * saved
            let al = InlineArray<10, Int> { coefBitsLatch[bits + $0] }
            // We only do DC interpolation if no AC coefficient data is available.
            var changeDC = true
            for index in 1...9 where al[index] != -1 {
                changeDC = false
            }
            let quant = latchedQuantTables[ci]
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
            let w01 = changeDC ? Self.ac01Smooth : Self.ac01Plain
            let w10 = changeDC ? Self.ac10Smooth : Self.ac10Plain
            let w20 = changeDC ? Self.ac20Smooth : Self.ac20Plain
            let w11 = changeDC ? Self.ac11Smooth : Self.ac11Plain
            let w02 = changeDC ? Self.ac02Smooth : Self.ac02Plain
            let w03 = Self.ac03Weights
            let w12 = Self.ac12Weights
            let w21 = Self.ac21Weights
            let w30 = Self.ac30Weights
            let wDC = Self.dcWeights
            let width = wholeImageBlockWidth[ci]
            let base = wholeImageBase[ci]
            let imageBlockRows = blockRows * totalIMCURows
            let allMultipliers = multipliers
            let multiplier = allMultipliers.span.extracting(ci * 64..<(ci * 64 + 64))
            let planeWidth = planeWidths[ci]
            let planeStart = offsets[ci]
            func dcValue(_ blockRow: Int, _ column: Int) -> Int {
                Int(coefficients[base + (blockRow * width + column) * 64])
            }
            // Loop over all DCT blocks to be processed.
            for blockRow in 0..<blockRows {
                let imageBlockRow = row * blockRows + blockRow
                // The array row of the iMCU row's block row, and of the neighbours the C pointers pick.
                let current = row * vSamp + blockRow
                let previous = imageBlockRow > 0 ? current - 1 : current
                let previousPrevious = imageBlockRow > 1 ? current - 2 : previous
                let next = imageBlockRow < imageBlockRows - 1 ? current + 1 : current
                let nextNext = imageBlockRow < imageBlockRows - 2 ? current + 2 : next
                // We fetch the surrounding DC values using a sliding-register approach. Initialize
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
                    // Fetch current DCT block into workspace so we can modify it.
                    let offset = base + (current * width + blockNum) * 64
                    let block = coefficients.extracting(offset..<(offset + 64))
                    var workspace = InlineArray<64, Int16> { block[$0] }
                    // Update DC values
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
                    // An estimate is applied only if the coefficient is still zero and is not known
                    // to be fully accurate.
                    Self.estimate(&workspace, 1, al[1], q01, q00, w01, d)
                    Self.estimate(&workspace, 8, al[2], q10, q00, w10, d)
                    Self.estimate(&workspace, 16, al[3], q20, q00, w20, d)
                    Self.estimate(&workspace, 9, al[4], q11, q00, w11, d)
                    Self.estimate(&workspace, 2, al[5], q02, q00, w02, d)
                    if changeDC {
                        Self.estimate(&workspace, 3, al[6], q03, q00, w03, d)
                        Self.estimate(&workspace, 10, al[7], q12, q00, w12, d)
                        Self.estimate(&workspace, 17, al[8], q21, q00, w21, d)
                        Self.estimate(&workspace, 24, al[9], q30, q00, w30, d)
                        // coef_bits[0] is non-negative. Otherwise this function would not be called.
                        // q00 <= 65535 and |dot| < 2^28 (|weight| <= 152, |DC| <= 2^15), so the product cannot
                        // overflow.
                        let prediction = Self.smoothingPrediction(q00, q00 &* Self.dot(wDC, d), 0)
                        workspace[0] = Int16(truncatingIfNeeded: prediction)
                    }
                    // OK, do the IDCT
                    Self.inverseDCT(
                        workspace.span,
                        multiplier,
                        into: &plane,
                        at: planeStart + current * 8 * planeWidth + blockNum * 8,
                        width: planeWidth
                    )
                    // Advance for next column
                    for base in stride(from: 0, to: 25, by: 5) {
                        for index in 0..<4 {
                            d[base + index] = d[base + index + 1]
                        }
                    }
                }
            }
        }
        planes = allPlanes
        outputIMCURow += 1
    }
}
