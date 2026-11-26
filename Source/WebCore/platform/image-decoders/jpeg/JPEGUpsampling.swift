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
// Upsampling (jdsample.c) and the main controller (jdmainct.c).

extension JPEGDecompressor {
    // MARK: - Upsampling (jdsample.c) and the main controller (jdmainct.c)

    /// _jinit_upsampler's choice of method per component.
    func selectUpsamplers() throws(JPEGStop) {
        // jdmainct.c doesn't support context rows when min_DCT_scaled_size = 1, so don't ask for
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
    var rowsReady: Int {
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
    func sample(_ index: Int, _ x: Int, _ y: Int) -> Int {
        let height = components[index].downsampledHeight
        let row = y < 0 ? 0 : (y >= height ? height - 1 : y)
        return Int(planes[index][row * planeWidths[index] + x])
    }

    /// The upsampled row `y` of component `index`, `imageWidth` samples.
    func upsampledRow(_ index: Int, _ y: Int, into row: inout [Int]) {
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
                    // Special case for first column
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
                    // Special case for first column
                    row[outputX] =
                        x == 0 ? (thisColumnSum * 4 + 8) >> 4 : (thisColumnSum * 3 + columnSum(x - 1) + 8) >> 4
                } else {
                    // Special case for last column
                    row[outputX] =
                        x == width - 1 ? (thisColumnSum * 4 + 7) >> 4 : (thisColumnSum * 3 + columnSum(x + 1) + 7) >> 4
                }
            }
        }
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
