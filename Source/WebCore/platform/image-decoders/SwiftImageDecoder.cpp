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

#include "config.h"
#include "SwiftImageDecoder.h"

#include "ImageBackingStore.h"
#include "PNGImageDecoder.h"
#include "SharedBuffer.h"
#include "WebCore-Swift.h"
#include <wtf/TZoneMallocInlines.h>

namespace WebCore {

WTF_MAKE_TZONE_ALLOCATED_IMPL(SwiftImageDecoder);

// The image decoders' Swift uses these values.
static_assert(static_cast<uint8_t>(EncodedDataStatus::Error) == 0 && static_cast<uint8_t>(EncodedDataStatus::TypeAvailable) == 2
    && static_cast<uint8_t>(EncodedDataStatus::SizeAvailable) == 3 && static_cast<uint8_t>(EncodedDataStatus::Complete) == 4);
static_assert(static_cast<uint8_t>(DecodingStatus::Invalid) == 0 && static_cast<uint8_t>(DecodingStatus::Partial) == 1
    && static_cast<uint8_t>(DecodingStatus::Complete) == 2);
static_assert(static_cast<uint8_t>(ScalableImageDecoderFrame::DisposalMethod::Unspecified) == 0
    && static_cast<uint8_t>(ScalableImageDecoderFrame::DisposalMethod::DoNotDispose) == 1
    && static_cast<uint8_t>(ScalableImageDecoderFrame::DisposalMethod::RestoreToBackground) == 2
    && static_cast<uint8_t>(ScalableImageDecoderFrame::DisposalMethod::RestoreToPrevious) == 3);
static_assert(static_cast<uint8_t>(ImageOrientation::Orientation::None) == 1);
static_assert(RepetitionCountNone == 0 && RepetitionCountOnce == 1 && RepetitionCountInfinite == -1);

RefPtr<ImageDecoder> SwiftImageDecoder::create(FragmentedSharedBuffer& data, AlphaOption alphaOption, GammaAndColorProfileOption gammaAndColorProfileOption)
{
    ImageDecoderSignature signature;
    if (data.size() < std::size(signature.bytes))
        return nullptr;
    data.copyTo(std::span { signature.bytes });

    auto format = imageDecoderSniff(signature);
    if (!format)
        return nullptr;

    // FIXME: Delete this once APNG is decoded in Swift: until then a PNG is decoded here only when its first IDAT
    // is known to come before any acTL or fcTL, and PNGImageDecoder decodes the others.
    if (static_cast<ImageDecoderFormat>(format) == ImageDecoderFormat::PNG) {
        Ref contiguousData = data.makeContiguous();
        if (!imageDecoderIsStillPNG(contiguousData->span()))
            return nullptr;
    }
    return adoptRef(*new SwiftImageDecoder(static_cast<ImageDecoderFormat>(format), alphaOption, gammaAndColorProfileOption));
}

SwiftImageDecoder::SwiftImageDecoder(ImageDecoderFormat format, AlphaOption alphaOption, GammaAndColorProfileOption gammaAndColorProfileOption)
    : m_format(format)
    , m_core(makeUniqueWithoutFastMallocCheck<ImageDecoderCore>(ImageDecoderCore::init(static_cast<uint8_t>(format), alphaOption == AlphaOption::Premultiplied, gammaAndColorProfileOption == GammaAndColorProfileOption::Ignored)))
{
}

SwiftImageDecoder::~SwiftImageDecoder() = default;

EncodedDataStatus SwiftImageDecoder::encodedDataStatus() const
{
    return static_cast<EncodedDataStatus>(imageDecoderEncodedDataStatus(*m_core));
}

IntSize SwiftImageDecoder::size() const
{
    auto size = imageDecoderSize(*m_core);
    return { size.width, size.height };
}

size_t SwiftImageDecoder::frameCount() const
{
    return imageDecoderFrameCount(*m_core);
}

RepetitionCount SwiftImageDecoder::repetitionCount() const
{
    return imageDecoderRepetitionCount(*m_core);
}

String SwiftImageDecoder::filenameExtension() const
{
    switch (m_format) {
    case ImageDecoderFormat::GIF:
        return "gif"_s;
    case ImageDecoderFormat::PNG:
        return "png"_s;
    case ImageDecoderFormat::ICO:
        return "ico"_s;
    case ImageDecoderFormat::JPEG:
        return "jpg"_s;
    case ImageDecoderFormat::BMP:
        return "bmp"_s;
    case ImageDecoderFormat::WebP:
        return "webp"_s;
    case ImageDecoderFormat::AVIF:
        return "avif"_s;
    case ImageDecoderFormat::JPEGXL:
        return "jxl"_s;
    }
    RELEASE_ASSERT_NOT_REACHED();
}

std::optional<IntPoint> SwiftImageDecoder::hotSpot() const
{
    auto hotSpot = imageDecoderHotSpot(*m_core);
    if (!hotSpot.hasValue)
        return std::nullopt;
    return IntPoint { hotSpot.x, hotSpot.y };
}

IntSize SwiftImageDecoder::frameSizeAtIndex(size_t index, SubsamplingLevel) const
{
    auto size = imageDecoderFrameSize(*m_core, index);
    return { size.width, size.height };
}

bool SwiftImageDecoder::frameIsCompleteAtIndex(size_t index) const
{
    return imageDecoderFrameIsComplete(*m_core, index);
}

ImageOrientation SwiftImageDecoder::frameOrientationAtIndex(size_t index) const
{
    return static_cast<ImageOrientation::Orientation>(imageDecoderFrameOrientation(*m_core, index));
}

std::optional<IntSize> SwiftImageDecoder::frameDensityCorrectedSizeAtIndex(size_t index) const
{
    auto size = imageDecoderFrameDensityCorrectedSize(*m_core, index);
    if (!size.hasValue)
        return std::nullopt;
    return IntSize { size.width, size.height };
}

Seconds SwiftImageDecoder::frameDurationAtIndex(size_t index) const
{
    return Seconds { imageDecoderFrameDuration(*m_core, index) };
}

bool SwiftImageDecoder::frameHasAlphaAtIndex(size_t index) const
{
    return imageDecoderFrameHasAlpha(*m_core, index);
}

PlatformImagePtr SwiftImageDecoder::createFrameImageAtIndex(size_t index, SubsamplingLevel, const DecodingOptions&)
{
    RefPtr backingStore = adoptRef(imageDecoderFrameBackingStore(*m_core, index));
    if (!backingStore)
        return nullptr;

    // Return the buffer contents as a native image. For some ports, the data
    // is already in a native container, and this just increments its refcount.
    return backingStore->image();
}

void SwiftImageDecoder::setData(const FragmentedSharedBuffer& data, bool allDataReceived)
{
    Ref contiguousData = data.makeContiguous();
    imageDecoderSetData(*m_core, contiguousData->span(), allDataReceived);
}

bool SwiftImageDecoder::isAllDataReceived() const
{
    return encodedDataStatus() == EncodedDataStatus::Complete;
}

void SwiftImageDecoder::clearFrameBufferCache(size_t index)
{
    imageDecoderClearFrameBufferCache(*m_core, index);
}

ImageBackingStore* decodeICOPNGEntry([[clang::noescape]] std::span<const uint8_t> data, bool allDataReceived, bool premultiplyAlpha, bool ignoreGammaAndColorProfile, ImageDecoderSize entrySize, ImageDecoderPNGEntry& entry)
{
    Ref decoder = PNGImageDecoder::create(premultiplyAlpha ? AlphaOption::Premultiplied : AlphaOption::NotPremultiplied, ignoreGammaAndColorProfile ? GammaAndColorProfileOption::Ignored : GammaAndColorProfileOption::Applied);
    decoder->setData(SharedBuffer::create(data).get(), allDataReceived);
    entry = { };
    entry.sizeMatchesEntry = decoder->encodedDataStatus() < EncodedDataStatus::SizeAvailable || decoder->size() == IntSize { entrySize.width, entrySize.height };
    if (!entry.sizeMatchesEntry)
        return nullptr;

    auto* frame = static_cast<PNGImageDecoder&>(decoder.get()).firstFrameBuffer();
    if (!frame)
        return nullptr;

    entry.hasFrame = true;
    entry.failed = decoder->failed();
    entry.frameStatus = static_cast<uint8_t>(frame->decodingStatus());
    entry.disposalMethod = static_cast<uint8_t>(frame->disposalMethod());
    entry.duration = frame->duration().seconds();
    entry.hasAlpha = frame->hasAlpha();
    RefPtr backingStore = frame->backingStore();
    if (!backingStore)
        return nullptr;
    entry.storeSize = { backingStore->size().width(), backingStore->size().height() };
    auto& rect = backingStore->frameRect();
    entry.frameRect = { rect.x(), rect.y(), rect.width(), rect.height() };
    return backingStore.leakRef();
}

} // namespace WebCore
