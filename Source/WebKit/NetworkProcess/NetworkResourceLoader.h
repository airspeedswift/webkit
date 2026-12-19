/*
 * Copyright (C) 2012-2026 Apple Inc. All rights reserved.
 * Copyright (C) 2026 Shopify Inc. All rights reserved.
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

#include "DownloadID.h"
#include "ExpectedValueOrError.h"
#include "MessageSender.h"
// Not for this header's own use: WebKit-Swift.h includes this header but not that one, and every source that includes
// WebKit-Swift.h must see the names NetworkCORSPreflightCheckerImpl's, NetworkLoadImpl's and NetworkLoadCheckerImpl's
// members take in WebKit-Swift-Generated.h.
#include "NetworkCORSPreflightChecker.h"
#include "NetworkCache.h"
#include "NetworkConnectionToWebProcess.h"
#include "NetworkLoad.h"
#include "NetworkLoadChecker.h"
#include "NetworkLoadClient.h"
#include "NetworkLoaderLookup.h"
#include "NetworkResourceLoadIdentifier.h"
#include "NetworkResourceLoadParameters.h"
#include "PrivateRelayed.h"
#include "ResourceLoadInfo.h"
#include "ServiceWorkerTimingInfo.h"
#include "SharedBufferReference.h"
#include <WebCore/ContentFilterClient.h>
#include <WebCore/ContentFilterUnblockHandler.h>
#include <WebCore/ContentSecurityPolicyClient.h>
#include <WebCore/CrossOriginAccessControl.h>
#include <WebCore/FrameLoaderTypes.h>
#include <WebCore/LocalNetworkAccess.h>
#include <WebCore/NetworkLoadMetrics.h>
#include <WebCore/PendingStreamState.h>
#include <WebCore/PrivateClickMeasurement.h>
#include <WebCore/ReportingClient.h>
#include <WebCore/ResourceError.h>
#include <WebCore/ResourceResponse.h>
#include <WebCore/SWServerRegistration.h>
#include <WebCore/SecurityPolicyViolationEvent.h>
#include <WebCore/SharedBuffer.h>
#include <WebCore/Timer.h>
#include <wtf/Deque.h>
#include <wtf/MonotonicTime.h>
#include <wtf/SwiftBridging.h>
#include <wtf/Variant.h>
#include <wtf/WeakPtr.h>

namespace IPC {
class SharedBufferReference;
}

namespace WebCore {
class BlobDataFileReference;
enum class COEPDisposition : bool;
class ContentFilter;
class ContentSecurityPolicy;
class FormData;
enum class IPAddressSpace : uint8_t;
class LinkHeader;
class Report;
class ResourceRequest;
}

namespace WebKit {

// The std::optional instantiations the loader's Swift members return (NetworkResourceLoader.swift): Swift names a
// class template only through an alias of one of its specializations.
using OptionalResourceError = std::optional<WebCore::ResourceError>;
using OptionalNetworkLoadMetrics = std::optional<WebCore::NetworkLoadMetrics>;
using OptionalServiceWorkerTimingInfo = std::optional<ServiceWorkerTimingInfo>;
using LocalNetworkAccessCompletionHandler = CompletionHandler<void(OptionalResourceError)>;

class NetworkConnectionToWebProcess;
class NetworkLoad;
class NetworkLoadChecker;
class NetworkStorageSession;
class ServiceWorkerFetchTask;
class WebSWServerConnection;
#ifndef __swift__
class NetworkResourceLoaderImpl;
#endif

enum class NegotiatedLegacyTLS : bool;
enum class ViolationReportType : uint8_t;

// How a load ended, for NetworkResourceLoader::cleanup. Declared outside the loader, as Swift implements cleanup and a
// Swift member cannot take a C++ class's private type.
enum class NetworkResourceLoadResult {
    Unknown,
    Success,
    Failure,
    Cancel
};

// Whether a redirect came from a service worker, for NetworkResourceLoader's redirect members. Declared outside the
// loader, as Swift implements them and a Swift member cannot take a C++ class's private type.
enum class IsFromServiceWorker : bool { No, Yes };

// The Content-Security-Policy of a main resource's response, for NetworkResourceLoader's Swift frame-ancestors check. A
// response Quick Look previews has no policy.
struct NetworkResourceLoaderFrameAncestorsPolicy {
    bool isPreviewed;
    bool allowsFrameAncestors;
    bool overridesXFrameOptions;
};

// The metrics a synchronous load's reply carries, which Swift names through this alias.
using NetworkLoadMetricsBox = Box<WebCore::NetworkLoadMetrics>;

class SWIFT_PRIVATE_FILEID("WebKit/NetworkResourceLoader.swift") NetworkResourceLoader final
    : public RefCounted<NetworkResourceLoader>
    , public NetworkLoadClient
    , public IPC::MessageSender
    , public WebCore::ContentSecurityPolicyClient
    , public WebCore::CrossOriginAccessControlCheckDisabler
#if ENABLE(CONTENT_FILTERING)
    , public WebCore::ContentFilterClient
#endif
    , public WebCore::ReportingClient {
    WTF_DEPRECATED_MAKE_FAST_ALLOCATED(NetworkResourceLoader);
    WTF_OVERRIDE_DELETE_FOR_CHECKED_PTR(NetworkResourceLoader);
public:
    USING_CAN_MAKE_WEAKPTR(NetworkLoadClient);

    SWIFT_UNSAFE void ref() const final { RefCounted::ref(); }
    SWIFT_UNSAFE void deref() const final { RefCounted::deref(); }

    static Ref<NetworkResourceLoader> create(NetworkResourceLoadParameters&& parameters, NetworkConnectionToWebProcess& connection, CompletionHandler<void(const WebCore::ResourceError&, const WebCore::ResourceResponse, Vector<uint8_t>&&)>&& reply = nullptr)
    {
        return adoptRef(*new NetworkResourceLoader(WTF::move(parameters), connection, WTF::move(reply)));
    }
    virtual ~NetworkResourceLoader();

    const WebCore::ResourceRequest& originalRequest() const LIFETIME_BOUND { return m_parameters.request; }

    NetworkLoad* networkLoad() const LIFETIME_BOUND { return m_networkLoad.get(); }

    void start();
    void abort();

    void transferToNewWebProcess(NetworkConnectionToWebProcess&, const NetworkResourceLoadParameters&);

    // Message handlers.
    void didReceiveMessage(IPC::Connection&, IPC::Decoder&);

    // Swift implements continueWillSendRequestWithRequest, by value: an @implementation does not take `&&`.
    void continueWillSendRequest(WebCore::ResourceRequest&& newRequest, bool isAllowedToAskUserForCredentials, CompletionHandler<void(WebCore::ResourceRequest&&)>&& completionHandler) { continueWillSendRequestWithRequest(WTF::move(newRequest), isAllowedToAskUserForCredentials, WTF::move(completionHandler)); }
    SWIFT_MAIN_ACTOR void continueWillSendRequestWithRequest(WebCore::ResourceRequest, bool isAllowedToAskUserForCredentials, RedirectCompletionHandlerArgument);

    void pendingStreamAppendData(IPC::SharedBufferReference&&);

    WebCore::PendingStreamState* pendingStreamState() const LIFETIME_BOUND { return m_pendingStreamState.get(); }

    void setResponse(WebCore::ResourceResponse&& response) { m_response = WTF::move(response); }
    const WebCore::ResourceResponse& response() const LIFETIME_BOUND { return m_response; }

    NetworkConnectionToWebProcess& connectionToWebProcess() const LIFETIME_BOUND_EXCEPT_IN_SWIFT { return m_connection; }
    PAL::SessionID sessionID() const { return m_connection->sessionID(); }
    WebCore::ResourceLoaderIdentifier coreIdentifier() const { return *m_parameters.identifier; }
    WebCore::FrameIdentifier frameID() const { return m_parameters.webFrameID; }
    WebCore::PageIdentifier pageID() const { return m_parameters.webPageID; }
    WebPageProxyIdentifier webPageProxyID() const { return m_parameters.webPageProxyID; }
    const NetworkResourceLoadParameters& parameters() const LIFETIME_BOUND { return m_parameters; }
    NetworkResourceLoadIdentifier identifier() const { return m_resourceLoadID; }
    const URL& firstResponseURL() const LIFETIME_BOUND { return m_firstResponseURL; }
    const URL& contextURLForReport() const LIFETIME_BOUND;
    URL contextURLForReportCopy() const { return contextURLForReport(); }

    NetworkCache::GlobalFrameID globalFrameID() { return { webPageProxyID(), pageID(), frameID() }; }

    struct SynchronousLoadData {
        WTF_DEPRECATED_MAKE_STRUCT_FAST_ALLOCATED(NetworkResourceLoader);

        SynchronousLoadData(CompletionHandler<void(const WebCore::ResourceError&, const WebCore::ResourceResponse, Vector<uint8_t>&&)>&& reply)
            : delayedReply(WTF::move(reply))
        {
            ASSERT(delayedReply);
        }
        WebCore::ResourceRequest currentRequest;
        CompletionHandler<void(const WebCore::ResourceError&, const WebCore::ResourceResponse, Vector<uint8_t>&&)> delayedReply;
        WebCore::ResourceResponse response;
        WebCore::ResourceError error;
    };

    // What Swift's sendReplyToSynchronousRequest takes from the synchronous load to answer it.
    CompletionHandler<void(const WebCore::ResourceError&, const WebCore::ResourceResponse, Vector<uint8_t>&&)> takeSynchronousLoadReply() { return std::exchange(m_synchronousLoadData->delayedReply, nullptr); }
    WebCore::ResourceResponse takeSynchronousLoadResponse() { return WTF::move(m_synchronousLoadData->response); }
    WebCore::ResourceError takeSynchronousLoadError() { return WTF::move(m_synchronousLoadData->error); }
    void setSynchronousLoadError(WebCore::ResourceError&& error) { m_synchronousLoadData->error = WTF::move(error); }
    // Empty metrics for a reply without a network load: Swift does not import Box's create, a variadic template.
    static NetworkLoadMetricsBox makeEmptyNetworkLoadMetricsBox() { return NetworkLoadMetricsBox::create(); }
    // Answers a synchronous load with its response or error, the buffer's bytes and the metrics.
    void sendReplyToSynchronousRequest(NetworkCache::FragmentedBufferPtr, NetworkLoadMetricsBox);

    // NetworkLoadClient.
    void didSendData(uint64_t bytesSent, uint64_t totalBytesToBeSent) final;
    bool isSynchronous() const final;
    bool isAllowedToAskUserForCredentials() const final;
    // Swift implements willSendRedirectedRequestInternal, by value: an @implementation does not take `&&`.
    void willSendRedirectedRequest(WebCore::ResourceRequest&& request, WebCore::ResourceRequest&& redirectRequest, WebCore::ResourceResponse&& redirectResponse, CompletionHandler<void(WebCore::ResourceRequest&&)>&& completionHandler) final { willSendRedirectedRequestInternal(WTF::move(request), WTF::move(redirectRequest), WTF::move(redirectResponse), IsFromServiceWorker::No, WTF::move(completionHandler)); }
    // Swift implements didReceiveInformationalResponseWithResponse, by value: an @implementation does not take `&&`.
    void didReceiveInformationalResponse(WebCore::ResourceResponse&& response) final { didReceiveInformationalResponseWithResponse(WTF::move(response)); }
    void didReceiveInformationalResponseWithResponse(WebCore::ResourceResponse);
    // Keeps the flow control of a broken multipart response, which no Swift build has, and calls Swift's
    // didReceiveResponseWithResponse, by value.
    void didReceiveResponse(WebCore::ResourceResponse&&, PrivateRelayed, ResponseCompletionHandler&&) final;
    SWIFT_MAIN_ACTOR void didReceiveResponseWithResponse(WebCore::ResourceResponse, PrivateRelayed, ResponseCompletionHandlerArgument);
    void didReceiveBuffer(const WebCore::FragmentedSharedBuffer&) final;
    void didFinishLoading(const WebCore::NetworkLoadMetrics&) final;
    // Swift implements didFailLoadingWithError, by value: a `const&` parameter is not safe for an @implementation.
    void didFailLoading(const WebCore::ResourceError& error) final { didFailLoadingWithError(WebCore::ResourceError { error }); }
    void didFailLoadingWithError(WebCore::ResourceError);
    void didBlockAuthenticationChallenge() final;
    // Swift implements didReceiveChallengeWithChallenge, by value: a `const&` parameter is not safe for an @implementation.
    void didReceiveChallenge(const WebCore::AuthenticationChallenge& challenge) final { didReceiveChallengeWithChallenge(WebCore::AuthenticationChallenge { challenge }); }
    void didReceiveChallengeWithChallenge(WebCore::AuthenticationChallenge);
    bool shouldCaptureExtraNetworkLoadMetrics() const final;

#if HAVE(BROKEN_MULTIPART_RESPONSE_FLOW_CONTROL)
    // Releases the pipeline claimed by didReceiveResponse(), then delivers what was deferred behind that response if it
    // was accepted, or drops it if it was not.
    void responseProcessingCompleted(WebCore::PolicyAction);
    // Replays the messages that were deferred while waiting for ContinueDidReceiveResponse.
    void deliverDeferredMessages();
    // Drops any deferred messages on teardown, answering their still-pending completion handlers with Ignore.
    void cancelDeferredMessages();
    // Cancels the load when the WebProcess is too slow (or refuses) to answer ContinueDidReceiveResponse.
    void failDueToExcessiveDeferredMessages();
#endif

    // CrossOriginAccessControlCheckDisabler. Stays C++: CrossOriginAccessControlCheckDisabler is not the loader's first
    // polymorphic base, and under the Microsoft C++ ABI a virtual it introduces receives `this` pointing at that base.
    // A Swift @implementation reads its fields as if `this` were the whole loader, at the wrong offset.
    bool crossOriginAccessControlCheckEnabled() const override;
        
    void convertToDownload(DownloadID, const WebCore::ResourceRequest&, const WebCore::ResourceResponse&);

    bool isMainResource() const { return m_parameters.request.requester() == WebCore::ResourceRequestRequester::Main; }
    bool isMainFrameLoad() const { return isMainResource() && m_parameters.frameAncestorOrigins.isEmpty(); }
    bool isCrossOriginPrefetch() const;

    // Main run loop only, as the loader is. For Swift: the network process is main-actor, so these make its calls in C++
    // and return only values.
    bool networkProcessShouldDisableCORSForRequest() const;
    bool networkProcessAllowsWebPageProxyIdentifier(WebCore::ProcessIdentifier) const;
    NetworkConnectionToWebProcess::OptionalLocalNetworkAccessFrameRecord localNetworkAccessFrameRecordInWebProcess(WebCore::ProcessIdentifier, WebCore::FrameIdentifier, std::optional<WebCore::FrameIdentifier> parentFrameID) const;
    bool networkProcessAllowsFirstPartyForCookies(const WebCore::RegistrableDomain&) const;

#if !RELEASE_LOG_DISABLED
    static bool shouldLogCookieInformation(NetworkConnectionToWebProcess&, PAL::SessionID);
    static void logCookieInformation(NetworkConnectionToWebProcess&, ASCIILiteral label, const void* loggedObject, const NetworkStorageSession&, const URL& firstParty, const WebCore::SameSiteInfo&, const URL&, const String& referrer, std::optional<WebCore::FrameIdentifier>, std::optional<WebPageProxyIdentifier>, std::optional<WebCore::ResourceLoaderIdentifier>);
#endif

    bool isKeptAlive() const { return m_isKeptAlive; }

    void consumeSandboxExtensionsIfNeeded();

    void startWithServiceWorker();
    // Checks that the fetch task is the loader's, then calls Swift's serviceWorkerDidNotHandleFetch with its identifier.
    void serviceWorkerDidNotHandle(ServiceWorkerFetchTask*);
    void setServiceWorkerRegistration(WebCore::SWServerRegistration& serviceWorkerRegistration) { m_serviceWorkerRegistration = serviceWorkerRegistration; }
    NODELETE void setWorkerStart(MonotonicTime);

    NODELETE void setWorkerRouterEvaluationStart(MonotonicTime);
    NODELETE void setWorkerCacheLookupStart(MonotonicTime);
    NODELETE void setWorkerMatchedRouterSource(WebCore::RouterSourceEnum);
    NODELETE void setWorkerFinalRouterSource(WebCore::RouterSourceEnum);

    std::optional<WebCore::ResourceError> doCrossOriginOpenerHandlingOfResponse(const WebCore::ResourceResponse&);
    // Records the frame of the loader's own response, m_response, for the connection.
    void recordLocalNetworkAccessFrame(NetworkConnectionToWebProcess&);
    // An origin's data by value, for the loader's Swift local network access check: SecurityOrigin::data() returns a
    // reference.
    static WebCore::SecurityOriginData originData(const WebCore::SecurityOrigin& origin) { return origin.data(); }
    // Parks the loader and asks the UI process where a navigation response goes, for Swift's
    // sendDidReceiveResponseWithPotentialProcessSwap once it decided the response may change process.
    void considerProcessSwapForNavigationResponse(const WebCore::ResourceResponse&, PrivateRelayed, bool needsContinueDidReceiveResponseMessage, WebCore::BrowsingContextGroupSwitchDecision, WebCore::NavigationResponseProcessSwapReason);
    void failWhileHandlingResponse(const WebCore::ResourceError&);

    NODELETE bool isAppInitiated();

#if ENABLE(CONTENT_FILTERING)
    bool continueAfterServiceWorkerReceivedData(const WebCore::SharedBuffer&);
    bool continueAfterServiceWorkerReceivedResponse(const WebCore::ResourceResponse&);
    void serviceWorkerDidFinish();
#endif

    void willSendServiceWorkerRedirectedRequest(WebCore::ResourceRequest, WebCore::ResourceRequest redirectRequest, WebCore::ResourceResponse);

    void useRedirectionForCurrentNavigation(WebCore::ResourceResponse&&);

private:
    NetworkResourceLoader(NetworkResourceLoadParameters&&, NetworkConnectionToWebProcess&, CompletionHandler<void(const WebCore::ResourceError&, const WebCore::ResourceResponse, Vector<uint8_t>&&)>&&);

    friend struct NetworkResourceLoaderTestSupportAccess;

    // IPC::MessageSender
    IPC::Connection* messageSenderConnection() const override;
    uint64_t messageSenderDestinationID() const override { return m_parameters.identifier->toUInt64(); }

#if ENABLE(CONTENT_FILTERING)
    // ContentFilterClient
    void dataReceivedThroughContentFilter(const WebCore::SharedBuffer&) final;
    WebCore::ResourceError contentFilterDidBlock(WebCore::ContentFilterUnblockHandler&&, String&& unblockRequestDeniedScript) final;
    void cancelMainResourceLoadForContentFilter(const WebCore::ResourceError&) final;
    void handleProvisionalLoadFailureFromContentFilter(const URL& blockedPageURL, WebCore::SubstituteData&&) final;
#if HAVE(WEBCONTENTRESTRICTIONS)
#if HAVE(WEBCONTENTRESTRICTIONS_PATH_SPI)
    String webContentRestrictionsConfigurationPath() const final;
#endif
    URL mainDocumentURL() const final { return m_parameters.mainDocumentURL; }
#endif
#endif

    void processClearSiteDataHeader(const WebCore::ResourceResponse&, CompletionHandler<void()>&&);
    void processUseAsDictionaryHeader(const WebCore::ResourceResponse&);
    void storeCompressionDictionaryIfNeeded(const WebCore::ResourceResponse&, RefPtr<WebCore::FragmentedSharedBuffer>&&);

    bool canUseCache(const WebCore::ResourceRequest& request) const { return canUseCacheForProtocol(request.url().protocolIsInHTTPFamily()); }
    bool canUseCacheForProtocol(bool isInHTTPFamily) const;
    bool canUseCachedRedirect(const WebCore::ResourceRequest&) const;

    void tryStoreAsCacheEntry();
    // Takes a main frame load's entry from the session's prefetch cache, then retrieves with it or from the disk cache.
    SWIFT_MAIN_ACTOR void retrieveCacheEntry(WebCore::ResourceRequest);
    void retrieveCacheEntryWithPrefetchedEntry(const WebCore::ResourceRequest&, bool hasPrefetchedEntry, const WebCore::ResourceResponse& prefetchedResponse, PrivateRelayed, RefPtr<WebCore::FragmentedSharedBuffer> prefetchedBuffer, const WebCore::ResourceRequest& prefetchedRedirectRequest);
#if ENABLE(SHAREABLE_RESOURCE)
    // For NetworkResourceLoader.sendResultForCacheEntry, which cannot hold the move-only handle: sends the body as a
    // shareable resource, unless it has none or the content filter blocks it.
    enum class CacheEntryResourceDelivery : uint8_t { NotShareable, Sent, BlockedByContentFilter };
    CacheEntryResourceDelivery sendCacheEntryAsShareableResource(const NetworkCache::ShareableResourcePtr&, const NetworkCache::FragmentedBufferPtr&);
#endif
    // For NetworkResourceLoader.sendResultForCacheEntry, which cannot borrow a RefPtr's buffer.
    void sendCacheEntryBuffer(const NetworkCache::FragmentedBufferPtr& buffer) { sendBuffer(*buffer); }
    // Swift cannot make the inspector's metrics, which are RefCounted: these are a cache hit's, which sent no bytes.
    static void setNoBytesSentAdditionalNetworkLoadMetrics(WebCore::NetworkLoadMetrics& metrics)
    {
        Ref additionalMetrics = WebCore::AdditionalNetworkLoadMetricsForWebInspector::create();
        additionalMetrics->requestHeaderBytesSent = 0;
        additionalMetrics->requestBodyBytesSent = 0;
        additionalMetrics->responseHeaderBytesReceived = 0;
        metrics.additionalNetworkLoadMetricsForWebInspector = WTF::move(additionalMetrics);
    }
    // Swift implements validateCacheEntry and dispatchWillSendRequestForCacheEntry, given what they read of the entry by
    // value: a header Swift imports cannot name the entry, which the caller keeps.
    void validateCacheEntry(WebCore::ResourceResponse cachedResponse);
    void dispatchWillSendRequestForCacheEntry(WebCore::ResourceRequest, WebCore::ResourceRequest redirectRequest, WebCore::ResourceResponse redirectResponse);

    // For the loader's Swift response checks: the response's Content-Security-Policy, with the loader as its client,
    // and the report of a Cross-Origin-Embedder-Policy inheritance violation, with the loader's first response URL.
    NetworkResourceLoaderFrameAncestorsPolicy frameAncestorsPolicy(const WebCore::ResourceResponse&);
    void reportCOEPInheritenceViolation(const URL& embedderURL, const String& endpoint, WebCore::COEPDisposition, const String& type);


    enum class FirstLoad : bool { No, Yes };
    void startNetworkLoad(WebCore::ResourceRequest&&, FirstLoad);
    bool shouldFetchWithCompressionDictionary(const WebCore::ResourceRequest&) const;
    void continueStartNetworkLoad(WebCore::ResourceRequest&&, NetworkLoadParameters&&);
    void continueDidReceiveResponse();
    void didReceiveMainResourceResponse(const WebCore::ResourceResponse&);

    using LoadResult = NetworkResourceLoadResult;
    void cleanup(LoadResult);
    // Tells the connection the load's activity ended. NetworkActivityTracker is a C++ class Swift does not import.
    void stopTrackingLoadActivity(LoadResult);

    // For the loader's Swift members: the holders kept in C++ (the cache, the synchronous reply, the service worker
    // fetch task and the deferred messages) answer through these.
    bool hasCache() const { return !!m_cache; }
    // Ends, or fails, the pending request body stream, for the web process's stream messages. A load without one is a
    // programming error (it asserts) and the call does nothing.
    void endPendingStream();
    void failPendingStream();
    // Whether the load needs certificate information that `response` lacks. Swift imports certificateInfo() as a pointer.
    bool isMissingNeededCertificateInfo(const WebCore::ResourceResponse& response) const { return m_parameters.needsCertificateInfo && !response.certificateInfo(); }
    size_t cacheCapacity() const;
    void removeCachedRequest(const WebCore::ResourceRequest&);
    size_t responseCompletionHandlerCount() const { return m_responseCompletionHandlers.size(); }
    // Answers the oldest response completion handler, if any, with Use, then delivers what was deferred behind it.
    void useFirstResponseCompletionHandler();
    // Moves `completionHandler` to the back of the handlers waiting for ContinueDidReceiveResponse, leaving it empty.
    void appendResponseCompletionHandler(ResponseCompletionHandler& completionHandler) { m_responseCompletionHandlers.append(WTF::move(completionHandler)); }
    void setSynchronousLoadResponse(WebCore::ResourceResponse&&);
    // Fails the load with `error` from the run loop, unless the network load is gone by then.
    void failLoadingSoonIfStillLoading(WebCore::ResourceError&&);
    // The info is an optional holding a Swift struct, cleared here in C++.
    void clearCompressionDictionaryInfoForCache();
    // Answers the validation request, if any, in the cache its entry came from, which Swift does not reach.
    void updateCacheEntryForValidationIfNeeded();
    // The load checker's verdict on the response for the network load's current request, which Swift reads by
    // reference only through a copy. Sets the network load's timing allow failed flag when it passes.
    void stopBufferingTimer() { m_bufferingTimer.stop(); }
    bool deferBufferWhileProcessingResponse(const WebCore::FragmentedSharedBuffer&);
    bool deferFailureWhileProcessingResponse(const WebCore::ResourceError&);
    // In the .cpp, where WebKit-Swift.h completes the state that holds the entry.
    void clearCacheEntryForValidation();
    bool hasCacheEntryForValidation() const;
    void reportBlockedKnownTrackerIfNeeded(const WebCore::ResourceError&);
    
    void platformDidReceiveResponse(const WebCore::ResourceResponse&);

    void startBufferingTimerIfNeeded();
    void bufferingTimerFired();
    void sendBuffer(const WebCore::FragmentedSharedBuffer&);

    void consumeSandboxExtensions();
    void invalidateSandboxExtensions();

    void checkForQualifiedServerTrust(const WebCore::ResourceResponse&);

#if !RELEASE_LOG_DISABLED
    void logCookieInformation() const;
#endif

    WebCore::ResourceResponse sanitizeResponseIfPossible(WebCore::ResourceResponse, WebCore::ResourceResponse::SanitizationType);

    // ContentSecurityPolicyClient. Swift implements addConsoleMessageWithMessage, by value: a `const&` parameter is not
    // safe for an @implementation. The request identifier is unused.
    void addConsoleMessage(MessageSource messageSource, MessageLevel messageLevel, const String& message, unsigned long = 0) final { addConsoleMessageWithMessage(messageSource, messageLevel, String { message }); }
    void addConsoleMessageWithMessage(MessageSource, MessageLevel, String);
    // Swift implements enqueueSecurityPolicyViolationEventWithEventInit, by value: an @implementation does not take `&&`.
    void enqueueSecurityPolicyViolationEvent(WebCore::SecurityPolicyViolationEventInit&& eventInit) final { enqueueSecurityPolicyViolationEventWithEventInit(WTF::move(eventInit)); }
    void enqueueSecurityPolicyViolationEventWithEventInit(WebCore::SecurityPolicyViolationEventInit);

    // HTTP 103 Early Hints.
    void handleEarlyHintsResponse(WebCore::ResourceResponse&&);
    // A request for url with the original request's first party for cookies and user agent.
    WebCore::ResourceRequest constructPreconnectRequest(URL);
    void startPreconnectTask(const URL& baseURL, const WebCore::LinkHeader&, const WebCore::ContentSecurityPolicy&);
    void startPreconnectTaskAfterContentRuleListCheck(NetworkLoadParameters&&, const URL& mainDocumentURL);
    void startPreconnectTaskIgnoringContentRuleLists(NetworkLoadParameters&&);

    // By value: a `const&` parameter is not safe for an @implementation.
    void logSlowCacheRetrieveIfNeeded(NetworkCache::RetrieveInfo);


    ResourceLoadInfo resourceLoadInfo();

#if ENABLE(CONTENT_FILTERING)
    void startContentFiltering(WebCore::ResourceRequest&&, CompletionHandler<void(WebCore::ResourceRequest)>&&);
#endif

    // ReportingClient
    void notifyReportObservers(Ref<WebCore::Report>&&) final;
    String endpointURIForToken(const String&) const final;
    void sendReportToEndpoints(const URL& baseURL, std::span<const String> endpointURIs, std::span<const String> endpointTokens, Ref<WebCore::FormData>&& report, WebCore::ViolationReportType) final;
    String httpUserAgent() const final { return originalRequest().httpUserAgent(); }
    NODELETE WebCore::FrameIdentifier frameIdentifierForReport() const;

    // Redirects. The members Swift implements take their arguments by value: an @implementation does not take `&&`.
    void willSendRedirectedRequestInternal(WebCore::ResourceRequest, WebCore::ResourceRequest redirectRequest, WebCore::ResourceResponse, IsFromServiceWorker, RedirectCompletionHandlerArgument);
#if ENABLE(CONTENT_FILTERING)
    // Gives the redirected request to the content filter, which continues with the request it lets through. Moves the
    // handler out of the RedirectCompletionHandler it is given.
    void filterRedirectedRequest(WebCore::ResourceRequest&&, WebCore::ResourceRequest&& redirectRequest, WebCore::ResourceResponse&&, IsFromServiceWorker, RedirectCompletionHandler&);
#endif
    void continueWillSendRedirectedRequestAfterContentFiltering(WebCore::ResourceRequest, WebCore::ResourceRequest redirectRequest, WebCore::ResourceResponse, IsFromServiceWorker, RedirectCompletionHandlerArgument);
    // For the loader's Swift redirect members: the calls on the objects kept in C++ (the cache, the load checker and
    // the network session).
    // Stores the redirect in the cache, if the load can use a cached redirect, with the max age cap the redirect
    // entry held for its validation gives.
    void storeRedirectInCacheIfNeeded(const WebCore::ResourceRequest&, const WebCore::ResourceRequest& redirectRequest, const WebCore::ResourceResponse& redirectResponse);
    // The max age cap to store a redirect of the load with. Removes the redirect entry held for its validation at the
    // prevalent resource age cap from the cache, if the loader holds one.
    NetworkCache::OptionalSeconds validateCacheEntryForMaxAgeCapValidation(const WebCore::ResourceRequest&, const WebCore::ResourceRequest& redirectRequest, const WebCore::ResourceResponse&);
    // Checks the redirect with the load checker, then calls continueAfterRedirectionCheck with the checked redirect,
    // or didFailRedirectionCheck with the error. Moves the handler out of the RedirectCompletionHandler it is given.
    void checkRedirectionWithLoadChecker(WebCore::ResourceRequest&&, WebCore::ResourceRequest&& redirectRequest, WebCore::ResourceResponse&&, WebCore::PrivateClickMeasurement::OptionalAttributionTriggerData&&, RedirectCompletionHandler&);
    SWIFT_MAIN_ACTOR void continueAfterRedirectionCheck(WebCore::ResourceRequest, WebCore::ResourceRequest redirectRequest, WebCore::ResourceResponse, WebCore::StoredCredentialsPolicy storedCredentialsPolicyBeforeCheck, WebCore::PrivateClickMeasurement::OptionalAttributionTriggerData, RedirectCompletionHandlerArgument);
    void didFailRedirectionCheck(WebCore::ResourceError, RedirectCompletionHandlerArgument);
    // Sends the redirect to the web process, whose answer continues the request unless it is not allowed. Moves the
    // handler out of the RedirectCompletionHandler it is given.
    void sendWillSendRequest(WebCore::ResourceRequest&& redirectRequest, WebCore::ResourceResponse&& redirectResponse, RedirectCompletionHandler&);
    bool hasRedirectionForCurrentNavigation() const { return !!m_redirectionForCurrentNavigation; }
    WebCore::ResourceResponse takeRedirectionForCurrentNavigation() { return WTF::move(*std::exchange(m_redirectionForCurrentNavigation, nullptr)); }

    // For the loader's Swift service worker members, which do not import the fetch task.
    void continueStartWithServiceWorker(WebCore::ResourceRequest);
    void serviceWorkerDidNotHandleFetch(uint64_t fetchIdentifier);

    std::optional<WebCore::NetworkLoadMetrics> computeResponseMetrics(const WebCore::ResourceResponse&) const;

    void startRequest(const WebCore::ResourceRequest&);

    NODELETE bool shouldSendResourceLoadMessages() const;

    void sendDidReceiveDataMessage(const WebCore::FragmentedSharedBuffer&);

#if ENABLE(CONTENT_EXTENSIONS)
    void updateBytesTransferredOverNetwork(size_t bytesTransferredOverNetwork);
    void reportNetworkUsageToAllSharedWorkerObjects(WebCore::SharedWorkerIdentifier, size_t bytesTransferredOverNetworkDelta);
    void reportNetworkUsageToAllServiceWorkerClients(WebCore::ServiceWorkerIdentifier, size_t bytesTransferredOverNetworkDelta);
#endif

#if ENABLE(BLOCKING_OF_LOCAL_FILE_LOADS_WITHOUT_SANDBOX_EXTENSION)
    bool isLocalFileLoadAllowed(const URL&);
#endif

#if USE(QUICK_LOOK)
    void removeQuickLookTemporaryFilesIfNeeded(const String& folder);
#endif

    // The Swift class, which Swift sees as an incomplete class of its own: a C++ declaration of the Swift class's
    // name would shadow it there.
#ifndef __swift__
    using Impl = NetworkResourceLoaderImpl;
#else
    class Impl;
#endif
    NetworkResourceLoadParameters m_parameters;
    std::unique_ptr<Impl, SwiftImplDeleter<Impl>> m_impl;
    // The load's own state that its Swift members read and write.
    unsigned m_redirectCount { 0 };
    bool m_isAllowedToAskUserForCredentials;
    bool m_shouldCaptureExtraNetworkLoadMetrics;
    bool m_canUseCompressionDictionary { false };
    bool m_hasReceivedEarlyHints { false };
    bool m_hasConsumedSandboxExtensions { false };
    // The service worker's timings, if a service worker took part, which the web process gets with the response.
    OptionalServiceWorkerTimingInfo m_serviceWorkerTiming;
    Vector<Ref<SandboxExtension>> m_extensionsToRevoke;

    Ref<NetworkConnectionToWebProcess> m_connection;

    RefPtr<NetworkLoad> m_networkLoad;

    WebCore::ResourceResponse m_response;

    WebCore::SharedBufferBuilder m_bufferedData;

    const std::unique_ptr<SynchronousLoadData> m_synchronousLoadData;
    Vector<Ref<WebCore::BlobDataFileReference>> m_fileReferences;

    const RefPtr<WebCore::PendingStreamState> m_pendingStreamState;

    bool m_wasStarted { false };
    size_t m_numBytesReceived { 0 };
#if ENABLE(CONTENT_EXTENSIONS)
    size_t m_bytesTransferredOverNetwork { 0 };
#endif

    WebCore::Timer m_bufferingTimer;
    NetworkCache::NetworkCachePtr m_cache;
    WebCore::SharedBufferBuilder m_bufferedDataForCache;
    std::optional<NetworkCache::CompressionDictionaryInfo> m_compressionDictionaryInfoForCache;
    bool m_isWaitingContinueWillSendRequestForCachedRedirect { false };
    const Ref<NetworkLoadChecker> m_networkLoadChecker;
    bool m_shouldRestartLoad { false };
    // Holds the completion handler of the response currently awaiting ContinueDidReceiveResponse from the WebProcess.
    // Multipart/x-mixed-replace can add more than one when the network layer does not serialize the parts itself
    // (see HAVE(BROKEN_MULTIPART_RESPONSE_FLOW_CONTROL)), hence a Deque rather than a single handler: every handler
    // is still answered rather than destroyed. Added by 313118@main.
    Deque<ResponseCompletionHandler> m_responseCompletionHandlers;

#if HAVE(BROKEN_MULTIPART_RESPONSE_FLOW_CONTROL)
    // The network layer can deliver follow-up multipart/x-mixed-replace parts (and their data, and the end of the
    // load) before the WebProcess has answered ContinueDidReceiveResponse for the previous part, whose content-policy
    // check is asynchronous. The WebProcess must not see anything past a response it has not validated yet, so while a
    // response is outstanding every message is queued here and replayed in order from continueDidReceiveResponse().
    // See deliverDeferredMessages() / didReceiveResponse().
    struct DeferredResponse {
        WebCore::ResourceResponse response;
        PrivateRelayed privateRelayed;
        ResponseCompletionHandler completionHandler;
    };
    using DeferredMessage = WTF::Variant<DeferredResponse, Ref<const WebCore::FragmentedSharedBuffer>, WebCore::NetworkLoadMetrics, WebCore::ResourceError>;
    Deque<DeferredMessage> m_deferredMessages;
    // Bounds how much data we retain on behalf of a WebProcess that never answers ContinueDidReceiveResponse,
    // so that it cannot grow the network process' memory without limit.
    size_t m_deferredMessagesSize { 0 };
    // Whether a response is being processed, from the moment didReceiveResponse() starts on it until its completion
    // handler runs. Tracked explicitly rather than derived from m_responseCompletionHandlers, because
    // didReceiveResponse() can take asynchronous steps (processClearSiteDataHeader()) before appending the handler,
    // and nothing may be delivered to the WebProcess in that window.
    bool m_isProcessingResponse { false };
#endif

    bool m_isKeptAlive { false };
    bool m_didSendResponse { false };
    bool m_isDone { false };

    std::optional<NetworkActivityTracker> m_networkActivityTracker;
    RefPtr<ServiceWorkerFetchTask> m_serviceWorkerFetchTask;
    WeakPtr<WebCore::SWServerRegistration> m_serviceWorkerRegistration;

    const NetworkResourceLoadIdentifier m_resourceLoadID;
    WebCore::ResourceResponse m_redirectResponse;
    URL m_firstResponseURL; // First URL in response's URL list (https://fetch.spec.whatwg.org/#concept-response-url-list).
    std::optional<WebCore::CrossOriginOpenerPolicyEnforcementResult> m_currentCoopEnforcementResult;

#if ENABLE(CONTENT_FILTERING)
    RefPtr<WebCore::ContentFilter> m_contentFilter;
    WebCore::ContentFilterUnblockHandler m_unblockHandler;
    String m_unblockRequestDeniedScript;
#endif

    PrivateRelayed m_privateRelayed { PrivateRelayed::No };
    MemoryCompactRobinHoodHashMap<String, String> m_reportingEndpoints;

    std::unique_ptr<WebCore::ResourceResponse> m_redirectionForCurrentNavigation;

#if USE(QUICK_LOOK)
    String m_temporaryQuickLookFilename;
    FileSystem::FileHandle m_temporaryQuickLookFileHandle;
#endif
} SWIFT_SHARED_REFERENCE(.ref, .deref) SWIFT_RETURNED_AS_UNRETAINED_BY_DEFAULT;

// For the loader's Swift, whose disk cache retrieve completes after a loader that may be gone.
using WeakPtrNetworkResourceLoader = WeakPtr<NetworkResourceLoader>;

} // namespace WebKit
