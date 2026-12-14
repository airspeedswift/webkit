/*
 * Copyright (C) 2015-2025 Apple Inc. All rights reserved.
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
#include "NetworkSession.h"

#include "BackgroundFetchLoad.h"
#include "BackgroundFetchState.h"
#include "BackgroundFetchStoreImpl.h"
#include "LoadedWebArchive.h"
#include "Logging.h"
#include "NetworkBroadcastChannelRegistry.h"
#include "NetworkConnectionToWebProcess.h"
#include "NetworkDataTask.h"
#include "NetworkLoad.h"
#include "NetworkLoadScheduler.h"
#include "NetworkProcess.h"
#include "NetworkProcessProxyMessages.h"
#include "NetworkResourceLoadParameters.h"
#include "NetworkResourceLoader.h"
#include "NetworkSessionCreationParameters.h"
#include "NetworkStorageManager.h"
#include "NotificationManagerMessageHandlerMessages.h"
#include "PrivateClickMeasurementClientImpl.h"
#include "PrivateClickMeasurementManager.h"
#include "PrivateClickMeasurementManagerProxy.h"
#include "RemoteWorkerType.h"
#include "ServiceWorkerFetchTask.h"
#include "WebErrors.h"
#include "WebKit-Swift.h"
#include "WebPageProxy.h"
#include "WebPageProxyMessages.h"
#include "WebProcessProxy.h"
#include "WebSWOriginStore.h"
#include "WebSWRegistrationStore.h"
#include "WebSharedWorkerServer.h"
#include "WebSocketTask.h"
#include <WebCore/CookieJar.h>
#include <WebCore/DNS.h>
#include <WebCore/IPAddressSpace.h>
#include <WebCore/LocalNetworkAccess.h>
#include <WebCore/PermissionState.h>
#include <WebCore/ResourceError.h>
#include <WebCore/ResourceRequest.h>
#include <WebCore/SWServer.h>
#include <WebCore/SharedBuffer.h>
#include <wtf/Borrow.h>
#include <wtf/RuntimeApplicationChecks.h>
#include <wtf/StdLibExtras.h>
#include <wtf/TZoneMallocInlines.h>

#if PLATFORM(COCOA)
#include "DefaultWebBrowserChecks.h"
#include "NetworkSessionCocoa.h"
#include "WebPrivacyHelpers.h"
#endif
#if USE(CF)
#include <wtf/cf/VectorCF.h>
#endif
#if USE(SOUP)
#include "NetworkSessionSoup.h"
#endif
#if USE(CURL)
#include "NetworkSessionCurl.h"
#endif
#if ENABLE(CONTENT_EXTENSIONS)
#include <WebCore/ResourceMonitorThrottlerHolder.h>
#endif

namespace WebKit {
using namespace WebCore;

class ImageDecoderLoad final : public RefCounted<ImageDecoderLoad>, public NetworkLoadClient {
    WTF_DEPRECATED_MAKE_FAST_ALLOCATED(ImageDecoderLoad);
    WTF_OVERRIDE_DELETE_FOR_CHECKED_PTR(ImageDecoderLoad);
public:
    void ref() const final { RefCounted::ref(); }
    void deref() const final { RefCounted::deref(); }

    static void create(NetworkSession& session, ResourceRequest&& request, WebPageProxyIdentifier pageID, size_t maximumBytesFromNetwork, CompletionHandler<void(std::expected<Ref<FragmentedSharedBuffer>, ResourceError>&&)>&& completionHandler)
    {
        Ref load = adoptRef(*new ImageDecoderLoad(session, WTF::move(request), pageID, maximumBytesFromNetwork, WTF::move(completionHandler)));

        // Keep the load alive until it completes.
        load->m_selfReference = &load.get();
        load->start();
    }

private:
    ImageDecoderLoad(NetworkSession& session, ResourceRequest&& request, WebPageProxyIdentifier pageID, size_t maximumBytesFromNetwork, CompletionHandler<void(std::expected<Ref<FragmentedSharedBuffer>, ResourceError>&&)>&& completionHandler)
        : m_url(request.url())
        , m_maximumBytesFromNetwork(maximumBytesFromNetwork)
        , m_completionHandler(WTF::move(completionHandler))
    {
        NetworkLoadParameters parameters;
        parameters.request = WTF::move(request);
        parameters.webPageProxyID = pageID;
        lazyInitialize(m_load, NetworkLoad::create(*this, WTF::move(parameters), session));
    }

    void start() { m_load->start(); }

    bool isSynchronous() const final { return false; }
    bool isAllowedToAskUserForCredentials() const final { return true; }
    void didSendData(uint64_t, uint64_t) final { }
    void willSendRedirectedRequest(ResourceRequest&&, ResourceRequest&& request, ResourceResponse&&, CompletionHandler<void(ResourceRequest&&)>&& completionHandler) final { completionHandler(WTF::move(request)); }
    void didReceiveResponse(ResourceResponse&&, PrivateRelayed, ResponseCompletionHandler&& completionHandler) final { completionHandler(PolicyAction::Use); }
    void didReceiveBuffer(const FragmentedSharedBuffer& buffer) final
    {
        if (m_buffer.size() > m_maximumBytesFromNetwork || buffer.size() > m_maximumBytesFromNetwork - m_buffer.size()) {
            Ref protectedThis { *this };
            m_load->cancel();
            complete(makeUnexpected(imageDataExceedsMaximumSizeError(m_url)));
            return;
        }
        m_buffer.append(buffer);
    }
    void didFinishLoading(const NetworkLoadMetrics&) final { complete(m_buffer.takeBuffer()); }
    void didFailLoading(const ResourceError& error) final { complete(makeUnexpected(error)); }

    void complete(std::expected<Ref<FragmentedSharedBuffer>, ResourceError>&& result)
    {
        if (!m_completionHandler)
            return;
        auto completionHandler = WTF::move(m_completionHandler);
        completionHandler(WTF::move(result));
        m_selfReference = nullptr;
    }

    RefPtr<ImageDecoderLoad> m_selfReference;
    const URL m_url;
    const size_t m_maximumBytesFromNetwork;
    const RefPtr<NetworkLoad> m_load;
    CompletionHandler<void(std::expected<Ref<FragmentedSharedBuffer>, ResourceError>&&)> m_completionHandler;
    SharedBufferBuilder m_buffer;
};

WTF_MAKE_TZONE_ALLOCATED_IMPL(NetworkSession);

void NetworkSession::loadImageForDecoding(ResourceRequest&& request, WebPageProxyIdentifier pageID, size_t maximumBytesFromNetwork, CompletionHandler<void(std::expected<Ref<FragmentedSharedBuffer>, ResourceError>&&)>&& completionHandler)
{
    ImageDecoderLoad::create(*this, WTF::move(request), pageID, maximumBytesFromNetwork, WTF::move(completionHandler));
}

std::unique_ptr<NetworkSession> NetworkSession::create(const NetworkSessionCreationParameters& parameters)
{
#if PLATFORM(COCOA)
    return NetworkSessionCocoa::create(parameters);
#endif
#if USE(SOUP)
    return NetworkSessionSoup::create(parameters);
#endif
#if USE(CURL)
    return NetworkSessionCurl::create(parameters);
#endif
}

NetworkStorageSession* NetworkSession::networkStorageSession() const
{
    // FIXME: https://bugs.webkit.org/show_bug.cgi?id=194926 NetworkSession should own NetworkStorageSession
    // instead of having separate maps with the same key and different management.
    ASSERT(NetworkProcess::singleton().storageSession(m_sessionID));
    return NetworkProcess::singleton().storageSession(m_sessionID);
}

static Ref<PCM::ManagerInterface> managerOrProxy(NetworkSession& networkSession, const NetworkSessionCreationParameters& parameters)
{
#if PLATFORM(COCOA)
    ApplicationBundleIdentifiersOrAuditToken applicationBundleIdentifier = std::make_pair(parameters.sourceApplicationBundleIdentifier, parameters.sourceApplicationSecondaryIdentifier);
    if (auto data = NetworkProcess::singleton().sourceApplicationAuditData(); data && parameters.sourceApplicationBundleIdentifier.isEmpty())
        applicationBundleIdentifier = makeVector(data.get());
#else
    ApplicationBundleIdentifiersOrAuditToken applicationBundleIdentifier = std::make_pair(String(), String());
#endif

    if (!parameters.pcmMachServiceName.isEmpty() && !networkSession.sessionID().isEphemeral())
        return PCM::ManagerProxy::create(parameters.pcmMachServiceName, networkSession);
    return PrivateClickMeasurementManager::create(makeUniqueRef<PCM::ClientImpl>(networkSession), parameters.resourceLoadStatisticsParameters.directory, applicationBundleIdentifier);
}

static Ref<NetworkStorageManager> createNetworkStorageManager(const NetworkSessionCreationParameters& parameters)
{
    SandboxExtension::consumePermanently(parameters.localStorageDirectoryExtensionHandle);
    SandboxExtension::consumePermanently(parameters.indexedDBDirectoryExtensionHandle);
    SandboxExtension::consumePermanently(parameters.cacheStorageDirectoryExtensionHandle);
    SandboxExtension::consumePermanently(parameters.generalStorageDirectoryHandle);
    std::optional<IPC::Connection::UniqueID> connectionID;
    if (auto* connection = NetworkProcess::singleton().parentProcessConnection())
        connectionID = connection->uniqueID();
    String serviceWorkerStorageDirectory;
    serviceWorkerStorageDirectory = parameters.serviceWorkerRegistrationDirectory;
    SandboxExtension::consumePermanently(parameters.serviceWorkerRegistrationDirectoryExtensionHandle);
    return NetworkStorageManager::create(NetworkProcess::singleton(), parameters.sessionID, parameters.dataStoreIdentifier, connectionID, parameters.generalStorageDirectory, parameters.localStorageDirectory, parameters.indexedDBDirectory, parameters.cacheStorageDirectory, serviceWorkerStorageDirectory, parameters.perOriginStorageQuota, parameters.originQuotaRatio, parameters.totalQuotaRatio, parameters.standardVolumeCapacity, parameters.volumeCapacityOverride, parameters.unifiedOriginStorageLevel, parameters.storageSiteValidationEnabled, parameters.timeBasedEvictionMode, parameters.timeBasedEvictionThreshold, parameters.lastModificationTimeUpdateIntervalOverride, parameters.timeBasedEvictionIntervalOverride);
}


#if ENABLE(WEB_PUSH_NOTIFICATIONS)
static WebPushD::WebPushDaemonConnectionConfiguration configurationWithHostAuditToken(WebPushD::WebPushDaemonConnectionConfiguration configuration)
{
#if !USE(EXTENSIONKIT)
    auto token = protect(NetworkProcess::singleton().parentProcessConnection())->getAuditToken();
    if (token) {
        Vector<uint8_t> auditTokenData(sizeof(*token));
        memcpySpan(auditTokenData.mutableSpan(), asByteSpan(*token));
        configuration.hostAppAuditTokenData = WTF::move(auditTokenData);
    }
#endif
    return configuration;
}
#endif

NetworkSession::NetworkSession(const NetworkSessionCreationParameters& parameters)
    : m_sessionID(parameters.sessionID)
    , m_resourceLoadStatisticsDirectory(parameters.resourceLoadStatisticsParameters.directory)
    , m_shouldIncludeLocalhostInResourceLoadStatistics(parameters.resourceLoadStatisticsParameters.shouldIncludeLocalhost ? ShouldIncludeLocalhost::Yes : ShouldIncludeLocalhost::No)
    , m_enableResourceLoadStatisticsDebugMode(parameters.resourceLoadStatisticsParameters.enableDebugMode ? EnableResourceLoadStatisticsDebugMode::Yes : EnableResourceLoadStatisticsDebugMode::No)
    , m_resourceLoadStatisticsManualPrevalentResource(parameters.resourceLoadStatisticsParameters.manualPrevalentResource)
    , m_enableResourceLoadStatisticsLogTestingEvent(parameters.resourceLoadStatisticsParameters.enableLogTestingEvent)
    , m_thirdPartyCookieBlockingMode(parameters.resourceLoadStatisticsParameters.thirdPartyCookieBlockingMode)
    , m_sameSiteStrictEnforcementEnabled(parameters.resourceLoadStatisticsParameters.sameSiteStrictEnforcementEnabled)
    , m_firstPartyWebsiteDataRemovalMode(parameters.resourceLoadStatisticsParameters.firstPartyWebsiteDataRemovalMode)
    , m_standaloneApplicationDomain(parameters.resourceLoadStatisticsParameters.standaloneApplicationDomain)
    , m_persistedDomains(parameters.resourceLoadStatisticsParameters.persistedDomains)
    , m_privateClickMeasurement(managerOrProxy(*this, parameters))
    , m_privateClickMeasurementDebugModeEnabled(parameters.enablePrivateClickMeasurementDebugMode)
    , m_privateClickMeasurementPrivateRelayEnforcementEnabled(parameters.enablePrivateClickMeasurementPrivateRelayEnforcement)
    , m_broadcastChannelRegistry(NetworkBroadcastChannelRegistry::create())
    , m_testSpeedMultiplier(parameters.testSpeedMultiplier)
    , m_allowsServerPreconnect(parameters.allowsServerPreconnect)
    , m_shouldRunServiceWorkersOnMainThreadForTesting(parameters.shouldRunServiceWorkersOnMainThreadForTesting)
    , m_qualifiedServerTrustDebugEnabledForTesting(parameters.qualifiedServerTrustDebugEnabledForTesting)
    , m_overrideServiceWorkerRegistrationCountTestingValue(parameters.overrideServiceWorkerRegistrationCountTestingValue)
    , m_inspectionForServiceWorkersAllowed(parameters.inspectionForServiceWorkersAllowed)
    , m_sharedWorkerServer([](NetworkSession& session, auto& ref) {
        ref.set(makeUniqueRef<WebSharedWorkerServer>(session));
    }) , m_storageManager(createNetworkStorageManager(parameters))
    , m_mockPushSubscriptionOriginsForTesting(parameters.mockPushSubscriptionOriginsForTesting)
#if ENABLE(WEB_PUSH_NOTIFICATIONS)
    , m_notificationManager(NetworkNotificationManager::create(parameters.sessionID.isEphemeral() ? String { } : parameters.webPushMachServiceName, configurationWithHostAuditToken(parameters.webPushDaemonConnectionConfiguration)))
#endif
#if ENABLE(DECLARATIVE_WEB_PUSH)
    , m_isDeclarativeWebPushEnabled(parameters.isDeclarativeWebPushEnabled)
#endif
#if ENABLE(CONTENT_EXTENSIONS)
    , m_resourceMonitorThrottlerDirectory(parameters.resourceMonitorThrottlerDirectory)
#endif
#if HAVE(WEBCONTENTRESTRICTIONS_PATH_SPI)
    , m_webContentRestrictionsConfigurationFile(parameters.webContentRestrictionsConfigurationFile)
#endif
    , m_dataStoreIdentifier(parameters.dataStoreIdentifier)
{
    setIPAddressSpaceOverridesForTesting(parameters.ipAddressSpaceOverridesForTesting);

    if (!m_sessionID.isEphemeral()) {
        String networkCacheDirectory = parameters.networkCacheDirectory;
        if (!networkCacheDirectory.isNull()) {
            SandboxExtension::consumePermanently(parameters.networkCacheDirectoryExtensionHandle);

            auto cacheOptions = NetworkProcess::singleton().cacheOptions();
            if (parameters.networkCacheSpeculativeValidationEnabled)
                cacheOptions.add(NetworkCache::CacheOption::SpeculativeRevalidation);
            if (parameters.shouldUseTestingNetworkSession)
                cacheOptions.add(NetworkCache::CacheOption::TestingMode);

            m_cache = NetworkCache::openNetworkCache(networkCacheDirectory, cacheOptions, m_sessionID);

            if (!m_cache)
                RELEASE_LOG_ERROR(NetworkCache, "Failed to initialize the WebKit network disk cache");
        }

        if (!parameters.resourceLoadStatisticsParameters.directory.isEmpty())
            SandboxExtension::consumePermanently(parameters.resourceLoadStatisticsParameters.directoryExtensionHandle);
        if (!parameters.cacheStorageDirectory.isEmpty()) {
            m_cacheStorageDirectory = parameters.cacheStorageDirectory;
            SandboxExtension::consumePermanently(parameters.cacheStorageDirectoryExtensionHandle);
        }
    }

    m_isStaleWhileRevalidateEnabled = parameters.staleWhileRevalidateEnabled;

    setTrackingPreventionEnabled(parameters.resourceLoadStatisticsParameters.enabled);
    setExemptAllowlistedCookiesFromITP(parameters.resourceLoadStatisticsParameters.exemptAllowlistedCookiesFromITP);

    setShouldSendPrivateTokenIPCForTesting(parameters.shouldSendPrivateTokenIPCForTesting);
#if ENABLE(OPT_IN_PARTITIONED_COOKIES)
    setOptInCookiePartitioningEnabled(parameters.isOptInCookiePartitioningEnabled);
#endif

    SandboxExtension::consumePermanently(parameters.serviceWorkerRegistrationDirectoryExtensionHandle);
    m_serviceWorkerInfo = ServiceWorkerInfo {
        parameters.serviceWorkerRegistrationDirectory,
        parameters.serviceWorkerProcessTerminationDelayEnabled
    };

#if ENABLE(CONTENT_EXTENSIONS)
    SandboxExtension::consumePermanently(parameters.resourceMonitorThrottlerDirectoryExtensionHandle);
#endif
#if HAVE(WEBCONTENTRESTRICTIONS_PATH_SPI)
    SandboxExtension::consumePermanently(parameters.webContentRestrictionsConfigurationExtensionHandle);
#endif
}

NetworkSession::~NetworkSession()
{
    destroyResourceLoadStatistics([] { });
    destroySwiftState(m_swiftStateToken);
}

void NetworkSession::invalidateAndCancel()
{
    m_dataTaskSet.forEach([] (auto& task) {
        task.invalidateAndCancel();
    });
    if (auto* resourceLoadStatistics = m_resourceLoadStatistics.get())
        resourceLoadStatistics->invalidateAndCancel();
    m_isInvalidated = true;

    if (m_cache) {
        auto networkCacheDirectory = m_cache->getStorageDirectory();
        m_cache = nullptr;
        FileSystem::markPurgeable(networkCacheDirectory);
    }

    if (auto server = std::exchange(m_swServer, { }))
        server->close();
}

void NetworkSession::setTrackingPreventionEnabled(bool enabled)
{
    ASSERT(!m_isInvalidated);
    bool isCurrentlyEnabled = !!m_resourceLoadStatistics;
    if (isCurrentlyEnabled == enabled)
        return;

    RELEASE_LOG(Storage, "%p - NetworkSession::setTrackingPreventionEnabled: sessionID=%" PRIu64 ", enabled=%d", this, m_sessionID.toUInt64(), enabled);

    if (auto* storageSession = networkStorageSession())
        storageSession->setTrackingPreventionEnabled(enabled);
    if (!enabled) {
        destroyResourceLoadStatistics([] { });
        return;
    }

    Ref resourceLoadStatistics = WebResourceLoadStatisticsStore::create(*this, m_resourceLoadStatisticsDirectory, m_shouldIncludeLocalhostInResourceLoadStatistics, (m_sessionID.isEphemeral() ? ResourceLoadStatistics::IsEphemeral::Yes : ResourceLoadStatistics::IsEphemeral::No));
    m_resourceLoadStatistics = resourceLoadStatistics.copyRef();
    if (!m_sessionID.isEphemeral())
        resourceLoadStatistics->populateMemoryStoreFromDisk();

    if (m_enableResourceLoadStatisticsDebugMode == EnableResourceLoadStatisticsDebugMode::Yes)
        resourceLoadStatistics->setResourceLoadStatisticsDebugMode(true);
    // This should always be forwarded since debug mode may be enabled at runtime.
    if (!m_resourceLoadStatisticsManualPrevalentResource.isEmpty())
        resourceLoadStatistics->setPrevalentResourceForDebugMode(RegistrableDomain { m_resourceLoadStatisticsManualPrevalentResource });
    forwardResourceLoadStatisticsSettings();
}

IsKnownCrossSiteTracker NetworkSession::isRequestToKnownCrossSiteTracker(const ResourceRequest& request)
{
#if ENABLE(ADVANCED_PRIVACY_PROTECTIONS)
    return WebKit::isRequestToKnownCrossSiteTracker(request);
#else
    return IsKnownCrossSiteTracker::No;
#endif
}

void NetworkSession::deleteAndRestrictWebsiteDataForRegistrableDomains(OptionSet<WebsiteDataType> dataTypes, RegistrableDomainsToDeleteOrRestrictWebsiteDataFor&& domains, CompletionHandler<void(HashSet<RegistrableDomain>&&)>&& completionHandler)
{
    if (CheckedPtr storageSession = networkStorageSession()) {
        for (auto& domain : borrow(domains.domainsToEnforceSameSiteStrictFor))
            storageSession->setAllCookiesToSameSiteStrict(domain, [] { });
    }
    domains.domainsToEnforceSameSiteStrictFor.clear();

    NetworkProcess::singleton().deleteAndRestrictWebsiteDataForRegistrableDomains(m_sessionID, dataTypes, WTF::move(domains), WTF::move(completionHandler));
}

bool NetworkSession::isPrevalentDomain(const URL& url) const
{
    CheckedPtr storageSession = networkStorageSession();
    return storageSession && storageSession->shouldBlockThirdPartyCookies(RegistrableDomain { url });
}

void NetworkSession::setExemptAllowlistedCookiesFromITP(bool exempt)
{
    if (CheckedPtr storageSession = networkStorageSession())
        storageSession->setExemptAllowlistedCookiesFromITP(exempt);
}

void NetworkSession::setFirstPartyHostCNAMEDomain(String&& firstPartyHost, WebCore::RegistrableDomain&& cnameDomain)
{
    ASSERT(!firstPartyHost.isEmpty() && !cnameDomain.isEmpty() && firstPartyHost != cnameDomain.string());
    if (firstPartyHost.isEmpty() || cnameDomain.isEmpty() || firstPartyHost == cnameDomain.string())
        return;
    m_firstPartyHostCNAMEDomains.add(WTF::move(firstPartyHost), WTF::move(cnameDomain));
}

std::optional<WebCore::RegistrableDomain> NetworkSession::firstPartyHostCNAMEDomain(const String& firstPartyHost)
{
    if (firstPartyHost.isNull())
        return std::nullopt;

    auto iterator = m_firstPartyHostCNAMEDomains.find(firstPartyHost);
    if (iterator == m_firstPartyHostCNAMEDomains.end())
        return std::nullopt;
    return iterator->value;
}

void NetworkSession::setFirstPartyHostIPAddress(const String& firstPartyHost, const String& addressString)
{
    if (firstPartyHost.isEmpty() || addressString.isEmpty())
        return;

    if (auto address = WebCore::IPAddress::fromString(addressString))
        m_firstPartyHostIPAddresses.set(firstPartyHost, WTF::move(*address));
}

std::optional<WebCore::IPAddress> NetworkSession::firstPartyHostIPAddress(const String& firstPartyHost)
{
    if (firstPartyHost.isEmpty())
        return std::nullopt;

    auto iterator = m_firstPartyHostIPAddresses.find(firstPartyHost);
    if (iterator == m_firstPartyHostIPAddresses.end())
        return std::nullopt;

    return { iterator->value };
}

void NetworkSession::storePrivateClickMeasurement(WebCore::PrivateClickMeasurement&& unattributedPrivateClickMeasurement)
{
    if (m_isRunningEphemeralMeasurementTest)
        unattributedPrivateClickMeasurement.setEphemeral(WebCore::PCM::AttributionEphemeral::Yes);
    if (unattributedPrivateClickMeasurement.isEphemeral() == WebCore::PCM::AttributionEphemeral::Yes) {
        m_ephemeralMeasurement = WTF::move(unattributedPrivateClickMeasurement);
        return;
    }

    if (unattributedPrivateClickMeasurement.isSKAdNetworkAttribution())
        return donateToSKAdNetwork(WTF::move(unattributedPrivateClickMeasurement));

    m_privateClickMeasurement->storeUnattributed(WTF::move(unattributedPrivateClickMeasurement), [] { });
}

void NetworkSession::handlePrivateClickMeasurementConversion(WebCore::PCM::AttributionTriggerData&& attributionTriggerData, const URL& requestURL, const WebCore::ResourceRequest& redirectRequest, String&& attributedBundleIdentifier)
{
    String appBundleID = WTF::move(attributedBundleIdentifier);
#if PLATFORM(COCOA)
    if (appBundleID.isEmpty())
        appBundleID = applicationBundleIdentifier();
#endif

    if (!m_ephemeralMeasurement && m_sessionID.isEphemeral())
        return;

    if (m_ephemeralMeasurement) {
        auto ephemeralMeasurement = *std::exchange(m_ephemeralMeasurement, std::nullopt);

        auto redirectDomain = RegistrableDomain(redirectRequest.url());
        auto firstPartyForCookies = redirectRequest.firstPartyForCookies();

        bool hasAgedOut = WallTime::now() - ephemeralMeasurement.timeOfAdClick() > WebCore::PrivateClickMeasurement::maxAge();
        if (hasAgedOut) {
            NetworkProcess::singleton().broadcastConsoleMessage(m_sessionID, JSC::MessageSource::PrivateClickMeasurement, JSC::MessageLevel::Info, "[Private Click Measurement] Aging out ephemeral click measurement."_s);
            return;
        }

        // Ephemeral measurement can only have one pending click.
        if (ephemeralMeasurement.isNeitherSameSiteNorCrossSiteTriggeringEvent(redirectDomain, firstPartyForCookies, attributionTriggerData))
            return;
        if (ephemeralMeasurement.destinationSite().registrableDomain != RegistrableDomain(firstPartyForCookies))
            return;

        // Insert ephemeral measurement right before attribution.
        m_privateClickMeasurement->storeUnattributed(WTF::move(ephemeralMeasurement), [weakThis = WeakPtr { *this }, attributionTriggerData = WTF::move(attributionTriggerData), requestURL, redirectDomain = WTF::move(redirectDomain), firstPartyForCookies = WTF::move(firstPartyForCookies), appBundleID = WTF::move(appBundleID)] () mutable {
            CheckedPtr checkedThis = weakThis.get();
            if (!checkedThis)
                return;
            checkedThis->m_privateClickMeasurement->handleAttribution(WTF::move(attributionTriggerData), requestURL, WTF::move(redirectDomain), WTF::move(firstPartyForCookies), WTF::move(appBundleID));
        });
        return;
    }

    m_privateClickMeasurement->handleAttribution(WTF::move(attributionTriggerData), requestURL, RegistrableDomain(redirectRequest.url()), redirectRequest.firstPartyForCookies(), WTF::move(appBundleID));
}

#if ENABLE(OPT_IN_PARTITIONED_COOKIES)
void NetworkSession::setOptInCookiePartitioningEnabled(bool enabled)
{
    if (!m_resourceLoadStatistics)
        return;

    RELEASE_LOG(Storage, "NetworkSession::setOptInCookiePartitioningEnabled as %" PUBLIC_LOG_STRING " for session %" PRIu64, enabled ? "enabled" : "disabled", m_sessionID.toUInt64());
    if (CheckedPtr storageSession = networkStorageSession())
        storageSession->setOptInCookiePartitioningEnabled(enabled);
}
#endif

void NetworkSession::setPrivateClickMeasurementAppBundleIDForTesting(String&& appBundleIDForTesting)
{
#if PLATFORM(COCOA)
    auto appBundleID = applicationBundleIdentifier();
    if (!isRunningTest(appBundleID))
        SAFE_WTFLOGALWAYS("isRunningTest() returned false. appBundleID is %s.", appBundleID.isEmpty() ? "empty"_s : makeUTF8CString(appBundleID));
    RELEASE_ASSERT(isRunningTest(applicationBundleIdentifier()));
#endif
    m_privateClickMeasurement->setPrivateClickMeasurementAppBundleIDForTesting(WTF::move(appBundleIDForTesting));
}

RefPtr<WebSocketTask> NetworkSession::createWebSocketTask(WebPageProxyIdentifier, std::optional<WebCore::FrameIdentifier>, std::optional<WebCore::PageIdentifier>, NetworkSocketChannel&, const WebCore::ResourceRequest&, const String& protocol, const WebCore::ClientOrigin&, bool, bool, OptionSet<WebCore::AdvancedPrivacyProtections>, WebCore::StoredCredentialsPolicy, IsInitiatedByWorker)
{
    return nullptr;
}

void NetworkSession::registerNetworkDataTask(NetworkDataTask& task)
{
    ASSERT(!m_dataTaskSet.contains(task));
    m_dataTaskSet.add(task);
}

void NetworkSession::unregisterNetworkDataTask(NetworkDataTask& task)
{
    m_dataTaskSet.remove(task);
}

NetworkLoadScheduler& NetworkSession::networkLoadScheduler() LIFETIME_BOUND
{
    if (!m_networkLoadScheduler)
        lazyInitialize(m_networkLoadScheduler, NetworkLoadScheduler::create());
    return *m_networkLoadScheduler;
}


#if ENABLE(NETWORK_ISSUE_REPORTING)

void NetworkSession::reportNetworkIssue(WebPageProxyIdentifier pageIdentifier, const URL& requestURL)
{
    protect(NetworkProcess::singleton().parentProcessConnection())->send(Messages::NetworkProcessProxy::ReportNetworkIssue(pageIdentifier, requestURL), 0);
}

#endif // ENABLE(NETWORK_ISSUE_REPORTING)

void NetworkSession::addNavigationPreloaderTask(ServiceWorkerFetchTask& task)
{
    m_navigationPreloaders.add(task.fetchIdentifier(), task);
}

ServiceWorkerFetchTask* NetworkSession::navigationPreloaderTaskFromFetchIdentifier(FetchIdentifier identifier)
{
    return m_navigationPreloaders.get(identifier);
}

WebSWOriginStore* NetworkSession::swOriginStore() const
{
    return m_swServer ? &downcast<WebSWOriginStore>(m_swServer->originStore()) : nullptr;
}

SWServer& NetworkSession::ensureSWServer() LIFETIME_BOUND
{
    if (!m_swServer) {
        auto info = valueOrDefault(m_serviceWorkerInfo);
        auto path = info.databasePath;
        // There should already be a registered path for this PAL::SessionID.
        // If there's not, then where did this PAL::SessionID come from?
        ASSERT(m_sessionID.isEphemeral() || !path.isEmpty());
        auto inspectable = m_inspectionForServiceWorkersAllowed ? ServiceWorkerIsInspectable::Yes : ServiceWorkerIsInspectable::No;
        m_swServer = SWServer::create(*this, WebSWOriginStore::create(), info.processTerminationDelayEnabled, WTF::move(path), m_sessionID, shouldRunServiceWorkersOnMainThreadForTesting(), NetworkProcess::singleton().parentProcessHasServiceWorkerEntitlement(), overrideServiceWorkerRegistrationCountTestingValue(), inspectable);
    }
    return *m_swServer;
}

bool NetworkSession::hasServiceWorkerDatabasePath() const
{
    return m_serviceWorkerInfo && !m_serviceWorkerInfo->databasePath.isEmpty();
}

void NetworkSession::requestBackgroundFetchPermission(const ClientOrigin& origin, CompletionHandler<void(bool)>&& callback)
{
    NetworkProcess::singleton().requestBackgroundFetchPermission(m_sessionID, origin, WTF::move(callback));
}

#if ENABLE(INSPECTOR_NETWORK_THROTTLING)
void NetworkSession::setEmulatedConditions(std::optional<uint64_t> bandwidthBytesPerSecond, Seconds latency)
{
    m_emulatedBandwidthBytesPerSecond = bandwidthBytesPerSecond;
    m_emulatedLatency = latency;

    m_dataTaskSet.forEach([](auto& task) {
        task.notifyEmulatedConditionsChanged();
    });
}
#endif // ENABLE(INSPECTOR_NETWORK_THROTTLING)

void NetworkSession::softUpdate(ServiceWorkerJobData&& jobData, bool shouldRefreshCache, WebCore::ResourceRequest&& request, CompletionHandler<void(WebCore::WorkerFetchResult&&)>&& completionHandler)
{
    m_softUpdateLoaders.add(ServiceWorkerSoftUpdateLoader::create(*this, WTF::move(jobData), shouldRefreshCache, WTF::move(request), WTF::move(completionHandler)));
}

void NetworkSession::createContextConnection(const WebCore::Site& site, std::optional<WebCore::ProcessIdentifier> requestingProcessIdentifier, std::optional<WebCore::ScriptExecutionContextIdentifier> serviceWorkerPageIdentifier, WebCore::CrossOriginEmbedderPolicyValue workerCrossOriginEmbedderPolicy, CompletionHandler<void()>&& completionHandler)
{
    ASSERT(!site.isEmpty());
    protect(NetworkProcess::singleton().parentProcessConnection())->sendWithAsyncReply(Messages::NetworkProcessProxy::EstablishRemoteWorkerContextConnectionToNetworkProcess { RemoteWorkerType::ServiceWorker, site, requestingProcessIdentifier, serviceWorkerPageIdentifier, m_sessionID, workerCrossOriginEmbedderPolicy }, [completionHandler = WTF::move(completionHandler)](auto) mutable {
        completionHandler();
    }, 0);
}

void NetworkSession::appBoundDomains(CompletionHandler<void(HashSet<WebCore::RegistrableDomain>&&)>&& completionHandler)
{
#if ENABLE(APP_BOUND_DOMAINS)
    protect(NetworkProcess::singleton().parentProcessConnection())->sendWithAsyncReply(Messages::NetworkProcessProxy::GetAppBoundDomains { m_sessionID }, WTF::move(completionHandler), 0);
#else
    completionHandler({ });
#endif
}

void NetworkSession::addAllowedFirstPartyForCookies(WebCore::ProcessIdentifier webProcessIdentifier, std::optional<WebCore::ProcessIdentifier> requestingProcessIdentifier, WebCore::RegistrableDomain&& firstPartyForCookies)
{
    if (requestingProcessIdentifier && (requestingProcessIdentifier != webProcessIdentifier) && !NetworkProcess::singleton().allowsFirstPartyForCookies(requestingProcessIdentifier.value(), firstPartyForCookies)) {
        ASSERT_NOT_REACHED();
        return;
    }

    NetworkProcess::singleton().addAllowedFirstPartyDomainForCookies(webProcessIdentifier, WTF::move(firstPartyForCookies), LoadedWebArchive::No, [] { });
}

RefPtr<SWRegistrationStore> NetworkSession::createRegistrationStore(WebCore::SWServer& server)
{
    if (m_sessionID.isEphemeral())
        return nullptr;

    return WebSWRegistrationStore::create(server, m_storageManager.get());
}

RefPtr<BackgroundFetchRecordLoader> NetworkSession::createBackgroundFetchRecordLoader(BackgroundFetchRecordLoaderClient& client, const WebCore::BackgroundFetchRequest& request, size_t responseDataSize, const ClientOrigin& clientOrigin)
{
    return RefPtr { BackgroundFetchLoad::create(NetworkProcess::singleton(), m_sessionID, client, request, responseDataSize, clientOrigin) };
}

BackgroundFetchStoreImpl& NetworkSession::ensureBackgroundFetchStore() LIFETIME_BOUND
{
    if (!m_backgroundFetchStore)
        lazyInitialize(m_backgroundFetchStore, BackgroundFetchStoreImpl::create(m_storageManager.get(), ensureSWServer()));
    return *m_backgroundFetchStore;
}

#if ENABLE(CONTENT_EXTENSIONS)
WebCore::ResourceMonitorThrottlerHolder& NetworkSession::resourceMonitorThrottler() LIFETIME_BOUND
{
    if (!m_resourceMonitorThrottler) {
        RELEASE_LOG(ResourceMonitoring, "NetworkSession::resourceMonitorThrottler sessionID=%" PRIu64 ", ResourceMonitorThrottler is created.", m_sessionID.toUInt64());
        lazyInitialize(m_resourceMonitorThrottler, WebCore::ResourceMonitorThrottlerHolder::create(m_resourceMonitorThrottlerDirectory));
    }

    return *m_resourceMonitorThrottler;
}

void NetworkSession::clearResourceMonitorThrottlerData(CompletionHandler<void()>&& completionHandler)
{
    protect(resourceMonitorThrottler())->clearAllData(WTF::move(completionHandler));
}

#endif

} // namespace WebKit
