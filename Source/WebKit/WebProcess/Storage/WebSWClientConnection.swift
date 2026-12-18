// Copyright (C) 2017-2025 Apple Inc. All rights reserved.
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

// MARK: - WebSWClientConnection state

private enum PendingOriginImportTask {
    case scheduleJob(WebCore.ServiceWorkerJobData)
    case matchRegistration(
        topOrigin: WebCore.SecurityOriginData,
        clientURL: WTF.URL,
        callback: WebCore.SWClientConnection.RegistrationCallbackArgument
    )
    case getRegistrations(
        topOrigin: WebCore.SecurityOriginData,
        clientURL: WTF.URL,
        callback: WebCore.SWClientConnection.GetRegistrationsCallbackArgument
    )
}

private struct WebSWClientConnectionState {
    var tasksPendingOriginImport: [PendingOriginImportTask] = []
    var retrieveRecordResponseBodyCallbacks: [UInt64: WebCore.SWClientConnection.RetrieveRecordResponseBodyCallbackArgument] = [:]
}

@MainActor
private let webSWClientConnectionStates = MainActorStateTable { WebSWClientConnectionState() }

// MARK: - WebSWClientConnection

@MainActor
extension WebKit.WebSWClientConnection {
    @cxx
    @implementation
    func destroyState() {
        clearState()
        webSWClientConnectionStates.remove(for: swiftKey())
    }

    private func hasRegisteredOrigin(_ origin: WebCore.SecurityOriginData) -> Bool {
        if !m_swOriginTable.get().isImported() {
            return true
        }
        return m_swOriginTable.get().contains(origin)
    }

    @cxx
    @implementation
    public override func mayHaveServiceWorkerRegisteredForOrigin(_ origin: WebCore.SecurityOriginData) -> Bool {
        hasRegisteredOrigin(origin)
    }

    @cxx
    @implementation
    func setSWOriginTableSharedMemory(_ handle: WebKit.WebSWClientConnection.SharedMemoryHandleArg) {
        m_swOriginTable.get().setSharedMemory(handle.take())
    }

    @cxx
    @implementation
    func setSWOriginTableIsImported() {
        m_swOriginTable.get().setIsImported()
        let pendingTasks = webSWClientConnectionStates.withState(for: swiftKey()) { state -> [PendingOriginImportTask] in
            let tasks = state.tasksPendingOriginImport
            state.tasksPendingOriginImport = []
            return tasks
        }

        for task in pendingTasks {
            runPendingTask(task)
        }
    }

    @cxx
    @implementation
    func connectionToServerLost() {
        setIsClosed()
        clearState()
    }

    @cxx
    @implementation
    func updateThrottleState() {
        m_isThrottleable = WebKit.WebProcess.singleton().areAllPagesThrottleable()
        WebSWServerConnectionMessages.setThrottleState(
            on: networkConnection(),
            to: 0,
            isThrottleable: m_isThrottleable
        )
    }

    @cxx
    @implementation
    override func addServiceWorkerRegistrationInServer(_ identifier: WebCore.ServiceWorkerRegistrationIdentifier) {
        // FIXME: We should send the message to network process only if this is a new registration, once we correctly handle recovery upon network process crash.
        WebKit.WebProcess.singleton().addServiceWorkerRegistration(identifier)
        WebSWServerConnectionMessages.addServiceWorkerRegistrationInServer(
            on: networkConnection(),
            to: 0,
            identifier: IPCTypes.ServiceWorkerRegistrationIdentifier(identifier)
        )
    }

    @cxx
    @implementation
    override func removeServiceWorkerRegistrationInServer(_ identifier: WebCore.ServiceWorkerRegistrationIdentifier) {
        guard WebKit.WebProcess.singleton().removeServiceWorkerRegistration(identifier) else {
            return
        }
        let connection = self
        Task { @MainActor in
            WebSWServerConnectionMessages.removeServiceWorkerRegistrationInServer(
                on: connection.networkConnection(),
                to: 0,
                identifier: IPCTypes.ServiceWorkerRegistrationIdentifier(identifier)
            )
        }
    }

    @cxx
    @implementation
    override func registerServiceWorkerInServer(_ identifier: WebCore.ServiceWorkerIdentifier) {
        guard WebKit.WebProcess.singleton().registerServiceWorker(identifier) else {
            return
        }
        WebSWServerConnectionMessages.registerServiceWorkerInServer(
            on: networkConnection(),
            to: 0,
            identifier: IPCTypes.ServiceWorkerIdentifier(identifier)
        )
    }

    @cxx
    @implementation
    override func unregisterServiceWorkerInServer(_ identifier: WebCore.ServiceWorkerIdentifier) {
        guard WebKit.WebProcess.singleton().unregisterServiceWorker(identifier) else {
            return
        }
        let connection = self
        Task { @MainActor in
            WebSWServerConnectionMessages.unregisterServiceWorkerInServer(
                on: connection.networkConnection(),
                to: 0,
                identifier: IPCTypes.ServiceWorkerIdentifier(identifier)
            )
        }
    }

    @cxx
    @implementation
    override func scheduleJobInServer(_ jobData: WebCore.ServiceWorkerJobData) {
        runOrDelayTaskForImport(.scheduleJob(jobData))
    }

    @cxx
    @implementation
    override func finishFetchingScriptInServer(
        _ jobDataIdentifier: WebCore.ServiceWorkerJobDataIdentifier,
        _ registrationKey: WebCore.ServiceWorkerRegistrationKey,
        _ result: WebCore.SWClientConnection.WorkerFetchResultArgument
    ) {
        Messages.WebSWServerConnection.sendFinishFetchingScriptInServer(
            networkConnection(),
            0,
            jobDataIdentifier,
            registrationKey,
            result.take()
        )
    }

    @cxx
    @implementation
    override func postMessageToServiceWorker(
        _ destinationIdentifier: WebCore.ServiceWorkerIdentifier,
        _ message: WebCore.MessageWithMessagePorts,
        _ sourceIdentifier: WebCore.ServiceWorkerOrClientIdentifier
    ) {
        let ports = message.transferredPorts
        for index in 0..<ports.size() {
            Self.messagePortSentToRemote(ports[index].first)
        }

        let blobURLs = Self.blobURLsForMessage(message)

        Messages.WebSWServerConnection.sendPostMessageToServiceWorker(
            networkConnection(),
            0,
            destinationIdentifier,
            message,
            sourceIdentifier,
            blobURLs
        )
    }

    @cxx
    @implementation
    func postMessageToServiceWorkerClient(
        _ destinationContextIdentifier: WebCore.ScriptExecutionContextIdentifier,
        _ message: WebKit.WebSWClientConnection.MessageWithPortsArg,
        _ source: WebCore.ServiceWorkerData,
        _ sourceOrigin: WebCore.SecurityOriginData
    ) {
        dispatchMessageToClient(
            destinationContextIdentifier,
            message,
            source,
            sourceOrigin,
            false,
            .init(consuming: .init {})
        )
    }

    @cxx
    @implementation
    func postMessageToServiceWorkerClientAndNotifyWhenDispatchedImpl(
        _ destinationContextIdentifier: WebCore.ScriptExecutionContextIdentifier,
        _ message: WebKit.WebSWClientConnection.MessageWithPortsArg,
        _ source: WebCore.ServiceWorkerData,
        _ sourceOrigin: WebCore.SecurityOriginData,
        _ completionHandler: WebKit.VoidCallbackArgument
    ) {
        dispatchMessageToClient(destinationContextIdentifier, message, source, sourceOrigin, true, completionHandler)
    }

    @cxx
    @implementation
    override func registerServiceWorkerClient(
        _ clientOrigin: WebCore.ClientOrigin,
        _ data: WebCore.ServiceWorkerClientData,
        _ controllingIdentifier: WebCore.OptionalServiceWorkerRegistrationIdentifier,
        _ userAgent: WTF.String
    ) {
        Messages.WebSWServerConnection.sendRegisterServiceWorkerClient(
            networkConnection(),
            0,
            clientOrigin,
            data,
            controllingIdentifier,
            userAgent
        )
    }

    @cxx
    @implementation
    override func unregisterServiceWorkerClient(_ contextIdentifier: WebCore.ScriptExecutionContextIdentifier) {
        Messages.WebSWServerConnection.sendUnregisterServiceWorkerClient(
            networkConnection(),
            0,
            contextIdentifier
        )
    }

    @cxx
    @implementation
    override func didResolveRegistrationPromise(_ key: WebCore.ServiceWorkerRegistrationKey) {
        Messages.WebSWServerConnection.sendDidResolveRegistrationPromise(networkConnection(), 0, key)
    }

    @cxx
    @implementation
    override func matchRegistration(
        _ topOrigin: WebCore.SecurityOriginData,
        _ clientURL: WTF.URL,
        _ callback: WebCore.SWClientConnection.RegistrationCallbackArgument
    ) {
        assert(WTF.isMainRunLoop())

        if !hasRegisteredOrigin(topOrigin) {
            var handler = callback.take()
            handler(consuming: .init())
            return
        }

        runOrDelayTaskForImport(.matchRegistration(topOrigin: topOrigin, clientURL: clientURL, callback: callback))
    }

    @cxx
    @implementation
    override func getRegistrations(
        _ topOrigin: WebCore.SecurityOriginData,
        _ clientURL: WTF.URL,
        _ callback: WebCore.SWClientConnection.GetRegistrationsCallbackArgument
    ) {
        assert(WTF.isMainRunLoop())

        if !hasRegisteredOrigin(topOrigin) {
            var handler = callback.take()
            handler(consuming: .init())
            return
        }

        runOrDelayTaskForImport(.getRegistrations(topOrigin: topOrigin, clientURL: clientURL, callback: callback))
    }

    @cxx
    @implementation
    func setServiceWorkerClientIsControlledImpl(
        _ identifier: WebCore.ScriptExecutionContextIdentifier,
        _ data: WebCore.ServiceWorkerRegistrationData,
        _ completionHandler: WebKit.BoolCallbackArgument
    ) {
        if let loader = WebCore.DocumentLoader.fromScriptExecutionContextIdentifier(identifier) {
            Self.completeBool(completionHandler, loader.setControllingServiceWorkerRegistration(consuming: data))
            return
        }

        if let manager = WebCore.WorkerScriptLoader.serviceWorkerDataManagerFromIdentifier(identifier).get(),
            let activeWorker = data.activeWorker.value
        {
            manager.setData(consuming: activeWorker)
            Self.completeBool(completionHandler, true)
            return
        }

        Self.completeBool(completionHandler, false)
    }

    @cxx
    @implementation
    override func whenRegistrationReady(
        _ topOrigin: WebCore.SecurityOriginData,
        _ clientURL: WTF.URL,
        _ callback: WebCore.SWClientConnection.WhenRegistrationReadyCallbackArgument
    ) {
        let cbBox = NonCopyableBox(consuming: callback.take())
        _ = Messages.WebSWServerConnection.sendWithAsyncReplyWhenRegistrationReady(
            networkConnection(),
            0,
            topOrigin,
            clientURL,
            .init { result in
                if let data = result.value {
                    let handler = cbBox.take()
                    handler(consuming: data)
                }
            }
        )
    }

    @cxx
    @implementation
    override func whenServiceWorkerIsTerminatedForTesting(
        _ identifier: WebCore.ServiceWorkerIdentifier,
        _ callback: WebCore.VoidCompletionHandlerArgument
    ) {
        _ = Messages.WebSWServerConnection.sendWithAsyncReplyWhenServiceWorkerIsTerminatedForTesting(
            networkConnection(),
            0,
            identifier,
            callback.take()
        )
    }

    @cxx
    @implementation
    override func storeRegistrationsOnDiskForTesting(_ callback: WebCore.VoidCompletionHandlerArgument) {
        _ = Messages.WebSWServerConnection.sendWithAsyncReplyStoreRegistrationsOnDisk(
            networkConnection(),
            0,
            callback.take()
        )
    }

    @cxx
    @implementation
    func terminateWorkerForTesting(
        _ identifier: WebCore.ServiceWorkerIdentifier,
        _ callback: WebCore.VoidCompletionHandlerArgument
    ) {
        _ = Messages.WebSWServerConnection.sendWithAsyncReplyTerminateWorkerFromClient(
            networkConnection(),
            0,
            identifier,
            callback.take()
        )
    }

    @cxx
    @implementation
    override func scheduleUnregisterJobInServer(
        _ registrationIdentifier: WebCore.ServiceWorkerRegistrationIdentifier,
        _ documentIdentifier: WebCore.ServiceWorkerOrClientIdentifier,
        _ callback: WebCore.SWClientConnection.ExceptionOrBoolCallbackArgument
    ) {
        _ = Messages.WebSWServerConnection.sendWithExceptionOrReplyScheduleUnregisterJobInServer(
            networkConnection(),
            0,
            WebCore.ServiceWorkerJobIdentifier.generate(),
            registrationIdentifier,
            documentIdentifier,
            callback.take()
        )
    }

    @cxx
    @implementation
    override func subscribeToPushService(
        _ registrationIdentifier: WebCore.ServiceWorkerRegistrationIdentifier,
        _ applicationServerKey: WebCore.ServiceWorkerByteVector,
        _ callback: WebCore.SWClientConnection.SubscribeToPushServiceCallbackArgument
    ) {
        _ = Messages.WebSWServerConnection.sendWithExceptionOrReplySubscribeToPushService(
            networkConnection(),
            0,
            registrationIdentifier,
            applicationServerKey,
            callback.take()
        )
    }

    @cxx
    @implementation
    override func unsubscribeFromPushService(
        _ registrationIdentifier: WebCore.ServiceWorkerRegistrationIdentifier,
        _ subscriptionIdentifier: WebCore.PushSubscriptionIdentifier,
        _ callback: WebCore.SWClientConnection.ExceptionOrBoolCallbackArgument
    ) {
        _ = Messages.WebSWServerConnection.sendWithExceptionOrReplyUnsubscribeFromPushService(
            networkConnection(),
            0,
            registrationIdentifier,
            subscriptionIdentifier,
            callback.take()
        )
    }

    @cxx
    @implementation
    override func getPushSubscription(
        _ registrationIdentifier: WebCore.ServiceWorkerRegistrationIdentifier,
        _ callback: WebCore.SWClientConnection.GetPushSubscriptionCallbackArgument
    ) {
        _ = Messages.WebSWServerConnection.sendWithExceptionOrReplyGetPushSubscription(
            networkConnection(),
            0,
            registrationIdentifier,
            callback.take()
        )
    }

    @cxx
    @implementation
    override func enableNavigationPreload(
        _ registrationIdentifier: WebCore.ServiceWorkerRegistrationIdentifier,
        _ callback: WebCore.SWClientConnection.ExceptionOrVoidCallbackArgument
    ) {
        _ = Messages.WebSWServerConnection.sendWithExceptionOrReplyEnableNavigationPreload(
            networkConnection(),
            0,
            registrationIdentifier,
            callback.take()
        )
    }

    @cxx
    @implementation
    override func disableNavigationPreload(
        _ registrationIdentifier: WebCore.ServiceWorkerRegistrationIdentifier,
        _ callback: WebCore.SWClientConnection.ExceptionOrVoidCallbackArgument
    ) {
        _ = Messages.WebSWServerConnection.sendWithExceptionOrReplyDisableNavigationPreload(
            networkConnection(),
            0,
            registrationIdentifier,
            callback.take()
        )
    }

    @cxx
    @implementation
    override func setNavigationPreloadHeaderValue(
        _ registrationIdentifier: WebCore.ServiceWorkerRegistrationIdentifier,
        _ headerValue: WTF.String,
        _ callback: WebCore.SWClientConnection.ExceptionOrVoidCallbackArgument
    ) {
        _ = Messages.WebSWServerConnection.sendWithExceptionOrReplySetNavigationPreloadHeaderValue(
            networkConnection(),
            0,
            registrationIdentifier,
            headerValue,
            callback.take()
        )
    }

    @cxx
    @implementation
    override func getNavigationPreloadState(
        _ registrationIdentifier: WebCore.ServiceWorkerRegistrationIdentifier,
        _ callback: WebCore.SWClientConnection.ExceptionOrNavigationPreloadStateCallbackArgument
    ) {
        _ = Messages.WebSWServerConnection.sendWithExceptionOrReplyGetNavigationPreloadState(
            networkConnection(),
            0,
            registrationIdentifier,
            callback.take()
        )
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
        _ = Messages.WebSWServerConnection.sendWithExceptionOrReplyStartBackgroundFetch(
            networkConnection(),
            0,
            registrationIdentifier,
            backgroundFetchIdentifier,
            requests,
            options,
            callback.take()
        )
    }

    @cxx
    @implementation
    override func backgroundFetchInformation(
        _ registrationIdentifier: WebCore.ServiceWorkerRegistrationIdentifier,
        _ backgroundFetchIdentifier: WTF.String,
        _ callback: WebCore.SWClientConnection.ExceptionOrBackgroundFetchInformationCallbackArgument
    ) {
        _ = Messages.WebSWServerConnection.sendWithExceptionOrReplyBackgroundFetchInformation(
            networkConnection(),
            0,
            registrationIdentifier,
            backgroundFetchIdentifier,
            callback.take()
        )
    }

    @cxx
    @implementation
    override func backgroundFetchIdentifiers(
        _ registrationIdentifier: WebCore.ServiceWorkerRegistrationIdentifier,
        _ callback: WebCore.SWClientConnection.BackgroundFetchIdentifiersCallbackArgument
    ) {
        _ = Messages.WebSWServerConnection.sendWithAsyncReplyBackgroundFetchIdentifiers(
            networkConnection(),
            0,
            registrationIdentifier,
            callback.take()
        )
    }

    @cxx
    @implementation
    override func abortBackgroundFetch(
        _ registrationIdentifier: WebCore.ServiceWorkerRegistrationIdentifier,
        _ backgroundFetchIdentifier: WTF.String,
        _ callback: WebCore.SWClientConnection.AbortBackgroundFetchCallbackArgument
    ) {
        _ = Messages.WebSWServerConnection.sendWithAsyncReplyAbortBackgroundFetch(
            networkConnection(),
            0,
            registrationIdentifier,
            backgroundFetchIdentifier,
            callback.take()
        )
    }

    @cxx
    @implementation
    override func matchBackgroundFetch(
        _ registrationIdentifier: WebCore.ServiceWorkerRegistrationIdentifier,
        _ backgroundFetchIdentifier: WTF.String,
        _ options: WebCore.RetrieveRecordsOptions,
        _ callback: WebCore.SWClientConnection.MatchBackgroundFetchCallbackArgument
    ) {
        _ = Messages.WebSWServerConnection.sendWithAsyncReplyMatchBackgroundFetch(
            networkConnection(),
            0,
            registrationIdentifier,
            backgroundFetchIdentifier,
            options,
            callback.take()
        )
    }

    @cxx
    @implementation
    override func retrieveRecordResponse(
        _ recordIdentifier: WebCore.BackgroundFetchRecordIdentifier,
        _ callback: WebCore.SWClientConnection.RetrieveRecordResponseCallbackArgument
    ) {
        _ = Messages.WebSWServerConnection.sendWithExceptionOrReplyRetrieveRecordResponse(
            networkConnection(),
            0,
            recordIdentifier,
            callback.take()
        )
    }

    @cxx
    @implementation
    override func addCookieChangeSubscriptions(
        _ registrationIdentifier: WebCore.ServiceWorkerRegistrationIdentifier,
        _ subscriptions: WebCore.SWClientConnection.CookieChangeSubscriptionVector,
        _ callback: WebCore.SWClientConnection.ExceptionOrVoidCallbackArgument
    ) {
        _ = Messages.WebSWServerConnection.sendWithExceptionOrReplyAddCookieChangeSubscriptions(
            networkConnection(),
            0,
            registrationIdentifier,
            subscriptions,
            callback.take()
        )
    }

    @cxx
    @implementation
    override func removeCookieChangeSubscriptions(
        _ registrationIdentifier: WebCore.ServiceWorkerRegistrationIdentifier,
        _ subscriptions: WebCore.SWClientConnection.CookieChangeSubscriptionVector,
        _ callback: WebCore.SWClientConnection.ExceptionOrVoidCallbackArgument
    ) {
        _ = Messages.WebSWServerConnection.sendWithExceptionOrReplyRemoveCookieChangeSubscriptions(
            networkConnection(),
            0,
            registrationIdentifier,
            subscriptions,
            callback.take()
        )
    }

    @cxx
    @implementation
    override func cookieChangeSubscriptions(
        _ registrationIdentifier: WebCore.ServiceWorkerRegistrationIdentifier,
        _ callback: WebCore.SWClientConnection.ExceptionOrCookieChangeSubscriptionsCallbackArgument
    ) {
        _ = Messages.WebSWServerConnection.sendWithExceptionOrReplyCookieChangeSubscriptions(
            networkConnection(),
            0,
            registrationIdentifier,
            callback.take()
        )
    }

    @cxx
    @implementation
    override func getPushPermissionState(
        _ registrationIdentifier: WebCore.ServiceWorkerRegistrationIdentifier,
        _ completionHandler: WebCore.SWClientConnection.GetPushPermissionStateCallbackArgument
    ) {
        _ = Messages.WebSWServerConnection.sendWithAsyncReplyGetPushPermissionState(
            networkConnection(),
            0,
            registrationIdentifier,
            .init { result in
                var fn = completionHandler.take()
                fn.callAsFunction(consuming: Self.toPushPermissionStateResult(result))
            }
        )
    }

    #if ENABLE_NOTIFICATION_EVENT
    @cxx
    @implementation
    override func getNotifications(
        _ registrationURL: WTF.URL,
        _ tag: WTF.String,
        _ callback: WebCore.SWClientConnection.GetNotificationsCallbackArgument
    ) {
        #if ENABLE_WEB_PUSH_NOTIFICATIONS
        if WebCore.DeprecatedGlobalSettings.builtInNotificationsEnabled() {
            _ = Messages.WebSWServerConnection.sendWithExceptionOrReplyGetNotifications(
                networkConnection(),
                0,
                registrationURL,
                tag,
                callback.take()
            )
            return
        }
        #endif

        if let parentConnection = WebKit.WebProcess.singleton().parentProcessConnection() {
            Self.sendGetNotificationsParentAsync(parentConnection, registrationURL, tag, callback)
        }
    }
    #endif

    @cxx
    @implementation
    override func retrieveRecordResponseBody(
        _ recordIdentifier: WebCore.BackgroundFetchRecordIdentifier,
        _ callback: WebCore.SWClientConnection.RetrieveRecordResponseBodyCallbackArgument
    ) {
        let identifier = WebKit.RetrieveRecordResponseBodyCallbackIdentifier.generate()
        webSWClientConnectionStates.withState(for: swiftKey()) { state in
            state.retrieveRecordResponseBodyCallbacks[identifier.toUInt64()] = callback
        }
        Messages.WebSWServerConnection.sendRetrieveRecordResponseBody(
            networkConnection(),
            0,
            recordIdentifier,
            identifier
        )
    }

    @cxx
    @implementation
    func notifyRecordResponseBodyChunk(
        _ identifier: WebKit.RetrieveRecordResponseBodyCallbackIdentifier,
        _ data: IPC.SharedBufferReference
    ) {
        let callback = webSWClientConnectionStates.withState(for: swiftKey()) { state in
            state.retrieveRecordResponseBodyCallbacks.removeValue(forKey: identifier.toUInt64())
        }
        guard let callback else {
            return
        }

        let buffer = data.unsafeBuffer().get()
        let isDone = buffer == nil
        let fn = callback.take()
        fn.callAsFunction(consuming: WebCore.SWClientConnection.makeExpectedResponseBody(buffer))
        if !isDone {
            callback.restore(consuming: fn)
            webSWClientConnectionStates.withState(for: swiftKey()) { state in
                state.retrieveRecordResponseBodyCallbacks[identifier.toUInt64()] = callback
            }
        }
    }

    @cxx
    @implementation
    func notifyRecordResponseBodyEnd(
        _ identifier: WebKit.RetrieveRecordResponseBodyCallbackIdentifier,
        _ error: WebCore.ResourceError
    ) {
        let callback = webSWClientConnectionStates.withState(for: swiftKey()) { state in
            state.retrieveRecordResponseBodyCallbacks.removeValue(forKey: identifier.toUInt64())
        }
        guard let callback else {
            return
        }
        let fn = callback.take()
        fn.callAsFunction(consuming: WTF.makeUnexpected(error))
    }

    @cxx
    @implementation
    func focusServiceWorkerClientImpl(
        _ clientIdentifier: WebCore.ScriptExecutionContextIdentifier,
        _ callback: WebCore.FindClientCallbackArgument
    ) {
        guard let page = Self.page(for: clientIdentifier),
            let webPage = WebKit.WebPage.fromCorePage(page),
            let parentConnection = WebKit.WebProcess.singleton().parentProcessConnection()
        else {
            Self.completeFocus(callback, .init())
            return
        }

        Self.sendFocusFromServiceWorkerAsync(
            parentConnection,
            webPage.identifier().toUInt64(),
            consuming: WTF.VoidCompletionHandler {
                Self.performFocusSteps(for: clientIdentifier, callback: callback)
            }
        )
    }

    // MARK: Private helpers

    private static func completeBool(_ callback: WebKit.BoolCallbackArgument, _ value: Bool) {
        var handler = callback.take()
        handler(value)
    }

    private static func completeFocus(
        _ callback: WebCore.FindClientCallbackArgument,
        _ data: WebCore.OptionalServiceWorkerClientData
    ) {
        var handler = callback.take()
        handler(consuming: data)
    }

    private func runOrDelayTaskForImport(_ task: PendingOriginImportTask) {
        if m_swOriginTable.get().isImported() {
            runPendingTask(task)
            return
        }
        webSWClientConnectionStates.withState(for: swiftKey()) { state in
            state.tasksPendingOriginImport.append(task)
        }
    }

    private func runPendingTask(_ task: PendingOriginImportTask) {
        switch task {
        case .scheduleJob(let jobData):
            Messages.WebSWServerConnection.sendScheduleJobInServer(networkConnection(), 0, jobData)
        case .matchRegistration(let topOrigin, let clientURL, let callback):
            _ = Messages.WebSWServerConnection.sendWithAsyncReplyMatchRegistration(
                networkConnection(),
                0,
                topOrigin,
                clientURL,
                callback.take()
            )
        case .getRegistrations(let topOrigin, let clientURL, let callback):
            _ = Messages.WebSWServerConnection.sendWithAsyncReplyGetRegistrations(
                networkConnection(),
                0,
                topOrigin,
                clientURL,
                callback.take()
            )
        }
    }

    private func clearState() {
        clearPendingJobs()

        let (callbacks, pendingTasks) = webSWClientConnectionStates.withState(
            for: swiftKey()
        ) { state -> ([WebCore.SWClientConnection.RetrieveRecordResponseBodyCallbackArgument], [PendingOriginImportTask]) in
            let callbacks = Array(state.retrieveRecordResponseBodyCallbacks.values)
            state.retrieveRecordResponseBodyCallbacks = [:]
            let tasks = state.tasksPendingOriginImport
            state.tasksPendingOriginImport = []
            return (callbacks, tasks)
        }

        let lostError = WebCore.ResourceError(
            WTF.String(WebCore.errorDomainWebKitInternal),
            0,
            WTF.URL(),
            WTF.String("Connection to network process lost")
        )
        for callback in callbacks {
            Self.invokeRecordBodyError(callback, lostError)
        }

        // Resolve pending JS-visible promises with their default values.
        for task in pendingTasks {
            switch task {
            case .scheduleJob:
                break
            case .matchRegistration(_, _, let callback):
                var handler = callback.take()
                handler(consuming: .init())
            case .getRegistrations(_, _, let callback):
                var handler = callback.take()
                handler(consuming: .init())
            }
        }
    }

    private static func page(for clientIdentifier: WebCore.ScriptExecutionContextIdentifier) -> WebCore.Page? {
        if let document = Self.documentForIdentifier(clientIdentifier) {
            return document.page()
        }
        guard let loader = WebCore.DocumentLoader.fromScriptExecutionContextIdentifier(clientIdentifier) else {
            return nil
        }
        return Self.pageForDocumentLoader(loader)
    }

    private static func performFocusSteps(
        for clientIdentifier: WebCore.ScriptExecutionContextIdentifier,
        callback: WebCore.FindClientCallbackArgument
    ) {
        if let document = Self.documentForIdentifier(clientIdentifier) {
            Self.queueFocusTask(document, callback)
            return
        }

        guard let loader = WebCore.DocumentLoader.fromScriptExecutionContextIdentifier(clientIdentifier) else {
            Self.completeFocus(callback, .init())
            return
        }
        loader.whenDocumentIsCreated(
            consuming: .init { doc in
                guard let doc else {
                    var fn = callback.take()
                    fn.callAsFunction(consuming: .init())
                    return
                }
                Self.queueFocusTask(doc, callback)
            }
        )
    }
}

// MARK: - WebServiceWorkerFetchTaskClient state

private final class SharedBufferBuilderBox {
    var builder = WebCore.SharedBufferBuilder()
}

private enum FetchTaskResponseKind: Int {
    case none = 0
    case sharedBuffer = 1
    case formData = 2
    case error = 3
}

private struct WebServiceWorkerFetchTaskClientState {
    var connection: IPC.Connection?
    let serverConnectionIdentifier: WebCore.SWServerConnectionIdentifier
    let serviceWorkerIdentifier: WebCore.ServiceWorkerIdentifier
    let fetchIdentifier: WebCore.FetchIdentifier
    let needsContinueDidReceiveResponseMessage: Bool
    var waitingForContinueDidReceiveResponseMessage = false
    var responseKind: FetchTaskResponseKind = .none
    var sharedBuffer: SharedBufferBuilderBox?
    var didFinish = false
    var isDownload = false
    var didSendResponse = false
}

private let fetchTaskClientStates = StateTable<WebServiceWorkerFetchTaskClientState>()

// MARK: - WebServiceWorkerFetchTaskClient

extension WebKit.WebServiceWorkerFetchTaskClient {
    @cxx
    @implementation
    func initializeState(
        _ connection: IPC.Connection,
        _ serviceWorkerIdentifier: WebCore.ServiceWorkerIdentifier,
        _ serverConnectionIdentifier: WebCore.SWServerConnectionIdentifier,
        _ fetchIdentifier: WebCore.FetchIdentifier,
        _ needsContinueDidReceiveResponseMessage: Bool
    ) {
        fetchTaskClientStates.insert(for: swiftKey()) {
            WebServiceWorkerFetchTaskClientState(
                connection: connection,
                serverConnectionIdentifier: serverConnectionIdentifier,
                serviceWorkerIdentifier: serviceWorkerIdentifier,
                fetchIdentifier: fetchIdentifier,
                needsContinueDidReceiveResponseMessage: needsContinueDidReceiveResponseMessage
            )
        }
    }

    @cxx
    @implementation
    func destroyState() {
        fetchTaskClientStates.remove(for: swiftKey())
    }

    @cxx
    @implementation
    override func didReceiveRedirection(_ response: WebCore.ResourceResponse) {
        fetchTaskClientStates.withState(for: swiftKey()) { state in
            guard let connection = state.connection else {
                return
            }
            state.didSendResponse = true
            Self.cleanup(&state)
            Messages.ServiceWorkerFetchTask.sendDidReceiveRedirectResponse(
                connection,
                state.fetchIdentifier.toUInt64(),
                response
            )
        }
    }

    @cxx
    @implementation
    override func didReceiveResponse(_ response: WebCore.ResourceResponse, _ firstResponseURL: WTF.URL) {
        fetchTaskClientStates.withState(for: swiftKey()) { state in
            guard let connection = state.connection else {
                return
            }
            state.didSendResponse = true
            if state.needsContinueDidReceiveResponseMessage {
                state.waitingForContinueDidReceiveResponseMessage = true
            }
            Messages.ServiceWorkerFetchTask.sendDidReceiveResponse(
                connection,
                state.fetchIdentifier.toUInt64(),
                response,
                firstResponseURL,
                state.needsContinueDidReceiveResponseMessage
            )
        }
    }

    @cxx
    @implementation
    override func didReceiveData(_ buffer: borrowing WebCore.SharedBuffer) {
        fetchTaskClientStates.withState(for: swiftKey()) { state in
            Self.didReceiveDataInternal(&state, buffer)
        }
    }

    @cxx
    @implementation
    override func didReceiveFormDataAndFinish(_ formData: WebCore.FormData) {
        if let sharedBuffer = formData.asSharedBuffer().get() {
            fetchTaskClientStates.withState(for: swiftKey()) { state in
                Self.didReceiveDataInternal(&state, sharedBuffer)
            }
            didFinishInternal(WebCore.NetworkLoadMetrics())
            return
        }
        let blobURL = formData.asBlobURL()
        let action = fetchTaskClientStates.withState(for: swiftKey()) { state -> FormDataAction in
            guard let connection = state.connection else {
                return .none
            }
            if state.waitingForContinueDidReceiveResponseMessage {
                state.responseKind = .formData
                return .storePendingFormData
            }
            if blobURL.isNull() {
                Self.sendDidReceiveFormData(
                    connection,
                    isDownload: state.isDownload,
                    fetchID: state.fetchIdentifier.toUInt64(),
                    formData: formData
                )
                return .none
            }
            return .startBlobLoad(state.serviceWorkerIdentifier)
        }
        switch action {
        case .none:
            break
        case .storePendingFormData:
            m_pendingFormData = .init(formData.isolatedCopy().get())
        case .startBlobLoad(let serviceWorkerIdentifier):
            startBlobLoadOnMainRunLoop(serviceWorkerIdentifier: serviceWorkerIdentifier, blobURL: blobURL)
        }
    }

    @cxx
    @implementation
    func didReceiveBlobChunk(_ buffer: borrowing WebCore.SharedBuffer) {
        fetchTaskClientStates.withState(for: swiftKey()) { state in
            guard let connection = state.connection else {
                return
            }
            let reference = IPC.SharedBufferReference(buffer)
            if state.isDownload {
                Messages.ServiceWorkerDownloadTask.sendDidReceiveData(
                    connection,
                    state.fetchIdentifier.toUInt64(),
                    reference
                )
            } else {
                Messages.ServiceWorkerFetchTask.sendDidReceiveData(
                    connection,
                    state.fetchIdentifier.toUInt64(),
                    reference
                )
            }
        }
    }

    @cxx
    @implementation
    func didFinishBlobLoading() {
        didFinishInternal(WebCore.NetworkLoadMetrics())
        setBlobLoader(nil)
    }

    @cxx
    @implementation
    override func didFail(_ error: WebCore.ResourceError) {
        didFailInternal(error)
    }

    @cxx
    @implementation
    override func didFinish(_ metrics: WebCore.NetworkLoadMetrics) {
        didFinishInternal(metrics)
    }

    @cxx
    @implementation
    override func didNotHandle() {
        fetchTaskClientStates.withState(for: swiftKey()) { state in
            Self.didNotHandleInternal(&state)
        }
    }

    @cxx
    @implementation
    override func doCancel() {
        assert(!WTF.isMainRunLoop())

        fetchTaskClientStates.withState(for: swiftKey()) { state in
            state.connection = nil
        }
        invokeCancelledCallbackIfNeeded()
    }

    @cxx
    @implementation
    func convertFetchToDownload() {
        fetchTaskClientStates.withState(for: swiftKey()) { state in
            state.isDownload = true
        }
        continueDidReceiveResponse()
    }

    @cxx
    @implementation
    override func setCancelledCallback(_ callback: WebKit.WebServiceWorkerFetchTaskClient.CancelledCallbackArgument) {
        setCancelledCallbackImpl(callback)
    }

    @cxx
    @implementation
    override func usePreload() {
        fetchTaskClientStates.withState(for: swiftKey()) { state in
            guard let connection = state.connection else {
                return
            }
            WebKit.WebSWClientConnection.ServiceWorkerFetchTaskMessages.usePreload(
                on: connection,
                to: state.fetchIdentifier.toUInt64()
            )
            Self.cleanup(&state)
        }
    }

    @cxx
    @implementation
    func continueDidReceiveResponse() {
        let blobServiceWorkerID = fetchTaskClientStates.withState(for: swiftKey()) { state -> WebCore.ServiceWorkerIdentifier? in
            let hasConnection = state.connection != nil ? 1 : 0
            let didFinish = state.didFinish ? 1 : 0
            let responseType = state.responseKind.rawValue
            WebKit.LogChannel.ServiceWorker().releaseLog
                .log(
                    "ServiceWorkerFrameLoaderClient::continueDidReceiveResponse, has connection \(hasConnection), didFinish \(didFinish), response type \(responseType)"
                )

            guard let connection = state.connection else {
                return nil
            }

            state.waitingForContinueDidReceiveResponseMessage = false
            let responseKind = state.responseKind
            state.responseKind = .none
            let isDownload = state.isDownload
            let fetchID = state.fetchIdentifier.toUInt64()

            switch responseKind {
            case .none:
                if state.didFinish {
                    Self.cleanup(&state)
                    let metrics = m_pendingMetrics
                    m_pendingMetrics = WebCore.NetworkLoadMetrics()
                    Self.sendDidFinish(connection, isDownload: isDownload, fetchID: fetchID, metrics: metrics)
                }
                return nil
            case .sharedBuffer:
                if let box = state.sharedBuffer {
                    state.sharedBuffer = nil
                    Self.didReceiveDataInternal(&state, box.builder.copyBuffer().get().makeContiguous().get())
                }
                if state.didFinish {
                    Self.cleanup(&state)
                    let metrics = m_pendingMetrics
                    m_pendingMetrics = WebCore.NetworkLoadMetrics()
                    Self.sendDidFinish(connection, isDownload: isDownload, fetchID: fetchID, metrics: metrics)
                }
                return nil
            case .formData:
                let formData = m_pendingFormData.get()
                m_pendingFormData = .init()
                if let formData {
                    if let sharedBuffer = formData.asSharedBuffer().get() {
                        Self.didReceiveDataInternal(&state, sharedBuffer)
                        Self.cleanup(&state)
                        Self.sendDidFinish(connection, isDownload: isDownload, fetchID: fetchID, metrics: WebCore.NetworkLoadMetrics())
                        return nil
                    }
                    let blobURL = formData.asBlobURL()
                    if blobURL.isNull() {
                        Self.sendDidReceiveFormData(connection, isDownload: isDownload, fetchID: fetchID, formData: formData)
                        return nil
                    }
                    m_pendingBlobURL = blobURL.isolatedCopy()
                    return state.serviceWorkerIdentifier
                }
                return nil
            case .error:
                Self.cleanup(&state)
                let error = m_pendingError.value ?? WebCore.ResourceError()
                m_pendingError = .init()
                Self.sendDidFail(connection, isDownload: isDownload, fetchID: fetchID, error: error)
                return nil
            }
        }

        if let serviceWorkerIdentifier = blobServiceWorkerID {
            let blobURL = m_pendingBlobURL
            m_pendingBlobURL = WTF.URL()
            startBlobLoadOnMainRunLoop(serviceWorkerIdentifier: serviceWorkerIdentifier, blobURL: blobURL)
        }
    }

    @cxx
    @implementation
    override func contextIsStopping() {
        fetchTaskClientStates.withState(for: swiftKey()) { state in
            guard let connection = state.connection else {
                return
            }

            if !state.didSendResponse {
                Self.didNotHandleInternal(&state)
                return
            }

            if state.didFinish {
                assert(state.needsContinueDidReceiveResponseMessage)
                return
            }

            WebKit.WebSWClientConnection.ServiceWorkerFetchTaskMessages.workerClosed(
                on: connection,
                to: state.fetchIdentifier.toUInt64()
            )
            Self.cleanup(&state)
        }
    }

    // MARK: Private state helpers

    private func didFailInternal(_ error: WebCore.ResourceError) {
        let needsPendingError = fetchTaskClientStates.withState(for: swiftKey()) { state -> Bool in
            guard let connection = state.connection else {
                return false
            }
            if state.waitingForContinueDidReceiveResponseMessage {
                let fetchID = state.fetchIdentifier.toUInt64()
                WebKit.LogChannel.ServiceWorker().releaseLog
                    .log(
                        "ServiceWorkerFrameLoaderClient::didFail while waiting, fetch identifier \(fetchID)"
                    )
                state.responseKind = .error
                return true
            }
            let isDownload = state.isDownload
            let fetchID = state.fetchIdentifier.toUInt64()
            Self.cleanup(&state)
            Self.sendDidFail(connection, isDownload: isDownload, fetchID: fetchID, error: error)
            return false
        }
        if needsPendingError {
            m_pendingError = .init(error.isolatedCopy())
        }
    }

    private func didFinishInternal(_ metrics: WebCore.NetworkLoadMetrics) {
        let needsPendingMetrics = fetchTaskClientStates.withState(for: swiftKey()) { state -> Bool in
            guard let connection = state.connection else {
                return false
            }
            if state.waitingForContinueDidReceiveResponseMessage {
                let fetchID = state.fetchIdentifier.toUInt64()
                WebKit.LogChannel.ServiceWorker().releaseLog
                    .log(
                        "ServiceWorkerFrameLoaderClient::didFinish while waiting, fetch identifier \(fetchID)"
                    )
                state.didFinish = true
                return true
            }
            let isDownload = state.isDownload
            let fetchID = state.fetchIdentifier.toUInt64()
            Self.cleanup(&state)
            Self.sendDidFinish(connection, isDownload: isDownload, fetchID: fetchID, metrics: metrics)
            return false
        }
        if needsPendingMetrics {
            m_pendingMetrics = metrics.isolatedCopy()
        }
    }

    private func startBlobLoadOnMainRunLoop(
        serviceWorkerIdentifier: WebCore.ServiceWorkerIdentifier,
        blobURL: WTF.URL
    ) {
        let client = self
        let isolatedURL = blobURL.isolatedCopy()
        WebKit.callOnMainRunLoopHandler(
            consuming: .init {
                guard
                    let serviceWorkerThreadProxy = WebCore.SWContextManager.singleton()
                        .serviceWorkerThreadProxy(serviceWorkerIdentifier)
                else {
                    client.didFailInternal(
                        WebCore.ResourceError(WTF.String(WebCore.errorDomainWebKitInternal), 0, isolatedURL, WTF.String())
                    )
                    return
                }

                let blobLoader = WebKit.WebServiceWorkerFetchTaskClient.BlobLoader.create(client).get()
                client.setBlobLoader(blobLoader)

                guard let loader = blobLoader.startLoading(serviceWorkerThreadProxy, isolatedURL).get() else {
                    client.setBlobLoader(nil)
                    client.didFailInternal(
                        WebCore.ResourceError(WTF.String(WebCore.errorDomainWebKitInternal), 0, isolatedURL, WTF.String())
                    )
                    return
                }

                blobLoader.loader = .init(loader)
            }
        )
    }

    private static func didReceiveDataInternal(
        _ state: inout WebServiceWorkerFetchTaskClientState,
        _ buffer: borrowing WebCore.SharedBuffer
    ) {
        guard let connection = state.connection else {
            return
        }

        if state.waitingForContinueDidReceiveResponseMessage {
            if state.responseKind == .sharedBuffer, let box = state.sharedBuffer {
                box.builder.append(buffer)
            } else {
                let box = SharedBufferBuilderBox()
                box.builder.append(buffer)
                state.sharedBuffer = box
                state.responseKind = .sharedBuffer
            }
            return
        }

        let reference = IPC.SharedBufferReference(buffer)
        if state.isDownload {
            Messages.ServiceWorkerDownloadTask.sendDidReceiveData(
                connection,
                state.fetchIdentifier.toUInt64(),
                reference
            )
        } else {
            Messages.ServiceWorkerFetchTask.sendDidReceiveData(
                connection,
                state.fetchIdentifier.toUInt64(),
                reference
            )
        }
    }

    private enum FormDataAction {
        case none
        case storePendingFormData
        case startBlobLoad(WebCore.ServiceWorkerIdentifier)
    }

    private static func sendDidReceiveFormData(
        _ connection: IPC.Connection,
        isDownload: Bool,
        fetchID: UInt64,
        formData: WebCore.FormData
    ) {
        let reference = IPC.FormDataReference(consuming: .init(formData))
        if isDownload {
            Messages.ServiceWorkerDownloadTask.sendDidReceiveFormData(
                connection,
                fetchID,
                reference
            )
        } else {
            Messages.ServiceWorkerFetchTask.sendDidReceiveFormData(
                connection,
                fetchID,
                reference
            )
        }
    }

    private static func sendDidFail(
        _ connection: IPC.Connection,
        isDownload: Bool,
        fetchID: UInt64,
        error: WebCore.ResourceError
    ) {
        if isDownload {
            Messages.ServiceWorkerDownloadTask.sendDidFail(
                connection,
                fetchID,
                error
            )
        } else {
            Messages.ServiceWorkerFetchTask.sendDidFail(
                connection,
                fetchID,
                error
            )
        }
    }

    private static func sendDidFinish(
        _ connection: IPC.Connection,
        isDownload: Bool,
        fetchID: UInt64,
        metrics: WebCore.NetworkLoadMetrics
    ) {
        if isDownload {
            Messages.ServiceWorkerDownloadTask.sendDidFinish(
                connection,
                fetchID
            )
        } else {
            Messages.ServiceWorkerFetchTask.sendDidFinish(
                connection,
                fetchID,
                metrics
            )
        }
    }

    private static func didNotHandleInternal(_ state: inout WebServiceWorkerFetchTaskClientState) {
        guard let connection = state.connection else {
            return
        }

        WebKit.WebSWClientConnection.ServiceWorkerFetchTaskMessages.didNotHandle(
            on: connection,
            to: state.fetchIdentifier.toUInt64()
        )
        cleanup(&state)
    }

    private static func cleanup(_ state: inout WebServiceWorkerFetchTaskClientState) {
        state.connection = nil
        WebCore.SWContextManager.singleton()
            .removeFetch(
                state.serviceWorkerIdentifier,
                state.serverConnectionIdentifier,
                state.fetchIdentifier,
                state.needsContinueDidReceiveResponseMessage
            )
    }
}
