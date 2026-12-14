/*
 * Copyright (C) 2026 Apple Inc. All rights reserved.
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

#include "CurlResponse.h"
#include "CurlSwiftBoundaryTypes.h"
#include "ProtectionSpace.h"
#include "ResourceError.h"
#include "ResourceRequest.h"
#include "SharedBuffer.h"
#include <wtf/Function.h>
#include <wtf/Noncopyable.h>
#include <wtf/SwiftBridging.h>
#include <wtf/TZoneMalloc.h>
#include <wtf/ThreadSafeRefCounted.h>

namespace WebCore {

class CurlRequest;

// What the request's transfer tells the one that made the request, on the main thread, until the client is invalidated.
struct CurlRequestNotifications {
    Function<void(CurlRequest&, unsigned long long bytesSent, unsigned long long totalBytesToBeSent)> didSendData;
    Function<void(CurlRequest&, CurlResponse)> didReceiveResponse;
    Function<void(CurlRequest&, Ref<SharedBuffer>)> didReceiveData;
    Function<void(CurlRequest&, NetworkLoadMetrics)> didComplete;
    Function<void(CurlRequest&, ResourceError, CertificateInfo)> didFailWithError;
};

// A request's curl transfer. Its state and its transfer are Swift's (CurlRequest.swift), by the identifier it holds.
// invalidateClient, setAuthenticationScheme, setUserPass, isServerTrustEvaluationDisabled, disableServerTrustEvaluation,
// enableLocalhostAlias, resume, cancel, user, password and completeDidReceiveResponse are implemented in
// CurlRequest.swift, where the transfer calls the notifications.
class SWIFT_PRIVATE_FILEID("WebCore/CurlRequest.swift") CurlRequest final : public ThreadSafeRefCounted<CurlRequest> {
    WTF_MAKE_TZONE_ALLOCATED(CurlRequest);
    WTF_MAKE_NONCOPYABLE(CurlRequest);
public:
    enum class CaptureNetworkLoadMetrics : uint8_t {
        Basic,
        Extended
    };

    static Ref<CurlRequest> create(const ResourceRequest& request, CurlRequestNotifications&& notifications, CaptureNetworkLoadMetrics captureMetrics = CaptureNetworkLoadMetrics::Basic)
    {
        return adoptRef(*new CurlRequest(request, WTF::move(notifications), captureMetrics));
    }

    WEBCORE_EXPORT ~CurlRequest();

    WEBCORE_EXPORT void invalidateClient();
    WEBCORE_EXPORT void setAuthenticationScheme(ProtectionSpace::AuthenticationScheme);
    WEBCORE_EXPORT void setUserPass(String user, String password);
    WEBCORE_EXPORT bool isServerTrustEvaluationDisabled();
    WEBCORE_EXPORT void disableServerTrustEvaluation();
    WEBCORE_EXPORT void enableLocalhostAlias();

    WEBCORE_EXPORT void resume();
    WEBCORE_EXPORT void cancel();

    const ResourceRequest& resourceRequest() const LIFETIME_BOUND { return m_request; }
    // For Swift, which cannot hold the reference above safely.
    ResourceRequest resourceRequestCopy() const { return m_request; }
    WEBCORE_EXPORT String user();
    WEBCORE_EXPORT String password();

    // Processing for DidReceiveResponse
    WEBCORE_EXPORT void completeDidReceiveResponse();

    CurlTransferIdentifier transferIdentifier() const { return m_transferIdentifier; }

private:
    WEBCORE_EXPORT CurlRequest(const ResourceRequest&, CurlRequestNotifications&&, CaptureNetworkLoadMetrics);

    const CurlRequestNotifications m_notifications;
    const ResourceRequest m_request;
    const CurlTransferIdentifier m_transferIdentifier;
};

} // namespace WebCore
