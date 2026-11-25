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

// Control: AVIFDecoder.convertToBGRA8 without its `hasImage` gate (the patch removes that one guard; `imageSize` keeps its own) (a parsed file whose image was never decoded, then one whose decode failed).
// These two states hold no dangling pointer, so the gate's removal is harmless in them; the state it is for is in avif-has-image-gate-stale-planes.
// Claim: V3
// patched: exit 0
// unpatched-stdout: OK
// patched-stdout: OK

import Glibc
import WebCoreImageCodecLibraries

func run() {
    var decoder = AVIFDecoder()!
    guard decoder.parse(tinyAVIF) else { fail("parse") }
    // Parsed, nothing decoded: libavif's image is allocated but empty.
    let buffer = guardBuffer(32)
    var pixels = unsafe MutableSpan(_unsafeElements: buffer)
    _ = decoder.convertToBGRA8(premultiplyingAlpha: false, into: &pixels)
    _ = decoder.imageSize
    // A decode that fails: the file cut short after its header.
    var cut = AVIFDecoder()!
    _ = cut.parse(Array(tinyAVIF[0..<(tinyAVIF.count - 8)]))
    _ = cut.nextImage()
    let second = guardBuffer(32)
    var secondPixels = unsafe MutableSpan(_unsafeElements: second)
    _ = cut.convertToBGRA8(premultiplyingAlpha: false, into: &secondPixels)
    _ = cut.imageSize
    print("OK")
}
run()
