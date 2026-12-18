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
#include <WebCore/ServiceWorkerTypes.h>
#include <span>
#include <wtf/CompletionHandler.h>
#include <wtf/HashSet.h>
#include <wtf/Markable.h>
#include <wtf/ObjectIdentifier.h>
#include <wtf/RefCountable.h>
#include <wtf/RefCountedAndCanMakeWeakPtr.h>
#include <wtf/SwiftBridging.h>
#include <wtf/TZoneMallocInlines.h> // NOLINT
#include <wtf/UUID.h>
#include <wtf/Vector.h>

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

    std::optional<PushSubscriptionIdentifier> optionalIdentifier() const { return identifier; }

    // FIXME: Implement isolatedCopy directly on PushRecord when Swift supports value-type @cxx @implementation safely.
    WEBCORE_EXPORT static PushRecord isolatedCopyValue(PushRecord);
    PushRecord isolatedCopy() const & { return isolatedCopyValue(*this); }
    PushRecord isolatedCopy() && { return isolatedCopyValue(WTF::move(*this)); }
};

struct RemovedPushRecord {
    PushSubscriptionIdentifier identifier;
    String topic;
    Vector<uint8_t> serverVAPIDPublicKey;

    // FIXME: Implement isolatedCopy directly on RemovedPushRecord when Swift supports value-type @cxx @implementation safely.
    WEBCORE_EXPORT static RemovedPushRecord isolatedCopyValue(RemovedPushRecord);
    RemovedPushRecord isolatedCopy() const & { return isolatedCopyValue(*this); }
    RemovedPushRecord isolatedCopy() && { return isolatedCopyValue(WTF::move(*this)); }
};

struct PushSubscriptionSetRecord {
    PushSubscriptionSetIdentifier identifier;
    String securityOrigin;
    bool enabled;

    // FIXME: Implement isolatedCopy directly on PushSubscriptionSetRecord when Swift supports value-type @cxx @implementation safely.
    WEBCORE_EXPORT static PushSubscriptionSetRecord isolatedCopyValue(PushSubscriptionSetRecord);
    PushSubscriptionSetRecord isolatedCopy() const & { return isolatedCopyValue(*this); }
    PushSubscriptionSetRecord isolatedCopy() && { return isolatedCopyValue(WTF::move(*this)); }
};

struct PushTopics {
    Vector<String> enabledTopics;
    Vector<String> ignoredTopics;

    // FIXME: Implement isolatedCopy directly on PushTopics when Swift supports value-type @cxx @implementation safely.
    WEBCORE_EXPORT static PushTopics isolatedCopyValue(PushTopics);
    PushTopics isolatedCopy() const & { return isolatedCopyValue(*this); }
    PushTopics isolatedCopy() && { return isolatedCopyValue(WTF::move(*this)); }
};

using OptionalPushRecord = std::optional<PushRecord>;
using PushSubscriptionIdentifierSet = HashSet<PushSubscriptionIdentifier>;
using PushSubscriptionSetRecordVector = Vector<PushSubscriptionSetRecord>;
using RemovedPushRecordVector = Vector<RemovedPushRecord>;
using OptionalPushDataStoreUUID = std::optional<WTF::UUID>;

class PushDatabase : public RefCountedAndCanMakeWeakPtr<PushDatabase> {
    WTF_MAKE_TZONE_ALLOCATED_INLINE(PushDatabase);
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

    WEBCORE_EXPORT SWIFT_MAIN_ACTOR static void create(String path, CreationHandler);
    ~PushDatabase() { destroyState(); }

    // FIXME: (rdar://186723514) Accept std::span directly in Swift once @cxx @implementation supports Span parameters.
    void updatePublicToken(std::span<const uint8_t> token, PublicTokenChangedHandler completionHandler)
    {
        updatePublicTokenVector(ServiceWorkerByteVector { token }, WTF::move(completionHandler));
    }

    WEBCORE_EXPORT SWIFT_MAIN_ACTOR void updatePublicTokenVector(ServiceWorkerByteVector, PublicTokenChangedHandler);
    WEBCORE_EXPORT SWIFT_MAIN_ACTOR void getPublicToken(PublicTokenHandler);

    WEBCORE_EXPORT SWIFT_MAIN_ACTOR void insertRecord(PushRecord, OptionalPushRecordHandler);
    WEBCORE_EXPORT SWIFT_MAIN_ACTOR void removeRecordByIdentifier(PushSubscriptionIdentifier, BoolCompletionHandlerArgument);
    WEBCORE_EXPORT SWIFT_MAIN_ACTOR void getRecordByTopic(String topic, OptionalPushRecordHandler);
    WEBCORE_EXPORT SWIFT_MAIN_ACTOR void getRecordBySubscriptionSetAndScope(PushSubscriptionSetIdentifier, String scope, OptionalPushRecordHandler);
    WEBCORE_EXPORT SWIFT_MAIN_ACTOR void getIdentifiers(IdentifiersHandler);
    WEBCORE_EXPORT SWIFT_MAIN_ACTOR void getPushSubscriptionSetRecords(SubscriptionSetRecordsHandler);
    WEBCORE_EXPORT SWIFT_MAIN_ACTOR void getAllPushSubscriptionOrigins(StringVectorCompletionHandlerArgument);
    WEBCORE_EXPORT SWIFT_MAIN_ACTOR void getTopics(TopicsHandler);

    WEBCORE_EXPORT SWIFT_MAIN_ACTOR void incrementSilentPushCount(PushSubscriptionSetIdentifier, String securityOrigin, SilentPushCountHandler);

    WEBCORE_EXPORT SWIFT_MAIN_ACTOR void removeRecordsBySubscriptionSet(PushSubscriptionSetIdentifier, RemovedRecordsHandler);
    WEBCORE_EXPORT SWIFT_MAIN_ACTOR void removeRecordsBySubscriptionSetAndSecurityOrigin(PushSubscriptionSetIdentifier, String securityOrigin, RemovedRecordsHandler);
    WEBCORE_EXPORT SWIFT_MAIN_ACTOR void removeRecordsByBundleIdentifierAndDataStore(String bundleIdentifier, OptionalPushDataStoreUUID dataStoreIdentifier, RemovedRecordsHandler);

    WEBCORE_EXPORT SWIFT_MAIN_ACTOR void setPushesEnabled(PushSubscriptionSetIdentifier, bool, BoolCompletionHandlerArgument);
    WEBCORE_EXPORT SWIFT_MAIN_ACTOR void setPushesEnabledForOrigin(PushSubscriptionSetIdentifier, String securityOrigin, bool, BoolCompletionHandlerArgument);

    static PushDatabaseRefPtr createShell() { return adoptRef(*new PushDatabase); }
    static void appendIdentifier(PushSubscriptionIdentifierSet& set, PushSubscriptionIdentifier identifier) { set.add(identifier); }

private:
    PushDatabase() = default;
    WEBCORE_EXPORT void destroyState();

    AtomicObjectIdentifier<PushDatabase> m_swiftKey { AtomicObjectIdentifier<PushDatabase>::generate() };
} SWIFT_PRIVATE_FILEID("WebCore/PushDatabase.swift");

} // namespace WebCore
