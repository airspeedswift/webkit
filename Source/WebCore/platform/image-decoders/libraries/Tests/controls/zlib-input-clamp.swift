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

// Control: Inflater.inflate hands zlib avail_in larger than the input span (the clamp to the span removed).
// Claim: O3, Z1
// patched: crash SIGSEGV SIGBUS
// unpatched-stdout: OK

import Glibc
import WebCoreImageCodecLibraries

func run() {
    // The first 4096 bytes of an incompressible stream, ending at an inaccessible page: zlib wants more and reads on.
    var noise = [UInt8](repeating: 0, count: 1 << 20)
    var state: UInt32 = 1
    for index in 0..<noise.count {
        state = state &* 1_664_525 &+ 1_013_904_223
        noise[index] = UInt8(truncatingIfNeeded: state >> 24)
    }
    let compressed = deflated(noise)
    let buffer = guardBuffer(4096)
    for index in 0..<4096 {
        buffer[index] = compressed[index]
    }
    var output = [UInt8](repeating: 0, count: 2 << 20)
    var span = output.mutableSpan
    var inflater = Inflater()!
    let result = inflater.inflate(from: unsafe Span(_unsafeElements: UnsafeBufferPointer(buffer)), into: &span)
    guard result.status == .ok, result.bytesRead == 4096 else { fail("unexpected \(result)") }
    print("OK")
}
run()
