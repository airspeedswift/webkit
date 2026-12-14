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

#if USE(CURL)

#include <WebCore/CertificateInfo.h>
#include <WebCore/CookieJarDB.h>
#include <WebCore/CurlMultipartHandle.h>
#include <WebCore/CurlMultipartHandleClient.h>
#include <WebCore/CurlResponse.h>
#include <WebCore/OpenSSLHelper.h>
#include <WebCore/SameSiteInfo.h>
#include <algorithm>
#include <cstdio>
#include <cstdlib>
#include <openssl/pem.h>
#include <openssl/x509.h>
#include <openssl/x509_vfy.h>
#include <string_view>
#include <wtf/MonotonicTime.h>
#include <wtf/StdLibExtras.h>
#include <wtf/text/MakeString.h>

// The speed of the curl network layer's self-contained parts, through their production entry points: the multipart
// parser (CurlMultipartHandle), the cookie database (CookieJarDB) and the certificate chain collection and summary
// (OpenSSL::createCertificateChain, CertificateInfo). One shape per test, on generated inputs. Each test runs one pass
// and checks the checksum of that pass's results (an FNV-1a hash of every output). With WEBKIT_RUN_BENCHMARKS=1 it
// repeats the pass for a second or more and prints <Shape>: <ms> ms <MB/s> MB/s checksum=<hex>, where the rate is the
// bytes the pass hands the code under test. The loads themselves are measured by Tests/WebKit/NetworkLoaderBench.cpp.

namespace TestWebKitAPI {

namespace NetworkLoaderBench {

using namespace WebCore;
using namespace std::literals;

class Digest {
public:
    void add(uint64_t value)
    {
        m_hash ^= value;
        m_hash *= 0x100000001b3ull;
    }
    void add(std::span<const uint8_t> bytes)
    {
        add(static_cast<uint64_t>(bytes.size()));
        for (auto byte : bytes) {
            m_hash ^= byte;
            m_hash *= 0x100000001b3ull;
        }
    }
    void add(const String& string)
    {
        auto utf8 = makeUTF8CString(string);
        add(byteCast<uint8_t>(utf8.span()));
    }
    uint64_t value() const { return m_hash; }

private:
    uint64_t m_hash { 0xcbf29ce484222325ull };
};

static bool runsBenchmarks()
{
    auto* value = getenv("WEBKIT_RUN_BENCHMARKS");
    return value && *value && std::string_view { value } != "0";
}

struct PassResult {
    uint64_t checksum { 0 };
    uint64_t bytes { 0 };
};

// One pass and its checksum against the recorded one. With WEBKIT_RUN_BENCHMARKS=1, passes are repeated for at least a
// second (and at least passCount times), then the line is printed.
template<typename Pass>
static void runShape(ASCIILiteral name, uint64_t expectedChecksum, unsigned passCount, Pass&& pass)
{
    auto first = pass();
    EXPECT_EQ(first.checksum, expectedChecksum);
    if (!runsBenchmarks())
        return;
    uint64_t totalBytes = 0;
    unsigned passes = 0;
    auto start = MonotonicTime::now();
    while (passes < passCount || (MonotonicTime::now() - start).seconds() < 1) {
        auto result = pass();
        EXPECT_EQ(result.checksum, first.checksum);
        totalBytes += result.bytes;
        ++passes;
    }
    double elapsed = (MonotonicTime::now() - start).seconds();
    SAFE_PRINTF("%s: %.1f ms %.2f MB/s checksum=%016llx\n", name, elapsed * 1000, totalBytes / 1e6 / elapsed, static_cast<unsigned long long>(first.checksum));
    fflush(stdout);
}

TEST(NetworkLoaderBench, StartUp)
{
}

// ---- Multipart: a 1,000-part multipart/x-mixed-replace body, handed over in 16 KB pieces that cross every kind of boundary.

class MultipartClient final : public CurlMultipartHandleClient, public CanMakeCheckedPtr<MultipartClient, WTF::DefaultedOperatorEqual::No, WTF::CheckedPtrDeleteCheckException::Yes> {
    WTF_DEPRECATED_MAKE_FAST_ALLOCATED(MultipartClient);
    WTF_OVERRIDE_DELETE_FOR_CHECKED_PTR(MultipartClient);
public:
    explicit MultipartClient(Digest& digest)
        : m_digest(digest)
    {
    }

    void didReceiveHeaderFromMultipart(Vector<String>&& headers) final
    {
        m_digest.add(0x4844ull);
        m_digest.add(static_cast<uint64_t>(headers.size()));
        for (auto& header : headers)
            m_digest.add(header);
        m_hasPendingHeader = true;
    }

    void didReceiveDataFromMultipart(std::span<const uint8_t> data) final
    {
        m_digest.add(0x4454ull);
        m_digest.add(data);
    }

    void didCompleteFromMultipart() final
    {
        m_digest.add(0x434dull);
        m_didComplete = true;
    }

    bool takePendingHeader() { return std::exchange(m_hasPendingHeader, false); }
    bool didComplete() const { return m_didComplete; }

private:
    uint32_t checkedPtrCount() const final { return CanMakeCheckedPtr::checkedPtrCount(); }
    uint32_t checkedPtrCountWithoutThreadCheck() const final { return CanMakeCheckedPtr::checkedPtrCountWithoutThreadCheck(); }
    void incrementCheckedPtrCount() const final { CanMakeCheckedPtr::incrementCheckedPtrCount(); }
    void decrementCheckedPtrCount() const final { CanMakeCheckedPtr::decrementCheckedPtrCount(); }
    void setDidBeginCheckedPtrDeletion() final { CanMakeCheckedPtr::setDidBeginCheckedPtrDeletion(); }

    Digest& m_digest;
    bool m_hasPendingHeader { false };
    bool m_didComplete { false };
};

static Vector<uint8_t> makeMultipartBody(unsigned partCount)
{
    Vector<uint8_t> body;
    auto append = [&](std::string_view text) {
        body.append(std::span { reinterpret_cast<const uint8_t*>(text.data()), text.size() });
    };
    append("preamble\r\n"sv);
    for (unsigned part = 0; part < partCount; ++part) {
        append("--benchboundary\r\nContent-Type: text/plain\r\n"sv);
        auto partHeader = makeUTF8CString(makeString("X-Part: "_s, part, "\r\n\r\n"_s));
        body.append(byteCast<uint8_t>(partHeader.span()));
        // Bodies of 1 to 4,000 bytes; some hold "--bench" and CR LF, which look like the start of a boundary.
        size_t length = 1 + (part * 2654435761u) % 4000;
        for (size_t i = 0; i < length; ++i) {
            if (!(i % 997) && i + 9 < length) {
                append("\r\n--bench"sv);
                i += 9;
            }
            body.append(static_cast<uint8_t>('a' + (part + i) % 26));
        }
        append("\r\n"sv);
    }
    append("--benchboundary--\r\nepilogue"sv);
    return body;
}

TEST(NetworkLoaderBench, Multipart)
{
    static constexpr unsigned partCount = 1000;
    static constexpr size_t pieceSize = 16 * 1024;
    auto body = makeMultipartBody(partCount);

    CurlResponse response;
    response.headers.append("Content-Type: multipart/x-mixed-replace; boundary=\"benchboundary\"\r\n"_s);

    runShape("Multipart"_s, 0xb52dd4c862c03810ull, 3, [&] {
        Digest digest;
        MultipartClient client { digest };
        auto handle = CurlMultipartHandle::createIfNeeded(client, response);
        EXPECT_TRUE(handle);
        if (!handle)
            return PassResult { };
        auto completePendingHeaders = [&] {
            while (client.takePendingHeader())
                handle->completeHeaderProcessing();
        };
        for (size_t offset = 0; offset < body.size(); offset += pieceSize) {
            handle->didReceiveMessage(body.span().subspan(offset, std::min(pieceSize, body.size() - offset)));
            completePendingHeaders();
        }
        handle->didCompleteMessage();
        completePendingHeaders();
        digest.add(client.didComplete());
        digest.add(handle->hasError());
        return PassResult { digest.value(), body.size() };
    });
}

// ---- CookieJar: set and get 1,000 cookies over 100 domains in a cookie database in memory.

TEST(NetworkLoaderBench, CookieJar)
{
    static constexpr unsigned cookieCount = 1000;
    static constexpr unsigned domainCount = 100;

    Vector<std::pair<URL, String>> sets;
    sets.reserveInitialCapacity(cookieCount);
    uint64_t inputBytes = 0;
    for (unsigned i = 0; i < cookieCount; ++i) {
        unsigned domain = i % domainCount;
        URL url { makeString("https://www.d"_s, domain, ".bench.test/path"_s, i % 3, "/page"_s) };
        // Attributes vary: domain cookies and host cookies, three paths, session and persistent, HttpOnly, Secure, SameSite.
        auto cookie = makeString("c"_s, i, '=', "value"_s, i * 7919u,
            (i % 2) ? makeString("; Domain=.d"_s, domain, ".bench.test"_s) : String(),
            "; Path=/path"_s, i % 3,
            (i % 5) ? "; Max-Age=86400"_s : ""_s,
            !(i % 7) ? "; HttpOnly"_s : ""_s,
            !(i % 11) ? "; Secure"_s : ""_s,
            !(i % 13) ? "; SameSite=Strict"_s : ""_s);
        inputBytes += cookie.length();
        sets.append({ WTF::move(url), WTF::move(cookie) });
    }

    runShape("CookieJar"_s, 0xb7d161459da21201ull, 3, [&] {
        Digest digest;
        Ref database = CookieJarDB::create(":memory:"_s);
        database->open();
        database->setAcceptPolicy(CookieAcceptPolicy::Always);
        for (auto& [url, cookie] : sets)
            digest.add(database->setCookie(url, url, cookie, CookieJarDB::Source::Network));
        for (unsigned domain = 0; domain < domainCount; ++domain) {
            for (unsigned path = 0; path < 3; ++path) {
                URL url { makeString("https://www.d"_s, domain, ".bench.test/path"_s, path, "/page"_s) };
                auto cookies = database->searchCookies(url, SameSiteInfo { true, true, true }, url, std::nullopt, std::nullopt, std::nullopt);
                digest.add(!!cookies);
                if (!cookies)
                    continue;
                // The database's order is its query's; sort so that the checksum is of the set.
                std::ranges::sort(*cookies, [](auto& a, auto& b) { return codePointCompareLessThan(a.name, b.name); });
                digest.add(static_cast<uint64_t>(cookies->size()));
                for (auto& cookie : *cookies) {
                    digest.add(cookie.name);
                    digest.add(cookie.value);
                    digest.add(cookie.domain);
                    digest.add(cookie.path);
                    digest.add(cookie.httpOnly);
                    digest.add(cookie.secure);
                    digest.add(cookie.session);
                }
            }
        }
        digest.add(static_cast<uint64_t>(database->allDomains().size()));
        return PassResult { digest.value(), inputBytes };
    });
}

// ---- CertificateVerify: verify recorded chains against a trust store, collect the chain as the TLS verify callback does,
// and summarize its leaf. The certificates are Tests' recorded self-signed test certificates (Helpers/cocoa/HTTPServer).

static constexpr auto firstCertificatePEM =
    "-----BEGIN CERTIFICATE-----\n"
    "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\n"
    "3vjZD3y9kZk7mre9XHwkI8MdK5s=\n"
    "-----END CERTIFICATE-----\n"_s;

static constexpr auto secondCertificatePEM =
    "-----BEGIN CERTIFICATE-----\n"
    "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\n"
    "mI/hHbxKMG3Rkv9q1Cx+WB/v1t8=\n"
    "-----END CERTIFICATE-----\n"_s;

struct X509Deleter {
    void operator()(X509* certificate) const { X509_free(certificate); }
};

static std::unique_ptr<X509, X509Deleter> readCertificate(ASCIILiteral pem)
{
    auto span = pem.span8();
    auto* bio = BIO_new_mem_buf(span.data(), static_cast<int>(span.size()));
    auto* certificate = PEM_read_bio_X509(bio, nullptr, nullptr, nullptr);
    BIO_free(bio);
    return std::unique_ptr<X509, X509Deleter> { certificate };
}

TEST(NetworkLoaderBench, CertificateVerify)
{
    static constexpr unsigned verifyCount = 1000;
    auto first = readCertificate(firstCertificatePEM);
    auto second = readCertificate(secondCertificatePEM);
    ASSERT_TRUE(first && second);

    struct Case {
        X509* leaf;
        X509* trusted;
        std::optional<time_t> time;
    };
    // Trusted and inside its validity (2019-09-01); trusted at today's clock (expired since 2020); not trusted (another
    // self-signed certificate) inside its validity (2021-01-01).
    const Case cases[] = {
        { first.get(), first.get(), 1567296000 },
        { first.get(), first.get(), std::nullopt },
        { second.get(), first.get(), 1609459200 },
    };

    runShape("CertificateVerify"_s, 0x8c67c1368415f76cull, 3, [&] {
        Digest digest;
        uint64_t bytes = 0;
        for (unsigned i = 0; i < verifyCount; ++i) {
            auto& testCase = cases[i % std::size(cases)];
            auto* store = X509_STORE_new();
            X509_STORE_add_cert(store, testCase.trusted);
            auto* context = X509_STORE_CTX_new();
            X509_STORE_CTX_init(context, store, testCase.leaf, nullptr);
            if (testCase.time)
                X509_VERIFY_PARAM_set_time(X509_STORE_CTX_get0_param(context), *testCase.time);
            int verified = X509_verify_cert(context);
            int error = X509_STORE_CTX_get_error(context);
            CertificateInfo info { error, OpenSSL::createCertificateChain(context) };
            X509_STORE_CTX_free(context);
            X509_STORE_free(store);

            digest.add(static_cast<uint64_t>(verified));
            digest.add(static_cast<uint64_t>(info.verificationError()));
            digest.add(info.verificationErrorDescription());
            digest.add(static_cast<uint64_t>(info.certificateChain().size()));
            for (auto& certificate : info.certificateChain()) {
                digest.add(certificate.span());
                bytes += certificate.size();
            }
            auto summary = info.summary();
            digest.add(!!summary);
            if (summary) {
                digest.add(summary->subject);
                digest.add(static_cast<uint64_t>(summary->validFrom.seconds()));
                digest.add(static_cast<uint64_t>(summary->validUntil.seconds()));
                for (auto& name : summary->dnsNames)
                    digest.add(name);
                for (auto& address : summary->ipAddresses)
                    digest.add(address);
            }
        }
        return PassResult { digest.value(), bytes };
    });
}

} // namespace NetworkLoaderBench

} // namespace TestWebKitAPI

#endif // USE(CURL)
