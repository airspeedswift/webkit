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

#if WTF_PLATFORM_COCOA

import Foundation
import WebKit_Internal
import os

/// The session wrapper whose task map holds a web socket task, held weakly, and whether the task has reported its
/// handshake request, received its close and received its connection.
///
/// The wrapper is gone, and the lookup gives nil, once its session set went away.
private struct WebSocketTaskState: Sendable {
    weak var sessionWrapper: SessionWrapper?
    var didReportHandshakeRequest = false
    var receivedDidClose = false
    var receivedDidConnect = false
}

/// WebCore::ThreadableWebSocketChannel::CloseEventCodeAbnormalClosure (WebSocketTaskCocoa.mm asserts it).
let closeEventCodeAbnormalClosure: UInt16 = 1006

private let webSocketTaskStates = StateTable<WebSocketTaskState>()

/// The channel's handlers, which `SWIFT_PRIVATE_FILEID` makes reachable only from this file.
///
/// A nil response or request is passed on as nil (`ResourceResponse { nil }`, `ResourceRequest { nil }`).
extension WebKit.NetworkSocketChannel {
    fileprivate func receivedText(_ text: Swift.String) {
        didReceiveText(WTF.String(text as NSString))
    }

    fileprivate func receivedHandshakeResponse(_ response: URLResponse?) {
        didReceiveHandshakeResponse(consuming: WebCore.ResourceResponse(response))
    }

    fileprivate func sentHandshakeRequest(_ request: URLRequest?) {
        didSendHandshakeRequest(consuming: WebCore.ResourceRequest(request))
    }

    fileprivate func receivedMessageError(_ error: any Error) {
        didReceiveMessageError(consuming: WTF.String((error as NSError).localizedDescription as NSString))
    }

    fileprivate func connected(_ subprotocol: WTF.String, _ extensions: WTF.String) {
        didConnect(subprotocol, extensions)
    }

    fileprivate func closed(_ code: UInt16, _ reason: WTF.String) {
        didClose(code, reason)
    }
}

extension WebKit.WebSocketTask {
    /// The wrapper of the session the task was made on, or nil if that wrapper is gone.
    fileprivate var sessionWrapper: SessionWrapper? {
        webSocketTaskStates.withState(for: swiftKey()) { $0.sessionWrapper } ?? nil
    }

    /// Finds the session wrapper the task's URL session task was made on: the page's session with credential storage,
    /// the one `networkSessionCocoaWebSocketURLSession` gave the constructor's caller.
    @cxx
    @implementation
    func initializeState(_ networkSession: WebKit.NetworkSessionCocoa, _ pageID: WebKit.OptionalWebPageProxyIdentifier) {
        let sessionWrapper = networkSession.state.sessionSet(for: pageID).sessionWithCredentialStorage
        // networkSessionCocoaWebSocketURLSession made the task on this wrapper's session, from the same lookup.
        assert(sessionWrapper.session != nil)
        webSocketTaskStates.insert(for: swiftKey()) { WebSocketTaskState(sessionWrapper: sessionWrapper) }
    }

    @cxx
    @implementation
    static func destroyState(_ swiftKey: UInt64) {
        _ = webSocketTaskStates.take(for: swiftKey)
    }

    /// The URL session task's identifier, or zero without a task.
    @cxx
    @implementation
    func identifier() -> UInt64 {
        UInt64(UInt(bitPattern: task()?.taskIdentifier ?? 0))
    }

    /// Whether a worker opened the socket, as the constructor's caller said.
    @cxx
    @implementation
    func isInitiatedByWorker() -> Bool {
        m_isInitiatedByWorker == .Yes
    }

    /// The SDK's task, which the constructor was given as a web socket task, or nil if the session that makes it was
    /// gone, in which case each use here (`?.`) does nothing.
    private var webSocketTask: URLSessionWebSocketTask? {
        task() as? URLSessionWebSocketTask
    }

    /// Reads messages until the connection fails or closes, each from the SDK's callback.
    @cxx
    @implementation
    func readNextMessage() {
        let weakThis = WebKit.webSocketTaskWeakPtr(self)
        webSocketTask?
            .receive { result in
                guard let task = withExtendedLifetime(weakThis.get(), { $0.get() }) else {
                    return
                }
                if case .failure(let error) = result {
                    // If the close code is not zero, we are closing the connection and didClose will be called for us.
                    if (task.webSocketTask?.closeCode.rawValue ?? 0) != 0 {
                        return
                    }
                    if !task.state({ $0.receivedDidConnect }) {
                        task.reportHandshakeRequest()
                        // ResourceResponse::isNull() is true exactly for a nil NSURLResponse, so a non-nil response is sent.
                        if let response = task.webSocketTask?.response {
                            task.channel()?.receivedHandshakeResponse(response)
                        }
                    }
                    task.channel()?.receivedMessageError(error)
                    // A non-null empty reason.
                    task.didClose(closeEventCodeAbnormalClosure, WTF.String("" as NSString))
                    return
                }
                if case .success(let message) = result {
                    switch message {
                    case .string(let text):
                        task.channel()?.receivedText(text)
                    case .data(let data):
                        task.channelDidReceiveBinaryData(data as NSData as CFData)
                    @unknown default:
                        break
                    }
                }
                task.readNextMessage()
            }
    }

    private func state<Result: Sendable>(_ read: (inout WebSocketTaskState) -> Result) -> Result {
        webSocketTaskStates.withState(for: swiftKey(), read)
    }

    @cxx
    @implementation
    func reportHandshakeRequest() {
        let didReport = state { state in
            let didReport = state.didReportHandshakeRequest
            state.didReportHandshakeRequest = true
            return didReport
        }
        if didReport {
            return
        }
        // currentRequest can omit headers added while composing a WebSocket handshake.
        // Prefer the transaction request, which represents the request sent by the loader.
        let request = webSocketTask?._incompleteTaskMetrics.transactionMetrics.last?.request ?? webSocketTask?.currentRequest
        channel()?.sentHandshakeRequest(request)
    }

    @cxx
    @implementation
    func didConnect(_ webSocketProtocol: WTF.String) {
        reportHandshakeRequest()

        var extensionsValue = WTF.String()
        let response = webSocketTask?.response
        if let httpResponse = response as? HTTPURLResponse,
            let value = httpResponse.value(forHTTPHeaderField: "Sec-WebSocket-Extensions")
        {
            extensionsValue = WTF.String(value)
        }

        state { $0.receivedDidConnect = true }
        channel()?.connected(webSocketProtocol, extensionsValue)
        // A null response is sent as a null ResourceResponse.
        channel()?.receivedHandshakeResponse(response)
    }

    @cxx
    @implementation
    func didClose(_ code: UInt16, _ reason: WTF.String) {
        if state({ $0.receivedDidClose }) {
            return
        }
        reportHandshakeRequest()
        state { $0.receivedDidClose = true }
        channel()?.closed(code, reason)
    }

    /// Sends a text message, and calls the handler once the SDK has sent it.
    ///
    /// C++ calls this without an isolation check; its callers are on the main thread.
    @MainActor
    @cxx
    @implementation
    func sendTextMessage(_ text: CFString, _ completion: WebKit.WebSocketTaskVoidHandlerArgument) {
        send(.string(text as Swift.String), completion)
    }

    /// Sends a binary message, and calls the handler once the SDK has sent it.
    ///
    /// C++ calls this without an isolation check; its callers are on the main thread.
    @MainActor
    @cxx
    @implementation
    func sendBinaryMessage(_ data: CFData, _ completion: WebKit.WebSocketTaskVoidHandlerArgument) {
        send(.data(data as NSData as Data), completion)
    }

    /// Calls the handler inside the SDK's completion, once the SDK has sent the message.
    ///
    /// The SDK's block holds the handler. If the SDK releases its block uncalled, the handler is destroyed uncalled.
    /// The callers are the IPC message handlers of NetworkSocketChannel, on the network process's main thread.
    @MainActor
    private func send(_ message: URLSessionWebSocketTask.Message, _ completion: WebKit.WebSocketTaskVoidHandlerArgument) {
        let handler = MainThreadVoidHandler(completion)
        webSocketTask?
            .send(message) { _ in
                // Safety: the session's delegate queue, the main queue (SessionWrapper.initialize), runs its tasks'
                // completion handlers.
                MainActor.assumeIsolated {
                    handler.call()
                }
            }
    }

    @cxx
    @implementation
    func cancel() {
        task()?.cancel()
    }

    @cxx
    @implementation
    func resume() {
        task()?.resume()
    }

    /// Closes the connection with a code and a reason.
    @cxx
    @implementation
    func close(_ code: Int32, _ reason: WTF.String) {
        guard let task = webSocketTask else {
            return
        }
        var closeCode = Int(code)
        // ThreadableWebSocketChannel::CloseEventCodeNotSpecified, which WebSocketTaskCocoa.mm pins.
        if closeCode == -1 {
            closeCode = URLSessionWebSocketTask.CloseCode.invalid.rawValue
        }
        let reasonData = Data(reason.description.utf8)
        // The imported enum keeps any raw value, so custom codes reach the SDK unchanged.
        guard let sdkCloseCode = URLSessionWebSocketTask.CloseCode(rawValue: closeCode) else {
            preconditionFailure("The SDK's close code keeps every raw value.")
        }
        if task.responds(to: #selector(URLSessionWebSocketTask._sendCloseCode(_:reason:))) {
            task._sendCloseCode(sdkCloseCode, reason: reasonData)
            return
        }
        task.cancel(with: sdkCloseCode, reason: reasonData)
    }
}

/// Adds the handshake's protocol and privacy attributes to the request that `createWebSocketTask` builds.
private func networkSessionCocoaPrepareWebSocketRequest(
    _ request: NSMutableURLRequest,
    _ webSocketProtocol: WTF.String,
    _ advancedPrivacyProtections: UInt16,
    _ isAppInitiated: Bool,
    _ allowPrivacyProxy: Bool,
    _ failClosedForUnreachableNonMainHosts: Bool,
    _ networkSession: WebKit.NetworkSessionCocoa
) {
    // rdar://problem/68057031: explicitly disable sniffing for WebSocket handshakes.
    request._setProperty(false as NSNumber, forKey: _kCFURLConnectionPropertyShouldSniff as Swift.String)

    networkDataTaskCocoaEnableAdvancedPrivacyProtections(request, advancedPrivacyProtections)

    if !webSocketProtocol.isNull() {
        request.addValue(webSocketProtocol.description, forHTTPHeaderField: "Sec-WebSocket-Protocol")
    }

    #if ENABLE_APP_PRIVACY_REPORT
    if !isAppInitiated {
        request.attribution = .user
    }
    networkSession.appPrivacyReportTestingData().didLoadAppInitiatedRequest(request.attribution == .developer)
    #endif

    if !allowPrivacyProxy {
        request._prohibitPrivacyProxy = true
    }

    if failClosedForUnreachableNonMainHosts {
        request._privacyProxyFailClosedForUnreachableNonMainHosts = true
    }
}

/// The origin's host, copied.
private func topOriginHost(_ origin: borrowing WebCore.SecurityOriginData) -> WTF.String {
    #if compiler(>=6.2) && hasFeature(ImportUnsafeCxxMethodsAsAlwaysUnsafe)
    unsafe origin.host().pointee // copied out while the caller holds the origin
    #else
    unsafe origin.__hostUnsafe().pointee // copied out while the caller holds the origin
    #endif
}

/// `StringView == StringView` of two hosts, as WTF strings (a null and an empty string are equal; no Swift.String
/// transit, which would compare by Unicode canonical equivalence).
private func hostsEqual(_ a: WTF.String, _ b: WTF.String) -> Bool {
    (a.isEmpty() && b.isEmpty()) || a == b
}

/// The request's URL, copied.
private func requestURL(_ request: WebCore.ResourceRequest) -> WTF.URL {
    #if compiler(>=6.2) && hasFeature(ImportUnsafeCxxMethodsAsAlwaysUnsafe)
    unsafe request.url().pointee // copied out while the caller holds the request
    #else
    unsafe request.__urlUnsafe().pointee // copied out while the caller holds the request
    #endif
}

/// The request's first party for cookies, copied.
private func requestFirstPartyForCookies(_ request: WebCore.ResourceRequest) -> WTF.URL {
    #if compiler(>=6.2) && hasFeature(ImportUnsafeCxxMethodsAsAlwaysUnsafe)
    unsafe request.firstPartyForCookies().pointee // copied out while the caller holds the request
    #else
    unsafe request.__firstPartyForCookiesUnsafe().pointee // copied out while the caller holds the request
    #endif
}

extension WebKit.NetworkSessionCocoa {
    /// Makes the web socket task of a page's handshake request on the page's session with credential storage, or
    /// nothing if the request has no URL.
    @cxx
    @implementation
    override func createWebSocketTask(
        _ webPageProxyID: WebKit.WebPageProxyIdentifier,
        _ frameID: WebKit.OptionalFrameIdentifier,
        _ pageID: WebKit.OptionalPageIdentifier,
        _ channel: WebKit.NetworkSocketChannel,
        _ requestIn: WebCore.ResourceRequest,
        _ webSocketProtocol: WTF.String,
        _ clientOrigin: WebCore.ClientOrigin,
        _ hadMainFrameMainResourcePrivateRelayed: Bool,
        _ allowPrivacyProxy: Bool,
        _ advancedPrivacyProtections: WebKit.AdvancedPrivacyProtectionsOptionSet,
        _ storedCredentialsPolicy: WebCore.StoredCredentialsPolicy,
        _ isInitiatedByWorker: WebCore.IsInitiatedByWorker
    ) -> WebKit.WebSocketTaskRefPtr {
        var request = requestIn
        if WebCore.RegistrableDomain(requestFirstPartyForCookies(request)).isEmpty()
            && !WebKit.NetworkSessionCocoa.allowsLegacyCookieAccessFromFileURL(request)
        {
            request.setAllowCookies(false)
        }

        assert(!request.hasHTTPHeaderField(.SecWebSocketProtocol))
        guard let nsRequest = request.nsURLRequest(WebCore.DoNotUpdateHTTPBody), nsRequest.url != nil,
            let mutableRequest = (nsRequest as NSURLRequest).mutableCopy() as? NSMutableURLRequest
        else {
            return WebKit.WebSocketTaskRefPtr()
        }

        #if ENABLE_OPT_IN_PARTITIONED_COOKIES && CFN_COOKIE_ACCEPTS_POLICY_PARTITION
        if let storageSession = networkStorageSession(), storageSession.isOptInCookiePartitioningEnabled() {
            // Safety: the network process's main thread makes web socket tasks, the thread the main actor runs on.
            let shouldRelax = MainActor.assumeIsolated {
                WebKit.NetworkProcess.singleton()
                    .shouldRelaxThirdPartyCookieBlockingForPage(
                        WebKit.OptionalWebPageProxyIdentifier(webPageProxyID)
                    )
            }
            let decision = storageSession.thirdPartyCookieBlockingDecisionForRequest(
                request,
                frameID,
                WebKit.OptionalWebPageProxyIdentifier(webPageProxyID),
                shouldRelax,
                WebKit.NetworkSession.isRequestToKnownCrossSiteTracker(request),
                false,
                false
            )
            WebKit.networkSessionCocoaSetAllowOnlyPartitionedCookies(mutableRequest, decision == .AllExceptPartitioned)
        }
        #endif

        let topOrigin = clientOrigin.topOrigin
        let topHost = topOriginHost(topOrigin)
        networkSessionCocoaPrepareWebSocketRequest(
            mutableRequest,
            webSocketProtocol,
            advancedPrivacyProtections.toRaw(),
            request.isAppInitiated(),
            allowPrivacyProxy,
            hadMainFrameMainResourcePrivateRelayed || hostsEqual(requestURL(request).host().toString(), topHost),
            self
        )

        // Without a session there is no task, and both go to the helper as nil.
        let session = state.sessionSet(for: WebKit.OptionalWebPageProxyIdentifier(webPageProxyID)).sessionWithCredentialStorage.session
        let task = session?.webSocketTask(with: mutableRequest as URLRequest)

        // Although the WebSocket protocol allows full 64-bit lengths, Chrome and Firefox limit the length to 2^63 - 1.
        // Use NSIntegerMax instead of 2^63 - 1 for 32-bit systems.
        task?.maximumMessageSize = Int.max

        return WebKit.networkSessionCocoaMakeWebSocketTask(
            channel,
            webPageProxyID,
            frameID,
            pageID,
            request,
            clientOrigin,
            task,
            storedCredentialsPolicy,
            isInitiatedByWorker
        )
    }

    @cxx
    @implementation
    override func addWebSocketTask(_ task: WebKit.WebSocketTask) {
        guard let sessionWrapper = task.sessionWrapper else {
            preconditionFailure("A web socket task is added to the session it was made on.")
        }
        let (isNewEntry, count) = sessionWrapper.withTaskMaps { maps in
            let identifier = Int(task.identifier())
            let isNewEntry = maps.webSocketDataTaskMap[identifier] == nil
            maps.webSocketDataTaskMap[identifier] = WebKit.webSocketTaskWeakPtr(task)
            return (isNewEntry, maps.webSocketDataTaskMap.count)
        }
        precondition(isNewEntry)
        networkSessionLog.log("NetworkSessionCocoa::addWebSocketTask, web socket count is \(count)")
    }

    @cxx
    @implementation
    override func removeWebSocketTask(_ task: WebKit.WebSocketTask) {
        // The task's session wrapper, with its map, is gone if its session set went away.
        if let sessionWrapper = task.sessionWrapper {
            let remaining = sessionWrapper.withTaskMaps { maps in
                maps.webSocketDataTaskMap.removeValue(forKey: Int(task.identifier())) != nil ? maps.webSocketDataTaskMap.count : nil
            }
            precondition(remaining != nil)
            networkSessionLog.log("NetworkSessionCocoa::removeWebSocketTask, web socket count is \(remaining ?? 0)")
        }

        // The wrapper of a session that a proxy change replaced may have been waiting for this task.
        state.removeFinishedReplacedSessionWrappers()
    }
}

#endif
