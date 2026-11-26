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

    /// pmaddwd of one lane pair: a * c0 + b * c1, the two products and their sum in 32 bits.
    @inline(always)
    static func madd(_ a: Int16, _ b: Int16, _ c0: Int, _ c1: Int) -> Int32 {
        (Int32(a) &* Int32(truncatingIfNeeded: Int16(truncatingIfNeeded: c0)))
            &+ (Int32(b) &* Int32(truncatingIfNeeded: Int16(truncatingIfNeeded: c1)))
    }

    /// packssdw of one lane.
    @inline(always)
    static func saturate16(_ value: Int32) -> Int16 {
        Int16(clamping: value)
    }

    /// One 8-point pass over eight int16 inputs, giving eight int16 outputs descaled by `shift` with
    /// saturation, as both passes of the SSE2 kernel compute each lane.
    @inline(always)
    static func idct8(_ in0: Int16, _ in1: Int16, _ in2: Int16, _ in3: Int16, _ in4: Int16, _ in5: Int16,
        _ in6: Int16, _ in7: Int16, shift: Int32
    ) -> (Int16, Int16, Int16, Int16, Int16, Int16, Int16, Int16) {
        // -- Even part
        let tmp3 = madd(in2, in6, fix0_541 + fix0_765, fix0_541)
        let tmp2 = madd(in2, in6, fix0_541, fix0_541 - fix1_847)
        let tmp0 = Int32(in0 &+ in4) << 13
        let tmp1 = Int32(in0 &- in4) << 13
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
        let round = Int32(1) << (shift - 1)
        func descale(_ value: Int32) -> Int16 {
            saturate16((value &+ round) >> shift)
        }
        return (
            descale(tmp10 &+ otmp3), descale(tmp11 &+ otmp2), descale(tmp12 &+ otmp1), descale(tmp13 &+ otmp0),
            descale(tmp13 &- otmp0), descale(tmp12 &- otmp1), descale(tmp11 &- otmp2), descale(tmp10 &- otmp3)
        )
    }

    /// jsimd_idct_islow_sse2: dequantize and inverse-DCT the block at `coefficients[offset...]` into component
    /// `index`'s plane at (`column`, `row`).
    func inverseDCT(_ index: Int, _ coefficients: [Int16], _ offset: Int, _ row: Int, _ column: Int) {
        let quant = multipliers[index]
        let width = planeWidths[index]
        Self.inverseDCT(
            coefficients.span.extracting(offset..<(offset + 64)),
            quant.span,
            into: &planes[index],
            at: row * width + column,
            width: width
        )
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
        var input = InlineArray<64, Int16>(repeating: 0)
        for i in 0..<64 {
            input[i] = coefficients[i] &* quant[i]  // pmullw
        }
        var workspace = InlineArray<64, Int16>(repeating: 0)

        // ---- Pass 1: process columns from input.
        var acZero = true
        for i in 8..<64 where coefficients[i] != 0 {
            acZero = false
            break
        }
        if acZero {
            // -- AC terms all zero
            for column in 0..<8 {
                let dc = input[column] &<< 2  // psllw PASS1_BITS
                for row in 0..<8 {
                    workspace[row * 8 + column] = dc
                }
            }
        } else {
            for column in 0..<8 {
                let out = idct8(
                    input[column], input[8 + column], input[16 + column], input[24 + column], input[32 + column],
                    input[40 + column], input[48 + column], input[56 + column], shift: 11)
                workspace[0 * 8 + column] = out.0
                workspace[1 * 8 + column] = out.1
                workspace[2 * 8 + column] = out.2
                workspace[3 * 8 + column] = out.3
                workspace[4 * 8 + column] = out.4
                workspace[5 * 8 + column] = out.5
                workspace[6 * 8 + column] = out.6
                workspace[7 * 8 + column] = out.7
            }
        }

        // ---- Pass 2: process rows from work array, store into output array.
        var output = plane.mutableSpan
        for r in 0..<8 {
            let base = r * 8
            let out = idct8(
                workspace[base], workspace[base + 1], workspace[base + 2], workspace[base + 3], workspace[base + 4],
                workspace[base + 5], workspace[base + 6], workspace[base + 7], shift: 18)
            let start = destination + r * width
            output[start] = sample(out.0)
            output[start + 1] = sample(out.1)
            output[start + 2] = sample(out.2)
            output[start + 3] = sample(out.3)
            output[start + 4] = sample(out.4)
            output[start + 5] = sample(out.5)
            output[start + 6] = sample(out.6)
            output[start + 7] = sample(out.7)
        }
    }

    /// packsswb, then paddb CENTERJSAMPLE.
    @inline(always)
    static func sample(_ value: Int16) -> UInt8 {
        UInt8(bitPattern: Int8(clamping: value)) &+ 128
    }
}
