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

#include <WebCore/BackgroundFetch.h>
#include <WebCore/SWServer.h>
#include <span>
#include <wtf/RefCountable.h>
#include <wtf/TZoneMalloc.h>

namespace WebCore {

class BackgroundFetchStore;
class ResourceResponse;
class SWServer;

class BackgroundFetchEngine : public RefCountedAndCanMakeWeakPtr<BackgroundFetchEngine> {
    WTF_MAKE_TZONE_ALLOCATED(BackgroundFetchEngine);
public:
    static Ref<BackgroundFetchEngine> create(SWServer& swServer)
    {
        return adoptRef(*new BackgroundFetchEngine(swServer));
    }

    using BackgroundFetchRequestVector = Vector<BackgroundFetchRequest>;
    using BackgroundFetchRecordInformationVector = Vector<BackgroundFetchRecordInformation>;
    using ExceptionOrBackgroundFetchInformationCallback = CompletionHandler<void(std::expected<std::optional<BackgroundFetchInformation>, ExceptionData>&&)>;
    void startBackgroundFetch(SWServerRegistration&, String, BackgroundFetchRequestVector, BackgroundFetchOptions, SWServer::Connection::ExceptionOrBackgroundFetchInformationCallbackArgument);
    void backgroundFetchInformation(SWServerRegistration&, String, SWServer::Connection::ExceptionOrBackgroundFetchInformationCallbackArgument);
    using BackgroundFetchIdentifiersCallback = CompletionHandler<void(Vector<String>&&)>;
    void backgroundFetchIdentifiers(SWServerRegistration&, StringVectorCompletionHandlerArgument);
    using AbortBackgroundFetchCallback = CompletionHandler<void(bool)>;
    void abortBackgroundFetch(SWServerRegistration&, String, BoolCompletionHandlerArgument);
    using MatchBackgroundFetchCallback = CompletionHandler<void(Vector<BackgroundFetchRecordInformation>&&)>;
    void matchBackgroundFetch(SWServerRegistration&, String, RetrieveRecordsOptions, SWServer::Connection::MatchBackgroundFetchCallbackArgument);
    using RetrieveRecordResponseCallback = BackgroundFetch::RetrieveRecordResponseCallback;
    void retrieveRecordResponse(BackgroundFetchRecordIdentifier, SWServer::Connection::RetrieveRecordResponseCallbackArgument);
    using RetrieveRecordResponseBodyCallback = BackgroundFetch::RetrieveRecordResponseBodyCallback;
    void retrieveRecordResponseBody(BackgroundFetchRecordIdentifier, SWServer::Connection::RetrieveRecordResponseBodyCallbackArgument);

    void remove(SWServerRegistration&);

    WEBCORE_EXPORT WeakPtr<BackgroundFetch> backgroundFetch(const ServiceWorkerRegistrationKey&, const String&) const;
    WEBCORE_EXPORT void addFetchFromStore(std::span<const uint8_t>, CompletionHandler<void(const ServiceWorkerRegistrationKey&, const String&)>&&);

    WEBCORE_EXPORT void abortBackgroundFetch(ServiceWorkerRegistrationKey, String);
    WEBCORE_EXPORT void pauseBackgroundFetch(ServiceWorkerRegistrationKey, String);
    WEBCORE_EXPORT void resumeBackgroundFetch(ServiceWorkerRegistrationKey, String);
    WEBCORE_EXPORT void clickBackgroundFetch(ServiceWorkerRegistrationKey, String);

private:
    explicit BackgroundFetchEngine(SWServer&);

    void notifyBackgroundFetchUpdate(BackgroundFetch&);

    WeakPtr<SWServer> m_server;
    const Ref<BackgroundFetchStore> m_store;

    using FetchesMap = HashMap<String, Ref<BackgroundFetch>>;
    HashMap<ServiceWorkerRegistrationKey, FetchesMap> m_fetches;

    HashMap<BackgroundFetchRecordIdentifier, Ref<BackgroundFetch::Record>> m_records;
};

} // namespace WebCore
