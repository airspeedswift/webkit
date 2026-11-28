// Copyright (C) 2006 Apple Inc. All rights reserved.
// Copyright (C) 2007-2009 Torch Mobile, Inc.
// Copyright (C) Research In Motion Limited 2009-2010. All rights reserved.
//
// Portions are Copyright (C) 2001 mozilla.org
//
// Other contributors:
//   Stuart Parmenter <stuart@mozilla.com>
//   Max Stepin <maxstepin@gmail.com>
//
// This library is free software; you can redistribute it and/or
// modify it under the terms of the GNU Lesser General Public
// License as published by the Free Software Foundation; either
// version 2.1 of the License, or (at your option) any later version.
//
// This library is distributed in the hope that it will be useful,
// but WITHOUT ANY WARRANTY; without even the implied warranty of
// MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the GNU
// Lesser General Public License for more details.
//
// You should have received a copy of the GNU Lesser General Public
// License along with this library; if not, write to the Free Software
// Foundation, Inc., 51 Franklin Street, Fifth Floor, Boston, MA  02110-1301  USA
//
// Alternatively, the contents of this file may be used under the terms
// of either the Mozilla Public License Version 1.1, found at
// http://www.mozilla.org/MPL/ (the "MPL") or the GNU General Public
// License Version 2.0, found at http://www.fsf.org/copyleft/gpl.html
// (the "GPL"), in which case the provisions of the MPL or the GPL are
// applicable instead of those above.  If you wish to allow use of your
// version of this file only under the terms of one of those two
// licenses (the MPL or the GPL) and not to allow others to use your
// version of this file under the LGPL, indicate your decision by
// deletingthe provisions above and replace them with the notice and
// other provisions required by the MPL or the GPL, as the case may be.
// If you do not delete the provisions above, a recipient may use your
// version of this file under any of the LGPL, the MPL or the GPL.

// The row pipeline of the PNG reader: inflating the image data, unfiltering and transforming rows.

internal import WebCoreImageCodecLibraries

/// What one pass of the image data loop did.
enum PNGInflateStep {
    case finished(Bool)
    case rowDone
    case partial
}

extension PNGImageReader {
    /// png_process_IDAT_data.
    func inflateImageData(
        _ input: Span<UInt8>,
        _ handle: (PNGImageReaderEvent, Span<UInt8>) -> PNGImageReaderReply
    ) -> Bool {
        guard let header, var stream = inflater.take() else {
            return false
        }
        // The row arrays and the plan are read from the reader once per call: a stored array of a class pays a dynamic
        // exclusivity check on every access, and each row would pay several. Nothing the handler calls reads them.
        var rows = PNGRowBuffers()
        swap(&rows, &buffers)
        // The transformed row is only written by the transform and read by the handler, never swapped: its span is
        // taken once for the call, not once per row (each `mutableSpan` checks that the array is uniquely referenced).
        var transformedStore: [UInt8] = []
        swap(&transformedStore, &rows.transformed)
        // The row and previous-row spans are likewise taken once for the call. The rows swap roles after each row, so
        // `swapped` records which array is the row, and whether the arrays have to swap back.
        var swapped = false
        let result = inflateImageData(header, &stream, &rows, &transformedStore, &swapped, plan, input, handle)
        swap(&transformedStore, &rows.transformed)
        if swapped {
            swap(&rows.row, &rows.previous)
        }
        swap(&rows, &buffers)
        inflater = consume stream
        return result
    }

    func inflateImageData(
        _ header: PNGImageHeader,
        _ stream: inout Inflater,
        _ rows: inout PNGRowBuffers,
        _ transformedStore: inout [UInt8],
        _ swapped: inout Bool,
        _ plan: PNGTransformPlan,
        _ input: Span<UInt8>,
        _ handle: (PNGImageReaderEvent, Span<UInt8>) -> PNGImageReaderReply
    ) -> Bool {
        var transformed = transformedStore.mutableSpan
        var buffer = rows.row.mutableSpan
        var previous = rows.previous.mutableSpan
        var used = 0
        while used < input.count && !streamEnded {
            let step =
                swapped
                ? inflateStep(header, &stream, &previous, &buffer, &transformed, plan, input, &used, handle)
                : inflateStep(header, &stream, &buffer, &previous, &transformed, plan, input, &used, handle)
            switch step {
            case .finished(let result):
                return result
            case .rowDone:
                swapped.toggle()
            case .partial:
                break
            }
        }
        return true
    }

    /// One pass of `inflateImageData`'s loop: inflates into the row `buffer` and, when that completes it, processes it.
    func inflateStep(
        _ header: PNGImageHeader,
        _ stream: inout Inflater,
        _ buffer: inout MutableSpan<UInt8>,
        _ previous: inout MutableSpan<UInt8>,
        _ transformed: inout MutableSpan<UInt8>,
        _ plan: PNGTransformPlan,
        _ input: Span<UInt8>,
        _ used: inout Int,
        _ handle: (PNGImageReaderEvent, Span<UInt8>) -> PNGImageReaderReply
    ) -> PNGInflateStep {
        do {
            let rowLength = header.rowBytes(width: passWidth) + 1
            var target = buffer._mutatingExtracting(rowFill..<rowLength)
            let result = stream.inflate(from: input.extracting(used..<input.count), into: &target, flush: .sync)
            used += result.bytesRead
            if result.status != .ok && result.status != .streamEnd {
                streamEnded = true
                // After the last row this is "Truncated compressed data"; before it a data error is benign and
                // any other error fails the image.
                return .finished(rowsAreDone || result.status == .dataError)
            }
            if result.bytesWritten > 0 || rowFill > 0 {
                if rowsAreDone {
                    // "Extra compressed data".
                    streamEnded = true
                    return .finished(true)
                }
            }
            rowFill += result.bytesWritten
            var rowDone = false
            if rowFill == rowLength {
                rowFill = 0
                if !processRow(header, &buffer, &previous, &transformed, plan, handle) {
                    return .finished(false)
                }
                rowDone = true
            }
            if result.status == .streamEnd {
                streamEnded = true
            }
            return rowDone ? .rowDone : .partial
        }
    }

    /// png_push_process_row.
    func processRow(
        _ header: PNGImageHeader,
        _ current: inout MutableSpan<UInt8>,
        _ previous: inout MutableSpan<UInt8>,
        _ transformed: inout MutableSpan<UInt8>,
        _ plan: PNGTransformPlan,
        _ handle: (PNGImageReaderEvent, Span<UInt8>) -> PNGImageReaderReply
    ) -> Bool {
        guard unfilterAndTransformRow(header, &current, previous.span, &transformed, plan) else {
            return false
        }
        transformedRowPass = pass

        guard header.interlaced else {
            return push(handle, &current, transformed, row: true)
        }
        // The push patterns of png_push_process_row, kept exactly: which image row each pass's row is reported for.
        switch pass {
        case 0:
            for _ in 0..<8 where pass == 0 {
                guard push(handle, &current, transformed, row: true) else { return false }
            }
            if pass == 2 {
                for _ in 0..<4 where pass == 2 {
                    guard push(handle, &current, transformed, row: false) else { return false }
                }
            }
            if pass == 4 && header.height <= 4 {
                for _ in 0..<2 where pass == 4 {
                    guard push(handle, &current, transformed, row: false) else { return false }
                }
            }
            if pass == 6 && header.height <= 4 {
                guard push(handle, &current, transformed, row: false) else { return false }
            }
        case 1:
            for _ in 0..<8 where pass == 1 {
                guard push(handle, &current, transformed, row: true) else { return false }
            }
            if pass == 2 {
                for _ in 0..<4 where pass == 2 {
                    guard push(handle, &current, transformed, row: false) else { return false }
                }
            }
        case 2:
            for _ in 0..<4 where pass == 2 {
                guard push(handle, &current, transformed, row: true) else { return false }
            }
            for _ in 0..<4 where pass == 2 {
                guard push(handle, &current, transformed, row: false) else { return false }
            }
            if pass == 4 {
                for _ in 0..<2 where pass == 4 {
                    guard push(handle, &current, transformed, row: false) else { return false }
                }
            }
        case 3:
            for _ in 0..<4 where pass == 3 {
                guard push(handle, &current, transformed, row: true) else { return false }
            }
            if pass == 4 {
                for _ in 0..<2 where pass == 4 {
                    guard push(handle, &current, transformed, row: false) else { return false }
                }
            }
        case 4:
            for _ in 0..<2 where pass == 4 {
                guard push(handle, &current, transformed, row: true) else { return false }
            }
            for _ in 0..<2 where pass == 4 {
                guard push(handle, &current, transformed, row: false) else { return false }
            }
            if pass == 6 {
                guard push(handle, &current, transformed, row: false) else { return false }
            }
        case 5:
            for _ in 0..<2 where pass == 5 {
                guard push(handle, &current, transformed, row: true) else { return false }
            }
            if pass == 6 {
                guard push(handle, &current, transformed, row: false) else { return false }
            }
        default:
            guard push(handle, &current, transformed, row: true) else { return false }
            if pass == 6 {
                guard push(handle, &current, transformed, row: false) else { return false }
            }
        }
        return true
    }

    /// png_push_process_row's png_read_filter_row and png_do_read_transformations: whether the row's filter is valid.
    func unfilterAndTransformRow(
        _ header: PNGImageHeader,
        _ current: inout MutableSpan<UInt8>,
        _ previous: borrowing Span<UInt8>,
        _ transformed: inout MutableSpan<UInt8>,
        _ plan: PNGTransformPlan
    ) -> Bool {
        let rowBytes = header.rowBytes(width: passWidth)
        let filter = current[0]
        if filter > 0 {
            guard filter < 5 else {
                return false
            }
            Self.unfilter(filter, &current, previous, rowBytes, header.filterDistance)
        }
        transformedRowIsUnfilteredRow = transformIsIdentity(header)
        if !transformedRowIsUnfilteredRow {
            transform(header, current.span, &transformed, plan)
        }
        // This row is the next one's previous row (the caller swaps the spans), and the next row is inflated over the
        // whole of the old previous row before it is read.
        return true
    }

    /// png_push_have_row and png_read_push_finish_row.
    func push(
        _ handle: (PNGImageReaderEvent, Span<UInt8>) -> PNGImageReaderReply,
        _ finished: inout MutableSpan<UInt8>,
        _ transformed: borrowing MutableSpan<UInt8>,
        row: Bool
    ) -> Bool {
        guard let header else {
            return false
        }
        if row {
            // The transformed row: the unfiltered row after its filter byte, which is the previous row by now, or the
            // transform's output.
            let reply =
                transformedRowIsUnfilteredRow
                ? handle(.row(index: rowNumber), finished.span.extracting(1..<(1 + transformed.count)))
                : handle(.row(index: rowNumber), transformed.span)
            switch reply {
            case .proceed, .pause:
                break
            case .fail:
                return false
            }
        }
        rowNumber += 1
        if rowNumber < header.height || !header.interlaced {
            return true
        }
        rowNumber = 0
        finished.update(repeating: 0)
        // With interlace handling every pass has a row for each image row, so the loop libpng has here ends after
        // its first pass.
        pass += 1
        if (pass == 1 && header.width < 5) || (pass == 3 && header.width < 3) || (pass == 5 && header.width < 2) {
            pass += 1
        }
        if pass > 7 {
            pass -= 1
        }
        if pass < 7 {
            passWidth = (header.width + PNGAdam7.increment[pass] - 1 - PNGAdam7.start[pass]) / PNGAdam7.increment[pass]
        }
        return true
    }

    /// png_read_filter_row: sub, up, average and Paeth.
    static func unfilter(
        _ filter: UInt8,
        _ rowBuffer: inout MutableSpan<UInt8>,
        _ previousRow: Span<UInt8>,
        _ rowBytes: Int,
        _ distance: Int
    ) {
        switch filter {
        case 1 where distance == 3 && rowBytes % 3 == 0:
            unfilterSub(&rowBuffer, rowBytes, distance: 3)
        case 1 where distance == 4 && rowBytes % 4 == 0:
            unfilterSub(&rowBuffer, rowBytes, distance: 4)
        case 1:
            if rowBytes > distance {
                for index in (1 + distance)...rowBytes {
                    rowBuffer[index] &+= rowBuffer[index - distance]
                }
            }
        case 2:
            unfilterUp(&rowBuffer, previousRow, rowBytes)
        case 3 where distance == 3 && rowBytes % 3 == 0:
            unfilterAverage(&rowBuffer, previousRow, rowBytes, distance: 3)
        case 3 where distance == 4 && rowBytes % 4 == 0:
            unfilterAverage(&rowBuffer, previousRow, rowBytes, distance: 4)
        case 4 where distance == 3 && rowBytes % 3 == 0:
            unfilterPaeth(&rowBuffer, previousRow, rowBytes, distance: 3)
        case 4 where distance == 4 && rowBytes % 4 == 0:
            unfilterPaeth(&rowBuffer, previousRow, rowBytes, distance: 4)
        case 3:
            if rowBytes > 0 {
                for index in 1...rowBytes {
                    let left = index > distance ? Int(rowBuffer[index - distance]) : 0
                    rowBuffer[index] &+= UInt8((left + Int(previousRow[index])) >> 1)
                }
            }
        default:
            if rowBytes > 0 {
                for index in 1...rowBytes {
                    let a = index > distance ? Int(rowBuffer[index - distance]) : 0
                    let b = Int(previousRow[index])
                    let c = index > distance ? Int(previousRow[index - distance]) : 0
                    let p = a + b - c
                    let pa = abs(p - a)
                    let pb = abs(p - b)
                    let pc = abs(p - c)
                    let predictor = pa <= pb && pa <= pc ? a : (pb <= pc ? b : c)
                    rowBuffer[index] &+= UInt8(predictor)
                }
            }
        }
    }

    /// The pixel of `distance` (3 or 4) bytes at `index`, a byte to a lane, loaded as one 4-byte vector where the
    /// span has 4 bytes there. Lane 3 of a 3-byte pixel is whatever follows it: the filters work lane by lane and
    /// `store` writes it back unchanged.
    @inline(always)
    static func pixel(_ bytes: Span<UInt8>, _ index: Int, distance: Int) -> SIMD4<Int16> {
        if index + 4 <= bytes.count {
            return SIMD4(truncatingIfNeeded: bytes.bytes.load(fromByteOffset: index, as: SIMD4<UInt8>.self))
        }
        return SIMD4(
            Int16(bytes[index]),
            Int16(bytes[index + 1]),
            Int16(bytes[index + 2]),
            distance == 4 ? Int16(bytes[index + 3]) : 0
        )
    }

    /// Stores the low byte of lanes 0 to `distance - 1` of `value` at `index`: a 4-byte pixel as one 4-byte store, a
    /// 3-byte pixel as three byte stores, since a 4-byte store would overlap by a byte the next pixel's 4-byte load
    /// and stall store forwarding.
    @inline(always)
    static func store(_ value: SIMD4<Int16>, _ bytes: inout MutableSpan<UInt8>, _ index: Int, distance: Int) {
        if distance == 4 && index + 4 <= bytes.count {
            var raw = bytes.mutableBytes
            raw.storeBytes(of: SIMD4<UInt8>(truncatingIfNeeded: value), toByteOffset: index, as: SIMD4<UInt8>.self)
            return
        }
        bytes[index] = UInt8(truncatingIfNeeded: value[0])
        bytes[index + 1] = UInt8(truncatingIfNeeded: value[1])
        bytes[index + 2] = UInt8(truncatingIfNeeded: value[2])
        if distance == 4 {
            bytes[index + 3] = UInt8(truncatingIfNeeded: value[3])
        }
    }

    /// The up filter 16 bytes at a time, then a byte at a time.
    static func unfilterUp(_ rowBuffer: inout MutableSpan<UInt8>, _ previousRow: Span<UInt8>, _ rowBytes: Int) {
        var index = 1
        do {
            var bytes = rowBuffer.mutableBytes
            let previousBytes = previousRow.bytes
            while index + 16 <= rowBytes + 1 {
                let sum =
                    bytes.load(fromByteOffset: index, as: SIMD16<UInt8>.self)
                    &+ previousBytes.load(fromByteOffset: index, as: SIMD16<UInt8>.self)
                bytes.storeBytes(of: sum, toByteOffset: index, as: SIMD16<UInt8>.self)
                index += 16
            }
        }
        while index <= rowBytes {
            rowBuffer[index] &+= previousRow[index]
            index += 1
        }
    }

    /// The sub filter a pixel at a time, for rows of whole 3- or 4-byte pixels.
    @inline(always)
    static func unfilterSub(_ rowBuffer: inout MutableSpan<UInt8>, _ rowBytes: Int, distance: Int) {
        var left = SIMD4<Int16>()
        for index in stride(from: 1, to: rowBytes + 1, by: distance) {
            left = (pixel(rowBuffer.span, index, distance: distance) &+ left) & 0xff
            store(left, &rowBuffer, index, distance: distance)
        }
    }

    /// The average filter a pixel at a time, for rows of whole 3- or 4-byte pixels.
    @inline(always)
    static func unfilterAverage(
        _ rowBuffer: inout MutableSpan<UInt8>,
        _ previousRow: Span<UInt8>,
        _ rowBytes: Int,
        distance: Int
    ) {
        var left = SIMD4<Int16>()
        for index in stride(from: 1, to: rowBytes + 1, by: distance) {
            let raw = pixel(rowBuffer.span, index, distance: distance)
            let up = pixel(previousRow, index, distance: distance)
            left = (raw &+ ((left &+ up) &>> 1)) & 0xff
            store(left, &rowBuffer, index, distance: distance)
        }
    }

    /// The Paeth filter a pixel at a time, for rows of whole 3- or 4-byte pixels: the predictor's comparisons as
    /// sign masks (a lane is all ones where the difference is negative).
    @inline(always)
    static func unfilterPaeth(
        _ rowBuffer: inout MutableSpan<UInt8>,
        _ previousRow: Span<UInt8>,
        _ rowBytes: Int,
        distance: Int
    ) {
        @inline(always)
        func magnitude(_ value: SIMD4<Int16>) -> SIMD4<Int16> {
            let sign = value &>> 15
            return (value ^ sign) &- sign
        }
        var left = SIMD4<Int16>()
        var upLeft = SIMD4<Int16>()
        for index in stride(from: 1, to: rowBytes + 1, by: distance) {
            let raw = pixel(rowBuffer.span, index, distance: distance)
            let up = pixel(previousRow, index, distance: distance)
            // p = a + b - c; pa = |p - a| = |b - c|, pb = |p - b| = |a - c|, pc = |p - c|.
            let upDifference = up &- upLeft
            let leftDifference = left &- upLeft
            let pa = magnitude(upDifference)
            let pb = magnitude(leftDifference)
            let pc = magnitude(upDifference &+ leftDifference)
            // pa <= pb && pa <= pc ? a : (pb <= pc ? b : c)
            let notLeft = ((pb &- pa) | (pc &- pa)) &>> 15
            let upLeftWins = (pc &- pb) &>> 15
            let upOrUpLeft = (up & ~upLeftWins) | (upLeft & upLeftWins)
            let predictor = (left & ~notLeft) | (upOrUpLeft & notLeft)
            left = (raw &+ predictor) & 0xff
            upLeft = up
            store(left, &rowBuffer, index, distance: distance)
        }
    }

    /// The sample of channel `channel` of pixel `x` at the file's bit depth (16-bit samples whole).
    @inline(always)
    static func sample(_ rowBuffer: Span<UInt8>, _ depth: Int, _ fileChannels: Int, _ x: Int, _ channel: Int) -> Int {
        if depth == 16 {
            let offset = 1 + 2 * (x * fileChannels + channel)
            return Int(rowBuffer[offset]) << 8 | Int(rowBuffer[offset + 1])
        }
        if depth == 8 {
            return Int(rowBuffer[1 + x * fileChannels + channel])
        }
        let bit = x * depth
        let byte = Int(rowBuffer[1 + bit / 8])
        return (byte >> (8 - depth - bit % 8)) & ((1 << depth) - 1)
    }

    /// The 8-bit rows of the generic loop in `transform` with one pixel per column, one loop per colour type: whether
    /// the row's colour type has one (not the colour keys of tRNS).
    static func transform8BitRow(
        _ colorType: Int,
        _ row: Span<UInt8>,
        _ output: inout MutableSpan<UInt8>,
        _ width: Int,
        _ channels: Int,
        _ hasTransparency: Bool,
        _ paletteWords: Span<UInt32>,
        _ table: Span<UInt8>,
        _ identity: Bool
    ) -> Bool {
        switch colorType {
        case PNGImageHeader.colorTypeRGBAlpha where channels == 4:
            let pixels = row.extracting(1..<(1 + 4 * width))
            if identity {
                for index in 0..<(4 * width) {
                    output[index] = pixels[index]
                }
            } else {
                for x in 0..<width {
                    let offset = 4 * x
                    output[offset] = table[Int(pixels[offset])]
                    output[offset + 1] = table[Int(pixels[offset + 1])]
                    output[offset + 2] = table[Int(pixels[offset + 2])]
                    output[offset + 3] = pixels[offset + 3]
                }
            }
        case PNGImageHeader.colorTypeRGB where !hasTransparency:
            let pixels = row.extracting(1..<(1 + 3 * width))
            for x in 0..<width {
                var red = pixels[3 * x]
                var green = pixels[3 * x + 1]
                var blue = pixels[3 * x + 2]
                if !identity {
                    red = table[Int(red)]
                    green = table[Int(green)]
                    blue = table[Int(blue)]
                }
                let offset = channels * x
                output[offset] = red
                output[offset + 1] = green
                output[offset + 2] = blue
                if channels == 4 {
                    output[offset + 3] = 255
                }
            }
        case PNGImageHeader.colorTypeGray where !hasTransparency, PNGImageHeader.colorTypeGrayAlpha:
            let hasAlpha = colorType == PNGImageHeader.colorTypeGrayAlpha
            let fileChannels = hasAlpha ? 2 : 1
            let pixels = row.extracting(1..<(1 + fileChannels * width))
            for x in 0..<width {
                var gray = pixels[fileChannels * x]
                if !identity {
                    gray = table[Int(gray)]
                }
                let offset = channels * x
                output[offset] = gray
                output[offset + 1] = gray
                output[offset + 2] = gray
                if channels == 4 {
                    output[offset + 3] = hasAlpha ? pixels[2 * x + 1] : 255
                }
            }
        case PNGImageHeader.colorTypePalette:
            // One table load per pixel: the words of `paletteWords` are R, G, B, A in memory order,
            // gamma and tRNS applied (`startRows`).
            let indices = row.extracting(1..<(1 + width))
            if channels == 4 {
                var bytes = output.mutableBytes
                for x in 0..<width {
                    bytes.storeBytes(
                        of: paletteWords[Int(indices[x])].littleEndian,
                        toByteOffset: 4 * x,
                        as: UInt32.self
                    )
                }
            } else {
                for x in 0..<width {
                    let word = paletteWords[Int(indices[x])]
                    let offset = channels * x
                    output[offset] = UInt8(truncatingIfNeeded: word)
                    output[offset + 1] = UInt8(truncatingIfNeeded: word >> 8)
                    output[offset + 2] = UInt8(truncatingIfNeeded: word >> 16)
                }
            }
        default:
            return false
        }
        return true
    }

    /// The 16-bit rows of the generic loop in `transform` with one pixel per column, for the colour types without a
    /// palette: whether the row's colour type has one (not the colour keys of tRNS). A colour sample is its high byte
    /// without a gamma table, and the table's entry for the whole sample shifted right by `gammaShift` with one; an
    /// alpha sample is its high byte.
    static func transform16BitRow(
        _ colorType: Int,
        _ row: Span<UInt8>,
        _ output: inout MutableSpan<UInt8>,
        _ width: Int,
        _ channels: Int,
        _ hasTransparency: Bool,
        _ gamma16Table: [UInt8]?,
        _ gammaShift: Int
    ) -> Bool {
        let fileChannels: Int
        switch colorType {
        case PNGImageHeader.colorTypeRGBAlpha:
            fileChannels = 4
        case PNGImageHeader.colorTypeRGB where !hasTransparency:
            fileChannels = 3
        case PNGImageHeader.colorTypeGrayAlpha:
            fileChannels = 2
        case PNGImageHeader.colorTypeGray where !hasTransparency:
            fileChannels = 1
        default:
            return false
        }
        let hasAlpha = colorType & 4 != 0
        let samples = row.extracting(1..<(1 + 2 * fileChannels * width))
        if fileChannels >= 3 {
            for x in 0..<width {
                let offset = 2 * fileChannels * x
                var red = samples[offset]
                var green = samples[offset + 2]
                var blue = samples[offset + 4]
                if let gamma16Table {
                    red = gamma16Table[(Int(red) << 8 | Int(samples[offset + 1])) >> gammaShift]
                    green = gamma16Table[(Int(green) << 8 | Int(samples[offset + 3])) >> gammaShift]
                    blue = gamma16Table[(Int(blue) << 8 | Int(samples[offset + 5])) >> gammaShift]
                }
                let outputOffset = channels * x
                output[outputOffset] = red
                output[outputOffset + 1] = green
                output[outputOffset + 2] = blue
                if channels == 4 {
                    output[outputOffset + 3] = hasAlpha ? samples[offset + 6] : 255
                }
            }
        } else {
            for x in 0..<width {
                let offset = 2 * fileChannels * x
                var gray = samples[offset]
                if let gamma16Table {
                    gray = gamma16Table[(Int(gray) << 8 | Int(samples[offset + 1])) >> gammaShift]
                }
                let outputOffset = channels * x
                output[outputOffset] = gray
                output[outputOffset + 1] = gray
                output[outputOffset + 2] = gray
                if channels == 4 {
                    output[outputOffset + 3] = hasAlpha ? samples[offset + 2] : 255
                }
            }
        }
        return true
    }

    /// Whether `transform` copies the unfiltered row unchanged: 8-bit RGB without a tRNS colour key or RGBA with no
    /// gamma table, at one pixel per column over the whole width.
    func transformIsIdentity(_ header: PNGImageHeader) -> Bool {
        let increment = header.interlaced && pass < 6 ? PNGAdam7.increment[pass] : 1
        guard header.bitDepth == 8 && increment == 1 && passWidth == header.width && gammaTable == nil else {
            return false
        }
        switch header.colorType {
        case PNGImageHeader.colorTypeRGB:
            return !hasTransparency && outputChannels == 3
        case PNGImageHeader.colorTypeRGBAlpha:
            return outputChannels == 4
        default:
            return false
        }
    }

    /// png_do_read_transformations for the C++'s transforms, then png_do_read_interlace.
    func transform(
        _ header: PNGImageHeader,
        _ row: Span<UInt8>,
        _ transformedRow: inout MutableSpan<UInt8>,
        _ plan: PNGTransformPlan
    ) {
        let channels = outputChannels
        let depth = header.bitDepth
        let fileChannels = header.channels
        let increment = header.interlaced && pass < 6 ? PNGAdam7.increment[pass] : 1
        let passWidth = passWidth
        if depth == 8 && increment == 1 && passWidth <= header.width
            && Self.transform8BitRow(
                header.colorType,
                row,
                &transformedRow,
                passWidth,
                channels,
                plan.hasTransparency,
                plan.paletteWords.span,
                plan.gammaLookup.span,
                plan.gammaTable == nil
            )
        {
            return
        }
        if depth == 16 && increment == 1 && passWidth <= header.width
            && Self.transform16BitRow(
                header.colorType,
                row,
                &transformedRow,
                passWidth,
                channels,
                plan.hasTransparency,
                plan.gamma16Table,
                plan.gammaShift
            )
        {
            return
        }
        for x in 0..<passWidth {
            var red = 0
            var green = 0
            var blue = 0
            var alpha = 255
            switch header.colorType {
            case PNGImageHeader.colorTypePalette:
                let index = Self.sample(row, depth, fileChannels, x, 0)
                red = Int(plan.palette[3 * index])
                green = Int(plan.palette[3 * index + 1])
                blue = Int(plan.palette[3 * index + 2])
                alpha = index < plan.transparencyCount ? Int(plan.transparencyAlpha[index]) : 255
            case PNGImageHeader.colorTypeGray, PNGImageHeader.colorTypeGrayAlpha:
                let gray = Self.sample(row, depth, fileChannels, x, 0)
                if header.colorType == PNGImageHeader.colorTypeGrayAlpha {
                    alpha = Self.sample(row, depth, fileChannels, x, 1)
                } else if plan.hasTransparency {
                    let mask = depth == 16 ? 0xffff : (1 << depth) - 1
                    alpha = gray == Int(plan.transparentGray) & mask ? 0 : (depth == 16 ? 0xffff : 255)
                }
                let expanded = depth == 1 ? gray * 0xff : (depth == 2 ? gray * 0x55 : (depth == 4 ? gray * 0x11 : gray))
                red = expanded
                green = expanded
                blue = expanded
            default:
                red = Self.sample(row, depth, fileChannels, x, 0)
                green = Self.sample(row, depth, fileChannels, x, 1)
                blue = Self.sample(row, depth, fileChannels, x, 2)
                if header.colorType == PNGImageHeader.colorTypeRGBAlpha {
                    alpha = Self.sample(row, depth, fileChannels, x, 3)
                } else if plan.hasTransparency {
                    let mask = depth == 16 ? 0xffff : 0xff
                    let transparent =
                        red == Int(plan.transparentRed) & mask && green == Int(plan.transparentGreen) & mask
                        && blue == Int(plan.transparentBlue) & mask
                    alpha = transparent ? 0 : (depth == 16 ? 0xffff : 255)
                }
            }
            if depth == 16 {
                if let gamma16Table = plan.gamma16Table {
                    red = Int(gamma16Table[red >> plan.gammaShift])
                    green = Int(gamma16Table[green >> plan.gammaShift])
                    blue = Int(gamma16Table[blue >> plan.gammaShift])
                } else {
                    red >>= 8
                    green >>= 8
                    blue >>= 8
                }
                alpha = header.colorType & 4 != 0 || plan.hasTransparency ? alpha >> 8 : 255
            } else if let gammaTable = plan.gammaTable {
                red = Int(gammaTable[red])
                green = Int(gammaTable[green])
                blue = Int(gammaTable[blue])
            }
            for repeatIndex in 0..<increment {
                let column = x * increment + repeatIndex
                guard column < header.width else {
                    break
                }
                let offset = column * channels
                transformedRow[offset] = UInt8(red)
                transformedRow[offset + 1] = UInt8(green)
                transformedRow[offset + 2] = UInt8(blue)
                if channels == 4 {
                    transformedRow[offset + 3] = UInt8(alpha)
                }
            }
        }
    }
}
