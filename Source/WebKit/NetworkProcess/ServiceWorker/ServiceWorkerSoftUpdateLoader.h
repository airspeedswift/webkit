/*
 * Copyright (C) 2019 Apple Inc. All rights reserved.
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

#include "NetworkLoadClient.h"
#include "NetworkLoadParameters.h"
#include "SwiftStateKey.h"
#include <WebCore/CertificateInfo.h>
#include <WebCore/ContentSecurityPolicyResponseHeaders.h>
#include <WebCore/CrossOriginEmbedderPolicy.h>
#include <WebCore/FetchOptions.h>
#include <WebCore/ServiceWorkerJob.h>
#include <WebCore/ServiceWorkerJobData.h>
#include <WebCore/TextResourceDecoder.h>
#include <WebCore/WorkerFetchResult.h>
#include <wtf/CheckedPtr.h>
#include <wtf/CompletionHandler.h>
#include <wtf/TZoneMallocInlines.h> // NOLINT
#include <wtf/WeakPtr.h>

namespace WebKit {

class NetworkLoad;
class NetworkSession;

class SWIFT_PRIVATE_FILEID("WebKit/ServiceWorkerSoftUpdateLoader.swift") ServiceWorkerSoftUpdateLoader final : public NetworkLoadClient, public RefCounted<ServiceWorkerSoftUpdateLoader>, public SwiftStateKey {
    WTF_MAKE_TZONE_ALLOCATED_INLINE(ServiceWorkerSoftUpdateLoader);
    WTF_OVERRIDE_DELETE_FOR_CHECKED_PTR(ServiceWorkerSoftUpdateLoader);
public:
    using Handler = CompletionHandler<void(WebCore::WorkerFetchResult&&)>;
    template<typename Session = NetworkSession>
    static Ref<ServiceWorkerSoftUpdateLoader> create(Session& session, WebCore::ServiceWorkerJobData&& jobData, bool shouldRefreshCache, WebCore::ResourceRequest&& request, Handler&& completionHandler)
    {
        return adoptRef(*new ServiceWorkerSoftUpdateLoader(session, WTF::move(jobData), shouldRefreshCache, WTF::move(request), WTF::move(completionHandler)));
    }
    ~ServiceWorkerSoftUpdateLoader() { swiftDestroy(); }

    SWIFT_UNSAFE void ref() const final { RefCounted::ref(); }
    SWIFT_UNSAFE void deref() const final { RefCounted::deref(); }

private:
    template<typename Session>
    ServiceWorkerSoftUpdateLoader(Session& session, WebCore::ServiceWorkerJobData&& jobData, bool shouldRefreshCache, WebCore::ResourceRequest&& request, Handler&& completionHandler)
        : m_completionHandler(WTF::move(completionHandler))
        , m_jobData(WTF::move(jobData))
        , m_session(session)
    {
        swiftStart(session, shouldRefreshCache, WTF::move(request));
    }

    // NetworkLoadClient.
    void didSendData(uint64_t bytesSent, uint64_t totalBytesToBeSent) final { }
    bool isSynchronous() const final { return false; }
    bool isAllowedToAskUserForCredentials() const final { return false; }
    void willSendRedirectedRequest(WebCore::ResourceRequest&&, WebCore::ResourceRequest&&, WebCore::ResourceResponse&&, CompletionHandler<void(WebCore::ResourceRequest&&)>&& completionHandler) final
    {
        fail(WebCore::ResourceError { WebCore::ResourceError::Type::Cancellation });
        completionHandler({ });
    }
    void didReceiveResponse(WebCore::ResourceResponse&& response, PrivateRelayed, ResponseCompletionHandler&& completionHandler) final
    {
        completionHandler(policyForResponse(WTF::move(response)));
    }
    void didReceiveBuffer(const WebCore::FragmentedSharedBuffer& buffer) final { decodeBuffer(buffer); }
    void didFinishLoading(const WebCore::NetworkLoadMetrics& metrics) final { swiftDidFinishLoading(WebCore::NetworkLoadMetrics { metrics }); }
    void didFailLoading(const WebCore::ResourceError& error) final { fail(WebCore::ResourceError { error }); }

    void swiftStart(NetworkSession&, bool shouldRefreshCache, WebCore::ResourceRequest);
    void swiftDestroy();
    void swiftDidFinishLoading(WebCore::NetworkLoadMetrics);
    void fail(WebCore::ResourceError);
    void didComplete();
    WebCore::ResourceError processResponse(WebCore::ResourceResponse);
    WebCore::PolicyAction policyForResponse(WebCore::ResourceResponse);

    WeakPtr<ServiceWorkerSoftUpdateLoader> weakPtrForSwift() { return *this; }
    Ref<NetworkLoad> createNetworkLoad(NetworkLoadParameters, NetworkSession&);
    void completeFetch(std::optional<WebCore::ResourceError> error)
    {
        if (!m_completionHandler)
            return;
        if (error)
            return m_completionHandler(WebCore::workerFetchError(WTF::move(*error)));
        if (m_decoder)
            m_script.append(m_decoder->flush());
        m_completionHandler({ WebCore::ScriptBuffer { m_script.toString() }, m_jobData.scriptURL, m_certificateInfo, m_contentSecurityPolicy, m_crossOriginEmbedderPolicy, m_referrerPolicy, { } });
    }
    void decodeBuffer(const WebCore::FragmentedSharedBuffer& buffer)
    {
        if (!m_decoder)
            lazyInitialize(m_decoder, WebCore::TextResourceDecoder::create(WebCore::TextResourceDecoder::ContentType::PlainText, m_responseEncoding.isEmpty() ? PAL::UTF8Encoding() : PAL::TextEncoding(m_responseEncoding)));
        buffer.forEachSegment([&](auto segment) {
            if (segment.size())
                m_script.append(m_decoder->decode(segment));
        });
    }
    static WebCore::CertificateInfo certificateInfo(const WebCore::ResourceResponse& response) { return *response.certificateInfo(); }
    static String textEncodingName(const WebCore::ResourceResponse& response) { return response.textEncodingName(); }
    static WebCore::CrossOriginEmbedderPolicy obtainCrossOriginEmbedderPolicy(const WebCore::ResourceResponse& response) { return WebCore::obtainCrossOriginEmbedderPolicy(response, WebCore::IsSecureContext::Yes, WebCore::CredentiallessSupport::No, nullptr); }

    Handler m_completionHandler;
    WebCore::ServiceWorkerJobData m_jobData;
    WeakPtr<NetworkSession> m_session;

    String m_responseEncoding;
    String m_referrerPolicy;
    WebCore::ContentSecurityPolicyResponseHeaders m_contentSecurityPolicy;
    WebCore::CrossOriginEmbedderPolicy m_crossOriginEmbedderPolicy;

    const RefPtr<WebCore::TextResourceDecoder> m_decoder;
    StringBuilder m_script;
    WebCore::CertificateInfo m_certificateInfo;
};

} // namespace WebKit
