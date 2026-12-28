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
#import "NetworkTransportStream.h"

#if HAVE(WEBTRANSPORT)

#import "NetworkTransportSession.h"
#import <WebCore/Exception.h>
#import <WebCore/ExceptionCode.h>
#import <WebCore/WebTransportReceiveStreamStats.h>
#import <WebCore/WebTransportSendStreamStats.h>
#import <pal/spi/cocoa/NetworkSPI.h>
#import <wtf/BlockPtr.h>
#import <wtf/CompletionHandler.h>
#import <wtf/cocoa/SpanCocoa.h>
#import <wtf/cocoa/VectorCocoa.h>

#import "NetworkSoftLink.h"

namespace WebKit {

NetworkTransportStream::NetworkTransportStream(NetworkTransportSession& session, nw_connection_t connection)
    : m_identifier(WebCore::WebTransportStreamIdentifier::generate())
    , m_session(session)
    , m_connection(connection)
{
    ASSERT(m_connection);
    ASSERT(m_session);
}

void NetworkTransportStream::start(NetworkTransportStreamReadyHandler&& readyHandler)
{
    nw_connection_set_state_changed_handler(m_connection.get(), makeBlockPtr([
        weakThis = WeakPtr { *this },
        readyHandler = WTF::move(readyHandler)
    ] (nw_connection_state_t state, nw_error_t error) mutable {
        RefPtr protectedThis = weakThis.get();
        switch (state) {
        case nw_connection_state_invalid:
        case nw_connection_state_waiting:
        case nw_connection_state_preparing:
            return;
        case nw_connection_state_cancelled:
            // A connection cancelled before it became ready must still resolve the ready
            // handler, otherwise the captured one-shot CompletionHandler is destroyed uncalled.
            if (readyHandler)
                readyHandler(std::nullopt);
            return;
        case nw_connection_state_ready: {
            if (!protectedThis)
                return readyHandler(std::nullopt);
            protectedThis->initializeReadyConnection();
            readyHandler(protectedThis->m_streamType);
            // Stream should be created and accounted for before we start receiving data on it.
            protectedThis->receiveLoop();
            return;
        }
        case nw_connection_state_failed: {
            if (readyHandler)
                return readyHandler(std::nullopt);
            if (!protectedThis)
                return;
            RefPtr session = protectedThis->m_session.get();
            if (!session)
                return;

            if (!session->isSessionClosed()) {
                const auto defaultErrorCode = 0;
                switch (protectedThis->m_streamState) {
                case NetworkTransportStreamState::Ready: {
                    session->streamSendError(protectedThis->m_identifier, defaultErrorCode);
                    session->streamReceiveError(protectedThis->m_identifier, defaultErrorCode);
                    break;
                }
                case NetworkTransportStreamState::ReadClosed: {
                    session->streamSendError(protectedThis->m_identifier, defaultErrorCode);
                    break;
                }
                case NetworkTransportStreamState::WriteClosed: {
                    session->streamReceiveError(protectedThis->m_identifier, defaultErrorCode);
                    break;
                }
                case NetworkTransportStreamState::Complete:
                    break;
                }
            }
            protectedThis->m_streamState = NetworkTransportStreamState::Complete;
            session->destroyStream(protectedThis->m_identifier, std::nullopt);
            return;
        }
        }
    }).get());
    nw_connection_set_queue(m_connection.get(), mainDispatchQueueSingleton());
    nw_connection_start(m_connection.get());
}

// FIXME: Network's metadata parameters are non-null in Swift, so these call Network with NULL metadata for it; see the declarations in NetworkTransportStream.h.
bool NetworkTransportStream::isPeerInitiatedWithoutMetadata()
{
    return MAYBE_SOFT_LINK(nw_webtransport_metadata_get_is_peer_initiated)(nullptr);
}

bool NetworkTransportStream::isUnidirectionalWithoutMetadata()
{
    return MAYBE_SOFT_LINK(nw_webtransport_metadata_get_is_unidirectional)(nullptr);
}

void NetworkTransportStream::setRemoteReceiveErrorHandlerWithoutMetadata(void (^handler)(uint64_t))
{
    MAYBE_SOFT_LINK(nw_webtransport_metadata_set_remote_receive_error_handler)(nullptr, handler, mainDispatchQueueSingleton());
}

void NetworkTransportStream::setRemoteSendErrorHandlerWithoutMetadata(void (^handler)(uint64_t))
{
    MAYBE_SOFT_LINK(nw_webtransport_metadata_set_remote_send_error_handler)(nullptr, handler, mainDispatchQueueSingleton());
}

void NetworkTransportStream::sendBytes(std::span<const uint8_t> data, bool withFin, CompletionHandler<void(std::optional<WebCore::Exception>&&)>&& completionHandler)
{
    if (m_streamState == NetworkTransportStreamState::WriteClosed || m_streamState == NetworkTransportStreamState::Complete) {
        completionHandler(WebCore::Exception(WebCore::ExceptionCode::InvalidStateError));
        return;
    }
    nw_connection_send(m_connection.get(), makeDispatchData(Vector(data)).get(), NW_CONNECTION_DEFAULT_MESSAGE_CONTEXT, withFin, makeBlockPtr([
        weakThis = WeakPtr { *this },
        withFin = withFin,
        bytesSent = data.size(),
        completionHandler = WTF::move(completionHandler)
    ] (nw_error_t error) mutable {
        // Send stream is errored only on incoming STOP_SENDING or session error.
        if (error)
            return completionHandler(std::nullopt);

        RefPtr protectedThis = weakThis.get();
        if (!protectedThis)
            return completionHandler(std::nullopt);

        protectedThis->m_bytesSent += bytesSent;

        if (withFin) {
            switch (protectedThis->m_streamState) {
            case NetworkTransportStreamState::Ready:
                protectedThis->m_streamState = NetworkTransportStreamState::WriteClosed;
                break;
            case NetworkTransportStreamState::ReadClosed:
                protectedThis->m_streamState = NetworkTransportStreamState::Complete;
                break;
            case NetworkTransportStreamState::WriteClosed:
            case NetworkTransportStreamState::Complete:
                break;
            }
        }

        completionHandler(std::nullopt);
    }).get());
}

}

#endif
