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

internal import WebCore_Private.Core.Cookie
internal import WebCore_Private.Core.CookieJarDBSwiftTypes
internal import WebCore_Private.Core.CurlParsersSwiftTypes
internal import WebCore_Private.Core.SecurityPoliciesSwiftTypes
internal import wtf.Core.text.WTFString

// The Set-Cookie parser and the domain match of the curl back end's cookie storage. A WTF String is read here as its
// UTF-16 code units, nil for the null String, so that the null and empty Strings the C++ told apart stay apart.
typealias CookieCodeUnits = [UInt16]

// The longest cookie line accepted, less one (RFC 2109, section 6.3, asks for at least 4096 bytes per cookie).
let maxCookieLineLength = 5000

// MARK: String helpers

func cookieCodeUnits(_ string: borrowing WTF.String) -> CookieCodeUnits? {
    if string.isNull() {
        return nil
    }
    var units: CookieCodeUnits = []
    let characters: Span<UInt8> = WebCore.securityPoliciesSpan8(string)
    if !characters.isEmpty {
        units.reserveCapacity(characters.count)
        for index in characters.indices {
            units.append(UInt16(characters[index]))
        }
        return units
    }
    let wide: Span<UInt16> = string.checkedSpan16()
    units.reserveCapacity(wide.count)
    for index in wide.indices {
        units.append(wide[index])
    }
    return units
}

func cookieString(_ units: CookieCodeUnits?) -> WTF.String {
    guard let units else {
        return WTF.String()
    }
    var isLatin1 = true
    for unit in units where unit > 0xFF {
        isLatin1 = false
        break
    }
    if isLatin1 {
        var bytes: [UInt8] = []
        bytes.reserveCapacity(units.count)
        for unit in units {
            bytes.append(UInt8(truncatingIfNeeded: unit))
        }
        return WTF.makeStringFromLatin1Characters(bytes.span)
    }
    return WTF.makeStringFromUTF16Characters(units.span)
}

// The String of a piece the parser cut from its line. The C++ returned substrings of the line, which keep its width: a
// piece of a 16-bit line is 16-bit even when every unit fits in 8 bits. An empty piece is the empty String, which is
// 8-bit whatever the line's width.
func cookieString(_ units: CookieCodeUnits?, isWide: Bool) -> WTF.String {
    guard isWide, let units else {
        return cookieString(units)
    }
    return WTF.makeStringFromUTF16Characters(units.span)
}

func cookieString(ascii text: StaticString) -> CookieCodeUnits {
    var units: CookieCodeUnits = []
    for byte in Swift.String(describing: text).utf8 {
        units.append(UInt16(byte))
    }
    return units
}

// String::find(): the first index of `pattern`; an empty pattern is found at 0.
func cookieFind(_ pattern: CookieCodeUnits, in units: CookieCodeUnits) -> Int? {
    if pattern.isEmpty {
        return 0
    }
    if pattern.count > units.count {
        return nil
    }
    var index = 0
    let lastStart = units.count - pattern.count
    while index <= lastStart {
        var matched = 0
        while matched < pattern.count && units[index + matched] == pattern[matched] {
            matched += 1
        }
        if matched == pattern.count {
            return index
        }
        index += 1
    }
    return nil
}

func cookieFind(_ unit: UInt16, in units: CookieCodeUnits) -> Int? {
    units.firstIndex(of: unit)
}

func cookieStartsWith(_ units: CookieCodeUnits, _ prefix: CookieCodeUnits) -> Bool {
    units.starts(with: prefix)
}

func cookieEndsWith(_ units: CookieCodeUnits, _ unit: UInt16) -> Bool {
    units.last == unit
}

func cookieASCIILowercase(_ units: CookieCodeUnits?) -> CookieCodeUnits? {
    guard var units else {
        return nil
    }
    for index in units.indices where units[index] >= 0x41 && units[index] <= 0x5A {
        units[index] |= 0x20
    }
    return units
}

// equalLettersIgnoringASCIICase() with a lowercase ASCII literal. Like WTF's, it sets bit 0x20 of every code unit rather
// than lowercasing only A-Z, so a control character can match punctuation: "\r" (0x0D) matches the "-" of "max-age".
func cookieEqualLettersIgnoringASCIICase(_ units: CookieCodeUnits?, _ literal: CookieCodeUnits) -> Bool {
    guard let units else {
        return false
    }
    return cookieEqualLettersIgnoringASCIICase(units[...], literal)
}

func cookieEqualLettersIgnoringASCIICase(_ units: ArraySlice<UInt16>, _ literal: CookieCodeUnits) -> Bool {
    guard units.count == literal.count else {
        return false
    }
    for (unit, letter) in zip(units, literal) where unit | 0x20 != letter {
        return false
    }
    return true
}

// String::trim(deprecatedIsSpaceOrNewline), as the part of `units` it keeps; no copy is made.
func cookieTrimmed(_ units: ArraySlice<UInt16>) -> ArraySlice<UInt16> {
    var start = units.startIndex
    var end = units.endIndex
    while start < end && WTF.deprecatedIsSpaceOrNewline(units[start]) {
        start += 1
    }
    while end > start && WTF.deprecatedIsSpaceOrNewline(units[end - 1]) {
        end -= 1
    }
    return units[start..<end]
}

// String::trim(deprecatedIsSpaceOrNewline). Units with nothing to trim are returned as they are, not copied.
func cookieTrim(_ units: CookieCodeUnits?) -> CookieCodeUnits? {
    guard let units else {
        return nil
    }
    let trimmed = cookieTrimmed(units[...])
    return trimmed.count == units.count ? units : Array(trimmed)
}

// parseIntegerAllowingTrailingJunk<int64_t>(): leading whitespace, a sign, at least one decimal digit, and anything
// after; nil when there is no digit or the value does not fit.
func cookieParseInt64AllowingTrailingJunk(_ units: ArraySlice<UInt16>) -> Int64? {
    var index = units.startIndex
    let end = units.endIndex
    // isUnicodeCompatibleASCIIWhitespace(): space, tab, line feed, vertical tab, form feed and carriage return.
    while index < end && (units[index] == 0x20 || (0x09...0x0D).contains(units[index])) {
        index += 1
    }
    var isNegative = false
    if index < end && (units[index] == 0x2B || units[index] == 0x2D) {
        isNegative = units[index] == 0x2D
        index += 1
    }
    var value: Int64 = 0
    var digitCount = 0
    while index < end && units[index] >= 0x30 && units[index] <= 0x39 {
        let digit = Int64(units[index] - 0x30)
        let (multiplied, multiplyOverflow) = value.multipliedReportingOverflow(by: 10)
        let (next, addOverflow) = isNegative ? multiplied.subtractingReportingOverflow(digit) : multiplied.addingReportingOverflow(digit)
        if multiplyOverflow || addOverflow {
            return nil
        }
        value = next
        digitCount += 1
        index += 1
    }
    if digitCount == 0 {
        return nil
    }
    return value
}

// MARK: CookieUtil

private let cookieHTTPOnly = cookieString(ascii: "httponly")
private let cookieSecure = cookieString(ascii: "secure")
private let cookieSameSite = cookieString(ascii: "samesite")
private let cookieLax = cookieString(ascii: "lax")
private let cookieStrict = cookieString(ascii: "strict")
private let cookieDomain = cookieString(ascii: "domain")
private let cookieMaxAge = cookieString(ascii: "max-age")
private let cookieExpiresName = cookieString(ascii: "expires")
private let cookiePath = cookieString(ascii: "path")

// Cookie::SameSitePolicy's values; CookieJarDBSwiftTypes.h asserts them.
let cookieSameSiteNone: Int32 = 0
let cookieSameSiteLax: Int32 = 1
let cookieSameSiteStrict: Int32 = 2

// The parts of a Cookie the parser sets, as code units, before it is made.
struct ParsedCookieFields {
    var name: CookieCodeUnits?
    var value: CookieCodeUnits?
    var domain: CookieCodeUnits?
    var path: CookieCodeUnits?
    var expires: Double?
    var httpOnly = false
    var secure = false
    var session = false
    var sameSite = cookieSameSiteNone
}

func cookieIsIPAddress(_ host: CookieCodeUnits?) -> Bool {
    WebCore.curlCookieHostIsIPAddress(cookieString(host))
}

// The cookie domain match, which CookieJarDB.swift calls. The subdomain test reads the host at the match's start, which
// is the cookie domain's own first character, not the one before the match; it is kept as it was.
func cookieDomainMatch(_ cookieDomainUnits: CookieCodeUnits?, _ host: CookieCodeUnits?) -> Bool {
    let domainUnits = cookieDomainUnits ?? []
    let hostUnits = host ?? []
    // String::find() on a null String finds nothing.
    let index = host == nil || cookieDomainUnits == nil ? nil : cookieFind(domainUnits, in: hostUnits)

    let tailIndex = index.flatMap { $0 + domainUnits.count == hostUnits.count ? $0 : nil }

    // Check if host equals cookie domain.
    if let tailIndex, tailIndex == 0 {
        return true
    }

    // Check if host is a subdomain of the domain in the cookie. Curl uses a '.' in front of domains to indicate it's
    // valid on subdomains.
    if let tailIndex, tailIndex > 0 && hostUnits[tailIndex] == 0x2E {
        return true
    }

    // Check the special case where host equals the cookie domain, except for a leading '.' in the cookie domain,
    // e.g. cookie domain is .apple.com and host is apple.com.
    if domainUnits.first == 0x2E && host != nil && cookieFind(hostUnits, in: domainUnits) == 1 {
        return true
    }

    return false
}

// The attribute is read in place: only a value the cookie keeps is copied.
private func parseCookieAttribute(_ attribute: ArraySlice<UInt16>, _ hasMaxAge: inout Bool, _ result: inout ParsedCookieFields) {
    let attributeName: ArraySlice<UInt16>
    let attributeValue: ArraySlice<UInt16>?

    if let assignmentPosition = attribute.firstIndex(of: 0x3D) {
        attributeName = cookieTrimmed(attribute[..<assignmentPosition])
        attributeValue = cookieTrimmed(attribute[(assignmentPosition + 1)...])
    } else {
        attributeName = cookieTrimmed(attribute)
        attributeValue = nil
    }

    if cookieEqualLettersIgnoringASCIICase(attributeName, cookieHTTPOnly) {
        result.httpOnly = true
    } else if cookieEqualLettersIgnoringASCIICase(attributeName, cookieSecure) {
        result.secure = true
    } else if cookieEqualLettersIgnoringASCIICase(attributeName, cookieSameSite) {
        if let value = attributeValue, cookieEqualLettersIgnoringASCIICase(value, cookieLax) {
            result.sameSite = cookieSameSiteLax
        } else if let value = attributeValue, cookieEqualLettersIgnoringASCIICase(value, cookieStrict) {
            result.sameSite = cookieSameSiteStrict
        } else {
            result.sameSite = cookieSameSiteNone
        }
    } else if cookieEqualLettersIgnoringASCIICase(attributeName, cookieDomain) {
        guard let attributeValue, !attributeValue.isEmpty else {
            return
        }
        var value = Array(attributeValue)

        // Enforce a dot character prefix to hostnames which are not ip addresses and not single value hostnames such
        // as localhost.
        if !cookieIsIPAddress(value) && value.first != 0x2E && cookieFind(0x2E, in: value) != nil {
            value.insert(0x2E, at: 0)
        }

        result.domain = cookieASCIILowercase(value)
    } else if cookieEqualLettersIgnoringASCIICase(attributeName, cookieMaxAge) {
        if let maxAgeSeconds = cookieParseInt64AllowingTrailingJunk(attributeValue ?? []) {
            result.expires = (WebCore.curlCookieWallTimeNowSeconds() + Double(maxAgeSeconds)) * 1000
            result.session = false

            // If there is a max-age attribute as well as an expires attribute the rightmost max-age attribute takes
            // precedence.
            hasMaxAge = true
        } else {
            result.session = true
            result.expires = nil
        }
    } else if cookieEqualLettersIgnoringASCIICase(attributeName, cookieExpiresName) && !hasMaxAge {
        // FIXME: This passes the value's UTF-8 to a date parser that expects Latin-1.
        // parseHTTPDateBody() makes the UTF-8 of the code units, as makeUTF8CString() makes it.
        let units = Array(attributeValue ?? [])
        let expiryTime = parseHTTPDateBody(units.span)
        if !expiryTime.isNaN {
            result.expires = expiryTime
            result.session = false
        } else {
            result.session = true
            result.expires = nil
        }
    } else if cookieEqualLettersIgnoringASCIICase(attributeName, cookiePath) {
        if let value = attributeValue, !value.isEmpty, value.first == 0x2F {
            result.path = Array(value)
        } else {
            result.path = []
        }
    }
}

// CookieUtil::parseCookieHeader: the algorithm of RFC 6265, section 5.2, with what browsers do for a pair with no
// assignment (the whole pair is the value). Only what follows the pair is parsed as attributes.
func parseCookieFields(_ cookieLine: CookieCodeUnits?) -> ParsedCookieFields? {
    let lineUnits = cookieLine ?? []
    if lineUnits.count >= maxCookieLineLength {
        return nil
    }

    let separatorPosition = lineUnits.firstIndex(of: 0x3B)
    let cookiePair = lineUnits[..<(separatorPosition ?? lineUnits.count)]

    var cookie = ParsedCookieFields()
    if let assignmentPosition = cookiePair.firstIndex(of: 0x3D) {
        cookie.name = Array(cookieTrimmed(cookiePair[..<assignmentPosition]))
        cookie.value = Array(cookieTrimmed(cookiePair[(assignmentPosition + 1)...]))
    } else if separatorPosition == nil {
        // RFC 6265 says to ignore cookie pairs with empty names or no assignment character, but browsers treat this
        // kind of cookie string as the cookie value. A null line has a null value.
        cookie.value = cookieTrim(cookieLine)
    } else {
        cookie.value = Array(cookieTrimmed(cookiePair))
    }
    cookie.session = true

    var hasMaxAge = false
    if let separatorPosition {
        // splitAllowingEmptyEntries(';') of what follows the pair.
        var start = separatorPosition + 1
        while true {
            let end = lineUnits[start...].firstIndex(of: 0x3B) ?? lineUnits.count
            parseCookieAttribute(lineUnits[start..<end], &hasMaxAge, &cookie)
            if end == lineUnits.count {
                break
            }
            start = end + 1
        }
    }

    return cookie
}

// The cookie parsed from a line; `isWide` says the line was a 16-bit String, whose pieces stay 16-bit.
func makeCookie(_ fields: ParsedCookieFields, isWide: Bool) -> WebCore.Cookie {
    makeCookie(
        fields,
        name: cookieString(fields.name, isWide: isWide),
        value: cookieString(fields.value, isWide: isWide),
        domain: cookieString(fields.domain, isWide: isWide),
        path: cookieString(fields.path, isWide: isWide)
    )
}

// The cookie with the given strings for its name, value, domain and path, and the rest from the fields. The database
// reads its columns as Strings, which are kept as they are.
func makeCookie(
    _ fields: ParsedCookieFields,
    name: WTF.String,
    value: WTF.String,
    domain: WTF.String,
    path: WTF.String
) -> WebCore.Cookie {
    var cookie = WebCore.Cookie()
    cookie.name = name
    cookie.value = value
    cookie.domain = domain
    cookie.path = path
    if let expires = fields.expires {
        cookie.expires = WebCore.curlCookieExpires(expires)
    } else {
        cookie.expires = WebCore.curlCookieNoExpires()
    }
    cookie.httpOnly = fields.httpOnly
    cookie.secure = fields.secure
    cookie.session = fields.session
    WebCore.curlCookieSetSameSite(&cookie, fields.sameSite)
    return cookie
}

// MARK: Entries for CookieUtil.cpp's declarations

@_expose(Cxx)
func curlCookieParseHeader(_ cookieLine: consuming WTF.String) -> WebCore.CurlParsedCookie {
    let isWide = !cookieLine.is8Bit()
    guard let fields = parseCookieFields(cookieCodeUnits(cookieLine)) else {
        return WebCore.CurlParsedCookie(cookie: WebCore.Cookie(), isValid: false)
    }
    return WebCore.CurlParsedCookie(cookie: makeCookie(fields, isWide: isWide), isValid: true)
}
