// Translated from libjpeg-turbo 3.1.4.1's simd/x86_64/jidctint-sse2.asm.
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
// The libjpeg-turbo SIMD source code bears the zlib License, but in the context of the overall libjpeg API library,
// the terms of the zlib License are subsumed by the terms of the IJG License.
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
// The ISLOW inverse DCT (jidctint-sse2.asm).

extension JPEGDecompressor {
    // MARK: - ISLOW IDCT (jidctint-sse2.asm)

    // This file contains a slower but more accurate integer implementation of the inverse DCT
    // (Discrete Cosine Transform). The following code is based directly on the IJG's original jidctint.c; see
    // the jidctint.c for more details.
    //
    // The kernel works on int16 lanes as SSE2 does: dequantisation keeps the low 16 bits of each product
    // (pmullw), the 16-bit sums wrap (paddw, psubw), pmaddwd sums two 16x16 products in 32 bits, each pass packs
    // its results to int16 with signed saturation (packssdw), and the output is packed to int8 with saturation
    // (packsswb) before CENTERJSAMPLE is added.

    static let fix0298 = 2446 // FIX(0.298631336)
    static let fix0390 = 3196 // FIX(0.390180644)
    static let fix0541 = 4433 // FIX(0.541196100)
    static let fix0765 = 6270 // FIX(0.765366865)
    static let fix0899 = 7373 // FIX(0.899976223)
    static let fix1175 = 9633 // FIX(1.175875602)
    static let fix1501 = 12299 // FIX(1.501321110)
    static let fix1847 = 15137 // FIX(1.847759065)
    static let fix1961 = 16069 // FIX(1.961570560)
    static let fix2053 = 16819 // FIX(2.053119869)
    static let fix2562 = 20995 // FIX(2.562915447)
    static let fix3072 = 25172 // FIX(3.072711026)

    // Every helper below is built from lane reads, lane-wise integer arithmetic and `bitCast` only, so each inlines
    // into `inverseDCT` whatever the caller's size: the generic SIMD conversions and clamps
    // (`init(truncatingIfNeeded:)`, `clamped`) are not always inlined in a large function, and with the widening
    // out of line the multiplies are no longer matched to pmaddwd.

    /// pmaddwd: per 32-bit lane i, x[2i] * c0 + x[2i + 1] * c1, the two 16x16 products and their sum in 32 bits
    /// (the sum wraps as pmaddwd's does). `x` holds two inputs interleaved as the kernel's punpcklwd/punpckhwd
    /// leave them.
    @inline(always)
    static func madd(_ x: SIMD8<Int16>, _ c0: Int, _ c1: Int) -> SIMD4<Int32> {
        let k0 = SIMD4(repeating: Int32(Int16(truncatingIfNeeded: c0)))
        let k1 = SIMD4(repeating: Int32(Int16(truncatingIfNeeded: c1)))
        let even = SIMD4<Int32>(Int32(x[0]), Int32(x[2]), Int32(x[4]), Int32(x[6]))
        let odd = SIMD4<Int32>(Int32(x[1]), Int32(x[3]), Int32(x[5]), Int32(x[7]))
        return even &* k0 &+ odd &* k1
    }

    /// The punpcklwd instruction.
    @inline(always)
    static func interleaveLow16(_ a: SIMD8<Int16>, _ b: SIMD8<Int16>) -> SIMD8<Int16> {
        SIMD8(a[0], b[0], a[1], b[1], a[2], b[2], a[3], b[3])
    }

    /// The punpckhwd instruction.
    @inline(always)
    static func interleaveHigh16(_ a: SIMD8<Int16>, _ b: SIMD8<Int16>) -> SIMD8<Int16> {
        SIMD8(a[4], b[4], a[5], b[5], a[6], b[6], a[7], b[7])
    }

    /// punpcklwd or punpckhwd: the low or the high four lanes of `a` and `b`, interleaved.
    @inline(always)
    static func interleave16(_ a: SIMD8<Int16>, _ b: SIMD8<Int16>, high: Bool) -> SIMD8<Int16> {
        high ? interleaveHigh16(a, b) : interleaveLow16(a, b)
    }

    /// The low or the high four lanes of `v`, sign-extended to 32 bits.
    @inline(always)
    static func widen(_ v: SIMD8<Int16>, high: Bool) -> SIMD4<Int32> {
        let o = high ? 4 : 0
        return SIMD4(Int32(v[o]), Int32(v[o + 1]), Int32(v[o + 2]), Int32(v[o + 3]))
    }

    /// `value` with signed saturation to int16, as packssdw does per lane.
    @inline(always)
    static func saturatingInt16(_ value: Int32) -> Int16 {
        let low = Int32(Int16.min)
        let high = Int32(Int16.max)
        return Int16(truncatingIfNeeded: value < low ? low : value > high ? high : value)
    }

    /// (value + 2^(shift - 1)) >> shift of both halves, packed to int16 with signed saturation (paddd, psrad,
    /// packssdw): `low` gives lanes 0-3, `high` lanes 4-7.
    @inline(always)
    static func descale(_ low: SIMD4<Int32>, _ high: SIMD4<Int32>, shift: Int32) -> SIMD8<Int16> {
        let bias = SIMD4(repeating: Int32(1) &<< (shift &- 1))
        let l = (low &+ bias) &>> SIMD4(repeating: shift)
        let h = (high &+ bias) &>> SIMD4(repeating: shift)
        return SIMD8(
            saturatingInt16(l[0]),
            saturatingInt16(l[1]),
            saturatingInt16(l[2]),
            saturatingInt16(l[3]),
            saturatingInt16(h[0]),
            saturatingInt16(h[1]),
            saturatingInt16(h[2]),
            saturatingInt16(h[3])
        )
    }

    /// Half of one 8-point pass: lanes 0-3 (`high` false) or 4-7 of the eight int16 inputs, giving the eight 32-bit
    /// sums before the descale, in output order.
    @inline(always)
    static func idct8Half(
        _ in0: SIMD8<Int16>,
        _ in1: SIMD8<Int16>,
        _ in2: SIMD8<Int16>,
        _ in3: SIMD8<Int16>,
        _ in4: SIMD8<Int16>,
        _ in5: SIMD8<Int16>,
        _ in6: SIMD8<Int16>,
        _ in7: SIMD8<Int16>,
        high: Bool
    ) -> InlineArray<8, SIMD4<Int32>> {
        // -- Even part
        let in26 = interleave16(in2, in6, high: high)
        let tmp3 = madd(in26, fix0541 + fix0765, fix0541)
        let tmp2 = madd(in26, fix0541, fix0541 - fix1847)
        let tmp0 = widen(in0 &+ in4, high: high) &<< 13
        let tmp1 = widen(in0 &- in4, high: high) &<< 13
        let tmp10 = tmp0 &+ tmp3
        let tmp13 = tmp0 &- tmp3
        let tmp11 = tmp1 &+ tmp2
        let tmp12 = tmp1 &- tmp2

        // -- Odd part
        let z34 = interleave16(in3 &+ in7, in1 &+ in5, high: high)
        let z3p = madd(z34, fix1175 - fix1961, fix1175)
        let z4p = madd(z34, fix1175, fix1175 - fix0390)
        let in71 = interleave16(in7, in1, high: high)
        let in53 = interleave16(in5, in3, high: high)
        let otmp0 = madd(in71, fix0298 - fix0899, -fix0899) &+ z3p
        let otmp3 = madd(in71, -fix0899, fix1501 - fix0899) &+ z4p
        let otmp1 = madd(in53, fix2053 - fix2562, -fix2562) &+ z4p
        let otmp2 = madd(in53, -fix2562, fix3072 - fix2562) &+ z3p

        // -- Final output stage
        return [
            tmp10 &+ otmp3, tmp11 &+ otmp2, tmp12 &+ otmp1, tmp13 &+ otmp0,
            tmp13 &- otmp0, tmp12 &- otmp1, tmp11 &- otmp2, tmp10 &- otmp3,
        ]
    }

    /// One 8-point pass over eight int16 vectors, giving eight int16 vectors descaled by `shift` with saturation,
    /// as both passes of the SSE2 kernel compute them: lane i of the result is the 8-point IDCT of lane i of the
    /// inputs.
    ///
    /// Each half is four 32-bit lanes, one xmm register per value.
    @inline(always)
    static func idct8(
        _ in0: SIMD8<Int16>,
        _ in1: SIMD8<Int16>,
        _ in2: SIMD8<Int16>,
        _ in3: SIMD8<Int16>,
        _ in4: SIMD8<Int16>,
        _ in5: SIMD8<Int16>,
        _ in6: SIMD8<Int16>,
        _ in7: SIMD8<Int16>,
        shift: Int32
    ) -> InlineArray<8, SIMD8<Int16>> {
        let low = idct8Half(in0, in1, in2, in3, in4, in5, in6, in7, high: false)
        let high = idct8Half(in0, in1, in2, in3, in4, in5, in6, in7, high: true)
        return InlineArray { descale(low[$0], high[$0], shift: shift) }
    }

    /// The 8x8 transpose of the SSE2 kernel (punpcklwd/punpckhwd, then punpckldq/punpckhdq on 32-bit lanes and
    /// punpcklqdq/punpckhqdq on 64-bit lanes): rows in, columns out.
    @inline(always)
    static func transpose(_ r: InlineArray<8, SIMD8<Int16>>) -> InlineArray<8, SIMD8<Int16>> {
        func words(_ v: SIMD8<Int16>) -> SIMD4<Int32> {
            bitCast(v, to: SIMD4<Int32>.self)
        }
        func low32(_ a: SIMD4<Int32>, _ b: SIMD4<Int32>) -> SIMD2<Int64> {
            bitCast(SIMD4(a[0], b[0], a[1], b[1]), to: SIMD2<Int64>.self)
        }
        func high32(_ a: SIMD4<Int32>, _ b: SIMD4<Int32>) -> SIMD2<Int64> {
            bitCast(SIMD4(a[2], b[2], a[3], b[3]), to: SIMD2<Int64>.self)
        }
        func low64(_ a: SIMD2<Int64>, _ b: SIMD2<Int64>) -> SIMD8<Int16> {
            bitCast(SIMD2(a[0], b[0]), to: SIMD8<Int16>.self)
        }
        func high64(_ a: SIMD2<Int64>, _ b: SIMD2<Int64>) -> SIMD8<Int16> {
            bitCast(SIMD2(a[1], b[1]), to: SIMD8<Int16>.self)
        }
        let t0 = words(interleaveLow16(r[0], r[1]))
        let t1 = words(interleaveHigh16(r[0], r[1]))
        let t2 = words(interleaveLow16(r[2], r[3]))
        let t3 = words(interleaveHigh16(r[2], r[3]))
        let t4 = words(interleaveLow16(r[4], r[5]))
        let t5 = words(interleaveHigh16(r[4], r[5]))
        let t6 = words(interleaveLow16(r[6], r[7]))
        let t7 = words(interleaveHigh16(r[6], r[7]))
        let u0 = low32(t0, t2)
        let u1 = high32(t0, t2)
        let u2 = low32(t1, t3)
        let u3 = high32(t1, t3)
        let u4 = low32(t4, t6)
        let u5 = high32(t4, t6)
        let u6 = low32(t5, t7)
        let u7 = high32(t5, t7)
        return [
            low64(u0, u4), high64(u0, u4), low64(u1, u5), high64(u1, u5),
            low64(u2, u6), high64(u2, u6), low64(u3, u7), high64(u3, u7),
        ]
    }

    /// The IDCT of one block of 64 `coefficients` with the multipliers `quant`, into the 8x8 samples of `plane`
    /// whose top left is at `destination`, rows `width` apart.
    ///
    /// The block is the 64 coefficients at `blockOffset` of
    /// `coefficients` and the multipliers the 64 at `quantOffset` of `quant`, so a caller holds one span for all the
    /// blocks of an MCU and rebuilds none per block.
    static func inverseDCT(
        _ coefficients: Span<Int16>,
        _ quant: Span<Int16>,
        into plane: inout MutableSpan<UInt8>,
        at destination: Int,
        width: Int,
        blockOffset: Int = 0,
        quantOffset: Int = 0
    ) {
        // One check each for the 64 elements every row load below reads.
        precondition(blockOffset >= 0 && blockOffset <= coefficients.count - 64)
        precondition(quantOffset >= 0 && quantOffset <= quant.count - 64)
        // Row k of the block as eight lanes, one per column, in one vector load from the 64 elements.
        let coefficientBytes = coefficients.extracting(blockOffset..<(blockOffset &+ 64)).bytes
        let quantBytes = quant.extracting(quantOffset..<(quantOffset &+ 64)).bytes
        let raw = InlineArray<8, SIMD8<Int16>> {
            coefficientBytes.load(fromByteOffset: $0 &* 16, as: SIMD8<Int16>.self)
        }
        // pmullw: the low 16 bits of each product.
        let input = InlineArray<8, SIMD8<Int16>> {
            raw[$0] &* quantBytes.load(fromByteOffset: $0 &* 16, as: SIMD8<Int16>.self)
        }

        // ---- Pass 1: process columns from input (lane = column).
        let acZero = (raw[1] | raw[2] | raw[3] | raw[4] | raw[5] | raw[6] | raw[7]) == SIMD8()
        let workspace: InlineArray<8, SIMD8<Int16>>
        if acZero {
            // -- AC terms all zero
            let dc = input[0] &<< 2 // psllw PASS1_BITS
            workspace = InlineArray(repeating: dc)
        } else {
            workspace = idct8(
                input[0],
                input[1],
                input[2],
                input[3],
                input[4],
                input[5],
                input[6],
                input[7],
                shift: 11
            )
        }

        // ---- Pass 2: process rows from work array (lane = row), store into output array.
        let columns = transpose(workspace)
        let out = transpose(
            idct8(
                columns[0],
                columns[1],
                columns[2],
                columns[3],
                columns[4],
                columns[5],
                columns[6],
                columns[7],
                shift: 18
            )
        )
        var bytes = plane.mutableBytes
        for r in 0..<8 {
            let v = out[r]
            // packsswb then paddb CENTERJSAMPLE: saturate to int8 with selects, then add 128 as bytes.
            let low = SIMD8<Int16>(repeating: -128)
            let high = SIMD8<Int16>(repeating: 127)
            var clamped = v
            clamped.replace(with: low, where: v .< low)
            clamped.replace(with: high, where: v .> high)
            let samples = SIMD8<UInt8>(truncatingIfNeeded: clamped) &+ SIMD8(repeating: 128)
            bytes.storeBytes(of: samples, toByteOffset: destination + r * width, as: SIMD8<UInt8>.self)
        }
    }
}
