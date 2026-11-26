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

#include "ImageDecoder.h"
#include "ImageDecoderSwiftTypes.h"
#include <memory>
#include <span>
#include <wtf/Lock.h>
#include <wtf/TZoneMalloc.h>

namespace WebCore {

class ImageDecoderCore;
class SharedBuffer;

// The image decoder for the formats decoded in Swift (ImageDecoderCore.swift), which this class forwards to.
class SwiftImageDecoder final : public ImageDecoder {
    WTF_MAKE_TZONE_ALLOCATED(SwiftImageDecoder);
    WTF_MAKE_NONCOPYABLE(SwiftImageDecoder);
public:
    // Returns nullptr if the data does not start with the signature of a format decoded in Swift.
    static RefPtr<ImageDecoder> create(FragmentedSharedBuffer&, AlphaOption, GammaAndColorProfileOption);

    static bool supportsMediaType(MediaType type) { return type == MediaType::Image; }

    ~SwiftImageDecoder();

    size_t bytesDecodedToDetermineProperties() const final { return 0; }
    EncodedDataStatus encodedDataStatus() const final;
    IntSize size() const final;
    size_t frameCount() const final;
    RepetitionCount repetitionCount() const final;
    String filenameExtension() const final;
    std::optional<IntPoint> hotSpot() const final;

    IntSize frameSizeAtIndex(size_t, SubsamplingLevel) const final;
    bool frameIsCompleteAtIndex(size_t) const final;
    ImageOrientation frameOrientationAtIndex(size_t) const final;
    Seconds frameDurationAtIndex(size_t) const final;
    bool frameHasAlphaAtIndex(size_t) const final;
    PlatformImagePtr createFrameImageAtIndex(size_t, SubsamplingLevel = SubsamplingLevel::Default, const DecodingOptions& = DecodingOptions(DecodingMode::Synchronous)) final;

    void setData(const FragmentedSharedBuffer&, bool allDataReceived) final;
    bool isAllDataReceived() const final;
    void clearFrameBufferCache(size_t) final;

private:
    SwiftImageDecoder(ImageDecoderFormat, AlphaOption, GammaAndColorProfileOption);

    std::span<const uint8_t> dataSpan() const WTF_REQUIRES_LOCK(m_dataLock);

    ImageDecoderFormat m_format;
    // The encoded data received so far, made contiguous by setData. The lock is held across each call that replaces
    // it or gives its bytes to Swift, so the bytes stay alive and unchanged for the call, as the C++ decoders held
    // their lock across setData and each decode.
    mutable Lock m_dataLock;
    RefPtr<const SharedBuffer> m_data WTF_GUARDED_BY_LOCK(m_dataLock);
    // WebCore-Swift.h, which declares ImageDecoderCore, is included by the .cpp only.
    std::unique_ptr<ImageDecoderCore> m_core;
};

} // namespace WebCore
