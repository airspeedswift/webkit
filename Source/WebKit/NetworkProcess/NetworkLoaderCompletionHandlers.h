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

#include <WebCore/Cookie.h>
#include <WebCore/PermissionState.h>
#include <WebCore/RegistrableDomain.h>
#include <WebCore/ResourceError.h>
#include <WebCore/ResourceResponse.h>
#include <wtf/CompletionHandler.h>
#include <wtf/HashSet.h>
#include <wtf/RefCountable.h>
#include <wtf/Vector.h>
#include <wtf/text/WTFString.h>

namespace WebKit {

struct NetworkResourceLoadParameters;

// The completion handlers the network loader's Swift calls or makes, by the name Swift knows them by. Each has its
// conformance in NetworkLoaderCompletionHandlers.swift. A handler of one argument conforms as it is. A handler of two
// or more arguments is adapted here to a handler of one struct of them, since a Swift closure takes one argument: Swift
// calls the adapter and then the one-argument handler.

// The load parameters a member Swift implements takes. Swift calls take() on it once (NetworkSession.h names the same
// type for the parked-loader claim).
using NetworkResourceLoadParametersArgument = WTF::MoveOnlyArgument<NetworkResourceLoadParameters>;

// The argument types, by the name Swift knows them by.
using NetworkLoaderStringVector = Vector<String>;
using NetworkLoaderRegistrableDomainSet = HashSet<WebCore::RegistrableDomain>;
using NetworkLoaderCookieVector = Vector<WebCore::Cookie>;

using NetworkLoaderUInt64CompletionHandler = CompletionHandler<void(uint64_t)>;
using NetworkLoaderPermissionStateCompletionHandler = CompletionHandler<void(WebCore::PermissionState)>;
using NetworkLoaderStringVectorCompletionHandler = CompletionHandler<void(NetworkLoaderStringVector&&)>;
using NetworkLoaderRegistrableDomainSetCompletionHandler = CompletionHandler<void(NetworkLoaderRegistrableDomainSet&&)>;
using NetworkLoaderCookieVectorCompletionHandler = CompletionHandler<void(NetworkLoaderCookieVector&&)>;

// The reply of a synchronous load (NetworkConnectionToWebProcess::performSynchronousLoad), which the loader takes as
// it is, and the one-argument handler Swift replies through without a loader.
using SynchronousLoadReply = CompletionHandler<void(const WebCore::ResourceError&, const WebCore::ResourceResponse, Vector<uint8_t>&&)>;
using SynchronousLoadReplyArgument = WTF::MoveOnlyArgument<SynchronousLoadReply>;

struct SynchronousLoadResult {
    WebCore::ResourceError error;
    WebCore::ResourceResponse response;
    Vector<uint8_t> data;
};
using SynchronousLoadResultCompletionHandler = CompletionHandler<void(SynchronousLoadResult&&)>;

inline SynchronousLoadResultCompletionHandler adaptSynchronousLoadReply(SynchronousLoadReply&& reply)
{
    return [reply = WTF::move(reply)](SynchronousLoadResult&& result) mutable {
        reply(result.error, result.response, WTF::move(result.data));
    };
}

} // namespace WebKit
