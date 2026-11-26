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

    /// The upsampled row `y` of component `index`, `imageWidth` samples. The input rows follow the edge rules of
    /// the main controller: the row above the first is the first (make_funny_pointers), and rows past the
    /// component's height repeat its last row (set_bottom_pointers). The class state is read once per row and the
    /// samples go through span row views, so the loops make no exclusivity-checked access.
    func upsampledRow(_ index: Int, _ y: Int, into row: inout [UInt8]) {
        let height = components[index].downsampledHeight
        let width = components[index].downsampledWidth
        let stride = planeWidths[index]
        let method = upsampleMethods[index]
        let outputWidth = imageWidth
        let plane = planes[index]
        let samples = plane.span
        func rowStart(_ y: Int) -> Int {
            (y < 0 ? 0 : (y >= height ? height - 1 : y)) * stride
        }
        var output = row.mutableSpan
        switch method {
        case .fullSize:
            let start = rowStart(y)
            let input = samples.extracting(start..<(start + outputWidth))
            for x in 0..<outputWidth {
                output[x] = input[x]
            }
        case .integral(let h, let v):
            // int_upsample, h2v1_upsample, h2v2_upsample: box replication.
            let start = rowStart(y / v)
            let input = samples.extracting(start..<(start + width))
            for x in 0..<outputWidth {
                output[x] = input[x / h]
            }
        case .h2v1Fancy:
            // h2v1_fancy_upsample: each output sample is 3/4 the nearer input sample and 1/4 the further one. At the
            // first and last columns the further sample is the edge sample itself, which gives the edge sample
            // unchanged ((4 * s + 1) >> 2 and (4 * s + 2) >> 2 are s), as the C++'s special cases do.
            let start = rowStart(y)
            let input = samples.extracting(start..<(start + width))
            // Outputs are at most 4 * 255 + 2, so none of the UInt16 arithmetic in the loop can overflow; x + 1 < width
            // keeps the indexes far from Int.max.
            var previous = UInt16(input[0])
            var current = previous
            for x in 0..<(width - 1) {
                let next = UInt16(input[x &+ 1])
                output[2 &* x] = UInt8(truncatingIfNeeded: (current &* 3 &+ previous &+ 1) &>> 2)
                output[2 &* x &+ 1] = UInt8(truncatingIfNeeded: (current &* 3 &+ next &+ 2) &>> 2)
                previous = current
                current = next
            }
            // Special case for last column; an odd output width ends on its even sample.
            output[2 * width - 2] = UInt8(truncatingIfNeeded: (current * 3 + previous + 1) >> 2)
            if 2 * width - 1 < outputWidth {
                output[2 * width - 1] = UInt8(truncatingIfNeeded: current)
            }
        case .h1v2Fancy:
            // h1v2_fancy_upsample: the next nearest is the row above for the upper output row, bias 1, and the
            // row below for the lower one, bias 2.
            let upper = y & 1 == 0
            let nearStart = rowStart(y >> 1)
            let farStart = rowStart(upper ? (y >> 1) - 1 : (y >> 1) + 1)
            let near = samples.extracting(nearStart..<(nearStart + outputWidth))
            let far = samples.extracting(farStart..<(farStart + outputWidth))
            let bias = upper ? 1 : 2
            for x in 0..<outputWidth {
                output[x] = UInt8(truncatingIfNeeded: (Int(near[x]) * 3 + Int(far[x]) + bias) >> 2)
            }
        case .h2v2Fancy:
            // h2v2_fancy_upsample: column sums 3 * nearer row + further row, then horizontally as h2v1 with biases 8
            // and 7. At the first and last columns the further column sum is the edge one itself, which gives the
            // C++'s special cases (4 * c + 8) >> 4 and (4 * c + 7) >> 4.
            let nearStart = rowStart(y >> 1)
            let farStart = rowStart(y & 1 == 0 ? (y >> 1) - 1 : (y >> 1) + 1)
            let near = samples.extracting(nearStart..<(nearStart + width))
            let far = samples.extracting(farStart..<(farStart + width))
            // Column sums are at most 4 * 255 and outputs at most 16 * 255 + 8, so none of the UInt16 arithmetic in
            // the loop can overflow; x + 1 < width keeps the indexes far from Int.max.
            // Column 0 goes through the scalar step below; then, while a vector's columns x - 1 ..< x + 9 exist,
            // eight columns (sixteen outputs) at a time; then the scalar step from where the vectors stopped.
            var vectorEnd = 1
            do {
                var bytes = output.mutableBytes
                while width &- vectorEnd >= 9 {
                    // vectorEnd + 9 <= width, so none of the index arithmetic can overflow.
                    let n = near.extracting((vectorEnd &- 1)..<(vectorEnd &+ 9))
                    let f = far.extracting((vectorEnd &- 1)..<(vectorEnd &+ 9))
                    let left = Self.columnSums(n, f, from: 0)
                    let centre = Self.columnSums(n, f, from: 1)
                    let right = Self.columnSums(n, f, from: 2)
                    let even = SIMD8<UInt8>(truncatingIfNeeded: (centre &* 3 &+ left &+ 8) &>> 4)
                    let odd = SIMD8<UInt8>(truncatingIfNeeded: (centre &* 3 &+ right &+ 7) &>> 4)
                    let samples = SIMD16<UInt8>(
                        even[0], odd[0], even[1], odd[1], even[2], odd[2], even[3], odd[3],
                        even[4], odd[4], even[5], odd[5], even[6], odd[6], even[7], odd[7])
                    bytes.storeBytes(of: samples, toByteOffset: 2 &* vectorEnd, as: SIMD16<UInt8>.self)
                    vectorEnd &+= 8
                }
            }
            var previous = UInt16(near[0]) &* 3 &+ UInt16(far[0])
            var current = previous
            var x = 0
            while x < width &- 1 {
                if x == 1 && vectorEnd > 1 {
                    // The vectors wrote columns 1 ..< vectorEnd.
                    x = vectorEnd
                    previous = UInt16(near[x &- 1]) &* 3 &+ UInt16(far[x &- 1])
                    current = UInt16(near[x]) &* 3 &+ UInt16(far[x])
                    if x >= width &- 1 {
                        break
                    }
                }
                let next = UInt16(near[x &+ 1]) &* 3 &+ UInt16(far[x &+ 1])
                output[2 &* x] = UInt8(truncatingIfNeeded: (current &* 3 &+ previous &+ 8) &>> 4)
                output[2 &* x &+ 1] = UInt8(truncatingIfNeeded: (current &* 3 &+ next &+ 7) &>> 4)
                previous = current
                current = next
                x &+= 1
            }
            // Special case for last column; an odd output width ends on its even sample.
            output[2 * width - 2] = UInt8(truncatingIfNeeded: (current * 3 + previous + 8) >> 4)
            if 2 * width - 1 < outputWidth {
                output[2 * width - 1] = UInt8(truncatingIfNeeded: (current * 4 + 7) >> 4)
            }
        }
    }
}

extension JPEGDecompressor {
    /// 3 * near + far for the eight columns `start ..< start + 8` of the ten-column windows `near` and `far`.
    @inline(always)
    static func columnSums(_ near: Span<UInt8>, _ far: Span<UInt8>, from start: Int) -> SIMD8<UInt16> {
        let n = near.extracting(start..<(start + 8))
        let f = far.extracting(start..<(start + 8))
        let nearRow = SIMD8<UInt16>(
            UInt16(n[0]), UInt16(n[1]), UInt16(n[2]), UInt16(n[3]), UInt16(n[4]), UInt16(n[5]), UInt16(n[6]),
            UInt16(n[7]))
        let farRow = SIMD8<UInt16>(
            UInt16(f[0]), UInt16(f[1]), UInt16(f[2]), UInt16(f[3]), UInt16(f[4]), UInt16(f[5]), UInt16(f[6]),
            UInt16(f[7]))
        // Samples are at most 255, so the sums are at most 1020.
        return nearRow &* 3 &+ farRow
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
