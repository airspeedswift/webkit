/*
 * Copyright (C) 2018 Sony Interactive Entertainment Inc.
 *
 * Redistribution and use in source and binary forms, with or without
 * modification, are permitted provided that the following conditions
 * are met:
 * 1. Redistributions of source code must retain the above copyright
 * notice, this list of conditions and the following disclaimer.
 * 2. Redistributions in binary form must reproduce the above copyright
 * notice, this list of conditions and the following disclaimer in the
 * documentation and/or other materials provided with the distribution.
 *
 * THIS SOFTWARE IS PROVIDED BY APPLE INC. AND ITS CONTRIBUTORS ``AS IS'' AND ANY
 * EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE IMPLIED
 * WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR PURPOSE ARE
 * DISCLAIMED. IN NO EVENT SHALL APPLE INC. OR ITS CONTRIBUTORS BE LIABLE FOR ANY
 * DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES
 * (INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES;
 * LOSS OF USE, DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON
 * ANY THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT
 * (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE OF THIS
 * SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
 */


#include "config.h"
#include "CookieJarDB.h"

#if USE(CURL)

#include "CookieJarDBSwiftTypes.h"
#include "Logging.h"
#include "RegistrableDomain.h"
#include "SameSiteInfo.h"
#include "WebCore-Swift.h"
#include <wtf/TZoneMallocInlines.h>

namespace WebCore {

// CurlCookieDatabase's accept policy values.
static_assert(!static_cast<uint8_t>(CookieAcceptPolicy::Always));
static_assert(static_cast<uint8_t>(CookieAcceptPolicy::Never) == 1);
static_assert(static_cast<uint8_t>(CookieAcceptPolicy::OnlyFromMainDocumentDomain) == 2);
static_assert(static_cast<uint8_t>(CookieAcceptPolicy::ExclusivelyFromMainDocumentDomain) == 3);

struct CookieJarDBSwiftState {
    WTF_MAKE_STRUCT_TZONE_ALLOCATED(CookieJarDBSwiftState);

    explicit CookieJarDBSwiftState(const String& databasePath)
        : database(CurlCookieDatabase::init(String { databasePath }))
    {
    }

    CurlCookieDatabase database;
};

WTF_MAKE_STRUCT_TZONE_ALLOCATED_IMPL(CookieJarDBSwiftState);
WTF_MAKE_TZONE_ALLOCATED_IMPL(CookieJarDB);

CookieJarDB::CookieJarDB(const String& databasePath)
    : m_state(makeUnique<CookieJarDBSwiftState>(databasePath))
{
}

CookieJarDB::~CookieJarDB() = default;

void CookieJarDB::open()
{
    m_state->database.open();
}

bool CookieJarDB::isEnabled() const
{
    return m_state->database.isEnabled();
}

void CookieJarDB::setAcceptPolicy(CookieAcceptPolicy policy)
{
    m_state->database.setAcceptPolicy(static_cast<uint8_t>(policy));
}

CookieAcceptPolicy CookieJarDB::acceptPolicy() const
{
    return static_cast<CookieAcceptPolicy>(m_state->database.acceptPolicyRawValue());
}

HashSet<String> CookieJarDB::allDomains()
{
    return m_state->database.allDomains();
}

std::optional<Vector<Cookie>> CookieJarDB::searchCookies(const URL& firstParty, const SameSiteInfo& sameSiteInfo, const URL& requestUrl, const std::optional<bool>& httpOnly, const std::optional<bool>& secure, const std::optional<bool>& session)
{
    auto result = m_state->database.searchCookies(firstParty, sameSiteInfo, requestUrl, httpOnly, secure, session);
    if (!result.isValid)
        return std::nullopt;
    return WTF::move(result.cookies);
}

Vector<Cookie> CookieJarDB::getAllCookies()
{
    return m_state->database.getAllCookies();
}

bool CookieJarDB::setCookie(const URL& firstParty, const URL& url, const String& body, CookieJarDB::Source source, std::optional<Seconds> cappedLifetime)
{
    ASSERT(!cappedLifetime || *cappedLifetime >= 0_s);
    return m_state->database.setCookie(firstParty, url, body, source == Source::Script, !!cappedLifetime, cappedLifetime ? cappedLifetime->seconds() : 0);
}

bool CookieJarDB::setCookie(const Cookie& cookie)
{
    return m_state->database.setCookie(cookie);
}

bool CookieJarDB::deleteCookie(const String& url, const String& name)
{
    return m_state->database.deleteCookie(url, name);
}

bool CookieJarDB::deleteCookies(const String& url)
{
    return m_state->database.deleteCookies(url);
}

bool CookieJarDB::deleteCookiesForHostname(const String& hostname, IncludeHttpOnlyCookies includeHttpOnlyCookies)
{
    return m_state->database.deleteCookiesForHostname(hostname, includeHttpOnlyCookies == IncludeHttpOnlyCookies::Yes);
}

bool CookieJarDB::deleteAllCookies()
{
    return m_state->database.deleteAllCookies();
}

// The calls CookieJarDB.swift makes through CookieJarDBSwiftTypes.h: what Swift cannot spell itself.

String curlCookieRegistrableDomain(const URL& url)
{
    return RegistrableDomain { url }.string();
}

void curlCookieLogError(const String& message)
{
    LOG_ERROR("%s", makeUTF8CString(message));
    UNUSED_PARAM(message);
}

} // namespace WebCore

#endif // USE(CURL)
