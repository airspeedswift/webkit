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

// The request after the content security policy upgraded it, and whether the policy allows it.
struct ContentSecurityPolicyCheck {
    WebCore::ResourceRequest request;
    bool isAllowed { false };
};

// A load check's result: the error the load fails with when it is not null, else a redirection of the request to
// the redirect request, and the redirect response that made it (isRedirection), else the request to load.
struct NetworkLoadCheckResult {
    WebCore::ResourceRequest request;
    WebCore::ResourceRequest redirectRequest;
    WebCore::ResourceResponse redirectResponse;
    WebCore::ResourceError error;
    bool isRedirection { false };
};
using NetworkLoadCheckHandler = CompletionHandler<void(NetworkLoadCheckResult&&)>;
using NetworkLoadCheckHandlerArgument = WTF::MoveOnlyArgument<NetworkLoadCheckHandler>;
// The handler of a CORS preflight, which Swift makes from a closure.
using NetworkLoadPreflightCompletionHandler = CompletionHandler<void(WebCore::ResourceError&&)>;

// A response as the load's client gets it, and the error the load fails with when it is not null.
struct ResourceResponseValidation {
    WebCore::ResourceResponse response;
    WebCore::ResourceError error;
};

#if ENABLE(CONTENT_EXTENSIONS)
// The request after the content rule lists ran on it, or the error the load fails with when it is not null.
struct ContentRuleListsCheckResult {
    WebCore::ResourceRequest request;
    WebCore::ResourceError error;
};
using ContentRuleListsCheckHandler = CompletionHandler<void(ContentRuleListsCheckResult&&)>;
#endif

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

    void check(WebCore::ResourceRequest&&, WebCore::ContentSecurityPolicyClient*, NetworkLoadCheckHandler&&);
    void checkRedirection(WebCore::ResourceRequest&& request, WebCore::ResourceRequest&& redirectRequest, WebCore::ResourceResponse&& redirectResponse, WebCore::ContentSecurityPolicyClient*, NetworkLoadCheckHandler&&);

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

public:
    // What NetworkLoadCheckerImpl (NetworkLoadChecker.swift) asks of the objects it does not hold: the origins, the
    // scheme registry, the content security policy and the CORS preflight. Swift implements the first six.
    bool isRedirected() const;
    bool urlIsSameOrigin(URL) const;
    bool originCanRequest(URL) const;
    bool isCrossOriginRedirect(URL redirectURL) const;
    void makeOriginOpaque();
    WebCore::ResourceRequest updateForAccessControl(WebCore::ResourceRequest, WebCore::StoredCredentialsPolicy) const;
    bool passesNavigationTAOCheck(const NavigationTimingAllowValuesList&) const;

    URL urlCopy() const { return m_url; }
    URL previousURLCopy() const { return m_previousURL; }
    void followRedirection(URL redirectURL) { m_previousURL = std::exchange(m_url, WTF::move(redirectURL)); }
    static URL redirectLocation(const WebCore::ResourceResponse&);
    bool isCORSEnabledScheme(const URL&) const;
    bool hasContentSecurityPolicy() { return !!contentSecurityPolicy(); }
    bool hasParentOrigin() const { return !!m_parentOrigin; }
    bool crossOriginAccessControlCheckEnabled() const;
    // The content security policy's check of a request, with the client check or checkRedirection was called with. It
    // stays C++: the client is abstract, which Swift cannot pass (12-06: the CSP checks stay on C++ entries).
    ContentSecurityPolicyCheck allowsByContentSecurityPolicy(WebCore::ResourceRequest);
    bool canRequest(const WebCore::SecurityOrigin&, const URL&) const;

    bool canSkipPreflight(const WebCore::ResourceRequest&, const WebCore::HTTPHeaderMap& originalRequestHeaders, WebCore::StoredCredentialsPolicy) const;
    void startCORSPreflight(WebCore::ResourceRequest request, WebCore::HTTPHeaderMap originalRequestHeaders, WebCore::StoredCredentialsPolicy, bool capturesExtraNetworkLoadMetrics, NetworkLoadPreflightCompletionHandler&&);
    WebCore::NetworkTransactionInformation takePreflightInformation();
    void endPreflight() { m_corsPreflightChecker = nullptr; }

    // FIXME: Remove this when Swift can read a std::optional result, and pass a reference to an abstract class.
    WebCore::ResourceError crossOriginResourcePolicyError(const WebCore::CrossOriginEmbedderPolicy&, const WebCore::DocumentIsolationPolicy&, bool isForNavigation, const WebCore::ResourceResponse&);
    // FIXME: Remove when Swift can write through a WTF::Box.
    static void setFailsTAOCheck(WebCore::ResourceResponse&);

#if ENABLE(CONTENT_EXTENSIONS)
    void checkContentRuleLists(WebCore::ResourceRequest, ContentRuleListsCheckHandler);
#endif

private:
    NetworkLoadChecker(NetworkResourceLoader*, NetworkSchemeRegistry*, WebCore::FetchOptions&&, PAL::SessionID, std::optional<WebPageProxyIdentifier>, WebCore::HTTPHeaderMap&&, URL&&, DocumentURL&&,  RefPtr<WebCore::SecurityOrigin>&&, RefPtr<WebCore::SecurityOrigin>&& topOrigin, RefPtr<WebCore::SecurityOrigin>&& parentOrigin, WebCore::PreflightPolicy, String&& referrer, bool allowPrivacyProxy, OptionSet<WebCore::AdvancedPrivacyProtections>, bool shouldCaptureExtraNetworkLoadMetrics, LoadType requestLoadType);

    WebCore::ContentSecurityPolicy* contentSecurityPolicy();
    NODELETE const WebCore::OriginAccessPatterns& originAccessPatterns() const;
    bool isChecking() const { return !!m_corsPreflightChecker; }

    // The Swift class, which Swift sees as an incomplete class of its own: a C++ declaration of the Swift class's
    // name would shadow it there.
#ifndef __swift__
    using Impl = NetworkLoadCheckerImpl;
#else
    class Impl;
#endif

    bool isAllowedByContentSecurityPolicy(const WebCore::ResourceRequest&);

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
