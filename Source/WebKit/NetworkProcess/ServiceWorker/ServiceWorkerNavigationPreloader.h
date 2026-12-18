/*
 * Copyright (C) 2021 Apple Inc. All rights reserved.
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

#include "DownloadID.h"
#include "NetworkCache.h"
#include "NetworkLoad.h"
#include "NetworkLoadClient.h"
#include "NetworkLoadParameters.h"
#include "PrivateRelayed.h"
#include "SwiftStateKey.h"
#include <WebCore/NavigationPreloadState.h>
#include <wtf/CheckedPtr.h>
#include <wtf/RawPointer.h>
#include <wtf/StringPrintStream.h>
#include <wtf/TZoneMallocInlines.h> // NOLINT
#include <wtf/WeakPtr.h>

namespace WebCore {
class NetworkLoadMetrics;
class FragmentedSharedBuffer;
}

namespace WebKit {

class DownloadManager;
class NetworkSession;

class SWIFT_PRIVATE_FILEID("WebKit/ServiceWorkerFetchTask.swift") ServiceWorkerNavigationPreloader final : public NetworkLoadClient, public RefCounted<ServiceWorkerNavigationPreloader>, public SwiftStateKey {
    WTF_MAKE_TZONE_ALLOCATED_INLINE(ServiceWorkerNavigationPreloader);
    WTF_OVERRIDE_DELETE_FOR_CHECKED_PTR(ServiceWorkerNavigationPreloader);
public:
    using FragmentedSharedBufferRefPtr = RefPtr<WebCore::FragmentedSharedBuffer>;

    static Ref<ServiceWorkerNavigationPreloader> create(NetworkSession& session, NetworkLoadParameters&& parameters, const WebCore::NavigationPreloadState& state, bool shouldCaptureExtraNetworkLoadMetrics)
    {
        return adoptRef(*new ServiceWorkerNavigationPreloader(session, WTF::move(parameters), state, shouldCaptureExtraNetworkLoadMetrics));
    }
    ~ServiceWorkerNavigationPreloader() { swiftDestroy(); }

    SWIFT_UNSAFE void ref() const final { RefCounted::ref(); }
    SWIFT_UNSAFE void deref() const final { RefCounted::deref(); }

    void cancel();

    const WebCore::ResourceError& error() const LIFETIME_BOUND { return m_error; }
    const WebCore::ResourceResponse& response() const LIFETIME_BOUND { return m_response; }
    const WebCore::NetworkLoadMetrics& networkLoadMetrics() const LIFETIME_BOUND { return m_networkLoadMetrics; }
    bool isServiceWorkerNavigationPreloadEnabled() const { return m_state.enabled; }
    bool didReceiveResponseOrError() const { return m_didReceiveResponseOrError; }

    struct SwiftCachedEntry {
        bool needsValidation { false };
        WebCore::ResourceResponse response;
        RefPtr<WebCore::FragmentedSharedBuffer> buffer;
    };
    using CacheRetrieveCallbackArgument = WTF::MoveOnlyArgument<CompletionHandler<void(std::optional<SwiftCachedEntry>)>>;
    static bool retrieveFromCache(NetworkSession&, const WebCore::ResourceRequest&, const NetworkCache::OptionalFrameID&, const NetworkCache::OptionalAppBoundDomain&, bool allowPrivacyProxy, NetworkCache::NetworkCacheAdvancedPrivacyProtections, CacheRetrieveCallbackArgument);

    bool convertToDownload(DownloadID, WebCore::ResourceRequest, WebCore::ResourceResponse);

    MonotonicTime startTime() const { return m_startTime; }

private:
    template<typename Session>
    ServiceWorkerNavigationPreloader(Session& session, NetworkLoadParameters&& parameters, const WebCore::NavigationPreloadState& state, bool shouldCaptureExtraNetworkLoadMetrics)
        : m_session(session)
        , m_parameters(WTF::move(parameters))
        , m_state(state)
        , m_shouldCaptureExtraNetworkLoadMetrics(shouldCaptureExtraNetworkLoadMetrics)
        , m_startTime(MonotonicTime::now())
    {
        swiftStart();
    }

    // NetworkLoadClient.
    void didSendData(uint64_t bytesSent, uint64_t totalBytesToBeSent) final { }
    bool isSynchronous() const final { return false; }
    bool isAllowedToAskUserForCredentials() const final { return false; }
    void willSendRedirectedRequest(WebCore::ResourceRequest&&, WebCore::ResourceRequest&&, WebCore::ResourceResponse&& response, CompletionHandler<void(WebCore::ResourceRequest&&)>&& completionHandler) final
    {
        didReceiveResponse(WTF::move(response), PrivateRelayed::No, [weakThis = WeakPtr { *this }, completionHandler = WTF::move(completionHandler)](auto) mutable {
            completionHandler({ });
            if (RefPtr protectedThis = weakThis)
                protectedThis->didComplete();
        });
    }
    void didReceiveResponse(WebCore::ResourceResponse&& response, PrivateRelayed, ResponseCompletionHandler&& completionHandler) final
    {
        m_responseCompletionHandler = WTF::move(completionHandler);
        handleDidReceiveResponse(WTF::move(response));
    }
    void didReceiveBuffer(const WebCore::FragmentedSharedBuffer& buffer) final { swiftDidReceiveBuffer(buffer); }
    void swiftDidReceiveBuffer(const WebCore::FragmentedSharedBuffer&);
    void didFinishLoading(const WebCore::NetworkLoadMetrics& metrics) final { swiftDidFinishLoading(WebCore::NetworkLoadMetrics { metrics }); }
    void didFailLoading(const WebCore::ResourceError& error) final { swiftDidFailLoading(WebCore::ResourceError { error }); }
    bool shouldCaptureExtraNetworkLoadMetrics() const final { return m_shouldCaptureExtraNetworkLoadMetrics; }

    Ref<NetworkLoad> createNetworkLoad(NetworkLoadParameters parameters, NetworkSession& session) { return NetworkLoad::create(*this, WTF::move(parameters), session); }

    static void convertNetworkLoadToDownloadForSwift(DownloadID, NetworkLoad&, ResponseCompletionHandler&&, const WebCore::ResourceRequest&, const WebCore::ResourceResponse&);

    void swiftStart();
    void swiftDestroy();
    void swiftDidFinishLoading(WebCore::NetworkLoadMetrics);
    void swiftDidFailLoading(WebCore::ResourceError);
    void handleDidReceiveResponse(WebCore::ResourceResponse);
    void didComplete();
    void finishCacheBodyDelivery(RefPtr<WebCore::FragmentedSharedBuffer>);

    WeakPtr<ServiceWorkerNavigationPreloader> weakPtrForSwift() { return *this; }
    ResponseCompletionHandler takeResponseCompletionHandler() { return std::exchange(m_responseCompletionHandler, { }); }
    void deliverCacheResponse(WebCore::ResourceResponse response, RefPtr<WebCore::FragmentedSharedBuffer> body)
    {
        didReceiveResponse(WTF::move(response), PrivateRelayed::No, [body = WTF::move(body), weakThis = WeakPtr { *this }](auto) mutable {
            if (RefPtr protectedThis = weakThis)
                protectedThis->finishCacheBodyDelivery(WTF::move(body));
        });
        didComplete();
    }

    WeakPtr<NetworkSession> m_session;
    NetworkLoadParameters m_parameters;
    WebCore::NavigationPreloadState m_state;

    WebCore::NetworkLoadMetrics m_networkLoadMetrics;
    WebCore::ResourceResponse m_response;
    ResponseCompletionHandler m_responseCompletionHandler;
    WebCore::ResourceError m_error;

    bool m_shouldCaptureExtraNetworkLoadMetrics { false };
    bool m_didReceiveResponseOrError { false };
    MonotonicTime m_startTime;
};

} // namespace WebKit
