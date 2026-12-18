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

#include "AuthenticationChallengeDisposition.h"
#include "AuthenticationManager.h"
#include "NetworkDataTask.h"
#include "NetworkLoadChecker.h"
#include "NetworkProcess.h"
#include "NetworkResourceLoadParameters.h"
#include "SwiftStateKey.h"
#include <WebCore/AuthenticationChallenge.h>
#include <WebCore/BackgroundFetchRecordLoader.h>
#include <WebCore/BackgroundFetchRequest.h>
#include <WebCore/ClientOrigin.h>
#include <WebCore/ResourceError.h>
#include <WebCore/ResourceRequest.h>
#include <wtf/CompletionHandler.h>
#include <wtf/RawPointer.h>
#include <wtf/RefCountable.h>
#include <wtf/StringPrintStream.h>
#include <wtf/TZoneMallocInlines.h> // NOLINT
#include <wtf/WeakPtr.h>

namespace WebKit {

class SWIFT_SHARED_REFERENCE(.ref, .deref) SWIFT_RETURNED_AS_UNRETAINED_BY_DEFAULT SWIFT_PRIVATE_FILEID("WebKit/ServiceWorkerFetchTask.swift") BackgroundFetchLoad final : public RefCounted<BackgroundFetchLoad>, public WebCore::BackgroundFetchRecordLoader, public NetworkDataTaskClient, public SwiftStateKey {
    WTF_MAKE_TZONE_ALLOCATED_INLINE(BackgroundFetchLoad);
public:
    using ChallengeHandlerArgument = WTF::MoveOnlyArgument<ChallengeCompletionHandler>;
    using ResponseHandlerArgument = WTF::MoveOnlyArgument<ResponseCompletionHandler>;

    SWIFT_UNSAFE void ref() const final { RefCounted::ref(); }
    SWIFT_UNSAFE void deref() const final { RefCounted::deref(); }

    static Ref<BackgroundFetchLoad> create(NetworkProcess& networkProcess, PAL::SessionID sessionID,
        WebCore::BackgroundFetchRecordLoaderClient& backgroundFetchRecordLoaderClient,
        const WebCore::BackgroundFetchRequest& backgroundFetchRequest, size_t responseDataSize,
        const WebCore::ClientOrigin& clientOrigin)
    {
        return adoptRef(*new BackgroundFetchLoad(networkProcess, sessionID, backgroundFetchRecordLoaderClient, backgroundFetchRequest, responseDataSize, clientOrigin));
    }

    ~BackgroundFetchLoad() { abort(); }

private:
    BackgroundFetchLoad(NetworkProcess& networkProcess, PAL::SessionID sessionID, WebCore::BackgroundFetchRecordLoaderClient& client, const WebCore::BackgroundFetchRequest& request, size_t responseDataSize, const WebCore::ClientOrigin& clientOrigin)
        : m_sessionID(WTF::move(sessionID))
        , m_client(client)
        , m_request(request.internalRequest)
        , m_networkLoadChecker(NetworkLoadChecker::create(nullptr, nullptr, WebCore::FetchOptions { request.options }, m_sessionID, std::nullopt, WebCore::HTTPHeaderMap { request.httpHeaders }, URL { m_request.url() }, URL { }, clientOrigin.clientOrigin.securityOrigin(), clientOrigin.topOrigin.securityOrigin(), RefPtr<WebCore::SecurityOrigin> { }, WebCore::PreflightPolicy::Consider, String { request.referrer }, true, OptionSet<WebCore::AdvancedPrivacyProtections> { }))
    {
        swiftStart(networkProcess, request, responseDataSize);
    }

    NODELETE const URL& currentURL() const LIFETIME_BOUND { return m_networkLoadChecker->url(); }

    // NetworkDataTaskClient
    void willPerformHTTPRedirection(WebCore::ResourceResponse&& redirectResponse, WebCore::ResourceRequest&& request, RedirectCompletionHandler&& completionHandler) final
    {
        m_networkLoadChecker->checkRedirection(WebCore::ResourceRequest { }, WTF::move(request), WTF::move(redirectResponse), nullptr, [weakThis = WeakPtr { *this }, completionHandler = WTF::move(completionHandler)](auto&& result) mutable {
            RefPtr protectedThis = weakThis;
            if (!protectedThis)
                return completionHandler({ });
            if (!result.has_value()) {
                protectedThis->didFinish(result.error());
                return completionHandler({ });
            }
            completionHandler(protectedThis->swiftValidateRedirectionRequest(WTF::move(result->redirectRequest)));
        });
    }
    void didReceiveChallenge(WebCore::AuthenticationChallenge&& challenge, NegotiatedLegacyTLS negotiatedLegacyTLS, ChallengeCompletionHandler&& completionHandler) final { swiftDidReceiveChallenge(WTF::move(challenge), negotiatedLegacyTLS, WTF::move(completionHandler)); }
    void didReceiveResponse(WebCore::ResourceResponse&& response, NegotiatedLegacyTLS, PrivateRelayed, ResponseCompletionHandler&& completionHandler) final { swiftDidReceiveResponse(WTF::move(response), WTF::move(completionHandler)); }
    void didReceiveData(const WebCore::SharedBuffer&) final;
    void didCompleteWithError(const WebCore::ResourceError& error, const WebCore::NetworkLoadMetrics&) final { swiftDidCompleteWithError(error); }
    void didSendData(uint64_t totalBytesSent, uint64_t totalBytesExpectedToSend) final;
    void wasBlocked() final;
    void cannotShowURL() final;
    void wasBlockedByRestrictions() final;
    void wasBlockedByDisabledFTP() final;

    // WebCore::BackgroundFetchRecordLoader
    void abort() final;

    void swiftStart(NetworkProcess&, WebCore::BackgroundFetchRequest, size_t responseDataSize);
    void loadRequest(NetworkProcess&, WebCore::ResourceRequest);
    void didFinish(WebCore::ResourceError);
    WebCore::ResourceRequest swiftValidateRedirectionRequest(WebCore::ResourceRequest);
    void swiftDidReceiveChallenge(WebCore::AuthenticationChallenge, NegotiatedLegacyTLS, ChallengeHandlerArgument);
    void swiftDidReceiveResponse(WebCore::ResourceResponse, ResponseHandlerArgument);
    void swiftDidCompleteWithError(WebCore::ResourceError);

    void startNetworkLoadCheck(NetworkProcess& networkProcess)
    {
        m_networkLoadChecker->check(WebCore::ResourceRequest { m_request }, nullptr, [weakThis = WeakPtr { *this }, networkProcess = Ref { networkProcess }](auto&& result) {
            RefPtr protectedThis = weakThis;
            if (!protectedThis)
                return;
            WTF::switchOn(result, [&](WebCore::ResourceError& error) {
                protectedThis->didFinish(error);
            }, [](NetworkLoadChecker::RedirectionTriplet&) {
                ASSERT_NOT_REACHED();
                return;
            }, [&](WebCore::ResourceRequest& request) {
                protectedThis->loadRequest(networkProcess, WTF::move(request));
            });
        });
    }
    WeakPtr<BackgroundFetchLoad> weakPtrForSwift() { return *this; }
    Ref<NetworkDataTask> createDataTask(NetworkSession& session, const NetworkLoadParameters& parameters) { return NetworkDataTask::create(session, *this, parameters); }
    URL currentURLValue() const { return currentURL(); }
    Ref<WebCore::SecurityOrigin> checkerTopOrigin() const { return *m_networkLoadChecker->topOrigin(); }
    Ref<WebCore::SecurityOrigin> checkerOrigin() const { return *m_networkLoadChecker->origin(); }
    WebCore::FetchOptions checkerOptions() const { return m_networkLoadChecker->options(); }
    bool hasClient() const { return !!m_client; }
    Ref<WebCore::BackgroundFetchRecordLoaderClient> protectedClient() const { return *m_client; }
    static bool isServerTrustEvaluation(const WebCore::AuthenticationChallenge& challenge) { return challenge.protectionSpace().authenticationScheme() == WebCore::ProtectionSpace::AuthenticationScheme::ServerTrustEvaluationRequested; }
    void forwardServerTrustChallenge(WebCore::AuthenticationChallenge challenge, NegotiatedLegacyTLS negotiatedLegacyTLS, ChallengeHandlerArgument completionHandler) { NetworkProcess::singleton().authenticationManager().didReceiveAuthenticationChallenge(m_sessionID, { }, nullptr, WTF::move(challenge), negotiatedLegacyTLS, completionHandler.take()); }

    PAL::SessionID m_sessionID;
    WeakPtr<WebCore::BackgroundFetchRecordLoaderClient> m_client;
    WebCore::ResourceRequest m_request;
    RefPtr<NetworkDataTask> m_task;
    const Ref<NetworkLoadChecker> m_networkLoadChecker;
    Vector<Ref<WebCore::BlobDataFileReference>> m_blobFiles;
};

}
