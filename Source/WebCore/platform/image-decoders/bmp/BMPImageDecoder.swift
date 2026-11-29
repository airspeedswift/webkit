/*
 * Copyright (c) 2008-2009 Google Inc. All rights reserved.
 * Copyright (C) 2026 Apple Inc. All rights reserved.
 *
 * Redistribution and use in source and binary forms, with or without
 * modification, are permitted provided that the following conditions are
 * met:
 *
 *     * Redistributions of source code must retain the above copyright
 * notice, this list of conditions and the following disclaimer.
 *     * Redistributions in binary form must reproduce the above
 * copyright notice, this list of conditions and the following disclaimer
 * in the documentation and/or other materials provided with the
 * distribution.
 *     * Neither the name of Google Inc. nor the names of its
 * contributors may be used to endorse or promote products derived from
 * this software without specific prior written permission.
 *
 * THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS
 * "AS IS" AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT
 * LIMITED TO, THE IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR
 * A PARTICULAR PURPOSE ARE DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT
 * OWNER OR CONTRIBUTORS BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL,
 * SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT
 * LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF USE,
 * DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON ANY
 * THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT
 * (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE
 * OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
 */

internal import WebCore_Private.ImageDecoderSwiftTypes

// BMPImageDecoder on BMPImageReader.swift, and the pieces
// ICOImageDecoder.swift shares with it: ImageDecoderFrameCache as the frame
// cache a BMPImageReader decodes into, and runBMPReader.
//
// The reader is taken out of the decoder's state while it runs and put back
// only if the decoder has not failed, so setFailed() never destroys a running
// reader. The reader decodes the first readerDataCount bytes of the data,
// which setData updates after the frame cache takes the data, so the
// tryDecodeSize() call inside setData decodes the previous data.

// MARK: - The frame cache a BMPImageReader decodes into

extension ImageDecoderFrameCache: BMPPixelSink {
    var decoderSize: BMPIntSize {
        mutating get {
            let decoderSize = self.size
            return BMPIntSize(width: decoderSize.width, height: decoderSize.height)
        }
    }

    mutating func setDecoderSize(_ size: BMPIntSize) -> Bool {
        setSize(WebCore.ImageDecoderSize(width: size.width, height: size.height))
    }

    mutating func frameIsInvalid(_ index: Int) -> Bool {
        frameStatus(index) == .invalid
    }

    /// The reader passes parent.premultiplyAlpha(), which is what
    /// initialize uses.
    mutating func initializeFrame(_ index: Int, size: BMPIntSize, premultiplyAlpha: Bool) -> Bool {
        initialize(index, WebCore.ImageDecoderSize(width: size.width, height: size.height))
    }

    mutating func setStatusPartial(_ index: Int) {
        setDecodingStatus(index, .partial)
    }

    mutating func setStatusComplete(_ index: Int) {
        setDecodingStatus(index, .complete)
    }

    mutating func setFrameHasAlpha(_ index: Int, _ hasAlpha: Bool) {
        setHasAlpha(index, hasAlpha)
    }

    // The reader passes rows of the frame, whose sides are < 65536. An
    // out-of-bounds row traps in pixelIndex.
    mutating func frameRow(_ index: Int, _ y: Int) -> Range<Int> {
        guard let storeSize = frameStoreSize(index) else {
            preconditionFailure("the frame has no backing store")
        }
        let start = ImageBackingStorePixels.pixelIndex(x: 0, y: Int32(clamping: y), size: storeSize)
        return start..<(start + Int(storeSize.width))
    }

    mutating func withFramePixels<Result>(
        _ index: Int,
        _ body: (inout MutableSpan<UInt32>) -> Result
    ) -> Result {
        withPixels(index, body)
    }

    mutating func fillRect(
        _ index: Int, x: Int, y: Int, width: Int, height: Int, r: UInt8, g: UInt8, b: UInt8,
        a: UInt8, premultiplyAlpha: Bool
    ) {
        guard let storeSize = frameStoreSize(index) else {
            preconditionFailure("the frame has no backing store")
        }
        // A rect that does not fit in IntRect is not in bounds, which fill() ignores.
        guard let x = Int32(exactly: x), let y = Int32(exactly: y),
            let width = Int32(exactly: width), let height = Int32(exactly: height)
        else {
            return
        }
        let rect = PixelRect(x: x, y: y, width: width, height: height)
        let value = ImageBackingStorePixels.pixelValue(
            premultiplyAlpha: premultiplyAlpha, r: r, g: g, b: b, a: a)
        withPixels(index) { pixels in
            ImageBackingStorePixels.fill(&pixels, size: storeSize, rect, with: value)
        }
    }
}

/// `reader.decodeBMP(onlySize)` into `frames`. `.failed` is
/// `return parent.setFailed()`, run here once the reader has returned (the
/// reader never touches the frames after deciding to fail); `.sizeRejected`
/// means setSize already failed the decoder.
func runBMPReader(
    _ reader: inout BMPImageReader,
    _ frames: inout ImageDecoderFrameCache,
    _ data: Span<UInt8>,
    onlySize: Bool
) -> Bool {
    switch reader.decodeBMP(data, onlySize: onlySize, sink: &frames) {
    case .success:
        return true
    case .insufficientData, .sizeRejected:
        return false
    case .failed:
        return frames.setFailed()
    }
}

// MARK: - The decoder's state

/// BMPImageDecoder's members other than the frame cache.
///
/// Reached only from
/// ImageDecoderCore, with its lock held.
final class BMPImageDecoderState {
    /// How much of the data this class has decoded (only the file header; the
    /// reader tracks the rest).
    var decodedOffset = 0
    var reader: BMPImageReader?
    /// How many bytes of the decoder's data the reader decodes while there is a
    /// reader, and 0 otherwise.
    ///
    /// The data only grows, so these bytes are the
    /// reader's data: a count shares the decoder's array instead of holding a
    /// copy that the next append would duplicate.
    var readerDataCount = 0
    let premultiplyAlpha: Bool

    init(premultiplyAlpha: Bool) {
        self.premultiplyAlpha = premultiplyAlpha
    }

    @discardableResult
    func setFailed(_ frames: inout ImageDecoderFrameCache) -> Bool {
        reader = nil
        return frames.setFailed()
    }

    // Decodes the image. If |onlySize| is true, stops decoding after
    // calculating the image size. If decoding fails but there is no more
    // data coming, sets the "decode failure" flag.
    func decode(
        _ frames: inout ImageDecoderFrameCache,
        _ data: Span<UInt8>,
        onlySize: Bool,
        allDataReceived: Bool
    ) {
        if frames.failed() {
            return
        }

        // If we couldn't decode the image but we've received all the data, decoding
        // has failed.
        if !decodeHelper(&frames, data, onlySize: onlySize) && allDataReceived {
            setFailed(&frames)
        } else if frames.frameCount() != 0 && frames.frameStatus(0) == .complete {
            // If we're done decoding the image, we don't need the BMPImageReader
            // anymore. (If we failed, the reader has already been cleared.)
            reader = nil
        }
    }

    private func decodeHelper(
        _ frames: inout ImageDecoderFrameCache,
        _ data: Span<UInt8>,
        onlySize: Bool
    ) -> Bool {
        var imgDataOffset = 0
        if decodedOffset < BMPImageReader.sizeOfFileHeader {
            // processFileHeader.
            switch BMPImageReader.bmpFileHeader(data) {
            case .needMoreData:
                return false
            case .notBMP:
                decodedOffset = BMPImageReader.sizeOfFileHeader
                return setFailed(&frames)
            case .ok(let offset):
                imgDataOffset = offset
                decodedOffset = BMPImageReader.sizeOfFileHeader
            }
        }

        if reader == nil {
            reader = BMPImageReader(
                decodedAndHeaderOffset: decodedOffset, imgDataOffset: imgDataOffset,
                usesAndMask: false, premultiplyAlpha: premultiplyAlpha)
        }

        // The reader decodes into frame 0 once the cache has a frame; with an
        // empty cache only a size-only decode runs, which never reaches the frame.
        guard var reader else {
            return false
        }
        self.reader = nil
        let result = runBMPReader(&reader, &frames, data, onlySize: onlySize)
        if !frames.failed() {
            self.reader = reader
        }
        return result
    }
}

// MARK: - ImageDecoderCore's calls

extension BMPImageDecoderState {
    /// Called after the frame cache takes new data: the reader, if there is
    /// one, decodes the new data from now on.
    func dataDidChange(_ data: Span<UInt8>) {
        if reader != nil {
            readerDataCount = data.count
        }
    }

    func decodeSize(_ frames: inout ImageDecoderFrameCache, _ data: Span<UInt8>, allDataReceived: Bool) {
        withReaderData(data) { readerData in
            decode(&frames, readerData, onlySize: true, allDataReceived: allDataReceived)
        }
    }

    /// Whether frameBufferAtIndex returns a frame.
    func decodeFrame(_ frames: inout ImageDecoderFrameCache, _ data: Span<UInt8>, _ index: Int) -> Bool {
        if index != 0 {
            return false
        }

        if frames.frameCount() == 0 {
            frames.setFrameCount(1)
        }

        if frames.frameStatus(0) != .complete {
            withReaderData(data) { readerData in
                decode(&frames, readerData, onlySize: false, allDataReceived: frames.isAllDataReceived())
            }
        }
        return true
    }

    /// Runs `body` on the reader's data: the first readerDataCount bytes of
    /// `data` while there is a reader, and all of `data` otherwise.
    ///
    /// A reader
    /// made by the call keeps all of `data`.
    private func withReaderData(_ data: Span<UInt8>, _ body: (Span<UInt8>) -> Void) {
        let decodedCount = reader != nil ? min(readerDataCount, data.count) : data.count
        body(data.extracting(0..<decodedCount))
        readerDataCount = reader != nil ? decodedCount : 0
    }
}
