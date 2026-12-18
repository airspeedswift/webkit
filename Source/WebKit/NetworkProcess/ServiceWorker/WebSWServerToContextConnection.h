/*
 * Copyright (C) 2017-2026 Apple Inc. All rights reserved.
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

#include "Connection.h"
#include "MessageReceiver.h"
#include "MessageSender.h"
#include "MessageSenderInlines.h" // NOLINT
#include "NetworkProcessProxyMessages.h"
#include "ServiceWorkerFetchTask.h"
#include "SharedPreferencesForWebProcess.h"
#include "SwiftStateKey.h"
#include "Untrusted.h"
#include "WebPageProxyIdentifier.h"
#include "WebSWContextManagerConnectionMessages.h"
#include <WebCore/PendingStreamState.h>
#include <WebCore/SWServer.h>
#include <WebCore/SWServerToContextConnection.h>
#include <WebCore/SWServerWorker.h>
#include <WebCore/ServiceWorkerClientData.h>
#include <wtf/SwiftBridging.h>
#include <wtf/TZoneMalloc.h>
#include <wtf/ThreadSafeWeakPtr.h>
#include <wtf/URLHash.h>
#include <wtf/WeakPtr.h>

namespace WebCore {
struct FetchOptions;
struct MessageWithMessagePorts;
class PendingStreamState;
class ResourceRequest;
class Site;
}

namespace IPC {
class FormDataReference;
}

namespace PAL {
class SessionID;
}

namespace WebKit {

class NetworkConnectionToWebProcess;
class NetworkProcess;
class NetworkResourceLoader;
class ServiceWorkerDownloadTask;
class WebSWServerConnection;

class SWIFT_PRIVATE_FILEID("WebKit/WebSWServerToContextConnection.swift") WebSWServerToContextConnection final : public WebCore::SWServerToContextConnection, public IPC::MessageSender, public IPC::MessageReceiver, public SwiftStateKey {
    WTF_MAKE_TZONE_ALLOCATED_INLINE(WebSWServerToContextConnection);
public:
    USING_CAN_MAKE_WEAKPTR(WebCore::SWServerToContextConnection);

    template<typename Connection = NetworkConnectionToWebProcess>
    static Ref<WebSWServerToContextConnection> create(Connection& connection, WebPageProxyIdentifier webPageProxyID, WebCore::Site&& registrableDomain, std::optional<WebCore::ScriptExecutionContextIdentifier> serviceWorkerPageIdentifier, WebCore::SWServer& server, WebCore::CrossOriginEmbedderPolicyValue crossOriginEmbedderPolicy)
    {
        Ref contextConnection = adoptRef(*new WebSWServerToContextConnection(connection, webPageProxyID, WTF::move(registrableDomain), serviceWorkerPageIdentifier, server));
        contextConnection->didInitialize(crossOriginEmbedderPolicy);
        return contextConnection;
    }
    ~WebSWServerToContextConnection()
    {
        willDestroy();
    }

    SWIFT_UNSAFE void ref() const final { WebCore::SWServerToContextConnection::ref(); }
    SWIFT_UNSAFE void deref() const final { WebCore::SWServerToContextConnection::deref(); }

    void stop();

    NODELETE IPC::Connection* ipcConnection() const
    {
        IGNORE_CLANG_WARNINGS_BEGIN("return-stack-address")
        return protectedIPCConnection().get();
        IGNORE_CLANG_WARNINGS_END
    }
    RefPtr<IPC::Connection> protectedIPCConnection() const; // NOLINT
    bool isServerContextConnection() const;

    void didReceiveMessage(IPC::Connection&, IPC::Decoder&) final;
    void startFetch(ServiceWorkerFetchTask&);
    void didReceiveFetchTaskMessage(IPC::Connection& connection, IPC::Decoder& decoder)
    {
        if (RefPtr fetch = fetchTaskForMessage(decoder.destinationID()))
            fetch->didReceiveMessage(connection, decoder);
    }

    void setThrottleState(bool isThrottleable);
    bool isThrottleable() const { return m_isThrottleable; }

    void registerFetch(ServiceWorkerFetchTask&);
    void unregisterFetch(ServiceWorkerFetchTask&);
    void registerDownload(ServiceWorkerDownloadTask&);
    void unregisterDownload(ServiceWorkerDownloadTask&);

    WebCore::ProcessIdentifier webProcessIdentifier() const final { return m_webProcessIdentifier; }
    RefPtr<NetworkProcess> protectedNetworkProcess(); // NOLINT

    void didFinishActivation(WebCore::ServiceWorkerIdentifier);
    void terminateIdleServiceWorkers();

#if ENABLE(CONTENT_EXTENSIONS)
    void reportNetworkUsageToWorkerClient(const WebCore::ScriptExecutionContextIdentifier, uint64_t bytesTransferredOverNetworkDelta) final;
#endif

    NODELETE std::optional<SharedPreferencesForWebProcess> sharedPreferencesForWebProcess() const;

    using WeakDownloadTask = ThreadSafeWeakPtr<ServiceWorkerDownloadTask>;
    using WeakSelf = WeakPtr<WebSWServerToContextConnection>;
    using FirePushEventReplyCallback = CompletionHandler<void(FirePushEventReply)>;

    static WebCore::ClientOrigin workerOrigin(const WebCore::SWServerWorker& worker) { return worker.origin(); }
    static URL registrationScopeURL(const WebCore::SWServerWorker& worker) { return worker.registrationKey().scope(); }
    static void setMostRecentWebPushInteractionTime(NetworkSession& session, WebCore::RegistrableDomain domain, CompletionHandler<void()> cb)
    {
        if (RefPtr stats = session.resourceLoadStatistics())
            stats->setMostRecentWebPushInteractionTime(WTF::move(domain), WTF::move(cb));
        else
            cb();
    }
    void setPendingStreamDataAvailableHandler(WebCore::PendingStreamState& state, WebCore::FetchIdentifier fetchID)
    {
        state.setDataAvailableHandler([weakThis = WeakPtr { *this }, fetchID] mutable {
            if (RefPtr protectedThis = weakThis)
                protectedThis->pendingStreamDataAvailable(fetchID);
        });
    }
    void pendingStreamDataAvailable(WebCore::FetchIdentifier);
    void convertFetchTaskToDownload(NetworkResourceLoader&, DownloadID, NetworkSession&, WebCore::ServiceWorkerIdentifier, WebCore::SWServerConnectionIdentifier, WebCore::FetchIdentifier, const WebCore::ResourceRequest&, const WebCore::ResourceResponse&);
    static bool takeAvailablePendingChunks(WebCore::PendingStreamState& state, Vector<Ref<WebCore::SharedBuffer>>& outChunks, bool& outIsFinished)
    {
        auto pair = state.takeAvailableChunks();
        if (!pair)
            return false;
        while (!pair->first.isEmpty())
            outChunks.append(pair->first.takeFirst());
        outIsFinished = pair->second;
        return true;
    }
    using SharedBufferRefVector = Vector<Ref<WebCore::SharedBuffer>>;

private:
    template<typename Connection>
    WebSWServerToContextConnection(Connection& connection, WebPageProxyIdentifier webPageProxyID, WebCore::Site&& site, std::optional<WebCore::ScriptExecutionContextIdentifier> serviceWorkerPageIdentifier, WebCore::SWServer& server)
        : WebCore::SWServerToContextConnection(server, WTF::move(site), serviceWorkerPageIdentifier)
        , m_webProcessIdentifier(connection.webProcessIdentifier())
        , m_connection(connection)
        , m_webPageProxyID(webPageProxyID)
    {
    }

    void didInitialize(WebCore::CrossOriginEmbedderPolicyValue);
    void willDestroy();
    RefPtr<ServiceWorkerFetchTask> fetchTaskForMessage(uint64_t destinationID);

    IPC::Connection* messageSenderConnection() const final { return ipcConnection(); }
    uint64_t messageSenderDestinationID() const final { return 0; }

    void findClientByVisibleIdentifier(WebCore::ServiceWorkerIdentifier identifier, String clientIdentifier, CompletionHandler<void(std::optional<WebCore::ServiceWorkerClientData>&&)>&& callback) { WebCore::SWServerToContextConnection::findClientByVisibleIdentifier(identifier, WTF::move(clientIdentifier), WTF::move(callback)); }
    void matchAll(WebCore::ServiceWorkerIdentifier identifier, WebCore::ServiceWorkerClientQueryOptions&& options, CompletionHandler<void(Vector<WebCore::ServiceWorkerClientData>&&)>&& callback) { WebCore::SWServerToContextConnection::matchAll(identifier, WTF::move(options), WTF::move(callback)); }
    void claim(WebCore::ServiceWorkerIdentifier identifier, CompletionHandler<void(std::optional<WebCore::ExceptionData>&&)>&& callback) { WebCore::SWServerToContextConnection::claim(identifier, WTF::move(callback)); }

    void installServiceWorkerContext(WebCore::ServiceWorkerContextDataArgument, WebCore::ServiceWorkerData, String userAgent, WebCore::WorkerThreadMode, OptionSet<WebCore::AdvancedPrivacyProtections>) final;
    void updateAppInitiatedValue(WebCore::ServiceWorkerIdentifier, WebCore::LastNavigationWasAppInitiated) final;
    void fireInstallEvent(WebCore::ServiceWorkerIdentifier) final;
    void fireActivateEvent(WebCore::ServiceWorkerIdentifier) final;
    void terminateWorker(WebCore::ServiceWorkerIdentifier) final;
    void didSaveScriptsToDisk(WebCore::ServiceWorkerIdentifier serviceWorkerIdentifier, const WebCore::ScriptBuffer& script, const MemoryCompactRobinHoodHashMap<URL, WebCore::ScriptBuffer>& importedScripts) final
    {
#if ENABLE(SHAREABLE_RESOURCE) && PLATFORM(COCOA)
        auto scriptToSend = script.containsSingleFileMappedSegment() ? script : WebCore::ScriptBuffer();
        HashMap<URL, WebCore::ScriptBuffer> importedScriptsToSend;
        for (auto& pair : importedScripts) {
            if (pair.value.containsSingleFileMappedSegment())
                importedScriptsToSend.add(pair.key, pair.value);
        }
        if (scriptToSend || !importedScriptsToSend.isEmpty())
            send(Messages::WebSWContextManagerConnection::DidSaveScriptsToDisk { serviceWorkerIdentifier, scriptToSend, importedScriptsToSend });
#else
        UNUSED_PARAM(serviceWorkerIdentifier);
        UNUSED_PARAM(script);
        UNUSED_PARAM(importedScripts);
#endif
    }
    void firePushEvent(WebCore::ServiceWorkerIdentifier, std::optional<Vector<uint8_t>>, std::optional<WebCore::NotificationPayload>, FirePushEventCallbackArgument) final;
    void fireNotificationEvent(WebCore::ServiceWorkerIdentifier, WebCore::NotificationData, WebCore::NotificationEventType, WebCore::BoolCompletionHandlerArgument) final;
    void fireBackgroundFetchEvent(WebCore::ServiceWorkerIdentifier, WebCore::BackgroundFetchInformation, WebCore::BoolCompletionHandlerArgument) final;
    void fireBackgroundFetchClickEvent(WebCore::ServiceWorkerIdentifier, WebCore::BackgroundFetchInformation, WebCore::BoolCompletionHandlerArgument) final;
    void connectionIsNoLongerNeeded() final;
    void terminateDueToUnresponsiveness() final;
    void openWindow(WebCore::ServiceWorkerIdentifier identifier, URL url, OpenWindowCallback&& callback) final { openWindowImpl(identifier, WTF::move(url), WTF::move(callback)); }
    void openWindowImpl(WebCore::ServiceWorkerIdentifier, URL, OpenWindowCallbackArgument);
    void setInspectable(WebCore::ServiceWorkerIsInspectable) final;

    void sendFirePushEvent(WebCore::ServiceWorkerIdentifier id, const std::optional<Vector<uint8_t>>& data, std::optional<WebCore::NotificationPayload> payload, FirePushEventReplyCallback callback)
    {
        std::optional<std::span<const uint8_t>> ipcData;
        if (data)
            ipcData = data->span();
        sendWithAsyncReply(Messages::WebSWContextManagerConnection::FirePushEvent(id, ipcData, WTF::move(payload)), [callback = WTF::move(callback)](bool wasProcessed, std::optional<WebCore::NotificationPayload>&& resultPayload) mutable {
            callback(FirePushEventReply { wasProcessed, WTF::move(resultPayload) });
        });
    }

    bool isWebSWServerToContextConnection() const final { return true; }

    WebCore::ProcessIdentifier m_webProcessIdentifier;
    WeakPtr<NetworkConnectionToWebProcess> m_connection;
    WebPageProxyIdentifier m_webPageProxyID;
    bool m_isThrottleable { true };
    WebCore::ServiceWorkerIsInspectable m_isInspectable { WebCore::ServiceWorkerIsInspectable::Yes };
};

} // namespace WebKit

SPECIALIZE_TYPE_TRAITS_BEGIN(WebKit::WebSWServerToContextConnection)
    static bool isType(const WebCore::SWServerToContextConnection& connection) { return connection.isWebSWServerToContextConnection(); }
SPECIALIZE_TYPE_TRAITS_END()
