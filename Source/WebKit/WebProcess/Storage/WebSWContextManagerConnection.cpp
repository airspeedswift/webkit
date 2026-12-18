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

#include "config.h"
#include "WebSWContextManagerConnection.h"

#include "Logging.h"
#include "RemoteWorkerFrameLoaderClient.h"
#include "RemoteWorkerInitializationData.h"
#include "RemoteWorkerLibWebRTCProvider.h"
#include "SharedBufferReference.h"
#include "WebBadgeClient.h"
#include "WebBroadcastChannelRegistry.h"
#include "WebCacheStorageProvider.h"
#include "WebCookieJar.h"
#include "WebCryptoClient.h"
#include "WebDatabaseProvider.h"
#include "WebNotificationClient.h"
#include "WebPage.h"
#include "WebProcess.h"
#include "WebProcessProxyMessages.h"
#include "WebSWServerToContextConnectionMessages.h"
#include "WebSocketProvider.h"
#include "WebStorageProvider.h"
#include "WebWorkerClient.h"
#include <WebCore/DocumentLoader.h>
#include <WebCore/EmptyClients.h>
#include <WebCore/FrameLoader.h>
#include <WebCore/LocalFrame.h>
#include <WebCore/MessageWithMessagePorts.h>
#include <WebCore/PageConfiguration.h>
#include <WebCore/PendingStreamState.h>
#include <WebCore/ServiceWorkerThreadProxy.h>
#include <WebCore/UserContentURLPattern.h>
#include <wtf/ProcessID.h>

#if ENABLE(REMOTE_INSPECTOR) && PLATFORM(COCOA)
#include "ServiceWorkerDebuggableFrontendChannel.h"
#endif

namespace WebKit {
using namespace WebCore;

WebSWContextManagerConnection::WebSWContextManagerConnection(Ref<IPC::Connection>&& connection, Site&& site, std::optional<ScriptExecutionContextIdentifier> serviceWorkerPageIdentifier, PageGroupIdentifier pageGroupID, WebPageProxyIdentifier webPageProxyID, PageIdentifier pageID, const WebPreferencesStore& store, RemoteWorkerInitializationData&& initializationData, CrossOriginEmbedderPolicyValue crossOriginEmbedderPolicyValue)
    : m_connectionToNetworkProcess(WTF::move(connection))
    , m_site(WTF::move(site))
    , m_serviceWorkerPageIdentifier(serviceWorkerPageIdentifier)
    , m_pageGroupID(pageGroupID)
    , m_webPageProxyID(webPageProxyID)
    , m_pageID(pageID)
    , m_userContentController(WebUserContentController::getOrCreate(WTF::move(initializationData.userContentControllerParameters)))
    , m_crossOriginEmbedderPolicyValue(crossOriginEmbedderPolicyValue)
    , m_queue(WorkQueue::create("WebSWContextManagerConnection queue"_s, WorkQueue::QOS::UserInitiated))
{
    initializeState(store);
}

WebSWContextManagerConnection::~WebSWContextManagerConnection()
{
    destroyState();
}

// FIXME: Move PageConfiguration assembly to Swift once PageConfiguration's UniqueRef client fields are constructible from Swift.
void WebSWContextManagerConnection::installServiceWorkerOnMainRunLoop(ServiceWorkerContextDataArgument contextDataArg, ServiceWorkerData workerData, String userAgent, WorkerThreadMode workerThreadMode, ServiceWorkerIsInspectable inspectable, OptionSet<AdvancedPrivacyProtections> advancedPrivacyProtections)
{
    callOnMainRunLoopAndWait([this, protectedThis = Ref { *this }, contextData = contextDataArg.take().isolatedCopy(), workerData = WTF::move(workerData).isolatedCopy(), userAgent = WTF::move(userAgent).isolatedCopy(), workerThreadMode, inspectable, advancedPrivacyProtections] mutable {
        auto pageConfiguration = pageConfigurationWithEmptyClients(m_pageID, WebProcess::singleton().sessionID());
        pageConfiguration.badgeClient = WebBadgeClient::create();
        pageConfiguration.databaseProvider = WebDatabaseProvider::getOrCreate(m_pageGroupID);
        pageConfiguration.socketProvider = WebSocketProvider::create(m_webPageProxyID);
        pageConfiguration.broadcastChannelRegistry = WebProcess::singleton().broadcastChannelRegistry();
        pageConfiguration.userContentProvider = m_userContentController;
        pageConfiguration.cookieJar = WebCookieJar::create();
        pageConfiguration.cryptoClient = makeUniqueRef<WebCryptoClient>();
#if ENABLE(WEB_RTC)
        pageConfiguration.webRTCProvider = makeUniqueRef<RemoteWorkerLibWebRTCProvider>();
#endif
        pageConfiguration.storageProvider = makeUniqueRef<WebStorageProvider>(m_webPageProxyID, WebProcess::singleton().mediaKeysStorageDirectory(), WebProcess::singleton().mediaKeysStorageSalt());

        RefPtr serviceWorkerPage = m_serviceWorkerPageIdentifier ? Page::serviceWorkerPage(*m_serviceWorkerPageIdentifier) : nullptr;
        if (serviceWorkerPage)
            pageConfiguration.corsDisablingPatterns = serviceWorkerPage->corsDisablingPatterns();

        auto effectiveUserAgent = WTF::move(userAgent);
        if (effectiveUserAgent.isNull())
            effectiveUserAgent = m_userAgent;

        pageConfiguration.mainFrameCreationParameters = PageConfiguration::LocalMainFrameCreationParameters {
            CompletionHandler<UniqueRef<WebCore::LocalFrameLoaderClient>(WebCore::LocalFrame&, WebCore::FrameLoader&)> { [webPageProxyID = m_webPageProxyID, pageID = m_pageID, effectiveUserAgent, serviceWorkerPageIdentifier = contextData.serviceWorkerPageIdentifier](auto&, auto& frameLoader) mutable {
                auto client = makeUniqueRefWithoutRefCountedCheck<RemoteWorkerFrameLoaderClient>(frameLoader, webPageProxyID, pageID, effectiveUserAgent);
                if (serviceWorkerPageIdentifier)
                    client->setServiceWorkerPageIdentifier(*serviceWorkerPageIdentifier);
                return client;
            } }, SandboxFlags { }, ReferrerPolicy::EmptyString
        };

        [[maybe_unused]] auto serviceWorkerIdentifier = contextData.serviceWorkerIdentifier;
        [[maybe_unused]] auto scopeURL = contextData.registration.scopeURL;
        auto lastNavigationWasAppInitiated = contextData.lastNavigationWasAppInitiated;
        Ref page = Page::create(WTF::move(pageConfiguration));
        if (m_preferencesStore)
            WebPage::updateSettings(*m_preferencesStore, page->settings());
        else if (WebProcess::singleton().isLockdownModeEnabled())
            WebPage::adjustSettingsForLockdownMode(page->settings(), nullptr);

        page->setupForRemoteWorker(contextData.scriptURL, contextData.registration.key.topOrigin(), contextData.referrerPolicy, advancedPrivacyProtections, contextData.globalPrivacyControlEnabled);

        if (RefPtr serviceWorkerPageMainFrame = serviceWorkerPage ? serviceWorkerPage->localMainFrame() : nullptr) {
            RefPtr serviceWorkerPageDocumentLoader = serviceWorkerPageMainFrame->loader().documentLoader();
            RefPtr mainFrame = page->localMainFrame();
            RefPtr documentLoader = mainFrame ? mainFrame->loader().documentLoader() : nullptr;
            if (serviceWorkerPageDocumentLoader && documentLoader)
                documentLoader->copyContentRuleListPoliciesFrom(*serviceWorkerPageDocumentLoader);
        }

        std::unique_ptr<WebCore::NotificationClient> notificationClient;
#if ENABLE(NOTIFICATIONS)
        notificationClient = makeUnique<WebNotificationClient>(nullptr);
#endif

        auto serviceWorkerThreadProxy = ServiceWorkerThreadProxy::create(Ref { page }, WTF::move(contextData), WTF::move(workerData), WTF::move(effectiveUserAgent), workerThreadMode, WebProcess::singleton().cacheStorageProvider(), WTF::move(notificationClient));
        auto workerClient = WebWorkerClient::create(WTF::move(page), serviceWorkerThreadProxy->thread());
        serviceWorkerThreadProxy->thread().setWorkerClient(workerClient.moveToUniquePtr());

        if (lastNavigationWasAppInitiated)
            serviceWorkerThreadProxy->setLastNavigationWasAppInitiated(lastNavigationWasAppInitiated == WebCore::LastNavigationWasAppInitiated::Yes);

        Function<void()> handleThreadDebuggerTasksStarted = { };
#if ENABLE(REMOTE_INSPECTOR)
#if PLATFORM(COCOA) && ENABLE(REMOVE_XPC_AND_MACH_SANDBOX_EXTENSIONS_IN_WEBCONTENT)
#if ENABLE(REMOTE_INSPECTOR_SERVICE_WORKER_AUTO_INSPECTION)
        ASSERT(RunLoop::isMain());
        CompletionHandler<void(bool)> handleDebuggableCreated { [serviceWorkerIdentifier](bool shouldWait) {
            ASSERT(RunLoop::isMain());
            if (!shouldWait)
                SWContextManager::singleton().stopRunningDebuggerTasksOnServiceWorker(serviceWorkerIdentifier);
        }, CompletionHandlerCallThread::MainThread };
        auto createDebuggable = [serviceWorkerIdentifier, scopeURL, inspectable, handleDebuggableCreated = WTF::move(handleDebuggableCreated)]() mutable {
            WebProcess::singleton().sendWithAsyncReply(Messages::WebProcessProxy::CreateServiceWorkerDebuggable(serviceWorkerIdentifier, scopeURL, inspectable), WTF::move(handleDebuggableCreated));
        };
        if (workerThreadMode == WorkerThreadMode::UseMainThread)
            createDebuggable();
        else
            handleThreadDebuggerTasksStarted = WTF::move(createDebuggable);
#else
        WebProcess::singleton().send(Messages::WebProcessProxy::CreateServiceWorkerDebuggable(serviceWorkerIdentifier, scopeURL, inspectable));
#endif
#else
#if ENABLE(REMOTE_INSPECTOR_SERVICE_WORKER_AUTO_INSPECTION)
        handleThreadDebuggerTasksStarted = [serviceWorkerThreadProxy, serviceWorkerIdentifier, inspectable] {
            serviceWorkerThreadProxy->remoteDebuggable().setInspectable(inspectable == ServiceWorkerIsInspectable::Yes);
            SWContextManager::singleton().stopRunningDebuggerTasksOnServiceWorker(serviceWorkerIdentifier);
        };
#else
        serviceWorkerThreadProxy->remoteDebuggable().setInspectable(inspectable == ServiceWorkerIsInspectable::Yes);
#endif
#endif
#endif

        SWContextManager::singleton().registerServiceWorkerThreadForInstall(WTF::move(serviceWorkerThreadProxy), WTF::move(handleThreadDebuggerTasksStarted));
        RELEASE_LOG(ServiceWorker, "Created service worker %" PRIu64 " in process PID %i", serviceWorkerIdentifier.toUInt64(), getCurrentProcessID());
    });
}

void WebSWContextManagerConnection::startFetchOnProxy(ServiceWorkerThreadProxy& proxy, SWServerConnectionIdentifier connID, FetchIdentifier fetchID, WebServiceWorkerFetchTaskClient& client, ResourceRequest request, IPC::FormDataReference formData, String referrer, FetchOptions options, bool isPreloadEnabled, String clientID, String resultingClientID)
{
    request.setHTTPBody(formData.takeData());
    if (RefPtr body = request.httpBody(); body && body->isPendingStream()) {
        Ref pendingStreamState = WebCore::PendingStreamState::create();
        pendingStreamState->setServiceWorkerFetchIdentifier(fetchID);
        pendingStreamState->setQueueDrainedHandler([connection = m_connectionToNetworkProcess, fetchID] {
            connection->send(Messages::WebSWServerToContextConnection::PendingStreamUploadNeedData { fetchID }, 0);
        });
        body->setPendingStreamState(WTF::move(pendingStreamState));
    }
    proxy.startFetch(connID, fetchID, Ref { client }, WTF::move(request), WTF::move(referrer), WTF::move(options), isPreloadEnabled, WTF::move(clientID), WTF::move(resultingClientID));
}

void WebSWContextManagerConnection::fireMessageEventOnProxy(ServiceWorkerThreadProxy& proxy, MessageWithMessagePortsArgument messageArg, ServiceWorkerOrClientData sourceData, bool notify, VoidCallbackArgument callbackArg)
{
    if (!notify) {
        if (auto cb = callbackArg.take())
            cb();
        return proxy.fireMessageEvent(messageArg.take(), WTF::move(sourceData), { });
    }
    proxy.fireMessageEvent(messageArg.take(), WTF::move(sourceData), CompletionHandlerCallingScope { CompletionHandler<void()> { [queue = m_queue, cb = callbackArg.take()] mutable {
        queue->dispatch(WTF::move(cb));
    }, CompletionHandlerCallThread::AnyThread } });
}

#if ENABLE(SHAREABLE_RESOURCE) && PLATFORM(COCOA)
void WebSWContextManagerConnection::didSaveScriptsToDiskOnProxy(ServiceWorkerThreadProxy& proxy, ScriptBufferArgument scriptArg, ImportedScriptsMapArgument importedScriptsArg)
{
    proxy.didSaveScriptsToDisk(scriptArg.take(), importedScriptsArg.take());
}
#endif

void WebSWContextManagerConnection::startPendingStreamUploadForwarding(WebCore::PendingStreamState& state)
{
    auto fetchIdentifier = state.serviceWorkerFetchIdentifier();
    ASSERT(fetchIdentifier);
    if (!fetchIdentifier) {
        state.errorStream(-1);
        return;
    }

    m_queue->dispatch([protectedThis = Ref { *this }, state = Ref { state }, fetchIdentifier = *fetchIdentifier]() mutable {
        assertIsCurrent(protectedThis->m_queue.get());
        protectedThis->m_requestPendingStreamStates.add(fetchIdentifier, WTF::move(state));
        protectedThis->m_connectionToNetworkProcess->send(Messages::WebSWServerToContextConnection::StartPendingStreamUploadForwarding { fetchIdentifier }, 0);
    });
}

void WebSWContextManagerConnection::cancelPendingStreamUploadForwarding(WebCore::PendingStreamState& state)
{
    auto fetchIdentifier = state.serviceWorkerFetchIdentifier();
    if (!fetchIdentifier)
        return;

    m_queue->dispatch([protectedThis = Ref { *this }, fetchIdentifier = *fetchIdentifier] {
        assertIsCurrent(protectedThis->m_queue.get());
        if (!protectedThis->m_requestPendingStreamStates.remove(fetchIdentifier))
            return;
        protectedThis->m_connectionToNetworkProcess->send(Messages::WebSWServerToContextConnection::CancelPendingStreamUploadForwarding { fetchIdentifier }, 0);
    });
}

void WebSWContextManagerConnection::forwardPendingStreamUploadData(WebCore::FetchIdentifier fetchIdentifier, IPC::SharedBufferReference chunk)
{
    assertIsCurrent(m_queue.get());

    RefPtr state = m_requestPendingStreamStates.get(fetchIdentifier);
    if (!state)
        return;
    RefPtr buffer = chunk.unsafeBuffer();
    if (!buffer)
        return;
    state->appendData(buffer.releaseNonNull());
}

void WebSWContextManagerConnection::forwardPendingStreamUploadEnd(WebCore::FetchIdentifier fetchIdentifier)
{
    assertIsCurrent(m_queue.get());

    if (RefPtr state = m_requestPendingStreamStates.take(fetchIdentifier))
        state->endStream();
}

void WebSWContextManagerConnection::forwardPendingStreamUploadError(WebCore::FetchIdentifier fetchIdentifier)
{
    assertIsCurrent(m_queue.get());

    if (RefPtr state = m_requestPendingStreamStates.take(fetchIdentifier))
        state->errorStream(-1);
}

#if ENABLE(REMOTE_INSPECTOR) && PLATFORM(COCOA)
void WebSWContextManagerConnection::connectToInspector(WebCore::ServiceWorkerIdentifier serviceWorkerIdentifier, bool isAutomaticConnection, bool immediatelyPause)
{
    assertIsCurrent(m_queue.get());

    callOnMainRunLoop([protectedThis = Ref { *this }, serviceWorkerIdentifier, isAutomaticConnection, immediatelyPause] {
        assertIsMainRunLoop();
        Ref channel = ServiceWorkerDebuggableFrontendChannel::create(serviceWorkerIdentifier);
        protectedThis->m_channels.add(serviceWorkerIdentifier, channel);
        if (RefPtr serviceWorkerThreadProxy = SWContextManager::singleton().serviceWorkerThreadProxy(serviceWorkerIdentifier))
            serviceWorkerThreadProxy->inspectorProxy().connectToWorker(channel.get(), isAutomaticConnection, immediatelyPause);
    });
}

void WebSWContextManagerConnection::disconnectFromInspector(WebCore::ServiceWorkerIdentifier serviceWorkerIdentifier)
{
    assertIsCurrent(m_queue.get());

    callOnMainRunLoop([protectedThis = Ref { *this }, serviceWorkerIdentifier] {
        assertIsMainRunLoop();
        RefPtr channel = protectedThis->m_channels.take(serviceWorkerIdentifier);
        if (!channel)
            return;
        if (RefPtr serviceWorkerThreadProxy = SWContextManager::singleton().serviceWorkerThreadProxy(serviceWorkerIdentifier))
            serviceWorkerThreadProxy->inspectorProxy().disconnectFromWorker(*channel);
    });
}

void WebSWContextManagerConnection::dispatchMessageFromInspector(WebCore::ServiceWorkerIdentifier identifier, String message)
{
    assertIsCurrent(m_queue.get());

    callOnMainRunLoop([identifier, message = WTF::move(message).isolatedCopy()]() mutable {
        if (RefPtr serviceWorkerThreadProxy = SWContextManager::singleton().serviceWorkerThreadProxy(identifier))
            serviceWorkerThreadProxy->inspectorProxy().sendMessageToWorker(WTF::move(message));
    });
}
#endif // ENABLE(REMOTE_INSPECTOR) && PLATFORM(COCOA)

} // namespace WebKit
