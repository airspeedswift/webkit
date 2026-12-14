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

#include "config.h"
#include "NetworkConnectionToWebProcess.h"

#include "BlobDataFileReferenceWithSandboxExtension.h"
#include "LogInitialization.h"
#include "Logging.h"
#include "NetworkBroadcastChannelRegistry.h"
#include "NetworkBroadcastChannelRegistryMessages.h"
#include "NetworkCache.h"
#include "NetworkConnectionToWebProcessMessages.h"
#include "NetworkLoad.h"
#include "NetworkLoadScheduler.h"
#include "NetworkMDNSRegisterMessages.h"
#include "NetworkOriginAccessPatterns.h"
#include "NetworkProcess.h"
#include "NetworkProcessConnectionMessages.h"
#include "NetworkProcessConnectionParameters.h"
#include "NetworkProcessMessages.h"
#include "NetworkProcessProxyMessages.h"
#include "NetworkRTCMonitorMessages.h"
#include "NetworkRTCProviderMessages.h"
#include "NetworkResourceLoadParameters.h"
#include "NetworkResourceLoader.h"
#include "NetworkResourceLoaderMessages.h"
#include "NetworkSchemeRegistry.h"
#include "NetworkSession.h"
#include "NetworkSocketChannel.h"
#include "NetworkSocketChannelMessages.h"
#include "NetworkStorageManager.h"
#include "NetworkStorageSession.h"
#include "NetworkTransportSession.h"
#include "NetworkTransportSessionMessages.h"
#include "NotificationManagerMessageHandlerMessages.h"
#include "PreconnectRequest.h"
#include "PreconnectTask.h"
#include "RTCDataChannelRemoteManagerProxy.h"
#include "RemoteWorkerType.h"
#include "ServiceWorkerFetchTaskMessages.h"
#include "SwiftCoding.h"
#include "WebErrors.h"
#include "WebKit-Swift.h"
#include "WebPreferencesDefaultValues.h"
#include "WebProcessMessages.h"
#include "WebProcessPoolMessages.h"
#include "WebResourceLoadStatisticsStore.h"
#include "WebSWServerConnection.h"
#include "WebSWServerConnectionMessages.h"
#include "WebSWServerToContextConnection.h"
#include "WebSWServerToContextConnectionMessages.h"
#include "WebSharedWorkerServer.h"
#include "WebSharedWorkerServerConnection.h"
#include "WebSharedWorkerServerConnectionMessages.h"
#include "WebSharedWorkerServerToContextConnection.h"
#include "WebSharedWorkerServerToContextConnectionMessages.h"
#include "WebsiteDataStoreParameters.h"
#include <WebCore/CacheValidation.h>
#include <WebCore/ClientOrigin.h>
#include <WebCore/Cookie.h>
#include <WebCore/CookieJar.h>
#include <WebCore/CookieStoreGetOptions.h>
#include <WebCore/CrossOriginEmbedderPolicy.h>
#include <WebCore/DeprecatedGlobalSettings.h>
#include <WebCore/HTTPCookieAcceptPolicy.h>
#include <WebCore/LogInitialization.h>
#include <WebCore/LoginStatus.h>
#include <WebCore/Quirks.h>
#include <WebCore/ResourceError.h>
#include <WebCore/ResourceLoadObserver.h>
#include <WebCore/ResourceLoadStatistics.h>
#include <WebCore/ResourceRequest.h>
#include <WebCore/SameSiteInfo.h>
#include <WebCore/SecurityOriginData.h>
#include <WebCore/SecurityPolicy.h>
#include <WebCore/SerializedScriptValue.h>
#include <WebCore/StorageAccessQuirks.h>
#include <WebCore/WebTransportHeaderValidation.h>
#include <optional>
#include <wtf/Borrow.h>
#include <wtf/HashSet.h>
#include <wtf/LogInitialization.h>

#if PLATFORM(COCOA)
#include <wtf/FileSystem.h>
#include <wtf/OSObjectPtr.h>
#include <wtf/spi/darwin/SandboxSPI.h>
#endif

#if ENABLE(APPLE_PAY_REMOTE_UI)
#include "WebPaymentCoordinatorProxyMessages.h"
#endif

#if ENABLE(LEGACY_CUSTOM_PROTOCOL_MANAGER)
#include "LegacyCustomProtocolManager.h"
#endif

#if ENABLE(IPC_TESTING_API)
#include "IPCTesterMessages.h"
#endif

#if ENABLE(CONTENT_FILTERING)
#include <WebCore/MockContentFilterSettings.h>
#endif

#if ENABLE(CONTENT_EXTENSIONS)
#include <WebCore/ResourceMonitorThrottlerHolder.h>
#endif

#if ENABLE(WEB_AUTHN) && PLATFORM(COCOA)
#include <WebCore/DigitalCredentialsRequestData.h>
#include <WebCore/DigitalCredentialsResponseData.h>
#include <WebCore/ExceptionData.h>
#endif

#define CONNECTION_RELEASE_LOG(channel, fmt, ...) RELEASE_LOG(channel, "%p - [webProcessIdentifier=%" PRIu64 "] NetworkConnectionToWebProcess::" fmt, this, this->webProcessIdentifier().toUInt64(), ##__VA_ARGS__)
#define CONNECTION_RELEASE_LOG_ERROR(channel, fmt, ...) RELEASE_LOG_ERROR(channel, "%p - [webProcessIdentifier=%" PRIu64 "] NetworkConnectionToWebProcess::" fmt, this, this->webProcessIdentifier().toUInt64(), ##__VA_ARGS__)

#define MESSAGE_CHECK(assertion) MESSAGE_CHECK_BASE(assertion, this->connection())
#define MESSAGE_CHECK_COMPLETION(assertion, completion) MESSAGE_CHECK_COMPLETION_BASE(assertion, this->connection(), completion)
#define MESSAGE_CHECK_WITH_RETURN_VALUE(assertion, returnValue) MESSAGE_CHECK_WITH_RETURN_VALUE_BASE(assertion, this->connection(), returnValue)

namespace WebKit {
using namespace WebCore;

Ref<NetworkConnectionToWebProcess> NetworkConnectionToWebProcess::create(WebCore::ProcessIdentifier webProcessIdentifier, PAL::SessionID sessionID, NetworkProcessConnectionParameters&& parameters, IPC::Connection::Identifier&& connectionIdentifier)
{
    return adoptRef(*new NetworkConnectionToWebProcess(webProcessIdentifier, sessionID, WTF::move(parameters), WTF::move(connectionIdentifier)));
}

NetworkConnectionToWebProcess::NetworkConnectionToWebProcess(WebCore::ProcessIdentifier webProcessIdentifier, PAL::SessionID sessionID, NetworkProcessConnectionParameters&& parameters, IPC::Connection::Identifier&& connectionIdentifier)
    : m_connection(IPC::Connection::createServerConnection(WTF::move(connectionIdentifier)))
    , m_sessionID(sessionID)
#if ENABLE(WEB_RTC)
    , m_mdnsRegister(*this)
#endif
    , m_webProcessIdentifier(webProcessIdentifier)
    , m_schemeRegistry(NetworkSchemeRegistry::create())
    , m_originAccessPatterns(makeUniqueRef<NetworkOriginAccessPatterns>())
    , m_sharedPreferencesForWebProcess(parameters.sharedPreferencesForWebProcess)
    , m_hostedDomains(WTF::move(parameters.hostedDomains))
    , m_crossOriginIsolation(parameters.crossOriginIsolation)
#if ENABLE(IPC_TESTING_API)
    , m_ipcTester(IPCTester::create())
#endif
{
    RELEASE_ASSERT(RunLoop::isMain());

    RELEASE_LOG(Process, "%p - NetworkConnectionToWebProcess::NetworkConnectionToWebProcess: Create connection for web process core identifier %" PRIu64, this, webProcessIdentifier.toUInt64());

    // Use this flag to force synchronous messages to be treated as asynchronous messages in the WebProcess.
    // Otherwise, the WebProcess would process incoming synchronous IPC while waiting for a synchronous IPC
    // reply from the Network process, which would be unsafe.
    Ref protectedConnection = m_connection;
    protectedConnection->setOnlySendMessagesAsDispatchWhenWaitingForSyncReplyWhenProcessingSuchAMessage(true);
    protectedConnection->open(*this);
#if USE(RUNNINGBOARD)
    protectedConnection->setOutgoingMessageQueueIsGrowingLargeCallback([weakThis = WeakPtr { *this }] {
        ensureOnMainRunLoop([weakThis] {
            if (weakThis)
                protect(NetworkProcess::singleton().parentProcessConnection())->send(Messages::NetworkProcessProxy::WakeUpWebProcessForIPC(weakThis->m_webProcessIdentifier), 0);
        });
    });
#endif

    establishWorkerServerConnections();
}

NetworkConnectionToWebProcess::~NetworkConnectionToWebProcess()
{
    RELEASE_ASSERT(RunLoop::isMain());
    destroySwiftState(m_swiftStateToken);

    m_connection->invalidate();

    for (auto identifier : m_deferredFetchQuotaReservations)
        NetworkProcess::singleton().releaseDeferredFetchQuota(identifier);

    closeAllEntangledMessagePorts();

    auto completionHandlers = std::exchange(m_messageBatchDeliveryCompletionHandlers, { });
    for (auto& completionHandler : completionHandlers.values())
        completionHandler();

#if HAVE(COOKIE_CHANGE_LISTENER_API)
    if (CheckedPtr networkStorageSession = storageSession())
        networkStorageSession->stopListeningForCookieChangeNotifications(*this, m_hostsWithCookieListeners);
#endif
    if (CheckedPtr networkStorageSession = storageSession())
        networkStorageSession->removeCookiesEnabledStateObserver(*this);

    if (CheckedPtr networkSession = this->networkSession()) {
        if (RefPtr resourceLoadStatistics = networkSession->resourceLoadStatistics())
            resourceLoadStatistics->stopListeningForStorageAccessPermissionChanges(*this);
    }

#if USE(LIBWEBRTC)
    if (RefPtr rtcProvider = m_rtcProvider)
        rtcProvider->close();
#endif
#if ENABLE(WEB_RTC)
    unregisterToRTCDataChannelProxy();
#endif

    unregisterSWConnection();
    unregisterSharedWorkerConnection();
}

bool NetworkConnectionToWebProcess::originalRequestHasUpload(NetworkResourceLoader& loader)
{
    return loader.originalRequest().hasUpload();
}

void NetworkConnectionToWebProcess::dispatchToSocketChannel(IPC::Connection& connection, IPC::Decoder& decoder)
{
    if (RefPtr channel = m_networkSocketChannels.get(AtomicObjectIdentifier<WebSocketIdentifierType>(decoder.destinationID())))
        channel->didReceiveMessage(connection, decoder);
}

void NetworkConnectionToWebProcess::dispatchToTransportSession(IPC::Connection& connection, IPC::Decoder& decoder)
{
    if (RefPtr networkTransportSession = m_networkTransportSessions.get(WebTransportSessionIdentifier(decoder.destinationID())))
        networkTransportSession->didReceiveMessage(connection, decoder);
}

bool NetworkConnectionToWebProcess::dispatchToOtherReceiver(IPC::Connection& connection, IPC::Decoder& decoder)
{
    if (decoder.messageReceiverName() == Messages::NetworkBroadcastChannelRegistry::messageReceiverName()) {
        if (CheckedPtr networkSession = this->networkSession())
            networkSession->broadcastChannelRegistry().didReceiveMessage(connection, decoder);
        return true;
    }

    if (decoder.messageReceiverName() == Messages::WebSharedWorkerServerConnection::messageReceiverName()) {
        if (RefPtr sharedWorkerConnection = m_sharedWorkerConnection.get())
            sharedWorkerConnection->didReceiveMessage(connection, decoder);
        return true;
    }
    if (decoder.messageReceiverName() == Messages::WebSharedWorkerServerToContextConnection::messageReceiverName()) {
        if (RefPtr sharedWorkerContextConnection = m_sharedWorkerContextConnection)
            sharedWorkerContextConnection->didReceiveMessage(connection, decoder);
        return true;
    }

#if ENABLE(WEB_PUSH_NOTIFICATIONS)
    if (decoder.messageReceiverName() == Messages::NotificationManagerMessageHandler::messageReceiverName()) {
        MESSAGE_CHECK_WITH_RETURN_VALUE(builtInNotificationsEnabled(), false);
        if (CheckedPtr networkSession = this->networkSession())
            networkSession->notificationManager().didReceiveMessage(connection, decoder);
        return true;
    }
#endif
#if USE(LIBWEBRTC)
    if (decoder.messageReceiverName() == Messages::NetworkRTCMonitor::messageReceiverName()) {
        protect(rtcProvider())->didReceiveNetworkRTCMonitorMessage(connection, decoder);
        return true;
    }
#endif
#if ENABLE(WEB_RTC)
    if (decoder.messageReceiverName() == Messages::NetworkMDNSRegister::messageReceiverName()) {
        protect(mdnsRegister())->didReceiveMessage(connection, decoder);
        return true;
    }
#endif
#if ENABLE(APPLE_PAY_REMOTE_UI)
    if (decoder.messageReceiverName() == Messages::WebPaymentCoordinatorProxy::messageReceiverName()) {
        protect(paymentCoordinator())->didReceiveMessage(connection, decoder);
        return true;
    }
#endif
    return false;
}

#if USE(LIBWEBRTC)
NetworkRTCProvider& NetworkConnectionToWebProcess::rtcProvider() LIFETIME_BOUND
{
    if (!m_rtcProvider)
        m_rtcProvider = NetworkRTCProvider::create(*this);
    return *m_rtcProvider;
}
#endif

void NetworkConnectionToWebProcess::createRTCProvider(CompletionHandler<void()>&& callback)
{
#if USE(LIBWEBRTC)
    rtcProvider();
#endif
    callback();
}

#if ENABLE(WEB_RTC)
void NetworkConnectionToWebProcess::connectToRTCDataChannelRemoteSource(WebCore::RTCDataChannelIdentifier localIdentifier, WebCore::RTCDataChannelIdentifier remoteIdentifier, CompletionHandler<void(std::optional<bool>)>&& callback)
{
    MESSAGE_CHECK_COMPLETION(localIdentifier.processIdentifier() == m_webProcessIdentifier, callback(false));
    RefPtr connectionToWebProcess = NetworkProcess::singleton().webProcessConnection(remoteIdentifier.processIdentifier());
    if (!connectionToWebProcess) {
        callback(false);
        return;
    }
    registerToRTCDataChannelProxy();
    connectionToWebProcess->registerToRTCDataChannelProxy();
    connectionToWebProcess->m_connection->sendWithAsyncReply(Messages::NetworkProcessConnection::ConnectToRTCDataChannelRemoteSource { remoteIdentifier, localIdentifier }, WTF::move(callback), 0);
}

void NetworkConnectionToWebProcess::registerToRTCDataChannelProxy()
{
    if (m_isRegisteredToRTCDataChannelProxy)
        return;
    m_isRegisteredToRTCDataChannelProxy = true;
    protect(NetworkProcess::singleton().rtcDataChannelProxy())->registerConnectionToWebProcess(*this);
}

void NetworkConnectionToWebProcess::unregisterToRTCDataChannelProxy()
{
    if (m_isRegisteredToRTCDataChannelProxy)
        protect(NetworkProcess::singleton().rtcDataChannelProxy())->unregisterConnectionToWebProcess(*this);
}
#endif

bool NetworkConnectionToWebProcess::dispatchSyncMessage(IPC::Connection& connection, IPC::Decoder& decoder, UniqueRef<IPC::Encoder>& reply)
{
    // For security reasons, Messages::NetworkProcess IPC is only supposed to come from the UIProcess.
    MESSAGE_CHECK_WITH_RETURN_VALUE(decoder.messageReceiverName() != Messages::NetworkProcess::messageReceiverName(), false);

    if (decoder.messageReceiverName() == Messages::WebSWServerConnection::messageReceiverName()) {
        if (RefPtr swConnection = m_swConnection.get())
            swConnection->didReceiveSyncMessage(connection, decoder, reply);
        return true;
    }

#if ENABLE(WEB_PUSH_NOTIFICATIONS)
    if (decoder.messageReceiverName() == Messages::NotificationManagerMessageHandler::messageReceiverName()) {
        MESSAGE_CHECK_WITH_RETURN_VALUE(builtInNotificationsEnabled(), false);
        if (CheckedPtr networkSession = this->networkSession())
            networkSession->notificationManager().didReceiveSyncMessage(connection, decoder, reply);
        return true;
    }
#endif

#if ENABLE(APPLE_PAY_REMOTE_UI)
    if (decoder.messageReceiverName() == Messages::WebPaymentCoordinatorProxy::messageReceiverName()) {
        protect(paymentCoordinator())->didReceiveSyncMessage(connection, decoder, reply);
        return true;
    }
#endif

#if ENABLE(IPC_TESTING_API)
    if (decoder.messageReceiverName() == Messages::IPCTester::messageReceiverName()) {
        m_ipcTester->didReceiveSyncMessage(connection, decoder, reply);
        return true;
    }
#endif

    return false;
}

void NetworkConnectionToWebProcess::closeAllEntangledMessagePorts()
{
    for (auto& port : std::exchange(m_processEntangledPorts, { }))
        protect(NetworkProcess::singleton().messagePortChannelRegistry())->didCloseMessagePort(port, MessagePortStatus::Unclaimed);
}

void NetworkConnectionToWebProcess::didClose(IPC::Connection& connection)
{
    // Protect ourself as we might be otherwise be deleted during this function.
    Ref<NetworkConnectionToWebProcess> protector(*this);
    didCloseConnection(connection);

#if USE(LIBWEBRTC)
    if (RefPtr rtcProvider = m_rtcProvider) {
        rtcProvider->close();
        m_rtcProvider = nullptr;
    }
#endif

    unregisterSWConnection();
    unregisterSharedWorkerConnection();

#if ENABLE(APPLE_PAY_REMOTE_UI)
    m_paymentCoordinator = nullptr;
#endif
}

void NetworkConnectionToWebProcess::closeInNetworkSession(NetworkSession& networkSession, IPC::Connection& connection)
{
    networkSession.broadcastChannelRegistry().removeConnection(connection);
    for (auto& [url, topOrigin] : m_blobURLs)
        networkSession.blobRegistry().unregisterBlobURL(url, topOrigin);
    for (auto& [urlAndOrigin, count] : m_blobURLHandles) {
        auto& [url, topOrigin] = urlAndOrigin;
        for (unsigned i = 0; i < count; ++i)
            networkSession.blobRegistry().unregisterBlobURLHandle(url, topOrigin);
    }
}

void NetworkConnectionToWebProcess::didReceiveInvalidMessage(IPC::Connection&, IPC::MessageName messageName, const Vector<uint32_t>&)
{
    RELEASE_LOG_FAULT_WITH_PAYLOAD(IPC, "Received an invalid message %s from WebContent process %" PRIu64 ", requesting for it to be terminated.", description(messageName), m_webProcessIdentifier.toUInt64());
    protect(NetworkProcess::singleton().parentProcessConnection())->send(Messages::NetworkProcessProxy::TerminateWebProcess(m_webProcessIdentifier, messageName), 0);
}

void NetworkConnectionToWebProcess::createSocketChannel(const ResourceRequest& request, const String& protocol, WebSocketIdentifier identifier, WebPageProxyIdentifier webPageProxyID, std::optional<FrameIdentifier> frameID, std::optional<PageIdentifier> pageID, IPC::Untrusted<WebCore::ClientOrigin>&& untrustedClientOrigin, bool hadMainFrameMainResourcePrivateRelayed, bool allowPrivacyProxy, OptionSet<AdvancedPrivacyProtections> advancedPrivacyProtections, WebCore::StoredCredentialsPolicy storedCredentialsPolicy, WebCore::IsInitiatedByWorker isInitiatedByWorker)
{
    auto clientOrigin = WTF::move(untrustedClientOrigin).unsafeExtractWithoutValidation(IPC::UnvalidatedReason::NeedsReview);

    MESSAGE_CHECK(request.url().isValid());
    MESSAGE_CHECK(NetworkProcess::singleton().allowsFirstPartyForCookies(m_webProcessIdentifier, request.firstPartyForCookies()));
    if (!NetworkProcess::singleton().allowsWebPageProxyIdentifier(m_webProcessIdentifier, webPageProxyID)) {
        RELEASE_LOG_ERROR(IPC, "createSocketChannel: dropping request from process %" PRIu64 " for pageID not in allow-list", m_webProcessIdentifier.toUInt64());
        return;
    }
    if (RegistrableDomain(request.firstPartyForCookies()).isEmpty()) {
        CONNECTION_RELEASE_LOG(Loading, "createSocketChannel: forcing EphemeralStateless because Web process is not allowed to use firstPartyForCookies %" SENSITIVE_LOG_STRING " for url %" SENSITIVE_LOG_STRING, makeUTF8CString(request.firstPartyForCookies().string()), makeUTF8CString(request.url().string()));
        storedCredentialsPolicy = WebCore::StoredCredentialsPolicy::EphemeralStateless;
    }

    ASSERT(!m_networkSocketChannels.contains(identifier));
    if (RefPtr channel = NetworkSocketChannel::create(*this, m_sessionID, request, protocol, identifier, webPageProxyID, frameID, pageID, clientOrigin, hadMainFrameMainResourcePrivateRelayed, allowPrivacyProxy, advancedPrivacyProtections, storedCredentialsPolicy, isInitiatedByWorker))
        m_networkSocketChannels.add(identifier, channel.releaseNonNull());
}

NetworkSession* NetworkConnectionToWebProcess::networkSession()
{
    return NetworkProcess::singleton().networkSession(m_sessionID);
}

Vector<Ref<WebCore::BlobDataFileReference>> NetworkConnectionToWebProcess::resolveBlobReferences(NetworkResourceLoadParameters& loadParameters)
{
    CONNECTION_RELEASE_LOG(Loading, "resolveBlobReferences: (parentPID=%d, pageProxyID=%" PRIu64 ", webPageID=%" PRIu64 ", frameID=%" PRIu64 ", resourceID=%" PRIu64 ")", loadParameters.parentPID, loadParameters.webPageProxyID.toUInt64(), loadParameters.webPageID.toUInt64(), loadParameters.webFrameID.toUInt64(), loadParameters.identifier ? loadParameters.identifier->toUInt64() : 0);

    CheckedPtr session = networkSession();
    if (!session)
        return { };

    auto& blobRegistry = session->blobRegistry();

    Vector<Ref<WebCore::BlobDataFileReference>> files;
    if (RefPtr body = loadParameters.request.httpBody()) {
        for (auto& element : body->elements()) {
            if (auto* blobData = std::get_if<FormDataElement::EncodedBlobData>(&element.data))
                files.appendVector(blobRegistry.filesInBlob(blobData->url));
        }
        loadParameters.request.setHTTPBody(body->resolveBlobReferences(&blobRegistry));
    }

    return files;
}

RefPtr<ServiceWorkerFetchTask> NetworkConnectionToWebProcess::createFetchTask(NetworkResourceLoader& loader, const ResourceRequest& request)
{
    RefPtr swConnection = this->swConnection();
    return swConnection ? swConnection->createFetchTask(loader, request) : nullptr;
}

void NetworkConnectionToWebProcess::completeQueuedExistingLoaderResume(NetworkResourceLoader& loader, const NetworkResourceLoadParameters& loadParameters)
{
    auto identifier = loadParameters.identifier;
    ASSERT(identifier);
    adoptNetworkResourceLoader(*identifier, loader);
    loader.transferToNewWebProcess(*this, loadParameters);
}

#if ENABLE(WEB_AUTHN) && PLATFORM(COCOA)
void NetworkConnectionToWebProcess::presentDigitalCredentialRequest(WebPageProxyIdentifier webPageProxyID, WebCore::DigitalCredentialsRequestData&& requestData, Vector<WebCore::UnvalidatedDigitalCredentialRequest>&& rawRequests, CompletionHandler<void(std::expected<WebCore::DigitalCredentialsResponseData, WebCore::ExceptionData>&&)>&& completionHandler)
{
    auto notAllowed = [&] {
        completionHandler(makeUnexpected(WebCore::ExceptionData { WebCore::ExceptionCode::NotAllowedError, "Digital credentials request is not allowed."_s }));
    };
    MESSAGE_CHECK_COMPLETION(m_sharedPreferencesForWebProcess.digitalCredentialsEnabled, notAllowed());
    MESSAGE_CHECK_COMPLETION(rawRequests.size() == requestData.requests.size(), notAllowed());
    MESSAGE_CHECK_COMPLETION(NetworkProcess::singleton().allowsWebPageProxyIdentifier(m_webProcessIdentifier, webPageProxyID), notAllowed());
    MESSAGE_CHECK_COMPLETION(NetworkProcess::singleton().allowsFirstPartyForCookies(m_webProcessIdentifier, WebCore::RegistrableDomain { requestData.topOrigin }), notAllowed());

    CONNECTION_RELEASE_LOG(Loading, "presentDigitalCredentialRequest: %zu requests", requestData.requests.size());

    // FIXME: Present the request once there is platform support.
    completionHandler(makeUnexpected(WebCore::ExceptionData { WebCore::ExceptionCode::NotSupportedError, "Digital credentials are not available in this app."_s }));
}
#endif

void NetworkConnectionToWebProcess::reserveDeferredFetchQuota(WebPageProxyIdentifier pageIdentifier, FrameIdentifier controlFrameIdentifier, IPC::Untrusted<WebCore::SecurityOriginData>&& untrustedReportingOrigin, uint64_t maximumQuota, bool isTopLevelControlFrame, uint64_t requestedBytes, CompletionHandler<void(std::optional<WebCore::DeferredFetchIdentifier>, uint64_t)>&& completionHandler)
{
    auto reportingOrigin = WTF::move(untrustedReportingOrigin).unsafeExtractWithoutValidation(IPC::UnvalidatedReason::NeedsReview);

    // The web process supplies the page and the control frame, so check the page is one this
    // connection is allowed to act for. The frame identifier itself cannot be validated here,
    // but it no longer grants anything: every reservation is drawn from that page's pools, so
    // inventing frame identifiers divides the page's quota rather than multiplying it.
    MESSAGE_CHECK_COMPLETION(NetworkProcess::singleton().allowsWebPageProxyIdentifier(m_webProcessIdentifier, pageIdentifier), completionHandler(std::nullopt, 0));

    auto [reservationIdentifier, availableBytes] = NetworkProcess::singleton().reserveDeferredFetchQuota(pageIdentifier, controlFrameIdentifier, reportingOrigin, maximumQuota, isTopLevelControlFrame, requestedBytes);
    if (reservationIdentifier)
        m_deferredFetchQuotaReservations.add(*reservationIdentifier);
    completionHandler(reservationIdentifier, availableBytes);
}

void NetworkConnectionToWebProcess::addDeferredFetch(WebCore::DeferredFetchIdentifier reservationIdentifier, NetworkResourceLoadParameters&& parameters)
{
    MESSAGE_CHECK(m_deferredFetchQuotaReservations.contains(reservationIdentifier));
    MESSAGE_CHECK(NetworkProcess::singleton().allowsFirstPartyForCookies(m_webProcessIdentifier, parameters.request.firstPartyForCookies()));

    // A blob body outlives the document that queued it, and the document revokes its blob
    // URLs on teardown, so hold a handle until the fetch is sent or discarded.
    retainBlobURLsForDeferredFetch(reservationIdentifier, parameters);

    m_deferredFetches.set(reservationIdentifier, makeUniqueWithoutFastMallocCheck<NetworkResourceLoadParameters>(WTF::move(parameters)));
}

void NetworkConnectionToWebProcess::retainBlobURLsForDeferredFetch(WebCore::DeferredFetchIdentifier reservationIdentifier, const NetworkResourceLoadParameters& parameters)
{
    CheckedPtr session = networkSession();
    if (!session)
        return;

    RefPtr body = parameters.request.httpBody();
    if (!body)
        return;

    auto topOrigin = parameters.topOrigin ? std::optional { parameters.topOrigin->data() } : std::nullopt;
    Vector<URL> blobURLs;
    for (auto& element : body->elements()) {
        if (auto* blobData = std::get_if<FormDataElement::EncodedBlobData>(&element.data)) {
            session->blobRegistry().registerBlobURLHandle(blobData->url, topOrigin);
            blobURLs.append(blobData->url);
        }
    }
    if (!blobURLs.isEmpty())
        m_deferredFetchBlobURLs.add(reservationIdentifier, WTF::move(blobURLs));
}

void NetworkConnectionToWebProcess::releaseBlobURLsForDeferredFetch(WebCore::DeferredFetchIdentifier reservationIdentifier, const NetworkResourceLoadParameters* parameters)
{
    auto blobURLs = m_deferredFetchBlobURLs.take(reservationIdentifier);
    if (blobURLs.isEmpty())
        return;

    CheckedPtr session = networkSession();
    if (!session)
        return;

    auto topOrigin = parameters && parameters->topOrigin ? std::optional { parameters->topOrigin->data() } : std::nullopt;
    for (size_t index = 0; index < blobURLs.size(); ++index) {
        auto url = blobURLs[index];
        session->blobRegistry().unregisterBlobURLHandle(url, topOrigin);
    }
}

void NetworkConnectionToWebProcess::sendDeferredFetch(WebCore::DeferredFetchIdentifier reservationIdentifier)
{
    auto parameters = m_deferredFetches.take(reservationIdentifier);
    if (!parameters)
        return;

    CONNECTION_RELEASE_LOG(Loading, "sendDeferredFetch: (reservationIdentifier=%" PRIu64 ")", reservationIdentifier.toUInt64());

    // The load is marked keepalive, so if this connection goes away while it is in flight the
    // network session takes it over. The blob handles can go once the load owns the body.
    scheduleResourceLoad(NetworkResourceLoadParameters { *parameters }, 0);
    releaseBlobURLsForDeferredFetch(reservationIdentifier, parameters.get());
    releaseDeferredFetchQuota(reservationIdentifier);
}

void NetworkConnectionToWebProcess::removeDeferredFetch(WebCore::DeferredFetchIdentifier reservationIdentifier)
{
    auto parameters = m_deferredFetches.take(reservationIdentifier);
    releaseBlobURLsForDeferredFetch(reservationIdentifier, parameters.get());
    releaseDeferredFetchQuota(reservationIdentifier);
}

void NetworkConnectionToWebProcess::sendAllDeferredFetches()
{
    // A document that goes away without deactivating, including when its process disappears,
    // still has to have its deferred fetches sent.
    auto deferredFetches = std::exchange(m_deferredFetches, { });
    for (auto& [reservationIdentifier, parameters] : deferredFetches) {
        CONNECTION_RELEASE_LOG(Loading, "sendAllDeferredFetches: (reservationIdentifier=%" PRIu64 ")", reservationIdentifier.toUInt64());
        scheduleResourceLoad(NetworkResourceLoadParameters { *parameters }, 0);
        releaseBlobURLsForDeferredFetch(reservationIdentifier, parameters.get());
    }
}

void NetworkConnectionToWebProcess::browsingContextRemoved(WebPageProxyIdentifier webPageProxyID, PageIdentifier webPageID, FrameIdentifier webFrameID)
{
    if (CheckedPtr session = NetworkProcess::singleton().networkSession(sessionID())) {
        if (auto* cache = session->cache())
            cache->browsingContextRemoved({ webPageProxyID, webPageID, webFrameID });
    }
    m_lastRootActivityCompletionCodesForTesting.remove(webPageID);
}

void NetworkConnectionToWebProcess::sendH2Ping(URL&& url, WebPageProxyIdentifier webPageProxyID, WebCore::PageIdentifier webPageID, WebCore::FrameIdentifier webFrameID, std::optional<NavigatingToAppBoundDomain> isNavigatingToAppBoundDomain, OptionSet<WebCore::AdvancedPrivacyProtections> advancedPrivacyProtections, CompletionHandler<void(std::expected<Seconds, ResourceError>&&)>&& completionHandler)
{
#if ENABLE(SERVER_PRECONNECT)
    CheckedPtr networkSession = this->networkSession();
    if (!networkSession)
        return completionHandler(makeUnexpected(internalError(url)));

    NetworkLoadParameters parameters;
    parameters.webPageProxyID = webPageProxyID;
    parameters.webPageID = webPageID;
    parameters.webFrameID = webFrameID;
    parameters.parentPID = legacyPresentingApplicationPID();
    parameters.shouldPreconnectOnly = PreconnectOnly::Yes;
    parameters.isNavigatingToAppBoundDomain = isNavigatingToAppBoundDomain;
    parameters.advancedPrivacyProtections = advancedPrivacyProtections;
    parameters.request = ResourceRequest { WTF::move(url) };

    auto pingURL = parameters.request.url();
    Ref task = PreconnectTask::create(*networkSession, WTF::move(parameters));
    task->setH2PingCallback(pingURL, WTF::move(completionHandler));
    task->start();
#else
    ASSERT_NOT_REACHED();
    completionHandler(makeUnexpected(internalError(url)));
#endif // ENABLE(SERVER_PRECONNECT)
}

void NetworkConnectionToWebProcess::preconnectTo(PreconnectRequest&& preconnectRequest)
{
    MESSAGE_CHECK(!preconnectRequest.request.httpBody());

    CONNECTION_RELEASE_LOG(Loading, "preconnectTo: (parentPID=%d, pageProxyID=%" PRIu64 ", webPageID=%" PRIu64 ", frameID=%" PRIu64 ", resourceID=%" PRIu64 ")", legacyPresentingApplicationPID(), preconnectRequest.webPageProxyID.toUInt64(), preconnectRequest.webPageID.toUInt64(), preconnectRequest.webFrameID.toUInt64(), preconnectRequest.preconnectionIdentifier ? preconnectRequest.preconnectionIdentifier->toUInt64() : 0);

    auto completionHandler = [this, protectedThis = Ref { *this }, preconnectionIdentifier = preconnectRequest.preconnectionIdentifier](const ResourceError& error) {
        if (preconnectionIdentifier)
            didFinishPreconnection(*preconnectionIdentifier, error);
    };

#if ENABLE(LEGACY_CUSTOM_PROTOCOL_MANAGER)
    if (RefPtr { NetworkProcess::singleton().supplement<LegacyCustomProtocolManager>() }->supportsScheme(preconnectRequest.request.url().protocol().toString())) {
        completionHandler(internalError(preconnectRequest.request.url()));
        return;
    }
#endif

#if ENABLE(SERVER_PRECONNECT)
    CheckedPtr session = networkSession();
    if (session && session->allowsServerPreconnect()) {
        NetworkLoadParameters parameters;
        parameters.webPageProxyID = preconnectRequest.webPageProxyID;
        parameters.webPageID = preconnectRequest.webPageID;
        parameters.webFrameID = preconnectRequest.webFrameID;
        parameters.parentPID = legacyPresentingApplicationPID();
        parameters.storedCredentialsPolicy = preconnectRequest.storedCredentialsPolicy;
        parameters.shouldPreconnectOnly = PreconnectOnly::Yes;
        parameters.isNavigatingToAppBoundDomain = preconnectRequest.isNavigatingToAppBoundDomain;
        parameters.advancedPrivacyProtections = preconnectRequest.advancedPrivacyProtections;
        parameters.request = WTF::move(preconnectRequest.request);

        Ref preconnectTask = PreconnectTask::create(*session, WTF::move(parameters));
        preconnectTask->start([completionHandler = WTF::move(completionHandler)] (const ResourceError& error, const WebCore::NetworkLoadMetrics&) {
            completionHandler(error);
        });
        return;
    }
#endif
    completionHandler(internalError(preconnectRequest.request.url()));
}

void NetworkConnectionToWebProcess::scheduleResourceLoad(IPC::CxxDecodedArgument<NetworkResourceLoadParameters>& loadParameters, uint64_t existingLoaderToResume)
{
    auto parameters = loadParameters.take();
    RELEASE_ASSERT(parameters);
    scheduleResourceLoad(WTF::move(*parameters), existingLoaderToResume);
}

void NetworkConnectionToWebProcess::didFinishPreconnection(WebCore::ResourceLoaderIdentifier preconnectionIdentifier, const ResourceError& error)
{
    if (!m_connection->isValid())
        return;

    m_connection->send(Messages::NetworkProcessConnection::DidFinishPreconnection(preconnectionIdentifier, error), 0);
}

NetworkStorageSession* NetworkConnectionToWebProcess::storageSession()
{
    return NetworkProcess::singleton().storageSession(m_sessionID);
}

void NetworkConnectionToWebProcess::removeStorageAccessForFrame(FrameIdentifier frameID, WebPageProxyIdentifier webPageProxyID)
{
    if (CheckedPtr storageSession = NetworkProcess::singleton().storageSession(m_sessionID))
        storageSession->removeStorageAccessForFrame(frameID, webPageProxyID);
}

void NetworkConnectionToWebProcess::hasCookiesForSwift(const RegistrableDomain& domain, uint64_t replyIdentifier)
{
    if (!networkSession())
        return WebResourceLoadStatisticsStore::completeStatisticsBoolReplyForSwift(replyIdentifier, false);
    CheckedRef { *storageSession() }->hasCookies(domain, [replyIdentifier](bool hasCookies) {
        WebResourceLoadStatisticsStore::completeStatisticsBoolReplyForSwift(replyIdentifier, hasCookies);
    });
}

void NetworkConnectionToWebProcess::cookiesEnabled(URL firstParty, URL url, std::optional<FrameIdentifier> frameID, WebPageProxyIdentifier webPageProxyID, BoolReply reply)
{
    auto completionHandler = reply.take();
    auto access = validateCookieAccess(IPC::MessageName::NetworkConnectionToWebProcess_CookiesEnabled, firstParty, url, false, webPageProxyID);
    MESSAGE_CHECK_COMPLETION(access != CookieAccess::Terminate, completionHandler(false));
    if (access != CookieAccess::Allow)
        return completionHandler(false);

    CheckedPtr networkStorageSession = storageSession();
    if (!networkStorageSession) {
        completionHandler(false);
        return;
    }

    networkStorageSession->addCookiesEnabledStateObserver(*this);
    completionHandler(networkStorageSession->cookiesEnabled(firstParty, url, frameID, webPageProxyID, NetworkProcess::singleton().shouldRelaxThirdPartyCookieBlockingForPage(webPageProxyID), NetworkSession::isResourceFromKnownCrossSiteTracker(firstParty, url)));
}

void NetworkConnectionToWebProcess::startDownload(DownloadID downloadID, const ResourceRequest& request, IPC::Untrusted<std::optional<WebCore::SecurityOriginData>>&& untrustedTopOrigin, std::optional<NavigatingToAppBoundDomain> isNavigatingToAppBoundDomain, OptionSet<WebCore::AdvancedPrivacyProtections> advancedPrivacyProtections, const String& suggestedName, FromDownloadAttribute fromDownloadAttribute, std::optional<WebCore::FrameIdentifier> frameID, std::optional<WebCore::PageIdentifier> pageID)
{
    auto topOrigin = WTF::move(untrustedTopOrigin).unsafeExtractWithoutValidation(IPC::UnvalidatedReason::NeedsReview);

    if (!consumeDownloadAuthorization(downloadID))
        return;

    if (!request.firstPartyForCookies().isEmpty())
        MESSAGE_CHECK(NetworkProcess::singleton().allowsFirstPartyForCookies(m_webProcessIdentifier, request.firstPartyForCookies()));

    protect(NetworkProcess::singleton().downloadManager())->startDownload(m_sessionID, downloadID, request, topOrigin, isNavigatingToAppBoundDomain, advancedPrivacyProtections, suggestedName, fromDownloadAttribute, frameID, pageID, webProcessIdentifier());
}

void NetworkConnectionToWebProcess::loadCancelledDownloadRedirectRequestInFrame(const WebCore::ResourceRequest& request, const WebCore::FrameIdentifier& frameID, const WebCore::PageIdentifier& pageID)
{
    m_connection->send(Messages::NetworkProcessConnection::LoadCancelledDownloadRedirectRequestInFrame(request, frameID, pageID), 0);
}

void NetworkConnectionToWebProcess::registerURLSchemesAsCORSEnabled(Vector<String>&& schemes)
{
    Ref registry = m_schemeRegistry;
    for (auto&& scheme : borrow(schemes))
        registry->registerURLSchemeAsCORSEnabled(connection(), WTF::move(scheme));
}

void NetworkConnectionToWebProcess::convertMainResourceLoadToDownload(std::optional<WebCore::ResourceLoaderIdentifier> mainResourceLoadIdentifier, DownloadID downloadID, const ResourceRequest& request, IPC::Untrusted<std::optional<WebCore::SecurityOriginData>>&& untrustedTopOrigin, const ResourceResponse& response, std::optional<NavigatingToAppBoundDomain> isNavigatingToAppBoundDomain)
{
    auto topOrigin = WTF::move(untrustedTopOrigin).unsafeExtractWithoutValidation(IPC::UnvalidatedReason::NeedsReview);

    RELEASE_ASSERT(RunLoop::isMain());

    if (!consumeDownloadAuthorization(downloadID))
        return;

    if (!request.firstPartyForCookies().isEmpty())
        MESSAGE_CHECK(NetworkProcess::singleton().allowsFirstPartyForCookies(m_webProcessIdentifier, request.firstPartyForCookies()));

    if (!mainResourceLoadIdentifier) {
        protect(NetworkProcess::singleton().downloadManager())->startDownload(m_sessionID, downloadID, request, topOrigin, isNavigatingToAppBoundDomain, { });
        return;
    }

    RefPtr loader = networkResourceLoader(*mainResourceLoadIdentifier);
    if (!loader) {
        // If we're trying to download a blob here loader can be null.
        return;
    }

    loader->convertToDownload(downloadID, request, response);
}

bool NetworkConnectionToWebProcess::shouldTreatAsSameSite(const URL& firstParty, const URL& url)
{
#if PLATFORM(COCOA) || USE(SOUP)
    if (SecurityPolicy::shouldInheritSecurityOriginFromOwner(url))
        return true;

    return RegistrableDomain(firstParty) == RegistrableDomain(url);
#else
    return true;
#endif
}

bool NetworkConnectionToWebProcess::hostsDomain(const RegistrableDomain& domain) const
{
    // A URL without a registrable domain, such as a file: URL, has no site to check.
    return !m_hostedDomains || domain.isEmpty() || m_hostedDomains->contains(domain);
}

void NetworkConnectionToWebProcess::cookiesForDOM(const URL& firstParty, const SameSiteInfo& sameSiteInfo, const URL& url, FrameIdentifier frameID, IncludeSecureCookies includeSecureCookies, WebPageProxyIdentifier webPageProxyID, CompletionHandler<void(String cookieString, bool secureCookiesAccessed)>&& completionHandler)
{
    auto access = validateCookieAccess(IPC::MessageName::NetworkConnectionToWebProcess_CookiesForDOM, firstParty, url, sameSiteInfo.isSameSite, webPageProxyID);
    MESSAGE_CHECK_COMPLETION(access != CookieAccess::Terminate, completionHandler({ }, false));
    if (access != CookieAccess::Allow)
        return completionHandler({ }, false);

    CheckedPtr networkStorageSession = storageSession();
    if (!networkStorageSession)
        return completionHandler({ }, false);
    auto result = networkStorageSession->cookiesForDOM(firstParty, sameSiteInfo, url, frameID, webPageProxyID, includeSecureCookies, ApplyTrackingPrevention::Yes, NetworkProcess::singleton().shouldRelaxThirdPartyCookieBlockingForPage(webPageProxyID), NetworkSession::isResourceFromKnownCrossSiteTracker(firstParty, url));
#if !RELEASE_LOG_DISABLED
    if (CheckedPtr session = networkSession()) {
        if (session->shouldLogCookieInformation())
            NetworkResourceLoader::logCookieInformation(*this, "NetworkConnectionToWebProcess::cookiesForDOM"_s, reinterpret_cast<const void*>(this), *networkStorageSession, firstParty, sameSiteInfo, url, emptyString(), frameID, webPageProxyID, std::nullopt);
    }
#endif
    completionHandler(WTF::move(result.first), result.second);
}

void NetworkConnectionToWebProcess::setCookiesFromDOM(const URL& firstParty, const SameSiteInfo& sameSiteInfo, const URL& url, FrameIdentifier frameID, const String& cookieString, RequiresScriptTrackingPrivacy requiresScriptTrackingPrivacy, WebPageProxyIdentifier webPageProxyID)
{
    auto access = validateCookieAccess(IPC::MessageName::NetworkConnectionToWebProcess_SetCookiesFromDOM, firstParty, url, sameSiteInfo.isSameSite, webPageProxyID);
    MESSAGE_CHECK(access != CookieAccess::Terminate);
    if (access != CookieAccess::Allow)
        return;

    CheckedPtr networkStorageSession = storageSession();
    if (!networkStorageSession)
        return;

    networkStorageSession->setCookiesFromDOM(firstParty, sameSiteInfo, url, frameID, webPageProxyID, ApplyTrackingPrevention::Yes, requiresScriptTrackingPrivacy, cookieString, NetworkProcess::singleton().shouldRelaxThirdPartyCookieBlockingForPage(webPageProxyID), NetworkSession::isResourceFromKnownCrossSiteTracker(firstParty, url));
#if !RELEASE_LOG_DISABLED
    if (CheckedPtr session = networkSession()) {
        if (session->shouldLogCookieInformation())
            NetworkResourceLoader::logCookieInformation(*this, "NetworkConnectionToWebProcess::setCookiesFromDOM"_s, reinterpret_cast<const void*>(this), *networkStorageSession, firstParty, sameSiteInfo, url, emptyString(), frameID, webPageProxyID, std::nullopt);
    }
#endif
}

// The only caller never passed frame, page or web page proxy identifiers, so relaxed third-party cookie blocking never applied here.
void NetworkConnectionToWebProcess::cookieRequestHeaderFieldValueDigest(const URL& firstParty, const SameSiteInfo& sameSiteInfo, const URL& url, IncludeSecureCookies includeSecureCookies, CompletionHandler<void(std::optional<SHA1::Digest>)>&& completionHandler)
{
    // Subresources are routinely cross-site. The reply is a salted digest, which shows whether url's cookies changed but not what they are.
    auto access = validateCookieAccess(IPC::MessageName::NetworkConnectionToWebProcess_CookieRequestHeaderFieldValueDigest, firstParty, url, sameSiteInfo.isSameSite, std::nullopt, AllowUnhostedURL::Yes);
    MESSAGE_CHECK_COMPLETION(access != CookieAccess::Terminate, completionHandler(std::nullopt));
    if (access != CookieAccess::Allow)
        return completionHandler(std::nullopt);

    CheckedPtr networkStorageSession = storageSession();
    if (!networkStorageSession)
        return completionHandler(std::nullopt);
    auto result = networkStorageSession->cookieRequestHeaderFieldValue(firstParty, sameSiteInfo, url, std::nullopt, std::nullopt, includeSecureCookies, ApplyTrackingPrevention::Yes, WebCore::ShouldRelaxThirdPartyCookieBlocking::No, NetworkSession::isResourceFromKnownCrossSiteTracker(firstParty, url));
    completionHandler(WebCore::computeCookieHeaderDigestForVary(result.first, NetworkProcess::singleton().cookieHeaderDigestSalt()));
}

void NetworkConnectionToWebProcess::getRawCookies(const URL& firstParty, const SameSiteInfo& sameSiteInfo, const URL& url, std::optional<FrameIdentifier> frameID, std::optional<WebPageProxyIdentifier> webPageProxyID, CompletionHandler<void(Vector<WebCore::Cookie>&&)>&& completionHandler)
{
    auto access = validateCookieAccess(IPC::MessageName::NetworkConnectionToWebProcess_GetRawCookies, firstParty, url, sameSiteInfo.isSameSite, webPageProxyID);
    MESSAGE_CHECK_COMPLETION(access != CookieAccess::Terminate, completionHandler({ }));
    if (access != CookieAccess::Allow)
        return completionHandler({ });

    CheckedPtr networkStorageSession = storageSession();
    if (!networkStorageSession)
        return completionHandler({ });
    Vector<WebCore::Cookie> result;
    networkStorageSession->getRawCookies(firstParty, sameSiteInfo, url, frameID, webPageProxyID, ApplyTrackingPrevention::Yes, NetworkProcess::singleton().shouldRelaxThirdPartyCookieBlockingForPage(webPageProxyID), result);
    completionHandler(WTF::move(result));
}

void NetworkConnectionToWebProcess::setRawCookie(const URL& firstParty, const URL& url, const WebCore::Cookie& cookie, ShouldPartitionCookie shouldPartitionCookie)
{
    auto access = validateCookieAccess(IPC::MessageName::NetworkConnectionToWebProcess_SetRawCookie, firstParty, url, false, std::nullopt);
    MESSAGE_CHECK(access != CookieAccess::Terminate);
    MESSAGE_CHECK(RegistrableDomain::uncheckedCreateFromHost(cookie.domain).matches(firstParty));
    MESSAGE_CHECK(RegistrableDomain(url).matches(firstParty));
    if (access != CookieAccess::Allow)
        return;

    CheckedPtr networkStorageSession = storageSession();
    if (!networkStorageSession)
        return;

#if ENABLE(OPT_IN_PARTITIONED_COOKIES)
    networkStorageSession->setCookie(firstParty, cookie, shouldPartitionCookie);
#else
    UNUSED_PARAM(firstParty);
    UNUSED_PARAM(shouldPartitionCookie);
    networkStorageSession->setCookie(cookie, url, firstParty);
#endif
}

void NetworkConnectionToWebProcess::deleteCookie(const URL& firstParty, const URL& url, const String& cookieName, CompletionHandler<void()>&& completionHandler)
{
    MESSAGE_CHECK_COMPLETION(!firstParty.isEmpty() && firstParty.isValid(), completionHandler());
    MESSAGE_CHECK_COMPLETION(!url.isEmpty() && url.isValid(), completionHandler());
    MESSAGE_CHECK_COMPLETION(!cookieName.isEmpty(), completionHandler());
    auto access = validateCookieAccess(IPC::MessageName::NetworkConnectionToWebProcess_DeleteCookie, firstParty, url, false, std::nullopt);
    MESSAGE_CHECK_COMPLETION(access != CookieAccess::Terminate, completionHandler());
    if (access != CookieAccess::Allow)
        return completionHandler();

    CheckedPtr networkStorageSession = storageSession();
    if (!networkStorageSession)
        return completionHandler();
    networkStorageSession->deleteCookie(firstParty, url, cookieName, WTF::move(completionHandler));
}

void NetworkConnectionToWebProcess::cookiesForDOMAsync(const URL& firstParty, const SameSiteInfo& sameSiteInfo, const URL& url, std::optional<WebCore::FrameIdentifier> frameID, IncludeSecureCookies includeSecureCookies, WebCore::CookieStoreGetOptions&& options, std::optional<WebPageProxyIdentifier> webPageProxyID, CompletionHandler<void(std::optional<Vector<WebCore::Cookie>>&&)>&& completionHandler)
{
    auto access = validateCookieAccess(IPC::MessageName::NetworkConnectionToWebProcess_CookiesForDOMAsync, firstParty, url, sameSiteInfo.isSameSite, webPageProxyID);
    MESSAGE_CHECK_COMPLETION(access != CookieAccess::Terminate, completionHandler(std::nullopt));
    if (access != CookieAccess::Allow)
        return completionHandler(std::nullopt);

    CheckedPtr networkStorageSession = storageSession();
    if (!networkStorageSession)
        return completionHandler(std::nullopt);
    auto result = networkStorageSession->cookiesForDOMAsVector(firstParty, sameSiteInfo, url, frameID, webPageProxyID, includeSecureCookies, ApplyTrackingPrevention::Yes, NetworkProcess::singleton().shouldRelaxThirdPartyCookieBlockingForPage(webPageProxyID), NetworkSession::isResourceFromKnownCrossSiteTracker(firstParty, url), WTF::move(options));
#if !RELEASE_LOG_DISABLED
    if (CheckedPtr session = networkSession()) {
        if (session->shouldLogCookieInformation())
            NetworkResourceLoader::logCookieInformation(*this, "NetworkConnectionToWebProcess::cookiesForDOMAsync"_s, reinterpret_cast<const void*>(this), *networkStorageSession, firstParty, sameSiteInfo, url, emptyString(), frameID, webPageProxyID, std::nullopt);
    }
#endif
    completionHandler(WTF::move(result));
}

void NetworkConnectionToWebProcess::setCookieFromDOMAsync(const URL& firstParty, const SameSiteInfo& sameSiteInfo, const URL& url, std::optional<FrameIdentifier> frameID, WebCore::Cookie&& cookie, RequiresScriptTrackingPrivacy requiresScriptTrackingPrivacy, std::optional<WebPageProxyIdentifier> webPageProxyID, CompletionHandler<void(bool)>&& completionHandler)
{
    auto access = validateCookieAccess(IPC::MessageName::NetworkConnectionToWebProcess_SetCookieFromDOMAsync, firstParty, url, sameSiteInfo.isSameSite, webPageProxyID);
    MESSAGE_CHECK_COMPLETION(access != CookieAccess::Terminate, completionHandler(false));
    if (access != CookieAccess::Allow)
        return completionHandler(false);

    CheckedPtr networkStorageSession = storageSession();
    if (!networkStorageSession)
        return completionHandler(false);

    auto result = networkStorageSession->setCookieFromDOM(firstParty, sameSiteInfo, url, frameID, webPageProxyID, ApplyTrackingPrevention::Yes, requiresScriptTrackingPrivacy, cookie, NetworkProcess::singleton().shouldRelaxThirdPartyCookieBlockingForPage(webPageProxyID), NetworkSession::isResourceFromKnownCrossSiteTracker(firstParty, url));
#if !RELEASE_LOG_DISABLED
    if (CheckedPtr session = networkSession()) {
        if (session->shouldLogCookieInformation())
            NetworkResourceLoader::logCookieInformation(*this, "NetworkConnectionToWebProcess::setCookiesFromDOMAsync"_s, reinterpret_cast<const void*>(this), *networkStorageSession, firstParty, sameSiteInfo, url, emptyString(), frameID, webPageProxyID, std::nullopt);
    }
#endif
    completionHandler(result);
}

// Replies std::nullopt rather than an empty vector on failure, so that WebCookieCache does not cache it as "no cookies".
void NetworkConnectionToWebProcess::domCookiesForHost(const URL& url, CompletionHandler<void(std::optional<Vector<WebCore::Cookie>>&&)>&& completionHandler)
{
    MESSAGE_CHECK_COMPLETION(!url.host().isNull(), completionHandler(std::nullopt));
    auto access = validateCookieAccess(IPC::MessageName::NetworkConnectionToWebProcess_DomCookiesForHost, url, url, false, std::nullopt);
    if (access != CookieAccess::Allow || RegistrableDomain(url).isEmpty())
        return completionHandler(std::nullopt);

    CheckedPtr networkStorageSession = storageSession();
    if (!networkStorageSession)
        return completionHandler(std::nullopt);

    completionHandler(networkStorageSession->domCookiesForHost(url));
}

#if HAVE(COOKIE_CHANGE_LISTENER_API)

void NetworkConnectionToWebProcess::subscribeToCookieChangeNotifications(const URL& url, const URL& firstParty, WebCore::FrameIdentifier frameID, WebPageProxyIdentifier webPageProxyID, CompletionHandler<void(bool)>&& completionHandler)
{
    auto access = validateCookieAccess(IPC::MessageName::NetworkConnectionToWebProcess_SubscribeToCookieChangeNotifications, firstParty, url, false, webPageProxyID);
    MESSAGE_CHECK_COMPLETION(access != CookieAccess::Terminate, completionHandler(false));
    if (access != CookieAccess::Allow)
        return completionHandler({ });

    auto host = url.host().toString();
    MESSAGE_CHECK_COMPLETION(!host.isNull(), completionHandler(false));

    bool startedListening = false;
    if (CheckedPtr networkStorageSession = storageSession())
        startedListening = networkStorageSession->startListeningForCookieChangeNotifications(*this, url, firstParty, frameID, webPageProxyID, NetworkProcess::singleton().shouldRelaxThirdPartyCookieBlockingForPage(webPageProxyID), NetworkSession::isResourceFromKnownCrossSiteTracker(firstParty, url));

    if (startedListening)
        m_hostsWithCookieListeners.add(host);
    completionHandler(startedListening);
}

void NetworkConnectionToWebProcess::unsubscribeFromCookieChangeNotifications(const String& host)
{
    MESSAGE_CHECK(!host.isNull());

    bool removed = m_hostsWithCookieListeners.remove(host);
    ASSERT_UNUSED(removed, removed);

    if (CheckedPtr networkStorageSession = storageSession())
        networkStorageSession->stopListeningForCookieChangeNotifications(*this, HashSet<String> { host });
}

void NetworkConnectionToWebProcess::cookiesAdded(const String& host, const Vector<WebCore::Cookie>& cookies)
{
    m_connection->send(Messages::NetworkProcessConnection::CookiesAdded(host, cookies), 0);
}

void NetworkConnectionToWebProcess::cookiesDeleted(const String& host, const Vector<WebCore::Cookie>& cookies)
{
    m_connection->send(Messages::NetworkProcessConnection::CookiesDeleted(host, cookies), 0);
}

void NetworkConnectionToWebProcess::allCookiesDeleted()
{
    m_connection->send(Messages::NetworkProcessConnection::AllCookiesDeleted(), 0);
}

#endif

void NetworkConnectionToWebProcess::startListeningForStorageAccessPermissionChanges(WebResourceLoadStatisticsStore& resourceLoadStatistics, RegistrableDomain&& topFrameDomain, RegistrableDomain&& subFrameDomain)
{
    resourceLoadStatistics.startListeningForStorageAccessPermissionChanges(*this, WTF::move(topFrameDomain), WTF::move(subFrameDomain));
}

void NetworkConnectionToWebProcess::stopListeningForStorageAccessPermissionChanges(WebResourceLoadStatisticsStore& resourceLoadStatistics, RegistrableDomain&& topFrameDomain, RegistrableDomain&& subFrameDomain)
{
    resourceLoadStatistics.stopListeningForStorageAccessPermissionChanges(*this, WTF::move(topFrameDomain), WTF::move(subFrameDomain));
}

void NetworkConnectionToWebProcess::storageAccessPermissionChanged(const RegistrableDomain& topFrameDomain, const RegistrableDomain& subFrameDomain)
{
    m_connection->send(Messages::NetworkProcessConnection::StorageAccessPermissionChanged(topFrameDomain, subFrameDomain), 0);
}

void NetworkConnectionToWebProcess::broadcastConsoleMessage(JSC::MessageSource source, JSC::MessageLevel level, const String& message)
{
    m_connection->send(Messages::NetworkProcessConnection::BroadcastConsoleMessage(source, level, message), 0);
}

static bool shouldCheckBlobFileAccess()
{
#if PLATFORM(COCOA)
    return WTF::linkedOnOrAfterSDKWithBehavior(SDKAlignedBehavior::BlobFileAccessEnforcement) && !Quirks::shouldDisableBlobFileAccessEnforcement();
#else
    return true;
#endif
}

// FIXME: (rdar://176402219) The web process should not send file paths to the network process. File paths should come from the UI process.
void NetworkConnectionToWebProcess::registerInternalFileBlobURL(const URL& url, const String& path, const String& replacementPath, SandboxExtension::Handle&& extensionHandle, const String& contentType)
{
    MESSAGE_CHECK(!url.isEmpty());

    CheckedPtr session = networkSession();
    if (!session)
        return;
    if (blobFileAccessEnforcementEnabled() && shouldCheckBlobFileAccess())
        MESSAGE_CHECK(isFilePathAllowed(path));

#if PLATFORM(COCOA)
    // FIXME: Promote to MESSAGE_CHECK.
    if (!replacementPath.isEmpty() && !isFilePathAllowed(replacementPath)) {
        RELEASE_LOG_FAULT(Loading, "NetworkConnectionToWebProcess::registerInternalFileBlobURL replacementPath is not allowed");
        return;
    }
#else
    MESSAGE_CHECK(replacementPath.isEmpty() || isFilePathAllowed(replacementPath));
#endif

    m_blobURLs.add({ url, std::nullopt });
    session->blobRegistry().registerInternalFileBlobURL(url, BlobDataFileReferenceWithSandboxExtension::create(path, replacementPath, SandboxExtension::create(WTF::move(extensionHandle))), contentType);
}

void NetworkConnectionToWebProcess::registerInternalBlobURL(const URL& url, Vector<BlobPart>&& blobParts, const String& contentType)
{
    MESSAGE_CHECK(!url.isEmpty());
    CheckedPtr session = networkSession();
    if (!session)
        return;

    m_blobURLs.add({ url, std::nullopt });
    session->blobRegistry().registerInternalBlobURL(url, WTF::move(blobParts), contentType);
}

void NetworkConnectionToWebProcess::registerBlobURL(const URL& url, const URL& srcURL, PolicyContainer&& policyContainer, IPC::Untrusted<std::optional<WebCore::SecurityOriginData>>&& untrustedTopOrigin)
{
    MESSAGE_CHECK(!url.isEmpty());
    auto topOrigin = WTF::move(untrustedTopOrigin).unsafeExtractWithoutValidation(IPC::UnvalidatedReason::NeedsReview);

    CheckedPtr session = networkSession();
    if (!session)
        return;

    m_blobURLs.add({ url, topOrigin });
    session->blobRegistry().registerBlobURL(url, srcURL, WTF::move(policyContainer), topOrigin);
}

void NetworkConnectionToWebProcess::registerInternalBlobURLOptionallyFileBacked(URL&& url, URL&& srcURL, const String& fileBackedPath, String&& contentType)
{
    MESSAGE_CHECK(!url.isEmpty() && !srcURL.isEmpty() && !fileBackedPath.isEmpty());
    CheckedPtr session = networkSession();
    if (!session)
        return;

    RefPtr<BlobDataFileReference> file;
    if (!blobFileAccessEnforcementEnabled() || !shouldCheckBlobFileAccess() || isFilePathAllowed(fileBackedPath))
        file = BlobDataFileReferenceWithSandboxExtension::create(fileBackedPath);
    else if (!session->blobRegistry().blobDataFromURL(srcURL)) {
        CONNECTION_RELEASE_LOG_ERROR(Loading, "registerInternalBlobURLOptionallyFileBacked: refusing to back a blob with a file path this process is not allowed, and srcURL is not registered");
        return;
    }

    m_blobURLs.add({ url, std::nullopt });
    session->blobRegistry().registerInternalBlobURLOptionallyFileBacked(url, srcURL, WTF::move(file), contentType, { });
}

void NetworkConnectionToWebProcess::registerInternalBlobURLForSlice(const URL& url, const URL& srcURL, int64_t start, int64_t end, const String& contentType)
{
    MESSAGE_CHECK(!url.isEmpty());
    CheckedPtr session = networkSession();
    if (!session)
        return;

    m_blobURLs.add({ url, std::nullopt });
    session->blobRegistry().registerInternalBlobURLForSlice(url, srcURL, start, end, contentType);
}

void NetworkConnectionToWebProcess::unregisterBlobURL(const URL& url, IPC::Untrusted<std::optional<WebCore::SecurityOriginData>>&& untrustedTopOrigin)
{
    MESSAGE_CHECK(!url.isEmpty());
    auto topOrigin = WTF::move(untrustedTopOrigin).unsafeExtractWithoutValidation(IPC::UnvalidatedReason::NeedsReview);

    CheckedPtr session = networkSession();
    if (!session)
        return;

    m_blobURLs.remove({ url, topOrigin });
    session->blobRegistry().unregisterBlobURL(url, topOrigin);
}

void NetworkConnectionToWebProcess::registerBlobURLHandle(const URL& url, IPC::Untrusted<std::optional<WebCore::SecurityOriginData>>&& untrustedTopOrigin)
{
    MESSAGE_CHECK(!url.isEmpty());
    auto topOrigin = WTF::move(untrustedTopOrigin).unsafeExtractWithoutValidation(IPC::UnvalidatedReason::NeedsReview);

    CheckedPtr session = networkSession();
    if (!session)
        return;

    m_blobURLHandles.add({ url, topOrigin });
    session->blobRegistry().registerBlobURLHandle(url, topOrigin);
}

void NetworkConnectionToWebProcess::unregisterBlobURLHandle(const URL& url, IPC::Untrusted<std::optional<WebCore::SecurityOriginData>>&& untrustedTopOrigin)
{
    MESSAGE_CHECK(!url.isEmpty());
    auto topOrigin = WTF::move(untrustedTopOrigin).unsafeExtractWithoutValidation(IPC::UnvalidatedReason::NeedsReview);

    CheckedPtr session = networkSession();
    if (!session)
        return;

    m_blobURLHandles.remove({ url, topOrigin });
    session->blobRegistry().unregisterBlobURLHandle(url, topOrigin);
}

CompletionHandlerCallingScope NetworkConnectionToWebProcess::retainBlobURLsWhileMessageIsInFlight(const Vector<URL>& blobURLs)
{
    CheckedPtr session = networkSession();
    if (!session || blobURLs.isEmpty())
        return { };

    Vector<URL> retainedBlobURLs;
    for (auto& url : borrow(blobURLs)) {
        if (!ownsBlobURL(url) || !session->blobRegistry().blobDataFromURL(url))
            continue;
        session->blobRegistry().registerBlobURLHandle(url, std::nullopt);
        retainedBlobURLs.append(url);
    }
    if (retainedBlobURLs.isEmpty())
        return { };

    return CompletionHandlerCallingScope { [sessionID = m_sessionID, retainedBlobURLs = WTF::move(retainedBlobURLs)] {
        CheckedPtr session = NetworkProcess::singleton().networkSession(sessionID);
        if (!session)
            return;
        for (auto& url : borrow(retainedBlobURLs))
            session->blobRegistry().unregisterBlobURLHandle(url, std::nullopt);
    } };
}

void NetworkConnectionToWebProcess::blobType(const URL& url, CompletionHandler<void(String)>&& completionHandler)
{
    CheckedPtr session = networkSession();
    completionHandler(session ? session->blobRegistry().blobType(url) : emptyString());
}

void NetworkConnectionToWebProcess::blobSize(const URL& url, CompletionHandler<void(uint64_t)>&& completionHandler)
{
    CheckedPtr session = networkSession();
    completionHandler(session ? session->blobRegistry().blobSize(url) : 0);
}

void NetworkConnectionToWebProcess::writeBlobsToTemporaryFilesForIndexedDB(const Vector<String>& blobURLs, CompletionHandler<void(Vector<String>&&)>&& completionHandler)
{
    CheckedPtr session = networkSession();
    if (!session)
        return completionHandler({ });

    MESSAGE_CHECK_COMPLETION(!session->sessionID().isEphemeral(), completionHandler({ }));

    Vector<Ref<BlobDataFileReference>> fileReferences;
    for (auto& url : borrow(blobURLs))
        fileReferences.appendVector(session->blobRegistry().filesInBlob({ { }, url }));

    for (auto& file : borrow(fileReferences))
        file->prepareForFileAccess();

    session->blobRegistry().writeBlobsToTemporaryFilesForIndexedDB(blobURLs, [this, protectedThis = Ref { *this }, fileReferences = WTF::move(fileReferences), completionHandler = WTF::move(completionHandler)](Vector<String>&& filePaths) mutable {
        for (auto& file : borrow(fileReferences))
            file->revokeFileAccess();

        if (CheckedPtr session = networkSession())
            session->storageManager().registerTemporaryBlobFilePaths(Ref { m_connection }, filePaths);

        // Web process might create Blob with these files during index key generation.
        for (auto& path : borrow(filePaths))
            allowAccessToFile(path);

        completionHandler(WTF::move(filePaths));
    });
}

void NetworkConnectionToWebProcess::generalStoragePathForTesting(CompletionHandler<void(String&&)>&& completion)
{
    CheckedPtr session = networkSession();
    if (!session)
        return completion({ });
    completion(String { session->storageManager().path() });
}

WebResourceLoadStatisticsStore* NetworkConnectionToWebProcess::resourceLoadStatisticsForSwift()
{
    // A raw pointer: resourceLoadStatistics() is LIFETIME_BOUND (1ff0ae5668a8), and a CheckedPtr local would be the owner it is bound to.
    // The store belongs to the session, which this connection's session ID keeps alive for the call.
    NetworkSession* networkSession = this->networkSession();
    return networkSession ? networkSession->resourceLoadStatistics() : nullptr;
}

// NetworkConnectionToWebProcess.swift's loginStatusTimeToLiveAuthentication() returns this value as a literal.
static_assert(WebCore::LoginStatus::TimeToLiveAuthentication == 30_s);

// NetworkConnectionToWebProcess.swift's networkConnectionIsValidIdentifier() spells isValidIdentifier() as neither 0 nor
// UInt64.max.
static_assert(!ObjectIdentifierGenericBase::isValidIdentifier(0));
static_assert(ObjectIdentifierGenericBase::isValidIdentifier(1));
static_assert(ObjectIdentifierGenericBase::isValidIdentifier(std::numeric_limits<uint64_t>::max() - 1));
static_assert(!ObjectIdentifierGenericBase::isValidIdentifier(std::numeric_limits<uint64_t>::max()));

// NetworkConnectionToWebProcess.swift's findRootNetworkActivity() and findNetworkActivityTracker() return notFound as
// Int(bitPattern: UInt.max).
static_assert(notFound == std::numeric_limits<size_t>::max());

WebCore::LoginStatusAuthenticationType NetworkConnectionToWebProcess::unmanagedLoginStatusAuthenticationType()
{
    return WebCore::LoginStatusAuthenticationType::Unmanaged;
}

std::optional<NetworkActivityTracker> NetworkConnectionToWebProcess::startTrackingResourceLoad(PageIdentifier pageID, WebCore::ResourceLoaderIdentifier resourceID, bool isTopResource)
{
    if (m_sessionID.isEphemeral())
        return std::nullopt;

    // Either get the existing root activity tracker for this page or create a
    // new one if this is the main resource.

    size_t rootActivityIndex;
    if (isTopResource) {
        // If we're loading a page from the top, make sure any tracking of
        // previous activity for this page is stopped.

        stopAllNetworkActivityTrackingForPage(pageID);

        rootActivityIndex = m_networkActivityTrackers.size();
        m_networkActivityTrackers.constructAndAppend(pageID);
        m_networkActivityTrackers[rootActivityIndex].networkActivity.start();

#if HAVE(NW_ACTIVITY)
        ASSERT(m_networkActivityTrackers[rootActivityIndex].networkActivity.getPlatformObject());
#endif
    } else {
        rootActivityIndex = findRootNetworkActivity(pageID);

        // This could happen if the Networking process crashes, taking its
        // previous state with it.
        if (rootActivityIndex == notFound)
            return std::nullopt;

#if HAVE(NW_ACTIVITY)
        ASSERT(m_networkActivityTrackers[rootActivityIndex].networkActivity.getPlatformObject());
#endif
    }

    // Create a tracker for the loading of the new resource, setting the root
    // activity tracker as its parent.

    size_t newActivityIndex = m_networkActivityTrackers.size();
    m_networkActivityTrackers.constructAndAppend(pageID, resourceID);
#if HAVE(NW_ACTIVITY)
    ASSERT(m_networkActivityTrackers[newActivityIndex].networkActivity.getPlatformObject());
#endif

    Borrow borrowedActivityTrackers = m_networkActivityTrackers;
    auto& newActivityTracker = borrowedActivityTrackers[newActivityIndex];
    newActivityTracker.networkActivity.setParent(m_networkActivityTrackers[rootActivityIndex].networkActivity);
    newActivityTracker.networkActivity.start();
    newActivityTracker.isTopResource = isTopResource;

    return newActivityTracker.networkActivity;
}

auto NetworkConnectionToWebProcess::lastRootActivityCompletionCodeForTesting(PageIdentifier pageID) const -> std::optional<NetworkActivityTracker::CompletionCode>
{
    auto it = m_lastRootActivityCompletionCodesForTesting.find(pageID);
    if (it == m_lastRootActivityCompletionCodesForTesting.end())
        return std::nullopt;
    return it->value;
}

void NetworkConnectionToWebProcess::establishSharedWorkerContextConnection(WebPageProxyIdentifier, IPC::Untrusted<WebCore::Site>&& untrustedSite, WebCore::CrossOriginEmbedderPolicyValue crossOriginEmbedderPolicy, CompletionHandler<void()>&& completionHandler)
{
    auto site = WTF::move(untrustedSite).unsafeExtractWithoutValidation(IPC::UnvalidatedReason::NeedsReview);

    CONNECTION_RELEASE_LOG(SharedWorker, "establishSharedWorkerContextConnection:");
    if (CheckedPtr session = networkSession()) {
        MESSAGE_CHECK_COMPLETION(protect(NetworkProcess::singleton())->allowsFirstPartyForCookies(webProcessIdentifier(), site.domain()), completionHandler());
        if (CheckedPtr swServer = session->sharedWorkerServer())
            m_sharedWorkerContextConnection = WebSharedWorkerServerToContextConnection::create(*this, WTF::move(site), *swServer, crossOriginEmbedderPolicy);
    }
    completionHandler();
}

void NetworkConnectionToWebProcess::establishSharedWorkerServerConnection()
{
    if (m_sharedWorkerConnection)
        return;

    CheckedPtr session = networkSession();
    if (!session)
        return;

    CONNECTION_RELEASE_LOG(SharedWorker, "establishSharedWorkerServerConnection:");

    CheckedRef server = session->ensureSharedWorkerServer();
    auto connection = WebSharedWorkerServerConnection::create(server.get(), m_connection.get(), m_webProcessIdentifier);

    m_sharedWorkerConnection = connection;
    server->addConnection(WTF::move(connection));
}

void NetworkConnectionToWebProcess::unregisterSharedWorkerConnection()
{
    CONNECTION_RELEASE_LOG(SharedWorker, "unregisterSharedWorkerConnection:");
    if (RefPtr connection = m_sharedWorkerConnection.get()) {
        if (CheckedPtr server = connection->server())
            server->removeConnection(m_sharedWorkerConnection->webProcessIdentifier());
    }
}

WebSharedWorkerServerConnection* NetworkConnectionToWebProcess::sharedWorkerConnection()
{
    if (!m_sharedWorkerConnection)
        establishSharedWorkerServerConnection();
    return m_sharedWorkerConnection.get();
}

WebSWServerConnection* NetworkConnectionToWebProcess::swConnection()
{
    if (!m_swConnection)
        establishSWServerConnection();
    return m_swConnection.get();
}

void NetworkConnectionToWebProcess::createNewMessagePortChannel(const MessagePortIdentifier& port1, const MessagePortIdentifier& port2)
{
    // Both ports clearly should originate from this web process.
    MESSAGE_CHECK(port1.processIdentifier == m_webProcessIdentifier);
    MESSAGE_CHECK(port2.processIdentifier == m_webProcessIdentifier);

    m_processEntangledPorts.add(port1);
    m_processEntangledPorts.add(port2);
    protect(NetworkProcess::singleton().messagePortChannelRegistry())->didCreateMessagePortChannel(port1, port2);
}

void NetworkConnectionToWebProcess::entangleLocalPortInThisProcessToRemote(const MessagePortIdentifier& local, const MessagePortIdentifier& remote)
{
    CheckedRef registry = NetworkProcess::singleton().messagePortChannelRegistry();

    // A MessageChannel created on a stopped ScriptExecutionContext skips the CreateNewMessagePortChannel
    // IPC, but still sends Disentangle/Entangle for the ensuing transfer.
    // Allow a missing channel here, as there's no state to protect or verify.
    RefPtr channel = registry->existingChannelContainingPort(local);
    if (!channel)
        return;

    // Ports can be transferred to another process (cross origin) or within the same process.
    // Even in same process transfers they can be disentangled before being reentangled.
    // Allow for either case here.
    MESSAGE_CHECK(registry->claimPendingTransferDestination(local, m_webProcessIdentifier)
        || registry->claimPendingTransferOrigin(local, m_webProcessIdentifier));

    MESSAGE_CHECK(channel->includesPort(remote));

    // The local port must currently be in transit (no current owner).
    MESSAGE_CHECK(!channel->processForPort(local));

    m_processEntangledPorts.add(local);
    registry->didEntangleLocalToRemote(local, remote, m_webProcessIdentifier);

    if (channel->hasAnyMessagesPendingOrInFlight())
        m_connection->send(Messages::NetworkProcessConnection::MessagesAvailableForPort(local), 0);
}

void NetworkConnectionToWebProcess::messagePortDisentangled(const MessagePortIdentifier& port)
{
    CheckedRef registry = NetworkProcess::singleton().messagePortChannelRegistry();
    RefPtr channel = registry->existingChannelContainingPort(port);
    if (channel)
        MESSAGE_CHECK(channel->processForPort(port) == m_webProcessIdentifier);

    m_processEntangledPorts.remove(port);
    registry->didDisentangleMessagePort(port);

    // Record that this process is the legitimate origin for any subsequent message that carries this port.
    if (channel)
        registry->recordPendingTransferOrigin(port, m_webProcessIdentifier);
}

void NetworkConnectionToWebProcess::messagePortClosed(const MessagePortIdentifier& port)
{
    CheckedRef registry = NetworkProcess::singleton().messagePortChannelRegistry();
    if (RefPtr channel = registry->existingChannelContainingPort(port))
        MESSAGE_CHECK(channel->processForPort(port) == m_webProcessIdentifier);

    m_processEntangledPorts.remove(port);
    registry->didCloseMessagePort(port, MessagePortStatus::Closed);
}

MessageBatchIdentifier NetworkConnectionToWebProcess::nextMessageBatchIdentifier(CompletionHandler<void()>&& deliveryCallback)
{
    auto identifier = MessageBatchIdentifier::generate();
    ASSERT(!m_messageBatchDeliveryCompletionHandlers.contains(identifier));
    m_messageBatchDeliveryCompletionHandlers.add(identifier, WTF::move(deliveryCallback));
    return identifier;
}

void NetworkConnectionToWebProcess::takeAllMessagesForPort(const MessagePortIdentifier& port, CompletionHandler<void(Vector<MessageWithMessagePorts>&&, std::optional<MessageBatchIdentifier>)>&& callback)
{
    CheckedRef registry = NetworkProcess::singleton().messagePortChannelRegistry();
    RefPtr channel = registry->existingChannelContainingPort(port);

    // The channel may have been closed, or the port may have been disentangled (e.g. mid-transfer to
    // another process), concurrently with this request. This commonly happens while a worker process is
    // being torn down and relaunched, when a takeAllMessagesForPort() may have already been dispatched
    // from a worker thread. Such races are benign, so return no messages rather than treating the
    // message as invalid and terminating the sending WebContent process.
    std::optional<WebCore::ProcessIdentifier> entangledProcess;
    if (channel)
        entangledProcess = channel->processForPort(port);
    if (!entangledProcess)
        return callback({ }, std::nullopt);

    // A WebContent process may only receive messages for ports entangled to it. A request for a port
    // currently entangled to a *different* process indicates a misbehaving process and is treated as invalid.
    MESSAGE_CHECK_COMPLETION(*entangledProcess == m_webProcessIdentifier, callback({ }, std::nullopt));

    registry->takeAllMessagesForPort(port, [this, protectedThis = Ref { *this }, callback = WTF::move(callback)](Vector<MessageWithMessagePorts>&& messages, CompletionHandler<void()>&& deliveryCallback) mutable {
        // Now that the receiving process has been authenticated and is about to take possession,
        // record the destination for any ports being transferred so the receiver can entangle them.
        CheckedRef registry = NetworkProcess::singleton().messagePortChannelRegistry();
        Vector<WebCore::ImageBufferTransferIdentifier> transferIdentifiers;
        for (auto& message : borrow(messages)) {
            for (auto& transferredPort : borrow(message.transferredPorts))
                registry->recordPendingTransferDestination(transferredPort.first, m_webProcessIdentifier);
            if (RefPtr serializedValue = message.message)
                transferIdentifiers.appendVector(serializedValue->transferredImageBufferIdentifiers());
        }

        // This process brokers the handover but has no GPU process connection, so the UI process
        // performs it. Not waited for: the recipient can claim the buffers either way, since they
        // were deposited before being sent.
        if (!transferIdentifiers.isEmpty())
            protect(NetworkProcess::singleton().parentProcessConnection())->send(Messages::NetworkProcessProxy::HandOverTransferredImageBuffers(WTF::move(transferIdentifiers), m_webProcessIdentifier), 0);

        callback(WTF::move(messages), nextMessageBatchIdentifier(WTF::move(deliveryCallback)));
    });
}

void NetworkConnectionToWebProcess::postMessageToRemote(MessageWithMessagePorts&& message, const MessagePortIdentifier& port, Vector<URL>&& blobURLs)
{
    CheckedRef registry = NetworkProcess::singleton().messagePortChannelRegistry();
    RefPtr channel = registry->existingChannelContainingPort(port);
    if (!channel)
        return;

    // The caller must own at least one port belonging to this channel.
    auto otherPort = (channel->port1() == port) ? channel->port2() : channel->port1();
    MESSAGE_CHECK(channel->processForPort(otherPort) == m_webProcessIdentifier
        || channel->processForPort(port) == m_webProcessIdentifier);

    // Each transferred port must have been disentangled by this same web process.
    // It's invalid to be transfering a port this web process doesn't even own.
    for (auto& transferredPort : borrow(message.transferredPorts))
        MESSAGE_CHECK(registry->claimPendingTransferOrigin(transferredPort.first, m_webProcessIdentifier));

    if (registry->didPostMessageToRemote(WTF::move(message), port, retainBlobURLsWhileMessageIsInFlight(blobURLs))) {
        if (auto destinationProcess = channel->processForPort(port)) {
            if (RefPtr connectionToWebProcess = NetworkProcess::singleton().webProcessConnection(*destinationProcess))
                connectionToWebProcess->m_connection->send(Messages::NetworkProcessConnection::MessagesAvailableForPort(port), 0);
        }
    }
}

#if ENABLE(CONTENT_FILTERING)
void NetworkConnectionToWebProcess::installMockContentFilter(WebCore::MockContentFilterSettings&& settings)
{
    MockContentFilterSettings::singleton() = WTF::move(settings);
}
#endif

#if ENABLE(DECLARATIVE_WEB_PUSH)
void NetworkConnectionToWebProcess::navigatorSubscribeToPushService(URL&& scopeURL, Vector<uint8_t>&& applicationServerKey, CompletionHandler<void(std::expected<WebCore::PushSubscriptionData, WebCore::ExceptionData>&&)>&& completionHandler)
{
    CheckedPtr session = networkSession();
    if (!session) {
        completionHandler(makeUnexpected(ExceptionData { ExceptionCode::InvalidStateError, "No active network session"_s }));
        return;
    }

    auto registrableDomain = RegistrableDomain(scopeURL);
    session->notificationManager().subscribeToPushService(WTF::move(scopeURL), WTF::move(applicationServerKey), [weakThis = WeakPtr { *this }, completionHandler = WTF::move(completionHandler), registrableDomain = WTF::move(registrableDomain)](auto&& result) mutable {
        RefPtr protectedThis = weakThis;
        if (RefPtr resourceLoadStatistics = protectedThis && protectedThis->networkSession() ? protectedThis->networkSession()->resourceLoadStatistics() : nullptr; result && resourceLoadStatistics) {
            return resourceLoadStatistics->setMostRecentWebPushInteractionTime(WTF::move(registrableDomain), [result = WTF::move(result), completionHandler = WTF::move(completionHandler)]() mutable {
                completionHandler(WTF::move(result));
            });
        }
        completionHandler(WTF::move(result));
    });
}

void NetworkConnectionToWebProcess::navigatorUnsubscribeFromPushService(URL&& scopeURL, const PushSubscriptionIdentifier& subscriptionIdentifier, CompletionHandler<void(std::expected<bool, WebCore::ExceptionData>&&)>&& completionHandler)
{
    CheckedPtr session = networkSession();
    if (!session) {
        completionHandler(makeUnexpected(ExceptionData { ExceptionCode::InvalidStateError, "No active network session"_s }));
        return;
    }

    session->notificationManager().unsubscribeFromPushService(WTF::move(scopeURL), subscriptionIdentifier, WTF::move(completionHandler));

}

void NetworkConnectionToWebProcess::navigatorGetPushSubscription(URL&& scopeURL, CompletionHandler<void(std::expected<std::optional<WebCore::PushSubscriptionData>, WebCore::ExceptionData>&&)>&& completionHandler)
{
    CheckedPtr session = networkSession();
    if (!session) {
        completionHandler(makeUnexpected(ExceptionData { ExceptionCode::InvalidStateError, "No active network session"_s }));
        return;
    }

    session->notificationManager().getPushSubscription(WTF::move(scopeURL), WTF::move(completionHandler));
}

void NetworkConnectionToWebProcess::navigatorGetPushPermissionState(URL&& scopeURL, CompletionHandler<void(std::expected<uint8_t, WebCore::ExceptionData>&&)>&& completionHandler)
{
    CheckedPtr session = networkSession();
    if (!session) {
        completionHandler(makeUnexpected(ExceptionData { ExceptionCode::InvalidStateError, "No active network session"_s }));
        return;
    }

    session->notificationManager().getPermissionState(SecurityOriginData::fromURL(scopeURL), [completionHandler = WTF::move(completionHandler)](WebCore::PushPermissionState state) mutable {
        completionHandler(static_cast<uint8_t>(state));
    });
}
#endif // ENABLE(DECLARATIVE_WEB_PUSH)

void NetworkConnectionToWebProcess::initializeWebTransportSession(WebTransportSessionIdentifier identifier, URL&& url, WebCore::WebTransportOptions&& options, Vector<KeyValuePair<String, String>>&& additionalHeaders, WebPageProxyIdentifier&& pageID, IPC::Untrusted<WebCore::ClientOrigin>&& untrustedClientOrigin, CompletionHandler<void(std::optional<WebCore::WebTransportConnectionInfo>&&)>&& completionHandler)
{
    auto clientOrigin = WTF::move(untrustedClientOrigin).unsafeExtractWithoutValidation(IPC::UnvalidatedReason::NeedsReview);

    if (!url.isValid()
        || !portAllowed(url)
        || isIPAddressDisallowed(url)
        || m_networkTransportSessions.contains(identifier)
        || !defaultWebTransportEnabled())
        return completionHandler(std::nullopt);

    MESSAGE_CHECK_COMPLETION(areValidWebTransportHeaders(additionalHeaders), completionHandler(std::nullopt));

    RefPtr session = NetworkTransportSession::create(*this, identifier, WTF::move(url), WTF::move(options), WTF::move(additionalHeaders), WTF::move(pageID), WTF::move(clientOrigin));
    if (!session)
        return completionHandler(std::nullopt);
    session->initialize(WTF::move(completionHandler));
    m_networkTransportSessions.set(identifier, session.releaseNonNull());
}

void NetworkConnectionToWebProcess::destroyWebTransportSession(WebTransportSessionIdentifier identifier)
{
    m_networkTransportSessions.remove(identifier);
}

#if ENABLE(CONTENT_EXTENSIONS)
void NetworkConnectionToWebProcess::shouldOffloadIFrameForHost(const String& host, CompletionHandler<void(bool)>&& completionHandler)
{
    CONNECTION_RELEASE_LOG(ResourceMonitoring, "shouldOffloadIFrameForHost: (host=%" SENSITIVE_LOG_STRING ")", makeUTF8CString(host));
    if (CheckedPtr session = networkSession())
        protect(session->resourceMonitorThrottler())->tryAccess(host, ContinuousApproximateTime::now(), WTF::move(completionHandler));
    else
        completionHandler(false);
}
#endif

#if ENABLE(IPC_TESTING_API)
void NetworkConnectionToWebProcess::takeInvalidMessageStringForTesting(CompletionHandler<void(String&&)>&& callback)
{
    String error = connection().takeErrorString();
    if (error.isNull())
        error = emptyString();
    callback(WTF::move(error));
}

void NetworkConnectionToWebProcess::addSyntheticParkedLoaderForTesting(NetworkResourceLoadIdentifier identifier, WebCore::ProcessIdentifier destination, CompletionHandler<void(bool)>&& reply)
{
    CheckedPtr session = networkSession();
    if (!session) {
        reply(false);
        return;
    }
    reply(session->addSyntheticLoaderAwaitingWebProcessTransferForTesting(identifier, destination));
}

void NetworkConnectionToWebProcess::removeSyntheticParkedLoaderForTesting(NetworkResourceLoadIdentifier identifier, CompletionHandler<void()>&& reply)
{
    if (CheckedPtr session = networkSession())
        session->removeSyntheticLoaderAwaitingWebProcessTransferForTesting(identifier);
    reply();
}
#endif

} // namespace WebKit

#undef CONNECTION_RELEASE_LOG
#undef CONNECTION_RELEASE_LOG_ERROR
#undef MESSAGE_CHECK_COMPLETION
#undef MESSAGE_CHECK
#undef MESSAGE_CHECK_WITH_RETURN_VALUE
