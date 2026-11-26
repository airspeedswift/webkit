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

    /// The offsets of the MCU's blocks in `mcuBuffer`.
    lazy var mcuBufferOffsets: [Int] = (0..<10).map { $0 * 64 }

    /// decompress_onepass: decompress and return some data in the single-pass case. Puts one iMCU row of
    /// samples into the planes.
    func decompressOnePass() throws(JPEGStop) {
        let lastMCUColumn = mcusPerRow - 1
        let lastIMCURow = totalIMCURows - 1
        // Loop to process as much as one whole iMCU row
        for yOffset in mcuVerticalOffset..<mcuRowsPerIMCURow {
            for mcuColumn in mcuCounter...lastMCUColumn {
                // Try to fetch an MCU. Entropy decoder expects buffer to be zeroed.
                for index in 0..<(blocksInMCU * 64) {
                    mcuBuffer[index] = 0
                }
                do {
                    try decodeMCU(&mcuBuffer, mcuBufferOffsets)
                } catch .suspend {
                    // Suspension forced; update state counters and exit
                    mcuVerticalOffset = yOffset
                    mcuCounter = mcuColumn
                    throw .suspend
                }
                // Determine where data should go in output_buf and do the IDCT thing. We skip dummy
                // blocks at the right and bottom edges (but blkn gets incremented past them!).
                var blkn = 0
                for index in scanComponents {
                    let component = components[index]
                    let usefulWidth = mcuColumn < lastMCUColumn ? component.mcuWidth : component.lastColumnWidth
                    let startColumn = mcuColumn * component.mcuWidth * 8
                    var outputRow = (inputIMCURow * component.vSampFactor + yOffset) * 8
                    for yIndex in 0..<component.mcuHeight {
                        if inputIMCURow < lastIMCURow || yOffset + yIndex < component.lastRowHeight {
                            var outputColumn = startColumn
                            for xIndex in 0..<usefulWidth {
                                inverseDCT(index, mcuBuffer, (blkn + xIndex) * 64, outputRow, outputColumn)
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
    func consumeData() throws(JPEGStop) -> InputResult {
        guard bufferedImage else {
            // A single-scan file's data is consumed by its output pass.
            throw .suspend
        }
        if lossless {
            return try decompressLossless()
        }
        // Loop to process one whole iMCU row
        for yOffset in mcuVerticalOffset..<mcuRowsPerIMCURow {
            for mcuColumn in mcuCounter..<mcusPerRow {
                // Construct list of pointers to DCT blocks belonging to this MCU
                var offsets: [Int] = []
                for index in scanComponents {
                    let component = components[index]
                    let startColumn = mcuColumn * component.mcuWidth
                    for yIndex in 0..<component.mcuHeight {
                        let blockRow = inputIMCURow * component.vSampFactor + yIndex + yOffset
                        for xIndex in 0..<component.mcuWidth {
                            offsets.append((blockRow * wholeImageBlockWidth[index] + startColumn + xIndex) * 64)
                        }
                    }
                }
                if !insufficientData {
                    lastGoodIMCURow = inputIMCURow
                }
                // Try to fetch the MCU.
                do {
                    try decodeMCUIntoWholeImage(offsets)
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

    /// decode_mcu over blocks of the whole-image arrays; each block belongs to the component its MCU
    /// membership names.
    func decodeMCUIntoWholeImage(_ offsets: [Int]) throws(JPEGStop) {
        // The blocks of one MCU can belong to up to four arrays: decode into the MCU buffer from the arrays'
        // current coefficients, then copy back.
        for blkn in 0..<blocksInMCU {
            let index = scanComponents[mcuMembership[blkn]]
            for k in 0..<64 {
                mcuBuffer[blkn * 64 + k] = wholeImage[index][offsets[blkn] + k]
            }
        }
        // The C++ decodes straight into the arrays, so a suspension in the middle of an MCU leaves the blocks it had
        // decoded so far (the MCU is decoded again from its start when more data arrives); copy back on every exit.
        defer {
            for blkn in 0..<blocksInMCU {
                let index = scanComponents[mcuMembership[blkn]]
                for k in 0..<64 {
                    wholeImage[index][offsets[blkn] + k] = mcuBuffer[blkn * 64 + k]
                }
            }
        }
        try decodeMCU(&mcuBuffer, mcuBufferOffsets)
    }

    /// decompress_data: decompress and return some data in the multi-scan case. Always attempts to emit one
    /// fully interleaved MCU row ("iMCU" row).
    func decompressData() throws(JPEGStop) {
        if smoothing {
            try decompressSmoothData()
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
            _ = try consumeInput()
        }
        // OK, output from the virtual arrays.
        for index in components.indices {
            let component = components[index]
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
                    let offset = (arrayRow * wholeImageBlockWidth[index] + blockNumber) * 64
                    inverseDCT(index, wholeImage[index], offset, outputRow, blockNumber * 8)
                }
            }
        }
        outputIMCURow += 1
    }
}
