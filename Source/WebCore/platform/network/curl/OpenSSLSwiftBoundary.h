/*
 * Copyright (C) 2026 Apple Inc. All rights reserved.
 *
 * Redistribution and use in source and binary forms, with or without
 * modification, are permitted provided that the following conditions
 * are met:
 * 1. Redistributions of source code must retain the above copyright
 *    notice, this list of conditions and the following disclaimer.
 * 2. Redistributions in binary form must reproduce the above copyright
 *    notice, this list of conditions and the following disclaimer in the
 *    documentation and/or other materials provided with the distribution.
 *
 * THIS SOFTWARE IS PROVIDED BY APPLE INC. AND ITS CONTRIBUTORS ``AS IS''
 * AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO,
 * THE IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR
 * PURPOSE ARE DISCLAIMED. IN NO EVENT SHALL APPLE INC. OR ITS CONTRIBUTORS
 * BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR
 * CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF
 * SUBSTITUTE GOODS OR SERVICES; LOSS OF USE, DATA, OR PROFITS; OR BUSINESS
 * INTERRUPTION) HOWEVER CAUSED AND ON ANY THEORY OF LIABILITY, WHETHER IN
 * CONTRACT, STRICT LIABILITY, OR TORT (INCLUDING NEGLIGENCE OR OTHERWISE)
 * ARISING IN ANY WAY OUT OF THE USE OF THIS SOFTWARE, EVEN IF ADVISED OF
 * THE POSSIBILITY OF SUCH DAMAGE.
 */

#pragma once

// What the certificate code's Swift reads of OpenSSL's objects (OpenSSLHelper.swift, CurlSSLVerifier.swift). The C++
// here owns every chain and name list, and gives Swift copied values only. The OpenSSL objects Swift holds are the BIOs
// and the certificate OpenSSLHelper.swift's certificateFields(pem:) makes, locals it frees. Swift imports this header
// with CurlSwiftBoundary.h.

#include "CertificateInfo.h"
#include "CurlSwiftBoundary.h"
#include <optional>
#include <span>
#include <utility>
#include <wtf/Vector.h>

namespace WebCore {

// A memory BIO, which OpenSSL writes text into; its contents are copied out. Only the C++ here uses it.
class OpenSSLMemoryBuffer {
    WTF_MAKE_NONCOPYABLE(OpenSSLMemoryBuffer);
public:
    OpenSSLMemoryBuffer() = default;
    // Swift imports a noncopyable C++ type only where it can be moved.
    OpenSSLMemoryBuffer(OpenSSLMemoryBuffer&&) = default;

    BIO* bio() const { return m_bio.get(); }

    // BIO_get_mem_data's bytes, copied; nullopt where it reports a negative length.
    std::optional<Vector<uint8_t>> contents() const;

private:
    struct Free {
        void operator()(BIO* bio) const { BIO_free(bio); }
    };
    std::unique_ptr<BIO, Free> m_bio { BIO_new(BIO_s_mem()) };
};

// A subject alternative name the summary shows, copied: a dNSName keeps only whether it is null (the summary prints
// the pointer as a bool, as the C++ did), an iPAddress its bytes. Other types, and an iPAddress with no bytes, are left
// out.
struct OpenSSLAlternativeName {
    bool isDNSName { false };
    bool isPresent { false };
    Vector<uint8_t> ipAddress;
};
using OpenSSLAlternativeNames = Vector<OpenSSLAlternativeName>;

// The subject alternative names of a certificate the caller holds, copied, for its summary (OpenSSLHelper.swift's
// certificateFields(pem:), which parses the certificate). They stay in C++ until Swift can read a GENERAL_NAMES stack
// without raw pointers. Unsafe in Swift: the certificate must be a live X509 for the call.
SWIFT_UNSAFE OpenSSLAlternativeNames openSSLAlternativeNames(const X509*);

// A certificate chain: a connection's peer chain, which the connection owns, or the chain a verification built, which
// this owns. Only the C++ here and OpenSSLHelper.cpp use it: Swift gets its PEM blocks by value.
class OpenSSLCertificateStack {
    WTF_MAKE_NONCOPYABLE(OpenSSLCertificateStack);
public:
    // The peer chain of the transfer's OpenSSL connection; hasConnection() is false where it has none.
    static OpenSSLCertificateStack peerChain(const CurlEasyHandle&);
    // X509_STORE_CTX_get1_chain's copy of the chain; the context may be null.
    explicit OpenSSLCertificateStack(X509_STORE_CTX*);
    OpenSSLCertificateStack(OpenSSLCertificateStack&&);
    OpenSSLCertificateStack& operator=(OpenSSLCertificateStack&&) = delete;
    ~OpenSSLCertificateStack();

    bool hasConnection() const { return m_hasConnection; }
    // sk_X509_num: -1 for a null chain, as OpenSSL counts it.
    int count() const { return sk_X509_num(m_certificates); }
    // Every certificate as PEM, in the chain's order; empty where OpenSSL gives no bytes for any one of them.
    CertificateInfo::CertificateChain pemChain() const;

private:
    OpenSSLCertificateStack(STACK_OF(X509)*, bool owner, bool hasConnection);

    STACK_OF(X509)* m_certificates { nullptr };
    // Whether the destructor frees the stack; every constructor sets it.
    bool m_owner { false };
    bool m_hasConnection { true };
};

// The PEM blocks of the chain the peer of the transfer's connection sent; nullopt where the transfer has no OpenSSL
// connection. A connection with no chain gives an empty one. As curlEasy*'s (CurlSwiftBoundary.h): the caller owns the
// handle and calls on its thread, so this is unsafe in Swift.
SWIFT_UNSAFE std::optional<CertificateInfo::CertificateChain> openSSLPeerCertificateChain(CurlTransferIdentifier);

// X509_NAME_print_ex's flags for a certificate's subject: RFC 2253 order reversed, '+' spaced, '=' spaced, quotes
// escaped, no field names; bytes above 0x7F not escaped.
inline unsigned long openSSLSubjectNameFlags()
{
    return (ASN1_STRFLGS_RFC2253 | ASN1_STRFLGS_ESC_QUOTE | XN_FLAG_SEP_CPLUS_SPC | XN_FLAG_DN_REV | XN_FLAG_FN_NONE | XN_FLAG_SPC_EQ) & ~ASN1_STRFLGS_ESC_MSB;
}

// A copy of bytes Swift holds, as WebCore's certificate types keep them. With NOESCAPE, Swift gets an overload that
// takes a Span. The return type is named, as CurlSwiftBoundary.h's are, for that overload.
inline CertificateInfo::Certificate openSSLCopyBytes(std::span<const uint8_t> bytes NOESCAPE)
{
    return CertificateInfo::Certificate { bytes };
}

// The TLS version and the cipher name of the transfer's OpenSSL connection, copied; null strings where the transfer
// has no OpenSSL connection. Unsafe in Swift, as openSSLPeerCertificateChain.
SWIFT_UNSAFE String openSSLConnectionVersion(CurlTransferIdentifier);
SWIFT_UNSAFE String openSSLConnectionCipherName(CurlTransferIdentifier);

// CURLOPT_SSL_CTX_FUNCTION's work, which the trampoline calls with the transfer's identifier: a null context fails the
// transfer; a transfer with no verifier yet (CurlSSLVerifier.swift says) gets one, by the context's verify callback,
// with the context's verify mode kept and the signature algorithms the SSL handle names. The context keeps a copy of
// the identifier, freed with it.
CURLcode openSSLSetUpContext(void* sslContext, CurlTransferIdentifier);

// The tests' view of a verifier with no transfer (CurlSSLVerifier.swift): the certificate information
// it would give the transfer, false where none; the verifier is removed.
bool openSSLTakeCertificateInfoForTesting(CurlTransferIdentifier, int verifyResult, CertificateInfo&);

} // namespace WebCore
