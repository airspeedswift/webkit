// Translated from libjpeg-turbo 3.1.4.1's jdphuff.c.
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

    /// The four decode_mcu routines of jdphuff.c, over the entropy state the caller keeps in locals for the MCUs of a
    /// call.
    ///
    /// Each suspends with the saved state as it was at the start of the MCU, except for the coefficients it
    /// wrote, which the next call writes again, and the flags a fill sets, which stay set.
    static func decodeProgressiveMCU(
        _ encoded: Span<UInt8>,
        _ blocks: inout MutableSpan<Int16>,
        _ blockOffsets: InlineArray<10, Int>,
        _ scan: borrowing JPEGProgressiveScan,
        _ entropy: inout JPEGProgressiveEntropy
    ) throws(JPEGStop) {
        switch scan.decoder {
        case .dcRefine:
            // Not worth the cycles to check insufficient_data here, since we will not change the data
            // anyway if we read zeroes.
            var state = entropy.state
            defer {
                entropy.adoptFlags(state)
            }
            let p1 = Int16(truncatingIfNeeded: 1 &<< scan.al)
            for blkn in 0..<scan.blocksInMCU {
                // Encoded data is simply the next bit of the two's-complement DC value
                try Self.checkBitBuffer(encoded, &state, 1)
                if Self.getBits(&state, 1) != 0 {
                    blocks[blockOffsets[blkn]] |= p1
                }
            }
            entropy.adoptPosition(state)
        case .sequential:
            break
        case .dcFirst:
            // If we've run out of data, just leave the MCU set to zeroes. This way, we return uniform gray for the
            // remainder of the segment.
            if !entropy.state.insufficientData {
                try Self.decodeDCFirst(encoded, &blocks, blockOffsets, scan, &entropy)
            }
        case .acFirst, .acRefine:
            // An AC scan's MCU is decoded by decodeProgressiveACMCU.
            break
        }
        // Account for restart interval (no-op if not using restarts)
        if scan.restartInterval != 0 {
            entropy.restartsToGo -= 1
        }
    }

    /// decodeProgressiveMCU for an AC scan, whose MCU is the one block at `offset`: no array of block offsets is
    /// built or passed per MCU.
    static func decodeProgressiveACMCU(
        _ encoded: Span<UInt8>,
        _ blocks: inout MutableSpan<Int16>,
        _ offset: Int,
        _ scan: borrowing JPEGProgressiveScan,
        _ entropy: inout JPEGProgressiveEntropy
    ) throws(JPEGStop) {
        // If we've run out of data, just leave the MCU set to zeroes (the refinement scan leaves it alone).
        if !entropy.state.insufficientData {
            if scan.decoder == .acFirst {
                try Self.decodeACFirst(encoded, &blocks, offset, scan, &entropy)
            } else {
                try Self.decodeACRefine(encoded, &blocks, offset, scan, &entropy)
            }
        }
        // Account for restart interval (no-op if not using restarts)
        if scan.restartInterval != 0 {
            entropy.restartsToGo -= 1
        }
    }

    /// decode_mcu_DC_first.
    static func decodeDCFirst(
        _ encoded: Span<UInt8>,
        _ blocks: inout MutableSpan<Int16>,
        _ blockOffsets: InlineArray<10, Int>,
        _ scan: borrowing JPEGProgressiveScan,
        _ entropy: inout JPEGProgressiveEntropy
    ) throws(JPEGStop) {
        var state = entropy.state
        defer {
            entropy.adoptFlags(state)
        }
        var dc = entropy.dc
        for blkn in 0..<scan.blocksInMCU {
            let scanIndex = scan.membership[blkn]
            // Section F.2.2.1: decode the DC coefficient difference
            var s = try Self.huffDecode(encoded, &state, scan.dcTables[scan.dcTableNumbers[scanIndex]])
            if s != 0 {
                try Self.checkBitBuffer(encoded, &state, s)
                let r = Self.getBits(&state, s)
                s = Self.huffExtendWindow(r, s)
            }
            // Convert DC difference to actual value, update last_dc_val
            let sum = s + Int(dc[scanIndex])
            if sum > Int(Int32.max) || sum < Int(Int32.min) {
                throw .error(.badDCTCoef)
            }
            dc[scanIndex] = Int32(sum)
            // Scale and output the coefficient
            blocks[blockOffsets[blkn]] = Int16(truncatingIfNeeded: sum &<< scan.al)
        }
        // Completed MCU, so update state
        entropy.adoptPosition(state)
        entropy.dc = dc
    }

    /// decode_mcu_AC_first.
    static func decodeACFirst(
        _ encoded: Span<UInt8>,
        _ blocks: inout MutableSpan<Int16>,
        _ offset: Int,
        _ scan: borrowing JPEGProgressiveScan,
        _ entropy: inout JPEGProgressiveEntropy
    ) throws(JPEGStop) {
        var run = entropy.eobRun
        if run > 0 {
            // if it's a band of zeroes, process it now (we do nothing)
            run -= 1
        } else {
            var state = entropy.state
            defer {
                entropy.adoptFlags(state)
            }
            let al = scan.al
            let se = scan.se
            var k = scan.ss
            while k <= se {
                var s = try Self.huffDecode(encoded, &state, scan.acTable)
                var r = s >> 4
                s &= 15
                if s != 0 {
                    k &+= r
                    try Self.checkBitBuffer(encoded, &state, s)
                    r = Self.getBits(&state, s)
                    s = Self.huffExtendWindow(r, s)
                    // Scale and output coefficient in natural (dezigzagged) order
                    blocks[offset &+ jpegNaturalOrder[k]] = Int16(truncatingIfNeeded: s &<< al)
                } else if r == 15 {
                    // ZRL: skip 15 zeroes in band
                    k &+= 15
                } else {
                    // EOBr, run length is 2^r + appended bits
                    run = 1 &<< r
                    if r != 0 {
                        try Self.checkBitBuffer(encoded, &state, r)
                        r = Self.getBits(&state, r)
                        run += r
                    }
                    // this band is processed at this moment; force end-of-band
                    run -= 1
                    break
                }
                k &+= 1
            }
            entropy.adoptPosition(state)
        }
        // Completed MCU, so update state
        entropy.eobRun = run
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

    /// decode_mcu_AC_refine.
    ///
    /// The block's 64 coefficients are worked on in place through a mutable span of the caller's
    /// array, so the loops copy nothing and read and write no array of the class.
    static func decodeACRefine(
        _ encoded: Span<UInt8>,
        _ block: inout MutableSpan<Int16>,
        _ offset: Int,
        _ scan: borrowing JPEGProgressiveScan,
        _ entropy: inout JPEGProgressiveEntropy
    ) throws(JPEGStop) {
        var state = entropy.state
        defer {
            entropy.adoptFlags(state)
        }
        var run = entropy.eobRun
        let ss = scan.ss
        let se = scan.se
        let p1 = 1 &<< scan.al // 1 in the bit position being coded
        let m1 = -1 &<< scan.al // -1 in the bit position being coded
        // The coefficients are read and written in place: the block is `block[offset ..< offset + 64]`, and every
        // index into it is under 64 (masked), so the span's check is the only one.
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
                    var s = try Self.huffDecode(encoded, &state, scan.acTable)
                    var r = s >> 4
                    s &= 15
                    if s != 0 {
                        // A new coefficient size other than 1 is a warning (JWRN_HUFF_BAD_CODE).
                        try Self.checkBitBuffer(encoded, &state, 1)
                        s = Self.getBits(&state, 1) != 0 ? p1 : m1
                    } else if r != 15 {
                        // EOBr, run length is 2^r + appended bits
                        run = 1 &<< r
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
                        let zeros = next &- k
                        if r < zeros {
                            // reached target zero coefficient
                            k &+= r
                            break
                        }
                        r &-= zeros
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
                            let value = Int(block[offset &+ index])
                            // do nothing if already set it
                            if value & p1 == 0 {
                                let updated = value >= 0 ? value &+ p1 : value &+ m1
                                block[offset &+ index] = Int16(truncatingIfNeeded: updated)
                            }
                        }
                        k &+= 1
                    }
                    if s != 0 {
                        // Output newly nonzero coefficient, remembering its position in case we have
                        // to suspend
                        let index = jpegNaturalOrder[k] & 63
                        block[offset &+ index] = Int16(truncatingIfNeeded: s)
                        newNonzero[newNonzeroCount] = UInt8(truncatingIfNeeded: index)
                        newNonzeroCount &+= 1
                    }
                    k &+= 1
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
                        let value = Int(block[offset &+ index])
                        // do nothing if already set it
                        if value & p1 == 0 {
                            block[offset &+ index] = Int16(truncatingIfNeeded: value >= 0 ? value &+ p1 : value &+ m1)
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
        entropy.adoptPosition(state)
        entropy.eobRun = run
    }
}

/// The values of a progressive Huffman scan that its MCU decoders read, taken out of the class once per call.
struct JPEGProgressiveScan {
    var decoder = JPEGDecompressor.ScanDecoder.sequential
    var restartInterval = 0
    var blocksInMCU = 0
    var ss = 0
    var se = 0
    var al = 0
    /// The scan component of each block of an MCU, and the DC table number of each scan component.
    var membership = InlineArray<10, Int>(repeating: 0)
    var dcTableNumbers = InlineArray<4, Int>(repeating: 0)
    var dcTables: [JPEGDerivedHuffmanTable] = []
    /// The scan's AC table (an AC scan has one component).
    var acTable = JPEGDerivedHuffmanTable()
}

/// The entropy state that carries from one MCU of a progressive Huffman scan to the next, as the class holds it between
/// calls: the bit buffer with the marker flags, the end-of-band run, the restart count and the DC predictions.
struct JPEGProgressiveEntropy {
    var state: JPEGDecompressor.BitState
    var eobRun: Int
    var restartsToGo: Int
    var dc: InlineArray<4, Int32>

    /// A completed MCU's bit buffer position.
    @inline(always)
    mutating func adoptPosition(_ other: JPEGDecompressor.BitState) {
        state.cursor = other.cursor
        state.buffer = other.buffer
        state.bits = other.bits
    }

    /// The flags a fill set: kept when the MCU suspends, too.
    @inline(always)
    mutating func adoptFlags(_ other: JPEGDecompressor.BitState) {
        state.unreadMarker = other.unreadMarker
        state.insufficientData = other.insufficientData
    }
}

extension JPEGDecompressor {
    func makeProgressiveScan() -> JPEGProgressiveScan {
        var scan = JPEGProgressiveScan()
        scan.decoder = scanDecoder
        scan.restartInterval = restartInterval
        scan.blocksInMCU = blocksInMCU
        scan.ss = ss
        scan.se = se
        scan.al = al
        scan.membership = mcuMembership
        scan.dcTableNumbers = scanTables.dc
        scan.dcTables = dcDerived
        scan.acTable = acDerived[scanTables.ac[0]]
        return scan
    }

    func loadProgressiveEntropy() -> JPEGProgressiveEntropy {
        JPEGProgressiveEntropy(state: makeBitState(), eobRun: eobRun, restartsToGo: restartsToGo, dc: lastDCValue)
    }

    func storeProgressiveEntropy(_ entropy: JPEGProgressiveEntropy) {
        position = entropy.state.cursor
        getBuffer = entropy.state.buffer
        bitsLeft = entropy.state.bits
        unreadMarker = entropy.state.unreadMarker
        insufficientData = entropy.state.insufficientData
        eobRun = entropy.eobRun
        restartsToGo = entropy.restartsToGo
        lastDCValue = entropy.dc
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
