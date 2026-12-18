/*
 * Copyright (C) 2017-2025 Apple Inc. All rights reserved.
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
#include "NetworkProcessConnection.h"
#include "RetrieveRecordResponseBodyCallbackIdentifier.h"
#include "SharedBufferReference.h"
#include "SwiftStateKey.h"
#include "WebMessagePortChannelProvider.h"
#include "WebPageProxyMessages.h"
#include "WebProcess.h"
#include "WebProcessProxyMessages.h"
#include "WebSWOriginTable.h"
#include "WebSWServerConnectionMessages.h"
#include <WebCore/BackgroundFetchInformation.h>
#include <WebCore/BackgroundFetchRecordInformation.h>
#include <WebCore/BackgroundFetchRequest.h>
#include <WebCore/CookieChangeSubscription.h>
#include <WebCore/Document.h>
#include <WebCore/DocumentLoader.h>
#include <WebCore/EventLoop.h>
#include <WebCore/ExceptionData.h>
#include <WebCore/ExceptionOr.h>
#include <WebCore/FocusController.h>
#include <WebCore/LocalFrame.h>
#include <WebCore/MessageWithMessagePorts.h>
#include <WebCore/Page.h>
#include <WebCore/ProcessIdentifier.h>
#include <WebCore/SWClientConnection.h>
#include <WebCore/ServiceWorkerClientData.h>
#include <WebCore/ServiceWorkerRoute.h>
#include <WebCore/SharedMemory.h>
#include <WebCore/WorkerFetchResult.h>
#include <wtf/Forward.h>
#include <wtf/RefCountable.h>
#include <wtf/SwiftBridging.h>

namespace WebKit {

class SWIFT_PRIVATE_FILEID("WebKit/WebSWClientConnection.swift") WebSWClientConnection final : public WebCore::SWClientConnection, public IPC::MessageReceiver, public SwiftStateKey {
public:
    using SharedMemoryHandleArg = WTF::MoveOnlyArgument<WebCore::SharedMemory::Handle>;
    using MessageWithPortsArg = WTF::MoveOnlyArgument<WebCore::MessageWithMessagePorts>;
    static WebCore::URLVector blobURLsForMessage(const WebCore::MessageWithMessagePorts& message)
    {
        WebCore::URLVector result;
        if (message.message) {
            for (auto& url : message.message->blobURLs())
                result.append(URL { url });
        }
        return result;
    }

    static void messagePortSentToRemote(const WebCore::MessagePortIdentifier& identifier) { WebMessagePortChannelProvider::singleton().messagePortSentToRemote(identifier); }
    static WebCore::Document* documentForIdentifier(WebCore::ScriptExecutionContextIdentifier identifier) { return WebCore::Document::allDocumentsMap().get(identifier); }
    static WebCore::Page* pageForDocumentLoader(WebCore::DocumentLoader& loader) { return loader.frame() ? loader.frame()->page() : nullptr; }
    static void sendFocusFromServiceWorkerAsync(IPC::Connection& connection, uint64_t pageID, CompletionHandler<void()>&& cb) { connection.sendWithAsyncReply(Messages::WebPageProxy::FocusFromServiceWorker(), WTF::move(cb), pageID); }
#if ENABLE(NOTIFICATION_EVENT)
    static void sendGetNotificationsParentAsync(IPC::Connection& connection, const URL& url, const String& tag, GetNotificationsCallbackArgument cb) { connection.sendWithAsyncReply(Messages::WebProcessProxy::GetNotifications(url, tag), cb.take(), 0); }
#endif
    static WebCore::ExceptionOr<WebCore::PushPermissionState> toPushPermissionStateResult(const std::expected<uint8_t, WebCore::ExceptionData>& r) { return r ? WebCore::ExceptionOr<WebCore::PushPermissionState> { static_cast<WebCore::PushPermissionState>(*r) } : WebCore::ExceptionOr<WebCore::PushPermissionState> { r.error().toException() }; }
    static void invokeRecordBodyError(RetrieveRecordResponseBodyCallbackArgument cb, WebCore::ResourceError err) { cb.take()(makeUnexpected(WTF::move(err))); }
    static void queueFocusTask(WebCore::Document& document, WebCore::FindClientCallbackArgument callback)
    {
        document.eventLoop().queueTask(WebCore::TaskSource::Networking, [document = Ref { document }, callback = callback.take()] mutable {
            RefPtr frame = document->frame();
            RefPtr page = frame ? frame->page() : nullptr;
            if (!page) {
                callback(std::nullopt);
                return;
            }
            page->focusController().setFocusedFrame(frame.get());
            callback(WebCore::ServiceWorkerClientData::from(document.get()));
        });
    }

    static Ref<WebSWClientConnection> create() { return adoptRef(*new WebSWClientConnection); }
    ~WebSWClientConnection() override { destroyState(); }

    void ref() const final { WebCore::SWClientConnection::ref(); }
    void deref() const final { WebCore::SWClientConnection::deref(); }

    WebCore::SWServerConnectionIdentifier serverConnectionIdentifier() const final { return m_identifier; }

    void didReceiveMessage(IPC::Connection&, IPC::Decoder&) final;
    void addServiceWorkerRegistrationInServer(WebCore::ServiceWorkerRegistrationIdentifier) final;
    void removeServiceWorkerRegistrationInServer(WebCore::ServiceWorkerRegistrationIdentifier) final;
    void registerServiceWorkerInServer(WebCore::ServiceWorkerIdentifier) final;
    void unregisterServiceWorkerInServer(WebCore::ServiceWorkerIdentifier) final;

    bool mayHaveServiceWorkerRegisteredForOrigin(WebCore::SecurityOriginData) const final;
    void connectionToServerLost();

    bool isThrottleable() const { return m_isThrottleable; }
    void updateThrottleState();
    void terminateWorkerForTesting(WebCore::ServiceWorkerIdentifier, WebCore::VoidCompletionHandlerArgument);

private:
    WebSWClientConnection()
        : m_identifier(WebCore::Process::identifier())
        , m_swOriginTable(WebSWOriginTable::create())
    { }

    void destroyState();
    IPC::Connection& networkConnection() const { return WebProcess::singleton().ensureNetworkProcessConnection().connection(); }

    void scheduleJobInServer(WebCore::ServiceWorkerJobData) final;
    void finishFetchingScriptInServer(WebCore::ServiceWorkerJobDataIdentifier, WebCore::ServiceWorkerRegistrationKey, WorkerFetchResultArgument) final;
    void postMessageToServiceWorker(WebCore::ServiceWorkerIdentifier, WebCore::MessageWithMessagePorts, WebCore::ServiceWorkerOrClientIdentifier) final;
    void registerServiceWorkerClient(WebCore::ClientOrigin, WebCore::ServiceWorkerClientData, std::optional<WebCore::ServiceWorkerRegistrationIdentifier>, String) final;
    void unregisterServiceWorkerClient(WebCore::ScriptExecutionContextIdentifier) final;
    void scheduleUnregisterJobInServer(WebCore::ServiceWorkerRegistrationIdentifier, WebCore::ServiceWorkerOrClientIdentifier, ExceptionOrBoolCallbackArgument) final;
    void matchRegistration(WebCore::SecurityOriginData, URL, RegistrationCallbackArgument) final;
    void whenRegistrationReady(WebCore::SecurityOriginData, URL, WhenRegistrationReadyCallbackArgument) final;
    void getRegistrations(WebCore::SecurityOriginData, URL, GetRegistrationsCallbackArgument) final;
    void whenServiceWorkerIsTerminatedForTesting(WebCore::ServiceWorkerIdentifier, WebCore::VoidCompletionHandlerArgument) final;
    void didResolveRegistrationPromise(WebCore::ServiceWorkerRegistrationKey) final;
    void storeRegistrationsOnDiskForTesting(WebCore::VoidCompletionHandlerArgument) final;
    void subscribeToPushService(WebCore::ServiceWorkerRegistrationIdentifier, Vector<uint8_t>, SubscribeToPushServiceCallbackArgument) final;
    void unsubscribeFromPushService(WebCore::ServiceWorkerRegistrationIdentifier, WebCore::PushSubscriptionIdentifier, ExceptionOrBoolCallbackArgument) final;
    void getPushSubscription(WebCore::ServiceWorkerRegistrationIdentifier, GetPushSubscriptionCallbackArgument) final;
    void getPushPermissionState(WebCore::ServiceWorkerRegistrationIdentifier, GetPushPermissionStateCallbackArgument) final;
#if ENABLE(NOTIFICATION_EVENT)
    void getNotifications(URL, String, GetNotificationsCallbackArgument) final;
#endif
    void enableNavigationPreload(WebCore::ServiceWorkerRegistrationIdentifier, ExceptionOrVoidCallbackArgument) final;
    void disableNavigationPreload(WebCore::ServiceWorkerRegistrationIdentifier, ExceptionOrVoidCallbackArgument) final;
    void setNavigationPreloadHeaderValue(WebCore::ServiceWorkerRegistrationIdentifier, String, ExceptionOrVoidCallbackArgument) final;
    void getNavigationPreloadState(WebCore::ServiceWorkerRegistrationIdentifier, ExceptionOrNavigationPreloadStateCallbackArgument) final;
    void startBackgroundFetch(WebCore::ServiceWorkerRegistrationIdentifier, String, Vector<WebCore::BackgroundFetchRequest>, WebCore::BackgroundFetchOptions, ExceptionOrBackgroundFetchInformationCallbackArgument) final;
    void backgroundFetchInformation(WebCore::ServiceWorkerRegistrationIdentifier, String, ExceptionOrBackgroundFetchInformationCallbackArgument) final;
    void backgroundFetchIdentifiers(WebCore::ServiceWorkerRegistrationIdentifier, BackgroundFetchIdentifiersCallbackArgument) final;
    void abortBackgroundFetch(WebCore::ServiceWorkerRegistrationIdentifier, String, AbortBackgroundFetchCallbackArgument) final;
    void matchBackgroundFetch(WebCore::ServiceWorkerRegistrationIdentifier, String, WebCore::RetrieveRecordsOptions, MatchBackgroundFetchCallbackArgument) final;
    void retrieveRecordResponse(WebCore::BackgroundFetchRecordIdentifier, RetrieveRecordResponseCallbackArgument) final;
    void retrieveRecordResponseBody(WebCore::BackgroundFetchRecordIdentifier, RetrieveRecordResponseBodyCallbackArgument) final;
    void addCookieChangeSubscriptions(WebCore::ServiceWorkerRegistrationIdentifier, Vector<WebCore::CookieChangeSubscription>, ExceptionOrVoidCallbackArgument) final;
    void removeCookieChangeSubscriptions(WebCore::ServiceWorkerRegistrationIdentifier, Vector<WebCore::CookieChangeSubscription>, ExceptionOrVoidCallbackArgument) final;
    void cookieChangeSubscriptions(WebCore::ServiceWorkerRegistrationIdentifier, ExceptionOrCookieChangeSubscriptionsCallbackArgument) final;
    Ref<AddRoutePromise> addRoutes(WebCore::ServiceWorkerRegistrationIdentifier id, Vector<WebCore::ServiceWorkerRoute>&& routes) final
    {
        struct Converter {
            static auto convertError(IPC::Error) { return makeUnexpected(WebCore::ExceptionData { WebCore::ExceptionCode::TypeError, "Internal error"_s }); }
        };
        return networkConnection().sendWithPromisedReply<Converter>(Messages::WebSWServerConnection::AddRoutes { id, routes }, 0);
    }

    // IPC message handlers implemented in Swift.
    void postMessageToServiceWorkerClient(WebCore::ScriptExecutionContextIdentifier, MessageWithPortsArg, WebCore::ServiceWorkerData, WebCore::SecurityOriginData);
    void postMessageToServiceWorkerClientAndNotifyWhenDispatched(WebCore::ScriptExecutionContextIdentifier id, WebCore::MessageWithMessagePorts&& msg, WebCore::ServiceWorkerData&& src, WebCore::SecurityOriginData&& origin, CompletionHandler<void()>&& cb) { postMessageToServiceWorkerClientAndNotifyWhenDispatchedImpl(id, WTF::move(msg), WTF::move(src), WTF::move(origin), WTF::move(cb)); }
    void postMessageToServiceWorkerClientAndNotifyWhenDispatchedImpl(WebCore::ScriptExecutionContextIdentifier, MessageWithPortsArg, WebCore::ServiceWorkerData, WebCore::SecurityOriginData, VoidCallbackArgument);
    void setServiceWorkerClientIsControlled(WebCore::ScriptExecutionContextIdentifier id, WebCore::ServiceWorkerRegistrationData&& data, CompletionHandler<void(bool)>&& cb) { setServiceWorkerClientIsControlledImpl(id, WTF::move(data), WTF::move(cb)); }
    void setServiceWorkerClientIsControlledImpl(WebCore::ScriptExecutionContextIdentifier, WebCore::ServiceWorkerRegistrationData, BoolCallbackArgument);
    void focusServiceWorkerClient(WebCore::ScriptExecutionContextIdentifier id, CompletionHandler<void(std::optional<WebCore::ServiceWorkerClientData>&&)>&& cb) { focusServiceWorkerClientImpl(id, WTF::move(cb)); }
    void focusServiceWorkerClientImpl(WebCore::ScriptExecutionContextIdentifier, WebCore::FindClientCallbackArgument);
    void notifyRecordResponseBodyChunk(RetrieveRecordResponseBodyCallbackIdentifier, IPC::SharedBufferReference);
    void notifyRecordResponseBodyEnd(RetrieveRecordResponseBodyCallbackIdentifier, WebCore::ResourceError);
    void setSWOriginTableSharedMemory(SharedMemoryHandleArg);
    void setSWOriginTableIsImported();

    void dispatchMessageToClient(WebCore::ScriptExecutionContextIdentifier id, MessageWithPortsArg msg, WebCore::ServiceWorkerData src, WebCore::SecurityOriginData origin, bool notify, VoidCallbackArgument onDispatched)
    {
        if (!notify) {
            if (auto cb = onDispatched.take())
                cb();
            return dispatchMessageToServiceWorkerClient(id, msg.take(), WTF::move(src), origin, CompletionHandlerCallingScope { });
        }
        dispatchMessageToServiceWorkerClient(id, msg.take(), WTF::move(src), origin, CompletionHandlerCallingScope { CompletionHandler<void()> { [cb = onDispatched.take()] mutable { ensureOnMainThread(WTF::move(cb)); }, CompletionHandlerCallThread::AnyThread } });
    }

    WebCore::SWServerConnectionIdentifier m_identifier;
    const Ref<WebSWOriginTable> m_swOriginTable;
    bool m_isThrottleable { true };
};

} // namespace WebKit
