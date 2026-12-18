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

import CoreFoundation
import WebKit_Internal
import wtf

extension WebCore.SWServer {
    fileprivate func forEachContextConnection(
        for domain: WebCore.RegistrableDomain,
        _ body: (WebCore.SWServerToContextConnection) -> Void
    ) {
        for coep: WebCore.CrossOriginEmbedderPolicyValue in [.UnsafeNone, .RequireCORP, .Credentialless] {
            if let connection = contextConnectionForRegistrableDomain(domain, coep) {
                body(connection)
            }
        }
    }
}

// MARK: - Per-instance Swift state

private struct ClientIdentifierKey: Hashable {
    let high: UInt64
    let low: UInt64
    let processID: UInt64

    init(_ identifier: WebCore.ScriptExecutionContextIdentifier) {
        let uuid = WebCore.SWServer.contextIdentifierObject(identifier)
        self.high = uuid.high()
        self.low = uuid.low()
        self.processID = identifier.processIdentifier().toUInt64()
    }
}

private struct WebSWServerConnectionState {
    var clientOrigins: [ClientIdentifierKey: (WebCore.ScriptExecutionContextIdentifier, WebCore.ClientOrigin)] = [:]
    var unregisterJobs: [UInt64: (WebKit.WebSWServerConnection.UnregisterJobResult) -> Void] = [:]
}

private struct RegistrationKeyHash: Hashable {
    let topOrigin: Swift.String
    let scope: Swift.String

    init(_ key: WebCore.ServiceWorkerRegistrationKey) {
        self.topOrigin = key.topOriginCopy().toString().description
        self.scope = key.scopeCopy().stringCopy().description
    }
}

private final class ContextDataBox {
    private var value: WebCore.ServiceWorkerContextData?
    init(consuming value: consuming WebCore.ServiceWorkerContextData) { self.value = .some(value) }
    func take() -> WebCore.ServiceWorkerContextData {
        // swift-format-ignore: NeverForceUnwrap
        value.take()!
    }
}

@MainActor
private final class RegistrationUpdateTimer {
    private var timer: CFRunLoopTimer?
    private var handler: (@MainActor () -> Void)?

    func startOneShot(seconds: Double, _ handler: @escaping @MainActor () -> Void) {
        stop()
        self.handler = handler
        let cfTimer = CFRunLoopTimerCreateWithHandler(kCFAllocatorDefault, CFAbsoluteTimeGetCurrent() + seconds, 0, 0, 0) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.timer = nil
                let callback = self.handler
                self.handler = nil
                callback?()
            }
        }
        self.timer = cfTimer
        if let cfTimer {
            CFRunLoopAddTimer(CFRunLoopGetMain(), cfTimer, CFRunLoopMode.commonModes)
        }
    }

    func stop() {
        handler = nil
        if let cfTimer = timer {
            timer = nil
            CFRunLoopTimerInvalidate(cfTimer)
        }
    }

    deinit {
        if let cfTimer = timer {
            CFRunLoopTimerInvalidate(cfTimer)
        }
    }
}

private struct WebSWRegistrationStoreState {
    var updates: [RegistrationKeyHash: (WebCore.ServiceWorkerRegistrationKey, ContextDataBox?)] = [:]
    var flushScheduled: Bool = false
    var updateTimer: RegistrationUpdateTimer?
}

private struct WebSWOriginStoreState {
    var connections: [UInt64: WebKit.WebSWServerConnection.WeakSelf] = [:]
}

@MainActor
private let serverConnectionStates = MainActorStateTable<WebSWServerConnectionState>()
@MainActor
private let registrationStoreStates = MainActorStateTable { WebSWRegistrationStoreState() }
@MainActor
private let originStoreStates = MainActorStateTable { WebSWOriginStoreState() }

internal final class NonCopyableBox<T: ~Copyable> {
    private var value: T?
    init(consuming value: consuming T) { self.value = .some(value) }
    func take() -> T {
        // swift-format-ignore: NeverForceUnwrap
        value.take()!
    }
}

// MARK: - WebSWServerConnection

@MainActor
extension WebKit.WebSWServerConnection {
    private var logPrefix: Swift.String { "\(swiftKey()) - WebSWServerConnection::" }
    private var contentConnection: IPC.Connection { ipcConnection() }
    private var serviceWorkerContextConnection: WebKit.WebSWServerToContextConnection? {
        m_networkConnectionToWebProcess.get()?.swContextConnection()
    }

    private func resolvePushTarget(
        _ registrationID: WebCore.ServiceWorkerRegistrationIdentifier,
        action: Swift.String,
        workerNoun: Swift.String = "a service worker"
    ) -> (registration: WebCore.SWServerRegistration?, session: WebKit.NetworkSession?, error: WebCore.ExceptionData?) {
        guard let server = server() else {
            return (nil, nil, WebCore.ExceptionData(code: .InvalidStateError, message: WTF.String("\(action) requires a server")))
        }
        guard let registration = server.getRegistration(registrationID) else {
            return (nil, nil, WebCore.ExceptionData(code: .InvalidStateError, message: WTF.String("\(action) requires \(workerNoun)")))
        }
        guard let session = checkedSession().get() else {
            return (nil, nil, WebCore.ExceptionData(code: .InvalidStateError, message: WTF.String("No active network session")))
        }
        return (registration, session, nil)
    }

    private func resolveNavigationPreloadRegistration(
        _ registrationID: WebCore.ServiceWorkerRegistrationIdentifier,
        emptyServerMessage: Bool = false
    ) -> (registration: WebCore.SWServerRegistration?, error: WebCore.ExceptionData?) {
        guard let server = server() else {
            let msg = emptyServerMessage ? WTF.String() : WTF.String("No server")
            return (nil, WebCore.ExceptionData(code: .InvalidStateError, message: msg))
        }
        guard let registration = server.getRegistration(registrationID) else {
            return (nil, WebCore.ExceptionData(code: .InvalidStateError, message: WTF.String("No registration")))
        }
        return (registration, nil)
    }

    // MARK: Lifecycle

    @cxx
    @implementation
    func didInitialize() {
        serverConnectionStates.insert(for: swiftKey()) { WebSWServerConnectionState() }
        checkedSession().get()?.registerSWServerConnection(self)
    }

    @cxx
    @implementation
    func willDestroy() {
        checkedSession().get()?.unregisterSWServerConnection(self)
        let (clients, jobs) = serverConnectionStates.withState(for: swiftKey()) { state in
            let clients = Array(state.clientOrigins.values)
            let jobs = Array(state.unregisterJobs.values)
            state.clientOrigins.removeAll()
            state.unregisterJobs.removeAll()
            return (clients, jobs)
        }
        if let server = server() {
            for (clientID, clientOrigin) in clients {
                server.unregisterServiceWorkerClient(clientOrigin, clientID)
            }
        }
        for completion in jobs { completion(WTF.makeExpected(false)) }
        serverConnectionStates.remove(for: swiftKey())
    }

    @cxx
    @implementation
    func protectedNetworkProcess() -> Self.NetworkProcessRefPtr {
        m_networkConnectionToWebProcess.get() != nil
            ? Self.NetworkProcessRefPtr(WebKit.NetworkProcess.singleton()) : Self.NetworkProcessRefPtr()
    }

    @cxx
    @implementation
    func sharedPreferencesForWebProcess() -> WebKit.OptionalSharedPreferencesForWebProcess {
        m_networkConnectionToWebProcess.get()?.sharedPreferencesForWebProcess() ?? WebKit.OptionalSharedPreferencesForWebProcess()
    }

    @cxx
    @implementation
    func checkedSession() -> WebKit.ServiceWorkerFetchTask.NetworkSessionCheckedPtr {
        if let session = protectedNetworkProcess().get()?.networkSession(sessionID()) {
            return WebKit.ServiceWorkerFetchTask.NetworkSessionCheckedPtr(session)
        }
        return WebKit.ServiceWorkerFetchTask.NetworkSessionCheckedPtr()
    }

    @cxx
    @implementation
    func sessionID() -> PAL.SessionID {
        // swift-format-ignore: NeverForceUnwrap
        server()!.sessionID()
    }

    // MARK: Top-origin validation

    @cxx
    @implementation
    func topOriginValidationFailure(_ origin: WebCore.SecurityOriginData) -> Self.OptionalValidationFailure {
        if origin.isNull() { return .init(.Terminate) }
        guard let networkConnection = m_networkConnectionToWebProcess.get() else { return .init(.Ignore) }
        if !WebKit.NetworkProcess.singleton()
            .allowsFirstPartyForCookies(
                networkConnection.webProcessIdentifier(),
                WebCore.RegistrableDomain(origin)
            )
        {
            return .init(.Terminate)
        }
        return .init()
    }

    @cxx
    @implementation
    func checkTopOrigin(_ origin: WebCore.SecurityOriginData) -> Bool {
        guard let failure = topOriginValidationFailure(origin).value else { return true }
        do throws(InvalidMessage) {
            try messageCheck("failure != IPC::ValidationFailure::Terminate") { failure != .Terminate }
        } catch {
            markMessageInvalid(error, on: contentConnection)
        }
        return false
    }

    // MARK: Client lookup and throttling

    @cxx
    @implementation
    func hasMatchingClient(_ domain: WebCore.RegistrableDomain) -> Bool {
        serverConnectionStates.withState(for: swiftKey()) { state in
            state.clientOrigins.values.contains { _, origin in domain.matches(origin.clientOrigin) }
        }
    }

    @cxx
    @implementation
    func computeThrottleState(_ domain: WebCore.RegistrableDomain) -> Bool {
        guard let server = server() else { return true }
        let connections = server.connectionValues()
        for index in 0..<connections.size() {
            if let connection = Self.asWebSWServerConnection(connections[index].get()),
                !connection.isThrottleable(), connection.hasMatchingClient(domain)
            {
                return false
            }
        }
        return true
    }

    @cxx
    @implementation
    func setThrottleState(_ isThrottleable: Bool) {
        m_isThrottleable = isThrottleable
        updateThrottleState()
    }

    @cxx
    @implementation
    func updateThrottleState() {
        guard let server = server() else { return }
        let clientOrigins = serverConnectionStates.withState(for: swiftKey()) {
            $0.clientOrigins.values.map { $0.1.clientOrigin }
        }
        var seen = Set<Swift.String>()
        for origin in clientOrigins where seen.insert(origin.toString().description).inserted {
            server.forEachContextConnection(for: WebCore.RegistrableDomain(origin)) { contextConnection in
                guard let webContext = Self.asWebSWServerToContextConnection(contextConnection),
                    webContext.isThrottleable() != self.m_isThrottleable
                else { return }
                let newThrottleState = self.computeThrottleState(webContext.registrableDomainCopy())
                if webContext.isThrottleable() != newThrottleState {
                    webContext.setThrottleState(newThrottleState)
                }
            }
        }
    }

    @cxx
    @implementation
    func gatherClientData(
        _ clientIdentifier: WebCore.ScriptExecutionContextIdentifier
    ) -> WebKit.WebSWServerConnection.OptionalGatheredClientData {
        assert(clientIdentifier.processIdentifier().toUInt64() == identifier().toUInt64())
        let clientOrigin = serverConnectionStates.withState(for: swiftKey()) { $0.clientOrigins[ClientIdentifierKey(clientIdentifier)]?.1 }
        guard let clientOrigin, let server = server() else { return .init() }
        return server.gatherClientData(clientOrigin, clientIdentifier)
    }

    // MARK: SWServer::Connection overrides

    private func rejectJobInClientImpl(_ jobIdentifier: WebCore.ServiceWorkerJobIdentifier, _ exceptionData: WebCore.ExceptionData) {
        let completion = serverConnectionStates.withState(for: swiftKey()) {
            $0.unregisterJobs.removeValue(forKey: jobIdentifier.toUInt64())
        }
        if let completion {
            completion(WTF.makeUnexpected(exceptionData))
            return
        }
        Messages.WebSWClientConnection.sendJobRejectedInServer(contentConnection, 0, jobIdentifier, exceptionData)
    }

    @cxx
    @implementation
    override func rejectJobInClient(_ jobIdentifier: WebCore.ServiceWorkerJobIdentifier, _ exceptionData: WebCore.ExceptionData) {
        rejectJobInClientImpl(jobIdentifier, exceptionData)
    }

    @cxx
    @implementation
    override func resolveRegistrationJobInClient(
        _ jobIdentifier: WebCore.ServiceWorkerJobIdentifier,
        _ registrationData: WebCore.ServiceWorkerRegistrationData,
        _ shouldNotifyWhenResolved: WebCore.ShouldNotifyWhenResolved
    ) {
        Messages.WebSWClientConnection.sendRegistrationJobResolvedInServer(
            contentConnection,
            0,
            jobIdentifier,
            registrationData,
            shouldNotifyWhenResolved
        )
    }

    @cxx
    @implementation
    override func resolveUnregistrationJobInClient(
        _ jobIdentifier: WebCore.ServiceWorkerJobIdentifier,
        _ registrationKey: WebCore.ServiceWorkerRegistrationKey,
        _ unregistrationResult: Bool
    ) {
        let completion = serverConnectionStates.withState(for: swiftKey()) {
            $0.unregisterJobs.removeValue(forKey: jobIdentifier.toUInt64())
        }
        assert(completion != nil)
        guard let completion else { return }

        #if ENABLE_WEB_PUSH_NOTIFICATIONS
        guard let session = checkedSession().get() else {
            completion(WTF.makeExpected(unregistrationResult))
            return
        }
        #if ENABLE_DECLARATIVE_WEB_PUSH
        if session.isDeclarativeWebPushEnabled() {
            completion(WTF.makeExpected(unregistrationResult))
            return
        }
        #endif
        session.notificationManager()
            .unsubscribeFromPushService(
                registrationKey.scopeCopy(),
                .init(),
                .init(
                    consuming: .init { _ in
                        completion(WTF.makeExpected(unregistrationResult))
                    }
                )
            )
        #else
        completion(WTF.makeExpected(unregistrationResult))
        #endif
    }

    @cxx
    @implementation
    override func startScriptFetchInClient(
        _ jobIdentifier: WebCore.ServiceWorkerJobIdentifier,
        _ registrationKey: WebCore.ServiceWorkerRegistrationKey,
        _ cachePolicy: WebCore.FetchOptions.Cache
    ) {
        Messages.WebSWClientConnection.sendStartScriptFetchForServer(contentConnection, 0, jobIdentifier, registrationKey, cachePolicy)
    }

    @cxx
    @implementation
    override func updateRegistrationStateInClient(
        _ identifier: WebCore.ServiceWorkerRegistrationIdentifier,
        _ state: WebCore.ServiceWorkerRegistrationState,
        _ serviceWorkerData: WebCore.OptionalServiceWorkerData
    ) {
        Messages.WebSWClientConnection.sendUpdateRegistrationState(contentConnection, 0, identifier, state, serviceWorkerData)
        if let connection = serviceWorkerContextConnection?.ipcConnection() {
            Messages.WebSWContextManagerConnection.sendUpdateRegistrationState(connection, 0, identifier, state, serviceWorkerData)
        }
    }

    @cxx
    @implementation
    override func updateWorkerStateInClient(_ worker: WebCore.ServiceWorkerIdentifier, _ state: WebCore.ServiceWorkerState) {
        let identifier = IPCTypes.ServiceWorkerIdentifier(worker)
        // swift-format-ignore: NeverForceUnwrap
        let value = IPCTypes.ServiceWorkerState(rawValue: state.rawValue)!
        WebSWClientConnectionMessages.updateWorkerState(on: contentConnection, to: 0, serviceWorkerIdentifier: identifier, state: value)
        if let connection = serviceWorkerContextConnection?.ipcConnection() {
            WebSWContextManagerConnectionMessages.updateWorkerState(
                on: connection,
                to: 0,
                serviceWorkerIdentifier: identifier,
                state: value
            )
        }
    }

    @cxx
    @implementation
    override func fireUpdateFoundEvent(_ identifier: WebCore.ServiceWorkerRegistrationIdentifier) {
        let registration = IPCTypes.ServiceWorkerRegistrationIdentifier(identifier)
        WebSWClientConnectionMessages.fireUpdateFoundEvent(on: contentConnection, to: 0, identifier: registration)
        if let connection = serviceWorkerContextConnection?.ipcConnection() {
            WebSWContextManagerConnectionMessages.fireUpdateFoundEvent(on: connection, to: 0, identifier: registration)
        }
    }

    @cxx
    @implementation
    override func setRegistrationLastUpdateTime(_ identifier: WebCore.ServiceWorkerRegistrationIdentifier, _ lastUpdateTime: WTF.WallTime) {
        let registration = IPCTypes.ServiceWorkerRegistrationIdentifier(identifier)
        let seconds = lastUpdateTime.secondsSinceEpoch().value()
        WebSWClientConnectionMessages.setRegistrationLastUpdateTime(
            on: contentConnection,
            to: 0,
            identifier: registration,
            lastUpdateTime: seconds
        )
        if let connection = serviceWorkerContextConnection?.ipcConnection() {
            WebSWContextManagerConnectionMessages.setRegistrationLastUpdateTime(
                on: connection,
                to: 0,
                identifier: registration,
                lastUpdateTime: seconds
            )
        }
    }

    @cxx
    @implementation
    override func setRegistrationUpdateViaCache(
        _ identifier: WebCore.ServiceWorkerRegistrationIdentifier,
        _ updateViaCache: WebCore.ServiceWorkerUpdateViaCache
    ) {
        let registration = IPCTypes.ServiceWorkerRegistrationIdentifier(identifier)
        // swift-format-ignore: NeverForceUnwrap
        let value = IPCTypes.ServiceWorkerUpdateViaCache(rawValue: updateViaCache.rawValue)!
        WebSWClientConnectionMessages.setRegistrationUpdateViaCache(
            on: contentConnection,
            to: 0,
            identifier: registration,
            updateViaCache: value
        )
        if let connection = serviceWorkerContextConnection?.ipcConnection() {
            WebSWContextManagerConnectionMessages.setRegistrationUpdateViaCache(
                on: connection,
                to: 0,
                identifier: registration,
                updateViaCache: value
            )
        }
    }

    @cxx
    @implementation
    override func notifyClientsOfControllerChange(
        _ contextIdentifiers: WebCore.ScriptExecutionContextIdentifierSet,
        _ newController: WebCore.OptionalServiceWorkerData
    ) {
        Messages.WebSWClientConnection.sendNotifyClientsOfControllerChange(contentConnection, 0, contextIdentifiers, newController)
    }

    @cxx
    @implementation
    override func focusServiceWorkerClient(
        _ clientIdentifier: WebCore.ScriptExecutionContextIdentifier,
        _ callback: WebCore.FindClientCallbackArgument
    ) {
        _ = Messages.WebSWClientConnection.sendWithAsyncReplyFocusServiceWorkerClient(
            contentConnection,
            0,
            clientIdentifier,
            callback.take()
        )
    }

    @cxx
    @implementation
    override func postMessageToServiceWorkerClient(
        _ destinationContextIdentifier: WebCore.ScriptExecutionContextIdentifier,
        _ message: WebCore.MessageWithMessagePorts,
        _ sourceIdentifier: WebCore.ServiceWorkerIdentifier,
        _ sourceOrigin: WebCore.SecurityOriginData,
        _ blobURLsInFlight: WebCore.CompletionHandlerCallingScopeArgument
    ) {
        guard let server = server(),
            let sourceServiceWorkerData =
                server.queuePendingMessageOrReturnWorkerData(
                    destinationContextIdentifier,
                    message,
                    sourceIdentifier,
                    sourceOrigin
                )
                .value,
            let networkProcess = protectedNetworkProcess().get()
        else { return }
        for i in 0..<message.transferredPorts.size() {
            Self.recordPendingTransferDestination(
                networkProcess,
                message.transferredPorts[i].first,
                destinationContextIdentifier.processIdentifier()
            )
        }
        let scope = blobURLsInFlight.take()
        if !Bool(fromCxx: scope) {
            Messages.WebSWClientConnection.sendPostMessageToServiceWorkerClient(
                contentConnection,
                0,
                destinationContextIdentifier,
                message,
                sourceServiceWorkerData,
                sourceOrigin
            )
            return
        }
        let scopeBox = NonCopyableBox(consuming: scope)
        _ = Messages.WebSWClientConnection.sendWithAsyncReplyPostMessageToServiceWorkerClientAndNotifyWhenDispatched(
            contentConnection,
            0,
            destinationContextIdentifier,
            message,
            sourceServiceWorkerData,
            sourceOrigin,
            WTF.VoidCompletionHandler { _ = scopeBox.take() }
        )
    }

    @cxx
    @implementation
    override func contextConnectionCreated(_ contextConnection: WebCore.SWServerToContextConnection) {
        guard let webContext = Self.asWebSWServerToContextConnection(contextConnection) else { return }
        let domain = webContext.registrableDomainCopy()
        webContext.setThrottleState(computeThrottleState(domain))
        if hasMatchingClient(domain), let parentConnection = protectedNetworkProcess().get()?.parentProcessConnection() {
            Messages.NetworkProcessProxy.sendRegisterRemoteWorkerClientProcess(
                parentConnection,
                0,
                .ServiceWorker,
                identifier(),
                webContext.webProcessIdentifier()
            )
        }
    }

    @cxx
    @implementation
    override func updateBackgroundFetchRegistration(_ information: WebCore.BackgroundFetchInformation) {
        Messages.WebSWClientConnection.sendUpdateBackgroundFetchRegistration(contentConnection, 0, information)
    }

    // MARK: Fetch tasks and client control

    private func controlClient(
        _ loader: WebKit.NetworkResourceLoader,
        _ registration: WebCore.SWServerRegistration,
        _ request: WebCore.ResourceRequest,
        _ webProcessIdentifier: WebCore.ProcessIdentifier
    ) {
        let options = loader.fetchOptions()
        let clientType: WebCore.ServiceWorkerClientType =
            switch options.destination {
            case .Worker: .Worker
            case .Sharedworker: .Sharedworker
            default: .Window
            }

        guard let uuid = Optional(fromCxx: options.resultingClientIdentifier.asOptional()) else { return }
        let clientIdentifier = WebCore.ScriptExecutionContextIdentifier(uuid, webProcessIdentifier)
        let weakThis = WebKit.WebSWServerConnection.WeakSelf(self, .Yes)
        _ = Messages.WebSWClientConnection.sendWithAsyncReplySetServiceWorkerClientIsControlled(
            contentConnection,
            0,
            clientIdentifier,
            registration.data(),
            .init { isSuccess in
                if let protectedThis = weakThis.get(), !isSuccess {
                    protectedThis.unregisterServiceWorkerClient(clientIdentifier)
                }
            }
        )

        guard let server = server() else { return }
        let ancestorOrigins = loader.frameAncestorOriginStrings()
        let reqURL = request.urlCopy()
        let data = WebCore.ServiceWorkerClientData(
            identifier: clientIdentifier,
            type: clientType,
            frameType: .None,
            url: reqURL,
            ownerURL: WTF.URL(),
            pageIdentifier: .init(loader.pageID()),
            frameIdentifier: .init(loader.frameID()),
            lastNavigationWasAppInitiated: request.isAppInitiated() ? .Yes : .No,
            advancedPrivacyProtections: server.advancedPrivacyProtectionsFromClient(registration.keyValue().clientOrigin()),
            isVisible: false,
            isFocused: false,
            focusOrder: 0,
            ancestorOrigins: ancestorOrigins,
            globalPrivacyControlEnabled: .init(loader.globalPrivacyControlEnabled())
        )
        let clientOrigin = WebCore.ClientOrigin(
            topOrigin: registration.keyValue().topOriginCopy(),
            clientOrigin: WebCore.SecurityOriginData.fromURLWithoutStrictOpaqueness(reqURL)
        )
        registerServiceWorkerClientInternal(
            clientOrigin,
            data,
            .init(registration.identifierValue()),
            request.httpUserAgent(),
            .Yes
        )
    }

    @cxx
    @implementation
    func createFetchTask(
        _ loader: WebKit.NetworkResourceLoader,
        _ request: WebCore.ResourceRequest
    ) -> WebKit.ServiceWorkerFetchTask.ServiceWorkerFetchTaskRefPtr {
        let options = loader.fetchOptions()
        let loadParams = loader.networkLoadParametersCopy()
        if loader.serviceWorkersMode() == .None {
            if loadParams.request.requester() == .Fetch && WebCore.isNavigationRequest(options.destination) {
                return WebKit.ServiceWorkerFetchTask.fromNavigationPreloader(self, loader, request, checkedSession().get())
            }
            return WebKit.ServiceWorkerFetchTask.ServiceWorkerFetchTaskRefPtr()
        }

        guard let server = server(), server.canHandleURL(loadParams.request.urlCopy()) else {
            return WebKit.ServiceWorkerFetchTask.ServiceWorkerFetchTaskRefPtr()
        }

        let reqURL = request.urlCopy()
        let serviceWorkerRegistrationIdentifier: WebCore.ServiceWorkerRegistrationIdentifier
        if Bool(fromCxx: options.resultingClientIdentifier) {
            guard let registration = server.doRegistrationMatchingSync(loader.topOriginForServiceWorkers(request), reqURL).get() else {
                return WebKit.ServiceWorkerFetchTask.ServiceWorkerFetchTaskRefPtr()
            }
            serviceWorkerRegistrationIdentifier = registration.identifierValue()
            controlClient(loader, registration, request, loader.connectionToWebProcess().webProcessIdentifier())
            loader.setServiceWorkerRegistration(registration)
        } else {
            guard let registrationID = loader.serviceWorkerRegistrationIdentifier().value,
                !WebCore.isPotentialNavigationOrSubresourceRequest(options.destination)
            else { return WebKit.ServiceWorkerFetchTask.ServiceWorkerFetchTaskRefPtr() }
            serviceWorkerRegistrationIdentifier = registrationID
        }

        guard let registration = server.getRegistration(serviceWorkerRegistrationIdentifier), let worker = registration.activeWorker()
        else {
            WebKit.LogChannel.ServiceWorker().releaseLog
                .error(
                    "\(self.logPrefix, privacy: .public)startFetch: DidNotHandle because no active worker for registration \(serviceWorkerRegistrationIdentifier.toUInt64())"
                )
            return WebKit.ServiceWorkerFetchTask.ServiceWorkerFetchTaskRefPtr()
        }

        if worker.hasRouterRules() { loader.setWorkerRouterEvaluationStart(WTF.MonotonicTime.now()) }

        var shouldRaceNetworkAndFetchHandler = false
        var cacheName = WTF.String()
        let routerSource =
            worker.hasRouterRules()
            ? worker.getRouterSource(options.mode, options.destination, reqURL, Self.requestHTTPMethod(request))
            : .init()
        let routerSourceOrDefault = routerSource.value ?? worker.defaultRouterSource()

        if let routerSourceEnum = Self.routerSourceEnum(routerSourceOrDefault).value {
            if routerSource.value != nil { loader.setWorkerMatchedRouterSource(routerSourceEnum) }
            switch routerSourceEnum {
            case .Cache:
                cacheName = WTF.String("")
                if registration.shouldSoftUpdate(options) {
                    registration.scheduleSoftUpdate(loader.isAppInitiated() ? .Yes : .No)
                }
            case .FetchEvent:
                break
            case .RaceNetworkAndFetchHandler:
                shouldRaceNetworkAndFetchHandler = true
            case .Network:
                loader.setWorkerFinalRouterSource(.Network)
                if registration.shouldSoftUpdate(options) {
                    registration.scheduleSoftUpdate(loader.isAppInitiated() ? .Yes : .No)
                }
                return WebKit.ServiceWorkerFetchTask.ServiceWorkerFetchTaskRefPtr()
            @unknown default:
                break
            }
        } else {
            let dictCacheName = Self.routerSourceCacheName(routerSourceOrDefault)
            if !dictCacheName.isNull() {
                loader.setWorkerMatchedRouterSource(.Cache)
                cacheName = dictCacheName
            }
        }

        if !cacheName.isNull() {
            // swift-format-ignore: NeverForceUnwrap
            return WebKit.ServiceWorkerFetchTask.ServiceWorkerFetchTaskRefPtr(
                WebKit.ServiceWorkerFetchTask
                    .fromCache(
                        loader,
                        checkedSession().get()!.storageManager(),
                        request,
                        cacheName
                    )
                    .get()
            )
        }

        if worker.hasTimedOutAnyFetchTasks() {
            WebKit.LogChannel.ServiceWorker().releaseLog
                .error(
                    "\(self.logPrefix, privacy: .public)startFetch: DidNotHandle because worker \(worker.identifier().toUInt64()) has some timeouts"
                )
            return WebKit.ServiceWorkerFetchTask.ServiceWorkerFetchTaskRefPtr()
        }

        let isWorkerReady = worker.isRunning() && worker.state() == .Activated
        let task = WebKit.ServiceWorkerFetchTask
            .create(
                self,
                loader,
                request,
                identifier(),
                worker.identifier(),
                registration,
                checkedSession().get(),
                isWorkerReady,
                shouldRaceNetworkAndFetchHandler
            )
            .get()
        startFetch(task, worker)
        return WebKit.ServiceWorkerFetchTask.ServiceWorkerFetchTaskRefPtr(task)
    }

    @cxx
    @implementation
    func startFetch(_ task: WebKit.ServiceWorkerFetchTask, _ worker: WebCore.SWServerWorker) {
        let weakThis = WebKit.WebSWServerConnection.WeakSelf(self, .Yes)
        let weakTask = WebKit.WebSWServerConnection.WeakFetchTask(task, .Yes)
        worker.whenActivated(
            .init(
                consuming: .init { success in
                    guard let task = weakTask.get() else { return }
                    guard let protectedThis = weakThis.get() else {
                        task.cannotHandle()
                        return
                    }
                    if !success {
                        WebKit.LogChannel.ServiceWorker().releaseLog
                            .error(
                                "\(protectedThis.logPrefix, privacy: .public)startFetch: fetchIdentifier=\(task.fetchIdentifier().toUInt64()) DidNotHandle because worker did not become activated"
                            )
                        task.cannotHandle()
                        return
                    }
                    guard let server = protectedThis.server() else { return }
                    guard let workerID = task.serviceWorkerIdentifier().value,
                        let worker = server.workerByID(workerID).get(), !worker.hasTimedOutAnyFetchTasks()
                    else {
                        task.cannotHandle()
                        return
                    }

                    if worker.contextConnection() == nil {
                        server.createContextConnection(
                            worker.topSiteCopy(),
                            worker.serviceWorkerPageIdentifier(),
                            worker.crossOriginEmbedderPolicyValue()
                        )
                    }

                    server.runServiceWorkerIfNecessary(
                        workerID,
                        .init(
                            consuming: .init { contextConnection in
                                guard let protectedThis = weakThis.get() else {
                                    task.cannotHandle()
                                    return
                                }
                                guard let webContext = Self.asWebSWServerToContextConnection(contextConnection) else {
                                    WebKit.LogChannel.ServiceWorker().releaseLog
                                        .error(
                                            "\(protectedThis.logPrefix, privacy: .public)startFetch: fetchIdentifier=\(task.fetchIdentifier().toUInt64()) DidNotHandle because failed to run service worker"
                                        )
                                    task.cannotHandle()
                                    return
                                }
                                WebKit.LogChannel.ServiceWorker().releaseLog
                                    .log(
                                        "\(protectedThis.logPrefix, privacy: .public)startFetch: Starting fetch \(task.fetchIdentifier().toUInt64()) via service worker \(workerID.toUInt64())"
                                    )
                                webContext.startFetch(task)
                            }
                        )
                    )
                }
            )
        )
    }

    @cxx
    @implementation
    func fetchTaskTimedOut(_ serviceWorkerIdentifier: WebCore.ServiceWorkerIdentifier) {
        guard let worker = server()?.workerByID(serviceWorkerIdentifier).get() else { return }
        worker.setHasTimedOutAnyFetchTasks()
        worker.terminate()
    }

    @cxx
    @implementation
    func fetchTaskReceivedMainResourceResponse(
        _ serviceWorkerIdentifier: Self.OptionalServiceWorkerIdentifier,
        _ response: WebCore.ResourceResponse,
        _ frameID: WebCore.FrameIdentifier
    ) {
        guard let parentConnection = protectedNetworkProcess().get()?.parentProcessConnection() else { return }
        let hostAndPort = response.urlCopy().hostAndPort()
        let sendCertificateInfo = { (certificateInfo: WebCore.CertificateInfo) in
            Messages.WebFrameProxyFromNetworkProcess.sendReceivedMainResourceResponseWithCertificateInfo(
                parentConnection,
                frameID.toUInt64(),
                hostAndPort,
                certificateInfo
            )
        }
        if let workerID = serviceWorkerIdentifier.value, let worker = server()?.workerByID(workerID).get() {
            let certificateInfo = worker.certificateInfoCopy()
            if !certificateInfo.isEmpty() {
                sendCertificateInfo(certificateInfo)
                return
            }
        }
        if let certificateInfo = Optional(fromCxx: Self.responseCertificateInfo(response)), !certificateInfo.isEmpty() {
            sendCertificateInfo(certificateInfo)
        }
    }

    @cxx
    @implementation
    func transferServiceWorkerLoadToNewWebProcess(
        _ loader: WebKit.NetworkResourceLoader,
        _ registration: WebCore.SWServerRegistration,
        _ request: WebCore.ResourceRequest
    ) {
        controlClient(loader, registration, request, loader.connectionToWebProcess().webProcessIdentifier())
    }

    // MARK: Client registration

    @cxx
    @implementation
    func registerServiceWorkerClientInternal(
        _ clientOrigin: WebCore.ClientOrigin,
        _ data: WebCore.ServiceWorkerClientData,
        _ controllingServiceWorkerRegistrationIdentifier: WebCore.OptionalServiceWorkerRegistrationIdentifier,
        _ userAgent: WTF.String,
        _ isBeingCreatedClient: WebCore.SWServer.IsBeingCreatedClient
    ) {
        let contextOrigin = clientOrigin.clientOrigin
        if data.url.protocolIsInHTTPFamily() && !(contextOrigin == WebCore.SecurityOriginData.fromURLWithoutStrictOpaqueness(data.url)) {
            return
        }
        do throws(InvalidMessage) {
            try messageCheck("!contextOrigin.isNull()") { !contextOrigin.isNull() }
        } catch {
            markMessageInvalid(error, on: contentConnection)
            return
        }
        guard let server = server() else { return }

        let clientID = data.identifier
        let isNewOrigin = serverConnectionStates.withState(for: swiftKey()) { state in
            let isNew = !state.clientOrigins.values.contains { $0.1.clientOrigin == contextOrigin }
            state.clientOrigins[ClientIdentifierKey(clientID)] = (clientID, clientOrigin)
            return isNew
        }

        if isBeingCreatedClient == .No {
            let pendingMessages = server.releaseServiceWorkerClientPendingMessage(clientID)
            for index in 0..<pendingMessages.size() {
                let pending = pendingMessages[index]
                Messages.WebSWClientConnection.sendPostMessageToServiceWorkerClient(
                    contentConnection,
                    0,
                    clientID,
                    pending.message,
                    pending.sourceData,
                    pending.sourceOrigin
                )
            }
        }

        server.registerServiceWorkerClient(
            clientOrigin,
            data,
            controllingServiceWorkerRegistrationIdentifier,
            userAgent,
            isBeingCreatedClient
        )
        if !m_isThrottleable { updateThrottleState() }

        if isNewOrigin {
            server.forEachContextConnection(for: WebCore.RegistrableDomain(contextOrigin)) { contextConnection in
                guard let webContext = Self.asWebSWServerToContextConnection(contextConnection),
                    let parentConnection = self.protectedNetworkProcess().get()?.parentProcessConnection()
                else { return }
                Messages.NetworkProcessProxy.sendRegisterRemoteWorkerClientProcess(
                    parentConnection,
                    0,
                    .ServiceWorker,
                    self.identifier(),
                    webContext.webProcessIdentifier()
                )
            }
        }
    }

    @cxx
    @implementation
    func unregisterServiceWorkerClient(_ clientIdentifier: WebCore.ScriptExecutionContextIdentifier) {
        do throws(InvalidMessage) {
            try messageCheck("clientIdentifier.processIdentifier() == identifier()") {
                clientIdentifier.processIdentifier().toUInt64() == identifier().toUInt64()
            }
        } catch {
            markMessageInvalid(error, on: contentConnection)
            return
        }

        let key = ClientIdentifierKey(clientIdentifier)
        guard let clientOrigin = serverConnectionStates.withState(for: swiftKey(), { $0.clientOrigins[key]?.1 }),
            let server = server()
        else { return }

        server.unregisterServiceWorkerClient(clientOrigin, clientIdentifier)
        let isDeletedOrigin = serverConnectionStates.withState(for: swiftKey()) { state in
            state.clientOrigins.removeValue(forKey: key)
            return !state.clientOrigins.values.contains { $0.1.clientOrigin == clientOrigin.clientOrigin }
        }
        if !m_isThrottleable { updateThrottleState() }

        if isDeletedOrigin {
            let domain = WebCore.RegistrableDomain(clientOrigin.clientOrigin)
            if !hasMatchingClient(domain) {
                server.forEachContextConnection(for: domain) { contextConnection in
                    guard let webContext = Self.asWebSWServerToContextConnection(contextConnection),
                        let parentConnection = webContext.protectedNetworkProcess().get()?.parentProcessConnection()
                    else { return }
                    Messages.NetworkProcessProxy.sendUnregisterRemoteWorkerClientProcess(
                        parentConnection,
                        0,
                        .ServiceWorker,
                        self.identifier(),
                        webContext.webProcessIdentifier()
                    )
                }
            }
        }
    }

    #if ENABLE_CONTENT_EXTENSIONS
    @cxx
    @implementation
    func reportNetworkUsageToWorkerClient(
        _ identifier: WebCore.ScriptExecutionContextIdentifier,
        _ bytesTransferredOverNetworkDelta: UInt64
    ) {
        Messages.WebSWClientConnection.sendReportNetworkUsageToWorkerClient(
            contentConnection,
            0,
            identifier,
            bytesTransferredOverNetworkDelta
        )
    }
    #endif

    // MARK: Scheduling jobs

    @cxx
    @implementation
    func scheduleJobInServer(_ jobData: WebCore.ServiceWorkerJobData) {
        guard checkTopOrigin(jobData.topOrigin) else { return }
        assert(!jobData.scopeURL.isNull())
        if jobData.scopeURL.isNull() {
            rejectJobInClientImpl(
                jobData.identifier().jobIdentifier,
                WebCore.ExceptionData(code: .InvalidStateError, message: WTF.String("Scope URL is empty"))
            )
            return
        }
        WebKit.LogChannel.ServiceWorker().releaseLog
            .log(
                "\(self.logPrefix, privacy: .public)Scheduling ServiceWorker job \(jobData.identifier().loggingString().description) in server"
            )
        assert(identifier().toUInt64() == jobData.connectionIdentifier().toUInt64())
        server()?.scheduleJob(jobData)
    }

    private func clientURL(from contextIdentifier: WebCore.ServiceWorkerOrClientIdentifier) -> WTF.URL {
        guard let server = server() else { return WTF.URL() }
        if let clientID = Self.asClientID(contextIdentifier).value {
            guard
                let clientOrigin = serverConnectionStates.withState(
                    for: swiftKey(),
                    { $0.clientOrigins[ClientIdentifierKey(clientID)]?.1 }
                ),
                let clientData = server.serviceWorkerClientWithOriginByID(clientOrigin, clientID).value
            else { return WTF.URL() }
            return clientData.url
        }
        if let workerID = Self.asWorkerID(contextIdentifier).value, let worker = server.workerByID(workerID).get() {
            return worker.scriptURLCopy()
        }
        return WTF.URL()
    }

    // MARK: IPC message handlers (SwiftTypes)

    func scheduleUnregisterJobInServer(
        connection: IPC.Connection,
        jobIdentifier: CxxDecodedArguments.WebSWServerConnection.ScheduleUnregisterJobInServerJobIdentifier,
        identifier: CxxDecodedArguments.WebSWServerConnection.ScheduleUnregisterJobInServerIdentifier,
        documentIdentifier: CxxDecodedArguments.WebSWServerConnection.ScheduleUnregisterJobInServerDocumentIdentifier,
        reply: consuming WebSWServerConnectionScheduleUnregisterJobInServerReply
    ) {
        let jobID = IPC.takeDecoded(jobIdentifier)
        let registrationID = IPC.takeDecoded(identifier)
        let contextID = IPC.takeDecoded(documentIdentifier)
        WebKit.LogChannel.ServiceWorker().releaseLog
            .log("\(self.logPrefix, privacy: .public)Scheduling unregister ServiceWorker job in server")

        guard let server = server(), let registration = server.getRegistration(registrationID) else {
            reply.send { CxxEncodedReplies.WebSWServerConnection.encodeScheduleUnregisterJobInServerReply($0, WTF.makeExpected(false)) }
            return
        }
        let clientURL = clientURL(from: contextID)
        guard clientURL.isValid() else {
            reply.send {
                CxxEncodedReplies.WebSWServerConnection.encodeScheduleUnregisterJobInServerReply(
                    $0,
                    WTF.makeUnexpected(WebCore.ExceptionData(code: .InvalidStateError, message: WTF.String("Client is unknown")))
                )
            }
            return
        }

        let replyBox = NonCopyableBox(consuming: reply)
        serverConnectionStates.withState(for: swiftKey()) { state in
            assert(state.unregisterJobs[jobID.toUInt64()] == nil)
            state.unregisterJobs[jobID.toUInt64()] = { result in
                replyBox.take().send { CxxEncodedReplies.WebSWServerConnection.encodeScheduleUnregisterJobInServerReply($0, result) }
            }
        }
        server.scheduleUnregisterJob(
            WebCore.ServiceWorkerJobDataIdentifier(connectionIdentifier: self.identifier(), jobIdentifier: jobID),
            registration,
            contextID,
            clientURL
        )
    }

    func postMessageToServiceWorker(
        connection: IPC.Connection,
        destination: CxxDecodedArguments.WebSWServerConnection.PostMessageToServiceWorkerDestination,
        message: CxxDecodedArguments.WebSWServerConnection.PostMessageToServiceWorkerMessage,
        source: CxxDecodedArguments.WebSWServerConnection.PostMessageToServiceWorkerSource,
        blobURLs: CxxDecodedArguments.WebSWServerConnection.PostMessageToServiceWorkerBlobURLs
    ) {
        let destinationID = IPC.takeDecoded(destination)
        let decodedMessage = IPC.takeDecoded(message)
        let sourceID = IPC.takeDecoded(source)
        let urls = IPC.takeDecoded(blobURLs)

        guard let server = server(), let destinationWorker = server.workerByID(destinationID).get() else { return }

        let sourceData: WebCore.ServiceWorkerOrClientData
        if let sourceWorkerID = Self.asWorkerID(sourceID).value, let sourceWorker = server.workerByID(sourceWorkerID).get() {
            sourceData = Self.makeWorkerOrClientDataFromWorker(sourceWorker)
        } else if let sourceClientID = Self.asClientID(sourceID).value,
            let clientData = destinationWorker.findClientByIdentifier(sourceClientID).value
        {
            sourceData = Self.makeWorkerOrClientDataFromClient(clientData)
        } else {
            return
        }

        let blobURLsInFlight =
            m_networkConnectionToWebProcess.get()?.retainBlobURLsWhileMessageIsInFlight(urls) ?? WTF.CompletionHandlerCallingScope()
        let blobScopeBox = NonCopyableBox(consuming: blobURLsInFlight)
        server.runServiceWorkerIfNecessary(
            destinationID,
            .init(
                consuming: .init { contextConnection in
                    guard let webContext = Self.asWebSWServerToContextConnection(contextConnection),
                        let networkProcess = self.protectedNetworkProcess().get(),
                        let contextIPC = webContext.ipcConnection()
                    else { return }
                    for i in 0..<decodedMessage.transferredPorts.size() {
                        Self.recordPendingTransferDestination(
                            networkProcess,
                            decodedMessage.transferredPorts[i].first,
                            webContext.webProcessIdentifier()
                        )
                    }
                    let scope = blobScopeBox.take()
                    if !Bool(fromCxx: scope) {
                        Messages.WebSWContextManagerConnection.sendPostMessageToServiceWorker(
                            contextIPC,
                            0,
                            destinationID,
                            decodedMessage,
                            sourceData
                        )
                        return
                    }
                    let scopeBox = NonCopyableBox(consuming: scope)
                    _ = Messages.WebSWContextManagerConnection.sendWithAsyncReplyPostMessageToServiceWorkerAndNotifyWhenDispatched(
                        contextIPC,
                        0,
                        destinationID,
                        decodedMessage,
                        sourceData,
                        WTF.VoidCompletionHandler { _ = scopeBox.take() }
                    )
                }
            )
        )
    }

    private func extractValidatedTopOrigin(_ untrusted: Self.UntrustedSecurityOriginData) -> WebCore.SecurityOriginData? {
        // Safety: immediately validated by checkTopOrigin before returning to callers.
        let origin = unsafe untrusted.unsafeExtractWithoutValidation(.NeedsReview)
        return checkTopOrigin(origin) ? origin : nil
    }

    private func extractValidatedClientOrigin(_ untrusted: Self.UntrustedClientOrigin) -> WebCore.ClientOrigin? {
        // Safety: immediately validated by checkTopOrigin on topOrigin before returning to callers.
        let origin = unsafe untrusted.unsafeExtractWithoutValidation(.NeedsReview)
        return checkTopOrigin(origin.topOrigin) ? origin : nil
    }

    func matchRegistration(
        connection: IPC.Connection,
        topOrigin: CxxDecodedArguments.WebSWServerConnection.MatchRegistrationTopOrigin,
        clientURL: CxxDecodedArguments.WebSWServerConnection.MatchRegistrationClientURL,
        reply: consuming WebSWServerConnectionMatchRegistrationReply
    ) {
        guard let origin = extractValidatedTopOrigin(IPC.takeDecoded(topOrigin)) else { return }
        let replyBox = NonCopyableBox(consuming: reply)
        doRegistrationMatching(
            origin,
            IPC.takeDecoded(clientURL),
            .init(
                consuming: .init { registration in
                    replyBox.take().send { CxxEncodedReplies.WebSWServerConnection.encodeMatchRegistrationReply($0, registration) }
                }
            )
        )
    }

    func whenRegistrationReady(
        connection: IPC.Connection,
        topOrigin: CxxDecodedArguments.WebSWServerConnection.WhenRegistrationReadyTopOrigin,
        clientURL: CxxDecodedArguments.WebSWServerConnection.WhenRegistrationReadyClientURL,
        reply: consuming WebSWServerConnectionWhenRegistrationReadyReply
    ) {
        guard let origin = extractValidatedTopOrigin(IPC.takeDecoded(topOrigin)) else { return }
        let replyBox = NonCopyableBox(consuming: reply)
        whenRegistrationReady(
            origin,
            IPC.takeDecoded(clientURL),
            .init(
                consuming: .init { registration in
                    replyBox.take().send { CxxEncodedReplies.WebSWServerConnection.encodeWhenRegistrationReadyReply($0, registration) }
                }
            )
        )
    }

    func getRegistrations(
        connection: IPC.Connection,
        topOrigin: CxxDecodedArguments.WebSWServerConnection.GetRegistrationsTopOrigin,
        clientURL: CxxDecodedArguments.WebSWServerConnection.GetRegistrationsClientURL,
        reply: consuming WebSWServerConnectionGetRegistrationsReply
    ) {
        guard let origin = extractValidatedTopOrigin(IPC.takeDecoded(topOrigin)) else { return }
        guard let server = server() else {
            reply.send { CxxEncodedReplies.WebSWServerConnection.encodeGetRegistrationsReply($0, .init()) }
            return
        }
        let replyBox = NonCopyableBox(consuming: reply)
        server.getRegistrations(
            origin,
            IPC.takeDecoded(clientURL),
            .init(
                consuming: .init { registrations in
                    replyBox.take().send { CxxEncodedReplies.WebSWServerConnection.encodeGetRegistrationsReply($0, registrations) }
                }
            )
        )
    }

    func registerServiceWorkerClient(
        connection: IPC.Connection,
        clientOrigin: CxxDecodedArguments.WebSWServerConnection.RegisterServiceWorkerClientClientOrigin,
        data: CxxDecodedArguments.WebSWServerConnection.RegisterServiceWorkerClientData,
        controllingServiceWorkerRegistrationIdentifier: CxxDecodedArguments.WebSWServerConnection
            .RegisterServiceWorkerClientControllingServiceWorkerRegistrationIdentifier,
        userAgent: CxxDecodedArguments.WebSWServerConnection.RegisterServiceWorkerClientUserAgent
    ) throws(InvalidMessage) {
        let clientData = IPC.takeDecoded(data)
        try messageCheck("data.identifier.processIdentifier() == identifier()") {
            clientData.identifier.processIdentifier().toUInt64() == identifier().toUInt64()
        }
        guard let origin = extractValidatedClientOrigin(IPC.takeDecoded(clientOrigin)) else { return }
        registerServiceWorkerClientInternal(
            origin,
            clientData,
            IPC.takeDecoded(controllingServiceWorkerRegistrationIdentifier),
            IPC.takeDecoded(userAgent),
            .No
        )
    }

    func terminateWorkerFromClient(
        connection: IPC.Connection,
        workerIdentifier: CxxDecodedArguments.WebSWServerConnection.TerminateWorkerFromClientWorkerIdentifier
    ) async {
        guard let worker = server()?.workerByID(IPC.takeDecoded(workerIdentifier)).get() else { return }
        await withCheckedContinuation { worker.terminate(.init(consuming: WTF.VoidCompletionHandler($0))) }
    }

    func whenServiceWorkerIsTerminatedForTesting(
        connection: IPC.Connection,
        workerIdentifier: CxxDecodedArguments.WebSWServerConnection.WhenServiceWorkerIsTerminatedForTestingWorkerIdentifier
    ) async {
        guard let worker = WebCore.SWServerWorker.existingWorkerWeakForIdentifier(IPC.takeDecoded(workerIdentifier)).get(),
            !worker.isNotRunning()
        else { return }
        await withCheckedContinuation { worker.whenTerminated(.init(consuming: WTF.VoidCompletionHandler($0))) }
    }

    // MARK: Push service

    func subscribeToPushService(
        connection: IPC.Connection,
        identifier: CxxDecodedArguments.WebSWServerConnection.SubscribeToPushServiceIdentifier,
        applicationServerKey: CxxDecodedArguments.WebSWServerConnection.SubscribeToPushServiceApplicationServerKey,
        reply: consuming WebSWServerConnectionSubscribeToPushServiceReply
    ) {
        let registrationID = IPC.takeDecoded(identifier)
        let serverKey = IPC.takeDecoded(applicationServerKey)
        #if !ENABLE_WEB_PUSH_NOTIFICATIONS
        reply.send {
            CxxEncodedReplies.WebSWServerConnection.encodeSubscribeToPushServiceReply(
                $0,
                WTF.makeUnexpected(WebCore.ExceptionData(code: .AbortError, message: WTF.String("Push service not implemented")))
            )
        }
        #else
        let target = resolvePushTarget(registrationID, action: "Subscribing for push", workerNoun: "an active service worker")
        guard let registration = target.registration, let session = target.session else {
            let error = target.error ?? WebCore.ExceptionData(code: .InvalidStateError, message: WTF.String())
            reply.send { CxxEncodedReplies.WebSWServerConnection.encodeSubscribeToPushServiceReply($0, WTF.makeUnexpected(error)) }
            return
        }
        let weakThis = WebKit.WebSWServerConnection.WeakSelf(self, .Yes)
        let domain = WebCore.RegistrableDomain(registration.data().scopeURL)
        let replyBox = NonCopyableBox(consuming: reply)
        session.notificationManager()
            .subscribeToPushService(
                registration.scopeURLWithoutFragment(),
                serverKey,
                .init(
                    consuming: .init { expected in
                        if expected.has_value(), let session = weakThis.get()?.checkedSession().get() {
                            WebKit.WebSWServerToContextConnection.setMostRecentWebPushInteractionTime(
                                session,
                                domain,
                                WTF.VoidCompletionHandler {
                                    replyBox.take()
                                        .send { CxxEncodedReplies.WebSWServerConnection.encodeSubscribeToPushServiceReply($0, expected) }
                                }
                            )
                            return
                        }
                        replyBox.take().send { CxxEncodedReplies.WebSWServerConnection.encodeSubscribeToPushServiceReply($0, expected) }
                    }
                )
            )
        #endif
    }

    func unsubscribeFromPushService(
        connection: IPC.Connection,
        serviceWorkerRegistrationIdentifier: CxxDecodedArguments.WebSWServerConnection
            .UnsubscribeFromPushServiceServiceWorkerRegistrationIdentifier,
        pushSubscriptionIdentifier: CxxDecodedArguments.WebSWServerConnection.UnsubscribeFromPushServicePushSubscriptionIdentifier,
        reply: consuming WebSWServerConnectionUnsubscribeFromPushServiceReply
    ) {
        let registrationID = IPC.takeDecoded(serviceWorkerRegistrationIdentifier)
        let subscriptionID = IPC.takeDecoded(pushSubscriptionIdentifier)
        #if !ENABLE_WEB_PUSH_NOTIFICATIONS
        reply.send { CxxEncodedReplies.WebSWServerConnection.encodeUnsubscribeFromPushServiceReply($0, WTF.makeExpected(false)) }
        #else
        let target = resolvePushTarget(registrationID, action: "Unsubscribing from push")
        guard let registration = target.registration, let session = target.session else {
            let error = target.error ?? WebCore.ExceptionData(code: .InvalidStateError, message: WTF.String())
            reply.send {
                CxxEncodedReplies.WebSWServerConnection.encodeUnsubscribeFromPushServiceReply($0, WTF.makeUnexpected(error))
            }
            return
        }
        let replyBox = NonCopyableBox(consuming: reply)
        session.notificationManager()
            .unsubscribeFromPushService(
                registration.scopeURLWithoutFragment(),
                .init(subscriptionID),
                .init(
                    consuming: .init { expected in
                        replyBox.take().send { CxxEncodedReplies.WebSWServerConnection.encodeUnsubscribeFromPushServiceReply($0, expected) }
                    }
                )
            )
        #endif
    }

    func getPushSubscription(
        connection: IPC.Connection,
        identifier: CxxDecodedArguments.WebSWServerConnection.GetPushSubscriptionIdentifier,
        reply: consuming WebSWServerConnectionGetPushSubscriptionReply
    ) {
        let registrationID = IPC.takeDecoded(identifier)
        #if !ENABLE_WEB_PUSH_NOTIFICATIONS
        reply.send { CxxEncodedReplies.WebSWServerConnection.encodeGetPushSubscriptionReply($0, .init()) }
        #else
        let target = resolvePushTarget(registrationID, action: "Getting push subscription")
        guard let registration = target.registration, let session = target.session else {
            let error = target.error ?? WebCore.ExceptionData(code: .InvalidStateError, message: WTF.String())
            reply.send { CxxEncodedReplies.WebSWServerConnection.encodeGetPushSubscriptionReply($0, WTF.makeUnexpected(error)) }
            return
        }
        let replyBox = NonCopyableBox(consuming: reply)
        session.notificationManager()
            .getPushSubscription(
                registration.scopeURLWithoutFragment(),
                .init(
                    consuming: .init { expected in
                        replyBox.take().send { CxxEncodedReplies.WebSWServerConnection.encodeGetPushSubscriptionReply($0, expected) }
                    }
                )
            )
        #endif
    }

    func getPushPermissionState(
        connection: IPC.Connection,
        identifier: CxxDecodedArguments.WebSWServerConnection.GetPushPermissionStateIdentifier,
        reply: consuming WebSWServerConnectionGetPushPermissionStateReply
    ) {
        let registrationID = IPC.takeDecoded(identifier)
        #if !ENABLE_WEB_PUSH_NOTIFICATIONS
        reply.send {
            CxxEncodedReplies.WebSWServerConnection.encodeGetPushPermissionStateReply(
                $0,
                WTF.makeExpected(WebCore.PushPermissionState.Denied.rawValue)
            )
        }
        #else
        let target = resolvePushTarget(registrationID, action: "Getting push permission state")
        guard let registration = target.registration, let session = target.session else {
            let error = target.error ?? WebCore.ExceptionData(code: .InvalidStateError, message: WTF.String())
            reply.send { CxxEncodedReplies.WebSWServerConnection.encodeGetPushPermissionStateReply($0, WTF.makeUnexpected(error)) }
            return
        }
        let replyBox = NonCopyableBox(consuming: reply)
        session.notificationManager()
            .getPermissionStateImpl(
                WebCore.SecurityOriginData.fromURL(registration.scopeURLWithoutFragment()),
                .init(
                    consuming: .init { state in
                        replyBox.take()
                            .send {
                                CxxEncodedReplies.WebSWServerConnection.encodeGetPushPermissionStateReply(
                                    $0,
                                    WTF.makeExpected(state.rawValue)
                                )
                            }
                    }
                )
            )
        #endif
    }

    // MARK: Navigation preload

    func enableNavigationPreload(
        connection: IPC.Connection,
        identifier: CxxDecodedArguments.WebSWServerConnection.EnableNavigationPreloadIdentifier,
        reply: consuming WebSWServerConnectionEnableNavigationPreloadReply
    ) {
        let target = resolveNavigationPreloadRegistration(IPC.takeDecoded(identifier))
        let result =
            target.registration?.enableNavigationPreload()
            ?? .init(target.error ?? WebCore.ExceptionData(code: .InvalidStateError, message: WTF.String()))
        reply.send { CxxEncodedReplies.WebSWServerConnection.encodeEnableNavigationPreloadReply($0, result) }
    }

    func disableNavigationPreload(
        connection: IPC.Connection,
        identifier: CxxDecodedArguments.WebSWServerConnection.DisableNavigationPreloadIdentifier,
        reply: consuming WebSWServerConnectionDisableNavigationPreloadReply
    ) {
        let target = resolveNavigationPreloadRegistration(IPC.takeDecoded(identifier))
        let result =
            target.registration?.disableNavigationPreload()
            ?? .init(target.error ?? WebCore.ExceptionData(code: .InvalidStateError, message: WTF.String()))
        reply.send { CxxEncodedReplies.WebSWServerConnection.encodeDisableNavigationPreloadReply($0, result) }
    }

    func setNavigationPreloadHeaderValue(
        connection: IPC.Connection,
        identifier: CxxDecodedArguments.WebSWServerConnection.SetNavigationPreloadHeaderValueIdentifier,
        value: CxxDecodedArguments.WebSWServerConnection.SetNavigationPreloadHeaderValueValue,
        reply: consuming WebSWServerConnectionSetNavigationPreloadHeaderValueReply
    ) {
        let target = resolveNavigationPreloadRegistration(IPC.takeDecoded(identifier))
        let result =
            target.registration?.setNavigationPreloadHeaderValue(IPC.takeDecoded(value))
            ?? .init(target.error ?? WebCore.ExceptionData(code: .InvalidStateError, message: WTF.String()))
        reply.send { CxxEncodedReplies.WebSWServerConnection.encodeSetNavigationPreloadHeaderValueReply($0, result) }
    }

    func getNavigationPreloadState(
        connection: IPC.Connection,
        identifier: CxxDecodedArguments.WebSWServerConnection.GetNavigationPreloadStateIdentifier,
        reply: consuming WebSWServerConnectionGetNavigationPreloadStateReply
    ) {
        let target = resolveNavigationPreloadRegistration(IPC.takeDecoded(identifier), emptyServerMessage: true)
        if let registration = target.registration {
            reply.send {
                CxxEncodedReplies.WebSWServerConnection.encodeGetNavigationPreloadStateReply(
                    $0,
                    WTF.makeExpected(registration.navigationPreloadStateCopy())
                )
            }
        } else {
            let error = target.error ?? WebCore.ExceptionData(code: .InvalidStateError, message: WTF.String())
            reply.send {
                CxxEncodedReplies.WebSWServerConnection.encodeGetNavigationPreloadStateReply($0, WTF.makeUnexpected(error))
            }
        }
    }

    // MARK: Background fetch, cookie store, routes, notifications

    func retrieveRecordResponseBody(
        connection: IPC.Connection,
        recordIdentifier: CxxDecodedArguments.WebSWServerConnection.RetrieveRecordResponseBodyRecordIdentifier,
        callbackIdentifier: CxxDecodedArguments.WebSWServerConnection.RetrieveRecordResponseBodyCallbackIdentifier
    ) {
        let recordID = IPC.takeDecoded(recordIdentifier)
        let callbackID = IPC.takeDecoded(callbackIdentifier)
        let weakThis = WebKit.WebSWServerConnection.WeakSelf(self, .Yes)
        retrieveRecordResponseBody(
            recordID,
            .init(
                consuming: .init { result in
                    guard let protectedThis = weakThis.get() else { return }
                    if !result.has_value() {
                        Messages.WebSWClientConnection.sendNotifyRecordResponseBodyEnd(
                            protectedThis.m_contentConnection.get(),
                            0,
                            callbackID,
                            WebCore.SWClientConnection.expectedResponseBodyError(result)
                        )
                        return
                    }
                    let buffer = WebCore.SWClientConnection.expectedResponseBodyBuffer(result)
                    let ref = buffer.map { IPC.SharedBufferReference($0) } ?? IPC.SharedBufferReference()
                    Messages.WebSWClientConnection.sendNotifyRecordResponseBodyChunk(
                        protectedThis.m_contentConnection.get(),
                        0,
                        callbackID,
                        ref
                    )
                }
            )
        )
    }

    func addCookieChangeSubscriptions(
        connection: IPC.Connection,
        identifier: CxxDecodedArguments.WebSWServerConnection.AddCookieChangeSubscriptionsIdentifier,
        subscriptions: CxxDecodedArguments.WebSWServerConnection.AddCookieChangeSubscriptionsSubscriptions,
        reply: consuming WebSWServerConnectionAddCookieChangeSubscriptionsReply
    ) {
        let registrationID = IPC.takeDecoded(identifier)
        let subs = IPC.takeDecoded(subscriptions)
        if let server = server() {
            if let registration = server.getRegistration(registrationID) {
                registration.addCookieChangeSubscriptions(subs)
            } else {
                WebKit.LogChannel.ServiceWorker().releaseLog
                    .error(
                        "\(self.logPrefix, privacy: .public)AddCookieChangeSubscriptions: Did not handle because no valid registration for registration identifier \(registrationID.toUInt64())"
                    )
            }
        }
        reply.send { CxxEncodedReplies.WebSWServerConnection.encodeAddCookieChangeSubscriptionsReply($0, .init()) }
    }

    func removeCookieChangeSubscriptions(
        connection: IPC.Connection,
        identifier: CxxDecodedArguments.WebSWServerConnection.RemoveCookieChangeSubscriptionsIdentifier,
        subscriptions: CxxDecodedArguments.WebSWServerConnection.RemoveCookieChangeSubscriptionsSubscriptions,
        reply: consuming WebSWServerConnectionRemoveCookieChangeSubscriptionsReply
    ) {
        let registrationID = IPC.takeDecoded(identifier)
        let subs = IPC.takeDecoded(subscriptions)
        if let server = server() {
            if let registration = server.getRegistration(registrationID) {
                registration.removeCookieChangeSubscriptions(subs)
            } else {
                WebKit.LogChannel.ServiceWorker().releaseLog
                    .error(
                        "\(self.logPrefix, privacy: .public)RemoveCookieChangeSubscriptions: Did not handle because no valid registration for registration identifier \(registrationID.toUInt64())"
                    )
            }
        }
        reply.send { CxxEncodedReplies.WebSWServerConnection.encodeRemoveCookieChangeSubscriptionsReply($0, .init()) }
    }

    func cookieChangeSubscriptions(
        connection: IPC.Connection,
        identifier: CxxDecodedArguments.WebSWServerConnection.CookieChangeSubscriptionsIdentifier,
        reply: consuming WebSWServerConnectionCookieChangeSubscriptionsReply
    ) {
        let registrationID = IPC.takeDecoded(identifier)
        guard let server = server() else {
            reply.send { CxxEncodedReplies.WebSWServerConnection.encodeCookieChangeSubscriptionsReply($0, .init()) }
            return
        }
        guard let registration = server.getRegistration(registrationID) else {
            WebKit.LogChannel.ServiceWorker().releaseLog
                .error(
                    "\(self.logPrefix, privacy: .public)CookieChangeSubscriptions: Did not handle because no valid registration for registration identifier \(registrationID.toUInt64())"
                )
            reply.send { CxxEncodedReplies.WebSWServerConnection.encodeCookieChangeSubscriptionsReply($0, .init()) }
            return
        }
        let result = registration.cookieChangeSubscriptions()
        reply.send { CxxEncodedReplies.WebSWServerConnection.encodeCookieChangeSubscriptionsReply($0, WTF.makeExpected(result)) }
    }

    func addRoutes(
        connection: IPC.Connection,
        identifier: CxxDecodedArguments.WebSWServerConnection.AddRoutesIdentifier,
        subscriptions: CxxDecodedArguments.WebSWServerConnection.AddRoutesSubscriptions,
        reply: consuming WebSWServerConnectionAddRoutesReply
    ) {
        guard let server = server() else {
            reply.send {
                CxxEncodedReplies.WebSWServerConnection.encodeAddRoutesReply(
                    $0,
                    WTF.makeUnexpected(WebCore.ExceptionData(code: .TypeError, message: WTF.String("Internal error")))
                )
            }
            return
        }
        let replyBox = NonCopyableBox(consuming: reply)
        server.addRoutes(
            IPC.takeDecoded(identifier),
            .init(consuming: IPC.takeDecoded(subscriptions)),
            .init(
                consuming: .init { result in
                    replyBox.take().send { CxxEncodedReplies.WebSWServerConnection.encodeAddRoutesReply($0, result) }
                }
            )
        )
    }

    #if ENABLE_WEB_PUSH_NOTIFICATIONS
    func getNotifications(
        connection: IPC.Connection,
        registrationURL: CxxDecodedArguments.WebSWServerConnection.GetNotificationsRegistrationURL,
        tag: CxxDecodedArguments.WebSWServerConnection.GetNotificationsTag,
        reply: consuming WebSWServerConnectionGetNotificationsReply
    ) {
        guard let session = checkedSession().get() else {
            reply.send {
                CxxEncodedReplies.WebSWServerConnection.encodeGetNotificationsReply(
                    $0,
                    WTF.makeUnexpected(WebCore.ExceptionData(code: .InvalidStateError, message: WTF.String("No active network session")))
                )
            }
            return
        }
        let replyBox = NonCopyableBox(consuming: reply)
        session.notificationManager()
            .getNotifications(
                IPC.takeDecoded(registrationURL),
                IPC.takeDecoded(tag),
                .init(
                    consuming: .init { expected in
                        replyBox.take().send { CxxEncodedReplies.WebSWServerConnection.encodeGetNotificationsReply($0, expected) }
                    }
                )
            )
    }
    #endif
}

// MARK: - WebSWRegistrationStore

@MainActor
extension WebKit.WebSWRegistrationStore {
    @cxx
    @implementation
    func willDestroyStore() {
        if let state = registrationStoreStates.take(for: swiftKey()) {
            state.updateTimer?.stop()
        }
    }

    @cxx
    @implementation
    override func clearAll(_ callback: WebCore.VoidCompletionHandlerArgument) {
        registrationStoreStates.withState(for: swiftKey()) {
            $0.updates.removeAll()
            $0.flushScheduled = false
            $0.updateTimer?.stop()
        }
        if let manager = m_manager.get().get() {
            manager.clearServiceWorkerRegistrations(consuming: callback.take())
        } else {
            var handler = callback.take()
            handler()
        }
    }

    @cxx
    @implementation
    override func flushChanges(_ callback: WebCore.VoidCompletionHandlerArgument) {
        registrationStoreStates.withState(for: swiftKey()) {
            $0.flushScheduled = false
            $0.updateTimer?.stop()
        }
        updateToStorage(callback)
    }

    @cxx
    @implementation
    override func closeFiles(_ callback: WebCore.VoidCompletionHandlerArgument) {
        let needsFlush = registrationStoreStates.withState(for: swiftKey()) { state -> Bool in
            guard state.flushScheduled else { return false }
            state.flushScheduled = false
            state.updateTimer?.stop()
            return !state.updates.isEmpty
        }
        if needsFlush {
            updateToStorage(WebCore.VoidCompletionHandlerArgument(consuming: .init {}))
        }
        if let manager = m_manager.get().get() {
            manager.closeServiceWorkerRegistrationFiles(consuming: callback.take())
        } else {
            var handler = callback.take()
            handler()
        }
    }

    @cxx
    @implementation
    override func importRegistrationsForOrigin(
        _ topOrigin: WebCore.SecurityOriginData,
        _ callback: Self.ImportRegistrationsCallbackArgument
    ) {
        if let manager = m_manager.get().get() {
            manager.importServiceWorkerRegistrationsForOrigin(topOrigin, consuming: callback.take())
        } else {
            var handler = callback.take()
            handler(consuming: .init())
        }
    }

    @cxx
    @implementation
    override func importOriginList(_ callback: Self.ImportOriginListCallbackArgument) {
        if let manager = m_manager.get().get() {
            manager.importServiceWorkerOriginList(consuming: callback.take())
        } else {
            var handler = callback.take()
            handler(consuming: .init())
        }
    }

    @cxx
    @implementation
    override func updateRegistration(_ registration: WebCore.ServiceWorkerContextDataArgument) {
        let data = registration.take()
        let key = data.registration.key
        let boxed = ContextDataBox(consuming: data)
        registrationStoreStates.withState(for: swiftKey()) { $0.updates[RegistrationKeyHash(key)] = (key, boxed) }
        scheduleUpdateIfNecessary()
    }

    @cxx
    @implementation
    override func removeRegistration(_ key: WebCore.ServiceWorkerRegistrationKey) {
        registrationStoreStates.withState(for: swiftKey()) { $0.updates[RegistrationKeyHash(key)] = (key, nil) }
        scheduleUpdateIfNecessary()
    }

    @cxx
    @implementation
    override func retrieveWorkerScripts(
        _ identifier: WebCore.ServiceWorkerIdentifier,
        _ registrationKey: WebCore.ServiceWorkerRegistrationKey,
        _ scriptURL: WTF.URL,
        _ importedScriptURLs: WebCore.URLVector,
        _ callback: Self.RetrieveWorkerScriptsCallbackArgument
    ) {
        if let manager = m_manager.get().get() {
            let urlsCopy = importedScriptURLs
            manager.retrieveServiceWorkerScripts(identifier, registrationKey, scriptURL, consuming: urlsCopy, consuming: callback.take())
        } else {
            var handler = callback.take()
            handler(consuming: .init())
        }
    }

    private func scheduleUpdateIfNecessary() {
        assert(WTF.isMainRunLoop())
        let weakThis = WebKit.WebSWRegistrationStore.WeakSelf(self, .Yes)
        registrationStoreStates.withState(for: swiftKey()) { state in
            if state.flushScheduled { return }
            state.flushScheduled = true
            let timer =
                state.updateTimer
                ?? {
                    let t = RegistrationUpdateTimer()
                    state.updateTimer = t
                    return t
                }()
            timer.startOneShot(seconds: 0) {
                guard let protectedThis = weakThis.get() else { return }
                let stillScheduled = registrationStoreStates.withState(for: protectedThis.swiftKey()) { state in
                    let active = state.flushScheduled
                    state.flushScheduled = false
                    return active
                }
                if stillScheduled { protectedThis.updateToStorage(WebCore.VoidCompletionHandlerArgument(consuming: .init {})) }
            }
        }
    }

    private func updateToStorage(_ callback: WebCore.VoidCompletionHandlerArgument) {
        precondition(WTF.isMainRunLoop())
        let pending = registrationStoreStates.withState(for: swiftKey()) { state in
            let entries = Array(state.updates.values)
            state.updates.removeAll()
            return entries
        }

        var registrationsToDelete = Self.ServiceWorkerRegistrationKeyVector()
        var registrationsToUpdate = Self.ServiceWorkerContextDataVector()
        for (key, dataBox) in pending {
            if let dataBox { registrationsToUpdate.append(consuming: dataBox.take()) } else { registrationsToDelete.append(consuming: key) }
        }

        guard let manager = m_manager.get().get() else {
            var handler = callback.take()
            handler()
            return
        }
        forwardUpdateServiceWorkerRegistrations(manager, consuming: registrationsToUpdate, consuming: registrationsToDelete, callback)
    }
}

// MARK: - WebSWOriginStore

@MainActor
extension WebKit.WebSWOriginStore {
    @cxx
    @implementation
    func willDestroy() { originStoreStates.remove(for: swiftKey()) }

    @cxx
    @implementation
    func registerSWServerConnection(_ connection: WebKit.WebSWServerConnection) {
        originStoreStates.withState(for: swiftKey()) {
            $0.connections[connection.swiftKey()] = WebKit.WebSWServerConnection.WeakSelf(connection, .Yes)
        }
        if !isStoreEmpty() { sendStoreHandle(to: connection) }
        if m_isImported { Messages.WebSWClientConnection.sendSetSWOriginTableIsImported(connection.ipcConnection(), 0) }
    }

    @cxx
    @implementation
    func unregisterSWServerConnection(_ connection: WebKit.WebSWServerConnection) {
        originStoreStates.withState(for: swiftKey()) { _ = $0.connections.removeValue(forKey: connection.swiftKey()) }
    }

    @cxx
    @implementation
    override func importComplete() {
        m_isImported = true
        for connection in liveConnections() {
            Messages.WebSWClientConnection.sendSetSWOriginTableIsImported(connection.ipcConnection(), 0)
        }
    }

    @cxx
    @implementation
    override func addToStore(_ origin: WebCore.SecurityOriginData) { scheduleAddition(origin) }

    @cxx
    @implementation
    override func removeFromStore(_ origin: WebCore.SecurityOriginData) { scheduleRemoval(origin) }

    @cxx
    @implementation
    override func clearStore() { clearHashStore() }

    @cxx
    @implementation
    func didInvalidateSharedMemory() {
        for connection in liveConnections() { sendStoreHandle(to: connection) }
    }

    private func liveConnections() -> [WebKit.WebSWServerConnection] {
        originStoreStates.withState(for: swiftKey()) { state in
            var result: [WebKit.WebSWServerConnection] = []
            var staleKeys: [UInt64] = []
            for (key, weakConnection) in state.connections {
                if let connection = weakConnection.get() { result.append(connection) } else { staleKeys.append(key) }
            }
            for key in staleKeys { state.connections.removeValue(forKey: key) }
            return result
        }
    }

    private func sendStoreHandle(to connection: WebKit.WebSWServerConnection) {
        sendSharedMemoryHandle(connection.ipcConnection())
    }
}

// MARK: - IPC identifier conversions

extension IPCTypes.ProcessIdentifier {
    init(_ identifier: WebCore.SWServerConnectionIdentifier) {
        // swift-format-ignore: NeverForceUnwrap
        self.init(rawValue: identifier.toUInt64())!
    }
}

extension IPCTypes.ServiceWorkerIdentifier {
    init(_ identifier: WebCore.ServiceWorkerIdentifier) {
        // swift-format-ignore: NeverForceUnwrap
        self.init(rawValue: identifier.toUInt64())!
    }
}

extension IPCTypes.ServiceWorkerRegistrationIdentifier {
    init(_ identifier: WebCore.ServiceWorkerRegistrationIdentifier) {
        // swift-format-ignore: NeverForceUnwrap
        self.init(rawValue: identifier.toUInt64())!
    }
}

extension IPCTypes.FetchIdentifier {
    init(_ identifier: WebCore.FetchIdentifier) {
        // swift-format-ignore: NeverForceUnwrap
        self.init(rawValue: identifier.toUInt64())!
    }
}
