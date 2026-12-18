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
#include <WebCore/FetchIdentifier.h>
#include <WebCore/NotificationData.h>
#include <WebCore/NotificationPayload.h>
#include <WebCore/PageIdentifier.h>
#include <WebCore/PushSubscriptionData.h>
#include <WebCore/ServiceWorkerClientData.h>
#include <WebCore/ServiceWorkerClientQueryOptions.h>
#include <WebCore/ServiceWorkerIdentifier.h>
#include <WebCore/ServiceWorkerTypes.h>
#include <WebCore/ServiceWorkerThreadProxy.h>
#include <wtf/AbstractRefCounted.h>
#include <wtf/CompletionHandler.h>
#include <wtf/HashMap.h>
#include <wtf/Lock.h>
#include <wtf/RefCountable.h>
#include <wtf/TZoneMalloc.h>
#include <wtf/URLHash.h>

namespace WebCore {

class PendingStreamState;
class SecurityOriginData;
class SerializedScriptValue;
class ServiceWorkerGlobalScope;

struct NotificationPayload;

template<typename> class ExceptionOr;

class SWContextManager {
public:
    NODELETE WEBCORE_EXPORT static SWContextManager& singleton();

    class Connection : public AbstractRefCounted {
    public:
        virtual ~Connection() { }

        virtual void establishConnection(WTF::MoveOnlyArgument<CompletionHandler<void()>>) = 0;
        virtual void postMessageToServiceWorkerClient(ScriptExecutionContextIdentifier destinationIdentifier, MessageWithMessagePorts, ServiceWorkerIdentifier source, SecurityOriginData sourceOrigin) = 0;
        virtual void serviceWorkerStarted(std::optional<ServiceWorkerJobDataIdentifier>, ServiceWorkerIdentifier, bool doesHandleFetch) = 0;
        virtual void serviceWorkerFailedToStart(std::optional<ServiceWorkerJobDataIdentifier>, ServiceWorkerIdentifier, String message) = 0;
        virtual void didFinishInstall(std::optional<ServiceWorkerJobDataIdentifier>, ServiceWorkerIdentifier, bool wasSuccessful) = 0;
        virtual void didFinishActivation(ServiceWorkerIdentifier) = 0;
        virtual void setServiceWorkerHasPendingEvents(ServiceWorkerIdentifier, bool) = 0;
        virtual void workerTerminated(ServiceWorkerIdentifier) = 0;
        virtual void skipWaiting(ServiceWorkerIdentifier, VoidCompletionHandlerArgument) = 0;
        virtual void setScriptResource(ServiceWorkerIdentifier, URL, WTF::MoveOnlyArgument<ServiceWorkerContextData::ImportedScript>) = 0;

        using FindClientByIdentifierCallback = CompletionHandler<void(std::optional<ServiceWorkerClientData>&&)>;
        using FindClientByIdentifierCallbackArgument = MoveOnlyArgument<FindClientByIdentifierCallback>;
        virtual void findClientByVisibleIdentifier(ServiceWorkerIdentifier, String, FindClientByIdentifierCallbackArgument) = 0;
        using MatchAllCallbackArgument = MoveOnlyArgument<ServiceWorkerClientsMatchAllCallback>;
        virtual void matchAll(ServiceWorkerIdentifier, ServiceWorkerClientQueryOptions, MatchAllCallbackArgument) = 0;
        using ClaimCallbackArgument = MoveOnlyArgument<CompletionHandler<void(ExceptionOr<void>&&)>>;
        virtual void claim(ServiceWorkerIdentifier, ClaimCallbackArgument) = 0;
        virtual void focus(ScriptExecutionContextIdentifier, FindClientByIdentifierCallbackArgument) = 0;

        using OpenWindowCallback = CompletionHandler<void(ExceptionOr<std::optional<ServiceWorkerClientData>>&&)>;
        using OpenWindowCallbackArgument = MoveOnlyArgument<OpenWindowCallback>;
        virtual void openWindow(ServiceWorkerIdentifier, URL, OpenWindowCallbackArgument) = 0;

        using NavigateCallback = CompletionHandler<void(ExceptionOr<std::optional<WebCore::ServiceWorkerClientData>>&&)>;
        using NavigateCallbackArgument = MoveOnlyArgument<NavigateCallback>;
        virtual void navigate(ScriptExecutionContextIdentifier, ServiceWorkerIdentifier, URL, NavigateCallbackArgument) = 0;

        virtual void didFailHeartBeatCheck(ServiceWorkerIdentifier) = 0;
        virtual void setAsInspected(ServiceWorkerIdentifier, bool) = 0;

        virtual bool isThrottleable() const = 0;
        virtual PageIdentifier pageIdentifier() const = 0;

        virtual void stop() = 0;

        virtual void reportConsoleMessage(ServiceWorkerIdentifier, MessageSource, MessageLevel, String message, uint64_t requestIdentifier) = 0;

        bool isClosed() const { return m_isClosed; }

        virtual void removeNavigationFetch(SWServerConnectionIdentifier, FetchIdentifier) = 0;

        virtual void startPendingStreamUploadForwarding(PendingStreamState&) = 0;
        virtual void cancelPendingStreamUploadForwarding(PendingStreamState&) = 0;

        virtual bool isWebSWContextManagerConnection() const { return false; }

    protected:
        void setAsClosed() { m_isClosed = true; }

    private:
        bool m_isClosed { false };
    };

    using RefConnection = Ref<Connection>;
    using RefPtrConnection = RefPtr<Connection>;
    using RefServiceWorkerThreadProxy = Ref<ServiceWorkerThreadProxy>;
    using RefPtrServiceWorkerThreadProxy = RefPtr<ServiceWorkerThreadProxy>;
    using VoidFunctionArgument = MoveOnlyArgument<Function<void()>>;
    using OptionalNotificationPayload = std::optional<NotificationPayload>;
    using PushEventCallbackArgument = MoveOnlyArgument<CompletionHandler<void(bool, std::optional<NotificationPayload>&&)>>;
    using OptionalPushSubscriptionData = std::optional<PushSubscriptionData>;
    using GlobalScopeTaskArgument = MoveOnlyArgument<Function<void(ServiceWorkerGlobalScope&)>>;

    WEBCORE_EXPORT void setConnection(RefConnection);
    NODELETE WEBCORE_EXPORT Connection* connection() const;

    WEBCORE_EXPORT void registerServiceWorkerThreadForInstall(RefServiceWorkerThreadProxy, VoidFunctionArgument debuggerTasksStartedCallback = Function<void()> { });
    WEBCORE_EXPORT ServiceWorkerThreadProxy* serviceWorkerThreadProxy(ServiceWorkerIdentifier) const;
    WEBCORE_EXPORT RefPtr<ServiceWorkerThreadProxy> serviceWorkerThreadProxyFromBackgroundThread(ServiceWorkerIdentifier) const;
    WEBCORE_EXPORT void fireInstallEvent(ServiceWorkerIdentifier);
    WEBCORE_EXPORT void fireActivateEvent(ServiceWorkerIdentifier);
    WEBCORE_EXPORT void firePushEvent(ServiceWorkerIdentifier, OptionalByteVector, OptionalNotificationPayload, PushEventCallbackArgument);
    WEBCORE_EXPORT void firePushSubscriptionChangeEvent(ServiceWorkerIdentifier, OptionalPushSubscriptionData newSubscriptionData, OptionalPushSubscriptionData oldSubscriptionData);
    WEBCORE_EXPORT void fireNotificationEvent(ServiceWorkerIdentifier, NotificationData, NotificationEventType, BoolCompletionHandlerArgument);
    WEBCORE_EXPORT void fireBackgroundFetchEvent(ServiceWorkerIdentifier, BackgroundFetchInformation, BoolCompletionHandlerArgument);
    WEBCORE_EXPORT void fireBackgroundFetchClickEvent(ServiceWorkerIdentifier, BackgroundFetchInformation, BoolCompletionHandlerArgument);

    WEBCORE_EXPORT void terminateWorker(ServiceWorkerIdentifier, Seconds timeout, VoidFunctionArgument);

    void forEachServiceWorker(NOESCAPE const Function<Function<void(ScriptExecutionContext&)>()>&);

    WEBCORE_EXPORT bool postTaskToServiceWorker(ServiceWorkerIdentifier, GlobalScopeTaskArgument);
    WEBCORE_EXPORT bool stopRunningDebuggerTasksOnServiceWorker(ServiceWorkerIdentifier);

    using ServiceWorkerCreationCallback = void(uint64_t);
    void setServiceWorkerCreationCallback(ServiceWorkerCreationCallback* callback) { m_serviceWorkerCreationCallback = callback; }

    WEBCORE_EXPORT void stopAllServiceWorkers();

    static constexpr Seconds workerTerminationTimeout { 10_s };
    static constexpr Seconds syncWorkerTerminationTimeout { 100_ms }; // Only used by layout tests.

    WEBCORE_EXPORT void setAsInspected(ServiceWorkerIdentifier, bool);
    WEBCORE_EXPORT void setInspectable(bool);

    WEBCORE_EXPORT void updateRegistrationState(ServiceWorkerRegistrationIdentifier, ServiceWorkerRegistrationState, OptionalServiceWorkerData);
    WEBCORE_EXPORT void updateWorkerState(ServiceWorkerIdentifier, ServiceWorkerState);
    WEBCORE_EXPORT void fireUpdateFoundEvent(ServiceWorkerRegistrationIdentifier);
    WEBCORE_EXPORT void setRegistrationLastUpdateTime(ServiceWorkerRegistrationIdentifier, WallTime);
    WEBCORE_EXPORT void setRegistrationUpdateViaCache(ServiceWorkerRegistrationIdentifier, ServiceWorkerUpdateViaCache);
    // Can be called from any thread.
    WEBCORE_EXPORT void removeFetch(ServiceWorkerIdentifier, SWServerConnectionIdentifier, FetchIdentifier, bool isNavigationFetch);

private:
    SWContextManager() = default;

    void startedServiceWorker(std::optional<ServiceWorkerJobDataIdentifier>, ServiceWorkerIdentifier, String exceptionMessage, bool doesHandleFetch);
    NO_RETURN_DUE_TO_CRASH void serviceWorkerFailedToTerminate(ServiceWorkerIdentifier);

    void stopWorker(ServiceWorkerThreadProxy&, Seconds, Function<void()>&&);

    HashMap<ServiceWorkerIdentifier, Ref<ServiceWorkerThreadProxy>> m_workerMap WTF_GUARDED_BY_LOCK(m_workerMapLock);
    mutable Lock m_workerMapLock;
    RefPtr<Connection> m_connection;
    ServiceWorkerCreationCallback* m_serviceWorkerCreationCallback { nullptr };

    class ServiceWorkerTerminationRequest {
        WTF_MAKE_TZONE_ALLOCATED(ServiceWorkerTerminationRequest);
    public:
        ServiceWorkerTerminationRequest(SWContextManager&, ServiceWorkerIdentifier, Seconds timeout);

    private:
        Timer m_timeoutTimer;
    };
    HashMap<ServiceWorkerIdentifier, std::unique_ptr<ServiceWorkerTerminationRequest>> m_pendingServiceWorkerTerminationRequests;
};

} // namespace WebCore
