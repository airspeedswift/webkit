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

// Control: JXLDecoder.deliverRows registers a context box that is freed at once instead of the decoder's own RowSink (a block of
// 4 MiB, so that malloc maps it and free unmaps it: a freed small object would be reused, which is not deterministic).
// Claim: A3
// patched: crash SIGSEGV SIGBUS SIGILL SIGTRAP SIGABRT
// unpatched-stdout: OK

import Glibc
import WebCoreImageCodecLibraries

func run() {
    let file = fixtureJXL(width: 32, height: 32)
    var decoder = JXLDecoder()!
    guard decoder.subscribe(to: [.basicInfo, .fullImage]) else { fail("subscribe") }
    var pixelCount = 0
    let done = decoder.withInput(file.span) { decoder -> Bool in
        while true {
            switch decoder.processInput(onRow: { _, _, pixels in pixelCount += pixels.count / 4 }) {
            case .basicInfo: guard decoder.deliverRows() else { return false }
            case .fullImage: return true
            default: return false
            }
        }
    }
    guard done?.result == true, pixelCount == 32 * 32 else { fail("decoded \(pixelCount) pixels") }
    print("OK")
}
run()
