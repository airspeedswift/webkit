// Copyright (C) 2017-2026 Apple Inc. All rights reserved.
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

internal import Synchronization
internal import WebCore_Private.Core.BackgroundFetchInformation
internal import WebCore_Private.Core.BackgroundFetchOptions
internal import WebCore_Private.Core.BackgroundFetchRecordInformation
internal import WebCore_Private.Core.BackgroundFetchRequest
internal import WebCore_Private.Core.ClientOrigin
internal import WebCore_Private.Core.CookieChangeSubscription
internal import WebCore_Private.Core.Exception
internal import WebCore_Private.Core.ExceptionData
internal import WebCore_Private.Core.ExceptionOr
internal import WebCore_Private.Core.FetchOptions
internal import WebCore_Private.Core.HTTPHeaderNames
internal import WebCore_Private.Core.MIMETypeRegistry
internal import WebCore_Private.Core.MessageWithMessagePorts
internal import WebCore_Private.Core.NotificationData
internal import WebCore_Private.Core.ResourceError
internal import WebCore_Private.Core.ResourceResponse
internal import WebCore_Private.Core.RetrieveRecordsOptions
internal import WebCore_Private.Core.SWClientConnection
internal import WebCore_Private.Core.SWServerWorker
internal import WebCore_Private.Core.SecurityOriginData
internal import WebCore_Private.Core.ServiceWorkerClientData
internal import WebCore_Private.Core.ServiceWorkerJob
internal import WebCore_Private.Core.ServiceWorkerJobClient
internal import WebCore_Private.Core.ServiceWorkerJobData
internal import WebCore_Private.Core.ServiceWorkerProvider
internal import WebCore_Private.Core.ServiceWorkerRegistrationData
internal import WebCore_Private.Core.ServiceWorkerRegistrationKey
internal import WebCore_Private.Core.ServiceWorkerRoute
internal import WebCore_Private.Core.ServiceWorkerTypes
internal import WebCore_Private.Core.WorkerFetchResult
internal import WebCore_Private.Core.WorkerSWClientConnection
internal import wtf.Core.CurrentThread
internal import wtf.Core.MainThread
internal import wtf.Core.URL
internal import wtf.Core.text.WTFString

// Swift operators import every visible C++ operator of the same name; these modules define reference types that some of
// them name (rdar://192229293).
#if canImport(JavaScriptCore_Private) // Not a module outside Apple platforms, where the headers are textual.
internal import JavaScriptCore_Private.Cxx.DOMJITCallDOMGetterSnippet
internal import JavaScriptCore_Private.Cxx.Snippet
internal import JavaScriptCore_Private.Cxx.WasmCalleeGroup
internal import JavaScriptCore_Private.Cxx.WasmInstanceAnchor
internal import JavaScriptCore_Private.Cxx.WasmModule
internal import JavaScriptCore_Private.Cxx.WasmModuleDebugInfo
internal import JavaScriptCore_Private.Cxx.YarrInterpreter
#endif

private let nextWorkerRequestIdentifier = Atomic<UInt64>(1)

private func generateWorkerRequestIdentifier() -> UInt64 {
    nextWorkerRequestIdentifier.wrappingAdd(1, ordering: .relaxed).oldValue
}

// MARK: - ServiceWorkerJob

private let serviceWorkerJobStates = Mutex<[UInt64: Bool]>([:])

extension WebCore.ServiceWorkerJob {
    @cxx
    @implementation
    func destroySwiftState() {
        let key = m_swiftKey.toUInt64()
        serviceWorkerJobStates.withLock { _ = $0.removeValue(forKey: key) }
    }

    private var client: WebCore.ServiceWorkerJobClient? {
        hasClient() ? protectedClient().get() : nil
    }

    private func markCompletedAndAssertThread() {
        let key = m_swiftKey.toUInt64()
        serviceWorkerJobStates.withLock { states in
            assert(states[key] != true)
            states[key] = true
        }
    }

    @cxx
    @implementation
    func failedWithException(_ exception: WebCore.Exception) {
        markCompletedAndAssertThread()
        client?.jobFailedWithException(self, exception)
    }

    @cxx
    @implementation
    func resolvedWithRegistration(
        _ data: WebCore.ServiceWorkerRegistrationData,
        _ shouldNotifyWhenResolved: WebCore.ShouldNotifyWhenResolved
    ) {
        markCompletedAndAssertThread()
        client?.jobResolvedWithRegistration(self, consuming: data, shouldNotifyWhenResolved)
    }

    @cxx
    @implementation
    func resolvedWithUnregistrationResult(_ unregistrationResult: Bool) {
        markCompletedAndAssertThread()
        client?.jobResolvedWithUnregistrationResult(self, unregistrationResult)
    }

    @cxx
    @implementation
    func startScriptFetch(_ cachePolicy: WebCore.FetchOptionsCache) {
        let key = m_swiftKey.toUInt64()
        assert(serviceWorkerJobStates.withLock { $0[key] != true })
        client?.startScriptFetchForJob(self, cachePolicy)
    }

    /// Implements `validateServiceWorkerResponse(_:_:)`.
    @cxx
    @implementation
    public static func validateServiceWorkerResponse(
        _ jobData: WebCore.ServiceWorkerJobData,
        _ response: WebCore.ResourceResponse
    ) -> WebCore.ResourceError {
        let mimeType = response.mimeTypeCopy()
        let responseURL = response.urlCopy()
        if !WebCore.SWClientConnection.isSupportedJavaScriptMIMEType(mimeType) {
            return WebCore.ResourceError(
                WTF.String(WebCore.errorDomainWebKitInternal),
                0,
                responseURL,
                WTF.String("MIME Type is not a JavaScript MIME type")
            )
        }

        let scriptURL = jobData.scriptURL
        let scopeURL = jobData.scopeURL
        let serviceWorkerAllowed = response.httpHeaderField(.ServiceWorkerAllowed)
        var maxScopeString = WTF.String()
        if serviceWorkerAllowed.isNull() {
            let path = sqliteSwiftString(scriptURL.path().toString())
            if let slashIndex = path.lastIndex(of: "/") {
                maxScopeString = WTF.String(Swift.String(path[..<path.index(after: slashIndex)]))
            } else {
                maxScopeString = WTF.String("")
            }
        } else {
            let maxScope = makeURL(base: scriptURL, relative: serviceWorkerAllowed)
            if WebCore.SecurityOrigin.create(maxScope).get().isSameOriginAs(WebCore.SecurityOrigin.create(scriptURL).get()) {
                maxScopeString = maxScope.path().toString()
            }
        }

        let scopeString = sqliteSwiftString(scopeURL.path().toString())
        if maxScopeString.isNull() || !scopeString.hasPrefix(sqliteSwiftString(maxScopeString)) {
            return WebCore.ResourceError(
                WTF.String(WebCore.errorDomainWebKitInternal),
                0,
                responseURL,
                WTF.String("Scope URL should start with the given script URL")
            )
        }
        return WebCore.ResourceError()
    }

    @cxx
    @implementation
    func handleDidReceiveResponse(_ response: WebCore.ResourceResponse) {
        let key = m_swiftKey.toUInt64()
        assert(serviceWorkerJobStates.withLock { $0[key] != true })
        assert(hasScriptLoader())

        let error = Self.validateServiceWorkerResponse(m_jobData, response)
        if error.isNull() {
            return
        }

        if let loader = takeScriptLoader().get() {
            loader.cancel()
        }

        client?
            .jobFailedLoadingScript(
                self,
                error,
                consuming: WebCore.Exception(.SecurityError, WebCore.SWClientConnection.localizedDescription(error))
            )
    }

    @cxx
    @implementation
    func notifyFinished(_: WebCore.OptionalScriptExecutionContextIdentifier) {
        guard let scriptLoader = takeScriptLoader().get() else {
            assertionFailure("Missing scriptLoader")
            return
        }
        guard let client else {
            return
        }
        if !scriptLoader.failed() {
            client.jobFinishedLoadingScript(self, consuming: scriptLoader.fetchResult())
            return
        }
        let error = scriptLoader.errorCopy()
        assert(!error.isNull())
        let code: WebCore.ExceptionCode = error.isAccessControl() ? .SecurityError : .TypeError
        let urlString = sqliteSwiftString(scriptLoader.urlCopy().stringCopy())
        client.jobFailedLoadingScript(self, error, consuming: WebCore.Exception(code, WTF.String("Script \(urlString) load failed")))
    }

    @cxx
    @implementation
    func cancelPendingLoad() -> Bool {
        guard let loader = takeScriptLoader().get() else {
            return false
        }
        loader.cancel()
        return true
    }

    @cxx
    @implementation
    func isRegistering() -> Bool {
        let key = m_swiftKey.toUInt64()
        return serviceWorkerJobStates.withLock { $0[key] != true } && m_jobData.type == .Register
    }
}

// MARK: - SWClientConnection

private struct SWClientConnectionState {
    var scheduledJobSources: [UInt64: WebCore.ServiceWorkerOrClientIdentifier] = [:]
}

private let swClientConnectionStates = Mutex<[UInt64: SWClientConnectionState]>([:])

extension WebCore.SWClientConnection {
    fileprivate func swiftKey() -> UInt64 {
        m_swiftKey.toUInt64()
    }

    /// Implements `destroySwiftState()`.
    @cxx
    @implementation
    public func destroySwiftState() {
        swClientConnectionStates.withLock { _ = $0.removeValue(forKey: swiftKey()) }
    }

    /// Implements `scheduleJob(_:_:)`.
    @cxx
    @implementation
    public func scheduleJob(_ contextIdentifier: WebCore.ServiceWorkerOrClientIdentifier, _ jobData: WebCore.ServiceWorkerJobData) {
        let jobID = jobData.identifier().jobIdentifier.toUInt64()
        swClientConnectionStates.withLock { states in
            var state = states[swiftKey()] ?? SWClientConnectionState()
            let previous = state.scheduledJobSources.updateValue(contextIdentifier, forKey: jobID)
            assert(previous == nil)
            states[swiftKey()] = state
        }
        scheduleJobInServer(jobData)
    }

    private func lookupJobSource(
        _ jobIdentifier: WebCore.ServiceWorkerJobIdentifier,
        isJobComplete: Bool
    ) -> WebCore.ServiceWorkerOrClientIdentifier? {
        precondition(WTF.isMainThread())
        let jobID = jobIdentifier.toUInt64()
        return swClientConnectionStates.withLock { states in
            isJobComplete
                ? states[swiftKey()]?.scheduledJobSources.removeValue(forKey: jobID) : states[swiftKey()]?.scheduledJobSources[jobID]
        }
    }

    /// Implements `jobRejectedInServer(_:_:)`.
    @cxx
    @implementation
    public func jobRejectedInServer(_ jobIdentifier: WebCore.ServiceWorkerJobIdentifier, _ exceptionData: WebCore.ExceptionData) {
        guard let contextIdentifier = lookupJobSource(jobIdentifier, isJobComplete: true) else {
            return
        }
        let isolatedException = exceptionData.isolatedCopy()
        _ = Self.dispatchToJob(
            contextIdentifier,
            jobIdentifier,
            consuming: .init { job in
                job.get().failedWithException(isolatedException.toException())
            }
        )
    }

    /// Implements `registrationJobResolvedInServer(_:_:_:)`.
    @cxx
    @implementation
    public func registrationJobResolvedInServer(
        _ jobIdentifier: WebCore.ServiceWorkerJobIdentifier,
        _ registrationData: WebCore.ServiceWorkerRegistrationData,
        _ shouldNotifyWhenResolved: WebCore.ShouldNotifyWhenResolved
    ) {
        let registrationKey = registrationData.key
        let isPosted: Bool
        if let contextIdentifier = lookupJobSource(jobIdentifier, isJobComplete: true) {
            let isolatedData = WebCore.ServiceWorkerRegistrationData.isolatedCopyOf(registrationData)
            isPosted = Self.dispatchToJob(
                contextIdentifier,
                jobIdentifier,
                consuming: .init { job in
                    job.get().resolvedWithRegistration(isolatedData, shouldNotifyWhenResolved)
                }
            )
        } else {
            isPosted = false
        }
        if !isPosted && shouldNotifyWhenResolved == .Yes {
            didResolveRegistrationPromise(registrationKey)
        }
    }

    /// Implements `startScriptFetchForServer(_:_:_:)`.
    @cxx
    @implementation
    public func startScriptFetchForServer(
        _ jobIdentifier: WebCore.ServiceWorkerJobIdentifier,
        _ registrationKey: WebCore.ServiceWorkerRegistrationKey,
        _ cachePolicy: WebCore.FetchOptionsCache
    ) {
        let isPosted: Bool
        if let contextIdentifier = lookupJobSource(jobIdentifier, isJobComplete: false) {
            isPosted = Self.dispatchToJob(
                contextIdentifier,
                jobIdentifier,
                consuming: .init { job in
                    job.get().startScriptFetch(cachePolicy)
                }
            )
        } else {
            isPosted = false
        }
        if !isPosted {
            let scopeString = sqliteSwiftString(registrationKey.scopeCopy().stringCopy())
            let error = WebCore.ResourceError(
                WTF.String(WebCore.errorDomainWebKitInternal),
                0,
                WTF.URL(),
                WTF.String("Failed to fetch script for service worker with scope \(scopeString)")
            )
            finishFetchingScriptInServer(
                WebCore.ServiceWorkerJobDataIdentifier(connectionIdentifier: serverConnectionIdentifier(), jobIdentifier: jobIdentifier),
                registrationKey,
                .init(consuming: WebCore.workerFetchError(error))
            )
        }
    }

    /// Implements `dispatchMessageToServiceWorkerClient(_:_:_:_:_:)`.
    @cxx
    @implementation
    public func dispatchMessageToServiceWorkerClient(
        _ destinationContextIdentifier: WebCore.ScriptExecutionContextIdentifier,
        _ message: WebCore.MessageWithMessagePorts,
        _ sourceData: WebCore.ServiceWorkerData,
        _ sourceOrigin: WebCore.SecurityOriginData,
        _ messageDispatched: WebCore.CompletionHandlerCallingScopeArgument
    ) {
        Self.postMessageToClient(destinationContextIdentifier, message, sourceData, sourceOrigin, messageDispatched)
    }

    /// Implements `updateRegistrationState(_:_:_:)`.
    @cxx
    @implementation
    public func updateRegistrationState(
        _ identifier: WebCore.ServiceWorkerRegistrationIdentifier,
        _ state: WebCore.ServiceWorkerRegistrationState,
        _ serviceWorkerData: WebCore.OptionalServiceWorkerData
    ) {
        precondition(WTF.isMainThread())
        var update = Self.ContainerBroadcast()
        update.kind = .UpdateRegistrationState
        update.registrationIdentifier = identifier
        update.registrationState = state
        update.serviceWorkerData = serviceWorkerData
        Self.broadcastContainerUpdate(false, update)
    }

    /// Implements `updateWorkerState(_:_:)`.
    @cxx
    @implementation
    public func updateWorkerState(_ identifier: WebCore.ServiceWorkerIdentifier, _ state: WebCore.ServiceWorkerState) {
        precondition(WTF.isMainThread())
        var update = Self.ContainerBroadcast()
        update.kind = .UpdateWorkerState
        update.workerIdentifier = identifier
        update.workerState = state
        Self.broadcastContainerUpdate(false, update)
    }

    /// Implements `fireUpdateFoundEvent(_:)`.
    @cxx
    @implementation
    public func fireUpdateFoundEvent(_ identifier: WebCore.ServiceWorkerRegistrationIdentifier) {
        precondition(WTF.isMainThread())
        var update = Self.ContainerBroadcast()
        update.kind = .FireUpdateFoundEvent
        update.registrationIdentifier = identifier
        Self.broadcastContainerUpdate(false, update)
    }

    /// Implements `setRegistrationLastUpdateTime(_:_:)`.
    @cxx
    @implementation
    public func setRegistrationLastUpdateTime(_ identifier: WebCore.ServiceWorkerRegistrationIdentifier, _ lastUpdateTime: WTF.WallTime) {
        precondition(WTF.isMainThread())
        var update = Self.ContainerBroadcast()
        update.kind = .SetRegistrationLastUpdateTime
        update.registrationIdentifier = identifier
        update.lastUpdateTime = lastUpdateTime
        Self.broadcastContainerUpdate(false, update)
    }

    /// Implements `setRegistrationUpdateViaCache(_:_:)`.
    @cxx
    @implementation
    public func setRegistrationUpdateViaCache(
        _ identifier: WebCore.ServiceWorkerRegistrationIdentifier,
        _ updateViaCache: WebCore.ServiceWorkerUpdateViaCache
    ) {
        precondition(WTF.isMainThread())
        var update = Self.ContainerBroadcast()
        update.kind = .SetRegistrationUpdateViaCache
        update.registrationIdentifier = identifier
        update.updateViaCache = updateViaCache
        Self.broadcastContainerUpdate(false, update)
    }

    /// Implements `updateBackgroundFetchRegistration(_:)`.
    @cxx
    @implementation
    public func updateBackgroundFetchRegistration(_ information: WebCore.BackgroundFetchInformation) {
        var update = Self.ContainerBroadcast()
        update.kind = .UpdateBackgroundFetchRegistration
        update.backgroundFetchInformation = .init(information)
        Self.broadcastContainerUpdate(true, update)
    }

    /// Implements `notifyClientsOfControllerChange(_:_:)`.
    @cxx
    @implementation
    public func notifyClientsOfControllerChange(
        _ contextIdentifiers: WebCore.ScriptExecutionContextIdentifierSet,
        _ newController: WebCore.OptionalServiceWorkerData
    ) {
        precondition(WTF.isMainThread())
        let identifiers = copy contextIdentifiers
        assert(!identifiers.isEmpty())
        for clientIdentifier in identifiers {
            Self.updateControllerForClient(clientIdentifier, newController)
        }
    }

    /// Implements `clearPendingJobs()`.
    @cxx
    @implementation
    public func clearPendingJobs() {
        precondition(WTF.isMainThread())
        let jobSources = swClientConnectionStates.withLock { states -> [UInt64: WebCore.ServiceWorkerOrClientIdentifier] in
            let current = states[swiftKey()]?.scheduledJobSources ?? [:]
            states[swiftKey()]?.scheduledJobSources = [:]
            return current
        }
        for (rawJobID, contextIdentifier) in jobSources {
            let jobIdentifier = WebCore.ServiceWorkerJobIdentifier(rawJobID)
            let internalError = WebCore.ExceptionData(code: .TypeError, message: WTF.String("Internal error")).isolatedCopy()
            _ = Self.dispatchToJob(
                contextIdentifier,
                jobIdentifier,
                consuming: .init { job in
                    job.get().failedWithException(internalError.toException())
                }
            )
        }
    }

    /// Implements `registerServiceWorkerClients()`.
    @cxx
    @implementation
    public func registerServiceWorkerClients() {
        var update = Self.ContainerBroadcast()
        update.kind = .RegisterServiceWorkerClients
        Self.broadcastContainerUpdate(false, update)
    }

    #if ENABLE_CONTENT_EXTENSIONS
    /// Implements `reportNetworkUsageToWorkerClient(_:_:)`.
    @cxx
    @implementation
    public func reportNetworkUsageToWorkerClient(
        _ destinationContextIdentifier: WebCore.ScriptExecutionContextIdentifier,
        _ bytesTransferredOverNetworkDelta: UInt64
    ) {
        Self.reportNetworkUsageToDocument(destinationContextIdentifier, bytesTransferredOverNetworkDelta)
    }
    #endif
}

// MARK: - WorkerSWClientConnection

/// Single-owner box for a move-only C++ handler or value.
private final class CallbackBox<Handler: ~Copyable> {
    private var handler: Handler?

    init(_ handler: consuming Handler) { self.handler = Optional(consume handler) }
    func take() -> Handler? { handler.take() }
    func takeAndCall(_ body: (inout Handler) -> Void) {
        if var h = handler.take() {
            body(&h)
        }
    }
    func withMutableHandler(_ body: (inout Handler) -> Void) {
        if var h = handler.take() {
            body(&h)
            handler = Optional(consume h)
        }
    }
}

private enum PendingWorkerCallback {
    case matchRegistration(CallbackBox<WebCore.SWClientConnection.RegistrationCallback>)
    case getRegistrations(CallbackBox<WebCore.SWClientConnection.GetRegistrationsCallback>)
    case whenRegistrationReady(CallbackBox<WebCore.SWClientConnection.WhenRegistrationReadyCallback>)
    case unregister(CallbackBox<WebCore.SWClientConnection.UnsubscribeFromPushServiceCallback>)
    case subscribeToPushService(CallbackBox<WebCore.SWClientConnection.SubscribeToPushServiceCallback>)
    case unsubscribeFromPushService(CallbackBox<WebCore.SWClientConnection.UnsubscribeFromPushServiceCallback>)
    case getPushSubscription(CallbackBox<WebCore.SWClientConnection.GetPushSubscriptionCallback>)
    case getPushPermissionState(CallbackBox<WebCore.SWClientConnection.GetPushPermissionStateCallback>)
    #if ENABLE_NOTIFICATION_EVENT
    case getNotifications(CallbackBox<WebCore.SWClientConnection.GetNotificationsCallback>)
    #endif
    case voidCallback(CallbackBox<WebCore.SWClientConnection.ExceptionOrVoidCallback>)
    case navigationPreloadState(CallbackBox<WebCore.SWClientConnection.ExceptionOrNavigationPreloadStateCallback>)
    case backgroundFetchInformation(CallbackBox<WebCore.SWClientConnection.ExceptionOrBackgroundFetchInformationCallback>)
    case backgroundFetchIdentifiers(CallbackBox<WebCore.SWClientConnection.BackgroundFetchIdentifiersCallback>)
    case abortBackgroundFetch(CallbackBox<WebCore.SWClientConnection.AbortBackgroundFetchCallback>)
    case matchBackgroundFetch(CallbackBox<WebCore.SWClientConnection.MatchBackgroundFetchCallback>)
    case retrieveRecordResponse(CallbackBox<WebCore.SWClientConnection.RetrieveRecordResponseCallback>)
    case retrieveRecordResponseBody(CallbackBox<WebCore.SWClientConnection.RetrieveRecordResponseBodyCallback>)
    case cookieChangeSubscriptions(CallbackBox<WebCore.SWClientConnection.ExceptionOrCookieChangeSubscriptionsCallback>)

    func abortForContextStopped() {
        switch self {
        case .matchRegistration(let box): box.takeAndCall { $0.callAsFunction(consuming: .init()) }
        case .getRegistrations(let box): box.takeAndCall { $0.callAsFunction(consuming: .init()) }
        case .whenRegistrationReady: break // Matches C++: dropped without invocation on teardown.
        case .unregister(let box):
            box.takeAndCall { $0.callAsFunction(consuming: .init(consuming: WebCore.Exception(.TypeError, WTF.String("context stopped")))) }
        case .subscribeToPushService(let box):
            box.takeAndCall {
                $0.callAsFunction(consuming: .init(consuming: WebCore.Exception(.AbortError, WTF.String("context stopped"))))
            }
        case .unsubscribeFromPushService(let box):
            box.takeAndCall {
                $0.callAsFunction(consuming: .init(consuming: WebCore.Exception(.AbortError, WTF.String("context stopped"))))
            }
        case .getPushSubscription(let box):
            box.takeAndCall {
                $0.callAsFunction(consuming: .init(consuming: WebCore.Exception(.AbortError, WTF.String("context stopped"))))
            }
        case .getPushPermissionState(let box):
            box.takeAndCall {
                $0.callAsFunction(consuming: .init(consuming: WebCore.Exception(.AbortError, WTF.String("context stopped"))))
            }
        #if ENABLE_NOTIFICATION_EVENT
        case .getNotifications(let box):
            box.takeAndCall {
                $0.callAsFunction(consuming: .init(consuming: WebCore.Exception(.AbortError, WTF.String("context stopped"))))
            }
        #endif
        case .voidCallback(let box):
            box.takeAndCall {
                $0.callAsFunction(consuming: .init(consuming: WebCore.Exception(.AbortError, WTF.String("context stopped"))))
            }
        case .navigationPreloadState(let box):
            box.takeAndCall {
                $0.callAsFunction(consuming: .init(consuming: WebCore.Exception(.AbortError, WTF.String("context stopped"))))
            }
        case .backgroundFetchInformation(let box):
            box.takeAndCall {
                $0.callAsFunction(consuming: .init(consuming: WebCore.Exception(.AbortError, WTF.String("context stopped"))))
            }
        case .backgroundFetchIdentifiers(let box): box.takeAndCall { $0.callAsFunction(consuming: .init()) }
        case .abortBackgroundFetch(let box):
            // Complete pending abortBackgroundFetch callbacks when the worker context stops.
            box.takeAndCall { $0.callAsFunction(false) }
        case .matchBackgroundFetch(let box): box.takeAndCall { $0.callAsFunction(consuming: .init()) }
        case .retrieveRecordResponse(let box):
            box.takeAndCall {
                $0.callAsFunction(consuming: .init(consuming: WebCore.Exception(.AbortError, WTF.String("context stopped"))))
            }
        case .retrieveRecordResponseBody(let box):
            let err = WebCore.ResourceError(WTF.String(WebCore.errorDomainWebKitInternal), 0, WTF.URL(), WTF.String("context stopped"))
            box.takeAndCall { $0.callAsFunction(consuming: WTF.makeUnexpected(err)) }
        case .cookieChangeSubscriptions(let box):
            box.takeAndCall {
                $0.callAsFunction(consuming: .init(consuming: WebCore.Exception(.AbortError, WTF.String("context stopped"))))
            }
        }
    }
}

// MARK: - Worker <-> Main Typed Channels

/// Lock-guarded storage for WorkerSWClientConnection's pending callbacks and cross-thread handoff tables.
///
/// - workerCallbacks: inserted/removed/drained on the owning worker thread.
/// - pendingMainRequests: inserted on a worker thread, taken once on the main thread.
/// - pendingWorkerReplies: inserted on the main thread, taken once on the owning worker thread.
/// - pendingSyncRequests / pendingSyncResults: inserted on a worker thread, executed on the main thread,
///   result taken on the waiting worker thread.
private final class WorkerSWChannelState: Sendable {
    struct Locked: ~Copyable, ~Sendable {
        private var workerCallbacks: [UInt64: [UInt64: PendingWorkerCallback]] = [:]
        private var pendingMainRequests: [UInt64: WorkerToMainRequest] = [:]
        private var pendingWorkerReplies: [UInt64: MainToWorkerReply] = [:]
        private var pendingSyncRequests: [UInt64: WorkerToMainSyncRequest] = [:]
        private var pendingSyncResults: [UInt64: WebCore.SWServerConnectionIdentifier] = [:]

        mutating func insertCallback(connectionKey: UInt64, requestID: UInt64, _ callback: PendingWorkerCallback) {
            workerCallbacks[connectionKey, default: [:]][requestID] = callback
        }

        mutating func takeCallback(connectionKey: UInt64, requestID: UInt64) -> PendingWorkerCallback? {
            workerCallbacks[connectionKey]?.removeValue(forKey: requestID)
        }

        func peekCallback(connectionKey: UInt64, requestID: UInt64) -> PendingWorkerCallback? {
            workerCallbacks[connectionKey]?[requestID]
        }

        mutating func drainConnection(_ connectionKey: UInt64) -> [PendingWorkerCallback] {
            guard let map = workerCallbacks.removeValue(forKey: connectionKey) else { return [] }
            return Array(map.values)
        }

        mutating func insertMainRequest(_ requestID: UInt64, _ request: WorkerToMainRequest) {
            pendingMainRequests[requestID] = request
        }

        mutating func takeMainRequest(_ requestID: UInt64) -> WorkerToMainRequest? {
            pendingMainRequests.removeValue(forKey: requestID)
        }

        mutating func insertWorkerReply(_ replyID: UInt64, _ reply: MainToWorkerReply) {
            pendingWorkerReplies[replyID] = reply
        }

        mutating func takeWorkerReply(_ replyID: UInt64) -> MainToWorkerReply? {
            pendingWorkerReplies.removeValue(forKey: replyID)
        }

        mutating func insertSyncRequest(_ requestID: UInt64, _ request: WorkerToMainSyncRequest) {
            pendingSyncRequests[requestID] = request
        }

        mutating func takeSyncRequest(_ requestID: UInt64) -> WorkerToMainSyncRequest? {
            pendingSyncRequests.removeValue(forKey: requestID)
        }

        mutating func setSyncResult(_ requestID: UInt64, _ identifier: WebCore.SWServerConnectionIdentifier) {
            pendingSyncResults[requestID] = identifier
        }

        mutating func takeSyncResult(_ requestID: UInt64) -> WebCore.SWServerConnectionIdentifier? {
            pendingSyncResults.removeValue(forKey: requestID)
        }
    }

    private let storage = Mutex<Locked>(Locked())

    func withLock<Result: Sendable>(_ body: (inout Locked) -> Result) -> Result {
        storage.withLock { state in
            body(&state)
        }
    }
}

extension WorkerSWChannelState: CustomReflectable {
    var customMirror: Mirror { Mirror(self, children: []) }
}

private let workerSWChannelState = WorkerSWChannelState()

private enum WorkerVoidRequestKind {
    case enableNavigationPreload
    case disableNavigationPreload
    case setNavigationPreloadHeaderValue
    case addCookieChangeSubscriptions
    case removeCookieChangeSubscriptions
}

private enum WorkerToMainRequest {
    case matchRegistration(UInt64, UInt64, WebCore.SecurityOriginData, WTF.URL)
    case getRegistrations(UInt64, UInt64, WebCore.SecurityOriginData, WTF.URL)
    case whenRegistrationReady(UInt64, UInt64, WebCore.SecurityOriginData, WTF.URL)
    case addServiceWorkerRegistrationInServer(WebCore.ServiceWorkerRegistrationIdentifier)
    case removeServiceWorkerRegistrationInServer(WebCore.ServiceWorkerRegistrationIdentifier)
    case didResolveRegistrationPromise(WebCore.ServiceWorkerRegistrationKey)
    case registerServiceWorkerClient(
        WebCore.ClientOrigin,
        WebCore.ServiceWorkerClientData,
        WebCore.OptionalServiceWorkerRegistrationIdentifier,
        Swift.String
    )
    case unregisterServiceWorkerClient(WebCore.ScriptExecutionContextIdentifier)
    case finishFetchingScriptInServer(
        WebCore.ServiceWorkerJobDataIdentifier,
        WebCore.ServiceWorkerRegistrationKey,
        CallbackBox<WebCore.WorkerFetchResult>
    )
    case scheduleJob(WebCore.ServiceWorkerOrClientIdentifier, WebCore.ServiceWorkerJobData)
    case scheduleUnregisterJobInServer(UInt64, UInt64, WebCore.ServiceWorkerRegistrationIdentifier, WebCore.ServiceWorkerOrClientIdentifier)
    case subscribeToPushService(UInt64, UInt64, WebCore.ServiceWorkerRegistrationIdentifier, [UInt8])
    case unsubscribeFromPushService(UInt64, UInt64, WebCore.ServiceWorkerRegistrationIdentifier, WebCore.PushSubscriptionIdentifier)
    case getPushSubscription(UInt64, UInt64, WebCore.ServiceWorkerRegistrationIdentifier)
    case getPushPermissionState(UInt64, UInt64, WebCore.ServiceWorkerRegistrationIdentifier)
    #if ENABLE_NOTIFICATION_EVENT
    case getNotifications(UInt64, UInt64, WTF.URL, Swift.String)
    #endif
    case voidRequest(
        UInt64,
        UInt64,
        WorkerVoidRequestKind,
        WebCore.ServiceWorkerRegistrationIdentifier,
        Swift.String,
        WebCore.SWClientConnection.CookieChangeSubscriptionVector
    )
    case getNavigationPreloadState(UInt64, UInt64, WebCore.ServiceWorkerRegistrationIdentifier)
    case startBackgroundFetch(
        UInt64,
        UInt64,
        WebCore.ServiceWorkerRegistrationIdentifier,
        Swift.String,
        WebCore.SWClientConnection.BackgroundFetchRequestVector,
        WebCore.BackgroundFetchOptions
    )
    case backgroundFetchInformation(UInt64, UInt64, WebCore.ServiceWorkerRegistrationIdentifier, Swift.String)
    case backgroundFetchIdentifiers(UInt64, UInt64, WebCore.ServiceWorkerRegistrationIdentifier)
    case abortBackgroundFetch(UInt64, UInt64, WebCore.ServiceWorkerRegistrationIdentifier, Swift.String)
    case matchBackgroundFetch(UInt64, UInt64, WebCore.ServiceWorkerRegistrationIdentifier, Swift.String, WebCore.RetrieveRecordsOptions)
    case retrieveRecordResponse(UInt64, UInt64, WebCore.BackgroundFetchRecordIdentifier)
    case retrieveRecordResponseBody(UInt64, UInt64, WebCore.BackgroundFetchRecordIdentifier)
    case cookieChangeSubscriptions(UInt64, UInt64, WebCore.ServiceWorkerRegistrationIdentifier)
}

private enum MainToWorkerReply {
    case matchRegistration(UInt64, WebCore.SWClientConnection.OptionalServiceWorkerRegistrationData)
    case getRegistrations(UInt64, WebCore.ServiceWorkerRegistrationDataVector)
    case whenRegistrationReady(UInt64, WebCore.ServiceWorkerRegistrationData)
    case exceptionOrBool(UInt64, WebCore.SWClientConnection.ExceptionOrBool)
    case subscribeToPushService(UInt64, WebCore.SWClientConnection.ExceptionOrPushSubscriptionData)
    case getPushSubscription(UInt64, WebCore.SWClientConnection.ExceptionOrOptionalPushSubscriptionData)
    case getPushPermissionState(UInt64, WebCore.SWClientConnection.ExceptionOrPushPermissionState)
    #if ENABLE_NOTIFICATION_EVENT
    case getNotifications(UInt64, WebCore.SWClientConnection.ExceptionOrNotificationDataVector)
    #endif
    case exceptionOrVoid(UInt64, WebCore.SWClientConnection.ExceptionOrVoid)
    case navigationPreloadState(UInt64, WebCore.SWClientConnection.ExceptionOrNavigationPreloadState)
    case backgroundFetchInformation(UInt64, WebCore.SWClientConnection.ExceptionOrOptionalBackgroundFetchInformation)
    case backgroundFetchIdentifiers(UInt64, WebCore.ServiceWorkerStringVector)
    case abortBackgroundFetch(UInt64, Bool)
    case matchBackgroundFetch(UInt64, WebCore.SWClientConnection.BackgroundFetchRecordInformationVector)
    case retrieveRecordResponse(UInt64, CallbackBox<WebCore.SWClientConnection.ExceptionOrResourceResponseData>)
    case retrieveRecordResponseBody(UInt64, WebCore.SharedBuffer?, WebCore.ResourceError)
    case cookieChangeSubscriptions(UInt64, WebCore.SWClientConnection.ExceptionOrCookieChangeSubscriptionVector)
}

/// Single Main -> Worker typed channel hop.
private func sendToWorkerThread(_ connectionKey: UInt64, _ reply: MainToWorkerReply) {
    let replyID = generateWorkerRequestIdentifier()
    workerSWChannelState.withLock { $0.insertWorkerReply(replyID, reply) }
    if !WebCore.WorkerSWClientConnection.scheduleReplyDelivery(connectionKey, replyID) {
        workerSWChannelState.withLock { _ = $0.takeWorkerReply(replyID) }
    }
}

private func takePendingCallback(_ connectionKey: UInt64, _ requestID: UInt64) -> PendingWorkerCallback? {
    var taken: PendingWorkerCallback?
    workerSWChannelState.withLock { taken = $0.takeCallback(connectionKey: connectionKey, requestID: requestID) }
    return taken
}

private func deliverReplyOnWorkerThread(connectionKey: UInt64, reply: MainToWorkerReply) {
    switch reply {
    case .retrieveRecordResponseBody(let requestID, let buffer, let error):
        let isTerminal = !error.isNull() || buffer == nil
        var entry: PendingWorkerCallback?
        workerSWChannelState.withLock {
            entry =
                isTerminal
                ? $0.takeCallback(connectionKey: connectionKey, requestID: requestID)
                : $0.peekCallback(connectionKey: connectionKey, requestID: requestID)
        }
        guard case .retrieveRecordResponseBody(let box) = entry else {
            preconditionFailure("Missing retrieveRecordResponseBody callback")
        }
        if !error.isNull() {
            box.withMutableHandler { $0.callAsFunction(consuming: WTF.makeUnexpected(error)) }
        } else {
            box.withMutableHandler { $0.callAsFunction(consuming: WebCore.SWClientConnection.makeExpectedResponseBody(buffer)) }
        }
    case .matchRegistration(let id, let result):
        if case .matchRegistration(let box) = takePendingCallback(connectionKey, id) {
            box.takeAndCall { $0.callAsFunction(consuming: result) }
        }
    case .getRegistrations(let id, let result):
        if case .getRegistrations(let box) = takePendingCallback(connectionKey, id) {
            box.takeAndCall { $0.callAsFunction(consuming: result) }
        }
    case .whenRegistrationReady(let id, let result):
        if case .whenRegistrationReady(let box) = takePendingCallback(connectionKey, id) {
            box.takeAndCall { $0.callAsFunction(consuming: result) }
        }
    case .exceptionOrBool(let id, let result):
        switch takePendingCallback(connectionKey, id) {
        case .unregister(let box), .unsubscribeFromPushService(let box): box.takeAndCall { $0.callAsFunction(consuming: result) }
        default: break
        }
    case .subscribeToPushService(let id, let result):
        if case .subscribeToPushService(let box) = takePendingCallback(connectionKey, id) {
            box.takeAndCall { $0.callAsFunction(consuming: result) }
        }
    case .getPushSubscription(let id, let result):
        if case .getPushSubscription(let box) = takePendingCallback(connectionKey, id) {
            box.takeAndCall { $0.callAsFunction(consuming: result) }
        }
    case .getPushPermissionState(let id, let result):
        if case .getPushPermissionState(let box) = takePendingCallback(connectionKey, id) {
            box.takeAndCall { $0.callAsFunction(consuming: result) }
        }
    #if ENABLE_NOTIFICATION_EVENT
    case .getNotifications(let id, let result):
        if case .getNotifications(let box) = takePendingCallback(connectionKey, id) {
            box.takeAndCall { $0.callAsFunction(consuming: result) }
        }
    #endif
    case .exceptionOrVoid(let id, let result):
        if case .voidCallback(let box) = takePendingCallback(connectionKey, id) { box.takeAndCall { $0.callAsFunction(consuming: result) } }
    case .navigationPreloadState(let id, let result):
        if case .navigationPreloadState(let box) = takePendingCallback(connectionKey, id) {
            box.takeAndCall { $0.callAsFunction(consuming: result) }
        }
    case .backgroundFetchInformation(let id, let result):
        if case .backgroundFetchInformation(let box) = takePendingCallback(connectionKey, id) {
            box.takeAndCall { $0.callAsFunction(consuming: result) }
        }
    case .backgroundFetchIdentifiers(let id, let result):
        if case .backgroundFetchIdentifiers(let box) = takePendingCallback(connectionKey, id) {
            box.takeAndCall { $0.callAsFunction(consuming: result) }
        }
    case .abortBackgroundFetch(let id, let result):
        if case .abortBackgroundFetch(let box) = takePendingCallback(connectionKey, id) { box.takeAndCall { $0.callAsFunction(result) } }
    case .matchBackgroundFetch(let id, let result):
        if case .matchBackgroundFetch(let box) = takePendingCallback(connectionKey, id) {
            box.takeAndCall { $0.callAsFunction(consuming: result) }
        }
    case .retrieveRecordResponse(let id, let resultBox):
        if case .retrieveRecordResponse(let box) = takePendingCallback(connectionKey, id), let crossThread = resultBox.take() {
            let responseResult = WebCore.SWClientConnection.fromCrossThreadResponse(consuming: crossThread)
            box.takeAndCall { $0.callAsFunction(consuming: responseResult) }
        }
    case .cookieChangeSubscriptions(let id, let result):
        if case .cookieChangeSubscriptions(let box) = takePendingCallback(connectionKey, id) {
            box.takeAndCall { $0.callAsFunction(consuming: result) }
        }
    }
}

/// Single async Worker -> Main typed channel hop.
private func sendToMainThread(_ request: WorkerToMainRequest) {
    let requestID = generateWorkerRequestIdentifier()
    workerSWChannelState.withLock { $0.insertMainRequest(requestID, request) }
    WTF.callOnMainThreadWithBlock {
        var taken: WorkerToMainRequest?
        workerSWChannelState.withLock { taken = $0.takeMainRequest(requestID) }
        if let taken {
            executeRequestOnMainThread(taken)
        }
    }
}

private func isolateRegistrations(_ items: WebCore.ServiceWorkerRegistrationDataVector) -> WebCore.ServiceWorkerRegistrationDataVector {
    var result = WebCore.ServiceWorkerRegistrationDataVector()
    for i in 0..<items.size() { result.append(consuming: items[i].isolatedCopy()) }
    return result
}

private func isolateStrings(_ items: WebCore.ServiceWorkerStringVector) -> WebCore.ServiceWorkerStringVector {
    var result = WebCore.ServiceWorkerStringVector()
    for i in 0..<items.size() { result.append(consuming: items[i].isolatedCopy()) }
    return result
}

private func isolateBackgroundFetchRequests(
    _ items: WebCore.SWClientConnection.BackgroundFetchRequestVector
) -> WebCore.SWClientConnection.BackgroundFetchRequestVector {
    var result = WebCore.SWClientConnection.BackgroundFetchRequestVector()
    for i in 0..<items.size() { result.append(consuming: items[i].isolatedCopy()) }
    return result
}

private func isolateCookieChangeSubscriptions(
    _ items: WebCore.SWClientConnection.CookieChangeSubscriptionVector
) -> WebCore.SWClientConnection.CookieChangeSubscriptionVector {
    var result = WebCore.SWClientConnection.CookieChangeSubscriptionVector()
    for i in 0..<items.size() { result.append(consuming: items[i].isolatedCopy()) }
    return result
}

private func isolateRecordInfos(
    _ items: WebCore.SWClientConnection.BackgroundFetchRecordInformationVector
) -> WebCore.SWClientConnection.BackgroundFetchRecordInformationVector {
    var result = WebCore.SWClientConnection.BackgroundFetchRecordInformationVector()
    for i in 0..<items.size() { result.append(consuming: items[i].isolatedCopy()) }
    return result
}

private func executeRequestOnMainThread(_ request: WorkerToMainRequest) {
    if case .unregisterServiceWorkerClient(let identifier) = request {
        WebCore.existingSharedServiceWorkerConnection().get()?.unregisterServiceWorkerClient(identifier)
        return
    }

    let connection = WebCore.sharedServiceWorkerConnection().get()
    switch request {
    case .matchRegistration(let workerConn, let id, let topOrigin, let clientURL):
        connection.matchRegistration(
            topOrigin,
            clientURL,
            .init(
                consuming: .init { result in
                    let isolated: WebCore.SWClientConnection.OptionalServiceWorkerRegistrationData
                    if let value = result.value {
                        isolated = .init(value.isolatedCopy())
                    } else {
                        isolated = .init()
                    }
                    sendToWorkerThread(workerConn, .matchRegistration(id, isolated))
                }
            )
        )
    case .getRegistrations(let workerConn, let id, let topOrigin, let clientURL):
        connection.getRegistrations(
            topOrigin,
            clientURL,
            .init(consuming: .init { sendToWorkerThread(workerConn, .getRegistrations(id, isolateRegistrations($0))) })
        )
    case .whenRegistrationReady(let workerConn, let id, let topOrigin, let clientURL):
        connection.whenRegistrationReady(
            topOrigin,
            clientURL,
            .init(consuming: .init { sendToWorkerThread(workerConn, .whenRegistrationReady(id, $0.isolatedCopy())) })
        )
    case .addServiceWorkerRegistrationInServer(let id):
        connection.addServiceWorkerRegistrationInServer(id)
    case .removeServiceWorkerRegistrationInServer(let id):
        connection.removeServiceWorkerRegistrationInServer(id)
    case .didResolveRegistrationPromise(let key):
        connection.didResolveRegistrationPromise(key)
    case .registerServiceWorkerClient(let clientOrigin, let data, let id, let userAgent):
        connection.registerServiceWorkerClient(clientOrigin, data, id, WTF.String(userAgent))
    case .unregisterServiceWorkerClient:
        break
    case .finishFetchingScriptInServer(let jobDataID, let registrationKey, let resultBox):
        if let result = resultBox.take() {
            connection.finishFetchingScriptInServer(jobDataID, registrationKey, .init(consuming: result))
        }
    case .scheduleJob(let id, let data):
        connection.scheduleJob(id, data)
    case .scheduleUnregisterJobInServer(let workerConn, let id, let regID, let contextID):
        connection.scheduleUnregisterJobInServer(
            regID,
            contextID,
            .init(consuming: .init { sendToWorkerThread(workerConn, .exceptionOrBool(id, $0.isolatedCopy())) })
        )
    case .subscribeToPushService(let workerConn, let id, let regID, let keyBytes):
        var keyVector = WebCore.ServiceWorkerByteVector()
        for byte in keyBytes { keyVector.append(consuming: byte) }
        connection.subscribeToPushService(
            regID,
            keyVector,
            .init(consuming: .init { sendToWorkerThread(workerConn, .subscribeToPushService(id, $0.isolatedCopy())) })
        )
    case .unsubscribeFromPushService(let workerConn, let id, let regID, let subID):
        connection.unsubscribeFromPushService(
            regID,
            subID,
            .init(consuming: .init { sendToWorkerThread(workerConn, .exceptionOrBool(id, $0.isolatedCopy())) })
        )
    case .getPushSubscription(let workerConn, let id, let regID):
        connection.getPushSubscription(
            regID,
            .init(consuming: .init { sendToWorkerThread(workerConn, .getPushSubscription(id, $0.isolatedCopy())) })
        )
    case .getPushPermissionState(let workerConn, let id, let regID):
        connection.getPushPermissionState(
            regID,
            .init(consuming: .init { sendToWorkerThread(workerConn, .getPushPermissionState(id, $0.isolatedCopy())) })
        )
    #if ENABLE_NOTIFICATION_EVENT
    case .getNotifications(let workerConn, let id, let url, let tag):
        connection.getNotifications(
            url,
            WTF.String(tag),
            .init(consuming: .init { sendToWorkerThread(workerConn, .getNotifications(id, $0.isolatedCopy())) })
        )
    #endif
    case .voidRequest(let workerConn, let id, let kind, let regID, let headerValue, let subscriptions):
        let replyHandler = WebCore.SWClientConnection.ExceptionOrVoidCallbackArgument(
            consuming: .init { sendToWorkerThread(workerConn, .exceptionOrVoid(id, $0.isolatedCopy())) }
        )
        switch kind {
        case .enableNavigationPreload: connection.enableNavigationPreload(regID, replyHandler)
        case .disableNavigationPreload: connection.disableNavigationPreload(regID, replyHandler)
        case .setNavigationPreloadHeaderValue: connection.setNavigationPreloadHeaderValue(regID, WTF.String(headerValue), replyHandler)
        case .addCookieChangeSubscriptions: connection.addCookieChangeSubscriptions(regID, subscriptions, replyHandler)
        case .removeCookieChangeSubscriptions: connection.removeCookieChangeSubscriptions(regID, subscriptions, replyHandler)
        }
    case .getNavigationPreloadState(let workerConn, let id, let regID):
        connection.getNavigationPreloadState(
            regID,
            .init(consuming: .init { sendToWorkerThread(workerConn, .navigationPreloadState(id, $0.isolatedCopy())) })
        )
    case .startBackgroundFetch(let workerConn, let id, let regID, let bfID, let requests, let options):
        connection.startBackgroundFetch(
            regID,
            WTF.String(bfID),
            requests,
            options,
            .init(consuming: .init { sendToWorkerThread(workerConn, .backgroundFetchInformation(id, $0.isolatedCopy())) })
        )
    case .backgroundFetchInformation(let workerConn, let id, let regID, let bfID):
        connection.backgroundFetchInformation(
            regID,
            WTF.String(bfID),
            .init(consuming: .init { sendToWorkerThread(workerConn, .backgroundFetchInformation(id, $0.isolatedCopy())) })
        )
    case .backgroundFetchIdentifiers(let workerConn, let id, let regID):
        connection.backgroundFetchIdentifiers(
            regID,
            .init(consuming: .init { sendToWorkerThread(workerConn, .backgroundFetchIdentifiers(id, isolateStrings($0))) })
        )
    case .abortBackgroundFetch(let workerConn, let id, let regID, let bfID):
        connection.abortBackgroundFetch(
            regID,
            WTF.String(bfID),
            .init(consuming: .init { sendToWorkerThread(workerConn, .abortBackgroundFetch(id, $0)) })
        )
    case .matchBackgroundFetch(let workerConn, let id, let regID, let bfID, let recordOptions):
        connection.matchBackgroundFetch(
            regID,
            WTF.String(bfID),
            recordOptions,
            .init(consuming: .init { sendToWorkerThread(workerConn, .matchBackgroundFetch(id, isolateRecordInfos($0))) })
        )
    case .retrieveRecordResponse(let workerConn, let id, let recordID):
        connection.retrieveRecordResponse(
            recordID,
            .init(
                consuming: .init { result in
                    sendToWorkerThread(
                        workerConn,
                        .retrieveRecordResponse(id, CallbackBox(WebCore.SWClientConnection.toCrossThreadResponse(consuming: result)))
                    )
                }
            )
        )
    case .retrieveRecordResponseBody(let workerConn, let id, let recordID):
        connection.retrieveRecordResponseBody(
            recordID,
            .init(
                consuming: .init { result in
                    if result.has_value() {
                        sendToWorkerThread(
                            workerConn,
                            .retrieveRecordResponseBody(
                                id,
                                WebCore.SWClientConnection.expectedResponseBodyBuffer(result),
                                WebCore.ResourceError()
                            )
                        )
                    } else {
                        sendToWorkerThread(
                            workerConn,
                            .retrieveRecordResponseBody(id, nil, WebCore.SWClientConnection.expectedResponseBodyError(result))
                        )
                    }
                }
            )
        )
    case .cookieChangeSubscriptions(let workerConn, let id, let regID):
        connection.cookieChangeSubscriptions(
            regID,
            .init(consuming: .init { sendToWorkerThread(workerConn, .cookieChangeSubscriptions(id, $0.isolatedCopy())) })
        )
    }
}

private enum WorkerToMainSyncRequest {
    case postMessage(WebCore.ServiceWorkerIdentifier, WebCore.MessageWithMessagePorts, WebCore.ServiceWorkerOrClientIdentifier)
    case serverConnectionIdentifier
}

/// Single synchronous Worker -> Main typed channel hop.
private func sendToMainThreadAndWait(_ request: WorkerToMainSyncRequest) -> WebCore.SWServerConnectionIdentifier? {
    let requestID = generateWorkerRequestIdentifier()
    workerSWChannelState.withLock { $0.insertSyncRequest(requestID, request) }
    WebCore.WorkerSWClientConnection.runSyncOnMainThread(requestID)
    var result: WebCore.SWServerConnectionIdentifier?
    workerSWChannelState.withLock { result = $0.takeSyncResult(requestID) }
    return result
}

// MARK: - WorkerSWClientConnection Entry Points

extension WebCore.WorkerSWClientConnection {
    private func parkCallback(_ callback: PendingWorkerCallback) -> UInt64 {
        let requestID = generateWorkerRequestIdentifier()
        let key = swiftKey()
        workerSWChannelState.withLock { $0.insertCallback(connectionKey: key, requestID: requestID, callback) }
        return requestID
    }

    private func dispatchVoidRequest(
        _ kind: WorkerVoidRequestKind,
        _ registrationIdentifier: WebCore.ServiceWorkerRegistrationIdentifier,
        _ headerValue: Swift.String = "",
        _ subscriptions: WebCore.SWClientConnection.CookieChangeSubscriptionVector = .init(),
        _ callback: WebCore.SWClientConnection.ExceptionOrVoidCallbackArgument
    ) {
        let requestID = parkCallback(.voidCallback(CallbackBox(callback.take())))
        sendToMainThread(.voidRequest(swiftKey(), requestID, kind, registrationIdentifier, headerValue, subscriptions))
    }

    @cxx
    @implementation
    func deliverQueuedReply(_ replyID: UInt64) {
        var reply: MainToWorkerReply?
        workerSWChannelState.withLock { reply = $0.takeWorkerReply(replyID) }
        if let reply {
            deliverReplyOnWorkerThread(connectionKey: swiftKey(), reply: reply)
        }
    }

    @cxx
    @implementation
    static func executeSyncRequestOnMainThread(_ requestID: UInt64) {
        var request: WorkerToMainSyncRequest?
        workerSWChannelState.withLock { request = $0.takeSyncRequest(requestID) }
        guard let request else { return }
        let connection = WebCore.sharedServiceWorkerConnection().get()
        switch request {
        case .postMessage(let destination, let ports, let source):
            connection.postMessageToServiceWorker(destination, ports, source)
        case .serverConnectionIdentifier:
            let identifier = connection.serverConnectionIdentifier()
            workerSWChannelState.withLock { $0.setSyncResult(requestID, identifier) }
        }
    }

    @cxx
    @implementation
    func initializeWorkerSwiftState() {
        registerWorkerThread(swiftKey())
    }

    @cxx
    @implementation
    func destroyWorkerSwiftState() {
        let key = swiftKey()
        Self.unregisterWorkerThread(key)
        var pending: [PendingWorkerCallback] = []
        workerSWChannelState.withLock { pending = $0.drainConnection(key) }
        for callback in pending { callback.abortForContextStopped() }
    }

    @cxx
    @implementation
    override func matchRegistration(
        _ topOrigin: WebCore.SecurityOriginData,
        _ clientURL: WTF.URL,
        _ callback: WebCore.SWClientConnection.RegistrationCallbackArgument
    ) {
        let requestID = parkCallback(.matchRegistration(CallbackBox(callback.take())))
        sendToMainThread(.matchRegistration(swiftKey(), requestID, topOrigin.isolatedCopy(), clientURL.isolatedCopy()))
    }

    @cxx
    @implementation
    override func getRegistrations(
        _ topOrigin: WebCore.SecurityOriginData,
        _ clientURL: WTF.URL,
        _ callback: WebCore.SWClientConnection.GetRegistrationsCallbackArgument
    ) {
        let requestID = parkCallback(.getRegistrations(CallbackBox(callback.take())))
        sendToMainThread(.getRegistrations(swiftKey(), requestID, topOrigin.isolatedCopy(), clientURL.isolatedCopy()))
    }

    @cxx
    @implementation
    override func whenRegistrationReady(
        _ topOrigin: WebCore.SecurityOriginData,
        _ clientURL: WTF.URL,
        _ callback: WebCore.SWClientConnection.WhenRegistrationReadyCallbackArgument
    ) {
        let requestID = parkCallback(.whenRegistrationReady(CallbackBox(callback.take())))
        sendToMainThread(.whenRegistrationReady(swiftKey(), requestID, topOrigin.isolatedCopy(), clientURL.isolatedCopy()))
    }

    @cxx
    @implementation
    override func addServiceWorkerRegistrationInServer(_ identifier: WebCore.ServiceWorkerRegistrationIdentifier) {
        sendToMainThread(.addServiceWorkerRegistrationInServer(identifier))
    }

    @cxx
    @implementation
    override func removeServiceWorkerRegistrationInServer(_ identifier: WebCore.ServiceWorkerRegistrationIdentifier) {
        sendToMainThread(.removeServiceWorkerRegistrationInServer(identifier))
    }

    @cxx
    @implementation
    override func registerServiceWorkerInServer(_ identifier: WebCore.ServiceWorkerIdentifier) {
        assertionFailure("WorkerSWClientConnection.registerServiceWorkerInServer is unreachable")
    }

    @cxx
    @implementation
    override func unregisterServiceWorkerInServer(_ identifier: WebCore.ServiceWorkerIdentifier) {
        assertionFailure("WorkerSWClientConnection.unregisterServiceWorkerInServer is unreachable")
    }

    @cxx
    @implementation
    override func didResolveRegistrationPromise(_ key: WebCore.ServiceWorkerRegistrationKey) {
        sendToMainThread(.didResolveRegistrationPromise(key.isolatedCopy()))
    }

    @cxx
    @implementation
    override func postMessageToServiceWorker(
        _ destination: WebCore.ServiceWorkerIdentifier,
        _ ports: WebCore.MessageWithMessagePorts,
        _ source: WebCore.ServiceWorkerOrClientIdentifier
    ) {
        _ = sendToMainThreadAndWait(.postMessage(destination, ports, source))
    }

    @cxx
    @implementation
    override func serverConnectionIdentifier() -> WebCore.SWServerConnectionIdentifier {
        // swift-format-ignore: NeverForceUnwrap
        sendToMainThreadAndWait(.serverConnectionIdentifier)!
    }

    @cxx
    @implementation
    override func mayHaveServiceWorkerRegisteredForOrigin(_ origin: WebCore.SecurityOriginData) -> Bool {
        assertionFailure("WorkerSWClientConnection.mayHaveServiceWorkerRegisteredForOrigin is unreachable")
        return true
    }

    @cxx
    @implementation
    public override func registerServiceWorkerClient(
        _ clientOrigin: WebCore.ClientOrigin,
        _ data: WebCore.ServiceWorkerClientData,
        _ identifier: WebCore.OptionalServiceWorkerRegistrationIdentifier,
        _ userAgent: WTF.String
    ) {
        sendToMainThread(
            .registerServiceWorkerClient(clientOrigin.isolatedCopy(), data.isolatedCopy(), identifier, sqliteSwiftString(userAgent))
        )
    }

    @cxx
    @implementation
    public override func unregisterServiceWorkerClient(_ identifier: WebCore.ScriptExecutionContextIdentifier) {
        sendToMainThread(.unregisterServiceWorkerClient(identifier))
    }

    @cxx
    @implementation
    public override func finishFetchingScriptInServer(
        _ jobDataIdentifier: WebCore.ServiceWorkerJobDataIdentifier,
        _ registrationKey: WebCore.ServiceWorkerRegistrationKey,
        _ result: WebCore.SWClientConnection.WorkerFetchResultArgument
    ) {
        sendToMainThread(
            .finishFetchingScriptInServer(jobDataIdentifier, registrationKey.isolatedCopy(), CallbackBox(result.take().isolatedCopy()))
        )
    }

    @cxx
    @implementation
    override func scheduleJobInServer(_ data: WebCore.ServiceWorkerJobData) {
        assertionFailure("WorkerSWClientConnection.scheduleJobInServer is unreachable")
    }

    @cxx
    @implementation
    override func scheduleJob(_ identifier: WebCore.ServiceWorkerOrClientIdentifier, _ data: WebCore.ServiceWorkerJobData) {
        sendToMainThread(.scheduleJob(identifier, data.isolatedCopy()))
    }

    @cxx
    @implementation
    override func scheduleUnregisterJobInServer(
        _ registrationIdentifier: WebCore.ServiceWorkerRegistrationIdentifier,
        _ contextIdentifier: WebCore.ServiceWorkerOrClientIdentifier,
        _ callback: WebCore.SWClientConnection.ExceptionOrBoolCallbackArgument
    ) {
        let requestID = parkCallback(.unregister(CallbackBox(callback.take())))
        sendToMainThread(.scheduleUnregisterJobInServer(swiftKey(), requestID, registrationIdentifier, contextIdentifier))
    }

    @cxx
    @implementation
    override func subscribeToPushService(
        _ registrationIdentifier: WebCore.ServiceWorkerRegistrationIdentifier,
        _ applicationServerKey: WebCore.ServiceWorkerByteVector,
        _ callback: WebCore.SWClientConnection.SubscribeToPushServiceCallbackArgument
    ) {
        let requestID = parkCallback(.subscribeToPushService(CallbackBox(callback.take())))
        var keyBytes: [UInt8] = []
        keyBytes.reserveCapacity(applicationServerKey.size())
        for index in 0..<applicationServerKey.size() { keyBytes.append(applicationServerKey[index]) }
        sendToMainThread(.subscribeToPushService(swiftKey(), requestID, registrationIdentifier, keyBytes))
    }

    @cxx
    @implementation
    override func unsubscribeFromPushService(
        _ registrationIdentifier: WebCore.ServiceWorkerRegistrationIdentifier,
        _ subscriptionIdentifier: WebCore.PushSubscriptionIdentifier,
        _ callback: WebCore.SWClientConnection.ExceptionOrBoolCallbackArgument
    ) {
        let requestID = parkCallback(.unsubscribeFromPushService(CallbackBox(callback.take())))
        sendToMainThread(.unsubscribeFromPushService(swiftKey(), requestID, registrationIdentifier, subscriptionIdentifier))
    }

    @cxx
    @implementation
    override func getPushSubscription(
        _ registrationIdentifier: WebCore.ServiceWorkerRegistrationIdentifier,
        _ callback: WebCore.SWClientConnection.GetPushSubscriptionCallbackArgument
    ) {
        let requestID = parkCallback(.getPushSubscription(CallbackBox(callback.take())))
        sendToMainThread(.getPushSubscription(swiftKey(), requestID, registrationIdentifier))
    }

    @cxx
    @implementation
    override func getPushPermissionState(
        _ registrationIdentifier: WebCore.ServiceWorkerRegistrationIdentifier,
        _ callback: WebCore.SWClientConnection.GetPushPermissionStateCallbackArgument
    ) {
        let requestID = parkCallback(.getPushPermissionState(CallbackBox(callback.take())))
        sendToMainThread(.getPushPermissionState(swiftKey(), requestID, registrationIdentifier))
    }

    #if ENABLE_NOTIFICATION_EVENT
    @cxx
    @implementation
    override func getNotifications(
        _ serviceWorkerRegistrationURL: WTF.URL,
        _ tag: WTF.String,
        _ callback: WebCore.SWClientConnection.GetNotificationsCallbackArgument
    ) {
        let requestID = parkCallback(.getNotifications(CallbackBox(callback.take())))
        sendToMainThread(.getNotifications(swiftKey(), requestID, serviceWorkerRegistrationURL.isolatedCopy(), sqliteSwiftString(tag)))
    }
    #endif

    @cxx
    @implementation
    override func enableNavigationPreload(
        _ registrationIdentifier: WebCore.ServiceWorkerRegistrationIdentifier,
        _ callback: WebCore.SWClientConnection.ExceptionOrVoidCallbackArgument
    ) {
        dispatchVoidRequest(.enableNavigationPreload, registrationIdentifier, "", .init(), callback)
    }

    @cxx
    @implementation
    override func disableNavigationPreload(
        _ registrationIdentifier: WebCore.ServiceWorkerRegistrationIdentifier,
        _ callback: WebCore.SWClientConnection.ExceptionOrVoidCallbackArgument
    ) {
        dispatchVoidRequest(.disableNavigationPreload, registrationIdentifier, "", .init(), callback)
    }

    @cxx
    @implementation
    override func setNavigationPreloadHeaderValue(
        _ registrationIdentifier: WebCore.ServiceWorkerRegistrationIdentifier,
        _ headerValue: WTF.String,
        _ callback: WebCore.SWClientConnection.ExceptionOrVoidCallbackArgument
    ) {
        dispatchVoidRequest(.setNavigationPreloadHeaderValue, registrationIdentifier, sqliteSwiftString(headerValue), .init(), callback)
    }

    @cxx
    @implementation
    override func getNavigationPreloadState(
        _ registrationIdentifier: WebCore.ServiceWorkerRegistrationIdentifier,
        _ callback: WebCore.SWClientConnection.ExceptionOrNavigationPreloadStateCallbackArgument
    ) {
        let requestID = parkCallback(.navigationPreloadState(CallbackBox(callback.take())))
        sendToMainThread(.getNavigationPreloadState(swiftKey(), requestID, registrationIdentifier))
    }

    @cxx
    @implementation
    override func startBackgroundFetch(
        _ registrationIdentifier: WebCore.ServiceWorkerRegistrationIdentifier,
        _ backgroundFetchIdentifier: WTF.String,
        _ requests: WebCore.SWClientConnection.BackgroundFetchRequestVector,
        _ options: WebCore.BackgroundFetchOptions,
        _ callback: WebCore.SWClientConnection.ExceptionOrBackgroundFetchInformationCallbackArgument
    ) {
        let requestID = parkCallback(.backgroundFetchInformation(CallbackBox(callback.take())))
        sendToMainThread(
            .startBackgroundFetch(
                swiftKey(),
                requestID,
                registrationIdentifier,
                sqliteSwiftString(backgroundFetchIdentifier),
                isolateBackgroundFetchRequests(requests),
                options.isolatedCopy()
            )
        )
    }

    @cxx
    @implementation
    override func backgroundFetchInformation(
        _ registrationIdentifier: WebCore.ServiceWorkerRegistrationIdentifier,
        _ backgroundFetchIdentifier: WTF.String,
        _ callback: WebCore.SWClientConnection.ExceptionOrBackgroundFetchInformationCallbackArgument
    ) {
        let requestID = parkCallback(.backgroundFetchInformation(CallbackBox(callback.take())))
        sendToMainThread(
            .backgroundFetchInformation(swiftKey(), requestID, registrationIdentifier, sqliteSwiftString(backgroundFetchIdentifier))
        )
    }

    @cxx
    @implementation
    override func backgroundFetchIdentifiers(
        _ registrationIdentifier: WebCore.ServiceWorkerRegistrationIdentifier,
        _ callback: WebCore.SWClientConnection.BackgroundFetchIdentifiersCallbackArgument
    ) {
        let requestID = parkCallback(.backgroundFetchIdentifiers(CallbackBox(callback.take())))
        sendToMainThread(.backgroundFetchIdentifiers(swiftKey(), requestID, registrationIdentifier))
    }

    @cxx
    @implementation
    override func abortBackgroundFetch(
        _ registrationIdentifier: WebCore.ServiceWorkerRegistrationIdentifier,
        _ backgroundFetchIdentifier: WTF.String,
        _ callback: WebCore.SWClientConnection.AbortBackgroundFetchCallbackArgument
    ) {
        let requestID = parkCallback(.abortBackgroundFetch(CallbackBox(callback.take())))
        sendToMainThread(.abortBackgroundFetch(swiftKey(), requestID, registrationIdentifier, sqliteSwiftString(backgroundFetchIdentifier)))
    }

    @cxx
    @implementation
    override func matchBackgroundFetch(
        _ registrationIdentifier: WebCore.ServiceWorkerRegistrationIdentifier,
        _ backgroundFetchIdentifier: WTF.String,
        _ recordOptions: WebCore.RetrieveRecordsOptions,
        _ callback: WebCore.SWClientConnection.MatchBackgroundFetchCallbackArgument
    ) {
        let requestID = parkCallback(.matchBackgroundFetch(CallbackBox(callback.take())))
        sendToMainThread(
            .matchBackgroundFetch(
                swiftKey(),
                requestID,
                registrationIdentifier,
                sqliteSwiftString(backgroundFetchIdentifier),
                recordOptions.isolatedCopy()
            )
        )
    }

    @cxx
    @implementation
    override func retrieveRecordResponse(
        _ recordIdentifier: WebCore.BackgroundFetchRecordIdentifier,
        _ callback: WebCore.SWClientConnection.RetrieveRecordResponseCallbackArgument
    ) {
        let requestID = parkCallback(.retrieveRecordResponse(CallbackBox(callback.take())))
        sendToMainThread(.retrieveRecordResponse(swiftKey(), requestID, recordIdentifier))
    }

    @cxx
    @implementation
    override func retrieveRecordResponseBody(
        _ recordIdentifier: WebCore.BackgroundFetchRecordIdentifier,
        _ callback: WebCore.SWClientConnection.RetrieveRecordResponseBodyCallbackArgument
    ) {
        let requestID = parkCallback(.retrieveRecordResponseBody(CallbackBox(callback.take())))
        sendToMainThread(.retrieveRecordResponseBody(swiftKey(), requestID, recordIdentifier))
    }

    @cxx
    @implementation
    override func addCookieChangeSubscriptions(
        _ registrationIdentifier: WebCore.ServiceWorkerRegistrationIdentifier,
        _ subscriptions: WebCore.SWClientConnection.CookieChangeSubscriptionVector,
        _ callback: WebCore.SWClientConnection.ExceptionOrVoidCallbackArgument
    ) {
        dispatchVoidRequest(
            .addCookieChangeSubscriptions,
            registrationIdentifier,
            "",
            isolateCookieChangeSubscriptions(subscriptions),
            callback
        )
    }

    @cxx
    @implementation
    override func removeCookieChangeSubscriptions(
        _ registrationIdentifier: WebCore.ServiceWorkerRegistrationIdentifier,
        _ subscriptions: WebCore.SWClientConnection.CookieChangeSubscriptionVector,
        _ callback: WebCore.SWClientConnection.ExceptionOrVoidCallbackArgument
    ) {
        dispatchVoidRequest(
            .removeCookieChangeSubscriptions,
            registrationIdentifier,
            "",
            isolateCookieChangeSubscriptions(subscriptions),
            callback
        )
    }

    @cxx
    @implementation
    override func cookieChangeSubscriptions(
        _ registrationIdentifier: WebCore.ServiceWorkerRegistrationIdentifier,
        _ callback: WebCore.SWClientConnection.ExceptionOrCookieChangeSubscriptionsCallbackArgument
    ) {
        let requestID = parkCallback(.cookieChangeSubscriptions(CallbackBox(callback.take())))
        sendToMainThread(.cookieChangeSubscriptions(swiftKey(), requestID, registrationIdentifier))
    }
}
