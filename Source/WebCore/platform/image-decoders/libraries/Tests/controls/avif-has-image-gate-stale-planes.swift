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

// Control: AVIFDecoder.convertToBGRA8 without its `hasImage` gate (the patch removes that one guard; `imageSize` keeps its own), after a decode that succeeded and a later one that failed.
// Claim: V3
// patch: avif-has-image-gate.patch
// patched: crash SIGSEGV SIGBUS
// env: MALLOC_MMAP_THRESHOLD_=65536
// unpatched-stdout: OK

import Glibc
import WebCoreImageCodecLibraries

/// `file` with the first bytes of the first image's data overwritten, so that image fails to decode and the second still decodes.
func withFirstImageCorrupt(_ file: [UInt8]) -> [UInt8] {
    var bytes = file
    var offset = 0
    while offset + 8 <= bytes.count {
        if bytes[offset + 4] == 0x6D, bytes[offset + 5] == 0x64, bytes[offset + 6] == 0x61, bytes[offset + 7] == 0x74 { // "mdat"
            for index in 0..<256 {
                bytes[offset + 8 + index] = 0xFF
            }
            return bytes
        }
        offset += 1
    }
    fail("no mdat box")
}

func run() {
    let width: UInt32 = 1024
    let height: UInt32 = 1024
    // The third image is not a keyframe, which makes libavif list the sync samples (and so take the second as one).
    let file = withFirstImageCorrupt(fixtureAVIFSequence(width: width, height: height, frames: 3))
    var decoder = AVIFDecoder()!
    guard decoder.parse(file), decoder.imageCount == 3 else { fail("parse") }
    // Image 1 is a keyframe and decodes on its own (libavif lends the image the codec's planes). Then image 0, a keyframe
    // before it, fails: libavif flushes and destroys the codec first, so the planes the image still points into are freed.
    // The fixed malloc threshold (the `env` header) makes a freed large buffer unmapped, not kept by malloc for reuse.
    guard decoder.nthImage(1) else { fail("image 1") }
    guard !decoder.nthImage(0) else { fail("image 0 decoded") }
    // The layer's own state says there is no image now. Touch the image through the API anyway.
    let buffer = guardBuffer(Int(width * height) * 4)
    var pixels = unsafe MutableSpan(_unsafeElements: buffer)
    _ = decoder.convertToBGRA8(premultiplyingAlpha: false, into: &pixels)
    _ = decoder.imageSize
    print("OK")
}
run()
