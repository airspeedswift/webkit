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

// Control: Inflater.deinit frees the z_stream before inflateEnd reads it (destroy-before-free order reversed).
// Claim: O2, Z2
// env: MALLOC_PERTURB_=165
// env: GLIBC_TUNABLES=glibc.malloc.tcache_count=0
// patched: crash SIGSEGV SIGBUS
// unpatched-stdout: OK

import Glibc
import WebCoreImageCodecLibraries

func run() {
    let compressed = deflated([UInt8](repeating: 7, count: 1000))
    for _ in 0..<3 {
        var output = [UInt8](repeating: 0, count: 2000)
        var span = output.mutableSpan
        var inflater = Inflater()!
        let result = inflater.inflate(from: compressed.span, into: &span)
        guard result.status == .streamEnd, result.bytesWritten == 1000 else { fail("unexpected \(result)") }
    }
    print("OK")
}
run()
