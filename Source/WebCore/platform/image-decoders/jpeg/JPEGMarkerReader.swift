// Translated from libjpeg-turbo 3.1.4.1's jdmarker.c.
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
// The marker reader with suspension and the source manager (jdmarker.c, jdsource).

extension JPEGDecompressor {
    // MARK: - The source manager

    // INPUT_BYTE and INPUT_2BYTES over a cursor into `encoded`, the bytes received so far; INPUT_SYNC is the
    // caller's assignment to `position`.
    func inputByte(_ encoded: Span<UInt8>, _ cursor: inout Int) throws(JPEGStop) -> Int {
        guard cursor >= 0, cursor < encoded.count else {
            throw .suspend
        }
        let value = Int(encoded[cursor])
        cursor += 1
        return value
    }

    func input2Bytes(_ encoded: Span<UInt8>, _ cursor: inout Int) throws(JPEGStop) -> Int {
        let high = try inputByte(encoded, &cursor)
        return high << 8 | (try inputByte(encoded, &cursor))
    }

    /// skip_input_data: what is not yet received is skipped as it arrives.
    func skipInputData(_ cursor: Int, _ count: Int) {
        position = cursor + max(count, 0)
    }

    // MARK: - Marker reader (jdmarker.c)

    /// next_marker: skips garbage up to the next marker.
    func nextMarker(_ encoded: Span<UInt8>) throws(JPEGStop) {
        var cursor = position
        while true {
            var c = try inputByte(encoded, &cursor)
            // Skip any non-FF bytes. This may look a bit inefficient, but it will not occur in a valid
            // file. We sync after each discarded byte so that a suspending data source can discard the byte from
            // its buffer.
            while c != 0xFF {
                discardedBytes += 1
                position = cursor
                c = try inputByte(encoded, &cursor)
            }
            // This loop swallows any duplicate FF bytes. Extra FFs are legal as pad bytes, so don't
            // count them in discarded_bytes. We assume there will not be so many consecutive FF bytes as to
            // overflow a suspending data source's input buffer.
            repeat {
                c = try inputByte(encoded, &cursor)
            } while c == 0xFF
            if c != 0 {
                // Found a valid marker.
                unreadMarker = c
                discardedBytes = 0 // JWRN_EXTRANEOUS_DATA when it was not 0.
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
    func firstMarker(_ encoded: Span<UInt8>) throws(JPEGStop) {
        var cursor = position
        let c = try inputByte(encoded, &cursor)
        let c2 = try inputByte(encoded, &cursor)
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
    func getSOF(_ encoded: Span<UInt8>, progressive: Bool, lossless: Bool, arithmetic: Bool) throws(JPEGStop) {
        if sawSOF {
            throw .error(.sofDuplicate)
        }
        progressiveMode = progressive
        self.lossless = lossless
        arithmeticCode = arithmetic

        var cursor = position
        var length = try input2Bytes(encoded, &cursor)
        dataPrecision = try inputByte(encoded, &cursor)
        imageHeight = try input2Bytes(encoded, &cursor)
        imageWidth = try input2Bytes(encoded, &cursor)
        let componentCount = try inputByte(encoded, &cursor)
        length -= 8

        if imageHeight <= 0 || imageWidth <= 0 || componentCount <= 0 {
            throw .error(.emptyImage)
        }
        if length != componentCount * 3 {
            throw .error(.badLength)
        }

        var newComponents: [JPEGComponent] = []
        newComponents.reserveCapacity(componentCount)
        for index in 0..<componentCount {
            var component = JPEGComponent()
            component.componentIndex = index
            component.componentID = try inputByte(encoded, &cursor)
            let c = try inputByte(encoded, &cursor)
            component.hSampFactor = (c >> 4) & 15
            component.vSampFactor = c & 15
            component.quantTableNumber = try inputByte(encoded, &cursor)
            newComponents.append(component)
        }
        components = newComponents
        sawSOF = true
        position = cursor
    }

    /// get_sos: process a SOS marker.
    func getSOS(_ encoded: Span<UInt8>) throws(JPEGStop) {
        if !sawSOF {
            throw .error(.sosNoSOF)
        }
        var cursor = position
        let length = try input2Bytes(encoded, &cursor)
        let n = try inputByte(encoded, &cursor) // Number of components
        if length != n * 2 + 6 || n < 1 || n > Self.maxCompsInScan {
            throw .error(.badLength)
        }

        var current: [Int] = []
        // Each component's table byte (the DC table number in the high nibble, the AC's in the low one).
        var tables = InlineArray<4, Int>(repeating: 0)
        current.reserveCapacity(n)
        for _ in 0..<n {
            let cc = try inputByte(encoded, &cursor)
            let c = try inputByte(encoded, &cursor)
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
            tables[current.count - 1] = c
        }

        let ss = try inputByte(encoded, &cursor)
        // get_sos writes cinfo->Ss and cinfo->Se as soon as each byte is read, so a header that suspends after them
        // leaves the new scan's values in place while the previous scan's data is still being output:
        // decompress_smooth_data reads Ss to decide how far ahead the input must run, and a lossless output pass
        // checks both when it starts.
        self.ss = ss
        let se = try inputByte(encoded, &cursor)
        self.se = se
        let c = try inputByte(encoded, &cursor)

        // The fields are written as the bytes are read; a suspended parse is redone whole, so they are written
        // once it is complete.
        scanComponents = current
        for (index, component) in current.enumerated() {
            components[component].dcTableNumber = (tables[index] >> 4) & 15
            components[component].acTableNumber = tables[index] & 15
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
    func getDAC(_ encoded: Span<UInt8>) throws(JPEGStop) {
        var cursor = position
        var length = try input2Bytes(encoded, &cursor) - 2
        while length > 0 {
            let index = try inputByte(encoded, &cursor)
            let value = try inputByte(encoded, &cursor)
            length -= 2
            if index < 0 || index >= 32 {
                throw .error(.dacIndex)
            }
            if index >= 16 { // define AC table
                arithACK[index - 16] = value
            } else { // define DC table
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
    func getDHT(_ encoded: Span<UInt8>) throws(JPEGStop) {
        var cursor = position
        var length = try input2Bytes(encoded, &cursor) - 2
        // The tables are written where they live, through one span for the marker.
        var bytes = huffmanTableBytes.mutableSpan
        while length > 16 {
            var index = try inputByte(encoded, &cursor)
            // The table is written where it lives. A parse that fails or suspends part way leaves the slot half
            // written, but the decode has failed or the marker is parsed again whole before a scan reads it.
            let isAC = index & 0x10 != 0
            if isAC {
                index -= 0x10
            }
            // The index is checked once the table is read, as jdmarker.c does (a short table suspends first).
            let slot = (isAC ? 4 : 0) + (index & 3)
            let base = slot * Self.huffmanTableSize
            var count = 0
            for i in 1...16 {
                let value = try inputByte(encoded, &cursor)
                bytes[base + i] = UInt8(truncatingIfNeeded: value)
                count += value
            }
            length -= 1 + 16

            // count must not exceed the size of huffval[] or the remaining marker length
            if count > 256 || count > length {
                throw .error(.badHuffTable)
            }
            for i in 0..<count {
                bytes[base + 17 + i] = UInt8(truncatingIfNeeded: try inputByte(encoded, &cursor))
            }
            for i in count..<256 {
                bytes[base + 17 + i] = 0
            }
            length -= count

            if index < 0 || index >= 4 {
                throw .error(.dhtIndex)
            }
            huffmanDefined |= 1 << slot
            huffmanStandard &= ~(1 << slot)
        }
        if length != 0 {
            throw .error(.badLength)
        }
        position = cursor
    }

    /// get_dqt: process a DQT marker.
    func getDQT(_ encoded: Span<UInt8>) throws(JPEGStop) {
        var cursor = position
        var length = try input2Bytes(encoded, &cursor) - 2
        while length > 0 {
            var n = try inputByte(encoded, &cursor)
            let precision = n >> 4
            n &= 0x0F
            if n >= 4 {
                throw .error(.dqtIndex)
            }
            // Written in place: all 64 entries are set, and a suspended table is read again whole.
            var table = quantTables.mutableSpan
            for i in 0..<64 {
                let value = precision != 0 ? try input2Bytes(encoded, &cursor) : try inputByte(encoded, &cursor)
                table[n][jpegNaturalOrder[i]] = UInt16(truncatingIfNeeded: value)
            }
            quantDefined |= 1 << n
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
    func getDRI(_ encoded: Span<UInt8>) throws(JPEGStop) {
        var cursor = position
        let length = try input2Bytes(encoded, &cursor)
        if length != 4 {
            throw .error(.badLength)
        }
        restartInterval = try input2Bytes(encoded, &cursor)
        position = cursor
    }

    /// get_interesting_appn: process an APP0 or APP14 marker without saving it.
    func getInterestingAPPn(_ encoded: Span<UInt8>, _ marker: Int) throws(JPEGStop) {
        var cursor = position
        var length = try input2Bytes(encoded, &cursor) - 2
        // get the interesting part of the marker data
        let toRead = length >= 14 ? 14 : (length > 0 ? length : 0)
        var data = InlineArray<14, UInt8>(repeating: 0)
        for index in 0..<toRead {
            data[index] = UInt8(try inputByte(encoded, &cursor))
        }
        length -= toRead
        if marker == 0xE0 {
            examineAPP0(data, count: toRead)
        } else {
            examineAPP14(data, count: toRead)
        }
        // skip any remaining data -- could be lots
        position = cursor
        if length > 0 {
            skipInputData(cursor, length)
        }
    }

    /// examine_app0: take appropriate action if it is a JFIF marker.
    func examineAPP0(_ data: InlineArray<14, UInt8>, count: Int) {
        if count >= 14 && data[0] == 0x4A && data[1] == 0x46 && data[2] == 0x49 && data[3] == 0x46
            && data[4] == 0
        {
            // A JFIF major version other than 1 is a warning (JWRN_JFIF_MAJOR).
            sawJFIFMarker = true
        }
    }

    /// examine_app14: take appropriate action if it is an Adobe marker.
    func examineAPP14(_ data: InlineArray<14, UInt8>, count: Int) {
        if count >= 12 && data[0] == 0x41 && data[1] == 0x64 && data[2] == 0x6F && data[3] == 0x62
            && data[4] == 0x65
        {
            sawAdobeMarker = true
            adobeTransform = Int(data[11])
        }
    }

    /// save_marker, with the length limit 0xFFFF (APP1 and APP2).
    func saveMarker(_ encoded: Span<UInt8>, _ marker: Int) throws(JPEGStop) {
        var cursor = position
        let length = try input2Bytes(encoded, &cursor) - 2
        if length < 0 {
            // deal with bogus length word
            position = cursor
            return
        }
        // The copy resumes where it stopped when it suspends; the bytes are kept, so copying them again is the same.
        guard cursor + length <= encoded.count else {
            throw .suspend
        }
        let markerBytes = encoded.extracting(cursor..<(cursor + length))
        var data: [UInt8] = []
        data.append(addingCapacity: length) { output in
            for index in markerBytes.indices {
                output.append(markerBytes[index])
            }
        }
        savedMarkers.append(JPEGSavedMarker(marker: UInt8(marker), data: data))
        position = cursor + length
    }

    /// skip_variable: skip over an unknown or uninteresting variable-length marker.
    func skipVariable(_ encoded: Span<UInt8>) throws(JPEGStop) {
        var cursor = position
        let length = try input2Bytes(encoded, &cursor) - 2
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

    func readMarkers(_ encoded: Span<UInt8>) throws(JPEGStop) -> MarkerResult {
        while true {
            // Collect the marker proper, unless we already did.
            if unreadMarker == 0 {
                if !sawSOI {
                    try firstMarker(encoded)
                } else {
                    try nextMarker(encoded)
                }
            }
            switch unreadMarker {
            case 0xD8: // SOI
                try getSOI()
            case 0xC0, 0xC1: // SOF0 baseline, SOF1 extended sequential, Huffman
                try getSOF(encoded, progressive: false, lossless: false, arithmetic: false)
            case 0xC2: // SOF2 progressive, Huffman
                try getSOF(encoded, progressive: true, lossless: false, arithmetic: false)
            case 0xC3: // SOF3 lossless, Huffman
                try getSOF(encoded, progressive: false, lossless: true, arithmetic: false)
            case 0xC9: // SOF9 extended sequential, arithmetic
                try getSOF(encoded, progressive: false, lossless: false, arithmetic: true)
            case 0xCA: // SOF10 progressive, arithmetic
                try getSOF(encoded, progressive: true, lossless: false, arithmetic: true)
            case 0xCB: // SOF11 lossless, arithmetic
                try getSOF(encoded, progressive: false, lossless: true, arithmetic: true)
            // Currently unsupported SOFn types
            case 0xC5, 0xC6, 0xC7, 0xC8, 0xCD, 0xCE, 0xCF:
                throw .error(.sofUnsupported)
            case 0xDA: // SOS
                try getSOS(encoded)
                unreadMarker = 0
                return .reachedSOS
            case 0xD9: // EOI
                unreadMarker = 0
                return .reachedEOI
            case 0xCC: // DAC
                try getDAC(encoded)
            case 0xC4: // DHT
                try getDHT(encoded)
            case 0xDB: // DQT
                try getDQT(encoded)
            case 0xDD: // DRI
                try getDRI(encoded)
            case 0xE0, 0xEE:
                try getInterestingAPPn(encoded, unreadMarker)
            case 0xE1:
                try saveMarker(encoded, unreadMarker)
            case 0xE2:
                if savesICCMarkers {
                    try saveMarker(encoded, unreadMarker)
                } else {
                    try skipVariable(encoded)
                }
            case 0xE3...0xED, 0xEF, 0xFE: // Other APPn and COM
                try skipVariable(encoded)
            // these are all parameterless
            case 0xD0...0xD7, 0x01: // RST0-7, TEM
                break
            case 0xDC: // Ignore DNL ... perhaps the wrong thing
                try skipVariable(encoded)
            default: // must be DHP, EXP, JPGn, or RESn
                throw .error(.unknownMarker)
            }
            // Successfully processed marker, so reset state variable
            unreadMarker = 0
        }
    }

    /// read_restart_marker.
    func readRestartMarker(_ encoded: Span<UInt8>) throws(JPEGStop) {
        // Obtain a marker unless we already did.
        if unreadMarker == 0 {
            try nextMarker(encoded)
        }
        if unreadMarker == 0xD0 + nextRestartNumber {
            unreadMarker = 0
        } else {
            // Uh-oh, the restart markers have been messed up. Let the data source manager
            // determine how to resync.
            try resyncToRestart(encoded, nextRestartNumber)
        }
        // Update next-restart state
        nextRestartNumber = (nextRestartNumber + 1) & 7
    }

    /// jpeg_resync_to_restart, which WebCore installs as the source's resync_to_restart.
    func resyncToRestart(_ encoded: Span<UInt8>, _ desired: Int) throws(JPEGStop) {
        var marker = unreadMarker
        // Always a warning (JWRN_MUST_RESYNC).
        while true {
            let action: Int
            if marker < 0xC0 {
                action = 2 // invalid marker
            } else if marker < 0xD0 || marker > 0xD7 {
                action = 3 // valid non-restart marker
            } else if marker == 0xD0 + ((desired + 1) & 7) || marker == 0xD0 + ((desired + 2) & 7) {
                action = 3 // one of the next two expected restarts
            } else if marker == 0xD0 + ((desired - 1) & 7) || marker == 0xD0 + ((desired - 2) & 7) {
                action = 2 // a prior restart, so advance
            } else {
                action = 1 // desired restart or too far away
            }
            switch action {
            case 1:
                // Discard marker and let entropy decoder resume processing.
                unreadMarker = 0
                return
            case 2:
                // Scan to the next marker, and repeat the decision loop.
                try nextMarker(encoded)
                marker = unreadMarker
            default:
                // Return without advancing past this marker. Entropy decoder will be forced to
                // process an empty segment.
                return
            }
        }
    }
}
