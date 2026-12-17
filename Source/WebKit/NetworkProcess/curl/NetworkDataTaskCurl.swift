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
import WebKit_Internal.NetworkLoaderCurlCxx

// The curl task's members that are Swift's: its state, its upload progress, the redirect tests, the HTTP, proxy and
// server trust challenge answers, the cookie-blocking test and the load metrics it fills in. The constructor and
// destructor (limitation 55), the curl request's creation, every member taking an rvalue reference or answering
// through a CompletionHandler (the redirect policy, the challenges' questions, the download file), the received data
// (its buffer's segments), and the cookie reads and writes on the storage session and the suggested file name are still
// the C++'s (NetworkDataTaskCurl.cpp). The completion, the failure and the response policy, the download's included,
// are Swift's.

extension WebKit.NetworkDataTaskCurl {
    @cxx
    @implementation
    public override func resume() {
        resumeTask()
    }

    @cxx
    @implementation
    public override func cancel() {
        cancelTask()
    }

    @cxx
    @implementation
    public override func invalidateAndCancel() {
        invalidateAndCancelTask()
    }

    // invalidateAndCancel()'s body, for the response policy here, which cannot call the implementation by name.
    private func invalidateAndCancelTask() {
        cancelTask()

        m_curlRequest.get()?.invalidateClient()
    }

    // The bodies of resume() and cancel(), which other members here call: both are private in the C++, and Swift
    // cannot call its implementation of a private C++ member by name (it is inaccessible as '@_spi').
    private func resumeTask() {
        assert(m_state != .Running)
        if m_state == .Canceling || m_state == .Completed {
            return
        }

        m_state = .Running

        m_curlRequest.get()?.resume()
    }

    private func cancelTask() {
        if m_state == .Canceling || m_state == .Completed {
            return
        }

        m_state = .Canceling

        m_curlRequest.get()?.cancel()

        if isDownload() {
            deleteDownloadFile()
        }
    }

    @cxx
    @implementation
    public override func state() -> WebKit.NetworkDataTaskState {
        m_state
    }

    @cxx
    @implementation
    public override func setTimingAllowFailedFlag() {
        m_failsTAOCheck = true
    }

    // The curl request's upload progress, told to the client. The notification holds the task while it runs.
    @cxx
    @implementation
    func curlDidSendData(_: WebCore.CurlRequest, _ totalBytesSent: UInt64, _ totalBytesExpectedToSend: UInt64) {
        if m_state == .Canceling || m_state == .Completed {
            return
        }

        client()?.didSendData(totalBytesSent, totalBytesExpectedToSend)
    }

    // A completed load finishes the client's load, or the download's file. Main thread only, as the curl request's
    // notifications are.
    @cxx
    @implementation
    @MainActor
    func curlDidComplete(_: WebCore.CurlRequest, _ networkLoadMetrics: WebCore.NetworkLoadMetrics) {
        if m_state == .Canceling || m_state == .Completed || (client() == nil && !isDownload()) {
            return
        }

        if isDownload() {
            let download = activeDownload()
            m_downloadDestinationFile = WTF.FileSystemImpl.FileHandle()
            download.didFinish()
            return
        }

        var metrics = networkLoadMetrics
        updateNetworkLoadMetrics(&metrics)

        client()?.didCompleteWithError(WebCore.ResourceError(), metrics)
    }

    // A failed load asks for a server trust evaluation if its certificate failed, and otherwise fails the client's
    // load, or the download when no client is left.
    @cxx
    @implementation
    @MainActor
    func curlDidFailWithError(
        _ request: WebCore.CurlRequest,
        _ resourceError: WebCore.ResourceError,
        _ certificateInfo: WebCore.CertificateInfo
    ) {
        if m_state == .Canceling || m_state == .Completed || (client() == nil && !isDownload()) {
            return
        }

        if resourceError.isCertificationVerificationError() {
            let challenge = WebCore.AuthenticationChallenge(request.resourceRequestCopy().urlCopy(), certificateInfo, resourceError)
            tryServerTrustEvaluation(consuming: challenge)
            return
        }

        if isDownload() {
            deleteDownloadFile()
            if let client = client() {
                client.didCompleteWithError(resourceError)
            } else {
                failActiveDownload(resourceError)
            }
            return
        }

        client()?.didCompleteWithError(resourceError)
    }

    // Asks the client what to do with the response: use it, ignore it, or download it to the decided file.
    @cxx
    @implementation
    @MainActor
    func invokeDidReceiveResponse() {
        // The answer holds the task while it runs, as the C++'s protectedThis did.
        let policy = WebKit.ResponseCompletionHandler { policyAction in
            self.continueAfterResponsePolicy(policyAction)
        }
        didReceiveCurrentResponse(consuming: policy)
    }

    // The body of invokeDidReceiveResponse()'s policy answer.
    @MainActor
    private func continueAfterResponsePolicy(_ policyAction: WebCore.PolicyAction) {
        if m_state == .Canceling || m_state == .Completed {
            return
        }

        switch policyAction {
        case .Use:
            m_curlRequest.get()?.completeDidReceiveResponse()
        case .Ignore:
            invalidateAndCancelTask()
        case .Download:
            m_downloadDestinationFile = WTF.FileSystemImpl.openFile(
                pendingDownloadLocationCopy(),
                .Truncate,
                .All,
                .init(),
                !m_allowOverwriteDownload
            )
            if !m_downloadDestinationFile.isValid() {
                client()?.didCompleteWithError(WebCore.ResourceError(Int32(CURLE_WRITE_ERROR.rawValue), m_response.urlCopy()))
                invalidateAndCancelTask()
                return
            }

            guard let downloadID = Optional(fromCxx: pendingDownloadID()), let session = networkSession() else {
                preconditionFailure("A download's response without its download or session")
            }
            let downloadManager = WebKit.NetworkProcess.singleton().protectedDownloadManager().get()
            let download = WebKit.Download.create(downloadManager, downloadID, self, session, suggestedFilename())
            downloadManager.dataTaskBecameDownloadTask(downloadID, consuming: download.copyRef())
            download.get().didCreateDestination(pendingDownloadLocationCopy())
            m_curlRequest.get()?.completeDidReceiveResponse()
        default:
            // NotImplemented.h's notImplemented() is a macro, which logs in debug builds only.
            break
        }
    }

    // Fails the task's download, with no resume data, as the curl port has none.
    @MainActor
    private func failActiveDownload(_ error: WebCore.ResourceError) {
        let download = activeDownload()
        // Safe: an empty span points at nothing, and Download::didFail reads it only for the call.
        unsafe download.didFail(error, .init())
    }

    // The task's download, which the download manager holds while the task writes its file. A download task always
    // has one: a missing one crashes, as the C++'s RELEASE_ASSERT did.
    @MainActor
    private func activeDownload() -> WebKit.Download {
        guard let downloadID = Optional(fromCxx: pendingDownloadID()),
            let download = WebKit.NetworkProcess.singleton().protectedDownloadManager().get().download(downloadID)
        else {
            preconditionFailure("A download task without its download")
        }
        return download
    }

    @cxx
    @implementation
    func shouldStartHTTPRedirection() -> Bool {
        let statusCode = m_response.httpStatusCode()
        if statusCode < 300 || statusCode >= 400 {
            return false
        }

        // Some 3xx status codes aren't actually redirects.
        if statusCode == 300 || statusCode == 304 || statusCode == 305 || statusCode == 306 {
            return false
        }

        return !m_response.httpHeaderField(WebCore.HTTPHeaderName.Location).isEmpty()
    }

    @cxx
    @implementation
    func shouldRedirectAsGET(_ request: WebCore.ResourceRequest, _ crossOrigin: Bool) -> Bool {
        let method = request.httpMethodCopy()
        let get = WTF.String("GET")
        let head = WTF.String("HEAD")
        if method == get || method == head {
            return false
        }

        guard request.urlCopy().protocolIsInHTTPFamily() else {
            return true
        }

        if m_response.isSeeOther() {
            return true
        }

        let post = WTF.String("POST")
        if m_response.isMovedPermanently() || m_response.isFound() {
            if method == post {
                return true
            }
        }

        let delete = WTF.String("DELETE")
        return crossOrigin && method == delete
    }

    // The redirected request the client answered with replaces the curl request, with the stored credential the
    // redirect found, if it found one. A null request leaves the task as it is.
    @cxx
    @implementation
    func continueHTTPRedirection(_ newRequest: WebCore.ResourceRequest, _ didChangeCredential: Bool) {
        if newRequest.isNull() || m_state == .Canceling {
            return
        }

        m_curlRequest.get()?.cancel()

        let curlRequest = createCurlRequest(requestWithReferrerRestrictedIfNeeded(newRequest), .NewRequest).get()
        m_curlRequest = .init(curlRequest)
        let credential = initialCredentialCopy()
        if didChangeCredential && !credential.isEmpty() {
            curlRequest.setUserPass(credential.userCopy, credential.passwordCopy)
            curlRequest.setAuthenticationScheme(.HTTPBasic)
        }

        if m_state != .Suspended {
            m_state = .Suspended
            resumeTask()
        }
    }

    // The client's answer to a proxy authentication challenge: a credential becomes the proxy's and restarts the
    // request with the request's own credential.
    @cxx
    @implementation
    @MainActor
    func continueProxyAuthentication(
        _ challenge: WebCore.AuthenticationChallenge,
        _ disposition: WebKit.AuthenticationChallengeDisposition,
        _ credential: WebCore.Credential
    ) {
        if m_state == .Canceling || m_state == .Completed {
            return
        }

        if disposition == .Cancel {
            cancelTask()
            guard let curlRequest = m_curlRequest.get() else {
                preconditionFailure("A cancelled challenge without a curl request")
            }
            client()?.didCompleteWithError(WebKit.cancelledError(curlRequest.resourceRequestCopy()))
            return
        }

        if disposition == .UseCredential && !credential.isEmpty() {
            setProxyCredential(credential)
            restartTask(challenge.protectionSpaceCopy(), requestCredential())
            return
        }

        invokeDidReceiveResponse()
    }

    // The client's answer to an HTTP authentication challenge: a credential restarts the request with it, kept by the
    // storage session for the session or for good when the task uses stored credentials.
    @cxx
    @implementation
    @MainActor
    func continueHttpAuthentication(
        _ challenge: WebCore.AuthenticationChallenge,
        _ disposition: WebKit.AuthenticationChallengeDisposition,
        _ credential: WebCore.Credential
    ) {
        if m_state == .Canceling || m_state == .Completed {
            return
        }

        if disposition == .Cancel {
            cancelTask()
            guard let curlRequest = m_curlRequest.get() else {
                preconditionFailure("A cancelled challenge without a curl request")
            }
            client()?.didCompleteWithError(WebKit.cancelledError(curlRequest.resourceRequestCopy()))
            return
        }

        if disposition == .UseCredential && !credential.isEmpty() {
            let persistence = credential.persistence()
            if storedCredentialsPolicy() == .Use && (persistence == .ForSession || persistence == .Permanent) {
                storeCredentialForChallenge(credential, challenge)
            }

            restartTask(challenge.protectionSpaceCopy(), credential)
            return
        }

        invokeDidReceiveResponse()
    }

    // The client's answer to a server trust challenge: a credential restarts the request with the request's own
    // credential, and anything else fails the task with the challenge's error.
    @cxx
    @implementation
    func continueServerTrustEvaluation(
        _ challenge: WebCore.AuthenticationChallenge,
        _ disposition: WebKit.AuthenticationChallengeDisposition,
        _ credential: WebCore.Credential
    ) {
        if m_state == .Canceling || m_state == .Completed {
            return
        }

        if disposition == .UseCredential && !credential.isEmpty() {
            restartTask(challenge.protectionSpaceCopy(), requestCredential())
            return
        }

        cancelTask()
        client()?.didCompleteWithError(challenge.errorCopy())
    }

    // The curl request's own credential, not kept by the storage session.
    private func requestCredential() -> WebCore.Credential {
        guard let curlRequest = m_curlRequest.get() else {
            return WebCore.Credential()
        }
        return WebCore.Credential(curlRequest.user(), curlRequest.password(), .None)
    }

    @cxx
    @implementation
    func restartWithCredential(_ protectionSpace: WebCore.ProtectionSpace, _ credential: WebCore.Credential) {
        restartTask(protectionSpace, credential)
    }

    // The body of restartWithCredential(), which the challenge answers call: Swift cannot call its implementation of a
    // private C++ member by name.
    private func restartTask(_ protectionSpace: borrowing WebCore.ProtectionSpace, _ credential: borrowing WebCore.Credential) {
        guard let curlRequest = m_curlRequest.get() else {
            preconditionFailure("restartWithCredential without a curl request")
        }

        let previousRequest = curlRequest.resourceRequestCopy()
        let authenticationScheme = protectionSpace.authenticationScheme()
        let shouldDisableServerTrustEvaluation =
            authenticationScheme == .ServerTrustEvaluationRequested || curlRequest.isServerTrustEvaluationDisabled()
        curlRequest.cancel()

        let newRequest = createCurlRequest(previousRequest, .ReusedRequest).get()
        m_curlRequest = .init(newRequest)
        newRequest.setAuthenticationScheme(authenticationScheme)
        newRequest.setUserPass(credential.userCopy, credential.passwordCopy)
        if shouldDisableServerTrustEvaluation {
            newRequest.disableServerTrustEvaluation()
        }

        if m_state != .Suspended {
            m_state = .Suspended
            resumeTask()
        }
    }

    // Closes the download's file before deleting it.
    @cxx
    @implementation
    func deleteDownloadFile() {
        if m_downloadDestinationFile.isValid() {
            m_downloadDestinationFile = WTF.FileSystemImpl.FileHandle()
            _ = WTF.FileSystemImpl.deleteFile(pendingDownloadLocationCopy())
        }
    }

    // Cookies are blocked for a stateless load, and otherwise as the storage session's tracking prevention decides.
    @cxx
    @implementation
    @MainActor
    func shouldBlockCookies(_ firstPartyForCookies: WTF.URL, _ url: WTF.URL) -> Bool {
        if storedCredentialsPolicy() == .EphemeralStateless {
            return true
        }

        guard let session = networkSession(),
            let storageSession = WebKit.NetworkProcess.singleton().protectedStorageSession(session.sessionID()).get()
        else {
            return false
        }

        let shouldRelaxThirdPartyCookieBlocking = WebKit.NetworkProcess.singleton()
            .shouldRelaxThirdPartyCookieBlockingForPage(m_webPageProxyID.asOptional())
        return storageSession.shouldBlockCookies(
            firstPartyForCookies,
            url,
            m_frameID.asOptional(),
            m_webPageProxyID.asOptional(),
            shouldRelaxThirdPartyCookieBlocking,
            .No
        )
    }

    @cxx
    @implementation
    func blockCookies() {
        m_blockingCookies = true
    }
}

extension WebCore.Credential {
    // Copied out while the caller holds the credential.
    fileprivate var userCopy: WTF.String {
        #if compiler(>=6.2) && hasFeature(ImportUnsafeCxxMethodsAsAlwaysUnsafe)
        unsafe user().pointee
        #else
        unsafe __userUnsafe().pointee
        #endif
    }

    // Copied out while the caller holds the credential.
    fileprivate var passwordCopy: WTF.String {
        #if compiler(>=6.2) && hasFeature(ImportUnsafeCxxMethodsAsAlwaysUnsafe)
        unsafe password().pointee
        #else
        unsafe __passwordUnsafe().pointee
        #endif
    }
}
