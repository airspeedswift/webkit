// Copyright (C) 2021 Apple Inc. All rights reserved.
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

import WebKit_Platform_IPC

#if canImport(ObjectiveC)
import ObjectiveC
#endif

// Runs the body in an autorelease pool where there is one (the Apple platforms), and directly elsewhere.
private func withAutoreleasePool<Result>(_ body: () throws -> Result) rethrows -> Result {
    #if canImport(ObjectiveC)
    try autoreleasepool(invoking: body)
    #else
    try body()
    #endif
}

extension IPC.StreamConnectionWorkQueue {
    private var stateKey: UInt {
        UInt(identityForSwift())
    }

    @cxx
    @implementation
    func dispatchWorkItem(_ function: IPC.StreamConnectionWorkQueue.WorkItemArgument) {
        let queue = stateKey
        let shouldWakeUp = StreamConnectionWorkQueueLock.shared.withLock { queues -> Bool in
            dispatch(function, &queues[queue, default: StreamConnectionWorkQueueState()])
        }
        if shouldWakeUp {
            wakeUp()
        }
    }

    // With the lock held, for dispatchWorkItem; true if the processing thread is to be woken up.
    private func dispatch(
        _ function: IPC.StreamConnectionWorkQueue.WorkItemArgument,
        _ state: inout StreamConnectionWorkQueueState
    ) -> Bool {
        // Work dispatched while the work queue is stopping still runs. Work dispatched after it has stopped is dropped.
        if state.isStopped {
            return false
        }
        state.functions.append(function)
        if state.processingThread == nil {
            state.processingThread = createProcessingThread().get()
            return false
        }
        return true
    }

    @cxx
    @implementation
    func addStreamConnection(_ connection: IPC.StreamServerConnection) {
        let queue = stateKey
        let shouldWakeUp = StreamConnectionWorkQueueLock.shared.withLock { queues -> Bool in
            add(connection, &queues[queue, default: StreamConnectionWorkQueueState()])
        }
        if shouldWakeUp {
            wakeUp()
        }
    }

    // With the lock held, for addStreamConnection; true if the processing thread is to be woken up.
    private func add(_ connection: IPC.StreamServerConnection, _ state: inout StreamConnectionWorkQueueState) -> Bool {
        let identity = connection.identityForSwift()
        precondition(!state.connections.contains { $0.identityForSwift() == identity })
        state.connections.append(connection)
        if !shouldQuit() && state.processingThread == nil {
            state.processingThread = createProcessingThread().get()
            return false
        }
        return true
    }

    @cxx
    @implementation
    func removeStreamConnection(_ connection: IPC.StreamServerConnection) {
        let queue = stateKey
        let identity = connection.identityForSwift()
        // Released after the lock.
        var removed: IPC.StreamServerConnection?
        StreamConnectionWorkQueueLock.shared.withLock { queues in
            // FIXME: Mutate the state in place once a Dictionary _modify links under ThinLTO on Windows (undefined "_TC"
            // symbol). Until then the state is taken out, so that its connections are not copied, and put back.
            guard var state = queues.removeValue(forKey: queue) else {
                return
            }
            if let index = state.connections.firstIndex(where: { $0.identityForSwift() == identity }) {
                removed = state.connections.remove(at: index)
            }
            queues[queue] = state
        }
        assert(removed != nil)
        wakeUp()
    }

    @cxx
    @implementation
    func stopAndWait(_ cleanupFunction: IPC.StreamConnectionWorkQueue.WorkItemArgument) {
        let queue = stateKey
        var processingThread: WTF.Thread?
        // The cleanup function of an earlier stop, which this one replaces: released after the lock, since its
        // destructor may reach this table.
        var previousCleanupFunction: IPC.StreamConnectionWorkQueue.WorkItemArgument?
        StreamConnectionWorkQueueLock.shared.withLock { queues in
            stop(
                cleanupFunction,
                &queues[queue, default: StreamConnectionWorkQueueState()],
                &processingThread,
                &previousCleanupFunction
            )
        }
        previousCleanupFunction = nil
        guard let processingThread else {
            return
        }
        wakeUp()
        processingThread.waitForCompletion()
        // Released after the lock.
        var stoppedThread: WTF.Thread?
        StreamConnectionWorkQueueLock.shared.withLock { queues in
            // FIXME: Mutate the state in place once a Dictionary _modify links under ThinLTO on Windows (undefined "_TC"
            // symbol).
            if var state = queues[queue] {
                stoppedThread = state.processingThread.take()
                queues[queue] = state
            }
        }
        _ = stoppedThread
    }

    // With the lock held, for stopAndWait.
    private func stop(
        _ cleanupFunction: IPC.StreamConnectionWorkQueue.WorkItemArgument,
        _ state: inout StreamConnectionWorkQueueState,
        _ processingThread: inout WTF.Thread?,
        _ previousCleanupFunction: inout IPC.StreamConnectionWorkQueue.WorkItemArgument?
    ) {
        processingThread = state.processingThread
        if let processingThread {
            // The processing thread can't wait for itself, and a second stop at the same time would replace the cleanup
            // of the first, which returns before the thread ends.
            precondition(WTF.Thread.currentSingleton().uid() != processingThread.uid())
            precondition(!state.isStopping)
            state.isStopping = true
        }
        previousCleanupFunction = state.cleanupFunction.take()
        state.cleanupFunction = cleanupFunction
        setShouldQuit()
        if processingThread == nil {
            state.isStopped = true
        }
    }

    @cxx
    @implementation
    func isCurrent() -> Bool {
        let queue = stateKey
        return StreamConnectionWorkQueueLock.shared.withLock { queues -> Bool in
            guard let processingThread = queues[queue]?.processingThread else {
                return false
            }
            return processingThread.uid() == WTF.Thread.currentSingleton().uid()
        }
    }

    // In the processing thread's body: true once no function is left, with the cleanup function if there is one.
    private func takeCleanupFunctionIfIdle() -> (idle: Bool, cleanup: IPC.StreamConnectionWorkQueue.WorkItemArgument?) {
        let queue = stateKey
        return StreamConnectionWorkQueueLock.shared.withLock { queues in
            // FIXME: Mutate the state in place once a Dictionary _modify links under ThinLTO on Windows (undefined "_TC"
            // symbol).
            guard var state = queues[queue] else {
                return (true, nil)
            }
            guard state.functions.isEmpty else {
                return (false, nil)
            }
            state.isStopped = true
            let cleanup = state.cleanupFunction.take()
            queues[queue] = state
            return (true, cleanup)
        }
    }

    @cxx
    @implementation
    func eraseState() {
        let queue = stateKey
        // Released after the lock.
        var state: StreamConnectionWorkQueueState?
        StreamConnectionWorkQueueLock.shared.withLock { queues in
            state = queues.removeValue(forKey: queue)
        }
        precondition(state?.processingThread == nil)
    }
}

// The processing thread.
extension IPC.StreamConnectionWorkQueue {
    @cxx
    @implementation
    func runProcessingThread() {
        // A pass of the processing thread.
        func processStreams() {
            let messageLimit = 1000
            var hasMoreToProcess = false
            repeat {
                // Each pass drains its own pool.
                withAutoreleasePool {
                    let (functions, connections) = takeWork()
                    // The pass keeps its functions until the streams are dispatched.
                    defer { withExtendedLifetime(functions) {} }
                    for function in functions {
                        let work = function.take()
                        work()
                        function.restore(consuming: work)
                    }
                    hasMoreToProcess = false
                    for connection in connections {
                        let result =
                            unsafe connection.dispatchStreamMessages(messageLimit) // U5(processing thread): only its body calls this
                        hasMoreToProcess = result == IPC.StreamServerConnection.HasMoreMessages || hasMoreToProcess
                    }
                }
            } while hasMoreToProcess
        }

        while true {
            processStreams()
            if shouldQuit() {
                // Run the work dispatched while stopping, including the work that the work dispatches, until there is
                // none left. The cleanup function is the last work to run.
                while true {
                    processStreams()
                    let (idle, cleanup) = takeCleanupFunctionIfIdle()
                    if idle {
                        // stopAndWaitForCompletion() with no cleanup function stores a null one.
                        if let function = cleanup?.take(), Bool(fromCxx: function) {
                            function()
                        }
                        break
                    }
                }
                return
            }
            waitForWakeUp()
        }
    }

    // In processStreams: the functions and the connections come back for the loop after the lock.
    private func takeWork() -> (
        functions: [IPC.StreamConnectionWorkQueue.WorkItemArgument], connections: [IPC.StreamServerConnection]
    ) {
        let queue = stateKey
        return StreamConnectionWorkQueueLock.shared.withLock { queues in
            // FIXME: Mutate the state in place once a Dictionary _modify links under ThinLTO on Windows (undefined "_TC"
            // symbol).
            guard var state = queues[queue] else {
                return ([], [])
            }
            let work = (state.functions, state.connections)
            state.functions.removeAll()
            queues[queue] = state
            return work
        }
    }
}
