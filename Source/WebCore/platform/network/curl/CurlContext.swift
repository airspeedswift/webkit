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

internal import WebCore_Private.CurlContext
internal import WebCore_Private.CurlSwiftBoundary
internal import wtf.Core.FileSystem

#if os(Windows)
import ucrt
#endif

// Values taken from http://www.browserscope.org/ following
// the rule "Do What Every Other Modern Browser Is Doing".
let curlDefaultMaxConnects = -1 // -1 : Does not set CURLMOPT_MAXCONNECTS
let curlDefaultMaxTotalConnections = 17
let curlDefaultMaxHostConnections = 6

// What the back end reads once from the environment and from libcurl's features. CurlContext keeps the settings the
// network process changes (the proxy, the Alt-Svc file, TLS).
final class CurlContextSettings: Sendable {
    static let shared = CurlContextSettings()

    let dnsCacheTimeout: WTF.Seconds
    let connectTimeout: WTF.Seconds
    let defaultTimeoutInterval = WTF.Seconds(60.0)
    let maxConnects: Int
    let maxTotalConnections: Int
    let maxHostConnections: Int

    let isAltSvcEnabled: Bool
    let isHttp2Enabled: Bool
    let isHttp3Enabled: Bool

    let isVerbose: Bool
    let logFile: Swift.String?

    private init() {
        // Every easy handle shares this handle; making it first gives curl's global initialization its order.
        WebCore.curlInitializeShareHandle()

        let environment = EnvironmentVariableReader()
        dnsCacheTimeout =
            environment.readUnsigned("WEBKIT_CURL_DNS_CACHE_TIMEOUT").map { WTF.Seconds(Double($0)) } ?? WTF.Seconds.fromMinutes(5)
        connectTimeout = environment.readUnsigned("WEBKIT_CURL_CONNECT_TIMEOUT").map { WTF.Seconds(Double($0)) } ?? WTF.Seconds(30.0)
        maxConnects = environment.readSigned("WEBKIT_CURL_MAXCONNECTS").map { Int($0) } ?? curlDefaultMaxConnects
        maxTotalConnections = environment.readSigned("WEBKIT_CURL_MAX_TOTAL_CONNECTIONS").map { Int($0) } ?? curlDefaultMaxTotalConnections
        maxHostConnections = environment.readSigned("WEBKIT_CURL_MAX_HOST_CONNECTIONS").map { Int($0) } ?? curlDefaultMaxHostConnections

        let features = WebCore.curlFeatures()
        precondition(features.largeFile)
        isAltSvcEnabled = features.altSvc
        isHttp2Enabled = features.http2
        // HTTP/3 backend is supported in cURL since 8.5.0
        isHttp3Enabled = features.http3 && features.altSvc

        #if DEBUG
        isVerbose = environment.read("DEBUG_CURL") != nil
        logFile = environment.read("CURL_LOG_FILE")
        #else
        isVerbose = false
        logFile = nil
        #endif
    }
}

// The environment variables the back end reads, with sscanf's "%d" and "%u" rules: leading white space, an optional
// sign, then decimal digits up to the first other character.
private struct EnvironmentVariableReader {
    fileprivate func read(_ name: Swift.String) -> Swift.String? {
        // getenv's string is the environment's, valid until the environment changes, which nothing in the network
        // process does after it starts; it is copied out here.
        guard let value = unsafe getenv(name) else {
            return nil
        }
        return unsafe Swift.String(cString: value) // Copied while the environment still holds it.
    }

    func readSigned(_ name: Swift.String) -> Int32? {
        read(name).flatMap { parse($0) }
            .map { value in
                // strtol's range, then int's: a value past LONG_MAX or LONG_MIN is clamped, as Windows' sscanf does.
                Int32(truncatingIfNeeded: min(max(value, Int64(Int32.min)), Int64(Int32.max)))
            }
    }

    func readUnsigned(_ name: Swift.String) -> UInt32? {
        read(name).flatMap { parse($0) }
            .map { value in
                // strtoul's: a negative value is negated as unsigned, and one past ULONG_MAX is ULONG_MAX.
                value > Int64(UInt32.max) ? UInt32.max : UInt32(truncatingIfNeeded: value)
            }
    }

    // The value, saturated to Int64's range, or nil when no digit follows the sign.
    private func parse(_ string: Swift.String) -> Int64? {
        var bytes = string.utf8[...]
        while let first = bytes.first, first == 0x20 || (0x09...0x0D).contains(first) {
            bytes = bytes.dropFirst()
        }
        var isNegative = false
        if let first = bytes.first, first == UInt8(ascii: "+") || first == UInt8(ascii: "-") {
            isNegative = first == UInt8(ascii: "-")
            bytes = bytes.dropFirst()
        }
        let digits = bytes.prefix { (UInt8(ascii: "0")...UInt8(ascii: "9")).contains($0) }
        guard !digits.isEmpty else {
            return nil
        }
        var value: Int64 = 0
        for digit in digits {
            let (product, overflow) = value.multipliedReportingOverflow(by: 10)
            let (sum, overflowSum) = product.addingReportingOverflow(Int64(digit - UInt8(ascii: "0")))
            guard !overflow, !overflowSum else {
                return isNegative ? Int64.min : Int64.max
            }
            value = sum
        }
        return isNegative ? -value : value
    }
}

// A WebSocket stream's connect-only easy handle, set up as a transfer's is (CurlTransferHandle). Its stream
// (CurlStreamImpl, CurlStream.swift) makes, uses and drops it on the stream thread, the only thread that uses it. The
// easy handle is held by this handle's identifier (curlEasyCreate) until this goes; the transfer table gives the
// identifier, never twice, and curlEasyCreate refuses one a handle holds, so every by-identifier call below is on this
// handle's own.
final class CurlStreamHandle {
    let identifier: WebCore.CurlTransferIdentifier

    // Connects only, over HTTP/1.1, to the URL, with TLS for https and, where asked, the localhost alias; nil where curl
    // cannot make a handle.
    init?(url: WTF.URL, disableServerTrustEvaluation: Bool, enableLocalhostAlias: Bool) {
        let identifier = CurlTransfers.shared.nextIdentifier()
        guard Self.easyCreate(identifier) else {
            return nil
        }
        self.identifier = identifier
        setUpDefaults()
        setURL(url, enableLocalhostAlias: enableLocalhostAlias)
        if disableServerTrustEvaluation {
            self.disableServerTrustEvaluation()
        }
        setLong(CURLOPT_CONNECT_ONLY, 1)
        setLong(CURLOPT_HTTP_VERSION, Int(CURL_HTTP_VERSION_1_1))
    }

    // The handle's verifier goes with it.
    deinit {
        CurlSSLVerifiers.shared.remove(identifier)
        Self.easyDestroy(identifier)
    }

    func perform() -> CURLcode {
        easyPerform()
    }

    // The verifier's chain, then the connection's peer chain; nil where neither gives one.
    func certificateInfo() -> WebCore.CertificateInfo? {
        let verifierInfo =
            CurlSSLVerifiers.shared.hasVerifier(identifier)
            ? CurlSSLVerifiers.shared.certificateInfo(identifier, verifyResult: sslVerifyResult()) : nil
        return verifierInfo ?? peerCertificateInfo()
    }

    // Its verify result is read only where there is a connection, as for a transfer (CurlTransferHandle).
    private func peerCertificateInfo() -> WebCore.CertificateInfo? {
        // Safe: the stream's own handle, on its thread (Easy handle, below); the chain is copied out.
        let peerChain = unsafe WebCore.openSSLPeerCertificateChain(identifier)
        guard let chain = Optional(fromCxx: peerChain), let verifyResult = sslVerifyResult() else {
            return nil
        }
        return WebCore.CertificateInfo(Int32(truncatingIfNeeded: verifyResult), consuming: chain)
    }

    private func sslVerifyResult() -> Int? {
        var verifyResult = CLong(0)
        return getLong(CURLINFO_SSL_VERIFYRESULT, &verifyResult) == CURLE_OK ? Int(verifyResult) : nil
    }

    // What every handle starts with.
    private func setUpDefaults() {
        let settings = CurlContextSettings.shared
        setLong(CURLOPT_NOSIGNAL, 1)
        _ = setNullString(CURLOPT_COOKIEFILE)
        _ = setShareHandle()
        // enable all supported built-in compressions (gzip and deflate) through Accept-Encoding:
        _ = setEmptyString(CURLOPT_ACCEPT_ENCODING)
        _ = setAllowedProtocols()
        enableAltSvc(settings)
        setLong(CURLOPT_DNS_CACHE_TIMEOUT, Self.safeTimeValue(settings.dnsCacheTimeout.seconds()))
        setLong(CURLOPT_CONNECTTIMEOUT, Self.safeTimeValue(settings.connectTimeout.seconds()))
        enableProxyIfExists()
        #if DEBUG
        if settings.isVerbose {
            setLong(CURLOPT_VERBOSE, 1)
        }
        enableStdErrIfUsed()
        #endif
    }

    private func setURL(_ url: WTF.URL, enableLocalhostAlias: Bool) {
        // Without the fragment, which curl would send, and for a local file without the query.
        _ = setString(CURLOPT_URL, WebCore.curlRequestURLString(url))
        if url.curlProtocolIs("https") {
            enableSSL()
        }

        if enableLocalhostAlias {
            let alias = WebCore.curlLocalhostAlias(url)
            if !WebCore.curlIsNull(alias) {
                _ = setResolve(alias)
            }
        }
    }

    private func disableServerTrustEvaluation() {
        setLong(CURLOPT_SSL_VERIFYPEER, 0)
        setLong(CURLOPT_SSL_VERIFYHOST, 0)
    }

    // FIXME: Make enableSSL through safeTimeValue private once a private type links under ThinLTO on Windows
    // ("Invalid weak external").

    // The context's TLS settings, copied: curl copies the strings before this returns.
    func enableSSL() {
        let settings = WebCore.curlContextSSLSettings()
        // VERIFYHOST 2 is the strict name check, 0 the loose one.
        setLong(CURLOPT_SSL_VERIFYPEER, settings.ignoreSSLErrors ? 0 : 1)
        setLong(CURLOPT_SSL_VERIFYHOST, settings.ignoreSSLErrors ? 0 : 2)

        _ = setString(CURLOPT_SSL_CIPHER_LIST, settings.cipherList)
        if !WebCore.curlIsNull(settings.ecCurves) {
            _ = setString(CURLOPT_SSL_EC_CURVES, settings.ecCurves)
        }

        _ = setSSLContextCallback()

        #if os(Windows)
        setLong(CURLOPT_SSL_OPTIONS, Int(CURLSSLOPT_NATIVE_CA))
        #else
        if !settings.caCertPath.isNull() {
            let path = WTF.makeUTF8CString(settings.caCertPath)
            if !WebCore.curlIsNull(path) {
                _ = setString(CURLOPT_CAINFO, path)
            }
        } else if let caCertData = settings.caCertData.value {
            _ = setCACertBlob(caCertData.span)
        }
        #endif
    }

    func enableAltSvc(_ settings: CurlContextSettings) {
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

        _ = setString(CURLOPT_ALTSVC, WTF.makeUTF8CString(file))
        setLong(CURLOPT_ALTSVC_CTRL, altSvcCtrl)
    }

    func enableProxyIfExists() {
        let proxy = WebCore.curlContextProxySettings()
        switch proxy.mode() {
        case .Default:
            // For the proxy set by environment variable
            if !proxy.user().isEmpty() {
                _ = setString(CURLOPT_PROXYUSERNAME, WTF.makeUTF8CString(proxy.user()))
            }
            if !proxy.password().isEmpty() {
                _ = setString(CURLOPT_PROXYPASSWORD, WTF.makeUTF8CString(proxy.password()))
            }
            setLong(CURLOPT_PROXYAUTH, Int(proxy.authMethod()))
        case .NoProxy:
            // Disable the use of a proxy, even if there is an environment variable set for it.
            _ = setEmptyString(CURLOPT_PROXY)
        case .Custom:
            _ = setString(CURLOPT_PROXY, WTF.makeUTF8CString(proxy.urlCopy()))
            _ = setString(CURLOPT_NOPROXY, WTF.makeUTF8CString(proxy.ignoreHostsCopy()))
            setLong(CURLOPT_PROXYAUTH, Int(proxy.authMethod()))
        @unknown default:
            break
        }
    }

    // The seconds, as the C++ gave them to curl: a negative time is 0, and one past UInt32.max is UInt32.max.
    static func safeTimeValue(_ time: Double) -> Int {
        let clamped = time >= 0 ? time : 0
        guard clamped < 4294967296.0 else {
            return Int(UInt32.max)
        }
        return Int(UInt32(clamped))
    }

    // MARK: Easy handle

    // Each member below calls the easy handle this handle's identifier names, on the stream thread (above).

    // Safe: a fresh identifier (above), on the stream thread.
    private static func easyCreate(_ identifier: WebCore.CurlTransferIdentifier) -> Bool {
        unsafe WebCore.curlEasyCreate(identifier)
    }

    // Safe: only the deinit destroys the entry the init made.
    private static func easyDestroy(_ identifier: WebCore.CurlTransferIdentifier) {
        unsafe WebCore.curlEasyDestroy(identifier)
    }

    // Safe: the stream's own handle, on its thread (above).
    private func easyPerform() -> CURLcode {
        unsafe WebCore.curlEasyPerform(identifier)
    }

    // Safe: the stream's own handle, on its thread (above).
    private func getLong(_ info: CURLINFO, _ value: inout CLong) -> CURLcode {
        unsafe WebCore.curlEasyGetLong(identifier, info, &value)
    }

    // curl reads a long, which is 32 bits on Windows: the value is truncated to it, as the C++'s conversion did.
    // Safe: the stream's own handle, on its thread (above).
    private func setLong(_ option: CURLoption, _ value: Int) {
        _ = unsafe WebCore.curlEasySetLong(identifier, option, CLong(truncatingIfNeeded: value))
    }

    // Safe: the stream's own handle, on its thread (above); curl copies the string.
    private func setString(_ option: CURLoption, _ value: WTF.UTF8CString) -> CURLcode {
        unsafe WebCore.curlEasySetString(identifier, option, value)
    }

    // Safe: the stream's own handle, on its thread (above); curl copies the string.
    private func setString(_ option: CURLoption, _ value: WTF.ASCIICString) -> CURLcode {
        unsafe WebCore.curlEasySetString(identifier, option, value)
    }

    // Safe: the stream's own handle, on its thread (above).
    private func setEmptyString(_ option: CURLoption) -> CURLcode {
        unsafe WebCore.curlEasySetEmptyString(identifier, option)
    }

    // Safe: the stream's own handle, on its thread (above).
    private func setNullString(_ option: CURLoption) -> CURLcode {
        unsafe WebCore.curlEasySetNullString(identifier, option)
    }

    // Safe: the stream's own handle, on its thread (above).
    private func setAllowedProtocols() -> CURLcode {
        unsafe WebCore.curlEasySetAllowedProtocols(identifier)
    }

    // Safe: the stream's own handle, on its thread (above).
    private func setShareHandle() -> CURLcode {
        unsafe WebCore.curlEasySetShareHandle(identifier)
    }

    // Safe: the stream's own handle, on its thread (above); the list is the handle's.
    private func setResolve(_ alias: WTF.UTF8CString) -> CURLcode {
        unsafe WebCore.curlEasySetResolve(identifier, alias)
    }

    // Safe: the stream's own handle, on its thread (above).
    private func setSSLContextCallback() -> Bool {
        unsafe WebCore.curlEasySetSSLContextCallback(identifier)
    }

    #if !os(Windows)
    // Safe: the stream's own handle, on its thread (above); curl copies the bytes before the call returns.
    private func setCACertBlob(_ bytes: Span<UInt8>) -> CURLcode {
        unsafe WebCore.curlEasySetCACertBlob(identifier, bytes)
    }
    #endif

    #if DEBUG
    private func enableStdErrIfUsed() {
        if let logFile = WebCore.curlContextLogFile() {
            // Safe: the stream's own handle, on its thread (above); curl only writes to the file, which the context
            // keeps open for the process's life.
            _ = unsafe WebCore.curlEasySetStandardError(identifier, logFile)
        }
    }
    #endif
}

// The handle stays on the stream thread: its easy handle is not thread-safe (Easy handle, above).
@available(*, unavailable)
extension CurlStreamHandle: Sendable {}

/// Deletes the Alt-Svc cache file the context names, if any.
///
/// `NetworkStorageSession::clearAlternativeServices` (NetworkStorageSessionCurl.swift) calls it.
public func curlContextDeleteAlternativeServicesStorageFile(_ file: consuming WTF.String) {
    if !file.isEmpty() {
        _ = WTF.FileSystemImpl.deleteFile(file)
    }
}
