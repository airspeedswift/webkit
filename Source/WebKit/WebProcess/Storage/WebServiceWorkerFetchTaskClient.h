/*
 * Copyright (C) 2017-2025 Apple Inc. All rights reserved.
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
#include "FormDataReference.h"
#include "SwiftStateKey.h"
#include <WebCore/FetchLoader.h>
#include <WebCore/FetchLoaderClient.h>
#include <WebCore/NetworkLoadMetrics.h>
#include <WebCore/ResourceResponse.h>
#include <WebCore/ServiceWorkerFetch.h>
#include <WebCore/ServiceWorkerThreadProxy.h>
#include <WebCore/ServiceWorkerTypes.h>
#include <WebCore/SharedBuffer.h>
#include <wtf/RefCountable.h>
#include <wtf/SwiftBridging.h>
#include <wtf/TZoneMallocInlines.h> // NOLINT

namespace WebKit {

class SWIFT_PRIVATE_FILEID("WebKit/WebSWClientConnection.swift") WebServiceWorkerFetchTaskClient final : public WebCore::ServiceWorkerFetch::Client, public SwiftStateKey {
    WTF_DEPRECATED_MAKE_FAST_ALLOCATED(WebServiceWorkerFetchTaskClient);
public:
    using CancelledCallbackArgument = WTF::MoveOnlyArgument<Function<void()>>;

    static Ref<WebServiceWorkerFetchTaskClient> create(Ref<IPC::Connection>&& connection, WebCore::ServiceWorkerIdentifier serviceWorkerIdentifier, WebCore::SWServerConnectionIdentifier serverConnectionIdentifier, WebCore::FetchIdentifier fetchTaskIdentifier, bool needsContinueDidReceiveResponseMessage)
    {
        return adoptRef(*new WebServiceWorkerFetchTaskClient(WTF::move(connection), serviceWorkerIdentifier, serverConnectionIdentifier, fetchTaskIdentifier, needsContinueDidReceiveResponseMessage));
    }

    ~WebServiceWorkerFetchTaskClient() override { destroyState(); }

    void setCancelledCallbackImpl(CancelledCallbackArgument callback)
    {
        ASSERT(!m_cancelledCallback);
        m_cancelledCallback = callback.take();
    }
    void invokeCancelledCallbackIfNeeded()
    {
        if (auto fn = std::exchange(m_cancelledCallback, { }))
            fn();
    }

    class BlobLoader final : public RefCounted<BlobLoader>, public WebCore::FetchLoaderClient {
        WTF_MAKE_TZONE_ALLOCATED_INLINE(BlobLoader);
    public:
        static Ref<BlobLoader> create(WebServiceWorkerFetchTaskClient& client) { return adoptRef(*new BlobLoader(client)); }

        void didReceiveResponse(std::optional<WebCore::ResourceLoaderIdentifier>, const WebCore::ResourceResponse&) final { }
        void didReceiveData(const WebCore::SharedBuffer& data) final
        {
            if (RefPtr client = m_client)
                client->didReceiveBlobChunk(data);
        }
        void didFail(const WebCore::ResourceError& error) final
        {
            if (RefPtr client = m_client)
                client->didFail(error);
        }
        void didSucceed(const WebCore::NetworkLoadMetrics&) final
        {
            if (RefPtr client = m_client)
                client->didFinishBlobLoading();
        }
        void ref() const final { RefCounted::ref(); }
        void deref() const final { RefCounted::deref(); }
        RefPtr<WebCore::FetchLoader> startLoading(WebCore::ServiceWorkerThreadProxy& proxy, const URL& url) { return proxy.createBlobLoader(*this, url); }

        RefPtr<WebCore::FetchLoader> loader;

    private:
        explicit BlobLoader(WebServiceWorkerFetchTaskClient& client)
            : m_client(client)
        { }
        ThreadSafeWeakPtr<WebServiceWorkerFetchTaskClient> m_client;
    };

    void setBlobLoader(BlobLoader* loader) { m_blobLoader = loader; }
    void continueDidReceiveResponse();
    void convertFetchToDownload();

private:
    WebServiceWorkerFetchTaskClient(Ref<IPC::Connection>&& connection, WebCore::ServiceWorkerIdentifier serviceWorkerIdentifier, WebCore::SWServerConnectionIdentifier serverConnectionIdentifier, WebCore::FetchIdentifier fetchIdentifier, bool needsContinueDidReceiveResponseMessage)
    {
        initializeState(connection.get(), serviceWorkerIdentifier, serverConnectionIdentifier, fetchIdentifier, needsContinueDidReceiveResponseMessage);
    }

    void initializeState(IPC::Connection&, WebCore::ServiceWorkerIdentifier, WebCore::SWServerConnectionIdentifier, WebCore::FetchIdentifier, bool needsContinueDidReceiveResponseMessage);
    void destroyState();

    void didReceiveResponse(WebCore::ResourceResponse, URL firstResponseURL) final;
    void didReceiveRedirection(WebCore::ResourceResponse) final;
    void didReceiveData(const WebCore::SharedBuffer&) final;
    void didReceiveFormDataAndFinish(WebCore::FormData&) final;
    void didFail(WebCore::ResourceError) final;
    void didFinish(WebCore::NetworkLoadMetrics) final;
    void didNotHandle() final;
    void doCancel() final;
    void setCancelledCallback(CancelledCallbackArgument) final;
    void usePreload() final;
    void contextIsStopping() final;

    void didReceiveBlobChunk(const WebCore::SharedBuffer&);
    void didFinishBlobLoading();

    RefPtr<BlobLoader> m_blobLoader;
    Function<void()> m_cancelledCallback;
    RefPtr<WebCore::FormData> m_pendingFormData;
    std::optional<WebCore::ResourceError> m_pendingError;
    WebCore::NetworkLoadMetrics m_pendingMetrics;
    URL m_pendingBlobURL;
};

} // namespace WebKit
