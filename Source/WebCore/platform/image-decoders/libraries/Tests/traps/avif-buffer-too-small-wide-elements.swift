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

// Trap: convertToBGRA8 into seven 32-bit elements (28 bytes) for a 4x2 image.
// Covers: AVIFDecoder.convertToBGRA8: precondition(rowBytes * height <= byteCount), 4-byte elements.
// expect-stderr: AVIF pixels need width * 4 * height bytes

import Glibc
import WebCoreImageCodecLibraries

func run() {
    var d = AVIFDecoder()!
    guard d.parse(tinyAVIF), d.nextImage(), let size = d.imageSize, size.width == 4, size.height == 2 else {
        print("fixture did not decode")
        exit(2)
    }
    var pixels = [UInt32](repeating: 0, count: 7)
    var span = pixels.mutableSpan
    _ = d.convertToBGRA8(premultiplyingAlpha: false, into: &span)
    print("converted")
}
run()
