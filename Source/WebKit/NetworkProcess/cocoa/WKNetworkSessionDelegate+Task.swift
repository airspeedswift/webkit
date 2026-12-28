// Copyright (C) 2015-2025 Apple Inc. All rights reserved.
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

#if WTF_PLATFORM_COCOA

import Foundation
import Network
import WebKit_Internal
import os

// MARK: Conversions

// The proxy's host name in the transaction's establishment report, or the null string, as String::fromUTF8 gives for
// a name that is not UTF-8.
private func proxyHostName(_ metrics: URLSessionTaskTransactionMetrics?) -> WTF.String {
    guard let report = metrics?._establishmentReport, let endpoint = nw_establishment_report_copy_proxy_endpoint(report) else {
        return WTF.String()
    }
    // The SDK imports the host name as non-null, and it is null for any other type of endpoint.
    switch nw_endpoint_get_type(endpoint) {
    case nw_endpoint_type_host, nw_endpoint_type_address, nw_endpoint_type_url:
        break
    default:
        return WTF.String()
    }
    return withExtendedLifetime(endpoint) {
        // The endpoint owns the host name's characters, and the closure holds the endpoint while they are copied.
        let hostname = unsafe nw_endpoint_get_hostname(endpoint) // non-null for these types of endpoint
        guard let name = unsafe Swift.String(validatingCString: hostname) else { // copied while the endpoint is held
            return WTF.String()
        }
        return WTF.String(name)
    }
}

// The task's metrics, copied out.
private func networkLoadMetrics(of task: WebKit.NetworkDataTaskCocoa) -> WebCore.NetworkLoadMetrics {
    #if compiler(>=6.2) && hasFeature(ImportUnsafeCxxMethodsAsAlwaysUnsafe)
    unsafe task.networkLoadMetrics().pointee // copied out while the caller holds the task
    #else
    unsafe task.__networkLoadMetricsUnsafe().pointee // copied out while the caller holds the task
    #endif
}

private func toNSURLSessionResponseDisposition(_ disposition: WebCore.PolicyAction) -> URLSession.ResponseDisposition {
    switch disposition {
    case .LoadWillContinueInAnotherProcess:
        assertionFailure()
        return .cancel
    case .Ignore:
        return .cancel
    case .Use:
        return .allow
    case .Download:
        return .becomeDownload
    @unknown default:
        assertionFailure()
        return .cancel
    }
}

private func toNetworkLoadPriority(_ priority: Float) -> WebCore.NetworkLoadPriority {
    if priority <= URLSessionTask.lowPriority {
        return .Low
    }
    if priority >= URLSessionTask.highPriority {
        return .High
    }
    return .Medium
}

private func toPrivacyStance(_ stance: nw_connection_privacy_stance_t) -> WebCore.PrivacyStance {
    switch stance {
    case nw_connection_privacy_stance_unknown:
        return .Unknown
    case nw_connection_privacy_stance_not_eligible:
        return .NotEligible
    case nw_connection_privacy_stance_proxied:
        return .Proxied
    case nw_connection_privacy_stance_failed:
        return .Failed
    case nw_connection_privacy_stance_direct:
        return .Direct
    default:
        // The SDK has `failed_unreachable` only where it defines NW_CONNECTION_HAS_PRIVACY_STANCE_FAILED_UNREACHABLE, which the
        // C++ helper tests.
        if WebKit.isFailedUnreachablePrivacyStance(stance) {
            return .FailedUnreachable
        }
        assertionFailure()
        return .Unknown
    }
}

private func privacyStanceToString(_ stance: WebCore.PrivacyStance) -> Swift.String {
    switch stance {
    case .Unknown:
        return "Unknown"
    case .NotEligible:
        return "NotEligible"
    case .Proxied:
        return "Proxied"
    case .Failed:
        return "Failed"
    case .Direct:
        return "Direct"
    case .FailedUnreachable:
        return "FailedUnreachable"
    @unknown default:
        assertionFailure()
        return "Unknown"
    }
}

/// A date in seconds since 1970, 0 for no date, as a monotonic time.
private func monotonicTime(fromEpochSeconds seconds: Double) -> WTF.MonotonicTime {
    if seconds == 0 {
        return WTF.MonotonicTime()
    }
    if seconds.isInfinite {
        return WTF.MonotonicTime.fromRawSeconds(seconds)
    }
    // WallTime::approximate<MonotonicTime>: the date relative to now, from the monotonic now.
    return WTF.MonotonicTime.fromRawSeconds(
        seconds - WTF.WallTime.now().secondsSinceEpoch().value() + WTF.MonotonicTime.now().secondsSinceEpoch().value()
    )
}

// MARK: HSTS

/// The `delegate…` helpers in NetworkSessionCocoa.mm hand requests over as `NSObject`, so that no `URLRequest` bridges;
/// they are always `NSURLRequest`s.
private func urlRequest(from object: NSObject) -> NSURLRequest {
    guard let request = object as? NSURLRequest else {
        preconditionFailure()
    }
    return request
}

private func downgradeRequest(_ request: NSURLRequest) -> NSURLRequest {
    guard let nsMutableRequest = request.mutableCopy() as? NSMutableURLRequest else {
        preconditionFailure()
    }
    if nsMutableRequest.url?.scheme == "https" {
        // NSURLComponents, which parses and percent-encodes as CFNetwork does; URLComponents can differ on unusual URLs.
        let components = nsMutableRequest.url.flatMap { NSURLComponents(url: $0, resolvingAgainstBaseURL: false) }
        components?.scheme = "http"
        nsMutableRequest.url = components?.url
        assert(nsMutableRequest.url?.scheme == "http")
        return nsMutableRequest
    }

    assertionFailure()
    return request
}

private func setIgnoreHSTS(_ request: NSMutableURLRequest, _ ignoreHSTS: Bool) {
    if request.responds(to: #selector(NSMutableURLRequest._setIgnoreHSTS(_:))) {
        request._setIgnoreHSTS(ignoreHSTS)
    }
}

private func setIgnoreHSTS(_ request: inout NSURLRequest, _ shouldIgnoreHSTS: Bool) {
    guard let mutableRequest = request.mutableCopy() as? NSMutableURLRequest else {
        preconditionFailure()
    }
    setIgnoreHSTS(mutableRequest, shouldIgnoreHSTS)
    request = mutableRequest
}

private func ignoreHSTS(_ request: NSURLRequest) -> Bool {
    request.responds(to: #selector(NSURLRequest._ignoreHSTS)) && request._ignoreHSTS()
}

private func schemeWasUpgradedDueToDynamicHSTS(_ request: NSURLRequest) -> Bool {
    request.responds(to: #selector(NSURLRequest._schemeWasUpgradedDueToDynamicHSTS)) && request._schemeWasUpgradedDueToDynamicHSTS()
}

/// Main thread only, which Swift does not check: the storage session comes from `networkStorageSession()`.
private func shouldIgnoreHSTSAfterRedirect(_ task: WebKit.NetworkDataTaskCocoa, _ request: NSURLRequest) -> Bool {
    guard let storageSession = WebKit.networkSessionOfTask(task)?.networkStorageSession() else {
        assertionFailure()
        return false
    }
    let firstPartyForCookies = WebKit.isTopLevelNavigationTask(task) ? request.url : request.mainDocumentURL
    // The tracker check reads only the request's URL and main document URL, as the ResourceRequest made from it would.
    return schemeWasUpgradedDueToDynamicHSTS(request)
        && storageSession.thirdPartyCookieBlockingDecisionForRequest(
            WTF.URL(firstPartyForCookies),
            WTF.URL(request.url),
            task.frameID(),
            task.webPageProxyID(),
            task.shouldRelaxThirdPartyCookieBlocking(),
            WebKit.NetworkSession.isResourceFromKnownCrossSiteTracker(WTF.URL(request.mainDocumentURL), WTF.URL(request.url)),
            false,
            false
        ) != .None
}

private func shouldIgnoreHSTSAfterSchemeUpgrade(_ task: WebKit.NetworkDataTaskCocoa, _ request: NSURLRequest) -> Bool {
    guard let storageSession = WebKit.networkSessionOfTask(task)?.networkStorageSession() else {
        assertionFailure()
        return false
    }
    guard schemeWasUpgradedDueToDynamicHSTS(request) else {
        return false
    }
    // A ResourceRequest's first party for cookies and URL are the request's main document URL and URL.
    let firstPartyForCookies = WTF.URL(request.mainDocumentURL)
    let url = WTF.URL(request.url)
    return storageSession.thirdPartyCookieBlockingDecisionForRequest(
        firstPartyForCookies,
        url,
        task.frameID(),
        task.webPageProxyID(),
        task.shouldRelaxThirdPartyCookieBlocking(),
        WebKit.NetworkSession.isResourceFromKnownCrossSiteTracker(firstPartyForCookies, url),
        false,
        false
    ) != .None
}

private func updateIgnoreStrictTransportSecuritySetting(_ request: inout NSURLRequest, _ shouldIgnoreHSTS: Bool) {
    let scheme = request.url?.scheme
    if scheme == "https" {
        if shouldIgnoreHSTS && ignoreHSTS(request) {
            // The request was upgraded for some other reason than HSTS.
            // Don't ignore HSTS to avoid the risk of another downgrade.
            setIgnoreHSTS(&request, false)
        }
    } else if scheme == "http" {
        if ignoreHSTS(request) != shouldIgnoreHSTS {
            setIgnoreHSTS(&request, shouldIgnoreHSTS)
        }
    }
}

// MARK: The delegate's task callbacks

extension WKNetworkSessionDelegate {
    // Their lookups are main thread only, which Swift does not check, as the callbacks are: the session's delegate
    // queue is the main queue. Each callback uses its task synchronously and sends it nowhere.

    @objc(URLSession:task:didSendBodyData:totalBytesSent:totalBytesExpectedToSend:)
    func didSendBodyData(
        _ session: URLSession,
        task: URLSessionTask,
        bytesSent: Int64,
        totalBytesSent: Int64,
        totalBytesExpectedToSend: Int64
    ) {
        if let networkDataTask = existingTask(task) {
            // Safety: didSendData takes these int64_t values as uint64_t; -1, an unknown size, becomes UInt64.max.
            networkDataTask.didSendData(UInt64(bitPattern: totalBytesSent), UInt64(bitPattern: totalBytesExpectedToSend))
        }
    }

    @objc(URLSession:task:needNewBodyStream:)
    func needNewBodyStream(_ session: URLSession, task: URLSessionTask, completionHandler: @escaping @Sendable (InputStream?) -> Void) {
        guard let networkDataTask = existingTask(task) else {
            completionHandler(nil)
            return
        }

        completionHandler(WebKit.delegateHTTPBodyStream(networkDataTask))
    }

    @objc(URLSession:task:willPerformHTTPRedirection:newRequest:completionHandler:)
    func willPerformHTTPRedirection(
        _ session: URLSession,
        task: URLSessionTask,
        response: HTTPURLResponse,
        request: NSURLRequest,
        completionHandler: @escaping @Sendable (NSURLRequest?) -> Void
    ) {
        if let networkDataTask = existingTask(task) {
            let shouldIgnoreHSTS = shouldIgnoreHSTSAfterRedirect(networkDataTask, request)
            if shouldIgnoreHSTS {
                var newRequest = downgradeRequest(request)
                assert(newRequest.url?.scheme == "http")

                updateIgnoreStrictTransportSecuritySetting(&newRequest, shouldIgnoreHSTS)
                completionHandler(newRequest)
                return
            }

            WebKit.delegateWillPerformRedirection(networkDataTask, response, request) { redirectedRequest, allowOnlyPartitionedCookies in
                // A null request (the redirect is cancelled) goes to NSURLSession as nil.
                guard let redirectedRequest else {
                    completionHandler(nil)
                    return
                }
                var nsRequest = urlRequest(from: redirectedRequest)
                updateIgnoreStrictTransportSecuritySetting(&nsRequest, shouldIgnoreHSTS)
                // The HSTS update comes before the partitioned-cookie step.
                if allowOnlyPartitionedCookies {
                    nsRequest = urlRequest(from: WebKit.requestAllowingOnlyPartitionedCookies(nsRequest))
                }
                completionHandler(nsRequest)
            }
        } else if let webSocketTask = existingWebSocketTask(task) {
            WebKit.delegateWillPerformRedirection(webSocketTask, response, request) { redirectedRequest in
                completionHandler(redirectedRequest.map { urlRequest(from: $0) })
            }
        } else {
            completionHandler(nil)
        }
    }

    @objc(URLSession:task:_schemeUpgraded:completionHandler:)
    func schemeUpgraded(
        _ session: URLSession,
        task: URLSessionTask,
        request: NSURLRequest,
        completionHandler: @escaping @Sendable (NSURLRequest?) -> Void
    ) {
        if let networkDataTask = existingTask(task) {
            let shouldIgnoreHSTS = shouldIgnoreHSTSAfterSchemeUpgrade(networkDataTask, request)
            if shouldIgnoreHSTS {
                var newRequest = downgradeRequest(request)
                assert(newRequest.url?.scheme == "http")

                updateIgnoreStrictTransportSecuritySetting(&newRequest, shouldIgnoreHSTS)
                completionHandler(newRequest)
                return
            }

            WebKit.delegateWillPerformSchemeUpgrade(networkDataTask, task, request) { upgradedRequest in
                // A null request (the upgrade is cancelled) goes to NSURLSession as nil.
                guard let upgradedRequest else {
                    completionHandler(nil)
                    return
                }
                var nsRequest = urlRequest(from: upgradedRequest)
                updateIgnoreStrictTransportSecuritySetting(&nsRequest, shouldIgnoreHSTS)
                completionHandler(nsRequest)
            }
        } else {
            completionHandler(nil)
        }
    }

    @objc(URLSession:task:_needsCompressionDictionaryWithSHA256:completionHandler:)
    func needsCompressionDictionary(
        _ session: URLSession,
        task: URLSessionTask,
        sha256: NSData,
        completionHandler: @escaping @Sendable (NSData?) -> Void
    ) {
        guard let networkDataTask = existingTask(task) else {
            completionHandler(nil)
            return
        }

        // NSData stays NSData across delegateNeedsCompressionDictionary (CFData, which Swift does not bridge to Data): no copy.
        WebKit.delegateNeedsCompressionDictionary(networkDataTask, sha256 as CFData) { dictionaryData in
            completionHandler(dictionaryData as NSData?)
        }
    }

    // Main thread only, which Swift does not check.
    @objc(URLSession:task:didCompleteWithError:)
    func didCompleteWithError(_ session: URLSession, task: URLSessionTask, error completionError: NSError?) {
        var updatedError = completionError
        if let error = updatedError {
            var newUserInfo = error.userInfo
            newUserInfo["networkTaskDescription"] = task.description
            if let networkDataTask = existingTask(task) {
                newUserInfo["networkTaskMetricsPrivacyStance"] = privacyStanceToString(
                    networkLoadMetrics(of: networkDataTask).privacyStance
                )
                if let report = WebKit.resolutionReportOfError(error) {
                    newUserInfo["networkResolutionReport"] = report
                } else {
                    // This can be removed when the CFNetwork loader is no longer in use
                    for underlyingError in error.underlyingErrors {
                        if let report = WebKit.resolutionReportOfError(underlyingError as NSError) {
                            newUserInfo["networkResolutionReport"] = report
                            break
                        }
                    }
                }
            }
            updatedError = NSError(domain: error.domain, code: error.code, userInfo: newUserInfo)
        }

        if let networkDataTask = existingTask(task) {
            networkDataTask.didCompleteWithError(WebCore.ResourceError(updatedError), networkLoadMetrics(of: networkDataTask))
        } else if let webSocketTask = existingWebSocketTask(task) {
            // Even if error is null here, it's an error to close a WebSocket without a close frame which should be received
            // in URLSession:webSocketTask:didCloseWithCode:reason: but this can be hit in some TCP error cases like rdar://110487778
            webSocketTask.didClose(closeEventCodeAbnormalClosure, WTF.String())
        } else if let updatedError {
            guard let downloadID = withTaskMaps({ $0.downloadMap.removeValue(forKey: task.taskIdentifier) }) ?? nil else {
                return
            }
            if sessionState == nil {
                return
            }

            let resumeDataObject = updatedError.userInfo["NSURLSessionDownloadTaskResumeData"]
            let resumeData = resumeDataObject as? Data
            if let resumeDataObject, resumeData == nil {
                networkSessionLog.log(
                    "Download task \(task.taskIdentifier) finished with resume data of wrong class: \(NSStringFromClass(type(of: resumeDataObject as AnyObject)))"
                )
                assertionFailure()
            }

            // The download, if it is gone, has nothing to fail.
            WebKit.downloadFor(downloadID)?.didFail(WebCore.ResourceError(updatedError), (resumeData ?? Data()).span)
        }
    }

    @objc(URLSession:task:didFinishCollectingMetrics:)
    func didFinishCollecting(_ session: URLSession, task: URLSessionTask, metrics: URLSessionTaskMetrics) {
        guard let networkDataTask = existingTask(task) else {
            return
        }
        let transactionMetrics = metrics.transactionMetrics
        let lastMetrics = transactionMetrics.last

        func monotonic(_ date: Date?) -> WTF.MonotonicTime {
            monotonicTime(fromEpochSeconds: date?.timeIntervalSince1970 ?? 0)
        }

        var loadMetrics = networkLoadMetrics(of: networkDataTask)
        loadMetrics.redirectStart = monotonic(transactionMetrics.first?.fetchStartDate)
        loadMetrics.fetchStart = monotonic(lastMetrics?.fetchStartDate)
        loadMetrics.domainLookupStart = monotonic(lastMetrics?.domainLookupStartDate)
        loadMetrics.domainLookupEnd = monotonic(lastMetrics?.domainLookupEndDate)
        loadMetrics.connectStart = monotonic(lastMetrics?.connectStartDate)
        if lastMetrics?.isReusedConnection == true && lastMetrics?.response?.url?.scheme == "https" {
            loadMetrics.secureConnectionStart = WebCore.reusedTLSConnectionSentinel
        } else {
            loadMetrics.secureConnectionStart = monotonic(lastMetrics?.secureConnectionStartDate)
        }
        loadMetrics.connectEnd = monotonic(lastMetrics?.connectEndDate)
        loadMetrics.requestStart = monotonic(lastMetrics?.requestStartDate)
        // Sometimes, likely because of <rdar://90997689>, responseStart is before requestStart. If this happens, use the later of the two.
        let responseStart = monotonic(lastMetrics?.responseStartDate)
        loadMetrics.responseStart =
            loadMetrics.requestStart.secondsSinceEpoch().value() < responseStart.secondsSinceEpoch().value()
            ? responseStart : loadMetrics.requestStart
        loadMetrics.responseEnd = monotonic(lastMetrics?.responseEndDate)
        loadMetrics.markComplete()
        loadMetrics.redirectCount = UInt16(truncatingIfNeeded: metrics.redirectCount)
        loadMetrics.protocol = lastMetrics?.networkProtocolName.map { WTF.String($0) } ?? WTF.String()
        loadMetrics.cellular = lastMetrics?.isCellular ?? false
        loadMetrics.expensive = lastMetrics?.isExpensive ?? false
        loadMetrics.constrained = lastMetrics?.isConstrained ?? false
        loadMetrics.multipath = lastMetrics?.isMultipath ?? false
        loadMetrics.isReusedConnection = lastMetrics?.isReusedConnection ?? false
        loadMetrics.privacyStance = lastMetrics.map { toPrivacyStance($0._privacyStance) } ?? .Unknown
        loadMetrics.responseBodyBytesReceived = UInt64(bitPattern: lastMetrics?.countOfResponseBodyBytesReceived ?? 0)
        loadMetrics.responseBodyDecodedSize = UInt64(bitPattern: lastMetrics?.countOfResponseBodyBytesAfterDecoding ?? 0)

        // Sometimes the encoded body bytes received contains a few (3 or so) bytes from the header when there is no body.
        // When this happens, trim our metrics to make more sense.
        if loadMetrics.responseBodyDecodedSize == 0 {
            loadMetrics.responseBodyBytesReceived = 0
        }

        if WebKit.shouldCaptureExtraNetworkLoadMetricsOfTask(networkDataTask) {
            var remoteAddress = lastMetrics?.remoteAddress
            if let port = lastMetrics?.remotePort.map({ UInt32(truncatingIfNeeded: $0) }), port != 0 {
                remoteAddress = "\(remoteAddress ?? ""):\(port)"
            }

            var requestHeaderBytesSent: UInt64 = 0
            var responseHeaderBytesReceived: UInt64 = 0
            for transaction in metrics.transactionMetrics {
                // Safety: wraps at 2^64; the counts are NSInteger, added as uint64_t.
                requestHeaderBytesSent &+= UInt64(bitPattern: transaction.countOfRequestHeaderBytesSent)
                // Safety: as above.
                responseHeaderBytesReceived &+= UInt64(bitPattern: transaction.countOfResponseHeaderBytesReceived)
            }

            func wtfString(_ string: Swift.String?) -> WTF.String {
                string.map { WTF.String($0) } ?? WTF.String()
            }

            // The request and its header dictionary are read as the objects CFNetwork made, so the headers keep the
            // dictionary's order: `request` bridges to URLRequest, and its `allHTTPHeaderFields` to a Swift Dictionary.
            var headers = WebCore.HTTPHeaderMap()
            if let requestHeaders = lastMetrics?.value(forKeyPath: "request.allHTTPHeaderFields") as? NSDictionary {
                for case (let name as NSString, let value as NSString) in requestHeaders {
                    headers.set(WTF.String(name as CFString), WTF.String(value as CFString))
                }
            }
            WebKit.setAdditionalNetworkLoadMetrics(
                &loadMetrics,
                toNetworkLoadPriority(task.priority),
                wtfString(remoteAddress),
                wtfString(lastMetrics?._connectionIdentifier?.uuidString),
                wtfString(lastMetrics?.negotiatedTLSProtocolVersion.flatMap { stringForTLSProtocolVersion($0.rawValue) }),
                wtfString(lastMetrics?.negotiatedTLSCipherSuite.flatMap { stringForTLSCipherSuite($0.rawValue) }),
                headers,
                requestHeaderBytesSent,
                responseHeaderBytesReceived,
                UInt64(bitPattern: task.countOfBytesSent),
                lastMetrics?.isProxyConnection ?? false
            )
        }
        WebKit.setNetworkLoadMetricsOfTask(networkDataTask, consuming: loadMetrics)
    }

    @objc(URLSession:task:didReceiveInformationalResponse:)
    func didReceiveInformationalResponse(_ session: URLSession, task: URLSessionTask, response: HTTPURLResponse) {
        if let networkDataTask = existingTask(task) {
            precondition(Thread.isMainThread)

            // Capture the timestamp when the first interim (1xx) response is received.
            // https://github.com/w3c/resource-timing/pull/408
            var loadMetrics = networkLoadMetrics(of: networkDataTask)
            if loadMetrics.firstInterimResponseStart.secondsSinceEpoch().value() == 0 {
                loadMetrics.firstInterimResponseStart = WTF.MonotonicTime.now()
                WebKit.setNetworkLoadMetricsOfTask(networkDataTask, consuming: loadMetrics)
            }

            WebKit.didReceiveInformationalResponseOfTask(networkDataTask, consuming: WebCore.ResourceResponse(response))
        }
    }

    // FIXME: Remove when rdar://108002223 can be resolved.
    @objc(URLSession:task:_didReceiveInformationalResponse:)
    func didReceiveInformationalResponseSPI(_ session: URLSession, task: URLSessionTask, response: URLResponse) {
        if let httpResponse = response as? HTTPURLResponse {
            didReceiveInformationalResponse(session, task: task, response: httpResponse)
        }
    }

    @objc(URLSession:dataTask:didReceiveResponse:completionHandler:)
    func didReceiveResponse(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        response: URLResponse,
        completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void
    ) {
        guard let networkDataTask = existingTask(dataTask) else {
            completionHandler(.cancel)
            return
        }
        precondition(Thread.isMainThread)

        let taskMetrics = dataTask._incompleteTaskMetrics
        let metrics = taskMetrics?.transactionMetrics.last
        var privateRelayed = WebKit.PrivateRelayed.No
        if let metrics, metrics._privacyStance == nw_connection_privacy_stance_proxied {
            privateRelayed = .Yes
        }

        let negotiatedLegacyTLS = checkForLegacyTLS(metrics)

        // Avoid MIME type sniffing if the response comes back as 304 Not Modified.
        let httpResponse = response as? HTTPURLResponse
        let statusCode = httpResponse?.statusCode ?? 0
        let isNoSniff = httpResponse?.value(forHTTPHeaderField: "X-Content-Type-Options")?.caseInsensitiveCompare("nosniff") == .orderedSame

        let proxyName = proxyHostName(metrics)

        if Int32(truncatingIfNeeded: statusCode) != WebCore.httpStatus304NotModified {
            WebKit.delegateAdjustMIMEType(networkDataTask, response, isNoSniff)
        }

        var resourceResponse = WebCore.ResourceResponse(response)
        if !WTF.URL(response.url).hasSpecialScheme() {
            privateRelayed = .No
        }
        // Lazy initialization is not helpful in the WebKit2 case because we always end up initializing
        // all the fields when sending the response to the WebContent process over IPC.
        resourceResponse.disableLazyInitialization()

        resourceResponse.setDeprecatedNetworkLoadMetrics(
            consuming: WebCore.copyTimingData(taskMetrics, networkLoadMetrics(of: networkDataTask))
        )
        resourceResponse.setProxyName(consuming: proxyName)
        networkDataTask.didReceiveResponse(
            consuming: resourceResponse,
            negotiatedLegacyTLS,
            privateRelayed,
            consuming: WebKit.ResponseCompletionHandler { policyAction in
                completionHandler(toNSURLSessionResponseDisposition(policyAction))
            }
        )
    }

    // The per-chunk path: the chunk stays the object CFNetwork delivered (no `Data` bridging), and delegateDidReceiveData takes it as an `NSObject *`.
    @objc(URLSession:dataTask:didReceiveData:)
    func didReceiveData(_ session: URLSession, dataTask: URLSessionDataTask, data: NSData) {
        if let networkDataTask = existingTask(dataTask) {
            WebKit.delegateDidReceiveData(networkDataTask, data)
        }
    }
}

#endif
