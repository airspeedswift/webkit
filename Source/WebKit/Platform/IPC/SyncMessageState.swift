// Copyright (C) 2010-2016 Apple Inc. All rights reserved.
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
import WebKit_Platform_IPC

/// A dispatcher as a dictionary key, by its identity.
struct SyncMessageStateDispatcherKey: Hashable {
    let dispatcher: IPC.SyncMessageStateDispatcher

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.dispatcher == rhs.dispatcher
    }

    func hash(into hasher: inout Swift.Hasher) {
        hasher.combine(dispatcher.hash())
    }
}

struct WeakSyncMessageState {
    weak var state: SyncMessageState?
    let serial: UInt64
}

/// Each dispatcher's SyncMessageState, behind its lock.
///
/// The key holds the dispatcher until its state's deinit has removed the entry. SyncMessageStatesLock names the threads
/// that reach it.
///
/// Lock order: this lock, then a state's queues, which only getOrCreate takes, on a state no other thread can reach yet.
private let syncMessageStates = SyncMessageStatesLock()
private let syncMessageStateSerials = Atomic<UInt64>(0)
private let nextIncomingMessageIdentifier = Atomic<UInt64>(1)

/// A message queued for dispatch while its dispatcher waits for a sync reply, with its connection.
///
/// The null entry has no connection and a null message.
struct ConnectionAndIncomingMessage: ~Copyable, MessageRingElement {
    private var target: IPC.Connection?
    var message: ReceivedDecoder
    private(set) var identifier: UInt64

    init() {
        target = nil
        message = ReceivedDecoder()
        identifier = 0
    }

    static func null() -> Self { Self() }

    func isNull() -> Bool {
        target == nil && message.isNull()
    }

    func isFor(_ connectionIdentifier: UInt64) -> Bool {
        target?.uniqueID().toUInt64() == connectionIdentifier
    }

    mutating func set(_ connection: consuming IPC.Connection) {
        precondition(target == nil)
        target = connection
        identifier = nextIncomingMessageIdentifier.wrappingAdd(1, ordering: .relaxed).oldValue
    }

    /// Dispatches the message on the connection's dispatcher thread, leaving the entry null; a null entry dispatches
    /// nothing.
    fileprivate mutating func dispatch() {
        guard let target = target.take() else {
            return
        }
        let decoder = message.take()
        // Only dispatchMessagesBeingDispatched calls dispatch(), on the dispatcher whose SyncMessageState queued the
        // entry.
        unsafe target.dispatchMessageFromSyncState(decoder) // U5(dispatcher): see above
    }
}

/// Whether a connection's dispatchSyncStateMessages is scheduled, and whether its async messages then go to its
/// SyncMessageState too, which only a scheduled connection's can.
enum SyncStateScheduling: UInt8, AtomicRepresentable {
    case idle
    case scheduled
    case scheduledDispatchingAllMessages
}

/// A connection's scheduling by its bound SyncMessageState, which only its ConnectionState holds.
struct SyncStateBinding: ~Copyable, Sendable {
    /// The bound SyncMessageState's scheduling of this connection.
    ///
    /// Guarded, with syncStateSerial, by the state's queues lock: relaxed loads and stores inside queues.withLock only.
    let syncStateScheduling = Atomic<SyncStateScheduling>(.idle)
    /// The serial of the SyncMessageState the scheduling belongs to; 0 if never bound.
    let syncStateSerial = Atomic<UInt64>(0)
}

/// What SyncMessageState.processIncomingMessage did with a message.
enum SyncMessageQueueResult: Sendable {
    /// Not one to dispatch while waiting for a sync reply; the caller queues it as an incoming message.
    case notQueued
    /// Queued, with dispatchSyncStateMessages already scheduled.
    case queued
    /// Queued; the caller schedules dispatchSyncStateMessages.
    case queuedSchedulingDispatch
}

/// The queues of a SyncMessageState, behind its lock; SyncMessageStateQueuesLock names the threads that reach them.
///
/// An entry leaves them only by swap with a null entry.
struct SyncMessageStateQueues: ~Copyable {
    var toDispatch = MessageRing<ConnectionAndIncomingMessage>(capacity: 16)
    var beingDispatched = MessageRing<ConnectionAndIncomingMessage>(capacity: 16)

    init() {
    }
}

@available(*, unavailable)
extension SyncMessageStateQueues: Sendable {
}

/// A binary semaphore: signals made before a wait collapse into one wake-up.
// FIXME: Make this private once a private type links under ThinLTO on Windows ("Invalid weak external").
struct MachBinarySemaphore: ~Copyable, Sendable {
    private let didSignal = Atomic<Bool>(false)
    private let semaphore = MachSemaphore()

    func signal() {
        if !didSignal.exchange(true, ordering: .acquiringAndReleasing) {
            semaphore.signal()
        }
    }

    /// False if the deadline passed with no signal.
    func wait(until deadline: WaitDeadline) -> Bool {
        while true {
            if didSignal.exchange(false, ordering: .acquiringAndReleasing) {
                return true
            }
            if !semaphore.wait(until: deadline) {
                return didSignal.exchange(false, ordering: .acquiringAndReleasing)
            }
        }
    }
}

/// The messages of every connection bound to one dispatcher that are dispatched while it waits for a sync reply, and
/// the semaphore it waits on.
///
/// Shared by the connections bound to the dispatcher.
final class SyncMessageState: Sendable {
    private let serial: UInt64
    private let dispatcher: IPC.SyncMessageStateDispatcher
    private let semaphore = MachBinarySemaphore()
    // Protects syncStateScheduling and toDispatch.
    private let queues = SyncMessageStateQueuesLock()

    private init(_ serial: UInt64, _ dispatcher: IPC.SyncMessageStateDispatcher) {
        self.serial = serial
        self.dispatcher = dispatcher
    }

    // The entry may already be another state's, made by getOrCreate once this one's weak reference was cleared.
    deinit {
        syncMessageStates.withLock { states in
            if states[SyncMessageStateDispatcherKey(dispatcher: dispatcher)]?.serial == serial {
                states[SyncMessageStateDispatcherKey(dispatcher: dispatcher)] = nil
            }
        }
    }

    static func getOrCreate(_ dispatcher: IPC.SyncMessageStateDispatcher) -> SyncMessageState {
        syncMessageStates.withLock { states in
            if let state = states[SyncMessageStateDispatcherKey(dispatcher: dispatcher)]?.state {
                return state
            }
            // Unique and never 0.
            let state = SyncMessageState(syncMessageStateSerials.wrappingAdd(1, ordering: .relaxed).newValue, dispatcher)
            states[SyncMessageStateDispatcherKey(dispatcher: dispatcher)] = WeakSyncMessageState(state: state, serial: state.serial)
            return state
        }
    }

    /// Sets the connection's scheduling to idle if it was last bound to another state; a rebinding to this state keeps it.
    ///
    /// With the connection's incoming messages lock held, before the state is published to it.
    func bind(_ owner: borrowing SyncStateBinding) {
        queues.withLock { _ in
            if owner.syncStateSerial.load(ordering: .relaxed) != serial {
                owner.syncStateSerial.store(serial, ordering: .relaxed)
                owner.syncStateScheduling.store(.idle, ordering: .relaxed)
            }
        }
    }

    func isDispatcherCurrent() -> Bool {
        dispatcher.isCurrent()
    }

    func wakeUpClientRunLoop() {
        semaphore.signal()
    }

    /// False if the deadline passed with no wake-up.
    func wait(until deadline: WaitDeadline) -> Bool {
        semaphore.wait(until: deadline)
    }

    /// Queues a message that the dispatcher handles while it waits for a sync reply, with the pending async messages
    /// before it if it keeps their order.
    ///
    /// On the connection queue, with the connection's incoming messages lock held. The caller wakes the dispatcher after
    /// scheduling.
    @inline(always)
    func processIncomingMessage(
        _ owner: borrowing SyncStateBinding,
        _ message: inout ReceivedDecoder,
        _ dispatchWhenWaitingForSyncReply: IPC.ShouldDispatchWhenWaitingForSyncReply,
        maintainsOrderingWithAsyncMessages: Bool,
        _ incomingMessages: inout IncomingMessagesState
    ) -> SyncMessageQueueResult {
        queues.withLock { queues -> SyncMessageQueueResult in
            let scheduling = owner.syncStateScheduling.load(ordering: .relaxed)
            if scheduling != .scheduledDispatchingAllMessages {
                if dispatchWhenWaitingForSyncReply == .No {
                    return .notQueued
                }
                if dispatchWhenWaitingForSyncReply == .YesDuringUnboundedIPC
                    && !IPC.hasOngoingUnboundedSyncIPC()
                {
                    return .notQueued
                }
            }
            if maintainsOrderingWithAsyncMessages {
                // This sync message should maintain ordering with async messages so we need to process the pending async messages first.
                owner.syncStateScheduling.store(.scheduledDispatchingAllMessages, ordering: .relaxed)
                while !incomingMessages.messages.isEmpty {
                    queues.toDispatch.append(takingFirstOf: &incomingMessages.messages, for: IPC.Connection.caller())
                }
            } else if scheduling == .idle {
                owner.syncStateScheduling.store(.scheduled, ordering: .relaxed)
            }
            queues.toDispatch.append(&message, for: IPC.Connection.caller())
            return scheduling == .idle ? .queuedSchedulingDispatch : .queued
        }
    }

    /// Dispatch pending messages that should be dispatched while waiting for a sync reply.
    func dispatchMessages() {
        moveAllToBeingDispatched()
        dispatchMessagesBeingDispatched { _ in }
    }

    /// Dispatches the queued messages, asking `matches` of each before its dispatch; true if it matched any.
    ///
    /// On the dispatcher's thread.
    func dispatchMessages(checking matches: (IPC.MessageName, UInt64) -> Bool) -> Bool {
        moveAllToBeingDispatched()
        var matchedAny = false
        dispatchMessagesBeingDispatched { message in
            let header = message.header()
            if matches(header.messageName, header.destinationID) {
                matchedAny = true
            }
        }
        return matchedAny
    }

    private func moveAllToBeingDispatched() {
        assert(dispatcher.isCurrent())
        queues.withLock { queues in
            if queues.beingDispatched.isEmpty {
                swap(&queues.beingDispatched, &queues.toDispatch)
            } else {
                queues.toDispatch.moveAll(to: &queues.beingDispatched)
            }
        }
    }

    /// Dispatch pending messages that should be dispatched while waiting for a sync reply,
    /// up until the message with the provided identifier.
    func dispatchMessagesUntil(_ lastMessageToDispatch: UInt64) {
        assert(dispatcher.isCurrent())
        let found = queues.withLock { queues -> Bool in
            guard queues.toDispatch.containsMessage(withIdentifier: lastMessageToDispatch) else {
                return false
            }
            while !queues.toDispatch.isEmpty {
                queues.toDispatch.moveFirst(to: &queues.beingDispatched)
                if queues.beingDispatched.lastMessageIdentifier == lastMessageToDispatch {
                    break
                }
            }
            return true
        }
        if found {
            dispatchMessagesBeingDispatched { _ in }
        }
    }

    func identifierOfLastMessageToDispatchWhileWaitingForSyncReply() -> UInt64? {
        queues.withLock { $0.toDispatch.lastMessageIdentifier }
    }

    /// Dispatch pending sync messages for given connection, and let the connection schedule again.
    func dispatchScheduledMessages(for connection: IPC.Connection, _ owner: borrowing SyncStateBinding) {
        assert(dispatcher.isCurrent())
        let connectionIdentifier = connection.uniqueID().toUInt64()
        queues.withLock { queues in
            let scheduling = owner.syncStateScheduling.load(ordering: .relaxed)
            assert(scheduling != .idle)
            owner.syncStateScheduling.store(.idle, ordering: .relaxed)
            queues.toDispatch.move(for: connectionIdentifier, to: &queues.beingDispatched)
        }
        dispatchMessagesBeingDispatched { _ in }
    }

    /// Offers the connection's queued messages to `body`, in order, with the incoming messages lock held.
    func removeTakenMessages(for connection: IPC.Connection, _ body: (inout ReceivedDecoder) -> Void) {
        assert(dispatcher.isCurrent())
        let connectionIdentifier = connection.uniqueID().toUInt64()
        queues.withLock { queues in
            queues.beingDispatched.removeTaken(for: connectionIdentifier, body)
            queues.toDispatch.removeTaken(for: connectionIdentifier, body)
        }
    }

    // A dispatch can re-enter through a nested run loop, so the lock is taken for each entry.
    private func dispatchMessagesBeingDispatched(_ willDispatchMessage: (inout ReceivedDecoder) -> Void) {
        assert(dispatcher.isCurrent())
        while true {
            var entry = ConnectionAndIncomingMessage()
            let taken = queues.withLock { queues -> Bool in
                guard !queues.beingDispatched.isEmpty else {
                    return false
                }
                queues.beingDispatched.popFirst(into: &entry)
                return true
            }
            guard taken else {
                return
            }
            willDispatchMessage(&entry.message)
            entry.dispatch()
        }
    }
}
