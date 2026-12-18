// Copyright (C) 2017 Apple Inc. All rights reserved.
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

internal import WebCore_Private.Core.ExceptionData
public import WebCore_Private.Core.SWServer
internal import WebCore_Private.Core.SWServerToContextConnection
internal import WebCore_Private.Core.SWServerWorker
internal import WebCore_Private.Core.ServiceWorkerClientData
internal import WebCore_Private.Core.ServiceWorkerClientQueryOptions
internal import WebCore_Private.Core.ServiceWorkerContextData
internal import WebCore_Private.Core.ServiceWorkerJobDataIdentifier
internal import WebCore_Private.Core.ServiceWorkerTypes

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

extension WebCore.SWServerToContextConnection {
    /// Tells the worker that its script context failed to start.
    @cxx
    @implementation
    public func scriptContextFailedToStart(
        _ jobDataIdentifier: WebCore.OptionalServiceWorkerJobDataIdentifier,
        _ serviceWorkerIdentifier: WebCore.ServiceWorkerIdentifier,
        _ message: WTF.String
    ) {
        WebCore.SWServerWorker.existingWorkerWeakForIdentifier(serviceWorkerIdentifier).get()?
            .scriptContextFailedToStart(jobDataIdentifier, message)
    }

    /// Tells the worker that its script context started.
    @cxx
    @implementation
    public func scriptContextStarted(
        _ jobDataIdentifier: WebCore.OptionalServiceWorkerJobDataIdentifier,
        _ serviceWorkerIdentifier: WebCore.ServiceWorkerIdentifier,
        _ doesHandleFetch: Bool
    ) {
        WebCore.SWServerWorker.existingWorkerWeakForIdentifier(serviceWorkerIdentifier).get()?
            .scriptContextStarted(jobDataIdentifier, doesHandleFetch)
    }

    /// Tells the worker that its install event finished.
    @cxx
    @implementation
    public func didFinishInstall(
        _ jobDataIdentifier: WebCore.OptionalServiceWorkerJobDataIdentifier,
        _ serviceWorkerIdentifier: WebCore.ServiceWorkerIdentifier,
        _ wasSuccessful: Bool
    ) {
        WebCore.SWServerWorker.existingWorkerWeakForIdentifier(serviceWorkerIdentifier).get()?
            .didFinishInstall(jobDataIdentifier, wasSuccessful)
    }

    /// Tells the worker that its activate event finished.
    @cxx
    @implementation
    public func didFinishActivation(_ serviceWorkerIdentifier: WebCore.ServiceWorkerIdentifier) {
        WebCore.SWServerWorker.existingWorkerWeakForIdentifier(serviceWorkerIdentifier).get()?.didFinishActivation()
    }

    /// Tells the worker whether it has pending events.
    @cxx
    @implementation
    public func setServiceWorkerHasPendingEvents(_ serviceWorkerIdentifier: WebCore.ServiceWorkerIdentifier, _ hasPendingEvents: Bool) {
        WebCore.SWServerWorker.existingWorkerWeakForIdentifier(serviceWorkerIdentifier).get()?.setHasPendingEvents(hasPendingEvents)
    }

    /// Tells the worker that its context terminated.
    @cxx
    @implementation
    public func workerTerminated(_ serviceWorkerIdentifier: WebCore.ServiceWorkerIdentifier) {
        WebCore.SWServerWorker.existingWorkerWeakForIdentifier(serviceWorkerIdentifier).get()?.contextTerminated()
    }

    /// Stores an imported script of the worker.
    @cxx
    @implementation
    public func setScriptResource(
        _ serviceWorkerIdentifier: WebCore.ServiceWorkerIdentifier,
        _ scriptURL: WTF.URL,
        _ script: WebCore.SWServerToContextConnection.ImportedScriptArgument
    ) {
        WebCore.SWServerWorker.existingWorkerWeakForIdentifier(serviceWorkerIdentifier).get()?
            .setScriptResource(consuming: scriptURL, consuming: script.take())
    }

    /// Tells the worker that it failed its heartbeat check.
    @cxx
    @implementation
    public func didFailHeartBeatCheck(_ identifier: WebCore.ServiceWorkerIdentifier) {
        WebCore.SWServerWorker.existingWorkerWeakForIdentifier(identifier).get()?.didFailHeartBeatCheck()
    }

    /// Tells the worker whether a web inspector is attached to it.
    @cxx
    @implementation
    public func setAsInspected(_ identifier: WebCore.ServiceWorkerIdentifier, _ isInspected: Bool) {
        WebCore.SWServerWorker.existingWorkerWeakForIdentifier(identifier).get()?.setAsInspected(isInspected)
    }

    func registrableDomainValue() -> WebCore.RegistrableDomain { registrableDomainCopy() }

    @cxx
    @implementation
    func terminateWhenPossible() -> Bool {
        m_shouldTerminateWhenPossible = true
        guard let server = server() else { return true }
        return !server.hasRunningWorkerWithPendingEvents(registrableDomainValue())
    }

    /// Implements `matchAll(_:_:_:)`.
    @cxx
    @implementation
    public func matchAll(
        _ serviceWorkerIdentifier: WebCore.ServiceWorkerIdentifier,
        _ options: WebCore.ServiceWorkerClientQueryOptions,
        _ callback: WebCore.SWServerToContextConnection.MatchAllCallbackArgument
    ) {
        guard let worker = WebCore.SWServerWorker.existingWorkerWeakForIdentifier(serviceWorkerIdentifier).get() else {
            var handler = callback.take()
            handler(consuming: WebCore.ServiceWorkerClientDataVector())
            return
        }
        worker.matchAll(options, callback)
    }

    /// Implements `findClientByVisibleIdentifier(_:_:_:)`.
    @cxx
    @implementation
    public func findClientByVisibleIdentifier(
        _ serviceWorkerIdentifier: WebCore.ServiceWorkerIdentifier,
        _ clientIdentifier: WTF.String,
        _ callback: WebCore.FindClientCallbackArgument
    ) {
        if let worker = WebCore.SWServerWorker.existingWorkerWeakForIdentifier(serviceWorkerIdentifier).get() {
            worker.findClientByVisibleIdentifier(clientIdentifier, callback)
        } else {
            var handler = callback.take()
            handler(consuming: WebCore.OptionalServiceWorkerClientData())
        }
    }

    /// Implements `claim(_:_:)`.
    @cxx
    @implementation
    public func claim(
        _ serviceWorkerIdentifier: WebCore.ServiceWorkerIdentifier,
        _ callback: WebCore.SWServerToContextConnection.ClaimCallbackArgument
    ) {
        let worker = WebCore.SWServerWorker.existingWorkerWeakForIdentifier(serviceWorkerIdentifier).get()
        let server = worker?.server()
        var handler = callback.take()
        if let server, let worker {
            handler(consuming: server.claim(worker))
        } else {
            handler(consuming: WebCore.OptionalExceptionData())
        }
    }
}
