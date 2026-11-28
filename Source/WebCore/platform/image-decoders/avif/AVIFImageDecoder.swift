// Copyright (C) 2021 Igalia S.L. All rights reserved.
// Copyright (C) 2022 Apple Inc. All rights reserved.
//
// Redistribution and use in source and binary forms, with or without
// modification, are permitted provided that the following conditions
// are met:
// 1. Redistributions of source code must retain the above copyright
//    notice, this list of conditions and the following disclaimer.
// 2. Redistributions in binary form must reproduce the above copyright
//    notice, this list of conditions and the following disclaimer in the
//    documentation and/or other materials provided with the distribution.
//
// THIS SOFTWARE IS PROVIDED BY APPLE INC. ``AS IS'' AND ANY
// EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE
// IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR
// PURPOSE ARE DISCLAIMED.  IN NO EVENT SHALL APPLE INC. OR
// CONTRIBUTORS BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL,
// EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT LIMITED TO,
// PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF USE, DATA, OR
// PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON ANY THEORY
// OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT
// (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE
// OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.

internal import WebCoreImageCodecLibraries
internal import WebCore_Private.ImageDecoderSwiftTypes

// This class decodes the AVIF image format.
final class AVIFImageDecoderState {
    private static let repetitionCountOnce: Int32 = 1 // WebCore::RepetitionCountOnce
    private static let repetitionCountInfinite: Int32 = -1 // WebCore::RepetitionCountInfinite

    /// AVIFImageReader.
    private struct Reader: ~Copyable {
        var decoder: AVIFDecoder
        var dataParsed = false

        mutating func parseHeader(
            _ frames: inout ImageDecoderFrameCache,
            _ data: [UInt8],
            allDataReceived: Bool
        ) -> Bool {
            if !decoder.parse(data) || !decoder.nextImage() {
                return allDataReceived ? frames.setFailed() : false
            }

            if !dataParsed && allDataReceived {
                dataParsed = true
            }

            guard let firstImageSize = decoder.imageSize else {
                return frames.setFailed()
            }
            return frames.setSize(
                WebCore.ImageDecoderSize(
                    width: Int32(truncatingIfNeeded: firstImageSize.width),
                    height: Int32(truncatingIfNeeded: firstImageSize.height)
                )
            )
        }

        mutating func decodeFrame(_ frameIndex: Int, _ frames: inout ImageDecoderFrameCache, _ data: [UInt8]) {
            if frames.failed() {
                return
            }

            if !dataParsed {
                if !decoder.parse(data) {
                    frames.setFailed()
                    return
                }

                if frames.isAllDataReceived() {
                    dataParsed = true
                }
            }

            if !decoder.nthImage(frameIndex) {
                frames.setFailed()
                return
            }

            let imageSize = frames.size

            guard let decodedSize = decoder.imageSize,
                Int32(truncatingIfNeeded: decodedSize.width) == imageSize.width,
                Int32(truncatingIfNeeded: decodedSize.height) == imageSize.height
            else {
                frames.setFailed()
                return
            }

            if frames.frameStatus(frameIndex) == .invalid && !frames.initialize(frameIndex, imageSize) {
                frames.setFailed()
                return
            }

            frames.setDecodingStatus(frameIndex, .partial)

            let premultiplyAlpha = frames.premultiplyAlpha
            let converted = frames.withPixels(frameIndex) { pixels in
                decoder.convertToBGRA8(premultiplyingAlpha: premultiplyAlpha, into: &pixels)
            }
            if !converted {
                frames.setFailed()
                return
            }

            // The pixels are BGRA, which has an alpha channel.
            frames.setHasAlpha(frameIndex, true)
            frames.setDuration(frameIndex, seconds: decoder.imageDuration)
            frames.setDecodingStatus(frameIndex, .complete)
        }
    }

    private var reader: Reader?
    /// The data received so far: the decoder keeps its own input, as the
    /// AVIF layer does.
    private var input: [UInt8] = []
    private(set) var frameCount = 0
    private var repetitionCount: Int32 = 0

    /// AVIFImageDecoder::repetitionCount.
    func repetitionCount(_ frames: borrowing ImageDecoderFrameCache) -> Int32 {
        if frames.failed() || frameCount <= 1 {
            return Self.repetitionCountOnce
        }

        return repetitionCount != 0 ? repetitionCount : Self.repetitionCountInfinite
    }

    /// tryDecodeSize.
    ///
    /// The reader is dropped whenever the decoder fails, as
    /// AVIFImageDecoder::setFailed drops it.
    func decodeSize(_ frames: inout ImageDecoderFrameCache, _ data: Span<UInt8>, allDataReceived: Bool) {
        if input.isEmpty {
            // The first copy of the data: one allocation of its size, not an append that grows an empty array.
            input.reserveCapacity(data.count)
        }
        input.takeImageDecoderEncodedData(data)
        var reader: Reader
        if let existingReader = self.reader.take() {
            reader = existingReader
        } else {
            guard let decoder = AVIFDecoder() else {
                frames.setFailed()
                return
            }
            reader = Reader(decoder: decoder)
        }

        let sizeAvailable = reader.parseHeader(&frames, input, allDataReceived: allDataReceived)
        let imageCount = reader.decoder.imageCount
        if frames.failed() {
            return
        }
        self.reader = consume reader

        if !sizeAvailable {
            return
        }

        frameCount = imageCount

        repetitionCount = frameCount > 1 ? Self.repetitionCountInfinite : repetitionCountNone
    }

    /// Whether frameBufferAtIndex returns a frame.
    func decodeFrame(_ frames: inout ImageDecoderFrameCache, _ data: Span<UInt8>, _ index: Int) -> Bool {
        let imageCount = frameCount
        if index >= imageCount {
            return false
        }
        input.takeImageDecoderEncodedData(data)

        if frames.frameCount() > index && frames.isFrameComplete(index) {
            return true
        }

        if imageCount != 0 && frames.frameCount() != imageCount {
            frames.setFrameCount(imageCount)
        }

        // first <= index: a plain counted loop, not a ClosedRange (whose index type is not specialised here).
        var frameIndex = findFirstRequiredFrameToDecode(frames, index)
        while frameIndex <= index {
            if !frames.isFrameComplete(frameIndex) {
                decode(&frames, input, frameIndex, allDataReceived: frames.isAllDataReceived())
            }
            frameIndex += 1
        }

        return true
    }

    private func findFirstRequiredFrameToDecode(_ frames: borrowing ImageDecoderFrameCache, _ frameIndex: Int) -> Int {
        // The first frame doesn't depend on any other.
        if frameIndex == 0 {
            return 0
        }

        var firstIncompleteFrame = frameIndex
        while firstIncompleteFrame > 0 {
            if frames.isFrameComplete(firstIncompleteFrame - 1) {
                break
            }
            firstIncompleteFrame -= 1
        }

        return firstIncompleteFrame
    }

    private func isComplete(_ frames: borrowing ImageDecoderFrameCache) -> Bool {
        if frames.frameCount() == 0 {
            return false
        }

        for frameIndex in 0..<frames.frameCount() where !frames.isFrameComplete(frameIndex) {
            return false
        }
        return true
    }

    private func decode(
        _ frames: inout ImageDecoderFrameCache,
        _ data: [UInt8],
        _ frameIndex: Int,
        allDataReceived: Bool
    ) {
        if frames.failed() {
            return
        }

        guard var reader = self.reader.take() else {
            return
        }
        reader.decodeFrame(frameIndex, &frames, data)
        if frames.failed() {
            return
        }

        if allDataReceived && frames.frameCount() != 0 && isComplete(frames) {
            return
        }
        self.reader = consume reader
    }
}
