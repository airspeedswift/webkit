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

#include <WebCore/BackgroundFetchFailureReason.h>
#include <WebCore/BackgroundFetchInformation.h>
#include <WebCore/ExceptionData.h>
#include <WebCore/NotificationData.h>
#include <WebCore/NotificationEventType.h>
#include <WebCore/NotificationPayload.h>
#include <WebCore/PageIdentifier.h>
#include <WebCore/ScriptExecutionContextIdentifier.h>
#include <WebCore/ServiceWorkerClientData.h>
#include <WebCore/ServiceWorkerClientQueryOptions.h>
#include <WebCore/ServiceWorkerContextData.h>
#include <WebCore/ServiceWorkerIdentifier.h>
#include <WebCore/ServiceWorkerTypes.h>
#include <WebCore/Site.h>
#include <wtf/CheckedPtr.h>
#include <wtf/CompletionHandler.h>
#include <wtf/Identified.h>
#include <wtf/RefCountable.h>
#include <wtf/RefCountedAndCanMakeWeakPtr.h>
#include <wtf/TZoneMallocInlines.h> // NOLINT
#include <wtf/URLHash.h>
#include <wtf/WeakPtr.h>

namespace WebCore {

enum class AdvancedPrivacyProtections : uint16_t;
struct BackgroundFetchInformation;
struct NotificationData;
struct NotificationPayload;
class SWServer;
struct ServiceWorkerClientData;
struct ServiceWorkerContextData;
struct ServiceWorkerJobDataIdentifier;
enum class WorkerThreadMode : bool;

class SWIFT_PRIVATE_FILEID("WebCore/SWServerToContextConnection.swift") SWServerToContextConnection : public RefCountedAndCanMakeWeakPtr<SWServerToContextConnection>, public Identified<SWServerToContextConnectionIdentifier> {
    WTF_MAKE_TZONE_ALLOCATED_INLINE(SWServerToContextConnection);
public:
    virtual ~SWServerToContextConnection() = default;

    NODELETE inline SWServer* server() const;
    RegistrableDomain registrableDomainCopy() const { return m_site.domain(); }
    Site siteCopy() const { return m_site; }

    // This flag gets set when the service worker process is no longer clean (because it has loaded several eTLD+1s).
    bool shouldTerminateWhenPossible() const { return m_shouldTerminateWhenPossible; }
    bool terminateWhenPossible();

    // Messages to the SW host process
    struct FirePushEventReply {
        bool wasProcessed;
        std::optional<NotificationPayload> payload;
    };
    using FirePushEventCallbackArgument = MoveOnlyArgument<CompletionHandler<void(FirePushEventReply)>>;
    virtual void installServiceWorkerContext(ServiceWorkerContextDataArgument, ServiceWorkerData, String userAgent, WorkerThreadMode, OptionSet<AdvancedPrivacyProtections>) = 0;
    virtual void updateAppInitiatedValue(ServiceWorkerIdentifier, LastNavigationWasAppInitiated) = 0;
    virtual void fireInstallEvent(ServiceWorkerIdentifier) = 0;
    virtual void fireActivateEvent(ServiceWorkerIdentifier) = 0;
    virtual void terminateWorker(ServiceWorkerIdentifier) = 0;
    virtual void didSaveScriptsToDisk(ServiceWorkerIdentifier, const ScriptBuffer&, const MemoryCompactRobinHoodHashMap<URL, ScriptBuffer>& importedScripts) = 0;
    virtual void firePushEvent(ServiceWorkerIdentifier, std::optional<Vector<uint8_t>>, std::optional<NotificationPayload>, FirePushEventCallbackArgument) = 0;
    virtual void fireNotificationEvent(ServiceWorkerIdentifier, NotificationData, NotificationEventType, BoolCompletionHandlerArgument) = 0;
    virtual void fireBackgroundFetchEvent(ServiceWorkerIdentifier, BackgroundFetchInformation, BoolCompletionHandlerArgument) = 0;
    virtual void fireBackgroundFetchClickEvent(ServiceWorkerIdentifier, BackgroundFetchInformation, BoolCompletionHandlerArgument) = 0;
    virtual ProcessIdentifier webProcessIdentifier() const = 0;

    // Messages back from the SW host process
    WEBCORE_EXPORT void scriptContextFailedToStart(std::optional<ServiceWorkerJobDataIdentifier>, ServiceWorkerIdentifier, String message);
    WEBCORE_EXPORT void scriptContextStarted(std::optional<ServiceWorkerJobDataIdentifier>, ServiceWorkerIdentifier, bool doesHandleFetch);
    WEBCORE_EXPORT void didFinishInstall(std::optional<ServiceWorkerJobDataIdentifier>, ServiceWorkerIdentifier, bool wasSuccessful);
    WEBCORE_EXPORT void didFinishActivation(ServiceWorkerIdentifier);
    WEBCORE_EXPORT void setServiceWorkerHasPendingEvents(ServiceWorkerIdentifier, bool hasPendingEvents);
    WEBCORE_EXPORT void workerTerminated(ServiceWorkerIdentifier);
    // Swift names a template specialization only through a type alias.
    using ImportedScriptArgument = MoveOnlyArgument<ServiceWorkerContextData::ImportedScript>;
    using MatchAllCallbackArgument = MoveOnlyArgument<CompletionHandler<void(Vector<WebCore::ServiceWorkerClientData>&&)>>;
    using ClaimCallbackArgument = MoveOnlyArgument<CompletionHandler<void(std::optional<ExceptionData>&&)>>;
    WEBCORE_EXPORT void matchAll(ServiceWorkerIdentifier, ServiceWorkerClientQueryOptions, MatchAllCallbackArgument);
    WEBCORE_EXPORT void claim(ServiceWorkerIdentifier, ClaimCallbackArgument);
    WEBCORE_EXPORT void setScriptResource(ServiceWorkerIdentifier, URL scriptURL, ImportedScriptArgument);
    WEBCORE_EXPORT void didFailHeartBeatCheck(ServiceWorkerIdentifier);
    WEBCORE_EXPORT void setAsInspected(ServiceWorkerIdentifier, bool);
    WEBCORE_EXPORT void findClientByVisibleIdentifier(ServiceWorkerIdentifier, String, FindClientCallbackArgument);

    using OpenWindowCallback = CompletionHandler<void(std::expected<std::optional<ServiceWorkerClientData>, ExceptionData>&&)>;
    using OpenWindowCallbackArgument = MoveOnlyArgument<OpenWindowCallback>;
    virtual void openWindow(ServiceWorkerIdentifier, URL, OpenWindowCallback&&) = 0;

    const RegistrableDomain& registrableDomain() const LIFETIME_BOUND { return m_site.domain(); }
    const Site& site() const LIFETIME_BOUND { return m_site; }
    std::optional<ScriptExecutionContextIdentifier> serviceWorkerPageIdentifier() const { return m_serviceWorkerPageIdentifier; }

    CrossOriginEmbedderPolicyValue crossOriginEmbedderPolicyValue() const { return m_crossOriginEmbedderPolicyValue; }
    void setCrossOriginEmbedderPolicyValue(CrossOriginEmbedderPolicyValue value) { m_crossOriginEmbedderPolicyValue = value; }

    virtual void connectionIsNoLongerNeeded() = 0;
    virtual void terminateDueToUnresponsiveness() = 0;

    virtual void setInspectable(ServiceWorkerIsInspectable) = 0;

    virtual bool isWebSWServerToContextConnection() const { return false; }

#if ENABLE(CONTENT_EXTENSIONS)
    virtual void reportNetworkUsageToWorkerClient(const WebCore::ScriptExecutionContextIdentifier, uint64_t bytesTransferredOverNetworkDelta) = 0;
#endif

protected:
    template<typename Server = SWServer>
    SWServerToContextConnection(Server& server, Site&& site, std::optional<ScriptExecutionContextIdentifier> serviceWorkerPageIdentifier)
        : m_server(server)
        , m_site(WTF::move(site))
        , m_serviceWorkerPageIdentifier(serviceWorkerPageIdentifier)
    {
    }

private:
    WeakPtr<WebCore::SWServer> m_server;
    Site m_site;
    std::optional<ScriptExecutionContextIdentifier> m_serviceWorkerPageIdentifier;
    bool m_shouldTerminateWhenPossible { false };
    CrossOriginEmbedderPolicyValue m_crossOriginEmbedderPolicyValue { CrossOriginEmbedderPolicyValue::UnsafeNone };
};

} // namespace WebCore
