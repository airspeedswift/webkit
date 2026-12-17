/*
 * Copyright (C) 2018-2025 Apple Inc. All rights reserved.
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
#include "NetworkLoadChecker.h"

#include "Download.h"
#include "Logging.h"
#include "NetworkCORSPreflightChecker.h"
#include "NetworkContentRuleListManager.h"
#include "NetworkOriginAccessPatterns.h"
#include "NetworkProcess.h"
#include "NetworkResourceLoader.h"
#include "NetworkSchemeRegistry.h"
#include "NetworkSession.h"
#include "WebKit-Swift.h"
#include "WebPageMessages.h"
#include <WebCore/ContentRuleListResults.h>
#include <WebCore/ContentSecurityPolicy.h>
#include <WebCore/CrossOriginAccessControl.h>
#include <WebCore/CrossOriginEmbedderPolicy.h>
#include <WebCore/CrossOriginPreflightResultCache.h>
#include <WebCore/LegacySchemeRegistry.h>
#include <WebCore/OriginAccessPatterns.h>
#include <WebCore/RegistrableDomain.h>
#include <WebCore/ResourceLoadInfo.h>
#include <wtf/Scope.h>
#include <wtf/TZoneMallocInlines.h>
#include <wtf/text/MakeString.h>

#define LOAD_CHECKER_RELEASE_LOG(fmt, ...) RELEASE_LOG(Network, "%p - NetworkLoadChecker::" fmt, this, ##__VA_ARGS__)
#define LOAD_CHECKER_RELEASE_LOG_WITH_THIS(thisPtr, fmt, ...) RELEASE_LOG(Network, "%p - NetworkLoadChecker::" fmt, thisPtr, ##__VA_ARGS__)

namespace WebKit {

using namespace WebCore;

WTF_MAKE_TZONE_ALLOCATED_IMPL(NetworkLoadChecker);

NetworkLoadChecker::NetworkLoadChecker(NetworkResourceLoader* networkResourceLoader, NetworkSchemeRegistry* schemeRegistry, FetchOptions&& options, PAL::SessionID sessionID, std::optional<WebPageProxyIdentifier> webPageProxyID, HTTPHeaderMap&& originalRequestHeaders, URL&& url, DocumentURL&& documentURL, RefPtr<SecurityOrigin>&& sourceOrigin, RefPtr<SecurityOrigin>&& topOrigin, RefPtr<SecurityOrigin>&& parentOrigin, PreflightPolicy preflightPolicy, String&& referrer, bool allowPrivacyProxy, OptionSet<AdvancedPrivacyProtections> advancedPrivacyProtections, bool shouldCaptureExtraNetworkLoadMetrics, LoadType requestLoadType)
    : m_options(WTF::move(options))
    , m_allowPrivacyProxy(allowPrivacyProxy)
    , m_advancedPrivacyProtections(advancedPrivacyProtections)
    , m_sessionID(sessionID)
    , m_webPageProxyID(webPageProxyID)
    , m_url(WTF::move(url))
    , m_documentURL(WTF::move(documentURL))
    , m_origin(WTF::move(sourceOrigin))
    , m_topOrigin(WTF::move(topOrigin))
    , m_parentOrigin(WTF::move(parentOrigin))
    , m_referrer(WTF::move(referrer))
    , m_requestLoadType(requestLoadType)
    , m_schemeRegistry(schemeRegistry)
    , m_networkResourceLoader(networkResourceLoader)
{
    if (m_requestLoadType == LoadType::MainFrame)
        m_origin = m_topOrigin;

    bool isSameOriginRequest = urlIsSameOrigin(m_url);
    m_impl = std::unique_ptr<Impl, SwiftImplDeleter<Impl>>(new Impl(Impl::init(m_options, preflightPolicy, shouldCaptureExtraNetworkLoadMetrics, m_requestLoadType == LoadType::MainFrame, WTF::move(originalRequestHeaders), m_origin ? m_origin->toString() : String { }, isSameOriginRequest)));
}

NetworkLoadChecker::~NetworkLoadChecker() = default;

void NetworkLoadChecker::setParentCrossOriginEmbedderPolicy(const CrossOriginEmbedderPolicy& parentCrossOriginEmbedderPolicy)
{
    m_impl->setParentCrossOriginEmbedderPolicy(parentCrossOriginEmbedderPolicy);
}

void NetworkLoadChecker::setCrossOriginEmbedderPolicy(const CrossOriginEmbedderPolicy& crossOriginEmbedderPolicy)
{
    m_impl->setCrossOriginEmbedderPolicy(crossOriginEmbedderPolicy);
}

void NetworkLoadChecker::setDocumentIsolationPolicy(const DocumentIsolationPolicy& documentIsolationPolicy)
{
    m_impl->setDocumentIsolationPolicy(documentIsolationPolicy);
}

StoredCredentialsPolicy NetworkLoadChecker::storedCredentialsPolicy() const
{
    return m_impl->getEffectiveStoredCredentialsPolicy();
}

bool NetworkLoadChecker::crossOriginEmbedderPolicyAllowsCredentials() const
{
    return m_impl->getCrossOriginEmbedderPolicyAllowsCredentials();
}

bool NetworkLoadChecker::timingAllowFailedFlag() const
{
    return m_impl->getFailedTimingAllowCheck();
}

bool NetworkLoadChecker::isSameOriginRequest() const
{
    return m_impl->isSameOrigin();
}

NetworkLoadInformation NetworkLoadChecker::takeNetworkLoadInformation()
{
    return m_impl->takeLoadInformation();
}

bool NetworkLoadChecker::canRequest(const SecurityOrigin& origin, const URL& url) const
{
    return origin.canRequest(url, originAccessPatterns());
}

// Every scheme is CORS enabled for a load with no scheme registry.
bool NetworkLoadChecker::isCORSEnabledScheme(const URL& url) const
{
    return !m_schemeRegistry || m_schemeRegistry->shouldTreatURLSchemeAsCORSEnabled(url.protocol());
}

const WebCore::OriginAccessPatterns& NetworkLoadChecker::originAccessPatterns() const
{
    if (m_networkResourceLoader)
        return m_networkResourceLoader->connectionToWebProcess().originAccessPatterns();
    return WebCore::EmptyOriginAccessPatterns::singleton();
}

static ResourceError accessControlError(const URL& url, String&& message)
{
    return ResourceError { String { }, 0, url, WTF::move(message), ResourceError::Type::AccessControl };
}

void NetworkLoadChecker::check(ResourceRequest&& request, ContentSecurityPolicyClient* client, NetworkLoadCheckHandler&& handler)
{
    ASSERT(!isChecking());
    m_cspClient = client;
    auto clearContentSecurityPolicyClient = makeScopeExit([&] { m_cspClient = nullptr; });
    m_impl->check(this, WTF::move(request), WTF::move(handler));
}

void NetworkLoadChecker::checkRedirection(ResourceRequest&& request, ResourceRequest&& redirectRequest, ResourceResponse&& redirectResponse, ContentSecurityPolicyClient* client, NetworkLoadCheckHandler&& handler)
{
    ASSERT(!isChecking());
    m_cspClient = client;
    auto clearContentSecurityPolicyClient = makeScopeExit([&] { m_cspClient = nullptr; });
    m_impl->checkRedirection(this, WTF::move(request), WTF::move(redirectRequest), WTF::move(redirectResponse), WTF::move(handler));
}

ResourceError NetworkLoadChecker::validateResponse(const ResourceRequest& request, ResourceResponse& response)
{
    auto validation = m_impl->validateResponse(this, request, WTF::move(response));
    response = WTF::move(validation.response);
    return WTF::move(validation.error);
}

URL NetworkLoadChecker::redirectLocation(const ResourceResponse& response)
{
    return URL(response.url(), response.httpHeaderField(HTTPHeaderName::Location));
}

bool NetworkLoadChecker::crossOriginAccessControlCheckEnabled() const
{
    RefPtr loader = m_networkResourceLoader.get();
    return !loader || loader->parameters().crossOriginAccessControlCheckEnabled;
}

bool NetworkLoadChecker::canSkipPreflight(const ResourceRequest& request, const HTTPHeaderMap& originalRequestHeaders, StoredCredentialsPolicy storedCredentialsPolicy) const
{
    if (!CrossOriginPreflightResultCache::singleton().canSkipPreflight(m_sessionID, { m_topOrigin->data(), m_origin->data() }, request.url(), storedCredentialsPolicy, request.httpMethod(), originalRequestHeaders))
        return false;
    LOAD_CHECKER_RELEASE_LOG("checkCORSRequestWithPreflight - preflight can be skipped thanks to cached result");
    return true;
}

void NetworkLoadChecker::startCORSPreflight(ResourceRequest request, HTTPHeaderMap originalRequestHeaders, StoredCredentialsPolicy storedCredentialsPolicy, bool capturesExtraNetworkLoadMetrics, NetworkLoadPreflightCompletionHandler&& callback)
{
    ASSERT(m_options.mode == FetchOptions::Mode::Cors);

    auto requestForPreflight = request;
    // We need to set header fields to the original request headers to correctly compute Access-Control-Request-Headers header value.
    requestForPreflight.setHTTPHeaderFields(WTF::move(originalRequestHeaders));
    NetworkCORSPreflightChecker::Parameters parameters = {
        WTF::move(requestForPreflight),
        *m_origin,
        *m_topOrigin,
        request.httpReferrer(),
        request.httpUserAgent(),
        m_sessionID,
        m_webPageProxyID,
        storedCredentialsPolicy,
        m_allowPrivacyProxy,
        m_advancedPrivacyProtections,
        request.hasHTTPHeaderField(HTTPHeaderName::SecFetchSite)
    };
    RefPtr networkResourceLoader = m_networkResourceLoader.get();
    m_corsPreflightChecker = NetworkCORSPreflightChecker::create(networkResourceLoader.get(), WTF::move(parameters), capturesExtraNetworkLoadMetrics, WTF::move(callback));
    protect(m_corsPreflightChecker)->startPreflight();
}

void NetworkLoadChecker::endPreflight()
{
    m_corsPreflightChecker = nullptr;
}

NetworkTransactionInformation NetworkLoadChecker::takePreflightInformation()
{
    return protect(m_corsPreflightChecker)->takeInformation();
}

ResourceError NetworkLoadChecker::crossOriginResourcePolicyError(const CrossOriginEmbedderPolicy& embedderCOEP, const DocumentIsolationPolicy& documentIsolationPolicy, bool isForNavigation, const ResourceResponse& response)
{
    RefPtr embedderOrigin = isForNavigation ? m_parentOrigin : m_origin;
    auto forNavigation = isForNavigation ? ForNavigation::Yes : ForNavigation::No;
    RefPtr loader = m_networkResourceLoader;
    if (!loader)
        return performCrossOriginResourcePolicyCheck(embedderCOEP, documentIsolationPolicy, *embedderOrigin, m_url, response, forNavigation, originAccessPatterns(), nullptr).value_or(ResourceError { });
    CORPViolationReportContext reportContext { *loader, loader->contextURLForReport(), loader->parameters().options.destination, loader->firstResponseURL() };
    return performCrossOriginResourcePolicyCheck(embedderCOEP, documentIsolationPolicy, *embedderOrigin, m_url, response, forNavigation, originAccessPatterns(), &reportContext).value_or(ResourceError { });
}

void NetworkLoadChecker::setFailsTAOCheck(ResourceResponse& response)
{
    if (auto metrics = response.takeNetworkLoadMetrics()) {
        metrics->failsTAOCheck = true;
        response.setDeprecatedNetworkLoadMetrics(WTF::move(metrics));
    }
}

#if ENABLE(CONTENT_EXTENSIONS)
static ContentExtensions::ResourceType contentExtensionResourceType(ResourceRequestRequester requester, FetchOptions::Destination destination)
{
    using ResourceType = ContentExtensions::ResourceType;

    switch (requester) {
    case ResourceRequestRequester::XHR:
    case ResourceRequestRequester::Fetch:
        return ResourceType::Fetch;
    case ResourceRequestRequester::Ping:
        return ResourceType::Ping;
    default:
        break;
    }

    switch (destination) {
    case FetchOptions::Destination::Document:
        return ResourceType::TopDocument;
    case FetchOptions::Destination::Iframe:
        return ResourceType::ChildDocument;
    case FetchOptions::Destination::Image:
        return ResourceType::Image;
    case FetchOptions::Destination::Style:
    case FetchOptions::Destination::Xslt:
        return ResourceType::StyleSheet;
    case FetchOptions::Destination::Json:
    case FetchOptions::Destination::Script:
    case FetchOptions::Destination::Text:
        return ResourceType::Script;
    case FetchOptions::Destination::Font:
        return ResourceType::Font;
    case FetchOptions::Destination::Audio:
    case FetchOptions::Destination::Track:
    case FetchOptions::Destination::Video:
        return ResourceType::Media;
    case FetchOptions::Destination::Report:
        return ResourceType::CSPReport;
    case FetchOptions::Destination::EmptyString:
    case FetchOptions::Destination::Audioworklet:
    case FetchOptions::Destination::CompressionDictionary:
    case FetchOptions::Destination::Embed:
    case FetchOptions::Destination::Environmentmap:
    case FetchOptions::Destination::Manifest:
    case FetchOptions::Destination::Model:
    case FetchOptions::Destination::Object:
    case FetchOptions::Destination::Paintworklet:
    case FetchOptions::Destination::Serviceworker:
    case FetchOptions::Destination::Sharedworker:
    case FetchOptions::Destination::Speculationrules:
    case FetchOptions::Destination::Worker:
        return ResourceType::Other;
    }

    ASSERT_NOT_REACHED();
    return ResourceType::Other;
}

bool NetworkLoadChecker::shouldBlockForTrackingPolicy(const ResourceRequest& request)
{
    if (!m_webPageProxyID)
        return false;

    RefPtr networkResourceLoader = m_networkResourceLoader.get();
    if (!networkResourceLoader)
        return false;

    auto& parameters = networkResourceLoader->parameters();
    if (parameters.isMainFrameNavigation)
        return false;

    Ref contentRuleListManager = NetworkProcess::singleton().networkContentRuleListManager();
    RefPtr ruleLists = contentRuleListManager->trackingPreventionRuleLists();
    if (!ruleLists)
        return false;

    CheckedPtr networkSession = NetworkProcess::singleton().networkSession(m_sessionID);
    if (!networkSession || !networkSession->isTrackingPreventionEnabled())
        return false;

    if (RefPtr topOrigin = parameters.topOrigin) {
        if (RegistrableDomain(request.url()).matches(topOrigin->data()))
            return false;
    }

    auto requestMethod = ContentExtensions::ResourceLoadInfo::readRequestMethod(request.httpMethod());
    auto resourceType = contentExtensionResourceType(request.requester(), m_options.destination);
    ContentExtensions::ContentExtensionsBackend backend { ruleLists.releaseNonNull() };
    if (!backend.shouldBlockLoad({ request.url(), m_mainDocumentURL, m_frameURL, resourceType, false, requestMethod }))
        return false;

    LOAD_CHECKER_RELEASE_LOG("shouldBlockForTrackingPolicy - Blocked by tracking protections");
    return true;
}
#endif // ENABLE(CONTENT_EXTENSIONS)

ContentSecurityPolicyCheck NetworkLoadChecker::allowsByContentSecurityPolicy(ResourceRequest request)
{
    if (isRedirected()) {
        auto type = m_options.mode == FetchOptions::Mode::Navigate ? ContentSecurityPolicy::InsecureRequestType::Navigation : ContentSecurityPolicy::InsecureRequestType::Load;
        CheckedPtr policy = contentSecurityPolicy();
        policy->upgradeInsecureRequestIfNeeded(request, type);
    }
    bool isAllowed = isAllowedByContentSecurityPolicy(request);
    return { WTF::move(request), isAllowed };
}

bool NetworkLoadChecker::isAllowedByContentSecurityPolicy(const ResourceRequest& request)
{
    CheckedPtr contentSecurityPolicy = this->contentSecurityPolicy();
    contentSecurityPolicy->setClient(m_cspClient);
    auto clearContentSecurityPolicyClient = makeScopeExit([&] {
        contentSecurityPolicy->setClient(nullptr);
    });

    auto preRedirectURL = m_networkResourceLoader ? m_networkResourceLoader->originalRequest().url() : URL();
    auto redirectResponseReceived = isRedirected() ? ContentSecurityPolicy::RedirectResponseReceived::Yes : ContentSecurityPolicy::RedirectResponseReceived::No;
    switch (m_options.destination) {
    case FetchOptions::Destination::Audioworklet:
    case FetchOptions::Destination::Paintworklet:
        return contentSecurityPolicy->allowScriptFromSource(request.url(), { }, redirectResponseReceived, preRedirectURL);
    case FetchOptions::Destination::Worker:
    case FetchOptions::Destination::Serviceworker:
    case FetchOptions::Destination::Sharedworker:
        return contentSecurityPolicy->allowWorkerFromSource(request.url(), { }, redirectResponseReceived, preRedirectURL);
    case FetchOptions::Destination::Text:
    case FetchOptions::Destination::Json:
    case FetchOptions::Destination::Script:
    case FetchOptions::Destination::Speculationrules:
        if (request.requester() == ResourceRequestRequester::ImportScripts && !contentSecurityPolicy->allowScriptFromSource(request.url(), { }, redirectResponseReceived, preRedirectURL))
            return false;
        // FIXME: Check CSP for non-importScripts() initiated loads.
        return true;
    case FetchOptions::Destination::CompressionDictionary:
    case FetchOptions::Destination::EmptyString:
        return contentSecurityPolicy->allowConnectToSource(request.url(), { }, redirectResponseReceived, preRedirectURL);
    case FetchOptions::Destination::Audio:
    case FetchOptions::Destination::Document:
    case FetchOptions::Destination::Embed:
    case FetchOptions::Destination::Environmentmap:
    case FetchOptions::Destination::Font:
    case FetchOptions::Destination::Image:
    case FetchOptions::Destination::Iframe:
    case FetchOptions::Destination::Manifest:
    case FetchOptions::Destination::Model:
    case FetchOptions::Destination::Object:
    case FetchOptions::Destination::Report:
    case FetchOptions::Destination::Style:
    case FetchOptions::Destination::Track:
    case FetchOptions::Destination::Video:
    case FetchOptions::Destination::Xslt:
        // FIXME: Check CSP for these destinations.
        return true;
    }
    ASSERT_NOT_REACHED();
    return true;
}

ContentSecurityPolicy* NetworkLoadChecker::contentSecurityPolicy()
{
    if (!m_contentSecurityPolicy && m_cspResponseHeaders) {
        // FIXME: Pass the URL of the protected resource instead of its origin.
        lazyInitialize(m_contentSecurityPolicy, makeUnique<ContentSecurityPolicy>(URL { protect(origin())->toRawString() }, nullptr, m_networkResourceLoader.get()));
        CheckedPtr checkedContentSecurityPolicy = m_contentSecurityPolicy.get();
        checkedContentSecurityPolicy->didReceiveHeaders(*m_cspResponseHeaders, String { m_referrer }, ContentSecurityPolicy::ReportParsingErrors::No);
        if (!m_documentURL.isEmpty())
            checkedContentSecurityPolicy->setDocumentURL(m_documentURL);
    }
    return m_contentSecurityPolicy.get();
}

#if ENABLE(CONTENT_EXTENSIONS)
void NetworkLoadChecker::checkContentRuleLists(ResourceRequest request, ContentRuleListsCheckHandler handler)
{
    processContentRuleListsForLoad(WTF::move(request), [weakThis = WeakPtr { *this }, handler = WTF::move(handler)](auto&& result) mutable {
        if (!result.has_value()) {
            ASSERT(result.error().isCancellation());
            handler(ContentRuleListsCheckResult { { }, WTF::move(result.error()) });
            return;
        }

        RefPtr protectedThis = weakThis;
        if (!protectedThis)
            return handler(ContentRuleListsCheckResult { { }, ResourceError { ResourceError::Type::Cancellation } });

        ResourceError blockingError;
        if (result.value().results.shouldBlock())
            blockingError = accessControlError(protectedThis->m_url, "Blocked by content extension"_s);
        else if (protectedThis->shouldBlockForTrackingPolicy(result.value().request))
            blockingError = accessControlError(protectedThis->m_url, "Blocked by tracking protections"_s);

        handler(ContentRuleListsCheckResult { WTF::move(result.value().request), WTF::move(blockingError) });
    });
}

void NetworkLoadChecker::processContentRuleListsForLoad(ResourceRequest&& request, ContentExtensionCallback&& callback)
{
    // FIXME: Enable content blockers for navigation loads.
    if (!m_impl->checksContentRuleLists() || !m_userContentControllerIdentifier || m_options.mode == FetchOptions::Mode::Navigate) {
        ContentRuleListResults results;
        callback(ContentExtensionResult { WTF::move(request), results });
        return;
    }

    protect(NetworkProcess::singleton().networkContentRuleListManager())->contentExtensionsBackend(*m_userContentControllerIdentifier, [weakThis = WeakPtr { *this }, request = WTF::move(request), callback = WTF::move(callback)](auto& backend) mutable {
        RefPtr protectedThis = weakThis.get();
        if (!protectedThis) {
            callback(makeUnexpected(ResourceError { ResourceError::Type::Cancellation }));
            return;
        }

        auto results = backend.processContentRuleListsForPingLoad(request.url(), protectedThis->m_mainDocumentURL, protectedThis->m_frameURL, request.httpMethod());
        WebCore::ContentExtensions::applyResultsToRequest(ContentRuleListResults { results }, nullptr, request);
        callback(ContentExtensionResult { WTF::move(request), results });
    });
}
#endif // ENABLE(CONTENT_EXTENSIONS)

void NetworkLoadChecker::enableContentExtensionsCheck()
{
    m_impl->enableContentExtensionsCheck();
}

bool NetworkLoadChecker::navigationTAOCheckPassed() const
{
    return m_impl->navigationTAOCheckPassed();
}

void NetworkLoadChecker::storeRedirectionIfNeeded(const ResourceRequest& request, const ResourceResponse& response)
{
    if (!m_impl->capturesExtraNetworkLoadMetrics())
        return;
    m_impl->storeRedirectionIfNeeded(request, response);
}

} // namespace WebKit

#undef LOAD_CHECKER_RELEASE_LOG
