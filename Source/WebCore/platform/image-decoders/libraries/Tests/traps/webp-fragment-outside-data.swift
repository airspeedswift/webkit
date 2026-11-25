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

// Trap: libwebp reporting a fragment outside the bytes it demuxed.
// Covers: WebPDemuxer.frame(at:): precondition(offset >= 0 && offset <= bytes.count && size <= bytes.count - offset).
// shim: webp-lies.c
// env: SHIM_WEBP=fragment
// expect-stderr: a WebP fragment outside the demuxed bytes

import Glibc
import WebCoreImageCodecLibraries

func decoder(_ file: [UInt8]) -> WebPIncrementalDecoder? {
    guard let demuxer = WebPDemuxer(partialData: file), let frame = demuxer.frame(at: 0) else { return nil }
    return WebPIncrementalDecoder(frame: frame)
}
func run() {
    let file: [UInt8] = [1, 2, 3, 4]
    guard let d = decoder(file) else {
        print("no decoder")
        exit(2)
    }
    _ = d.withDecodedRows { rows, width, rowCount, stride in rows.count }
    print("not trapped")
}
run()
