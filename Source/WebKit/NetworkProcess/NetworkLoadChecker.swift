// Copyright (C) 2018-2025 Apple Inc. All rights reserved.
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

/// A load check's own state, and the sequence of its checks.
///
/// Its C++ entry, `NetworkLoadChecker`, keeps the objects Swift does not hold (the origins, the content security
/// policy, the scheme registry, the content rule lists and the CORS preflight) and the state C++ reads by reference.
/// A check is called with the entry, which this asks the questions on those objects and has run the steps on them,
/// and calls its handler once, with the request to load, a redirection of it or the error the load fails with.
@_expose(Cxx)
public final class NetworkLoadCheckerImpl {
    private let mode: WebCore.FetchOptions.Mode
    private let credentials: WebCore.FetchOptions.Credentials
    private let redirect: WebCore.FetchOptions.Redirect
    private let preflightPolicy: WebCore.PreflightPolicy
    private let shouldCaptureExtraNetworkLoadMetrics: Bool
    private let isMainFrameLoad: Bool
    private var storedCredentialsPolicy: WebCore.StoredCredentialsPolicy
    private var isSameOriginRequest: Bool
    private var redirectCount = 0
    private var firstRequestHeaders = WebCore.HTTPHeaderMap()
    // The headers the load's client made the request with, which the CORS checks judge.
    private var originalRequestHeaders: WebCore.HTTPHeaderMap
    // The load's origin as its errors and timing-allow check name it, or nil when it has none: "null" once opaque.
    private var origin: WTF.String?
    private var isSimpleRequest = true
    private var crossOriginEmbedderPolicy = WebCore.CrossOriginEmbedderPolicy()
    private var parentCrossOriginEmbedderPolicy = WebCore.CrossOriginEmbedderPolicy()
    private var documentIsolationPolicy = WebCore.DocumentIsolationPolicy()
    private var timingAllowFailedFlag = false
    // Remembers each redirect's opt-in so the whole chain can be judged once the destination is known.
    private var navigationTimingAllowValuesList = WebKit.NavigationTimingAllowValuesList()
    // https://fetch.spec.whatwg.org/#concept-request-tainted-origin
    private var hasCrossOriginRedirectTaint = false
    private var loadInformation = WebCore.NetworkLoadInformation()
    private var checksContentExtensions = false
    // https://fetch.spec.whatwg.org/#navigation-tao-check
    private var passedNavigationTAOCheck = false

    /// A check's state, from the load's fixed options, its client's request headers, its origin (null when it has
    /// none) and whether its first request is to that origin.
    public init(
        _ options: consuming WebCore.FetchOptions,
        _ preflightPolicy: WebCore.PreflightPolicy,
        _ shouldCaptureExtraNetworkLoadMetrics: Bool,
        _ isMainFrameLoad: Bool,
        _ originalRequestHeaders: consuming WebCore.HTTPHeaderMap,
        _ origin: consuming WTF.String,
        _ isSameOriginRequest: Bool
    ) {
        self.originalRequestHeaders = originalRequestHeaders
        self.origin = origin.isNull() ? nil : origin
        mode = options.mode
        credentials = options.credentials
        redirect = options.redirect
        self.preflightPolicy = preflightPolicy
        self.shouldCaptureExtraNetworkLoadMetrics = shouldCaptureExtraNetworkLoadMetrics
        self.isMainFrameLoad = isMainFrameLoad
        self.isSameOriginRequest = isSameOriginRequest
        switch options.credentials {
        case .Include:
            storedCredentialsPolicy = .Use
        case .SameOrigin:
            storedCredentialsPolicy = isSameOriginRequest ? .Use : .DoNotUse
        case .Omit:
            storedCredentialsPolicy = .DoNotUse
        @unknown default:
            preconditionFailure("A fetch's credentials mode is Include, SameOrigin or Omit")
        }
    }

    /// A load's first request: runs its checks, and calls `handler` once.
    public func check(
        _ entry: WebKit.NetworkLoadChecker,
        _ request: consuming WebCore.ResourceRequest,
        _ handler: WebKit.NetworkLoadCheckHandlerArgument
    ) {
        if shouldCaptureExtraNetworkLoadMetrics {
            loadInformation.request = copy request
        }
        firstRequestHeaders = request.httpHeaderFieldsCopy()
        // Only a main frame load makes a synthetic redirect from the request it started with.
        let completion = NetworkLoadCheckCompletion(
            handler.take(),
            isMainFrameLoad ? copy request : WebCore.ResourceRequest()
        )
        checkRequest(entry, request, completion)
    }

    /// A redirection of the load: validates the redirect response, runs the redirection's checks, and calls `handler`
    /// once with the request, the redirect request and the redirect response, or the error the load fails with.
    public func checkRedirection(
        _ entry: WebKit.NetworkLoadChecker,
        _ request: consuming WebCore.ResourceRequest,
        _ redirectRequest: consuming WebCore.ResourceRequest,
        _ redirectResponse: consuming WebCore.ResourceResponse,
        _ handler: WebKit.NetworkLoadCheckHandlerArgument
    ) {
        let completion = NetworkLoadCheckCompletion(
            handler.take(),
            isMainFrameLoad ? copy redirectRequest : WebCore.ResourceRequest()
        )

        let validation = validateResponse(entry, copy request, redirectResponse)
        let redirectResponse = validation.response
        let redirectResponseURL = redirectResponse.urlCopy()
        let redirectURL = redirectRequest.urlCopy()
        if !validation.error.isNull() {
            completion.finish(
                error: accessControlRefusal(
                    redirectResponseURL,
                    WTF.String("Cross-origin redirection to "),
                    redirectURL.stringCopy(),
                    WTF.String(" denied by Cross-Origin Resource Sharing policy: "),
                    validation.error.localizedDescriptionCopy()
                )
            )
            return
        }
        completion.redirection = (copy request, copy redirectResponse)

        if redirect == .Error {
            completion.finish(
                error: accessControlRefusal(
                    redirectResponseURL,
                    WTF.String("Not allowed to follow a redirection while loading "),
                    redirectResponseURL.stringCopy()
                )
            )
            return
        }
        if redirect == .Manual {
            completion.finish(request: redirectRequest)
            return
        }

        // FIXME: We should check that redirections are only HTTP(s) as per fetch spec.
        // See https://github.com/whatwg/fetch/issues/393

        if mode == .Cors {
            let redirectSourceIsSameOrigin = entry.urlIsSameOrigin(request.urlCopy())
            if !isSameOriginRequest || !redirectSourceIsSameOrigin {
                let location = WebKit.NetworkLoadChecker.redirectLocation(redirectResponse)
                if !entry.isCORSEnabledScheme(location) {
                    completion.finish(
                        error: accessControlRefusal(
                            redirectResponseURL,
                            WTF.String("Cross-origin redirection to "),
                            redirectURL.stringCopy(),
                            WTF.String(
                                " denied by Cross-Origin Resource Sharing policy: not allowed to follow a cross-origin CORS redirection with non CORS scheme"
                            )
                        )
                    )
                    return
                }
                if location.hasCredentials() {
                    completion.finish(
                        error: accessControlRefusal(
                            redirectResponseURL,
                            WTF.String("Cross-origin redirection to "),
                            redirectURL.stringCopy(),
                            WTF.String(" denied by Cross-Origin Resource Sharing policy: redirection URL "),
                            location.stringCopy(),
                            WTF.String(" has credentials")
                        )
                    )
                    return
                }
            }
        }

        // A load stops at its 21st redirection, so the count never comes near overflowing.
        redirectCount += 1
        if redirectCount > Int(WebCore.maxRedirectCount) {
            completion.finish(
                error: accessControlRefusal(
                    redirectResponseURL,
                    WTF.String("Load cannot follow more than \(WebCore.maxRedirectCount) redirections")
                )
            )
            return
        }

        if mode == .Navigate {
            var values = WebKit.TimingAllowValues()
            networkLoadCheckerForEachTimingAllowValue(redirectResponse.httpHeaderField(.TimingAllowOrigin)) { value in
                values.append(consuming: value)
            }
            navigationTimingAllowValuesList.append(consuming: values)
        }

        if entry.isCrossOriginRedirect(redirectURL) {
            hasCrossOriginRedirectTaint = true
        }

        if redirectionConvertsToGET(request.httpMethodCopy(), redirectResponse.httpStatusCode()) {
            firstRequestHeaders.removeRequestBodyHeaders()
            originalRequestHeaders.removeRequestBodyHeaders()
        }

        // The redirected request's previous URL is the load's URL until the redirection is followed.
        entry.followRedirection(redirectURL)
        checkRequest(entry, redirectRequest, completion)
    }

    /// The response as the load's client gets it, and the error the load fails with, null when the response passes.
    public func validateResponse(
        _ entry: WebKit.NetworkLoadChecker,
        _ request: consuming WebCore.ResourceRequest,
        _ response: consuming WebCore.ResourceResponse
    ) -> WebKit.ResourceResponseValidation {
        var response = response
        if response.containsInvalidHTTPHeaders() {
            var validation = WebKit.ResourceResponseValidation()
            validation.error = WebCore.badResponseHeadersError(request.urlCopy())
            validation.response = response
            return validation
        }

        if redirectCount != 0 {
            response.setRedirected(true)
        }

        response.setRequestIncludesCredentials(effectiveStoredCredentialsPolicy == .Use ? .Yes : .No)

        if response.type() == .Opaqueredirect {
            response.setTainting(.Opaqueredirect)
            return finishValidating(entry, response, WebCore.ResourceError())
        }

        if mode == .Navigate || isSameOriginRequest {
            let hasParentOrigin = entry.hasParentOrigin()
            if hasParentOrigin && mode == .Navigate {
                let error = entry.crossOriginResourcePolicyError(
                    parentCrossOriginEmbedderPolicy,
                    WebCore.DocumentIsolationPolicy(),
                    true,
                    response
                )
                if error.isNull() {
                    response.setTainting(.Basic)
                }
                return finishValidating(entry, response, error)
            }
            response.setTainting(.Basic)
            return finishValidating(entry, response, WebCore.ResourceError())
        }

        if request.hasHTTPHeaderField(.Range) {
            response.setAsRangeRequested()
        }

        if mode == .NoCors {
            let error = entry.crossOriginResourcePolicyError(
                crossOriginEmbedderPolicy,
                documentIsolationPolicy,
                false,
                response
            )
            if error.isNull() {
                response.setTainting(.Opaque)
            }
            return finishValidating(entry, response, error)
        }

        assert(mode == .Cors)

        // If we have a 304, the cached response is in WebProcess so we let WebProcess do the CORS check on the cached response.
        if response.httpStatusCode() == WebCore.httpStatus304NotModified {
            response.setTainting(.Cors)
            return finishValidating(entry, response, WebCore.ResourceError())
        }

        let error = accessControlCheckError(entry, &response)
        return finishValidating(entry, response, error)
    }

    // https://fetch.spec.whatwg.org/#cross-origin-embedder-policy-allows-credentials
    // https://wicg.github.io/document-isolation-policy/#document-isolation-policy-allows-credentials
    /// Whether the embedder's policies let the load send credentials.
    public var crossOriginEmbedderPolicyAllowsCredentials: Bool {
        if mode != .NoCors {
            return true
        }
        if crossOriginEmbedderPolicy.value != .Credentialless && documentIsolationPolicy.value != .IsolateAndCredentialless {
            return true
        }
        return isSameOriginRequest
    }

    /// The stored-credentials policy the load uses.
    public var effectiveStoredCredentialsPolicy: WebCore.StoredCredentialsPolicy {
        crossOriginEmbedderPolicyAllowsCredentials ? storedCredentialsPolicy : .DoNotUse
    }

    /// Whether every request of the load so far was to its origin.
    public var isSameOrigin: Bool {
        isSameOriginRequest
    }

    /// Whether the load failed its timing-allow check.
    public var failedTimingAllowCheck: Bool {
        timingAllowFailedFlag
    }

    /// Sets the embedder's cross-origin embedder policy, which the entry is told of.
    public func setCrossOriginEmbedderPolicy(_ policy: consuming WebCore.CrossOriginEmbedderPolicy) {
        crossOriginEmbedderPolicy = policy
    }

    /// Sets the parent frame's cross-origin embedder policy, which the entry is told of.
    public func setParentCrossOriginEmbedderPolicy(_ policy: consuming WebCore.CrossOriginEmbedderPolicy) {
        parentCrossOriginEmbedderPolicy = policy
    }

    /// Sets the embedder's document isolation policy, which the entry is told of.
    public func setDocumentIsolationPolicy(_ policy: consuming WebCore.DocumentIsolationPolicy) {
        documentIsolationPolicy = policy
    }

    /// Records a redirection in the load's information, when the load captures it.
    public func storeRedirectionIfNeeded(
        _ request: consuming WebCore.ResourceRequest,
        _ response: consuming WebCore.ResourceResponse
    ) {
        if !shouldCaptureExtraNetworkLoadMetrics {
            return
        }
        loadInformation.transactions.append(
            consuming: WebCore.NetworkTransactionInformation(
                type: .Redirection,
                request: request,
                response: response,
                metrics: WebCore.NetworkLoadMetrics()
            )
        )
    }

    /// Records the preflight's transaction in the load's information, when the load captures it.
    public func storePreflightTransaction(_ transaction: consuming WebCore.NetworkTransactionInformation) {
        if shouldCaptureExtraNetworkLoadMetrics {
            loadInformation.transactions.append(consuming: transaction)
        }
    }

    /// The load's information the check recorded, which the check gives up.
    public func takeLoadInformation() -> WebCore.NetworkLoadInformation {
        var information = WebCore.NetworkLoadInformation()
        swap(&information, &loadInformation)
        return information
    }

    /// Whether the load records its redirects and its preflight, which its CORS preflight checker also does.
    public func capturesExtraNetworkLoadMetrics() -> Bool {
        shouldCaptureExtraNetworkLoadMetrics
    }

    /// Makes the check consult the user content controller's content rule lists.
    public func enableContentExtensionsCheck() {
        checksContentExtensions = true
    }

    /// Whether the check consults the user content controller's content rule lists.
    public func checksContentRuleLists() -> Bool {
        checksContentExtensions
    }

    /// Whether a navigation's response passed its navigation timing allow check.
    public func navigationTAOCheckPassed() -> Bool {
        passedNavigationTAOCheck
    }

    // MARK: Request checks

    private func accessControlRefusal(_ responseURL: borrowing WTF.URL, _ parts: WTF.String...) -> WebCore.ResourceError {
        var message = WTF.StringBuilder()
        for part in parts {
            message.append(part)
        }
        return networkLoadCheckerAccessControlError(responseURL, message.toStringCopy())
    }

    private func checkRequest(
        _ entry: WebKit.NetworkLoadChecker,
        _ request: consuming WebCore.ResourceRequest,
        _ completion: NetworkLoadCheckCompletion
    ) {
        if entry.hasContentSecurityPolicy() {
            let check = entry.allowsByContentSecurityPolicy(request)
            if !check.isAllowed {
                completion.finish(
                    error: networkLoadCheckerAccessControlError(
                        entry.urlCopy(),
                        WTF.String("Blocked by Content Security Policy.")
                    )
                )
                return
            }
            checkContentRuleLists(entry, check.request, completion)
            return
        }
        checkContentRuleLists(entry, request, completion)
    }

    private func checkContentRuleLists(
        _ entry: WebKit.NetworkLoadChecker,
        _ request: consuming WebCore.ResourceRequest,
        _ completion: NetworkLoadCheckCompletion
    ) {
        #if ENABLE_CONTENT_EXTENSIONS
        // The entry calls back at once or later, and a checker that died meanwhile has the handler called with a cancellation.
        let weakEntry = WebKit.WeakPtrNetworkLoadChecker(entry, .Yes)
        entry.checkContentRuleLists(
            request,
            consuming: WebKit.ContentRuleListsCheckHandler { result in
                if !result.error.isNull() {
                    completion.finish(error: result.error)
                    return
                }
                guard let entry = weakEntry.get() else {
                    preconditionFailure("The checker that ran the content rule lists is alive when they finish")
                }
                self.continueCheckingRequestOrDoSyntheticRedirect(entry, result.request, completion)
            }
        )
        #else
        continueCheckingRequestOrDoSyntheticRedirect(entry, request, completion)
        #endif
    }

    private func continueCheckingRequestOrDoSyntheticRedirect(
        _ entry: WebKit.NetworkLoadChecker,
        _ request: consuming WebCore.ResourceRequest,
        _ completion: NetworkLoadCheckCompletion
    ) {
        // If main frame load and request has been modified, trigger a synthetic redirect.
        // A condition list, not `&&`: its right side is a closure, which cannot capture the consumed `request`.
        if isMainFrameLoad,
            !WTF.equalIgnoringNullity(request.urlCopy().stringCopy(), completion.originalRequest.urlCopy().stringCopy())
        {
            completion.finishWithSyntheticRedirection(request)
            return
        }
        continueCheckingRequest(entry, request, completion)
    }

    private func continueCheckingRequest(
        _ entry: WebKit.NetworkLoadChecker,
        _ request: consuming WebCore.ResourceRequest,
        _ completion: NetworkLoadCheckCompletion
    ) {
        var request = request
        let requestURL = request.urlCopy()
        // Read into locals: the right side of `&&` and `||` is a closure.
        if credentials == .SameOrigin {
            let originCanRequest = entry.originCanRequest(requestURL)
            storedCredentialsPolicy = isSameOriginRequest && originCanRequest ? .Use : .DoNotUse
        }

        let urlIsSameOrigin = entry.urlIsSameOrigin(requestURL)
        isSameOriginRequest = isSameOriginRequest && urlIsSameOrigin

        if !crossOriginEmbedderPolicyAllowsCredentials {
            request.setAllowCookies(false)
        }

        // Every scheme is CORS enabled for a mode that does not check it.
        let isCORSEnabledScheme = (mode == .Cors || mode == .SameOrigin) ? entry.isCORSEnabledScheme(requestURL) : true
        if mode == .NoCors || mode == .Navigate || !isCORSEnabledScheme || isSameOriginRequest {
            completion.finish(request: request)
            return
        }

        if mode == .SameOrigin {
            guard let origin else {
                preconditionFailure("A same-origin load has an origin")
            }
            var message = WTF.StringBuilder()
            message.append(WTF.String("Unsafe attempt to load URL "))
            message.append(request.urlCopy().stringCenterEllipsizedToLength())
            message.append(WTF.String(" from origin "))
            message.append(origin)
            message.append(WTF.String(". Domains, protocols and ports must match.\n"))
            completion.finish(error: networkLoadCheckerAccessControlError(entry.urlCopy(), message.toStringCopy()))
            return
        }

        if redirectCount != 0 {
            WebKit.LogChannel.Network().releaseLog.log("NetworkLoadChecker::checkRequest - Redirect requires CORS checks")
            checkCORSRedirectedRequest(entry, request, requestURL, completion)
            return
        }

        checkCORSRequest(entry, request, completion)
    }

    private func checkCORSRequest(
        _ entry: WebKit.NetworkLoadChecker,
        _ request: consuming WebCore.ResourceRequest,
        _ completion: NetworkLoadCheckCompletion
    ) {
        assert(mode == .Cors)

        // Except in case where preflight is needed, loading should be able to continue on its own.
        switch preflightPolicy {
        case .Force:
            preflight(entry, request, completion)
        case .Consider:
            if isSimpleRequest && WebCore.isSimpleCrossOriginAccessRequest(request.httpMethodCopy(), originalRequestHeaders) {
                completion.finish(request: entry.updateForAccessControl(request, storedCredentialsPolicy))
                return
            }
            preflight(entry, request, completion)
        case .Prevent:
            completion.finish(request: entry.updateForAccessControl(request, storedCredentialsPolicy))
        @unknown default:
            preconditionFailure("A preflight policy is Force, Consider or Prevent")
        }
    }

    // The preflight is made with the client's request headers. The entry keeps its checker until the preflight passes,
    // and the closure holds the entry weakly, as the checker's preflight must not keep it alive.
    private func preflight(
        _ entry: WebKit.NetworkLoadChecker,
        _ request: consuming WebCore.ResourceRequest,
        _ completion: NetworkLoadCheckCompletion
    ) {
        isSimpleRequest = false
        let policy = storedCredentialsPolicy
        if entry.canSkipPreflight(request, originalRequestHeaders, policy) {
            completion.finish(request: entry.updateForAccessControl(request, policy))
            return
        }

        let isRedirected = entry.isRedirected()
        let weakEntry = WebKit.WeakPtrNetworkLoadChecker(entry, .Yes)
        let pendingRequest = copy request
        entry.startCORSPreflight(
            request,
            originalRequestHeaders,
            policy,
            shouldCaptureExtraNetworkLoadMetrics,
            consuming: WebKit.NetworkLoadPreflightCompletionHandler { error in
                guard let entry = weakEntry.get() else {
                    completion.finish(request: pendingRequest)
                    return
                }
                WebKit.LogChannel.Network().releaseLog
                    .log(
                        "NetworkLoadChecker::checkCORSRequestWithPreflight - makeCrossOriginAccessRequestWithPreflight preflight complete, success=\(error.isNull() ? 1 : 0) forRedirect=\(isRedirected ? 1 : 0)"
                    )
                if error.isNull() {
                    if self.shouldCaptureExtraNetworkLoadMetrics {
                        self.storePreflightTransaction(entry.takePreflightInformation())
                    }
                    entry.endPreflight()
                    completion.finish(request: entry.updateForAccessControl(pendingRequest, self.storedCredentialsPolicy))
                    return
                }
                completion.finish(error: error)
            }
        )
    }

    private func checkCORSRedirectedRequest(
        _ entry: WebKit.NetworkLoadChecker,
        _ request: consuming WebCore.ResourceRequest,
        _ requestURL: borrowing WTF.URL,
        _ completion: NetworkLoadCheckCompletion
    ) {
        assert(mode == .Cors)
        assert(redirectCount != 0)

        // Force any subsequent request to use these checks.
        isSameOriginRequest = false

        // Whether the load's origin can request the previous URL, or it has the request's scheme, host and port.
        let previousURL = entry.previousURLCopy()
        var canRequestPreviousURL = true
        if !previousURL.isNull() {
            canRequestPreviousURL = entry.originCanRequest(previousURL)
            if !canRequestPreviousURL {
                canRequestPreviousURL = WTF.protocolHostAndPortAreEqual(previousURL, requestURL)
            }
        }
        if !canRequestPreviousURL {
            // Use an opaque origin for subsequent loads if needed.
            // https://fetch.spec.whatwg.org/#concept-http-redirect-fetch (Step 10).
            entry.makeOriginOpaque()
            // An opaque origin serializes as "null".
            origin = WTF.String("null")
        }
        continueCheckingCORSRedirectedRequest(entry, request, completion)
    }

    private func continueCheckingCORSRedirectedRequest(
        _ entry: WebKit.NetworkLoadChecker,
        _ request: consuming WebCore.ResourceRequest,
        _ completion: NetworkLoadCheckCompletion
    ) {
        var request = request

        // FIXME: We should set the request referrer according the referrer policy.

        // Let's fetch the request with the original headers (equivalent to request cloning specified by fetch algorithm).
        if !request.httpHeaderFieldsCopy().contains(.Authorization) {
            firstRequestHeaders.remove(.Authorization)
        }
        request.setHTTPHeaderFields(firstRequestHeaders)

        checkCORSRequest(entry, request, completion)
    }

    // Whether the redirect converts the method to GET, which strips the request-body headers.
    // https://fetch.spec.whatwg.org/#concept-http-redirect-fetch
    private func redirectionConvertsToGET(_ originalMethod: borrowing WTF.String, _ redirectStatusCode: Int32) -> Bool {
        // Separate conditions, not `||`: its right side is a closure, which cannot capture the borrowed `originalMethod`.
        if networkLoadCheckerEqualsLowercaseASCII(originalMethod, "get") {
            return false
        }
        if networkLoadCheckerEqualsLowercaseASCII(originalMethod, "head") {
            return false
        }
        if redirectStatusCode == WebCore.httpStatus301MovedPermanently
            || redirectStatusCode == WebCore.httpStatus302Found
        {
            return networkLoadCheckerEqualsLowercaseASCII(originalMethod, "post")
        }
        return redirectStatusCode == WebCore.httpStatus303SeeOther
    }

    // MARK: Response checks

    // The CORS access control check of a cross-origin response, which sets its tainting when it passes: the error
    // the load fails with, null when the check passed.
    private func accessControlCheckError(
        _ entry: WebKit.NetworkLoadChecker,
        _ response: inout WebCore.ResourceResponse
    ) -> WebCore.ResourceError {
        guard let origin else {
            preconditionFailure("A cross-origin CORS load has an origin")
        }
        let check: WebCore.CrossOriginAccessControlCheck = entry.crossOriginAccessControlCheckEnabled() ? .Enabled : .Disabled
        let result = WebCore.passesAccessControlCheck(response, storedCredentialsPolicy, origin, check)
        if result.has_value() {
            response.setTainting(.Cors)
            return WebCore.ResourceError()
        }
        #if compiler(>=6.2) && hasFeature(ImportUnsafeCxxMethodsAsAlwaysUnsafe)
        // Safe: the result holds an error, and its message is copied out while the result is alive.
        let message = unsafe result.error().pointee
        #else
        // Safe: the result holds an error, and its message is copied out while the result is alive.
        let message = unsafe result.__errorUnsafe().pointee
        #endif
        return networkLoadCheckerAccessControlError(entry.urlCopy(), message)
    }

    private func finishValidating(
        _ entry: WebKit.NetworkLoadChecker,
        _ response: consuming WebCore.ResourceResponse,
        _ error: consuming WebCore.ResourceError
    ) -> WebKit.ResourceResponseValidation {
        var response = response
        // The entry marks the response's metrics, which Swift cannot write through their box.
        if !checkTAO(response) {
            WebKit.NetworkLoadChecker.setFailsTAOCheck(&response)
        }
        // https://fetch.spec.whatwg.org/#navigation-tao-check
        if mode == .Navigate && !response.isRedirection() {
            passedNavigationTAOCheck = entry.passesNavigationTAOCheck(navigationTimingAllowValuesList)
        }
        var validation = WebKit.ResourceResponseValidation()
        validation.response = response
        validation.error = error
        return validation
    }

    // https://fetch.spec.whatwg.org/#concept-tao-check
    private func checkTAO(_ response: borrowing WebCore.ResourceResponse) -> Bool {
        if timingAllowFailedFlag {
            return false
        }

        if let origin {
            let header = response.httpHeaderField(.TimingAllowOrigin)
            let wildcard = WTF.String("*")
            var isAllowed = false
            networkLoadCheckerForEachTimingAllowValue(header) { value in
                if value == wildcard || (!hasCrossOriginRedirectTaint && value == origin) {
                    isAllowed = true
                }
            }
            if isAllowed {
                return true
            }
        }

        if mode == .Navigate && !isSameOriginRequest {
            timingAllowFailedFlag = true
            return false
        }

        timingAllowFailedFlag = response.tainting() != .Basic
        return !timingAllowFailedFlag
    }

    /// Whether a load of url is same-origin with the load's origin.
    ///
    /// A data or a blob URL is, and otherwise the origin's answer, which the entry passes in, decides. The entry asks
    /// only for a load that has an origin.
    public static func isSameOrigin(_ url: consuming WTF.URL, _ originCanRequest: Bool) -> Bool {
        // Read into locals: the parameter, which is not implicitly copied, is not captured by the autoclosures of `||`.
        let isData = url.protocolIsData()
        let isBlob = url.protocolIsBlob()
        return isData || isBlob || originCanRequest
    }
}

// The checker's members whose answers need the objects only its C++ holds: the origins and the scheme registry's
// answers.
extension WebKit.NetworkLoadChecker {
    // The load's URL moves to its previous URL when it follows a redirection.
    @cxx
    @implementation
    func isRedirected() -> Bool {
        !m_previousURL.isNull()
    }

    // Whether a URL is same-origin with the load's origin, which a load with no origin is with every URL.
    @cxx
    @implementation
    func urlIsSameOrigin(_ url: WTF.URL) -> Bool {
        guard let origin = m_origin.get() else {
            return true
        }
        let originCanRequest = canRequest(origin, url)
        return NetworkLoadCheckerImpl.isSameOrigin(url, originCanRequest)
    }

    // Whether the load's origin can request a URL, which a load with no origin cannot.
    @cxx
    @implementation
    func originCanRequest(_ url: WTF.URL) -> Bool {
        guard let origin = m_origin.get() else {
            return false
        }
        return canRequest(origin, url)
    }

    // https://fetch.spec.whatwg.org/#concept-request-tainted-origin: whether a redirect to `redirectURL` leaves the load's
    // origin and the URL the load is at.
    @cxx
    @implementation
    func isCrossOriginRedirect(_ redirectURL: WTF.URL) -> Bool {
        if urlIsSameOrigin(m_url) {
            return false
        }
        let from = WebCore.SecurityOrigin.create(m_url)
        let to = WebCore.SecurityOrigin.create(redirectURL)
        return !from.get().isSameOriginAs(to.get())
    }

    // Use an opaque origin for subsequent loads if needed.
    // https://fetch.spec.whatwg.org/#concept-http-redirect-fetch (Step 10).
    @cxx
    @implementation
    func makeOriginOpaque() {
        if let origin = m_origin.get(), origin.isOpaque() {
            return
        }
        m_origin = type(of: m_origin).init(WebCore.SecurityOrigin.createOpaque().get())
    }

    // The request, updated for the access control check its load's origin is subject to.
    @cxx
    @implementation
    func updateForAccessControl(_ request: WebCore.ResourceRequest, _ policy: WebCore.StoredCredentialsPolicy) -> WebCore.ResourceRequest {
        guard let origin = m_origin.get() else {
            preconditionFailure("A load that updates its request for access control has an origin")
        }
        var updated = request
        WebCore.updateRequestForAccessControl(&updated, origin, policy)
        return updated
    }

    // https://fetch.spec.whatwg.org/#navigation-tao-check
    @cxx
    @implementation
    func passesNavigationTAOCheck(_ values: consuming WebKit.NavigationTimingAllowValuesList) -> Bool {
        WebCore.passesNavigationTAOCheck(values, WebCore.SecurityOrigin.create(m_url).get())
    }
}

// A load check's handler, which the check calls once. A redirection check's result is made around the request and the
// redirect response its caller handed in, so it keeps them.
private final class NetworkLoadCheckCompletion {
    private var handler: WebKit.NetworkLoadCheckHandler
    // Main frame loads only: the request the load started with, which a synthetic redirect is made from.
    let originalRequest: WebCore.ResourceRequest
    // A redirection check's request and redirect response.
    var redirection: (request: WebCore.ResourceRequest, response: WebCore.ResourceResponse)?

    init(_ handler: consuming WebKit.NetworkLoadCheckHandler, _ originalRequest: consuming WebCore.ResourceRequest) {
        self.handler = handler
        self.originalRequest = originalRequest
    }

    /// The load fails with the error.
    func finish(error: consuming WebCore.ResourceError) {
        var result = WebKit.NetworkLoadCheckResult()
        result.error = error
        handler(consuming: result)
    }

    /// The load goes on with the request: a redirection check's request is the redirect request.
    func finish(request: consuming WebCore.ResourceRequest) {
        var result = WebKit.NetworkLoadCheckResult()
        if let redirection {
            result.request = redirection.request
            result.redirectRequest = request
            result.redirectResponse = redirection.response
            result.isRedirection = true
        } else {
            result.request = request
        }
        handler(consuming: result)
    }

    /// The load redirects to the request, which a check changed from the request the main frame load started with.
    func finishWithSyntheticRedirection(_ request: consuming WebCore.ResourceRequest) {
        var result = WebKit.NetworkLoadCheckResult()
        if let redirection {
            // FIXME: if checkRequest returns a redirection, it means the requested URL has changed and we should update the redirectResponse to match.
            result.request = redirection.request
            result.redirectResponse = redirection.response
        } else {
            result.request = originalRequest
            result.redirectResponse = WebCore.ResourceResponseBase.syntheticRedirectResponse(
                originalRequest.urlCopy(),
                request.urlCopy()
            )
        }
        result.redirectRequest = request
        result.isRedirection = true
        handler(consuming: result)
    }
}

private func networkLoadCheckerAccessControlError(_ url: borrowing WTF.URL, _ message: borrowing WTF.String) -> WebCore.ResourceError {
    WebCore.ResourceError(WTF.String(), 0, url, message, .AccessControl, .No)
}

// Calls `body` with each value of a Timing-Allow-Origin header: `StringView::split(',')`, which skips empty pieces,
// with each piece trimmed of ASCII whitespace but form feed (`isASCIIWhitespaceWithoutFF`), and the empty ones that
// trimming leaves skipped too.
private func networkLoadCheckerForEachTimingAllowValue(_ header: borrowing WTF.String, _ body: (consuming WTF.String) -> Void) {
    guard !header.isNull(), !header.isEmpty() else {
        return
    }
    if header.is8Bit() {
        let characters: Span<UInt8> = WebKit.NetworkCache.latin1Bytes(header)
        networkLoadCheckerForEachTimingAllowValue(characters) { start, end in
            body(WebKit.NetworkCache.latin1String(characters.extracting(start..<end)))
        }
    } else {
        let characters: Span<UInt16> = header.checkedSpan16()
        networkLoadCheckerForEachTimingAllowValue(characters) { start, end in
            body(WTF.String(characters.extracting(start..<end)))
        }
    }
}

private func networkLoadCheckerForEachTimingAllowValue<CodeUnit: FixedWidthInteger & UnsignedInteger>(
    _ characters: Span<CodeUnit>,
    _ body: (Int, Int) -> Void
) {
    var pieceStart = 0
    while pieceStart <= characters.count {
        var pieceEnd = pieceStart
        while pieceEnd < characters.count && characters[pieceEnd] != 0x2C {
            pieceEnd += 1
        }
        var start = pieceStart
        var end = pieceEnd
        while start < end && networkLoadCheckerIsASCIIWhitespaceWithoutFF(characters[start]) {
            start += 1
        }
        while end > start && networkLoadCheckerIsASCIIWhitespaceWithoutFF(characters[end - 1]) {
            end -= 1
        }
        if start < end {
            body(start, end)
        }
        pieceStart = pieceEnd + 1
    }
}

// WTF's `isASCIIWhitespaceWithoutFF`: space, tab, line feed and carriage return.
private func networkLoadCheckerIsASCIIWhitespaceWithoutFF<CodeUnit: FixedWidthInteger & UnsignedInteger>(_ character: CodeUnit) -> Bool {
    character == 0x20 || character == 0x09 || character == 0x0A || character == 0x0D
}

// WTF's `equalLettersIgnoringASCIICase(string, lowercaseLetters)`, for ASCII lowercase letters.
private func networkLoadCheckerEqualsLowercaseASCII(_ string: borrowing WTF.String, _ lowercaseLetters: Swift.String) -> Bool {
    let letters = lowercaseLetters.utf8.span
    if string.is8Bit() {
        let characters: Span<UInt8> = WebKit.NetworkCache.latin1Bytes(string)
        return networkLoadCheckerEqualsLowercaseASCII(characters, letters)
    }
    let characters: Span<UInt16> = string.checkedSpan16()
    return networkLoadCheckerEqualsLowercaseASCII(characters, letters)
}

private func networkLoadCheckerEqualsLowercaseASCII<CodeUnit: FixedWidthInteger & UnsignedInteger>(
    _ characters: Span<CodeUnit>,
    _ letters: Span<UInt8>
) -> Bool {
    if characters.count != letters.count {
        return false
    }
    // ASCII case folding: setting 0x20 turns an upper-case letter into its lower case, and leaves a lower-case one.
    for index in characters.indices where characters[index] | 0x20 != CodeUnit(letters[index]) {
        return false
    }
    return true
}
