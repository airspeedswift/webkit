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

// The semaphores the IPC core's Swift waits on, on Windows: darwin/IPCSemaphoreDarwin.swift's interface over Win32
// semaphores, by the names ConnectionState.swift and SyncMessageState.swift use.

/// A deadline in nanoseconds since the Unix epoch, the clock MonotonicTime reads on Windows (WTF's currentTime()).
///
/// The C++ passes an IPC::Timeout's. UInt64.max is none.
struct WaitDeadline: Sendable {
    private let uptimeNanoseconds: UInt64

    init(uptimeNanoseconds: UInt64) {
        self.uptimeNanoseconds = uptimeNanoseconds
    }

    var isInfinite: Bool { uptimeNanoseconds == .max }

    /// The milliseconds left until the deadline, rounded up so that a wait does not end before it; 0 once it passed.
    fileprivate var remainingMilliseconds: DWORD {
        var fileTime = FILETIME()
        // The out-parameter is a local.
        unsafe GetSystemTimePreciseAsFileTime(&fileTime)
        let hundredsOfNanoseconds = UInt64(fileTime.dwHighDateTime) << 32 | UInt64(fileTime.dwLowDateTime)
        // FILETIME counts from 1601-01-01.
        let now = (hundredsOfNanoseconds &- 116_444_736_000_000_000) &* 100
        if now >= uptimeNanoseconds {
            return 0
        }
        // INFINITE is DWORD.max, so a longer wait is one less.
        return DWORD(min((uptimeNanoseconds - now + 999_999) / 1_000_000, UInt64(DWORD.max - 1)))
    }
}

/// A counting Win32 semaphore.
@safe
struct WindowsSemaphore: ~Copyable, @unchecked Sendable {
    // ReleaseSemaphore and the waits are safe from any thread; the handle is the semaphore's, from init to deinit.
    private let semaphore: HANDLE

    init() {
        guard let handle = unsafe CreateSemaphoreW(nil, 0, LONG.max, nil) else {
            preconditionFailure("CreateSemaphoreW failed")
        }
        unsafe semaphore = handle
    }

    deinit {
        _ = unsafe CloseHandle(semaphore)
    }

    func signal() {
        _ = unsafe ReleaseSemaphore(semaphore, 1, nil)
    }

    /// Takes a count if there is one, without waiting.
    func tryWait() -> Bool {
        unsafe WaitForSingleObject(semaphore, 0) == 0 // WAIT_OBJECT_0
    }

    /// Takes a count, waiting for one until the deadline; false if it passed first.
    ///
    /// A wait that ends early, the clock having moved, is repeated.
    func wait(until deadline: WaitDeadline) -> Bool {
        if deadline.isInfinite {
            while unsafe WaitForSingleObject(semaphore, INFINITE) != 0 {
            }
            return true
        }
        while true {
            let milliseconds = deadline.remainingMilliseconds
            if milliseconds == 0 {
                return tryWait()
            }
            if unsafe WaitForSingleObject(semaphore, milliseconds) == 0 {
                return true
            }
        }
    }
}

/// The name SyncMessageState.swift's binary semaphore uses, on Darwin a Mach semaphore.
typealias MachSemaphore = WindowsSemaphore

/// A semaphore that a waiting thread shares with the threads that wake it.
final class SharedWindowsSemaphore: Sendable {
    private let semaphore = WindowsSemaphore()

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
typealias SharedMachSemaphore = SharedWindowsSemaphore
