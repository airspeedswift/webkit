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

// What decodeICOPNGEntry found: whether the PNG's size, once known, is the entry's, and its first frame, if
// PNGImageDecoder has one: its DecodingStatus and DisposalMethod raw values, duration in seconds and alpha, and
// its backing store's size and frame rect, which are zero when it has no backing store.
struct ImageDecoderPNGEntry {
    bool sizeMatchesEntry;
    bool hasFrame;
    bool failed;
    uint8_t frameStatus;
    uint8_t disposalMethod;
    double duration;
    bool hasAlpha;
    ImageDecoderSize storeSize;
    ImageDecoderRect frameRect;
};

// ICOImageDecoder.swift's PNG entries, which PNGImageDecoder decodes: decodes `data`, the entry's data so far,
// and returns the first frame's backing store, if it has one.
ImageBackingStore* WTF_NULLABLE decodeICOPNGEntry([[clang::noescape]] std::span<const uint8_t> data, bool allDataReceived, bool premultiplyAlpha, bool ignoreGammaAndColorProfile, ImageDecoderSize entrySize, ImageDecoderPNGEntry&) SWIFT_RETURNS_RETAINED;

} // namespace WebCore
