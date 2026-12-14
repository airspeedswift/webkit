/*
 * Copyright (C) 2026 Apple Inc. All rights reserved.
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
#include "CurlStreamSwiftBoundary.h"

#if USE(CURL)

#include "CurlContext.h"
#include "CurlStreamScheduler.h"
#include "CurlSwiftBoundary.h"
#include "SharedBuffer.h"

#if OS(WINDOWS)
#include <winsock2.h>
#else
#include <sys/select.h>
#endif

namespace WebCore {

URL curlStreamURL(std::span<const uint8_t> utf8)
{
    URL url { String::fromUTF8(utf8) };
    url.setProtocol(url.protocolIs("wss"_s) ? "https"_s : "http"_s);
    return url;
}

void curlStreamWaitForSockets(std::span<const curl_socket_t> sockets, std::span<uint8_t> events)
{
    ASSERT(sockets.size() == events.size());
    static constexpr uint8_t readable = 1 << 0;
    static constexpr uint8_t writable = 1 << 1;
    static constexpr uint8_t exception = 1 << 2;
    static constexpr int selectTimeoutMS = 20;

    fd_set readSockets;
    fd_set writeSockets;
    fd_set exceptSockets;
    int rc = 0;
    do {
        int maxSocket = -1;

        FD_ZERO(&readSockets);
        FD_ZERO(&writeSockets);
        FD_ZERO(&exceptSockets);

        for (size_t i = 0; i < sockets.size(); ++i) {
            FD_SET(sockets[i], &readSockets);
            FD_SET(sockets[i], &exceptSockets);
            if (events[i] & writable)
                FD_SET(sockets[i], &writeSockets);
            maxSocket = std::max(maxSocket, static_cast<int>(sockets[i]));
        }

        struct timeval timeout { 0, selectTimeoutMS * 1000 };
        if (maxSocket >= 0)
            rc = ::select(maxSocket + 1, &readSockets, &writeSockets, &exceptSockets, &timeout);
    } while (rc == -1 && errno == EINTR);

    for (size_t i = 0; i < sockets.size(); ++i) {
        events[i] = (FD_ISSET(sockets[i], &readSockets) ? readable : 0)
            | (FD_ISSET(sockets[i], &writeSockets) ? writable : 0)
            | (FD_ISSET(sockets[i], &exceptSockets) ? exception : 0);
    }
}

CURLcode curlStreamActiveSocket(CurlTransferIdentifier identifier, curl_socket_t& socket)
{
    RefPtr easy = curlEasyHandle(identifier);
    return easy ? curl_easy_getinfo(easy->handle(), CURLINFO_ACTIVESOCKET, &socket) : CURLE_FAILED_INIT;
}

CURLcode curlStreamSend(CurlTransferIdentifier identifier, std::span<const uint8_t> buffer, size_t& bytesSent)
{
    RefPtr easy = curlEasyHandle(identifier);
    return easy ? curl_easy_send(easy->handle(), buffer.data(), buffer.size(), &bytesSent) : CURLE_FAILED_INIT;
}

CURLcode curlStreamReceive(CurlTransferIdentifier identifier, std::span<uint8_t> buffer, size_t& bytesReceived)
{
    RefPtr easy = curlEasyHandle(identifier);
    return easy ? curl_easy_recv(easy->handle(), buffer.data(), buffer.size(), &bytesReceived) : CURLE_FAILED_INIT;
}

void curlStreamNotifyDidOpen(uint16_t streamID)
{
    CurlContext::singleton().streamScheduler().callClientOnMainThread(streamID, [streamID](CurlStream::Client& client) {
        client.didOpen(streamID);
    });
}

void curlStreamNotifyDidFail(uint16_t streamID, int errorCode, const CertificateInfo& certificateInfo)
{
    CurlContext::singleton().streamScheduler().callClientOnMainThread(streamID, [streamID, errorCode, certificateInfo = certificateInfo.isolatedCopy()](CurlStream::Client& client) mutable {
        client.didFail(streamID, errorCode, WTF::move(certificateInfo));
    });
}

void curlStreamNotifyDidSendData(uint16_t streamID, size_t length)
{
    CurlContext::singleton().streamScheduler().callClientOnMainThread(streamID, [streamID, length](CurlStream::Client& client) {
        client.didSendData(streamID, length);
    });
}

void curlStreamNotifyDidReceiveData(uint16_t streamID, std::span<const uint8_t> bytes)
{
    CurlContext::singleton().streamScheduler().callClientOnMainThread(streamID, [streamID, buffer = SharedBuffer::create(bytes)](CurlStream::Client& client) {
        client.didReceiveData(streamID, buffer);
    });
}

} // namespace WebCore

#endif // USE(CURL)
