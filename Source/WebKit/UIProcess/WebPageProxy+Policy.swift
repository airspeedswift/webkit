// Copyright (C) 2010-2026 Apple Inc. All rights reserved.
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

extension WebKit.WebFrameProxy {
    fileprivate borrowing func urlCopy() -> WTF.URL {
        // FIXME: (rdar://145054011) Remove `unsafe` when possible.
        #if compiler(>=6.2) && hasFeature(ImportUnsafeCxxMethodsAsAlwaysUnsafe)
        unsafe url().pointee // Safety: copied out while the frame is borrowed, before anything can change it.
        #else
        unsafe __urlUnsafe().pointee // Safety: copied out while the frame is borrowed, before anything can change it.
        #endif
    }
}

extension API.Navigation {
    fileprivate borrowing func agentClusterAssignmentCopy() -> WebCore.AgentClusterAssignment? {
        // FIXME: (rdar://145054011) Remove `unsafe` when possible.
        #if compiler(>=6.2) && hasFeature(ImportUnsafeCxxMethodsAsAlwaysUnsafe)
        unsafe agentClusterAssignment().pointee.value // Safety: copied out while the navigation is borrowed.
        #else
        unsafe __agentClusterAssignmentUnsafe().pointee.value // Safety: copied out while the navigation is borrowed.
        #endif
    }

    fileprivate borrowing func agentClusterOriginCopy() -> WebCore.SecurityOriginData {
        // FIXME: (rdar://145054011) Remove `unsafe` when possible.
        #if compiler(>=6.2) && hasFeature(ImportUnsafeCxxMethodsAsAlwaysUnsafe)
        unsafe agentClusterOrigin().pointee // Safety: copied out while the navigation is borrowed.
        #else
        unsafe __agentClusterOriginUnsafe().pointee // Safety: copied out while the navigation is borrowed.
        #endif
    }
}

extension WTF.URL {
    fileprivate var isTrustworthyForSecureContext: Bool {
        !protocolIsData() && WebCore.isURLPotentiallyTrustworthy(self)
    }
}

// Members of WebPageProxy that decide the policy and the agent cluster of a navigation.
extension WebKit.WebPageProxy {
    @cxx
    @implementation
    func topLevelCreationURL(_ url: WTF.URL, _ isMainFrame: Bool) -> WTF.URL {
        guard !isMainFrame, let mainFrame = mainFrame() else {
            return url
        }
        return mainFrame.urlCopy()
    }

    // https://html.spec.whatwg.org/multipage/webappapis.html#secure-context
    // An about:blank document is only as trustworthy as the origin it inherits from its creator, such as a popup's opener.
    @cxx
    @implementation
    func topLevelIsSecureContext(_ url: WTF.URL, _ isMainFrame: Bool) -> Bool {
        guard !isMainFrame, let mainFrame = mainFrame() else {
            return url.isTrustworthyForSecureContext
        }

        let mainFrameURL = mainFrame.urlCopy()
        if WebCore.SecurityPolicy.shouldInheritSecurityOriginFromOwner(mainFrameURL) {
            return mainFrame.securityOrigin().get().isPotentiallyTrustworthy()
        }
        return mainFrameURL.isTrustworthyForSecureContext
    }

    // https://html.spec.whatwg.org/multipage/webappapis.html#obtain-similar-origin-window-agent
    // The keying is recorded when the document is created, so a load that never commits doesn't affect later ones.
    @cxx
    @implementation
    func recordAgentClusterKeying(_ navigation: borrowing API.Navigation) {
        guard let assignment = navigation.agentClusterAssignmentCopy(), assignment.identifier.value != nil,
            assignment.documentIsolationPolicy == .None
        else {
            return
        }
        _ = browsingContextGroup().resolveAgentClusterKeying(navigation.agentClusterOriginCopy(), assignment.isOriginKeyed)
    }

    // A load that continues in another process skips the navigation action decision there.
    @cxx
    @implementation
    func updateAgentClusterAssignmentForContinuingLoad(
        _ navigation: API.Navigation,
        _ group: WebKit.BrowsingContextGroup,
        _ isMainFrame: Bool
    ) {
        let hasSubstituteData = navigation.hasSubstituteData()
        let url: WTF.URL
        if hasSubstituteData {
            let baseURL = navigation.substituteDataBaseURL()
            // The same URL as WTF::aboutBlankURL(), which Swift sees only as a pointer to the shared value.
            url =
                baseURL.isEmpty()
                ? WTF.URL.fromAbsoluteString(WTF.String(stringLiteral: "about:blank")) : WTF.URL.fromAbsoluteString(baseURL)
        } else {
            url = navigation.currentRequestURL()
        }
        let request = WebKit.AgentClusterRequest.forNavigationAction(
            url,
            topLevelCreationURL(url, isMainFrame),
            hasSubstituteData ? .Yes : .No
        )
        let assigned = group.assignAgentCluster(request, .OnCommit)
        navigation.setAgentClusterAssignment(request.origin, assigned.first, consuming: assigned.second)
    }
}
