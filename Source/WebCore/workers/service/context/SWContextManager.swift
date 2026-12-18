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
internal import WebCore_Private.Core.FetchIdentifier
internal import WebCore_Private.Core.NotificationData
internal import WebCore_Private.Core.NotificationPayload
internal import WebCore_Private.Core.PushSubscriptionData
internal import WebCore_Private.Core.SWContextManager
internal import WebCore_Private.Core.SWServerWorker
internal import WebCore_Private.Core.ServiceWorkerContextData
internal import WebCore_Private.Core.ServiceWorkerData
internal import WebCore_Private.Core.ServiceWorkerIdentifier
internal import WebCore_Private.Core.ServiceWorkerInspectorProxy
internal import WebCore_Private.Core.ServiceWorkerThreadProxy
internal import WebCore_Private.Core.ServiceWorkerTypes
internal import wtf

#if ENABLE_REMOTE_INSPECTOR
internal import WebCore_Private.Core.ServiceWorkerDebuggable
#endif

#if canImport(Dispatch)
internal import Dispatch
#endif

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

#if canImport(os)
private let serviceWorkerContextLogger = os.Logger(subsystem: "com.apple.WebKit", category: "ServiceWorker")
#endif

// MARK: - SWContextManager

@MainActor
private final class SWContextManagerState {
    var connection: WebCore.SWContextManager.Connection?
    var creationCallback: (@convention(c) (UInt64) -> Void)?
    #if canImport(Dispatch)
    var pendingTerminationTimers: [UInt64: any DispatchSourceTimer] = [:]
    #endif
    var drainingWorkers: [UInt64: WebCore.ServiceWorkerThreadProxy] = [:]
    var pendingTerminationCallbacks: [UInt64: WebCore.SWContextManager.VoidFunctionArgument] = [:]
    var nextDrainID: UInt64 = 0
}

@MainActor
private var contextManagerStates: [UInt64: SWContextManagerState] = [:]

@MainActor
private func contextManagerState(for key: UInt64) -> SWContextManagerState {
    if let existing = contextManagerStates[key] {
        return existing
    }
    let created = SWContextManagerState()
    contextManagerStates[key] = created
    return created
}

private func serviceWorkerFailedToTerminate(_ identifierRaw: UInt64) {
    #if canImport(os)
    serviceWorkerContextLogger.error(
        "Failed to terminate service worker with identifier \(identifierRaw, privacy: .public), killing the service worker process"
    )
    #endif
    WebCore.ServiceWorkerThreadProxy.terminateProcessForFailedWorkerTermination()
}

extension WebCore.SWContextManager {
    @MainActor
    private var state: SWContextManagerState { contextManagerState(for: m_swiftKey.toUInt64()) }

    /// Sets the active connection to the service worker server, stopping any previous closed connection.
    @cxx
    @implementation
    @MainActor
    public func setConnection(_ connection: WebCore.SWContextManager.RefConnection) {
        let state = self.state
        let previous = state.connection
        assert(previous.map { $0.isClosed() } ?? true)
        previous?.stop()
        state.connection = connection.get()
    }

    /// Returns the active connection to the service worker server, if any.
    @cxx
    @implementation
    @MainActor
    public func connectionRef() -> WebCore.SWContextManager.RefPtrConnection {
        if let conn = state.connection {
            return WebCore.SWContextManager.RefPtrConnection(conn)
        }
        return WebCore.SWContextManager.RefPtrConnection()
    }

    /// Registers a service worker thread proxy and starts its worker thread.
    @cxx
    @implementation
    @MainActor
    public func registerServiceWorkerThreadForInstall(
        _ serviceWorkerThreadProxy: WebCore.SWContextManager.RefServiceWorkerThreadProxy,
        _ debuggerTasksStartedCallback: WebCore.SWContextManager.VoidFunctionArgument
    ) {
        assert(WTF.isMainThread())
        let threadProxy = serviceWorkerThreadProxy.get()
        let identifier = threadProxy.identifier()
        let identifierRaw = identifier.toUInt64()

        let isNewEntry = insertWorker(identifier, serviceWorkerThreadProxy)
        assert(isNewEntry)

        threadProxy.postDebuggerVoidTask(consuming: debuggerTasksStartedCallback.take())
        threadProxy.startThread()
        state.creationCallback?(identifierRaw)
    }

    /// Reports the startup outcome of a service worker to the server connection.
    @cxx
    @implementation
    @MainActor
    public func startedServiceWorker(
        _ jobDataIdentifier: WebCore.OptionalServiceWorkerJobDataIdentifier,
        _ serviceWorkerIdentifier: WebCore.ServiceWorkerIdentifier,
        _ exceptionMessage: WTF.String,
        _ doesHandleFetch: Bool
    ) {
        guard let connection = connection() else { return }
        if !exceptionMessage.isEmpty() {
            connection.serviceWorkerFailedToStart(jobDataIdentifier, serviceWorkerIdentifier, exceptionMessage)
            return
        }
        connection.serviceWorkerStarted(jobDataIdentifier, serviceWorkerIdentifier, doesHandleFetch)
    }

    /// Returns the thread proxy for a service worker on the main thread.
    @cxx
    @implementation
    @MainActor
    public func serviceWorkerThreadProxyRef(
        _ identifier: WebCore.ServiceWorkerIdentifier
    ) -> WebCore.SWContextManager.RefPtrServiceWorkerThreadProxy {
        precondition(WTF.isMainThread())
        return serviceWorkerThreadProxyFromBackgroundThread(identifier)
    }

    /// Fires the install event on the identified service worker.
    @cxx
    @implementation
    public func fireInstallEvent(_ identifier: WebCore.ServiceWorkerIdentifier) {
        guard let serviceWorker = serviceWorkerThreadProxy(identifier) else {
            #if canImport(os)
            serviceWorkerContextLogger.error(
                "SWContextManager::fireInstallEvent but service worker \(identifier.toUInt64(), privacy: .public) not found"
            )
            #endif
            return
        }
        serviceWorker.fireInstallEvent()
    }

    /// Fires the activate event on the identified service worker.
    @cxx
    @implementation
    public func fireActivateEvent(_ identifier: WebCore.ServiceWorkerIdentifier) {
        guard let serviceWorker = serviceWorkerThreadProxy(identifier) else {
            #if canImport(os)
            serviceWorkerContextLogger.error(
                "SWContextManager::fireActivateEvent but service worker \(identifier.toUInt64(), privacy: .public) not found"
            )
            #endif
            return
        }
        serviceWorker.fireActivateEvent()
    }

    /// Fires a push event on the identified service worker.
    @cxx
    @implementation
    public func firePushEvent(
        _ identifier: WebCore.ServiceWorkerIdentifier,
        _ data: WebCore.OptionalByteVector,
        _ proposedPayload: WebCore.SWContextManager.OptionalNotificationPayload,
        _ callback: WebCore.SWContextManager.PushEventCallbackArgument
    ) {
        guard let serviceWorker = serviceWorkerThreadProxy(identifier) else {
            #if canImport(os)
            serviceWorkerContextLogger.error(
                "SWContextManager::firePushEvent but service worker \(identifier.toUInt64(), privacy: .public) not found"
            )
            #endif
            var handler = callback.take()
            handler(false, consuming: proposedPayload)
            return
        }
        serviceWorker.firePushEvent(consuming: data, consuming: proposedPayload, consuming: callback.take())
    }

    /// Fires a pushsubscriptionchange event on the identified service worker.
    @cxx
    @implementation
    public func firePushSubscriptionChangeEvent(
        _ identifier: WebCore.ServiceWorkerIdentifier,
        _ newSubscriptionData: WebCore.SWContextManager.OptionalPushSubscriptionData,
        _ oldSubscriptionData: WebCore.SWContextManager.OptionalPushSubscriptionData
    ) {
        guard let serviceWorker = serviceWorkerThreadProxy(identifier) else {
            #if canImport(os)
            serviceWorkerContextLogger.error(
                "SWContextManager::firePushSubscriptionChangeEvent but service worker \(identifier.toUInt64(), privacy: .public) not found"
            )
            #endif
            return
        }
        serviceWorker.firePushSubscriptionChangeEvent(consuming: newSubscriptionData, consuming: oldSubscriptionData)
    }

    /// Fires a notification event on the identified service worker.
    @cxx
    @implementation
    public func fireNotificationEvent(
        _ identifier: WebCore.ServiceWorkerIdentifier,
        _ data: WebCore.NotificationData,
        _ eventType: WebCore.NotificationEventType,
        _ callback: WebCore.BoolCompletionHandlerArgument
    ) {
        guard let serviceWorker = serviceWorkerThreadProxy(identifier) else {
            #if canImport(os)
            serviceWorkerContextLogger.error(
                "SWContextManager::fireNotificationEvent but service worker \(identifier.toUInt64(), privacy: .public) not found"
            )
            #endif
            var handler = callback.take()
            handler(false)
            return
        }
        serviceWorker.fireNotificationEvent(consuming: data, eventType, consuming: callback.take())
    }

    /// Fires a background fetch event on the identified service worker.
    @cxx
    @implementation
    public func fireBackgroundFetchEvent(
        _ identifier: WebCore.ServiceWorkerIdentifier,
        _ info: WebCore.BackgroundFetchInformation,
        _ callback: WebCore.BoolCompletionHandlerArgument
    ) {
        guard let serviceWorker = serviceWorkerThreadProxy(identifier) else {
            #if canImport(os)
            serviceWorkerContextLogger.error(
                "SWContextManager::fireBackgroundFetchEvent but service worker \(identifier.toUInt64(), privacy: .public) not found"
            )
            #endif
            var handler = callback.take()
            handler(false)
            return
        }
        serviceWorker.fireBackgroundFetchEvent(consuming: info, consuming: callback.take())
    }

    /// Fires a backgroundfetchclick event on the identified service worker.
    @cxx
    @implementation
    public func fireBackgroundFetchClickEvent(
        _ identifier: WebCore.ServiceWorkerIdentifier,
        _ info: WebCore.BackgroundFetchInformation,
        _ callback: WebCore.BoolCompletionHandlerArgument
    ) {
        guard let serviceWorker = serviceWorkerThreadProxy(identifier) else {
            #if canImport(os)
            serviceWorkerContextLogger.error(
                "SWContextManager::fireBackgroundFetchClickEvent but service worker \(identifier.toUInt64(), privacy: .public) not found"
            )
            #endif
            var handler = callback.take()
            handler(false)
            return
        }
        serviceWorker.fireBackgroundFetchClickEvent(consuming: info, consuming: callback.take())
    }

    /// Removes and terminates the identified service worker within the given timeout.
    @cxx
    @implementation
    @MainActor
    public func terminateWorker(
        _ identifier: WebCore.ServiceWorkerIdentifier,
        _ timeout: WTF.Seconds,
        _ completionHandler: WebCore.SWContextManager.VoidFunctionArgument
    ) {
        #if canImport(os)
        serviceWorkerContextLogger.log("SWContextManager::terminateWorker \(identifier.toUInt64(), privacy: .public)")
        #endif
        guard let serviceWorker = takeWorker(identifier).get() else {
            let handler = completionHandler.take()
            if Bool(fromCxx: handler) {
                handler()
            }
            return
        }
        stopWorker(serviceWorker, timeout: timeout, completionHandler: completionHandler)
    }

    @MainActor
    private func stopWorker(
        _ serviceWorker: WebCore.ServiceWorkerThreadProxy,
        timeout: WTF.Seconds,
        completionHandler: WebCore.SWContextManager.VoidFunctionArgument?
    ) {
        let identifier = serviceWorker.identifier()
        let identifierRaw = identifier.toUInt64()
        let key = m_swiftKey.toUInt64()
        let state = self.state
        serviceWorker.setAsTerminatingOrTerminated()

        #if canImport(Dispatch)
        if timeout.value().isFinite {
            let timer = DispatchSource.makeTimerSource(queue: .main)
            timer.schedule(deadline: .now() + max(0.0, timeout.value()))
            timer.setEventHandler { serviceWorkerFailedToTerminate(identifierRaw) }
            if state.pendingTerminationTimers[identifierRaw] == nil {
                state.pendingTerminationTimers[identifierRaw] = timer
            }
            timer.resume()
        }
        #endif

        state.nextDrainID &+= 1
        let drainID = state.nextDrainID
        state.drainingWorkers[drainID] = serviceWorker
        if let completionHandler {
            state.pendingTerminationCallbacks[drainID] = completionHandler
        }

        serviceWorker.stopThread(
            consuming: WTF.VoidCompletionHandler {
                MainActor.assumeIsolated {
                    let state = contextManagerState(for: key)
                    #if canImport(Dispatch)
                    state.pendingTerminationTimers.removeValue(forKey: identifierRaw)?.cancel()
                    #endif
                    state.connection?.workerTerminated(WebCore.ServiceWorkerIdentifier(identifierRaw))
                    if let completionHandler = state.pendingTerminationCallbacks.removeValue(forKey: drainID) {
                        let handler = completionHandler.take()
                        if Bool(fromCxx: handler) {
                            handler()
                        }
                    }

                    // Spin the runloop before releasing the worker thread proxy, as there would otherwise be
                    // a race towards its destruction.
                    WTF.callOnMainThreadWithBlock {
                        MainActor.assumeIsolated {
                            _ = contextManagerState(for: key).drainingWorkers.removeValue(forKey: drainID)
                        }
                    }
                }
            }
        )
    }

    /// Posts a task to the identified service worker's global scope.
    @cxx
    @implementation
    @MainActor
    public func postTaskToServiceWorker(
        _ identifier: WebCore.ServiceWorkerIdentifier,
        _ task: WebCore.SWContextManager.GlobalScopeTaskArgument
    ) -> Bool {
        guard let serviceWorker = serviceWorkerThreadProxy(identifier) else { return false }
        serviceWorker.postTaskToGlobalScope(consuming: task.take())
        return true
    }

    /// Posts a debugger task to stop running debugger tasks on the identified service worker.
    @cxx
    @implementation
    @MainActor
    public func stopRunningDebuggerTasksOnServiceWorker(_ identifier: WebCore.ServiceWorkerIdentifier) -> Bool {
        guard let serviceWorker = serviceWorkerThreadProxyFromBackgroundThread(identifier).get() else { return false }
        // In case the worker is paused running debugger tasks, ensure we break out of
        // the pause since this will be the last debugger task we send to the worker.
        serviceWorker.postStopRunningDebuggerTasks()
        return true
    }

    /// Sets the callback invoked when a service worker thread is created.
    @cxx
    @implementation
    @MainActor
    public func setServiceWorkerCreationCallback(_ callback: (@convention(c) (UInt64) -> Void)?) {
        state.creationCallback = callback
    }

    /// Stops all registered service workers.
    @cxx
    @implementation
    @MainActor
    public func stopAllServiceWorkers() {
        let workers = takeAllWorkers()
        for index in 0..<workers.size() {
            stopWorker(workers[index].get(), timeout: WTF.Seconds(10), completionHandler: nil)
        }
    }

    /// Reports whether the identified service worker is being inspected.
    @cxx
    @implementation
    public func setAsInspected(_ identifier: WebCore.ServiceWorkerIdentifier, _ isInspected: Bool) {
        connection()?.setAsInspected(identifier, isInspected)
    }

    /// Sets whether all registered service workers are inspectable.
    @cxx
    @implementation
    public func setInspectable(_ inspectable: Bool) {
        for serviceWorker in snapshotWorkers() {
            serviceWorker.setInspectable(inspectable)
        }
    }

    /// Broadcasts a registration state update to all registered service workers.
    @cxx
    @implementation
    public func updateRegistrationState(
        _ identifier: WebCore.ServiceWorkerRegistrationIdentifier,
        _ state: WebCore.ServiceWorkerRegistrationState,
        _ serviceWorkerData: WebCore.OptionalServiceWorkerData
    ) {
        var update = WebCore.SWClientConnection.ContainerBroadcast()
        update.kind = .UpdateRegistrationState
        update.registrationIdentifier = identifier
        update.registrationState = state
        update.serviceWorkerData = serviceWorkerData
        for serviceWorker in snapshotWorkers() {
            serviceWorker.postContainerBroadcast(update)
        }
    }

    /// Broadcasts a worker state update to all registered service workers.
    @cxx
    @implementation
    public func updateWorkerState(_ identifier: WebCore.ServiceWorkerIdentifier, _ state: WebCore.ServiceWorkerState) {
        var update = WebCore.SWClientConnection.ContainerBroadcast()
        update.kind = .UpdateWorkerState
        update.workerIdentifier = identifier
        update.workerState = state
        for serviceWorker in snapshotWorkers() {
            serviceWorker.postContainerBroadcast(update)
        }
    }

    /// Broadcasts an updatefound event to all registered service workers.
    @cxx
    @implementation
    public func fireUpdateFoundEvent(_ identifier: WebCore.ServiceWorkerRegistrationIdentifier) {
        var update = WebCore.SWClientConnection.ContainerBroadcast()
        update.kind = .FireUpdateFoundEvent
        update.registrationIdentifier = identifier
        for serviceWorker in snapshotWorkers() {
            serviceWorker.postContainerBroadcast(update)
        }
    }

    /// Broadcasts a registration last-update time change to all registered service workers.
    @cxx
    @implementation
    public func setRegistrationLastUpdateTime(
        _ identifier: WebCore.ServiceWorkerRegistrationIdentifier,
        _ lastUpdateTime: WTF.WallTime
    ) {
        var update = WebCore.SWClientConnection.ContainerBroadcast()
        update.kind = .SetRegistrationLastUpdateTime
        update.registrationIdentifier = identifier
        update.lastUpdateTime = lastUpdateTime
        for serviceWorker in snapshotWorkers() {
            serviceWorker.postContainerBroadcast(update)
        }
    }

    /// Broadcasts a registration updateViaCache change to all registered service workers.
    @cxx
    @implementation
    public func setRegistrationUpdateViaCache(
        _ identifier: WebCore.ServiceWorkerRegistrationIdentifier,
        _ updateViaCache: WebCore.ServiceWorkerUpdateViaCache
    ) {
        var update = WebCore.SWClientConnection.ContainerBroadcast()
        update.kind = .SetRegistrationUpdateViaCache
        update.registrationIdentifier = identifier
        update.updateViaCache = updateViaCache
        for serviceWorker in snapshotWorkers() {
            serviceWorker.postContainerBroadcast(update)
        }
    }

    /// Removes a fetch from the identified service worker and, for navigation fetches, from the server connection.
    @cxx
    @implementation
    public func removeFetch(
        _ serviceWorkerIdentifier: WebCore.ServiceWorkerIdentifier,
        _ serverConnectionIdentifier: WebCore.SWServerConnectionIdentifier,
        _ fetchIdentifier: WebCore.FetchIdentifier,
        _ isNavigationFetch: Bool
    ) {
        serviceWorkerThreadProxyFromBackgroundThread(serviceWorkerIdentifier).get()?
            .removeFetch(serverConnectionIdentifier, fetchIdentifier)
        if isNavigationFetch {
            let serverConnectionRaw = serverConnectionIdentifier.toUInt64()
            let fetchRaw = fetchIdentifier.toUInt64()
            let key = m_swiftKey.toUInt64()
            let removeNavigationFetch: @Sendable () -> Void = {
                MainActor.assumeIsolated {
                    contextManagerState(for: key).connection?
                        .removeNavigationFetch(
                            WebCore.SWServerConnectionIdentifier(serverConnectionRaw),
                            WebCore.FetchIdentifier(fetchRaw)
                        )
                }
            }
            if WTF.isMainThread() {
                removeNavigationFetch()
            } else {
                WTF.callOnMainThreadWithBlock(removeNavigationFetch)
            }
        }
    }

    @cxx
    @implementation
    func copyWorkers() -> WebCore.SWContextManager.WorkerProxyVector {
        snapshotWorkersImpl()
    }

    private func snapshotWorkers() -> [WebCore.ServiceWorkerThreadProxy] {
        let workers = snapshotWorkersImpl()
        var result: [WebCore.ServiceWorkerThreadProxy] = []
        result.reserveCapacity(workers.size())
        for index in 0..<workers.size() {
            result.append(workers[index].get())
        }
        return result
    }
}

#if ENABLE_REMOTE_INSPECTOR

// MARK: - ServiceWorkerDebuggable

private struct ServiceWorkerDebuggableState {
    var scopeURL: Swift.String
}

private let debuggableStates = StateTable<ServiceWorkerDebuggableState>()

extension WebCore.ServiceWorkerDebuggable {
    @cxx
    @implementation
    func initState(_ scopeURL: WTF.String) {
        let scopeURLString = sqliteSwiftString(scopeURL)
        debuggableStates.insert(for: m_swiftKey.toUInt64()) { ServiceWorkerDebuggableState(scopeURL: scopeURLString) }
    }

    @cxx
    @implementation
    func destroyState() {
        debuggableStates.remove(for: m_swiftKey.toUInt64())
    }

    @cxx
    @implementation
    public override func url() -> WTF.String {
        WTF.String(debuggableStates.withState(for: m_swiftKey.toUInt64()) { $0.scopeURL })
    }
}

#endif
