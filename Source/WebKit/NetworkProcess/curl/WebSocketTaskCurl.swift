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

import WebKit_Internal
import WebKit_Internal.NetworkSocketCurlCxx

/// The frame opcodes a server may send (WebCore::WebSocketFrame::OpCode); any other value is reserved.
// FIXME: Make this private once a private type links under ThinLTO on Windows ("Invalid weak external").
enum WebSocketTaskOpCode: UInt8 {
    case continuation = 0x0
    case text = 0x1
    case binary = 0x2
    case close = 0x8
    case ping = 0x9
    case pong = 0xA

    var isControl: Bool {
        switch self {
        case .close, .ping, .pong:
            true
        case .continuation, .text, .binary:
            false
        }
    }
}

/// A WebSocket task's connection: its stream connecting, then the opening handshake, then open until the task sends
/// its close frame, then closed.
enum WebSocketTaskState {
    case connecting
    case handshaking
    case opened
    case closing
    case closed
}

// ThreadableWebSocketChannel::CloseEventCode's values, which WebSocketTaskCurl.cpp's static_asserts pin.
private let closeEventCodeNotSpecified: Int32 = -1
private let closeEventCodeNoStatusRcvd: Int32 = 1005
private let closeEventCodeAbnormalClosure: Int32 = 1006
private let closeEventCodeTLSHandshake: Int32 = 1015

/// The frame at the start of the received bytes, inflated: its values, its payload and its length in the buffer. The
/// payload is a copy of the buffer's bytes, or, for a compressed frame, the inflated bytes the framer's result owns.
struct WebSocketTaskFrame {
    var opCode: UInt8
    var isFinal: Bool
    var reserved2: Bool
    var reserved3: Bool
    var isMasked: Bool
    var frameLength: Int
    var isInflated = false
    var copied: [UInt8] = []
    var inflated = WebCore.WebSocketDeflateFramerResult()

    /// `body` with the payload.
    func withPayload<Result>(_ body: (Span<UInt8>) -> Result) -> Result {
        if isInflated {
            return withBytes(inflated.payload, body)
        }
        return body(copied.span)
    }
}

/// What the bytes received start with: a frame that is not all there yet, one that breaks the protocol (and why), or a
/// frame.
enum WebSocketTaskParse {
    case incomplete
    case failed(WTF.String)
    case frame(WebSocketTaskFrame)
}

/// A WebSocket task's connection state and frames: the bytes received and not yet handled, the fragmented message
/// being received, the closing handshake in both directions, and what the task does with each frame.
///
/// Its C++ entry, `WebSocketTask`, is the stream's client and keeps the stream, the channel, the opening handshake and
/// the deflate framer. It calls these on the main thread, where the stream's scheduler delivers to it, and keeps
/// itself alive for each call.
@_expose(Cxx)
public final class WebSocketTaskImpl {
    private var state = WebSocketTaskState.connecting

    private var receiveBuffer: [UInt8] = []
    private var shouldDiscardReceivedData = false

    private var hasContinuousFrame = false
    private var continuousFrameOpCode = WebSocketTaskOpCode.continuation
    private var continuousFrameData: [UInt8] = []

    private var receivedClosingHandshake = false
    private var closeEventCode = closeEventCodeNotSpecified
    private var closeEventReason = WTF.String()

    private var didSendClosingHandshake = false
    private var receivedDidFail = false

    /// A task's state before its stream opens.
    public init() {
    }

    // MARK: Receiving

    // webSocketTaskDidReceiveData.
    fileprivate func didReceiveData(_ task: WebKit.WebSocketTask, _ data: Span<UInt8>) {
        if state == .connecting || state == .closed {
            return
        }

        if data.isEmpty {
            task.didClose(closeEventCodeAbnormalClosure, WTF.String())
            return
        }

        if shouldDiscardReceivedData || receivedClosingHandshake {
            return
        }

        if !appendReceivedBuffer(data) {
            task.fail(WTF.String("Ran out of memory while receiving WebSocket data."))
            return
        }

        if state == .handshaking {
            var handshake = WebKit.WebSocketTaskHandshakeResult()
            task.validateOpeningHandshake(receiveBuffer.span, &handshake)
            if handshake.headerLength > 0 {
                skipReceivedBuffer(handshake.headerLength)
            }
            if handshake.hasFailed {
                task.fail(handshake.error)
                return
            }
            if !handshake.isComplete {
                return
            }
            state = .opened
        }

        if let error = receiveFrames(task) {
            task.fail(error)
        }
    }

    private func appendReceivedBuffer(_ data: Span<UInt8>) -> Bool {
        if receiveBuffer.count.addingReportingOverflow(data.count).overflow {
            return false
        }

        receiveBuffer.reserveCapacity(receiveBuffer.count &+ data.count)
        for index in data.indices {
            receiveBuffer.append(data[index])
        }
        return true
    }

    private func skipReceivedBuffer(_ length: Int) {
        receiveBuffer.removeFirst(length)
    }

    private func parseReceivedFrame(_ task: WebKit.WebSocketTask) -> WebSocketTaskParse {
        // A span of a class's stored property lasts only for the access, so the frame is parsed in a local buffer,
        // which goes back once it is parsed. Parsing calls nothing that reaches this class.
        var buffer = exchange(&receiveBuffer, with: [])
        defer {
            receiveBuffer = exchange(&buffer, with: [])
        }
        var bytes = buffer.mutableSpan
        let parsed = WebCore.WebSocketFrame.parseFrame(&bytes)
        if parsed.result == WebCore.WebSocketFrame.FrameIncomplete {
            return .incomplete
        }
        if parsed.result == WebCore.WebSocketFrame.FrameError {
            return .failed(parsed.errorString)
        }

        let opCode = UInt8(truncatingIfNeeded: parsed.opCode.rawValue)
        let start = Int(parsed.payloadOffset)
        let payload = bytes.span.extracting(start..<(start &+ Int(parsed.payloadLength)))
        var frame = WebSocketTaskFrame(
            opCode: opCode,
            isFinal: parsed.final,
            reserved2: parsed.reserved2,
            reserved3: parsed.reserved3,
            isMasked: parsed.masked,
            frameLength: Int(parsed.frameLength)
        )
        if parsed.compress {
            // The result owns the inflated bytes: the frame keeps it, and nothing copies them.
            let result = task.inflateFrame(opCode, true, payload)
            if !result.succeeded {
                return .failed(result.failureReason)
            }
            frame.isInflated = true
            frame.inflated = consume result
        } else {
            frame.copied.reserveCapacity(payload.count)
            for index in payload.indices {
                frame.copied.append(payload[index])
            }
        }
        return .frame(frame)
    }

    // The frames at the start of the received bytes, each handled and dropped, until one is incomplete; nil, or why
    // a frame breaks the protocol.
    private func receiveFrames(_ task: WebKit.WebSocketTask) -> WTF.String? {
        while !receiveBuffer.isEmpty && !shouldDiscardReceivedData && !receivedClosingHandshake {
            let frame: WebSocketTaskFrame
            switch parseReceivedFrame(task) {
            case .incomplete:
                return nil
            case .failed(let error):
                return error
            case .frame(let parsed):
                frame = parsed
            }

            let error = frame.withPayload { payload in
                validateFrame(frame, payload.count)
            }
            if let error {
                return error
            }

            let opCode = WebSocketTaskOpCode(rawValue: frame.opCode) ?? .continuation
            if !frame.isFinal || opCode == .continuation {
                if opCode != .continuation {
                    hasContinuousFrame = true
                    continuousFrameOpCode = opCode
                }

                frame.withPayload { payload in
                    continuousFrameData.reserveCapacity(continuousFrameData.count &+ payload.count)
                    for index in payload.indices {
                        continuousFrameData.append(payload[index])
                    }
                }

                if frame.isFinal {
                    let message = continuousFrameData
                    didReceiveFrame(task, continuousFrameOpCode, message.span)
                    hasContinuousFrame = false
                    continuousFrameData.removeAll()
                }
            } else {
                frame.withPayload { payload in
                    didReceiveFrame(task, opCode, payload)
                }
            }

            if !receiveBuffer.isEmpty {
                skipReceivedBuffer(frame.frameLength)
            }
        }

        return nil
    }

    private func validateFrame(_ frame: WebSocketTaskFrame, _ payloadLength: Int) -> WTF.String? {
        let error = webSocketTaskFrameValidationError(
            frame.opCode,
            frame.isFinal,
            frame.reserved2,
            frame.reserved3,
            frame.isMasked,
            payloadLength,
            hasContinuousFrame
        )
        return error.isNull() ? nil : error
    }

    // What the task does with a whole frame or message (WebSocketTask::didReceiveData's dispatch).
    private func didReceiveFrame(_ task: WebKit.WebSocketTask, _ opCode: WebSocketTaskOpCode, _ data: Span<UInt8>) {
        switch opCode {
        case .text:
            let message = WebKit.webSocketTaskStringFromUTF8(data)
            if !message.isNull() {
                task.didReceiveTextFrame(message)
            } else {
                task.fail(WTF.String("Could not decode a text frame as UTF-8."))
            }

        case .binary:
            task.didReceiveBinaryFrame(data)

        case .close:
            if data.isEmpty {
                closeEventCode = closeEventCodeNoStatusRcvd
            } else if data.count == 1 {
                closeEventCode = closeEventCodeAbnormalClosure
                task.fail(WTF.String("Received a broken close frame containing an invalid size body."))
                return
            } else {
                closeEventCode = Int32(data[0]) << 8 | Int32(data[1])
                if closeEventCode == closeEventCodeNoStatusRcvd
                    || closeEventCode == closeEventCodeAbnormalClosure
                    || closeEventCode == closeEventCodeTLSHandshake
                {
                    closeEventCode = closeEventCodeAbnormalClosure
                    task.fail(WTF.String("Received a broken close frame containing a reserved status code."))
                    return
                }
            }
            closeEventReason = WebKit.webSocketTaskStringFromUTF8(data.count >= 3 ? data.extracting(2...) : Span())

            receivedClosingHandshake = true
            let code = closeEventCode
            let reason = closeEventReason
            sendClosingHandshakeIfNeeded(task, code, reason)
            task.didClose(code, reason)

        case .ping:
            if !sendFrame(task, .pong, data) {
                task.fail(WTF.String("Failed to send WebSocket frame."))
            }

        case .continuation, .pong:
            break
        }
    }

    // MARK: Sending

    // webSocketTaskSendMessage.
    fileprivate func sendMessage(_ task: WebKit.WebSocketTask, _ opCode: WebSocketTaskOpCode, _ data: Span<UInt8>) {
        if state != .opened {
            return
        }

        // A failed frame has failed the task already.
        _ = sendFrame(task, opCode, data)
    }

    // Sends a final frame of `data`, unless the task sent its close frame; false when the framer fails, which fails
    // the task.
    private func sendFrame(
        _ task: WebKit.WebSocketTask,
        _ opCode: WebSocketTaskOpCode,
        _ data: Span<UInt8>
    ) -> Bool {
        if didSendClosingHandshake {
            return true
        }

        let deflated = task.deflateFrame(opCode.rawValue, data)
        if !deflated.succeeded {
            task.fail(deflated.failureReason)
            return false
        }
        if deflated.payloadChanged {
            // The result owns the deflated bytes.
            withBytes(deflated.payload) { payload in
                task.sendFrame(opCode.rawValue, true, payload)
            }
        } else {
            task.sendFrame(opCode.rawValue, false, data)
        }
        return true
    }

    // Sends the task's close frame, with `code` and `reason` unless the server closed first or no code was given, once.
    private func sendClosingHandshakeIfNeeded(_ task: WebKit.WebSocketTask, _ code: Int32, _ reason: WTF.String) {
        if didSendClosingHandshake {
            return
        }

        var payload: [UInt8] = []
        if !receivedClosingHandshake && code != closeEventCodeNotSpecified {
            let status = UInt16(truncatingIfNeeded: code)
            payload.append(UInt8(truncatingIfNeeded: status >> 8))
            payload.append(UInt8(truncatingIfNeeded: status))
            let utf8 = WebKit.webSocketTaskUTF8(reason)
            withBytes(utf8) { utf8 in
                for index in utf8.indices {
                    payload.append(utf8[index])
                }
            }
        }

        if !sendFrame(task, .close, payload.span) {
            task.fail(WTF.String("Failed to send WebSocket frame."))
        }

        state = .closing
        didSendClosingHandshake = true
    }

    // MARK: Connecting and closing

    /// The state side of `WebSocketTask::didOpen`: whether the stream opened while the task was connecting, which
    /// starts the opening handshake.
    public func didOpenStream() -> Bool {
        if state != .connecting {
            return false
        }

        state = .handshaking
        return true
    }

    /// Whether the task's stream has not opened yet.
    public func isConnecting() -> Bool {
        state == .connecting
    }

    /// `WebSocketTask::close`: closes a task that has not finished its opening handshake at once, and an open one with
    /// its close frame.
    public func close(_ task: WebKit.WebSocketTask, _ code: Int32, _ reason: consuming WTF.String) {
        switch state {
        case .connecting, .handshaking:
            task.didClose(closeEventCodeAbnormalClosure, WTF.String())
        case .opened, .closing:
            sendClosingHandshakeIfNeeded(task, code, reason)
        case .closed:
            break
        }
    }

    /// The state side of `WebSocketTask::didClose`: closes the task, and whether it was not closed already.
    public func didClose() -> Bool {
        if state == .closed {
            return false
        }

        state = .closed
        return true
    }

    // MARK: Failing

    /// The frame side of `WebSocketTask::didFail`: stops handling received bytes, and whether the task had not failed
    /// already.
    public func didFail() -> Bool {
        if receivedDidFail {
            return false
        }

        receivedDidFail = true
        shouldDiscardReceivedData = true
        receiveBuffer.removeAll() // Save memory.
        hasContinuousFrame = false
        continuousFrameData.removeAll()
        return true
    }
}

/// `WebSocketTask::didReceiveData`, once the task is past connecting and the stream has bytes.
///
/// `data` is the bytes the stream received, which the caller's SharedBuffer owns and keeps, unchanged and at its
/// length, until this returns. Nothing this calls writes them. Any byte is a valid UInt8.
///
/// FIXME: Receive the bytes as a Span once Swift can take a std::span safely (rdar://186723514).
@_expose(Cxx)
func webSocketTaskDidReceiveData(_ impl: WebSocketTaskImpl, _ task: WebKit.WebSocketTask, _ data: WTF.SpanUInt8) {
    let bytes = unsafe Span<UInt8>(_unsafeCxxSpan: data)
    impl.didReceiveData(task, bytes)
}

/// `WebSocketTask::sendString` and `sendData`: sends a final text or binary frame of `data`.
///
/// Sends nothing unless the task is open and has not sent its close frame. A framer failure fails the task.
///
/// `data` is the message's bytes, which the caller keeps, unchanged and at its length, until this returns. Nothing
/// this calls writes them. Any byte is a valid UInt8.
///
/// FIXME: Receive the bytes as a Span once Swift can take a std::span safely (rdar://186723514).
@_expose(Cxx)
func webSocketTaskSendMessage(
    _ impl: WebSocketTaskImpl,
    _ task: WebKit.WebSocketTask,
    _ rawOpCode: UInt8,
    _ data: WTF.SpanUInt8
) {
    let bytes = unsafe Span<UInt8>(_unsafeCxxSpan: data)
    guard let opCode = WebSocketTaskOpCode(rawValue: rawOpCode) else {
        preconditionFailure("The task sends only text and binary messages.")
    }
    impl.sendMessage(task, opCode, bytes)
}

// The stream starts on creation, and the task has nothing to suspend or cancel.
extension WebKit.WebSocketTask {
    /// `WebSocketTask::cancel`: nothing to do.
    @cxx
    @implementation
    public func cancel() {
    }

    /// `WebSocketTask::resume`: nothing to do.
    @cxx
    @implementation
    public func resume() {
    }
}

/// `body` with the bytes of `vector`, which the caller's value owns and keeps, unchanged and at its length, for the
/// call: `body` gets a Span, which cannot outlive it, and calls nothing that reaches `vector`.
private func withBytes<Result>(_ vector: borrowing WTF.VectorUInt8, _ body: (Span<UInt8>) -> Result) -> Result {
    let bytes = unsafe Span<UInt8>(_unsafeCxxSpan: vector.span())
    return body(bytes)
}

/// Why a frame the server sent breaks the protocol, or a null string when the frame is valid.
///
/// `hasContinuousFrame` is whether a fragmented data message is still unfinished.
private func webSocketTaskFrameValidationError(
    _ rawOpCode: UInt8,
    _ isFinal: Bool,
    _ reserved2: Bool,
    _ reserved3: Bool,
    _ isMasked: Bool,
    _ payloadLength: Int,
    _ hasContinuousFrame: Bool
) -> WTF.String {
    guard let opCode = WebSocketTaskOpCode(rawValue: rawOpCode) else {
        return webSocketTaskMessage(WTF.String("Unrecognized frame opcode: "), UInt64(rawOpCode))
    }

    if reserved2 || reserved3 {
        var message = WTF.StringBuilder()
        message.append(WTF.String("One or more reserved bits are on: reserved2 = "))
        message.append(WTF.String.number(UInt64(reserved2 ? 1 : 0)))
        message.append(WTF.String(", reserved3 = "))
        message.append(WTF.String.number(UInt64(reserved3 ? 1 : 0)))
        return message.toStringCopy()
    }

    if isMasked {
        return WTF.String("A server must not mask any frames that it sends to the client.")
    }

    // All control frames must not be fragmented.
    if opCode.isControl && !isFinal {
        return webSocketTaskMessage(WTF.String("Received fragmented control frame: opcode = "), UInt64(rawOpCode))
    }

    // All control frames must have a payload of 125 bytes or less, which means the frame must not contain
    // the "extended payload length" field.
    if opCode.isControl && WebCore.WebSocketFrame.needsExtendedLengthField(payloadLength) {
        var message = WTF.StringBuilder()
        message.append(WTF.String("Received control frame having too long payload: "))
        message.append(WTF.String.number(UInt64(payloadLength)))
        message.append(WTF.String(" bytes"))
        return message.toStringCopy()
    }

    // A new data frame is received before the previous continuous frame finishes.
    // Note that control frames are allowed to come in the middle of continuous frames.
    if hasContinuousFrame && opCode != .continuation && !opCode.isControl {
        return WTF.String("Received new data frame but previous continuous frame is unfinished.")
    }

    // An unexpected continuation frame is received without any leading frame.
    if !hasContinuousFrame && opCode == .continuation {
        return WTF.String("Received unexpected continuation frame.")
    }

    return WTF.String()
}

private func webSocketTaskMessage(_ text: consuming WTF.String, _ number: UInt64) -> WTF.String {
    var message = WTF.StringBuilder()
    message.append(text)
    message.append(WTF.String.number(number))
    return message.toStringCopy()
}
