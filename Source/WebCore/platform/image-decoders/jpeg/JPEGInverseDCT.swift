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

    static let fix0_298 = 2446  // FIX(0.298631336)
    static let fix0_390 = 3196  // FIX(0.390180644)
    static let fix0_541 = 4433  // FIX(0.541196100)
    static let fix0_765 = 6270  // FIX(0.765366865)
    static let fix0_899 = 7373  // FIX(0.899976223)
    static let fix1_175 = 9633  // FIX(1.175875602)
    static let fix1_501 = 12299  // FIX(1.501321110)
    static let fix1_847 = 15137  // FIX(1.847759065)
    static let fix1_961 = 16069  // FIX(1.961570560)
    static let fix2_053 = 16819  // FIX(2.053119869)
    static let fix2_562 = 20995  // FIX(2.562915447)
    static let fix3_072 = 25172  // FIX(3.072711026)

    /// pmaddwd: per lane, a * c0 + b * c1, the two 16x16 products and their sum in 32 bits (the sum wraps as
    /// pmaddwd's does). The lanes of `a` and `b` are interleaved as the kernel's punpcklwd/punpckhwd do, so the
    /// product pairs sit side by side.
    @inline(always)
    static func madd(_ a: SIMD8<Int16>, _ b: SIMD8<Int16>, _ c0: Int, _ c1: Int) -> SIMD8<Int32> {
        let k0 = Int32(Int16(truncatingIfNeeded: c0))
        let k1 = Int32(Int16(truncatingIfNeeded: c1))
        let constants = SIMD8<Int32>(k0, k1, k0, k1, k0, k1, k0, k1)
        let low = SIMD8<Int32>(truncatingIfNeeded: interleaveLow16(a, b)) &* constants
        let high = SIMD8<Int32>(truncatingIfNeeded: interleaveHigh16(a, b)) &* constants
        return SIMD8(lowHalf: low.evenHalf &+ low.oddHalf, highHalf: high.evenHalf &+ high.oddHalf)
    }

    /// punpcklwd
    @inline(always)
    static func interleaveLow16(_ a: SIMD8<Int16>, _ b: SIMD8<Int16>) -> SIMD8<Int16> {
        SIMD8(a[0], b[0], a[1], b[1], a[2], b[2], a[3], b[3])
    }

    /// punpckhwd
    @inline(always)
    static func interleaveHigh16(_ a: SIMD8<Int16>, _ b: SIMD8<Int16>) -> SIMD8<Int16> {
        SIMD8(a[4], b[4], a[5], b[5], a[6], b[6], a[7], b[7])
    }

    /// (value + 2^(shift - 1)) >> shift packed to int16 with signed saturation (paddd, psrad, packssdw).
    ///
    /// The saturation is spelled as a clamp and a truncation, which inlines (pmaxsd, pminsd, packssdw);
    /// `SIMD8<Int16>(clamping:)` is a call per use.
    @inline(always)
    static func descale(_ value: SIMD8<Int32>, shift: Int32) -> SIMD8<Int16> {
        let rounded = (value &+ SIMD8(repeating: Int32(1) &<< (shift &- 1))) &>> SIMD8(repeating: shift)
        let saturated = rounded.clamped(
            lowerBound: SIMD8(repeating: Int32(Int16.min)),
            upperBound: SIMD8(repeating: Int32(Int16.max))
        )
        return SIMD8<Int16>(truncatingIfNeeded: saturated)
    }

    /// One 8-point pass over eight int16 vectors, giving eight int16 vectors descaled by `shift` with saturation,
    /// as both passes of the SSE2 kernel compute them: lane i of the result is the 8-point IDCT of lane i of the
    /// inputs.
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
        // -- Even part
        let tmp3 = madd(in2, in6, fix0_541 + fix0_765, fix0_541)
        let tmp2 = madd(in2, in6, fix0_541, fix0_541 - fix1_847)
        let tmp0 = SIMD8<Int32>(truncatingIfNeeded: in0 &+ in4) &<< 13
        let tmp1 = SIMD8<Int32>(truncatingIfNeeded: in0 &- in4) &<< 13
        let tmp10 = tmp0 &+ tmp3
        let tmp13 = tmp0 &- tmp3
        let tmp11 = tmp1 &+ tmp2
        let tmp12 = tmp1 &- tmp2

        // -- Odd part
        let z3 = in3 &+ in7
        let z4 = in1 &+ in5
        let z3p = madd(z3, z4, fix1_175 - fix1_961, fix1_175)
        let z4p = madd(z3, z4, fix1_175, fix1_175 - fix0_390)
        let otmp0 = madd(in7, in1, fix0_298 - fix0_899, -fix0_899) &+ z3p
        let otmp3 = madd(in7, in1, -fix0_899, fix1_501 - fix0_899) &+ z4p
        let otmp1 = madd(in5, in3, fix2_053 - fix2_562, -fix2_562) &+ z4p
        let otmp2 = madd(in5, in3, -fix2_562, fix3_072 - fix2_562) &+ z3p

        // -- Final output stage
        return [
            descale(tmp10 &+ otmp3, shift: shift), descale(tmp11 &+ otmp2, shift: shift),
            descale(tmp12 &+ otmp1, shift: shift), descale(tmp13 &+ otmp0, shift: shift),
            descale(tmp13 &- otmp0, shift: shift), descale(tmp12 &- otmp1, shift: shift),
            descale(tmp11 &- otmp2, shift: shift), descale(tmp10 &- otmp3, shift: shift),
        ]
    }

    /// The 8x8 transpose of the SSE2 kernel (punpcklwd/punpckhwd, then the 32- and 64-bit unpacks): rows in,
    /// columns out.
    @inline(always)
    static func transpose(_ r: InlineArray<8, SIMD8<Int16>>) -> InlineArray<8, SIMD8<Int16>> {
        func low32(_ a: SIMD8<Int16>, _ b: SIMD8<Int16>) -> SIMD8<Int16> {
            SIMD8(a[0], a[1], b[0], b[1], a[2], a[3], b[2], b[3])
        }
        func high32(_ a: SIMD8<Int16>, _ b: SIMD8<Int16>) -> SIMD8<Int16> {
            SIMD8(a[4], a[5], b[4], b[5], a[6], a[7], b[6], b[7])
        }
        let t0 = interleaveLow16(r[0], r[1])
        let t1 = interleaveHigh16(r[0], r[1])
        let t2 = interleaveLow16(r[2], r[3])
        let t3 = interleaveHigh16(r[2], r[3])
        let t4 = interleaveLow16(r[4], r[5])
        let t5 = interleaveHigh16(r[4], r[5])
        let t6 = interleaveLow16(r[6], r[7])
        let t7 = interleaveHigh16(r[6], r[7])
        let u0 = low32(t0, t2)
        let u1 = high32(t0, t2)
        let u2 = low32(t1, t3)
        let u3 = high32(t1, t3)
        let u4 = low32(t4, t6)
        let u5 = high32(t4, t6)
        let u6 = low32(t5, t7)
        let u7 = high32(t5, t7)
        return [
            SIMD8(lowHalf: u0.lowHalf, highHalf: u4.lowHalf), SIMD8(lowHalf: u0.highHalf, highHalf: u4.highHalf),
            SIMD8(lowHalf: u1.lowHalf, highHalf: u5.lowHalf), SIMD8(lowHalf: u1.highHalf, highHalf: u5.highHalf),
            SIMD8(lowHalf: u2.lowHalf, highHalf: u6.lowHalf), SIMD8(lowHalf: u2.highHalf, highHalf: u6.highHalf),
            SIMD8(lowHalf: u3.lowHalf, highHalf: u7.lowHalf), SIMD8(lowHalf: u3.highHalf, highHalf: u7.highHalf),
        ]
    }

    /// The IDCT of one block of 64 `coefficients` with the multipliers `quant`, into the 8x8 samples of `plane`
    /// whose top left is at `destination`, rows `width` apart.
    static func inverseDCT(
        _ coefficients: Span<Int16>,
        _ quant: Span<Int16>,
        into plane: inout [UInt8],
        at destination: Int,
        width: Int
    ) {
        let block = coefficients.extracting(0..<64)
        let multipliers = quant.extracting(0..<64)
        // Row k of the block as eight lanes, one per column, in one vector load.
        func row(_ span: Span<Int16>, _ k: Int) -> SIMD8<Int16> {
            span.bytes.load(fromByteOffset: k * 16, as: SIMD8<Int16>.self)
        }
        let raw = InlineArray<8, SIMD8<Int16>> { row(block, $0) }
        // pmullw: the low 16 bits of each product.
        let input = InlineArray<8, SIMD8<Int16>> { raw[$0] &* row(multipliers, $0) }

        // ---- Pass 1: process columns from input (lane = column).
        let acZero = (raw[1] | raw[2] | raw[3] | raw[4] | raw[5] | raw[6] | raw[7]) == SIMD8()
        let workspace: InlineArray<8, SIMD8<Int16>>
        if acZero {
            // -- AC terms all zero
            let dc = input[0] &<< 2  // psllw PASS1_BITS
            workspace = InlineArray(repeating: dc)
        } else {
            workspace = idct8(
                input[0], input[1], input[2], input[3], input[4], input[5], input[6], input[7], shift: 11)
        }

        // ---- Pass 2: process rows from work array (lane = row), store into output array.
        let columns = transpose(workspace)
        let out = transpose(
            idct8(
                columns[0], columns[1], columns[2], columns[3], columns[4], columns[5], columns[6], columns[7],
                shift: 18))
        var output = plane.mutableSpan
        var bytes = output.mutableBytes
        for r in 0..<8 {
            // packsswb, then paddb CENTERJSAMPLE.
            let clamped = out[r].clamped(lowerBound: SIMD8(repeating: -128), upperBound: SIMD8(repeating: 127))
            let samples = SIMD8<UInt8>(truncatingIfNeeded: clamped) &+ SIMD8(repeating: 128)
            bytes.storeBytes(of: samples, toByteOffset: destination + r * width, as: SIMD8<UInt8>.self)
        }
    }
}
