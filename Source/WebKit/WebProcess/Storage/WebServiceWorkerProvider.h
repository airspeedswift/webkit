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

#include "NetworkProcessConnection.h"
#include "SwiftStateKey.h"
#include "WebProcess.h"
#include "WebSWClientConnection.h"
#include <WebCore/ServiceWorkerProvider.h>
#include <wtf/NeverDestroyed.h>
#include <wtf/SwiftBridging.h>

namespace WebKit {

class WebServiceWorkerProvider final : public WebCore::ServiceWorkerProvider {
public:
    NODELETE static WebServiceWorkerProvider& singleton()
    {
        static NeverDestroyed<WebServiceWorkerProvider> provider;
        return provider;
    }

    void updateThrottleState(bool isThrottleable)
    {
        if (RefPtr connection = WebProcess::singleton().existingNetworkProcessConnection()) {
            Ref swConnection = connection->serviceWorkerConnection();
            if (isThrottleable != swConnection->isThrottleable())
                swConnection->updateThrottleState();
        }
    }

private:
    friend NeverDestroyed<WebServiceWorkerProvider>;
    WebServiceWorkerProvider() = default;

    Ref<WebCore::SWClientConnection> serviceWorkerConnection() final
    {
        return WebProcess::singleton().ensureNetworkProcessConnection().serviceWorkerConnection();
    }
    RefPtr<WebCore::SWClientConnection> existingServiceWorkerConnection() final
    {
        if (RefPtr connection = WebProcess::singleton().existingNetworkProcessConnection())
            return &connection->serviceWorkerConnection();
        return nullptr;
    }
    void terminateWorkerForTesting(WebCore::ServiceWorkerIdentifier identifier, CompletionHandler<void()>&& callback) final
    {
        WebProcess::singleton().ensureNetworkProcessConnection().serviceWorkerConnection().terminateWorkerForTesting(identifier, WTF::move(callback));
    }
};

} // namespace WebKit
