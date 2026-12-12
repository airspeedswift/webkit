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

public import wtf.Assertions
public import wtf.Core.Logger
public import wtf.Core.Logging
public import wtf.Core.MediaTime
public import wtf.Core.text.TextStream
public import wtf.Core.text.WTFString

#if canImport(os)
public import os
#endif

/// Swift spellings of the WTF logging macros, which share their channels.
extension WTFLogChannel {
    #if !LOG_DISABLED
    /// The Swift spelling of LOG's logger for this channel.
    @_alwaysEmitIntoClient
    @inline(always)
    public var debugLog: PortableLogger {
        PortableLogger(channel: self, destination: state != .Off ? .log : .disabled)
    }

    /// The Swift spelling of LOG_WITH_STREAM, which writes `stream` only while the channel is on.
    @_alwaysEmitIntoClient
    @inline(always)
    public func debugLog(stream: (inout WTF.TextStream) -> Void) {
        guard state != .Off else {
            return
        }
        var textStream = WTF.TextStream.singleLine()
        stream(&textStream)
        WTF.logPreformatted(self, textStream.release())
    }
    #else
    /// The Swift spelling of LOG's logger, which does nothing where LOG is compiled out.
    @_alwaysEmitIntoClient
    @inline(always)
    public var debugLog: NullLogger {
        NullLogger()
    }

    /// The Swift spelling of LOG_WITH_STREAM, which does nothing where LOG is compiled out.
    @_alwaysEmitIntoClient
    @inline(always)
    public func debugLog(stream: (inout WTF.TextStream) -> Void) {}
    #endif

    #if RELEASE_LOG_DISABLED
    /// The Swift spelling of RELEASE_LOG's logger, which does nothing where RELEASE_LOG is compiled out.
    @_alwaysEmitIntoClient
    @inline(always)
    public var releaseLog: ReleaseLogDisabledLogger {
        ReleaseLogDisabledLogger()
    }

    /// `releaseLog`, which builds nothing where RELEASE_LOG is compiled out.
    @_alwaysEmitIntoClient
    @inline(always)
    public func releaseLog(ifEnabled type: WTF.ReleaseLogType) -> ReleaseLogDisabledLogger? {
        ReleaseLogDisabledLogger()
    }
    #elseif canImport(os)
    /// The Swift spelling of RELEASE_LOG's logger for this channel.
    @_alwaysEmitIntoClient
    public var releaseLog: os.Logger {
        os.Logger(WTF.osLog(self))
    }

    /// `releaseLog` if os_log takes lines of `type` on this channel, and nil otherwise, for the debug and info lines
    /// that are off by default: `channel.releaseLog(ifEnabled: .Debug)?.debug("...")` checks the type before it
    /// builds the os.Logger and the message, as RELEASE_LOG_DEBUG does, where `releaseLog.debug` builds both first.
    @_alwaysEmitIntoClient
    @inline(always)
    public func releaseLog(ifEnabled type: WTF.ReleaseLogType) -> os.Logger? {
        WTF.releaseLogEnabled(self, type) ? os.Logger(WTF.osLog(self)) : nil
    }
    #else
    /// The Swift spelling of RELEASE_LOG's logger for this channel.
    @_alwaysEmitIntoClient
    public var releaseLog: PortableLogger {
        PortableLogger(channel: self, destination: .releaseLog)
    }

    /// `releaseLog`, whose lines already check the channel before they build their message.
    @_alwaysEmitIntoClient
    @inline(always)
    public func releaseLog(ifEnabled type: WTF.ReleaseLogType) -> PortableLogger? {
        releaseLog
    }
    #endif

    #if RELEASE_LOG_DISABLED
    /// The logger type that `releaseLog` returns.
    public typealias ReleaseLogger = ReleaseLogDisabledLogger
    #elseif canImport(os)
    /// The logger type that `releaseLog` returns.
    public typealias ReleaseLogger = os.Logger
    #else
    /// The logger type that `releaseLog` returns.
    public typealias ReleaseLogger = PortableLogger
    #endif

    /// The Swift spelling of RELEASE_LOG_FAULT_WITH_PAYLOAD, which sends `payload` as the fault's payload.
    @_alwaysEmitIntoClient
    @inline(always)
    public func releaseLogFaultWithPayload(
        _ payload: @autoclosure () -> Swift.String,
        error: (ReleaseLogger) -> Void,
        file: Swift.String = #fileID,
        line: UInt32 = #line,
        function: Swift.String = #function
    ) {
        #if RELEASE_LOG_DISABLED
        releaseLog.fault("\(payload())", file: file, line: line, function: function)
        #elseif canImport(os)
        error(releaseLog)
        WTF.releaseLogFaultPayload(WTF.String(loggedText: payload()))
        #else
        releaseLog.fault("\(payload())")
        #endif
    }
}

extension WTF.String {
    @_alwaysEmitIntoClient
    @usableFromInline
    init(loggedText text: Swift.String) {
        if text.utf8.allSatisfy({ $0 < 0x80 }) {
            let characters = Array(text.utf8)
            self = WTF.makeStringFromLatin1Characters(characters.span)
        } else {
            let characters = Array(text.utf16)
            self = WTF.makeStringFromUTF16Characters(characters.span)
        }
    }

    @_alwaysEmitIntoClient
    @usableFromInline
    init(loggedUTF8 characters: [UInt8], isASCII: Bool) {
        if isASCII {
            self = WTF.makeStringFromLatin1Characters(characters.span)
        } else {
            self = WTF.String(loggedText: Swift.String(decoding: characters, as: UTF8.self))
        }
    }

    @_alwaysEmitIntoClient
    @usableFromInline
    init(loggedArgument text: Swift.String) {
        var text = text
        text.makeContiguousUTF8()
        let utf8 = text.utf8
        let characters = utf8.span
        var index = 0
        while index < characters.count && characters[index] < 0x80 {
            index += 1
        }
        if index == characters.count {
            self = WTF.makeStringFromLatin1Characters(characters)
        } else {
            self = WTF.String(loggedText: text)
        }
    }
}

extension WTF {
    /// The Swift spelling of WTFLogAlways.
    @_alwaysEmitIntoClient
    @inline(always)
    public static func logAlways(_ message: PortableLogMessage) {
        WTF.logAlwaysPreformatted(WTF.String(loggedText: message.output))
    }

    /// The Swift spelling of WTFLogAlways("%s", message), which os_log redacts.
    @_alwaysEmitIntoClient
    @inline(always)
    public static func logAlwaysPrivately(_ message: PortableLogMessage) {
        WTF.logAlwaysPrivatelyPreformatted(WTF.String(loggedText: message.output))
    }

    /// The Swift spelling of LOG_ERROR.
    @_alwaysEmitIntoClient
    @inline(always)
    public static func logError(
        _ message: @autoclosure () -> PortableLogMessage,
        file: Swift.String = #fileID,
        line: UInt32 = #line,
        function: Swift.String = #function
    ) {
        #if ASSERT_ENABLED
        WTF.reportErrorPreformatted(
            WTF.String(loggedText: file),
            line,
            WTF.String(loggedText: function),
            WTF.String(loggedText: message().output)
        )
        #endif
    }
}

/// The subset of `os.OSLogPrivacy` available to portable code.
///
/// Ignored, since these backends do not redact.
@frozen
public struct PortableLogPrivacy {
    /// Creates a privacy setting.
    @_alwaysEmitIntoClient
    @inline(always)
    public init() {}

    /// Matches `os.OSLogPrivacy.public`.
    @_alwaysEmitIntoClient
    @inline(always)
    public static var `public`: Self { Self() }

    /// Matches `os.OSLogPrivacy.private`.
    @_alwaysEmitIntoClient
    @inline(always)
    public static var `private`: Self { Self() }

    /// Matches `os.OSLogPrivacy.sensitive`.
    @_alwaysEmitIntoClient
    @inline(always)
    public static var sensitive: Self { Self() }

    /// Matches `os.OSLogPrivacy.auto`.
    @_alwaysEmitIntoClient
    @inline(always)
    public static var auto: Self { Self() }
}

/// The subset of `os.OSLogFloatFormatting` available to portable code.
///
/// Ignored: these backends print the value in full.
@frozen
public struct PortableLogFloatFormatting {
    /// Matches `os.OSLogFloatFormatting.fixed(precision:)`.
    @_alwaysEmitIntoClient
    @inline(always)
    public static func fixed(precision: Int) -> Self { Self() }
}

/// A log message that takes interpolations the way `os.OSLogMessage` does.
@frozen
public struct PortableLogMessage: ExpressibleByStringInterpolation {
    /// Collects the literal text and the interpolated values of a log message.
    @frozen
    public struct StringInterpolation: StringInterpolationProtocol {
        @usableFromInline
        var output = ""

        /// Creates an interpolation with room for the literal text.
        @_alwaysEmitIntoClient
        public init(literalCapacity: Int, interpolationCount: Int) {
            output.reserveCapacity(literalCapacity)
        }

        /// Appends literal text to the message.
        @_alwaysEmitIntoClient
        public mutating func appendLiteral(_ literal: Swift.String) {
            output += literal
        }

        #if hasFeature(Embedded)
        // Embedded Swift has no Swift.String(describing:) for an arbitrary value.
        /// Appends the description of a value to the message.
        @_alwaysEmitIntoClient
        public mutating func appendInterpolation<T: CustomStringConvertible>(
            _ value: @autoclosure () -> T,
            privacy: PortableLogPrivacy = .auto
        ) {
            output += value().description
        }
        #else
        /// Appends the description of a value to the message.
        @_alwaysEmitIntoClient
        public mutating func appendInterpolation<T>(_ value: @autoclosure () -> T, privacy: PortableLogPrivacy = .auto) {
            output += Swift.String(describing: value())
        }
        #endif

        /// Appends the description of a value to the message, ignoring the float format.
        @_alwaysEmitIntoClient
        public mutating func appendInterpolation<T: CustomStringConvertible>(
            _ value: @autoclosure () -> T,
            format: PortableLogFloatFormatting,
            privacy: PortableLogPrivacy = .auto
        ) {
            output += value().description
        }
    }

    @usableFromInline
    let output: Swift.String

    /// Creates a message from a string literal.
    @_alwaysEmitIntoClient
    public init(stringLiteral value: Swift.String) {
        output = value
    }

    /// Creates a message from its interpolation.
    @_alwaysEmitIntoClient
    public init(stringInterpolation: StringInterpolation) {
        output = stringInterpolation.output
    }
}

/// What `debugLog` is where LOG is compiled out.
@frozen
public struct NullLogger {
    /// Creates a logger that does nothing.
    @_alwaysEmitIntoClient
    @inline(always)
    public init() {}

    /// Does nothing.
    @_alwaysEmitIntoClient
    @inline(always)
    public func log(_ message: @autoclosure () -> PortableLogMessage) {}

    /// Does nothing.
    @_alwaysEmitIntoClient
    @inline(always)
    public func notice(_ message: @autoclosure () -> PortableLogMessage) {}

    /// Does nothing.
    @_alwaysEmitIntoClient
    @inline(always)
    public func info(_ message: @autoclosure () -> PortableLogMessage) {}

    /// Does nothing.
    @_alwaysEmitIntoClient
    @inline(always)
    public func debug(_ message: @autoclosure () -> PortableLogMessage) {}

    /// Does nothing.
    @_alwaysEmitIntoClient
    @inline(always)
    public func error(_ message: @autoclosure () -> PortableLogMessage) {}

    /// Does nothing.
    @_alwaysEmitIntoClient
    @inline(always)
    public func fault(_ message: @autoclosure () -> PortableLogMessage) {}
}

#if RELEASE_LOG_DISABLED

/// What `releaseLog` is where RELEASE_LOG is compiled out.
@frozen
public struct ReleaseLogDisabledLogger {
    /// Creates a logger that does nothing.
    @_alwaysEmitIntoClient
    @inline(always)
    public init() {}

    /// Does nothing.
    @_alwaysEmitIntoClient
    @inline(always)
    public func log(_ message: @autoclosure () -> PortableLogMessage) {}

    /// Does nothing.
    @_alwaysEmitIntoClient
    @inline(always)
    public func notice(_ message: @autoclosure () -> PortableLogMessage) {}

    /// Does nothing.
    @_alwaysEmitIntoClient
    @inline(always)
    public func info(_ message: @autoclosure () -> PortableLogMessage) {}

    /// Does nothing.
    @_alwaysEmitIntoClient
    @inline(always)
    public func debug(_ message: @autoclosure () -> PortableLogMessage) {}

    /// Reports the message as an error where assertions are enabled.
    @_alwaysEmitIntoClient
    @inline(always)
    public func error(
        _ message: @autoclosure () -> PortableLogMessage,
        file: Swift.String = #fileID,
        line: UInt32 = #line,
        function: Swift.String = #function
    ) {
        #if ASSERT_ENABLED
        WTF.reportErrorPreformatted(
            WTF.String(loggedText: file),
            line,
            WTF.String(loggedText: function),
            WTF.String(loggedText: message().output)
        )
        #endif
    }

    /// Reports the message as an error where assertions are enabled.
    @_alwaysEmitIntoClient
    @inline(always)
    public func fault(
        _ message: @autoclosure () -> PortableLogMessage,
        file: Swift.String = #fileID,
        line: UInt32 = #line,
        function: Swift.String = #function
    ) {
        error(message(), file: file, line: line, function: function)
    }
}

#endif // RELEASE_LOG_DISABLED

#if !LOG_DISABLED || (!canImport(os) && !RELEASE_LOG_DISABLED)

/// Stands in for `os.Logger` where os_log is not available.
@frozen
public struct PortableLogger {
    @frozen
    @usableFromInline
    enum Destination {
        case disabled
        case log
        #if !canImport(os) && !RELEASE_LOG_DISABLED
        case releaseLog
        #endif
    }

    @usableFromInline
    let channel: WTFLogChannel
    @usableFromInline
    let destination: Destination

    @_alwaysEmitIntoClient
    @usableFromInline
    init(channel: WTFLogChannel, destination: Destination) {
        self.channel = channel
        self.destination = destination
    }

    /// Logs the message at the default level.
    @_alwaysEmitIntoClient
    @inline(always)
    public func log(
        _ message: @autoclosure () -> PortableLogMessage,
        file: Swift.String = #fileID,
        line: UInt32 = #line,
        function: Swift.String = #function
    ) {
        send(.Default, message, file, line, function)
    }

    /// Logs the message at the default level.
    @_alwaysEmitIntoClient
    @inline(always)
    public func notice(
        _ message: @autoclosure () -> PortableLogMessage,
        file: Swift.String = #fileID,
        line: UInt32 = #line,
        function: Swift.String = #function
    ) {
        send(.Default, message, file, line, function)
    }

    /// Logs the message at the info level.
    @_alwaysEmitIntoClient
    @inline(always)
    public func info(
        _ message: @autoclosure () -> PortableLogMessage,
        file: Swift.String = #fileID,
        line: UInt32 = #line,
        function: Swift.String = #function
    ) {
        send(.Info, message, file, line, function)
    }

    /// Logs the message at the debug level.
    @_alwaysEmitIntoClient
    @inline(always)
    public func debug(
        _ message: @autoclosure () -> PortableLogMessage,
        file: Swift.String = #fileID,
        line: UInt32 = #line,
        function: Swift.String = #function
    ) {
        send(.Debug, message, file, line, function)
    }

    /// Logs the message at the error level.
    @_alwaysEmitIntoClient
    @inline(always)
    public func error(
        _ message: @autoclosure () -> PortableLogMessage,
        file: Swift.String = #fileID,
        line: UInt32 = #line,
        function: Swift.String = #function
    ) {
        send(.Error, message, file, line, function)
    }

    /// Logs the message at the fault level.
    @_alwaysEmitIntoClient
    @inline(always)
    public func fault(
        _ message: @autoclosure () -> PortableLogMessage,
        file: Swift.String = #fileID,
        line: UInt32 = #line,
        function: Swift.String = #function
    ) {
        send(.Fault, message, file, line, function)
    }

    @_alwaysEmitIntoClient
    @usableFromInline
    func send(
        _ type: WTF.ReleaseLogType,
        _ message: () -> PortableLogMessage,
        _ file: Swift.String,
        _ line: UInt32,
        _ function: Swift.String
    ) {
        guard channel.state != .Off else {
            return
        }
        switch destination {
        case .disabled:
            return
        case .log:
            WTF.logPreformatted(channel, WTF.String(loggedText: message().output))
        #if !canImport(os) && !RELEASE_LOG_DISABLED
        case .releaseLog:
            WTF.releaseLogPreformatted(
                channel,
                type,
                WTF.String(loggedText: file),
                line,
                WTF.String(loggedText: function),
                WTF.String(loggedText: message().output)
            )
        #endif
        }
    }
}

#endif // !LOG_DISABLED || (!canImport(os) && !RELEASE_LOG_DISABLED)

extension WTF.LogMessage {
    /// One argument of a line logged through a `WTF.LogContext`: its text, and whether observers get it as JSON.
    @frozen
    public struct Argument {
        @frozen
        @usableFromInline
        enum Text {
            case swift(Swift.String, isJSON: Bool)
            case wtf(WTF.String, isJSON: Bool)
            // An integer, whose decimal text each output makes only when it logs the line.
            case signed(Int64)
            case unsigned(UInt64)
        }

        @usableFromInline
        let text: Text

        @_alwaysEmitIntoClient
        @usableFromInline
        init(text: Text) {
            self.text = text
        }

        /// An argument whose text observers get as a string.
        @_alwaysEmitIntoClient
        @inline(always)
        public init(_ text: Swift.String) {
            self.init(text: .swift(text, isJSON: false))
        }

        /// An argument whose text observers get as JSON, as ConsoleLogValue gives a type with `toJSONString()`.
        @_alwaysEmitIntoClient
        @inline(always)
        public init(json: Swift.String) {
            self.init(text: .swift(json, isJSON: true))
        }

        /// An argument whose text observers get as a string.
        @_alwaysEmitIntoClient
        public init(_ string: WTF.String) {
            self.init(text: .wtf(string, isJSON: false))
        }

        /// An argument whose text observers get as JSON, as ConsoleLogValue gives a type with `toJSONString()`.
        @_alwaysEmitIntoClient
        public init(json: WTF.String) {
            self.init(text: .wtf(json, isJSON: true))
        }

        @_alwaysEmitIntoClient
        @usableFromInline
        init(_ value: Swift.StaticString) {
            self.init(value.description)
        }

        @_alwaysEmitIntoClient
        @usableFromInline
        init(_ value: Bool) {
            self.init(value ? "true" : "false")
        }

        @_alwaysEmitIntoClient
        @usableFromInline
        init<T: BinaryInteger>(_ value: T) {
            if T.isSigned, let signed = Int64(exactly: value) {
                self.init(text: .signed(signed))
            } else if !T.isSigned, let unsigned = UInt64(exactly: value) {
                self.init(text: .unsigned(unsigned))
            } else {
                self.init(Swift.String(value))
            }
        }

        @_alwaysEmitIntoClient
        @usableFromInline
        init<T: RawRepresentable>(_ value: T) where T.RawValue: BinaryInteger {
            self.init(value.rawValue)
        }

        @_alwaysEmitIntoClient
        @usableFromInline
        init(_ value: Double) {
            if value.isNaN {
                self.init("NaN")
            } else if value.isInfinite {
                self.init(value < 0 ? "-Infinity" : "Infinity")
            } else if value == 0 {
                self.init("0")
            } else {
                self.init(Self.shortestNumberText(value.magnitude.description, isNegative: value < 0))
            }
        }

        @_alwaysEmitIntoClient
        @usableFromInline
        init(_ value: Float) {
            if value.isNaN {
                self.init("NaN")
            } else if value.isInfinite {
                self.init(value < 0 ? "-Infinity" : "Infinity")
            } else if value == 0 {
                self.init("0")
            } else {
                self.init(Self.shortestNumberText(value.magnitude.description, isNegative: value < 0))
            }
        }

        @_alwaysEmitIntoClient
        @usableFromInline
        init(_ value: WTF.MediaTime) {
            self.init(json: value.toJSONString())
        }

        /// An optional argument: the text of its value, or `nullopt`, never as JSON.
        @_alwaysEmitIntoClient
        public init(optional argument: WTF.LogMessage.Argument?) {
            switch argument?.text {
            case .swift(let string, _):
                self.init(text: .swift(string, isJSON: false))
            case .wtf(let string, _):
                self.init(text: .wtf(string, isJSON: false))
            case .signed(let value):
                self.init(text: .signed(value))
            case .unsigned(let value):
                self.init(text: .unsigned(value))
            case nil:
                self.init("nullopt")
            }
        }

        @_alwaysEmitIntoClient
        @usableFromInline
        var isJSON: Bool {
            switch text {
            case .swift(_, let isJSON), .wtf(_, let isJSON):
                return isJSON
            case .signed, .unsigned:
                return false
            }
        }

        @_alwaysEmitIntoClient
        @usableFromInline
        var swiftText: Swift.String {
            switch text {
            case .swift(let string, _):
                return string
            case .wtf(let string, _):
                return Self.swiftString(string)
            case .signed(let value):
                return Swift.String(value)
            case .unsigned(let value):
                return Swift.String(value)
            }
        }

        @_alwaysEmitIntoClient
        @usableFromInline
        var wtfText: WTF.String {
            switch text {
            case .swift(let string, _):
                return WTF.String(loggedArgument: string)
            case .wtf(let string, _):
                return string
            case .signed(let value):
                return WTF.String.number(value)
            case .unsigned(let value):
                return WTF.String.number(value)
            }
        }

        @_alwaysEmitIntoClient
        @usableFromInline
        static func swiftString(_ string: WTF.String) -> Swift.String {
            let length = string.length()
            var codeUnits: [UInt16] = []
            codeUnits.reserveCapacity(Int(length))
            for index in 0..<length {
                codeUnits.append(string.codeUnitAt(index))
            }
            return Swift.String(decoding: codeUnits, as: UTF16.self)
        }

        @_alwaysEmitIntoClient
        @usableFromInline
        static func shortestNumberText(_ description: Swift.String, isNegative: Bool) -> Swift.String {
            let zero = UInt8(ascii: "0")
            var digits: [UInt8] = []
            var digitsBeforePoint: Int?
            var exponent = 0
            let characters = Array(description.utf8)
            var index = 0
            while index < characters.count && characters[index] != UInt8(ascii: "e") {
                if characters[index] == UInt8(ascii: ".") {
                    digitsBeforePoint = digits.count
                } else {
                    digits.append(characters[index])
                }
                index += 1
            }
            if index < characters.count {
                exponent = Int(Swift.String(decoding: characters[(index + 1)...], as: UTF8.self)) ?? 0
            }

            var pointPosition = (digitsBeforePoint ?? digits.count) + exponent
            var start = 0
            while start < digits.count - 1 && digits[start] == zero {
                start += 1
                pointPosition -= 1
            }
            var end = digits.count
            while end > start + 1 && digits[end - 1] == zero {
                end -= 1
            }
            let significant = Swift.String(decoding: digits[start..<end], as: UTF8.self)
            let count = end - start

            var text = isNegative ? "-" : ""
            if count <= pointPosition && pointPosition <= 21 {
                text += significant + Swift.String(repeating: "0", count: pointPosition - count)
            } else if 0 < pointPosition && pointPosition <= 21 {
                text += Swift.String(significant.prefix(pointPosition)) + "." + Swift.String(significant.dropFirst(pointPosition))
            } else if -6 < pointPosition && pointPosition <= 0 {
                text += "0." + Swift.String(repeating: "0", count: -pointPosition) + significant
            } else {
                let decimalExponent = pointPosition - 1
                text += Swift.String(significant.prefix(1))
                if count > 1 {
                    text += "." + Swift.String(significant.dropFirst(1))
                }
                text += (decimalExponent < 0 ? "e-" : "e+") + Swift.String(decimalExponent.magnitude)
            }
            return text
        }
    }
}

extension WTF {
    /// A line logged through a `WTF.LogContext`, whose literals and interpolations are its `WTF.LogMessage.Argument`s.
    @frozen
    public struct LogMessage: ExpressibleByStringInterpolation {
        /// Collects the arguments of a `WTF.LogMessage`.
        @frozen
        public struct StringInterpolation: StringInterpolationProtocol {
            @usableFromInline
            var arguments: [WTF.LogMessage.Argument] = []

            /// Reserves room for each literal and interpolation.
            @_alwaysEmitIntoClient
            public init(literalCapacity: Int, interpolationCount: Int) {
                arguments.reserveCapacity(2 * interpolationCount + 1)
            }

            /// Adds `literal` as a string argument, as a C++ string literal argument is.
            @_alwaysEmitIntoClient
            public mutating func appendLiteral(_ literal: Swift.String) {
                if !literal.isEmpty {
                    arguments.append(WTF.LogMessage.Argument(literal))
                }
            }

            /// Adds `argument`, for a type whose module gives it the text of its LogArgument.
            @_alwaysEmitIntoClient
            public mutating func appendInterpolation(_ argument: WTF.LogMessage.Argument) {
                arguments.append(argument)
            }

            /// Adds the text of `argument`, or `nullopt`, as LogArgument does for a `std::optional`.
            @_alwaysEmitIntoClient
            public mutating func appendInterpolation(_ argument: WTF.LogMessage.Argument?) {
                arguments.append(WTF.LogMessage.Argument(optional: argument))
            }

            /// Adds `json` as an argument observers get as JSON.
            @_alwaysEmitIntoClient
            public mutating func appendInterpolation(json: Swift.String) {
                arguments.append(WTF.LogMessage.Argument(json: json))
            }

            /// Adds `json` as an argument observers get as JSON.
            @_alwaysEmitIntoClient
            public mutating func appendInterpolation(json: WTF.String) {
                arguments.append(WTF.LogMessage.Argument(json: json))
            }

            /// Adds `value` as a string argument.
            @_alwaysEmitIntoClient
            public mutating func appendInterpolation(_ value: Swift.String) {
                arguments.append(WTF.LogMessage.Argument(value))
            }

            /// Adds `value`, or `nullopt`, as a string argument.
            @_alwaysEmitIntoClient
            public mutating func appendInterpolation(_ value: Swift.String?) {
                arguments.append(WTF.LogMessage.Argument(optional: value.map { WTF.LogMessage.Argument($0) }))
            }

            /// Adds `value` as a string argument.
            @_alwaysEmitIntoClient
            public mutating func appendInterpolation(_ value: Swift.StaticString) {
                arguments.append(WTF.LogMessage.Argument(value))
            }

            /// Adds `value` as a string argument.
            @_alwaysEmitIntoClient
            public mutating func appendInterpolation(_ value: WTF.String) {
                arguments.append(WTF.LogMessage.Argument(value))
            }

            /// Adds `value`, or `nullopt`, as a string argument.
            @_alwaysEmitIntoClient
            public mutating func appendInterpolation(_ value: WTF.String?) {
                arguments.append(WTF.LogMessage.Argument(optional: value.map { WTF.LogMessage.Argument($0) }))
            }

            /// Adds `true` or `false`.
            @_alwaysEmitIntoClient
            public mutating func appendInterpolation(_ value: Bool) {
                arguments.append(WTF.LogMessage.Argument(value))
            }

            /// Adds `true`, `false` or `nullopt`.
            @_alwaysEmitIntoClient
            public mutating func appendInterpolation(_ value: Bool?) {
                arguments.append(WTF.LogMessage.Argument(optional: value.map { WTF.LogMessage.Argument($0) }))
            }

            /// Adds `value` in decimal.
            @_alwaysEmitIntoClient
            public mutating func appendInterpolation<T: BinaryInteger>(_ value: T) {
                arguments.append(WTF.LogMessage.Argument(value))
            }

            /// Adds `value` in decimal, or `nullopt`.
            @_alwaysEmitIntoClient
            public mutating func appendInterpolation<T: BinaryInteger>(_ value: T?) {
                arguments.append(WTF.LogMessage.Argument(optional: value.map { WTF.LogMessage.Argument($0) }))
            }

            /// Adds the raw value of `value` in decimal, as LogArgument does for an enum.
            @_alwaysEmitIntoClient
            public mutating func appendInterpolation<T: RawRepresentable>(_ value: T) where T.RawValue: BinaryInteger {
                arguments.append(WTF.LogMessage.Argument(value))
            }

            /// Adds the raw value of `value` in decimal, or `nullopt`.
            @_alwaysEmitIntoClient
            public mutating func appendInterpolation<T: RawRepresentable>(_ value: T?) where T.RawValue: BinaryInteger {
                arguments.append(WTF.LogMessage.Argument(optional: value.map { WTF.LogMessage.Argument($0) }))
            }

            /// Adds the shortest ECMAScript text of `value`.
            @_alwaysEmitIntoClient
            public mutating func appendInterpolation(_ value: Double) {
                arguments.append(WTF.LogMessage.Argument(value))
            }

            /// Adds the shortest ECMAScript text of `value`, or `nullopt`.
            @_alwaysEmitIntoClient
            public mutating func appendInterpolation(_ value: Double?) {
                arguments.append(WTF.LogMessage.Argument(optional: value.map { WTF.LogMessage.Argument($0) }))
            }

            /// Adds the shortest ECMAScript text of `value`.
            @_alwaysEmitIntoClient
            public mutating func appendInterpolation(_ value: Float) {
                arguments.append(WTF.LogMessage.Argument(value))
            }

            /// Adds the shortest ECMAScript text of `value`, or `nullopt`.
            @_alwaysEmitIntoClient
            public mutating func appendInterpolation(_ value: Float?) {
                arguments.append(WTF.LogMessage.Argument(optional: value.map { WTF.LogMessage.Argument($0) }))
            }

            /// Adds the JSON of `value`, which observers get as JSON.
            @_alwaysEmitIntoClient
            public mutating func appendInterpolation(_ value: WTF.MediaTime) {
                arguments.append(WTF.LogMessage.Argument(value))
            }

            /// Adds the JSON of `value` as a string, or `nullopt`.
            @_alwaysEmitIntoClient
            public mutating func appendInterpolation(_ value: WTF.MediaTime?) {
                arguments.append(WTF.LogMessage.Argument(optional: value.map { WTF.LogMessage.Argument($0) }))
            }
        }

        @usableFromInline
        let arguments: [WTF.LogMessage.Argument]

        /// A line of one string argument.
        @_alwaysEmitIntoClient
        public init(stringLiteral value: Swift.String) {
            arguments = value.isEmpty ? [] : [WTF.LogMessage.Argument(value)]
        }

        /// A line of the literals and interpolations of `stringInterpolation`.
        @_alwaysEmitIntoClient
        public init(stringInterpolation: StringInterpolation) {
            arguments = stringInterpolation.arguments
        }
    }
}

extension WTF {
    /// What the LoggerHelper macros read from their object: its logger, channel, class name and identifier.
    @frozen
    public struct LogContext {
        @frozen
        @usableFromInline
        enum ClassName {
            case swift(Swift.StaticString, typeName: Swift.StaticString?)
            case cxx(WTF.ASCIILiteral, typeName: Swift.StaticString?)
        }

        @usableFromInline
        let logger: WTF.Logger
        @usableFromInline
        let channel: WTFLogChannel
        @usableFromInline
        let className: ClassName
        @usableFromInline
        let identifier: UInt64

        /// A context for the lines of an object of class `className`, which `identifier` names.
        ///
        /// A line logged from an initializer or deinitializer names its function after `typeName`, as C++ names a
        /// constructor or destructor after its class, or after `className` when `typeName` is nil.
        @_alwaysEmitIntoClient
        public init(
            logger: WTF.Logger,
            channel: WTFLogChannel,
            className: Swift.StaticString,
            typeName: Swift.StaticString? = nil,
            identifier: UInt64
        ) {
            self.logger = logger
            self.channel = channel
            self.className = .swift(className, typeName: typeName)
            self.identifier = identifier
        }

        /// A context for the lines of an object whose C++ `logClassName()` is `className`, which `identifier` names.
        ///
        /// A line logged from an initializer or deinitializer names its function after `typeName`, as C++ names a
        /// constructor or destructor after its class, or after `className` when `typeName` is nil.
        @_alwaysEmitIntoClient
        public init(
            logger: WTF.Logger,
            channel: WTFLogChannel,
            className: WTF.ASCIILiteral,
            typeName: Swift.StaticString? = nil,
            identifier: UInt64
        ) {
            self.logger = logger
            self.channel = channel
            self.className = .cxx(className, typeName: typeName)
            self.identifier = identifier
        }
    }
}

/// The Swift spellings of the LoggerHelper macros, with the C++ `LOGIDENTIFIER` for `function`.
extension WTF.LogContext {
    /// Whether a line at `level` reaches a message handler, an observer or the log: the check that each spelling
    /// below makes first, and that a site holding the context can make before it builds anything else.
    @_alwaysEmitIntoClient
    @inline(always)
    public func willLog(_ level: WTFLogLevel) -> Bool {
        WTF.Logger.hasMessageHandlerObservers() || logger.willLogIgnoringMessageHandlers(channel, level)
    }

    /// ALWAYS_LOG(LOGIDENTIFIER, ...).
    @_alwaysEmitIntoClient
    @inline(always)
    public func always(_ message: @autoclosure () -> WTF.LogMessage, function: Swift.String = #function) {
        #if !RELEASE_LOG_DISABLED
        guard willLog(.Always) else {
            return
        }
        send(.Always, function, message)
        #endif
    }

    /// ERROR_LOG(LOGIDENTIFIER, ...).
    @_alwaysEmitIntoClient
    @inline(always)
    public func error(_ message: @autoclosure () -> WTF.LogMessage, function: Swift.String = #function) {
        #if !RELEASE_LOG_DISABLED
        guard willLog(.Error) else {
            return
        }
        send(.Error, function, message)
        #endif
    }

    /// WARNING_LOG(LOGIDENTIFIER, ...).
    @_alwaysEmitIntoClient
    @inline(always)
    public func warning(_ message: @autoclosure () -> WTF.LogMessage, function: Swift.String = #function) {
        #if !RELEASE_LOG_DISABLED
        guard willLog(.Warning) else {
            return
        }
        send(.Warning, function, message)
        #endif
    }

    /// INFO_LOG(LOGIDENTIFIER, ...).
    @_alwaysEmitIntoClient
    @inline(always)
    public func info(_ message: @autoclosure () -> WTF.LogMessage, function: Swift.String = #function) {
        #if !RELEASE_LOG_DISABLED
        guard willLog(.Info) else {
            return
        }
        send(.Info, function, message)
        #endif
    }

    /// DEBUG_LOG(LOGIDENTIFIER, ...).
    @_alwaysEmitIntoClient
    @inline(always)
    public func debug(_ message: @autoclosure () -> WTF.LogMessage, function: Swift.String = #function) {
        #if !RELEASE_LOG_DISABLED
        guard willLog(.Debug) else {
            return
        }
        send(.Debug, function, message)
        #endif
    }

    #if !RELEASE_LOG_DISABLED
    @_alwaysEmitIntoClient
    @usableFromInline
    @inline(never)
    func send(_ level: WTFLogLevel, _ function: Swift.String, _ message: () -> WTF.LogMessage) {
        let channel = self.channel
        let hasMessageHandlers = WTF.Logger.hasMessageHandlerObservers()
        let passes = logger.willLogIgnoringMessageHandlers(channel, level)
        guard hasMessageHandlers || passes else {
            return
        }

        let sendsToObservers = passes && WTF.Logger.hasObservers() && WTF.Logger.willSendToObservers(channel, level)
        #if canImport(os)
        let logsText = passes && WTF.releaseLogEnabled(channel, .Default)
        #else
        let logsText = passes
        #endif
        guard hasMessageHandlers || sendsToObservers || logsText else {
            return
        }

        let arguments = message().arguments

        var values = WTF.LogValues()
        if hasMessageHandlers || sendsToObservers {
            values.reserveCapacity(arguments.count + 1)
            appendIdentifier(&values, function)
            for argument in arguments {
                if argument.isJSON {
                    values.appendJSON(argument.wtfText)
                } else {
                    values.appendString(argument.wtfText)
                }
            }
        }

        if hasMessageHandlers && !WTF.Logger.sendPreformattedToMessageHandlers(channel, level, values) {
            return
        }

        if logsText {
            #if canImport(os)
            let text = Self.text(identifierText(function).text, arguments)
            os.Logger(WTF.osLog(channel)).log("\(text, privacy: .public)")
            #else
            WTF.Logger.logPreformatted(channel, WTF.String(loggedText: Self.text(identifierText(function).text, arguments)))
            #endif
        }

        if sendsToObservers {
            WTF.Logger.sendPreformattedToObservers(channel, level, &values)
        }
    }

    /// Appends the C++ `LOGIDENTIFIER` of a line logged from `function`, which C++ makes itself for a C++ class name
    /// and an ASCII method name that C++ spells as Swift does.
    @_alwaysEmitIntoClient
    @usableFromInline
    func appendIdentifier(_ values: inout WTF.LogValues, _ function: Swift.String) {
        if case .cxx(let literal, _) = className {
            var function = function
            function.makeContiguousUTF8()
            let utf8 = function.utf8
            let characters = utf8.span
            let nameLength = Self.nameLength(characters)
            if !Self.isRenamed(characters, nameLength) && Self.isASCII(characters, nameLength) {
                values.appendIdentifier(
                    literal,
                    WTF.makeStringFromLatin1Characters(characters.extracting(0..<nameLength)),
                    identifier
                )
                return
            }
        }
        let identifierText = self.identifierText(function)
        values.appendString(WTF.String(loggedUTF8: identifierText.text, isASCII: identifierText.isASCII))
    }

    /// The UTF-8 of the C++ `LOGIDENTIFIER` of a line logged from `function`, and whether it is all ASCII.
    @_alwaysEmitIntoClient
    @usableFromInline
    func identifierText(_ function: Swift.String) -> (text: [UInt8], isASCII: Bool) {
        var function = function
        function.makeContiguousUTF8()
        let utf8 = function.utf8
        let characters = utf8.span
        let nameLength = Self.nameLength(characters)

        var text: [UInt8] = []
        text.reserveCapacity(nameLength + 64)
        var bits: UInt8 = 0
        var hasClassName = true
        var typeName: Swift.StaticString?
        switch className {
        case .swift(let literal, let type):
            typeName = type
            for byte in literal.description.utf8 {
                bits |= byte
                text.append(byte)
            }
        case .cxx(let literal, let type):
            typeName = type
            hasClassName = !literal.isNull()
            for index in 0..<literal.length() {
                let byte = UInt8(bitPattern: literal.codeUnitAt(index))
                if byte < 0x80 {
                    text.append(byte)
                } else {
                    bits |= byte
                    text.append(0xC0 | (byte >> 6))
                    text.append(0x80 | (byte & 0x3F))
                }
            }
        }
        let classLength = text.count
        if hasClassName {
            text.append(UInt8(ascii: ":"))
            text.append(UInt8(ascii: ":"))
        }

        let isInitializer = nameLength == 4 && Self.starts(characters, with: "init")
        if isInitializer || (nameLength == 6 && Self.starts(characters, with: "deinit")) {
            if !isInitializer {
                text.append(UInt8(ascii: "~"))
            }
            if let typeName {
                for byte in typeName.description.utf8 {
                    bits |= byte
                    text.append(byte)
                }
            } else {
                text.append(contentsOf: Array(text[..<classLength]))
            }
        } else if nameLength == 9 && Self.starts(characters, with: "subscript") {
            text.append(contentsOf: "operator[]".utf8)
        } else {
            if nameLength > 0 && Self.isOperatorCharacter(characters[0]) {
                text.append(contentsOf: "operator".utf8)
            }
            for index in 0..<nameLength {
                bits |= characters[index]
                text.append(characters[index])
            }
        }

        text.append(UInt8(ascii: "("))
        let digitCount = max(1, (UInt64.bitWidth - identifier.leadingZeroBitCount + 3) / 4)
        for position in (0..<digitCount).reversed() {
            let digit = UInt8(truncatingIfNeeded: identifier >> UInt64(4 * position)) & 0xF
            text.append(digit < 10 ? UInt8(ascii: "0") + digit : UInt8(ascii: "A") + digit - 10)
        }
        text.append(UInt8(ascii: ")"))
        text.append(UInt8(ascii: " "))
        return (text, bits < 0x80)
    }

    /// The length of the name in `characters`, the UTF-8 of a `#function`: up to its parameters, except that
    /// `operator()` keeps its parentheses.
    @_alwaysEmitIntoClient
    @usableFromInline
    static func nameLength(_ characters: Span<UInt8>) -> Int {
        var length = 0
        while length < characters.count && characters[length] != UInt8(ascii: "(") {
            length += 1
        }
        if length == 8 && characters.count == 10 && starts(characters, with: "operator()") {
            return 10
        }
        return length
    }

    /// Whether C++ spells the name of the first `length` characters otherwise: an initializer, deinitializer,
    /// subscript or operator.
    @_alwaysEmitIntoClient
    @usableFromInline
    static func isRenamed(_ characters: Span<UInt8>, _ length: Int) -> Bool {
        switch length {
        case 0:
            return false
        case 4 where starts(characters, with: "init"), 6 where starts(characters, with: "deinit"),
            9 where starts(characters, with: "subscript"):
            return true
        default:
            return isOperatorCharacter(characters[0])
        }
    }

    @_alwaysEmitIntoClient
    @usableFromInline
    static func isASCII(_ characters: Span<UInt8>, _ length: Int) -> Bool {
        var bits: UInt8 = 0
        for index in 0..<length {
            bits |= characters[index]
        }
        return bits < 0x80
    }

    @_alwaysEmitIntoClient
    @usableFromInline
    static func starts(_ characters: Span<UInt8>, with prefix: Swift.String) -> Bool {
        var index = 0
        for byte in prefix.utf8 {
            guard index < characters.count && characters[index] == byte else {
                return false
            }
            index += 1
        }
        return true
    }

    /// Whether a function whose name starts with `character` is an operator, which C++ names `operator` and its symbol.
    @_alwaysEmitIntoClient
    @usableFromInline
    static func isOperatorCharacter(_ character: UInt8) -> Bool {
        switch character {
        case UInt8(ascii: "/"), UInt8(ascii: "="), UInt8(ascii: "-"), UInt8(ascii: "+"), UInt8(ascii: "!"),
            UInt8(ascii: "*"), UInt8(ascii: "%"), UInt8(ascii: "<"), UInt8(ascii: ">"), UInt8(ascii: "&"),
            UInt8(ascii: "|"), UInt8(ascii: "^"), UInt8(ascii: "~"), UInt8(ascii: "?"), UInt8(ascii: "."):
            return true
        default:
            return false
        }
    }

    @_alwaysEmitIntoClient
    @usableFromInline
    static func text(_ identifierText: [UInt8], _ arguments: [WTF.LogMessage.Argument]) -> Swift.String {
        var text = Swift.String(decoding: identifierText, as: UTF8.self)
        for argument in arguments {
            text += argument.swiftText
        }
        return text
    }
    #endif
}
