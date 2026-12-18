// Copyright (C) 2019 Apple Inc. All rights reserved.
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

extension WebKit.NetworkResourceLoader {
    // The loader's connection to its web process.
    fileprivate var webProcessConnection: WebKit.NetworkConnectionToWebProcess {
        connectionToWebProcess()
    }
}

@MainActor
extension WebKit.ServiceWorkerFetchTask {
    // The release log's prefix: "%p - [fetchIdentifier=%llu] ServiceWorkerFetchTask::".
    private var logPrefix: Swift.String {
        "\(swiftKey()) - [fetchIdentifier=\(m_fetchIdentifier.toUInt64())] ServiceWorkerFetchTask::"
    }

    // A fetch task does not outlive its loader.
    private var protectedLoader: WebKit.NetworkResourceLoader {
        // swift-format-ignore: NeverForceUnwrap
        loader()!
    }

    // Set by the constructor that takes a worker, the only one whose tasks reach these reads; read without a check,
    // as the C++ reads them.
    private var serverConnectionIdentifier: WebCore.SWServerConnectionIdentifier {
        // swift-format-ignore: NeverForceUnwrap
        m_serverConnectionIdentifier.asOptional().value!
    }

    private var workerIdentifier: WebCore.ServiceWorkerIdentifier {
        // swift-format-ignore: NeverForceUnwrap
        m_serviceWorkerIdentifier.asOptional().value!
    }

    private var registrationIdentifier: WebCore.ServiceWorkerRegistrationIdentifier {
        // swift-format-ignore: NeverForceUnwrap
        m_serviceWorkerRegistrationIdentifier.asOptional().value!
    }

    // MARK: Messages

    @cxx
    @implementation
    func workerClosed() {
        if let serviceWorkerConnection = m_serviceWorkerConnection.get() {
            serviceWorkerConnection.unregisterFetch(self)
        }
        contextClosed()
    }

    @cxx
    @implementation
    func usePreload() {
        if m_isDone {
            return
        }

        assert(m_preloader.get() != nil)
        if m_preloader.get() != nil {
            loadResponseFromPreloader()
            return
        }

        m_isDone = true
        stopTimeoutTimer()
        protectedLoader.serviceWorkerDidNotHandle(self)
    }

    // MARK: Fetch

    @cxx
    @implementation
    func start(_ serviceWorkerConnection: WebKit.WebSWServerToContextConnection) {
        WebKit.LogChannel.ServiceWorker().releaseLog.log("\(self.logPrefix, privacy: .public)start:")
        if m_isDone {
            return
        }

        setServiceWorkerConnection(serviceWorkerConnection)
        serviceWorkerConnection.registerFetch(self)

        startFetch()
    }

    @cxx
    @implementation
    func continueFetchTaskWith(_ request: WebCore.ResourceRequest) {
        WebKit.LogChannel.ServiceWorker().releaseLog
            .log(
                "\(self.logPrefix, privacy: .public)continueFetchTaskWith: (hasServiceWorkerConnection=\(self.m_serviceWorkerConnection.get() != nil ? 1 : 0))"
            )
        let loader = protectedLoader
        if m_serviceWorkerConnection.get() == nil {
            m_isDone = true
            loader.serviceWorkerDidNotHandle(self)
            return
        }
        startTimeoutTimer()
        m_currentRequest = request
        startFetch()
    }

    @cxx
    @implementation
    func cancelFromClient() {
        WebKit.LogChannel.ServiceWorker().releaseLog
            .log("\(self.logPrefix, privacy: .public)cancelFromClient: isDone=\(self.m_isDone ? 1 : 0)")
        if m_isDone {
            return
        }

        m_isDone = true
        stopTimeoutTimer()

        if m_isLoadingFromPreloader {
            cancelPreloadIfNecessary()
            return
        }

        if let connection = serviceWorkerConnection().get() {
            WebKit.WebSWServerToContextConnection.WebSWContextManagerConnectionMessages.cancelFetch(
                on: connection,
                to: 0,
                serverConnectionIdentifier: IPCTypes.ProcessIdentifier(serverConnectionIdentifier),
                serviceWorkerIdentifier: IPCTypes.ServiceWorkerIdentifier(workerIdentifier),
                fetchIdentifier: IPCTypes.FetchIdentifier(m_fetchIdentifier)
            )
        }
    }

    @cxx
    @implementation
    func continueDidReceiveFetchResponse() {
        WebKit.LogChannel.ServiceWorker().releaseLog.log("\(self.logPrefix, privacy: .public)continueDidReceiveFetchResponse:")
        if m_isLoadingFromPreloader {
            loadBodyFromPreloader()
            return
        }

        if finishLoadingWithPendingCacheResponse() {
            return
        }

        if let connection = serviceWorkerConnection().get() {
            WebKit.WebSWServerToContextConnection.WebSWContextManagerConnectionMessages.continueDidReceiveFetchResponse(
                on: connection,
                to: 0,
                serverConnectionIdentifier: IPCTypes.ProcessIdentifier(serverConnectionIdentifier),
                serviceWorkerIdentifier: IPCTypes.ServiceWorkerIdentifier(workerIdentifier),
                fetchIdentifier: IPCTypes.FetchIdentifier(m_fetchIdentifier)
            )
        }
    }

    // MARK: Worker and context closing

    @cxx
    @implementation
    func contextClosed() {
        WebKit.LogChannel.ServiceWorker().releaseLog
            .log(
                "\(self.logPrefix, privacy: .public)contextClosed: (m_isDone=\(self.m_isDone ? 1 : 0), m_wasHandled=\(self.m_wasHandled ? 1 : 0))"
            )
        setServiceWorkerConnection(nil)
        if m_isDone {
            return
        }

        if m_wasHandled && !m_isLoadingFromPreloader {
            didFail(Self.contextClosedError())
            return
        }
        cannotHandle()
    }

    @cxx
    @implementation
    func didNotHandle() {
        if m_isDone {
            return
        }

        WebKit.LogChannel.ServiceWorker().releaseLog.log("\(self.logPrefix, privacy: .public)didNotHandle:")
        stopTimeoutTimer()
        softUpdateIfNeeded()

        if let preloader = m_preloader.get(), !preloader.isServiceWorkerNavigationPreloadEnabled() {
            loadResponseFromPreloader()
            return
        }

        m_isDone = true
        protectedLoader.serviceWorkerDidNotHandle(self)
    }

    @cxx
    @implementation
    func timeoutTimerFired() {
        assert(!m_isDone)
        assert(!m_wasHandled)
        WebKit.LogChannel.ServiceWorker().releaseLog
            .error(
                "\(self.logPrefix, privacy: .public)timeoutTimerFired: (hasServiceWorkerConnection=\(self.m_serviceWorkerConnection.get() != nil ? 1 : 0), hasLoader=\(self.loader() != nil ? 1 : 0))"
            )

        if loader() == nil {
            return
        }

        softUpdateIfNeeded()

        cannotHandle()

        if let swServerConnection = m_swServerConnection.get() {
            swServerConnection.fetchTaskTimedOut(workerIdentifier)
        }
    }

    @cxx
    @implementation
    func softUpdateIfNeeded() {
        WebKit.LogChannel.ServiceWorker().releaseLog
            .log(
                "\(self.logPrefix, privacy: .public)softUpdateIfNeeded: (m_shouldSoftUpdate=\(self.m_shouldSoftUpdate ? 1 : 0))"
            )
        if !m_shouldSoftUpdate {
            return
        }
        let loader = protectedLoader
        guard let swConnection = loader.connectionToWebProcess().swConnection() else {
            return
        }
        guard let server = swConnection.server() else {
            return
        }
        if let registration = server.getRegistration(registrationIdentifier) {
            registration.scheduleSoftUpdate(loader.isAppInitiated() ? .Yes : .No)
        }
    }

    // MARK: Responses

    @cxx
    @implementation
    func didReceiveRedirectResponse(_ response: WebCore.ResourceResponse) {
        cancelPreloadIfNecessary()

        if let loader = loader() {
            loader.setWorkerFinalRouterSource(.FetchEvent)
        }

        processRedirectResponse(response, .Yes)
    }

    @cxx
    @implementation
    func processRedirectResponse(_ response: WebCore.ResourceResponse, _ shouldSetSource: ShouldSetSource) {
        if m_isDone {
            return
        }

        WebKit.LogChannel.ServiceWorker().releaseLog.log("\(self.logPrefix, privacy: .public)processRedirectResponse:")
        m_wasHandled = true
        stopTimeoutTimer()
        softUpdateIfNeeded()

        var response = response
        if shouldSetSource == .Yes {
            response.setSource(.ServiceWorker)
        }
        let loader = protectedLoader
        let newRequest = redirectedCurrentRequest(response)
        loader.willSendServiceWorkerRedirectedRequest(consuming: m_currentRequest, consuming: newRequest, consuming: response)
    }

    @cxx
    @implementation
    func didReceiveResponse(
        _ response: WebCore.ResourceResponse,
        _ firstResponseURL: WTF.URL,
        _ needsContinueDidReceiveResponseMessage: Bool
    ) {
        if let preloader = m_preloader.get(), !preloader.isServiceWorkerNavigationPreloadEnabled() {
            cancelPreloadIfNecessary()
        }

        if let loader = loader() {
            loader.setWorkerFinalRouterSource(.FetchEvent)
        }

        processResponse(response, firstResponseURL, needsContinueDidReceiveResponseMessage, .Yes)
    }

    @cxx
    @implementation
    func processResponse(
        _ response: WebCore.ResourceResponse,
        _ firstResponseURL: WTF.URL,
        _ needsContinueDidReceiveResponseMessage: Bool,
        _ shouldSetSource: ShouldSetSource
    ) {
        if m_isDone {
            return
        }

        let loader = protectedLoader
        #if ENABLE_CONTENT_FILTERING
        if !loader.continueAfterServiceWorkerReceivedResponse(response) {
            return
        }
        #endif

        #if hasFeature(Embedded)
        let httpStatusCode = WebKit.httpStatusCodeForSwiftEmbedded(response)
        #else
        let httpStatusCode = response.httpStatusCode()
        #endif
        WebKit.LogChannel.ServiceWorker().releaseLog
            .log(
                "\(self.logPrefix, privacy: .public)processResponse: (httpStatusCode=\(httpStatusCode), MIMEType=\(Self.mimeType(response).description, privacy: .public), expectedContentLength=\(response.expectedContentLength()), needsContinueDidReceiveResponseMessage=\(needsContinueDidReceiveResponseMessage ? 1 : 0), source=\(response.source().rawValue))"
            )
        m_wasHandled = true
        stopTimeoutTimer()
        softUpdateIfNeeded()

        if let error = Optional(fromCxx: crossOriginResourcePolicyError(response, firstResponseURL)) {
            didFail(error)
            return
        }

        if let error = Optional(fromCxx: loader.doCrossOriginEmbedderPolicyHandlingOfNavigationResponse(response)) {
            didFail(error)
            return
        }

        if let error = Optional(fromCxx: loader.doCrossOriginOpenerHandlingOfResponse(response)) {
            didFail(error)
            return
        }

        if loader.isMainResource() {
            if let swServerConnection = m_swServerConnection.get() {
                swServerConnection.fetchTaskReceivedMainResourceResponse(m_serviceWorkerIdentifier.asOptional(), response, loader.frameID())
            }
        }

        var response = response
        if shouldSetSource == .Yes {
            response.setSource(.ServiceWorker)
        }
        loader.sendDidReceiveResponseWithPotentialProcessSwap(response, .No, needsContinueDidReceiveResponseMessage)
        if needsContinueDidReceiveResponseMessage {
            loader.setResponse(consuming: response)
        }
    }

    // MARK: Body

    @cxx
    @implementation
    func didReceiveData(_ data: IPC.SharedBufferReference) {
        if m_isDone {
            return
        }

        guard let buffer = data.unsafeBuffer().get() else {
            return
        }

        sendData(buffer)
    }

    @cxx
    @implementation
    func didReceiveDataFromPreloader(_ data: borrowing WebCore.FragmentedSharedBuffer) {
        if m_isDone {
            return
        }

        sendData(data.makeContiguous().get())
    }

    @cxx
    @implementation
    func sendData(_ data: WebCore.SharedBuffer) {
        assert(!m_isDone)
        assert(!isTimeoutTimerActive())

        #if ENABLE_CONTENT_FILTERING
        if !protectedLoader.continueAfterServiceWorkerReceivedData(data) {
            return
        }
        #endif
        sendDidReceiveData(data)
    }

    @cxx
    @implementation
    func didFinish(_ networkLoadMetrics: WebCore.NetworkLoadMetrics) {
        assert(!isTimeoutTimerActive())
        WebKit.LogChannel.ServiceWorker().releaseLog
            .log("\(self.logPrefix, privacy: .public)didFinish: (m_isDone=\(self.m_isDone ? 1 : 0))")

        if m_isDone {
            return
        }

        m_isDone = true
        stopTimeoutTimer()

        #if ENABLE_CONTENT_FILTERING
        protectedLoader.serviceWorkerDidFinish()
        #endif

        sendDidFinishResourceLoad(networkLoadMetrics)

        cancelPreloadIfNecessary()
    }

    @cxx
    @implementation
    func didFail(_ error: WebCore.ResourceError) {
        if m_isDone {
            return
        }

        m_isDone = true
        if isTimeoutTimerActive() {
            stopTimeoutTimer()
            softUpdateIfNeeded()
        }
        cancelPreloadIfNecessary()

        WebKit.LogChannel.ServiceWorker().releaseLog
            .error(
                "\(self.logPrefix, privacy: .public)didFail: (error.domain=\(Self.errorDomain(error).description, privacy: .public), error.code=\(error.errorCode()))"
            )
        protectedLoader.didFailLoading(error)
    }

    // MARK: Navigation preload

    @cxx
    @implementation
    func loadResponseFromPreloader() {
        WebKit.LogChannel.ServiceWorker().releaseLog.log("\(self.logPrefix, privacy: .public)loadResponseFromPreloader")

        if m_isLoadingFromPreloader {
            return
        }

        m_isLoadingFromPreloader = true
        waitForPreloadResponse()
    }

    @cxx
    @implementation
    func preloadResponseIsReady() {
        if m_shouldRaceNetworkAndFetchHandler && !m_wasHandled {
            assert(m_preloader.get() != nil)
            if !preloadResponseIsSuccessful() {
                cancelPreloadIfNecessary()
                return
            }

            // Let's stop listening to fetch event handler since we will use the preload.
            if let serviceWorkerConnection = m_serviceWorkerConnection.get() {
                serviceWorkerConnection.unregisterFetch(self)
            }
            setServiceWorkerConnection(nil)

            if let loader = loader() {
                loader.setWorkerFinalRouterSource(.Network)
            }

            m_isLoadingFromPreloader = true
            processPreloadResponse()
            return
        }

        if !m_isLoadingFromPreloader {
            if let preloader = m_preloader.get(), preloader.isServiceWorkerNavigationPreloadEnabled(),
                m_serviceWorkerConnection.get() != nil
            {
                sendNavigationPreloadUpdate()
            }
            return
        }
        processPreloadResponse()
    }

    // MARK: Accessors

    @cxx
    @implementation
    func startTime() -> WTF.MonotonicTime {
        guard let preloader = m_preloader.get() else {
            return WTF.MonotonicTime()
        }
        return preloader.startTime()
    }

    @cxx
    @implementation
    func sharedPreferencesForWebProcess() -> WebKit.OptionalSharedPreferencesForWebProcess {
        guard let loader = loader() else {
            return WebKit.OptionalSharedPreferencesForWebProcess()
        }

        return loader.connectionToWebProcess().sharedPreferencesForWebProcess()
    }

    // MARK: Lifecycle & Factory Methods

    @cxx
    @implementation
    static func create(
        _ connection: WebKit.WebSWServerConnection,
        _ loader: WebKit.NetworkResourceLoader,
        _ request: WebCore.ResourceRequest,
        _ connectionIdentifier: WebCore.SWServerConnectionIdentifier,
        _ workerIdentifier: WebCore.ServiceWorkerIdentifier,
        _ registration: WebCore.SWServerRegistration,
        _ session: WebKit.NetworkSession?,
        _ isWorkerReady: Bool,
        _ shouldRaceNetworkAndFetchHandler: Bool
    ) -> Self.ServiceWorkerFetchTaskRef {
        let taskRef = allocate(request, shouldRaceNetworkAndFetchHandler)
        let task = taskRef.get()
        let registrationID = registration.identifierValue()
        let options = loader.fetchOptions()
        task.m_swServerConnection = WebKit.WebSWServerConnection.WeakSelf(connection, .Yes)
        task.m_loader = Self.WeakPtrNetworkResourceLoader(loader, .Yes)
        task.m_serverConnectionIdentifier = .init(connectionIdentifier)
        task.m_serviceWorkerIdentifier = .init(workerIdentifier)
        task.m_serviceWorkerRegistrationIdentifier = .init(registrationID)
        task.m_shouldSoftUpdate = registration.shouldSoftUpdate(options)

        WebKit.LogChannel.ServiceWorker().releaseLog
            .log(
                "\(task.logPrefix, privacy: .public)ServiceWorkerFetchTask: (serverConnectionIdentifier=\(connectionIdentifier.toUInt64()), serviceWorkerRegistrationIdentifier=\(registrationID.toUInt64()), serviceWorkerIdentifier=\(workerIdentifier.toUInt64()), \(isWorkerReady ? 1 : 0))"
            )

        // We only do the timeout logic for main document navigations because it is not Web-compatible to do so for subresources.
        if loader.networkLoadParametersCopy().request.requester() == .Main {
            task.startTimeoutTimer()
        }

        let canUsePreloader =
            session != nil
            && (shouldRaceNetworkAndFetchHandler || WebCore.isNavigationRequest(options.destination))
            && task.currentRequestHTTPMethod().description == "GET"

        let preloadState = registration.navigationPreloadStateCopy()
        if canUsePreloader, let session,
            shouldRaceNetworkAndFetchHandler || !isWorkerReady || preloadState.enabled
        {
            var parameters = loader.networkLoadParametersCopy()
            parameters.request = task.m_currentRequest
            let preloader = WebKit.ServiceWorkerNavigationPreloader.create(
                session,
                consuming: parameters,
                preloadState,
                loader.shouldCaptureExtraNetworkLoadMetrics()
            )
            task.m_preloader = .init(preloader.get())
            session.addNavigationPreloaderTask(task)
            task.waitForPreloadResponse()
        }

        loader.setWorkerStart(WTF.MonotonicTime.now())
        return taskRef
    }

    @cxx
    @implementation
    static func fromNavigationPreloader(
        _ swServerConnection: WebKit.WebSWServerConnection,
        _ loader: WebKit.NetworkResourceLoader,
        _ request: WebCore.ResourceRequest,
        _ session: WebKit.NetworkSession?
    ) -> Self.ServiceWorkerFetchTaskRefPtr {
        guard let preloadIdentifier = loader.navigationPreloadIdentifier().value else {
            return Self.ServiceWorkerFetchTaskRefPtr()
        }

        let existingTask = session?.navigationPreloaderTaskFromFetchIdentifier(preloadIdentifier)
        guard let existingTask, let preloader = existingTask.m_preloader.get(), !existingTask.m_isLoadingFromPreloader else {
            WebKit.LogChannel.ServiceWorker().releaseLog.error("Unable to retrieve preloader, load will go to the network")
            return Self.ServiceWorkerFetchTaskRefPtr()
        }

        existingTask.m_preloader = .init()
        let taskRef = allocate(WebCore.ResourceRequest(), false)
        let task = taskRef.get()
        task.m_swServerConnection = WebKit.WebSWServerConnection.WeakSelf(swServerConnection, .Yes)
        task.m_loader = Self.WeakPtrNetworkResourceLoader(loader, .Yes)
        task.m_preloader = .init(preloader)
        let weakTask = task.weakPtrForSwift()
        WebKit.callOnMainRunLoopHandler(
            consuming: .init {
                weakTask.get()?.loadResponseFromPreloader()
            }
        )
        return Self.ServiceWorkerFetchTaskRefPtr(task)
    }

    @cxx
    @implementation
    static func fromCache(
        _ loader: WebKit.NetworkResourceLoader,
        _ manager: WebKit.NetworkStorageManager,
        _ request: WebCore.ResourceRequest,
        _ cacheName: WTF.String
    ) -> Self.ServiceWorkerFetchTaskRef {
        let loadParams = loader.networkLoadParametersCopy()
        let topOrigin = loadParams.topOrigin.get() ?? WebCore.SecurityOrigin.createOpaque().get()
        let clientOrigin = loadParams.sourceOrigin.get() ?? WebCore.SecurityOrigin.createOpaque().get()

        let origin = WebCore.ClientOrigin(
            topOrigin: WebCore.SWServer.securityOriginData(topOrigin),
            clientOrigin: WebCore.SWServer.securityOriginData(clientOrigin)
        )
        let options = Self.makeRetrieveRecordsOptions(
            request,
            loader.crossOriginEmbedderPolicy(),
            loader.documentIsolationPolicy(),
            .init(clientOrigin)
        )

        let taskRef = allocate(request, false)
        let task = taskRef.get()
        task.m_loader = Self.WeakPtrNetworkResourceLoader(loader, .Yes)
        task.loadFromCache(manager, origin, options, cacheName)
        return taskRef
    }

    @cxx
    @implementation
    func cleanup() {
        WebKit.LogChannel.ServiceWorker().releaseLog.log("\(self.logPrefix, privacy: .public)~ServiceWorkerFetchTask:")
        if let serviceWorkerConnection = m_serviceWorkerConnection.get() {
            serviceWorkerConnection.unregisterFetch(self)
        }
        cancelPreloadIfNecessary()
    }

    @cxx
    @implementation
    func serviceWorkerConnection() -> Self.IPCConnectionRefPtr {
        guard let connection = m_serviceWorkerConnection.get() else {
            return .init()
        }
        return .init(connection.ipcConnection())
    }

    @cxx
    @implementation
    func startFetch() {
        assert(m_loader.get() != nil)
        assert(!m_isDone)

        let shouldStart = !m_shouldRaceNetworkAndFetchHandler || !m_isLoadingFromPreloader
        WebKit.LogChannel.ServiceWorker().releaseLog
            .log("\(self.logPrefix, privacy: .public)startFetch, shouldStart=\(shouldStart ? 1 : 0)")
        if !shouldStart {
            return
        }

        let loader = protectedLoader
        loader.consumeSandboxExtensionsIfNeeded()
        let options = loader.fetchOptions()
        let referrer = m_currentRequest.httpReferrer()

        // We are intercepting fetch calls after going through the HTTP layer, which may add some specific headers.
        var request = m_currentRequest
        WebCore.cleanHTTPRequestHeadersForAccessControl(&request, loader.httpHeadersToKeep())

        let clientIdentifier =
            (options.mode != .Navigate ? Optional(fromCxx: options.clientIdentifier.asOptional())?.toString() : nil) ?? WTF.String()
        let resultingClientIdentifier = Optional(fromCxx: options.resultingClientIdentifier.asOptional())?.toString() ?? WTF.String()

        if let connection = serviceWorkerConnection().get() {
            Messages.WebSWContextManagerConnection.sendStartFetch(
                connection,
                0,
                serverConnectionIdentifier,
                workerIdentifier,
                m_fetchIdentifier,
                request,
                options,
                currentRequestBody(),
                referrer,
                m_preloader.get()?.isServiceWorkerNavigationPreloadEnabled() ?? false,
                clientIdentifier,
                resultingClientIdentifier
            )
        }

        if let preloader = m_preloader.get(), preloader.didReceiveResponseOrError() {
            sendNavigationPreloadUpdate()
        }
    }

    @cxx
    @implementation
    func didReceiveFormData(_ formData: IPC.FormDataReference) {
        if m_isDone {
            return
        }
        assert(!isTimeoutTimerActive())
        // FIXME: Allow WebResourceLoader to receive form data.
    }

    @cxx
    @implementation
    func cannotHandle() {
        WebKit.LogChannel.ServiceWorker().releaseLog.log("\(self.logPrefix, privacy: .public)cannotHandle:")
        // Make sure we call didNotHandle asynchronously because failing synchronously would get the NetworkResourceLoader in a bad state.
        let weakTask = weakPtrForSwift()
        WebKit.callOnMainRunLoopHandler(
            consuming: .init {
                weakTask.get()?.didNotHandle()
            }
        )
    }

    @cxx
    @implementation
    func cancelPendingStreamUpload() {
        let loader = protectedLoader
        Messages.WebResourceLoader.sendCancelPendingStreamUpload(
            loader.connectionToWebProcess().connection(),
            loader.coreIdentifier().toUInt64()
        )
    }

    @cxx
    @implementation
    func processPreloadResponse() {
        guard let preloader = m_preloader.get() else {
            return
        }
        let preloadError = preloader.preloadError
        if !preloadError.isNull() {
            // Let's copy the error as calling didFail might destroy m_preloader.
            didFail(preloadError)
            return
        }

        let response = preloader.preloadResponse
        if response.isRedirection() && response.httpHeaderFieldsCopy().contains(.Location) {
            processRedirectResponse(response, .No)
            return
        }

        let needsContinueDidReceiveResponseMessage = m_currentRequest.requester() == .Main
        processResponse(response, m_currentRequest.urlCopy(), needsContinueDidReceiveResponseMessage, .No)
        if needsContinueDidReceiveResponseMessage {
            return
        }

        loadBodyFromPreloader()
    }

    @cxx
    @implementation
    func sendNavigationPreloadUpdate() {
        assert(m_serviceWorkerConnection.get() != nil)
        guard let connection = serviceWorkerConnection().get(), let preloader = m_preloader.get() else {
            return
        }

        let preloadError = preloader.preloadError
        if !preloadError.isNull() {
            Messages.WebSWContextManagerConnection.sendNavigationPreloadFailed(
                connection,
                0,
                serverConnectionIdentifier,
                workerIdentifier,
                m_fetchIdentifier,
                preloadError
            )
            return
        }

        Messages.WebSWContextManagerConnection.sendNavigationPreloadIsReady(
            connection,
            0,
            serverConnectionIdentifier,
            workerIdentifier,
            m_fetchIdentifier,
            preloader.preloadResponse
        )
    }

    @cxx
    @implementation
    func loadBodyFromPreloader() {
        WebKit.LogChannel.ServiceWorker().releaseLog.log("\(self.logPrefix, privacy: .public)loadBodyFromPreloader")
        assert(m_isLoadingFromPreloader)

        guard let preloader = m_preloader.get() else {
            WebKit.LogChannel.ServiceWorker().releaseLog.error("\(self.logPrefix, privacy: .public)loadBodyFromPreloader preloader is null")
            didFail(
                WebCore.ResourceError(
                    WTF.String(WebCore.errorDomainWebKitInternal),
                    0,
                    m_currentRequest.urlCopy(),
                    WTF.String("Request canceled from preloader"),
                    .Cancellation
                )
            )
            return
        }

        let weakThis = weakPtrForSwift()
        preloader.waitForBody { chunk in
            guard let protectedThis = weakThis.get(), let preloader = protectedThis.m_preloader.get() else {
                return
            }
            let preloadError = preloader.preloadError
            if !preloadError.isNull() {
                // Let's copy the error as calling didFail might destroy m_preloader.
                protectedThis.didFail(preloadError)
                return
            }
            guard let chunk else {
                protectedThis.didFinish(preloader.preloadNetworkLoadMetrics)
                return
            }
            protectedThis.didReceiveDataFromPreloader(chunk)
        }
    }

    @cxx
    @implementation
    func cancelPreloadIfNecessary() {
        guard let preloader = m_preloader.get() else {
            return
        }
        if let session = checkedSession().get() {
            session.removeNavigationPreloaderTask(self)
        }
        preloader.cancel()
        m_preloader = .init()
    }

    @cxx
    @implementation
    func checkedSession() -> Self.NetworkSessionCheckedPtr {
        if let session = m_swServerConnection.get()?.checkedSession().get() {
            return Self.NetworkSessionCheckedPtr(session)
        }
        return Self.NetworkSessionCheckedPtr()
    }

    @cxx
    @implementation
    func convertToDownload(
        _ downloadID: WebKit.DownloadID,
        _ request: WebCore.ResourceRequest,
        _ response: WebCore.ResourceResponse
    ) -> Bool {
        if let preloader = m_preloader.get() {
            return preloader.convertToDownload(downloadID, request, response)
        }

        guard let session = checkedSession().get(), let serviceWorkerConnection = m_serviceWorkerConnection.get() else {
            return false
        }

        m_isDone = true
        stopTimeoutTimer()

        if let loader = loader() {
            serviceWorkerConnection.convertFetchTaskToDownload(
                loader,
                downloadID,
                session,
                workerIdentifier,
                serverConnectionIdentifier,
                m_fetchIdentifier,
                request,
                response
            )
        }
        return true
    }

    // MARK: Private Swift Helpers

    private func loadFromCache(
        _ manager: WebKit.NetworkStorageManager,
        _ origin: WebCore.ClientOrigin,
        _ options: WebCore.RetrieveRecordsOptions,
        _ cacheName: WTF.String
    ) {
        protectedLoader.setWorkerCacheLookupStart(WTF.MonotonicTime.now())
        let weakThis = weakPtrForSwift()
        manager.queryCacheStorage(
            consuming: origin,
            consuming: options,
            consuming: cacheName,
            consuming: .init { record in
                guard let protectedThis = weakThis.get() else {
                    return
                }
                protectedThis.respondWithCacheResponse(record)
            }
        )
    }

    private func respondWithCacheResponse(_ optionalRecord: Self.OptionalCacheRecord) {
        guard var record = optionalRecord.value else {
            if let loader = loader() {
                loader.setWorkerFinalRouterSource(.Network)
            }
            didNotHandle()
            return
        }

        if m_isDone {
            return
        }

        let loader = protectedLoader
        loader.setWorkerFinalRouterSource(.Cache)

        var response = record.response
        record.response = WebCore.ResourceResponse()
        let options = loader.fetchOptions()
        let validationError = WebCore.ServiceWorkerFetch.validateResponse(
            response,
            options.mode,
            options.redirect
        )
        if !validationError.isNull() {
            didFail(validationError)
            return
        }

        let reqURL = m_currentRequest.urlCopy()
        if response.urlCopy().isNull() {
            response.setURL(consuming: reqURL)
        }

        let needsContinueDidReceiveResponseMessage = m_currentRequest.requester() == .Main
        processResponse(response, reqURL, needsContinueDidReceiveResponseMessage, .No)
        if needsContinueDidReceiveResponseMessage {
            m_cacheRecord = .init(record)
            return
        }

        finishLoadingWithCacheResponse(record)
    }

    private func finishLoadingWithCacheResponse(_ record: WebCore.DOMCacheEngine.Record) {
        if let buffer = Self.extractCacheResponseBody(record).get() {
            sendData(buffer)
        }
        sendDidFinishResourceLoad(WebCore.NetworkLoadMetrics())
    }

    private func startTimeoutTimer() {
        ensureAndStartTimeoutTimer(WebKit.NetworkProcess.singleton().serviceWorkerFetchTimeout())
    }

    private func waitForPreloadResponse() {
        guard let preloader = m_preloader.get() else {
            return
        }
        let weakThis = weakPtrForSwift()
        preloader.waitForResponse {
            if let protectedThis = weakThis.get() {
                protectedThis.preloadResponseIsReady()
            }
        }
    }

    private func setServiceWorkerConnection(_ connection: WebKit.WebSWServerToContextConnection?) {
        if let connection {
            m_serviceWorkerConnection = WebKit.WebSWServerToContextConnection.WeakSelf(connection, .Yes)
        } else {
            m_serviceWorkerConnection = .init()
        }
    }

    private func finishLoadingWithPendingCacheResponse() -> Bool {
        guard let record = m_cacheRecord.value else {
            return false
        }
        m_cacheRecord = .init()
        finishLoadingWithCacheResponse(record)
        return true
    }

    private func crossOriginResourcePolicyError(
        _ response: WebCore.ResourceResponse,
        _ firstResponseURL: WTF.URL
    ) -> Self.OptionalResourceError {
        protectedLoader.checkCrossOriginResourcePolicyForFetchTask(m_currentRequest.urlCopy(), response, firstResponseURL)
    }

    private func redirectedCurrentRequest(_ response: WebCore.ResourceResponse) -> WebCore.ResourceRequest {
        m_currentRequest.redirectedRequest(
            response,
            protectedLoader.networkLoadParametersCopy().shouldClearReferrerOnHTTPSToHTTPRedirect,
            .Yes
        )
    }

    private func sendDidReceiveData(_ data: WebCore.SharedBuffer) {
        let loader = protectedLoader
        Messages.WebResourceLoader.sendDidReceiveData(
            loader.connectionToWebProcess().connection(),
            loader.coreIdentifier().toUInt64(),
            IPC.SharedBufferReference(data),
            0
        )
    }

    private func sendDidFinishResourceLoad(_ networkLoadMetrics: WebCore.NetworkLoadMetrics) {
        let loader = protectedLoader
        Messages.WebResourceLoader.sendDidFinishResourceLoad(
            loader.connectionToWebProcess().connection(),
            loader.coreIdentifier().toUInt64(),
            networkLoadMetrics
        )
    }

    private static func contextClosedError() -> WebCore.ResourceError {
        WebCore.ResourceError(
            WTF.String(WebCore.errorDomainWebKitInternal),
            0,
            WTF.URL(),
            WTF.String("Service Worker context closed"),
            .General
        )
    }

    private func preloadResponseIsSuccessful() -> Bool {
        guard let preloader = m_preloader.get() else { return false }
        return preloader.preloadResponse.isSuccessful()
    }

    private static func mimeType(_ response: WebCore.ResourceResponse) -> WTF.String {
        response.mimeTypeCopy()
    }

    private static func errorDomain(_ error: WebCore.ResourceError) -> WTF.String {
        errorDomainValue(error)
    }
}

// MARK: - ServiceWorkerNavigationPreloader

private struct ServiceWorkerNavigationPreloaderState {
    var networkLoad: WebKit.NetworkLoad?
    var cacheEntry: WebKit.ServiceWorkerNavigationPreloader.SwiftCachedEntry?
    var responseCallback: (() -> Void)?
    var bodyCallback: ((WebCore.FragmentedSharedBuffer?) -> Void)?
    var isStarted = false
    var isCancelled = false
}

@MainActor
private let navigationPreloaderStates = MainActorStateTable<ServiceWorkerNavigationPreloaderState>()

@MainActor
extension WebKit.ServiceWorkerNavigationPreloader {
    var preloadError: WebCore.ResourceError { m_error }
    var preloadResponse: WebCore.ResourceResponse { m_response }
    var preloadNetworkLoadMetrics: WebCore.NetworkLoadMetrics { m_networkLoadMetrics }

    @cxx
    @implementation
    func swiftStart() {
        WebKit.LogChannel.ServiceWorker().releaseLog
            .log("ServiceWorkerNavigationPreloader::ServiceWorkerNavigationPreloader \(self.swiftKey())")

        navigationPreloaderStates.insert(for: swiftKey()) {
            ServiceWorkerNavigationPreloaderState(isStarted: true)
        }

        guard let session = m_session.get() else {
            swiftDidFailLoading(
                WebCore.ResourceError(
                    WTF.String(WebCore.errorDomainWebKitInternal),
                    0,
                    WTF.URL(),
                    WTF.String("No session for preload"),
                    .General
                )
            )
            return
        }

        if let webPageProxyID = m_parameters.webPageProxyID.asOptional().value,
            let webPageID = m_parameters.webPageID.asOptional().value,
            let webFrameID = m_parameters.webFrameID.asOptional().value
        {
            let globalID = WebKit.NetworkCache.GlobalFrameID(webPageProxyID: webPageProxyID, webPageID: webPageID, frameID: webFrameID)
            let weakThis = weakPtrForSwift()
            let started = Self.retrieveFromCache(
                session,
                m_parameters.request,
                WebKit.NetworkCache.OptionalFrameID(globalID),
                m_parameters.isNavigatingToAppBoundDomain,
                m_parameters.allowPrivacyProxy,
                m_parameters.advancedPrivacyProtections,
                Self.CacheRetrieveCallbackArgument(
                    consuming: .init { optionalEntry in
                        guard let protectedThis = weakThis.get() else {
                            return
                        }
                        let isCancelled = navigationPreloaderStates.withState(for: protectedThis.swiftKey()) { $0.isCancelled }
                        if isCancelled {
                            return
                        }

                        let entry = optionalEntry.value
                        if let entry, !entry.needsValidation {
                            protectedThis.loadWithCacheEntry(entry)
                            return
                        }

                        protectedThis.m_parameters.request.setCachePolicy(.RefreshAnyCacheData)
                        if let entry {
                            navigationPreloaderStates.withState(for: protectedThis.swiftKey()) { state in
                                state.cacheEntry = entry
                            }
                            let response = entry.response
                            let eTag = response.httpHeaderField(.ETag)
                            if !eTag.isEmpty() {
                                protectedThis.m_parameters.request.setHTTPHeaderField(.IfNoneMatch, eTag)
                            }
                            let lastModified = response.httpHeaderField(.LastModified)
                            if !lastModified.isEmpty() {
                                protectedThis.m_parameters.request.setHTTPHeaderField(.IfModifiedSince, lastModified)
                            }
                        }

                        if protectedThis.m_session.get() == nil {
                            protectedThis.didFailLoading(WebCore.ResourceError(.Cancellation))
                            return
                        }
                        protectedThis.loadFromNetwork()
                    }
                )
            )
            if started {
                return
            }
        }

        loadFromNetwork()
    }

    @cxx
    @implementation
    func swiftDestroy() {
        navigationPreloaderStates.remove(for: swiftKey())
    }

    @cxx
    @implementation
    func cancel() {
        let networkLoad = navigationPreloaderStates.withState(for: swiftKey()) { state -> WebKit.NetworkLoad? in
            state.isCancelled = true
            return state.networkLoad
        }
        if hasResponseCompletionHandler() {
            var handler = takeResponseCompletionHandler()
            handler(.Ignore)
        }
        networkLoad?.cancel()
    }

    private func loadWithCacheEntry(_ entry: WebKit.ServiceWorkerNavigationPreloader.SwiftCachedEntry) {
        deliverCacheResponse(entry.response, entry.buffer)
    }

    @cxx
    @implementation
    func finishCacheBodyDelivery(_ body: Self.FragmentedSharedBufferRefPtr) {
        let isCancelled = navigationPreloaderStates.withState(for: swiftKey()) { $0.isCancelled }
        if isCancelled {
            return
        }

        if let buffer = body.get() {
            swiftDidReceiveBuffer(buffer)
        }

        var metrics = WebCore.NetworkLoadMetrics()
        metrics.markComplete()
        metrics.responseBodyBytesReceived = 0
        metrics.responseBodyDecodedSize = 0
        if shouldCaptureExtraNetworkLoadMetrics() {
            let additionalMetrics = WebCore.AdditionalNetworkLoadMetricsForWebInspector.create().get()
            additionalMetrics.requestHeaderBytesSent = 0
            additionalMetrics.requestBodyBytesSent = 0
            additionalMetrics.responseHeaderBytesReceived = 0
            metrics.additionalNetworkLoadMetricsForWebInspector = .init(additionalMetrics)
        }
        swiftDidFinishLoading(metrics)
    }

    private func loadFromNetwork() {
        guard let session = m_session.get() else {
            return
        }
        WebKit.LogChannel.ServiceWorker().releaseLog
            .log("ServiceWorkerNavigationPreloader::loadFromNetwork \(self.swiftKey())")

        if m_state.enabled {
            m_parameters.request.addHTTPHeaderField(.ServiceWorkerNavigationPreload, m_state.headerValue)
        }

        let networkLoad = createNetworkLoad(m_parameters, session).get()
        navigationPreloaderStates.withState(for: swiftKey()) { state in
            state.networkLoad = networkLoad
        }
        networkLoad.start()
    }

    @cxx
    @implementation
    func handleDidReceiveResponse(_ response: WebCore.ResourceResponse) {
        WebKit.LogChannel.ServiceWorker().releaseLog
            .log("ServiceWorkerNavigationPreloader::didReceiveResponse \(self.swiftKey())")

        m_didReceiveResponseOrError = true
        var response = response
        if response.isRedirection() {
            response.setTainting(.Opaqueredirect)
        }

        #if hasFeature(Embedded)
        let httpStatusCode = WebKit.httpStatusCodeForSwiftEmbedded(response)
        #else
        let httpStatusCode = response.httpStatusCode()
        #endif
        if httpStatusCode == WebCore.httpStatus304NotModified {
            let cacheEntry = navigationPreloaderStates.withState(for: swiftKey()) {
                state -> WebKit.ServiceWorkerNavigationPreloader.SwiftCachedEntry? in
                let entry = state.cacheEntry
                state.cacheEntry = nil
                return entry
            }
            if let cacheEntry {
                var ignoredHandler = takeResponseCompletionHandler()
                loadWithCacheEntry(cacheEntry)
                ignoredHandler(.Ignore)
                return
            }
        }

        m_response = response
        m_response.setRedirected(false)

        let callback = navigationPreloaderStates.withState(for: swiftKey()) { state -> (() -> Void)? in
            let cb = state.responseCallback
            state.responseCallback = nil
            return cb
        }
        callback?()
    }

    @cxx
    @implementation
    func swiftDidReceiveBuffer(_ buffer: borrowing WebCore.FragmentedSharedBuffer) {
        let callback = navigationPreloaderStates.withState(for: swiftKey()) { $0.bodyCallback }
        callback?(copy buffer)
    }

    private func hasResponseCompletionHandler() -> Bool {
        Bool(fromCxx: m_responseCompletionHandler)
    }

    @cxx
    @implementation
    func swiftDidFinishLoading(_ networkLoadMetrics: WebCore.NetworkLoadMetrics) {
        WebKit.LogChannel.ServiceWorker().releaseLog
            .log("ServiceWorkerNavigationPreloader::didFinishLoading \(self.swiftKey())")
        m_networkLoadMetrics = networkLoadMetrics
        didComplete()
    }

    @cxx
    @implementation
    func swiftDidFailLoading(_ error: WebCore.ResourceError) {
        WebKit.LogChannel.ServiceWorker().releaseLog
            .log("ServiceWorkerNavigationPreloader::didFailLoading \(self.swiftKey())")
        m_didReceiveResponseOrError = true
        m_error = error
        didComplete()
    }

    @cxx
    @implementation
    func didComplete() {
        let (responseCallback, bodyCallback) = navigationPreloaderStates.withState(for: swiftKey()) {
            state -> ((() -> Void)?, ((WebCore.FragmentedSharedBuffer?) -> Void)?) in
            state.networkLoad = nil
            let rc = state.responseCallback
            state.responseCallback = nil
            let bc = state.bodyCallback
            state.bodyCallback = nil
            return (rc, bc)
        }

        // After calling responseCallback or bodyCallback, self might be destroyed.
        responseCallback?()
        bodyCallback?(nil)
    }

    func waitForResponse(_ callback: @escaping () -> Void) {
        if !m_error.isNull() || hasResponseCompletionHandler() {
            callback()
            return
        }
        navigationPreloaderStates.withState(for: swiftKey()) { state in
            state.responseCallback = callback
        }
    }

    func waitForBody(_ callback: @escaping (WebCore.FragmentedSharedBuffer?) -> Void) {
        if !m_error.isNull() || !hasResponseCompletionHandler() {
            callback(nil)
            return
        }
        assert(!m_response.isNull())
        navigationPreloaderStates.withState(for: swiftKey()) { state in
            state.bodyCallback = callback
        }
        var handler = takeResponseCompletionHandler()
        handler(.Use)
    }

    @cxx
    @implementation
    func convertToDownload(
        _ downloadID: WebKit.DownloadID,
        _ request: WebCore.ResourceRequest,
        _ response: WebCore.ResourceResponse
    ) -> Bool {
        guard hasResponseCompletionHandler() else {
            return false
        }
        let networkLoad = navigationPreloaderStates.withState(for: swiftKey()) { state -> WebKit.NetworkLoad? in
            let load = state.networkLoad
            state.networkLoad = nil
            return load
        }
        guard let networkLoad else {
            return false
        }
        Self.convertNetworkLoadToDownloadForSwift(
            downloadID,
            networkLoad,
            consuming: takeResponseCompletionHandler(),
            request,
            response
        )
        return true
    }
}

// MARK: - ServiceWorkerDownloadTask

extension WebKit.ServiceWorkerDownloadTask {
    @cxx
    @implementation
    func startListeningForIPC() {
        if let connection = m_serviceWorkerConnection.get()?.ipcConnection() {
            setMessageReceiver(connection, true)
        }
    }

    @cxx
    @implementation
    func close() {
        if let serviceWorkerConnection = m_serviceWorkerConnection.get() {
            setMessageReceiver(serviceWorkerConnection.ipcConnection(), false)
            serviceWorkerConnection.unregisterDownload(self)
            m_serviceWorkerConnection = .init()
        }
    }

    @cxx
    @implementation
    override func cancel() {
        dispatchTask(
            false,
            .init { [self] in
                m_downloadFile = WTF.FileSystemImpl.FileHandle()
            }
        )

        if let sandboxExtension = m_sandboxExtension.get() {
            m_sandboxExtension = .init()
            sandboxExtension.revoke()
        }

        if let connection = m_serviceWorkerConnection.get()?.ipcConnection() {
            WebKit.WebSWServerToContextConnection.WebSWContextManagerConnectionMessages.cancelFetch(
                on: connection,
                to: 0,
                serverConnectionIdentifier: IPCTypes.ProcessIdentifier(m_serverConnectionIdentifier),
                serviceWorkerIdentifier: IPCTypes.ServiceWorkerIdentifier(m_serviceWorkerIdentifier),
                fetchIdentifier: IPCTypes.FetchIdentifier(m_fetchIdentifier)
            )
        }

        m_state = .Completed
        close()
    }

    @cxx
    @implementation
    override func resume() {
        m_state = .Running
    }

    @cxx
    @implementation
    func swiftSetPendingDownloadLocation(_ filename: WTF.String, _ allowOverwrite: Bool) {
        if networkSession() == nil {
            dispatchTask(
                false,
                .init { [self] in
                    didFailDownload(nil)
                }
            )
            return
        }

        let isolatedFilename = filename.isolatedCopy()
        dispatchTask(
            false,
            .init { [self] in
                if allowOverwrite && WTF.FileSystemImpl.fileExists(isolatedFilename) {
                    if !WTF.FileSystemImpl.deleteFile(isolatedFilename) {
                        didFailDownload(nil)
                        return
                    }
                }
                m_downloadFile = WTF.FileSystemImpl.openFile(isolatedFilename, .Truncate)
                if !m_downloadFile.isValid() {
                    didFailDownload(nil)
                }
            }
        )
    }

    @cxx
    @implementation
    func start() {
        assert(m_state != .Completed)

        guard let connection = m_serviceWorkerConnection.get()?.ipcConnection() else {
            dispatchTask(
                false,
                .init { [self] in
                    didFailDownload(nil)
                }
            )
            return
        }

        WebKit.WebSWServerToContextConnection.WebSWContextManagerConnectionMessages.convertFetchToDownload(
            on: connection,
            to: 0,
            serverConnectionIdentifier: IPCTypes.ProcessIdentifier(m_serverConnectionIdentifier),
            serviceWorkerIdentifier: IPCTypes.ServiceWorkerIdentifier(m_serviceWorkerIdentifier),
            identifier: IPCTypes.FetchIdentifier(m_fetchIdentifier)
        )

        m_state = .Running

        guard let session = networkSession() else {
            return
        }
        createAndRegisterDownload(session)
    }

    @cxx
    @implementation
    func didReceiveData(_ data: IPC.SharedBufferReference) {
        if !m_downloadFile.isValid() {
            return
        }
        guard let buffer = data.unsafeBuffer().get(),
            let bytesWritten = writeToDownloadFile(buffer).value,
            bytesWritten == UInt64(data.size())
        else {
            didFailDownload(nil)
            return
        }

        dispatchTask(
            true,
            .init { [self] in
                m_downloadBytesWritten &+= bytesWritten
                if let downloadID = pendingDownloadID().value,
                    let download = WebKit.ServiceWorkerDownloadTask.downloadForID(downloadID)
                {
                    let expected = max(m_expectedContentLength.value ?? 0, m_downloadBytesWritten)
                    download.didReceiveData(bytesWritten, m_downloadBytesWritten, expected)
                }
            }
        )
    }

    @cxx
    @implementation
    func didReceiveFormData(_ formData: IPC.FormDataReference) {
        // FIXME: Support writing formData in downloads.
        WebKit.LogChannel.ServiceWorker().releaseLog.error("ServiceWorkerDownloadTask::didReceiveFormData not implemented")
        didFailDownload(nil)
    }

    @cxx
    @implementation
    func didFinish() {
        m_downloadFile = WTF.FileSystemImpl.FileHandle()
        dispatchTask(
            true,
            .init { [self] in
                m_state = .Completed
                close()

                let download = pendingDownloadID().value
                    .flatMap {
                        WebKit.ServiceWorkerDownloadTask.downloadForID($0)
                    }
                finishDownloadWithSandboxExtension(download)

                notifyClientDidCompleteWithError(WebCore.ResourceError())
            }
        )
    }

    @cxx
    @implementation
    func didFail(_ error: WebCore.ResourceError) {
        didFailDownload(error)
    }

    private func didFailDownload(_ error: WebCore.ResourceError?) {
        m_downloadFile = WTF.FileSystemImpl.FileHandle()
        let copiedError = error?.isolatedCopy()
        dispatchTask(
            true,
            .init { [self] in
                if m_state == .Completed {
                    return
                }

                m_state = .Completed
                close()

                if let sandboxExtension = m_sandboxExtension.get() {
                    m_sandboxExtension = .init()
                    sandboxExtension.revoke()
                }

                let resourceError = copiedError ?? cancelledErrorForFirstRequest()
                if let downloadID = pendingDownloadID().value, let download = Self.downloadForID(downloadID) {
                    Self.failDownload(download, resourceError)
                }

                notifyClientDidCompleteWithError(resourceError)
            }
        )
    }
}

// MARK: - BackgroundFetchLoad

extension WebKit.BackgroundFetchLoad {
    private var logPrefix: Swift.String {
        "\(swiftKey()) - BackgroundFetchLoad::"
    }

    @cxx
    @implementation
    func swiftStart(
        _ networkProcess: WebKit.NetworkProcess,
        _ request: WebCore.BackgroundFetchRequest,
        _ responseDataSize: Int
    ) {
        let reqURL = m_request.urlCopy()
        if !reqURL.protocolIsInHTTPFamily() {
            didFinish(
                WebCore.ResourceError(
                    WTF.String(),
                    0,
                    reqURL,
                    WTF.String("URL is not HTTP(S)"),
                    .Cancellation
                )
            )
            return
        }

        if responseDataSize != 0 {
            m_request.setHTTPHeaderField(.Range, WTF.String("bytes=\(responseDataSize)-"))
        }

        m_networkLoadChecker.get().enableContentExtensionsCheck()
        if let csp = Optional(fromCxx: request.cspResponseHeaders.asOptional()) {
            m_networkLoadChecker.get().setCSPResponseHeaders(consuming: csp)
        }

        startNetworkLoadCheck(networkProcess)
    }

    @cxx
    @implementation
    func abort() {
        guard let task = m_task.get() else {
            return
        }
        task.clearClient()
        task.cancel()
        m_task = .init()
    }

    @cxx
    @implementation
    func didFinish(_ error: WebCore.ResourceError) {
        if hasClient() {
            protectedClient().get().didFinish(error)
        }
    }

    @cxx
    @implementation
    func loadRequest(_ networkProcess: WebKit.NetworkProcess, _ request: WebCore.ResourceRequest) {
        WebKit.LogChannel.Network().releaseLog.log("\(self.logPrefix, privacy: .public)startNetworkLoad")
        guard let networkSession = networkProcess.networkSession(m_sessionID) else {
            return
        }

        var loadParameters = WebKit.NetworkLoadParameters()
        loadParameters.request = request
        loadParameters.topOrigin = .init(checkerTopOrigin().get())
        loadParameters.sourceOrigin = .init(checkerOrigin().get())
        loadParameters.storedCredentialsPolicy = checkerOptions().credentials == .Include ? .Use : .DoNotUse
        loadParameters.clientCredentialPolicy = .CannotAskClientForCredentials

        let task = createDataTask(networkSession, loadParameters).get()
        m_task = .init(task)
        task.resume()
    }

    @cxx
    @implementation
    func swiftValidateRedirectionRequest(_ request: WebCore.ResourceRequest) -> WebCore.ResourceRequest {
        let reqURL = request.urlCopy()
        if !reqURL.protocolIsInHTTPFamily() {
            didFinish(
                WebCore.ResourceError(
                    WTF.String(),
                    0,
                    reqURL,
                    WTF.String("Redirection to URL with a scheme that is not HTTP(S)"),
                    .AccessControl
                )
            )
            return WebCore.ResourceRequest()
        }
        return request
    }

    @cxx
    @implementation
    func swiftDidReceiveChallenge(
        _ challenge: WebCore.AuthenticationChallenge,
        _ negotiatedLegacyTLS: WebKit.NegotiatedLegacyTLS,
        _ completionHandler: ChallengeHandlerArgument
    ) {
        WebKit.LogChannel.Network().releaseLog.log("\(self.logPrefix, privacy: .public)didReceiveChallenge")
        if Self.isServerTrustEvaluation(challenge) {
            forwardServerTrustChallenge(challenge, negotiatedLegacyTLS, completionHandler)
            return
        }

        var handler = completionHandler.take()
        let weakThis = weakPtrForSwift()
        handler(.Cancel, WebCore.Credential())
        if weakThis.get() == nil {
            return
        }
        didFinish(
            WebCore.ResourceError(
                WTF.String(),
                0,
                currentURLValue(),
                WTF.String("Failed HTTP authentication"),
                .AccessControl
            )
        )
    }

    @cxx
    @implementation
    func swiftDidReceiveResponse(
        _ response: WebCore.ResourceResponse,
        _ completionHandler: ResponseHandlerArgument
    ) {
        #if hasFeature(Embedded)
        let httpStatusCode = WebKit.httpStatusCodeForSwiftEmbedded(response)
        #else
        let httpStatusCode = response.httpStatusCode()
        #endif
        WebKit.LogChannel.Network().releaseLog
            .log("\(self.logPrefix, privacy: .public)didReceiveResponse - httpStatusCode=\(httpStatusCode)")

        var handler = completionHandler.take()
        var mutableResponse = response
        let error = m_networkLoadChecker.get().validateResponse(m_request, &mutableResponse)
        if !error.isNull() {
            WebKit.LogChannel.Network().releaseLog
                .log(
                    "\(self.logPrefix, privacy: .public)didReceiveResponse: NetworkLoadChecker::validateResponse returned an error (error.domain=\(WebKit.ServiceWorkerFetchTask.errorDomainValue(error).description, privacy: .public), error.code=\(error.errorCode()))"
                )
            let weakThis = weakPtrForSwift()
            handler(.Ignore)
            if weakThis.get() != nil {
                didFinish(error)
            }
            return
        }

        let weakThis = weakPtrForSwift()
        handler(.Use)
        if weakThis.get() != nil {
            if hasClient() {
                protectedClient().get().didReceiveResponse(consuming: mutableResponse)
            }
        }
    }

    @cxx
    @implementation
    func didReceiveData(_ data: borrowing WebCore.SharedBuffer) {
        WebKit.LogChannel.Network().releaseLog.log("\(self.logPrefix, privacy: .public)didReceiveData")
        if hasClient() {
            protectedClient().get().didReceiveResponseBodyChunk(data)
        }
    }

    @cxx
    @implementation
    func swiftDidCompleteWithError(_ error: WebCore.ResourceError) {
        if error.isNull() {
            WebKit.LogChannel.Network().releaseLog.log("\(self.logPrefix, privacy: .public)didComplete")
        } else {
            WebKit.LogChannel.Network().releaseLog
                .log("\(self.logPrefix, privacy: .public)didCompleteWithError, error_code=\(error.errorCode())")
        }
        didFinish(error)
    }

    @cxx
    @implementation
    func didSendData(_ totalBytesSent: UInt64, _ totalBytesExpectedToSend: UInt64) {
        if hasClient() {
            protectedClient().get().didSendData(totalBytesSent)
        }
    }

    @cxx
    @implementation
    func wasBlocked() {
        WebKit.LogChannel.Network().releaseLog.log("\(self.logPrefix, privacy: .public)wasBlocked")
        didFinish(WebKit.blockedError(WebCore.ResourceRequest(consuming: currentURLValue())))
    }

    @cxx
    @implementation
    func cannotShowURL() {
        WebKit.LogChannel.Network().releaseLog.log("\(self.logPrefix, privacy: .public)cannotShowURL")
        didFinish(WebKit.cannotShowURLError(WebCore.ResourceRequest(consuming: currentURLValue())))
    }

    @cxx
    @implementation
    func wasBlockedByRestrictions() {
        WebKit.LogChannel.Network().releaseLog.log("\(self.logPrefix, privacy: .public)wasBlockedByRestrictions")
        didFinish(WebKit.wasBlockedByRestrictionsError(WebCore.ResourceRequest(consuming: currentURLValue())))
    }

    @cxx
    @implementation
    func wasBlockedByDisabledFTP() {
        WebKit.LogChannel.Network().releaseLog.log("\(self.logPrefix, privacy: .public)wasBlockedByDisabledFTP")
        didFinish(WebKit.ftpDisabledError(WebCore.ResourceRequest(consuming: currentURLValue())))
    }
}
