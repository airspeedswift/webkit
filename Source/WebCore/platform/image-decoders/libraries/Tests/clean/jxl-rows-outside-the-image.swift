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

// Run: libjxl delivering rows outside the image or past its right edge.
// Covers: RowSink.deliver follows JPEGXLImageDecoder::imageOut: drops x >= width or y >= height, cuts the count at the right edge (no trap).
// shim: jxl-lies.c
// env: SHIM_JXL=clean
// expect: exit 0

import Glibc
import WebCoreImageCodecLibraries

func run() {
    var d = JXLDecoder()!
    _ = d.deliverRows()
    var seen: [Int] = []
    _ = d.processInput { x, y, pixels in
        seen.append(x)
        seen.append(y)
        seen.append(pixels.count)
    }
    // The image is 4x2. The shim delivers (4,0,1) (0,2,1) (-1,0,1) (0,-1,1) (2,0,100) (3,1,1) (1,1,0).
    // Only the last three start inside; the first of them is cut to 2 pixels, the empty one is dropped.
    let expected = [2, 0, 8, 3, 1, 4]
    if seen != expected {
        print("rows seen: \(seen), expected \(expected)")
        exit(1)
    }
    print("rows as the C++ delivers them")
}
run()
