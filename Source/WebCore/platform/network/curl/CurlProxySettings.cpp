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
#include "CurlProxySettings.h"

#if USE(CURL)

#include "WebCore-Swift.h"

namespace WebCore {

CurlProxySettings::CurlProxySettings(URL&& proxyUrl, String&& ignoreHosts)
    : m_mode(Mode::Custom)
    , m_url(WTF::move(proxyUrl))
    , m_ignoreHosts(WTF::move(ignoreHosts))
{
    if (m_url.protocol().isEmpty())
        m_url.setProtocol("http"_s);

    rebuildUrl();
}

// The proxy URL with its port and the authentication method are Swift's (CurlProxySettings.swift).
void CurlProxySettings::rebuildUrl()
{
    if (auto url = curlProxySerializedURL(m_url); !url.isNull())
        m_urlSerializedWithPort = WTF::move(url);
}

void CurlProxySettings::setUserPass(const String& user, const String& password)
{
    m_url.setUser(user);
    m_url.setPassword(password);

    rebuildUrl();
}

void CurlProxySettings::setAuthMethod(long authMethod)
{
    m_authMethod = curlProxyAuthMethod(authMethod);
}

CurlProxySettings::IPCData CurlProxySettings::toIPCData() const
{
    switch (m_mode) {
    case Mode::Default:
        return DefaultData { };
    case Mode::NoProxy:
        return NoProxyData { };
    case Mode::Custom:
        return CustomData { m_url, m_ignoreHosts };
    }
}

CurlProxySettings CurlProxySettings::fromIPCData(CurlProxySettings::IPCData&& ipcData)
{
    return WTF::switchOn(WTF::move(ipcData),
        [&] (DefaultData&&) {
            return CurlProxySettings { Mode::Default };
        },
        [&] (NoProxyData&&) {
            return CurlProxySettings { Mode::NoProxy };
        },
        [&] (CustomData&& customData) {
            return CurlProxySettings { WTF::move(customData.url), WTF::move(customData.ignoreHosts) };
        }
    );
}

}

#endif
