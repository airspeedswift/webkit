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

// The data task's decisions on a response, from values. The task itself stays C++ (NetworkDataTask.cpp): it is the
// base of each platform's task, which reads its state in place, and it calls its session and its client.

/// The message a load is cancelled with when its HTTP/0.9 response came from a port other than its scheme's default,
/// or a null string when the load goes on.
@_expose(Cxx)
func networkDataTaskHTTP09RefusalMessage(_ url: consuming WTF.URL, _ isOnDefaultPort: Bool) -> WTF.String {
    if isOnDefaultPort {
        return WTF.String()
    }
    return networkDataTaskCancellationMessage(url, WTF.String("' because it is using HTTP/0.9."))
}

/// The message a load from a secure page is cancelled with when its localhost URL resolved to an address that is not
/// a loopback address, or a null string when the load goes on.
@_expose(Cxx)
func networkDataTaskLocalhostRefusalMessage(_ url: consuming WTF.URL, _ resolvedToNonLoopback: Bool) -> WTF.String {
    if !resolvedToNonLoopback {
        return WTF.String()
    }
    return networkDataTaskCancellationMessage(
        url,
        WTF.String("' because localhost did not resolve to a loopback address.")
    )
}

private func networkDataTaskCancellationMessage(_ url: borrowing WTF.URL, _ reason: consuming WTF.String) -> WTF.String {
    var message = WTF.StringBuilder()
    message.append(WTF.String("Cancelled load from '"))
    message.append(url.stringCenterEllipsizedToLength())
    message.append(reason)
    return message.toStringCopy()
}

// The data task's pending download, which its load sets when the load becomes a download.
extension WebKit.NetworkDataTask {
    /// `NetworkDataTask::setPendingDownload`: a task's pending download is set once.
    @cxx
    @implementation
    func setPendingDownload(_ pendingDownload: WebKit.PendingDownload) {
        assert(m_pendingDownload.get() == nil)
        m_pendingDownload = WebKit.WeakPtrPendingDownload(pendingDownload, .Yes)
    }
}
