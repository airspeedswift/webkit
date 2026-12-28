/*
 * Copyright (C) 2016-2018 Apple Inc. All rights reserved.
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

#import "config.h"
#import "WebSocketTaskCocoa.h"

#import "NetworkSessionCocoa.h"
#import "NetworkSocketChannel.h"
#import <Foundation/NSURLSession.h>
#import <WebCore/ClientOrigin.h>
#import <WebCore/ResourceRequest.h>
#import <WebCore/ResourceResponse.h>
#import <WebCore/ThreadableWebSocketChannel.h>
#import <pal/spi/cf/CFNetworkSPI.h>
#import <wtf/BlockPtr.h>
#import <wtf/TZoneMallocInlines.h>
#import <wtf/cocoa/SpanCocoa.h>

namespace WebKit {

using namespace WebCore;

WTF_MAKE_TZONE_ALLOCATED_IMPL(WebSocketTask);

RefPtr<WebSocketTask> WebSocketTask::create(NetworkSocketChannel& channel, WebPageProxyIdentifier webProxyPageID, std::optional<WebCore::FrameIdentifier> frameID, std::optional<WebCore::PageIdentifier> pageID, const WebCore::ResourceRequest& request, const WebCore::ClientOrigin& clientOrigin, RetainPtr<NSURLSessionWebSocketTask>&& task, WebCore::StoredCredentialsPolicy storedCredentialsPolicy, IsInitiatedByWorker isInitiatedByWorker)
{
    if (!channel.session())
        return nullptr;
    return adoptRef(*new WebSocketTask(channel, webProxyPageID, frameID, pageID, request, clientOrigin, WTF::move(task), storedCredentialsPolicy, isInitiatedByWorker));
}

WebSocketTask::WebSocketTask(NetworkSocketChannel& channel, WebPageProxyIdentifier webProxyPageID, std::optional<FrameIdentifier> frameID, std::optional<PageIdentifier> pageID, const WebCore::ResourceRequest& request, const WebCore::ClientOrigin& clientOrigin, RetainPtr<NSURLSessionWebSocketTask>&& task, WebCore::StoredCredentialsPolicy storedCredentialsPolicy, WebCore::IsInitiatedByWorker isInitiatedByWorker)
    : NetworkTaskCocoa(protect(*channel.session()))
    , m_channel(channel)
    , m_task(WTF::move(task))
    , m_webProxyPageID(webProxyPageID)
    , m_frameID(frameID)
    , m_pageID(pageID)
    , m_partition(request.cachePartition())
    , m_storedCredentialsPolicy(storedCredentialsPolicy)
    , m_isInitiatedByWorker(isInitiatedByWorker)
{
    initializeState(*networkSession(), webProxyPageID);

    // We use topOrigin in case of service worker websocket connections, for which pageID does not link to a real page.
    // In that case, let's only call the callback for same origin loads.
    if (clientOrigin.topOrigin == clientOrigin.clientOrigin)
        m_topOrigin = clientOrigin.topOrigin;

    auto thirdPartyCookieBlockingDecision = WebCore::ThirdPartyCookieBlockingDecision::None;
    if (storedCredentialsPolicy == WebCore::StoredCredentialsPolicy::EphemeralStateless)
        thirdPartyCookieBlockingDecision = WebCore::ThirdPartyCookieBlockingDecision::All;
    else if (CheckedPtr session = networkSession(); CheckedPtr networkStorageSession = session ? session->networkStorageSession() : nullptr)
        thirdPartyCookieBlockingDecision = networkStorageSession->thirdPartyCookieBlockingDecisionForRequest(request, frameID, webPageProxyID(), shouldRelaxThirdPartyCookieBlocking(), NetworkSession::isRequestToKnownCrossSiteTracker(request), m_isInitiatedByWorker == IsInitiatedByWorker::Yes);
    if (NetworkStorageSession::shouldBlockCookies(thirdPartyCookieBlockingDecision))
        blockCookies();

    // Enforcing SameSite cookie policy for WebSocket upgrade requests, independently of ITP.
    updateTaskWithFirstPartyForSameSiteCookies(m_task.get(), request);

    readNextMessage();

#if ENABLE(OPT_IN_PARTITIONED_COOKIES) && defined(CFN_COOKIE_ACCEPTS_POLICY_PARTITION) && CFN_COOKIE_ACCEPTS_POLICY_PARTITION
    updateTaskWithStoragePartitionIdentifier(request);
#endif
}

WebSocketTask::~WebSocketTask()
{
    destroyState(swiftKey());
}

void WebSocketTask::sendString(std::span<const uint8_t> utf8String, CompletionHandler<void()>&& callback)
{
    RetainPtr text = adoptNS([[NSString alloc] initWithBytes:utf8String.data() length:utf8String.size() encoding:NSUTF8StringEncoding]);
    if (!text) {
        callback();
        return;
    }
    sendTextMessage(bridge_cast(text.get()), WTF::move(callback));
}

void WebSocketTask::sendData(std::span<const uint8_t> data, CompletionHandler<void()>&& callback)
{
    sendBinaryMessage(bridge_cast(toNSData(data).get()), WTF::move(callback));
}

// The Swift close writes CloseEventCodeNotSpecified as -1 (WebSocketTask.swift).
static_assert(WebCore::ThreadableWebSocketChannel::CloseEventCodeNotSpecified == -1);
static_assert(WebCore::ThreadableWebSocketChannel::CloseEventCodeAbnormalClosure == 1006);

void WebSocketTask::channelDidReceiveBinaryData(CFDataRef data)
{
    protect(m_channel)->didReceiveBinaryData(span(bridge_cast(data)));
}

NetworkSessionCocoa* WebSocketTask::networkSession()
{
    return downcast<NetworkSessionCocoa>(m_channel->session());
}

NSURLSessionTask* WebSocketTask::task() const
{
    return m_task.get();
}

}
