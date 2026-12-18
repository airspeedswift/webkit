/*
 * Copyright (C) 2017 Apple Inc. All rights reserved.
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

#include <WebCore/ClientOrigin.h>
#include <WebCore/SecurityOriginData.h>
#include <wtf/Hasher.h>
#include <wtf/URL.h>

namespace WebCore {

class SWIFT_PRIVATE_FILEID("WebCore/ServiceWorkerData.swift") ServiceWorkerRegistrationKey {
public:
    ServiceWorkerRegistrationKey() = default;
    ServiceWorkerRegistrationKey(SecurityOriginData topOrigin, URL scope)
        : m_topOrigin(WTF::move(topOrigin))
        , m_scope(WTF::move(scope))
    {
        ASSERT(!m_scope.hasFragmentIdentifier());
    }

    NODELETE WEBCORE_EXPORT static ServiceWorkerRegistrationKey emptyKey();

    friend bool operator==(const ServiceWorkerRegistrationKey&, const ServiceWorkerRegistrationKey&) = default;
    bool isEmpty() const { return *this == emptyKey(); }
    bool isMatching(const SecurityOriginData& topOrigin, const URL& clientURL) const
    {
        return originIsMatching(topOrigin, clientURL) && clientURL.string().startsWith(m_scope.string());
    }
    bool originIsMatching(const SecurityOriginData& topOrigin, const URL& clientURL) const
    {
        if (topOrigin != m_topOrigin)
            return false;

        return protocolHostAndPortAreEqual(clientURL, m_scope);
    }
    size_t scopeLength() const { return m_scope.string().length(); }

    ClientOrigin clientOrigin() const
    {
        return ClientOrigin { m_topOrigin, SecurityOriginData::fromURL(m_scope) };
    }
    const SecurityOriginData& topOrigin() const LIFETIME_BOUND { return m_topOrigin; }
    SecurityOriginData topOriginCopy() const { return m_topOrigin; }
    RegistrableDomain firstPartyForCookies() const
    {
        return RegistrableDomain::uncheckedCreateFromHost(m_topOrigin.host());
    }
    const URL& scope() const LIFETIME_BOUND { return m_scope; }
    URL scopeCopy() const { return m_scope; }
    void setScope(URL&& scope) { m_scope = WTF::move(scope); }

    bool relatesToOrigin(const SecurityOriginData& securityOrigin) const
    {
        if (m_topOrigin == securityOrigin)
            return true;

        return SecurityOriginData::fromURL(m_scope) == securityOrigin;
    }

    WEBCORE_EXPORT static ServiceWorkerRegistrationKey isolatedCopyOf(ServiceWorkerRegistrationKey);
    ServiceWorkerRegistrationKey isolatedCopy() const & { return isolatedCopyOf(*this); }
    ServiceWorkerRegistrationKey isolatedCopy() && { return isolatedCopyOf(WTF::move(*this)); }

    static String toDatabaseKey(ServiceWorkerRegistrationKey);
    String toDatabaseKey() const { return toDatabaseKey(*this); }
    WEBCORE_EXPORT static std::optional<ServiceWorkerRegistrationKey> fromDatabaseKey(String);

#if !LOG_DISABLED
    String loggingString() const
    {
        return makeString(m_topOrigin.debugString(), '-', m_scope.string());
    }
#endif

private:
    friend struct HashTraits<ServiceWorkerRegistrationKey>;

    SecurityOriginData m_topOrigin;
    URL m_scope;
};

using OptionalServiceWorkerRegistrationKey = std::optional<ServiceWorkerRegistrationKey>;

inline void add(Hasher& hasher, const ServiceWorkerRegistrationKey& key)
{
    add(hasher, key.topOrigin(), key.scope());
}

} // namespace WebCore

namespace WTF {

template<> struct HashTraits<WebCore::ServiceWorkerRegistrationKey> : GenericHashTraits<WebCore::ServiceWorkerRegistrationKey> {
    static WebCore::ServiceWorkerRegistrationKey emptyValue() { return WebCore::ServiceWorkerRegistrationKey::emptyKey(); }

    static void constructDeletedValue(WebCore::ServiceWorkerRegistrationKey& slot) { new (NotNull, &slot.m_topOrigin) WebCore::SecurityOriginData(HashTableDeletedValue); }
    static bool isDeletedValue(const WebCore::ServiceWorkerRegistrationKey& slot) { return slot.m_topOrigin.isHashTableDeletedValue(); }
};

} // namespace WTF
