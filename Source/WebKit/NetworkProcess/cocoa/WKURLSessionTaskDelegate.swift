// Copyright (C) 2022 Apple Inc. All rights reserved.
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

/// The log WTF's signpost macros write to, so the delegate's signposts are the macros' own.
///
/// The same log (SystemTracing.h's `WTFSignpostLogHandle`, com.apple.WebKit/Signposts), name (`DataTask`), id (the
/// delegate's pointer), format strings and time argument. The macros' indirect branch is not taken: only
/// `initializeLogForwarding` sets `WTFSignpostIndirectLoggingEnabled`, and the network process never calls it.
private let dataTaskSignposter = OSSignposter(logHandle: WTFSignpostLogHandle())

/// The time WTF's macros pass as the `signpost.description:*_time` argument.
private func dataTaskSignpostTime() -> UInt64 {
    WTFCurrentContinuousTime(WTF.Seconds())
}

/// Sends a data task's received bytes to the UI process in one message.
///
/// The bytes go as one span of `data`'s bytes, as WTF's `span()` of an NSData gives them.
private func sendDataTaskData(_ connection: IPC.Connection, _ identifier: WebKit.DataTaskIdentifier, _ data: NSData) {
    // The bridge retains an immutable NSData, as URLSession's are, rather than copying its bytes.
    let bytes = data as Data
    guard !bytes.isEmpty else {
        // Safety: an empty span points at nothing.
        unsafe Messages.NetworkProcessProxy.sendDataTaskDidReceiveData(connection, 0, identifier, WTF.SpanUInt8())
        return
    }
    // Safety: the span views `bytes`, which lives until this function returns, and the send copies it into its encoder
    // before then; it is not empty, so its base address is not null.
    unsafe Messages.NetworkProcessProxy.sendDataTaskDidReceiveData(connection, 0, identifier, WTF.SpanUInt8(bytes.span))
}

/// The delegate of one task made for the API's data tasks (NetworkSessionCocoa's `dataTaskWithRequest`), which hands
/// each of the task's callbacks to the UI process.
///
/// Its callbacks arrive on the session's delegate queue, the main queue: main thread only, which Swift does not check.
// It conforms to NSURLSessionTaskDelegate, as the Objective-C class did, so `conformsToProtocol:` answers yes. The three
// task callbacks therefore carry the protocol's Swift names and types (URLRequest, (any Error)?); the data callbacks are
// not in that protocol and keep the Objective-C types. Each is spelled `@objc(<selector>)`: the selectors are unchanged.
@objc(WKURLSessionTaskDelegate)
final class WKURLSessionTaskDelegate: NSObject, URLSessionTaskDelegate, Sendable {
    private let identifier: WebKit.DataTaskIdentifier
    private let sessionID: PAL.SessionID
    /// The session's state, nil once its NetworkSessionCocoa is destroyed.
    private weak let sessionState: NetworkSessionCocoaState?

    init(task: URLSessionTask, identifier: WebKit.DataTaskIdentifier, session: WebKit.NetworkSessionCocoa) {
        self.identifier = identifier
        self.sessionID = session.sessionID()
        self.sessionState = session.state
        super.init()
        if WebKit.wtfSignpostsEnabled() {
            _ = dataTaskSignposter.beginInterval(
                "DataTask",
                id: dataTaskSignposter.makeSignpostID(from: self),
                """
                \(task.originalRequest?.httpMethod as NSString?, privacy: .public) \
                \(task.originalRequest?.url as NSURL?, privacy: .private) \
                \(dataTaskSignpostTime(), attributes: "signpost.description:begin_time")
                """
            )
        }
    }

    deinit {
        if WebKit.wtfSignpostsEnabled() {
            dataTaskSignposter.endInterval(
                "DataTask",
                .beginState(id: dataTaskSignposter.makeSignpostID(from: self)),
                " \(dataTaskSignpostTime(), attributes: "signpost.description:end_time")"
            )
        }
    }

    /// The UI process's connection, or nil once the session is destroyed.
    private func connection() -> IPC.Connection? {
        guard sessionState != nil else {
            return nil
        }
        return WebKit.networkProcessParentConnection()
    }

    @objc(URLSession:task:didReceiveChallenge:completionHandler:)
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        if WebKit.wtfSignpostsEnabled() {
            dataTaskSignposter.emitEvent(
                "DataTask",
                id: dataTaskSignposter.makeSignpostID(from: self),
                "received challenge \(dataTaskSignpostTime(), attributes: "signpost.description:event_time")"
            )
        }
        guard let connection = connection() else {
            completionHandler(.rejectProtectionSpace, nil)
            return
        }
        WebKit.sendDataTaskChallengeToUIProcess(connection, identifier, challenge, completionHandler)
    }

    @objc(URLSession:task:willPerformHTTPRedirection:newRequest:completionHandler:)
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        if WebKit.wtfSignpostsEnabled() {
            dataTaskSignposter.emitEvent(
                "DataTask",
                id: dataTaskSignposter.makeSignpostID(from: self),
                "redirect \(dataTaskSignpostTime(), attributes: "signpost.description:event_time")"
            )
        }
        guard let connection = connection() else {
            completionHandler(nil)
            return
        }
        Messages.NetworkProcessProxy.sendDataTaskWillPerformHTTPRedirection(
            connection,
            0,
            identifier,
            WebCore.ResourceResponse(response),
            WebCore.ResourceRequest(request),
            consuming: .init { allowed in
                completionHandler(allowed ? request : nil)
            }
        )
    }

    @objc(URLSession:dataTask:didReceiveResponse:completionHandler:)
    func didReceiveResponse(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        response: URLResponse,
        completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void
    ) {
        if WebKit.wtfSignpostsEnabled() {
            dataTaskSignposter.emitEvent(
                "DataTask",
                id: dataTaskSignposter.makeSignpostID(from: self),
                "received response headers \(dataTaskSignpostTime(), attributes: "signpost.description:event_time")"
            )
        }
        guard let connection = connection() else {
            completionHandler(.cancel)
            return
        }
        Messages.NetworkProcessProxy.sendDataTaskDidReceiveResponse(
            connection,
            0,
            identifier,
            WebCore.ResourceResponse(response),
            consuming: .init { allowed in
                completionHandler(allowed ? .allow : .cancel)
            }
        )
    }

    @objc(URLSession:dataTask:didReceiveData:)
    func didReceiveData(_ session: URLSession, dataTask: URLSessionDataTask, data: NSData) {
        WebKit.emitDataTaskReceivedBytesSignpost(self, data.length)
        guard let connection = connection() else {
            return
        }
        sendDataTaskData(connection, identifier, data)
    }

    /// Removes the finished task from its session.
    ///
    /// Runs on the session's delegate queue, the main queue (`delegateQueue: .main` in NetworkSessionCocoa+State.swift),
    /// where the Objective-C class dereferenced its session's WeakPtr. Main thread only, which Swift does not check.
    @objc(URLSession:task:didCompleteWithError:)
    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        if WebKit.wtfSignpostsEnabled() {
            dataTaskSignposter.emitEvent(
                "DataTask",
                id: dataTaskSignposter.makeSignpostID(from: self),
                """
                completed with error: \(Int32(error != nil ? 1 : 0)) \
                \(dataTaskSignpostTime(), attributes: "signpost.description:event_time")
                """
            )
        }
        guard let connection = connection() else {
            return
        }
        Messages.NetworkProcessProxy.sendDataTaskDidCompleteWithError(connection, 0, identifier, WebCore.ResourceError(error as NSError?))
        if sessionState != nil {
            WebKit.networkSessionCocoaForSessionID(sessionID)?.removeDataTask(identifier)
        }
    }
}

/// The delegate of a data task made for the API, for NetworkSessionCocoa's `dataTaskWithRequest`.
@_expose(Cxx)
func makeURLSessionTaskDelegate(
    _ task: URLSessionTask,
    _ identifier: WebKit.DataTaskIdentifier,
    _ session: WebKit.NetworkSessionCocoa
) -> NSObject {
    WKURLSessionTaskDelegate(task: task, identifier: identifier, session: session)
}

#endif
