/*
 * Copyright (C) 2017 Apple Inc. All rights reserved.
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

#include <WebCore/BackgroundFetchInformation.h>
#include <WebCore/BackgroundFetchOptions.h>
#include <WebCore/BackgroundFetchRecordIdentifier.h>
#include <WebCore/ExceptionData.h>
#include <WebCore/MIMETypeRegistry.h>
#include <WebCore/NavigationPreloadState.h>
#include <WebCore/NotificationData.h>
#include <WebCore/PushPermissionState.h>
#include <WebCore/PushSubscriptionData.h>
#include <WebCore/ResourceError.h>
#include <WebCore/ResourceResponse.h>
#include <WebCore/RetrieveRecordsOptions.h>
#include <WebCore/ScriptExecutionContextIdentifier.h>
#include <WebCore/ServiceWorkerJob.h>
#include <WebCore/ServiceWorkerTypes.h>
#include <WebCore/SharedBuffer.h>
#include <wtf/CompletionHandler.h>
#include <wtf/Forward.h>
#include <wtf/HashMap.h>
#include <wtf/NativePromise.h>
#include <wtf/RefCountable.h>
#include <wtf/RefCounted.h>
#include <wtf/RefPtr.h>
#include <wtf/SwiftBridging.h>

namespace WebCore {

class ResourceError;
class ResourceResponse;
class SecurityOrigin;
class ScriptExecutionContext;
class SerializedScriptValue;
class ServiceWorkerContainer;
class ServiceWorkerRegistration;
class SharedBuffer;
enum class ServiceWorkerRegistrationState : uint8_t;
enum class ServiceWorkerState : uint8_t;
enum class ShouldNotifyWhenResolved : bool;
struct BackgroundFetchInformation;
struct BackgroundFetchOptions;
struct BackgroundFetchRecordInformation;
struct BackgroundFetchRequest;
struct CacheQueryOptions;
struct CookieChangeSubscription;
struct ClientOrigin;
struct ExceptionData;
struct MessageWithMessagePorts;
struct NotificationData;
struct ResourceResponseData;
struct RetrieveRecordsOptions;
struct ServiceWorkerClientData;
struct ServiceWorkerClientPendingMessage;
struct ServiceWorkerData;
struct ServiceWorkerRegistrationData;
struct ServiceWorkerRoute;
struct WorkerFetchResult;
template<typename> class ExceptionOr;

class SWIFT_PRIVATE_FILEID("WebCore/SWClientConnection.swift") SWClientConnection : public RefCounted<SWClientConnection> {
public:
    WEBCORE_EXPORT virtual ~SWClientConnection();

    static Ref<SWClientConnection> fromScriptExecutionContext(ScriptExecutionContext&);

    using RegistrationCallback = CompletionHandler<void(std::optional<ServiceWorkerRegistrationData>&&)>;
    using RegistrationCallbackArgument = WTF::MoveOnlyArgument<RegistrationCallback>;
    virtual void matchRegistration(SecurityOriginData topOrigin, URL clientURL, RegistrationCallbackArgument) = 0;

    using GetRegistrationsCallback = CompletionHandler<void(Vector<ServiceWorkerRegistrationData>&&)>;
    using GetRegistrationsCallbackArgument = WTF::MoveOnlyArgument<GetRegistrationsCallback>;
    virtual void getRegistrations(SecurityOriginData topOrigin, URL clientURL, GetRegistrationsCallbackArgument) = 0;

    using WhenRegistrationReadyCallback = Function<void(ServiceWorkerRegistrationData&&)>;
    using WhenRegistrationReadyCallbackArgument = WTF::MoveOnlyArgument<WhenRegistrationReadyCallback>;
    virtual void whenRegistrationReady(SecurityOriginData topOrigin, URL clientURL, WhenRegistrationReadyCallbackArgument) = 0;

    virtual void addServiceWorkerRegistrationInServer(ServiceWorkerRegistrationIdentifier) = 0;
    virtual void removeServiceWorkerRegistrationInServer(ServiceWorkerRegistrationIdentifier) = 0;
    using ExceptionOrBoolCallbackArgument = WTF::MoveOnlyArgument<CompletionHandler<void(ExceptionOr<bool>&&)>>;
    virtual void scheduleUnregisterJobInServer(ServiceWorkerRegistrationIdentifier, ServiceWorkerOrClientIdentifier, ExceptionOrBoolCallbackArgument) = 0;

    virtual void registerServiceWorkerInServer(ServiceWorkerIdentifier) = 0;
    virtual void unregisterServiceWorkerInServer(ServiceWorkerIdentifier) = 0;

    WEBCORE_EXPORT virtual void scheduleJob(ServiceWorkerOrClientIdentifier, ServiceWorkerJobData);

    virtual void didResolveRegistrationPromise(ServiceWorkerRegistrationKey) = 0;

    virtual void postMessageToServiceWorker(ServiceWorkerIdentifier destination, MessageWithMessagePorts, ServiceWorkerOrClientIdentifier source) = 0;

    virtual SWServerConnectionIdentifier serverConnectionIdentifier() const = 0;
    virtual bool mayHaveServiceWorkerRegisteredForOrigin(SecurityOriginData) const = 0;

    virtual void registerServiceWorkerClient(ClientOrigin, ServiceWorkerClientData, std::optional<ServiceWorkerRegistrationIdentifier>, String userAgent) = 0;
    virtual void unregisterServiceWorkerClient(ScriptExecutionContextIdentifier) = 0;

    using WorkerFetchResultArgument = WTF::MoveOnlyArgument<WorkerFetchResult>;
    virtual void finishFetchingScriptInServer(ServiceWorkerJobDataIdentifier, ServiceWorkerRegistrationKey, WorkerFetchResultArgument) = 0;

    virtual void storeRegistrationsOnDiskForTesting(VoidCompletionHandlerArgument callback) { callback.take()(); }
    virtual void whenServiceWorkerIsTerminatedForTesting(ServiceWorkerIdentifier, VoidCompletionHandlerArgument callback) { callback.take()(); }
    
    using SubscribeToPushServiceCallback = CompletionHandler<void(ExceptionOr<PushSubscriptionData>&&)>;
    using SubscribeToPushServiceCallbackArgument = WTF::MoveOnlyArgument<SubscribeToPushServiceCallback>;
    virtual void subscribeToPushService(ServiceWorkerRegistrationIdentifier, Vector<uint8_t> applicationServerKey, SubscribeToPushServiceCallbackArgument) = 0;
    
    using UnsubscribeFromPushServiceCallback = CompletionHandler<void(ExceptionOr<bool>&&)>;
    virtual void unsubscribeFromPushService(ServiceWorkerRegistrationIdentifier, PushSubscriptionIdentifier, ExceptionOrBoolCallbackArgument) = 0;
    
    using GetPushSubscriptionCallback = CompletionHandler<void(ExceptionOr<std::optional<PushSubscriptionData>>&&)>;
    using GetPushSubscriptionCallbackArgument = WTF::MoveOnlyArgument<GetPushSubscriptionCallback>;
    virtual void getPushSubscription(ServiceWorkerRegistrationIdentifier, GetPushSubscriptionCallbackArgument) = 0;

    using GetPushPermissionStateCallback = CompletionHandler<void(ExceptionOr<PushPermissionState>&&)>;
    using GetPushPermissionStateCallbackArgument = WTF::MoveOnlyArgument<GetPushPermissionStateCallback>;
    virtual void getPushPermissionState(ServiceWorkerRegistrationIdentifier, GetPushPermissionStateCallbackArgument) = 0;

#if ENABLE(NOTIFICATION_EVENT)
    using GetNotificationsCallback = CompletionHandler<void(ExceptionOr<Vector<NotificationData>>&&)>;
    using GetNotificationsCallbackArgument = WTF::MoveOnlyArgument<GetNotificationsCallback>;
    virtual void getNotifications(URL, String, GetNotificationsCallbackArgument) = 0;
#endif

    using ExceptionOrVoidCallback = CompletionHandler<void(ExceptionOr<void>&&)>;
    using ExceptionOrVoidCallbackArgument = WTF::MoveOnlyArgument<ExceptionOrVoidCallback>;
    virtual void enableNavigationPreload(ServiceWorkerRegistrationIdentifier, ExceptionOrVoidCallbackArgument) = 0;
    virtual void disableNavigationPreload(ServiceWorkerRegistrationIdentifier, ExceptionOrVoidCallbackArgument) = 0;
    virtual void setNavigationPreloadHeaderValue(ServiceWorkerRegistrationIdentifier, String, ExceptionOrVoidCallbackArgument) = 0;
    using ExceptionOrNavigationPreloadStateCallback = CompletionHandler<void(ExceptionOr<NavigationPreloadState>&&)>;
    using ExceptionOrNavigationPreloadStateCallbackArgument = WTF::MoveOnlyArgument<ExceptionOrNavigationPreloadStateCallback>;
    virtual void getNavigationPreloadState(ServiceWorkerRegistrationIdentifier, ExceptionOrNavigationPreloadStateCallbackArgument) = 0;

    WEBCORE_EXPORT void registerServiceWorkerClients();
    bool isClosed() const { return m_isClosed; }

    using ExceptionOrBackgroundFetchInformationCallback = CompletionHandler<void(ExceptionOr<std::optional<BackgroundFetchInformation>>&&)>;
    using ExceptionOrBackgroundFetchInformationCallbackArgument = WTF::MoveOnlyArgument<ExceptionOrBackgroundFetchInformationCallback>;
    virtual void startBackgroundFetch(ServiceWorkerRegistrationIdentifier, String, Vector<BackgroundFetchRequest>, BackgroundFetchOptions, ExceptionOrBackgroundFetchInformationCallbackArgument) = 0;
    virtual void backgroundFetchInformation(ServiceWorkerRegistrationIdentifier, String, ExceptionOrBackgroundFetchInformationCallbackArgument) = 0;
    using BackgroundFetchIdentifiersCallback = CompletionHandler<void(Vector<String>&&)>;
    using BackgroundFetchIdentifiersCallbackArgument = WTF::MoveOnlyArgument<BackgroundFetchIdentifiersCallback>;
    virtual void backgroundFetchIdentifiers(ServiceWorkerRegistrationIdentifier, BackgroundFetchIdentifiersCallbackArgument) = 0;
    using AbortBackgroundFetchCallback = CompletionHandler<void(bool)>;
    using AbortBackgroundFetchCallbackArgument = WTF::MoveOnlyArgument<AbortBackgroundFetchCallback>;
    virtual void abortBackgroundFetch(ServiceWorkerRegistrationIdentifier, String, AbortBackgroundFetchCallbackArgument) = 0;
    using MatchBackgroundFetchCallback = CompletionHandler<void(Vector<BackgroundFetchRecordInformation>&&)>;
    using MatchBackgroundFetchCallbackArgument = WTF::MoveOnlyArgument<MatchBackgroundFetchCallback>;
    virtual void matchBackgroundFetch(ServiceWorkerRegistrationIdentifier, String, RetrieveRecordsOptions, MatchBackgroundFetchCallbackArgument) = 0;
    using RetrieveRecordResponseCallback = CompletionHandler<void(ExceptionOr<ResourceResponse>&&)>;
    using RetrieveRecordResponseCallbackArgument = WTF::MoveOnlyArgument<RetrieveRecordResponseCallback>;
    virtual void retrieveRecordResponse(BackgroundFetchRecordIdentifier, RetrieveRecordResponseCallbackArgument) = 0;
    using RetrieveRecordResponseBodyCallback = Function<void(std::expected<RefPtr<SharedBuffer>, ResourceError>&&)>;
    using RetrieveRecordResponseBodyCallbackArgument = WTF::MoveOnlyArgument<RetrieveRecordResponseBodyCallback>;
    virtual void retrieveRecordResponseBody(BackgroundFetchRecordIdentifier, RetrieveRecordResponseBodyCallbackArgument) = 0;

    virtual void addCookieChangeSubscriptions(ServiceWorkerRegistrationIdentifier, Vector<CookieChangeSubscription>, ExceptionOrVoidCallbackArgument) = 0;
    virtual void removeCookieChangeSubscriptions(ServiceWorkerRegistrationIdentifier, Vector<CookieChangeSubscription>, ExceptionOrVoidCallbackArgument) = 0;
    using ExceptionOrCookieChangeSubscriptionsCallback = CompletionHandler<void(ExceptionOr<Vector<CookieChangeSubscription>>&&)>;
    using ExceptionOrCookieChangeSubscriptionsCallbackArgument = WTF::MoveOnlyArgument<ExceptionOrCookieChangeSubscriptionsCallback>;
    virtual void cookieChangeSubscriptions(ServiceWorkerRegistrationIdentifier, ExceptionOrCookieChangeSubscriptionsCallbackArgument) = 0;

    using AddRoutePromise = NativePromise<void, ExceptionData>;
    virtual Ref<AddRoutePromise> addRoutes(ServiceWorkerRegistrationIdentifier, Vector<ServiceWorkerRoute>&&) = 0;

    using OptionalServiceWorkerRegistrationData = std::optional<ServiceWorkerRegistrationData>;
    using CookieChangeSubscriptionVector = Vector<CookieChangeSubscription>;
    using BackgroundFetchRequestVector = Vector<BackgroundFetchRequest>;
    using BackgroundFetchRecordInformationVector = Vector<BackgroundFetchRecordInformation>;
    using ExceptionOrBool = ExceptionOr<bool>;
    using ExceptionOrVoid = ExceptionOr<void>;
    using ExceptionOrPushSubscriptionData = ExceptionOr<PushSubscriptionData>;
    using ExceptionOrOptionalPushSubscriptionData = ExceptionOr<std::optional<PushSubscriptionData>>;
    using ExceptionOrPushPermissionState = ExceptionOr<PushPermissionState>;
#if ENABLE(NOTIFICATION_EVENT)
    using ExceptionOrNotificationDataVector = ExceptionOr<Vector<NotificationData>>;
#endif
    using ExceptionOrNavigationPreloadState = ExceptionOr<NavigationPreloadState>;
    using ExceptionOrOptionalBackgroundFetchInformation = ExceptionOr<std::optional<BackgroundFetchInformation>>;
    using ExceptionOrResourceResponseData = ExceptionOr<ResourceResponseData>;
    using ExceptionOrCookieChangeSubscriptionVector = ExceptionOr<Vector<CookieChangeSubscription>>;

    static std::expected<RefPtr<SharedBuffer>, ResourceError> makeExpectedResponseBody(SharedBuffer* buffer) { return RefPtr { buffer }; }
    static SharedBuffer* expectedResponseBodyBuffer(const std::expected<RefPtr<SharedBuffer>, ResourceError>& result) { return result.has_value() ? result.value().get() : nullptr; }
    static ResourceError expectedResponseBodyError(const std::expected<RefPtr<SharedBuffer>, ResourceError>& result) { return result.has_value() ? ResourceError { } : result.error().isolatedCopy(); }
    static bool isSupportedJavaScriptMIMEType(const String& mimeType) { return MIMETypeRegistry::isSupportedJavaScriptMIMEType(mimeType); }
    static ExceptionOr<ResourceResponse> fromCrossThreadResponse(ExceptionOrResourceResponseData&& data) { return data.hasException() ? ExceptionOr<ResourceResponse> { data.releaseException() } : ExceptionOr<ResourceResponse> { ResourceResponse::fromCrossThreadData(data.releaseReturnValue()) }; }
    static ExceptionOrResourceResponseData toCrossThreadResponse(ExceptionOr<ResourceResponse>&& result) { return result.hasException() ? ExceptionOrResourceResponseData { result.releaseException().isolatedCopy() } : ExceptionOrResourceResponseData { result.releaseReturnValue().crossThreadData() }; }

    struct ContainerBroadcast {
        enum class Kind : uint8_t {
            UpdateRegistrationState,
            UpdateWorkerState,
            FireUpdateFoundEvent,
            SetRegistrationLastUpdateTime,
            SetRegistrationUpdateViaCache,
            UpdateBackgroundFetchRegistration,
            RegisterServiceWorkerClients,
        };
        ContainerBroadcast() = default;
        Kind kind { Kind::RegisterServiceWorkerClients };
        ServiceWorkerRegistrationIdentifier registrationIdentifier { MarkableTraits<ServiceWorkerRegistrationIdentifier>::emptyValue() };
        ServiceWorkerRegistrationState registrationState { ServiceWorkerRegistrationState::Installing };
        OptionalServiceWorkerData serviceWorkerData;
        ServiceWorkerIdentifier workerIdentifier { MarkableTraits<ServiceWorkerIdentifier>::emptyValue() };
        ServiceWorkerState workerState { ServiceWorkerState::Parsed };
        WallTime lastUpdateTime;
        ServiceWorkerUpdateViaCache updateViaCache { ServiceWorkerUpdateViaCache::Imports };
        std::optional<BackgroundFetchInformation> backgroundFetchInformation;
    };

    static void applyContainerBroadcast(ScriptExecutionContext&, const ContainerBroadcast&);
    static void updateBackgroundFetchRegistrationInContext(ScriptExecutionContext&, const BackgroundFetchInformation&);
    static void forEachDedicatedWorker(NOESCAPE const Function<Function<void(ScriptExecutionContext&)>()>&);

    static bool dispatchToJob(ServiceWorkerOrClientIdentifier, ServiceWorkerJobIdentifier, Function<void(Ref<ServiceWorkerJob>)>&&);
    static void postMessageToClient(ScriptExecutionContextIdentifier, MessageWithMessagePorts, ServiceWorkerData, SecurityOriginData, CompletionHandlerCallingScopeArgument);
    static void broadcastContainerUpdate(bool includeServiceWorkers, ContainerBroadcast);
    static void updateControllerForClient(ScriptExecutionContextIdentifier, const OptionalServiceWorkerData&);
    static String localizedDescription(const ResourceError& error) { return error.localizedDescription(); }
#if ENABLE(CONTENT_EXTENSIONS)
    static void reportNetworkUsageToDocument(ScriptExecutionContextIdentifier, uint64_t);
#endif

protected:
    WEBCORE_EXPORT SWClientConnection();

    WEBCORE_EXPORT void jobRejectedInServer(ServiceWorkerJobIdentifier, ExceptionData);
    WEBCORE_EXPORT void registrationJobResolvedInServer(ServiceWorkerJobIdentifier, ServiceWorkerRegistrationData, ShouldNotifyWhenResolved);
    WEBCORE_EXPORT void startScriptFetchForServer(ServiceWorkerJobIdentifier, ServiceWorkerRegistrationKey, FetchOptions::Cache);
    WEBCORE_EXPORT void dispatchMessageToServiceWorkerClient(ScriptExecutionContextIdentifier destinationContextIdentifier, MessageWithMessagePorts, ServiceWorkerData source, SecurityOriginData sourceOrigin, CompletionHandlerCallingScopeArgument messageDispatched);
    WEBCORE_EXPORT void updateRegistrationState(ServiceWorkerRegistrationIdentifier, ServiceWorkerRegistrationState, OptionalServiceWorkerData);
    WEBCORE_EXPORT void updateWorkerState(ServiceWorkerIdentifier, ServiceWorkerState);
    WEBCORE_EXPORT void fireUpdateFoundEvent(ServiceWorkerRegistrationIdentifier);
    WEBCORE_EXPORT void setRegistrationLastUpdateTime(ServiceWorkerRegistrationIdentifier, WallTime);
    WEBCORE_EXPORT void setRegistrationUpdateViaCache(ServiceWorkerRegistrationIdentifier, ServiceWorkerUpdateViaCache);
    WEBCORE_EXPORT void notifyClientsOfControllerChange(ScriptExecutionContextIdentifierSet contextIdentifiers, OptionalServiceWorkerData newController);
    WEBCORE_EXPORT void updateBackgroundFetchRegistration(BackgroundFetchInformation);

#if ENABLE(CONTENT_EXTENSIONS)
    WEBCORE_EXPORT void reportNetworkUsageToWorkerClient(ScriptExecutionContextIdentifier, uint64_t bytesTransferredOverNetwork);
#endif

public:
    WEBCORE_EXPORT void clearPendingJobs();
    void setIsClosed() { m_isClosed = true; }

private:
    virtual void scheduleJobInServer(ServiceWorkerJobData) = 0;

    void destroySwiftState();

    bool m_isClosed { false };
    const AtomicObjectIdentifier<SWClientConnection> m_swiftKey { AtomicObjectIdentifier<SWClientConnection>::generate() };
};

} // namespace WebCore
