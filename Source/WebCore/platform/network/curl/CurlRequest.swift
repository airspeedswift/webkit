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

internal import WebCore_Private.Core.CurlParsersSwiftTypes
internal import WebCore_Private.Core.MIMETypeRegistry
internal import WebCore_Private.CurlRequest
internal import WebCore_Private.CurlSwiftBoundary

// A request's transfer: its state machine, between the main thread (the client's calls, its notifications) and the
// scheduler's thread (curl's callbacks). The C++ CurlRequest holds its identifier, and its members are implemented
// here (the extension below); the table holds the transfer until the request goes.
final class CurlRequestTransfer: CurlTransferClient, CurlRequestSchedulerClient, CurlMultipartParserClient {
    // What both threads read and write (CurlRequestStatus.swift).
    private let status: CurlRequestStatus
    private let captureExtraMetrics: Bool
    let identifier: WebCore.CurlTransferIdentifier

    // The main thread's.
    @MainActor
    private var didStartTransfer = false
    // Whether the transfer was handed to the scheduler (startWithJobManager()): a file's is only once its response completes.
    @MainActor
    private var didAddTransfer = false
    @MainActor
    private var responseCompletionHandler: (@MainActor () -> Void)?
    // The request, held from resume() until the scheduler lets the transfer go (releaseRequest()), as the C++ scheduler
    // retained it: the client's notifications go through it.
    @MainActor
    private var heldRequest: WebCore.CurlRequest?
    // Until the client is invalidated, the request's notifications are called.
    @MainActor
    private var isClientValid = true

    // The scheduler's thread's is the scheduler actor's (CurlRequestTransferState).

    @MainActor
    init(_ request: WebCore.ResourceRequest, captureExtraMetrics: Bool) {
        self.captureExtraMetrics = captureExtraMetrics
        status = CurlRequestStatus(formData: WebCore.curlResolvedFormData(request.httpBody()).get())
        identifier = CurlTransfers.shared.nextIdentifier()
        CurlTransfers.shared.insert(self, identifier)
    }

    // The curl-side state goes with the transfer, on the scheduler's thread: no task for the transfer is left, as each
    // holds it. Only a task on that thread makes the state, so before the thread starts there is none, and a transfer
    // that was never resumed does not start it. The C++ request dropped its curl-side state without waking the thread, so
    // this waits for the thread's next wake too: a wake here would run what the C++ left queued until then, such as a
    // cancelled transfer's removal from the multi handle.
    deinit {
        guard CurlRequestScheduler.shared.isThreadStarted else {
            return
        }
        let identifier = identifier
        CurlRequestScheduler.shared.callOnWorkerThreadAtNextWakeUp { scheduler in
            scheduler.requestStates.remove(identifier)
        }
    }

    // MARK: Main thread

    @MainActor
    func setAuthenticationScheme(_ scheme: WebCore.ProtectionSpaceBase.AuthenticationScheme) {
        let authType: Int
        switch scheme {
        case .HTTPBasic:
            authType = Int(WebCore.curlAuthBasic())
        case .HTTPDigest:
            authType = Int(WebCore.curlAuthDigest())
        case .NTLM:
            authType = Int(WebCore.curlAuthNTLM())
        case .Negotiate:
            authType = Int(WebCore.curlAuthNegotiate())
        default:
            authType = Int(WebCore.curlAuthAny())
        }
        status.withLock { $0.authType = authType }
    }

    @MainActor
    func setUserPass(_ user: WTF.String, _ password: WTF.String) {
        status.withLock { status in
            status.user = user.isolatedCopy()
            status.password = password.isolatedCopy()
        }
    }

    // An isolated copy, made inside the region, is all that leaves it.
    var user: WTF.String {
        var user = WTF.String()
        status.withLock { user = $0.user.isolatedCopy() }
        return user
    }

    var password: WTF.String {
        var password = WTF.String()
        status.withLock { password = $0.password.isolatedCopy() }
        return password
    }

    var isServerTrustEvaluationDisabled: Bool { status.withLock { $0.shouldDisableServerTrustEvaluation } }

    func disableServerTrustEvaluation() {
        status.withLock { $0.shouldDisableServerTrustEvaluation = true }
    }

    func enableLocalhostAlias() {
        status.withLock { $0.localhostAlias = .enable }
    }

    // Starts the transfer once, which then holds the request until releaseRequest().
    @MainActor
    func resume(_ curlRequest: WebCore.CurlRequest) {
        let request = curlRequest.resourceRequestCopy()
        // The pausing of transfer does not work with protocols, like file://.
        // Therefore, PAUSE can not be done in didReceiveData().
        // It means that the same logic as http:// can not be used.
        // In the file scheme, invokeDidReceiveResponse() is done first.
        // Then StartWithJobManager is called with completeDidReceiveResponse and start transfer with libcurl.
        // http : didReceiveHeader => didReceiveData[PAUSE] => invokeDidReceiveResponse => (MainThread)curlDidReceiveResponse => completeDidReceiveResponse[RESUME] => didReceiveData
        // file : invokeDidReceiveResponseForFile => (MainThread)curlDidReceiveResponse => completeDidReceiveResponse => didReceiveData
        if didStartTransfer {
            return
        }
        didStartTransfer = true
        heldRequest = curlRequest

        // The curl thread gets an isolated copy, whose strings no other code shares; the URL read here is the main thread's.
        let url = request.urlCopy()
        let isolated = CurlHandedOff(request.isolatedCopy())
        runOnWorkerThread { _, state, _ in
            state.request = isolated.take()
            state.hasRequest = true
        }

        if url.protocolIsFile() {
            invokeDidReceiveResponseForFile(url)
        } else {
            startWithJobManager()
        }
    }

    @MainActor
    private func startWithJobManager() {
        didAddTransfer = true
        CurlRequestScheduler.shared.add(self)
    }

    // The C++ invalidates the request's client after this (CurlRequest::cancel).
    @MainActor
    func cancel() {
        let wasCancelled = status.withLock { status in
            defer { status.cancelled = true }
            return status.cancelled
        }
        if wasCancelled {
            return
        }

        if needToInvokeDidCancelTransfer() {
            runOnWorkerThread { transfer, _, scheduler in
                transfer.didCancelTransfer(scheduler)
            }
        } else if didStartTransfer, !CurlRequestScheduler.shared.cancel(self) {
            // The scheduler calls didCancelTransfer() only for a transfer it holds, and the request's hold on itself ends
            // only there. A file's waits for its response to complete before it is added. One the scheduler is completing
            // already (curl finished it) lets the request go in its completion; the C++ scheduler's cancel() woke no thread
            // for it, so this one waits for the thread's next wake: a wake here would run what the C++ left queued until
            // then, such as the removal of a transfer cancelled while paused for its response.
            if didAddTransfer {
                CurlRequestScheduler.shared.callOnWorkerThreadAtNextWakeUp { [self] scheduler in
                    didCancelTransfer(scheduler)
                }
            } else {
                runOnWorkerThread { transfer, _, scheduler in
                    transfer.didCancelTransfer(scheduler)
                }
            }
        }
    }

    var isCancelled: Bool { status.withLock { $0.cancelled } }
    var isCompletedOrCancelled: Bool { status.withLock { $0.completed || $0.cancelled } }

    private func timeoutInterval(_ state: CurlRequestTransferState) -> WTF.Seconds {
        // Request specific timeout interval.
        if let request = state.request, request.timeoutInterval() != 0 {
            return WTF.Seconds(request.timeoutInterval())
        }
        // Default timeout interval set by application.
        let defaultTimeoutInterval = WebCore.ResourceRequestBase.defaultTimeoutInterval()
        if defaultTimeoutInterval != 0 {
            return WTF.Seconds(defaultTimeoutInterval)
        }
        // Use platform default timeout interval.
        return CurlContextSettings.shared.defaultTimeoutInterval
    }

    @MainActor
    func completeDidReceiveResponse() {
        if isCompletedOrCancelled {
            return
        }
        status.withLock { $0.didReturnFromNotify = true }
        if let responseCompletionHandler {
            self.responseCompletionHandler = nil
            responseCompletionHandler()
        }
    }

    // The scheduler has let the transfer go: the request may go too, and a response's completion handler, which holds the
    // transfer, will not be called.
    @MainActor
    private func releaseRequest() {
        responseCompletionHandler = nil
        // Last, and under no lock: this reference can be the request's last, and ~CurlRequest destroys the transfer's
        // entries, which takes CurlTransfers' and CurlSSLVerifiers' locks.
        heldRequest = nil
    }

    // MARK: Hops

    // On the main thread, while the transfer holds the request and its client is valid.
    private func callClient(_ task: @escaping @MainActor @Sendable (WebCore.CurlRequest) -> Void) {
        CurlMainThreadHops.shared.ensureOnMainThread { [self] in
            if isClientValid, let heldRequest {
                task(heldRequest)
            }
        }
    }

    @MainActor
    func invalidateClient() {
        isClientValid = false
    }

    private func runOnMainThread(_ task: @escaping @MainActor @Sendable () -> Void) {
        CurlMainThreadHops.shared.ensureOnMainThread(task)
    }

    // On the scheduler's thread, in the scheduler actor's isolation, with the transfer's curl-side state: queued from
    // the main thread, at once from the scheduler's.
    private func runOnWorkerThreadIfRequired(_ task: @escaping CurlRequestTransferTask) {
        if WTF.isMainThread() {
            runOnWorkerThread(task)
        } else {
            CurlActor.shared.assumeIsolated { scheduler in
                task(self, scheduler.requestStates.state(identifier), scheduler)
            }
        }
    }

    private func runOnWorkerThread(_ task: @escaping CurlRequestTransferTask) {
        CurlRequestScheduler.shared.callOnWorkerThread { [self] scheduler in
            task(self, scheduler.requestStates.state(identifier), scheduler)
        }
    }

    // MARK: Setup, on the scheduler's thread

    private func makeTransferHandle(_ scheduler: isolated CurlActor) -> CurlTransferHandle? {
        CurlTransferHandle(for: self)
    }

    func setupTransfer(_ scheduler: isolated CurlActor) -> WebCore.CurlTransferIdentifier? {
        let state = scheduler.requestStates.state(identifier)
        guard let request = state.request else {
            return nil
        }
        // Isolated copies of the strings leave the region, and the form data the main thread resolved is taken from it.
        var settings = (
            user: WTF.String(), password: WTF.String(), authType: 0, disableServerTrust: false,
            localhostAlias: CurlTransferHandle.LocalhostAlias.disable, formData: WebCore.FormData?.none
        )
        status.withLock { status in
            settings = (
                user: status.user.isolatedCopy(), password: status.password.isolatedCopy(), authType: status.authType,
                disableServerTrust: status.shouldDisableServerTrustEvaluation, localhostAlias: status.localhostAlias,
                formData: status.takeFormData()
            )
        }

        var httpHeaderFields = request.httpHeaderFieldsCopy()
        appendAcceptLanguageHeaderIfNeeded(&httpHeaderFields)

        guard var handle = makeTransferHandle(scheduler) else {
            return nil
        }
        state.formDataStream = CurlFormDataStream(settings.formData)
        handle.setURL(request.urlCopy(), settings.localhostAlias)
        handle.appendRequestHeaders(httpHeaderFields)

        let method = request.httpMethodCopy()
        if method == curlWTFString("GET") {
            handle.enableHttpGetRequest()
        } else if method == curlWTFString("POST") {
            setupPOST(handle, request, state)
        } else if method == curlWTFString("PUT") {
            setupPUT(handle, state)
        } else if method == curlWTFString("HEAD") {
            handle.enableHttpHeadRequest()
        } else {
            handle.setHttpCustomRequest(method)
            setupPUT(handle, state)
        }

        if !settings.user.isEmpty() || !settings.password.isEmpty() {
            handle.setHttpAuthUserPass(settings.user, settings.password, settings.authType)
        }

        if settings.disableServerTrust {
            handle.disableServerTrustEvaluation()
        }

        handle.enableTransferCallbacks()
        handle.enableDebugCallback()
        handle.setTimeout(timeoutInterval(state))

        state.performStartTime = WTF.MonotonicTime.now()

        state.curlHandle = consume handle
        return identifier
    }

    // The handle is made with the transfer's identifier.
    func easyHandleIdentifier(_ scheduler: isolated CurlActor) -> WebCore.CurlTransferIdentifier? {
        scheduler.requestStates.state(identifier).curlHandle != nil ? identifier : nil
    }

    private func appendAcceptLanguageHeaderIfNeeded(_ header: inout WebCore.HTTPHeaderMap) {
        if header.contains(.AcceptLanguage) {
            return
        }
        for language in WTF.userPreferredLanguages() {
            header.add(.AcceptLanguage, language)
        }
    }

    private func setupPUT(_ handle: borrowing CurlTransferHandle, _ state: CurlRequestTransferState) {
        let totalSize = Int64(truncatingIfNeeded: state.formDataStream?.totalSize() ?? 0)
        handle.enableHttpPutRequest(totalSize)
        handle.enableReadCallback()

        // Disable a "Expect: 100-continue" header
        handle.removeRequestHeader(curlWTFString("Expect"))
    }

    private func setupPOST(
        _ handle: borrowing CurlTransferHandle,
        _ request: WebCore.ResourceRequest,
        _ state: CurlRequestTransferState
    ) {
        let totalSize = Int64(truncatingIfNeeded: state.formDataStream?.totalSize() ?? 0)
        handle.enableHttpPostRequest(totalSize)
        handle.enableReadCallback()

        // Override the default POST Content-Type: header
        if !request.hasHTTPHeader(.ContentType) && totalSize == 0 {
            handle.removeRequestHeader(curlWTFString("Content-Type"))
        }

        // Disable a "Expect: 100-continue" header
        handle.removeRequestHeader(curlWTFString("Expect"))
    }
}

// MARK: curl's callbacks, on the scheduler's thread

extension CurlRequestTransfer {
    // CURL_WRITEFUNC_ERROR where curl has it, 0 before (the trampoline's choice).
    private var writeError: WebCore.CurlWriteAnswer { .Failed }

    // Safe: URL's String constructor is unsafe only for its text encoding pointer, which is left null (the default).
    private static func url(fromProxyURL string: WTF.String) -> WTF.URL {
        unsafe WTF.URL(string)
    }

    // This is called to obtain HTTP POST or PUT data.
    // Iterate through FormData elements and upload files.
    // Carefully respect the given buffer size and fill the rest of the data at the next calls.
    func willSendData(_ buffer: inout MutableSpan<UInt8>) -> Int? {
        CurlActor.shared.assumeIsolated { scheduler in
            let state = scheduler.requestStates.state(identifier)
            if isCompletedOrCancelled {
                return nil
            }
            // The trampoline gives a buffer of blockSize * numberOfBlocks bytes, checked for overflow; an empty one
            // aborts, as the C++ did for a zero size or count.
            if buffer.isEmpty {
                return nil
            }

            guard let sendBytes = state.formDataStream?.read(&buffer) else {
                // Something went wrong so error the job.
                return nil
            }
            let totalReadSize = state.formDataStream?.totalReadSize ?? 0
            let totalSize = state.formDataStream?.totalSize() ?? 0
            callClient { request in
                request.withNotifications { $0.didSendData(request, totalReadSize, totalSize) }
            }
            return sendBytes
        }
    }

    // This is being called for each HTTP header in the response. This includes '\r\n'
    // for the last line of the header.
    func didReceiveHeaderLine(_ line: Span<UInt8>) -> WebCore.CurlWriteAnswer {
        let header = WTF.makeStringFromLatin1Characters(line)
        return CurlActor.shared.assumeIsolated { scheduler in
            didReceiveHeader(header, scheduler.requestStates.state(identifier))
        }
    }

    private func didReceiveHeader(_ header: WTF.String, _ state: CurlRequestTransferState) -> WebCore.CurlWriteAnswer {
        if isCompletedOrCancelled {
            return writeError
        }

        // libcurl sends all headers that libcurl received to application.
        // So, in digest authentication, a block of response headers are received twice consecutively from libcurl.
        // For example, when authentication succeeds, the first block is "401 Authorization", and the second block is "200 OK".
        // Also, "100 Continue" and "200 Connection Established" do the same behavior.
        // In this process, deletes the first block to send a correct headers to WebCore.
        if state.didReceiveResponse {
            state.didReceiveResponse = false
            state.response = WebCore.CurlResponse()
            state.multipartHandle = nil
        }

        // The HTTP standard requires to use \r\n but for compatibility it recommends to accept also \n.
        if !(header == curlWTFString("\r\n")) && !(header == curlWTFString("\n")) {
            state.response.headers.append(consuming: header)
            return .Taken
        }

        guard state.curlHandle != nil else {
            return writeError
        }
        let statusCode = state.curlHandle?.responseCode() ?? 0
        let httpConnectCode = state.curlHandle?.httpConnectCode() ?? 0

        state.didReceiveResponse = true
        state.response.url = state.request?.urlCopy() ?? WTF.URL()
        state.response.statusCode = CLong(truncatingIfNeeded: statusCode)
        state.response.httpConnectCode = CLong(truncatingIfNeeded: httpConnectCode)

        if let length = contentLength(state) {
            state.response.expectedContentLength = length
        }

        if let proxyURL = state.curlHandle?.proxyUrl() {
            state.response.proxyUrl = Self.url(fromProxyURL: proxyURL)
        }

        if let auth = state.curlHandle?.httpAuthAvail() {
            state.response.availableHttpAuth = CLong(truncatingIfNeeded: auth)
        }

        if let auth = state.curlHandle?.proxyAuthAvail() {
            state.response.availableProxyAuth = CLong(truncatingIfNeeded: auth)
        }

        if let version = state.curlHandle?.httpVersion() {
            state.response.httpVersion = CLong(truncatingIfNeeded: version)
        }

        if state.response.availableProxyAuth != 0 {
            WebCore.curlContextSetProxyAuthMethod(state.response.availableProxyAuth)
        }

        if let info = state.curlHandle?.certificateInfo() {
            state.response.certificateInfo = info
        }

        state.response.networkLoadMetrics = networkLoadMetrics(state)

        if state.hasRequest {
            let boundary = curlMultipartBoundaryForResponse(state.response.headers)
            if !boundary.isNull() {
                state.multipartHandle = CurlMultipartParser(client: self, boundary: boundary)
            }
        }

        // Response will send at didReceiveData() or didCompleteTransfer()
        // to receive continueDidRceiveResponse() for asynchronously.
        return .Taken
    }

    // called with data after all headers have been processed via headerCallback
    func didReceiveData(_ receivedData: Span<UInt8>) -> WebCore.CurlWriteAnswer {
        CurlActor.shared.assumeIsolated { scheduler in
            let state = scheduler.requestStates.state(identifier)
            if isCompletedOrCancelled {
                return writeError
            }

            if needToInvokeDidReceiveResponse(state) {
                // Pause until completeDidReceiveResponse() is called.
                invokeDidReceiveResponse(state.response) { [self] in
                    runOnWorkerThreadIfRequired { transfer, state, _ in
                        if transfer.isCompletedOrCancelled {
                            return
                        }
                        // Unpause a connection
                        _ = state.curlHandle?.pause(CURLPAUSE_CONT)
                    }
                }
                return .Pause
            }

            state.totalReceivedSize += receivedData.count

            if !receivedData.isEmpty {
                if let multipartHandle = state.multipartHandle {
                    multipartHandle.didReceiveMessage(receivedData)
                    if multipartHandle.isInError() {
                        return writeError
                    }
                } else {
                    let buffer = WebCore.curlMakeSharedBuffer(receivedData)
                    callClient { request in
                        request.withNotifications { $0.didReceiveData(request, buffer) }
                    }
                }
            }

            return .Taken
        }
    }

    func didReceiveDebugInfo(_ kind: WebCore.CurlDebugInfoKind, _ data: Span<UInt8>) {
        guard kind == .HeaderOut else {
            return
        }
        CurlActor.shared.assumeIsolated { scheduler in
            let state = scheduler.requestStates.state(identifier)
            state.requestHeaderSize = data.count
            curlAddSentRequestHeaders(data, &state.requestHeaders)
        }
    }

    // MARK: Multipart, on the scheduler's thread: the multipart parser's client (CurlMultipartParserClient)

    func didReceiveHeaderFromMultipart(_ headers: [WTF.String]) {
        // The multipart parser's headers, on this thread: CurlActor.shared.assumeIsolated's closure cannot capture them as
        // they are.
        let headers = CurlHandedOff(headers)
        CurlActor.shared.assumeIsolated { scheduler in
            if isCompletedOrCancelled {
                return
            }

            var response = scheduler.requestStates.state(identifier).response.isolatedCopy()
            response.expectedContentLength = 0
            response.headers.clear()
            for header in headers.take() {
                response.headers.append(consuming: header)
            }

            invokeDidReceiveResponse(response) { [self] in
                runOnWorkerThreadIfRequired { transfer, state, _ in
                    if transfer.isCompletedOrCancelled {
                        return
                    }
                    state.multipartHandle?.completeHeaderProcessing()
                }
            }
        }
    }

    func didReceiveDataFromMultipart(_ receivedData: Span<UInt8>) {
        if isCompletedOrCancelled || receivedData.isEmpty {
            return
        }
        let buffer = WebCore.curlMakeSharedBuffer(receivedData)
        callClient { request in
            request.withNotifications { $0.didReceiveData(request, buffer) }
        }
    }

    func didCompleteFromMultipart() {
        runOnWorkerThreadIfRequired { transfer, _, scheduler in
            transfer.didCompleteTransfer(CURLE_OK, scheduler)
        }
    }

    // MARK: Completion, on the scheduler's thread

    func didCompleteTransfer(_ result: CURLcode, _ scheduler: isolated CurlActor) {
        if isCancelled {
            didCancelTransfer(scheduler)
            return
        }

        let state = scheduler.requestStates.state(identifier)

        // Newer versions of curl/OpenSSL report CURLE_RECV_ERROR or CURLE_PARTIAL_FILE
        // when a server closes the connection to signal end-of-body on responses with
        // no Content-Length and no chunked encoding. This is valid HTTP/1.1 behavior,
        // so treat it as success when the response was otherwise complete.
        // See https://github.com/curl/curl/issues/13036
        let isConnectionCloseEndOfBody =
            (result == CURLE_RECV_ERROR || result == CURLE_PARTIAL_FILE)
            && state.response.statusCode >= 200 && state.response.statusCode < 400
            && state.response.expectedContentLength == 0
        let isProxyAuthenticationRequired = result == CURLE_RECV_ERROR && state.response.httpConnectCode == 407

        if needToInvokeDidReceiveResponse(state) && (result == CURLE_OK || isProxyAuthenticationRequired || isConnectionCloseEndOfBody) {
            // Processing of didReceiveResponse() has not been completed. (For example, HEAD Method, Proxy authentication, etc.)
            status.withLock { $0.mustInvokeCancelTransfer = true }
            invokeDidReceiveResponse(state.response) { [self] in
                status.withLock { $0.mustInvokeCancelTransfer = false }
                runOnWorkerThreadIfRequired { transfer, _, scheduler in
                    transfer.didCompleteTransfer(result, scheduler)
                }
            }
            return
        }

        if result == CURLE_OK || isConnectionCloseEndOfBody {
            if let multipartHandle = state.multipartHandle, !multipartHandle.isCompleted() {
                multipartHandle.didCompleteMessage()
                return
            }

            // An isolated copy: with extra metrics, the request headers are this thread's.
            let metrics = CurlHandedOff(networkLoadMetrics(state).isolatedCopy())
            finalizeTransfer(state, scheduler)
            callClient { request in
                var networkLoadMetrics = metrics.take()
                networkLoadMetrics.responseEnd = WTF.MonotonicTime.now()
                networkLoadMetrics.markComplete()
                request.withNotifications { $0.didComplete(request, networkLoadMetrics) }
            }
            releaseRequestAfterClientCalls()
        } else {
            let type: WebCore.ResourceError.`Type` =
                (result == CURLE_OPERATION_TIMEDOUT && timeoutInterval(state).seconds() != 0) ? .Timeout : .General
            let resourceError = WebCore.ResourceError(Int32(result.rawValue), state.request?.urlCopy() ?? WTF.URL(), type)
            let certificateInfo = state.curlHandle?.certificateInfo() ?? WebCore.CertificateInfo()
            // An isolated copy: the failing URL is the request's, which stays on this thread.
            let failure = CurlHandedOff((resourceError.isolatedCopy(), consume certificateInfo))
            finalizeTransfer(state, scheduler)
            callClient { request in
                let (resourceError, certificateInfo) = failure.take()
                request.withNotifications { $0.didFailWithError(request, resourceError, certificateInfo) }
            }
            releaseRequestAfterClientCalls()
        }

        status.withLock { $0.completed = true }
    }

    func didCancelTransfer(_ scheduler: isolated CurlActor) {
        // The C++ only finalized the transfer here; its scheduler then released the request on the main thread
        // (client->release()). The release below is that one: heldRequest stands for the scheduler's retain.
        finalizeTransfer(scheduler.requestStates.state(identifier), scheduler)
        releaseRequestAfterClientCalls()
    }

    private func finalizeTransfer(_ state: CurlRequestTransferState, _ scheduler: isolated CurlActor) {
        state.formDataStream?.clean()
        state.multipartHandle = nil
        if state.curlHandle != nil {
            scheduler.removeEasyHandle(identifier)
        }
        state.curlHandle = nil
        state.hasRequest = false
    }

    // Ends the transfer's hold on the request once the client calls queued before this have run, which go through it.
    private func releaseRequestAfterClientCalls() {
        runOnMainThread { [self] in
            releaseRequest()
        }
    }

    // MARK: The response

    private func needToInvokeDidReceiveResponse(_ state: CurlRequestTransferState) -> Bool {
        state.didReceiveResponse && !status.withLock { $0.didNotifyResponse }
    }

    private func needToInvokeDidCancelTransfer() -> Bool {
        status.withLock { $0.didNotifyResponse && !$0.didReturnFromNotify && $0.mustInvokeCancelTransfer }
    }

    @MainActor
    private func invokeDidReceiveResponseForFile(_ url: WTF.URL) {
        // Since the code in didReceiveHeader() will not have run for local files
        // the code to set the URL and fire didReceiveResponse is never run,
        // which means the ResourceLoader's response does not contain the URL.
        // Run the code here for local files to resolve the issue.
        precondition(url.protocolIsFile())

        // Determine the MIME type based on the path.
        // The path is a view of the URL, a local that outlives the call.
        let mimeType = unsafe WebCore.MIMETypeRegistry.mimeTypeForPath(url.path())

        // DidReceiveResponse must not be called immediately
        let isolated = CurlHandedOff((url: url.isolatedCopy(), mimeType: mimeType.isolatedCopy()))
        runOnWorkerThreadIfRequired { transfer, _, _ in
            let (url, mimeType) = isolated.take()
            var response = WebCore.CurlResponse()
            response.url = url
            response.statusCode = 200
            response.headers.append(consuming: curlConcatenate(curlWTFString("Content-Type: "), mimeType))

            transfer.invokeDidReceiveResponse(response) {
                transfer.startWithJobManager()
            }
        }
    }

    // The completion handler runs on the main thread, from completeDidReceiveResponse().
    private func invokeDidReceiveResponse(_ response: WebCore.CurlResponse, _ completionHandler: @escaping @MainActor @Sendable () -> Void)
    {
        status.withLock { $0.didNotifyResponse = true }

        // FIXME: Replace this isolatedCopy with WTF::move.
        let response = CurlHandedOff(response.isolatedCopy())
        callClient { [self] request in
            assert(responseCompletionHandler == nil)
            responseCompletionHandler = completionHandler
            request.withNotifications { $0.didReceiveResponse(request, response.take()) }
        }
    }

    private func networkLoadMetrics(_ state: CurlRequestTransferState) -> WebCore.NetworkLoadMetrics {
        guard state.curlHandle != nil else {
            return WebCore.NetworkLoadMetrics()
        }

        guard var networkLoadMetrics = state.curlHandle?.networkLoadMetrics(state.performStartTime) else {
            return WebCore.NetworkLoadMetrics()
        }

        networkLoadMetrics.responseBodyDecodedSize = UInt64(state.totalReceivedSize)
        if captureExtraMetrics {
            state.curlHandle?.addExtraNetworkLoadMetrics(&networkLoadMetrics)
            WebCore.curlSetRequestHeaderMetrics(&networkLoadMetrics, UInt64(state.requestHeaderSize), state.requestHeaders)
        }

        return networkLoadMetrics
    }

    private func contentLength(_ state: CurlRequestTransferState) -> Int64? {
        for header in state.response.headers {
            if let length = curlContentLengthOfHeader(header) {
                return Int64(truncatingIfNeeded: length)
            }
        }
        return nil
    }
}

// A task for the transfer on the scheduler's thread: the transfer, its curl-side state, the scheduler actor's isolation.
typealias CurlRequestTransferTask = @Sendable (CurlRequestTransfer, CurlRequestTransferState, isolated CurlActor) -> Void

// A request transfer's curl-side state. The scheduler actor holds every transfer's (CurlActor.requestStates), so only
// code in the actor's isolation, on the scheduler's thread, reaches it. Being non-Sendable keeps it there: Swift rejects
// reading the table from outside the actor, and passing or returning a state got from it to another isolation.
final class CurlRequestTransferState {
    var request: WebCore.ResourceRequest?
    // Whether the request runs, as the multipart handle's client, while the transfer runs.
    var hasRequest = false
    var curlHandle: CurlTransferHandle?
    var formDataStream: CurlFormDataStream?
    var multipartHandle: CurlMultipartParser?
    var response = WebCore.CurlResponse()
    var didReceiveResponse = false
    var requestHeaderSize = 0
    var requestHeaders = WebCore.HTTPHeaderMap()
    var performStartTime = WTF.MonotonicTime()
    var totalReceivedSize = 0
}

// The state stays on the scheduler's thread.
@available(*, unavailable)
extension CurlRequestTransferState: Sendable {}

// Each request transfer's state, by its identifier: made when the transfer first needs it, dropped when the transfer goes
// (CurlRequestTransfer's deinit). The scheduler actor's own (CurlActor.requestStates).
final class CurlRequestTransferStates {
    private var states: [WebCore.CurlTransferIdentifier: CurlRequestTransferState] = [:]

    func state(_ identifier: WebCore.CurlTransferIdentifier) -> CurlRequestTransferState {
        if let state = states[identifier] {
            return state
        }
        let state = CurlRequestTransferState()
        states[identifier] = state
        return state
    }

    func remove(_ identifier: WebCore.CurlTransferIdentifier) {
        states[identifier] = nil
    }
}

// The table stays in the scheduler actor's isolation.
@available(*, unavailable)
extension CurlRequestTransferStates: Sendable {}

// MARK: CurlRequest's members, by its transfer's identifier (CurlRequest.cpp)

private func transfer(_ identifier: WebCore.CurlTransferIdentifier) -> CurlRequestTransfer {
    guard let transfer = CurlTransfers.shared.client(identifier) as? CurlRequestTransfer else {
        preconditionFailure("A request's transfer goes only with the request")
    }
    return transfer
}

// A C++ value handed to the closure of a thread hop or an assumeIsolated, as the C++ handed its isolated copies: Swift
// sees WTF.String, URL, ResourceRequest, CurlResponse, NetworkLoadMetrics and ResourceError as non-Sendable. Each is
// made for the hop (an isolatedCopy(), or a value no other code keeps) and moved in, and the closure that captures it
// moves it out, once: the value has one owner at a time, and only the box, whose count is atomic, is shared. A copy of
// the value kept on the sending thread would share its strings' counts, which are not atomic.
// FIXME: Make this private once a private type links under ThinLTO on Windows ("Invalid weak external").
final class CurlHandedOff<Value>: @unchecked Sendable {
    private var value: Value?

    init(_ value: consuming Value) {
        self.value = consume value
    }

    // Each closure that takes it runs once: a second take traps rather than shares the value.
    func take() -> Value {
        guard let value = self.value.take() else {
            preconditionFailure("A handed-off value is taken once")
        }
        return value
    }
}

/// The transfer of a `CurlRequest`, made with the request on the main thread.
@_expose(Cxx)
public func curlRequestCreateTransfer(_ request: WebCore.ResourceRequest, _ captureExtraMetrics: Bool) -> WebCore.CurlTransferIdentifier {
    // On the main thread already: the request is only handed to the closure.
    let request = CurlHandedOff(request)
    return MainActor.assumeIsolated {
        CurlRequestTransfer(request.take(), captureExtraMetrics: captureExtraMetrics).identifier
    }
}

/// The transfer of a `CurlRequest`, which goes with the request.
@_expose(Cxx)
public func curlRequestDestroyTransfer(_ identifier: WebCore.CurlTransferIdentifier) {
    CurlTransfers.shared.remove(identifier)
    CurlSSLVerifiers.shared.remove(identifier)
}

// The request's members, over its transfer.
extension WebCore.CurlRequest {
    // The notifications the transfer calls, which only this file reaches.
    fileprivate func withNotifications(_ body: (borrowing WebCore.CurlRequestNotifications) -> Void) {
        body(m_notifications)
    }

    /// Stops the notifications: the one that made the request is going, or cancelled it.
    @cxx
    @implementation
    public func invalidateClient() {
        let curlTransfer = transfer(transferIdentifier())
        MainActor.assumeIsolated { curlTransfer.invalidateClient() }
    }

    /// Sets the scheme the transfer authenticates with.
    @cxx
    @implementation
    public func setAuthenticationScheme(_ scheme: WebCore.ProtectionSpaceBase.AuthenticationScheme) {
        let curlTransfer = transfer(transferIdentifier())
        MainActor.assumeIsolated { curlTransfer.setAuthenticationScheme(scheme) }
    }

    /// Sets the credential the transfer authenticates with.
    @cxx
    @implementation
    public func setUserPass(_ user: WTF.String, _ password: WTF.String) {
        let curlTransfer = transfer(transferIdentifier())
        let credentials = CurlHandedOff((user, password))
        MainActor.assumeIsolated {
            let (user, password) = credentials.take()
            curlTransfer.setUserPass(user, password)
        }
    }

    /// The user name the transfer authenticates with.
    @cxx
    @implementation
    public func user() -> WTF.String {
        transfer(transferIdentifier()).user
    }

    /// The password the transfer authenticates with.
    @cxx
    @implementation
    public func password() -> WTF.String {
        transfer(transferIdentifier()).password
    }

    /// Whether the transfer skips server trust evaluation.
    @cxx
    @implementation
    public func isServerTrustEvaluationDisabled() -> Bool {
        transfer(transferIdentifier()).isServerTrustEvaluationDisabled
    }

    /// Makes the transfer skip server trust evaluation.
    @cxx
    @implementation
    public func disableServerTrustEvaluation() {
        transfer(transferIdentifier()).disableServerTrustEvaluation()
    }

    /// Makes the transfer connect to the loopback address, for a host that is a localhost alias.
    @cxx
    @implementation
    public func enableLocalhostAlias() {
        transfer(transferIdentifier()).enableLocalhostAlias()
    }

    /// Starts the transfer, once, which then holds the request until the scheduler lets it go.
    @cxx
    @implementation
    public func resume() {
        let curlTransfer = transfer(transferIdentifier())
        let request = CurlHandedOff(self)
        MainActor.assumeIsolated { curlTransfer.resume(request.take()) }
    }

    /// Cancels the transfer and invalidates the client.
    @cxx
    @implementation
    public func cancel() {
        let curlTransfer = transfer(transferIdentifier())
        MainActor.assumeIsolated { curlTransfer.cancel() }
        invalidateClient()
    }

    /// Lets the transfer go on after the client has handled the response.
    @cxx
    @implementation
    public func completeDidReceiveResponse() {
        let curlTransfer = transfer(transferIdentifier())
        MainActor.assumeIsolated { curlTransfer.completeDidReceiveResponse() }
    }
}

// MARK: ResourceResponseCurl.cpp's header rule

// The response header fields whose repeated lines are joined into one value rather than the last replacing the others,
// lowercase.
private let curlAppendableHeaderNames: [[UInt8]] = [Swift.String]([
    "access-control-allow-headers",
    "access-control-allow-methods",
    "access-control-allow-origin",
    "access-control-expose-headers",
    "allow",
    "cache-control",
    "connection",
    "content-encoding",
    "content-language",
    "if-match",
    "if-none-match",
    "keep-alive",
    "pragma",
    "proxy-authenticate",
    "public",
    "server",
    "set-cookie",
    "te",
    "timing-allow-origin",
    "trailer",
    "transfer-encoding",
    "upgrade",
    "user-agent",
    "vary",
    "via",
    "warning",
    "www-authenticate",
])
.map { Array($0.utf8) }

// Whether `name` starts with `prefix`, ignoring ASCII case; `prefix` is lowercase ASCII.
private func curlHeaderNameStartsWith<CodeUnit: FixedWidthInteger & UnsignedInteger>(_ name: Span<CodeUnit>, _ prefix: [UInt8]) -> Bool {
    if name.count < prefix.count {
        return false
    }
    for index in prefix.indices {
        var unit = UInt32(truncatingIfNeeded: name[index])
        if unit >= 0x41 && unit <= 0x5A {
            unit |= 0x20
        }
        if unit != UInt32(prefix[index]) {
            return false
        }
    }
    return true
}

private let curlContentLengthPrefix: [UInt8] = Array("content-length:".utf8)

// A "Content-Length:" response header's length (CurlRequest::getContentLength's, per header); nil for another header or
// a value that does not parse.
private func curlContentLengthOfHeader(_ header: borrowing WTF.String) -> UInt64? {
    let characters: Span<UInt8> = WebCore.securityPoliciesSpan8(header)
    let isContentLength: Bool
    if !characters.isEmpty {
        isContentLength = curlMultipartStartsWithIgnoringASCIICase(characters, curlContentLengthPrefix)
    } else {
        isContentLength = curlMultipartStartsWithIgnoringASCIICase(header.checkedSpan16(), curlContentLengthPrefix)
    }
    // The prefix has the first colon, and the value follows it.
    guard isContentLength else {
        return nil
    }
    let value = header.substring(UInt32(curlContentLengthPrefix.count)).trim { WTF.deprecatedIsSpaceOrNewline($0) }
    let valueCharacters: Span<UInt8> = WebCore.securityPoliciesSpan8(value)
    if !valueCharacters.isEmpty {
        return httpContentLengthValue(valueCharacters)
    }
    return httpContentLengthValue(value.checkedSpan16())
}

// The header fields of the request header curl sent (CURLINFO_HEADER_OUT, Latin-1), its request line dropped, added to
// the map: String::split("\r\n"), which skips empty entries, then each entry cut at its first colon and trimmed.
private func curlAddSentRequestHeaders(_ requestHeader: Span<UInt8>, _ headers: inout WebCore.HTTPHeaderMap) {
    var isRequestLine = true
    var start = 0
    while start < requestHeader.count {
        // A line ends at a carriage return and a line feed, or at the end.
        var end = start
        while end < requestHeader.count && !(requestHeader[end] == 0x0D && end + 1 < requestHeader.count && requestHeader[end + 1] == 0x0A) {
            end += 1
        }
        if end > start {
            if isRequestLine {
                isRequestLine = false
            } else {
                curlAddSentRequestHeader(requestHeader.extracting(start..<end), &headers)
            }
        }
        start = end + 2
    }
}

private func curlAddSentRequestHeader(_ line: Span<UInt8>, _ headers: inout WebCore.HTTPHeaderMap) {
    let header = WTF.makeStringFromLatin1Characters(line)
    guard let position = UInt32(exactly: header.find(UInt16(UInt8(ascii: ":")))) else {
        return
    }
    headers.add(header.left(position).trim { WTF.deprecatedIsSpaceOrNewline($0) }, header.substring(position + 1).trim { WTF.deprecatedIsSpaceOrNewline($0) })
}

private func curlIsAppendableHeaderName<CodeUnit: FixedWidthInteger & UnsignedInteger>(_ name: Span<CodeUnit>) -> Bool {
    // Custom headers start with "x-", compared as startsWithLettersIgnoringASCIICase() does (a carriage return matches
    // the hyphen), and need no further check.
    if HTTPHeaderCodeUnits.startsWithLettersIgnoringASCIICase(name, "x-".utf8.span) {
        return true
    }
    for header in curlAppendableHeaderNames where header.count == name.count {
        if curlHeaderNameStartsWith(name, header) {
            return true
        }
    }
    return false
}

/// Adds one of curl's header lines to the response: the status line sets the status text, and a `name: value` line
/// adds the field, or replaces it unless the name is one whose values append.
@_expose(Cxx)
func curlAppendHTTPHeaderField(_ response: inout WebCore.ResourceResponse, _ header: borrowing WTF.String) {
    if curlIsHTTPStatusLine(header) {
        var reasonPhrase = WebCore.extractReasonPhraseFromHTTPStatusLine(header.trim { WTF.deprecatedIsSpaceOrNewline($0) })
        response.setHTTPStatusText(consuming: reasonPhrase.releaseString())
        return
    }
    // find returns a position before the end, or notFound (size_t's maximum, which arrives as -1 in the Int that
    // size_t imports as), so a line without a colon has no unsigned position.
    guard let splitPosition = UInt32(exactly: header.find(UInt16(UInt8(ascii: ":")))) else {
        return
    }
    let key = header.left(splitPosition).trim { WTF.deprecatedIsSpaceOrNewline($0) }
    let value = header.substring(splitPosition + 1).trim { WTF.deprecatedIsSpaceOrNewline($0) }
    if curlIsAppendableHeader(key) {
        response.addHTTPHeaderField(key, value)
    } else {
        response.setHTTPHeaderField(key, value)
    }
}

// Whether `header` starts with "http/", as startsWithLettersIgnoringASCIICase() compares: the status line.
func curlIsHTTPStatusLine(_ header: borrowing WTF.String) -> Bool {
    let prefix = "http/".utf8.span
    let characters: Span<UInt8> = WebCore.securityPoliciesSpan8(header)
    if !characters.isEmpty {
        return HTTPHeaderCodeUnits.startsWithLettersIgnoringASCIICase(characters, prefix)
    }
    let units: Span<UInt16> = header.checkedSpan16()
    return HTTPHeaderCodeUnits.startsWithLettersIgnoringASCIICase(units, prefix)
}

// Whether a header line of this name adds its value to the field's (addHTTPHeaderField) rather than replacing it.
func curlIsAppendableHeader(_ key: consuming WTF.String) -> Bool {
    if key.isEmpty() {
        return false
    }
    let characters: Span<UInt8> = WebCore.securityPoliciesSpan8(key)
    if !characters.isEmpty {
        return curlIsAppendableHeaderName(characters)
    }
    let units: Span<UInt16> = key.checkedSpan16()
    return curlIsAppendableHeaderName(units)
}

// MARK: Entries for ResourceResponseCurl.cpp's, ResourceRequestCurl.cpp's and ResourceErrorCurl.cpp's declarations

/// Fills a new response from curl's.
///
/// It takes the URL, length, status code (the CONNECT's where the request had none), header lines, HTTP version, MIME
/// type, certificate and source. The certificate moves out of `curlResponse`. The text encoding, a view of the
/// Content-Type field, stays with the C++ constructor.
@_expose(Cxx)
func curlInitializeResourceResponse(_ response: inout WebCore.ResourceResponse, _ curlResponse: inout WebCore.CurlResponse) {
    response.setURL(consuming: curlResponse.url)
    response.setExpectedContentLength(curlResponse.expectedContentLength)
    let statusCode = curlResponse.statusCode != 0 ? curlResponse.statusCode : curlResponse.httpConnectCode
    response.setHTTPStatusCode(Int32(truncatingIfNeeded: statusCode))

    for header in curlResponse.headers {
        curlAppendHTTPHeaderField(&response, header)
    }

    if let version = curlHTTPVersionName(curlResponse.httpVersion) {
        response.setHTTPVersion(consuming: version)
    }

    response.setMimeType(consuming: WebCore.extractMIMETypeFromMediaType(response.httpHeaderField(.ContentType)))
    var certificateInfo = WebCore.CertificateInfo()
    swap(&certificateInfo, &curlResponse.certificateInfo)
    response.setCertificateInfo(consuming: certificateInfo)
    response.setSource(.Network)
}

// The status line's name for one of curl's CURL_HTTP_VERSION_* values; none for CURL_HTTP_VERSION_NONE or another.
func curlHTTPVersionName(_ httpVersion: CLong) -> WTF.String? {
    switch Int(httpVersion) {
    case Int(CURL_HTTP_VERSION_1_0):
        return cookieString(cookieString(ascii: "HTTP/1.0"))
    case Int(CURL_HTTP_VERSION_1_1):
        return cookieString(cookieString(ascii: "HTTP/1.1"))
    case Int(CURL_HTTP_VERSION_2_0):
        return cookieString(cookieString(ascii: "HTTP/2"))
    case Int(CURL_HTTP_VERSION_3):
        return cookieString(cookieString(ascii: "HTTP/3"))
    default:
        return nil
    }
}

/// Takes the delegate's request, keeping the properties a willSendRequest delegate may not change.
///
/// Those are the priority, whether the inspector hides it, the requester and the initiator. The body and the
/// inspector's initiator node stay with the C++ caller (a RefPtr and an optional).
@_expose(Cxx)
func curlUpdateFromDelegatePreservingOldProperties(
    _ request: inout WebCore.ResourceRequest,
    _ delegateProvidedRequest: borrowing WebCore.ResourceRequest
) {
    let oldPriority = request.internalPriority()
    let isHiddenFromInspector = request.hiddenFromInspector()
    let oldRequester = request.requester()
    let oldInitiatorIdentifier = request.initiatorIdentifier()

    request = copy delegateProvidedRequest

    request.setInternalPriority(oldPriority)
    request.setHiddenFromInspector(isHiddenFromInspector)
    request.setRequester(oldRequester)
    request.setInitiatorIdentifier(oldInitiatorIdentifier)
}

/// The domain of the errors curl's result codes make.
@_expose(Cxx)
func curlErrorDomain() -> WTF.String {
    WTF.makeStringFromLatin1Characters("CurlErrorDomain".utf8.span)
}

/// The file name the response's Content-Disposition field suggests: its bytes as UTF-8, or as Latin-1 when they are
/// not UTF-8.
@_expose(Cxx)
func curlPlatformSuggestedFilename(_ response: borrowing WebCore.ResourceResponse) -> WTF.String {
    let value = response.httpHeaderField(WebCore.HTTPHeaderName.ContentDisposition)
    let filename = WebCore.filenameFromHTTPContentDisposition(WTF.StringView(value)).toString()
    guard filename.is8Bit() else {
        return filename
    }
    let latin1: Span<WTF.Latin1Character> = filename.span8()
    let bytes: Span<UInt8> = WTF.bytesOfLatin1Characters(latin1)
    var isASCII = true
    for index in bytes.indices where bytes[index] >= 0x80 {
        isASCII = false
        break
    }
    // ASCII bytes are the same characters in both encodings; bytes that are not UTF-8 stay Latin-1.
    guard !isASCII, let utf8 = try? UTF8Span(validating: bytes) else {
        return filename
    }
    return WTF.makeStringFromUTF16Characters(Array(Swift.String(copying: utf8).utf16).span)
}

/// The error a web process's IPC data describes.
@_expose(Cxx)
func curlResourceErrorFromIPCData(_ ipcData: borrowing WebCore.ResourceError.IPCData) -> WebCore.ResourceError {
    WebCore.ResourceError(
        ipcData.domain,
        ipcData.errorCode,
        ipcData.failingURL,
        ipcData.localizedDescription,
        ipcData.type,
        ipcData.isSanitized
    )
}
