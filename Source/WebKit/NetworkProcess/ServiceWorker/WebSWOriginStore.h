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

#include "Connection.h"
#include "SharedStringHashStore.h"
#include "SwiftStateKey.h"
#include "WebSWClientConnectionMessages.h"
#include <WebCore/SWOriginStore.h>
#include <wtf/Ref.h>
#include <wtf/SwiftBridging.h>
#include <wtf/TZoneMalloc.h>
#include <wtf/TypeCasts.h>

namespace WebKit {

class WebSWServerConnection;

class SWIFT_PRIVATE_FILEID("WebKit/WebSWServerConnection.swift") WebSWOriginStore final : public WebCore::SWOriginStore, public SharedStringHashStore::Client, public SwiftStateKey {
    WTF_MAKE_TZONE_ALLOCATED_INLINE(WebSWOriginStore);
public:
    static Ref<WebSWOriginStore> create() { return adoptRef(*new WebSWOriginStore); }
    ~WebSWOriginStore() final { willDestroy(); }

    void registerSWServerConnection(WebSWServerConnection&);
    void unregisterSWServerConnection(WebSWServerConnection&);
    void importComplete() final;

private:
    WebSWOriginStore()
        : m_store(makeUniqueRef<SharedStringHashStore>(*this))
    { }

    void willDestroy();

    bool isWebSWOriginStore() const final { return true; }

    void addToStore(WebCore::SecurityOriginData) final;
    void removeFromStore(WebCore::SecurityOriginData) final;
    void clearStore() final;
    void didInvalidateSharedMemory() final;

    bool isStoreEmpty() const { return m_store->isEmpty(); }
    void scheduleAddition(const WebCore::SecurityOriginData& origin)
    {
        m_store->scheduleAddition(WebCore::computeSharedStringHash(origin.toString()));
        m_store->flushPendingChanges();
    }
    void scheduleRemoval(const WebCore::SecurityOriginData& origin)
    {
        m_store->scheduleRemoval(WebCore::computeSharedStringHash(origin.toString()));
        m_store->flushPendingChanges();
    }
    void clearHashStore() { m_store->clear(); }
    void sendSharedMemoryHandle(IPC::Connection& connection) const
    {
        if (auto handle = m_store->createSharedMemoryHandle())
            connection.send(Messages::WebSWClientConnection::SetSWOriginTableSharedMemory(WTF::move(*handle)), 0);
    }

    const UniqueRef<SharedStringHashStore> m_store;
    bool m_isImported { false };
};

} // namespace WebKit

SPECIALIZE_TYPE_TRAITS_BEGIN(WebKit::WebSWOriginStore)
    static bool isType(const WebCore::SWOriginStore& store) { return store.isWebSWOriginStore(); }
SPECIALIZE_TYPE_TRAITS_END()
