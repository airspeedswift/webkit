// Copyright (C) 2012-2026 Apple Inc. All rights reserved.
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

// A web process's connection, the part of it that is Swift's: it lasts as long as the connection's C++, which names
// it by a token in networkConnectionStates. Its handlers run on the main actor, so it is Sendable as every @MainActor
// class is (the receiver's 'SwiftState='). The connection's other state stays in its C++ until the code that uses it is
// Swift.
@MainActor
final class NetworkConnectionState {
    // The files and directories the UI process let the web process read, lexically normal, by their code units, which
    // compare as the C++ String's did (a Swift String compares by canonical equivalence).
    var allowedFilePaths: Set<[UInt16]> = []

    // The connection's live loaders, by their WebCore::ResourceLoaderIdentifier.
    var networkResourceLoaders: [UInt64: WebKit.NetworkResourceLoader] = [:]

    // Whether the original request of a live loader has an upload, as the UI process was last told.
    var hasUpload = false

    // The load information of the loads whose extra metrics are captured, by their WebCore::ResourceLoaderIdentifier,
    // until the web process takes their metrics.
    var networkLoadInformation: [UInt64: WebCore.NetworkLoadInformation] = [:]

    // The loads deferred until the service worker registrations of their top origin are imported, by their
    // WebCore::ResourceLoaderIdentifier.
    var loadsWaitingForServiceWorkerImport: Set<UInt64> = []
}

extension WebKit.NetworkConnectionToWebProcess {
    @cxx
    @implementation
    @MainActor
    func createSwiftState() -> UInt64 {
        networkConnectionStates.insert(NetworkConnectionState())
    }

    @cxx
    @implementation
    @MainActor
    static func destroySwiftState(_ token: UInt64) {
        _ = networkConnectionStates.take(token)
    }

    // WebCore::LoginStatus::TimeToLiveAuthentication, which Swift cannot import; NetworkConnectionToWebProcess.cpp
    // asserts that the two agree.
    @cxx
    @implementation
    static func loginStatusTimeToLiveAuthentication() -> WTF.Seconds {
        WTF.Seconds(30)
    }

    @MainActor
    var state: NetworkConnectionState {
        guard let state = networkConnectionStates.object(swiftStateToken()) else {
            preconditionFailure("The connection has no Swift state")
        }
        return state
    }
}

// The handlers of the web process's loader messages (NetworkConnectionToWebProcess.messages.in).
extension WebKit.NetworkConnectionToWebProcess {
    @MainActor
    func scheduleResourceLoad(
        connection: IPC.Connection,
        resourceLoadParameters: CxxDecodedArguments.NetworkConnectionToWebProcess.ScheduleResourceLoadResourceLoadParameters,
        existingLoaderToResume: IPCTypes.NetworkResourceLoadIdentifier?
    ) {
        scheduleResourceLoad(resourceLoadParameters, existingLoaderToResume?.rawValue ?? 0)
    }

    // Aborts the load the web process no longer follows, which can no longer answer the loader's messages and would
    // otherwise leak its resources (connections, threads, etc). A load still waiting for the service worker
    // registrations' import is dropped instead.
    @MainActor
    func removeLoadIdentifier(connection: IPC.Connection, resourceLoadIdentifier: IPCTypes.ResourceLoaderIdentifier) {
        let identifier = WebCore.ResourceLoaderIdentifier(resourceLoadIdentifier.rawValue)
        let log = WebKit.LogChannel.Loading().releaseLog
        if removeLoadWaitingForServiceWorkerImport(identifier) {
            log.log(
                "\(self.logPrefix, privacy: .public)removeLoadIdentifier: Removing identifier \(resourceLoadIdentifier.rawValue) of a resource load waiting for service worker registrations to be imported"
            )
            return
        }

        // There is no loader for the identifier when this is a network process respawned after a crash.
        guard let loader = state.networkResourceLoaders[identifier.toUInt64()] else {
            return
        }
        log.log(
            "\(self.logPrefix, privacy: .public)removeLoadIdentifier: Removing identifier \(resourceLoadIdentifier.rawValue) and aborting corresponding loader"
        )
        loader.abort()
        assert(state.networkResourceLoaders[identifier.toUInt64()] == nil)
    }

    // Stops tracking the page's network activity, as a success.
    @MainActor
    func pageLoadCompleted(connection: IPC.Connection, webPageID: IPCTypes.PageIdentifier) {
        pageLoadCompleted(WebCore.PageIdentifier(webPageID.rawValue))
    }

    @MainActor
    func isResourceLoadFinished(connection: IPC.Connection, resourceLoadIdentifier: IPCTypes.ResourceLoaderIdentifier) -> Bool {
        state.networkResourceLoaders[resourceLoadIdentifier.rawValue] == nil
    }
}

extension WebKit.NetworkConnectionToWebProcess {
    // The release log's prefix: "%p - [webProcessIdentifier=%llu] NetworkConnectionToWebProcess::".
    private var logPrefix: Swift.String {
        "\(logIdentifier().description) - [webProcessIdentifier=\(webProcessIdentifier().toUInt64())] NetworkConnectionToWebProcess::"
    }

    @cxx
    @implementation
    func pageLoadCompleted(_ webPageID: WebCore.PageIdentifier) {
        stopAllNetworkActivityTrackingForPage(webPageID, .Success)
    }

    @cxx
    @implementation
    func resetOriginAccessAllowLists() {
        WebCore.SecurityPolicy.resetOriginAccessAllowlists()
    }

    @cxx
    @implementation
    func closeSharedWorkerContextConnection() {
        WebKit.LogChannel.SharedWorker().releaseLog.log("\(self.logPrefix, privacy: .public)closeSharedWorkerContextConnection:")
        m_sharedWorkerContextConnection = .init()
    }

    @cxx
    @implementation
    func unregisterSWConnection() {
        // Holds no reference to the connection across removeConnection(), which may destroy it.
        guard let swServer = m_swConnection.get()?.server(), let identifier = m_swConnection.get()?.identifier() else {
            return
        }
        swServer.removeConnection(identifier)
    }

    @cxx
    @implementation
    func closeSWContextConnection() {
        exchange(&m_swContextConnection, with: .init()).get()?.stop()
    }

    @cxx
    @implementation
    func terminateIdleServiceWorkers() {
        m_swContextConnection.get()?.terminateIdleServiceWorkers()
    }

    @cxx
    @implementation
    func isAlwaysOnLoggingAllowed() -> Bool {
        m_sessionID.isAlwaysOnLoggingAllowed() || m_sharedPreferencesForWebProcess.allowPrivacySensitiveOperationsInNonPersistentDataStores
    }

    @cxx
    @implementation
    func addOriginAccessAllowListEntry(
        _ sourceOrigin: WTF.String,
        _ destinationProtocol: WTF.String,
        _ destinationHost: WTF.String,
        _ allowDestinationSubdomains: Bool
    ) {
        WebCore.SecurityPolicy.addOriginAccessAllowlistEntry(
            WebCore.SecurityOrigin.createFromString(sourceOrigin).get(),
            destinationProtocol,
            destinationHost,
            allowDestinationSubdomains
        )
    }

    @cxx
    @implementation
    func removeOriginAccessAllowListEntry(
        _ sourceOrigin: WTF.String,
        _ destinationProtocol: WTF.String,
        _ destinationHost: WTF.String,
        _ allowDestinationSubdomains: Bool
    ) {
        WebCore.SecurityPolicy.removeOriginAccessAllowlistEntry(
            WebCore.SecurityOrigin.createFromString(sourceOrigin).get(),
            destinationProtocol,
            destinationHost,
            allowDestinationSubdomains
        )
    }

    @cxx
    @implementation
    @MainActor
    func consumeDownloadAuthorization(_ downloadID: WebKit.DownloadID) -> Bool {
        // Not CxxOptional's value, which the MSVC STL breaks here (processIdentifierValue, AuxiliaryProcess.h).
        let authorizedProcess = WebKit.NetworkProcess.singleton().authorizedProcessForDownload(downloadID)
        guard authorizedProcess.has_value() else {
            WebKit.LogChannel.Loading().releaseLog
                .error(
                    "\(self.logPrefix, privacy: .public)consumeDownloadAuthorization: refusing to start download \(downloadID.toUInt64(), privacy: .public) because it is not authorized"
                )
            return false
        }

        // FIXME: add runtime feature flag in follow-up.
        guard WebKit.processIdentifierValue(authorizedProcess).isEqual(m_webProcessIdentifier) else {
            markMessageInvalidWithoutTerminating(
                "Message check failed: *authorizedProcess == m_webProcessIdentifier",
                on: connection()
            )
            return false
        }

        WebKit.NetworkProcess.singleton().removeAuthorizedDownload(downloadID)
        return true
    }
}

// MARK: The service worker connection

extension WebKit.NetworkConnectionToWebProcess {
    @cxx
    @implementation
    func establishWorkerServerConnections() {
        let log = WebKit.LogChannel.Process().releaseLog
        establishSWServerConnection()
        log.log(
            "\(self.logIdentifier().description, privacy: .public) - NetworkConnectionToWebProcess::NetworkConnectionToWebProcess: Connection for web process core identifier \(self.m_webProcessIdentifier.toUInt64(), privacy: .public) established service worker server connection"
        )
        establishSharedWorkerServerConnection()
        log.log(
            "\(self.logIdentifier().description, privacy: .public) - NetworkConnectionToWebProcess::NetworkConnectionToWebProcess: Connection for web process core identifier \(self.m_webProcessIdentifier.toUInt64(), privacy: .public) established shared worker connection"
        )
        #if !WTF_PLATFORM_WATCHOS
        if !m_sharedPreferencesForWebProcess.webSocketEnabled {
            WebKit.LogChannel.IPC().releaseLog
                .log(
                    "\(self.logPrefix, privacy: .public)NetworkConnectionToWebProcess: webSocketEnabled is false (version=\(self.m_sharedPreferencesForWebProcess.version, privacy: .public))"
                )
        }
        #endif
    }

    @cxx
    @implementation
    func establishSWServerConnection() {
        guard m_swConnection.get() == nil, let session = networkSession() else {
            return
        }
        let server = session.serviceWorkerServer
        let connection = WebKit.WebSWServerConnection.create(self, server, m_connection.get(), m_webProcessIdentifier).get()
        m_swConnection = .init(connection, .Yes)
        server.addConnection(WebCore.SWServer.RefConnection(connection))
    }
}

extension WebKit.NetworkConnectionToWebProcess {
    @cxx
    @implementation
    func credentiallessSupport() -> WebCore.CredentiallessSupport {
        WebCore.credentiallessSupport(m_sharedPreferencesForWebProcess.crossOriginEmbedderPolicyCredentiallessEnabled)
    }

    @cxx
    @implementation
    func compressionDictionaryEnabled() -> Bool {
        guard m_sharedPreferencesForWebProcess.compressionDictionaryEnabled, let networkSession = networkSession() else {
            return false
        }
        return networkSession.hasCompressionDictionarySupport()
    }
}

// MARK: Loaders

extension WebKit.NetworkConnectionToWebProcess {
    @cxx
    @implementation
    @MainActor
    func networkResourceLoader(_ identifier: WebCore.ResourceLoaderIdentifier) -> WebKit.RefPtrNetworkResourceLoader {
        WebKit.RefPtrNetworkResourceLoader(state.networkResourceLoaders[identifier.toUInt64()])
    }

    // A live loader with the same identifier keeps its place, and the new one stays out of the map.
    @cxx
    @implementation
    @MainActor
    func adoptNetworkResourceLoader(_ identifier: WebCore.ResourceLoaderIdentifier, _ loader: WebKit.NetworkResourceLoader) {
        let state = state
        assert(state.networkResourceLoaders[identifier.toUInt64()] == nil)
        if state.networkResourceLoaders[identifier.toUInt64()] == nil {
            state.networkResourceLoaders[identifier.toUInt64()] = loader
        }
        if WebKit.NetworkConnectionToWebProcess.originalRequestHasUpload(loader) {
            setHasUpload(true)
        }
    }

    @cxx
    @implementation
    @MainActor
    func cookiesEnabled(
        _ firstParty: WTF.URL,
        _ url: WTF.URL,
        _ frameID: WebKit.NetworkLoaderOptionalFrameIdentifier,
        _ webPageProxyID: WebKit.WebPageProxyIdentifier,
        _ reply: BoolReply
    ) {
        var completionHandler = reply.take()
        let access = validateCookieAccess(
            .NetworkConnectionToWebProcess_CookiesEnabled,
            firstParty,
            url,
            false,
            OptionalWebPageProxyIdentifier(webPageProxyID),
            .No
        )
        do throws(InvalidMessage) {
            try messageCheck { access != .Terminate }
        } catch {
            markMessageInvalid(error, on: m_connection.get())
            completionHandler(false)
            return
        }
        guard access == .Allow,
            let networkStorageSession = WebKit.NetworkProcess.singleton().protectedStorageSession(m_sessionID).get()
        else {
            completionHandler(false)
            return
        }

        observeCookiesEnabledState(networkStorageSession)
        let shouldRelaxThirdPartyCookieBlocking = WebKit.NetworkProcess.singleton()
            .shouldRelaxThirdPartyCookieBlockingForPage(
                OptionalWebPageProxyIdentifier(webPageProxyID)
            )
        completionHandler(
            networkStorageSession.cookiesEnabled(
                firstParty,
                url,
                frameID,
                OptionalWebPageProxyIdentifier(webPageProxyID),
                shouldRelaxThirdPartyCookieBlocking,
                WebKit.NetworkSession.isResourceFromKnownCrossSiteTracker(firstParty, url)
            )
        )
    }

    @cxx
    @implementation
    @MainActor
    func takeNetworkResourceLoader(_ identifier: WebCore.ResourceLoaderIdentifier) -> WebKit.RefPtrNetworkResourceLoader {
        let state = state
        guard let loader = state.networkResourceLoaders.removeValue(forKey: identifier.toUInt64()) else {
            return WebKit.RefPtrNetworkResourceLoader(nil)
        }
        if WebKit.NetworkConnectionToWebProcess.originalRequestHasUpload(loader) {
            setHasUpload(
                state.networkResourceLoaders.values.contains { WebKit.NetworkConnectionToWebProcess.originalRequestHasUpload($0) }
            )
        }
        return WebKit.RefPtrNetworkResourceLoader(loader)
    }

    // Aborts every live loader. Each one leaves the connection as it aborts (didCleanupResourceLoader), or moves to the
    // network process to keep its load alive (transferKeptAliveLoad).
    @cxx
    @implementation
    @MainActor
    func abortAllNetworkResourceLoaders() {
        while let loader = state.networkResourceLoaders.values.first {
            loader.abort()
        }
    }

    // A synchronous load (performSynchronousLoad), whose loader replies with what it loaded. A load the web process may
    // not make replies with nothing.
    @cxx
    @implementation
    @MainActor
    func performSynchronousLoad(
        _ loadParameters: WebKit.NetworkResourceLoadParametersArgument,
        _ reply: WebKit.SynchronousLoadReplyArgument
    ) {
        let parameters = loadParameters.take()
        let networkProcess = WebKit.NetworkProcess.singleton()
        let processIdentifier = webProcessIdentifier()
        do throws(InvalidMessage) {
            try messageCheck {
                networkProcess.allowsFirstPartyForCookies(processIdentifier, parameters.request.firstPartyForCookiesCopy())
            }
        } catch {
            markMessageInvalid(error, on: m_connection.get())
            return
        }
        let log = WebKit.LogChannel.Loading().releaseLog
        guard networkProcess.allowsWebPageProxyIdentifier(processIdentifier, .init(parameters.webPageProxyID)) else {
            log.error(
                "performSynchronousLoad: dropping load from process \(processIdentifier.toUInt64()) for pageID not in allow-list"
            )
            var replyWithResult = WebKit.adaptSynchronousLoadReply(consuming: reply.take())
            replyWithResult(consuming: WebKit.SynchronousLoadResult())
            return
        }
        // Crashes for a load without an identifier, as the loader would.
        let identifier = parameters.identifierValue
        log.log(
            "\(self.logPrefix, privacy: .public)performSynchronousLoad: (parentPID=\(parameters.parentPID), pageProxyID=\(parameters.webPageProxyID.toUInt64()), webPageID=\(parameters.webPageID.toUInt64()), frameID=\(parameters.webFrameID.toUInt64()), resourceID=\(identifier.toUInt64()))"
        )
        assert(state.networkResourceLoaders[identifier.toUInt64()] == nil)

        let loader = WebKit.NetworkResourceLoader.create(consuming: parameters, self, consuming: reply.take()).get()
        adoptNetworkResourceLoader(identifier, loader)
        loader.start()
    }

    // Schedules a load the web process asked for, or a deferred fetch: after the service worker registrations of its
    // top origin are imported, by resuming the parked loader it names, or with a new loader. A failed check marks the
    // message being dispatched invalid, or, off the dispatch (a deferred fetch, a load deferred until the import),
    // terminates the web process.
    @cxx
    @implementation
    @MainActor
    func scheduleResourceLoad(
        _ loadParameters: WebKit.NetworkResourceLoadParametersArgument,
        _ existingLoaderToResume: UInt64
    ) {
        do throws(InvalidMessage) {
            try scheduleCheckedResourceLoad(loadParameters.take(), existingLoaderToResume)
        } catch {
            markMessageInvalid(error, on: m_connection.get())
        }
    }

    @MainActor
    func scheduleCheckedResourceLoad(
        _ parameters: consuming WebKit.NetworkResourceLoadParameters,
        _ existingLoaderToResume: UInt64
    ) throws(InvalidMessage) {
        let networkProcess = WebKit.NetworkProcess.singleton()
        let processIdentifier = webProcessIdentifier()
        let log = WebKit.LogChannel.Loading().releaseLog
        let allowsCookieAccess = networkProcess.allowsFirstPartyForCookies(processIdentifier, parameters.request.firstPartyForCookiesCopy())
        if !allowsCookieAccess {
            log.error(
                "scheduleResourceLoad: Web process does not have cookie access to url \(parameters.request.firstPartyForCookiesCopy().stringCopy().description, privacy: .private) for request \(parameters.request.urlCopy().stringCopy().description, privacy: .private)"
            )
        }
        try messageCheck { allowsCookieAccess }
        guard networkProcess.allowsWebPageProxyIdentifier(processIdentifier, .init(parameters.webPageProxyID)) else {
            log.error("scheduleResourceLoad: dropping load from process \(processIdentifier.toUInt64()) for pageID not in allow-list")
            return
        }
        let hasIdentifier = Bool(fromCxx: parameters.identifier)
        log.log(
            "\(self.logPrefix, privacy: .public)scheduleResourceLoad: (parentPID=\(parameters.parentPID), pageProxyID=\(parameters.webPageProxyID.toUInt64()), webPageID=\(parameters.webPageID.toUInt64()), frameID=\(parameters.webFrameID.toUInt64()), resourceID=\(hasIdentifier ? parameters.identifierValue.toUInt64() : 0), existingLoaderToResume=\(existingLoaderToResume))"
        )
        try messageCheck { hasIdentifier }
        let identifier = parameters.identifierValue

        if let session = networkSession() {
            let server = session.serviceWorkerServer
            let topOrigin = parameters.topOriginForServiceWorkers(parameters.request)
            if !server.isImportCompletedForOrigin(topOrigin) {
                log.log(
                    "\(self.logPrefix, privacy: .public)scheduleResourceLoad: Deferring resource load until service worker registrations for origin are imported"
                )
                addLoadWaitingForServiceWorkerImport(identifier)
                // The closure owns the parameters through their box, and takes them once, when the import completes.
                let deferredParameters = WebKit.NetworkResourceLoadParametersArgument(consuming: parameters)
                server.importRegistrationsForOrigin(
                    topOrigin,
                    consuming: WTF.VoidCompletionHandler { [self] in
                        guard removeLoadWaitingForServiceWorkerImport(identifier) else {
                            log.log(
                                "\(self.logPrefix, privacy: .public)scheduleResourceLoad: Dropping deferred resource load \(identifier.toUInt64()) that was removed while service worker registrations were being imported"
                            )
                            return
                        }
                        let connection = WebKit.NetworkProcess.singleton()
                            .protectedWebProcessConnection(webProcessIdentifier())
                        guard connection.get() != nil else {
                            return
                        }
                        scheduleResourceLoad(deferredParameters, existingLoaderToResume)
                    }
                )
                return
            }
        }

        assert(state.networkResourceLoaders[identifier.toUInt64()] == nil)

        if existingLoaderToResume != 0 {
            let loaderToResume = WebKit.NetworkResourceLoadIdentifier(existingLoaderToResume)
            if let session = networkSession() {
                if session.hasLoaderAwaitingWebProcessTransfer(loaderToResume) {
                    switch session.claimLoaderAwaitingWebProcessTransfer(loaderToResume, self, .init(consuming: parameters)) {
                    case .Success:
                        log.log("\(self.logPrefix, privacy: .public)scheduleResourceLoad: Resuming existing NetworkResourceLoader")
                    case .WrongCaller:
                        try messageCheck { false }
                    case .Pending:
                        break
                    case .PendingClaimsFull:
                        log.error(
                            "\(self.logPrefix, privacy: .public)scheduleResourceLoad: Pending-claim queue full for parked loader \(existingLoaderToResume)"
                        )
                        try messageCheck { false }
                    @unknown default:
                        preconditionFailure("An outcome the claim does not have")
                    }
                    return
                }
                log.error(
                    "\(self.logPrefix, privacy: .public)scheduleResourceLoad: Could not find existing NetworkResourceLoader to resume, will do a fresh load"
                )
            } else {
                log.error(
                    "\(self.logPrefix, privacy: .public)scheduleResourceLoad: Could not find network session of existing NetworkResourceLoader to resume, will do a fresh load"
                )
            }
        }

        if parameters.shouldRecordFrameLoadForStorageAccess && Bool(fromCxx: parameters.mainResourceNavigationDataForAnyFrame),
            let resourceLoadStatistics = resourceLoadStatisticsForSwift()
        {
            resourceLoadStatistics.recordFrameLoadForStorageAccess(
                parameters.webPageProxyID,
                parameters.webFrameID,
                WebCore.RegistrableDomain(parameters.request.urlCopy())
            )
        }

        let loader = WebKit.NetworkResourceLoader.create(consuming: parameters, self, consuming: WebKit.SynchronousLoadReply()).get()
        adoptNetworkResourceLoader(identifier, loader)
        // The loader the map holds: a live one with the same identifier, if there is one, rather than the new one.
        let adoptedLoader = state.networkResourceLoaders[identifier.toUInt64()] ?? loader
        adoptedLoader.startWithServiceWorker()
    }

    // Tells the UI process when the connection starts or stops having a loader with an upload.
    @MainActor
    func setHasUpload(_ hasUpload: Bool) {
        let state = state
        guard state.hasUpload != hasUpload else {
            return
        }
        state.hasUpload = hasUpload
        hasUploadStateChanged(hasUpload)
    }
}

// MARK: Load information

extension WebKit.NetworkConnectionToWebProcess {
    @cxx
    @implementation
    @MainActor
    func addNetworkLoadInformation(_ identifier: WebCore.ResourceLoaderIdentifier, _ information: WebCore.NetworkLoadInformation) {
        let state = state
        assert(state.networkLoadInformation[identifier.toUInt64()] == nil)
        state.networkLoadInformation[identifier.toUInt64()] = information
    }

    @cxx
    @implementation
    @MainActor
    func addNetworkLoadInformationMetrics(_ identifier: WebCore.ResourceLoaderIdentifier, _ metrics: WebCore.NetworkLoadMetrics) {
        let state = state
        assert(state.networkLoadInformation[identifier.toUInt64()] != nil)
        state.networkLoadInformation[identifier.toUInt64(), default: WebCore.NetworkLoadInformation()].metrics = metrics
    }

    @cxx
    @implementation
    @MainActor
    func networkLoadInformationResponse(_ identifier: WebCore.ResourceLoaderIdentifier) -> WebCore.ResourceResponse {
        state.networkLoadInformation[identifier.toUInt64()]?.response ?? WebCore.ResourceResponse()
    }

    @cxx
    @implementation
    @MainActor
    func networkLoadIntermediateInformation(
        _ identifier: WebCore.ResourceLoaderIdentifier
    ) -> WebKit.NetworkTransactionInformationVector {
        state.networkLoadInformation[identifier.toUInt64()]?.transactions ?? WebKit.NetworkTransactionInformationVector()
    }

    @cxx
    @implementation
    @MainActor
    func takeNetworkLoadMetrics(_ identifier: WebCore.ResourceLoaderIdentifier) -> WebCore.NetworkLoadMetrics {
        state.networkLoadInformation.removeValue(forKey: identifier.toUInt64())?.metrics ?? WebCore.NetworkLoadMetrics()
    }

    // Turning the capture off drops the information kept so far, and stops every live loader capturing.
    @cxx
    @implementation
    @MainActor
    func setCaptureExtraNetworkLoadMetricsEnabled(_ enabled: Bool) {
        m_captureExtraNetworkLoadMetricsEnabled = enabled
        guard !enabled else {
            return
        }
        let state = state
        state.networkLoadInformation = [:]
        for loader in state.networkResourceLoaders.values {
            loader.disableExtraNetworkLoadMetricsCapture()
        }
    }
}

// MARK: Load scheduling

extension WebKit.NetworkConnectionToWebProcess {
    @cxx
    @implementation
    @MainActor
    func clearPageSpecificData(_ pageID: WebCore.PageIdentifier) {
        networkSession()?.loadScheduler.clearPageData(pageID)
    }

    @cxx
    @implementation
    @MainActor
    func setResourceLoadSchedulingMode(_ pageIdentifier: WebCore.PageIdentifier, _ mode: WebCore.LoadSchedulingMode) {
        networkSession()?.loadScheduler.setResourceLoadSchedulingMode(pageIdentifier, mode)
    }

    @cxx
    @implementation
    @MainActor
    func prioritizeResourceLoads(_ loadIdentifiers: WebKit.ResourceLoaderIdentifierVector) {
        guard let session = networkSession() else {
            return
        }
        var loads = WebKit.NetworkLoadVector()
        for index in 0..<loadIdentifiers.size() {
            if let networkLoad = networkLoad(ofResourceLoader: loadIdentifiers[index]) {
                loads.append(consuming: WebKit.RefNetworkLoad(networkLoad))
            }
        }
        session.loadScheduler.prioritizeLoads(loads)
    }

    // The network load of the connection's resource loader with this identifier, if it has one.
    @MainActor
    fileprivate func networkLoad(ofResourceLoader identifier: WebCore.ResourceLoaderIdentifier) -> WebKit.NetworkLoad? {
        // Safety: the RefPtr holds the loader for the expression, and Swift retains the load it returns.
        unsafe networkResourceLoader(identifier).get()?.networkLoad()
    }
}

extension WebKit.NetworkSession {
    // The session's load scheduler, which it creates on first use.
    fileprivate var loadScheduler: WebKit.NetworkLoadScheduler {
        // Safety: the session holds its scheduler for its lifetime, and Swift retains the reference it returns.
        unsafe networkLoadScheduler()
    }

    // The session's service worker server, which it creates on first use.
    fileprivate var serviceWorkerServer: WebCore.SWServer {
        // Safety: the session holds its server for its lifetime, and Swift retains the reference it returns.
        unsafe ensureSWServer()
    }

    // The session's storage manager, which it creates with the session.
    fileprivate var sessionStorageManager: WebKit.NetworkStorageManager {
        // Safety: the session holds its storage manager for its lifetime, and Swift retains the reference it returns.
        unsafe storageManager()
    }
}

// MARK: Loads waiting for service worker import

extension WebKit.NetworkConnectionToWebProcess {
    @cxx
    @implementation
    @MainActor
    func addLoadWaitingForServiceWorkerImport(_ identifier: WebCore.ResourceLoaderIdentifier) {
        state.loadsWaitingForServiceWorkerImport.insert(identifier.toUInt64())
    }

    // Whether the load was still waiting, which it no longer is.
    @cxx
    @implementation
    @MainActor
    func removeLoadWaitingForServiceWorkerImport(_ identifier: WebCore.ResourceLoaderIdentifier) -> Bool {
        state.loadsWaitingForServiceWorkerImport.remove(identifier.toUInt64()) != nil
    }
}

// MARK: Platform calls

extension WebKit.NetworkConnectionToWebProcess {
    // Resolves the host ahead of a load, when the session allows it.
    @cxx
    @implementation
    @MainActor
    func prefetchDNS(_ hostname: WTF.String) {
        guard let networkSession = networkSession(), networkSession.canPrefetchDNS() else {
            return
        }
        WebCore.prefetchDNS(hostname)
    }
}

// MARK: File access

extension WebKit.NetworkConnectionToWebProcess {
    @cxx
    @implementation
    @MainActor
    func allowAccessToFile(_ path: WTF.String) {
        state.allowedFilePaths.insert(FileSystem.lexicallyNormal(path).utf16Units)
    }

    // Whether the path is inside a file or directory allowed by allowAccessToFile(). The root itself is never checked.
    @cxx
    @implementation
    @MainActor
    func isFilePathAllowed(_ path: WTF.String) -> Bool {
        let allowedFilePaths = state.allowedFilePaths
        var path = FileSystem.lexicallyNormal(path)
        var parentPath = FileSystem.parentPath(path)
        while !(parentPath == path) {
            if allowedFilePaths.contains(path.utf16Units) {
                return true
            }
            path = parentPath
            parentPath = FileSystem.parentPath(path)
        }
        return false
    }
}

// The members that reach the storage session, which they hold for the call (protectedStorageSession).
extension WebKit.NetworkConnectionToWebProcess {
    @cxx
    @implementation
    @MainActor
    func removeStorageAccessForFrame(_ frameID: WebCore.FrameIdentifier, _ webPageProxyID: WebKit.WebPageProxyIdentifier) {
        WebKit.NetworkProcess.singleton().protectedStorageSession(m_sessionID).get()?.removeStorageAccessForFrame(frameID, webPageProxyID)
    }
}

// The members that send one message to the web process's NetworkProcessConnection, on its Swift sender. The C++ sent
// each with destination 0.
extension WebKit.NetworkConnectionToWebProcess {
    @cxx
    @implementation
    func setOnLineState(_ isOnLine: Bool) {
        Messages.NetworkProcessConnection.sendSetOnLineState(m_connection.get(), 0, isOnLine)
    }

    @cxx
    @implementation
    func cookieEnabledStateMayHaveChanged() {
        Messages.NetworkProcessConnection.sendUpdateCachedCookiesEnabled(m_connection.get(), 0)
    }

    @cxx
    @implementation
    @MainActor
    func dropNonSerializableInProcessCache(
        _ originProcess: WebCore.ProcessIdentifier,
        _ identifier: WebCore.NonSerializedDataIdentifier
    ) {
        guard let connection = WebKit.NetworkProcess.singleton().protectedWebProcessConnection(originProcess).get() else {
            return
        }
        Messages.NetworkProcessConnection.sendDropNonSerializableInProcessCache(connection.m_connection.get(), 0, identifier)
    }
}

extension WebKit.NetworkResourceLoadParameters {
    // The load's identifier. Crashes for a load without one, as Markable::value() does.
    fileprivate var identifierValue: WebCore.ResourceLoaderIdentifier {
        #if compiler(>=6.2) && hasFeature(ImportUnsafeCxxMethodsAsAlwaysUnsafe)
        // Safe: value() returns a reference into the parameters, which the getter borrows while it copies the value out.
        unsafe identifier.value().pointee
        #else
        // Safe: value() returns a reference into the parameters, which the getter borrows while it copies the value out.
        unsafe identifier.__valueUnsafe().pointee
        #endif
    }
}

// The members that read the connection's WTF hash containers.
extension WebKit.NetworkConnectionToWebProcess {
    // Whether the web process registered the blob URL with no top origin, or holds a handle to it.
    @cxx
    @implementation
    func ownsBlobURL(_ url: WTF.URL) -> Bool {
        let key = BlobURLKey(first: url, second: .init())
        return hasBlobURLKey(key)
    }

    // The local network access recorded for the frame, else for its parent frame.
    @cxx
    @implementation
    func localNetworkAccessFrameRecord(
        _ frameID: WebCore.FrameIdentifier,
        _ parentFrameID: WebKit.NetworkLoaderOptionalFrameIdentifier
    ) -> OptionalLocalNetworkAccessFrameRecord {
        let record = localNetworkAccessFrameRecordCopy(frameID)
        guard !record.has_value(), let parentFrameID = Optional(fromCxx: parentFrameID) else {
            return record
        }
        return localNetworkAccessFrameRecordCopy(parentFrameID)
    }
}

// The members that change the connection's WTF hash containers.
extension WebKit.NetworkConnectionToWebProcess {
    // Gives back the deferred fetch quota of a reservation this connection made, once.
    @cxx
    @implementation
    @MainActor
    func releaseDeferredFetchQuota(_ identifier: WebCore.DeferredFetchIdentifier) {
        guard removeDeferredFetchQuotaReservation(identifier) else {
            return
        }
        WebKit.NetworkProcess.singleton().releaseDeferredFetchQuota(identifier)
    }

    // Forgets the frame's local network access, here and in the session's statistics store.
    @cxx
    @implementation
    @MainActor
    func clearFrameLoadRecordsForStorageAccess(_ frameID: WebCore.FrameIdentifier) {
        removeLocalNetworkAccessFrameRecord(frameID)
        resourceLoadStatisticsForSwift()?.clearFrameLoadRecordsForStorageAccess(frameID)
    }
}

// The members that send one message to the UI process, on the network process's parent connection. The C++ sent
// each with destination 0, the parent connection's only one (AuxiliaryProcess::messageSenderDestinationID).
extension WebKit.NetworkConnectionToWebProcess {
    @cxx
    @implementation
    func hasUploadStateChanged(_ hasUpload: Bool) {
        WebKit.LogChannel.Loading().releaseLog
            .log("\(self.logPrefix, privacy: .public)hasUploadStateChanged: (hasUpload=\(hasUpload ? 1 : 0, privacy: .public))")
        guard let connection = WebKit.networkProcessParentConnection().get() else {
            return
        }
        Messages.NetworkProcessProxy.sendSetWebProcessHasUploads(connection, 0, m_webProcessIdentifier, hasUpload)
    }

    @cxx
    @implementation
    func terminateForInvalidLoaderResumeClaim() {
        WebKit.LogChannel.IPC().releaseLog
            .fault(
                "NetworkConnectionToWebProcess::terminateForInvalidLoaderResumeClaim: WebContent process \(self.m_webProcessIdentifier.toUInt64(), privacy: .public) queued a resume for a parked NetworkResourceLoader assigned to a different process; requesting termination"
            )
        guard let connection = WebKit.networkProcessParentConnection().get() else {
            return
        }
        Messages.NetworkProcessProxy.sendTerminateWebProcess(
            connection,
            0,
            m_webProcessIdentifier,
            IPC.MessageName.NetworkConnectionToWebProcess_ScheduleResourceLoad
        )
    }

    @cxx
    @implementation
    func terminateSWContextConnectionDueToUnresponsiveness() {
        if let connection = WebKit.networkProcessParentConnection().get() {
            Messages.NetworkProcessProxy.sendProcessHasUnresponseServiceWorker(connection, 0, webProcessIdentifier())
        }
        closeSWContextConnection()
    }

    // Tells the web process, as the C++ did with destination 0.
    @cxx
    @implementation
    func cookieAcceptPolicyChanged(_ newPolicy: WebCore.HTTPCookieAcceptPolicy) {
        Messages.NetworkProcessConnection.sendCookieAcceptPolicyChanged(m_connection.get(), 0, newPolicy)
    }
}

// The handlers whose reply carries nothing.
extension WebKit.NetworkConnectionToWebProcess {
    // Replies at once: the web process waits on it for the messages it sent before.
    @cxx
    @implementation
    func flushNetworkProcessIPC(_ reply: EmptyReply) {
        var completionHandler = reply.take()
        completionHandler()
    }

    // Lets the web process read the path, for a test only.
    @cxx
    @implementation
    @MainActor
    func registerBlobPathForTesting(_ path: WTF.String, _ reply: EmptyReply) {
        var completionHandler = reply.take()
        if allowTestOnlyIPC() {
            allowAccessToFile(path)
        }
        completionHandler()
    }
}

// The network activity of the connection's loads: a root activity for each page, and one under it for each load.
extension WebKit.NetworkConnectionToWebProcess {
    // Ends a load's activity with its code. A top resource that does not succeed ends its page's activity as well.
    @cxx
    @implementation
    func stopTrackingResourceLoad(
        _ resourceID: WebCore.ResourceLoaderIdentifier,
        _ code: WebKit.NetworkConnectionToWebProcess.NetworkActivityCompletionCode
    ) {
        let itemIndex = findNetworkActivityTracker(resourceID)
        guard (0..<m_networkActivityTrackers.size()).contains(itemIndex) else {
            return
        }
        let isTopResource = m_networkActivityTrackers[itemIndex].isTopResource
        let pageID = m_networkActivityTrackers[itemIndex].pageID
        m_networkActivityTrackers[itemIndex].networkActivity.complete(code)
        m_networkActivityTrackers.removeAt(itemIndex)
        if isTopResource && code != .Success {
            stopAllNetworkActivityTrackingForPage(pageID, code)
        }
    }

    // Cancels every activity, as the connection closes.
    @cxx
    @implementation
    func stopAllNetworkActivityTracking() {
        for index in 0..<m_networkActivityTrackers.size() {
            m_networkActivityTrackers[index].networkActivity.complete(.Cancel)
        }
        m_networkActivityTrackers.clear()
        m_lastRootActivityCompletionCodesForTesting.clear()
    }

    // Ends the page's activities: its root one with the code, the others as canceled. The root's code stays for the
    // tests until the page's browsing context is removed (browsingContextRemoved).
    @cxx
    @implementation
    func stopAllNetworkActivityTrackingForPage(
        _ pageID: WebCore.PageIdentifier,
        _ rootCompletionCode: WebKit.NetworkConnectionToWebProcess.NetworkActivityCompletionCode
    ) {
        for index in 0..<m_networkActivityTrackers.size()
        where m_networkActivityTrackers[index].pageID.toUInt64() == pageID.toUInt64() {
            let isRootActivity = m_networkActivityTrackers[index].isRootActivity
            let code = isRootActivity ? rootCompletionCode : .Cancel
            m_networkActivityTrackers[index].networkActivity.complete(code)
            if isRootActivity {
                setLastRootActivityCompletionCodeForTesting(pageID, code)
            }
        }
        for index in (0..<m_networkActivityTrackers.size()).reversed()
        where m_networkActivityTrackers[index].pageID.toUInt64() == pageID.toUInt64() {
            m_networkActivityTrackers.removeAt(index)
        }
    }
}

// MARK: Closing

extension WebKit.NetworkConnectionToWebProcess {
    // The body of didClose(IPC::Connection&), whose C++ override holds the connection across it and then closes what
    // only some builds have.
    @cxx
    @implementation
    @MainActor
    func didCloseConnection(_ connection: IPC.Connection) {
        closeAllEntangledMessagePorts()

        exchange(&m_swContextConnection, with: .init()).get()?.stop()
        m_sharedWorkerContextConnection = .init()

        // Deferred fetches have to go out before the loaders below are aborted.
        sendAllDeferredFetches()

        #if canImport(Darwin)
        WebKit.LogChannel.Loading().releaseLog
            .log(
                "\(self.logPrefix, privacy: .public)didClose: WebProcess (\(connection.remoteProcessID())) closed its connection. Aborting related loaders."
            )
        #else
        WebKit.LogChannel.Loading().releaseLog
            .log(
                "\(self.logPrefix, privacy: .public)didClose: WebProcess closed its connection. Aborting related loaders."
            )
        #endif

        abortAllNetworkResourceLoaders()

        if let networkSession = networkSession() {
            closeInNetworkSession(networkSession, connection)
        }

        // All trackers of resources that were in the middle of being loaded were stopped with the abort() calls above,
        // but the root activity trackers still need sweeping up.
        stopAllNetworkActivityTracking()

        let networkProcess = WebKit.NetworkProcess.singleton()
        networkProcess.connectionToWebProcessClosed(connection, m_sessionID)
        networkProcess.removeNetworkConnectionToWebProcess(self)
    }
}

// MARK: Cookies

extension WebKit.NetworkConnectionToWebProcess {
    @cxx
    @implementation
    @MainActor
    func validateCookieAccess(
        _ messageName: IPC.MessageName,
        _ firstParty: WTF.URL,
        _ url: WTF.URL,
        _ claimsSameSite: Bool,
        _ webPageProxyID: OptionalWebPageProxyIdentifier,
        _ allowUnhostedURL: AllowUnhostedURL
    ) -> CookieAccess {
        let networkProcess = WebKit.NetworkProcess.singleton()
        guard networkProcess.allowsFirstPartyForCookies(m_webProcessIdentifier, firstParty) else {
            return .Terminate
        }

        // Deliberately not a message check: a process can legitimately send a stale page identifier during page
        // teardown, and terminating it for that would be a regression.
        guard networkProcess.allowsWebPageProxyIdentifier(m_webProcessIdentifier, webPageProxyID) else {
            WebKit.LogChannel.IPC().releaseLog
                .error(
                    "\(self.logPrefix, privacy: .public)\(IPC.description(messageName), privacy: .public): dropping request from process \(self.m_webProcessIdentifier.toUInt64(), privacy: .public) for pageID not in allow-list"
                )
            return .Disallow
        }

        guard networkConnectionToWebProcessAllowsCookieAccess(firstParty, url) else {
            return .Disallow
        }

        // firstParty is not enough: under site isolation, a cross-site iframe's process is allowed its embedder as a
        // first party, so it could otherwise name the embedder's URL and get the embedder's own cookies.
        if allowUnhostedURL == .No {
            guard hostsDomain(WebCore.RegistrableDomain(url)) else {
                WebKit.LogChannel.IPC().releaseLog
                    .error(
                        "\(self.logPrefix, privacy: .public)\(IPC.description(messageName), privacy: .public): Rejecting cookie access for a site this process does not host"
                    )
                return .Disallow
            }
        }

        // Not `&&`: its autoclosure would capture the borrowed URLs.
        if claimsSameSite {
            guard Self.shouldTreatAsSameSite(firstParty, url) else {
                WebKit.LogChannel.IPC().releaseLog
                    .error(
                        "\(self.logPrefix, privacy: .public)\(IPC.description(messageName), privacy: .public): Rejecting cookie access due to invalid sameSiteInfo"
                    )
                return .Disallow
            }
        }

        return .Allow
    }

    @cxx
    @implementation
    func storageAccessQuirkForTopFrameDomain(_ topFrameURL: WTF.URL, _ reply: RegistrableDomainsReply) {
        var completionHandler = reply.take()
        completionHandler(WebCore.storageAccessQuirkForTopFrameDomain(topFrameURL))
    }

    @cxx
    @implementation
    @MainActor
    func cookiesEnabledSync(
        _ firstParty: WTF.URL,
        _ url: WTF.URL,
        _ frameID: WebKit.NetworkLoaderOptionalFrameIdentifier,
        _ webPageProxyID: WebKit.WebPageProxyIdentifier,
        _ reply: BoolReply
    ) {
        cookiesEnabled(firstParty, url, frameID, webPageProxyID, reply)
    }
}

// MARK: Activity trackers

extension WebKit.NetworkConnectionToWebProcess {
    @cxx
    @implementation
    func findRootNetworkActivity(_ pageID: WebCore.PageIdentifier) -> Int {
        for index in 0..<m_networkActivityTrackers.size()
        where m_networkActivityTrackers[index].isRootActivity
            && m_networkActivityTrackers[index].pageID.toUInt64() == pageID.toUInt64()
        {
            return index
        }
        return Int(bitPattern: UInt.max)
    }

    @cxx
    @implementation
    func findNetworkActivityTracker(_ resourceID: WebCore.ResourceLoaderIdentifier) -> Int {
        for index in 0..<m_networkActivityTrackers.size()
        where m_networkActivityTrackers[index].resourceID.asOptional().value?.toUInt64() == resourceID.toUInt64() {
            return index
        }
        return Int(bitPattern: UInt.max)
    }
}

// An empty first party domain (such as about:blank) is acceptable at the IPC layer but does not permit cookie use,
// unless it is a file URL accessing cookies for another URL without a registrable domain.
func networkConnectionToWebProcessAllowsCookieAccess(_ firstParty: borrowing WTF.URL, _ url: borrowing WTF.URL) -> Bool {
    if !WebCore.RegistrableDomain(firstParty).isEmpty() {
        return true
    }
    // Not `&&`: its autoclosure would capture, and so consume, the borrowed `url`.
    guard firstParty.protocolIsFile() else {
        return false
    }
    return WebCore.RegistrableDomain(url).isEmpty()
}

extension WebKit.NetworkConnectionToWebProcess {
    // Answers the resource load statistics' cookie query under `replyIdentifier`
    // (WebResourceLoadStatisticsStore::completeStatisticsBoolReplyForSwift), false without a network session.
    @MainActor
    func hasCookiesForSwift(_ domain: WebCore.RegistrableDomain, _ replyIdentifier: UInt64) {
        guard networkSession() != nil else {
            WebKit.WebResourceLoadStatisticsStore.completeStatisticsBoolReplyForSwift(replyIdentifier, false)
            return
        }
        guard let storageSession = WebKit.NetworkProcess.singleton().protectedStorageSession(m_sessionID).get() else {
            preconditionFailure("A connection with a network session has a storage session")
        }
        storageSession.hasCookies(
            domain,
            consuming: WTF.BoolCompletionHandler { hasCookies in
                WebKit.WebResourceLoadStatisticsStore.completeStatisticsBoolReplyForSwift(replyIdentifier, hasCookies)
            }
        )
    }

    // Records the local network access of the frame.
    func recordLocalNetworkAccessFrame(_ frameID: WebCore.FrameIdentifier, consuming record: LocalNetworkAccessFrameRecord) {
        setLocalNetworkAccessFrameRecord(frameID, record)
    }

    // Asks the UI process synchronously, for the test of incoming synchronous messages; false if the send fails.
    @cxx
    @implementation
    func testProcessIncomingSyncMessagesWhenWaitingForSyncReply(
        _ pageID: WebKit.WebPageProxyIdentifier,
        _ reply: BoolReply
    ) {
        var completionHandler = reply.take()
        guard let connection = WebKit.networkProcessParentConnection().get() else {
            preconditionFailure("a synchronous message to the UI process without a UI process connection")
        }
        // The network process's messages to the UI process have no destination (AuxiliaryProcess::messageSenderDestinationID).
        completionHandler(
            Messages.NetworkProcessProxy.sendTestProcessIncomingSyncMessagesWhenWaitingForSyncReply(connection, 0, pageID, false)
        )
    }
}

// Image loads for decoding, which the web process asks for by URL.
extension WebKit.NetworkConnectionToWebProcess {
    @cxx
    @implementation
    @MainActor
    func loadImageForDecoding(
        _ request: WebCore.ResourceRequest,
        _ pageID: WebKit.WebPageProxyIdentifier,
        _ maximumBytesFromNetwork: UInt64,
        _ reply: LoadImageForDecodingReply
    ) {
        var request = request
        let url = request.urlCopy()
        do throws(InvalidMessage) {
            try messageCheck { url.isValid() && url.protocolIsInHTTPFamily() }
            if request.firstPartyForCookiesCopy().isValid() {
                let firstParty = request.firstPartyForCookiesCopy()
                try messageCheck {
                    WebKit.NetworkProcess.singleton().allowsFirstPartyForCookies(m_webProcessIdentifier, firstParty)
                }
            } else {
                request.setAllowCookies(false)
            }
        } catch {
            markMessageInvalid(error, on: m_connection.get())
            var completionHandler = reply.take()
            completionHandler(consuming: WTF.makeUnexpected(WebCore.ResourceError()))
            return
        }
        guard let networkSession = networkSession() else {
            var completionHandler = reply.take()
            completionHandler(consuming: WTF.makeUnexpected(WebCore.ResourceError()))
            return
        }
        // The limit converts to size_t as the C++ did: a client's SIZE_MAX (no limit) stays SIZE_MAX, which Int(_:)
        // would trap on.
        networkSession.loadImageForDecoding(
            consuming: request,
            pageID,
            Int(truncatingIfNeeded: maximumBytesFromNetwork),
            consuming: reply.take()
        )
    }
}

// A loader leaving the connection (when it is done, or when its load is kept alive past the web process), and the
// removal of a socket channel and of a delivered message batch's callback.
extension WebKit.NetworkConnectionToWebProcess {
    @cxx
    @implementation
    @MainActor
    func didCleanupResourceLoader(_ loader: WebKit.NetworkResourceLoader) {
        precondition(WTF.RunLoop.isMain())
        if loader.isKeptAlive() {
            WebKit.NetworkProcess.singleton().removeKeptAliveLoad(loader)
            return
        }
        _ = takeNetworkResourceLoader(loader.coreIdentifier())
    }

    @cxx
    @implementation
    func removeSocketChannel(_ identifier: WebCore.WebSocketIdentifier) {
        let removed = removeNetworkSocketChannel(identifier)
        assert(removed)
    }

    @cxx
    @implementation
    func countWebSocketChannelsForTesting(_ reply: UInt32Reply) {
        var completionHandler = reply.take()
        completionHandler(networkSocketChannelCount)
    }

    // The socket channel map holds counted channels: Swift only reads its size or removes a key, which the map's C++
    // derefs, and never holds a channel.
    fileprivate var networkSocketChannelCount: UInt32 {
        // Safety: reads the size of the connection's own map, on the main thread.
        unsafe m_networkSocketChannels.size()
    }

    fileprivate func removeNetworkSocketChannel(_ identifier: WebCore.WebSocketIdentifier) -> Bool {
        // Safety: removes a key from the connection's own map; the map's C++ derefs the channel.
        unsafe m_networkSocketChannels.remove(identifier)
    }

    @cxx
    @implementation
    @MainActor
    func transferKeptAliveLoad(_ loader: WebKit.NetworkResourceLoader) {
        precondition(WTF.RunLoop.isMain())
        assert(loader.isKeptAlive())
        assert(networkResourceLoader(loader.coreIdentifier()).get() != nil)
        if let takenLoader = takeNetworkResourceLoader(loader.coreIdentifier()).get() {
            WebKit.NetworkProcess.singleton().addKeptAliveLoad(takenLoader)
        }
    }

    @cxx
    @implementation
    func sharedWorkerServerToContextConnectionIsNoLongerNeeded() {
        WebKit.LogChannel.SharedWorker().releaseLog
            .log("\(self.logPrefix, privacy: .public)sharedWorkerServerToContextConnectionIsNoLongerNeeded:")
        if let connection = WebKit.networkProcessParentConnection().get() {
            Messages.NetworkProcessProxy.sendRemoteWorkerContextConnectionNoLongerNeeded(
                connection,
                0,
                .SharedWorker,
                webProcessIdentifier()
            )
        }
        m_sharedWorkerContextConnection = .init()
    }

    @cxx
    @implementation
    func serviceWorkerServerToContextConnectionNoLongerNeeded() {
        WebKit.LogChannel.ServiceWorker().releaseLog
            .log(
                "\(self.logPrefix, privacy: .public)serviceWorkerServerToContextConnectionNoLongerNeeded: WebProcess no longer useful for running service workers"
            )
        if let connection = WebKit.networkProcessParentConnection().get() {
            Messages.NetworkProcessProxy.sendRemoteWorkerContextConnectionNoLongerNeeded(
                connection,
                0,
                .ServiceWorker,
                webProcessIdentifier()
            )
        }
        closeSWContextConnection()
    }

    // A null callback is possible only when the network process crashed while the message port connection was being
    // established.
    @cxx
    @implementation
    func didDeliverMessagePortMessages(_ messageBatchIdentifier: WebKit.MessageBatchIdentifier) {
        callMessageBatchDeliveryCompletionHandler(messageBatchIdentifier)
    }

    fileprivate func callMessageBatchDeliveryCompletionHandler(_ messageBatchIdentifier: WebKit.MessageBatchIdentifier) {
        // Safety: take() moves the handler out of the connection's map, on the main thread, so this frame owns it.
        let taken = unsafe m_messageBatchDeliveryCompletionHandlers.take(messageBatchIdentifier)
        var callback = taken
        if Bool(fromCxx: callback) {
            callback()
        }
    }
}

// Routes a message from the web process to the child that receives it, by its receiver name. The children whose
// identifier is a key in a map of incomplete types, those whose types Swift sees incomplete, and the receivers built on
// some platforms only, are routed by C++ helpers.
extension WebKit.NetworkConnectionToWebProcess {
    @cxx
    @implementation
    @MainActor
    func dispatchMessage(_ connection: borrowing IPC.Connection, _ decoder: borrowing IPC.Decoder) -> Bool {
        precondition(WTF.RunLoop.isMain())
        let receiverName = decoder.messageReceiverName()
        do throws(InvalidMessage) {
            // For security reasons, Messages::NetworkProcess IPC is only supposed to come from the UIProcess.
            try messageCheck { receiverName != .NetworkProcess }
            switch receiverName {
            case .NetworkResourceLoader:
                let identifier = decoder.destinationID()
                try messageCheck { networkConnectionIsValidIdentifier(identifier) }
                networkResourceLoader(WebCore.ResourceLoaderIdentifier(identifier)).get()?
                    .didReceiveMessage(connection, decoder)
            case .NetworkSocketChannel:
                // FIXME: Replace this with message endpoint enablement check after root cause of rdar://problem/142320806 is fixed.
                guard m_sharedPreferencesForWebProcess.webSocketEnabled else {
                    WebKit.LogChannel.IPC().releaseLog
                        .error(
                            "\(self.logPrefix, privacy: .public)dispatchMessage: ignoring message '\(IPC.description(decoder.messageName()), privacy: .public)' as webSocketEnabled is false (version=\(self.m_sharedPreferencesForWebProcess.version, privacy: .public))"
                        )
                    assertionFailure()
                    return true
                }
                try messageCheck { networkConnectionIsValidIdentifier(decoder.destinationID()) }
                dispatchToSocketChannel(connection, decoder)
            case .NetworkTransportSession:
                try messageCheck { networkConnectionIsValidIdentifier(decoder.destinationID()) }
                dispatchToTransportSession(connection, decoder)
            case .WebSWServerConnection:
                m_swConnection.get()?.didReceiveMessage(connection, decoder)
            case .WebSWServerToContextConnection:
                m_swContextConnection.get()?.didReceiveMessage(connection, decoder)
            case .ServiceWorkerFetchTask:
                m_swContextConnection.get()?.didReceiveFetchTaskMessage(connection, decoder)
            #if ENABLE_IPC_TESTING_API
            case .IPCTester:
                m_ipcTester.get().didReceiveMessage(connection, decoder)
            #endif
            default:
                return dispatchToOtherReceiver(connection, decoder)
            }
            return true
        } catch {
            markMessageInvalid(error, on: connection)
            return false
        }
    }
}

// Members that follow a main frame load's redirection and keep the web process's preferences.
extension WebKit.NetworkConnectionToWebProcess {
    // Only a main frame load may take a redirection response for its navigation.
    @cxx
    @implementation
    @MainActor
    func useRedirectionForCurrentNavigation(_ identifier: WebCore.ResourceLoaderIdentifier, _ response: WebCore.ResourceResponse) {
        do throws(InvalidMessage) {
            try messageCheck { response.isRedirection() }
        } catch {
            markMessageInvalid(error, on: m_connection.get())
            return
        }
        guard let loader = networkResourceLoader(identifier).get() else {
            return
        }
        do throws(InvalidMessage) {
            try messageCheck { loader.isMainFrameLoad() }
        } catch {
            markMessageInvalid(error, on: m_connection.get())
            return
        }
        loader.useRedirectionForCurrentNavigation(consuming: response)
    }

    // Keeps the web process's preferences, and gives them to the session's storage manager for this connection.
    @cxx
    @implementation
    func updateSharedPreferencesForWebProcess(_ sharedPreferencesForWebProcess: WebKit.SharedPreferencesForWebProcess) {
        m_sharedPreferencesForWebProcess = sharedPreferencesForWebProcess
        guard let session = networkSession() else {
            return
        }
        session.sessionStorageManager.updateSharedPreferencesForConnection(
            m_connection.get(),
            m_sharedPreferencesForWebProcess
        )
    }
}

// The handlers of the web process's local network access query and service worker context messages
// (NetworkConnectionToWebProcess.messages.in).
extension WebKit.NetworkConnectionToWebProcess {
    // Asks the UI process for the page's local network access permission, which it answers for the origin's top origin.
    @MainActor
    func queryLocalNetworkAccessPermission(
        connection: IPC.Connection,
        webPageProxyID: IPCTypes.WebPageProxyIdentifier?,
        origin: CxxDecodedArguments.NetworkConnectionToWebProcess.QueryLocalNetworkAccessPermissionOrigin,
        addressSpace: WebCore.IPAddressSpace
    ) async -> IPCTypes.PermissionState? {
        let origin = networkConnectionTakeClientOrigin(origin)
        let pageID: OptionalWebPageProxyIdentifier =
            if let webPageProxyID { .init(WebKit.WebPageProxyIdentifier(webPageProxyID.rawValue)) } else { .init() }
        guard let parentConnection = WebKit.networkProcessParentConnection().get() else {
            preconditionFailure("a local network access permission query without a UI process connection")
        }
        let sessionID = sessionID()
        return await withCheckedContinuation { continuation in
            // The network process's messages to the UI process have no destination (AuxiliaryProcess::messageSenderDestinationID).
            Messages.NetworkProcessProxy.sendQueryLocalNetworkAccessPermission(
                parentConnection,
                0,
                sessionID,
                pageID,
                origin,
                addressSpace,
                consuming: OptionalPermissionStateCompletionHandler(isolation: nil) { @Sendable state in
                    continuation.resume(returning: networkConnectionPermissionState(state))
                }
            )
        }
    }

    // The C++-decoded std::optional<ScriptExecutionContextIdentifier> of EstablishSWContextConnection.
    typealias ServiceWorkerPageIdentifierArgument =
        CxxDecodedArguments.NetworkConnectionToWebProcess.EstablishSWContextConnectionServiceWorkerPageIdentifier

    @MainActor
    func establishSWContextConnection(
        connection: IPC.Connection,
        webPageProxyID: IPCTypes.WebPageProxyIdentifier,
        site: CxxDecodedArguments.NetworkConnectionToWebProcess.EstablishSWContextConnectionSite,
        serviceWorkerPageIdentifier: ServiceWorkerPageIdentifierArgument,
        crossOriginEmbedderPolicy: WebCore.CrossOriginEmbedderPolicyValue
    ) async throws(InvalidMessage) {
        let site = networkConnectionTakeSite(site)
        let serviceWorkerPageIdentifier = WebKit.takeCxxDecodedScriptExecutionContextIdentifier(serviceWorkerPageIdentifier)
        guard let session = networkSession() else {
            return
        }
        let server = session.serviceWorkerServer
        let domain = WebKit.siteDomain(site)
        let processIdentifier = webProcessIdentifier()
        try messageCheck {
            WebKit.NetworkProcess.singleton().allowsFirstPartyForCookies(processIdentifier, domain)
        }

        // FIXME: We should message check m_swContextConnection.

        let log = WebKit.LogChannel.ServiceWorker().releaseLog
        guard server.hasPendingConnectionDomain(.init(first: domain, second: crossOriginEmbedderPolicy)) else {
            log.log(
                "\(self.logPrefix, privacy: .public)establishSWContextConnection is called while its server is not requesting for a context connection"
            )
            return
        }

        assert(m_swContextConnection.get() == nil)
        if m_swContextConnection.get() != nil {
            log.error("\(self.logPrefix, privacy: .public)establishSWContextConnection is called with an existing context connection")
            closeSWContextConnection()
        }

        let contextConnection = WebKit.WebSWServerToContextConnection.create(
            self,
            WebKit.WebPageProxyIdentifier(webPageProxyID.rawValue),
            consuming: site,
            serviceWorkerPageIdentifier,
            server,
            crossOriginEmbedderPolicy
        )
        m_swContextConnection = .init(contextConnection.get())
    }
}

// The origin and the site of a message's C++-decoded IPC::Untrusted argument, opened without a validation procedure
// (IPC::UnvalidatedReason::NeedsReview), as the C++ handlers they replaced did: the local network access query sends
// the origin to the UI process, which answers for its top origin, and the service worker context connection checks
// its site's domain itself. Each argument is taken once, by the handler it is passed to.
// FIXME: Replace NeedsReview with a validation procedure when the C++ handlers' follow-up does.
private func networkConnectionTakeClientOrigin(
    _ argument: CxxDecodedArguments.NetworkConnectionToWebProcess.QueryLocalNetworkAccessPermissionOrigin
) -> WebCore.ClientOrigin {
    // Safety: takes the argument that C++ decoded, once; a repeated take gives nil, which the guard rejects.
    guard let origin = unsafe WebKit.takeUnvalidatedNeedsReview(argument).value else {
        fatalError("a C++-decoded argument is taken once")
    }
    return origin
}

private func networkConnectionTakeSite(
    _ argument: CxxDecodedArguments.NetworkConnectionToWebProcess.EstablishSWContextConnectionSite
) -> WebCore.Site {
    // Safety: takes the argument that C++ decoded, once; a repeated take gives nil, which the guard rejects.
    guard let site = unsafe WebKit.takeUnvalidatedNeedsReview(argument).value else {
        fatalError("a C++-decoded argument is taken once")
    }
    return site
}

#if !canImport(Darwin)
// The other ports have no WTF protocol to conform to through C++ (WTFCompletionHandlerNonApple+Extras.swift): the
// argument type is stated.
extension WebKit.NetworkConnectionToWebProcess.OptionalPermissionStateCompletionHandler: CxxCompletionHandler {
    typealias Argument = WebKit.NetworkConnectionToWebProcess.OptionalPermissionState
}
#endif

// The UI process's answer, as the reply encodes it.
func networkConnectionPermissionState(
    _ state: WebKit.NetworkConnectionToWebProcess.OptionalPermissionState
) -> IPCTypes.PermissionState? {
    guard state.has_value() else {
        return nil
    }
    return switch WebKit.NetworkConnectionToWebProcess.permissionStateValue(state) {
    case .Granted: .granted
    case .Denied: .denied
    case .Prompt: .prompt
    @unknown default: fatalError("WebCore.PermissionState has no other value")
    }
}

// ObjectIdentifierGenericBase::isValidIdentifier: neither 0 nor the hash table's deleted value.
func networkConnectionIsValidIdentifier(_ identifier: UInt64) -> Bool {
    identifier != 0 && identifier != UInt64.max
}
