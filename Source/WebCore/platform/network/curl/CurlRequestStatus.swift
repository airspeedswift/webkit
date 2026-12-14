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

import Synchronization
internal import WebCore_Private.Core.CurlParsersSwiftTypes
internal import WebCore_Private.CurlRequest
internal import WebCore_Private.CurlSwiftBoundary

/// What a request's transfer shares between the main thread and the scheduler's thread, under one lock.
///
/// The C++ read and wrote the notification flags on both threads with no lock; every member is now reached only inside
/// `withLock`. The lock is not recursive: no region calls out of the request or takes the lock again.
///
/// - `cancelled`: written on the main thread (`cancel()`), read on both.
/// - `completed`: written on the scheduler's thread (`didCompleteTransfer`), read on both.
/// - `didNotifyResponse`: written on the scheduler's thread, or the main thread for a file, before the response is
///   handed to the client; read on both.
/// - `didReturnFromNotify`: written on the main thread (`completeDidReceiveResponse`), read on both.
/// - `mustInvokeCancelTransfer`: written on the scheduler's thread and the main thread around a late response, read on
///   the main thread (`cancel()`).
/// - `user`, `password`, `authType`, `shouldDisableServerTrustEvaluation`, `localhostAlias`: written on the main thread
///   before `resume()`, read on the scheduler's thread when the transfer is set up, and the strings also on the main
///   thread (`CurlRequest::user`). The strings are isolated copies, made inside the region; a region that reads one
///   gives out an isolated copy only.
/// - `formData`: set on the main thread when the transfer is made (the resolved FormData), taken by the transfer's setup
///   on the scheduler's thread, which then holds the only reference: FormData's count is not atomic, so the status must
///   not release it on another thread.
final class CurlRequestStatus: @unchecked Sendable {
    private let lock = Mutex<Void>(())
    private var cancelled = false
    private var completed = false
    private var didNotifyResponse = false
    private var didReturnFromNotify = false
    private var mustInvokeCancelTransfer = false
    private var user = WTF.String()
    private var password = WTF.String()
    private var authType = Int(WebCore.curlAuthAny())
    private var shouldDisableServerTrustEvaluation = false
    private var localhostAlias = CurlTransferHandle.LocalhostAlias.disable
    private var formData: WebCore.FormData?

    init(formData: WebCore.FormData?) {
        self.formData = formData
    }

    /// The status, inside the lock: only `withLock` makes one, and it does not leave the region.
    struct Locked: ~Copyable {
        private let status: CurlRequestStatus

        fileprivate init(_ status: CurlRequestStatus) {
            self.status = status
        }

        var cancelled: Bool {
            get { status.cancelled }
            nonmutating set { status.cancelled = newValue }
        }
        var completed: Bool {
            get { status.completed }
            nonmutating set { status.completed = newValue }
        }
        var didNotifyResponse: Bool {
            get { status.didNotifyResponse }
            nonmutating set { status.didNotifyResponse = newValue }
        }
        var didReturnFromNotify: Bool {
            get { status.didReturnFromNotify }
            nonmutating set { status.didReturnFromNotify = newValue }
        }
        var mustInvokeCancelTransfer: Bool {
            get { status.mustInvokeCancelTransfer }
            nonmutating set { status.mustInvokeCancelTransfer = newValue }
        }
        var user: WTF.String {
            get { status.user }
            nonmutating set { status.user = newValue }
        }
        var password: WTF.String {
            get { status.password }
            nonmutating set { status.password = newValue }
        }
        var authType: Int {
            get { status.authType }
            nonmutating set { status.authType = newValue }
        }
        var shouldDisableServerTrustEvaluation: Bool {
            get { status.shouldDisableServerTrustEvaluation }
            nonmutating set { status.shouldDisableServerTrustEvaluation = newValue }
        }
        var localhostAlias: CurlTransferHandle.LocalhostAlias {
            get { status.localhostAlias }
            nonmutating set { status.localhostAlias = newValue }
        }
        /// Hands the form data over: the status no longer holds it.
        func takeFormData() -> WebCore.FormData? {
            let formData = status.formData
            status.formData = nil
            return formData
        }
    }

    /// Runs `body` inside the lock.
    ///
    /// `body` must not keep the status's strings or form data, or anything they reach, but an isolated copy of a
    /// string; the form data leaves only through `takeFormData()`, for the transfer's setup.
    func withLock<Result: Sendable>(_ body: (borrowing Locked) -> Result) -> Result {
        lock.withLock { _ in body(Locked(self)) }
    }
}

// The view stays inside the region that made it.
@available(*, unavailable)
extension CurlRequestStatus.Locked: Sendable {}

// So a debugger or print never reads the status outside the lock.
extension CurlRequestStatus: CustomReflectable {
    var customMirror: Mirror {
        Mirror(self, children: [])
    }
}
