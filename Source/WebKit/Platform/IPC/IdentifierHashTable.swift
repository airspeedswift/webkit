// Copyright (C) 2005-2024 Apple Inc. All rights reserved.
// Copyright (C) 2008 David Levin <levin@chromium.org>
// Copyright (C) 2026 Apple Inc. All rights reserved.
//
// This library is free software; you can redistribute it and/or
// modify it under the terms of the GNU Library General Public
// License as published by the Free Software Foundation; either
// version 2 of the License, or (at your option) any later version.
//
// This library is distributed in the hope that it will be useful,
// but WITHOUT ANY WARRANTY; without even the implied warranty of
// MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the GNU
// Library General Public License for more details.
//
// You should have received a copy of the GNU Library General Public License
// along with this library; see the file COPYING.LIB.  If not, write to
// the Free Software Foundation, Inc., 51 Franklin Street, Fifth Floor,
// Boston, MA 02110-1301, USA.

import WebKit_Platform_IPC

/// A table keyed by a nonzero 64-bit identifier, which lays out, probes, grows and shrinks its slots as WTF's HashTable
/// does for a HashMap keyed by an AtomicObjectIdentifier, so that it lists its values in the same order.
///
/// A value moves in by swap and out by `take`.
struct IdentifierHashTable<Value: ~Copyable & Sendable>: ~Copyable, Sendable {
    private struct Slot: ~Copyable, Sendable {
        var key: UInt64 = 0
        var status = IdentifierHashTableStatus.empty
        var value: Value?
    }

    private var slots: UniqueArray<Slot>
    private(set) var count = 0
    private var deletedCount = 0

    init() {
        slots = UniqueArray(capacity: 0)
    }

    private init(size: Int) {
        slots = UniqueArray(capacity: size)
        for _ in 0..<size {
            slots.append(Slot())
        }
    }

    var isEmpty: Bool { count == 0 }

    // Load-factor for small table is 75%.
    private static var smallMaxLoadNumerator: Int { 3 }
    private static var smallMaxLoadDenominator: Int { 4 }
    // Load-factor for large table is 50%.
    private static var largeMaxLoadNumerator: Int { 1 }
    private static var largeMaxLoadDenominator: Int { 2 }
    private static var maxSmallTableCapacity: Int { 1024 }
    private static var minLoad: Int { 6 }
    private static var minimumTableSize: Int { 8 }

    private var size: Int { slots.count }

    // Every count and size here is at most the slot count, far below where these operators could wrap.
    private static func shouldExpand(_ keyAndDeleteCount: Int, _ tableSize: Int) -> Bool {
        if tableSize <= maxSmallTableCapacity {
            return keyAndDeleteCount &* smallMaxLoadDenominator >= tableSize &* smallMaxLoadNumerator
        }
        return keyAndDeleteCount &* largeMaxLoadDenominator >= tableSize &* largeMaxLoadNumerator
    }

    private static func shouldShrink(_ keyCount: Int, _ tableSize: Int) -> Bool {
        keyCount &* minLoad < tableSize && tableSize > minimumTableSize
    }

    private func hashStatus(_ hash: UInt32) -> UInt8 {
        UInt8(truncatingIfNeeded: hash >> UInt32(size.trailingZeroBitCount)) | IdentifierHashTableStatus.fullBit
    }

    /// The slot that holds `key`, if any.
    @inline(always)
    func slot(of key: UInt64) -> Int? {
        guard size > 0 else {
            return nil
        }
        let hash = IPC.identifierHash(key)
        let status = hashStatus(hash)
        let sizeMask = size &- 1
        var index = Int(hash) & sizeMask
        var probeCount = 0
        while true {
            let slotStatus = slots[index].status
            if slotStatus == IdentifierHashTableStatus.empty {
                return nil
            }
            if slotStatus == status && slots[index].key == key {
                return index
            }
            probeCount &+= 1
            index = (index &+ probeCount) & sizeMask
        }
    }

    func contains(_ key: UInt64) -> Bool {
        slot(of: key) != nil
    }

    // FIXME: Use a subscript with _read and _modify once a noncopyable value's _read links under ThinLTO on Windows
    // (undefined "_TC" symbol).
    @inline(always)
    func withValue<Result: ~Copyable>(atSlot slot: Int, _ body: (borrowing Value?) -> Result) -> Result {
        body(slots[slot].value)
    }

    /// Takes the value out of the full slot `slot`, leaving the entry in place with no value; for walking a table that
    /// is about to be dropped.
    @inline(always)
    mutating func takeValue(atSlot slot: Int) -> Value? {
        slots[slot].value.take()
    }

    /// Adds `value` under `key`, leaving it nil, unless the table already holds `key`.
    ///
    /// Returns the slot that holds `key` and whether it was added; a key it already holds leaves `value` as it is.
    @inline(always)
    mutating func add(_ key: UInt64, from value: inout Value?) -> (slot: Int, isNewEntry: Bool) {
        precondition(value != nil) // a full slot always holds a value
        if size == 0 {
            _ = expand(tracking: nil)
        }
        let hash = IPC.identifierHash(key)
        let status = hashStatus(hash)
        let sizeMask = size &- 1
        var index = Int(hash) & sizeMask
        var deletedIndex: Int?
        var probeCount = 0
        while true {
            let slotStatus = slots[index].status
            if slotStatus == status && slots[index].key == key {
                return (index, false)
            }
            if slotStatus == IdentifierHashTableStatus.empty {
                break
            }
            if slotStatus == IdentifierHashTableStatus.deleted {
                deletedIndex = index
            }
            probeCount &+= 1
            index = (index &+ probeCount) & sizeMask
        }
        if let deletedIndex {
            index = deletedIndex
            deletedCount &-= 1
        }
        slots[index].key = key
        slots[index].status = status
        swap(&slots[index].value, &value)
        count &+= 1
        if Self.shouldExpand(count &+ deletedCount, size) {
            index = expand(tracking: index) ?? index
        }
        return (index, true)
    }

    /// Removes the value under `key` and returns it; nil if the table does not hold `key`.
    @inline(always)
    mutating func take(_ key: UInt64) -> Value? {
        guard let slot = slot(of: key) else {
            return nil
        }
        let shrinkAfterRemove = Self.shouldShrink(count &- 1, size)
        let value = slots[slot].value.take()
        slots[slot].status = IdentifierHashTableStatus.deleted
        count &-= 1
        deletedCount &+= 1
        if shrinkAfterRemove {
            _ = rehash(size / 2, tracking: nil)
        }
        return value
    }

    /// The slots in the order WTF's HashMap iterates them; only a full slot holds a value.
    var slotIndices: Range<Int> { 0..<size }

    func isFull(_ slot: Int) -> Bool {
        slots[slot].status & IdentifierHashTableStatus.fullBit != 0
    }

    // Returns the slot that `trackedSlot`'s entry moved to.
    private mutating func expand(tracking trackedSlot: Int?) -> Int? {
        if size == 0 {
            return rehash(Self.minimumTableSize, tracking: trackedSlot)
        }
        if count &* Self.minLoad < size &* 2 {
            return rehash(size, tracking: trackedSlot)
        }
        return rehash(size * 2, tracking: trackedSlot) // WTF's expand() doubles a Checked<unsigned>, which crashes on overflow
    }

    private mutating func rehash(_ newTableSize: Int, tracking trackedSlot: Int?) -> Int? {
        var oldTable = Self(size: newTableSize)
        swap(&self, &oldTable)
        count = oldTable.count
        var newSlot: Int?
        for slot in oldTable.slotIndices where oldTable.isFull(slot) {
            let reinsertedSlot = reinsert(oldTable.slots[slot].key, from: &oldTable.slots[slot].value)
            if slot == trackedSlot {
                newSlot = reinsertedSlot
            }
        }
        return newSlot
    }

    private mutating func reinsert(_ key: UInt64, from value: inout Value?) -> Int {
        let hash = IPC.identifierHash(key)
        let sizeMask = size &- 1
        var index = Int(hash) & sizeMask
        var probeCount = 0
        while slots[index].status != IdentifierHashTableStatus.empty {
            probeCount &+= 1
            index = (index &+ probeCount) & sizeMask
        }
        slots[index].key = key
        slots[index].status = hashStatus(hash)
        swap(&slots[index].value, &value)
        return index
    }
}

// A slot's status byte: empty, deleted, or the full bit with the hash's bits above the table size's.
private enum IdentifierHashTableStatus {
    static var empty: UInt8 { 0 }
    static var deleted: UInt8 { 1 }
    static var fullBit: UInt8 { 0x80 }
}
