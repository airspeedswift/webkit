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

#include <wtf/CompletionHandler.h>
#include <wtf/MainThread.h>
#include <wtf/ObjectIdentifier.h>
#include <wtf/RefCountable.h>

namespace WebKit {

using VoidCallbackArgument = WTF::MoveOnlyArgument<CompletionHandler<void()>>;
using BoolCallbackArgument = WTF::MoveOnlyArgument<CompletionHandler<void(bool)>>;

inline void callOnMainRunLoopHandler(CompletionHandler<void()>&& fn) { callOnMainRunLoop([impl = std::unique_ptr<CompletionHandler<void()>::Impl>(fn.leak())] { impl ? impl->call() : void(); }); } // NOLINT

enum class SwiftStateKeyType { };

// The key of an object's state in a Swift StateTable, unique among all the objects that have one.
class SwiftStateKey {
public:
    uint64_t swiftKey() const { return m_swiftKey.toUInt64(); }

private:
    AtomicObjectIdentifier<SwiftStateKeyType> m_swiftKey { AtomicObjectIdentifier<SwiftStateKeyType>::generate() };
};

} // namespace WebKit
