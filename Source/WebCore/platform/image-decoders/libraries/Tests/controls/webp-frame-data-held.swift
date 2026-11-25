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

// Control: WebPDemuxer.Frame keeps only the address of the bytes of its bitstream, not a share of the array, so the decoder made from it reads freed memory.
// Claim: W1, W4, A1
// patched: crash SIGSEGV SIGBUS
// unpatched-stdout: OK

import Glibc
import WebCoreImageCodecLibraries

@inline(never)
func make() -> WebPDemuxer.Frame {
    // The array is 8 MiB, so malloc maps it on its own and free unmaps it, and the frame's bitstream is 4 KiB of noise or more.
    let file = paddedWithZeros(fixtureWebP(width: 64, height: 64), to: 8 << 20)
    guard let demuxer = WebPDemuxer(partialData: file), let frame = demuxer.frame(at: 0) else { fail("no frame") }
    return frame // the demuxer and the file are gone; only the frame's share, when it has one, keeps the bytes
}

func run() {
    let frame = make()
    guard var decoder = WebPIncrementalDecoder(frame: frame), decoder.update() == .complete else { fail("update") }
    print("OK")
}
run()
