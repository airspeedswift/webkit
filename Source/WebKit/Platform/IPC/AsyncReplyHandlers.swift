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

/// One of a connection's tables of async reply handlers.
enum AsyncReplyHandlerTable: Int {
    /// The handlers that the connection's dispatcher, or a wait, calls with the reply.
    case main
    /// The handlers that dispatch the reply to the dispatcher they were sent with.
    case withDispatcher
    /// The handlers taken out of the dispatcher table for their C++ caller to call next.
    case taken
}

/// The async reply handlers of every connection, each connection's under the key that `issueOwnerKey` gave it.
///
/// The tables are 16 stripes, each padded to its own cache lines, and each stripe is a slab of connections' slots with
/// a free list. A key is the slot's generation (40 bits), the slot (20 bits) and the stripe (4 bits), so each member
/// locks one stripe and indexes one slot. The stripes are taken in turn by the counter of the keys issued. A slot's
/// generation grows each time the slot is freed and never wraps, so a key is never reissued and a stale key finds
/// nothing. No member calls or releases a handler with a lock held.
final class AsyncReplyHandlers: Sendable {
    static let shared = AsyncReplyHandlers()

    private let stripes: [16 of Mutex<AsyncReplyHandlersState>] = InlineArray { _ in Mutex(AsyncReplyHandlersState()) }
    private let issuedKeyCount = Atomic<UInt64>(0)

    private init() {
        assert(MemoryLayout<Mutex<AsyncReplyHandlersState>>.stride >= 256)
    }

    /// Issues the key of a connection, whose slot the connection frees with `removeOwner`.
    func issueOwnerKey() -> UInt64 {
        // Only the low four bits pick the stripe, so a wrap of the counter is harmless.
        let stripe = Int(truncatingIfNeeded: issuedKeyCount.wrappingAdd(1, ordering: .relaxed).oldValue & OwnerKey.stripeMask)
        let slot = stripes[stripe]
            .withLock { state in
                state.allocateSlot()
            }
        return OwnerKey.make(stripe: stripe, slot: slot.index, generation: slot.generation)
    }

    /// Keeps `box` in `table` until a member takes it; a nil box is a null handler.
    @inline(always)
    func park(
        _ owner: borrowing AsyncReplyHandlersOwner,
        _ table: AsyncReplyHandlerTable,
        _ replyID: UInt64,
        _ box: consuming IPC.AsyncReplyHandlerBox?,
        canDispatchOutOfOrder: Bool
    ) {
        let key = OwnerKey(owner.identifier)
        var handler: ParkedHandler? = ParkedHandler(box: box, canDispatchOutOfOrder: canDispatchOutOfOrder)
        stripes[key.stripe]
            .withLock { state in
                guard state.isLive(key) else {
                    return
                }
                _ = state.updateTable(key.slot, table) { $0.add(replyID, from: &handler) }
            }
    }

    /// Calls the handler of `replyID` in `table` with `connection` and `decoder`, on the calling thread, and returns
    /// true; returns false if there is none.
    func callHandler(
        _ owner: borrowing AsyncReplyHandlersOwner,
        _ table: AsyncReplyHandlerTable,
        _ replyID: UInt64,
        _ connection: borrowing IPC.Connection?,
        _ decoder: borrowing IPC.Decoder?
    ) -> Bool {
        let key = OwnerKey(owner.identifier)
        var handler: ParkedHandler?
        stripes[key.stripe]
            .withLock { state in
                if state.isLive(key) {
                    handler = state.updateTable(key.slot, table) { $0.take(replyID) }
                }
            }
        guard let box = handler.take()?.takeBox() else {
            return false
        }
        Self.call(box, connection, decoder)
        return true
    }

    /// Moves the handler of `replyID` from `table` to the taken handlers; returns false if there is none.
    func takeHandlerToCall(
        _ owner: borrowing AsyncReplyHandlersOwner,
        _ table: AsyncReplyHandlerTable,
        _ replyID: UInt64
    ) -> Bool {
        let key = OwnerKey(owner.identifier)
        var handler: ParkedHandler?
        return stripes[key.stripe]
            .withLock { state -> Bool in
                guard state.isLive(key) else {
                    return false
                }
                handler = state.updateTable(key.slot, table) { $0.take(replyID) }
                guard handler?.hasBox ?? false else {
                    return false
                }
                guard state.updateTable(key.slot, .taken, { $0.add(replyID, from: &handler).isNewEntry }) else {
                    // A second taken handler for one replyID cannot happen (reply IDs are unique per process), but if
                    // it did, the box goes back to `table`: dropping it here would release it inside the caller's
                    // lock.
                    state.putBack(key, table, replyID, from: &handler)
                    return false
                }
                return true
            }
    }

    /// Takes the handler of `replyID` from `table` and gives it to the C++ take on this thread that asked for it, which
    /// wraps it at once; gives nothing if there is none.
    func takeForAdoption(
        _ owner: borrowing AsyncReplyHandlersOwner,
        _ table: AsyncReplyHandlerTable,
        _ replyID: UInt64
    ) {
        let key = OwnerKey(owner.identifier)
        var handler: ParkedHandler?
        stripes[key.stripe]
            .withLock { state in
                if state.isLive(key) {
                    handler = state.updateTable(key.slot, table) { $0.take(replyID) }
                }
            }
        guard let box = handler.take()?.takeBox() else {
            return
        }
        unsafe IPC.Connection.adoptTakenAsyncReplyHandler(box) // U5(the taking thread): only the take that set its slot calls this
    }

    func contains(_ owner: borrowing AsyncReplyHandlersOwner, _ table: AsyncReplyHandlerTable, _ replyID: UInt64) -> Bool {
        let key = OwnerKey(owner.identifier)
        return stripes[key.stripe]
            .withLock { state in
                state.isLive(key) && state.withTable(key.slot, table) { $0.contains(replyID) }
            }
    }

    /// Whether the handler of `replyID`, if any, can dispatch out of order.
    func canDispatchOutOfOrder(_ owner: borrowing AsyncReplyHandlersOwner, _ replyID: UInt64) -> Bool {
        let key = OwnerKey(owner.identifier)
        return stripes[key.stripe]
            .withLock { state in
                guard state.isLive(key) else {
                    return false
                }
                return state.withTable(key.slot, .main) { handlers in
                    guard let slot = handlers.slot(of: replyID) else {
                        return false
                    }
                    return handlers.withValue(atSlot: slot) { value in
                        switch value {
                        case .some(let handler):
                            handler.canDispatchOutOfOrder // a Bool, never the box
                        case .none:
                            false
                        }
                    }
                }
            }
    }

    /// Calls the main table's handlers, then the dispatcher table's, each in its table's order, as cancelled.
    ///
    /// On the thread that invalidates or destroys the connection. The taken handlers stay.
    func cancelAll(_ owner: borrowing AsyncReplyHandlersOwner) {
        let key = OwnerKey(owner.identifier)
        var handlers = IdentifierHashTable<ParkedHandler>()
        var handlersWithDispatcher = IdentifierHashTable<ParkedHandler>()
        stripes[key.stripe]
            .withLock { state in
                guard state.isLive(key) else {
                    return
                }
                state.updateTable(key.slot, .main) { swap(&handlers, &$0) }
                state.updateTable(key.slot, .withDispatcher) { swap(&handlersWithDispatcher, &$0) }
            }
        for slot in handlers.slotIndices where handlers.isFull(slot) {
            if let box = handlers.takeValue(atSlot: slot)?.takeBox() {
                Self.call(box, nil, nil)
            }
        }
        for slot in handlersWithDispatcher.slotIndices where handlersWithDispatcher.isFull(slot) {
            if let box = handlersWithDispatcher.takeValue(atSlot: slot)?.takeBox() {
                Self.call(box, nil, nil)
            }
        }
    }

    /// Frees the owner's slot and drops its handlers, after the lock; on the thread that destroys the connection.
    func removeOwner(_ owner: borrowing AsyncReplyHandlersOwner) {
        let key = OwnerKey(owner.identifier)
        var handlers = OwnerHandlers()
        stripes[key.stripe]
            .withLock { state in
                state.freeSlot(key, taking: &handlers)
            }
    }

    // Each caller runs on the thread its entry's doc comment names, and makeAsyncReplyHandler() and
    // makeAsyncReplyHandlerWithDispatcher() make the handlers for any thread.
    private static func call(_ box: IPC.AsyncReplyHandlerBox, _ connection: borrowing IPC.Connection?, _ decoder: borrowing IPC.Decoder?) {
        unsafe box(connection, decoder) // U5(the entry's thread): the handlers are made for any thread
    }
}

// Reflection would read the handlers without the lock.
extension AsyncReplyHandlers: CustomReflectable {
    var customMirror: Mirror { Mirror(self, children: [:]) }
}

/// An owner's key: its slot's generation, the slot and the stripe, from the high bits to the low.
// FIXME: Make this private once a private type links under ThinLTO on Windows ("Invalid weak external").
struct OwnerKey {
    let stripe: Int
    let slot: Int
    let generation: UInt64

    static var stripeMask: UInt64 { 15 }
    static var slotCount: Int { 1 << 20 }
    static var maxGeneration: UInt64 { (1 << 40) - 1 }

    @inline(always)
    init(_ key: UInt64) {
        stripe = Int(truncatingIfNeeded: key & Self.stripeMask)
        slot = Int(truncatingIfNeeded: (key >> 4) & UInt64(Self.slotCount - 1))
        generation = key >> 24
    }

    static func make(stripe: Int, slot: Int, generation: UInt64) -> UInt64 {
        precondition(slot < slotCount && generation >= 1 && generation <= maxGeneration)
        return generation << 24 | UInt64(truncatingIfNeeded: slot) << 4 | UInt64(truncatingIfNeeded: stripe)
    }
}

/// A parked handler.
///
/// Not copyable, and its box is private: the box leaves a table only by taking the entry, and then only through
/// `takeBox()`, so no member can copy a box out under a lock.
// FIXME: Make this private once a private type links under ThinLTO on Windows ("Invalid weak external").
struct ParkedHandler: ~Copyable, Sendable {
    private var box: IPC.AsyncReplyHandlerBox?
    let canDispatchOutOfOrder: Bool

    init(box: consuming IPC.AsyncReplyHandlerBox?, canDispatchOutOfOrder: Bool) {
        self.box = box
        self.canDispatchOutOfOrder = canDispatchOutOfOrder
    }

    var hasBox: Bool { box != nil }

    consuming func takeBox() -> IPC.AsyncReplyHandlerBox? {
        box.take()
    }
}

// FIXME: Make this private once a private type links under ThinLTO on Windows ("Invalid weak external").
struct OwnerHandlers: ~Copyable {
    private var tables: [3 of IdentifierHashTable<ParkedHandler>] = InlineArray { _ in IdentifierHashTable() }

    var isEmpty: Bool { tables[0].isEmpty && tables[1].isEmpty && tables[2].isEmpty }

    // FIXME: Use a subscript with _read and _modify once a noncopyable value's _read links under ThinLTO on Windows
    // (undefined "_TC" symbol).
    @inline(always)
    func withTable<Result: ~Copyable>(
        _ table: AsyncReplyHandlerTable,
        _ body: (borrowing IdentifierHashTable<ParkedHandler>) -> Result
    ) -> Result {
        body(tables[table.rawValue])
    }

    @inline(always)
    mutating func updateTable<Result: ~Copyable>(
        _ table: AsyncReplyHandlerTable,
        _ body: (inout IdentifierHashTable<ParkedHandler>) -> Result
    ) -> Result {
        body(&tables[table.rawValue])
    }
}

// FIXME: Make this private once a private type links under ThinLTO on Windows ("Invalid weak external").
struct OwnerSlot: ~Copyable {
    /// The generation of the key the slot's owner holds, or of the next key the slot issues if it is free.
    var generation: UInt64
    var nextFree = -1
    var handlers = OwnerHandlers()
}

// FIXME: Make this private once a private type links under ThinLTO on Windows ("Invalid weak external").
struct AsyncReplyHandlersState: ~Copyable {
    private var slots = UniqueArray<OwnerSlot>(capacity: 0)
    private var firstFree = -1
    private var padding: [27 of UInt64] = InlineArray(repeating: 0)

    @inline(always)
    func isLive(_ key: OwnerKey) -> Bool {
        key.slot < slots.count && slots[key.slot].generation == key.generation
    }

    // FIXME: Use a subscript with _read and _modify once a noncopyable value's _read links under ThinLTO on Windows
    // (undefined "_TC" symbol).
    @inline(always)
    func withTable<Result: ~Copyable>(
        _ slot: Int,
        _ table: AsyncReplyHandlerTable,
        _ body: (borrowing IdentifierHashTable<ParkedHandler>) -> Result
    ) -> Result {
        slots[slot].handlers.withTable(table, body)
    }

    @inline(always)
    mutating func updateTable<Result: ~Copyable>(
        _ slot: Int,
        _ table: AsyncReplyHandlerTable,
        _ body: (inout IdentifierHashTable<ParkedHandler>) -> Result
    ) -> Result {
        slots[slot].handlers.updateTable(table, body)
    }

    @inline(never)
    mutating func allocateSlot() -> (index: Int, generation: UInt64) {
        if firstFree >= 0 {
            let index = firstFree
            firstFree = slots[index].nextFree
            slots[index].nextFree = -1
            return (index, slots[index].generation)
        }
        precondition(slots.count < OwnerKey.slotCount)
        if slots.count == slots.capacity {
            grow()
        }
        let index = slots.count
        slots.append(OwnerSlot(generation: 1))
        return (index, 1)
    }

    @inline(never)
    mutating func putBack(_ key: OwnerKey, _ table: AsyncReplyHandlerTable, _ replyID: UInt64, from handler: inout ParkedHandler?) {
        _ = updateTable(key.slot, table) { $0.add(replyID, from: &handler) }
    }

    /// Moves the slot's handlers into `handlers`, which the caller drops after the lock, and puts the slot on the free
    /// list under its next generation.
    @inline(never)
    mutating func freeSlot(_ key: OwnerKey, taking handlers: inout OwnerHandlers) {
        precondition(isLive(key) && handlers.isEmpty) // the receiving local is empty, so the swap loses no handlers
        swap(&slots[key.slot].handlers, &handlers)
        precondition(slots[key.slot].generation < OwnerKey.maxGeneration)
        slots[key.slot].generation += 1
        slots[key.slot].nextFree = firstFree
        firstFree = key.slot
    }

    @inline(never)
    private mutating func grow() {
        // The capacity is at most twice `slotCount`, which allocateSlot() checks, so the doubling cannot overflow.
        var grown = UniqueArray<OwnerSlot>(capacity: max(8, slots.capacity &* 2))
        for index in 0..<slots.count {
            grown.append(OwnerSlot(generation: 0))
            swap(&grown[index], &slots[index])
        }
        swap(&slots, &grown)
    }
}
