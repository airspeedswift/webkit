/*
 * Copyright (C) 2017 Apple Inc. All rights reserved.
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

#include "NetworkDataTask.h"
#include "NetworkLoadForward.h"
#include "WebPageProxyIdentifier.h"
#include <WebCore/FrameIdentifier.h>
#include <WebCore/NetworkLoadInformation.h>
#include <WebCore/PageIdentifier.h>
#include <WebCore/StoredCredentialsPolicy.h>
#include <pal/SessionID.h>
#include <wtf/CompletionHandler.h>
#include <wtf/TZoneMalloc.h>

namespace WebCore {
class ResourceError;
class SecurityOrigin;
class SharedBuffer;
enum class AdvancedPrivacyProtections : uint16_t;
}

namespace WebKit {

class NetworkProcess;
class NetworkResourceLoader;
#ifndef __swift__
class NetworkCORSPreflightCheckerImpl;
#endif

// The template types NetworkCORSPreflightCheckerImpl's C++ entry points take, by names its generated header can use.
using NetworkCORSPreflightAdvancedPrivacyProtections = OptionSet<WebCore::AdvancedPrivacyProtections>;
using NetworkCORSPreflightWebPageProxyID = Markable<WebPageProxyIdentifier>;

// The preflight's own state and decisions are the Swift class NetworkCORSPreflightCheckerImpl
// (NetworkCORSPreflightChecker.swift). This class is the network data task's client, which C++ calls through
// NetworkDataTaskClient, and keeps the caller's request and origins, the task and the completion handler, which
// NetworkCORSPreflightChecker.swift can read.
class SWIFT_PRIVATE_FILEID("WebKit/NetworkCORSPreflightChecker.swift") NetworkCORSPreflightChecker final : public RefCounted<NetworkCORSPreflightChecker>, private NetworkDataTaskClient {
    WTF_MAKE_TZONE_ALLOCATED(NetworkCORSPreflightChecker);
public:
    SWIFT_UNSAFE void ref() const final { RefCounted::ref(); }
    SWIFT_UNSAFE void deref() const final { RefCounted::deref(); }

    struct Parameters {
        WebCore::ResourceRequest originalRequest;
        Ref<WebCore::SecurityOrigin> sourceOrigin;
        Ref<WebCore::SecurityOrigin> topOrigin;
        String referrer;
        String userAgent;
        PAL::SessionID sessionID;
        Markable<WebPageProxyIdentifier> webPageProxyID;
        WebCore::StoredCredentialsPolicy storedCredentialsPolicy;
        bool allowPrivacyProxy { true };
        OptionSet<WebCore::AdvancedPrivacyProtections> advancedPrivacyProtections;
        bool includeFetchMetadata { false };
    };
    using CompletionCallback = CompletionHandler<void(WebCore::ResourceError&&)>;

    static Ref<NetworkCORSPreflightChecker> create(NetworkResourceLoader* networkResourceLoader, Parameters&& parameters, bool shouldCaptureExtraNetworkLoadMetrics, CompletionCallback&& completionCallback)
    {
        return adoptRef(*new NetworkCORSPreflightChecker(networkResourceLoader, WTF::move(parameters), shouldCaptureExtraNetworkLoadMetrics, WTF::move(completionCallback)));
    }
    ~NetworkCORSPreflightChecker();

    void startPreflight();

    WebCore::NetworkTransactionInformation takeInformation();

private:
    NetworkCORSPreflightChecker(NetworkResourceLoader*, Parameters&&, bool shouldCaptureExtraNetworkLoadMetrics, CompletionCallback&&);

    void willPerformHTTPRedirection(WebCore::ResourceResponse&&, WebCore::ResourceRequest&&, RedirectCompletionHandler&&) final;
    void didReceiveChallenge(WebCore::AuthenticationChallenge&&, NegotiatedLegacyTLS, ChallengeCompletionHandler&&) final;
    void didReceiveResponse(WebCore::ResourceResponse&&, NegotiatedLegacyTLS, PrivateRelayed, ResponseCompletionHandler&&) final;
    void didReceiveData(const WebCore::SharedBuffer&) final;
    void didCompleteWithError(const WebCore::ResourceError&, const WebCore::NetworkLoadMetrics&) final;
    void didSendData(uint64_t totalBytesSent, uint64_t totalBytesExpectedToSend) final;
    void wasBlocked() final;
    void cannotShowURL() final;
    void wasBlockedByRestrictions() final;
    void wasBlockedByDisabledFTP() final;

    void completePreflight(WebCore::ResourceError&&);
    // NetworkCORSPreflightChecker.swift implements this, which reads the source origin.
    WebCore::ResourceRequest preflightRequest() const;

    // The Swift class, which Swift sees as an incomplete class of its own: a C++ declaration of the Swift class's
    // name would shadow it there.
#ifndef __swift__
    using Impl = NetworkCORSPreflightCheckerImpl;
#else
    class Impl;
#endif
    WebCore::ResourceRequest m_originalRequest;
    const Ref<WebCore::SecurityOrigin> m_sourceOrigin;
    const Ref<WebCore::SecurityOrigin> m_topOrigin;
    String m_referrer;
    PAL::SessionID m_sessionID;
    Markable<WebPageProxyIdentifier> m_webPageProxyID;
    WebCore::StoredCredentialsPolicy m_storedCredentialsPolicy;
    bool m_includeFetchMetadata { false };
    std::unique_ptr<Impl, SwiftImplDeleter<Impl>> m_impl;
    CompletionCallback m_completionCallback;
    RefPtr<NetworkDataTask> m_task;
    WeakPtr<NetworkResourceLoader> m_networkResourceLoader;
};

} // namespace WebKit
