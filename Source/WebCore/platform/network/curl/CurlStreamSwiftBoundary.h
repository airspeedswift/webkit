/*
 * Copyright (C) 2026 Apple Inc. All rights reserved.
 *
 * Redistribution and use in source and binary forms, with or without
 * modification, are permitted provided that the following conditions
 * are met:
 * 1. Redistributions of source code must retain the above copyright
 *    notice, this list of conditions and the following disclaimer.
 * 2. Redistributions in binary form must reproduce the above copyright
 *    notice, this list of conditions and the following disclaimer in the
 *    documentation and/or other materials provided with the distribution.
 *
 * THIS SOFTWARE IS PROVIDED BY APPLE INC. AND ITS CONTRIBUTORS ``AS IS''
 * AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO,
 * THE IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR
 * PURPOSE ARE DISCLAIMED. IN NO EVENT SHALL APPLE INC. OR ITS CONTRIBUTORS
 * BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR
 * CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF
 * SUBSTITUTE GOODS OR SERVICES; LOSS OF USE, DATA, OR PROFITS; OR BUSINESS
 * INTERRUPTION) HOWEVER CAUSED AND ON ANY THEORY OF LIABILITY, WHETHER IN
 * CONTRACT, STRICT LIABILITY, OR TORT (INCLUDING NEGLIGENCE OR OTHERWISE)
 * ARISING IN ANY WAY OUT OF THE USE OF THIS SOFTWARE, EVEN IF ADVISED OF
 * THE POSSIBILITY OF SUCH DAMAGE.
 */

#pragma once

// The WebSocket streams' Swift boundary. Each stream's state and its connect-only easy handle are CurlStreamImpl's
// (CurlStream.swift), on the stream thread (CurlStreamScheduler.swift): the Swift reaches the handle by its identifier,
// and a stream's client by the stream's identifier. Swift imports this header with CurlSwiftBoundary.h.

#include "CertificateInfo.h"
#include "CurlSwiftBoundary.h"
#include "CurlSwiftBoundaryTypes.h"
#include <curl/curl.h>
#include <span>
#include <wtf/StdLibExtras.h>
#include <wtf/SwiftBridging.h>

namespace WebCore {

// The stream thread, which runs the streams' Swift (curlStreamThreadMain). Unsafe in Swift: a second thread would use
// the streams' handles from two threads; only CurlStreamWorker starts it, after the last one has ended.
SWIFT_UNSAFE CurlSchedulerThread curlCreateStreamThread();

// The URL a stream connects to, from its UTF-8 bytes, with ws and wss as http and https.
URL curlStreamURL(std::span<const uint8_t> utf8 NOESCAPE);

// Waits up to 20 ms for one of the sockets to be ready, with select(), whose FD_SET and FD_ISSET are macros. Each
// socket's event bits are in, 2 to wait to write as well as to read; out, 1 readable, 2 writable and 4 an exception
// (CurlStreamImpl's events).
void curlStreamWaitForSockets(std::span<const curl_socket_t> sockets NOESCAPE, std::span<uint8_t> events NOESCAPE);

// curl_easy_send, curl_easy_recv and the active socket of the stream's easy handle, by its identifier;
// CURLE_FAILED_INIT where there is none. The handle is not thread-safe: only its stream calls these, on the stream's
// thread, so they are unsafe in Swift. With NOESCAPE, Swift gets overloads that take a Span and a MutableSpan.
SWIFT_UNSAFE CURLcode curlStreamActiveSocket(CurlTransferIdentifier, curl_socket_t&);
SWIFT_UNSAFE CURLcode curlStreamSend(CurlTransferIdentifier, std::span<const uint8_t> buffer NOESCAPE, size_t& bytesSent);
SWIFT_UNSAFE CURLcode curlStreamReceive(CurlTransferIdentifier, std::span<uint8_t> buffer NOESCAPE, size_t& bytesReceived);

// The stream's client calls, on the main thread, for the stream the identifier (a CurlStreamID) names; nothing where
// the stream has gone. The error code is a CURLcode; the received bytes are copied.
void curlStreamNotifyDidOpen(uint16_t streamID);
void curlStreamNotifyDidFail(uint16_t streamID, int errorCode, const CertificateInfo&);
void curlStreamNotifyDidSendData(uint16_t streamID, size_t length);
void curlStreamNotifyDidReceiveData(uint16_t streamID, std::span<const uint8_t> bytes NOESCAPE);

} // namespace WebCore
