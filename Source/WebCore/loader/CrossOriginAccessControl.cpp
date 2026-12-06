/*
 * Copyright (C) 2008-2025 Apple Inc. All rights reserved.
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
 * THIS SOFTWARE IS PROVIDED BY APPLE INC. ``AS IS'' AND ANY
 * EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE
 * IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR
 * PURPOSE ARE DISCLAIMED.  IN NO EVENT SHALL APPLE INC. OR
 * CONTRIBUTORS BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL,
 * EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT LIMITED TO,
 * PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF USE, DATA, OR
 * PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON ANY THEORY
 * OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT
 * (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE
 * OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE. 
 *
 */

#include "config.h"
#include "CrossOriginAccessControl.h"

#include "CachedResourceRequest.h"
#include "CrossOriginEmbedderPolicy.h"
#include "CrossOriginPreflightResultCache.h"
#include "DocumentIsolationPolicy.h"
#include "DocumentLoader.h"
#include "DocumentPage.h"
#include "DocumentSecurityOrigin.h"
#include "HTTPHeaderNames.h"
#include "HTTPParsers.h"
#include "HTTPStatusCodes.h"
#include "LegacySchemeRegistry.h"
#include "OriginAccessPatterns.h"
#include "Page.h"
#include "ResourceRequest.h"
#include "SecurityOrigin.h"
#include "SecurityPolicy.h"
#include "WebCore-Swift.h"
#include <mutex>
#include <wtf/NeverDestroyed.h>
#include <wtf/RuntimeApplicationChecks.h>
#include <wtf/text/AtomString.h>
#include <wtf/text/MakeString.h>

namespace WebCore {

bool isSimpleCrossOriginAccessRequest(const String& method, const HTTPHeaderMap& headerMap)
{
    return crossOriginAccessControlIsSimpleRequest(method, headerMap);
}

void updateRequestReferrer(ResourceRequest& request, ReferrerPolicy referrerPolicy, const URL& outgoingReferrerURL, const OriginAccessPatterns& patterns)
{
    String newOutgoingReferrer = SecurityPolicy::generateReferrerHeader(referrerPolicy, request.url(), outgoingReferrerURL, patterns);
    if (newOutgoingReferrer.isEmpty())
        request.clearHTTPReferrer();
    else
        request.setHTTPReferrer(newOutgoingReferrer);
}

void updateRequestForAccessControl(ResourceRequest& request, SecurityOrigin& securityOrigin, StoredCredentialsPolicy storedCredentialsPolicy)
{
    request.removeCredentials();
    if (request.allowCookies())
        request.setAllowCookies(storedCredentialsPolicy == StoredCredentialsPolicy::Use);
    request.setHTTPOrigin(securityOrigin.toString());
}

ResourceRequest createAccessControlPreflightRequest(const ResourceRequest& request, SecurityOrigin& securityOrigin, const String& referrer, bool includeFetchMetadata)
{
    ResourceRequest preflightRequest { URL { request.url() } };
    static const double platformDefaultTimeout = 0;
    preflightRequest.setTimeoutInterval(platformDefaultTimeout);
    updateRequestForAccessControl(preflightRequest, securityOrigin, StoredCredentialsPolicy::DoNotUse);
    preflightRequest.setHTTPMethod("OPTIONS"_s);
    preflightRequest.setHTTPHeaderField(HTTPHeaderName::AccessControlRequestMethod, request.httpMethod());
    preflightRequest.setInternalPriority(request.internalPriority());
    preflightRequest.setFirstPartyForCookies(request.firstPartyForCookies());
    preflightRequest.setIsAppInitiated(request.isAppInitiated());
    if (!referrer.isNull())
        preflightRequest.setHTTPReferrer(referrer);

    if (auto requestHeaders = crossOriginAccessControlRequestHeadersValue(request.httpHeaderFields()); !requestHeaders.isNull())
        preflightRequest.setHTTPHeaderField(HTTPHeaderName::AccessControlRequestHeaders, requestHeaders);

    if (includeFetchMetadata) {
        Ref requestOrigin = SecurityOrigin::create(request.url());
        if (requestOrigin->isPotentiallyTrustworthy()) {
            preflightRequest.setHTTPHeaderField(HTTPHeaderName::SecFetchMode, "cors"_s);
            preflightRequest.setHTTPHeaderField(HTTPHeaderName::SecFetchDest, "empty"_s);

            if (securityOrigin.isSameOriginAs(requestOrigin))
                preflightRequest.addHTTPHeaderField(HTTPHeaderName::SecFetchSite, "same-origin"_s);
            else if (securityOrigin.isSameSiteAs(requestOrigin))
                preflightRequest.addHTTPHeaderField(HTTPHeaderName::SecFetchSite, "same-site"_s);
            else
                preflightRequest.addHTTPHeaderField(HTTPHeaderName::SecFetchSite, "cross-site"_s);
        }
    }

    return preflightRequest;
}

// https://fetch.spec.whatwg.org/#http-network-or-cache-fetch, step 8.3.
StoredCredentialsPolicy storedCredentialsPolicyForCredentialsMode(FetchOptions::Credentials credentials, ResourceResponse::Tainting responseTainting)
{
    switch (credentials) {
    case FetchOptions::Credentials::Include:
        return StoredCredentialsPolicy::Use;
    case FetchOptions::Credentials::SameOrigin:
        if (responseTainting == ResourceResponse::Tainting::Basic)
            return StoredCredentialsPolicy::Use;
        break;
    case FetchOptions::Credentials::Omit:
        break;
    }
    return StoredCredentialsPolicy::DoNotUse;
}

// https://html.spec.whatwg.org/multipage/urls-and-fetching.html#create-a-potential-cors-request
CachedResourceRequest createPotentialAccessControlRequest(ResourceRequest&& request, ResourceLoaderOptions&& options, Document& document, const String& crossOriginAttribute, SameOriginFlag sameOriginFlag)
{
    ASSERT(options.mode == FetchOptions::Mode::NoCors);
    if (!crossOriginAttribute.isNull())
        options.mode = FetchOptions::Mode::Cors;
    else if (sameOriginFlag == SameOriginFlag::Yes)
        options.mode = FetchOptions::Mode::SameOrigin;

    if (options.mode != FetchOptions::Mode::NoCors) {
        if (RefPtr page = document.page()) {
            if (page->shouldDisableCorsForRequestTo(request.url()))
                options.mode = FetchOptions::Mode::NoCors;
        }
    }

    if (RefPtr documentLoader = document.loader())
        request.setIsAppInitiated(documentLoader->lastNavigationWasAppInitiated());

    if (crossOriginAttribute.isNull()) {
        CachedResourceRequest cachedRequest { WTF::move(request), WTF::move(options) };
        cachedRequest.setOrigin(document.securityOrigin());
        return cachedRequest;
    }

    FetchOptions::Credentials credentials = equalLettersIgnoringASCIICase(crossOriginAttribute, "omit"_s)
        ? FetchOptions::Credentials::Omit : equalLettersIgnoringASCIICase(crossOriginAttribute, "use-credentials"_s)
        ? FetchOptions::Credentials::Include : FetchOptions::Credentials::SameOrigin;
    options.credentials = credentials;
    auto responseTainting = protect(document.securityOrigin())->canRequest(request.url(), OriginAccessPatternsForWebProcess::singleton()) ? ResourceResponse::Tainting::Basic : ResourceResponse::Tainting::Cors;
    options.storedCredentialsPolicy = storedCredentialsPolicyForCredentialsMode(credentials, responseTainting);

    auto storedCredentialsPolicy = options.storedCredentialsPolicy;
    CachedResourceRequest cachedRequest { WTF::move(request), WTF::move(options) };
    updateRequestForAccessControl(cachedRequest.resourceRequest(), protect(document.securityOrigin()).get(), storedCredentialsPolicy);
    return cachedRequest;
}

String validateCrossOriginRedirectionURL(const URL& redirectURL)
{
    if (!LegacySchemeRegistry::shouldTreatURLSchemeAsCORSEnabled(redirectURL.protocol()))
        return "not allowed to follow a cross-origin CORS redirection with non CORS scheme"_s;

    if (redirectURL.hasCredentials())
        return makeString("redirection URL "_s, redirectURL.string(), " has credentials"_s);

    return { };
}

OptionSet<HTTPHeadersToKeepFromCleaning> httpHeadersToKeepFromCleaning(const HTTPHeaderMap& headers)
{
    return OptionSet<HTTPHeadersToKeepFromCleaning>::fromRaw(crossOriginAccessControlHeadersToKeep(headers));
}

void cleanHTTPRequestHeadersForAccessControl(ResourceRequest& request, OptionSet<HTTPHeadersToKeepFromCleaning> headersToKeep)
{
    // Remove headers that may have been added by the network layer that cause access control to fail.
    if (!headersToKeep.contains(HTTPHeadersToKeepFromCleaning::ContentType)) {
        auto contentType = request.httpContentType();
        if (!contentType.isNull() && !isCrossOriginSafeRequestHeader(HTTPHeaderName::ContentType, contentType))
            request.clearHTTPContentType();
    }

    if (!headersToKeep.contains(HTTPHeadersToKeepFromCleaning::AcceptEncoding))
        request.clearHTTPAcceptEncoding();
    if (!headersToKeep.contains(HTTPHeadersToKeepFromCleaning::CacheControl))
        request.removeHTTPHeaderField(HTTPHeaderName::CacheControl);
    if (!headersToKeep.contains(HTTPHeadersToKeepFromCleaning::Origin))
        request.clearHTTPOrigin();
    if (!headersToKeep.contains(HTTPHeadersToKeepFromCleaning::Pragma))
        request.removeHTTPHeaderField(HTTPHeaderName::Pragma);
    if (!headersToKeep.contains(HTTPHeadersToKeepFromCleaning::Referer))
        request.clearHTTPReferrer();
    if (!headersToKeep.contains(HTTPHeadersToKeepFromCleaning::UserAgent))
        request.clearHTTPUserAgent();

    request.removeHTTPHeaderField(HTTPHeaderName::SecFetchDest);
    request.removeHTTPHeaderField(HTTPHeaderName::SecFetchMode);
    request.removeHTTPHeaderField(HTTPHeaderName::SecFetchSite);
}

CrossOriginAccessControlCheckDisabler& CrossOriginAccessControlCheckDisabler::singleton()
{
    ASSERT(!isInNetworkProcess());
    static NeverDestroyed<CrossOriginAccessControlCheckDisabler> disabler;
    return disabler.get();
}

void CrossOriginAccessControlCheckDisabler::setCrossOriginAccessControlCheckEnabled(bool enabled)
{
    ASSERT(!isInNetworkProcess());
    m_accessControlCheckEnabled = enabled;
}

bool CrossOriginAccessControlCheckDisabler::crossOriginAccessControlCheckEnabled() const
{
    ASSERT(!isInNetworkProcess());
    return m_accessControlCheckEnabled;
}

static CrossOriginAccessControlCheck checkFromDisabler(const CrossOriginAccessControlCheckDisabler* checkDisabler)
{
    return checkDisabler && !checkDisabler->crossOriginAccessControlCheckEnabled() ? CrossOriginAccessControlCheck::Disabled : CrossOriginAccessControlCheck::Enabled;
}

std::expected<void, String> passesAccessControlCheck(const ResourceResponse& response, StoredCredentialsPolicy storedCredentialsPolicy, const SecurityOrigin& securityOrigin, const CrossOriginAccessControlCheckDisabler* checkDisabler)
{
    return passesAccessControlCheck(response, storedCredentialsPolicy, securityOrigin.toString(), checkFromDisabler(checkDisabler));
}

std::expected<void, String> passesAccessControlCheck(const ResourceResponse& response, StoredCredentialsPolicy storedCredentialsPolicy, const String& securityOriginString, CrossOriginAccessControlCheck check)
{
    // A wildcard Access-Control-Allow-Origin can not be used if credentials are to be sent,
    // even with Access-Control-Allow-Credentials set to true.
    bool starAllowed = storedCredentialsPolicy == StoredCredentialsPolicy::DoNotUse;
    if (!starAllowed)
        starAllowed = check == CrossOriginAccessControlCheck::Disabled;
    if (auto message = crossOriginAccessControlCheckFailure(response.httpHeaderField(HTTPHeaderName::AccessControlAllowOrigin), storedCredentialsPolicy == StoredCredentialsPolicy::Use ? response.httpHeaderField(HTTPHeaderName::AccessControlAllowCredentials) : String(), response.httpStatusCode(), securityOriginString, starAllowed, storedCredentialsPolicy == StoredCredentialsPolicy::Use); !message.isNull())
        return makeUnexpected(WTF::move(message));
    return { };
}

std::expected<void, String> validatePreflightResponse(PAL::SessionID sessionID, const ResourceRequest& request, const ResourceResponse& response, StoredCredentialsPolicy storedCredentialsPolicy, const SecurityOrigin& topOrigin, const SecurityOrigin& securityOrigin, const CrossOriginAccessControlCheckDisabler* checkDisabler)
{
    return validatePreflightResponse(sessionID, request, response, storedCredentialsPolicy, topOrigin.data(), securityOrigin.data(), securityOrigin.toString(), checkFromDisabler(checkDisabler));
}

std::expected<void, String> validatePreflightResponse(PAL::SessionID sessionID, const ResourceRequest& request, const ResourceResponse& response, StoredCredentialsPolicy storedCredentialsPolicy, const SecurityOriginData& topOrigin, const SecurityOriginData& securityOrigin, const String& securityOriginString, CrossOriginAccessControlCheck check)
{
    if (!response.isSuccessful())
        return makeUnexpected(makeString("Preflight response is not successful. Status code: "_s, response.httpStatusCode()));

    auto accessControlCheckResult = passesAccessControlCheck(response, storedCredentialsPolicy, securityOriginString, check);
    if (!accessControlCheckResult)
        return accessControlCheckResult;

    auto result = CrossOriginPreflightResultCacheItem::create(storedCredentialsPolicy, response);
    if (!result.has_value())
        return makeUnexpected(WTF::move(result.error()));

    auto entry = WTF::move(result.value());
    auto errorDescription = entry->validateMethodAndHeaders(request.httpMethod(), request.httpHeaderFields());
    CrossOriginPreflightResultCache::singleton().appendEntry(sessionID, { topOrigin, securityOrigin, }, request.url(), entry.moveToUniquePtr());

    if (errorDescription)
        return makeUnexpected(WTF::move(*errorDescription));

    return { };
}

// https://fetch.spec.whatwg.org/#cross-origin-resource-policy-internal-check
static inline bool shouldCrossOriginResourcePolicyCancelLoad(CrossOriginEmbedderPolicyValue coep, DocumentIsolationPolicyValue documentIsolationPolicy, const SecurityOrigin& origin, bool isResponseNull, const URL& responseURL, const String& crossOriginResourcePolicyHeaderValue, IncludesCredentials requestIncludesCredentials, ForNavigation forNavigation, const OriginAccessPatterns& patterns)
{
    if (forNavigation == ForNavigation::Yes && coep == CrossOriginEmbedderPolicyValue::UnsafeNone)
        return false;

    if (isResponseNull || origin.canRequest(responseURL, patterns))
        return false;

    auto policy = parseCrossOriginResourcePolicyHeader(crossOriginResourcePolicyHeaderValue);

    // https://fetch.spec.whatwg.org/#cross-origin-resource-policy-internal-check (step 4).
    if (policy == CrossOriginResourcePolicy::None || policy == CrossOriginResourcePolicy::Invalid) {
        if (coep == CrossOriginEmbedderPolicyValue::RequireCORP || documentIsolationPolicy == DocumentIsolationPolicyValue::IsolateAndRequireCORP)
            return true;
        if (coep == CrossOriginEmbedderPolicyValue::Credentialless && (requestIncludesCredentials == IncludesCredentials::Yes || forNavigation == ForNavigation::Yes))
            return true;
        if (documentIsolationPolicy == DocumentIsolationPolicyValue::IsolateAndCredentialless && requestIncludesCredentials == IncludesCredentials::Yes)
            return true;
    }

    if (policy == CrossOriginResourcePolicy::SameOrigin)
        return true;

    if (policy == CrossOriginResourcePolicy::SameSite) {
        if (origin.isOpaque())
            return true;
        if (!RegistrableDomain::uncheckedCreateFromHost(origin.host()).matches(responseURL))
            return true;
        if (origin.protocol() == "http"_s && responseURL.protocol() == "https"_s)
            return true;
    }

    return false;
}

std::optional<ResourceError> validateCrossOriginResourcePolicy(CrossOriginEmbedderPolicyValue coep, DocumentIsolationPolicyValue documentIsolationPolicy, const SecurityOrigin& origin, const URL& requestURL, bool isResponseNull, const URL& responseURL, const String& crossOriginResourcePolicyHeaderValue, IncludesCredentials requestIncludesCredentials, ForNavigation forNavigation, const OriginAccessPatterns& patterns)
{
    if (shouldCrossOriginResourcePolicyCancelLoad(coep, documentIsolationPolicy, origin, isResponseNull, responseURL, crossOriginResourcePolicyHeaderValue, requestIncludesCredentials, forNavigation, patterns))
        return ResourceError { errorDomainWebKitInternal, 0, requestURL, makeString("Cancelled load to "_s, responseURL.stringCenterEllipsizedToLength(), " because it violates the resource's Cross-Origin-Resource-Policy response header."_s), ResourceError::Type::AccessControl };
    return std::nullopt;
}

std::optional<ResourceError> validateCrossOriginResourcePolicy(CrossOriginEmbedderPolicyValue coep, DocumentIsolationPolicyValue documentIsolationPolicy, const SecurityOrigin& origin, const URL& requestURL, const ResourceResponse& response, ForNavigation forNavigation, const OriginAccessPatterns& patterns)
{
    bool isReponseNull = response.isNull();
    String crossOriginResourcePolicyHeaderValue = isReponseNull ? nullString() : response.httpHeaderField(HTTPHeaderName::CrossOriginResourcePolicy);
    URL responseURL = isReponseNull ? URL { } : response.url();
    return validateCrossOriginResourcePolicy(coep, documentIsolationPolicy, origin, requestURL, isReponseNull, responseURL, crossOriginResourcePolicyHeaderValue, response.requestIncludesCredentials(), forNavigation, patterns);
}

std::optional<ResourceError> performCrossOriginResourcePolicyCheck(const CrossOriginEmbedderPolicy& embedderPolicy, const DocumentIsolationPolicy& documentIsolationPolicy, const SecurityOrigin& origin, const URL& requestURL, const ResourceResponse& response, ForNavigation forNavigation, const OriginAccessPatterns& patterns, const CORPViolationReportContext* reportContext)
{
    bool isResponseNull = response.isNull();
    String crossOriginResourcePolicyHeaderValue = isResponseNull ? nullString() : response.httpHeaderField(HTTPHeaderName::CrossOriginResourcePolicy);
    URL responseURL = isResponseNull ? URL { } : response.url();
    return performCrossOriginResourcePolicyCheck(embedderPolicy, documentIsolationPolicy, origin, requestURL, isResponseNull, responseURL, crossOriginResourcePolicyHeaderValue, response.requestIncludesCredentials(), forNavigation, patterns, reportContext);
}

std::optional<ResourceError> performCrossOriginResourcePolicyCheck(const CrossOriginEmbedderPolicy& embedderPolicy, const DocumentIsolationPolicy& documentIsolationPolicy, const SecurityOrigin& origin, const URL& requestURL, bool isResponseNull, const URL& responseURL, const String& crossOriginResourcePolicyHeaderValue, IncludesCredentials requestIncludesCredentials, ForNavigation forNavigation, const OriginAccessPatterns& patterns, const CORPViolationReportContext* reportContext)
{
    auto check = [&](CrossOriginEmbedderPolicyValue embedderPolicyValue, DocumentIsolationPolicyValue documentIsolationPolicyValue) {
        return validateCrossOriginResourcePolicy(embedderPolicyValue, documentIsolationPolicyValue, origin, requestURL, isResponseNull, responseURL, crossOriginResourcePolicyHeaderValue, requestIncludesCredentials, forNavigation, patterns);
    };

    // A response that is blocked without either policy is not reported.
    if (auto error = check(CrossOriginEmbedderPolicyValue::UnsafeNone, DocumentIsolationPolicyValue::None))
        return error;

    if (reportContext) {
        if (embedderPolicy.reportOnlyValue != CrossOriginEmbedderPolicyValue::UnsafeNone && check(embedderPolicy.reportOnlyValue, DocumentIsolationPolicyValue::None))
            sendCOEPCORPViolation(reportContext->client, reportContext->contextURL, embedderPolicy.reportOnlyReportingEndpoint, COEPDisposition::Reporting, reportContext->destination, reportContext->blockedURL);
        if (documentIsolationPolicy.reportOnlyValue != DocumentIsolationPolicyValue::None && check(CrossOriginEmbedderPolicyValue::UnsafeNone, documentIsolationPolicy.reportOnlyValue))
            sendDocumentIsolationPolicyCORPViolation(reportContext->client, reportContext->contextURL, documentIsolationPolicy.reportOnlyReportingEndpoint, COEPDisposition::Reporting, reportContext->destination, reportContext->blockedURL);
    }

    // A response that both policies block gets a report for each.
    std::optional<ResourceError> error;
    if (embedderPolicy.value != CrossOriginEmbedderPolicyValue::UnsafeNone) {
        error = check(embedderPolicy.value, DocumentIsolationPolicyValue::None);
        if (error && reportContext)
            sendCOEPCORPViolation(reportContext->client, reportContext->contextURL, embedderPolicy.reportingEndpoint, COEPDisposition::Enforce, reportContext->destination, reportContext->blockedURL);
    }
    if (documentIsolationPolicy.value != DocumentIsolationPolicyValue::None) {
        if (auto documentIsolationPolicyError = check(CrossOriginEmbedderPolicyValue::UnsafeNone, documentIsolationPolicy.value)) {
            if (reportContext)
                sendDocumentIsolationPolicyCORPViolation(reportContext->client, reportContext->contextURL, documentIsolationPolicy.reportingEndpoint, COEPDisposition::Enforce, reportContext->destination, reportContext->blockedURL);
            if (!error)
                error = WTF::move(documentIsolationPolicyError);
        }
    }
    return error;
}

std::optional<ResourceError> validateRangeRequestedFlag(const ResourceRequest& request, const ResourceResponse& response)
{
    if (response.isRangeRequested() && isHttpRangeStatus(response.httpStatusCode()) && response.type() == ResourceResponse::Type::Opaque && !request.hasHTTPHeaderField(HTTPHeaderName::Range))
        return ResourceError({ }, 0, response.url(), { }, ResourceError::Type::General);
    return std::nullopt;
}

} // namespace WebCore
