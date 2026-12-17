// Copyright (C) 2026 Apple Inc. All rights reserved.
//
// Redistribution and use in source and binary forms, with or without
// modification, are permitted provided that the following conditions
// are met:
// 1. Redistributions of source code must retain the above copyright
//    notice, this list of conditions and the following disclaimer.
// 2. Redistributions in binary form must reproduce the above copyright
//    notice, this list of conditions and the following disclaimer in the
//    documentation and/or other materials provided with the distribution.
//
// THIS SOFTWARE IS PROVIDED BY APPLE INC. AND ITS CONTRIBUTORS ``AS IS''
// AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO,
// THE IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR
// PURPOSE ARE DISCLAIMED. IN NO EVENT SHALL APPLE INC. OR ITS CONTRIBUTORS
// BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR
// CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF
// SUBSTITUTE GOODS OR SERVICES; LOSS OF USE, DATA, OR PROFITS; OR BUSINESS
// INTERRUPTION) HOWEVER CAUSED AND ON ANY THEORY OF LIABILITY, WHETHER IN
// CONTRACT, STRICT LIABILITY, OR TORT (INCLUDING NEGLIGENCE OR OTHERWISE)
// ARISING IN ANY WAY OUT OF THE USE OF THIS SOFTWARE, EVEN IF ADVISED OF
// THE POSSIBILITY OF SUCH DAMAGE.

import WebKit_Internal

// The network loader's completion handlers, which its Swift calls and makes from closures. A member that Swift implements
// takes one in its MoveOnlyArgument box (NetworkDataTask.h, NetworkLoadClient.h, NetworkLoaderCompletionHandlers.h) and
// calls take() on it once. A handler of two or more arguments is called through its adapter to a handler of one struct
// (NetworkLoaderCompletionHandlers.h). CompletionHandler<void(String)> conforms as StatisticsStringCompletionHandler.
//
// A closure that owns a move-only value, such as a load deferred until an import completes, captures the value's
// MoveOnlyArgument box, which Swift copies by sharing the one value, and calls take() on it once when it runs:
//
//     let parameters: WebKit.NetworkResourceLoadParametersArgument = ...
//     server.importRegistrationsForOrigin(topOrigin, consuming: .init { schedule(parameters.take()) })

extension WebKit.ResponseCompletionHandler: CxxCompletionHandler {
    typealias Argument = WebCore.PolicyAction
}

extension WebKit.RedirectCompletionHandler: CxxConsumingCompletionHandler {
    typealias Argument = WebCore.ResourceRequest
}

extension WebKit.LocalNetworkAccessCompletionHandler: CxxCompletionHandler {
    typealias Argument = WebKit.OptionalResourceError
}

extension WebKit.NetworkLoaderUInt64CompletionHandler: CxxCompletionHandler {
    typealias Argument = UInt64
}

extension WebKit.NetworkLoaderPermissionStateCompletionHandler: CxxCompletionHandler {
    typealias Argument = WebCore.PermissionState
}

extension WebKit.NetworkLoaderStringVectorCompletionHandler: CxxConsumingCompletionHandler {
    typealias Argument = WebKit.NetworkLoaderStringVector
}

extension WebKit.NetworkLoaderRegistrableDomainSetCompletionHandler: CxxConsumingCompletionHandler {
    typealias Argument = WebKit.NetworkLoaderRegistrableDomainSet
}

// Off Darwin, InspectorStorageAgent.swift declares this conformance for the same specialization.
#if canImport(Darwin)
extension WebKit.NetworkLoaderCookieVectorCompletionHandler: CxxConsumingCompletionHandler {
    typealias Argument = WebKit.NetworkLoaderCookieVector
}
#endif

extension WebKit.SynchronousLoadResultCompletionHandler: CxxConsumingCompletionHandler {
    typealias Argument = WebKit.SynchronousLoadResult
}

extension WebKit.NetworkLoadCheckHandler: CxxConsumingCompletionHandler {
    typealias Argument = WebKit.NetworkLoadCheckResult
}

extension WebKit.NetworkLoadPreflightCompletionHandler: CxxConsumingCompletionHandler {
    typealias Argument = WebCore.ResourceError
}

#if ENABLE_CONTENT_EXTENSIONS
extension WebKit.ContentRuleListsCheckHandler: CxxConsumingCompletionHandler {
    typealias Argument = WebKit.ContentRuleListsCheckResult
}
#endif
