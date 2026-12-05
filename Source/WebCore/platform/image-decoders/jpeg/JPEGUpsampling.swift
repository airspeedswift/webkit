// Translated from libjpeg-turbo 3.1.4.1's jdsample.c and jdmainct.c.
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
// Upsampling (jdsample.c) and the main controller (jdmainct.c).

extension JPEGDecompressor {
    // MARK: - Upsampling (jdsample.c) and the main controller (jdmainct.c)

    /// _jinit_upsampler's choice of method per component.
    func selectUpsamplers() throws(JPEGStop) {
        // jdmainct.c doesn't support context rows when min_DCT_scaled_size = 1, so don't ask for
        // fancy upsampling in lossless files.
        let doFancy = !lossless
        var needContext = false
        var methods: [JPEGUpsample] = []
        methods.reserveCapacity(components.count)
        let hOut = maxHSampFactor
        let vOut = maxVSampFactor
        for component in components {
            let hIn = component.hSampFactor
            let vIn = component.vSampFactor
            if hIn == hOut && vIn == vOut {
                methods.append(.fullSize)
            } else if hIn * 2 == hOut && vIn == vOut {
                methods.append(doFancy && component.downsampledWidth > 2 ? .h2v1Fancy : .integral(h: 2, v: 1))
            } else if hIn == hOut && vIn * 2 == vOut && doFancy {
                methods.append(.h1v2Fancy)
                needContext = true
            } else if hIn * 2 == hOut && vIn * 2 == vOut {
                if doFancy && component.downsampledWidth > 2 {
                    methods.append(.h2v2Fancy)
                    needContext = true
                } else {
                    methods.append(.integral(h: 2, v: 2))
                }
            } else if hOut % hIn == 0 && vOut % vIn == 0 {
                methods.append(.integral(h: hOut / hIn, v: vOut / vIn))
            } else {
                throw .error(.fractSampleNotImplemented)
            }
        }
        needContextRows = needContext
        upsampleMethods = methods
    }

    /// The output rows the main controller has given the upsampler once `decodedIMCURows` iMCU rows of this
    /// pass are in the planes.
    ///
    /// With context rows (process_data_context_main), the last row group of each iMCU
    /// row waits for the next iMCU row, and the bottom of the image is replicated (set_bottom_pointers); without
    /// them (process_data_simple_main), each iMCU row's row groups are given out whole.
    var rowsReady: Int {
        if decodedIMCURows >= totalIMCURows {
            return imageHeight
        }
        let rowGroups = needContextRows ? decodedIMCURows * dataUnit - 1 : decodedIMCURows * dataUnit
        return min(max(rowGroups, 0) * maxVSampFactor, imageHeight)
    }

    /// The columns of h2v1_fancy_upsample's vector loop: columns 1 up to the returned one (at most `width - 1`), two
    /// outputs each, from `outputStart` in `output`.
    ///
    /// Out of line so that the loop is compiled in its own register
    /// budget, not inside upsampledRow's.
    @inline(never)
    static func h2v1FancyVectors(
        _ input: Span<UInt8>,
        _ output: inout MutableSpan<UInt8>,
        width: Int,
        outputStart: Int
    ) -> Int {
        var vectorEnd = 1
        let bytes = input.bytes
        var out = output.mutableBytes
        while width &- vectorEnd >= 17 {
            // vectorEnd + 17 <= width, so none of the index arithmetic can overflow. Each load holds sixteen
            // columns as eight 16-bit lanes: the even column in the low byte, the odd one in the high byte.
            let before = bytes.load(fromByteOffset: vectorEnd &- 1, as: SIMD8<UInt16>.self)
            let here = bytes.load(fromByteOffset: vectorEnd, as: SIMD8<UInt16>.self)
            let after = bytes.load(fromByteOffset: vectorEnd &+ 1, as: SIMD8<UInt16>.self)
            // Lane i of the vectors: columns vectorEnd + 2i - 1 (beforeEven), + 2i (hereEven), + 2i + 1
            // (hereOdd), + 2i + 2 (afterOdd).
            let beforeEven = before & 0x00FF
            let hereEven = here & 0x00FF
            let hereOdd = here &>> 8
            let afterOdd = after &>> 8
            // Each column's two outputs as the two bytes of a lane: the even columns', then the odd ones'.
            let evenColumnsEven = (hereEven &* 3 &+ beforeEven &+ 1) &>> 2
            let evenColumnsOdd = (hereEven &* 3 &+ hereOdd &+ 2) &>> 2
            let oddColumnsEven = (hereOdd &* 3 &+ hereEven &+ 1) &>> 2
            let oddColumnsOdd = (hereOdd &* 3 &+ afterOdd &+ 2) &>> 2
            let evenColumns = evenColumnsEven | (evenColumnsOdd &<< 8)
            let oddColumns = oddColumnsEven | (oddColumnsOdd &<< 8)
            // The interleave of the even and the odd columns' lanes, as 32-bit lanes (column 2i's pair in the
            // low half, column 2i + 1's in the high half): a widen, a shift and an or for each eight outputs.
            let low =
                SIMD4<UInt32>(truncatingIfNeeded: evenColumns.lowHalf)
                | (SIMD4<UInt32>(truncatingIfNeeded: oddColumns.lowHalf) &<< 16)
            let high =
                SIMD4<UInt32>(truncatingIfNeeded: evenColumns.highHalf)
                | (SIMD4<UInt32>(truncatingIfNeeded: oddColumns.highHalf) &<< 16)
            out.storeBytes(of: low, toByteOffset: outputStart &+ 2 &* vectorEnd, as: SIMD4<UInt32>.self)
            out.storeBytes(of: high, toByteOffset: outputStart &+ 2 &* vectorEnd &+ 16, as: SIMD4<UInt32>.self)
            vectorEnd &+= 16
        }
        return vectorEnd
    }

    /// The columns of h2v2_fancy_upsample's vector loop: columns 1 up to the returned one (at most `width - 1`), two
    /// outputs each, from `outputStart` in `output`.
    ///
    /// Out of line, as h2v1FancyVectors is.
    @inline(never)
    static func h2v2FancyVectors(
        _ near: Span<UInt8>,
        _ far: Span<UInt8>,
        _ output: inout MutableSpan<UInt8>,
        width: Int,
        outputStart: Int
    ) -> Int {
        var vectorEnd = 1
        let nearBytes = near.bytes
        let farBytes = far.bytes
        var out = output.mutableBytes
        while width &- vectorEnd >= 17 {
            // vectorEnd + 17 <= width, so none of the index arithmetic can overflow. Each load holds sixteen
            // columns as eight 16-bit lanes: the even column in the low byte, the odd one in the high byte.
            // Lane i of the sums: columns vectorEnd + 2i - 1 (beforeEven), + 2i (hereEven), + 2i + 1
            // (hereOdd), + 2i + 2 (afterOdd).
            let beforeEven = Self.evenColumnSums(
                nearBytes.load(fromByteOffset: vectorEnd &- 1, as: SIMD8<UInt16>.self),
                farBytes.load(fromByteOffset: vectorEnd &- 1, as: SIMD8<UInt16>.self)
            )
            let nearHere = nearBytes.load(fromByteOffset: vectorEnd, as: SIMD8<UInt16>.self)
            let farHere = farBytes.load(fromByteOffset: vectorEnd, as: SIMD8<UInt16>.self)
            let hereEven = Self.evenColumnSums(nearHere, farHere)
            let hereOdd = Self.oddColumnSums(nearHere, farHere)
            let afterOdd = Self.oddColumnSums(
                nearBytes.load(fromByteOffset: vectorEnd &+ 1, as: SIMD8<UInt16>.self),
                farBytes.load(fromByteOffset: vectorEnd &+ 1, as: SIMD8<UInt16>.self)
            )
            // Each column's two outputs as the two bytes of a lane: the even columns', then the odd ones'.
            let evenColumnsEven = (hereEven &* 3 &+ beforeEven &+ 8) &>> 4
            let evenColumnsOdd = (hereEven &* 3 &+ hereOdd &+ 7) &>> 4
            let oddColumnsEven = (hereOdd &* 3 &+ hereEven &+ 8) &>> 4
            let oddColumnsOdd = (hereOdd &* 3 &+ afterOdd &+ 7) &>> 4
            let evenColumns = evenColumnsEven | (evenColumnsOdd &<< 8)
            let oddColumns = oddColumnsEven | (oddColumnsOdd &<< 8)
            // The even and the odd columns' lanes interleaved: column 2i's pair in the low half of a 32-bit lane,
            // column 2i + 1's in the high half.
            let low = bitCast(
                SIMD8<UInt16>(
                    evenColumns[0],
                    oddColumns[0],
                    evenColumns[1],
                    oddColumns[1],
                    evenColumns[2],
                    oddColumns[2],
                    evenColumns[3],
                    oddColumns[3]
                ),
                to: SIMD4<UInt32>.self
            )
            let high = bitCast(
                SIMD8<UInt16>(
                    evenColumns[4],
                    oddColumns[4],
                    evenColumns[5],
                    oddColumns[5],
                    evenColumns[6],
                    oddColumns[6],
                    evenColumns[7],
                    oddColumns[7]
                ),
                to: SIMD4<UInt32>.self
            )
            out.storeBytes(of: low, toByteOffset: outputStart &+ 2 &* vectorEnd, as: SIMD4<UInt32>.self)
            out.storeBytes(of: high, toByteOffset: outputStart &+ 2 &* vectorEnd &+ 16, as: SIMD4<UInt32>.self)
            vectorEnd &+= 16
        }
        return vectorEnd
    }

    /// The upsampled row `y` of a component, `outputWidth` samples, from its `samples`: `height` rows of `width`
    /// samples, `stride` apart.
    ///
    /// The input rows follow the edge rules of the main controller: the row above the first
    /// is the first (make_funny_pointers), and rows past the component's height repeat its last row
    /// (set_bottom_pointers). It writes them from `outputStart` in `output`, and reads no class state (the caller
    /// reads it once per scanline).
    static func upsampledRow(
        _ y: Int,
        of samples: Span<UInt8>,
        height: Int,
        width: Int,
        stride: Int,
        ringRows: Int,
        method: JPEGUpsample,
        outputWidth: Int,
        into output: inout MutableSpan<UInt8>,
        at outputStart: Int
    ) {
        func rowStart(_ y: Int) -> Int {
            let row = y < 0 ? 0 : (y >= height ? height - 1 : y)
            return (ringRows == 0 ? row : row % ringRows) * stride
        }
        switch method {
        case .fullSize:
            // Never upsampled: the colour converter reads these components from the planes.
            break
        case .integral(let h, let v):
            // int_upsample, h2v1_upsample, h2v2_upsample: box replication.
            let start = rowStart(y / v)
            let input = samples.extracting(start..<(start + width))
            for x in 0..<outputWidth {
                output[outputStart + x] = input[x / h]
            }
        case .h2v1Fancy:
            // h2v1_fancy_upsample: each output sample is 3/4 the nearer input sample and 1/4 the further one. At the
            // first and last columns the further sample is the edge sample itself, which gives the edge sample
            // unchanged ((4 * s + 1) >> 2 and (4 * s + 2) >> 2 are s).
            let start = rowStart(y)
            let input = samples.extracting(start..<(start + width))
            // Outputs are at most 4 * 255 + 2, so none of the UInt16 arithmetic in the loop can overflow; x + 1 < width
            // keeps the indexes far from Int.max.
            // Column 0 goes through the scalar step below; then, while a vector's columns x - 1 ..< x + 17 exist,
            // sixteen columns (thirty-two outputs) at a time; then the scalar step from where the vectors stopped.
            let vectorEnd = Self.h2v1FancyVectors(input, &output, width: width, outputStart: outputStart)
            var previous = UInt16(input[0])
            var current = previous
            var x = 0
            while x < width &- 1 {
                if x == 1 && vectorEnd > 1 {
                    // The vectors wrote columns 1 ..< vectorEnd.
                    x = vectorEnd
                    previous = UInt16(input[x &- 1])
                    current = UInt16(input[x])
                    if x >= width &- 1 {
                        break
                    }
                }
                let next = UInt16(input[x &+ 1])
                output[outputStart &+ 2 &* x] = UInt8(truncatingIfNeeded: (current &* 3 &+ previous &+ 1) &>> 2)
                output[outputStart &+ 2 &* x &+ 1] = UInt8(truncatingIfNeeded: (current &* 3 &+ next &+ 2) &>> 2)
                previous = current
                current = next
                x &+= 1
            }
            // Special case for last column; an odd output width ends on its even sample.
            output[outputStart + 2 * width - 2] = UInt8(truncatingIfNeeded: (current * 3 + previous + 1) >> 2)
            if 2 * width - 1 < outputWidth {
                output[outputStart + 2 * width - 1] = UInt8(truncatingIfNeeded: current)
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
            // Sixteen columns at a time, as eight 16-bit lanes of an even and an odd column, then the rest one by one.
            var vectorEnd = 0
            do {
                let nearBytes = near.bytes
                let farBytes = far.bytes
                var out = output.mutableBytes
                let biasLanes = SIMD8<UInt16>(repeating: UInt16(truncatingIfNeeded: bias))
                while outputWidth &- vectorEnd >= 16 {
                    // vectorEnd + 16 <= outputWidth, so none of the index arithmetic can overflow.
                    let n = nearBytes.load(fromByteOffset: vectorEnd, as: SIMD8<UInt16>.self)
                    let f = farBytes.load(fromByteOffset: vectorEnd, as: SIMD8<UInt16>.self)
                    // Samples are at most 255, so the sums are at most 1020 + 2.
                    let even = ((n & 0x00FF) &* 3 &+ (f & 0x00FF) &+ biasLanes) &>> 2
                    let odd = ((n &>> 8) &* 3 &+ (f &>> 8) &+ biasLanes) &>> 2
                    let pairs = even | (odd &<< 8)
                    out.storeBytes(of: pairs, toByteOffset: outputStart &+ vectorEnd, as: SIMD8<UInt16>.self)
                    vectorEnd &+= 16
                }
            }
            for x in vectorEnd..<outputWidth {
                output[outputStart + x] = UInt8(truncatingIfNeeded: (Int(near[x]) * 3 + Int(far[x]) + bias) >> 2)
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
            // Column 0 goes through the scalar step below; then, while a vector's columns x - 1 ..< x + 17 exist,
            // sixteen columns (thirty-two outputs) at a time; then the scalar step from where the vectors stopped.
            let vectorEnd = Self.h2v2FancyVectors(near, far, &output, width: width, outputStart: outputStart)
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
                output[outputStart &+ 2 &* x] = UInt8(truncatingIfNeeded: (current &* 3 &+ previous &+ 8) &>> 4)
                output[outputStart &+ 2 &* x &+ 1] = UInt8(truncatingIfNeeded: (current &* 3 &+ next &+ 7) &>> 4)
                previous = current
                current = next
                x &+= 1
            }
            // Special case for last column; an odd output width ends on its even sample.
            output[outputStart + 2 * width - 2] = UInt8(truncatingIfNeeded: (current * 3 + previous + 8) >> 4)
            if 2 * width - 1 < outputWidth {
                output[outputStart + 2 * width - 1] = UInt8(truncatingIfNeeded: (current * 4 + 7) >> 4)
            }
        }
    }
}

extension JPEGDecompressor {
    /// 3 * near + far for the even columns (the low bytes) of sixteen columns loaded as eight 16-bit lanes.
    ///
    /// Samples are
    /// at most 255, so the sums are at most 1020.
    @inline(always)
    static func evenColumnSums(_ near: SIMD8<UInt16>, _ far: SIMD8<UInt16>) -> SIMD8<UInt16> {
        (near & 0x00FF) &* 3 &+ (far & 0x00FF)
    }

    /// 3 * near + far for the odd columns (the high bytes).
    @inline(always)
    static func oddColumnSums(_ near: SIMD8<UInt16>, _ far: SIMD8<UInt16>) -> SIMD8<UInt16> {
        (near &>> 8) &* 3 &+ (far &>> 8)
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

    var isFullSize: Bool {
        if case .fullSize = self {
            return true
        }
        return false
    }
}
