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
    func readScanline() throws(JPEGStop) -> Bool {
        if dataPrecision != 8 && !lossless {
            throw .error(.badPrecision)
        }
        while outputScanline >= rowsReady {
            do {
                if lossless {
                    if bufferedImage {
                        try outputLosslessData()
                    } else {
                        _ = try decompressLossless()
                    }
                } else if bufferedImage {
                    try decompressData()
                } else {
                    try decompressOnePass()
                }
            } catch .suspend {
                return false
            }
            decodedIMCURows += 1
        }
        var rows = componentRows
        componentRows = []
        if rows.count != components.count {
            rows = [[UInt8]](repeating: [UInt8](repeating: 0, count: imageWidth), count: components.count)
        }
        for index in rows.indices {
            upsampledRow(index, outputScanline, into: &rows[index])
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
            let grayRow = rows[0]
            let gray = grayRow.span
            for x in 0..<width {
                let value = UInt32(gray[x])
                pixels[start + x] = value | value << 8 | value << 16 | 0xFF00_0000
            }
        case .rgb:
            // rgb_rgb_convert
            let redRow = rows[0]
            let greenRow = rows[1]
            let blueRow = rows[2]
            let red = redRow.span
            let green = greenRow.span
            let blue = blueRow.span
            for x in 0..<width {
                pixels[start + x] = UInt32(blue[x]) | UInt32(green[x]) << 8 | UInt32(red[x]) << 16 | 0xFF00_0000
            }
        case .yCbCr:
            // ycc_rgb_convert (jsimd_ycc_rgb_convert on the host gives the same samples).
            let yRow = rows[0]
            let cbRow = rows[1]
            let crRow = rows[2]
            let luma = yRow.span
            let blueDifference = cbRow.span
            let redDifference = crRow.span
            let crRTable = JPEGColorTables.crR
            let cbBTable = JPEGColorTables.cbB
            let crGTable = JPEGColorTables.crG
            let cbGTable = JPEGColorTables.cbG
            let crR = crRTable.span
            let cbB = cbBTable.span
            let crG = crGTable.span
            let cbG = cbGTable.span
            for x in 0..<width {
                let y = Int(luma[x])
                let cb = Int(blueDifference[x])
                let cr = Int(redDifference[x])
                let red = UInt32(JPEGColorTables.rangeLimit(y + crR[cr]))
                let green = UInt32(JPEGColorTables.rangeLimit(y + ((cbG[cb] + crG[cr]) >> 16)))
                let blue = UInt32(JPEGColorTables.rangeLimit(y + cbB[cb]))
                pixels[start + x] = blue | green << 8 | red << 16 | 0xFF00_0000
            }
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
            for c in 0..<4 {
                let componentRow = rows[c]
                let samples = componentRow.span
                for x in 0..<width {
                    bytes[x * 4 + c] = samples[x]
                }
            }
        case .ycck:
            // ycck_cmyk_convert
            let yRow = rows[0]
            let cbRow = rows[1]
            let crRow = rows[2]
            let kRow = rows[3]
            let luma = yRow.span
            let blueDifference = cbRow.span
            let redDifference = crRow.span
            let black = kRow.span
            let crRTable = JPEGColorTables.crR
            let cbBTable = JPEGColorTables.cbB
            let crGTable = JPEGColorTables.crG
            let cbGTable = JPEGColorTables.cbG
            let crR = crRTable.span
            let cbB = cbBTable.span
            let crG = crGTable.span
            let cbG = cbGTable.span
            for x in 0..<width {
                let y = Int(luma[x])
                let cb = Int(blueDifference[x])
                let cr = Int(redDifference[x])
                // Range-limiting is essential due to noise introduced by DCT losses.
                bytes[x * 4] = JPEGColorTables.rangeLimit(255 - (y + crR[cr]))
                bytes[x * 4 + 1] = JPEGColorTables.rangeLimit(255 - (y + ((cbG[cb] + crG[cr]) >> 16)))
                bytes[x * 4 + 2] = JPEGColorTables.rangeLimit(255 - (y + cbB[cb]))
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

/// build_ycc_rgb_table, and the sample range-limit table (prepare_range_limit_table) as the colour converters
/// index it.
enum JPEGColorTables {
    private static let scaleBits = 16
    private static let oneHalf = 1 << (scaleBits - 1)
    private static func fix(_ x: Double) -> Int {
        Int(x * Double(1 << scaleBits) + 0.5)
    }

    // i is the actual input pixel value, in the range 0..MAXJSAMPLE. The Cb or Cr value we are
    // thinking of is x = i - CENTERJSAMPLE.
    static let crR: [Int] = (0..<256).map { (fix(1.40200) * ($0 - 128) + oneHalf) >> scaleBits }
    static let cbB: [Int] = (0..<256).map { (fix(1.77200) * ($0 - 128) + oneHalf) >> scaleBits }
    static let crG: [Int] = (0..<256).map { -fix(0.71414) * ($0 - 128) }
    // We also add in ONE_HALF so that need not do it in inner loop
    static let cbG: [Int] = (0..<256).map { -fix(0.34414) * ($0 - 128) + oneHalf }

    /// range_limit[x] for the colour converters' arguments.
    @inline(always)
    static func rangeLimit(_ x: Int) -> UInt8 {
        UInt8(clamping: x)
    }
}
