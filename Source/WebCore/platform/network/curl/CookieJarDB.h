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


#pragma once

#include "Cookie.h"
#include "CookieJar.h"
#include <wtf/HashSet.h>
#include <wtf/Noncopyable.h>
#include <wtf/RefCounted.h>
#include <wtf/Seconds.h>
#include <wtf/TZoneMalloc.h>
#include <wtf/text/StringHash.h>
#include <wtf/text/WTFString.h>

namespace WebCore {

enum class CookieAcceptPolicy {
    Always,
    Never,
    OnlyFromMainDocumentDomain,
    ExclusivelyFromMainDocumentDomain
};

struct CookieJarDBSwiftState;

// The C++ callers' handle on the curl back end's cookie database, whose state and logic are Swift's
// (CurlCookieDatabase, CookieJarDB.swift). Each member forwards to it.
class CookieJarDB : public RefCounted<CookieJarDB> {
    WTF_MAKE_TZONE_ALLOCATED(CookieJarDB);
    WTF_MAKE_NONCOPYABLE(CookieJarDB);

public:
    static Ref<CookieJarDB> create(const String& databasePath) { return adoptRef(*new CookieJarDB(databasePath)); }

    enum class Source : uint8_t {
        Network,
        Script
    };

    WEBCORE_EXPORT void open();
    WEBCORE_EXPORT bool isEnabled() const;

    WEBCORE_EXPORT void setAcceptPolicy(CookieAcceptPolicy);
    WEBCORE_EXPORT CookieAcceptPolicy acceptPolicy() const;

    WEBCORE_EXPORT HashSet<String> allDomains();
    WEBCORE_EXPORT std::optional<Vector<Cookie>> searchCookies(const URL& firstParty, const SameSiteInfo&, const URL& requestUrl, const std::optional<bool>& httpOnly, const std::optional<bool>& secure, const std::optional<bool>& session);
    WEBCORE_EXPORT Vector<Cookie> getAllCookies();
    WEBCORE_EXPORT bool setCookie(const URL& firstParty, const URL&, const String& cookie, Source, std::optional<Seconds> cappedLifetime = std::nullopt);
    WEBCORE_EXPORT bool setCookie(const Cookie&);

    WEBCORE_EXPORT bool deleteCookie(const String& url, const String& name);
    WEBCORE_EXPORT bool deleteCookies(const String& url);
    WEBCORE_EXPORT bool deleteCookiesForHostname(const String& hostname, IncludeHttpOnlyCookies);
    WEBCORE_EXPORT bool deleteAllCookies();

    WEBCORE_EXPORT ~CookieJarDB();

private:
    WEBCORE_EXPORT CookieJarDB(const String& databasePath);

    const std::unique_ptr<CookieJarDBSwiftState> m_state;
};

} // namespace WebCore
