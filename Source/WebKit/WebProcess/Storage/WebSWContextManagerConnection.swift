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

internal import Synchronization
import WebKit_Internal
import wtf

// MARK: - WebSWOriginTable

extension WebKit.WebSWOriginTable {
    func contains(_ origin: WebCore.SecurityOriginData) -> Bool {
        containsHash(WebCore.computeSharedStringHash(origin.toString()))
    }

    func setSharedMemory(_ handle: consuming WebCore.SharedMemory.Handle) {
        guard let sharedMemory = WebCore.SharedMemory.map(consuming: handle, .ReadOnly).get() else {
            return
        }
        setMappedSharedMemory(sharedMemory)
    }
}

// MARK: - WebSWContextManagerConnection state

private struct WebSWContextManagerConnectionState {
    var isClosed = false
    #if ENABLE_REMOTE_INSPECTOR && WTF_PLATFORM_COCOA && ENABLE_REMOVE_XPC_AND_MACH_SANDBOX_EXTENSIONS_IN_WEBCONTENT
    var channels: [UInt64: WebKit.ServiceWorkerDebuggableFrontendChannel] = [:]
    #endif
}

private let contextManagerStates = StateTable<WebSWContextManagerConnectionState>()

// Typed channel for all WorkQueue -> MainRunLoop hops in WebSWContextManagerConnection.
private enum MainRunLoopAction {
    case updatePreferencesStore(WebKit.WebPreferencesStore)
    case updateAppInitiatedValue(WebCore.ServiceWorkerIdentifier, WebCore.LastNavigationWasAppInitiated)
    case setUserAgent(WTF.String)
    case setThrottleState(Bool)
    case setInspectable(WebCore.ServiceWorkerIsInspectable)
    case firePushEvent(
        WebCore.ServiceWorkerIdentifier,
        WebCore.OptionalByteVector,
        WebCore.OptionalNotificationPayload,
        WebCore.SWContextManager.PushEventCallbackArgument
    )
    case fireNotificationEvent(
        WebCore.ServiceWorkerIdentifier,
        WebCore.NotificationData,
        WebCore.NotificationEventType,
        WebKit.BoolCallbackArgument
    )
    case fireBackgroundFetchEvent(
        WebCore.ServiceWorkerIdentifier,
        WebCore.BackgroundFetchInformation,
        WebKit.BoolCallbackArgument
    )
    case fireBackgroundFetchClickEvent(
        WebCore.ServiceWorkerIdentifier,
        WebCore.BackgroundFetchInformation,
        WebKit.BoolCallbackArgument
    )
    case terminateWorker(WebCore.ServiceWorkerIdentifier)
    case stopAllServiceWorkers
}

// MARK: - WebSWContextManagerConnection

extension WebKit.WebSWContextManagerConnection {
    @cxx
    @implementation
    func initializeState(_ store: WebKit.WebPreferencesStore) {
        m_preferencesStore = .init(store)
        contextManagerStates.insert(for: swiftKey()) {
            WebSWContextManagerConnectionState()
        }
    }

    @cxx
    @implementation
    func destroyState() {
        contextManagerStates.remove(for: swiftKey())
    }

    @cxx
    @implementation
    func establishConnection(_ completionHandler: WebKit.VoidCallbackArgument) {
        registerReceiver()
        _ = Messages.NetworkConnectionToWebProcess.sendWithAsyncReplyEstablishSWContextConnection(
            m_connectionToNetworkProcess.get(),
            0,
            m_webPageProxyID,
            m_site,
            m_serviceWorkerPageIdentifier,
            m_crossOriginEmbedderPolicyValue,
            completionHandler.take()
        )
    }

    @cxx
    @implementation
    func findClientByVisibleIdentifier(
        _ identifier: WebCore.ServiceWorkerIdentifier,
        _ clientIdentifier: WTF.String,
        _ callback: WebCore.SWContextManager.Connection.FindClientByIdentifierCallbackArgument
    ) {
        _ = Messages.WebSWServerToContextConnection.sendWithAsyncReplyFindClientByVisibleIdentifier(
            m_connectionToNetworkProcess.get(),
            0,
            identifier,
            clientIdentifier,
            callback.take()
        )
    }

    @cxx
    @implementation
    func matchAll(
        _ identifier: WebCore.ServiceWorkerIdentifier,
        _ options: WebCore.ServiceWorkerClientQueryOptions,
        _ callback: WebCore.SWContextManager.Connection.MatchAllCallbackArgument
    ) {
        _ = Messages.WebSWServerToContextConnection.sendWithAsyncReplyMatchAll(
            m_connectionToNetworkProcess.get(),
            0,
            identifier,
            options,
            callback.take()
        )
    }

    @cxx
    @implementation
    func claim(
        _ identifier: WebCore.ServiceWorkerIdentifier,
        _ callback: WebCore.SWContextManager.Connection.ClaimCallbackArgument
    ) {
        _ = Messages.WebSWServerToContextConnection.sendWithExceptionOrReplyClaim(
            m_connectionToNetworkProcess.get(),
            0,
            identifier,
            callback.take()
        )
    }

    @cxx
    @implementation
    func focus(
        _ identifier: WebCore.ScriptExecutionContextIdentifier,
        _ callback: WebCore.SWContextManager.Connection.FindClientByIdentifierCallbackArgument
    ) {
        _ = Messages.WebSWServerToContextConnection.sendWithAsyncReplyFocus(
            m_connectionToNetworkProcess.get(),
            0,
            identifier,
            callback.take()
        )
    }

    @cxx
    @implementation
    func navigate(
        _ clientIdentifier: WebCore.ScriptExecutionContextIdentifier,
        _ serviceWorkerIdentifier: WebCore.ServiceWorkerIdentifier,
        _ url: WTF.URL,
        _ callback: WebCore.SWContextManager.Connection.NavigateCallbackArgument
    ) {
        _ = Messages.WebSWServerToContextConnection.sendWithExceptionOrReplyNavigate(
            m_connectionToNetworkProcess.get(),
            0,
            clientIdentifier,
            serviceWorkerIdentifier,
            url,
            callback.take()
        )
    }

    @cxx
    @implementation
    func skipWaiting(
        _ identifier: WebCore.ServiceWorkerIdentifier,
        _ callback: WebCore.VoidCompletionHandlerArgument
    ) {
        _ = Messages.WebSWServerToContextConnection.sendWithAsyncReplySkipWaiting(
            m_connectionToNetworkProcess.get(),
            0,
            identifier,
            callback.take()
        )
    }

    @cxx
    @implementation
    func openWindow(
        _ identifier: WebCore.ServiceWorkerIdentifier,
        _ url: WTF.URL,
        _ callback: WebCore.SWContextManager.Connection.OpenWindowCallbackArgument
    ) {
        _ = Messages.WebSWServerToContextConnection.sendWithExceptionOrReplyOpenWindow(
            m_connectionToNetworkProcess.get(),
            0,
            identifier,
            url,
            callback.take()
        )
    }

    @cxx
    @implementation
    func close() {
        if !WTF.isMainRunLoop() {
            let manager = self
            WebKit.callOnMainRunLoopHandler(
                consuming: .init {
                    manager.close()
                }
            )
            return
        }
        if isClosed() {
            return
        }
        markClosed()
        contextManagerStates.withState(for: swiftKey()) { state in
            state.isClosed = true
            #if ENABLE_REMOTE_INSPECTOR && WTF_PLATFORM_COCOA && ENABLE_REMOVE_XPC_AND_MACH_SANDBOX_EXTENSIONS_IN_WEBCONTENT
            state.channels = [:]
            #endif
        }
        clearOngoingNavigationFetchTasks()
        WebCore.SWContextManager.singleton().stopAllServiceWorkers()
    }

    @cxx
    @implementation
    func isThrottleable() -> Bool {
        m_isThrottleable
    }

    @cxx
    @implementation
    func updatePreferencesStore(_ store: WebKit.WebPreferencesStore) {
        if !WTF.isMainRunLoop() {
            dispatchToMainRunLoop(.updatePreferencesStore(store))
            return
        }
        m_preferencesStore = Self.OptionalWebPreferencesStore(store)
        WebKit.WebProcess.singleton().updateRemoteWorkerPreferences(store)
    }

    @cxx
    @implementation
    func updateAppInitiatedValue(
        _ serviceWorkerIdentifier: WebCore.ServiceWorkerIdentifier,
        _ lastNavigationWasAppInitiated: WebCore.LastNavigationWasAppInitiated
    ) {
        if !WTF.isMainRunLoop() {
            dispatchToMainRunLoop(.updateAppInitiatedValue(serviceWorkerIdentifier, lastNavigationWasAppInitiated))
            return
        }
        if let proxy = WebCore.SWContextManager.singleton().serviceWorkerThreadProxy(serviceWorkerIdentifier) {
            proxy.setLastNavigationWasAppInitiated(lastNavigationWasAppInitiated == .Yes)
        }
    }

    @cxx
    @implementation
    func setUserAgent(_ userAgent: WTF.String) {
        if !WTF.isMainRunLoop() {
            dispatchToMainRunLoop(.setUserAgent(userAgent.isolatedCopy()))
            return
        }
        m_userAgent = userAgent
    }

    @cxx
    @implementation
    func installServiceWorker(
        _ contextData: WebCore.ServiceWorkerContextDataArgument,
        _ workerData: WebCore.ServiceWorkerData,
        _ userAgent: WTF.String,
        _ workerThreadMode: WebCore.WorkerThreadMode,
        _ inspectable: WebCore.ServiceWorkerIsInspectable,
        _ advancedPrivacyProtections: WebCore.OptionSetAdvancedPrivacyProtections
    ) {
        assertIsOnWorkQueue()
        installServiceWorkerOnMainRunLoop(
            contextData,
            workerData,
            userAgent,
            workerThreadMode,
            inspectable,
            advancedPrivacyProtections
        )
    }

    @cxx
    @implementation
    func startFetch(
        _ serverConnectionIdentifier: WebCore.SWServerConnectionIdentifier,
        _ serviceWorkerIdentifier: WebCore.ServiceWorkerIdentifier,
        _ fetchIdentifier: WebCore.FetchIdentifier,
        _ request: WebCore.ResourceRequest,
        _ options: WebCore.FetchOptions,
        _ formData: IPC.FormDataReference,
        _ referrer: WTF.String,
        _ isServiceWorkerNavigationPreloadEnabled: Bool,
        _ clientIdentifier: WTF.String,
        _ resultingClientIdentifier: WTF.String
    ) {
        assertIsOnWorkQueue()

        let needsContinueDidReceiveResponseMessage = options.mode == .Navigate
        let clientRef = WebKit.WebServiceWorkerFetchTaskClient.create(
            consuming: m_connectionToNetworkProcess.copyRef(),
            serviceWorkerIdentifier,
            serverConnectionIdentifier,
            fetchIdentifier,
            needsContinueDidReceiveResponseMessage
        )
        let client = clientRef.get()

        let proxyRef = WebCore.SWContextManager.singleton()
            .serviceWorkerThreadProxyFromBackgroundThread(serviceWorkerIdentifier)
        guard let serviceWorkerThreadProxy = proxyRef.get()
        else {
            client.didNotHandle()
            withExtendedLifetime(clientRef) {}
            return
        }

        if needsContinueDidReceiveResponseMessage {
            storeNavigationFetchTask(serverConnectionIdentifier, fetchIdentifier, client)
        }

        startFetchOnProxy(
            serviceWorkerThreadProxy,
            serverConnectionIdentifier,
            fetchIdentifier,
            client,
            request,
            formData,
            referrer,
            options,
            isServiceWorkerNavigationPreloadEnabled,
            clientIdentifier,
            resultingClientIdentifier
        )
        withExtendedLifetime(proxyRef) {}
        withExtendedLifetime(clientRef) {}
    }

    @cxx
    @implementation
    func cancelFetch(
        _ serverConnectionIdentifier: WebCore.SWServerConnectionIdentifier,
        _ serviceWorkerIdentifier: WebCore.ServiceWorkerIdentifier,
        _ fetchIdentifier: WebCore.FetchIdentifier
    ) {
        assertIsOnWorkQueue()
        _ = takeNavigationFetchTask(serverConnectionIdentifier, fetchIdentifier)
        let proxyRef = WebCore.SWContextManager.singleton()
            .serviceWorkerThreadProxyFromBackgroundThread(serviceWorkerIdentifier)
        guard let serviceWorkerThreadProxy = proxyRef.get()
        else {
            return
        }
        serviceWorkerThreadProxy.cancelFetch(serverConnectionIdentifier, fetchIdentifier)
        withExtendedLifetime(proxyRef) {}
    }

    @cxx
    @implementation
    func continueDidReceiveFetchResponse(
        _ serverConnectionIdentifier: WebCore.SWServerConnectionIdentifier,
        _ serviceWorkerIdentifier: WebCore.ServiceWorkerIdentifier,
        _ fetchIdentifier: WebCore.FetchIdentifier
    ) {
        assertIsOnWorkQueue()
        let clientRef = takeNavigationFetchTask(serverConnectionIdentifier, fetchIdentifier)
        clientRef.get()?.continueDidReceiveResponse()
        withExtendedLifetime(clientRef) {}
    }

    @cxx
    @implementation
    func convertFetchToDownload(
        _ serverConnectionIdentifier: WebCore.SWServerConnectionIdentifier,
        _ serviceWorkerIdentifier: WebCore.ServiceWorkerIdentifier,
        _ fetchIdentifier: WebCore.FetchIdentifier
    ) {
        assertIsOnWorkQueue()
        let clientRef = takeNavigationFetchTask(serverConnectionIdentifier, fetchIdentifier)
        clientRef.get()?.convertFetchToDownload()
        withExtendedLifetime(clientRef) {}
    }

    @cxx
    @implementation
    func postMessageToServiceWorker(
        _ destinationIdentifier: WebCore.ServiceWorkerIdentifier,
        _ message: WebKit.WebSWContextManagerConnection.MessageWithMessagePortsArgument,
        _ sourceData: WebCore.ServiceWorkerOrClientData
    ) {
        assertIsOnWorkQueue()
        let proxyRef = WebCore.SWContextManager.singleton()
            .serviceWorkerThreadProxyFromBackgroundThread(destinationIdentifier)
        guard let serviceWorkerThreadProxy = proxyRef.get()
        else {
            return
        }
        fireMessageEventOnProxy(serviceWorkerThreadProxy, message, sourceData, false, .init(consuming: .init {}))
        withExtendedLifetime(proxyRef) {}
    }

    @cxx
    @implementation
    func postMessageToServiceWorkerAndNotifyWhenDispatchedImpl(
        _ destinationIdentifier: WebCore.ServiceWorkerIdentifier,
        _ message: WebKit.WebSWContextManagerConnection.MessageWithMessagePortsArgument,
        _ sourceData: WebCore.ServiceWorkerOrClientData,
        _ completionHandler: WebKit.VoidCallbackArgument
    ) {
        assertIsOnWorkQueue()
        let proxyRef = WebCore.SWContextManager.singleton()
            .serviceWorkerThreadProxyFromBackgroundThread(destinationIdentifier)
        guard let serviceWorkerThreadProxy = proxyRef.get()
        else {
            var handler = completionHandler.take()
            handler()
            return
        }
        fireMessageEventOnProxy(serviceWorkerThreadProxy, message, sourceData, true, completionHandler)
        withExtendedLifetime(proxyRef) {}
    }

    @cxx
    @implementation
    func fireInstallEvent(_ serviceWorkerIdentifier: WebCore.ServiceWorkerIdentifier) {
        assertIsOnWorkQueue()
        let proxyRef = WebCore.SWContextManager.singleton().serviceWorkerThreadProxyFromBackgroundThread(serviceWorkerIdentifier)
        if let proxy = proxyRef.get() {
            proxy.fireInstallEvent()
        }
        withExtendedLifetime(proxyRef) {}
    }

    @cxx
    @implementation
    func fireActivateEvent(_ serviceWorkerIdentifier: WebCore.ServiceWorkerIdentifier) {
        assertIsOnWorkQueue()
        let proxyRef = WebCore.SWContextManager.singleton().serviceWorkerThreadProxyFromBackgroundThread(serviceWorkerIdentifier)
        if let proxy = proxyRef.get() {
            proxy.fireActivateEvent()
        }
        withExtendedLifetime(proxyRef) {}
    }

    @cxx
    @implementation
    func firePushEventImpl(
        _ serviceWorkerIdentifier: WebCore.ServiceWorkerIdentifier,
        _ data: WebCore.OptionalByteVector,
        _ proposedPayload: WebCore.OptionalNotificationPayload,
        _ callback: WebCore.SWContextManager.PushEventCallbackArgument
    ) {
        assertIsOnWorkQueue()
        dispatchToMainRunLoop(.firePushEvent(serviceWorkerIdentifier, data, proposedPayload, callback))
    }

    @cxx
    @implementation
    func fireNotificationEventImpl(
        _ serviceWorkerIdentifier: WebCore.ServiceWorkerIdentifier,
        _ data: WebCore.NotificationData,
        _ eventType: WebCore.NotificationEventType,
        _ callback: WebKit.BoolCallbackArgument
    ) {
        assertIsOnWorkQueue()
        dispatchToMainRunLoop(.fireNotificationEvent(serviceWorkerIdentifier, data, eventType, callback))
    }

    @cxx
    @implementation
    func fireBackgroundFetchEventImpl(
        _ serviceWorkerIdentifier: WebCore.ServiceWorkerIdentifier,
        _ info: WebCore.BackgroundFetchInformation,
        _ callback: WebKit.BoolCallbackArgument
    ) {
        assertIsOnWorkQueue()
        dispatchToMainRunLoop(.fireBackgroundFetchEvent(serviceWorkerIdentifier, info, callback))
    }

    @cxx
    @implementation
    func fireBackgroundFetchClickEventImpl(
        _ serviceWorkerIdentifier: WebCore.ServiceWorkerIdentifier,
        _ info: WebCore.BackgroundFetchInformation,
        _ callback: WebKit.BoolCallbackArgument
    ) {
        assertIsOnWorkQueue()
        dispatchToMainRunLoop(.fireBackgroundFetchClickEvent(serviceWorkerIdentifier, info, callback))
    }

    @cxx
    @implementation
    func terminateWorker(_ serviceWorkerIdentifier: WebCore.ServiceWorkerIdentifier) {
        assertIsOnWorkQueue()
        dispatchToMainRunLoop(.terminateWorker(serviceWorkerIdentifier))
    }

    @cxx
    @implementation
    func setInspectable(_ inspectable: WebCore.ServiceWorkerIsInspectable) {
        assertIsOnWorkQueue()
        dispatchToMainRunLoop(.setInspectable(inspectable))
    }

    #if ENABLE_SHAREABLE_RESOURCE && WTF_PLATFORM_COCOA
    @cxx
    @implementation
    func didSaveScriptsToDisk(
        _ serviceWorkerIdentifier: WebCore.ServiceWorkerIdentifier,
        _ script: WebKit.WebSWContextManagerConnection.ScriptBufferArgument,
        _ importedScripts: WebKit.WebSWContextManagerConnection.ImportedScriptsMapArgument
    ) {
        assertIsOnWorkQueue()
        let proxyRef = WebCore.SWContextManager.singleton()
            .serviceWorkerThreadProxyFromBackgroundThread(serviceWorkerIdentifier)
        guard let serviceWorkerThreadProxy = proxyRef.get()
        else {
            return
        }
        didSaveScriptsToDiskOnProxy(serviceWorkerThreadProxy, script, importedScripts)
        withExtendedLifetime(proxyRef) {}
    }
    #endif

    @cxx
    @implementation
    func setAsInspected(_ serviceWorkerIdentifier: WebCore.ServiceWorkerIdentifier, _ isInspected: Bool) {
        Messages.WebSWServerToContextConnection.sendSetAsInspected(
            m_connectionToNetworkProcess.get(),
            0,
            serviceWorkerIdentifier,
            isInspected
        )
    }

    @cxx
    @implementation
    func didFailHeartBeatCheck(_ identifier: WebCore.ServiceWorkerIdentifier) {
        Messages.WebSWServerToContextConnection.sendDidFailHeartBeatCheck(
            m_connectionToNetworkProcess.get(),
            0,
            identifier
        )
    }

    @cxx
    @implementation
    func postMessageToServiceWorkerClient(
        _ destinationIdentifier: WebCore.ScriptExecutionContextIdentifier,
        _ message: WebCore.MessageWithMessagePorts,
        _ sourceIdentifier: WebCore.ServiceWorkerIdentifier,
        _ sourceOrigin: WebCore.SecurityOriginData
    ) {
        let blobURLs = WebKit.WebSWClientConnection.blobURLsForMessage(message)
        Messages.WebSWServerToContextConnection.sendPostMessageToServiceWorkerClient(
            m_connectionToNetworkProcess.get(),
            0,
            destinationIdentifier,
            message,
            sourceIdentifier,
            sourceOrigin,
            blobURLs
        )
    }

    @cxx
    @implementation
    func didFinishInstall(
        _ jobDataIdentifier: WebCore.OptionalServiceWorkerJobDataIdentifier,
        _ serviceWorkerIdentifier: WebCore.ServiceWorkerIdentifier,
        _ wasSuccessful: Bool
    ) {
        Messages.WebSWServerToContextConnection.sendDidFinishInstall(
            m_connectionToNetworkProcess.get(),
            0,
            jobDataIdentifier,
            serviceWorkerIdentifier,
            wasSuccessful
        )
    }

    @cxx
    @implementation
    func didFinishActivation(_ serviceWorkerIdentifier: WebCore.ServiceWorkerIdentifier) {
        Messages.WebSWServerToContextConnection.sendDidFinishActivation(
            m_connectionToNetworkProcess.get(),
            0,
            serviceWorkerIdentifier
        )
    }

    @cxx
    @implementation
    func setServiceWorkerHasPendingEvents(
        _ serviceWorkerIdentifier: WebCore.ServiceWorkerIdentifier,
        _ hasPendingEvents: Bool
    ) {
        Messages.WebSWServerToContextConnection.sendSetServiceWorkerHasPendingEvents(
            m_connectionToNetworkProcess.get(),
            0,
            serviceWorkerIdentifier,
            hasPendingEvents
        )
    }

    @cxx
    @implementation
    func workerTerminated(_ serviceWorkerIdentifier: WebCore.ServiceWorkerIdentifier) {
        Messages.WebSWServerToContextConnection.sendWorkerTerminated(
            m_connectionToNetworkProcess.get(),
            0,
            serviceWorkerIdentifier
        )
        #if ENABLE_REMOTE_INSPECTOR && WTF_PLATFORM_COCOA && ENABLE_REMOVE_XPC_AND_MACH_SANDBOX_EXTENSIONS_IN_WEBCONTENT
        contextManagerStates.withState(for: swiftKey()) { state in
            state.channels.removeValue(forKey: serviceWorkerIdentifier.toUInt64())
        }
        if let parentConnection = WebKit.WebProcess.singleton().parentProcessConnection() {
            WebProcessProxyMessages.deleteServiceWorkerDebuggable(
                on: parentConnection,
                to: 0,
                identifier: IPCTypes.ServiceWorkerIdentifier(serviceWorkerIdentifier)
            )
        }
        #endif
    }

    @cxx
    @implementation
    func setScriptResource(
        _ serviceWorkerIdentifier: WebCore.ServiceWorkerIdentifier,
        _ url: WTF.URL,
        _ importedScript: Self.ImportedScriptArgument
    ) {
        Messages.WebSWServerToContextConnection.sendSetScriptResource(
            m_connectionToNetworkProcess.get(),
            0,
            serviceWorkerIdentifier,
            url,
            importedScript.take()
        )
    }

    @cxx
    @implementation
    func reportConsoleMessage(
        _ serviceWorkerIdentifier: WebCore.ServiceWorkerIdentifier,
        _ source: JSC.MessageSource,
        _ level: JSC.MessageLevel,
        _ message: WTF.String,
        _ requestIdentifier: UInt64
    ) {
        Messages.WebSWServerToContextConnection.sendReportConsoleMessage(
            m_connectionToNetworkProcess.get(),
            0,
            serviceWorkerIdentifier,
            source,
            level,
            message,
            requestIdentifier
        )
    }

    @cxx
    @implementation
    func serviceWorkerStarted(
        _ jobDataIdentifier: WebCore.OptionalServiceWorkerJobDataIdentifier,
        _ serviceWorkerIdentifier: WebCore.ServiceWorkerIdentifier,
        _ doesHandleFetch: Bool
    ) {
        Messages.WebSWServerToContextConnection.sendScriptContextStarted(
            m_connectionToNetworkProcess.get(),
            0,
            jobDataIdentifier,
            serviceWorkerIdentifier,
            doesHandleFetch
        )
    }

    @cxx
    @implementation
    func serviceWorkerFailedToStart(
        _ jobDataIdentifier: WebCore.OptionalServiceWorkerJobDataIdentifier,
        _ serviceWorkerIdentifier: WebCore.ServiceWorkerIdentifier,
        _ exceptionMessage: WTF.String
    ) {
        Messages.WebSWServerToContextConnection.sendScriptContextFailedToStart(
            m_connectionToNetworkProcess.get(),
            0,
            jobDataIdentifier,
            serviceWorkerIdentifier,
            exceptionMessage
        )
    }

    @cxx
    @implementation
    func stop() {
        precondition(WTF.isMainRunLoop())
        removeReceiver()
    }

    @cxx
    @implementation
    func setThrottleState(_ isThrottleable: Bool) {
        assertIsOnWorkQueue()
        dispatchToMainRunLoop(.setThrottleState(isThrottleable))
    }

    @cxx
    @implementation
    func removeNavigationFetch(
        _ serverConnectionIdentifier: WebCore.SWServerConnectionIdentifier,
        _ fetchIdentifier: WebCore.FetchIdentifier
    ) {
        let manager = self
        dispatchToWorkQueueCompletion(
            consuming: .init {
                manager.assertIsOnWorkQueue()
                _ = manager.takeNavigationFetchTask(serverConnectionIdentifier, fetchIdentifier)
            }
        )
    }

    @cxx
    @implementation
    func navigationPreloadIsReady(
        _ serverConnectionIdentifier: WebCore.SWServerConnectionIdentifier,
        _ serviceWorkerIdentifier: WebCore.ServiceWorkerIdentifier,
        _ fetchIdentifier: WebCore.FetchIdentifier,
        _ response: WebCore.ResourceResponse
    ) {
        assertIsOnWorkQueue()
        let proxyRef = WebCore.SWContextManager.singleton().serviceWorkerThreadProxyFromBackgroundThread(serviceWorkerIdentifier)
        if let proxy = proxyRef.get() {
            proxy.navigationPreloadIsReady(serverConnectionIdentifier, fetchIdentifier, consuming: response)
        }
        withExtendedLifetime(proxyRef) {}
    }

    @cxx
    @implementation
    func navigationPreloadFailed(
        _ serverConnectionIdentifier: WebCore.SWServerConnectionIdentifier,
        _ serviceWorkerIdentifier: WebCore.ServiceWorkerIdentifier,
        _ fetchIdentifier: WebCore.FetchIdentifier,
        _ error: WebCore.ResourceError
    ) {
        assertIsOnWorkQueue()
        let proxyRef = WebCore.SWContextManager.singleton().serviceWorkerThreadProxyFromBackgroundThread(serviceWorkerIdentifier)
        if let proxy = proxyRef.get() {
            proxy.navigationPreloadFailed(serverConnectionIdentifier, fetchIdentifier, consuming: error)
        }
        withExtendedLifetime(proxyRef) {}
    }

    @cxx
    @implementation
    func updateRegistrationState(
        _ identifier: WebCore.ServiceWorkerRegistrationIdentifier,
        _ state: WebCore.ServiceWorkerRegistrationState,
        _ serviceWorkerData: WebCore.OptionalServiceWorkerData
    ) {
        assertIsOnWorkQueue()
        WebCore.SWContextManager.singleton().updateRegistrationState(identifier, state, serviceWorkerData)
    }

    @cxx
    @implementation
    func updateWorkerState(
        _ identifier: WebCore.ServiceWorkerIdentifier,
        _ state: WebCore.ServiceWorkerState
    ) {
        assertIsOnWorkQueue()
        WebCore.SWContextManager.singleton().updateWorkerState(identifier, state)
    }

    @cxx
    @implementation
    func fireUpdateFoundEvent(_ identifier: WebCore.ServiceWorkerRegistrationIdentifier) {
        assertIsOnWorkQueue()
        WebCore.SWContextManager.singleton().fireUpdateFoundEvent(identifier)
    }

    @cxx
    @implementation
    func setRegistrationLastUpdateTime(
        _ identifier: WebCore.ServiceWorkerRegistrationIdentifier,
        _ time: WTF.WallTime
    ) {
        assertIsOnWorkQueue()
        WebCore.SWContextManager.singleton().setRegistrationLastUpdateTime(identifier, time)
    }

    @cxx
    @implementation
    func setRegistrationUpdateViaCache(
        _ identifier: WebCore.ServiceWorkerRegistrationIdentifier,
        _ value: WebCore.ServiceWorkerUpdateViaCache
    ) {
        assertIsOnWorkQueue()
        WebCore.SWContextManager.singleton().setRegistrationUpdateViaCache(identifier, value)
    }

    #if ENABLE_REMOTE_INSPECTOR && WTF_PLATFORM_COCOA && ENABLE_REMOTE_INSPECTOR_SERVICE_WORKER_AUTO_INSPECTION
    @cxx
    @implementation
    func unpauseServiceWorkerForRejectedAutomaticInspection(_ identifier: WebCore.ServiceWorkerIdentifier) {
        _ = WebCore.SWContextManager.singleton().stopRunningDebuggerTasksOnServiceWorker(identifier)
    }
    #endif

    // MARK: Private MainRunLoop dispatch channel

    private func wrapBoolForWorkQueue(_ cb: WebKit.BoolCallbackArgument) -> WebKit.BoolCallbackArgument {
        let manager = self
        return .init(
            consuming: .init { result in
                manager.dispatchToWorkQueueCompletion(
                    consuming: .init {
                        var handler = cb.take()
                        handler(result)
                    }
                )
            }
        )
    }

    private func dispatchToMainRunLoop(_ action: MainRunLoopAction) {
        let manager = self
        WebKit.callOnMainRunLoopHandler(
            consuming: .init {
                switch action {
                case .updatePreferencesStore(let store):
                    manager.m_preferencesStore = Self.OptionalWebPreferencesStore(store)
                    WebKit.WebProcess.singleton().updateRemoteWorkerPreferences(store)
                case .updateAppInitiatedValue(let identifier, let value):
                    if let proxy = WebCore.SWContextManager.singleton().serviceWorkerThreadProxy(identifier) {
                        proxy.setLastNavigationWasAppInitiated(value == .Yes)
                    }
                case .setUserAgent(let userAgent):
                    manager.m_userAgent = userAgent
                case .setThrottleState(let isThrottleable):
                    WebKit.LogChannel.ServiceWorker().releaseLog
                        .log("Service worker throttleable state is set to \(isThrottleable ? 1 : 0)")
                    manager.m_isThrottleable = isThrottleable
                    WebKit.WebProcess.singleton().setProcessSuppressionEnabled(isThrottleable)
                case .setInspectable(let inspectable):
                    WebCore.SWContextManager.singleton().setInspectable(inspectable == .Yes)
                case .firePushEvent(let identifier, let data, let proposedPayload, let callback):
                    WebCore.SWContextManager.singleton()
                        .firePushEvent(
                            identifier,
                            data,
                            proposedPayload,
                            manager.wrapPushCallbackForWorkQueue(callback)
                        )
                case .fireNotificationEvent(let identifier, let data, let eventType, let callback):
                    WebCore.SWContextManager.singleton()
                        .fireNotificationEvent(
                            identifier,
                            data,
                            eventType,
                            manager.wrapBoolForWorkQueue(callback)
                        )
                case .fireBackgroundFetchEvent(let identifier, let info, let callback):
                    WebCore.SWContextManager.singleton()
                        .fireBackgroundFetchEvent(
                            identifier,
                            info,
                            manager.wrapBoolForWorkQueue(callback)
                        )
                case .fireBackgroundFetchClickEvent(let identifier, let info, let callback):
                    WebCore.SWContextManager.singleton()
                        .fireBackgroundFetchClickEvent(
                            identifier,
                            info,
                            manager.wrapBoolForWorkQueue(callback)
                        )
                case .terminateWorker(let identifier):
                    WebCore.SWContextManager.singleton().terminateWorker(identifier, WTF.Seconds(10), .init(consuming: .init {}))
                case .stopAllServiceWorkers:
                    WebCore.SWContextManager.singleton().stopAllServiceWorkers()
                }
            }
        )
    }
}
