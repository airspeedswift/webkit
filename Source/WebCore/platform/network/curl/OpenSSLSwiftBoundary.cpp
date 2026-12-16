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

#include "config.h"
#include "OpenSSLSwiftBoundary.h"

#if USE(CURL)

#include "CurlContext.h"
#include "CurlSSLHandle.h"
#include "WebCore-Swift.h"
#include <wtf/StdLibExtras.h>

namespace WebCore {

namespace {

struct GeneralNamesFree {
    void operator()(GENERAL_NAMES* names) const { sk_GENERAL_NAME_pop_free(names, GENERAL_NAME_free); }
};

} // namespace

// An ASN1_STRING's bytes, copied; nullopt where the string or its data is null.
static std::optional<Vector<uint8_t>> stringBytes(const ASN1_STRING* string)
{
    if (!string)
        return std::nullopt;
    auto* data = ASN1_STRING_get0_data(string);
    auto length = ASN1_STRING_length(string);
    if (!data || length < 0)
        return std::nullopt;
    // ASN1_STRING_get0_data's bytes are the string's, ASN1_STRING_length long.
    return Vector<uint8_t>(unsafeMakeSpan(data, static_cast<size_t>(length)));
}

OpenSSLAlternativeNames openSSLAlternativeNames(const X509* certificate)
{
    // The certificate's subject alternative names (X509_get_ext_d2i), which this owns.
    std::unique_ptr<GENERAL_NAMES, GeneralNamesFree> names { static_cast<GENERAL_NAMES*>(X509_get_ext_d2i(certificate, NID_subject_alt_name, nullptr, nullptr)) };
    OpenSSLAlternativeNames result;
    for (int index = 0, count = names ? sk_GENERAL_NAME_num(names.get()) : 0; index < count; ++index) {
        auto* name = sk_GENERAL_NAME_value(names.get(), index);
        if (!name)
            continue;
        if (name->type == GEN_DNS)
            result.append(OpenSSLAlternativeName { true, !!name->d.dNSName, { } });
        else if (name->type == GEN_IPADD) {
            // A null iPAddress gives no address (the C++ implementation dereferenced it).
            if (auto address = stringBytes(name->d.iPAddress))
                result.append(OpenSSLAlternativeName { false, false, WTF::move(*address) });
        }
    }
    return result;
}

OpenSSLCertificateStack::OpenSSLCertificateStack(STACK_OF(X509)* certificates, bool owner, bool hasConnection)
    : m_certificates { certificates }
    , m_owner { owner }
    , m_hasConnection { hasConnection }
{
}

// The transfer's OpenSSL connection, or null where it has none or curl's TLS back end is not OpenSSL.
static SSL* openSSLConnection(const CurlEasyHandle& handle)
{
    curl_tlssessioninfo* info = nullptr;
    if (handle.getTLSSession(info) != CURLE_OK)
        return nullptr;
    if (!info || info->backend != CURLSSLBACKEND_OPENSSL || !info->internals)
        return nullptr;
    // With the OpenSSL back end, CURLINFO_TLS_SSL_PTR's internals is the connection's SSL*.
    return static_cast<SSL*>(info->internals);
}

String openSSLConnectionVersion(CurlTransferIdentifier identifier)
{
    RefPtr handle = curlEasyHandle(identifier);
    auto* ssl = handle ? openSSLConnection(*handle) : nullptr;
    if (!ssl)
        return { };
    // SSL_get_version's text is static.
    return String::fromLatin1(SSL_get_version(ssl));
}

String openSSLConnectionCipherName(CurlTransferIdentifier identifier)
{
    RefPtr handle = curlEasyHandle(identifier);
    auto* ssl = handle ? openSSLConnection(*handle) : nullptr;
    if (!ssl)
        return { };
    // The cipher and its name are the connection's, copied here.
    return String::fromLatin1(SSL_CIPHER_get_name(SSL_get_current_cipher(ssl)));
}

OpenSSLCertificateStack OpenSSLCertificateStack::peerChain(const CurlEasyHandle& handle)
{
    auto* ssl = openSSLConnection(handle);
    if (!ssl)
        return { nullptr, false, false };
    return { SSL_get_peer_cert_chain(ssl), false, true };
}

OpenSSLCertificateStack::OpenSSLCertificateStack(X509_STORE_CTX* context)
    : OpenSSLCertificateStack { context ? X509_STORE_CTX_get1_chain(context) : nullptr, true, true }
{
}

OpenSSLCertificateStack::OpenSSLCertificateStack(OpenSSLCertificateStack&& other)
    : m_certificates { std::exchange(other.m_certificates, nullptr) }
    , m_owner { std::exchange(other.m_owner, false) }
    , m_hasConnection { other.m_hasConnection }
{
}

OpenSSLCertificateStack::~OpenSSLCertificateStack()
{
    if (m_certificates && m_owner)
        sk_X509_pop_free(m_certificates, X509_free);
}

CertificateInfo::CertificateChain OpenSSLCertificateStack::pemChain() const
{
    CertificateInfo::CertificateChain chain;
    for (int index = 0; index < count(); ++index) {
        struct BIOFree {
            void operator()(BIO* bio) const { BIO_free(bio); }
        };
        // A memory BIO, which OpenSSL writes the certificate's PEM into; its bytes are copied out.
        std::unique_ptr<BIO, BIOFree> bio { BIO_new(BIO_s_mem()) };
        PEM_write_bio_X509(bio.get(), sk_X509_value(m_certificates, index));
        char* data = nullptr;
        auto length = BIO_get_mem_data(bio.get(), &data);
        if (length < 0)
            return { };
        // BIO_get_mem_data's bytes are the BIO's, length long, until it is next written.
        chain.append(Vector<uint8_t>(byteCast<uint8_t>(unsafeMakeSpan(data, static_cast<size_t>(length)))));
    }
    return chain;
}

std::optional<CertificateInfo::CertificateChain> openSSLPeerCertificateChain(CurlTransferIdentifier identifier)
{
    RefPtr handle = curlEasyHandle(identifier);
    if (!handle)
        return std::nullopt;
    auto certificates = OpenSSLCertificateStack::peerChain(*handle);
    if (!certificates.hasConnection())
        return std::nullopt;
    return certificates.pemChain();
}

// The context's copy of the transfer identifier, in its extra data, freed with the context.
static void freeTransferIdentifier(void*, void* identifier, CRYPTO_EX_DATA*, int, long, void*)
{
    std::unique_ptr<CurlTransferIdentifier> { static_cast<CurlTransferIdentifier*>(identifier) };
}

static int transferIdentifierIndex()
{
    static int index = SSL_CTX_get_ex_new_index(0, nullptr, nullptr, nullptr, freeTransferIdentifier);
    return index;
}

// SSL_CTX_set_verify's callback: the chain OpenSSL built goes to the transfer's Swift verifier, and its verdict is
// OpenSSL's own (preverified=1 passed, 0 failed).
static int verifyTrampoline(int preverified, X509_STORE_CTX* context)
{
    auto* ssl = static_cast<SSL*>(X509_STORE_CTX_get_ex_data(context, SSL_get_ex_data_X509_STORE_CTX_idx()));
    auto* identifier = ssl ? static_cast<CurlTransferIdentifier*>(SSL_CTX_get_ex_data(SSL_get_SSL_CTX(ssl), transferIdentifierIndex())) : nullptr;
    if (identifier && context)
        curlSSLVerifierDidVerify(*identifier, OpenSSLCertificateStack { context }.pemChain());
    return preverified;
}

static void installVerifier(void* sslContext, CurlTransferIdentifier identifier)
{
    auto* context = static_cast<SSL_CTX*>(sslContext);
    // A context curl sets up again for another transfer drops the first one's identifier.
    std::unique_ptr<CurlTransferIdentifier> previous { static_cast<CurlTransferIdentifier*>(SSL_CTX_get_ex_data(context, transferIdentifierIndex())) };
    SSL_CTX_set_ex_data(context, transferIdentifierIndex(), makeUniqueWithoutFastMallocCheck<CurlTransferIdentifier>(identifier).release());
    SSL_CTX_set_verify(context, SSL_CTX_get_verify_mode(context), verifyTrampoline);

#if !defined(LIBRESSL_VERSION_NUMBER)
    const auto& sslHandle = CurlContext::singleton().sslHandle();
    if (const auto& signatureAlgorithmsList = sslHandle.signatureAlgorithmsList(); !signatureAlgorithmsList.isNull())
        SSL_CTX_set1_sigalgs_list(context, signatureAlgorithmsList.data());
#endif
}

CURLcode openSSLSetUpContext(void* sslContext, CurlTransferIdentifier identifier)
{
    if (!sslContext)
        return CURLE_ABORTED_BY_CALLBACK;
    if (curlSSLVerifierWillSetUpContext(identifier))
        installVerifier(sslContext, identifier);
    return CURLE_OK;
}

bool openSSLTakeCertificateInfoForTesting(CurlTransferIdentifier identifier, int verifyResult, CertificateInfo& info)
{
    return curlSSLVerifierCertificateInfoForTesting(identifier, verifyResult, info);
}

} // namespace WebCore

#endif // USE(CURL)
