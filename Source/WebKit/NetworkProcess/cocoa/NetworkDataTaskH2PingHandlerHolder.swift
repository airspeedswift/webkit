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

#if WTF_PLATFORM_COCOA

import Synchronization
import WebKit_Internal

/// The handler of one H2 ping, which CFNetwork's report blocks reach on whatever queue CFNetwork reports on.
///
/// `completion` is stored on the main thread by `setH2PingCallbackSwift`, and taken out and called once, under the
/// lock, by the report block that runs, on CFNetwork's queue. The holder is released, with the handler if no block
/// took it, on the queue where CFNetwork releases its last block; the handler's finalizer then reports the error on
/// the main run loop. The C++ override builds the handler with `CompletionHandlerCallThread::AnyThread` for these
/// queues.
final class NetworkDataTaskH2PingHandlerHolder: @unchecked Sendable {
    private let lock = Mutex<Void>(())
    private var completion: WebKit.H2PingHandlerArgument

    init(_ completion: WebKit.H2PingHandlerArgument) {
        self.completion = completion
    }

    /// Runs `body` with the handler, under the lock. `body` must not keep the handler or anything it reaches.
    func withLock<Result: Sendable>(_ body: (inout WebKit.H2PingHandlerArgument) -> Result) -> Result {
        lock.withLock { _ in
            body(&completion)
        }
    }
}

// So a debugger or print never reads `completion` outside the lock.
extension NetworkDataTaskH2PingHandlerHolder: CustomReflectable {
    var customMirror: Mirror {
        Mirror(self, children: [])
    }
}

#endif
