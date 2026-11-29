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

// ICOImageDecoder, for the ICO and CUR formats, on ICODirectory and
// BMPImageReader, through the pieces it shares with BMPImageDecoder.swift.
//
//  * One BMPImageReader per directory entry, by index, each run with the
//    entry's size as the decoder's size, failing the decoder when the reader's
//    size does not match the entry.
//  * One PNGImageDecoderState, in a decoder of its own, for each PNG entry,
//    given the entry's data so far at each decode; the PNG's first frame is
//    copied into the cache.
//  * The frame cache is sized once, to the number of directory entries, at the
//    end of the first decode() call that finds it empty.

internal import WebCore_Private.Core.ImageBackingStore
internal import WebCore_Private.ImageDecoderSwiftTypes

// MARK: - The decoder's state

/// The decoder of one PNG entry: ICOImageDecoder's pngDecoders[index].
final class ICOPNGEntryDecoder {
    /// The entry's data so far, from the entry's offset: the copy the C++ gave
    /// the entry's PNG decoder.
    ///
    /// It only grows.
    var data: [UInt8] = []
    var decoder: DecoderState
    let png: PNGImageDecoderState

    init(premultiplyAlpha: Bool, ignoreGammaAndColorProfile: Bool) {
        png = PNGImageDecoderState(ignoreGammaAndColorProfile: ignoreGammaAndColorProfile)
        decoder = DecoderState(
            frames: ImageDecoderFrameCache(premultiplyAlpha: premultiplyAlpha),
            reader: .png(png),
            ignoreGammaAndColorProfile: ignoreGammaAndColorProfile
        )
    }
}

/// ICOImageDecoder's members other than the frame cache.
///
/// Reached only from
/// ImageDecoderCore, with its lock held.
final class ICOImageDecoderState {
    var directory = ICODirectory()
    /// Whether processDirectoryEntries() has run and called setSize().
    var directoryEntriesProcessed = false
    var bmpReaders: [BMPImageReader?] = []
    var pngDecoders: [ICOPNGEntryDecoder?] = []
    let premultiplyAlpha: Bool
    let ignoreGammaAndColorProfile: Bool

    init(premultiplyAlpha: Bool, ignoreGammaAndColorProfile: Bool) {
        self.premultiplyAlpha = premultiplyAlpha
        self.ignoreGammaAndColorProfile = ignoreGammaAndColorProfile
    }

    static func pixelSize(_ size: ICODirectory.IntSize) -> PixelSize {
        // Entry sides are 0 (not yet read) or 1...256: exact.
        PixelSize(width: Int32(clamping: size.width), height: Int32(clamping: size.height))
    }

    // CAUTION: setFailed() deletes all readers and decoders. Be careful to
    // avoid accessing deleted memory, especially when calling this from
    // inside BMPImageReader!
    @discardableResult
    func setFailed(_ frames: inout ImageDecoderFrameCache) -> Bool {
        bmpReaders.removeAll()
        pngDecoders.removeAll()
        return frames.setFailed()
    }

    // Decodes the entry at |index|. If |onlySize| is true, stops decoding
    // after calculating the image size. If decoding fails but there is no
    // more data coming, sets the "decode failure" flag.
    func decode(
        _ frames: inout ImageDecoderFrameCache,
        _ data: Span<UInt8>,
        index: Int,
        onlySize: Bool,
        allDataReceived: Bool
    ) {
        if frames.failed() {
            return
        }

        // If we couldn't decode the image but we've received all the data, decoding
        // has failed.
        if (!decodeDirectory(&frames, data) || (!onlySize && !decodeAtIndex(&frames, data, index)))
            && allDataReceived
        {
            setFailed(&frames)
        } else if frames.frameCount() > index && frames.frameStatus(index) == .complete {
            // If we're done decoding this frame, we don't need the BMPImageReader
            // or PNGImageDecoder anymore. If we failed, the readers have already
            // been cleared, and the index is out of range, which traps as Vector does.
            bmpReaders[index] = nil
            pngDecoders[index] = nil
        }

        if frames.frameCount() == 0 {
            frames.setFrameCount(directory.entries.count)
        }
    }

    /// decodeDirectory, with processDirectory and processDirectoryEntries in
    /// ICODirectory and their setFailed() and setSize() calls made here.
    private func decodeDirectory(_ frames: inout ImageDecoderFrameCache, _ data: Span<UInt8>) -> Bool {
        let status = directory.decodeDirectory(data)

        // processDirectory sizes the readers to the entry count, once.
        let entryCount = directory.entries.count
        if status != .failed && bmpReaders.isEmpty && entryCount > 0 {
            bmpReaders = Array(repeating: nil, count: entryCount)
            pngDecoders = Array(repeating: nil, count: entryCount)
        }

        switch status {
        case .needMoreData:
            return false
        case .failed:
            return setFailed(&frames)
        case .ok:
            if directoryEntriesProcessed {
                return true
            }
            // processDirectoryEntries: the image size is the size of the
            // largest entry.
            directoryEntriesProcessed = true
            guard let best = directory.entries.first else {
                return setFailed(&frames)  // unreachable: idCount >= 1
            }
            if !frames.setSize(Self.pixelSize(best.size).imageDecoderSize) {
                bmpReaders.removeAll()
                pngDecoders.removeAll()
                return false
            }
            return true
        }
    }

    private func decodeAtIndex(
        _ frames: inout ImageDecoderFrameCache,
        _ data: Span<UInt8>,
        _ index: Int
    ) -> Bool {
        // frameBufferAtIndex only passes index < frame count == entry count.
        let entries = directory.entries
        guard index >= 0, index < entries.count, index < bmpReaders.count,
            index < frames.frameCount()
        else {
            return false
        }
        let entry = entries[index]
        let result: Bool
        switch directory.imageType(at: index, in: data) {
        case .unknown:
            return false  // Not enough data to determine image type yet.
        case .bmp:
            result = decodeBMPEntry(&frames, data, index, entry: entry)
        case .png:
            result = decodePNGEntry(&frames, data, index, entry: entry)
        }
        // Each failure above ran setFailed(), which also clears the readers.
        if frames.failed() {
            bmpReaders.removeAll()
            pngDecoders.removeAll()
        }
        return result
    }

    private func decodeBMPEntry(
        _ frames: inout ImageDecoderFrameCache,
        _ data: Span<UInt8>,
        _ index: Int,
        entry: ICODirectory.Entry
    ) -> Bool {
        var reader: BMPImageReader
        if let existing = bmpReaders[index] {
            reader = existing
        } else {
            reader = BMPImageReader(
                decodedAndHeaderOffset: Int(entry.imageOffset), imgDataOffset: 0, usesAndMask: true,
                premultiplyAlpha: premultiplyAlpha)
        }
        // The reader is out of the array while it runs; it goes back only if
        // the decoder has not failed.
        bmpReaders[index] = nil

        let entrySize = Self.pixelSize(entry.size)
        reader.frameIndex = index
        reader.entrySize = BMPIntSize(width: entrySize.width, height: entrySize.height)
        let result = runBMPReader(&reader, &frames, data, onlySize: false)

        if !frames.failed() && index < bmpReaders.count {
            bmpReaders[index] = reader
        }
        return result
    }

    /// Decodes the PNG entry at `index` from the data at its offset, as far as
    /// the data goes, into frame `index`.
    private func decodePNGEntry(
        _ frames: inout ImageDecoderFrameCache,
        _ data: Span<UInt8>,
        _ index: Int,
        entry: ICODirectory.Entry
    ) -> Bool {
        let imageOffset = Int(entry.imageOffset)
        let pngData = imageOffset <= data.count ? data.extracting(imageOffset...) : data.extracting(0..<0)

        // The entry's decoder, made at its first call, given the entry's data so far.
        guard index < pngDecoders.count else {
            return false
        }
        let entryDecoder: ICOPNGEntryDecoder
        if let existing = pngDecoders[index] {
            entryDecoder = existing
        } else {
            entryDecoder = ICOPNGEntryDecoder(
                premultiplyAlpha: premultiplyAlpha,
                ignoreGammaAndColorProfile: ignoreGammaAndColorProfile
            )
            pngDecoders[index] = entryDecoder
        }
        entryDecoder.data.takeImageDecoderEncodedData(pngData)
        let entryData = entryDecoder.data
        entryDecoder.decoder.setData(entryData.span, allDataReceived: frames.isAllDataReceived())
        if entryDecoder.decoder.frames.isSizeAvailable()
            && PixelSize(entryDecoder.decoder.frames.size) != Self.pixelSize(entry.size)
        {
            return setFailed(&frames)
        }

        // The PNG's first frame.
        let pngBytes = entryDecoder.data
        guard let frameIndex = entryDecoder.png.decodeFrame(&entryDecoder.decoder.frames, pngBytes.span, 0) else {
            return false
        }
        let info = entryDecoder.decoder.frames.frameInfo(frameIndex)
        var frameStore: ImageDecoderFrameStore?
        if info.hasBackingStore {
            frameStore = entryDecoder.decoder.frames.copyStore(of: frameIndex)
        }
        frames.setFrame(
            index,
            status: info.status,
            disposalMethod: info.disposalMethod,
            duration: entryDecoder.decoder.frames.frameDuration(frameIndex),
            hasAlpha: info.hasAlpha,
            store: frameStore
        )
        return !entryDecoder.decoder.frames.failed() || setFailed(&frames)
    }
}

// MARK: - ImageDecoderCore's calls

extension ICOImageDecoderState {
    func decodeSize(_ frames: inout ImageDecoderFrameCache, _ data: Span<UInt8>, allDataReceived: Bool) {
        decode(&frames, data, index: 0, onlySize: true, allDataReceived: allDataReceived)
    }

    func decodeFrameCount(_ frames: inout ImageDecoderFrameCache, _ data: Span<UInt8>) -> Int {
        decode(&frames, data, index: 0, onlySize: true, allDataReceived: frames.isAllDataReceived())
        return frames.frameCount()
    }

    /// Whether frameBufferAtIndex returns a frame.
    func decodeFrame(_ frames: inout ImageDecoderFrameCache, _ data: Span<UInt8>, _ index: Int) -> Bool {
        // Ensure |index| is valid.
        if index >= decodeFrameCount(&frames, data) {
            return false
        }

        if frames.frameStatus(index) != .complete {
            decode(&frames, data, index: index, onlySize: false, allDataReceived: frames.isAllDataReceived())
        }
        return true
    }

    /// frameSizeAtIndex, with `size` the decoder's size().
    func frameSize(at index: Int, _ size: WebCore.ImageDecoderSize) -> WebCore.ImageDecoderSize {
        let entries = directory.entries
        return (index != 0 && index < entries.count) ? Self.pixelSize(entries[index].size).imageDecoderSize : size
    }

    func hotSpot() -> WebCore.ImageDecoderOptionalPoint {
        // When unspecified, the default frame is always frame 0. This is consistent with
        // BitmapImage where currentFrame() starts at 0 and only increases when animation is
        // requested.
        // Hot spot coordinates are uint16_t.
        guard let point = directory.hotSpot(at: 0) else {
            return WebCore.ImageDecoderOptionalPoint(hasValue: false, x: 0, y: 0)
        }
        return WebCore.ImageDecoderOptionalPoint(
            hasValue: true,
            x: Int32(clamping: point.x),
            y: Int32(clamping: point.y)
        )
    }
}
