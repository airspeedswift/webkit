// Copyright (C) 2015-2026 Apple Inc. All rights reserved.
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

import WebKit_Internal

#if WTF_PLATFORM_COCOA

import Foundation
import Synchronization

/// The client origin's host, copied.
private func clientOriginHost(_ origin: borrowing WebCore.SecurityOriginData) -> WTF.String {
    #if compiler(>=6.2) && hasFeature(ImportUnsafeCxxMethodsAsAlwaysUnsafe)
    unsafe origin.host().pointee // copied out while the caller holds the origin
    #else
    unsafe origin.__hostUnsafe().pointee // copied out while the caller holds the origin
    #endif
}

/// The cookies `_getCookiesForPartition:completionHandler:` hands back.
///
/// Its handler writes only this object, so a second or late call cannot reach the caller's stack.
private final class PartitionedCookies: Sendable {
    struct State {
        var cookies: [HTTPCookie] = []
        var wasCompletionHandlerCalled = false
    }

    let state = Mutex(State())
}

/// The cookies `nsCookies` holds that `include` accepts, converted.
private func cookieVector(_ nsCookies: [HTTPCookie], where include: (HTTPCookie) -> Bool = { _ in true }) -> WebKit.CookieVector {
    var cookies = WebKit.CookieVector()
    for nsCookie in nsCookies {
        autoreleasepool {
            if include(nsCookie) {
                cookies.append(consuming: WebCore.Cookie(nsCookie))
            }
        }
    }
    return cookies
}

// The C++ reference getter `RegistrableDomain::string()` imports as an unsafe pointer, and it is read inside one member
// that copies the value out while its domain is held by the caller.

/// The domain's string as the WTF::String it holds, copied, so a lone surrogate keeps its code unit.
private func registrableDomainWTFString(_ domain: WebCore.RegistrableDomain) -> WTF.String {
    #if compiler(>=6.2) && hasFeature(ImportUnsafeCxxMethodsAsAlwaysUnsafe)
    unsafe domain.string().pointee // copied out while the caller holds the domain
    #else
    unsafe domain.__stringUnsafe().pointee // copied out while the caller holds the domain
    #endif
}

/// The domain's string, copied.
private func registrableDomainString(_ domain: WebCore.RegistrableDomain) -> Swift.String {
    registrableDomainWTFString(domain).description
}

private func hostName(_ url: WTF.URL) -> String {
    url.host().toString().description
}

extension WebKit.NetworkStorageSession {
    @cxx
    @implementation
    func getAllCookies() -> WebKit.CookieVector {
        assert(WTF.hasProcessPrivilege(.CanAccessRawCookies))
        return cookieVector(nsCookieStorage().get()?.cookies ?? [])
    }

    @cxx
    @implementation
    func getCookies(_ url: WTF.URL) -> WebKit.CookieVector {
        assert(WTF.hasProcessPrivilege(.CanAccessRawCookies))
        return cookieVector(nsCookieStorage().get()?.cookies(for: url.createNSURL().get() as URL) ?? [])
    }

    /// The script-visible cookies for the host of `firstParty`, partitioned ones included when partitioning is on.
    @cxx
    @implementation
    func domCookiesForHost(_ firstParty: WTF.URL) -> WebKit.CookieVector {
        let host = hostName(firstParty)

        // _getCookiesForDomain only returns unpartitioned (i.e., nil partition) cookies.
        var nsCookies = (nsCookieStorage().get()?._getCookies(forDomain: host) ?? []).compactMap { $0 as? HTTPCookie }

        #if ENABLE_OPT_IN_PARTITIONED_COOKIES && CFN_COOKIE_ACCEPTS_POLICY_PARTITION
        let readsPartitionedCookies = isOptInCookiePartitioningEnabled()
        #else
        let readsPartitionedCookies = false
        #endif
        if readsPartitionedCookies {
            // Next, get all cookies in the partition for this site. However, we only want the cookies for this
            // host, so we filter all cookies that don't match. _getCookiesForPartition: calls its handler
            // synchronously; we crash if it does not.
            let partitionKey = WebCore.CookieStorageSession.cookiePartitionIdentifier(firstParty).description
            let siteDomain = registrableDomainString(WebCore.RegistrableDomain(firstParty))
            let partitioned = PartitionedCookies()
            nsCookieStorage().get()?
                ._getCookies(forPartition: partitionKey) { cookies in
                    var matching: [HTTPCookie] = []
                    for case let nsCookie as HTTPCookie in cookies ?? [] {
                        if !(nsCookie.domain as NSString).hasSuffix(siteDomain) {
                            continue
                        }
                        if !(host as NSString).hasSuffix(nsCookie.domain) {
                            continue
                        }
                        let isInPartition = nsCookie._storagePartition.map { ($0 as NSString).isEqual(to: partitionKey) } ?? false
                        assert(isInPartition)
                        if !isInPartition {
                            continue
                        }
                        matching.append(nsCookie)
                    }
                    partitioned.state.withLock {
                        $0.wasCompletionHandlerCalled = true
                        $0.cookies += matching
                    }
                }
            let result = partitioned.state.withLock { $0 }
            precondition(result.wasCompletionHandlerCalled)
            nsCookies += result.cookies
        }

        return cookieVector(nsCookies) { !$0.isHTTPOnly }
    }

    @cxx
    @implementation
    func cookiesForURL(
        _ firstParty: WTF.URL,
        _ sameSiteInfo: WebCore.SameSiteInfo,
        _ url: WTF.URL,
        _ frameID: WebKit.OptionalFrameIdentifier,
        _ webPageProxyID: WebKit.OptionalWebPageProxyIdentifier,
        _ applyTrackingPrevention: WebCore.ApplyTrackingPrevention,
        _ shouldRelaxThirdPartyCookieBlocking: WebCore.ShouldRelaxThirdPartyCookieBlocking,
        _ isKnownCrossSiteTracker: WebCore.IsKnownCrossSiteTracker
    ) -> WebKit.NSArrayRetainPtr {
        let decision = thirdPartyCookieBlockingDecisionForRequest(
            firstParty,
            url,
            frameID,
            webPageProxyID,
            shouldRelaxThirdPartyCookieBlocking,
            isKnownCrossSiteTracker,
            false,
            false
        )
        if applyTrackingPrevention == .Yes && decision == .All {
            return WebKit.NSArrayRetainPtr()
        }
        return cookiesForURL(firstParty, sameSiteInfo, url, decision, cookiePartitionIdentifierIfEnabled(firstParty))
    }

    @cxx
    @implementation
    func setCookiesFromDOM(
        _ firstParty: WTF.URL,
        _ sameSiteInfo: WebCore.SameSiteInfo,
        _ url: WTF.URL,
        _ frameID: WebKit.OptionalFrameIdentifier,
        _ webPageProxyID: WebKit.OptionalWebPageProxyIdentifier,
        _ applyTrackingPrevention: WebCore.ApplyTrackingPrevention,
        _ requiresScriptTrackingPrivacy: WebCore.RequiresScriptTrackingPrivacy,
        _ cookieString: WTF.String,
        _ shouldRelaxThirdPartyCookieBlocking: WebCore.ShouldRelaxThirdPartyCookieBlocking,
        _ isKnownCrossSiteTracker: WebCore.IsKnownCrossSiteTracker
    ) {
        let decision = thirdPartyCookieBlockingDecisionForRequest(
            firstParty,
            url,
            frameID,
            webPageProxyID,
            shouldRelaxThirdPartyCookieBlocking,
            isKnownCrossSiteTracker,
            false,
            false
        )
        if applyTrackingPrevention == .Yes && Self.shouldBlockCookies(decision) {
            return
        }

        let cookieCap = clientSideCookieCap(WebCore.RegistrableDomain(firstParty), requiresScriptTrackingPrivacy, webPageProxyID)
        setCookiesFromDOMBase(
            firstParty,
            sameSiteInfo,
            url,
            cookieString,
            decision,
            cookieCap,
            cookiePartitionIdentifierIfEnabled(firstParty)
        )
    }

    @cxx
    @implementation
    func setCookieFromDOM(
        _ firstParty: WTF.URL,
        _ sameSiteInfo: WebCore.SameSiteInfo,
        _ url: WTF.URL,
        _ frameID: WebKit.OptionalFrameIdentifier,
        _ webPageProxyID: WebKit.OptionalWebPageProxyIdentifier,
        _ applyTrackingPrevention: WebCore.ApplyTrackingPrevention,
        _ requiresScriptTrackingPrivacy: WebCore.RequiresScriptTrackingPrivacy,
        _ cookie: WebCore.Cookie,
        _ shouldRelaxThirdPartyCookieBlocking: WebCore.ShouldRelaxThirdPartyCookieBlocking,
        _ isKnownCrossSiteTracker: WebCore.IsKnownCrossSiteTracker
    ) -> Bool {
        let decision = thirdPartyCookieBlockingDecisionForRequest(
            firstParty,
            url,
            frameID,
            webPageProxyID,
            shouldRelaxThirdPartyCookieBlocking,
            isKnownCrossSiteTracker,
            false,
            false
        )
        if applyTrackingPrevention == .Yes && Self.shouldBlockCookies(decision) {
            return false
        }

        let expiryCap = clientSideCookieCap(WebCore.RegistrableDomain(firstParty), requiresScriptTrackingPrivacy, webPageProxyID)
        return setCookieFromDOMBase(
            firstParty,
            sameSiteInfo,
            url,
            cookie,
            decision,
            expiryCap,
            cookiePartitionIdentifierIfEnabled(firstParty)
        )
    }

    /// Deletes the cookie, on a global queue unless the store is in memory, and then calls the handler on the main
    /// thread, at once if that is the thread that deleted.
    ///
    /// The queue's closure holds the handler's box, which the main-thread block takes the handler out of. C++ calls this
    /// without an isolation check; its callers are on the main thread.
    @MainActor
    @cxx
    @implementation
    func deleteCookie(_ cookie: WebCore.Cookie, _ completion: WebKit.VoidCompletionHandlerArgument) {
        assert(WTF.hasProcessPrivilege(.CanAccessRawCookies) || isInMemoryCookieStore())

        let cookieStorage = nsCookieStorage().get()
        let nsCookie = cookie.createNSHTTPCookie().get()
        let box = MainThreadVoidHandler(completion)
        let work: @Sendable () -> Void = {
            if let nsCookie {
                cookieStorage?.deleteCookie(nsCookie)
            }
            WTF.ensureOnMainThreadWithBlock {
                // Safety: ensureOnMainThreadWithBlock runs this on the main thread.
                MainActor.assumeIsolated {
                    box.call()
                }
            }
        }

        if isInMemoryCookieStore() {
            return work()
        }
        DispatchQueue.global(qos: .default).async(execute: work)
    }

    /// Deletes the cookie of the name for the URL, partitioned as the first party's cookies are.
    @cxx
    @implementation
    func deleteCookie(_ firstParty: WTF.URL, _ url: WTF.URL, _ cookieName: WTF.String, _ completion: WebKit.VoidCompletionHandlerArgument) {
        deleteCookie(firstParty, url, cookieName, cookiePartitionIdentifierIfEnabled(firstParty), consuming: completion.take())
    }

    /// Removes the cookies modified since the time and saves the store, then calls the handler on the main thread.
    ///
    /// C++ calls this without an isolation check; its callers are on the main thread.
    @MainActor
    @cxx
    @implementation
    func deleteAllCookiesModifiedSince(_ timePoint: WTF.WallTime, _ completion: WebKit.VoidCompletionHandlerArgument) {
        assert(WTF.hasProcessPrivilege(.CanAccessRawCookies))

        // FIXME: Do we still need this check? Probably not.
        if !HTTPCookieStorage.instancesRespond(to: #selector(HTTPCookieStorage.removeCookies(since:))) {
            var handler = completion.take()
            handler()
            return
        }

        let date = Date(timeIntervalSince1970: timePoint.secondsSinceEpoch().seconds())
        let storage = nsCookieStorage().get()
        let box = MainThreadVoidHandler(completion)
        let work: @Sendable () -> Void = {
            storage?.removeCookies(since: date)
            storage?
                ._saveCookies {
                    WTF.ensureOnMainThreadWithBlock {
                        // Safety: ensureOnMainThreadWithBlock runs this on the main thread.
                        MainActor.assumeIsolated {
                            box.call()
                        }
                    }
                }
        }

        if isInMemoryCookieStore() {
            return work()
        }
        DispatchQueue.global(qos: .default).async(execute: work)
    }

    /// Deletes the cookies in the origin's partitions whose domain is the client origin's host.
    @cxx
    @implementation
    func deleteCookies(_ origin: WebCore.ClientOrigin, _ completion: WebKit.VoidCompletionHandlerArgument) {
        let clientOrigin = origin.clientOrigin
        let partition0 = WebCore.CookieStorageSession.cookiePartitionIdentifier(origin.topOrigin.toURL())
        let partitions = origin.topOrigin == clientOrigin ? [partition0, WTF.String()] : [partition0]
        let domain = clientOriginHost(clientOrigin)
        deleteCookiesMatchingBlock(
            // Safety: runs inside deleteCookiesMatching's @try; only NSHTTPCookie getters, which do not raise.
            { (cookie: HTTPCookie?) -> Bool in
                guard let cookie else { return false }
                let partition = WTF.String(cookie._storagePartition as NSString?)
                return partitions.contains(where: { WTF.equalIgnoringNullity($0, partition) })
                    && domain == WTF.String(cookie.domain as NSString)
            },
            consuming: completion.take()
        )
    }

    /// Whether the cookie passes the checks deleteCookiesForHostnames makes besides its domain being one of the hostnames.
    @cxx
    @implementation
    func shouldDeleteCookieForHostnames(
        _ cookieRef: WebKit.NSHTTPCookieRetainPtr,
        _ includeHttpOnlyCookies: WebCore.IncludeHttpOnlyCookies,
        _ scriptWrittenCookiesOnly: WebCore.ScriptWrittenCookiesOnly,
        _ exemptAllowlistedCookies: WebKit.ExemptAllowlistedCookies
    ) -> Bool {
        // Safety: runs inside deleteCookiesMatching's @try; only NSHTTPCookie getters, which do not raise.
        guard let cookie = cookieRef.get(), includeHttpOnlyCookies == .Yes || !cookie.isHTTPOnly else {
            return false
        }
        if exemptAllowlistedCookies == .Yes && shouldExemptCookieFromITPDataRemovalForSwift(WTF.String(cookie.name)) {
            return false
        }
        #if ENABLE_JS_COOKIE_CHECKING
        if scriptWrittenCookiesOnly == .Yes && cookie.properties?[HTTPCookiePropertyKey("SetInJavaScript")] == nil {
            return false
        }
        #endif
        return true
    }

    /// The partition a first party's cookies go in, when opt-in partitioning is on; else the empty string.
    @cxx
    @implementation
    func cookiePartitionIdentifierIfEnabled(_ firstParty: WTF.URL) -> WTF.String {
        #if ENABLE_OPT_IN_PARTITIONED_COOKIES && CFN_COOKIE_ACCEPTS_POLICY_PARTITION
        isOptInCookiePartitioningEnabled()
            ? WebCore.CookieStorageSession.cookiePartitionIdentifier(firstParty) : WTF.String()
        #else
        WTF.String()
        #endif
    }

    #if ENABLE_OPT_IN_PARTITIONED_COOKIES
    @cxx
    @implementation
    func setOptInCookiePartitioningEnabled(_ enabled: Bool) {
        #if CFN_COOKIE_ACCEPTS_POLICY_PARTITION
        m_isOptInCookiePartitioningEnabled = enabled
        #else
        precondition(m_thirdPartyCookieBlockingMode != .AllExceptPartitioned)
        #endif
    }
    #endif
}

#endif

// Every port: the shared members, defined here on every port that compiles WebKit's Swift.
extension WebKit.NetworkStorageSession {
    #if !USE_SOUP
    @cxx
    @implementation
    func setTrackingPreventionEnabled(_ enabled: Bool) {
        m_isTrackingPreventionEnabled = enabled
    }

    @cxx
    @implementation
    func trackingPreventionEnabled() -> Bool {
        m_isTrackingPreventionEnabled
    }
    #endif

    @cxx
    @implementation
    func thirdPartyCookieBlockingDecisionForRequest(
        _ firstPartyForCookies: WTF.URL,
        _ resource: WTF.URL,
        _ frameID: WebKit.OptionalFrameIdentifier,
        _ webPageProxyID: WebKit.OptionalWebPageProxyIdentifier,
        _ shouldRelaxThirdPartyCookieBlocking: WebCore.ShouldRelaxThirdPartyCookieBlocking,
        _ isKnownCrossSiteTracker: WebCore.IsKnownCrossSiteTracker,
        _ isInitiatedByWorker: Bool,
        _ navigationLosesFrameSpecificStorageAccess: Bool
    ) -> WebCore.ThirdPartyCookieBlockingDecision {
        if shouldRelaxThirdPartyCookieBlocking == .Yes {
            return .None
        }

        if !m_isTrackingPreventionEnabled {
            return .None
        }

        if !firstPartyForCookies.isValid() {
            return .All
        }

        let firstPartyDomain = WebCore.RegistrableDomain(firstPartyForCookies)
        if firstPartyDomain.isEmpty() {
            return .None
        }

        if !resource.isValid() {
            return .All
        }

        let resourceDomain = WebCore.RegistrableDomain(resource)
        if resourceDomain.isEmpty() {
            return .None
        }

        if firstPartyDomain == resourceDomain {
            return .None
        }

        // A navigation that loses its frame-specific storage access grant must not attach first-party
        // cookies to its network request.
        let grantFrameID = navigationLosesFrameSpecificStorageAccess ? WebKit.OptionalFrameIdentifier() : frameID
        if hasStorageAccess(resourceDomain, firstPartyDomain, grantFrameID, webPageProxyID) && !isInitiatedByWorker {
            return .None
        }

        #if ENABLE_OPT_IN_PARTITIONED_COOKIES
        let isOptInCookiePartitioningEnabled = isOptInCookiePartitioningEnabled()
        func decideThirdPartyCookieBlocking(_ shouldAllowUnpartitionedCookies: Bool) -> WebCore.ThirdPartyCookieBlockingDecision {
            if shouldAllowUnpartitionedCookies {
                return .None
            }
            return isOptInCookiePartitioningEnabled ? .AllExceptPartitioned : .All
        }
        #else
        func decideThirdPartyCookieBlocking(_ shouldAllowUnpartitionedCookies: Bool) -> WebCore.ThirdPartyCookieBlockingDecision {
            shouldAllowUnpartitionedCookies ? .None : .All
        }
        #endif

        switch m_thirdPartyCookieBlockingMode {
        case .All:
            return .All
        case .AllExceptBetweenAppBoundDomains:
            return decideThirdPartyCookieBlocking(shouldExemptDomainPairFromThirdPartyCookieBlocking(firstPartyDomain, resourceDomain))
        case .AllExceptManagedDomains:
            return m_managedDomains.contains(firstPartyDomain) ? .None : .All
        #if ENABLE_OPT_IN_PARTITIONED_COOKIES
        case .AllExceptPartitioned:
            return isOptInCookiePartitioningEnabled && isKnownCrossSiteTracker == .No ? .AllExceptPartitioned : .All
        #endif
        case .AllOnSitesWithoutUserInteraction:
            if !hasHadUserInteractionAsFirstParty(firstPartyDomain) {
                return decideThirdPartyCookieBlocking(false)
            }
            return decideThirdPartyCookieBlocking(!shouldBlockThirdPartyCookies(resourceDomain))
        case .OnlyAccordingToPerDomainPolicy:
            return decideThirdPartyCookieBlocking(!shouldBlockThirdPartyCookies(resourceDomain))
        @unknown default:
            assertionFailure()
            return .None
        }
    }

    @cxx
    @implementation
    func hasStorageAccess(
        _ resourceDomain: WebCore.RegistrableDomain,
        _ firstPartyDomain: WebCore.RegistrableDomain,
        _ frameID: WebKit.OptionalFrameIdentifier,
        _ webPageProxyID: WebKit.OptionalWebPageProxyIdentifier
    ) -> Bool {
        guard let webPageProxyID = webPageProxyID.value else {
            return false
        }

        if let frameID = frameID.value, frameHasGrantedStorageAccess(webPageProxyID, frameID, resourceDomain) {
            return true
        }

        if !firstPartyDomain.isEmpty() {
            if pageHasGrantedStorageAccess(webPageProxyID, firstPartyDomain, resourceDomain) {
                return true
            }

            if pairHasGrantedCrossPageStorageAccess(firstPartyDomain, resourceDomain) {
                return true
            }
        }

        return false
    }

    @cxx
    @implementation
    func grantStorageAccess(
        _ resourceDomain: WebCore.RegistrableDomain,
        _ firstPartyDomain: WebCore.RegistrableDomain,
        _ frameID: WebKit.OptionalFrameIdentifier,
        _ webPageProxyID: WebKit.WebPageProxyIdentifier
    ) {
        if WebCore.loginDomainMatchesRequestingDomain(firstPartyDomain, resourceDomain) {
            grantCrossPageStorageAccess(firstPartyDomain, resourceDomain)
            return
        }

        guard let frameID = frameID.value else {
            if firstPartyDomain.isEmpty() {
                return
            }
            setPageGrantedStorageAccess(webPageProxyID, firstPartyDomain, resourceDomain)
            return
        }

        setFrameGrantedStorageAccess(webPageProxyID, frameID, resourceDomain)
    }

    @cxx
    @implementation
    func setTrackingPreventionDebugLoggingEnabled(_ enabled: Bool) {
        m_isTrackingPreventionDebugLoggingEnabled = enabled
    }

    @cxx
    @implementation
    func shouldBlockThirdPartyCookies(_ registrableDomain: WebCore.RegistrableDomain) -> Bool {
        if !m_isTrackingPreventionEnabled || registrableDomain.isEmpty() {
            return false
        }

        assert(
            !(m_registrableDomainsToBlockAndDeleteCookiesFor.contains(registrableDomain)
                && m_registrableDomainsToBlockButKeepCookiesFor.contains(registrableDomain))
        )

        return m_registrableDomainsToBlockAndDeleteCookiesFor.contains(registrableDomain)
            || m_registrableDomainsToBlockButKeepCookiesFor.contains(registrableDomain)
    }

    @cxx
    @implementation
    func shouldBlockThirdPartyCookiesButKeepFirstPartyCookiesFor(_ registrableDomain: WebCore.RegistrableDomain) -> Bool {
        if !m_isTrackingPreventionEnabled || registrableDomain.isEmpty() {
            return false
        }

        assert(
            !(m_registrableDomainsToBlockAndDeleteCookiesFor.contains(registrableDomain)
                && m_registrableDomainsToBlockButKeepCookiesFor.contains(registrableDomain))
        )

        return m_registrableDomainsToBlockButKeepCookiesFor.contains(registrableDomain)
    }

    @cxx
    @implementation
    func hasHadUserInteractionAsFirstParty(_ registrableDomain: WebCore.RegistrableDomain) -> Bool {
        if registrableDomain.isEmpty() {
            return false
        }

        return m_registrableDomainsWithUserInteractionAsFirstParty.contains(registrableDomain)
    }

    @cxx
    @implementation
    func shouldExemptDomainPairFromThirdPartyCookieBlocking(
        _ topFrameDomain: WebCore.RegistrableDomain,
        _ resourceDomain: WebCore.RegistrableDomain
    ) -> Bool {
        assert(!(topFrameDomain == resourceDomain))
        if topFrameDomain.isEmpty() || resourceDomain.isEmpty() {
            return false
        }

        return topFrameDomain == resourceDomain
            || (m_appBoundDomains.contains(topFrameDomain) && m_appBoundDomains.contains(resourceDomain))
    }

    @cxx
    @implementation
    func grantCrossPageStorageAccess(_ topFrameDomain: WebCore.RegistrableDomain, _ resourceDomain: WebCore.RegistrableDomain) {
        addPairGrantedCrossPageStorageAccess(topFrameDomain, resourceDomain)

        // Some sites have quirks where multiple login domains require storage access.
        if let additionalLoginDomain = WebCore.findAdditionalLoginDomain(topFrameDomain, resourceDomain).value {
            addPairGrantedCrossPageStorageAccess(topFrameDomain, additionalLoginDomain)
        }
    }

    @cxx
    @implementation
    func removeStorageAccessForFrame(_ frameID: WebCore.FrameIdentifier, _ webPageProxyID: WebKit.WebPageProxyIdentifier) {
        if !hasFramesGrantedStorageAccess(webPageProxyID) {
            return
        }

        removeFrameGrantedStorageAccess(webPageProxyID, frameID)
    }

    @cxx
    @implementation
    func didCommitMainFrameNavigation(
        _ webPageProxyID: WebKit.WebPageProxyIdentifier,
        _ committedDomain: WebCore.RegistrableDomain,
        _ previouslyCommittedDomain: WebCore.RegistrableDomain,
        _ restoredFromBackForwardCache: WebCore.RestoredFromBackForwardCache
    ) {
        // A back/forward cache restore brings the previous document and its whole frame tree back to
        // life, so the state below still belongs to a live page and none of this teardown applies.
        if restoredFromBackForwardCache == .Yes {
            return
        }

        removeFramesGrantedStorageAccess(webPageProxyID)

        if committedDomain.isEmpty() {
            return
        }

        if !(committedDomain == previouslyCommittedDomain) {
            removePageLevelStorageAccessForTopFrameDomain(webPageProxyID, committedDomain)
        }

        if m_navigatedToWithLinkDecorationByPrevalentResource.contains(webPageProxyID)
            && !(m_navigatedToWithLinkDecorationByPrevalentResource.get(webPageProxyID) == committedDomain)
        {
            removeNavigatedToWithLinkDecorationByPrevalentResource(webPageProxyID)
        }
    }

    @cxx
    @implementation
    func removePageLevelStorageAccessForTopFrameDomain(
        _ webPageProxyID: WebKit.WebPageProxyIdentifier,
        _ topFrameDomain: WebCore.RegistrableDomain
    ) {
        if !hasPagesGrantedStorageAccess(webPageProxyID) {
            return
        }

        removePageGrantedStorageAccess(webPageProxyID, topFrameDomain)
        if pageGrantedStorageAccessIsEmpty(webPageProxyID) {
            removePagesGrantedStorageAccess(webPageProxyID)
        }
    }

    @cxx
    @implementation
    func clearPageSpecificDataForResourceLoadStatistics(_ webPageProxyID: WebKit.WebPageProxyIdentifier) {
        removePagesGrantedStorageAccess(webPageProxyID)
        removeFramesGrantedStorageAccess(webPageProxyID)
        if !m_navigationWithLinkDecorationTestMode {
            removeNavigatedToWithLinkDecorationByPrevalentResource(webPageProxyID)
        }
    }

    @cxx
    @implementation
    func removeAllStorageAccess() {
        m_pagesGrantedStorageAccess = .init()
        m_framesGrantedStorageAccess = .init()
        m_pairsGrantedCrossPageStorageAccess = .init()
    }

    @cxx
    @implementation
    func resetCacheMaxAgeCapForPrevalentResources() {
        m_cacheMaxAgeCapForPrevalentResources = .init()
    }

    @cxx
    @implementation
    func didCommitCrossSiteLoadWithDataTransferFromPrevalentResource(
        _ toDomain: WebCore.RegistrableDomain,
        _ webPageProxyID: WebKit.WebPageProxyIdentifier
    ) {
        setNavigatedToWithLinkDecorationByPrevalentResource(webPageProxyID, toDomain)
    }

    @cxx
    @implementation
    func resetCrossSiteLoadsWithLinkDecorationForTesting() {
        m_navigatedToWithLinkDecorationByPrevalentResource = .init()
        m_navigationWithLinkDecorationTestMode = true
    }

    @cxx
    @implementation
    func setThirdPartyCookieBlockingMode(_ blockingMode: WebCore.ThirdPartyCookieBlockingMode) {
        m_thirdPartyCookieBlockingMode = blockingMode
    }

    @cxx
    @implementation
    func shouldBlockCookies(
        _ firstPartyForCookies: WTF.URL,
        _ resource: WTF.URL,
        _ frameID: WebKit.OptionalFrameIdentifier,
        _ webPageProxyID: WebKit.OptionalWebPageProxyIdentifier,
        _ shouldRelaxThirdPartyCookieBlocking: WebCore.ShouldRelaxThirdPartyCookieBlocking,
        _ isKnownCrossSiteTracker: WebCore.IsKnownCrossSiteTracker
    ) -> Bool {
        Self.shouldBlockCookies(
            thirdPartyCookieBlockingDecisionForRequest(
                firstPartyForCookies,
                resource,
                frameID,
                webPageProxyID,
                shouldRelaxThirdPartyCookieBlocking,
                isKnownCrossSiteTracker,
                false,
                false
            )
        )
    }

    @cxx
    @implementation
    static func shouldBlockCookies(_ thirdPartyCookieBlockingDecision: WebCore.ThirdPartyCookieBlockingDecision) -> Bool {
        thirdPartyCookieBlockingDecision == .All
    }

    @cxx
    @implementation
    func cookiesEnabled(
        _ firstParty: WTF.URL,
        _ url: WTF.URL,
        _ frameID: WebKit.OptionalFrameIdentifier,
        _ webPageProxyID: WebKit.OptionalWebPageProxyIdentifier,
        _ shouldRelaxThirdPartyCookieBlocking: WebCore.ShouldRelaxThirdPartyCookieBlocking,
        _ isKnownCrossSiteTracker: WebCore.IsKnownCrossSiteTracker
    ) -> Bool {
        thirdPartyCookieBlockingDecisionForRequest(
            firstParty,
            url,
            frameID,
            webPageProxyID,
            shouldRelaxThirdPartyCookieBlocking,
            isKnownCrossSiteTracker,
            false,
            false
        ) != .All
    }

    @cxx
    @implementation
    func setAgeCapForClientSideCookies(_ seconds: WebKit.OptionalSeconds) {
        m_ageCapForClientSideCookies = seconds
        if let value = seconds.value {
            m_ageCapForClientSideCookiesShort = WebKit.OptionalSeconds(WTF.Seconds(value.seconds() / 7.0))
        } else {
            m_ageCapForClientSideCookiesShort = seconds
        }
        m_ageCapForClientSideCookiesForScriptTrackingPrivacy = seconds
        #if ENABLE_JS_COOKIE_CHECKING
        m_ageCapForClientSideCookiesForLinkDecorationTargetPage = seconds
        #endif
    }

    @cxx
    @implementation
    func setPrevalentDomainsToBlockAndDeleteCookiesFor(_ domains: WebKit.RegistrableDomainVector) {
        var domainSet = WebKit.RegistrableDomainHashSet()
        for index in 0..<domains.size() {
            domainSet.addVoid(domains[index])
        }
        m_registrableDomainsToBlockAndDeleteCookiesFor = consume domainSet
        if m_thirdPartyCookieBlockingMode == .OnlyAccordingToPerDomainPolicy {
            cookieEnabledStateMayHaveChanged()
        }
    }

    @cxx
    @implementation
    func setPrevalentDomainsToBlockButKeepCookiesFor(_ domains: WebKit.RegistrableDomainVector) {
        var domainSet = WebKit.RegistrableDomainHashSet()
        for index in 0..<domains.size() {
            domainSet.addVoid(domains[index])
        }
        m_registrableDomainsToBlockButKeepCookiesFor = consume domainSet
        if m_thirdPartyCookieBlockingMode == .OnlyAccordingToPerDomainPolicy {
            cookieEnabledStateMayHaveChanged()
        }
    }

    @cxx
    @implementation
    func setDomainsWithUserInteractionAsFirstParty(_ domains: WebKit.RegistrableDomainVector) {
        var domainSet = WebKit.RegistrableDomainHashSet()
        for index in 0..<domains.size() {
            domainSet.addVoid(domains[index])
        }
        m_registrableDomainsWithUserInteractionAsFirstParty = consume domainSet
        if m_thirdPartyCookieBlockingMode == .AllOnSitesWithoutUserInteraction {
            cookieEnabledStateMayHaveChanged()
        }
    }

    @cxx
    @implementation
    func resetManagedDomains() {
        m_managedDomains = .init()
        if m_thirdPartyCookieBlockingMode == .AllExceptManagedDomains {
            cookieEnabledStateMayHaveChanged()
        }
    }

    /// Every frame grant's domain string, pages and frames in the map's iteration order, each a WTF::String copy.
    @cxx
    @implementation
    func getAllStorageAccessEntries() -> WebKit.StringVector {
        var entries = WebKit.StringVector()
        for domain in frameStorageAccessDomainsForSwift() {
            entries.append(consuming: registrableDomainWTFString(domain))
        }
        return entries
    }

    @cxx
    @implementation
    func setCacheMaxAgeCapForPrevalentResources(_ seconds: WTF.Seconds) {
        m_cacheMaxAgeCapForPrevalentResources = WebKit.OptionalSeconds(seconds)
    }

    @cxx
    @implementation
    func clientSideCookieCap(
        _ firstParty: WebCore.RegistrableDomain,
        _ requiresScriptTrackingPrivacy: WebCore.RequiresScriptTrackingPrivacy,
        _ webPageProxyID: WebKit.OptionalWebPageProxyIdentifier
    ) -> WebKit.OptionalSeconds {
        if requiresScriptTrackingPrivacy == .Yes {
            return m_ageCapForClientSideCookiesForScriptTrackingPrivacy
        }

        #if ENABLE_JS_COOKIE_CHECKING
        guard let webPageProxyID = webPageProxyID.value else {
            return WebKit.OptionalSeconds()
        }

        // HashMap::get copies the domain; contains first, as get on a missing key gives an empty one.
        if m_navigatedToWithLinkDecorationByPrevalentResource.contains(webPageProxyID)
            && m_navigatedToWithLinkDecorationByPrevalentResource.get(webPageProxyID) == firstParty
        {
            return m_ageCapForClientSideCookiesForLinkDecorationTargetPage
        }

        return WebKit.OptionalSeconds()
        #else
        guard let webPageProxyID = webPageProxyID.value,
            m_ageCapForClientSideCookies.value != nil,
            !m_navigatedToWithLinkDecorationByPrevalentResource.isEmpty()
        else {
            return m_ageCapForClientSideCookies
        }

        if !m_navigatedToWithLinkDecorationByPrevalentResource.contains(webPageProxyID) {
            return m_ageCapForClientSideCookies
        }

        if m_navigatedToWithLinkDecorationByPrevalentResource.get(webPageProxyID) == firstParty {
            return m_ageCapForClientSideCookiesShort
        }

        return m_ageCapForClientSideCookies
        #endif
    }
}
