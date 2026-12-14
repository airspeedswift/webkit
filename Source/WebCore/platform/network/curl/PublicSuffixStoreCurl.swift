// Copyright (C) 2018 Sony Interactive Entertainment Inc.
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

// libpsl.h, which CurlSwiftBoundary.h includes: libpsl's built-in public suffix list.
internal import WebCore_Private.CurlSwiftBoundary
internal import wtf.Core.text.WTFString

// PublicSuffixStore's lookups on the curl ports, over libpsl's built-in list. libpsl reads a domain as a C string of
// its UTF-8, which is what makeUTF8CString() made: the String's UTF-16, an unpaired surrogate as U+FFFD.

// The UTF-8 of a String, as makeUTF8CString() makes it; nil for the null String.
private func publicSuffixUTF8(_ domain: borrowing WTF.String) -> [UInt8]? {
    guard let units = cookieCodeUnits(domain) else {
        return nil
    }
    return Array(Swift.String(decoding: units, as: UTF16.self).utf8)
}

// Whether libpsl's built-in list holds this domain as a public suffix, without its wildcard rule.
private func publicSuffixListHolds(_ domain: [UInt8]) -> Bool {
    let characters = domain.map { CChar(bitPattern: $0) } + [0]
    // Safe: the array is held for the call.
    return unsafe psl_is_public_suffix2(psl_builtin(), characters, PSL_TYPE_ANY | PSL_TYPE_NO_STAR_RULE) != 0
}

// The registrable domain of this domain, copied out of libpsl's answer, or nil where it finds none.
private func publicSuffixRegistrableDomain(_ domain: [UInt8]) -> [UInt8]? {
    let characters = domain + [0]
    var start = 0
    guard WebCore.curlPublicSuffixRegistrableDomainOffset(characters.span, &start), start <= domain.count else {
        return nil
    }
    return Array(domain[start...].prefix { $0 != 0 })
}

// MARK: Entries for PublicSuffixStoreCurl.cpp's declarations

@_expose(Cxx)
func curlIsPublicSuffix(_ domain: consuming WTF.String) -> Bool {
    if domain.isEmpty() {
        return false
    }
    guard let utf8 = publicSuffixUTF8(domain.convertToLowercaseWithoutLocale()) else {
        return false
    }
    return publicSuffixListHolds(utf8)
}

// The registrable domain as Latin-1, as libpsl returns it, or the null String where there is none.
@_expose(Cxx)
func curlTopPrivatelyControlledDomain(_ domain: consuming WTF.String) -> WTF.String {
    if curlIsPublicSuffix(copy domain) {
        return WTF.String()
    }

    // This function is expected to work with the format used by cookies, so skip any leading dots.
    guard let utf8 = publicSuffixUTF8(domain) else {
        return WTF.String()
    }
    let afterDots = Array(utf8.drop { $0 == UInt8(ascii: ".") })
    if afterDots.isEmpty {
        return WTF.String()
    }

    guard let registrableDomain = publicSuffixRegistrableDomain(afterDots) else {
        return WTF.String()
    }
    return WTF.makeStringFromLatin1Characters(registrableDomain.span)
}
