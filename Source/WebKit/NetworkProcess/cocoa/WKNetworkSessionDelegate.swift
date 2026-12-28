// Copyright (C) 2015-2025 Apple Inc. All rights reserved.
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
import Synchronization
import WebKit_Internal

/// The delegate of each of a NetworkSessionCocoa's `NSURLSession`s.
///
/// Its callbacks arrive on the main queue: main thread only, which Swift does not check.
// It conforms to no task, data or WebSocket delegate protocol: NSURLSession finds each callback by selector, and the callbacks are
// spelled `@objc(<selector>)` with the Objective-C types, so that no Foundation value type bridges on the way in.
@objc(WKNetworkSessionDelegate)
final class WKNetworkSessionDelegate: NSObject, Sendable, URLSessionDelegate {
    /// The session's state, nil once its NetworkSessionCocoa is destroyed.
    weak let sessionState: NetworkSessionCocoaState?
    let withCredentials: Bool
    private let taskMaps: SharedSessionTaskMaps
    private let isInvalidated = Atomic<Bool>(false)

    init(sessionState: NetworkSessionCocoaState, taskMaps: SharedSessionTaskMaps, withCredentials: Bool) {
        self.sessionState = sessionState
        self.taskMaps = taskMaps
        self.withCredentials = withCredentials
    }

    /// Stops this delegate reaching its session's tasks, as once its session is invalidated or its wrapper ends.
    func sessionInvalidated() {
        isInvalidated.store(true, ordering: .releasing)
    }

    /// Reads or changes the task maps it shares with its wrapper, or returns nil once the session is invalidated.
    func withTaskMaps<Result: Sendable>(_ body: (inout SessionTaskMaps) -> Result) -> Result? {
        if isInvalidated.load(ordering: .acquiring) {
            return nil
        }
        return taskMaps.withTaskMaps(body)
    }

    /// Main thread only, which Swift does not check.
    ///
    /// Do not send the result.
    func existingTask(_ task: URLSessionTask?) -> WebKit.NetworkDataTaskCocoa? {
        guard let task, let weakTask = withTaskMaps({ $0.dataTaskMap[task.taskIdentifier] }) ?? nil else {
            return nil
        }
        // The strong reference outlives the retain of the task returned.
        return withExtendedLifetime(weakTask.get()) { $0.get() }
    }

    /// Main thread only, which Swift does not check.
    ///
    /// Do not send the result.
    func existingWebSocketTask(_ task: URLSessionTask?) -> WebKit.WebSocketTask? {
        guard let task, let weakTask = withTaskMaps({ $0.webSocketDataTaskMap[task.taskIdentifier] }) ?? nil else {
            return nil
        }
        return withExtendedLifetime(weakTask.get()) { $0.get() }
    }

    /// Main thread only, which Swift does not check.
    ///
    /// Do not send the result.
    func networkSession(for task: URLSessionTask) -> WebKit.NetworkSessionCocoa? {
        if let networkDataTask = existingTask(task) {
            return WebKit.networkSessionCocoa(networkDataTask)
        }

        guard let maps = withTaskMaps({ ($0.downloadMap[task.taskIdentifier], $0.webSocketDataTaskMap[task.taskIdentifier]) }) else {
            return nil
        }
        if let downloadID = maps.0 {
            guard sessionState != nil, let sessionID = WebKit.downloadFor(downloadID)?.sessionID() else {
                return nil
            }
            return WebKit.networkSessionCocoaForSessionID(sessionID)
        }
        guard let webSocketTask = maps.1 else {
            return nil
        }
        return withExtendedLifetime(webSocketTask.get()) { $0.get()?.networkSession() }
    }
}

#endif
