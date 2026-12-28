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
import Security
import WebKit_Internal
import wtf

// The delegate's challenge, TLS, download and WebSocket callbacks, and the helpers they use. Each runs on the main
// queue: main thread only, which Swift does not check. The completion handlers are
// called, or passed on wrapped, before an entry returns; none is stored here.

private typealias ChallengeCompletion = (WebKit.AuthenticationChallengeDisposition, WebCore.Credential) -> Void

private func toNSURLSessionAuthChallengeDisposition(
    _ disposition: WebKit.AuthenticationChallengeDisposition
) -> URLSession.AuthChallengeDisposition {
    switch disposition {
    case .UseCredential:
        return .useCredential
    case .PerformDefaultHandling:
        return .performDefaultHandling
    case .Cancel:
        return .cancelAuthenticationChallenge
    case .RejectProtectionSpaceAndContinue:
        return .rejectProtectionSpace
    @unknown default:
        preconditionFailure()
    }
}

/// The name of a TLS protocol version, or nil for a version it does not name.
func stringForTLSProtocolVersion(_ protocolVersion: UInt16) -> Swift.String? {
    switch protocolVersion {
    case 0x0301:
        return "TLS 1.0"
    case 0x0302:
        return "TLS 1.1"
    case 0x0303:
        return "TLS 1.2"
    case 0x0304:
        return "TLS 1.3"
    case 0xFEFF:
        return "DTLS 1.0"
    case 0xFEFD:
        return "DTLS 1.2"
    default:
        return nil
    }
}

/// The name of a TLS cipher suite, or nil for a suite it does not name.
func stringForTLSCipherSuite(_ suite: UInt16) -> Swift.String? {
    // FIXME: rdar://128061442
    switch tls_ciphersuite_t(rawValue: suite) {
    case .RSA_WITH_3DES_EDE_CBC_SHA: return "RSA_WITH_3DES_EDE_CBC_SHA"
    case .RSA_WITH_AES_128_CBC_SHA: return "RSA_WITH_AES_128_CBC_SHA"
    case .RSA_WITH_AES_256_CBC_SHA: return "RSA_WITH_AES_256_CBC_SHA"
    case .RSA_WITH_AES_128_GCM_SHA256: return "RSA_WITH_AES_128_GCM_SHA256"
    case .RSA_WITH_AES_256_GCM_SHA384: return "RSA_WITH_AES_256_GCM_SHA384"
    case .RSA_WITH_AES_128_CBC_SHA256: return "RSA_WITH_AES_128_CBC_SHA256"
    case .RSA_WITH_AES_256_CBC_SHA256: return "RSA_WITH_AES_256_CBC_SHA256"
    case .ECDHE_ECDSA_WITH_3DES_EDE_CBC_SHA: return "ECDHE_ECDSA_WITH_3DES_EDE_CBC_SHA"
    case .ECDHE_ECDSA_WITH_AES_128_CBC_SHA: return "ECDHE_ECDSA_WITH_AES_128_CBC_SHA"
    case .ECDHE_ECDSA_WITH_AES_256_CBC_SHA: return "ECDHE_ECDSA_WITH_AES_256_CBC_SHA"
    case .ECDHE_RSA_WITH_3DES_EDE_CBC_SHA: return "ECDHE_RSA_WITH_3DES_EDE_CBC_SHA"
    case .ECDHE_RSA_WITH_AES_128_CBC_SHA: return "ECDHE_RSA_WITH_AES_128_CBC_SHA"
    case .ECDHE_RSA_WITH_AES_256_CBC_SHA: return "ECDHE_RSA_WITH_AES_256_CBC_SHA"
    case .ECDHE_ECDSA_WITH_AES_128_CBC_SHA256: return "ECDHE_ECDSA_WITH_AES_128_CBC_SHA256"
    case .ECDHE_ECDSA_WITH_AES_256_CBC_SHA384: return "ECDHE_ECDSA_WITH_AES_256_CBC_SHA384"
    case .ECDHE_RSA_WITH_AES_128_CBC_SHA256: return "ECDHE_RSA_WITH_AES_128_CBC_SHA256"
    case .ECDHE_RSA_WITH_AES_256_CBC_SHA384: return "ECDHE_RSA_WITH_AES_256_CBC_SHA384"
    case .ECDHE_ECDSA_WITH_AES_128_GCM_SHA256: return "ECDHE_ECDSA_WITH_AES_128_GCM_SHA256"
    case .ECDHE_ECDSA_WITH_AES_256_GCM_SHA384: return "ECDHE_ECDSA_WITH_AES_256_GCM_SHA384"
    case .ECDHE_RSA_WITH_AES_128_GCM_SHA256: return "ECDHE_RSA_WITH_AES_128_GCM_SHA256"
    case .ECDHE_RSA_WITH_AES_256_GCM_SHA384: return "ECDHE_RSA_WITH_AES_256_GCM_SHA384"
    case .ECDHE_RSA_WITH_CHACHA20_POLY1305_SHA256: return "ECDHE_RSA_WITH_CHACHA20_POLY1305_SHA256"
    case .ECDHE_ECDSA_WITH_CHACHA20_POLY1305_SHA256: return "ECDHE_ECDSA_WITH_CHACHA20_POLY1305_SHA256"
    case .AES_128_GCM_SHA256: return "AES_128_GCM_SHA256"
    case .AES_256_GCM_SHA384: return "AES_256_GCM_SHA384"
    case .CHACHA20_POLY1305_SHA256: return "CHACHA20_POLY1305_SHA256"
    default:
        return nil
    }
}

func checkForLegacyTLS(_ metrics: URLSessionTaskTransactionMetrics?) -> WebKit.NegotiatedLegacyTLS {
    let tlsVersion = metrics?.negotiatedTLSProtocolVersion?.rawValue ?? 0
    if tlsVersion == 0x0301 || tlsVersion == 0x0302 {
        return .Yes
    }

    switch metrics?.negotiatedTLSCipherSuite?.rawValue ?? 0 {
    case TLS_ECDH_ECDSA_WITH_3DES_EDE_CBC_SHA,
        TLS_ECDHE_ECDSA_WITH_3DES_EDE_CBC_SHA,
        TLS_ECDH_RSA_WITH_3DES_EDE_CBC_SHA,
        TLS_ECDHE_RSA_WITH_3DES_EDE_CBC_SHA,
        TLS_ECDH_anon_WITH_3DES_EDE_CBC_SHA,
        TLS_RSA_WITH_3DES_EDE_CBC_SHA,
        TLS_DH_DSS_WITH_3DES_EDE_CBC_SHA,
        TLS_DH_RSA_WITH_3DES_EDE_CBC_SHA,
        TLS_DHE_DSS_WITH_3DES_EDE_CBC_SHA,
        TLS_DHE_RSA_WITH_3DES_EDE_CBC_SHA,
        TLS_DH_anon_WITH_3DES_EDE_CBC_SHA,
        TLS_PSK_WITH_3DES_EDE_CBC_SHA,
        TLS_DHE_PSK_WITH_3DES_EDE_CBC_SHA,
        TLS_RSA_PSK_WITH_3DES_EDE_CBC_SHA,
        SSL_RSA_WITH_3DES_EDE_CBC_MD5:
        return .Yes
    default:
        return .No
    }
}

/// Stores a ForSession credential as the default for the challenge's protection space, and passes on a
/// non-persistent copy of it.
///
/// Main thread only, which Swift does not check.
private func createChallengeCompletionHandler(
    sessionID: PAL.SessionID,
    challenge: WebCore.AuthenticationChallenge,
    partition: WTF.String,
    completionHandler: @escaping ChallengeCompletion
) -> ChallengeCompletion {
    { disposition, credential in
        if credential.persistence() == .ForSession && WebKit.isPasswordBased(challenge) {
            let nonPersistentCredential = WebKit.nonPersistentCredential(credential)
            let urlToStore = WebKit.urlToStoreCredentialFor(challenge)
            if !WebKit.storeCredential(sessionID, partition, nonPersistentCredential, challenge, urlToStore) {
                assertionFailure()
            }

            completionHandler(disposition, nonPersistentCredential)
            return
        }
        completionHandler(disposition, credential)
    }
}

/// A C++ completion handler that passes on to `completion`.
private func challengeResponseCompletionHandler(_ completion: @escaping ChallengeCompletion) -> WebKit.ChallengeResponseCompletionHandler {
    WebKit.ChallengeResponseCompletionHandler { response in
        completion(response.disposition, response.credential)
    }
}

/// Whether the session has no proxy configurations.
private func proxyConfigsAreEmpty(_ session: WebKit.NetworkSessionCocoa) -> Bool {
    #if compiler(>=6.2) && hasFeature(ImportUnsafeCxxMethodsAsAlwaysUnsafe)
    unsafe session.proxyConfigs().pointee.isEmpty() // read while the caller holds the session
    #else
    unsafe session.__proxyConfigsUnsafe().pointee.isEmpty() // read while the caller holds the session
    #endif
}

/// Main thread only, which Swift does not check.
private func setClientAuditToken(_ challenge: URLAuthenticationChallenge) {
    if let auditData = WebKit.sourceApplicationAuditDataForNetworkProcess() {
        if let serverTrust = challenge.protectionSpace.serverTrust {
            SecTrustSetClientAuditToken(serverTrust, auditData)
        }
    }
}

extension WKNetworkSessionDelegate {
    func urlSession(_ session: URLSession, didBecomeInvalidWithError error: (any Error)?) {
        // Other sessions lose their wrappers before they become invalid, but a session that a proxy
        // change replaced keeps its wrapper until it finishes its tasks. The wrapper owns the session
        // and this delegate, and can let go of both here.
        guard hasWrapper else {
            return
        }
        sessionState?.replacedSessionDidBecomeInvalid(session)
    }

    private var hasWrapper: Bool {
        withTaskMaps { _ in true } != nil
    }

    @objc(URLSession:task:didReceiveChallenge:completionHandler:)
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        guard let sessionCocoa = networkSession(for: task), task.state != .canceling else {
            completionHandler(.cancelAuthenticationChallenge, nil)
            return
        }

        let taskIdentifier = task.taskIdentifier
        let sessionID = sessionCocoa.sessionID()
        let fastServerTrustEvaluationEnabled = sessionCocoa.fastServerTrustEvaluationEnabled()

        // Proxy authentication is handled by CFNetwork internally. We can get here if the user cancels
        // CFNetwork authentication dialog, and we shouldn't ask the client to display another one in that case.
        if challenge.protectionSpace.isProxy()
            && proxyConfigsAreEmpty(sessionCocoa)
            && !sessionCocoa.preventsSystemHTTPProxyAuthentication()
        {
            return completionHandler(.useCredential, nil)
        }

        var negotiatedLegacyTLS = WebKit.NegotiatedLegacyTLS.No

        if challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust {
            setClientAuditToken(challenge)

            negotiatedLegacyTLS = checkForLegacyTLS(task._incompleteTaskMetrics.transactionMetrics.last)
            if negotiatedLegacyTLS == .Yes && task._preconnect {
                return completionHandler(.cancelAuthenticationChallenge, nil)
            }

            // Handle server trust evaluation at platform-level if requested, for performance reasons and to use ATS defaults.
            if fastServerTrustEvaluationEnabled && negotiatedLegacyTLS == .No {
                let networkDataTask = existingTask(task)
                if let networkDataTask {
                    let protectionSpace = challenge.protectionSpace
                    networkDataTask.didNegotiateModernTLS(
                        WebKit.urlFromString(
                            WTF.String("\(protectionSpace.protocol ?? "")://\(protectionSpace.host):\(protectionSpace.port)")
                        )
                    )
                }
                let legacyTLS = negotiatedLegacyTLS
                // The block holds the data task until the evaluation ends (evaluateServerTrust, on the main queue).
                WebKit.evaluateServerTrust(
                    challenge,
                    networkDataTask,
                    consuming: WebKit.TrustEvaluationCompletionHandler { [weak self] evaluation in
                        guard let self, hasWrapper else {
                            return completionHandler(.cancelAuthenticationChallenge, nil)
                        }
                        let heldTask = withExtendedLifetime(evaluation.task) { $0.get() }
                        // The session is gone when its state is.
                        if evaluation.trustResult == noErr || sessionState == nil {
                            completionHandler(.performDefaultHandling, nil)
                            return
                        }
                        processServerTrustEvaluation(
                            sessionID: sessionID,
                            fastServerTrustEvaluationEnabled: fastServerTrustEvaluationEnabled,
                            challenge: WebKit.challengeOf(evaluation),
                            negotiatedLegacyTLS: legacyTLS,
                            taskIdentifier: taskIdentifier,
                            networkDataTask: heldTask,
                            completionHandler: completionHandler
                        )
                    }
                )
                return
            }
        }

        continueDidReceiveChallenge(
            sessionID: sessionID,
            fastServerTrustEvaluationEnabled: fastServerTrustEvaluationEnabled,
            challenge: challenge,
            negotiatedLegacyTLS: negotiatedLegacyTLS,
            taskIdentifier: taskIdentifier,
            networkDataTask: existingTask(task)
        ) { disposition, credential in
            completionHandler(toNSURLSessionAuthChallengeDisposition(disposition), credential.nsCredential())
        }
    }

    private func processServerTrustEvaluation(
        sessionID: PAL.SessionID,
        fastServerTrustEvaluationEnabled: Bool,
        challenge: URLAuthenticationChallenge,
        negotiatedLegacyTLS: WebKit.NegotiatedLegacyTLS,
        taskIdentifier: Int,
        networkDataTask: WebKit.NetworkDataTaskCocoa?,
        completionHandler: @escaping @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        let secTrust = challenge.protectionSpace.serverTrust
        continueDidReceiveChallenge(
            sessionID: sessionID,
            fastServerTrustEvaluationEnabled: fastServerTrustEvaluationEnabled,
            challenge: challenge,
            negotiatedLegacyTLS: negotiatedLegacyTLS,
            taskIdentifier: taskIdentifier,
            networkDataTask: networkDataTask
        ) { disposition, credential in
            // FIXME: UIProcess should send us back non nil credentials but the credential IPC encoder currently only serializes ns credentials for username/password.
            if disposition == .UseCredential && credential.nsCredential() == nil {
                completionHandler(.useCredential, secTrust.map { URLCredential(trust: $0) })
                return
            }
            completionHandler(toNSURLSessionAuthChallengeDisposition(disposition), credential.nsCredential())
        }
    }

    /// Main thread only, which Swift does not check.
    private func continueDidReceiveChallenge(
        sessionID: PAL.SessionID,
        fastServerTrustEvaluationEnabled: Bool,
        challenge: URLAuthenticationChallenge,
        negotiatedLegacyTLS: WebKit.NegotiatedLegacyTLS,
        taskIdentifier: Int,
        networkDataTask: WebKit.NetworkDataTaskCocoa?,
        completionHandler: @escaping ChallengeCompletion
    ) {
        let authenticationChallenge = WebCore.AuthenticationChallenge(challenge)
        guard let networkDataTask else {
            let maps = withTaskMaps { ($0.webSocketDataTaskMap[taskIdentifier], $0.downloadMap[taskIdentifier]) }
            if let weakWebSocketTask = maps?.0, let webSocketTask = withExtendedLifetime(weakWebSocketTask.get(), { $0.get() }) {
                let challengeCompletionHandler = createChallengeCompletionHandler(
                    sessionID: sessionID,
                    challenge: authenticationChallenge,
                    partition: webSocketTask.partition(),
                    completionHandler: completionHandler
                )
                WebKit.didReceiveChallengeForWebSocketTask(
                    sessionID,
                    webSocketTask,
                    authenticationChallenge,
                    negotiatedLegacyTLS,
                    consuming: challengeResponseCompletionHandler(challengeCompletionHandler)
                )
                return
            }
            if let downloadID = maps?.1 {
                // The download, if it is gone, cancels the challenge.
                guard let download = WebKit.downloadFor(downloadID) else {
                    completionHandler(.Cancel, WebCore.Credential())
                    return
                }
                // Received an authentication challenge for a download being resumed.
                download.didReceiveChallenge(
                    authenticationChallenge,
                    consuming: WebKit.challengeCompletionHandler(consuming: challengeResponseCompletionHandler(completionHandler))
                )
                return
            }
            completionHandler(.Cancel, WebCore.Credential())
            return
        }

        let challengeCompletionHandler = createChallengeCompletionHandler(
            sessionID: sessionID,
            challenge: authenticationChallenge,
            partition: WebKit.partitionOfTask(networkDataTask),
            completionHandler: completionHandler
        )
        if negotiatedLegacyTLS == .Yes && fastServerTrustEvaluationEnabled && !WebKit.isTopLevelNavigationTask(networkDataTask) {
            return challengeCompletionHandler(.Cancel, WebCore.Credential())
        }

        networkDataTask.didReceiveChallenge(
            consuming: authenticationChallenge,
            negotiatedLegacyTLS,
            consuming: WebKit.challengeCompletionHandler(consuming: challengeResponseCompletionHandler(challengeCompletionHandler))
        )
    }

    // MARK: Downloads

    // The class conforms to no task, download or WebSocket delegate protocol: NSURLSession finds these by selector, so each entry
    // is spelled `@objc(<selector>)` with the Objective-C types.
    // Main thread only, which Swift does not check.
    @objc(URLSession:downloadTask:didFinishDownloadingToURL:)
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: NSURL) {
        guard let downloadID = withTaskMaps({ $0.downloadMap.removeValue(forKey: downloadTask.taskIdentifier) }) ?? nil else {
            return
        }
        if sessionState != nil {
            WebKit.downloadFor(downloadID)?.didFinish()
        }
    }

    // Main thread only, which Swift does not check.
    @objc(URLSession:downloadTask:didWriteData:totalBytesWritten:totalBytesExpectedToWrite:)
    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        assert(existingTask(downloadTask) == nil, "The NetworkDataTask should be destroyed immediately after didBecomeDownloadTask returns")

        guard let downloadID = withTaskMaps({ $0.downloadMap[downloadTask.taskIdentifier] }) ?? nil else {
            return
        }
        if sessionState != nil, let download = WebKit.downloadFor(downloadID) {
            // Safety: Download takes these int64_t values as uint64_t; -1, an unknown size, becomes UInt64.max.
            let written = UInt64(bitPattern: bytesWritten)
            // Safety: Download takes these int64_t values as uint64_t; -1, an unknown size, becomes UInt64.max.
            let totalWritten = UInt64(bitPattern: totalBytesWritten)
            // Safety: Download takes these int64_t values as uint64_t; -1, an unknown size, becomes UInt64.max.
            let totalExpected = UInt64(bitPattern: totalBytesExpectedToWrite)
            download.didReceiveData(written, totalWritten, totalExpected)
        }
    }

    @objc(URLSession:dataTask:didBecomeDownloadTask:)
    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didBecome downloadTask: URLSessionDownloadTask) {
        guard let networkDataTask = existingTask(dataTask), let sessionCocoa = WebKit.networkSessionCocoa(networkDataTask) else {
            return
        }

        guard let downloadID = Optional(fromCxx: WebKit.pendingDownloadIDOfTask(networkDataTask)) else {
            preconditionFailure()
        }
        WebKit.dataTaskBecameDownloadTask(networkDataTask, downloadID, downloadTask, sessionCocoa)

        let alreadyAdded = withTaskMaps { $0.downloadMap.updateValue(downloadID, forKey: downloadTask.taskIdentifier) != nil }
        precondition(alreadyAdded == false)
    }

    // MARK: WebSockets

    @objc(URLSession:webSocketTask:didOpenWithProtocol:)
    func urlSession(_ session: URLSession, webSocketTask task: URLSessionWebSocketTask, didOpenWithProtocol protocol: NSString?) {
        if let webSocketTask = existingWebSocketTask(task) {
            // CFString, so that the protocol is not bridged to a Swift String, which replaces lone surrogates.
            webSocketTask.didConnect(`protocol`.map { WTF.String($0 as CFString) } ?? WTF.String())
        }
    }

    @objc(URLSession:webSocketTask:didCloseWithCode:reason:)
    func urlSession(
        _ session: URLSession,
        webSocketTask task: URLSessionWebSocketTask,
        didCloseWith closeCode: URLSessionWebSocketTask.CloseCode,
        reason: NSData?
    ) {
        if let webSocketTask = existingWebSocketTask(task) {
            // FIXME: We can re-enable ASSERT below once NSURLSession bug rdar://problem/72383646 is fixed.
            // ASSERT([reason isEqualToData:task.closeReason]);
            assert(closeCode == task.closeCode)
            // NSString's UTF-8 decoding, which differs from Swift's on a byte order mark.
            let closeReason = reason.flatMap { NSString(data: $0 as Data, encoding: Swift.String.Encoding.utf8.rawValue) }
            webSocketTask.didClose(
                UInt16(truncatingIfNeeded: closeCode.rawValue),
                closeReason.map { WTF.String($0 as CFString) } ?? WTF.String()
            )
        }
    }
}

#endif
