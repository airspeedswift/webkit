// Copyright (C) 2017 Apple Inc. All rights reserved.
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

public import WebCore_Private.Core.Document
internal import WebCore_Private.Core.DocumentLoader
internal import WebCore_Private.Core.DocumentSettingsValues
internal import WebCore_Private.Core.Frame
internal import WebCore_Private.Core.FrameDestructionObserverInlines
internal import WebCore_Private.Core.LocalDOMWindow
internal import WebCore_Private.Core.LocalFrame
internal import WebCore_Private.Core.PrivateClickMeasurementSwift
internal import WebCore_Private.Core.SecurityOrigin
public import WebCore_Private.Core.SecurityOriginData
internal import WebCore_Private.Core.SecurityPoliciesSwiftTypes
public import WebCore_Private.Core.ServiceWorkerClientData
public import WebCore_Private.Core.ServiceWorkerData
public import WebCore_Private.Core.ServiceWorkerJobData
internal import WebCore_Private.Core.ServiceWorkerRegistrationData
public import WebCore_Private.Core.ServiceWorkerRegistrationKey
internal import WebCore_Private.Core.ServiceWorkerRegistrationOptions
public import WebCore_Private.Core.WorkerGlobalScope
public import wtf.Core.URL
public import wtf.Core.text.WTFString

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

// MARK: - String Helpers

private func isASCIIWhitespace<CodeUnit: FixedWidthInteger & UnsignedInteger>(_ c: CodeUnit) -> Bool {
    c == 0x20 || (c >= 0x09 && c <= 0x0D)
}

private protocol DatabaseKeyCodeUnit: HTTPHeaderStringCodeUnit {
    static func findSeparator(in characters: Span<Self>, from start: Int) -> Int?
    static func makeOriginURLString(scheme: Span<Self>, host: Span<Self>) -> WTF.String
}

extension UInt8: DatabaseKeyCodeUnit {
    @inline(never)
    static func findSeparator(in characters: Span<UInt8>, from start: Int) -> Int? {
        let count = characters.count
        var index = start
        let underscore = SIMD16<UInt8>(repeating: 0x5F)
        while index &+ 16 <= count {
            let chunk = SIMD16<UInt8>(
                characters[index],
                characters[index &+ 1],
                characters[index &+ 2],
                characters[index &+ 3],
                characters[index &+ 4],
                characters[index &+ 5],
                characters[index &+ 6],
                characters[index &+ 7],
                characters[index &+ 8],
                characters[index &+ 9],
                characters[index &+ 10],
                characters[index &+ 11],
                characters[index &+ 12],
                characters[index &+ 13],
                characters[index &+ 14],
                characters[index &+ 15]
            )
            let matches = chunk .== underscore
            if any(matches) {
                for lane in 0..<16 where matches[lane] {
                    return index &+ lane
                }
            }
            index &+= 16
        }
        while index < count {
            if characters[index] == 0x5F {
                return index
            }
            index &+= 1
        }
        return nil
    }

    static func makeOriginURLString(scheme: Span<UInt8>, host: Span<UInt8>) -> WTF.String {
        let length = scheme.count &+ 3 &+ host.count
        return crossOriginAccessControlMakeString(UInt8.self, length) { out in
            var pos = crossOriginAccessControlCopy(scheme, to: &out, at: 0)
            out[pos] = 0x3A // ':'
            out[pos &+ 1] = 0x2F // '/'
            out[pos &+ 2] = 0x2F // '/'
            pos &+= 3
            _ = crossOriginAccessControlCopy(host, to: &out, at: pos)
        }
    }
}

extension UInt16: DatabaseKeyCodeUnit {
    @inline(never)
    static func findSeparator(in characters: Span<UInt16>, from start: Int) -> Int? {
        let count = characters.count
        var index = start
        let underscore = SIMD8<UInt16>(repeating: 0x5F)
        while index &+ 8 <= count {
            let chunk = SIMD8<UInt16>(
                characters[index],
                characters[index &+ 1],
                characters[index &+ 2],
                characters[index &+ 3],
                characters[index &+ 4],
                characters[index &+ 5],
                characters[index &+ 6],
                characters[index &+ 7]
            )
            let matches = chunk .== underscore
            if any(matches) {
                for lane in 0..<8 where matches[lane] {
                    return index &+ lane
                }
            }
            index &+= 8
        }
        while index < count {
            if characters[index] == 0x5F {
                return index
            }
            index &+= 1
        }
        return nil
    }

    static func makeOriginURLString(scheme: Span<UInt16>, host: Span<UInt16>) -> WTF.String {
        let length = scheme.count &+ 3 &+ host.count
        return crossOriginAccessControlMakeString(UInt16.self, length) { out in
            var pos = crossOriginAccessControlCopy(scheme, to: &out, at: 0)
            out[pos] = 0x3A // ':'
            out[pos &+ 1] = 0x2F // '/'
            out[pos &+ 2] = 0x2F // '/'
            pos &+= 3
            _ = crossOriginAccessControlCopy(host, to: &out, at: pos)
        }
    }
}

private func parsePort<CodeUnit: FixedWidthInteger & UnsignedInteger>(_ characters: Span<CodeUnit>) -> UInt16? {
    var index = 0
    while index < characters.count && isASCIIWhitespace(characters[index]) { index &+= 1 }
    if index < characters.count && characters[index] == 0x2B { index &+= 1 } // '+'
    guard index < characters.count, characters[index] >= 0x30 && characters[index] <= 0x39 else { return nil }

    var value: UInt16 = 0
    while index < characters.count && characters[index] >= 0x30 && characters[index] <= 0x39 {
        let (multiplied, mOverflow) = value.multipliedReportingOverflow(by: 10)
        let (sum, aOverflow) = multiplied.addingReportingOverflow(UInt16(characters[index] &- 0x30))
        if mOverflow || aOverflow { return nil }
        value = sum
        index &+= 1
    }
    while index < characters.count && isASCIIWhitespace(characters[index]) { index &+= 1 }
    return index == characters.count ? value : nil
}

private func parseDatabaseKeyCharacters<CodeUnit: DatabaseKeyCodeUnit>(
    _ characters: Span<CodeUnit>
) -> WebCore.OptionalServiceWorkerRegistrationKey {
    guard let first = CodeUnit.findSeparator(in: characters, from: 0),
        let second = CodeUnit.findSeparator(in: characters, from: first &+ 1),
        let third = CodeUnit.findSeparator(in: characters, from: second &+ 1)
    else {
        return WebCore.OptionalServiceWorkerRegistrationKey()
    }

    var shortPort: UInt16?
    // If there's a gap between third and second, we expect to have a port to decode.
    if third &- second > 1 {
        guard let parsed = parsePort(characters.extracting((second &+ 1)..<third)) else {
            return WebCore.OptionalServiceWorkerRegistrationKey()
        }
        shortPort = parsed
    }

    let schemeSlice = characters.extracting(0..<first)
    let hostSlice = characters.extracting((first &+ 1)..<second)
    if !WebCore.PCM.urlFromString(CodeUnit.makeOriginURLString(scheme: schemeSlice, host: hostSlice)).isValid() {
        return WebCore.OptionalServiceWorkerRegistrationKey()
    }

    let scope = WebCore.PCM.urlFromString(CodeUnit.httpHeaderString(characters.extracting((third &+ 1)..<characters.count)))
    if !scope.isValid() {
        return WebCore.OptionalServiceWorkerRegistrationKey()
    }

    let scheme = CodeUnit.httpHeaderString(schemeSlice)
    let host = CodeUnit.httpHeaderString(hostSlice)
    let topOrigin = WebCore.SecurityOriginData(scheme, host, shortPort.map { .init($0) } ?? .init())
    return WebCore.OptionalServiceWorkerRegistrationKey(WebCore.ServiceWorkerRegistrationKey(topOrigin, scope))
}

// MARK: - ServiceWorkerRegistrationOptions & ServiceWorkerData & ServiceWorkerRegistrationData

extension WebCore.ServiceWorkerRegistrationOptions {
    @cxx
    @implementation
    static func isolatedCopyOf(_ value: WebCore.ServiceWorkerRegistrationOptions) -> WebCore.ServiceWorkerRegistrationOptions {
        var copy = value
        copy.scope = value.scope.isolatedCopy()
        return copy
    }
}

extension WebCore.ServiceWorkerData {
    /// Implements `isolatedCopyOf(_:)`.
    @cxx
    @implementation
    public static func isolatedCopyOf(_ value: WebCore.ServiceWorkerData) -> WebCore.ServiceWorkerData {
        var copy = value
        copy.scriptURL = value.scriptURL.isolatedCopy()
        return copy
    }
}

extension WebCore.ServiceWorkerRegistrationData {
    /// Implements `isolatedCopyOf(_:)`.
    @cxx
    @implementation
    public static func isolatedCopyOf(_ value: WebCore.ServiceWorkerRegistrationData) -> WebCore.ServiceWorkerRegistrationData {
        var copy = value
        copy.key = WebCore.ServiceWorkerRegistrationKey.isolatedCopyOf(value.key)
        copy.scopeURL = value.scopeURL.isolatedCopy()
        if let worker = value.installingWorker.value {
            copy.installingWorker = .init(WebCore.ServiceWorkerData.isolatedCopyOf(worker))
        }
        if let worker = value.waitingWorker.value {
            copy.waitingWorker = .init(WebCore.ServiceWorkerData.isolatedCopyOf(worker))
        }
        if let worker = value.activeWorker.value {
            copy.activeWorker = .init(WebCore.ServiceWorkerData.isolatedCopyOf(worker))
        }
        return copy
    }
}

// MARK: - ServiceWorkerRegistrationKey

extension WebCore.ServiceWorkerRegistrationKey {
    /// Implements `emptyKey()`.
    @cxx
    @implementation
    public static func emptyKey() -> WebCore.ServiceWorkerRegistrationKey {
        WebCore.ServiceWorkerRegistrationKey()
    }

    /// Implements `isolatedCopyOf(_:)`.
    @cxx
    @implementation
    public static func isolatedCopyOf(_ key: WebCore.ServiceWorkerRegistrationKey) -> WebCore.ServiceWorkerRegistrationKey {
        WebCore.ServiceWorkerRegistrationKey(key.m_topOrigin.isolatedCopy(), key.m_scope.isolatedCopy())
    }

    @cxx
    @implementation
    static func toDatabaseKey(_ key: WebCore.ServiceWorkerRegistrationKey) -> WTF.String {
        let proto = key.m_topOrigin[.Protocol]
        let host = key.m_topOrigin[.Host]
        let scope = WebCore.PCM.urlString(key.m_scope)
        let port = key.m_topOrigin.port().value

        var portDigits = InlineArray<5, UInt8>(repeating: 0)
        var portLength = 0
        if var portValue = port {
            repeat {
                portDigits[portLength] = UInt8(truncatingIfNeeded: (portValue % 10) &+ 0x30)
                portValue /= 10
                portLength &+= 1
            } while portValue != 0
        }

        let b1 = proto.is8Bit() ? WTF.bytesOfLatin1Characters(proto.span8()) : Span<UInt8>()
        let u1 = proto.is8Bit() ? Span<UInt16>() : proto.checkedSpan16()
        let b2 = host.is8Bit() ? WTF.bytesOfLatin1Characters(host.span8()) : Span<UInt8>()
        let u2 = host.is8Bit() ? Span<UInt16>() : host.checkedSpan16()
        let b3 = scope.is8Bit() ? WTF.bytesOfLatin1Characters(scope.span8()) : Span<UInt8>()
        let u3 = scope.is8Bit() ? Span<UInt16>() : scope.checkedSpan16()

        let length = Int(proto.length()) &+ 1 &+ Int(host.length()) &+ 1 &+ portLength &+ 1 &+ Int(scope.length())
        if u1.isEmpty && u2.isEmpty && u3.isEmpty {
            return crossOriginAccessControlMakeString(UInt8.self, length) { out in
                var pos = crossOriginAccessControlCopy(b1, to: &out, at: 0)
                out[pos] = 0x5F
                pos &+= 1
                pos = crossOriginAccessControlCopy(b2, to: &out, at: pos)
                out[pos] = 0x5F
                pos &+= 1
                var digitIndex = portLength
                while digitIndex > 0 {
                    digitIndex &-= 1
                    out[pos] = portDigits[digitIndex]
                    pos &+= 1
                }
                out[pos] = 0x5F
                pos &+= 1
                _ = crossOriginAccessControlCopy(b3, to: &out, at: pos)
            }
        }
        return crossOriginAccessControlMakeString(UInt16.self, length) { out in
            var pos = u1.isEmpty ? crossOriginAccessControlCopy(b1, to: &out, at: 0) : crossOriginAccessControlCopy(u1, to: &out, at: 0)
            out[pos] = 0x5F
            pos &+= 1
            pos = u2.isEmpty ? crossOriginAccessControlCopy(b2, to: &out, at: pos) : crossOriginAccessControlCopy(u2, to: &out, at: pos)
            out[pos] = 0x5F
            pos &+= 1
            var digitIndex = portLength
            while digitIndex > 0 {
                digitIndex &-= 1
                out[pos] = UInt16(portDigits[digitIndex])
                pos &+= 1
            }
            out[pos] = 0x5F
            pos &+= 1
            _ = u3.isEmpty ? crossOriginAccessControlCopy(b3, to: &out, at: pos) : crossOriginAccessControlCopy(u3, to: &out, at: pos)
        }
    }

    /// Implements `fromDatabaseKey(_:)`.
    @cxx
    @implementation
    public static func fromDatabaseKey(_ key: WTF.String) -> WebCore.OptionalServiceWorkerRegistrationKey {
        let localKey = copy key
        if localKey.isEmpty() {
            return WebCore.OptionalServiceWorkerRegistrationKey()
        }
        return localKey.is8Bit()
            ? parseDatabaseKeyCharacters(WTF.bytesOfLatin1Characters(localKey.span8()))
            : parseDatabaseKeyCharacters(localKey.checkedSpan16())
    }
}

// MARK: - ServiceWorkerJobData

extension WebCore.ServiceWorkerJobData {
    @cxx
    @implementation
    static func isolatedCopyOf(_ job: WebCore.ServiceWorkerJobData) -> WebCore.ServiceWorkerJobData {
        var result = job
        result.scriptURL = job.scriptURL.isolatedCopy()
        result.clientCreationURL = job.clientCreationURL.isolatedCopy()
        result.topOrigin = job.topOrigin.isolatedCopy()
        result.scopeURL = job.scopeURL.isolatedCopy()
        if let options = job.registrationOptions.value {
            assert(job.type == .Register)
            result.registrationOptions = .init(WebCore.ServiceWorkerRegistrationOptions.isolatedCopyOf(options))
        }
        return result
    }

    // https://w3c.github.io/ServiceWorker/#dfn-job-equivalent
    @cxx
    @implementation
    static func areEquivalent(_ lhs: WebCore.ServiceWorkerJobData, _ rhs: WebCore.ServiceWorkerJobData) -> Bool {
        if lhs.type != rhs.type {
            return false
        }
        switch lhs.type {
        case .Register:
            guard let lhsOptions = lhs.registrationOptions.value, let rhsOptions = rhs.registrationOptions.value else {
                assert(false)
                return false
            }
            return lhs.scopeURL == rhs.scopeURL
                && lhs.scriptURL == rhs.scriptURL
                && lhs.workerType == rhs.workerType
                && lhsOptions.updateViaCache == rhsOptions.updateViaCache
        case .Update:
            return lhs.scopeURL == rhs.scopeURL && lhs.scriptURL == rhs.scriptURL && lhs.workerType == rhs.workerType
        case .Unregister:
            return lhs.scopeURL == rhs.scopeURL
        @unknown default:
            return false
        }
    }
}

// MARK: - ServiceWorkerClientData

extension WebCore.Document {
    fileprivate var serviceWorkerClientFrameType: WebCore.ServiceWorkerClientFrameType {
        guard let frame = WebCore.ServiceWorkerClientData.documentFrame(self) else {
            return .None
        }
        if frame.isMainFrame() {
            if let window = window(), window.opener() != nil {
                return .Auxiliary
            }
            return .TopLevel
        }
        return .Nested
    }
}

extension WebCore.ServiceWorkerClientData {
    /// Implements `isolatedCopyOf(_:)`.
    @cxx
    @implementation
    public static func isolatedCopyOf(_ value: WebCore.ServiceWorkerClientData) -> WebCore.ServiceWorkerClientData {
        var copy = value
        copy.url = value.url.isolatedCopy()
        copy.ownerURL = value.ownerURL.isolatedCopy()
        var origins = WebCore.ServiceWorkerStringVector()
        for index in 0..<value.ancestorOrigins.size() {
            origins.append(consuming: value.ancestorOrigins[index].isolatedCopy())
        }
        copy.ancestorOrigins = origins
        return copy
    }

    /// Implements `from(_:)`.
    @cxx
    @implementation
    public static func from(_ document: WebCore.Document) -> WebCore.ServiceWorkerClientData {
        let lastNavigationWasAppInitiated: WebCore.LastNavigationWasAppInitiated =
            (document.loader()?.lastNavigationWasAppInitiated() == true) ? .Yes : .No

        var ancestorOrigins = WebCore.ServiceWorkerStringVector()
        if let frame = WebCore.ServiceWorkerClientData.documentFrame(document) {
            var ancestor = frame.parent().get()
            while let current = ancestor {
                if let origin = current.frameDocumentSecurityOrigin() {
                    ancestorOrigins.append(consuming: origin.toString())
                }
                ancestor = current.parent().get()
            }
        }

        let info = WebCore.ServiceWorkerClientData.extractDocumentInfo(document)
        return WebCore.ServiceWorkerClientData(
            identifier: info.identifier,
            type: .Window,
            frameType: document.serviceWorkerClientFrameType,
            url: info.url,
            ownerURL: WTF.URL(),
            pageIdentifier: document.pageID(),
            frameIdentifier: document.frameID(),
            lastNavigationWasAppInitiated: lastNavigationWasAppInitiated,
            advancedPrivacyProtections: document.advancedPrivacyProtections(),
            isVisible: !document.hidden(),
            isFocused: document.hasFocus(),
            focusOrder: 0,
            ancestorOrigins: ancestorOrigins,
            globalPrivacyControlEnabled: info.globalPrivacyControlEnabled
        )
    }

    /// Implements `from(_:)`.
    @cxx
    @implementation
    public static func from(_ scope: WebCore.WorkerGlobalScope) -> WebCore.ServiceWorkerClientData {
        let clientType: WebCore.ServiceWorkerClientType = scope.type() == .SharedWorker ? .Sharedworker : .Worker
        let info = WebCore.ServiceWorkerClientData.extractWorkerInfo(scope)
        return WebCore.ServiceWorkerClientData(
            identifier: info.identifier,
            type: clientType,
            frameType: .None,
            url: info.url,
            ownerURL: info.ownerURL,
            pageIdentifier: .init(),
            frameIdentifier: .init(),
            lastNavigationWasAppInitiated: .No,
            advancedPrivacyProtections: scope.advancedPrivacyProtections(),
            isVisible: false,
            isFocused: false,
            focusOrder: 0,
            ancestorOrigins: WebCore.ServiceWorkerStringVector(),
            globalPrivacyControlEnabled: info.globalPrivacyControlEnabled
        )
    }
}
