// Copyright (C) 2021 Sony Interactive Entertainment Inc.
// Copyright (C) 2023 Apple Inc. All rights reserved.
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
// THIS SOFTWARE IS PROVIDED BY APPLE COMPUTER, INC. ``AS IS'' AND ANY
// EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE
// IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR
// PURPOSE ARE DISCLAIMED.  IN NO EVENT SHALL APPLE COMPUTER, INC. OR
// CONTRIBUTORS BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL,
// EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT LIMITED TO,
// PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF USE, DATA, OR
// PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON ANY THEORY
// OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT
// (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE
// OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.

#if USE_JPEGXL

internal import WebCoreImageCodecLibraries
internal import WebCore_Private.ImageDecoderSwiftTypes

// MARK: - The decoder's state

// This class decodes the JPEG XL image format.
// Its frame cache is ImageDecoderCore's, which calls it with its lock held.
final class JPEGXLImageDecoderState {
    private enum Query {
        // This query is used for tryDecodeSize().
        case size
        // We define a query for frame count because JPEG XL doesn't have frame count information in its code stream
        // so we need to scan the code stream to get the frame count for animated JPEG XL.
        // JPEG XL container can have frame count metadata but currently libjxl doesn't support it.
        case frameCount
        // Query to decode a single frame.
        case decodedImage
    }

    #if USE_LCMS
    private static let eventsWanted: JXLDecoder.Events = [.basicInfo, .frame, .fullImage, .colorEncoding]
    #else
    private static let eventsWanted: JXLDecoder.Events = [.basicInfo, .frame, .fullImage]
    #endif

    private static let repetitionCountInfinite: Int32 = -1 // WebCore::RepetitionCountInfinite

    private var decoder: JXLDecoder?
    private var readOffset = 0
    private var basicInfo: JXLDecoder.BasicInfo?

    private var lastQuery = Query.size
    private var frameCount = 1
    private var currentFrame = 0

    /// If this is true, we know we don't need to update frameCount.
    private var isLastFrameHeaderReceived = false

    #if USE_LCMS
    private var colorTransform: ColorTransform?
    #endif
    private let ignoreGammaAndColorProfile: Bool

    init(ignoreGammaAndColorProfile: Bool) {
        self.ignoreGammaAndColorProfile = ignoreGammaAndColorProfile
    }

    private var hasAlpha: Bool {
        guard let basicInfo else {
            return false
        }
        return basicInfo.alphaBits > 0
    }

    private var hasAnimation: Bool {
        basicInfo?.hasAnimation ?? false
    }

    private func clear() {
        decoder = nil
        #if USE_LCMS
        colorTransform = nil
        #endif
    }

    @discardableResult
    private func setFailed(_ frames: inout ImageDecoderFrameCache) -> Bool {
        clear()
        return frames.setFailed()
    }

    // MARK: - The queries

    /// tryDecodeSize.
    func decodeSize(_ frames: inout ImageDecoderFrameCache, _ data: [UInt8], allDataReceived: Bool) {
        if basicInfo != nil {
            return
        }
        decode(&frames, data, .size, frameIndex: 0, allDataReceived: allDataReceived)
    }

    /// decodeIfNeededAndGetFrameCount.
    func decodeFrameCount(_ frames: inout ImageDecoderFrameCache, _ data: [UInt8]) -> Int {
        if !hasAnimation {
            return 1
        }

        if !isLastFrameHeaderReceived {
            updateFrameCount(&frames, data)
        }

        return frameCount
    }

    var repetitionCount: Int32 {
        guard let basicInfo, basicInfo.hasAnimation else {
            return repetitionCountNone
        }
        if basicInfo.loopCount == 0 {
            // If num_loops is zero, repeat infinitely.
            return Self.repetitionCountInfinite
        }
        return Int32(truncatingIfNeeded: basicInfo.loopCount)
    }

    /// frameBufferAtIndex, and the backing store createFrameImageAtIndex makes
    /// its image from: nil for an invalid frame or one with no backing store.
    func frameBackingStore(
        _ frames: inout ImageDecoderFrameCache,
        _ data: [UInt8],
        _ index: Int
    ) -> WebCore.ImageBackingStore? {
        if frames.encodedDataStatus < DecoderStatus.sizeAvailable {
            return nil
        }

        var index = index
        if index >= decodeFrameCount(&frames, data) {
            index = decodeFrameCount(&frames, data) - 1
        }

        if frames.frameCount() == 0 {
            frames.setFrameCount(1)
        }

        guard index < frames.frameCount() else {
            return nil
        }
        if !frames.isFrameComplete(index) {
            decode(&frames, data, .decodedImage, frameIndex: index, allDataReceived: frames.isAllDataReceived())
        }
        guard index < frames.frameCount(), frames.frameStatus(index) != .invalid else {
            return nil
        }
        return frames.frameBackingStore(index)
    }

    /// clearDecodedPixelDataIfNeeded.
    func clearFrameBufferCache(_ frames: inout ImageDecoderFrameCache, _ clearBeforeFrame: Int) {
        if frames.frameCount() == 0 {
            return
        }

        // Unlike the png and gif cases, we can always try to clear frames before "clearBeforeFrame" because
        // the dependenciy to the previous frame is handled by libjxl.
        for index in 0..<min(clearBeforeFrame, frames.frameCount()) {
            // If the frame is partial, we're still on the way to decode the frame and it's likely
            // we continue the decode, so we don't clear the frame.
            if frames.frameStatus(index) == .partial {
                continue
            }

            frames.clear(index)
        }
    }

    // MARK: - Decoding

    private func ensureDecoderInitialized(_ frames: inout ImageDecoderFrameCache) {
        if frames.failed() {
            return
        }

        if decoder != nil {
            return
        }

        guard var newDecoder = JXLDecoder(), newDecoder.subscribe(to: Self.eventsWanted) else {
            setFailed(&frames)
            return
        }
        decoder = consume newDecoder

        readOffset = 0
        currentFrame = 0
        lastQuery = .size
    }

    private func shouldRewind(_ query: Query, frameIndex: Int) -> Bool {
        switch lastQuery {
        case .frameCount:
            // If the current query is not FrameCount, we've completed the previous FrameCount query
            // and the decoder has reached the EOF, so we need to rewind the decoder for the new query.
            // Otherwise we continue the FrameCount query, so we must not rewind the decoder.
            return query != .frameCount
        case .size:
            // The decoder is at the stream header and doesn't need rewind.
            return false
        case .decodedImage:
            if query != .decodedImage {
                return true
            }

            // There's two cases where we don't need to rewind:
            //   1. Previous decoding was interrupted with JXL_DEC_NEED_MORE_INPUT
            //      and trying to continue decoding the same frame.
            //   2. Previous decoding was completed (m_currentFrame was incremented) and starting a new frame.
            // In both cases frameIndex is equal to m_currentFrame.
            return frameIndex != currentFrame
        }
    }

    private func rewind(_ decoder: inout JXLDecoder) {
        decoder.rewind()
        _ = decoder.subscribe(to: Self.eventsWanted)
        readOffset = 0
        currentFrame = 0
    }

    private func updateFrameCount(_ frames: inout ImageDecoderFrameCache, _ data: [UInt8]) {
        if frames.failed() {
            return
        }

        decode(&frames, data, .frameCount, frameIndex: 0, allDataReceived: frames.isAllDataReceived())

        if frameCount != frames.frameCount() {
            frames.setFrameCount(frameCount)
        }
    }

    private func decode(
        _ frames: inout ImageDecoderFrameCache,
        _ data: [UInt8],
        _ query: Query,
        frameIndex: Int,
        allDataReceived: Bool
    ) {
        ensureDecoderInitialized(&frames)

        if frames.failed() {
            return
        }
        guard var decoder = decoder.take() else {
            return
        }

        if shouldRewind(query, frameIndex: frameIndex) {
            rewind(&decoder)
            // We care about the frameIndex only if the query is Query::DecodedImage.
            if query == .decodedImage && frameIndex != 0 {
                decoder.skipFrames(frameIndex)
                currentFrame = frameIndex
            }
        }

        lastQuery = query

        guard
            let input = decoder.withInput(
                data.span.extracting(droppingFirst: readOffset),
                { decoder in processInput(&decoder, &frames, query) }
            )
        else {
            setFailed(&frames)
            return
        }

        let status = input.result
        // We set the status as failed if the decoder reports an error or requires more data while all data has been received.
        if status == .error || (allDataReceived && status == .needMoreInput) {
            setFailed(&frames)
            return
        }

        if query == .decodedImage && status == .fullImage && isLastFrameHeaderReceived && currentFrame == frameCount {
            // We free the decoder and LCMS data when the last frame is decoded.
            clear()
            return
        }

        readOffset = data.count - input.unconsumedByteCount
        self.decoder = consume decoder
    }

    private func processInput(
        _ decoder: inout JXLDecoder,
        _ frames: inout ImageDecoderFrameCache,
        _ query: Query
    ) -> JXLDecoder.Status {
        while true {
            let status = decoder.processInput { x, y, pixels in
                imageOut(&frames, x: x, y: y, pixels)
            }

            // Return JXL_DEC_ERROR when we've reached EOF without receiving a frame marked as "is_last".
            if status == .success && !isLastFrameHeaderReceived {
                return .error
            }

            switch status {
            case .error, .success, .needMoreInput:
                // JXL_DEC_ERROR and JXL_DEC_SUCCESS are terminal states. We also exit from the loop if more data is needed.
                return status
            case .basicInfo:
                if basicInfo == nil {
                    guard let info = decoder.basicInfo else {
                        return .error
                    }
                    basicInfo = info
                }

                if query == .size {
                    // setSize() must be called only if the query is Query::Size,
                    // otherwise this would roll back the encoded data status from completed.
                    guard let basicInfo, frames.setSize(basicInfo.imageDecoderSize) else {
                        return .error
                    }
                    return status
                }
            case .colorEncoding:
                #if USE_LCMS
                if !ignoreGammaAndColorProfile {
                    prepareColorTransform(decoder)
                }
                #endif
            case .frame:
                guard startFrame(&decoder, &frames, query) else {
                    return .error
                }
            case .fullImage:
                if currentFrame < frames.frameCount() && frames.frameStatus(currentFrame) != .invalid {
                    frames.setDecodingStatus(currentFrame, .complete)
                }

                currentFrame += 1
                if query == .decodedImage {
                    return .fullImage
                }
            case .other:
                break
            }
        }
    }

    /// The JXL_DEC_FRAME event: counts the frame, and initializes its frame
    /// buffer when the query decodes it.
    ///
    /// False when the decoding fails.
    private func startFrame(
        _ decoder: inout JXLDecoder,
        _ frames: inout ImageDecoderFrameCache,
        _ query: Query
    ) -> Bool {
        guard let frameHeader = decoder.frameHeader else {
            return false
        }

        frameCount = max(frameCount, currentFrame + 1)

        if frameHeader.isLast {
            isLastFrameHeaderReceived = true
        }

        if query != .decodedImage {
            return decoder.discardRows()
        }

        if currentFrame >= frames.frameCount() {
            frames.setFrameCount(frameCount + 1)
        }

        if frames.frameStatus(currentFrame) == .invalid {
            if !frames.initialize(currentFrame, frames.size) {
                return false
            }

            frames.setDecodingStatus(currentFrame, .partial)
            frames.setHasAlpha(currentFrame, hasAlpha)
            if let basicInfo, basicInfo.hasAnimation {
                frames.setDuration(currentFrame, seconds: basicInfo.duration(ofTicks: frameHeader.duration))
                frames.setDisposalMethod(currentFrame, .doNotDispose)
            }
        }

        return decoder.deliverRows()
    }

    /// A row the decoder delivers, which starts inside the image and ends at
    /// its right edge at most.
    private func imageOut(_ frames: inout ImageDecoderFrameCache, x: Int, y: Int, _ pixels: Span<UInt8>) {
        if currentFrame >= frames.frameCount() {
            return
        }

        if frames.frameStatus(currentFrame) == .invalid || !frames.frameHasBackingStore(currentFrame) {
            return
        }

        let start = y * Int(frames.size.width) + x
        let pixelCount = pixels.count / 4
        let premultiplyAlpha = frames.premultiplyAlpha
        frames.withPixels(currentFrame) { store in
            for i in 0..<pixelCount {
                store[start + i] = ImageBackingStorePixels.pixelValue(
                    premultiplyAlpha: premultiplyAlpha,
                    r: pixels[4 * i],
                    g: pixels[4 * i + 1],
                    b: pixels[4 * i + 2],
                    a: pixels[4 * i + 3]
                )
            }

            #if USE_LCMS
            var row = store._mutatingExtracting(start..<(start + pixelCount))
            colorTransform?.transform(&row)
            #endif
        }
    }

    // MARK: - Colour management

    #if USE_LCMS
    private func prepareColorTransform(_ decoder: borrowing JXLDecoder) {
        if colorTransform != nil {
            return
        }

        guard let iccProfile = decoder.iccProfile(), let profile = ColorProfile(iccData: iccProfile.span),
            profile.isRGB
        else {
            // TODO(bugs.webkit.org/show_bug.cgi?id=234222): We should try to use encoded color profile if ICC profile is not available.
            return
        }

        // TODO(bugs.webkit.org/show_bug.cgi?id=234221): We should handle CMYK color but it may require two extra channels (Alpha and K)
        // and libjxl has yet to support it.
        guard let srgbProfile = ColorProfile.sRGB() else {
            return
        }
        colorTransform = ColorTransform(from: profile, to: srgbProfile)
    }
    #endif
}

// MARK: - The basic info

extension JXLDecoder.BasicInfo {
    /// IntSize(xsize, ysize).
    fileprivate var imageDecoderSize: WebCore.ImageDecoderSize {
        WebCore.ImageDecoderSize(width: Int32(truncatingIfNeeded: width), height: Int32(truncatingIfNeeded: height))
    }

    /// A frame's duration in seconds, from its duration in ticks.
    fileprivate func duration(ofTicks ticks: UInt32) -> Double {
        Double(ticks) * Double(ticksPerSecondDenominator) / Double(ticksPerSecondNumerator)
    }
}

#endif
