/*
 * Copyright (C) 2015-2021 Apple Inc. All rights reserved.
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

#include "AppPrivacyReport.h"
#include "BackgroundFetchState.h"
#include "BackgroundFetchStoreImpl.h"
#include "DataTaskIdentifier.h"
#include "NavigatingToAppBoundDomain.h"
#include "NetworkCacheForward.h"
#include "NetworkNotificationManager.h"
#include "NetworkResourceLoadIdentifier.h"
#include "NetworkStorageSession.h"
#include "PrivateClickMeasurementManagerInterface.h"
#include "PrivateRelayed.h"
#include "SandboxExtension.h"
#include "ServiceWorkerSoftUpdateLoader.h"
#include "WebPageProxyIdentifier.h"
#include "WebResourceLoadStatisticsStore.h"
#include <WebCore/BlobRegistryImpl.h>
#include <WebCore/CertificateInfo.h>
#include <WebCore/ClientOrigin.h>
#include <WebCore/DNS.h>
#include <WebCore/FetchIdentifier.h>
#include <WebCore/PageIdentifier.h>
#include <WebCore/PrivateClickMeasurement.h>
#include <WebCore/RegistrableDomain.h>
#include <WebCore/SWServerDelegate.h>
#include <WebCore/StoredCredentialsPolicy.h>
#include <WebCore/Timer.h>
#include <pal/SessionID.h>
#include <wtf/CheckedPtr.h>
#include <wtf/Deque.h>
#include <wtf/HashSet.h>
#include <wtf/LazyUniqueRef.h>
#include <wtf/Ref.h>
#include <wtf/RefCountable.h>
#include <wtf/RefCountedAndCanMakeWeakPtr.h>
#include <wtf/Seconds.h>
#include <wtf/TZoneMalloc.h>
#include <wtf/ThreadSafeWeakHashSet.h>
#include <wtf/UniqueRef.h>
#include <wtf/WeakPtr.h>
#include <wtf/text/WTFString.h>

namespace WebCore {
enum class IPAddressSpace : uint8_t;
class ResourceMonitorThrottlerHolder;
class ResourceRequest;
class ResourceError;
class SWServer;
class SecurityOriginData;
enum class AdvancedPrivacyProtections : uint16_t;
enum class IncludeHttpOnlyCookies : bool;
enum class PermissionState : uint8_t;
enum class ShouldSample : bool;
enum class IsInitiatedByWorker : bool;
struct ClientOrigin;
}

namespace WTF {
enum class Critical : bool;
}

namespace WebKit {
class BackgroundFetchStoreImpl;
class NetworkBroadcastChannelRegistry;
class NetworkDataTask;
class NetworkLoadScheduler;
class NetworkProcess;
class NetworkConnectionToWebProcess;
class NetworkResourceLoader;
struct NetworkResourceLoadParameters;
class NetworkSocketChannel;
class NetworkStorageManager;
class ServiceWorkerFetchTask;
class WebPageNetworkParameters;
class WebResourceLoadStatisticsStore;
class WebSharedWorkerServer;
class WebSocketTask;
class WebSWOriginStore;

// For Swift, which returns a parked loader to C++ in one, and takes a claim's load parameters in the other.
using RefPtrNetworkResourceLoader = RefPtr<NetworkResourceLoader>;
// For Swift, which returns the session's background fetch store to SWServer.
using RefBackgroundFetchStore = Ref<WebCore::BackgroundFetchStore>;
using NetworkResourceLoadParametersArgument = WTF::MoveOnlyArgument<NetworkResourceLoadParameters>;
using OptionalIPAddress = std::optional<WebCore::IPAddress>;
class WebSWServerConnection;
struct BackgroundFetchState;
struct NetworkSessionCreationParameters;

enum class WebsiteDataType : uint32_t;

namespace CacheStorage {
class Engine;
}

class SWIFT_PRIVATE_FILEID("WebKit/NetworkSession.swift") NetworkSession : public WebCore::SWServerDelegate, public CanMakeCheckedPtr<NetworkSession> {
    WTF_MAKE_TZONE_ALLOCATED(NetworkSession);
    WTF_OVERRIDE_DELETE_FOR_CHECKED_PTR(NetworkSession);
public:
    static std::unique_ptr<NetworkSession> create(const NetworkSessionCreationParameters&);
    virtual ~NetworkSession();

    virtual void invalidateAndCancel();
    bool isInvalidated() const { return m_isInvalidated; }
    virtual bool shouldLogCookieInformation() const { return false; }
    virtual Vector<WebCore::SecurityOriginData> hostNamesWithAlternativeServices() const { return { }; }
    virtual void deleteAlternativeServicesForHostNames(const Vector<String>&) { }
    virtual void clearAlternativeServices(WallTime) { }
    virtual HashSet<WebCore::SecurityOriginData> originsWithCredentials() { return { }; }
    virtual void removeCredentialsForOrigins(const Vector<WebCore::SecurityOriginData>&) { }
    virtual void clearCredentials(WallTime) { }
    void loadImageForDecoding(WebCore::ResourceRequest&&, WebPageProxyIdentifier, size_t, CompletionHandler<void(std::expected<Ref<WebCore::FragmentedSharedBuffer>, WebCore::ResourceError>&&)>&&);

    // CanMakeCheckedPtr.
    uint32_t checkedPtrCount() const final { return CanMakeCheckedPtr::checkedPtrCount(); }
    uint32_t checkedPtrCountWithoutThreadCheck() const final { return CanMakeCheckedPtr::checkedPtrCountWithoutThreadCheck(); }
    SWIFT_UNSAFE void incrementCheckedPtrCount() const final { CanMakeCheckedPtr::incrementCheckedPtrCount(); }
    SWIFT_UNSAFE void decrementCheckedPtrCount() const final { CanMakeCheckedPtr::decrementCheckedPtrCount(); }
    SWIFT_UNSAFE void setDidBeginCheckedPtrDeletion() final { CanMakeCheckedPtr::setDidBeginCheckedPtrDeletion(); }

    // The replies of the members Swift implements (NetworkSession.swift), named for Swift, which cannot name the specialization.
    using VoidReply = WTF::MoveOnlyArgument<CompletionHandler<void()>>;
    using StringReply = WTF::MoveOnlyArgument<CompletionHandler<void(String)>>;

    PAL::SessionID sessionID() const { return m_sessionID; }
    NODELETE NetworkStorageSession* networkStorageSession() const;

    void registerNetworkDataTask(NetworkDataTask&);
    void unregisterNetworkDataTask(NetworkDataTask&);

    void destroyPrivateClickMeasurementStore(VoidReply);

    WebResourceLoadStatisticsStore* resourceLoadStatistics() const LIFETIME_BOUND { return m_resourceLoadStatistics.get(); }
    void setTrackingPreventionEnabled(bool);
    NODELETE bool isTrackingPreventionEnabled() const;
    static WebCore::IsKnownCrossSiteTracker isRequestToKnownCrossSiteTracker(const WebCore::ResourceRequest&);
    static WebCore::IsKnownCrossSiteTracker isResourceFromKnownCrossSiteTracker(URL firstParty, URL resource);
    bool isPrevalentDomain(const URL&) const;
    using WebsiteDataTypes = OptionSet<WebsiteDataType>;
    using RegistrableDomainSetReply = WTF::MoveOnlyArgument<CompletionHandler<void(HashSet<WebCore::RegistrableDomain>&&)>>;
    void deleteAndRestrictWebsiteDataForRegistrableDomains(OptionSet<WebsiteDataType>, RegistrableDomainsToDeleteOrRestrictWebsiteDataFor&&, CompletionHandler<void(HashSet<WebCore::RegistrableDomain>&&)>&&);
    void registrableDomainsWithWebsiteData(WebsiteDataTypes, RegistrableDomainSetReply);
    bool enableResourceLoadStatisticsLogTestingEvent() const { return m_enableResourceLoadStatisticsLogTestingEvent; }
    void setResourceLoadStatisticsLogTestingEvent(bool log) { m_enableResourceLoadStatisticsLogTestingEvent = log; }
    virtual bool hasIsolatedSession(const WebCore::RegistrableDomain&) const { return false; }
    virtual void clearIsolatedSessions() { }
    NODELETE void setShouldDowngradeReferrerForTesting(bool);
    NODELETE bool shouldDowngradeReferrer() const;
    SWIFT_MAIN_ACTOR void setThirdPartyCookieBlockingMode(WebCore::ThirdPartyCookieBlockingMode);
    WebCore::ThirdPartyCookieBlockingMode thirdPartyCookieBlockingMode() const { return m_thirdPartyCookieBlockingMode; }
    SWIFT_MAIN_ACTOR void setShouldEnbleSameSiteStrictEnforcement(WebCore::SameSiteStrictEnforcementEnabled);
    void setExemptAllowlistedCookiesFromITP(bool);
    void setFirstPartyHostCNAMEDomain(String&& firstPartyHost, WebCore::RegistrableDomain&& cnameDomain);
    std::optional<WebCore::RegistrableDomain> firstPartyHostCNAMEDomain(const String& firstPartyHost);
    void setFirstPartyHostIPAddress(const String& firstPartyHost, const String& addressString);
    std::optional<WebCore::IPAddress> firstPartyHostIPAddress(const String& firstPartyHost);
    void setThirdPartyCNAMEDomainForTesting(WebCore::RegistrableDomain&& domain) { m_thirdPartyCNAMEDomainForTesting = WTF::move(domain); };
    std::optional<WebCore::RegistrableDomain> thirdPartyCNAMEDomainForTesting() const { return m_thirdPartyCNAMEDomainForTesting; }
    void resetFirstPartyDNSData();
    SWIFT_MAIN_ACTOR void destroyResourceLoadStatistics(VoidReply);

    // Implemented in Swift, which keeps the address space overrides for testing in the session's Swift state, and takes
    // the port unwrapped (Swift cannot unwrap a std::optional<uint16_t> on Windows).
    SWIFT_MAIN_ACTOR WebCore::IPAddressSpace classifyConnectionAddressSpaceForPort(OptionalIPAddress, bool hasPort, uint16_t port) const;
    WebCore::IPAddressSpace classifyConnectionAddressSpace(const std::optional<WebCore::IPAddress>& address, const URL& url) const { auto port = url.port(); return classifyConnectionAddressSpaceForPort(address, !!port, port.value_or(0)); }

#if ENABLE(APP_BOUND_DOMAINS)
    virtual bool hasAppBoundSession() const { return false; }
    virtual void clearAppBoundSession() { }
#endif

    void storePrivateClickMeasurement(WebCore::PrivateClickMeasurement&&);
    virtual void donateToSKAdNetwork(WebCore::PrivateClickMeasurement&&) { }
    virtual void notifyAdAttributionKitOfSessionTermination() { }
    void handlePrivateClickMeasurementConversion(WebCore::PCM::AttributionTriggerData&&, const URL& requestURL, const WebCore::ResourceRequest& redirectRequest, String&& attributedBundleIdentifier);
    void simulatePrivateClickMeasurementConversion(int priority, int triggerData, URL sourceURL, URL destinationURL);
    void dumpPrivateClickMeasurement(StringReply);
    void clearPrivateClickMeasurement(VoidReply);
    void clearPrivateClickMeasurementForRegistrableDomain(WebCore::RegistrableDomain, VoidReply);
    void setPrivateClickMeasurementOverrideTimerForTesting(bool value);
    void markAttributedPrivateClickMeasurementsAsExpiredForTesting(VoidReply);
    void setPrivateClickMeasurementTokenPublicKeyURLForTesting(URL);
    void setPrivateClickMeasurementTokenSignatureURLForTesting(URL);
    void setPrivateClickMeasurementAttributionReportURLsForTesting(URL sourceURL, URL destinationURL);
    void markPrivateClickMeasurementsAsExpiredForTesting();
    NODELETE void setPrivateClickMeasurementEphemeralMeasurementForTesting(bool);
    void setPCMFraudPreventionValuesForTesting(String unlinkableToken, String secretToken, String signature, String keyID);
    void firePrivateClickMeasurementTimerImmediatelyForTesting();
    void allowTLSCertificateChainForLocalPCMTesting(WebCore::CertificateInfo);
    void setPrivateClickMeasurementAppBundleIDForTesting(String&&);

    // The kept-alive loads are Swift's (NetworkSession.swift), in the session's Swift state.
    SWIFT_MAIN_ACTOR void addKeptAliveLoad(NetworkResourceLoader&);
    SWIFT_MAIN_ACTOR void removeKeptAliveLoad(NetworkResourceLoader&);

    // The loaders awaiting a web process transfer, their destinations, pending claims and expiry are Swift's
    // (NetworkSession.swift), in the session's Swift state.
    SWIFT_MAIN_ACTOR void addLoaderAwaitingWebProcessTransfer(NetworkResourceLoader&);
    SWIFT_MAIN_ACTOR void setParkedLoaderDestinationAndResolvePendingClaims(NetworkResourceLoadIdentifier, WebCore::ProcessIdentifier destinationWebProcess);
    SWIFT_MAIN_ACTOR void removeLoaderWaitingWebProcessTransfer(NetworkResourceLoadIdentifier);
    SWIFT_MAIN_ACTOR size_t loadersAwaitingWebProcessTransferCount() const;
    // False if no loader is parked for this identifier (legitimate fallthrough to fresh load).
    SWIFT_MAIN_ACTOR bool hasLoaderAwaitingWebProcessTransfer(NetworkResourceLoadIdentifier) const;

    enum class LoaderAwaitingWebProcessTransferOutcome : uint8_t {
        Success, // the caller resumed the parked loader
        Pending, // destination not yet known from UIProcess (the claim is queued)
        WrongCaller, // destination known, caller is not it (call site MESSAGE_CHECKs)
        PendingClaimsFull, // destination not yet known and the pending-claim queue is full (call site MESSAGE_CHECKs)
    };
    // The loader must be parked (hasLoaderAwaitingWebProcessTransfer).
    SWIFT_MAIN_ACTOR LoaderAwaitingWebProcessTransferOutcome claimLoaderAwaitingWebProcessTransfer(NetworkResourceLoadIdentifier, NetworkConnectionToWebProcess& caller, NetworkResourceLoadParametersArgument);

    // Unchecked take for the trusted in-NetworkProcess Enhanced Security return-to-sender path, where a
    // declined process swap resumes the load in the original process. There is no untrusted caller to
    // validate here (and the declined loader never had a destination recorded), so this bypasses the
    // ownership check used by the ScheduleResourceLoad IPC path above.
    SWIFT_MAIN_ACTOR RefPtrNetworkResourceLoader takeParkedLoaderForOriginalProcess(NetworkResourceLoadIdentifier);

#if ENABLE(IPC_TESTING_API)
    // Insert a synthetic parked entry without a real NetworkResourceLoader. Returns false if an entry
    // for `identifier` is already parked. Used by tests to deterministically drive the bind-to-claimant
    // ownership check in claimLoaderAwaitingWebProcessTransfer.
    SWIFT_MAIN_ACTOR bool addSyntheticLoaderAwaitingWebProcessTransferForTesting(NetworkResourceLoadIdentifier, WebCore::ProcessIdentifier destination);
    SWIFT_MAIN_ACTOR void removeSyntheticLoaderAwaitingWebProcessTransferForTesting(NetworkResourceLoadIdentifier);
#endif

    NetworkCache::Cache* cache() LIFETIME_BOUND { return m_cache.get(); }

    // The session's prefetch cache, which its Swift state owns.
    SWIFT_MAIN_ACTOR void clearPrefetchCache();
    SWIFT_MAIN_ACTOR void storeInPrefetchCache(URL, WebCore::ResourceResponse, PrivateRelayed, RefPtr<WebCore::FragmentedSharedBuffer>);

    virtual RefPtr<WebSocketTask> createWebSocketTask(WebPageProxyIdentifier, std::optional<WebCore::FrameIdentifier>, std::optional<WebCore::PageIdentifier>, NetworkSocketChannel&, const WebCore::ResourceRequest&, const String& protocol, const WebCore::ClientOrigin&, bool hadMainFrameMainResourcePrivateRelayed, bool allowPrivacyProxy, OptionSet<WebCore::AdvancedPrivacyProtections>, WebCore::StoredCredentialsPolicy, WebCore::IsInitiatedByWorker);
    virtual void removeWebSocketTask(WebSocketTask&) { }
    virtual void addWebSocketTask(WebSocketTask&) { }

    WebCore::BlobRegistryImpl& blobRegistry() LIFETIME_BOUND { return m_blobRegistry; }
    NetworkBroadcastChannelRegistry& broadcastChannelRegistry() LIFETIME_BOUND { return m_broadcastChannelRegistry; }

    unsigned testSpeedMultiplier() const { return m_testSpeedMultiplier; }
    bool allowsServerPreconnect() const { return m_allowsServerPreconnect; }
    bool shouldRunServiceWorkersOnMainThreadForTesting() const { return m_shouldRunServiceWorkersOnMainThreadForTesting; }
    std::optional<unsigned> overrideServiceWorkerRegistrationCountTestingValue() const { return m_overrideServiceWorkerRegistrationCountTestingValue; }
    bool isStaleWhileRevalidateEnabled() const { return m_isStaleWhileRevalidateEnabled; }
    bool qualifiedServerTrustDebugEnabledForTesting() const { return m_qualifiedServerTrustDebugEnabledForTesting; }

    SWIFT_MAIN_ACTOR void lowMemoryHandler(WTF::Critical);

    void removeSoftUpdateLoader(ServiceWorkerSoftUpdateLoader* loader) { m_softUpdateLoaders.remove(loader); }
    void addNavigationPreloaderTask(ServiceWorkerFetchTask&);
    NODELETE ServiceWorkerFetchTask* navigationPreloaderTaskFromFetchIdentifier(WebCore::FetchIdentifier);
    void removeNavigationPreloaderTask(ServiceWorkerFetchTask&);

    WebCore::SWServer* swServer() LIFETIME_BOUND { return m_swServer.get(); }
    WebCore::SWServer& ensureSWServer() LIFETIME_BOUND;
    void registerSWServerConnection(WebSWServerConnection&);
    void unregisterSWServerConnection(WebSWServerConnection&);

    NODELETE bool hasServiceWorkerDatabasePath() const;

    // The background fetch members are Swift's (NetworkSession.swift), which names their replies through these aliases.
    using StringVectorReply = WTF::MoveOnlyArgument<CompletionHandler<void(Vector<String>&&)>>;
    using BackgroundFetchStateReply = WTF::MoveOnlyArgument<CompletionHandler<void(std::optional<BackgroundFetchState>&&)>>;
    void getAllBackgroundFetchIdentifiers(StringVectorReply);
    void getBackgroundFetchState(String, BackgroundFetchStateReply);
    void abortBackgroundFetch(String, VoidReply);
    void pauseBackgroundFetch(String, VoidReply);
    void resumeBackgroundFetch(String, VoidReply);
    void clickBackgroundFetch(String, VoidReply);

    WebSharedWorkerServer* sharedWorkerServer() LIFETIME_BOUND { return const_cast<WebSharedWorkerServer*>(m_sharedWorkerServer.getIfExists()); }
    WebSharedWorkerServer& ensureSharedWorkerServer() LIFETIME_BOUND { return const_cast<WebSharedWorkerServer&>(m_sharedWorkerServer.get(*this)); }

    NetworkStorageManager& storageManager() LIFETIME_BOUND { return m_storageManager.get(); }
    void clearCacheEngine();

    NetworkLoadScheduler& networkLoadScheduler() LIFETIME_BOUND;

    PCM::ManagerInterface& privateClickMeasurement() LIFETIME_BOUND { return m_privateClickMeasurement.get(); }
    void setPrivateClickMeasurementDebugMode(bool);
    bool privateClickMeasurementDebugModeEnabled() const { return m_privateClickMeasurementDebugModeEnabled; }
    void setPrivateClickMeasurementPrivateRelayEnforcement(bool);
    bool privateClickMeasurementPrivateRelayEnforcementEnabled() const { return m_privateClickMeasurementPrivateRelayEnforcementEnabled; }

    NODELETE void setShouldSendPrivateTokenIPCForTesting(bool);
    bool shouldSendPrivateTokenIPCForTesting() const { return m_shouldSendPrivateTokenIPCForTesting; }
#if ENABLE(OPT_IN_PARTITIONED_COOKIES)
    void setOptInCookiePartitioningEnabled(bool);
#endif

#if PLATFORM(COCOA)
    AppPrivacyReportTestingData& appPrivacyReportTestingData() LIFETIME_BOUND { return m_appPrivacyReportTestingData; }
#endif

    virtual void removeNetworkWebsiteData(std::optional<WallTime>, std::optional<HashSet<WebCore::RegistrableDomain>>&&, CompletionHandler<void()>&& completionHandler) { completionHandler(); }

    virtual void dataTaskWithRequest(WebPageProxyIdentifier, WebCore::ResourceRequest&&, const std::optional<WebCore::SecurityOriginData>& topOrigin, CompletionHandler<void(DataTaskIdentifier)>&&) { }
    virtual void cancelDataTask(DataTaskIdentifier) { }
    virtual void addWebPageNetworkParameters(WebPageProxyIdentifier, WebPageNetworkParameters&&) { }
    virtual void removeWebPageNetworkParameters(WebPageProxyIdentifier) { }
    virtual size_t countNonDefaultSessionSets() const { return 0; }

    NODELETE String attributedBundleIdentifierFromPageIdentifier(WebPageProxyIdentifier) const;

#if ENABLE(NETWORK_ISSUE_REPORTING)
    void reportNetworkIssue(WebPageProxyIdentifier, const URL&);
#endif

#if ENABLE(WEB_PUSH_NOTIFICATIONS)
    NetworkNotificationManager& notificationManager() LIFETIME_BOUND { return m_notificationManager.get(); }
#endif

    const Vector<WebCore::SecurityOriginData>& mockPushSubscriptionOriginsForTesting() const LIFETIME_BOUND { return m_mockPushSubscriptionOriginsForTesting; }

#if ENABLE(INSPECTOR_NETWORK_THROTTLING)
    std::pair<std::optional<uint64_t> /* bandwidthBytesPerSecond */, Seconds /* latency */> emulatedConditions() const { return { m_emulatedBandwidthBytesPerSecond, m_emulatedLatency }; }
    void setEmulatedConditions(std::optional<uint64_t> bandwidthBytesPerSecond, Seconds latency);
#endif

#if PLATFORM(COCOA)
    virtual void clearProxyConfigData() { }
    virtual void setProxyConfigData(const Vector<std::pair<Vector<uint8_t>, std::optional<WTF::UUID>>>&) { };
#endif

    virtual bool canPrefetchDNS() const { return true; }
    virtual bool hasCompressionDictionarySupport() const { return false; }

    void setInspectionForServiceWorkersAllowed(bool);
    SWIFT_MAIN_ACTOR void setPersistedDomains(HashSet<WebCore::RegistrableDomain>);
    // FIXME: Swift iterating the HashSet references an iterator conformance that does not link on Windows.
    Vector<WebCore::RegistrableDomain> persistedDomainsVector() const { return copyToVector(m_persistedDomains); }

    // Implemented in Swift, which keeps the recent connection times in the session's Swift state.
    SWIFT_MAIN_ACTOR void recordHTTPSConnectionTiming(WebCore::NetworkLoadMetrics);
    SWIFT_MAIN_ACTOR double currentHTTPSConnectionAverageTiming() const;

    virtual bool isNetworkSessionCocoa() const { return false; }

#if ENABLE(DECLARATIVE_WEB_PUSH)
    bool isDeclarativeWebPushEnabled() const { return m_isDeclarativeWebPushEnabled; }
#endif

#if ENABLE(CONTENT_EXTENSIONS)
    WebCore::ResourceMonitorThrottlerHolder& resourceMonitorThrottler() LIFETIME_BOUND;

    void clearResourceMonitorThrottlerData(CompletionHandler<void()>&&);
#endif

#if HAVE(WEBCONTENTRESTRICTIONS_PATH_SPI)
    String webContentRestrictionsConfigurationFile() const { return m_webContentRestrictionsConfigurationFile; }
#endif

    std::optional<WTF::UUID> dataStoreIdentifier() const { return m_dataStoreIdentifier; }

protected:
    NetworkSession(const NetworkSessionCreationParameters&);

    // Implemented in Swift: the session's Swift state, made for the session and destroyed with it.
    SWIFT_MAIN_ACTOR uint64_t createSwiftState();
    SWIFT_MAIN_ACTOR static void destroySwiftState(uint64_t token);
    uint64_t swiftStateToken() const { return m_swiftStateToken; }

    SWIFT_MAIN_ACTOR void forwardResourceLoadStatisticsSettings();
    NODELETE WebSWOriginStore* swOriginStore() const LIFETIME_BOUND;

    // SWServerDelegate
    void softUpdate(WebCore::ServiceWorkerJobData&&, bool shouldRefreshCache, WebCore::ResourceRequest&&, CompletionHandler<void(WebCore::WorkerFetchResult&&)>&&) final;
    void createContextConnection(const WebCore::Site&, std::optional<WebCore::ProcessIdentifier>, std::optional<WebCore::ScriptExecutionContextIdentifier>, WebCore::CrossOriginEmbedderPolicyValue, CompletionHandler<void()>&&) final;
    void appBoundDomains(CompletionHandler<void(HashSet<WebCore::RegistrableDomain>&&)>&&) final;
    void addAllowedFirstPartyForCookies(WebCore::ProcessIdentifier, std::optional<WebCore::ProcessIdentifier>, WebCore::RegistrableDomain&&) final;
    RefPtr<WebCore::SWRegistrationStore> createRegistrationStore(WebCore::SWServer&) final;
    void requestBackgroundFetchPermission(const WebCore::ClientOrigin&, CompletionHandler<void(bool)>&&) final;
    RefPtr<WebCore::BackgroundFetchRecordLoader> createBackgroundFetchRecordLoader(WebCore::BackgroundFetchRecordLoaderClient&, const WebCore::BackgroundFetchRequest&, size_t responseDataSize, const WebCore::ClientOrigin&) final;
    Ref<WebCore::BackgroundFetchStore> createBackgroundFetchStore() final;

    BackgroundFetchStoreImpl& ensureBackgroundFetchStore() LIFETIME_BOUND;

    PAL::SessionID m_sessionID;
    ThreadSafeWeakHashSet<NetworkDataTask> m_dataTaskSet;
    String m_resourceLoadStatisticsDirectory;
    RefPtr<WebResourceLoadStatisticsStore> m_resourceLoadStatistics;
    ShouldIncludeLocalhost m_shouldIncludeLocalhostInResourceLoadStatistics { ShouldIncludeLocalhost::Yes };
    EnableResourceLoadStatisticsDebugMode m_enableResourceLoadStatisticsDebugMode { EnableResourceLoadStatisticsDebugMode::No };
    WebCore::RegistrableDomain m_resourceLoadStatisticsManualPrevalentResource;
    bool m_enableResourceLoadStatisticsLogTestingEvent;
    bool m_downgradeReferrer { true };
    WebCore::ThirdPartyCookieBlockingMode m_thirdPartyCookieBlockingMode { WebCore::ThirdPartyCookieBlockingMode::All };
    WebCore::SameSiteStrictEnforcementEnabled m_sameSiteStrictEnforcementEnabled { WebCore::SameSiteStrictEnforcementEnabled::No };
    WebCore::FirstPartyWebsiteDataRemovalMode m_firstPartyWebsiteDataRemovalMode { WebCore::FirstPartyWebsiteDataRemovalMode::AllButCookies };
    WebCore::RegistrableDomain m_standaloneApplicationDomain;
    HashSet<WebCore::RegistrableDomain> m_persistedDomains;
    HashMap<String, WebCore::RegistrableDomain> m_firstPartyHostCNAMEDomains;
    HashMap<String, WebCore::IPAddress> m_firstPartyHostIPAddresses;
    std::optional<WebCore::RegistrableDomain> m_thirdPartyCNAMEDomainForTesting;
    bool m_isStaleWhileRevalidateEnabled { false };
    const Ref<PCM::ManagerInterface> m_privateClickMeasurement;
    bool m_privateClickMeasurementDebugModeEnabled { false };
    bool m_privateClickMeasurementPrivateRelayEnforcementEnabled { false };
    std::optional<WebCore::PrivateClickMeasurement> m_ephemeralMeasurement;
    bool m_isRunningEphemeralMeasurementTest { false };

    const uint64_t m_swiftStateToken { createSwiftState() };


    bool m_isInvalidated { false };
    NetworkCache::NetworkCachePtr m_cache;
    const RefPtr<NetworkLoadScheduler> m_networkLoadScheduler;
    WebCore::BlobRegistryImpl m_blobRegistry;
    const Ref<NetworkBroadcastChannelRegistry> m_broadcastChannelRegistry;
    unsigned m_testSpeedMultiplier { 1 };
    bool m_allowsServerPreconnect { true };
    bool m_shouldRunServiceWorkersOnMainThreadForTesting { false };
    bool m_shouldSendPrivateTokenIPCForTesting { false };
    const bool m_qualifiedServerTrustDebugEnabledForTesting { false };
    std::optional<unsigned> m_overrideServiceWorkerRegistrationCountTestingValue;
    HashSet<Ref<ServiceWorkerSoftUpdateLoader>> m_softUpdateLoaders;
    HashMap<WebCore::FetchIdentifier, WeakRef<ServiceWorkerFetchTask>> m_navigationPreloaders;

    struct ServiceWorkerInfo {
        String databasePath;
        bool processTerminationDelayEnabled { true };
    };
    std::optional<ServiceWorkerInfo> m_serviceWorkerInfo;
    RefPtr<WebCore::SWServer> m_swServer;
    const RefPtr<BackgroundFetchStoreImpl> m_backgroundFetchStore;
    bool m_inspectionForServiceWorkersAllowed { true };
    const LazyUniqueRef<NetworkSession, WebSharedWorkerServer> m_sharedWorkerServer;

    const Ref<NetworkStorageManager> m_storageManager;
    String m_cacheStorageDirectory;

#if PLATFORM(COCOA)
    AppPrivacyReportTestingData m_appPrivacyReportTestingData;
#endif

    HashMap<WebPageProxyIdentifier, String> m_attributedBundleIdentifierFromPageIdentifiers;

    SWIFT_MAIN_ACTOR void setIPAddressSpaceOverridesForTesting(String);

    Vector<WebCore::SecurityOriginData> m_mockPushSubscriptionOriginsForTesting;
#if ENABLE(WEB_PUSH_NOTIFICATIONS)
    const Ref<NetworkNotificationManager> m_notificationManager;
#endif
#if ENABLE(INSPECTOR_NETWORK_THROTTLING)
    std::optional<uint64_t> m_emulatedBandwidthBytesPerSecond;
    Seconds m_emulatedLatency;
#endif
#if ENABLE(DECLARATIVE_WEB_PUSH)
    bool m_isDeclarativeWebPushEnabled { false };
#endif
#if ENABLE(CONTENT_EXTENSIONS)
    const RefPtr<WebCore::ResourceMonitorThrottlerHolder> m_resourceMonitorThrottler;
    String m_resourceMonitorThrottlerDirectory;
#endif
#if HAVE(WEBCONTENTRESTRICTIONS_PATH_SPI)
    String m_webContentRestrictionsConfigurationFile;
#endif
    Markable<WTF::UUID> m_dataStoreIdentifier;
} SWIFT_SHARED_REFERENCE(incrementCheckedPtrCountOnNetworkSession, decrementCheckedPtrCountOnNetworkSession) SWIFT_RETURNED_AS_UNRETAINED_BY_DEFAULT;

} // namespace WebKit

// Swift holds a NetworkSession as a CheckedPtr does. Every NetworkSession is made on the heap by its subclass's create().
// FIXME: (rdar://173210238) Use `SWIFT_SHARED_REFERENCE(.incrementCheckedPtrCount, .decrementCheckedPtrCount)` when possible.

SWIFT_UNSAFE inline void incrementCheckedPtrCountOnNetworkSession(WebKit::NetworkSession* obj)
{
    obj->incrementCheckedPtrCount();
}

SWIFT_UNSAFE inline void decrementCheckedPtrCountOnNetworkSession(WebKit::NetworkSession* obj)
{
    obj->decrementCheckedPtrCount();
}
