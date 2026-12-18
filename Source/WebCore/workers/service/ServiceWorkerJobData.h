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

#include <WebCore/ScriptExecutionContextIdentifier.h>
#include <WebCore/SecurityOriginData.h>
#include <WebCore/ServiceWorkerJobDataIdentifier.h>
#include <WebCore/ServiceWorkerJobType.h>
#include <WebCore/ServiceWorkerRegistrationKey.h>
#include <WebCore/ServiceWorkerRegistrationOptions.h>
#include <WebCore/ServiceWorkerTypes.h>
#include <wtf/URL.h>

namespace WebCore {

struct ServiceWorkerJobData {
    using Identifier = ServiceWorkerJobDataIdentifier;
    ServiceWorkerJobData(SWServerConnectionIdentifier connectionIdentifier, const ServiceWorkerOrClientIdentifier& localSourceContext)
        : sourceContext(localSourceContext)
        , m_identifier { connectionIdentifier, ServiceWorkerJobIdentifier::generate() }
    {
    }
    ServiceWorkerJobData(Identifier identifier, const ServiceWorkerOrClientIdentifier& localSourceContext)
        : sourceContext(localSourceContext)
        , m_identifier { identifier }
    {
    }
    ServiceWorkerJobData(WebCore::ServiceWorkerJobDataIdentifier&& identifier, URL&& scriptURL, URL&& clientCreationURL, WebCore::SecurityOriginData&& topOrigin, URL&& scopeURL, WebCore::ServiceWorkerOrClientIdentifier&& sourceContext, WebCore::WorkerType workerType, WebCore::ServiceWorkerJobType type, bool shouldBlockThirdPartyStorage, bool isFromServiceWorkerPage, std::optional<WebCore::ServiceWorkerRegistrationOptions>&& registrationOptions)
        : scriptURL(WTF::move(scriptURL))
        , clientCreationURL(WTF::move(clientCreationURL))
        , topOrigin(WTF::move(topOrigin))
        , scopeURL(WTF::move(scopeURL))
        , sourceContext(WTF::move(sourceContext))
        , workerType(workerType)
        , type(type)
        , shouldBlockThirdPartyStorage(shouldBlockThirdPartyStorage)
        , isFromServiceWorkerPage(isFromServiceWorkerPage)
        , registrationOptions(WTF::move(registrationOptions))
        , m_identifier(WTF::move(identifier))
    {
    }

    SWServerConnectionIdentifier connectionIdentifier() const { return m_identifier.connectionIdentifier; }

    NODELETE static bool areEquivalent(ServiceWorkerJobData, ServiceWorkerJobData);
    NODELETE bool isEquivalent(const ServiceWorkerJobData& job) const { return areEquivalent(*this, job); }
    std::optional<ScriptExecutionContextIdentifier> serviceWorkerPageIdentifier() const
    {
        if (isFromServiceWorkerPage && std::holds_alternative<ScriptExecutionContextIdentifier>(sourceContext))
            return std::get<ScriptExecutionContextIdentifier>(sourceContext);
        return std::nullopt;
    }

    URL scriptURL;
    URL clientCreationURL;
    SecurityOriginData topOrigin;
    URL scopeURL;
    std::optional<ServiceWorkerIdentifier> sourceServiceWorkerIdentifier() const
    {
        if (auto* id = std::get_if<ServiceWorkerIdentifier>(&sourceContext))
            return *id;
        return std::nullopt;
    }

    ServiceWorkerOrClientIdentifier sourceContext;
    WorkerType workerType;
    ServiceWorkerJobType type;
    bool shouldBlockThirdPartyStorage { true };
    bool isFromServiceWorkerPage { false };

    std::optional<ServiceWorkerRegistrationOptions> registrationOptions;

    Identifier identifier() const { return m_identifier; }
    ServiceWorkerRegistrationKey registrationKey() const
    {
        URL scope = scopeURL;
        scope.removeFragmentIdentifier();
        return { SecurityOriginData { topOrigin }, WTF::move(scope) };
    }
    static ServiceWorkerJobData isolatedCopyOf(ServiceWorkerJobData);
    ServiceWorkerJobData isolatedCopy() const { return isolatedCopyOf(*this); }

private:
    Identifier m_identifier;
};

} // namespace WebCore
