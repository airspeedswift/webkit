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

import CJXL

/// A JPEG XL decoder (`JxlDecoder`), with no parallel runner, delivering 8-bit RGBA rows.
///
/// Input is given for the duration of `withInput` only and released before it returns, and rows reach the closure
/// given to `processInput` only while that call runs (CLAIMS.md, J1 to J4).
@safe
public struct JXLDecoder: ~Copyable {
    /// The events `processInput` stops at (`JxlDecoderSubscribeEvents`).
    public struct Events: OptionSet, Sendable {
        /// The events as libjxl's bit mask.
        public let rawValue: CInt

        /// Events from their bit mask.
        public init(rawValue: CInt) {
            self.rawValue = rawValue
        }

        /// The basic info is known.
        public static let basicInfo = Events(status: .JXL_DEC_BASIC_INFO)
        /// The colour encoding is known.
        public static let colorEncoding = Events(status: .JXL_DEC_COLOR_ENCODING)
        /// A frame header is known.
        public static let frame = Events(status: .JXL_DEC_FRAME)
        /// A frame is fully decoded.
        public static let fullImage = Events(status: .JXL_DEC_FULL_IMAGE)

        private init(status: JxlDecoderStatus) {
            self.rawValue = CInt(status.rawValue)
        }
    }

    /// What `processInput` stopped at.
    public enum Status: Equatable {
        case success
        case error
        case needMoreInput
        case basicInfo
        case colorEncoding
        case frame
        case fullImage
        case other
    }

    /// The image-wide information (`JxlBasicInfo`).
    public struct BasicInfo {
        /// The width in pixels.
        public let width: Int
        /// The height in pixels.
        public let height: Int
        /// The bits of the alpha channel, 0 when there is none.
        public let alphaBits: Int
        /// The exponent bits of the alpha channel.
        public let alphaExponentBits: Int
        /// The exponent bits of the colour channels.
        public let exponentBitsPerSample: Int
        /// The number of extra channels.
        public let extraChannelCount: Int
        /// Whether the image is animated.
        public let hasAnimation: Bool
        /// The animation ticks per second, numerator.
        public let ticksPerSecondNumerator: UInt32
        /// The animation ticks per second, denominator.
        public let ticksPerSecondDenominator: UInt32
        /// How many times the animation plays, 0 for forever.
        public let loopCount: Int
    }

    /// One frame's header (`JxlFrameHeader`).
    public struct FrameHeader {
        /// The frame duration in ticks.
        public let duration: UInt32
        /// Whether this is the last frame.
        public let isLast: Bool
    }

    private let decoder: OpaquePointer
    private let rowSink = RowSink()
    private var hasInput = false

    /// Makes a decoder, or nil when libjxl cannot (`JxlDecoderCreate`).
    public init?() {
        guard let decoder = unsafe JxlDecoderCreate(nil) else {
            return nil
        }
        unsafe self.decoder = decoder
    }

    deinit {
        unsafe JxlDecoderDestroy(decoder)
    }

    /// Subscribes to `events`; false when libjxl refuses.
    public mutating func subscribe(to events: Events) -> Bool {
        unsafe JxlDecoderSubscribeEvents(decoder, events.rawValue) == .JXL_DEC_SUCCESS
    }

    /// Goes back to the start of the file (`JxlDecoderRewind`).
    public mutating func rewind() {
        precondition(!hasInput, "JXLDecoder.rewind inside withInput")
        unsafe JxlDecoderRewind(decoder)
    }

    /// Skips `count` frames (`JxlDecoderSkipFrames`).
    public mutating func skipFrames(_ count: Int) {
        precondition(!hasInput, "JXLDecoder.skipFrames inside withInput")
        precondition(count >= 0)
        unsafe JxlDecoderSkipFrames(decoder, count)
    }

    /// Gives the decoder `data` for the duration of `body`, then releases it.
    ///
    /// `JxlDecoderSetInput` and `JxlDecoderReleaseInput`. Returns the result of `body` and how many bytes at the end
    /// of `data` the decoder did not consume, or nil when the input cannot be set. Traps when nested, or when `body`
    /// replaces the decoder it is given.
    public mutating func withInput<R>(_ data: Span<UInt8>, _ body: (inout JXLDecoder) -> R) -> (result: R, unconsumedByteCount: Int)? {
        precondition(!hasInput, "JXLDecoder.withInput nested")
        let decoder = unsafe self.decoder
        let status = data.withUnsafeBufferPointer { bytes in
            unsafe JxlDecoderSetInput(decoder, bytes.baseAddress, bytes.count)
        }
        guard status == .JXL_DEC_SUCCESS else {
            return nil
        }
        hasInput = true
        let result = body(&self)
        precondition(unsafe self.decoder == decoder, "JXLDecoder replaced inside withInput")
        let unconsumed = unsafe JxlDecoderReleaseInput(decoder)
        hasInput = false
        return (result, unconsumed)
    }

    /// Runs the decoder to its next event (`JxlDecoderProcessInput`).
    ///
    /// Rows decoded meanwhile, after `deliverRows`, reach `onRow` as `(x, y, pixels)`, `pixels` holding 4 bytes
    /// (RGBA) a pixel.
    public mutating func processInput(onRow: (_ x: Int, _ y: Int, _ pixels: Span<UInt8>) -> Void) -> Status {
        let decoder = unsafe self.decoder
        let sink = rowSink
        precondition(sink.row == nil, "JXLDecoder.processInput nested")
        let status = withoutActuallyEscaping(onRow) { row in
            sink.row = row
            defer { sink.row = nil }
            return unsafe JxlDecoderProcessInput(decoder)
        }
        return Status(status)
    }

    /// The basic info, once it is known.
    public var basicInfo: BasicInfo? {
        var info = JxlBasicInfo()
        guard unsafe JxlDecoderGetBasicInfo(decoder, &info) == .JXL_DEC_SUCCESS else {
            return nil
        }
        return BasicInfo(
            width: Int(info.xsize),
            height: Int(info.ysize),
            alphaBits: Int(info.alpha_bits),
            alphaExponentBits: Int(info.alpha_exponent_bits),
            exponentBitsPerSample: Int(info.exponent_bits_per_sample),
            extraChannelCount: Int(info.num_extra_channels),
            hasAnimation: info.have_animation != 0,
            ticksPerSecondNumerator: info.animation.tps_numerator,
            ticksPerSecondDenominator: info.animation.tps_denominator,
            loopCount: Int(info.animation.num_loops)
        )
    }

    /// The current frame's header, once it is known.
    public var frameHeader: FrameHeader? {
        var header = JxlFrameHeader()
        guard unsafe JxlDecoderGetFrameHeader(decoder, &header) == .JXL_DEC_SUCCESS else {
            return nil
        }
        return FrameHeader(duration: header.duration, isLast: header.is_last != 0)
    }

    /// Sends the current frame's rows to the closure given to `processInput`.
    ///
    /// `JxlDecoderSetImageOutCallback`. False when the basic info is not known yet or the library refuses.
    public mutating func deliverRows() -> Bool {
        guard let info = basicInfo else {
            return false
        }
        rowSink.width = info.width
        rowSink.height = info.height
        let context = unsafe Unmanaged.passUnretained(rowSink).toOpaque()
        var format = Self.pixelFormat
        return unsafe JxlDecoderSetImageOutCallback(
            decoder,
            &format,
            { context, x, y, count, pixels in
                unsafe RowSink.deliver(context, x, y, count, pixels)
            },
            context
        ) == .JXL_DEC_SUCCESS
    }

    /// Decodes the current frame's rows and drops them.
    public mutating func discardRows() -> Bool {
        var format = Self.pixelFormat
        return unsafe JxlDecoderSetImageOutCallback(decoder, &format, { _, _, _, _, _ in }, nil) == .JXL_DEC_SUCCESS
    }

    /// The ICC profile of the decoded pixels (`JXL_COLOR_PROFILE_TARGET_DATA`).
    public func iccProfile() -> [UInt8]? {
        var size = 0
        guard unsafe JxlDecoderGetICCProfileSize(decoder, JXL_COLOR_PROFILE_TARGET_DATA, &size) == .JXL_DEC_SUCCESS else {
            return nil
        }
        var profile = [UInt8](repeating: 0, count: size)
        let status: JxlDecoderStatus
        do {
            var bytes = profile.mutableSpan
            status = unsafe JxlDecoderGetColorAsICCProfile(decoder, JXL_COLOR_PROFILE_TARGET_DATA, &bytes)
        }
        guard status == .JXL_DEC_SUCCESS else {
            return nil
        }
        return profile
    }

    private static var pixelFormat: JxlPixelFormat {
        JxlPixelFormat(num_channels: 4, data_type: JXL_TYPE_UINT8, endianness: JXL_NATIVE_ENDIAN, align: 0)
    }
}

/// The image-out callback's context: a heap object the decoder owns for its whole life, holding the row closure
/// only while `processInput` runs.
private final class RowSink {
    var row: ((_ x: Int, _ y: Int, _ pixels: Span<UInt8>) -> Void)?
    var width = 0
    var height = 0

    static func deliver(_ context: UnsafeMutableRawPointer?, _ x: Int, _ y: Int, _ count: Int, _ pixels: UnsafeRawPointer?) {
        guard let context = unsafe context else {
            fatalError("JPEG XL row with no context")
        }
        let sink = unsafe Unmanaged<RowSink>.fromOpaque(context).takeUnretainedValue()
        guard let row = sink.row else {
            fatalError("JPEG XL row outside processInput")
        }
        // libjxl's `size_t` coordinates arrive as `Int`: compare them as unsigned. As in JPEGXLImageDecoder::imageOut, a
        // row starting outside the image is dropped and one running past the right edge is cut at it.
        guard UInt(bitPattern: x) < UInt(bitPattern: sink.width), UInt(bitPattern: y) < UInt(bitPattern: sink.height) else {
            return
        }
        let pixelCount = Int(min(UInt(bitPattern: count), UInt(bitPattern: sink.width - x)))
        guard pixelCount > 0, let pixels = unsafe pixels else {
            return
        }
        let bytes = unsafe UnsafeBufferPointer(start: pixels.assumingMemoryBound(to: UInt8.self), count: pixelCount * 4)
        row(x, y, unsafe Span(_unsafeElements: bytes))
    }
}

extension JXLDecoder.Status {
    fileprivate init(_ status: JxlDecoderStatus) {
        switch status {
        case .JXL_DEC_SUCCESS: self = .success
        case .JXL_DEC_ERROR: self = .error
        case .JXL_DEC_NEED_MORE_INPUT: self = .needMoreInput
        case .JXL_DEC_BASIC_INFO: self = .basicInfo
        case .JXL_DEC_COLOR_ENCODING: self = .colorEncoding
        case .JXL_DEC_FRAME: self = .frame
        case .JXL_DEC_FULL_IMAGE: self = .fullImage
        default: self = .other
        }
    }
}
