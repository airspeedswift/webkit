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

// Trap: a decoder stored in a class, updated from the closure of its own withDecodedRows.
// Covers: dynamic exclusivity (a read of the owner overlapping a modify).
// shim: webp-lies.c
// env: SHIM_WEBP=ok
// expect-stderr-always: Simultaneous accesses
// expect-signal: SIGABRT SIGILL SIGTRAP

import Glibc
import WebCoreImageCodecLibraries

final class Box {
    var d: WebPIncrementalDecoder
    init(_ d: consuming WebPIncrementalDecoder) { self.d = d }
}
func run() {
    let file: [UInt8] = [1, 2, 3, 4]
    guard let demuxer = WebPDemuxer(partialData: file), let frame = demuxer.frame(at: 0), let d = WebPIncrementalDecoder(frame: frame) else { exit(2) }
    let box = Box(d)
    _ = box.d.withDecodedRows { _, _, _, _ in box.d.update() }
    print("not trapped")
}
run()
