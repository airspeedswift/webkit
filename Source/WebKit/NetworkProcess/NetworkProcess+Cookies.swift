// Copyright (C) 2012-2026 Apple Inc. All rights reserved.
// Copyright (C) 2018 Sony Interactive Entertainment Inc.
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

@MainActor
extension WebKit.NetworkProcess {
    private func cookieNetworkSession(for sessionID: IPCTypes.SessionID) -> WebKit.NetworkSession? {
        networkSession(PAL.SessionID(sessionID.toUInt64))
    }

    private func cookieStorageSession(for sessionID: IPCTypes.SessionID) -> WebKit.NetworkStorageSession? {
        storageSession(PAL.SessionID(sessionID.toUInt64))
    }

    func updatePrevalentDomainsToBlockCookiesFor(
        connection: IPC.Connection,
        sessionID: IPCTypes.SessionID,
        domainsToBlock: [IPCTypes.RegistrableDomain],
        reply: consuming NetworkProcessUpdatePrevalentDomainsToBlockCookiesForReply
    ) {
        if let storageSession = cookieStorageSession(for: sessionID) {
            var domains = WebKit.RegistrableDomainVector()
            for domain in domainsToBlock {
                domains.append(consuming: .fromIPC(domain))
            }
            storageSession.setPrevalentDomainsToBlockAndDeleteCookiesFor(domains)
        }
        reply.send()
    }

    func setCacheMaxAgeCapForPrevalentResources(
        connection: IPC.Connection,
        sessionID: IPCTypes.SessionID,
        seconds: Double,
        reply: consuming NetworkProcessSetCacheMaxAgeCapForPrevalentResourcesReply
    ) {
        if let storageSession = cookieStorageSession(for: sessionID) {
            storageSession.setCacheMaxAgeCapForPrevalentResources(WTF.Seconds(seconds))
        } else {
            assertionFailure()
        }
        reply.send()
    }

    func setTrackingPreventionEnabled(connection: IPC.Connection, sessionID: IPCTypes.SessionID, enabled: Bool) {
        cookieNetworkSession(for: sessionID)?.setTrackingPreventionEnabled(enabled)
    }

    func resetCacheMaxAgeCapForPrevalentResources(
        connection: IPC.Connection,
        sessionID: IPCTypes.SessionID,
        reply: consuming NetworkProcessResetCacheMaxAgeCapForPrevalentResourcesReply
    ) {
        if let storageSession = cookieStorageSession(for: sessionID) {
            storageSession.resetCacheMaxAgeCapForPrevalentResources()
        } else {
            assertionFailure()
        }
        reply.send()
    }

    func resetCrossSiteLoadsWithLinkDecorationForTesting(
        connection: IPC.Connection,
        sessionID: IPCTypes.SessionID,
        reply: consuming NetworkProcessResetCrossSiteLoadsWithLinkDecorationForTestingReply
    ) {
        if let storageSession = cookieStorageSession(for: sessionID) {
            storageSession.resetCrossSiteLoadsWithLinkDecorationForTesting()
        } else {
            assertionFailure()
        }
        reply.send()
    }

    func grantStorageAccessForTesting(
        connection: IPC.Connection,
        sessionID: IPCTypes.SessionID,
        subFrameDomain subFrameDomains: [IPCTypes.RegistrableDomain],
        topFrameDomain: IPCTypes.RegistrableDomain,
        reply: consuming NetworkProcessGrantStorageAccessForTestingReply
    ) {
        let allowedDomains: Set<String> = ["site1.example", "site2.example", "site3.example", "site4.example"]
        guard let topFrameHost = topFrameDomain.string, allowedDomains.contains(topFrameHost) else {
            reply.send()
            return
        }
        if let storageSession = cookieStorageSession(for: sessionID) {
            let topFrame = WebCore.RegistrableDomain.fromIPC(topFrameDomain)
            for subFrameDomain in subFrameDomains {
                storageSession.grantCrossPageStorageAccess(topFrame, .fromIPC(subFrameDomain))
            }
        } else {
            assertionFailure()
        }
        reply.send()
    }

    func clearStorageAccessForTesting(
        connection: IPC.Connection,
        sessionID: IPCTypes.SessionID,
        reply: consuming NetworkProcessClearStorageAccessForTestingReply
    ) {
        cookieStorageSession(for: sessionID)?.removeAllStorageAccess()
        reply.send()
    }

    func hasIsolatedSession(
        connection: IPC.Connection,
        sessionID: IPCTypes.SessionID,
        domain: IPCTypes.RegistrableDomain,
        reply: consuming NetworkProcessHasIsolatedSessionReply
    ) {
        let result = cookieNetworkSession(for: sessionID)?.hasIsolatedSession(.fromIPC(domain)) ?? false
        reply.send(result)
    }

    func setExemptAllowlistedCookiesFromITP(
        connection: IPC.Connection,
        sessionID: IPCTypes.SessionID,
        exempt: Bool,
        reply: consuming NetworkProcessSetExemptAllowlistedCookiesFromITPReply
    ) {
        cookieNetworkSession(for: sessionID)?.setExemptAllowlistedCookiesFromITP(exempt)
        reply.send()
    }

    func setToSameSiteStrictCookiesForTesting(
        connection: IPC.Connection,
        sessionID: IPCTypes.SessionID,
        domain: IPCTypes.RegistrableDomain,
        reply: consuming NetworkProcessSetToSameSiteStrictCookiesForTestingReply
    ) {
        guard let storageSession = cookieStorageSession(for: sessionID) else {
            assertionFailure()
            reply.send()
            return
        }
        let completion = reply.completionHandler()
        storageSession.setAllCookiesToSameSiteStrict(.fromIPC(domain), consuming: WTF.VoidCompletionHandler { completion() })
    }

    func setFirstPartyHostCNAMEDomainForTesting(
        connection: IPC.Connection,
        sessionID: IPCTypes.SessionID,
        firstPartyHost: String?,
        cnameDomain: IPCTypes.RegistrableDomain,
        reply: consuming NetworkProcessSetFirstPartyHostCNAMEDomainForTestingReply
    ) {
        cookieNetworkSession(for: sessionID)?
            .setFirstPartyHostCNAMEDomain(
                consuming: firstPartyHost.map { WTF.String($0) } ?? WTF.String(),
                consuming: .fromIPC(cnameDomain)
            )
        reply.send()
    }

    func setThirdPartyCNAMEDomainForTesting(
        connection: IPC.Connection,
        sessionID: IPCTypes.SessionID,
        domain: IPCTypes.RegistrableDomain,
        reply: consuming NetworkProcessSetThirdPartyCNAMEDomainForTestingReply
    ) {
        cookieNetworkSession(for: sessionID)?.setThirdPartyCNAMEDomainForTesting(consuming: .fromIPC(domain))
        reply.send()
    }

    func setPrivateClickMeasurementDebugMode(connection: IPC.Connection, sessionID: IPCTypes.SessionID, debugMode: Bool) {
        cookieNetworkSession(for: sessionID)?.setPrivateClickMeasurementDebugMode(debugMode)
    }

    func setPrivateClickMeasurementPrivateRelayEnforcement(connection: IPC.Connection, sessionID: IPCTypes.SessionID, enabled: Bool) {
        cookieNetworkSession(for: sessionID)?.setPrivateClickMeasurementPrivateRelayEnforcement(enabled)
    }

    func setShouldSendPrivateTokenIPCForTesting(connection: IPC.Connection, sessionID: IPCTypes.SessionID, enabled: Bool) {
        cookieNetworkSession(for: sessionID)?.setShouldSendPrivateTokenIPCForTesting(enabled)
    }

    func setThirdPartyCookieBlockingMode(
        connection: IPC.Connection,
        sessionID: IPCTypes.SessionID,
        blockingMode: WebCore.ThirdPartyCookieBlockingMode,
        reply: consuming NetworkProcessSetThirdPartyCookieBlockingModeReply
    ) {
        if let session = cookieNetworkSession(for: sessionID) {
            session.setThirdPartyCookieBlockingMode(blockingMode)
        } else {
            assertionFailure()
        }
        reply.send()
    }

    func didCommitCrossSiteLoadWithDataTransfer(
        connection: IPC.Connection,
        sessionID: IPCTypes.SessionID,
        fromDomain: IPCTypes.RegistrableDomain,
        toDomain: IPCTypes.RegistrableDomain,
        navigationDataTransfer: IPCTypes.CrossSiteNavigationDataTransferFlag,
        webPageProxyID: IPCTypes.WebPageProxyIdentifier,
        didFilterKnownLinkDecoration: IPCTypes.DidFilterKnownLinkDecoration
    ) {
        assert(!navigationDataTransfer.isEmpty)
        let pageID = WebKit.WebPageProxyIdentifier(webPageProxyID.rawValue)
        if let storageSession = cookieStorageSession(for: sessionID) {
            if !storageSession.shouldBlockThirdPartyCookies(.fromIPC(fromDomain)) {
                return
            }
            if navigationDataTransfer.contains(.destinationLinkDecoration) {
                storageSession.didCommitCrossSiteLoadWithDataTransferFromPrevalentResource(.fromIPC(toDomain), pageID)
            }
            if navigationDataTransfer.contains(.referrerLinkDecoration) {
                sendDidCommitCrossSiteLoadWithDataTransferFromPrevalentResource(pageID)
            }
        } else {
            assertionFailure()
        }
        if navigationDataTransfer.contains(.destinationLinkDecoration) {
            // The store is nil for a session without one; a missing session asserts, as `networkSession()` did.
            resourceLoadStatisticsForSwift(PAL.SessionID(sessionID.toUInt64), true)?
                .logCrossSiteLoadWithLinkDecoration(fromDomain, toDomain, didFilterKnownLinkDecoration, then: {})
        }
    }

    func didCommitMainFrameNavigation(
        connection: IPC.Connection,
        sessionID: IPCTypes.SessionID,
        webPageProxyID: IPCTypes.WebPageProxyIdentifier,
        committedDomain: IPCTypes.RegistrableDomain,
        previouslyCommittedDomain: IPCTypes.RegistrableDomain,
        restoredFromBackForwardCache: IPCTypes.RestoredFromBackForwardCache
    ) {
        cookieStorageSession(for: sessionID)?
            .didCommitMainFrameNavigation(
                WebKit.WebPageProxyIdentifier(webPageProxyID.rawValue),
                .fromIPC(committedDomain),
                .fromIPC(previouslyCommittedDomain),
                restoredFromBackForwardCache == .yes ? .Yes : .No
            )
    }

    func setShouldEnbleSameSiteStrictEnforcementForTesting(
        connection: IPC.Connection,
        sessionID: IPCTypes.SessionID,
        enabled: IPCTypes.SameSiteStrictEnforcementEnabled
    ) async {
        if let session = cookieNetworkSession(for: sessionID) {
            session.setShouldEnbleSameSiteStrictEnforcement(enabled == .yes ? .Yes : .No)
        } else {
            assertionFailure()
        }
    }

    func setHostedDomains(
        connection: IPC.Connection,
        processIdentifier: IPCTypes.ProcessIdentifier,
        domains: IPCTypes.HashSetInWireOrder<IPCTypes.RegistrableDomain>?
    ) {
        guard let webProcessConnection = webProcessConnection(WebCore.ProcessIdentifier(processIdentifier.rawValue)) else {
            return
        }
        var hostedDomains = WebKit.RegistrableDomainVector()
        for domain in domains?.elementsInWireOrder ?? [] {
            hostedDomains.append(consuming: .fromIPC(domain))
        }
        WebKit.setHostedDomainsOfConnection(webProcessConnection, domains != nil, consuming: hostedDomains)
    }

    @cxx
    @implementation
    func hostsDomain(_ processIdentifier: WebCore.ProcessIdentifier, _ domain: WebCore.RegistrableDomain) -> Bool {
        webProcessConnection(processIdentifier)?.hostsDomain(domain) ?? false
    }

    #if ENABLE_OPT_IN_PARTITIONED_COOKIES
    func setOptInCookiePartitioningEnabled(connection: IPC.Connection, sessionID: IPCTypes.SessionID, enabled: Bool) {
        cookieNetworkSession(for: sessionID)?.setOptInCookiePartitioningEnabled(enabled)
    }
    #endif
}
