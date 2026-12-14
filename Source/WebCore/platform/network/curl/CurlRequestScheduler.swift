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

// The scheduler's thread's isolation. The multi handle, the transfers in it and each request transfer's curl-side state
// are this actor's own, on the scheduler's executor, whose thread runs the tasks and jobs handed to it between polls.
// curl's callbacks run on that thread inside perform() and enter the actor through CurlActor.shared.assumeIsolated,
// which the executor's checkIsolated checks.
actor CurlActor {
    static let shared = CurlActor()

    nonisolated var unownedExecutor: UnownedSerialExecutor {
        unsafe CurlRequestScheduler.shared.asUnownedSerialExecutor()
    }

    // The transfers in the multi handle, by identifier.
    private var clientMaps: [WebCore.CurlTransferIdentifier: any CurlRequestSchedulerClient] = [:]
    // Each request transfer's curl-side state, by its identifier. Swift rejects reading the non-Sendable table from
    // outside the actor, and returning a state got from it to another isolation, so the states stay in the actor's.
    let requestStates = CurlRequestTransferStates()

    fileprivate func addTransfer(_ client: any CurlRequestSchedulerClient) {
        guard let identifier = client.setupTransfer(self) else {
            completeTransfer(client, CURLE_FAILED_INIT)
            return
        }
        multiAddHandle(identifier)
        assert(clientMaps[identifier] == nil)
        clientMaps[identifier] = client
    }

    fileprivate func removeTransfer(_ client: any CurlRequestSchedulerClient) {
        if let identifier = client.easyHandleIdentifier(self) {
            assert(clientMaps[identifier] != nil)
            clientMaps[identifier] = nil
            multiRemoveHandle(identifier)
        }
    }

    // The transfers curl has finished, completed and let go.
    fileprivate func completeDoneTransfers() {
        while let done = multiReadDone() {
            if let client = clientMaps[done.identifier] {
                completeTransfer(client, done.result)
            }
        }
    }

    private func completeTransfer(_ client: any CurlRequestSchedulerClient, _ result: CURLcode) {
        _ = CurlRequestScheduler.shared.finalizeTransfer(client) { scheduler in
            client.didCompleteTransfer(result, scheduler)
        }
    }

    // A transfer that lets its easy handle go itself, not through finalizeTransfer (a cancel the transfer completes, the
    // end of a multipart response), takes it out of the multi handle first, as the C++'s curl_easy_cleanup did. One the
    // scheduler finalized is out already, and this does nothing.
    func removeEasyHandle(_ identifier: WebCore.CurlTransferIdentifier) {
        multiRemoveHandle(identifier)
    }

    // MARK: The multi handle

    // The scheduler's thread's multi handle (CurlSwiftBoundary.h's curlMulti*), which only these members call. Each call
    // is unsafe, as a call from another thread would race with curl_multi_poll and curl_multi_perform; these are the
    // actor's, so every call is on the scheduler's thread.

    // Safe: on the scheduler's thread (the actor's isolation), which owns the multi handle.
    fileprivate func multiCreate() {
        unsafe WebCore.curlMultiCreate()
    }

    // Safe: on the scheduler's thread (the actor's isolation), which owns the multi handle.
    fileprivate func multiDestroy() {
        unsafe WebCore.curlMultiDestroy()
    }

    // curl reads a long, which is 32 bits on Windows: the value is truncated to it, as the C++'s conversion did.
    // Safe: on the scheduler's thread (the actor's isolation), which owns the multi handle.
    fileprivate func multiSetLong(_ option: CURLMoption, _ value: Int) {
        _ = unsafe WebCore.curlMultiSetLong(option, CLong(truncatingIfNeeded: value))
    }

    // Safe: on the scheduler's thread (the actor's isolation), which owns the multi handle.
    private func multiAddHandle(_ identifier: WebCore.CurlTransferIdentifier) {
        _ = unsafe WebCore.curlMultiAddHandle(identifier)
    }

    // Safe: on the scheduler's thread (the actor's isolation), which owns the multi handle.
    private func multiRemoveHandle(_ identifier: WebCore.CurlTransferIdentifier) {
        _ = unsafe WebCore.curlMultiRemoveHandle(identifier)
    }

    // Safe: on the scheduler's thread (the actor's isolation), which owns the multi handle.
    fileprivate func multiPoll(_ timeoutMS: Int32) {
        _ = unsafe WebCore.curlMultiPoll(timeoutMS)
    }

    // Safe: on the scheduler's thread (the actor's isolation), which owns the multi handle.
    fileprivate func multiPerform() {
        var activeCount: Int32 = 0
        while unsafe WebCore.curlMultiPerform(&activeCount) == CURLM_CALL_MULTI_PERFORM {}
    }

    // The next finished transfer, nil when none is left.
    // Safe: on the scheduler's thread (the actor's isolation), which owns the multi handle.
    private func multiReadDone() -> (identifier: WebCore.CurlTransferIdentifier, result: CURLcode)? {
        var identifier: WebCore.CurlTransferIdentifier = 0
        var result = CURLE_OK
        guard unsafe WebCore.curlMultiReadDone(&identifier, &result) else {
            return nil
        }
        return (identifier, result)
    }
}

// The transfers the scheduler drives. CurlRequestTransfer conforms. Each member runs in the scheduler actor's isolation.
protocol CurlRequestSchedulerClient: AnyObject, Sendable {
    // The easy handle's identifier once the transfer is set up, nil when it could not be.
    func setupTransfer(_ scheduler: isolated CurlActor) -> WebCore.CurlTransferIdentifier?
    // The identifier while the transfer has its easy handle, nil before it is set up and after it lets the handle go.
    func easyHandleIdentifier(_ scheduler: isolated CurlActor) -> WebCore.CurlTransferIdentifier?
    func didCompleteTransfer(_ result: CURLcode, _ scheduler: isolated CurlActor)
    func didCancelTransfer(_ scheduler: isolated CurlActor)
}

final class CurlRequestScheduler: SerialExecutor, Sendable {
    static let shared = CurlRequestScheduler(CurlContextSettings.shared)

    // FIXME: Make this private once a private type links under ThinLTO on Windows ("Invalid weak external").
    struct State {
        var runThread = false
        var taskQueue: [@Sendable (isolated CurlActor) -> Void] = []
        var jobs: [UnownedJob] = []
        // The transfers added and not yet finalized, which the scheduler keeps alive.
        var activeJobs: [ObjectIdentifier: any CurlRequestSchedulerClient] = [:]
    }

    private let state = Mutex(State())
    // The scheduler's thread's identifier, which it sets when it starts, and 0 before (thread identifiers start at 1).
    // Not in state: checkIsolated runs inside its lock, when a task passed to state.withLock starts.
    private let schedulerThreadIdentifier = Atomic<UInt32>(0)
    // The scheduler's thread, joined and replaced under its own lock, which the scheduler's thread never takes.
    private let schedulerThread = Mutex<WebCore.CurlSchedulerThread?>(nil)
    private let maxConnects: Int
    private let maxTotalConnections: Int
    private let maxHostConnections: Int

    private init(_ settings: CurlContextSettings) {
        maxConnects = settings.maxConnects
        maxTotalConnections = settings.maxTotalConnections
        maxHostConnections = settings.maxHostConnections
    }

    // MARK: Main thread

    func add(_ client: any CurlRequestSchedulerClient) {
        MainActor.assumeIsolated {
            startTransfer(client)
            startOrWakeUpThread()
        }
    }

    // False where the scheduler does not hold the transfer: it was never added, or it is already being completed.
    func cancel(_ client: any CurlRequestSchedulerClient) -> Bool {
        MainActor.assumeIsolated {
            cancelTransfer(client)
        }
    }

    func callOnWorkerThread(_ task: @escaping @Sendable (isolated CurlActor) -> Void) {
        state.withLock { $0.taskQueue.append(task) }
        startOrWakeUpThread()
    }

    // Queues the task without waking the thread, which runs it with the tasks of its next wake, as cancel() does.
    func callOnWorkerThreadAtNextWakeUp(_ task: @escaping @Sendable (isolated CurlActor) -> Void) {
        state.withLock { $0.taskQueue.append(task) }
    }

    // Once true, true for good: the thread runs until the process ends, as the C++ one did. Its stop when no job was left
    // (stopThreadIfNoMoreJobRunning) had been commented out since the multipart response support, and its other stop ran
    // only in the destructor of a scheduler the never-destroyed CurlContext owned.
    var isThreadStarted: Bool { state.withLock { $0.runThread } }

    private func startOrWakeUpThread() {
        if state.withLock({ $0.runThread }) {
            wakeUpThreadIfPossible()
            return
        }

        schedulerThread.withLock { thread in
            // Another caller started it meanwhile.
            if state.withLock({ $0.runThread }) {
                return
            }
            if let previousThread = thread {
                WebCore.curlWaitForCompletion(previousThread)
            }
            state.withLock { $0.runThread = true }
            // Safe: the one start, under this lock, once the last thread has ended; a second loop would share the multi
            // handle.
            thread = unsafe WebCore.curlCreateSchedulerThread()
        }
    }

    private func wakeUpThreadIfPossible() {
        _ = WebCore.curlMultiWakeUp()
    }

    // MARK: The scheduler's thread

    // The tasks run before the executor's jobs, so a job enqueued before a task can run after it: the two queues are not
    // ordered relative to each other, and nothing depends on an order between them.
    private func executeTasks(_ scheduler: isolated CurlActor) {
        let (taskQueue, jobs) = state.withLock { state in
            defer {
                state.taskQueue = []
                state.jobs = []
            }
            return (state.taskQueue, state.jobs)
        }
        for task in taskQueue {
            task(scheduler)
        }
        for job in jobs {
            // Safe: this is the executor's own thread, between polls, which is where the executor's jobs run.
            unsafe job.runSynchronously(on: asUnownedSerialExecutor())
        }
    }

    fileprivate func workerThread() {
        schedulerThreadIdentifier.store(WebCore.curlCurrentThreadIdentifier(), ordering: .releasing)
        // The thread is the actor's from here: its isolation is checked once, for the whole loop.
        CurlActor.shared.assumeIsolated { scheduler in
            runLoop(scheduler)
        }
    }

    private func runLoop(_ scheduler: isolated CurlActor) {
        scheduler.multiCreate()
        if maxConnects >= 0 {
            scheduler.multiSetLong(CURLMOPT_MAXCONNECTS, maxConnects)
        }
        scheduler.multiSetLong(CURLMOPT_MAX_TOTAL_CONNECTIONS, maxTotalConnections)
        scheduler.multiSetLong(CURLMOPT_MAX_HOST_CONNECTIONS, maxHostConnections)

        while state.withLock({ $0.runThread }) {
            executeTasks(scheduler)

            let selectTimeoutMS = Int32.max
            scheduler.multiPoll(selectTimeoutMS)

            scheduler.multiPerform()

            // check the curl messages indicating completed transfers
            // and free their resources
            scheduler.completeDoneTransfers()
        }

        scheduler.multiDestroy()
    }

    // MARK: Transfers

    private func startTransfer(_ client: any CurlRequestSchedulerClient) {
        state.withLock { state in
            state.activeJobs[ObjectIdentifier(client)] = client
            state.taskQueue.append { scheduler in
                scheduler.addTransfer(client)
            }
        }
    }

    private func cancelTransfer(_ client: any CurlRequestSchedulerClient) -> Bool {
        finalizeTransfer(client) { scheduler in
            client.didCancelTransfer(scheduler)
        }
    }

    fileprivate func finalizeTransfer(
        _ client: any CurlRequestSchedulerClient,
        _ completionHandler: @escaping @Sendable (isolated CurlActor) -> Void
    ) -> Bool {
        state.withLock { state in
            guard state.activeJobs.removeValue(forKey: ObjectIdentifier(client)) != nil else {
                return false
            }
            state.taskQueue.append { scheduler in
                scheduler.removeTransfer(client)
                completionHandler(scheduler)
                // The scheduler's reference to the transfer goes on the main thread, as the request's last
                // reference may be the scheduler's.
                CurlMainThreadHops.shared.callOnMainThread(.release(client))
            }
            return true
        }
    }

    // MARK: SerialExecutor

    func enqueue(_ job: consuming ExecutorJob) {
        let unownedJob = UnownedJob(job)
        state.withLock { $0.jobs.append(unownedJob) }
        startOrWakeUpThread()
    }

    func checkIsolated() {
        let threadIdentifier = schedulerThreadIdentifier.load(ordering: .acquiring)
        precondition(threadIdentifier == WebCore.curlCurrentThreadIdentifier(), "Not on the curl thread")
    }
}

// The scheduler's thread's body (curlCreateSchedulerThread), from C++, which alone makes the key. The scheduler is the
// shared one: no other is made.
@_expose(Cxx)
func curlSchedulerThreadMain(_ key: WebCore.CurlSwiftEntryKey) {
    CurlRequestScheduler.shared.workerThread()
}

// The tasks the curl Swift sends to the main thread, by hop identifier. C++ hops with the identifier only
// (curlCallOnMainThread) and calls back curlRunMainThreadHop on the main thread, which takes the task and runs it; a
// hop whose task is gone does nothing.
final class CurlMainThreadHops: Sendable {
    static let shared = CurlMainThreadHops()

    // What a hop does on the main thread: run a main-actor task, or let a value go there (the scheduler's reference
    // to a transfer, whose last reference may be it), which runs nothing on the main actor.
    enum HopTask: Sendable {
        case onMainActor(@MainActor @Sendable () -> Void)
        case release(any Sendable)
    }

    // FIXME: Make this private once a private type links under ThinLTO on Windows ("Invalid weak external").
    struct State {
        var nextHop: UInt64 = 1
        var tasks: [UInt64: HopTask] = [:]
    }

    private let state = Mutex(State())

    // Queued for the main thread, after what is queued there already.
    func callOnMainThread(_ task: HopTask) {
        let hop = state.withLock { state in
            let hop = state.nextHop
            state.nextHop += 1
            state.tasks[hop] = task
            return hop
        }
        WebCore.curlCallOnMainThread(hop)
    }

    // At once on the main thread, queued for it from any other.
    func ensureOnMainThread(_ task: @escaping @MainActor @Sendable () -> Void) {
        if WTF.isMainThread() {
            MainActor.assumeIsolated(task)
        } else {
            callOnMainThread(.onMainActor(task))
        }
    }

    fileprivate func take(_ hop: UInt64) -> HopTask? {
        state.withLock { $0.tasks.removeValue(forKey: hop) }
    }
}

// A hop's arrival on the main thread (curlCallOnMainThread), from C++, which alone makes the key.
@_expose(Cxx)
func curlRunMainThreadHop(_ hop: UInt64, _ key: WebCore.CurlSwiftEntryKey) {
    guard let task = CurlMainThreadHops.shared.take(hop) else {
        return
    }
    switch task {
    case .onMainActor(let operation):
        MainActor.assumeIsolated(operation)
    case .release:
        // The value goes with the task, here, on the main thread.
        break
    }
}
