/*
 * Copyright (C) 2012-2026 Apple Inc. All rights reserved.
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

#include <WebCore/CredentialStorage.h>
#include <WebCore/ThirdPartyCookieBlockingMode.h>
#include <optional>
#include <pal/SessionID.h>
#include <wtf/CheckedPtr.h>
#include <wtf/CompletionHandler.h>
#include <wtf/Forward.h>
#include <wtf/Function.h>
#include <wtf/Noncopyable.h>
#include <wtf/Seconds.h>
#include <wtf/SwiftBridging.h>
#include <wtf/TZoneMalloc.h>
#include <wtf/Vector.h>
#include <wtf/text/WTFString.h>

#if PLATFORM(COCOA)
#include <pal/spi/cf/CFNetworkSPI.h>
#include <wtf/RetainPtr.h>
OBJC_CLASS NSArray;
OBJC_CLASS NSHTTPCookie;
OBJC_CLASS NSHTTPCookieStorage;
OBJC_CLASS NSMutableDictionary;
OBJC_CLASS NSObject;
OBJC_CLASS NSString;
OBJC_CLASS NSURL;
#endif

namespace WebCore {

struct Cookie;
struct CookieRequestHeaderFieldProxy;
struct SameSiteInfo;

enum class HTTPCookieAcceptPolicy : uint8_t;
enum class IncludeSecureCookies : bool;

#if PLATFORM(COCOA)
// FIXME: Swift cannot name a template instantiation; remove these aliases when it can.
using NSHTTPCookieRetainPtr = RetainPtr<NSHTTPCookie>;
using NSStringRetainPtr = RetainPtr<NSString>;
using NSURLRetainPtr = RetainPtr<NSURL>;
using NSMutableDictionaryRetainPtr = RetainPtr<NSMutableDictionary>;
using NSObjectRetainPtr = RetainPtr<NSObject>;
using CFURLStorageSessionRetainPtr = RetainPtr<CFURLStorageSessionRef>;
using CFURLCacheRetainPtr = RetainPtr<CFURLCacheRef>;
using CFHTTPCookieStorageRetainPtr = RetainPtr<CFHTTPCookieStorageRef>;

// Adopt a +1 CF return; Swift cannot call RetainPtr's adopt. Each is called by one private helper in CookieStorageSession.swift.
inline CFURLStorageSessionRetainPtr adoptCFURLStorageSessionForSwift(CFURLStorageSessionRef session) { return adoptCF(session); }
inline CFURLCacheRetainPtr adoptCFURLCacheForSwift(CFURLCacheRef cache) { return adoptCF(cache); }
inline CFHTTPCookieStorageRetainPtr adoptCFHTTPCookieStorageForSwift(CFHTTPCookieStorageRef storage) { return adoptCF(storage); }

#if ENABLE(OPT_IN_PARTITIONED_COOKIES) && defined(CFN_COOKIE_ACCEPTS_POLICY_PARTITION) && CFN_COOKIE_ACCEPTS_POLICY_PARTITION
// CFNetwork's cookie policy property keys, made once, for policyPropertiesForSwift: a Swift global cannot hold a CF string (not Sendable).
extern const CFStringRef cookiePolicySiteForCookiesKey;
extern const CFStringRef cookiePolicyIsTopLevelNavigationKey;
extern const CFStringRef cookiePolicyAllowOnlyPartitionedCookiesKey;
extern const CFStringRef cookiePolicyStoragePartitionIdentifierKey;
#endif
#endif

class SWIFT_NONSENDABLE SWIFT_PRIVATE_FILEID("WebCore/CookieStorageSession.swift") CookieStorageSession : public CanMakeCheckedPtr<CookieStorageSession> {
    WTF_MAKE_TZONE_ALLOCATED_EXPORT(CookieStorageSession, WEBCORE_EXPORT);
    WTF_MAKE_NONCOPYABLE(CookieStorageSession);
    WTF_OVERRIDE_DELETE_FOR_CHECKED_PTR(CookieStorageSession);
public:
    enum class IsInMemoryCookieStore : bool { No, Yes };

    WEBCORE_EXPORT explicit CookieStorageSession(PAL::SessionID, IsInMemoryCookieStore = IsInMemoryCookieStore::No);
#if PLATFORM(COCOA)
    WEBCORE_EXPORT CookieStorageSession(PAL::SessionID, RetainPtr<CFURLStorageSessionRef>&&, RetainPtr<CFHTTPCookieStorageRef>&&, IsInMemoryCookieStore = IsInMemoryCookieStore::No);
#endif
    WEBCORE_EXPORT virtual ~CookieStorageSession();

    NODELETE WEBCORE_EXPORT static void permitProcessToUseCookieAPI(bool);
    NODELETE WEBCORE_EXPORT static bool processMayUseCookieAPI();

    PAL::SessionID sessionID() const { return m_sessionID; }
    CredentialStorage& credentialStorage() LIFETIME_BOUND { return m_credentialStorage; }

    WEBCORE_EXPORT static String cookiePartitionIdentifier(const URL& firstPartyForCookies);

#if PLATFORM(COCOA)
    enum class ShouldDisableCFURLCache : bool { No, Yes };
    // Public because a Swift @cxx @implementation member must be (a private one is not emitted); not for callers: use createPrivateStorageSession. policy is an NSHTTPCookieAcceptPolicy.
    static CFURLStorageSessionRetainPtr createPrivateStorageSessionForSwift(NSStringRetainPtr identifier, bool shouldDisableCFURLCache, int32_t policy); // Swift: CookieStorageSession.swift
    WEBCORE_EXPORT static RetainPtr<CFURLStorageSessionRef> createCFStorageSessionForIdentifier(CFStringRef identifier, ShouldDisableCFURLCache = ShouldDisableCFURLCache::No);

    // May be null, in which case a Foundation default should be used.
    CFURLStorageSessionRef platformSession() const { return m_platformSession.get(); }
    WEBCORE_EXPORT RetainPtr<CFHTTPCookieStorageRef> cookieStorage() const;
    WEBCORE_EXPORT RetainPtr<NSHTTPCookieStorage> nsCookieStorage() const;

    WEBCORE_EXPORT static RetainPtr<NSHTTPCookie> capExpiryOfPersistentCookie(NSHTTPCookie *, Seconds cap);
#if ENABLE(OPT_IN_PARTITIONED_COOKIES)
    WEBCORE_EXPORT static NSHTTPCookie *setCookiePartition(NSHTTPCookie *, NSString *partition);
    // Public because a Swift @cxx @implementation member must be (a private one is not emitted); not for callers.
    static NSHTTPCookieRetainPtr setCookiePartitionForSwift(NSHTTPCookieRetainPtr, NSStringRetainPtr partition); // Swift: CookieStorageSession.swift
#if defined(CFN_COOKIE_ACCEPTS_POLICY_PARTITION) && CFN_COOKIE_ACCEPTS_POLICY_PARTITION
    static NSMutableDictionaryRetainPtr policyPropertiesForSwift(NSObjectRetainPtr siteForCookies, bool isTopSite, bool allowOnlyPartitioned, NSStringRetainPtr partition); // Swift: CookieStorageSession.swift
#endif
#endif

    WEBCORE_EXPORT std::pair<String, bool> cookiesForDOM(URL firstParty, SameSiteInfo, URL, IncludeSecureCookies, ThirdPartyCookieBlockingDecision, String partition) const;
    WEBCORE_EXPORT std::pair<String, bool> cookieRequestHeaderFieldValue(URL firstParty, SameSiteInfo, URL, IncludeSecureCookies, ThirdPartyCookieBlockingDecision, String partition) const;
    WEBCORE_EXPORT std::pair<String, bool> cookieRequestHeaderFieldValue(const CookieRequestHeaderFieldProxy&, ThirdPartyCookieBlockingDecision, const String& partition) const;
    WEBCORE_EXPORT void setCookiesFromDOM(URL firstParty, SameSiteInfo, URL, String cookieString, ThirdPartyCookieBlockingDecision, std::optional<Seconds> cappedLifetime, String partition) const;
    WEBCORE_EXPORT bool setCookieFromDOM(URL firstParty, SameSiteInfo, URL, Cookie, ThirdPartyCookieBlockingDecision, std::optional<Seconds> cappedLifetime, String partition) const;
    WEBCORE_EXPORT bool getRawCookies(URL firstParty, SameSiteInfo, URL, ThirdPartyCookieBlockingDecision, String partition, Vector<Cookie>&) const;
    WEBCORE_EXPORT void setCookie(Cookie);
    WEBCORE_EXPORT void deleteCookie(URL firstParty, URL, String cookieName, String partition, CompletionHandler<void()>&&) const;
    WEBCORE_EXPORT void deleteAllCookies(CompletionHandler<void()>&&);
#endif // PLATFORM(COCOA)

protected:
    bool isInMemoryCookieStore() const { return m_isInMemoryCookieStore; }

#if PLATFORM(COCOA)
    enum class CookiesFor : bool { DOMAccess, HTTPHeader };

    WEBCORE_EXPORT std::pair<String, bool> cookiesForSession(URL firstParty, SameSiteInfo, URL, CookiesFor, IncludeSecureCookies, ThirdPartyCookieBlockingDecision, String partition) const;
    WEBCORE_EXPORT std::optional<Vector<Cookie>> cookiesForSessionAsVector(URL firstParty, SameSiteInfo, URL, CookiesFor, IncludeSecureCookies, ThirdPartyCookieBlockingDecision, String partition, String cookieName) const;
    WEBCORE_EXPORT RetainPtr<NSArray> cookiesForURL(URL firstParty, SameSiteInfo, URL, ThirdPartyCookieBlockingDecision, String partition) const;
    WEBCORE_EXPORT void deleteHTTPCookie(CFHTTPCookieStorageRef, NSHTTPCookie *, CompletionHandler<void()>&&) const;
    WEBCORE_EXPORT static Vector<Cookie> nsCookiesToCookieVector(NSArray *, NOESCAPE const Function<bool(NSHTTPCookie *)>& filter = { });
#endif

private:
#if PLATFORM(COCOA)
    RetainPtr<NSArray> httpCookiesForURL(CFHTTPCookieStorageRef, NSURL *firstParty, std::optional<SameSiteInfo>, NSURL *, ThirdPartyCookieBlockingDecision, NSString *partition) const;
    void setHTTPCookiesForURL(CFHTTPCookieStorageRef, NSArray *cookies, NSURL *, NSURL *mainDocumentURL, NSString *partition, SameSiteInfo, ThirdPartyCookieBlockingDecision) const;
#endif

    const PAL::SessionID m_sessionID;
    const bool m_isInMemoryCookieStore { false };
#if PLATFORM(COCOA)
    const RetainPtr<CFURLStorageSessionRef> m_platformSession;
    const RetainPtr<CFHTTPCookieStorageRef> m_platformCookieStorage;
#endif
    CredentialStorage m_credentialStorage;

    static bool m_processMayUseCookieAPI;
} SWIFT_SHARED_REFERENCE(.incrementCheckedPtrCount, .decrementCheckedPtrCount) SWIFT_RETURNED_AS_UNRETAINED_BY_DEFAULT;

#if PLATFORM(COCOA)
WEBCORE_EXPORT RetainPtr<CFURLStorageSessionRef> createPrivateStorageSession(CFStringRef identifier, std::optional<HTTPCookieAcceptPolicy> = std::nullopt, CookieStorageSession::ShouldDisableCFURLCache = CookieStorageSession::ShouldDisableCFURLCache::No);
#endif

} // namespace WebCore
