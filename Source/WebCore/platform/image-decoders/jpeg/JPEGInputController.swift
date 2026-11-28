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
// The input controller and the application interface (jdinput.c, jdapimin.c, jdapistd.c).

extension JPEGDecompressor {
    // MARK: - Input controller (jdinput.c)

    static func divRoundUp(_ a: Int, _ b: Int) -> Int {
        (a + b - 1) / b
    }

    /// initial_setup: called once, when the first SOS marker is reached.
    func initialSetup() throws(JPEGStop) {
        // Make sure image isn't bigger than I can handle
        if imageHeight > Self.maxDimension || imageWidth > Self.maxDimension {
            throw .error(.imageTooBig)
        }
        if lossless {
            if dataPrecision < 2 || dataPrecision > 16 {
                throw .error(.badPrecision)
            }
        } else if dataPrecision != 8 && dataPrecision != 12 {
            throw .error(.badPrecision)
        }
        // Check that number of components won't exceed internal array sizes
        if components.count > Self.maxComponents {
            throw .error(.componentCount)
        }
        maxHSampFactor = 1
        maxVSampFactor = 1
        for component in components {
            if component.hSampFactor <= 0 || component.hSampFactor > Self.maxSampFactor
                || component.vSampFactor <= 0 || component.vSampFactor > Self.maxSampFactor
            {
                throw .error(.badSampling)
            }
            maxHSampFactor = max(maxHSampFactor, component.hSampFactor)
            maxVSampFactor = max(maxVSampFactor, component.vSampFactor)
        }
        for index in components.indices {
            let h = components[index].hSampFactor
            let v = components[index].vSampFactor
            components[index].widthInBlocks = Self.divRoundUp(imageWidth * h, maxHSampFactor * dataUnit)
            components[index].heightInBlocks = Self.divRoundUp(imageHeight * v, maxVSampFactor * dataUnit)
            components[index].downsampledWidth = Self.divRoundUp(imageWidth * h, maxHSampFactor)
            components[index].downsampledHeight = Self.divRoundUp(imageHeight * v, maxVSampFactor)
        }
        totalIMCURows = Self.divRoundUp(imageHeight, maxVSampFactor * dataUnit)
        // Decide whether file contains multiple scans
        hasMultipleScans = scanComponents.count < components.count || progressiveMode
    }

    /// The size of a data unit in samples: a block of 8 by 8, or a sample in lossless files.
    var dataUnit: Int {
        lossless ? 1 : 8
    }

    /// per_scan_setup: do computations that are needed before processing a JPEG scan.
    func perScanSetup() throws(JPEGStop) {
        onePassScan = nil
        if scanComponents.count == 1 {
            // Noninterleaved (single-component) scan
            let index = scanComponents[0]
            mcusPerRow = components[index].widthInBlocks
            mcuRowsInScan = components[index].heightInBlocks
            components[index].mcuWidth = 1
            components[index].mcuHeight = 1
            components[index].mcuBlocks = 1
            components[index].lastColumnWidth = 1
            let tmp = components[index].heightInBlocks % components[index].vSampFactor
            components[index].lastRowHeight = tmp == 0 ? components[index].vSampFactor : tmp
            blocksInMCU = 1
            mcuMembership[0] = 0
        } else {
            // Interleaved (multi-component) scan
            mcusPerRow = Self.divRoundUp(imageWidth, maxHSampFactor * dataUnit)
            mcuRowsInScan = Self.divRoundUp(imageHeight, maxVSampFactor * dataUnit)
            blocksInMCU = 0
            for (scanIndex, index) in scanComponents.enumerated() {
                var component = components[index]
                component.mcuWidth = component.hSampFactor
                component.mcuHeight = component.vSampFactor
                component.mcuBlocks = component.mcuWidth * component.mcuHeight
                let tmpWidth = component.widthInBlocks % component.mcuWidth
                component.lastColumnWidth = tmpWidth == 0 ? component.mcuWidth : tmpWidth
                let tmpHeight = component.heightInBlocks % component.mcuHeight
                component.lastRowHeight = tmpHeight == 0 ? component.mcuHeight : tmpHeight
                components[index] = component
                // Prepare array describing MCU composition
                if blocksInMCU + component.mcuBlocks > Self.maxBlocksInMCU {
                    throw .error(.badMCUSize)
                }
                for _ in 0..<component.mcuBlocks {
                    mcuMembership[blocksInMCU] = scanIndex
                    blocksInMCU += 1
                }
            }
        }
    }

    /// latch_quant_tables: save away a copy of the Q-table referenced by each component present in the current
    /// scan, unless already saved.
    func latchQuantTables() throws(JPEGStop) {
        for index in scanComponents where quantLatched & (1 << index) == 0 {
            let number = components[index].quantTableNumber
            guard number >= 0, number < 4, quantDefined & (1 << number) != 0 else {
                throw .error(.noQuantTable)
            }
            latchedQuantTables[index] = quantTables[number]
            quantLatched |= 1 << index
        }
    }

    /// start_input_pass: initialize the input modules to read a scan of compressed data.
    func startInputPass() throws(JPEGStop) {
        try perScanSetup()
        if !lossless {
            try latchQuantTables()
        }
        if lossless {
            try startPassLossless()
        } else if arithmeticCode {
            try startPassArithmeticDecoder()
        } else {
            try startPassHuffmanDecoder()
        }
        // start_input_pass of the coefficient controller.
        inputIMCURow = 0
        startIMCURow()
        inScan = true
    }

    /// consume_markers: read JPEG markers before, between, or after compressed-data scans.
    enum InputResult {
        case reachedSOS, reachedEOI, rowCompleted, scanCompleted
    }

    func consumeMarkers(_ encoded: Span<UInt8>) throws(JPEGStop) -> InputResult {
        // After hitting EOI, read no further
        if eoiReached {
            return .reachedEOI
        }
        switch try readMarkers(encoded) {
        case .reachedSOS:
            if inHeaders {
                // 1st SOS
                try initialSetup()
                inHeaders = false
                // Note: start_input_pass must be called by jdmaster.c before any more input can be
                // consumed. jdapimin.c is responsible for enforcing this sequencing.
            } else {
                // 2nd or later SOS marker
                if !hasMultipleScans {
                    throw .error(.eoiExpected)
                }
                try startInputPass()
            }
            return .reachedSOS
        case .reachedEOI:
            eoiReached = true
            if inHeaders {
                // Tables-only datastream, apparently
                if sawSOF {
                    throw .error(.sofNoSOS)
                }
            } else if outputScanNumber > inputScanNumber {
                // Prevent infinite loop in coef ctlr's decompress_data routine if user set
                // output_scan_number larger than number of scans.
                outputScanNumber = inputScanNumber
            }
            return .reachedEOI
        }
    }

    /// inputctl->consume_input.
    func consumeInput(_ encoded: Span<UInt8>) throws(JPEGStop) -> InputResult {
        inScan ? try consumeData(encoded) : try consumeMarkers(encoded)
    }

    // MARK: - The application interface (jdapimin.c, jdapistd.c)

    /// jpeg_read_header(cinfo, TRUE): returns when the first SOS has been read; throws `.suspend` otherwise.
    func readHeader(_ encoded: Span<UInt8>) throws(JPEGStop) {
        switch try consumeMarkers(encoded) {
        case .reachedSOS:
            defaultDecompressParameters()
        case .reachedEOI:
            // require_image is TRUE.
            throw .error(.noImage)
        case .rowCompleted, .scanCompleted:
            break
        }
    }

    /// default_decompress_parms, then the out_color_space WebCore chooses; `false` for a colour space WebCore
    /// fails.
    func defaultDecompressParameters() {
        switch components.count {
        case 1:
            jpegColorSpace = .grayscale
        case 3:
            if sawJFIFMarker {
                jpegColorSpace = .yCbCr // JFIF implies YCbCr
            } else if sawAdobeMarker {
                // Another transform is a warning (JWRN_ADOBE_XFORM), and YCbCr is assumed.
                jpegColorSpace = adobeTransform == 0 ? .rgb : .yCbCr
            } else {
                let cid0 = components[0].componentID
                let cid1 = components[1].componentID
                let cid2 = components[2].componentID
                if cid0 == 1 && cid1 == 2 && cid2 == 3 {
                    jpegColorSpace = lossless ? .rgb : .yCbCr // assume RGB w/out marker, or JFIF
                } else if cid0 == 82 && cid1 == 71 && cid2 == 66 {
                    jpegColorSpace = .rgb // ASCII 'R', 'G', 'B'
                } else {
                    jpegColorSpace = lossless ? .rgb : .yCbCr
                }
            }
        case 4:
            if sawAdobeMarker {
                // Another transform is a warning (JWRN_ADOBE_XFORM), and YCCK is assumed.
                jpegColorSpace = adobeTransform == 0 ? .cmyk : .ycck
            } else {
                jpegColorSpace = .cmyk
            }
        default:
            jpegColorSpace = .unknown
        }
        outputCMYK = jpegColorSpace == .cmyk || jpegColorSpace == .ycck
        // Decide whether file contains multiple scans; WebCore then sets buffered_image to
        // jpeg_has_multiple_scans.
        bufferedImage = hasMultipleScans
    }

    /// jinit_master_decompress's master_selection, for WebCore's settings.
    func masterSelection() throws(JPEGStop) {
        // jinit_color_deconverter: the component count must agree with the colour space.
        switch jpegColorSpace {
        case .grayscale:
            if components.count != 1 {
                throw .error(.badJColorspace)
            }
        case .rgb, .yCbCr:
            if components.count != 3 {
                throw .error(.badJColorspace)
            }
        case .cmyk, .ycck:
            if components.count != 4 {
                throw .error(.badJColorspace)
            }
        case .unknown:
            throw .error(.conversionNotImplemented)
        }
        if lossless {
            // NOTE: We do not allow any lossy color conversion algorithms in lossless mode. Only RGB
            // to BGRA and CMYK to CMYK convert. A precision over 8 is not refused here: only the first
            // jpeg_read_scanlines of the 8-bit API refuses it (readScanline).
            if outputCMYK ? jpegColorSpace != .cmyk : jpegColorSpace != .rgb {
                throw .error(.conversionNotImplemented)
            }
        }
        // jinit_upsampler.
        try selectUpsamplers()
        if lossless {
            // jinit_lossless_decompressor, jinit_lhuff_decoder and jinit_d_diff_controller: lossless arithmetic
            // coding is not implemented.
            if arithmeticCode {
                throw .error(.arithNotImplemented)
            }
            diffRowStride = components.map { Self.divRoundUp($0.widthInBlocks, $0.hSampFactor) * $0.hSampFactor }
            diffRowBase = []
            diffRowBase.reserveCapacity(components.count)
            var diffRowTotal = 0
            for index in components.indices {
                diffRowBase.append(diffRowTotal)
                diffRowTotal += components[index].vSampFactor * diffRowStride[index]
            }
            diffRows = [Int](repeating: 0, count: diffRowTotal)
            undiffRows = diffRows
            if bufferedImage {
                wholeSamples = components.map {
                    [UInt8](repeating: 0, count: $0.widthInBlocks * totalIMCURows * $0.vSampFactor)
                }
                wholeDefinedIMCURows = [Int](repeating: 0, count: components.count)
            }
        } else if arithmeticCode {
            // jinit_arith_decoder: the progression status starts at -1.
            if progressiveMode {
                coefBits = [Int](repeating: -1, count: components.count * 2 * 64)
            }
        } else if progressiveMode {
            // jinit_phuff_decoder: no standard tables, and the progression status starts at -1.
            coefBits = [Int](repeating: -1, count: components.count * 2 * 64)
        } else {
            // jinit_huff_decoder: the motion-JPEG rule.
            standardHuffmanTables()
        }
        // jinit_d_coef_controller.
        if bufferedImage && !lossless {
            wholeImage = []
            wholeImageBase = []
            wholeImageBlockWidth = []
            for component in components {
                let width = Self.divRoundUp(component.widthInBlocks, component.hSampFactor) * component.hSampFactor
                let height = Self.divRoundUp(component.heightInBlocks, component.vSampFactor) * component.vSampFactor
                wholeImageBase.append(wholeImage.count)
                wholeImage.append(contentsOf: repeatElement(0, count: width * height * 64))
                wholeImageBlockWidth.append(width)
            }
        }
        // jinit_inverse_dct: the multiplier tables start zeroed.
        onePassScan = nil
        multipliers = [Int16](repeating: 0, count: components.count * 64)
        // Built in locals and stored once: no access to a class array per component.
        let unit = dataUnit
        let isLossless = lossless
        let widths = components.map { $0.widthInBlocks * unit }
        // Reserved before the first append: `[0]` would hold one element and grow at the second.
        var offsets: [Int] = []
        offsets.reserveCapacity(components.count + 1)
        offsets.append(0)
        // A single-scan file's output passes read only the iMCU rows around the one being decoded: the row above the
        // upsampler's context (with context rows, the last row group of an iMCU row waits for the next), so the planes
        // are a ring of two iMCU rows, or of one without context rows. The multi-scan decode keeps the whole image.
        let ringIMCU = isLossless || bufferedImage ? totalIMCURows : min(totalIMCURows, needContextRows ? 2 : 1)
        let ring = !isLossless && ringIMCU < totalIMCURows ? ringIMCU : 0
        var outputComponents = InlineArray<4, JPEGOutputComponent>(repeating: JPEGOutputComponent())
        let methods = upsampleMethods
        for (index, component) in components.enumerated() {
            // Each plane is its width by the rows of all its iMCU rows; in a lossless file it is one iMCU row, the
            // sample buffer of jddiffct.c (the whole image is kept only by `wholeSamples`, for a multi-scan or
            // buffered-image file, as the C++'s whole_image arrays are).
            let start = offsets[index]
            let ringRows = isLossless ? component.vSampFactor : ring * component.vSampFactor * unit
            let end = start + widths[index] * (isLossless ? 1 : ringIMCU) * component.vSampFactor * unit
            offsets.append(end)
            outputComponents[index] = JPEGOutputComponent(
                planeStart: start,
                planeEnd: end,
                stride: widths[index],
                width: component.downsampledWidth,
                height: component.downsampledHeight,
                method: methods[index],
                ringRows: ringRows
            )
        }
        planes = [UInt8](repeating: 0, count: offsets[components.count])
        planeWidths = widths
        planeOffsets = offsets
        ringIMCURows = ring
        outputGeometry = JPEGOutputGeometry(count: components.count, components: outputComponents)
        // Initialize input side of decompressor to consume first scan.
        try startInputPass()
        masterInitialized = true
    }

    /// std_huff_tables: set the standard Huffman tables for any of tables 0 and 1 not defined.
    func standardHuffmanTables() {
        // The standard tables are not copied in: the slot is marked, and its derived table is the standard one.
        huffmanStandard |= ~huffmanDefined & 0b0011_0011
    }

    /// jpeg_start_decompress. In buffered-image mode it only initializes; the output passes are
    /// jpeg_start_output's.
    func startDecompress() throws(JPEGStop) {
        if !masterInitialized {
            try masterSelection()
            if bufferedImage {
                return
            }
        }
        // The single-scan file needs no absorbing pass.
        outputScanNumber = inputScanNumber
        prepareForOutputPass()
    }

    /// prepare_for_output_pass: the IDCT multipliers, and the main controller's and upsampler's start_pass.
    func prepareForOutputPass() {
        onePassScan = nil
        for index in components.indices {
            // ISLOW: multipliers are equal to raw quantization coefficients
            guard quantLatched & (1 << index) != 0 else {
                continue
            }
            let table = latchedQuantTables[index]
            var out = multipliers.mutableSpan
            for k in 0..<64 {
                out[index * 64 + k] = Int16(truncatingIfNeeded: table[k])
            }
        }
        if lossless {
            // start_pass_lossless is the inverse DCT's start_pass: every output pass sets the
            // undifferencers back to the first-row function, in the middle of an input scan too.
            for index in 0..<undifferenceMode.count {
                undifferenceMode[index] = 0
            }
        }
        // start_output_pass of the coefficient controller: a multi-pass decode chooses its smoothing.
        if bufferedImage {
            smoothing = smoothingOK()
        }
        outputIMCURow = 0
        decodedIMCURows = 0
        outputScanline = 0
    }

    /// jpeg_consume_input, for the progressive loop.
    enum ConsumeStatus {
        case suspended, reachedSOS, reachedEOI, rowCompleted, scanCompleted
    }

    func consumeInputStep(_ encoded: Span<UInt8>) throws(JPEGStop) -> ConsumeStatus {
        do {
            switch try consumeInput(encoded) {
            case .reachedSOS:
                return .reachedSOS
            case .reachedEOI:
                return .reachedEOI
            case .rowCompleted:
                return .rowCompleted
            case .scanCompleted:
                return .scanCompleted
            }
        } catch .suspend {
            return .suspended
        }
    }

    /// jpeg_start_output.
    func startOutput(_ scanNumber: Int) {
        var scan = max(scanNumber, 1)
        // Limit scan number to valid range
        if eoiReached && scan > inputScanNumber {
            scan = inputScanNumber
        }
        outputScanNumber = scan
        prepareForOutputPass()
    }

    /// WebCore's `m_info.output_scanline = 0`, to output the next pass.
    func resetOutputScanline() {
        outputScanline = 0
    }

    /// jpeg_finish_output: read markers until the next scan starts or EOI; throws `.suspend` otherwise.
    func finishOutput(_ encoded: Span<UInt8>) throws(JPEGStop) {
        while inputScanNumber <= outputScanNumber && !eoiReached {
            _ = try consumeInput(encoded)
        }
    }

    /// jpeg_finish_decompress, after every row: reads to EOI; throws `.suspend` until it arrives.
    func finishDecompress(_ encoded: Span<UInt8>) throws(JPEGStop) {
        while !eoiReached {
            _ = try consumeInput(encoded)
        }
    }
}
