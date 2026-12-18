/*
 * Copyright (C) 2017-2022 Apple Inc. All rights reserved.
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
#include "FormDataReference.h"
#include "IdentifierTypes.h"
#include "MessageReceiver.h"
#include "NavigatingToAppBoundDomain.h"
#include "NetworkConnectionToWebProcessMessages.h"
#include "SwiftStateKey.h"
#include "UserContentControllerIdentifier.h"
#include "WebPageProxyIdentifier.h"
#include "WebPreferencesStore.h"
#include "WebSWContextManagerConnectionMessages.h"
#include "WebSWServerToContextConnectionMessages.h"
#include "WebServiceWorkerFetchTaskClient.h"
#include "WebUserContentController.h"
#include "WorkQueueMessageReceiver.h"
#include <WebCore/BackgroundFetchFailureReason.h>
#include <WebCore/SWContextManager.h>
#include <WebCore/ServiceWorkerClientData.h>
#include <WebCore/ServiceWorkerContextData.h>
#include <WebCore/ServiceWorkerTypes.h>
#include <WebCore/Site.h>
#include <wtf/CompletionHandler.h>
#include <wtf/RefCountable.h>
#include <wtf/SwiftBridging.h>
#include <wtf/URLHash.h>
#include <wtf/WorkQueue.h>

namespace IPC {
class FormDataReference;
class SharedBufferReference;
}

namespace WebCore {
class PendingStreamState;
class ResourceRequest;
class ServiceWorkerThreadProxy;
class Site;

enum class CrossOriginEmbedderPolicyValue : uint8_t;
enum class WorkerThreadMode : bool;

struct FetchOptions;
struct NotificationPayload;
struct ServiceWorkerContextData;
}

namespace WebKit {

class ServiceWorkerDebuggableFrontendChannel;
class WebServiceWorkerFetchTaskClient;
struct RemoteWorkerInitializationData;

class SWIFT_SHARED_REFERENCE(.ref, .deref) SWIFT_RETURNED_AS_UNRETAINED_BY_DEFAULT SWIFT_PRIVATE_FILEID("WebKit/WebSWContextManagerConnection.swift") WebSWContextManagerConnection final : public WebCore::SWContextManager::Connection, public IPC::WorkQueueMessageReceiver<WTF::DestructionThread::MainRunLoop>, public SwiftStateKey {
public:
    using MessageWithMessagePortsArgument = WTF::MoveOnlyArgument<WebCore::MessageWithMessagePorts>;
    using ScriptBufferArgument = WTF::MoveOnlyArgument<WebCore::ScriptBuffer>;
    using ImportedScriptsMapArgument = WTF::MoveOnlyArgument<HashMap<URL, WebCore::ScriptBuffer>>;
    using ImportedScriptArgument = WTF::MoveOnlyArgument<WebCore::ServiceWorkerContextData::ImportedScript>;
    using OptionalWebPreferencesStore = std::optional<WebPreferencesStore>;

    static Ref<WebSWContextManagerConnection> create(Ref<IPC::Connection>&& connection, WebCore::Site&& site, std::optional<WebCore::ScriptExecutionContextIdentifier> serviceWorkerPageIdentifier, PageGroupIdentifier pageGroupID, WebPageProxyIdentifier webPageProxyID, WebCore::PageIdentifier pageID, const WebPreferencesStore& store, RemoteWorkerInitializationData&& initializationData, WebCore::CrossOriginEmbedderPolicyValue crossOriginEmbedderPolicy) { return adoptRef(*new WebSWContextManagerConnection(WTF::move(connection), WTF::move(site), serviceWorkerPageIdentifier, pageGroupID, webPageProxyID, pageID, store, WTF::move(initializationData), crossOriginEmbedderPolicy)); }
    ~WebSWContextManagerConnection() override;

    void didReceiveMessage(IPC::Connection&, IPC::Decoder&) final;

    WebCore::PageIdentifier pageIdentifier() const final { return m_pageID; }

    SWIFT_UNSAFE void ref() const final { return IPC::WorkQueueMessageReceiver<WTF::DestructionThread::MainRunLoop>::ref(); }
    SWIFT_UNSAFE void deref() const final { return IPC::WorkQueueMessageReceiver<WTF::DestructionThread::MainRunLoop>::deref(); }

private:
    WebSWContextManagerConnection(Ref<IPC::Connection>&&, WebCore::Site&&, std::optional<WebCore::ScriptExecutionContextIdentifier> serviceWorkerPageIdentifier, PageGroupIdentifier, WebPageProxyIdentifier, WebCore::PageIdentifier, const WebPreferencesStore&, RemoteWorkerInitializationData&&, WebCore::CrossOriginEmbedderPolicyValue);

    void initializeState(WebPreferencesStore);
    void destroyState();

    // WebCore::SWContextManager::Connection.
    void establishConnection(VoidCallbackArgument) final;
    void postMessageToServiceWorkerClient(WebCore::ScriptExecutionContextIdentifier, WebCore::MessageWithMessagePorts, WebCore::ServiceWorkerIdentifier, WebCore::SecurityOriginData) final;
    void didFinishInstall(std::optional<WebCore::ServiceWorkerJobDataIdentifier>, WebCore::ServiceWorkerIdentifier, bool wasSuccessful) final;
    void didFinishActivation(WebCore::ServiceWorkerIdentifier) final;
    void setServiceWorkerHasPendingEvents(WebCore::ServiceWorkerIdentifier, bool) final;
    void workerTerminated(WebCore::ServiceWorkerIdentifier) final;
    void findClientByVisibleIdentifier(WebCore::ServiceWorkerIdentifier, String, FindClientByIdentifierCallbackArgument) final;
    void matchAll(WebCore::ServiceWorkerIdentifier, WebCore::ServiceWorkerClientQueryOptions, MatchAllCallbackArgument) final;
    void claim(WebCore::ServiceWorkerIdentifier, ClaimCallbackArgument) final;
    void focus(WebCore::ScriptExecutionContextIdentifier, FindClientByIdentifierCallbackArgument) final;
    void navigate(WebCore::ScriptExecutionContextIdentifier, WebCore::ServiceWorkerIdentifier, URL, NavigateCallbackArgument) final;
    void skipWaiting(WebCore::ServiceWorkerIdentifier, WebCore::VoidCompletionHandlerArgument) final;
    void setScriptResource(WebCore::ServiceWorkerIdentifier, URL, ImportedScriptArgument) final;
    bool isThrottleable() const final;
    void didFailHeartBeatCheck(WebCore::ServiceWorkerIdentifier) final;
    void setAsInspected(WebCore::ServiceWorkerIdentifier, bool) final;
    void openWindow(WebCore::ServiceWorkerIdentifier, URL, OpenWindowCallbackArgument) final;
    void stop() final;
    void reportConsoleMessage(WebCore::ServiceWorkerIdentifier, MessageSource, MessageLevel, String, uint64_t) final;
    void removeNavigationFetch(WebCore::SWServerConnectionIdentifier, WebCore::FetchIdentifier) final;
    void startPendingStreamUploadForwarding(WebCore::PendingStreamState&) final;
    void cancelPendingStreamUploadForwarding(WebCore::PendingStreamState&) final;
    void serviceWorkerStarted(std::optional<WebCore::ServiceWorkerJobDataIdentifier>, WebCore::ServiceWorkerIdentifier, bool doesHandleFetch) final;
    void serviceWorkerFailedToStart(std::optional<WebCore::ServiceWorkerJobDataIdentifier>, WebCore::ServiceWorkerIdentifier, String) final;

    // IPC messages (Swift-implemented).
    void updatePreferencesStore(WebPreferencesStore);
    void installServiceWorker(WebCore::ServiceWorkerContextDataArgument, WebCore::ServiceWorkerData, String userAgent, WebCore::WorkerThreadMode, WebCore::ServiceWorkerIsInspectable, OptionSet<WebCore::AdvancedPrivacyProtections>);
    void updateAppInitiatedValue(WebCore::ServiceWorkerIdentifier, WebCore::LastNavigationWasAppInitiated);
    void startFetch(WebCore::SWServerConnectionIdentifier, WebCore::ServiceWorkerIdentifier, WebCore::FetchIdentifier, WebCore::ResourceRequest, WebCore::FetchOptions, IPC::FormDataReference, String referrer, bool isServiceWorkerNavigationPreloadEnabled, String clientIdentifier, String resultingClientIdentifier);
    void cancelFetch(WebCore::SWServerConnectionIdentifier, WebCore::ServiceWorkerIdentifier, WebCore::FetchIdentifier);
    void continueDidReceiveFetchResponse(WebCore::SWServerConnectionIdentifier, WebCore::ServiceWorkerIdentifier, WebCore::FetchIdentifier);
    void forwardPendingStreamUploadData(WebCore::FetchIdentifier, IPC::SharedBufferReference);
    void forwardPendingStreamUploadEnd(WebCore::FetchIdentifier);
    void forwardPendingStreamUploadError(WebCore::FetchIdentifier);
    void postMessageToServiceWorker(WebCore::ServiceWorkerIdentifier, MessageWithMessagePortsArgument, WebCore::ServiceWorkerOrClientData);
    void postMessageToServiceWorkerAndNotifyWhenDispatched(WebCore::ServiceWorkerIdentifier id, WebCore::MessageWithMessagePorts&& msg, WebCore::ServiceWorkerOrClientData&& src, CompletionHandler<void()>&& cb) { postMessageToServiceWorkerAndNotifyWhenDispatchedImpl(id, WTF::move(msg), WTF::move(src), WTF::move(cb)); }
    void postMessageToServiceWorkerAndNotifyWhenDispatchedImpl(WebCore::ServiceWorkerIdentifier, MessageWithMessagePortsArgument, WebCore::ServiceWorkerOrClientData, VoidCallbackArgument);
    void fireInstallEvent(WebCore::ServiceWorkerIdentifier);
    void fireActivateEvent(WebCore::ServiceWorkerIdentifier);
    void firePushEvent(WebCore::ServiceWorkerIdentifier id, std::optional<std::span<const uint8_t>> ipcData, std::optional<WebCore::NotificationPayload>&& payload, CompletionHandler<void(bool, std::optional<WebCore::NotificationPayload>&&)>&& cb) { firePushEventImpl(id, ipcData ? WebCore::OptionalByteVector { Vector<uint8_t> { *ipcData } } : std::nullopt, WTF::move(payload), WTF::move(cb)); }
    void firePushEventImpl(WebCore::ServiceWorkerIdentifier, WebCore::OptionalByteVector, std::optional<WebCore::NotificationPayload>, WebCore::SWContextManager::PushEventCallbackArgument);
    void fireNotificationEvent(WebCore::ServiceWorkerIdentifier id, WebCore::NotificationData&& data, WebCore::NotificationEventType type, CompletionHandler<void(bool)>&& cb) { fireNotificationEventImpl(id, WTF::move(data), type, WTF::move(cb)); }
    void fireNotificationEventImpl(WebCore::ServiceWorkerIdentifier, WebCore::NotificationData, WebCore::NotificationEventType, BoolCallbackArgument);
    void fireBackgroundFetchEvent(WebCore::ServiceWorkerIdentifier id, WebCore::BackgroundFetchInformation&& info, CompletionHandler<void(bool)>&& cb) { fireBackgroundFetchEventImpl(id, WTF::move(info), WTF::move(cb)); }
    void fireBackgroundFetchEventImpl(WebCore::ServiceWorkerIdentifier, WebCore::BackgroundFetchInformation, BoolCallbackArgument);
    void fireBackgroundFetchClickEvent(WebCore::ServiceWorkerIdentifier id, WebCore::BackgroundFetchInformation&& info, CompletionHandler<void(bool)>&& cb) { fireBackgroundFetchClickEventImpl(id, WTF::move(info), WTF::move(cb)); }
    void fireBackgroundFetchClickEventImpl(WebCore::ServiceWorkerIdentifier, WebCore::BackgroundFetchInformation, BoolCallbackArgument);
    void terminateWorker(WebCore::ServiceWorkerIdentifier);
#if ENABLE(SHAREABLE_RESOURCE) && PLATFORM(COCOA)
    void didSaveScriptsToDisk(WebCore::ServiceWorkerIdentifier, ScriptBufferArgument, ImportedScriptsMapArgument);
#endif
    void setUserAgent(String);
    void close();
    void setThrottleState(bool isThrottleable);
    void setInspectable(WebCore::ServiceWorkerIsInspectable);
    void convertFetchToDownload(WebCore::SWServerConnectionIdentifier, WebCore::ServiceWorkerIdentifier, WebCore::FetchIdentifier);
    void navigationPreloadIsReady(WebCore::SWServerConnectionIdentifier, WebCore::ServiceWorkerIdentifier, WebCore::FetchIdentifier, WebCore::ResourceResponse);
    void navigationPreloadFailed(WebCore::SWServerConnectionIdentifier, WebCore::ServiceWorkerIdentifier, WebCore::FetchIdentifier, WebCore::ResourceError);
    void updateRegistrationState(WebCore::ServiceWorkerRegistrationIdentifier, WebCore::ServiceWorkerRegistrationState, std::optional<WebCore::ServiceWorkerData>);
    void updateWorkerState(WebCore::ServiceWorkerIdentifier, WebCore::ServiceWorkerState);
    void fireUpdateFoundEvent(WebCore::ServiceWorkerRegistrationIdentifier);
    void setRegistrationLastUpdateTime(WebCore::ServiceWorkerRegistrationIdentifier, WallTime);
    void setRegistrationUpdateViaCache(WebCore::ServiceWorkerRegistrationIdentifier, WebCore::ServiceWorkerUpdateViaCache);

#if ENABLE(REMOTE_INSPECTOR) && PLATFORM(COCOA)
    void connectToInspector(WebCore::ServiceWorkerIdentifier, bool isAutomaticConnection = false, bool immediatelyPause = false);
    void disconnectFromInspector(WebCore::ServiceWorkerIdentifier);
    void dispatchMessageFromInspector(WebCore::ServiceWorkerIdentifier, String);
#if ENABLE(REMOTE_INSPECTOR_SERVICE_WORKER_AUTO_INSPECTION)
    void unpauseServiceWorkerForRejectedAutomaticInspection(WebCore::ServiceWorkerIdentifier);
#endif
#endif

    // C++ PageConfiguration factory and WorkQueue/IPC edge helpers.
    void installServiceWorkerOnMainRunLoop(WebCore::ServiceWorkerContextDataArgument, WebCore::ServiceWorkerData, String effectiveUserAgent, WebCore::WorkerThreadMode, WebCore::ServiceWorkerIsInspectable, OptionSet<WebCore::AdvancedPrivacyProtections>);
    void registerReceiver()
    {
        m_connectionToNetworkProcess->addWorkQueueMessageReceiver(Messages::WebSWContextManagerConnection::messageReceiverName(), m_queue.get(), *this);
    }
    void removeReceiver() { m_connectionToNetworkProcess->removeWorkQueueMessageReceiver(Messages::WebSWContextManagerConnection::messageReceiverName()); }
    void dispatchToWorkQueue(Function<void()>&& fn) { m_queue->dispatch(WTF::move(fn)); }
    void dispatchToWorkQueueCompletion(CompletionHandler<void()>&& fn) { m_queue->dispatch([impl = std::unique_ptr<CompletionHandler<void()>::Impl>(fn.leak())] { impl ? impl->call() : void(); }); }
    WebCore::SWContextManager::PushEventCallbackArgument wrapPushCallbackForWorkQueue(WebCore::SWContextManager::PushEventCallbackArgument cb)
    {
        return WebCore::SWContextManager::PushEventCallbackArgument([queue = m_queue, cb = cb.take()](bool result, std::optional<WebCore::NotificationPayload>&& payload) mutable {
            queue->dispatch([cb = WTF::move(cb), result, payload = crossThreadCopy(WTF::move(payload))] mutable { cb(result, WTF::move(payload)); });
        });
    }
    void storeNavigationFetchTask(WebCore::SWServerConnectionIdentifier connID, WebCore::FetchIdentifier fetchID, WebServiceWorkerFetchTaskClient& client) { m_ongoingNavigationFetchTasks.set({ connID, fetchID }, Ref { client }); }
    RefPtr<WebServiceWorkerFetchTaskClient> takeNavigationFetchTask(WebCore::SWServerConnectionIdentifier connID, WebCore::FetchIdentifier fetchID) { return m_ongoingNavigationFetchTasks.take({ connID, fetchID }); }
    void clearOngoingNavigationFetchTasks() { m_ongoingNavigationFetchTasks.clear(); }
    void markClosed() { setAsClosed(); }
    void assertIsOnWorkQueue() const { assertIsCurrent(m_queue.get()); }
    void startFetchOnProxy(WebCore::ServiceWorkerThreadProxy&, WebCore::SWServerConnectionIdentifier, WebCore::FetchIdentifier, WebServiceWorkerFetchTaskClient&, WebCore::ResourceRequest, IPC::FormDataReference, String referrer, WebCore::FetchOptions, bool isPreloadEnabled, String clientID, String resultingClientID);
    void fireMessageEventOnProxy(WebCore::ServiceWorkerThreadProxy&, MessageWithMessagePortsArgument, WebCore::ServiceWorkerOrClientData, bool notify, VoidCallbackArgument);
#if ENABLE(SHAREABLE_RESOURCE) && PLATFORM(COCOA)
    void didSaveScriptsToDiskOnProxy(WebCore::ServiceWorkerThreadProxy&, ScriptBufferArgument, ImportedScriptsMapArgument);
#endif

    const Ref<IPC::Connection> m_connectionToNetworkProcess;
    const WebCore::Site m_site;
    std::optional<WebCore::ScriptExecutionContextIdentifier> m_serviceWorkerPageIdentifier;
    PageGroupIdentifier m_pageGroupID;
    WebPageProxyIdentifier m_webPageProxyID;
    WebCore::PageIdentifier m_pageID;

    String m_userAgent;
    bool m_isThrottleable { true };
    const Ref<WebUserContentController> m_userContentController;
    std::optional<WebPreferencesStore> m_preferencesStore;
    WebCore::CrossOriginEmbedderPolicyValue m_crossOriginEmbedderPolicyValue;
    const Ref<WorkQueue> m_queue;
    HashMap<std::pair<WebCore::SWServerConnectionIdentifier, WebCore::FetchIdentifier>, Ref<WebServiceWorkerFetchTaskClient>> m_ongoingNavigationFetchTasks;
    HashMap<WebCore::FetchIdentifier, Ref<WebCore::PendingStreamState>> m_requestPendingStreamStates;
#if ENABLE(REMOTE_INSPECTOR) && PLATFORM(COCOA)
    HashMap<WebCore::ServiceWorkerIdentifier, Ref<ServiceWorkerDebuggableFrontendChannel>> m_channels;
#endif
    bool isWebSWContextManagerConnection() const final { return true; }
};

} // namespace WebKit

SPECIALIZE_TYPE_TRAITS_BEGIN(WebKit::WebSWContextManagerConnection) \
    static bool isType(const WebCore::SWContextManager::Connection& connection) { return connection.isWebSWContextManagerConnection(); } \
SPECIALIZE_TYPE_TRAITS_END()
