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

#include <WebCore/CookieChangeSubscription.h>
#include <WebCore/NavigationPreloadState.h>
#include <WebCore/SWServer.h>
#include <WebCore/SWServerWorker.h>
#include <WebCore/ScriptExecutionContextIdentifier.h>
#include <WebCore/ServiceWorkerRegistrationData.h>
#include <WebCore/ServiceWorkerTypes.h>
#include <wtf/Forward.h>
#include <wtf/HashSet.h>
#include <wtf/Identified.h>
#include <wtf/MonotonicTime.h>
#include <wtf/ObjectIdentifier.h>
#include <wtf/RefCountedAndCanMakeWeakPtr.h>
#include <wtf/TZoneMallocInlines.h> // NOLINT
#include <wtf/WallTime.h>
#include <wtf/WeakPtr.h>

namespace WebCore {

class SWServer;
class SWServerWorker;
enum class ServiceWorkerRegistrationState : uint8_t;
enum class ServiceWorkerState : uint8_t;
struct ExceptionData;
struct ServiceWorkerContextData;

enum class IsAppInitiated : bool { No, Yes };

// Swift names a template specialization only through a type alias.
using RefPtrSWServerWorker = RefPtr<SWServerWorker>;
using CookieChangeSubscriptionVector = Vector<CookieChangeSubscription>;

class SWIFT_PRIVATE_FILEID("WebCore/SWServerRegistration.swift") SWServerRegistration : public RefCountedAndCanMakeWeakPtr<SWServerRegistration>, public Identified<ServiceWorkerRegistrationIdentifier> {
    WTF_MAKE_TZONE_ALLOCATED_INLINE(SWServerRegistration);
public:
    static Ref<SWServerRegistration> create(SWServer& server, const ServiceWorkerRegistrationKey& key, ServiceWorkerUpdateViaCache updateViaCache, const URL& scopeURL, const URL& scriptURL, std::optional<ScriptExecutionContextIdentifier> serviceWorkerPageIdentifier, NavigationPreloadState&& navigationPreloadState)
    {
        return adoptRef(*new SWServerRegistration(server, key, updateViaCache, scopeURL, scriptURL, serviceWorkerPageIdentifier, WTF::move(navigationPreloadState)));
    }
    ~SWServerRegistration() { swiftDestroy(); }

    const ServiceWorkerRegistrationKey& key() const LIFETIME_BOUND { return m_registrationKey; }
    ServiceWorkerRegistrationKey keyValue() const { return m_registrationKey; }
    ServiceWorkerRegistrationIdentifier identifierValue() const { return identifier(); }

    WEBCORE_EXPORT RefPtrSWServerWorker getNewestWorker();
    WEBCORE_EXPORT ServiceWorkerRegistrationData data() const;

    void setLastUpdateTime(WallTime);
    WEBCORE_EXPORT WallTime lastUpdateTime() const;
    WEBCORE_EXPORT bool isStale() const;

    void setUpdateViaCache(ServiceWorkerUpdateViaCache);
    WEBCORE_EXPORT ServiceWorkerUpdateViaCache updateViaCache() const;

    void updateRegistrationState(ServiceWorkerRegistrationState, SWServerWorker*);
    void updateWorkerState(SWServerWorker&, ServiceWorkerState);
    void fireUpdateFoundEvent();

    void addClientServiceWorkerRegistration(SWServerConnectionIdentifier);
    void removeClientServiceWorkerRegistration(SWServerConnectionIdentifier);

    void setPreInstallationWorker(SWServerWorker*);
    SWServerWorker* preInstallationWorker() const { return preInstallationWorkerWeak().get(); }
    SWServerWorker* installingWorker() const { return installingWorkerWeak().get(); }
    SWServerWorker* waitingWorker() const { return waitingWorkerWeak().get(); }
    SWServerWorker* activeWorker() const { return activeWorkerWeak().get(); }
    WEBCORE_EXPORT WeakPtrSWServerWorker preInstallationWorkerWeak() const;
    WEBCORE_EXPORT WeakPtrSWServerWorker installingWorkerWeak() const;
    WEBCORE_EXPORT WeakPtrSWServerWorker waitingWorkerWeak() const;
    WEBCORE_EXPORT WeakPtrSWServerWorker activeWorkerWeak() const;

    WEBCORE_EXPORT MonotonicTime creationTime() const;

    WEBCORE_EXPORT bool hasClientsUsingRegistration() const;
    void addClientUsingRegistration(ScriptExecutionContextIdentifier);
    void removeClientUsingRegistration(ScriptExecutionContextIdentifier);
    void unregisterServerConnection(SWServerConnectionIdentifier);

    void notifyClientsOfControllerChange();
    void controlClient(ScriptExecutionContextIdentifier);

    void clear();
    void terminateWorkersForServiceWorkerPageDisconnect();
    bool tryClear();
    void tryActivate();
    void didFinishActivation(ServiceWorkerIdentifier);

    bool isUnregistered() const;
    WEBCORE_EXPORT Vector<Ref<SWServer::Connection>> activeConnections() const;

    WEBCORE_EXPORT bool shouldSoftUpdate(FetchOptions) const;
    WEBCORE_EXPORT void scheduleSoftUpdate(IsAppInitiated);
    static constexpr Seconds softUpdateDelay { 1_s };

    WEBCORE_EXPORT URL scopeURLWithoutFragment() const;
    WEBCORE_EXPORT URL scriptURL() const;

    WEBCORE_EXPORT bool isAppInitiated() const;
    WEBCORE_EXPORT std::optional<ScriptExecutionContextIdentifier> serviceWorkerPageIdentifier() const;
    void setServiceWorkerPageIdentifier(std::optional<ScriptExecutionContextIdentifier>);

    WEBCORE_EXPORT std::optional<ExceptionData> enableNavigationPreload();
    WEBCORE_EXPORT std::optional<ExceptionData> disableNavigationPreload();
    WEBCORE_EXPORT OptionalExceptionData setNavigationPreloadHeaderValue(String);
    const NavigationPreloadState& navigationPreloadState() const LIFETIME_BOUND { return m_preloadState; }
    NavigationPreloadState navigationPreloadStateCopy() const { return m_preloadState; }

    WEBCORE_EXPORT void addCookieChangeSubscriptions(CookieChangeSubscriptionVector);
    WEBCORE_EXPORT void removeCookieChangeSubscriptions(CookieChangeSubscriptionVector);
    WEBCORE_EXPORT Vector<CookieChangeSubscription> cookieChangeSubscriptions() const;

    WeakPtrSWServerRegistration weakSelf() const { return WeakPtr { *this }; }
    Ref<SWServerWorker> createWorkerFromContextData(SWServer& server, const ServiceWorkerRegistrationKey& key, ServiceWorkerRegistrationIdentifier registrationID, const ServiceWorkerContextData& data, LastNavigationWasAppInitiated lastNavigationWasAppInitiated) { return SWServerWorker::createFromContextData(server, *this, key, registrationID, data, lastNavigationWasAppInitiated); }

private:
    SWServerRegistration(SWServer& server, const ServiceWorkerRegistrationKey& key, ServiceWorkerUpdateViaCache updateViaCache, const URL& scopeURL, const URL& scriptURL, std::optional<ScriptExecutionContextIdentifier> serviceWorkerPageIdentifier, NavigationPreloadState&& navigationPreloadState)
        : m_registrationKey(key)
        , m_server(server)
        , m_preloadState(WTF::move(navigationPreloadState))
    {
        swiftInit(updateViaCache, scopeURL, scriptURL, serviceWorkerPageIdentifier);
    }

    WEBCORE_EXPORT void swiftInit(ServiceWorkerUpdateViaCache, URL scopeURL, URL scriptURL, std::optional<ScriptExecutionContextIdentifier>);
    WEBCORE_EXPORT void swiftDestroy();

    void activate();
    void handleClientUnload();
    void softUpdate();

    ServiceWorkerRegistrationKey m_registrationKey;
    WeakPtr<SWServer> m_server;
    NavigationPreloadState m_preloadState;
    const AtomicObjectIdentifier<SWServerRegistration> m_swiftKey { AtomicObjectIdentifier<SWServerRegistration>::generate() };
};

inline SWServerRegistration* SWServer::getRegistration(ServiceWorkerRegistrationIdentifier identifier)
{
    return getRegistrationWeak(identifier).get();
}

inline SWServerRegistration* SWServer::getRegistration(ServiceWorkerRegistrationKey key)
{
    return getRegistrationWeak(WTF::move(key)).get();
}

} // namespace WebCore
