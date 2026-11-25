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

// Control: AVIFDecoder.convertToBGRA8 without its precondition on the size of the pixels (the image needs 32 bytes, 16 are given).
// Claim: V2, O3
// patched: crash SIGSEGV SIGBUS
// unpatched-stdout: TRAPPED

import Glibc
import WebCoreImageCodecLibraries

func convert() {
    var decoder = AVIFDecoder()!
    guard decoder.parse(tinyAVIF), decoder.nextImage() else { fail("decode") }
    let buffer = guardBuffer(16)
    var pixels = unsafe MutableSpan(_unsafeElements: buffer)
    _ = decoder.convertToBGRA8(premultiplyingAlpha: false, into: &pixels)
}

// The layer must refuse by trapping, in a child; a child that writes past the pixels dies by SIGSEGV and so does this program.
guard expectTrap({ convert() }) else { fail("no trap") }
