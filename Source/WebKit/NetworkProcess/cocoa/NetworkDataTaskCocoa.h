/*
 * Copyright (C) 2016-2018 Apple Inc. All rights reserved.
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

#include "NetworkActivityTracker.h"
#include "NetworkDataTask.h"
#include "NetworkLoadParameters.h"
#include "NetworkTaskCocoa.h"
#include "SwiftStateKey.h"
#include <WebCore/AdvancedPrivacyProtections.h>
#include <WebCore/NetworkLoadMetrics.h>
#include <WebCore/PrivateClickMeasurement.h>
#include <WebCore/RegistrableDomain.h>
#include <wtf/CompletionHandler.h>
#include <wtf/RefCountable.h>
#include <wtf/RetainPtr.h>

OBJC_CLASS NSHTTPCookieStorage;
OBJC_CLASS NSURLSessionDataTask;
OBJC_CLASS NSURLSessionTask;
OBJC_CLASS NSMutableURLRequest;

namespace WebCore {
class PendingStreamState;
class RegistrableDomain;
class SharedBuffer;
enum class AdvancedPrivacyProtections : uint16_t;
}

namespace WebKit {

class Download;
class NetworkSessionCocoa;

// The ping's handler as setH2PingCallback builds it, with the finalizer that reports an error if it is dropped uncalled.
using H2PingHandler = WTF::CompletionHandlerWithFinalizer<void(std::expected<WTF::Seconds, WebCore::ResourceError>&&)>;
using H2PingHandlerArgument = WTF::MoveOnlyArgument<H2PingHandler>;

// What the Swift ping entry calls the handler with: the handler takes a `std::expected`, which these build in C++.
inline void callH2PingHandler(H2PingHandler& handler, double interval) { handler(WTF::Seconds(interval)); }
inline void callH2PingHandlerWithError(H2PingHandler& handler, const String& url) { handler(makeUnexpected(WebCore::internalError(URL { url }))); }

class SWIFT_PRIVATE_FILEID("WebKit/NetworkDataTaskCocoa.swift") SWIFT_NONSENDABLE NetworkDataTaskCocoa final : public NetworkDataTask, public NetworkTaskCocoa, public SwiftStateKey {
public:
    static Ref<NetworkDataTask> create(NetworkSession& session, NetworkDataTaskClient& client, const NetworkLoadParameters& parameters)
    {
        return adoptRef(*new NetworkDataTaskCocoa(session, client, parameters));
    }

    ~NetworkDataTaskCocoa();

    using TaskIdentifier = uint64_t;

    void didSendData(uint64_t totalBytesSent, uint64_t totalBytesExpectedToSend);
    void didReceiveChallenge(WebCore::AuthenticationChallenge&&, NegotiatedLegacyTLS, ChallengeCompletionHandler&&);
    void didNegotiateModernTLS(URL);
    void didCompleteWithError(WebCore::ResourceError, const WebCore::NetworkLoadMetrics&);
    void didReceiveResponse(WebCore::ResourceResponse&&, NegotiatedLegacyTLS, PrivateRelayed, ResponseCompletionHandler&&);
    void didReceiveData(const WebCore::SharedBuffer&);

    void willPerformHTTPRedirection(WebCore::ResourceResponse&&, WebCore::ResourceRequest&&, RedirectCompletionHandler&&);
    void transferSandboxExtensionToDownload(Download&);

    void cancel() override;
    void resume() override;
    void invalidateAndCancel() override { }
    NetworkDataTask::State state() const override;

    void setPendingDownloadLocation(const String&, SandboxExtension::Handle&&, bool /*allowOverwrite*/) override;
    String suggestedFilename() const override;

    WebCore::NetworkLoadMetrics& networkLoadMetrics() LIFETIME_BOUND { return m_networkLoadMetrics; }

    std::optional<WebCore::FrameIdentifier> frameID() const final { return m_frameID; }
    std::optional<WebCore::PageIdentifier> pageID() const final { return m_pageID; }
    std::optional<WebPageProxyIdentifier> webPageProxyID() const final { return m_webPageProxyID; }

    bool isInitiatedByWorker() const final { return m_isInitiatedByWorker; }

    bool navigationLosesFrameSpecificStorageAccess() const final { return m_navigationLosesFrameSpecificStorageAccess; }

    String description() const override;

    void setH2PingCallback(const URL&, CompletionHandler<void(std::expected<WTF::Seconds, WebCore::ResourceError>&&)>&&) override;
    void setPriority(WebCore::ResourceLoadPriority) override;

    void checkTAO(const WebCore::ResourceResponse&);

    OptionSet<WebCore::AdvancedPrivacyProtections> advancedPrivacyProtections() const { return m_advancedPrivacyProtections; }
    void needsCompressionDictionary(std::span<const uint8_t> sha256, CompletionHandler<void(RefPtr<WebCore::SharedBuffer>&&)>&&);

private:
    void initializeState(NetworkSessionCocoa&, std::optional<WebPageProxyIdentifier>, WebCore::RegistrableDomain, String firstPartyDomainString, WebCore::StoredCredentialsPolicy, std::optional<NavigatingToAppBoundDomain>);
    static void destroyState(uint64_t swiftKey, bool hasTask, intptr_t taskIdentifier);
    void setH2PingCallbackSwift(H2PingHandlerArgument, String urlString);
    void registerDataTask();
    // The request block of the constructor and the task's start-up: Swift (NetworkDataTaskCocoa.swift).
    WebCore::ResourceRequest prepareRequest(WebCore::ResourceRequest, URL, WebCore::StoredCredentialsPolicy, bool firstPartyDomainIsEmpty);
    void startTask(URL, WebCore::ResourceLoadPriority, bool preconnectOnly);
    // Access only, for the Swift above: the base's protected members.
    void setInitialAuthentication(String user, String password, WebCore::Credential initialCredential)
    {
        m_user = user;
        m_password = password;
        m_initialCredential = initialCredential;
    }
    void clearAuthenticationUserAndPassword()
    {
        m_user = String();
        m_password = String();
    }
    // The response's suggestedFilename with its UTF-16 code units, as an NSString converts to String, which a Swift String would not keep.
    String responseSuggestedFilename() const;
    bool siteIsolationEnabled() const { return m_siteIsolationEnabled; }
    void dropNoCorsCompressionDictionary()
    {
        if (m_compressionDictionary && m_compressionDictionary->isNoCors)
            m_compressionDictionary = std::nullopt;
    }
    // The redirect's credential, cross-origin header and first-party edits, before the client sees the request: Swift.
    WebCore::ResourceRequest prepareRedirectRequest(WebCore::ResourceRequest, URL redirectURL, bool redirectResponseIsNull);
    // The credential that answers a password-based challenge without the client, or the empty credential: Swift.
    WebCore::Credential passwordBasedCredential(WebCore::ProtectionSpace, WebCore::Credential proposedCredential, unsigned previousFailureCount, bool isUnauthorized, URL failureURL);
#if ENABLE(ADVANCED_PRIVACY_PROTECTIONS)
    void configureSessionForAdvancedPrivacyProtections();
#endif

    NetworkDataTaskCocoa(NetworkSession&, NetworkDataTaskClient&, const NetworkLoadParameters&);

    bool tryPasswordBasedAuthentication(WebCore::AuthenticationChallenge, ChallengeCompletionHandler&);
    void applySniffingPoliciesAndBindRequestToInferfaceIfNeeded(RetainPtr<NSURLRequest>&, bool shouldContentSniff, WebCore::ContentEncodingSniffingPolicy);

    void updateFirstPartyInfoForSession(URL);

    void updateCompressionDictionaryForRedirect(WebCore::ResourceRequest&);
    void failForUnavailableCompressionDictionary();

    NSURLSessionTask* task() const final;
    WebCore::StoredCredentialsPolicy storedCredentialsPolicy() const final { return m_storedCredentialsPolicy; }

    void setTimingAllowFailedFlag() final;

    void installPendingStreamProbe(WebCore::PendingStreamState&);

    RefPtr<SandboxExtension> m_sandboxExtension;
    const RetainPtr<NSURLSessionDataTask> m_task;
    WebCore::NetworkLoadMetrics m_networkLoadMetrics;
    Markable<WebCore::FrameIdentifier> m_frameID;
    Markable<WebCore::PageIdentifier> m_pageID;
    Markable<WebPageProxyIdentifier> m_webPageProxyID;

    bool m_isForMainResourceNavigationForAnyFrame { false };
    bool m_navigationLosesFrameSpecificStorageAccess { false };
    bool m_siteIsolationEnabled { false };
    const RefPtr<WebCore::SecurityOrigin> m_sourceOrigin;
    uint64_t m_requiredCookiesVersion { 0 };
    const OptionSet<WebCore::AdvancedPrivacyProtections> m_advancedPrivacyProtections;
    std::optional<CompressionDictionaryParameters> m_compressionDictionary;
};

void setPCMDataCarriedOnRequest(WebCore::PrivateClickMeasurement::PcmDataCarried, NSMutableURLRequest *);
// The task's host override and its preconnect, for NetworkDataTaskCocoa.swift's startTask.
void networkDataTaskCocoaHostOverride(NSURLSessionTask *, const URL&);
void networkDataTaskCocoaPreconnect(NSURLSessionTask *);
#if HAVE(SYSTEM_SUPPORT_FOR_ADVANCED_PRIVACY_PROTECTIONS)
// Whether a CNAME in the main document's registrable domain cloaks the request's host. It reads the request's own
// NSURLs, which a Swift reader would bridge.
bool networkDataTaskCocoaShouldBlockTrackersForThirdPartyCloaking(NSMutableURLRequest *);
#endif

} // namespace WebKit
