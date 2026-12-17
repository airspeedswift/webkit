/*
 * Copyright (C) 2018 Sony Interactive Entertainment Inc.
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
#include "NetworkDataTask.h"
#include "NetworkLoadParameters.h"
#include <WebCore/AuthenticationChallenge.h>
#include <WebCore/CurlRequest.h>
#include <WebCore/FrameIdentifier.h>
#include <WebCore/ProtectionSpace.h>
#include <WebCore/ResourceResponse.h>
#include <WebCore/ShouldRelaxThirdPartyCookieBlocking.h>
#include <wtf/FileHandle.h>
#include <wtf/MonotonicTime.h>
#include <wtf/SwiftBridging.h>

namespace WebCore {
class SharedBuffer;
}

namespace WebKit {

// resume, cancel, invalidateAndCancel, state, setTimingAllowFailedFlag, shouldStartHTTPRedirection,
// shouldRedirectAsGET, continueHTTPRedirection, continueProxyAuthentication, continueServerTrustEvaluation,
// restartWithCredential, continueHttpAuthentication, curlDidSendData, curlDidComplete, curlDidFailWithError,
// invokeDidReceiveResponse, blockCookies and deleteDownloadFile are implemented in NetworkDataTaskCurl.swift.
class SWIFT_PRIVATE_FILEID("WebKit/NetworkDataTaskCurl.swift") NetworkDataTaskCurl final : public NetworkDataTask {
public:
    static Ref<NetworkDataTask> create(NetworkSession& session, NetworkDataTaskClient& client, const NetworkLoadParameters& parameters)
    {
        return adoptRef(*new NetworkDataTaskCurl(session, client, parameters));
    }

    ~NetworkDataTaskCurl();

private:
    enum class RequestStatus {
        NewRequest,
        ReusedRequest
    };

    NetworkDataTaskCurl(NetworkSession&, NetworkDataTaskClient&, const NetworkLoadParameters&);

    void cancel() override;
    void resume() override;
    void invalidateAndCancel() override;
    NetworkDataTask::State state() const override;
    void setTimingAllowFailedFlag() final;

    // By value, so that Swift can call it (C++ callers move their request in).
    Ref<WebCore::CurlRequest> createCurlRequest(WebCore::ResourceRequest, RequestStatus = RequestStatus::NewRequest);
    // The curl request's notifications (createCurlRequest).
    void curlDidSendData(WebCore::CurlRequest&, unsigned long long, unsigned long long);
    void curlDidReceiveResponse(WebCore::CurlRequest&, WebCore::CurlResponse&&);
    void curlDidReceiveData(WebCore::CurlRequest&, Ref<WebCore::SharedBuffer>&&);
    // By value, so that Swift can implement them (the notifications move their arguments in); main thread only, as
    // the download manager they reach is.
    SWIFT_MAIN_ACTOR void curlDidComplete(WebCore::CurlRequest&, WebCore::NetworkLoadMetrics);
    SWIFT_MAIN_ACTOR void curlDidFailWithError(WebCore::CurlRequest&, WebCore::ResourceError, WebCore::CertificateInfo);

    SWIFT_MAIN_ACTOR void invokeDidReceiveResponse();
    // NetworkDataTask::didReceiveResponse with the task's response, for invokeDidReceiveResponse's Swift body: the
    // five-argument form does not import (its std::optional<WebCore::IPAddress>).
    void didReceiveCurrentResponse(ResponseCompletionHandler&& completionHandler) { didReceiveResponse(WebCore::ResourceResponse(m_response), NegotiatedLegacyTLS::No, PrivateRelayed::No, std::nullopt, WTF::move(completionHandler)); }

    bool shouldStartHTTPRedirection();
    bool shouldRedirectAsGET(WebCore::ResourceRequest, bool crossOrigin);
    void willPerformHTTPRedirection();
    void continueHTTPRedirection(WebCore::ResourceRequest, bool didChangeCredential);
    // By value, for NetworkDataTaskCurl.swift.
    WebCore::Credential initialCredentialCopy() const { return m_initialCredential; }
    WebCore::ResourceRequest requestWithReferrerRestrictedIfNeeded(WebCore::ResourceRequest request) { restrictRequestReferrerToOriginIfNeeded(request); return request; }

    void tryHttpAuthentication(WebCore::AuthenticationChallenge&&);
    SWIFT_MAIN_ACTOR void continueHttpAuthentication(WebCore::AuthenticationChallenge, AuthenticationChallengeDisposition, WebCore::Credential);
    // For NetworkDataTaskCurl.swift, which cannot reach the credential storage (a reference into the storage session).
    void storeCredentialForChallenge(const WebCore::Credential&, const WebCore::AuthenticationChallenge&);
    void tryProxyAuthentication(WebCore::AuthenticationChallenge&&);
    SWIFT_MAIN_ACTOR void continueProxyAuthentication(WebCore::AuthenticationChallenge, AuthenticationChallengeDisposition, WebCore::Credential);
    void setProxyCredential(WebCore::Credential);
    void tryServerTrustEvaluation(WebCore::AuthenticationChallenge&&);
    void continueServerTrustEvaluation(WebCore::AuthenticationChallenge, AuthenticationChallengeDisposition, WebCore::Credential);
    void restartWithCredential(WebCore::ProtectionSpace, WebCore::Credential);

    void appendCookieHeader(WebCore::ResourceRequest&);
    void handleCookieHeaders(const WebCore::ResourceRequest&, const WebCore::CurlResponse&);

    bool shouldBlockCookies(const WebCore::ResourceRequest&);
    void blockCookies();

    void updateNetworkLoadMetrics(WebCore::NetworkLoadMetrics&);

    void setPendingDownloadLocation(const String&, SandboxExtension::Handle&&, bool /*allowOverwrite*/) override;
    String suggestedFilename() const override;
    void deleteDownloadFile();
    // By value, for NetworkDataTaskCurl.swift.
    String pendingDownloadLocationCopy() const { return pendingDownloadLocation(); }

    Markable<WebCore::FrameIdentifier> m_frameID;
    Markable<WebPageProxyIdentifier> m_webPageProxyID;
    const RefPtr<WebCore::SecurityOrigin> m_sourceOrigin;

    State m_state { State::Suspended };

    RefPtr<WebCore::CurlRequest> m_curlRequest;
    WebCore::ResourceResponse m_response;
    unsigned m_redirectCount { 0 };
    unsigned m_authFailureCount { 0 };

    bool m_allowOverwriteDownload { false };
    FileSystem::FileHandle m_downloadDestinationFile;

    bool m_blockingCookies { false };

    MonotonicTime m_startTime;
    bool m_failsTAOCheck { false };
    bool m_hasCrossOriginRedirect { false };
} DERIVED_CLASS_SWIFT_SHARED_REFERENCE(.ref, .deref);

} // namespace WebKit
