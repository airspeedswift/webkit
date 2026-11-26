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
// The sequential Huffman decoder (jdhuff.c).

extension JPEGDecompressor {
    // MARK: - Huffman decoder (jdhuff.c)

    /// start_pass_huff_decoder: initialize for a Huffman-compressed scan.
    func startPassHuffmanDecoder() throws(JPEGStop) {
        scanTables = scanTableNumbers()
        if progressiveMode {
            try startPassProgressiveDecoder()
            return
        }
        scanDecoder = .sequential
        // Ss != 0, Se != 63, Ah != 0 or Al != 0 is a warning (JWRN_NOT_SEQUENTIAL).
        for (scanIndex, index) in scanComponents.enumerated() {
            let component = components[index]
            dcDerived[component.dcTableNumber & 3] = try makeDerivedTable(isDC: true, component.dcTableNumber)
            acDerived[component.acTableNumber & 3] = try makeDerivedTable(isDC: false, component.acTableNumber)
            lastDCValue[scanIndex] = 0
        }
        // Initialize bitread state variables
        bitsLeft = 0
        getBuffer = 0
        insufficientData = false
        // Initialize restart counter
        restartsToGo = restartInterval
    }

    /// jpeg_make_d_derived_tbl: compute the derived values for a Huffman table.
    func makeDerivedTable(isDC: Bool, _ number: Int) throws(JPEGStop) -> JPEGDerivedHuffmanTable {
        guard number >= 0, number < 4, let table = isDC ? dcHuffmanTables[number] : acHuffmanTables[number] else {
            throw .error(.noHuffTable)
        }
        // The tables are read through spans and the derived entries written through one, and huffsize/huffcode
        // are fixed-size locals, so building a table allocates only the entries.
        let bits = table.bits.span.extracting(0..<17)
        let values = table.values.span.extracting(0..<256)
        var entries = [Int32](repeating: 0, count: JPEGDerivedHuffmanTable.valuesStart + 256)
        var derived = entries.mutableSpan
        for i in 0..<256 {
            derived[JPEGDerivedHuffmanTable.valuesStart + i] = Int32(values[i])
        }
        let maxCodeStart = JPEGDerivedHuffmanTable.maxCodeStart
        let valueOffsetStart = JPEGDerivedHuffmanTable.valueOffsetStart

        // Figure C.1: make table of Huffman code length for each symbol
        var huffSize = InlineArray<257, Int>(repeating: 0)
        var p = 0
        for l in 1...16 {
            let count = Int(bits[l])
            if p + count > 256 {
                throw .error(.badHuffTable)
            }
            for _ in 0..<count {
                huffSize[p] = l
                p += 1
            }
        }
        huffSize[p] = 0
        let symbolCount = p

        // Figure C.2: generate the codes themselves. We also validate that the counts represent a
        // legal Huffman code tree.
        var huffCode = InlineArray<257, Int>(repeating: 0)
        var code = 0
        var si = huffSize[0]
        p = 0
        while huffSize[p] != 0 {
            while huffSize[p] == si {
                huffCode[p] = code
                p += 1
                code += 1
            }
            // code is now 1 more than the last code used for codelength si; but it must still fit
            // in si bits, since no code is allowed to be all ones.
            if code >= 1 << si {
                throw .error(.badHuffTable)
            }
            code <<= 1
            si += 1
        }

        // Figure F.15: generate decoding tables for bit-sequential decoding
        p = 0
        for l in 1...16 {
            if bits[l] != 0 {
                derived[valueOffsetStart + l] = Int32(p - huffCode[p])
                p += Int(bits[l])
                derived[maxCodeStart + l] = Int32(huffCode[p - 1])
            } else {
                derived[maxCodeStart + l] = -1
            }
        }
        derived[valueOffsetStart + 17] = 0
        derived[maxCodeStart + 17] = 0xFFFFF  // ensures jpeg_huff_decode terminates

        // Compute lookahead tables to speed up decoding. First we set all the table entries to 0,
        // indicating "too long"; then we iterate through the Huffman codes that are short enough and fill in all
        // the entries that correspond to bit sequences starting with that code.
        let lookahead = JPEGDerivedHuffmanTable.lookahead
        for i in 0..<(1 << lookahead) {
            derived[i] = Int32((lookahead + 1) << lookahead)
        }
        p = 0
        for l in 1...lookahead {
            for _ in 0..<Int(bits[l]) {
                var lookBits = huffCode[p] << (lookahead - l)
                for _ in 0..<(1 << (lookahead - l)) {
                    derived[lookBits] = Int32(l << lookahead | Int(values[p]))
                    lookBits += 1
                }
                p += 1
            }
        }

        // Validate symbols as being reasonable. For AC tables, we make no check, but accept all
        // byte values 0..255. For DC tables, we require the symbols to be in range 0..15 (0..16 for lossless).
        if isDC {
            for i in 0..<symbolCount where Int(values[i]) > (lossless ? 16 : 15) {
                throw .error(.badHuffTable)
            }
        }
        return JPEGDerivedHuffmanTable(entries: entries)
    }

    /// jpeg_fill_bit_buffer: load up the bit buffer to a depth of at least `nbits`.
    func fillBitBuffer(
        _ encoded: Span<UInt8>, _ cursor: inout Int, _ buffer: inout UInt64, _ bits: inout Int, _ nbits: Int
    ) throws(JPEGStop) {
        if unreadMarker == 0 {
            // cannot advance past a marker
            while bits < Self.minGetBits {
                var c = try inputByte(encoded, &cursor)
                // If it's 0xFF, check and discard stuffed zero byte
                if c == 0xFF {
                    // Loop here to discard any padding FF's on terminating marker, so that we can
                    // save a valid unread_marker value.
                    repeat {
                        c = try inputByte(encoded, &cursor)
                    } while c == 0xFF
                    if c == 0 {
                        // Found FF/00, which represents an FF data byte
                        c = 0xFF
                    } else {
                        // Oops, it's actually a marker indicating end of compressed data. Save the
                        // marker code for later use.
                        unreadMarker = c
                        noMoreBytes(&buffer, &bits, nbits)
                        return
                    }
                }
                // OK, load c into get_buffer
                buffer = buffer &<< 8 | UInt64(c)
                bits += 8
            }
        } else {
            noMoreBytes(&buffer, &bits, nbits)
        }
    }

    /// jpeg_fill_bit_buffer's no_more_bytes: past a marker, zeros are inserted, with one warning
    /// (JWRN_HIT_MARKER) per segment.
    func noMoreBytes(_ buffer: inout UInt64, _ bits: inout Int, _ nbits: Int) {
        // We get here if we've read the marker that terminates the compressed data segment. There
        // should be enough bits in the buffer register to satisfy the request; if so, no problem.
        if nbits > bits {
            insufficientData = true
            buffer = buffer &<< UInt64(Self.minGetBits - bits)
            bits = Self.minGetBits
        }
    }

    /// The MCU decode's bit-reading state (BITREAD_STATE_VARS).
    struct BitState {
        var cursor: Int
        var buffer: UInt64
        var bits: Int
    }

    // CHECK_BIT_BUFFER, GET_BITS and HUFF_DECODE's common case are macros in the C, expanded in the callers' loops;
    // here they are inlined (with the buffer refill and jpeg_huff_decode out of line), so the progressive AC
    // loops and the slow sequential loop keep the bit state in registers.

    @inline(always)
    func checkBitBuffer(_ encoded: Span<UInt8>, _ state: inout BitState, _ nbits: Int) throws(JPEGStop) {
        if state.bits < nbits {
            try fillBitBuffer(encoded, &state.cursor, &state.buffer, &state.bits, nbits)
        }
    }

    @inline(always)
    func getBits(_ state: inout BitState, _ nbits: Int) -> Int {
        state.bits -= nbits
        return Int(truncatingIfNeeded: state.buffer >> UInt64(state.bits)) & ((1 << nbits) - 1)
    }

    /// HUFF_DECODE: the lookahead table when the buffer holds `lookahead` bits and the code is that short;
    /// otherwise the refill or jpeg_huff_decode, out of line.
    @inline(always)
    func huffDecode(
        _ encoded: Span<UInt8>, _ state: inout BitState, _ table: borrowing JPEGDerivedHuffmanTable) throws(JPEGStop
    ) -> Int {
        let lookahead = JPEGDerivedHuffmanTable.lookahead
        guard state.bits >= lookahead else {
            return try huffDecodeAfterFill(encoded, &state, table)
        }
        let look = Int(truncatingIfNeeded: state.buffer >> UInt64(state.bits - lookahead)) & ((1 << lookahead) - 1)
        let entry = table.lookup(look)
        let nb = entry >> lookahead
        if nb <= lookahead {
            state.bits -= nb
            return entry & ((1 << lookahead) - 1)
        }
        return try huffDecodeSlow(encoded, &state, table, nb)
    }

    /// HUFF_DECODE when the buffer holds fewer than `lookahead` bits: refill, then the lookahead table, or
    /// jpeg_huff_decode from one bit if the refill stopped short (at a marker or the end of the data).
    func huffDecodeAfterFill(
        _ encoded: Span<UInt8>, _ state: inout BitState, _ table: borrowing JPEGDerivedHuffmanTable) throws(JPEGStop
    ) -> Int {
        let lookahead = JPEGDerivedHuffmanTable.lookahead
        try fillBitBuffer(encoded, &state.cursor, &state.buffer, &state.bits, 0)
        if state.bits < lookahead {
            return try huffDecodeSlow(encoded, &state, table, 1)
        }
        let look = Int(truncatingIfNeeded: state.buffer >> UInt64(state.bits - lookahead)) & ((1 << lookahead) - 1)
        let entry = table.lookup(look)
        let nb = entry >> lookahead
        if nb <= lookahead {
            state.bits -= nb
            return entry & ((1 << lookahead) - 1)
        }
        return try huffDecodeSlow(encoded, &state, table, nb)
    }

    /// jpeg_huff_decode: out-of-line case for Huffman code fetching, from the first `nb` bits of the code.
    func huffDecodeSlow(_ encoded: Span<UInt8>, 
        _ state: inout BitState,
        _ table: borrowing JPEGDerivedHuffmanTable,
        _ nb: Int
    ) throws(JPEGStop) -> Int {
        var l = nb
        try checkBitBuffer(encoded, &state, l)
        var code = getBits(&state, l)
        // Collect the rest of the Huffman code one bit at a time. This is per Figure F.16.
        while code > table.maxCode(l) {
            code <<= 1
            try checkBitBuffer(encoded, &state, 1)
            code |= getBits(&state, 1)
            l += 1
        }
        // With garbage input we may reach the sentinel value l = 17.
        if l > 16 {
            // JWRN_HUFF_BAD_CODE; fake a zero as the safest result.
            return 0
        }
        return table.value(code, length: l)
    }

    /// HUFF_EXTEND.
    static func huffExtend(_ x: Int, _ s: Int) -> Int {
        x < 1 << (s - 1) ? x + ((-1 << s) + 1) : x
    }

    /// process_restart: check for a restart marker and resynchronize decoder.
    func processRestart(_ encoded: Span<UInt8>) throws(JPEGStop) {
        // Throw away any unused bits remaining in bit buffer; include any full bytes in next_marker's
        // count of discarded bytes
        discardedBytes += bitsLeft / 8
        bitsLeft = 0
        // Advance past the RSTn marker
        try readRestartMarker(encoded)
        // Re-initialize DC predictions to 0
        for index in 0..<scanComponents.count {
            lastDCValue[index] = 0
        }
        // Re-init EOB run count, too
        eobRun = 0
        // Reset restart counter
        restartsToGo = restartInterval
        // Reset out-of-data flag, unless read_restart_marker left us smack up against a marker. In
        // that case we will end up treating the next data segment as empty, and we can avoid producing bogus
        // output pixels by leaving the flag set.
        if unreadMarker == 0 {
            insufficientData = false
        }
    }

    /// The DC and AC table numbers (masked to 0...3) of each component of the scan, which start_pass reads; kept in
    /// `scanTables` for the scan, so the MCU decoders read no component.
    func scanTableNumbers() -> (dc: InlineArray<4, Int>, ac: InlineArray<4, Int>) {
        var dc = InlineArray<4, Int>(repeating: 0)
        var ac = InlineArray<4, Int>(repeating: 0)
        for (scanIndex, index) in scanComponents.enumerated() {
            dc[scanIndex] = components[index].dcTableNumber & 3
            ac[scanIndex] = components[index].acTableNumber & 3
        }
        return (dc, ac)
    }

    /// BUFSIZE of jdhuff.c.
    static let fastBufferSize = 64 * 8

    /// decode_mcu_fast: false when the MCU reached a marker, in which case nothing but coefficients changed.
    func decodeMCUFast(_ encoded: Span<UInt8>, _ blocks: inout [Int16], _ blockOffsets: InlineArray<10, Int>) -> Bool {
        let bytes = encoded
        var reader = JPEGFastBitReader(cursor: position, buffer: getBuffer, bits: bitsLeft)
        var dc = InlineArray<4, Int32>(repeating: 0)
        for i in 0..<4 {
            dc[i] = lastDCValue[i]
        }
        var coefficients = blocks.mutableSpan
        let dcTables = dcDerived
        let acTables = acDerived
        let membership = mcuMembership
        let tableNumbers = scanTables
        for blkn in 0..<blocksInMCU {
            let scanIndex = membership[blkn]
            let dcTable = dcTables[tableNumbers.dc[scanIndex]]
            let acTable = acTables[tableNumbers.ac[scanIndex]]
            let offset = blockOffsets[blkn]
            var s = reader.decode(dcTable, bytes)
            if s != 0 {
                reader.fill(bytes)
                s = Self.huffExtend(reader.getBits(s), s)
            }
            let value = Int32(truncatingIfNeeded: s) &+ dc[scanIndex]
            dc[scanIndex] = value
            coefficients[offset] = Int16(truncatingIfNeeded: value)

            var k = 1
            while k < 64 {
                s = reader.decode(acTable, bytes)
                let r = s >> 4
                s &= 15
                // k < 64 and r < 16 here, and offset is a block start in the MCU buffer, so none of the index
                // arithmetic can overflow.
                if s != 0 {
                    k &+= r
                    reader.fill(bytes)
                    s = Self.huffExtend(reader.getBits(s), s)
                    coefficients[offset &+ jpegNaturalOrder[k]] = Int16(truncatingIfNeeded: s)
                } else {
                    if r != 15 {
                        break
                    }
                    k &+= 15
                }
                k &+= 1
            }
        }
        if reader.sawMarker {
            return false
        }
        position = reader.cursor
        getBuffer = reader.buffer
        bitsLeft = reader.bits
        for i in 0..<4 {
            lastDCValue[i] = dc[i]
        }
        return true
    }

    /// decode_mcu: decode and return one MCU's worth of Huffman-compressed coefficients into `blocks`, the
    /// blocks of the MCU in order, each 64 coefficients at `blockOffsets[blkn]` (zeroed by the caller).
    func decodeMCU(
        _ encoded: Span<UInt8>, _ blocks: inout [Int16], _ blockOffsets: InlineArray<10, Int>) throws(JPEGStop
    ) {
        if arithmeticCode {
            try decodeArithmeticMCU(encoded, &blocks, blockOffsets)
            return
        }
        // Process restart marker if needed; may have to suspend
        if restartInterval != 0 && restartsToGo == 0 {
            try processRestart(encoded)
        }
        // If we've run out of data, just leave the MCU set to zeroes. This way, we return uniform
        // gray for the remainder of the segment.
        if progressiveMode {
            try decodeProgressiveMCU(encoded, &blocks, blockOffsets)
            return
        }
        if !insufficientData {
            // decode_mcu_fast is used when the MCU cannot need more input than the source holds
            // and no restart interval is set. It decodes the same bits to the same coefficients as
            // decode_mcu_slow, but loads the bit buffer differently, which decides where a suspension falls; an MCU
            // that meets a marker is redone slowly.
            let usesFast = restartInterval == 0 && unreadMarker == 0
                && encoded.count - position >= Self.fastBufferSize * blocksInMCU
            if usesFast, decodeMCUFast(encoded, &blocks, blockOffsets) {
                return
            }
            var state = BitState(cursor: position, buffer: getBuffer, bits: bitsLeft)
            var dc = InlineArray<4, Int32>(repeating: 0)
            for i in 0..<4 {
                dc[i] = lastDCValue[i]
            }
            let dcTables = dcDerived
            let acTables = acDerived
            let membership = mcuMembership
            let tableNumbers = scanTables
            var coefficients = blocks.mutableSpan
            for blkn in 0..<blocksInMCU {
                let scanIndex = membership[blkn]
                let dcTable = dcTables[tableNumbers.dc[scanIndex]]
                let acTable = acTables[tableNumbers.ac[scanIndex]]
                let offset = blockOffsets[blkn]
                // Section F.2.2.1: decode the DC coefficient difference
                var s = try huffDecode(encoded, &state, dcTable)
                if s != 0 {
                    try checkBitBuffer(encoded, &state, s)
                    let r = getBits(&state, s)
                    s = Self.huffExtend(r, s)
                }
                // Convert DC difference to actual value, update last_dc_val
                let value = Int32(truncatingIfNeeded: s) &+ dc[scanIndex]
                dc[scanIndex] = value
                // Output the DC coefficient
                coefficients[offset] = Int16(truncatingIfNeeded: value)

                // Section F.2.2.2: decode the AC coefficients. Since zeroes are skipped, output area
                // must be cleared beforehand.
                var k = 1
                while k < 64 {
                    s = try huffDecode(encoded, &state, acTable)
                    let r = s >> 4
                    s &= 15
                    if s != 0 {
                        k += r
                        try checkBitBuffer(encoded, &state, s)
                        let bits = getBits(&state, s)
                        s = Self.huffExtend(bits, s)
                        // Output coefficient in natural (dezigzagged) order. Note: the extra entries
                        // in jpeg_natural_order[] will save us if k >= DCTSIZE2, which could happen if the data is
                        // corrupted.
                        coefficients[offset + jpegNaturalOrder[k]] = Int16(truncatingIfNeeded: s)
                    } else {
                        if r != 15 {
                            break
                        }
                        k += 15
                    }
                    k += 1
                }
            }
            // Completed MCU, so update state
            position = state.cursor
            getBuffer = state.buffer
            bitsLeft = state.bits
            for i in 0..<4 {
                lastDCValue[i] = dc[i]
            }
        }
        // Account for restart interval (no-op if not using restarts)
        if restartInterval != 0 {
            restartsToGo -= 1
        }
    }
}

/// The bit buffer of decode_mcu_fast over the bytes received so far: FILL_BIT_BUFFER_FAST with GET_BYTE, and
/// HUFF_DECODE_FAST.
struct JPEGFastBitReader {
    var cursor: Int
    var buffer: UInt64
    var bits: Int
    var sawMarker = false

    /// Six bytes when 16 bits or fewer are left.
    @inline(always)
    mutating func fill(_ bytes: Span<UInt8>) {
        if bits <= 16 {
            let count = bytes.count
            // Six bytes read at most cursor + 12 (each step reads two and moves at most two), so with more than 12
            // bytes left no read needs the end-of-data test.
            if count - cursor > 12 {
                for _ in 0..<6 {
                    let c0 = Int(bytes[cursor])
                    let c1 = Int(bytes[cursor &+ 1])
                    // cursor + 12 < count throughout, so the cursor arithmetic cannot overflow.
                    cursor &+= 1
                    buffer = buffer &<< 8 | UInt64(c0)
                    // bits <= 16 + 48, so this cannot overflow.
                    bits &+= 8
                    if c0 == 0xFF {
                        cursor &+= 1
                        if c1 != 0 {
                            sawMarker = true
                            cursor &-= 2
                            buffer &= ~0xFF
                        }
                    }
                }
                return
            }
            for _ in 0..<6 {
                let c0 = cursor < count ? Int(bytes[cursor]) : 0
                let c1 = cursor + 1 < count ? Int(bytes[cursor + 1]) : 0
                cursor += 1
                buffer = buffer &<< 8 | UInt64(c0)
                bits += 8
                if c0 == 0xFF {
                    cursor += 1
                    if c1 != 0 {
                        sawMarker = true
                        cursor -= 2
                        buffer &= ~0xFF
                    }
                }
            }
        }
    }

    @inline(always)
    mutating func getBits(_ n: Int) -> Int {
        // n <= 16 and a fill left more than 16 bits, so bits stays in 0..<64: the masked shifts are the plain ones.
        bits &-= n
        return Int(truncatingIfNeeded: buffer &>> UInt64(truncatingIfNeeded: bits)) & ((1 &<< n) &- 1)
    }

    @inline(always)
    mutating func decode(_ table: borrowing JPEGDerivedHuffmanTable, _ bytes: Span<UInt8>) -> Int {
        let lookahead = JPEGDerivedHuffmanTable.lookahead
        fill(bytes)
        // After the fill bits is in 17...64 and nb <= 17, so every shift below is under 64 and the masked shifts
        // are the plain ones; no sum or difference can overflow.
        let entry = table.lookup(
            Int(truncatingIfNeeded: buffer &>> UInt64(truncatingIfNeeded: bits &- lookahead))
                & ((1 &<< lookahead) &- 1))
        var nb = entry >> lookahead
        bits &-= nb
        var s = entry & ((1 &<< lookahead) &- 1)
        if nb > lookahead {
            s = Int(truncatingIfNeeded: buffer &>> UInt64(truncatingIfNeeded: bits)) & ((1 &<< nb) &- 1)
            while s > table.maxCode(nb) {
                s <<= 1
                s |= getBits(1)
                nb += 1
            }
            s = nb > 16 ? 0 : table.value(s, length: nb)
        }
        return s
    }
}
