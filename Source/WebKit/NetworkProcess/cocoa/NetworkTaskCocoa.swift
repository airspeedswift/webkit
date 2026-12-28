// Copyright (C) 2023-2026 Apple Inc. All rights reserved.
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

#if WTF_PLATFORM_COCOA

import Foundation
import WebKit_Internal

/// The third-party cookie blocking decision for a task's request.
///
/// `request` is owned by the C++ caller, which lends it for the call: the task's constructor passes its own request
/// (NetworkDataTaskCocoa, WebSocketTask), and a redirect passes the request it is about to complete with. It is passed on
/// to `NetworkStorageSession::thirdPartyCookieBlockingDecisionForRequest` and
/// `NetworkSession::isRequestToKnownCrossSiteTracker`, which read it during the call only.
@_expose(Cxx)
func networkTaskCocoaThirdPartyCookieBlockingDecision(
    _ session: WebKit.NetworkSession?,
    _ request: WebCore.ResourceRequest,
    _ frameID: WebKit.OptionalFrameIdentifier,
    _ webPageProxyID: WebKit.OptionalWebPageProxyIdentifier,
    _ storedCredentialsPolicy: WebCore.StoredCredentialsPolicy,
    _ shouldRelaxThirdPartyCookieBlocking: WebCore.ShouldRelaxThirdPartyCookieBlocking,
    _ isInitiatedByWorker: Bool,
    _ navigationLosesFrameSpecificStorageAccess: Bool
) -> WebCore.ThirdPartyCookieBlockingDecision {
    guard let session else {
        preconditionFailure("A task's session outlives the task's cookie blocking decisions.")
    }
    var decision: WebCore.ThirdPartyCookieBlockingDecision =
        storedCredentialsPolicy == .EphemeralStateless ? .All : .None
    if let storageSession = session.networkStorageSession(), !WebKit.NetworkStorageSession.shouldBlockCookies(decision) {
        decision = storageSession.thirdPartyCookieBlockingDecisionForRequest(
            request,
            frameID,
            webPageProxyID,
            shouldRelaxThirdPartyCookieBlocking,
            WebKit.NetworkSession.isRequestToKnownCrossSiteTracker(request),
            isInitiatedByWorker,
            navigationLosesFrameSpecificStorageAccess
        )
    }

    let latchedDecision = request.latchedThirdPartyCookieBlockingDecision()
    if latchedDecision == .All {
        return .All
    }
    #if ENABLE_OPT_IN_PARTITIONED_COOKIES
    if latchedDecision == .AllExceptPartitioned && decision == .None {
        return .AllExceptPartitioned
    }
    #endif

    return decision
}

/// The process-wide cookie storage of the tasks that use no stored credentials: private, and it accepts no cookie.
///
/// Made once, on first use, by the C++ maker (`_initWithIdentifier:private:` is not an initializer to Swift). It is
/// never destroyed, so the C++ callers' raw pointer stays valid.
private let statelessCookieStorage = makeNeverAcceptingCookieStorage()

private func makeNeverAcceptingCookieStorage() -> HTTPCookieStorage {
    let storage = WebKit.makeStatelessCookieStorage()
    storage.cookieAcceptPolicy = .never
    return storage
}

@_expose(Cxx)
func networkTaskCocoaStatelessCookieStorage() -> HTTPCookieStorage {
    assert(statelessCookieStorage.cookies?.isEmpty ?? true)
    return statelessCookieStorage
}

/// The remote address of the task's last transaction, an ASCII numeric address, so the String bridge changes nothing.
@_expose(Cxx)
func networkTaskCocoaLastRemoteIPAddress(_ task: URLSessionTask) -> NSString? {
    task._incompleteTaskMetrics?.transactionMetrics.last?.remoteAddress as NSString?
}

/// Gives the task the same-site and top-level-navigation facts of its request, for the SameSite cookie policy.
///
/// `request` is owned by the C++ caller, which lends it for the call and which this reads during the call only.
@_expose(Cxx)
func networkTaskCocoaUpdateTaskWithFirstPartyForSameSiteCookies(_ task: URLSessionTask, _ request: WebCore.ResourceRequest) {
    if request.isSameSiteUnspecified() {
        return
    }
    // HAVE(FOUNDATION_WITH_SAME_SITE_COOKIE_SUPPORT) is PLATFORM(MAC) || PLATFORM(IOS) || PLATFORM(VISION).
    #if WTF_PLATFORM_MAC || WTF_PLATFORM_IOS || WTF_PLATFORM_VISION
    task._siteForCookies = request.isSameSite() ? task.currentRequest?.url : WTF.URL.emptyNSURL()
    task._isTopLevelNavigation = request.isTopSite()
    #endif
}

#if ENABLE_OPT_IN_PARTITIONED_COOKIES
/// Installs the cookie transform of a third-party request, which puts the cookies its response sets in the request's
/// cookie partition.
///
/// Only the C++'s partition arm, under `CFN_COOKIE_ACCEPTS_POLICY_PARTITION`, calls this, and the partitioning is done
/// here.
///
/// `request` is owned by the C++ caller, which lends it for the call: the task's constructor passes its own request
/// (NetworkDataTaskCocoa, WebSocketTask), and a redirect passes the request it is about to complete with. It is passed on
/// to `NetworkStorageSession::cookiePartitionIdentifier`, which reads it during the call only. The transform captures the
/// partition as a Swift string, not the request. `needsPartitionedCookies` is `Quirks::needsPartitionedCookies(request)`,
/// which the C++ caller reads, since Swift cannot see `Quirks`.
@_expose(Cxx)
func networkTaskCocoaSetCookieTransformForThirdPartyRequest(
    _ session: WebKit.NetworkSession?,
    _ task: URLSessionTask,
    _ request: WebCore.ResourceRequest,
    _ isRedirect: Bool,
    _ needsPartitionedCookies: Bool
) {
    assert(request.isThirdParty())
    if !request.isThirdParty() {
        return
    }

    assert(task._cookieTransformCallback == nil || isRedirect)
    task._cookieTransformCallback = nil

    if !needsPartitionedCookies {
        return
    }

    guard let session else {
        preconditionFailure("A task's session outlives the task's cookie transforms.")
    }
    guard let storageSession = session.networkStorageSession(), storageSession.isOptInCookiePartitioningEnabled() else {
        return
    }

    let cookiePartition = WebKit.NetworkStorageSession.cookiePartitionIdentifier(request).description
    let transform: @Sendable ([HTTPCookie]?) -> [HTTPCookie]? = { [weak task, cookiePartition] cookiesSetInResponse in
        guard task != nil, let cookiesSetInResponse, !cookiesSetInResponse.isEmpty else {
            return cookiesSetInResponse
        }

        // FIXME: Consider making these session cookies, as well.
        if cookiePartition.isEmpty {
            return cookiesSetInResponse
        }
        #if CFN_COOKIE_ACCEPTS_POLICY_PARTITION
        return cookiesSetInResponse.compactMap { WebCore.CookieStorageSession.setCookiePartition($0, cookiePartition) }
        #else
        return cookiesSetInResponse
        #endif
    }
    task._cookieTransformCallback = transform
}

/// Names the task's storage partition after its request's cookie partition, when the session partitions cookies on opt-in.
///
/// Only the C++'s partition arm, under `CFN_COOKIE_ACCEPTS_POLICY_PARTITION`, calls this.
///
/// `request` is owned by the C++ caller, which lends it for the call: the task's constructor passes its own request
/// (NetworkDataTaskCocoa, WebSocketTask), and a redirect passes the request it is about to complete with. It is passed on
/// to `NetworkStorageSession::cookiePartitionIdentifier`, which reads it during the call only.
@_expose(Cxx)
func networkTaskCocoaUpdateTaskWithStoragePartitionIdentifier(
    _ session: WebKit.NetworkSession?,
    _ task: URLSessionTask,
    _ request: WebCore.ResourceRequest
) {
    guard let session else {
        preconditionFailure("A task's session outlives the task's storage partition updates.")
    }
    guard let storageSession = session.networkStorageSession(), storageSession.isOptInCookiePartitioningEnabled() else {
        return
    }

    task._storagePartitionIdentifier = WebKit.NetworkStorageSession.cookiePartitionIdentifier(request).description
}
#endif // ENABLE_OPT_IN_PARTITIONED_COOKIES

#endif // WTF_PLATFORM_COCOA
