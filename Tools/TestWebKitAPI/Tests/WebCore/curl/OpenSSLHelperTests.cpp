/*
 * Copyright (C) 2019 Sony Interactive Entertainment Inc.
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

#if USE(CURL)

#include <WebCore/CertificateSummary.h>
#include <WebCore/OpenSSLHelper.h>
#include <openssl/pem.h>
#include <openssl/x509v3.h>

using namespace WebCore;

namespace TestWebKitAPI {

namespace Curl {

class OpenSSLHelperTests : public testing::Test {
};

// A self-signed certificate with the subject entries and subject alternative names given, written as PEM.
static Vector<uint8_t> makeCertificatePEM(const Vector<std::pair<const char*, const char*>>& subject, const char* alternativeNames)
{
    EVP_PKEY* key = EVP_PKEY_new();
    RSA* rsa = RSA_new();
    BIGNUM* exponent = BN_new();
    BN_set_word(exponent, RSA_F4);
    RSA_generate_key_ex(rsa, 2048, exponent, nullptr);
    EVP_PKEY_assign_RSA(key, rsa);
    BN_free(exponent);

    X509* certificate = X509_new();
    ASN1_INTEGER_set(X509_get_serialNumber(certificate), 1);
    // 2001-01-01 00:00:00 UTC to 2031-01-01 00:00:00 UTC.
    ASN1_TIME_set(X509_getm_notBefore(certificate), 978307200);
    ASN1_TIME_set(X509_getm_notAfter(certificate), 1924992000);
    X509_set_pubkey(certificate, key);
    X509_NAME* name = X509_get_subject_name(certificate);
    for (auto& [field, value] : subject)
        X509_NAME_add_entry_by_txt(name, field, MBSTRING_ASC, byteCast<unsigned char>(value), -1, -1, 0);
    X509_set_issuer_name(certificate, name);
    if (alternativeNames) {
        X509V3_CTX context;
        X509V3_set_ctx(&context, certificate, certificate, nullptr, nullptr, 0);
        X509_EXTENSION* extension = X509V3_EXT_conf_nid(nullptr, &context, NID_subject_alt_name, alternativeNames);
        X509_add_ext(certificate, extension, -1);
        X509_EXTENSION_free(extension);
    }
    X509_sign(certificate, key, EVP_sha256());

    BIO* bio = BIO_new(BIO_s_mem());
    PEM_write_bio_X509(bio, certificate);
    char* data = nullptr;
    auto length = BIO_get_mem_data(bio, &data);
    Vector<uint8_t> pem(byteCast<uint8_t>(unsafeMakeSpan(data, static_cast<size_t>(length))));
    BIO_free(bio);
    X509_free(certificate);
    EVP_PKEY_free(key);
    return pem;
}

// The IPv6 addresses of a certificate's subject alternative names, as its summary gives them, in their order.
TEST(OpenSSLHelper, IPv6AddressCompression)
{
    auto pem = makeCertificatePEM({ { "CN", "example.test" } },
        "IP:2a00:8a00:a000:1190:0000:0001:0000:0252,"
        // Ensure the zero compression could handle multiple octects.
        "IP:0000:0000:0000:0000:0000:0000:0000:0001,"
        // Make sure multiple 0 octects compressed.
        "IP:fe80:0000:0000:0000:02aa:00ff:fe9a:4ca2,"
        // Test zero compression at the end of string.
        "IP:2a00:0000:0000:1190:0001:0000:0000:0000,"
        // Test zero compression at the beginning of string.
        "IP:0000:0000:0000:1190:0000:0001:0000:0000,"
        // Test zero compression only done once.
        "IP:0001:0001:0000:1190:0000:0000:0001:0000,"
        // Make sure noncompressable IPv6 is the same.
        "IP:1234:5678:abcd:1234:5678:abcd:1234:5678,"
        // When there are multiple consecutive octet sections that can be compressed, make sure the first occurring one is compressed.
        "IP:0001:0000:0000:0001:0000:0000:0001:0000");
    auto summary = OpenSSL::createSummaryInfo(pem);
    ASSERT_TRUE(summary);
    ASSERT_EQ(8U, summary->ipAddresses.size());
    EXPECT_EQ("2a00:8a00:a000:1190:0:1:0:252"_s, summary->ipAddresses[0]);
    EXPECT_EQ("::1"_s, summary->ipAddresses[1]);
    EXPECT_EQ("fe80::2aa:ff:fe9a:4ca2"_s, summary->ipAddresses[2]);
    EXPECT_EQ("2a00:0:0:1190:1::"_s, summary->ipAddresses[3]);
    EXPECT_EQ("::1190:0:1:0:0"_s, summary->ipAddresses[4]);
    EXPECT_EQ("1:1:0:1190::1:0"_s, summary->ipAddresses[5]);
    EXPECT_EQ("1234:5678:abcd:1234:5678:abcd:1234:5678"_s, summary->ipAddresses[6]);
    EXPECT_EQ("1::1:0:0:1:0"_s, summary->ipAddresses[7]);
}

TEST(OpenSSLHelper, SummaryOfNonCertificate)
{
    EXPECT_FALSE(OpenSSL::createSummaryInfo({ }));
    EXPECT_FALSE(OpenSSL::createSummaryInfo(Vector<uint8_t> { 'n', 'o', 't', ' ', 'a', ' ', 'p', 'e', 'm' }));
    auto pem = makeCertificatePEM({ { "CN", "example.test" } }, nullptr);
    pem.shrink(100);
    EXPECT_FALSE(OpenSSL::createSummaryInfo(pem));
}

// The subject and DNS names are "true", as the C++ implementation gave: toString(const ASN1_STRING*) lost overload
// resolution to WTF::toString, which prints the pointer as a bool. When the FIXME in OpenSSLHelper.swift is fixed,
// so is this test.
TEST(OpenSSLHelper, SummaryNamesAndAddresses)
{
    auto pem = makeCertificatePEM({ { "CN", "example.test" }, { "O", "WebKit" } }, "DNS:example.test,DNS:www.example.test,IP:127.0.0.1,IP:2001:db8::1,IP:::1");
    auto summary = OpenSSL::createSummaryInfo(pem);
    ASSERT_TRUE(summary);
    EXPECT_EQ("true"_s, summary->subject);
    ASSERT_EQ(2U, summary->dnsNames.size());
    EXPECT_EQ("true"_s, summary->dnsNames[0]);
    EXPECT_EQ("true"_s, summary->dnsNames[1]);
    ASSERT_EQ(3U, summary->ipAddresses.size());
    EXPECT_EQ("127.0.0.1"_s, summary->ipAddresses[0]);
    EXPECT_EQ("2001:db8::1"_s, summary->ipAddresses[1]);
    EXPECT_EQ("::1"_s, summary->ipAddresses[2]);
    EXPECT_LT(summary->validFrom, summary->validUntil);
}

TEST(OpenSSLHelper, SummarySubjectFallsBack)
{
    auto organizationOnly = OpenSSL::createSummaryInfo(makeCertificatePEM({ { "O", "WebKit" } }, nullptr));
    ASSERT_TRUE(organizationOnly);
    EXPECT_EQ("true"_s, organizationOnly->subject);
    EXPECT_TRUE(organizationOnly->dnsNames.isEmpty());

    // Neither CN nor O: the whole subject as X509_NAME_print_ex prints it.
    auto neither = OpenSSL::createSummaryInfo(makeCertificatePEM({ { "C", "US" }, { "L", "Cupertino" } }, nullptr));
    ASSERT_TRUE(neither);
    EXPECT_TRUE(neither->subject.contains("Cupertino"_s));
    EXPECT_LT(neither->subject.find("Cupertino"_s), neither->subject.find("US"_s));

    auto empty = OpenSSL::createSummaryInfo(makeCertificatePEM({ }, nullptr));
    ASSERT_TRUE(empty);
    EXPECT_TRUE(empty->subject.isNull());
}

TEST(OpenSSLHelper, CertificateChainOfNoContext)
{
    EXPECT_TRUE(OpenSSL::createCertificateChain(nullptr).isEmpty());
}

}

}

#endif
