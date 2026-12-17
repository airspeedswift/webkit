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

#include <WebCore/FrameIdentifier.h>
#include <WebCore/PageIdentifier.h>
#include <optional>
#include <wtf/Forward.h>
#include <wtf/Vector.h>
#include <wtf/WeakPtr.h>
#include <wtf/text/WTFString.h>

namespace WebKit {

class NetworkLoad;
class NetworkLoadChecker;
class NetworkLoadScheduler;
class PendingDownload;

// The instantiations of NetworkLoad's holders that the load's and its scheduler's Swift members take or keep
// (NetworkLoad.swift, NetworkLoadScheduler.swift).
using WeakPtrNetworkLoad = WeakPtr<NetworkLoad>;
using WeakPtrNetworkLoadChecker = WeakPtr<NetworkLoadChecker>;
using WeakPtrNetworkLoadScheduler = WeakPtr<NetworkLoadScheduler>;
using WeakPtrPendingDownload = WeakPtr<PendingDownload>;
using NetworkLoadVector = Vector<Ref<NetworkLoad>>;
using NetworkLoaderOptionalFrameIdentifier = std::optional<WebCore::FrameIdentifier>;
using NetworkLoaderOptionalPageIdentifier = std::optional<WebCore::PageIdentifier>;

// Deletes the Swift class a C++ owner holds, as its std::unique_ptr's deleter. The owner's constructor and destructor
// are in its .cpp, the one file that has the Swift class's declaration, so only that file instantiates the delete.
template<typename T> struct SwiftImplDeleter {
    void operator()(T* impl) const { delete impl; }
};

} // namespace WebKit
