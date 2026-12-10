// Copyright (C) 2026 Apple Inc. All rights reserved.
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
// THIS SOFTWARE IS PROVIDED BY APPLE INC. AND ITS CONTRIBUTORS ``AS IS''
// AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO,
// THE IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR
// PURPOSE ARE DISCLAIMED. IN NO EVENT SHALL APPLE INC. OR ITS CONTRIBUTORS
// BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR
// CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF
// SUBSTITUTE GOODS OR SERVICES; LOSS OF USE, DATA, OR PROFITS; OR BUSINESS
// INTERRUPTION) HOWEVER CAUSED AND ON ANY THEORY OF LIABILITY, WHETHER IN
// CONTRACT, STRICT LIABILITY, OR TORT (INCLUDING NEGLIGENCE OR OTHERWISE)
// ARISING IN ANY WAY OUT OF THE USE OF THIS SOFTWARE, EVEN IF ADVISED OF
// THE POSSIBILITY OF SUCH DAMAGE.

import CWebP

/// A WebP container demuxed from the bytes received so far (`WebPDemuxPartial`).
///
/// The demuxer reads the bytes in place for its whole life, so it holds the array (CLAIMS.md, A1 and W1).
@safe
public struct WebPDemuxer: ~Copyable {
    /// How far the demuxer got (`WebPDemuxState`).
    public enum State {
        case parseError
        case parsingHeader
        case parsedHeader
        case done
    }

    /// One frame's header and the bytes of its bitstream.
    ///
    /// It holds a share of the bytes the fragment lies in, so it stays valid whatever happens to the demuxer.
    public struct Frame {
        /// The left of the frame on the canvas.
        public let x: Int
        /// The top of the frame on the canvas.
        public let y: Int
        /// The frame width.
        public let width: Int
        /// The frame height.
        public let height: Int
        /// How long the frame shows.
        public let durationInMilliseconds: Int
        /// Whether the frame blends over the previous one.
        public let blends: Bool
        /// Whether the frame area is cleared to transparent once it has shown.
        public let disposesToBackground: Bool
        /// Whether the frame has alpha.
        public let hasAlpha: Bool
        /// Whether all of the frame's bytes have arrived.
        public let isComplete: Bool
        fileprivate let data: [UInt8]
        fileprivate let fragment: Range<Int>
    }

    private let demuxer: OpaquePointer
    private let data: [UInt8]
    /// How far the demuxer got.
    public let state: State

    /// Demuxes the bytes received so far, or nil when they are not a WebP file.
    public init?(partialData data: [UInt8]) {
        var state = WebPDemuxState.WEBP_DEMUX_PARSE_ERROR
        let demuxer = data.withUnsafeBufferPointer { bytes in
            var webpData = unsafe WebPData(bytes: bytes.baseAddress, size: bytes.count)
            return unsafe WebPDemuxPartial(&webpData, &state)
        }
        guard let demuxer = unsafe demuxer else {
            return nil
        }
        unsafe self.demuxer = demuxer
        self.data = data
        self.state = State(state)
    }

    deinit {
        unsafe WebPDemuxDelete(demuxer)
    }

    /// The number of frames seen.
    public var frameCount: Int { feature(WEBP_FF_FRAME_COUNT) }
    /// The canvas width.
    public var canvasWidth: Int { feature(WEBP_FF_CANVAS_WIDTH) }
    /// The canvas height.
    public var canvasHeight: Int { feature(WEBP_FF_CANVAS_HEIGHT) }
    /// How many times the animation plays, 0 for forever.
    public var loopCount: Int { feature(WEBP_FF_LOOP_COUNT) }
    /// The file's feature flags.
    public var formatFlags: UInt32 { UInt32(feature(WEBP_FF_FORMAT_FLAGS)) }
    /// Whether the file is animated.
    public var hasAnimation: Bool { formatFlags & UInt32(truncatingIfNeeded: ANIMATION_FLAG.rawValue) != 0 }

    private func feature(_ feature: WebPFormatFeature) -> Int {
        Int(unsafe WebPDemuxGetI(demuxer, feature))
    }

    /// The frame at a zero-based index, or nil when the demuxer has not seen it.
    public func frame(at index: Int) -> Frame? {
        guard index >= 0, index < Int(CInt.max) else {
            return nil
        }
        var iterator = unsafe WebPIterator()
        guard unsafe WebPDemuxGetFrame(demuxer, CInt(index + 1), &iterator) != 0 else {
            return nil
        }
        defer { unsafe WebPDemuxReleaseIterator(&iterator) }
        let fragment = data.withUnsafeBufferPointer { bytes -> Range<Int> in
            let size = unsafe iterator.fragment.size
            guard size > 0, let base = bytes.baseAddress, let start = unsafe iterator.fragment.bytes else {
                return 0..<0
            }
            let offset = unsafe base.distance(to: start)
            precondition(offset >= 0 && offset <= bytes.count && size <= bytes.count - offset, "a WebP fragment outside the demuxed bytes")
            return offset..<(offset + size)
        }
        return unsafe Frame(
            x: Int(iterator.x_offset),
            y: Int(iterator.y_offset),
            width: Int(iterator.width),
            height: Int(iterator.height),
            durationInMilliseconds: Int(iterator.duration),
            blends: iterator.blend_method == WEBP_MUX_BLEND,
            disposesToBackground: iterator.dispose_method == WEBP_MUX_DISPOSE_BACKGROUND,
            hasAlpha: iterator.has_alpha != 0,
            isComplete: iterator.complete != 0,
            data: data,
            fragment: fragment
        )
    }
}

extension WebPDemuxer.State {
    fileprivate init(_ state: WebPDemuxState) {
        // The C++ only asks whether the state is WEBP_DEMUX_DONE, so any other value, one the enum does not name
        // included, is "not done": the parse-error state.
        switch state {
        case .WEBP_DEMUX_PARSING_HEADER: self = .parsingHeader
        case .WEBP_DEMUX_PARSED_HEADER: self = .parsedHeader
        case .WEBP_DEMUX_DONE: self = .done
        default: self = .parseError
        }
    }
}

/// One frame's incremental decoder, decoding to RGBA with a stride of four bytes a pixel into memory it owns.
///
/// `WebPINewDecoder` with external memory. The library keeps pointers to the frame's bytes, the `WebPDecBuffer` and
/// the pixels until it is deleted, so the decoder holds all three (CLAIMS.md, A1, W3 and W4).
@safe
public struct WebPIncrementalDecoder: ~Copyable {
    /// How far `update` got.
    public enum Status {
        case complete
        case suspended
        case failed
    }

    private let decoder: OpaquePointer
    private let output: UnsafeMutablePointer<WebPDecBuffer>
    private let pixels: UnsafeMutableBufferPointer<UInt8>
    private let data: [UInt8]
    private let fragment: Range<Int>
    /// The frame width.
    public let width: Int
    /// The frame height.
    public let height: Int
    private let stride: Int

    /// Makes a decoder for `frame`, or nil when its size is negative or libwebp cannot. A frame the demuxer has not read
    /// the size of yet (a partial one: 0x0) gets a decoder too, as WEBPImageDecoder gave it one: its updates write no
    /// rows, and return `.failed` once the frame's bytes hold the image header (`.suspended` only while they do not).
    public init?(frame: WebPDemuxer.Frame) {
        // libwebp never reports a negative size, but the buffer is sized from these (CLAIMS.md, W7).
        guard frame.width >= 0, frame.height >= 0 else {
            return nil
        }
        let stride = frame.width * 4
        let pixels = UnsafeMutableBufferPointer<UInt8>.allocate(capacity: stride * frame.height)
        // Zero the rows once, so the bytes of a row past what libwebp writes (a decoded width under the frame's) are never
        // uninitialised memory the `Span` of rows would expose (CLAIMS.md, W5).
        unsafe pixels.initialize(repeating: 0)
        let output = UnsafeMutablePointer<WebPDecBuffer>.allocate(capacity: 1)
        unsafe output.initialize(to: WebPDecBuffer())
        _ = unsafe WebPInitDecBuffer(output)
        unsafe output.pointee.colorspace = MODE_RGBA
        unsafe output.pointee.u.RGBA.stride = CInt(stride)
        unsafe output.pointee.u.RGBA.size = pixels.count
        unsafe output.pointee.u.RGBA.rgba = pixels.baseAddress
        unsafe output.pointee.is_external_memory = 1
        guard let decoder = unsafe WebPINewDecoder(output) else {
            unsafe output.deinitialize(count: 1)
            unsafe output.deallocate()
            unsafe pixels.deallocate()
            return nil
        }
        unsafe self.decoder = decoder
        unsafe self.output = output
        unsafe self.pixels = pixels
        self.data = frame.data
        self.fragment = frame.fragment
        self.width = frame.width
        self.height = frame.height
        self.stride = stride
    }

    deinit {
        unsafe WebPIDelete(decoder)
        unsafe output.deinitialize(count: 1)
        unsafe output.deallocate()
        unsafe pixels.deallocate()
    }

    /// Decodes as much of the frame's bitstream as there is (`WebPIUpdate`).
    public mutating func update() -> Status {
        let decoder = unsafe self.decoder
        let fragment = self.fragment
        let status = data.withUnsafeBufferPointer { bytes in
            unsafe WebPIUpdate(decoder, bytes.baseAddress.map { unsafe $0 + fragment.lowerBound }, fragment.count)
        }
        switch status {
        case .STATUS_OK: return .complete
        case .STATUS_SUSPENDED: return .suspended
        default: return .failed
        }
    }

    /// Gives `body` the rows decoded so far, `rowCount` rows of `stride` bytes, of which the first `width * 4` are
    /// RGBA pixels; nil when the library has none to give (`WebPIDecGetRGB`).
    public func withDecodedRows<R>(_ body: (_ rows: Span<UInt8>, _ width: Int, _ rowCount: Int, _ stride: Int) -> R) -> R? {
        var lastY: CInt = 0
        var decodedWidth: CInt = 0
        var decodedHeight: CInt = 0
        var decodedStride: CInt = 0
        guard unsafe WebPIDecGetRGB(decoder, &lastY, &decodedWidth, &decodedHeight, &decodedStride) != nil else {
            return nil
        }
        // As WEBPImageDecoder::applyPostProcessing: the rows and the width libwebp reports are cut to the frame's
        // (copyRows, copyWidth), and a count of no rows gives none. The stride is the layer's own, whatever libwebp says.
        let rowCount = max(0, min(Int(lastY), height))
        let copyWidth = max(0, min(Int(decodedWidth), width))
        let rows = unsafe Span(_unsafeElements: UnsafeBufferPointer(rebasing: pixels[0..<(rowCount * stride)]))
        return body(rows, copyWidth, rowCount, stride)
    }
}
