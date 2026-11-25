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

// Run: a byte-changing colour transform (sRGB to a linear profile) over byte and 32-bit pixel spans.
// Covers: ColorTransform.transform's two overloads write converted pixels; an identity transform could hide a mistake.
// expect: exit 0

import Glibc
import WebCoreImageCodecLibraries

func near(_ a: UInt8, _ b: Int) -> Bool { abs(Int(a) - b) <= 2 }

func run() {
    let icc = linearICC
    guard let srgb = ColorProfile.sRGB(), let linear = ColorProfile(iccData: icc.span),
        let transform = ColorTransform(from: srgb, to: linear, format: .rgba8)
    else {
        print("no transform")
        exit(2)
    }
    // sRGB (200, 100, 50) is about (147, 32, 8) in linear light; alpha is left alone.
    var bytes: [UInt8] = [200, 100, 50, 255, 200, 100, 50, 255]
    do {
        var span = bytes.mutableSpan
        transform.transform(&span)
    }
    for pixel in 0..<2 where !(near(bytes[pixel * 4], 147) && near(bytes[pixel * 4 + 1], 32) && near(bytes[pixel * 4 + 2], 8) && bytes[pixel * 4 + 3] == 255) {
        print("bytes: \(bytes)")
        exit(1)
    }
    var words: [UInt32] = [UInt32(bigEndian: 0xC8_64_32_FF), UInt32(bigEndian: 0xC8_64_32_FF)]
    do {
        var span = words.mutableSpan
        transform.transform(&span)
    }
    let expected = UInt32(bigEndian: UInt32(bytes[0]) << 24 | UInt32(bytes[1]) << 16 | UInt32(bytes[2]) << 8 | UInt32(bytes[3]))
    guard words.allSatisfy({ $0 == expected }) else {
        print("words: \(words), bytes: \(bytes)")
        exit(1)
    }
    print("converted")
}
run()
