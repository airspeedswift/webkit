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

// ProtectionSpace.h, which CurlRequest.h includes: the authentication challenge's server type and scheme.
internal import WebCore_Private.CurlRequest
internal import WebCore_Private.CurlSwiftBoundary
internal import wtf.Core.URL
internal import wtf.Core.text.WTFString

// The proxy URL with its port and the authentication method that CurlProxySettings gives libcurl.

extension WTF.URL {
    private static let socksProxyPort: UInt16 = 1080
    private static let socksProtocols: [StaticString] = ["socks4", "socks4a", "socks5", "socks5h"]

    fileprivate var isInSocksProxyFamily: Bool {
        let scheme = curlSchemeCodeUnits
        return Self.socksProtocols.contains { cookieEqualLettersIgnoringASCIICase(scheme, cookieString(ascii: $0)) }
    }

    // protocol()'s code units: the scheme, which in a valid URL ends at its first ":"; none for an invalid URL.
    var curlSchemeCodeUnits: CookieCodeUnits {
        guard isValid(), let units = cookieCodeUnits(stringCopy()), let colon = cookieFind(UInt16(UInt8(ascii: ":")), in: units) else {
            return []
        }
        return Array(units[..<colon])
    }

    // host()'s code units, read by position as host() is a view; none for an invalid URL.
    var curlHostCodeUnits: CookieCodeUnits {
        let start = hostStart()
        guard isValid(), hostEnd() > start else {
            return []
        }
        return cookieCodeUnits(stringCopy().substring(start, hostEnd() - start)) ?? []
    }

    // protocolIs(): the scheme is `scheme`, a lowercase literal, in any ASCII case.
    func curlProtocolIs(_ scheme: StaticString) -> Bool {
        cookieEqualLettersIgnoringASCIICase(curlSchemeCodeUnits, cookieString(ascii: scheme))
    }

    fileprivate var proxyPort: UInt16? {
        if let explicitPort = port().value {
            return explicitPort
        }

        // For Curl port, if port number is not specified for HTTP Proxy protocol, port 80 is used.
        // This differs for libcurl's default port number for HTTP proxy whose value (1080) is for socks.
        if protocolIsInHTTPFamily() {
            return WebCore.curlProxyDefaultPort(self).value
        }
        if isInSocksProxyFamily {
            return Self.socksProxyPort
        }
        return nil
    }

    // An authentication challenge's port: the URL's, else its scheme's default, else SOCKS' (AuthenticationChallengeCurl).
    fileprivate var challengePort: UInt16? {
        if let explicitPort = port().value {
            return explicitPort
        }
        if let defaultPort = WebCore.curlProxyDefaultPort(self).value {
            return defaultPort
        }
        if isInSocksProxyFamily {
            return Self.socksProxyPort
        }
        return nil
    }

    fileprivate var proxyURLSerializedWithPort: WTF.String? {
        let host = curlHostCodeUnits
        guard !isEmpty(), !host.isEmpty else {
            return nil
        }
        guard protocolIsInHTTPFamily() || isInSocksProxyFamily, let portNumber = proxyPort else {
            return nil
        }

        var units = curlSchemeCodeUnits
        units += cookieString(ascii: "://")
        if hasCredentials() {
            units += cookieCodeUnits(user()) ?? []
            units += cookieString(ascii: ":")
            units += cookieCodeUnits(password()) ?? []
            units += cookieString(ascii: "@")
        }
        units += host
        units += cookieString(ascii: ":")
        units += Swift.String(portNumber).utf8.map { UInt16($0) }
        return cookieString(units)
    }
}

// MARK: Entries for CurlProxySettings.cpp's declarations

// The URL with its port, or the null String where the URL cannot name a proxy.
@_expose(Cxx)
func curlProxySerializedURL(_ url: borrowing WTF.URL) -> WTF.String {
    url.proxyURLSerializedWithPort ?? WTF.String()
}

@_expose(Cxx)
func curlProxyAuthMethod(_ authMethod: CLong) -> CLong {
    let strongestFirst = [
        WebCore.curlAuthNegotiate(), WebCore.curlAuthDigest(), WebCore.curlAuthNTLM(), WebCore.curlAuthBasic(),
    ]
    return strongestFirst.first { authMethod & $0 != 0 } ?? WebCore.curlAuthNone()
}

// MARK: Entries for AuthenticationChallengeCurl.cpp's declarations

// The challenge's port, 0 where the URL gives none.
@_expose(Cxx)
func curlAuthenticationPort(_ url: borrowing WTF.URL) -> UInt16 {
    url.challengePort ?? 0
}

@_expose(Cxx)
func curlAuthenticationServerType(_ url: borrowing WTF.URL, _ isForProxy: Bool) -> WebCore.ProtectionSpaceBaseServerType {
    if url.curlProtocolIs("https") {
        return isForProxy ? .ProxyHTTPS : .HTTPS
    }
    if url.curlProtocolIs("ftp") {
        return isForProxy ? .ProxyFTP : .FTP
    }
    // http, and any other scheme.
    return isForProxy ? .ProxyHTTP : .HTTP
}

// The strongest scheme of libcurl's CURLAUTH_* bits the server offered, in the C++'s order.
@_expose(Cxx)
func curlAuthenticationScheme(_ curlAuth: CLong) -> WebCore.ProtectionSpaceBaseAuthenticationScheme {
    if curlAuth & WebCore.curlAuthNTLM() != 0 {
        return .NTLM
    }
    if curlAuth & WebCore.curlAuthNegotiate() != 0 {
        return .Negotiate
    }
    if curlAuth & WebCore.curlAuthDigest() != 0 {
        return .HTTPDigest
    }
    if curlAuth & WebCore.curlAuthBasic() != 0 {
        return .HTTPBasic
    }
    return .Unknown
}

/// The protection space of a 401 or 407 response: the server's, or the proxy's for a 407, with the strongest scheme
/// curl says it offered and the realm of `authHeader` (its WWW-Authenticate or Proxy-Authenticate field).
///
/// An empty space for any other response. `host` is `url`'s host, `url` the response's URL or, for a 407, the proxy's.
@_expose(Cxx)
func curlProtectionSpaceForPasswordBased(
    _ curlResponse: borrowing WebCore.CurlResponse,
    _ response: borrowing WebCore.ResourceResponse,
    _ url: borrowing WTF.URL,
    _ host: borrowing WTF.String,
    _ authHeader: consuming WTF.String
) -> WebCore.ProtectionSpace {
    let isProxyAuth = response.isProxyAuthenticationRequired()
    if !response.isUnauthorized() {
        if !isProxyAuth {
            return WebCore.ProtectionSpace()
        }
    }
    let port = curlAuthenticationPort(url)
    let serverType = curlAuthenticationServerType(url, isProxyAuth)
    let authenticationScheme = curlAuthenticationScheme(isProxyAuth ? curlResponse.availableProxyAuth : curlResponse.availableHttpAuth)
    let realm = curlAuthenticationRealm(authHeader)
    return WebCore.ProtectionSpace(host, Int32(port), serverType, realm, authenticationScheme)
}

/// The protection space of a server trust challenge for `url`, whose host is `host`.
@_expose(Cxx)
func curlProtectionSpaceForServerTrust(
    _ url: borrowing WTF.URL,
    _ host: borrowing WTF.String,
    _ certificateInfo: borrowing WebCore.CertificateInfo
) -> WebCore.ProtectionSpace {
    let port = curlAuthenticationPort(url)
    let serverType = curlAuthenticationServerType(url, false)
    return WebCore.ProtectionSpace(host, Int32(port), serverType, WTF.String(), .ServerTrustEvaluationRequested, certificateInfo)
}

// The realm of a WWW-Authenticate or Proxy-Authenticate header, unquoted: the null String where it names none. The
// realm is a substring of the header, so it keeps the header's width.
@_expose(Cxx)
func curlAuthenticationRealm(_ authHeader: consuming WTF.String) -> WTF.String {
    let isWide = !authHeader.is8Bit()
    let header = cookieCodeUnits(authHeader) ?? []
    let realmPrefix = cookieString(ascii: "realm=")
    guard let realmPosition = cookieFind(realmPrefix, in: cookieASCIILowercase(header) ?? []) else {
        return WTF.String()
    }

    var realm = Array(header[(realmPosition + realmPrefix.count)...])
    if let comma = cookieFind(UInt16(UInt8(ascii: ",")), in: realm) {
        realm.removeSubrange(comma...)
    }
    let quote = UInt16(UInt8(ascii: "\""))
    if realm.count > 1 && realm.first == quote && realm.last == quote {
        realm = Array(realm.dropFirst().dropLast())
    }
    return cookieString(realm, isWide: isWide)
}
