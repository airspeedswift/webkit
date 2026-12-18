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

#include "BackgroundFetchState.h"
#include "BackgroundFetchStoreManager.h"
#include "NetworkStorageManager.h"
#include "SwiftStateKey.h"
#include <WebCore/BackgroundFetchEngine.h>
#include <WebCore/BackgroundFetchStore.h>
#include <WebCore/ClientOrigin.h>
#include <WebCore/ServiceWorkerTypes.h>
#include <wtf/CompletionHandler.h>
#include <wtf/RefCountable.h>
#include <wtf/RunLoop.h>
#include <wtf/ThreadSafeWeakPtr.h>

namespace WebCore {
class SWServer;
}

namespace WebKit {

class SWIFT_PRIVATE_FILEID("WebKit/BackgroundFetchStoreManager.swift") BackgroundFetchStoreImpl : public WebCore::BackgroundFetchStore, public SwiftStateKey {
public:
    using OptionalBackgroundFetchState = std::optional<BackgroundFetchState>;
    using StateCallbackArgument = WTF::MoveOnlyArgument<CompletionHandler<void(std::optional<BackgroundFetchState>&&)>>;
    using StoreResultCallbackArgument = WTF::MoveOnlyArgument<CompletionHandler<void(StoreResult)>>;
    using DispatchManagerCallback = Function<void(BackgroundFetchStoreManager*)>;
    static URL makeURL(const String& s) { return URL { s }; }

    static Vector<WebCore::ClientOrigin> originsToVector(const HashSet<WebCore::ClientOrigin>& origins) { return copyToVector(origins); }
    struct AddFetchResult {
        WebCore::ServiceWorkerRegistrationKey key;
        String identifier;
    };
    using AddFetchCallback = CompletionHandler<void(AddFetchResult)>;
    static void addFetchFromStore(WebCore::BackgroundFetchEngine& engine, const WebCore::SharedBuffer& buffer, AddFetchCallback callback)
    {
        engine.addFetchFromStore(buffer, [callback = WTF::move(callback)](const WebCore::ServiceWorkerRegistrationKey& key, const String& identifier) mutable {
            callback(AddFetchResult { WebCore::ServiceWorkerRegistrationKey { key }, String { identifier } });
        });
    }

    static Ref<BackgroundFetchStoreImpl> create(ThreadSafeWeakPtr<NetworkStorageManager>&& manager, WeakPtr<WebCore::SWServer>&& server) { return adoptRef(*new BackgroundFetchStoreImpl(WTF::move(manager), WTF::move(server))); }
    ~BackgroundFetchStoreImpl() { swiftDestroy(); }

    void getAllBackgroundFetchIdentifiers(WebCore::StringVectorCompletionHandlerArgument);
    void getBackgroundFetchState(String, StateCallbackArgument);
    void abortBackgroundFetch(String, VoidCallbackArgument);
    void pauseBackgroundFetch(String, VoidCallbackArgument);
    void resumeBackgroundFetch(String, VoidCallbackArgument);
    void clickBackgroundFetch(String, VoidCallbackArgument);

private:
    BackgroundFetchStoreImpl(ThreadSafeWeakPtr<NetworkStorageManager>&& manager, WeakPtr<WebCore::SWServer>&& server)
        : m_manager(WTF::move(manager))
        , m_server(WTF::move(server))
    { }

    void swiftDestroy();
    void initializeFetches(WebCore::ServiceWorkerRegistrationKey, VoidCallbackArgument) final;
    void clearFetch(WebCore::ServiceWorkerRegistrationKey, String, VoidCallbackArgument) final;
    void clearAllFetches(WebCore::ServiceWorkerRegistrationKey, VoidCallbackArgument) final;
    void storeFetch(WebCore::ServiceWorkerRegistrationKey, String, uint64_t downloadTotal, uint64_t uploadTotal, std::optional<size_t> responseBodyIndexToClear, WebCore::ServiceWorkerByteVector, StoreResultCallbackArgument) final;
    void storeFetchResponseBodyChunk(WebCore::ServiceWorkerRegistrationKey, String, size_t, const WebCore::SharedBuffer&, StoreResultCallbackArgument) final;
    void retrieveResponseBody(WebCore::ServiceWorkerRegistrationKey, String, size_t, WebCore::SWServer::Connection::RetrieveRecordResponseBodyCallbackArgument) final;

    ThreadSafeWeakPtr<NetworkStorageManager> m_manager;
    WeakPtr<WebCore::SWServer> m_server;
};

} // namespace WebKit
