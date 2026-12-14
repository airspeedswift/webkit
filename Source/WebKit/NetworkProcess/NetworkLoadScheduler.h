/*
 * Copyright (C) 2021 Apple Inc. All rights reserved.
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

#include "NetworkLoadForward.h"
#include <WebCore/LoadSchedulingMode.h>
#include <WebCore/NetworkLoadMetrics.h>
#include <WebCore/PageIdentifier.h>
#include <WebCore/ResourceError.h>
#include <wtf/RefCountedAndCanMakeWeakPtr.h>
#include <wtf/TZoneMalloc.h>
#include <wtf/WeakPtr.h>

namespace WebCore {
class ResourceError;
}

namespace WebKit {

class NetworkLoad;

// The scheduler's members are Swift's (NetworkLoadScheduler.swift), and so is its state, named by m_swiftStateToken.
class SWIFT_PRIVATE_FILEID("WebKit/NetworkLoadScheduler.swift") NetworkLoadScheduler : public RefCountedAndCanMakeWeakPtr<NetworkLoadScheduler> {
    WTF_MAKE_TZONE_ALLOCATED(NetworkLoadScheduler);
public:
    static Ref<NetworkLoadScheduler> create()
    {
        return adoptRef(*new NetworkLoadScheduler);
    }

    ~NetworkLoadScheduler();

    // Swift implements the members taking a value by value: a C++ reference is not safe there.
    SWIFT_MAIN_ACTOR void schedule(NetworkLoad&);
    // A load that goes, or loses its task, before it completes; and one that completed, with its metrics.
    SWIFT_MAIN_ACTOR void unschedule(NetworkLoad&);
    SWIFT_MAIN_ACTOR void unscheduleCompletedLoad(NetworkLoad&, WebCore::NetworkLoadMetrics);

    SWIFT_MAIN_ACTOR void startedPreconnectForMainResource(URL, String userAgent);
    SWIFT_MAIN_ACTOR void finishedPreconnectForMainResource(URL, String userAgent, WebCore::ResourceError);

    SWIFT_MAIN_ACTOR void setResourceLoadSchedulingMode(WebCore::PageIdentifier, WebCore::LoadSchedulingMode);
    SWIFT_MAIN_ACTOR void prioritizeLoads(NetworkLoadVector);
    SWIFT_MAIN_ACTOR void clearPageData(WebCore::PageIdentifier);

    SWIFT_MAIN_ACTOR size_t http1XOriginCountForTesting();
    SWIFT_MAIN_ACTOR void updateOriginProtocolInfoForTesting(String protocolHostAndPort, String alpnProtocolID);

    // Implemented in Swift: the scheduler's Swift state, made for the scheduler and destroyed with it.
    SWIFT_MAIN_ACTOR uint64_t createSwiftState();
    SWIFT_MAIN_ACTOR static void destroySwiftState(uint64_t token);
    uint64_t swiftStateToken() const { return m_swiftStateToken; }

private:
    NetworkLoadScheduler();

    const uint64_t m_swiftStateToken { createSwiftState() };
};

}
