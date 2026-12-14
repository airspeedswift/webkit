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

#include "config.h"
#include "NetworkCORSPreflightChecker.h"

#include "AuthenticationChallengeDisposition.h"
#include "AuthenticationManager.h"
#include "NetworkLoadParameters.h"
#include "NetworkProcess.h"
#include "NetworkResourceLoader.h"
#include "NetworkSession.h"
#include "WebErrors.h"
#include "WebKit-Swift.h"
#include <WebCore/CrossOriginAccessControl.h>
#include <WebCore/SecurityOrigin.h>
#include <wtf/TZoneMallocInlines.h>

namespace WebKit {

using namespace WebCore;

static_assert(std::string_view(errorDomainWebKitInternal.characters(), errorDomainWebKitInternal.length()) == "WebKitInternal", "The domain NetworkCORSPreflightChecker.swift repeats");

WTF_MAKE_TZONE_ALLOCATED_IMPL(NetworkCORSPreflightChecker);

NetworkCORSPreflightChecker::NetworkCORSPreflightChecker(NetworkResourceLoader* networkResourceLoader, Parameters&& parameters, bool shouldCaptureExtraNetworkLoadMetrics, CompletionCallback&& completionCallback)
    : m_originalRequest(WTF::move(parameters.originalRequest))
    , m_sourceOrigin(WTF::move(parameters.sourceOrigin))
    , m_topOrigin(WTF::move(parameters.topOrigin))
    , m_referrer(WTF::move(parameters.referrer))
    , m_sessionID(parameters.sessionID)
    , m_webPageProxyID(parameters.webPageProxyID)
    , m_storedCredentialsPolicy(parameters.storedCredentialsPolicy)
    , m_includeFetchMetadata(parameters.includeFetchMetadata)
    , m_impl(new Impl(Impl::init(WTF::move(parameters.userAgent), parameters.allowPrivacyProxy, parameters.advancedPrivacyProtections, shouldCaptureExtraNetworkLoadMetrics)))
    , m_completionCallback(WTF::move(completionCallback))
    , m_networkResourceLoader(networkResourceLoader)
{
}

NetworkCORSPreflightChecker::~NetworkCORSPreflightChecker()
{
    if (RefPtr task = m_task) {
        ASSERT(task->client() == this);
        task->clearClient();
        task->cancel();
    }
    if (m_completionCallback)
        m_completionCallback(ResourceError { ResourceError::Type::Cancellation });
}

void NetworkCORSPreflightChecker::startPreflight()
{
    auto loadParameters = m_impl->loadParameters(createAccessControlPreflightRequest(m_originalRequest, m_sourceOrigin, m_referrer, m_includeFetchMetadata), m_webPageProxyID);
    CheckedPtr networkSession = NetworkProcess::singleton().networkSession(m_sessionID);
    if (!networkSession) {
        ASSERT_NOT_REACHED();
        return;
    }
    Ref task = NetworkDataTask::create(*networkSession, *this, loadParameters);
    m_task = task.copyRef();
    task->resume();
}

void NetworkCORSPreflightChecker::willPerformHTTPRedirection(ResourceResponse&& response, ResourceRequest&&, RedirectCompletionHandler&& completionHandler)
{
    auto error = m_impl->redirectionError(response, m_originalRequest.url());
    completionHandler({ });
    m_completionCallback(WTF::move(error));
}

void NetworkCORSPreflightChecker::didReceiveChallenge(AuthenticationChallenge&& challenge, NegotiatedLegacyTLS negotiatedLegacyTLS, ChallengeCompletionHandler&& completionHandler)
{
    auto scheme = challenge.protectionSpace().authenticationScheme();
    bool isTLSHandshake = m_impl->isTLSHandshake(scheme);
#if USE(GLIB)
    bool askUserForCredentials = scheme == ProtectionSpace::AuthenticationScheme::ClientCertificatePINRequested;
#else
    bool askUserForCredentials = false;
#endif
    if (!askUserForCredentials && !isTLSHandshake) {
        completionHandler(AuthenticationChallengeDisposition::UseCredential, { });
        return;
    }

    protect(NetworkProcess::singleton().authenticationManager())->didReceiveAuthenticationChallenge(m_sessionID, m_webPageProxyID, &m_topOrigin->data(), challenge, negotiatedLegacyTLS, WTF::move(completionHandler));
}

void NetworkCORSPreflightChecker::didReceiveResponse(ResourceResponse&& response, NegotiatedLegacyTLS, PrivateRelayed, ResponseCompletionHandler&& completionHandler)
{
    m_impl->didReceiveResponse(WTF::move(response));
    completionHandler(PolicyAction::Ignore);
    if (RefPtr task = std::exchange(m_task, nullptr)) {
        task->clearClient();
        task->cancel();
    }
    completePreflight({ });
}

void NetworkCORSPreflightChecker::didReceiveData(const SharedBuffer&)
{
    m_impl->didReceiveData();
}

void NetworkCORSPreflightChecker::didCompleteWithError(const ResourceError& preflightError, const NetworkLoadMetrics& metrics)
{
    m_impl->didComplete(metrics);
    completePreflight(ResourceError { preflightError });
}

void NetworkCORSPreflightChecker::completePreflight(ResourceError&& preflightError)
{
    if (!preflightError.isNull()) {
        m_completionCallback(m_impl->loadError(WTF::move(preflightError)));
        return;
    }
    RefPtr loader = m_networkResourceLoader;
    bool checksAccessControl = !loader || loader->parameters().crossOriginAccessControlCheckEnabled;
    m_completionCallback(m_impl->responseCheckError(m_sessionID, m_originalRequest, m_storedCredentialsPolicy, m_topOrigin->data(), m_sourceOrigin->data(), m_sourceOrigin->toString(), checksAccessControl));
}

void NetworkCORSPreflightChecker::didSendData(uint64_t, uint64_t)
{
}

void NetworkCORSPreflightChecker::wasBlocked()
{
    m_completionCallback(m_impl->wasBlocked(m_originalRequest.url()));
}

void NetworkCORSPreflightChecker::cannotShowURL()
{
    m_completionCallback(m_impl->cannotShowURL(m_originalRequest.url()));
}

void NetworkCORSPreflightChecker::wasBlockedByRestrictions()
{
    m_completionCallback(m_impl->wasBlockedByRestrictions(m_originalRequest.url()));
}

void NetworkCORSPreflightChecker::wasBlockedByDisabledFTP()
{
    m_completionCallback(ftpDisabledError(m_originalRequest));
}

NetworkTransactionInformation NetworkCORSPreflightChecker::takeInformation()
{
    return m_impl->takeInformation();
}

} // namespace WebKit
