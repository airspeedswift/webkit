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

// Positive control: WebPDemuxer, Frame and WebPIncrementalDecoder: demux, decode a frame, read rows in a closure.
// This file must compile, with no unsafe and no library import: it is what an island writes.

import WebCoreImageCodecLibraries

func f(_ file: [UInt8]) {
    guard let demuxer = WebPDemuxer(partialData: file) else { return }
    _ = (demuxer.state, demuxer.frameCount, demuxer.canvasWidth, demuxer.canvasHeight, demuxer.hasAnimation, demuxer.loopCount)
    guard let frame = demuxer.frame(at: 0), var decoder = WebPIncrementalDecoder(frame: frame) else { return }
    _ = decoder.update()
    let sum = decoder.withDecodedRows { rows, width, rowCount, stride -> Int in
        var total = 0
        for i in 0..<rows.count { total &+= Int(rows[i]) }
        return total &+ width &+ rowCount &+ stride
    }
    _ = sum
}
