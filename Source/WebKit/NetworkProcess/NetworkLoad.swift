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

// The load's decisions that are Swift's. The load's C++ entry (NetworkLoad.cpp) keeps the task, the client, the
// session, the load's parameters and its current request, which C++ that stays reads by reference; it keeps the
// throttling emulator, the members that ask or tell the load's client, and those that keep a completion handler past
// their return or reach the AuthenticationManager or the data task.

// The identifiers the loads' scheduler names them by: a counter that only increases, so no two loads share one.
@MainActor
private var lastNetworkLoadIdentifier: UInt64 = 0

/// A network load's own decisions.
///
/// Its C++ entry, `NetworkLoad`, is the load's task's client and is held by the load's C++ clients. It calls these
/// with values, and applies what they return.
@_expose(Cxx)
public final class NetworkLoadImpl {
    private let loadIdentifier: UInt64
    private let frameID: WebKit.NetworkLoaderOptionalFrameIdentifier
    private let pageID: WebKit.NetworkLoaderOptionalPageIdentifier

    /// A load's name in its scheduler, and the frame and page its parameters name.
    public init(
        _ identifier: UInt64,
        _ frameID: WebKit.NetworkLoaderOptionalFrameIdentifier,
        _ pageID: WebKit.NetworkLoaderOptionalPageIdentifier
    ) {
        self.loadIdentifier = identifier
        self.frameID = frameID
        self.pageID = pageID
    }

    /// A name for a new load in its scheduler, which no other load shares.
    ///
    /// Main thread only, as the load is.
    public static func createIdentifier() -> UInt64 {
        MainActor.assumeIsolated {
            // A UInt64 incremented once per load does not wrap; the overflow check traps if it did.
            lastNetworkLoadIdentifier += 1
            return lastNetworkLoadIdentifier
        }
    }

    /// The load's name in its scheduler, which no other load shares.
    public func identifier() -> UInt64 {
        loadIdentifier
    }

    /// The frame the load is for, if its parameters name one.
    public func webFrameID() -> WebKit.NetworkLoaderOptionalFrameIdentifier {
        frameID
    }

    /// The page the load is for, if its parameters name one.
    public func webPageID() -> WebKit.NetworkLoaderOptionalPageIdentifier {
        pageID
    }

    /// The redirected request, made by the same requester as the request it replaces.
    ///
    /// The entry stores it as the load's current request and sends it to its client.
    public func willPerformHTTPRedirection(
        _ request: consuming WebCore.ResourceRequest,
        _ replacedRequester: WebCore.ResourceRequestRequester
    ) -> WebCore.ResourceRequest {
        var redirectedRequest = request
        redirectedRequest.setRequester(replacedRequester)
        return redirectedRequest
    }

    /// Tells the UI process that the load's page negotiated modern TLS for url.
    ///
    /// The entry calls this only for a load whose parameters name its page's proxy.
    public func didNegotiateModernTLS(_ pageProxyID: WebKit.WebPageProxyIdentifier, _ url: consuming WTF.URL) {
        guard let connection = WebKit.networkProcessParentConnection().get() else {
            return
        }
        // The network process's messages to the UI process have no destination (AuxiliaryProcess::messageSenderDestinationID).
        Messages.NetworkProcessProxy.sendDidNegotiateModernTLS(connection, 0, pageProxyID, url)
    }
}

extension WebKit.NetworkLoad {
    // Hands the load to its session's scheduler, which starts it; a load whose task has no session stays unscheduled.
    @cxx
    @implementation
    @MainActor
    func startWithScheduling() {
        guard let session = m_task.get()?.networkSession() else {
            return
        }
        let scheduler = loadScheduler(of: session)
        m_scheduler = WebKit.WeakPtrNetworkLoadScheduler(scheduler, .Yes)
        scheduler.schedule(self)
    }

    // Safety: the session holds its scheduler in a RefPtr for its whole life and the caller holds the session, and the
    // scheduler is reference counted, so the value returned here retains it before anything can drop it.
    private func loadScheduler(of session: WebKit.NetworkSession) -> WebKit.NetworkLoadScheduler {
        unsafe session.networkLoadScheduler()
    }

    /// The bundle identifier the load's session attributes the page's loads to, or a null string for a load whose
    /// task has no session.
    func attributedBundleIdentifier(_ pageID: WebKit.WebPageProxyIdentifier) -> WTF.String {
        m_task.get()?.networkSession()?.attributedBundleIdentifierFromPageIdentifier(pageID) ?? WTF.String()
    }
}
