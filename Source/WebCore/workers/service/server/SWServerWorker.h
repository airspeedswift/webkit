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

#include <WebCore/ClientOrigin.h>
#include <WebCore/ContentSecurityPolicyResponseHeaders.h>
#include <WebCore/CrossOriginEmbedderPolicy.h>
#include <WebCore/ExceptionData.h>
#include <WebCore/SWServerToContextConnection.h>
#include <WebCore/ScriptExecutionContextIdentifier.h>
#include <WebCore/ServiceWorkerClientData.h>
#include <WebCore/ServiceWorkerContextData.h>
#include <WebCore/ServiceWorkerData.h>
#include <WebCore/ServiceWorkerIdentifier.h>
#include <WebCore/ServiceWorkerJobDataIdentifier.h>
#include <WebCore/ServiceWorkerRegistrationKey.h>
#include <WebCore/ServiceWorkerRoute.h>
#include <WebCore/ServiceWorkerTypes.h>
#include <WebCore/Site.h>
#include <wtf/ApproximateTime.h>
#include <wtf/CompletionHandler.h>
#include <wtf/ObjectIdentifier.h>
#include <wtf/RefCountedAndCanMakeWeakPtr.h>
#include <wtf/RobinHoodHashMap.h>
#include <wtf/URLHash.h>
#include <wtf/WeakPtr.h>

namespace WebCore {

class SWServer;
class SWServerRegistration;
class SWServerToContextConnection;
class SWServerWorker;
struct ServiceWorkerClientQueryOptions;
struct ServiceWorkerContextData;
struct ServiceWorkerRoute;
enum class WorkerThreadMode : bool;
enum class WorkerType : bool;

// Swift names a std::optional specialization only through a type alias.
using OptionalRouterSource = std::optional<RouterSource>;
using OptionalScriptExecutionContextIdentifier = std::optional<ScriptExecutionContextIdentifier>;
using OptionalServiceWorkerJobDataIdentifier = std::optional<ServiceWorkerJobDataIdentifier>;
using WeakPtrSWServerWorker = WeakPtr<SWServerWorker>;
using WeakPtrSWServerToContextConnection = WeakPtr<SWServerToContextConnection>;
using MatchAllCallbackArgument = MoveOnlyArgument<ServiceWorkerClientsMatchAllCallback>;
using ImportedScriptPairVector = Vector<std::pair<URL, ScriptBuffer>>;

class SWIFT_PRIVATE_FILEID("WebCore/SWServerWorker.swift") SWServerWorker : public RefCountedAndCanMakeWeakPtr<SWServerWorker> {
public:
    template<typename Server = SWServer, typename Registration = SWServerRegistration>
    static Ref<SWServerWorker> createFromContextData(Server& server, Registration& registration, const ServiceWorkerRegistrationKey& key, ServiceWorkerRegistrationIdentifier registrationID, const ServiceWorkerContextData& data, LastNavigationWasAppInitiated lastNavigationWasAppInitiated)
    {
        return adoptRef(*new SWServerWorker(server, registration, key, registrationID, data, lastNavigationWasAppInitiated));
    }

    SWServerWorker(const SWServerWorker&) = delete;
    ~SWServerWorker() { swiftDestroy(); }

    WEBCORE_EXPORT void terminate();
    WEBCORE_EXPORT void terminate(VoidCompletionHandlerArgument);
    WEBCORE_EXPORT void whenTerminated(VoidCompletionHandlerArgument);
    WEBCORE_EXPORT void whenActivated(BoolCompletionHandlerArgument);

    enum class State {
        Running,
        Terminating,
        NotRunning,
    };
    bool isRunning() const { return m_state == State::Running; }
    bool isTerminating() const { return m_state == State::Terminating; }
    bool isNotRunning() const { return m_state == State::NotRunning; }
    void setState(State);

    SWServer* server() const { return m_server.get(); }
    const ServiceWorkerRegistrationKey& registrationKey() const LIFETIME_BOUND { return m_registrationKey; }
    RegistrableDomain firstPartyForCookies() const { return m_registrationKey.firstPartyForCookies(); }
    const URL& scriptURL() const LIFETIME_BOUND { return m_data.scriptURL; }
    URL scriptURLCopy() const { return m_data.scriptURL; }
    const ScriptBuffer& script() const LIFETIME_BOUND { ASSERT(!m_needsScriptLoading); return m_script; }
    bool matchesScript(const ScriptBuffer& other) const { return script() == other; }
    const CertificateInfo& certificateInfo() const LIFETIME_BOUND { return m_certificateInfo; }
    CertificateInfo certificateInfoCopy() const { return m_certificateInfo; }
    WorkerType type() const { return m_data.type; }

    ServiceWorkerIdentifier identifier() const { return m_data.identifier; }

    ServiceWorkerState state() const { return m_data.state; }
    bool isActive() const { return m_data.state == ServiceWorkerState::Activated || m_data.state == ServiceWorkerState::Activating; }

    void setState(ServiceWorkerState);

    bool hasPendingEvents() const { return m_hasPendingEvents; }
    void setHasPendingEvents(bool);

    void scriptContextFailedToStart(std::optional<ServiceWorkerJobDataIdentifier>, String message);
    void scriptContextStarted(std::optional<ServiceWorkerJobDataIdentifier>, bool doesHandleFetch);
    void didFinishInstall(std::optional<ServiceWorkerJobDataIdentifier>, bool wasSuccessful);
    void didFinishActivation();
    void contextTerminated();
    WEBCORE_EXPORT std::optional<ServiceWorkerClientData> findClientByIdentifier(ScriptExecutionContextIdentifier) const;
    WEBCORE_EXPORT void findClientByVisibleIdentifier(String, FindClientCallbackArgument);
    WEBCORE_EXPORT void matchAll(ServiceWorkerClientQueryOptions, MatchAllCallbackArgument);
    void setScriptResource(URL&& url, ServiceWorkerContextData::ImportedScript&& script) { m_scriptResourceMap.set(WTF::move(url), WTF::move(script)); }
    void didSaveScriptsToDisk(ScriptBuffer&& mainScript, MemoryCompactRobinHoodHashMap<URL, ScriptBuffer>&& importedScripts)
    {
        ASSERT(mainScript == m_script);
        m_script = WTF::move(mainScript);
        for (auto& pair : importedScripts) {
            auto it = m_scriptResourceMap.find(pair.key);
            ASSERT(it != m_scriptResourceMap.end());
            if (it == m_scriptResourceMap.end())
                continue;
            ASSERT(it->value.script == pair.value);
            it->value.script = WTF::move(pair.value);
        }
    }
    void setWorkerScripts(ScriptBuffer&& mainScript, MemoryCompactRobinHoodHashMap<URL, ScriptBuffer>&& importedScripts)
    {
        ASSERT(m_needsScriptLoading);
        m_script = WTF::move(mainScript);
        for (auto& [url, script] : importedScripts) {
            if (auto it = m_scriptResourceMap.find(url); it != m_scriptResourceMap.end())
                it->value.script = WTF::move(script);
        }
        m_needsScriptLoading = false;
    }

    bool needsScriptLoading() const { return m_needsScriptLoading; }
    void setNeedsScriptLoading() { m_needsScriptLoading = true; }
    void didFailToLoadWorkerScripts() { m_needsScriptLoading = false; }

    WEBCORE_EXPORT void skipWaiting();
    bool isSkipWaitingFlagSet() const { return m_isSkipWaitingFlagSet; }

    NODELETE WEBCORE_EXPORT static WeakPtrSWServerWorker existingWorkerWeakForIdentifier(ServiceWorkerIdentifier);

    const ServiceWorkerData& data() const LIFETIME_BOUND { return m_data; }
    ServiceWorkerContextData makeContextData(ServiceWorkerRegistrationData&& registrationData, std::optional<ScriptExecutionContextIdentifier> serviceWorkerPageIdentifier, NavigationPreloadState&& preloadState) const
    {
        return {
            std::nullopt, WTF::move(registrationData), m_data.identifier, script(), m_certificateInfo, m_contentSecurityPolicy, m_crossOriginEmbedderPolicy, m_referrerPolicy, m_data.scriptURL, m_data.type, false, m_lastNavigationWasAppInitiated, m_scriptResourceMap, serviceWorkerPageIdentifier, WTF::move(preloadState),
            WTF::map(m_routes, [](auto& route) { return route.copy(); }),
            std::nullopt
        };
    }
    ServiceWorkerContextData contextData() const;

    const ClientOrigin& origin() const
    {
        if (!m_origin)
            m_origin = ClientOrigin { m_registrationKey.topOrigin(), SecurityOriginData::fromURLWithoutStrictOpaqueness(m_data.scriptURL) };
        return *m_origin;
    }
    const CrossOriginEmbedderPolicy& crossOriginEmbedderPolicy() const { return m_crossOriginEmbedderPolicy; }
    CrossOriginEmbedderPolicyValue crossOriginEmbedderPolicyValue() const { return m_crossOriginEmbedderPolicy.value; }
    const RegistrableDomain& topRegistrableDomain() const LIFETIME_BOUND { return m_topSite.domain(); }
    RegistrableDomain topRegistrableDomainCopy() const { return m_topSite.domain(); }
    const Site& topSite() const LIFETIME_BOUND { return m_topSite; }
    Site topSiteCopy() const { return m_topSite; }
    NODELETE WEBCORE_EXPORT std::optional<ScriptExecutionContextIdentifier> serviceWorkerPageIdentifier() const;

    NODELETE bool shouldPersistToDisk() const;

    SWServerToContextConnection* contextConnection() { return contextConnectionWeak().get(); }
    WEBCORE_EXPORT WeakPtrSWServerToContextConnection contextConnectionWeak();
    String userAgent() const;

    bool hasRouterRules() const { return !m_routes.isEmpty(); }
    WEBCORE_EXPORT std::optional<RouterSource> getRouterSource(FetchOptionsMode, FetchOptionsDestination, URL, String httpMethod) const;
    NODELETE WEBCORE_EXPORT RouterSource defaultRouterSource() const;

    NODELETE WEBCORE_EXPORT bool hasRegistration() const;

    void setHasTimedOutAnyFetchTasks() { m_hasTimedOutAnyFetchTasks = true; }
    bool hasTimedOutAnyFetchTasks() const { return m_hasTimedOutAnyFetchTasks; }
    void didFailHeartBeatCheck();
    void updateAppInitiatedValue(LastNavigationWasAppInitiated);

    NODELETE WorkerThreadMode workerThreadMode() const;

    void incrementFunctionalEventCounter() { ++m_functionalEventCounter; }
    void decrementFunctionalEventCounter();
    void setAsInspected(bool);

    bool shouldContinue() const { return !!m_functionalEventCounter || m_isInspected; }

    NODELETE WEBCORE_EXPORT bool isClientActiveServiceWorker(ScriptExecutionContextIdentifier) const;

    Vector<URL> importedScriptURLs() const { return copyToVector(m_scriptResourceMap.keys()); }
    const MemoryCompactRobinHoodHashMap<URL, ServiceWorkerContextData::ImportedScript>& scriptResourceMap() const LIFETIME_BOUND { return m_scriptResourceMap; }
    bool matchingImportedScripts(const ImportedScriptPairVector& scripts) const
    {
        for (auto& script : scripts) {
            auto iterator = m_scriptResourceMap.find(script.first);
            if (iterator == m_scriptResourceMap.end() || iterator->value.script != script.second)
                return false;
        }
        return true;
    }

    void markActivateEventAsFired() { m_isActivateEventFired = true; }

    void needsRunning() { m_lastNeedRunningTime = ApproximateTime::now(); }
    bool isIdle(Seconds) const;

    void registerServiceWorkerConnection(SWServerConnectionIdentifier);
    void unregisterServiceWorkerConnection(SWServerConnectionIdentifier);

    using ServiceWorkerRouteVectorArgument = MoveOnlyArgument<Vector<ServiceWorkerRoute>>;
    std::optional<ExceptionData> addRoutes(ServiceWorkerRouteVectorArgument);
    WeakPtrSWServerWorker weakSelf() const { return WeakPtr { *this }; }

private:
    template<typename Server, typename Registration>
    SWServerWorker(Server& server, Registration& registration, const ServiceWorkerRegistrationKey& key, ServiceWorkerRegistrationIdentifier registrationID, const ServiceWorkerContextData& data, LastNavigationWasAppInitiated lastNavigationWasAppInitiated)
        : m_server(server)
        , m_registrationKey(key)
        , m_registration(registration)
        , m_data { data.serviceWorkerIdentifier, registrationID, data.scriptURL, ServiceWorkerState::Parsed, data.workerType }
        , m_script(data.script)
        , m_certificateInfo(data.certificateInfo)
        , m_contentSecurityPolicy(data.contentSecurityPolicy)
        , m_crossOriginEmbedderPolicy(data.crossOriginEmbedderPolicy)
        , m_referrerPolicy(data.referrerPolicy)
        , m_topSite(m_registrationKey.topOrigin())
        , m_scriptResourceMap(data.scriptResourceMap)
        , m_lastNavigationWasAppInitiated(lastNavigationWasAppInitiated)
        , m_routes(WTF::map(data.routes, [](auto& route) { return route.copy(); }))
    { // NOLINT
        m_data.scriptURL.removeFragmentIdentifier();
        swiftInit();
    }

    WEBCORE_EXPORT void swiftInit();
    WEBCORE_EXPORT void swiftDestroy();

    void callWhenActivatedHandler(bool success);
    void terminationCompleted();
    void terminateIfPossible();
    bool shouldBeTerminated() const;

    void appendRoutes(Vector<ServiceWorkerRoute>&& routes) { m_routes.appendVector(WTF::move(routes)); }

    WeakPtr<SWServer> m_server;
    ServiceWorkerRegistrationKey m_registrationKey;
    WeakPtr<SWServerRegistration> m_registration;
    ServiceWorkerData m_data;
    ScriptBuffer m_script;
    CertificateInfo m_certificateInfo;
    ContentSecurityPolicyResponseHeaders m_contentSecurityPolicy;
    CrossOriginEmbedderPolicy m_crossOriginEmbedderPolicy;
    String m_referrerPolicy;
    bool m_hasPendingEvents { false };
    State m_state { State::NotRunning };
    mutable std::optional<ClientOrigin> m_origin;
    Site m_topSite;
    bool m_isSkipWaitingFlagSet { false };
    MemoryCompactRobinHoodHashMap<URL, ServiceWorkerContextData::ImportedScript> m_scriptResourceMap;
    bool m_shouldSkipHandleFetch { false };
    bool m_hasTimedOutAnyFetchTasks { false };
    LastNavigationWasAppInitiated m_lastNavigationWasAppInitiated;
    int m_functionalEventCounter { 0 };
    bool m_isInspected { false };
    bool m_isActivateEventFired { false };
    ApproximateTime m_lastNeedRunningTime;
    Vector<ServiceWorkerRoute> m_routes;
    bool m_needsScriptLoading { false };
    const AtomicObjectIdentifier<SWServerWorker> m_swiftKey { AtomicObjectIdentifier<SWServerWorker>::generate() };
};

} // namespace WebCore
