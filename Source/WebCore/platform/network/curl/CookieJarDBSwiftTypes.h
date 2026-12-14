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

// What the curl back end's cookie database (CookieJarDB.swift) needs from C++ that Swift cannot spell itself: the
// containers it hands back to CookieJarDB.cpp, SQLite's result codes, and by-value forms of the calls that take a
// StringView, read a URL's StringView parts or take default arguments.

#include "Cookie.h"
#include "SQLiteDatabase.h"
#include "SQLiteStatement.h"
#include "SameSiteInfo.h"
#include <optional>
#include <sqlite3.h>
#include <wtf/HashSet.h>
#include <wtf/URL.h>
#include <wtf/Vector.h>
#include <wtf/text/StringHash.h>
#include <wtf/text/WTFString.h>

namespace WebCore {

using CurlCookieVector = Vector<Cookie>;
using CurlCookieDomainSet = HashSet<String>;
// searchCookies' httpOnly, secure and session filters: unset matches either value.
using CurlCookieQueryFlag = std::optional<bool>;

// searchCookies' result, or none: CookieJarDB.cpp makes its std::optional from this.
struct CurlCookieSearchResult {
    CurlCookieVector cookies;
    bool isValid { false };
};

inline constexpr int curlCookieSQLiteOK = SQLITE_OK;
inline constexpr int curlCookieSQLiteRow = SQLITE_ROW;
inline constexpr int curlCookieSQLiteDone = SQLITE_DONE;
inline constexpr int curlCookieSQLiteCorrupt = SQLITE_CORRUPT;
inline constexpr int curlCookieSQLiteError = SQLITE_ERROR;
inline constexpr int curlCookieSQLiteFormat = SQLITE_FORMAT;
inline constexpr int curlCookieSQLiteNotADatabase = SQLITE_NOTADB;

inline bool curlCookieOpenDatabase(SQLiteDatabase& database, const String& path) { return database.open(path); }
inline void curlCookieSetSynchronousNormal(SQLiteDatabase& database) { database.setSynchronous(SQLiteDatabase::SyncNormal); }

inline void curlCookieAppend(CurlCookieVector& cookies, const Cookie& cookie) { cookies.append(cookie); }
inline void curlCookieAddDomain(CurlCookieDomainSet& domains, const String& domain) { domains.add(domain); }
inline bool curlCookieHasExpires(const Cookie& cookie) { return !!cookie.expires; }
inline double curlCookieExpiresOrZero(const Cookie& cookie) { return cookie.expires.value_or(0.0); }

// The database stores Cookie::sameSite as its integer value, which CookieUtil.swift's constants name.
static_assert(!static_cast<int>(Cookie::SameSitePolicy::None));
static_assert(static_cast<int>(Cookie::SameSitePolicy::Lax) == 1);
static_assert(static_cast<int>(Cookie::SameSitePolicy::Strict) == 2);

// FIXME: Remove these when the Swift can spell Cookie::SameSitePolicy, a scoped enum nested in a class.
inline int curlCookieSameSite(const Cookie& cookie) { return static_cast<int>(cookie.sameSite); }
inline void curlCookieSetSameSite(Cookie& cookie, int sameSite) { cookie.sameSite = static_cast<Cookie::SameSitePolicy>(sameSite); }

// The parts of a URL the database reads, as Strings.
inline String curlCookieURLHost(const URL& url) { return url.host().toString(); }
inline String curlCookieURLPath(const URL& url) { return url.path().toString(); }
inline bool curlCookieURLIsEmpty(const URL& url) { return url.isEmpty(); }
inline URL curlCookieURLFromString(const String& string) { return URL({ }, string); }
inline bool curlCookieURLIsValid(const URL& url) { return url.isValid(); }

// The calls into WebCore CookieJarDB.cpp defines: RegistrableDomain::string() is LIFETIME_BOUND (Swift sees a pointer),
// and LOG_ERROR is a macro.
String curlCookieRegistrableDomain(const URL&);
void curlCookieLogError(const String&);

} // namespace WebCore
