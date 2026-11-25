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

// Positive control: JXLDecoder: subscribe, withInput, processInput with a row closure, basic info, ICC profile.
// This file must compile, with no unsafe and no library import: it is what an island writes.

import WebCoreImageCodecLibraries

func f(_ file: [UInt8]) {
    guard var decoder = JXLDecoder() else { return }
    _ = decoder.subscribe(to: [.basicInfo, .frame, .fullImage])
    var rows = 0
    let outcome = decoder.withInput(file.span) { inner -> JXLDecoder.Status in
        let status = inner.processInput { x, y, pixels in
            rows += x + y + pixels.count
        }
        _ = inner.deliverRows()
        return status
    }
    _ = (outcome, rows, decoder.basicInfo, decoder.frameHeader, decoder.iccProfile())
    _ = decoder.discardRows()
    decoder.rewind()
    decoder.skipFrames(1)
}
