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

internal import Foundation
internal import WebCore_Private.Core.ExceptionCode
public import WebCore_Private.Core.ExceptionData
internal import WebCore_Private.Core.FetchOptions
internal import WebCore_Private.Core.SWRegistrationDatabase
internal import WebCore_Private.Core.SWServer
internal import WebCore_Private.Core.SWServerRegistration
internal import WebCore_Private.Core.SWServerToContextConnection
internal import WebCore_Private.Core.SWServerWorker
internal import WebCore_Private.Core.ScriptExecutionContextIdentifier
internal import WebCore_Private.Core.ServiceWorkerClientData
internal import WebCore_Private.Core.ServiceWorkerClientQueryOptions
internal import WebCore_Private.Core.ServiceWorkerContextData
internal import WebCore_Private.Core.ServiceWorkerRoute
internal import WebCore_Private.Core.ServiceWorkerTypes
internal import WebCore_Private.Core.WorkerThreadMode
internal import wtf.Core.ApproximateTime
internal import wtf.Core.Seconds

#if canImport(os)
internal import os
#endif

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

@inline(__always)
private func withBorrowedRoutes(
    _ routes: borrowing WebCore.SWRegistrationDatabase.RouteVector,
    count: Int,
    remaining: Int
) -> Int? {
    var current = remaining
    for index in 0..<count {
        guard let next = routes[index].condition.countInnerConditions(result: current, depth: 10) else {
            return nil
        }
        current = next
    }
    return current
}

@MainActor
private final class SWServerWorkerState {
    struct Storage {
        var connectionsWithServiceWorker = FlatUInt64Map<(id: WebCore.SWServerConnectionIdentifier, count: Int)>()
        var whenActivatedHandlers: [SWBoolReply] = []
        var terminationCallbacks: [SWVoidReply] = []
        var terminationTimer: SWMainThreadTimer?
        var terminationIfPossibleTimer: SWMainThreadTimer?
    }

    var storage = Storage()

    @inline(__always)
    func withStorage<R>(_ body: (inout Storage) -> R) -> R {
        body(&storage)
    }

    var connectionsWithServiceWorker: FlatUInt64Map<(id: WebCore.SWServerConnectionIdentifier, count: Int)> {
        get { storage.connectionsWithServiceWorker }
        _modify { yield &storage.connectionsWithServiceWorker }
    }

    var whenActivatedHandlers: [SWBoolReply] {
        get { storage.whenActivatedHandlers }
        _modify { yield &storage.whenActivatedHandlers }
    }

    var terminationCallbacks: [SWVoidReply] {
        get { storage.terminationCallbacks }
        _modify { yield &storage.terminationCallbacks }
    }

    var terminationTimer: SWMainThreadTimer? {
        get { storage.terminationTimer }
        set { storage.terminationTimer = newValue }
    }

    var terminationIfPossibleTimer: SWMainThreadTimer? {
        get { storage.terminationIfPossibleTimer }
        set { storage.terminationIfPossibleTimer = newValue }
    }
}

@MainActor
private let swServerWorkerStates = MainThreadStateTable<SWServerWorkerState>()

@MainActor
private var allSWServerWorkers = FlatUInt64Map<WebCore.WeakPtrSWServerWorker>()

#if canImport(os)
private let swWorkerLogger = os.Logger(subsystem: "com.apple.WebKit", category: "ServiceWorker")
#endif

extension WebCore.SWServerWorker {
    func registrationKeyValue() -> WebCore.ServiceWorkerRegistrationKey { m_registrationKey }
    func dataValue() -> WebCore.ServiceWorkerData { m_data }
    func crossOriginEmbedderPolicyValue() -> WebCore.CrossOriginEmbedderPolicyValue { m_crossOriginEmbedderPolicy.value }
    func topRegistrableDomainValue() -> WebCore.RegistrableDomain { topRegistrableDomainCopy() }
    func topSiteValue() -> WebCore.Site { m_topSite }

    func originValue() -> WebCore.ClientOrigin {
        if let cached = m_origin.value { return cached }
        let computed = WebCore.ClientOrigin(
            topOrigin: m_registrationKey.topOriginCopy(),
            clientOrigin: WebCore.SecurityOriginData.fromURLWithoutStrictOpaqueness(m_data.scriptURL)
        )
        m_origin = .init(computed)
        return computed
    }

    @MainActor
    private var workerState: SWServerWorkerState {
        // swift-format-ignore: NeverForceUnwrap
        swServerWorkerStates.state(for: m_swiftKey.toUInt64())!
    }

    /// Implements `existingWorkerWeakForIdentifier(_:)`.
    @cxx
    @implementation
    @MainActor
    public static func existingWorkerWeakForIdentifier(_ identifier: WebCore.ServiceWorkerIdentifier) -> WebCore.WeakPtrSWServerWorker {
        allSWServerWorkers[identifier.toUInt64()] ?? WebCore.WeakPtrSWServerWorker()
    }

    /// Implements `swiftInit()`.
    @cxx
    @implementation
    @MainActor
    public func swiftInit() {
        swServerWorkerStates.insert(for: m_swiftKey.toUInt64()) { SWServerWorkerState() }
        let id = identifier().toUInt64()
        assert(allSWServerWorkers[id] == nil)
        allSWServerWorkers[id] = weakSelf()
    }

    /// Implements `swiftDestroy()`.
    @cxx
    @implementation
    @MainActor
    public func swiftDestroy() {
        if let state = swServerWorkerStates.take(for: m_swiftKey.toUInt64()) {
            let (handlers, callbacks, terminationTimer, terminationIfPossibleTimer) = state.withStorage {
                s -> ([SWBoolReply], [SWVoidReply], SWMainThreadTimer?, SWMainThreadTimer?) in
                assert(s.whenActivatedHandlers.isEmpty)
                let h = s.whenActivatedHandlers
                s.whenActivatedHandlers.removeAll()
                let c = s.terminationCallbacks
                s.terminationCallbacks.removeAll()
                return (h, c, s.terminationTimer, s.terminationIfPossibleTimer)
            }
            for handler in handlers {
                handler.complete(false)
            }

            let removed = allSWServerWorkers.removeValue(forKey: identifier().toUInt64())
            assert(removed != nil)

            terminationTimer?.stop()
            terminationIfPossibleTimer?.stop()

            for callback in callbacks {
                callback.complete()
            }
        }
    }

    @cxx
    @implementation
    @MainActor
    func contextData() -> WebCore.ServiceWorkerContextData {
        // swift-format-ignore: NeverForceUnwrap
        let registration = m_registration.get()!
        return makeContextData(
            consuming: registration.data(),
            registration.serviceWorkerPageIdentifier(),
            consuming: registration.navigationPreloadStateCopy()
        )
    }

    /// Implements `terminate()`.
    @cxx
    @implementation
    @MainActor
    public func terminate() {
        terminateWithReply(nil)
    }

    /// Implements `terminate(_:)`.
    @cxx
    @implementation
    @MainActor
    public func terminate(_ callback: WebCore.VoidCompletionHandlerArgument) {
        terminateWithReply(SWVoidReply(callback.take()))
    }

    @MainActor
    private func terminateWithReply(_ reply: SWVoidReply?) {
        guard m_server.get() != nil else {
            reply?.complete()
            return
        }

        switch m_state {
        case .Running:
            startTermination(reply)
        case .Terminating:
            if let reply {
                workerState.terminationCallbacks.append(reply)
            }
        case .NotRunning:
            reply?.complete()
        @unknown default:
            reply?.complete()
        }
    }

    /// Implements `whenTerminated(_:)`.
    @cxx
    @implementation
    @MainActor
    public func whenTerminated(_ callback: WebCore.VoidCompletionHandlerArgument) {
        assert(isRunning() || isTerminating())
        workerState.terminationCallbacks.append(SWVoidReply(callback.take()))
    }

    @MainActor
    private func startTermination(_ reply: SWVoidReply?) {
        guard let contextConnection = self.contextConnection() else {
            #if canImport(os)
            swWorkerLogger.error(
                "Request to terminate a worker \(self.identifier().toUInt64(), privacy: .public) whose context connection does not exist"
            )
            #endif
            setState(.NotRunning)
            reply?.complete()
            if let server = m_server.get() {
                server.workerContextTerminated(self)
            }
            return
        }

        setState(.Terminating)

        let state = self.workerState
        if let reply {
            state.terminationCallbacks.append(reply)
        }

        let delaySeconds = (m_server.get()?.isProcessTerminationDelayEnabled() ?? false) ? 10.0 : 1.0
        let timer: SWMainThreadTimer
        if let existing = state.terminationTimer {
            timer = existing
        } else {
            timer = SWMainThreadTimer()
            state.terminationTimer = timer
        }
        let weakWorker = weakSelf()
        timer.startOneShot(seconds: delaySeconds) {
            weakWorker.get()?.terminationTimerFired()
        }

        state.terminationIfPossibleTimer?.stop()
        contextConnection.terminateWorker(identifier())
    }

    @cxx
    @implementation
    @MainActor
    func terminationCompleted() {
        workerState.terminationTimer?.stop()
        callTerminationCallbacks()
    }

    @MainActor
    private func callTerminationCallbacks() {
        let state = self.workerState
        let callbacks = state.terminationCallbacks
        state.terminationCallbacks.removeAll()
        for callback in callbacks {
            callback.complete()
        }
    }

    @MainActor
    private func terminationTimerFired() {
        #if canImport(os)
        swWorkerLogger.error("Terminating service worker \(self.identifier().toUInt64(), privacy: .public) due to unresponsiveness")
        #endif
        assert(isTerminating())
        if let contextConnection = self.contextConnection() {
            contextConnection.terminateDueToUnresponsiveness()
        }
    }

    /// Implements `contextConnectionWeak()`.
    @cxx
    @implementation
    @MainActor
    public func contextConnectionWeak() -> WebCore.WeakPtrSWServerToContextConnection {
        guard let server = m_server.get() else { return WebCore.WeakPtrSWServerToContextConnection() }
        return server.contextConnectionWeakForRegistrableDomain(topRegistrableDomainValue(), crossOriginEmbedderPolicyValue())
    }

    /// Implements `findClientByIdentifier(_:)`.
    @cxx
    @implementation
    @MainActor
    public func findClientByIdentifier(_ clientId: WebCore.ScriptExecutionContextIdentifier) -> WebCore.OptionalServiceWorkerClientData {
        assert(m_server.get() != nil)
        guard let server = m_server.get() else { return WebCore.OptionalServiceWorkerClientData() }
        return server.serviceWorkerClientWithOriginByID(originValue(), clientId)
    }

    /// Implements `findClientByVisibleIdentifier(_:_:)`.
    @cxx
    @implementation
    @MainActor
    public func findClientByVisibleIdentifier(_ clientIdentifier: WTF.String, _ callback: WebCore.FindClientCallbackArgument) {
        var handler = callback.take()
        guard let server = m_server.get() else {
            handler(consuming: WebCore.OptionalServiceWorkerClientData())
            return
        }

        let internalIdentifier = server.clientIdFromVisibleClientId(clientIdentifier)
        if !Bool(fromCxx: internalIdentifier) {
            handler(consuming: WebCore.OptionalServiceWorkerClientData())
            return
        }

        handler(consuming: findClientByIdentifier(internalIdentifier))
    }

    /// Implements `matchAll(_:_:)`.
    @cxx
    @implementation
    @MainActor
    public func matchAll(_ options: WebCore.ServiceWorkerClientQueryOptions, _ callback: WebCore.MatchAllCallbackArgument) {
        assert(m_server.get() != nil)
        guard let server = m_server.get() else {
            var handler = callback.take()
            handler(consuming: WebCore.ServiceWorkerClientDataVector())
            return
        }
        server.matchAll(self, options, callback)
    }

    @cxx
    @implementation
    @MainActor
    func userAgent() -> WTF.String {
        assert(m_server.get() != nil)
        guard let server = m_server.get() else { return WTF.String() }
        return server.serviceWorkerClientUserAgent(originValue())
    }

    @cxx
    @implementation
    @MainActor
    func isIdle(_ idleTime: WTF.Seconds) -> Bool {
        !m_hasPendingEvents
            && (WTF.ApproximateTime.now().secondsSinceEpoch().value() - m_lastNeedRunningTime.secondsSinceEpoch().value())
                > idleTime.seconds()
    }

    /// Implements `whenActivated(_:)`.
    @cxx
    @implementation
    @MainActor
    public func whenActivated(_ callback: WebCore.BoolCompletionHandlerArgument) {
        let reply = SWBoolReply(callback.take())
        if state() == .Activating {
            workerState.whenActivatedHandlers.append(reply)
            return
        }
        assert(state() == .Activated)
        reply.complete(state() == .Activated)
    }

    @cxx
    @implementation
    @MainActor
    func setState(_ state: WebCore.ServiceWorkerState) {
        if state == .Redundant {
            terminate()
        }

        m_data.state = state

        let wState = self.workerState
        assert(m_registration.get() != nil || state == .Redundant)
        if let server = m_server.get() {
            let registration = m_registration.get()
            let regCount = registration?.clientRegistrationConnectionCount ?? 0
            let workerCount = wState.connectionsWithServiceWorker.count
            let totalCount = regCount &+ workerCount
            let workerID = identifier()

            if totalCount == 1 {
                if regCount == 1 {
                    registration?
                        .forEachClientRegistrationConnectionID { _, id in
                            if let connection = server.connection(id) {
                                connection.updateWorkerStateInClient(workerID, state)
                            }
                        }
                } else {
                    wState.connectionsWithServiceWorker.forEachEntry { _, entry in
                        if let connection = server.connection(entry.id) {
                            connection.updateWorkerStateInClient(workerID, state)
                        }
                    }
                }
            } else if totalCount > 1 {
                updateWorkerStateInMultipleClients(
                    server: server,
                    registration: registration,
                    workerState: wState,
                    workerID: workerID,
                    state: state,
                    regCount: regCount,
                    workerCount: workerCount,
                    totalCount: totalCount
                )
            }
        }

        if state == .Activated || state == .Redundant {
            if !wState.whenActivatedHandlers.isEmpty {
                callWhenActivatedHandler(state == .Activated)
            }
        }
    }

    @inline(never)
    @MainActor
    private func updateWorkerStateInMultipleClients(
        server: WebCore.SWServer,
        registration: WebCore.SWServerRegistration?,
        workerState wState: SWServerWorkerState,
        workerID: WebCore.ServiceWorkerIdentifier,
        state: WebCore.ServiceWorkerState,
        regCount: Int,
        workerCount: Int,
        totalCount: Int
    ) {
        if regCount == 1 && workerCount == 1 {
            var regKey: UInt64 = 0
            var regID: WebCore.SWServerConnectionIdentifier?
            registration?
                .forEachClientRegistrationConnectionID { key, id in
                    regKey = key
                    regID = id
                }
            var workerKey: UInt64 = 0
            var workerConnID: WebCore.SWServerConnectionIdentifier?
            wState.connectionsWithServiceWorker.forEachEntry { key, entry in
                workerKey = key
                workerConnID = entry.id
            }
            if let regID, let workerConnID {
                if regKey == workerKey {
                    if let connection = server.connection(regID) {
                        connection.updateWorkerStateInClient(workerID, state)
                    }
                } else if regKey < workerKey {
                    if let connection = server.connection(regID) {
                        connection.updateWorkerStateInClient(workerID, state)
                    }
                    if let connection = server.connection(workerConnID) {
                        connection.updateWorkerStateInClient(workerID, state)
                    }
                } else {
                    if let connection = server.connection(workerConnID) {
                        connection.updateWorkerStateInClient(workerID, state)
                    }
                    if let connection = server.connection(regID) {
                        connection.updateWorkerStateInClient(workerID, state)
                    }
                }
            }
            return
        }

        var entries: [(UInt64, WebCore.SWServerConnectionIdentifier)] = []
        entries.reserveCapacity(totalCount)
        registration?
            .forEachClientRegistrationConnectionID { key, id in
                entries.append((key, id))
            }
        wState.connectionsWithServiceWorker.forEachEntry { key, entry in
            entries.append((key, entry.id))
        }
        if entries.count <= 16 {
            for i in 1..<entries.count {
                let current = entries[i]
                var j = i &- 1
                while j >= 0 && entries[j].0 > current.0 {
                    entries[j &+ 1] = entries[j]
                    j &-= 1
                }
                entries[j &+ 1] = current
            }
        } else {
            entries.sort { $0.0 < $1.0 }
        }
        var lastKey: UInt64 = 0
        var hasLastKey = false
        for (key, id) in entries {
            if hasLastKey && key == lastKey { continue }
            lastKey = key
            hasLastKey = true
            if let connection = server.connection(id) {
                connection.updateWorkerStateInClient(workerID, state)
            }
        }
    }

    @cxx
    @implementation
    @MainActor
    func callWhenActivatedHandler(_ success: Bool) {
        let handlers = workerState.whenActivatedHandlers
        workerState.whenActivatedHandlers.removeAll()
        for handler in handlers {
            handler.complete(success)
        }
    }

    @cxx
    @implementation
    @MainActor
    func shouldBeTerminated() -> Bool {
        guard m_functionalEventCounter == 0 && !m_isInspected, let server = m_server.get() else { return false }
        return !server.hasClientsWithOrigin(originValue())
    }

    @cxx
    @implementation
    @MainActor
    func terminateIfPossible() {
        let state = self.workerState
        if !shouldBeTerminated() {
            state.terminationIfPossibleTimer?.stop()
            return
        }

        let timer: SWMainThreadTimer
        if let existing = state.terminationIfPossibleTimer {
            timer = existing
        } else {
            timer = SWMainThreadTimer()
            state.terminationIfPossibleTimer = timer
        }
        let weakWorker = weakSelf()
        timer.startOneShot(seconds: 2.0) {
            weakWorker.get()?.terminationIfPossibleTimerFired()
        }
    }

    @MainActor
    private func terminationIfPossibleTimerFired() {
        if !shouldBeTerminated() { return }
        terminate()
        if let server = m_server.get() {
            _ = server.removeContextConnectionIfPossible(topRegistrableDomainValue())
        }
    }

    @cxx
    @implementation
    @MainActor
    func addRoutes(_ routesArgument: WebCore.SWServerWorker.ServiceWorkerRouteVectorArgument) -> WebCore.OptionalExceptionData {
        var routes = routesArgument.take()
        let newCount = routes.size()
        for index in 0..<newCount {
            let exception = routes[index].condition.validate()
            if exception.hasValue { return exception }
        }

        // https://w3c.github.io/ServiceWorker/#check-router-registration-limit-algorithm
        var remaining = 1024
        let existingCount = m_routes.size()
        if existingCount > 0 {
            guard let nextRemaining = withBorrowedRoutes(m_routes, count: existingCount, remaining: remaining) else {
                return WebCore.OptionalExceptionData(
                    WebCore.ExceptionData(code: .TypeError, message: WTF.String("Router registration limit is hit"))
                )
            }
            remaining = nextRemaining
        }
        for index in 0..<newCount {
            guard let next = routes[index].condition.countInnerConditions(result: remaining, depth: 10) else {
                return WebCore.OptionalExceptionData(
                    WebCore.ExceptionData(code: .TypeError, message: WTF.String("Router registration limit is hit"))
                )
            }
            remaining = next
        }

        appendRoutes(consuming: routes)
        return WebCore.OptionalExceptionData()
    }

    @cxx
    @implementation
    @MainActor
    func updateAppInitiatedValue(_ lastNavigationWasAppInitiated: WebCore.LastNavigationWasAppInitiated) {
        m_lastNavigationWasAppInitiated = lastNavigationWasAppInitiated

        if !isRunning() { return }

        if let connection = contextConnection() {
            connection.updateAppInitiatedValue(identifier(), lastNavigationWasAppInitiated)
        }
    }

    @cxx
    @implementation
    @MainActor
    func scriptContextFailedToStart(
        _ jobDataIdentifier: WebCore.OptionalServiceWorkerJobDataIdentifier,
        _ message: WTF.String
    ) {
        assert(m_server.get() != nil)
        if let server = m_server.get() {
            server.scriptContextFailedToStart(jobDataIdentifier, self, message)
        }
    }

    @cxx
    @implementation
    @MainActor
    func scriptContextStarted(_ jobDataIdentifier: WebCore.OptionalServiceWorkerJobDataIdentifier, _ doesHandleFetch: Bool) {
        m_shouldSkipHandleFetch = !doesHandleFetch
        assert(m_server.get() != nil)
        if let server = m_server.get() {
            server.scriptContextStarted(jobDataIdentifier, self)
        }
    }

    @cxx
    @implementation
    @MainActor
    func didFinishInstall(_ jobDataIdentifier: WebCore.OptionalServiceWorkerJobDataIdentifier, _ wasSuccessful: Bool) {
        assert(m_server.get() != nil && state() == .Installing)
        if let server = m_server.get() {
            server.didFinishInstall(jobDataIdentifier, self, wasSuccessful)
        }
    }

    @cxx
    @implementation
    @MainActor
    func didFinishActivation() {
        let state = self.state()
        if state == .Redundant { return }

        assert(m_server.get() != nil)
        if state != .Activating {
            WTFCrash()
        }
        if let server = m_server.get() {
            server.didFinishActivation(self)
        }
    }

    @cxx
    @implementation
    @MainActor
    func contextTerminated() {
        assert(m_server.get() != nil)
        if let server = m_server.get() {
            server.workerContextTerminated(self)
        }
    }

    /// Sets the worker's skip waiting flag and tries to activate its registration.
    @cxx
    @implementation
    @MainActor
    public func skipWaiting() {
        m_isSkipWaitingFlagSet = true

        assert(m_registration.get() != nil || isTerminating())
        if let registration = m_registration.get() {
            registration.tryActivate()
        }
    }

    @cxx
    @implementation
    @MainActor
    func setHasPendingEvents(_ hasPendingEvents: Bool) {
        if m_hasPendingEvents == hasPendingEvents { return }

        m_hasPendingEvents = hasPendingEvents
        if m_hasPendingEvents { return }

        guard let registration = m_registration.get() else { return }

        if registration.isUnregistered() && registration.tryClear() { return }

        registration.tryActivate()
    }

    @cxx
    @implementation
    @MainActor
    func setState(_ state: WebCore.SWServerWorker.State) {
        assert(state != .Running || m_registration.get() != nil)
        assert(state != .Running || m_state != .Terminating)
        m_state = state

        switch state {
        case .Running:
            needsRunning()
            m_shouldSkipHandleFetch = false
        case .Terminating:
            callWhenActivatedHandler(false)
        case .NotRunning:
            let isActivateEventAlreadyFired = m_isActivateEventFired
            terminationCompleted()
            callWhenActivatedHandler(false)

            if m_data.state == .Activating && isActivateEventAlreadyFired {
                didFinishActivation()
            }
        @unknown default:
            break
        }
    }

    @cxx
    @implementation
    @MainActor
    func didFailHeartBeatCheck() { terminate() }

    @cxx
    @implementation
    @MainActor
    func workerThreadMode() -> WebCore.WorkerThreadMode {
        if let server = m_server.get(), server.shouldRunServiceWorkersOnMainThreadForTesting() { return .UseMainThread }
        if serviceWorkerPageIdentifier().hasValue { return .UseMainThread }
        return .CreateNewThread
    }

    /// The service worker page of the worker's registration, if it has one.
    @cxx
    @implementation
    @MainActor
    public func serviceWorkerPageIdentifier() -> WebCore.OptionalScriptExecutionContextIdentifier {
        guard let registration = m_registration.get() else { return WebCore.OptionalScriptExecutionContextIdentifier() }
        return registration.serviceWorkerPageIdentifier()
    }

    @cxx
    @implementation
    @MainActor
    func decrementFunctionalEventCounter() {
        assert(m_functionalEventCounter != 0)
        m_functionalEventCounter &-= 1
        terminateIfPossible()
    }

    @cxx
    @implementation
    @MainActor
    func setAsInspected(_ isInspected: Bool) {
        m_isInspected = isInspected
        terminateIfPossible()
    }

    /// Implements `hasRegistration()`.
    @cxx
    @implementation
    @MainActor
    public func hasRegistration() -> Bool {
        m_registration.get() != nil
    }

    @MainActor
    func registration() -> WebCore.SWServerRegistration? {
        m_registration.get()
    }

    /// Whether the client's controlling registration is this worker's.
    @cxx
    @implementation
    @MainActor
    public func isClientActiveServiceWorker(_ clientIdentifier: WebCore.ScriptExecutionContextIdentifier) -> Bool {
        guard let server = m_server.get() else { return false }
        let registrationIdentifier = server.clientIdentifierToControllingRegistration(clientIdentifier)
        guard let registrationIdentifier = registrationIdentifier.value else { return false }
        return registrationIdentifier.isEqual(m_data.registrationIdentifier)
    }

    @cxx
    @implementation
    @MainActor
    func registerServiceWorkerConnection(_ connectionIdentifier: WebCore.SWServerConnectionIdentifier) {
        let key = connectionIdentifier.toUInt64()
        workerState.withStorage { s in
            if var entry = s.connectionsWithServiceWorker[key] {
                entry.count += 1
                s.connectionsWithServiceWorker[key] = entry
            } else {
                s.connectionsWithServiceWorker[key] = (connectionIdentifier, 1)
            }
        }
    }

    @cxx
    @implementation
    @MainActor
    func unregisterServiceWorkerConnection(_ connectionIdentifier: WebCore.SWServerConnectionIdentifier) {
        let key = connectionIdentifier.toUInt64()
        workerState.withStorage { s in
            guard var entry = s.connectionsWithServiceWorker[key] else { return }
            if entry.count <= 1 {
                s.connectionsWithServiceWorker.removeValue(forKey: key)
            } else {
                entry.count -= 1
                s.connectionsWithServiceWorker[key] = entry
            }
        }
    }

    @cxx
    @implementation
    @MainActor
    func shouldPersistToDisk() -> Bool {
        guard let registration = m_registration.get() else { return false }
        return !registration.serviceWorkerPageIdentifier().hasValue
    }
}

extension WebCore.SWServerWorker {
    // https://w3c.github.io/ServiceWorker/#get-router-source
    /// The source of the first route whose condition matches the request.
    @cxx
    @implementation
    @MainActor
    public func getRouterSource(
        _ mode: WebCore.FetchOptionsMode,
        _ destination: WebCore.FetchOptionsDestination,
        _ url: WTF.URL,
        _ httpMethod: WTF.String
    ) -> WebCore.OptionalRouterSource {
        let isRunning = isRunning()
        let existingCount = m_routes.size()
        for index in 0..<existingCount
        where m_routes[index].condition.matches(mode, destination, url, httpMethod, isServiceWorkerRunning: isRunning) {
            return WebCore.OptionalRouterSource(m_routes[index].source)
        }
        return WebCore.OptionalRouterSource()
    }

    /// The source of a request that no route matches.
    @cxx
    @implementation
    @MainActor
    public func defaultRouterSource() -> WebCore.RouterSource {
        WebCore.makeRouterSource(m_shouldSkipHandleFetch ? .Network : .FetchEvent)
    }
}
