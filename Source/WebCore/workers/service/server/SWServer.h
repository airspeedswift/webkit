/*
 * Copyright (C) 2017-2026 Apple Inc. All rights reserved.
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

#include <WebCore/BackgroundFetchInformation.h>
#include <WebCore/BackgroundFetchOptions.h>
#include <WebCore/BackgroundFetchRecordIdentifier.h>
#include <WebCore/BackgroundFetchRecordInformation.h>
#include <WebCore/BackgroundFetchRequest.h>
#include <WebCore/BackgroundFetchStore.h>
#include <WebCore/ClientOrigin.h>
#include <WebCore/NotificationData.h>
#include <WebCore/NotificationPayload.h>
#include <WebCore/PageIdentifier.h>
#include <WebCore/ResourceRequest.h>
#include <WebCore/SWOriginStore.h>
#include <WebCore/SWRegistrationStore.h>
#include <WebCore/SWServerDelegate.h>
#include <WebCore/SWServerToContextConnection.h>
#include <WebCore/SWServerWorker.h>
#include <WebCore/ScriptExecutionContextIdentifier.h>
#include <WebCore/SecurityOrigin.h>
#include <WebCore/SecurityOriginData.h>
#include <WebCore/ServiceWorkerClientData.h>
#include <WebCore/ServiceWorkerClientPendingMessage.h>
#include <WebCore/ServiceWorkerIdentifier.h>
#include <WebCore/ServiceWorkerJob.h>
#include <WebCore/ServiceWorkerRegistrationData.h>
#include <WebCore/ServiceWorkerRegistrationKey.h>
#include <WebCore/ServiceWorkerTypes.h>
#include <WebCore/Timer.h>
#include <WebCore/WorkerFetchResult.h>
#include <WebCore/WorkerThreadMode.h>
#include <pal/SessionID.h>
#include <wtf/CallbackAggregator.h>
#include <wtf/CompletionHandler.h>
#include <wtf/HashMap.h>
#include <wtf/HashSet.h>
#include <wtf/MemoryPressureHandler.h>
#include <wtf/NeverDestroyed.h>
#include <wtf/ObjectIdentifier.h>
#include <wtf/RefCountedAndCanMakeWeakPtr.h>
#include <wtf/RobinHoodHashMap.h>
#include <wtf/RunLoop.h>
#include <wtf/TZoneMallocInlines.h> // NOLINT
#include <wtf/ThreadSafeRefCounted.h>
#include <wtf/URLHash.h>
#include <wtf/UniqueRef.h>
#include <wtf/WeakPtr.h>

namespace WebCore {

class BackgroundFetchEngine;
class SWServerRegistration;
class SWServerToContextConnection;
class Site;

enum class AdvancedPrivacyProtections : uint16_t;
enum class NotificationEventType : bool;

struct ExceptionData;
struct MessageWithMessagePorts;
struct RetrieveRecordsOptions;
struct ServiceWorkerClientQueryOptions;
struct ServiceWorkerContextData;
struct ServiceWorkerRoute;

template<typename> class ExceptionOr;

// Swift names template specializations through type aliases.
using RefSWServerRegistration = Ref<SWServerRegistration>;
using RefPtrSWServerRegistration = RefPtr<SWServerRegistration>;
using OptionSetAdvancedPrivacyProtections = OptionSet<AdvancedPrivacyProtections>;
using WeakPtrSWServer = WeakPtr<SWServer>;
using WeakPtrSWServerRegistration = WeakPtr<SWServerRegistration>;
using ServiceWorkerClientDataVector = Vector<ServiceWorkerClientData>;
using SecurityOriginDataSet = HashSet<SecurityOriginData>;
using ClientOriginSet = HashSet<ClientOrigin>;
using OptionalProcessIdentifier = std::optional<ProcessIdentifier>;
using OptionalUnsigned = std::optional<unsigned>;
using OptionalBool = std::optional<bool>;
using OptionalNotificationPayload = std::optional<NotificationPayload>;

class SWServerTimer final : public RefCounted<SWServerTimer> {
    WTF_MAKE_TZONE_ALLOCATED_INLINE(SWServerTimer);
public:
    static Ref<SWServerTimer> create() { return adoptRef(*new SWServerTimer); }
    ~SWServerTimer() { stop(); }
    bool isActive() const { return m_timer.isActive(); }
    void stop()
    {
        m_timer.stop();
        if (auto callback = std::exchange(m_callback, { }))
            callback(false);
    }
    void startOneShot(double seconds, CompletionHandler<void(bool)>&& callback)
    {
        stop();
        m_callback = WTF::move(callback);
        m_timer.startOneShot(Seconds(seconds));
    }

private:
    SWServerTimer()
        : m_timer([this] {
            if (auto callback = std::exchange(m_callback, { }))
                callback(true);
        })
    {
    }
    Timer m_timer;
    CompletionHandler<void(bool)> m_callback;
};

class SWIFT_PRIVATE_FILEID("WebCore/SWServer.swift") SWServer : public RefCountedAndCanMakeWeakPtr<SWServer> {
    WTF_MAKE_TZONE_ALLOCATED_INLINE(SWServer);
public:
    class SWIFT_PRIVATE_FILEID("WebCore/SWServer.swift") Connection : public CanMakeWeakPtr<Connection>, public RefCounted<Connection> {
        WTF_MAKE_TZONE_ALLOCATED_INLINE(Connection);
        friend class SWServer;
    public:
        virtual ~Connection() { swiftDestroy(); }

        using Identifier = SWServerConnectionIdentifier;
        Identifier identifier() const { return m_identifier; }

        WEBCORE_EXPORT void didResolveRegistrationPromise(ServiceWorkerRegistrationKey);
        using OptionalRegistrationDataCallbackArgument = MoveOnlyArgument<CompletionHandler<void(std::optional<ServiceWorkerRegistrationData>&&)>>;
        WEBCORE_EXPORT void doRegistrationMatching(SecurityOriginData, URL, OptionalRegistrationDataCallbackArgument);
        void resolveRegistrationReadyRequests(SWServerRegistration&);

        using ExceptionOrBackgroundFetchInformationCallback = CompletionHandler<void(std::expected<std::optional<BackgroundFetchInformation>, ExceptionData>&&)>;
        using ExceptionOrBackgroundFetchInformationCallbackArgument = MoveOnlyArgument<ExceptionOrBackgroundFetchInformationCallback>;
        WEBCORE_EXPORT void startBackgroundFetch(ServiceWorkerRegistrationIdentifier, String, Vector<BackgroundFetchRequest>, BackgroundFetchOptions, ExceptionOrBackgroundFetchInformationCallbackArgument);
        WEBCORE_EXPORT void backgroundFetchInformation(ServiceWorkerRegistrationIdentifier, String, ExceptionOrBackgroundFetchInformationCallbackArgument);
        WEBCORE_EXPORT void backgroundFetchIdentifiers(ServiceWorkerRegistrationIdentifier, StringVectorCompletionHandlerArgument);
        WEBCORE_EXPORT void abortBackgroundFetch(ServiceWorkerRegistrationIdentifier, String, BoolCompletionHandlerArgument);
        using MatchBackgroundFetchCallbackArgument = MoveOnlyArgument<CompletionHandler<void(Vector<BackgroundFetchRecordInformation>&&)>>;
        WEBCORE_EXPORT void matchBackgroundFetch(ServiceWorkerRegistrationIdentifier, String, RetrieveRecordsOptions, MatchBackgroundFetchCallbackArgument);
        using RetrieveRecordResponseCallbackArgument = MoveOnlyArgument<CompletionHandler<void(std::expected<ResourceResponse, ExceptionData>&&)>>;
        WEBCORE_EXPORT void retrieveRecordResponse(BackgroundFetchRecordIdentifier, RetrieveRecordResponseCallbackArgument);
        using RetrieveRecordResponseBodyCallbackArgument = MoveOnlyArgument<Function<void(std::expected<RefPtr<SharedBuffer>, ResourceError>&&)>>;
        WEBCORE_EXPORT void retrieveRecordResponseBody(BackgroundFetchRecordIdentifier, RetrieveRecordResponseBodyCallbackArgument);

        // Messages to the client WebProcess
        virtual void updateRegistrationStateInClient(ServiceWorkerRegistrationIdentifier, ServiceWorkerRegistrationState, OptionalServiceWorkerData) = 0;
        virtual void updateWorkerStateInClient(ServiceWorkerIdentifier, ServiceWorkerState) = 0;
        virtual void fireUpdateFoundEvent(ServiceWorkerRegistrationIdentifier) = 0;
        virtual void setRegistrationLastUpdateTime(ServiceWorkerRegistrationIdentifier, WallTime) = 0;
        virtual void setRegistrationUpdateViaCache(ServiceWorkerRegistrationIdentifier, ServiceWorkerUpdateViaCache) = 0;
        virtual void notifyClientsOfControllerChange(ScriptExecutionContextIdentifierSet contextIdentifiers, OptionalServiceWorkerData newController) = 0;
        virtual void postMessageToServiceWorkerClient(ScriptExecutionContextIdentifier, MessageWithMessagePorts, ServiceWorkerIdentifier, SecurityOriginData sourceOrigin, CompletionHandlerCallingScopeArgument messageDispatched) = 0;
        virtual void focusServiceWorkerClient(ScriptExecutionContextIdentifier, FindClientCallbackArgument) = 0;
        virtual void updateBackgroundFetchRegistration(BackgroundFetchInformation) = 0;

        virtual void contextConnectionCreated(SWServerToContextConnection&) = 0;

        SWServer* server() { return m_server.get(); }
        const SWServer* server() const { return m_server.get(); }

        virtual bool isWebSWServerConnection() const { return false; }

        using WorkerFetchResultArgument = MoveOnlyArgument<WorkerFetchResult>;

        WEBCORE_EXPORT void whenRegistrationReady(SecurityOriginData, URL, OptionalRegistrationDataCallbackArgument);

    protected:
        Connection(SWServer& server, Identifier identifier)
            : m_server(server)
            , m_identifier(identifier)
        { }

        WEBCORE_EXPORT void finishFetchingScriptInServer(ServiceWorkerJobDataIdentifier, ServiceWorkerRegistrationKey, WorkerFetchResultArgument);
        WEBCORE_EXPORT void addServiceWorkerRegistrationInServer(ServiceWorkerRegistrationIdentifier);
        WEBCORE_EXPORT void removeServiceWorkerRegistrationInServer(ServiceWorkerRegistrationIdentifier);
        WEBCORE_EXPORT void registerServiceWorkerInServer(ServiceWorkerIdentifier);
        WEBCORE_EXPORT void unregisterServiceWorkerInServer(ServiceWorkerIdentifier);
        WEBCORE_EXPORT void storeRegistrationsOnDisk(VoidCompletionHandlerArgument);

    private:
        WEBCORE_EXPORT void swiftDestroy();

        // Messages to the client WebProcess
        virtual void rejectJobInClient(ServiceWorkerJobIdentifier, ExceptionData) = 0;
        virtual void resolveRegistrationJobInClient(ServiceWorkerJobIdentifier, ServiceWorkerRegistrationData, ShouldNotifyWhenResolved) = 0;
        virtual void resolveUnregistrationJobInClient(ServiceWorkerJobIdentifier, ServiceWorkerRegistrationKey, bool registrationResult) = 0;
        virtual void startScriptFetchInClient(ServiceWorkerJobIdentifier, ServiceWorkerRegistrationKey, FetchOptions::Cache) = 0;

        WeakPtr<Connection> weakSelf() const { return WeakPtr { *this }; }

        WeakPtr<SWServer> m_server;
        Identifier m_identifier;
        const AtomicObjectIdentifier<Connection> m_swiftKey { AtomicObjectIdentifier<Connection>::generate() };
    };

    using RefConnection = Ref<Connection>;
    using RefConnectionVector = Vector<Ref<Connection>>;
    using ServiceWorkerClientPendingMessages = Vector<ServiceWorkerClientPendingMessage>;
    using GetRegistrationsCallbackArgument = MoveOnlyArgument<CompletionHandler<void(Vector<ServiceWorkerRegistrationData>&&)>>;
    using RunServiceWorkerCallback = Function<void(SWServerToContextConnection*)>;
    using RunServiceWorkerCallbackArgument = MoveOnlyArgument<RunServiceWorkerCallback>;
    using GetOriginsWithRegistrationsCallbackArgument = MoveOnlyArgument<CompletionHandler<void(const HashSet<SecurityOriginData>&)>>;
    using GetAllOriginsCallbackArgument = MoveOnlyArgument<CompletionHandler<void(HashSet<ClientOrigin>&&)>>;
    using ProcessPushMessageCallbackArgument = MoveOnlyArgument<CompletionHandler<void(bool, std::optional<NotificationPayload>&&)>>;
    using AddRoutesCallbackArgument = MoveOnlyArgument<CompletionHandler<void(std::expected<void, ExceptionData>&&)>>;

    inline static Ref<SWServer> create(SWServerDelegate&, Ref<SWOriginStore>&&, bool processTerminationDelayEnabled, String&& registrationDatabaseDirectory, PAL::SessionID, bool shouldRunServiceWorkersOnMainThreadForTesting, bool hasServiceWorkerEntitlement, std::optional<unsigned> overrideServiceWorkerRegistrationCountTestingValue, ServiceWorkerIsInspectable);
    inline ~SWServer();

    WEBCORE_EXPORT void close();

    WEBCORE_EXPORT void clearAll(VoidCompletionHandlerArgument);
    WEBCORE_EXPORT void clear(SecurityOriginData, VoidCompletionHandlerArgument);
    WEBCORE_EXPORT void clear(ClientOrigin, VoidCompletionHandlerArgument);

    WEBCORE_EXPORT void setInspectable(ServiceWorkerIsInspectable);
    static void addClientOriginToSet(ClientOriginSet& set, ClientOrigin origin) { set.add(WTF::move(origin)); }

    inline SWServerRegistration* getRegistration(ServiceWorkerRegistrationIdentifier);
    inline SWServerRegistration* getRegistration(ServiceWorkerRegistrationKey);
    WEBCORE_EXPORT WeakPtrSWServerRegistration getRegistrationWeak(ServiceWorkerRegistrationIdentifier);
    WEBCORE_EXPORT WeakPtrSWServerRegistration getRegistrationWeak(ServiceWorkerRegistrationKey);
    void addRegistration(RefSWServerRegistration);
    void removeRegistration(ServiceWorkerRegistrationIdentifier);
    void didReconnectServiceWorkerPage(SWServerRegistration&, ScriptExecutionContextIdentifier);
    WEBCORE_EXPORT void getRegistrations(SecurityOriginData, URL, GetRegistrationsCallbackArgument);
    WEBCORE_EXPORT RefPtr<SWServerRegistration> doRegistrationMatchingSync(SecurityOriginData topOrigin, URL clientURL);
    WEBCORE_EXPORT void storeRegistrationsOnDisk(VoidCompletionHandlerArgument);

    WEBCORE_EXPORT void scheduleJob(ServiceWorkerJobData);
    WEBCORE_EXPORT void scheduleUnregisterJob(ServiceWorkerJobDataIdentifier, SWServerRegistration&, ServiceWorkerOrClientIdentifier, URL);

    void rejectJob(ServiceWorkerJobData, ExceptionData);
    void resolveRegistrationJob(ServiceWorkerJobData, ServiceWorkerRegistrationData, ShouldNotifyWhenResolved);
    void resolveUnregistrationJob(ServiceWorkerJobData, ServiceWorkerRegistrationKey, bool unregistrationResult);
    void startScriptFetch(ServiceWorkerJobData, SWServerRegistration&);

    void fireInstallEvent(SWServerWorker&);
    void runServiceWorkerAndFireActivateEvent(SWServerWorker&);

    WEBCORE_EXPORT RefPtr<SWServerWorker> workerByID(ServiceWorkerIdentifier) const;
    WEBCORE_EXPORT OptionalServiceWorkerClientData serviceWorkerClientWithOriginByID(ClientOrigin, ScriptExecutionContextIdentifier) const;
    WEBCORE_EXPORT OptionalServiceWorkerClientData topLevelServiceWorkerClientFromPageIdentifier(ClientOrigin, PageIdentifier) const;
    String serviceWorkerClientUserAgent(ClientOrigin) const;
    SWServerWorker* activeWorkerFromRegistrationID(ServiceWorkerRegistrationIdentifier identifier) { return activeWorkerWeakFromRegistrationID(identifier).get(); }
    WEBCORE_EXPORT WeakPtrSWServerWorker activeWorkerWeakFromRegistrationID(ServiceWorkerRegistrationIdentifier);

    WEBCORE_EXPORT void markAllWorkersForRegistrableDomainAsTerminated(RegistrableDomain);

    WEBCORE_EXPORT void addConnection(RefConnection);
    WEBCORE_EXPORT void removeConnection(SWServerConnectionIdentifier);
    Connection* connection(SWServerConnectionIdentifier identifier) const { return m_connections.get(identifier); }

    const HashMap<SWServerConnectionIdentifier, Ref<Connection>>& connections() const LIFETIME_BOUND { return m_connections; }
    bool canHandleScheme(StringView scheme) const { return canHandleSchemeImpl(scheme.toString()); }
    bool canHandleURL(const URL& url) const { return canHandleScheme(url.protocol()); }

    SWOriginStore& originStore() LIFETIME_BOUND { return m_originStore; }

    void scriptContextFailedToStart(std::optional<ServiceWorkerJobDataIdentifier>, SWServerWorker&, String message);
    void scriptContextStarted(std::optional<ServiceWorkerJobDataIdentifier>, SWServerWorker&);
    void didFinishInstall(std::optional<ServiceWorkerJobDataIdentifier>, SWServerWorker&, bool wasSuccessful);
    void didFinishActivation(SWServerWorker&);
    void workerContextTerminated(SWServerWorker&);
    WEBCORE_EXPORT void matchAll(SWServerWorker&, ServiceWorkerClientQueryOptions, MatchAllCallbackArgument);
    std::optional<ExceptionData> claim(SWServerWorker&);
    WEBCORE_EXPORT void terminateContextConnectionWhenPossible(RegistrableDomain, ProcessIdentifier);

    enum class IsBeingCreatedClient : bool { No, Yes };
    WEBCORE_EXPORT void registerServiceWorkerClient(ClientOrigin, ServiceWorkerClientData, OptionalServiceWorkerRegistrationIdentifier, String, IsBeingCreatedClient);
    WEBCORE_EXPORT void unregisterServiceWorkerClient(ClientOrigin, ScriptExecutionContextIdentifier);

    WEBCORE_EXPORT void runServiceWorkerIfNecessary(ServiceWorkerIdentifier, RunServiceWorkerCallbackArgument);

    void resolveRegistrationReadyRequests(SWServerRegistration&);

    WEBCORE_EXPORT void addRegistrationFromStore(ServiceWorkerContextDataArgument, VoidCompletionHandlerArgument);
    void didSaveWorkerScriptsToDisk(ServiceWorkerIdentifier serviceWorkerIdentifier, ScriptBuffer&& mainScript, MemoryCompactRobinHoodHashMap<URL, ScriptBuffer>&& importedScripts)
    {
        if (RefPtr worker = workerByID(serviceWorkerIdentifier)) {
            if (auto* connection = worker->contextConnection())
                connection->didSaveScriptsToDisk(serviceWorkerIdentifier, mainScript, importedScripts);
            worker->didSaveScriptsToDisk(WTF::move(mainScript), WTF::move(importedScripts));
        }
    }
    void storeRegistrationForWorkerIfNecessary(SWServerWorker&);
    WEBCORE_EXPORT void loadWorkerScripts(SWServerWorker&, BoolCompletionHandlerArgument);

    WEBCORE_EXPORT void getOriginsWithRegistrations(GetOriginsWithRegistrationsCallbackArgument);

    PAL::SessionID sessionID() const { return m_sessionID; }
    WEBCORE_EXPORT bool needsContextConnectionForRegistrableDomain(RegistrableDomain) const;

    void removeFromScopeToRegistrationMap(ServiceWorkerRegistrationKey);

    WEBCORE_EXPORT void addContextConnection(SWServerToContextConnection&);
    WEBCORE_EXPORT void removeContextConnection(SWServerToContextConnection&, std::optional<ScriptExecutionContextIdentifier> serviceWorkerPageIdentifierForReplacementConnection = std::nullopt);
    WEBCORE_EXPORT void terminateIdleServiceWorkers(SWServerToContextConnection&);

    using ContextConnectionKey = std::pair<RegistrableDomain, CrossOriginEmbedderPolicyValue>;
    SWServerToContextConnection* contextConnectionForRegistrableDomain(RegistrableDomain domain, CrossOriginEmbedderPolicyValue coep) { return contextConnectionWeakForRegistrableDomain(WTF::move(domain), coep).get(); }
    WEBCORE_EXPORT WeakPtrSWServerToContextConnection contextConnectionWeakForRegistrableDomain(RegistrableDomain, CrossOriginEmbedderPolicyValue);
    WEBCORE_EXPORT void createContextConnection(Site, std::optional<ScriptExecutionContextIdentifier> serviceWorkerPageIdentifier, CrossOriginEmbedderPolicyValue);

    WEBCORE_EXPORT bool isImportCompletedForOrigin(SecurityOriginData topOrigin) const;
    WEBCORE_EXPORT void importRegistrationsForOrigin(SecurityOriginData, VoidCompletionHandlerArgument);

    void softUpdate(SWServerRegistration&);

    WEBCORE_EXPORT void handleLowMemoryWarning();

    static constexpr Seconds defaultTerminationDelay = 10_s;
    static constexpr Seconds defaultFunctionalEventDuration = 2_s;

    LastNavigationWasAppInitiated clientIsAppInitiatedForRegistrableDomain(RegistrableDomain);
    WEBCORE_EXPORT bool shouldRunServiceWorkersOnMainThreadForTesting() const;

    WEBCORE_EXPORT void processPushMessage(OptionalByteVector, OptionalNotificationPayload, URL, ProcessPushMessageCallbackArgument);
    WEBCORE_EXPORT void processNotificationEvent(NotificationData, NotificationEventType, BoolCompletionHandlerArgument);

    WEBCORE_EXPORT void fireBackgroundFetchEvent(SWServerRegistration&, BackgroundFetchInformation, VoidCompletionHandlerArgument);
    WEBCORE_EXPORT void fireBackgroundFetchClickEvent(SWServerRegistration&, BackgroundFetchInformation);

    WEBCORE_EXPORT ScriptExecutionContextIdentifier clientIdFromVisibleClientId(String visibleIdentifier) const;

    WEBCORE_EXPORT bool hasRunningWorkerWithPendingEvents(RegistrableDomain) const;
    WEBCORE_EXPORT bool hasClientsWithOrigin(ClientOrigin) const;

    enum class ShouldDelayRemoval : bool { No, Yes };
    ShouldDelayRemoval removeContextConnectionIfPossible(RegistrableDomain);

    NODELETE std::optional<ServiceWorkerRegistrationIdentifier> clientIdentifierToControllingRegistration(ScriptExecutionContextIdentifier) const;

    struct GatheredClientData {
        ClientOrigin clientOrigin;
        ServiceWorkerClientData serviceWorkerClientData;
        std::optional<ServiceWorkerRegistrationIdentifier> controllingServiceWorkerRegistrationIdentifier;
        String userAgent;
    };
    using OptionalGatheredClientData = std::optional<GatheredClientData>;
    WEBCORE_EXPORT OptionalGatheredClientData gatherClientData(ClientOrigin, ScriptExecutionContextIdentifier);
    WEBCORE_EXPORT void getAllOrigins(GetAllOriginsCallbackArgument);

    void requestBackgroundFetchPermission(const ClientOrigin& clientOrigin, CompletionHandler<void(bool)>&& callback) { CheckedRef { *m_delegate }->requestBackgroundFetchPermission(clientOrigin, WTF::move(callback)); }
    RefPtr<BackgroundFetchRecordLoader> createBackgroundFetchRecordLoader(BackgroundFetchRecordLoaderClient& client, const BackgroundFetchRequest& request, size_t responseDataSize, const WebCore::ClientOrigin& origin) { return CheckedRef { *m_delegate }->createBackgroundFetchRecordLoader(client, request, responseDataSize, origin); }
    Ref<BackgroundFetchStore> createBackgroundFetchStore() { return CheckedRef { *m_delegate }->createBackgroundFetchStore(); }
    inline BackgroundFetchEngine& backgroundFetchEngine();

    WEBCORE_EXPORT ServiceWorkerClientPendingMessages releaseServiceWorkerClientPendingMessage(ScriptExecutionContextIdentifier);
    WEBCORE_EXPORT std::optional<ServiceWorkerData> queuePendingMessageOrReturnWorkerData(ScriptExecutionContextIdentifier, MessageWithMessagePorts, ServiceWorkerIdentifier, SecurityOriginData);

    WEBCORE_EXPORT OptionSet<AdvancedPrivacyProtections> advancedPrivacyProtectionsFromClient(ClientOrigin) const;
    WEBCORE_EXPORT OptionalBool globalPrivacyControlEnabledFromClient(ClientOrigin) const;

    WEBCORE_EXPORT bool isProcessTerminationDelayEnabled() const;
    WEBCORE_EXPORT unsigned runningOrTerminatingCount() const;

#if ENABLE(CONTENT_EXTENSIONS)
    WEBCORE_EXPORT void reportNetworkUsageToAllWorkerClients(ServiceWorkerIdentifier, size_t bytesTransferredOverNetworkDelta);
#endif

    WEBCORE_EXPORT void addRoutes(ServiceWorkerRegistrationIdentifier, SWServerWorker::ServiceWorkerRouteVectorArgument, AddRoutesCallbackArgument);
    WEBCORE_EXPORT bool addHandlerIfHasControlledClients(VoidCompletionHandlerArgument);

    bool hasPendingConnectionDomain(const ContextConnectionKey& key) const { return hasPendingConnectionDomainImpl(key.first, key.second); }

    WeakPtrSWServer weakSelf() const { return WeakPtr { *this }; }
    WEBCORE_EXPORT bool canHandleSchemeImpl(String) const;
    static String domainString(const RegistrableDomain& domain) { return domain.string(); }
    static RegistrableDomain siteDomain(const Site& site) { return site.domain(); }
    static WTF::UUID contextIdentifierObject(const ScriptExecutionContextIdentifier& id) { return id.object(); }
    static uint64_t opaqueOriginObjectID(const SecurityOriginData& origin) { return origin.opaqueOriginIdentifier()->object().toUInt64(); }
    static SecurityOriginData securityOriginData(const SecurityOrigin& origin) { return origin.data(); }
    static bool isLocalHostOrLoopbackIPAddress(const String& host) { return SecurityOrigin::isLocalHostOrLoopbackIPAddress(host); }
    static bool doCertificatesMatch(const CertificateInfo& first, const CertificateInfo& second)
    {
#if PLATFORM(COCOA)
        return first.trust() == second.trust() || certificatesMatch(first.trust().get(), second.trust().get());
#else
        UNUSED_PARAM(first);
        UNUSED_PARAM(second);
        return true;
#endif
    }
    static ServiceWorkerOrClientIdentifier makeServiceWorkerOrClientIdentifier(ServiceWorkerIdentifier id) { return id; }
    void delegateAppBoundDomains(CompletionHandler<void(HashSet<RegistrableDomain>&&)>&& callback) { m_delegate ? CheckedPtr { m_delegate }->appBoundDomains(WTF::move(callback)) : callback({ }); }
    void delegateAddAllowedFirstPartyForCookies(ProcessIdentifier processID, OptionalProcessIdentifier requestingProcessID, RegistrableDomain&& domain) { m_delegate ? CheckedPtr { m_delegate }->addAllowedFirstPartyForCookies(processID, requestingProcessID, WTF::move(domain)) : void(); }
    void delegateCreateContextConnection(const Site& site, OptionalProcessIdentifier requestingProcessID, OptionalScriptExecutionContextIdentifier serviceWorkerPageIdentifier, CrossOriginEmbedderPolicyValue coep, CompletionHandler<void()>&& callback) { m_delegate ? CheckedPtr { m_delegate }->createContextConnection(site, requestingProcessID, serviceWorkerPageIdentifier, coep, WTF::move(callback)) : callback(); }
    void delegateSoftUpdate(ServiceWorkerJobData&& jobData, bool shouldRefreshCache, ResourceRequest&& request, CompletionHandler<void(Connection::WorkerFetchResultArgument)>&& callback)
    {
        if (CheckedPtr delegate = m_delegate) {
            delegate->softUpdate(WTF::move(jobData), shouldRefreshCache, WTF::move(request), [callback = WTF::move(callback)](WorkerFetchResult&& result) mutable {
                callback(Connection::WorkerFetchResultArgument { WTF::move(result) });
            });
        }
    }
    WEBCORE_EXPORT ServiceWorkerClientDataVector clientsForOriginValues(ClientOrigin) const;
    static ScriptExecutionContextIdentifier invalidScriptExecutionContextIdentifier() { return MarkableTraits<ScriptExecutionContextIdentifier>::emptyValue(); }
    static Vector<ServiceWorkerContextData> takeOptionalRegistrations(std::optional<Vector<ServiceWorkerContextData>>&& r) { return r ? WTF::move(*r) : Vector<ServiceWorkerContextData> { }; }
    static ServiceWorkerContextData takeRegistrationAt(Vector<ServiceWorkerContextData>& v, size_t i) { return WTF::move(v[i]); }
    RefConnectionVector connectionValues() const { return copyToVector(m_connections.values()); }

private:
    inline SWServer(SWServerDelegate&, Ref<SWOriginStore>&&, bool processTerminationDelayEnabled, String&& registrationDatabaseDirectory, PAL::SessionID, bool shouldRunServiceWorkersOnMainThreadForTesting, bool hasServiceWorkerEntitlement, std::optional<unsigned> overrideServiceWorkerRegistrationCountTestingValue, ServiceWorkerIsInspectable);

    WEBCORE_EXPORT void swiftInit(bool processTerminationDelayEnabled, String registrationDatabaseDirectory, bool shouldRunServiceWorkersOnMainThreadForTesting, bool hasServiceWorkerEntitlement, OptionalUnsigned overrideServiceWorkerRegistrationCountTestingValue, ServiceWorkerIsInspectable);
    WEBCORE_EXPORT void swiftDestroy();
    WEBCORE_EXPORT bool hasPendingConnectionDomainImpl(RegistrableDomain, CrossOriginEmbedderPolicyValue) const;

    void scriptFetchFinished(ServiceWorkerJobDataIdentifier, ServiceWorkerRegistrationKey, OptionalProcessIdentifier, Connection::WorkerFetchResultArgument);
    void didResolveRegistrationPromise(Connection*, ServiceWorkerRegistrationKey);
    void addClientServiceWorkerRegistration(Connection&, ServiceWorkerRegistrationIdentifier);
    void removeClientServiceWorkerRegistration(Connection&, ServiceWorkerRegistrationIdentifier);
    void registerServiceWorkerConnection(Connection&, ServiceWorkerIdentifier);
    void unregisterServiceWorkerConnection(Connection&, ServiceWorkerIdentifier);

    RefConnectionVector takeAllConnections() { return copyToVector(std::exchange(m_connections, { }).values()); }

    static void applyRetrievedWorkerScripts(SWServerWorker& worker, std::optional<ServiceWorkerScripts>&& scripts)
    {
        if (scripts)
            worker.setWorkerScripts(WTF::move(scripts->mainScript), WTF::move(scripts->importedScripts));
    }
    static void addOriginToSet(SecurityOriginDataSet& set, SecurityOriginData origin) { set.add(WTF::move(origin)); }
    static void addClientIdentifier(ScriptExecutionContextIdentifierSet& set, ScriptExecutionContextIdentifier identifier) { set.add(identifier); }
    static void removeClientIdentifier(ScriptExecutionContextIdentifierSet& set, ScriptExecutionContextIdentifier identifier) { set.remove(identifier); }
    static OptionalProcessIdentifier firstClientProcessIdentifier(const ScriptExecutionContextIdentifierSet& set)
    {
        if (set.isEmpty())
            return std::nullopt;
        return set.begin()->processIdentifier();
    }

    WeakPtr<SWServerDelegate> m_delegate;
    HashMap<SWServerConnectionIdentifier, Ref<Connection>> m_connections;
    const Ref<SWOriginStore> m_originStore;
    const RefPtr<SWRegistrationStore> m_registrationStore;
    PAL::SessionID m_sessionID;
    const RefPtr<BackgroundFetchEngine> m_backgroundFetchEngine;
    const AtomicObjectIdentifier<SWServer> m_swiftKey { AtomicObjectIdentifier<SWServer>::generate() };
};

inline SWServer* SWServerToContextConnection::server() const
{
    return m_server.get();
}

} // namespace WebCore

#include <WebCore/BackgroundFetchEngine.h>
