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

@MainActor
extension WebKit.NetworkProcess {
    private func storageNetworkSession(for sessionID: IPCTypes.SessionID) -> WebKit.NetworkSession? {
        networkSession(PAL.SessionID(sessionID.toUInt64))
    }

    // The session's storage manager.
    private func storageManager(of session: WebKit.NetworkSession) -> WebKit.NetworkStorageManager {
        // Safety: the session holds the manager in a const Ref, and Swift retains the reference it returns.
        unsafe session.storageManager()
    }

    // The session's service worker server, if it has made one.
    private func serviceWorkerServer(of session: WebKit.NetworkSession) -> WebCore.SWServer? {
        // Safety: the session holds the server in a RefPtr, and Swift retains the reference it returns.
        unsafe session.swServer()
    }

    // The session's service worker server, made if it has none.
    private func ensuredServiceWorkerServer(of session: WebKit.NetworkSession) -> WebCore.SWServer {
        // Safety: the session holds the server in a RefPtr, and Swift retains the reference it returns.
        unsafe session.ensureSWServer()
    }

    #if ENABLE_WEB_PUSH_NOTIFICATIONS
    // The session's notification manager.
    private func notificationManager(of session: WebKit.NetworkSession) -> WebKit.NetworkNotificationManager {
        // Safety: the session holds the manager in a const Ref, and Swift retains the reference it returns.
        unsafe session.notificationManager()
    }
    #endif

    /// Turns storage site validation on or off in the session's storage manager, if the session exists.
    @cxx
    @implementation
    func setStorageSiteValidationEnabled(_ sessionID: PAL.SessionID, _ enabled: Bool) {
        guard let session = networkSession(sessionID) else {
            return
        }
        storageManager(of: session).setStorageSiteValidationEnabled(enabled)
    }

    func closeITPDatabase(
        connection: IPC.Connection,
        sessionID: IPCTypes.SessionID,
        reply: consuming NetworkProcessCloseITPDatabaseReply
    ) {
        guard let session = storageNetworkSession(for: sessionID) else {
            reply.send()
            return
        }
        let completion = reply.completionHandler()
        session.destroyResourceLoadStatistics(consuming: WTF.VoidCompletionHandler { completion() })
    }

    func isStorageSuspendedForTesting(
        connection: IPC.Connection,
        sessionID: IPCTypes.SessionID,
        reply: consuming NetworkProcessIsStorageSuspendedForTestingReply
    ) {
        let result = storageNetworkSession(for: sessionID).map { storageManager(of: $0).isSuspended() } ?? true
        reply.send(result)
    }

    func canPrefetchDNSForTesting(
        connection: IPC.Connection,
        sessionID: IPCTypes.SessionID,
        reply: consuming NetworkProcessCanPrefetchDNSForTestingReply
    ) {
        let result = storageNetworkSession(for: sessionID)?.canPrefetchDNS() ?? true
        reply.send(result)
    }

    func prefetchedDNSHostnameCountForTesting(
        connection: IPC.Connection,
        reply: consuming NetworkProcessPrefetchedDNSHostnameCountForTestingReply
    ) {
        reply.send(WebCore.prefetchedHostnameCountForTesting())
    }

    func loadersAwaitingWebProcessTransferCountForTesting(
        connection: IPC.Connection,
        sessionID: IPCTypes.SessionID,
        reply: consuming NetworkProcessLoadersAwaitingWebProcessTransferCountForTestingReply
    ) {
        let count = storageNetworkSession(for: sessionID)?.loadersAwaitingWebProcessTransferCount() ?? 0
        reply.send(UInt64(count))
    }

    func resetQuota(
        connection: IPC.Connection,
        sessionID: IPCTypes.SessionID,
        reply: consuming NetworkProcessResetQuotaReply
    ) {
        guard let session = storageNetworkSession(for: sessionID) else {
            reply.send()
            return
        }
        let completion = reply.completionHandler()
        storageManager(of: session).resetQuotaForTesting(consuming: WTF.VoidCompletionHandler { completion() })
    }

    func setOriginQuotaRatioEnabledForTesting(
        connection: IPC.Connection,
        sessionID: IPCTypes.SessionID,
        enabled: Bool,
        reply: consuming NetworkProcessSetOriginQuotaRatioEnabledForTestingReply
    ) {
        guard let session = storageNetworkSession(for: sessionID) else {
            reply.send()
            return
        }
        let completion = reply.completionHandler()
        storageManager(of: session)
            .setOriginQuotaRatioEnabledForTesting(enabled, consuming: WTF.VoidCompletionHandler { completion() })
    }

    func resetStoragePersistedState(
        connection: IPC.Connection,
        sessionID: IPCTypes.SessionID,
        reply: consuming NetworkProcessResetStoragePersistedStateReply
    ) {
        guard let session = storageNetworkSession(for: sessionID) else {
            reply.send()
            return
        }
        let completion = reply.completionHandler()
        storageManager(of: session).resetStoragePersistedState(consuming: WTF.VoidCompletionHandler { completion() })
    }

    func storeServiceWorkerRegistrations(
        connection: IPC.Connection,
        sessionID: IPCTypes.SessionID,
        reply: consuming NetworkProcessStoreServiceWorkerRegistrationsReply
    ) {
        guard let session = storageNetworkSession(for: sessionID), let server = serviceWorkerServer(of: session) else {
            reply.send()
            return
        }
        let completion = reply.completionHandler()
        server.storeRegistrationsOnDisk(consuming: WTF.VoidCompletionHandler { completion() })
    }

    func cloneSessionStorageForWebPage(
        connection: IPC.Connection,
        sessionID: IPCTypes.SessionID,
        sourcePage: IPCTypes.WebPageProxyIdentifier,
        destinationPage: IPCTypes.WebPageProxyIdentifier
    ) {
        guard let session = storageNetworkSession(for: sessionID) else {
            return
        }
        storageManager(of: session)
            .cloneSessionStorageForWebPage(
                WebKit.WebPageProxyIdentifier(sourcePage.rawValue),
                WebKit.WebPageProxyIdentifier(destinationPage.rawValue)
            )
    }

    func runningOrTerminatingServiceWorkerCountForTesting(
        connection: IPC.Connection,
        sessionID: IPCTypes.SessionID,
        reply: consuming NetworkProcessRunningOrTerminatingServiceWorkerCountForTestingReply
    ) {
        guard let session = storageNetworkSession(for: sessionID) else {
            reply.send(0)
            return
        }
        reply.send(ensuredServiceWorkerServer(of: session).runningOrTerminatingCount())
    }

    func setPrivateClickMeasurementOverrideTimerForTesting(
        connection: IPC.Connection,
        sessionID: IPCTypes.SessionID,
        value: Bool,
        reply: consuming NetworkProcessSetPrivateClickMeasurementOverrideTimerForTestingReply
    ) {
        if allowsPrivateClickMeasurementTestFunctionality() {
            storageNetworkSession(for: sessionID)?.setPrivateClickMeasurementOverrideTimerForTesting(value)
        }
        reply.send()
    }

    func markAttributedPrivateClickMeasurementsAsExpiredForTesting(
        connection: IPC.Connection,
        sessionID: IPCTypes.SessionID,
        reply: consuming NetworkProcessMarkAttributedPrivateClickMeasurementsAsExpiredForTestingReply
    ) {
        guard allowsPrivateClickMeasurementTestFunctionality(), let session = storageNetworkSession(for: sessionID)
        else {
            reply.send()
            return
        }
        let completion = reply.completionHandler()
        session.markAttributedPrivateClickMeasurementsAsExpiredForTesting(
            consuming: WTF.VoidCompletionHandler { completion() }
        )
    }

    func setPrivateClickMeasurementEphemeralMeasurementForTesting(
        connection: IPC.Connection,
        sessionID: IPCTypes.SessionID,
        value: Bool,
        reply: consuming NetworkProcessSetPrivateClickMeasurementEphemeralMeasurementForTestingReply
    ) {
        if allowsPrivateClickMeasurementTestFunctionality() {
            storageNetworkSession(for: sessionID)?.setPrivateClickMeasurementEphemeralMeasurementForTesting(value)
        }
        reply.send()
    }

    func markPrivateClickMeasurementsAsExpiredForTesting(
        connection: IPC.Connection,
        sessionID: IPCTypes.SessionID,
        reply: consuming NetworkProcessMarkPrivateClickMeasurementsAsExpiredForTestingReply
    ) {
        if allowsPrivateClickMeasurementTestFunctionality() {
            storageNetworkSession(for: sessionID)?.markPrivateClickMeasurementsAsExpiredForTesting()
        }
        reply.send()
    }

    #if ENABLE_CONTENT_EXTENSIONS
    func resetResourceMonitorThrottlerForTesting(
        connection: IPC.Connection,
        sessionID: IPCTypes.SessionID,
        reply: consuming NetworkProcessResetResourceMonitorThrottlerForTestingReply
    ) {
        guard let session = storageNetworkSession(for: sessionID) else {
            reply.send()
            return
        }
        let completion = reply.completionHandler()
        session.clearResourceMonitorThrottlerData(consuming: WTF.VoidCompletionHandler { completion() })
    }
    #endif

    func setResourceLoadStatisticsLogTestingEvent(connection: IPC.Connection, enabled: Bool) {
        forEachNetworkSession(.init({ session in session.setResourceLoadStatisticsLogTestingEvent(enabled) }))
    }

    func setShouldDowngradeReferrerForTesting(
        connection: IPC.Connection,
        enabled: Bool,
        reply: consuming NetworkProcessSetShouldDowngradeReferrerForTestingReply
    ) {
        forEachNetworkSession(.init({ session in session.setShouldDowngradeReferrerForTesting(enabled) }))
        reply.send()
    }

    func hasLocalStorage(
        connection: IPC.Connection,
        sessionID: IPCTypes.SessionID,
        resourceDomain: IPCTypes.RegistrableDomain,
        reply: consuming NetworkProcessHasLocalStorageReply
    ) {
        guard let session = storageNetworkSession(for: sessionID) else {
            reply.send(false)
            return
        }
        let domain = WebCore.RegistrableDomain.fromIPC(resourceDomain)
        let completion = reply.completionHandler()
        storageManager(of: session)
            .fetchData(
                .init(.LocalStorage),
                .No,
                consuming: .init({ entries in
                    var found = false
                    for index in 0..<entries.size() where domain.matches(entries[index].origin) {
                        found = true
                        break
                    }
                    completion(found)
                })
            )
    }

    func setDefaultRequestTimeoutInterval(connection: IPC.Connection, timeoutInterval: Double) {
        WebCore.ResourceRequestBase.setDefaultTimeoutInterval(timeoutInterval)
    }

    func getAppBadgeForTesting(
        connection: IPC.Connection,
        sessionID: IPCTypes.SessionID,
        reply: consuming NetworkProcessGetAppBadgeForTestingReply
    ) {
        #if ENABLE_WEB_PUSH_NOTIFICATIONS
        if let session = storageNetworkSession(for: sessionID) {
            let completion = reply.completionHandler()
            notificationManager(of: session)
                .getAppBadgeForTesting(
                    consuming: WebKit.AppBadgeCompletionHandler { badge in completion(Optional(fromCxx: badge)) }
                )
            return
        }
        #endif
        reply.send(nil)
    }

    func didIncreaseQuota(
        connection: IPC.Connection,
        sessionID: IPCTypes.SessionID,
        origin: WebCore.ClientOrigin,
        identifier: CxxDecodedArguments.NetworkProcess.DidIncreaseQuotaIdentifier,
        newQuota: UInt64?
    ) {
        guard let session = storageNetworkSession(for: sessionID) else {
            return
        }
        storageManager(of: session)
            .didIncreaseQuota(
                consuming: origin,
                IPC.CxxDecodedTakers.NetworkProcess.takeDecoded(identifier),
                newQuota.map { WebKit.OptionalUInt64($0) } ?? WebKit.OptionalUInt64()
            )
    }

    func fetchLocalStorage(
        connection: IPC.Connection,
        sessionID: IPCTypes.SessionID,
        reply: consuming NetworkProcessFetchLocalStorageReply
    ) {
        guard let session = storageNetworkSession(for: sessionID) else {
            reply.send(encodedBy: { CxxEncodedReplies.NetworkProcess.encodeFetchLocalStorageReply($0, .init()) })
            return
        }
        // The storage manager's completion handler sends the reply, the one time it is called.
        var pending = Optional(reply)
        storageManager(of: session)
            .fetchLocalStorage(
                consuming: .init { localStorageMap in
                    pending.take()?
                        .send(encodedBy: {
                            CxxEncodedReplies.NetworkProcess.encodeFetchLocalStorageReply($0, localStorageMap)
                        })
                }
            )
    }

    func getBackgroundFetchState(
        connection: IPC.Connection,
        sessionID: IPCTypes.SessionID,
        identifier: CxxDecodedArguments.NetworkProcess.GetBackgroundFetchStateIdentifier,
        reply: consuming NetworkProcessGetBackgroundFetchStateReply
    ) {
        guard let session = storageNetworkSession(for: sessionID) else {
            reply.send(encodedBy: { CxxEncodedReplies.NetworkProcess.encodeGetBackgroundFetchStateReply($0, .init()) })
            return
        }
        // The session's completion handler sends the reply, the one time it is called.
        var pending = Optional(reply)
        session.getBackgroundFetchState(
            IPC.CxxDecodedTakers.NetworkProcess.takeDecoded(identifier),
            consuming: .init { state in
                pending.take()?
                    .send(encodedBy: { CxxEncodedReplies.NetworkProcess.encodeGetBackgroundFetchStateReply($0, state) })
            }
        )
    }

    func setPushAndNotificationsEnabledForOrigin(
        connection: IPC.Connection,
        sessionID: IPCTypes.SessionID,
        origin: CxxDecodedArguments.NetworkProcess.SetPushAndNotificationsEnabledForOriginOrigin,
        enabled: Bool,
        reply: consuming NetworkProcessSetPushAndNotificationsEnabledForOriginReply
    ) {
        #if ENABLE_WEB_PUSH_NOTIFICATIONS
        if let session = storageNetworkSession(for: sessionID) {
            let completion = reply.completionHandler()
            notificationManager(of: session)
                .setPushAndNotificationsEnabledForOrigin(
                    IPC.CxxDecodedTakers.NetworkProcess.takeDecoded(origin),
                    enabled,
                    consuming: WTF.VoidCompletionHandler { completion() }
                )
            return
        }
        #endif
        reply.send()
    }

    func removePushSubscriptionsForOrigin(
        connection: IPC.Connection,
        sessionID: IPCTypes.SessionID,
        origin: CxxDecodedArguments.NetworkProcess.RemovePushSubscriptionsForOriginOrigin,
        reply: consuming NetworkProcessRemovePushSubscriptionsForOriginReply
    ) {
        #if ENABLE_WEB_PUSH_NOTIFICATIONS
        if let session = storageNetworkSession(for: sessionID) {
            let completion = reply.completionHandler()
            notificationManager(of: session)
                .removePushSubscriptionsForOrigin(
                    consuming: IPC.CxxDecodedTakers.NetworkProcess.takeDecoded(origin),
                    consuming: .init { unsubscribedCount in completion(unsubscribedCount) }
                )
            return
        }
        #endif
        reply.send(0)
    }

    func setPrivateClickMeasurementTokenPublicKeyURLForTesting(
        connection: IPC.Connection,
        sessionID: IPCTypes.SessionID,
        url: CxxDecodedArguments.NetworkProcess.SetPrivateClickMeasurementTokenPublicKeyURLForTestingUrl,
        reply: consuming NetworkProcessSetPrivateClickMeasurementTokenPublicKeyURLForTestingReply
    ) {
        if allowsPrivateClickMeasurementTestFunctionality() {
            storageNetworkSession(for: sessionID)?
                .setPrivateClickMeasurementTokenPublicKeyURLForTesting(consuming: IPC.CxxDecodedTakers.NetworkProcess.takeDecoded(url))
        }
        reply.send()
    }

    func setPrivateClickMeasurementTokenSignatureURLForTesting(
        connection: IPC.Connection,
        sessionID: IPCTypes.SessionID,
        url: CxxDecodedArguments.NetworkProcess.SetPrivateClickMeasurementTokenSignatureURLForTestingUrl,
        reply: consuming NetworkProcessSetPrivateClickMeasurementTokenSignatureURLForTestingReply
    ) {
        if allowsPrivateClickMeasurementTestFunctionality() {
            storageNetworkSession(for: sessionID)?
                .setPrivateClickMeasurementTokenSignatureURLForTesting(consuming: IPC.CxxDecodedTakers.NetworkProcess.takeDecoded(url))
        }
        reply.send()
    }

    func setPrivateClickMeasurementAttributionReportURLsForTesting(
        connection: IPC.Connection,
        sessionID: IPCTypes.SessionID,
        sourceURL: CxxDecodedArguments.NetworkProcess.SetPrivateClickMeasurementAttributionReportURLsForTestingSourceURL,
        destinationURL: CxxDecodedArguments.NetworkProcess.SetPrivateClickMeasurementAttributionReportURLsForTestingDestinationURL,
        reply: consuming NetworkProcessSetPrivateClickMeasurementAttributionReportURLsForTestingReply
    ) {
        if allowsPrivateClickMeasurementTestFunctionality() {
            storageNetworkSession(for: sessionID)?
                .setPrivateClickMeasurementAttributionReportURLsForTesting(
                    consuming: IPC.CxxDecodedTakers.NetworkProcess.takeDecoded(sourceURL),
                    consuming: IPC.CxxDecodedTakers.NetworkProcess.takeDecoded(destinationURL)
                )
        }
        reply.send()
    }

    func restoreLocalStorage(
        connection: IPC.Connection,
        sessionID: IPCTypes.SessionID,
        localStorageMap: CxxDecodedArguments.NetworkProcess.RestoreLocalStorageLocalStorageMap,
        reply: consuming NetworkProcessRestoreLocalStorageReply
    ) {
        guard let session = storageNetworkSession(for: sessionID) else {
            reply.send(false)
            return
        }
        let completion = reply.completionHandler()
        storageManager(of: session)
            .restoreLocalStorage(
                consuming: IPC.CxxDecodedTakers.NetworkProcess.takeDecoded(localStorageMap),
                consuming: .init { succeeded in completion(succeeded) }
            )
    }

    func fetchSessionStorage(
        connection: IPC.Connection,
        sessionID: IPCTypes.SessionID,
        pageID: IPCTypes.WebPageProxyIdentifier,
        reply: consuming NetworkProcessFetchSessionStorageReply
    ) {
        guard let session = storageNetworkSession(for: sessionID) else {
            reply.send(encodedBy: { CxxEncodedReplies.NetworkProcess.encodeFetchSessionStorageReply($0, .init()) })
            return
        }
        // The storage manager's completion handler sends the reply, the one time it is called.
        var pending = Optional(reply)
        storageManager(of: session)
            .fetchSessionStorageForWebPage(
                WebKit.WebPageProxyIdentifier(pageID.rawValue),
                consuming: .init { sessionStorageMap in
                    pending.take()?
                        .send(encodedBy: {
                            CxxEncodedReplies.NetworkProcess.encodeFetchSessionStorageReply($0, sessionStorageMap)
                        })
                }
            )
    }

    func restoreSessionStorage(
        connection: IPC.Connection,
        sessionID: IPCTypes.SessionID,
        pageID: IPCTypes.WebPageProxyIdentifier,
        localStorageMap: CxxDecodedArguments.NetworkProcess.RestoreSessionStorageLocalStorageMap,
        reply: consuming NetworkProcessRestoreSessionStorageReply
    ) {
        guard let session = storageNetworkSession(for: sessionID) else {
            reply.send(false)
            return
        }
        let completion = reply.completionHandler()
        storageManager(of: session)
            .restoreSessionStorageForWebPage(
                WebKit.WebPageProxyIdentifier(pageID.rawValue),
                consuming: IPC.CxxDecodedTakers.NetworkProcess.takeDecoded(localStorageMap),
                consuming: .init { succeeded in completion(succeeded) }
            )
    }

    func securityFlagsDidChange(
        connection: IPC.Connection,
        securityFlags: CxxDecodedArguments.NetworkProcess.SecurityFlagsDidChangeSecurityFlags
    ) {
        _ = WebKit.SecurityFlags.Storage.update(consuming: IPC.CxxDecodedTakers.NetworkProcess.takeDecoded(securityFlags))
    }

    func updateStorageAccessPromptQuirks(
        connection: IPC.Connection,
        organizationStorageAccessQuirks: CxxDecodedArguments.NetworkProcess.UpdateStorageAccessPromptQuirksOrganizationStorageAccessQuirks
    ) {
        WebCore.updateStorageAccessPromptQuirks(consuming: IPC.CxxDecodedTakers.NetworkProcess.takeDecoded(organizationStorageAccessQuirks))
    }

    func simulatePrivateClickMeasurementConversion(
        connection: IPC.Connection,
        sessionID: IPCTypes.SessionID,
        priority: Int32,
        triggerData: Int32,
        sourceURL: CxxDecodedArguments.NetworkProcess.SimulatePrivateClickMeasurementConversionSourceURL,
        destinationURL: CxxDecodedArguments.NetworkProcess.SimulatePrivateClickMeasurementConversionDestinationURL
    ) {
        storageNetworkSession(for: sessionID)?
            .simulatePrivateClickMeasurementConversion(
                priority,
                triggerData,
                IPC.CxxDecodedTakers.NetworkProcess.takeDecoded(sourceURL),
                IPC.CxxDecodedTakers.NetworkProcess.takeDecoded(destinationURL)
            )
    }
}

#if ENABLE_WEB_PUSH_NOTIFICATIONS && compiler(>=6.4) && !canImport(Darwin)
// The other ports have no WTF protocol to conform to through C++ (WTFCompletionHandlerNonApple+Extras.swift). Safe as
// WebPageProxy's conformance is: no requirement is implemented here.
extension WebKit.AppBadgeCompletionHandler: CxxCompletionHandler {
    typealias Argument = WebKit.OptionalUInt64
}
#endif
