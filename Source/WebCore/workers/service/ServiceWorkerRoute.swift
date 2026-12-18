// Copyright (C) 2025 Apple Inc. All rights reserved.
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

internal import WebCore_Private.Core.ExceptionData
internal import WebCore_Private.Core.FetchOptions
internal import WebCore_Private.Core.SecurityPoliciesSwiftTypes
internal import WebCore_Private.Core.ServiceWorkerRoute
internal import wtf.Core.text.WTFString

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

extension WebCore.ServiceWorkerRouteCondition {
    // https://w3c.github.io/ServiceWorker/#match-router-condition
    func matches(
        _ mode: WebCore.FetchOptionsMode,
        _ destination: WebCore.FetchOptionsDestination,
        _ url: borrowing WTF.URL,
        _ httpMethod: WTF.String,
        isServiceWorkerRunning: Bool
    ) -> Bool {
        if orConditionCount() > 0 {
            for index in 0..<orConditionCount()
            where self[index].matches(mode, destination, url, httpMethod, isServiceWorkerRunning: isServiceWorkerRunning) {
                return true
            }
            return false
        }

        if hasNotCondition() {
            return !self[.Condition].matches(mode, destination, url, httpMethod, isServiceWorkerRunning: isServiceWorkerRunning)
        }

        if !urlPatternMatches(url) {
            return false
        }

        if !requestMethodMatches(httpMethod) {
            return false
        }

        if let requestMode = requestModeValue().value, requestMode != mode {
            return false
        }

        if let requestDestination = requestDestinationValue().value, requestDestination != destination {
            return false
        }

        if let runningStatus = runningStatusValue().value, (runningStatus == .Running) != isServiceWorkerRunning {
            return false
        }

        return true
    }

    // https://w3c.github.io/ServiceWorker/#count-router-inner-conditions
    @inline(__always)
    func countInnerConditions(result: Int, depth: Int) -> Int? {
        let remaining = result &- 1
        if remaining == 0 || depth == 0 {
            return nil
        }
        if orConditionCount() == 0 && !hasNotCondition() {
            return remaining
        }
        return countNestedInnerConditions(remaining: remaining, depth: depth)
    }

    @inline(never)
    private func countNestedInnerConditions(remaining: Int, depth: Int) -> Int? {
        var current = remaining
        for index in 0..<orConditionCount() {
            guard let orResult = self[index].countInnerConditions(result: current, depth: depth &- 1) else {
                return nil
            }
            current = orResult
        }

        if hasNotCondition() {
            guard let notResult = self[.Condition].countInnerConditions(result: current, depth: depth &- 1) else {
                return nil
            }
            current = notResult
        }

        return current
    }
    mutating func validate() -> WebCore.OptionalExceptionData {
        let patternException = validateURLPattern()
        if patternException.hasValue {
            return patternException
        }
        for index in 0..<orConditionCount() {
            let exception = self[index].validate()
            if exception.hasValue {
                return exception
            }
        }
        if hasNotCondition() {
            let exception = self[.Condition].validate()
            if exception.hasValue {
                return exception
            }
        }
        let method = requestMethodValue()
        if !method.isNull() {
            let exception = validateRouteRequestMethod(method)
            if exception.hasValue {
                return exception
            }
            normalizeRequestMethod()
        }
        return .init()
    }
}

extension WebCore.ServiceWorkerRoutePattern {
    /// Implements `isolatedCopyOf(_:)`.
    @cxx
    @implementation
    public static func isolatedCopyOf(
        _ pattern: WebCore.ServiceWorkerRoutePattern
    ) -> WebCore.ServiceWorkerRoutePattern {
        var copy = pattern
        copy.protocol = pattern.protocol.isolatedCopy()
        copy.username = pattern.username.isolatedCopy()
        copy.password = pattern.password.isolatedCopy()
        copy.hostname = pattern.hostname.isolatedCopy()
        copy.port = pattern.port.isolatedCopy()
        copy.pathname = pattern.pathname.isolatedCopy()
        copy.search = pattern.search.isolatedCopy()
        copy.hash = pattern.hash.isolatedCopy()
        return copy
    }
}

private let invalidHTTPMethodTokenBytes = Array("Method is not a valid HTTP token.".utf8)
private let forbiddenMethodBytes = Array("Method is forbidden.".utf8)

// RFC 7230 §3.2.6 tchar bitmasks for ASCII 0x00..0x3F and 0x40..0x7F (0 data-cache loads).
private let asciiHTTPTokenLowMask: UInt64 = 0x03FF_6CFA_0000_0000
private let asciiHTTPTokenHighMask: UInt64 = 0x57FF_FFFF_C7FF_FFFE

@inline(__always)
private func isValidRouteHTTPToken<CodeUnit: HTTPHeaderStringCodeUnit>(_ characters: Span<CodeUnit>) -> Bool {
    let count = characters.count
    if count == 0 {
        return false
    }
    for index in 0..<count {
        let unit = characters[index]
        if unit >= 128 {
            return false
        }
        let bit = UInt64(1) &<< (UInt64(unit) & 63)
        let mask = unit < 64 ? asciiHTTPTokenLowMask : asciiHTTPTokenHighMask
        if (mask & bit) == 0 {
            return false
        }
    }
    return true
}

@inline(never)
private func makeInvalidHTTPMethodTokenException() -> WebCore.OptionalExceptionData {
    .init(
        WebCore.ExceptionData(
            code: .TypeError,
            message: WTF.makeStringFromLatin1Characters(invalidHTTPMethodTokenBytes.span)
        )
    )
}

@inline(never)
private func makeForbiddenHTTPMethodException() -> WebCore.OptionalExceptionData {
    .init(
        WebCore.ExceptionData(
            code: .TypeError,
            message: WTF.makeStringFromLatin1Characters(forbiddenMethodBytes.span)
        )
    )
}

private func validateRouteRequestMethodCharacters<CodeUnit: HTTPHeaderStringCodeUnit>(
    _ characters: Span<CodeUnit>
) -> WebCore.OptionalExceptionData {
    if !isValidRouteHTTPToken(characters) {
        return makeInvalidHTTPMethodTokenException()
    }
    if FetchHeaderChecks.isForbiddenMethod(characters) {
        return makeForbiddenHTTPMethodException()
    }
    return .init()
}

private func validateRouteRequestMethod(_ method: WTF.String) -> WebCore.OptionalExceptionData {
    let bytes: Span<UInt8> = WebCore.securityPoliciesSpan8(method)
    if !bytes.isEmpty || method.isEmpty() {
        return validateRouteRequestMethodCharacters(bytes)
    }
    return validateRouteRequestMethodCharacters(method.checkedSpan16())
}
