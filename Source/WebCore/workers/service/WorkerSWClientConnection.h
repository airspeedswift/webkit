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

#include <WebCore/SWClientConnection.h>
#include <WebCore/WorkerFetchResult.h>
#include <wtf/Forward.h>
#include <wtf/RefCountable.h>
#include <wtf/SwiftBridging.h>

namespace WebCore {

class WorkerGlobalScope;
class WorkerThread;

struct CookieChangeSubscription;

class SWIFT_PRIVATE_FILEID("WebCore/SWClientConnection.swift") WorkerSWClientConnection final : public SWClientConnection {
public:
    static Ref<WorkerSWClientConnection> create(WorkerGlobalScope& scope) { return adoptRef(*new WorkerSWClientConnection { scope }); }
    ~WorkerSWClientConnection();

    void registerServiceWorkerClient(ClientOrigin, ServiceWorkerClientData, std::optional<ServiceWorkerRegistrationIdentifier>, String userAgent) final;
    void unregisterServiceWorkerClient(ScriptExecutionContextIdentifier) final;

    static bool scheduleReplyDelivery(uint64_t connectionKey, uint64_t replyID);
    void registerWorkerThread(uint64_t connectionKey);
    static void unregisterWorkerThread(uint64_t connectionKey);
    static void runSyncOnMainThread(uint64_t requestID);

private:
    explicit WorkerSWClientConnection(WorkerGlobalScope&);

    void initializeWorkerSwiftState();
    void destroyWorkerSwiftState();

    void matchRegistration(SecurityOriginData, URL, RegistrationCallbackArgument) final;
    void getRegistrations(SecurityOriginData, URL, GetRegistrationsCallbackArgument) final;
    void whenRegistrationReady(SecurityOriginData, URL, WhenRegistrationReadyCallbackArgument) final;
    void addServiceWorkerRegistrationInServer(ServiceWorkerRegistrationIdentifier) final;
    void removeServiceWorkerRegistrationInServer(ServiceWorkerRegistrationIdentifier) final;
    void registerServiceWorkerInServer(ServiceWorkerIdentifier) final;
    void unregisterServiceWorkerInServer(ServiceWorkerIdentifier) final;
    void didResolveRegistrationPromise(ServiceWorkerRegistrationKey) final;
    void postMessageToServiceWorker(ServiceWorkerIdentifier destination, MessageWithMessagePorts, ServiceWorkerOrClientIdentifier source) final;
    SWServerConnectionIdentifier serverConnectionIdentifier() const final;
    bool mayHaveServiceWorkerRegisteredForOrigin(SecurityOriginData) const final;
    void finishFetchingScriptInServer(ServiceWorkerJobDataIdentifier, ServiceWorkerRegistrationKey, WorkerFetchResultArgument) final;
    void scheduleJobInServer(ServiceWorkerJobData) final;
    void scheduleJob(ServiceWorkerOrClientIdentifier, ServiceWorkerJobData) final;
    void scheduleUnregisterJobInServer(ServiceWorkerRegistrationIdentifier, ServiceWorkerOrClientIdentifier, ExceptionOrBoolCallbackArgument) final;
    void subscribeToPushService(ServiceWorkerRegistrationIdentifier, Vector<uint8_t>, SubscribeToPushServiceCallbackArgument) final;
    void unsubscribeFromPushService(ServiceWorkerRegistrationIdentifier, PushSubscriptionIdentifier, ExceptionOrBoolCallbackArgument) final;
    void getPushSubscription(ServiceWorkerRegistrationIdentifier, GetPushSubscriptionCallbackArgument) final;
    void getPushPermissionState(ServiceWorkerRegistrationIdentifier, GetPushPermissionStateCallbackArgument) final;
#if ENABLE(NOTIFICATION_EVENT)
    void getNotifications(URL, String, GetNotificationsCallbackArgument) final;
#endif

    void enableNavigationPreload(ServiceWorkerRegistrationIdentifier, ExceptionOrVoidCallbackArgument) final;
    void disableNavigationPreload(ServiceWorkerRegistrationIdentifier, ExceptionOrVoidCallbackArgument) final;
    void setNavigationPreloadHeaderValue(ServiceWorkerRegistrationIdentifier, String, ExceptionOrVoidCallbackArgument) final;
    void getNavigationPreloadState(ServiceWorkerRegistrationIdentifier, ExceptionOrNavigationPreloadStateCallbackArgument) final;

    void startBackgroundFetch(ServiceWorkerRegistrationIdentifier, String, Vector<BackgroundFetchRequest>, BackgroundFetchOptions, ExceptionOrBackgroundFetchInformationCallbackArgument) final;
    void backgroundFetchInformation(ServiceWorkerRegistrationIdentifier, String, ExceptionOrBackgroundFetchInformationCallbackArgument) final;
    void backgroundFetchIdentifiers(ServiceWorkerRegistrationIdentifier, BackgroundFetchIdentifiersCallbackArgument) final;
    void abortBackgroundFetch(ServiceWorkerRegistrationIdentifier, String, AbortBackgroundFetchCallbackArgument) final;
    void matchBackgroundFetch(ServiceWorkerRegistrationIdentifier, String, RetrieveRecordsOptions, MatchBackgroundFetchCallbackArgument) final;
    void retrieveRecordResponse(BackgroundFetchRecordIdentifier, RetrieveRecordResponseCallbackArgument) final;
    void retrieveRecordResponseBody(BackgroundFetchRecordIdentifier, RetrieveRecordResponseBodyCallbackArgument) final;

    void addCookieChangeSubscriptions(ServiceWorkerRegistrationIdentifier, Vector<CookieChangeSubscription>, ExceptionOrVoidCallbackArgument) final;
    void removeCookieChangeSubscriptions(ServiceWorkerRegistrationIdentifier, Vector<CookieChangeSubscription>, ExceptionOrVoidCallbackArgument) final;
    void cookieChangeSubscriptions(ServiceWorkerRegistrationIdentifier, ExceptionOrCookieChangeSubscriptionsCallbackArgument) final;
    Ref<AddRoutePromise> addRoutes(ServiceWorkerRegistrationIdentifier, Vector<ServiceWorkerRoute>&&) final;

    void deliverQueuedReply(uint64_t replyID);
    static void executeSyncRequestOnMainThread(uint64_t requestID);

    const Ref<WorkerThread> m_thread;
};

} // namespace WebCore
