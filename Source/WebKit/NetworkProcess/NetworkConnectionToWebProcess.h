/*
 * Copyright (C) 2012-2026 Apple Inc. All rights reserved.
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

#include "Connection.h"
#include "DownloadID.h"
#include "NetworkActivityTracker.h"
#include "NetworkLoaderCompletionHandlers.h"
#include "NetworkMDNSRegister.h"
#include "NetworkRTCProvider.h"
#include "NetworkResourceLoadIdentifier.h"
#include "NetworkSchemeRegistry.h"
#include "NetworkStorageSession.h"
#include "PolicyDecision.h"
#include "ProcessCrossOriginIsolation.h"
#include "RemoteWorkerType.h"
#include "SandboxExtension.h"
#include "SharedPreferencesForWebProcess.h"
#include "StorageAccessPermissionChangeObserver.h"
#include "Untrusted.h"
#include "WebPageProxyIdentifier.h"
#include "WebPaymentCoordinatorProxy.h"
#include "WebResourceLoadObserver.h"
#include "WebSWServerToContextConnection.h"
#include <JavaScriptCore/ConsoleTypes.h>
#include <WebCore/DeferredFetchIdentifier.h>
#include <WebCore/ExceptionData.h>
#include <WebCore/FrameIdentifier.h>
#include <WebCore/IPAddressSpace.h>
#include <WebCore/LayoutMilestone.h>
#include <WebCore/LoadSchedulingMode.h>
#include <WebCore/MessagePortChannelProvider.h>
#include <WebCore/MessagePortIdentifier.h>
#include <WebCore/NetworkLoadInformation.h>
#include <WebCore/NonSerializedDataIdentifier.h>
#include <WebCore/PageIdentifier.h>
#include <WebCore/ProcessIdentifier.h>
#include <WebCore/PushSubscriptionData.h>
#include <WebCore/PushSubscriptionIdentifier.h>
#include <WebCore/RTCDataChannelIdentifier.h>
#include <WebCore/RegistrableDomain.h>
#include <WebCore/ResourceLoaderIdentifier.h>
#include <WebCore/SecurityOriginData.h>
#include <WebCore/WebSocketIdentifier.h>
#include <WebCore/WebTransportConnectionInfo.h>
#include <optional>
#include <wtf/CompletionHandler.h>
#include <wtf/HashCountedSet.h>
#include <wtf/OptionSet.h>
#include <wtf/RefCounted.h>
#include <wtf/SHA1.h>
#include <wtf/StringPrintStream.h>
#include <wtf/SwiftBridging.h>
#include <wtf/URLHash.h>

#if ENABLE(IPC_TESTING_API)
#include "IPCTester.h"
#endif

#if PLATFORM(COCOA)
#include "CocoaWindow.h"
#endif

#if ENABLE(WEB_AUTHN) && PLATFORM(COCOA)
#include <WebCore/UnvalidatedDigitalCredentialRequest.h>
#endif

namespace PAL {
class SessionID;
}

namespace WebCore {
class BlobDataFileReference;
class BlobPart;
class BlobRegistryImpl;
struct DigitalCredentialsRequestData;
struct DigitalCredentialsResponseData;
struct ExceptionData;
class MockContentFilterSettings;
class ResourceError;
class ResourceRequest;
class Site;
enum class AdvancedPrivacyProtections : uint16_t;
enum class CredentiallessSupport : bool;
enum class LoginStatusAuthenticationType : uint8_t;
enum class ShouldPartitionCookie : bool;
struct ClientOrigin;
struct Cookie;
struct CookieStoreGetOptions;
struct PolicyContainer;
struct SameSiteInfo;
struct WebTransportOptions;

enum class HTTPCookieAcceptPolicy : uint8_t;
enum class IncludeSecureCookies : bool;
enum class RequiresScriptTrackingPrivacy : bool;

enum class IsInitiatedByWorker : bool;
}

namespace IPC {
template<typename> class CxxDecodedArgument;
struct StreamServerConnectionHandle;
}

namespace WebKit {

class NetworkOriginAccessPatterns;
class NetworkLoad;
class NetworkSchemeRegistry;
class NetworkResourceLoader;
class NetworkSession;
class NetworkSocketChannel;
class NetworkTransportSession;
class ServiceWorkerFetchTask;
class WebResourceLoadStatisticsStore;
class WebSWServerConnection;
class WebSWServerToContextConnection;
class WebSharedWorkerServerConnection;
class WebSharedWorkerServerToContextConnection;

struct CoreIPCAuditToken;
struct MessageBatchIdentifierType;
struct NetworkProcessConnectionParameters;
struct NetworkResourceLoadParameters;
struct PreconnectRequest;
struct WebTransportSessionIdentifierType;

using WebTransportSessionIdentifier = AtomicObjectIdentifier<WebTransportSessionIdentifierType>;
using MessageBatchIdentifier = ObjectIdentifier<MessageBatchIdentifierType>;

enum class PrivateRelayed : bool;

namespace NetworkCache {
struct DataKey;
}

using NetworkTransactionInformationVector = Vector<WebCore::NetworkTransactionInformation>;
using RefNetworkLoad = Ref<NetworkLoad>;
using ResourceLoaderIdentifierVector = Vector<WebCore::ResourceLoaderIdentifier>;

// m_swiftStateToken names the connection's Swift state (NetworkConnectionToWebProcess.swift).
class SWIFT_PRIVATE_FILEID("WebKit/NetworkConnectionToWebProcess.swift") NetworkConnectionToWebProcess final
    : public RefCounted<NetworkConnectionToWebProcess>
#if ENABLE(APPLE_PAY_REMOTE_UI)
    , public WebPaymentCoordinatorProxy::Client
#endif
#if HAVE(COOKIE_CHANGE_LISTENER_API)
    , public WebCore::CookieChangeObserver
#endif
    , public WebCore::CookiesEnabledStateObserver
    , public StorageAccessPermissionChangeObserver
    , public IPC::Connection::Client {
    WTF_DEPRECATED_MAKE_FAST_ALLOCATED(NetworkConnectionToWebProcess);
    WTF_OVERRIDE_DELETE_FOR_CHECKED_PTR(NetworkConnectionToWebProcess);
public:
    // Public: the Swift implementations of the handlers with these replies name them, and Swift sees no private types there.
    using EmptyReply = WTF::MoveOnlyArgument<CompletionHandler<void()>>;
    using BoolReply = WTF::MoveOnlyArgument<CompletionHandler<void(bool)>>;
    using UInt32Reply = WTF::MoveOnlyArgument<CompletionHandler<void(uint32_t)>>;
    using RegistrableDomainsReply = WTF::MoveOnlyArgument<CompletionHandler<void(Vector<WebCore::RegistrableDomain>)>>;
    using OptionalWebPageProxyIdentifier = std::optional<WebPageProxyIdentifier>;
    // The UI process's reply to a local network access permission query, which Swift makes from a closure.
    using OptionalPermissionState = std::optional<WebCore::PermissionState>;
    using OptionalPermissionStateCompletionHandler = CompletionHandler<void(OptionalPermissionState)>;
    // The state an OptionalPermissionState holds, which Swift reads without CxxOptional (WebKitInternalCxx.h,
    // optionalScalarValue).
    static WebCore::PermissionState permissionStateValue(const OptionalPermissionState& state)
    {
        RELEASE_ASSERT(state);
        return *state;
    }
    using ImageForDecodingResult = std::expected<Ref<WebCore::FragmentedSharedBuffer>, WebCore::ResourceError>;
    using LoadImageForDecodingReply = WTF::MoveOnlyArgument<CompletionHandler<void(ImageForDecodingResult&&)>>;
    // Swift cannot name NetworkActivityTracker on Windows (a non-trivial class with a trivial ABI), so the Swift
    // implementations of the activity tracking members name its completion code through this alias.
    using NetworkActivityCompletionCode = NetworkActivityTracker::CompletionCode;

    USING_CAN_MAKE_WEAKPTR(MessageReceiver);
    USING_CAN_MAKE_CHECKEDPTR(IPC::Connection::Client);

    void setDidBeginCheckedPtrDeletion()
    {
#if ENABLE(APPLE_PAY_REMOTE_UI)
        WebPaymentCoordinatorProxy::Client::setDidBeginCheckedPtrDeletion();
#endif
        IPC::Connection::Client::setDidBeginCheckedPtrDeletion();
    }

    using RegistrableDomain = WebCore::RegistrableDomain;

    static Ref<NetworkConnectionToWebProcess> create(WebCore::ProcessIdentifier, PAL::SessionID, NetworkProcessConnectionParameters&&, IPC::Connection::Identifier&&);
    virtual ~NetworkConnectionToWebProcess();

    // Unsafe in Swift: an unbalanced deref() would destroy a connection others still use.
    SWIFT_UNSAFE void ref() const final { RefCounted::ref(); }
    SWIFT_UNSAFE void deref() const final { RefCounted::deref(); }

    // Public: Swift's validateCookieAccess (NetworkConnectionToWebProcess.swift) names them, and a private type in a
    // Swift signature crashes the compiler's module serialization.
    enum class CookieAccess : uint8_t { Disallow, Allow, Terminate };
    enum class AllowUnhostedURL : bool { No, Yes };

    std::optional<SharedPreferencesForWebProcess> sharedPreferencesForWebProcess() const { return m_sharedPreferencesForWebProcess; }
    const SharedPreferencesForWebProcess& sharedPreferencesForWebProcessValue() const LIFETIME_BOUND { return m_sharedPreferencesForWebProcess; }
    ProcessCrossOriginIsolation crossOriginIsolation() const { return m_crossOriginIsolation; }
    void updateSharedPreferencesForWebProcess(SharedPreferencesForWebProcess);

    // std::nullopt means the process may host documents from any site.
    void setHostedDomains(std::optional<HashSet<WebCore::RegistrableDomain>>&& domains) { m_hostedDomains = WTF::move(domains); }
    bool hostsDomain(const WebCore::RegistrableDomain&) const;
    bool mayHostAnyDomain() const { return !m_hostedDomains; }

    PAL::SessionID sessionID() const { return m_sessionID; }
    NetworkSession* networkSession();

    IPC::Connection& connection() LIFETIME_BOUND_EXCEPT_IN_SWIFT { return m_connection.get(); }

    bool usesSingleWebProcess() const { return m_sharedPreferencesForWebProcess.usesSingleWebProcess; }
    bool blobFileAccessEnforcementEnabled() const { return m_sharedPreferencesForWebProcess.blobFileAccessEnforcementEnabled; }
    bool compressionDictionaryEnabled();
    bool localNetworkAccessEnabled() const { return m_sharedPreferencesForWebProcess.localNetworkAccessEnabled; }
    NODELETE WebCore::CredentiallessSupport credentiallessSupport() const;

    struct LocalNetworkAccessFrameRecord {
        WebCore::IPAddressSpace addressSpace;
        WebCore::SecurityOriginData origin;
    };
    using OptionalLocalNetworkAccessFrameRecord = std::optional<LocalNetworkAccessFrameRecord>;
    OptionalLocalNetworkAccessFrameRecord localNetworkAccessFrameRecord(WebCore::FrameIdentifier, std::optional<WebCore::FrameIdentifier> parentFrameID) const;

    SWIFT_MAIN_ACTOR void didCleanupResourceLoader(NetworkResourceLoader&);
    SWIFT_MAIN_ACTOR void transferKeptAliveLoad(NetworkResourceLoader&);
    void setOnLineState(bool);

    bool captureExtraNetworkLoadMetricsEnabled() const { return m_captureExtraNetworkLoadMetricsEnabled; }

    RefPtr<WebCore::BlobDataFileReference> getBlobDataFileReferenceForPath(const String& path);

    // The load information of the loads whose extra metrics are captured is the connection's Swift state, until the
    // web process takes the metrics. A load without any gives empty values.
    void getNetworkLoadInformationResponse(WebCore::ResourceLoaderIdentifier identifier, CompletionHandler<void(const WebCore::ResourceResponse&)>&& completionHandler) { completionHandler(networkLoadInformationResponse(identifier)); }
    void getNetworkLoadIntermediateInformation(WebCore::ResourceLoaderIdentifier identifier, CompletionHandler<void(const Vector<WebCore::NetworkTransactionInformation>&)>&& completionHandler) { completionHandler(networkLoadIntermediateInformation(identifier)); }
    void takeNetworkLoadInformationMetrics(WebCore::ResourceLoaderIdentifier identifier, CompletionHandler<void(const WebCore::NetworkLoadMetrics&)>&& completionHandler) { completionHandler(takeNetworkLoadMetrics(identifier)); }
    SWIFT_MAIN_ACTOR void addNetworkLoadInformation(WebCore::ResourceLoaderIdentifier, WebCore::NetworkLoadInformation);
    SWIFT_MAIN_ACTOR void addNetworkLoadInformationMetrics(WebCore::ResourceLoaderIdentifier, WebCore::NetworkLoadMetrics);
    void removeNetworkLoadInformation(WebCore::ResourceLoaderIdentifier identifier) { takeNetworkLoadMetrics(identifier); }

    std::optional<NetworkActivityTracker> startTrackingResourceLoad(WebCore::PageIdentifier, WebCore::ResourceLoaderIdentifier resourceID, bool isTopResource);
    void stopTrackingResourceLoad(WebCore::ResourceLoaderIdentifier resourceID, NetworkActivityCompletionCode);

    Vector<Ref<WebCore::BlobDataFileReference>> resolveBlobReferences(NetworkResourceLoadParameters&);

    void removeSocketChannel(WebCore::WebSocketIdentifier);

    WebCore::ProcessIdentifier webProcessIdentifier() const { return m_webProcessIdentifier; }

    CompletionHandlerCallingScope retainBlobURLsWhileMessageIsInFlight(const Vector<URL>&);

    void terminateIdleServiceWorkers();
    void serviceWorkerServerToContextConnectionNoLongerNeeded();
    void terminateSWContextConnectionDueToUnresponsiveness();
    WebSWServerConnection* swConnection();
    RefPtr<ServiceWorkerFetchTask> createFetchTask(NetworkResourceLoader&, const WebCore::ResourceRequest&);
    void sharedWorkerServerToContextConnectionIsNoLongerNeeded();

    WebSharedWorkerServerConnection* sharedWorkerConnection();

    NetworkSchemeRegistry& schemeRegistry() LIFETIME_BOUND { return m_schemeRegistry.get(); }

    // Swift sees CookiesEnabledStateObserver as a value type, so it cannot pass the connection as one.
    void observeCookiesEnabledState(NetworkStorageSession& session) { session.addCookiesEnabledStateObserver(*this); }

    void cookieAcceptPolicyChanged(WebCore::HTTPCookieAcceptPolicy);

    void broadcastConsoleMessage(JSC::MessageSource, JSC::MessageLevel, const String& message);
    // The connection's live loaders are its Swift state, by their identifiers.
    SWIFT_MAIN_ACTOR RefPtr<NetworkResourceLoader> takeNetworkResourceLoader(WebCore::ResourceLoaderIdentifier);
    SWIFT_MAIN_ACTOR void adoptNetworkResourceLoader(WebCore::ResourceLoaderIdentifier, NetworkResourceLoader&);

    NetworkOriginAccessPatterns& originAccessPatterns() LIFETIME_BOUND { return m_originAccessPatterns.get(); }

#if ENABLE(CONTENT_FILTERING)
    void installMockContentFilter(WebCore::MockContentFilterSettings&&);
#endif

    SWIFT_MAIN_ACTOR void useRedirectionForCurrentNavigation(WebCore::ResourceLoaderIdentifier, WebCore::ResourceResponse);

#if ENABLE(WEB_RTC)
    NetworkMDNSRegister& mdnsRegister() LIFETIME_BOUND { return m_mdnsRegister; }
#if PLATFORM(COCOA)
    bool webRTCInterfaceMonitoringViaNWEnabled() const { return m_sharedPreferencesForWebProcess.webRTCInterfaceMonitoringViaNWEnabled; }
#endif
#endif

    WebSWServerToContextConnection* swContextConnection() LIFETIME_BOUND_EXCEPT_IN_SWIFT { return m_swContextConnection.get(); }
    SWIFT_MAIN_ACTOR void clearFrameLoadRecordsForStorageAccess(WebCore::FrameIdentifier);
    void allowAccessToFile(String path);
    void loadCancelledDownloadRedirectRequestInFrame(const WebCore::ResourceRequest&, const WebCore::FrameIdentifier&, const WebCore::PageIdentifier&);

    NODELETE bool isAlwaysOnLoggingAllowed() const;

    NODELETE std::optional<NetworkActivityTracker::CompletionCode> lastRootActivityCompletionCodeForTesting(WebCore::PageIdentifier) const;

    // Called by NetworkSession when it hands a parked loader to this connection, the claimant its destination names.
    void completeQueuedExistingLoaderResume(NetworkResourceLoader&, const NetworkResourceLoadParameters&);
    void terminateForInvalidLoaderResumeClaim();
    // The connection's Swift state, and for the session's parked loaders, the connection that claimed one.
    uint64_t swiftStateToken() const { return m_swiftStateToken; }
#if ENABLE(WEB_AUTHN) && PLATFORM(COCOA)
    void presentDigitalCredentialRequest(WebPageProxyIdentifier, WebCore::DigitalCredentialsRequestData&&, Vector<WebCore::UnvalidatedDigitalCredentialRequest>&&, CompletionHandler<void(std::expected<WebCore::DigitalCredentialsResponseData, WebCore::ExceptionData>&&)>&&);
#endif
    // The session's statistics store, for the Swift message handlers; null without a session or a store.
    SWIFT_MAIN_ACTOR WebResourceLoadStatisticsStore* WTF_NULLABLE resourceLoadStatisticsForSwift();
    // The storage session's answer, for the Swift message handlers; false without a session.
    // It completes the Swift reply waiting under `replyIdentifier` (WebResourceLoadStatisticsStore::completeStatisticsBoolReplyForSwift).
    // Swift cannot pass this connection as its StorageAccessPermissionChangeObserver base.
    SWIFT_MAIN_ACTOR void startListeningForStorageAccessPermissionChanges(WebResourceLoadStatisticsStore&, WebCore::RegistrableDomain&& topFrameDomain, WebCore::RegistrableDomain&& subFrameDomain);
    SWIFT_MAIN_ACTOR void stopListeningForStorageAccessPermissionChanges(WebResourceLoadStatisticsStore&, WebCore::RegistrableDomain&& topFrameDomain, WebCore::RegistrableDomain&& subFrameDomain);
    SWIFT_MAIN_ACTOR bool isLoginStatusAPIRequiresWebAuthnEnabled() const { return m_sharedPreferencesForWebProcess.loginStatusAPIRequiresWebAuthnEnabled; }
    // WebCore::LoginStatus::TimeToLiveAuthentication, which Swift cannot import (NetworkConnectionToWebProcess.swift).
    static Seconds loginStatusTimeToLiveAuthentication();
    // WebCore::LoginStatusAuthenticationType::Unmanaged, for Swift callers, where the name Unmanaged reads as Swift's
    // manually reference-counted pointer type.
    static WebCore::LoginStatusAuthenticationType unmanagedLoginStatusAuthenticationType();

private:
    NetworkConnectionToWebProcess(WebCore::ProcessIdentifier, PAL::SessionID, NetworkProcessConnectionParameters&&, IPC::Connection::Identifier&&);

    void didFinishPreconnection(WebCore::ResourceLoaderIdentifier preconnectionIdentifier, const WebCore::ResourceError&);
    SWIFT_MAIN_ACTOR NODELETE NetworkStorageSession* storageSession();
    // FIXME: (rdar://130765784) Swift takes a foreign reference's address only through unsafeBitCast, which is not
    // memory safe, so it logs it as "%p" through this.
    String logIdentifier() const { return WTF::toString(RawPointer(this)); }

    // IPC::Connection::Client
    void didReceiveMessage(IPC::Connection&, IPC::Decoder&) override;
    void didReceiveSyncMessage(IPC::Connection&, IPC::Decoder&, UniqueRef<IPC::Encoder>&) override;
    void didClose(IPC::Connection&) override;
    // didClose's body (NetworkConnectionToWebProcess.swift). The override stays here: on Windows, Swift cannot
    // implement a virtual of a base other than the first.
    SWIFT_MAIN_ACTOR void didCloseConnection(IPC::Connection&);
    void closeInNetworkSession(NetworkSession&, IPC::Connection&);
    void didReceiveInvalidMessage(IPC::Connection&, IPC::MessageName, const Vector<uint32_t>& indicesOfObjectsFailingDecoding) override;

    // Message handlers.
    SWIFT_MAIN_ACTOR bool dispatchMessage(IPC::Connection&, IPC::Decoder&);
    bool dispatchSyncMessage(IPC::Connection&, IPC::Decoder&, UniqueRef<IPC::Encoder>&);
    // For dispatchMessage (NetworkConnectionToWebProcess.swift): the children whose lookup and dispatch stay in C++,
    // and the receivers that some platforms only have. dispatchToOtherReceiver returns whether it
    // knows the receiver.
    void dispatchToSocketChannel(IPC::Connection&, IPC::Decoder&);
    void dispatchToTransportSession(IPC::Connection&, IPC::Decoder&);
    bool dispatchToOtherReceiver(IPC::Connection&, IPC::Decoder&);
    SWIFT_MAIN_ACTOR void scheduleResourceLoad(NetworkResourceLoadParametersArgument, uint64_t existingLoaderToResume);
    // For the Swift dispatch of the loader messages (NetworkConnectionToWebProcess.swift): the loader to resume by its
    // raw value, which Swift's identifier has checked, and 0 for none.
    void scheduleResourceLoad(IPC::CxxDecodedArgument<NetworkResourceLoadParameters>&, uint64_t existingLoaderToResume);
    // The live loader this connection has with the identifier, or null.
    SWIFT_MAIN_ACTOR RefPtr<NetworkResourceLoader> networkResourceLoader(WebCore::ResourceLoaderIdentifier) const;
    SWIFT_MAIN_ACTOR void abortAllNetworkResourceLoaders();
    static bool originalRequestHasUpload(NetworkResourceLoader&);
    SWIFT_MAIN_ACTOR WebCore::ResourceResponse networkLoadInformationResponse(WebCore::ResourceLoaderIdentifier) const;
    SWIFT_MAIN_ACTOR NetworkTransactionInformationVector networkLoadIntermediateInformation(WebCore::ResourceLoaderIdentifier) const;
    SWIFT_MAIN_ACTOR WebCore::NetworkLoadMetrics takeNetworkLoadMetrics(WebCore::ResourceLoaderIdentifier);
    // Implemented in Swift: the connection's Swift state, made for the connection and destroyed with it.
    SWIFT_MAIN_ACTOR uint64_t createSwiftState();
    SWIFT_MAIN_ACTOR static void destroySwiftState(uint64_t token);
    SWIFT_MAIN_ACTOR void performSynchronousLoad(NetworkResourceLoadParametersArgument, SynchronousLoadReplyArgument);
    void testProcessIncomingSyncMessagesWhenWaitingForSyncReply(WebPageProxyIdentifier, BoolReply);
    void reserveDeferredFetchQuota(WebPageProxyIdentifier, WebCore::FrameIdentifier controlFrameIdentifier, IPC::Untrusted<WebCore::SecurityOriginData>&& reportingOrigin, uint64_t maximumQuota, bool isTopLevelControlFrame, uint64_t requestedBytes, CompletionHandler<void(std::optional<WebCore::DeferredFetchIdentifier>, uint64_t availableBytes)>&&);
    SWIFT_MAIN_ACTOR void releaseDeferredFetchQuota(WebCore::DeferredFetchIdentifier);
    void addDeferredFetch(WebCore::DeferredFetchIdentifier, NetworkResourceLoadParameters&&);
    void sendDeferredFetch(WebCore::DeferredFetchIdentifier);
    void removeDeferredFetch(WebCore::DeferredFetchIdentifier);
    void sendAllDeferredFetches();
    SWIFT_MAIN_ACTOR void prefetchDNS(String hostname);
    SWIFT_MAIN_ACTOR void addLoadWaitingForServiceWorkerImport(WebCore::ResourceLoaderIdentifier);
    SWIFT_MAIN_ACTOR bool removeLoadWaitingForServiceWorkerImport(WebCore::ResourceLoaderIdentifier);
    void sendH2Ping(URL&&, WebPageProxyIdentifier, WebCore::PageIdentifier, WebCore::FrameIdentifier, std::optional<NavigatingToAppBoundDomain>, OptionSet<WebCore::AdvancedPrivacyProtections>, CompletionHandler<void(std::expected<WTF::Seconds, WebCore::ResourceError>&&)>&&);
    void preconnectTo(PreconnectRequest&&);
#if ENABLE(IPC_TESTING_API)
    void takeInvalidMessageStringForTesting(CompletionHandler<void(String&&)>&&);
    void addSyntheticParkedLoaderForTesting(NetworkResourceLoadIdentifier, WebCore::ProcessIdentifier destination, CompletionHandler<void(bool)>&&);
    void removeSyntheticParkedLoaderForTesting(NetworkResourceLoadIdentifier, CompletionHandler<void()>&&);
#endif

    void pageLoadCompleted(WebCore::PageIdentifier);
    void browsingContextRemoved(WebPageProxyIdentifier, WebCore::PageIdentifier, WebCore::FrameIdentifier);
    void crossOriginRedirectReceived(WebCore::ResourceLoaderIdentifier, const URL& redirectURL);
    void startDownload(DownloadID, const WebCore::ResourceRequest&, IPC::Untrusted<std::optional<WebCore::SecurityOriginData>>&& topOrigin, std::optional<NavigatingToAppBoundDomain>, OptionSet<WebCore::AdvancedPrivacyProtections>, const String& suggestedName = { }, WebCore::FromDownloadAttribute = WebCore::FromDownloadAttribute::No, std::optional<WebCore::FrameIdentifier> = std::nullopt, std::optional<WebCore::PageIdentifier> = std::nullopt);
    void convertMainResourceLoadToDownload(std::optional<WebCore::ResourceLoaderIdentifier> mainResourceLoadIdentifier, DownloadID, const WebCore::ResourceRequest&, IPC::Untrusted<std::optional<WebCore::SecurityOriginData>>&& topOrigin, const WebCore::ResourceResponse&, std::optional<NavigatingToAppBoundDomain>);

    SWIFT_MAIN_ACTOR bool consumeDownloadAuthorization(DownloadID);

    void registerURLSchemesAsCORSEnabled(Vector<String>&& schemes);

    // claimsSameSite is the message's SameSiteInfo::isSameSite, false for a message without one.
    CookieAccess validateCookieAccess(IPC::MessageName, URL firstParty, URL, bool claimsSameSite, std::optional<WebPageProxyIdentifier>, AllowUnhostedURL = AllowUnhostedURL::No);
    // Whether a message's claim that its cookie access is same-site holds (validateCookieAccess). Always true outside COCOA and SOUP.
    static bool shouldTreatAsSameSite(const URL& firstParty, const URL&);

    void cookiesForDOM(const URL& firstParty, const WebCore::SameSiteInfo&, const URL&, WebCore::FrameIdentifier, WebCore::IncludeSecureCookies, WebPageProxyIdentifier, CompletionHandler<void(String cookieString, bool secureCookiesAccessed)>&&);
    void setCookiesFromDOM(const URL& firstParty, const WebCore::SameSiteInfo&, const URL&, WebCore::FrameIdentifier, const String& cookieString, WebCore::RequiresScriptTrackingPrivacy, WebPageProxyIdentifier);
    void cookieRequestHeaderFieldValueDigest(const URL& firstParty, const WebCore::SameSiteInfo&, const URL&, WebCore::IncludeSecureCookies, CompletionHandler<void(std::optional<SHA1::Digest> digest)>&&);
    void getRawCookies(const URL& firstParty, const WebCore::SameSiteInfo&, const URL&, std::optional<WebCore::FrameIdentifier>, std::optional<WebPageProxyIdentifier>, CompletionHandler<void(Vector<WebCore::Cookie>&&)>&&);
    void setRawCookie(const URL& firstParty, const URL&, const WebCore::Cookie&, WebCore::ShouldPartitionCookie);
    void deleteCookie(const URL& firstParty, const URL&, const String& cookieName, CompletionHandler<void()>&&);
    SWIFT_MAIN_ACTOR void cookiesEnabledSync(URL firstParty, URL, std::optional<WebCore::FrameIdentifier>, WebPageProxyIdentifier, BoolReply);
    SWIFT_MAIN_ACTOR void cookiesEnabled(URL firstParty, URL, std::optional<WebCore::FrameIdentifier>, WebPageProxyIdentifier, BoolReply);

    void cookiesForDOMAsync(const URL&, const WebCore::SameSiteInfo&, const URL&, std::optional<WebCore::FrameIdentifier>, WebCore::IncludeSecureCookies, WebCore::CookieStoreGetOptions&&, std::optional<WebPageProxyIdentifier>, CompletionHandler<void(std::optional<Vector<WebCore::Cookie>>&&)>&&);
    void setCookieFromDOMAsync(const URL&, const WebCore::SameSiteInfo&, const URL&, std::optional<WebCore::FrameIdentifier>, WebCore::Cookie&&, WebCore::RequiresScriptTrackingPrivacy, std::optional<WebPageProxyIdentifier>, CompletionHandler<void(bool)>&&);

    void registerInternalFileBlobURL(const URL&, const String& path, const String& replacementPath, SandboxExtension::Handle&&, const String& contentType);
    void registerInternalBlobURL(const URL&, Vector<WebCore::BlobPart>&&, const String& contentType);
    void registerBlobURL(const URL&, const URL& srcURL, WebCore::PolicyContainer&&, IPC::Untrusted<std::optional<WebCore::SecurityOriginData>>&& topOrigin);
    void registerInternalBlobURLOptionallyFileBacked(URL&&, URL&& srcURL, const String& fileBackedPath, String&& contentType);
    void registerInternalBlobURLForSlice(const URL&, const URL& srcURL, int64_t start, int64_t end, const String& contentType);
    void blobType(const URL&, CompletionHandler<void(String)>&&);
    void blobSize(const URL&, CompletionHandler<void(uint64_t)>&&);
    void unregisterBlobURL(const URL&, IPC::Untrusted<std::optional<WebCore::SecurityOriginData>>&& topOrigin);
    void writeBlobsToTemporaryFilesForIndexedDB(const Vector<String>& blobURLs, CompletionHandler<void(Vector<String>&&)>&&);
    SWIFT_MAIN_ACTOR void registerBlobPathForTesting(String path, EmptyReply);
    void generalStoragePathForTesting(CompletionHandler<void(String&&)>&&);
    bool isFilePathAllowed(String path);

    void registerBlobURLHandle(const URL&, IPC::Untrusted<std::optional<WebCore::SecurityOriginData>>&& topOrigin);
    void unregisterBlobURLHandle(const URL&, IPC::Untrusted<std::optional<WebCore::SecurityOriginData>>&& topOrigin);
    bool ownsBlobURL(URL) const;

    SWIFT_MAIN_ACTOR void setCaptureExtraNetworkLoadMetricsEnabled(bool);

    void createSocketChannel(const WebCore::ResourceRequest&, const String& protocol, WebCore::WebSocketIdentifier, WebPageProxyIdentifier, std::optional<WebCore::FrameIdentifier>, std::optional<WebCore::PageIdentifier>, IPC::Untrusted<WebCore::ClientOrigin>&&, bool hadMainFrameMainResourcePrivateRelayed, bool allowPrivacyProxy, OptionSet<WebCore::AdvancedPrivacyProtections>, WebCore::StoredCredentialsPolicy, WebCore::IsInitiatedByWorker);
    void countWebSocketChannelsForTesting(UInt32Reply);

    void establishSharedWorkerServerConnection();
    void unregisterSharedWorkerConnection();

    void establishSWServerConnection();
    // The constructor's last statements, after the connection opens (NetworkConnectionToWebProcess.swift).
    void establishWorkerServerConnections();
    void closeSWContextConnection();
    void unregisterSWConnection();
    void pingPongForServiceWorkers(CompletionHandler<void(bool)>&& callback) { callback(true); }

    void establishSharedWorkerContextConnection(WebPageProxyIdentifier, IPC::Untrusted<WebCore::Site>&&, WebCore::CrossOriginEmbedderPolicyValue, CompletionHandler<void()>&&);
    void closeSharedWorkerContextConnection();

    void createRTCProvider(CompletionHandler<void()>&&);
#if ENABLE(WEB_RTC)
    void connectToRTCDataChannelRemoteSource(WebCore::RTCDataChannelIdentifier source, WebCore::RTCDataChannelIdentifier handler, CompletionHandler<void(std::optional<bool>)>&&);
#endif

    void createNewMessagePortChannel(const WebCore::MessagePortIdentifier& port1, const WebCore::MessagePortIdentifier& port2);
    void entangleLocalPortInThisProcessToRemote(const WebCore::MessagePortIdentifier& local, const WebCore::MessagePortIdentifier& remote);
    void messagePortDisentangled(const WebCore::MessagePortIdentifier&);
    void messagePortClosed(const WebCore::MessagePortIdentifier&);
    void takeAllMessagesForPort(const WebCore::MessagePortIdentifier&, CompletionHandler<void(Vector<WebCore::MessageWithMessagePorts>&&, std::optional<MessageBatchIdentifier>)>&&);
    void postMessageToRemote(WebCore::MessageWithMessagePorts&&, const WebCore::MessagePortIdentifier&, Vector<URL>&& blobURLs);
    void didDeliverMessagePortMessages(MessageBatchIdentifier);
    void flushNetworkProcessIPC(EmptyReply);

    void closeAllEntangledMessagePorts();

#if PLATFORM(MAC)
    void updateActivePages(String&& name, const Vector<String>& activePagesOrigins, CoreIPCAuditToken&&);
    void getProcessDisplayName(CoreIPCAuditToken&&, CompletionHandler<void(const String&)>&&);
#if ENABLE(LAUNCHSERVICES_SANDBOX_EXTENSION_BLOCKING)
    void checkInWebProcess(const CoreIPCAuditToken&);
#endif
#endif

#if USE(LIBWEBRTC)
    NetworkRTCProvider& rtcProvider() LIFETIME_BOUND;
#endif
#if ENABLE(WEB_RTC)
    void registerToRTCDataChannelProxy();
    void unregisterToRTCDataChannelProxy();
#endif
        
    bool allowTestOnlyIPC() const { return m_sharedPreferencesForWebProcess.allowTestOnlyIPC; }
#if ENABLE(WEB_PUSH_NOTIFICATIONS)
    bool builtInNotificationsEnabled() const { return m_sharedPreferencesForWebProcess.builtInNotificationsEnabled; }
#endif

    SWIFT_MAIN_ACTOR void clearPageSpecificData(WebCore::PageIdentifier);

    SWIFT_MAIN_ACTOR void removeStorageAccessForFrame(WebCore::FrameIdentifier, WebPageProxyIdentifier);

    void storageAccessQuirkForTopFrameDomain(URL topFrameURL, RegistrableDomainsReply);

    void dropNonSerializableInProcessCache(WebCore::ProcessIdentifier, WebCore::NonSerializedDataIdentifier);
    void addOriginAccessAllowListEntry(String sourceOrigin, String destinationProtocol, String destinationHost, bool allowDestinationSubdomains);
    void removeOriginAccessAllowListEntry(String sourceOrigin, String destinationProtocol, String destinationHost, bool allowDestinationSubdomains);
    void resetOriginAccessAllowLists();

    MessageBatchIdentifier nextMessageBatchIdentifier(CompletionHandler<void()>&&);

    void domCookiesForHost(const URL& host, CompletionHandler<void(std::optional<Vector<WebCore::Cookie>>&&)>&&);

#if HAVE(COOKIE_CHANGE_LISTENER_API)
    void subscribeToCookieChangeNotifications(const URL&, const URL& firstParty, WebCore::FrameIdentifier, WebPageProxyIdentifier, CompletionHandler<void(bool)>&&);
    void unsubscribeFromCookieChangeNotifications(const String& host);

    // WebCore::CookieChangeObserver.
    void cookiesAdded(const String& host, const Vector<WebCore::Cookie>&) final;
    void cookiesDeleted(const String& host, const Vector<WebCore::Cookie>&) final;
    void allCookiesDeleted() final;
#endif

    void storageAccessPermissionChanged(const WebCore::RegistrableDomain& topFrameDomain, const WebCore::RegistrableDomain& subFrameDomain) final;

    // WebCore::CookiesEnabledStateObserver
    void cookieEnabledStateMayHaveChanged() final;

#if ENABLE(DECLARATIVE_WEB_PUSH)
    void navigatorSubscribeToPushService(URL&& scopeURL, Vector<uint8_t>&& applicationServerKey, CompletionHandler<void(std::expected<WebCore::PushSubscriptionData, WebCore::ExceptionData>&&)>&&);
    void navigatorUnsubscribeFromPushService(URL&& scopeURL, const WebCore::PushSubscriptionIdentifier&, CompletionHandler<void(std::expected<bool, WebCore::ExceptionData>&&)>&&);
    void navigatorGetPushSubscription(URL&& scopeURL, CompletionHandler<void(std::expected<std::optional<WebCore::PushSubscriptionData>, WebCore::ExceptionData>&&)>&&);
    void navigatorGetPushPermissionState(URL&& scopeURL, CompletionHandler<void(std::expected<uint8_t, WebCore::ExceptionData>&&)>&&);
#endif

    void initializeWebTransportSession(WebTransportSessionIdentifier, URL&&, WebCore::WebTransportOptions&&, Vector<KeyValuePair<String, String>>&&, WebPageProxyIdentifier&&, IPC::Untrusted<WebCore::ClientOrigin>&&, CompletionHandler<void(std::optional<WebCore::WebTransportConnectionInfo>&&)>&&);
    void destroyWebTransportSession(WebTransportSessionIdentifier);

    struct ResourceNetworkActivityTracker {
        ResourceNetworkActivityTracker(const ResourceNetworkActivityTracker&) = default;
        ResourceNetworkActivityTracker(ResourceNetworkActivityTracker&&) = default;
        ResourceNetworkActivityTracker(WebCore::PageIdentifier pageID)
            : pageID { pageID }
            , isRootActivity { true }
            , networkActivity { NetworkActivityTracker::Label::LoadPage }
        {
        }

        ResourceNetworkActivityTracker(WebCore::PageIdentifier pageID, WebCore::ResourceLoaderIdentifier resourceID)
            : pageID { pageID }
            , resourceID { resourceID }
            , networkActivity { NetworkActivityTracker::Label::LoadResource }
        {
        }

        WebCore::PageIdentifier pageID;
        Markable<WebCore::ResourceLoaderIdentifier> resourceID;
        bool isRootActivity { false };
        bool isTopResource { false };
        NetworkActivityTracker networkActivity;
    };

    void stopAllNetworkActivityTracking();
    void stopAllNetworkActivityTrackingForPage(WebCore::PageIdentifier, NetworkActivityCompletionCode rootCompletionCode = NetworkActivityCompletionCode::Cancel);
    size_t findRootNetworkActivity(WebCore::PageIdentifier);
    size_t findNetworkActivityTracker(WebCore::ResourceLoaderIdentifier resourceID);

    void hasUploadStateChanged(bool);

    SWIFT_MAIN_ACTOR void loadImageForDecoding(WebCore::ResourceRequest, WebPageProxyIdentifier, uint64_t, LoadImageForDecodingReply);

    SWIFT_MAIN_ACTOR void setResourceLoadSchedulingMode(WebCore::PageIdentifier, WebCore::LoadSchedulingMode);
    SWIFT_MAIN_ACTOR void prioritizeResourceLoads(ResourceLoaderIdentifierVector);

#if ENABLE(APPLE_PAY_REMOTE_UI)
    WebPaymentCoordinatorProxy& paymentCoordinator() LIFETIME_BOUND;

    // WebPaymentCoordinatorProxy::Client
    IPC::Connection* paymentCoordinatorConnection(const WebPaymentCoordinatorProxy&) final;
    UIViewController *paymentCoordinatorPresentingViewController(const WebPaymentCoordinatorProxy&) final;
#if ENABLE(APPLE_PAY_REMOTE_UI_USES_SCENE)
    void getWindowSceneAndBundleIdentifierForPaymentPresentation(WebPageProxyIdentifier, CompletionHandler<void(const String&, const String&)>&&) final;
    void notifyWillPresentPaymentUI(WebPageProxyIdentifier) final;
#endif
    const String& paymentCoordinatorBoundInterfaceIdentifier(const WebPaymentCoordinatorProxy&) final;
    const String& paymentCoordinatorCTDataConnectionServiceType(const WebPaymentCoordinatorProxy&) final;
    const String& paymentCoordinatorSourceApplicationBundleIdentifier(const WebPaymentCoordinatorProxy&) final;
    const String& paymentCoordinatorSourceApplicationSecondaryIdentifier(const WebPaymentCoordinatorProxy&) final;
    Ref<PaymentAuthorizationPresenter> paymentCoordinatorAuthorizationPresenter(WebPaymentCoordinatorProxy&, PKPaymentRequest *) final;
    void paymentCoordinatorAddMessageReceiver(WebPaymentCoordinatorProxy&, IPC::ReceiverName, IPC::MessageReceiver&) final;
    void paymentCoordinatorRemoveMessageReceiver(WebPaymentCoordinatorProxy&, IPC::ReceiverName) final;
    void getPaymentCoordinatorEmbeddingUserAgent(WebPageProxyIdentifier, CompletionHandler<void(const String&)>&&) final;
    CocoaWindow *paymentCoordinatorPresentingWindow(const WebPaymentCoordinatorProxy&) const final;
        std::optional<SharedPreferencesForWebProcess> sharedPreferencesForWebPaymentMessages() const final;
#endif // ENABLE(APPLE_PAY_REMOTE_UI)

#if ENABLE(CONTENT_EXTENSIONS)
    void shouldOffloadIFrameForHost(const String& host, CompletionHandler<void(bool)>&&);
#endif

    const Ref<IPC::Connection> m_connection;
    const PAL::SessionID m_sessionID;

    HashMap<WebCore::WebSocketIdentifier, Ref<NetworkSocketChannel>> m_networkSocketChannels;
    const uint64_t m_swiftStateToken { createSwiftState() };
    Vector<ResourceNetworkActivityTracker> m_networkActivityTrackers;
    HashMap<WebCore::PageIdentifier, NetworkActivityTracker::CompletionCode> m_lastRootActivityCompletionCodesForTesting;
    // FIXME: (rdar://193738426) Swift reads a field of a shared-reference class only by copying it: these members
    // read and change the hash containers in place. Remove them when Swift can borrow a field.
    void setLastRootActivityCompletionCodeForTesting(WebCore::PageIdentifier pageID, NetworkActivityCompletionCode code) { m_lastRootActivityCompletionCodesForTesting.set(pageID, code); }
    HashMap<WebCore::FrameIdentifier, LocalNetworkAccessFrameRecord> m_localNetworkAccessFrameRecords;
    OptionalLocalNetworkAccessFrameRecord localNetworkAccessFrameRecordCopy(WebCore::FrameIdentifier frameID) const { return m_localNetworkAccessFrameRecords.getOptional(frameID); }
    void setLocalNetworkAccessFrameRecord(WebCore::FrameIdentifier frameID, const LocalNetworkAccessFrameRecord& record) { m_localNetworkAccessFrameRecords.set(frameID, record); }
    void removeLocalNetworkAccessFrameRecord(WebCore::FrameIdentifier frameID) { m_localNetworkAccessFrameRecords.remove(frameID); }

    HashSet<WebCore::DeferredFetchIdentifier> m_deferredFetchQuotaReservations;
    bool removeDeferredFetchQuotaReservation(WebCore::DeferredFetchIdentifier identifier) { return m_deferredFetchQuotaReservations.remove(identifier); }
    void retainBlobURLsForDeferredFetch(WebCore::DeferredFetchIdentifier, const NetworkResourceLoadParameters&);
    void releaseBlobURLsForDeferredFetch(WebCore::DeferredFetchIdentifier, const NetworkResourceLoadParameters*);

    HashMap<WebCore::DeferredFetchIdentifier, std::unique_ptr<NetworkResourceLoadParameters>> m_deferredFetches;
    HashMap<WebCore::DeferredFetchIdentifier, Vector<URL>> m_deferredFetchBlobURLs;

#if USE(LIBWEBRTC)
    RefPtr<NetworkRTCProvider> m_rtcProvider;
#endif
#if ENABLE(WEB_RTC)
    NetworkMDNSRegister m_mdnsRegister;
#endif
#if HAVE(COOKIE_CHANGE_LISTENER_API)
    HashSet<String> m_hostsWithCookieListeners;
#endif

    bool m_captureExtraNetworkLoadMetricsEnabled { false };

    WeakPtr<WebSWServerConnection> m_swConnection;
    RefPtr<WebSWServerToContextConnection> m_swContextConnection;
    WeakPtr<WebSharedWorkerServerConnection> m_sharedWorkerConnection;
    RefPtr<WebSharedWorkerServerToContextConnection> m_sharedWorkerContextConnection;

#if ENABLE(WEB_RTC)
    bool m_isRegisteredToRTCDataChannelProxy { false };
#endif

#if ENABLE(APPLE_PAY_REMOTE_UI)
    RefPtr<WebPaymentCoordinatorProxy> m_paymentCoordinator;
#endif
    const WebCore::ProcessIdentifier m_webProcessIdentifier;

    HashSet<WebCore::MessagePortIdentifier> m_processEntangledPorts;
    HashMap<MessageBatchIdentifier, CompletionHandler<void()>> m_messageBatchDeliveryCompletionHandlers;
    const Ref<NetworkSchemeRegistry> m_schemeRegistry;
    const UniqueRef<NetworkOriginAccessPatterns> m_originAccessPatterns;
        
    using BlobURLKey = std::pair<URL, std::optional<WebCore::SecurityOriginData>>;
    HashSet<BlobURLKey> m_blobURLs;
    HashCountedSet<BlobURLKey> m_blobURLHandles;
    bool hasBlobURLKey(const BlobURLKey& key) const { return m_blobURLs.contains(key) || m_blobURLHandles.contains(key); }
    SharedPreferencesForWebProcess m_sharedPreferencesForWebProcess;
    std::optional<HashSet<WebCore::RegistrableDomain>> m_hostedDomains;
    const ProcessCrossOriginIsolation m_crossOriginIsolation;
#if ENABLE(IPC_TESTING_API)
    const Ref<IPCTester> m_ipcTester;
#endif

    HashMap<WebTransportSessionIdentifier, Ref<NetworkTransportSession>> m_networkTransportSessions;
#if ENABLE(LAUNCHSERVICES_SANDBOX_EXTENSION_BLOCKING)
    String m_pendingDisplayName;
#endif
} DERIVED_CLASS_SWIFT_SHARED_REFERENCE(.ref, .deref);

} // namespace WebKit
