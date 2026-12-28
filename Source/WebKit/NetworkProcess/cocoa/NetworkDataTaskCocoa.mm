/*
 * Copyright (C) 2016-2025 Apple Inc. All rights reserved.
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

#import "config.h"
#import "NetworkDataTaskCocoa.h"

#import "AuthenticationChallengeDisposition.h"
#import "AuthenticationManager.h"
#import "DeviceManagementSPI.h"
#import "Download.h"
#import "DownloadProxyMessages.h"
#import "Logging.h"
#import "NetworkCache.h"
#import "NetworkIssueReporter.h"
#import "NetworkProcess.h"
#import "NetworkSessionCocoa.h"
#import "NetworkStorageSession.h"
#import "WebKit-Swift.h"
#import "WebPrivacyHelpers.h"
#import <WebCore/AdvancedPrivacyProtections.h>
#import <WebCore/AuthenticationChallenge.h>
#import <WebCore/HTTPStatusCodes.h>
#import <WebCore/IPAddressSpace.h>
#import <WebCore/NotImplemented.h>
#import <WebCore/OriginAccessPatterns.h>
#import <WebCore/PendingStreamState.h>
#import <WebCore/RFC8941.h>
#import <WebCore/RegistrableDomain.h>
#import <WebCore/ResourceError.h>
#import <WebCore/ResourceRequest.h>
#import <WebCore/SecurityOrigin.h>
#import <WebCore/TimingAllowOrigin.h>
#import <pal/spi/cf/CFNetworkSPI.h>
#import <pal/spi/cocoa/NetworkSPI.h>
#import <wtf/BlockPtr.h>
#import <wtf/FileSystem.h>
#import <wtf/MainThread.h>
#import <wtf/ProcessPrivilege.h>
#import <wtf/SystemTracing.h>
#import <wtf/WeakObjCPtr.h>
#import <wtf/cocoa/RuntimeApplicationChecksCocoa.h>
#import <wtf/text/Base64.h>

#if HAVE(NW_ACTIVITY)
#import <pal/spi/cocoa/NSURLConnectionSPI.h>
#endif

namespace WebKit {

void setPCMDataCarriedOnRequest(WebCore::PrivateClickMeasurement::PcmDataCarried pcmDataCarried, NSMutableURLRequest *request)
{
#if ENABLE(TRACKER_DISPOSITION)
    if (request._needsNetworkTrackingPrevention || pcmDataCarried == WebCore::PrivateClickMeasurement::PcmDataCarried::PersonallyIdentifiable)
        return;

    request._needsNetworkTrackingPrevention = YES;
    request._privacyProxyFailClosed = YES;
#else
    UNUSED_PARAM(pcmDataCarried);
    UNUSED_PARAM(request);
#endif
}

// https://fetch.spec.whatwg.org/#http-network-compression-dictionary-fetch steps 10-11.
// To be added with https://github.com/whatwg/fetch/pull/1854
static void setCompressionDictionaryHeaders(WebCore::ResourceRequest& request, CompressionDictionaryParameters::Match match)
{
    request.setHTTPHeaderField(WebCore::HTTPHeaderName::AvailableDictionary, makeString(':', base64EncodeToString(std::span { match.hash }), ':'));
    if (auto dictionaryID = match.id.isEmpty() ? std::nullopt : RFC8941::escapeString(match.id))
        request.setHTTPHeaderField(WebCore::HTTPHeaderName::DictionaryID, makeString('"', *dictionaryID, '"'));
    else
        request.removeHTTPHeaderField(WebCore::HTTPHeaderName::DictionaryID);
}

void NetworkDataTaskCocoa::applySniffingPoliciesAndBindRequestToInferfaceIfNeeded(RetainPtr<NSURLRequest>& nsRequest, bool shouldContentSniff, WebCore::ContentEncodingSniffingPolicy contentEncodingSniffingPolicy)
{
#if !USE(CFNETWORK_CONTENT_ENCODING_SNIFFING_OVERRIDE)
    UNUSED_PARAM(contentEncodingSniffingPolicy);
#endif

    CheckedRef cocoaSession = downcast<NetworkSessionCocoa>(*networkSession());
    auto& boundInterfaceIdentifier = cocoaSession->boundInterfaceIdentifier();
    if (shouldContentSniff
#if USE(CFNETWORK_CONTENT_ENCODING_SNIFFING_OVERRIDE)
        && contentEncodingSniffingPolicy == WebCore::ContentEncodingSniffingPolicy::Default 
#endif
        && boundInterfaceIdentifier.isNull())
        return;

    auto mutableRequest = adoptNS([nsRequest mutableCopy]);

#if USE(CFNETWORK_CONTENT_ENCODING_SNIFFING_OVERRIDE)
    if (contentEncodingSniffingPolicy == WebCore::ContentEncodingSniffingPolicy::Disable)
        [mutableRequest _setProperty:@YES forKey:bridge_cast(kCFURLRequestContentDecoderSkipURLCheck)];
#endif

    if (!shouldContentSniff)
        [mutableRequest _setProperty:@NO forKey:bridge_cast(_kCFURLConnectionPropertyShouldSniff)];

    if (!boundInterfaceIdentifier.isNull())
        [mutableRequest setBoundInterfaceIdentifier:boundInterfaceIdentifier.createNSString().get()];

    nsRequest = WTF::move(mutableRequest);
}

void NetworkDataTaskCocoa::updateFirstPartyInfoForSession(URL requestURL)
{
    if (!shouldApplyCookiePolicyForThirdPartyCloaking() || requestURL.host().isEmpty())
        return;

    CheckedPtr session = networkSession();
    auto cnameDomain = [this]() {
        if (RetainPtr lastResolvedCNAMEInChain = [[m_task _resolvedCNAMEChain] lastObject])
            return lastCNAMEDomain(lastResolvedCNAMEInChain.get());
        return WebCore::RegistrableDomain { };
    }();
    if (!cnameDomain.isEmpty())
        session->setFirstPartyHostCNAMEDomain(requestURL.host().toString(), WTF::move(cnameDomain));

    if (RetainPtr ipAddress = lastRemoteIPAddress(m_task.get()); [ipAddress length])
        session->setFirstPartyHostIPAddress(requestURL.host().toString(), ipAddress.get());
}

void NetworkDataTaskCocoa::installPendingStreamProbe(WebCore::PendingStreamState& state)
{
    state.setHTTPVersionProbe([weakThis = ThreadSafeWeakPtr { *this }] {
        RefPtr task = weakThis.get();
        if (!task || !task->m_task)
            return WebCore::PendingStreamState::HTTPVersion::Unknown;
        auto protocolName = retainPtr([task->m_task _incompleteTaskMetrics].transactionMetrics.lastObject.networkProtocolName);
        if (!protocolName)
            return WebCore::PendingStreamState::HTTPVersion::Unknown;
        if ([protocolName isEqualToString:@"h2"] || [protocolName isEqualToString:@"h2c"] || [protocolName isEqualToString:@"h3"])
            return WebCore::PendingStreamState::HTTPVersion::HTTP2OrLater;
        return WebCore::PendingStreamState::HTTPVersion::HTTP1;
    });
}

// FIXME: Move into NetworkDataTaskCocoa.swift, which sees _hostOverride, when Swift can look a StringView up in localhostAliasesForTesting(), which imports as an unsafe pointer.
void networkDataTaskCocoaHostOverride(NSURLSessionTask *task, const URL& url)
{
#if HAVE(CFNETWORK_HOSTOVERRIDE)
    // Avoid setting host override for WPT, since we are using a local DNS resolver then.
    StringView host = url.host();
    if (protect(NetworkProcess::singleton())->localhostAliasesForTesting().contains<StringViewHashTranslator>(host) && !host.endsWith("web-platform.test"_s))
        task._hostOverride = adoptNS(nw_endpoint_create_host_with_numeric_port("localhost", url.port().value_or(0))).get();
#else
    UNUSED_PARAM(task);
    UNUSED_PARAM(url);
#endif
}

// FIXME: Move into NetworkDataTaskCocoa.swift, which can test ENABLE_SERVER_PRECONNECT and sees _preconnect.
void networkDataTaskCocoaPreconnect(NSURLSessionTask *task)
{
#if ENABLE(SERVER_PRECONNECT)
    task._preconnect = true;
#else
    UNUSED_PARAM(task);
    ASSERT_NOT_REACHED();
#endif
}

#if HAVE(SYSTEM_SUPPORT_FOR_ADVANCED_PRIVACY_PROTECTIONS)
bool networkDataTaskCocoaShouldBlockTrackersForThirdPartyCloaking(NSMutableURLRequest *request)
{
    RetainPtr<NSURL> requestURL = request.URL;
    RetainPtr<NSURL> mainDocumentURL = request.mainDocumentURL;
    if (!requestURL || !mainDocumentURL)
        return false;

    if (!WebCore::areRegistrableDomainsEqual(requestURL.get(), mainDocumentURL.get()))
        return false;

    return ![[requestURL host] isEqualToString:[mainDocumentURL host]];
}
#endif

NetworkDataTaskCocoa::NetworkDataTaskCocoa(NetworkSession& session, NetworkDataTaskClient& client, const NetworkLoadParameters& parameters)
    : NetworkDataTask(session, client, parameters.request, parameters.storedCredentialsPolicy, parameters.shouldClearReferrerOnHTTPSToHTTPRedirect, parameters.isMainFrameNavigation, parameters.isInitiatedByWorker)
    , NetworkTaskCocoa(session)
    , m_frameID(parameters.webFrameID)
    , m_pageID(parameters.webPageID)
    , m_webPageProxyID(parameters.webPageProxyID)
    , m_isForMainResourceNavigationForAnyFrame(!!parameters.mainResourceNavigationDataForAnyFrame)
    , m_navigationLosesFrameSpecificStorageAccess(parameters.navigationLosesFrameSpecificStorageAccess)
    , m_siteIsolationEnabled(parameters.siteIsolationEnabled)
    , m_sourceOrigin(parameters.sourceOrigin)
    , m_requiredCookiesVersion(parameters.requiredCookiesVersion)
    , m_advancedPrivacyProtections(parameters.advancedPrivacyProtections)
    , m_compressionDictionary(parameters.compressionDictionary)
{
    // The session wrapper is found before anything else. Its domain is made here, from the request.
    WebCore::RegistrableDomain firstPartyDomain { parameters.request.firstPartyForCookies() };
    initializeState(downcast<NetworkSessionCocoa>(session), parameters.webPageProxyID, firstPartyDomain, firstPartyDomain.string(), parameters.storedCredentialsPolicy, parameters.isNavigatingToAppBoundDomain);

    auto request = parameters.request;
    auto url = request.url();
    if (!url.isValid()) {
        scheduleFailure(FailureType::InvalidURL);
        return;
    }

    request = prepareRequest(WTF::move(request), url, m_storedCredentialsPolicy, firstPartyDomain.isEmpty());
    url = request.url();

    auto thirdPartyCookieBlockingDecision = requestThirdPartyCookieBlockingDecision(request);
    restrictRequestReferrerToOriginIfNeeded(request);

    if (m_compressionDictionary && m_compressionDictionary->match)
        setCompressionDictionaryHeaders(request, *m_compressionDictionary->match);

    if (RefPtr body = request.httpBody()) {
        if (RefPtr state = body->pendingStreamState())
            installPendingStreamProbe(*state);
    }

    RetainPtr<NSURLRequest> nsRequest = request.nsURLRequest(WebCore::HTTPBodyUpdatePolicy::UpdateHTTPBody);
    ASSERT(nsRequest);
    RetainPtr<NSMutableURLRequest> mutableRequest = adoptNS([nsRequest.get() mutableCopy]);

    ASSERT(!hasPendingStreamBody() || ![mutableRequest valueForHTTPHeaderField:@"Content-Length"]);

#if ENABLE(ADVANCED_PRIVACY_PROTECTIONS)
    if (parameters.advancedPrivacyProtections.contains(WebCore::AdvancedPrivacyProtections::BaselineProtections) && parameters.isMainFrameNavigation)
        configureSessionForAdvancedPrivacyProtections();
#endif

    networkDataTaskCocoaConfigureRequest(mutableRequest.get(), parameters.advancedPrivacyProtections.toRaw(), parameters.allowPrivacyProxy,
        parameters.isMainFrameNavigation || parameters.hadMainFrameMainResourcePrivateRelayed || request.url().host() == request.firstPartyForCookies().host(),
        parameters.request.isPrivateTokenUsageByThirdPartyAllowed(), request.isAppInitiated());

#if ENABLE(OPT_IN_PARTITIONED_COOKIES) && defined(CFN_COOKIE_ACCEPTS_POLICY_PARTITION) && CFN_COOKIE_ACCEPTS_POLICY_PARTITION
    if (isOptInCookiePartitioningEnabled() && [mutableRequest respondsToSelector:@selector(_setAllowOnlyPartitionedCookies:)])
        [mutableRequest _setAllowOnlyPartitionedCookies:shouldAllowOnlyPartitionedCookies(request) ? YES : NO];
#endif

    // FIXME: Remove hadMainFrameMainResourcePrivateRelayed, PrivateRelayed, and all the associated piping.
    
    nsRequest = mutableRequest;

#if ENABLE(APP_PRIVACY_REPORT)
    m_session->appPrivacyReportTestingData().didLoadAppInitiatedRequest(nsRequest.get().attribution == NSURLRequestAttributionDeveloper);
#endif

    applySniffingPoliciesAndBindRequestToInferfaceIfNeeded(nsRequest, parameters.contentSniffingPolicy == WebCore::ContentSniffingPolicy::SniffContent && !url.protocolIsFile(), parameters.contentEncodingSniffingPolicy);

    if (url.protocolIs("ws"_s) || url.protocolIs("wss"_s)) {
        // FIXME: Remove this once configuration._usesNWLoader is always effectively YES.
        // It will be no longer needed, as verified by the WebSocket.LoadRequestWSS API test.
        scheduleFailure(FailureType::RestrictedURL);
        return;
    }

    RetainPtr urlSession = adoptNS(networkDataTaskCocoaURLSession(this));
    lazyInitialize(m_task, retainPtr([urlSession dataTaskWithRequest:nsRequest.get()]));

#if ENABLE(OPT_IN_PARTITIONED_COOKIES) && defined(CFN_COOKIE_ACCEPTS_POLICY_PARTITION) && CFN_COOKIE_ACCEPTS_POLICY_PARTITION
    updateTaskWithStoragePartitionIdentifier(request);
#endif

    switch (parameters.storedCredentialsPolicy) {
    case WebCore::StoredCredentialsPolicy::Use:
        ASSERT(urlSession.get().configuration.URLCredentialStorage);
        break;
    case WebCore::StoredCredentialsPolicy::EphemeralStateless:
        ASSERT(!urlSession.get().configuration.URLCredentialStorage);
        break;
    case WebCore::StoredCredentialsPolicy::DoNotUse:
        ASSERT(!urlSession.get().configuration.URLCredentialStorage);
        break;
    };

    startTask(url, request.internalPriority(), parameters.shouldPreconnectOnly == PreconnectOnly::Yes);
    WTFBeginSignpost(m_task.get(), DataTask, "%" PUBLIC_LOG_STRING " %" PRIVATE_LOG_STRING " pri: %.2f preconnect: %d", makeUTF8CString(request.httpMethod()), makeUTF8CString(url.string()), networkDataTaskCocoaURLSessionTaskPriority(request.internalPriority()), parameters.shouldPreconnectOnly == PreconnectOnly::Yes);
    LOG(NetworkSession, "%lu Creating NetworkDataTask with URL %s", (unsigned long)[m_task taskIdentifier], [nsRequest URL].absoluteString.UTF8String);

    setCookieTransform(request, IsRedirect::No);
    if (NetworkStorageSession::shouldBlockCookies(thirdPartyCookieBlockingDecision)) {
#if !RELEASE_LOG_DISABLED
        if (protect(NetworkDataTask::networkSession())->shouldLogCookieInformation())
            RELEASE_LOG_IF(isAlwaysOnLoggingAllowed(), Network, "%p - NetworkDataTaskCocoa::logCookieInformation: pageID=%" PRIu64 ", frameID=%" PRIu64 ", taskID=%lu: Blocking cookies for URL %s", this, pageID() ? pageID()->toUInt64() : 0, frameID() ? frameID()->toUInt64() : 0, (unsigned long)[m_task taskIdentifier], [nsRequest URL].absoluteString.UTF8String);
#else
        LOG(NetworkSession, "%lu Blocking cookies for URL %s", (unsigned long)[m_task taskIdentifier], [nsRequest URL].absoluteString.UTF8String);
#endif
        blockCookies();
    }

    updateTaskWithFirstPartyForSameSiteCookies(m_task.get(), request);

#if HAVE(NW_ACTIVITY)
    if (parameters.networkActivityTracker)
        m_task.get()._nw_activity = parameters.networkActivityTracker->getPlatformObject();
#endif
}

NetworkDataTaskCocoa::~NetworkDataTaskCocoa()
{
    if (m_task)
        WTFEndSignpost(m_task.get(), DataTask);

    destroyState(swiftKey(), !!m_task, [m_task taskIdentifier]);
}

void NetworkDataTaskCocoa::didSendData(uint64_t totalBytesSent, uint64_t totalBytesExpectedToSend)
{
    WTFEmitSignpost(m_task.get(), DataTask, "sent %llu bytes (expected %llu bytes)", totalBytesSent, totalBytesExpectedToSend);

    if (RefPtr client = m_client.get())
        client->didSendData(totalBytesSent, totalBytesExpectedToSend);
}

void NetworkDataTaskCocoa::didReceiveChallenge(WebCore::AuthenticationChallenge&& challenge, NegotiatedLegacyTLS negotiatedLegacyTLS, ChallengeCompletionHandler&& completionHandler)
{
    WTFEmitSignpost(m_task.get(), DataTask, "received challenge");

    if (hasPendingStreamBody() && challenge.failureResponse().httpStatusCode() == httpStatus401Unauthorized) {
        if (RefPtr client = m_client) {
            WebCore::ResourceError error { WebCore::errorDomainWebKitInternal, 0, firstRequest().url(), "Fetch upload streams cannot handle 401"_s, WebCore::ResourceError::Type::Cancellation };
            client->didCompleteWithError(error, { });
        }
        completionHandler(AuthenticationChallengeDisposition::Cancel, { });
        return;
    }

    if (tryPasswordBasedAuthentication(challenge, completionHandler))
        return;

    if (RefPtr client = m_client.get())
        client->didReceiveChallenge(WTF::move(challenge), negotiatedLegacyTLS, WTF::move(completionHandler));
    else {
        ASSERT_NOT_REACHED();
        completionHandler(AuthenticationChallengeDisposition::PerformDefaultHandling, { });
    }
}

void NetworkDataTaskCocoa::didNegotiateModernTLS(URL url)
{
    if (RefPtr client = m_client.get())
        client->didNegotiateModernTLS(url);
}

void NetworkDataTaskCocoa::didCompleteWithError(WebCore::ResourceError error, const WebCore::NetworkLoadMetrics& networkLoadMetrics)
{
    WTFEmitSignpost(m_task.get(), DataTask, "completed with error: %d", !error.isNull());

    if (RefPtr client = m_client.get())
        client->didCompleteWithError(error, networkLoadMetrics);
}

void NetworkDataTaskCocoa::didReceiveData(const WebCore::SharedBuffer& data)
{
    WTFEmitSignpost(m_task.get(), DataTask, "received %zd bytes", data.size());

    setBytesTransferredOverNetwork([m_task _countOfBytesReceivedEncoded]);

    if (RefPtr client = m_client.get())
        client->didReceiveData(data);
}

void NetworkDataTaskCocoa::didReceiveResponse(WebCore::ResourceResponse&& response, NegotiatedLegacyTLS negotiatedLegacyTLS, PrivateRelayed privateRelayed, WebKit::ResponseCompletionHandler&& completionHandler)
{
    WTFEmitSignpost(m_task.get(), DataTask, "received response headers");
    if (isTopLevelNavigation())
        updateFirstPartyInfoForSession(response.url());
#if ENABLE(NETWORK_ISSUE_REPORTING)
    else if (NetworkIssueReporter::shouldReport(retainPtr([m_task _incompleteTaskMetrics]).get())) {
        if (CheckedPtr session = networkSession())
            session->reportNetworkIssue(*m_webPageProxyID, firstRequest().url());
    }
#endif
    auto resolvedIPAddress = WebCore::IPAddress::fromString(lastRemoteIPAddress(m_task.get()));
    if (CheckedPtr session = networkSession())
        response.setIPAddressSpace(session->classifyConnectionAddressSpace(resolvedIPAddress, response.url()));
    NetworkDataTask::didReceiveResponse(WTF::move(response), negotiatedLegacyTLS, privateRelayed, resolvedIPAddress, WTF::move(completionHandler));
}

void NetworkDataTaskCocoa::willPerformHTTPRedirection(WebCore::ResourceResponse&& redirectResponse, WebCore::ResourceRequest&& request, RedirectCompletionHandler&& completionHandler)
{
    WTFEmitSignpost(m_task.get(), DataTask, "redirect");

    auto resolvedIPAddress = WebCore::IPAddress::fromString(lastRemoteIPAddress(m_task.get()));
    if (CheckedPtr session = networkSession())
        redirectResponse.setIPAddressSpace(session->classifyConnectionAddressSpace(resolvedIPAddress, redirectResponse.url()));

    networkLoadMetrics().hasCrossOriginRedirect = networkLoadMetrics().hasCrossOriginRedirect || !WebCore::SecurityOrigin::create(request.url())->canRequest(redirectResponse.url(), WebCore::EmptyOriginAccessPatterns::singleton());

    const auto& previousRequest = m_previousRequest.isNull() ? m_firstRequest : m_previousRequest;
    auto status = redirectResponse.httpStatusCode();

    // NSURLSession strips the request body on all redirects. Reattach it when
    // the redirect should preserve the method and body: 307/308 always, and
    // 301/302 for non-POST methods (POST is converted to GET per spec).
    bool shouldPreserveBody = (status == httpStatus307TemporaryRedirect || status == httpStatus308PermanentRedirect)
        || ((status == httpStatus301MovedPermanently || status == httpStatus302Found) && !equalLettersIgnoringASCIICase(previousRequest.httpMethod(), "post"_s));

    if (shouldPreserveBody) {
        if (status == httpStatus307TemporaryRedirect || status == httpStatus308PermanentRedirect)
            ASSERT(m_lastHTTPMethod == request.httpMethod());
        RefPtr body = previousRequest.httpBody();
        if (body && !body->isEmpty() && !equalLettersIgnoringASCIICase(m_lastHTTPMethod, "get"_s))
            request.setHTTPBody(WTF::move(body));

        String originalContentType = previousRequest.httpContentType();
        if (!originalContentType.isEmpty())
            request.setHTTPHeaderField(WebCore::HTTPHeaderName::ContentType, originalContentType);
    } else if (status == httpStatus303SeeOther) { // FIXME: (rdar://problem/13706454).
        if (equalLettersIgnoringASCIICase(previousRequest.httpMethod(), "head"_s))
            request.setHTTPMethod("HEAD"_s);

        String originalContentType = previousRequest.httpContentType();
        if (!originalContentType.isEmpty())
            request.setHTTPHeaderField(WebCore::HTTPHeaderName::ContentType, originalContentType);
    }
    
    // Should not set Referer after a redirect from a secure resource to non-secure one.
    if (m_shouldClearReferrerOnHTTPSToHTTPRedirect && !request.url().protocolIs("https"_s) && WTF::protocolIs(request.httpReferrer(), "https"_s))
        request.clearHTTPReferrer();

    if (m_compressionDictionary && std::exchange(m_compressionDictionary->match, std::nullopt)) {
        request.removeHTTPHeaderField(WebCore::HTTPHeaderName::AvailableDictionary);
        request.removeHTTPHeaderField(WebCore::HTTPHeaderName::DictionaryID);
    }
    
    m_lastHTTPMethod = request.httpMethod();
    request = prepareRedirectRequest(WTF::move(request), redirectResponse.url(), redirectResponse.isNull());

    NetworkTaskCocoa::willPerformHTTPRedirection(WTF::move(redirectResponse), WTF::move(request), [completionHandler = WTF::move(completionHandler), weakThis = ThreadSafeWeakPtr { *this }, redirectResponse] (WebCore::ResourceRequest&& request) mutable {
        auto protectedThis = weakThis.get();
        if (!protectedThis)
            return completionHandler({ });
        RefPtr client = protectedThis->m_client.get();
        if (!client)
            return completionHandler({ });
        client->willPerformHTTPRedirection(WTF::move(redirectResponse), WTF::move(request), [completionHandler = WTF::move(completionHandler), weakThis] (WebCore::ResourceRequest&& request) mutable {
            auto protectedThis = weakThis.get();
            if (!protectedThis || !protectedThis->m_session)
                return completionHandler({ });
            if (!request.isNull()) {
                protectedThis->restrictRequestReferrerToOriginIfNeeded(request);
                updateTaskWithFirstPartyForSameSiteCookies(protectedThis->m_task.get(), request);
                protectedThis->updateCompressionDictionaryForRedirect(request);
                if (WebCore::RegistrableDomain(request.firstPartyForCookies()).isEmpty() && !NetworkSessionCocoa::allowsLegacyCookieAccessFromFileURL(request))
                    request.setAllowCookies(false);
            }
            protectedThis->m_previousRequest = request;
            completionHandler(WTF::move(request));
        });
    });
}

void NetworkDataTaskCocoa::updateCompressionDictionaryForRedirect(WebCore::ResourceRequest& request)
{
    if (!m_compressionDictionary || !request.url().protocolIs("https"_s))
        return;

    if (hasBeenSetToUseStatelessCookieStorage())
        return;

    CheckedPtr session = networkSession();
    auto* cache = session ? session->cache() : nullptr;
    if (!cache)
        return;

    auto match = cache->bestCompressionDictionaryMatch(request, m_compressionDictionary->destination);
    if (!match)
        return;

    m_compressionDictionary->match = CompressionDictionaryParameters::Match { WTF::move(match->key), match->hash, WTF::move(match->id) };
    setCompressionDictionaryHeaders(request, *m_compressionDictionary->match);
}

void NetworkDataTaskCocoa::needsCompressionDictionary(std::span<const uint8_t> sha256, CompletionHandler<void(RefPtr<WebCore::SharedBuffer>&&)>&& completionHandler)
{
    CheckedPtr session = networkSession();
    auto* cache = session ? session->cache() : nullptr;
    if (!cache || !m_compressionDictionary || !m_compressionDictionary->match || !equalSpans(sha256, std::span { m_compressionDictionary->match->hash })) {
        failForUnavailableCompressionDictionary();
        return completionHandler(nullptr);
    }

    auto& match = *m_compressionDictionary->match;
    cache->retrieveCompressionDictionary(match.key, match.hash, NetworkCache::SharedBufferHandlerBox::create([weakThis = ThreadSafeWeakPtr { *this }, completionHandler = WTF::move(completionHandler)](RefPtr<WebCore::SharedBuffer>&& buffer) mutable {
        if (!buffer) {
            if (RefPtr protectedThis = weakThis)
                protectedThis->failForUnavailableCompressionDictionary();
        }
        completionHandler(WTF::move(buffer));
    }).ptr());
}

void NetworkDataTaskCocoa::failForUnavailableCompressionDictionary()
{
    cancel();
    if (RefPtr client = m_client)
        client->didCompleteWithError(WebCore::ResourceError { WebCore::errorDomainWebKitInternal, 0, URL { [m_task currentRequest].URL }, "The compression dictionary for the response is not available"_s }, { });
}

void NetworkDataTaskCocoa::setPendingDownloadLocation(const WTF::String& filename, SandboxExtension::Handle&& sandboxExtensionHandle, bool allowOverwrite)
{
    NetworkDataTask::setPendingDownloadLocation(filename, { }, allowOverwrite);

    ASSERT(!m_sandboxExtension);
    m_sandboxExtension = SandboxExtension::create(WTF::move(sandboxExtensionHandle));
    if (RefPtr extention = m_sandboxExtension)
        extention->consume();

    m_task.get()._pathToDownloadTaskFile = m_pendingDownloadLocation.createNSString().get();

    if (allowOverwrite && FileSystem::fileExists(m_pendingDownloadLocation))
        FileSystem::deleteFile(filename);
}

bool NetworkDataTaskCocoa::tryPasswordBasedAuthentication(WebCore::AuthenticationChallenge challenge, ChallengeCompletionHandler& completionHandler)
{
    if (!challenge.protectionSpace().isPasswordBased())
        return false;

    auto& failureResponse = challenge.failureResponse();
    auto credential = passwordBasedCredential(challenge.protectionSpace(), challenge.proposedCredential(), challenge.previousFailureCount(), failureResponse.httpStatusCode() == httpStatus401Unauthorized, failureResponse.url());
    if (credential.isEmpty())
        return false;
    completionHandler(AuthenticationChallengeDisposition::UseCredential, WTF::move(credential));
    return true;
}

void NetworkDataTaskCocoa::cancel()
{
    WTFEmitSignpost(m_task.get(), DataTask, "cancel");
    [m_task cancel];
}

void NetworkDataTaskCocoa::resume()
{
    WTFEmitSignpost(m_task.get(), DataTask, "resume");

    if (m_failureScheduled)
        return;

    if (!m_session || m_session->isInvalidated())
        return;

    {
        CheckedRef session = *m_session;
        CheckedPtr storageSession = session->networkStorageSession();
        if (storageSession && storageSession->cookiesVersion() < m_requiredCookiesVersion) {
            RELEASE_LOG(Loading, "%p - NetworkDataTaskCocoa::resume: task is delayed because cookies version (%" PRIu64 ") of session (%" PRIu64 ") is lower than required (%" PRIu64 ")", this, storageSession->cookiesVersion(), storageSession->sessionID().toUInt64(), m_requiredCookiesVersion);
            storageSession->addCookiesVersionChangeCallback({ m_requiredCookiesVersion, [weakThis = ThreadSafeWeakPtr { *this }](auto reason) {
                if (reason != NetworkStorageSession::CookieVersionChangeCallback::Reason::VersionChange)
                    return;
                if (auto protectedThis = weakThis.get()) {
                    RELEASE_LOG(Loading, "%p - NetworkDataTaskCocoa::resume: task delayed by cookies version is started", protectedThis.get());
                    protectedThis->resume();
                }
            } });
            return;
        }
    }

    CheckedRef cocoaSession = downcast<NetworkSessionCocoa>(*m_session);
    if (cocoaSession->deviceManagementRestrictionsEnabled() && m_isForMainResourceNavigationForAnyFrame) {
        auto didDetermineDeviceRestrictionPolicyForURL = makeBlockPtr([protectedThis = Ref { *this }](BOOL isBlocked) mutable {
            callOnMainRunLoop([protectedThis = WTF::move(protectedThis), isBlocked] {
                if (isBlocked) {
                    protectedThis->scheduleFailure(FailureType::RestrictedURL);
                    return;
                }

                [protectedThis->m_task resume];
            });
        });

#if HAVE(DEVICE_MANAGEMENT)
        if (cocoaSession->allLoadsBlockedByDeviceManagementRestrictionsForTesting())
            didDetermineDeviceRestrictionPolicyForURL(true);
        else {
            RetainPtr<NSURL> urlToCheck = [m_task currentRequest].URL;
            [cocoaSession->deviceManagementPolicyMonitor() requestPoliciesForWebsites:@[urlToCheck.get()] completionHandler:makeBlockPtr([didDetermineDeviceRestrictionPolicyForURL, urlToCheck] (NSDictionary<NSURL *, NSNumber *> *policies, NSError *error) {
                bool isBlocked = error || policies[urlToCheck.get()].integerValue != DMFPolicyOK;
                didDetermineDeviceRestrictionPolicyForURL(isBlocked);
            }).get()];
        }
#else
        didDetermineDeviceRestrictionPolicyForURL(cocoaSession->allLoadsBlockedByDeviceManagementRestrictionsForTesting());
#endif
        return;
    }

    [m_task resume];
}

void NetworkDataTaskCocoa::setH2PingCallback(const URL& url, CompletionHandler<void(std::expected<WTF::Seconds, WebCore::ResourceError>&&)>&& completionHandler)
{
    ASSERT(m_task.get()._preconnect);
    auto handler = CompletionHandlerWithFinalizer<void(std::expected<WTF::Seconds, WebCore::ResourceError>&&)>(WTF::move(completionHandler), [url = url.isolatedCopy()] (Function<void(std::expected<WTF::Seconds, WebCore::ResourceError>&&)>& completionHandler) mutable {
        ensureOnMainRunLoop([completionHandler = WTF::move(completionHandler), url = WTF::move(url).isolatedCopy()]() mutable {
            completionHandler(makeUnexpected(WebCore::internalError(url)));
        });
    }, CompletionHandlerCallThread::AnyThread);
    setH2PingCallbackSwift(WTF::move(handler), url.string());
}

void NetworkDataTaskCocoa::setTimingAllowFailedFlag()
{
    networkLoadMetrics().failsTAOCheck = true;
}

String NetworkDataTaskCocoa::responseSuggestedFilename() const
{
    return m_task.get().response.suggestedFilename;
}

NSURLSessionTask* NetworkDataTaskCocoa::task() const
{
    return m_task.get();
}

}
