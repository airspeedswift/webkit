// Translated from libjpeg-turbo 3.1.4.1's jdcoefct.c.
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
        iMCURowMissing = true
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

    /// decompress_onepass: decompress and return some data in the single-pass case.
    ///
    /// Puts one iMCU row of
    /// samples into the planes.
    func decompressOnePass(_ encoded: Span<UInt8>) throws(JPEGStop) {
        var none: [UInt32] = []
        var pixels = none.mutableSpan
        try decompressOnePassRows(encoded, into: &pixels, converting: false)
    }

    /// decompress_onepass over the iMCU rows the pipeline needs.
    ///
    /// Without `converting` it puts one iMCU row of samples
    /// into the planes and returns. With it, each iMCU row is followed by the upsampling and colour conversion of the
    /// rows it made ready (into `pixels`, from `outputScanline` on), and the loop goes on to the next iMCU row until
    /// every row of the image is converted; a suspension or an error leaves `outputScanline` after the rows converted.
    func decompressOnePassRows(
        _ encoded: Span<UInt8>,
        into pixels: inout MutableSpan<UInt32>,
        converting convert: Bool
    ) throws(JPEGStop) {
        // The 8-bit API takes precision 8.
        if convert && dataPrecision != 8 {
            throw .error(.badPrecision)
        }
        let lastMCUColumn = mcusPerRow - 1
        let lastIMCURow = totalIMCURows - 1
        // The scan's values, built for the call; the planes' starts and widths in fixed-size values (one entry per
        // component, at most maxComponents).
        var starts = InlineArray<10, Int>(repeating: 0)
        var scanWidths = InlineArray<10, Int>(repeating: 0)
        for index in components.indices {
            starts[index] = planeOffsets[index]
            scanWidths[index] = planeWidths[index]
        }
        let scan = JPEGOnePassScan(
            geometry: scanGeometry(),
            membership: mcuMembership,
            tableNumbers: scanTables,
            dcTables: dcDerived,
            acTables: acDerived,
            multipliers: multipliers,
            planeOffsets: starts,
            planeWidths: scanWidths
        )
        let geometryCount = scan.geometry.count
        // The MCU's blocks: every MCU zeroes the ones it uses before it decodes, and one that suspends is decoded
        // again whole, so nothing in them outlives the call.
        var buffer = InlineArray<640, Int16>(repeating: 0)
        // The planes are taken out of the class for the iMCU row; nothing the IDCT or the entropy decoders call reads
        // `planes`.
        var outputPlanes = planes
        planes = []
        let usedCoefficients = blocksInMCU * 64
        let ringRows = ringIMCURows
        // The colour converter's inputs, read once for the call; its rows' buffer and the planes are moved out of the
        // class, and nothing the conversion calls reads them.
        let outputWidth = imageWidth
        let colorSpace = jpegColorSpace
        let imageRows = imageHeight
        let geometry = outputGeometry
        var rows: [UInt8] = []
        if convert {
            swap(&rows, &componentRows)
            if rows.count != geometry.count * outputWidth {
                rows = [UInt8](repeating: 0, count: geometry.count * outputWidth)
            }
        }
        // Only a sequential Huffman scan without restarts can take decode_mcu_fast's path.
        let fastCapable = !arithmeticCode && !progressiveMode && restartInterval == 0
        var entropy = loadFastEntropyState()
        // The marker flags the fills set, which the class gets back when the call leaves.
        var insufficient = insufficientData
        var unread = unreadMarker
        defer {
            if fastCapable {
                storeFastEntropyState(entropy)
                insufficientData = insufficient
                unreadMarker = unread
            }
            planes = outputPlanes
            if convert {
                swap(&rows, &componentRows)
            }
        }
        let geometryValues = scan.geometry.components
        let multiplierValues = scan.multipliers
        let offsetValues = scan.planeOffsets
        let widthValues = scan.planeWidths
        let geometryComponents = geometryValues.span
        let multiplierTables = multiplierValues.span
        let offsets = offsetValues.span
        let widths = widthValues.span
        // Read once per call; the loops below do not touch `self`. A suspension is the same one libjpeg-turbo
        // makes: the MCU's counters are set and `entropy` is as it was at the MCU's start.
        let membership = scan.membership
        let tableNumbers = scan.tableNumbers
        let dcTables = scan.dcTables
        let acTables = scan.acTables
        let blockOffsets = mcuBufferOffsets
        var coefficients = buffer.mutableSpan
        // Loop to process as much as one whole iMCU row (and, when converting, every row until the image is done).
        while true {
            // Where the iMCU row's samples go in the planes: its slot in the ring of iMCU rows the planes keep, or its
            // own place when they hold the whole image.
            let planeSlot = ringRows == 0 ? inputIMCURow : inputIMCURow % ringRows
            // The planes go to the IDCT as one span for the row.
            do {
                var planeSpan = outputPlanes.mutableSpan
                if fastCapable {
                    for yOffset in mcuVerticalOffset..<mcuRowsPerIMCURow {
                        for mcuColumn in mcuCounter...lastMCUColumn {
                            // Entropy decoder expects the MCU's blocks zeroed.
                            for i in 0..<min(usedCoefficients, coefficients.count) {
                                coefficients[i] = 0
                            }
                            // The sequential Huffman decoder without restarts keeps the entropy state in `entropy`
                            // across the MCUs of the call, the fast decoder and decode_mcu_slow alike: the class holds
                            // it again when the call leaves. The flags a fill sets are in `insufficient` and `unread`
                            // likewise.
                            if !insufficient {
                                var decoded = false
                                if unread == 0 && encoded.count - entropy.reader.cursor >= Self.fastBufferSize * blocksInMCU {
                                    decoded = Self.decodeMCUFast(
                                        encoded,
                                        &coefficients,
                                        blockOffsets,
                                        count: blocksInMCU,
                                        membership: membership,
                                        tableNumbers: tableNumbers,
                                        dcTables: dcTables,
                                        acTables: acTables,
                                        state: &entropy
                                    )
                                }
                                if !decoded {
                                    // An MCU that meets a marker, or that may need more input than the source holds, is
                                    // decoded slowly; a suspension leaves `entropy` as it was at the start of the MCU.
                                    var state = Self.BitState(
                                        cursor: entropy.reader.cursor,
                                        buffer: entropy.reader.buffer,
                                        bits: entropy.reader.bits,
                                        unreadMarker: unread,
                                        insufficientData: insufficient
                                    )
                                    var dc = entropy.dc
                                    do {
                                        defer {
                                            unread = state.unreadMarker
                                            insufficient = state.insufficientData
                                        }
                                        try Self.decodeMCUSlow(
                                            encoded,
                                            &coefficients,
                                            blockOffsets,
                                            count: blocksInMCU,
                                            membership: membership,
                                            tableNumbers: tableNumbers,
                                            dcTables: dcTables,
                                            acTables: acTables,
                                            state: &state,
                                            dc: &dc
                                        )
                                    } catch .suspend {
                                        // Suspension forced; update state counters and exit
                                        mcuVerticalOffset = yOffset
                                        mcuCounter = mcuColumn
                                        throw .suspend
                                    }
                                    entropy.reader = JPEGFastBitReader(
                                        cursor: state.cursor,
                                        buffer: state.buffer,
                                        bits: state.bits
                                    )
                                    entropy.dc = dc
                                }
                            }
                            Self.transformMCU(
                                coefficients.span,
                                multiplierTables,
                                into: &planeSpan,
                                geometryComponents,
                                count: geometryCount,
                                offsets,
                                widths,
                                mcuColumn: mcuColumn,
                                lastMCUColumn: lastMCUColumn,
                                yOffset: yOffset,
                                inputIMCURow: inputIMCURow,
                                planeSlot: planeSlot,
                                lastIMCURow: lastIMCURow
                            )
                        }
                        // Completed an MCU row, but perhaps not an iMCU row
                        mcuCounter = 0
                    }
                } else if !arithmeticCode && !progressiveMode {
                    // A sequential Huffman scan with restarts: the restart bookkeeping stays in the class.
                    for yOffset in mcuVerticalOffset..<mcuRowsPerIMCURow {
                        for mcuColumn in mcuCounter...lastMCUColumn {
                            // Entropy decoder expects the MCU's blocks zeroed.
                            for i in 0..<min(usedCoefficients, coefficients.count) {
                                coefficients[i] = 0
                            }
                            do {
                                try decodeRestartMCU(
                                    encoded,
                                    &coefficients,
                                    blockOffsets,
                                    membership: membership,
                                    tableNumbers: tableNumbers,
                                    dcTables: dcTables,
                                    acTables: acTables
                                )
                            } catch .suspend {
                                // Suspension forced; update state counters and exit
                                mcuVerticalOffset = yOffset
                                mcuCounter = mcuColumn
                                throw .suspend
                            }
                            Self.transformMCU(
                                coefficients.span,
                                multiplierTables,
                                into: &planeSpan,
                                geometryComponents,
                                count: geometryCount,
                                offsets,
                                widths,
                                mcuColumn: mcuColumn,
                                lastMCUColumn: lastMCUColumn,
                                yOffset: yOffset,
                                inputIMCURow: inputIMCURow,
                                planeSlot: planeSlot,
                                lastIMCURow: lastIMCURow
                            )
                        }
                        // Completed an MCU row, but perhaps not an iMCU row
                        mcuCounter = 0
                    }
                } else {
                    // The arithmetic decoder takes the blocks as an array.
                    var arithmeticBuffer = [Int16](repeating: 0, count: 10 * 64)
                    for yOffset in mcuVerticalOffset..<mcuRowsPerIMCURow {
                        for mcuColumn in mcuCounter...lastMCUColumn {
                            // Entropy decoder expects buffer to be zeroed.
                            var blocks = arithmeticBuffer.mutableSpan
                            for i in 0..<min(usedCoefficients, blocks.count) {
                                blocks[i] = 0
                            }
                            do {
                                try decodeMCU(encoded, &arithmeticBuffer, mcuBufferOffsets)
                            } catch .suspend {
                                // Suspension forced; update state counters and exit
                                mcuVerticalOffset = yOffset
                                mcuCounter = mcuColumn
                                throw .suspend
                            }
                            Self.transformMCU(
                                arithmeticBuffer.span,
                                multiplierTables,
                                into: &planeSpan,
                                geometryComponents,
                                count: geometryCount,
                                offsets,
                                widths,
                                mcuColumn: mcuColumn,
                                lastMCUColumn: lastMCUColumn,
                                yOffset: yOffset,
                                inputIMCURow: inputIMCURow,
                                planeSlot: planeSlot,
                                lastIMCURow: lastIMCURow
                            )
                        }
                        // Completed an MCU row, but perhaps not an iMCU row
                        mcuCounter = 0
                    }
                }
            }
            // Completed the iMCU row, advance counters for next one
            outputIMCURow += 1
            inputIMCURow += 1
            if inputIMCURow < totalIMCURows {
                startIMCURow()
            } else {
                // Completed the scan
                inScan = false
            }
            if !convert {
                return
            }
            decodedIMCURows += 1
            // The rows ready are upsampled and converted before the next iMCU row can overwrite the ring.
            let first = outputScanline
            let end = max(min(rowsReady, imageRows), first)
            do {
                let allPlanes = outputPlanes.span
                var allRows = rows.mutableSpan
                for y in first..<end {
                    Self.upsampleRow(y, geometry, allPlanes, &allRows, outputWidth)
                    Self.colorConvertRow(
                        colorSpace,
                        geometry,
                        allRows.span,
                        allPlanes,
                        y,
                        outputWidth,
                        into: &pixels,
                        at: y * outputWidth
                    )
                }
            }
            outputScanline = end
            if end >= imageRows || inputIMCURow >= totalIMCURows {
                return
            }
        }
    }

    /// The IDCT of one MCU's blocks into the planes: determine where data should go in output_buf and do the IDCT
    /// thing.
    ///
    /// We skip dummy blocks at the right and bottom edges (but blkn gets incremented past them!).
    @inline(always)
    static func transformMCU(
        _ mcuBlocks: Span<Int16>,
        _ multiplierTables: Span<Int16>,
        into planeSpan: inout MutableSpan<UInt8>,
        _ geometryComponents: Span<JPEGScanComponentGeometry>,
        count geometryCount: Int,
        _ offsets: Span<Int>,
        _ widths: Span<Int>,
        mcuColumn: Int,
        lastMCUColumn: Int,
        yOffset: Int,
        inputIMCURow: Int,
        planeSlot: Int,
        lastIMCURow: Int
    ) {
        var blkn = 0
        for scanIndex in 0..<geometryCount {
            let component = geometryComponents[scanIndex]
            let index = component.index
            let quantOffset = index &* 64
            let planeWidth = widths[index]
            let planeStart = offsets[index]
            let usefulWidth = mcuColumn < lastMCUColumn ? component.mcuWidth : component.lastColumnWidth
            let startColumn = mcuColumn &* component.mcuWidth &* 8
            var outputRow = (planeSlot &* component.vSampFactor &+ yOffset) &* 8
            for yIndex in 0..<component.mcuHeight {
                if inputIMCURow < lastIMCURow || yOffset &+ yIndex < component.lastRowHeight {
                    var destination = planeStart &+ outputRow &* planeWidth &+ startColumn
                    for xIndex in 0..<usefulWidth {
                        let offset = (blkn &+ xIndex) &* 64
                        Self.inverseDCT(
                            mcuBlocks,
                            multiplierTables,
                            into: &planeSpan,
                            at: destination,
                            width: planeWidth,
                            blockOffset: offset,
                            quantOffset: quantOffset
                        )
                        destination &+= 8
                    }
                }
                blkn &+= component.mcuWidth
                outputRow &+= 8
            }
        }
    }

    /// consume_data: consume input data and store it in the full-image coefficient buffer.
    ///
    /// We read as much as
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
        // The coefficients are taken out of the class for the iMCU row; nothing the entropy decoders call reads
        // `wholeImage`.
        var image = wholeImage
        wholeImage = []
        defer {
            wholeImage = image
        }
        if progressiveMode && !arithmeticCode {
            try consumeProgressiveRow(encoded, &image, geometry)
        } else {
            // Loop to process one whole iMCU row
            for yOffset in mcuVerticalOffset..<mcuRowsPerIMCURow {
                for mcuColumn in mcuCounter..<mcusPerRow {
                    let offsets = blockOffsets(geometry, mcuColumn: mcuColumn, yOffset: yOffset)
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

    /// The offsets in the whole-image coefficients of the blocks of the MCU at `mcuColumn` in MCU row `yOffset` of the
    /// iMCU row.
    func blockOffsets(_ geometry: JPEGScanGeometry, mcuColumn: Int, yOffset: Int) -> InlineArray<10, Int> {
        var offsets = InlineArray<10, Int>(repeating: 0)
        var blkn = 0
        if geometry.count == 1 {
            // A one-component scan (every progressive AC scan): a constant index, so nothing is copied
            // out of the array.
            let startColumn = mcuColumn * geometry.components[0].mcuWidth
            for yIndex in 0..<geometry.components[0].mcuHeight {
                let blockRow = inputIMCURow * geometry.components[0].vSampFactor + yIndex + yOffset
                for xIndex in 0..<geometry.components[0].mcuWidth {
                    let blockColumn = startColumn + xIndex
                    let blockIndex = blockRow * geometry.components[0].wholeImageBlockWidth + blockColumn
                    offsets[blkn] = geometry.components[0].wholeImageBase + blockIndex * 64
                    blkn += 1
                }
            }
        } else {
            for scanIndex in 0..<geometry.count {
                let component = geometry.components[scanIndex]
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
        return offsets
    }

    /// consume_data's loop for a progressive Huffman scan: the scan's values, the entropy state and the coefficients
    /// of the iMCU row stay in locals across its MCUs.
    ///
    /// The state goes back to the class when the loop leaves,
    /// completed or suspended; a restart marker, which needs the class, writes it back and reads it again.
    func consumeProgressiveRow(
        _ encoded: Span<UInt8>,
        _ image: inout [Int16],
        _ geometry: JPEGScanGeometry
    ) throws(JPEGStop) {
        let scan = makeProgressiveScan()
        var entropy = loadProgressiveEntropy()
        var lastGood = lastGoodIMCURow
        defer {
            storeProgressiveEntropy(entropy)
            lastGoodIMCURow = lastGood
        }
        var coefficients = image.mutableSpan
        let isACScan = scan.decoder == .acFirst || scan.decoder == .acRefine
        for yOffset in mcuVerticalOffset..<mcuRowsPerIMCURow {
            for mcuColumn in mcuCounter..<mcusPerRow {
                if !entropy.state.insufficientData {
                    lastGood = inputIMCURow
                }
                // Try to fetch the MCU.
                do throws(JPEGStop) {
                    // Process restart marker if needed; may have to suspend
                    if scan.restartInterval != 0 && entropy.restartsToGo == 0 {
                        storeProgressiveEntropy(entropy)
                        do throws(JPEGStop) {
                            try processRestart(encoded)
                        } catch {
                            entropy = loadProgressiveEntropy()
                            throw error
                        }
                        entropy = loadProgressiveEntropy()
                    }
                    if isACScan {
                        // The scan's one block: the offset is computed here, with no array of offsets.
                        let first = geometry.components[0]
                        let blockRow = inputIMCURow * first.vSampFactor + yOffset
                        let offset = first.wholeImageBase + (blockRow * first.wholeImageBlockWidth + mcuColumn * first.mcuWidth) * 64
                        try Self.decodeProgressiveACMCU(encoded, &coefficients, offset, scan, &entropy)
                    } else {
                        let offsets = blockOffsets(geometry, mcuColumn: mcuColumn, yOffset: yOffset)
                        try Self.decodeProgressiveMCU(encoded, &coefficients, offsets, scan, &entropy)
                    }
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
    }

    /// decompress_data: decompress and return some data in the multi-scan case.
    ///
    /// Always attempts to emit one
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
        // The planes are taken out of the class for all the components' blocks; nothing below reads `planes`.
        var allPlanes = planes
        planes = []
        let offsets = planeOffsets
        let allMultipliers = multipliers
        var plane = allPlanes.mutableSpan
        for index in components.indices {
            let component = components[index]
            let multipliers = allMultipliers.span
            let quantOffset = index * 64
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
                        coefficients,
                        multipliers,
                        into: &plane,
                        at: planeStart + outputRow * planeWidth + blockNumber * 8,
                        width: planeWidth,
                        blockOffset: offset,
                        quantOffset: quantOffset
                    )
                }
            }
        }
        planes = allPlanes
        outputIMCURow += 1
    }
}

/// What decompress_onepass reads of the class for a scan, built by each call.
struct JPEGOnePassScan {
    let geometry: JPEGScanGeometry
    let membership: InlineArray<10, Int>
    let tableNumbers: (dc: InlineArray<4, Int>, ac: InlineArray<4, Int>)
    let dcTables: [JPEGDerivedHuffmanTable]
    let acTables: [JPEGDerivedHuffmanTable]
    let multipliers: [Int16]
    let planeOffsets: InlineArray<10, Int>
    let planeWidths: InlineArray<10, Int>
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
