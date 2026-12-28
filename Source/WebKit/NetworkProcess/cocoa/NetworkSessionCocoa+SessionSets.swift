// Copyright (C) 2014-2025 Apple Inc. All rights reserved.
// Copyright (C) 2015 Apple Inc. All rights reserved.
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
import WebKit_Internal

private func securityOrigin(of space: URLProtectionSpace) -> WebCore.SecurityOriginData {
    WebCore.SecurityOriginData(
        space.protocol.map { WTF.String($0) } ?? WTF.String(),
        WTF.String(space.host),
        .init(UInt16(truncatingIfNeeded: space.port))
    )
}

/// A security origin a Swift `Set` can hold.
///
/// It is equal by `SecurityOriginData`'s `==` and hashed by `SecurityOriginDataHash`.
private struct HashableSecurityOrigin: Hashable {
    let origin: WebCore.SecurityOriginData

    init(_ origin: WebCore.SecurityOriginData) {
        self.origin = origin
    }

    static func == (a: Self, b: Self) -> Bool {
        a.origin == b.origin
    }

    func hash(into hasher: inout Swift.Hasher) {
        hasher.combine(WebCore.SecurityOriginDataHash.hash(origin))
    }
}

/// Whether the session has no proxy configurations.
private func proxyConfigurationsAreEmpty(_ session: WebKit.NetworkSessionCocoa) -> Bool {
    #if compiler(>=6.2) && hasFeature(ImportUnsafeCxxMethodsAsAlwaysUnsafe)
    unsafe session.proxyConfigs().pointee.isEmpty() // read while the caller holds the session
    #else
    unsafe session.__proxyConfigsUnsafe().pointee.isEmpty() // read while the caller holds the session
    #endif
}

extension WebKit.NetworkSessionCocoa {
    // MARK: Capabilities

    @cxx
    @implementation
    override func hasCompressionDictionarySupport() -> Bool {
        WebKit.defaultCompressionDictionaryEnabled()
    }

    @cxx
    @implementation
    override func canPrefetchDNS() -> Bool {
        proxyConfigurationsAreEmpty(self)
    }

    // MARK: Proxies

    @cxx
    @implementation
    override func clearProxyConfigData() {
        setProxyConfigData(.init())
    }

    // MARK: Credentials

    @cxx
    @implementation
    override func removeCredentialsForOrigins(_ origins: WebKit.SecurityOriginDataVector) {
        guard let credentialStorage = nsCredentialStorage else {
            return
        }

        var originsToRemove = Set<HashableSecurityOrigin>()
        for index in 0..<origins.size() {
            let origin = origins[index]
            if !origin.isNull() && !origin.isOpaque() {
                originsToRemove.insert(HashableSecurityOrigin(origin))
            }
        }

        let shouldHandleSessionCredentialsOnly = credentialStorage === URLCredentialStorage.shared
        for (space, credentials) in credentialStorage.allCredentials {
            for credential in credentials.values {
                if shouldHandleSessionCredentialsOnly && credential.persistence != .forSession {
                    continue
                }
                if originsToRemove.contains(HashableSecurityOrigin(securityOrigin(of: space))) {
                    credentialStorage.remove(credential, for: space)
                }
            }
        }
    }

    @cxx
    @implementation
    override func clearCredentials(_ modifiedSince: WTF.WallTime) {
        guard let credentialStorage = nsCredentialStorage else {
            return
        }

        let useSharedCredentialStorage = credentialStorage === URLCredentialStorage.shared
        let shouldHandleSessionCredentialsOnly = useSharedCredentialStorage || modifiedSince.secondsSinceEpoch().value() > 0.0
        for (space, credentials) in credentialStorage.allCredentials {
            for credential in credentials.values {
                if shouldHandleSessionCredentialsOnly && credential.persistence != .forSession {
                    continue
                }
                credentialStorage.remove(credential, for: space)
            }
        }
    }
}

// FIXME: Swift cannot implement a C++ member that returns a HashSet; remove this and its caller's copy when it can.
@_expose(Cxx)
func networkSessionCocoaOriginsWithCredentials(_ networkSession: WebKit.NetworkSessionCocoa) -> WebKit.SecurityOriginDataVector {
    var origins = WebKit.SecurityOriginDataVector()
    guard let credentialStorage = networkSession.nsCredentialStorage else {
        return origins
    }

    let shouldHandleSessionCredentialsOnly = credentialStorage === URLCredentialStorage.shared
    for (space, credentials) in credentialStorage.allCredentials
    where credentials.values.contains(where: { !shouldHandleSessionCredentialsOnly || $0.persistence == .forSession }) {
        origins.append(consuming: securityOrigin(of: space))
    }
    return origins
}

// FIXME: Swift cannot implement a C++ member that returns a HashSet: NetworkProcess::hostNamesWithHSTSCache copies this.
@_expose(Cxx)
func networkSessionCocoaHostNamesWithHSTSCache(_ networkSession: WebKit.NetworkSessionCocoa) -> WebKit.StringVector {
    var hostNames = WebKit.StringVector()
    for host in networkSession.hstsStorage?.nonPreloadedHosts() ?? [] {
        hostNames.append(consuming: WTF.String(host))
    }
    return hostNames
}

#endif
