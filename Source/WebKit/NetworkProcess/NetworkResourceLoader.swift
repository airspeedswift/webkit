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
// THIS SOFTWARE IS PROVIDED BY APPLE INC. AND ITS CONTRIBUTORS ``AS IS''
// AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO,
// THE IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR
// PURPOSE ARE DISCLAIMED. IN NO EVENT SHALL APPLE INC. OR ITS CONTRIBUTORS
// BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR
// CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF
// SUBSTITUTE GOODS OR SERVICES; LOSS OF USE, DATA, OR PROFITS; OR BUSINESS
// INTERRUPTION) HOWEVER CAUSED AND ON ANY THEORY OF LIABILITY, WHETHER IN
// CONTRACT, STRICT LIABILITY, OR TORT (INCLUDING NEGLIGENCE OR OTHERWISE)
// ARISING IN ANY WAY OUT OF THE USE OF THIS SOFTWARE, EVEN IF ADVISED OF
// THE POSSIBILITY OF SUCH DAMAGE.

import WebKit_Internal

/// A resource load's own state and decisions.
///
/// Its C++ entry, `NetworkResourceLoader`, is the network load's client and the web process's message receiver: it
/// keeps the objects only C++ holds, calls these with values, and applies what they return.
@_expose(Cxx)
final class NetworkResourceLoaderImpl {
    // The cache entries the load holds: one that a validation request is for, one whose redirect the network checks
    // again at the prevalent resource age cap, and one waiting for the web process's ContinueDidReceiveResponse.
    // Released with this state, which the loader's C++ destroys among its members, after its destructor's body has
    // answered the waiting response handlers.
    private var cacheEntryForValidation: NetworkCacheEntry?
    private var cacheEntryForMaxAgeCapValidation: (entry: NetworkCacheEntry, cache: NetworkDiskCache)?
    var cacheEntryWaitingForContinueDidReceiveResponse: NetworkCacheEntry?

    /// The state before the load starts.
    init() {}

    // The compression dictionary the network layer may have decoded a response with.
    // https://fetch.spec.whatwg.org/#http-network-compression-dictionary-fetch step 14-15.
    // To be added with https://github.com/whatwg/fetch/pull/1854
    static func isCompressionDictionaryEncoded(_ contentEncoding: borrowing WTF.String) -> Bool {
        if contentEncoding.is8Bit() {
            let characters: Span<UInt8> = WebKit.NetworkCache.latin1Bytes(contentEncoding)
            return isCompressionDictionaryEncoded(characters)
        }
        let characters: Span<UInt16> = contentEncoding.checkedSpan16()
        return isCompressionDictionaryEncoded(characters)
    }

    // Whether a coding of the comma-separated list, trimmed of ASCII whitespace, is `dcb` or `dcz` in any case.
    private static func isCompressionDictionaryEncoded<CodeUnit: FixedWidthInteger & UnsignedInteger>(
        _ characters: Span<CodeUnit>
    ) -> Bool {
        var codingStart = 0
        while codingStart < characters.count {
            var codingEnd = codingStart
            while codingEnd < characters.count && characters[codingEnd] != 0x2C {
                codingEnd += 1
            }

            var start = codingStart
            var end = codingEnd
            while start < end && isASCIIWhitespace(characters[start]) {
                start += 1
            }
            while end > start && isASCIIWhitespace(characters[end - 1]) {
                end -= 1
            }
            if end - start == 3 && characters[start] | 0x20 == 0x64 && characters[start + 1] | 0x20 == 0x63 {
                let last = characters[start + 2] | 0x20
                if last == 0x62 || last == 0x7A {
                    return true
                }
            }

            codingStart = codingEnd + 1
        }
        return false
    }

    // WTF's `isASCIIWhitespace`: space, tab, line feed, form feed and carriage return.
    private static func isASCIIWhitespace<CodeUnit: FixedWidthInteger & UnsignedInteger>(_ character: CodeUnit) -> Bool {
        character == 0x20 || character == 0x09 || character == 0x0A || character == 0x0C || character == 0x0D
    }

    /// The metrics sent with a navigation's response, which carry the load's `redirectCount`; nil for other loads.
    static func responseMetrics(
        _ response: borrowing WebCore.ResourceResponse,
        _ isNavigation: Bool,
        _ redirectCount: UInt32
    ) -> WebKit.OptionalNetworkLoadMetrics {
        guard isNavigation else {
            return .init()
        }
        var networkLoadMetrics = Optional(fromCxx: response.deprecatedNetworkLoadMetricsCopy()) ?? WebCore.NetworkLoadMetrics()
        networkLoadMetrics.redirectCount = UInt16(truncatingIfNeeded: redirectCount)
        return .init(networkLoadMetrics)
    }

    // The browsing context group of a navigation response.
    /// The group a navigation response's document goes to, from the enforcement of the current Cross-Origin-Opener-Policy.
    static func browsingContextGroupSwitchDecision(
        _ needsBrowsingContextGroupSwitch: Bool,
        _ crossOriginOpenerPolicy: WebCore.CrossOriginOpenerPolicyValue
    ) -> WebCore.BrowsingContextGroupSwitchDecision {
        guard needsBrowsingContextGroupSwitch else {
            return .StayInGroup
        }
        return crossOriginOpenerPolicy == .SameOriginPlusCOEP ? .NewIsolatedGroup : .NewSharedGroup
    }

    // The cache entries. The loader's C++ keeps an entry here and takes it back to use it, so each entry has one owner.

    /// `NetworkResourceLoader::retrieveCacheEntryWithPrefetchedEntry`, for `loader`, the `cache` it loads with, and the
    /// parts of the entry a main frame load took from the prefetch cache, if `hasPrefetchedEntry`: see
    /// `NetworkResourceLoader.retrieveCacheEntry(_:_:_:_:)`.
    func retrieveCacheEntry(
        _ loader: WebKit.NetworkResourceLoader,
        _ cache: NetworkDiskCache,
        _ request: consuming WebCore.ResourceRequest,
        _ hasPrefetchedEntry: Bool,
        _ prefetchedResponse: WebCore.ResourceResponse,
        _ prefetchedPrivateRelayed: WebKit.PrivateRelayed,
        _ prefetchedBuffer: WebKit.NetworkCache.FragmentedBufferPtr,
        _ prefetchedRedirectRequest: WebCore.ResourceRequest
    ) {
        let prefetchedEntry =
            hasPrefetchedEntry
            ? NetworkResourceLoaderPrefetchedEntry(
                response: prefetchedResponse,
                privateRelayed: prefetchedPrivateRelayed,
                buffer: prefetchedBuffer,
                redirectRequest: prefetchedRedirectRequest
            ) : nil
        loader.retrieveCacheEntry(request, prefetchedEntry, cache, self)
    }

    /// Whether the loader holds an entry for its validation request.
    var hasCacheEntryForValidation: Bool {
        cacheEntryForValidation != nil
    }

    /// Keeps the entry the loader's validation request is for.
    func setCacheEntryForValidation(_ entry: NetworkCacheEntry) {
        cacheEntryForValidation = entry
    }

    /// The entry for the validation request, which the caller takes.
    func takeCacheEntryForValidation() -> NetworkCacheEntry? {
        defer { cacheEntryForValidation = nil }
        return cacheEntryForValidation
    }

    /// Answers the validation request of `loader`, if it holds an entry for one, in the `cache` the entry came from.
    ///
    /// See `NetworkResourceLoader.didReceiveValidationResponse(_:_:_:)`.
    func didReceiveValidationResponse(_ loader: WebKit.NetworkResourceLoader, _ cache: NetworkDiskCache) {
        if let entry = takeCacheEntryForValidation() {
            loader.didReceiveValidationResponse(entry, cache, self)
        }
    }

    /// Whether the loader holds a redirect entry it checks again at the prevalent resource age cap.
    var hasCacheEntryForMaxAgeCapValidation: Bool {
        cacheEntryForMaxAgeCapValidation != nil
    }

    /// Keeps the redirect entry the loader checks again at the prevalent resource age cap, and the cache it came from.
    func setCacheEntryForMaxAgeCapValidation(_ entry: NetworkCacheEntry, _ cache: NetworkDiskCache) {
        cacheEntryForMaxAgeCapValidation = (entry, cache)
    }

    /// `NetworkResourceLoader::validateCacheEntryForMaxAgeCapValidation`: the max age cap to store a redirect of the
    /// load in `sessionID` with.
    ///
    /// Removes the redirect entry checked again at the prevalent resource age cap from its cache, if the loader holds
    /// one. The cap is none when that entry's Location is the new redirect response's, and else the storage session's.
    ///
    /// C++ cannot call an actor-isolated function, and Swift's `retrieveCacheEntry` is not isolated either, so this one
    /// checks it is on the main actor. The loader is main run loop only (`startRequest` asserts it), so it is.
    func validateCacheEntryForMaxAgeCapValidation(
        _ sessionID: PAL.SessionID,
        _ request: borrowing WebCore.ResourceRequest,
        _ redirectResponse: borrowing WebCore.ResourceResponse
    ) -> WebKit.NetworkCache.OptionalSeconds {
        var maxAgeCap = WebKit.NetworkCache.OptionalSeconds()
        MainActor.assumeIsolated {
            maxAgeCap = validateCacheEntryForMaxAgeCapValidationOnMainActor(sessionID, request, redirectResponse)
        }
        return maxAgeCap
    }

    @MainActor
    private func validateCacheEntryForMaxAgeCapValidationOnMainActor(
        _ sessionID: PAL.SessionID,
        _ request: borrowing WebCore.ResourceRequest,
        _ redirectResponse: borrowing WebCore.ResourceResponse
    ) -> WebKit.NetworkCache.OptionalSeconds {
        var existingCacheEntryMatchesNewResponse = false
        if let held = cacheEntryForMaxAgeCapValidation {
            cacheEntryForMaxAgeCapValidation = nil
            // Values, not `&&` or the response in `assert`: an autoclosure cannot capture the borrowed response.
            let isFromNetwork = redirectResponse.source() == .Network
            let isRedirection = redirectResponse.isRedirection()
            assert(isFromNetwork)
            assert(isRedirection)
            if redirectResponse.httpHeaderField(.Location) == held.entry.response().httpHeaderField(.Location) {
                existingCacheEntryMatchesNewResponse = true
            }

            held.cache.removeKey(held.entry.key())
        }

        guard !existingCacheEntryMatchesNewResponse,
            let networkStorageSession = WebKit.NetworkProcess.singleton().protectedStorageSession(sessionID).get()
        else {
            return .init()
        }
        return networkStorageSession.maxAgeCacheCap(
            request,
            WebKit.NetworkSession.isRequestToKnownCrossSiteTracker(request)
        )
    }

    /// Whether the loader holds an entry waiting for ContinueDidReceiveResponse.
    var hasCacheEntryWaitingForContinueDidReceiveResponse: Bool {
        cacheEntryWaitingForContinueDidReceiveResponse != nil
    }

    /// Keeps the entry whose response waits for ContinueDidReceiveResponse.
    func setCacheEntryWaitingForContinueDidReceiveResponse(_ entry: NetworkCacheEntry) {
        cacheEntryWaitingForContinueDidReceiveResponse = entry
    }

    /// The entry waiting for ContinueDidReceiveResponse, which the caller takes.
    func takeCacheEntryWaitingForContinueDidReceiveResponse() -> NetworkCacheEntry? {
        defer { cacheEntryWaitingForContinueDidReceiveResponse = nil }
        return cacheEntryWaitingForContinueDidReceiveResponse
    }

    /// `NetworkResourceLoader::continueDidReceiveResponse`, for `loader`: see
    /// `NetworkResourceLoader.continueDidReceiveResponse(_:)`.
    func continueDidReceiveResponse(_ loader: WebKit.NetworkResourceLoader) {
        loader.continueDidReceiveResponse(self)
    }

    /// `NetworkResourceLoader::didRetrieveCacheEntry`, for `loader`: see
    /// `NetworkResourceLoader.didRetrieveCacheEntry(_:_:)`.
    func didRetrieveCacheEntry(_ loader: WebKit.NetworkResourceLoader, _ entry: NetworkCacheEntry) {
        loader.didRetrieveCacheEntry(entry, self)
    }
}

// The checks of a main resource's response against the frames that embed it.
extension WebKit.NetworkResourceLoader {
    /// Whether the response's frame-ancestors, the parent's embedder policy or the response's X-Frame-Options interrupt
    /// the load.
    ///
    /// `NetworkResourceLoader::shouldInterruptLoadForCSPFrameAncestorsOrXFrameOptions`, which only Swift calls. The web
    /// process's preference can ignore all three.
    func shouldInterruptLoadForCSPFrameAncestorsOrXFrameOptions(_ response: borrowing WebCore.ResourceResponse) -> Bool {
        assert(isMainResource())
        let connection = webProcessConnection
        guard !connection.sharedPreferencesForWebProcessCopy.ignoreIframeEmbeddingProtectionsEnabled else {
            return false
        }

        let policy = frameAncestorsPolicy(response)
        guard !policy.isPreviewed else {
            return false
        }
        guard policy.allowsFrameAncestors else {
            return true
        }

        if shouldInterruptNavigationForCrossOriginEmbedderPolicy(response, connection.credentiallessSupport()) {
            return true
        }

        guard !policy.overridesXFrameOptions else {
            return false
        }
        let xFrameOptions = response.httpHeaderField(.XFrameOptions)
        let url = response.urlCopy()
        guard !xFrameOptions.isNull(), shouldInterruptLoadForXFrameOptions(xFrameOptions, url) else {
            return false
        }
        sendConsoleMessage(
            .Security,
            .Error,
            WTF.String(
                "Refused to display '\(url.stringCenterEllipsizedToLength().description)' in a frame because it set 'X-Frame-Options' to '\(xFrameOptions.description)'."
            )
        )
        return true
    }

    /// `NetworkResourceLoader::shouldInterruptNavigationForCrossOriginEmbedderPolicy`.
    // https://html.spec.whatwg.org/multipage/origin.html#check-a-navigation-response's-adherence-to-its-embedder-policy
    func shouldInterruptNavigationForCrossOriginEmbedderPolicy(
        _ response: borrowing WebCore.ResourceResponse,
        _ credentiallessSupport: WebCore.CredentiallessSupport
    ) -> Bool {
        assert(isMainResource())
        let parentPolicy = m_parameters.parentCrossOriginEmbedderPolicy
        let enforces = WebCore.isCompatibleWithCrossOriginIsolation(parentPolicy.value)
        let reportsOnly = WebCore.isCompatibleWithCrossOriginIsolation(parentPolicy.reportOnlyValue)
        guard enforces || reportsOnly else {
            return false
        }
        let url = response.urlCopy()
        // A parent can only have an embedder policy in a secure context, so only the response URL matters.
        let isSecureContext: WebCore.IsSecureContext = Self.isPotentiallyTrustworthy(url) ? .Yes : .No
        let responseCOEP = Self.obtainCrossOriginEmbedderPolicy(response, isSecureContext, credentiallessSupport)
        if WebCore.isCompatibleWithCrossOriginIsolation(responseCOEP.value) {
            return false
        }
        let parentFrameURL = m_parameters.parentFrameURL
        let embedderURL = parentFrameURL.isValid() ? parentFrameURL : WTF.aboutBlankURLCopy()
        if reportsOnly {
            reportCOEPInheritenceViolation(
                embedderURL,
                parentPolicy.reportOnlyReportingEndpoint,
                .Reporting,
                WTF.String("navigation")
            )
        }
        guard enforces else {
            return false
        }
        sendConsoleMessage(
            .Security,
            .Error,
            WTF.String(
                "Refused to display '\(url.stringCenterEllipsizedToLength().description)' in a frame because of Cross-Origin-Embedder-Policy."
            )
        )
        reportCOEPInheritenceViolation(
            embedderURL,
            parentPolicy.reportingEndpoint,
            .Enforce,
            WTF.String("navigation")
        )
        return true
    }

    /// `NetworkResourceLoader::shouldInterruptLoadForXFrameOptions`.
    private func shouldInterruptLoadForXFrameOptions(_ xFrameOptions: WTF.String, _ url: WTF.URL) -> Bool {
        if isMainFrameLoad() {
            return false
        }

        switch Self.parseXFrameOptionsHeader(xFrameOptions) {
        case .None, .AllowAll:
            return false
        case .Deny:
            return true
        case .SameOrigin:
            let originReference = WebCore.SecurityOrigin.create(url)
            let origin = originReference.get()
            let ancestorCount = m_parameters.frameAncestorOrigins.size()
            // The C++ read the top frame's origin, the last ancestor, before the loop that checks it again.
            for index in 0..<ancestorCount where !origin.isSameSchemeHostPort(m_parameters.frameAncestorOriginAt(index).get()) {
                return true
            }
            return false
        case .Conflict:
            sendConsoleMessage(
                .Security,
                .Error,
                WTF.String(
                    "Multiple 'X-Frame-Options' headers with conflicting values ('\(xFrameOptions.description)') encountered when loading '\(url.stringCenterEllipsizedToLength().description)'. Falling back to 'DENY'."
                )
            )
            return true
        case .Invalid:
            sendConsoleMessage(
                .Security,
                .Error,
                WTF.String(
                    "Invalid 'X-Frame-Options' header encountered when loading '\(url.stringCenterEllipsizedToLength().description)': '\(xFrameOptions.description)' is not a recognized directive. The header will be ignored."
                )
            )
            return false
        @unknown default:
            assertionFailure("An X-Frame-Options disposition this does not know")
            return false
        }
    }
}

// The members that check a response, which C++ declares (NetworkResourceLoader.h).
extension WebKit.NetworkResourceLoader {
    /// `NetworkResourceLoader::resourceLoadInfo`.
    @cxx
    @implementation
    func resourceLoadInfo() -> WebKit.ResourceLoadInfo {
        let documentID =
            Bool(fromCxx: m_parameters.options.resultingClientIdentifier)
            ? m_parameters.options.resultingClientIdentifier : m_parameters.options.clientIdentifier
        return WebKit.ResourceLoadInfo(
            resourceLoadID: m_resourceLoadID,
            frameID: WebKit.NetworkLoaderOptionalFrameIdentifier(m_parameters.webFrameID),
            parentFrameID: m_parameters.parentFrameID,
            documentID: documentID,
            originalURL: m_parameters.request.urlCopy(),
            originalHTTPMethod: m_parameters.request.httpMethodCopy(),
            eventTimestamp: WTF.WallTime.now(),
            loadedFromCache: m_response.source().isCache,
            type: .init(
                requester: m_parameters.request.requester(),
                destination: m_parameters.options.destination
            ),
            parentFrameIsMainFrame: false
        )
    }

    /// `NetworkResourceLoader::doCrossOriginEmbedderPolicyHandlingOfNavigationResponse`, which only Swift calls.
    func doCrossOriginEmbedderPolicyHandlingOfNavigationResponse(
        _ response: borrowing WebCore.ResourceResponse
    ) -> WebKit.OptionalResourceError {
        guard isMainResource(),
            shouldInterruptNavigationForCrossOriginEmbedderPolicy(response, webProcessConnection.credentiallessSupport())
        else {
            return .init()
        }
        return .init(Self.webKitInternalAccessControlError(response.urlCopy(), "Navigation was blocked by Cross-Origin-Embedder-Policy"))
    }

    /// `NetworkResourceLoader::recordLocalNetworkAccessFrame`, for the loader's own response, which C++ calls when
    /// the load moves to a new web process.
    @cxx
    @implementation
    func recordLocalNetworkAccessFrame(_ connection: WebKit.NetworkConnectionToWebProcess) {
        recordLocalNetworkAccessFrame(connection, m_response)
    }

    /// Records the frame of the load's `response` for `connection`, if the connection asks for it.
    func recordLocalNetworkAccessFrame(
        _ connection: WebKit.NetworkConnectionToWebProcess,
        _ response: borrowing WebCore.ResourceResponse
    ) {
        let url = response.urlCopy()
        guard isMainResource(), connection.localNetworkAccessEnabled(), url.protocolIsInHTTPFamily() || url.protocolIsFile()
        else {
            return
        }

        var record = WebKit.NetworkConnectionToWebProcess.LocalNetworkAccessFrameRecord()
        record.addressSpace = response.ipAddressSpace()
        record.origin = WebCore.SecurityOriginData.fromURL(url)
        connection.recordLocalNetworkAccessFrame(m_parameters.webFrameID, consuming: record)
    }

    /// Whether a navigation response's Document-Isolation-Policy may move its document to another process.
    func shouldConsiderProcessSwapForDocumentIsolationPolicy(_ response: borrowing WebCore.ResourceResponse) -> Bool {
        // Prefetches are navigation requests too, but are not the response of their navigation.
        guard Bool(fromCxx: m_parameters.navigationID), isMainResource() else {
            return false
        }

        let connection = webProcessConnection
        let preferences = connection.sharedPreferencesForWebProcessCopy
        guard preferences.documentIsolationPolicyEnabled, preferences.siteIsolationEnabled else {
            return false
        }

        // Every process of a cross-origin isolated browsing context group is already isolated.
        let crossOriginIsolation = connection.crossOriginIsolation()
        if crossOriginIsolation == .BrowsingContextGroup {
            return false
        }

        let url = response.urlCopy()
        guard url.protocolIsInHTTPFamilyOrBlob() else {
            return false
        }

        // These responses don't replace the document.
        let statusCode = response.httpStatusCode()
        if statusCode == WebCore.httpStatus204NoContent || statusCode == WebCore.httpStatus205ResetContent {
            return false
        }

        // This ignores the top-level creation URL, which the UI process takes into account when it decides.
        let isSecureContext: WebCore.IsSecureContext = Self.isPotentiallyTrustworthy(url) ? .Yes : .No
        let policy = WebCore.obtainDocumentIsolationPolicy(response, isSecureContext, connection.credentiallessSupport())
        let needsIsolation = policy.value != .None
        return needsIsolation != (crossOriginIsolation == .DocumentIsolationPolicy)
    }
}

extension WebCore.ResourceResponseSource {
    fileprivate var isCache: Bool {
        switch self {
        case .DiskCache, .DiskCacheAfterValidation, .MemoryCache, .MemoryCacheAfterValidation,
            .LegacyApplicationCachePlaceholder, .DOMCache:
            return true
        case .Unknown, .Network, .ServiceWorker, .InspectorOverride:
            return false
        @unknown default:
            return false
        }
    }
}

extension WebKit.ResourceLoadInfo.`Type` {
    fileprivate init(requester: WebCore.ResourceRequestRequester, destination: WebCore.FetchOptionsDestination) {
        switch requester {
        case .XHR:
            self = .XMLHTTPRequest
        case .Fetch:
            self = .Fetch
        case .Ping:
            self = .Ping
        case .Beacon:
            self = .Beacon
        default:
            self.init(destination: destination)
        }
    }

    private init(destination: WebCore.FetchOptionsDestination) {
        switch destination {
        case .EmptyString, .Audioworklet, .CompressionDictionary, .Paintworklet, .Serviceworker, .Sharedworker,
            .Speculationrules, .Worker:
            self = .Other
        case .Audio, .Environmentmap, .Model, .Track, .Video:
            self = .Media
        case .Document, .Iframe:
            self = .Document
        case .Json, .Text, .Script:
            self = .Script
        case .Embed, .Object:
            self = .Object
        case .Font:
            self = .Font
        case .Image:
            self = .Image
        case .Manifest:
            self = .ApplicationManifest
        case .Report:
            self = .CSPReport
        case .Style:
            self = .Stylesheet
        case .Xslt:
            self = .XSLT
        @unknown default:
            assertionFailure()
            self = .Other
        }
    }
}

// The members that answer the network load, which C++ declares (NetworkResourceLoader.h).
extension WebKit.NetworkResourceLoader {
    /// `NetworkResourceLoader::constructPreconnectRequest`, which reads the original request itself.
    @cxx
    @implementation
    func constructPreconnectRequest(_ url: WTF.URL) -> WebCore.ResourceRequest {
        var request = WebCore.ResourceRequest(consuming: url)

        // firstPartyForCookies and user agent are part of the HTTP socket pool keys in CFNetwork: rdar://59434166
        let firstPartyForCookies = m_parameters.request.firstPartyForCookiesCopy()
        if firstPartyForCookies.isValid() {
            request.setFirstPartyForCookies(firstPartyForCookies)
        }

        let userAgent = m_parameters.request.httpUserAgent()
        if !userAgent.isEmpty() {
            request.setHTTPUserAgent(userAgent)
        }

        return request
    }

    /// Cancels the network load, answers the redirect with a null request, and starts a load of `newRequest`, if any.
    func restartNetworkLoad(
        _ newRequest: WebCore.ResourceRequest,
        _ completionHandler: WebKit.RedirectCompletionHandlerArgument
    ) {
        WebKit.LogChannel.Network().releaseLog
            .log(
                "\(self.logPrefix, privacy: .public)restartNetworkLoad: (hasNetworkLoad=\(self.m_networkLoad.get() != nil))"
            )

        m_isWaitingContinueWillSendRequestForCachedRedirect = false

        if let networkLoad = m_networkLoad.get() {
            WebKit.LogChannel.Network().releaseLog
                .log(
                    "\(self.logPrefix, privacy: .public)restartNetworkLoad: Cancelling existing network load so we can restart the load."
                )
            networkLoad.cancel()
            networkLoad.clearClient()
            m_networkLoad = .init()
        }

        var reply = completionHandler.take()
        reply(consuming: WebCore.ResourceRequest())

        if !newRequest.isEmpty() {
            startNetworkLoad(consuming: newRequest, .No)
        }
    }

    /// `NetworkResourceLoader::didReceiveInformationalResponse`, given the response by value: only a 103 Early Hints
    /// response is handled.
    @cxx
    @implementation
    func didReceiveInformationalResponseWithResponse(_ response: WebCore.ResourceResponse) {
        if response.httpStatusCode() == WebCore.httpStatus103EarlyHints {
            handleEarlyHintsResponse(consuming: response)
        }
    }

    /// `NetworkResourceLoader::willSendServiceWorkerRedirectedRequest`.
    @cxx
    @implementation
    public func willSendServiceWorkerRedirectedRequest(
        _ request: WebCore.ResourceRequest,
        _ redirectRequest: WebCore.ResourceRequest,
        _ redirectResponse: WebCore.ResourceResponse
    ) {
        let ignoreRequest = WebKit.RedirectCompletionHandlerArgument(consuming: WebKit.RedirectCompletionHandler { _ in })
        willSendRedirectedRequestInternal(request, redirectRequest, redirectResponse, .Yes, ignoreRequest)
    }
}

// The members that end a load, which C++ declares (NetworkResourceLoader.h).
extension WebKit.NetworkResourceLoader {
    /// `NetworkResourceLoader::abort`.
    @cxx
    @implementation
    @MainActor
    public func abort() {
        let log = WebKit.LogChannel.Network().releaseLog
        log.log("\(self.logPrefix, privacy: .public)abort: (hasNetworkLoad=\(self.m_networkLoad.get() != nil))")
        assert(WTF.RunLoop.isMain())

        if m_parameters.options.keepAlive && m_response.isNull() && !m_isKeptAlive {
            m_isKeptAlive = true
            log.log("\(self.logPrefix, privacy: .public)abort: Keeping network load alive due to keepalive option")
            webProcessConnection.transferKeptAliveLoad(self)
            return
        }

        let fetchIdentifier = cancelServiceWorkerFetchTask()
        if fetchIdentifier != 0 {
            log.log(
                "\(self.logPrefix, privacy: .public)abort: Cancelling pending service worker fetch task (fetchIdentifier=\(fetchIdentifier))"
            )
        }

        if let networkLoad = m_networkLoad.get() {
            // We might already have used data from this incomplete load. Ensure older versions don't remain in the
            // cache after cancel.
            if !m_response.isNull() {
                let request = networkLoad.currentRequestCopy()
                if canUseCache(request) {
                    removeCachedRequest(request)
                }
            }
            log.log("\(self.logPrefix, privacy: .public)abort: Cancelling network load")
            networkLoad.cancel()
        }

        if isSynchronous() {
            failSynchronousRequest(WebCore.ResourceError(.Cancellation))
        }

        cleanup(.Cancel)
    }

    /// `NetworkResourceLoader::didFailLoading`, given the error by value.
    @cxx
    @implementation
    func didFailLoadingWithError(_ error: WebCore.ResourceError) {
        if deferFailureWhileProcessingResponse(error) {
            return
        }

        let wasServiceWorkerLoad = hasServiceWorkerFetchTask()
        let isTimeout = error.isTimeout()
        let isCancellation = error.isCancellation()
        let isAccessControl = error.isAccessControl()
        let errorCode = error.errorCode()
        WebKit.LogChannel.Network().releaseLog
            .error(
                "\(self.logPrefix, privacy: .public)didFailLoading: (wasServiceWorkerLoad=\(wasServiceWorkerLoad), isTimeout=\(isTimeout), isCancellation=\(isCancellation), isAccessControl=\(isAccessControl), errorCode=\(errorCode))"
            )

        if m_shouldCaptureExtraNetworkLoadMetrics {
            webProcessConnection.removeNetworkLoadInformation(coreIdentifier())
        }

        assert(!error.isNull())

        clearCacheEntryForValidation()

        if isSynchronous() {
            failSynchronousRequest(error)
        } else {
            if let connection = messageSenderConnection() {
                if wasServiceWorkerLoad {
                    Messages.WebResourceLoader.sendDidFailServiceWorkerLoad(connection, messageSenderDestinationID(), error)
                } else {
                    Messages.WebResourceLoader.sendDidFailResourceLoad(connection, messageSenderDestinationID(), error)
                }
            }
        }

        let parentConnection = WebKit.networkProcessParentConnection()
        if shouldSendResourceLoadMessages(), let connection = parentConnection.get() {
            // The network process's messages to the UI process have no destination (AuxiliaryProcess::messageSenderDestinationID).
            Messages.NetworkProcessProxy.sendResourceLoadDidCompleteWithError(
                connection,
                0,
                webPageProxyID(),
                resourceLoadInfo(),
                WebCore.ResourceResponse(),
                error
            )
        }
        reportBlockedKnownTrackerIfNeeded(error)
        cleanup(.Failure)
    }

    /// `NetworkResourceLoader::cleanup`.
    @cxx
    @implementation
    @MainActor
    func cleanup(_ result: WebKit.NetworkResourceLoadResult) {
        precondition(WTF.RunLoop.isMain())
        WebKit.LogChannel.Network().releaseLog.log("\(self.logPrefix, privacy: .public)cleanup: (result=\(result.rawValue))")

        m_isDone = true

        // Held to the end, as the C++ held it: the last call destroys the loader.
        let connection = webProcessConnection
        stopTrackingLoadActivity(result)

        stopBufferingTimer()

        invalidateSandboxExtensions()

        if let networkLoad = m_networkLoad.get() {
            m_networkLoad = .init()
            networkLoad.clearClient()
        }

        _ = cancelServiceWorkerFetchTask()

        // This will cause NetworkResourceLoader to be destroyed and therefore we do it last.
        connection.didCleanupResourceLoader(self)
    }

    /// `NetworkResourceLoader::didReceiveBuffer`.
    @cxx
    @implementation
    public func didReceiveBuffer(_ buffer: borrowing WebCore.FragmentedSharedBuffer) {
        if deferBufferWhileProcessingResponse(buffer) {
            return
        }

        if m_numBytesReceived == 0 {
            WebKit.LogChannel.Network().releaseLog.log("\(self.logPrefix, privacy: .public)didReceiveData: Started receiving data")
        }
        m_numBytesReceived += buffer.size()

        assert(!hasCacheEntryForValidation())

        if !m_bufferedDataForCache.isNull() {
            // Prevent memory growth in case of streaming data and limit size of entries in the cache.
            let maximumCacheBufferSize = cacheCapacity() / 8
            if m_bufferedDataForCache.size() + buffer.size() <= maximumCacheBufferSize {
                m_bufferedDataForCache.append(buffer)
            } else {
                m_bufferedDataForCache.reset()
            }
        }
        if isCrossOriginPrefetch() {
            return
        }

        if !m_bufferedData.isNull() {
            m_bufferedData.append(buffer)
            startBufferingTimerIfNeeded()
            return
        }
        sendBuffer(buffer)
    }
}

// The trigger data a redirect to a trigger-attribution path gives.
extension WebKit.NetworkResourceLoader {
    /// The redirect's trigger data, attributed to the request's first party.
    ///
    /// Adds a console message when the redirect is to a trigger-attribution path but is not accepted.
    func privateClickMeasurementAttributionTriggerData(
        _ request: borrowing WebCore.ResourceRequest,
        _ redirectRequest: borrowing WebCore.ResourceRequest
    ) -> WebCore.PrivateClickMeasurement.OptionalAttributionTriggerData {
        let result = WebCore.PrivateClickMeasurement.parseAttributionRequest(redirectRequest.urlCopy())
        guard result.has_value() else {
            let message = WebKit.expectedErrorOf(result) as WTF.String
            if !message.isEmpty() {
                addConsoleMessageWithMessage(.PrivateClickMeasurement, .Error, message)
            }
            return .init()
        }
        var attributionTriggerData = WebKit.expectedValueOf(result) as WebCore.PCM.AttributionTriggerData
        attributionTriggerData.destinationSite = .init(WebCore.RegistrableDomain(request.firstPartyForCookiesCopy()))
        return .init(attributionTriggerData)
    }
}

extension WebKit.NetworkResourceLoader {
    /// The buffering timer's handler: sends the bytes buffered since it started as one contiguous buffer, unless a
    /// content filter keeps them.
    @cxx
    @implementation
    func bufferingTimerFired() {
        if m_bufferedData.isEmpty() {
            return
        }
        let buffer = m_bufferedData.takeBufferAsContiguous().ptr()
        #if ENABLE_CONTENT_FILTERING
        if let contentFilter = m_contentFilter.get(), !contentFilter.continueAfterDataReceived(buffer, .No) {
            m_bufferedData.empty()
            return
        }
        #endif
        sendDidReceiveDataMessage(buffer.asFragmentedSharedBuffer().ptr())
        m_bufferedData.empty()
    }
}

// The loader's release log, whose messages start with the load's identifiers.
extension WebKit.NetworkResourceLoader {
    fileprivate var logPrefix: Swift.String {
        "[resourceLoadID=\(m_resourceLoadID.toUInt64()), pageProxyID=\(webPageProxyID().toUInt64()), webPageID=\(pageID().toUInt64()), frameID=\(frameID().toUInt64()), resourceID=\(coreIdentifier().toUInt64()), isMainResource=\(isMainResource()), destination=\(m_parameters.options.destination.rawValue), isSynchronous=\(isSynchronous())] NetworkResourceLoader::"
    }
}

// The members Swift can implement because the network process is an immortal reference, the loader hands out the
// report its ReportingClient base sends, and the response's metrics and about:blank are read by value.
extension WebKit.NetworkResourceLoader {
    /// `NetworkResourceLoader::didReceiveChallenge`, given the challenge by value.
    @cxx
    @implementation
    func didReceiveChallengeWithChallenge(_ challenge: WebCore.AuthenticationChallenge) {
        let parentConnection = WebKit.networkProcessParentConnection()
        guard shouldSendResourceLoadMessages(), let connection = parentConnection.get()
        else {
            return
        }
        // The network process's messages to the UI process have no destination (AuxiliaryProcess::messageSenderDestinationID).
        Messages.NetworkProcessProxy.sendResourceLoadDidReceiveChallenge(connection, 0, webPageProxyID(), resourceLoadInfo(), challenge)
    }

    /// `NetworkResourceLoader::sanitizeResponseIfPossible`, with the C++'s static `shouldSanitizeResponse`.
    @cxx
    @implementation
    func sanitizeResponseIfPossible(
        _ response: WebCore.ResourceResponse,
        _ type: WebCore.ResourceResponse.SanitizationType
    ) -> WebCore.ResourceResponse {
        var response = response
        let options = m_parameters.options
        // The C++ passed pageID() as an optional, which it always has.
        let mayDisableCORS = options.destination == .EmptyString && options.mode == .NoCors
        // The loader runs on the main run loop only (NetworkResourceLoader::startRequest asserts it), and the network
        // process is main-actor, so the check enters the main actor in place.
        if !mayDisableCORS
            || !MainActor.assumeIsolated({
                WebKit.NetworkProcess.singleton().shouldDisableCORSForRequestTo(pageID(), m_parameters.request.urlCopy())
            })
        {
            response.sanitizeHTTPHeaderFields(type)
        }
        return response
    }

    /// `NetworkResourceLoader::shouldInterruptWorkerLoadForCrossOriginEmbedderPolicy`, which only Swift calls.
    // https://html.spec.whatwg.org/multipage/origin.html#check-a-global-object's-embedder-policy
    func shouldInterruptWorkerLoadForCrossOriginEmbedderPolicy(_ response: borrowing WebCore.ResourceResponse) -> Bool {
        guard m_parameters.options.destination == .Worker else {
            return false
        }
        let policy = m_parameters.crossOriginEmbedderPolicy
        let enforces = WebCore.isCompatibleWithCrossOriginIsolation(policy.value)
        let reportsOnly = WebCore.isCompatibleWithCrossOriginIsolation(policy.reportOnlyValue)
        guard enforces || reportsOnly else {
            return false
        }
        // An owner can only have an embedder policy in a secure context, which its worker inherits.
        let responseCOEP = Self.obtainCrossOriginEmbedderPolicy(
            response,
            .Yes,
            webProcessConnection.credentiallessSupport()
        )
        if WebCore.isCompatibleWithCrossOriginIsolation(responseCOEP.value) {
            return false
        }
        let contextURL = contextURLForReportCopy()
        if reportsOnly {
            reportCOEPInheritenceViolation(
                contextURL,
                policy.reportOnlyReportingEndpoint,
                .Reporting,
                WTF.String("worker initialization")
            )
        }
        guard enforces else {
            return false
        }
        addSecurityErrorMessage(
            "Refused to load '\(response.urlCopy().stringCenterEllipsizedToLength().description)' worker because of Cross-Origin-Embedder-Policy."
        )
        reportCOEPInheritenceViolation(
            contextURL,
            policy.reportingEndpoint,
            .Enforce,
            WTF.String("worker initialization")
        )
        return true
    }

    /// `NetworkResourceLoader::addConsoleMessage`, the ContentSecurityPolicyClient's, given the message by value.
    @cxx
    @implementation
    func addConsoleMessageWithMessage(_ messageSource: JSC.MessageSource, _ messageLevel: JSC.MessageLevel, _ message: WTF.String) {
        sendConsoleMessage(messageSource, messageLevel, message)
    }

    /// `NetworkResourceLoader::enqueueSecurityPolicyViolationEvent`: the web page is told of the frame's violation.
    ///
    /// As the C++'s `send(Messages::WebPage::EnqueueSecurityPolicyViolationEvent { ... }, pageID())`, nothing is sent
    /// without a connection.
    @cxx
    @implementation
    func enqueueSecurityPolicyViolationEventWithEventInit(_ eventInit: WebCore.SecurityPolicyViolationEventInit) {
        guard let connection = messageSenderConnection() else {
            return
        }
        Messages.WebPage.sendEnqueueSecurityPolicyViolationEvent(
            connection,
            m_parameters.webPageID.toUInt64(),
            frameID(),
            eventInit
        )
    }

    private func addSecurityErrorMessage(_ message: Swift.String) {
        sendConsoleMessage(.Security, .Error, WTF.String(message))
    }

    // The C++'s `send(Messages::WebPage::AddConsoleMessage { ... }, pageID())`, which sends nothing without a connection.
    private func sendConsoleMessage(_ source: JSC.MessageSource, _ level: JSC.MessageLevel, _ message: WTF.String) {
        guard let connection = messageSenderConnection() else {
            return
        }
        Messages.WebPage.sendAddConsoleMessage(
            connection,
            m_parameters.webPageID.toUInt64(),
            m_parameters.webFrameID,
            source,
            level,
            message,
            .init(coreIdentifier())
        )
    }
}

// The handlers of the web process's messages to a loader (NetworkResourceLoader.messages.in).
extension WebKit.NetworkResourceLoader {
    @MainActor
    func continueDidReceiveResponse(connection: IPC.Connection) {
        continueDidReceiveResponse()
    }

    @MainActor
    func pendingStreamAppendData(connection: IPC.Connection, chunk: consuming IPC.SharedBufferReference) {
        pendingStreamAppendData(consuming: consume chunk)
    }

    @MainActor
    func pendingStreamEnd(connection: IPC.Connection) {
        endPendingStream()
    }

    @MainActor
    func pendingStreamError(connection: IPC.Connection) {
        failPendingStream()
    }
}

// The loader's members that read only its own state.
extension WebKit.NetworkResourceLoader {
    /// `NetworkResourceLoader::didSendData`: the web process is told of an asynchronous load's upload progress.
    @cxx
    @implementation
    func didSendData(_ bytesSent: UInt64, _ totalBytesToBeSent: UInt64) {
        guard !isSynchronous() else {
            return
        }
        guard let connection = messageSenderConnection() else {
            return
        }
        Messages.WebResourceLoader.sendDidSendData(connection, messageSenderDestinationID(), bytesSent, totalBytesToBeSent)
    }

    /// `NetworkResourceLoader::didBlockAuthenticationChallenge`: the web process is told the challenge was blocked.
    @cxx
    @implementation
    func didBlockAuthenticationChallenge() {
        WebKit.LogChannel.Network().releaseLog.log("\(self.logPrefix, privacy: .public)didBlockAuthenticationChallenge:")
        guard let connection = messageSenderConnection() else {
            return
        }
        Messages.WebResourceLoader.sendDidBlockAuthenticationChallenge(connection, messageSenderDestinationID())
    }

    /// `NetworkResourceLoader::isAppInitiated`.
    @cxx
    @implementation
    func isAppInitiated() -> Bool {
        m_parameters.request.isAppInitiated()
    }

    /// `NetworkResourceLoader::frameIdentifierForReport`: reports are sent to the parent frame when they are for a main
    /// resource.
    @cxx
    @implementation
    func frameIdentifierForReport() -> WebCore.FrameIdentifier {
        if isMainResource(), let parentFrameID = Optional(fromCxx: m_parameters.parentFrameID) {
            return parentFrameID
        }
        return frameID()
    }

    /// Whether the loader can use its cache for a request (`NetworkResourceLoader::canUseCacheForProtocol`).
    ///
    /// `isInHTTPFamily` says whether the request's URL is HTTP(S). A loader of an ephemeral session has no cache.
    @cxx
    @implementation
    func canUseCacheForProtocol(_ isInHTTPFamily: Bool) -> Bool {
        guard hasCache() else {
            return false
        }
        assert(!sessionID().isEphemeral())

        guard isInHTTPFamily else {
            return false
        }
        return m_parameters.request.cachePolicy() != .DoNotUseAnyCache
    }

    /// `NetworkResourceLoader::shouldSendResourceLoadMessages`: the page has a resource load client, or has loaded web
    /// extensions.
    @cxx
    @implementation
    func shouldSendResourceLoadMessages() -> Bool {
        #if ENABLE_WK_WEB_EXTENSIONS
        return m_parameters.pageHasResourceLoadClient || m_parameters.pageHasLoadedWebExtensions
        #else
        return m_parameters.pageHasResourceLoadClient
        #endif
    }

    /// `NetworkResourceLoader::consumeSandboxExtensionsIfNeeded`.
    @cxx
    @implementation
    func consumeSandboxExtensionsIfNeeded() {
        if !m_hasConsumedSandboxExtensions {
            consumeSandboxExtensions()
        }
    }

    /// `NetworkResourceLoader::shouldCaptureExtraNetworkLoadMetrics`.
    @cxx
    @implementation
    func shouldCaptureExtraNetworkLoadMetrics() -> Bool {
        m_shouldCaptureExtraNetworkLoadMetrics
    }

    /// Stops capturing extra network load metrics, for the connection.
    func disableExtraNetworkLoadMetricsCapture() {
        m_shouldCaptureExtraNetworkLoadMetrics = false
    }

    /// `NetworkResourceLoader::setWorkerStart`.
    @cxx
    @implementation
    func setWorkerStart(_ time: WTF.MonotonicTime) {
        updateServiceWorkerTiming { $0.workerStart = time }
    }

    /// `NetworkResourceLoader::setWorkerRouterEvaluationStart`.
    @cxx
    @implementation
    func setWorkerRouterEvaluationStart(_ time: WTF.MonotonicTime) {
        updateServiceWorkerTiming { $0.workerRouterEvaluationStart = time }
    }

    /// `NetworkResourceLoader::setWorkerCacheLookupStart`.
    @cxx
    @implementation
    func setWorkerCacheLookupStart(_ time: WTF.MonotonicTime) {
        updateServiceWorkerTiming { $0.workerCacheLookupStart = time }
    }

    /// `NetworkResourceLoader::setWorkerMatchedRouterSource`.
    @cxx
    @implementation
    func setWorkerMatchedRouterSource(_ source: WebCore.RouterSourceEnum) {
        updateServiceWorkerTiming { $0.workerMatchedRouterSource = .init(source) }
    }

    /// `NetworkResourceLoader::setWorkerFinalRouterSource`: only after a router source matched.
    @cxx
    @implementation
    func setWorkerFinalRouterSource(_ source: WebCore.RouterSourceEnum) {
        guard var timing = Optional(fromCxx: m_serviceWorkerTiming), Bool(fromCxx: timing.workerMatchedRouterSource) else {
            return
        }
        timing.workerFinalRouterSource = .init(source)
        m_serviceWorkerTiming = .init(timing)
    }

    /// Updates the service worker's timings, which start empty.
    func updateServiceWorkerTiming(_ update: (inout WebKit.ServiceWorkerTimingInfo) -> Void) {
        var timing = Optional(fromCxx: m_serviceWorkerTiming) ?? WebKit.ServiceWorkerTimingInfo()
        update(&timing)
        m_serviceWorkerTiming = .init(timing)
    }

    /// Whether the response is encoded with a compression dictionary the network layer was given.
    func wasDecodedWithCompressionDictionary(_ response: borrowing WebCore.ResourceResponse) -> Bool {
        // A guard, not `&&`: its right side is a closure, which cannot capture the borrowed `response`.
        guard m_canUseCompressionDictionary else {
            return false
        }
        return NetworkResourceLoaderImpl.isCompressionDictionaryEncoded(response.httpHeaderField(.ContentEncoding))
    }
}

// The response the loader sends the web process.
extension WebKit.NetworkResourceLoader {
    /// `NetworkResourceLoader::setIsFromPrevalentDomainIfNeeded`: marks a script's response as from a domain the
    /// session classifies as prevalent.
    func setIsFromPrevalentDomainIfNeeded(_ response: inout WebCore.ResourceResponse) {
        guard m_parameters.options.destination == .Script else {
            return
        }
        let isFromPrevalentDomain = webProcessConnection.networkSession()?.isPrevalentDomain(response.urlCopy()) ?? false
        response.setIsFromPrevalentDomain(isFromPrevalentDomain)
    }
}

// The cache cluster's members that take what they read of an entry by value; the caller keeps the entry.
extension WebKit.NetworkResourceLoader {
    /// `NetworkResourceLoader::validateCacheEntry`, given the cached response.
    ///
    /// Loads the original request again, conditional on the cached response's validators. The caller keeps the entry
    /// for the validation.
    @cxx
    @implementation
    func validateCacheEntry(_ cachedResponse: WebCore.ResourceResponse) {
        WebKit.LogChannel.Network().releaseLog.log("\(self.logPrefix, privacy: .public)validateCacheEntry:")
        assert(m_networkLoad.get() == nil)

        // If the request is already conditional then the revalidation was not triggered by the disk cache
        // and we should not overwrite the existing conditional headers.
        var revalidationRequest = m_parameters.request
        if !revalidationRequest.isConditional() {
            let eTag = cachedResponse.httpHeaderField(.ETag)
            let lastModified = cachedResponse.httpHeaderField(.LastModified)
            if !eTag.isEmpty() {
                revalidationRequest.setHTTPHeaderField(.IfNoneMatch, eTag)
            }
            if !lastModified.isEmpty() {
                revalidationRequest.setHTTPHeaderField(.IfModifiedSince, lastModified)
            }
        }

        startNetworkLoad(consuming: revalidationRequest, .Yes)
    }

    /// `NetworkResourceLoader::dispatchWillSendRequestForCacheEntry`, given the cached redirect's request and response.
    @cxx
    @implementation
    func dispatchWillSendRequestForCacheEntry(
        _ request: WebCore.ResourceRequest,
        _ redirectRequest: WebCore.ResourceRequest,
        _ redirectResponse: WebCore.ResourceResponse
    ) {
        WebKit.LogChannel.Network().releaseLog
            .log("\(self.logPrefix, privacy: .public)dispatchWillSendRequestForCacheEntry:")
        assert(!m_isWaitingContinueWillSendRequestForCachedRedirect)

        WebKit.LogChannel.NetworkCache().debugLog.log("(NetworkProcess) Executing cached redirect")

        m_isWaitingContinueWillSendRequestForCachedRedirect = true
        let ignoreRequest = WebKit.RedirectCompletionHandlerArgument(consuming: WebKit.RedirectCompletionHandler { _ in })
        willSendRedirectedRequestInternal(request, redirectRequest, redirectResponse, .No, ignoreRequest)
    }
}

// The slow cache retrieve's log and the cookie log's test, which C++ compiled only where the release log is on.
extension WebKit.NetworkResourceLoader {
    /// `NetworkResourceLoader::logSlowCacheRetrieveIfNeeded`, given the information by value.
    @cxx
    @implementation
    func logSlowCacheRetrieveIfNeeded(_ info: WebKit.NetworkCache.RetrieveInfo) {
        #if !RELEASE_LOG_DISABLED
        let log = WebKit.LogChannel.Network().releaseLog
        let duration = Self.seconds(from: info.startTime, to: info.completionTime)
        if duration < 1 {
            return
        }
        let priority = info.priority
        log.log(
            "\(self.logPrefix, privacy: .public)logSlowCacheRetrieveIfNeeded: Took \(Self.wholeMilliseconds(duration), privacy: .public)ms, priority \(priority, privacy: .public)"
        )
        if Optional(fromCxx: info.speculativeLoadDecision.asOptional()) == .Yes {
            log.log("\(self.logPrefix, privacy: .public)logSlowCacheRetrieveIfNeeded: Was speculative load")
        }
        let timings = info.storageTimings
        // MonotonicTime's operator bool: a time that is not zero, NaN included.
        if timings.startTime.secondsSinceEpoch().value() == 0 {
            return
        }
        let storageTime = Self.seconds(from: timings.startTime, to: timings.completionTime)
        log.log(
            "\(self.logPrefix, privacy: .public)logSlowCacheRetrieveIfNeeded: Storage retrieve time \(Self.wholeMilliseconds(storageTime), privacy: .public)ms"
        )
        if timings.dispatchTime.secondsSinceEpoch().value() != 0 {
            let time = Self.seconds(from: timings.startTime, to: timings.dispatchTime)
            // size_t arithmetic, which wraps as the C++'s does.
            let count = timings.dispatchCountAtDispatch &- timings.dispatchCountAtStart
            log.log(
                "\(self.logPrefix, privacy: .public)logSlowCacheRetrieveIfNeeded: Dispatch delay \(Self.wholeMilliseconds(time), privacy: .public)ms, dispatched \(count, privacy: .public) resources first"
            )
        }
        if timings.recordIOStartTime.secondsSinceEpoch().value() != 0 {
            let time = Self.seconds(from: timings.recordIOStartTime, to: timings.recordIOEndTime)
            log.log(
                "\(self.logPrefix, privacy: .public)logSlowCacheRetrieveIfNeeded: Record I/O time \(Self.wholeMilliseconds(time), privacy: .public)ms"
            )
        }
        if timings.blobIOStartTime.secondsSinceEpoch().value() != 0 {
            let time = Self.seconds(from: timings.blobIOStartTime, to: timings.blobIOEndTime)
            log.log(
                "\(self.logPrefix, privacy: .public)logSlowCacheRetrieveIfNeeded: Blob I/O time \(Self.wholeMilliseconds(time), privacy: .public)ms"
            )
        }
        if timings.synchronizationInProgressAtDispatch {
            log.log("\(self.logPrefix, privacy: .public)logSlowCacheRetrieveIfNeeded: Synchronization was in progress")
        }
        if timings.shrinkInProgressAtDispatch {
            log.log("\(self.logPrefix, privacy: .public)logSlowCacheRetrieveIfNeeded: Shrink was in progress")
        }
        if timings.wasCanceled {
            log.log("\(self.logPrefix, privacy: .public)logSlowCacheRetrieveIfNeeded: Retrieve was canceled")
        }
        #endif
    }

    #if !RELEASE_LOG_DISABLED
    /// `NetworkResourceLoader::shouldLogCookieInformation`.
    @cxx
    @implementation
    static func shouldLogCookieInformation(_ connection: WebKit.NetworkConnectionToWebProcess, _ sessionID: PAL.SessionID) -> Bool {
        // Main run loop only: the C++ callers are the loader's, which startRequest asserts, and the network process is
        // main-actor.
        MainActor.assumeIsolated {
            WebKit.NetworkProcess.singleton().networkSession(sessionID)?.shouldLogCookieInformation() ?? false
        }
    }
    #endif

    /// `end - start` as MonotonicTime's subtraction computes it, in seconds.
    private static func seconds(from start: WTF.MonotonicTime, to end: WTF.MonotonicTime) -> Double {
        end.secondsSinceEpoch().value() - start.secondsSinceEpoch().value()
    }

    /// The C++ log's `%.0f` of a duration in milliseconds: rounded to the nearest whole number, ties to even.
    private static func wholeMilliseconds(_ seconds: Double) -> Swift.String {
        let milliseconds = (seconds * 1000).rounded(.toNearestOrEven)
        guard milliseconds.isFinite, abs(milliseconds) < 9.0e18 else {
            return "\(milliseconds)"
        }
        return "\(Int64(milliseconds))"
    }
}

// The parts of an entry a main frame load took from the session's prefetch cache, which C++ hands back to the retrieve.
struct NetworkResourceLoaderPrefetchedEntry {
    let response: WebCore.ResourceResponse
    let privateRelayed: WebKit.PrivateRelayed
    let buffer: WebKit.NetworkCache.FragmentedBufferPtr
    let redirectRequest: WebCore.ResourceRequest
}

// A cache hit, from the entry to the response sent (NetworkResourceLoader.h).
extension WebKit.NetworkResourceLoader {
    /// `NetworkResourceLoader::retrieveCacheEntry`: takes the entry a main frame load may have in its session's
    /// prefetch cache, then retrieves `request` with it or from the disk cache.
    @cxx
    @implementation
    @MainActor
    func retrieveCacheEntry(_ request: WebCore.ResourceRequest) {
        let session = isMainFrameLoad() ? WebKit.NetworkProcess.singleton().networkSession(sessionID()) : nil
        // The prefetch cache's take returns a holder, as C++ also calls it (PrefetchCache.swift).
        let prefetch = session?.state.prefetchCache.take(request.urlCopy())
        guard let prefetch, prefetch.isPresent else {
            retrieveCacheEntryWithPrefetchedEntry(
                request,
                false,
                WebCore.ResourceResponse(),
                .No,
                WebKit.NetworkCache.FragmentedBufferPtr(),
                WebCore.ResourceRequest()
            )
            return
        }
        let entry = prefetch.take()
        retrieveCacheEntryWithPrefetchedEntry(
            request,
            true,
            entry.response,
            entry.privateRelayed(),
            entry.buffer(),
            entry.redirectRequest()
        )
    }

    /// `NetworkResourceLoader::retrieveCacheEntry`: answers `request` from the `prefetchedEntry` a main frame load
    /// took from the prefetch cache, which `cache` then stores, or else retrieves its entry from `cache`.
    func retrieveCacheEntry(
        _ request: consuming WebCore.ResourceRequest,
        _ prefetchedEntry: NetworkResourceLoaderPrefetchedEntry?,
        _ cache: NetworkDiskCache,
        _ impl: NetworkResourceLoaderImpl
    ) {
        let log = WebKit.LogChannel.Network().releaseLog
        let mainFrameLoad = isMainFrameLoad()
        log.log("\(self.logPrefix, privacy: .public)retrieveCacheEntry: isMainFrameLoad=\(mainFrameLoad ? 1 : 0)")
        // Values, not the request in `assert`: an autoclosure cannot capture the consumed request.
        let cacheIsUsable = canUseCache(request)
        assert(cacheIsUsable)
        let isNavigation = m_parameters.options.mode == .Navigate
        assert(!mainFrameLoad || isNavigation)

        if let entry = prefetchedEntry {
            let response = entry.response
            let redirectRequest = entry.redirectRequest
            let isRedirect = !redirectRequest.isNull()
            log.log(
                "\(self.logPrefix, privacy: .public)retrieveCacheEntry: retrieved an entry from the prefetch cache (isRedirect=\(isRedirect ? 1 : 0))"
            )
            if isRedirect {
                retrieveCacheEntryInternal(cache.makeRedirectEntry(request, response, redirectRequest), copy request, cache, impl)
                let maxAgeCap = impl.validateCacheEntryForMaxAgeCapValidation(sessionID(), request, response)
                _ = cache.storeRedirect(request, response, redirectRequest, maxAgeCap)
                return
            }
            let buffer = entry.buffer
            let privateRelayed = entry.privateRelayed
            retrieveCacheEntryInternal(cache.makeEntry(request, response, privateRelayed, buffer), copy request, cache, impl)
            _ = cache.store(request, response, privateRelayed, buffer, WebKit.NetworkCache.emptyMappedBodyHandler())
            return
        }

        log.log("\(self.logPrefix, privacy: .public)retrieveCacheEntry: Checking the HTTP disk cache")
        // The completion can outlive the loader, so it holds the loader and its state weakly, and does nothing once
        // they are gone (the C++'s `if (!weakThis)`).
        let weakLoader = WebKit.WeakPtrNetworkResourceLoader(self, .Yes)
        let loadRequest = copy request
        cache.retrieve(
            request,
            WebKit.NetworkCache.OptionalFrameID(globalFrameID()),
            m_parameters.isNavigatingToAppBoundDomain,
            m_parameters.allowPrivacyProxy,
            m_parameters.advancedPrivacyProtections
        ) { [weak impl] entry, info in
            guard let loader = weakLoader.get(), let impl else {
                return
            }
            loader.continueRetrieveCacheEntry(entry, info, loadRequest, cache, impl)
        }
    }

    /// The completion of the disk cache retrieve of `request`: logs a slow retrieve, then loads from the network on a
    /// miss or with the `entry` that `cache` gave.
    func continueRetrieveCacheEntry(
        _ entry: NetworkCacheEntry?,
        _ info: borrowing WebKit.NetworkCache.RetrieveInfo,
        _ request: WebCore.ResourceRequest,
        _ cache: NetworkDiskCache,
        _ impl: NetworkResourceLoaderImpl
    ) {
        let log = WebKit.LogChannel.Network().releaseLog
        let foundCachedEntry = entry != nil
        log.log(
            "\(self.logPrefix, privacy: .public)retrieveCacheEntry: Done checking the HTTP disk cache (foundCachedEntry=\(foundCachedEntry ? 1 : 0))"
        )
        logSlowCacheRetrieveIfNeeded(copy info)

        guard let entry else {
            startNetworkLoad(consuming: request, .Yes)
            return
        }
        retrieveCacheEntryInternal(entry, request, cache, impl)
    }

    /// `NetworkResourceLoader::retrieveCacheEntryInternal`: loads `request` with the `entry` that `cache` or the
    /// prefetch cache gave.
    ///
    /// An entry at the prevalent resource age cap is checked again with the original request, a
    /// redirect is followed, an entry without the certificate information the load needs is not used, and one that
    /// needs validation is validated; any other entry answers the load.
    func retrieveCacheEntryInternal(
        _ entry: NetworkCacheEntry,
        _ request: consuming WebCore.ResourceRequest,
        _ cache: NetworkDiskCache,
        _ impl: NetworkResourceLoaderImpl
    ) {
        let log = WebKit.LogChannel.Network().releaseLog
        log.log("\(self.logPrefix, privacy: .public)retrieveCacheEntryInternal:")
        if entry.hasReachedPrevalentResourceAgeCap() {
            log.log(
                "\(self.logPrefix, privacy: .public)retrieveCacheEntryInternal: Revalidating cached entry because it reached the prevalent resource age cap"
            )
            impl.setCacheEntryForMaxAgeCapValidation(entry, cache)
            let revalidationRequest = m_parameters.request
            startNetworkLoad(consuming: revalidationRequest, .Yes)
            return
        }
        if let redirectRequest = Optional(fromCxx: entry.redirectRequest()) {
            log.log("\(self.logPrefix, privacy: .public)retrieveCacheEntryInternal: Cached entry is a redirect")
            dispatchWillSendRequestForCacheEntry(request, redirectRequest, entry.response())
            return
        }
        let response = entry.response()
        if isMissingNeededCertificateInfo(response) {
            log.log(
                "\(self.logPrefix, privacy: .public)retrieveCacheEntryInternal: Cached entry is missing certificate information so we are not using it"
            )
            startNetworkLoad(consuming: request, .Yes)
            return
        }
        if entry.needsValidation() || request.cachePolicy() == .RefreshAnyCacheData {
            log.log("\(self.logPrefix, privacy: .public)retrieveCacheEntryInternal: Cached entry needs revalidation")
            impl.setCacheEntryForValidation(entry)
            validateCacheEntry(response)
            return
        }
        log.log("\(self.logPrefix, privacy: .public)retrieveCacheEntryInternal: Cached entry is directly usable")
        didRetrieveCacheEntry(entry, impl)
    }

    /// `NetworkResourceLoader::didRetrieveCacheEntry`: answers the load from the cached `entry` (a hit, or a
    /// validation the server answered with 304), once its response passed the content filter and the local network
    /// access check.
    func didRetrieveCacheEntry(_ entry: NetworkCacheEntry, _ impl: NetworkResourceLoaderImpl) {
        let log = WebKit.LogChannel.Network().releaseLog
        log.log("\(self.logPrefix, privacy: .public)didRetrieveCacheEntry:")
        let response = entry.response()

        // A cached response still carries Use-As-Dictionary, and re-fetching a dictionary is how a page
        // renews its registration, so a cache hit has to register it just as a network response does.
        if webProcessConnection.compressionDictionaryEnabled() {
            processUseAsDictionaryHeader(response)
            storeCompressionDictionaryIfNeeded(response, consuming: entry.buffer())
        }

        #if ENABLE_CONTENT_FILTERING
        if let contentFilter = m_contentFilter.get(), !contentFilter.responseReceived(),
            !contentFilter.continueAfterResponseReceived(response)
        {
            return
        }
        #endif

        if isMainResource() {
            didReceiveMainResourceResponse(response)
        }

        initializeReportingEndpoints(response)

        // A cache hit resolved to a real address when the entry was stored, so it needs the same check. The handler
        // holds the loader, as the C++ lambda's protectedThis did.
        let completion = WebKit.LocalNetworkAccessCompletionHandler { localNetworkAccessError in
            if let error = Optional(fromCxx: localNetworkAccessError) {
                log.error("\(self.logPrefix, privacy: .public)didRetrieveCacheEntry: Blocked by Local Network Access check")
                self.didFailLoadingWithError(error)
                return
            }
            self.continueWithCacheEntry(entry, impl)
        }
        checkLocalNetworkAccess(m_parameters.request, response.urlCopy(), response.ipAddressSpace(), consuming: completion)
    }

    /// `NetworkResourceLoader::continueDidRetrieveCacheEntryAfterLocalNetworkAccessCheck`: once the local network
    /// access check allowed the cached `entry`, runs the checks a network response gets, sends the response to the web
    /// process, and then the body or, for a main resource, waits for ContinueDidReceiveResponse.
    func continueWithCacheEntry(_ entry: NetworkCacheEntry, _ impl: NetworkResourceLoaderImpl) {
        let log = WebKit.LogChannel.Network().releaseLog
        var response = entry.response()
        recordLocalNetworkAccessFrame(webProcessConnection, response)
        if !m_firstResponseURL.isValid() {
            m_firstResponseURL = response.urlCopy()
        }

        if isMainResource() && shouldInterruptLoadForCSPFrameAncestorsOrXFrameOptions(response) {
            log.error(
                "\(self.logPrefix, privacy: .public)didRetrieveCacheEntry: Stopping load due to CSP Frame-Ancestors or X-Frame-Options"
            )
            response = sanitizeResponseIfPossible(response, .CrossOriginSafe)
            if let connection = self.messageSenderConnection() {
                Messages.WebResourceLoader.sendStopLoadingAfterXFrameOptionsOrContentSecurityPolicyDenied(
                    connection,
                    coreIdentifier().toUInt64(),
                    response
                )
            }
            return
        }
        // The load checker can taint the response, as the C++ it calls takes it by reference.
        let error = m_networkLoadChecker.get().validateResponse(m_parameters.request, &response)
        if !error.isNull() {
            log.error(
                "\(self.logPrefix, privacy: .public)didRetrieveCacheEntry: Failing load due to NetworkLoadChecker::validateResponse"
            )
            didFailLoadingWithError(error)
            return
        }

        if let error = Optional(fromCxx: doCrossOriginOpenerHandlingOfResponse(response)) {
            log.error(
                "\(self.logPrefix, privacy: .public)didRetrieveCacheEntry: Interrupting load due to Cross-Origin-Opener-Policy"
            )
            didFailLoadingWithError(error)
            return
        }

        response = sanitizeResponseIfPossible(response, .CrossOriginSafe)
        if isSynchronous() {
            finishSynchronousLoadFromCache(response, entry.buffer())
            cleanup(.Success)
            return
        }

        let needsContinueDidReceiveResponseMessage = isMainResource()
        log.log(
            "\(self.logPrefix, privacy: .public)didRetrieveCacheEntry: Sending WebResourceLoader::DidReceiveResponse IPC (needsContinueDidReceiveResponseMessage=\(needsContinueDidReceiveResponseMessage ? 1 : 0))"
        )
        setIsFromPrevalentDomainIfNeeded(&response)
        sendDidReceiveResponseWithPotentialProcessSwap(
            response,
            entry.privateRelayed(),
            needsContinueDidReceiveResponseMessage
        )

        if needsContinueDidReceiveResponseMessage {
            m_response = response
            m_privateRelayed = entry.privateRelayed()
            impl.cacheEntryWaitingForContinueDidReceiveResponse = entry
        } else {
            sendResultForCacheEntry(entry)
            cleanup(.Success)
        }
    }

    /// `NetworkResourceLoader::continueDidReceiveResponse`: the web process took the response, so the service worker
    /// fetch task, the cache entry waiting for it, or else the network load's response handler continues.
    func continueDidReceiveResponse(_ impl: NetworkResourceLoaderImpl) {
        let log = WebKit.LogChannel.Network().releaseLog
        let hasWaitingEntry = impl.hasCacheEntryWaitingForContinueDidReceiveResponse
        let handlerCount = responseCompletionHandlerCount()
        log.log(
            "\(self.logPrefix, privacy: .public)continueDidReceiveResponse: (hasCacheEntryWaitingForContinueDidReceiveResponse=\(hasWaitingEntry ? 1 : 0), pendingResponseCompletionHandlers=\(handlerCount))"
        )
        let fetchIdentifier = continueServiceWorkerFetchTask()
        if fetchIdentifier != 0 {
            log.log(
                "\(self.logPrefix, privacy: .public)continueDidReceiveResponse: continuing with ServiceWorkerFetchTask (fetchIdentifier=\(fetchIdentifier))"
            )
            return
        }

        if let entry = impl.takeCacheEntryWaitingForContinueDidReceiveResponse() {
            sendResultForCacheEntry(entry)
            cleanup(.Success)
            return
        }

        useFirstResponseCompletionHandler()
    }

    /// `NetworkResourceLoader::sendResultForCacheEntry`: sends the body of the cached `entry` to the web process.
    ///
    /// The body goes as a shareable resource where the entry has one, or else as data followed by the load's finish.
    func sendResultForCacheEntry(_ entry: NetworkCacheEntry) {
        WebKit.LogChannel.Network().releaseLog.log("\(self.logPrefix, privacy: .public)sendResultForCacheEntry:")

        #if ENABLE_CONTENT_FILTERING
        let contentFilter = m_contentFilter.get()
        #endif

        #if ENABLE_SHAREABLE_RESOURCE
        let delivery = sendCacheEntryAsShareableResource(entry.shareableResource(), entry.buffer())
        if delivery == .Sent {
            return
        }
        if delivery == .BlockedByContentFilter {
            sendDidFinishResourceLoadFromCache()
            return
        }
        #endif

        #if !RELEASE_LOG_DISABLED
        if Self.shouldLogCookieInformation(webProcessConnection, sessionID()) {
            logCookieInformation()
        }
        #endif

        sendCacheEntryBuffer(entry.buffer())
        #if ENABLE_CONTENT_FILTERING
        if let contentFilter {
            contentFilter.continueAfterNotifyFinished(m_parameters.request.urlCopy())
            contentFilter.stopFilteringMainResource()
        }
        #endif
        sendDidFinishResourceLoadFromCache()
    }

    /// The finish of a load answered from the cache, whose metrics say no bytes went over the network.
    func sendDidFinishResourceLoadFromCache() {
        var metrics = WebCore.NetworkLoadMetrics()
        metrics.markComplete()
        if m_shouldCaptureExtraNetworkLoadMetrics {
            Self.setNoBytesSentAdditionalNetworkLoadMetrics(&metrics)
        }
        metrics.responseBodyBytesReceived = 0
        metrics.responseBodyDecodedSize = 0
        if let connection = messageSenderConnection() {
            Messages.WebResourceLoader.sendDidFinishResourceLoad(connection, messageSenderDestinationID(), metrics)
        }

        let parentConnection = WebKit.networkProcessParentConnection()
        if shouldSendResourceLoadMessages(), let connection = parentConnection.get() {
            // The network process's messages to the UI process have no destination (AuxiliaryProcess::messageSenderDestinationID).
            Messages.NetworkProcessProxy.sendResourceLoadDidCompleteWithError(
                connection,
                0,
                webPageProxyID(),
                resourceLoadInfo(),
                m_response,
                WebCore.ResourceError()
            )
        }
    }
}

// A redirect of the load (NetworkResourceLoader.h): the content filter, the local network access check and the load
// checker see it, and then the web process, the cache or a service worker decides how the load continues. Each step
// answers the network load's completion handler once, with the request it follows or a null request.
extension WebKit.NetworkResourceLoader {
    /// `NetworkResourceLoader::willSendRedirectedRequestInternal`.
    @cxx
    @implementation
    func willSendRedirectedRequestInternal(
        _ request: WebCore.ResourceRequest,
        _ redirectRequest: WebCore.ResourceRequest,
        _ redirectResponse: WebCore.ResourceResponse,
        _ isFromServiceWorker: WebKit.IsFromServiceWorker,
        _ completionHandler: WebKit.RedirectCompletionHandlerArgument
    ) {
        WebKit.LogChannel.Network().releaseLog.log("\(self.logPrefix, privacy: .public)willSendRedirectedRequest:")
        m_redirectCount += 1
        m_redirectResponse = redirectResponse
        if !m_firstResponseURL.isValid() {
            m_firstResponseURL = redirectResponse.urlCopy()
        }

        #if ENABLE_CONTENT_FILTERING
        if m_contentFilter.get() != nil {
            var handler = completionHandler.take()
            filterRedirectedRequest(
                consuming: request,
                consuming: redirectRequest,
                consuming: redirectResponse,
                isFromServiceWorker,
                &handler
            )
            return
        }
        #endif
        continueWillSendRedirectedRequestAfterContentFiltering(
            request,
            redirectRequest,
            redirectResponse,
            isFromServiceWorker,
            completionHandler
        )
    }

    /// `NetworkResourceLoader::continueWillSendRedirectedRequestAfterContentFiltering`.
    @cxx
    @implementation
    func continueWillSendRedirectedRequestAfterContentFiltering(
        _ request: WebCore.ResourceRequest,
        _ redirectRequest: WebCore.ResourceRequest,
        _ redirectResponse: WebCore.ResourceResponse,
        _ isFromServiceWorker: WebKit.IsFromServiceWorker,
        _ completionHandler: WebKit.RedirectCompletionHandlerArgument
    ) {
        // A redirect never reaches didReceiveResponse, so this hop needs its own check, judged against the connection
        // that served the 302 rather than the one the request started on. The handler holds the loader, as the C++
        // lambda's protectedThis did.
        let completion = WebKit.LocalNetworkAccessCompletionHandler { localNetworkAccessError in
            if let error = Optional(fromCxx: localNetworkAccessError) {
                WebKit.LogChannel.Network().releaseLog
                    .error("\(self.logPrefix, privacy: .public)willSendRedirectedRequest: Blocked by Local Network Access check")
                self.didFailLoadingWithError(error)
                var handler = completionHandler.take()
                handler(consuming: WebCore.ResourceRequest())
                return
            }
            self.continueWillSendRedirectedRequestAfterLocalNetworkAccessCheck(
                request,
                redirectRequest,
                redirectResponse,
                isFromServiceWorker,
                completionHandler
            )
        }
        checkLocalNetworkAccess(redirectRequest, redirectRequest.urlCopy(), redirectResponse.ipAddressSpace(), consuming: completion)
    }

    func continueWillSendRedirectedRequestAfterLocalNetworkAccessCheck(
        _ request: WebCore.ResourceRequest,
        _ redirectRequest: WebCore.ResourceRequest,
        _ redirectResponse: WebCore.ResourceResponse,
        _ isFromServiceWorker: WebKit.IsFromServiceWorker,
        _ completionHandler: WebKit.RedirectCompletionHandlerArgument
    ) {
        let log = WebKit.LogChannel.Network().releaseLog
        var redirectRequest = redirectRequest
        let attributionTriggerData = privateClickMeasurementAttributionTriggerData(request, redirectRequest)

        if isFromServiceWorker == .No {
            storeRedirectInCacheIfNeeded(request, redirectRequest, redirectResponse)
        }

        if let error = Optional(fromCxx: doCrossOriginOpenerHandlingOfResponse(redirectResponse)) {
            didFailLoadingWithError(error)
            var handler = completionHandler.take()
            handler(consuming: WebCore.ResourceRequest())
            return
        }

        let authorization = request.httpHeaderField(.Authorization)
        if !authorization.isNull() && Self.keepsAuthorizationOnSameOriginRedirects
            && WTF.protocolHostAndPortAreEqual(request.urlCopy(), redirectRequest.urlCopy())
        {
            redirectRequest.setHTTPHeaderField(.Authorization, authorization)
        }

        if request.wasSchemeOptimisticallyUpgraded() {
            log.log(
                "\(self.logPrefix, privacy: .public)willSendRedirectedRequest: Resetting request timeout to the default value after redirect"
            )
            redirectRequest.resetTimeoutInterval()
        }

        log.log("\(self.logPrefix, privacy: .public)willSendRedirectedRequest: Checking redirect using NetworkLoadChecker")
        var handler = completionHandler.take()
        checkRedirectionWithLoadChecker(
            consuming: request,
            consuming: redirectRequest,
            consuming: redirectResponse,
            consuming: attributionTriggerData,
            &handler
        )
    }

    /// Whether a redirect to the same origin keeps the request's Authorization header, which an app linked before the
    /// SDK that changed it does not.
    static var keepsAuthorizationOnSameOriginRedirects: Bool {
        #if WTF_PLATFORM_COCOA
        WTF.linkedOnOrAfterSDKWithBehavior(WTF.SDKAlignedBehavior.AuthorizationHeaderOnSameOriginRedirects)
        #else
        true
        #endif
    }

    /// `NetworkResourceLoader::continueAfterRedirectionCheck`: the load checker allowed the redirect.
    @cxx
    @implementation
    @MainActor
    func continueAfterRedirectionCheck(
        _ request: WebCore.ResourceRequest,
        _ redirectRequest: WebCore.ResourceRequest,
        _ redirectResponse: WebCore.ResourceResponse,
        _ storedCredentialsPolicyBeforeCheck: WebCore.StoredCredentialsPolicy,
        _ attributionTriggerData: WebCore.PrivateClickMeasurement.OptionalAttributionTriggerData,
        _ completionHandler: WebKit.RedirectCompletionHandlerArgument
    ) {
        let log = WebKit.LogChannel.Network().releaseLog
        if let networkLoad = m_networkLoad.get(), m_networkLoadChecker.get().timingAllowFailedFlag() {
            networkLoad.setTimingAllowFailedFlag()
        }

        log.log("\(self.logPrefix, privacy: .public)willSendRedirectedRequest: NetworkLoadChecker::checkRedirection is done")
        if m_parameters.options.redirect == .Manual {
            didFinishWithRedirectResponse(request, redirectRequest, redirectResponse)
            var handler = completionHandler.take()
            handler(consuming: WebCore.ResourceRequest())
            return
        }

        let storedCredentialsPolicyChanged = storedCredentialsPolicyBeforeCheck != m_networkLoadChecker.get().storedCredentialsPolicy()
        if isSynchronous() {
            if storedCredentialsPolicyChanged {
                // We need to restart the load to update the session according the new credential policy.
                log.log(
                    "\(self.logPrefix, privacy: .public)willSendRedirectedRequest: Restarting network load due to credential policy change for synchronous load"
                )
                restartNetworkLoad(redirectRequest, completionHandler)
                return
            }

            // We do not support prompting for credentials for synchronous loads. If we ever change this policy then
            // we need to take care to prompt if and only if request and redirectRequest are not mixed content.
            continueWillSendRequestWithRequest(redirectRequest, false, completionHandler)
            return
        }

        m_shouldRestartLoad = storedCredentialsPolicyChanged
        continueWillSendRedirectedRequest(request, redirectRequest, redirectResponse, attributionTriggerData, completionHandler)
    }

    /// `NetworkResourceLoader::didFailRedirectionCheck`: the load checker refused the redirect, or it was cancelled.
    @cxx
    @implementation
    func didFailRedirectionCheck(_ error: WebCore.ResourceError, _ completionHandler: WebKit.RedirectCompletionHandlerArgument) {
        let log = WebKit.LogChannel.Network().releaseLog
        if error.isCancellation() {
            log.log(
                "\(self.logPrefix, privacy: .public)willSendRedirectedRequest: NetworkLoadChecker::checkRedirection returned with a cancellation"
            )
        } else {
            log.error(
                "\(self.logPrefix, privacy: .public)willSendRedirectedRequest: NetworkLoadChecker::checkRedirection returned an error"
            )
            didFailLoadingWithError(error)
        }
        var handler = completionHandler.take()
        handler(consuming: WebCore.ResourceRequest())
    }

    @MainActor
    func continueWillSendRedirectedRequest(
        _ request: WebCore.ResourceRequest,
        _ redirectRequest: WebCore.ResourceRequest,
        _ redirectResponse: WebCore.ResourceResponse,
        _ attributionTriggerData: WebCore.PrivateClickMeasurement.OptionalAttributionTriggerData,
        _ completionHandler: WebKit.RedirectCompletionHandlerArgument
    ) {
        var redirectRequest = redirectRequest
        redirectRequest.setIsAppInitiated(request.isAppInitiated())

        let hasAttributionTriggerData = attributionTriggerData.hasValue
        WebKit.LogChannel.Network().releaseLog
            .log(
                "\(self.logPrefix, privacy: .public)continueWillSendRedirectedRequest: (m_isKeptAlive=\(self.m_isKeptAlive), hasAdClickConversion=\(hasAttributionTriggerData))"
            )
        assert(!isSynchronous())

        if hasAttributionTriggerData {
            handlePrivateClickMeasurementConversion(attributionTriggerData, request.urlCopy(), redirectRequest)
        }

        if m_isKeptAlive {
            continueWillSendRequestWithRequest(redirectRequest, false, completionHandler)
            return
        }

        let response = sanitizeResponseIfPossible(redirectResponse, .Redirection)
        var handler = completionHandler.take()
        sendWillSendRequest(consuming: redirectRequest, consuming: response, &handler)
    }

    /// Finishes the load with the redirect response, as a fetch whose redirect mode is manual does.
    @MainActor
    func didFinishWithRedirectResponse(
        _ request: WebCore.ResourceRequest,
        _ redirectRequest: WebCore.ResourceRequest,
        _ redirectResponse: WebCore.ResourceResponse
    ) {
        WebKit.LogChannel.Network().releaseLog.log("\(self.logPrefix, privacy: .public)didFinishWithRedirectResponse:")
        var redirectResponse = redirectResponse
        redirectResponse.setType(.Opaqueredirect)
        if !isCrossOriginPrefetch() {
            let ignorePolicy = WebKit.ResponseCompletionHandler { _ in }
            didReceiveResponse(consuming: redirectResponse, .No, consuming: ignorePolicy)
        } else {
            let session = WebKit.NetworkProcess.singleton().networkSession(sessionID())
            session?.state.prefetchCache.storeRedirect(request.urlCopy(), redirectResponse, redirectRequest)
        }

        var metrics = WebCore.NetworkLoadMetrics()
        metrics.markComplete()
        metrics.responseBodyBytesReceived = 0
        metrics.responseBodyDecodedSize = 0
        setServiceWorkerFetchStart(&metrics)
        if let connection = messageSenderConnection() {
            Messages.WebResourceLoader.sendDidFinishResourceLoad(connection, messageSenderDestinationID(), metrics)
        }

        cleanup(.Success)
    }

    /// `NetworkResourceLoader::continueWillSendRequest`: the request the load follows after a redirect.
    @cxx
    @implementation
    @MainActor
    func continueWillSendRequestWithRequest(
        _ newRequest: WebCore.ResourceRequest,
        _ isAllowedToAskUserForCredentials: Bool,
        _ completionHandler: WebKit.RedirectCompletionHandlerArgument
    ) {
        let log = WebKit.LogChannel.Network().releaseLog
        log.log(
            "\(self.logPrefix, privacy: .public)continueWillSendRequest: (isAllowedToAskUserForCredentials=\(isAllowedToAskUserForCredentials))"
        )

        // If there is a match in the network cache, we need to reuse the original cache policy and partition.
        // This must happen before any branch below that may store a redirect in the disk cache, otherwise a
        // compromised WebContent process could poison the cache for an arbitrary partition.
        var newRequest = newRequest
        newRequest.setCachePolicy(m_parameters.request.cachePolicy())
        newRequest.setShouldBlockThirdPartyStorage(m_parameters.request.shouldBlockThirdPartyStorage())

        if hasRedirectionForCurrentNavigation() {
            log.log("\(self.logPrefix, privacy: .public)continueWillSendRequest: using stored redirect response")
            let redirection = takeRedirectionForCurrentNavigation()
            let redirectRequest = newRequest.redirectedRequest(
                redirection,
                m_parameters.shouldClearReferrerOnHTTPSToHTTPRedirect,
                .No
            )
            m_shouldRestartLoad = true
            willSendRedirectedRequestInternal(newRequest, redirectRequest, redirection, .No, completionHandler)
            return
        }

        if shouldTryToMatchRegistrationOnRedirection() {
            if needsServiceWorkerRegistrationsImport(newRequest) {
                let request = newRequest
                let continuation = WTF.VoidCompletionHandler {
                    if self.m_isDone {
                        log.log(
                            "\(self.logPrefix, privacy: .public)continueWillSendRequest: Load was cleaned up while importing registrations"
                        )
                        var handler = completionHandler.take()
                        handler(consuming: WebCore.ResourceRequest())
                        return
                    }
                    self.continueWillSendRequestWithRequest(request, isAllowedToAskUserForCredentials, completionHandler)
                }
                importServiceWorkerRegistrations(newRequest, consuming: continuation)
                return
            }
            resetServiceWorkerRegistration()
            let fetchIdentifier = startServiceWorkerFetchTask(newRequest)
            if fetchIdentifier != 0 {
                log.log(
                    "\(self.logPrefix, privacy: .public)continueWillSendRequest: Created a ServiceWorkerFetchTask to handle the redirect (fetchIdentifier=\(fetchIdentifier))"
                )
                var handler = completionHandler.take()
                handler(consuming: WebCore.ResourceRequest())
                return
            }
            log.log("\(self.logPrefix, privacy: .public)continueWillSendRequest: Navigation is not using service workers")
            if cancelServiceWorkerFetchTask() != 0 {
                m_shouldRestartLoad = true
            }
        }
        if hasServiceWorkerFetchTask() {
            let fetchIdentifier = continueServiceWorkerFetchTaskWith(newRequest)
            log.log(
                "\(self.logPrefix, privacy: .public)continueWillSendRequest: Continuing fetch task with redirect (fetchIdentifier=\(fetchIdentifier))"
            )
            var handler = completionHandler.take()
            handler(consuming: WebCore.ResourceRequest())
            return
        }

        if m_shouldRestartLoad {
            m_shouldRestartLoad = false

            if let networkLoad = m_networkLoad.get() {
                networkLoad.updateRequestAfterRedirection(&newRequest)
            }

            log.log("\(self.logPrefix, privacy: .public)continueWillSendRequest: Restarting network load")
            restartNetworkLoad(newRequest, completionHandler)
            return
        }

        // FIXME: We should be doing this check when receiving the redirection and not allow about protocol as per fetch spec.
        let newURL = newRequest.urlCopy()
        if !newURL.protocolIsInHTTPFamily() && !newURL.protocolIsAbout() && m_redirectCount > 0 {
            log.error(
                "\(self.logPrefix, privacy: .public)continueWillSendRequest: Failing load because it redirected to a scheme that is not HTTP(S)"
            )
            let message = WTF.String("Redirection to URL with a scheme that is not HTTP(S)")
            didFailLoadingWithError(WebCore.ResourceError(WTF.String(), 0, newURL, message, .AccessControl, .No))
            var handler = completionHandler.take()
            handler(consuming: WebCore.ResourceRequest())
            return
        }

        m_isAllowedToAskUserForCredentials = isAllowedToAskUserForCredentials

        var handler = completionHandler.take()
        if m_isWaitingContinueWillSendRequestForCachedRedirect {
            m_isWaitingContinueWillSendRequestForCachedRedirect = false

            WebKit.LogChannel.NetworkCache().debugLog.log("(NetworkProcess) Retrieving cached redirect")
            log.log(
                "\(self.logPrefix, privacy: .public)continueWillSendRequest: m_isWaitingContinueWillSendRequestForCachedRedirect was set"
            )

            if canUseCachedRedirect(newRequest) {
                retrieveCacheEntry(newRequest)
            } else {
                startNetworkLoad(consuming: newRequest, .Yes)
            }
            handler(consuming: WebCore.ResourceRequest())
            return
        }

        guard m_networkLoad.get() != nil else {
            handler(consuming: WebCore.ResourceRequest())
            return
        }
        log.log("\(self.logPrefix, privacy: .public)continueWillSendRequest: Telling NetworkLoad to proceed with the redirect")

        let parentConnection = WebKit.networkProcessParentConnection()
        if shouldSendResourceLoadMessages() && !newRequest.isNull(), let connection = parentConnection.get() {
            // The network process's messages to the UI process have no destination (AuxiliaryProcess::messageSenderDestinationID).
            Messages.NetworkProcessProxy.sendResourceLoadDidPerformHTTPRedirection(
                connection,
                0,
                webPageProxyID(),
                resourceLoadInfo(),
                m_redirectResponse,
                newRequest
            )
        }
        handler(consuming: newRequest)
    }
}

// The load's service worker (NetworkResourceLoader.h), which C++ holds: a fetch task that a service worker answers, or
// that hands the load back to the network.
extension WebKit.NetworkResourceLoader {
    /// `NetworkResourceLoader::startWithServiceWorker`, after the content filter.
    @cxx
    @implementation
    func continueStartWithServiceWorker(_ request: WebCore.ResourceRequest) {
        assert(WTF.RunLoop.isMain())
        if request.isNull() {
            return
        }

        let log = WebKit.LogChannel.Network().releaseLog
        if m_isDone {
            log.log("\(self.logPrefix, privacy: .public)startWithServiceWorker: Load was cleaned up while waiting, not starting")
            return
        }

        assert(!hasServiceWorkerFetchTask())
        let fetchIdentifier = startServiceWorkerFetchTask(request)
        if fetchIdentifier != 0 {
            log.log(
                "\(self.logPrefix, privacy: .public)startWithServiceWorker: Created a ServiceWorkerFetchTask (fetchIdentifier=\(fetchIdentifier))"
            )
            return
        }

        if abortIfServiceWorkersOnly() {
            return
        }

        startRequest(request)
    }

    /// `NetworkResourceLoader::serviceWorkerDidNotHandle`, given the fetch task's identifier, or 0 without a task.
    @cxx
    @implementation
    func serviceWorkerDidNotHandleFetch(_ fetchIdentifier: UInt64) {
        let log = WebKit.LogChannel.Network().releaseLog
        log.log("\(self.logPrefix, privacy: .public)serviceWorkerDidNotHandle: (fetchIdentifier=\(fetchIdentifier))")

        if abortIfServiceWorkersOnly() {
            return
        }

        guard hasServiceWorkerFetchTask() else {
            start()
            return
        }
        var newRequest = takeServiceWorkerFetchTaskRequest()
        if let networkLoad = m_networkLoad.get() {
            networkLoad.updateRequestAfterRedirection(&newRequest)
        }

        log.log("\(self.logPrefix, privacy: .public)serviceWorkerDidNotHandle: Restarting network load for redirect")
        let ignoreRequest = WebKit.RedirectCompletionHandlerArgument(consuming: WebKit.RedirectCompletionHandler { _ in })
        restartNetworkLoad(newRequest, ignoreRequest)
    }

    /// Aborts the load, if only a service worker may handle it.
    func abortIfServiceWorkersOnly() -> Bool {
        guard m_parameters.serviceWorkersMode == .Only else {
            return false
        }

        WebKit.LogChannel.Network().releaseLog
            .error(
                "\(self.logPrefix, privacy: .public)abortIfServiceWorkersOnly: Aborting load because the service worker did not handle the load and serviceWorkerMode only allows service workers"
            )
        if let connection = messageSenderConnection() {
            Messages.WebResourceLoader.sendServiceWorkerDidNotHandle(connection, coreIdentifier().toUInt64())
        }
        self.abort()
        return true
    }
}

// A response from the network (NetworkResourceLoader.h).
extension WebKit.NetworkResourceLoader {
    /// Gives the load checker's information on the response to the connection, and the HTTPS timing to the session.
    @MainActor
    func recordResponseMetrics() {
        let connection = webProcessConnection
        if m_shouldCaptureExtraNetworkLoadMetrics {
            var information = m_networkLoadChecker.get().takeNetworkLoadInformation()
            information.response = m_response
            connection.addNetworkLoadInformation(coreIdentifier(), information)
        }

        // URL::protocolIs("https"): the secure protocol of the HTTP family.
        let url = m_response.urlCopy()
        guard url.protocolIsInHTTPFamily() && url.protocolIsSecure(), let networkSession = connection.networkSession() else {
            return
        }
        let isNavigation = m_parameters.options.mode == .Navigate
        if let metrics = Optional(fromCxx: NetworkResourceLoaderImpl.responseMetrics(m_response, isNavigation, m_redirectCount)) {
            networkSession.recordHTTPSConnectionTiming(metrics)
        }
    }

    /// Answers a synchronous load with its response or error, the buffer's bytes and the metrics, once.
    @cxx
    @implementation
    func sendReplyToSynchronousRequest(
        _ buffer: WebKit.NetworkCache.FragmentedBufferPtr,
        _ metrics: WebKit.NetworkLoadMetricsBox
    ) {
        let reply = takeSynchronousLoadReply()
        assert(Bool(fromCxx: reply))
        guard Bool(fromCxx: reply) else {
            return
        }

        var result = WebKit.SynchronousLoadResult()
        result.error = takeSynchronousLoadError()
        result.response = takeSynchronousLoadResponse()
        assert(!result.response.isNull() || !result.error.isNull())
        result.response.setDeprecatedNetworkLoadMetrics(consuming: metrics)
        result.data = buffer.get()?.copyData() ?? .init()

        var replyWithResult = WebKit.adaptSynchronousLoadReply(consuming: reply)
        replyWithResult(consuming: result)
    }

    /// Fails a synchronous load with `error`.
    func failSynchronousRequest(_ error: consuming WebCore.ResourceError) {
        setSynchronousLoadError(consuming: error)
        sendReplyToSynchronousRequest(.init(), Self.makeEmptyNetworkLoadMetricsBox())
    }

    /// Answers a synchronous load from the cache with `response` and the entry's buffer.
    func finishSynchronousLoadFromCache(_ response: consuming WebCore.ResourceResponse, _ buffer: WebKit.NetworkCache.FragmentedBufferPtr) {
        setSynchronousLoadResponse(consuming: response)
        sendReplyToSynchronousRequest(buffer, Self.makeEmptyNetworkLoadMetricsBox())
    }

    /// `NetworkResourceLoader::didReceiveResponse`, after the flow control of a broken multipart response, which the
    /// C++ keeps: records the response and its metrics, chooses how its body is buffered, answers a validation request,
    /// and checks the response with the load checker and then the local network access check.
    @cxx
    @implementation
    @MainActor
    func didReceiveResponseWithResponse(
        _ receivedResponse: WebCore.ResourceResponse,
        _ privateRelayed: WebKit.PrivateRelayed,
        _ completionHandler: WebKit.ResponseCompletionHandlerArgument
    ) {
        let log = WebKit.LogChannel.Network().releaseLog
        var reply = completionHandler.take()
        log.log(
            "\(self.logPrefix, privacy: .public)didReceiveResponse: (httpStatusCode=\(receivedResponse.httpStatusCode()), MIMEType=\(receivedResponse.mimeTypeCopy().description, privacy: .public), expectedContentLength=\(receivedResponse.expectedContentLength()), hasCachedEntryForValidation=\(self.hasCacheEntryForValidation() ? 1 : 0))"
        )

        #if ENABLE_CONTENT_FILTERING
        if let contentFilter = m_contentFilter.get(), !contentFilter.continueAfterResponseReceived(receivedResponse) {
            reply(.Ignore)
            return
        }
        #endif

        if isMainResource() {
            didReceiveMainResourceResponse(receivedResponse)
        }

        m_response = receivedResponse
        m_privateRelayed = privateRelayed
        if !m_firstResponseURL.isValid() {
            m_firstResponseURL = m_response.urlCopy()
        }

        recordResponseMetrics()

        let resourceLoadInfo = resourceLoadInfo()
        let isFetchOrXHR = resourceLoadInfo.type == .Fetch || resourceLoadInfo.type == .XMLHTTPRequest
        // 1_048_576 is WTF's `1 * MB`.
        if m_bufferedData.isNull() && m_response.expectedContentLength() > 1_048_576 && isFetchOrXHR
            && Self.isMediaMIMEType(m_response.mimeTypeCopy())
        {
            m_bufferedData.empty()
            m_parameters.maximumBufferingTime = Self.mediaMaximumBufferingTime
        }

        // For multipart/x-mixed-replace didReceiveResponseAsync gets called multiple times and buffering would require
        // special handling.
        if !isSynchronous() && m_response.isMultipart() {
            m_bufferedData.reset()
        }

        if m_response.isMultipart() {
            m_bufferedDataForCache.reset()
            clearCompressionDictionaryInfoForCache()
        }

        updateCacheEntryForValidationIfNeeded()
        if hasCacheEntryForValidation() {
            reply(.Use)
            return
        }

        let error = validateNetworkResponse()
        if !error.isNull() {
            log.error(
                "\(self.logPrefix, privacy: .public)didReceiveResponse: NetworkLoadChecker::validateResponse returned an error (error.domain=\(error.domainCopy().description, privacy: .public), error.code=\(error.errorCode()))"
            )
            failLoadingSoonIfStillLoading(consuming: error)
            reply(.Ignore)
            return
        }

        initializeReportingEndpoints(m_response)

        // The handler holds the loader, as the C++ lambda's protectedThis did, and the box holds the move-only reply.
        let box = NetworkCacheHandlerBox(reply)
        let completion = WebKit.LocalNetworkAccessCompletionHandler { localNetworkAccessError in
            if let error = Optional(fromCxx: localNetworkAccessError) {
                log.error("\(self.logPrefix, privacy: .public)didReceiveResponse: Blocked by Local Network Access check")
                self.failLoadingSoonIfStillLoading(consuming: error)
                box.handler(.Ignore)
                return
            }
            self.continueDidReceiveResponseAfterLocalNetworkAccessCheck(privateRelayed, resourceLoadInfo, box)
        }
        let currentURL = m_networkLoad.get()?.currentRequestURLCopy() ?? m_response.urlCopy()
        checkLocalNetworkAccess(m_parameters.request, currentURL, m_response.ipAddressSpace(), consuming: completion)
    }

    /// `WebLoaderStrategy::mediaMaximumBufferingTime`, a web process constant, pinned by a static_assert in
    /// NetworkResourceLoader.cpp.
    static var mediaMaximumBufferingTime: WTF.Seconds {
        WTF.Seconds(0.05)
    }

    /// Whether `mimeType` starts with `audio/` or `video/` or is `application/octet-stream`, ignoring ASCII case.
    static func isMediaMIMEType(_ mimeType: borrowing WTF.String) -> Bool {
        if mimeType.is8Bit() {
            let characters: Span<UInt8> = WebKit.NetworkCache.latin1Bytes(mimeType)
            return isMediaMIMEType(characters)
        }
        let characters: Span<UInt16> = mimeType.checkedSpan16()
        return isMediaMIMEType(characters)
    }

    static func isMediaMIMEType<CodeUnit: FixedWidthInteger & UnsignedInteger>(_ characters: Span<CodeUnit>) -> Bool {
        let octetStream = "application/octet-stream"
        return startsWithLowercaseASCIIIgnoringASCIICase(characters, "audio/")
            || startsWithLowercaseASCIIIgnoringASCIICase(characters, "video/")
            || (characters.count == octetStream.utf8.count && startsWithLowercaseASCIIIgnoringASCIICase(characters, octetStream))
    }

    /// WTF's `startsWithLettersIgnoringASCIICase`, for a `prefix` of lowercase ASCII: each code unit of `characters` is
    /// folded with `| 0x20`, as `toASCIILowerUnchecked` folds it, so a code unit 0x20 below a `/` or `-` also matches.
    static func startsWithLowercaseASCIIIgnoringASCIICase<CodeUnit: FixedWidthInteger & UnsignedInteger>(
        _ characters: Span<CodeUnit>,
        _ prefix: Swift.String
    ) -> Bool {
        let letters = prefix.utf8.span
        if characters.count < letters.count {
            return false
        }
        for index in letters.indices where characters[index] | 0x20 != CodeUnit(letters[index]) {
            return false
        }
        return true
    }

    /// The revalidation step of `NetworkResourceLoader::didReceiveResponse`, for the held `entry` from `cache`.
    ///
    /// A 304 updates the entry in the cache. A conditional request from the web process gets the 304 with the entry's
    /// resource policies; any other keeps the updated entry, which answers the load when it finishes.
    func didReceiveValidationResponse(_ entry: NetworkCacheEntry, _ cache: NetworkDiskCache, _ impl: NetworkResourceLoaderImpl) {
        let log = WebKit.LogChannel.Network().releaseLog
        let validationSucceeded = m_response.httpStatusCode() == WebCore.httpStatus304NotModified
        let wasOriginalRequestConditional = m_parameters.request.isConditional()
        log.log(
            "\(self.logPrefix, privacy: .public)didReceiveResponse: Received revalidation response (validationSucceeded=\(validationSucceeded ? 1 : 0), wasOriginalRequestConditional=\(wasOriginalRequestConditional ? 1 : 0))"
        )
        guard validationSucceeded else {
            return
        }
        let updatedEntry = cache.update(m_parameters.request, entry, m_response, m_privateRelayed)
        let cachedResponse = updatedEntry.response()
        if webProcessConnection.compressionDictionaryEnabled() {
            processUseAsDictionaryHeader(cachedResponse)
            storeCompressionDictionaryIfNeeded(cachedResponse, consuming: updatedEntry.buffer())
        }
        // If the request was conditional then this revalidation was not triggered by the network cache and we pass
        // the 304 response to WebCore.
        guard wasOriginalRequestConditional else {
            impl.setCacheEntryForValidation(updatedEntry)
            return
        }
        // Add CORP header to the 304 response if previously set to avoid being blocked by load checker due to COEP.
        let crossOriginResourcePolicy = cachedResponse.httpHeaderField(.CrossOriginResourcePolicy)
        if !crossOriginResourcePolicy.isEmpty() {
            m_response.setHTTPHeaderField(.CrossOriginResourcePolicy, crossOriginResourcePolicy)
        }
        let crossOriginEmbedderPolicy = cachedResponse.httpHeaderField(.CrossOriginEmbedderPolicy)
        if !crossOriginEmbedderPolicy.isEmpty() {
            m_response.setHTTPHeaderField(.CrossOriginEmbedderPolicy, crossOriginEmbedderPolicy)
        }
    }

    /// `NetworkResourceLoader::continueDidReceiveResponseAfterLocalNetworkAccessCheck`: the checks that can still
    /// refuse the response, then its delivery to the web process, whose answer a main resource waits for.
    func continueDidReceiveResponseAfterLocalNetworkAccessCheck(
        _ privateRelayed: WebKit.PrivateRelayed,
        _ resourceLoadInfo: WebKit.ResourceLoadInfo,
        _ box: NetworkCacheHandlerBox<WebKit.ResponseCompletionHandler>
    ) {
        let log = WebKit.LogChannel.Network().releaseLog
        recordLocalNetworkAccessFrame(webProcessConnection, m_response)

        if isMainResource() && shouldInterruptLoadForCSPFrameAncestorsOrXFrameOptions(m_response) {
            log.error(
                "\(self.logPrefix, privacy: .public)didReceiveResponse: Interrupting main resource load due to CSP frame-ancestors or X-Frame-Options"
            )
            let response = sanitizeResponseIfPossible(m_response, .CrossOriginSafe)
            if let connection = messageSenderConnection() {
                Messages.WebResourceLoader.sendStopLoadingAfterXFrameOptionsOrContentSecurityPolicyDenied(
                    connection,
                    messageSenderDestinationID(),
                    response
                )
            }
            box.handler(.Ignore)
            return
        }

        // https://html.spec.whatwg.org/multipage/origin.html#check-a-global-object's-embedder-policy
        if shouldInterruptWorkerLoadForCrossOriginEmbedderPolicy(m_response) {
            log.error(
                "\(self.logPrefix, privacy: .public)didReceiveResponse: Interrupting worker load due to Cross-Origin-Opener-Policy"
            )
            failLoadingSoonIfStillLoading(
                consuming: Self.webKitInternalAccessControlError(
                    m_response.urlCopy(),
                    "Worker load was blocked by Cross-Origin-Embedder-Policy"
                )
            )
            box.handler(.Ignore)
            return
        }

        if let error = Optional(fromCxx: doCrossOriginOpenerHandlingOfResponse(m_response)) {
            log.error("\(self.logPrefix, privacy: .public)didReceiveResponse: Interrupting load due to Cross-Origin-Opener-Policy")
            failLoadingSoonIfStillLoading(consuming: error)
            box.handler(.Ignore)
            return
        }

        // https://fetch.spec.whatwg.org/#http-network-compression-dictionary-fetch
        // To be added with https://github.com/whatwg/fetch/pull/1854
        //
        // 15. If codings is null or does not contain `dcb` or `dcz`, then return response.
        // A load that was never eligible handed the network layer no dictionary, so it decoded nothing
        // and the codings have to be left alone for the consumer to reject.
        if wasDecodedWithCompressionDictionary(m_response) {
            // 16. If request's response tainting is "opaque", then return a network error.
            if m_response.tainting() == .Opaque {
                log.error(
                    "\(self.logPrefix, privacy: .public)didReceiveResponse: Blocking load because a compression dictionary was used with an opaque response tainting."
                )
                failLoadingSoonIfStillLoading(
                    consuming: Self.webKitInternalAccessControlError(
                        m_response.urlCopy(),
                        "Load was blocked because a compression dictionary was used with an opaque response tainting."
                    )
                )
                box.handler(.Ignore)
                return
            }

            // 17-21. The network library was handed the hash and decodes the body itself, so there is no
            //        Available-Dictionary header on the request here to validate against.

            // 22. Delete `Content-Encoding` from response's header list.
            m_response.removeHTTPHeaderField(.ContentEncoding)
        }

        // The handler holds the loader, as the C++ lambda's protectedThis did.
        let clearSiteDataCompletion = WTF.VoidCompletionHandler {
            self.continueDidReceiveResponseAfterClearSiteData(privateRelayed, resourceLoadInfo, box)
        }
        processClearSiteDataHeader(m_response, consuming: clearSiteDataCompletion)
    }

    /// The rest of `continueDidReceiveResponseAfterLocalNetworkAccessCheck`, once the response's Clear-Site-Data
    /// header is processed.
    func continueDidReceiveResponseAfterClearSiteData(
        _ privateRelayed: WebKit.PrivateRelayed,
        _ resourceLoadInfo: WebKit.ResourceLoadInfo,
        _ box: NetworkCacheHandlerBox<WebKit.ResponseCompletionHandler>
    ) {
        let log = WebKit.LogChannel.Network().releaseLog
        if webProcessConnection.compressionDictionaryEnabled() {
            processUseAsDictionaryHeader(m_response)
        }

        var response = sanitizeResponseIfPossible(m_response, .CrossOriginSafe)
        if isSynchronous() {
            log.log("\(self.logPrefix, privacy: .public)didReceiveResponse: Using response for synchronous load")
            setSynchronousLoadResponse(consuming: response)
            box.handler(.Use)
            return
        }

        if isCrossOriginPrefetch() {
            log.log("\(self.logPrefix, privacy: .public)didReceiveResponse: Using response for cross-origin prefetch")
            // A byte search on purpose: Swift's String.contains compares by canonical equivalence, and a Latin-1
            // character past ASCII takes UTF-8 bytes of 0x80 and above, so the ASCII bytes of "Cookie" are found exactly
            // where String::contains("Cookie"_s) finds them.
            if response.httpHeaderField(.Vary).description.utf8.contains("Cookie".utf8) {
                log.log("\(self.logPrefix, privacy: .public)didReceiveResponse: Canceling cross-origin prefetch for Vary: Cookie")
                self.abort()
                box.handler(.Ignore)
                return
            }
            box.handler(.Use)
            return
        }

        // We wait to receive message NetworkResourceLoader::ContinueDidReceiveResponse before continuing a load for
        // a main resource because the embedding client must decide whether to allow the load.
        let willWaitForContinueDidReceiveResponse = isMainResource()
        log.log(
            "\(self.logPrefix, privacy: .public)didReceiveResponse: Sending WebResourceLoader::DidReceiveResponse IPC (willWaitForContinueDidReceiveResponse=\(willWaitForContinueDidReceiveResponse ? 1 : 0))"
        )
        setIsFromPrevalentDomainIfNeeded(&response)
        sendDidReceiveResponseWithPotentialProcessSwap(response, privateRelayed, willWaitForContinueDidReceiveResponse)

        let parentConnection = WebKit.networkProcessParentConnection()
        if shouldSendResourceLoadMessages(), let connection = parentConnection.get() {
            // The network process's messages to the UI process have no destination (AuxiliaryProcess::messageSenderDestinationID).
            Messages.NetworkProcessProxy.sendResourceLoadDidReceiveResponse(
                connection,
                0,
                webPageProxyID(),
                resourceLoadInfo,
                response
            )
        }

        if willWaitForContinueDidReceiveResponse {
            // The C++ moves the reply out of the box, which keeps an empty handler.
            appendResponseCompletionHandler(&box.handler)
            return
        }

        if m_isKeptAlive {
            log.log("\(self.logPrefix, privacy: .public)didReceiveResponse: Ignoring response because of keepalive option")
            box.handler(.Ignore)
            return
        }

        log.log("\(self.logPrefix, privacy: .public)didReceiveResponse: Using response")
        box.handler(.Use)
    }

    /// An access control error of WebKit's internal domain, for `url`.
    static func webKitInternalAccessControlError(_ url: WTF.URL, _ message: Swift.String) -> WebCore.ResourceError {
        WebCore.ResourceError(
            // WebCore's errorDomainWebKitInternal, which imports as unsafe (an ASCIILiteral holds a pointer).
            // Pinned by a static_assert in NetworkResourceLoader.cpp.
            WTF.String("WebKitInternal"),
            0,
            url,
            WTF.String(message),
            .AccessControl
        )
    }
}

extension WebKit.NetworkResourceLoader {
    // The loader's connection to its web process.
    fileprivate var webProcessConnection: WebKit.NetworkConnectionToWebProcess {
        connectionToWebProcess()
    }

    /// Whether the session's service worker server has yet to read the request's top origin's registrations from disk.
    ///
    /// A session with no server has nothing to import.
    @MainActor
    func needsServiceWorkerRegistrationsImport(_ request: borrowing WebCore.ResourceRequest) -> Bool {
        guard let server = webProcessConnection.networkSession()?.serviceWorkerServerIfCreated else {
            return false
        }
        return !server.isImportCompletedForOrigin(m_parameters.topOriginForServiceWorkers(request))
    }

    /// Has the session's service worker server import the request's top origin's registrations, then calls the handler.
    ///
    /// A session with no server calls it at once.
    @MainActor
    func importServiceWorkerRegistrations(
        _ request: borrowing WebCore.ResourceRequest,
        consuming completionHandler: consuming WTF.VoidCompletionHandler
    ) {
        guard let server = webProcessConnection.networkSession()?.serviceWorkerServerIfCreated else {
            completionHandler()
            return
        }
        server.importRegistrationsForOrigin(m_parameters.topOriginForServiceWorkers(request), consuming: completionHandler)
    }
}

extension WebKit.NetworkSession {
    // The session's service worker server, if it has created one.
    fileprivate var serviceWorkerServerIfCreated: WebCore.SWServer? {
        // Safety: the session holds its server for its lifetime, and Swift retains the reference it returns.
        unsafe swServer()
    }
}

extension WebKit.NetworkConnectionToWebProcess {
    // Copied out while the caller holds the connection, which owns its preferences.
    fileprivate var sharedPreferencesForWebProcessCopy: WebKit.SharedPreferencesForWebProcess {
        #if compiler(>=6.2) && hasFeature(ImportUnsafeCxxMethodsAsAlwaysUnsafe)
        unsafe sharedPreferencesForWebProcessValue().pointee
        #else
        unsafe __sharedPreferencesForWebProcessValueUnsafe().pointee
        #endif
    }
}

extension WebKit.NetworkResourceLoader {
    /// `WebCore::SecurityOrigin::isPotentiallyTrustworthy` of the origin of `url`.
    static func isPotentiallyTrustworthy(_ url: borrowing WTF.URL) -> Bool {
        let originReference = WebCore.SecurityOrigin.create(url)
        return originReference.get().isPotentiallyTrustworthy()
    }

    /// Whether a redirected request is matched against the service worker registrations again: a navigation always
    /// is, and a worker or shared worker is when a service worker loaded it.
    func shouldTryToMatchRegistrationOnRedirection() -> Bool {
        if m_parameters.options.mode == .Navigate {
            return true
        }
        let destination = m_parameters.options.destination
        return hasServiceWorkerFetchTask() && (destination == .Worker || destination == .Sharedworker)
    }

    /// `WebCore::obtainCrossOriginEmbedderPolicy` for a response with no script execution context, as the network
    /// process has none.
    fileprivate static func obtainCrossOriginEmbedderPolicy(
        _ response: borrowing WebCore.ResourceResponse,
        _ isSecureContext: WebCore.IsSecureContext,
        _ credentiallessSupport: WebCore.CredentiallessSupport
    ) -> WebCore.CrossOriginEmbedderPolicy {
        // Safety: the context pointer, which imports as unsafe, is null, and the C++ reads it only when it is not.
        unsafe WebCore.obtainCrossOriginEmbedderPolicy(response, isSecureContext, credentiallessSupport, nil)
    }

    /// `WebCore::parseXFrameOptionsHeader` of a header the caller holds.
    private static func parseXFrameOptionsHeader(_ header: borrowing WTF.String) -> WebCore.XFrameOptionsDisposition {
        // Safety: the view is of `header`, which the caller holds for the call, and the result keeps nothing of it.
        unsafe WebCore.parseXFrameOptionsHeader(WTF.StringView(header))
    }
}

// MARK: Local network access

extension WebKit.NetworkResourceLoader {
    /// Checks a connection made for this load against Local Network Access.
    ///
    /// The connection is to `currentURL` for `request`, in `connectionAddressSpace`. Answers `completionHandler` with
    /// nothing when the load may go on, else with the error that blocks it, after a console message naming it; a load
    /// that needs the user's permission asks the session first.
    func checkLocalNetworkAccess(
        _ request: borrowing WebCore.ResourceRequest,
        _ currentURL: WTF.URL,
        _ connectionAddressSpace: WebCore.IPAddressSpace,
        consuming completionHandler: consuming WebKit.LocalNetworkAccessCompletionHandler
    ) {
        let box = NetworkCacheHandlerBox(completionHandler)
        let connection = webProcessConnection
        guard WebCore.canDetermineConnectionAddressSpace(), connection.localNetworkAccessEnabled() else {
            box.handler(WebKit.OptionalResourceError())
            return
        }

        // A web process can label any load as a main frame load, so only trust the label for a load that started at
        // its own validated first party.
        let originalRequest = m_parameters.request
        if isMainFrameLoad()
            && WebCore.RegistrableDomain(originalRequest.urlCopy())
                == WebCore.RegistrableDomain(originalRequest.firstPartyForCookiesCopy())
        {
            box.handler(WebKit.OptionalResourceError())
            return
        }

        guard let networkSession = connection.networkSession() else {
            box.handler(WebKit.OptionalResourceError())
            return
        }

        var clientAddressSpace = m_parameters.clientAddressSpace
        var clientIsSecureContext = m_parameters.clientIsSecureContext
        var localNetworkAllowedByPermissionsPolicy = m_parameters.localNetworkAllowedByPermissionsPolicy
        var loopbackNetworkAllowedByPermissionsPolicy = m_parameters.loopbackNetworkAllowedByPermissionsPolicy
        var sourceOrigin = m_parameters.sourceOrigin.get().map { Self.originData($0) } ?? WebCore.SecurityOriginData()
        var topOrigin = m_parameters.topOrigin.get().map { Self.originData($0) } ?? WebCore.SecurityOriginData()

        // A frame navigation is judged against the document that initiated it, not the one being navigated away from.
        let requester = isMainResource() ? Optional(fromCxx: m_parameters.navigationRequester) : nil
        if isMainResource() {
            if let requester {
                clientAddressSpace = requester.policyContainer.ipAddressSpace
                clientIsSecureContext = requester.isSecureContext
                localNetworkAllowedByPermissionsPolicy = requester.localNetworkAllowedByPermissionsPolicy
                loopbackNetworkAllowedByPermissionsPolicy = requester.loopbackNetworkAllowedByPermissionsPolicy
                sourceOrigin = Self.originData(requester.securityOrigin.get())
                topOrigin = Self.originData(requester.topOrigin.get())
            } else {
                clientAddressSpace = .Public
                clientIsSecureContext = false
            }
        }

        var clientConnection: WebKit.NetworkConnectionToWebProcess? = connection
        // Not CxxOptional's value, which the MSVC STL breaks here (processIdentifierValue, AuxiliaryProcess.h).
        if let requester, requester.processIdentifier.has_value() {
            let requesterProcess = WebKit.processIdentifierValue(requester.processIdentifier)
            if requesterProcess.toUInt64() != connection.webProcessIdentifier().toUInt64() {
                // The loader runs on the main run loop only (NetworkResourceLoader::startRequest asserts it), and the
                // network process is main-actor, so this enters the main actor in place. The connection is assigned out,
                // as a non-Sendable result cannot leave assumeIsolated.
                MainActor.assumeIsolated {
                    let networkProcess = WebKit.NetworkProcess.singleton()
                    if networkProcess.allowsWebPageProxyIdentifier(requesterProcess, .init(webPageProxyID())) {
                        clientConnection = networkProcess.protectedWebProcessConnection(requesterProcess).get()
                    }
                }
            }
        }
        var record: WebKit.NetworkConnectionToWebProcess.LocalNetworkAccessFrameRecord? = nil
        if let clientConnection {
            if !isMainResource() {
                record = Optional(
                    fromCxx: clientConnection.localNetworkAccessFrameRecord(m_parameters.webFrameID, m_parameters.parentFrameID)
                )
            } else if let requester, let frameID = Optional(fromCxx: requester.frameID) {
                record = Optional(
                    fromCxx: clientConnection.localNetworkAccessFrameRecord(frameID, WebKit.NetworkLoaderOptionalFrameIdentifier())
                )
            }
        }
        let matchingRecord = record.flatMap { $0.origin == sourceOrigin ? $0 : nil }
        if matchingRecord == nil {
            sourceOrigin = WebCore.SecurityOriginData.createOpaque()
        }
        let recordedAddressSpace: WebCore.IPAddressSpace =
            if let matchingRecord, matchingRecord.addressSpace != .Unknown { matchingRecord.addressSpace } else { .Public }
        if WebCore.isLessPublicThan(clientAddressSpace, recordedAddressSpace) {
            clientAddressSpace = recordedAddressSpace
        }

        // RegistrableDomain of an origin names an origin without a host differently from the C++'s
        // uncheckedCreateFromHost, but both are empty, which is all the check reads of such a domain.
        let topOriginDomain = WebCore.RegistrableDomain(topOrigin)
        let topOriginIsAllowed =
            !topOrigin.isOpaque() && !topOriginDomain.isEmpty()
            && MainActor.assumeIsolated({
                WebKit.NetworkProcess.singleton().allowsFirstPartyForCookies(connection.webProcessIdentifier(), topOriginDomain)
            })
        clientIsSecureContext =
            clientIsSecureContext && topOriginIsAllowed && WebCore.shouldTreatAsPotentiallyTrustworthy(sourceOrigin.toURL())

        var clientOrigin = WebCore.ClientOrigin()
        clientOrigin.topOrigin = topOrigin
        clientOrigin.clientOrigin = sourceOrigin
        let requirement = WebCore.checkLocalNetworkAccess(
            request,
            currentURL,
            connectionAddressSpace,
            clientAddressSpace,
            clientIsSecureContext,
            clientOrigin,
            localNetworkAllowedByPermissionsPolicy,
            loopbackNetworkAllowedByPermissionsPolicy
        )

        // The handler holds the loader, as the C++ lambda's protectedThis did.
        let finish = { (localNetworkAccessError: WebKit.OptionalResourceError) in
            // A rejected fetch surfaces as a bare TypeError, so the reason would otherwise be invisible.
            if let error = Optional(fromCxx: localNetworkAccessError) {
                self.sendConsoleMessage(
                    .Security,
                    .Error,
                    WTF.String(
                        "Blocked a local network request to '\(currentURL.stringCenterEllipsizedToLength().description)' because \(error.localizedDescriptionCopy().description)."
                    )
                )
            }
            box.handler(localNetworkAccessError)
        }

        guard requirement.has_value() else {
            finish(.init(WebKit.expectedErrorOf(requirement) as WebCore.ResourceError))
            return
        }
        let requirementValue = WebKit.expectedValueOf(requirement) as WebCore.LocalNetworkAccessRequirement
        if requirementValue == .None {
            finish(WebKit.OptionalResourceError())
            return
        }

        let url = request.urlCopy()
        let parentConnection = WebKit.networkProcessParentConnection()
        guard let connection = parentConnection.get() else {
            preconditionFailure("a local network access permission request without a UI process connection")
        }
        // The network process's messages to the UI process have no destination (AuxiliaryProcess::messageSenderDestinationID).
        Messages.NetworkProcessProxy.sendRequestLocalNetworkAccessPermission(
            connection,
            0,
            networkSession.sessionID(),
            webPageProxyID(),
            clientOrigin,
            connectionAddressSpace,
            consuming: WebKit.NetworkLoaderPermissionStateCompletionHandler { state in
                finish(WebCore.localNetworkAccessPermissionError(url, state))
            }
        )
    }
}

// MARK: Service worker fetch task

extension WebKit.NetworkResourceLoader {
    fileprivate func hasServiceWorkerFetchTask() -> Bool {
        m_serviceWorkerFetchTask.get() != nil
    }

    /// Cancels the service worker fetch task, if any, and gives its fetch identifier, or 0 without a task.
    fileprivate func cancelServiceWorkerFetchTask() -> UInt64 {
        guard let task = m_serviceWorkerFetchTask.get() else {
            return 0
        }
        m_serviceWorkerFetchTask = .init()
        let fetchIdentifier = task.fetchIdentifier().toUInt64()
        task.cancelFromClient()
        return fetchIdentifier
    }

    /// Continues the service worker fetch task, if any, with its response, and gives its fetch identifier, or 0
    /// without a task.
    fileprivate func continueServiceWorkerFetchTask() -> UInt64 {
        guard let task = m_serviceWorkerFetchTask.get() else {
            return 0
        }
        let fetchIdentifier = task.fetchIdentifier().toUInt64()
        task.continueDidReceiveFetchResponse()
        return fetchIdentifier
    }

    /// Continues the service worker fetch task, if any, with the redirected request, and gives its fetch identifier,
    /// or 0 without a task.
    fileprivate func continueServiceWorkerFetchTaskWith(_ request: WebCore.ResourceRequest) -> UInt64 {
        guard let task = m_serviceWorkerFetchTask.get() else {
            return 0
        }
        let fetchIdentifier = task.fetchIdentifier().toUInt64()
        task.continueFetchTaskWith(request)
        return fetchIdentifier
    }

    /// Makes a fetch task for `request`, if a service worker handles it, which replaces the network load and any
    /// earlier task, and gives its fetch identifier, or 0 without a task.
    fileprivate func startServiceWorkerFetchTask(_ request: WebCore.ResourceRequest) -> UInt64 {
        let newTask = webProcessConnection.createFetchTask(self, request)
        guard let task = newTask.get() else {
            return 0
        }
        let fetchIdentifier = task.fetchIdentifier().toUInt64()
        if let networkLoad = m_networkLoad.get() {
            m_networkLoad = .init()
            networkLoad.clearClient()
        }
        let previousTask = m_serviceWorkerFetchTask.get()
        m_serviceWorkerFetchTask = newTask
        previousTask?.cancelFromClient()
        return fetchIdentifier
    }

    /// The fetch task's current request, which the loader takes with the task.
    fileprivate func takeServiceWorkerFetchTaskRequest() -> WebCore.ResourceRequest {
        guard let task = m_serviceWorkerFetchTask.get() else {
            return WebCore.ResourceRequest()
        }
        m_serviceWorkerFetchTask = .init()
        return task.takeRequest()
    }

    /// The fetch task's start, if any, as the metrics' fetch start.
    fileprivate func setServiceWorkerFetchStart(_ metrics: inout WebCore.NetworkLoadMetrics) {
        if let task = m_serviceWorkerFetchTask.get() {
            metrics.fetchStart = task.startTime()
        }
    }

    /// Forgets the service worker registration and starts its timings again, for a redirect a service worker may
    /// handle.
    fileprivate func resetServiceWorkerRegistration() {
        m_serviceWorkerRegistration = .init()
        m_serviceWorkerTiming = .init(WebKit.ServiceWorkerTimingInfo())
    }
}

extension WebKit.NetworkResourceLoader {
    /// Sends `response` to the web process, unless the navigation it answers may go to another process, which
    /// `considerProcessSwapForNavigationResponse` then asks the UI process about.
    func sendDidReceiveResponseWithPotentialProcessSwap(
        _ response: borrowing WebCore.ResourceResponse,
        _ privateRelayed: WebKit.PrivateRelayed,
        _ needsContinueDidReceiveResponseMessage: Bool
    ) {
        if let timing = Optional(fromCxx: m_serviceWorkerTiming) {
            if let connection = messageSenderConnection() {
                Messages.WebResourceLoader.sendSetServiceWorkerTimingInfo(connection, messageSenderDestinationID(), timing)
            }
        }

        var decision = WebCore.BrowsingContextGroupSwitchDecision.StayInGroup
        var shouldConsiderProcessSwapForEnhancedSecurity = false
        var shouldConsiderProcessSwapForDocumentIsolationPolicy = false
        // Later responses, such as the parts of a multipart response, go to the process of the first.
        let isFirstResponse = !m_didSendResponse
        m_didSendResponse = true

        if !webProcessConnection.usesSingleWebProcess() {
            if let result = m_currentCoopEnforcementResult.value {
                decision = NetworkResourceLoaderImpl.browsingContextGroupSwitchDecision(
                    result.needsBrowsingContextGroupSwitch,
                    result.crossOriginOpenerPolicy.value
                )
            }
            // URL::protocolIs("http"): the protocol of the HTTP family that is not secure.
            let url = response.urlCopy()
            shouldConsiderProcessSwapForEnhancedSecurity =
                decision == .StayInGroup
                && m_parameters.shouldConsiderEnhancedSecurityForInsecureResponse
                && Bool(fromCxx: m_parameters.navigationID)
                && url.protocolIsInHTTPFamily() && !url.protocolIsSecure()
                && !Self.hostIsLocalHostOrLoopbackIPAddress(url)
            if decision == .StayInGroup && !shouldConsiderProcessSwapForEnhancedSecurity && isFirstResponse {
                shouldConsiderProcessSwapForDocumentIsolationPolicy = self.shouldConsiderProcessSwapForDocumentIsolationPolicy(
                    response
                )
            }
        }

        guard
            shouldConsiderProcessSwapForEnhancedSecurity || shouldConsiderProcessSwapForDocumentIsolationPolicy
                || decision != .StayInGroup
        else {
            if let connection = messageSenderConnection() {
                Messages.WebResourceLoader.sendDidReceiveResponse(
                    connection,
                    messageSenderDestinationID(),
                    response,
                    privateRelayed,
                    needsContinueDidReceiveResponseMessage,
                    computeResponseMetrics(response)
                )
            }
            return
        }

        let reason: WebCore.NavigationResponseProcessSwapReason =
            shouldConsiderProcessSwapForDocumentIsolationPolicy
            ? .DocumentIsolationPolicy : shouldConsiderProcessSwapForEnhancedSecurity ? .EnhancedSecurity : .COOP
        considerProcessSwapForNavigationResponse(response, privateRelayed, needsContinueDidReceiveResponseMessage, decision, reason)
    }

    // SecurityOrigin::isLocalHostOrLoopbackIPAddress of the URL's host, read by position: host() is a view.
    static func hostIsLocalHostOrLoopbackIPAddress(_ url: borrowing WTF.URL) -> Bool {
        let hostStart = url.hostStart()
        let hostEnd = url.hostEnd()
        let host = hostEnd > hostStart ? url.stringCopy().substring(hostStart, hostEnd - hostStart) : WTF.String()
        return WebCore.ContentSecurityPolicyCallbacks.isLocalHostOrLoopbackIPAddress(host)
    }

    /// Hands the attribution trigger data a redirect gave, if any, to the session's private click measurement.
    @MainActor
    func handlePrivateClickMeasurementConversion(
        _ attributionTriggerData: consuming WebCore.PrivateClickMeasurement.OptionalAttributionTriggerData,
        _ requestURL: borrowing WTF.URL,
        _ redirectRequest: borrowing WebCore.ResourceRequest
    ) {
        guard let triggerData = Optional(fromCxx: attributionTriggerData),
            let networkSession = WebKit.NetworkProcess.singleton().networkSession(sessionID())
        else {
            return
        }
        let attributedBundleIdentifier = m_networkLoad.get()?.attributedBundleIdentifier(webPageProxyID()) ?? WTF.String()
        networkSession.handlePrivateClickMeasurementConversion(
            consuming: triggerData,
            requestURL,
            redirectRequest,
            consuming: attributedBundleIdentifier
        )
    }
}

// The policy headers of the response the loader answers with.
extension WebKit.NetworkResourceLoader {
    /// The endpoints the response's Reporting-Endpoints header names, which the loader's reports are sent to.
    ///
    /// Only Swift calls it, so C++ declares none.
    func initializeReportingEndpoints(_ response: borrowing WebCore.ResourceResponse) {
        let reportingEndpoints = response.httpHeaderField(.ReportingEndpoints)
        if !reportingEndpoints.isEmpty() {
            m_reportingEndpoints = WebCore.ReportingScope.parseReportingEndpointsFromHeader(
                reportingEndpoints,
                response.urlCopy()
            )
        }
    }
}

// The load checker's answer for the response the network sent.
extension WebKit.NetworkResourceLoader {
    /// The load checker's error for the loader's response, or a null error when the response passes.
    ///
    /// The checker can taint the response, as the C++ it calls takes it by reference, and a response that fails the
    /// timing allow check marks the network load. Only Swift calls it, so C++ declares none.
    func validateNetworkResponse() -> WebCore.ResourceError {
        let checker = m_networkLoadChecker.get()
        let error: WebCore.ResourceError
        if let networkLoad = m_networkLoad.get() {
            error = checker.validateResponse(networkLoad.currentRequestCopy(), &m_response)
        } else {
            error = checker.validateResponse(m_parameters.request, &m_response)
        }
        if !error.isNull() {
            return error
        }
        if let networkLoad = m_networkLoad.get(), checker.timingAllowFailedFlag() {
            networkLoad.setTimingAllowFailedFlag()
        }
        return WebCore.ResourceError()
    }
}
