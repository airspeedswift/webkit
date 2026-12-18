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
internal import WebCore_Private.Core.CookieChangeSubscription
internal import WebCore_Private.Core.ExceptionCode
internal import WebCore_Private.Core.ExceptionData
public import WebCore_Private.Core.FetchOptions
internal import WebCore_Private.Core.HTTPParsers
internal import WebCore_Private.Core.SWServer
internal import WebCore_Private.Core.SWServerRegistration
internal import WebCore_Private.Core.SWServerWorker
internal import WebCore_Private.Core.ScriptExecutionContextIdentifier
internal import WebCore_Private.Core.ServiceWorkerRegistrationData
internal import WebCore_Private.Core.ServiceWorkerTypes
internal import WebCore_Private.Core.ServiceWorkerUpdateViaCache
internal import wtf.Core.MonotonicTime
internal import wtf.Core.WallTime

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

private struct SWCookieSubscriptionKey: Hashable {
    let name: WTF.String
    let url: WTF.String

    init(_ subscription: WebCore.CookieChangeSubscription) {
        name = subscription.name
        url = subscription.url
    }

    static func == (lhs: SWCookieSubscriptionKey, rhs: SWCookieSubscriptionKey) -> Bool {
        lhs.name == rhs.name && lhs.url == rhs.url
    }

    func hash(into hasher: inout Swift.Hasher) {
        hasher.combine((UInt64(name.hash()) &* 0x9E37_79B9_7F4A_7C15) ^ UInt64(url.hash()))
    }
}

@MainActor
private final class SWServerRegistrationState {
    var updateViaCache: WebCore.ServiceWorkerUpdateViaCache
    var scopeURL: WTF.URL
    var scriptURL: WTF.URL
    var serviceWorkerPageIdentifier: WebCore.OptionalScriptExecutionContextIdentifier

    var preInstallationWorker: WebCore.SWServerWorker?
    var installingWorker: WebCore.SWServerWorker?
    var waitingWorker: WebCore.SWServerWorker?
    var activeWorker: WebCore.SWServerWorker?

    var cookieChangeSubscriptions: [WebCore.CookieChangeSubscription] = []
    var cookieChangeSubscriptionKeys: Set<SWCookieSubscriptionKey> = []

    var lastUpdateTime = WTF.WallTime()
    var connectionsWithClientRegistrations = FlatUInt64Map<(id: WebCore.SWServerConnectionIdentifier, count: Int)>()
    let creationTime = WTF.MonotonicTime.now()
    var clientsUsingRegistration = FlatUInt64Map<FlatHashMap<SWClientIDKey, WebCore.ScriptExecutionContextIdentifier>>()

    var softUpdateTimer: SWMainThreadTimer?
    var isAppInitiated = true

    init(
        updateViaCache: WebCore.ServiceWorkerUpdateViaCache,
        scopeURL: WTF.URL,
        scriptURL: WTF.URL,
        serviceWorkerPageIdentifier: WebCore.OptionalScriptExecutionContextIdentifier
    ) {
        self.updateViaCache = updateViaCache
        var normalizedScopeURL = scopeURL
        normalizedScopeURL.removeFragmentIdentifier()
        self.scopeURL = normalizedScopeURL
        self.scriptURL = scriptURL
        self.serviceWorkerPageIdentifier = serviceWorkerPageIdentifier
    }
}

@MainActor
private let swServerRegistrationStates = MainThreadStateTable<SWServerRegistrationState>()

#if canImport(os)
private let swRegistrationLogger = os.Logger(subsystem: "com.apple.WebKit", category: "ServiceWorker")
#endif

extension WebCore.SWServerRegistration {
    private var protectedServer: WebCore.SWServer {
        // swift-format-ignore: NeverForceUnwrap
        m_server.get()!
    }

    @MainActor
    private var state: SWServerRegistrationState {
        // swift-format-ignore: NeverForceUnwrap
        swServerRegistrationStates.state(for: m_swiftKey.toUInt64())!
    }

    /// Implements `swiftInit(_:_:_:_:)`.
    @cxx
    @implementation
    @MainActor
    public func swiftInit(
        _ updateViaCache: WebCore.ServiceWorkerUpdateViaCache,
        _ scopeURL: WTF.URL,
        _ scriptURL: WTF.URL,
        _ serviceWorkerPageIdentifier: WebCore.OptionalScriptExecutionContextIdentifier
    ) {
        let newState = SWServerRegistrationState(
            updateViaCache: updateViaCache,
            scopeURL: scopeURL,
            scriptURL: scriptURL,
            serviceWorkerPageIdentifier: serviceWorkerPageIdentifier
        )
        swServerRegistrationStates.insert(for: m_swiftKey.toUInt64()) { newState }
    }

    /// Implements `swiftDestroy()`.
    @cxx
    @implementation
    @MainActor
    public func swiftDestroy() {
        if let oldState = swServerRegistrationStates.take(for: m_swiftKey.toUInt64()) {
            assert(!(oldState.preInstallationWorker?.isRunning() ?? false))
            assert(!(oldState.installingWorker?.isRunning() ?? false))
            assert(!(oldState.waitingWorker?.isRunning() ?? false))
            assert(!(oldState.activeWorker?.isRunning() ?? false))
            oldState.softUpdateTimer?.stop()
        }
    }

    /// Implements `getNewestWorker()`.
    @cxx
    @implementation
    @MainActor
    public func getNewestWorker() -> WebCore.RefPtrSWServerWorker {
        let state = self.state
        if let worker = state.installingWorker { return WebCore.RefPtrSWServerWorker(worker) }
        if let worker = state.waitingWorker { return WebCore.RefPtrSWServerWorker(worker) }
        if let worker = state.activeWorker { return WebCore.RefPtrSWServerWorker(worker) }
        return WebCore.RefPtrSWServerWorker()
    }

    /// Implements `data()`.
    @cxx
    @implementation
    @MainActor
    public func data() -> WebCore.ServiceWorkerRegistrationData {
        let state = self.state
        let installingData =
            state.installingWorker.map { WebCore.OptionalServiceWorkerData($0.dataValue()) } ?? WebCore.OptionalServiceWorkerData()
        let waitingData =
            state.waitingWorker.map { WebCore.OptionalServiceWorkerData($0.dataValue()) } ?? WebCore.OptionalServiceWorkerData()
        let activeData = state.activeWorker.map { WebCore.OptionalServiceWorkerData($0.dataValue()) } ?? WebCore.OptionalServiceWorkerData()
        return WebCore.ServiceWorkerRegistrationData(
            key: keyValue(),
            identifier: identifierValue(),
            scopeURL: state.scopeURL,
            updateViaCache: state.updateViaCache,
            lastUpdateTime: state.lastUpdateTime,
            installingWorker: installingData,
            waitingWorker: waitingData,
            activeWorker: activeData
        )
    }

    /// Implements `setLastUpdateTime(_:)`.
    @cxx
    @implementation
    @MainActor
    public func setLastUpdateTime(_ time: WTF.WallTime) {
        let state = self.state
        state.lastUpdateTime = time
        let regID = identifierValue()
        forEachActiveConnection(state: state) { connection in
            connection.setRegistrationLastUpdateTime(regID, time)
        }
    }

    /// Implements `lastUpdateTime()`.
    @cxx
    @implementation
    @MainActor
    public func lastUpdateTime() -> WTF.WallTime {
        state.lastUpdateTime
    }

    /// Implements `isStale()`.
    @cxx
    @implementation
    @MainActor
    public func isStale() -> Bool {
        let lastUpdate = state.lastUpdateTime
        if lastUpdate.secondsSinceEpoch().value() == 0 { return false }
        return WTF.WallTime.now().secondsSinceEpoch().value() - lastUpdate.secondsSinceEpoch().value() > 86400.0
    }

    /// Implements `setUpdateViaCache(_:)`.
    @cxx
    @implementation
    @MainActor
    public func setUpdateViaCache(_ updateViaCache: WebCore.ServiceWorkerUpdateViaCache) {
        let state = self.state
        state.updateViaCache = updateViaCache
        let regID = identifierValue()
        forEachActiveConnection(state: state) { connection in
            connection.setRegistrationUpdateViaCache(regID, updateViaCache)
        }
    }

    /// Implements `updateViaCache()`.
    @cxx
    @implementation
    @MainActor
    public func updateViaCache() -> WebCore.ServiceWorkerUpdateViaCache {
        state.updateViaCache
    }

    /// Implements `updateRegistrationState(_:_:)`.
    @cxx
    @implementation
    @MainActor
    public func updateRegistrationState(_ registrationState: WebCore.ServiceWorkerRegistrationState, _ worker: WebCore.SWServerWorker?) {
        let state = self.state
        switch registrationState {
        case .Installing:
            assert(
                state.installingWorker.map { !$0.isRunning() || state.waitingWorker?.identifier().isEqual($0.identifier()) == true } ?? true
            )
            state.installingWorker = worker
        case .Waiting:
            assert(
                state.waitingWorker.map { !$0.isRunning() || state.activeWorker?.identifier().isEqual($0.identifier()) == true } ?? true
            )
            state.waitingWorker = worker
        case .Active:
            assert(state.activeWorker == nil || !(state.activeWorker?.isRunning() ?? false))
            state.activeWorker = worker
        @unknown default:
            break
        }

        if !state.connectionsWithClientRegistrations.isEmpty {
            let workerData = worker.map { WebCore.OptionalServiceWorkerData($0.dataValue()) } ?? WebCore.OptionalServiceWorkerData()
            let regID = identifierValue()
            forEachActiveConnection(state: state) { connection in
                connection.updateRegistrationStateInClient(regID, registrationState, workerData)
            }
        }
    }

    /// Implements `updateWorkerState(_:_:)`.
    @cxx
    @implementation
    @MainActor
    public func updateWorkerState(_ worker: WebCore.SWServerWorker, _ workerState: WebCore.ServiceWorkerState) {
        worker.setState(workerState)
    }

    /// Implements `fireUpdateFoundEvent()`.
    @cxx
    @implementation
    @MainActor
    public func fireUpdateFoundEvent() {
        let state = self.state
        let regID = identifierValue()
        forEachActiveConnection(state: state) { connection in
            connection.fireUpdateFoundEvent(regID)
        }
    }

    @cxx
    @implementation
    @MainActor
    func addClientServiceWorkerRegistration(_ connectionIdentifier: WebCore.SWServerConnectionIdentifier) {
        let state = self.state
        let key = connectionIdentifier.toUInt64()
        if var entry = state.connectionsWithClientRegistrations[key] {
            entry.count += 1
            state.connectionsWithClientRegistrations[key] = entry
        } else {
            state.connectionsWithClientRegistrations[key] = (connectionIdentifier, 1)
        }
    }

    @cxx
    @implementation
    @MainActor
    func removeClientServiceWorkerRegistration(_ connectionIdentifier: WebCore.SWServerConnectionIdentifier) {
        let state = self.state
        let key = connectionIdentifier.toUInt64()
        guard var entry = state.connectionsWithClientRegistrations[key] else { return }
        if entry.count <= 1 {
            state.connectionsWithClientRegistrations.removeValue(forKey: key)
        } else {
            entry.count -= 1
            state.connectionsWithClientRegistrations[key] = entry
        }
    }

    @cxx
    @implementation
    @MainActor
    func setPreInstallationWorker(_ worker: WebCore.SWServerWorker?) {
        state.preInstallationWorker = worker
    }

    /// Implements `preInstallationWorkerWeak()`.
    @cxx
    @implementation
    @MainActor
    public func preInstallationWorkerWeak() -> WebCore.WeakPtrSWServerWorker {
        state.preInstallationWorker?.weakSelf() ?? WebCore.WeakPtrSWServerWorker()
    }

    /// Implements `installingWorkerWeak()`.
    @cxx
    @implementation
    @MainActor
    public func installingWorkerWeak() -> WebCore.WeakPtrSWServerWorker {
        state.installingWorker?.weakSelf() ?? WebCore.WeakPtrSWServerWorker()
    }

    /// Implements `waitingWorkerWeak()`.
    @cxx
    @implementation
    @MainActor
    public func waitingWorkerWeak() -> WebCore.WeakPtrSWServerWorker {
        state.waitingWorker?.weakSelf() ?? WebCore.WeakPtrSWServerWorker()
    }

    /// Implements `activeWorkerWeak()`.
    @cxx
    @implementation
    @MainActor
    public func activeWorkerWeak() -> WebCore.WeakPtrSWServerWorker {
        state.activeWorker?.weakSelf() ?? WebCore.WeakPtrSWServerWorker()
    }

    /// Implements `creationTime()`.
    @cxx
    @implementation
    @MainActor
    public func creationTime() -> WTF.MonotonicTime {
        state.creationTime
    }

    /// Implements `hasClientsUsingRegistration()`.
    @cxx
    @implementation
    @MainActor
    public func hasClientsUsingRegistration() -> Bool {
        !state.clientsUsingRegistration.isEmpty
    }

    @cxx
    @implementation
    @MainActor
    func addClientUsingRegistration(_ clientIdentifier: WebCore.ScriptExecutionContextIdentifier) {
        let state = self.state
        let processKey = clientIdentifier.processIdentifier().toUInt64()
        let clientKey = SWClientIDKey(clientIdentifier)
        assert(state.clientsUsingRegistration[processKey]?.contains(clientKey) != true)
        state.clientsUsingRegistration.withValue(forKey: processKey, default: FlatHashMap.init) { clients in
            clients[clientKey] = clientIdentifier
        }
    }

    @cxx
    @implementation
    @MainActor
    func removeClientUsingRegistration(_ clientIdentifier: WebCore.ScriptExecutionContextIdentifier) {
        let state = self.state
        let processKey = clientIdentifier.processIdentifier().toUInt64()
        let clientKey = SWClientIDKey(clientIdentifier)
        let found = state.clientsUsingRegistration.withExistingValueRemovingIfEmpty(forKey: processKey) { clients in
            let removed = clients.removeValue(forKey: clientKey)
            assert(removed != nil)
            return clients.isEmpty
        }
        if !found {
            assertionFailure()
            return
        }
        handleClientUnload()
    }

    @cxx
    @implementation
    @MainActor
    func unregisterServerConnection(_ serverConnectionIdentifier: WebCore.SWServerConnectionIdentifier) {
        let state = self.state
        let key = serverConnectionIdentifier.toUInt64()
        state.connectionsWithClientRegistrations.removeValue(forKey: key)
        state.clientsUsingRegistration.removeValue(forKey: key)
    }

    // https://w3c.github.io/ServiceWorker/#notify-controller-change
    @cxx
    @implementation
    @MainActor
    func notifyClientsOfControllerChange() {
        let state = self.state
        if state.clientsUsingRegistration.isEmpty { return }
        let newController =
            state.activeWorker.map { WebCore.OptionalServiceWorkerData($0.dataValue()) } ?? WebCore.OptionalServiceWorkerData()
        let server = protectedServer
        for connKey in state.clientsUsingRegistration.keys.sorted() {
            guard let clients = state.clientsUsingRegistration[connKey],
                let firstClient = clients.values.first,
                let connection = server.connection(firstClient.processIdentifier())
            else {
                continue
            }
            var clientSet = WebCore.ScriptExecutionContextIdentifierSet()
            for clientID in clients.values {
                Self.addClientIdentifier(&clientSet, clientID)
            }
            connection.notifyClientsOfControllerChange(clientSet, newController)
        }
    }

    private static func addClientIdentifier(
        _ set: inout WebCore.ScriptExecutionContextIdentifierSet,
        _ identifier: WebCore.ScriptExecutionContextIdentifier
    ) {
        // Safety: HashSet::add returns an iterator-bearing AddResult that is immediately discarded.
        _ = unsafe set.add(identifier)
    }

    @cxx
    @implementation
    @MainActor
    func controlClient(_ identifier: WebCore.ScriptExecutionContextIdentifier) {
        guard let activeWorker = self.activeWorker() else {
            assertionFailure()
            return
        }
        addClientUsingRegistration(identifier)
        var identifiers = WebCore.ScriptExecutionContextIdentifierSet()
        Self.addClientIdentifier(&identifiers, identifier)
        if let connection = protectedServer.connection(identifier.processIdentifier()) {
            connection.notifyClientsOfControllerChange(identifiers, WebCore.OptionalServiceWorkerData(activeWorker.dataValue()))
        }
    }

    // https://w3c.github.io/ServiceWorker/#clear-registration
    @cxx
    @implementation
    @MainActor
    func clear() {
        #if canImport(os)
        swRegistrationLogger.log("SWServerRegistration::clear \(self.identifierValue().toUInt64(), privacy: .public)")
        #endif
        terminateWorkersForServiceWorkerPageDisconnect()
        notifyClientsOfControllerChange()
        protectedServer.removeRegistration(identifierValue())
    }

    @cxx
    @implementation
    @MainActor
    func terminateWorkersForServiceWorkerPageDisconnect() {
        if let preInstallationWorker = state.preInstallationWorker {
            assert(preInstallationWorker.state() == .Parsed)
            preInstallationWorker.terminate()
            state.preInstallationWorker = nil
        }

        let installing = installingWorker()
        if let installing {
            installing.terminate()
            updateRegistrationState(.Installing, nil)
        }
        let waiting = waitingWorker()
        if let waiting {
            waiting.terminate()
            updateRegistrationState(.Waiting, nil)
        }
        let active = activeWorker()
        if let active {
            active.terminate()
            updateRegistrationState(.Active, nil)
        }

        if let installing {
            updateWorkerState(installing, .Redundant)
        }
        if let waiting {
            updateWorkerState(waiting, .Redundant)
        }
        if let active {
            updateWorkerState(active, .Redundant)
        }
    }

    // https://w3c.github.io/ServiceWorker/#try-clear-registration-algorithm
    @cxx
    @implementation
    @MainActor
    func tryClear() -> Bool {
        let state = self.state
        if !state.clientsUsingRegistration.isEmpty { return false }

        if let worker = state.installingWorker, worker.hasPendingEvents() { return false }
        if let worker = state.waitingWorker, worker.hasPendingEvents() { return false }
        if let worker = state.activeWorker, worker.hasPendingEvents() { return false }

        clear()
        return true
    }

    // https://w3c.github.io/ServiceWorker/#try-activate-algorithm
    @cxx
    @implementation
    @MainActor
    func tryActivate() {
        let state = self.state
        guard let waitingWorker = state.waitingWorker else { return }
        if let activeWorker = state.activeWorker {
            if activeWorker.state() == .Activating { return }
            if !activeWorker.hasPendingEvents() && (state.clientsUsingRegistration.isEmpty || waitingWorker.isSkipWaitingFlagSet()) {
                activate()
            }
            return
        }
        activate()
    }

    // https://w3c.github.io/ServiceWorker/#activate
    @cxx
    @implementation
    @MainActor
    func activate() {
        let state = self.state
        guard let waiting = state.waitingWorker else { return }

        if let worker = state.activeWorker {
            worker.terminate()
            updateWorkerState(worker, .Redundant)
        }
        updateRegistrationState(.Active, waiting)
        updateRegistrationState(.Waiting, nil)
        // swift-format-ignore: NeverForceUnwrap
        let activeWorker = state.activeWorker!
        updateWorkerState(activeWorker, .Activating)

        let server = protectedServer
        server.resolveRegistrationReadyRequests(self)
        notifyClientsOfControllerChange()

        assert(state.activeWorker != nil)
        // swift-format-ignore: NeverForceUnwrap
        server.runServiceWorkerAndFireActivateEvent(state.activeWorker!)
    }

    // https://w3c.github.io/ServiceWorker/#activate (post activate event steps).
    @cxx
    @implementation
    @MainActor
    func didFinishActivation(_ serviceWorkerIdentifier: WebCore.ServiceWorkerIdentifier) {
        guard let activeWorker = state.activeWorker, activeWorker.identifier().isEqual(serviceWorkerIdentifier) else { return }

        updateWorkerState(activeWorker, .Activated)
    }

    @cxx
    @implementation
    @MainActor
    func isUnregistered() -> Bool {
        guard let current = protectedServer.getRegistration(keyValue()) else { return true }
        return !current.identifierValue().isEqual(identifierValue())
    }

    // https://w3c.github.io/ServiceWorker/#on-client-unload-algorithm
    @cxx
    @implementation
    @MainActor
    func handleClientUnload() {
        if hasClientsUsingRegistration() { return }
        if isUnregistered() && tryClear() { return }
        tryActivate()
    }

    /// Whether a fetch with these options should start a soft update.
    @cxx
    @implementation
    @MainActor
    public func shouldSoftUpdate(_ options: WebCore.FetchOptions) -> Bool {
        if options.mode == .Navigate { return true }

        return WebCore.isNonSubresourceRequest(options.destination) && isStale()
    }

    /// Implements `scheduleSoftUpdate(_:)`.
    @cxx
    @implementation
    @MainActor
    public func scheduleSoftUpdate(_ isAppInitiated: WebCore.IsAppInitiated) {
        let state = self.state
        if state.softUpdateTimer?.isActive == true { return }
        state.isAppInitiated = isAppInitiated == .Yes
        #if canImport(os)
        swRegistrationLogger.log("SWServerRegistration::softUpdateIfNeeded")
        #endif
        let timer: SWMainThreadTimer
        if let existing = state.softUpdateTimer {
            timer = existing
        } else {
            timer = SWMainThreadTimer()
            state.softUpdateTimer = timer
        }
        let weakReg = weakSelf()
        timer.startOneShot(seconds: 1.0) {
            weakReg.get()?.softUpdate()
        }
    }

    @cxx
    @implementation
    @MainActor
    func softUpdate() { protectedServer.softUpdate(self) }

    /// Implements `scopeURLWithoutFragment()`.
    @cxx
    @implementation
    @MainActor
    public func scopeURLWithoutFragment() -> WTF.URL {
        state.scopeURL
    }

    /// Implements `scriptURL()`.
    @cxx
    @implementation
    @MainActor
    public func scriptURL() -> WTF.URL {
        state.scriptURL
    }

    /// Implements `isAppInitiated()`.
    @cxx
    @implementation
    @MainActor
    public func isAppInitiated() -> Bool {
        state.isAppInitiated
    }

    /// Implements `serviceWorkerPageIdentifier()`.
    @cxx
    @implementation
    @MainActor
    public func serviceWorkerPageIdentifier() -> WebCore.OptionalScriptExecutionContextIdentifier {
        state.serviceWorkerPageIdentifier
    }

    @cxx
    @implementation
    @MainActor
    func setServiceWorkerPageIdentifier(_ identifier: WebCore.OptionalScriptExecutionContextIdentifier) {
        state.serviceWorkerPageIdentifier = identifier
    }

    // https://w3c.github.io/ServiceWorker/#dom-navigationpreloadmanager-enable, steps run in parallel.
    /// Implements `enableNavigationPreload()`.
    @cxx
    @implementation
    @MainActor
    public func enableNavigationPreload() -> WebCore.OptionalExceptionData {
        guard let activeWorker = self.activeWorker() else {
            return WebCore.OptionalExceptionData(WebCore.ExceptionData(code: .InvalidStateError, message: WTF.String("No active worker")))
        }
        m_preloadState.enabled = true
        protectedServer.storeRegistrationForWorkerIfNecessary(activeWorker)
        return WebCore.OptionalExceptionData()
    }

    // https://w3c.github.io/ServiceWorker/#dom-navigationpreloadmanager-disable, steps run in parallel.
    /// Implements `disableNavigationPreload()`.
    @cxx
    @implementation
    @MainActor
    public func disableNavigationPreload() -> WebCore.OptionalExceptionData {
        guard let activeWorker = self.activeWorker() else {
            return WebCore.OptionalExceptionData(WebCore.ExceptionData(code: .InvalidStateError, message: WTF.String("No active worker")))
        }
        m_preloadState.enabled = false
        protectedServer.storeRegistrationForWorkerIfNecessary(activeWorker)
        return WebCore.OptionalExceptionData()
    }

    // https://w3c.github.io/ServiceWorker/#dom-navigationpreloadmanager-setheadervalue, steps run in parallel.
    /// Implements `setNavigationPreloadHeaderValue(_:)`.
    @cxx
    @implementation
    @MainActor
    public func setNavigationPreloadHeaderValue(_ headerValue: WTF.String) -> WebCore.OptionalExceptionData {
        if !WebCore.isValidHTTPHeaderValue(headerValue) {
            return WebCore.OptionalExceptionData(WebCore.ExceptionData(code: .TypeError, message: WTF.String("Invalid header value")))
        }
        guard let activeWorker = self.activeWorker() else {
            return WebCore.OptionalExceptionData(WebCore.ExceptionData(code: .InvalidStateError, message: WTF.String("No active worker")))
        }
        m_preloadState.headerValue = headerValue
        protectedServer.storeRegistrationForWorkerIfNecessary(activeWorker)
        return WebCore.OptionalExceptionData()
    }

    /// Implements `addCookieChangeSubscriptions(_:)`.
    @cxx
    @implementation
    @MainActor
    public func addCookieChangeSubscriptions(_ subscriptions: WebCore.CookieChangeSubscriptionVector) {
        let state = self.state
        let count = Int(subscriptions.size())
        state.cookieChangeSubscriptions.reserveCapacity(state.cookieChangeSubscriptions.count + count)
        for index in 0..<count {
            let subscription = subscriptions[index]
            let key = SWCookieSubscriptionKey(subscription)
            if state.cookieChangeSubscriptionKeys.insert(key).inserted {
                state.cookieChangeSubscriptions.append(subscription)
            }
        }
    }

    /// Implements `removeCookieChangeSubscriptions(_:)`.
    @cxx
    @implementation
    @MainActor
    public func removeCookieChangeSubscriptions(_ subscriptions: WebCore.CookieChangeSubscriptionVector) {
        let state = self.state
        var toRemove: Set<SWCookieSubscriptionKey> = []
        for index in 0..<subscriptions.size() {
            toRemove.insert(SWCookieSubscriptionKey(subscriptions[index]))
        }
        state.cookieChangeSubscriptionKeys.subtract(toRemove)
        state.cookieChangeSubscriptions.removeAll { toRemove.contains(SWCookieSubscriptionKey($0)) }
    }

    /// Implements `cookieChangeSubscriptions()`.
    @cxx
    @implementation
    @MainActor
    public func cookieChangeSubscriptions() -> WebCore.CookieChangeSubscriptionVector {
        let subscriptions = state.cookieChangeSubscriptions
        var result = WebCore.CookieChangeSubscriptionVector()
        result.reserveInitialCapacity(subscriptions.count)
        for subscription in subscriptions {
            result.append(consuming: subscription)
        }
        return result
    }

    @MainActor
    var clientRegistrationConnectionCount: Int {
        state.connectionsWithClientRegistrations.count
    }

    @MainActor
    func forEachClientRegistrationConnectionID(_ body: (UInt64, WebCore.SWServerConnectionIdentifier) -> Void) {
        state.connectionsWithClientRegistrations.forEachEntry { key, entry in
            body(key, entry.id)
        }
    }

    @inline(__always)
    @MainActor
    private func forEachActiveConnection(
        state: SWServerRegistrationState? = nil,
        _ body: (WebCore.SWServer.Connection) -> Void
    ) {
        let state = state ?? self.state
        let count = state.connectionsWithClientRegistrations.count
        if count == 0 { return }
        let server = protectedServer
        if count == 1 {
            state.connectionsWithClientRegistrations.forEachEntry { _, entry in
                if let connection = server.connection(entry.id) {
                    body(connection)
                }
            }
            return
        }
        forEachActiveConnectionSlowPath(state: state, server: server, body)
    }

    @inline(never)
    @MainActor
    private func forEachActiveConnectionSlowPath(
        state: SWServerRegistrationState,
        server: WebCore.SWServer,
        _ body: (WebCore.SWServer.Connection) -> Void
    ) {
        var keys = state.connectionsWithClientRegistrations.keys
        if keys.count <= 16 {
            for i in 1..<keys.count {
                let key = keys[i]
                var j = i &- 1
                while j >= 0 && keys[j] > key {
                    keys[j &+ 1] = keys[j]
                    j &-= 1
                }
                keys[j &+ 1] = key
            }
        } else {
            keys.sort()
        }
        for key in keys {
            if let entry = state.connectionsWithClientRegistrations[key],
                let connection = server.connection(entry.id)
            {
                body(connection)
            }
        }
    }

    /// Implements `activeConnections()`.
    @cxx
    @implementation
    @MainActor
    public func activeConnections() -> WebCore.SWServer.RefConnectionVector {
        let state = self.state
        var result = WebCore.SWServer.RefConnectionVector()
        let count = state.connectionsWithClientRegistrations.count
        if count == 0 { return result }
        result.reserveInitialCapacity(count)
        forEachActiveConnection(state: state) { connection in
            result.append(consuming: WebCore.SWServer.RefConnection(connection))
        }
        return result
    }
}
