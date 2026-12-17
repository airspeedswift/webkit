/*
 * Copyright (C) 2018-2019 Apple Inc. All rights reserved.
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

#include "NetworkLoadForward.h"
#include "UserContentControllerIdentifier.h"
#include "WebPageProxyIdentifier.h"
#include <WebCore/ContentRuleListResults.h>
#include <WebCore/ContentSecurityPolicyResponseHeaders.h>
#include <WebCore/CrossOriginEmbedderPolicy.h>
#include <WebCore/DocumentIsolationPolicy.h>
#include <WebCore/FetchOptions.h>
#include <WebCore/NetworkLoadInformation.h>
#include <WebCore/ResourceError.h>
#include <WebCore/ResourceRequest.h>
#include <WebCore/ResourceResponse.h>
#include <WebCore/StoredCredentialsPolicy.h>
#include <WebCore/TimingAllowOrigin.h>
#include <pal/SessionID.h>
#include <wtf/RefCountable.h>
#include <wtf/RefCountedAndCanMakeWeakPtr.h>
#include <wtf/SwiftBridging.h>
#include <wtf/TZoneMalloc.h>
#include <wtf/Vector.h>
#include <wtf/WeakPtr.h>
#include <wtf/text/WTFString.h>

namespace WebCore {
class ContentSecurityPolicy;
class OriginAccessPatterns;
struct ContentSecurityPolicyClient;
class ResourceError;
class SecurityOrigin;
enum class AdvancedPrivacyProtections : uint16_t;
enum class ForNavigation : bool;
enum class PreflightPolicy : uint8_t;
enum class StoredCredentialsPolicy : uint8_t;
}

namespace WebKit {

class NetworkCORSPreflightChecker;
#ifndef __swift__
class NetworkLoadCheckerImpl;
#endif
class NetworkProcess;
class NetworkResourceLoader;
class NetworkSchemeRegistry;

using DocumentURL = URL;

// Each redirect's Timing-Allow-Origin values, so the whole chain can be judged once the destination is known.
using TimingAllowValues = Vector<String>;
using NavigationTimingAllowValuesList = Vector<TimingAllowValues>;

// Answers about the load's origin and a URL, from objects NetworkLoadCheckerImpl (NetworkLoadChecker.swift) does not
// hold, computed by NetworkLoadChecker for one call, and only where its C++ computed them.
struct CheckAnswers {
    URL url; // The URL a check's errors name: m_url on request calls, the request's URL on response calls.
    bool isSameOrigin { false };
    bool canRequest { false };
    bool isCORSEnabledScheme { true };
    bool canRequestPreviousURL { true }; // CORS redirects only: or the previous URL has the request's scheme, host and port.
    bool isCrossOriginRedirect { false }; // Redirects only: the redirect taints the request's origin.
    bool isRedirectSourceSameOrigin { true }; // CORS redirects only: the redirected request was to the origin.
    bool isLocationCORSEnabledScheme { true }; // CORS redirects only.
    URL location; // CORS redirects only: the redirect response's Location.
    URL originalURL; // Main frame loads only: the URL of the request before the check's steps changed it.
    bool hasParentOrigin { false }; // Response calls only.
    bool hasContentSecurityPolicy { false };
    bool checksContentRuleLists { false };
    bool requestHasRange { false }; // Response calls only.
    // Cross-origin CORS response calls only: the access control check's inputs.
    URL loadURL; // The URL the check's error names.
    String originString; // SecurityOrigin::toString() of the load's origin, "null" when it is opaque.
    bool checksAccessControl { true }; // False when the loader disabled the check.
};

// What NetworkLoadChecker runs next for a load check, with the objects NetworkLoadCheckerImpl does not hold. After each
// step but Done and UpdateForAccessControl, it calls the Impl's matching continueAfter member.
enum class CheckStep : uint8_t {
    Done,
    ContentRuleLists,
    ContentSecurityPolicy,
    OpaqueOrigin,
    Preflight,
    UpdateForAccessControl, // Terminal: the entry updates the request and completes the check with it.
};

// A load check's decision, made by NetworkLoadCheckerImpl and applied by NetworkLoadChecker: the request to load, or
// the error the load fails with when it is not null, and the step the entry runs next.
struct CheckDecision {
    WebCore::ResourceRequest request;
    WebCore::ResourceError error;
    CheckStep next { CheckStep::Done };
    WebCore::HTTPHeaderMap originalRequestHeaders; // Preflight only: the headers the preflight request is made with.
    bool isSyntheticRedirect { false }; // The entry completes with a redirection from the check's first request.
    bool followsRedirection { false }; // The entry moves on to the redirection's URL.
    WebCore::StoredCredentialsPolicy storedCredentialsPolicy { WebCore::StoredCredentialsPolicy::DoNotUse };
};

// The request after the content security policy upgraded it, and whether the policy allows it.
struct ContentSecurityPolicyCheck {
    WebCore::ResourceRequest request;
    bool isAllowed { false };
};

enum class ResponseCheckKind : uint8_t { None, CrossOriginResourcePolicy, ParentCrossOriginResourcePolicy };

// A check NetworkLoadChecker runs on a response, with the values of NetworkLoadCheckerImpl's it needs. The kind says
// whether a cross-origin resource policy check is for a navigation (the parent's) or not.
struct ResponseCheck {
    ResponseCheckKind kind { ResponseCheckKind::None };
    WebCore::CrossOriginEmbedderPolicy crossOriginEmbedderPolicy;
    WebCore::DocumentIsolationPolicy documentIsolationPolicy;
};

// A response as the load's client gets it, or the error the load fails with when it is not null, and the check the
// entry runs on it next.
struct ResourceResponseValidation {
    WebCore::ResourceResponse response;
    WebCore::ResourceError error;
    ResponseCheck next;
    bool failsTAOCheck { false }; // The entry marks the response's metrics, which Swift cannot write through their box.
    bool checksNavigationTimingAllowOrigin { false }; // The entry runs the navigation TAO check on these values.
    NavigationTimingAllowValuesList navigationTimingAllowValues;
};

class SWIFT_PRIVATE_FILEID("WebKit/NetworkLoadChecker.swift") NetworkLoadChecker : public RefCountedAndCanMakeWeakPtr<NetworkLoadChecker> {
    WTF_MAKE_TZONE_ALLOCATED(NetworkLoadChecker);
public:
    enum class LoadType : bool { MainFrame, Other };

    static Ref<NetworkLoadChecker> create(NetworkResourceLoader* networkResourceLoader, NetworkSchemeRegistry* schemeRegistry,
        WebCore::FetchOptions&& options, PAL::SessionID sessionID, std::optional<WebPageProxyIdentifier> webPageProxyID, WebCore::HTTPHeaderMap&& originalRequestHeaders,
        URL&& url, DocumentURL&& documentURL, RefPtr<WebCore::SecurityOrigin>&& sourceOrigin, RefPtr<WebCore::SecurityOrigin>&& topOrigin,
        RefPtr<WebCore::SecurityOrigin>&& parentOrigin, WebCore::PreflightPolicy preflightPolicy, String&& referrer, bool allowPrivacyProxy,
        OptionSet<WebCore::AdvancedPrivacyProtections> advancedPrivacyProtections, bool shouldCaptureExtraNetworkLoadMetrics = false, LoadType requestLoadType = LoadType::Other)
    {
        return adoptRef(*new NetworkLoadChecker(networkResourceLoader, schemeRegistry,
            WTF::move(options), sessionID, webPageProxyID, WTF::move(originalRequestHeaders),
            WTF::move(url), WTF::move(documentURL), WTF::move(sourceOrigin), WTF::move(topOrigin),
            WTF::move(parentOrigin), preflightPolicy, WTF::move(referrer), allowPrivacyProxy,
            advancedPrivacyProtections, shouldCaptureExtraNetworkLoadMetrics, requestLoadType));
    }

    ~NetworkLoadChecker();

    struct RedirectionTriplet {
        WebCore::ResourceRequest request;
        WebCore::ResourceRequest redirectRequest;
        WebCore::ResourceResponse redirectResponse;
    };

    using RequestOrRedirectionTripletOrError = Variant<WebCore::ResourceRequest, RedirectionTriplet, WebCore::ResourceError>;
    using ValidationHandler = CompletionHandler<void(RequestOrRedirectionTripletOrError&&)>;
    void check(WebCore::ResourceRequest&&, WebCore::ContentSecurityPolicyClient*, ValidationHandler&&);

    using RedirectionRequestOrError = std::expected<RedirectionTriplet, WebCore::ResourceError>;
    using RedirectionValidationHandler = CompletionHandler<void(RedirectionRequestOrError&&)>;
    void checkRedirection(WebCore::ResourceRequest&& request, WebCore::ResourceRequest&& redirectRequest, WebCore::ResourceResponse&& redirectResponse, WebCore::ContentSecurityPolicyClient*, RedirectionValidationHandler&&);

    WebCore::ResourceError validateResponse(const WebCore::ResourceRequest&, WebCore::ResourceResponse&);

    void setCSPResponseHeaders(WebCore::ContentSecurityPolicyResponseHeaders&& headers) { m_cspResponseHeaders = WTF::move(headers); }
    void setParentCrossOriginEmbedderPolicy(const WebCore::CrossOriginEmbedderPolicy&);
    void setCrossOriginEmbedderPolicy(const WebCore::CrossOriginEmbedderPolicy&);
    void setDocumentIsolationPolicy(const WebCore::DocumentIsolationPolicy&);
#if ENABLE(CONTENT_EXTENSIONS)
    void setContentExtensionController(URL&& mainDocumentURL, URL&& frameURL, std::optional<UserContentControllerIdentifier> identifier)
    {
        m_mainDocumentURL = WTF::move(mainDocumentURL);
        m_frameURL = WTF::move(frameURL);
        m_userContentControllerIdentifier = identifier;
    }
#endif


    const URL& url() const LIFETIME_BOUND { return m_url; }
    NODELETE WebCore::StoredCredentialsPolicy storedCredentialsPolicy() const;

    WebCore::NetworkLoadInformation takeNetworkLoadInformation();
    void storeRedirectionIfNeeded(const WebCore::ResourceRequest&, const WebCore::ResourceResponse&);

    void enableContentExtensionsCheck();

    WebCore::SecurityOrigin* origin() const LIFETIME_BOUND { return m_origin; }
    WebCore::SecurityOrigin* topOrigin() const LIFETIME_BOUND { return m_topOrigin; }

    const WebCore::FetchOptions& options() const LIFETIME_BOUND { return m_options; }

    bool timingAllowFailedFlag() const;
    bool navigationTAOCheckPassed() const;
    bool isSameOriginRequest() const;
    NODELETE bool crossOriginEmbedderPolicyAllowsCredentials() const;

private:
    NetworkLoadChecker(NetworkResourceLoader*, NetworkSchemeRegistry*, WebCore::FetchOptions&&, PAL::SessionID, std::optional<WebPageProxyIdentifier>, WebCore::HTTPHeaderMap&&, URL&&, DocumentURL&&,  RefPtr<WebCore::SecurityOrigin>&&, RefPtr<WebCore::SecurityOrigin>&& topOrigin, RefPtr<WebCore::SecurityOrigin>&& parentOrigin, WebCore::PreflightPolicy, String&& referrer, bool allowPrivacyProxy, OptionSet<WebCore::AdvancedPrivacyProtections>, bool shouldCaptureExtraNetworkLoadMetrics, LoadType requestLoadType);

    WebCore::ContentSecurityPolicy* contentSecurityPolicy();
    NODELETE const WebCore::OriginAccessPatterns& originAccessPatterns() const;
    bool isSameOrigin(URL, const WebCore::SecurityOrigin*) const;
    // NetworkLoadChecker.swift implements these, which read the load's origins.
    bool isCrossOriginRedirect(URL redirectURL) const;
    void makeOriginOpaque();
    WebCore::ResourceRequest updateForAccessControl(WebCore::ResourceRequest, WebCore::StoredCredentialsPolicy) const;
    bool passesNavigationTAOCheck(const NavigationTimingAllowValuesList&) const;
    bool canRequest(const WebCore::SecurityOrigin&, const URL&) const;
    bool isCORSEnabledScheme(const URL&) const;
    bool isChecking() const { return !!m_corsPreflightChecker; }
    bool isRedirected() const;

    // The Swift class, which Swift sees as an incomplete class of its own: a C++ declaration of the Swift class's
    // name would shadow it there.
#ifndef __swift__
    using Impl = NetworkLoadCheckerImpl;
#else
    class Impl;
#endif
    // The answers NetworkLoadCheckerImpl's calls take, each built only where the checker's C++ computed it.
    CheckAnswers urlAnswers();
    CheckAnswers requestAnswers(URL, URL originalURL, URL previousURL);
    // Runs the step a decision names, and completes the check when the decision is final.
    void applyDecision(CheckDecision&&, WebCore::ResourceRequest&& originalRequest, WebCore::ContentSecurityPolicyClient*, ValidationHandler&&);
    void runPreflight(WebCore::ResourceRequest&&, WebCore::HTTPHeaderMap&& originalRequestHeaders, WebCore::StoredCredentialsPolicy, ValidationHandler&&);
    WebCore::ResourceError runResponseCheck(const ResponseCheck&, const WebCore::ResourceResponse&);

    // The content security policy's check of a request, with the client check or checkRedirection was called with. It
    // stays C++: the client is abstract, which Swift cannot pass (12-06: the CSP checks stay on C++ entries).
    ContentSecurityPolicyCheck allowsByContentSecurityPolicy(WebCore::ResourceRequest);
    bool isAllowedByContentSecurityPolicy(const WebCore::ResourceRequest&);

    // FIXME: Remove this when Swift can read a std::optional result, and pass a reference to an abstract class.
    WebCore::ResourceError crossOriginResourcePolicyError(const WebCore::CrossOriginEmbedderPolicy&, const WebCore::DocumentIsolationPolicy&, const WebCore::SecurityOrigin& embedderOrigin, const WebCore::ResourceResponse&, WebCore::ForNavigation);
    // FIXME: Remove when Swift can write through a WTF::Box.
    static void setFailsTAOCheck(WebCore::ResourceResponse&);

#if ENABLE(CONTENT_EXTENSIONS)
    struct ContentExtensionResult {
        WebCore::ResourceRequest request;
        const WebCore::ContentRuleListResults& results;
    };
    using ContentExtensionResultOrError = std::expected<ContentExtensionResult, WebCore::ResourceError>;
    using ContentExtensionCallback = CompletionHandler<void(ContentExtensionResultOrError&&)>;
    void processContentRuleListsForLoad(WebCore::ResourceRequest&&, ContentExtensionCallback&&);
    bool shouldBlockForTrackingPolicy(const WebCore::ResourceRequest&);
#endif

    RefPtr<WebCore::SecurityOrigin> parentOrigin() const { return m_parentOrigin; }

    const WebCore::FetchOptions m_options;
    bool m_allowPrivacyProxy;
    OptionSet<WebCore::AdvancedPrivacyProtections> m_advancedPrivacyProtections;
    PAL::SessionID m_sessionID;
    Markable<WebPageProxyIdentifier> m_webPageProxyID;
    URL m_url;
    DocumentURL m_documentURL;
    RefPtr<WebCore::SecurityOrigin> m_origin;
    const RefPtr<WebCore::SecurityOrigin> m_topOrigin;
    const RefPtr<WebCore::SecurityOrigin> m_parentOrigin;
    std::optional<WebCore::ContentSecurityPolicyResponseHeaders> m_cspResponseHeaders;
#if ENABLE(CONTENT_EXTENSIONS)
    URL m_mainDocumentURL;
    URL m_frameURL;
    std::optional<UserContentControllerIdentifier> m_userContentControllerIdentifier;
#endif

    RefPtr<NetworkCORSPreflightChecker> m_corsPreflightChecker;
    const std::unique_ptr<WebCore::ContentSecurityPolicy> m_contentSecurityPolicy;
    URL m_previousURL;
    String m_referrer;
    // The client of the check or checkRedirection call that is running, which the content security policy reports to.
    WebCore::ContentSecurityPolicyClient* m_cspClient { nullptr };

    LoadType m_requestLoadType;
    const RefPtr<NetworkSchemeRegistry> m_schemeRegistry;
    WeakPtr<NetworkResourceLoader> m_networkResourceLoader;

    std::unique_ptr<Impl, SwiftImplDeleter<Impl>> m_impl;
} DERIVED_CLASS_SWIFT_SHARED_REFERENCE(.ref, .deref);

}
