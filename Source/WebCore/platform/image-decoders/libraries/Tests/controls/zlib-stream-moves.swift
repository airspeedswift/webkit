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

// Control: the z_stream is a stored property of the Inflater instead of a heap allocation, so it moves with the owner.
// Claim: Z2
// patched: exit 0
// unpatched-stdout: ok
// patched-stdout: streamError

import Glibc
import WebCoreImageCodecLibraries

final class Holder {
    var inflater: Inflater?
}

@inline(never)
func make() -> Inflater? {
    Inflater()
}

func run() {
    let compressed = deflated([UInt8](repeating: 7, count: 1000))
    var output = [UInt8](repeating: 0, count: 2000)
    var span = output.mutableSpan
    // Move the owner: the address zlib's state remembers is not where the owner is now.
    let holder = Holder()
    holder.inflater = make()
    var padding = [Holder()]
    padding.append(holder)
    let result = padding[1].inflater!.inflate(from: compressed.span, into: &span)
    switch result.status {
    case .streamEnd: print("ok")
    case .streamError: print("streamError")
    default: fail("unexpected \(result)")
    }
}
run()
