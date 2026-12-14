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

import Synchronization
internal import WebCore_Private.CurlSwiftBoundary

// What the main thread asks of the stream thread, run there in the order asked.
enum CurlStreamTask: Sendable {
    case open(streamID: UInt16, url: [UInt8], disableServerTrustEvaluation: Bool, localhostAlias: Bool)
    case send(streamID: UInt16, bytes: [UInt8])
    case close(streamID: UInt16)
}

// The WebSocket streams' thread: it opens, closes and sends as the main thread asks (CurlStreamScheduler.cpp, which
// keeps the streams' clients), and waits on the streams' sockets to receive and send. The thread runs while a stream
// is open or a task waits, and a task that comes after it ends starts a new one.
final class CurlStreamWorker: Sendable {
    static let shared = CurlStreamWorker()

    // FIXME: Make this private once a private type links under ThinLTO on Windows ("Invalid weak external").
    struct State {
        var runThread = false
        var tasks: [CurlStreamTask] = []
    }

    private let state = Mutex(State())
    // The stream thread, joined and replaced under its own lock, which the stream thread never takes.
    private let streamThread = Mutex<WebCore.CurlSchedulerThread?>(nil)

    private init() {}

    // MARK: Main thread

    func callOnStreamThread(_ task: CurlStreamTask) {
        state.withLock { $0.tasks.append(task) }
        startThreadIfNeeded()
    }

    private func startThreadIfNeeded() {
        streamThread.withLock { thread in
            if state.withLock({ $0.runThread }) {
                return
            }
            if let previousThread = thread {
                WebCore.curlWaitForCompletion(previousThread)
            }
            state.withLock { $0.runThread = true }
            thread = Self.createStreamThread()
        }
    }

    // Safe: the one start, under the thread's lock, once the last thread has ended; a second loop would use the
    // streams' easy handles from two threads.
    private static func createStreamThread() -> WebCore.CurlSchedulerThread {
        unsafe WebCore.curlCreateStreamThread()
    }

    // MARK: The stream thread

    // The thread's loop. The streams are its own, by stream identifier: no other thread reaches them.
    func run() {
        var streams: [UInt16: CurlStreamImpl] = [:]
        while true {
            let tasks = state.withLock { state in
                defer { state.tasks = [] }
                return state.tasks
            }
            for task in tasks {
                switch task {
                case .open(let streamID, let url, let disableServerTrustEvaluation, let localhostAlias):
                    streams[streamID] = CurlStreamImpl(
                        streamID: streamID,
                        url: url,
                        disableServerTrustEvaluation: disableServerTrustEvaluation,
                        localhostAlias: localhostAlias
                    )
                case .send(let streamID, let bytes):
                    streams[streamID]?.send(bytes)
                case .close(let streamID):
                    streams[streamID] = nil
                }
            }

            Self.transfer(streams.values)

            let hasStreams = !streams.isEmpty
            let isDone = state.withLock { state in
                guard !hasStreams, state.tasks.isEmpty else {
                    return false
                }
                state.runThread = false
                return true
            }
            if isDone {
                return
            }
        }
    }

    // Waits up to 20 ms for a stream's socket to be ready, then receives and sends on each socket that is.
    static func transfer(_ streams: Dictionary<UInt16, CurlStreamImpl>.Values) {
        var monitoredStreams: [CurlStreamImpl] = []
        var sockets: [curl_socket_t] = []
        var events: [UInt8] = []
        for stream in streams {
            guard let socket = stream.monitoredSocket() else {
                continue
            }
            monitoredStreams.append(stream)
            sockets.append(socket)
            events.append(stream.hasDataToSend ? CurlStreamImpl.writableEvent : 0)
        }

        waitForSockets(sockets, &events)

        for (stream, event) in zip(monitoredStreams, events) {
            stream.tryToTransfer(event)
        }
    }

    static func waitForSockets(_ sockets: borrowing [curl_socket_t], _ events: inout [UInt8]) {
        var eventSpan = events.mutableSpan
        WebCore.curlStreamWaitForSockets(sockets.span, &eventSpan)
    }
}

// The stream thread's body (curlCreateStreamThread), from C++, which alone makes the key.
@_expose(Cxx)
func curlStreamThreadMain(_ key: WebCore.CurlSwiftEntryKey) {
    CurlStreamWorker.shared.run()
}

/// Opens a stream on the stream thread.
///
/// FIXME: Receive the bytes as a Span once Swift can take a std::span safely (rdar://186723514).
@_expose(Cxx)
func curlStreamWorkerOpen(
    _ streamID: UInt16,
    _ url: CurlSpanConstByte,
    _ disableServerTrustEvaluation: Bool,
    _ localhostAlias: Bool
) {
    let url = unsafe Span<UInt8>(_unsafeCxxSpan: url)
    CurlStreamWorker.shared.callOnStreamThread(
        .open(
            streamID: streamID,
            url: curlStreamCopyBytes(url),
            disableServerTrustEvaluation: disableServerTrustEvaluation,
            localhostAlias: localhostAlias
        )
    )
}

/// Queues a copy of a message for the stream to send.
///
/// FIXME: Receive the bytes as a Span once Swift can take a std::span safely (rdar://186723514).
@_expose(Cxx)
func curlStreamWorkerSend(_ streamID: UInt16, _ data: CurlSpanConstByte) {
    let data = unsafe Span<UInt8>(_unsafeCxxSpan: data)
    CurlStreamWorker.shared.callOnStreamThread(.send(streamID: streamID, bytes: curlStreamCopyBytes(data)))
}

// Closes the stream, on the stream thread, after what was asked of it before.
@_expose(Cxx)
func curlStreamWorkerClose(_ streamID: UInt16) {
    CurlStreamWorker.shared.callOnStreamThread(.close(streamID: streamID))
}

func curlStreamCopyBytes(_ data: Span<UInt8>) -> [UInt8] {
    var bytes: [UInt8] = []
    bytes.reserveCapacity(data.count)
    for index in data.indices {
        bytes.append(data[index])
    }
    return bytes
}
