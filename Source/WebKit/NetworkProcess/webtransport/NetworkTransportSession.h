/*
 * Copyright (C) 2023 Apple Inc. All rights reserved.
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

#include "MessageReceiver.h"
#include "MessageSender.h"
#include "WebPageProxyIdentifier.h"
#include <WebCore/ProcessQualified.h>
#include <WebCore/WebTransportOptions.h>
#include <wtf/CompletionHandler.h>
#include <wtf/Identified.h>
#include <wtf/RefCounted.h>
#include <wtf/TZoneMalloc.h>

#if PLATFORM(COCOA)
#include <Network/Network.h>
#include <wtf/RetainPtr.h>
#endif

namespace WebCore {
class Exception;
struct ClientOrigin;
struct WebTransportConnectionInfo;
struct WebTransportConnectionStats;
struct WebTransportReceiveStreamStats;
struct WebTransportSendGroupIdentifierType;
struct WebTransportSendStreamStats;
struct WebTransportStreamIdentifierType;
using WebTransportSendGroupIdentifier = ObjectIdentifier<WebTransportSendGroupIdentifierType>;
using WebTransportStreamIdentifier = ObjectIdentifier<WebTransportStreamIdentifierType>;
using WebTransportSessionErrorCode = uint32_t;
using WebTransportStreamErrorCode = uint64_t;
}

namespace WebKit {

class NetworkConnectionToWebProcess;
class NetworkTransportStream;
enum class NetworkTransportStreamType : uint8_t;

struct SharedPreferencesForWebProcess;
struct WebTransportSessionIdentifierType;

using WebTransportSessionIdentifier = AtomicObjectIdentifier<WebTransportSessionIdentifierType>;
using OptionalDouble = std::optional<double>; // For Swift, which cannot spell the template.

// Safety: Swift calls addInboundStream only from Network's new-connection handler, which runs on the main queue.
// FIXME: The Swift file is named by the class and the class is not Sendable to Swift; remove these annotations when the C++ type is imported without them.
class SWIFT_PRIVATE_FILEID("WebKit/NetworkTransportSession+Cocoa.swift") SWIFT_NONSENDABLE NetworkTransportSession : public RefCounted<NetworkTransportSession>, public IPC::MessageReceiver, public IPC::MessageSender {
    WTF_MAKE_TZONE_ALLOCATED(NetworkTransportSession);
public:
    static RefPtr<NetworkTransportSession> create(NetworkConnectionToWebProcess&, WebTransportSessionIdentifier, URL&&, WebCore::WebTransportOptions&&, Vector<KeyValuePair<String, String>>&&, WebKit::WebPageProxyIdentifier&&, WebCore::ClientOrigin&&);

    ~NetworkTransportSession();

    // FIXME: Swift cannot call a C++ ref()/deref() the importer sees as unsafe; remove the annotation when the shared-reference attribute reaches the base class.
    SWIFT_UNSAFE void ref() const final { RefCounted::ref(); }
    SWIFT_UNSAFE void deref() const final { RefCounted::deref(); }

    void initialize(CompletionHandler<void(std::optional<WebCore::WebTransportConnectionInfo>&&)>&&);

    void sendDatagram(std::optional<WebCore::WebTransportSendGroupIdentifier>, std::span<const uint8_t>, CompletionHandler<void(std::optional<WebCore::Exception>&&)>&&);
    void createOutgoingUnidirectionalStream(CompletionHandler<void(std::optional<WebCore::WebTransportStreamIdentifier>)>&&);
    void createBidirectionalStream(CompletionHandler<void(std::optional<WebCore::WebTransportStreamIdentifier>)>&&);
    void getStats(CompletionHandler<void(std::optional<WebCore::WebTransportConnectionStats>&&)>&&);
    void getSendStreamStats(WebCore::WebTransportStreamIdentifier, CompletionHandler<void(std::optional<WebCore::WebTransportSendStreamStats>&&)>&&);
    void getReceiveStreamStats(WebCore::WebTransportStreamIdentifier, CompletionHandler<void(std::optional<WebCore::WebTransportReceiveStreamStats>&&)>&&);
    void getSendGroupStats(WebCore::WebTransportSendGroupIdentifier, CompletionHandler<void(std::optional<WebCore::WebTransportSendStreamStats>&&)>&&);
    void exportKeyingMaterial(std::span<const uint8_t> label, std::span<const uint8_t> context, uint32_t outputLength, CompletionHandler<void(std::optional<Vector<uint8_t>>)>&&);
    void destroyOutgoingUnidirectionalStream(WebCore::WebTransportStreamIdentifier);
    void destroyBidirectionalStream(WebCore::WebTransportStreamIdentifier);
    void streamSendBytes(WebCore::WebTransportStreamIdentifier, std::span<const uint8_t>, bool withFin, CompletionHandler<void(std::optional<WebCore::Exception>&&)>&&);
    // FIXME: Swift cannot implement a member that takes its argument by rvalue reference; remove the by-value change when it can.
    void terminate(WebCore::WebTransportSessionErrorCode, UTF8CString);
    NODELETE void datagramIncomingMaxAgeUpdated(std::optional<double>);
    NODELETE void datagramOutgoingMaxAgeUpdated(std::optional<double>);
    NODELETE void incomingMaxBufferedDatagramsUpdated(uint32_t);
    NODELETE void outgoingMaxBufferedDatagramsUpdated(uint32_t);

    void receiveDatagram(std::span<const uint8_t>, bool, std::optional<WebCore::Exception>&&);
    void streamReceiveBytes(WebCore::WebTransportStreamIdentifier, std::span<const uint8_t>, bool, std::optional<WebCore::Exception>&&);
    void streamReceiveError(WebCore::WebTransportStreamIdentifier, uint64_t);
    void streamSendError(WebCore::WebTransportStreamIdentifier, uint64_t);
    void receiveIncomingUnidirectionalStream(WebCore::WebTransportStreamIdentifier);
    void receiveBidirectionalStream(WebCore::WebTransportStreamIdentifier);

    SWIFT_MAIN_ACTOR void cancelReceiveStream(WebCore::WebTransportStreamIdentifier, std::optional<WebCore::WebTransportStreamErrorCode>);
    SWIFT_MAIN_ACTOR void cancelSendStream(WebCore::WebTransportStreamIdentifier, std::optional<WebCore::WebTransportStreamErrorCode>);
    void destroyStream(WebCore::WebTransportStreamIdentifier, std::optional<WebCore::WebTransportStreamErrorCode>);

    void didReceiveMessage(IPC::Connection&, IPC::Decoder&) final;
    NODELETE std::optional<SharedPreferencesForWebProcess> sharedPreferencesForWebProcess() const;
    bool isSessionClosed() const;
    // FIXME: The session registry and the receive shells below are glue for Swift's Network callbacks, which cannot capture a WeakPtr; remove the shells once Swift builds std::optional<WebCore::Exception> and the registry once Network callbacks can hold the session.
    uint64_t token() const { return m_token; }
    void receiveDatagramBytes(std::span<const uint8_t> data NOESCAPE, bool completed);
    // FIXME: Move this lookup to Swift, which reads m_streams. The receive shell passes receiveDatagram a null std::optional<WebCore::Exception>.
    SWIFT_MAIN_ACTOR NetworkTransportStream* WTF_NULLABLE streamForIdentifier(WebCore::WebTransportStreamIdentifier) const;
    void streamReceiveData(WebCore::WebTransportStreamIdentifier, std::span<const uint8_t> data NOESCAPE, bool withFin);
    SWIFT_MAIN_ACTOR static NetworkTransportSession* WTF_NULLABLE sessionForToken(uint64_t);
    // FIXME: Swift may not mutate a member of this reference type directly; this removes from m_streams through the owner. Remove it when it may.
    RefPtr<NetworkTransportStream> takeStream(WebCore::WebTransportStreamIdentifier);
private:
#if PLATFORM(COCOA) && HAVE(WEBTRANSPORT)
    // FIXME: The body of the new-connection handler, which Swift installs and which cannot build the stream's ready CompletionHandler; remove with setupConnectionHandler's shell.
public:
    static void addInboundStream(uint64_t token, nw_connection_t);
private:
    static Ref<NetworkTransportSession> create(NetworkConnectionToWebProcess&, WebTransportSessionIdentifier, WebCore::WebTransportOptions&&, nw_connection_group_t, nw_endpoint_t);
    NetworkTransportSession(NetworkConnectionToWebProcess&, WebTransportSessionIdentifier, WebCore::WebTransportOptions&&, nw_connection_group_t, nw_endpoint_t);
    RetainPtr<sec_protocol_metadata_t> securityMetadata() const;
    // FIXME: Move this loop over m_streams to Swift, which reads the map.
    void cancelStreams(WebCore::WebTransportSessionErrorCode);
#else
    NetworkTransportSession();
#endif

    IPC::Connection* messageSenderConnection() const final;
    uint64_t messageSenderDestinationID() const final;
    void setupConnectionHandler();
    // FIXME: Removes the session from the registry Swift's Network callbacks read in place of a WeakPtr; remove with the registry.
    void unregisterSession();
    void setupDatagramConnection();
    // Initializes the const RetainPtr member once, with lazyInitialize.
    void setDatagramConnection(nw_connection_t);
    void receiveDatagramLoop();
    // FIXME: Shell for receiveDatagram's std::optional<WebCore::Exception>, which Swift cannot build; remove when it can.
    void receiveDatagramError();
    void createStream(NetworkTransportStreamType, CompletionHandler<void(std::optional<WebCore::WebTransportStreamIdentifier>)>&&);
    void completeRequestsAfterInitialization(std::optional<Seconds>);

    HashMap<WebCore::WebTransportStreamIdentifier, Ref<NetworkTransportStream>> m_streams;
    WeakPtr<NetworkConnectionToWebProcess> m_connectionToWebProcess;
    const WebTransportSessionIdentifier m_identifier;
    const WebCore::WebTransportOptions m_options;
    HashMap<WebCore::WebTransportSendGroupIdentifier, uint64_t> m_datagramBytesSent;
    uint64_t m_datagramBytesReceived { 0 };
    uint64_t m_token { 0 };

    struct StreamRequestBeforeInitialization {
        NetworkTransportStreamType streamType;
        CompletionHandler<void(std::optional<WebCore::WebTransportStreamIdentifier>)> completionHandler;
    };
    Vector<StreamRequestBeforeInitialization> m_streamRequestsBeforeInitialization;
    Vector<CompletionHandler<void(std::optional<WebCore::WebTransportConnectionStats>&&)>> m_statsRequestsBeforeInitialization;

    uint64_t m_bytesSentOnClosedStreams { 0 };
    uint64_t m_bytesReceivedOnClosedStreams { 0 };
    enum class InitializationState : uint8_t {
        Waiting,
        Succeeded,
        Failed
    } m_initializationState { InitializationState::Waiting };

#if PLATFORM(COCOA)
    const RetainPtr<nw_connection_group_t> m_connectionGroup;
    const RetainPtr<nw_endpoint_t> m_endpoint;
    const RetainPtr<nw_connection_t> m_datagramConnection;
    RetainPtr<nw_protocol_metadata_t> m_sessionMetadata;
#endif
    // FIXME: Swift needs a shared-reference annotation to hold this ref-counted class; remove it when the base class carries one.
} DERIVED_CLASS_SWIFT_SHARED_REFERENCE(.ref, .deref);

}
