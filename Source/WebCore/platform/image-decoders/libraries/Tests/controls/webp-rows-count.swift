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

// Control: WebPIncrementalDecoder.withDecodedRows without the cut of the row count libwebp reports to the frame's height (2^24 rows of a 2-row frame).
// Claim: W5, O3 (load-bearing: the rows span is sized from the count)
// shim: ../../traps/shims/webp-lies.c
// env: SHIM_WEBP=rows-huge
// builds: O
// patched: crash SIGSEGV SIGBUS SIGILL SIGTRAP
// unpatched-stdout: ROWS 2

import Glibc
import WebCoreImageCodecLibraries

func decode() {
    let file: [UInt8] = [1, 2, 3, 4]
    guard let demuxer = WebPDemuxer(partialData: file), let frame = demuxer.frame(at: 0), let decoder = WebPIncrementalDecoder(frame: frame) else { fail("no decoder") }
    var sum = 0
    var count = -1
    _ = decoder.withDecodedRows { rows, _, rowCount, _ in
        count = rowCount
        for index in stride(from: 0, to: rows.count, by: 4096) { sum &+= Int(rows[index]) }
        if rows.count > 0 { sum &+= Int(rows[rows.count - 1]) }
    }
    print("ROWS \(count)")
}

// The layer cuts the 2^24 rows to the frame's 2. Without the cut the span runs far past the 32 bytes the decoder owns
// and -O dies by SIGSEGV reading it.
decode()
