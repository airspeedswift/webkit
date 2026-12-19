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

#include "config.h"
#include "NetworkResourceLoader.h"

#include "ArgumentCoders.h"
#include "FormDataReference.h"
#include "LoadedWebArchive.h"
#include "Logging.h"
#include "MessageSenderInlines.h"
#include "NavigationResponseProcessSwap.h"
#include "NetworkCache.h"
#include "NetworkConnectionToWebProcess.h"
#include "NetworkConnectionToWebProcessMessages.h"
#include "NetworkLoad.h"
#include "NetworkLoadChecker.h"
#include "NetworkLoadParameters.h"
#include "NetworkOriginAccessPatterns.h"
#include "NetworkProcess.h"
#include "NetworkProcessConnectionMessages.h"
#include "NetworkProcessProxyMessages.h"
#include "NetworkSchemeRegistry.h"
#include "NetworkSession.h"
#include "NetworkStorageManager.h"
#include "NetworkStorageSession.h"
#include "PreconnectTask.h"
#include "PrivateRelayed.h"
#include "QualifiedServerTrustFetch.h"
#include "ResourceLoadInfo.h"
#include "ServiceWorkerFetchTask.h"
#include "SharedBufferReference.h"
#include "SwiftCoding.h"
#include "WebErrors.h"
#include "WebFrameProxyFromNetworkProcessMessages.h"
#include "WebKit-Swift.h"
#include "WebLoaderStrategy.h"
#include "WebPageMessages.h"
#include "WebResourceLoaderMessages.h"
#include "WebSWServerConnection.h"
#include "WebSharedWorkerServer.h"
#include "WebsiteDataStore.h"
#include "WebsiteDataStoreParameters.h"
#include <WebCore/BlobDataFileReference.h>
#include <WebCore/COEPInheritenceViolationReportBody.h>
#include <WebCore/CORPViolationReportBody.h>
#include <WebCore/CacheValidation.h>
#include <WebCore/CertificateInfo.h>
#include <WebCore/ClientOrigin.h>
#include <WebCore/ContentSecurityPolicy.h>
#include <WebCore/CrossOriginEmbedderPolicy.h>
#include <WebCore/DiagnosticLoggingClient.h>
#include <WebCore/DiagnosticLoggingKeys.h>
#include <WebCore/DocumentIsolationPolicy.h>
#include <WebCore/ExceptionOr.h>
#include <WebCore/HTTPParsers.h>
#include <WebCore/HTTPStatusCodes.h>
#include <WebCore/LegacySchemeRegistry.h>
#include <WebCore/LinkHeader.h>
#include <WebCore/LinkRelAttribute.h>
#include <WebCore/LocalNetworkAccess.h>
#include <WebCore/MIMETypeRegistry.h>
#include <WebCore/NetworkLoadMetrics.h>
#include <WebCore/OriginAccessPatterns.h>
#include <WebCore/PendingStreamState.h>
#include <WebCore/RFC8941.h>
#include <WebCore/RegistrableDomain.h>
#include <WebCore/ReportingScope.h>
#include <WebCore/ResourceLoaderOptions.h>
#include <WebCore/SWServer.h>
#include <WebCore/SameSiteInfo.h>
#include <WebCore/SecurityOrigin.h>
#include <WebCore/SecurityOriginData.h>
#include <WebCore/SecurityPolicy.h>
#include <WebCore/ShareableResource.h>
#include <WebCore/SharedBuffer.h>
#include <WebCore/URLPattern.h>
#include <WebCore/URLPatternOptions.h>
#include <WebCore/ViolationReportType.h>
#include <wtf/Borrow.h>
#include <wtf/CallbackAggregator.h>
#include <wtf/CheckedArithmetic.h>
#include <wtf/RunLoop.h>
#include <wtf/text/MakeString.h>

#if ENABLE(CONTENT_EXTENSIONS)
#include "NetworkContentRuleListManager.h"
#include <WebCore/ContentExtensionsBackend.h>
#include <WebCore/ContentRuleListResults.h>
#endif

#if USE(QUICK_LOOK)
#include <WebCore/PreviewConverter.h>
#endif

#if ENABLE(CONTENT_FILTERING)
#include <WebCore/ContentFilter.h>
#include <WebCore/ContentFilterUnblockHandler.h>
#endif

#if HAVE(BROWSERENGINEKIT_WEBCONTENTFILTER)
#include "WebParentalControlsURLFilter.h"
#endif

#if PLATFORM(COCOA)
#include "NetworkDataTaskCocoa.h"
#include "PathsBlockedForSandboxExtensions.h"
#include <wtf/cocoa/RuntimeApplicationChecksCocoa.h>
#endif

#define LOADER_RELEASE_LOG_WITH_THIS(thisPtr, fmt, ...) RELEASE_LOG(Network, "%p - [pageProxyID=%" PRIu64 ", webPageID=%" PRIu64 ", frameID=%" PRIu64 ", resourceID=%" PRIu64 ", isMainResource=%d, destination=%u, isSynchronous=%d] NetworkResourceLoader::" fmt, WTF::getPtr(thisPtr), thisPtr->webPageProxyID().toUInt64(), thisPtr->pageID().toUInt64(), thisPtr->frameID().toUInt64(), thisPtr->coreIdentifier().toUInt64(), thisPtr->isMainResource(), static_cast<unsigned>(thisPtr->m_parameters.options.destination), thisPtr->isSynchronous(), ##__VA_ARGS__)
#define LOADER_RELEASE_LOG(fmt, ...) RELEASE_LOG(Network, "%p - [pageProxyID=%" PRIu64 ", webPageID=%" PRIu64 ", frameID=%" PRIu64 ", resourceID=%" PRIu64 ", isMainResource=%d, destination=%u, isSynchronous=%d] NetworkResourceLoader::" fmt, this, webPageProxyID().toUInt64(), pageID().toUInt64(), frameID().toUInt64(), coreIdentifier().toUInt64(), isMainResource(), static_cast<unsigned>(m_parameters.options.destination), isSynchronous(), ##__VA_ARGS__)
#define LOADER_RELEASE_LOG_DEBUG(fmt, ...) RELEASE_LOG_DEBUG(Network, "%p - [pageProxyID=%" PRIu64 ", webPageID=%" PRIu64 ", frameID=%" PRIu64 ", resourceID=%" PRIu64 ", isMainResource=%d, destination=%u, isSynchronous=%d] NetworkResourceLoader::" fmt, this, webPageProxyID().toUInt64(), pageID().toUInt64(), frameID().toUInt64(), coreIdentifier().toUInt64(), isMainResource(), static_cast<unsigned>(m_parameters.options.destination), isSynchronous(), ##__VA_ARGS__)
#define LOADER_RELEASE_LOG_ERROR(fmt, ...) RELEASE_LOG_ERROR(Network, "%p - [pageProxyID=%" PRIu64 ", webPageID=%" PRIu64 ", frameID=%" PRIu64 ", resourceID=%" PRIu64 ", isMainResource=%d, destination=%u, isSynchronous=%d] NetworkResourceLoader::" fmt, this, webPageProxyID().toUInt64(), pageID().toUInt64(), frameID().toUInt64(), coreIdentifier().toUInt64(), isMainResource(), static_cast<unsigned>(m_parameters.options.destination), isSynchronous(), ##__VA_ARGS__)
#define LOADER_RELEASE_LOG_FAULT(fmt, ...) RELEASE_LOG_FAULT(Network, "%p - [pageProxyID=%" PRIu64 ", webPageID=%" PRIu64 ", frameID=%" PRIu64 ", resourceID=%" PRIu64 ", isMainResource=%d, destination=%u, isSynchronous=%d] NetworkResourceLoader::" fmt, this, webPageProxyID().toUInt64(), pageID().toUInt64(), frameID().toUInt64(), coreIdentifier().toUInt64(), isMainResource(), static_cast<unsigned>(m_parameters.options.destination), isSynchronous(), ##__VA_ARGS__)

namespace WebKit {
using namespace WebCore;

static_assert(std::string_view(errorDomainWebKitInternal.characters(), errorDomainWebKitInternal.length()) == "WebKitInternal", "The domain NetworkResourceLoader.swift repeats");

#if HAVE(BROKEN_MULTIPART_RESPONSE_FLOW_CONTROL)
// Upper bounds on what may accumulate in m_deferredMessages while the WebProcess has not yet answered
// ContinueDidReceiveResponse. Generous for a fast load whose data outruns the content-policy check, but keeps a
// WebProcess that never answers from growing the network process' memory without limit.
static constexpr size_t maximumDeferredMessagesSize = 100 * MB;
static constexpr size_t maximumDeferredMessageCount = 1024;
#endif

NetworkResourceLoader::NetworkResourceLoader(NetworkResourceLoadParameters&& parameters, NetworkConnectionToWebProcess& connection, CompletionHandler<void(const ResourceError&, const ResourceResponse, Vector<uint8_t>&&)>&& synchronousReply)
    : m_parameters { WTF::move(parameters) }
    , m_impl(new Impl(Impl::init()))
    , m_isAllowedToAskUserForCredentials(m_parameters.clientCredentialPolicy == ClientCredentialPolicy::MayAskClientForCredentials)
    , m_shouldCaptureExtraNetworkLoadMetrics(connection.captureExtraNetworkLoadMetricsEnabled())
    , m_connection { connection }
    , m_fileReferences(connection.resolveBlobReferences(m_parameters))
    , m_bufferingTimer { *this, &NetworkResourceLoader::bufferingTimerFired }
    , m_networkLoadChecker { NetworkLoadChecker::create(this, &connection.schemeRegistry(), FetchOptions { m_parameters.options },
        sessionID(), webPageProxyID(), HTTPHeaderMap { m_parameters.originalRequestHeaders }, URL { m_parameters.request.url() },
        URL { m_parameters.documentURL }, m_parameters.sourceOrigin.copyRef(), m_parameters.topOrigin.copyRef(), m_parameters.parentOrigin(),
        m_parameters.preflightPolicy, originalRequest().httpReferrer(), m_parameters.allowPrivacyProxy, m_parameters.advancedPrivacyProtections,
        connection.captureExtraNetworkLoadMetricsEnabled(), isMainFrameLoad() ? NetworkLoadChecker::LoadType::MainFrame : NetworkLoadChecker::LoadType::Other) }
    , m_resourceLoadID { NetworkResourceLoadIdentifier::generate() }
{
    ASSERT(RunLoop::isMain());

    if (CheckedPtr session = NetworkProcess::singleton().networkSession(sessionID())) {
        if (auto* cache = session->cache())
            m_cache = NetworkCache::retainedCopy(*cache);
    }

    if (m_parameters.cspResponseHeaders)
        m_networkLoadChecker->setCSPResponseHeaders(ContentSecurityPolicyResponseHeaders { m_parameters.cspResponseHeaders.value() });
    m_networkLoadChecker->setParentCrossOriginEmbedderPolicy(m_parameters.parentCrossOriginEmbedderPolicy);
    m_networkLoadChecker->setCrossOriginEmbedderPolicy(m_parameters.crossOriginEmbedderPolicy);
    m_networkLoadChecker->setDocumentIsolationPolicy(m_parameters.documentIsolationPolicy);
#if ENABLE(CONTENT_EXTENSIONS)
    m_networkLoadChecker->setContentExtensionController(URL { m_parameters.mainDocumentURL }, URL { m_parameters.frameURL }, m_parameters.userContentControllerIdentifier);
#endif
    if (synchronousReply)
        lazyInitialize(m_synchronousLoadData, makeUnique<SynchronousLoadData>(WTF::move(synchronousReply)));

    if (RefPtr body = m_parameters.request.httpBody()) {
        if (body->isPendingStream()) {
            lazyInitialize(m_pendingStreamState, PendingStreamState::create());
            body->setPendingStreamState(*m_pendingStreamState);
        }
    }
}

NetworkResourceLoader::~NetworkResourceLoader()
{
    ASSERT(RunLoop::isMain());
    ASSERT(!m_networkLoad);
    ASSERT(!m_serviceWorkerFetchTask);
    ASSERT(!isSynchronous() || !m_synchronousLoadData->delayedReply);
    ASSERT(m_fileReferences.isEmpty());
#if HAVE(BROKEN_MULTIPART_RESPONSE_FLOW_CONTROL)
    // Before answering the handlers: answering one runs the wrapper installed by didReceiveResponse(), which would
    // otherwise try to deliver deferred messages from here.
    cancelDeferredMessages();
#endif
    while (!m_responseCompletionHandlers.isEmpty())
        m_responseCompletionHandlers.takeFirst()(PolicyAction::Ignore);
}

size_t NetworkResourceLoader::cacheCapacity() const
{
    return m_cache->capacity();
}

void NetworkResourceLoader::removeCachedRequest(const ResourceRequest& request)
{
    m_cache->removeRequest(request);
}

void NetworkResourceLoader::clearCacheEntryForValidation()
{
    m_impl->takeCacheEntryForValidation();
}

bool NetworkResourceLoader::hasCacheEntryForValidation() const
{
    return m_impl->hasCacheEntryForValidation();
}

void NetworkResourceLoader::failLoadingSoonIfStillLoading(ResourceError&& error)
{
    RunLoop::mainSingleton().dispatch([protectedThis = Ref { *this }, error = WTF::move(error)] {
        if (protectedThis->m_networkLoad)
            protectedThis->didFailLoading(error);
    });
}

void NetworkResourceLoader::stopTrackingLoadActivity(LoadResult result)
{
    NetworkActivityTracker::CompletionCode code { };
    switch (result) {
    case LoadResult::Unknown:
        code = NetworkActivityTracker::CompletionCode::Undefined;
        break;
    case LoadResult::Success:
        code = NetworkActivityTracker::CompletionCode::Success;
        break;
    case LoadResult::Failure:
        code = NetworkActivityTracker::CompletionCode::Failure;
        break;
    case LoadResult::Cancel:
        code = NetworkActivityTracker::CompletionCode::Cancel;
        break;
    }
    Ref connection = m_connection;
    connection->stopTrackingResourceLoad(coreIdentifier(), code);
}

void NetworkResourceLoader::useFirstResponseCompletionHandler()
{
    if (!m_responseCompletionHandlers.isEmpty())
        m_responseCompletionHandlers.takeFirst()(PolicyAction::Use);

#if HAVE(BROKEN_MULTIPART_RESPONSE_FLOW_CONTROL)
    // Answering the handler above runs the wrapper installed by didReceiveResponse(), which releases the pipeline and
    // delivers what arrived while we waited. Cover the case where there was no handler left to answer.
    deliverDeferredMessages();
#endif
}

bool NetworkResourceLoader::deferBufferWhileProcessingResponse(const FragmentedSharedBuffer& buffer)
{
#if HAVE(BROKEN_MULTIPART_RESPONSE_FLOW_CONTROL)
    if (m_isProcessingResponse) {
        // The WebProcess has not validated the response this data belongs to yet (see didReceiveResponse()).
        if (m_deferredMessagesSize + buffer.size() > maximumDeferredMessagesSize) {
            failDueToExcessiveDeferredMessages();
            return true;
        }
        m_deferredMessagesSize += buffer.size();
        m_deferredMessages.append(Ref { buffer });
        return true;
    }
#else
    UNUSED_PARAM(buffer);
#endif
    return false;
}

bool NetworkResourceLoader::deferFailureWhileProcessingResponse(const ResourceError& error)
{
#if HAVE(BROKEN_MULTIPART_RESPONSE_FLOW_CONTROL)
    if (m_isProcessingResponse) {
        m_deferredMessages.append(error);
        return true;
    }
#else
    UNUSED_PARAM(error);
#endif
    return false;
}

void NetworkResourceLoader::reportBlockedKnownTrackerIfNeeded(const ResourceError& error)
{
#if ENABLE(ADVANCED_PRIVACY_PROTECTIONS)
    if (error.blockedKnownTracker()) {
        auto effectiveBlockedURL = error.failingURL();
        if (auto hostName = error.blockedTrackerHostName(); !hostName.isEmpty())
            effectiveBlockedURL.setHost(hostName);
        protect(NetworkProcess::singleton().parentProcessConnection())->send(Messages::NetworkProcessProxy::DidBlockLoadToKnownTracker(webPageProxyID(), WTF::move(effectiveBlockedURL)), 0);
    }
#else
    UNUSED_PARAM(error);
#endif
}

bool NetworkResourceLoader::canUseCachedRedirect(const ResourceRequest& request) const
{
    // Limit cached redirects to avoid cycles and other trouble.
    // Networking layer follows over 30 redirects but caching that many seems unnecessary.
    static constexpr unsigned maximumCachedRedirectCount = 5;
    return canUseCache(request) && !m_impl->hasCacheEntryForMaxAgeCapValidation() && m_redirectCount <= maximumCachedRedirectCount;
}

std::optional<NetworkLoadMetrics> NetworkResourceLoader::computeResponseMetrics(const ResourceResponse& response) const
{
    return Impl::responseMetrics(response, m_parameters.options.mode == FetchOptions::Mode::Navigate, m_redirectCount);
}

bool NetworkResourceLoader::isSynchronous() const
{
    return !!m_synchronousLoadData;
}

void NetworkResourceLoader::start()
{
    startRequest(originalRequest());
}

bool NetworkResourceLoader::isAllowedToAskUserForCredentials() const
{
    return m_isAllowedToAskUserForCredentials && m_networkLoadChecker->crossOriginEmbedderPolicyAllowsCredentials();
}

void NetworkResourceLoader::startRequest(const ResourceRequest& newRequest)
{
    ASSERT(RunLoop::isMain());
    LOADER_RELEASE_LOG("startRequest");

    m_networkActivityTracker = protect(connectionToWebProcess())->startTrackingResourceLoad(pageID(), coreIdentifier(), isMainFrameLoad());

    ASSERT(!m_wasStarted);
    m_wasStarted = true;

    m_networkLoadChecker->check(ResourceRequest { newRequest }, this, [weakThis = WeakPtr { *this }](auto&& result) {
        RefPtr protectedThis = weakThis;
        if (!protectedThis)
            return;

        if (!result.error.isNull()) {
            LOADER_RELEASE_LOG_WITH_THIS(protectedThis, "start: NetworkLoadChecker::check returned an error (error.domain=%" PUBLIC_LOG_STRING ", error.code=%d, isCancellation=%d)", makeUTF8CString(result.error.domain()), result.error.errorCode(), result.error.isCancellation());
            if (!result.error.isCancellation())
                protectedThis->didFailLoading(result.error);
            return;
        }

        if (result.isRedirection) {
            LOADER_RELEASE_LOG_WITH_THIS(protectedThis, "start: NetworkLoadChecker::check returned a synthetic redirect");
            protectedThis->m_isWaitingContinueWillSendRequestForCachedRedirect = true;
            protectedThis->willSendRedirectedRequest(WTF::move(result.request), WTF::move(result.redirectRequest), WTF::move(result.redirectResponse), [](auto) { });
            return;
        }

        LOADER_RELEASE_LOG_WITH_THIS(protectedThis, "start: NetworkLoadChecker::check is done");
        if (protectedThis->canUseCache(result.request)) {
            protectedThis->retrieveCacheEntry(WTF::move(result.request));
            return;
        }

        protectedThis->startNetworkLoad(WTF::move(result.request), FirstLoad::Yes);
    });
}

#if ENABLE(CONTENT_FILTERING)

void NetworkResourceLoader::startContentFiltering(ResourceRequest&& request, CompletionHandler<void(ResourceRequest)>&& completionHandler)
{
    if (!isMainResource()) {
        completionHandler(WTF::move(request));
        return;
    }
#if HAVE(BROWSERENGINEKIT_WEBCONTENTFILTER) && !HAVE(WEBCONTENTRESTRICTIONS_PATH_SPI) && PLATFORM(IOS)
    WebParentalControlsURLFilter::setSharedParentalControlsURLFilterIfNecessary();
#endif
    m_contentFilter = ContentFilter::create(*this, isMainFrameLoad() ? IsMainFrameLoad::Yes : IsMainFrameLoad::No);
    RefPtr contentFilter = m_contentFilter;
#if HAVE(AUDIT_TOKEN)
    contentFilter->setHostProcessAuditToken(protect(NetworkProcess::singleton())->sourceApplicationAuditToken());
#endif
    contentFilter->startFilteringMainResource(request.url());

    CompletionHandler<void(ResourceRequest)> completion = [contentFilter, completionHandler = WTF::move(completionHandler)](ResourceRequest&& request) mutable {
        ASSERT(isMainRunLoop());
        if (contentFilter && request.isNull())
            contentFilter->stopFilteringMainResource();
        completionHandler(WTF::move(request));
    };
    contentFilter->continueAfterWillSendRequest(WTF::move(request), ResourceResponse(), WTF::move(completion));
}

#endif

void NetworkResourceLoader::retrieveCacheEntryWithPrefetchedEntry(const ResourceRequest& request, bool hasPrefetchedEntry, const ResourceResponse& prefetchedResponse, PrivateRelayed prefetchedPrivateRelayed, RefPtr<FragmentedSharedBuffer> prefetchedBuffer, const ResourceRequest& prefetchedRedirectRequest)
{
    Ref protectedThis { *this };
    m_impl->retrieveCacheEntry(this, *m_cache, request, hasPrefetchedEntry, prefetchedResponse, prefetchedPrivateRelayed, WTF::move(prefetchedBuffer), prefetchedRedirectRequest);
}

#if ENABLE(BLOCKING_OF_LOCAL_FILE_LOADS_WITHOUT_SANDBOX_EXTENSION)
bool NetworkResourceLoader::isLocalFileLoadAllowed(const URL& url)
{
    bool pathIsAllowed = !pathIsBlockedForSandboxExtensions(url.fileSystemPath());
    LOADER_RELEASE_LOG("isLocalFileLoadAllowed: allowed = %d, path = %{public}s", pathIsAllowed, makeUTF8CString(url.fileSystemPath()));
    return pathIsAllowed;
}
#endif // ENABLE(BLOCKING_OF_LOCAL_FILE_LOADS_WITHOUT_SANDBOX_EXTENSION)

void NetworkResourceLoader::startNetworkLoad(ResourceRequest&& request, FirstLoad load)
{
    if (request.url().protocolIsFile() && !m_parameters.resourceSandboxExtension) {
        // Record when a file-load sandbox extension failed to reach the Networking process.
        LOADER_RELEASE_LOG_ERROR("startNetworkLoad: local file load, resourceSandboxExtension not provided");
    }
#if ENABLE(BLOCKING_OF_LOCAL_FILE_LOADS_WITHOUT_SANDBOX_EXTENSION)
        if (request.url().protocolIsFile() && !isLocalFileLoadAllowed(request.url())) {
            LOADER_RELEASE_LOG("startNetworkLoad: stop local file load because a sandbox extension is not provided");
            didFailLoading(internalError(request.url()));
            return;
        }
#endif // ENABLE(BLOCKING_OF_LOCAL_FILE_LOADS_WITHOUT_SANDBOX_EXTENSION)

    if (load == FirstLoad::Yes) {
        consumeSandboxExtensions();

        if (isSynchronous() || m_parameters.maximumBufferingTime > 0_s)
            m_bufferedData.empty();

        if (canUseCache(request)) {
            m_bufferedDataForCache.empty();
            m_compressionDictionaryInfoForCache.reset();
        }
    }

    NetworkLoadParameters parameters = m_parameters.networkLoadParameters();
    parameters.networkActivityTracker = m_networkActivityTracker;
    if (parameters.storedCredentialsPolicy == WebCore::StoredCredentialsPolicy::Use)
        parameters.storedCredentialsPolicy = m_networkLoadChecker->storedCredentialsPolicy();
    // NetworkLoadChecker::check() normally turns cookies off, but it doesn't run when
    // serviceWorkerDidNotHandle() restarts a load because its service worker didn't respond.
    // FIXME: Restart those loads through NetworkLoadChecker::check() instead, so that their
    // credentials are handled as for any other load.
    if (!m_networkLoadChecker->crossOriginEmbedderPolicyAllowsCredentials())
        request.setAllowCookies(false);

    parameters.siteIsolationEnabled = connectionToWebProcess().sharedPreferencesForWebProcess()->siteIsolationEnabled;

    CheckedPtr networkSession = protect(connectionToWebProcess())->networkSession();
    if (!networkSession) {
        WTFLogAlways("Attempted to create a NetworkLoad with a session (id=%" PRIu64 ") that does not exist.", sessionID().toUInt64());
        LOADER_RELEASE_LOG_ERROR("startNetworkLoad: Attempted to create a NetworkLoad for a session that does not exist (sessionID=%" PRIu64 ")", sessionID().toUInt64());
        protect(NetworkProcess::singleton())->logDiagnosticMessage(webPageProxyID(), WebCore::DiagnosticLoggingKeys::internalErrorKey(), WebCore::DiagnosticLoggingKeys::invalidSessionIDKey(), WebCore::ShouldSample::No);
        didFailLoading(internalError(request.url()));
        return;
    }

    if (request.wasSchemeOptimisticallyUpgraded()) {
        double optimisticUpgradeTimeout { 3 };
        if (double average = networkSession->currentHTTPSConnectionAverageTiming())
            optimisticUpgradeTimeout = average;
        request.setTimeoutInterval(optimisticUpgradeTimeout);
    }

    LOADER_RELEASE_LOG("startNetworkLoad: (isFirstLoad=%d, timeout=%f)", load == FirstLoad::Yes, request.timeoutInterval());

    if (request.url().protocolIsBlob()) {
        ASSERT(parameters.topOrigin);
        parameters.blobFileReferences = networkSession->blobRegistry().filesInBlob(originalRequest().url(), parameters.topOrigin ? std::optional { parameters.topOrigin->data() } : std::nullopt);
    }

    m_canUseCompressionDictionary = shouldFetchWithCompressionDictionary(request);
    if (m_canUseCompressionDictionary) {
        auto destination = m_parameters.options.destination;
        parameters.compressionDictionary = CompressionDictionaryParameters { destination, { }, m_parameters.options.mode == FetchOptions::Mode::NoCors };

        // https://fetch.spec.whatwg.org/#http-network-compression-dictionary-fetch
        // To be added with https://github.com/whatwg/fetch/pull/1854
        // 8. Let bestMatch be the result of finding the best matching dictionary in
        //    compressionDictionaryCache for request.
        // 9. If bestMatch is null, then return the result of running fallback.
        // 10-12. Available-Dictionary, Dictionary-ID and the Accept-Encoding update are left to
        //        the network layer, which has to redo this for a redirect anyway.
        if (auto match = m_cache->bestCompressionDictionaryMatch(request, destination))
            parameters.compressionDictionary->match = CompressionDictionaryParameters::Match { match->key, match->hash, match->id };
    }

    continueStartNetworkLoad(WTF::move(request), WTF::move(parameters));
}

// https://fetch.spec.whatwg.org/#http-network-compression-dictionary-fetch
// To be added with https://github.com/whatwg/fetch/pull/1854
bool NetworkResourceLoader::shouldFetchWithCompressionDictionary(const ResourceRequest& request) const
{
    if (!protect(connectionToWebProcess())->compressionDictionaryEnabled() || !canUseCache(request))
        return false;

    // 3. If request's mode is "no-cors", then return the result of running fallback.
    // Same-origin is allowed through: what this step guards against is an opaque response, and the
    // WPT tests require a no-cors subresource of its own origin to be served a dictionary.
    if (m_parameters.options.mode == FetchOptions::Mode::NoCors && !m_networkLoadChecker->isSameOriginRequest())
        return false;

    // 4. If the user agent is configured to block cookies for request, then return the result of
    //    running fallback.
    CheckedPtr networkStorageSession = NetworkProcess::singleton().storageSession(sessionID());
    if (!networkStorageSession || networkStorageSession->shouldBlockCookies(originalRequest().firstPartyForCookies(), request.url(), frameID(), webPageProxyID(), ShouldRelaxThirdPartyCookieBlocking::No, IsKnownCrossSiteTracker::No))
        return false;

    // 5. If request's client is not a secure context, then return the result of running fallback.
    return request.url().protocolIs("https"_s);
}

void NetworkResourceLoader::continueStartNetworkLoad(ResourceRequest&& request, NetworkLoadParameters&& parameters)
{
    CheckedPtr networkSession = protect(connectionToWebProcess())->networkSession();
    if (!networkSession) {
        didFailLoading(internalError(request.url()));
        return;
    }

    if (shouldSendResourceLoadMessages()) {
        std::optional<IPC::FormDataReference> httpBody;
        if (RefPtr formData = request.httpBody()) {
            static constexpr auto maxSerializedRequestSize = 1024 * 1024;
            if (formData->lengthInBytes() <= maxSerializedRequestSize)
                httpBody = IPC::FormDataReference { WTF::move(formData) };
        }
        protect(NetworkProcess::singleton())->parentProcessConnection()->send(Messages::NetworkProcessProxy::ResourceLoadDidSendRequest(webPageProxyID(), resourceLoadInfo(), request, httpBody), 0);
    }

    if (networkSession->shouldSendPrivateTokenIPCForTesting())
        protect(NetworkProcess::singleton())->parentProcessConnection()->send(Messages::NetworkProcessProxy::DidAllowPrivateTokenUsageByThirdPartyForTesting(sessionID(), request.isPrivateTokenUsageByThirdPartyAllowed(), request.url()), 0);

    if (m_parameters.globalPrivacyControlEnabled) {
        auto requestOrigin = SecurityOrigin::create(request.url());
        if (requestOrigin->isPotentiallyTrustworthy())
            request.addHTTPHeaderFieldIfNotPresent(HTTPHeaderName::SecGPC, "1"_s);
    }

    parameters.request = WTF::move(request);
    parameters.isNavigatingToAppBoundDomain = m_parameters.isNavigatingToAppBoundDomain;
    m_networkLoad = NetworkLoad::create(*this, WTF::move(parameters), *networkSession);
    
    WeakPtr weakThis { *this };
    RefPtr networkLoad = m_networkLoad;
    if (isSynchronous())
        networkLoad->start(); // May delete this object
    else
        networkLoad->startWithScheduling();

    if (weakThis && networkLoad)
        LOADER_RELEASE_LOG("startNetworkLoad: Going to the network (description=%" PUBLIC_LOG_STRING ")", makeUTF8CString(networkLoad->description()));
}

void NetworkResourceLoader::convertToDownload(DownloadID downloadID, const ResourceRequest& request, const ResourceResponse& response)
{
    LOADER_RELEASE_LOG("convertToDownload: (downloadID=%" PRIu64 ", hasNetworkLoad=%d, pendingResponseCompletionHandlers=%zu)", downloadID.toUInt64(), !!m_networkLoad, m_responseCompletionHandlers.size());

    if (RefPtr task = std::exchange(m_serviceWorkerFetchTask, { })) {
        if (task->convertToDownload(protect(protect(NetworkProcess::singleton())->downloadManager()), downloadID, request, response))
            return;
        task->cancelFromClient();
    }

    // This can happen if the resource came from the disk cache.
    if (!m_networkLoad) {
        protect(protect(NetworkProcess::singleton())->downloadManager())->startDownload(sessionID(), downloadID, request, m_parameters.topOrigin ? std::optional { m_parameters.topOrigin->data() } : std::nullopt, m_parameters.isNavigatingToAppBoundDomain, m_parameters.advancedPrivacyProtections);
        abort();
        return;
    }

    auto networkLoad = std::exchange(m_networkLoad, nullptr);

    if (!m_responseCompletionHandlers.isEmpty()) {
        auto firstHandler = m_responseCompletionHandlers.takeFirst();
#if HAVE(BROKEN_MULTIPART_RESPONSE_FLOW_CONTROL)
        cancelDeferredMessages();
#endif
        while (!m_responseCompletionHandlers.isEmpty())
            m_responseCompletionHandlers.takeFirst()(PolicyAction::Ignore);
        protect(protect(NetworkProcess::singleton())->downloadManager())->convertNetworkLoadToDownload(downloadID, networkLoad.releaseNonNull(), WTF::move(firstHandler), WTF::move(m_fileReferences), request, response);
    }
}

void NetworkResourceLoader::transferToNewWebProcess(NetworkConnectionToWebProcess& newConnection, const NetworkResourceLoadParameters& parameters)
{
    m_connection = newConnection;
    m_parameters.identifier = parameters.identifier;
    m_parameters.webPageProxyID = parameters.webPageProxyID;
    m_parameters.webPageID = parameters.webPageID;
    m_parameters.webFrameID = parameters.webFrameID;
    m_parameters.options.clientIdentifier = parameters.options.clientIdentifier;
    recordLocalNetworkAccessFrame(newConnection);

    if (parameters.options.resultingClientIdentifier && m_parameters.options.resultingClientIdentifier)
        send(Messages::WebResourceLoader::UpdateResultingClientIdentifier { *parameters.options.resultingClientIdentifier, *m_parameters.options.resultingClientIdentifier });

    ASSERT(!m_responseCompletionHandlers.isEmpty() || m_impl->hasCacheEntryWaitingForContinueDidReceiveResponse() || m_serviceWorkerFetchTask);
    if (RefPtr serviceWorkerRegistration = m_serviceWorkerRegistration.get()) {
        if (RefPtr swConnection = newConnection.swConnection())
            swConnection->transferServiceWorkerLoadToNewWebProcess(*this, *serviceWorkerRegistration, parameters.request);
    }
    if (auto serviceWorkerTimingInfo = m_serviceWorkerTiming)
        send(Messages::WebResourceLoader::SetServiceWorkerTimingInfo { WTF::move(*serviceWorkerTimingInfo) }, coreIdentifier());
    bool willWaitForContinueDidReceiveResponse = true;
    send(Messages::WebResourceLoader::DidReceiveResponse { m_response, m_privateRelayed, willWaitForContinueDidReceiveResponse, computeResponseMetrics(m_response) });
}

NetworkResourceLoaderFrameAncestorsPolicy NetworkResourceLoader::frameAncestorsPolicy(const ResourceResponse& response)
{
#if USE(QUICK_LOOK)
    if (PreviewConverter::supportsMIMEType(response.mimeType()))
        return { true, true, true };
#endif
    auto url = response.url();
    auto contentSecurityPolicy = makeUnique<ContentSecurityPolicy>(URL { url }, this, this);
    contentSecurityPolicy->didReceiveHeaders(ContentSecurityPolicyResponseHeaders { response }, originalRequest().httpReferrer());
    return { false, contentSecurityPolicy->allowFrameAncestors(m_parameters.frameAncestorOrigins, url), contentSecurityPolicy->overridesXFrameOptions() };
}

void NetworkResourceLoader::reportCOEPInheritenceViolation(const URL& embedderURL, const String& endpoint, COEPDisposition disposition, const String& type)
{
    sendCOEPInheritenceViolation(*this, embedderURL, endpoint, disposition, type, m_firstResponseURL);
}

// https://html.spec.whatwg.org/multipage/browsing-the-web.html#process-a-navigate-fetch (Step 12.5.6)
std::optional<ResourceError> NetworkResourceLoader::doCrossOriginOpenerHandlingOfResponse(const ResourceResponse& response)
{
    // COOP only applies to top-level browsing contexts.
    if (!isMainFrameLoad())
        return std::nullopt;

    if (!m_parameters.isCrossOriginOpenerPolicyEnabled)
        return std::nullopt;

    std::unique_ptr<ContentSecurityPolicy> contentSecurityPolicy;
    if (!response.httpHeaderField(HTTPHeaderName::ContentSecurityPolicy).isNull()) {
        contentSecurityPolicy = makeUnique<ContentSecurityPolicy>(URL { response.url() }, nullptr, this);
        contentSecurityPolicy->didReceiveHeaders(ContentSecurityPolicyResponseHeaders { response }, originalRequest().httpReferrer(), ContentSecurityPolicy::ReportParsingErrors::No);
    }

    if (!m_currentCoopEnforcementResult) {
        auto sourceOrigin = m_parameters.sourceOrigin ? Ref { *m_parameters.sourceOrigin } : SecurityOrigin::createOpaque();
        m_currentCoopEnforcementResult = CrossOriginOpenerPolicyEnforcementResult::from(m_parameters.documentURL, WTF::move(sourceOrigin), m_parameters.sourceCrossOriginOpenerPolicy, m_parameters.navigationRequester, m_parameters.openerURL);
    }

    m_currentCoopEnforcementResult = WebCore::doCrossOriginOpenerHandlingOfResponse(*this, response, m_parameters.navigationRequester, CheckedPtr { contentSecurityPolicy }, m_parameters.effectiveSandboxFlags, originalRequest().httpReferrer(), m_parameters.isDisplayingInitialEmptyDocument, *m_currentCoopEnforcementResult, connectionToWebProcess().credentiallessSupport());
    if (!m_currentCoopEnforcementResult)
        return ResourceError { errorDomainWebKitInternal, 0, response.url(), "Navigation was blocked by Cross-Origin-Opener-Policy"_s, ResourceError::Type::AccessControl };
    return std::nullopt;
}

void NetworkResourceLoader::processClearSiteDataHeader(const WebCore::ResourceResponse& response, CompletionHandler<void()>&& completionHandler)
{
    if (!m_parameters.isClearSiteDataHeaderEnabled)
        return completionHandler();

    auto clearSiteDataValues = parseClearSiteDataHeader(response);
    OptionSet<WebsiteDataType> typesToRemove;
    if (clearSiteDataValues.contains(ClearSiteDataValue::Cache))
        typesToRemove.add({ WebsiteDataType::DiskCache, WebsiteDataType::MemoryCache });
    if (clearSiteDataValues.contains(ClearSiteDataValue::Cookies))
        typesToRemove.add(WebsiteDataType::Cookies);
    if (clearSiteDataValues.contains(ClearSiteDataValue::Storage)) {
        typesToRemove.add({ WebsiteDataType::LocalStorage, WebsiteDataType::SessionStorage, WebsiteDataType::IndexedDBDatabases, WebsiteDataType::DOMCache, WebsiteDataType::FileSystem, WebsiteDataType::WebSQLDatabases });
        typesToRemove.add(WebsiteDataType::ServiceWorkerRegistrations);
    }

    bool shouldReloadExecutionContexts = m_parameters.isClearSiteDataExecutionContextEnabled && clearSiteDataValues.contains(ClearSiteDataValue::ExecutionContexts);
    if (!typesToRemove && !shouldReloadExecutionContexts)
        return completionHandler();

    LOADER_RELEASE_LOG("processClearSiteDataHeader: BEGIN");

    auto origin = SecurityOrigin::create(response.url())->data();
    ClientOrigin clientOrigin {
        m_parameters.topOrigin ? m_parameters.topOrigin->data() : origin,
        origin
    };

    auto callbackAggregator = CallbackAggregator::create([weakThis = WeakPtr { *this }, completionHandler = WTF::move(completionHandler)]() mutable {
        RefPtr protectedThis = weakThis.get();
        if (!protectedThis)
            return completionHandler();

        LOADER_RELEASE_LOG_WITH_THIS(protectedThis, "processClearSiteDataHeader: END");
        completionHandler();
    });
    if (typesToRemove)
        protect(NetworkProcess::singleton())->deleteWebsiteDataForOrigin(sessionID(), typesToRemove, clientOrigin, [callbackAggregator] { });

    if (WebsiteDataStore::computeWebProcessAccessTypeForDataRemoval(typesToRemove, sessionID().isEphemeral()) != WebsiteDataStore::ProcessAccessType::None)
        protect(NetworkProcess::singleton())->parentProcessConnection()->sendWithAsyncReply(Messages::NetworkProcessProxy::DeleteWebsiteDataInWebProcessesForOrigin(typesToRemove, clientOrigin, sessionID(), webPageProxyID()), [callbackAggregator] { });

    if (shouldReloadExecutionContexts) {
        std::optional<WebCore::FrameIdentifier> triggeringFrame;
        if (isMainResource())
            triggeringFrame = frameID();
        protect(NetworkProcess::singleton())->parentProcessConnection()->sendWithAsyncReply(Messages::NetworkProcessProxy::ReloadExecutionContextsForOrigin(clientOrigin, sessionID(), triggeringFrame), [callbackAggregator] { });
    }
}

static const String* stringBareItem(const RFC8941::ItemOrInnerList& value)
{
    auto* bareItem = std::get_if<RFC8941::BareItem>(&value);
    return bareItem ? std::get_if<String>(bareItem) : nullptr;
}

// https://fetch.spec.whatwg.org/#http-network-or-cache-fetch step 19, and
// https://www.rfc-editor.org/rfc/rfc9842#name-use-as-dictionary.
void NetworkResourceLoader::processUseAsDictionaryHeader(const ResourceResponse& response)
{
    if (response.tainting() == ResourceResponse::Tainting::Opaque)
        return;

    auto header = response.httpHeaderField(HTTPHeaderName::UseAsDictionary);
    if (header.isEmpty())
        return;

    auto dictionaryValue = RFC8941::parseDictionaryStructuredFieldValue(header);
    if (!dictionaryValue)
        return;

    NetworkCache::CompressionDictionaryInfo info;
    for (auto& [name, valueAndParameters] : *dictionaryValue) {
        auto& value = valueAndParameters.first;
        if (name == "match"_s) {
            auto* match = stringBareItem(value);
            if (!match)
                return;
            info.match = *match;
        } else if (name == "id"_s) {
            static constexpr unsigned maximumDictionaryIdLength = 1024;
            auto* id = stringBareItem(value);
            if (!id || !id->containsOnlyASCII() || id->length() > maximumDictionaryIdLength)
                return;
            info.id = *id;
        } else if (name == "type"_s) {
            auto* bareItem = std::get_if<RFC8941::BareItem>(&value);
            auto* type = bareItem ? std::get_if<RFC8941::Token>(bareItem) : nullptr;
            if (!type || type->string() != "raw"_s)
                return;
        } else if (name == "match-dest"_s) {
            auto* matchDest = std::get_if<RFC8941::InnerList>(&value);
            if (!matchDest)
                return;
            for (auto& [item, parameters] : borrow(*matchDest)) {
                auto* destinationString = std::get_if<String>(&item);
                if (!destinationString)
                    return;
                if (auto destination = NetworkCache::parseFetchDestination(*destinationString))
                    info.matchDest.add(*destination);
            }
            // An empty list matches every destination; a list of only unsupported ones matches none.
            if (!matchDest->isEmpty() && info.matchDest.isEmpty())
                return;
        }
    }

    if (info.match.isEmpty())
        return;

    auto& url = m_networkLoad ? m_networkLoad->currentRequest().url() : originalRequest().url();
    if (!url.protocolIs("https"_s))
        return;

    auto patternResult = URLPattern::createWithoutRegExpSupport(info.match, String { url.string() }, { });
    if (patternResult.hasException())
        return;

    Ref pattern = patternResult.releaseReturnValue();
    auto port = url.port();
    if (pattern->protocol() != url.protocol() || pattern->hostname() != url.host() || pattern->port() != (port ? String::number(*port) : emptyString()))
        return;

    // The record keeps the lifetime the response allowed rather than the response, so that a
    // dictionary can be matched without decoding one. https://www.rfc-editor.org/rfc/rfc9842#name-dictionary-freshness-requir
    if (response.cacheControlContainsNoCache())
        return;
    auto responseTimestamp = WallTime::now();
    auto lifetime = computeFreshnessLifetimeForHTTPFamily(response, responseTimestamp);
    if (!response.cacheControlContainsMustRevalidate()) {
        CheckedPtr networkSession = protect(connectionToWebProcess())->networkSession();
        if (auto staleWhileRevalidate = response.cacheControlStaleWhileRevalidate(); staleWhileRevalidate && networkSession && networkSession->isStaleWhileRevalidateEnabled())
            lifetime += *staleWhileRevalidate;
    }
    auto currentAge = computeCurrentAge(response, responseTimestamp);
    if (lifetime <= currentAge)
        return;
    info.expirationTime = responseTimestamp + (lifetime - currentAge);

    m_compressionDictionaryInfoForCache = WTF::move(info);
}

void NetworkResourceLoader::storeCompressionDictionaryIfNeeded(const ResourceResponse& response, RefPtr<WebCore::FragmentedSharedBuffer>&& body)
{
    if (!m_compressionDictionaryInfoForCache || !body)
        return;

    LOADER_RELEASE_LOG("storeCompressionDictionaryIfNeeded: Storing compression dictionary in HTTP disk cache");
    auto info = std::exchange(m_compressionDictionaryInfoForCache, std::nullopt);
    m_cache->storeCompressionDictionary(m_networkLoad ? m_networkLoad->currentRequest() : originalRequest(), response, WTF::move(body), WTF::move(*info));
}

void NetworkResourceLoader::handleEarlyHintsResponse(ResourceResponse&& response)
{
    // For consistency with other browsers, only process early hints for top-level navigation from
    // secure origins using HTTP/2 or later. Only the first early hint response served during the navigation is handled.
    // FIXME: discard hints on cross-origin redirect once we support early hint preloads.
    if (!isMainFrameLoad() || response.url().protocol() != "https"_s || response.httpVersion().startsWith("HTTP/1"_s) || std::exchange(m_hasReceivedEarlyHints, true))
        return;

    auto headerValue = response.httpHeaderField(HTTPHeaderName::Link);
    if (headerValue.isEmpty())
        return;

    auto url = response.url();
    auto contentSecurityPolicy = makeUnique<ContentSecurityPolicy>(URL { url }, this, nullptr);
    contentSecurityPolicy->didReceiveHeaders(ContentSecurityPolicyResponseHeaders { response }, originalRequest().httpReferrer());

    LinkHeaderSet headerSet(headerValue);
    for (const auto& header : headerSet) {
        if (!header.valid() || header.url().isEmpty() || header.rel().isEmpty() || header.isViewportDependent())
            continue;

        if (equalLettersIgnoringASCIICase(header.rel(), "preconnect"_s))
            startPreconnectTask(url, header, *contentSecurityPolicy);
    }
}

void NetworkResourceLoader::startPreconnectTask(const URL& baseURL, const LinkHeader& header, const ContentSecurityPolicy& contentSecurityPolicy)
{
#if ENABLE(SERVER_PRECONNECT)
    if (!parameters().linkPreconnectEarlyHintsEnabled)
        return;

    URL url(baseURL, header.url());
    if (!url.isValid() || url.protocol() != "https"_s)
        return;

    if (!contentSecurityPolicy.allowConnectToSource(url, { }, ContentSecurityPolicy::RedirectResponseReceived::No, originalRequest().url()))
        return;

    auto parameters = this->parameters().networkLoadParameters();
    parameters.request = constructPreconnectRequest(WTF::move(url));
    parameters.storedCredentialsPolicy = equalLettersIgnoringASCIICase(header.crossOrigin(), "anonymous"_s) ? StoredCredentialsPolicy::DoNotUse : StoredCredentialsPolicy::Use;
    parameters.contentSniffingPolicy = ContentSniffingPolicy::DoNotSniffContent;
    parameters.contentEncodingSniffingPolicy = ContentEncodingSniffingPolicy::Default;
    parameters.shouldPreconnectOnly = PreconnectOnly::Yes;
    parameters.isMainFrameNavigation = false;
    parameters.mainResourceNavigationDataForAnyFrame = std::nullopt;
    parameters.needsCertificateInfo = false;

    startPreconnectTaskAfterContentRuleListCheck(WTF::move(parameters), baseURL);
#else
    UNUSED_PARAM(baseURL);
    UNUSED_PARAM(header);
    UNUSED_PARAM(contentSecurityPolicy);
#endif // ENABLE(SERVER_PRECONNECT)
}

void NetworkResourceLoader::startPreconnectTaskAfterContentRuleListCheck(NetworkLoadParameters&& parameters, const URL& mainDocumentURL)
{
#if ENABLE(SERVER_PRECONNECT)
#if ENABLE(CONTENT_EXTENSIONS)
    // Without an identifier we cannot tell which content rule lists apply, so fail closed: a
    // preconnect is only an optimization, while issuing one puts a DNS query and a TLS ClientHello
    // carrying the target's SNI on the wire.
    auto userContentControllerIdentifier = this->parameters().userContentControllerIdentifier;
    if (!userContentControllerIdentifier)
        return;

    // This is a main-frame navigation (handleEarlyHintsResponse bails out otherwise), so the
    // navigation's own URL is both the main document URL and the frame URL, matching what
    // ContentExtensionsBackend::processContentRuleListsForLoad computes for the renderer-side path.
    protect(protect(NetworkProcess::singleton())->networkContentRuleListManager())->contentExtensionsBackend(*userContentControllerIdentifier, [protectedThis = Ref { *this }, parameters = WTF::move(parameters), mainDocumentURL = URL { mainDocumentURL }](auto& backend) mutable {
        auto url = parameters.request.url();
        auto results = backend.processContentRuleListsForPingLoad(url, mainDocumentURL, mainDocumentURL, parameters.request.httpMethod(), ContentExtensions::ContentExtensionsBackend::MainFrameContext::Yes);
        if (results.shouldBlock()) {
            protectedThis->addConsoleMessage(MessageSource::ContentBlocker, MessageLevel::Info, makeString("Content blocker prevented frame displaying "_s, mainDocumentURL.string(), " from preconnecting to "_s, url.string(), " due to early hint"_s));
            return;
        }
        ContentExtensions::applyResultsToRequest(WTF::move(results), nullptr, parameters.request);

        protectedThis->startPreconnectTaskIgnoringContentRuleLists(WTF::move(parameters));
    });
#else
    UNUSED_PARAM(mainDocumentURL);
    startPreconnectTaskIgnoringContentRuleLists(WTF::move(parameters));
#endif // ENABLE(CONTENT_EXTENSIONS)
#else
    UNUSED_PARAM(parameters);
    UNUSED_PARAM(mainDocumentURL);
#endif // ENABLE(SERVER_PRECONNECT)
}

void NetworkResourceLoader::startPreconnectTaskIgnoringContentRuleLists(NetworkLoadParameters&& parameters)
{
#if ENABLE(SERVER_PRECONNECT)
    CheckedPtr networkSession = protect(connectionToWebProcess())->networkSession();
    if (!networkSession)
        return;

    auto url = parameters.request.url();
    Ref preconnectTask = PreconnectTask::create(*networkSession, WTF::move(parameters));
    preconnectTask->start();

    addConsoleMessage(MessageSource::Network, MessageLevel::Info, makeString("Preconnecting to "_s, url.string(), " due to early hint"_s));
#else
    UNUSED_PARAM(parameters);
#endif // ENABLE(SERVER_PRECONNECT)
}

void NetworkResourceLoader::didReceiveResponse(ResourceResponse&& receivedResponse, PrivateRelayed privateRelayed, ResponseCompletionHandler&& completionHandler)
{
#if HAVE(BROKEN_MULTIPART_RESPONSE_FLOW_CONTROL)
    if (m_isProcessingResponse) {
        m_deferredMessages.append(DeferredResponse { WTF::move(receivedResponse), privateRelayed, WTF::move(completionHandler) });
        if (m_deferredMessages.size() > maximumDeferredMessageCount)
            failDueToExcessiveDeferredMessages();
        return;
    }

    // Claim the pipeline before any of the asynchronous steps below (e.g. processClearSiteDataHeader()), so a follow-up
    // message cannot overtake this response while it is still being processed. Released once this response is resolved,
    // which for a main resource is when the WebProcess answers ContinueDidReceiveResponse.
    m_isProcessingResponse = true;
    completionHandler = [weakThis = WeakPtr { *this }, completionHandler = WTF::move(completionHandler)](PolicyAction policyAction) mutable {
        completionHandler(policyAction);
        if (RefPtr protectedThis = weakThis.get())
            protectedThis->responseProcessingCompleted(policyAction);
    };
#endif

    didReceiveResponseWithResponse(WTF::move(receivedResponse), privateRelayed, WTF::move(completionHandler));
}

// NetworkResourceLoader.swift repeats the constant of WebLoaderStrategy, a WebProcess class outside the network process's module.
static_assert(WebLoaderStrategy::mediaMaximumBufferingTime == 50_ms, "The buffering time NetworkResourceLoader.swift repeats");

void NetworkResourceLoader::clearCompressionDictionaryInfoForCache()
{
    m_compressionDictionaryInfoForCache.reset();
}

// The cache the entry for validation came from, which Swift does not reach from the loader.
void NetworkResourceLoader::updateCacheEntryForValidationIfNeeded()
{
    if (m_cache)
        m_impl->didReceiveValidationResponse(this, *m_cache);
    else
        clearCacheEntryForValidation();
}

void NetworkResourceLoader::failWhileHandlingResponse(const ResourceError& error)
{
    // Empty the queues before failing so that the failure is not itself deferred, and answer the response handlers
    // only once the load is torn down so that a reentrant network callback cannot fail the load a second time.
    auto responseCompletionHandlers = std::exchange(m_responseCompletionHandlers, { });
#if HAVE(BROKEN_MULTIPART_RESPONSE_FLOW_CONTROL)
    m_isProcessingResponse = false;
    cancelDeferredMessages();
#endif

    if (RefPtr task = WTF::move(m_serviceWorkerFetchTask))
        task->cancelFromClient();
    if (RefPtr networkLoad = m_networkLoad)
        networkLoad->cancel();

    didFailLoading(error);

    while (!responseCompletionHandlers.isEmpty())
        responseCompletionHandlers.takeFirst()(PolicyAction::Ignore);
}

void NetworkResourceLoader::considerProcessSwapForNavigationResponse(const WebCore::ResourceResponse& response, PrivateRelayed privateRelayed, bool needsContinueDidReceiveResponseMessage, BrowsingContextGroupSwitchDecision browsingContextGroupSwitchDecision, NavigationResponseProcessSwapReason reason)
{
    Ref connection = m_connection;

    auto loader = connection->takeNetworkResourceLoader(coreIdentifier());
    if (!loader) {
        LOADER_RELEASE_LOG_FAULT("sendDidReceiveResponseWithPotentialProcessSwap: Failed to find loader with identifier %" PRIu64 ", m_isKeptAlive=%d, needsContinueDidReceiveResponseMessage=%d", coreIdentifier().toUInt64(), m_isKeptAlive, needsContinueDidReceiveResponseMessage);
        send(Messages::WebResourceLoader::DidReceiveResponse { response, privateRelayed, needsContinueDidReceiveResponseMessage, computeResponseMetrics(response) });
        return;
    }
    if (!m_parameters.navigationID) {
        LOADER_RELEASE_LOG_FAULT("sendDidReceiveResponseWithPotentialProcessSwap: Missing navigationID, loaderIdentifier %" PRIu64 ", m_isKeptAlive=%d, needsContinueDidReceiveResponseMessage=%d", coreIdentifier().toUInt64(), m_isKeptAlive, needsContinueDidReceiveResponseMessage);
        send(Messages::WebResourceLoader::DidReceiveResponse { response, privateRelayed, needsContinueDidReceiveResponseMessage, computeResponseMetrics(response) });
        return;
    }

    ASSERT(loader == this);
    auto existingNetworkResourceLoadIdentifierToResume = loader->identifier();
    auto responseMetrics = computeResponseMetrics(response);
    if (CheckedPtr session = connection->networkSession())
        session->addLoaderAwaitingWebProcessTransfer(loader.releaseNonNull());

    auto swapResultHandler = [existingNetworkResourceLoadIdentifierToResume, weakSession = WeakPtr { connection->networkSession() }, connection = protect(connection), response, privateRelayed, needsContinueDidReceiveResponseMessage, responseMetrics](NavigationResponseProcessSwapResult&& result) {
        CheckedPtr session = weakSession;
        if (!session)
            return;
        if (auto* destinationWebProcess = std::get_if<WebCore::ProcessIdentifier>(&result)) {
            // The UIProcess chose the destination WebContent process for this parked loader. Bind the
            // loader to it so only that process can claim it via ScheduleResourceLoad, and resolve any
            // claims that arrived before the destination was known.
            session->setParkedLoaderDestinationAndResolvePendingClaims(existingNetworkResourceLoadIdentifierToResume, *destinationWebProcess);
            return;
        }
        // The load continues in the original process or not at all. This is a trusted, in-NetworkProcess return-to-sender: the loader
        // goes back to the connection that parked it, so no ownership check is needed (and none is possible,
        // since the declined loader never had a destination recorded).
        RefPtr loader = session->takeParkedLoaderForOriginalProcess(existingNetworkResourceLoadIdentifierToResume);
        if (!loader)
            return;
        // The original process may have exited while the load was parked.
        if (!connection->connection().isValid()) {
            loader->abort();
            return;
        }
        auto loaderCoreIdentifier = loader->coreIdentifier();
        if (std::get<NavigationResponseWithoutProcessSwap>(result) == NavigationResponseWithoutProcessSwap::CancelLoad) {
            connection->adoptNetworkResourceLoader(loaderCoreIdentifier, *loader);
            loader->failWhileHandlingResponse(cancelledError(loader->parameters().request));
            return;
        }
        loader->send(Messages::WebResourceLoader::DidReceiveResponse { response, privateRelayed, needsContinueDidReceiveResponseMessage, responseMetrics }, loaderCoreIdentifier);
        connection->adoptNetworkResourceLoader(loaderCoreIdentifier, loader.releaseNonNull());
    };

    // Propagating the original start time to a destination that fails the TAO check would leak cross-origin redirect timing.
    // https://fetch.spec.whatwg.org/#navigation-tao-check
    auto originalNavigationStartTime = m_networkLoadChecker->navigationTAOCheckPassed() ? m_parameters.originalNavigationStartTime : MonotonicTime { };

    NavigationResponseForProcessSwap responseForProcessSwap { response.url(), parseDocumentIsolationPolicy(response).value };
    protect(NetworkProcess::singleton().parentProcessConnection())->sendWithAsyncReply(Messages::NetworkProcessProxy::ConsiderProcessSwapForNavigationResponse(webPageProxyID(), *m_parameters.navigationID, browsingContextGroupSwitchDecision, reason, responseForProcessSwap, connection->webProcessIdentifier(), existingNetworkResourceLoadIdentifierToResume, originalNavigationStartTime), WTF::move(swapResultHandler));
}

void NetworkResourceLoader::didFinishLoading(const NetworkLoadMetrics& originalNetworkLoadMetrics)
{
#if HAVE(BROKEN_MULTIPART_RESPONSE_FLOW_CONTROL)
    if (m_isProcessingResponse) {
        m_deferredMessages.append(originalNetworkLoadMetrics);
        return;
    }
#endif

    // https://fetch.spec.whatwg.org/#navigation-tao-check
    std::optional<NetworkLoadMetrics> navigationMetrics;
    if (parameters().options.mode == FetchOptions::Mode::Navigate && originalNetworkLoadMetrics.hasCrossOriginRedirect
        && !m_networkLoadChecker->navigationTAOCheckPassed()) {
        navigationMetrics = originalNetworkLoadMetrics;
        navigationMetrics->redirectCount = 0;
    }
    const NetworkLoadMetrics& networkLoadMetrics = navigationMetrics ? *navigationMetrics : originalNetworkLoadMetrics;

    ASSERT(networkLoadMetrics.failsTAOCheck == m_networkLoadChecker->timingAllowFailedFlag());

    LOADER_RELEASE_LOG("didFinishLoading: (numBytesReceived=%zd, hasCacheEntryForValidation=%d)", m_numBytesReceived, m_impl->hasCacheEntryForValidation());

    // rdar://149080634: We can remove this when we finish investigating the logout issues.
    if (m_response.httpStatusCode() >= httpStatus400BadRequest && networkLoadMetrics.additionalNetworkLoadMetricsForWebInspector) {
        const auto& requestMetrics = networkLoadMetrics.additionalNetworkLoadMetricsForWebInspector;
        const auto& cookies = requestMetrics->requestHeaders.get(HTTPHeaderName::Cookie);
        LOADER_RELEASE_LOG_DEBUG("didFinishLoading: (httpStatusCode=%d, headerCount=%u, cookieHeaderLength=%u, cookieCount=%zu)", m_response.httpStatusCode(), requestMetrics->requestHeaders.size(), cookies.length(), cookies.split("; "_s).size());
    }

    Ref connection = m_connection;
    if (shouldCaptureExtraNetworkLoadMetrics())
        connection->addNetworkLoadInformationMetrics(coreIdentifier(), networkLoadMetrics);

#if USE(QUICK_LOOK) && ENABLE(BLOCKING_OF_WEBCONTENT_FILE_WRITE)
    if (isMainResource() && PreviewConverter::supportsMIMEType(m_response.mimeType())) {
        URL temporaryQuickLookFileURL = URL::fileURLWithFileSystemPath(m_temporaryQuickLookFilename);
        m_temporaryQuickLookFileHandle = { };
        auto handle = SandboxExtension::createHandle(m_temporaryQuickLookFilename, SandboxExtension::Type::ReadOnly);
        if (handle)
            send(Messages::WebResourceLoader::DidFinishQuickLookResourceLoad(temporaryQuickLookFileURL, WTF::move(*handle)));
    }
#endif // USE(QUICK_LOOK) && ENABLE(BLOCKING_OF_WEBCONTENT_FILE_WRITE)

    if (auto cacheEntryForValidation = m_impl->takeCacheEntryForValidation()) {
        ASSERT(m_response.httpStatusCode() == httpStatus304NotModified);
        LOG(NetworkCache, "(NetworkProcess) revalidated");
        m_impl->didRetrieveCacheEntry(this, cacheEntryForValidation.get());
        return;
    }

#if !RELEASE_LOG_DISABLED
    if (shouldLogCookieInformation(connection, sessionID()))
        logCookieInformation();
#endif

    if (isSynchronous())
        sendReplyToSynchronousRequest(protect(m_bufferedData.buffer()), NetworkLoadMetricsBox::create(networkLoadMetrics));
    else {
        if (!m_bufferedData.isEmpty()) {
            sendBuffer(*protect(m_bufferedData.buffer()));
        }
#if ENABLE(CONTENT_FILTERING)
        if (RefPtr contentFilter = m_contentFilter) {
            if (!contentFilter->continueAfterNotifyFinished(m_parameters.request.url()))
                return;
            contentFilter->stopFilteringMainResource();
        }
#endif
        send(Messages::WebResourceLoader::DidFinishResourceLoad(networkLoadMetrics));
    }

#if ENABLE(CONTENT_EXTENSIONS)
    if (networkLoadMetrics.responseBodyBytesReceived != std::numeric_limits<uint64_t>::max())
        updateBytesTransferredOverNetwork(networkLoadMetrics.responseBodyBytesReceived);
#endif

    tryStoreAsCacheEntry();

    if (shouldSendResourceLoadMessages())
        protect(NetworkProcess::singleton())->parentProcessConnection()->send(Messages::NetworkProcessProxy::ResourceLoadDidCompleteWithError(webPageProxyID(), resourceLoadInfo(), m_response, { }), 0);

    // If this is done too early, we can receive the 2qwac response before the main frame main resource
    // actually commits with all the response IPC. Since it's low priority, do it here to avoid
    // slowing down the page load.
    if (isMainFrameLoad())
        checkForQualifiedServerTrust(m_response);

    cleanup(LoadResult::Success);
}

#if ENABLE(CONTENT_FILTERING)
void NetworkResourceLoader::filterRedirectedRequest(ResourceRequest&& request, ResourceRequest&& redirectRequest, ResourceResponse&& redirectResponse, IsFromServiceWorker isFromServiceWorker, RedirectCompletionHandler& completionHandler)
{
    auto redirectResponseForContentFilter = redirectResponse;
    protect(m_contentFilter)->continueAfterWillSendRequest(WTF::move(redirectRequest), redirectResponseForContentFilter, [this, protectedThis = Ref { *this }, request = WTF::move(request), redirectResponse = WTF::move(redirectResponse), isFromServiceWorker, completionHandler = WTF::move(completionHandler)](ResourceRequest&& filteredRequest) mutable {
        if (filteredRequest.isNull()) {
            if (RefPtr networkLoad = std::exchange(m_networkLoad, nullptr))
                networkLoad->clearClient();
            return completionHandler({ });
        }
        continueWillSendRedirectedRequestAfterContentFiltering(WTF::move(request), WTF::move(filteredRequest), WTF::move(redirectResponse), isFromServiceWorker, WTF::move(completionHandler));
    });
}
#endif

NetworkCache::OptionalSeconds NetworkResourceLoader::validateCacheEntryForMaxAgeCapValidation(const ResourceRequest& request, const ResourceRequest& redirectRequest, const ResourceResponse& redirectResponse)
{
    bool existingCacheEntryMatchesNewResponse = false;
    if (auto cacheEntryForMaxAgeCapValidation = m_impl->takeCacheEntryForMaxAgeCapValidation()) {
        ASSERT(redirectResponse.source() == ResourceResponse::Source::Network);
        ASSERT(redirectResponse.isRedirection());
        if (redirectResponse.httpHeaderField(WebCore::HTTPHeaderName::Location) == cacheEntryForMaxAgeCapValidation.get().response().httpHeaderField(WebCore::HTTPHeaderName::Location))
            existingCacheEntryMatchesNewResponse = true;

        m_cache->removeKey(cacheEntryForMaxAgeCapValidation.get().key());
    }

    if (!existingCacheEntryMatchesNewResponse) {
        if (CheckedPtr networkStorageSession = protect(NetworkProcess::singleton())->storageSession(sessionID()))
            return networkStorageSession->maxAgeCacheCap(request, NetworkSession::isRequestToKnownCrossSiteTracker(request));
    }
    return std::nullopt;
}

void NetworkResourceLoader::storeRedirectInCacheIfNeeded(const ResourceRequest& request, const ResourceRequest& redirectRequest, const ResourceResponse& redirectResponse)
{
    auto maxAgeCap = validateCacheEntryForMaxAgeCapValidation(request, redirectRequest, redirectResponse);
    if (redirectResponse.source() == ResourceResponse::Source::Network && canUseCachedRedirect(request))
        m_cache->storeRedirect(request, redirectResponse, redirectRequest, maxAgeCap);
}

void NetworkResourceLoader::checkRedirectionWithLoadChecker(ResourceRequest&& request, ResourceRequest&& redirectRequest, ResourceResponse&& redirectResponse, std::optional<WebCore::PCM::AttributionTriggerData>&& privateClickMeasurementAttributionTriggerData, RedirectCompletionHandler& completionHandler)
{
    if (privateClickMeasurementAttributionTriggerData)
        m_networkLoadChecker->enableContentExtensionsCheck();
    m_networkLoadChecker->storeRedirectionIfNeeded(request, redirectResponse);

    m_networkLoadChecker->checkRedirection(WTF::move(request), WTF::move(redirectRequest), WTF::move(redirectResponse), this, [protectedThis = Ref { *this }, storedCredentialsPolicy = m_networkLoadChecker->storedCredentialsPolicy(), privateClickMeasurementAttributionTriggerData = WTF::move(privateClickMeasurementAttributionTriggerData), completionHandler = WTF::move(completionHandler)](auto&& result) mutable {
        if (!result.error.isNull())
            return protectedThis->didFailRedirectionCheck(WTF::move(result.error), WTF::move(completionHandler));
        protectedThis->continueAfterRedirectionCheck(WTF::move(result.request), WTF::move(result.redirectRequest), WTF::move(result.redirectResponse), storedCredentialsPolicy, WTF::move(privateClickMeasurementAttributionTriggerData), WTF::move(completionHandler));
    });
}

void NetworkResourceLoader::sendWillSendRequest(ResourceRequest&& redirectRequest, ResourceResponse&& redirectResponse, RedirectCompletionHandler& completionHandler)
{
    // We send the request body separately because the ResourceRequest body normally does not get encoded when sent over IPC, as an optimization.
    // However, we really need the body here because a redirect cross-site may cause a process-swap and the request to start again in a new WebContent process.
    sendWithAsyncReply(Messages::WebResourceLoader::WillSendRequest(redirectRequest, IPC::FormDataReference { redirectRequest.httpBody() }, redirectResponse), [weakThis = WeakPtr { *this }, completionHandler = WTF::move(completionHandler), firstPartyForCookiesFromRedirectRequest = redirectRequest.firstPartyForCookies()](ResourceRequest&& newRequest, bool isAllowedToAskUserForCredentials) mutable {
        RefPtr protectedThis = weakThis.get();
        if (!protectedThis)
            return completionHandler({ });

        Ref connection = protectedThis->m_connection;
        if (!connection->connection().isValid())
            return completionHandler({ });

        if (newRequest.isNull())
            return completionHandler({ });

        if (newRequest.firstPartyForCookies() != firstPartyForCookiesFromRedirectRequest) {
            MESSAGE_CHECK_COMPLETION_BASE(NetworkProcess::singleton().allowsFirstPartyForCookies(connection->webProcessIdentifier(), newRequest.firstPartyForCookies()), connection->connection(), completionHandler({ }));

            if (RegistrableDomain { newRequest.firstPartyForCookies() } != RegistrableDomain { firstPartyForCookiesFromRedirectRequest })
                protectedThis->m_shouldRestartLoad = true;
        }

        protectedThis->continueWillSendRequest(WTF::move(newRequest), isAllowedToAskUserForCredentials, WTF::move(completionHandler));
    });
}

void NetworkResourceLoader::continueDidReceiveResponse()
{
    m_impl->continueDidReceiveResponse(this);
}

#if HAVE(BROKEN_MULTIPART_RESPONSE_FLOW_CONTROL)

// Called once the response being processed is resolved, so whatever arrived while it was outstanding can be delivered,
// up to the next response (which will again claim the pipeline and wait for its own ContinueDidReceiveResponse).
void NetworkResourceLoader::responseProcessingCompleted(PolicyAction policyAction)
{
    m_isProcessingResponse = false;

    // Anything queued behind a response that was not accepted belongs to a part the WebProcess must never see: the
    // response was blocked (CSP frame-ancestors, X-Frame-Options, COOP/COEP, content filtering) or the load is being
    // abandoned, and no DidReceiveResponse was sent for it. Delivering its body would hand WebContent the bytes of a
    // blocked part, and WebResourceLoader would get DidReceiveData with no preceding DidReceiveResponse.
    if (policyAction != PolicyAction::Use) {
        LOADER_RELEASE_LOG("responseProcessingCompleted: Dropping deferred messages, response was not accepted (deferredMessageCount=%zu)", m_deferredMessages.size());
        cancelDeferredMessages();
        return;
    }

    deliverDeferredMessages();
}

void NetworkResourceLoader::deliverDeferredMessages()
{
    while (!m_isProcessingResponse && !m_deferredMessages.isEmpty()) {
        WTF::switchOn(m_deferredMessages.takeFirst(),
            [&](DeferredResponse&& deferredResponse) {
                didReceiveResponse(WTF::move(deferredResponse.response), deferredResponse.privateRelayed, WTF::move(deferredResponse.completionHandler));
            }, [&](Ref<const WebCore::FragmentedSharedBuffer>&& buffer) {
                m_deferredMessagesSize -= buffer->size();
                didReceiveBuffer(buffer.get());
            }, [&](WebCore::NetworkLoadMetrics&& metrics) {
                didFinishLoading(metrics);
            }, [&](WebCore::ResourceError&& error) {
                didFailLoading(error);
            });
    }
}

void NetworkResourceLoader::cancelDeferredMessages()
{
    auto deferredMessages = std::exchange(m_deferredMessages, { });
    m_deferredMessagesSize = 0;
    for (auto& message : deferredMessages) {
        WTF::switchOn(message,
            [](DeferredResponse& deferredResponse) { deferredResponse.completionHandler(PolicyAction::Ignore); },
            [](auto&) { });
    }
}

void NetworkResourceLoader::failDueToExcessiveDeferredMessages()
{
    LOADER_RELEASE_LOG_ERROR("failDueToExcessiveDeferredMessages: Cancelling load, too much deferred while waiting for ContinueDidReceiveResponse (deferredMessageCount=%zu, deferredMessagesSize=%zu)", m_deferredMessages.size(), m_deferredMessagesSize);
    failWhileHandlingResponse(ResourceError { errorDomainWebKitInternal, 0, m_parameters.request.url(), "Too much data buffered while waiting for the previous multipart part to be handled"_s, ResourceError::Type::General });
}

#endif // HAVE(BROKEN_MULTIPART_RESPONSE_FLOW_CONTROL)

void NetworkResourceLoader::pendingStreamAppendData(IPC::SharedBufferReference&& chunk)
{
    ASSERT(m_pendingStreamState);
    if (!m_pendingStreamState)
        return;
    RefPtr buffer = chunk.unsafeBuffer();
    if (!buffer)
        return;
    m_pendingStreamState->appendData(buffer.releaseNonNull());
}

void NetworkResourceLoader::startBufferingTimerIfNeeded()
{
    if (isSynchronous())
        return;
    if (m_bufferingTimer.isActive())
        return;
    m_bufferingTimer.startOneShot(m_parameters.maximumBufferingTime);
}

void NetworkResourceLoader::sendBuffer(const FragmentedSharedBuffer& buffer)
{
    ASSERT(!isSynchronous());

#if ENABLE(CONTENT_FILTERING)
    if (m_contentFilter && !protect(m_contentFilter)->continueAfterDataReceived(buffer.makeContiguous()))
        return;
#endif

    sendDidReceiveDataMessage(buffer);
}

void NetworkResourceLoader::tryStoreAsCacheEntry()
{
    if (!canUseCache(m_networkLoad->currentRequest())) {
        LOADER_RELEASE_LOG("tryStoreAsCacheEntry: Not storing cache entry because request is not eligible");
        return;
    }
    if (!m_bufferedDataForCache) {
        LOADER_RELEASE_LOG("tryStoreAsCacheEntry: Not storing cache entry because m_bufferedDataForCache is null");
        return;
    }

    if (isCrossOriginPrefetch()) {
        if (CheckedPtr session = protect(NetworkProcess::singleton())->networkSession(sessionID())) {
            LOADER_RELEASE_LOG("tryStoreAsCacheEntry: Storing entry in prefetch cache");
            session->storeInPrefetchCache(m_networkLoad->currentRequest().url(), WTF::move(m_response), m_privateRelayed, m_bufferedDataForCache.takeBuffer());
        }
        return;
    }

    storeCompressionDictionaryIfNeeded(m_response, m_bufferedDataForCache.copyBuffer());

    LOADER_RELEASE_LOG("tryStoreAsCacheEntry: Storing entry in HTTP disk cache");
    m_cache->store(m_networkLoad->currentRequest(), m_response, m_privateRelayed, m_bufferedDataForCache.takeBuffer(), NetworkCache::MappedBodyHandlerBox::create([loader = Ref { *this }](auto&& mappedBody) mutable {
#if ENABLE(SHAREABLE_RESOURCE)
        if (!mappedBody.shareableResourceHandle)
            return;
        LOG(NetworkCache, "(NetworkProcess) sending DidCacheResource");
        loader->send(Messages::NetworkProcessConnection::DidCacheResource(loader->originalRequest(), WTF::move(*mappedBody.shareableResourceHandle)));
#endif
    }).ptr());
}

void NetworkResourceLoader::didReceiveMainResourceResponse(const WebCore::ResourceResponse& response)
{
    LOADER_RELEASE_LOG("didReceiveMainResourceResponse:");
    if (m_cache)
        m_cache->registerMainResourceLoadResponse(globalFrameID(), originalRequest(), response);
    if (auto& certificateInfo = response.certificateInfo(); certificateInfo && !certificateInfo->isEmpty())
        protect(NetworkProcess::singleton())->parentProcessConnection()->send(Messages::WebFrameProxyFromNetworkProcess::ReceivedMainResourceResponseWithCertificateInfo(response.url().hostAndPort(), *certificateInfo), frameID());
}

void NetworkResourceLoader::checkForQualifiedServerTrust(const WebCore::ResourceResponse& response)
{
    CheckedPtr session = protect(NetworkProcess::singleton())->networkSession(sessionID());
    if (!session)
        return;

    if (!response.url().protocolIs("https"_s))
        return;

    auto headerValue = response.httpHeaderField(HTTPHeaderName::Link);
    if (headerValue.isEmpty())
        return;

    auto tlsCertificates = response.certificateInfo();
    if (!tlsCertificates)
        return;

    LinkHeaderSet headerSet(headerValue);
    for (const auto& header : headerSet) {
        if (!header.valid() || header.url().isEmpty())
            continue;
        // From https://www.etsi.org/deliver/etsi_ts/119400_119499/11941105/02.01.01_60/ts_11941105v020101p.pdf section 6.2.2:
        // Examine the HTTP headers included in any main frame navigation response from the server (relating to
        // navigation by the web browser to the address as displayed in the address bar) for a HTTP 'Link' response
        // header (as defined in IETF RFC 8288 [6]) with a rel value of tls-certificate-binding.
        if (!WebCore::LinkRelAttribute(nullptr, header.rel()).isTLSCertificateBinding)
            continue;
        // Section 5.2(3)(a) of the same specification requires the Link header to use a relative
        // reference to the binding, so resolve it against the URL of the response.
        URL url { response.url(), header.url() };
        if (!url.isValid())
            continue;
        if (protocolHostAndPortAreEqual(response.url(), url))
            return QualifiedServerTrustFetch::create(*session, url, m_parameters, *tlsCertificates);
    }
}

void NetworkResourceLoader::setSynchronousLoadResponse(ResourceResponse&& response)
{
    m_synchronousLoadData->response = WTF::move(response);
}

#if ENABLE(SHAREABLE_RESOURCE)
NetworkResourceLoader::CacheEntryResourceDelivery NetworkResourceLoader::sendCacheEntryAsShareableResource(const NetworkCache::ShareableResourcePtr& shareableResource, const NetworkCache::FragmentedBufferPtr& buffer)
{
    auto handle = shareableResource ? shareableResource->createHandle() : std::nullopt;
    if (!handle)
        return CacheEntryResourceDelivery::NotShareable;
#if ENABLE(CONTENT_FILTERING)
    if (RefPtr contentFilter = m_contentFilter; contentFilter && !contentFilter->continueAfterDataReceived(buffer->makeContiguous())) {
        contentFilter->continueAfterNotifyFinished(m_parameters.request.url());
        contentFilter->stopFilteringMainResource();
        return CacheEntryResourceDelivery::BlockedByContentFilter;
    }
#else
    UNUSED_PARAM(buffer);
#endif
    send(Messages::WebResourceLoader::DidReceiveResource(WTF::move(*handle)));
    return CacheEntryResourceDelivery::Sent;
}
#endif

IPC::Connection* NetworkResourceLoader::messageSenderConnection() const
{
    return &connectionToWebProcess().connection();
}

void NetworkResourceLoader::endPendingStream()
{
    RefPtr pendingStreamState = m_pendingStreamState;
    ASSERT_WITH_MESSAGE(pendingStreamState, "A stream message for a load without a pending stream");
    if (pendingStreamState)
        pendingStreamState->endStream();
}

void NetworkResourceLoader::failPendingStream()
{
    RefPtr pendingStreamState = m_pendingStreamState;
    ASSERT_WITH_MESSAGE(pendingStreamState, "A stream message for a load without a pending stream");
    if (pendingStreamState)
        pendingStreamState->errorStream(-1);
}

void NetworkResourceLoader::consumeSandboxExtensions()
{
    ASSERT(!m_hasConsumedSandboxExtensions);

    if (auto handle = std::exchange(m_parameters.resourceSandboxExtension, { })) {
        if (auto extension = SandboxExtension::create(WTF::move(*handle))) {
            extension->consume();
            m_extensionsToRevoke.append(extension.releaseNonNull());
        }
    }

    for (Ref fileReference : borrow(m_fileReferences))
        fileReference->prepareForFileAccess();

    m_hasConsumedSandboxExtensions = true;
}

void NetworkResourceLoader::invalidateSandboxExtensions()
{
    if (m_hasConsumedSandboxExtensions) {
        for (auto extension : std::exchange(m_extensionsToRevoke, { }))
            extension->revoke();

        for (Ref fileReference : borrow(m_fileReferences))
            fileReference->revokeFileAccess();

        m_hasConsumedSandboxExtensions = false;
    }

    m_fileReferences.clear();
}

bool NetworkResourceLoader::crossOriginAccessControlCheckEnabled() const
{
    return m_parameters.crossOriginAccessControlCheckEnabled;
}

#if !RELEASE_LOG_DISABLED
static String escapeForJSON(const String& s)
{
    return makeStringByReplacingAll(makeStringByReplacingAll(s, '\\', "\\\\"_s), '"', "\\\""_s);
}

template<typename IdentifierType, typename ThreadSafety>
static String escapeIDForJSON(const std::optional<ObjectIdentifierGeneric<IdentifierType, ThreadSafety>>& value)
{
    return value ? String::number(value->toUInt64()) : "None"_str;
}

void NetworkResourceLoader::logCookieInformation() const
{
    ASSERT(shouldLogCookieInformation(protect(m_connection), sessionID()));

    CheckedPtr networkStorageSession = protect(NetworkProcess::singleton())->storageSession(sessionID());
    ASSERT(networkStorageSession);

    logCookieInformation(protect(m_connection), "NetworkResourceLoader"_s, reinterpret_cast<const void*>(this), *networkStorageSession, originalRequest().firstPartyForCookies(), SameSiteInfo::create(originalRequest()), originalRequest().url(), originalRequest().httpReferrer(), frameID(), webPageProxyID(), coreIdentifier());
}

static void logBlockedCookieInformation(NetworkConnectionToWebProcess& connection, ASCIILiteral label, const void* loggedObject, const NetworkStorageSession& networkStorageSession, const URL& firstParty, const SameSiteInfo& sameSiteInfo, const URL& url, const String& referrer, std::optional<FrameIdentifier> frameID, std::optional<WebPageProxyIdentifier> webPageProxyID, std::optional<WebCore::ResourceLoaderIdentifier> identifier)
{
    ASSERT(NetworkResourceLoader::shouldLogCookieInformation(connection, networkStorageSession.sessionID()));

    auto escapedURL = escapeForJSON(url.string());
    auto escapedFirstParty = escapeForJSON(firstParty.string());
    auto escapedFrameID = escapeIDForJSON(frameID);
    auto escapedWebPageProxyID = escapeIDForJSON(webPageProxyID);
    auto escapedIdentifier = escapeIDForJSON(identifier);
    auto escapedReferrer = escapeForJSON(referrer);

#define LOCAL_LOG_IF_ALLOWED(fmt, ...) RELEASE_LOG_IF(connection.isAlwaysOnLoggingAllowed(), Network, "%p - %s::" fmt, loggedObject, label.characters(), ##__VA_ARGS__)
#define LOCAL_LOG(str, ...) \
    LOCAL_LOG_IF_ALLOWED("logCookieInformation: BLOCKED cookie access for webPageProxyID=%s, frameID=%s, resourceID=%s, firstParty=%s: " str, makeUTF8CString(escapedWebPageProxyID), makeUTF8CString(escapedFrameID), makeUTF8CString(escapedIdentifier), makeUTF8CString(escapedFirstParty), ##__VA_ARGS__)

    LOCAL_LOG("{ \"url\": \"%" PUBLIC_LOG_STRING "\",", makeUTF8CString(escapedURL));
    LOCAL_LOG("  \"partition\": \"%" PUBLIC_LOG_STRING "\",", "BLOCKED");
    LOCAL_LOG("  \"hasStorageAccess\": %" PUBLIC_LOG_STRING ",", "false");
    LOCAL_LOG("  \"referer\": \"%" PUBLIC_LOG_STRING "\",", makeUTF8CString(escapedReferrer));
    LOCAL_LOG("  \"isSameSite\": \"%" PUBLIC_LOG_STRING "\",", sameSiteInfo.isSameSite ? "true" : "false");
    LOCAL_LOG("  \"isTopSite\": \"%" PUBLIC_LOG_STRING "\",", sameSiteInfo.isTopSite ? "true" : "false");
    LOCAL_LOG("  \"cookies\": []");
    LOCAL_LOG("  }");
#undef LOCAL_LOG
#undef LOCAL_LOG_IF_ALLOWED
}

static void logCookieInformationInternal(NetworkConnectionToWebProcess& connection, ASCIILiteral label, const void* loggedObject, const NetworkStorageSession& networkStorageSession, const URL& firstParty, const WebCore::SameSiteInfo& sameSiteInfo, const URL& url, const String& referrer, std::optional<FrameIdentifier> frameID, std::optional<WebPageProxyIdentifier> webPageProxyID, std::optional<WebCore::ResourceLoaderIdentifier> identifier)
{
    ASSERT(NetworkResourceLoader::shouldLogCookieInformation(connection, networkStorageSession.sessionID()));

    Vector<WebCore::Cookie> cookies;
    if (!networkStorageSession.getRawCookies(firstParty, sameSiteInfo, url, frameID, webPageProxyID, ApplyTrackingPrevention::Yes, ShouldRelaxThirdPartyCookieBlocking::No, cookies))
        return;

    auto escapedURL = escapeForJSON(url.string());
    auto escapedPartition = escapeForJSON(emptyString());
    auto escapedReferrer = escapeForJSON(referrer);
    auto escapedFrameID = escapeIDForJSON(frameID);
    auto escapedWebPageProxyID = escapeIDForJSON(webPageProxyID);
    auto escapedIdentifier = escapeIDForJSON(identifier);
    bool hasStorageAccess = (frameID && webPageProxyID) ? networkStorageSession.hasStorageAccess(WebCore::RegistrableDomain { url }, WebCore::RegistrableDomain { firstParty }, frameID, webPageProxyID) : false;

#define LOCAL_LOG_IF_ALLOWED(fmt, ...) RELEASE_LOG_IF(connection.isAlwaysOnLoggingAllowed(), Network, "%p - %s::" fmt, loggedObject, label.characters(), ##__VA_ARGS__)
#define LOCAL_LOG(str, ...) \
    LOCAL_LOG_IF_ALLOWED("logCookieInformation: webPageProxyID=%s, frameID=%s, resourceID=%s: " str, makeUTF8CString(escapedWebPageProxyID), makeUTF8CString(escapedFrameID), makeUTF8CString(escapedIdentifier), ##__VA_ARGS__)

    LOCAL_LOG("{ \"url\": \"%" PUBLIC_LOG_STRING "\",", makeUTF8CString(escapedURL));
    LOCAL_LOG("  \"partition\": \"%" PUBLIC_LOG_STRING "\",", makeUTF8CString(escapedPartition));
    LOCAL_LOG("  \"hasStorageAccess\": %" PUBLIC_LOG_STRING ",", hasStorageAccess ? "true" : "false");
    LOCAL_LOG("  \"referer\": \"%" PUBLIC_LOG_STRING "\",", makeUTF8CString(escapedReferrer));
    LOCAL_LOG("  \"isSameSite\": \"%" PUBLIC_LOG_STRING "\",", sameSiteInfo.isSameSite ? "true" : "false");
    LOCAL_LOG("  \"isTopSite\": \"%" PUBLIC_LOG_STRING "\",", sameSiteInfo.isTopSite ? "true" : "false");
    LOCAL_LOG("  \"cookies\": [");

    auto size = cookies.size();
    decltype(size) count = 0;
    for (const auto& cookie : borrow(cookies)) {
        auto trailingComma = ","_s;
        if (++count == size)
            trailingComma = ""_s;

        auto escapedName = escapeForJSON(cookie.name);
        auto escapedValue = escapeForJSON(cookie.value);
        auto escapedDomain = escapeForJSON(cookie.domain);
        auto escapedPath = escapeForJSON(cookie.path);
        auto escapedComment = escapeForJSON(cookie.comment);
        auto escapedCommentURL = escapeForJSON(cookie.commentURL.string());
        // FIXME: Log Same-Site policy for each cookie. See <https://bugs.webkit.org/show_bug.cgi?id=184894>.

        LOCAL_LOG("  { \"name\": \"%" PUBLIC_LOG_STRING "\",", makeUTF8CString(escapedName));
        LOCAL_LOG("    \"value\": \"%" PUBLIC_LOG_STRING "\",", makeUTF8CString(escapedValue));
        LOCAL_LOG("    \"domain\": \"%" PUBLIC_LOG_STRING "\",", makeUTF8CString(escapedDomain));
        LOCAL_LOG("    \"path\": \"%" PUBLIC_LOG_STRING "\",", makeUTF8CString(escapedPath));
        LOCAL_LOG("    \"created\": %f,", cookie.created);
        LOCAL_LOG("    \"expires\": %f,", cookie.expires.value_or(0));
        LOCAL_LOG("    \"httpOnly\": %" PUBLIC_LOG_STRING ",", cookie.httpOnly ? "true" : "false");
        LOCAL_LOG("    \"secure\": %" PUBLIC_LOG_STRING ",", cookie.secure ? "true" : "false");
        LOCAL_LOG("    \"session\": %" PUBLIC_LOG_STRING ",", cookie.session ? "true" : "false");
        LOCAL_LOG("    \"comment\": \"%" PUBLIC_LOG_STRING "\",", makeUTF8CString(escapedComment));
        LOCAL_LOG("    \"commentURL\": \"%" PUBLIC_LOG_STRING "\"", makeUTF8CString(escapedCommentURL));
        LOCAL_LOG("  }%" PUBLIC_LOG_STRING, trailingComma.characters());
    }
    LOCAL_LOG("]}");
#undef LOCAL_LOG
#undef LOCAL_LOG_IF_ALLOWED
}

void NetworkResourceLoader::logCookieInformation(NetworkConnectionToWebProcess& connection, ASCIILiteral label, const void* loggedObject, const NetworkStorageSession& networkStorageSession, const URL& firstParty, const SameSiteInfo& sameSiteInfo, const URL& url, const String& referrer, std::optional<FrameIdentifier> frameID, std::optional<WebPageProxyIdentifier> webPageProxyID, std::optional<WebCore::ResourceLoaderIdentifier> identifier)
{
    ASSERT(shouldLogCookieInformation(connection, networkStorageSession.sessionID()));

    if (networkStorageSession.shouldBlockCookies(firstParty, url, frameID, webPageProxyID, ShouldRelaxThirdPartyCookieBlocking::No, IsKnownCrossSiteTracker::No))
        logBlockedCookieInformation(connection, label, loggedObject, networkStorageSession, firstParty, sameSiteInfo, url, referrer, frameID, webPageProxyID, identifier);
    else
        logCookieInformationInternal(connection, label, loggedObject, networkStorageSession, firstParty, sameSiteInfo, url, referrer, frameID, webPageProxyID, identifier);
}
#endif // !RELEASE_LOG_DISABLED

bool NetworkResourceLoader::isCrossOriginPrefetch() const
{
    return parameters().isInitiatorPrefetch && !protect(m_parameters.sourceOrigin)->canRequest(originalRequest().url(), connectionToWebProcess().originAccessPatterns());
}

// The network process's answers that the Swift side of the loader needs. Swift cannot reach the main-actor network
// process from the loader's nonisolated functions, so these make the call here and return only values.
bool NetworkResourceLoader::networkProcessShouldDisableCORSForRequest() const
{
    RELEASE_ASSERT(RunLoop::isMain());
    return NetworkProcess::singleton().shouldDisableCORSForRequestTo(pageID(), m_parameters.request.url());
}

bool NetworkResourceLoader::networkProcessAllowsWebPageProxyIdentifier(WebCore::ProcessIdentifier processIdentifier) const
{
    RELEASE_ASSERT(RunLoop::isMain());
    return NetworkProcess::singleton().allowsWebPageProxyIdentifier(processIdentifier, webPageProxyID());
}

auto NetworkResourceLoader::localNetworkAccessFrameRecordInWebProcess(WebCore::ProcessIdentifier processIdentifier, WebCore::FrameIdentifier frameID, std::optional<WebCore::FrameIdentifier> parentFrameID) const -> NetworkConnectionToWebProcess::OptionalLocalNetworkAccessFrameRecord
{
    RELEASE_ASSERT(RunLoop::isMain());
    RefPtr connection = NetworkProcess::singleton().webProcessConnection(processIdentifier);
    return connection ? connection->localNetworkAccessFrameRecord(frameID, parentFrameID) : std::nullopt;
}

bool NetworkResourceLoader::networkProcessAllowsFirstPartyForCookies(const RegistrableDomain& domain) const
{
    RELEASE_ASSERT(RunLoop::isMain());
    return NetworkProcess::singleton().allowsFirstPartyForCookies(connectionToWebProcess().webProcessIdentifier(), domain);
}

void NetworkResourceLoader::startWithServiceWorker()
{
    LOADER_RELEASE_LOG("startWithServiceWorker:");

    ResourceRequest newRequest { originalRequest() };
#if ENABLE(CONTENT_FILTERING)
    startContentFiltering(WTF::move(newRequest), [protectedThis = Ref { *this }](ResourceRequest&& request) {
        protectedThis->continueStartWithServiceWorker(WTF::move(request));
    });
#else
    continueStartWithServiceWorker(WTF::move(newRequest));
#endif
}

void NetworkResourceLoader::serviceWorkerDidNotHandle(ServiceWorkerFetchTask* fetchTask)
{
    RELEASE_ASSERT(m_serviceWorkerFetchTask.get() == fetchTask);
    serviceWorkerDidNotHandleFetch(fetchTask ? fetchTask->fetchIdentifier().toUInt64() : 0);
}

const URL& NetworkResourceLoader::contextURLForReport() const
{
    if (m_parameters.workerURL.isValid())
        return m_parameters.workerURL;
    auto& url = isMainResource() ? m_parameters.parentFrameURL : m_parameters.frameURL;
    return url.isValid() ? url : aboutBlankURL();
}

void NetworkResourceLoader::notifyReportObservers(Ref<Report>&& report)
{
    if (auto& clientIdentifier = m_parameters.options.clientIdentifier; clientIdentifier && m_parameters.workerURL.isValid()) {
        protect(connectionToWebProcess().connection())->send(Messages::NetworkProcessConnection::NotifyWorkerReportObservers { ScriptExecutionContextIdentifier { *clientIdentifier, connectionToWebProcess().webProcessIdentifier() }, report }, 0);
        return;
    }
    send(Messages::WebPage::NotifyReportObservers { frameIdentifierForReport(), report }, pageID());
}

String NetworkResourceLoader::endpointURIForToken(const String& reportTo) const
{
    return m_reportingEndpoints.get(reportTo);
}

void NetworkResourceLoader::sendReportToEndpoints(const URL& baseURL, std::span<const String> endpointURIs, std::span<const String> endpointTokens, Ref<FormData>&& report, WebCore::ViolationReportType reportType)
{
    Vector<String> updatedEndpointURIs = endpointURIs;
    Vector<String> updatedEndpointTokens;
    for (auto& token : endpointTokens) {
        if (auto url = endpointURIForToken(token); !url.isEmpty())
            updatedEndpointURIs.append(WTF::move(url));
        else
            updatedEndpointTokens.append(token);
    }

    // FIXME: A worker's reports should go to the worker's endpoints, but workers don't parse Reporting-Endpoints, so this uses its owner document's.
    auto [targetPageID, targetFrameID, targetConnection] = [&]() -> std::tuple<WebCore::PageIdentifier, WebCore::FrameIdentifier, Ref<NetworkConnectionToWebProcess>> {
        if (auto& requester = m_parameters.navigationRequester; requester && requester->pageID && requester->frameID && requester->processIdentifier) {
            if (RefPtr requesterConnection = protect(NetworkProcess::singleton())->webProcessConnection(*requester->processIdentifier))
                return { *requester->pageID, *requester->frameID, requesterConnection.releaseNonNull() };
        }
        return { pageID(), frameIdentifierForReport(), connectionToWebProcess() };
    }();

    targetConnection->connection().send(Messages::WebPage::SendReportToEndpoints { targetFrameID, baseURL, updatedEndpointURIs, updatedEndpointTokens, IPC::FormDataReference { WTF::move(report) }, reportType }, targetPageID.toUInt64());
}

#if ENABLE(CONTENT_FILTERING)
bool NetworkResourceLoader::continueAfterServiceWorkerReceivedData(const WebCore::SharedBuffer& buffer)
{
    RefPtr contentFilter = m_contentFilter;
    if (!contentFilter)
        return true;
    return contentFilter->continueAfterDataReceived(buffer);
}

bool NetworkResourceLoader::continueAfterServiceWorkerReceivedResponse(const ResourceResponse& response)
{
    RefPtr contentFilter = m_contentFilter;
    if (!contentFilter)
        return true;
    return contentFilter->continueAfterResponseReceived(response);
}

void NetworkResourceLoader::serviceWorkerDidFinish()
{
    RefPtr contentFilter = m_contentFilter;
    if (!contentFilter)
        return;
    contentFilter->continueAfterNotifyFinished(m_parameters.request.url());
    contentFilter->stopFilteringMainResource();
}

void NetworkResourceLoader::dataReceivedThroughContentFilter(const SharedBuffer& buffer)
{
    sendDidReceiveDataMessage(buffer);
}

WebCore::ResourceError NetworkResourceLoader::contentFilterDidBlock(WebCore::ContentFilterUnblockHandler&& unblockHandler, String&& unblockRequestDeniedScript)
{
    auto error = WebKit::blockedByContentFilterError(m_parameters.request);

    m_unblockHandler = WTF::move(unblockHandler);
    m_unblockRequestDeniedScript = unblockRequestDeniedScript;

    RefPtr contentFilter = m_contentFilter;
    if (m_unblockHandler.needsUIProcess()) {
        if (contentFilter) {
            contentFilter->setBlockedError(error);
            contentFilter->handleProvisionalLoadFailure(error);
        }
    } else {
        m_unblockHandler.requestUnblockAsync([this, protectedThis = Ref { *this }, contentFilter = WTF::move(contentFilter)](bool unblocked) mutable {
            m_unblockHandler.setUnblockedAfterRequest(unblocked);

            ResourceRequest request;
            if (m_wasStarted || unblocked)
                request = m_parameters.request;
            else
                request = ResourceRequest(URL { aboutBlankURL() });
            auto error = WebKit::blockedByContentFilterError(request);
            if (contentFilter) {
                contentFilter->setBlockedError(error);
                contentFilter->handleProvisionalLoadFailure(error);
            }
        });
    }
    return error;
}

void NetworkResourceLoader::cancelMainResourceLoadForContentFilter(const WebCore::ResourceError& error)
{
    RELEASE_ASSERT(m_contentFilter);
}

void NetworkResourceLoader::handleProvisionalLoadFailureFromContentFilter(const URL& blockedPageURL, WebCore::SubstituteData&& substituteData)
{
    protect(NetworkProcess::singleton())->addAllowedFirstPartyDomainForCookies(m_connection->webProcessIdentifier(), RegistrableDomain { WebCore::ContentFilter::blockedPageURL() }, LoadedWebArchive::No, [] { });
    send(Messages::WebResourceLoader::ContentFilterDidBlockLoad(m_unblockHandler, m_unblockRequestDeniedScript, m_contentFilter->blockedError(), blockedPageURL, substituteData));
}

#if HAVE(WEBCONTENTRESTRICTIONS_PATH_SPI)
String NetworkResourceLoader::webContentRestrictionsConfigurationPath() const
{
    if (CheckedPtr session = NetworkProcess::singleton().networkSession(sessionID()))
        return session->webContentRestrictionsConfigurationFile();

    return emptyString();
}
#endif
#endif // ENABLE(CONTENT_FILTERING)

void NetworkResourceLoader::useRedirectionForCurrentNavigation(WebCore::ResourceResponse&& response)
{
    LOADER_RELEASE_LOG("useRedirectionForCurrentNavigation");

    ASSERT(isMainFrameLoad());
    ASSERT(response.isRedirection());

    m_redirectionForCurrentNavigation = makeUnique<WebCore::ResourceResponse>(WTF::move(response));
}

void NetworkResourceLoader::sendDidReceiveDataMessage(const FragmentedSharedBuffer& buffer)
{
    RefPtr networkLoad = m_networkLoad;
    auto bytesTransferredOverNetwork = networkLoad ? networkLoad->bytesTransferredOverNetwork() : 0;

#if ENABLE(CONTENT_EXTENSIONS)
    updateBytesTransferredOverNetwork(bytesTransferredOverNetwork);
#endif

#if USE(QUICK_LOOK) && ENABLE(BLOCKING_OF_WEBCONTENT_FILE_WRITE)
    if (isMainResource() && PreviewConverter::supportsMIMEType(m_response.mimeType())) {
        if (m_temporaryQuickLookFilename.isEmpty()) {
            String extension = MIMETypeRegistry::preferredExtensionForMIMEType(m_response.mimeType());
            String uniqueTemporaryDirectory = FileSystem::createTemporaryDirectory("QuickLook"_s);
            removeQuickLookTemporaryFilesIfNeeded(FileSystem::parentPath(uniqueTemporaryDirectory));
            m_temporaryQuickLookFilename = FileSystem::pathByAppendingComponent(uniqueTemporaryDirectory, m_response.url().lastPathComponent().toString());
            m_temporaryQuickLookFileHandle = FileSystem::openFile(m_temporaryQuickLookFilename, FileSystem::FileOpenMode::ReadWrite, FileSystem::FileAccessPermission::User);
        }
        constexpr uint64_t maxFileSize = 1024 * 1024 * 1024;
        auto currentSize = FileSystem::fileSize(m_temporaryQuickLookFilename);
        if (currentSize && *currentSize > maxFileSize) {
            m_temporaryQuickLookFileHandle = { };
            FileSystem::deleteFile(m_temporaryQuickLookFilename);
        } else
            m_temporaryQuickLookFileHandle.write(buffer.copyData().span());
    }
#endif // USE(QUICK_LOOK) && ENABLE(BLOCKING_OF_WEBCONTENT_FILE_WRITE)

    // Transfer memory footprint of the buffer to the receiving WebProcess. We have to use the
    // default ledger rather than the network ledger here since the latter requires an entitlement.
    auto data = IPC::SharedBufferReference { buffer };
    data.transferOwnershipToReceiver(WebCore::MemoryLedger::Default);
    send(Messages::WebResourceLoader::DidReceiveData(WTF::move(data), bytesTransferredOverNetwork));
}

#if ENABLE(CONTENT_EXTENSIONS)
void NetworkResourceLoader::updateBytesTransferredOverNetwork(size_t bytesTransferredOverNetwork)
{
    CheckedSize delta = bytesTransferredOverNetwork - m_bytesTransferredOverNetwork;
    ASSERT(!delta.hasOverflowed());
    m_bytesTransferredOverNetwork = bytesTransferredOverNetwork;

    if (!delta)
        return;

    WTF::switchOn(m_parameters.workerIdentifier,
        [&] (std::monostate) { },
        [protectedThis = Ref { *this }, delta] (WebCore::SharedWorkerIdentifier& workerIdentifier) {
            protectedThis->reportNetworkUsageToAllSharedWorkerObjects(workerIdentifier, delta);
        },
        [protectedThis = Ref { *this }, delta] (WebCore::ServiceWorkerIdentifier& workerIdentifier) {
            protectedThis->reportNetworkUsageToAllServiceWorkerClients(workerIdentifier, delta);
        }
    );
}

void NetworkResourceLoader::reportNetworkUsageToAllSharedWorkerObjects(WebCore::SharedWorkerIdentifier identifier, size_t delta)
{
    ASSERT(delta);

    if (CheckedPtr session = NetworkProcess::singleton().networkSession(sessionID())) {
        if (CheckedPtr server = session->sharedWorkerServer())
            server->reportNetworkUsageToAllSharedWorkerObjects(identifier, delta);
    }
}

void NetworkResourceLoader::reportNetworkUsageToAllServiceWorkerClients(WebCore::ServiceWorkerIdentifier identifier, size_t delta)
{
    ASSERT(delta);

    if (CheckedPtr session = NetworkProcess::singleton().networkSession(sessionID())) {
        if (RefPtr server = session->swServer())
            server->reportNetworkUsageToAllWorkerClients(identifier, delta);
    }
}
#endif

#if USE(QUICK_LOOK) && ENABLE(BLOCKING_OF_WEBCONTENT_FILE_WRITE)
void NetworkResourceLoader::removeQuickLookTemporaryFilesIfNeeded(const String& path)
{
    uint64_t totalSize = 0;
    FileSystem::traverseDirectory(path, [&](const String& fileName, FileSystem::FileType fileType) {
        if (fileType == FileSystem::FileType::Directory && fileName.startsWith("QuickLook"_s)) {
            auto size = FileSystem::directorySize(FileSystem::pathByAppendingComponent(path, fileName));
            if (size)
                totalSize += *size;
        }
    });

    constexpr uint64_t maxDirectorySize = 1024 * 1024 * 1024;

    if (totalSize < maxDirectorySize)
        return;

    FileSystem::traverseDirectory(path, [&](const String& fileName, FileSystem::FileType fileType) {
        if (fileType == FileSystem::FileType::Directory && fileName.startsWith("QuickLook"_s)) {
            String tempQuickLookDirectory = FileSystem::pathByAppendingComponent(path, fileName);
            FileSystem::traverseDirectory(tempQuickLookDirectory, [&](const String& fileName, FileSystem::FileType fileType) {
                FileSystem::deleteFile(FileSystem::pathByAppendingComponent(tempQuickLookDirectory, fileName));
            });
            FileSystem::deleteEmptyDirectory(tempQuickLookDirectory);
        }
    });
}
#endif // USE(QUICK_LOOK) && ENABLE(BLOCKING_OF_WEBCONTENT_FILE_WRITE)

RefPtr<IPC::Connection> networkProcessParentConnection()
{
    ASSERT(RunLoop::isMain());
    return NetworkProcess::singleton().parentProcessConnection();
}

} // namespace WebKit

#undef LOADER_RELEASE_LOG
#undef LOADER_RELEASE_LOG_ERROR
