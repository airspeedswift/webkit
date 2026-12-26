/*
 * Copyright (C) 2012-2025 Apple Inc. All rights reserved.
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

#include "WebPageProxyIdentifier.h"
#include <WebCore/CookieChangeObserver.h>
#include <WebCore/CookieStorageSession.h>
#include <WebCore/FrameIdentifier.h>
#include <WebCore/RegistrableDomain.h>
#include <WebCore/ShouldRelaxThirdPartyCookieBlocking.h>
#include <WebCore/ThirdPartyCookieBlockingMode.h>
#include <WebCore/TrackingPreventionTypes.h>
#include <optional>
#include <pal/SessionID.h>
#include <span>
#include <wtf/CheckedPtr.h>
#include <wtf/CompletionHandler.h>
#include <wtf/Deque.h>
#include <wtf/Function.h>
#include <wtf/HashMap.h>
#include <wtf/Platform.h>
#include <wtf/RefCountable.h>
#include <wtf/RobinHoodHashMap.h>
#include <wtf/TZoneMalloc.h>
#include <wtf/Vector.h>
#include <wtf/WallTime.h>
#include <wtf/WeakHashSet.h>
#include <wtf/WeakPtr.h>
#include <wtf/text/WTFString.h>

#if PLATFORM(COCOA)
#include <pal/spi/cf/CFNetworkSPI.h>
#include <wtf/RetainPtr.h>
#endif

#if USE(SOUP)
#include <wtf/glib/GRefPtr.h>
typedef struct _SoupCookieJar SoupCookieJar;
typedef struct _SoupCookie SoupCookie;
#endif

#if USE(CURL)
#include <WebCore/CookieJarDB.h>
#include <wtf/UniqueRef.h>
#endif

#ifdef __OBJC__
#include <objc/objc.h>
#endif

#if PLATFORM(COCOA)
#include "CookieStorageObserver.h"
OBJC_CLASS NSArray;
OBJC_CLASS NSHTTPCookie;
OBJC_CLASS NSHTTPCookieStorage;
OBJC_CLASS NSMutableSet;
#endif

namespace WebCore {

class CurlProxySettings;
class ResourceRequest;

struct ClientOrigin;
struct Cookie;
struct CookieStoreGetOptions;
struct SameSiteInfo;

enum class HTTPCookieAcceptPolicy : uint8_t;
enum class IncludeSecureCookies : bool;
enum class IncludeHttpOnlyCookies : bool;
enum class RestoredFromBackForwardCache : bool;
enum class ShouldPartitionCookie : bool;

}

namespace WebKit {

enum class ExemptAllowlistedCookies : bool { No, Yes };

class SWIFT_PRIVATE_FILEID("WebKit/NetworkStorageSession+Cocoa.swift") SWIFT_NONSENDABLE NetworkStorageSession
    : public WebCore::CookieStorageSession
    , public CanMakeWeakPtr<NetworkStorageSession> {
    WTF_MAKE_TZONE_ALLOCATED(NetworkStorageSession);
    WTF_MAKE_NONCOPYABLE(NetworkStorageSession);
    WTF_OVERRIDE_DELETE_FOR_CHECKED_PTR(NetworkStorageSession);
public:
    using TopFrameDomain = WebCore::RegistrableDomain;
    using SubResourceDomain = WebCore::RegistrableDomain;

    using WebCore::CookieStorageSession::cookiePartitionIdentifier;

#if PLATFORM(COCOA)
    NetworkStorageSession(PAL::SessionID sessionID, RetainPtr<CFURLStorageSessionRef>&& platformSession, RetainPtr<CFHTTPCookieStorageRef>&& platformCookieStorage, IsInMemoryCookieStore isInMemoryCookieStore = IsInMemoryCookieStore::No)
        : WebCore::CookieStorageSession(sessionID, WTF::move(platformSession), WTF::move(platformCookieStorage), isInMemoryCookieStore) { }
    explicit NetworkStorageSession(PAL::SessionID sessionID)
        : WebCore::CookieStorageSession(sessionID) { }
    ~NetworkStorageSession();

    CookieStorageObserver& cookieStorageObserver() const LIFETIME_BOUND;
#elif USE(SOUP)
    explicit NetworkStorageSession(PAL::SessionID, IsInMemoryCookieStore = IsInMemoryCookieStore::No);
    ~NetworkStorageSession();

    SoupCookieJar* cookieStorage() const { return m_cookieStorage.get(); }
    void setCookieStorage(GRefPtr<SoupCookieJar>&&);
    void setCookieAcceptPolicy(WebCore::HTTPCookieAcceptPolicy);
    void setCookieObserverHandler(Function<void ()>&&);
    void getCredentialFromPersistentStorage(const WebCore::ProtectionSpace&, GCancellable*, Function<void (WebCore::Credential&&)>&& completionHandler);
    void saveCredentialToPersistentStorage(const WebCore::ProtectionSpace&, const WebCore::Credential&);
    void replaceCookies(const Vector<WebCore::Cookie>&);
#elif USE(CURL)
    NetworkStorageSession(PAL::SessionID, const String& alternativeServicesDirectory = nullString());
    ~NetworkStorageSession();

    WebCore::CookieJarDB& cookieDatabase() const;
    void setCookieDatabase(UniqueRef<WebCore::CookieJarDB>&&);
    void setCookiesFromHTTPResponse(const URL& firstParty, const URL&, const String&) const;
    void setCookieAcceptPolicy(WebCore::CookieAcceptPolicy) const;
    void setProxySettings(const WebCore::CurlProxySettings&);

    void clearAlternativeServices();
#endif

    WebCore::HTTPCookieAcceptPolicy cookieAcceptPolicy() const;
#if PLATFORM(COCOA)
    using WebCore::CookieStorageSession::setCookie;
#else
    void setCookie(const WebCore::Cookie&);
#endif
#if ENABLE(OPT_IN_PARTITIONED_COOKIES)
    void setCookie(URL firstParty, WebCore::Cookie, WebCore::ShouldPartitionCookie);
#endif
    void setCookie(WebCore::Cookie, URL, URL mainDocumentURL);
    void setCookies(Vector<WebCore::Cookie>, URL, URL mainDocumentURL);
    void setCookiesFromDOM(URL firstParty, WebCore::SameSiteInfo, URL, std::optional<WebCore::FrameIdentifier>, std::optional<WebPageProxyIdentifier>, WebCore::ApplyTrackingPrevention, WebCore::RequiresScriptTrackingPrivacy, String cookieString, WebCore::ShouldRelaxThirdPartyCookieBlocking, WebCore::IsKnownCrossSiteTracker) const;
    bool setCookieFromDOM(URL firstParty, WebCore::SameSiteInfo, URL, std::optional<WebCore::FrameIdentifier>, std::optional<WebPageProxyIdentifier>, WebCore::ApplyTrackingPrevention, WebCore::RequiresScriptTrackingPrivacy, WebCore::Cookie, WebCore::ShouldRelaxThirdPartyCookieBlocking, WebCore::IsKnownCrossSiteTracker) const;
    void deleteCookie(WebCore::Cookie, CompletionHandler<void()>&&);
    void deleteCookie(URL firstParty, URL, String, CompletionHandler<void()>&&) const;
#if !PLATFORM(COCOA)
    void deleteAllCookies(CompletionHandler<void()>&&);
#endif
    void deleteAllCookiesModifiedSince(WallTime, CompletionHandler<void()>&&);
    void deleteCookies(const WebCore::ClientOrigin&, CompletionHandler<void()>&&);
    void deleteCookiesForHostnames(std::span<const String> cookieHostNames, CompletionHandler<void()>&&);
    void deleteCookiesForHostnames(std::span<const String> cookieHostNames, WebCore::IncludeHttpOnlyCookies, WebCore::ScriptWrittenCookiesOnly, ExemptAllowlistedCookies, CompletionHandler<void()>&&);
    Vector<WebCore::Cookie> getAllCookies();
    Vector<WebCore::Cookie> getCookies(URL);
    void hasCookies(WebCore::RegistrableDomain, CompletionHandler<void(bool)>&&) const;
    bool getRawCookies(const URL& firstParty, const WebCore::SameSiteInfo&, const URL&, std::optional<WebCore::FrameIdentifier>, std::optional<WebPageProxyIdentifier>, WebCore::ApplyTrackingPrevention, WebCore::ShouldRelaxThirdPartyCookieBlocking, Vector<WebCore::Cookie>&) const;
    void getHostnamesWithCookies(HashSet<String>& hostnames);
    std::pair<String, bool> cookiesForDOM(URL firstParty, WebCore::SameSiteInfo, URL, std::optional<WebCore::FrameIdentifier>, std::optional<WebPageProxyIdentifier>, WebCore::IncludeSecureCookies, WebCore::ApplyTrackingPrevention, WebCore::ShouldRelaxThirdPartyCookieBlocking, WebCore::IsKnownCrossSiteTracker) const;
    std::optional<Vector<WebCore::Cookie>> cookiesForDOMAsVector(URL firstParty, WebCore::SameSiteInfo, URL, std::optional<WebCore::FrameIdentifier>, std::optional<WebPageProxyIdentifier>, WebCore::IncludeSecureCookies, WebCore::ApplyTrackingPrevention, WebCore::ShouldRelaxThirdPartyCookieBlocking, WebCore::IsKnownCrossSiteTracker, WebCore::CookieStoreGetOptions&&) const;
    std::pair<String, bool> cookieRequestHeaderFieldValue(URL firstParty, WebCore::SameSiteInfo, URL, std::optional<WebCore::FrameIdentifier>, std::optional<WebPageProxyIdentifier>, WebCore::IncludeSecureCookies, WebCore::ApplyTrackingPrevention, WebCore::ShouldRelaxThirdPartyCookieBlocking, WebCore::IsKnownCrossSiteTracker) const;
    bool cookiesEnabled(URL firstParty, URL, std::optional<WebCore::FrameIdentifier>, std::optional<WebPageProxyIdentifier>, WebCore::ShouldRelaxThirdPartyCookieBlocking, WebCore::IsKnownCrossSiteTracker) const;

    Vector<WebCore::Cookie> domCookiesForHost(URL);

#if HAVE(COOKIE_CHANGE_LISTENER_API)
    bool startListeningForCookieChangeNotifications(WebCore::CookieChangeObserver&, const URL&, const URL& firstParty, WebCore::FrameIdentifier, WebPageProxyIdentifier, WebCore::ShouldRelaxThirdPartyCookieBlocking, WebCore::IsKnownCrossSiteTracker);
    void stopListeningForCookieChangeNotifications(WebCore::CookieChangeObserver&, const HashSet<String>& hosts);
#endif
    void addCookiesEnabledStateObserver(WebCore::CookiesEnabledStateObserver&);
    void removeCookiesEnabledStateObserver(WebCore::CookiesEnabledStateObserver&);
    void cookieEnabledStateMayHaveChanged();

    NODELETE void setTrackingPreventionEnabled(bool);
    NODELETE bool trackingPreventionEnabled() const;
    NODELETE void setTrackingPreventionDebugLoggingEnabled(bool);
    bool trackingPreventionDebugLoggingEnabled() const { return m_isTrackingPreventionDebugLoggingEnabled; }
    WebCore::ThirdPartyCookieBlockingDecision thirdPartyCookieBlockingDecisionForRequest(const WebCore::ResourceRequest&, std::optional<WebCore::FrameIdentifier>, std::optional<WebPageProxyIdentifier>, WebCore::ShouldRelaxThirdPartyCookieBlocking, WebCore::IsKnownCrossSiteTracker, bool isInitiatedByWorker = false, bool navigationLosesFrameSpecificStorageAccess = false) const;
    WebCore::ThirdPartyCookieBlockingDecision thirdPartyCookieBlockingDecisionForRequest(URL firstPartyForCookies, URL resource, std::optional<WebCore::FrameIdentifier>, std::optional<WebPageProxyIdentifier>, WebCore::ShouldRelaxThirdPartyCookieBlocking, WebCore::IsKnownCrossSiteTracker, bool isInitiatedByWorker = false, bool navigationLosesFrameSpecificStorageAccess = false) const;
    bool shouldBlockCookies(const WebCore::ResourceRequest&, std::optional<WebCore::FrameIdentifier>, std::optional<WebPageProxyIdentifier>, WebCore::ShouldRelaxThirdPartyCookieBlocking, WebCore::IsKnownCrossSiteTracker) const;
    bool shouldBlockCookies(URL firstPartyForCookies, URL resource, std::optional<WebCore::FrameIdentifier>, std::optional<WebPageProxyIdentifier>, WebCore::ShouldRelaxThirdPartyCookieBlocking, WebCore::IsKnownCrossSiteTracker) const;
    bool shouldBlockThirdPartyCookies(WebCore::RegistrableDomain) const;
    bool shouldBlockThirdPartyCookiesButKeepFirstPartyCookiesFor(WebCore::RegistrableDomain) const;
    NODELETE static bool shouldBlockCookies(WebCore::ThirdPartyCookieBlockingDecision);
    void setAllCookiesToSameSiteStrict(WebCore::RegistrableDomain, CompletionHandler<void()>&&);
    static String cookiePartitionIdentifier(const WebCore::ResourceRequest&);
    bool hasHadUserInteractionAsFirstParty(WebCore::RegistrableDomain) const;
    void setPrevalentDomainsToBlockAndDeleteCookiesFor(Vector<WebCore::RegistrableDomain>);
    void setPrevalentDomainsToBlockButKeepCookiesFor(Vector<WebCore::RegistrableDomain>);
    void setDomainsWithUserInteractionAsFirstParty(Vector<WebCore::RegistrableDomain>);
    void setDomainsWithCrossPageStorageAccess(const HashMap<TopFrameDomain, Vector<SubResourceDomain>>&);
    void grantCrossPageStorageAccess(TopFrameDomain, SubResourceDomain);
    NODELETE void setAgeCapForClientSideCookies(std::optional<Seconds>);
    void setExemptAllowlistedCookiesFromITP(bool exempt) { m_exemptAllowlistedCookiesFromITP = exempt; }
    bool exemptAllowlistedCookiesFromITP() const { return m_exemptAllowlistedCookiesFromITP; }
    bool hasStorageAccess(WebCore::RegistrableDomain resourceDomain, WebCore::RegistrableDomain firstPartyDomain, std::optional<WebCore::FrameIdentifier>, std::optional<WebPageProxyIdentifier>) const;
    Vector<String> getAllStorageAccessEntries() const;
    void grantStorageAccess(WebCore::RegistrableDomain resourceDomain, WebCore::RegistrableDomain firstPartyDomain, std::optional<WebCore::FrameIdentifier>, WebPageProxyIdentifier);
    void removeStorageAccessForFrame(WebCore::FrameIdentifier, WebPageProxyIdentifier);
    void didCommitMainFrameNavigation(WebPageProxyIdentifier, WebCore::RegistrableDomain committedDomain, WebCore::RegistrableDomain previouslyCommittedDomain, WebCore::RestoredFromBackForwardCache);
    void clearPageSpecificDataForResourceLoadStatistics(WebPageProxyIdentifier);
    void removeAllStorageAccess();
    NODELETE void setCacheMaxAgeCapForPrevalentResources(Seconds);
    NODELETE void resetCacheMaxAgeCapForPrevalentResources();
    std::optional<Seconds> maxAgeCacheCap(const WebCore::ResourceRequest&, WebCore::IsKnownCrossSiteTracker);
    void didCommitCrossSiteLoadWithDataTransferFromPrevalentResource(WebCore::RegistrableDomain toDomain, WebPageProxyIdentifier);
    void resetCrossSiteLoadsWithLinkDecorationForTesting();
    NODELETE void setThirdPartyCookieBlockingMode(WebCore::ThirdPartyCookieBlockingMode);
    void setOptInCookiePartitioningEnabled(bool);

#if ENABLE(OPT_IN_PARTITIONED_COOKIES)
    bool isOptInCookiePartitioningEnabled() const { return m_isOptInCookiePartitioningEnabled; }
#endif

#if ENABLE(APP_BOUND_DOMAINS)
    void setAppBoundDomains(HashSet<WebCore::RegistrableDomain>&&);
    void resetAppBoundDomains();
#endif

#if ENABLE(MANAGED_DOMAINS)
    void setManagedDomains(HashSet<WebCore::RegistrableDomain>&&);
    void resetManagedDomains();
#endif

    uint64_t cookiesVersion() const { return m_cookiesVersion; }
    void setCookiesVersion(uint64_t);
    struct CookieVersionChangeCallback {
        enum class Reason : uint8_t { VersionChange, SessionClose };
        uint64_t version;
        CompletionHandler<void(Reason)> callback;
    };
    void addCookiesVersionChangeCallback(CookieVersionChangeCallback&&);

private:
    void removePageLevelStorageAccessForTopFrameDomain(WebPageProxyIdentifier, WebCore::RegistrableDomain topFrameDomain);

#if PLATFORM(COCOA)
    std::pair<String, bool> cookiesForSession(URL firstParty, WebCore::SameSiteInfo, URL, std::optional<WebCore::FrameIdentifier>, std::optional<WebPageProxyIdentifier>, CookiesFor, WebCore::IncludeSecureCookies, WebCore::ApplyTrackingPrevention, WebCore::ShouldRelaxThirdPartyCookieBlocking, WebCore::IsKnownCrossSiteTracker) const;
    std::optional<Vector<WebCore::Cookie>> cookiesForSessionAsVector(URL firstParty, WebCore::SameSiteInfo, URL, std::optional<WebCore::FrameIdentifier>, std::optional<WebPageProxyIdentifier>, CookiesFor, WebCore::IncludeSecureCookies, WebCore::ApplyTrackingPrevention, WebCore::ShouldRelaxThirdPartyCookieBlocking, WebCore::IsKnownCrossSiteTracker, WebCore::CookieStoreGetOptions&&) const;
    RetainPtr<NSArray> httpCookies(CFHTTPCookieStorageRef) const;
    RetainPtr<NSArray> cookiesForURL(URL firstParty, WebCore::SameSiteInfo, URL, std::optional<WebCore::FrameIdentifier>, std::optional<WebPageProxyIdentifier>, WebCore::ApplyTrackingPrevention, WebCore::ShouldRelaxThirdPartyCookieBlocking, WebCore::IsKnownCrossSiteTracker) const;
    void deleteCookiesMatching(NOESCAPE const Function<bool(NSHTTPCookie *)>& matches, CompletionHandler<void()>&&);
    String cookiePartitionIdentifierIfEnabled(URL firstParty) const;
#endif

#if HAVE(COOKIE_CHANGE_LISTENER_API)
    void registerCookieChangeListenersIfNecessary();
    void unregisterCookieChangeListenersIfNecessary();
#endif
    void clearCookiesVersionChangeCallbacks();

#if USE(SOUP)
    static void cookiesDidChange(NetworkStorageSession*, SoupCookie* oldCookie, SoupCookie* newCookie, SoupCookieJar*);

    WebCore::HTTPCookieAcceptPolicy m_cookieAcceptPolicy;
    GRefPtr<SoupCookieJar> m_cookieStorage;
    Function<void ()> m_cookieObserverHandler;
#elif USE(CURL)
    mutable UniqueRef<WebCore::CookieJarDB> m_cookieDatabase;
#endif

#if HAVE(COOKIE_CHANGE_LISTENER_API)
#if PLATFORM(COCOA)
    const RetainPtr<NSMutableSet> m_subscribedDomainsForCookieChanges;
    bool m_didRegisterCookieListeners { false };
#elif USE(SOUP)
    void notifyCookie(SoupCookie*, bool added);
    void notifyCookieAdded(SoupCookie*);
    void notifyCookieDeleted(SoupCookie*);
#endif
    MemoryCompactRobinHoodHashMap<String, WeakHashSet<WebCore::CookieChangeObserver>> m_cookieChangeObservers;
#endif // HAVE(COOKIE_CHANGE_LISTENER_API)
    WeakHashSet<WebCore::CookiesEnabledStateObserver> m_cookiesEnabledStateObservers;
#if ENABLE(OPT_IN_PARTITIONED_COOKIES)
    bool m_isOptInCookiePartitioningEnabled { false };
#endif

    bool m_isTrackingPreventionEnabled = false;
    bool m_isTrackingPreventionDebugLoggingEnabled = false;
    NODELETE std::optional<Seconds> clientSideCookieCap(TopFrameDomain, WebCore::RequiresScriptTrackingPrivacy, std::optional<WebPageProxyIdentifier>) const;
    bool shouldExemptDomainPairFromThirdPartyCookieBlocking(TopFrameDomain, SubResourceDomain) const;
    HashSet<WebCore::RegistrableDomain> m_registrableDomainsToBlockAndDeleteCookiesFor;
    HashSet<WebCore::RegistrableDomain> m_registrableDomainsToBlockButKeepCookiesFor;
    HashSet<WebCore::RegistrableDomain> m_registrableDomainsWithUserInteractionAsFirstParty;
    HashMap<WebPageProxyIdentifier, HashMap<WebCore::FrameIdentifier, WebCore::RegistrableDomain>> m_framesGrantedStorageAccess;
    HashMap<WebPageProxyIdentifier, HashMap<WebCore::RegistrableDomain, WebCore::RegistrableDomain>> m_pagesGrantedStorageAccess;
    HashMap<TopFrameDomain, HashSet<SubResourceDomain>> m_pairsGrantedCrossPageStorageAccess;
    std::optional<Seconds> m_cacheMaxAgeCapForPrevalentResources;
    std::optional<Seconds> m_ageCapForClientSideCookies;
    std::optional<Seconds> m_ageCapForClientSideCookiesShort;
    std::optional<Seconds> m_ageCapForClientSideCookiesForScriptTrackingPrivacy;
#if ENABLE(JS_COOKIE_CHECKING)
    std::optional<Seconds> m_ageCapForClientSideCookiesForLinkDecorationTargetPage;
#endif
    HashMap<WebPageProxyIdentifier, WebCore::RegistrableDomain> m_navigatedToWithLinkDecorationByPrevalentResource;
    bool m_navigationWithLinkDecorationTestMode = false;
    bool m_exemptAllowlistedCookiesFromITP { false };
    WebCore::ThirdPartyCookieBlockingMode m_thirdPartyCookieBlockingMode { WebCore::ThirdPartyCookieBlockingMode::All };
    HashSet<WebCore::RegistrableDomain> m_appBoundDomains;
    HashSet<WebCore::RegistrableDomain> m_managedDomains;

#if PLATFORM(COCOA)
    mutable std::unique_ptr<CookieStorageObserver> m_cookieStorageObserver;
#endif
    uint64_t m_cookiesVersion { 0 };
    Deque<CookieVersionChangeCallback> m_cookiesVersionChangeCallbacks;
} DERIVED_CLASS_SWIFT_SHARED_REFERENCE(.incrementCheckedPtrCount, .decrementCheckedPtrCount);

} // namespace WebKit
