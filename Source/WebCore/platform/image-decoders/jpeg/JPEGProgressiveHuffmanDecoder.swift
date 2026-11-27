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
// The progressive Huffman decoder (jdphuff.c).

extension JPEGDecompressor {
    // MARK: - Progressive Huffman decoder (jdphuff.c)

    /// start_pass_phuff_decoder: initialize for a progressive Huffman-compressed scan.
    func startPassProgressiveDecoder() throws(JPEGStop) {
        try setUpProgressiveScan()
        let isDCBand = ss == 0
        for (scanIndex, index) in scanComponents.enumerated() {
            let component = components[index]
            if isDCBand {
                // DC refinement needs no table
                if ah == 0 {
                    dcDerived[component.dcTableNumber & 3] = try makeDerivedTable(isDC: true, component.dcTableNumber)
                }
            } else {
                acDerived[component.acTableNumber & 3] = try makeDerivedTable(isDC: false, component.acTableNumber)
            }
            // Initialize DC predictions to 0
            lastDCValue[scanIndex] = 0
        }
        bitsLeft = 0
        getBuffer = 0
        insufficientData = false
        eobRun = 0
        restartsToGo = restartInterval
    }

    /// The part of the progressive decoders' start_pass that the Huffman and arithmetic ones share: validate the
    /// scan parameters, update the progression status and select the MCU decoding routine.
    func setUpProgressiveScan() throws(JPEGStop) {
        let isDCBand = ss == 0
        // Validate scan parameters
        var bad = false
        if isDCBand {
            if se != 0 {
                bad = true
            }
        } else {
            if ss > se || se >= 64 {
                bad = true
            }
            // AC scans may have only one component
            if scanComponents.count != 1 {
                bad = true
            }
        }
        if ah != 0 {
            // Successive approximation refinement scan: must have Al = Ah-1.
            if al != ah - 1 {
                bad = true
            }
        }
        if al > 13 {
            bad = true
        }
        if bad {
            throw .error(.badProgression)
        }
        // Update progression status. Inter-scan inconsistencies are warnings (JWRN_BOGUS_PROGRESSION),
        // which change nothing here.
        let count = components.count
        for index in scanComponents {
            let current = index * 64
            let previous = (index + count) * 64
            for coefficient in min(ss, 1)...max(se, 9) {
                coefBits[previous + coefficient] = inputScanNumber > 1 ? coefBits[current + coefficient] : 0
            }
            for coefficient in ss...se {
                coefBits[current + coefficient] = al
            }
        }
        // Select MCU decoding routine
        if ah == 0 {
            scanDecoder = isDCBand ? .dcFirst : .acFirst
        } else {
            scanDecoder = isDCBand ? .dcRefine : .acRefine
        }
    }

    /// The four decode_mcu routines of jdphuff.c. Each suspends with the saved state as it was at the start of the
    /// MCU, except for the coefficients it wrote, which the next call writes again.
    func decodeProgressiveMCU(
        _ encoded: Span<UInt8>, _ blocks: inout [Int16], _ blockOffsets: InlineArray<10, Int>) throws(JPEGStop
    ) {
        // Process restart marker if needed; may have to suspend
        if restartInterval != 0 && restartsToGo == 0 {
            try processRestart(encoded)
        }
        switch scanDecoder {
        case .dcRefine:
            // Not worth the cycles to check insufficient_data here, since we will not change the data
            // anyway if we read zeroes.
            var state = makeBitState()
            defer {
                storeBitFlags(state)
            }
            let p1 = Int16(truncatingIfNeeded: 1 << al)
            for blkn in 0..<blocksInMCU {
                // Encoded data is simply the next bit of the two's-complement DC value
                try Self.checkBitBuffer(encoded, &state, 1)
                if Self.getBits(&state, 1) != 0 {
                    blocks[blockOffsets[blkn]] |= p1
                }
            }
            position = state.cursor
            getBuffer = state.buffer
            bitsLeft = state.bits
        case .sequential:
            break
        case .dcFirst, .acFirst, .acRefine:
            // If we've run out of data, just leave the MCU set to zeroes (the refinement scan leaves
            // it alone). This way, we return uniform gray for the remainder of the segment.
            if !insufficientData {
                switch scanDecoder {
                case .dcFirst:
                    try decodeDCFirst(encoded, &blocks, blockOffsets)
                case .acFirst:
                    try decodeACFirst(encoded, &blocks, blockOffsets[0])
                default:
                    try decodeACRefine(encoded, &blocks, blockOffsets[0])
                }
            }
        }
        // Account for restart interval (no-op if not using restarts)
        if restartInterval != 0 {
            restartsToGo -= 1
        }
    }

    /// decode_mcu_DC_first.
    func decodeDCFirst(
        _ encoded: Span<UInt8>, _ blocks: inout [Int16], _ blockOffsets: InlineArray<10, Int>) throws(JPEGStop
    ) {
        var state = makeBitState()
        defer {
            storeBitFlags(state)
        }
        var dc = InlineArray<4, Int32>(repeating: 0)
        for i in 0..<4 {
            dc[i] = lastDCValue[i]
        }
        let dcTables = dcDerived
        let membership = mcuMembership
        let tableNumbers = scanTables
        for blkn in 0..<blocksInMCU {
            let scanIndex = membership[blkn]
            let dcTable = dcTables[tableNumbers.dc[scanIndex]]
            // Section F.2.2.1: decode the DC coefficient difference
            var s = try Self.huffDecode(encoded, &state, dcTable)
            if s != 0 {
                try Self.checkBitBuffer(encoded, &state, s)
                let r = Self.getBits(&state, s)
                s = Self.huffExtend(r, s)
            }
            // Convert DC difference to actual value, update last_dc_val
            let sum = s + Int(dc[scanIndex])
            if sum > Int(Int32.max) || sum < Int(Int32.min) {
                throw .error(.badDCTCoef)
            }
            dc[scanIndex] = Int32(sum)
            // Scale and output the coefficient
            blocks[blockOffsets[blkn]] = Int16(truncatingIfNeeded: sum << al)
        }
        // Completed MCU, so update state
        position = state.cursor
        getBuffer = state.buffer
        bitsLeft = state.bits
        for i in 0..<4 {
            lastDCValue[i] = dc[i]
        }
    }

    /// decode_mcu_AC_first.
    func decodeACFirst(_ encoded: Span<UInt8>, _ blocks: inout [Int16], _ offset: Int) throws(JPEGStop) {
        var run = eobRun
        if run > 0 {
            // if it's a band of zeroes, process it now (we do nothing)
            run -= 1
        } else {
            var state = makeBitState()
            defer {
                storeBitFlags(state)
            }
            let table = acDerived[scanTables.ac[0]]
            var k = ss
            while k <= se {
                var s = try Self.huffDecode(encoded, &state, table)
                var r = s >> 4
                s &= 15
                if s != 0 {
                    k += r
                    try Self.checkBitBuffer(encoded, &state, s)
                    r = Self.getBits(&state, s)
                    s = Self.huffExtend(r, s)
                    // Scale and output coefficient in natural (dezigzagged) order
                    blocks[offset + jpegNaturalOrder[k]] = Int16(truncatingIfNeeded: s << al)
                } else if r == 15 {
                    // ZRL: skip 15 zeroes in band
                    k += 15
                } else {
                    // EOBr, run length is 2^r + appended bits
                    run = 1 << r
                    if r != 0 {
                        try Self.checkBitBuffer(encoded, &state, r)
                        r = Self.getBits(&state, r)
                        run += r
                    }
                    // this band is processed at this moment; force end-of-band
                    run -= 1
                    break
                }
                k += 1
            }
            position = state.cursor
            getBuffer = state.buffer
            bitsLeft = state.bits
        }
        // Completed MCU, so update state
        eobRun = run
    }

    /// The nonzero coefficients of the 64 at `offset`, as a mask with one bit per zigzag position: the natural-order
    /// coefficients are tested eight at a time and each byte of flags is looked up in `jpegZigzagMasks`.
    @inline(always)
    static func zigzagNonzeroMask(_ blocks: Span<Int16>, _ offset: Int) -> UInt64 {
        let row = blocks.extracting(offset..<(offset + 64))
        var mask: UInt64 = 0
        for j in 0..<8 {
            var flags = 0
            for i in 0..<8 {
                flags |= (row[j * 8 + i] != 0 ? 1 : 0) << i
            }
            mask |= jpegZigzagMasks[j * 256 + (flags & 255)]
        }
        return mask
    }

    /// decode_mcu_AC_refine. The block's 64 coefficients are worked on in place through a mutable span of the caller's
    /// array, so the loops copy nothing and read and write no array of the class.
    func decodeACRefine(_ encoded: Span<UInt8>, _ blocks: inout [Int16], _ offset: Int) throws(JPEGStop) {
        var state = makeBitState()
        defer {
            storeBitFlags(state)
        }
        var run = eobRun
        let table = acDerived[scanTables.ac[0]]
        let p1 = 1 << al  // 1 in the bit position being coded
        let m1 = -1 << al  // -1 in the bit position being coded
        // The coefficients are read and written in place: the block is `blocks[offset ..< offset + 64]`, and every
        // index into it is under 64 (masked), so the span's check is the only one.
        var block = blocks.mutableSpan
        // If we are forced to suspend, we must undo the assignments to any newly nonzero coefficients
        // in the block, because otherwise we'd get confused next time about which coefficients were already
        // nonzero. But we need not undo addition of bits to already-nonzero coefficients; instead, we can test the
        // current bit to see if we already did it.
        // At most one per pass of the band loop below, which advances k from Ss to at most Se <= 63; the position
        // in the block is under 64.
        var newNonzero = InlineArray<64, UInt8>(repeating: 0)
        var newNonzeroCount = 0

        // The nonzero coefficients of the block as bits of a mask in zigzag order, from ss to se, so that the walks
        // below visit them alone and count the zero positions between them. Only the zero positions that become
        // nonzero are written, and each is at a position the walk has passed, so the mask stays right.
        var remaining = Self.zigzagNonzeroMask(block.span, offset) & (~0 &>> UInt64(63 - se)) & (~0 &<< UInt64(ss))

        do {
            var k = ss
            if run == 0 {
                while k <= se {
                    var s = try Self.huffDecode(encoded, &state, table)
                    var r = s >> 4
                    s &= 15
                    if s != 0 {
                        // A new coefficient size other than 1 is a warning (JWRN_HUFF_BAD_CODE).
                        try Self.checkBitBuffer(encoded, &state, 1)
                        s = Self.getBits(&state, 1) != 0 ? p1 : m1
                    } else if r != 15 {
                        // EOBr, run length is 2^r + appended bits
                        run = 1 << r
                        if r != 0 {
                            try Self.checkBitBuffer(encoded, &state, r)
                            r = Self.getBits(&state, r)
                            run += r
                        }
                        // rest of block is handled by EOB logic
                        break
                    }
                    // Advance over already-nonzero coefs and r still-zero coefs, appending correction
                    // bits to the nonzeroes. `remaining` holds the nonzero positions from k on.
                    while true {
                        let next = min(remaining.trailingZeroBitCount, se + 1)
                        let zeros = next - k
                        if r < zeros {
                            // reached target zero coefficient
                            k += r
                            break
                        }
                        r -= zeros
                        k = next
                        if k > se {
                            break
                        }
                        remaining &= remaining &- 1
                        // jpegNaturalOrder holds 0..<64 (its extra entries are 63), so the mask changes nothing.
                        let index = jpegNaturalOrder[k] & 63
                        // Append a correction bit to the already-nonzero coefficient.
                        try Self.checkBitBuffer(encoded, &state, 1)
                        if Self.getBits(&state, 1) != 0 {
                            let value = Int(block[offset + index])
                            // do nothing if already set it
                            if value & p1 == 0 {
                                let updated = value >= 0 ? value + p1 : value + m1
                                block[offset + index] = Int16(truncatingIfNeeded: updated)
                            }
                        }
                        k += 1
                    }
                    if s != 0 {
                        // Output newly nonzero coefficient, remembering its position in case we have
                        // to suspend
                        let index = jpegNaturalOrder[k] & 63
                        block[offset + index] = Int16(truncatingIfNeeded: s)
                        newNonzero[newNonzeroCount] = UInt8(truncatingIfNeeded: index)
                        newNonzeroCount += 1
                    }
                    k += 1
                }
            }
            if run > 0 {
                // Scan any remaining coefficient positions after the end-of-band (the last newly
                // nonzero coefficient, if any). Append a correction bit to each already-nonzero coefficient.
                while remaining != 0 {
                    let index = jpegNaturalOrder[remaining.trailingZeroBitCount] & 63
                    remaining &= remaining &- 1
                    try Self.checkBitBuffer(encoded, &state, 1)
                    if Self.getBits(&state, 1) != 0 {
                        let value = Int(block[offset + index])
                        // do nothing if already set it
                        if value & p1 == 0 {
                            block[offset + index] = Int16(truncatingIfNeeded: value >= 0 ? value + p1 : value + m1)
                        }
                    }
                }
                // Count one block completed in EOB run
                run -= 1
            }
        } catch {
            // Re-zero any output coefficients that we made newly nonzero; the correction bits already added stay
            for i in (0..<newNonzeroCount).reversed() {
                block[offset + (Int(newNonzero[i]) & 63)] = 0
            }
            throw error
        }
        // Completed MCU, so update state
        position = state.cursor
        getBuffer = state.buffer
        bitsLeft = state.bits
        eobRun = run
    }
}

/// `jpegZigzagMasks[j * 256 + flags]`: the zigzag-position bits of the natural-order coefficients 8j ..< 8j + 8 whose
/// bit in `flags` is set.
let jpegZigzagMasks: InlineArray<2048, UInt64> = {
    var inverse = InlineArray<64, Int>(repeating: 0)
    for k in 0..<64 {
        inverse[jpegNaturalOrder[k] & 63] = k
    }
    var table = InlineArray<2048, UInt64>(repeating: 0)
    for j in 0..<8 {
        for flags in 0..<256 {
            var mask: UInt64 = 0
            for i in 0..<8 where (flags >> i) & 1 != 0 {
                mask |= 1 << UInt64(inverse[j * 8 + i])
            }
            table[j * 256 + flags] = mask
        }
    }
    return table
}()
