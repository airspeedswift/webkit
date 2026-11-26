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
// The marker reader with suspension and the source manager (jdmarker.c, jdsource).

extension JPEGDecompressor {
    // MARK: - The source manager

    /// Starts a call over `data`, the bytes received so far, which the
    /// decompressor keeps (it only takes the bytes it has not seen).
    func setInput(_ data: Span<UInt8>) {
        input.takeImageDecoderEncodedData(data)
    }

    // INPUT_BYTE and INPUT_2BYTES over a cursor; INPUT_SYNC is the caller's assignment to `position`.
    func inputByte(_ cursor: inout Int) throws(JPEGStop) -> Int {
        guard cursor >= 0, cursor < input.count else {
            throw .suspend
        }
        let value = Int(input[cursor])
        cursor += 1
        return value
    }

    func input2Bytes(_ cursor: inout Int) throws(JPEGStop) -> Int {
        let high = try inputByte(&cursor)
        return high << 8 | (try inputByte(&cursor))
    }

    /// skip_input_data, as WebCore's skipBytes does it: what is not yet received is skipped as it arrives.
    func skipInputData(_ cursor: Int, _ count: Int) {
        position = cursor + max(count, 0)
    }

    // MARK: - Marker reader (jdmarker.c)

    /// next_marker: skips garbage up to the next marker.
    func nextMarker() throws(JPEGStop) {
        var cursor = position
        while true {
            var c = try inputByte(&cursor)
            // Skip any non-FF bytes. This may look a bit inefficient, but it will not occur in a valid
            // file. We sync after each discarded byte so that a suspending data source can discard the byte from
            // its buffer.
            while c != 0xFF {
                discardedBytes += 1
                position = cursor
                c = try inputByte(&cursor)
            }
            // This loop swallows any duplicate FF bytes. Extra FFs are legal as pad bytes, so don't
            // count them in discarded_bytes. We assume there will not be so many consecutive FF bytes as to
            // overflow a suspending data source's input buffer.
            repeat {
                c = try inputByte(&cursor)
            } while c == 0xFF
            if c != 0 {
                // Found a valid marker.
                unreadMarker = c
                discardedBytes = 0  // JWRN_EXTRANEOUS_DATA when it was not 0.
                position = cursor
                return
            }
            // Reach here if we found a stuffed-zero data sequence (FF/00). Discard it and loop back
            // to try again.
            discardedBytes += 2
            position = cursor
        }
    }

    /// first_marker: like next_marker, but used to obtain the initial SOI marker.
    func firstMarker() throws(JPEGStop) {
        var cursor = position
        let c = try inputByte(&cursor)
        let c2 = try inputByte(&cursor)
        if c != 0xFF || c2 != 0xD8 {
            throw .error(.noSOI)
        }
        unreadMarker = c2
        position = cursor
    }

    /// get_soi: process an SOI marker.
    func getSOI() throws(JPEGStop) {
        if sawSOI {
            throw .error(.soiDuplicate)
        }
        // Reset all parameters that are defined to be reset by SOI.
        for index in 0..<16 {
            arithDCL[index] = 0
            arithDCU[index] = 1
            arithACK[index] = 5
        }
        restartInterval = 0
        jpegColorSpace = .unknown
        sawJFIFMarker = false
        sawAdobeMarker = false
        adobeTransform = 0
        sawSOI = true
    }

    /// get_sof: process a SOFn marker.
    func getSOF(progressive: Bool, lossless: Bool, arithmetic: Bool) throws(JPEGStop) {
        if sawSOF {
            throw .error(.sofDuplicate)
        }
        progressiveMode = progressive
        self.lossless = lossless
        arithmeticCode = arithmetic

        var cursor = position
        var length = try input2Bytes(&cursor)
        dataPrecision = try inputByte(&cursor)
        imageHeight = try input2Bytes(&cursor)
        imageWidth = try input2Bytes(&cursor)
        let componentCount = try inputByte(&cursor)
        length -= 8

        if imageHeight <= 0 || imageWidth <= 0 || componentCount <= 0 {
            throw .error(.emptyImage)
        }
        if length != componentCount * 3 {
            throw .error(.badLength)
        }

        var newComponents: [JPEGComponent] = []
        for index in 0..<componentCount {
            var component = JPEGComponent()
            component.componentIndex = index
            component.componentID = try inputByte(&cursor)
            let c = try inputByte(&cursor)
            component.hSampFactor = (c >> 4) & 15
            component.vSampFactor = c & 15
            component.quantTableNumber = try inputByte(&cursor)
            newComponents.append(component)
        }
        components = newComponents
        sawSOF = true
        position = cursor
    }

    /// get_sos: process a SOS marker.
    func getSOS() throws(JPEGStop) {
        if !sawSOF {
            throw .error(.sosNoSOF)
        }
        var cursor = position
        let length = try input2Bytes(&cursor)
        let n = try inputByte(&cursor)  // Number of components
        if length != n * 2 + 6 || n < 1 || n > Self.maxCompsInScan {
            throw .error(.badLength)
        }

        var current: [Int] = []
        var tables: [(dc: Int, ac: Int)] = []
        for _ in 0..<n {
            let cc = try inputByte(&cursor)
            let c = try inputByte(&cursor)
            var found: Int?
            for index in 0..<min(components.count, Self.maxCompsInScan)
            where cc == components[index].componentID && index >= current.count {
                found = index
                break
            }
            guard let found else {
                throw .error(.badComponentID)
            }
            if current.contains(found) {
                throw .error(.badComponentID)
            }
            current.append(found)
            tables.append((dc: (c >> 4) & 15, ac: c & 15))
        }

        let ss = try inputByte(&cursor)
        // get_sos writes cinfo->Ss as soon as its byte is read, so a header that suspends after it leaves the new
        // scan's Ss in place while the previous scan's data is still being output: decompress_smooth_data reads it
        // to decide how far ahead the input must run.
        self.ss = ss
        let se = try inputByte(&cursor)
        let c = try inputByte(&cursor)

        // The fields are written as the bytes are read; a suspended parse is redone whole, so they are written
        // once it is complete.
        scanComponents = current
        for (index, component) in current.enumerated() {
            components[component].dcTableNumber = tables[index].dc
            components[component].acTableNumber = tables[index].ac
        }
        self.ss = ss
        self.se = se
        ah = (c >> 4) & 15
        al = c & 15

        // Prepare to scan data & restart markers
        nextRestartNumber = 0
        // Count another (non-pseudo) SOS marker
        inputScanNumber += 1
        position = cursor
    }

    /// get_dac: process a DAC marker (arithmetic conditioning).
    func getDAC() throws(JPEGStop) {
        var cursor = position
        var length = try input2Bytes(&cursor) - 2
        while length > 0 {
            let index = try inputByte(&cursor)
            let value = try inputByte(&cursor)
            length -= 2
            if index < 0 || index >= 32 {
                throw .error(.dacIndex)
            }
            if index >= 16 {  // define AC table
                arithACK[index - 16] = value
            } else {  // define DC table
                arithDCL[index] = value & 0x0F
                arithDCU[index] = value >> 4
                if arithDCL[index] > arithDCU[index] {
                    throw .error(.dacValue)
                }
            }
        }
        if length != 0 {
            throw .error(.badLength)
        }
        position = cursor
    }

    /// get_dht: process a DHT marker.
    func getDHT() throws(JPEGStop) {
        var cursor = position
        var length = try input2Bytes(&cursor) - 2
        while length > 16 {
            var index = try inputByte(&cursor)
            var table = JPEGHuffmanTable()
            var count = 0
            for i in 1...16 {
                table.bits[i] = UInt8(try inputByte(&cursor))
                count += Int(table.bits[i])
            }
            length -= 1 + 16

            // count must not exceed the size of huffval[] or the remaining marker length
            if count > 256 || count > length {
                throw .error(.badHuffTable)
            }
            for i in 0..<count {
                table.values[i] = UInt8(try inputByte(&cursor))
            }
            length -= count

            if index & 0x10 != 0 {  // AC table definition
                index -= 0x10
                if index < 0 || index >= 4 {
                    throw .error(.dhtIndex)
                }
                acHuffmanTables[index] = table
            } else {  // DC table definition
                if index < 0 || index >= 4 {
                    throw .error(.dhtIndex)
                }
                dcHuffmanTables[index] = table
            }
        }
        if length != 0 {
            throw .error(.badLength)
        }
        position = cursor
    }

    /// get_dqt: process a DQT marker.
    func getDQT() throws(JPEGStop) {
        var cursor = position
        var length = try input2Bytes(&cursor) - 2
        while length > 0 {
            var n = try inputByte(&cursor)
            let precision = n >> 4
            n &= 0x0F
            if n >= 4 {
                throw .error(.dqtIndex)
            }
            var table = quantTables[n] ?? [UInt16](repeating: 0, count: 64)
            for i in 0..<64 {
                let value = precision != 0 ? try input2Bytes(&cursor) : try inputByte(&cursor)
                table[jpegNaturalOrder[i]] = UInt16(truncatingIfNeeded: value)
            }
            quantTables[n] = table
            length -= 64 + 1
            if precision != 0 {
                length -= 64
            }
        }
        if length != 0 {
            throw .error(.badLength)
        }
        position = cursor
    }

    /// get_dri: process a DRI marker.
    func getDRI() throws(JPEGStop) {
        var cursor = position
        let length = try input2Bytes(&cursor)
        if length != 4 {
            throw .error(.badLength)
        }
        restartInterval = try input2Bytes(&cursor)
        position = cursor
    }

    /// get_interesting_appn: process an APP0 or APP14 marker without saving it.
    func getInterestingAPPn(_ marker: Int) throws(JPEGStop) {
        var cursor = position
        var length = try input2Bytes(&cursor) - 2
        // get the interesting part of the marker data
        let toRead = length >= 14 ? 14 : (length > 0 ? length : 0)
        var data: [UInt8] = []
        for _ in 0..<toRead {
            data.append(UInt8(try inputByte(&cursor)))
        }
        length -= toRead
        if marker == 0xE0 {
            examineAPP0(data)
        } else {
            examineAPP14(data)
        }
        // skip any remaining data -- could be lots
        position = cursor
        if length > 0 {
            skipInputData(cursor, length)
        }
    }

    /// examine_app0: take appropriate action if it is a JFIF marker.
    func examineAPP0(_ data: [UInt8]) {
        if data.count >= 14 && data[0] == 0x4A && data[1] == 0x46 && data[2] == 0x49 && data[3] == 0x46
            && data[4] == 0
        {
            // A JFIF major version other than 1 is a warning (JWRN_JFIF_MAJOR).
            sawJFIFMarker = true
        }
    }

    /// examine_app14: take appropriate action if it is an Adobe marker.
    func examineAPP14(_ data: [UInt8]) {
        if data.count >= 12 && data[0] == 0x41 && data[1] == 0x64 && data[2] == 0x6F && data[3] == 0x62
            && data[4] == 0x65
        {
            sawAdobeMarker = true
            adobeTransform = Int(data[11])
        }
    }

    /// save_marker, with the length limit 0xFFFF (APP1 and APP2).
    func saveMarker(_ marker: Int) throws(JPEGStop) {
        var cursor = position
        let length = try input2Bytes(&cursor) - 2
        if length < 0 {
            // deal with bogus length word
            position = cursor
            return
        }
        // The copy resumes where it stopped when it suspends; the bytes are kept, so copying them again is the same.
        guard cursor + length <= input.count else {
            throw .suspend
        }
        savedMarkers.append(JPEGSavedMarker(marker: UInt8(marker), data: Array(input[cursor..<(cursor + length)])))
        position = cursor + length
    }

    /// skip_variable: skip over an unknown or uninteresting variable-length marker.
    func skipVariable() throws(JPEGStop) {
        var cursor = position
        let length = try input2Bytes(&cursor) - 2
        position = cursor
        if length > 0 {
            skipInputData(cursor, length)
        }
    }

    /// read_markers: read markers until SOS or EOI.
    enum MarkerResult {
        case reachedSOS
        case reachedEOI
    }

    func readMarkers() throws(JPEGStop) -> MarkerResult {
        while true {
            // Collect the marker proper, unless we already did.
            if unreadMarker == 0 {
                if !sawSOI {
                    try firstMarker()
                } else {
                    try nextMarker()
                }
            }
            switch unreadMarker {
            case 0xD8:  // SOI
                try getSOI()
            case 0xC0, 0xC1:  // SOF0 baseline, SOF1 extended sequential, Huffman
                try getSOF(progressive: false, lossless: false, arithmetic: false)
            case 0xC2:  // SOF2 progressive, Huffman
                try getSOF(progressive: true, lossless: false, arithmetic: false)
            case 0xC3:  // SOF3 lossless, Huffman
                try getSOF(progressive: false, lossless: true, arithmetic: false)
            case 0xC9:  // SOF9 extended sequential, arithmetic
                try getSOF(progressive: false, lossless: false, arithmetic: true)
            case 0xCA:  // SOF10 progressive, arithmetic
                try getSOF(progressive: true, lossless: false, arithmetic: true)
            case 0xCB:  // SOF11 lossless, arithmetic
                try getSOF(progressive: false, lossless: true, arithmetic: true)
            // Currently unsupported SOFn types
            case 0xC5, 0xC6, 0xC7, 0xC8, 0xCD, 0xCE, 0xCF:
                throw .error(.sofUnsupported)
            case 0xDA:  // SOS
                try getSOS()
                unreadMarker = 0
                return .reachedSOS
            case 0xD9:  // EOI
                unreadMarker = 0
                return .reachedEOI
            case 0xCC:  // DAC
                try getDAC()
            case 0xC4:  // DHT
                try getDHT()
            case 0xDB:  // DQT
                try getDQT()
            case 0xDD:  // DRI
                try getDRI()
            case 0xE0, 0xEE:
                try getInterestingAPPn(unreadMarker)
            case 0xE1:
                try saveMarker(unreadMarker)
            case 0xE2:
                if savesICCMarkers {
                    try saveMarker(unreadMarker)
                } else {
                    try skipVariable()
                }
            case 0xE3...0xED, 0xEF, 0xFE:  // Other APPn and COM
                try skipVariable()
            // these are all parameterless
            case 0xD0...0xD7, 0x01:  // RST0-7, TEM
                break
            case 0xDC:  // Ignore DNL ... perhaps the wrong thing
                try skipVariable()
            default:  // must be DHP, EXP, JPGn, or RESn
                throw .error(.unknownMarker)
            }
            // Successfully processed marker, so reset state variable
            unreadMarker = 0
        }
    }

    /// read_restart_marker.
    func readRestartMarker() throws(JPEGStop) {
        // Obtain a marker unless we already did.
        if unreadMarker == 0 {
            try nextMarker()
        }
        if unreadMarker == 0xD0 + nextRestartNumber {
            unreadMarker = 0
        } else {
            // Uh-oh, the restart markers have been messed up. Let the data source manager
            // determine how to resync.
            try resyncToRestart(nextRestartNumber)
        }
        // Update next-restart state
        nextRestartNumber = (nextRestartNumber + 1) & 7
    }

    /// jpeg_resync_to_restart, which WebCore installs as the source's resync_to_restart.
    func resyncToRestart(_ desired: Int) throws(JPEGStop) {
        var marker = unreadMarker
        // Always a warning (JWRN_MUST_RESYNC).
        while true {
            let action: Int
            if marker < 0xC0 {
                action = 2  // invalid marker
            } else if marker < 0xD0 || marker > 0xD7 {
                action = 3  // valid non-restart marker
            } else if marker == 0xD0 + ((desired + 1) & 7) || marker == 0xD0 + ((desired + 2) & 7) {
                action = 3  // one of the next two expected restarts
            } else if marker == 0xD0 + ((desired - 1) & 7) || marker == 0xD0 + ((desired - 2) & 7) {
                action = 2  // a prior restart, so advance
            } else {
                action = 1  // desired restart or too far away
            }
            switch action {
            case 1:
                // Discard marker and let entropy decoder resume processing.
                unreadMarker = 0
                return
            case 2:
                // Scan to the next marker, and repeat the decision loop.
                try nextMarker()
                marker = unreadMarker
            default:
                // Return without advancing past this marker. Entropy decoder will be forced to
                // process an empty segment.
                return
            }
        }
    }
}
