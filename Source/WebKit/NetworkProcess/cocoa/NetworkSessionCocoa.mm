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

#import "config.h"
#import "NetworkSessionCocoa.h"

#import "AppStoreDaemonSPI.h"
#import "AuthenticationChallengeDisposition.h"
#import "AuthenticationChallengeDispositionCocoa.h"
#import "AuthenticationManager.h"
#import "DefaultWebBrowserChecks.h"
#import "Download.h"
#import "LegacyCustomProtocolManager.h"
#import "Logging.h"
#import "NetworkDataTaskBlob.h"
#import "NetworkDataTaskCocoa.h"
#import "NetworkLoad.h"
#import "NetworkProcess.h"
#import "NetworkProcessProxyMessages.h"
#import "NetworkSessionCreationParameters.h"
#import "NetworkStorageSession.h"
#import "PrivateRelayed.h"
#import "WebErrors.h"
#import "WebKit-Swift.h"
#import "WebPageNetworkParameters.h"
#import "WebPreferencesDefaultValues.h"
#import "WebPrivacyHelpers.h"
#import "WebSocketTask.h"
#import <Foundation/NSURLSession.h>
#import <Network/NSURLSession+Network.h>
#import <WebCore/AdvancedPrivacyProtections.h>
#import <WebCore/Credential.h>
#import <WebCore/FormDataStreamCocoa.h>
#import <WebCore/FrameLoaderTypes.h>
#import <WebCore/HTTPStatusCodes.h>
#import <WebCore/NotImplemented.h>
#import <WebCore/RegistrableDomain.h>
#import <WebCore/ResourceError.h>
#import <WebCore/ResourceRequest.h>
#import <WebCore/ResourceRequestCFNet.h>
#import <WebCore/ResourceResponse.h>
#import <WebCore/SharedBuffer.h>
#import <WebCore/ThreadableWebSocketChannel.h>
#import <WebCore/WebCoreURLResponse.h>
#import <pal/spi/cf/CFNetworkSPI.h>
#import <wtf/BlockPtr.h>
#import <wtf/Borrow.h>
#import <wtf/MainThread.h>
#import <wtf/NeverDestroyed.h>
#import <wtf/ObjCRuntimeExtras.h>
#import <wtf/ProcessPrivilege.h>
#import <wtf/SoftLinking.h>
#import <wtf/StdLibExtras.h>
#import <wtf/SystemTracing.h>
#import <wtf/TZoneMallocInlines.h>
#import <wtf/URL.h>
#import <wtf/WeakObjCPtr.h>
#import <wtf/cocoa/RuntimeApplicationChecksCocoa.h>
#import <wtf/cocoa/SpanCocoa.h>
#import <wtf/cocoa/TypeCastsCocoa.h>
#import <wtf/cocoa/VectorCocoa.h>
#import <wtf/darwin/NetworkOSObject.h>
#import <wtf/darwin/WeakLinking.h>
#import <wtf/text/MakeString.h>
#import <wtf/text/TextStream.h>
#import <wtf/text/WTFString.h>

#if USE(APPLE_INTERNAL_SDK)

#if ENABLE(APP_PRIVACY_REPORT) && HAVE(SYMPTOMS_FRAMEWORK)
#import <Symptoms/SymptomAnalytics.h>
#import <Symptoms/SymptomPresentationFeed.h>

SOFT_LINK_PRIVATE_FRAMEWORK_IN_UMBRELLA_OPTIONAL(Symptoms, SymptomAnalytics);
SOFT_LINK_PRIVATE_FRAMEWORK_IN_UMBRELLA_OPTIONAL(Symptoms, SymptomPresentationFeed);
SOFT_LINK_PRIVATE_FRAMEWORK_IN_UMBRELLA_OPTIONAL(Symptoms, SymptomPresentationLite);
SOFT_LINK_CLASS_OPTIONAL(SymptomAnalytics, AnalyticsWorkspace);
SOFT_LINK_CLASS_OPTIONAL(SymptomPresentationFeed, UsageFeed);
SOFT_LINK_CONSTANT_MAY_FAIL(SymptomPresentationFeed, kSymptomAnalyticsServiceDomainTrackingClearHistoryBundleIDs, const NSString *);
SOFT_LINK_CONSTANT_MAY_FAIL(SymptomPresentationFeed, kSymptomAnalyticsServiceDomainTrackingClearHistoryStartDate, const NSString *);
SOFT_LINK_CONSTANT_MAY_FAIL(SymptomPresentationFeed, kSymptomAnalyticsServiceDomainTrackingClearHistoryEndDate, const NSString *);
SOFT_LINK_CONSTANT_MAY_FAIL(SymptomPresentationFeed, kSymptomAnalyticsServiceDomainTrackingClearHistoryKey, const NSString *);
SOFT_LINK_CONSTANT_MAY_FAIL(SymptomPresentationLite, kSymptomAnalyticsServiceEndpoint, NSString *)
#endif

#else
void WebKit::NetworkSessionCocoa::removeNetworkWebsiteData(std::optional<WallTime>, std::optional<HashSet<WebCore::RegistrableDomain>>&&, CompletionHandler<void()>&& completionHandler) { completionHandler(); }
#endif

#import "DeviceManagementSoftLink.h"

using WebKit::NegotiatedLegacyTLS;
using WebKit::NetworkDataTaskCocoa;
using WebKit::NetworkSession;
using WebKit::NetworkSessionCocoa;
using WebKit::PrivateRelayed;
using WebKit::WebSocketTask;

WTF_MAKE_TZONE_ALLOCATED_IMPL(NetworkSessionCocoa);

namespace WebKit {

#if ASSERT_ENABLED
static bool sessionsCreated = false;
#endif

std::unique_ptr<NetworkSession> NetworkSessionCocoa::create(const NetworkSessionCreationParameters& parameters)
{
    return makeUnique<NetworkSessionCocoa>(parameters);
}

NetworkSessionCocoa::NetworkSessionCocoa(const NetworkSessionCreationParameters& parameters)
    : NetworkSession(parameters)
    , m_boundInterfaceIdentifier(parameters.boundInterfaceIdentifier)
    , m_sourceApplicationBundleIdentifier(parameters.sourceApplicationBundleIdentifier)
    , m_sourceApplicationSecondaryIdentifier(parameters.sourceApplicationSecondaryIdentifier)
    , m_proxyConfiguration(parameters.proxyConfiguration)
    , m_shouldLogCookieInformation(parameters.shouldLogCookieInformation)
    , m_fastServerTrustEvaluationEnabled(parameters.fastServerTrustEvaluationEnabled)
    , m_dataConnectionServiceType(parameters.dataConnectionServiceType)
    , m_preventsSystemHTTPProxyAuthentication(parameters.preventsSystemHTTPProxyAuthentication)
    , m_isLegacyTLSAllowed(parameters.isLegacyTLSAllowed)
{
    initializeState();

    ASSERT(hasProcessPrivilege(ProcessPrivilege::CanAccessRawCookies));

#if ASSERT_ENABLED
    sessionsCreated = true;
#endif

    if (!m_sessionID.isEphemeral())
        m_blobRegistry.setFileDirectory(FileSystem::createTemporaryDirectory(@"BlobRegistryFiles"));

    bool usesPersistentHSTSStorage = !!parameters.hstsStorageDirectory && !m_sessionID.isEphemeral();
    if (usesPersistentHSTSStorage)
        SandboxExtension::consumePermanently(parameters.hstsStorageDirectoryExtensionHandle);

#if HAVE(ALTERNATIVE_SERVICE)
    if (!parameters.alternativeServiceDirectory.isEmpty())
        SandboxExtension::consumePermanently(parameters.alternativeServiceDirectoryExtensionHandle);
#endif

    RetainPtr sourceApplicationAuditData = NetworkProcess::singleton().sourceApplicationAuditData();
    RetainPtr configuration = adoptNS(networkSessionCocoaMakeConfiguration(this, NetworkProcess::singleton().isParentProcessFullWebBrowserOrRunningTest(), usesPersistentHSTSStorage, parameters.hstsStorageDirectory.createNSString().get(), parameters.allowsHSTSWithUntrustedRootCertificate, parameters.allowsCellularAccess == AllowsCellularAccess::Yes, parameters.alternativeServiceDirectory.createNSString().get(), parameters.requiresSecureHTTPSProxyConnection, (__bridge NSDictionary *)parameters.proxyConfiguration.get(), parameters.httpProxy, parameters.httpsProxy, parameters.suppressesConnectionTerminationOnSystemChange, (__bridge NSData *)sourceApplicationAuditData.get(), m_sourceApplicationBundleIdentifier.createNSString().get(), m_sourceApplicationSecondaryIdentifier.createNSString().get(), m_dataConnectionServiceType.createNSString().get()));

#if HAVE(CFNETWORK_SEPARATE_CREDENTIAL_STORAGE)
    if (parameters.dataStoreIdentifier && !m_sessionID.isEphemeral())
        configuration.get().URLCredentialStorage = adoptNS([[NSURLCredentialStorage alloc] _initWithIdentifier:parameters.dataStoreIdentifier->toString().createNSString().get() private:NO]).get();
#endif

#if ENABLE(LEGACY_CUSTOM_PROTOCOL_MANAGER)
    protect(NetworkProcess::singleton().supplement<LegacyCustomProtocolManager>())->registerProtocolClass(configuration.get());
#endif

    CheckedPtr storageSession = NetworkProcess::singleton().storageSession(parameters.sessionID);
    RELEASE_ASSERT(storageSession);

    RetainPtr<NSHTTPCookieStorage> cookieStorage;
    if (RetainPtr storage = storageSession->cookieStorage()) {
        cookieStorage = adoptNS([[NSHTTPCookieStorage alloc] _initWithCFHTTPCookieStorage:storage.get()]);
        configuration.get().HTTPCookieStorage = cookieStorage.get();
    } else
        cookieStorage = storageSession->nsCookieStorage();

    cookieStorage.get()._overrideSessionCookieAcceptPolicy = YES;

    // Before the sessions exist, so that they get created with the proxies, rather than replaced.
    if (parameters.proxyConfigData)
        setProxyConfigData(*parameters.proxyConfigData);

    networkSessionCocoaInitializeDefaultSessionSet(this, configuration.get());

    m_deviceManagementRestrictionsEnabled = parameters.deviceManagementRestrictionsEnabled;
    m_allLoadsBlockedByDeviceManagementRestrictionsForTesting = parameters.allLoadsBlockedByDeviceManagementRestrictionsForTesting;

#if ENABLE(APP_BOUND_DOMAINS)
    if (RefPtr resourceLoadStatistics = m_resourceLoadStatistics; resourceLoadStatistics && !parameters.resourceLoadStatisticsParameters.appBoundDomains.isEmpty())
        resourceLoadStatistics->setAppBoundDomains(HashSet<WebCore::RegistrableDomain> { parameters.resourceLoadStatisticsParameters.appBoundDomains }, [] { });
#endif

#if ENABLE(MANAGED_DOMAINS)
    if (RefPtr resourceLoadStatistics = m_resourceLoadStatistics; resourceLoadStatistics && !parameters.resourceLoadStatisticsParameters.managedDomains.isEmpty())
        resourceLoadStatistics->setManagedDomains(HashSet<WebCore::RegistrableDomain> { parameters.resourceLoadStatisticsParameters.managedDomains }, [] { });
#endif
}

NetworkSessionCocoa::~NetworkSessionCocoa()
{
    destroyState(swiftKey());
    notifyAdAttributionKitOfSessionTermination();
}

void NetworkSessionCocoa::notifyAdAttributionKitOfSessionTermination()
{
    // FIXME: Ad attribution stuff should be pulled to a separate object that has the same lifetime as
    // NetworkSessionCocoa, perhaps owned by NetworkSessionCocoa. It is separate from the network responsibilities.
#if HAVE(AD_ATTRIBUTION_KIT_PRIVATE_BROWSING)
    if (m_donatedEphemeralImpressionSessionID) {
        // FIXME: Remove this respondsToSelector check in 2026 or so.
        if ([ASDInstallWebAttributionService.sharedInstance respondsToSelector:@selector(removeInstallWebAttributionParamsFromPrivateBrowsingSessionID:completionHandler:)])
            [ASDInstallWebAttributionService.sharedInstance removeInstallWebAttributionParamsFromPrivateBrowsingSessionID:m_donatedEphemeralImpressionSessionID->createNSUUID().get() completionHandler:^(NSError *) { }];
    }
#endif
}

HashSet<WebCore::SecurityOriginData> NetworkSessionCocoa::originsWithCredentials()
{
    HashSet<WebCore::SecurityOriginData> origins;
    origins.addAll(networkSessionCocoaOriginsWithCredentials(this));
    return origins;
}

DMFWebsitePolicyMonitor *NetworkSessionCocoa::deviceManagementPolicyMonitor()
{
#if HAVE(DEVICE_MANAGEMENT)
    ASSERT(m_deviceManagementRestrictionsEnabled);
    if (!m_deviceManagementPolicyMonitor)
        lazyInitialize(m_deviceManagementPolicyMonitor, adoptNS([allocDMFWebsitePolicyMonitorInstance() initWithPolicyChangeHandler:nil]));
    return m_deviceManagementPolicyMonitor.get();
#else
    RELEASE_ASSERT_NOT_REACHED();
    return nil;
#endif
}

bool NetworkSessionCocoa::allowsLegacyCookieAccessFromFileURL(const WebCore::ResourceRequest& request)
{
    if (linkedOnOrAfterSDKWithBehavior(SDKAlignedBehavior::ForbidCookieUseFromFileURLs))
        return false;
    return request.firstPartyForCookies().protocolIsFile();
}

void networkSessionCocoaSetAllowOnlyPartitionedCookies(NSMutableURLRequest *request, bool shouldAllowOnlyPartitioned)
{
#if ENABLE(OPT_IN_PARTITIONED_COOKIES) && defined(CFN_COOKIE_ACCEPTS_POLICY_PARTITION) && CFN_COOKIE_ACCEPTS_POLICY_PARTITION
    if ([request respondsToSelector:@selector(_setAllowOnlyPartitionedCookies:)])
        [request _setAllowOnlyPartitionedCookies:shouldAllowOnlyPartitioned];
#else
    UNUSED_PARAM(request);
    UNUSED_PARAM(shouldAllowOnlyPartitioned);
#endif
}

RefPtr<WebSocketTask> networkSessionCocoaMakeWebSocketTask(NetworkSocketChannel& channel, WebPageProxyIdentifier webPageProxyID, std::optional<WebCore::FrameIdentifier> frameID, std::optional<WebCore::PageIdentifier> pageID, const WebCore::ResourceRequest& request, const WebCore::ClientOrigin& clientOrigin, NSURLSessionWebSocketTask *task, WebCore::StoredCredentialsPolicy storedCredentialsPolicy, WebCore::IsInitiatedByWorker isInitiatedByWorker)
{
    return WebSocketTask::create(channel, webPageProxyID, frameID, pageID, request, clientOrigin, task, storedCredentialsPolicy, isInitiatedByWorker);
}

// FIXME: This and WKURLSessionTaskDelegate are kind of duplicate code. Remove this.
// NetworkSessionCocoa::dataTaskWithRequest and NetworkLoad's constructor are also kind of duplicate code.
// Make NetworkLoad's redirection and challenge handling code pass everything to the NetworkLoadClient
// and use NetworkLoad and a new NetworkLoadClient instead of BlobDataTaskClient and WKURLSessionTaskDelegate.
class NetworkSessionCocoa::BlobDataTaskClient final : public RefCounted<NetworkSessionCocoa::BlobDataTaskClient>, public NetworkDataTaskClient {
    WTF_MAKE_TZONE_ALLOCATED(NetworkSessionCocoa::BlobDataTaskClient);
public:
    void ref() const final { RefCounted::ref(); }
    void deref() const final { RefCounted::deref(); }

    static Ref<BlobDataTaskClient> create(WebCore::ResourceRequest&& request, const std::optional<WebCore::SecurityOriginData>& topOrigin, NetworkSessionCocoa& session, IPC::Connection* connection, DataTaskIdentifier identifier)
    {
        return adoptRef(*new BlobDataTaskClient(WTF::move(request), topOrigin, session, connection, identifier));
    }

    void cancel() { m_task->cancel(); }

private:
    BlobDataTaskClient(WebCore::ResourceRequest&& request, const std::optional<WebCore::SecurityOriginData>& topOrigin, NetworkSessionCocoa& session, IPC::Connection* connection, DataTaskIdentifier identifier)
        : m_task(NetworkDataTaskBlob::create(session, *this, request, session.blobRegistry().filesInBlob(request.url(), topOrigin), topOrigin ? topOrigin->securityOrigin().ptr() : nullptr))
        , m_connection(connection)
        , m_session(session)
        , m_identifier(identifier)
    {
        m_task->resume();
    }

    void willPerformHTTPRedirection(WebCore::ResourceResponse&&, WebCore::ResourceRequest&&, RedirectCompletionHandler&&) final { ASSERT_NOT_REACHED(); }
    void didReceiveChallenge(WebCore::AuthenticationChallenge&&, NegotiatedLegacyTLS, ChallengeCompletionHandler&&) final { ASSERT_NOT_REACHED(); }
    void didSendData(uint64_t totalBytesSent, uint64_t totalBytesExpectedToSend) final { ASSERT_NOT_REACHED(); }
    void wasBlocked() final { ASSERT_NOT_REACHED(); }
    void cannotShowURL() final { ASSERT_NOT_REACHED(); }
    void wasBlockedByRestrictions() final { ASSERT_NOT_REACHED(); }
    void wasBlockedByDisabledFTP() final { ASSERT_NOT_REACHED(); }

    void didReceiveResponse(WebCore::ResourceResponse&& response, NegotiatedLegacyTLS, PrivateRelayed, ResponseCompletionHandler&& completionHandler)
    {
        if (!m_connection)
            return completionHandler(WebCore::PolicyAction::Ignore);
        m_connection->sendWithAsyncReply(Messages::NetworkProcessProxy::DataTaskDidReceiveResponse(m_identifier, response), [completionHandler = WTF::move(completionHandler)] (bool allowed) mutable {
            completionHandler(allowed ? WebCore::PolicyAction::Use : WebCore::PolicyAction::Ignore);
        });
    }

    void didReceiveData(const WebCore::SharedBuffer& buffer)
    {
        if (!m_connection)
            return;
        buffer.forEachSegment([&](auto segment) {
            m_connection->send(Messages::NetworkProcessProxy::DataTaskDidReceiveData(m_identifier, segment), 0);
        });
    }

    void didCompleteWithError(const WebCore::ResourceError& error, const WebCore::NetworkLoadMetrics&)
    {
        if (!m_connection)
            return;
        m_connection->send(Messages::NetworkProcessProxy::DataTaskDidCompleteWithError(m_identifier, error), 0);
        if (CheckedPtr session = m_session.get())
            session->removeBlobDataTask(m_identifier);
    }

    const Ref<NetworkDataTask> m_task;
    const RefPtr<IPC::Connection> m_connection;
    WeakPtr<NetworkSessionCocoa> m_session;
    const DataTaskIdentifier m_identifier;
};

WTF_MAKE_TZONE_ALLOCATED_IMPL(NetworkSessionCocoa::BlobDataTaskClient);

void NetworkSessionCocoa::dataTaskWithRequest(WebPageProxyIdentifier pageID, WebCore::ResourceRequest&& request, const std::optional<WebCore::SecurityOriginData>& topOrigin, CompletionHandler<void(DataTaskIdentifier)>&& completionHandler)
{
    auto identifier = DataTaskIdentifier::generate();
    if (request.url().protocolIsBlob()) {
        m_blobDataTasksForAPI.add(identifier, BlobDataTaskClient::create(WTF::move(request), topOrigin, *this, protect(protect(NetworkProcess::singleton())->parentProcessConnection()).get(), identifier));
        return completionHandler(identifier);
    }

    RetainPtr nsRequest = request.nsURLRequest(WebCore::HTTPBodyUpdatePolicy::UpdateHTTPBody);
    if (![nsRequest URL]) {
        completionHandler(identifier);
        protect(protect(NetworkProcess::singleton())->parentProcessConnection())->send(Messages::NetworkProcessProxy::DataTaskDidCompleteWithError(identifier, cannotShowURLError(request)), 0);
        return;
    }

    // This does not call request.setAllowCookies(false) if RegistrableDomain(request.firstPartyForCookies()).isEmpty()
    // because calls to this don't come from the web content process, and it would break SPI behavior.
    WebCore::RegistrableDomain firstPartyDomain { request.firstPartyForCookies() };
    RetainPtr session = adoptNS(networkSessionCocoaURLSessionForTask(this, pageID, firstPartyDomain, firstPartyDomain.string(), WebCore::StoredCredentialsPolicy::Use, std::nullopt));
    RetainPtr task = [session dataTaskWithRequest:nsRequest.get()];
    RetainPtr delegate = adoptNS(makeURLSessionTaskDelegate(task.get(), identifier, this));
#if HAVE(NSURLSESSION_TASK_DELEGATE)
    task.get().delegate = static_cast<id<NSURLSessionTaskDelegate>>(delegate.get());
#endif
    auto addResult = m_dataTasksForAPI.add(identifier, task.get());
    RELEASE_ASSERT(addResult.isNewEntry);
    [task resume];
    completionHandler(identifier);
}

void NetworkSessionCocoa::cancelDataTask(DataTaskIdentifier identifier)
{
    if (auto dataTask = m_dataTasksForAPI.take(identifier))
        [dataTask cancel];
    else if (auto blobDataTask = m_blobDataTasksForAPI.take(identifier))
        blobDataTask->cancel();
    else
        ASSERT_NOT_REACHED();
}

void NetworkSessionCocoa::removeDataTask(DataTaskIdentifier identifier)
{
    m_dataTasksForAPI.remove(identifier);
}

// Stays C++: the blob client map's element type is incomplete to Swift, which cannot instantiate its remove.
void NetworkSessionCocoa::removeBlobDataTask(DataTaskIdentifier identifier)
{
    m_blobDataTasksForAPI.remove(identifier);
}

void NetworkSessionCocoa::addWebPageNetworkParameters(WebPageProxyIdentifier pageID, WebPageNetworkParameters&& parameters)
{
    if (addSessionSet(pageID, parameters.attributedBundleIdentifier()))
        m_attributedBundleIdentifierFromPageIdentifiers.add(pageID, parameters.attributedBundleIdentifier());
}

void NetworkSessionCocoa::removeWebPageNetworkParameters(WebPageProxyIdentifier pageID)
{
    removeSessionSet(pageID);
    m_attributedBundleIdentifierFromPageIdentifiers.remove(pageID);
}

void NetworkSessionCocoa::donateToSKAdNetwork(WebCore::PrivateClickMeasurement&& pcm)
{
#if HAVE(SKADNETWORK_v4)
    auto config = adoptNS([ASDInstallWebAttributionParamsConfig new]);
    config.get().appAdamId = @(*pcm.adamID());
    config.get().adNetworkRegistrableDomain = pcm.destinationSite().registrableDomain.string().createNSString().get();
    config.get().impressionId = pcm.ephemeralSourceNonce()->nonce.createNSString().get();
    config.get().sourceWebRegistrableDomain = pcm.sourceSite().registrableDomain.string().createNSString().get();
    config.get().version = @"4.0";
    config.get().attributionContext = AttributionTypeDefault;
#if HAVE(AD_ATTRIBUTION_KIT_PRIVATE_BROWSING)
    if (m_sessionID.isEphemeral()) {
        m_donatedEphemeralImpressionSessionID = WTF::UUID::createVersion4();

        // FIXME: Remove this respondsToSelector check in 2026 or so.
        if ([config respondsToSelector:@selector(privateBrowsingSessionId)])
            config.get().privateBrowsingSessionId = m_donatedEphemeralImpressionSessionID->createNSUUID().get();
    }
#endif // HAVE(AD_ATTRIBUTION_KIT_PRIVATE_BROWSING)
#if HAVE(ASD_INSTALL_WEB_ATTRIBUTION_SERVICE)
    [[ASDInstallWebAttributionService sharedInstance] addInstallWebAttributionParamsWithConfig:config.get() completionHandler:^(NSError *) { }];
#endif // HAVE(ASD_INSTALL_WEB_ATTRIBUTION_SERVICE)
#endif // HAVE(SKADNETWORK_v4)

    if (!m_privateClickMeasurementDebugModeEnabled)
        return;

    auto debugString = makeString("Submitting potential install attribution for AdamId: "_s,
        *pcm.adamID(),
        ", adNetworkRegistrableDomain: "_s,
        pcm.destinationSite().registrableDomain.string(),
        ", impressionId: "_s,
        pcm.ephemeralSourceNonce()->nonce,
        ", sourceWebRegistrableDomain: "_s,
        pcm.sourceSite().registrableDomain.string(),
        ", version: 3"_s);
    protect(NetworkProcess::singleton())->broadcastConsoleMessage(sessionID(), MessageSource::PrivateClickMeasurement, MessageLevel::Debug, debugString);
}

void NetworkSessionCocoa::setProxyConfigData(const Vector<std::pair<Vector<uint8_t>, std::optional<WTF::UUID>>>& proxyConfigurations)
{
    // Replacing the sessions drops all their pooled connections, so only do it when the proxies change.
    if (proxyConfigurations == m_proxyConfigData)
        return;
    m_proxyConfigData = proxyConfigurations;

    m_nwProxyConfigs.clear();

    for (auto& config : borrow(proxyConfigurations)) {
        uuid_t identifier;
        if (config.second)
            memcpySpan(asMutableByteSpan(identifier), config.second->span().first(sizeof(uuid_t)));
        else
            zeroBytes(identifier);

        m_nwProxyConfigs.append(adoptNS(nw_proxy_config_create_with_agent_data(borrow(config.first)->span().data(), config.first.size(), identifier)));
    }

    replaceSessionsWithUpdatedProxyConfigurations();
}

void NetworkSessionCocoa::applyProxyConfigurationToSessionConfiguration(NSURLSessionConfiguration *configuration)
{
    if (!m_nwProxyConfigs.isEmpty()) {
        RetainPtr nwProxyConfigurations = adoptNS([[NSMutableArray alloc] initWithCapacity:m_nwProxyConfigs.size()]);
        for (auto& proxyConfig : borrow(m_nwProxyConfigs))
            [nwProxyConfigurations addObject:proxyConfig.get()];

        configuration.proxyConfigurations = nwProxyConfigurations.get();
    } else
        configuration.proxyConfigurations = @[ ];
}

bool NetworkSessionCocoa::proxyConfigurationRequiresTCPProtocols() const
{
    if (m_nwProxyConfigs.isEmpty())
        return false;
    return std::ranges::all_of(m_nwProxyConfigs, [](auto& proxyConfig) {
        return networkSessionCocoaIsProxyTypeTCPOnly(proxyConfig.get());
    });
}

void NetworkSessionCocoa::applyProxyConfigurationToNWParametersForWebTransport(nw_parameters_t parameters)
{
    if (!m_nwProxyConfigs.isEmpty()) {
        for (auto& proxyConfig : borrow(m_nwProxyConfigs)) {
            if (!networkSessionCocoaIsProxyTypeTCPOnly(proxyConfig.get()))
                nw_parameters_add_custom_proxy_config(parameters, proxyConfig.get());
        }
    } else
        nw_parameters_clear_custom_proxy_configs(parameters);
}

#if USE(APPLE_INTERNAL_SDK)

#if ENABLE(APP_PRIVACY_REPORT) && HAVE(SYMPTOMS_FRAMEWORK)
static bool isActingOnBehalfOfAFullWebBrowser(String bundleID)
{
    return bundleID == "com.apple.webbookmarksd"_s;
}
#endif

void NetworkSessionCocoa::removeNetworkWebsiteData(std::optional<WallTime> modifiedSince, std::optional<HashSet<WebCore::RegistrableDomain>>&& domains, CompletionHandler<void()>&& completionHandler)
{
#if ENABLE(APP_PRIVACY_REPORT) && HAVE(SYMPTOMS_FRAMEWORK)
    // FIXME: Add automated test for this once rdar://81420753 is resolved.
    if (sessionID().isEphemeral()) {
        completionHandler();
        return;
    }

    auto bundleID = applicationBundleIdentifier();
    // FIXME: The following `isParentProcessAFullWebBrowser` check is inaccurate in Safari on macOS.
    if (!isParentProcessAFullWebBrowser(protect(NetworkProcess::singleton()).get()) && !isActingOnBehalfOfAFullWebBrowser(bundleID))
        return completionHandler();

    if (!SymptomAnalyticsLibrary()
        || !SymptomPresentationFeedLibrary()
        || !SymptomPresentationLiteLibrary()
        || !getAnalyticsWorkspaceClassSingleton()
        || !getUsageFeedClassSingleton()
        || !canLoadkSymptomAnalyticsServiceEndpoint()) {
        completionHandler();
        return;
    }

    RetainPtr<AnalyticsWorkspace> workspace = adoptNS([allocAnalyticsWorkspaceInstance() initWorkspaceWithService:getkSymptomAnalyticsServiceEndpointSingleton()]);
    RetainPtr<UsageFeed> usageFeed = adoptNS([allocUsageFeedInstance() initWithWorkspace:workspace.get()]);

    if (![usageFeed.get() respondsToSelector:@selector(performNetworkDomainsActionWithOptions:reply:)]
        || !canLoadkSymptomAnalyticsServiceDomainTrackingClearHistoryKey()
        || !canLoadkSymptomAnalyticsServiceDomainTrackingClearHistoryBundleIDs()
        || !canLoadkSymptomAnalyticsServiceDomainTrackingClearHistoryStartDate()
        || !canLoadkSymptomAnalyticsServiceDomainTrackingClearHistoryEndDate()) {
        completionHandler();
        return;
    }

    auto *startDate = [NSDate distantPast];
    if (modifiedSince) {
        NSTimeInterval timeInterval = modifiedSince.value().secondsSinceEpoch().seconds();
        startDate = [NSDate dateWithTimeIntervalSince1970:timeInterval];
    }

    auto contextArray = adoptNS([[NSMutableArray alloc] init]);
    if (domains) {
        contextArray = createNSArray(*domains, [&] (auto domain) {
            return domain.string().createNSString();
        });
    }

    if (isActingOnBehalfOfAFullWebBrowser(bundleID))
        bundleID = "com.apple.mobilesafari"_s;

    NSDictionary *options = @{
        (id)getkSymptomAnalyticsServiceDomainTrackingClearHistoryKeySingleton(): @{
            (id)getkSymptomAnalyticsServiceDomainTrackingClearHistoryBundleIDsSingleton(): @{
                bundleID.createNSString().get() : contextArray.get(),
            },
            (id)getkSymptomAnalyticsServiceDomainTrackingClearHistoryStartDateSingleton(): startDate,
            (id)getkSymptomAnalyticsServiceDomainTrackingClearHistoryEndDateSingleton(): [NSDate distantFuture]
        }
    };

    auto callOnMainRunLoop = [completionHandler = WTF::move(completionHandler)]() mutable {
        ensureOnMainRunLoop(WTF::move(completionHandler));
    };
    // -performNetworkDomainsActionWithOptions: does not always invoke the block passed to it, such as when it returns false.
    // The finalizer keeps the completion handler we were given from being dropped in that case.
    auto handler = CompletionHandlerWithFinalizer<void()>(WTF::move(callOnMainRunLoop), [](Function<void()>& completionHandler) {
        completionHandler();
    }, CompletionHandlerCallThread::AnyThread);

    bool result = [usageFeed performNetworkDomainsActionWithOptions:options reply:makeBlockPtr([handler = WTF::move(handler)](NSDictionary *reply, NSError *error) mutable {
        if (error)
            RELEASE_LOG_DEBUG(NetworkSession, "Error deleting network domain data %" PUBLIC_LOG_STRING, error.localizedDescription.UTF8String);

        handler();
    }).get()];

    if (!result)
        LOG(NetworkSession, "Error deleting network domain data: invalid parameter or failure to contact the service");
#else
    UNUSED_PARAM(modifiedSince);
    completionHandler();
#endif
}

#endif // USE(APPLE_INTERNAL_SDK)

} // namespace WebKit

// MARK: - The session delegate's task callbacks (WKNetworkSessionDelegate+Task.swift)

namespace WebKit {

bool isFailedUnreachablePrivacyStance(nw_connection_privacy_stance_t stance)
{
#if defined(NW_CONNECTION_HAS_PRIVACY_STANCE_FAILED_UNREACHABLE)
    return stance == nw_connection_privacy_stance_failed_unreachable;
#else
    UNUSED_PARAM(stance);
    return false;
#endif
}

#if HAVE(NETWORK_RESOLUTION_FAILURE_REPORT) && defined(NW_CONNECTION_HAS_FAILED_RESOLUTION_REPORT)

static NSString *description(nw_interface_type_t type)
{
    switch (type) {
    case nw_interface_type_other:
        return @"other";
    case nw_interface_type_wifi:
        return @"wifi";
    case nw_interface_type_cellular:
        return @"cellular";
    case nw_interface_type_wired:
        return @"wired";
    case nw_interface_type_loopback:
        return @"loopback";
    }
    return @"";
}

static NSString *description(nw_dns_failure_reason_t reason)
{
    switch (reason) {
    case nw_dns_failure_reason_unknown:
        return @"unknown";
    case nw_dns_failure_reason_blocked:
        return @"blocked";
    case nw_dns_failure_reason_censored:
        return @"censored";
    case nw_dns_failure_reason_filtered:
        return @"filtered";
    }
    return @"";
}

NSDictionary * _Nullable resolutionReportOfError(NSError *error)
{
    OSObjectPtr report = dynamicOSObjectCast<nw_resolution_report_t>(error.userInfo[@"_NSURLErrorNWResolutionReportKey"]);
    if (!report)
        return nil;

    RetainPtr interfaces = adoptNS([[NSMutableArray alloc] initWithCapacity:1]);
    if (!interfaces.get())
        return nil;

    // The path may be a Swift NWPath that is not an nw_path_t; the report is still useful without interfaces.
    if (OSObjectPtr path = dynamicOSObjectCast<nw_path_t>(error.userInfo[@"_NSURLErrorNWPathKey"])) {
        nw_path_enumerate_interfaces(path.get(), ^bool(nw_interface_t interface) {
            String name = String::fromUTF8(nw_interface_get_name(interface));
            [interfaces addObject:@{
                @"type" : description(nw_interface_get_type(interface)),
                @"name" : name.createNSString().get() ?: @"",
            }];
            return true;
        });
    }

    String provider = String::fromUTF8(nw_resolution_report_get_provider_name(report.get()));
    String extraText = String::fromUTF8(nw_resolution_report_get_extended_dns_error_extra_text(report.get()));
    return @{
        @"provider" : provider.createNSString().get() ?: @"",
        @"dnsFailureReason" : description(nw_resolution_report_get_dns_failure_reason(report.get())),
        @"extendedDNSErrorExtraText" : extraText.createNSString().get() ?: @"",
        @"interfaces" : interfaces.get(),
    };
}

#else

NSDictionary * _Nullable resolutionReportOfError(NSError *)
{
    return nil;
}

#endif // HAVE(NETWORK_RESOLUTION_FAILURE_REPORT) && defined(NW_CONNECTION_HAS_FAILED_RESOLUTION_REPORT)

void delegateDidReceiveData(NetworkDataTaskCocoa& task, NSObject *data)
{
    task.didReceiveData(WebCore::SharedBuffer::create(checked_objc_cast<NSData>(data)));
}

NSInputStream * _Nullable delegateHTTPBodyStream(NetworkDataTaskCocoa& task)
{
    RefPtr body = task.firstRequest().httpBody();
    if (!body)
        return nil;
    return WebCore::createHTTPBodyNSInputStream(body.releaseNonNull()).autorelease();
}

void delegateAdjustMIMEType(NetworkDataTaskCocoa& task, NSURLResponse *response, bool isNoSniff)
{
    bool isMainResourceLoad = task.firstRequest().requester() == WebCore::ResourceRequestRequester::Main;
    WebCore::adjustMIMETypeIfNecessary(response._CFURLResponse, isMainResourceLoad ? WebCore::IsMainResourceLoad::Yes : WebCore::IsMainResourceLoad::No, isNoSniff ? WebCore::IsNoSniffSet::Yes : WebCore::IsNoSniffSet::No);
}

// The Swift session configuration writes TLS 1.0 as the raw value 0x0301 (NetworkSessionCocoa+Configuration.swift), since .TLSv10 is deprecated.
ALLOW_DEPRECATED_DECLARATIONS_BEGIN
static_assert(tls_protocol_version_TLSv10 == 0x0301);
ALLOW_DEPRECATED_DECLARATIONS_END

void delegateNeedsCompressionDictionary(NetworkDataTaskCocoa& task, CFDataRef sha256, void (^completionHandler)(CFDataRef _Nullable))
{
    task.needsCompressionDictionary(span(bridge_cast(sha256)), [completionHandler = makeBlockPtr(completionHandler)](RefPtr<WebCore::SharedBuffer>&& buffer) {
        completionHandler(buffer ? bridge_cast(buffer->createNSData().get()) : nullptr);
    });
}

// The partitioned-cookie step, under CFN_COOKIE_ACCEPTS_POLICY_PARTITION and a test of the SPI's selector: the Swift redirect completion calls it after the HSTS update.
// FIXME: Move into WKNetworkSessionDelegate+Task.swift, which can test CFN_COOKIE_ACCEPTS_POLICY_PARTITION and sees the setter (CFNetworkSPI.h).
NSObject *requestAllowingOnlyPartitionedCookies(NSObject *request)
{
#if ENABLE(OPT_IN_PARTITIONED_COOKIES) && defined(CFN_COOKIE_ACCEPTS_POLICY_PARTITION) && CFN_COOKIE_ACCEPTS_POLICY_PARTITION
    RetainPtr<NSMutableURLRequest> mutableRequest = adoptNS([checked_objc_cast<NSURLRequest>(request) mutableCopy]);
    if ([mutableRequest respondsToSelector:@selector(_setAllowOnlyPartitionedCookies:)]) {
        [mutableRequest _setAllowOnlyPartitionedCookies:YES];
        return mutableRequest.autorelease();
    }
#endif
    return request;
}

void delegateWillPerformRedirection(NetworkDataTaskCocoa& task, NSHTTPURLResponse *response, NSObject *request, void (^completionHandler)(NSObject *, bool))
{
    WebCore::ResourceResponse resourceResponse(response);
    task.willPerformHTTPRedirection(WTF::move(resourceResponse), checked_objc_cast<NSURLRequest>(request), [completionHandler = makeBlockPtr(completionHandler), weakTask = ThreadSafeWeakPtr { task }](auto&& request) {
        RetainPtr nsRequest = request.nsURLRequest(WebCore::HTTPBodyUpdatePolicy::UpdateHTTPBody);
        bool allowOnlyPartitionedCookies = false;
#if ENABLE(OPT_IN_PARTITIONED_COOKIES)
        if (auto task = weakTask.get())
            allowOnlyPartitionedCookies = task->hasBeenSetToAllowOnlyPartitionedCookies();
#else
        UNUSED_PARAM(weakTask);
#endif
        completionHandler(nsRequest.get(), allowOnlyPartitionedCookies);
    });
}

void delegateWillPerformRedirection(WebSocketTask& task, NSHTTPURLResponse *response, NSObject *request, void (^completionHandler)(NSObject *))
{
    WebCore::ResourceResponse resourceResponse(response);
    task.willPerformHTTPRedirection(WTF::move(resourceResponse), checked_objc_cast<NSURLRequest>(request), [completionHandler = makeBlockPtr(completionHandler)](auto&& request) {
        RetainPtr nsRequest = request.nsURLRequest(WebCore::HTTPBodyUpdatePolicy::UpdateHTTPBody);
        completionHandler(nsRequest.get());
    });
}

void delegateWillPerformSchemeUpgrade(NetworkDataTaskCocoa& task, NSURLSessionTask *urlSessionTask, NSObject *object, void (^completionHandler)(NSObject *))
{
    NSURLRequest *request = checked_objc_cast<NSURLRequest>(object);
    RetainPtr redirectResponse = WebCore::synthesizeRedirectResponseIfNecessary(retainPtr([urlSessionTask currentRequest]).get(), request, nil);
    WebCore::ResourceResponse synthesizedResponse = redirectResponse.get();
    RetainPtr origin = [request valueForHTTPHeaderField:@"Origin"] ?: @"*";
    synthesizedResponse.setHTTPHeaderField(WebCore::HTTPHeaderName::AccessControlAllowOrigin, origin.get());
    task.willPerformHTTPRedirection(WTF::move(synthesizedResponse), request, [completionHandler = makeBlockPtr(completionHandler)](auto&& request) {
        RetainPtr nsRequest = request.nsURLRequest(WebCore::HTTPBodyUpdatePolicy::UpdateHTTPBody);
        completionHandler(nsRequest.get());
    });
}

void emitDataTaskReceivedBytesSignpost(NSObject *delegate, size_t length)
{
    WTFEmitSignpost(delegate, DataTask, "received %zu bytes", length);
}

void sendDataTaskChallengeToUIProcess(IPC::Connection& connection, DataTaskIdentifier identifier, NSURLAuthenticationChallenge *challenge, void (^completionHandler)(NSURLSessionAuthChallengeDisposition, NSURLCredential *))
{
    connection.sendWithAsyncReply(Messages::NetworkProcessProxy::DataTaskReceivedChallenge(identifier, challenge), [completionHandler = makeBlockPtr(completionHandler)](AuthenticationChallengeDisposition disposition, WebCore::Credential&& credential) {
        completionHandler(fromAuthenticationChallengeDisposition(disposition), RetainPtr { credential.nsCredential() }.get());
    });
}

} // namespace WebKit
