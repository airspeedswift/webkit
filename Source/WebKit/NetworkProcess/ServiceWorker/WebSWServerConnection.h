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
#include "NetworkProcess.h"
#include "NetworkSession.h"
#include "NetworkStorageManager.h"
#include "RetrieveRecordResponseBodyCallbackIdentifier.h"
#include "ServiceWorkerFetchTask.h"
#include "SwiftStateKey.h"
#include "Untrusted.h"
#include "WebSWClientConnectionMessages.h"
#include "WebSWContextManagerConnectionMessages.h"
#include "WebSWServerToContextConnection.h"
#include <WebCore/BackgroundFetchOptions.h>
#include <WebCore/BackgroundFetchRecordIdentifier.h>
#include <WebCore/BackgroundFetchRequest.h>
#include <WebCore/ClientOrigin.h>
#include <WebCore/CookieChangeSubscription.h>
#include <WebCore/ExceptionOr.h>
#include <WebCore/FetchIdentifier.h>
#include <WebCore/NavigationPreloadState.h>
#include <WebCore/NotificationData.h>
#include <WebCore/ProcessIdentifier.h>
#include <WebCore/PushPermissionState.h>
#include <WebCore/PushSubscriptionData.h>
#include <WebCore/RetrieveRecordsOptions.h>
#include <WebCore/SWRegistrationStore.h>
#include <WebCore/SWServer.h>
#include <WebCore/ServiceWorkerClientData.h>
#include <WebCore/ServiceWorkerContextData.h>
#include <WebCore/ServiceWorkerRoute.h>
#include <WebCore/ServiceWorkerTypes.h>
#include <pal/SessionID.h>
#include <wtf/CompletionHandler.h>
#include <wtf/Forward.h>
#include <wtf/RawPointer.h>
#include <wtf/StringPrintStream.h>
#include <wtf/SwiftBridging.h>
#include <wtf/TZoneMalloc.h>
#include <wtf/WeakPtr.h>

namespace IPC {
class FormDataReference;

template<> struct AsyncReplyError<WebCore::ExceptionOr<bool>> {
    static WebCore::ExceptionOr<bool> create() { return WebCore::Exception { WebCore::ExceptionCode::TypeError, "Internal error"_s }; }
};

}

namespace WebCore {
class ServiceWorkerRegistrationKey;
struct CookieChangeSubscription;
struct ClientOrigin;
struct ExceptionData;
struct MessageWithMessagePorts;
struct ServiceWorkerClientData;
struct ServiceWorkerRoute;
}

namespace WebKit {

class NetworkConnectionToWebProcess;
class NetworkProcess;
class NetworkResourceLoader;
class NetworkSession;
class ServiceWorkerFetchTask;
class WebSWServerToContextConnection;

struct NetworkResourceLoadParameters;
struct SharedPreferencesForWebProcess;

class SWIFT_PRIVATE_FILEID("WebKit/WebSWServerConnection.swift") WebSWServerConnection final : public WebCore::SWServer::Connection, public IPC::MessageSender, public IPC::MessageReceiver, public SwiftStateKey {
    WTF_MAKE_TZONE_ALLOCATED_INLINE(WebSWServerConnection);
public:
    using UntrustedSecurityOriginData = IPC::Untrusted<WebCore::SecurityOriginData>;
    using UntrustedClientOrigin = IPC::Untrusted<WebCore::ClientOrigin>;

    template<typename Connection = NetworkConnectionToWebProcess>
    static Ref<WebSWServerConnection> create(Connection& networkConnectionToWebProcess, WebCore::SWServer& server, IPC::Connection& connection, WebCore::ProcessIdentifier processIdentifier)
    {
        return adoptRef(*new WebSWServerConnection(networkConnectionToWebProcess, server, connection, processIdentifier));
    }
    WebSWServerConnection(const WebSWServerConnection&) = delete;
    ~WebSWServerConnection() final
    {
        willDestroy();
    }

    void ref() const final { WebCore::SWServer::Connection::ref(); }
    void deref() const final { WebCore::SWServer::Connection::deref(); }

    USING_CAN_MAKE_WEAKPTR(WebCore::SWServer::Connection);

    IPC::Connection& ipcConnection() const LIFETIME_BOUND_EXCEPT_IN_SWIFT { return m_contentConnection.get(); }

    void didReceiveMessage(IPC::Connection&, IPC::Decoder&) final;

    NODELETE std::optional<SharedPreferencesForWebProcess> sharedPreferencesForWebProcess() const;

    CheckedPtr<NetworkSession> checkedSession(); // NOLINT
    NODELETE PAL::SessionID sessionID() const;

    RefPtr<ServiceWorkerFetchTask> createFetchTask(NetworkResourceLoader&, WebCore::ResourceRequest);
    void fetchTaskTimedOut(WebCore::ServiceWorkerIdentifier);
    void fetchTaskReceivedMainResourceResponse(std::optional<WebCore::ServiceWorkerIdentifier>, WebCore::ResourceResponse, WebCore::FrameIdentifier);

    void transferServiceWorkerLoadToNewWebProcess(NetworkResourceLoader&, WebCore::SWServerRegistration&, WebCore::ResourceRequest);
    using OptionalGatheredClientData = std::optional<WebCore::SWServer::GatheredClientData>;
    OptionalGatheredClientData gatherClientData(WebCore::ScriptExecutionContextIdentifier);

    void registerServiceWorkerClientInternal(WebCore::ClientOrigin, WebCore::ServiceWorkerClientData, std::optional<WebCore::ServiceWorkerRegistrationIdentifier>, String, WebCore::SWServer::IsBeingCreatedClient);
    void unregisterServiceWorkerClient(WebCore::ScriptExecutionContextIdentifier);

#if ENABLE(CONTENT_EXTENSIONS)
    void reportNetworkUsageToWorkerClient(WebCore::ScriptExecutionContextIdentifier, uint64_t bytesTransferredOverNetworkDelta);
#endif

    using WeakSelf = WeakPtr<WebSWServerConnection>;
    using WeakFetchTask = WeakPtr<ServiceWorkerFetchTask>;
    using NetworkProcessRefPtr = RefPtr<NetworkProcess>;
    using OptionalValidationFailure = std::optional<IPC::ValidationFailure>;
    using OptionalServiceWorkerIdentifier = std::optional<WebCore::ServiceWorkerIdentifier>;
    using UnregisterJobResult = std::expected<bool, WebCore::ExceptionData>;

    static WebSWServerConnection* asWebSWServerConnection(WebCore::SWServer::Connection* c) { return dynamicDowncast<WebSWServerConnection>(c); }
    static WebSWServerToContextConnection* asWebSWServerToContextConnection(WebCore::SWServerToContextConnection* c) { return dynamicDowncast<WebSWServerToContextConnection>(c); }

    static WebCore::ServiceWorkerOrClientData makeWorkerOrClientDataFromWorker(const WebCore::SWServerWorker& w) { return WebCore::ServiceWorkerOrClientData { w.data() }; }
    static WebCore::ServiceWorkerOrClientData makeWorkerOrClientDataFromClient(WebCore::ServiceWorkerClientData d) { return WebCore::ServiceWorkerOrClientData { WTF::move(d) }; }
    static std::optional<WebCore::RouterSourceEnum> routerSourceEnum(const WebCore::RouterSource& s)
    {
        if (auto* value = std::get_if<WebCore::RouterSourceEnum>(&s))
            return *value;
        return std::nullopt;
    }
    static String routerSourceCacheName(const WebCore::RouterSource& s)
    {
        if (auto* dict = std::get_if<WebCore::RouterSourceDict>(&s))
            return dict->cacheName;
        return { };
    }
    static std::optional<WebCore::ScriptExecutionContextIdentifier> asClientID(const WebCore::ServiceWorkerOrClientIdentifier& id)
    {
        if (auto* clientID = std::get_if<WebCore::ScriptExecutionContextIdentifier>(&id))
            return *clientID;
        return std::nullopt;
    }
    static std::optional<WebCore::ServiceWorkerIdentifier> asWorkerID(const WebCore::ServiceWorkerOrClientIdentifier& id)
    {
        if (auto* workerID = std::get_if<WebCore::ServiceWorkerIdentifier>(&id))
            return *workerID;
        return std::nullopt;
    }
    static void recordPendingTransferDestination(NetworkProcess& p, const WebCore::MessagePortIdentifier& id, WebCore::ProcessIdentifier pid) { p.messagePortChannelRegistry().recordPendingTransferDestination(id, pid); }
    static String requestHTTPMethod(const WebCore::ResourceRequest& r) { return r.httpMethod(); }
    static std::optional<WebCore::CertificateInfo> responseCertificateInfo(const WebCore::ResourceResponse& r) { return r.certificateInfo(); }

private:
    template<typename Connection>
    WebSWServerConnection(Connection& networkConnectionToWebProcess, WebCore::SWServer& server, IPC::Connection& connection, WebCore::ProcessIdentifier processIdentifier)
        : WebCore::SWServer::Connection(server, processIdentifier)
        , m_networkConnectionToWebProcess(networkConnectionToWebProcess)
        , m_contentConnection(connection)
    {
        didInitialize();
    }

    void didInitialize();
    void willDestroy();

    // WebCore::SWServer::Connection
    void rejectJobInClient(WebCore::ServiceWorkerJobIdentifier, WebCore::ExceptionData) final;
    void resolveRegistrationJobInClient(WebCore::ServiceWorkerJobIdentifier, WebCore::ServiceWorkerRegistrationData, WebCore::ShouldNotifyWhenResolved) final;
    void resolveUnregistrationJobInClient(WebCore::ServiceWorkerJobIdentifier, WebCore::ServiceWorkerRegistrationKey, bool unregistrationResult) final;
    void startScriptFetchInClient(WebCore::ServiceWorkerJobIdentifier, WebCore::ServiceWorkerRegistrationKey, WebCore::FetchOptions::Cache) final;
    void updateRegistrationStateInClient(WebCore::ServiceWorkerRegistrationIdentifier, WebCore::ServiceWorkerRegistrationState, WebCore::OptionalServiceWorkerData) final;
    void updateWorkerStateInClient(WebCore::ServiceWorkerIdentifier, WebCore::ServiceWorkerState) final;
    void fireUpdateFoundEvent(WebCore::ServiceWorkerRegistrationIdentifier) final;
    void setRegistrationLastUpdateTime(WebCore::ServiceWorkerRegistrationIdentifier, WallTime) final;
    void setRegistrationUpdateViaCache(WebCore::ServiceWorkerRegistrationIdentifier, WebCore::ServiceWorkerUpdateViaCache) final;
    void notifyClientsOfControllerChange(WebCore::ScriptExecutionContextIdentifierSet, WebCore::OptionalServiceWorkerData) final;
    void focusServiceWorkerClient(WebCore::ScriptExecutionContextIdentifier, WebCore::FindClientCallbackArgument) final;
    void postMessageToServiceWorkerClient(WebCore::ScriptExecutionContextIdentifier, WebCore::MessageWithMessagePorts, WebCore::ServiceWorkerIdentifier, WebCore::SecurityOriginData, WebCore::CompletionHandlerCallingScopeArgument) final;
    void contextConnectionCreated(WebCore::SWServerToContextConnection&) final;
    void updateBackgroundFetchRegistration(WebCore::BackgroundFetchInformation) final;

    void storeRegistrationsOnDisk(CompletionHandler<void()>&& callback) { WebCore::SWServer::Connection::storeRegistrationsOnDisk(WTF::move(callback)); }
    void startBackgroundFetch(WebCore::ServiceWorkerRegistrationIdentifier registrationIdentifier, String backgroundFetchIdentifier, Vector<WebCore::BackgroundFetchRequest>&& requests, WebCore::BackgroundFetchOptions&& options, CompletionHandler<void(std::expected<std::optional<WebCore::BackgroundFetchInformation>, WebCore::ExceptionData>&&)>&& callback) { WebCore::SWServer::Connection::startBackgroundFetch(registrationIdentifier, WTF::move(backgroundFetchIdentifier), WTF::move(requests), WTF::move(options), WTF::move(callback)); }
    void backgroundFetchInformation(WebCore::ServiceWorkerRegistrationIdentifier registrationIdentifier, String backgroundFetchIdentifier, CompletionHandler<void(std::expected<std::optional<WebCore::BackgroundFetchInformation>, WebCore::ExceptionData>&&)>&& callback) { WebCore::SWServer::Connection::backgroundFetchInformation(registrationIdentifier, WTF::move(backgroundFetchIdentifier), WTF::move(callback)); }
    void backgroundFetchIdentifiers(WebCore::ServiceWorkerRegistrationIdentifier registrationIdentifier, CompletionHandler<void(Vector<String>&&)>&& callback) { WebCore::SWServer::Connection::backgroundFetchIdentifiers(registrationIdentifier, WTF::move(callback)); }
    void abortBackgroundFetch(WebCore::ServiceWorkerRegistrationIdentifier registrationIdentifier, String backgroundFetchIdentifier, CompletionHandler<void(bool)>&& callback) { WebCore::SWServer::Connection::abortBackgroundFetch(registrationIdentifier, WTF::move(backgroundFetchIdentifier), WTF::move(callback)); }
    void matchBackgroundFetch(WebCore::ServiceWorkerRegistrationIdentifier registrationIdentifier, String backgroundFetchIdentifier, WebCore::RetrieveRecordsOptions&& options, CompletionHandler<void(Vector<WebCore::BackgroundFetchRecordInformation>&&)>&& callback) { WebCore::SWServer::Connection::matchBackgroundFetch(registrationIdentifier, WTF::move(backgroundFetchIdentifier), WTF::move(options), WTF::move(callback)); }
    void retrieveRecordResponse(WebCore::BackgroundFetchRecordIdentifier recordIdentifier, CompletionHandler<void(std::expected<WebCore::ResourceResponse, WebCore::ExceptionData>&&)>&& callback) { WebCore::SWServer::Connection::retrieveRecordResponse(recordIdentifier, WTF::move(callback)); }

    void scheduleJobInServer(WebCore::ServiceWorkerJobData);
    void startFetch(ServiceWorkerFetchTask&, WebCore::SWServerWorker&);
    void setThrottleState(bool isThrottleable);
    bool isThrottleable() const { return m_isThrottleable; }
    bool hasMatchingClient(WebCore::RegistrableDomain) const;
    bool computeThrottleState(WebCore::RegistrableDomain) const;
    void updateThrottleState();

    std::optional<IPC::ValidationFailure> topOriginValidationFailure(WebCore::SecurityOriginData) const;
    bool checkTopOrigin(WebCore::SecurityOriginData);
    friend class ProcessMayClaimServiceWorkerTopOrigin;
    friend class WebSharedWorkerServerToContextConnection;

    IPC::Connection* messageSenderConnection() const LIFETIME_BOUND final { return m_contentConnection.ptr(); }
    uint64_t messageSenderDestinationID() const final { return 0; }
    NODELETE RefPtr<NetworkProcess> protectedNetworkProcess(); // NOLINT
    bool isWebSWServerConnection() const final { return true; }

    WeakPtr<NetworkConnectionToWebProcess> m_networkConnectionToWebProcess;
    const Ref<IPC::Connection> m_contentConnection;
    bool m_isThrottleable { true };
};

class SWIFT_PRIVATE_FILEID("WebKit/WebSWServerConnection.swift") WebSWRegistrationStore final : public WebCore::SWRegistrationStore, public SwiftStateKey {
    WTF_MAKE_TZONE_ALLOCATED_INLINE(WebSWRegistrationStore);
public:
    static Ref<WebSWRegistrationStore> create(WebCore::SWServer& server, NetworkStorageManager& manager)
    {
        return adoptRef(*new WebSWRegistrationStore(server, manager));
    }
    ~WebSWRegistrationStore() final
    {
        willDestroyStore();
    }

    using WeakSelf = WeakPtr<WebSWRegistrationStore>;
    using ServiceWorkerRegistrationKeyVector = Vector<WebCore::ServiceWorkerRegistrationKey>;
    using ServiceWorkerContextDataVector = Vector<WebCore::ServiceWorkerContextData>;

    void forwardUpdateServiceWorkerRegistrations(NetworkStorageManager& manager, ServiceWorkerContextDataVector&& toUpdate, ServiceWorkerRegistrationKeyVector&& toDelete, WebCore::VoidCompletionHandlerArgument cb)
    {
        manager.updateServiceWorkerRegistrations(WTF::move(toUpdate), WTF::move(toDelete), [weakThis = WeakPtr { *this }, cb = cb.take()](auto&& result) mutable {
            ASSERT(isMainRunLoop());
            RefPtr protectedThis = weakThis;
            if (protectedThis && protectedThis->m_server && result) {
                for (auto& scripts : *result)
                    protectedThis->m_server->didSaveWorkerScriptsToDisk(scripts.identifier, WTF::move(scripts.mainScript), WTF::move(scripts.importedScripts));
            }
            cb();
        });
    }

private:
    WebSWRegistrationStore(WebCore::SWServer& server, NetworkStorageManager& manager)
        : m_server(server)
        , m_manager(manager)
    { }

    void willDestroyStore();

    void clearAll(WebCore::VoidCompletionHandlerArgument) final;
    void flushChanges(WebCore::VoidCompletionHandlerArgument) final;
    void closeFiles(WebCore::VoidCompletionHandlerArgument) final;
    void importRegistrationsForOrigin(WebCore::SecurityOriginData, ImportRegistrationsCallbackArgument) final;
    void importOriginList(ImportOriginListCallbackArgument) final;
    void updateRegistration(WebCore::ServiceWorkerContextDataArgument) final;
    void removeRegistration(WebCore::ServiceWorkerRegistrationKey) final;
    void retrieveWorkerScripts(WebCore::ServiceWorkerIdentifier, WebCore::ServiceWorkerRegistrationKey, URL, Vector<URL>, RetrieveWorkerScriptsCallbackArgument) final;

    WeakPtr<WebCore::SWServer> m_server;
    ThreadSafeWeakPtr<NetworkStorageManager> m_manager;
};

} // namespace WebKit

SPECIALIZE_TYPE_TRAITS_BEGIN(WebKit::WebSWServerConnection)
    static bool isType(const WebCore::SWServer::Connection& connection) { return connection.isWebSWServerConnection(); }
SPECIALIZE_TYPE_TRAITS_END()
