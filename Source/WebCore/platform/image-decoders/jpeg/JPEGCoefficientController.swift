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
// The coefficient controller (jdcoefct.c).

extension JPEGDecompressor {
    // MARK: - Coefficient controller (jdcoefct.c)

    /// start_iMCU_row: reset within-iMCU-row counters for a new row (input side).
    func startIMCURow() {
        // In an interleaved scan, an MCU row is the same as an iMCU row. In a noninterleaved scan,
        // an iMCU row has v_samp_factor MCU rows. But at the bottom of the image, process only what's left.
        if scanComponents.count > 1 {
            mcuRowsPerIMCURow = 1
        } else if inputIMCURow < totalIMCURows - 1 {
            mcuRowsPerIMCURow = components[scanComponents[0]].vSampFactor
        } else {
            mcuRowsPerIMCURow = components[scanComponents[0]].lastRowHeight
        }
        mcuCounter = 0
        mcuVerticalOffset = 0
    }

    /// The per-scan values of the scan's components that the MCU loops read.
    func scanGeometry() -> JPEGScanGeometry {
        var geometry = JPEGScanGeometry()
        geometry.count = scanComponents.count
        for scanIndex in 0..<geometry.count {
            let index = scanComponents[scanIndex]
            let component = components[index]
            let inWholeImage = bufferedImage && !lossless
            geometry.components[scanIndex] = JPEGScanComponentGeometry(
                index: index,
                mcuWidth: component.mcuWidth,
                mcuHeight: component.mcuHeight,
                lastColumnWidth: component.lastColumnWidth,
                lastRowHeight: component.lastRowHeight,
                vSampFactor: component.vSampFactor,
                wholeImageBase: inWholeImage ? wholeImageBase[index] : 0,
                wholeImageBlockWidth: inWholeImage ? wholeImageBlockWidth[index] : 0
            )
        }
        return geometry
    }

    /// decompress_onepass: decompress and return some data in the single-pass case. Puts one iMCU row of
    /// samples into the planes.
    func decompressOnePass(_ encoded: Span<UInt8>) throws(JPEGStop) {
        let lastMCUColumn = mcusPerRow - 1
        let lastIMCURow = totalIMCURows - 1
        let geometry = scanGeometry()
        // Indexed in a loop below; a local keeps each MCU from copying the whole array out of `geometry`.
        let geometryComponents = geometry.components
        var buffer = mcuBuffer
        mcuBuffer = []
        // The planes are taken out of the class for the iMCU row, so the IDCT's stores make no exclusivity-checked
        // access; nothing the entropy decoders call reads `planes`.
        var outputPlanes = planes
        planes = []
        let blockMultipliers = multipliers
        let offsets = planeOffsets
        let widths = planeWidths
        let usedCoefficients = blocksInMCU * 64
        // decode_mcu_fast's inputs, read once: the sequential Huffman decoder without restarts, the one case in which
        // an MCU can take the fast path.
        let fastCapable = !arithmeticCode && !progressiveMode && restartInterval == 0
        let membership = mcuMembership
        let tableNumbers = scanTables
        let dcTables = dcDerived
        let acTables = acDerived
        var entropy = loadFastEntropyState()
        var entropyIsInLocals = false
        // The flags only a decoder other than the fast one sets, read again after each run of it.
        var insufficient = insufficientData
        var unread = unreadMarker
        defer {
            if entropyIsInLocals {
                storeFastEntropyState(entropy)
            }
            mcuBuffer = buffer
            planes = outputPlanes
        }
        // Loop to process as much as one whole iMCU row. The planes go to the IDCT as one span for the row.
        do {
            var planeSpan = outputPlanes.mutableSpan
            for yOffset in mcuVerticalOffset..<mcuRowsPerIMCURow {
                for mcuColumn in mcuCounter...lastMCUColumn {
                    // Try to fetch an MCU. Entropy decoder expects buffer to be zeroed: the MCU's blocks are cleared
                    // in one memset, as jzero_far(MCU_buffer[0], blocks_in_MCU * sizeof(JBLOCK)) does.
                    do {
                        // blocksInMCU is at most maxBlocksInMCU, so the bound is the MCU's; the min lets the loop
                        // lower to one memset with no per-element check.
                        var blocks = buffer.mutableSpan
                        for i in 0..<min(usedCoefficients, blocks.count) {
                            blocks[i] = 0
                        }
                    }
                    // The fast Huffman decoder keeps the entropy state in `entropy` across the MCUs of the call: the class
                    // holds it only while another decoder runs, and again when the call leaves.
                    var decoded = false
                    if fastCapable && !insufficient && unread == 0
                        && encoded.count - entropy.reader.cursor >= Self.fastBufferSize * blocksInMCU
                    {
                        var coefficients = buffer.mutableSpan
                        decoded = Self.decodeMCUFast(
                            encoded, &coefficients, mcuBufferOffsets, count: blocksInMCU, membership: membership,
                            tableNumbers: tableNumbers, dcTables: dcTables, acTables: acTables, state: &entropy)
                        entropyIsInLocals = entropyIsInLocals || decoded
                    }
                    if !decoded {
                        if entropyIsInLocals {
                            storeFastEntropyState(entropy)
                            entropyIsInLocals = false
                        }
                        do {
                            try decodeMCU(encoded, &buffer, mcuBufferOffsets)
                        } catch .suspend {
                            // Suspension forced; update state counters and exit
                            mcuVerticalOffset = yOffset
                            mcuCounter = mcuColumn
                            throw .suspend
                        }
                        if fastCapable {
                            entropy = loadFastEntropyState()
                            insufficient = insufficientData
                            unread = unreadMarker
                        }
                    }
                    // Determine where data should go in output_buf and do the IDCT thing. We skip dummy
                    // blocks at the right and bottom edges (but blkn gets incremented past them!).
                    var blkn = 0
                    for scanIndex in 0..<geometry.count {
                        let component = geometryComponents[scanIndex]
                        let index = component.index
                        let multiplier = blockMultipliers[index]
                        let planeWidth = widths[index]
                        let planeStart = offsets[index]
                        let usefulWidth = mcuColumn < lastMCUColumn ? component.mcuWidth : component.lastColumnWidth
                        let startColumn = mcuColumn * component.mcuWidth * 8
                        var outputRow = (inputIMCURow * component.vSampFactor + yOffset) * 8
                        for yIndex in 0..<component.mcuHeight {
                            if inputIMCURow < lastIMCURow || yOffset + yIndex < component.lastRowHeight {
                                var outputColumn = startColumn
                                for xIndex in 0..<usefulWidth {
                                    let offset = (blkn + xIndex) * 64
                                    Self.inverseDCT(
                                        buffer.span.extracting(offset..<(offset + 64)),
                                        multiplier.span,
                                        into: &planeSpan,
                                        at: planeStart + outputRow * planeWidth + outputColumn,
                                        width: planeWidth
                                    )
                                    outputColumn += 8
                                }
                            }
                            blkn += component.mcuWidth
                            outputRow += 8
                        }
                    }
                }
                // Completed an MCU row, but perhaps not an iMCU row
                mcuCounter = 0
            }
        }
        // Completed the iMCU row, advance counters for next one
        outputIMCURow += 1
        inputIMCURow += 1
        if inputIMCURow < totalIMCURows {
            startIMCURow()
            return
        }
        // Completed the scan
        inScan = false
    }

    /// consume_data: consume input data and store it in the full-image coefficient buffer. We read as much as
    /// one fully interleaved MCU row ("iMCU" row) per call, ie, v_samp_factor block rows for each component in
    /// the scan.
    func consumeData(_ encoded: Span<UInt8>) throws(JPEGStop) -> InputResult {
        guard bufferedImage else {
            // A single-scan file's data is consumed by its output pass.
            throw .suspend
        }
        if lossless {
            return try decompressLossless(encoded)
        }
        let geometry = scanGeometry()
        let geometryComponents = geometry.components
        let first = geometryComponents[0]
        // The coefficients are taken out of the class for the iMCU row, so each MCU's decode makes no
        // exclusivity-checked access to them; nothing the entropy decoders call reads `wholeImage`.
        var image = wholeImage
        wholeImage = []
        defer {
            wholeImage = image
        }
        // Loop to process one whole iMCU row
        for yOffset in mcuVerticalOffset..<mcuRowsPerIMCURow {
            for mcuColumn in mcuCounter..<mcusPerRow {
                // Construct list of pointers to DCT blocks belonging to this MCU
                var offsets = InlineArray<10, Int>(repeating: 0)
                var blkn = 0
                if geometry.count == 1 {
                    // A one-component scan (every progressive AC scan): a constant index, so nothing is copied
                    // out of the array.
                    let startColumn = mcuColumn * first.mcuWidth
                    for yIndex in 0..<first.mcuHeight {
                        let blockRow = inputIMCURow * first.vSampFactor + yIndex + yOffset
                        for xIndex in 0..<first.mcuWidth {
                            let blockColumn = startColumn + xIndex
                            let blockIndex = blockRow * first.wholeImageBlockWidth + blockColumn
                            offsets[blkn] = first.wholeImageBase + blockIndex * 64
                            blkn += 1
                        }
                    }
                } else {
                    for scanIndex in 0..<geometry.count {
                        let component = geometryComponents[scanIndex]
                        let startColumn = mcuColumn * component.mcuWidth
                        let base = component.wholeImageBase
                        let blockWidth = component.wholeImageBlockWidth
                        for yIndex in 0..<component.mcuHeight {
                            let blockRow = inputIMCURow * component.vSampFactor + yIndex + yOffset
                            for xIndex in 0..<component.mcuWidth {
                                offsets[blkn] = base + (blockRow * blockWidth + startColumn + xIndex) * 64
                                blkn += 1
                            }
                        }
                    }
                }
                if !insufficientData {
                    lastGoodIMCURow = inputIMCURow
                }
                // Try to fetch the MCU.
                do {
                    try decodeMCU(encoded, &image, offsets)
                } catch .suspend {
                    // Suspension forced; update state counters and exit
                    mcuVerticalOffset = yOffset
                    mcuCounter = mcuColumn
                    throw .suspend
                }
            }
            // Completed an MCU row, but perhaps not an iMCU row
            mcuCounter = 0
        }
        // Completed the iMCU row, advance counters for next one
        inputIMCURow += 1
        if inputIMCURow < totalIMCURows {
            startIMCURow()
            return .rowCompleted
        }
        // Completed the scan
        inScan = false
        return .scanCompleted
    }

    /// decompress_data: decompress and return some data in the multi-scan case. Always attempts to emit one
    /// fully interleaved MCU row ("iMCU" row).
    func decompressData(_ encoded: Span<UInt8>) throws(JPEGStop) {
        if smoothing {
            try decompressSmoothData(encoded)
            return
        }
        let lastIMCURow = totalIMCURows - 1
        // Force some input to be done if we are getting ahead of the input.
        while inputScanNumber < outputScanNumber
            || (inputScanNumber == outputScanNumber && inputIMCURow <= outputIMCURow)
        {
            if eoiReached {
                break
            }
            _ = try consumeInput(encoded)
        }
        // OK, output from the virtual arrays.
        let image = wholeImage
        let coefficients = image.span
        // The planes are taken out of the class for all the components' blocks, so the IDCT's stores make no
        // exclusivity-checked access; nothing below reads `planes`.
        var allPlanes = planes
        planes = []
        let offsets = planeOffsets
        var plane = allPlanes.mutableSpan
        for index in components.indices {
            let component = components[index]
            let multiplier = multipliers[index]
            let planeWidth = planeWidths[index]
            let base = wholeImageBase[index]
            let blockWidth = wholeImageBlockWidth[index]
            let planeStart = offsets[index]
            var blockRows = component.vSampFactor
            if outputIMCURow == lastIMCURow {
                blockRows = component.heightInBlocks % component.vSampFactor
                if blockRows == 0 {
                    blockRows = component.vSampFactor
                }
            }
            for blockRow in 0..<blockRows {
                let arrayRow = outputIMCURow * component.vSampFactor + blockRow
                let outputRow = arrayRow * 8
                for blockNumber in 0..<component.widthInBlocks {
                    let offset = base + (arrayRow * blockWidth + blockNumber) * 64
                    Self.inverseDCT(
                        coefficients.extracting(offset..<(offset + 64)),
                        multiplier.span,
                        into: &plane,
                        at: planeStart + outputRow * planeWidth + blockNumber * 8,
                        width: planeWidth
                    )
                }
            }
        }
        planes = allPlanes
        outputIMCURow += 1
    }
}

/// The values of one scan component that the coefficient controller's MCU loops read.
struct JPEGScanComponentGeometry {
    /// The component's index in `components`.
    var index = 0
    var mcuWidth = 0
    var mcuHeight = 0
    var lastColumnWidth = 0
    var lastRowHeight = 0
    var vSampFactor = 0
    /// Where the component's blocks start in the whole-image coefficients, and their padded width in blocks
    /// (buffered-image mode only).
    var wholeImageBase = 0
    var wholeImageBlockWidth = 0
}

/// The components of a scan (at most MAX_COMPS_IN_SCAN) as the MCU loops read them.
struct JPEGScanGeometry {
    var count = 0
    var components = InlineArray<4, JPEGScanComponentGeometry>(repeating: JPEGScanComponentGeometry())
}
