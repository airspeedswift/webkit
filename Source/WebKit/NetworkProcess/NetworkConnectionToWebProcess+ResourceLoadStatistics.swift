// Copyright (C) 2012-2026 Apple Inc. All rights reserved.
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

// The domain of a message's C++-decoded IPC::Untrusted<RegistrableDomain> argument, opened without a validation procedure
// (IPC::UnvalidatedReason::NeedsReview). The C++ handlers this replaced opened the domain the same way and then checked it
// themselves (logUserInteraction: NetworkProcess::allowsFirstPartyForCookies; the others pass it to the statistics store
// unchecked), so the Swift handlers keep those checks and add none. Each argument is taken once, by the handler it is
// passed to.
// FIXME: Replace NeedsReview with a validation procedure when the C++ handlers' follow-up does.
private func takeDomain(_ argument: CxxDecodedArguments.NetworkConnectionToWebProcess.LogUserInteractionDomain) -> IPCTypes.RegistrableDomain {
    guard let domain = unsafe WebKit.takeUnvalidatedNeedsReview(argument).value else {
        fatalError("a C++-decoded argument is taken once")
    }
    return IPCTypes.RegistrableDomain(string: IPCCoding.WTFString.swiftString(WebKit.ResourceLoadStatisticsStore.string(domain)))
}

@MainActor
extension WebKit.NetworkConnectionToWebProcess {
    // MARK: Login status and user interaction

    func isLoggedIn(connection: IPC.Connection, domain: CxxDecodedArguments.NetworkConnectionToWebProcess.IsLoggedInDomain) async -> Bool {
        let domain = takeDomain(domain)
        guard let store = resourceLoadStatisticsForSwift() else {
            return false
        }
        return await store.isLoggedIn(domain)
    }

    func setLoginStatus(
        connection: IPC.Connection,
        domain: CxxDecodedArguments.NetworkConnectionToWebProcess.SetLoginStatusDomain,
        loggedInStatus: IPCTypes.IsLoggedIn,
        lastAuthentication: IPCTypes.LoginStatus?
    ) async {
        let domain = takeDomain(domain)
        let loginStatus: WebCore.LoginStatus?
        if let lastAuthentication {
            loginStatus = WebCore.LoginStatus(lastAuthentication)
        } else if isLoginStatusAPIRequiresWebAuthnEnabled() {
            // LoginStatus::create() with an empty username fails only for an empty domain.
            let registrableDomain = WebCore.RegistrableDomain.fromIPC(domain)
            guard !registrableDomain.isEmpty() else {
                return
            }
            loginStatus = WebCore.LoginStatus(
                registrableDomain,
                WTF.String(""),
                .HTTPStateToken,
                Self.unmanagedLoginStatusAuthenticationType(),
                WTF.WallTime.now(),
                Self.loginStatusTimeToLiveAuthentication()
            )
        } else {
            loginStatus = nil
        }
        guard let store = resourceLoadStatisticsForSwift() else {
            return
        }
        store.setLoginStatus(consuming: .fromIPC(domain), .init(loggedInStatus), consuming: loginStatus.map { .init($0) } ?? .init())
    }

    func logUserInteraction(connection: IPC.Connection, domain: CxxDecodedArguments.NetworkConnectionToWebProcess.LogUserInteractionDomain) {
        let domain = takeDomain(domain)
        guard
            WebKit.NetworkProcess.singleton()
                .allowsFirstPartyForCookies(webProcessIdentifier(), .fromIPC(domain))
        else {
            assertionFailure()
            return
        }
        guard let store = resourceLoadStatisticsForSwift() else {
            return
        }
        store.logUserInteraction(domain) {}
    }

    // MARK: Storage access

    func hasStorageAccess(
        connection: IPC.Connection,
        subFrameDomain: CxxDecodedArguments.NetworkConnectionToWebProcess.HasStorageAccessSubFrameDomain,
        topFrameDomain: CxxDecodedArguments.NetworkConnectionToWebProcess.HasStorageAccessTopFrameDomain,
        frameID: IPCTypes.FrameIdentifier,
        webPageProxyID: IPCTypes.WebPageProxyIdentifier,
        reply: consuming NetworkConnectionToWebProcessHasStorageAccessReply
    ) {
        let subFrameDomain = takeDomain(subFrameDomain)
        let topFrameDomain = takeDomain(topFrameDomain)
        guard let store = resourceLoadStatisticsForSwift() else {
            hasCookiesForSwift(.fromIPC(subFrameDomain), StatisticsBoolReplies.shared.add(reply.completionHandler()))
            return
        }
        store.hasStorageAccess(subFrameDomain, topFrameDomain, frameID, webPageProxyID, then: reply.completionHandler())
    }

    func requestStorageAccess(
        connection: IPC.Connection,
        subFrameDomain: CxxDecodedArguments.NetworkConnectionToWebProcess.RequestStorageAccessSubFrameDomain,
        topFrameDomain: CxxDecodedArguments.NetworkConnectionToWebProcess.RequestStorageAccessTopFrameDomain,
        frameID: IPCTypes.FrameIdentifier,
        webPageProxyID: IPCTypes.WebPageProxyIdentifier,
        scope: IPCTypes.StorageAccessScope,
        hasUserGestureOrNoUserGestureRequired: IPCTypes.HasUserGestureOrNoUserGestureRequired,
        reply: consuming NetworkConnectionToWebProcessRequestStorageAccessReply
    ) {
        let subFrameDomain = takeDomain(subFrameDomain)
        let topFrameDomain = takeDomain(topFrameDomain)
        guard let store = resourceLoadStatisticsForSwift() else {
            reply.send(
                .init(
                    wasGranted: .yes,
                    promptWasShown: .no,
                    scope: scope,
                    topFrameDomain: topFrameDomain,
                    subFrameDomain: subFrameDomain
                )
            )
            return
        }
        store.requestStorageAccess(
            subFrameDomain,
            topFrameDomain,
            frameID,
            webPageProxyID,
            scope,
            hasUserGestureOrNoUserGestureRequired,
            then: reply.completionHandler()
        )
    }

    func queryStorageAccessPermission(
        connection: IPC.Connection,
        subFrameDomain: CxxDecodedArguments.NetworkConnectionToWebProcess.QueryStorageAccessPermissionSubFrameDomain,
        topFrameDomain: CxxDecodedArguments.NetworkConnectionToWebProcess.QueryStorageAccessPermissionTopFrameDomain,
        webPageProxyID: IPCTypes.WebPageProxyIdentifier?,
        reply: consuming NetworkConnectionToWebProcessQueryStorageAccessPermissionReply
    ) {
        let subFrameDomain = takeDomain(subFrameDomain)
        let topFrameDomain = takeDomain(topFrameDomain)
        guard let store = resourceLoadStatisticsForSwift() else {
            reply.send(.denied)
            return
        }
        store.queryStorageAccessPermission(subFrameDomain, topFrameDomain, webPageProxyID, then: reply.completionHandler())
    }

    func requestStorageAccessUnderOpener(
        connection: IPC.Connection,
        domainInNeedOfStorageAccess: CxxDecodedArguments.NetworkConnectionToWebProcess.RequestStorageAccessUnderOpenerDomainInNeedOfStorageAccess,
        openerWebPageProxyID: IPCTypes.WebPageProxyIdentifier,
        openerDomain: CxxDecodedArguments.NetworkConnectionToWebProcess.RequestStorageAccessUnderOpenerOpenerDomain
    ) throws(InvalidMessage) {
        let domainInNeedOfStorageAccess = takeDomain(domainInNeedOfStorageAccess)
        let openerDomain = takeDomain(openerDomain)
        try messageCheck {
            WebKit.NetworkProcess.singleton()
                .allowsFirstPartyForCookies(
                    webProcessIdentifier(),
                    .fromIPC(domainInNeedOfStorageAccess)
                )
        }
        guard let store = resourceLoadStatisticsForSwift() else {
            return
        }
        store.requestStorageAccessUnderOpener(domainInNeedOfStorageAccess, openerWebPageProxyID, openerDomain)
    }

    func subscribeToStorageAccessPermissionChanges(
        connection: IPC.Connection,
        topFrameDomain: CxxDecodedArguments.NetworkConnectionToWebProcess.SubscribeToStorageAccessPermissionChangesTopFrameDomain,
        subFrameDomain: CxxDecodedArguments.NetworkConnectionToWebProcess.SubscribeToStorageAccessPermissionChangesSubFrameDomain
    ) {
        let topFrameDomain = takeDomain(topFrameDomain)
        let subFrameDomain = takeDomain(subFrameDomain)
        guard let store = resourceLoadStatisticsForSwift() else {
            return
        }
        startListeningForStorageAccessPermissionChanges(store, consuming: .fromIPC(topFrameDomain), consuming: .fromIPC(subFrameDomain))
    }

    func unsubscribeFromStorageAccessPermissionChanges(
        connection: IPC.Connection,
        topFrameDomain: CxxDecodedArguments.NetworkConnectionToWebProcess.UnsubscribeFromStorageAccessPermissionChangesTopFrameDomain,
        subFrameDomain: CxxDecodedArguments.NetworkConnectionToWebProcess.UnsubscribeFromStorageAccessPermissionChangesSubFrameDomain
    ) {
        let topFrameDomain = takeDomain(topFrameDomain)
        let subFrameDomain = takeDomain(subFrameDomain)
        guard let store = resourceLoadStatisticsForSwift() else {
            return
        }
        stopListeningForStorageAccessPermissionChanges(store, consuming: .fromIPC(topFrameDomain), consuming: .fromIPC(subFrameDomain))
    }
}

extension WebCore.LoginStatus {
    // Through the constructor LoginStatus's IPC decoder uses.
    fileprivate init(_ loginStatus: IPCTypes.LoginStatus) {
        self.init(
            .fromIPC(loginStatus.domain),
            loginStatus.username.map { WTF.String($0) } ?? WTF.String(),
            .init(loginStatus.tokenType),
            .init(loginStatus.authType),
            WTF.WallTime.fromSecondsSinceEpoch(WTF.Seconds(loginStatus.loggedInTime)),
            WTF.Seconds(loginStatus.timeToLive)
        )
    }
}

extension WebCore.LoginStatus.CredentialTokenType {
    fileprivate init(_ tokenType: IPCTypes.CredentialTokenType) {
        switch tokenType {
        case .legacyCookie: self = .LegacyCookie
        case .httpStateToken: self = .HTTPStateToken
        }
    }
}

extension WebCore.LoginStatusAuthenticationType {
    fileprivate init(_ authType: IPCTypes.AuthenticationType) {
        switch authType {
        case .webAuthn: self = .WebAuthn
        case .passwordManager: self = .PasswordManager
        case .unmanaged: self = WebKit.NetworkConnectionToWebProcess.unmanagedLoginStatusAuthenticationType()
        }
    }
}

extension WebCore.IsLoggedIn {
    fileprivate init(_ isLoggedIn: IPCTypes.IsLoggedIn) {
        switch isLoggedIn {
        case .loggedOut: self = .LoggedOut
        case .loggedIn: self = .LoggedIn
        }
    }
}
