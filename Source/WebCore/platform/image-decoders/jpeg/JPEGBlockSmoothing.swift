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
// Block smoothing (jdcoefct.c).

extension JPEGDecompressor {
    // MARK: - Block smoothing (jdcoefct.c)

    /// SAVED_COEFS: the coef_bits entries kept for smoothing, per component.
    static let savedCoefficients = 10
    /// Natural-order positions of the first 9 zigzag-order coefficients and the weights of the 25 DC values that
    /// estimate them, DC01 to DC25 (a 5x5 neighbourhood in reading order).
    static let ac01Smooth = [-1, -1, 0, 1, 1, -3, 13, 0, -13, 3, -3, 38, 0, -38, 3, -3, 13, 0, -13, 3, -1, -1, 0, 1, 1]
    static let ac01Plain = [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, -7, 50, 0, -50, 7, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0]
    static let ac10Smooth = [-1, -3, -3, -3, -1, -1, 13, 38, 13, -1, 0, 0, 0, 0, 0, 1, -13, -38, -13, 1, 1, 3, 3, 3, 1]
    static let ac10Plain = [0, 0, -7, 0, 0, 0, 0, 50, 0, 0, 0, 0, 0, 0, 0, 0, 0, -50, 0, 0, 0, 0, 7, 0, 0]
    static let ac20Smooth = [0, 0, 1, 0, 0, 0, 2, 7, 2, 0, 0, -5, -14, -5, 0, 0, 2, 7, 2, 0, 0, 0, 1, 0, 0]
    static let ac20Plain = [0, 0, -1, 0, 0, 0, 0, 13, 0, 0, 0, 0, -24, 0, 0, 0, 0, 13, 0, 0, 0, 0, -1, 0, 0]
    static let ac11Smooth = [-1, 0, 0, 0, 1, 0, 9, 0, -9, 0, 0, 0, 0, 0, 0, 0, -9, 0, 9, 0, 1, 0, 0, 0, -1]
    static let ac11Plain = [0, -1, 0, 1, 0, -1, 10, 0, -10, 1, 0, 0, 0, 0, 0, 1, -10, 0, 10, -1, 0, 1, 0, -1, 0]
    static let ac02Smooth = [0, 0, 0, 0, 0, 0, 2, -5, 2, 0, 1, 7, -14, 7, 1, 0, 2, -5, 2, 0, 0, 0, 0, 0, 0]
    static let ac02Plain = [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, -1, 13, -24, 13, -1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0]
    static let ac03Weights = [0, 0, 0, 0, 0, 0, 1, 0, -1, 0, 0, 2, 0, -2, 0, 0, 1, 0, -1, 0, 0, 0, 0, 0, 0]
    static let ac12Weights = [0, 0, 0, 0, 0, 0, 1, -3, 1, 0, 0, 0, 0, 0, 0, 0, -1, 3, -1, 0, 0, 0, 0, 0, 0]
    static let ac21Weights = [0, 0, 0, 0, 0, 0, 1, 0, -1, 0, 0, -3, 0, 3, 0, 0, 1, 0, -1, 0, 0, 0, 0, 0, 0]
    static let ac30Weights = [0, 0, 0, 0, 0, 0, 1, 2, 1, 0, 0, 0, 0, 0, 0, 0, -1, -2, -1, 0, 0, 0, 0, 0, 0]
    static let dcWeights = [-2, -6, -8, -6, -2, -6, 6, 42, 6, -6, -8, 42, 152, 42, -8, -6, 6, 42, 6, -6, -2, -6, -8, -6, -2]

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
            guard let quant = components[ci].quantTable else {
                return false
            }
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

    /// The estimate of a coefficient from `numerator` (already times Q00) and its quantizer.
    static func smoothingPrediction(_ quantizer: Int, _ numerator: Int, _ al: Int) -> Int {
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
    func decompressSmoothData() throws(JPEGStop) {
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
            _ = try consumeInput()
        }
        let saved = Self.savedCoefficients
        let count = components.count
        let row = outputIMCURow
        var workspace = [Int16](repeating: 0, count: 64)
        var d = [Int](repeating: 0, count: 25)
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
            func coefBit(_ index: Int) -> Int {
                coefBitsLatch[bits + index]
            }
            // We only do DC interpolation if no AC coefficient data is available.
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
            let base = wholeImageBase[ci]
            let imageBlockRows = blockRows * totalIMCURows
            func dcValue(_ blockRow: Int, _ column: Int) -> Int {
                Int(wholeImage[base + (blockRow * width + column) * 64])
            }
            func dot(_ weights: [Int]) -> Int {
                var sum = 0
                for index in 0..<25 {
                    sum += weights[index] * d[index]
                }
                return sum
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
                    for index in 0..<64 {
                        workspace[index] = wholeImage[offset + index]
                    }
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
                        // coef_bits[0] is non-negative. Otherwise this function would not be called.
                        let prediction = Self.smoothingPrediction(q00, q00 * dot(Self.dcWeights), 0)
                        workspace[0] = Int16(truncatingIfNeeded: prediction)
                    }
                    // OK, do the IDCT
                    inverseDCT(ci, workspace, 0, current * 8, blockNum * 8)
                    // Advance for next column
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
}
