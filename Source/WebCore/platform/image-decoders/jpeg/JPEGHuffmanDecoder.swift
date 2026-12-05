// Translated from libjpeg-turbo 3.1.4.1's jdhuff.c.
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
        // A table that several components use is derived once (the same bytes give the same derived table, and an
        // invalid one fails at its first component either way).
        var derivedDC = 0
        var derivedAC = 0
        var dcTables = dcDerived
        var acTables = acDerived
        var lastDC = lastDCValue
        for (scanIndex, index) in scanComponents.enumerated() {
            let component = components[index]
            let dcNumber = component.dcTableNumber
            let acNumber = component.acTableNumber
            if dcNumber < 0 || dcNumber >= 4 || derivedDC & (1 << dcNumber) == 0 {
                dcTables[dcNumber & 3] = try makeDerivedTable(isDC: true, dcNumber)
                derivedDC |= (1 << (dcNumber & 3))
            }
            if acNumber < 0 || acNumber >= 4 || derivedAC & (1 << acNumber) == 0 {
                acTables[acNumber & 3] = try makeDerivedTable(isDC: false, acNumber)
                derivedAC |= (1 << (acNumber & 3))
            }
            lastDC[scanIndex] = 0
        }
        dcDerived = dcTables
        acDerived = acTables
        lastDCValue = lastDC
        // Initialize bitread state variables
        bitsLeft = 0
        getBuffer = 0
        insufficientData = false
        // Initialize restart counter
        restartsToGo = restartInterval
    }

    /// jpeg_make_d_derived_tbl: compute the derived values for a Huffman table.
    func makeDerivedTable(isDC: Bool, _ number: Int) throws(JPEGStop) -> JPEGDerivedHuffmanTable {
        guard number >= 0, number < 4 else {
            throw .error(.noHuffTable)
        }
        let slot = (isDC ? 0 : 4) + number
        if huffmanDefined & (1 << slot) != 0 {
            // The table is read where it is stored, never copied.
            let base = slot * Self.huffmanTableSize
            let bytes = huffmanTableBytes.span
            let bits = bytes.extracting(base..<(base + 17))
            let values = bytes.extracting((base + 17)..<(base + 17 + 256))
            let derived = try Self.derivedTable(bits: bits, values: values, isDC: isDC, lossless: lossless)
            return derived
        }
        if huffmanStandard & (1 << slot) != 0 {
            // std_huff_tables' table: the standard derived table, built once.
            let index = number * 2 + (isDC ? 0 : 1)
            if let standard = JPEGStandardHuffmanTables.derivedTables[index] {
                return standard
            }
            return try Self.deriveTable(JPEGStandardHuffmanTables.tables[index], isDC: isDC, lossless: lossless)
        }
        throw .error(.noHuffTable)
    }

    /// The derived table of the table: the standard one's, built once, when it has the bytes of a standard table.
    static func derivedTable(
        bits: Span<UInt8>,
        values: Span<UInt8>,
        isDC: Bool,
        lossless: Bool
    ) throws(JPEGStop)
        -> JPEGDerivedHuffmanTable
    {
        if let standard = JPEGStandardHuffmanTables.derivedTable(matchingBits: bits, values: values, isDC: isDC) {
            return standard
        }
        return try Self.deriveTable(bits: bits, values: values, isDC: isDC, lossless: lossless)
    }

    static func deriveTable(
        _ table: JPEGHuffmanTable,
        isDC: Bool,
        lossless: Bool
    ) throws(JPEGStop)
        -> JPEGDerivedHuffmanTable
    {
        try deriveTable(
            bits: table.bits.span.extracting(0..<17),
            values: table.values.span.extracting(0..<256),
            isDC: isDC,
            lossless: lossless
        )
    }

    /// jpeg_make_d_derived_tbl's computation, over the table alone: 17 code length counts and 256 symbols.
    static func deriveTable(
        bits: Span<UInt8>,
        values: Span<UInt8>,
        isDC: Bool,
        lossless: Bool
    ) throws(JPEGStop)
        -> JPEGDerivedHuffmanTable
    {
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
        derived[maxCodeStart + 17] = 0xFFFFF // ensures jpeg_huff_decode terminates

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
    ///
    /// A static function over the bit state, which holds the marker and out-of-data flags libjpeg keeps in the
    /// source and decoder structs.
    static func fillBitBuffer(_ encoded: Span<UInt8>, _ state: inout BitState, _ nbits: Int) throws(JPEGStop) {
        if state.unreadMarker == 0 {
            // cannot advance past a marker
            while state.bits < Self.minGetBits {
                var c = try Self.byte(encoded, &state.cursor)
                // If it's 0xFF, check and discard stuffed zero byte
                if c == 0xFF {
                    // Loop here to discard any padding FF's on terminating marker, so that we can
                    // save a valid unread_marker value.
                    repeat {
                        c = try Self.byte(encoded, &state.cursor)
                    } while c == 0xFF
                    guard c == 0 else {
                        // Oops, it's actually a marker indicating end of compressed data. Save the
                        // marker code for later use.
                        state.unreadMarker = c
                        state.flagsChanged = true
                        Self.noMoreBytes(&state, nbits)
                        return
                    }
                    // Found FF/00, which represents an FF data byte
                    c = 0xFF
                }
                // OK, load c into get_buffer
                state.buffer = state.buffer &<< 8 | UInt64(c)
                state.bits += 8
            }
        } else {
            Self.noMoreBytes(&state, nbits)
        }
    }

    /// INPUT_BYTE over `encoded` and a cursor, which reads no class state (`inputByte` is the same).
    @inline(always)
    static func byte(_ encoded: Span<UInt8>, _ cursor: inout Int) throws(JPEGStop) -> Int {
        guard cursor >= 0, cursor < encoded.count else {
            throw .suspend
        }
        let value = Int(encoded[cursor])
        cursor += 1
        return value
    }

    /// jpeg_fill_bit_buffer's no_more_bytes: past a marker, zeros are inserted, with one warning
    /// (JWRN_HIT_MARKER) per segment.
    static func noMoreBytes(_ state: inout BitState, _ nbits: Int) {
        // We get here if we've read the marker that terminates the compressed data segment. There
        // should be enough bits in the buffer register to satisfy the request; if so, no problem.
        if nbits > state.bits {
            state.insufficientData = true
            state.flagsChanged = true
            state.buffer = state.buffer &<< UInt64(Self.minGetBits - state.bits)
            state.bits = Self.minGetBits
        }
    }

    /// The MCU decode's bit-reading state (BITREAD_STATE_VARS), with the decompressor's marker and out-of-data
    /// flags that filling the buffer sets.
    ///
    /// The flags are copied back with `storeBitFlags` when the decoder leaves.
    struct BitState {
        var cursor: Int
        var buffer: UInt64
        var bits: Int
        var unreadMarker: Int
        var insufficientData: Bool
        /// Whether a fill has set either flag, so that leaving the decoder writes the class state only then.
        var flagsChanged = false
    }

    /// The bit-reading state as it stands in the class.
    @inline(always)
    func makeBitState() -> BitState {
        BitState(
            cursor: position,
            buffer: getBuffer,
            bits: bitsLeft,
            unreadMarker: unreadMarker,
            insufficientData: insufficientData
        )
    }

    /// The flags a decoder's fills set, written back when it leaves (completed or suspended: libjpeg sets them
    /// in place), only if a fill changed them.
    @inline(always)
    func storeBitFlags(_ state: BitState) {
        if state.flagsChanged {
            unreadMarker = state.unreadMarker
            insufficientData = state.insufficientData
        }
    }

    // CHECK_BIT_BUFFER, GET_BITS and HUFF_DECODE's common case (macros in jdhuff.h).

    @inline(always)
    static func checkBitBuffer(_ encoded: Span<UInt8>, _ state: inout BitState, _ nbits: Int) throws(JPEGStop) {
        if state.bits < nbits {
            try Self.fillBitBuffer(encoded, &state, nbits)
        }
    }

    @inline(always)
    static func getBits(_ state: inout BitState, _ nbits: Int) -> Int {
        // Every caller has checked the buffer for `nbits` (at most 16): 0 <= nbits <= bits <= 64, so the shift amount
        // is in 0...64, and at 64 only with nbits == 0, where the mask is 0 and the result is 0 as the smart shift's.
        state.bits &-= nbits
        return Int(truncatingIfNeeded: state.buffer &>> UInt64(truncatingIfNeeded: state.bits)) & ((1 &<< nbits) &- 1)
    }

    /// HUFF_DECODE: the lookahead table when the buffer holds `lookahead` bits and the code is that short;
    /// otherwise the refill or jpeg_huff_decode, out of line.
    @inline(always)
    static func huffDecode(
        _ encoded: Span<UInt8>,
        _ state: inout BitState,
        _ table: borrowing JPEGDerivedHuffmanTable
    ) throws(JPEGStop) -> Int {
        let lookahead = JPEGDerivedHuffmanTable.lookahead
        guard state.bits >= lookahead else {
            return try Self.huffDecodeAfterFill(encoded, &state, table)
        }
        // bits is lookahead...64 here (a refill leaves 57...64), so the shift amount is 0...56.
        let look =
            Int(truncatingIfNeeded: state.buffer &>> UInt64(truncatingIfNeeded: state.bits &- lookahead))
            & ((1 &<< lookahead) &- 1)
        let entry = table.lookup(look)
        let nb = entry >> lookahead
        if nb <= lookahead {
            state.bits &-= nb
            return entry & ((1 &<< lookahead) &- 1)
        }
        return try Self.huffDecodeSlow(encoded, &state, table, nb)
    }

    /// HUFF_DECODE when the buffer holds fewer than `lookahead` bits: refill, then the lookahead table, or
    /// jpeg_huff_decode from one bit if the refill stopped short (at a marker or the end of the data).
    @inline(always)
    static func huffDecodeAfterFill(
        _ encoded: Span<UInt8>,
        _ state: inout BitState,
        _ table: borrowing JPEGDerivedHuffmanTable
    ) throws(JPEGStop) -> Int {
        let lookahead = JPEGDerivedHuffmanTable.lookahead
        try Self.fillBitBuffer(encoded, &state, 0)
        if state.bits < lookahead {
            return try Self.huffDecodeSlow(encoded, &state, table, 1)
        }
        // bits is lookahead...64 here (a refill leaves 57...64), so the shift amount is 0...56.
        let look =
            Int(truncatingIfNeeded: state.buffer &>> UInt64(truncatingIfNeeded: state.bits &- lookahead))
            & ((1 &<< lookahead) &- 1)
        let entry = table.lookup(look)
        let nb = entry >> lookahead
        if nb <= lookahead {
            state.bits &-= nb
            return entry & ((1 &<< lookahead) &- 1)
        }
        return try Self.huffDecodeSlow(encoded, &state, table, nb)
    }

    /// jpeg_huff_decode: out-of-line case for Huffman code fetching, from the first `nb` bits of the code.
    static func huffDecodeSlow(
        _ encoded: Span<UInt8>,
        _ state: inout BitState,
        _ table: borrowing JPEGDerivedHuffmanTable,
        _ nb: Int
    ) throws(JPEGStop) -> Int {
        var l = nb
        try Self.checkBitBuffer(encoded, &state, l)
        var code = Self.getBits(&state, l)
        // Collect the rest of the Huffman code one bit at a time. This is per Figure F.16.
        while code > table.maxCode(l) {
            code <<= 1
            try Self.checkBitBuffer(encoded, &state, 1)
            code |= Self.getBits(&state, 1)
            l += 1
        }
        // With garbage input we may reach the sentinel value l = 17.
        if l > 16 {
            // JWRN_HUFF_BAD_CODE; fake a zero as the safest result.
            return 0
        }
        return table.value(code, length: l)
    }

    // The sequential slow path's bit reading. `BitWindow` (buffer, count, cursor) lives in locals of
    // `decodeMCUSlow`, as BITREAD_STATE_VARS do in decode_mcu_slow. The marker flags, which only a refill reads or writes, stay in memory in `BitFlags`. Every shift is under 64 and every
    // count is in 0...64: after a refill the window holds at least `nbits` bits (a marker or the end of the data
    // pads it with zeros), and at most 32.

    struct BitWindow {
        var buffer: UInt64
        var bits: Int
        var cursor: Int
    }

    struct BitFlags {
        var unreadMarker: Int
        var insufficientData: Bool
        var changed: Bool
    }

    /// jpeg_fill_bit_buffer over a window: the same bytes read and the same flags set as `fillBitBuffer`.
    static func fillWindow(
        _ encoded: Span<UInt8>,
        _ start: BitWindow,
        _ flags: inout BitFlags,
        _ nbits: Int
    ) throws(JPEGStop) -> BitWindow {
        var w = start
        if flags.unreadMarker == 0 {
            // cannot advance past a marker
            while w.bits < Self.minGetBits {
                var c = try Self.byte(encoded, &w.cursor)
                // If it's 0xFF, check and discard stuffed zero byte
                if c == 0xFF {
                    repeat {
                        c = try Self.byte(encoded, &w.cursor)
                    } while c == 0xFF
                    guard c == 0 else {
                        // A marker ends the compressed data; save it.
                        flags.unreadMarker = c
                        flags.changed = true
                        Self.noMoreBytes(&w, &flags, nbits)
                        return w
                    }
                    // Found FF/00, which represents an FF data byte
                    c = 0xFF
                }
                w.buffer = w.buffer &<< 8 | UInt64(c)
                w.bits &+= 8
            }
        } else {
            Self.noMoreBytes(&w, &flags, nbits)
        }
        return w
    }

    /// no_more_bytes over a window.
    static func noMoreBytes(_ w: inout BitWindow, _ flags: inout BitFlags, _ nbits: Int) {
        if nbits > w.bits {
            flags.insufficientData = true
            flags.changed = true
            w.buffer = w.buffer &<< UInt64(truncatingIfNeeded: Self.minGetBits &- w.bits)
            w.bits = Self.minGetBits
        }
    }

    @inline(always)
    static func checkWindow(
        _ encoded: Span<UInt8>,
        _ w: inout BitWindow,
        _ flags: inout BitFlags,
        _ nbits: Int
    ) throws(JPEGStop) {
        if w.bits < nbits {
            w = try Self.fillWindow(encoded, w, &flags, nbits)
        }
    }

    @inline(always)
    static func getWindowBits(_ w: inout BitWindow, _ nbits: Int) -> Int {
        w.bits &-= nbits
        return Int(truncatingIfNeeded: w.buffer &>> UInt64(truncatingIfNeeded: w.bits)) & ((1 &<< nbits) &- 1)
    }

    /// HUFF_DECODE over a window.
    @inline(always)
    static func huffDecodeWindow(
        _ encoded: Span<UInt8>,
        _ w: inout BitWindow,
        _ flags: inout BitFlags,
        _ table: borrowing JPEGDerivedHuffmanTable
    ) throws(JPEGStop) -> Int {
        let lookahead = JPEGDerivedHuffmanTable.lookahead
        var nbits = 0
        if w.bits < lookahead {
            w = try Self.fillWindow(encoded, w, &flags, 0)
            if w.bits < lookahead {
                // The refill stopped short: jpeg_huff_decode from one bit.
                nbits = 1
            }
        }
        if nbits == 0 {
            let look =
                Int(truncatingIfNeeded: w.buffer &>> UInt64(truncatingIfNeeded: w.bits &- lookahead))
                & ((1 &<< lookahead) &- 1)
            let entry = table.lookup(look)
            let nb = entry >> lookahead
            if nb <= lookahead {
                w.bits &-= nb
                return entry & ((1 &<< lookahead) &- 1)
            }
            nbits = nb
        }
        let (value, next) = try Self.huffDecodeSlowWindow(encoded, w, &flags, table, nbits)
        w = next
        return value
    }

    /// jpeg_huff_decode over a window, from the first `nb` bits of the code.
    static func huffDecodeSlowWindow(
        _ encoded: Span<UInt8>,
        _ start: BitWindow,
        _ flags: inout BitFlags,
        _ table: borrowing JPEGDerivedHuffmanTable,
        _ nb: Int
    ) throws(JPEGStop) -> (Int, BitWindow) {
        var w = start
        var l = nb
        try Self.checkWindow(encoded, &w, &flags, l)
        var code = Self.getWindowBits(&w, l)
        // Collect the rest of the Huffman code one bit at a time. This is per Figure F.16.
        while code > table.maxCode(l) {
            code <<= 1
            try Self.checkWindow(encoded, &w, &flags, 1)
            code |= Self.getWindowBits(&w, 1)
            l += 1
        }
        // With garbage input we may reach the sentinel value l = 17.
        if l > 16 {
            // JWRN_HUFF_BAD_CODE; fake a zero as the safest result.
            return (0, w)
        }
        return (table.value(code, length: l), w)
    }

    /// HUFF_EXTEND for s in 1...15: the shifts are under 64.
    @inline(always)
    static func huffExtendWindow(_ x: Int, _ s: Int) -> Int {
        x < 1 &<< (s &- 1) ? x &+ ((-1 &<< s) &+ 1) : x
    }

    /// HUFF_EXTEND.
    @inline(always)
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
        var state = loadFastEntropyState()
        var coefficients = blocks.mutableSpan
        guard
            Self.decodeMCUFast(
                encoded,
                &coefficients,
                blockOffsets,
                count: blocksInMCU,
                membership: mcuMembership,
                tableNumbers: scanTables,
                dcTables: dcDerived,
                acTables: acDerived,
                state: &state
            )
        else {
            return false
        }
        storeFastEntropyState(state)
        return true
    }

    /// The entropy state decode_mcu_fast reads and writes, as the class holds it.
    @inline(always)
    func loadFastEntropyState() -> JPEGFastEntropyState {
        var dc = InlineArray<4, Int32>(repeating: 0)
        for i in 0..<4 {
            dc[i] = lastDCValue[i]
        }
        return JPEGFastEntropyState(
            reader: JPEGFastBitReader(cursor: position, buffer: getBuffer, bits: bitsLeft),
            dc: dc
        )
    }

    /// Writes `state` back to the class: after an MCU decoded (or several, when the caller keeps the state in a
    /// local across them).
    @inline(always)
    func storeFastEntropyState(_ state: JPEGFastEntropyState) {
        position = state.reader.cursor
        getBuffer = state.reader.buffer
        bitsLeft = state.reader.bits
        for i in 0..<4 {
            lastDCValue[i] = state.dc[i]
        }
    }

    /// decode_mcu_fast over a state the caller holds in locals: false, with `state` unchanged, when the MCU reached a
    /// marker.
    static func decodeMCUFast(
        _ encoded: Span<UInt8>,
        _ coefficients: inout MutableSpan<Int16>,
        _ blockOffsets: InlineArray<10, Int>,
        count blockCount: Int,
        membership: InlineArray<10, Int>,
        tableNumbers: (dc: InlineArray<4, Int>, ac: InlineArray<4, Int>),
        dcTables: [JPEGDerivedHuffmanTable],
        acTables: [JPEGDerivedHuffmanTable],
        state: inout JPEGFastEntropyState
    ) -> Bool {
        let bytes = encoded
        var reader = state.reader
        var dc = state.dc
        for blkn in 0..<blockCount {
            let scanIndex = membership[blkn]
            let dcTable = dcTables[tableNumbers.dc[scanIndex]]
            let acTable = acTables[tableNumbers.ac[scanIndex]]
            let offset = blockOffsets[blkn]
            var s = reader.decode(dcTable, bytes)
            if s != 0 {
                reader.fill(bytes)
                s = Self.huffExtendWindow(reader.getBits(s), s)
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
                    s = Self.huffExtendWindow(reader.getBits(s), s)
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
        state = JPEGFastEntropyState(reader: reader, dc: dc)
        return true
    }

    /// decode_mcu_slow: the blocks of one MCU, from the bit state `state` and the DC predictions `dc`, which the caller
    /// keeps only if this returns.
    static func decodeMCUSlow(
        _ encoded: Span<UInt8>,
        _ coefficients: inout MutableSpan<Int16>,
        _ blockOffsets: InlineArray<10, Int>,
        count blockCount: Int,
        membership: InlineArray<10, Int>,
        tableNumbers: (dc: InlineArray<4, Int>, ac: InlineArray<4, Int>),
        dcTables: [JPEGDerivedHuffmanTable],
        acTables: [JPEGDerivedHuffmanTable],
        state: inout BitState,
        dc: inout InlineArray<4, Int32>
    ) throws(JPEGStop) {
        // The bit state is in locals for the MCU and goes back to `state` when the function leaves, suspended or not:
        // the caller reads the flags then, and the rest only when it completes.
        var w = BitWindow(buffer: state.buffer, bits: state.bits, cursor: state.cursor)
        var flags = BitFlags(
            unreadMarker: state.unreadMarker,
            insufficientData: state.insufficientData,
            changed: state.flagsChanged
        )
        defer {
            state.buffer = w.buffer
            state.bits = w.bits
            state.cursor = w.cursor
            state.unreadMarker = flags.unreadMarker
            state.insufficientData = flags.insufficientData
            state.flagsChanged = flags.changed
        }
        for blkn in 0..<blockCount {
            let scanIndex = membership[blkn]
            let dcTable = dcTables[tableNumbers.dc[scanIndex]]
            let acTable = acTables[tableNumbers.ac[scanIndex]]
            let offset = blockOffsets[blkn]
            // Section F.2.2.1: decode the DC coefficient difference
            var s = try Self.huffDecodeWindow(encoded, &w, &flags, dcTable)
            if s != 0 {
                try Self.checkWindow(encoded, &w, &flags, s)
                let r = Self.getWindowBits(&w, s)
                s = Self.huffExtendWindow(r, s)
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
                s = try Self.huffDecodeWindow(encoded, &w, &flags, acTable)
                let r = s >> 4
                s &= 15
                if s != 0 {
                    // k < 64 and r <= 15, so no sum overflows.
                    k &+= r
                    try Self.checkWindow(encoded, &w, &flags, s)
                    let bits = Self.getWindowBits(&w, s)
                    s = Self.huffExtendWindow(bits, s)
                    // Output coefficient in natural (dezigzagged) order. Note: the extra entries
                    // in jpeg_natural_order[] will save us if k >= DCTSIZE2, which could happen if the data is
                    // corrupted.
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
    }

    /// decode_mcu: decode and return one MCU's worth of Huffman-compressed coefficients into `blocks`, the
    /// blocks of the MCU in order, each 64 coefficients at `blockOffsets[blkn]` (zeroed by the caller).
    func decodeMCU(
        _ encoded: Span<UInt8>,
        _ blocks: inout [Int16],
        _ blockOffsets: InlineArray<10, Int>
    ) throws(JPEGStop) {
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
        if !insufficientData {
            // decode_mcu_fast is used when the MCU cannot need more input than the source holds
            // and no restart interval is set. It decodes the same bits to the same coefficients as
            // decode_mcu_slow, but loads the bit buffer differently, which decides where a suspension falls; an MCU
            // that meets a marker is redone slowly.
            let usesFast =
                restartInterval == 0 && unreadMarker == 0
                && encoded.count - position >= Self.fastBufferSize * blocksInMCU
            if usesFast, decodeMCUFast(encoded, &blocks, blockOffsets) {
                return
            }
            var state = makeBitState()
            defer {
                storeBitFlags(state)
            }
            var dc = InlineArray<4, Int32>(repeating: 0)
            for i in 0..<4 {
                dc[i] = lastDCValue[i]
            }
            // The loop reads its tables and counters through these parameters of a static function; nothing in it
            // reaches the class.
            var coefficients = blocks.mutableSpan
            try Self.decodeMCUSlow(
                encoded,
                &coefficients,
                blockOffsets,
                count: blocksInMCU,
                membership: mcuMembership,
                tableNumbers: scanTables,
                dcTables: dcDerived,
                acTables: acDerived,
                state: &state,
                dc: &dc
            )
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

    /// decodeMCU for a sequential Huffman scan with restarts, the one case that never takes the fast path
    /// (`restartInterval != 0`): the same steps in the same order, over the iMCU row's coefficient span and the
    /// scan's tables, which the caller reads once per row.
    func decodeRestartMCU(
        _ encoded: Span<UInt8>,
        _ coefficients: inout MutableSpan<Int16>,
        _ blockOffsets: InlineArray<10, Int>,
        membership: InlineArray<10, Int>,
        tableNumbers: (dc: InlineArray<4, Int>, ac: InlineArray<4, Int>),
        dcTables: [JPEGDerivedHuffmanTable],
        acTables: [JPEGDerivedHuffmanTable]
    ) throws(JPEGStop) {
        // Process restart marker if needed; may have to suspend
        if restartsToGo == 0 {
            try processRestart(encoded)
        }
        // If we've run out of data, just leave the MCU set to zeroes.
        if !insufficientData {
            var state = makeBitState()
            defer {
                storeBitFlags(state)
            }
            var dc = InlineArray<4, Int32>(repeating: 0)
            for i in 0..<4 {
                dc[i] = lastDCValue[i]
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
            // Completed MCU, so update state
            position = state.cursor
            getBuffer = state.buffer
            bitsLeft = state.bits
            for i in 0..<4 {
                lastDCValue[i] = dc[i]
            }
        }
        // Account for restart interval
        restartsToGo -= 1
    }
}

/// The state decode_mcu_fast carries from one MCU to the next: the bit buffer and the DC predictions.
struct JPEGFastEntropyState {
    var reader: JPEGFastBitReader
    var dc: InlineArray<4, Int32>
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
                & ((1 &<< lookahead) &- 1)
        )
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
