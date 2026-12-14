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

#include "config.h"
#include "WebSocketTaskCurl.h"

#include "NetworkProcess.h"
#include "NetworkSessionCurl.h"
#include "NetworkSocketChannel.h"
#include "WebKit-Swift.h"
#include <WebCore/AuthenticationChallenge.h>
#include <WebCore/ClientOrigin.h>
#include <WebCore/CurlContext.h>
#include <WebCore/CurlStreamScheduler.h>
#include <WebCore/WebSocketHandshake.h>
#include <wtf/TZoneMallocInlines.h>
#include <wtf/text/MakeString.h>

namespace WebKit {
WTF_MAKE_TZONE_ALLOCATED_IMPL(WebSocketTask);

// The received bytes, the frames' protocol state and what the task does with each frame are WebSocketTaskImpl's
// (WebSocketTaskCurl.swift), which spells these close codes as integers.
static_assert(WebCore::ThreadableWebSocketChannel::CloseEventCodeNotSpecified == -1);
static_assert(WebCore::ThreadableWebSocketChannel::CloseEventCodeNoStatusRcvd == 1005);
static_assert(WebCore::ThreadableWebSocketChannel::CloseEventCodeAbnormalClosure == 1006);
static_assert(WebCore::ThreadableWebSocketChannel::CloseEventCodeTLSHandshake == 1015);

// WebSocketTaskOpCode (WebSocketTaskCurl.swift) spells the frame opcodes as integers.
static_assert(WebCore::WebSocketFrame::OpCodeContinuation == 0x0);
static_assert(WebCore::WebSocketFrame::OpCodeText == 0x1);
static_assert(WebCore::WebSocketFrame::OpCodeBinary == 0x2);
static_assert(WebCore::WebSocketFrame::OpCodeClose == 0x8);
static_assert(WebCore::WebSocketFrame::OpCodePing == 0x9);
static_assert(WebCore::WebSocketFrame::OpCodePong == 0xA);

Ref<WebSocketTask> WebSocketTask::create(NetworkSocketChannel& channel, WebPageProxyIdentifier webProxyPageID, const WebCore::ResourceRequest& request, const String& protocol, const WebCore::ClientOrigin& clientOrigin)
{
    return adoptRef(*new WebSocketTask(channel, webProxyPageID, request, protocol, clientOrigin));
}

WebSocketTask::WebSocketTask(NetworkSocketChannel& channel, WebPageProxyIdentifier webProxyPageID, const WebCore::ResourceRequest& request, const String& protocol, const WebCore::ClientOrigin& clientOrigin)
    : m_channel(channel)
    , m_webProxyPageID(webProxyPageID)
    , m_request(request.isolatedCopy())
    , m_protocol(protocol)
    , m_scheduler(WebCore::CurlContext::singleton().streamScheduler())
    , m_impl(new Impl(Impl::init()))
{
    // We use topOrigin in case of service worker websocket connections, for which pageID does not link to a real page.
    // In that case, let's only call the callback for same origin loads.
    if (clientOrigin.topOrigin == clientOrigin.clientOrigin)
        m_topOrigin = clientOrigin.topOrigin;

    auto localhostAlias = WebCore::CurlStream::LocalhostAlias::Disable;
    if (networkSession() && protect(NetworkProcess::singleton())->localhostAliasesForTesting().contains<StringViewHashTranslator>(m_request.url().host()))
        localhostAlias = WebCore::CurlStream::LocalhostAlias::Enable;

    m_streamID = m_scheduler.createStream(request.url(), *this, WebCore::CurlStream::ServerTrustEvaluation::Enable, localhostAlias);
}

WebSocketTask::~WebSocketTask()
{
    destructStream();
}

void WebSocketTask::sendString(std::span<const uint8_t> utf8, CompletionHandler<void()>&& callback)
{
    webSocketTaskSendMessage(*m_impl, this, WebCore::WebSocketFrame::OpCodeText, utf8);
    callback();
}

void WebSocketTask::sendData(std::span<const uint8_t> data, CompletionHandler<void()>&& callback)
{
    webSocketTaskSendMessage(*m_impl, this, WebCore::WebSocketFrame::OpCodeBinary, data);
    callback();
}

void WebSocketTask::close(int32_t code, const String& reason)
{
    m_impl->close(this, code, reason);
}

NetworkSessionCurl* WebSocketTask::networkSession()
{
    return static_cast<NetworkSessionCurl*>(protect(m_channel)->session());
}

void WebSocketTask::didOpen(WebCore::CurlStreamID)
{
    if (!m_impl->didOpenStream())
        return;

    m_handshake = makeUnique<WebCore::WebSocketHandshake>(m_request.url(), m_protocol, m_request.httpUserAgent(), m_request.httpHeaderField(WebCore::HTTPHeaderName::Origin), m_request.allowCookies(), false);
    m_handshake->reset();
    m_handshake->addExtensionProcessor(m_deflateFramer.createExtensionProcessor());
    m_handshake->setClientHandshakeRequestHeaders(m_request.httpHeaderFields());

    String cookieHeaderField;
    if (m_request.allowCookies()) {
        if (CheckedPtr storageSession = networkSession() ? networkSession()->networkStorageSession() : nullptr) {
            auto includeSecureCookies = m_request.url().protocolIs("wss"_s) ? WebCore::IncludeSecureCookies::Yes : WebCore::IncludeSecureCookies::No;
            cookieHeaderField = storageSession->cookieRequestHeaderFieldValue(m_request.firstPartyForCookies(), WebCore::SameSiteInfo::create(m_request), m_request.url(), std::nullopt, std::nullopt, includeSecureCookies, WebCore::ApplyTrackingPrevention::Yes, WebCore::ShouldRelaxThirdPartyCookieBlocking::No, WebCore::IsKnownCrossSiteTracker::No).first;
        }
    }

    UTF8CString cookieHeader;
    if (!cookieHeaderField.isEmpty())
        cookieHeader = makeUTF8CString(makeString("Cookie: "_s, cookieHeaderField, "\r\n"_s));

    auto originalMessage = m_handshake->clientHandshakeMessage();
    auto handshakeMessageLength = originalMessage.length() + cookieHeader.length();
    auto handshakeMessage = makeUniqueArray<uint8_t>(handshakeMessageLength);

    memcpy(handshakeMessage.get(), originalMessage.data(), originalMessage.length());
    if (!cookieHeader.isNull() && cookieHeader.length()) {
        memcpy(handshakeMessage.get() + originalMessage.length() - 2, cookieHeader.data(), cookieHeader.length());
        memcpy(handshakeMessage.get() + handshakeMessageLength - 2, "\r\n", 2);
    }

    m_scheduler.send(m_streamID, WTF::move(handshakeMessage), handshakeMessageLength);

    // Web Inspector needs the method and headers from the handshake.
    auto handshakeRequest = m_handshake->clientHandshakeRequest([&cookieHeaderField] (const URL&) {
        return cookieHeaderField;
    });
    auto inspectorRequest = m_request;
    inspectorRequest.setHTTPMethod(handshakeRequest.httpMethod());
    inspectorRequest.setHTTPHeaderFields(handshakeRequest.httpHeaderFields());
    protect(m_channel)->didSendHandshakeRequest(WTF::move(inspectorRequest));
}

void WebSocketTask::didReceiveData(WebCore::CurlStreamID, const WebCore::SharedBuffer& buffer)
{
    // Handling the bytes may fail or close the connection, which drops the channel's reference to the task.
    Ref protectedThis { *this };
    webSocketTaskDidReceiveData(*m_impl, this, buffer.span());
}

void WebSocketTask::didFail(WebCore::CurlStreamID, int errorCode, WebCore::CertificateInfo&& certificateInfo)
{
    auto reason = makeString("WebSocket network error: error code "_s, static_cast<uint32_t>(errorCode));

    if (errorCode == CURLE_PEER_FAILED_VERIFICATION && networkSession()) {
        RELEASE_ASSERT(m_impl->isConnecting());
        destructStream();

        tryServerTrustEvaluation({ m_request.url(), WTF::move(certificateInfo), WebCore::ResourceError(errorCode, m_request.url()) }, WTF::move(reason));
        return;
    }

    didFail(WTF::move(reason));
}

void WebSocketTask::tryServerTrustEvaluation(WebCore::AuthenticationChallenge&& challenge, String&& errorReason)
{
    networkSession()->didReceiveChallenge(*this, WTF::move(challenge), [this, errorReason = WTF::move(errorReason)](WebKit::AuthenticationChallengeDisposition disposition, const WebCore::Credential& credential) mutable {
        if (disposition == AuthenticationChallengeDisposition::UseCredential && !credential.isEmpty()) {
            auto localhostAlias = WebCore::CurlStream::LocalhostAlias::Disable;
            if (networkSession() && protect(NetworkProcess::singleton())->localhostAliasesForTesting().contains<StringViewHashTranslator>(m_request.url().host()))
                localhostAlias = WebCore::CurlStream::LocalhostAlias::Enable;

            m_streamID = m_scheduler.createStream(m_request.url(), *this, WebCore::CurlStream::ServerTrustEvaluation::Disable, localhostAlias);
        } else
            didFail(WTF::move(errorReason));
    });
}

void WebSocketTask::validateOpeningHandshake(std::span<const uint8_t> receivedData, WebSocketTaskHandshakeResult& result)
{
    result = { };
    if (!m_handshake || m_handshake->mode() != WebCore::WebSocketHandshake::Incomplete) {
        m_handshake = nullptr;
        result.hasFailed = true;
        result.error = "Unexpected handshakeing condition"_s;
        return;
    }

    auto headerLength = m_handshake->readServerHandshake(receivedData);
    if (headerLength <= 0)
        return;

    // The caller drops the server's handshake response, headerLength bytes, from the received bytes.
    result.headerLength = static_cast<size_t>(headerLength);

    if (m_handshake->mode() != WebCore::WebSocketHandshake::Connected) {
        result.hasFailed = true;
        result.error = m_handshake->failureReason();
        if (!m_handshake->serverHandshakeResponse().isNull()) {
            if (RefPtr channel = m_channel.get())
                channel->didReceiveHandshakeResponse(WebCore::ResourceResponse(m_handshake->serverHandshakeResponse()));
        }
        m_handshake = nullptr;
        return;
    }

    auto serverSetCookie = m_handshake->serverSetCookie();
    if (!serverSetCookie.isEmpty()) {
        if (CheckedPtr storageSession = networkSession() ? networkSession()->networkStorageSession() : nullptr)
            storageSession->setCookiesFromHTTPResponse(m_request.firstPartyForCookies(), m_request.url(), serverSetCookie);
    }

    if (RefPtr channel = m_channel.get()) {
        channel->didConnect(m_handshake->serverWebSocketProtocol(), m_handshake->acceptedExtensions());
        channel->didReceiveHandshakeResponse(WebCore::ResourceResponse(m_handshake->serverHandshakeResponse()));
    }
    m_handshake = nullptr;
    result.isComplete = true;
}

void WebSocketTask::parseReceivedFrame(std::span<uint8_t> receivedData, WebSocketTaskReceivedFrame& result)
{
    result = { };
    WebCore::WebSocketFrame frame;
    const uint8_t* frameEnd;
    auto parseResult = WebCore::WebSocketFrame::parseFrame(receivedData, frame, frameEnd, result.error);
    if (parseResult == WebCore::WebSocketFrame::FrameIncomplete) {
        result.isIncomplete = true;
        return;
    }
    if (parseResult == WebCore::WebSocketFrame::FrameError) {
        result.hasFailed = true;
        return;
    }

    // The inflated payload is the framer's until inflateResult goes: the result takes a copy.
    auto inflateResult = m_deflateFramer.inflate(frame);
    if (!inflateResult->succeeded()) {
        result.hasFailed = true;
        result.error = inflateResult->failureReason();
        return;
    }

    result.opCode = frame.opCode;
    result.isFinal = frame.final;
    result.reserved2 = frame.reserved2;
    result.reserved3 = frame.reserved3;
    result.isMasked = frame.masked;
    result.frameLength = frameEnd - receivedData.data();
    result.payload = frame.payload;
}

bool WebSocketTask::sendFrameData(uint8_t opCode, std::span<const uint8_t> payload, String& failureReason)
{
    WebCore::WebSocketFrame frame(static_cast<WebCore::WebSocketFrame::OpCode>(opCode), true, false, true, payload);

    auto deflateResult = m_deflateFramer.deflate(frame);
    if (!deflateResult->succeeded()) {
        failureReason = deflateResult->failureReason();
        return false;
    }

    Vector<uint8_t> frameData;
    frame.makeFrameData(frameData);

    auto buffer = makeUniqueArray<uint8_t>(frameData.size());
    memcpySpan(unsafeMakeSpan(buffer.get(), frameData.size()), frameData.span());

    m_scheduler.send(m_streamID, WTF::move(buffer), frameData.size());
    return true;
}

void WebSocketTask::didReceiveTextFrame(const String& message)
{
    protect(m_channel)->didReceiveText(message);
}

void WebSocketTask::didReceiveBinaryFrame(std::span<const uint8_t> payload)
{
    protect(m_channel)->didReceiveBinaryData(payload);
}

void WebSocketTask::didFail(String&& reason)
{
    // Stops handling received data (Hybi-10, section 7.1.7), once.
    if (!m_impl->didFail())
        return;

    m_deflateFramer.didFail();

    protect(m_channel)->didReceiveMessageError(WTF::move(reason));
    didClose(WebCore::ThreadableWebSocketChannel::CloseEventCode::CloseEventCodeAbnormalClosure, { });
}

void WebSocketTask::didClose(int32_t code, const String& reason)
{
    destructStream();

    if (!m_impl->didClose())
        return;

    callOnMainRunLoop([weakThis = ThreadSafeWeakPtr { *this }, code, reason] {
        if (RefPtr protectedThis = weakThis.get())
            protect(protectedThis->m_channel)->didClose(code, reason);
    });
}

void WebSocketTask::destructStream()
{
    if (isStreamInvalidated())
        return;

    m_scheduler.destroyStream(m_streamID);
    m_streamID = WebCore::invalidCurlStreamID;
}

} // namespace WebKit
