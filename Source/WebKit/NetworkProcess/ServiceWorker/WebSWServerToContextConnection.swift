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
import wtf

private struct WebSWServerToContextConnectionState {
    var ongoingFetches: [UInt64: WebKit.WebSWServerConnection.WeakFetchTask] = [:]
    var ongoingDownloads: [UInt64: WebKit.WebSWServerToContextConnection.WeakDownloadTask] = [:]
    var requestPendingStreamStates: [UInt64: WebCore.PendingStreamState] = [:]
    var processingFunctionalEventCount: UInt64 = 0
}

@MainActor
private let contextConnectionStates = MainActorStateTable<WebSWServerToContextConnectionState>()

@MainActor
extension WebKit.WebSWServerToContextConnection {
    private var parentProcessConnection: IPC.Connection? { protectedNetworkProcess().get()?.parentProcessConnection() }

    private func beginFunctionalEvent() {
        let shouldStart = contextConnectionStates.withState(for: swiftKey()) { state in
            let wasZero = state.processingFunctionalEventCount == 0
            state.processingFunctionalEventCount += 1
            return wasZero
        }
        if shouldStart, let connection = parentProcessConnection {
            Messages.NetworkProcessProxy.sendStartServiceWorkerBackgroundProcessing(connection, 0, webProcessIdentifier())
        }
    }

    private func endFunctionalEvent() {
        let shouldEnd = contextConnectionStates.withState(for: swiftKey()) { state in
            guard state.processingFunctionalEventCount > 0 else { return false }
            state.processingFunctionalEventCount -= 1
            return state.processingFunctionalEventCount == 0
        }
        if shouldEnd, let connection = parentProcessConnection {
            Messages.NetworkProcessProxy.sendEndServiceWorkerBackgroundProcessing(connection, 0, webProcessIdentifier())
        }
    }

    // MARK: - Lifecycle

    @cxx
    @implementation
    func didInitialize(_ crossOriginEmbedderPolicy: WebCore.CrossOriginEmbedderPolicyValue) {
        if let connection = m_connection.get() {
            m_webProcessIdentifier = connection.webProcessIdentifier()
        }
        contextConnectionStates.insert(for: swiftKey()) { WebSWServerToContextConnectionState() }
        setCrossOriginEmbedderPolicyValue(crossOriginEmbedderPolicy)
        server()?.addContextConnection(self)
    }

    @cxx
    @implementation
    func willDestroy() {
        let (fetchesEmpty, downloadsEmpty) = contextConnectionStates.withState(for: swiftKey()) {
            ($0.ongoingFetches.isEmpty, $0.ongoingDownloads.isEmpty)
        }
        assert(fetchesEmpty && downloadsEmpty)
        contextConnectionStates.remove(for: swiftKey())
    }

    @cxx
    @implementation
    func stop() {
        let (fetches, downloads) = contextConnectionStates.withState(for: swiftKey()) {
            state -> (
                [WebKit.WebSWServerConnection.WeakFetchTask],
                [WebKit.WebSWServerToContextConnection.WeakDownloadTask]
            ) in
            let fetches = Array(state.ongoingFetches.values)
            let downloads = Array(state.ongoingDownloads.values)
            state.ongoingFetches.removeAll()
            state.ongoingDownloads.removeAll()
            return (fetches, downloads)
        }
        for weakFetch in fetches { weakFetch.get()?.contextClosed() }
        for weakDownload in downloads { weakDownload.get().get()?.contextClosed() }

        if isServerContextConnection(), let server = server() {
            server.removeContextConnection(self)
        }
    }

    @cxx
    @implementation
    func isServerContextConnection() -> Bool {
        guard let server = server(),
            let current = server.contextConnectionForRegistrableDomain(registrableDomainCopy(), crossOriginEmbedderPolicyValue())
        else { return false }
        return current.webProcessIdentifier().toUInt64() == webProcessIdentifier().toUInt64()
    }

    @cxx
    @implementation
    func protectedNetworkProcess() -> WebKit.WebSWServerConnection.NetworkProcessRefPtr {
        m_connection.get() != nil
            ? WebKit.WebSWServerConnection.NetworkProcessRefPtr(WebKit.NetworkProcess.singleton())
            : WebKit.WebSWServerConnection.NetworkProcessRefPtr()
    }

    @cxx
    @implementation
    func protectedIPCConnection() -> WebKit.ServiceWorkerFetchTask.IPCConnectionRefPtr {
        if let connection = m_connection.get() {
            return WebKit.ServiceWorkerFetchTask.IPCConnectionRefPtr(connection.connection())
        }
        return WebKit.ServiceWorkerFetchTask.IPCConnectionRefPtr()
    }

    @cxx
    @implementation
    func sharedPreferencesForWebProcess() -> WebKit.OptionalSharedPreferencesForWebProcess {
        m_connection.get()?.sharedPreferencesForWebProcess() ?? .init()
    }

    @cxx
    @implementation
    func terminateIdleServiceWorkers() {
        if isServerContextConnection(), let server = server() {
            server.terminateIdleServiceWorkers(self)
        }
    }

    @cxx
    @implementation
    func startFetch(_ task: WebKit.ServiceWorkerFetchTask) { task.start(self) }

    // MARK: - Fetch and download registration

    @cxx
    @implementation
    func registerFetch(_ task: WebKit.ServiceWorkerFetchTask) {
        let key = task.fetchIdentifier().toUInt64()
        contextConnectionStates.withState(for: swiftKey()) { state in
            assert(state.ongoingFetches[key] == nil)
            state.ongoingFetches[key] = WebKit.WebSWServerConnection.WeakFetchTask(task, .Yes)
        }
    }

    @cxx
    @implementation
    func unregisterFetch(_ task: WebKit.ServiceWorkerFetchTask) {
        let key = task.fetchIdentifier().toUInt64()
        contextConnectionStates.withState(for: swiftKey()) { state in
            assert(state.ongoingFetches[key] != nil)
            state.ongoingFetches.removeValue(forKey: key)
        }
    }

    @cxx
    @implementation
    func registerDownload(_ task: WebKit.ServiceWorkerDownloadTask) {
        let key = task.fetchIdentifier().toUInt64()
        contextConnectionStates.withState(for: swiftKey()) { state in
            assert(state.ongoingDownloads[key] == nil)
            state.ongoingDownloads[key] = task.weakPtrForSwift()
        }
    }

    @cxx
    @implementation
    func unregisterDownload(_ task: WebKit.ServiceWorkerDownloadTask) {
        let key = task.fetchIdentifier().toUInt64()
        _ = contextConnectionStates.withState(for: swiftKey()) { $0.ongoingDownloads.removeValue(forKey: key) }
    }

    @cxx
    @implementation
    func fetchTaskForMessage(_ destinationID: UInt64) -> WebKit.ServiceWorkerFetchTask.ServiceWorkerFetchTaskRefPtr {
        do throws(InvalidMessage) {
            try messageCheck("isValidIdentifier(destinationID)") { destinationID != 0 && destinationID != .max }
        } catch {
            if let ipc = protectedIPCConnection().get() { markMessageInvalid(error, on: ipc) }
            return WebKit.ServiceWorkerFetchTask.ServiceWorkerFetchTaskRefPtr()
        }
        let weakFetch = contextConnectionStates.withState(for: swiftKey()) { $0.ongoingFetches[destinationID] }
        if let fetch = weakFetch?.get() {
            return WebKit.ServiceWorkerFetchTask.ServiceWorkerFetchTaskRefPtr(fetch)
        }
        return WebKit.ServiceWorkerFetchTask.ServiceWorkerFetchTaskRefPtr()
    }

    // MARK: - Messages to the SW host WebProcess

    @cxx
    @implementation
    override func installServiceWorkerContext(
        _ contextData: WebCore.ServiceWorkerContextDataArgument,
        _ workerData: WebCore.ServiceWorkerData,
        _ userAgent: WTF.String,
        _ workerThreadMode: WebCore.WorkerThreadMode,
        _ advancedPrivacyProtections: WebCore.OptionSetAdvancedPrivacyProtections
    ) {
        guard let connection = protectedIPCConnection().get() else { return }
        let data = contextData.take()
        Messages.WebSWContextManagerConnection.sendInstallServiceWorker(
            connection,
            0,
            data,
            workerData,
            userAgent,
            workerThreadMode,
            m_isInspectable,
            advancedPrivacyProtections
        )
    }

    @cxx
    @implementation
    override func updateAppInitiatedValue(
        _ serviceWorkerIdentifier: WebCore.ServiceWorkerIdentifier,
        _ lastNavigationWasAppInitiated: WebCore.LastNavigationWasAppInitiated
    ) {
        guard let connection = protectedIPCConnection().get() else { return }
        WebSWContextManagerConnectionMessages.updateAppInitiatedValue(
            on: connection,
            to: 0,
            serviceWorkerIdentifier: IPCTypes.ServiceWorkerIdentifier(serviceWorkerIdentifier),
            lastNavigationWasAppInitiated: lastNavigationWasAppInitiated == .Yes ? .yes : .no
        )
    }

    @cxx
    @implementation
    override func fireInstallEvent(_ serviceWorkerIdentifier: WebCore.ServiceWorkerIdentifier) {
        guard let connection = protectedIPCConnection().get() else { return }
        WebSWContextManagerConnectionMessages.fireInstallEvent(
            on: connection,
            to: 0,
            identifier: IPCTypes.ServiceWorkerIdentifier(serviceWorkerIdentifier)
        )
    }

    @cxx
    @implementation
    override func fireActivateEvent(_ serviceWorkerIdentifier: WebCore.ServiceWorkerIdentifier) {
        guard let connection = protectedIPCConnection().get() else { return }
        WebSWContextManagerConnectionMessages.fireActivateEvent(
            on: connection,
            to: 0,
            identifier: IPCTypes.ServiceWorkerIdentifier(serviceWorkerIdentifier)
        )
    }

    @cxx
    @implementation
    override func terminateWorker(_ serviceWorkerIdentifier: WebCore.ServiceWorkerIdentifier) {
        beginFunctionalEvent()
        guard let connection = protectedIPCConnection().get() else { return }
        Messages.WebSWContextManagerConnection.sendTerminateWorker(connection, 0, serviceWorkerIdentifier)
    }

    @cxx
    @implementation
    override func firePushEvent(
        _ serviceWorkerIdentifier: WebCore.ServiceWorkerIdentifier,
        _ data: WebCore.OptionalByteVector,
        _ proposedPayload: WebCore.OptionalNotificationPayload,
        _ callback: Self.FirePushEventCallbackArgument
    ) {
        beginFunctionalEvent()
        let weakThis = WebKit.WebSWServerToContextConnection.WeakSelf(self, .Yes)
        sendFirePushEvent(
            serviceWorkerIdentifier,
            data,
            proposedPayload,
            Self.FirePushEventReplyCallback { reply in
                weakThis.get()?.endFunctionalEvent()
                var handler = callback.take()
                handler(reply)
            }
        )
    }

    @cxx
    @implementation
    override func fireNotificationEvent(
        _ serviceWorkerIdentifier: WebCore.ServiceWorkerIdentifier,
        _ data: WebCore.NotificationData,
        _ eventType: WebCore.NotificationEventType,
        _ callback: WebCore.BoolCompletionHandlerArgument
    ) {
        beginFunctionalEvent()
        guard let ipcConn = ipcConnection() else {
            endFunctionalEvent()
            var handler = callback.take()
            handler(false)
            return
        }
        let weakThis = WebKit.WebSWServerToContextConnection.WeakSelf(self, .Yes)
        _ = Messages.WebSWContextManagerConnection.sendWithAsyncReplyFireNotificationEvent(
            ipcConn,
            0,
            serviceWorkerIdentifier,
            data,
            eventType,
            WTF.BoolCompletionHandler { (wasProcessed: Bool) in
                guard let protectedThis = weakThis.get(), let connection = protectedThis.m_connection.get() else {
                    var handler = callback.take()
                    handler(wasProcessed)
                    return
                }
                protectedThis.endFunctionalEvent()
                if let session = connection.networkSession(), wasProcessed, eventType == .Click {
                    Self.setMostRecentWebPushInteractionTime(
                        session,
                        protectedThis.registrableDomainCopy(),
                        WTF.VoidCompletionHandler {
                            var handler = callback.take()
                            handler(wasProcessed)
                        }
                    )
                    return
                }
                var handler = callback.take()
                handler(wasProcessed)
            }
        )
    }

    @cxx
    @implementation
    override func fireBackgroundFetchEvent(
        _ serviceWorkerIdentifier: WebCore.ServiceWorkerIdentifier,
        _ info: WebCore.BackgroundFetchInformation,
        _ callback: WebCore.BoolCompletionHandlerArgument
    ) {
        beginFunctionalEvent()
        guard let ipcConn = ipcConnection() else {
            endFunctionalEvent()
            var handler = callback.take()
            handler(false)
            return
        }
        let weakThis = WebKit.WebSWServerToContextConnection.WeakSelf(self, .Yes)
        _ = Messages.WebSWContextManagerConnection.sendWithAsyncReplyFireBackgroundFetchEvent(
            ipcConn,
            0,
            serviceWorkerIdentifier,
            info,
            WTF.BoolCompletionHandler { wasProcessed in
                weakThis.get()?.endFunctionalEvent()
                var handler = callback.take()
                handler(wasProcessed)
            }
        )
    }

    @cxx
    @implementation
    override func fireBackgroundFetchClickEvent(
        _ serviceWorkerIdentifier: WebCore.ServiceWorkerIdentifier,
        _ info: WebCore.BackgroundFetchInformation,
        _ callback: WebCore.BoolCompletionHandlerArgument
    ) {
        beginFunctionalEvent()
        guard let ipcConn = ipcConnection() else {
            endFunctionalEvent()
            var handler = callback.take()
            handler(false)
            return
        }
        let weakThis = WebKit.WebSWServerToContextConnection.WeakSelf(self, .Yes)
        _ = Messages.WebSWContextManagerConnection.sendWithAsyncReplyFireBackgroundFetchClickEvent(
            ipcConn,
            0,
            serviceWorkerIdentifier,
            info,
            WTF.BoolCompletionHandler { wasProcessed in
                weakThis.get()?.endFunctionalEvent()
                var handler = callback.take()
                handler(wasProcessed)
            }
        )
    }

    @cxx
    @implementation
    override func connectionIsNoLongerNeeded() {
        m_connection.get()?.serviceWorkerServerToContextConnectionNoLongerNeeded()
    }

    @cxx
    @implementation
    override func terminateDueToUnresponsiveness() {
        m_connection.get()?.terminateSWContextConnectionDueToUnresponsiveness()
    }

    @cxx
    @implementation
    func openWindowImpl(
        _ identifier: WebCore.ServiceWorkerIdentifier,
        _ url: WTF.URL,
        _ callback: Self.OpenWindowCallbackArgument
    ) {
        guard let server = server() else {
            var handler = callback.take()
            handler(consuming: WTF.makeUnexpected(WebCore.ExceptionData(code: .TypeError, message: WTF.String("No SWServer"))))
            return
        }
        guard let worker = server.workerByID(identifier).get() else {
            var handler = callback.take()
            handler(
                consuming: WTF.makeUnexpected(WebCore.ExceptionData(code: .TypeError, message: WTF.String("No remaining service worker")))
            )
            return
        }
        guard let connection = m_connection.get(), let parentConnection = parentProcessConnection else {
            var handler = callback.take()
            handler(consuming: WTF.makeUnexpected(WebCore.ExceptionData(code: .TypeError, message: WTF.String("No parent connection"))))
            return
        }

        let origin = Self.workerOrigin(worker)
        _ = Messages.NetworkProcessProxy.sendWithAsyncReplyOpenWindowFromServiceWorker(
            parentConnection,
            0,
            connection.sessionID(),
            url.stringCopy(),
            origin.clientOrigin,
            .init { pageIdentifier in
                guard let pageID = pageIdentifier.value else {
                    var handler = callback.take()
                    handler(consuming: .init())
                    return
                }
                guard let currentServer = self.server() else {
                    var handler = callback.take()
                    handler(consuming: WTF.makeUnexpected(WebCore.ExceptionData(code: .TypeError, message: WTF.String("No SWServer"))))
                    return
                }
                var handler = callback.take()
                handler(consuming: WTF.makeExpected(currentServer.topLevelServiceWorkerClientFromPageIdentifier(origin, pageID)))
            }
        )
    }

    @cxx
    @implementation
    func setThrottleState(_ isThrottleable: Bool) {
        m_isThrottleable = isThrottleable
        if let connection = protectedIPCConnection().get() {
            WebSWContextManagerConnectionMessages.setThrottleState(on: connection, to: 0, isThrottleable: isThrottleable)
        }
    }

    @cxx
    @implementation
    override func setInspectable(_ inspectable: WebCore.ServiceWorkerIsInspectable) {
        guard m_isInspectable != inspectable else { return }
        m_isInspectable = inspectable
        if let connection = protectedIPCConnection().get() {
            WebSWContextManagerConnectionMessages.setInspectable(
                on: connection,
                to: 0,
                inspectable: inspectable == .Yes ? .yes : .no
            )
        }
    }

    #if ENABLE_CONTENT_EXTENSIONS
    @cxx
    @implementation
    override func reportNetworkUsageToWorkerClient(
        _ identifier: WebCore.ScriptExecutionContextIdentifier,
        _ bytesTransferredOverNetworkDelta: UInt64
    ) {
        if let webConnection = WebKit.WebSWServerConnection.asWebSWServerConnection(server()?.connection(identifier.processIdentifier())) {
            webConnection.reportNetworkUsageToWorkerClient(identifier, bytesTransferredOverNetworkDelta)
        }
    }
    #endif

    // MARK: - Messages back from the SW host process

    @cxx
    @implementation
    func didFinishActivation(_ serviceWorkerIdentifier: WebCore.ServiceWorkerIdentifier) {
        guard let worker = WebCore.SWServerWorker.existingWorkerWeakForIdentifier(serviceWorkerIdentifier).get() else { return }
        let state = worker.state()
        if state == .Redundant { return }
        do throws(InvalidMessage) {
            try messageCheck("state == ServiceWorkerState::Activating") { state == .Activating }
        } catch {
            // swift-format-ignore: NeverForceUnwrap
            markMessageInvalid(error, on: protectedIPCConnection().get()!)
            return
        }
        super.didFinishActivation(serviceWorkerIdentifier)
    }

    func didFinishInstall(
        connection: IPC.Connection,
        jobDataIdentifier: CxxDecodedArguments.WebSWServerToContextConnection.DidFinishInstallJobDataIdentifier,
        serviceWorkerIdentifier: CxxDecodedArguments.WebSWServerToContextConnection.DidFinishInstallServiceWorkerIdentifier,
        wasSuccessful: Bool
    ) throws(InvalidMessage) {
        let jobID = IPC.takeDecoded(jobDataIdentifier)
        let workerID = IPC.takeDecoded(serviceWorkerIdentifier)
        guard let worker = WebCore.SWServerWorker.existingWorkerWeakForIdentifier(workerID).get() else { return }
        let state = worker.state()
        if state == .Redundant { return }
        try messageCheck("state == ServiceWorkerState::Installing") { state == .Installing }
        super.didFinishInstall(jobID, workerID, wasSuccessful)
    }

    func skipWaiting(
        connection: IPC.Connection,
        identifier: CxxDecodedArguments.WebSWServerToContextConnection.SkipWaitingIdentifier
    ) throws(InvalidMessage) {
        if let worker = WebCore.SWServerWorker.existingWorkerWeakForIdentifier(IPC.takeDecoded(identifier)).get() {
            try messageCheck("worker->isTerminating() || worker->registration()") {
                worker.isTerminating() || worker.hasRegistration()
            }
            worker.skipWaiting()
        }
    }

    func workerTerminated(
        connection: IPC.Connection,
        identifier: CxxDecodedArguments.WebSWServerToContextConnection.WorkerTerminatedIdentifier
    ) {
        endFunctionalEvent()
        super.workerTerminated(IPC.takeDecoded(identifier))
    }

    func setAsInspected(
        connection: IPC.Connection,
        identifier: CxxDecodedArguments.WebSWServerToContextConnection.SetAsInspectedIdentifier,
        isInspected: Bool
    ) {
        let workerID = IPC.takeDecoded(identifier)
        super.setAsInspected(workerID, isInspected)

        #if ENABLE_WEB_PUSH_NOTIFICATIONS
        if isInspected,
            let session = m_connection.get()?.networkSession(),
            let worker = WebCore.SWServerWorker.existingWorkerWeakForIdentifier(workerID).get()
        {
            let scopeURL = Self.registrationScopeURL(worker)
            session.notificationManager().setServiceWorkerIsBeingInspected(scopeURL, true)
            let weakConnection = m_connection
            worker.whenTerminated(
                .init(
                    consuming: .init {
                        if let session = weakConnection.get()?.networkSession() {
                            session.notificationManager().setServiceWorkerIsBeingInspected(scopeURL, false)
                        }
                    }
                )
            )
        }
        #endif
    }

    private static func extractSourceOrigin(
        _ untrusted: WebKit.WebSWServerConnection.UntrustedSecurityOriginData
    ) -> WebCore.SecurityOriginData {
        // Safety: matches upstream WebSWServerToContextConnection::postMessageToServiceWorkerClient (.NeedsReview).
        unsafe untrusted.unsafeExtractWithoutValidation(.NeedsReview)
    }

    func postMessageToServiceWorkerClient(
        connection: IPC.Connection,
        destination: CxxDecodedArguments.WebSWServerToContextConnection.PostMessageToServiceWorkerClientDestination,
        message: CxxDecodedArguments.WebSWServerToContextConnection.PostMessageToServiceWorkerClientMessage,
        source: CxxDecodedArguments.WebSWServerToContextConnection.PostMessageToServiceWorkerClientSource,
        sourceOrigin: CxxDecodedArguments.WebSWServerToContextConnection.PostMessageToServiceWorkerClientSourceOrigin,
        blobURLs: CxxDecodedArguments.WebSWServerToContextConnection.PostMessageToServiceWorkerClientBlobURLs
    ) {
        let destinationID = IPC.takeDecoded(destination)
        let decodedMessage = IPC.takeDecoded(message)
        let sourceID = IPC.takeDecoded(source)
        let origin = Self.extractSourceOrigin(IPC.takeDecoded(sourceOrigin))
        let urls = IPC.takeDecoded(blobURLs)

        guard let clientConnection = server()?.connection(destinationID.processIdentifier()) else { return }
        let blobURLsInFlight = m_connection.get()?.retainBlobURLsWhileMessageIsInFlight(urls) ?? WTF.CompletionHandlerCallingScope()
        clientConnection.postMessageToServiceWorkerClient(
            destinationID,
            decodedMessage,
            sourceID,
            origin,
            .init(consuming: blobURLsInFlight)
        )
    }

    func focus(
        connection: IPC.Connection,
        serviceWorkerClientIdentifier: CxxDecodedArguments.WebSWServerToContextConnection.FocusServiceWorkerClientIdentifier,
        reply: consuming WebSWServerToContextConnectionFocusReply
    ) {
        let clientID = IPC.takeDecoded(serviceWorkerClientIdentifier)
        guard let clientConnection = server()?.connection(clientID.processIdentifier()) else {
            reply.send { CxxEncodedReplies.WebSWServerToContextConnection.encodeFocusReply($0, .init()) }
            return
        }
        let replyBox = NonCopyableBox(consuming: reply)
        clientConnection.focusServiceWorkerClient(
            clientID,
            .init(
                consuming: .init { result in
                    replyBox.take().send { CxxEncodedReplies.WebSWServerToContextConnection.encodeFocusReply($0, result) }
                }
            )
        )
    }

    func navigate(
        connection: IPC.Connection,
        clientIdentifier: CxxDecodedArguments.WebSWServerToContextConnection.NavigateClientIdentifier,
        serviceWorkerIdentifier: CxxDecodedArguments.WebSWServerToContextConnection.NavigateServiceWorkerIdentifier,
        url: CxxDecodedArguments.WebSWServerToContextConnection.NavigateUrl,
        reply: consuming WebSWServerToContextConnectionNavigateReply
    ) {
        let clientID = IPC.takeDecoded(clientIdentifier)
        let workerID = IPC.takeDecoded(serviceWorkerIdentifier)
        let targetURL = IPC.takeDecoded(url)

        func fail(_ reply: consuming WebSWServerToContextConnectionNavigateReply, _ message: Swift.String) {
            reply.send {
                CxxEncodedReplies.WebSWServerToContextConnection.encodeNavigateReply(
                    $0,
                    WTF.makeUnexpected(WebCore.ExceptionData(code: .TypeError, message: WTF.String(message)))
                )
            }
        }

        guard let worker = WebCore.SWServerWorker.existingWorkerWeakForIdentifier(workerID).get() else {
            return fail(reply, "no service worker")
        }
        guard worker.isClientActiveServiceWorker(clientID) else {
            return fail(reply, "service worker is not the client active service worker")
        }
        guard let data = worker.findClientByIdentifier(clientID).value,
            data.pageIdentifier.value != nil,
            let frameIdentifier = data.frameIdentifier.value,
            let parentConnection = parentProcessConnection
        else {
            return fail(reply, "cannot navigate service worker client")
        }

        let weakThis = WebKit.WebSWServerToContextConnection.WeakSelf(self, .Yes)
        let clientOrigin = Self.workerOrigin(worker)
        let replyBox = NonCopyableBox(consuming: reply)
        _ = Messages.NetworkProcessProxy.sendWithAsyncReplyNavigateServiceWorkerClient(
            parentConnection,
            0,
            frameIdentifier,
            clientID,
            targetURL,
            .init { navReply in
                guard let protectedThis = weakThis.get(), let server = protectedThis.server() else {
                    return fail(replyBox.take(), "service worker is gone")
                }
                guard let pageID = navReply.page.value, let frameID = navReply.frame.value else {
                    return fail(replyBox.take(), "navigate failed")
                }
                var clientData = WebCore.OptionalServiceWorkerClientData()
                let clients = server.clientsForOriginValues(clientOrigin)
                for index in 0..<clients.size() {
                    let data = clients[index]
                    if let clientPageID = data.pageIdentifier.value,
                        clientPageID.toUInt64() == pageID.toUInt64(),
                        let clientFrameID = data.frameIdentifier.value,
                        clientFrameID.toUInt64() == frameID.toUInt64(),
                        WTF.equalIgnoringFragmentIdentifier(data.url, targetURL)
                    {
                        clientData = WebCore.OptionalServiceWorkerClientData(data)
                        break
                    }
                }
                replyBox.take()
                    .send { CxxEncodedReplies.WebSWServerToContextConnection.encodeNavigateReply($0, WTF.makeExpected(clientData)) }
            }
        )
    }

    func reportConsoleMessage(
        connection: IPC.Connection,
        identifier: CxxDecodedArguments.WebSWServerToContextConnection.ReportConsoleMessageIdentifier,
        messageSource: CxxDecodedArguments.WebSWServerToContextConnection.ReportConsoleMessageMessageSource,
        messageLevel: CxxDecodedArguments.WebSWServerToContextConnection.ReportConsoleMessageMessageLevel,
        message: CxxDecodedArguments.WebSWServerToContextConnection.ReportConsoleMessageMessage,
        requestIdentifier: UInt64
    ) {
        let workerID = IPC.takeDecoded(identifier)
        let source = IPC.takeDecoded(messageSource)
        let level = IPC.takeDecoded(messageLevel)
        let text = IPC.takeDecoded(message)
        guard let worker = server()?.workerByID(workerID).get(),
            let networkConnection = m_connection.get(),
            let parentConnection = parentProcessConnection
        else { return }
        Messages.NetworkProcessProxy.sendReportConsoleMessage(
            parentConnection,
            0,
            networkConnection.sessionID(),
            worker.scriptURLCopy(),
            Self.workerOrigin(worker).clientOrigin,
            source,
            level,
            text,
            requestIdentifier
        )
    }

    // MARK: - Pending stream upload forwarding

    func startPendingStreamUploadForwarding(
        connection: IPC.Connection,
        fetchIdentifier: CxxDecodedArguments.WebSWServerToContextConnection.StartPendingStreamUploadForwardingFetchIdentifier
    ) {
        let fetchID = IPC.takeDecoded(fetchIdentifier)
        let key = fetchID.toUInt64()
        let sendError = {
            if let ipc = self.protectedIPCConnection().get() {
                Messages.WebSWContextManagerConnection.sendForwardPendingStreamUploadError(ipc, 0, fetchID)
            }
        }
        guard let fetch = contextConnectionStates.withState(for: swiftKey(), { $0.ongoingFetches[key] })?.get() else {
            return sendError()
        }
        guard let loader = fetch.loader() else {
            WebKit.LogChannel.ServiceWorker().releaseLog.error("StartPendingStreamUpload no loader")
            return sendError()
        }
        guard let pendingState = loader.protectedPendingStreamState().get() else {
            WebKit.LogChannel.ServiceWorker().releaseLog.error("StartPendingStreamUpload no pendingStreamState")
            return sendError()
        }

        contextConnectionStates.withState(for: swiftKey()) { $0.requestPendingStreamStates[key] = pendingState }
        Messages.WebResourceLoader.sendServiceWorkerPendingStreamForwardingNeedData(
            loader.connectionToWebProcess().connection(),
            loader.coreIdentifier().toUInt64()
        )
        setPendingStreamDataAvailableHandler(pendingState, fetchID)
    }

    @cxx
    @implementation
    func pendingStreamDataAvailable(_ fetchIdentifier: WebCore.FetchIdentifier) {
        let key = fetchIdentifier.toUInt64()
        guard let connection = protectedIPCConnection().get(),
            let pendingState = contextConnectionStates.withState(for: swiftKey(), { $0.requestPendingStreamStates[key] })
        else { return }

        var chunks = Self.SharedBufferRefVector()
        var isFinished = false
        guard Self.takeAvailablePendingChunks(pendingState, &chunks, &isFinished) else {
            Messages.WebSWContextManagerConnection.sendForwardPendingStreamUploadError(connection, 0, fetchIdentifier)
            pendingState.clearDataAvailableHandler()
            _ = contextConnectionStates.withState(for: swiftKey()) { $0.requestPendingStreamStates.removeValue(forKey: key) }
            return
        }

        for index in 0..<chunks.size() {
            Messages.WebSWContextManagerConnection.sendForwardPendingStreamUploadData(
                connection,
                0,
                fetchIdentifier,
                IPC.SharedBufferReference(chunks[index].get())
            )
        }
        guard isFinished else { return }
        Messages.WebSWContextManagerConnection.sendForwardPendingStreamUploadEnd(connection, 0, fetchIdentifier)
        pendingState.clearDataAvailableHandler()
        _ = contextConnectionStates.withState(for: swiftKey()) { $0.requestPendingStreamStates.removeValue(forKey: key) }
    }

    func cancelPendingStreamUploadForwarding(
        connection: IPC.Connection,
        fetchIdentifier: CxxDecodedArguments.WebSWServerToContextConnection.CancelPendingStreamUploadForwardingFetchIdentifier
    ) {
        let key = IPC.takeDecoded(fetchIdentifier).toUInt64()
        let (removedState, weakFetch) = contextConnectionStates.withState(for: swiftKey()) {
            ($0.requestPendingStreamStates.removeValue(forKey: key), $0.ongoingFetches[key])
        }
        removedState?.clearDataAvailableHandler()
        weakFetch?.get()?.cancelPendingStreamUpload()
    }

    func pendingStreamUploadNeedData(
        connection: IPC.Connection,
        fetchIdentifier: CxxDecodedArguments.WebSWServerToContextConnection.PendingStreamUploadNeedDataFetchIdentifier
    ) {
        let key = IPC.takeDecoded(fetchIdentifier).toUInt64()
        guard let loader = contextConnectionStates.withState(for: swiftKey(), { $0.ongoingFetches[key] })?.get()?.loader() else {
            return
        }
        Messages.WebResourceLoader.sendServiceWorkerPendingStreamForwardingNeedData(
            loader.connectionToWebProcess().connection(),
            loader.coreIdentifier().toUInt64()
        )
    }
}
