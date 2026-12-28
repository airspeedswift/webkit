/*
 * Copyright (C) 2024 Apple Inc. All rights reserved.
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
#import "NetworkTransportSession.h"

#if HAVE(WEBTRANSPORT)

#import "AuthenticationChallengeDisposition.h"
#import "AuthenticationManager.h"
#import "MessageSenderInlines.h"
#import "NetworkConnectionToWebProcess.h"
#import "NetworkProcess.h"
#import "NetworkRTCUtilitiesCocoa.h"
#import "NetworkSessionCocoa.h"
#import "NetworkTransportStream.h"
#import "WebKit-Swift.h"
#import "WebTransportSessionMessages.h"
#import <Security/Security.h>
#import <WebCore/AuthenticationChallenge.h>
#import <WebCore/ClientOrigin.h>
#import <WebCore/Exception.h>
#import <WebCore/ExceptionCode.h>
#import <WebCore/HTTPParsers.h>
#import <WebCore/RFC8941.h>
#import <WebCore/RegistrableDomain.h>
#import <WebCore/WebTransportConnectionInfo.h>
#import <WebCore/WebTransportConnectionStats.h>
#import <WebCore/WebTransportReceiveStreamStats.h>
#import <WebCore/WebTransportSendStreamStats.h>
#import <pal/spi/cocoa/NetworkSPI.h>
#import <wtf/BlockPtr.h>
#import <wtf/Borrow.h>
#import <wtf/CompletionHandler.h>
#import <wtf/RetainPtr.h>
#import <wtf/StdLibExtras.h>
#import <wtf/cocoa/VectorCocoa.h>
#import <wtf/darwin/DispatchExtras.h>

#import "NetworkSoftLink.h"

namespace WebKit {

// FIXME: Swift's Network callbacks cannot capture a WeakPtr, so they look the session up in this registry of live sessions by token; remove it when a callback can hold the session.
static HashMap<uint64_t, WeakPtr<NetworkTransportSession>>& sessionsByToken()
{
    static NeverDestroyed<HashMap<uint64_t, WeakPtr<NetworkTransportSession>>> sessions;
    return sessions;
}

NetworkTransportSession* NetworkTransportSession::sessionForToken(uint64_t token) { return sessionsByToken().get(token); }

void NetworkTransportSession::unregisterSession() { sessionsByToken().remove(m_token); }

Ref<NetworkTransportSession> NetworkTransportSession::create(NetworkConnectionToWebProcess& connection, WebTransportSessionIdentifier identifier, WebCore::WebTransportOptions&& options, nw_connection_group_t group, nw_endpoint_t endpoint)
{
    return adoptRef(*new NetworkTransportSession(connection, identifier, WTF::move(options), group, endpoint));
}

NetworkTransportSession::NetworkTransportSession(NetworkConnectionToWebProcess& connection, WebTransportSessionIdentifier identifier, WebCore::WebTransportOptions&& options, nw_connection_group_t connectionGroup, nw_endpoint_t endpoint)
    : m_connectionToWebProcess(connection)
    , m_identifier(identifier)
    , m_options(WTF::move(options))
    , m_connectionGroup(connectionGroup)
    , m_endpoint(endpoint)
{
    static uint64_t lastToken = 0;
    m_token = ++lastToken;
    sessionsByToken().add(m_token, *this);
    setupConnectionHandler();
}

static void didReceiveServerTrustChallenge(NetworkConnectionToWebProcess& connectionToWebProcess, URL url, Vector<WebCore::WebTransportHash> hashes, WebKit::WebPageProxyIdentifier pageID, WebCore::ClientOrigin clientOrigin, sec_trust_t trust, sec_protocol_verify_complete_t completion)
{
    SUPPRESS_RETAINPTR_CTOR_ADOPT RetainPtr secTrust = adoptCF(sec_trust_copy_ref(trust));
    if (!hashes.isEmpty())
        return completion(networkTransportSessionLeafCertificateMatchesWebTransportHash(secTrust.get(), hashes));

    uint16_t port = url.port() ? *url.port() : *defaultPortForProtocol(url.protocol());
    RetainPtr protectionSpace = adoptNS([[NSURLProtectionSpace alloc] initWithHost:url.host().createNSString().get() port:port protocol:NSURLProtectionSpaceHTTPS realm:nil authenticationMethod:NSURLAuthenticationMethodServerTrust]);
    [protectionSpace _setServerTrust:secTrust.get()];

    id<NSURLAuthenticationChallengeSender> sender = nil;
    RetainPtr challenge = adoptNS([[NSURLAuthenticationChallenge alloc] initWithProtectionSpace:protectionSpace.get() proposedCredential:nil previousFailureCount:0 failureResponse:nil error:nil sender:sender]);

    auto challengeCompletionHandler = [completion = makeBlockPtr(completion), secTrust = WTF::move(secTrust)] (AuthenticationChallengeDisposition disposition, const WebCore::Credential& credential) {
        switch (disposition) {
        case AuthenticationChallengeDisposition::UseCredential: {
            if (!credential.isEmpty()) {
                completion(true);
                return;
            }
        }
        [[fallthrough]];
        case AuthenticationChallengeDisposition::RejectProtectionSpaceAndContinue:
        case AuthenticationChallengeDisposition::PerformDefaultHandling: {
            OSStatus status = SecTrustEvaluateAsyncWithError(secTrust.get(), mainDispatchQueueSingleton(), makeBlockPtr([completion = completion](SecTrustRef trustRef, bool result, CFErrorRef error) {
                completion(result);
            }).get());
            if (status != errSecSuccess)
                completion(false);
            return;
        }
        case AuthenticationChallengeDisposition::Cancel:
            completion(false);
            return;
        }
        RELEASE_ASSERT_NOT_REACHED();
    };

    CheckedPtr sessionCocoa = downcast<NetworkSessionCocoa>(NetworkProcess::singleton().networkSession(connectionToWebProcess.sessionID()));

    if (sessionCocoa && sessionCocoa->fastServerTrustEvaluationEnabled()) {
        auto decisionHandler = makeBlockPtr([
            connectionToWebProcess = Ref { connectionToWebProcess },
            pageID = WTF::move(pageID),
            clientOrigin,
            challengeCompletionHandler = WTF::move(challengeCompletionHandler)
        ] (NSURLAuthenticationChallenge *challenge, OSStatus trustResult) mutable {
            if (trustResult == noErr) {
                challengeCompletionHandler(AuthenticationChallengeDisposition::PerformDefaultHandling, WebCore::Credential());
                return;
            }

            protect(NetworkProcess::singleton().authenticationManager())->didReceiveAuthenticationChallenge(connectionToWebProcess->sessionID(), pageID, &clientOrigin.topOrigin, challenge, NegotiatedLegacyTLS::No, WTF::move(challengeCompletionHandler));
        });


        [NSURLSession _strictTrustEvaluate:challenge.get() queue:[NSOperationQueue mainQueue].underlyingQueue completionHandler:decisionHandler.get()];
        return;
    }

    protect(NetworkProcess::singleton().authenticationManager())->didReceiveAuthenticationChallenge(connectionToWebProcess.sessionID(), pageID, &clientOrigin.topOrigin, challenge.get(), NegotiatedLegacyTLS::No, WTF::move(challengeCompletionHandler));
}

static NSObject *serverTrustVerifyBlock(NetworkConnectionToWebProcess& connectionToWebProcess, const URL& url, const Vector<WebCore::WebTransportHash>& hashes, WebPageProxyIdentifier pageID, const WebCore::ClientOrigin& clientOrigin)
{
    auto weakConnection = WeakPtr { connectionToWebProcess };
    auto block = makeBlockPtr([
        // Every call of the configureTLS block installs this same block, so the
        // captures are copied into each challenge rather than moved out.
        weakConnection,
        url,
        pageID,
        hashes,
        clientOrigin
    ] (sec_protocol_metadata_t metadata, sec_trust_t trust, sec_protocol_verify_complete_t completion) mutable {
        RefPtr connectionToWebProcess = weakConnection;
        if (!connectionToWebProcess) {
            completion(false);
            return;
        }
        didReceiveServerTrustChallenge(*connectionToWebProcess, url, hashes, pageID, clientOrigin, trust, completion);
    });
    // A block is an id, not an NSObject *, to C++.
    id object = [[block.get() retain] autorelease];
    return object;
}

void networkTransportSetVerifyBlock(sec_protocol_options_t options, NSObject *verifyBlock)
{
    id object = verifyBlock;
    sec_protocol_verify_t block = object;
    sec_protocol_options_set_verify_block(options, block, mainDispatchQueueSingleton());
}

RefPtr<NetworkTransportSession> NetworkTransportSession::create(NetworkConnectionToWebProcess& connectionToWebProcess, WebTransportSessionIdentifier identifier, URL&& url, WebCore::WebTransportOptions&& options, Vector<KeyValuePair<String, String>>&& additionalHeaders, WebKit::WebPageProxyIdentifier&& pageID, WebCore::ClientOrigin&& clientOrigin)
{
    if (CheckedPtr sessionCocoa = downcast<NetworkSessionCocoa>(NetworkProcess::singleton().networkSession(connectionToWebProcess.sessionID())); sessionCocoa && sessionCocoa->proxyConfigurationRequiresTCPProtocols())
        return nullptr;

    RetainPtr endpoint = adoptNS(nw_endpoint_create_url(makeUTF8CString(url.string()).legacyCStringPointer()));
    if (!endpoint) {
        ASSERT_NOT_REACHED();
        return nullptr;
    }

    auto verifyBlock = serverTrustVerifyBlock(connectionToWebProcess, url, std::exchange(options.serverCertificateHashes, { }), pageID, clientOrigin);
    RetainPtr parameters = adoptNS(networkTransportSessionCreateParameters(&NetworkProcess::singleton(), downcast<NetworkSessionCocoa>(NetworkProcess::singleton().networkSession(connectionToWebProcess.sessionID())), url, options, additionalHeaders, clientOrigin, verifyBlock));
    if (!parameters) {
        ASSERT_NOT_REACHED();
        return nullptr;
    }

    RetainPtr groupDescriptor = adoptNS(nw_group_descriptor_create_multiplex(endpoint.get()));
    if (!groupDescriptor) {
        ASSERT_NOT_REACHED();
        return nullptr;
    }

    RetainPtr connectionGroup = adoptNS(nw_connection_group_create(groupDescriptor.get(), parameters.get()));
    if (!connectionGroup) {
        ASSERT_NOT_REACHED();
        return nullptr;
    }

    return NetworkTransportSession::create(connectionToWebProcess, identifier, WTF::move(options), connectionGroup.get(), endpoint.get());
}

void NetworkTransportSession::initialize(CompletionHandler<void(std::optional<WebCore::WebTransportConnectionInfo>&&)>&& completionHandler)
{
    auto creationCompletionHandler = [
        completionHandler = WTF::move(completionHandler),
        initializationStartTime = MonotonicTime::now(),
        weakThis = WeakPtr { *this }
    ] (std::optional<WebCore::WebTransportConnectionInfo>&& connectionInfo) mutable {
        if (!completionHandler)
            return;
        if (RefPtr strongThis = weakThis.get())
            strongThis->completeRequestsAfterInitialization(connectionInfo ? std::optional(MonotonicTime::now() - initializationStartTime) : std::nullopt);
        return completionHandler(WTF::move(connectionInfo));
    };

    nw_connection_group_set_state_changed_handler(m_connectionGroup.get(), makeBlockPtr([creationCompletionHandler = WTF::move(creationCompletionHandler), weakThis = WeakPtr { *this }] (nw_connection_group_state_t state, nw_error_t error) mutable {
        switch (state) {
        case nw_connection_group_state_invalid:
        case nw_connection_group_state_waiting:
            return; // We will get another callback with another state change.
        case nw_connection_group_state_ready: {
            __block String protocol;
            __block Vector<KeyValuePair<String, String>> responseHeaders;
            WebCore::WebTransportReliabilityMode reliabilityMode = WebCore::WebTransportReliabilityMode::Pending;
            if (RefPtr protectedThis = weakThis.get()) {
                protectedThis->m_sessionMetadata = nw_connection_group_copy_protocol_metadata(protectedThis->m_connectionGroup.get(), adoptNS(MAYBE_SOFT_LINK(nw_protocol_copy_webtransport_definition)()).get());
                if (RetainPtr metadata = protectedThis->m_sessionMetadata) {
                    MAYBE_SOFT_LINK(nw_webtransport_metadata_set_remote_drain_handler)(metadata.get(), makeBlockPtr([weakThis = WeakPtr { *protectedThis }] () mutable {
                        RefPtr protectedThis = weakThis.get();
                        if (!protectedThis)
                            return;
                        protectedThis->send(Messages::WebTransportSession::DidDrain());
                    }).get(), mainDispatchQueueSingleton());
                    RetainPtr response = adoptNS(MAYBE_SOFT_LINK(nw_webtransport_metadata_copy_connect_response)(metadata.get()));
                    MAYBE_SOFT_LINK(nw_http_fields_access_value_by_name)(response.get(), "wt-protocol", ^void(const char *value) {
                        if (auto parsedItem = RFC8941::parseItemStructuredFieldValue(String::fromUTF8(unsafeSpan(value)))) {
                            if (auto* stringValue = std::get_if<String>(&parsedItem->first)) {
                                if (protectedThis->m_options.protocols.contains(*stringValue))
                                    protocol = *stringValue;
                            }
                        }
                    });
                    nw_http_fields_enumerate(response.get(), ^bool(const char *name, size_t nameLength, const char *value, size_t valueLength) {
                        auto headerName = String::fromLatin1(unsafeMakeSpan(name, nameLength)).convertToASCIILowercase();
                        // Forbidden response header names must never reach WebContent.
                        // https://fetch.spec.whatwg.org/#forbidden-response-header-name
                        if (headerName != "wt-protocol"_s && !WebCore::isForbiddenResponseHeaderName(headerName)) {
                            KeyValuePair<String, String> pair(WTF::move(headerName), String::fromLatin1(unsafeMakeSpan(value, valueLength)));
                            responseHeaders.append(WTF::move(pair));
                        }
                        return true;
                    });
                    nw_webtransport_transport_mode_t transportMode = MAYBE_SOFT_LINK(nw_webtransport_metadata_get_transport_mode)(metadata.get());
                    if (transportMode == nw_webtransport_transport_mode_http3)
                        reliabilityMode = WebCore::WebTransportReliabilityMode::SupportsUnreliable;
                    else if (transportMode == nw_webtransport_transport_mode_http2)
                        reliabilityMode = WebCore::WebTransportReliabilityMode::ReliableOnly;
                }
            }
            return creationCompletionHandler(WebCore::WebTransportConnectionInfo { WTF::move(protocol), reliabilityMode, WTF::move(responseHeaders) });
        }
        case nw_connection_group_state_failed:
            if (RefPtr protectedThis = weakThis.get()) {
                if (RetainPtr metadata = protectedThis->m_sessionMetadata) {
                    std::optional<unsigned> sessionErrorCode;
                    String sessionErrorMessage;
                    if (MAYBE_SOFT_LINK(nw_webtransport_metadata_get_session_closed)(metadata.get())) {
                        sessionErrorCode = MAYBE_SOFT_LINK(nw_webtransport_metadata_get_session_error_code)(metadata.get());
                        if (const char* errorMessage = MAYBE_SOFT_LINK(nw_webtransport_metadata_get_session_error_message)(metadata.get()))
                            sessionErrorMessage = String::fromUTF8(unsafeSpan(errorMessage));
                    }
                    protectedThis->send(Messages::WebTransportSession::DidFail(WTF::move(sessionErrorCode), WTF::move(sessionErrorMessage)));
                    return;
                }
            }
            return creationCompletionHandler(std::nullopt);
        case nw_connection_group_state_cancelled:
            // A group cancelled before it became ready must still resolve the completion
            // handler, otherwise the captured one-shot CompletionHandler is destroyed uncalled.
            return creationCompletionHandler(std::nullopt);
        }
        RELEASE_ASSERT_NOT_REACHED();
    }).get());

    nw_connection_group_set_queue(m_connectionGroup.get(), RetainPtr { mainDispatchQueueSingleton() }.get());
    nw_connection_group_start(m_connectionGroup.get());

    setupDatagramConnection();
}

void NetworkTransportSession::createBidirectionalStream(CompletionHandler<void(std::optional<WebCore::WebTransportStreamIdentifier>)>&& completionHandler)
{
    createStream(NetworkTransportStreamType::Bidirectional, WTF::move(completionHandler));
}

void NetworkTransportSession::createOutgoingUnidirectionalStream(CompletionHandler<void(std::optional<WebCore::WebTransportStreamIdentifier>)>&& completionHandler)
{
    createStream(NetworkTransportStreamType::OutgoingUnidirectional, WTF::move(completionHandler));
}

// Initializes the const RetainPtr member once, with lazyInitialize.
void NetworkTransportSession::setDatagramConnection(nw_connection_t connection) { lazyInitialize(m_datagramConnection, retainPtr(connection)); }

void NetworkTransportSession::sendDatagram(std::optional<WebCore::WebTransportSendGroupIdentifier> identifier, std::span<const uint8_t> data, CompletionHandler<void(std::optional<WebCore::Exception>&&)>&& completionHandler)
{
    if (identifier) {
        m_datagramBytesSent.ensure(*identifier, [] {
            return uint64_t { };
        }).iterator->value += data.size();
    }
    ASSERT(m_datagramConnection);
    nw_connection_send(m_datagramConnection.get(), makeDispatchData(Vector(data)).get(), NW_CONNECTION_DEFAULT_MESSAGE_CONTEXT, true, makeBlockPtr([completionHandler = WTF::move(completionHandler)] (nw_error_t error) mutable {
        if (error) {
            if (nw_error_get_error_domain(error) == nw_error_domain_posix && nw_error_get_error_code(error) == ECANCELED)
                completionHandler(std::nullopt);
            else
                completionHandler(WebCore::Exception(WebCore::ExceptionCode::NetworkError));
            return;
        }
        completionHandler(std::nullopt);
    }).get());
}

// FIXME: Shell for the new-connection handler installed by setupConnectionHandler in Swift: it builds the stream with its variadic create and the ready CompletionHandler, which Swift cannot; remove when it can.
void NetworkTransportSession::addInboundStream(uint64_t token, nw_connection_t inboundConnection)
{
    ASSERT(isMainRunLoop());
    ASSERT(inboundConnection);
    RefPtr protectedThis = sessionForToken(token);
    if (!protectedThis) {
        nw_connection_cancel(inboundConnection);
        return;
    }

    Ref stream = NetworkTransportStream::create(*protectedThis, inboundConnection);
    auto identifier = stream->identifier();
    ASSERT(!protectedThis->m_streams.contains(identifier));
    protectedThis->m_streams.set(identifier, stream.copyRef());
    stream->start([weakThis = WeakPtr { *protectedThis }, identifier](std::optional<NetworkTransportStreamType> streamType) mutable {
        RefPtr protectedThis = weakThis.get();
        if (!protectedThis)
            return;
        if (!streamType) {
            protectedThis->destroyStream(identifier, std::nullopt);
            return;
        }
        if (*streamType == NetworkTransportStreamType::IncomingUnidirectional)
            protectedThis->receiveIncomingUnidirectionalStream(identifier);
        else
            protectedThis->receiveBidirectionalStream(identifier);
    });
}

void NetworkTransportSession::createStream(NetworkTransportStreamType streamType, CompletionHandler<void(std::optional<WebCore::WebTransportStreamIdentifier>)>&& completionHandler)
{
    switch (m_initializationState) {
    case InitializationState::Waiting:
        m_streamRequestsBeforeInitialization.append({ streamType, WTF::move(completionHandler) });
        return;
    case InitializationState::Failed:
        return completionHandler(std::nullopt);
    case InitializationState::Succeeded:
        break;
    }

    ASSERT(streamType != NetworkTransportStreamType::IncomingUnidirectional);
    RetainPtr webtransportOptions = adoptNS(MAYBE_SOFT_LINK(nw_webtransport_create_options)());
    if (!webtransportOptions) {
        ASSERT_NOT_REACHED();
        return completionHandler(std::nullopt);
    }
    MAYBE_SOFT_LINK(nw_webtransport_options_set_is_unidirectional)(webtransportOptions.get(), streamType != NetworkTransportStreamType::Bidirectional);
    MAYBE_SOFT_LINK(nw_webtransport_options_set_is_datagram)(webtransportOptions.get(), false);
    MAYBE_SOFT_LINK(nw_webtransport_options_set_allow_joining_before_ready)(webtransportOptions.get(), true);
    RetainPtr connection = adoptNS(nw_connection_group_extract_connection(m_connectionGroup.get(), nil, webtransportOptions.get()));
    if (!connection) {
        ASSERT_NOT_REACHED();
        return completionHandler(std::nullopt);
    }

    Ref stream = NetworkTransportStream::create(*this, connection.get());
    auto identifier = stream->identifier();
    ASSERT(!m_streams.contains(identifier));
    m_streams.set(identifier, stream.copyRef());
    stream->start([weakThis = WeakPtr { *this }, identifier, completionHandler = WTF::move(completionHandler)] (std::optional<NetworkTransportStreamType> streamType) mutable {
        RefPtr protectedThis = weakThis.get();
        if (!protectedThis)
            return completionHandler(std::nullopt);
        if (!streamType) {
            protectedThis->destroyStream(identifier, std::nullopt);
            return completionHandler(std::nullopt);
        }
        completionHandler(identifier);
    });
}

// FIXME: Shell for receiveDatagram's std::optional<WebCore::Exception>, which Swift cannot build; remove when it can.
void NetworkTransportSession::receiveDatagramError() { receiveDatagram({ }, false, WebCore::Exception(WebCore::ExceptionCode::NetworkError)); }

// FIXME: Swift cannot build the std::optional<WebCore::Exception> receiveDatagram takes, so this shell passes none and takes the bytes as a NOESCAPE span; remove with receiveDatagramError.
void NetworkTransportSession::receiveDatagramBytes(std::span<const uint8_t> data NOESCAPE, bool completed) { receiveDatagram(data, completed, std::nullopt); }

void NetworkTransportSession::streamReceiveData(WebCore::WebTransportStreamIdentifier identifier, std::span<const uint8_t> data NOESCAPE, bool withFin) { streamReceiveBytes(identifier, data, withFin, std::nullopt); }

// FIXME: Move terminate's loop over the stream map to Swift, which reads m_streams, and remove the declaration.
void NetworkTransportSession::cancelStreams(WebCore::WebTransportSessionErrorCode code)
{
    auto streams = std::exchange(m_streams, { });
    for (auto& stream : streams.values())
        stream->cancel(code);
}

RetainPtr<sec_protocol_metadata_t> NetworkTransportSession::securityMetadata() const
{
    if (!m_sessionMetadata)
        return nullptr;
    switch (MAYBE_SOFT_LINK(nw_webtransport_metadata_get_transport_mode)(m_sessionMetadata.get())) {
    case nw_webtransport_transport_mode_unknown:
        return nullptr;
    case nw_webtransport_transport_mode_http2: {
        RetainPtr tlsDefinition = adoptNS(nw_protocol_copy_tls_definition());
        RetainPtr protocolMetadata = nw_connection_group_copy_protocol_metadata(m_connectionGroup.get(), tlsDefinition.get());
        return adoptNS(nw_tls_copy_sec_protocol_metadata(protocolMetadata));
    }
    case nw_webtransport_transport_mode_http3: {
        RetainPtr quicDefinition = adoptNS(nw_protocol_copy_quic_connection_definition());
        RetainPtr protocolMetadata = nw_connection_group_copy_protocol_metadata(m_connectionGroup.get(), quicDefinition.get());
        return adoptNS(nw_quic_connection_copy_sec_protocol_metadata(protocolMetadata.get()));
    }
    }
    ASSERT_NOT_REACHED();
    return nullptr;
}

void NetworkTransportSession::exportKeyingMaterial(std::span<const uint8_t> label, std::span<const uint8_t> context, uint32_t outputLength, CompletionHandler<void(std::optional<Vector<uint8_t>>)>&& completionHandler)
{
    RetainPtr securityMetadata = this->securityMetadata();
    if (!securityMetadata)
        return completionHandler(std::nullopt);
    RetainPtr data = adoptNS(sec_protocol_metadata_create_secret_with_context(securityMetadata.get(), label.size(), reinterpret_cast<const char*>(label.data()), context.size(), context.data(), outputLength));
    if (!data)
        return completionHandler(std::nullopt);

    // FIXME: This is something that should probably be in WTF, and it's duplicate code.
    auto vectorFromData = [](dispatch_data_t content) {
        Vector<uint8_t> request;
        if (content) {
            dispatch_data_apply_span(content, [&](std::span<const uint8_t> buffer) {
                request.append(buffer);
                return true;
            });
        }
        return request;
    };
    completionHandler(vectorFromData(data.get()));
}

}

#endif // HAVE(WEBTRANSPORT)
