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
#include "NetworkResourceLoaderTestSupport.h"

#include "NetworkCache.h"
#include "NetworkConnectionToWebProcess.h"
#include "NetworkProcess.h"
#include "NetworkProcessConnectionParameters.h"
#include "NetworkResourceLoadParameters.h"
#include "NetworkResourceLoader.h"
#include "NetworkSession.h"
#include "PrivateRelayed.h"
#include "WebKit-Swift.h"
#include "WebsiteDataStoreParameters.h"
#include <WebCore/ProcessIdentifier.h>
#include <WebCore/ResourceRequest.h>
#include <WebCore/ResourceResponse.h>
#include <WebCore/SharedBuffer.h>
#include <array>
#include <pal/SessionID.h>
#include <wtf/MonotonicTime.h>
#include <wtf/RunLoop.h>
#include <wtf/URL.h>
#include <wtf/text/WTFString.h>

namespace WebKit {

struct NetworkResourceLoaderTestSupportAccess {
    static void setCache(NetworkResourceLoader& loader, NetworkCache::NetworkCachePtr&& cache) { loader.m_cache = WTF::move(cache); }
    static void retrieveCacheEntry(NetworkResourceLoader& loader, const WebCore::ResourceRequest& request) { loader.retrieveCacheEntry(request); }
    static void setCacheEntryForValidation(NetworkResourceLoader& loader, const NetworkCache::Entry& entry) { loader.m_impl->setCacheEntryForValidation(entry); }
    static void setCacheEntryWaitingForContinueDidReceiveResponse(NetworkResourceLoader& loader, const NetworkCache::Entry& entry) { loader.m_impl->setCacheEntryWaitingForContinueDidReceiveResponse(entry); }
    static void parkResponseHandler(NetworkResourceLoader& loader, ResponseCompletionHandler&& handler) { loader.m_responseCompletionHandlers.append(WTF::move(handler)); }
};

} // namespace WebKit

using namespace WebKit;

namespace {

// A connection with no web process at its other end: the loader's IPC goes nowhere.
struct TestConnection {
    RefPtr<NetworkConnectionToWebProcess> connection;
    std::optional<IPC::Connection::ConnectionIdentifierPair> identifiers;
};

TestConnection makeConnection(PAL::SessionID sessionID)
{
    auto identifiers = IPC::Connection::createConnectionIdentifierPair();
    if (!identifiers)
        return { };
    auto server = WTF::move(identifiers->server);
    Ref connection = NetworkConnectionToWebProcess::create(WebCore::ProcessIdentifier::generate(), sessionID, NetworkProcessConnectionParameters { }, WTF::move(server));
    return { WTF::move(connection), WTF::move(identifiers) };
}

RefPtr<NetworkResourceLoader> makeLoader(NetworkConnectionToWebProcess& connection, const char* url)
{
    NetworkResourceLoadParameters parameters {
        .webPageProxyID = WebPageProxyIdentifier::generate(),
        .webPageID = WebCore::PageIdentifier::generate(),
        .webFrameID = WebCore::FrameIdentifier::generate(),
        .request = WebCore::ResourceRequest { URL { String::fromUTF8(url) } },
    };
    parameters.request.setCachePolicy(WebCore::ResourceRequestCachePolicy::ReturnCacheDataElseLoad);
    return NetworkResourceLoader::create(WTF::move(parameters), connection);
}

} // namespace

int NRLTS_InstallNetworkSession(uint64_t sessionIDValue, const char* serviceWorkerDirectory)
{
    if (!RunLoop::isMain() || !serviceWorkerDirectory || !*serviceWorkerDirectory || !PAL::SessionID::isValidSessionIDValue(sessionIDValue))
        return 0;
    PAL::SessionID sessionID { sessionIDValue };
    if (sessionID.isEphemeral())
        return 0;
#if ENABLE(WEB_PUSH_NOTIFICATIONS)
    // NetworkSession::create reads the parent process connection, which a host process does not have.
    return 0;
#else
    Ref networkProcess = NetworkProcess::singleton();
    if (CheckedPtr session = networkProcess->networkSession(sessionID))
        return session->hasServiceWorkerDatabasePath() ? 1 : 0;
    WebsiteDataStoreParameters parameters;
    parameters.networkSessionParameters.sessionID = sessionID;
    parameters.networkSessionParameters.serviceWorkerRegistrationDirectory = String::fromUTF8(serviceWorkerDirectory);
    networkProcess->addWebsiteDataStore(WTF::move(parameters));
    return 1;
#endif
}

size_t NRLTS_TokenCount(void)
{
    if (!RunLoop::isMain())
        return 0;
    return static_cast<size_t>(WebKit::networkLoaderTokenCountForTesting());
}

int NRLTS_LoaderDeathDuringRetrieve(const char* cachePath, uint64_t sessionIDValue, const char* url)
{
    if (!RunLoop::isMain() || !cachePath || !url || !PAL::SessionID::isValidSessionIDValue(sessionIDValue))
        return 0;
    PAL::SessionID sessionID { sessionIDValue };
    auto cache = NetworkCache::openNetworkCache(String::fromUTF8(cachePath), { NetworkCache::CacheOption::TestingMode }, sessionID);
    if (!cache)
        return 0;
    auto connection = makeConnection(sessionID);
    if (!connection.connection)
        return 0;
    {
        RefPtr loader = makeLoader(*connection.connection, url);
        if (!loader)
            return 0;
        NetworkResourceLoaderTestSupportAccess::setCache(*loader, NetworkCache::retainedCopy(*cache));
        NetworkResourceLoaderTestSupportAccess::retrieveCacheEntry(*loader, loader->originalRequest());
        // The last reference goes here, before the main loop turns: the retrieve's completion finds no loader.
    }
    auto storage = cache->getStorage();
    auto deadline = MonotonicTime::now() + 10_s;
    while (!storage.isIdle()) {
        if (MonotonicTime::now() > deadline)
            return -1;
        RunLoop::cycle();
    }
    connection.connection = nullptr;
    cache = { };
    return 1;
}

int NRLTS_LoaderDeathWithParkedHandlers(const char* cachePath, uint64_t sessionIDValue, const char* url, int forValidation, NRLTSHandlerAnswer* answers, size_t capacity, size_t* answerCount, int* entryAliveAfter)
{
    if (!RunLoop::isMain() || !cachePath || !url || !answers || !answerCount || !entryAliveAfter || !PAL::SessionID::isValidSessionIDValue(sessionIDValue))
        return 0;
    *answerCount = 0;
    *entryAliveAfter = 0;
    PAL::SessionID sessionID { sessionIDValue };
    auto cache = NetworkCache::openNetworkCache(String::fromUTF8(cachePath), { NetworkCache::CacheOption::TestingMode }, sessionID);
    if (!cache)
        return 0;
    auto connection = makeConnection(sessionID);
    if (!connection.connection)
        return 0;

    // The entry's body, which the test also holds: the entry is alive while the body has another reference.
    static constexpr std::array<uint8_t, 6> bytes { 'l', 'o', 'a', 'd', 'e', 'r' };
    Ref body = WebCore::SharedBuffer::create(std::span<const uint8_t> { bytes });
    auto entryIsAlive = [&body] {
        return !body->hasOneRef();
    };

    Vector<NRLTSHandlerAnswer> received;
    {
        RefPtr loader = makeLoader(*connection.connection, url);
        if (!loader)
            return 0;
        {
            WebCore::ResourceResponse response { URL { String::fromUTF8(url) }, "text/javascript"_s, static_cast<long long>(bytes.size()), String { } };
            response.setHTTPStatusCode(200);
            auto entry = cache->makeEntry(loader->originalRequest(), WTF::move(response), PrivateRelayed::No, RefPtr<WebCore::FragmentedSharedBuffer> { body.ptr() });
            if (forValidation)
                NetworkResourceLoaderTestSupportAccess::setCacheEntryForValidation(*loader, entry);
            else
                NetworkResourceLoaderTestSupportAccess::setCacheEntryWaitingForContinueDidReceiveResponse(*loader, entry);
        }
        if (!entryIsAlive())
            return 0;
        for (unsigned order = 0; order < 2; ++order) {
            NetworkResourceLoaderTestSupportAccess::parkResponseHandler(*loader, [order, &received, &entryIsAlive](WebCore::PolicyAction policy) {
                received.append({ order, policy == WebCore::PolicyAction::Ignore, entryIsAlive() });
            });
        }
        // The last reference goes here: the destructor's body answers the handlers, then the loader's state, and the
        // entry with it, is released among its members.
    }
    *entryAliveAfter = entryIsAlive();
    *answerCount = received.size();
    for (size_t i = 0; i < received.size() && i < capacity; ++i)
        answers[i] = received[i];

    connection.connection = nullptr;
    cache = { };
    return 1;
}
