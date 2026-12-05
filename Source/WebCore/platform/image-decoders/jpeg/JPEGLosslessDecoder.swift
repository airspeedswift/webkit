// Translated from libjpeg-turbo 3.1.4.1's jdlossls.c, jddiffct.c and jdlhuff.c.
//
// Copyright (C) 1991-1998, Thomas G. Lane.
// Modified 2002-2009 by Guido Vollbeding.
// libjpeg-turbo Modifications:
// Copyright (C) 2009-2011, 2014-2016, 2018-2024, D. R. Commander.
// Copyright (C) 2009, 2015, Pierre Ossman for Cendio AB.
// Copyright (C) 2013, MIPS Technologies, Inc., California.
// Copyright (C) 2015, Google, Inc.
//
// libjpeg-turbo is covered by two compatible BSD-style open source licenses: the IJG (Independent JPEG Group)
// License, listed in libjpeg-turbo's README.ijg, which applies to the libjpeg API library, including any code
// inherited from libjpeg and any modifications to that code; and the Modified (3-clause) BSD License below.
// The IJG License follows the BSD License, verbatim from the LEGAL ISSUES section of libjpeg-turbo's README.ijg.
//
// Copyright (C) 2009-2026 D. R. Commander.  All Rights Reserved.
// Copyright (C) 2015 Viktor Szathmáry.  All Rights Reserved.
//
// Redistribution and use in source and binary forms, with or without
// modification, are permitted provided that the following conditions are met:
//
// - Redistributions of source code must retain the above copyright notice,
//   this list of conditions and the following disclaimer.
// - Redistributions in binary form must reproduce the above copyright notice,
//   this list of conditions and the following disclaimer in the documentation
//   and/or other materials provided with the distribution.
// - Neither the name of the libjpeg-turbo Project nor the names of its
//   contributors may be used to endorse or promote products derived from this
//   software without specific prior written permission.
//
// THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS "AS IS",
// AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE
// IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR PURPOSE
// ARE DISCLAIMED.  IN NO EVENT SHALL THE COPYRIGHT HOLDERS OR CONTRIBUTORS BE
// LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR
// CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF
// SUBSTITUTE GOODS OR SERVICES; LOSS OF USE, DATA, OR PROFITS; OR BUSINESS
// INTERRUPTION) HOWEVER CAUSED AND ON ANY THEORY OF LIABILITY, WHETHER IN
// CONTRACT, STRICT LIABILITY, OR TORT (INCLUDING NEGLIGENCE OR OTHERWISE)
// ARISING IN ANY WAY OUT OF THE USE OF THIS SOFTWARE, EVEN IF ADVISED OF THE
// POSSIBILITY OF SUCH DAMAGE.
//
// In plain English:
//
// 1. We don't promise that this software works.  (But if you find any bugs,
//    please let us know!)
// 2. You can use this software for whatever you want.  You don't have to pay us.
// 3. You may not pretend that you wrote this software.  If you use it in a
//    program, you must acknowledge somewhere in your documentation that
//    you've used the IJG code.
//
// In legalese:
//
// The authors make NO WARRANTY or representation, either express or implied,
// with respect to this software, its quality, accuracy, merchantability, or
// fitness for a particular purpose.  This software is provided "AS IS", and you,
// its user, assume the entire risk as to its quality and accuracy.
//
// This software is copyright (C) 1991-2020, Thomas G. Lane, Guido Vollbeding.
// All Rights Reserved except as specified below.
//
// Permission is hereby granted to use, copy, modify, and distribute this
// software (or portions thereof) for any purpose, without fee, subject to these
// conditions:
// (1) If any part of the source code for this software is distributed, then this
// README file must be included, with this copyright and no-warranty notice
// unaltered; and any additions, deletions, or changes to the original files
// must be clearly indicated in accompanying documentation.
// (2) If only executable code is distributed, then the accompanying
// documentation must state that "this software is based in part on the work of
// the Independent JPEG Group".
// (3) Permission for use of this software is granted only if the user accepts
// full responsibility for any undesirable consequences; the authors accept
// NO LIABILITY for damages of any kind.
//
// These conditions apply to any software derived from or based on the IJG code,
// not just to the unmodified library.  If you use our work, you ought to
// acknowledge us.
//
// Permission is NOT granted for the use of any IJG author's name or company name
// in advertising or publicity relating to this software or products derived from
// it.  This software may be referred to only as "the Independent JPEG Group's
// software".
//
// We specifically permit and encourage the use of this software as the basis of
// commercial products, provided that all warranty or liability claims are
// assumed by the product vendor.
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
        // The difference rows and the scan's per-component geometry are read once per call.
        var diff = diffRows
        diffRows = []
        defer {
            diffRows = diff
        }
        // If we've run out of data, zero out the buffers and return. By resetting the undifferencer,
        // the output samples will be CENTERJSAMPLE.
        if insufficientData {
            for index in scanComponents {
                let component = components[index]
                let stride = diffRowStride[index]
                let base = diffRowBase[index]
                var span = diff.mutableSpan
                for yIndex in 0..<component.mcuHeight {
                    let start = base + (row + yIndex) * stride + column * component.mcuWidth
                    for position in start..<(start + count * component.mcuWidth) {
                        span[position] = 0
                    }
                }
            }
            for index in 0..<undifferenceMode.count {
                undifferenceMode[index] = 0
            }
            return count
        }
        let scan = scanComponents
        var widths = InlineArray<4, Int>(repeating: 0)
        var heights = InlineArray<4, Int>(repeating: 0)
        var strides = InlineArray<4, Int>(repeating: 0)
        var bases = InlineArray<4, Int>(repeating: 0)
        var tables = InlineArray<4, Int>(repeating: 0)
        for scanIndex in scan.indices {
            let index = scan[scanIndex]
            let component = components[index]
            widths[scanIndex] = component.mcuWidth
            heights[scanIndex] = component.mcuHeight
            strides[scanIndex] = diffRowStride[index]
            bases[scanIndex] = diffRowBase[index]
            tables[scanIndex] = component.dcTableNumber & 3
        }
        let derived = dcDerived
        var state = makeBitState()
        var completed = count
        // One span over every component's rows for the whole call: a sample is one bounds-checked store.
        var rows = diff.mutableSpan
        mcus: for mcuNumber in 0..<count {
            let mcuColumn = column + mcuNumber
            do {
                for scanIndex in scan.indices {
                    let mcuWidth = widths[scanIndex]
                    let stride = strides[scanIndex]
                    let base = bases[scanIndex]
                    for yIndex in 0..<heights[scanIndex] {
                        var output = base + (row + yIndex) * stride + mcuColumn * mcuWidth
                        for _ in 0..<mcuWidth {
                            // Section H.2.2: decode the sample difference
                            var s = try Self.huffDecode(encoded, &state, derived[tables[scanIndex]])
                            if s != 0 {
                                if s == 16 { // special case: always output 32768
                                    s = 32768
                                } else { // normal case: fetch subsequent bits
                                    try Self.checkBitBuffer(encoded, &state, s)
                                    let r = Self.getBits(&state, s)
                                    s = Self.huffExtend(r, s)
                                }
                            }
                            // Output the sample difference
                            rows[output] = s
                            output += 1
                        }
                    }
                }
            } catch {
                completed = mcuNumber
                break mcus
            }
            // Completed MCU, so update state
            position = state.cursor
            getBuffer = state.buffer
            bitsLeft = state.bits
        }
        storeBitFlags(state)
        return completed
    }

    /// The undifferencers of jdlossls.c: the row `row` of the component's differences, undifferenced against the
    /// row `previous` of its samples, into the row `row`.
    func undifference(_ index: Int, row: Int, previous: Int) {
        let width = components[index].widthInBlocks
        let stride = diffRowStride[index]
        let base = diffRowBase[index]
        let diffStart = base + row * stride
        let previousStart = base + previous * stride
        let start = base + row * stride
        let mode = undifferenceMode[index]
        let precisionOffset = 1 << (dataPrecision - al - 1)
        let diff = diffRows
        let diffSpan = diff.span
        // The undifferenced rows are moved out of the property for the row, and written through a span.
        var undiff = undiffRows
        undiffRows = []
        defer {
            undiffRows = undiff
        }
        var out = undiff.mutableSpan
        if mode == 0 {
            // The first sample in the row is undifferenced using the special predictor constant
            // x=2^(P-Pt-1). The rest of the samples are undifferenced using the 1-D horizontal predictor (1).
            // A difference is at most 32768 in magnitude and a sample at most 0xFFFF, so the sums cannot overflow.
            var ra = (diffSpan[diffStart] &+ precisionOffset) & 0xFFFF
            out[start] = ra
            for x in 1..<max(width, 1) {
                ra = (diffSpan[diffStart &+ x] &+ ra) & 0xFFFF
                out[start &+ x] = ra
            }
            // Now that we have undifferenced the first row, we want to use the undifferencer that
            // corresponds to the predictor specified in the scan header.
            undifferenceMode[index] = ss
            return
        }
        // The first sample in the row is undifferenced using the vertical predictor (2). The rest of
        // the samples are undifferenced using the predictor specified in the scan header. prev_row and the output
        // may be the same storage, so Rb and Rc are buffered before the sample is written.
        var rb = out[previousStart]
        var ra = (diffSpan[diffStart] + rb) & 0xFFFF
        out[start] = ra
        var rc = 0
        for x in 1..<max(width, 1) {
            rc = rb
            rb = out[previousStart + x]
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
            ra = (diffSpan[diffStart + x] + predictor) & 0xFFFF
            out[start + x] = ra
        }
    }

    /// decompress_data of jddiffct.c: decode, undifference and scale one iMCU row, into the planes (a single-scan
    /// file) or the whole-image samples.
    func decompressLossless(_ encoded: Span<UInt8>) throws(JPEGStop) -> InputResult {
        let lastIMCURow = totalIMCURows - 1
        // consume_data aligns the whole-image arrays of the scan's components for this iMCU row (a writable access,
        // which defines the rows) before any of the row is decoded.
        if bufferedImage {
            for index in scanComponents {
                wholeDefinedIMCURows[index] = max(wholeDefinedIMCURows[index], inputIMCURow + 1)
            }
        }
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
            if !insufficientData {
                iMCURowMissing = false
            }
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
        // process dummy samples at the end of a scanline or dummy rows at the end of the image. The sample
        // store is moved out of its property for the iMCU row, and written through a span.
        var storedPlanes: [UInt8] = []
        var storedWhole: [[UInt8]] = []
        if bufferedImage {
            storedWhole = wholeSamples
            wholeSamples = []
        } else {
            storedPlanes = planes
            planes = []
        }
        for index in scanComponents {
            let component = components[index]
            let rows = inputIMCURow == lastIMCURow ? component.lastRowHeight : component.vSampFactor
            var previous = component.vSampFactor - 1
            let shift = al
            let planeWidth = planeWidths[index]
            let planeOffset = planeOffsets[index]
            let stride = diffRowStride[index]
            let diffBase = diffRowBase[index]
            let widthInBlocks = component.widthInBlocks
            // Every sample of a row whose data is all missing is the first-row value, 2^(P-Pt-1), shifted.
            let missingSample = UInt8(truncatingIfNeeded: (1 << (dataPrecision - al - 1)) << al)
            for row in 0..<rows {
                if !iMCURowMissing {
                    undifference(index, row: row, previous: previous)
                }
                // The planes of a single-scan file hold the iMCU row alone (the sample buffer of jddiffct.c).
                let destination = (inputIMCURow * component.vSampFactor + row) * planeWidth
                let planeRow = row * planeWidth
                let source = diffBase + row * stride
                let undiff = undiffRows
                let undiffSpan = undiff.span
                // simple_upscale and noscale: the samples are the differences shifted by the point
                // transform, with no scaling to 8 bits.
                // The shift is al, which startPassLossless checked is below the data precision, and the indices
                // are small and non-negative, so the masking shift and the wrapping adds compute the same values.
                if bufferedImage {
                    var whole = storedWhole[index]
                    storedWhole[index] = []
                    do {
                        var span = whole.mutableSpan
                        if iMCURowMissing {
                            for x in 0..<widthInBlocks {
                                span[destination &+ x] = missingSample
                            }
                        } else {
                            for x in 0..<widthInBlocks {
                                span[destination &+ x] = UInt8(truncatingIfNeeded: undiffSpan[source &+ x] &<< shift)
                            }
                        }
                    }
                    storedWhole[index] = whole
                } else {
                    var span = storedPlanes.mutableSpan
                    let start = planeOffset &+ planeRow
                    if iMCURowMissing {
                        for x in 0..<widthInBlocks {
                            span[start &+ x] = missingSample
                        }
                    } else {
                        for x in 0..<widthInBlocks {
                            span[start &+ x] = UInt8(truncatingIfNeeded: undiffSpan[source &+ x] &<< shift)
                        }
                    }
                }
                previous = row
            }
        }
        if bufferedImage {
            wholeSamples = storedWhole
        } else {
            planes = storedPlanes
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
            // access_virt_sarray: a read of rows no scan has begun is an error, as the arrays are not pre-zeroed.
            if wholeDefinedIMCURows[index] <= outputIMCURow {
                throw .error(.badVirtualAccess)
            }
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
                    planes[planeOffsets[index] + row * planeWidths[index] + x] = wholeSamples[index][start + x]
                }
            }
        }
        outputIMCURow += 1
    }
}
