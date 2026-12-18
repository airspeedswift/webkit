// Copyright (C) 2017-2026 Apple Inc. All rights reserved.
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

internal import Foundation
internal import WebCore_Private.Core.AdvancedPrivacyProtections
public import WebCore_Private.Core.BackgroundFetchEngine
internal import WebCore_Private.Core.BackgroundFetchInformation
internal import WebCore_Private.Core.BackgroundFetchOptions
internal import WebCore_Private.Core.BackgroundFetchRequest
internal import WebCore_Private.Core.ClientOrigin
internal import WebCore_Private.Core.CrossOriginEmbedderPolicy
internal import WebCore_Private.Core.ExceptionCode
internal import WebCore_Private.Core.ExceptionData
internal import WebCore_Private.Core.FetchOptions
internal import WebCore_Private.Core.HTTPHeaderNames
internal import WebCore_Private.Core.NavigationPreloadState
internal import WebCore_Private.Core.NotificationData
internal import WebCore_Private.Core.NotificationEventType
internal import WebCore_Private.Core.PrivateClickMeasurementSwift
internal import WebCore_Private.Core.ProcessIdentifier
internal import WebCore_Private.Core.ResourceError
internal import WebCore_Private.Core.ResourceLoadPriority
internal import WebCore_Private.Core.ResourceRequest
internal import WebCore_Private.Core.SWOriginStore
internal import WebCore_Private.Core.SWRegistrationDatabase
internal import WebCore_Private.Core.SWRegistrationStore
internal import WebCore_Private.Core.SWServer
internal import WebCore_Private.Core.SWServerDelegate
internal import WebCore_Private.Core.SWServerRegistration
internal import WebCore_Private.Core.SWServerToContextConnection
internal import WebCore_Private.Core.SWServerWorker
internal import WebCore_Private.Core.ScriptExecutionContextIdentifier
internal import WebCore_Private.Core.SecurityOrigin
internal import WebCore_Private.Core.SecurityOriginData
internal import WebCore_Private.Core.SecurityPolicy
internal import WebCore_Private.Core.ServiceWorkerClientData
internal import WebCore_Private.Core.ServiceWorkerClientPendingMessage
internal import WebCore_Private.Core.ServiceWorkerClientQueryOptions
internal import WebCore_Private.Core.ServiceWorkerClientType
internal import WebCore_Private.Core.ServiceWorkerContextData
internal import WebCore_Private.Core.ServiceWorkerJobData
internal import WebCore_Private.Core.ServiceWorkerRegistrationData
internal import WebCore_Private.Core.ServiceWorkerRegistrationKey
internal import WebCore_Private.Core.ServiceWorkerTypes
internal import WebCore_Private.Core.ServiceWorkerUpdateViaCache
internal import WebCore_Private.Core.Site
internal import WebCore_Private.Core.WorkerFetchResult
internal import WebCore_Private.Core.WorkerType
internal import wtf
internal import wtf.Core.MainThread
internal import wtf.Core.MonotonicTime
internal import wtf.Core.Seconds
internal import wtf.Core.WallTime
internal import wtf.Core.text.WTFString

#if canImport(os)
internal import os
#endif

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

#if canImport(os)
private let swServerLogger = os.Logger(subsystem: "com.apple.WebKit", category: "ServiceWorker")
private let swPushLogger = os.Logger(subsystem: "com.apple.WebKit", category: "Push")
#endif

// MARK: - Shared Main-Thread Timer & Key Types (internal to WebCore module)

@MainActor
final class SWMainThreadTimer {
    private let timer = WebCore.SWServerTimer.create().get()
    private var handler: (@MainActor () -> Void)?

    var isActive: Bool {
        timer.isActive()
    }

    func startOneShot(seconds: Double, _ handler: @escaping @MainActor () -> Void) {
        if timer.isActive() {
            timer.stop()
        }
        self.handler = handler
        timer.startOneShot(
            seconds,
            consuming: .init { fired in
                guard fired else { return }
                MainActor.assumeIsolated {
                    handler()
                }
            }
        )
    }

    func rescheduleOneShot(seconds: Double) {
        guard let existingHandler = handler else { return }
        startOneShot(seconds: seconds, existingHandler)
    }

    func stop() {
        handler = nil
        if timer.isActive() {
            timer.stop()
        }
    }

    isolated deinit {
        timer.stop()
    }
}

private func swSiteDomain(_ site: borrowing WebCore.Site) -> WebCore.RegistrableDomain {
    WebCore.SWServer.siteDomain(site)
}

protocol FastHashable: Equatable {
    var fastHash: UInt64 { get }
}

struct SWDomainKey: Hashable, FastHashable {
    let raw: WTF.String

    init(_ domain: borrowing WebCore.RegistrableDomain) {
        raw = WebCore.SWServer.domainString(domain)
    }

    static func == (lhs: SWDomainKey, rhs: SWDomainKey) -> Bool {
        lhs.raw == rhs.raw
    }

    @inline(__always)
    var fastHash: UInt64 {
        UInt64(raw.hash())
    }

    func hash(into hasher: inout Swift.Hasher) {
        hasher.combine(raw.hash())
    }
}

struct SWUUIDKey: Hashable, FastHashable {
    let high: UInt64
    let low: UInt64

    init(_ id: borrowing WebCore.ScriptExecutionContextIdentifier) {
        let uuid = WebCore.SWServer.contextIdentifierObject(id)
        high = uuid.high()
        low = uuid.low()
    }

    init(high: UInt64, low: UInt64) {
        self.high = high
        self.low = low
    }

    @inline(__always)
    var fastHash: UInt64 {
        (high &* 0x9E37_79B9_7F4A_7C15) ^ low
    }

    func hash(into hasher: inout Swift.Hasher) {
        hasher.combine(fastHash)
    }

    static func parse(_ string: borrowing WTF.String) -> SWUUIDKey? {
        if string.length() != 36 {
            return nil
        }
        if string.is8Bit() {
            return parseCharacters(WTF.bytesOfLatin1Characters(string.span8()))
        }
        return parseCharacters(string.checkedSpan16())
    }

    private static func hexDigitValue<CodeUnit: FixedWidthInteger & UnsignedInteger>(_ unit: CodeUnit) -> UInt64? {
        if unit >= 0x30 && unit <= 0x39 {
            return UInt64(unit &- 0x30)
        }
        if unit >= 0x61 && unit <= 0x66 {
            return UInt64(unit &- 0x61) &+ 10
        }
        return nil
    }

    private static func parseCharacters<CodeUnit: FixedWidthInteger & UnsignedInteger>(
        _ characters: Span<CodeUnit>
    ) -> SWUUIDKey? {
        if characters.count != 36 {
            return nil
        }
        if characters[8] != 0x2D || characters[13] != 0x2D || characters[18] != 0x2D || characters[23] != 0x2D {
            return nil
        }
        var high: UInt64 = 0
        for index in 0..<18 {
            if index == 8 || index == 13 { continue }
            guard let digit = hexDigitValue(characters[index]) else { return nil }
            high = (high << 4) | digit
        }
        var low: UInt64 = 0
        for index in 19..<36 {
            if index == 23 { continue }
            guard let digit = hexDigitValue(characters[index]) else { return nil }
            low = (low << 4) | digit
        }
        return SWUUIDKey(high: high, low: low)
    }
}

struct SWOriginKey: Hashable, FastHashable {
    enum Storage: Equatable {
        case tuple(proto: WTF.String, host: WTF.String, port: UInt16?)
        case opaque(processID: UInt64, objectID: UInt64)

        static func == (lhs: Storage, rhs: Storage) -> Bool {
            switch (lhs, rhs) {
            case (.tuple(let lp, let lh, let lport), .tuple(let rp, let rh, let rport)):
                lport == rport && lh == rh && lp == rp
            case (.opaque(let lp, let lo), .opaque(let rp, let ro)):
                lp == rp && lo == ro
            default:
                false
            }
        }
    }

    let storage: Storage

    init(_ origin: WebCore.SecurityOriginData) {
        if let opaque = origin.opaqueOriginIdentifier().value {
            let objectID = WebCore.SWServer.opaqueOriginObjectID(origin)
            storage = .opaque(
                processID: opaque.processIdentifier().toUInt64(),
                objectID: objectID
            )
        } else {
            storage = .tuple(
                proto: origin[.Protocol],
                host: origin[.Host],
                port: origin.port().value
            )
        }
    }

    static func == (lhs: SWOriginKey, rhs: SWOriginKey) -> Bool {
        lhs.storage == rhs.storage
    }

    @inline(__always)
    var fastHash: UInt64 {
        switch storage {
        case .tuple(let proto, let host, let port):
            let h1 = UInt64(proto.hash())
            let h2 = UInt64(host.hash())
            let p = port.map { UInt64($0) | 0x1_0000 } ?? 0
            return (h1 &* 0x9E37_79B9_7F4A_7C15) ^ (h2 &* 0xBF58_476D_1CE4_E5B9) ^ p
        case .opaque(let processID, let objectID):
            return (processID &* 0x9E37_79B9_7F4A_7C15) ^ objectID ^ 0x8000_0000_0000_0000
        }
    }

    func hash(into hasher: inout Swift.Hasher) {
        hasher.combine(fastHash)
    }
}

struct SWClientOriginKey: Hashable, FastHashable {
    let topOrigin: SWOriginKey
    let clientOrigin: SWOriginKey

    init(_ origin: WebCore.ClientOrigin) {
        topOrigin = SWOriginKey(origin.topOrigin)
        clientOrigin = SWOriginKey(origin.clientOrigin)
    }

    @inline(__always)
    var fastHash: UInt64 {
        (topOrigin.fastHash &* 0x9E37_79B9_7F4A_7C15) ^ clientOrigin.fastHash
    }
}

struct SWRegistrationKeyKey: Hashable, FastHashable {
    let topOrigin: SWOriginKey
    let scope: WTF.String

    init(_ key: WebCore.ServiceWorkerRegistrationKey) {
        topOrigin = SWOriginKey(key.topOriginCopy())
        scope = WebCore.PCM.urlString(key.scopeCopy())
    }

    static func == (lhs: SWRegistrationKeyKey, rhs: SWRegistrationKeyKey) -> Bool {
        lhs.scope == rhs.scope && lhs.topOrigin == rhs.topOrigin
    }

    @inline(__always)
    var fastHash: UInt64 {
        (topOrigin.fastHash &* 0x9E37_79B9_7F4A_7C15) ^ UInt64(scope.hash())
    }

    func hash(into hasher: inout Swift.Hasher) {
        hasher.combine(fastHash)
    }
}

/// Open-addressed flat hash table for `UInt64` keys using Fibonacci multiply-shift hashing
/// and backward-shift deletion (zero `Hasher` calls, zero tombstones).
struct FlatUInt64Map<Value> {
    private var slotKeys: [UInt64] = []
    private var slotValues: [Value?] = []
    private var shift: UInt64 = 64
    private(set) var count = 0

    var isEmpty: Bool { count == 0 }

    @inline(__always)
    private func bucket(for key: UInt64) -> Int {
        Int(truncatingIfNeeded: (key &* 0x9E37_79B9_7F4A_7C15) >> shift)
    }

    @inline(__always)
    subscript(key: UInt64) -> Value? {
        get {
            let capacity = slotKeys.count
            if capacity == 0 {
                return nil
            }
            let mask = capacity &- 1
            var slot = bucket(for: key)
            while let value = slotValues[slot] {
                if slotKeys[slot] == key {
                    return value
                }
                slot = (slot &+ 1) & mask
            }
            return nil
        }
        set {
            guard let newValue else {
                _ = removeValue(forKey: key)
                return
            }
            if count &* 3 >= slotKeys.count &* 2 {
                grow()
            }
            let mask = slotKeys.count &- 1
            var slot = bucket(for: key)
            while slotValues[slot] != nil {
                if slotKeys[slot] == key {
                    slotValues[slot] = newValue
                    return
                }
                slot = (slot &+ 1) & mask
            }
            slotKeys[slot] = key
            slotValues[slot] = newValue
            count &+= 1
        }
    }

    subscript(key: UInt64, default defaultValue: @autoclosure () -> Value) -> Value {
        get {
            self[key] ?? defaultValue()
        }
        set {
            self[key] = newValue
        }
    }

    @discardableResult
    mutating func removeValue(forKey key: UInt64) -> Value? {
        let capacity = slotKeys.count
        if capacity == 0 {
            return nil
        }
        let mask = capacity &- 1
        var slot = bucket(for: key)
        while let current = slotValues[slot] {
            if slotKeys[slot] == key {
                count &-= 1
                var hole = slot
                var next = (hole &+ 1) & mask
                while let nextValue = slotValues[next] {
                    let nextKey = slotKeys[next]
                    let ideal = bucket(for: nextKey)
                    if ((next &- ideal) & mask) >= ((next &- hole) & mask) {
                        slotKeys[hole] = nextKey
                        slotValues[hole] = nextValue
                        hole = next
                    }
                    next = (next &+ 1) & mask
                }
                slotValues[hole] = nil
                return current
            }
            slot = (slot &+ 1) & mask
        }
        return nil
    }

    mutating func removeAll(keepingCapacity: Bool = false) {
        if keepingCapacity {
            for index in 0..<slotValues.count {
                slotValues[index] = nil
            }
        } else {
            slotKeys.removeAll()
            slotValues.removeAll()
            shift = 64
        }
        count = 0
    }

    var keys: [UInt64] {
        var result: [UInt64] = []
        result.reserveCapacity(count)
        for index in 0..<slotValues.count where slotValues[index] != nil {
            result.append(slotKeys[index])
        }
        return result
    }

    var values: [Value] {
        var result: [Value] = []
        result.reserveCapacity(count)
        for index in 0..<slotValues.count {
            if let value = slotValues[index] {
                result.append(value)
            }
        }
        return result
    }

    @inline(__always)
    func forEachEntry(_ body: (UInt64, Value) -> Void) {
        for index in 0..<slotValues.count {
            if let value = slotValues[index] {
                body(slotKeys[index], value)
            }
        }
    }

    @inline(__always)
    mutating func withValue<R>(
        forKey key: UInt64,
        default makeDefault: () -> Value,
        _ body: (inout Value) -> R
    ) -> R {
        let capacity = slotKeys.count
        if capacity > 0 {
            let mask = capacity &- 1
            var slot = bucket(for: key)
            while slotValues[slot] != nil {
                if slotKeys[slot] == key, var value = slotValues[slot].take() {
                    let result = body(&value)
                    slotValues[slot] = value
                    return result
                }
                slot = (slot &+ 1) & mask
            }
        }
        if count &* 3 >= slotKeys.count &* 2 {
            grow()
        }
        let mask = slotKeys.count &- 1
        var slot = bucket(for: key)
        while slotValues[slot] != nil {
            slot = (slot &+ 1) & mask
        }
        var value = makeDefault()
        let result = body(&value)
        slotKeys[slot] = key
        slotValues[slot] = value
        count &+= 1
        return result
    }

    @inline(__always)
    mutating func withExistingValueRemovingIfEmpty(
        forKey key: UInt64,
        _ body: (inout Value) -> Bool
    ) -> Bool {
        let capacity = slotKeys.count
        if capacity == 0 {
            return false
        }
        let mask = capacity &- 1
        var slot = bucket(for: key)
        while slotValues[slot] != nil {
            if slotKeys[slot] == key, var value = slotValues[slot].take() {
                if body(&value) {
                    count &-= 1
                    var hole = slot
                    var next = (hole &+ 1) & mask
                    while let nextValue = slotValues[next] {
                        let nextKey = slotKeys[next]
                        let ideal = bucket(for: nextKey)
                        if ((next &- ideal) & mask) >= ((next &- hole) & mask) {
                            slotKeys[hole] = nextKey
                            slotValues[hole] = nextValue
                            hole = next
                        }
                        next = (next &+ 1) & mask
                    }
                    slotValues[hole] = nil
                } else {
                    slotValues[slot] = value
                }
                return true
            }
            slot = (slot &+ 1) & mask
        }
        return false
    }

    @inline(never)
    private mutating func grow() {
        let newCapacity = slotKeys.isEmpty ? 16 : slotKeys.count &* 2
        let log2Capacity = UInt64(newCapacity.trailingZeroBitCount)
        let newShift = 64 &- log2Capacity
        let mask = newCapacity &- 1
        var newKeys = [UInt64](repeating: 0, count: newCapacity)
        var newValues = [Value?](repeating: nil, count: newCapacity)
        for index in 0..<slotValues.count {
            guard let value = slotValues[index] else { continue }
            let key = slotKeys[index]
            var slot = Int(truncatingIfNeeded: (key &* 0x9E37_79B9_7F4A_7C15) >> newShift)
            while newValues[slot] != nil {
                slot = (slot &+ 1) & mask
            }
            newKeys[slot] = key
            newValues[slot] = value
        }
        slotKeys = newKeys
        slotValues = newValues
        shift = newShift
    }
}

/// Open-addressed flat hash table for `FastHashable` keys using Fibonacci multiply-shift hashing
/// and backward-shift deletion (zero `Hasher` calls, zero tombstones, cached hashes).
struct FlatHashMap<Key: FastHashable, Value>: Sequence {
    fileprivate struct KeySlot {
        var hash: UInt64
        var key: Key
    }

    private var slotKeys: [KeySlot?] = []
    private var slotValues: [Value?] = []
    private var shift: UInt64 = 64
    private(set) var count = 0

    var isEmpty: Bool { count == 0 }

    @inline(__always)
    private func bucket(for hash: UInt64) -> Int {
        Int(truncatingIfNeeded: (hash &* 0x9E37_79B9_7F4A_7C15) >> shift)
    }

    @inline(__always)
    private func findSlot(for key: Key, hash: UInt64) -> Int {
        let capacity = slotKeys.count
        if capacity == 0 {
            return -1
        }
        let mask = capacity &- 1
        var slot = bucket(for: hash)
        while let entry = slotKeys[slot] {
            if entry.hash == hash && entry.key == key {
                return slot
            }
            slot = (slot &+ 1) & mask
        }
        return -1
    }

    @inline(__always)
    private func probeSlot(for key: Key, hash: UInt64) -> (slot: Int, found: Bool) {
        let mask = slotKeys.count &- 1
        var slot = bucket(for: hash)
        while let entry = slotKeys[slot] {
            if entry.hash == hash && entry.key == key {
                return (slot, true)
            }
            slot = (slot &+ 1) & mask
        }
        return (slot, false)
    }

    @inline(__always)
    func contains(_ key: Key) -> Bool {
        findSlot(for: key, hash: key.fastHash) >= 0
    }

    @inline(__always)
    subscript(key: Key) -> Value? {
        _read {
            let found = findSlot(for: key, hash: key.fastHash)
            if found >= 0 {
                yield slotValues[found]
            } else {
                yield nil
            }
        }
        set {
            guard let newValue else {
                _ = removeValue(forKey: key)
                return
            }
            if count &* 3 >= slotKeys.count &* 2 {
                grow()
            }
            let h = key.fastHash
            let (slot, found) = probeSlot(for: key, hash: h)
            if found {
                slotValues[slot] = newValue
            } else {
                slotKeys[slot] = KeySlot(hash: h, key: key)
                slotValues[slot] = newValue
                count &+= 1
            }
        }
        _modify {
            let h = key.fastHash
            let found = findSlot(for: key, hash: h)
            if found >= 0 {
                var value = slotValues[found].take()
                yield &value
                if let newValue = value {
                    slotValues[found] = newValue
                } else {
                    deleteAt(found, mask: slotKeys.count &- 1)
                }
            } else {
                var value: Value? = nil
                yield &value
                if let newValue = value {
                    if count &* 3 >= slotKeys.count &* 2 {
                        grow()
                    }
                    let (slot, _) = probeSlot(for: key, hash: h)
                    slotKeys[slot] = KeySlot(hash: h, key: key)
                    slotValues[slot] = newValue
                    count &+= 1
                }
            }
        }
    }

    @inline(__always)
    subscript(key: Key, default defaultValue: @autoclosure () -> Value) -> Value {
        get {
            self[key] ?? defaultValue()
        }
        set {
            self[key] = newValue
        }
        _modify {
            let h = key.fastHash
            let found = findSlot(for: key, hash: h)
            if found >= 0, var value = slotValues[found].take() {
                yield &value
                slotValues[found] = value
            } else {
                if count &* 3 >= slotKeys.count &* 2 {
                    grow()
                }
                let (slot, _) = probeSlot(for: key, hash: h)
                var value = defaultValue()
                yield &value
                slotKeys[slot] = KeySlot(hash: h, key: key)
                slotValues[slot] = value
                count &+= 1
            }
        }
    }

    @inline(__always)
    mutating func withValue<R>(
        forKey key: Key,
        default makeDefault: () -> Value,
        _ body: (inout Value) -> R
    ) -> R {
        let h = key.fastHash
        let found = findSlot(for: key, hash: h)
        if found >= 0, var value = slotValues[found].take() {
            let result = body(&value)
            slotValues[found] = value
            return result
        }
        if count &* 3 >= slotKeys.count &* 2 {
            grow()
        }
        let (slot, _) = probeSlot(for: key, hash: h)
        var value = makeDefault()
        let result = body(&value)
        slotKeys[slot] = KeySlot(hash: h, key: key)
        slotValues[slot] = value
        count &+= 1
        return result
    }

    @inline(__always)
    func withExistingValueReadOnly<R>(
        forKey key: Key,
        _ body: (borrowing Value) -> R
    ) -> R? {
        let found = findSlot(for: key, hash: key.fastHash)
        guard found >= 0 else {
            return nil
        }
        let values = slotValues.span
        switch values[found] {
        case .some(let value):
            return body(value)
        case .none:
            return nil
        }
    }

    @inline(__always)
    mutating func withExistingValue<R>(
        forKey key: Key,
        _ body: (inout Value) -> R
    ) -> R? {
        let found = findSlot(for: key, hash: key.fastHash)
        if found >= 0, var value = slotValues[found].take() {
            let result = body(&value)
            slotValues[found] = value
            return result
        }
        return nil
    }

    @inline(__always)
    mutating func withExistingValueRemovingIfEmpty(
        forKey key: Key,
        _ body: (inout Value) -> Bool
    ) {
        let found = findSlot(for: key, hash: key.fastHash)
        if found >= 0, var value = slotValues[found].take() {
            if body(&value) {
                deleteAt(found, mask: slotKeys.count &- 1)
            } else {
                slotValues[found] = value
            }
        }
    }

    @inline(__always)
    private mutating func deleteAt(_ slot: Int, mask: Int) {
        count &-= 1
        var hole = slot
        var next = (hole &+ 1) & mask
        while let nextKey = slotKeys[next] {
            let ideal = bucket(for: nextKey.hash)
            if ((next &- ideal) & mask) >= ((next &- hole) & mask) {
                slotKeys[hole] = nextKey
                slotValues[hole] = slotValues[next].take()
                hole = next
            }
            next = (next &+ 1) & mask
        }
        slotKeys[hole] = nil
        slotValues[hole] = nil
    }

    @discardableResult
    mutating func removeValue(forKey key: Key) -> Value? {
        let found = findSlot(for: key, hash: key.fastHash)
        if found >= 0, let removed = slotValues[found].take() {
            deleteAt(found, mask: slotKeys.count &- 1)
            return removed
        }
        return nil
    }

    mutating func removeAll(keepingCapacity: Bool = false) {
        if keepingCapacity {
            for index in 0..<slotKeys.count {
                slotKeys[index] = nil
                slotValues[index] = nil
            }
        } else {
            slotKeys.removeAll()
            slotValues.removeAll()
            shift = 64
        }
        count = 0
    }

    var keys: [Key] {
        var result: [Key] = []
        result.reserveCapacity(count)
        for index in 0..<slotKeys.count {
            if let entry = slotKeys[index] {
                result.append(entry.key)
            }
        }
        return result
    }

    var values: [Value] {
        var result: [Value] = []
        result.reserveCapacity(count)
        for index in 0..<slotValues.count {
            if let value = slotValues[index] {
                result.append(value)
            }
        }
        return result
    }

    @inline(__always)
    func forEachEntry(_ body: (Key, Value) -> Void) {
        for index in 0..<slotKeys.count {
            if let entry = slotKeys[index], let value = slotValues[index] {
                body(entry.key, value)
            }
        }
    }

    struct Iterator: IteratorProtocol {
        fileprivate let slotKeys: [KeySlot?]
        fileprivate let slotValues: [Value?]
        fileprivate var index = 0

        mutating func next() -> (key: Key, value: Value)? {
            while index < slotKeys.count {
                let current = index
                index &+= 1
                if let entry = slotKeys[current], let value = slotValues[current] {
                    return (entry.key, value)
                }
            }
            return nil
        }
    }

    func makeIterator() -> Iterator {
        Iterator(slotKeys: slotKeys, slotValues: slotValues)
    }

    @inline(never)
    private mutating func grow() {
        let newCapacity = slotKeys.isEmpty ? 16 : slotKeys.count &* 2
        let log2Capacity = UInt64(newCapacity.trailingZeroBitCount)
        let newShift = 64 &- log2Capacity
        let mask = newCapacity &- 1
        var newKeys = [KeySlot?](repeating: nil, count: newCapacity)
        var newValues = [Value?](repeating: nil, count: newCapacity)
        for index in 0..<slotKeys.count {
            guard let entry = slotKeys[index] else { continue }
            var slot = Int(truncatingIfNeeded: (entry.hash &* 0x9E37_79B9_7F4A_7C15) >> newShift)
            while newKeys[slot] != nil {
                slot = (slot &+ 1) & mask
            }
            newKeys[slot] = entry
            newValues[slot] = slotValues[index].take()
        }
        slotKeys = newKeys
        slotValues = newValues
        shift = newShift
    }
}

@MainActor
final class MainThreadStateTable<State: AnyObject> {
    private var entries = FlatUInt64Map<State>()

    @inline(__always)
    func state(for key: UInt64) -> State? {
        entries[key]
    }

    @inline(__always)
    func insert(for key: UInt64, _ make: () -> State) {
        entries[key] = make()
    }

    @inline(__always)
    func take(for key: UInt64) -> State? {
        entries.removeValue(forKey: key)
    }
}

struct SWClientIDKey: Hashable, FastHashable {
    let processID: UInt64
    let high: UInt64
    let low: UInt64

    init(_ id: WebCore.ScriptExecutionContextIdentifier) {
        processID = id.processIdentifier().toUInt64()
        let uuid = WebCore.SWServer.contextIdentifierObject(id)
        high = uuid.high()
        low = uuid.low()
    }

    @inline(__always)
    var fastHash: UInt64 {
        (processID &* 0x9E37_79B9_7F4A_7C15) ^ (high &* 0xBF58_476D_1CE4_E5B9) ^ low
    }

    func hash(into hasher: inout Swift.Hasher) {
        hasher.combine(fastHash)
    }
}

struct SWContextConnectionKey: Hashable, FastHashable {
    let domain: SWDomainKey
    let coep: UInt8

    init(_ domain: WebCore.RegistrableDomain, _ coep: WebCore.CrossOriginEmbedderPolicyValue) {
        self.domain = SWDomainKey(domain)
        self.coep = coep.rawValue
    }

    static func == (lhs: SWContextConnectionKey, rhs: SWContextConnectionKey) -> Bool {
        lhs.coep == rhs.coep && lhs.domain == rhs.domain
    }

    @inline(__always)
    var fastHash: UInt64 {
        (UInt64(domain.raw.hash()) << 8) | UInt64(coep)
    }

    func hash(into hasher: inout Swift.Hasher) {
        hasher.combine(fastHash)
    }
}

// MARK: - One-Shot CompletionHandler Reply Wrapper

final class SWOneShot<Handler: ~Copyable> {
    private var handler: Handler?
    init(_ handler: consuming Handler) { self.handler = Optional(consume handler) }
    func take() -> Handler? { handler.take() }
}

final class SWContextDataBox {
    private var data: WebCore.ServiceWorkerContextData?
    let registrationKey: WebCore.ServiceWorkerRegistrationKey
    init(_ data: consuming WebCore.ServiceWorkerContextData) {
        self.registrationKey = data.registration.key
        self.data = Optional(consume data)
    }
    func take() -> WebCore.ServiceWorkerContextData? { data.take() }
}

final class SWVoidReply {
    private var handler: WTF.VoidCompletionHandler?
    init(_ handler: consuming WTF.VoidCompletionHandler) { self.handler = Optional(consume handler) }
    func complete() {
        guard var h = handler.take() else { return }
        h()
    }
}

final class SWBoolReply {
    private var handler: WTF.BoolCompletionHandler?
    init(_ handler: consuming WTF.BoolCompletionHandler) { self.handler = Optional(consume handler) }
    func complete(_ value: Bool) {
        guard var h = handler.take() else { return }
        h(value)
    }
}

private final class SWRunWorkerCallback {
    private var cxxCallback: WebCore.SWServer.RunServiceWorkerCallback?
    private var swiftCallback: (@MainActor (WebCore.SWServerToContextConnection?) -> Void)?
    init(_ callback: consuming WebCore.SWServer.RunServiceWorkerCallback) { cxxCallback = Optional(consume callback) }
    init(_ callback: @escaping @MainActor (WebCore.SWServerToContextConnection?) -> Void) { swiftCallback = callback }

    @MainActor
    func invoke(_ connection: WebCore.SWServerToContextConnection?) {
        if let cxx = cxxCallback.take() {
            cxx(connection)
        } else if let swift = swiftCallback {
            swiftCallback = nil
            swift(connection)
        }
    }
}

private enum SWShouldSkipEvent {
    case no
    case yes
}

// MARK: - SWServer::Connection State

private struct SWRegistrationReadyRequest {
    let topOrigin: WebCore.SecurityOriginData
    let clientURL: WTF.URL
    let reply: SWOneShot<WebCore.SWServer.Connection.OptionalRegistrationDataCallbackArgument>
}

@MainActor
private final class SWServerConnectionState {
    var registrationReadyRequests: [SWRegistrationReadyRequest] = []
}

@MainActor
private let swServerConnectionStates = MainThreadStateTable<SWServerConnectionState>()

// MARK: - Unified SWServerJobQueueState (replaces SWServerJobQueue.{h,cpp} whole)

@MainActor
private final class SWServerJobQueueState {
    let weakServer: WebCore.WeakPtrSWServer
    let registrationKey: WebCore.ServiceWorkerRegistrationKey
    let registrationKeyKey: SWRegistrationKeyKey
    var jobQueue: [WebCore.ServiceWorkerJobData] = []
    let jobTimer = SWMainThreadTimer()
    var workerFetchResult: WebCore.WorkerFetchResult?

    init(server: WebCore.SWServer, key: WebCore.ServiceWorkerRegistrationKey) {
        weakServer = server.weakSelf()
        registrationKey = key
        registrationKeyKey = SWRegistrationKeyKey(key)
    }

    var isEmpty: Bool { jobQueue.isEmpty }
    var count: Int { jobQueue.count }
    var firstJob: WebCore.ServiceWorkerJobData { jobQueue[0] }
    var lastJob: WebCore.ServiceWorkerJobData { jobQueue[jobQueue.count - 1] }

    func enqueueJob(_ jobData: WebCore.ServiceWorkerJobData) { jobQueue.append(jobData) }

    func isCurrentlyProcessingJob(_ jobDataIdentifier: WebCore.ServiceWorkerJobDataIdentifier) -> Bool {
        !jobQueue.isEmpty && firstJob.identifier() == jobDataIdentifier
    }

    // https://w3c.github.io/ServiceWorker/#run-job
    func runNextJob() {
        assert(!jobQueue.isEmpty)
        assert(!jobTimer.isActive)
        let weakServer = self.weakServer
        let keyKey = self.registrationKeyKey
        jobTimer.startOneShot(seconds: 0.0) {
            weakServer.get()?.runNextJobForQueue(keyKey)
        }
    }

    fileprivate func runNextJobSynchronously() {
        assert(!jobQueue.isEmpty)
        guard !jobQueue.isEmpty else { return }

        let job = firstJob
        switch job.type {
        case .Register:
            runRegisterJob(job)
        case .Unregister:
            runUnregisterJob(job)
        case .Update:
            runUpdateJob(job)
        @unknown default:
            assertionFailure()
        }
    }

    // https://w3c.github.io/ServiceWorker/#register-algorithm
    private func runRegisterJob(_ job: WebCore.ServiceWorkerJobData) {
        assert(job.type == .Register)
        guard let server = weakServer.get(), let options = job.registrationOptions.value else { return }

        if !job.isFromServiceWorkerPage && !WebCore.shouldTreatAsPotentiallyTrustworthy(job.scriptURL)
            && !server.canHandleSchemeImpl(job.scriptURL.protocol().toString())
        {
            rejectCurrentJob(WebCore.ExceptionData(code: .SecurityError, message: WTF.String("Script URL is not potentially trustworthy")))
            return
        }

        if !WTF.protocolHostAndPortAreEqual(job.scriptURL, job.clientCreationURL) {
            rejectCurrentJob(
                WebCore.ExceptionData(
                    code: .SecurityError,
                    message: WTF.String("Script origin does not match the registering client's origin")
                )
            )
            return
        }

        if !WTF.protocolHostAndPortAreEqual(job.scopeURL, job.clientCreationURL) {
            rejectCurrentJob(
                WebCore.ExceptionData(
                    code: .SecurityError,
                    message: WTF.String("Scope origin does not match the registering client's origin")
                )
            )
            return
        }

        if let registration = server.getRegistration(registrationKey) {
            if job.isFromServiceWorkerPage, let pageID = job.serviceWorkerPageIdentifier().value {
                server.didReconnectServiceWorkerPage(registration, pageID)
            }

            let newestWorker = registration.getNewestWorker().get()
            if let newestWorker,
                WTF.equalIgnoringFragmentIdentifier(job.scriptURL, newestWorker.scriptURLCopy()),
                job.workerType == newestWorker.type(),
                options.updateViaCache == registration.updateViaCache()
            {
                server.resolveRegistrationJob(job, registration.data(), .No)
                finishCurrentJob()
                return
            }

            if registration.updateViaCache() != options.updateViaCache {
                registration.setUpdateViaCache(options.updateViaCache)
            }
        } else {
            let newRegistration = WebCore.SWServerRegistration.create(
                server,
                registrationKey,
                options.updateViaCache,
                job.scopeURL,
                job.scriptURL,
                job.serviceWorkerPageIdentifier(),
                consuming: WebCore.NavigationPreloadState.defaultValue()
            )
            server.addRegistration(newRegistration)
        }

        runUpdateJob(job)
    }

    // https://w3c.github.io/ServiceWorker/#unregister-algorithm
    private func runUnregisterJob(_ job: WebCore.ServiceWorkerJobData) {
        if !WTF.protocolHostAndPortAreEqual(job.scopeURL, job.clientCreationURL) {
            rejectCurrentJob(
                WebCore.ExceptionData(code: .SecurityError, message: WTF.String("Origin of scope URL does not match the client's origin"))
            )
            return
        }

        guard let server = weakServer.get() else { return }
        guard let registration = server.getRegistration(registrationKey) else {
            server.resolveUnregistrationJob(job, registrationKey, false)
            finishCurrentJob()
            return
        }

        server.removeFromScopeToRegistrationMap(registrationKey)
        server.resolveUnregistrationJob(job, registrationKey, true)
        _ = registration.tryClear()
        finishCurrentJob()
    }

    // https://w3c.github.io/ServiceWorker/#update-algorithm
    private func runUpdateJob(_ job: WebCore.ServiceWorkerJobData) {
        guard let server = weakServer.get() else { return }
        guard let registration = server.getRegistration(registrationKey) else {
            rejectCurrentJob(
                WebCore.ExceptionData(code: .TypeError, message: WTF.String("Cannot update a null/nonexistent service worker registration"))
            )
            return
        }

        let newestWorker = registration.getNewestWorker().get()
        if job.type == .Update, let newestWorker, !WTF.equalIgnoringFragmentIdentifier(job.scriptURL, newestWorker.scriptURLCopy()) {
            rejectCurrentJob(
                WebCore.ExceptionData(
                    code: .TypeError,
                    message: WTF.String(
                        "Cannot update a service worker with a requested script URL whose newest worker has a different script URL"
                    )
                )
            )
            return
        }

        server.startScriptFetch(job, registration)
    }

    func scriptFetchFinished(
        _ jobDataIdentifier: WebCore.ServiceWorkerJobDataIdentifier,
        _ requestingProcessIdentifier: WebCore.OptionalProcessIdentifier,
        _ result: consuming WebCore.WorkerFetchResult
    ) {
        guard isCurrentlyProcessingJob(jobDataIdentifier), let server = weakServer.get() else { return }

        let job = firstJob
        guard let registration = server.getRegistration(registrationKey) else { return }

        let newestWorker = registration.getNewestWorker().get()
        if !result.error.isNull() {
            let message =
                "Script URL \(sqliteSwiftString(WebCore.PCM.urlString(job.scriptURL))) fetch resulted in error: \(sqliteSwiftString(WebCore.SWClientConnection.localizedDescription(result.error)))"
            server.rejectJob(job, WebCore.ExceptionData(code: .TypeError, message: WTF.String(message)))
            if newestWorker == nil {
                registration.clear()
            }
            finishCurrentJob()
            return
        }

        registration.setLastUpdateTime(WTF.WallTime.now())

        if let newestWorker, newestWorker.needsScriptLoading() {
            let savedResult = SWOneShot(consume result)
            server.loadWorkerScriptsSwift(newestWorker) { [weak self] _ in
                guard let saved = savedResult.take() else { return }
                self?.scriptFetchFinished(jobDataIdentifier, requestingProcessIdentifier, saved)
            }
            return
        }

        if let newestWorker,
            WTF.equalIgnoringFragmentIdentifier(newestWorker.scriptURLCopy(), job.scriptURL),
            newestWorker.type() == job.workerType,
            newestWorker.matchesScript(result.script),
            WebCore.SWServer.doCertificatesMatch(result.certificateInfo, newestWorker.certificateInfoCopy())
        {
            let scriptURLs = newestWorker.importedScriptURLs()
            if !scriptURLs.isEmpty() {
                workerFetchResult = consume result
                server.refreshImportedScriptsSwift(job, registration, scriptURLs, requestingProcessIdentifier)
                return
            }

            scriptAndImportedScriptsFetchFinished(job, registration)
            return
        }

        server.updateWorkerSwift(
            job.identifier(),
            requestingProcessIdentifier,
            registration,
            job.scriptURL,
            consume result,
            job.workerType,
            job.serviceWorkerPageIdentifier()
        )
    }

    func importedScriptsFetchFinished(
        _ jobDataIdentifier: WebCore.ServiceWorkerJobDataIdentifier,
        _ importedScripts: borrowing WebCore.ImportedScriptPairVector,
        _ requestingProcessIdentifier: WebCore.OptionalProcessIdentifier
    ) {
        guard isCurrentlyProcessingJob(jobDataIdentifier), let server = weakServer.get() else { return }

        let job = firstJob
        guard let registration = server.getRegistration(registrationKey) else { return }

        if let newestWorker = registration.getNewestWorker().get(), newestWorker.matchingImportedScripts(importedScripts) {
            scriptAndImportedScriptsFetchFinished(job, registration)
            return
        }

        guard let fetchResult = workerFetchResult.take() else { return }
        server.updateWorkerSwift(
            job.identifier(),
            requestingProcessIdentifier,
            registration,
            job.scriptURL,
            fetchResult,
            job.workerType,
            job.serviceWorkerPageIdentifier()
        )
    }

    private func scriptAndImportedScriptsFetchFinished(_ job: WebCore.ServiceWorkerJobData, _ registration: WebCore.SWServerRegistration) {
        weakServer.get()?.resolveRegistrationJob(job, registration.data(), .No)
        finishCurrentJob()
    }

    // https://w3c.github.io/ServiceWorker/#update-algorithm
    func scriptContextFailedToStart(
        _ jobDataIdentifier: WebCore.ServiceWorkerJobDataIdentifier,
        _ workerIdentifier: WebCore.ServiceWorkerIdentifier,
        _ message: WTF.String
    ) {
        guard isCurrentlyProcessingJob(jobDataIdentifier), let server = weakServer.get() else { return }

        guard let registration = server.getRegistration(registrationKey),
            let preInstallationWorker = registration.preInstallationWorker()
        else {
            #if canImport(os)
            swServerLogger.error("SWServerJobQueue::scriptContextFailedToStart registration or pre installation worker is null")
            #endif
            return
        }

        preInstallationWorker.terminate()
        registration.setPreInstallationWorker(nil)

        server.rejectJob(firstJob, WebCore.ExceptionData(code: .TypeError, message: message))
        if registration.getNewestWorker().get() == nil {
            registration.clear()
        }
        finishCurrentJob()
    }

    func scriptContextStarted(_ jobDataIdentifier: WebCore.ServiceWorkerJobDataIdentifier, _ identifier: WebCore.ServiceWorkerIdentifier) {
        guard isCurrentlyProcessingJob(jobDataIdentifier), let server = weakServer.get() else { return }

        guard let registration = server.getRegistration(registrationKey) else {
            #if canImport(os)
            swServerLogger.error("SWServerJobQueue::scriptContextStarted registration is null")
            #endif
            return
        }

        install(registration, identifier)
    }

    // https://w3c.github.io/ServiceWorker/#install
    private func install(_ registration: WebCore.SWServerRegistration, _ installingWorker: WebCore.ServiceWorkerIdentifier) {
        guard let server = weakServer.get(), let worker = server.workerByID(installingWorker).get() else {
            preconditionFailure("SWServerJobQueue::install invoked with null worker")
        }

        assert(registration.preInstallationWorker()?.identifier().isEqual(worker.identifier()) == true)
        registration.setPreInstallationWorker(nil)

        registration.updateRegistrationState(.Installing, worker)
        registration.updateWorkerState(worker, .Installing)

        server.resolveRegistrationJob(firstJob, registration.data(), .Yes)
    }

    // https://w3c.github.io/ServiceWorker/#install (after resolving promise)
    func didResolveRegistrationPromise() {
        guard let server = weakServer.get(),
            let registration = server.getRegistration(registrationKey),
            let installingWorker = registration.installingWorker()
        else {
            #if canImport(os)
            swServerLogger.error("SWServerJobQueue::didResolveRegistrationPromise with null registration or null worker")
            #endif
            return
        }

        registration.fireUpdateFoundEvent()
        server.fireInstallEvent(installingWorker)
    }

    // https://w3c.github.io/ServiceWorker/#install
    func didFinishInstall(
        _ jobDataIdentifier: WebCore.ServiceWorkerJobDataIdentifier,
        _ worker: WebCore.SWServerWorker,
        _ wasSuccessful: Bool
    ) {
        guard isCurrentlyProcessingJob(jobDataIdentifier), let registration = worker.registration() else { return }
        assert(registration.installingWorker()?.identifier().isEqual(worker.identifier()) == true)

        if !wasSuccessful {
            worker.terminate()
            registration.updateRegistrationState(.Installing, nil)
            registration.updateWorkerState(worker, .Redundant)
            if registration.getNewestWorker().get() == nil {
                registration.clear()
            }
            finishCurrentJob()
            return
        }

        if let waitingWorker = registration.waitingWorker() {
            waitingWorker.terminate()
            registration.updateWorkerState(waitingWorker, .Redundant)
        }

        registration.updateRegistrationState(.Waiting, worker)
        registration.updateRegistrationState(.Installing, nil)
        registration.updateWorkerState(worker, .Installed)

        finishCurrentJob()
        registration.tryActivate()
    }

    private func rejectCurrentJob(_ exceptionData: WebCore.ExceptionData) {
        weakServer.get()?.rejectJob(firstJob, exceptionData)
        finishCurrentJob()
    }

    // https://w3c.github.io/ServiceWorker/#finish-job
    private func finishCurrentJob() {
        assert(!jobTimer.isActive)
        if !jobQueue.isEmpty {
            jobQueue.removeFirst()
        }
        if !jobQueue.isEmpty {
            runNextJob()
        }
    }

    private func removeAllJobsMatching(_ matches: (WebCore.ServiceWorkerJobData) -> Bool) {
        var didRemoveFirstJob = false
        var kept: [WebCore.ServiceWorkerJobData] = []
        kept.reserveCapacity(jobQueue.count)
        for (index, job) in jobQueue.enumerated() {
            if matches(job) {
                if index == 0 {
                    didRemoveFirstJob = true
                }
            } else {
                kept.append(job)
            }
        }
        jobQueue = kept

        if jobTimer.isActive {
            if jobQueue.isEmpty {
                jobTimer.stop()
            }
        } else if didRemoveFirstJob && !jobQueue.isEmpty {
            runNextJob()
        }
    }

    func cancelJobsFromConnection(_ connectionIdentifier: WebCore.SWServerConnectionIdentifier) {
        removeAllJobsMatching { job in
            job.identifier().connectionIdentifier.isEqual(connectionIdentifier)
        }
    }

    func cancelJobsFromServiceWorker(_ serviceWorkerIdentifier: WebCore.ServiceWorkerIdentifier) {
        removeAllJobsMatching { job in
            job.sourceServiceWorkerIdentifier().value?.isEqual(serviceWorkerIdentifier) ?? false
        }
    }
}

// MARK: - RefreshImportedScriptsHandler

@MainActor
private final class RefreshImportedScriptsHandler {
    private var remainingItems: Int
    private var scripts = WebCore.ImportedScriptPairVector()
    private var completion: (@MainActor (borrowing WebCore.ImportedScriptPairVector) -> Void)?

    init(expectedItems: Int, completion: @escaping @MainActor (borrowing WebCore.ImportedScriptPairVector) -> Void) {
        self.remainingItems = expectedItems
        self.completion = completion
    }

    func add(url: WTF.URL, result: consuming WebCore.WorkerFetchResult) {
        if result.error.isNull() {
            scripts.append(consuming: .init(first: url, second: WebCore.SWRegistrationDatabase.copyScriptBuffer(result.script)))
        }
        remainingItems -= 1
        if remainingItems == 0, let completion = self.completion {
            self.completion = nil
            completion(scripts)
            scripts = WebCore.ImportedScriptPairVector()
        }
    }
}

// MARK: - Unified SWServerState

private struct SWOriginClients {
    var identifiers: [WebCore.ScriptExecutionContextIdentifier] = []
    var terminateServiceWorkersTimer: SWMainThreadTimer?
    var userAgent = WTF.String()
}

private struct SWDomainClients {
    var map = FlatHashMap<SWClientIDKey, WebCore.ScriptExecutionContextIdentifier>()
    var set = WebCore.ScriptExecutionContextIdentifierSet()
    var appInitiatedCount = 0
}

@MainActor
private final class SWRegistrationMatchEntry {
    let key: WebCore.ServiceWorkerRegistrationKey
    let keyKey: SWRegistrationKeyKey
    let id: UInt64
    let registration: WebCore.SWServerRegistration
    let scopeLength: Int

    init(
        key: WebCore.ServiceWorkerRegistrationKey,
        keyKey: SWRegistrationKeyKey,
        id: UInt64,
        registration: WebCore.SWServerRegistration
    ) {
        self.key = key
        self.keyKey = keyKey
        self.id = id
        self.registration = registration
        self.scopeLength = Int(key.scopeLength())
    }
}

@MainActor
private final class SWServerState {
    struct Storage {
        var scopeToRegistrationID = FlatHashMap<SWRegistrationKeyKey, SWRegistrationMatchEntry>()
        var registrationsByTopOrigin = FlatHashMap<SWOriginKey, [SWRegistrationMatchEntry]>()
        var registrations = FlatUInt64Map<WebCore.SWServerRegistration>()
        var jobQueues = FlatHashMap<SWRegistrationKeyKey, SWServerJobQueueState>()
        var runningOrTerminatingWorkers = FlatUInt64Map<WebCore.SWServerWorker>()

        var clientsByRegistrableDomain = FlatHashMap<SWDomainKey, SWDomainClients>()
        var clientIdentifiersPerOrigin = FlatHashMap<SWClientOriginKey, SWOriginClients>()
        var serviceWorkerPageIdentifierToRegistrationID = FlatHashMap<SWClientIDKey, UInt64>()
        var clientsById = FlatHashMap<SWClientIDKey, WebCore.ServiceWorkerClientData>()
        var clientsToBeCreatedById = FlatHashMap<SWClientIDKey, [WebCore.ServiceWorkerClientPendingMessage]>()
        var clientToControllingRegistration = FlatHashMap<SWClientIDKey, WebCore.ServiceWorkerRegistrationIdentifier>()
        var controlledClientsBecomesEmptyHandlers: [SWVoidReply] = []
        var visibleClientIdToInternalClientIdMap = FlatHashMap<SWUUIDKey, WebCore.ScriptExecutionContextIdentifier>()

        var pendingContextDatas: [SWContextConnectionKey: [SWContextDataBox]] = [:]
        // Preserves both worker insertion order and callback insertion order per worker.
        var serviceWorkerRunRequests:
            [SWContextConnectionKey: [(workerID: WebCore.ServiceWorkerIdentifier, callbacks: [SWRunWorkerCallback])]] = [:]

        var isProcessTerminationDelayEnabled: Bool
        var getOriginsWithRegistrationsCallbacks: [SWOneShot<WebCore.SWServer.GetOriginsWithRegistrationsCallbackArgument>] = []
        var getAllOriginsCallbacks: [SWOneShot<WebCore.SWServer.GetAllOriginsCallbackArgument>] = []
        var contextConnections = FlatHashMap<SWContextConnectionKey, WebCore.WeakPtrSWServerToContextConnection>()
        var pendingConnectionDomains: Set<SWContextConnectionKey> = []

        var importedTopOrigins: Set<SWOriginKey> = []
        var originsYetToBeImported: [SWOriginKey: [SWClientOriginKey: WebCore.ClientOrigin]] = [:]
        // Preserves callback insertion order per origin.
        var pendingOriginImportOrder: [SWOriginKey: [@MainActor () -> Void]] = [:]

        var appBoundDomains: Set<SWDomainKey> = []
        var shouldRunServiceWorkersOnMainThreadForTesting: Bool
        var hasServiceWorkerEntitlement: Bool
        var hasReceivedAppBoundDomains = false
        var originListImportComplete = false
        var clearAllCounter: UInt64 = 0
        var uniqueRegistrationCount: UInt32 = 0
        var overrideServiceWorkerRegistrationCountTestingValue: UInt32?
        var focusOrder: UInt64 = 0
        var isInspectable: WebCore.ServiceWorkerIsInspectable

        // Preserves callback insertion order per worker.
        var loadingScriptCallbacks = FlatUInt64Map<[@MainActor (Bool) -> Void]>()
    }

    var storage: Storage

    @inline(__always)
    func withStorage<R>(_ body: (inout Storage) -> R) -> R {
        body(&storage)
    }

    var scopeToRegistrationID: FlatHashMap<SWRegistrationKeyKey, SWRegistrationMatchEntry> {
        get { storage.scopeToRegistrationID }
        _modify { yield &storage.scopeToRegistrationID }
    }
    var registrationsByTopOrigin: FlatHashMap<SWOriginKey, [SWRegistrationMatchEntry]> {
        get { storage.registrationsByTopOrigin }
        _modify { yield &storage.registrationsByTopOrigin }
    }
    var registrations: FlatUInt64Map<WebCore.SWServerRegistration> {
        get { storage.registrations }
        _modify { yield &storage.registrations }
    }
    var jobQueues: FlatHashMap<SWRegistrationKeyKey, SWServerJobQueueState> {
        get { storage.jobQueues }
        _modify { yield &storage.jobQueues }
    }
    var runningOrTerminatingWorkers: FlatUInt64Map<WebCore.SWServerWorker> {
        get { storage.runningOrTerminatingWorkers }
        _modify { yield &storage.runningOrTerminatingWorkers }
    }
    var clientsByRegistrableDomain: FlatHashMap<SWDomainKey, SWDomainClients> {
        get { storage.clientsByRegistrableDomain }
        _modify { yield &storage.clientsByRegistrableDomain }
    }
    var clientIdentifiersPerOrigin: FlatHashMap<SWClientOriginKey, SWOriginClients> {
        get { storage.clientIdentifiersPerOrigin }
        _modify { yield &storage.clientIdentifiersPerOrigin }
    }
    var serviceWorkerPageIdentifierToRegistrationID: FlatHashMap<SWClientIDKey, UInt64> {
        get { storage.serviceWorkerPageIdentifierToRegistrationID }
        _modify { yield &storage.serviceWorkerPageIdentifierToRegistrationID }
    }
    var clientsById: FlatHashMap<SWClientIDKey, WebCore.ServiceWorkerClientData> {
        get { storage.clientsById }
        _modify { yield &storage.clientsById }
    }
    var clientsToBeCreatedById: FlatHashMap<SWClientIDKey, [WebCore.ServiceWorkerClientPendingMessage]> {
        get { storage.clientsToBeCreatedById }
        _modify { yield &storage.clientsToBeCreatedById }
    }
    var clientToControllingRegistration: FlatHashMap<SWClientIDKey, WebCore.ServiceWorkerRegistrationIdentifier> {
        get { storage.clientToControllingRegistration }
        _modify { yield &storage.clientToControllingRegistration }
    }
    var controlledClientsBecomesEmptyHandlers: [SWVoidReply] {
        get { storage.controlledClientsBecomesEmptyHandlers }
        _modify { yield &storage.controlledClientsBecomesEmptyHandlers }
    }
    var visibleClientIdToInternalClientIdMap: FlatHashMap<SWUUIDKey, WebCore.ScriptExecutionContextIdentifier> {
        get { storage.visibleClientIdToInternalClientIdMap }
        _modify { yield &storage.visibleClientIdToInternalClientIdMap }
    }
    var pendingContextDatas: [SWContextConnectionKey: [SWContextDataBox]] {
        get { storage.pendingContextDatas }
        _modify { yield &storage.pendingContextDatas }
    }
    var serviceWorkerRunRequests: [SWContextConnectionKey: [(workerID: WebCore.ServiceWorkerIdentifier, callbacks: [SWRunWorkerCallback])]]
    {
        get { storage.serviceWorkerRunRequests }
        _modify { yield &storage.serviceWorkerRunRequests }
    }
    var isProcessTerminationDelayEnabled: Bool {
        get { storage.isProcessTerminationDelayEnabled }
        set { storage.isProcessTerminationDelayEnabled = newValue }
    }
    var getOriginsWithRegistrationsCallbacks: [SWOneShot<WebCore.SWServer.GetOriginsWithRegistrationsCallbackArgument>] {
        get { storage.getOriginsWithRegistrationsCallbacks }
        _modify { yield &storage.getOriginsWithRegistrationsCallbacks }
    }
    var getAllOriginsCallbacks: [SWOneShot<WebCore.SWServer.GetAllOriginsCallbackArgument>] {
        get { storage.getAllOriginsCallbacks }
        _modify { yield &storage.getAllOriginsCallbacks }
    }
    var contextConnections: FlatHashMap<SWContextConnectionKey, WebCore.WeakPtrSWServerToContextConnection> {
        get { storage.contextConnections }
        _modify { yield &storage.contextConnections }
    }
    var pendingConnectionDomains: Set<SWContextConnectionKey> {
        get { storage.pendingConnectionDomains }
        _modify { yield &storage.pendingConnectionDomains }
    }
    var importedTopOrigins: Set<SWOriginKey> {
        get { storage.importedTopOrigins }
        _modify { yield &storage.importedTopOrigins }
    }
    var originsYetToBeImported: [SWOriginKey: [SWClientOriginKey: WebCore.ClientOrigin]] {
        get { storage.originsYetToBeImported }
        _modify { yield &storage.originsYetToBeImported }
    }
    var pendingOriginImportOrder: [SWOriginKey: [@MainActor () -> Void]] {
        get { storage.pendingOriginImportOrder }
        _modify { yield &storage.pendingOriginImportOrder }
    }
    var appBoundDomains: Set<SWDomainKey> {
        get { storage.appBoundDomains }
        _modify { yield &storage.appBoundDomains }
    }
    var shouldRunServiceWorkersOnMainThreadForTesting: Bool {
        get { storage.shouldRunServiceWorkersOnMainThreadForTesting }
        set { storage.shouldRunServiceWorkersOnMainThreadForTesting = newValue }
    }
    var hasServiceWorkerEntitlement: Bool {
        get { storage.hasServiceWorkerEntitlement }
        set { storage.hasServiceWorkerEntitlement = newValue }
    }
    var hasReceivedAppBoundDomains: Bool {
        get { storage.hasReceivedAppBoundDomains }
        set { storage.hasReceivedAppBoundDomains = newValue }
    }
    var originListImportComplete: Bool {
        get { storage.originListImportComplete }
        set { storage.originListImportComplete = newValue }
    }
    var clearAllCounter: UInt64 {
        get { storage.clearAllCounter }
        set { storage.clearAllCounter = newValue }
    }
    var uniqueRegistrationCount: UInt32 {
        get { storage.uniqueRegistrationCount }
        set { storage.uniqueRegistrationCount = newValue }
    }
    var overrideServiceWorkerRegistrationCountTestingValue: UInt32? {
        get { storage.overrideServiceWorkerRegistrationCountTestingValue }
        set { storage.overrideServiceWorkerRegistrationCountTestingValue = newValue }
    }
    var focusOrder: UInt64 {
        get { storage.focusOrder }
        set { storage.focusOrder = newValue }
    }
    var isInspectable: WebCore.ServiceWorkerIsInspectable {
        get { storage.isInspectable }
        set { storage.isInspectable = newValue }
    }
    var loadingScriptCallbacks: FlatUInt64Map<[@MainActor (Bool) -> Void]> {
        get { storage.loadingScriptCallbacks }
        _modify { yield &storage.loadingScriptCallbacks }
    }

    init(
        isProcessTerminationDelayEnabled: Bool,
        shouldRunServiceWorkersOnMainThreadForTesting: Bool,
        hasServiceWorkerEntitlement: Bool,
        overrideServiceWorkerRegistrationCountTestingValue: UInt32?,
        isInspectable: WebCore.ServiceWorkerIsInspectable
    ) {
        storage = Storage(
            isProcessTerminationDelayEnabled: isProcessTerminationDelayEnabled,
            shouldRunServiceWorkersOnMainThreadForTesting: shouldRunServiceWorkersOnMainThreadForTesting,
            hasServiceWorkerEntitlement: hasServiceWorkerEntitlement,
            overrideServiceWorkerRegistrationCountTestingValue: overrideServiceWorkerRegistrationCountTestingValue,
            isInspectable: isInspectable
        )
    }
}

@MainActor
private let swServerStates = MainThreadStateTable<SWServerState>()

// MARK: - SWServer::Connection Implementation

extension WebCore.SWServer.Connection {
    @MainActor
    private var connectionState: SWServerConnectionState {
        let key = m_swiftKey.toUInt64()
        if let existing = swServerConnectionStates.state(for: key) {
            return existing
        }
        let created = SWServerConnectionState()
        swServerConnectionStates.insert(for: key) { created }
        return created
    }

    /// Implements `swiftDestroy()`.
    @cxx
    @implementation
    @MainActor
    public func swiftDestroy() {
        if let state = swServerConnectionStates.take(for: m_swiftKey.toUInt64()) {
            let requests = state.registrationReadyRequests
            state.registrationReadyRequests.removeAll()
            for request in requests {
                if var h = request.reply.take()?.take() { h(consuming: .init()) }
            }
        }
    }

    /// Implements `didResolveRegistrationPromise(_:)`.
    @cxx
    @implementation
    @MainActor
    public func didResolveRegistrationPromise(_ key: WebCore.ServiceWorkerRegistrationKey) {
        if let server = server() {
            server.didResolveRegistrationPromise(self, key)
        }
    }

    /// Implements `doRegistrationMatching(_:_:_:)`.
    @cxx
    @implementation
    @MainActor
    public func doRegistrationMatching(
        _ topOrigin: WebCore.SecurityOriginData,
        _ clientURL: WTF.URL,
        _ callback: WebCore.SWServer.Connection.OptionalRegistrationDataCallbackArgument
    ) {
        let reply = SWOneShot(callback.take())
        guard let server = server() else {
            if var h = reply.take() { h(consuming: .init()) }
            return
        }

        let weakConn = weakSelf()
        server.importRegistrationsForOriginSwift(topOrigin) {
            guard var h = reply.take() else { return }
            guard let conn = weakConn.get(), let server = conn.server(),
                let registration = server.doRegistrationMatchingSync(topOrigin, clientURL).get()
            else {
                h(consuming: .init())
                return
            }
            h(consuming: .init(registration.data()))
        }
    }

    /// Implements `whenRegistrationReady(_:_:_:)`.
    @cxx
    @implementation
    @MainActor
    public func whenRegistrationReady(
        _ topOrigin: WebCore.SecurityOriginData,
        _ clientURL: WTF.URL,
        _ callback: WebCore.SWServer.Connection.OptionalRegistrationDataCallbackArgument
    ) {
        let reply = SWOneShot(callback)
        guard let server = server() else {
            if var h = reply.take()?.take() { h(consuming: .init()) }
            return
        }

        let weakConn = weakSelf()
        server.importRegistrationsForOriginSwift(topOrigin) {
            guard let conn = weakConn.get() else {
                if var h = reply.take()?.take() { h(consuming: .init()) }
                return
            }
            if let server = conn.server(),
                let registration = server.doRegistrationMatchingSync(topOrigin, clientURL).get(),
                registration.activeWorker() != nil
            {
                if var h = reply.take()?.take() { h(consuming: .init(registration.data())) }
                return
            }
            conn.connectionState.registrationReadyRequests.append(
                SWRegistrationReadyRequest(topOrigin: topOrigin, clientURL: clientURL, reply: reply)
            )
        }
    }

    /// Implements `storeRegistrationsOnDisk(_:)`.
    @cxx
    @implementation
    @MainActor
    public func storeRegistrationsOnDisk(_ callback: WebCore.VoidCompletionHandlerArgument) {
        if let server = server() {
            server.storeRegistrationsOnDisk(callback)
        } else {
            var handler = callback.take()
            handler()
        }
    }

    /// Implements `resolveRegistrationReadyRequests(_:)`.
    @cxx
    @implementation
    @MainActor
    public func resolveRegistrationReadyRequests(_ registration: WebCore.SWServerRegistration) {
        var remaining: [SWRegistrationReadyRequest] = []
        for request in connectionState.registrationReadyRequests {
            if registration.keyValue().isMatching(request.topOrigin, request.clientURL) {
                if var h = request.reply.take()?.take() { h(consuming: .init(registration.data())) }
            } else {
                remaining.append(request)
            }
        }
        connectionState.registrationReadyRequests = remaining
    }

    /// Implements `finishFetchingScriptInServer(_:_:_:)`.
    @cxx
    @implementation
    @MainActor
    public func finishFetchingScriptInServer(
        _ jobDataIdentifier: WebCore.ServiceWorkerJobDataIdentifier,
        _ registrationKey: WebCore.ServiceWorkerRegistrationKey,
        _ result: WebCore.SWServer.Connection.WorkerFetchResultArgument
    ) {
        if let server = server() {
            server.scriptFetchFinished(jobDataIdentifier, registrationKey, WebCore.OptionalProcessIdentifier(identifier()), result)
        }
    }

    /// Implements `addServiceWorkerRegistrationInServer(_:)`.
    @cxx
    @implementation
    @MainActor
    public func addServiceWorkerRegistrationInServer(_ identifier: WebCore.ServiceWorkerRegistrationIdentifier) {
        if let server = server() {
            server.addClientServiceWorkerRegistration(self, identifier)
        }
    }

    /// Implements `removeServiceWorkerRegistrationInServer(_:)`.
    @cxx
    @implementation
    @MainActor
    public func removeServiceWorkerRegistrationInServer(_ identifier: WebCore.ServiceWorkerRegistrationIdentifier) {
        if let server = server() {
            server.removeClientServiceWorkerRegistration(self, identifier)
        }
    }

    /// Implements `registerServiceWorkerInServer(_:)`.
    @cxx
    @implementation
    @MainActor
    public func registerServiceWorkerInServer(_ identifier: WebCore.ServiceWorkerIdentifier) {
        if let server = server() {
            server.registerServiceWorkerConnection(self, identifier)
        }
    }

    /// Implements `unregisterServiceWorkerInServer(_:)`.
    @cxx
    @implementation
    @MainActor
    public func unregisterServiceWorkerInServer(_ identifier: WebCore.ServiceWorkerIdentifier) {
        if let server = server() {
            server.unregisterServiceWorkerConnection(self, identifier)
        }
    }

    /// Implements `startBackgroundFetch(_:_:_:_:_:)`.
    @cxx
    @implementation
    @MainActor
    public func startBackgroundFetch(
        _ registrationIdentifier: WebCore.ServiceWorkerRegistrationIdentifier,
        _ backgroundFetchIdentifier: WTF.String,
        _ requests: WebCore.BackgroundFetchEngine.BackgroundFetchRequestVector,
        _ options: WebCore.BackgroundFetchOptions,
        _ callback: WebCore.SWServer.Connection.ExceptionOrBackgroundFetchInformationCallbackArgument
    ) {
        guard let server = server() else {
            var handler = callback.take()
            handler(consuming: WTF.makeUnexpected(WebCore.ExceptionData(code: .InvalidStateError, message: WTF.String("No server found"))))
            return
        }
        guard let registration = server.getRegistration(registrationIdentifier) else {
            var handler = callback.take()
            handler(
                consuming: WTF.makeUnexpected(WebCore.ExceptionData(code: .InvalidStateError, message: WTF.String("No registration found")))
            )
            return
        }

        let key = registration.keyValue()
        let origin = WebCore.ClientOrigin(topOrigin: key.topOriginCopy(), clientOrigin: WebCore.SecurityOriginData.fromURL(key.scopeCopy()))
        let weakServer = server.weakSelf()
        let savedCallback = SWOneShot(callback.take())

        server.requestBackgroundFetchPermission(
            origin,
            consuming: .init { result in
                guard var handler = savedCallback.take() else { return }
                guard let server = weakServer.get(), result else {
                    handler(
                        consuming: WTF.makeUnexpected(
                            WebCore.ExceptionData(code: .NotAllowedError, message: WTF.String("Background fetch permission is denied"))
                        )
                    )
                    return
                }
                guard let registration = server.getRegistration(registrationIdentifier) else {
                    handler(
                        consuming: WTF.makeUnexpected(
                            WebCore.ExceptionData(code: .InvalidStateError, message: WTF.String("No registration found"))
                        )
                    )
                    return
                }
                guard registration.activeWorker() != nil else {
                    handler(consuming: WTF.makeUnexpected(WebCore.ExceptionData(code: .TypeError, message: WTF.String("No active worker"))))
                    return
                }
                server.backgroundFetchEngine()
                    .startBackgroundFetch(
                        registration,
                        backgroundFetchIdentifier,
                        requests,
                        options,
                        .init(consuming: handler)
                    )
            }
        )
    }

    /// Implements `backgroundFetchInformation(_:_:_:)`.
    @cxx
    @implementation
    @MainActor
    public func backgroundFetchInformation(
        _ registrationIdentifier: WebCore.ServiceWorkerRegistrationIdentifier,
        _ backgroundFetchIdentifier: WTF.String,
        _ callback: WebCore.SWServer.Connection.ExceptionOrBackgroundFetchInformationCallbackArgument
    ) {
        guard let server = server() else {
            var handler = callback.take()
            handler(consuming: WTF.makeUnexpected(WebCore.ExceptionData(code: .InvalidStateError, message: WTF.String("No server found"))))
            return
        }
        guard let registration = server.getRegistration(registrationIdentifier) else {
            var handler = callback.take()
            handler(
                consuming: WTF.makeUnexpected(WebCore.ExceptionData(code: .InvalidStateError, message: WTF.String("No registration found")))
            )
            return
        }
        server.backgroundFetchEngine().backgroundFetchInformation(registration, backgroundFetchIdentifier, callback)
    }

    /// Implements `backgroundFetchIdentifiers(_:_:)`.
    @cxx
    @implementation
    @MainActor
    public func backgroundFetchIdentifiers(
        _ registrationIdentifier: WebCore.ServiceWorkerRegistrationIdentifier,
        _ callback: WebCore.StringVectorCompletionHandlerArgument
    ) {
        guard let server = server(), let registration = server.getRegistration(registrationIdentifier) else {
            var handler = callback.take()
            handler(consuming: .init())
            return
        }
        server.backgroundFetchEngine().backgroundFetchIdentifiers(registration, callback)
    }

    /// Implements `abortBackgroundFetch(_:_:_:)`.
    @cxx
    @implementation
    @MainActor
    public func abortBackgroundFetch(
        _ registrationIdentifier: WebCore.ServiceWorkerRegistrationIdentifier,
        _ backgroundFetchIdentifier: WTF.String,
        _ callback: WebCore.BoolCompletionHandlerArgument
    ) {
        guard let server = server(), let registration = server.getRegistration(registrationIdentifier) else {
            var handler = callback.take()
            handler(false)
            return
        }
        server.backgroundFetchEngine().abortBackgroundFetch(registration, backgroundFetchIdentifier, callback)
    }

    /// Implements `matchBackgroundFetch(_:_:_:_:)`.
    @cxx
    @implementation
    @MainActor
    public func matchBackgroundFetch(
        _ registrationIdentifier: WebCore.ServiceWorkerRegistrationIdentifier,
        _ backgroundFetchIdentifier: WTF.String,
        _ options: WebCore.RetrieveRecordsOptions,
        _ callback: WebCore.SWServer.Connection.MatchBackgroundFetchCallbackArgument
    ) {
        guard let server = server(), let registration = server.getRegistration(registrationIdentifier) else {
            var handler = callback.take()
            handler(consuming: .init())
            return
        }
        server.backgroundFetchEngine()
            .matchBackgroundFetch(
                registration,
                backgroundFetchIdentifier,
                options,
                callback
            )
    }

    /// Implements `retrieveRecordResponse(_:_:)`.
    @cxx
    @implementation
    @MainActor
    public func retrieveRecordResponse(
        _ recordIdentifier: WebCore.BackgroundFetchRecordIdentifier,
        _ callback: WebCore.SWServer.Connection.RetrieveRecordResponseCallbackArgument
    ) {
        if let server = server() {
            server.backgroundFetchEngine().retrieveRecordResponse(recordIdentifier, callback)
        } else {
            var handler = callback.take()
            handler(consuming: WTF.makeUnexpected(WebCore.ExceptionData(code: .InvalidStateError, message: WTF.String("No server found"))))
        }
    }

    /// Implements `retrieveRecordResponseBody(_:_:)`.
    @cxx
    @implementation
    @MainActor
    public func retrieveRecordResponseBody(
        _ recordIdentifier: WebCore.BackgroundFetchRecordIdentifier,
        _ callback: WebCore.SWServer.Connection.RetrieveRecordResponseBodyCallbackArgument
    ) {
        if let server = server() {
            server.backgroundFetchEngine().retrieveRecordResponseBody(recordIdentifier, callback)
        } else {
            let handler = callback.take()
            handler(
                consuming: WTF.makeUnexpected(
                    WebCore.ResourceError(WTF.String(WebCore.errorDomainWebKitInternal), 0, WTF.URL(), WTF.String("No server found"))
                )
            )
        }
    }
}

// MARK: - SWServer Implementation

extension WebCore.SWServer {
    @MainActor
    private var state: SWServerState {
        // swift-format-ignore: NeverForceUnwrap
        swServerStates.state(for: m_swiftKey.toUInt64())!
    }

    @MainActor
    private func maxRegistrationCount() -> UInt32 {
        state.overrideServiceWorkerRegistrationCountTestingValue ?? 3
    }

    @MainActor
    private func allowLoopbackIPAddress(_ domain: WTF.String) -> Bool {
        if !WebCore.SWServer.isLocalHostOrLoopbackIPAddress(domain) { return false }
        if state.overrideServiceWorkerRegistrationCountTestingValue != nil { return false }
        return true
    }

    /// Implements `swiftInit(_:_:_:_:_:_:)`.
    @cxx
    @implementation
    @MainActor
    public func swiftInit(
        _ processTerminationDelayEnabled: Bool,
        _ registrationDatabaseDirectory: WTF.String,
        _ shouldRunServiceWorkersOnMainThreadForTesting: Bool,
        _ hasServiceWorkerEntitlement: Bool,
        _ overrideServiceWorkerRegistrationCountTestingValue: WebCore.OptionalUnsigned,
        _ inspectable: WebCore.ServiceWorkerIsInspectable
    ) {
        let newState = SWServerState(
            isProcessTerminationDelayEnabled: processTerminationDelayEnabled,
            shouldRunServiceWorkersOnMainThreadForTesting: shouldRunServiceWorkersOnMainThreadForTesting,
            hasServiceWorkerEntitlement: hasServiceWorkerEntitlement,
            overrideServiceWorkerRegistrationCountTestingValue: overrideServiceWorkerRegistrationCountTestingValue.value,
            isInspectable: inspectable
        )
        swServerStates.insert(for: m_swiftKey.toUInt64()) { newState }

        if registrationDatabaseDirectory.isEmpty() {
            #if canImport(os)
            swServerLogger.log("No path to store the service worker registrations")
            #endif
        }

        if let store = m_registrationStore.get() {
            let weakServer = weakSelf()
            store.importOriginList(
                .init(
                    consuming: .init { result in
                        MainActor.assumeIsolated {
                            guard let server = weakServer.get() else { return }
                            if let origins = result.value, !server.state.originListImportComplete {
                                for origin in origins {
                                    server.m_originStore.get().add(origin.topOrigin)
                                    let clientOriginKey = SWClientOriginKey(origin)
                                    server.state.originsYetToBeImported[clientOriginKey.topOrigin, default: [:]][clientOriginKey] = origin
                                }
                            }
                            server.state.originListImportComplete = true
                            server.m_originStore.get().importComplete()
                            server.performGetOriginsWithRegistrationsCallbacks()
                        }
                    }
                )
            )
        } else {
            m_originStore.get().importComplete()
        }
    }

    /// Implements `swiftDestroy()`.
    @cxx
    @implementation
    @MainActor
    public func swiftDestroy() {
        if let oldState = swServerStates.take(for: m_swiftKey.toUInt64()) {
            for queue in oldState.jobQueues.values {
                queue.jobTimer.stop()
            }
            for clients in oldState.clientIdentifiersPerOrigin.values {
                clients.terminateServiceWorkersTimer?.stop()
            }
        }
    }

    /// Implements `close()`.
    @cxx
    @implementation
    @MainActor
    public func close() {
        // Destroy remaining connections before SWServer is destroyed.
        _ = takeAllConnections()

        fireAllOriginImportCallbacks()

        let originsCallbacks = state.getOriginsWithRegistrationsCallbacks
        state.getOriginsWithRegistrationsCallbacks.removeAll()
        for callback in originsCallbacks { if var h = callback.take()?.take() { h(WebCore.SecurityOriginDataSet()) } }

        let allOriginsCallbacks = state.getAllOriginsCallbacks
        state.getAllOriginsCallbacks.removeAll()
        for callback in allOriginsCallbacks { if var h = callback.take()?.take() { h(consuming: WebCore.ClientOriginSet()) } }

        var runningWorkers: [WebCore.SWServerWorker] = []
        for key in state.runningOrTerminatingWorkers.keys.sorted() {
            if let worker = state.runningOrTerminatingWorkers[key], worker.isRunning() {
                runningWorkers.append(worker)
            }
        }
        for worker in runningWorkers {
            worker.terminate()
        }

        let loadingCallbacks = state.loadingScriptCallbacks
        state.loadingScriptCallbacks.removeAll()
        for callbacks in loadingCallbacks.values {
            for callback in callbacks {
                callback(false)
            }
        }
    }

    // MARK: - Registration Lookup & Lifecycle

    /// Implements `getRegistrationWeak(_:)`.
    @cxx
    @implementation
    @MainActor
    public func getRegistrationWeak(_ identifier: WebCore.ServiceWorkerRegistrationIdentifier) -> WebCore.WeakPtrSWServerRegistration {
        state.registrations[identifier.toUInt64()]?.weakSelf() ?? WebCore.WeakPtrSWServerRegistration()
    }

    @MainActor
    private static func removeRegistrationMatchEntry(_ keyKey: SWRegistrationKeyKey, from state: SWServerState) {
        guard var entries = state.registrationsByTopOrigin[keyKey.topOrigin] else { return }
        if let index = entries.firstIndex(where: { $0.keyKey == keyKey }) {
            entries.remove(at: index)
            if entries.isEmpty {
                state.registrationsByTopOrigin.removeValue(forKey: keyKey.topOrigin)
            } else {
                state.registrationsByTopOrigin[keyKey.topOrigin] = entries
            }
        }
    }

    @MainActor
    fileprivate func runNextJobForQueue(_ keyKey: SWRegistrationKeyKey) {
        state.jobQueues[keyKey]?.runNextJobSynchronously()
    }

    /// Implements `getRegistrationWeak(_:)`.
    @cxx
    @implementation
    @MainActor
    public func getRegistrationWeak(_ registrationKey: WebCore.ServiceWorkerRegistrationKey) -> WebCore.WeakPtrSWServerRegistration {
        let keyKey = SWRegistrationKeyKey(registrationKey)
        guard let entry = state.withStorage({ $0.scopeToRegistrationID[keyKey] }) else {
            return WebCore.WeakPtrSWServerRegistration()
        }
        return entry.registration.weakSelf()
    }

    @cxx
    @implementation
    @MainActor
    func addRegistration(_ registration: WebCore.RefSWServerRegistration) {
        let state = self.state
        let reg = registration.get()
        let key = reg.keyValue()
        let keyKey = SWRegistrationKeyKey(key)
        let regID = reg.identifierValue().toUInt64()
        let isLoopback = allowLoopbackIPAddress(key.topOriginCopy()[.Host])
        let pageID = reg.serviceWorkerPageIdentifier().value
        let entry = SWRegistrationMatchEntry(key: key, keyKey: keyKey, id: regID, registration: reg)

        m_originStore.get().add(key.topOriginCopy())

        state.withStorage { s in
            if s.scopeToRegistrationID[keyKey] == nil && !isLoopback {
                s.uniqueRegistrationCount &+= 1
            }
            if let pageID {
                s.serviceWorkerPageIdentifierToRegistrationID[SWClientIDKey(pageID)] = regID
            }
            assert(s.scopeToRegistrationID[keyKey] == nil)
            s.scopeToRegistrationID[keyKey] = entry
            s.registrationsByTopOrigin[keyKey.topOrigin, default: []].append(entry)
            assert(s.registrations[regID] == nil)
            s.registrations[regID] = reg
        }
    }

    @cxx
    @implementation
    @MainActor
    func removeRegistration(_ registrationID: WebCore.ServiceWorkerRegistrationIdentifier) {
        let state = self.state
        let regID = registrationID.toUInt64()
        guard let registration = state.withStorage({ $0.registrations.removeValue(forKey: regID) }) else {
            preconditionFailure()
        }

        let pageID = registration.serviceWorkerPageIdentifier().value
        let key = registration.keyValue()
        let keyKey = SWRegistrationKeyKey(key)
        let isLoopback = WebCore.SWServer.isLocalHostOrLoopbackIPAddress(key.topOriginCopy()[.Host])

        state.withStorage { s in
            if let pageID {
                s.serviceWorkerPageIdentifierToRegistrationID.removeValue(forKey: SWClientIDKey(pageID))
            }
            if s.scopeToRegistrationID[keyKey]?.id == regID {
                s.scopeToRegistrationID.removeValue(forKey: keyKey)
                if var entries = s.registrationsByTopOrigin[keyKey.topOrigin] {
                    entries.removeAll { $0.keyKey == keyKey }
                    if entries.isEmpty {
                        s.registrationsByTopOrigin.removeValue(forKey: keyKey.topOrigin)
                    } else {
                        s.registrationsByTopOrigin[keyKey.topOrigin] = entries
                    }
                }
                if !isLoopback {
                    s.uniqueRegistrationCount &-= 1
                }
            }
        }

        m_originStore.get().remove(key.topOriginCopy())
        if let store = m_registrationStore.get() {
            store.removeRegistration(key)
        }

        backgroundFetchEngine().remove(registration)
    }

    @cxx
    @implementation
    @MainActor
    func removeFromScopeToRegistrationMap(_ key: WebCore.ServiceWorkerRegistrationKey) {
        let state = self.state
        let keyKey = SWRegistrationKeyKey(key)
        let isLoopback = allowLoopbackIPAddress(key.topOriginCopy()[.Host])
        state.withStorage { s in
            if s.scopeToRegistrationID.removeValue(forKey: keyKey) != nil {
                if var entries = s.registrationsByTopOrigin[keyKey.topOrigin] {
                    entries.removeAll { $0.keyKey == keyKey }
                    if entries.isEmpty {
                        s.registrationsByTopOrigin.removeValue(forKey: keyKey.topOrigin)
                    } else {
                        s.registrationsByTopOrigin[keyKey.topOrigin] = entries
                    }
                }
                if !isLoopback {
                    s.uniqueRegistrationCount &-= 1
                }
            }
        }
    }

    @cxx
    @implementation
    @MainActor
    func didReconnectServiceWorkerPage(
        _ registration: WebCore.SWServerRegistration,
        _ newServiceWorkerPageIdentifier: WebCore.ScriptExecutionContextIdentifier
    ) {
        if let previousIdentifier = registration.serviceWorkerPageIdentifier().value {
            state.serviceWorkerPageIdentifierToRegistrationID.removeValue(forKey: SWClientIDKey(previousIdentifier))
        }

        registration.setServiceWorkerPageIdentifier(.init(newServiceWorkerPageIdentifier))
        state.serviceWorkerPageIdentifierToRegistrationID[SWClientIDKey(newServiceWorkerPageIdentifier)] = registration.identifierValue()
            .toUInt64()

        replaceContextConnectionIfNotInServiceWorkerPageProcess(registration, newServiceWorkerPageIdentifier)
    }

    @MainActor
    private func replaceContextConnectionIfNotInServiceWorkerPageProcess(
        _ registration: WebCore.SWServerRegistration,
        _ serviceWorkerPageIdentifier: WebCore.ScriptExecutionContextIdentifier
    ) {
        let site = WebCore.Site(registration.keyValue().topOriginCopy())
        let pageProcessID = serviceWorkerPageIdentifier.processIdentifier()

        var connectionsToReplace: [WebCore.SWServerToContextConnection] = []
        for connection in contextConnectionsForDomain(swSiteDomain(site)) where !connection.webProcessIdentifier().isEqual(pageProcessID) {
            connectionsToReplace.append(connection)
        }

        for connection in connectionsToReplace {
            removeContextConnection(connection, .init(serviceWorkerPageIdentifier))
            connection.connectionIsNoLongerNeeded()
        }
    }

    /// Implements `getRegistrations(_:_:_:)`.
    @cxx
    @implementation
    @MainActor
    public func getRegistrations(
        _ topOrigin: WebCore.SecurityOriginData,
        _ clientURL: WTF.URL,
        _ callback: WebCore.SWServer.GetRegistrationsCallbackArgument
    ) {
        let reply = SWOneShot(callback.take())
        let weakServer = weakSelf()
        importRegistrationsForOriginSwift(topOrigin) {
            guard var h = reply.take() else { return }
            guard let server = weakServer.get() else {
                h(consuming: WebCore.ServiceWorkerRegistrationDataVector())
                return
            }
            let serverState = server.state
            var matching: [WebCore.SWServerRegistration] = []
            if let entries = serverState.registrationsByTopOrigin[SWOriginKey(topOrigin)] {
                matching.reserveCapacity(entries.count)
                for entry in entries where entry.key.originIsMatching(topOrigin, clientURL) {
                    matching.append(entry.registration)
                }
            }
            matching.sort { $0.creationTime().secondsSinceEpoch().seconds() < $1.creationTime().secondsSinceEpoch().seconds() }
            var result = WebCore.ServiceWorkerRegistrationDataVector()
            result.reserveInitialCapacity(matching.count)
            for reg in matching {
                result.append(consuming: reg.data())
            }
            h(consuming: result)
        }
    }

    /// Implements `doRegistrationMatchingSync(_:_:)`.
    @cxx
    @implementation
    @MainActor
    public func doRegistrationMatchingSync(
        _ topOrigin: WebCore.SecurityOriginData,
        _ clientURL: WTF.URL
    ) -> WebCore.RefPtrSWServerRegistration {
        assert(isImportCompletedForOrigin(topOrigin))
        let state = self.state
        guard let entries = state.registrationsByTopOrigin[SWOriginKey(topOrigin)] else {
            return WebCore.RefPtrSWServerRegistration()
        }
        var selected: WebCore.SWServerRegistration?
        var selectedScopeLength = 0
        for entry in entries {
            if !entry.key.isMatching(topOrigin, clientURL) { continue }
            if selected == nil || selectedScopeLength < entry.scopeLength {
                selected = entry.registration
                selectedScopeLength = entry.scopeLength
            }
        }
        if let selected { return WebCore.RefPtrSWServerRegistration(selected) }
        return WebCore.RefPtrSWServerRegistration()
    }

    /// Implements `storeRegistrationsOnDisk(_:)`.
    @cxx
    @implementation
    @MainActor
    public func storeRegistrationsOnDisk(_ callback: WebCore.VoidCompletionHandlerArgument) {
        if let store = m_registrationStore.get() {
            store.closeFiles(callback)
        } else {
            var handler = callback.take()
            handler()
        }
    }

    // MARK: - Clearing & Origin Import

    /// Implements `isImportCompletedForOrigin(_:)`.
    @cxx
    @implementation
    @MainActor
    public func isImportCompletedForOrigin(_ topOrigin: WebCore.SecurityOriginData) -> Bool {
        if topOrigin.isNull() || topOrigin.isOpaque() { return true }
        return state.importedTopOrigins.contains(SWOriginKey(topOrigin))
    }

    @MainActor
    private func originImportComplete(_ topOrigin: WebCore.SecurityOriginData) {
        let state = self.state
        let originKey = SWOriginKey(topOrigin)
        state.importedTopOrigins.insert(originKey)
        state.originsYetToBeImported.removeValue(forKey: originKey)
        let callbacks = state.pendingOriginImportOrder.removeValue(forKey: originKey) ?? []
        for callback in callbacks {
            callback()
        }
    }

    @MainActor
    private func fireAllOriginImportCallbacks() {
        let pending = state.pendingOriginImportOrder
        state.pendingOriginImportOrder.removeAll()
        for callbacks in pending.values {
            for callback in callbacks {
                callback()
            }
        }
    }

    /// Implements `importRegistrationsForOrigin(_:_:)`.
    @cxx
    @implementation
    @MainActor
    public func importRegistrationsForOrigin(
        _ topOrigin: WebCore.SecurityOriginData,
        _ callback: WebCore.VoidCompletionHandlerArgument
    ) {
        let reply = SWVoidReply(callback.take())
        importRegistrationsForOriginSwift(topOrigin) {
            reply.complete()
        }
    }

    @MainActor
    func importRegistrationsForOriginSwift(_ topOrigin: WebCore.SecurityOriginData, _ callback: @escaping @MainActor () -> Void) {
        if topOrigin.isNull() || topOrigin.isOpaque() {
            callback()
            return
        }

        let state = self.state
        let originKey = SWOriginKey(topOrigin)
        if state.importedTopOrigins.contains(originKey) {
            callback()
            return
        }

        if state.originListImportComplete && state.originsYetToBeImported[originKey] == nil {
            state.importedTopOrigins.insert(originKey)
            callback()
            return
        }

        let isNew = state.pendingOriginImportOrder[originKey] == nil
        state.pendingOriginImportOrder[originKey, default: []].append(callback)
        if !isNew { return }

        guard m_registrationStore.get() != nil else {
            originImportComplete(topOrigin)
            return
        }

        guard let store = m_registrationStore.get() else {
            originImportComplete(topOrigin)
            return
        }
        let weakServer = weakSelf()
        let clearAllCounter = state.clearAllCounter
        store.importRegistrationsForOrigin(
            topOrigin,
            .init(
                consuming: .init { (result: consuming _) in
                    var pendingResult = Optional(consume result)
                    MainActor.assumeIsolated {
                        guard let server = weakServer.get() else { return }
                        _ = clearAllCounter
                        guard let optRegistrations = pendingResult.take() else {
                            server.originImportComplete(topOrigin)
                            return
                        }
                        var registrations = Self.takeOptionalRegistrations(consuming: optRegistrations)
                        guard !registrations.isEmpty() else {
                            server.originImportComplete(topOrigin)
                            return
                        }
                        var remaining = registrations.size()
                        for i in 0..<registrations.size() {
                            server.addRegistrationFromStoreSwift(Self.takeRegistrationAt(&registrations, i)) {
                                remaining -= 1
                                if remaining == 0 {
                                    server.originImportComplete(topOrigin)
                                }
                            }
                        }
                    }
                }
            )
        )
    }

    /// Implements `addRegistrationFromStore(_:_:)`.
    @cxx
    @implementation
    @MainActor
    public func addRegistrationFromStore(
        _ data: WebCore.ServiceWorkerContextDataArgument,
        _ completionHandler: WebCore.VoidCompletionHandlerArgument
    ) {
        let reply = SWVoidReply(completionHandler.take())
        addRegistrationFromStoreSwift(data.take()) {
            reply.complete()
        }
    }

    @MainActor
    private func addRegistrationFromStoreSwift(
        _ data: consuming WebCore.ServiceWorkerContextData,
        _ completion: @escaping @MainActor () -> Void
    ) {
        precondition(WTF.isMainThread())
        let registrationKey = data.registration.key
        assert(state.scopeToRegistrationID[SWRegistrationKeyKey(registrationKey)] == nil)

        let domain = WebCore.RegistrableDomain(registrationKey.topOriginCopy())
        let isRegistered = state.scopeToRegistrationID[SWRegistrationKeyKey(registrationKey)] != nil
        let weakServer = weakSelf()
        let dataBox = SWContextDataBox(consume data)
        validateRegistrationDomainSwift(domain, .Register, isRegistered) { isValid in
            precondition(WTF.isMainThread())
            guard let server = weakServer.get(), let data = dataBox.take() else {
                completion()
                return
            }
            if server.state.hasServiceWorkerEntitlement || isValid {
                let registration = WebCore.SWServerRegistration.create(
                    server,
                    data.registration.key,
                    data.registration.updateViaCache,
                    data.registration.scopeURL,
                    data.scriptURL,
                    data.serviceWorkerPageIdentifier,
                    consuming: data.navigationPreloadState
                )
                registration.get().setLastUpdateTime(data.registration.lastUpdateTime)
                server.addRegistration(registration)

                let lastNav = server.clientIsAppInitiatedForRegistrableDomain(swSiteDomain(WebCore.Site(registrationKey.topOriginCopy())))
                let worker = registration.get()
                    .createWorkerFromContextData(
                        server,
                        registrationKey,
                        registration.get().identifierValue(),
                        data,
                        lastNav
                    )
                worker.get().setNeedsScriptLoading()
                registration.get().updateRegistrationState(.Active, worker.get())
                worker.get().setState(.Activated)
            }
            completion()
        }
    }

    /// Implements `loadWorkerScripts(_:_:)`.
    @cxx
    @implementation
    @MainActor
    public func loadWorkerScripts(_ worker: WebCore.SWServerWorker, _ callback: WebCore.BoolCompletionHandlerArgument) {
        let reply = SWBoolReply(callback.take())
        loadWorkerScriptsSwift(worker) { success in
            reply.complete(success)
        }
    }

    @MainActor
    func loadWorkerScriptsSwift(_ worker: WebCore.SWServerWorker, _ callback: @escaping @MainActor (Bool) -> Void) {
        guard let store = m_registrationStore.get() else {
            callback(false)
            return
        }

        let workerID = worker.identifier()
        let workerIDKey = workerID.toUInt64()
        let isNew = state.loadingScriptCallbacks[workerIDKey] == nil
        state.loadingScriptCallbacks[workerIDKey, default: []].append(callback)
        if !isNew { return }

        let weakServer = weakSelf()
        store.retrieveWorkerScripts(
            workerID,
            worker.registrationKeyValue(),
            worker.scriptURLCopy(),
            worker.importedScriptURLs(),
            .init(
                consuming: .init { (result: consuming _) in
                    let success = Bool(fromCxx: result)
                    var pendingResult = Optional(consume result)
                    MainActor.assumeIsolated {
                        guard let server = weakServer.get() else { return }
                        let callbacks = server.state.loadingScriptCallbacks.removeValue(forKey: workerIDKey) ?? []
                        defer {
                            for cb in callbacks {
                                cb(success)
                            }
                        }

                        guard let worker = server.workerByID(workerID).get() else { return }

                        if !success {
                            if let registration = worker.registration() {
                                let contextID = WebCore.SWServer.makeServiceWorkerOrClientIdentifier(
                                    WebCore.ServiceWorkerIdentifier.generate()
                                )
                                let jobID = WebCore.ServiceWorkerJobDataIdentifier(
                                    connectionIdentifier: WebCore.Process.identifier(),
                                    jobIdentifier: WebCore.ServiceWorkerJobIdentifier.generate()
                                )
                                server.scheduleUnregisterJob(jobID, registration, contextID, registration.scriptURL())
                            }
                            worker.didFailToLoadWorkerScripts()
                            return
                        }

                        if let retrieved = pendingResult.take() {
                            Self.applyRetrievedWorkerScripts(worker, consuming: retrieved)
                        }
                    }
                }
            )
        )
    }

    /// Implements `clearAll(_:)`.
    @cxx
    @implementation
    @MainActor
    public func clearAll(_ callback: WebCore.VoidCompletionHandlerArgument) {
        let reply = SWVoidReply(callback.take())
        for queue in state.jobQueues.values {
            queue.jobTimer.stop()
        }
        state.jobQueues.removeAll()

        while let reg = state.registrations.values.first {
            reg.clear()
        }
        state.pendingContextDatas.removeAll()
        m_originStore.get().clearAll()
        state.importedTopOrigins.removeAll()
        state.originsYetToBeImported.removeAll()
        state.originListImportComplete = true
        state.clearAllCounter &+= 1

        fireAllOriginImportCallbacks()

        if let store = m_registrationStore.get() {
            store.clearAll(.init(consuming: .init { reply.complete() }))
        } else {
            reply.complete()
        }
    }

    /// Implements `clear(_:_:)`.
    @cxx
    @implementation
    @MainActor
    public func clear(_ securityOrigin: WebCore.SecurityOriginData, _ callback: WebCore.VoidCompletionHandlerArgument) {
        let reply = SWVoidReply(callback.take())
        clearInternal(
            topOrigin: securityOrigin,
            matches: { key in
                key.relatesToOrigin(securityOrigin)
            },
            reply: reply
        )
    }

    /// Implements `clear(_:_:)`.
    @cxx
    @implementation
    @MainActor
    public func clear(_ origin: WebCore.ClientOrigin, _ callback: WebCore.VoidCompletionHandlerArgument) {
        let reply = SWVoidReply(callback.take())
        clearInternal(
            topOrigin: origin.topOrigin,
            matches: { key in
                SWOriginKey(key.topOriginCopy()) == SWOriginKey(origin.topOrigin)
                    && SWOriginKey(WebCore.SecurityOriginData.fromURL(key.scopeCopy())) == SWOriginKey(origin.clientOrigin)
            },
            reply: reply
        )
    }

    @MainActor
    private func clearInternal(
        topOrigin: WebCore.SecurityOriginData,
        matches: @escaping @MainActor (WebCore.ServiceWorkerRegistrationKey) -> Bool,
        reply: SWVoidReply
    ) {
        let weakServer = weakSelf()
        importRegistrationsForOriginSwift(topOrigin) {
            guard let server = weakServer.get() else {
                reply.complete()
                return
            }

            for (keyKey, queue) in server.state.jobQueues where matches(queue.registrationKey) {
                queue.jobTimer.stop()
                server.state.jobQueues.removeValue(forKey: keyKey)
            }

            var registrationsToRemove: [WebCore.SWServerRegistration] = []
            for key in server.state.registrations.keys.sorted() {
                if let reg = server.state.registrations[key], matches(reg.keyValue()) {
                    registrationsToRemove.append(reg)
                }
            }

            for (connKey, datas) in server.state.pendingContextDatas {
                server.state.pendingContextDatas[connKey] = datas.filter { !matches($0.registrationKey) }
            }

            if registrationsToRemove.isEmpty {
                reply.complete()
                return
            }

            for reg in registrationsToRemove {
                reg.clear()
            }

            if let store = server.m_registrationStore.get() {
                store.flushChanges(.init(consuming: .init { reply.complete() }))
            } else {
                reply.complete()
            }
        }
    }

    // MARK: - Job Scheduling & Script Fetching

    @MainActor
    private func validateRegistrationDomainSwift(
        _ domain: WebCore.RegistrableDomain,
        _ type: WebCore.ServiceWorkerJobType,
        _ isRegisteredDomain: Bool,
        _ completion: @escaping @MainActor (Bool) -> Void
    ) {
        let jobTypeAllowed = type != .Register || isRegisteredDomain
        let domainKey = SWDomainKey(domain)
        if state.hasServiceWorkerEntitlement || state.hasReceivedAppBoundDomains {
            let allowed =
                allowLoopbackIPAddress(WebCore.SWServer.domainString(domain))
                || jobTypeAllowed
                || (state.appBoundDomains.contains(domainKey) && state.uniqueRegistrationCount < maxRegistrationCount())
            completion(allowed)
            return
        }

        let weakServer = weakSelf()
        delegateAppBoundDomains(
            consuming: .init { appBoundDomains in
                MainActor.assumeIsolated {
                    guard let server = weakServer.get() else {
                        completion(false)
                        return
                    }
                    server.state.hasReceivedAppBoundDomains = true
                    server.state.appBoundDomains.removeAll()
                    for appBound in appBoundDomains {
                        server.state.appBoundDomains.insert(SWDomainKey(appBound))
                    }
                    let allowed =
                        server.allowLoopbackIPAddress(WebCore.SWServer.domainString(domain))
                        || jobTypeAllowed
                        || (server.state.appBoundDomains.contains(domainKey)
                            && server.state.uniqueRegistrationCount < server.maxRegistrationCount())
                    completion(allowed)
                }
            }
        )
    }

    // https://w3c.github.io/ServiceWorker/#schedule-job-algorithm
    /// Implements `scheduleJob(_:)`.
    @cxx
    @implementation
    @MainActor
    public func scheduleJob(_ jobData: WebCore.ServiceWorkerJobData) {
        let topOrigin = jobData.topOrigin
        let weakServer = weakSelf()
        importRegistrationsForOriginSwift(topOrigin) {
            guard let server = weakServer.get() else { return }
            let regKey = jobData.registrationKey()
            let isRegistered = server.state.scopeToRegistrationID[SWRegistrationKeyKey(regKey)] != nil
            server.validateRegistrationDomainSwift(WebCore.RegistrableDomain(jobData.topOrigin), jobData.type, isRegistered) { isValid in
                guard let server = weakServer.get() else { return }
                if server.state.hasServiceWorkerEntitlement || isValid {
                    let keyKey = SWRegistrationKeyKey(regKey)
                    let queue: SWServerJobQueueState
                    if let existing = server.state.jobQueues[keyKey] {
                        queue = existing
                    } else {
                        queue = SWServerJobQueueState(server: server, key: regKey)
                        server.state.jobQueues[keyKey] = queue
                    }

                    if queue.isEmpty {
                        queue.enqueueJob(jobData)
                        queue.runNextJob()
                        return
                    }

                    if jobData.isEquivalent(queue.lastJob) {
                        if jobData.type == .Update && jobData.connectionIdentifier().isEqual(WebCore.Process.identifier()) { return }
                    }

                    queue.enqueueJob(jobData)
                    if queue.count == 1 {
                        queue.runNextJob()
                    }
                } else {
                    server.rejectJob(
                        jobData,
                        WebCore.ExceptionData(code: .TypeError, message: WTF.String("Job rejected for non app-bound domain"))
                    )
                }
            }
        }
    }

    /// Implements `scheduleUnregisterJob(_:_:_:_:)`.
    @cxx
    @implementation
    @MainActor
    public func scheduleUnregisterJob(
        _ jobDataIdentifier: WebCore.ServiceWorkerJobDataIdentifier,
        _ registration: WebCore.SWServerRegistration,
        _ contextIdentifier: WebCore.ServiceWorkerOrClientIdentifier,
        _ clientCreationURL: WTF.URL
    ) {
        var jobData = WebCore.ServiceWorkerJobData(jobDataIdentifier, contextIdentifier)
        jobData.clientCreationURL = clientCreationURL
        jobData.topOrigin = registration.keyValue().topOriginCopy()
        jobData.type = .Unregister
        jobData.scopeURL = registration.data().scopeURL

        scheduleJob(jobData)
    }

    @cxx
    @implementation
    @MainActor
    func rejectJob(_ jobData: WebCore.ServiceWorkerJobData, _ exceptionData: WebCore.ExceptionData) {
        guard let connection = self.connection(jobData.connectionIdentifier()) else { return }
        connection.rejectJobInClient(jobData.identifier().jobIdentifier, exceptionData)
    }

    @cxx
    @implementation
    @MainActor
    func resolveRegistrationJob(
        _ jobData: WebCore.ServiceWorkerJobData,
        _ registrationData: WebCore.ServiceWorkerRegistrationData,
        _ shouldNotifyWhenResolved: WebCore.ShouldNotifyWhenResolved
    ) {
        guard let connection = self.connection(jobData.connectionIdentifier()) else {
            if shouldNotifyWhenResolved == .Yes && jobData.connectionIdentifier().isEqual(WebCore.Process.identifier()) {
                didResolveRegistrationPromise(nil, registrationData.key)
            }
            return
        }
        connection.resolveRegistrationJobInClient(jobData.identifier().jobIdentifier, registrationData, shouldNotifyWhenResolved)
    }

    @cxx
    @implementation
    @MainActor
    func resolveUnregistrationJob(
        _ jobData: WebCore.ServiceWorkerJobData,
        _ registrationKey: WebCore.ServiceWorkerRegistrationKey,
        _ unregistrationResult: Bool
    ) {
        guard let connection = self.connection(jobData.connectionIdentifier()) else { return }
        connection.resolveUnregistrationJobInClient(jobData.identifier().jobIdentifier, registrationKey, unregistrationResult)
    }

    private func addFetchMetadataHeaders(
        _ request: inout WebCore.ResourceRequest,
        scriptOrigin: WebCore.SecurityOrigin,
        destination: Swift.String,
        mode: Swift.String
    ) {
        let requestOrigin = WebCore.SecurityOrigin.create(request.urlCopy()).get()
        let site: Swift.String
        if scriptOrigin.isSameOriginAs(requestOrigin) {
            site = "same-origin"
        } else if scriptOrigin.isSameSiteAs(requestOrigin) {
            site = "same-site"
        } else {
            site = "cross-site"
        }
        request.setHTTPHeaderField(.SecFetchDest, WTF.String(destination))
        request.setHTTPHeaderField(.SecFetchMode, WTF.String(mode))
        request.setHTTPHeaderField(.SecFetchSite, WTF.String(site))
    }

    private func createScriptRequest(
        _ url: WTF.URL,
        _ jobData: WebCore.ServiceWorkerJobData,
        _ registration: WebCore.SWServerRegistration,
        isMainScript: Bool
    ) -> WebCore.ResourceRequest {
        var request = WebCore.ResourceRequest(consuming: url)
        let topOrigin = jobData.topOrigin.securityOrigin().get()
        let origin = WebCore.SecurityOrigin.create(jobData.scriptURL).get()

        request.setShouldBlockThirdPartyStorage(jobData.shouldBlockThirdPartyStorage)
        request.setAllowCookies(true)
        request.setFirstPartyForCookies(topOrigin.toURL())

        request.setHTTPHeaderField(.Origin, origin.toString())
        request.setHTTPReferrer(WebCore.SecurityPolicy.referrerToOriginString(jobData.scriptURL))
        request.setHTTPUserAgent(
            serviceWorkerClientUserAgent(
                WebCore.ClientOrigin(topOrigin: jobData.topOrigin, clientOrigin: WebCore.SWServer.securityOriginData(origin))
            )
        )
        request.setInternalPriority(.Low)
        request.setIsAppInitiated(registration.isAppInitiated())

        if isMainScript {
            request.setHTTPHeaderField(.ServiceWorker, WTF.String("script"))
            addFetchMetadataHeaders(&request, scriptOrigin: origin, destination: "serviceworker", mode: "same-origin")
        } else if jobData.workerType == .Module {
            addFetchMetadataHeaders(&request, scriptOrigin: origin, destination: "serviceworker", mode: "cors")
        } else {
            addFetchMetadataHeaders(&request, scriptOrigin: origin, destination: "script", mode: "no-cors")
        }
        return request
    }

    @cxx
    @implementation
    @MainActor
    func startScriptFetch(_ jobData: WebCore.ServiceWorkerJobData, _ registration: WebCore.SWServerRegistration) {
        let shouldRefreshCache =
            registration.updateViaCache() != .All
            || (registration.getNewestWorker().get() != nil && registration.isStale())

        if let connection = self.connection(jobData.connectionIdentifier()) {
            connection.startScriptFetchInClient(
                jobData.identifier().jobIdentifier,
                jobData.registrationKey(),
                shouldRefreshCache ? .NoCache : .Default
            )
            return
        }

        if jobData.connectionIdentifier().isEqual(WebCore.Process.identifier()) {
            assert(jobData.type == .Update)
            let request = createScriptRequest(jobData.scriptURL, jobData, registration, isMainScript: true)
            let weakServer = weakSelf()
            let jobDataIdentifier = jobData.identifier()
            let registrationKey = jobData.registrationKey()
            delegateSoftUpdate(
                consuming: jobData,
                shouldRefreshCache,
                consuming: request,
                consuming: .init { result in
                    MainActor.assumeIsolated {
                        guard let server = weakServer.get(),
                            let queue = server.state.jobQueues[SWRegistrationKeyKey(registrationKey)]
                        else {
                            return
                        }
                        queue.scriptFetchFinished(jobDataIdentifier, WebCore.OptionalProcessIdentifier(), result.take())
                    }
                }
            )
        }
    }

    @cxx
    @implementation
    @MainActor
    func scriptFetchFinished(
        _ jobDataIdentifier: WebCore.ServiceWorkerJobDataIdentifier,
        _ registrationKey: WebCore.ServiceWorkerRegistrationKey,
        _ requestingProcessIdentifier: WebCore.OptionalProcessIdentifier,
        _ result: WebCore.SWServer.Connection.WorkerFetchResultArgument
    ) {
        state.jobQueues[SWRegistrationKeyKey(registrationKey)]?
            .scriptFetchFinished(
                jobDataIdentifier,
                requestingProcessIdentifier,
                result.take()
            )
    }

    @MainActor
    func refreshImportedScriptsSwift(
        _ jobData: WebCore.ServiceWorkerJobData,
        _ registration: WebCore.SWServerRegistration,
        _ urls: WebCore.URLVector,
        _ requestingProcessIdentifier: WebCore.OptionalProcessIdentifier
    ) {
        let weakServer = weakSelf()
        let jobDataIdentifier = jobData.identifier()
        let registrationKey = jobData.registrationKey()
        let handler = RefreshImportedScriptsHandler(expectedItems: Int(urls.size())) { scripts in
            guard let server = weakServer.get() else { return }
            server.state.jobQueues[SWRegistrationKeyKey(registrationKey)]?
                .importedScriptsFetchFinished(
                    jobDataIdentifier,
                    scripts,
                    requestingProcessIdentifier
                )
        }
        let shouldRefreshCache =
            registration.updateViaCache() == .None
            || (registration.getNewestWorker().get() != nil && registration.isStale())

        for index in 0..<urls.size() {
            let url = urls[index]
            let request = createScriptRequest(url, jobData, registration, isMainScript: false)
            delegateSoftUpdate(
                consuming: jobData,
                shouldRefreshCache,
                consuming: request,
                consuming: .init { result in
                    MainActor.assumeIsolated { handler.add(url: url, result: result.take()) }
                }
            )
        }
    }

    @cxx
    @implementation
    @MainActor
    func scriptContextFailedToStart(
        _ optionalJobDataIdentifier: WebCore.OptionalServiceWorkerJobDataIdentifier,
        _ worker: WebCore.SWServerWorker,
        _ message: WTF.String
    ) {
        guard let jobDataIdentifier = optionalJobDataIdentifier.value else { return }
        let keyKey = SWRegistrationKeyKey(worker.registrationKeyValue())
        guard let jobQueue = state.jobQueues[keyKey], jobQueue.isCurrentlyProcessingJob(jobDataIdentifier) else {
            terminatePreinstallationWorker(worker)
            return
        }
        jobQueue.scriptContextFailedToStart(jobDataIdentifier, worker.identifier(), message)
    }

    @cxx
    @implementation
    @MainActor
    func scriptContextStarted(
        _ optionalJobDataIdentifier: WebCore.OptionalServiceWorkerJobDataIdentifier,
        _ worker: WebCore.SWServerWorker
    ) {
        guard let jobDataIdentifier = optionalJobDataIdentifier.value else { return }
        let keyKey = SWRegistrationKeyKey(worker.registrationKeyValue())
        guard let jobQueue = state.jobQueues[keyKey], jobQueue.isCurrentlyProcessingJob(jobDataIdentifier) else {
            terminatePreinstallationWorker(worker)
            return
        }
        jobQueue.scriptContextStarted(jobDataIdentifier, worker.identifier())
    }

    @MainActor
    private func terminatePreinstallationWorker(_ worker: WebCore.SWServerWorker) {
        worker.terminate()
        if let registration = worker.registration(),
            let preInstallationWorker = registration.preInstallationWorker(),
            preInstallationWorker.identifier().isEqual(worker.identifier())
        {
            registration.setPreInstallationWorker(nil)
        }
    }

    @cxx
    @implementation
    @MainActor
    func didFinishInstall(
        _ optionalJobDataIdentifier: WebCore.OptionalServiceWorkerJobDataIdentifier,
        _ worker: WebCore.SWServerWorker,
        _ wasSuccessful: Bool
    ) {
        guard let jobDataIdentifier = optionalJobDataIdentifier.value else { return }
        if wasSuccessful {
            storeRegistrationForWorkerIfNecessary(worker)
        }
        state.jobQueues[SWRegistrationKeyKey(worker.registrationKeyValue())]?.didFinishInstall(jobDataIdentifier, worker, wasSuccessful)
    }

    @cxx
    @implementation
    @MainActor
    func didFinishActivation(_ worker: WebCore.SWServerWorker) {
        if let registration = worker.registration() {
            registration.didFinishActivation(worker.identifier())
        }
    }

    @cxx
    @implementation
    @MainActor
    func storeRegistrationForWorkerIfNecessary(_ worker: WebCore.SWServerWorker) {
        if !worker.shouldPersistToDisk() { return }
        if let store = m_registrationStore.get() {
            store.updateRegistration(.init(consuming: worker.contextData()))
        }
    }

    /// Implements `didResolveRegistrationPromise(_:_:)`.
    @cxx
    @implementation
    @MainActor
    public func didResolveRegistrationPromise(
        _ connection: WebCore.SWServer.Connection?,
        _ registrationKey: WebCore.ServiceWorkerRegistrationKey
    ) {
        assert(connection.map { self.connection($0.identifier()) != nil } ?? true)
        state.jobQueues[SWRegistrationKeyKey(registrationKey)]?.didResolveRegistrationPromise()
    }

    @cxx
    @implementation
    @MainActor
    func addClientServiceWorkerRegistration(
        _ connection: WebCore.SWServer.Connection,
        _ identifier: WebCore.ServiceWorkerRegistrationIdentifier
    ) {
        guard let registration = getRegistration(identifier) else { return }
        registration.addClientServiceWorkerRegistration(connection.identifier())
    }

    @cxx
    @implementation
    @MainActor
    func removeClientServiceWorkerRegistration(
        _ connection: WebCore.SWServer.Connection,
        _ identifier: WebCore.ServiceWorkerRegistrationIdentifier
    ) {
        if let registration = getRegistration(identifier) {
            registration.removeClientServiceWorkerRegistration(connection.identifier())
        }
    }

    @cxx
    @implementation
    @MainActor
    func registerServiceWorkerConnection(_ connection: WebCore.SWServer.Connection, _ identifier: WebCore.ServiceWorkerIdentifier) {
        state.runningOrTerminatingWorkers[identifier.toUInt64()]?.registerServiceWorkerConnection(connection.identifier())
    }

    @cxx
    @implementation
    @MainActor
    func unregisterServiceWorkerConnection(_ connection: WebCore.SWServer.Connection, _ identifier: WebCore.ServiceWorkerIdentifier) {
        state.runningOrTerminatingWorkers[identifier.toUInt64()]?.unregisterServiceWorkerConnection(connection.identifier())
    }

    @cxx
    @implementation
    @MainActor
    func fireInstallEvent(_ worker: WebCore.SWServerWorker) {
        guard let contextConnection = worker.contextConnection() else { return }
        contextConnection.fireInstallEvent(worker.identifier())
    }

    // MARK: - Workers & Context Data

    /// Implements `workerByID(_:)`.
    @cxx
    @implementation
    @MainActor
    public func workerByID(_ identifier: WebCore.ServiceWorkerIdentifier) -> WebCore.RefPtrSWServerWorker {
        guard let worker = WebCore.SWServerWorker.existingWorkerWeakForIdentifier(identifier).get() else {
            return WebCore.RefPtrSWServerWorker()
        }
        return WebCore.RefPtrSWServerWorker(worker)
    }

    /// Implements `activeWorkerWeakFromRegistrationID(_:)`.
    @cxx
    @implementation
    @MainActor
    public func activeWorkerWeakFromRegistrationID(
        _ identifier: WebCore.ServiceWorkerRegistrationIdentifier
    ) -> WebCore.WeakPtrSWServerWorker {
        state.registrations[identifier.toUInt64()]?.activeWorkerWeak() ?? WebCore.WeakPtrSWServerWorker()
    }

    @MainActor
    func updateWorkerSwift(
        _ jobDataIdentifier: WebCore.ServiceWorkerJobDataIdentifier,
        _ requestingProcessIdentifier: WebCore.OptionalProcessIdentifier,
        _ registration: WebCore.SWServerRegistration,
        _ url: WTF.URL,
        _ fetchResult: consuming WebCore.WorkerFetchResult,
        _ workerType: WebCore.WorkerType,
        _ serviceWorkerPageIdentifier: WebCore.OptionalScriptExecutionContextIdentifier
    ) {
        let contextData = WebCore.ServiceWorkerContextData(
            jobDataIdentifier: .init(jobDataIdentifier),
            registration: registration.data(),
            serviceWorkerIdentifier: WebCore.ServiceWorkerIdentifier.generate(),
            script: WebCore.SWRegistrationDatabase.copyScriptBuffer(fetchResult.script),
            certificateInfo: fetchResult.certificateInfo,
            contentSecurityPolicy: fetchResult.contentSecurityPolicy,
            crossOriginEmbedderPolicy: fetchResult.crossOriginEmbedderPolicy,
            referrerPolicy: fetchResult.referrerPolicy,
            scriptURL: url,
            workerType: workerType,
            loadedFromDisk: false,
            lastNavigationWasAppInitiated: .init(clientIsAppInitiatedForRegistrableDomain(WebCore.RegistrableDomain(url))),
            scriptResourceMap: .init(),
            serviceWorkerPageIdentifier: serviceWorkerPageIdentifier,
            navigationPreloadState: .init(),
            routes: .init(),
            globalPrivacyControlEnabled: .init()
        )
        tryInstallContextData(requestingProcessIdentifier, consume contextData)
    }

    @MainActor
    private func tryInstallContextData(
        _ requestingProcessIdentifier: WebCore.OptionalProcessIdentifier,
        _ data: consuming WebCore.ServiceWorkerContextData
    ) {
        let site = WebCore.Site(data.registration.key.topOriginCopy())
        let workerCOEP = WebCore.contextConnectionCrossOriginEmbedderPolicyValue(data.crossOriginEmbedderPolicy.value)
        guard let connection = contextConnectionForRegistrableDomain(swSiteDomain(site), workerCOEP) else {
            let serviceWorkerPageIdentifier = data.serviceWorkerPageIdentifier
            let key = SWContextConnectionKey(swSiteDomain(site), workerCOEP)
            state.pendingContextDatas[key, default: []].append(SWContextDataBox(consume data))
            createContextConnection(site, serviceWorkerPageIdentifier, workerCOEP)
            return
        }

        delegateAddAllowedFirstPartyForCookies(
            connection.webProcessIdentifier(),
            requestingProcessIdentifier,
            consuming: data.registration.key.firstPartyForCookies()
        )
        installContextData(consume data)
    }

    @MainActor
    private func installContextData(_ data: consuming WebCore.ServiceWorkerContextData) {
        assert(!data.loadedFromDisk)

        let regKeyKey = SWRegistrationKeyKey(data.registration.key)
        if let jobDataIdentifier = data.jobDataIdentifier.value {
            guard let jobQueue = state.jobQueues[regKeyKey], jobQueue.isCurrentlyProcessingJob(jobDataIdentifier) else { return }
        }

        guard let registration = state.scopeToRegistrationID[regKeyKey]?.registration else {
            return
        }

        let lastNav = clientIsAppInitiatedForRegistrableDomain(swSiteDomain(WebCore.Site(data.registration.key.topOriginCopy())))
        let worker =
            registration.createWorkerFromContextData(
                self,
                data.registration.key,
                registration.identifierValue(),
                data,
                lastNav
            )
            .get()

        guard let connection = worker.contextConnection() else {
            assertionFailure()
            return
        }

        registration.setPreInstallationWorker(worker)
        worker.setState(.Running)
        let userAgent = worker.userAgent()
        let workerID = data.serviceWorkerIdentifier.toUInt64()
        assert(state.runningOrTerminatingWorkers[workerID] == nil)
        state.runningOrTerminatingWorkers[workerID] = worker

        var contextData = consume data
        contextData.globalPrivacyControlEnabled = globalPrivacyControlEnabledFromClient(worker.registrationKeyValue().clientOrigin())
        connection.installServiceWorkerContext(
            .init(consuming: contextData),
            worker.dataValue(),
            userAgent,
            worker.workerThreadMode(),
            advancedPrivacyProtectionsFromClient(worker.registrationKeyValue().clientOrigin())
        )
    }

    /// Implements `runServiceWorkerIfNecessary(_:_:)`.
    @cxx
    @implementation
    @MainActor
    public func runServiceWorkerIfNecessary(
        _ identifier: WebCore.ServiceWorkerIdentifier,
        _ callback: WebCore.SWServer.RunServiceWorkerCallbackArgument
    ) {
        let wrapped = SWRunWorkerCallback(callback.take())
        runServiceWorkerIfNecessarySwift(identifier, wrapped)
    }

    @MainActor
    private func runServiceWorkerIfNecessarySwift(
        _ identifier: WebCore.ServiceWorkerIdentifier,
        _ callback: SWRunWorkerCallback
    ) {
        guard let worker = workerByID(identifier).get() else {
            callback.invoke(nil)
            return
        }
        runServiceWorkerIfNecessarySwift(worker, callback)
    }

    @MainActor
    private func runServiceWorkerIfNecessarySwift(
        _ worker: WebCore.SWServerWorker,
        _ callback: SWRunWorkerCallback
    ) {
        let contextConnection = worker.contextConnection()
        if worker.isRunning() {
            assert(contextConnection != nil)
            worker.needsRunning()
            callback.invoke(contextConnection)
            return
        }

        if worker.state() == .Redundant {
            callback.invoke(nil)
            return
        }

        let weakServer = weakSelf()
        let identifier = worker.identifier()

        if worker.isTerminating() {
            worker.whenTerminated(
                .init(
                    consuming: .init {
                        MainActor.assumeIsolated {
                            guard let server = weakServer.get() else {
                                callback.invoke(nil)
                                return
                            }
                            server.runServiceWorkerIfNecessarySwift(identifier, callback)
                        }
                    }
                )
            )
            return
        }

        if worker.needsScriptLoading() {
            loadWorkerScriptsSwift(worker) { success in
                guard let server = weakServer.get(), success else {
                    callback.invoke(nil)
                    return
                }
                server.runServiceWorkerIfNecessarySwift(identifier, callback)
            }
            return
        }

        guard let contextConnection else {
            let coep = WebCore.contextConnectionCrossOriginEmbedderPolicyValue(worker.crossOriginEmbedderPolicyValue())
            let connKey = SWContextConnectionKey(worker.topRegistrableDomainValue(), coep)
            var entries = state.serviceWorkerRunRequests[connKey] ?? []
            if let existingIndex = entries.firstIndex(where: { $0.workerID.isEqual(identifier) }) {
                entries[existingIndex].callbacks.append(callback)
            } else {
                entries.append((workerID: identifier, callbacks: [callback]))
            }
            state.serviceWorkerRunRequests[connKey] = entries

            createContextConnection(worker.topSiteValue(), worker.serviceWorkerPageIdentifier(), worker.crossOriginEmbedderPolicyValue())
            return
        }

        let success = runServiceWorkerSwift(worker)
        callback.invoke(success ? contextConnection : nil)
    }

    @MainActor
    private func runServiceWorkerSwift(_ identifier: WebCore.ServiceWorkerIdentifier) -> Bool {
        guard let worker = workerByID(identifier).get() else { return false }
        return runServiceWorkerSwift(worker)
    }

    @MainActor
    private func runServiceWorkerSwift(_ worker: WebCore.SWServerWorker) -> Bool {
        guard worker.registration() != nil else { return false }
        assert(!worker.isTerminating())
        let idKey = worker.identifier().toUInt64()
        assert(state.runningOrTerminatingWorkers[idKey] == nil)
        state.runningOrTerminatingWorkers[idKey] = worker

        worker.setState(.Running)
        guard let contextConnection = worker.contextConnection() else {
            assertionFailure()
            return false
        }

        var contextData = worker.contextData()
        contextData.globalPrivacyControlEnabled = globalPrivacyControlEnabledFromClient(worker.registrationKeyValue().clientOrigin())
        contextConnection.installServiceWorkerContext(
            .init(consuming: contextData),
            worker.dataValue(),
            worker.userAgent(),
            worker.workerThreadMode(),
            advancedPrivacyProtectionsFromClient(worker.registrationKeyValue().clientOrigin())
        )
        return true
    }

    @cxx
    @implementation
    @MainActor
    func runServiceWorkerAndFireActivateEvent(_ worker: WebCore.SWServerWorker) {
        runServiceWorkerIfNecessarySwift(
            worker,
            SWRunWorkerCallback { contextConnection in
                guard let contextConnection else { return }
                if worker.state() != .Activating { return }
                worker.markActivateEventAsFired()
                contextConnection.fireActivateEvent(worker.identifier())
            }
        )
    }

    /// Implements `markAllWorkersForRegistrableDomainAsTerminated(_:)`.
    @cxx
    @implementation
    @MainActor
    public func markAllWorkersForRegistrableDomainAsTerminated(_ registrableDomain: WebCore.RegistrableDomain) {
        let domainKey = SWDomainKey(registrableDomain)
        var terminatedWorkers: [WebCore.SWServerWorker] = []
        for key in state.runningOrTerminatingWorkers.keys.sorted() {
            if let worker = state.runningOrTerminatingWorkers[key],
                SWDomainKey(worker.topRegistrableDomainValue()) == domainKey
            {
                terminatedWorkers.append(worker)
            }
        }
        for worker in terminatedWorkers {
            workerContextTerminated(worker)
        }
    }

    @cxx
    @implementation
    @MainActor
    func workerContextTerminated(_ worker: WebCore.SWServerWorker) {
        guard let taken = state.runningOrTerminatingWorkers.removeValue(forKey: worker.identifier().toUInt64()) else {
            assert(worker.isNotRunning())
            return
        }

        withExtendedLifetime(taken) {
            worker.setState(.NotRunning)
            state.jobQueues[SWRegistrationKeyKey(worker.registrationKeyValue())]?.cancelJobsFromServiceWorker(worker.identifier())
        }
    }

    // MARK: - Client & Server Connections

    /// Implements `addConnection(_:)`.
    @cxx
    @implementation
    @MainActor
    public func addConnection(_ connection: WebCore.SWServer.RefConnection) {
        let identifier = connection.get().identifier()
        let isNewEntry = self.connection(identifier) == nil
        assert(isNewEntry)
        if isNewEntry {
            _ = m_connections.setValue(identifier, connection)
        }
    }

    /// Implements `removeConnection(_:)`.
    @cxx
    @implementation
    @MainActor
    public func removeConnection(_ connectionIdentifier: WebCore.SWServerConnectionIdentifier) {
        assert(self.connection(connectionIdentifier) != nil)
        m_connections.remove(connectionIdentifier)

        let regs = Array(state.registrations.values)
        for reg in regs {
            reg.unregisterServerConnection(connectionIdentifier)
        }

        let queues = Array(state.jobQueues.values)
        for queue in queues {
            queue.cancelJobsFromConnection(connectionIdentifier)
        }
    }

    /// Implements `setInspectable(_:)`.
    @cxx
    @implementation
    @MainActor
    public func setInspectable(_ inspectable: WebCore.ServiceWorkerIsInspectable) {
        if state.isInspectable == inspectable { return }
        state.isInspectable = inspectable
        for weakConn in state.contextConnections.values {
            weakConn.get()?.setInspectable(inspectable)
        }
    }

    @cxx
    @implementation
    @MainActor
    func resolveRegistrationReadyRequests(_ registration: WebCore.SWServerRegistration) {
        let connections = connectionValues()
        for index in 0..<connections.size() {
            connections[index].get().resolveRegistrationReadyRequests(registration)
        }
    }

    /// Implements `canHandleSchemeImpl(_:)`.
    @cxx
    @implementation
    @MainActor
    public func canHandleSchemeImpl(_ scheme: WTF.String) -> Bool {
        if scheme.isNull() { return false }
        let s = sqliteSwiftString(scheme).lowercased()
        return s == "http" || s == "https"
    }

    // MARK: - Clients, MatchAll & Claim

    /// Implements `serviceWorkerClientUserAgent(_:)`.
    @cxx
    @implementation
    @MainActor
    public func serviceWorkerClientUserAgent(_ clientOrigin: WebCore.ClientOrigin) -> WTF.String {
        state.clientIdentifiersPerOrigin[SWClientOriginKey(clientOrigin)]?.userAgent ?? WTF.String()
    }

    /// Implements `serviceWorkerClientWithOriginByID(_:_:)`.
    @cxx
    @implementation
    @MainActor
    public func serviceWorkerClientWithOriginByID(
        _ clientOrigin: WebCore.ClientOrigin,
        _ clientIdentifier: WebCore.ScriptExecutionContextIdentifier
    ) -> WebCore.OptionalServiceWorkerClientData {
        guard let originClients = state.clientIdentifiersPerOrigin[SWClientOriginKey(clientOrigin)] else {
            return WebCore.OptionalServiceWorkerClientData()
        }
        let targetKey = SWClientIDKey(clientIdentifier)
        guard originClients.identifiers.contains(where: { SWClientIDKey($0) == targetKey }) else {
            return WebCore.OptionalServiceWorkerClientData()
        }
        guard let data = state.clientsById[targetKey] else {
            assertionFailure()
            return WebCore.OptionalServiceWorkerClientData()
        }
        return WebCore.OptionalServiceWorkerClientData(data)
    }

    /// Implements `topLevelServiceWorkerClientFromPageIdentifier(_:_:)`.
    @cxx
    @implementation
    @MainActor
    public func topLevelServiceWorkerClientFromPageIdentifier(
        _ clientOrigin: WebCore.ClientOrigin,
        _ pageIdentifier: WebCore.PageIdentifier
    ) -> WebCore.OptionalServiceWorkerClientData {
        guard let originClients = state.clientIdentifiersPerOrigin[SWClientOriginKey(clientOrigin)] else {
            return WebCore.OptionalServiceWorkerClientData()
        }
        for clientID in originClients.identifiers {
            guard let clientData = state.clientsById[SWClientIDKey(clientID)] else {
                assertionFailure()
                continue
            }
            if clientData.frameType == .TopLevel,
                let clientPageID = clientData.pageIdentifier.value,
                clientPageID.isEqual(pageIdentifier)
            {
                return WebCore.OptionalServiceWorkerClientData(clientData)
            }
        }
        return WebCore.OptionalServiceWorkerClientData()
    }

    /// Implements `clientsForOriginValues(_:)`.
    @cxx
    @implementation
    @MainActor
    public func clientsForOriginValues(_ origin: WebCore.ClientOrigin) -> WebCore.ServiceWorkerClientDataVector {
        var result = WebCore.ServiceWorkerClientDataVector()
        guard let originClients = state.clientIdentifiersPerOrigin[SWClientOriginKey(origin)] else { return result }
        for clientID in originClients.identifiers {
            if let data = state.clientsById[SWClientIDKey(clientID)] {
                result.append(consuming: data)
            }
        }
        return result
    }

    // https://w3c.github.io/ServiceWorker/#clients-getall
    /// Implements `matchAll(_:_:_:)`.
    @cxx
    @implementation
    @MainActor
    public func matchAll(
        _ worker: WebCore.SWServerWorker,
        _ options: WebCore.ServiceWorkerClientQueryOptions,
        _ callback: WebCore.MatchAllCallbackArgument
    ) {
        var matchingClients = WebCore.ServiceWorkerClientDataVector()
        if let originClients = state.clientIdentifiersPerOrigin[SWClientOriginKey(worker.originValue())] {
            let workerPageID = worker.serviceWorkerPageIdentifier().value.map { SWClientIDKey($0) }
            let workerRegID = worker.dataValue().registrationIdentifier
            for clientID in originClients.identifiers {
                let clientKey = SWClientIDKey(clientID)
                guard let clientData = state.clientsById[clientKey] else { continue }
                if state.clientsToBeCreatedById[clientKey] != nil { continue }
                if let workerPageID, workerPageID == clientKey { continue }
                if !options.includeUncontrolled {
                    guard let regID = state.clientToControllingRegistration[clientKey],
                        regID.isEqual(workerRegID)
                    else {
                        continue
                    }
                    if activeWorkerFromRegistrationID(workerRegID)?.identifier().isEqual(worker.identifier()) != true { continue }
                }
                if options.type != .All && options.type != clientData.type { continue }
                matchingClients.append(consuming: clientData)
            }
        }
        var handler = callback.take()
        handler(consuming: matchingClients)
    }

    @cxx
    @implementation
    @MainActor
    func claim(_ worker: WebCore.SWServerWorker) -> WebCore.OptionalExceptionData {
        guard let registration = worker.registration(),
            registration.activeWorker()?.identifier().isEqual(worker.identifier()) == true
        else {
            return WebCore.OptionalExceptionData(
                WebCore.ExceptionData(code: .InvalidStateError, message: WTF.String("Service worker is not active"))
            )
        }

        let origin = worker.originValue()
        if let originClients = state.clientIdentifiersPerOrigin[SWClientOriginKey(origin)] {
            let regID = registration.identifierValue()
            for clientID in originClients.identifiers {
                let clientKey = SWClientIDKey(clientID)
                guard let clientData = state.clientsById[clientKey] else { continue }
                var clientURL = clientData.url
                if clientURL.protocolIsBlob() && clientData.ownerURL.isValid() {
                    clientURL = clientData.ownerURL
                }
                guard let matched = doRegistrationMatchingSync(origin.topOrigin, clientURL).get(),
                    matched.identifierValue().isEqual(regID)
                else {
                    continue
                }

                if let previousID = state.clientToControllingRegistration[clientKey] {
                    if previousID.isEqual(regID) { continue }
                    state.clientToControllingRegistration[clientKey] = regID
                    if let previousReg = state.registrations[previousID.toUInt64()] {
                        previousReg.removeClientUsingRegistration(clientData.identifier)
                    }
                } else {
                    state.clientToControllingRegistration[clientKey] = regID
                }
                registration.controlClient(clientData.identifier)
            }
        }
        return WebCore.OptionalExceptionData()
    }

    /// Implements `registerServiceWorkerClient(_:_:_:_:_:)`.
    @cxx
    @implementation
    @MainActor
    public func registerServiceWorkerClient(
        _ clientOrigin: WebCore.ClientOrigin,
        _ data: WebCore.ServiceWorkerClientData,
        _ controllingServiceWorkerRegistrationIdentifier: WebCore.OptionalServiceWorkerRegistrationIdentifier,
        _ userAgent: WTF.String,
        _ isBeingCreatedClient: WebCore.SWServer.IsBeingCreatedClient
    ) {
        let state = self.state
        var clientData = data
        let clientIdentifier = clientData.identifier
        let clientKey = SWClientIDKey(clientIdentifier)
        let visibleID = SWUUIDKey(clientIdentifier)
        let clientDomain = clientOrigin.clientRegistrableDomain()
        let domainKey = SWDomainKey(clientDomain)

        enum PreRegisterAction {
            case updatedInPlace(needsAppInitiatedUpdate: Bool)
            case needUnregisterFirst(WebCore.ScriptExecutionContextIdentifier, needsAppInitiatedUpdate: Bool)
            case proceed(needsAppInitiatedUpdate: Bool)
        }

        let preAction = state.withStorage { s -> PreRegisterAction in
            let needsAppInitiatedUpdate =
                clientData.lastNavigationWasAppInitiated == .Yes
                && (s.clientsByRegistrableDomain.withExistingValueReadOnly(forKey: domainKey) { $0.appInitiatedCount } == 0)

            if let registeredID = s.visibleClientIdToInternalClientIdMap[visibleID] {
                if registeredID.processIdentifier().isEqual(clientIdentifier.processIdentifier()) {
                    if clientData.isFocused {
                        s.focusOrder &+= 1
                        clientData.focusOrder = s.focusOrder
                    }
                    let previousAppInitiated = s.clientsById[clientKey]?.lastNavigationWasAppInitiated == .Yes
                    let newAppInitiated = clientData.lastNavigationWasAppInitiated == .Yes
                    if previousAppInitiated != newAppInitiated {
                        s.clientsByRegistrableDomain.withExistingValue(forKey: domainKey) {
                            $0.appInitiatedCount += newAppInitiated ? 1 : -1
                        }
                    }
                    s.clientsById[clientKey] = clientData
                    return .updatedInPlace(needsAppInitiatedUpdate: needsAppInitiatedUpdate)
                }
                return .needUnregisterFirst(registeredID, needsAppInitiatedUpdate: needsAppInitiatedUpdate)
            }
            return .proceed(needsAppInitiatedUpdate: needsAppInitiatedUpdate)
        }

        switch preAction {
        case .updatedInPlace(let needsAppInitiatedUpdate):
            if needsAppInitiatedUpdate {
                updateAppInitiatedValueForWorkers(clientOrigin, clientData.lastNavigationWasAppInitiated)
            }
            return
        case .needUnregisterFirst(let registeredID, let needsAppInitiatedUpdate):
            if needsAppInitiatedUpdate {
                updateAppInitiatedValueForWorkers(clientOrigin, clientData.lastNavigationWasAppInitiated)
            }
            unregisterServiceWorkerClientInternal(clientOrigin, registeredID, shouldUpdateRegistrations: false)
        case .proceed(let needsAppInitiatedUpdate):
            if needsAppInitiatedUpdate {
                updateAppInitiatedValueForWorkers(clientOrigin, clientData.lastNavigationWasAppInitiated)
            }
        }

        let originKey = SWClientOriginKey(clientOrigin)
        let (stoppedTimer, controllingResult) = state.withStorage {
            s -> (SWMainThreadTimer?, (WebCore.ServiceWorkerRegistrationIdentifier, WebCore.SWServerRegistration)?) in
            s.visibleClientIdToInternalClientIdMap[visibleID] = clientIdentifier

            assert(s.clientsById[clientKey] == nil)
            s.clientsById[clientKey] = clientData

            assert(s.clientsToBeCreatedById[clientKey] == nil)
            if isBeingCreatedClient == .Yes {
                s.clientsToBeCreatedById[clientKey] = []
            }

            let oldTimer = s.clientIdentifiersPerOrigin.withValue(forKey: originKey, default: { SWOriginClients() }) {
                o -> SWMainThreadTimer? in
                o.identifiers.append(clientIdentifier)
                o.userAgent = userAgent
                let timer = o.terminateServiceWorkersTimer
                o.terminateServiceWorkersTimer = nil
                return timer
            }

            s.clientsByRegistrableDomain.withValue(forKey: domainKey, default: { SWDomainClients() }) { d in
                d.map[clientKey] = clientIdentifier
                WebCore.SWServer.addClientIdentifier(&d.set, clientIdentifier)
                if clientData.lastNavigationWasAppInitiated == .Yes {
                    d.appInitiatedCount += 1
                }
            }

            if let controllingID = controllingServiceWorkerRegistrationIdentifier.value,
                let controllingRegistration = s.registrations[controllingID.toUInt64()],
                controllingRegistration.activeWorker() != nil
            {
                assert(s.clientToControllingRegistration[clientKey] == nil)
                s.clientToControllingRegistration[clientKey] = controllingID
                return (oldTimer, (controllingID, controllingRegistration))
            }
            return (oldTimer, nil)
        }

        stoppedTimer?.stop()
        if let (_, controllingRegistration) = controllingResult {
            controllingRegistration.addClientUsingRegistration(clientIdentifier)
        }
    }

    /// Implements `gatherClientData(_:_:)`.
    @cxx
    @implementation
    @MainActor
    public func gatherClientData(
        _ clientOrigin: WebCore.ClientOrigin,
        _ clientIdentifier: WebCore.ScriptExecutionContextIdentifier
    ) -> WebCore.SWServer.OptionalGatheredClientData {
        let clientKey = SWClientIDKey(clientIdentifier)
        let originKey = SWClientOriginKey(clientOrigin)
        let gathered = state.withStorage { s -> WebCore.SWServer.GatheredClientData? in
            guard let clientData = s.clientsById[clientKey],
                let controllingID = s.clientToControllingRegistration[clientKey],
                let originClients = s.clientIdentifiersPerOrigin[originKey]
            else {
                return nil
            }
            return WebCore.SWServer.GatheredClientData(
                clientOrigin: clientOrigin,
                serviceWorkerClientData: clientData,
                controllingServiceWorkerRegistrationIdentifier: .init(controllingID),
                userAgent: originClients.userAgent
            )
        }
        if let gathered {
            return WebCore.SWServer.OptionalGatheredClientData(gathered)
        }
        return WebCore.SWServer.OptionalGatheredClientData()
    }

    /// Implements `unregisterServiceWorkerClient(_:_:)`.
    @cxx
    @implementation
    @MainActor
    public func unregisterServiceWorkerClient(
        _ clientOrigin: WebCore.ClientOrigin,
        _ clientIdentifier: WebCore.ScriptExecutionContextIdentifier
    ) {
        let clientKey = SWClientIDKey(clientIdentifier)
        if let existing = state.withStorage({ $0.clientsById[clientKey] }),
            !existing.identifier.processIdentifier().isEqual(clientIdentifier.processIdentifier())
        {
            return
        }
        unregisterServiceWorkerClientInternal(clientOrigin, clientIdentifier, shouldUpdateRegistrations: true)
    }

    @MainActor
    private func unregisterServiceWorkerClientInternal(
        _ clientOrigin: WebCore.ClientOrigin,
        _ clientIdentifier: WebCore.ScriptExecutionContextIdentifier,
        shouldUpdateRegistrations: Bool
    ) {
        let state = self.state
        let clientRegistrableDomain = clientOrigin.clientRegistrableDomain()
        let domainKey = SWDomainKey(clientRegistrableDomain)
        let clientKey = SWClientIDKey(clientIdentifier)
        let visibleID = SWUUIDKey(clientIdentifier)
        let originKey = SWClientOriginKey(clientOrigin)

        struct UnregisterEffects {
            var appInitiatedBefore: WebCore.LastNavigationWasAppInitiated
            var appInitiatedAfter: WebCore.LastNavigationWasAppInitiated
            var pageRegistration: WebCore.SWServerRegistration?
            var needsOriginTerminateTimer: Bool
            var isProcessTerminationDelayEnabled: Bool
            var controllingRegistrationToNotify: WebCore.SWServerRegistration?
            var emptyHandlers: [SWVoidReply]
        }

        let effects = state.withStorage { s -> UnregisterEffects in
            let appInitiatedBefore: WebCore.LastNavigationWasAppInitiated =
                (s.clientsByRegistrableDomain.withExistingValueReadOnly(forKey: domainKey) { $0.appInitiatedCount } ?? 1) > 0 ? .Yes : .No

            let removedClient = s.clientsById.removeValue(forKey: clientKey)
            if !s.clientsToBeCreatedById.isEmpty {
                s.clientsToBeCreatedById.removeValue(forKey: clientKey)
            }
            s.visibleClientIdToInternalClientIdMap.removeValue(forKey: visibleID)

            s.clientsByRegistrableDomain.withExistingValueRemovingIfEmpty(forKey: domainKey) { d in
                if d.map.removeValue(forKey: clientKey) != nil {
                    if removedClient?.lastNavigationWasAppInitiated == .Yes {
                        d.appInitiatedCount -= 1
                    }
                }
                WebCore.SWServer.removeClientIdentifier(&d.set, clientIdentifier)
                return d.map.isEmpty
            }

            var pageRegistration: WebCore.SWServerRegistration?
            if shouldUpdateRegistrations && !s.serviceWorkerPageIdentifierToRegistrationID.isEmpty,
                let regID = s.serviceWorkerPageIdentifierToRegistrationID.removeValue(forKey: clientKey),
                let registration = s.registrations[regID]
            {
                pageRegistration = registration
            }

            var needsOriginTerminateTimer = false
            if let isEmptyAfterRemoval = s.clientIdentifiersPerOrigin.withExistingValue(
                forKey: originKey,
                { o -> Bool in
                    if let index = o.identifiers.firstIndex(where: { SWClientIDKey($0) == clientKey }) {
                        o.identifiers.remove(at: index)
                    }
                    return o.identifiers.isEmpty
                }
            ) {
                if isEmptyAfterRemoval && shouldUpdateRegistrations {
                    needsOriginTerminateTimer = true
                }
            }

            let appInitiatedAfter: WebCore.LastNavigationWasAppInitiated =
                if shouldUpdateRegistrations {
                    (s.clientsByRegistrableDomain.withExistingValueReadOnly(forKey: domainKey) { $0.appInitiatedCount } ?? 1) > 0
                        ? .Yes : .No
                } else {
                    appInitiatedBefore
                }

            var controllingRegistrationToNotify: WebCore.SWServerRegistration?
            var emptyHandlers: [SWVoidReply] = []
            if let controllingID = s.clientToControllingRegistration.removeValue(forKey: clientKey) {
                if shouldUpdateRegistrations {
                    controllingRegistrationToNotify = s.registrations[controllingID.toUInt64()]
                }
                if s.clientToControllingRegistration.isEmpty && !s.controlledClientsBecomesEmptyHandlers.isEmpty {
                    emptyHandlers = s.controlledClientsBecomesEmptyHandlers
                    s.controlledClientsBecomesEmptyHandlers.removeAll()
                }
            }

            return UnregisterEffects(
                appInitiatedBefore: appInitiatedBefore,
                appInitiatedAfter: appInitiatedAfter,
                pageRegistration: pageRegistration,
                needsOriginTerminateTimer: needsOriginTerminateTimer,
                isProcessTerminationDelayEnabled: s.isProcessTerminationDelayEnabled,
                controllingRegistrationToNotify: controllingRegistrationToNotify,
                emptyHandlers: emptyHandlers
            )
        }

        var didUnregister = false
        if let registration = effects.pageRegistration {
            if registration.hasClientsUsingRegistration() {
                registration.setServiceWorkerPageIdentifier(.init())
                registration.terminateWorkersForServiceWorkerPageDisconnect()
            } else {
                let regKey = registration.keyValue()
                removeFromScopeToRegistrationMap(regKey)
                if let preWorker = registration.preInstallationWorker() {
                    state.jobQueues[SWRegistrationKeyKey(regKey)]?.cancelJobsFromServiceWorker(preWorker.identifier())
                }
                registration.clear()
                didUnregister = true
            }
        }

        if effects.needsOriginTerminateTimer {
            let timer = SWMainThreadTimer()
            state.clientIdentifiersPerOrigin[originKey]?.terminateServiceWorkersTimer = timer
            let weakServer = weakSelf()
            let shouldTerminateImmediately = contextConnectionsForDomain(clientRegistrableDomain)
                .contains { $0.shouldTerminateWhenPossible() }
            let delay: Double =
                (effects.isProcessTerminationDelayEnabled && !WTF.MemoryPressureHandler.singleton().isUnderMemoryPressure()
                    && !shouldTerminateImmediately && !didUnregister) ? 10.0 : 0.0
            func scheduleTerminateTimer(seconds: Double) {
                timer.startOneShot(seconds: seconds) {
                    guard let server = weakServer.get() else { return }
                    var workersToTerminate: [WebCore.SWServerWorker] = []
                    for key in server.state.runningOrTerminatingWorkers.keys.sorted() {
                        if let worker = server.state.runningOrTerminatingWorkers[key],
                            worker.isRunning() && SWClientOriginKey(worker.originValue()) == originKey && !worker.shouldContinue()
                        {
                            workersToTerminate.append(worker)
                        }
                    }
                    for worker in workersToTerminate {
                        worker.terminate()
                    }
                    if server.removeContextConnectionIfPossible(clientRegistrableDomain) == .Yes {
                        let retryDelay = server.state.isProcessTerminationDelayEnabled ? 10.0 : 2.0
                        scheduleTerminateTimer(seconds: retryDelay)
                        return
                    }
                    server.state.clientIdentifiersPerOrigin.removeValue(forKey: originKey)
                }
            }
            scheduleTerminateTimer(seconds: delay)
        }

        if shouldUpdateRegistrations && effects.appInitiatedBefore != effects.appInitiatedAfter {
            updateAppInitiatedValueForWorkers(clientOrigin, effects.appInitiatedAfter)
        }

        effects.controllingRegistrationToNotify?.removeClientUsingRegistration(clientIdentifier)

        for handler in effects.emptyHandlers {
            handler.complete()
        }
    }

    /// Implements `releaseServiceWorkerClientPendingMessage(_:)`.
    @cxx
    @implementation
    @MainActor
    public func releaseServiceWorkerClientPendingMessage(
        _ contextIdentifier: WebCore.ScriptExecutionContextIdentifier
    ) -> WebCore.SWServer.ServiceWorkerClientPendingMessages {
        var result = WebCore.SWServer.ServiceWorkerClientPendingMessages()
        if let messages = state.clientsToBeCreatedById.removeValue(forKey: SWClientIDKey(contextIdentifier)) {
            for message in messages {
                result.append(consuming: message)
            }
        }
        return result
    }

    /// Implements `queuePendingMessageOrReturnWorkerData(_:_:_:_:)`.
    @cxx
    @implementation
    @MainActor
    public func queuePendingMessageOrReturnWorkerData(
        _ destinationContextIdentifier: WebCore.ScriptExecutionContextIdentifier,
        _ message: WebCore.MessageWithMessagePorts,
        _ sourceIdentifier: WebCore.ServiceWorkerIdentifier,
        _ sourceOrigin: WebCore.SecurityOriginData
    ) -> WebCore.OptionalServiceWorkerData {
        guard let sourceWorker = workerByID(sourceIdentifier).get() else { return WebCore.OptionalServiceWorkerData() }
        let destKey = SWClientIDKey(destinationContextIdentifier)
        if state.clientsToBeCreatedById[destKey] != nil {
            state.clientsToBeCreatedById[destKey]?
                .append(
                    WebCore.ServiceWorkerClientPendingMessage(
                        message: message,
                        sourceData: sourceWorker.dataValue(),
                        sourceOrigin: sourceOrigin
                    )
                )
            return WebCore.OptionalServiceWorkerData()
        }
        return WebCore.OptionalServiceWorkerData(sourceWorker.dataValue())
    }

    @cxx
    @implementation
    @MainActor
    func clientIdentifierToControllingRegistration(
        _ clientIdentifier: WebCore.ScriptExecutionContextIdentifier
    ) -> WebCore.OptionalServiceWorkerRegistrationIdentifier {
        if let id = state.clientToControllingRegistration[SWClientIDKey(clientIdentifier)] {
            return WebCore.OptionalServiceWorkerRegistrationIdentifier(id)
        }
        return WebCore.OptionalServiceWorkerRegistrationIdentifier()
    }

    /// Implements `clientIdFromVisibleClientId(_:)`.
    @cxx
    @implementation
    @MainActor
    public func clientIdFromVisibleClientId(_ visibleIdentifier: WTF.String) -> WebCore.ScriptExecutionContextIdentifier {
        guard let uuidKey = SWUUIDKey.parse(visibleIdentifier) else {
            return Self.invalidScriptExecutionContextIdentifier()
        }
        return state.withStorage { $0.visibleClientIdToInternalClientIdMap[uuidKey] }
            ?? Self.invalidScriptExecutionContextIdentifier()
    }

    /// Implements `hasClientsWithOrigin(_:)`.
    @cxx
    @implementation
    @MainActor
    public func hasClientsWithOrigin(_ origin: WebCore.ClientOrigin) -> Bool {
        state.clientIdentifiersPerOrigin.contains(SWClientOriginKey(origin))
    }

    /// Implements `hasRunningWorkerWithPendingEvents(_:)`.
    @cxx
    @implementation
    @MainActor
    public func hasRunningWorkerWithPendingEvents(_ domain: WebCore.RegistrableDomain) -> Bool {
        let domainKey = SWDomainKey(domain)
        for worker in state.runningOrTerminatingWorkers.values
        where worker.isRunning() && SWDomainKey(worker.topRegistrableDomainValue()) == domainKey && worker.hasPendingEvents() {
            return true
        }
        return false
    }

    @cxx
    @implementation
    @MainActor
    func clientIsAppInitiatedForRegistrableDomain(_ domain: WebCore.RegistrableDomain) -> WebCore.LastNavigationWasAppInitiated {
        (state.clientsByRegistrableDomain.withExistingValueReadOnly(forKey: SWDomainKey(domain)) { $0.appInitiatedCount } ?? 1) > 0
            ? .Yes : .No
    }

    @MainActor
    private func updateAppInitiatedValueForWorkers(
        _ clientOrigin: WebCore.ClientOrigin,
        _ lastNavigationWasAppInitiated: WebCore.LastNavigationWasAppInitiated
    ) {
        let clientDomain = SWDomainKey(clientOrigin.clientRegistrableDomain())
        for key in state.runningOrTerminatingWorkers.keys.sorted() {
            if let worker = state.runningOrTerminatingWorkers[key],
                SWDomainKey(worker.originValue().clientRegistrableDomain()) == clientDomain
            {
                worker.updateAppInitiatedValue(lastNavigationWasAppInitiated)
            }
        }
    }

    /// Implements `advancedPrivacyProtectionsFromClient(_:)`.
    @cxx
    @implementation
    @MainActor
    public func advancedPrivacyProtectionsFromClient(_ origin: WebCore.ClientOrigin) -> WebCore.OptionSetAdvancedPrivacyProtections {
        var result = WebCore.OptionSetAdvancedPrivacyProtections()
        if let originClients = state.clientIdentifiersPerOrigin[SWClientOriginKey(origin)] {
            for clientID in originClients.identifiers {
                if let data = state.clientsById[SWClientIDKey(clientID)] {
                    result.add(data.advancedPrivacyProtections)
                }
            }
        }
        return result
    }

    /// Implements `globalPrivacyControlEnabledFromClient(_:)`.
    @cxx
    @implementation
    @MainActor
    public func globalPrivacyControlEnabledFromClient(_ origin: WebCore.ClientOrigin) -> WebCore.OptionalBool {
        var result: Bool?
        if let originClients = state.clientIdentifiersPerOrigin[SWClientOriginKey(origin)] {
            for clientID in originClients.identifiers {
                if let data = state.clientsById[SWClientIDKey(clientID)], let gpc = data.globalPrivacyControlEnabled.value {
                    result = (result ?? false) || gpc
                }
            }
        }
        if let result { return WebCore.OptionalBool(result) }
        return WebCore.OptionalBool()
    }

    // MARK: - Context Connections

    @MainActor
    private func contextConnectionsForDomain(_ domain: WebCore.RegistrableDomain) -> [WebCore.SWServerToContextConnection] {
        let domainKey = SWDomainKey(domain)
        var result: [WebCore.SWServerToContextConnection] = []
        for (key, weakConn) in state.contextConnections where key.domain == domainKey {
            if let conn = weakConn.get() {
                result.append(conn)
            }
        }
        return result
    }

    /// Implements `addContextConnection(_:)`.
    @cxx
    @implementation
    @MainActor
    public func addContextConnection(_ connection: WebCore.SWServerToContextConnection) {
        let key = SWContextConnectionKey(connection.registrableDomainValue(), connection.crossOriginEmbedderPolicyValue())
        assert(state.contextConnections[key] == nil)
        state.contextConnections[key] = WebCore.WeakPtrSWServerToContextConnection(connection)
        contextConnectionCreated(connection)
    }

    @MainActor
    private func contextConnectionCreated(_ contextConnection: WebCore.SWServerToContextConnection) {
        let requestingProcessID = contextConnection.webProcessIdentifier()
        delegateAddAllowedFirstPartyForCookies(
            requestingProcessID,
            .init(requestingProcessID),
            consuming: contextConnection.registrableDomainValue()
        )

        let connections = connectionValues()
        for index in 0..<connections.size() {
            connections[index].get().contextConnectionCreated(contextConnection)
        }

        contextConnection.setInspectable(state.isInspectable)

        let key = SWContextConnectionKey(contextConnection.registrableDomainValue(), contextConnection.crossOriginEmbedderPolicyValue())
        if let pendingDatas = state.pendingContextDatas.removeValue(forKey: key) {
            for dataBox in pendingDatas {
                delegateAddAllowedFirstPartyForCookies(
                    requestingProcessID,
                    .init(requestingProcessID),
                    consuming: dataBox.registrationKey.firstPartyForCookies()
                )
                if let data = dataBox.take() {
                    installContextData(consume data)
                }
            }
        }

        // Fire queued run requests in exact worker and callback insertion order.
        if let runRequests = state.serviceWorkerRunRequests.removeValue(forKey: key) {
            for entry in runRequests {
                let success = runServiceWorkerSwift(entry.workerID)
                for callback in entry.callbacks {
                    callback.invoke(success ? contextConnection : nil)
                }
            }
        }
    }

    /// Implements `removeContextConnection(_:_:)`.
    @cxx
    @implementation
    @MainActor
    public func removeContextConnection(
        _ connection: WebCore.SWServerToContextConnection,
        _ serviceWorkerPageIdentifierForReplacementConnection: WebCore.OptionalScriptExecutionContextIdentifier
    ) {
        let site = connection.siteCopy()
        let siteDomain = swSiteDomain(site)
        let coep = connection.crossOriginEmbedderPolicyValue()
        let pageID =
            serviceWorkerPageIdentifierForReplacementConnection.hasValue
            ? serviceWorkerPageIdentifierForReplacementConnection
            : connection.serviceWorkerPageIdentifier()

        let key = SWContextConnectionKey(siteDomain, coep)
        state.contextConnections.removeValue(forKey: key)

        let domainKey = SWDomainKey(siteDomain)
        var terminatedWorkers: [WebCore.SWServerWorker] = []
        for key in state.runningOrTerminatingWorkers.keys.sorted() {
            if let worker = state.runningOrTerminatingWorkers[key],
                SWDomainKey(worker.topRegistrableDomainValue()) == domainKey
                    && WebCore.contextConnectionCrossOriginEmbedderPolicyValue(worker.crossOriginEmbedderPolicyValue()) == coep
            {
                terminatedWorkers.append(worker)
            }
        }
        for worker in terminatedWorkers {
            workerContextTerminated(worker)
        }

        if needsContextConnectionForRegistrableDomain(siteDomain) {
            createContextConnection(site, pageID, coep)
        }
    }

    /// Implements `terminateIdleServiceWorkers(_:)`.
    @cxx
    @implementation
    @MainActor
    public func terminateIdleServiceWorkers(_ connection: WebCore.SWServerToContextConnection) {
        let domainKey = SWDomainKey(swSiteDomain(connection.siteCopy()))
        let coep = connection.crossOriginEmbedderPolicyValue()
        let idleThreshold = WTF.Seconds(state.isProcessTerminationDelayEnabled ? 10.0 : 2.0)

        var idleWorkers: [WebCore.SWServerWorker] = []
        for key in state.runningOrTerminatingWorkers.keys.sorted() {
            if let worker = state.runningOrTerminatingWorkers[key],
                SWDomainKey(worker.topRegistrableDomainValue()) == domainKey
                    && WebCore.contextConnectionCrossOriginEmbedderPolicyValue(worker.crossOriginEmbedderPolicyValue()) == coep
                    && worker.isIdle(idleThreshold)
            {
                idleWorkers.append(worker)
            }
        }
        for worker in idleWorkers {
            worker.terminate()
        }
    }

    /// Implements `contextConnectionWeakForRegistrableDomain(_:_:)`.
    @cxx
    @implementation
    @MainActor
    public func contextConnectionWeakForRegistrableDomain(
        _ domain: WebCore.RegistrableDomain,
        _ coep: WebCore.CrossOriginEmbedderPolicyValue
    ) -> WebCore.WeakPtrSWServerToContextConnection {
        let normalized = WebCore.contextConnectionCrossOriginEmbedderPolicyValue(coep)
        return state.contextConnections[SWContextConnectionKey(domain, normalized)] ?? WebCore.WeakPtrSWServerToContextConnection()
    }

    /// Implements `createContextConnection(_:_:_:)`.
    @cxx
    @implementation
    @MainActor
    public func createContextConnection(
        _ site: WebCore.Site,
        _ serviceWorkerPageIdentifier: WebCore.OptionalScriptExecutionContextIdentifier,
        _ workerCOEP: WebCore.CrossOriginEmbedderPolicyValue
    ) {
        let coep = WebCore.contextConnectionCrossOriginEmbedderPolicyValue(workerCOEP)
        let siteDomain = swSiteDomain(site)
        let key = SWContextConnectionKey(siteDomain, coep)
        assert(state.contextConnections[key] == nil)
        if state.pendingConnectionDomains.contains(key) { return }

        let requestingProcessID =
            state.clientsByRegistrableDomain.withExistingValueReadOnly(forKey: SWDomainKey(siteDomain)) {
                WebCore.SWServer.firstClientProcessIdentifier($0.set)
            } ?? WebCore.OptionalProcessIdentifier()

        state.pendingConnectionDomains.insert(key)
        let weakServer = weakSelf()
        let onCreated: @MainActor () -> Void = {
            guard let server = weakServer.get() else { return }
            server.state.pendingConnectionDomains.remove(key)
            if server.state.contextConnections[key] != nil { return }
            if server.needsContextConnectionForRegistrableDomain(siteDomain) {
                server.createContextConnection(site, serviceWorkerPageIdentifier, coep)
            }
        }
        delegateCreateContextConnection(
            site,
            requestingProcessID,
            serviceWorkerPageIdentifier,
            coep,
            consuming: .init { onCreated() }
        )
    }

    /// Implements `terminateContextConnectionWhenPossible(_:_:)`.
    @cxx
    @implementation
    @MainActor
    public func terminateContextConnectionWhenPossible(
        _ registrableDomain: WebCore.RegistrableDomain,
        _ processIdentifier: WebCore.ProcessIdentifier
    ) {
        for contextConnection in contextConnectionsForDomain(registrableDomain) {
            if !contextConnection.webProcessIdentifier().isEqual(processIdentifier) { continue }
            if !contextConnection.terminateWhenPossible() { continue }
            removeContextConnection(contextConnection, .init())
            contextConnection.connectionIsNoLongerNeeded()
        }
    }

    @cxx
    @implementation
    @MainActor
    func removeContextConnectionIfPossible(_ domain: WebCore.RegistrableDomain) -> WebCore.SWServer.ShouldDelayRemoval {
        let domainKey = SWDomainKey(domain)
        if state.clientsByRegistrableDomain.contains(domainKey) { return .No }

        let connections = contextConnectionsForDomain(domain)
        if connections.isEmpty { return .No }

        for worker in state.runningOrTerminatingWorkers.values
        where worker.isRunning() && SWDomainKey(worker.topRegistrableDomainValue()) == domainKey && worker.shouldContinue() {
            return .Yes
        }

        for connection in connections {
            removeContextConnection(connection, .init())
            connection.connectionIsNoLongerNeeded()
        }
        return .No
    }

    /// Implements `needsContextConnectionForRegistrableDomain(_:)`.
    @cxx
    @implementation
    @MainActor
    public func needsContextConnectionForRegistrableDomain(_ registrableDomain: WebCore.RegistrableDomain) -> Bool {
        state.clientsByRegistrableDomain.contains(SWDomainKey(registrableDomain))
    }

    /// Implements `hasPendingConnectionDomainImpl(_:_:)`.
    @cxx
    @implementation
    @MainActor
    public func hasPendingConnectionDomainImpl(
        _ domain: WebCore.RegistrableDomain,
        _ coep: WebCore.CrossOriginEmbedderPolicyValue
    ) -> Bool {
        state.pendingConnectionDomains.contains(SWContextConnectionKey(domain, coep))
    }

    // MARK: - Origins, Memory Pressure, Soft Update & Functional Events

    /// Implements `getOriginsWithRegistrations(_:)`.
    @cxx
    @implementation
    @MainActor
    public func getOriginsWithRegistrations(_ callback: WebCore.SWServer.GetOriginsWithRegistrationsCallbackArgument) {
        state.getOriginsWithRegistrationsCallbacks.append(SWOneShot(callback))
        if state.originListImportComplete {
            performGetOriginsWithRegistrationsCallbacks()
        }
    }

    /// Implements `getAllOrigins(_:)`.
    @cxx
    @implementation
    @MainActor
    public func getAllOrigins(_ callback: WebCore.SWServer.GetAllOriginsCallbackArgument) {
        if !state.originListImportComplete {
            state.getAllOriginsCallbacks.append(SWOneShot(callback))
            return
        }
        var handler = callback.take()
        handler(consuming: allClientOrigins())
    }

    @MainActor
    private func performGetOriginsWithRegistrationsCallbacks() {
        precondition(WTF.isMainThread())
        assert(state.originListImportComplete)

        if state.getOriginsWithRegistrationsCallbacks.isEmpty && state.getAllOriginsCallbacks.isEmpty { return }

        if !state.getOriginsWithRegistrationsCallbacks.isEmpty {
            var origins = WebCore.SecurityOriginDataSet()
            for originsForTopOrigin in state.originsYetToBeImported.values {
                for origin in originsForTopOrigin.values {
                    Self.addOriginToSet(&origins, origin.topOrigin)
                    Self.addOriginToSet(&origins, origin.clientOrigin)
                }
            }
            for entry in state.scopeToRegistrationID.values {
                Self.addOriginToSet(&origins, entry.key.topOriginCopy())
                Self.addOriginToSet(&origins, WebCore.SecurityOriginData.fromURL(entry.key.scopeCopy()))
            }
            let callbacks = state.getOriginsWithRegistrationsCallbacks
            state.getOriginsWithRegistrationsCallbacks.removeAll()
            for callback in callbacks { if var h = callback.take()?.take() { h(origins) } }
        }

        if !state.getAllOriginsCallbacks.isEmpty {
            let clientOrigins = allClientOrigins()
            let callbacks = state.getAllOriginsCallbacks
            state.getAllOriginsCallbacks.removeAll()
            for callback in callbacks { if var h = callback.take()?.take() { h(consuming: clientOrigins) } }
        }
    }

    @MainActor
    private func allClientOrigins() -> WebCore.ClientOriginSet {
        var result = WebCore.ClientOriginSet()
        for originsForTopOrigin in state.originsYetToBeImported.values {
            for origin in originsForTopOrigin.values {
                Self.addClientOriginToSet(&result, origin)
            }
        }
        for entry in state.scopeToRegistrationID.values {
            Self.addClientOriginToSet(&result, entry.key.clientOrigin())
        }
        return result
    }

    /// Implements `handleLowMemoryWarning()`.
    @cxx
    @implementation
    @MainActor
    public func handleLowMemoryWarning() {
        if state.isProcessTerminationDelayEnabled {
            for clients in state.clientIdentifiersPerOrigin.values {
                if let timer = clients.terminateServiceWorkersTimer, timer.isActive {
                    timer.rescheduleOneShot(seconds: 0.0)
                }
            }
        }
    }

    // https://w3c.github.io/ServiceWorker/#soft-update
    @cxx
    @implementation
    @MainActor
    func softUpdate(_ registration: WebCore.SWServerRegistration) {
        guard let newestWorker = registration.getNewestWorker().get() else { return }
        var jobData = WebCore.ServiceWorkerJobData(
            WebCore.Process.identifier(),
            WebCore.SWServer.makeServiceWorkerOrClientIdentifier(WebCore.ServiceWorkerIdentifier.generate())
        )
        jobData.scriptURL = registration.scriptURL()
        jobData.topOrigin = registration.keyValue().topOriginCopy()
        jobData.scopeURL = registration.scopeURLWithoutFragment()
        jobData.workerType = newestWorker.type()
        jobData.type = .Update
        scheduleJob(jobData)
    }

    @MainActor
    private func isTopOriginImported(_ topOrigin: WebCore.SecurityOriginData, state: SWServerState) -> Bool {
        if topOrigin.isNull() || topOrigin.isOpaque() {
            return true
        }
        let originKey = SWOriginKey(topOrigin)
        if state.importedTopOrigins.contains(originKey) {
            return true
        }
        if state.originListImportComplete && state.originsYetToBeImported[originKey] == nil {
            state.importedTopOrigins.insert(originKey)
            return true
        }
        return false
    }

    @MainActor
    private func fireFunctionalEventSwift(
        _ registration: WebCore.SWServerRegistration,
        _ completion: @escaping @MainActor (WebCore.SWServerToContextConnection?, SWShouldSkipEvent) -> Void
    ) {
        guard let worker = registration.activeWorker() else {
            completion(nil, .yes)
            return
        }

        if worker.state() == .Activated && worker.isRunning(), let contextConnection = worker.contextConnection() {
            worker.needsRunning()
            completion(contextConnection, .no)
            return
        }

        let weakServer = weakSelf()
        let registrationID = registration.identifierValue()
        let workerID = worker.identifier()
        worker.whenActivated(
            .init(
                consuming: .init { success in
                    MainActor.assumeIsolated {
                        guard let server = weakServer.get() else {
                            completion(nil, .no)
                            return
                        }
                        if !success {
                            if let reg = server.getRegistration(registrationID) {
                                server.softUpdate(reg)
                            }
                            completion(nil, .no)
                            return
                        }
                        guard let worker = server.workerByID(workerID).get() else {
                            completion(nil, .no)
                            return
                        }
                        if worker.contextConnection() == nil {
                            server.createContextConnection(
                                worker.topSiteValue(),
                                worker.serviceWorkerPageIdentifier(),
                                worker.crossOriginEmbedderPolicyValue()
                            )
                        }
                        server.runServiceWorkerIfNecessarySwift(
                            workerID,
                            SWRunWorkerCallback { contextConnection in
                                completion(contextConnection, .no)
                            }
                        )
                    }
                }
            )
        )
    }

    @MainActor
    private func startFunctionalEventTimer(
        for worker: WebCore.SWServerWorker,
        state: SWServerState? = nil
    ) -> SWMainThreadTimer {
        worker.incrementFunctionalEventCounter()
        let timer = SWMainThreadTimer()
        let resolvedState = state ?? self.state
        timer.startOneShot(seconds: resolvedState.isProcessTerminationDelayEnabled ? 10.0 : 2.0) {
            worker.decrementFunctionalEventCounter()
        }
        return timer
    }

    @inline(__always)
    @MainActor
    private static func finishFunctionalEventTimer(_ timer: SWMainThreadTimer, for worker: WebCore.SWServerWorker) {
        if timer.isActive {
            worker.decrementFunctionalEventCounter()
            timer.stop()
        }
    }

    /// Implements `processPushMessage(_:_:_:_:)`.
    @cxx
    @implementation
    @MainActor
    public func processPushMessage(
        _ data: WebCore.OptionalByteVector,
        _ notificationPayload: WebCore.OptionalNotificationPayload,
        _ registrationURL: WTF.URL,
        _ callback: WebCore.SWServer.ProcessPushMessageCallbackArgument
    ) {
        let state = self.state
        let topOrigin = WebCore.SecurityOriginData.fromURL(registrationURL)
        if isTopOriginImported(topOrigin, state: state) {
            let regKey = WebCore.ServiceWorkerRegistrationKey(topOrigin, registrationURL)
            guard let registration = getRegistration(regKey), let worker = registration.activeWorker() else {
                var handler = callback.take()
                handler(true, consuming: notificationPayload)
                return
            }
            if worker.state() == .Activated && worker.isRunning(), let contextConnection = worker.contextConnection() {
                worker.needsRunning()
                let timer = startFunctionalEventTimer(for: worker, state: state)
                let reply = SWOneShot(callback.take())
                contextConnection.firePushEvent(
                    worker.identifier(),
                    data,
                    notificationPayload,
                    .init(
                        consuming: .init { replyValue in
                            MainActor.assumeIsolated {
                                WebCore.SWServer.finishFunctionalEventTimer(timer, for: worker)
                                if var h = reply.take() { h(replyValue.wasProcessed, consuming: replyValue.payload) }
                            }
                        }
                    )
                )
                return
            }
            processPushMessageSlowPath(registration, worker, data, notificationPayload, callback)
            return
        }

        processPushMessageAfterImport(topOrigin, data, notificationPayload, registrationURL, callback)
    }

    @inline(never)
    @MainActor
    private func processPushMessageSlowPath(
        _ registration: WebCore.SWServerRegistration,
        _ worker: WebCore.SWServerWorker,
        _ data: WebCore.OptionalByteVector,
        _ notificationPayload: WebCore.OptionalNotificationPayload,
        _ callback: WebCore.SWServer.ProcessPushMessageCallbackArgument
    ) {
        let reply = SWOneShot(callback.take())
        let weakServer = weakSelf()
        fireFunctionalEventSwift(registration) { contextConnection, shouldSkip in
            guard let contextConnection else {
                if var h = reply.take() { h(shouldSkip == .yes, consuming: notificationPayload) }
                return
            }
            guard let server = weakServer.get() else { return }
            let timer = server.startFunctionalEventTimer(for: worker)
            contextConnection.firePushEvent(
                worker.identifier(),
                data,
                notificationPayload,
                .init(
                    consuming: .init { replyValue in
                        MainActor.assumeIsolated {
                            WebCore.SWServer.finishFunctionalEventTimer(timer, for: worker)
                            if var h = reply.take() { h(replyValue.wasProcessed, consuming: replyValue.payload) }
                        }
                    }
                )
            )
        }
    }

    @inline(never)
    @MainActor
    private func processPushMessageAfterImport(
        _ topOrigin: WebCore.SecurityOriginData,
        _ data: WebCore.OptionalByteVector,
        _ notificationPayload: WebCore.OptionalNotificationPayload,
        _ registrationURL: WTF.URL,
        _ callback: WebCore.SWServer.ProcessPushMessageCallbackArgument
    ) {
        let reply = SWOneShot(callback.take())
        let weakServer = weakSelf()
        importRegistrationsForOriginSwift(topOrigin) {
            guard let server = weakServer.get() else {
                if var h = reply.take() { h(false, consuming: notificationPayload) }
                return
            }
            let origin = WebCore.SecurityOriginData.fromURL(registrationURL)
            let regKey = WebCore.ServiceWorkerRegistrationKey(origin, registrationURL)
            guard let registration = server.getRegistration(regKey), let worker = registration.activeWorker() else {
                if var h = reply.take() { h(true, consuming: notificationPayload) }
                return
            }

            server.fireFunctionalEventSwift(registration) { contextConnection, shouldSkip in
                guard let contextConnection else {
                    if var h = reply.take() { h(shouldSkip == .yes, consuming: notificationPayload) }
                    return
                }
                guard let server = weakServer.get() else { return }
                let timer = server.startFunctionalEventTimer(for: worker)
                contextConnection.firePushEvent(
                    worker.identifier(),
                    data,
                    notificationPayload,
                    .init(
                        consuming: .init { replyValue in
                            MainActor.assumeIsolated {
                                WebCore.SWServer.finishFunctionalEventTimer(timer, for: worker)
                                if var h = reply.take() { h(replyValue.wasProcessed, consuming: replyValue.payload) }
                            }
                        }
                    )
                )
            }
        }
    }

    /// Implements `processNotificationEvent(_:_:_:)`.
    @cxx
    @implementation
    @MainActor
    public func processNotificationEvent(
        _ data: WebCore.NotificationData,
        _ type: WebCore.NotificationEventType,
        _ callback: WebCore.BoolCompletionHandlerArgument
    ) {
        let reply = SWBoolReply(callback.take())
        let topOrigin = WebCore.SecurityOriginData.fromURL(data.serviceWorkerRegistrationURL)
        let weakServer = weakSelf()
        importRegistrationsForOriginSwift(topOrigin) {
            guard let server = weakServer.get() else {
                reply.complete(false)
                return
            }
            let origin = WebCore.SecurityOriginData.fromURL(data.serviceWorkerRegistrationURL)
            let regKey = WebCore.ServiceWorkerRegistrationKey(origin, data.serviceWorkerRegistrationURL)
            guard let registration = server.getRegistration(regKey), let worker = registration.activeWorker() else {
                reply.complete(true)
                return
            }

            server.fireFunctionalEventSwift(registration) { contextConnection, shouldSkip in
                guard let contextConnection, let server = weakServer.get() else {
                    reply.complete(shouldSkip == .yes)
                    return
                }
                let timer = server.startFunctionalEventTimer(for: worker)
                contextConnection.fireNotificationEvent(
                    worker.identifier(),
                    data,
                    type,
                    .init(
                        consuming: .init { succeeded in
                            MainActor.assumeIsolated {
                                WebCore.SWServer.finishFunctionalEventTimer(timer, for: worker)
                                reply.complete(succeeded)
                            }
                        }
                    )
                )
            }
        }
    }

    /// Implements `fireBackgroundFetchEvent(_:_:_:)`.
    @cxx
    @implementation
    @MainActor
    public func fireBackgroundFetchEvent(
        _ registration: WebCore.SWServerRegistration,
        _ fetchInfo: WebCore.BackgroundFetchInformation,
        _ callback: WebCore.VoidCompletionHandlerArgument
    ) {
        let reply = SWVoidReply(callback.take())
        guard let worker = registration.activeWorker() else {
            reply.complete()
            return
        }
        let weakServer = weakSelf()
        fireFunctionalEventSwift(registration) { contextConnection, _ in
            guard let contextConnection, let server = weakServer.get() else {
                reply.complete()
                return
            }
            let timer = server.startFunctionalEventTimer(for: worker)
            contextConnection.fireBackgroundFetchEvent(
                worker.identifier(),
                fetchInfo,
                .init(
                    consuming: .init { _ in
                        MainActor.assumeIsolated {
                            WebCore.SWServer.finishFunctionalEventTimer(timer, for: worker)
                            reply.complete()
                        }
                    }
                )
            )
        }
    }

    /// Implements `fireBackgroundFetchClickEvent(_:_:)`.
    @cxx
    @implementation
    @MainActor
    public func fireBackgroundFetchClickEvent(
        _ registration: WebCore.SWServerRegistration,
        _ fetchInfo: WebCore.BackgroundFetchInformation
    ) {
        guard let worker = registration.activeWorker() else { return }
        let weakServer = weakSelf()
        fireFunctionalEventSwift(registration) { contextConnection, _ in
            guard let contextConnection, let server = weakServer.get() else { return }
            let timer = server.startFunctionalEventTimer(for: worker)
            contextConnection.fireBackgroundFetchClickEvent(
                worker.identifier(),
                fetchInfo,
                .init(
                    consuming: .init { _ in
                        MainActor.assumeIsolated {
                            WebCore.SWServer.finishFunctionalEventTimer(timer, for: worker)
                        }
                    }
                )
            )
        }
    }

    /// Implements `shouldRunServiceWorkersOnMainThreadForTesting()`.
    @cxx
    @implementation
    @MainActor
    public func shouldRunServiceWorkersOnMainThreadForTesting() -> Bool {
        state.shouldRunServiceWorkersOnMainThreadForTesting
    }

    /// Implements `isProcessTerminationDelayEnabled()`.
    @cxx
    @implementation
    @MainActor
    public func isProcessTerminationDelayEnabled() -> Bool {
        state.isProcessTerminationDelayEnabled
    }

    /// Implements `runningOrTerminatingCount()`.
    @cxx
    @implementation
    @MainActor
    public func runningOrTerminatingCount() -> UInt32 {
        UInt32(state.runningOrTerminatingWorkers.count)
    }

    /// Implements `addRoutes(_:_:_:)`.
    @cxx
    @implementation
    @MainActor
    public func addRoutes(
        _ identifier: WebCore.ServiceWorkerRegistrationIdentifier,
        _ routes: WebCore.SWServerWorker.ServiceWorkerRouteVectorArgument,
        _ callback: WebCore.SWServer.AddRoutesCallbackArgument
    ) {
        var handler = callback.take()
        guard let registration = getRegistration(identifier) else {
            handler(
                consuming: WTF.makeUnexpected(WebCore.ExceptionData(code: .InvalidStateError, message: WTF.String("No registration found")))
            )
            return
        }
        guard let installingWorker = registration.installingWorker() else {
            handler(
                consuming: WTF.makeUnexpected(
                    WebCore.ExceptionData(code: .TypeError, message: WTF.String("Service worker is not installing"))
                )
            )
            return
        }
        if let exception = installingWorker.addRoutes(.init(consuming: routes.take())).value {
            handler(consuming: WTF.makeUnexpected(exception))
            return
        }
        handler(consuming: .init())
    }

    /// Implements `addHandlerIfHasControlledClients(_:)`.
    @cxx
    @implementation
    @MainActor
    public func addHandlerIfHasControlledClients(_ callback: WebCore.VoidCompletionHandlerArgument) -> Bool {
        let reply = SWVoidReply(callback.take())
        if state.clientToControllingRegistration.isEmpty {
            reply.complete()
            return false
        }
        state.controlledClientsBecomesEmptyHandlers.append(reply)
        return true
    }

    #if ENABLE_CONTENT_EXTENSIONS
    /// Implements `reportNetworkUsageToAllWorkerClients(_:_:)`.
    @cxx
    @implementation
    @MainActor
    public func reportNetworkUsageToAllWorkerClients(
        _ identifier: WebCore.ServiceWorkerIdentifier,
        _ bytesTransferredOverNetworkDelta: Int
    ) {
        guard let worker = workerByID(identifier).get(),
            let connection = contextConnectionForRegistrableDomain(
                worker.topRegistrableDomainValue(),
                worker.crossOriginEmbedderPolicyValue()
            )
        else {
            return
        }
        let options = WebCore.ServiceWorkerClientQueryOptions(includeUncontrolled: true, type: .Window)
        matchAll(
            worker,
            options,
            .init(
                consuming: .init { clientDataList in
                    for index in 0..<clientDataList.size() {
                        connection.reportNetworkUsageToWorkerClient(
                            clientDataList[index].identifier,
                            UInt64(bytesTransferredOverNetworkDelta)
                        )
                    }
                }
            )
        )
    }
    #endif
}
