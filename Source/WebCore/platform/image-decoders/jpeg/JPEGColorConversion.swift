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

    /// jpeg_read_scanlines(cinfo, &row, 1) into `output`, 4 bytes per pixel (B, G, R, 0xFF, or C, M, Y, K);
    /// `false` when the pipeline suspends before the row is ready.
    func readScanline(_ output: inout [UInt8]) throws(JPEGStop) -> Bool {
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
        colorConvert(outputScanline, &output)
        outputScanline += 1
        return true
    }

    var componentRows: [[Int]] = []

    /// The colour converter for out_color_space JCS_EXT_BGRA or JCS_CMYK.
    func colorConvert(_ y: Int, _ output: inout [UInt8]) {
        if componentRows.count != components.count {
            componentRows = [[Int]](repeating: [Int](repeating: 0, count: imageWidth), count: components.count)
        }
        for index in components.indices {
            upsampledRow(index, y, into: &componentRows[index])
        }
        switch jpegColorSpace {
        case .grayscale:
            // gray_rgb_convert
            for x in 0..<imageWidth {
                let value = UInt8(componentRows[0][x])
                output[x * 4] = value
                output[x * 4 + 1] = value
                output[x * 4 + 2] = value
                output[x * 4 + 3] = 0xFF
            }
        case .rgb:
            // rgb_rgb_convert
            for x in 0..<imageWidth {
                output[x * 4] = UInt8(componentRows[2][x])
                output[x * 4 + 1] = UInt8(componentRows[1][x])
                output[x * 4 + 2] = UInt8(componentRows[0][x])
                output[x * 4 + 3] = 0xFF
            }
        case .yCbCr:
            // ycc_rgb_convert (jsimd_ycc_rgb_convert on the host gives the same samples).
            for x in 0..<imageWidth {
                let y = componentRows[0][x]
                let cb = componentRows[1][x]
                let cr = componentRows[2][x]
                let red = JPEGColorTables.rangeLimit(y + JPEGColorTables.crR[cr])
                let green = JPEGColorTables.rangeLimit(
                    y + ((JPEGColorTables.cbG[cb] + JPEGColorTables.crG[cr]) >> 16))
                let blue = JPEGColorTables.rangeLimit(y + JPEGColorTables.cbB[cb])
                output[x * 4] = blue
                output[x * 4 + 1] = green
                output[x * 4 + 2] = red
                output[x * 4 + 3] = 0xFF
            }
        case .cmyk:
            // null_convert
            for x in 0..<imageWidth {
                for c in 0..<4 {
                    output[x * 4 + c] = UInt8(componentRows[c][x])
                }
            }
        case .ycck:
            // ycck_cmyk_convert
            for x in 0..<imageWidth {
                let y = componentRows[0][x]
                let cb = componentRows[1][x]
                let cr = componentRows[2][x]
                // Range-limiting is essential due to noise introduced by DCT losses.
                output[x * 4] = JPEGColorTables.rangeLimit(255 - (y + JPEGColorTables.crR[cr]))
                output[x * 4 + 1] = JPEGColorTables.rangeLimit(
                    255 - (y + ((JPEGColorTables.cbG[cb] + JPEGColorTables.crG[cr]) >> 16)))
                output[x * 4 + 2] = JPEGColorTables.rangeLimit(255 - (y + JPEGColorTables.cbB[cb]))
                // K passes through unchanged
                output[x * 4 + 3] = UInt8(componentRows[3][x])
            }
        case .unknown:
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
