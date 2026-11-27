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
// The arithmetic decoder (jdarith.c).

extension JPEGDecompressor {
    // MARK: - Arithmetic decoder (jdarith.c)

    /// start_pass of jdarith.c: initialize for an arithmetic-compressed scan.
    func startPassArithmeticDecoder() throws(JPEGStop) {
        if progressiveMode {
            try setUpProgressiveScan()
        } else {
            // Ss != 0, Se != 63, Ah != 0 or Al != 0 is a warning (JWRN_NOT_SEQUENTIAL).
            scanDecoder = .sequential
        }
        // Allocate & initialize requested statistics areas
        if arithStats.isEmpty {
            arithStats = Self.initialArithStats()
        }
        for (scanIndex, index) in scanComponents.enumerated() {
            let component = components[index]
            if !progressiveMode || (ss == 0 && ah == 0) {
                let table = component.dcTableNumber
                if table < 0 || table >= 16 {
                    throw .error(.noArithTable)
                }
                for bin in (table * 64)..<(table * 64 + 64) {
                    arithStats[bin] = 0
                }
                // Initialize DC predictions to 0
                arithLastDCValue[scanIndex] = 0
                arithDCContext[scanIndex] = 0
            }
            if !progressiveMode || ss != 0 {
                let table = component.acTableNumber
                if table < 0 || table >= 16 {
                    throw .error(.noArithTable)
                }
                for bin in (1024 + table * 256)..<(1024 + table * 256 + 256) {
                    arithStats[bin] = 0
                }
            }
        }
        // Initialize arithmetic decoding variables
        arithC = 0
        arithA = 0
        arithCT = -16 // force reading 2 initial bytes to fill C
        insufficientData = false
        // Initialize restart counter
        restartsToGo = restartInterval
    }

    /// get_byte: read the next input byte; the arithmetic decoder does not support suspension.
    func arithmeticByte(_ encoded: Span<UInt8>) throws(JPEGStop) -> Int {
        do {
            return try inputByte(encoded, &position)
        } catch {
            throw .error(.cantSuspend)
        }
    }

    /// arith_decode: the core arithmetic decoding routine; `bin` indexes `arithStats`. Returns 0 or 1.
    func arithmeticDecode(_ encoded: Span<UInt8>, _ bin: Int) throws(JPEGStop) -> Int {
        // Renormalization & data input per section D.2.6
        while arithA < 0x8000 {
            arithCT -= 1
            if arithCT < 0 {
                // Need to fetch next data byte
                var data = 0
                if unreadMarker == 0 {
                    data = try arithmeticByte(encoded)
                    if data == 0xFF { // zero stuff or marker code
                        repeat {
                            data = try arithmeticByte(encoded)
                        } while data == 0xFF // swallow extra 0xFF bytes
                        if data == 0 {
                            data = 0xFF // discard stuffed zero byte
                        } else {
                            // Different from the Huffman decoder, hitting a marker while processing
                            // the compressed data segment is legal in arithmetic coding. The convention is to
                            // supply zero data then until decoding is complete.
                            unreadMarker = data
                            data = 0
                        }
                    }
                }
                arithC = (arithC &<< 8) | data // insert data into C register
                arithCT += 8
                if arithCT < 0 { // need more initial bytes
                    arithCT += 1
                    if arithCT == 0 {
                        // Got 2 initial bytes -> re-init A and exit loop
                        arithA = 0x8000
                    }
                }
            }
            arithA <<= 1
        }

        // Fetch values from our compact representation of Table D.2: Qe values and probability
        // estimation state machine
        var sv = Int(arithStats[bin])
        var qe = JPEGArithmeticTable.values[sv & 0x7F]
        let nextLPS = qe & 0xFF // Next_Index_LPS + Switch_MPS
        qe >>= 8
        let nextMPS = qe & 0xFF // Next_Index_MPS
        qe >>= 8

        // Decode & estimation procedures per sections D.2.4 & D.2.5
        var temp = arithA - qe
        arithA = temp
        temp <<= arithCT
        if arithC >= temp {
            arithC -= temp
            // Conditional LPS (less probable symbol) exchange
            if arithA < qe {
                arithA = qe
                arithStats[bin] = UInt8(truncatingIfNeeded: (sv & 0x80) ^ nextMPS) // Estimate_after_MPS
            } else {
                arithA = qe
                arithStats[bin] = UInt8(truncatingIfNeeded: (sv & 0x80) ^ nextLPS) // Estimate_after_LPS
                sv ^= 0x80 // Exchange LPS/MPS
            }
        } else if arithA < 0x8000 {
            // Conditional MPS (more probable symbol) exchange
            if arithA < qe {
                arithStats[bin] = UInt8(truncatingIfNeeded: (sv & 0x80) ^ nextLPS) // Estimate_after_LPS
                sv ^= 0x80 // Exchange LPS/MPS
            } else {
                arithStats[bin] = UInt8(truncatingIfNeeded: (sv & 0x80) ^ nextMPS) // Estimate_after_MPS
            }
        }
        return sv >> 7
    }

    /// process_restart of jdarith.c: advance past the RSTn marker and re-initialize the statistics.
    func processArithmeticRestart(_ encoded: Span<UInt8>) throws(JPEGStop) {
        do {
            try readRestartMarker(encoded)
        } catch .suspend {
            throw .error(.cantSuspend)
        } catch let stop {
            throw stop
        }
        // Re-initialize statistics areas
        for (scanIndex, index) in scanComponents.enumerated() {
            let component = components[index]
            if !progressiveMode || (ss == 0 && ah == 0) {
                let table = component.dcTableNumber
                for bin in (table * 64)..<(table * 64 + 64) {
                    arithStats[bin] = 0
                }
                // Reset DC predictions to 0
                arithLastDCValue[scanIndex] = 0
                arithDCContext[scanIndex] = 0
            }
            if !progressiveMode || ss != 0 {
                let table = component.acTableNumber
                for bin in (1024 + table * 256)..<(1024 + table * 256 + 256) {
                    arithStats[bin] = 0
                }
            }
        }
        // Reset arithmetic decoding variables
        arithC = 0
        arithA = 0
        arithCT = -16
        // Reset restart counter
        restartsToGo = restartInterval
    }

    /// The DC difference of Figure F.19 for the component at `scanIndex`; `false` when the magnitude overflows
    /// (JWRN_ARITH_BAD_CODE), which ends the decoding of the segment.
    func decodeArithmeticDC(_ encoded: Span<UInt8>, _ scanIndex: Int, _ table: Int) throws(JPEGStop) -> Bool {
        let base = table * 64
        // Table F.4: Point to statistics bin S0 for DC coefficient coding
        var bin = base + arithDCContext[scanIndex]
        if try arithmeticDecode(encoded, bin) == 0 {
            arithDCContext[scanIndex] = 0
            return true
        }
        // Figure F.21: Decoding nonzero value v. Figure F.22: Decoding the sign of v
        let sign = try arithmeticDecode(encoded, bin + 1)
        bin += 2
        bin += sign
        // Figure F.23: Decoding the magnitude category of v
        var m = try arithmeticDecode(encoded, bin)
        if m != 0 {
            bin = base + 20 // Table F.4: X1 = 20
            while try arithmeticDecode(encoded, bin) != 0 {
                m <<= 1
                if m == 0x8000 {
                    arithCT = -1 // magnitude overflow
                    return false
                }
                bin += 1
            }
        }
        // Section F.1.4.4.1.2: Establish dc_context conditioning category
        if m < ((1 << arithDCL[table]) >> 1) {
            arithDCContext[scanIndex] = 0 // zero diff category
        } else if m > ((1 << arithDCU[table]) >> 1) {
            arithDCContext[scanIndex] = 12 + (sign * 4) // large diff category
        } else {
            arithDCContext[scanIndex] = 4 + (sign * 4) // small diff category
        }
        var v = m
        // Figure F.24: Decoding the magnitude bit pattern of v
        bin += 14
        m >>= 1
        while m != 0 {
            if try arithmeticDecode(encoded, bin) != 0 {
                v |= m
            }
            m >>= 1
        }
        v += 1
        if sign != 0 {
            v = -v
        }
        arithLastDCValue[scanIndex] = (arithLastDCValue[scanIndex] + v) & 0xFFFF
        return true
    }

    /// Figure F.20 for the coefficients `first...last` of the block at `offset`, each stored shifted left by
    /// `shift`; `false` after an overflow (JWRN_ARITH_BAD_CODE).
    func decodeArithmeticAC(
        _ encoded: Span<UInt8>,
        _ blocks: inout [Int16],
        _ offset: Int,
        _ table: Int,
        first: Int,
        last: Int,
        shift: Int
    ) throws(JPEGStop) -> Bool {
        let base = 1024 + table * 256
        var k = first
        while k <= last {
            var bin = base + 3 * (k - 1)
            if try arithmeticDecode(encoded, bin) != 0 {
                break // EOB flag
            }
            while try arithmeticDecode(encoded, bin + 1) == 0 {
                bin += 3
                k += 1
                if k > last {
                    arithCT = -1 // spectral overflow
                    return false
                }
            }
            // Figure F.21: Decoding nonzero value v. Figure F.22: Decoding the sign of v
            let sign = try arithmeticDecode(encoded, Self.arithFixedBin)
            bin += 2
            // Figure F.23: Decoding the magnitude category of v
            var m = try arithmeticDecode(encoded, bin)
            if m != 0 {
                if try arithmeticDecode(encoded, bin) != 0 {
                    m <<= 1
                    bin = base + (k <= arithACK[table] ? 189 : 217)
                    while try arithmeticDecode(encoded, bin) != 0 {
                        m <<= 1
                        if m == 0x8000 {
                            arithCT = -1 // magnitude overflow
                            return false
                        }
                        bin += 1
                    }
                }
            }
            var v = m
            // Figure F.24: Decoding the magnitude bit pattern of v
            bin += 14
            m >>= 1
            while m != 0 {
                if try arithmeticDecode(encoded, bin) != 0 {
                    v |= m
                }
                m >>= 1
            }
            v += 1
            if sign != 0 {
                v = -v
            }
            // Scale and output coefficient in natural (dezigzagged) order
            blocks[offset + jpegNaturalOrder[k]] = Int16(truncatingIfNeeded: v << shift)
            k += 1
        }
        return true
    }

    /// The decode_mcu routines of jdarith.c: decode one MCU's worth of arithmetic-compressed coefficients into
    /// `blocks` (zeroed by the caller; refinement scans add to what is there). A source that runs out of bytes is an
    /// error: the decoder cannot suspend.
    func decodeArithmeticMCU(
        _ encoded: Span<UInt8>,
        _ blocks: inout [Int16],
        _ blockOffsets: InlineArray<10, Int>
    ) throws(JPEGStop) {
        // Process restart marker if needed
        if restartInterval != 0 {
            if restartsToGo == 0 {
                try processArithmeticRestart(encoded)
            }
            restartsToGo -= 1
        }
        switch scanDecoder {
        case .sequential:
            if arithCT == -1 {
                return // if error do nothing
            }
            for blkn in 0..<blocksInMCU {
                let scanIndex = mcuMembership[blkn]
                let component = components[scanComponents[scanIndex]]
                guard try decodeArithmeticDC(encoded, scanIndex, component.dcTableNumber) else {
                    return
                }
                blocks[blockOffsets[blkn]] = Int16(truncatingIfNeeded: arithLastDCValue[scanIndex])
                guard
                    try decodeArithmeticAC(
                        encoded,
                        &blocks,
                        blockOffsets[blkn],
                        component.acTableNumber,
                        first: 1,
                        last: 63,
                        shift: 0
                    )
                else {
                    return
                }
            }
        case .dcFirst:
            if arithCT == -1 {
                return
            }
            for blkn in 0..<blocksInMCU {
                let scanIndex = mcuMembership[blkn]
                let component = components[scanComponents[scanIndex]]
                guard try decodeArithmeticDC(encoded, scanIndex, component.dcTableNumber) else {
                    return
                }
                // Scale and output the DC coefficient
                blocks[blockOffsets[blkn]] = Int16(truncatingIfNeeded: arithLastDCValue[scanIndex] << al)
            }
        case .acFirst:
            if arithCT == -1 {
                return
            }
            // There is always only one block per MCU
            let component = components[scanComponents[0]]
            _ = try decodeArithmeticAC(
                encoded,
                &blocks,
                blockOffsets[0],
                component.acTableNumber,
                first: ss,
                last: se,
                shift: al
            )
        case .dcRefine:
            // Use fixed probability estimation. Encoded data is simply the next bit of the
            // two's-complement DC value.
            let p1 = Int16(truncatingIfNeeded: 1 << al)
            for blkn in 0..<blocksInMCU {
                if try arithmeticDecode(encoded, Self.arithFixedBin) != 0 {
                    blocks[blockOffsets[blkn]] |= p1
                }
            }
        case .acRefine:
            if arithCT == -1 {
                return
            }
            try decodeArithmeticACRefine(encoded, &blocks, blockOffsets[0])
        }
    }

    /// decode_mcu_AC_refine.
    func decodeArithmeticACRefine(_ encoded: Span<UInt8>, _ blocks: inout [Int16], _ offset: Int) throws(JPEGStop) {
        let component = components[scanComponents[0]]
        let base = 1024 + component.acTableNumber * 256
        let p1 = Int16(truncatingIfNeeded: 1 << al) // 1 in the bit position being coded
        let m1 = Int16(truncatingIfNeeded: -1 << al) // -1 in the bit position being coded

        // Establish EOBx (previous stage end-of-block) index
        var kex = se
        while kex > 0 {
            if blocks[offset + jpegNaturalOrder[kex]] != 0 {
                break
            }
            kex -= 1
        }

        var k = ss
        while k <= se {
            var bin = base + 3 * (k - 1)
            if k > kex {
                if try arithmeticDecode(encoded, bin) != 0 {
                    break // EOB flag
                }
            }
            while true {
                let position = offset + jpegNaturalOrder[k]
                if blocks[position] != 0 { // previously nonzero coef
                    if try arithmeticDecode(encoded, bin + 2) != 0 {
                        if blocks[position] < 0 {
                            blocks[position] = blocks[position] &+ m1
                        } else {
                            blocks[position] = blocks[position] &+ p1
                        }
                    }
                    break
                }
                if try arithmeticDecode(encoded, bin + 1) != 0 { // newly nonzero coef
                    if try arithmeticDecode(encoded, Self.arithFixedBin) != 0 {
                        blocks[position] = m1
                    } else {
                        blocks[position] = p1
                    }
                    break
                }
                bin += 3
                k += 1
                if k > se {
                    arithCT = -1 // spectral overflow
                    return
                }
            }
            k += 1
        }
    }
}

/// jpeg_aritab: the arithmetic decoder's probability estimation state machine (Table D.2), as
/// `(Qe << 16) | (Next_Index_MPS << 8) | (Switch_MPS << 7) | Next_Index_LPS`.
enum JPEGArithmeticTable {
    static let values: [Int] = [
        0x5a1d0181,
        0x2586020e,
        0x11140310,
        0x80b0412,
        0x3d80514,
        0x1da0617,
        0xe50719,
        0x6f081c,
        0x36091e,
        0x1a0a21,
        0xd0b23,
        0x60c09,
        0x30d0a,
        0x10d0c,
        0x5a7f0f8f,
        0x3f251024,
        0x2cf21126,
        0x207c1227,
        0x17b91328,
        0x1182142a,
        0xcef152b,
        0x9a1162d,
        0x72f172e,
        0x55c1830,
        0x4061931,
        0x3031a33,
        0x2401b34,
        0x1b11c36,
        0x1441d38,
        0xf51e39,
        0xb71f3b,
        0x8a203c,
        0x68213e,
        0x4e223f,
        0x3b2320,
        0x2c0921,
        0x5ae125a5,
        0x484c2640,
        0x3a0d2741,
        0x2ef12843,
        0x261f2944,
        0x1f332a45,
        0x19a82b46,
        0x15182c48,
        0x11772d49,
        0xe742e4a,
        0xbfb2f4b,
        0x9f8304d,
        0x861314e,
        0x706324f,
        0x5cd3330,
        0x4de3432,
        0x40f3532,
        0x3633633,
        0x2d43734,
        0x25c3835,
        0x1f83936,
        0x1a43a37,
        0x1603b38,
        0x1253c39,
        0xf63d3a,
        0xcb3e3b,
        0xab3f3d,
        0x8f203d,
        0x5b1241c1,
        0x4d044250,
        0x412c4351,
        0x37d84452,
        0x2fe84553,
        0x293c4654,
        0x23794756,
        0x1edf4857,
        0x1aa94957,
        0x174e4a48,
        0x14244b48,
        0x119c4c4a,
        0xf6b4d4a,
        0xd514e4b,
        0xbb64f4d,
        0xa40304d,
        0x583251d0,
        0x4d1c5258,
        0x438e5359,
        0x3bdd545a,
        0x34ee555b,
        0x2eae565c,
        0x299a575d,
        0x25164756,
        0x557059d8,
        0x4ca95a5f,
        0x44d95b60,
        0x3e225c61,
        0x38245d63,
        0x32b45e63,
        0x2e17565d,
        0x56a860df,
        0x4f466165,
        0x47e56266,
        0x41cf6367,
        0x3c3d6468,
        0x375e5d63,
        0x52316669,
        0x4c0f676a,
        0x4639686b,
        0x415e6367,
        0x56276ae9,
        0x50e76b6c,
        0x4b85676d,
        0x55976d6e,
        0x504f6b6f,
        0x5a106fee,
        0x55226d70,
        0x59eb6ff0,
        0x5a1d7171,
    ]
}
