/*
 * Copyright (C) 2022 Sony Interactive Entertainment Inc.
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

#include "NetworkLoadForward.h"
#include "NetworkSessionCurl.h"
#include "WebSocketTask.h"
#include <WebCore/CurlStream.h>
#include <WebCore/ResourceRequest.h>
#include <WebCore/ThreadableWebSocketChannel.h>
#include <WebCore/WebSocketDeflateFramer.h>
#include <WebCore/WebSocketFrame.h>
#include <wtf/TZoneMalloc.h>
#include <wtf/ThreadSafeWeakPtr.h>
#include <wtf/text/StringView.h>

namespace WebKit {
class WebSocketTask;
}

namespace WebCore {
class CertificateInfo;
class CurlStreamScheduler;
class SharedBuffer;
class WebSocketHandshake;
struct ClientOrigin;
}

namespace WebKit {

class NetworkSocketChannel;
#ifndef __swift__
class WebSocketTaskImpl;
#endif
struct SessionSet;

// What the opening handshake read from the received bytes: how many it took (the server's handshake response, which
// the task then drops from its buffer), and whether the handshake is complete or failed, and why.
struct WebSocketTaskHandshakeResult {
    size_t headerLength { 0 };
    bool isComplete { false };
    bool hasFailed { false };
    String error;
};

// The frame at the start of the received bytes, inflated: incomplete, failed (and why), or its values, a copy of its
// payload and its length in the buffer.
struct WebSocketTaskReceivedFrame {
    bool isIncomplete { false };
    bool hasFailed { false };
    String error;
    uint8_t opCode { WebCore::WebSocketFrame::OpCodeInvalid };
    bool isFinal { false };
    bool reserved2 { false };
    bool reserved3 { false };
    bool isMasked { false };
    size_t frameLength { 0 };
    Vector<uint8_t> payload;
};

// The text of a frame's UTF-8 bytes: empty when there are none, null when they are not UTF-8.
inline String webSocketTaskStringFromUTF8(std::span<const uint8_t> bytes NOESCAPE)
{
    return bytes.size() ? String::fromUTF8(bytes) : emptyString();
}
inline Vector<uint8_t> webSocketTaskUTF8(const String& string)
{
    Vector<uint8_t> bytes;
    bytes.append(makeUTF8CString(string).span());
    return bytes;
}

class WebSocketTask : public ThreadSafeRefCountedAndCanMakeThreadSafeWeakPtr<WebSocketTask>, public WebCore::CurlStream::Client {
    WTF_MAKE_TZONE_ALLOCATED(WebSocketTask);
public:
    static Ref<WebSocketTask> create(NetworkSocketChannel&, WebPageProxyIdentifier, const WebCore::ResourceRequest&, const String& protocol, const WebCore::ClientOrigin&);
    virtual ~WebSocketTask();

    void sendString(std::span<const uint8_t>, CompletionHandler<void()>&&);
    void sendData(std::span<const uint8_t>, CompletionHandler<void()>&&);
    void close(int32_t code, const String& reason);

    void cancel();
    void resume();

    NetworkSessionCurl* networkSession();
    SessionSet* sessionSet() { return nullptr; }

    WebPageProxyIdentifier webPageProxyID() const { return m_webProxyPageID; }

    const WebCore::SecurityOriginData& topOrigin() const LIFETIME_BOUND { return m_topOrigin; }

    // What WebSocketTaskImpl (WebSocketTaskCurl.swift), which keeps the connection's state and handles the frames, asks
    // of the connection.
    void validateOpeningHandshake(std::span<const uint8_t> receivedData NOESCAPE, WebSocketTaskHandshakeResult&);
    void parseReceivedFrame(std::span<uint8_t> receivedData NOESCAPE, WebSocketTaskReceivedFrame&);
    bool sendFrameData(uint8_t opCode, std::span<const uint8_t> payload NOESCAPE, String& failureReason);
    void didReceiveTextFrame(const String&);
    void didReceiveBinaryFrame(std::span<const uint8_t> payload NOESCAPE);
    void fail(const String& reason) { didFail(String { reason }); }
    void didClose(int32_t code, const String& reason);

private:
    WebSocketTask(NetworkSocketChannel&, WebPageProxyIdentifier, const WebCore::ResourceRequest&, const String& protocol, const WebCore::ClientOrigin&);

    void didOpen(WebCore::CurlStreamID) final;
    void didSendData(WebCore::CurlStreamID, size_t) final { };
    void didReceiveData(WebCore::CurlStreamID, const WebCore::SharedBuffer&) final;
    void didFail(WebCore::CurlStreamID, int errorCode, WebCore::CertificateInfo&&) final;

    void tryServerTrustEvaluation(WebCore::AuthenticationChallenge&&, String&&);

    void didFail(String&& reason);

    bool isStreamInvalidated() { return m_streamID == WebCore::invalidCurlStreamID; }
    void destructStream();

    WeakPtr<NetworkSocketChannel> m_channel;
    WebPageProxyIdentifier m_webProxyPageID;
    WebCore::ResourceRequest m_request;
    String m_protocol;
    WebCore::SecurityOriginData m_topOrigin;

    WebCore::CurlStreamScheduler& m_scheduler;
    WebCore::CurlStreamID m_streamID { WebCore::invalidCurlStreamID };

    std::unique_ptr<WebCore::WebSocketHandshake> m_handshake;
    WebCore::WebSocketDeflateFramer m_deflateFramer;

    // The Swift class, which Swift sees as an incomplete class of its own: a C++ declaration of the Swift class's
    // name would shadow it there.
#ifndef __swift__
    using Impl = WebSocketTaskImpl;
#else
    class Impl;
#endif
    // The connection's state, the received bytes, the fragmented message being received and the closing handshake:
    // WebSocketTaskImpl's.
    std::unique_ptr<Impl, SwiftImplDeleter<Impl>> m_impl;
};

} // namespace WebKit
