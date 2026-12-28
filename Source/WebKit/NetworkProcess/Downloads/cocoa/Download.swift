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

#if WTF_PLATFORM_COCOA

import Foundation

extension WebKit.Download {
    private func releaseLog(_ message: Swift.String) {
        WebKit.LogChannel.Network().releaseLog
            .log("[downloadID=\(self.downloadID().toUInt64())] Download::\(message, privacy: .public)")
    }

    private func releaseLogError(_ message: Swift.String) {
        WebKit.LogChannel.Network().releaseLog
            .error("[downloadID=\(self.downloadID().toUInt64())] Download::\(message, privacy: .public)")
    }

    /// Makes the URL session download task that resumes the download from resume data that holds its local path, on
    /// the session's default session with credential storage, and starts it.
    ///
    /// The task is nil, after a log, if the session is gone or the data makes no task; a task whose identifier is zero
    /// is given back without being registered or started.
    fileprivate func resumeDownloadTask(_ resumeData: NSObject?, _ path: WTF.String) -> URLSessionDownloadTask? {
        guard let networkSession = WebKit.networkSessionCocoaOfDownload(self) else {
            releaseLog("resume: Could not find network session with given session ID")
            return nil
        }

        let sessionWrapper = networkSession.state.defaultSessionSet.sessionWithCredentialStorage
        guard let session = sessionWrapper.session,
            let downloadTask = WebKit.downloadTaskWithResumeData(session, resumeData)
        else {
            releaseLogError("resume: Could not create download task from resume data")
            return nil
        }
        let taskIdentifier = downloadTask.taskIdentifier
        guard taskIdentifier != 0 else {
            releaseLogError("resume: Could not resume download, since task identifier is 0")
            return downloadTask
        }
        let downloadID = self.downloadID()
        sessionWrapper.withTaskMaps { taskMaps in
            assert(taskMaps.downloadMap[taskIdentifier] == nil)
            // The first entry stays, as HashMap::add kept it.
            if taskMaps.downloadMap[taskIdentifier] == nil {
                taskMaps.downloadMap[taskIdentifier] = downloadID
            }
        }
        downloadTask._pathToDownloadTaskFile = path.createNSString().get()
        downloadTask.resume()
        return downloadTask
    }

    /// Tells the UI process where the download's file is, as `MessageSender::send` did: not at all without a connection.
    @cxx
    @implementation
    func didCreateDestination(_ path: WTF.String) {
        guard let connection = downloadProxyConnection() else {
            return
        }
        Messages.DownloadProxy.sendDidCreateDestination(connection, downloadID().toUInt64(), path)
    }

    /// What a resumed download's data is stamped with: the protections it was created with, whether its last
    /// transaction went through a proxy (private relay), and the task's original, else current, request URL.
    ///
    /// A download with no task, or a task with no metrics or request, reads as not relayed with the empty URL.
    @cxx
    @implementation
    func currentResumeInfo() -> WebKit.Download.ResumeInfo {
        let task = m_downloadTask.get()
        let metrics = task?._incompleteTaskMetrics.transactionMetrics.last
        let wasPrivateRelayed = metrics?._privacyStance == nw_connection_privacy_stance_proxied
        let request = task?.originalRequest ?? task?.currentRequest
        return WebKit.Download.ResumeInfo(
            advancedPrivacyProtections: m_advancedPrivacyProtections,
            wasPrivateRelayed: wasPrivateRelayed,
            url: WTF.URL(request?.url)
        )
    }

    /// Cancels the download task, and calls the handler with the resume data the task produced, or nil, on the main
    /// actor: inline if the SDK's block runs on the main thread, as `ensureOnMainRunLoop` ran it, else on a later
    /// main-actor turn.
    ///
    /// The SDK's block holds only the box that owns the handler: if the SDK releases its block uncalled, or there is
    /// no download task, the handler is destroyed uncalled. C++ calls this without an isolation check, from
    /// `Download::platformCancelNetworkLoad` on the main thread.
    @MainActor
    @cxx
    @implementation
    func cancelByProducingResumeData(_ completion: WebKit.DownloadCancelHandlerArgument) {
        let box = DownloadCancelHandlerBox(completion.take())
        m_downloadTask.get()?
            .cancel { resumeData in
                if Thread.isMainThread {
                    // Safety: the branch runs only on the main thread, tested on the line above.
                    MainActor.assumeIsolated {
                        box.call(resumeData)
                    }
                } else {
                    Task { @MainActor in
                        box.call(resumeData)
                    }
                }
            }
    }
}

/// Owns the handler of `cancelByProducingResumeData` for the SDK's block, which may run on any thread: the handler is
/// reached only on the main actor, so the box can be sent to the block.
@MainActor
private final class DownloadCancelHandlerBox {
    private var handler: WebKit.DownloadCancelHandler

    init(_ handler: consuming WebKit.DownloadCancelHandler) {
        self.handler = handler
    }

    func call(_ resumeData: Data?) {
        WebKit.callDownloadCancelHandler(&handler, resumeData)
    }
}

/// What `Download::resume` calls: see `resumeDownloadTask`.
@_expose(Cxx)
func downloadResumeDownloadTask(
    _ download: WebKit.Download,
    _ resumeData: NSObject?,
    _ path: WTF.String
) -> URLSessionDownloadTask? {
    download.resumeDownloadTask(resumeData, path)
}

#endif

// Built on every port, as Download.cpp is.
extension WebKit.Download {
    @cxx
    @implementation
    func messageSenderDestinationID() -> UInt64 {
        m_downloadID.toUInt64()
    }
}
