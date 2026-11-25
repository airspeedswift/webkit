/*
 * Copyright (C) 2026 Apple Inc. All rights reserved.
 *
 * Redistribution and use in source and binary forms, with or without
 * modification, are permitted provided that the following conditions
 * are met:
 * 1. Redistributions of source code must retain the above copyright
 *    notice, this list of conditions and the following disclaimer.
 * 2. Redistributions in binary form must reproduce the above copyright
 *    notice, this list of conditions and the following disclaimer in the
 *    documentation and/or other materials provided with the distribution.
 *
 * THIS SOFTWARE IS PROVIDED BY APPLE INC. AND ITS CONTRIBUTORS ``AS IS''
 * AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO,
 * THE IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR
 * PURPOSE ARE DISCLAIMED. IN NO EVENT SHALL APPLE INC. OR ITS CONTRIBUTORS
 * BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR
 * CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF
 * SUBSTITUTE GOODS OR SERVICES; LOSS OF USE, DATA, OR PROFITS; OR BUSINESS
 * INTERRUPTION) HOWEVER CAUSED AND ON ANY THEORY OF LIABILITY, WHETHER IN
 * CONTRACT, STRICT LIABILITY, OR TORT (INCLUDING NEGLIGENCE OR OTHERWISE)
 * ARISING IN ANY WAY OUT OF THE USE OF THIS SOFTWARE, EVEN IF ADVISED OF
 * THE POSSIBILITY OF SUCH DAMAGE.
 */

#pragma once

// Declarations for the image decoders' Swift, which imports this header as WebCore_Private.ImageDecoderSwiftTypes.

#include <cstddef>
#include <cstdint>
#include <span>
#include "ImageBackingStore.h"
#include <wtf/EscapableByteSpan.h>
#include <wtf/SwiftBridging.h>

namespace WebCore {

struct ImageDecoderSize {
    int32_t width;
    int32_t height;
};

struct ImageDecoderRect {
    int32_t x;
    int32_t y;
    int32_t width;
    int32_t height;
};

struct ImageDecoderOptionalPoint {
    bool hasValue;
    int32_t x;
    int32_t y;
};

struct ImageDecoderOptionalSize {
    bool hasValue;
    int32_t width;
    int32_t height;
};

// The formats ScalableImageDecoder::create recognizes, in the order it tests their signatures.
enum class ImageDecoderFormat : uint8_t { GIF = 1, PNG, ICO, JPEG, BMP, WebP, AVIF, JPEGXL };

// The first bytes of the encoded data, as many as the longest signature: "RIFF????WEBPVP".
struct ImageDecoderSignature {
    uint8_t bytes[14];
};

} // namespace WebCore
