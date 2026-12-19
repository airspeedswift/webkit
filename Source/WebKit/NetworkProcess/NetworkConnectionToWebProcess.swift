// Copyright (C) 2012-2026 Apple Inc. All rights reserved.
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

extension WebKit.NetworkConnectionToWebProcess {
    // The release log's prefix: "%p - [webProcessIdentifier=%llu] NetworkConnectionToWebProcess::".
    private var logPrefix: Swift.String {
        "\(logIdentifier().description) - [webProcessIdentifier=\(webProcessIdentifier().toUInt64())] NetworkConnectionToWebProcess::"
    }

    @cxx
    @implementation
    func pageLoadCompleted(_ webPageID: WebCore.PageIdentifier) {
        stopAllNetworkActivityTrackingForPage(webPageID, .Success)
    }

    @cxx
    @implementation
    func resetOriginAccessAllowLists() {
        WebCore.SecurityPolicy.resetOriginAccessAllowlists()
    }

    @cxx
    @implementation
    func closeSharedWorkerContextConnection() {
        WebKit.LogChannel.SharedWorker().releaseLog.log("\(self.logPrefix, privacy: .public)closeSharedWorkerContextConnection:")
        m_sharedWorkerContextConnection = .init()
    }

    @cxx
    @implementation
    func unregisterSWConnection() {
        // Holds no reference to the connection across removeConnection(), which may destroy it.
        guard let swServer = m_swConnection.get()?.server(), let identifier = m_swConnection.get()?.identifier() else {
            return
        }
        swServer.removeConnection(identifier)
    }

    @cxx
    @implementation
    func closeSWContextConnection() {
        exchange(&m_swContextConnection, with: .init()).get()?.stop()
    }

    @cxx
    @implementation
    func terminateIdleServiceWorkers() {
        m_swContextConnection.get()?.terminateIdleServiceWorkers()
    }

    @cxx
    @implementation
    func isAlwaysOnLoggingAllowed() -> Bool {
        m_sessionID.isAlwaysOnLoggingAllowed() || m_sharedPreferencesForWebProcess.allowPrivacySensitiveOperationsInNonPersistentDataStores
    }

    @cxx
    @implementation
    func addOriginAccessAllowListEntry(
        _ sourceOrigin: WTF.String,
        _ destinationProtocol: WTF.String,
        _ destinationHost: WTF.String,
        _ allowDestinationSubdomains: Bool
    ) {
        WebCore.SecurityPolicy.addOriginAccessAllowlistEntry(
            WebCore.SecurityOrigin.createFromString(sourceOrigin).get(),
            destinationProtocol,
            destinationHost,
            allowDestinationSubdomains
        )
    }

    @cxx
    @implementation
    func removeOriginAccessAllowListEntry(
        _ sourceOrigin: WTF.String,
        _ destinationProtocol: WTF.String,
        _ destinationHost: WTF.String,
        _ allowDestinationSubdomains: Bool
    ) {
        WebCore.SecurityPolicy.removeOriginAccessAllowlistEntry(
            WebCore.SecurityOrigin.createFromString(sourceOrigin).get(),
            destinationProtocol,
            destinationHost,
            allowDestinationSubdomains
        )
    }

    @cxx
    @implementation
    @MainActor
    func consumeDownloadAuthorization(_ downloadID: WebKit.DownloadID) -> Bool {
        // Not CxxOptional's value, which the MSVC STL breaks here (processIdentifierValue, AuxiliaryProcess.h).
        let authorizedProcess = WebKit.NetworkProcess.singleton().authorizedProcessForDownload(downloadID)
        guard authorizedProcess.has_value() else {
            WebKit.LogChannel.Loading().releaseLog
                .error(
                    "\(self.logPrefix, privacy: .public)consumeDownloadAuthorization: refusing to start download \(downloadID.toUInt64(), privacy: .public) because it is not authorized"
                )
            return false
        }

        // FIXME: add runtime feature flag in follow-up.
        guard WebKit.processIdentifierValue(authorizedProcess).isEqual(m_webProcessIdentifier) else {
            markMessageInvalidWithoutTerminating(
                "Message check failed: *authorizedProcess == m_webProcessIdentifier",
                on: connection()
            )
            return false
        }

        WebKit.NetworkProcess.singleton().removeAuthorizedDownload(downloadID)
        return true
    }
}
