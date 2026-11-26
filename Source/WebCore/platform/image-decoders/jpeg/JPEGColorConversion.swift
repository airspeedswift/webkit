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
// Output and colour conversion (jdapistd.c, jdcolor.c).

extension JPEGDecompressor {
    // MARK: - Output (jdapistd.c, jdcolor.c)

    /// jpeg_read_scanlines(cinfo, &row, 1) up to the upsampled component rows of the next scanline, which
    /// `colorConvert` then writes out; `false` when the pipeline suspends before the row is ready.
    func readScanline(_ encoded: Span<UInt8>) throws(JPEGStop) -> Bool {
        if dataPrecision != 8 && !lossless {
            throw .error(.badPrecision)
        }
        while outputScanline >= rowsReady {
            do {
                if lossless {
                    if bufferedImage {
                        try outputLosslessData(encoded)
                    } else {
                        _ = try decompressLossless(encoded)
                    }
                } else if bufferedImage {
                    try decompressData(encoded)
                } else {
                    try decompressOnePass(encoded)
                }
            } catch .suspend {
                return false
            }
            decodedIMCURows += 1
        }
        // The class state the upsampler needs, read once per scanline.
        let geometry = outputGeometry
        var rows = componentRows
        componentRows = []
        let componentPlanes = planes
        let outputWidth = imageWidth
        let y = outputScanline
        if rows.count != geometry.count * outputWidth {
            rows = [UInt8](repeating: 0, count: geometry.count * outputWidth)
        }
        do {
            let allPlanes = componentPlanes.span
            var allRows = rows.mutableSpan
            for index in 0..<geometry.count {
                let component = geometry.components[index]
                Self.upsampledRow(
                    y,
                    of: allPlanes.extracting(component.planeStart..<component.planeEnd),
                    height: component.height,
                    width: component.width,
                    stride: component.stride,
                    method: component.method,
                    outputWidth: outputWidth,
                    into: &allRows,
                    at: index * outputWidth
                )
            }
        }
        componentRows = rows
        outputScanline += 1
        return true
    }

    /// The colour converter for out_color_space JCS_EXT_BGRA: the row `readScanline` made, as B G R 0xFF pixels
    /// (the 32-bit word B | G << 8 | R << 16 | 0xFF << 24) into `pixels` from `start`.
    func colorConvert(into pixels: inout MutableSpan<UInt32>, at start: Int) {
        let rows = componentRows
        let width = imageWidth
        switch jpegColorSpace {
        case .grayscale:
            // gray_rgb_convert
            let gray = rows.span.extracting(0..<width)
            for x in 0..<width {
                let value = UInt32(gray[x])
                pixels[start + x] = value | value << 8 | value << 16 | 0xFF00_0000
            }
        case .rgb:
            // rgb_rgb_convert
            let all = rows.span
            let red = all.extracting(0..<width)
            let green = all.extracting(width..<(2 * width))
            let blue = all.extracting((2 * width)..<(3 * width))
            for x in 0..<width {
                pixels[start + x] = UInt32(blue[x]) | UInt32(green[x]) << 8 | UInt32(red[x]) << 16 | 0xFF00_0000
            }
        case .yCbCr:
            // ycc_rgb_convert (jsimd_ycc_rgb_convert on the host gives the same samples).
            let all = rows.span
            JPEGYCbCr.convertRow(
                all.extracting(0..<width), all.extracting(width..<(2 * width)),
                all.extracting((2 * width)..<(3 * width)), width: width, into: &pixels, at: start)
        case .cmyk, .ycck, .unknown:
            // CMYK output goes through colorConvertCMYK; .unknown fails at the start of decompression.
            break
        }
    }

    /// The colour converter for out_color_space JCS_CMYK: the row `readScanline` made, as C M Y K into `output`.
    func colorConvertCMYK(_ output: inout [UInt8]) {
        let rows = componentRows
        let width = imageWidth
        var bytes = output.mutableSpan
        switch jpegColorSpace {
        case .cmyk:
            // null_convert
            let all = rows.span
            for c in 0..<4 {
                let samples = all.extracting((c * width)..<((c + 1) * width))
                for x in 0..<width {
                    bytes[x * 4 + c] = samples[x]
                }
            }
        case .ycck:
            // ycck_cmyk_convert
            let all = rows.span
            let luma = all.extracting(0..<width)
            let blueDifference = all.extracting(width..<(2 * width))
            let redDifference = all.extracting((2 * width)..<(3 * width))
            let black = all.extracting((3 * width)..<(4 * width))
            for x in 0..<width {
                let y = Int32(luma[x])
                let cb = Int32(blueDifference[x])
                let cr = Int32(redDifference[x])
                // Range-limiting is essential due to noise introduced by DCT losses.
                bytes[x * 4] = JPEGYCbCr.rangeLimit(255 &- (y &+ JPEGYCbCr.redFromCr(cr)))
                bytes[x * 4 + 1] = JPEGYCbCr.rangeLimit(255 &- (y &+ JPEGYCbCr.greenFromCbCr(cb, cr)))
                bytes[x * 4 + 2] = JPEGYCbCr.rangeLimit(255 &- (y &+ JPEGYCbCr.blueFromCb(cb)))
                // K passes through unchanged
                bytes[x * 4 + 3] = black[x]
            }
        case .grayscale, .rgb, .yCbCr, .unknown:
            break
        }
    }

    /// Whether any APPn marker was saved.
    var hasSavedMarkers: Bool {
        !savedMarkers.isEmpty
    }
}

/// ycc_rgb_convert and ycck_cmyk_convert's arithmetic.
///
/// build_ycc_rgb_table's tables hold these formulas for each sample value; computing them costs less than reading
/// the tables, and gives the same values. The constants are
/// FIX(x) = x * 2^16 + 0.5 truncated: FIX(1.40200) = 91881, FIX(1.77200) = 116130, FIX(0.34414) = 22554,
/// FIX(0.71414) = 46802, and ONE_HALF = 2^15.
enum JPEGYCbCr {
    // The arguments are samples, 0...255, so each product is below 2^24 in magnitude and no sum can overflow.

    /// Cr_r_tab[cr]: (FIX(1.40200) * (cr - 128) + ONE_HALF) >> 16.
    @inline(always)
    static func redFromCr(_ cr: Int32) -> Int32 {
        (91881 &* (cr &- 128) &+ 32768) >> 16
    }

    /// Cb_b_tab[cb]: (FIX(1.77200) * (cb - 128) + ONE_HALF) >> 16.
    @inline(always)
    static func blueFromCb(_ cb: Int32) -> Int32 {
        (116130 &* (cb &- 128) &+ 32768) >> 16
    }

    /// (Cb_g_tab[cb] + Cr_g_tab[cr]) >> 16: (-FIX(0.34414) * (cb - 128) + ONE_HALF - FIX(0.71414) * (cr - 128)) >> 16.
    @inline(always)
    static func greenFromCbCr(_ cb: Int32, _ cr: Int32) -> Int32 {
        (-22554 &* (cb &- 128) &+ 32768 &+ -46802 &* (cr &- 128)) >> 16
    }

    /// range_limit[x] for the colour converters' arguments.
    @inline(always)
    static func rangeLimit(_ x: Int32) -> UInt8 {
        UInt8(truncatingIfNeeded: min(max(x, 0), 255))
    }

    /// One YCbCr sample triple as the BGRX word B | G << 8 | R << 16 | 0xFF << 24.
    @inline(always)
    static func bgrx(_ luma: UInt8, _ blueDifference: UInt8, _ redDifference: UInt8) -> UInt32 {
        let y = Int32(luma)
        let cb = Int32(blueDifference)
        let cr = Int32(redDifference)
        // y <= 255 and each term is at most 226 in magnitude, so no sum can overflow.
        let red = UInt32(rangeLimit(y &+ redFromCr(cr)))
        let green = UInt32(rangeLimit(y &+ greenFromCbCr(cb, cr)))
        let blue = UInt32(rangeLimit(y &+ blueFromCb(cb)))
        return blue | green << 8 | red << 16 | 0xFF00_0000
    }

    /// ycc_rgb_convert of one row of `width` samples into the BGRX words of `pixels` from `start`: eight pixels at
    /// a time in vector lanes, then the rest one at a time.
    static func convertRow(
        _ lumaRow: Span<UInt8>,
        _ blueDifferenceRow: Span<UInt8>,
        _ redDifferenceRow: Span<UInt8>,
        width: Int,
        into pixels: inout MutableSpan<UInt32>,
        at start: Int
    ) {
        let luma = lumaRow.extracting(0..<width)
        let blueDifference = blueDifferenceRow.extracting(0..<width)
        let redDifference = redDifferenceRow.extracting(0..<width)
        var x = 0
        do {
            var bytes = pixels.mutableBytes
            let lowest = SIMD8<Int16>.zero
            let highest = SIMD8<Int16>(repeating: 255)
            while width &- x >= 8 {
                // Samples are 0...255, so centring them in Int16 cannot wrap. Each Int32 product is below 2^24 in
                // magnitude, each shifted term is at most 226 in magnitude (so it fits Int16), and Y plus a term
                // fits Int16 before the clamp.
                let y = SIMD8<Int16>(truncatingIfNeeded: luma.bytes.load(fromByteOffset: x, as: SIMD8<UInt8>.self))
                let cb =
                    SIMD8<Int32>(
                        truncatingIfNeeded: blueDifference.bytes.load(fromByteOffset: x, as: SIMD8<UInt8>.self)
                    ) &- 128
                let cr =
                    SIMD8<Int32>(
                        truncatingIfNeeded: redDifference.bytes.load(fromByteOffset: x, as: SIMD8<UInt8>.self)
                    ) &- 128
                let redTerm = SIMD8<Int16>(truncatingIfNeeded: (cr &* 91881 &+ 32768) &>> 16)
                let blueTerm = SIMD8<Int16>(truncatingIfNeeded: (cb &* 116130 &+ 32768) &>> 16)
                let greenTerm = SIMD8<Int16>(truncatingIfNeeded: (cb &* -22554 &+ cr &* -46802 &+ 32768) &>> 16)
                let red = (y &+ redTerm).clamped(lowerBound: lowest, upperBound: highest)
                let green = (y &+ greenTerm).clamped(lowerBound: lowest, upperBound: highest)
                let blue = (y &+ blueTerm).clamped(lowerBound: lowest, upperBound: highest)
                let words =
                    SIMD8<UInt32>(truncatingIfNeeded: blue) | SIMD8<UInt32>(truncatingIfNeeded: green) &<< 8
                    | SIMD8<UInt32>(truncatingIfNeeded: red) &<< 16 | 0xFF00_0000
                // start is a pixel index of the row (the store checks the range), so start + x is far from
                // Int.max / 4 and neither operation can overflow.
                bytes.storeBytes(of: words, toByteOffset: (start &+ x) &* 4, as: SIMD8<UInt32>.self)
                // x + 8 <= width, so this cannot overflow.
                x &+= 8
            }
        }
        while x < width {
            pixels[start + x] = bgrx(luma[x], blueDifference[x], redDifference[x])
            // x < width, so this cannot overflow.
            x &+= 1
        }
    }
}
