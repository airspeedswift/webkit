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

internal import WebCore_Private.CurlSwiftBoundary

// A WebSocket stream: its connect-only easy handle, its send queue, and its sends and receives over the handle.
// CurlStreamWorker (CurlStreamScheduler.swift) makes, uses and drops it, only on the stream thread, the one thread
// that uses the handle; the stream's client is reached by the stream's identifier (CurlStreamSwiftBoundary.cpp).
final class CurlStreamImpl {
    static let receiveBufferSize = 16 * 1024

    // The socket events the stream thread waits on and finds (curlStreamWaitForSockets).
    static let readableEvent: UInt8 = 1 << 0
    static let writableEvent: UInt8 = 1 << 1
    static let exceptionEvent: UInt8 = 1 << 2

    private let streamID: UInt16
    // The easy handle, nil once it is closed or failed, or when it failed to connect.
    private var handle: CurlStreamHandle?
    // The messages not yet sent, the first one from sendBufferOffset.
    private var sendBuffers: [[UInt8]] = []
    private var sendBufferOffset = 0
    // What a receive is given to fill, kept for the stream's life.
    private var receiveBuffer = [UInt8](repeating: 0, count: CurlStreamImpl.receiveBufferSize)

    // Connects, with ws and wss as http and https, and tells the client the stream opened or failed.
    init(streamID: UInt16, url: borrowing [UInt8], disableServerTrustEvaluation: Bool, localhostAlias: Bool) {
        self.streamID = streamID
        guard
            let handle = CurlStreamHandle(
                url: WebCore.curlStreamURL(url.span),
                disableServerTrustEvaluation: disableServerTrustEvaluation,
                enableLocalhostAlias: localhostAlias
            )
        else {
            // As curl_easy_perform fails without a handle.
            WebCore.curlStreamNotifyDidFail(streamID, Int32(CURLE_BAD_FUNCTION_ARGUMENT.rawValue), WebCore.CertificateInfo())
            return
        }
        self.handle = handle
        let errorCode = handle.perform()
        guard errorCode == CURLE_OK else {
            fail(Int32(errorCode.rawValue))
            return
        }
        WebCore.curlStreamNotifyDidOpen(streamID)
    }

    var hasDataToSend: Bool {
        !sendBuffers.isEmpty
    }

    // Nothing is sent or received after this.
    private func closeHandle() {
        handle = nil
    }

    // Drops the handle, and tells the client the error code (a CURLcode) and the handle's certificate info.
    private func fail(_ errorCode: Int32) {
        guard let handle else {
            return
        }
        self.handle = nil
        WebCore.curlStreamNotifyDidFail(streamID, errorCode, handle.certificateInfo() ?? WebCore.CertificateInfo())
    }

    // The handle's socket, for the stream thread to wait on; nil where there is no handle, or where curl has no
    // socket for it, which fails the stream.
    func monitoredSocket() -> curl_socket_t? {
        guard let identifier = handle?.identifier else {
            return nil
        }

        var socket = curl_socket_t()
        let errorCode = Self.activeSocket(identifier, &socket)
        guard errorCode == CURLE_OK else {
            fail(Int32(errorCode.rawValue))
            return nil
        }
        return socket
    }

    // Receives, then sends, as the stream thread found the handle's socket ready to; a receive that fails sends
    // nothing. A failure fails the stream.
    func tryToTransfer(_ events: UInt8) {
        if events & (Self.readableEvent | Self.exceptionEvent) != 0 {
            let errorCode = tryToReceive()
            guard errorCode == Int32(CURLE_OK.rawValue) else {
                fail(errorCode)
                return
            }
        }

        if events & Self.writableEvent != 0 {
            let errorCode = tryToSend()
            if errorCode != Int32(CURLE_OK.rawValue) {
                fail(errorCode)
            }
        }
    }

    func send(_ bytes: [UInt8]) {
        guard handle != nil else {
            return
        }
        sendBuffers.append(bytes)
    }

    // The next bytes of the first message, as many as curl takes. The libcurl code to fail the stream with, or
    // CURLE_OK (also when curl would block).
    func tryToSend() -> Int32 {
        guard let identifier = handle?.identifier, !sendBuffers.isEmpty else {
            return Int32(CURLE_OK.rawValue)
        }

        let length = sendBuffers[0].count
        var bytesSent = 0
        let errorCode = Self.send(identifier, sendBuffers[0], from: sendBufferOffset, &bytesSent)
        guard errorCode == CURLE_OK else {
            return errorCode == CURLE_AGAIN ? Int32(CURLE_OK.rawValue) : Int32(errorCode.rawValue)
        }

        sendBufferOffset += bytesSent
        if sendBufferOffset >= length {
            sendBuffers.removeFirst()
            sendBufferOffset = 0
        }

        WebCore.curlStreamNotifyDidSendData(streamID, bytesSent)
        return Int32(CURLE_OK.rawValue)
    }

    // The bytes curl has received, for the client; a receive of 0 bytes is the peer closing the connection, which
    // closes the handle. The libcurl code to fail the stream with, or CURLE_OK (also when curl would block).
    func tryToReceive() -> Int32 {
        guard let identifier = handle?.identifier else {
            return Int32(CURLE_OK.rawValue)
        }

        var bytesReceived = 0
        let errorCode = Self.receive(identifier, into: &receiveBuffer, &bytesReceived)
        guard errorCode == CURLE_OK else {
            return errorCode == CURLE_AGAIN ? Int32(CURLE_OK.rawValue) : Int32(errorCode.rawValue)
        }

        Self.notifyDidReceiveData(streamID, receiveBuffer, count: bytesReceived)

        // 0 bytes indicates a closed connection.
        if bytesReceived == 0 {
            closeHandle()
        }
        return Int32(CURLE_OK.rawValue)
    }

    // Each call below is on the stream's own handle, on the stream thread (above).

    // Safe: curl writes the socket only during the call.
    private static func activeSocket(_ identifier: WebCore.CurlTransferIdentifier, _ socket: inout curl_socket_t) -> CURLcode {
        unsafe WebCore.curlStreamActiveSocket(identifier, &socket)
    }

    // Safe: curl reads the bytes only during the call.
    private static func send(
        _ identifier: WebCore.CurlTransferIdentifier,
        _ bytes: borrowing [UInt8],
        from offset: Int,
        _ bytesSent: inout Int
    ) -> CURLcode {
        unsafe WebCore.curlStreamSend(identifier, bytes.span.extracting(offset...), &bytesSent)
    }

    // Safe: curl writes at most the buffer's count, only during the call.
    private static func receive(
        _ identifier: WebCore.CurlTransferIdentifier,
        into bytes: inout [UInt8],
        _ bytesReceived: inout Int
    ) -> CURLcode {
        var buffer = bytes.mutableSpan
        return unsafe WebCore.curlStreamReceive(identifier, &buffer, &bytesReceived)
    }

    private static func notifyDidReceiveData(_ streamID: UInt16, _ bytes: borrowing [UInt8], count: Int) {
        WebCore.curlStreamNotifyDidReceiveData(streamID, bytes.span.extracting(..<count))
    }
}

// The stream stays on the stream thread (above).
@available(*, unavailable)
extension CurlStreamImpl: Sendable {}
