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

#include <WebCore/CurlProxySettings.h>
#include <WebCore/CurlSwiftBoundary.h>
#include <wtf/URL.h>

using namespace WebCore;

namespace TestWebKitAPI {

namespace Curl {

static String proxyURL(ASCIILiteral url, String&& ignoreHosts = { })
{
    return CurlProxySettings { URL { url }, WTF::move(ignoreHosts) }.url();
}

TEST(CurlProxySettings, URLWithPort)
{
    EXPECT_EQ(proxyURL("http://proxy.example:3128"_s), "http://proxy.example:3128"_s);
    EXPECT_EQ(proxyURL("http://proxy.example"_s), "http://proxy.example:80"_s);
    EXPECT_EQ(proxyURL("http://proxy.example:80"_s), "http://proxy.example:80"_s);
    EXPECT_EQ(proxyURL("https://proxy.example"_s), "https://proxy.example:443"_s);
    EXPECT_EQ(proxyURL("http://[::1]:8080"_s), "http://[::1]:8080"_s);
    EXPECT_EQ(proxyURL("socks5://proxy.example"_s), "socks5://proxy.example:1080"_s);
    EXPECT_EQ(proxyURL("socks5h://proxy.example:1081"_s), "socks5h://proxy.example:1081"_s);
    EXPECT_EQ(proxyURL("socks4a://proxy.example"_s), "socks4a://proxy.example:1080"_s);
    EXPECT_EQ(proxyURL("SOCKS4://proxy.example"_s), "socks4://proxy.example:1080"_s);
}

TEST(CurlProxySettings, PortBounds)
{
    EXPECT_EQ(proxyURL("http://proxy.example:0"_s), "http://proxy.example:0"_s);
    EXPECT_EQ(proxyURL("http://proxy.example:1"_s), "http://proxy.example:1"_s);
    EXPECT_EQ(proxyURL("http://proxy.example:65535"_s), "http://proxy.example:65535"_s);
}

TEST(CurlProxySettings, NotAProxy)
{
    EXPECT_TRUE(proxyURL("ftp://proxy.example"_s).isEmpty());
    EXPECT_TRUE(proxyURL("socks://proxy.example"_s).isEmpty());
    EXPECT_TRUE(proxyURL("socks5:///path"_s).isEmpty());

    EXPECT_TRUE((CurlProxySettings { URL { "ftp://proxy.example"_s }, { } }).isEmpty());
    EXPECT_FALSE((CurlProxySettings { URL { "ftp://proxy.example"_s }, "localhost"_s }).isEmpty());
    EXPECT_FALSE((CurlProxySettings { URL { "http://proxy.example"_s }, { } }).isEmpty());
    EXPECT_FALSE(CurlProxySettings { CurlProxySettings::Mode::NoProxy }.isEmpty());
    EXPECT_TRUE(CurlProxySettings { CurlProxySettings::Mode::NoProxy }.url().isEmpty());
}

TEST(CurlProxySettings, UserPass)
{
    CurlProxySettings settings { URL { "http://proxy.example:3128"_s }, { } };
    settings.setUserPass("user"_s, "secret"_s);
    EXPECT_EQ(settings.url(), "http://user:secret@proxy.example:3128"_s);
    EXPECT_EQ(settings.user(), "user"_s);
    EXPECT_EQ(settings.password(), "secret"_s);

    settings.setUserPass(emptyString(), "secret"_s);
    EXPECT_EQ(settings.url(), "http://:secret@proxy.example:3128"_s);

    settings.setUserPass(emptyString(), emptyString());
    EXPECT_EQ(settings.url(), "http://proxy.example:3128"_s);

    CurlProxySettings socks { URL { "socks5://proxy.example"_s }, { } };
    socks.setUserPass("user"_s, emptyString());
    EXPECT_EQ(socks.url(), "socks5://user:@proxy.example:1080"_s);
}

TEST(CurlProxySettings, AuthMethod)
{
    CurlProxySettings settings { URL { "http://proxy.example"_s }, { } };
    EXPECT_EQ(settings.authMethod(), static_cast<long>(kCURLAUTH_ANY));

    auto authMethodFor = [&](unsigned long allowed) {
        settings.setAuthMethod(static_cast<long>(allowed));
        return settings.authMethod();
    };
    EXPECT_EQ(authMethodFor(CURLAUTH_ANY), static_cast<long>(CURLAUTH_NEGOTIATE));
    EXPECT_EQ(authMethodFor(CURLAUTH_DIGEST | CURLAUTH_NTLM | CURLAUTH_BASIC), static_cast<long>(CURLAUTH_DIGEST));
    EXPECT_EQ(authMethodFor(CURLAUTH_NTLM | CURLAUTH_BASIC), static_cast<long>(CURLAUTH_NTLM));
    EXPECT_EQ(authMethodFor(CURLAUTH_BASIC), static_cast<long>(CURLAUTH_BASIC));
    EXPECT_EQ(authMethodFor(CURLAUTH_NONE), static_cast<long>(CURLAUTH_NONE));
    EXPECT_EQ(authMethodFor(kCURLAUTH_DIGEST_IE), static_cast<long>(CURLAUTH_NONE));

    settings.setDefaultAuthMethod();
    EXPECT_EQ(settings.authMethod(), static_cast<long>(kCURLAUTH_ANY));
}

// A SOCKS proxy's URL with no port is given SOCKS' (1080); a scheme in neither the HTTP nor the SOCKS family names no
// proxy.
TEST(CurlProxySettings, SocksFamily)
{
    EXPECT_EQ(proxyURL("socks4://h"_s), "socks4://h:1080"_s);
    EXPECT_EQ(proxyURL("socks4a://h"_s), "socks4a://h:1080"_s);
    EXPECT_EQ(proxyURL("socks5://h"_s), "socks5://h:1080"_s);
    EXPECT_EQ(proxyURL("socks5h://h"_s), "socks5h://h:1080"_s);
    EXPECT_EQ(proxyURL("SOCKS5H://h"_s), "socks5h://h:1080"_s);
    for (auto url : { "socks://h"_s, "socks6://h"_s, "socks4b://h"_s })
        EXPECT_TRUE(proxyURL(url).isEmpty());
    EXPECT_EQ(proxyURL("http://h"_s), "http://h:80"_s);
    EXPECT_EQ(proxyURL("https://h"_s), "https://h:443"_s);
}

} // namespace Curl

} // namespace TestWebKitAPI

#endif // USE(CURL)
