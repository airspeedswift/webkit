// Copyright (C) 2015-2025 Apple Inc. All rights reserved.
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

#if WTF_PLATFORM_COCOA

import Foundation
import Network
import WebKit_Internal
import os

// MARK: Proxies

/// Whether the proxy can only carry TCP.
@_expose(Cxx)
func networkSessionCocoaIsProxyTypeTCPOnly(_ proxyConfig: nw_proxy_config_t) -> Bool {
    switch nw_proxy_config_get_type(proxyConfig) {
    case nw_proxy_type_http,
        nw_proxy_type_https,
        nw_proxy_type_socksv4,
        nw_proxy_type_socksv5,
        nw_proxy_type_shoes,
        nw_proxy_type_http_connect,
        nw_proxy_type_https_transparent,
        nw_proxy_type_http_connect_over_tls:
        return true
    default:
        return false
    }
}

// The keys are the values of kCFStreamPropertyHTTPProxyHost/Port and kCFStreamPropertyHTTPSProxyHost/Port, which are
// deprecated. The literals are the constants' values.
private func proxyDictionary(httpProxy: WTF.URL, httpsProxy: WTF.URL) -> [AnyHashable: Any]? {
    if !httpProxy.isValid() && !httpsProxy.isValid() {
        return nil
    }

    var dictionary: [AnyHashable: Any] = [:]
    if httpProxy.isValid() {
        dictionary["HTTPProxy"] = httpProxy.host().toString().description
        if let port = Optional(fromCxx: httpProxy.port()) {
            dictionary["HTTPPort"] = Int(port)
        }
    }
    if httpsProxy.isValid() {
        dictionary["HTTPSProxy"] = httpsProxy.host().toString().description
        if let port = Optional(fromCxx: httpsProxy.port()) {
            dictionary["HTTPSPort"] = Int(port)
        }
    }
    return dictionary
}

// MARK: Configuration

private func configuration(for sessionID: PAL.SessionID, isFullWebBrowser: Bool) -> URLSessionConfiguration {
    var loggingPrivacyLevel = nw_context_privacy_level_sensitive

    let configuration: URLSessionConfiguration
    if sessionID.isEphemeral() {
        configuration = .ephemeral
        if isFullWebBrowser {
            loggingPrivacyLevel = nw_context_privacy_level_silent
        }
    } else {
        configuration = .default
    }

    #if WTF_PLATFORM_MAC
    let preventCFNetworkClientCertificateLookup =
        WTF.linkedOnOrAfterSDKWithBehavior(WTF.SDKAlignedBehavior.NoClientCertificateLookup) || sessionID.isEphemeral()
    #else
    let preventCFNetworkClientCertificateLookup = true
    #endif
    configuration._shouldSkipPreferredClientCertificateLookup = preventCFNetworkClientCertificateLookup

    if configuration.responds(to: Selector(("set_loggingPrivacyLevel:"))) {
        configuration._loggingPrivacyLevel = loggingPrivacyLevel
        networkSessionLog.log(
            "Setting logging level for \(sessionID.isEphemeral() ? "Ephemeral" : "Regular", privacy: .public) session \(sessionID.toUInt64(), privacy: .public) to \(loggingPrivacyLevel == nw_context_privacy_level_silent ? "silent" : "sensitive", privacy: .public)"
        )
    }

    if WebCore.ResourceRequest.resourcePrioritiesEnabled() {
        configuration._connectionCacheNumPriorityLevels = Int(WebCore.resourceLoadPriorityCount)
        configuration._connectionCacheMinimumFastLanePriority = Int(
            WebCore.toPlatformRequestPriority(WebCore.ResourceLoadPriority.Medium)
        )
        configuration._connectionCacheNumFastLanes = 1
    }

    #if ENABLE_NETWORK_ISSUE_REPORTING
    if configuration.responds(to: Selector(("set_skipsStackTraceCapture:"))) {
        configuration._skipsStackTraceCapture = true
    }
    #endif

    return configuration
}

/// The configuration of a network session's URL sessions, from its creation parameters, without what C++ must set:
/// its cookie storage and its custom protocol classes.
///
/// The caller has consumed the sandbox extensions of the HSTS and alternative services directories.
@_expose(Cxx)
func networkSessionCocoaMakeConfiguration(
    _ networkSession: WebKit.NetworkSessionCocoa,
    _ isFullWebBrowser: Bool,
    _ usesPersistentHSTSStorage: Bool,
    _ hstsStorageDirectory: NSString,
    _ allowsHSTSWithUntrustedRootCertificate: Bool,
    _ allowsCellularAccess: Bool,
    _ alternativeServiceDirectory: NSString,
    _ requiresSecureHTTPSProxyConnection: Bool,
    _ proxyConfiguration: NSDictionary?,
    _ httpProxy: WTF.URL,
    _ httpsProxy: WTF.URL,
    _ suppressesConnectionTerminationOnSystemChange: Bool,
    _ sourceApplicationAuditData: NSData?,
    _ sourceApplicationBundleIdentifier: NSString,
    _ sourceApplicationSecondaryIdentifier: NSString,
    _ dataConnectionServiceType: NSString
) -> URLSessionConfiguration {
    let sessionID = networkSession.sessionID()
    let configuration = configuration(for: sessionID, isFullWebBrowser: isFullWebBrowser)

    if usesPersistentHSTSStorage {
        let url = URL(fileURLWithPath: hstsStorageDirectory as Swift.String, isDirectory: true)
        configuration._hstsStorage = _NSHSTSStorage(persistentStoreWith: url)
    }

    // FIXME: rdar://152673570 Stop using `_usesNWLoader` as it is deprecated
    configuration._usesNWLoader = WTF.linkedOnOrAfterSDKWithBehavior(WTF.SDKAlignedBehavior.UseCFNetworkNetworkLoader)

    if allowsHSTSWithUntrustedRootCertificate
        && configuration.responds(to: Selector(("_allowsHSTSWithUntrustedRootCertificate")))
    {
        configuration._allowsHSTSWithUntrustedRootCertificate = true
    }

    #if HAVE_APP_SSO || WTF_PLATFORM_MACCATALYST
    configuration._preventsAppSSO = true
    #endif

    // Without this, CFNetwork would sometimes add a Content-Type header to our requests (rdar://problem/34748470).
    configuration._suppressedAutoAddedHTTPHeaders = ["Content-Type"] as Set<AnyHashable>

    if !allowsCellularAccess {
        configuration.allowsCellularAccess = false
    }

    // The WebKit network cache was already queried.
    configuration.urlCache = nil

    if let sourceApplicationAuditData {
        configuration._sourceApplicationAuditTokenData = sourceApplicationAuditData as Data
    }

    if sourceApplicationBundleIdentifier.length > 0 {
        configuration._sourceApplicationBundleIdentifier = sourceApplicationBundleIdentifier as Swift.String
        configuration._sourceApplicationAuditTokenData = nil
    }

    if sourceApplicationSecondaryIdentifier.length > 0 {
        configuration._sourceApplicationSecondaryIdentifier = sourceApplicationSecondaryIdentifier as Swift.String
    }

    #if HAVE_ALTERNATIVE_SERVICE
    if alternativeServiceDirectory.length > 0 {
        let alternativeServicePath = URL(fileURLWithPath: alternativeServiceDirectory as Swift.String, isDirectory: true)
        let sqlitePath = alternativeServicePath.appendingPathComponent("AlternativeService.sqlite", isDirectory: false)
        let alternativeServicesStorage = _NSHTTPAlternativeServicesStorage(persistentStoreWith: sqlitePath)
        configuration._alternativeServicesStorage = alternativeServicesStorage
        if let alternativeServicesStorage, alternativeServicesStorage.responds(to: Selector(("setCanSuspendLocked:"))) {
            alternativeServicesStorage.canSuspendLocked = true
        }
    }
    #endif

    configuration._preventsSystemHTTPProxyAuthentication = networkSession.preventsSystemHTTPProxyAuthentication()
    configuration._requiresSecureHTTPSProxyConnection = requiresSecureHTTPSProxyConnection
    configuration.connectionProxyDictionary =
        proxyConfiguration as? [AnyHashable: Any] ?? proxyDictionary(httpProxy: httpProxy, httpsProxy: httpsProxy)

    #if WTF_PLATFORM_IOS_FAMILY
    if dataConnectionServiceType.length > 0 {
        configuration._ctDataConnectionServiceType = dataConnectionServiceType as Swift.String
    }
    #endif

    configuration._timingDataOptions = .enableW3CNavigationTiming

    // FIXME: Replace @"kCFStreamPropertyAutoErrorOnSystemChange" with a constant from the SDK once rdar://problem/40650244 is in a build.
    if suppressesConnectionTerminationOnSystemChange {
        configuration._socketStreamProperties = ["kCFStreamPropertyAutoErrorOnSystemChange": false]
    }

    #if WTF_PLATFORM_WATCHOS
    configuration._companionProxyPreference = .preferDirectToCloud
    #endif

    #if ENABLE_TLS_1_2_DEFAULT_MINIMUM
    // .TLSv10 is deprecated; the raw value is SecProtocolTypes.h's, pinned in NetworkSessionCocoa.mm.
    let minimum: tls_protocol_version_t? =
        networkSession.isLegacyTLSAllowed() ? tls_protocol_version_t(rawValue: 0x0301) : .TLSv12
    if let minimum {
        configuration.tlsMinimumSupportedProtocolVersion = minimum
    }
    #endif

    return configuration
}

#endif
