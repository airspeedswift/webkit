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

// APNG, as extensions of PNGImageDecoderState: the frame control chunks, the frame buffers and the frame streams.
//
// An APNG frame is decoded by a second reader, which computes no CRC, over a PNG stream made of the main IHDR with
// the frame's size, the gAMA the main stream stored, PLTE, tRNS, each fdAT's data as IDAT and IEND.

internal import WebCoreImageCodecLibraries
internal import WebCore_Private.ImageDecoderSwiftTypes

// MARK: - APNG

/// How a frame's stream ended when the next fcTL or IEND finished it.
enum PNGFrameFinish {
    case finished
    /// An error in the frame's stream: the image falls back to not animated.
    case failedFrame
    /// An error from the main stream's state: the image fails.
    case failedImage
}

extension PNGImageDecoderState {
    static func chunkHeader(_ length: Int, _ name: [UInt8]) -> [UInt8] {
        var bytes: [UInt8] = []
        append32(&bytes, length)
        bytes += name
        return bytes
    }

    static func append32(_ bytes: inout [UInt8], _ value: Int) {
        let value = UInt32(truncatingIfNeeded: value)
        bytes += [
            UInt8(value >> 24), UInt8(truncatingIfNeeded: value >> 16), UInt8(truncatingIfNeeded: value >> 8),
            UInt8(truncatingIfNeeded: value),
        ]
    }

    static func append16(_ bytes: inout [UInt8], _ value: UInt16) {
        bytes += [UInt8(value >> 8), UInt8(truncatingIfNeeded: value)]
    }

    static func uint32(_ data: [UInt8], _ offset: Int) -> Int {
        Int(data[offset]) << 24 | Int(data[offset + 1]) << 16 | Int(data[offset + 2]) << 8 | Int(data[offset + 3])
    }

    static func uint16(_ data: [UInt8], _ offset: Int) -> Int {
        Int(data[offset]) << 8 | Int(data[offset + 1])
    }

    func initialize() {
        isAnimated = false
        frameInfo = false
        frameIsHidden = false
        hasInfo = false
        currentFrame = 0
        totalFrames = 0
        sequenceNumber = 0
        frameFailedImage = false
    }

    var repetitionCount: Int32 {
        // Signal no repetition if the PNG image is not animated.
        if !isAnimated {
            return repetitionCountNone
        }
        // APNG format uses 0 to indicate that an animation must play indefinitely. But
        // the RepetitionCount enumeration uses RepetitionCountInfinite, so we need to adapt this.
        if playCount == 0 {
            return -1 // RepetitionCountInfinite
        }
        return Int32(playCount)
    }

    func fallbackNotAnimated() {
        isAnimated = false
        playCount = 0
        currentFrame = 0
    }

    /// Reads the acTL, fcTL and fdAT chunks.
    func readChunks(
        _ frames: inout ImageDecoderFrameCache,
        _ reader: PNGImageReader,
        _ type: UInt32,
        _ chunk: [UInt8]
    ) -> PNGImageReaderReply {
        if chunk.count == 8 && type == PNGImageReader.typeacTL {
            if hasInfo || isAnimated {
                return .proceed
            }
            // frameCount() reports frameCount and callers size per-frame containers from it, so a
            // rejected count must not be stored.
            let newFrameCount = Self.uint32(chunk, 0)
            let newPlayCount = Self.uint32(chunk, 4)
            if newFrameCount == 0 || newFrameCount > Self.maxFrameCount || newPlayCount > Self.maxPlayCount {
                fallbackNotAnimated()
                return .proceed
            }
            frameCount = newFrameCount
            playCount = newPlayCount
            isAnimated = true
            if !frameInfo {
                frameIsHidden = true
            }
            if frames.frameCount() != frameCount {
                frames.setFrameCount(frameCount)
            }
            return .proceed
        }

        if chunk.count == 26 && type == PNGImageReader.typefcTL {
            if hasInfo && !isAnimated {
                return .proceed
            }
            frameInfo = false
            switch processingFinish(&frames) {
            case .failedImage:
                return .fail
            case .failedFrame:
                fallbackNotAnimated()
                return .proceed
            case .finished:
                break
            }

            // At this point the old frame is done. Let's start a new one.
            let chunkSequenceNumber = Self.uint32(chunk, 0)
            let expected = sequenceNumber
            sequenceNumber = (sequenceNumber + 1) & 0xffff_ffff
            if chunkSequenceNumber != expected {
                fallbackNotAnimated()
                return .proceed
            }
            frameWidth = Self.uint32(chunk, 4)
            frameHeight = Self.uint32(chunk, 8)
            xOffset = Self.uint32(chunk, 12)
            yOffset = Self.uint32(chunk, 16)
            delayNumerator = Self.uint16(chunk, 20)
            delayDenominator = Self.uint16(chunk, 22)
            dispose = Int(chunk[24])
            blend = Int(chunk[25])

            let width = reader.header?.width ?? 0
            let height = reader.header?.height ?? 0
            // Protect against large images.
            let pixelCount = width * height
            if pixelCount > Self.maxDecodedPixels - decodedPixelCount
                || xOffset > Self.maxPNGSize || yOffset > Self.maxPNGSize
                || xOffset + frameWidth > width || yOffset + frameHeight > height
                || dispose > 2 || blend > 1
            {
                fallbackNotAnimated()
                return .proceed
            }
            decodedPixelCount += pixelCount

            if frames.frameCount() == 0 {
                frames.setFrameCount(1)
            }
            if currentFrame < frames.frameCount() {
                let milliseconds =
                    delayDenominator == 0 ? delayNumerator * 10 : delayNumerator * 1000 / delayDenominator
                frames.setDuration(currentFrame, seconds: Double(milliseconds) / 1000)
                let disposalMethod: FrameDisposalMethod =
                    switch dispose {
                    case 2: .restoreToPrevious
                    case 1: .restoreToBackground
                    default: .doNotDispose
                    }
                frames.setDisposalMethod(currentFrame, disposalMethod)
            }

            frameInfo = true
            frameIsHidden = false

            if !processingStart(&frames, chunk) {
                fallbackNotAnimated()
            }
            return frameFailedImage ? .fail : .proceed
        }

        if chunk.count >= 4 && type == PNGImageReader.typefdAT {
            if !frameInfo || !isAnimated {
                return .proceed
            }
            let chunkSequenceNumber = Self.uint32(chunk, 0)
            let expected = sequenceNumber
            sequenceNumber = (sequenceNumber + 1) & 0xffff_ffff
            if chunkSequenceNumber != expected {
                fallbackNotAnimated()
                return .proceed
            }
            // The fdAT's data, as an IDAT with no CRC (its first four bytes stand in for one).
            var bytes = Self.chunkHeader(chunk.count - 4, [0x49, 0x44, 0x41, 0x54]) // "IDAT"
            bytes += chunk[4..<chunk.count]
            bytes += [0x49, 0x44, 0x41, 0x54]
            if !feedFrameStream(&frames, bytes) {
                if frameFailedImage {
                    return .fail
                }
                fallbackNotAnimated()
            }
            return .proceed
        }
        return .proceed
    }

    /// Feeds `bytes` to the frame's stream; false on an error in it, or one
    /// that fails the image (`frameFailedImage`).
    func feedFrameStream(_ frames: inout ImageDecoderFrameCache, _ bytes: [UInt8]) -> Bool {
        guard let frameReader else {
            // png_process_data on a destroyed stream does nothing.
            return true
        }
        frameStream += bytes
        // A local reference to the stream: a span of a class's stored array cannot outlive the access in Embedded Swift.
        let stream = frameStream
        let result = frameReader.process(stream.span) { event, row in
            switch event {
            case .header:
                return frameHeader(&frames, frameReader)
            case .row(let index):
                frameRowAvailable(frameReader, index, row)
                return .proceed
            case .chunk:
                return .proceed
            }
        }
        switch result {
        case .failed:
            return false
        case .complete:
            // The frame stream's end callback.
            if !paintFrame(&frames) {
                frameFailedImage = true
                return false
            }
            return true
        case .needMoreData, .paused:
            return true
        }
    }

    /// processingStart: false when the frame's stream fails.
    func processingStart(_ frames: inout ImageDecoderFrameCache, _ chunk: [UInt8]) -> Bool {
        if !hasInfo {
            return true
        }
        totalFrames += 1
        frameReader = PNGImageReader(ignoresCRC: true)
        frameStream = []

        // Copy the frame width/height from the fcTL chunk into IHDR chunk data.
        var header: [UInt8] = [137, 80, 78, 71, 13, 10, 26, 10]
        var ihdr = dataIHDR
        if ihdr.count == 21 {
            for index in 0..<8 {
                ihdr[8 + index] = chunk[4 + index]
            }
        }
        header += ihdr + [0, 0, 0, 0]
        var gAMA = Self.chunkHeader(4, [0x67, 0x41, 0x4D, 0x41]) // "gAMA"
        Self.append32(&gAMA, gamma)
        header += gAMA + [0, 0, 0, 0]
        if !dataPLTE.isEmpty {
            header += dataPLTE + [0, 0, 0, 0]
        }
        if !datatRNS.isEmpty {
            header += datatRNS + [0, 0, 0, 0]
        }
        return feedFrameStream(&frames, header)
    }

    func processingFinish(_ frames: inout ImageDecoderFrameCache) -> PNGFrameFinish {
        if !hasInfo {
            return .finished
        }
        if totalFrames > 0 {
            let iend: [UInt8] = [0, 0, 0, 0, 73, 69, 78, 68, 174, 66, 96, 130]
            if !feedFrameStream(&frames, iend) {
                return frameFailedImage ? .failedImage : .failedFrame
            }
            frameReader = nil
            frameStream = []
        }
        frameComplete(&frames)
        return .finished
    }

    func frameComplete(_ frames: inout ImageDecoderFrameCache) {
        if frameIsHidden || currentFrame >= frameCount {
            return
        }
        precondition(currentFrame < frames.frameCount())
        frames.setDecodingStatus(currentFrame, .complete)
        currentFrame += 1
    }

    /// frameHeader: the frame's own transforms and gamma.
    func frameHeader(_ frames: inout ImageDecoderFrameCache, _ frameReader: PNGImageReader) -> PNGImageReaderReply {
        var gammaTables: (screen: Int, file: Int)?
        if let storedGamma = frameReader.fileGamma {
            // png_set_gamma(defaultGamma, gamma): a gamma that is not positive is an error.
            let file = Self.fixedGamma(Double(storedGamma) * 0.00001)
            if file <= 0 {
                return .fail
            }
            let screen = Self.fixedGamma(Self.defaultGamma)
            let supported = { (gamma: Int) in gamma >= Self.libraryGammaMinimum && gamma <= Self.libraryGammaMaximum }
            if supported(file) && supported(screen) {
                gammaTables = (screen: screen, file: file)
            }
        }
        frameReader.startRows(gamma: gammaTables)
        if !beginFrame(&frames) {
            frameFailedImage = true
            return .fail
        }
        return .proceed
    }

    func ensureInterlaceBuffer(_ frames: borrowing ImageDecoderFrameCache) {
        if interlaceBuffer.isEmpty {
            let size = PixelSize(frames.size)
            interlaceBuffer = [UInt8](repeating: 0, count: (hasAlpha ? 4 : 3) * Int(size.width) * Int(size.height))
        }
    }

    /// beginFrame: false when the image fails.
    func beginFrame(_ frames: inout ImageDecoderFrameCache) -> Bool {
        guard let hasBuffer = prepareFrameBuffer(&frames) else {
            return false
        }
        if !hasBuffer {
            return true
        }
        ensureInterlaceBuffer(frames)

        // The interlace buffer outlives each frame, so anything this frame does not deliver still holds
        // the pixels of the frame before it, which paintFrame() would paint as this frame's own.
        let size = PixelSize(frames.size)
        let channels = hasAlpha ? 4 : 3
        let stride = channels * Int(size.width)
        let rowBytes = channels * min(frameWidth, Int(size.width))
        // Written through a local's span.
        var buffer: [UInt8] = []
        swap(&buffer, &interlaceBuffer)
        do {
            var pixels = buffer.mutableSpan
            for y in 0..<min(frameHeight, Int(size.height)) {
                for index in (y * stride)..<(y * stride + rowBytes) {
                    pixels[index] = 0
                }
            }
        }
        interlaceBuffer = buffer

        // initFrameBuffer() starts a frame from the one before it, which frame 0 does not have: a
        // hidden default image leaves the first animation frame at 0.
        if currentFrame != 0 {
            return initFrameBuffer(&frames, currentFrame)
        }
        updateFrameRect(&frames, currentFrame)
        return true
    }

    /// frameRowAvailable: the frame's rows are combined at the canvas's stride
    /// and painted at the frame's offset once its stream ends.
    func frameRowAvailable(_ frameReader: PNGImageReader, _ rowIndex: Int, _ row: Span<UInt8>) {
        guard let header = frameReader.header, let canvas = reader?.header, !interlaceBuffer.isEmpty else {
            return
        }
        // Nothing to do if the row is unchanged, or the row is outside the image bounds: libpng may
        // send extra rows, ignore them to make our lives easier.
        if rowIndex >= canvas.height {
            return
        }
        let channels = hasAlpha ? 4 : 3
        let canvasWidthInPixels = canvas.width
        let rowStart = rowIndex * channels * canvasWidthInPixels
        let pass = frameReader.transformedRowPass
        let increment = header.interlaced && pass < 6 ? PNGAdam7.increment[pass] : 1
        let start = header.interlaced && pass < 6 ? PNGAdam7.start[pass] : 0
        var buffer: [UInt8] = []
        swap(&buffer, &interlaceBuffer)
        do {
            var destination = buffer.mutableSpan
            Self.combineRow(
                row,
                into: &destination,
                at: rowStart,
                width: header.width,
                channels: channels,
                increment: increment,
                start: start
            )
        }
        interlaceBuffer = buffer
    }

    /// initFrameBuffer: false when the image fails.
    func initFrameBuffer(_ frames: inout ImageDecoderFrameCache, _ index: Int) -> Bool {
        if index >= frameCount {
            return true
        }
        let size = PixelSize(frames.size)

        // The starting state for this frame depends on the previous frame's
        // disposal method.
        //
        // Frames that use the DisposalMethod::RestoreToPrevious method are effectively
        // no-ops in terms of changing the starting state of a frame compared to
        // the starting state of the previous frame, so skip over them.  (If the
        // first frame specifies this method, it will get treated like
        // DisposeOverwriteBgcolor below and reset to a completely empty image.)
        var previousIndex = index - 1
        var previousInfo = frames.frameInfo(previousIndex)
        while previousIndex != 0 && previousInfo.disposalMethod == .restoreToPrevious {
            previousIndex -= 1
            previousInfo = frames.frameInfo(previousIndex)
        }

        if !previousInfo.hasBackingStore {
            return false
        }

        if previousInfo.disposalMethod == .doNotDispose {
            // Preserve the last frame as the starting state for this frame.
            if !frames.initializeFromFrame(index, previousIndex) {
                return false
            }
        } else {
            // We want to clear the previous frame to transparent, without
            // affecting pixels in the image outside of the frame.
            let previousRect = previousInfo.rect
            if previousIndex == 0 || previousRect.contains(PixelRect(size: size)) {
                // Clearing the first frame, or a frame the size of the whole
                // image, results in a completely empty image.
                let storeSize = frames.frameInfo(index).storeSize
                frames.withPixels(index) { pixels in
                    ImageBackingStorePixels.fill(&pixels, size: storeSize, PixelRect(size: storeSize), with: 0)
                }
                frames.setHasAlpha(index, true)
            } else {
                // Copy the whole previous buffer, then clear just its frame.
                if !frames.initializeFromFrame(index, previousIndex) {
                    return false
                }
                let storeSize = frames.frameInfo(index).storeSize
                frames.withPixels(index) { pixels in
                    ImageBackingStorePixels.fill(&pixels, size: storeSize, previousRect, with: 0)
                }
                frames.setHasAlpha(index, true)
            }
        }

        updateFrameRect(&frames, index)
        return true
    }

    func updateFrameRect(_ frames: inout ImageDecoderFrameCache, _ index: Int) {
        // Painting walks this rect with no further bounds check. readChunks() rejects an fcTL that
        // reaches past the canvas, in arithmetic wide enough not to wrap.
        let rect = PixelRect(x: Int32(xOffset), y: Int32(yOffset), width: Int32(frameWidth), height: Int32(frameHeight))
        frames.setFrameRect(index, rect.imageDecoderRect)
    }

    /// paintFrame: false when the image fails.
    func paintFrame(_ frames: inout ImageDecoderFrameCache) -> Bool {
        guard let hasBuffer = prepareFrameBuffer(&frames) else {
            return false
        }
        if !hasBuffer || interlaceBuffer.isEmpty {
            return true
        }
        let index = currentFrame
        let info = frames.frameInfo(index)
        // beginFrame() gave this frame the rect its fcTL asked for, and nothing writes those fields
        // again until the next fcTL, which paints this frame before it reads them.
        let rect = info.rect
        let size = PixelSize(frames.size)

        let hasAlpha = hasAlpha
        if blend != 0 && !hasAlpha {
            blend = 0
        }
        let blend = blend != 0
        let channels = hasAlpha ? 4 : 3
        let canvasWidth = Int(size.width)
        let premultiplyAlpha = frames.premultiplyAlpha
        let interlaceBuffer = interlaceBuffer
        let nonTrivialAlpha: Bool = frames.withPixels(index) { pixels in
            var nonTrivialAlpha = false
            var rowStart = 0
            for y in Int(rect.y)..<Int(rect.maxY) {
                let destinationStart = y * canvasWidth + Int(rect.x)
                for x in 0..<Int(rect.width) {
                    let offset = rowStart + x * channels
                    let red = interlaceBuffer[offset]
                    let green = interlaceBuffer[offset + 1]
                    let blue = interlaceBuffer[offset + 2]
                    let alpha = hasAlpha ? interlaceBuffer[offset + 3] : 255
                    nonTrivialAlpha = nonTrivialAlpha || alpha < 255
                    if blend {
                        pixels[destinationStart + x] = ImageBackingStorePixels.blendedPixelValue(
                            pixels[destinationStart + x],
                            premultiplyAlpha: premultiplyAlpha,
                            r: red,
                            g: green,
                            b: blue,
                            a: alpha
                        )
                    } else {
                        pixels[destinationStart + x] = ImageBackingStorePixels.pixelValue(
                            premultiplyAlpha: premultiplyAlpha,
                            r: red,
                            g: green,
                            b: blue,
                            a: alpha
                        )
                    }
                }
                #if USE_LCMS
                var destinationRow = pixels._mutatingExtracting(destinationStart..<(destinationStart + Int(rect.width)))
                iccTransform?.transform(&destinationRow)
                #endif
                rowStart += channels * canvasWidth
            }
            return nonTrivialAlpha
        }

        if !nonTrivialAlpha {
            if rect.contains(PixelRect(size: size)) {
                frames.setHasAlpha(index, false)
            }
            // Frame 0 has no previous frame whose disposal could have left the rest of the canvas opaque.
            else if index != 0 {
                var previousIndex = index - 1
                var previousInfo = frames.frameInfo(previousIndex)
                while previousIndex != 0 && previousInfo.disposalMethod == .restoreToPrevious {
                    previousIndex -= 1
                    previousInfo = frames.frameInfo(previousIndex)
                }
                if previousIndex != 0 && previousInfo.hasBackingStore {
                    // hasAlpha() is true for a frame with no backing store, and this one has one.
                    if previousInfo.disposalMethod == .restoreToBackground && !previousInfo.hasAlpha
                        && rect.contains(previousInfo.rect)
                    {
                        frames.setHasAlpha(index, false)
                    }
                }
            }
        } else if !blend && !frames.frameHasAlpha(index) {
            frames.setHasAlpha(index, nonTrivialAlpha)
        }
        return true
    }

    /// clearDecodedPixelDataIfNeeded, with indices instead of iterators.
    func clearDecodedPixelDataIfNeeded(_ frames: inout ImageDecoderFrameCache, _ clearBeforeFrame: Int) {
        let count = frames.frameCount()
        if count == 0 {
            return
        }
        // See GIFImageDecoder for full explanation.
        let end = min(clearBeforeFrame, count - 1)
        var i = end
        while i != 0 {
            let info = frames.frameInfo(i)
            if info.status != .invalid && info.disposalMethod != .restoreToPrevious {
                break
            }
            if info.status == .complete && i != end {
                frames.clear(i)
            }
            i -= 1
        }
        // Now |i| holds the last frame we need to preserve; clear prior frames.
        for j in 0..<i where frames.frameStatus(j) == .invalid {
            frames.clear(j)
        }
    }
}
