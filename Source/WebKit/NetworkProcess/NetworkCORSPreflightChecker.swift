// Copyright (C) 2017 Apple Inc. All rights reserved.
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

/// A CORS preflight's own state and decisions.
///
/// Its C++ entry, `NetworkCORSPreflightChecker`, is the preflight task's
/// client: it keeps what only C++ reads (the caller's request and origins, the response, the task and the completion
/// handler), calls these with values, and applies what they return.
@_expose(Cxx)
public final class NetworkCORSPreflightCheckerImpl {
    private let userAgent: WTF.String
    private let allowPrivacyProxy: Bool
    private let advancedPrivacyProtections: WebKit.NetworkCORSPreflightAdvancedPrivacyProtections
    private let shouldCaptureExtraNetworkLoadMetrics: Bool
    private var loadInformation = WebCore.NetworkTransactionInformation()
    // The preflight's response, which its check judges once the preflight load completes.
    private var response = WebCore.ResourceResponse()

    /// A preflight's state, from the parameters only Swift reads.
    public init(
        _ userAgent: consuming WTF.String,
        _ allowPrivacyProxy: Bool,
        _ advancedPrivacyProtections: WebKit.NetworkCORSPreflightAdvancedPrivacyProtections,
        _ shouldCaptureExtraNetworkLoadMetrics: Bool
    ) {
        self.userAgent = userAgent
        self.allowPrivacyProxy = allowPrivacyProxy
        self.advancedPrivacyProtections = advancedPrivacyProtections
        self.shouldCaptureExtraNetworkLoadMetrics = shouldCaptureExtraNetworkLoadMetrics
    }

    /// The preflight load's parameters, around the preflight request the entry made from the caller's request and
    /// source origin.
    public func loadParameters(
        _ preflightRequest: consuming WebCore.ResourceRequest,
        _ webPageProxyID: WebKit.NetworkCORSPreflightWebPageProxyID
    ) -> WebKit.NetworkLoadParameters {
        WebKit.LogChannel.Network().releaseLog.log("NetworkCORSPreflightChecker::startPreflight")

        var loadParameters = WebKit.NetworkLoadParameters()
        loadParameters.request = preflightRequest
        loadParameters.advancedPrivacyProtections = advancedPrivacyProtections
        if !userAgent.isNull() {
            loadParameters.request.setHTTPHeaderField(.UserAgent, userAgent)
        }

        if shouldCaptureExtraNetworkLoadMetrics {
            var information = WebCore.NetworkTransactionInformation()
            information.type = .Preflight
            information.request = loadParameters.request
            loadInformation = information
        }

        loadParameters.webPageProxyID = webPageProxyID
        loadParameters.allowPrivacyProxy = allowPrivacyProxy
        return loadParameters
    }

    /// Whether a challenge is the TLS handshake's, which goes to the authentication manager.
    public func isTLSHandshake(_ scheme: WebCore.ProtectionSpaceBaseAuthenticationScheme) -> Bool {
        WebKit.LogChannel.Network().releaseLog
            .log("NetworkCORSPreflightChecker::didReceiveChallenge, authentication scheme: \(scheme.rawValue)")
        return scheme == .ServerTrustEvaluationRequested || scheme == .ClientCertificateRequested
    }

    /// The error a redirected preflight completes with, after the entry ends the redirection with a null request.
    public func redirectionError(
        _ response: consuming WebCore.ResourceResponse,
        _ url: consuming WTF.URL
    ) -> WebCore.ResourceError {
        if shouldCaptureExtraNetworkLoadMetrics {
            loadInformation.response = copy response
        }
        WebKit.LogChannel.Network().releaseLog.log("NetworkCORSPreflightChecker::willPerformHTTPRedirection")

        var message = WTF.StringBuilder()
        message.append(WTF.String("Preflight response is not successful. Status code: "))
        message.append(WTF.String.number(Int64(response.httpStatusCode())))
        return accessControlError(message.toStringCopy(), url)
    }

    /// Keeps the preflight's response, which `responseCheckError` judges.
    public func didReceiveResponse(_ response: consuming WebCore.ResourceResponse) {
        if shouldCaptureExtraNetworkLoadMetrics {
            loadInformation.response = copy response
        }
        let statusCode = response.httpStatusCode()
        WebKit.LogChannel.Network().releaseLog
            .log("NetworkCORSPreflightChecker::didReceiveResponse http_status_code=\(statusCode)")
        self.response = response
    }

    /// Logs the preflight's body, which is ignored.
    public func didReceiveData() {
        WebKit.LogChannel.Network().releaseLog.log("NetworkCORSPreflightChecker::didReceiveData")
    }

    /// Records the preflight load's metrics, when asked to.
    public func didComplete(_ metrics: consuming WebCore.NetworkLoadMetrics) {
        if shouldCaptureExtraNetworkLoadMetrics {
            loadInformation.metrics = metrics
        }
    }

    /// The error the preflight completes with when its load failed.
    public func loadError(_ preflightError: consuming WebCore.ResourceError) -> WebCore.ResourceError {
        WebKit.LogChannel.Network().releaseLog.log("NetworkCORSPreflightChecker::didCompleteWithError")
        var error = preflightError
        if error.isNull() || error.isGeneral() {
            error.setType(.AccessControl)
        }
        return error
    }

    /// The error a loaded preflight completes with, from the check of its response: null when the check passed.
    ///
    /// The entry passes the caller's request and origins, which it keeps: `sourceOriginString` is the source origin's
    /// `SecurityOrigin::toString()`, and `checksAccessControl` is false when the loader disabled the check.
    public func responseCheckError(
        _ sessionID: PAL.SessionID,
        _ request: consuming WebCore.ResourceRequest,
        _ storedCredentialsPolicy: WebCore.StoredCredentialsPolicy,
        _ topOrigin: consuming WebCore.SecurityOriginData,
        _ sourceOrigin: consuming WebCore.SecurityOriginData,
        _ sourceOriginString: consuming WTF.String,
        _ checksAccessControl: Bool
    ) -> WebCore.ResourceError {
        let statusCode = response.httpStatusCode()
        WebKit.LogChannel.Network().releaseLog.log("NetworkCORSPreflightChecker::didComplete http_status_code=\(statusCode)")

        let check: WebCore.CrossOriginAccessControlCheck = checksAccessControl ? .Enabled : .Disabled
        guard
            let message = preflightResponseFailure(
                sessionID,
                request,
                storedCredentialsPolicy,
                topOrigin,
                sourceOrigin,
                sourceOriginString,
                check
            )
        else {
            return WebCore.ResourceError()
        }
        let error = accessControlError(message, request.urlCopy())
        WebKit.LogChannel.Network().releaseLog
            .log(
                "NetworkCORSPreflightChecker::didComplete, AccessControl error: \(error.localizedDescriptionCopy().description)"
            )
        return error
    }

    /// The error a preflight the network blocked completes with.
    public func wasBlocked(_ url: consuming WTF.URL) -> WebCore.ResourceError {
        WebKit.LogChannel.Network().releaseLog.log("NetworkCORSPreflightChecker::wasBlocked")
        return accessControlError(WTF.String("CORS-preflight request was blocked"), url)
    }

    /// The error a preflight whose URL cannot be loaded completes with.
    public func cannotShowURL(_ url: consuming WTF.URL) -> WebCore.ResourceError {
        WebKit.LogChannel.Network().releaseLog.log("NetworkCORSPreflightChecker::cannotShowURL")
        return accessControlError(WTF.String("Preflight response was blocked"), url)
    }

    /// The error a preflight blocked by the network's restrictions completes with.
    public func wasBlockedByRestrictions(_ url: consuming WTF.URL) -> WebCore.ResourceError {
        WebKit.LogChannel.Network().releaseLog.log("NetworkCORSPreflightChecker::wasBlockedByRestrictions")
        return accessControlError(WTF.String("Preflight response was blocked"), url)
    }

    /// The preflight's transaction, for the load's information; the preflight records it only when asked to.
    public func takeInformation() -> WebCore.NetworkTransactionInformation {
        assert(shouldCaptureExtraNetworkLoadMetrics)
        var information = WebCore.NetworkTransactionInformation()
        swap(&information, &loadInformation)
        return information
    }

    // The preflight response check's message when the response fails it, or nil when it passes.
    private func preflightResponseFailure(
        _ sessionID: PAL.SessionID,
        _ request: borrowing WebCore.ResourceRequest,
        _ storedCredentialsPolicy: WebCore.StoredCredentialsPolicy,
        _ topOrigin: borrowing WebCore.SecurityOriginData,
        _ sourceOrigin: borrowing WebCore.SecurityOriginData,
        _ sourceOriginString: borrowing WTF.String,
        _ check: WebCore.CrossOriginAccessControlCheck
    ) -> WTF.String? {
        let result = WebCore.validatePreflightResponse(
            sessionID,
            request,
            response,
            storedCredentialsPolicy,
            topOrigin,
            sourceOrigin,
            sourceOriginString,
            check
        )
        if result.has_value() {
            return nil
        }
        #if compiler(>=6.2) && hasFeature(ImportUnsafeCxxMethodsAsAlwaysUnsafe)
        // Safe: the result holds an error, and its message is copied out while the result is alive.
        return unsafe result.error().pointee
        #else
        // Safe: the result holds an error, and its message is copied out while the result is alive.
        return unsafe result.__errorUnsafe().pointee
        #endif
    }

    private func accessControlError(_ message: borrowing WTF.String, _ url: borrowing WTF.URL) -> WebCore.ResourceError {
        // WebCore's errorDomainWebKitInternal, which imports as unsafe (an ASCIILiteral holds a pointer). Pinned by a
        // static_assert in NetworkCORSPreflightChecker.cpp.
        let domain = WTF.String("WebKitInternal")
        return WebCore.ResourceError(domain, 0, url, message, .AccessControl, .No)
    }
}

// The preflight request, which is made from the source origin the entry holds.
extension WebKit.NetworkCORSPreflightChecker {
    @cxx
    @implementation
    func preflightRequest() -> WebCore.ResourceRequest {
        WebCore.createAccessControlPreflightRequest(m_originalRequest, m_sourceOrigin.get(), m_referrer, m_includeFetchMetadata)
    }
}
