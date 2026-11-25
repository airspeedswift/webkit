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

// Control: AVIFDecoder.parse replaces the held bytes (freeing the old ones) before it destroys the old handle that read them.
// Claim: V1
// patched: exit 0
// unpatched-stdout: OK
// patched-stdout: OK

import Glibc
import WebCoreImageCodecLibraries

@inline(never)
func load(_ decoder: inout AVIFDecoder) {
    let file = paddedWithFreeBox(tinyAVIF, to: 8 << 20)
    guard decoder.parse(file) else { fail("parse") }
}

func run() {
    var decoder = AVIFDecoder()!
    load(&decoder)
    guard decoder.nextImage() else { fail("nextImage") }
    load(&decoder) // the first array is freed before the handle that read it is destroyed, when the patch applies
    guard decoder.nextImage(), decoder.imageSize?.width == 4 else { fail("nextImage again") }
    print("OK")
}
run()
