// Copyright (C) 2015 Apple Inc. All rights reserved.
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

public import WebCore_Private.Core.RegistrableDomain
internal import WebCore_Private.Core.ResourceLoadInfo

/// A resource load as the content rule lists match it, made from a `ResourceLoadInfo` where its URLs are, so that it
/// can be sent to another thread.
struct ContentRuleListLoadInfo: Sendable {
    let resourceURL: URLCharacters?
    let mainDocumentURL: URLCharacters?
    let frameURL: URLCharacters?
    let type: UInt32
    let isThirdParty: Bool
    let mainFrameContext: Bool
    let requestMethod: WebCore.ContentExtensions.RequestMethod

    /// A description of `info`, whose URL strings the caller passes by value.
    init(
        _ info: borrowing WebCore.ContentExtensions.ResourceLoadInfo,
        resourceURL resourceURLString: borrowing WTF.String,
        mainDocumentURL mainDocumentURLString: borrowing WTF.String,
        frameURL frameURLString: borrowing WTF.String
    ) {
        resourceURL = URLCharacters(string: resourceURLString)
        mainDocumentURL = URLCharacters(string: mainDocumentURLString)
        frameURL = URLCharacters(string: frameURLString)
        type = info.type.toRaw()
        isThirdParty = !WebCore.RegistrableDomain(info.mainDocumentURL).matches(info.resourceURL)
        mainFrameContext = info.mainFrameContext
        requestMethod = info.requestMethod
    }

    var resourceFlags: WebCore.ContentExtensions.ResourceFlags {
        Self.resourceFlags(type: type, isThirdParty: isThirdParty, mainFrameContext: mainFrameContext, requestMethod: requestMethod)
    }

    /// A load's resource type, load type, load context and request method, as rule lists match them.
    static func resourceFlags(
        type: UInt32,
        isThirdParty: Bool,
        mainFrameContext: Bool,
        requestMethod: WebCore.ContentExtensions.RequestMethod
    ) -> WebCore.ContentExtensions.ResourceFlags {
        assert(type != 0)
        let loadType: WebCore.ContentExtensions.LoadType = isThirdParty ? .ThirdParty : .FirstParty
        let loadContext: WebCore.ContentExtensions.LoadContext = mainFrameContext ? .TopFrame : .ChildFrame
        return type | loadType.rawValue | loadContext.rawValue | requestMethod.rawValue
    }

    /// The name of the first resource type in `type`, a load's resource type flags, in the rule list syntax.
    static func resourceTypeName(_ type: UInt32) -> StaticString {
        switch firstResourceType(type) {
        case .TopDocument: "top-document"
        case .ChildDocument: "child-document"
        case .Image: "image"
        case .StyleSheet: "style-sheet"
        case .Script: "script"
        case .Font: "font"
        case .WebSocket: "websocket"
        case .Fetch: "fetch"
        case .SVGDocument: "svg-document"
        case .Media: "media"
        case .Popup: "popup"
        case .Ping: "ping"
        case .CSPReport: "csp-report"
        case .Other: "other"
        default: "raw"
        }
    }

    /// The name of the first resource type in `type`, a load's resource type flags, in a matched rule's report.
    static func resourceTypeNameForMatchedRule(_ type: UInt32) -> StaticString {
        switch firstResourceType(type) {
        case .TopDocument: "main_frame"
        case .ChildDocument: "sub_frame"
        case .Image: "image"
        case .StyleSheet: "stylesheet"
        case .Script: "script"
        case .Font: "font"
        case .WebSocket: "websocket"
        case .Fetch: "xmlhttprequest"
        case .Media: "media"
        case .Ping: "ping"
        case .CSPReport: "csp_report"
        default: "other"
        }
    }

    private static func firstResourceType(_ type: UInt32) -> WebCore.ContentExtensions.ResourceType? {
        WebCore.ContentExtensions.ResourceType(rawValue: type & (0 &- type))
    }
}

/// The request methods a rule list names, by lowercase name.
private let requestMethodNames: [(name: Swift.String, method: WebCore.ContentExtensions.RequestMethod)] = [
    ("get", .Get), ("head", .Head), ("options", .Options), ("trace", .Trace), ("put", .Put), ("delete", .Delete),
    ("post", .Post), ("patch", .Patch), ("connect", .Connect),
]

extension WebCore.ContentExtensions.ResourceLoadInfo {
    /// The load's resource type, load type, load context and request method, as rule lists match them.
    var resourceFlags: WebCore.ContentExtensions.ResourceFlags {
        ContentRuleListLoadInfo.resourceFlags(
            type: type.toRaw(),
            isThirdParty: !WebCore.RegistrableDomain(mainDocumentURL).matches(resourceURL),
            mainFrameContext: mainFrameContext,
            requestMethod: requestMethod
        )
    }

    /// The name of the first resource type in `resourceType`, a load's resource type flags, in a matched rule's
    /// report.
    @cxx
    @implementation
    public static func resourceTypeNameForMatchedRule(_ resourceType: UInt32) -> WTF.String {
        WTF.String(swiftString: ContentRuleListLoadInfo.resourceTypeNameForMatchedRule(resourceType).description)
    }

    /// The request method named `name`, ignoring ASCII case, or `None` for any other name.
    @cxx
    @implementation
    public static func readRequestMethod(_ name: WTF.String) -> WebCore.ContentExtensions.RequestMethod {
        requestMethod(named: name) ?? .None
    }

    /// The request method a rule list's name stands for, ignoring ASCII case, or nil for an unknown name.
    static func requestMethod(named name: WTF.String) -> WebCore.ContentExtensions.RequestMethod? {
        for (lowercaseName, method) in requestMethodNames where name.equalsASCII(lowercaseName, ignoringASCIICase: true) {
            return method
        }
        return nil
    }
}

extension WTF.String {
    /// Whether the string's code units are the ASCII literal's, ASCII letters folded when `ignoringASCIICase`, as
    /// WTF's equal and equalIgnoringASCIICase compare with an ASCIILiteral.
    func equalsASCII(_ literal: Swift.String, ignoringASCIICase: Bool) -> Bool {
        func folded(_ codeUnit: UInt16) -> UInt16 {
            ignoringASCIICase && (0x41...0x5A).contains(codeUnit) ? codeUnit | 0x20 : codeUnit
        }
        let ascii = literal.utf8
        if is8Bit() {
            let latin1: Span<WTF.Latin1Character> = span8()
            guard latin1.count == ascii.count else {
                return false
            }
            for (index, byte) in ascii.enumerated() where folded(UInt16(latin1[index].value)) != UInt16(byte) {
                return false
            }
            return true
        }
        let utf16: Span<UInt16> = checkedSpan16()
        guard utf16.count == ascii.count else {
            return false
        }
        for (index, byte) in ascii.enumerated() where folded(utf16[index]) != UInt16(byte) {
            return false
        }
        return true
    }
}
