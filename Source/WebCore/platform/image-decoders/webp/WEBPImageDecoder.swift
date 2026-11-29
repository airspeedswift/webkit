// Copyright (C) 2010 Google Inc. All rights reserved.
//
// Redistribution and use in source and binary forms, with or without
// modification, are permitted provided that the following conditions
// are met:
//
// 1.  Redistributions of source code must retain the above copyright
//     notice, this list of conditions and the following disclaimer.
// 2.  Redistributions in binary form must reproduce the above copyright
//     notice, this list of conditions and the following disclaimer in the
//     documentation and/or other materials provided with the distribution.
// 3.  Neither the name of Apple Inc. ("Apple") nor the names of
//     its contributors may be used to endorse or promote products derived
//     from this software without specific prior written permission.
//
// THIS SOFTWARE IS PROVIDED BY APPLE AND ITS CONTRIBUTORS "AS IS" AND ANY
// EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE IMPLIED
// WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR PURPOSE ARE
// DISCLAIMED. IN NO EVENT SHALL APPLE OR ITS CONTRIBUTORS BE LIABLE FOR ANY
// DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES
// (INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES;
// LOSS OF USE, DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND
// ON ANY THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT
// (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE OF
// THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.

internal import WebCoreImageCodecLibraries
internal import WebCore_Private.ImageDecoderSwiftTypes

// MARK: - The decoder's state

/// WEBPImageDecoder's members other than the frame cache.
///
/// Reached only from ImageDecoderCore, with its lock held. Each call demuxes
/// the data received so far, and each frame is decoded by an incremental
/// decoder of its own.
final class WEBPImageDecoderState {
    private static let repetitionCountOnce: Int32 = 1 // WebCore::RepetitionCountOnce
    private static let repetitionCountInfinite: Int32 = -1 // WebCore::RepetitionCountInfinite
    private static let webpHeaderSize = 30 // RIFF_HEADER_SIZE + CHUNK_HEADER_SIZE + VP8_FRAME_HEADER_SIZE

    private var repetitionCount: Int32 = 0
    private(set) var frameCount = 0
    private var headerParsed = false
    /// The data received so far: the demuxer and the frame decoders keep their
    /// own input, as the WebP layer does.
    private var input: [UInt8] = []

    private func parseHeader(_ frames: inout ImageDecoderFrameCache, _ data: [UInt8]) {
        if headerParsed {
            return
        }

        headerParsed = true

        if data.count < Self.webpHeaderSize {
            return // Await VP8X header so WebPDemuxPartial succeeds.
        }

        guard let demuxer = WebPDemuxer(partialData: data) else {
            frames.setFailed()
            return
        }

        frameCount = demuxer.frameCount
        if frameCount == 0 {
            return // Wait until the encoded image frame data arrives.
        }

        let size = WebCore.ImageDecoderSize(
            width: Int32(truncatingIfNeeded: demuxer.canvasWidth),
            height: Int32(truncatingIfNeeded: demuxer.canvasHeight)
        )
        if !frames.isSizeAvailable() && !frames.setSize(size) {
            return
        }

        if !demuxer.hasAnimation {
            repetitionCount = repetitionCountNone
        } else {
            // Since we have parsed at least one frame, even if partially,
            // the global animation (ANIM) properties have been read since
            // an ANIM chunk must precede the ANMF frame chunks.
            repetitionCount = Int32(truncatingIfNeeded: demuxer.loopCount)
            assert(repetitionCount == repetitionCount & 0xffff) // Loop count is always <= 16 bits.
            if repetitionCount == 0 {
                repetitionCount = Self.repetitionCountInfinite
            }
        }
    }

    private func findFirstRequiredFrameToDecode(
        _ frames: borrowing ImageDecoderFrameCache,
        _ frameIndex: Int,
        _ demuxer: borrowing WebPDemuxer
    ) -> Int {
        // The first frame doesn't depend on any other.
        if frameIndex == 0 {
            return 0
        }

        // Go backwards and find the first complete frame.
        var firstIncompleteFrame = frameIndex
        while firstIncompleteFrame > 0 && !frames.isFrameComplete(firstIncompleteFrame - 1) {
            firstIncompleteFrame -= 1
        }

        // Check if there are any independent frames between firstIncompleteFrame and frameIndex.
        let canvas = PixelRect(size: PixelSize(frames.size))
        for firstIndependentFrame in stride(from: frameIndex, to: firstIncompleteFrame, by: -1) {
            guard let webpFrame = demuxer.frame(at: firstIndependentFrame) else {
                continue
            }

            if !webpFrame.rect.contains(canvas) {
                continue
            }

            // This frame covers the whole area and doesn't have alpha, so it can be rendered without
            // dependencies.
            if !webpFrame.hasAlpha {
                return firstIndependentFrame
            }

            // This frame covers the whole area and its disposalMethod is RestoreToBackground, which means
            // that the next frame will be rendered on top of a transparent background, and can be decoded
            // without dependencies. This can only be checked for frames prior to frameIndex.
            if firstIndependentFrame < frameIndex
                && frames.frameInfo(firstIndependentFrame).disposalMethod == .restoreToBackground
            {
                return firstIndependentFrame + 1
            }
        }

        return firstIncompleteFrame
    }

    private func decode(_ frames: inout ImageDecoderFrameCache, _ data: [UInt8], _ frameIndex: Int, allDataReceived: Bool) {
        if frames.failed() {
            return
        }

        // This can be executed both in the main thread (when not using async decoding) or in the decoding thread.
        // When executed in the decoding thread, a call to setData() from the main thread may change the data
        // the WebPDemuxer is using, leaving it in an inconsistent state, so we need to protect the data.
        guard let demuxer = WebPDemuxer(partialData: data) else {
            frames.setFailed()
            return
        }

        frames.setFrameCount(frameCount)

        // It is a fatal error if all data is received and we have decoded all frames available but the file is truncated.
        if frameIndex >= frames.frameCount() - 1 && allDataReceived && demuxer.state != .done {
            frames.setFailed()
            return
        }

        for index in findFirstRequiredFrameToDecode(frames, frameIndex, demuxer)...frameIndex {
            decodeFrame(&frames, index, demuxer)
        }
    }

    private func decodeFrame(_ frames: inout ImageDecoderFrameCache, _ frameIndex: Int, _ demuxer: borrowing WebPDemuxer) {
        if frames.failed() {
            return
        }

        guard let webpFrame = demuxer.frame(at: frameIndex) else {
            return
        }

        // Seconds::fromMilliseconds.
        frames.setDuration(frameIndex, seconds: Double(webpFrame.durationInMilliseconds) / 1000)
        frames.setDisposalMethod(frameIndex, webpFrame.disposesToBackground ? .restoreToBackground : .doNotDispose)
        assert(!frames.isFrameComplete(frameIndex))

        if frames.frameStatus(frameIndex) == .invalid && !initFrameBuffer(&frames, frameIndex, webpFrame) {
            frames.setFailed()
            return
        }

        guard var decoder = WebPIncrementalDecoder(frame: webpFrame) else {
            frames.setFailed()
            return
        }

        switch decoder.update() {
        case .complete:
            applyPostProcessing(&frames, frameIndex, decoder, blend: webpFrame.blends)
            frames.setDecodingStatus(frameIndex, .complete)
        case .suspended where !frames.isAllDataReceived():
            applyPostProcessing(&frames, frameIndex, decoder, blend: webpFrame.blends)
            frames.setDecodingStatus(frameIndex, .partial)
        case .suspended, .failed:
            frames.setFailed()
        }
    }

    private func initFrameBuffer(_ frames: inout ImageDecoderFrameCache, _ frameIndex: Int, _ webpFrame: WebPDemuxer.Frame) -> Bool {
        if frameIndex >= frameCount {
            return false
        }

        // Initialize the frame rect in our buffer.
        let size = frames.size

        // Make sure the frameRect doesn't extend outside the buffer.
        let frameRect = webpFrame.rect.intersection(PixelRect(size: PixelSize(size)))

        if frameIndex == 0 || !frames.frameHasBackingStore(frameIndex - 1) {
            // This frame doesn't rely on any previous data.
            if !frames.initialize(frameIndex, size) {
                return false
            }
        } else {
            let previousFrame = frames.frameInfo(frameIndex - 1)
            assert(previousFrame.status == .complete)

            // Preserve the last frame as the starting state for this frame.
            if !frames.initializeFromFrame(frameIndex, frameIndex - 1) {
                return false
            }

            if previousFrame.disposalMethod == .restoreToBackground {
                // We want to clear the previous frame to transparent, without
                // affecting pixels in the image outside of the frame.
                frames.withPixels(frameIndex) { pixels in
                    ImageBackingStorePixels.fill(&pixels, size: previousFrame.storeSize, previousFrame.rect, with: 0)
                }
            }
        }

        frames.setHasAlpha(frameIndex, webpFrame.hasAlpha)
        frames.setFrameRect(frameIndex, frameRect.imageDecoderRect)

        return true
    }

    private func applyPostProcessing(
        _ frames: inout ImageDecoderFrameCache,
        _ frameIndex: Int,
        _ decoder: borrowing WebPIncrementalDecoder,
        blend: Bool
    ) {
        let frame = frames.frameInfo(frameIndex)
        let frameRect = frame.rect
        let premultiplyAlpha = frames.premultiplyAlpha
        // See also https://bugs.webkit.org/show_bug.cgi?id=74062
        _ = decoder.withDecodedRows { rows, decodedWidth, decodedRows, stride in
            let copyWidth = min(decodedWidth, Int(frameRect.width))
            let copyRows = min(decodedRows, Int(frameRect.height))
            guard copyWidth > 0, copyRows > 0 else {
                return
            }

            frames.withPixels(frameIndex) { pixels in
                for y in 0..<copyRows {
                    let canvasY = frameRect.y + Int32(y)
                    let destinationRow = ImageBackingStorePixels.pixelIndex(x: frameRect.x, y: canvasY, size: frame.storeSize)
                    let source = y * stride
                    Self.postProcessRow(
                        rows.extracting(source..<(source + 4 * copyWidth)),
                        into: &pixels,
                        at: destinationRow,
                        width: copyWidth,
                        blend: blend,
                        premultiplyAlpha: premultiplyAlpha
                    )
                }
            }
        }
    }

    /// One row of applyPostProcessing: `width` RGBA pixels of `row` written (or blended, with `blend`) into `pixels` from
    /// index `start`.
    ///
    /// Four pixels at a time when each stores as its plain ARGB word, which is every pixel without
    /// `blend` and `premultiplyAlpha`, and every pixel of opaque alpha; the other pixels take `pixelValue` and
    /// `blendedPixelValue` one by one.
    static func postProcessRow(
        _ row: Span<UInt8>,
        into pixels: inout MutableSpan<UInt32>,
        at start: Int,
        width: Int,
        blend: Bool,
        premultiplyAlpha: Bool
    ) {
        let alwaysPlain = !blend && !premultiplyAlpha
        let bytes = row.bytes
        var destinationBytes = pixels.mutableBytes
        var x = 0
        while x < width {
            if x + 4 <= width {
                // Words of R, G, B, A in memory order: A << 24 | B << 16 | G << 8 | R.
                let raw = bytes.load(fromByteOffset: 4 * x, as: SIMD4<UInt32>.self)
                let words = SIMD4<UInt32>(
                    UInt32(littleEndian: raw[0]),
                    UInt32(littleEndian: raw[1]),
                    UInt32(littleEndian: raw[2]),
                    UInt32(littleEndian: raw[3])
                )
                if alwaysPlain || all((words &>> 24) .== 255) {
                    let packed = (words & 0xFF00_FF00) | ((words & 0xFF) &<< 16) | ((words &>> 16) & 0xFF)
                    destinationBytes.storeBytes(of: packed, toByteOffset: 4 * (start + x), as: SIMD4<UInt32>.self)
                    x += 4
                    continue
                }
            }
            let source = 4 * x
            let r = row[source]
            let g = row[source + 1]
            let b = row[source + 2]
            let a = row[source + 3]
            let destination = 4 * (start + x)
            if blend && a < 255 {
                let value = ImageBackingStorePixels.blendedPixelValue(
                    destinationBytes.load(fromByteOffset: destination, as: UInt32.self),
                    premultiplyAlpha: premultiplyAlpha,
                    r: r,
                    g: g,
                    b: b,
                    a: a
                )
                destinationBytes.storeBytes(of: value, toByteOffset: destination, as: UInt32.self)
            } else {
                let value = ImageBackingStorePixels.pixelValue(
                    premultiplyAlpha: premultiplyAlpha,
                    r: r,
                    g: g,
                    b: b,
                    a: a
                )
                destinationBytes.storeBytes(of: value, toByteOffset: destination, as: UInt32.self)
            }
            x += 1
        }
    }
}

extension WebPDemuxer.Frame {
    fileprivate var rect: PixelRect {
        PixelRect(
            x: Int32(truncatingIfNeeded: x),
            y: Int32(truncatingIfNeeded: y),
            width: Int32(truncatingIfNeeded: width),
            height: Int32(truncatingIfNeeded: height)
        )
    }
}

// MARK: - ImageDecoderCore's calls

extension WEBPImageDecoderState {
    /// Called after the frame cache takes new data.
    func dataDidChange(_ frames: inout ImageDecoderFrameCache, _ data: Span<UInt8>) {
        // We need to ensure that the header is parsed everytime new data arrives, as the number
        // of frames may change until we have the complete data. If the size has not been obtained
        // yet, the call to DecoderState.setData() will call parseHeader() and set
        // headerParsed to true, so the call to parseHeader() at the end won't do anything. If the size
        // is available, then parseHeader() is only called once.
        input.takeImageDecoderEncodedData(data)
        parseHeader(&frames, input)
        headerParsed = false
    }

    func decodeSize(_ frames: inout ImageDecoderFrameCache, _ data: Span<UInt8>) {
        input.takeImageDecoderEncodedData(data)
        parseHeader(&frames, input)
    }

    func updatedRepetitionCount(_ frames: borrowing ImageDecoderFrameCache) -> Int32 {
        if frames.failed() {
            return Self.repetitionCountOnce
        }

        return repetitionCount != 0 ? repetitionCount : Self.repetitionCountInfinite
    }

    /// Whether frameBufferAtIndex returns a frame.
    func decodeFrame(_ frames: inout ImageDecoderFrameCache, _ data: Span<UInt8>, _ index: Int) -> Bool {
        if index >= frameCount {
            return false
        }

        // The size of the frame cache may be smaller than the index requested. This can happen
        // because new data may have arrived with a bigger frameCount, but decode() hasn't been called
        // yet, which is the one that resizes the cache.
        if frames.frameCount() > index && frames.isFrameComplete(index) {
            return true
        }

        input.takeImageDecoderEncodedData(data)
        decode(&frames, input, index, allDataReceived: frames.isAllDataReceived())

        // decode() leaves the cache untouched when it bails out early, and frameCount comes from a
        // demuxer that may since have rejected the file.
        return index < frames.frameCount()
    }

    func clearFrameBufferCache(_ frames: inout ImageDecoderFrameCache, _ clearBeforeFrame: Int) {
        if frames.frameCount() == 0 {
            return
        }

        // We don't want to delete the last frame in the cache, as is may be needed for
        // decoding when new data arrives. See GIFImageDecoder for the full explanation.
        let clearBeforeFrame = min(clearBeforeFrame, frames.frameCount() - 1)

        // Also from GIFImageDecoder: We need to preserve frames such that:
        //   * We don't clear |clearBeforeFrame|.
        //   * We don't clear the frame we're currently decoding.
        //   * We don't clear any frame from which a future initFrameBuffer() call will copy bitmap data.
        //
        // In WEBP every frame depends on the previous one or none. That means that frames after clearBeforeFrame
        // won't need any frame before them to render, so we can clear them all.
        var skipNextComplete = true
        for index in stride(from: clearBeforeFrame - 1, through: 0, by: -1) {
            if skipNextComplete && frames.isFrameComplete(index) {
                skipNextComplete = false
                continue
            }
            if frames.frameStatus(index) != .invalid {
                frames.clear(index)
            }
        }
    }
}
