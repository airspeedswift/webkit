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

// Run: libwebp reporting a frame of 0x0, as the demuxer does for a partial frame whose header has not arrived.
// Covers: WebPIncrementalDecoder.init accepts a zero width and height (the other side of W7's check), as
// WEBPImageDecoder decoded such a frame; its rows are empty.
// shim: webp-lies.c
// env: SHIM_WEBP=zero
// expect: exit 0

import Glibc
import WebCoreImageCodecLibraries

func run() {
    let file: [UInt8] = [1, 2, 3, 4]
    guard let demuxer = WebPDemuxer(partialData: file), let frame = demuxer.frame(at: 0), let decoder = WebPIncrementalDecoder(frame: frame) else {
        print("no decoder")
        exit(1)
    }
    let seen = decoder.withDecodedRows { rows, width, rowCount, stride in [width, rowCount, stride, rows.count] }
    let expected = [0, 0, 0, 0]
    if seen != expected {
        print("rows seen: \(String(describing: seen)), expected \(expected)")
        exit(1)
    }
    print("a decoder with no rows")
}
run()
