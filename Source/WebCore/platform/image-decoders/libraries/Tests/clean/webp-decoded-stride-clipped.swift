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

// Run: libwebp reporting something an honest one never does: a stride that is not the configured one is ignored: the layer's own is used.
// Covers: WebPIncrementalDecoder.withDecodedRows follows WEBPImageDecoder::applyPostProcessing: rows and width are cut
// to the frame's (copyRows, copyWidth), and the stride is the layer's own (no trap, as the C++ has none).
// shim: webp-lies.c
// env: SHIM_WEBP=stride
// expect: exit 0

import Glibc
import WebCoreImageCodecLibraries

func run() {
    let file: [UInt8] = [1, 2, 3, 4]
    guard let demuxer = WebPDemuxer(partialData: file), let frame = demuxer.frame(at: 0), let decoder = WebPIncrementalDecoder(frame: frame) else {
        print("no decoder")
        exit(2)
    }
    // The shim's frame is 4x2, so the layer's stride is 16.
    let seen = decoder.withDecodedRows { rows, width, rowCount, stride in [width, rowCount, stride, rows.count] }
    let expected = [4, 1, 16, 16]
    if seen != expected {
        print("rows seen: \(String(describing: seen)), expected \(expected)")
        exit(1)
    }
    print("as the C++ clips")
}
run()
