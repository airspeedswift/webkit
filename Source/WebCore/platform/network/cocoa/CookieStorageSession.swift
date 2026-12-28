// Copyright (C) 2026 Apple Inc. All rights reserved.
//
// Redistribution and use in source and binary forms, with or without
// modification, are permitted provided that the following conditions
// are met:
// 1. Redistributions of source code must retain the above copyright
//    notice, this list of conditions and the following disclaimer.
// 2. Redistributions in binary form must reproduce the above copyright
//    notice, this list of conditions and the following disclaimer in the
//    documentation and/or other materials provided with the distribution.
//
// THIS SOFTWARE IS PROVIDED BY APPLE INC. ``AS IS'' AND ANY
// EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE
// IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR
// PURPOSE ARE DISCLAIMED.  IN NO EVENT SHALL APPLE INC. OR
// CONTRIBUTORS BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL,
// EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT LIMITED TO,
// PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF USE, DATA, OR
// PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON ANY THEORY
// OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT
// (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE
// OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.

// The members of WebCore::CookieStorageSession (platform/network/cocoa/CookieStorageSessionCocoa.mm) that are Swift.
// The Objective-C messages that can raise an exception stay in C++ shells, out of line in that file: a Swift frame that
// runs inside an @try sends none of them.

import Foundation
internal import WebCore_Private.Core.CookieStorageSession

/// The new private CF storage session, or null if CFNetwork will not make it.
private func createCFPrivateStorageSession(_ identifier: borrowing WebCore.NSStringRetainPtr) -> WebCore.CFURLStorageSessionRetainPtr {
    let properties = [_kCFURLStorageSessionIsPrivate: kCFBooleanTrue] as CFDictionary
    // Safety: the identifier is kept alive by the caller's RetainPtr, and CFNetwork returns a +1 session that the adopt takes.
    return unsafe WebCore.adoptCFURLStorageSessionForSwift(
        _CFURLStorageSessionCreate(kCFAllocatorDefault, identifier.get() as CFString?, properties)
    )
}

/// Whether CFNetwork made no session.
private func isMissing(_ session: borrowing WebCore.CFURLStorageSessionRetainPtr) -> Bool {
    // Safety: the RetainPtr holds the session, and only its nullness is read.
    unsafe session.get() == nil
}

/// Turns the session's CF URL cache off.
private func disableCFURLCache(_ session: borrowing WebCore.CFURLStorageSessionRetainPtr) {
    // Safety: the RetainPtr holds the session, which is not null.
    unsafe _CFURLStorageSessionDisableCache(session.get())
}

/// Gives the session's CF URL cache the shared cache's memory capacity, and is false if the session has no cache.
private func matchCFURLCacheCapacity(_ session: borrowing WebCore.CFURLStorageSessionRetainPtr) -> Bool {
    // Safety: the RetainPtr holds the session, and CFNetwork returns a +1 cache that the adopt takes.
    let cache = unsafe WebCore.adoptCFURLCacheForSwift(_CFURLStorageSessionCopyCache(kCFAllocatorDefault, session.get()))
    // Safety: the RetainPtr holds the cache, and only its nullness is read.
    if unsafe cache.get() == nil {
        return false
    }
    // Safety: the RetainPtr holds the cache, which is not null here.
    unsafe CFURLCacheSetMemoryCapacity(cache.get(), URLCache.shared.memoryCapacity)
    return true
}

/// Sets the accept policy of the session's CF cookie storage, and is false if the session has none.
private func setCFCookieAcceptPolicy(_ session: borrowing WebCore.CFURLStorageSessionRetainPtr, _ policy: Int32) -> Bool {
    // Safety: the RetainPtr holds the session, and CFNetwork returns a +1 storage that the adopt takes.
    let cookieStorage = unsafe WebCore.adoptCFHTTPCookieStorageForSwift(
        _CFURLStorageSessionCopyCookieStorage(kCFAllocatorDefault, session.get())
    )
    // Safety: the RetainPtr holds the storage, and only its nullness is read.
    if unsafe cookieStorage.get() == nil {
        return false
    }
    // Safety: the RetainPtr holds the storage, which is not null here.
    unsafe CFHTTPCookieStorageSetCookieAcceptPolicy(cookieStorage.get(), policy)
    return true
}

extension WebCore.CookieStorageSession {
    /// A new private (in-memory) storage session with the default session's properties.
    ///
    /// It is null if CFNetwork lacks the session, its cache (unless the cache is disabled) or its cookie storage.
    /// The caller gets its own reference.
    @cxx
    @implementation
    public static func createPrivateStorageSessionForSwift(
        _ identifier: WebCore.NSStringRetainPtr,
        _ shouldDisableCFURLCache: Bool,
        _ policy: Int32
    ) -> WebCore.CFURLStorageSessionRetainPtr {
        let session = createCFPrivateStorageSession(identifier)
        if isMissing(session) {
            return session
        }

        if shouldDisableCFURLCache {
            disableCFURLCache(session)
        } else if !matchCFURLCacheCapacity(session) {
            // FIXME 9199649: If any of the storages do not exist, do not use the storage session.
            // This could occur if there is an issue figuring out where to place a storage on disk (e.g. the
            // sandbox does not allow CFNetwork access).
            return WebCore.CFURLStorageSessionRetainPtr()
        }

        if !setCFCookieAcceptPolicy(session, policy) {
            return WebCore.CFURLStorageSessionRetainPtr()
        }
        return session
    }

    #if ENABLE_OPT_IN_PARTITIONED_COOKIES
    /// The cookie stored in a partition.
    ///
    /// The copy is null if Foundation will not make it. The caller gets its own reference.
    @cxx
    @implementation
    public static func setCookiePartitionForSwift(
        _ cookie: WebCore.NSHTTPCookieRetainPtr,
        _ partition: WebCore.NSStringRetainPtr
    ) -> WebCore.NSHTTPCookieRetainPtr {
        var properties = cookie.get()?.properties ?? [:]
        properties[HTTPCookiePropertyKey("StoragePartition")] = partition.get()
        return WebCore.NSHTTPCookieRetainPtr(HTTPCookie(properties: properties))
    }
    #endif

    #if ENABLE_OPT_IN_PARTITIONED_COOKIES && CFN_COOKIE_ACCEPTS_POLICY_PARTITION
    /// The policy properties CFNetwork takes with a cookie query: the site for cookies, whether the request is a
    /// top-level navigation, whether only partitioned cookies are allowed, and the partition if there is one.
    ///
    /// The site for cookies is left out when it is null. The result is an NSMutableDictionary so that CFNetwork reads
    /// it without a copy or a bridge; its keys are CF string constants made once (CookieStorageSession.h), and the site
    /// comes as an NSObject because an NSURL parameter imports as Foundation.URL.
    @cxx
    @implementation
    public static func policyPropertiesForSwift(
        _ siteForCookies: WebCore.NSObjectRetainPtr,
        _ isTopSite: Bool,
        _ allowOnlyPartitioned: Bool,
        _ partition: WebCore.NSStringRetainPtr
    ) -> WebCore.NSMutableDictionaryRetainPtr {
        // Safety: this runs inside the @try of cookiesForSession, cookiesForSessionAsVector, getRawCookies,
        // setCookiesFromDOM and setCookieFromDOM (CookieStorageSessionCocoa.mm), and sends no Objective-C message that
        // can raise: every object and key stored is non-null.
        let properties = NSMutableDictionary(capacity: 4)
        if let site = siteForCookies.get() {
            properties.setObject(site, forKey: WebCore.cookiePolicySiteForCookiesKey as NSString)
        }
        properties.setObject(NSNumber(value: isTopSite), forKey: WebCore.cookiePolicyIsTopLevelNavigationKey as NSString)
        properties.setObject(
            NSNumber(value: allowOnlyPartitioned),
            forKey: WebCore.cookiePolicyAllowOnlyPartitionedCookiesKey as NSString
        )
        if let partition = partition.get() {
            properties.setObject(partition, forKey: WebCore.cookiePolicyStoragePartitionIdentifierKey as NSString)
        }
        return WebCore.NSMutableDictionaryRetainPtr(properties)
    }
    #endif
}
