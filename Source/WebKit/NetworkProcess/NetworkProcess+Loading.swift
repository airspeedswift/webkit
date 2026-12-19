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

// MARK: Kept-alive loads

@MainActor
extension WebKit.NetworkProcess {
    @cxx
    @implementation
    func addKeptAliveLoad(_ loader: WebKit.NetworkResourceLoader) {
        networkSession(loader.sessionID())?.addKeptAliveLoad(loader)
    }

    @cxx
    @implementation
    func removeKeptAliveLoad(_ loader: WebKit.NetworkResourceLoader) {
        networkSession(loader.sessionID())?.removeKeptAliveLoad(loader)
    }
}

// MARK: Sessions controlled by automation

// The sessions that automation controls, by session identifier. The network process is a singleton on the main thread,
// so its Swift keeps them here.
@MainActor
var networkProcessSessionsControlledByAutomation = Set<UInt64>()

@MainActor
extension WebKit.NetworkProcess {
    @cxx
    @implementation
    func setSessionIsControlledByAutomation(_ sessionID: PAL.SessionID, _ controlled: Bool) {
        if controlled {
            networkProcessSessionsControlledByAutomation.insert(sessionID.toUInt64())
        } else {
            networkProcessSessionsControlledByAutomation.remove(sessionID.toUInt64())
        }
    }

    @cxx
    @implementation
    func sessionIsControlledByAutomation(_ sessionID: PAL.SessionID) -> Bool {
        networkProcessSessionsControlledByAutomation.contains(sessionID.toUInt64())
    }
}

// MARK: Web page network parameters

@MainActor
extension WebKit.NetworkProcess {
    @cxx
    @implementation
    func removeWebPageNetworkParameters(_ sessionID: PAL.SessionID, _ pageID: WebKit.WebPageProxyIdentifier) {
        storageSession(sessionID)?.clearPageSpecificDataForResourceLoadStatistics(pageID)

        guard let session = networkSession(sessionID) else {
            return
        }

        session.removeWebPageNetworkParameters(pageID)
        session.processStorageManager.clearStorageForWebPage(pageID)

        if let resourceLoadStatistics = resourceLoadStatisticsForSwift(sessionID, false) {
            resourceLoadStatistics.clearFrameLoadRecordsForStorageAccess(pageID)
            resourceLoadStatistics.wasRevokedStorageAccessPermissionInPage(pageID)
        }

        removePageWithRelaxedThirdPartyCookieBlocking(pageID)

        // Not removing pageID from m_allowedWebPageProxyIdentifiers: a web process can still have page-scoped loads in
        // flight after teardown, and dropping the grant would cancel them. Entries are cleared when the connection goes
        // away, and a stale identifier grants nothing as long as everything keyed by pageID is revoked above.
    }

    @cxx
    @implementation
    func connectionToWebProcessClosed(_ connection: IPC.Connection, _ sessionID: PAL.SessionID) {
        networkSession(sessionID)?.processStorageManager.stopReceivingMessageFromConnection(connection)
    }

    fileprivate func removePageWithRelaxedThirdPartyCookieBlocking(_ pageID: WebKit.WebPageProxyIdentifier) {
        // Safety: removes a key from the process's own set, on the main thread; the set holds identifiers only.
        _ = unsafe m_pagesWithRelaxedThirdPartyCookieBlocking.remove(pageID)
    }
}

extension WebKit.NetworkSession {
    // The session's storage manager, which it creates with the session.
    fileprivate var processStorageManager: WebKit.NetworkStorageManager {
        // Safety: the session holds its storage manager for its lifetime, and Swift retains the reference it returns.
        unsafe storageManager()
    }
}

// MARK: Downloads

@MainActor
extension WebKit.NetworkProcess {
    @cxx
    @implementation
    func applicationDidEnterBackground() {
        protectedDownloadManager().get().applicationDidEnterBackground()
    }

    @cxx
    @implementation
    func applicationWillEnterForeground() {
        protectedDownloadManager().get().applicationWillEnterForeground()
    }

    @cxx
    @implementation
    override func didCreateDownload() {
        disableTermination()
    }

    @cxx
    @implementation
    override func didDestroyDownload() {
        enableTermination()
    }
}

// MARK: Session queries and data tasks

@MainActor
extension WebKit.NetworkProcess {
    @cxx
    @implementation
    func cancelDataTask(_ identifier: WebKit.DataTaskIdentifier, _ sessionID: PAL.SessionID, _ reply: WebKit.NetworkProcess.VoidReply) {
        networkSession(sessionID)?.cancelDataTask(identifier)
        var completionHandler = reply.take()
        completionHandler()
    }

    @cxx
    @implementation
    func countNonDefaultSessionSets(_ sessionID: PAL.SessionID, _ reply: WebKit.NetworkProcess.UInt64Reply) {
        var completionHandler = reply.take()
        completionHandler(UInt64(networkSession(sessionID)?.countNonDefaultSessionSets() ?? 0))
    }

    @cxx
    @implementation
    func loadersAwaitingWebProcessTransferCountForTesting(_ sessionID: PAL.SessionID, _ reply: WebKit.NetworkProcess.UInt64Reply) {
        var completionHandler = reply.take()
        completionHandler(UInt64(networkSession(sessionID)?.loadersAwaitingWebProcessTransferCount() ?? 0))
    }
}
