/*
 * Copyright (C) 2022-2025 Apple Inc. All rights reserved.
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

#include <WebCore/EpochTimeStamp.h>
#include <WebCore/PushSubscriptionIdentifier.h>
#include <WebCore/SQLiteDatabase.h>
#include <WebCore/ServiceWorkerTypes.h>
#include <span>
#include <wtf/CompletionHandler.h>
#include <wtf/HashSet.h>
#include <wtf/Markable.h>
#include <wtf/RefCountable.h>
#include <wtf/RefCountedAndCanMakeWeakPtr.h>
#include <wtf/TZoneMalloc.h>
#include <wtf/UUID.h>
#include <wtf/UniqueRef.h>
#include <wtf/Vector.h>
#include <wtf/WorkQueue.h>

namespace WebCore {

struct PushRecord {
    Markable<PushSubscriptionIdentifier> identifier { };
    PushSubscriptionSetIdentifier subscriptionSetIdentifier;
    String securityOrigin;
    String scope;
    String endpoint;
    String topic;
    Vector<uint8_t> serverVAPIDPublicKey;
    Vector<uint8_t> clientPublicKey;
    Vector<uint8_t> clientPrivateKey;
    Vector<uint8_t> sharedAuthSecret;
    std::optional<EpochTimeStamp> expirationTime { };

    WEBCORE_EXPORT PushRecord isolatedCopy() const &;
    WEBCORE_EXPORT PushRecord isolatedCopy() &&;
};

struct RemovedPushRecord {
    PushSubscriptionIdentifier identifier;
    String topic;
    Vector<uint8_t> serverVAPIDPublicKey;

    WEBCORE_EXPORT RemovedPushRecord isolatedCopy() const &;
    WEBCORE_EXPORT RemovedPushRecord isolatedCopy() &&;
};

struct PushSubscriptionSetRecord {
    PushSubscriptionSetIdentifier identifier;
    String securityOrigin;
    bool enabled;

    WEBCORE_EXPORT PushSubscriptionSetRecord isolatedCopy() const &;
    WEBCORE_EXPORT PushSubscriptionSetRecord isolatedCopy() &&;
};

struct PushTopics {
    Vector<String> enabledTopics;
    Vector<String> ignoredTopics;

    WEBCORE_EXPORT PushTopics isolatedCopy() const &;
    WEBCORE_EXPORT PushTopics isolatedCopy() &&;
};

using OptionalPushRecord = std::optional<PushRecord>;
using PushSubscriptionIdentifierSet = HashSet<PushSubscriptionIdentifier>;
using PushSubscriptionSetRecordVector = Vector<PushSubscriptionSetRecord>;
using RemovedPushRecordVector = Vector<RemovedPushRecord>;
using OptionalPushDataStoreUUID = std::optional<WTF::UUID>;

class PushDatabase : public RefCountedAndCanMakeWeakPtr<PushDatabase> {
    WTF_MAKE_TZONE_ALLOCATED_EXPORT(PushDatabase, WEBCORE_EXPORT);
public:
    enum class PublicTokenChanged : bool { No, Yes };

    using PushDatabaseRefPtr = RefPtr<PushDatabase>;
    using CreationHandler = MoveOnlyArgument<CompletionHandler<void(RefPtr<PushDatabase>&&)>>;
    using PublicTokenChangedHandler = MoveOnlyArgument<CompletionHandler<void(PublicTokenChanged)>>;
    using PublicTokenHandler = MoveOnlyArgument<CompletionHandler<void(Vector<uint8_t>&&)>>;
    using OptionalPushRecordHandler = MoveOnlyArgument<CompletionHandler<void(std::optional<PushRecord>&&)>>;
    using IdentifiersHandler = MoveOnlyArgument<CompletionHandler<void(HashSet<PushSubscriptionIdentifier>&&)>>;
    using SubscriptionSetRecordsHandler = MoveOnlyArgument<CompletionHandler<void(Vector<PushSubscriptionSetRecord>&&)>>;
    using TopicsHandler = MoveOnlyArgument<CompletionHandler<void(PushTopics&&)>>;
    using SilentPushCountHandler = MoveOnlyArgument<CompletionHandler<void(unsigned)>>;
    using RemovedRecordsHandler = MoveOnlyArgument<CompletionHandler<void(Vector<RemovedPushRecord>&&)>>;

    WEBCORE_EXPORT static void create(String path, CreationHandler);
    WEBCORE_EXPORT ~PushDatabase();

    WEBCORE_EXPORT void updatePublicToken(std::span<const uint8_t>, PublicTokenChangedHandler);
    WEBCORE_EXPORT void getPublicToken(PublicTokenHandler);

    WEBCORE_EXPORT void insertRecord(PushRecord, OptionalPushRecordHandler);
    WEBCORE_EXPORT void removeRecordByIdentifier(PushSubscriptionIdentifier, BoolCompletionHandlerArgument);
    WEBCORE_EXPORT void getRecordByTopic(String topic, OptionalPushRecordHandler);
    WEBCORE_EXPORT void getRecordBySubscriptionSetAndScope(PushSubscriptionSetIdentifier, String scope, OptionalPushRecordHandler);
    WEBCORE_EXPORT void getIdentifiers(IdentifiersHandler);
    WEBCORE_EXPORT void getPushSubscriptionSetRecords(SubscriptionSetRecordsHandler);
    WEBCORE_EXPORT void getAllPushSubscriptionOrigins(StringVectorCompletionHandlerArgument);
    WEBCORE_EXPORT void getTopics(TopicsHandler);

    WEBCORE_EXPORT void incrementSilentPushCount(PushSubscriptionSetIdentifier, String securityOrigin, SilentPushCountHandler);

    WEBCORE_EXPORT void removeRecordsBySubscriptionSet(PushSubscriptionSetIdentifier, RemovedRecordsHandler);
    WEBCORE_EXPORT void removeRecordsBySubscriptionSetAndSecurityOrigin(PushSubscriptionSetIdentifier, String securityOrigin, RemovedRecordsHandler);
    WEBCORE_EXPORT void removeRecordsByBundleIdentifierAndDataStore(String bundleIdentifier, OptionalPushDataStoreUUID dataStoreIdentifier, RemovedRecordsHandler);

    WEBCORE_EXPORT void setPushesEnabled(PushSubscriptionSetIdentifier, bool, BoolCompletionHandlerArgument);
    WEBCORE_EXPORT void setPushesEnabledForOrigin(PushSubscriptionSetIdentifier, String securityOrigin, bool, BoolCompletionHandlerArgument);

private:
    // Owns the SQLite connection and the prepared statement cache. Only touched on the work queue,
    // and kept alive by every block dispatched there, so that PushDatabase itself never needs to be
    // captured by those blocks. This lets ~PushDatabase run as soon as the last client reference is
    // gone, which is what guarantees the database file is closed synchronously at that point.
    class Storage;

    PushDatabase(Ref<WorkQueue>&&, UniqueRef<WebCore::SQLiteDatabase>&&);

    void dispatchOnWorkQueue(Function<void()>&&);

    const Ref<WorkQueue> m_queue;
    const Ref<Storage> m_storage;
};

} // namespace WebCore
