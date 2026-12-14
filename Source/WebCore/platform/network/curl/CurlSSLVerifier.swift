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

import Synchronization
internal import WebCore_Private.CurlSwiftBoundary

// The certificate chains the transfers' TLS verifications collect, by transfer: CurlHandle::willSetupSslCtx gives a
// transfer a verifier once, OpenSSL's verify callback (OpenSSLSwiftBoundary.cpp) hands it each chain it builds, and the
// transfer's certificate information takes the last one. A callback for a transfer that has gone finds nothing.
final class CurlSSLVerifiers: Sendable {
    static let shared = CurlSSLVerifiers()

    // A transfer with a verifier, and the chain its last verification built (PEM blocks).
    private let chains = Mutex<[WebCore.CurlTransferIdentifier: [[UInt8]]]>([:])

    // True where the transfer had no verifier, so the caller installs one on the context.
    func setUp(_ identifier: WebCore.CurlTransferIdentifier) -> Bool {
        chains.withLock { chains in
            guard chains[identifier] == nil else {
                return false
            }
            chains[identifier] = []
            return true
        }
    }

    func didVerify(_ identifier: WebCore.CurlTransferIdentifier, chain: [[UInt8]]) {
        chains.withLock { chains in
            if chains[identifier] != nil {
                chains[identifier] = chain
            }
        }
    }

    // The collected chain with the verification's result, which takes the chain. Nil where the transfer has no
    // verifier, there is no result or the chain is empty.
    func certificateInfo(_ identifier: WebCore.CurlTransferIdentifier, verifyResult: Int?) -> WebCore.CertificateInfo? {
        guard let verifyResult else {
            return nil
        }
        let chain: [[UInt8]]? = chains.withLock { chains in
            guard let chain = chains[identifier], !chain.isEmpty else {
                return nil
            }
            chains[identifier] = []
            return chain
        }
        return chain.map { OpenSSLCertificates.makeCertificateInfo(verifyResult: verifyResult, chain: $0) }
    }

    // A transfer's certificate information reads curl's verify result only where this is true (CurlHandle::certificateInfo).
    func hasVerifier(_ identifier: WebCore.CurlTransferIdentifier) -> Bool {
        chains.withLock { $0[identifier] != nil }
    }

    func remove(_ identifier: WebCore.CurlTransferIdentifier) {
        _ = chains.withLock { $0.removeValue(forKey: identifier) }
    }

    // The transfers with a verifier, which every test ends with at 0.
    var count: Int { chains.withLock { $0.count } }
}

// OpenSSL's verify callback, on the curl thread, with the PEM blocks of the chain the verification built, copied.
@_expose(Cxx)
func curlSSLVerifierDidVerify(_ identifier: WebCore.CurlTransferIdentifier, _ chain: consuming WebCore.CertificateInfo.CertificateChain) {
    CurlSSLVerifiers.shared.didVerify(identifier, chain: OpenSSLCertificates.pemChain(chain))
}

// CURLOPT_SSL_CTX_FUNCTION, before OpenSSLSwiftBoundary.cpp installs the verifier: true where the transfer has none yet.
@_expose(Cxx)
func curlSSLVerifierWillSetUpContext(_ identifier: WebCore.CurlTransferIdentifier) -> Bool {
    CurlSSLVerifiers.shared.setUp(identifier)
}

// The tests' view of a verifier with no transfer: the certificate information it would give, false
// where it gives none, and the verifier removed.
@_expose(Cxx)
func curlSSLVerifierCertificateInfoForTesting(
    _ identifier: WebCore.CurlTransferIdentifier,
    _ verifyResult: Int,
    _ info: inout WebCore.CertificateInfo
) -> Bool {
    defer { CurlSSLVerifiers.shared.remove(identifier) }
    guard let result = CurlSSLVerifiers.shared.certificateInfo(identifier, verifyResult: verifyResult) else {
        return false
    }
    info = result
    return true
}

@_expose(Cxx)
func curlSSLVerifierCountForTesting() -> Int {
    CurlSSLVerifiers.shared.count
}
