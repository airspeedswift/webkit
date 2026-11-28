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
        guard try prepareScanline(encoded) else {
            return false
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
            Self.upsampleRow(y, geometry, allPlanes, &allRows, outputWidth)
        }
        componentRows = rows
        outputScanline += 1
        return true
    }

    /// The part of jpeg_read_scanlines that runs the decompression pipeline until the row `outputScanline` is ready;
    /// `false` when it suspends first.
    func prepareScanline(_ encoded: Span<UInt8>) throws(JPEGStop) -> Bool {
        // The 8-bit API takes precision 8, and lossless precisions 2 to 8.
        if dataPrecision != 8 && !(lossless && dataPrecision < 8) {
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
        return true
    }

    /// The upsampled rows of row `y`'s components, but the full-size ones, into `allRows`, `outputWidth` samples each.
    static func upsampleRow(
        _ y: Int,
        _ geometry: JPEGOutputGeometry,
        _ allPlanes: Span<UInt8>,
        _ allRows: inout MutableSpan<UInt8>,
        _ outputWidth: Int
    ) {
        for index in 0..<geometry.count {
            let component = geometry.components[index]
            // Full-size components are not copied: `colorConvert` reads them from the planes.
            if component.method.isFullSize {
                continue
            }
            Self.upsampledRow(
                y,
                of: allPlanes.extracting(component.planeStart..<component.planeEnd),
                height: component.height,
                width: component.width,
                stride: component.stride,
                ringRows: component.ringRows,
                method: component.method,
                outputWidth: outputWidth,
                into: &allRows,
                at: index * outputWidth
            )
        }
    }

    /// jpeg_read_scanlines and the colour converter for the RGB output over every row the pipeline has ready, from
    /// `outputScanline` on: each is upsampled and converted into `pixels` at `y * imageWidth`. The class state is read
    /// once for the rows, not per row. Returns the first row converted and the end of the rows.
    func convertReadyRows(into pixels: inout MutableSpan<UInt32>) -> Range<Int> {
        // The geometry is held by reference (immutable); the rows' buffer and the planes are moved out of the class for
        // the batch and back when it ends (no retain, release or uniqueness check of their own); nothing the rows'
        // conversion calls reads them.
        let geometry = outputGeometry
        var rows: [UInt8] = []
        swap(&rows, &componentRows)
        var componentPlanes: [UInt8] = []
        swap(&componentPlanes, &planes)
        defer {
            swap(&componentPlanes, &planes)
        }
        let width = imageWidth
        let colorSpace = jpegColorSpace
        let first = outputScanline
        let end = max(min(rowsReady, imageHeight), first)
        if rows.count != geometry.count * width {
            rows = [UInt8](repeating: 0, count: geometry.count * width)
        }
        do {
            let allPlanes = componentPlanes.span
            var allRows = rows.mutableSpan
            for y in first..<end {
                Self.upsampleRow(y, geometry, allPlanes, &allRows, width)
                Self.colorConvertRow(
                    colorSpace,
                    geometry,
                    allRows.span,
                    allPlanes,
                    y,
                    width,
                    into: &pixels,
                    at: y * width
                )
            }
        }
        swap(&rows, &componentRows)
        outputScanline = end
        return first..<end
    }

    /// The colour converter for out_color_space JCS_EXT_BGRA: the row `readScanline` made, as B G R 0xFF pixels
    /// (the 32-bit word B | G << 8 | R << 16 | 0xFF << 24) into `pixels` from `start`.
    static func colorConvertRow(
        _ colorSpace: JPEGColorSpace,
        _ geometry: JPEGOutputGeometry,
        _ allRows: Span<UInt8>,
        _ allPlanes: Span<UInt8>,
        _ y: Int,
        _ width: Int,
        into pixels: inout MutableSpan<UInt32>,
        at start: Int
    ) {
        switch colorSpace {
        case .grayscale:
            // gray_rgb_convert
            let s0 = Self.fullSizeStart(geometry, 0, y)
            let gray =
                geometry.components[0].method.isFullSize
                ? allPlanes.extracting(s0..<(s0 + width)) : allRows.extracting(0..<width)
            for x in 0..<width {
                let value = UInt32(gray[x])
                pixels[start + x] = value | value << 8 | value << 16 | 0xFF00_0000
            }
        case .rgb:
            // rgb_rgb_convert
            let s0 = Self.fullSizeStart(geometry, 0, y)
            let s1 = Self.fullSizeStart(geometry, 1, y)
            let s2 = Self.fullSizeStart(geometry, 2, y)
            let red =
                geometry.components[0].method.isFullSize
                ? allPlanes.extracting(s0..<(s0 + width)) : allRows.extracting(0..<width)
            let green =
                geometry.components[1].method.isFullSize
                ? allPlanes.extracting(s1..<(s1 + width)) : allRows.extracting(width..<(2 * width))
            let blue =
                geometry.components[2].method.isFullSize
                ? allPlanes.extracting(s2..<(s2 + width)) : allRows.extracting((2 * width)..<(3 * width))
            for x in 0..<width {
                pixels[start + x] = UInt32(blue[x]) | UInt32(green[x]) << 8 | UInt32(red[x]) << 16 | 0xFF00_0000
            }
        case .yCbCr:
            // ycc_rgb_convert (jsimd_ycc_rgb_convert on the host gives the same samples).
            let s0 = Self.fullSizeStart(geometry, 0, y)
            let s1 = Self.fullSizeStart(geometry, 1, y)
            let s2 = Self.fullSizeStart(geometry, 2, y)
            let luma =
                geometry.components[0].method.isFullSize
                ? allPlanes.extracting(s0..<(s0 + width)) : allRows.extracting(0..<width)
            let blueDifference =
                geometry.components[1].method.isFullSize
                ? allPlanes.extracting(s1..<(s1 + width)) : allRows.extracting(width..<(2 * width))
            let redDifference =
                geometry.components[2].method.isFullSize
                ? allPlanes.extracting(s2..<(s2 + width)) : allRows.extracting((2 * width)..<(3 * width))
            JPEGYCbCr.convertRow(luma, blueDifference, redDifference, width: width, into: &pixels, at: start)
        case .cmyk, .ycck, .unknown:
            // CMYK output goes through colorConvertCMYK; .unknown fails at the start of decompression.
            break
        }
    }

    /// Where row `y` of component `index`, which is full size, starts in `planes`: rows are read in place, and the
    /// row above the first and the rows past the component's height are the first and the last
    /// (make_funny_pointers, set_bottom_pointers).
    static func fullSizeStart(_ geometry: JPEGOutputGeometry, _ index: Int, _ y: Int) -> Int {
        let component = geometry.components[index]
        let row = y < 0 ? 0 : (y >= component.height ? component.height - 1 : y)
        return component.planeStart + (component.ringRows == 0 ? row : row % component.ringRows) * component.stride
    }

    /// The colour converter for out_color_space JCS_CMYK: the row `readScanline` made, as C M Y K into `output`.
    func colorConvertCMYK(_ output: inout [UInt8]) {
        let rows = componentRows
        let componentPlanes = planes
        let geometry = outputGeometry
        let y = outputScanline - 1
        let width = imageWidth
        let allRows = rows.span
        let allPlanes = componentPlanes.span
        var bytes = output.mutableSpan
        switch jpegColorSpace {
        case .cmyk:
            // null_convert
            for c in 0..<4 {
                let s = Self.fullSizeStart(geometry, c, y)
                let samples =
                    geometry.components[c].method.isFullSize
                    ? allPlanes.extracting(s..<(s + width)) : allRows.extracting((c * width)..<((c + 1) * width))
                for x in 0..<width {
                    bytes[x * 4 + c] = samples[x]
                }
            }
        case .ycck:
            // ycck_cmyk_convert
            let s0 = Self.fullSizeStart(geometry, 0, y)
            let s1 = Self.fullSizeStart(geometry, 1, y)
            let s2 = Self.fullSizeStart(geometry, 2, y)
            let s3 = Self.fullSizeStart(geometry, 3, y)
            let luma =
                geometry.components[0].method.isFullSize
                ? allPlanes.extracting(s0..<(s0 + width)) : allRows.extracting(0..<width)
            let blueDifference =
                geometry.components[1].method.isFullSize
                ? allPlanes.extracting(s1..<(s1 + width)) : allRows.extracting(width..<(2 * width))
            let redDifference =
                geometry.components[2].method.isFullSize
                ? allPlanes.extracting(s2..<(s2 + width)) : allRows.extracting((2 * width)..<(3 * width))
            let black =
                geometry.components[3].method.isFullSize
                ? allPlanes.extracting(s3..<(s3 + width)) : allRows.extracting((3 * width)..<(4 * width))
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

    /// `v` with the negative lanes set to 0.
    @inline(always)
    private static func nonNegative(_ v: SIMD8<Int16>) -> SIMD8<Int16> {
        v & ~(v &>> 15)
    }

    /// 0...510 as 0...255, the lanes over 255 saturated: -1 (all ones) is or-ed into them.
    @inline(always)
    private static func saturated(_ v: SIMD8<Int16>) -> SIMD8<Int16> {
        v | (0 &- (v &>> 8))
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
        // One check for the three rows, in place of a sliced span of each: the loads below then see a span at least
        // `width` long.
        precondition(
            width >= 0 && lumaRow.count >= width && blueDifferenceRow.count >= width && redDifferenceRow.count >= width
        )
        let luma = lumaRow
        let blueDifference = blueDifferenceRow
        let redDifference = redDifferenceRow
        var x = 0
        do {
            var bytes = pixels.mutableBytes
            let opaque = SIMD8<Int16>(repeating: -256) // 0xFF00: the alpha byte of every pixel, in the high lane
            while width &- x >= 8 {
                // Samples are 0...255, so centring them in Int16 cannot wrap. The terms are the products of the
                // ycc_rgb_convert tables with multipliers that fit Int16 (FIX(1.402) = 65536 + 26345, FIX(1.772) =
                // 2 * 65536 - 14942, and -FIX(0.71414) = -65536 + 18734, the whole multiples moving out of the
                // shifted sum exactly), each at most 226 in magnitude, and Y plus two of them fits Int16.
                let y = SIMD8<Int16>(truncatingIfNeeded: luma.bytes.load(fromByteOffset: x, as: SIMD8<UInt8>.self))
                let cb16 =
                    SIMD8<Int16>(
                        truncatingIfNeeded: blueDifference.bytes.load(fromByteOffset: x, as: SIMD8<UInt8>.self)
                    ) &- 128
                let cr16 =
                    SIMD8<Int16>(
                        truncatingIfNeeded: redDifference.bytes.load(fromByteOffset: x, as: SIMD8<UInt8>.self)
                    ) &- 128
                let cb = SIMD8<Int32>(truncatingIfNeeded: cb16)
                let cr = SIMD8<Int32>(truncatingIfNeeded: cr16)
                let redFraction = SIMD8<Int16>(truncatingIfNeeded: (cr &* 26345 &+ 32768) &>> 16)
                let blueFraction = SIMD8<Int16>(truncatingIfNeeded: (cb &* -14942 &+ 32768) &>> 16)
                let greenFraction = SIMD8<Int16>(truncatingIfNeeded: (cb &* -22554 &+ cr &* 18734 &+ 32768) &>> 16)
                // The sums are -226 ... 481; negative ones go to 0 by the sign mask (no stdlib max, which is a call).
                let red = Self.nonNegative(y &+ cr16 &+ redFraction)
                let green = Self.nonNegative(y &- cr16 &+ greenFraction)
                let blue = Self.nonNegative(y &+ cb16 &+ cb16 &+ blueFraction)
                // Each lane holds one channel in 0...510, whose bit 8 is set when it is over 255: that saturates the
                // byte. Blue and green share a lane (blue in the low byte, green in the high one), red and 0xFF
                // the next, so a pixel is two adjacent 16-bit lanes and the vectors store with no 32-bit widening.
                let blueGreen = (Self.saturated(blue) & 0xFF) | (Self.saturated(green) &<< 8)
                let redOpaque = Self.saturated(red) | opaque
                let low = SIMD8<Int16>(
                    blueGreen[0],
                    redOpaque[0],
                    blueGreen[1],
                    redOpaque[1],
                    blueGreen[2],
                    redOpaque[2],
                    blueGreen[3],
                    redOpaque[3]
                )
                let high = SIMD8<Int16>(
                    blueGreen[4],
                    redOpaque[4],
                    blueGreen[5],
                    redOpaque[5],
                    blueGreen[6],
                    redOpaque[6],
                    blueGreen[7],
                    redOpaque[7]
                )
                // start is a pixel index of the row (the store checks the range), so start + x is far from
                // Int.max / 4 and neither operation can overflow.
                bytes.storeBytes(of: low, toByteOffset: (start &+ x) &* 4, as: SIMD8<Int16>.self)
                bytes.storeBytes(of: high, toByteOffset: (start &+ x) &* 4 &+ 16, as: SIMD8<Int16>.self)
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
