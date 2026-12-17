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

/// A load check's own state and decisions.
///
/// Its C++ entry, `NetworkLoadChecker`, keeps the objects Swift does not hold (the origins, the content security
/// policy, the scheme registry, the content rule lists and the CORS preflight) and the state C++ reads by reference.
/// It passes their answers in as `CheckAnswers`, runs the step a decision names, and hands the step's result back to
/// the matching `continueAfter` member. A question on values the check holds, it answers itself.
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
    // A response's validation between `validateResponse` and `continueValidatingResponse`: the check the entry runs.
    private var pendingResponseCheck = WebKit.ResponseCheckKind.None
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

    /// The decision on a load's first request.
    public func check(
        _ request: consuming WebCore.ResourceRequest,
        _ answers: consuming WebKit.CheckAnswers
    ) -> WebKit.CheckDecision {
        if shouldCaptureExtraNetworkLoadMetrics {
            loadInformation.request = copy request
        }
        firstRequestHeaders = request.httpHeaderFieldsCopy()
        return checkRequest(request, answers)
    }

    /// The decision on a redirection of the load, once the entry validated the redirect response.
    ///
    /// The entry keeps the request and the redirect response, and passes what the decision reads of them.
    public func checkRedirection(
        _ redirectRequest: consuming WebCore.ResourceRequest,
        _ originalMethod: consuming WTF.String,
        _ redirectStatusCode: Int32,
        _ redirectResponseURL: consuming WTF.URL,
        _ timingAllowOrigin: consuming WTF.String,
        _ answers: consuming WebKit.CheckAnswers
    ) -> WebKit.CheckDecision {
        if redirect == .Error {
            return redirectionError(
                redirectResponseURL,
                WTF.String("Not allowed to follow a redirection while loading "),
                redirectResponseURL.stringCopy()
            )
        }
        if redirect == .Manual {
            return decision(redirectRequest, .Done)
        }

        // FIXME: We should check that redirections are only HTTP(s) as per fetch spec.
        // See https://github.com/whatwg/fetch/issues/393

        if mode == .Cors && (!isSameOriginRequest || !answers.isRedirectSourceSameOrigin) {
            let redirectURL = redirectRequest.urlCopy().stringCopy()
            if !answers.isLocationCORSEnabledScheme {
                return redirectionError(
                    redirectResponseURL,
                    WTF.String("Cross-origin redirection to "),
                    redirectURL,
                    WTF.String(
                        " denied by Cross-Origin Resource Sharing policy: not allowed to follow a cross-origin CORS redirection with non CORS scheme"
                    )
                )
            }
            if answers.location.hasCredentials() {
                return redirectionError(
                    redirectResponseURL,
                    WTF.String("Cross-origin redirection to "),
                    redirectURL,
                    WTF.String(" denied by Cross-Origin Resource Sharing policy: redirection URL "),
                    answers.location.stringCopy(),
                    WTF.String(" has credentials")
                )
            }
        }

        // A load stops at its 21st redirection, so the count never comes near overflowing.
        redirectCount += 1
        if redirectCount > Int(WebCore.maxRedirectCount) {
            return redirectionError(
                redirectResponseURL,
                WTF.String("Load cannot follow more than \(WebCore.maxRedirectCount) redirections")
            )
        }

        if mode == .Navigate {
            var values = WebKit.TimingAllowValues()
            networkLoadCheckerForEachTimingAllowValue(timingAllowOrigin) { value in
                values.append(consuming: value)
            }
            navigationTimingAllowValuesList.append(consuming: values)
        }

        if answers.isCrossOriginRedirect {
            hasCrossOriginRedirectTaint = true
        }

        if redirectionConvertsToGET(originalMethod, redirectStatusCode) {
            firstRequestHeaders.removeRequestBodyHeaders()
            originalRequestHeaders.removeRequestBodyHeaders()
        }

        var next = checkRequest(redirectRequest, answers)
        next.followsRedirection = true
        return next
    }

    /// The decision once the entry ran the content rule lists: `blockingError` is null when they let the load go on.
    public func continueAfterContentRuleLists(
        _ request: consuming WebCore.ResourceRequest,
        _ blockingError: consuming WebCore.ResourceError,
        _ answers: consuming WebKit.CheckAnswers
    ) -> WebKit.CheckDecision {
        if !blockingError.isNull() {
            var refusal = WebKit.CheckDecision()
            refusal.error = blockingError
            return refusal
        }
        return continueCheckingRequestOrDoSyntheticRedirect(request, answers)
    }

    /// The decision once the entry ran the content security policy.
    public func continueAfterContentSecurityPolicy(
        _ request: consuming WebCore.ResourceRequest,
        _ isAllowed: Bool,
        _ answers: consuming WebKit.CheckAnswers
    ) -> WebKit.CheckDecision {
        if !isAllowed {
            var refusal = WebKit.CheckDecision()
            refusal.error = networkLoadCheckerAccessControlError(answers.url, WTF.String("Blocked by Content Security Policy."))
            return refusal
        }
        return checkContentRuleLists(request, answers)
    }

    /// The decision once the entry made the load's origin opaque, or kept it opaque.
    public func continueAfterOpaqueOrigin(
        _ request: consuming WebCore.ResourceRequest,
        _ answers: consuming WebKit.CheckAnswers
    ) -> WebKit.CheckDecision {
        // An opaque origin serializes as "null".
        origin = WTF.String("null")
        return continueCheckingCORSRedirectedRequest(request)
    }

    /// The decision once the entry ran the CORS preflight: `preflightError` is null when it passed.
    public func continueAfterPreflight(
        _ request: consuming WebCore.ResourceRequest,
        _ preflightError: consuming WebCore.ResourceError
    ) -> WebKit.CheckDecision {
        if !preflightError.isNull() {
            var refusal = WebKit.CheckDecision()
            refusal.error = preflightError
            return refusal
        }
        return decision(request, .UpdateForAccessControl)
    }

    /// The response as the load's client gets it, or the error the load fails with, and the check the entry runs next.
    public func validateResponse(
        _ response: consuming WebCore.ResourceResponse,
        _ answers: consuming WebKit.CheckAnswers
    ) -> WebKit.ResourceResponseValidation {
        var response = response
        if response.containsInvalidHTTPHeaders() {
            var validation = WebKit.ResourceResponseValidation()
            validation.error = WebCore.badResponseHeadersError(answers.url)
            validation.response = response
            return validation
        }

        if redirectCount != 0 {
            response.setRedirected(true)
        }

        response.setRequestIncludesCredentials(effectiveStoredCredentialsPolicy == .Use ? .Yes : .No)

        if response.type() == .Opaqueredirect {
            response.setTainting(.Opaqueredirect)
            return finishValidating(response, WebCore.ResourceError())
        }

        if mode == .Navigate || isSameOriginRequest {
            if answers.hasParentOrigin && mode == .Navigate {
                return responseCheck(
                    response,
                    .ParentCrossOriginResourcePolicy,
                    parentCrossOriginEmbedderPolicy,
                    WebCore.DocumentIsolationPolicy()
                )
            }
            response.setTainting(.Basic)
            return finishValidating(response, WebCore.ResourceError())
        }

        if answers.requestHasRange {
            response.setAsRangeRequested()
        }

        if mode == .NoCors {
            return responseCheck(response, .CrossOriginResourcePolicy, crossOriginEmbedderPolicy, documentIsolationPolicy)
        }

        assert(mode == .Cors)

        // If we have a 304, the cached response is in WebProcess so we let WebProcess do the CORS check on the cached response.
        if response.httpStatusCode() == WebCore.httpStatus304NotModified {
            response.setTainting(.Cors)
            return finishValidating(response, WebCore.ResourceError())
        }

        let error = accessControlCheckError(&response, answers)
        return finishValidating(response, error)
    }

    /// The response once the entry ran the check a validation named: `checkError` is null when it passed.
    public func continueValidatingResponse(
        _ response: consuming WebCore.ResourceResponse,
        _ checkError: consuming WebCore.ResourceError
    ) -> WebKit.ResourceResponseValidation {
        var response = response
        let check = pendingResponseCheck
        pendingResponseCheck = .None
        if !checkError.isNull() {
            return finishValidating(response, checkError)
        }
        switch check {
        case .ParentCrossOriginResourcePolicy:
            response.setTainting(.Basic)
        case .CrossOriginResourcePolicy:
            response.setTainting(.Opaque)
        case .None:
            preconditionFailure("A response continues validating only after the check its validation named")
        @unknown default:
            preconditionFailure("A response check is a resource policy check")
        }
        return finishValidating(response, WebCore.ResourceError())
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

    /// Records the result of the navigation timing allow check of a navigation's response.
    public func setNavigationTAOCheckPassed(_ passed: Bool) {
        passedNavigationTAOCheck = passed
    }

    /// Whether a navigation's response passed its navigation timing allow check.
    public func navigationTAOCheckPassed() -> Bool {
        passedNavigationTAOCheck
    }

    // MARK: Request checks

    private func decision(_ request: consuming WebCore.ResourceRequest, _ next: WebKit.CheckStep) -> WebKit.CheckDecision {
        var decision = WebKit.CheckDecision()
        decision.request = request
        decision.next = next
        decision.storedCredentialsPolicy = storedCredentialsPolicy
        return decision
    }

    private func redirectionError(_ responseURL: borrowing WTF.URL, _ parts: WTF.String...) -> WebKit.CheckDecision {
        var message = WTF.StringBuilder()
        for part in parts {
            message.append(part)
        }
        var refusal = WebKit.CheckDecision()
        refusal.error = networkLoadCheckerAccessControlError(responseURL, message.toStringCopy())
        return refusal
    }

    private func checkRequest(
        _ request: consuming WebCore.ResourceRequest,
        _ answers: borrowing WebKit.CheckAnswers
    ) -> WebKit.CheckDecision {
        if answers.hasContentSecurityPolicy {
            return decision(request, .ContentSecurityPolicy)
        }
        return checkContentRuleLists(request, answers)
    }

    private func checkContentRuleLists(
        _ request: consuming WebCore.ResourceRequest,
        _ answers: borrowing WebKit.CheckAnswers
    ) -> WebKit.CheckDecision {
        if answers.checksContentRuleLists {
            return decision(request, .ContentRuleLists)
        }
        return continueCheckingRequestOrDoSyntheticRedirect(request, answers)
    }

    private func continueCheckingRequestOrDoSyntheticRedirect(
        _ request: consuming WebCore.ResourceRequest,
        _ answers: borrowing WebKit.CheckAnswers
    ) -> WebKit.CheckDecision {
        // If main frame load and request has been modified, trigger a synthetic redirect.
        // A condition list, not `&&`: its right side is a closure, which cannot capture the borrowed `answers`.
        if isMainFrameLoad, !WTF.equalIgnoringNullity(request.urlCopy().stringCopy(), answers.originalURL.stringCopy()) {
            var redirection = decision(request, .Done)
            redirection.isSyntheticRedirect = true
            return redirection
        }
        return continueCheckingRequest(request, answers)
    }

    private func continueCheckingRequest(
        _ request: consuming WebCore.ResourceRequest,
        _ answers: borrowing WebKit.CheckAnswers
    ) -> WebKit.CheckDecision {
        var request = request
        // Read into locals: the right side of `&&` and `||` is a closure, which cannot capture the borrowed `answers`.
        let canRequest = answers.canRequest
        let urlIsSameOrigin = answers.isSameOrigin // Not `isSameOrigin`, the method below.
        let isCORSEnabledScheme = answers.isCORSEnabledScheme

        if credentials == .SameOrigin {
            storedCredentialsPolicy = isSameOriginRequest && canRequest ? .Use : .DoNotUse
        }

        isSameOriginRequest = isSameOriginRequest && urlIsSameOrigin

        if !crossOriginEmbedderPolicyAllowsCredentials {
            request.setAllowCookies(false)
        }

        if mode == .NoCors || mode == .Navigate || !isCORSEnabledScheme || isSameOriginRequest {
            return decision(request, .Done)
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
            var refusal = WebKit.CheckDecision()
            refusal.error = networkLoadCheckerAccessControlError(answers.url, message.toStringCopy())
            return refusal
        }

        if redirectCount != 0 {
            WebKit.LogChannel.Network().releaseLog.log("NetworkLoadChecker::checkRequest - Redirect requires CORS checks")
            return checkCORSRedirectedRequest(request, answers)
        }

        return checkCORSRequest(request)
    }

    private func checkCORSRequest(_ request: consuming WebCore.ResourceRequest) -> WebKit.CheckDecision {
        assert(mode == .Cors)

        // Except in case where preflight is needed, loading should be able to continue on its own.
        switch preflightPolicy {
        case .Force:
            return preflight(request)
        case .Consider:
            if isSimpleRequest && WebCore.isSimpleCrossOriginAccessRequest(request.httpMethodCopy(), originalRequestHeaders) {
                return decision(request, .UpdateForAccessControl)
            }
            return preflight(request)
        case .Prevent:
            return decision(request, .UpdateForAccessControl)
        @unknown default:
            preconditionFailure("A preflight policy is Force, Consider or Prevent")
        }
    }

    // The preflight's decision carries the client's request headers, which the preflight request is made with.
    private func preflight(_ request: consuming WebCore.ResourceRequest) -> WebKit.CheckDecision {
        isSimpleRequest = false
        var preflightDecision = decision(request, .Preflight)
        preflightDecision.originalRequestHeaders = originalRequestHeaders
        return preflightDecision
    }

    private func checkCORSRedirectedRequest(
        _ request: consuming WebCore.ResourceRequest,
        _ answers: borrowing WebKit.CheckAnswers
    ) -> WebKit.CheckDecision {
        assert(mode == .Cors)
        assert(redirectCount != 0)

        // Force any subsequent request to use these checks.
        isSameOriginRequest = false

        if !answers.canRequestPreviousURL {
            // Use an opaque origin for subsequent loads if needed.
            // https://fetch.spec.whatwg.org/#concept-http-redirect-fetch (Step 10).
            return decision(request, .OpaqueOrigin)
        }
        return continueCheckingCORSRedirectedRequest(request)
    }

    private func continueCheckingCORSRedirectedRequest(_ request: consuming WebCore.ResourceRequest) -> WebKit.CheckDecision {
        var request = request

        // FIXME: We should set the request referrer according the referrer policy.

        // Let's fetch the request with the original headers (equivalent to request cloning specified by fetch algorithm).
        if !request.httpHeaderFieldsCopy().contains(.Authorization) {
            firstRequestHeaders.remove(.Authorization)
        }
        request.setHTTPHeaderFields(firstRequestHeaders)

        return checkCORSRequest(request)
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

    private func responseCheck(
        _ response: consuming WebCore.ResourceResponse,
        _ kind: WebKit.ResponseCheckKind,
        _ embedderPolicy: consuming WebCore.CrossOriginEmbedderPolicy,
        _ isolationPolicy: consuming WebCore.DocumentIsolationPolicy
    ) -> WebKit.ResourceResponseValidation {
        pendingResponseCheck = kind
        var validation = WebKit.ResourceResponseValidation()
        validation.response = response
        validation.next.kind = kind
        validation.next.crossOriginEmbedderPolicy = embedderPolicy
        validation.next.documentIsolationPolicy = isolationPolicy
        return validation
    }

    // The CORS access control check of a cross-origin response, which sets its tainting when it passes: the error
    // the load fails with, null when the check passed.
    private func accessControlCheckError(
        _ response: inout WebCore.ResourceResponse,
        _ answers: borrowing WebKit.CheckAnswers
    ) -> WebCore.ResourceError {
        let check: WebCore.CrossOriginAccessControlCheck = answers.checksAccessControl ? .Enabled : .Disabled
        let result = WebCore.passesAccessControlCheck(response, storedCredentialsPolicy, answers.originString, check)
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
        return networkLoadCheckerAccessControlError(answers.loadURL, message)
    }

    private func finishValidating(
        _ response: consuming WebCore.ResourceResponse,
        _ error: consuming WebCore.ResourceError
    ) -> WebKit.ResourceResponseValidation {
        var validation = WebKit.ResourceResponseValidation()
        validation.failsTAOCheck = !checkTAO(response)
        // https://fetch.spec.whatwg.org/#navigation-tao-check
        if mode == .Navigate && !response.isRedirection() {
            validation.checksNavigationTimingAllowOrigin = true
            validation.navigationTimingAllowValues = navigationTimingAllowValuesList
        }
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

    @cxx
    @implementation
    func isSameOrigin(_ url: WTF.URL, _ origin: WebCore.SecurityOrigin?) -> Bool {
        guard let origin else {
            return true
        }
        let originCanRequest = canRequest(origin, url)
        return NetworkLoadCheckerImpl.isSameOrigin(url, originCanRequest)
    }

    // https://fetch.spec.whatwg.org/#concept-request-tainted-origin: whether a redirect to `redirectURL` leaves the load's
    // origin and the URL the load is at.
    @cxx
    @implementation
    func isCrossOriginRedirect(_ redirectURL: WTF.URL) -> Bool {
        if isSameOrigin(m_url, m_origin.get()) {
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
    func passesNavigationTAOCheck(_ values: WebKit.NavigationTimingAllowValuesList) -> Bool {
        WebCore.passesNavigationTAOCheck(values, WebCore.SecurityOrigin.create(m_url).get())
    }

    // The answers of the call that runs the request's origin checks: the last call of a request's check.
    @cxx
    @implementation
    func requestAnswers(_ url: WTF.URL, _ originalURL: WTF.URL, _ previousURL: WTF.URL) -> WebKit.CheckAnswers {
        var answers = urlAnswers()
        let origin = m_origin.get()
        answers.originalURL = originalURL
        answers.isSameOrigin = isSameOrigin(url, origin)
        let mode = m_options.mode
        if m_options.credentials == .SameOrigin {
            answers.canRequest = origin.map { canRequest($0, url) } ?? false
        }
        if mode == .Cors || mode == .SameOrigin {
            answers.isCORSEnabledScheme = isCORSEnabledScheme(url)
        }
        if mode == .Cors && !previousURL.isNull() {
            let canRequestPreviousURL = origin.map { canRequest($0, previousURL) } ?? false
            answers.canRequestPreviousURL = canRequestPreviousURL || WTF.protocolHostAndPortAreEqual(previousURL, url)
        }
        return answers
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
