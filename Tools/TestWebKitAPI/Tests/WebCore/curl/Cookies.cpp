/*
 * Copyright (C) 2018 Sony Interactive Entertainment Inc.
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

#include <WebCore/CookieJarDB.h>
#include <WebCore/CookieUtil.h>
#include <WebCore/SQLiteDatabase.h>
#include <WebCore/SameSiteInfo.h>
#include <algorithm>
#include <memory>
#include <wtf/FileSystem.h>
#include <wtf/Vector.h>
#include <wtf/text/MakeString.h>
#include <wtf/text/WTFString.h>

using namespace WebCore;

namespace TestWebKitAPI {

namespace Curl {

class CurlCookies: public testing::Test {
public:
    void SetUp() final
    {
        m_cookieDirectory = FileSystem::createTemporaryDirectory();

        m_cookieJar = WebCore::CookieJarDB::create(FileSystem::pathByAppendingComponent(m_cookieDirectory, "cookiedb.sql"_s));
        m_cookieJar->open();
        m_cookieJar->setAcceptPolicy(CookieAcceptPolicy::Always);
    }

    void TearDown() final
    {
        m_cookieJar = nullptr;

        FileSystem::deleteNonEmptyDirectory(m_cookieDirectory);
        m_cookieDirectory = String();
    }

protected:
    RefPtr<CookieJarDB> m_cookieJar;
    String m_cookieDirectory;
};

TEST_F(CurlCookies, RejectTailmatchFailureDomain)
{
    URL url { "http://example.com"_s };

    // success: domain match
    EXPECT_TRUE(m_cookieJar->setCookie(url, url, "foo=bar; Domain=example.com"_s, CookieJarDB::Source::Network));
    // success: wildcard of domains
    EXPECT_TRUE(m_cookieJar->setCookie(url, url, "foo=bar; Domain=.example.com"_s, CookieJarDB::Source::Network));
    // failure: specific sub domain
    EXPECT_FALSE(m_cookieJar->setCookie(url, url, "foo=bar; Domain=www.example.com"_s, CookieJarDB::Source::Network));
    // failure: different domain
    EXPECT_FALSE(m_cookieJar->setCookie(url, url, "foo=bar; Domain=sample.com"_s, CookieJarDB::Source::Network));
}

TEST_F(CurlCookies, TestHttpOnlyCase)
{
    URL url { "http://example.com"_s };

    // success: from network
    EXPECT_TRUE(m_cookieJar->setCookie(url, url, "foo=bar; HttpOnly"_s, CookieJarDB::Source::Network));
    // success: wildcard of domains
    EXPECT_TRUE(m_cookieJar->setCookie(url, url, "bingo=bongo;"_s, CookieJarDB::Source::Script));
    // failure: foo is already stored as HttpOnly
    EXPECT_FALSE(m_cookieJar->setCookie(url, url, "foo=bar;"_s, CookieJarDB::Source::Script));
    // failure: inconsistent. Source is Script, but attribute says HttpOnly
    EXPECT_FALSE(m_cookieJar->setCookie(url, url, "foo=bar; HttpOnly"_s, CookieJarDB::Source::Script));
}

// A request from the cookies' own site, which no SameSite policy withholds a cookie from.
static SameSiteInfo sameSiteRequest()
{
    return { true, true, true };
}

static SameSiteInfo crossSiteRequest(bool isTopSite, bool isSafeHTTPMethod)
{
    return { false, isTopSite, isSafeHTTPMethod };
}

static Vector<String> namesOfCookiesFound(CookieJarDB& cookieJar, const SameSiteInfo& sameSiteInfo)
{
    URL url { "http://example.com/"_s };
    auto cookies = cookieJar.searchCookies(url, sameSiteInfo, url, std::nullopt, std::nullopt, std::nullopt);
    EXPECT_TRUE(!!cookies);
    Vector<String> names;
    if (cookies) {
        for (auto& cookie : *cookies)
            names.append(cookie.name);
        std::ranges::sort(names, [](auto& a, auto& b) { return codePointCompareLessThan(a, b); });
    }
    return names;
}

static std::optional<Cookie::SameSitePolicy> sameSiteOfStoredCookie(CookieJarDB& cookieJar, const String& name)
{
    for (auto& cookie : cookieJar.getAllCookies()) {
        if (cookie.name == name)
            return cookie.sameSite;
    }
    return std::nullopt;
}

// searchCookies stops once it holds more than MAX_COOKIE_PER_DOMAIN (80) matches, so it returns up to 81.
static size_t cookieCountFoundAfterSetting(CookieJarDB& cookieJar, unsigned count)
{
    URL url { "http://example.com/"_s };
    for (unsigned i = 0; i < count; ++i)
        EXPECT_TRUE(cookieJar.setCookie(url, url, makeString("name"_s, i, "=value"_s), CookieJarDB::Source::Network));
    auto cookies = cookieJar.searchCookies(url, sameSiteRequest(), url, std::nullopt, std::nullopt, std::nullopt);
    EXPECT_TRUE(!!cookies);
    return cookies ? cookies->size() : 0;
}

TEST_F(CurlCookies, CookiesPerDomainMinusOne)
{
    EXPECT_EQ(79u, cookieCountFoundAfterSetting(*m_cookieJar, 79));
}

TEST_F(CurlCookies, CookiesPerDomain)
{
    EXPECT_EQ(80u, cookieCountFoundAfterSetting(*m_cookieJar, 80));
}

TEST_F(CurlCookies, CookiesPerDomainPlusOne)
{
    EXPECT_EQ(81u, cookieCountFoundAfterSetting(*m_cookieJar, 81));
}

TEST_F(CurlCookies, CookiesPerDomainPlusTwo)
{
    EXPECT_EQ(81u, cookieCountFoundAfterSetting(*m_cookieJar, 82));
}

// A Max-Age whose expiry in milliseconds passes int64_t's range is stored as the latest expiry (the C++ cast
// had no defined result), so the cookie is found.
TEST_F(CurlCookies, MaxAgePastInt64Range)
{
    URL url { "http://example.com/"_s };
    EXPECT_TRUE(m_cookieJar->setCookie(url, url, "foo=bar; Max-Age=9223372036854775807"_s, CookieJarDB::Source::Network));
    auto cookies = m_cookieJar->searchCookies(url, sameSiteRequest(), url, std::nullopt, std::nullopt, std::nullopt);
    ASSERT_TRUE(!!cookies);
    ASSERT_EQ(1u, cookies->size());
    EXPECT_FALSE((*cookies)[0].session);
}

TEST_F(CurlCookies, SameSiteAttributeIsStored)
{
    URL url { "http://example.com/"_s };
    EXPECT_TRUE(m_cookieJar->setCookie(url, url, "lax=1; SameSite=Lax"_s, CookieJarDB::Source::Network));
    EXPECT_TRUE(m_cookieJar->setCookie(url, url, "strict=2; samesite=STRICT"_s, CookieJarDB::Source::Network));
    EXPECT_TRUE(m_cookieJar->setCookie(url, url, "none=3; SameSite=None"_s, CookieJarDB::Source::Network));
    EXPECT_TRUE(m_cookieJar->setCookie(url, url, "unknown=4; SameSite=Other"_s, CookieJarDB::Source::Network));
    EXPECT_TRUE(m_cookieJar->setCookie(url, url, "absent=5"_s, CookieJarDB::Source::Network));

    EXPECT_EQ(Cookie::SameSitePolicy::Lax, sameSiteOfStoredCookie(*m_cookieJar, "lax"_s));
    EXPECT_EQ(Cookie::SameSitePolicy::Strict, sameSiteOfStoredCookie(*m_cookieJar, "strict"_s));
    EXPECT_EQ(Cookie::SameSitePolicy::None, sameSiteOfStoredCookie(*m_cookieJar, "none"_s));
    EXPECT_EQ(Cookie::SameSitePolicy::None, sameSiteOfStoredCookie(*m_cookieJar, "unknown"_s));
    EXPECT_EQ(Cookie::SameSitePolicy::None, sameSiteOfStoredCookie(*m_cookieJar, "absent"_s));
}

TEST_F(CurlCookies, SameSiteOfACookieObjectIsStored)
{
    auto cookie = CookieUtil::parseCookieHeader("object=1; SameSite=Strict; Max-Age=3600"_s);
    ASSERT_TRUE(!!cookie);
    cookie->domain = "example.com"_s;
    cookie->path = "/"_s;
    EXPECT_TRUE(m_cookieJar->setCookie(*cookie));
    EXPECT_EQ(Cookie::SameSitePolicy::Strict, sameSiteOfStoredCookie(*m_cookieJar, "object"_s));
}

// Attribute names compare as equalLettersIgnoringASCIICase() does, which sets bit 0x20 of each character, so a carriage
// return stands for the hyphen of Max-Age; a character that is not one of those two does not.
TEST_F(CurlCookies, AttributeNameMatchesAsEqualLettersIgnoringASCIICase)
{
    auto cookie = CookieUtil::parseCookieHeader("a=b; Max\rAge=3600"_s);
    ASSERT_TRUE(!!cookie);
    EXPECT_FALSE(cookie->session);
    EXPECT_TRUE(!!cookie->expires);

    cookie = CookieUtil::parseCookieHeader("a=b; Max\nAge=3600"_s);
    ASSERT_TRUE(!!cookie);
    EXPECT_TRUE(cookie->session);
    EXPECT_FALSE(!!cookie->expires);
}

TEST_F(CurlCookies, CookieNamedSameSiteIsNotAnAttribute)
{
    auto cookie = CookieUtil::parseCookieHeader("SameSite=Strict"_s);
    ASSERT_TRUE(!!cookie);
    EXPECT_EQ("SameSite"_s, cookie->name);
    EXPECT_EQ("Strict"_s, cookie->value);
    EXPECT_EQ(Cookie::SameSitePolicy::None, cookie->sameSite);

    // The cookie's own name and value are not attributes either.
    cookie = CookieUtil::parseCookieHeader("HttpOnly"_s);
    ASSERT_TRUE(!!cookie);
    EXPECT_EQ("HttpOnly"_s, cookie->value);
    EXPECT_FALSE(cookie->httpOnly);

    cookie = CookieUtil::parseCookieHeader("name=value; SameSite=Lax"_s);
    ASSERT_TRUE(!!cookie);
    EXPECT_EQ(Cookie::SameSitePolicy::Lax, cookie->sameSite);
}

TEST_F(CurlCookies, SearchFiltersByPolicyForCrossSiteRequests)
{
    URL url { "http://example.com/"_s };
    EXPECT_TRUE(m_cookieJar->setCookie(url, url, "lax=1; SameSite=Lax"_s, CookieJarDB::Source::Network));
    EXPECT_TRUE(m_cookieJar->setCookie(url, url, "strict=2; SameSite=Strict"_s, CookieJarDB::Source::Network));
    EXPECT_TRUE(m_cookieJar->setCookie(url, url, "none=3; SameSite=None"_s, CookieJarDB::Source::Network));
    EXPECT_TRUE(m_cookieJar->setCookie(url, url, "absent=4"_s, CookieJarDB::Source::Network));

    EXPECT_EQ(4u, namesOfCookiesFound(*m_cookieJar, sameSiteRequest()).size());
    // Lax cookies need a safe top level navigation.
    EXPECT_EQ((Vector<String> { "absent"_s, "lax"_s, "none"_s }), namesOfCookiesFound(*m_cookieJar, crossSiteRequest(true, true)));
    EXPECT_EQ((Vector<String> { "absent"_s, "none"_s }), namesOfCookiesFound(*m_cookieJar, crossSiteRequest(true, false)));
    EXPECT_EQ((Vector<String> { "absent"_s, "none"_s }), namesOfCookiesFound(*m_cookieJar, crossSiteRequest(false, true)));
    EXPECT_EQ((Vector<String> { "absent"_s, "none"_s }), namesOfCookiesFound(*m_cookieJar, crossSiteRequest(false, false)));
}

TEST_F(CurlCookies, SameSiteSurvivesReopeningTheDatabase)
{
    URL url { "http://example.com/"_s };
    EXPECT_TRUE(m_cookieJar->setCookie(url, url, "lax=1; SameSite=Lax; Max-Age=3600"_s, CookieJarDB::Source::Network));
    m_cookieJar = nullptr;

    m_cookieJar = CookieJarDB::create(FileSystem::pathByAppendingComponent(m_cookieDirectory, "cookiedb.sql"_s));
    m_cookieJar->open();
    m_cookieJar->setAcceptPolicy(CookieAcceptPolicy::Always);
    EXPECT_EQ(Cookie::SameSitePolicy::Lax, sameSiteOfStoredCookie(*m_cookieJar, "lax"_s));
    EXPECT_EQ((Vector<String> { "lax"_s }), namesOfCookiesFound(*m_cookieJar, crossSiteRequest(true, true)));
    EXPECT_TRUE(namesOfCookiesFound(*m_cookieJar, crossSiteRequest(false, true)).isEmpty());
}

static String cookieDatabasePath(const String& directory)
{
    return FileSystem::pathByAppendingComponent(directory, "cookiedb.sql"_s);
}

// A database of the given schema version, with one persistent cookie in it.
static void createCookieDatabase(const String& path, ASCIILiteral tableSQL, ASCIILiteral versionSQL)
{
    auto database = makeUniqueRef<SQLiteDatabase>();
    ASSERT_TRUE(database->open(path));
    ASSERT_TRUE(database->executeCommand(tableSQL));
    ASSERT_TRUE(database->executeCommand("CREATE INDEX IF NOT EXISTS domain_index ON Cookie(domain);"_s));
    ASSERT_TRUE(database->executeCommand("CREATE INDEX IF NOT EXISTS path_index ON Cookie(path);"_s));
    ASSERT_TRUE(database->executeCommand("INSERT INTO Cookie (name, value, domain, path, expires, size, session, httponly, secure) VALUES ('old', 'value', 'example.com', '/', 99999999999999, 5, 0, 0, 0);"_s));
    ASSERT_TRUE(database->executeCommand(versionSQL));
}

static constexpr auto version1TableSQL = "CREATE TABLE IF NOT EXISTS Cookie ("
    "  name TEXT NOT NULL,"
    "  value TEXT,"
    "  domain TEXT NOT NULL,"
    "  path TEXT NOT NULL,"
    "  expires INTEGER NOT NULL,"
    "  size INTEGER NOT NULL,"
    "  session INTEGER NOT NULL,"
    "  httponly INTEGER NOT NULL DEFAULT 0,"
    "  secure INTEGER NOT NULL DEFAULT 0,"
    "  lastupdated INTEGER NOT NULL DEFAULT CURRENT_TIMESTAMP, "
    "  UNIQUE(name, domain, path));"_s;

TEST_F(CurlCookies, SchemaVersion1IsMigrated)
{
    m_cookieJar = nullptr;
    auto path = cookieDatabasePath(m_cookieDirectory);
    FileSystem::deleteFile(path);
    createCookieDatabase(path, version1TableSQL, "PRAGMA user_version=1;"_s);

    Ref cookieJar = CookieJarDB::create(path);
    cookieJar->open();
    cookieJar->setAcceptPolicy(CookieAcceptPolicy::Always);

    // The migrated cookie is kept, with no SameSite policy.
    EXPECT_EQ(Cookie::SameSitePolicy::None, sameSiteOfStoredCookie(cookieJar, "old"_s));
    URL url { "http://example.com/"_s };
    EXPECT_TRUE(cookieJar->setCookie(url, url, "lax=1; SameSite=Lax; Max-Age=3600"_s, CookieJarDB::Source::Network));
    EXPECT_EQ(Cookie::SameSitePolicy::Lax, sameSiteOfStoredCookie(cookieJar, "lax"_s));
    EXPECT_EQ((Vector<String> { "old"_s }), namesOfCookiesFound(cookieJar, crossSiteRequest(false, true)));
}

TEST_F(CurlCookies, UnsupportedSchemaVersionIsRecreated)
{
    m_cookieJar = nullptr;
    auto path = cookieDatabasePath(m_cookieDirectory);
    FileSystem::deleteFile(path);
    createCookieDatabase(path, version1TableSQL, "PRAGMA user_version=3;"_s);

    Ref cookieJar = CookieJarDB::create(path);
    cookieJar->open();
    cookieJar->setAcceptPolicy(CookieAcceptPolicy::Always);

    EXPECT_TRUE(cookieJar->getAllCookies().isEmpty());
    URL url { "http://example.com/"_s };
    EXPECT_TRUE(cookieJar->setCookie(url, url, "lax=1; SameSite=Lax"_s, CookieJarDB::Source::Network));
    EXPECT_EQ(Cookie::SameSitePolicy::Lax, sameSiteOfStoredCookie(cookieJar, "lax"_s));
}

TEST_F(CurlCookies, CurrentVersionWithoutTheSameSiteColumnIsRecreated)
{
    m_cookieJar = nullptr;
    auto path = cookieDatabasePath(m_cookieDirectory);
    FileSystem::deleteFile(path);
    createCookieDatabase(path, version1TableSQL, "PRAGMA user_version=2;"_s);

    Ref cookieJar = CookieJarDB::create(path);
    cookieJar->open();
    cookieJar->setAcceptPolicy(CookieAcceptPolicy::Always);

    EXPECT_TRUE(cookieJar->getAllCookies().isEmpty());
    URL url { "http://example.com/"_s };
    EXPECT_TRUE(cookieJar->setCookie(url, url, "lax=1; SameSite=Lax"_s, CookieJarDB::Source::Network));
}

TEST_F(CurlCookies, FileThatIsNotADatabaseIsRecreated)
{
    m_cookieJar = nullptr;
    auto path = cookieDatabasePath(m_cookieDirectory);
    FileSystem::deleteFile(path);
    Vector<uint8_t> notADatabase(FillWith { }, 200, 'x');
    ASSERT_TRUE(FileSystem::overwriteEntireFile(path, notADatabase.span()));

    Ref cookieJar = CookieJarDB::create(path);
    cookieJar->open();
    cookieJar->setAcceptPolicy(CookieAcceptPolicy::Always);

    URL url { "http://example.com/"_s };
    EXPECT_TRUE(cookieJar->setCookie(url, url, "lax=1; SameSite=Lax"_s, CookieJarDB::Source::Network));
    EXPECT_EQ(Cookie::SameSitePolicy::Lax, sameSiteOfStoredCookie(cookieJar, "lax"_s));
}

// A cookie database that never opened reports every statement as failed (the C++ dereferenced a null statement).
TEST(CurlCookiesUnopened, DeleteForHostnameFails)
{
    Ref cookieJar = CookieJarDB::create(":memory:"_s);
    EXPECT_FALSE(cookieJar->deleteCookiesForHostname("example.com"_s, IncludeHttpOnlyCookies::Yes));
    EXPECT_FALSE(cookieJar->deleteCookiesForHostname("example.com"_s, IncludeHttpOnlyCookies::No));
}

}

}

#endif // USE(CURL)
