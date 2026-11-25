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

// Control: JXLDecoder.withInput does not release the input before it returns, so libjxl keeps reading the freed bytes.
// Claim: J1, A1
// patched: crash SIGSEGV SIGBUS
// unpatched-stdout: OK

import Glibc
import WebCoreImageCodecLibraries

@inline(never)
func feed(_ decoder: inout JXLDecoder) {
    let file = paddedWithZeros(fixtureJXL(width: 32, height: 32), to: 8 << 20)
    // Read the header only; the rest of the image stays unconsumed in the input.
    let result = decoder.withInput(file.span) { decoder in decoder.processInput(onRow: { _, _, _ in }) }
    guard let result, result.result == .basicInfo else { fail("no basic info") }
}

func run() {
    var decoder = JXLDecoder()!
    guard decoder.subscribe(to: [.basicInfo, .fullImage]) else { fail("subscribe") }
    feed(&decoder) // the input is released here, and the array freed
    // With no input given, libjxl must ask for more; one still holding the freed bytes reads them.
    guard decoder.processInput(onRow: { _, _, _ in }) == .needMoreInput else { fail("not asking for input") }
    print("OK")
}
run()
