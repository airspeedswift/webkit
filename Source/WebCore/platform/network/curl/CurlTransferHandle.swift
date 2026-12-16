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

internal import WebCore_Private.Core.SecurityPoliciesSwiftTypes
internal import WebCore_Private.CurlContext
internal import WebCore_Private.CurlSwiftBoundary

// A WTF.String of ASCII text.
func curlWTFString(_ ascii: Swift.String) -> WTF.String {
    WTF.makeStringFromLatin1Characters(ascii.utf8.span)
}

// `makeString(first, second)`: the two strings' code units joined (a null String joins as an empty one).
func curlConcatenate(_ first: borrowing WTF.String, _ second: borrowing WTF.String) -> WTF.String {
    cookieString((cookieCodeUnits(first) ?? []) + (cookieCodeUnits(second) ?? []))
}

// ALPN Protocol ID (RFC7301) https://tools.ietf.org/html/rfc7301
private let httpVersion10 = "http/1.0"
private let httpVersion11 = "http/1.1"
private let httpVersion2 = "h2"
private let httpVersion3 = "h3"

// A request's easy handle and what it learns about its connection. Only the scheduler's thread uses it: it is not
// Sendable, and its owner keeps it in the scheduler actor's state (CurlRequestTransferState). Only its private members
// call the easy handle, with its own identifier.
struct CurlTransferHandle: ~Copyable {
    enum VerifyPeer: Int {
        case disable = 0
        case enable = 1
    }

    enum VerifyHost: Int {
        case looseNameCheck = 0
        case strictNameCheck = 2
    }

    enum LocalhostAlias {
        case disable
        case enable
    }

    // FIXME: Make this private once a private type links under ThinLTO on Windows ("Invalid weak external").
    struct TLSConnectionInfo {
        var `protocol`: WTF.String
        var cipher: WTF.String
    }

    // The easy handle's, which C++ holds by it (curlEasyCreate) until this goes.
    let identifier: WebCore.CurlTransferIdentifier
    private(set) var url = WTF.URL()
    private var tlsConnectionInfo: TLSConnectionInfo?
    private var cachedCertificateInfo: WebCore.CertificateInfo?

    // The handle of the transfer's own identifier, nil where curl cannot make one: then nothing is held, and nothing is
    // destroyed for it. The identifier is minted with the transfer and never given twice (CurlTransfers), and
    // curlEasyCreate refuses one a handle holds, so this handle is its identifier's only one, which every by-identifier
    // call below rests on.
    init?(for transfer: CurlRequestTransfer) {
        let identifier = transfer.identifier
        guard Self.easyCreate(identifier) else {
            return nil
        }
        self.identifier = identifier
        let settings = CurlContextSettings.shared
        setLong(CURLOPT_NOSIGNAL, 1)
        _ = easySetNullString(CURLOPT_COOKIEFILE)
        enableShareHandle()
        enableAcceptEncoding()
        enableAllowedProtocols()
        enableAltSvc()
        setDnsCacheTimeout(settings.dnsCacheTimeout)
        setConnectTimeout(settings.connectTimeout)
        enableProxyIfExists()
        #if DEBUG
        enableVerboseIfUsed()
        enableStdErrIfUsed()
        #endif
    }

    deinit {
        Self.easyDestroy(identifier)
    }

    static func errorDescription(_ errorCode: CURLcode) -> WTF.String {
        WebCore.curlErrorDescription(errorCode)
    }

    func perform() -> CURLcode {
        easyPerform()
    }

    func pause(_ bitmask: Int32) -> CURLcode {
        easyPause(bitmask)
    }

    func enableShareHandle() {
        _ = easySetShareHandle()
    }

    mutating func setURL(_ url: WTF.URL, _ localhostAlias: LocalhostAlias) {
        self.url = url.isolatedCopy()

        // Without the fragment, which curl would send, and for a local file without the query.
        _ = easySetString(CURLOPT_URL, WebCore.curlRequestURLString(url))
        if url.curlProtocolIs("https") {
            enableSSL()
        }

        if localhostAlias == .enable {
            let alias = WebCore.curlLocalhostAlias(url)
            guard !WebCore.curlIsNull(alias) else {
                return
            }
            _ = easySetResolve(alias)
        }
    }

    // The context's TLS settings, copied: curl copies the strings before this returns.
    private func enableSSL() {
        let settings = WebCore.curlContextSSLSettings()
        if settings.ignoreSSLErrors {
            setSslVerifyPeer(.disable)
            setSslVerifyHost(.looseNameCheck)
        } else {
            setSslVerifyPeer(.enable)
            setSslVerifyHost(.strictNameCheck)
        }

        _ = easySetString(CURLOPT_SSL_CIPHER_LIST, settings.cipherList)
        if !WebCore.curlIsNull(settings.ecCurves) {
            _ = easySetString(CURLOPT_SSL_EC_CURVES, settings.ecCurves)
        }

        _ = easySetSSLContextCallback()

        #if os(Windows)
        setLong(CURLOPT_SSL_OPTIONS, Int(CURLSSLOPT_NATIVE_CA))
        #else
        if !settings.caCertPath.isNull() {
            setCACertPath(WTF.makeUTF8CString(settings.caCertPath))
        } else if let caCertData = settings.caCertData.value {
            _ = easySetCACertBlob(caCertData.span)
        }
        #endif
    }

    func disableServerTrustEvaluation() {
        setSslVerifyPeer(.disable)
        setSslVerifyHost(.looseNameCheck)
    }

    // MARK: Request headers

    // In the map's iteration order: its common headers, then its uncommon ones. Read through its spans, as
    // FetchHeaders.swift does: on Windows a for-in over its C++ iterator does not link (an undefined standard library symbol).
    func appendRequestHeaders(_ headers: borrowing WebCore.HTTPHeaderMap) {
        let commonHeaders: Span<WebCore.HTTPHeaderMap.CommonHeader> = headers.commonHeadersSpan()
        for index in commonHeaders.indices {
            appendRequestHeader(WebCore.securityPoliciesHTTPHeaderNameString(commonHeaders[index].key), commonHeaders[index].value)
        }
        let uncommonHeaders: Span<WebCore.HTTPHeaderMap.UncommonHeader> = headers.uncommonHeadersSpan()
        for index in uncommonHeaders.indices {
            appendRequestHeader(uncommonHeaders[index].key, uncommonHeaders[index].value)
        }
    }

    func appendRequestHeader(_ name: WTF.String, _ value: WTF.String) {
        let header: WTF.String
        if value.isEmpty() {
            // Insert the ; to tell curl that this header has an empty value.
            header = curlConcatenate(name, curlWTFString(";"))
        } else {
            header = curlConcatenate(curlConcatenate(name, curlWTFString(": ")), value)
        }
        appendRequestHeader(header)
    }

    func removeRequestHeader(_ name: WTF.String) {
        // Add a header with no content, the internally used header will get disabled.
        appendRequestHeader(curlConcatenate(name, curlWTFString(":")))
    }

    func appendRequestHeader(_ header: WTF.String) {
        let proxyPrefix = "proxy-".utf8.span
        let latin1Header: Span<UInt8> = WebCore.securityPoliciesSpan8(header)
        let isProxyHeader =
            latin1Header.isEmpty
            ? HTTPHeaderCodeUnits.startsWithLettersIgnoringASCIICase(header.checkedSpan16(), proxyPrefix)
            : HTTPHeaderCodeUnits.startsWithLettersIgnoringASCIICase(latin1Header, proxyPrefix)
        if isProxyHeader {
            _ = easyAppendProxyRequestHeader(WTF.makeUTF8CString(header))
            return
        }
        _ = easyAppendRequestHeader(WTF.makeUTF8CString(header))
    }

    // MARK: Method

    func enableHttp() {
        let settings = CurlContextSettings.shared
        if url.curlProtocolIs("https") && (settings.isHttp2Enabled || settings.isHttp3Enabled) {
            // The appropriate HTTP version is selected based on ALPN, Alt-Svc, etc.
            setLong(CURLOPT_HTTP_VERSION, Int(CURL_HTTP_VERSION_NONE))
            setLong(CURLOPT_PIPEWAIT, 1)
        } else {
            setLong(CURLOPT_HTTP_VERSION, Int(CURL_HTTP_VERSION_1_1))
        }
    }

    func enableHttpGetRequest() {
        enableHttp()
        setLong(CURLOPT_HTTPGET, 1)
    }

    func enableHttpHeadRequest() {
        enableHttp()
        setLong(CURLOPT_NOBODY, 1)
    }

    func enableHttpPostRequest(_ size: Int64) {
        enableHttp()
        setLong(CURLOPT_POST, 1)
        _ = easySetOffset(CURLOPT_POSTFIELDSIZE_LARGE, size)
    }

    func enableHttpPutRequest(_ size: Int64) {
        enableHttp()
        setLong(CURLOPT_UPLOAD, 1)
        _ = easySetOffset(CURLOPT_INFILESIZE_LARGE, size)
    }

    func setHttpCustomRequest(_ method: WTF.String) {
        enableHttp()
        _ = easySetString(CURLOPT_CUSTOMREQUEST, method.ascii())
    }

    func enableReadCallback() {
        _ = easySetReadCallback()
    }

    // The header and write callbacks, which the request sets after its method, as the C++ CurlRequest did.
    func enableTransferCallbacks() {
        _ = easySetTransferCallbacks()
    }

    func enableDebugCallback() {
        _ = easySetDebugCallback()
    }

    // MARK: Options

    func enableAcceptEncoding() {
        // enable all supported built-in compressions (gzip and deflate) through Accept-Encoding:
        _ = easySetEmptyString(CURLOPT_ACCEPT_ENCODING)
    }

    func enableAllowedProtocols() {
        _ = easySetAllowedProtocols()
    }

    func enableAltSvc() {
        let settings = CurlContextSettings.shared
        guard settings.isAltSvcEnabled else {
            return
        }
        let file = WebCore.curlContextAlternativeServicesStorageFile()
        guard !file.isEmpty() else {
            return
        }

        var altSvcCtrl = Int(CURLALTSVC_H1)
        altSvcCtrl |= settings.isHttp2Enabled ? Int(CURLALTSVC_H2) : 0
        altSvcCtrl |= settings.isHttp3Enabled ? Int(CURLALTSVC_H3) : 0

        _ = easySetString(CURLOPT_ALTSVC, WTF.makeUTF8CString(file))
        setLong(CURLOPT_ALTSVC_CTRL, altSvcCtrl)
    }

    func setHttpAuthUserPass(_ user: WTF.String, _ password: WTF.String, _ authType: Int) {
        _ = easySetString(CURLOPT_USERNAME, WTF.makeUTF8CString(user))
        _ = easySetString(CURLOPT_PASSWORD, WTF.makeUTF8CString(password))
        setLong(CURLOPT_HTTPAUTH, authType)
    }

    func setCACertPath(_ path: WTF.UTF8CString) {
        if !WebCore.curlIsNull(path) {
            _ = easySetString(CURLOPT_CAINFO, path)
        }
    }

    func setSslVerifyPeer(_ verifyPeer: VerifyPeer) {
        setLong(CURLOPT_SSL_VERIFYPEER, verifyPeer.rawValue)
    }

    func setSslVerifyHost(_ verifyHost: VerifyHost) {
        setLong(CURLOPT_SSL_VERIFYHOST, verifyHost.rawValue)
    }

    func enableProxyIfExists() {
        let proxy = WebCore.curlContextProxySettings()
        switch proxy.mode() {
        case .Default:
            // For the proxy set by environment variable
            if !proxy.user().isEmpty() {
                _ = easySetString(CURLOPT_PROXYUSERNAME, WTF.makeUTF8CString(proxy.user()))
            }
            if !proxy.password().isEmpty() {
                _ = easySetString(CURLOPT_PROXYPASSWORD, WTF.makeUTF8CString(proxy.password()))
            }
            setLong(CURLOPT_PROXYAUTH, Int(proxy.authMethod()))
        case .NoProxy:
            // Disable the use of a proxy, even if there is an environment variable set for it.
            _ = easySetEmptyString(CURLOPT_PROXY)
        case .Custom:
            _ = easySetString(CURLOPT_PROXY, WTF.makeUTF8CString(proxy.urlCopy()))
            _ = easySetString(CURLOPT_NOPROXY, WTF.makeUTF8CString(proxy.ignoreHostsCopy()))
            setLong(CURLOPT_PROXYAUTH, Int(proxy.authMethod()))
        @unknown default:
            break
        }
    }

    // MARK: Timeouts

    // The seconds, as the C++ gave them to curl: a negative time is 0, and the double is converted to unsigned, which
    // for a time past UInt32.max is undefined in C++; here it is UInt32.max.
    private static func safeTimeValue(_ time: Double) -> Int {
        let clamped = time >= 0 ? time : 0
        guard clamped < 4294967296.0 else {
            return Int(UInt32.max)
        }
        return Int(UInt32(clamped))
    }

    func setDnsCacheTimeout(_ timeout: WTF.Seconds) {
        setLong(CURLOPT_DNS_CACHE_TIMEOUT, Self.safeTimeValue(timeout.seconds()))
    }

    func setConnectTimeout(_ timeout: WTF.Seconds) {
        setLong(CURLOPT_CONNECTTIMEOUT, Self.safeTimeValue(timeout.seconds()))
    }

    func setTimeout(_ timeout: WTF.Seconds) {
        // Originally CURLOPT_TIMEOUT_MS was used here, but that is not the
        // idle timeout, but entire duration time limit. It's not safe to specify
        // such a time limit for communications, such as downloading.
        // CURLOPT_LOW_SPEED_LIMIT is used instead. It enables the speed watcher
        // and if the speed is below specified limit and last for specified duration,
        // it invokes timeout error.
        setLong(CURLOPT_LOW_SPEED_LIMIT, 1)
        setLong(CURLOPT_LOW_SPEED_TIME, Self.safeTimeValue(timeout.seconds()))
    }

    #if DEBUG
    private func enableVerboseIfUsed() {
        if CurlContextSettings.shared.isVerbose {
            setLong(CURLOPT_VERBOSE, 1)
        }
    }

    private func enableStdErrIfUsed() {
        if let logFile = WebCore.curlContextLogFile() {
            // Safe: this handle's own, on its owner's thread (Easy handle, below); curl only writes to the file.
            _ = unsafe WebCore.curlEasySetStandardError(identifier, logFile)
        }
    }
    #endif

    // MARK: Status

    func proxyUrl() -> WTF.String? {
        let proxy = WebCore.curlContextProxySettings()
        if proxy.mode() == .Default {
            return nil
        }
        return proxy.urlCopy()
    }

    // curl reads a long, which is 32 bits on Windows: the value is truncated to it, as the C++'s conversion did.
    private func setLong(_ option: CURLoption, _ value: Int) {
        // Safe: this handle's own, on its owner's thread (Easy handle, below).
        _ = unsafe WebCore.curlEasySetLong(identifier, option, CLong(truncatingIfNeeded: value))
    }

    private func long(_ info: CURLINFO) -> Int? {
        var value: CLong = 0
        guard easyGetLong(info, &value) == CURLE_OK else {
            return nil
        }
        return Int(value)
    }

    func responseCode() -> Int? {
        long(CURLINFO_RESPONSE_CODE)
    }

    func httpConnectCode() -> Int? {
        long(CURLINFO_HTTP_CONNECTCODE)
    }

    func httpAuthAvail() -> Int? {
        let allowedAuthMethods = Int(WebCore.curlAuthDigest() | WebCore.curlAuthBasic())
        return long(CURLINFO_HTTPAUTH_AVAIL).map { $0 & allowedAuthMethods }
    }

    func proxyAuthAvail() -> Int? {
        let allowedAuthMethods = Int(WebCore.curlAuthDigest() | WebCore.curlAuthBasic())
        return long(CURLINFO_PROXYAUTH_AVAIL).map { $0 & allowedAuthMethods }
    }

    func httpVersion() -> Int? {
        long(CURLINFO_HTTP_VERSION)
    }

    func sslVerifyResult() -> Int? {
        // curl's verify result, nil where curl gives none (CurlHandle::getSSLVerifyResult).
        long(CURLINFO_SSL_VERIFYRESULT)
    }

    func networkLoadMetrics(_ startTime: WTF.MonotonicTime) -> WebCore.NetworkLoadMetrics? {
        var nameLookup = 0.0
        var connect = 0.0
        var appConnect = 0.0
        var startTransfer = 0.0
        var version: CLong = 0
        var responseBodySize: Int64 = 0

        guard easyGetDouble(CURLINFO_NAMELOOKUP_TIME, &nameLookup) == CURLE_OK,
            easyGetDouble(CURLINFO_CONNECT_TIME, &connect) == CURLE_OK,
            easyGetDouble(CURLINFO_APPCONNECT_TIME, &appConnect) == CURLE_OK,
            easyGetDouble(CURLINFO_STARTTRANSFER_TIME, &startTransfer) == CURLE_OK,
            easyGetLong(CURLINFO_HTTP_VERSION, &version) == CURLE_OK,
            easyGetOffset(CURLINFO_SIZE_DOWNLOAD_T, &responseBodySize) == CURLE_OK
        else {
            return nil
        }

        var networkLoadMetrics = WebCore.NetworkLoadMetrics()
        networkLoadMetrics.fetchStart = startTime
        networkLoadMetrics.domainLookupStart = startTime
        // startTime + Seconds(seconds), as MonotonicTime's operator+ adds them.
        let start = startTime.secondsSinceEpoch().value()
        networkLoadMetrics.domainLookupEnd = WTF.MonotonicTime.fromRawSeconds(start + nameLookup)
        networkLoadMetrics.connectStart = networkLoadMetrics.domainLookupEnd
        networkLoadMetrics.connectEnd = WTF.MonotonicTime.fromRawSeconds(start + connect)

        if appConnect > 0.0 {
            networkLoadMetrics.secureConnectionStart = networkLoadMetrics.connectEnd
            networkLoadMetrics.connectEnd = WTF.MonotonicTime.fromRawSeconds(start + appConnect)
        }

        networkLoadMetrics.requestStart = networkLoadMetrics.connectEnd
        networkLoadMetrics.responseStart = WTF.MonotonicTime.fromRawSeconds(start + startTransfer)

        switch Int(version) {
        case Int(CURL_HTTP_VERSION_1_0):
            networkLoadMetrics.protocol = curlWTFString(httpVersion10)
        case Int(CURL_HTTP_VERSION_1_1):
            networkLoadMetrics.protocol = curlWTFString(httpVersion11)
        case Int(CURL_HTTP_VERSION_2):
            networkLoadMetrics.protocol = curlWTFString(httpVersion2)
        case Int(CURL_HTTP_VERSION_3):
            networkLoadMetrics.protocol = curlWTFString(httpVersion3)
        default:
            break
        }

        networkLoadMetrics.responseBodyBytesReceived = UInt64(truncatingIfNeeded: responseBodySize)
        return networkLoadMetrics
    }

    mutating func addExtraNetworkLoadMetrics(_ networkLoadMetrics: inout WebCore.NetworkLoadMetrics) {
        var requestBodySize: Int64 = 0
        var responseHeaderSize: CLong = 0
        var ip = WTF.String()
        var port: CLong = 0

        guard easyGetOffset(CURLINFO_SIZE_UPLOAD_T, &requestBodySize) == CURLE_OK,
            easyGetLong(CURLINFO_HEADER_SIZE, &responseHeaderSize) == CURLE_OK,
            easyGetString(CURLINFO_PRIMARY_IP, &ip) == CURLE_OK,
            easyGetLong(CURLINFO_PRIMARY_PORT, &port) == CURLE_OK
        else {
            return
        }

        if tlsConnectionInfo == nil, let `protocol` = tlsVersion(), let cipher = tlsCipherName() {
            tlsConnectionInfo = TLSConnectionInfo(protocol: `protocol`, cipher: cipher)
        }

        WebCore.curlSetAdditionalNetworkLoadMetrics(
            &networkLoadMetrics,
            UInt64(truncatingIfNeeded: requestBodySize),
            UInt64(truncatingIfNeeded: responseHeaderSize),
            ip,
            port,
            tlsConnectionInfo?.protocol ?? WTF.String(),
            tlsConnectionInfo?.cipher ?? WTF.String()
        )
    }

    mutating func certificateInfo() -> WebCore.CertificateInfo? {
        if let cachedCertificateInfo {
            return cachedCertificateInfo
        }

        // The chain the verifier collected (CurlSSLVerifier.swift), which exists where this transfer made the connection.
        if CurlSSLVerifiers.shared.hasVerifier(identifier),
            let certificateInfo = CurlSSLVerifiers.shared.certificateInfo(identifier, verifyResult: sslVerifyResult())
        {
            cachedCertificateInfo = certificateInfo
            return certificateInfo
        }

        // If you use an existing HTTP/2 connection, SSLVerifier does not exist.
        if let certificateInfo = peerCertificateInfo() {
            cachedCertificateInfo = certificateInfo
            return certificateInfo
        }

        return nil
    }

    // MARK: Connection

    // The chain the peer of the connection sent, with the verification's result. Nil where there is no result or no
    // OpenSSL connection; a connection with no chain gives an empty one. curl's verify result is read only where there
    // is a connection, as CurlHandle::certificateInfo read it.
    private func peerCertificateInfo() -> WebCore.CertificateInfo? {
        // Safe: this handle's own, on its owner's thread (Easy handle, below).
        let peerChain = unsafe WebCore.openSSLPeerCertificateChain(identifier)
        guard let chain = Optional(fromCxx: peerChain), let verifyResult = sslVerifyResult() else {
            return nil
        }
        return WebCore.CertificateInfo(Int32(truncatingIfNeeded: verifyResult), consuming: chain)
    }

    private func tlsVersion() -> WTF.String? {
        // Safe: this handle's own, on its owner's thread (Easy handle, below).
        let version = unsafe WebCore.openSSLConnectionVersion(identifier)
        return version.isNull() ? nil : version
    }

    private func tlsCipherName() -> WTF.String? {
        // Safe: this handle's own, on its owner's thread (Easy handle, below).
        let name = unsafe WebCore.openSSLConnectionCipherName(identifier)
        return name.isNull() ? nil : name
    }

    // MARK: Easy handle

    // curl's easy handle, which C++ holds by this handle's identifier (curlEasyCreate). Each call is unsafe: an easy
    // handle is not thread-safe, and the identifier alone does not say who may use it. Here it is always this handle's
    // own identifier, and the handle is used only by its owner: it is ~Copyable and not Sendable, and its owner keeps it
    // in the scheduler actor's state, so every call is on the scheduler's thread.

    // Safe: called only by init?, with its transfer's identifier, which is minted once and never given twice
    // (CurlTransfers); curlEasyCreate refuses one a handle holds. Only this handle's deinit destroys the entry it makes.
    private static func easyCreate(_ identifier: WebCore.CurlTransferIdentifier) -> Bool {
        unsafe WebCore.curlEasyCreate(identifier)
    }

    // Safe: called only by deinit, with this handle's own identifier, whose entry its init made.
    private static func easyDestroy(_ identifier: WebCore.CurlTransferIdentifier) {
        unsafe WebCore.curlEasyDestroy(identifier)
    }

    // Safe: this handle's own, on its owner's thread.
    private func easyPerform() -> CURLcode {
        unsafe WebCore.curlEasyPerform(identifier)
    }

    // Safe: this handle's own, on its owner's thread.
    private func easyPause(_ bitmask: Int32) -> CURLcode {
        unsafe WebCore.curlEasyPause(identifier, bitmask)
    }

    // Safe: this handle's own, on its owner's thread.
    private func easySetShareHandle() -> CURLcode {
        unsafe WebCore.curlEasySetShareHandle(identifier)
    }

    // Safe: this handle's own, on its owner's thread; curl copies the string.
    private func easySetString(_ option: CURLoption, _ value: WTF.UTF8CString) -> CURLcode {
        unsafe WebCore.curlEasySetString(identifier, option, value)
    }

    // Safe: this handle's own, on its owner's thread; curl copies the string.
    private func easySetString(_ option: CURLoption, _ value: WTF.ASCIICString) -> CURLcode {
        unsafe WebCore.curlEasySetString(identifier, option, value)
    }

    // Safe: this handle's own, on its owner's thread.
    private func easySetEmptyString(_ option: CURLoption) -> CURLcode {
        unsafe WebCore.curlEasySetEmptyString(identifier, option)
    }

    // Safe: this handle's own, on its owner's thread.
    private func easySetNullString(_ option: CURLoption) -> CURLcode {
        unsafe WebCore.curlEasySetNullString(identifier, option)
    }

    // Safe: this handle's own, on its owner's thread.
    private func easySetAllowedProtocols() -> CURLcode {
        unsafe WebCore.curlEasySetAllowedProtocols(identifier)
    }

    // Safe: this handle's own, on its owner's thread.
    private func easySetOffset(_ option: CURLoption, _ value: Int64) -> CURLcode {
        unsafe WebCore.curlEasySetOffset(identifier, option, value)
    }

    #if !os(Windows)
    // Safe: this handle's own, on its owner's thread; curl copies the bytes before the call returns.
    private func easySetCACertBlob(_ bytes: Span<UInt8>) -> CURLcode {
        unsafe WebCore.curlEasySetCACertBlob(identifier, bytes)
    }
    #endif

    // Safe: this handle's own, on its owner's thread; the list is the handle's.
    private func easyAppendRequestHeader(_ header: WTF.UTF8CString) -> CURLcode {
        unsafe WebCore.curlEasyAppendRequestHeader(identifier, header)
    }

    // Safe: this handle's own, on its owner's thread; the list is the handle's.
    private func easyAppendProxyRequestHeader(_ header: WTF.UTF8CString) -> CURLcode {
        unsafe WebCore.curlEasyAppendProxyRequestHeader(identifier, header)
    }

    // Safe: this handle's own, on its owner's thread; the list is the handle's.
    private func easySetResolve(_ alias: WTF.UTF8CString) -> CURLcode {
        unsafe WebCore.curlEasySetResolve(identifier, alias)
    }

    // Safe: this handle's own, on its owner's thread.
    private func easySetTransferCallbacks() -> Bool {
        unsafe WebCore.curlEasySetTransferCallbacks(identifier)
    }

    // Safe: this handle's own, on its owner's thread.
    private func easySetReadCallback() -> Bool {
        unsafe WebCore.curlEasySetReadCallback(identifier)
    }

    // Safe: this handle's own, on its owner's thread.
    private func easySetDebugCallback() -> Bool {
        unsafe WebCore.curlEasySetDebugCallback(identifier)
    }

    // Safe: this handle's own, on its owner's thread.
    private func easySetSSLContextCallback() -> Bool {
        unsafe WebCore.curlEasySetSSLContextCallback(identifier)
    }

    // Safe: this handle's own, on its owner's thread.
    private func easyGetLong(_ info: CURLINFO, _ value: inout CLong) -> CURLcode {
        unsafe WebCore.curlEasyGetLong(identifier, info, &value)
    }

    // Safe: this handle's own, on its owner's thread.
    private func easyGetOffset(_ info: CURLINFO, _ value: inout Int64) -> CURLcode {
        unsafe WebCore.curlEasyGetOffset(identifier, info, &value)
    }

    // Safe: this handle's own, on its owner's thread.
    private func easyGetDouble(_ info: CURLINFO, _ value: inout Double) -> CURLcode {
        unsafe WebCore.curlEasyGetDouble(identifier, info, &value)
    }

    // Safe: this handle's own, on its owner's thread; the string is copied out.
    private func easyGetString(_ info: CURLINFO, _ value: inout WTF.String) -> CURLcode {
        unsafe WebCore.curlEasyGetString(identifier, info, &value)
    }
}

// The handle stays on its owner's thread: its easy handle is not thread-safe (Easy handle, above).
@available(*, unavailable)
extension CurlTransferHandle: Sendable {}
