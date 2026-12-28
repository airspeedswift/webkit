/*
 * Copyright (C) 2019 Apple Inc. All rights reserved.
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

#include "NetworkSocketChannel.h"
#include "NetworkTaskCocoa.h"
#include "SwiftStateKey.h"
#include "WebPageProxyIdentifier.h"
#include <WebCore/FrameIdentifier.h>
#include <WebCore/PageIdentifier.h>
#include <WebCore/SecurityOriginData.h>
#include <wtf/CompletionHandler.h>
#include <wtf/RefCountable.h>
#include <wtf/RetainPtr.h>
#include <wtf/TZoneMalloc.h>
#include <wtf/ThreadSafeWeakPtr.h>
#include <wtf/WeakPtr.h>

OBJC_CLASS NSURLSessionWebSocketTask;

namespace WebKit {
class WebSocketTask;

// The completion handler of a send, which the Swift entry takes and calls once the SDK has sent the message.
using WebSocketTaskVoidHandlerArgument = WTF::MoveOnlyArgument<CompletionHandler<void()>>;
}

namespace WebCore {
class ResourceResponse;
class ResourceRequest;
struct ClientOrigin;
enum class IsInitiatedByWorker : bool;
}

namespace WebKit {
class NetworkSession;
class NetworkSessionCocoa;
class NetworkSocketChannel;

class SWIFT_PRIVATE_FILEID("WebKit/WebSocketTask.swift") SWIFT_NONSENDABLE WebSocketTask : public ThreadSafeRefCountedAndCanMakeThreadSafeWeakPtr<WebSocketTask>, public NetworkTaskCocoa, public SwiftStateKey {
    WTF_MAKE_TZONE_ALLOCATED(WebSocketTask);
public:
    static RefPtr<WebSocketTask> create(NetworkSocketChannel&, WebPageProxyIdentifier, std::optional<WebCore::FrameIdentifier>, std::optional<WebCore::PageIdentifier>, const WebCore::ResourceRequest&, const WebCore::ClientOrigin&, RetainPtr<NSURLSessionWebSocketTask>&&, WebCore::StoredCredentialsPolicy, WebCore::IsInitiatedByWorker);
    ~WebSocketTask();

    void sendString(std::span<const uint8_t>, CompletionHandler<void()>&&);
    void sendData(std::span<const uint8_t>, CompletionHandler<void()>&&);
    void close(int32_t code, String reason);

    void didConnect(String);
    void didClose(unsigned short code, String reason);

    void cancel();
    void resume();

    typedef uint64_t TaskIdentifier;
    TaskIdentifier identifier() const;

    NODELETE NetworkSessionCocoa* networkSession();
    NetworkSocketChannel* channel() const { return m_channel.get(); }

    std::optional<WebCore::FrameIdentifier> frameID() const final { return m_frameID; }
    std::optional<WebCore::PageIdentifier> pageID() const final { return m_pageID; }
    std::optional<WebPageProxyIdentifier> webPageProxyID() const final { return m_webProxyPageID; }
    bool isInitiatedByWorker() const final;
    String partition() const { return m_partition; }
    const WebCore::SecurityOriginData& topOrigin() const LIFETIME_BOUND { return m_topOrigin; }

private:
    void initializeState(NetworkSessionCocoa&, std::optional<WebPageProxyIdentifier>);
    static void destroyState(uint64_t swiftKey);

    WebSocketTask(NetworkSocketChannel&, WebPageProxyIdentifier, std::optional<WebCore::FrameIdentifier>, std::optional<WebCore::PageIdentifier>, const WebCore::ResourceRequest&, const WebCore::ClientOrigin&, RetainPtr<NSURLSessionWebSocketTask>&&, WebCore::StoredCredentialsPolicy, WebCore::IsInitiatedByWorker);

    // Swift sends the message, and calls the handler once the SDK has sent it.
    void sendTextMessage(CFStringRef WTF_NONNULL text, WebSocketTaskVoidHandlerArgument);
    void sendBinaryMessage(CFDataRef WTF_NONNULL message, WebSocketTaskVoidHandlerArgument);

    void readNextMessage();
    void reportHandshakeRequest();

    // FIXME: The one channel call kept in C++: didReceiveBinaryData is private and a private member gets no Span overload in Swift.
    void channelDidReceiveBinaryData(CFDataRef WTF_NONNULL message);

    NSURLSessionTask* task() const final;
    WebCore::StoredCredentialsPolicy storedCredentialsPolicy() const final { return m_storedCredentialsPolicy; }

    WeakPtr<NetworkSocketChannel> m_channel;
    const RetainPtr<NSURLSessionWebSocketTask> m_task;
    Markable<WebPageProxyIdentifier> m_webProxyPageID;
    std::optional<WebCore::FrameIdentifier> m_frameID;
    std::optional<WebCore::PageIdentifier> m_pageID;
    String m_partition;
    WebCore::StoredCredentialsPolicy m_storedCredentialsPolicy { WebCore::StoredCredentialsPolicy::DoNotUse };
    WebCore::SecurityOriginData m_topOrigin;
    WebCore::IsInitiatedByWorker m_isInitiatedByWorker;
} DERIVED_CLASS_SWIFT_SHARED_REFERENCE(refWebSocketTask, derefWebSocketTask);

} // namespace WebKit

#if !ENABLE(SWIFT_BASE_CLASS_ANNOTATIONS)
SWIFT_UNSAFE inline void refWebSocketTask(WebKit::WebSocketTask* WTF_NONNULL task)
{
    task->ref();
}

SWIFT_UNSAFE inline void derefWebSocketTask(WebKit::WebSocketTask* WTF_NONNULL task)
{
    task->deref();
}
#endif
