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

internal import WinSDK
internal import wtf.Core.MonotonicTime

// The semaphores the IPC core's Swift waits on, on Windows: unix/IPCSemaphorePOSIX.swift's interface over Win32
// semaphores, by the names ConnectionState.swift and SyncMessageState.swift use.

/// A deadline in nanoseconds since MonotonicTime's epoch, the clock IPC::Timeout's deadline is on.
///
/// The C++ passes an IPC::Timeout's. UInt64.max is none.
struct WaitDeadline: Sendable {
    private let uptimeNanoseconds: UInt64

    init(uptimeNanoseconds: UInt64) {
        self.uptimeNanoseconds = uptimeNanoseconds
    }

    var isInfinite: Bool { uptimeNanoseconds == .max }

    /// The whole milliseconds until the deadline, rounded up, as WaitForSingleObject takes them; 0 once it has passed.
    fileprivate var remainingMilliseconds: DWORD {
        let now = WTF.MonotonicTime.now().secondsSinceEpoch().value() * 1_000_000_000
        let remaining = Double(uptimeNanoseconds) - now
        if remaining <= 0 {
            return 0
        }
        return DWORD(min((remaining / 1_000_000).rounded(.up), Double(INFINITE - 1)))
    }
}

/// A counting Win32 semaphore.
@safe
struct Win32Semaphore: ~Copyable, @unchecked Sendable {
    // ReleaseSemaphore and the waits are safe from any thread; the handle is the semaphore's, from init to deinit.
    private let semaphore: HANDLE

    init() {
        guard let semaphore = unsafe CreateSemaphoreW(nil, 0, LONG.max, nil) else {
            preconditionFailure("CreateSemaphoreW failed")
        }
        unsafe self.semaphore = semaphore
    }

    deinit {
        _ = unsafe CloseHandle(semaphore)
    }

    func signal() {
        _ = unsafe ReleaseSemaphore(semaphore, 1, nil)
    }

    /// Takes a count if there is one, without waiting.
    func tryWait() -> Bool {
        unsafe WaitForSingleObject(semaphore, 0) == WAIT_OBJECT_0
    }

    /// Takes a count, waiting for one until the deadline; false if it passed first.
    func wait(until deadline: WaitDeadline) -> Bool {
        if deadline.isInfinite {
            return unsafe WaitForSingleObject(semaphore, INFINITE) == WAIT_OBJECT_0
        }
        while true {
            let milliseconds = deadline.remainingMilliseconds
            if unsafe WaitForSingleObject(semaphore, milliseconds) == WAIT_OBJECT_0 {
                return true
            }
            if milliseconds == 0 {
                return false
            }
        }
    }
}

/// The name SyncMessageState.swift's binary semaphore uses, on Darwin a Mach semaphore.
typealias MachSemaphore = Win32Semaphore

/// A semaphore that a waiting thread shares with the threads that wake it.
final class SharedWin32Semaphore: Sendable {
    private let semaphore = Win32Semaphore()

    func signal() {
        semaphore.signal()
    }

    func tryWait() -> Bool {
        semaphore.tryWait()
    }

    func wait(until deadline: WaitDeadline) -> Bool {
        semaphore.wait(until: deadline)
    }
}

/// The name ConnectionState.swift uses, on Darwin a Mach semaphore's.
typealias SharedMachSemaphore = SharedWin32Semaphore
