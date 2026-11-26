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
// The lossless decoder (jdlossls.c, jddiffct.c, jdlhuff.c).

extension JPEGDecompressor {
    // MARK: - Lossless (jdlossls.c, jddiffct.c, jdlhuff.c)

    /// start_pass of jdlhuff.c, then start_input_pass of jddiffct.c (with start_pass_lossless): initialize for a
    /// lossless scan.
    func startPassLossless() throws(JPEGStop) {
        for index in scanComponents {
            let component = components[index]
            dcDerived[component.dcTableNumber & 3] = try makeDerivedTable(isDC: true, component.dcTableNumber)
        }
        // Initialize bitread state variables
        bitsLeft = 0
        getBuffer = 0
        insufficientData = false

        // Check that the scan parameters Ss, Se, Ah, Al are OK for lossless JPEG. Ss is the predictor
        // selection value (1 to 7), Se and Ah are not used and should be zero, and Al is the point transform
        // (0 to data precision - 1).
        if ss < 1 || ss > 7 || se != 0 || ah != 0 || al >= dataPrecision {
            throw .error(.badProgression)
        }
        // Set undifference functions to first row function
        for index in 0..<undifferenceMode.count {
            undifferenceMode[index] = 0
        }
        // Check that the restart interval is an integer multiple of the number of MCUs in an MCU
        // row.
        if restartInterval % mcusPerRow != 0 {
            throw .error(.badRestart)
        }
        // Initialize restart counter
        restartRowsToGo = restartInterval / mcusPerRow
    }

    /// decode_mcus of jdlhuff.c for MCU row `row` of the iMCU row: the number of the `count` MCUs from `column`
    /// that were decoded before the source ran out.
    func decodeLosslessMCUs(_ encoded: Span<UInt8>, row: Int, from column: Int, count: Int) -> Int {
        // If we've run out of data, zero out the buffers and return. By resetting the undifferencer,
        // the output samples will be CENTERJSAMPLE.
        if insufficientData {
            for index in scanComponents {
                let component = components[index]
                for yIndex in 0..<component.mcuHeight {
                    let start = (row + yIndex) * diffRowStride[index] + column * component.mcuWidth
                    for position in start..<(start + count * component.mcuWidth) {
                        diffRows[index][position] = 0
                    }
                }
            }
            for index in 0..<undifferenceMode.count {
                undifferenceMode[index] = 0
            }
            return count
        }
        var state = makeBitState()
        defer {
            storeBitFlags(state)
        }
        for mcuNumber in 0..<count {
            let mcuColumn = column + mcuNumber
            do {
                for scanIndex in scanComponents.indices {
                    let index = scanComponents[scanIndex]
                    let component = components[index]
                    let table = dcDerived[component.dcTableNumber & 3]
                    for yIndex in 0..<component.mcuHeight {
                        var output = (row + yIndex) * diffRowStride[index] + mcuColumn * component.mcuWidth
                        for _ in 0..<component.mcuWidth {
                            // Section H.2.2: decode the sample difference
                            var s = try Self.huffDecode(encoded, &state, table)
                            if s != 0 {
                                if s == 16 {  // special case: always output 32768
                                    s = 32768
                                } else {  // normal case: fetch subsequent bits
                                    try Self.checkBitBuffer(encoded, &state, s)
                                    let r = Self.getBits(&state, s)
                                    s = Self.huffExtend(r, s)
                                }
                            }
                            // Output the sample difference
                            diffRows[index][output] = s
                            output += 1
                        }
                    }
                }
            } catch {
                return mcuNumber
            }
            // Completed MCU, so update state
            position = state.cursor
            getBuffer = state.buffer
            bitsLeft = state.bits
        }
        return count
    }

    /// The undifferencers of jdlossls.c: the row `row` of the component's differences, undifferenced against the
    /// row `previous` of its samples, into the row `row`.
    func undifference(_ index: Int, row: Int, previous: Int) {
        let width = components[index].widthInBlocks
        let stride = diffRowStride[index]
        let diffStart = row * stride
        let previousStart = previous * stride
        let start = row * stride
        let mode = undifferenceMode[index]
        if mode == 0 {
            // The first sample in the row is undifferenced using the special predictor constant
            // x=2^(P-Pt-1). The rest of the samples are undifferenced using the 1-D horizontal predictor (1).
            var ra = (diffRows[index][diffStart] + (1 << (dataPrecision - al - 1))) & 0xFFFF
            undiffRows[index][start] = ra
            for x in 1..<max(width, 1) {
                ra = (diffRows[index][diffStart + x] + ra) & 0xFFFF
                undiffRows[index][start + x] = ra
            }
            // Now that we have undifferenced the first row, we want to use the undifferencer that
            // corresponds to the predictor specified in the scan header.
            undifferenceMode[index] = ss
            return
        }
        // The first sample in the row is undifferenced using the vertical predictor (2). The rest of
        // the samples are undifferenced using the predictor specified in the scan header. prev_row and the output
        // may be the same storage, so Rb and Rc are buffered before the sample is written.
        var rb = undiffRows[index][previousStart]
        var ra = (diffRows[index][diffStart] + rb) & 0xFFFF
        undiffRows[index][start] = ra
        var rc = 0
        for x in 1..<max(width, 1) {
            rc = rb
            rb = undiffRows[index][previousStart + x]
            let predictor: Int
            switch mode {
            case 1: predictor = ra
            case 2: predictor = rb
            case 3: predictor = rc
            case 4: predictor = ra + rb - rc
            case 5: predictor = ra + ((rb - rc) >> 1)
            case 6: predictor = rb + ((ra - rc) >> 1)
            default: predictor = (ra + rb) >> 1
            }
            ra = (diffRows[index][diffStart + x] + predictor) & 0xFFFF
            undiffRows[index][start + x] = ra
        }
    }

    /// decompress_data of jddiffct.c: decode, undifference and scale one iMCU row, into the planes (a single-scan
    /// file) or the whole-image samples.
    func decompressLossless(_ encoded: Span<UInt8>) throws(JPEGStop) -> InputResult {
        let lastIMCURow = totalIMCURows - 1
        // Loop to process as much as one whole iMCU row
        for yOffset in mcuVerticalOffset..<mcuRowsPerIMCURow {
            // Process restart marker if needed; may have to suspend
            if restartInterval != 0 && restartRowsToGo == 0 {
                try processRestart(encoded)
                for index in 0..<undifferenceMode.count {
                    undifferenceMode[index] = 0
                }
                restartRowsToGo = restartInterval / mcusPerRow
            }
            // Try to fetch an MCU row (or remaining portion of suspended MCU row).
            let column = mcuCounter
            let count = decodeLosslessMCUs(encoded, row: yOffset, from: column, count: mcusPerRow - column)
            if count != mcusPerRow - column {
                // Suspension forced; update state counters and exit
                mcuVerticalOffset = yOffset
                mcuCounter += count
                throw .suspend
            }
            // Account for restart interval (no-op if not using restarts)
            if restartInterval != 0 {
                restartRowsToGo -= 1
            }
            // Completed an MCU row, but perhaps not an iMCU row
            mcuCounter = 0
        }

        // Undifference and scale each scanline of the disassembled MCU row separately. We do not
        // process dummy samples at the end of a scanline or dummy rows at the end of the image.
        for index in scanComponents {
            let component = components[index]
            let rows = inputIMCURow == lastIMCURow ? component.lastRowHeight : component.vSampFactor
            var previous = component.vSampFactor - 1
            for row in 0..<rows {
                undifference(index, row: row, previous: previous)
                let destination = (inputIMCURow * component.vSampFactor + row) * planeWidths[index]
                let source = row * diffRowStride[index]
                for x in 0..<component.widthInBlocks {
                    // simple_upscale and noscale: the samples are the differences shifted by the point
                    // transform, with no scaling to 8 bits.
                    let sample = UInt8(truncatingIfNeeded: undiffRows[index][source + x] << al)
                    if bufferedImage {
                        wholeSamples[index][destination + x] = sample
                    } else {
                        planes[planeOffsets[index] + destination + x] = sample
                    }
                }
                previous = row
            }
        }

        // Completed the iMCU row, advance counters for next one.
        inputIMCURow += 1
        if inputIMCURow < totalIMCURows {
            startIMCURow()
            return .rowCompleted
        }
        // Completed the scan
        inScan = false
        return .scanCompleted
    }

    /// output_data of jddiffct.c: output one iMCU row from the whole-image samples of a multi-scan file.
    func outputLosslessData(_ encoded: Span<UInt8>) throws(JPEGStop) {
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
        for index in components.indices {
            let component = components[index]
            var rows = component.vSampFactor
            if outputIMCURow >= lastIMCURow {
                // NB: can't use last_row_height here; it is input-side-dependent!
                rows = component.heightInBlocks % component.vSampFactor
                if rows == 0 {
                    rows = component.vSampFactor
                }
            }
            for row in 0..<rows {
                let start = (outputIMCURow * component.vSampFactor + row) * planeWidths[index]
                for x in 0..<component.widthInBlocks {
                    planes[planeOffsets[index] + start + x] = wholeSamples[index][start + x]
                }
            }
        }
        outputIMCURow += 1
    }
}
