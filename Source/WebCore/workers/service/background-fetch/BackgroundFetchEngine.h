/*
 * Copyright (C) 2023-2025 Apple Inc. All rights reserved.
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

#include <WebCore/BackgroundFetchFailureReason.h>
#include <WebCore/BackgroundFetchInformation.h>
#include <WebCore/BackgroundFetchOptions.h>
#include <WebCore/BackgroundFetchRecordIdentifier.h>
#include <WebCore/BackgroundFetchRecordInformation.h>
#include <WebCore/BackgroundFetchRecordLoader.h>
#include <WebCore/BackgroundFetchRequest.h>
#include <WebCore/BackgroundFetchResult.h>
#include <WebCore/BackgroundFetchStore.h>
#include <WebCore/ExceptionData.h>
#include <WebCore/ResourceError.h>
#include <WebCore/ResourceResponse.h>
#include <WebCore/RetrieveRecordsOptions.h>
#include <WebCore/SWServer.h>
#include <WebCore/SharedBuffer.h>
#include <WebCore/WebCorePersistentCoders.h>
#include <atomic>
#include <span>
#include <wtf/RefCountable.h>
#include <wtf/SwiftBridging.h>
#include <wtf/TZoneMalloc.h>
#include <wtf/persistence/PersistentDecoder.h>
#include <wtf/persistence/PersistentEncoder.h>

namespace WebCore {

class SWServerRegistration;

class SWIFT_PRIVATE_FILEID("WebCore/BackgroundFetch.swift") BackgroundFetchEngine : public RefCountedAndCanMakeWeakPtr<BackgroundFetchEngine> {
    WTF_MAKE_TZONE_ALLOCATED_INLINE(BackgroundFetchEngine);
public:
    static Ref<BackgroundFetchEngine> create(SWServer& swServer)
    {
        return adoptRef(*new BackgroundFetchEngine(swServer));
    }

    ~BackgroundFetchEngine()
    {
        destroySwiftState();
    }

    struct StateInfo {
        BackgroundFetchInformation information;
        BackgroundFetchOptions options;
        bool isPaused { false };
    };

    // FIXME: Move RecordLoaderClient to Swift when Swift can subclass a C++ virtual class.
    class RecordLoaderClient final : public BackgroundFetchRecordLoaderClient, public RefCounted<RecordLoaderClient> {
        WTF_MAKE_TZONE_ALLOCATED_INLINE(RecordLoaderClient);
    public:
        SWIFT_UNSAFE void ref() const final { RefCounted::ref(); }
        SWIFT_UNSAFE void deref() const final { RefCounted::deref(); }
        static Ref<RecordLoaderClient> create(BackgroundFetchEngine& engine, BackgroundFetchRecordIdentifier recordID)
        {
            return adoptRef(*new RecordLoaderClient(engine, recordID));
        }
    private:
        RecordLoaderClient(BackgroundFetchEngine& engine, BackgroundFetchRecordIdentifier recordID)
            : m_engine(engine)
            , m_recordID(recordID)
        {
        }
        void didSendData(uint64_t size) final
        {
            if (RefPtr engine = m_engine)
                engine->recordDidSendData(m_recordID, size);
        }
        void didReceiveResponse(ResourceResponse&& response) final
        {
            if (RefPtr engine = m_engine)
                engine->recordDidReceiveResponse(m_recordID, WTF::move(response));
        }
        void didReceiveResponseBodyChunk(const SharedBuffer& data) final
        {
            if (RefPtr engine = m_engine)
                engine->recordDidReceiveResponseBodyChunk(m_recordID, data);
        }
        void didFinish(const ResourceError& error) final
        {
            if (RefPtr engine = m_engine)
                engine->recordDidFinish(m_recordID, error);
        }
        WeakPtr<BackgroundFetchEngine> m_engine;
        BackgroundFetchRecordIdentifier m_recordID;
    };

    using OptionalStateInfo = std::optional<StateInfo>;
    using OptionalBackgroundFetchInformation = std::optional<BackgroundFetchInformation>;
    using OptionalSizeT = std::optional<size_t>;
    using BackgroundFetchRequestVector = Vector<BackgroundFetchRequest>;
    using BackgroundFetchRecordInformationVector = Vector<BackgroundFetchRecordInformation>;
    using ExpectedResourceResponse = std::expected<ResourceResponse, ExceptionData>;
    using ExpectedSharedBuffer = std::expected<RefPtr<SharedBuffer>, ResourceError>;
    using SharedBufferRefPtr = RefPtr<SharedBuffer>;
    using WeakPtrEngine = WeakPtr<BackgroundFetchEngine>;

    using ExceptionOrBackgroundFetchInformation = std::expected<std::optional<BackgroundFetchInformation>, ExceptionData>;
    void startBackgroundFetch(SWServerRegistration&, String, BackgroundFetchRequestVector, BackgroundFetchOptions, SWServer::Connection::ExceptionOrBackgroundFetchInformationCallbackArgument);
    void backgroundFetchInformation(SWServerRegistration&, String, SWServer::Connection::ExceptionOrBackgroundFetchInformationCallbackArgument);
    void backgroundFetchIdentifiers(SWServerRegistration&, StringVectorCompletionHandlerArgument);
    void abortBackgroundFetch(SWServerRegistration&, String, BoolCompletionHandlerArgument);
    void matchBackgroundFetch(SWServerRegistration&, String, RetrieveRecordsOptions, SWServer::Connection::MatchBackgroundFetchCallbackArgument);
    void retrieveRecordResponse(BackgroundFetchRecordIdentifier, SWServer::Connection::RetrieveRecordResponseCallbackArgument);
    void retrieveRecordResponseBody(BackgroundFetchRecordIdentifier, SWServer::Connection::RetrieveRecordResponseBodyCallbackArgument);

    void remove(SWServerRegistration&);

    WEBCORE_EXPORT OptionalStateInfo backgroundFetchState(ServiceWorkerRegistrationKey, String) const;
    using AddFetchFromStoreCallbackArgument = MoveOnlyArgument<CompletionHandler<void(const ServiceWorkerRegistrationKey&, const String&)>>;
    WEBCORE_EXPORT void addFetchFromStore(const SharedBuffer&, AddFetchFromStoreCallbackArgument);

    WEBCORE_EXPORT void abortBackgroundFetch(ServiceWorkerRegistrationKey, String);
    WEBCORE_EXPORT void pauseBackgroundFetch(ServiceWorkerRegistrationKey, String);
    WEBCORE_EXPORT void resumeBackgroundFetch(ServiceWorkerRegistrationKey, String);
    WEBCORE_EXPORT void clickBackgroundFetch(ServiceWorkerRegistrationKey, String);

    using SecurityOriginDataCoder = WTF::Persistence::Coder<SecurityOriginData>;
    using URLCoder = WTF::Persistence::Coder<URL>;
    using StringCoder = WTF::Persistence::Coder<String>;
    using ImageResourceCoder = WTF::Persistence::Coder<ImageResource>;
    using ImageResourceVector = Vector<ImageResource>;
    using ResourceRequestCoder = WTF::Persistence::Coder<ResourceRequest>;
    using FetchOptionsCoder = WTF::Persistence::Coder<FetchOptions>;
    using HTTPHeaderMapCoder = WTF::Persistence::Coder<HTTPHeaderMap>;
    using CSPResponseHeadersCoder = WTF::Persistence::Coder<ContentSecurityPolicyResponseHeaders>;
    using ResourceResponseCoder = WTF::Persistence::Coder<ResourceResponse>;

    static Ref<BackgroundFetchRecordLoaderClient> createRecordLoaderClient(BackgroundFetchEngine& engine, BackgroundFetchRecordIdentifier recordID) { return RecordLoaderClient::create(engine, recordID); }
    static void encodeUInt64(WTF::Persistence::Encoder& e, uint64_t v) { e << v; }
    static std::optional<uint64_t> decodeUInt64(WTF::Persistence::Decoder& d) { std::optional<uint64_t> v; d >> v; return v; }

private:
    static void encodeBool(WTF::Persistence::Encoder& e, bool v) { e << v; }
    static std::optional<bool> decodeBool(WTF::Persistence::Decoder& d) { std::optional<bool> v; d >> v; return v; }
    static void encodeUInt32(WTF::Persistence::Encoder& e, uint32_t v) { e << v; }
    static std::optional<uint32_t> decodeUInt32(WTF::Persistence::Decoder& d) { std::optional<uint32_t> v; d >> v; return v; }
    static ServiceWorkerByteVector takeEncoderBytes(const WTF::Persistence::Encoder& e) { return Vector<uint8_t> { e.span() }; }
    static SharedBufferRefPtr copySharedBuffer(const SharedBuffer& data) { return SharedBuffer::create(data.span()); }

    explicit BackgroundFetchEngine(SWServer& server)
        : m_server(server)
        , m_store(server.createBackgroundFetchStore())
    { }

    WEBCORE_EXPORT void destroySwiftState();
    void recordDidSendData(BackgroundFetchRecordIdentifier, uint64_t);
    void recordDidReceiveResponse(BackgroundFetchRecordIdentifier, ResourceResponse);
    void recordDidReceiveResponseBodyChunk(BackgroundFetchRecordIdentifier, const SharedBuffer&);
    void recordDidFinish(BackgroundFetchRecordIdentifier, ResourceError);

    WeakPtr<SWServer> m_server;
    const Ref<BackgroundFetchStore> m_store;
    const AtomicObjectIdentifier<BackgroundFetchEngine> m_swiftKey { AtomicObjectIdentifier<BackgroundFetchEngine>::generate() };
};

inline Ref<SWServer> SWServer::create(SWServerDelegate& delegate, Ref<SWOriginStore>&& originStore, bool processTerminationDelayEnabled, String&& registrationDatabaseDirectory, PAL::SessionID sessionID, bool shouldRunServiceWorkersOnMainThreadForTesting, bool hasServiceWorkerEntitlement, std::optional<unsigned> overrideServiceWorkerRegistrationCountTestingValue, ServiceWorkerIsInspectable isInspectable)
{
    return adoptRef(*new SWServer(delegate, WTF::move(originStore), processTerminationDelayEnabled, WTF::move(registrationDatabaseDirectory), sessionID, shouldRunServiceWorkersOnMainThreadForTesting, hasServiceWorkerEntitlement, overrideServiceWorkerRegistrationCountTestingValue, isInspectable));
}

inline SWServer::SWServer(SWServerDelegate& delegate, Ref<SWOriginStore>&& originStore, bool processTerminationDelayEnabled, String&& registrationDatabaseDirectory, PAL::SessionID sessionID, bool shouldRunServiceWorkersOnMainThreadForTesting, bool hasServiceWorkerEntitlement, std::optional<unsigned> overrideServiceWorkerRegistrationCountTestingValue, ServiceWorkerIsInspectable inspectable)
    : m_delegate(delegate)
    , m_originStore(WTF::move(originStore))
    , m_sessionID(sessionID)
{
    if (RefPtr store = delegate.createRegistrationStore(*this))
        lazyInitialize(m_registrationStore, Ref { *store });
    swiftInit(processTerminationDelayEnabled, WTF::move(registrationDatabaseDirectory), shouldRunServiceWorkersOnMainThreadForTesting, hasServiceWorkerEntitlement, overrideServiceWorkerRegistrationCountTestingValue, inspectable);
}

inline SWServer::~SWServer()
{
    close();
    swiftDestroy();
}

inline BackgroundFetchEngine& SWServer::backgroundFetchEngine()
{
    if (!m_backgroundFetchEngine)
        lazyInitialize(m_backgroundFetchEngine, BackgroundFetchEngine::create(*this));
    return *m_backgroundFetchEngine;
}

} // namespace WebCore
