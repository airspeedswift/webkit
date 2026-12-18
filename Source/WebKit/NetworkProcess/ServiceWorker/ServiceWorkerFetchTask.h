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

#include "DownloadID.h"
#include "DownloadManager.h"
#include "FormDataReference.h"
#include "NetworkLoad.h"
#include "NetworkSession.h"
#include "ServiceWorkerDownloadTask.h"
#include "ServiceWorkerNavigationPreloader.h"
#include "SharedBufferReference.h"
#include "SharedPreferencesForWebProcess.h"
#include "SwiftStateKey.h"
#include "WebResourceLoaderMessages.h"
#include "WebSWContextManagerConnectionMessages.h"
#include <WebCore/DOMCacheEngine.h>
#include <WebCore/FetchIdentifier.h>
#include <WebCore/ResourceRequest.h>
#include <WebCore/RetrieveRecordsOptions.h>
#include <WebCore/SWServerRegistration.h>
#include <WebCore/ScriptExecutionContextIdentifier.h>
#include <WebCore/ServiceWorkerTypes.h>
#include <WebCore/Timer.h>
#include <pal/SessionID.h>
#include <wtf/RawPointer.h>
#include <wtf/RefCountedAndCanMakeWeakPtr.h>
#include <wtf/RunLoop.h>
#include <wtf/StringPrintStream.h>
#include <wtf/TZoneMallocInlines.h> // NOLINT

namespace WebCore {
class ResourceError;
class ResourceRequest;
class ResourceResponse;
class SWServerRegistration;
}

namespace IPC {
class Connection;
class Decoder;
class FormDataReference;
class SharedBufferReference;
}

namespace WebCore {
class NetworkLoadMetrics;

struct ClientOrigin;
}

namespace WebKit {
class DownloadManager;
class NetworkResourceLoader;
class NetworkSession;
class NetworkStorageManager;
class WebSWServerConnection;
class WebSWServerToContextConnection;

class SWIFT_PRIVATE_FILEID("WebKit/ServiceWorkerFetchTask.swift") ServiceWorkerFetchTask : public RefCountedAndCanMakeWeakPtr<ServiceWorkerFetchTask>, public SwiftStateKey {
    WTF_MAKE_TZONE_ALLOCATED_INLINE(ServiceWorkerFetchTask);
public:
    using ServiceWorkerFetchTaskRef = Ref<ServiceWorkerFetchTask>;
    using ServiceWorkerFetchTaskRefPtr = RefPtr<ServiceWorkerFetchTask>;
    using IPCConnectionRefPtr = RefPtr<IPC::Connection>;
    using NetworkSessionCheckedPtr = CheckedPtr<NetworkSession>;
    using WeakPtrNetworkResourceLoader = WeakPtr<NetworkResourceLoader>;
    using OptionalResourceError = std::optional<WebCore::ResourceError>;
    using OptionalCacheRecord = std::optional<WebCore::DOMCacheEngine::Record>;

    String currentRequestHTTPMethod() const { return m_currentRequest.httpMethod(); }
    static String errorDomainValue(const WebCore::ResourceError& e) { return e.domain(); }

    IPC::FormDataReference currentRequestBody() const { return IPC::FormDataReference { m_currentRequest.httpBody() }; }

    static RefPtr<ServiceWorkerFetchTask> fromNavigationPreloader(WebSWServerConnection&, NetworkResourceLoader&, WebCore::ResourceRequest, NetworkSession*);
    static Ref<ServiceWorkerFetchTask> fromCache(NetworkResourceLoader&, NetworkStorageManager&, WebCore::ResourceRequest, String);
    static Ref<ServiceWorkerFetchTask> create(WebSWServerConnection&, NetworkResourceLoader&, WebCore::ResourceRequest, WebCore::SWServerConnectionIdentifier, WebCore::ServiceWorkerIdentifier, WebCore::SWServerRegistration&, NetworkSession*, bool isWorkerReady, bool shouldRaceNetworkAndFetchHandler);

    static WebCore::RetrieveRecordsOptions makeRetrieveRecordsOptions(WebCore::ResourceRequest req, WebCore::CrossOriginEmbedderPolicy coep, WebCore::DocumentIsolationPolicy dip, RefPtr<WebCore::SecurityOrigin> sourceOrigin)
    {
        return WebCore::RetrieveRecordsOptions { WTF::move(req), coep, dip, sourceOrigin.releaseNonNull() };
    }

    ~ServiceWorkerFetchTask() { cleanup(); }

    void start(WebSWServerToContextConnection&);
    void cancelFromClient();
    void didReceiveMessage(IPC::Connection&, IPC::Decoder&);

    void continueDidReceiveFetchResponse();
    void continueFetchTaskWith(WebCore::ResourceRequest);
    void cancelPendingStreamUpload();

    WebCore::FetchIdentifier fetchIdentifier() const { return m_fetchIdentifier; }
    std::optional<WebCore::ServiceWorkerIdentifier> serviceWorkerIdentifier() const { return m_serviceWorkerIdentifier; }

    NetworkResourceLoader* loader() const;

    WebCore::ResourceRequest takeRequest() { return WTF::move(m_currentRequest); }

    void cannotHandle();
    void contextClosed();

    bool convertToDownload(DownloadID, WebCore::ResourceRequest, WebCore::ResourceResponse);

    NODELETE MonotonicTime startTime() const;

    NODELETE std::optional<SharedPreferencesForWebProcess> sharedPreferencesForWebProcess() const;

    // Public: the Swift compiler crashes serializing a member that takes a private C++ type.
    enum class ShouldSetSource : bool { No, Yes };

private:
    ServiceWorkerFetchTask(WebCore::ResourceRequest&& request, bool shouldRaceNetworkAndFetchHandler)
        : m_fetchIdentifier(WebCore::FetchIdentifier::generate())
        , m_currentRequest(WTF::move(request))
        , m_shouldRaceNetworkAndFetchHandler(shouldRaceNetworkAndFetchHandler)
    {
    }

    static Ref<ServiceWorkerFetchTask> allocate(WebCore::ResourceRequest request, bool shouldRaceNetworkAndFetchHandler)
    {
        return adoptRef(*new ServiceWorkerFetchTask(WTF::move(request), shouldRaceNetworkAndFetchHandler));
    }

    void cleanup();
    void didReceiveRedirectResponse(WebCore::ResourceResponse);
    void didReceiveResponse(WebCore::ResourceResponse, URL firstResponseURL, bool needsContinueDidReceiveResponseMessage);
    void didReceiveData(IPC::SharedBufferReference);
    void didReceiveDataFromPreloader(const WebCore::FragmentedSharedBuffer&);
    NODELETE void didReceiveFormData(IPC::FormDataReference);
    void didFinish(WebCore::NetworkLoadMetrics);
    void didFail(WebCore::ResourceError);
    void didNotHandle();
    void usePreload();

    void processRedirectResponse(WebCore::ResourceResponse, ShouldSetSource);
    void processResponse(WebCore::ResourceResponse, URL firstResponseURL, bool needsContinueDidReceiveResponseMessage, ShouldSetSource);

    void startFetch();

    void timeoutTimerFired();
    void softUpdateIfNeeded();
    void loadResponseFromPreloader();
    void loadBodyFromPreloader();
    void cancelPreloadIfNecessary();
    CheckedPtr<NetworkSession> checkedSession(); // NOLINT
    void preloadResponseIsReady();

    void workerClosed();

    void sendData(WebCore::SharedBuffer&);

    NODELETE RefPtr<IPC::Connection> serviceWorkerConnection();

    void sendNavigationPreloadUpdate();
    void processPreloadResponse();

    void ensureAndStartTimeoutTimer(Seconds timeout)
    {
        if (!m_timeoutTimer)
            lazyInitialize(m_timeoutTimer, makeUnique<WebCore::Timer>(*this, &ServiceWorkerFetchTask::timeoutTimerFired));
        m_timeoutTimer->startOneShot(timeout);
    }
    void stopTimeoutTimer()
    {
        if (m_timeoutTimer)
            m_timeoutTimer->stop();
    }
    bool isTimeoutTimerActive() const { return m_timeoutTimer && m_timeoutTimer->isActive(); }
    WeakPtr<ServiceWorkerFetchTask> weakPtrForSwift() { return *this; }
    static RefPtr<WebCore::SharedBuffer> extractCacheResponseBody(WebCore::DOMCacheEngine::Record record)
    {
        RefPtr<WebCore::SharedBuffer> result;
        WTF::switchOn(WTF::move(record.responseBody), [&](std::nullptr_t) { }, [&](Ref<WebCore::FormData>&&) {
            ASSERT_NOT_REACHED();
            return;
        }, [&](Ref<WebCore::SharedBuffer>&& data) {
            result = WTF::move(data);
        });
        return result;
    }

    WeakPtr<WebSWServerConnection> m_swServerConnection;
    WeakPtr<NetworkResourceLoader> m_loader;
    WeakPtr<WebSWServerToContextConnection> m_serviceWorkerConnection;
    WebCore::FetchIdentifier m_fetchIdentifier;
    Markable<WebCore::SWServerConnectionIdentifier> m_serverConnectionIdentifier;
    Markable<WebCore::ServiceWorkerIdentifier> m_serviceWorkerIdentifier;
    WebCore::ResourceRequest m_currentRequest;
    const std::unique_ptr<WebCore::Timer> m_timeoutTimer;
    Markable<WebCore::ServiceWorkerRegistrationIdentifier> m_serviceWorkerRegistrationIdentifier;
    RefPtr<ServiceWorkerNavigationPreloader> m_preloader;
    const bool m_shouldRaceNetworkAndFetchHandler { false };
    bool m_wasHandled { false };
    bool m_isDone { false };
    bool m_shouldSoftUpdate { false };
    bool m_isLoadingFromPreloader { false };
    std::optional<WebCore::DOMCacheEngine::Record> m_cacheRecord;
};

}
