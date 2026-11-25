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

// What the negative controls' stress programs share.

import Glibc

func fail(_ message: String) -> Never {
    print(message)
    exit(3)
}

/// `file` followed by an ISO base media `free` box (a reader skips it) and zeros, `total` bytes in all: big enough that malloc
/// maps the array on its own and free unmaps it, so a read of it after it is freed faults.
func paddedWithFreeBox(_ file: [UInt8], to total: Int) -> [UInt8] {
    var bytes = [UInt8](repeating: 0, count: total)
    for index in 0..<file.count {
        bytes[index] = file[index]
    }
    let boxSize = UInt32(total - file.count)
    for shift in 0..<4 {
        bytes[file.count + shift] = UInt8(truncatingIfNeeded: boxSize >> UInt32(24 - 8 * shift))
    }
    for (offset, letter) in "free".utf8.enumerated() {
        bytes[file.count + 4 + offset] = letter
    }
    return bytes
}

/// `file` followed by zeros, `total` bytes in all (see `paddedWithFreeBox`).
func paddedWithZeros(_ file: [UInt8], to total: Int) -> [UInt8] {
    var bytes = [UInt8](repeating: 0, count: total)
    for index in 0..<file.count {
        bytes[index] = file[index]
    }
    return bytes
}

/// `count` writable bytes followed at once by an inaccessible page.
func guardBuffer(_ count: Int) -> UnsafeMutableBufferPointer<UInt8> {
    unsafe UnsafeMutableBufferPointer(start: unsafe ctl_guard_end(count), count: count)
}

func fixtureWebP(width: UInt32, height: UInt32) -> [UInt8] {
    var bytes = [UInt8](repeating: 0, count: Int(width * height) * 8 + 4096)
    let size = bytes.withUnsafeMutableBufferPointer { buffer in
        unsafe ctl_webp(width, height, buffer.baseAddress, buffer.count)
    }
    guard size > 0 else { fail("no WebP fixture") }
    return Array(bytes[0..<size])
}

/// A sequence of `frames` noise images (all keyframes but the last, which deliberately is not), encoded by libavif.
func fixtureAVIFSequence(width: UInt32, height: UInt32, frames: UInt32) -> [UInt8] {
    var bytes = [UInt8](repeating: 0, count: Int(width * height) * 4 + 65536)
    let size = bytes.withUnsafeMutableBufferPointer { buffer in
        unsafe ctl_avif_sequence(width, height, frames, buffer.baseAddress, buffer.count)
    }
    guard size > 0 else { fail("no AVIF fixture") }
    return Array(bytes[0..<size])
}

func fixtureJXL(width: UInt32, height: UInt32) -> [UInt8] {
    var bytes = [UInt8](repeating: 0, count: Int(width * height) * 8 + 4096)
    let size = bytes.withUnsafeMutableBufferPointer { buffer in
        unsafe ctl_jxl(width, height, buffer.baseAddress, buffer.count)
    }
    guard size > 0 else { fail("no JXL fixture") }
    return Array(bytes[0..<size])
}

func deflated(_ input: [UInt8]) -> [UInt8] {
    var bytes = [UInt8](repeating: 0, count: input.count + input.count / 100 + 1024)
    let size = bytes.withUnsafeMutableBufferPointer { output in
        input.withUnsafeBufferPointer { input in
            unsafe ctl_deflate(input.baseAddress, input.count, output.baseAddress, output.count)
        }
    }
    guard size > 0 else { fail("no zlib fixture") }
    return Array(bytes[0..<size])
}

/// Runs `body` in a child process, which must die by a trap (the layer's own check).
///
/// Prints TRAPPED and returns true on a trap.
/// A child that dies any other way (a fault, an abort) takes this process down by the same signal, so the crash is the
/// program's; a child that survives prints SURVIVED and returns false.
func expectTrap(_ body: @convention(c) () -> Void) -> Bool {
    let status = ctl_run_child(body)
    if status == 128 + SIGILL || status == 128 + SIGTRAP {
        print("TRAPPED")
        return true
    }
    if status > 128 {
        ctl_die_by(status - 128)
    }
    print("SURVIVED (child exit \(status))")
    return false
}
