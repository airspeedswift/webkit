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

// Control: WebPDemuxer keeps only the address of the bytes it demuxed, not the array (its frames keep a share of their own), so they are freed behind libwebp's demuxer.
// Claim: W1, A1
// patched: exit 0
// unpatched-stdout: OK
// patched-stdout: OK

import Glibc
import WebCoreImageCodecLibraries

@inline(never)
func make() -> WebPDemuxer {
    let file = paddedWithZeros(fixtureWebP(width: 64, height: 64), to: 8 << 20)
    guard let demuxer = WebPDemuxer(partialData: file) else { fail("no demuxer") }
    return demuxer
}

func run() {
    let demuxer = make() // the array is released here: the patched demuxer's pointer dangles
    // Everything the demuxer answers after that, which libwebp answers from what it parsed, not from the bytes, and then a
    // decode of the frame, which reads the frame's own share (so the demuxer's hold is not what keeps the decode safe).
    guard demuxer.frameCount == 1, demuxer.canvasWidth == 64, let frame = demuxer.frame(at: 0), frame.width == 64, frame.isComplete else { fail("frame") }
    guard var decoder = WebPIncrementalDecoder(frame: frame), decoder.update() == .complete else { fail("update") }
    print("OK")
}
run()
