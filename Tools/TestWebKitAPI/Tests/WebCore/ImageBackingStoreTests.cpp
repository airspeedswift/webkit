/*
 * Copyright (C) 2026 Igalia S.L. All rights reserved.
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

#include "Helpers/Test.h"
#include <WebCore/GraphicsContext.h>
#include <WebCore/ImageBuffer.h>
#include <WebCore/ImageDecoder.h>
#include <WebCore/IntSize.h>
#include <WebCore/NativeImage.h>
#include <WebCore/PixelBuffer.h>
#include <WebCore/SharedBuffer.h>
#include <wtf/Vector.h>

// With CG, ImageDecoder::create makes ImageIO's decoders, which have no backing store of ours.
#if !USE(CG)

namespace TestWebKitAPI {
using namespace WebCore;

namespace {

// A GIF's frames start from a copy of the previous frame's backing store, which the decoder makes whenever a frame
// does not dispose to the background over the whole canvas. These tests decode animated GIFs and read the frames back,
// so they check the copy through the decoder: its pixels, its independence from the source, and the frame rect the
// decoder reads back off the source frame to dispose of it.

constexpr unsigned canvasSize = 8;

struct Frame {
    unsigned x, y, width, height;
    unsigned disposalMethod;
    uint8_t colorIndex;
};

static void append16(Vector<uint8_t>& data, unsigned value)
{
    data.append(value & 0xff);
    data.append((value >> 8) & 0xff);
}

// The LZW stream of a frame of one colour: a clear code before every second pixel keeps the codes three bits wide.
static void appendSolidImageData(Vector<uint8_t>& data, unsigned pixelCount, uint8_t colorIndex)
{
    constexpr unsigned clearCode = 4;
    constexpr unsigned endCode = 5;
    Vector<uint8_t> packed;
    uint32_t bitBuffer = 0;
    unsigned bitCount = 0;
    auto emit = [&](unsigned code) {
        bitBuffer |= code << bitCount;
        bitCount += 3;
        while (bitCount >= 8) {
            packed.append(bitBuffer & 0xff);
            bitBuffer >>= 8;
            bitCount -= 8;
        }
    };
    for (unsigned i = 0; i < pixelCount; ++i) {
        if (!(i % 2))
            emit(clearCode);
        emit(colorIndex);
    }
    emit(endCode);
    if (bitCount)
        packed.append(bitBuffer & 0xff);

    data.append(2); // Minimum code size.
    for (size_t offset = 0; offset < packed.size(); offset += 255) {
        size_t length = std::min<size_t>(255, packed.size() - offset);
        data.append(length);
        data.append(packed.subspan(offset, length));
    }
    data.append(0);
}

// The palette is black, red, green and blue.
static Ref<SharedBuffer> makeGIF(std::initializer_list<Frame> frames)
{
    Vector<uint8_t> data;
    data.append(std::span<const uint8_t> { reinterpret_cast<const uint8_t*>("GIF89a"), 6 });
    append16(data, canvasSize);
    append16(data, canvasSize);
    data.append(0x80 | 0x70 | 1); // A global colour table of four entries.
    data.append(0);
    data.append(0);
    for (auto color : std::initializer_list<std::array<uint8_t, 3>> { { 0, 0, 0 }, { 255, 0, 0 }, { 0, 255, 0 }, { 0, 0, 255 } })
        data.append(std::span<const uint8_t> { color });
    for (auto& frame : frames) {
        data.append(std::span<const uint8_t> { std::array<uint8_t, 3> { 0x21, 0xf9, 4 } });
        data.append(frame.disposalMethod << 2);
        append16(data, 10); // Delay.
        data.append(0);
        data.append(0);
        data.append(0x2c);
        append16(data, frame.x);
        append16(data, frame.y);
        append16(data, frame.width);
        append16(data, frame.height);
        data.append(0);
        appendSolidImageData(data, frame.width * frame.height, frame.colorIndex);
    }
    data.append(0x3b);
    return SharedBuffer::create(WTF::move(data));
}

// The frame's premultiplied BGRA pixels, copied unchanged into an image buffer of the same size and read back.
static RefPtr<PixelBuffer> readPixels(ImageDecoder& decoder, size_t index)
{
    RefPtr image = NativeImage::create(decoder.createFrameImageAtIndex(index));
    if (!image)
        return nullptr;
    auto size = image->size();
    RefPtr buffer = ImageBuffer::create(size, RenderingMode::Unaccelerated, RenderingPurpose::Unspecified, 1, ColorSpace::SRGB(), PixelFormat::BGRA8);
    if (!buffer)
        return nullptr;
    buffer->context().drawNativeImage(*image, FloatRect { { }, size }, FloatRect { { }, size }, { CompositeOperator::Copy, InterpolationQuality::DoNotInterpolate });
    return buffer->getPixelBuffer({ AlphaPremultiplication::Premultiplied, PixelFormat::BGRA8, ColorSpace::SRGB() }, { { }, size });
}

static RefPtr<ImageDecoder> decode(Ref<SharedBuffer>&& data, size_t frameCount)
{
    RefPtr decoder = ImageDecoder::create(data.get(), "image/gif"_s, AlphaOption::Premultiplied, GammaAndColorProfileOption::Applied);
    if (!decoder)
        return nullptr;
    decoder->setData(data.get(), true);
    if (decoder->frameCount() != frameCount)
        return nullptr;
    return decoder;
}

// A pixel as the bytes of a premultiplied BGRA pixel.
using Pixel = std::array<uint8_t, 4>;
constexpr Pixel transparent { 0, 0, 0, 0 };
constexpr Pixel red { 0, 0, 255, 255 };
constexpr Pixel green { 0, 255, 0, 255 };
constexpr Pixel blue { 255, 0, 0, 255 };

static Pixel pixelAt(const PixelBuffer& pixels, unsigned x, unsigned y)
{
    auto bytes = pixels.bytes().subspan((y * canvasSize + x) * 4, 4);
    return { bytes[0], bytes[1], bytes[2], bytes[3] };
}

} // namespace

// A copied backing store must keep the source's frame rect. The animated image
// decoders store each frame's rect on its backing store and later read it back
// off a *previous* frame to composite the next one: the GIF and PNG decoders
// clear the previous frame's rect when its disposal method is
// RestoreToBackground, and the WebP decoder indexes the decoded frame by it.
// Those buffers are copied whenever a frame starts from the previous one. A copy
// that dropped the rect would silently turn a dispose-to-background into a
// no-op. Frame 1 is copied from frame 0 and sets its rect to (4, 2, 3, 2),
// frame 2 is copied from frame 1, and clears that rect.
TEST(ImageBackingStore, CopyPreservesFrameRect)
{
    RefPtr decoder = decode(makeGIF({
        { 0, 0, canvasSize, canvasSize, 1, 1 },
        { 4, 2, 3, 2, 2, 2 },
        { 0, 0, 1, 1, 1, 3 },
    }), 3);
    ASSERT_NE(decoder, nullptr);

    RefPtr pixels = readPixels(*decoder, 2);
    ASSERT_NE(pixels, nullptr);
    EXPECT_EQ(pixels->size(), IntSize(canvasSize, canvasSize));
    EXPECT_EQ(pixelAt(*pixels, 0, 0), blue);
    EXPECT_EQ(pixelAt(*pixels, 1, 0), red);
    EXPECT_EQ(pixelAt(*pixels, 3, 2), red);
    EXPECT_EQ(pixelAt(*pixels, 4, 2), transparent);
    EXPECT_EQ(pixelAt(*pixels, 6, 3), transparent);
    EXPECT_EQ(pixelAt(*pixels, 7, 3), red);
    EXPECT_EQ(pixelAt(*pixels, 4, 4), red);
}

// The default frame rect covers the whole store, and that must survive a copy
// too: frame 0 covers the canvas and disposes to the background, so frame 1
// starts empty, and a copy of frame 0 whose rect was empty would instead
// leave frame 0's pixels in frame 1.
TEST(ImageBackingStore, CopyPreservesDefaultFrameRect)
{
    RefPtr decoder = decode(makeGIF({
        { 0, 0, canvasSize, canvasSize, 2, 1 },
        { 1, 1, 2, 2, 1, 2 },
        { 5, 5, 1, 1, 1, 3 },
    }), 3);
    ASSERT_NE(decoder, nullptr);

    RefPtr first = readPixels(*decoder, 0);
    ASSERT_NE(first, nullptr);
    EXPECT_EQ(pixelAt(*first, 0, 0), red);
    EXPECT_EQ(pixelAt(*first, 7, 7), red);

    // Frame 2 is a copy of frame 1, which has a rect of (1, 1, 2, 2) over a store of 8 by 8.
    RefPtr pixels = readPixels(*decoder, 2);
    ASSERT_NE(pixels, nullptr);
    EXPECT_EQ(pixelAt(*pixels, 0, 0), transparent);
    EXPECT_EQ(pixelAt(*pixels, 1, 1), green);
    EXPECT_EQ(pixelAt(*pixels, 2, 2), green);
    EXPECT_EQ(pixelAt(*pixels, 3, 3), transparent);
    EXPECT_EQ(pixelAt(*pixels, 5, 5), blue);
    EXPECT_EQ(pixelAt(*pixels, 7, 7), transparent);
}

// The copy must be an independent buffer, not a view onto the source's pixels.
TEST(ImageBackingStore, CopyIsIndependent)
{
    RefPtr decoder = decode(makeGIF({
        { 0, 0, canvasSize, canvasSize, 1, 1 },
        { 0, 0, canvasSize, canvasSize, 1, 2 },
    }), 2);
    ASSERT_NE(decoder, nullptr);

    // Frame 1 is filled over a copy of frame 0, which must still be red.
    RefPtr first = readPixels(*decoder, 0);
    RefPtr second = readPixels(*decoder, 1);
    ASSERT_NE(first, nullptr);
    ASSERT_NE(second, nullptr);
    EXPECT_EQ(pixelAt(*first, 0, 0), red);
    EXPECT_EQ(pixelAt(*second, 0, 0), green);
    EXPECT_NE(pixelAt(*first, 0, 0), pixelAt(*second, 0, 0));
}

} // namespace TestWebKitAPI

#endif // !USE(CG)
