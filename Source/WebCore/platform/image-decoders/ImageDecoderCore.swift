// Copyright (C) 2006, 2016 Apple Inc. All rights reserved.
// Copyright (C) 2008-2009 Torch Mobile, Inc.
// Copyright (C) Research In Motion Limited 2009-2010. All rights reserved.
// Copyright (C) 2009 Nokia Corporation and/or its subsidiary(-ies)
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

internal import Synchronization
internal import WebCore_Private.Core.ImageBackingStore
internal import WebCore_Private.ImageDecoderSwiftTypes

// MARK: - The decoder

let repetitionCountNone: Int32 = 0 // WebCore::RepetitionCountNone

/// An image decoder: the frame cache and the format's decoder, behind the
/// lock that every query takes.
///
/// SwiftImageDecoder holds one and the encoded
/// data, and forwards ImageDecoder's calls to the entries below, with the
/// bytes of the data to each entry that can decode.
@_expose(Cxx)
final class ImageDecoderCore: Sendable {
    let state: Mutex<DecoderState>

    /// `format` is a raw ImageDecoderFormat that imageDecoderSniff returned.
    @_expose(Cxx)
    init(format: UInt8, premultiplyAlpha: Bool, ignoreGammaAndColorProfile: Bool) {
        let reader: ImageDecoderReader
        switch WebCore.ImageDecoderFormat(rawValue: format) {
        case .Gif:
            reader = .gif(GIFImageDecoderState(premultiplyAlpha: premultiplyAlpha))
        case .Ico:
            reader = .ico(
                ICOImageDecoderState(
                    premultiplyAlpha: premultiplyAlpha,
                    ignoreGammaAndColorProfile: ignoreGammaAndColorProfile
                )
            )
        case .Bmp:
            reader = .bmp(BMPImageDecoderState(premultiplyAlpha: premultiplyAlpha))
        case .Png:
            reader = .png(PNGImageDecoderState(ignoreGammaAndColorProfile: ignoreGammaAndColorProfile))
        case .Jpeg:
            reader = .jpeg(JPEGImageDecoderState(ignoreGammaAndColorProfile: ignoreGammaAndColorProfile))
        case .WebP:
            reader = .webp(WEBPImageDecoderState())
        #if USE_AVIF
        case .Avif:
            reader = .avif(AVIFImageDecoderState())
        #endif
        #if USE_JPEGXL
        case .JpegXL:
            reader = .jpegXL(JPEGXLImageDecoderState(ignoreGammaAndColorProfile: ignoreGammaAndColorProfile))
        #endif
        default:
            preconditionFailure("not a format decoded in Swift")
        }
        state = Mutex(
            DecoderState(
                frames: ImageDecoderFrameCache(premultiplyAlpha: premultiplyAlpha),
                reader: reader,
                ignoreGammaAndColorProfile: ignoreGammaAndColorProfile
            )
        )
    }
}

#if hasFeature(Embedded)
// The generated C++ header constructs a class by passing its metatype to the initializer, which in Embedded
// Swift has no metadata accessor to come from, so C++ calls this free function instead.
@_expose(Cxx)
func makeImageDecoderCore(format: UInt8, premultiplyAlpha: Bool, ignoreGammaAndColorProfile: Bool) -> ImageDecoderCore {
    ImageDecoderCore(
        format: format,
        premultiplyAlpha: premultiplyAlpha,
        ignoreGammaAndColorProfile: ignoreGammaAndColorProfile
    )
}
#endif

/// The decoder of each format.
enum ImageDecoderReader: ~Copyable {
    case gif(GIFImageDecoderState)
    case ico(ICOImageDecoderState)
    case bmp(BMPImageDecoderState)
    case png(PNGImageDecoderState)
    case jpeg(JPEGImageDecoderState)
    case webp(WEBPImageDecoderState)
    #if USE_AVIF
    case avif(AVIFImageDecoderState)
    #endif
    #if USE_JPEGXL
    case jpegXL(JPEGXLImageDecoderState)
    #endif
}

/// The decoder's state.
///
/// It holds no copy of the encoded data: each call that
/// can decode is given the bytes SwiftImageDecoder holds at that call.
struct DecoderState: ~Copyable {
    var frames: ImageDecoderFrameCache
    var reader: ImageDecoderReader
    let ignoreGammaAndColorProfile: Bool
    /// The raw value of an ImageOrientation::Orientation: None.
    var orientation: UInt8 = 1

    init(frames: consuming ImageDecoderFrameCache, reader: consuming ImageDecoderReader, ignoreGammaAndColorProfile: Bool) {
        self.frames = frames
        self.reader = reader
        self.ignoreGammaAndColorProfile = ignoreGammaAndColorProfile
    }

    /// Takes the bytes received so far.
    mutating func setData(_ bytes: Span<UInt8>, allDataReceived: Bool) {
        if frames.failed() {
            return
        }

        let data = bytes
        if frames.encodedDataStatus == DecoderStatus.typeAvailable {
            tryDecodeSize(data, allDataReceived: allDataReceived)
        }

        if !frames.failed() && allDataReceived {
            frames.setComplete()
        }

        switch reader {
        case .gif(let gif):
            gif.dataDidChange(data)
        case .ico:
            break
        case .bmp(let bmp):
            bmp.dataDidChange(data)
        case .png:
            break
        case .jpeg:
            break
        case .webp(let webp):
            webp.dataDidChange(&frames, data)
        #if USE_AVIF
        case .avif:
            break
        #endif
        #if USE_JPEGXL
        case .jpegXL:
            break
        #endif
        }
    }

    private mutating func tryDecodeSize(_ data: Span<UInt8>, allDataReceived: Bool) {
        switch reader {
        case .gif(let gif):
            gif.decodeSize(&frames, data, allDataReceived: allDataReceived)
        case .ico(let ico):
            ico.decodeSize(&frames, data, allDataReceived: allDataReceived)
        case .bmp(let bmp):
            bmp.decodeSize(&frames, data, allDataReceived: allDataReceived)
        case .png(let png):
            png.decodeSize(&frames, data, allDataReceived: allDataReceived)
        case .jpeg(let jpeg):
            jpeg.decodeSize(&frames, data, allDataReceived: allDataReceived)
            orientation = jpeg.orientation
        case .webp(let webp):
            webp.decodeSize(&frames, data)
        #if USE_AVIF
        case .avif(let avif):
            avif.decodeSize(&frames, data, allDataReceived: allDataReceived)
        #endif
        #if USE_JPEGXL
        case .jpegXL(let jpegXL):
            jpegXL.decodeSize(&frames, data, allDataReceived: allDataReceived)
        #endif
        }
    }

    mutating func frameCount(_ data: Span<UInt8>) -> Int {
        switch reader {
        case .gif(let gif):
            return gif.decodeFrameCount(&frames, data)
        case .ico(let ico):
            return ico.decodeFrameCount(&frames, data)
        case .bmp:
            return 1
        case .png(let png):
            return png.frameCount
        case .jpeg:
            return 1
        case .webp(let webp):
            return webp.frameCount
        #if USE_AVIF
        case .avif(let avif):
            return avif.frameCount
        #endif
        #if USE_JPEGXL
        case .jpegXL(let jpegXL):
            return jpegXL.decodeFrameCount(&frames, data)
        #endif
        }
    }

    mutating func repetitionCount() -> Int32 {
        switch reader {
        case .gif(let gif):
            return gif.updatedRepetitionCount(frames)
        case .ico:
            return repetitionCountNone
        case .bmp:
            return repetitionCountNone
        case .png(let png):
            return png.repetitionCount
        case .jpeg:
            return repetitionCountNone
        case .webp(let webp):
            return webp.updatedRepetitionCount(frames)
        #if USE_AVIF
        case .avif(let avif):
            return avif.repetitionCount(frames)
        #endif
        #if USE_JPEGXL
        case .jpegXL(let jpegXL):
            return jpegXL.repetitionCount
        #endif
        }
    }

    func frameSize(at index: Int) -> WebCore.ImageDecoderSize {
        switch reader {
        case .ico(let ico):
            return ico.frameSize(at: index, frames.size)
        case .gif:
            return frames.size
        case .bmp:
            return frames.size
        case .png:
            return frames.size
        case .jpeg:
            return frames.size
        case .webp:
            return frames.size
        #if USE_AVIF
        case .avif:
            return frames.size
        #endif
        #if USE_JPEGXL
        case .jpegXL:
            return frames.size
        #endif
        }
    }

    func isFrameComplete(at index: Int) -> Bool {
        index < frames.frameCount() && frames.isFrameComplete(index)
    }

    /// Make the best effort guess to check if the requested frame has alpha channel.
    func frameHasAlpha(at index: Int) -> Bool {
        if frames.frameCount() <= index {
            return true
        }
        if !frames.isFrameComplete(index) {
            return true
        }
        return frames.frameHasAlpha(index)
    }

    /// In seconds.
    func frameDuration(at index: Int) -> Double {
        if index >= frames.frameCount() {
            return 0
        }
        if !frames.isFrameComplete(index) {
            return 0
        }

        // Many annoying ads specify a 0 duration to make an image flash as quickly as possible.
        // We follow Firefox's behavior and use a duration of 100 ms for any frames that specify
        // a duration of <= 10 ms. See <rdar://problem/7689300> and <http://webkit.org/b/36082>
        // for more information.
        let duration = frames.frameDuration(index)
        if duration < 11.0 / 1000 {
            return 100.0 / 1000
        }
        return duration
    }

    /// The backing store whose image createFrameImageAtIndex returns.
    mutating func frameBackingStore(at index: Int, _ data: Span<UInt8>) -> WebCore.ImageBackingStore? {
        // Zero-height images can cause problems for some ports. If we have an empty image dimension, just bail.
        if PixelSize(frames.size).isEmpty {
            return nil
        }

        let frameAvailable: Bool
        switch reader {
        case .gif(let gif):
            frameAvailable = gif.decodeFrame(&frames, data, index)
        case .ico(let ico):
            frameAvailable = ico.decodeFrame(&frames, data, index)
        case .bmp(let bmp):
            frameAvailable = bmp.decodeFrame(&frames, data, index)
        case .png(let png):
            return png.frameBackingStore(&frames, data, index)
        case .jpeg(let jpeg):
            return jpeg.frameBackingStore(&frames, data, index)
        case .webp(let webp):
            frameAvailable = webp.decodeFrame(&frames, data, index)
        #if USE_AVIF
        case .avif(let avif):
            frameAvailable = avif.decodeFrame(&frames, data, index)
        #endif
        #if USE_JPEGXL
        case .jpegXL(let jpegXL):
            return jpegXL.frameBackingStore(&frames, data, index)
        #endif
        }
        if !frameAvailable || frames.frameStatus(index) == .invalid {
            return nil
        }
        return frames.frameBackingStore(index)
    }

    mutating func clearFrameBufferCache(_ index: Int) {
        switch reader {
        case .gif(let gif):
            gif.clearFrameBufferCache(&frames, index)
        case .ico:
            break
        case .bmp:
            break
        case .png(let png):
            png.clearDecodedPixelDataIfNeeded(&frames, index)
        case .jpeg:
            break
        case .webp(let webp):
            webp.clearFrameBufferCache(&frames, index)
        #if USE_AVIF
        case .avif:
            break
        #endif
        #if USE_JPEGXL
        case .jpegXL(let jpegXL):
            jpegXL.clearFrameBufferCache(&frames, index)
        #endif
        }
    }

    func hotSpot() -> WebCore.ImageDecoderOptionalPoint {
        switch reader {
        case .ico(let ico):
            return ico.hotSpot()
        case .gif:
            return WebCore.ImageDecoderOptionalPoint(hasValue: false, x: 0, y: 0)
        case .bmp:
            return WebCore.ImageDecoderOptionalPoint(hasValue: false, x: 0, y: 0)
        case .png:
            return WebCore.ImageDecoderOptionalPoint(hasValue: false, x: 0, y: 0)
        case .jpeg:
            return WebCore.ImageDecoderOptionalPoint(hasValue: false, x: 0, y: 0)
        case .webp:
            return WebCore.ImageDecoderOptionalPoint(hasValue: false, x: 0, y: 0)
        #if USE_AVIF
        case .avif:
            return WebCore.ImageDecoderOptionalPoint(hasValue: false, x: 0, y: 0)
        #endif
        #if USE_JPEGXL
        case .jpegXL:
            return WebCore.ImageDecoderOptionalPoint(hasValue: false, x: 0, y: 0)
        #endif
        }
    }
}

extension Array where Element == UInt8 {
    /// Makes the array a copy of `bytes`, the encoded data received so far,
    /// for an owner that keeps its own input.
    ///
    /// The data only grows: the bytes
    /// taken before are a prefix of `bytes`, so only the rest is copied, with
    /// no zero fill.
    mutating func takeImageDecoderEncodedData(_ bytes: Span<UInt8>) {
        if bytes.count < count {
            self = []
        }
        let newBytes = bytes.extracting(count...)
        append(addingCapacity: newBytes.count) { output in
            for index in newBytes.indices {
                output.append(newBytes[index])
            }
        }
    }
}

// MARK: - Sniffing

extension WebCore.ImageDecoderFormat {
    /// The format whose signature `contents` starts with.
    init?(signature contents: Span<UInt8>) {
        if contents.hasPrefix([0x47, 0x49, 0x46, 0x38, 0x37, 0x61]) // "GIF87a"
            || contents.hasPrefix([0x47, 0x49, 0x46, 0x38, 0x39, 0x61]) // "GIF89a"
        {
            self = .Gif
        } else if contents.hasPrefix([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) {
            self = .Png
        } else if contents.hasPrefix([0x00, 0x00, 0x01, 0x00]) || contents.hasPrefix([0x00, 0x00, 0x02, 0x00]) {
            self = .Ico
        } else if contents.hasPrefix([0xFF, 0xD8, 0xFF]) {
            self = .Jpeg
        } else if contents.hasPrefix([0x42, 0x4D]) { // "BM"
            self = .Bmp
        } else if contents.hasPrefix([0x52, 0x49, 0x46, 0x46]) // "RIFF"
            && contents.extracting(droppingFirst: 8).hasPrefix([0x57, 0x45, 0x42, 0x50, 0x56, 0x50]) // "WEBPVP"
        {
            self = .WebP
        } else if Self.sniffsAVIF(contents) {
            self = .Avif
        } else if contents.hasPrefix([0xFF, 0x0A]) // A JPEG XL codestream
            // A JPEG XL container: "\0\0\0\x0CJXL \r\n\x87\n"
            || contents.hasPrefix([0x00, 0x00, 0x00, 0x0C, 0x4A, 0x58, 0x4C, 0x20, 0x0D, 0x0A, 0x87, 0x0A])
        {
            self = .JpegXL
        } else {
            return nil
        }
    }

    /// The AVIF "ftyp" sniff, only with USE_AVIF.
    private static func sniffsAVIF(_ contents: Span<UInt8>) -> Bool {
        #if USE_AVIF
        return contents.extracting(droppingFirst: 4).hasPrefix([0x66, 0x74, 0x79, 0x70]) // "ftyp"
        #else
        return false
        #endif
    }

    /// Whether the format's decoder is built (AVIF and JPEG XL only with
    /// USE_AVIF / USE_JPEGXL).
    var isDecodedInSwift: Bool {
        if self == .Gif || self == .Png || self == .Jpeg || self == .Ico || self == .Bmp || self == .WebP {
            return true
        }
        #if USE_AVIF
        if self == .Avif {
            return true
        }
        #endif
        #if USE_JPEGXL
        if self == .JpegXL {
            return true
        }
        #endif
        return false
    }
}

extension Span where Element == UInt8 {
    fileprivate func hasPrefix(_ prefix: [UInt8]) -> Bool {
        guard count >= prefix.count else {
            return false
        }
        for index in prefix.indices where self[index] != prefix[index] {
            return false
        }
        return true
    }
}

// MARK: - The entries

/// The raw ImageDecoderFormat of `signature`, the first 14 bytes of the
/// encoded data, when ImageDecoderCore decodes it, and 0 otherwise.
@_expose(Cxx)
func imageDecoderSniff(_ signature: WebCore.ImageDecoderSignature) -> UInt8 {
    let bytes = signature.bytes
    let contents: [14 of UInt8] = [
        bytes.0, bytes.1, bytes.2, bytes.3, bytes.4, bytes.5, bytes.6, bytes.7, bytes.8, bytes.9,
        bytes.10, bytes.11, bytes.12, bytes.13,
    ]
    guard let format = WebCore.ImageDecoderFormat(signature: contents.span), format.isDecodedInSwift
    else {
        return 0
    }
    return format.rawValue
}

/// Takes the bytes received so far, and whether all of them have arrived.
///
/// `data` is the encoded data: the bytes of the contiguous SharedBuffer that
/// SwiftImageDecoder holds, which stays allocated at its length for the call.
/// A SharedBuffer's bytes never change, and SwiftImageDecoder holds its data lock
/// for the call, so no thread replaces the buffer meanwhile. Any byte is a valid
/// UInt8; the bytes are not kept past the call.
///
/// FIXME: Take a Span once a std::span can cross safely (rdar://186723514).
@_expose(Cxx)
func imageDecoderSetData(_ core: ImageDecoderCore, _ data: WTF.SpanUInt8, _ allDataReceived: Bool) {
    let bytes = unsafe Span<UInt8>(_unsafeCxxSpan: data)
    core.state.withLock { $0.setData(bytes, allDataReceived: allDataReceived) }
}

/// The raw value of the EncodedDataStatus.
@_expose(Cxx)
func imageDecoderEncodedDataStatus(_ core: ImageDecoderCore) -> UInt8 {
    core.state.withLock { $0.frames.encodedDataStatus }
}

@_expose(Cxx)
func imageDecoderSize(_ core: ImageDecoderCore) -> WebCore.ImageDecoderSize {
    core.state.withLock { $0.frames.size }
}

/// The number of frames, parsing `data` as far as it goes.
///
/// `data` is the encoded data: the bytes of the contiguous SharedBuffer that
/// SwiftImageDecoder holds, which stays allocated at its length for the call.
/// A SharedBuffer's bytes never change, and SwiftImageDecoder holds its data lock
/// for the call, so no thread replaces the buffer meanwhile. Any byte is a valid
/// UInt8; the bytes are not kept past the call.
///
/// FIXME: Take a Span once a std::span can cross safely (rdar://186723514).
@_expose(Cxx)
func imageDecoderFrameCount(_ core: ImageDecoderCore, _ data: WTF.SpanUInt8) -> UInt {
    let bytes = unsafe Span<UInt8>(_unsafeCxxSpan: data)
    return core.state.withLock { UInt($0.frameCount(bytes)) }
}

@_expose(Cxx)
func imageDecoderRepetitionCount(_ core: ImageDecoderCore) -> Int32 {
    core.state.withLock { $0.repetitionCount() }
}

@_expose(Cxx)
func imageDecoderHotSpot(_ core: ImageDecoderCore) -> WebCore.ImageDecoderOptionalPoint {
    core.state.withLock { $0.hotSpot() }
}

// A size_t index past Int.max is past every frame.

@_expose(Cxx)
func imageDecoderFrameSize(_ core: ImageDecoderCore, _ index: UInt) -> WebCore.ImageDecoderSize {
    core.state.withLock { $0.frameSize(at: Int(clamping: index)) }
}

@_expose(Cxx)
func imageDecoderFrameIsComplete(_ core: ImageDecoderCore, _ index: UInt) -> Bool {
    core.state.withLock { $0.isFrameComplete(at: Int(clamping: index)) }
}

@_expose(Cxx)
func imageDecoderFrameHasAlpha(_ core: ImageDecoderCore, _ index: UInt) -> Bool {
    core.state.withLock { $0.frameHasAlpha(at: Int(clamping: index)) }
}

/// In seconds.
@_expose(Cxx)
func imageDecoderFrameDuration(_ core: ImageDecoderCore, _ index: UInt) -> Double {
    core.state.withLock { $0.frameDuration(at: Int(clamping: index)) }
}

/// The raw value of the ImageOrientation::Orientation.
@_expose(Cxx)
func imageDecoderFrameOrientation(_ core: ImageDecoderCore, _ index: UInt) -> UInt8 {
    core.state.withLock { $0.orientation }
}

/// Decodes as much of frame `index` as possible, and returns its backing store,
/// or nil when there is no image to make from it.
///
/// The caller owns the result.
///
/// `data` is the encoded data: the bytes of the contiguous SharedBuffer that
/// SwiftImageDecoder holds, which stays allocated at its length for the call.
/// A SharedBuffer's bytes never change, and SwiftImageDecoder holds its data lock
/// for the call, so no thread replaces the buffer meanwhile. Any byte is a valid
/// UInt8; the bytes are not kept past the call.
///
/// FIXME: Take a Span once a std::span can cross safely (rdar://186723514).
@_expose(Cxx)
func imageDecoderFrameBackingStore(
    _ core: ImageDecoderCore,
    _ index: UInt,
    _ data: WTF.SpanUInt8
) -> WebCore.ImageBackingStore? {
    let bytes = unsafe Span<UInt8>(_unsafeCxxSpan: data)
    return core.state.withLock { $0.frameBackingStore(at: Int(clamping: index), bytes) }
}

@_expose(Cxx)
func imageDecoderClearFrameBufferCache(_ core: ImageDecoderCore, _ index: UInt) {
    core.state.withLock { $0.clearFrameBufferCache(Int(clamping: index)) }
}
