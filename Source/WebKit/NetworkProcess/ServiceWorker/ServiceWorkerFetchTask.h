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
#include "SharedPreferencesForWebProcess.h"
#include <WebCore/DOMCacheEngine.h>
#include <WebCore/FetchIdentifier.h>
#include <WebCore/ResourceRequest.h>
#include <WebCore/ScriptExecutionContextIdentifier.h>
#include <WebCore/ServiceWorkerTypes.h>
#include <WebCore/Timer.h>
#include <pal/SessionID.h>
#include <wtf/RawPointer.h>
#include <wtf/RefCountedAndCanMakeWeakPtr.h>
#include <wtf/StringPrintStream.h>
#include <wtf/TZoneMalloc.h>

namespace WebCore {
class ResourceError;
class ResourceRequest;
class ResourceResponse;
class SWServerRegistration;

struct RetrieveRecordsOptions;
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
class ServiceWorkerNavigationPreloader;
class WebSWServerConnection;
class WebSWServerToContextConnection;

// The type sharedPreferencesForWebProcess() returns, as ServiceWorkerFetchTask.swift names it. The generated messages
// headers declare it only for receivers with EnabledBy, and without the GPU process (GTK) none of those is visible here.
using OptionalSharedPreferencesForWebProcess = std::optional<SharedPreferencesForWebProcess>;

class SWIFT_PRIVATE_FILEID("WebKit/ServiceWorkerFetchTask.swift") ServiceWorkerFetchTask : public RefCountedAndCanMakeWeakPtr<ServiceWorkerFetchTask> {
    WTF_MAKE_TZONE_ALLOCATED(ServiceWorkerFetchTask);
public:
    static RefPtr<ServiceWorkerFetchTask> fromNavigationPreloader(WebSWServerConnection&, NetworkResourceLoader&, const WebCore::ResourceRequest&, NetworkSession*);
    static Ref<ServiceWorkerFetchTask> fromCache(NetworkResourceLoader&, NetworkStorageManager&, WebCore::ResourceRequest&&, String&&);
    static Ref<ServiceWorkerFetchTask> create(WebSWServerConnection&, NetworkResourceLoader&, WebCore::ResourceRequest&&, WebCore::SWServerConnectionIdentifier, WebCore::ServiceWorkerIdentifier, WebCore::SWServerRegistration&, NetworkSession*, bool isWorkerReady, bool shouldRaceNetworkAndFetchHandler);

    ~ServiceWorkerFetchTask();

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

    bool convertToDownload(DownloadManager&, DownloadID, const WebCore::ResourceRequest&, const WebCore::ResourceResponse&);

    NODELETE MonotonicTime startTime() const;

    NODELETE std::optional<SharedPreferencesForWebProcess> sharedPreferencesForWebProcess() const;

    // Public: the Swift compiler crashes serializing a member that takes a private C++ type.
    enum class ShouldSetSource : bool { No, Yes };

private:
    ServiceWorkerFetchTask(WebSWServerConnection&, NetworkResourceLoader&, WebCore::ResourceRequest&&, WebCore::SWServerConnectionIdentifier, WebCore::ServiceWorkerIdentifier, WebCore::SWServerRegistration&, NetworkSession*, bool isWorkerReady, bool shouldRaceNetworkAndFetchHandler);
    ServiceWorkerFetchTask(WebSWServerConnection&, NetworkResourceLoader&, RefPtr<ServiceWorkerNavigationPreloader>&&);
    ServiceWorkerFetchTask(NetworkResourceLoader&, WebCore::ResourceRequest&&);

    void didReceiveRedirectResponse(WebCore::ResourceResponse);
    void didReceiveResponse(WebCore::ResourceResponse, URL firstResponseURL, bool needsContinueDidReceiveResponseMessage);
    void didReceiveData(IPC::SharedBufferReference);
    void didReceiveDataFromPreloader(const WebCore::FragmentedSharedBuffer&);
    NODELETE void didReceiveFormData(const IPC::FormDataReference&);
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
    NetworkSession* session();
    void preloadResponseIsReady();

    void workerClosed();

    void loadFromCache(NetworkStorageManager&, WebCore::ClientOrigin&&, WebCore::RetrieveRecordsOptions&&, String&&);
    void respondWithCacheResponse(std::optional<WebCore::DOMCacheEngine::Record>&&);
    void finishLoadingWithCacheResponse(WebCore::DOMCacheEngine::Record&&);
    void sendData(WebCore::SharedBuffer&);

    NODELETE RefPtr<IPC::Connection> serviceWorkerConnection();
    template<typename Message> bool sendToClient(Message&&);

    void sendNavigationPreloadUpdate();
    void processPreloadResponse();

    // Swift cannot start, stop or read a WebCore::Timer.
    void startTimeoutTimer();
    void stopTimeoutTimer()
    {
        if (m_timeoutTimer)
            m_timeoutTimer->stop();
    }
    bool isTimeoutTimerActive() const { return m_timeoutTimer && m_timeoutTimer->isActive(); }
    // Swift cannot build the WTF::Function that waitForPreloadResponse() passes.
    void waitForPreloadResponse();
    // Points m_serviceWorkerConnection, a WeakPtr, at the connection, or clears it.
    void setServiceWorkerConnection(WebSWServerToContextConnection*);
    // Swift cannot move a value out of an std::optional.
    bool finishLoadingWithPendingCacheResponse();
    // Swift imports NetworkResourceLoader::parameters() as an unsafe pointer, and cannot pass OriginAccessPatterns or a
    // CORPViolationReportContext pointer.
    std::optional<WebCore::ResourceError> crossOriginResourcePolicyError(const WebCore::ResourceResponse&, const URL& firstResponseURL);
    WebCore::ResourceRequest redirectedCurrentRequest(const WebCore::ResourceResponse&);
    // Swift cannot name these messages, whose arguments have no Swift form.
    void sendDidReceiveData(WebCore::SharedBuffer&);
    void sendDidFinishResourceLoad(const WebCore::NetworkLoadMetrics&);
    // Swift cannot make an ASCIILiteral.
    static WebCore::ResourceError contextClosedError();
    // Swift reads these const references as pointers.
    bool preloadResponseIsSuccessful() const;
    static String mimeType(const WebCore::ResourceResponse&);
    static String errorDomain(const WebCore::ResourceError&);
    // FIXME: (rdar://130765784) Swift takes a foreign reference's address only through unsafeBitCast, which is not
    // memory safe, so it logs it as "%p" through this.
    String logAddress() const { return WTF::toString(RawPointer(this)); } // RELEASE_LOG's "%p" of this.
    // For Swift, which on Windows must not use std::optional<WebCore::SWServerConnectionIdentifier> through CxxOptional.
    uint64_t serverConnectionIdentifierValue() const { return m_serverConnectionIdentifier.value().toUInt64(); }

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
