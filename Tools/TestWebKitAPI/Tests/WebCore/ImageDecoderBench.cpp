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

#include "Helpers/Test.h"
#include <WebCore/GraphicsContext.h>
#include <WebCore/ImageBuffer.h>
#include <WebCore/ImageDecoder.h>
#include <WebCore/IntPoint.h>
#include <WebCore/IntSize.h>
#include <WebCore/NativeImage.h>
#include <WebCore/PixelBuffer.h>
#include <WebCore/SharedBuffer.h>
#include <algorithm>
#include <atomic>
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <iomanip>
#include <wtf/FileSystem.h>
#include <wtf/MonotonicTime.h>
#include <wtf/StdLibExtras.h>
#include <wtf/Threading.h>
#include <wtf/Vector.h>
#include <wtf/text/StringView.h>

#if PLATFORM(GTK)
extern "C" {
#include <jpeglib.h>
}
#include <png.h>
#include <webp/decode.h>
#include <webp/demux.h>
#include <webp/encode.h>
#include <zlib.h>
#if USE(AVIF)
#include <avif/avif.h>
#endif
#if USE(JPEGXL)
#include <jxl/decode.h>
#include <jxl/encode.h>
#endif
#endif

// Throughput of the image decoders behind ImageDecoder::create (on GTK GIF, BMP, ICO, PNG, JPEG, WebP, AVIF and
// JPEG XL, elsewhere the first three), one TEST per kind of input. Every input
// is generated here. Each image is decoded as a page decodes it: create a decoder, give it the data, ask for the
// frame count and then for every frame's image and metadata. By default each TEST decodes its input once, reads back
// every frame's pixels and checks the checksum of the pixels and metadata. With WEBKIT_RUN_BENCHMARKS=1 in the
// environment it then repeats the decoding (without the read-back) for about a second and prints
// "<Name>: <ms> ms <MB/s> MB/s checksum=<hex>", with the same checksum, where MB/s counts encoded bytes. Nothing
// asserts on time.
//
// On GTK the PNG, JPEG, WebP, AVIF and JPEG XL inputs are made by the libraries' own encoders, and each of those
// inputs has a sibling "<Name>LibraryOnly" TEST that decodes it with the library alone (zlib's inflate for PNG), the
// cost the decoder cannot go below. The expected checksums of those inputs are in a table below. With
// WEBKIT_PRINT_BENCH_CHECKSUMS=1 in the environment a TEST prints "CHECKSUM <Name> 0x<hex>" instead of comparing, and
// with WEBKIT_RUN_BENCHMARKS=1 as well it prints "ITERATIONS <Name> <n>", the count that makes the timing last about a
// second, for the table's second column. The mixed input reads the checkout's LayoutTests and skips if they are absent
// (WEBKIT_LAYOUT_TESTS_DIR names another directory).

// With CG, ImageDecoder::create makes ImageIO's decoders, whose output these checksums don't describe.
#if !USE(CG)

using namespace WebCore;

namespace TestWebKitAPI {

namespace {

class Generator {
public:
    explicit Generator(uint32_t seed)
        : m_state(seed)
    {
    }

    uint32_t next()
    {
        m_state ^= m_state << 13;
        m_state ^= m_state >> 17;
        m_state ^= m_state << 5;
        return m_state;
    }

    unsigned below(unsigned n) { return next() % n; }

private:
    uint32_t m_state;
};

struct Checksum {
    uint64_t value { 1469598103934665603ull };

    void add(uint64_t word)
    {
        value ^= word;
        value *= 1099511628211ull;
    }

    void add(std::span<const uint8_t> bytes)
    {
        add(bytes.size());
        size_t i = 0;
        for (; i + 8 <= bytes.size(); i += 8) {
            uint64_t word = 0;
            for (unsigned j = 0; j < 8; ++j)
                word |= static_cast<uint64_t>(bytes[i + j]) << (8 * j);
            add(word);
        }
        for (; i < bytes.size(); ++i)
            add(bytes[i]);
    }
};

struct EncodedImage {
    Ref<SharedBuffer> data;
    ASCIILiteral mimeType;
};

// The data a page receives for each image: either one buffer, or the growing prefixes of the file as network data
// arrives (the last one is the whole file).
struct Input {
    Vector<EncodedImage> images;
    Vector<Ref<SharedBuffer>> chunkedPrefixes;
    ASCIILiteral chunkedMimeType { "image/gif"_s };
    // Decode every frame again after clearing the frame cache.
    bool decodesTwice { false };
    // Query the decoder from a second thread while the first decodes.
    bool queriesFromSecondThread { false };
    // Set when the input could not be made here (no encoder, no LayoutTests): the TEST skips.
    ASCIILiteral skipReason;
    size_t bytes { 0 };
};

using PaletteColor = std::array<uint8_t, 3>;

static void appendBytes(Vector<uint8_t>& data, std::initializer_list<uint8_t> bytes)
{
    data.appendList(bytes);
}

static void append16(Vector<uint8_t>& data, uint32_t value)
{
    data.append(value & 0xff);
    data.append((value >> 8) & 0xff);
}

static void append32(Vector<uint8_t>& data, uint32_t value)
{
    append16(data, value & 0xffff);
    append16(data, value >> 16);
}

static void put16(Vector<uint8_t>& data, size_t offset, uint32_t value)
{
    data[offset] = value & 0xff;
    data[offset + 1] = (value >> 8) & 0xff;
}

static void put32(Vector<uint8_t>& data, size_t offset, uint32_t value)
{
    for (unsigned i = 0; i < 4; ++i)
        data[offset + i] = (value >> (8 * i)) & 0xff;
}

static Vector<PaletteColor> randomPalette(Generator& generator, unsigned size)
{
    Vector<PaletteColor> palette;
    for (unsigned i = 0; i < size; ++i)
        palette.append({ static_cast<uint8_t>(generator.next()), static_cast<uint8_t>(generator.next()), static_cast<uint8_t>(generator.next()) });
    return palette;
}

// GIF

// The LZW code stream of a GIF image: the minimum code size byte, then the codes in data sub-blocks. A clear code
// starts the stream and is sent again whenever the table fills.
static void appendLZW(Vector<uint8_t>& out, std::span<const uint8_t> indices, unsigned minimumCodeSize)
{
    const unsigned clearCode = 1u << minimumCodeSize;
    const unsigned endCode = clearCode + 1;
    constexpr unsigned tableSize = 1 << 14;
    Vector<uint32_t> keys(FillWith { }, tableSize, 0);
    Vector<uint16_t> codes(FillWith { }, tableSize, 0);

    Vector<uint8_t> packed;
    uint32_t bitBuffer = 0;
    unsigned bitCount = 0;
    auto emit = [&](unsigned code, unsigned size) {
        bitBuffer |= code << bitCount;
        bitCount += size;
        while (bitCount >= 8) {
            packed.append(bitBuffer & 0xff);
            bitBuffer >>= 8;
            bitCount -= 8;
        }
    };

    unsigned codeSize = minimumCodeSize + 1;
    unsigned nextCode = clearCode + 2;
    emit(clearCode, codeSize);
    if (!indices.empty()) {
        unsigned prefix = indices[0];
        for (size_t i = 1; i < indices.size(); ++i) {
            uint32_t key = ((prefix << 8) | indices[i]) + 1;
            unsigned slot = (key * 2654435761u) >> 18;
            while (keys[slot] && keys[slot] != key)
                slot = (slot + 1) & (tableSize - 1);
            if (keys[slot] == key) {
                prefix = codes[slot];
                continue;
            }
            emit(prefix, codeSize);
            keys[slot] = key;
            codes[slot] = static_cast<uint16_t>(nextCode++);
            // The decoder defines each code one code later, so it widens the code size one code later too.
            if (nextCode - 1 == (1u << codeSize) && codeSize < 12)
                ++codeSize;
            if (nextCode == 4096) {
                emit(clearCode, codeSize);
                keys.fill(0);
                codeSize = minimumCodeSize + 1;
                nextCode = clearCode + 2;
            }
            prefix = indices[i];
        }
        emit(prefix, codeSize);
        if (nextCode == (1u << codeSize) && codeSize < 12)
            ++codeSize;
    }
    emit(endCode, codeSize);
    if (bitCount)
        packed.append(bitBuffer & 0xff);

    out.append(minimumCodeSize);
    for (size_t offset = 0; offset < packed.size(); offset += 255) {
        size_t length = std::min<size_t>(255, packed.size() - offset);
        out.append(length);
        out.append(packed.subspan(offset, length));
    }
    out.append(0);
}

static unsigned colorTableBits(size_t size)
{
    unsigned bits = 1;
    while ((1u << bits) < size)
        ++bits;
    return bits;
}

static void appendColorTable(Vector<uint8_t>& data, const Vector<PaletteColor>& palette)
{
    for (auto& color : palette)
        appendBytes(data, { color[0], color[1], color[2] });
}

static void appendGIFHeader(Vector<uint8_t>& data, unsigned width, unsigned height, const Vector<PaletteColor>& palette)
{
    appendBytes(data, { 'G', 'I', 'F', '8', '9', 'a' });
    append16(data, width);
    append16(data, height);
    data.append(0x80 | 0x70 | (colorTableBits(palette.size()) - 1));
    data.append(0); // Background colour index.
    data.append(0); // Pixel aspect ratio.
    appendColorTable(data, palette);
}

static void appendLoopExtension(Vector<uint8_t>& data, unsigned loopCount)
{
    appendBytes(data, { 0x21, 0xff, 11, 'N', 'E', 'T', 'S', 'C', 'A', 'P', 'E', '2', '.', '0', 3, 1 });
    append16(data, loopCount);
    data.append(0);
}

struct GIFFrame {
    unsigned x { 0 };
    unsigned y { 0 };
    unsigned width { 0 };
    unsigned height { 0 };
    unsigned disposalMethod { 1 };
    unsigned delay { 0 };
    std::optional<uint8_t> transparentIndex;
    bool interlaced { false };
    Vector<PaletteColor> localPalette;
    // Colour indices, row by row from the top.
    Vector<uint8_t> indices;
};

static void appendGIFFrame(Vector<uint8_t>& data, const GIFFrame& frame, unsigned paletteSize)
{
    appendBytes(data, { 0x21, 0xf9, 4 });
    data.append((frame.disposalMethod << 2) | (frame.transparentIndex ? 1 : 0));
    append16(data, frame.delay);
    data.append(frame.transparentIndex.value_or(0));
    data.append(0);

    data.append(0x2c);
    append16(data, frame.x);
    append16(data, frame.y);
    append16(data, frame.width);
    append16(data, frame.height);
    uint8_t flags = frame.interlaced ? 0x40 : 0;
    if (!frame.localPalette.isEmpty()) {
        flags |= 0x80 | (colorTableBits(frame.localPalette.size()) - 1);
        paletteSize = frame.localPalette.size();
    }
    data.append(flags);
    appendColorTable(data, frame.localPalette);

    std::span<const uint8_t> indices = frame.indices.span();
    Vector<uint8_t> interlacedIndices;
    if (frame.interlaced) {
        static constexpr std::array<std::pair<unsigned, unsigned>, 4> passes { { { 0, 8 }, { 4, 8 }, { 2, 4 }, { 1, 2 } } };
        for (auto [start, step] : passes) {
            for (unsigned row = start; row < frame.height; row += step)
                interlacedIndices.append(frame.indices.subspan(row * frame.width, frame.width));
        }
        indices = interlacedIndices.span();
    }
    appendLZW(data, indices, std::max(2u, colorTableBits(paletteSize)));
}

// Indices that follow a gradient with some noise, so the LZW table holds a mix of short and long strings.
static Vector<uint8_t> gradientIndices(Generator& generator, unsigned width, unsigned height, unsigned paletteSize, unsigned noiseBits)
{
    Vector<uint8_t> indices;
    indices.reserveInitialCapacity(width * height);
    for (unsigned y = 0; y < height; ++y) {
        for (unsigned x = 0; x < width; ++x)
            indices.append(((x >> 3) + (y >> 3) + (generator.next() & ((1u << noiseBits) - 1))) % paletteSize);
    }
    return indices;
}

static Ref<SharedBuffer> makeGIF(unsigned width, unsigned height, const Vector<PaletteColor>& palette, const Vector<GIFFrame>& frames, std::optional<unsigned> loopCount)
{
    Vector<uint8_t> data;
    appendGIFHeader(data, width, height, palette);
    if (loopCount)
        appendLoopExtension(data, *loopCount);
    for (auto& frame : frames)
        appendGIFFrame(data, frame, palette.size());
    data.append(0x3b);
    return SharedBuffer::create(WTF::move(data));
}

static Input singleImage(Ref<SharedBuffer>&& data, ASCIILiteral mimeType)
{
    Input input;
    input.bytes = data->size();
    input.images.append({ WTF::move(data), mimeType });
    return input;
}

static Input largeGIFInput()
{
    Generator generator(0x4c474946);
    auto palette = randomPalette(generator, 256);
    GIFFrame frame;
    frame.width = 2048;
    frame.height = 2048;
    frame.indices = gradientIndices(generator, frame.width, frame.height, 256, 3);
    return singleImage(makeGIF(2048, 2048, palette, { WTF::move(frame) }, std::nullopt), "image/gif"_s);
}

// Sub-rectangle frames over a 512x512 canvas, cycling through the three disposal methods, with transparent pixels
// and a local colour table on every fourth frame.
static Input animatedGIFInput()
{
    Generator generator(0x414e494d);
    auto palette = randomPalette(generator, 256);
    Vector<GIFFrame> frames;
    for (unsigned i = 0; i < 40; ++i) {
        GIFFrame frame;
        if (!i) {
            frame.width = 512;
            frame.height = 512;
        } else {
            frame.width = 64 + generator.below(257);
            frame.height = 64 + generator.below(257);
            frame.x = generator.below(512 - frame.width + 1);
            frame.y = generator.below(512 - frame.height + 1);
            frame.disposalMethod = 1 + i % 3;
            frame.transparentIndex = 0;
        }
        frame.delay = 5 + generator.below(8);
        if (!(i % 4) && i)
            frame.localPalette = randomPalette(generator, 256);
        frame.indices = gradientIndices(generator, frame.width, frame.height, 256, 2);
        if (frame.transparentIndex) {
            for (auto& index : frame.indices) {
                if (!(generator.next() & 7))
                    index = *frame.transparentIndex;
            }
        }
        frames.append(WTF::move(frame));
    }
    return singleImage(makeGIF(512, 512, palette, frames, 0), "image/gif"_s);
}

// An interlaced GIF received 64 KB at a time, with frame 0 drawn after each chunk.
static Input interlacedGIFInput()
{
    Generator generator(0x494e544c);
    auto palette = randomPalette(generator, 256);
    GIFFrame frame;
    frame.width = 1024;
    frame.height = 1024;
    frame.interlaced = true;
    frame.indices = gradientIndices(generator, frame.width, frame.height, 256, 3);
    auto file = makeGIF(1024, 1024, palette, { WTF::move(frame) }, std::nullopt);

    Input input;
    input.bytes = file->size();
    constexpr size_t chunkSize = 64 * 1024;
    for (size_t end = chunkSize; end < file->size(); end += chunkSize)
        input.chunkedPrefixes.append(SharedBuffer::create(file->span().first(end)));
    input.chunkedPrefixes.append(WTF::move(file));
    return input;
}

// Small GIFs of assorted sizes and palettes, each a new decoder, as on a page of icons.
static Input manySmallGIFsInput()
{
    Generator generator(0x534d4c47);
    Input input;
    static constexpr std::array<unsigned, 4> paletteSizes { 2, 4, 16, 256 };
    for (unsigned i = 0; i < 2000; ++i) {
        unsigned width = 16 + generator.below(17);
        unsigned height = 16 + generator.below(17);
        auto palette = randomPalette(generator, paletteSizes[i % paletteSizes.size()]);
        GIFFrame frame;
        frame.width = width;
        frame.height = height;
        if (i % 3)
            frame.transparentIndex = 0;
        frame.indices = gradientIndices(generator, width, height, palette.size(), 1);
        auto data = makeGIF(width, height, palette, { WTF::move(frame) }, std::nullopt);
        input.bytes += data->size();
        input.images.append({ WTF::move(data), "image/gif"_s });
    }
    return input;
}

// BMP

static void appendBMPFileHeader(Vector<uint8_t>& data)
{
    appendBytes(data, { 'B', 'M' });
    append32(data, 0); // File size, filled in by finishBMPFile().
    append32(data, 0);
    append32(data, 0); // Pixel data offset, filled in by finishBMPFile().
}

static void finishBMPFile(Vector<uint8_t>& data, size_t pixelDataOffset)
{
    put32(data, 2, data.size());
    put32(data, 10, pixelDataOffset);
}

static void appendInfoHeader(Vector<uint8_t>& data, int32_t width, int32_t height, unsigned bitCount, unsigned compression, unsigned colorsUsed)
{
    append32(data, 40);
    append32(data, width);
    append32(data, height);
    append16(data, 1);
    append16(data, bitCount);
    append32(data, compression);
    append32(data, 0); // Image size.
    append32(data, 2835);
    append32(data, 2835);
    append32(data, colorsUsed);
    append32(data, 0);
}

static void appendBMPPalette(Vector<uint8_t>& data, const Vector<PaletteColor>& palette)
{
    for (auto& color : palette)
        appendBytes(data, { color[2], color[1], color[0], 0 });
}

static uint8_t gradientNoise(Generator& generator, unsigned x, unsigned y, unsigned scale)
{
    return ((x * scale) >> 4) + ((y * scale) >> 5) + (generator.next() & 15);
}

static Input bmp24Input()
{
    Generator generator(0x42323420);
    constexpr unsigned size = 2048;
    Vector<uint8_t> data;
    appendBMPFileHeader(data);
    appendInfoHeader(data, size, size, 24, 0, 0);
    size_t pixelDataOffset = data.size();
    data.reserveCapacity(pixelDataOffset + size * size * 3);
    for (unsigned y = 0; y < size; ++y) {
        for (unsigned x = 0; x < size; ++x)
            appendBytes(data, { gradientNoise(generator, x, y, 1), gradientNoise(generator, y, x, 3), gradientNoise(generator, x + y, y, 2) });
    }
    finishBMPFile(data, pixelDataOffset);
    return singleImage(SharedBuffer::create(WTF::move(data)), "image/bmp"_s);
}

// A top-down 32-bit BITFIELDS BMP with a V5 header, channel masks in R, G, B, A byte order, and partial alpha.
static Input bmp32BitmaskInput()
{
    Generator generator(0x42334d4b);
    constexpr unsigned size = 2048;
    Vector<uint8_t> data;
    appendBMPFileHeader(data);
    append32(data, 124);
    append32(data, size);
    append32(data, -static_cast<int32_t>(size));
    append16(data, 1);
    append16(data, 32);
    append32(data, 3); // BI_BITFIELDS.
    append32(data, size * size * 4);
    append32(data, 2835);
    append32(data, 2835);
    append32(data, 0);
    append32(data, 0);
    append32(data, 0x000000ff);
    append32(data, 0x0000ff00);
    append32(data, 0x00ff0000);
    append32(data, 0xff000000);
    append32(data, 0x73524742); // LCS_sRGB.
    for (unsigned i = 0; i < 12; ++i)
        append32(data, 0); // Endpoints and gamma.
    append32(data, 4); // LCS_GM_IMAGES.
    append32(data, 0);
    append32(data, 0);
    append32(data, 0);
    size_t pixelDataOffset = data.size();
    data.reserveCapacity(pixelDataOffset + size * size * 4);
    for (unsigned y = 0; y < size; ++y) {
        for (unsigned x = 0; x < size; ++x) {
            uint8_t alpha;
            switch (generator.below(4)) {
            case 0:
                alpha = 255;
                break;
            case 1:
                alpha = (x || y) ? 0 : 255;
                break;
            default:
                alpha = gradientNoise(generator, x, y, 1);
                break;
            }
            appendBytes(data, { gradientNoise(generator, x, y, 1), gradientNoise(generator, y, x, 3), gradientNoise(generator, x + y, y, 2), alpha });
        }
    }
    finishBMPFile(data, pixelDataOffset);
    return singleImage(SharedBuffer::create(WTF::move(data)), "image/bmp"_s);
}

// An RLE8 BMP whose rows mix encoded runs, absolute runs and deltas, each row ended by an end-of-line marker.
static Input bmpRLE8Input()
{
    Generator generator(0x524c4538);
    constexpr unsigned size = 2048;
    Vector<uint8_t> data;
    appendBMPFileHeader(data);
    appendInfoHeader(data, size, size, 8, 1, 256);
    appendBMPPalette(data, randomPalette(generator, 256));
    size_t pixelDataOffset = data.size();
    for (unsigned y = 0; y < size; ++y) {
        unsigned x = 0;
        while (x < size) {
            unsigned remaining = size - x;
            unsigned kind = generator.below(16);
            if (kind < 9) {
                unsigned length = std::min(remaining, 1 + generator.below(64));
                appendBytes(data, { static_cast<uint8_t>(length), static_cast<uint8_t>(((x + y) >> 4) + generator.below(4)) });
                x += length;
            } else if (kind < 15 && remaining >= 3) {
                unsigned length = std::min(remaining, 3 + generator.below(60));
                appendBytes(data, { 0, static_cast<uint8_t>(length) });
                for (unsigned i = 0; i < length; ++i)
                    data.append(((x + i + y) >> 4) + generator.below(8));
                if (length & 1)
                    data.append(0);
                x += length;
            } else {
                unsigned length = std::min(remaining, 1 + generator.below(16));
                appendBytes(data, { 0, 2, static_cast<uint8_t>(length), 0 });
                x += length;
            }
        }
        appendBytes(data, { 0, 0 });
    }
    appendBytes(data, { 0, 1 });
    finishBMPFile(data, pixelDataOffset);
    return singleImage(SharedBuffer::create(WTF::move(data)), "image/bmp"_s);
}

// ICO

// A BMP icon entry: the info header with the height of the colour and mask bitmaps together, the palette, the
// colour bitmap and a 1-bit AND mask, both bottom-up.
static Vector<uint8_t> makeIconBMP(Generator& generator, unsigned size, unsigned bitCount)
{
    Vector<uint8_t> data;
    unsigned colors = bitCount <= 8 ? 1u << bitCount : 0;
    appendInfoHeader(data, size, size * 2, bitCount, 0, colors);
    if (colors)
        appendBMPPalette(data, randomPalette(generator, colors));
    unsigned rowBytes = ((size * bitCount + 31) / 32) * 4;
    int center = size / 2;
    for (unsigned y = 0; y < size; ++y) {
        Vector<uint8_t> row;
        for (unsigned x = 0; x < size; ++x) {
            switch (bitCount) {
            case 1:
                if (!(x & 7))
                    row.append(0);
                row.last() |= (((x >> 2) + (y >> 2)) & 1) << (7 - (x & 7));
                break;
            case 4:
                if (!(x & 1))
                    row.append(((x + y) & 15) << 4);
                else
                    row.last() |= generator.below(16);
                break;
            case 8:
                row.append(((x + y) >> 1) + generator.below(4));
                break;
            case 24:
                appendBytes(row, { static_cast<uint8_t>(x * 255 / size), static_cast<uint8_t>(y * 255 / size), static_cast<uint8_t>(generator.next()) });
                break;
            case 32: {
                int dx = static_cast<int>(x) - center;
                int dy = static_cast<int>(y) - center;
                unsigned distance = dx * dx + dy * dy;
                unsigned radius = center * center;
                uint8_t alpha = distance >= radius ? 0 : 255 - distance * 255 / radius;
                appendBytes(row, { static_cast<uint8_t>(x * 255 / size), static_cast<uint8_t>(y * 255 / size), static_cast<uint8_t>(generator.next()), alpha });
                break;
            }
            }
        }
        row.resize(rowBytes);
        data.append(row.span());
    }
    unsigned maskRowBytes = ((size + 31) / 32) * 4;
    for (unsigned y = 0; y < size; ++y) {
        Vector<uint8_t> row(FillWith { }, maskRowBytes, 0);
        for (unsigned x = 0; x < size; ++x) {
            int dx = static_cast<int>(x) - center;
            int dy = static_cast<int>(y) - center;
            if (dx * dx + dy * dy >= center * center)
                row[x / 8] |= 0x80 >> (x % 8);
        }
        data.append(row.span());
    }
    return data;
}

static void appendBigEndian32(Vector<uint8_t>& data, uint32_t value)
{
    appendBytes(data, { static_cast<uint8_t>(value >> 24), static_cast<uint8_t>(value >> 16), static_cast<uint8_t>(value >> 8), static_cast<uint8_t>(value) });
}

static uint32_t pngCRC32(std::span<const uint8_t> data)
{
    uint32_t crc = 0xffffffff;
    for (auto byte : data) {
        crc ^= byte;
        for (int bit = 0; bit < 8; ++bit)
            crc = (crc >> 1) ^ (0xedb88320 & (~(crc & 1) + 1));
    }
    return crc ^ 0xffffffff;
}

static void appendPNGChunk(Vector<uint8_t>& data, const char (&type)[5], std::span<const uint8_t> payload)
{
    appendBigEndian32(data, payload.size());
    Vector<uint8_t> typed { static_cast<uint8_t>(type[0]), static_cast<uint8_t>(type[1]), static_cast<uint8_t>(type[2]), static_cast<uint8_t>(type[3]) };
    typed.append(payload);
    data.append(typed.span());
    appendBigEndian32(data, pngCRC32(typed.span()));
}

// A PNG icon entry: 8-bit RGBA in a zlib stream of stored blocks.
static Vector<uint8_t> makeIconPNG(Generator& generator, unsigned size)
{
    Vector<uint8_t> raw;
    for (unsigned y = 0; y < size; ++y) {
        raw.append(0);
        for (unsigned x = 0; x < size; ++x)
            appendBytes(raw, { static_cast<uint8_t>(x), static_cast<uint8_t>(y), static_cast<uint8_t>(generator.next()), static_cast<uint8_t>(x ^ y) });
    }

    Vector<uint8_t> stream { 0x78, 0x01 };
    for (size_t offset = 0; offset < raw.size(); offset += 65535) {
        size_t length = std::min<size_t>(65535, raw.size() - offset);
        stream.append(offset + length == raw.size() ? 1 : 0);
        appendBytes(stream, { static_cast<uint8_t>(length), static_cast<uint8_t>(length >> 8), static_cast<uint8_t>(~length), static_cast<uint8_t>(~length >> 8) });
        stream.append(raw.subspan(offset, length));
    }
    uint32_t s1 = 1, s2 = 0;
    for (auto byte : raw) {
        s1 = (s1 + byte) % 65521;
        s2 = (s2 + s1) % 65521;
    }
    appendBigEndian32(stream, (s2 << 16) | s1);

    Vector<uint8_t> data { 0x89, 'P', 'N', 'G', '\r', '\n', 0x1a, '\n' };
    Vector<uint8_t> header;
    appendBigEndian32(header, size);
    appendBigEndian32(header, size);
    appendBytes(header, { 8, 6, 0, 0, 0 });
    appendPNGChunk(data, "IHDR", header.span());
    appendPNGChunk(data, "IDAT", stream.span());
    appendPNGChunk(data, "IEND", { });
    return data;
}

// An icon with BMP entries of six sizes at 4, 8 and 32 bits, and a 256x256 PNG entry.
static Input icoMultiSizeInput()
{
    Generator generator(0x49434f4d);
    static constexpr std::array<std::pair<unsigned, unsigned>, 6> bmpEntries { { { 16, 4 }, { 24, 8 }, { 32, 32 }, { 48, 4 }, { 64, 8 }, { 128, 32 } } };
    Vector<std::tuple<unsigned, unsigned, Vector<uint8_t>>> entries;
    for (auto [size, bitCount] : bmpEntries)
        entries.append({ size, bitCount, makeIconBMP(generator, size, bitCount) });
    entries.append({ 256, 32, makeIconPNG(generator, 256) });

    Vector<uint8_t> data;
    append16(data, 0);
    append16(data, 1);
    append16(data, entries.size());
    size_t offset = 6 + 16 * entries.size();
    for (auto& [size, bitCount, bytes] : entries) {
        data.append(size & 0xff);
        data.append(size & 0xff);
        data.append(bitCount == 4 ? 16 : 0);
        data.append(0);
        append16(data, 1);
        append16(data, bitCount);
        append32(data, bytes.size());
        append32(data, offset);
        offset += bytes.size();
    }
    for (auto& entry : entries)
        data.append(std::get<2>(entry).span());
    return singleImage(SharedBuffer::create(WTF::move(data)), "image/x-icon"_s);
}

static void appendImage(Input& input, Vector<uint8_t>&& data, ASCIILiteral mimeType)
{
    input.bytes += data.size();
    input.images.append({ SharedBuffer::create(WTF::move(data)), mimeType });
}

// More BMP

static void padBMPRow(Vector<uint8_t>& data, size_t rowStart)
{
    while ((data.size() - rowStart) & 3)
        data.append(0);
}

// An uncompressed paletted BMP whose indices stay below colorsUsed. A negative height makes it top-down.
static Vector<uint8_t> makePalettedBMP(Generator& generator, unsigned width, int32_t height, unsigned bitCount, unsigned colorsUsed)
{
    Vector<uint8_t> data;
    appendBMPFileHeader(data);
    appendInfoHeader(data, width, height, bitCount, 0, colorsUsed);
    appendBMPPalette(data, randomPalette(generator, colorsUsed));
    size_t pixelDataOffset = data.size();
    unsigned rows = height < 0 ? -height : height;
    for (unsigned y = 0; y < rows; ++y) {
        size_t rowStart = data.size();
        unsigned bits = 0;
        uint8_t byte = 0;
        for (unsigned x = 0; x < width; ++x) {
            unsigned index = ((x >> 4) + (y >> 3) + generator.below(3)) % colorsUsed;
            byte = (byte << bitCount) | index;
            bits += bitCount;
            if (bits == 8) {
                data.append(byte);
                byte = 0;
                bits = 0;
            }
        }
        if (bits)
            data.append(byte << (8 - bits));
        padBMPRow(data, rowStart);
    }
    finishBMPFile(data, pixelDataOffset);
    return data;
}

// A 16-bit BMP: 5-5-5 with the default masks and noise in the unused top bit, or 5-6-5 with BITFIELDS masks after
// the info header.
static Vector<uint8_t> make16BitBMP(Generator& generator, unsigned width, unsigned height, bool rgb565)
{
    Vector<uint8_t> data;
    appendBMPFileHeader(data);
    appendInfoHeader(data, width, height, 16, rgb565 ? 3 : 0, 0);
    if (rgb565) {
        append32(data, 0xf800);
        append32(data, 0x07e0);
        append32(data, 0x001f);
    }
    size_t pixelDataOffset = data.size();
    for (unsigned y = 0; y < height; ++y) {
        size_t rowStart = data.size();
        for (unsigned x = 0; x < width; ++x) {
            unsigned red = gradientNoise(generator, x, y, 1) >> 3;
            unsigned green = gradientNoise(generator, y, x, 3) >> (rgb565 ? 2 : 3);
            unsigned blue = gradientNoise(generator, x + y, y, 2) >> 3;
            unsigned unused = generator.next() & 0x8000;
            append16(data, rgb565 ? ((red << 11) | (green << 5) | blue) : (unused | (red << 10) | (green << 5) | blue));
        }
        padBMPRow(data, rowStart);
    }
    finishBMPFile(data, pixelDataOffset);
    return data;
}

// An RLE4 BMP whose rows mix encoded runs of two alternating indices, absolute runs and deltas, each row ended by an
// end-of-line marker.
static Vector<uint8_t> makeRLE4BMP(Generator& generator, unsigned width, unsigned height)
{
    Vector<uint8_t> data;
    appendBMPFileHeader(data);
    appendInfoHeader(data, width, height, 4, 2, 16);
    appendBMPPalette(data, randomPalette(generator, 16));
    size_t pixelDataOffset = data.size();
    for (unsigned y = 0; y < height; ++y) {
        unsigned x = 0;
        while (x < width) {
            unsigned remaining = width - x;
            unsigned kind = generator.below(16);
            if (kind < 9) {
                unsigned length = std::min(remaining, 1 + generator.below(48));
                uint8_t first = ((x + y) >> 4) & 15;
                uint8_t second = generator.below(16);
                appendBytes(data, { static_cast<uint8_t>(length), static_cast<uint8_t>((first << 4) | second) });
                x += length;
            } else if (kind < 15 && remaining >= 3) {
                unsigned length = std::min(remaining, 3 + generator.below(40));
                appendBytes(data, { 0, static_cast<uint8_t>(length) });
                size_t runStart = data.size();
                for (unsigned i = 0; i < length; ++i) {
                    uint8_t index = (((x + i + y) >> 3) + generator.below(4)) & 15;
                    if (!(i & 1))
                        data.append(index << 4);
                    else
                        data.last() |= index;
                }
                if ((data.size() - runStart) & 1)
                    data.append(0);
                x += length;
            } else {
                unsigned length = std::min(remaining, 1 + generator.below(16));
                appendBytes(data, { 0, 2, static_cast<uint8_t>(length), 0 });
                x += length;
            }
        }
        appendBytes(data, { 0, 0 });
    }
    appendBytes(data, { 0, 1 });
    finishBMPFile(data, pixelDataOffset);
    return data;
}

// An RLE24 BMP (OS/2 2.x compression 4) with encoded BGR runs, absolute runs and deltas, which ends with an
// end-of-bitmap marker an eighth of the rows early.
static Vector<uint8_t> makeRLE24BMP(Generator& generator, unsigned width, unsigned height)
{
    Vector<uint8_t> data;
    appendBMPFileHeader(data);
    appendInfoHeader(data, width, height, 24, 4, 0);
    size_t pixelDataOffset = data.size();
    for (unsigned y = 0; y < height - height / 8; ++y) {
        unsigned x = 0;
        while (x < width) {
            unsigned remaining = width - x;
            unsigned kind = generator.below(16);
            if (kind < 9) {
                unsigned length = std::min(remaining, 1 + generator.below(64));
                appendBytes(data, { static_cast<uint8_t>(length), gradientNoise(generator, x, y, 1), gradientNoise(generator, y, x, 3), gradientNoise(generator, x + y, y, 2) });
                x += length;
            } else if (kind < 15 && remaining >= 3) {
                unsigned length = std::min(remaining, 3 + generator.below(40));
                appendBytes(data, { 0, static_cast<uint8_t>(length) });
                for (unsigned i = 0; i < length; ++i)
                    appendBytes(data, { gradientNoise(generator, x + i, y, 1), gradientNoise(generator, y, x + i, 3), gradientNoise(generator, x + i + y, y, 2) });
                if (length & 1)
                    data.append(0);
                x += length;
            } else {
                unsigned length = std::min(remaining, 1 + generator.below(16));
                appendBytes(data, { 0, 2, static_cast<uint8_t>(length), 0 });
                x += length;
            }
        }
        appendBytes(data, { 0, 0 });
    }
    appendBytes(data, { 0, 1 });
    finishBMPFile(data, pixelDataOffset);
    return data;
}

// Paletted 1-, 4- and 8-bit BMPs (the 8-bit one top-down, the 4-bit one with a short colour table), 16-bit 5-5-5
// and 5-6-5, RLE4 and RLE24.
static Input bmpOtherDepthsInput()
{
    Generator generator(0x424d4f44);
    Input input;
    appendImage(input, makePalettedBMP(generator, 1023, 700, 1, 2), "image/bmp"_s);
    appendImage(input, makePalettedBMP(generator, 1001, 650, 4, 12), "image/bmp"_s);
    appendImage(input, makePalettedBMP(generator, 777, -600, 8, 256), "image/bmp"_s);
    appendImage(input, make16BitBMP(generator, 900, 600, false), "image/bmp"_s);
    appendImage(input, make16BitBMP(generator, 899, 601, true), "image/bmp"_s);
    appendImage(input, makeRLE4BMP(generator, 1024, 700), "image/bmp"_s);
    appendImage(input, makeRLE24BMP(generator, 800, 600), "image/bmp"_s);
    return input;
}

// ICO and CUR files

struct IconEntry {
    unsigned size { 0 };
    unsigned colorCount { 0 };
    // Planes and bit count in an icon, the hot spot in a cursor.
    unsigned field1 { 0 };
    unsigned field2 { 0 };
    Vector<uint8_t> bytes;
    std::optional<uint32_t> offset;
};

static Vector<uint8_t> makeIconFile(unsigned type, const Vector<IconEntry>& entries)
{
    Vector<uint8_t> data;
    append16(data, 0);
    append16(data, type);
    append16(data, entries.size());
    size_t offset = 6 + 16 * entries.size();
    for (auto& entry : entries) {
        data.append(entry.size & 0xff);
        data.append(entry.size & 0xff);
        data.append(entry.colorCount);
        data.append(0);
        append16(data, entry.field1);
        append16(data, entry.field2);
        append32(data, entry.bytes.size());
        append32(data, entry.offset.value_or(offset));
        offset += entry.bytes.size();
    }
    for (auto& entry : entries)
        data.append(entry.bytes.span());
    return data;
}

// A cursor with BMP entries of five sizes at 1, 4, 8, 24 and 32 bits, each with its own hot spot.
static Input icoCursorInput()
{
    Generator generator(0x43555253);
    static constexpr std::array<std::tuple<unsigned, unsigned, unsigned, unsigned>, 5> cursorEntries { { { 32, 1, 3, 5 }, { 48, 4, 24, 24 }, { 64, 8, 0, 63 }, { 96, 24, 90, 7 }, { 128, 32, 64, 10 } } };
    Vector<IconEntry> entries;
    for (auto [size, bitCount, hotSpotX, hotSpotY] : cursorEntries)
        entries.append({ size, bitCount <= 8 ? (1u << bitCount) & 0xff : 0, hotSpotX, hotSpotY, makeIconBMP(generator, size, bitCount), std::nullopt });
    return singleImage(SharedBuffer::create(makeIconFile(2, entries)), "image/x-icon"_s);
}

// Malformed images

static Vector<uint8_t> prefixOf(const Vector<uint8_t>& data, size_t length)
{
    return Vector<uint8_t>(data.span().first(length));
}

static void appendMalformedGIFs(Input& input, Generator& generator)
{
    constexpr unsigned width = 192;
    constexpr unsigned height = 160;
    auto palette = randomPalette(generator, 16);
    GIFFrame first;
    first.width = width;
    first.height = height;
    first.delay = 4;
    first.indices = gradientIndices(generator, width, height, 16, 2);
    GIFFrame second;
    second.x = 40;
    second.y = 30;
    second.width = 64;
    second.height = 48;
    second.disposalMethod = 2;
    second.delay = 7;
    second.transparentIndex = 0;
    second.indices = gradientIndices(generator, second.width, second.height, 16, 2);

    Vector<uint8_t> gif;
    appendGIFHeader(gif, width, height, palette);
    size_t framesStart = gif.size();
    appendGIFFrame(gif, first, 16);
    size_t secondFrameStart = gif.size();
    appendGIFFrame(gif, second, 16);
    gif.append(0x3b);
    // The first frame's image descriptor follows its 8-byte graphic control extension.
    size_t descriptor = framesStart + 8;

    // Truncated twice in the colour table, in a graphic control extension, and in each frame's image data.
    appendImage(input, prefixOf(gif, 14), "image/gif"_s);
    appendImage(input, prefixOf(gif, 40), "image/gif"_s);
    appendImage(input, prefixOf(gif, framesStart + 5), "image/gif"_s);
    appendImage(input, prefixOf(gif, (framesStart + secondFrameStart) / 2), "image/gif"_s);
    appendImage(input, prefixOf(gif, gif.size() - 20), "image/gif"_s);

    // A GIF87a file, whose first frame sets the screen size.
    Vector<uint8_t> version87;
    appendGIFHeader(version87, width, height, palette);
    version87[4] = '7';
    appendGIFFrame(version87, second, 16);
    version87.append(0x3b);
    appendImage(input, WTF::move(version87), "image/gif"_s);

    // A zero-sized screen and first frame.
    auto zeroSize = gif;
    put32(zeroSize, 6, 0);
    put32(zeroSize, descriptor + 5, 0);
    appendImage(input, WTF::move(zeroSize), "image/gif"_s);

    // A minimum LZW code size of 12.
    auto badCodeSize = gif;
    badCodeSize[descriptor + 10] = 12;
    appendImage(input, WTF::move(badCodeSize), "image/gif"_s);

    // An unknown NETSCAPE2.0 sub-block.
    Vector<uint8_t> badLoop;
    appendGIFHeader(badLoop, width, height, palette);
    appendBytes(badLoop, { 0x21, 0xff, 11, 'N', 'E', 'T', 'S', 'C', 'A', 'P', 'E', '2', '.', '0', 3, 3, 0, 0, 0 });
    appendGIFFrame(badLoop, first, 16);
    badLoop.append(0x3b);
    appendImage(input, WTF::move(badLoop), "image/gif"_s);

    // An end-of-information code before the last row.
    GIFFrame shortFrame = first;
    shortFrame.indices.shrink(width * 100);
    Vector<uint8_t> earlyEnd;
    appendGIFHeader(earlyEnd, width, height, palette);
    appendGIFFrame(earlyEnd, shortFrame, 16);
    appendGIFFrame(earlyEnd, second, 16);
    earlyEnd.append(0x3b);
    appendImage(input, WTF::move(earlyEnd), "image/gif"_s);

    // Stray bytes between the frames, where the trailer ends the file.
    Vector<uint8_t> strayBytes;
    appendGIFHeader(strayBytes, width, height, palette);
    appendGIFFrame(strayBytes, first, 16);
    appendBytes(strayBytes, { 'x', 0, 0 });
    appendGIFFrame(strayBytes, second, 16);
    strayBytes.append(0x3b);
    appendImage(input, WTF::move(strayBytes), "image/gif"_s);

    // No colour table at all.
    Vector<uint8_t> noColorTable { 'G', 'I', 'F', '8', '9', 'a' };
    append16(noColorTable, width);
    append16(noColorTable, height);
    appendBytes(noColorTable, { 0, 0, 0 });
    appendGIFFrame(noColorTable, first, 16);
    noColorTable.append(0x3b);
    appendImage(input, WTF::move(noColorTable), "image/gif"_s);

    // A first frame larger than the screen, and a second frame that extends past it.
    GIFFrame outside = second;
    outside.x = width - 20;
    outside.y = height - 10;
    Vector<uint8_t> overflowingFrames;
    appendGIFHeader(overflowingFrames, 64, 64, palette);
    appendGIFFrame(overflowingFrames, first, 16);
    appendGIFFrame(overflowingFrames, outside, 16);
    overflowingFrames.append(0x3b);
    appendImage(input, WTF::move(overflowingFrames), "image/gif"_s);
}

// Uncompressed BMP header fields, as offsets into the file.
enum BMPField : size_t {
    BMPPixelDataOffset = 10,
    BMPHeaderSize = 14,
    BMPWidth = 18,
    BMPHeight = 22,
    BMPBitCount = 28,
    BMPCompression = 30,
    BMPColorsUsed = 46,
};

static Vector<uint8_t> withField32(const Vector<uint8_t>& data, size_t offset, uint32_t value)
{
    auto copy = data;
    put32(copy, offset, value);
    return copy;
}

// A 64-pixel-wide RLE BMP with the given rows of codes, and an end-of-bitmap marker unless the codes end without one.
static Vector<uint8_t> makeRLEBMP(int32_t height, unsigned bitCount, unsigned compression, unsigned colorsUsed, const Vector<uint8_t>& codes)
{
    Vector<uint8_t> data;
    appendBMPFileHeader(data);
    appendInfoHeader(data, 64, height, bitCount, compression, colorsUsed);
    for (unsigned i = 0; i < colorsUsed; ++i)
        appendBytes(data, { static_cast<uint8_t>(i * 16), static_cast<uint8_t>(255 - i * 16), static_cast<uint8_t>(i * 40), 0 });
    size_t pixelDataOffset = data.size();
    data.append(codes.span());
    finishBMPFile(data, pixelDataOffset);
    return data;
}

// Rows of 64 pixels as two encoded runs, the row given by badRow replaced by badCodes.
static Vector<uint8_t> rleRows(unsigned rows, unsigned badRow, std::initializer_list<uint8_t> badCodes, bool endOfBitmap)
{
    Vector<uint8_t> codes;
    for (unsigned y = 0; y < rows; ++y) {
        if (y == badRow)
            codes.appendList(badCodes);
        else
            appendBytes(codes, { 40, static_cast<uint8_t>(y & 3), 24, static_cast<uint8_t>((y + 1) & 3), 0, 0 });
    }
    if (endOfBitmap)
        appendBytes(codes, { 0, 1 });
    return codes;
}

static void appendMalformedBMPs(Input& input, Generator& generator)
{
    auto paletted = makePalettedBMP(generator, 200, 150, 8, 256);
    constexpr size_t colorTable = 14 + 40;

    // Truncated in the info header, the colour table and the pixel data.
    appendImage(input, prefixOf(paletted, BMPHeaderSize + 20), "image/bmp"_s);
    appendImage(input, prefixOf(paletted, colorTable + 500), "image/bmp"_s);
    appendImage(input, prefixOf(paletted, paletted.size() / 2 + 600), "image/bmp"_s);

    // Header values the decoder rejects.
    appendImage(input, withField32(paletted, BMPHeaderSize, 41), "image/bmp"_s);
    appendImage(input, withField32(paletted, BMPCompression, 7), "image/bmp"_s);
    appendImage(input, withField32(paletted, BMPWidth, 0), "image/bmp"_s);
    appendImage(input, withField32(paletted, BMPWidth, 70000), "image/bmp"_s);
    appendImage(input, withField32(paletted, BMPHeight, 0x80000000), "image/bmp"_s);
    auto badBitCount = paletted;
    put16(badBitCount, BMPBitCount, 7);
    appendImage(input, WTF::move(badBitCount), "image/bmp"_s);
    // Pixel data that starts inside the info header, and inside the colour table.
    appendImage(input, withField32(paletted, BMPPixelDataOffset, 30), "image/bmp"_s);
    appendImage(input, withField32(paletted, BMPPixelDataOffset, colorTable + 100), "image/bmp"_s);
    // A colour table shorter than the indices the upper rows use.
    appendImage(input, withField32(paletted, BMPColorsUsed, 16), "image/bmp"_s);
    // BITFIELDS with 1 bit (Huffman 1D) and 24 bits; JPEG compression.
    auto huffman = withField32(paletted, BMPCompression, 3);
    put16(huffman, BMPBitCount, 1);
    appendImage(input, WTF::move(huffman), "image/bmp"_s);
    auto bitfields24 = withField32(paletted, BMPCompression, 3);
    put16(bitfields24, BMPBitCount, 24);
    appendImage(input, WTF::move(bitfields24), "image/bmp"_s);
    auto jpeg = withField32(paletted, BMPCompression, 4);
    put16(jpeg, BMPBitCount, 0);
    appendImage(input, WTF::move(jpeg), "image/bmp"_s);

    // 5-6-5 BITFIELDS with overlapping and non-contiguous masks, and truncated in the masks.
    auto bitfields = make16BitBMP(generator, 64, 32, true);
    constexpr size_t masks = 14 + 40;
    appendImage(input, withField32(bitfields, masks + 4, 0x0fe0), "image/bmp"_s);
    appendImage(input, withField32(bitfields, masks + 8, 0x0015), "image/bmp"_s);
    appendImage(input, prefixOf(bitfields, masks + 6), "image/bmp"_s);

    // RLE8 with an index past the colour table, a delta and an absolute run past the end of a row, more rows than the
    // image has, codes that end early, and a top-down height.
    appendImage(input, makeRLEBMP(32, 8, 1, 16, rleRows(32, 10, { 8, 20, 0, 0 }, true)), "image/bmp"_s);
    appendImage(input, makeRLEBMP(32, 8, 1, 16, rleRows(32, 5, { 60, 1, 0, 2, 8, 0, 0, 0 }, true)), "image/bmp"_s);
    appendImage(input, makeRLEBMP(32, 8, 1, 16, rleRows(32, 5, { 60, 1, 0, 8, 1, 2, 3, 4, 5, 6, 7, 8, 0, 0 }, true)), "image/bmp"_s);
    appendImage(input, makeRLEBMP(32, 8, 1, 16, rleRows(40, 40, { }, false)), "image/bmp"_s);
    appendImage(input, makeRLEBMP(32, 8, 1, 16, rleRows(20, 20, { }, false)), "image/bmp"_s);
    appendImage(input, makeRLEBMP(-32, 8, 1, 16, rleRows(32, 32, { }, true)), "image/bmp"_s);
    // RLE4 with an index past a four-colour table.
    appendImage(input, makeRLEBMP(32, 4, 2, 4, rleRows(32, 12, { 16, 0x37, 0, 0 }, true)), "image/bmp"_s);
}

static void appendMalformedICOs(Input& input, Generator& generator)
{
    auto bmp32 = makeIconBMP(generator, 32, 8);
    auto bmp16 = makeIconBMP(generator, 16, 4);
    auto png = makeIconPNG(generator, 48);
    auto icon = [&] {
        Vector<IconEntry> entries;
        entries.append({ 32, 0, 1, 8, bmp32, std::nullopt });
        entries.append({ 16, 16, 1, 4, bmp16, std::nullopt });
        entries.append({ 48, 0, 1, 32, png, std::nullopt });
        return entries;
    };

    // No entries.
    Vector<uint8_t> empty;
    append16(empty, 0);
    append16(empty, 1);
    append16(empty, 0);
    appendBytes(empty, { 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0 });
    appendImage(input, WTF::move(empty), "image/x-icon"_s);

    // Truncated in the directory, and in the pixel data of an icon's only BMP entry.
    auto whole = makeIconFile(1, icon());
    appendImage(input, prefixOf(whole, 6 + 16 + 8), "image/x-icon"_s);
    Vector<IconEntry> single;
    single.append({ 32, 0, 1, 8, bmp32, std::nullopt });
    appendImage(input, prefixOf(makeIconFile(1, single), 6 + 16 + bmp32.size() / 2), "image/x-icon"_s);

    // An entry inside the directory, and one past the end of the file.
    auto entries = icon();
    entries[1].offset = 10;
    appendImage(input, makeIconFile(1, entries), "image/x-icon"_s);
    entries = icon();
    entries[0].offset = 1 << 20;
    appendImage(input, makeIconFile(1, entries), "image/x-icon"_s);

    // A BMP entry with an unknown info header size, after a good one.
    entries = icon();
    put32(entries[1].bytes, 0, 41);
    appendImage(input, makeIconFile(1, entries), "image/x-icon"_s);

    // A PNG entry whose size differs from the directory's, one truncated in its image data, and one with a bad
    // header CRC.
    entries = icon();
    entries[2].size = 40;
    appendImage(input, makeIconFile(1, entries), "image/x-icon"_s);
    entries = icon();
    entries[2].bytes.shrink(png.size() / 2);
    appendImage(input, makeIconFile(1, entries), "image/x-icon"_s);
    entries = icon();
    entries[2].bytes[8 + 8 + 13] ^= 0xff;
    appendImage(input, makeIconFile(1, entries), "image/x-icon"_s);

    // A cursor truncated in its only entry.
    Vector<IconEntry> cursor;
    cursor.append({ 32, 0, 7, 9, bmp32, std::nullopt });
    appendImage(input, prefixOf(makeIconFile(2, cursor), 6 + 16 + bmp32.size() - 100), "image/x-icon"_s);
}

#if PLATFORM(GTK)

// PNG, JPEG, WebP, AVIF and JPEG XL

// The inputs below are made by the libraries' own encoders (libpng, libjpeg-turbo, libwebp, libavif, libjxl), from
// pixels that follow a gradient with some noise, so they are the same on every run and at any size. Animated PNG and
// WebP files are assembled here from the encoders' still files, since neither library encodes animations through the
// parts of its API that every build has.

static void appendBigEndian16(Vector<uint8_t>& data, uint32_t value)
{
    appendBytes(data, { static_cast<uint8_t>(value >> 8), static_cast<uint8_t>(value) });
}

static void putBigEndian32(Vector<uint8_t>& data, size_t offset, uint32_t value)
{
    for (unsigned i = 0; i < 4; ++i)
        data[offset + i] = (value >> (24 - 8 * i)) & 0xff;
}

static uint32_t readBigEndian32(std::span<const uint8_t> data, size_t offset)
{
    return (static_cast<uint32_t>(data[offset]) << 24) | (static_cast<uint32_t>(data[offset + 1]) << 16) | (static_cast<uint32_t>(data[offset + 2]) << 8) | data[offset + 3];
}

static uint32_t readLittleEndian32(std::span<const uint8_t> data, size_t offset)
{
    return data[offset] | (static_cast<uint32_t>(data[offset + 1]) << 8) | (static_cast<uint32_t>(data[offset + 2]) << 16) | (static_cast<uint32_t>(data[offset + 3]) << 24);
}

static uint32_t fourCC(const char (&name)[5])
{
    return (static_cast<uint32_t>(static_cast<uint8_t>(name[0])) << 24) | (static_cast<uint32_t>(static_cast<uint8_t>(name[1])) << 16) | (static_cast<uint32_t>(static_cast<uint8_t>(name[2])) << 8) | static_cast<uint8_t>(name[3]);
}

static bool hasFourCC(std::span<const uint8_t> data, size_t offset, const char (&name)[5])
{
    return readBigEndian32(data, offset) == fourCC(name);
}

// Interleaved 8-bit samples, a gradient with noise. With alphaLast the last channel is an alpha ramp that crosses
// fully transparent, partly transparent and opaque pixels.
static Vector<uint8_t> noisyPixels(Generator& generator, unsigned width, unsigned height, unsigned channels, unsigned noiseBits, bool alphaLast)
{
    Vector<uint8_t> pixels;
    pixels.reserveInitialCapacity(static_cast<size_t>(width) * height * channels);
    for (unsigned y = 0; y < height; ++y) {
        for (unsigned x = 0; x < width; ++x) {
            for (unsigned c = 0; c < channels; ++c) {
                if (alphaLast && c == channels - 1) {
                    unsigned region = ((x >> 4) + (y >> 4)) % 5;
                    pixels.append(!region ? 0 : region == 1 ? 255 : static_cast<uint8_t>(96 + ((x + y) & 0x7f)));
                    continue;
                }
                pixels.append(static_cast<uint8_t>(((x * (c + 2) + y * (5 - c)) >> 2) + (generator.next() & ((1u << noiseBits) - 1))));
            }
        }
    }
    return pixels;
}

// An RGB matrix/TRC profile with Display P3's primaries (adapted to D50) and a 2.2 gamma, so applying it changes
// the pixels.
static void appendS15Fixed16(Vector<uint8_t>& data, double value)
{
    appendBigEndian32(data, static_cast<uint32_t>(static_cast<int32_t>(std::lround(value * 65536))));
}

static Vector<uint8_t> makeXYZTag(double x, double y, double z)
{
    Vector<uint8_t> tag;
    appendBigEndian32(tag, fourCC("XYZ "));
    appendBigEndian32(tag, 0);
    appendS15Fixed16(tag, x);
    appendS15Fixed16(tag, y);
    appendS15Fixed16(tag, z);
    return tag;
}

static Vector<uint8_t> makeICCProfile()
{
    struct Tag {
        uint32_t signature;
        size_t blockIndex;
    };

    Vector<Vector<uint8_t>> blocks;
    blocks.append(makeXYZTag(0.9642, 1.0, 0.8249));
    blocks.append(makeXYZTag(0.5151, 0.2412, -0.0011));
    blocks.append(makeXYZTag(0.2919, 0.6922, 0.0419));
    blocks.append(makeXYZTag(0.1571, 0.0666, 0.7841));
    Vector<uint8_t> curve;
    appendBigEndian32(curve, fourCC("curv"));
    appendBigEndian32(curve, 0);
    appendBigEndian32(curve, 1);
    appendBigEndian16(curve, 0x0233);
    blocks.append(WTF::move(curve));
    Vector<uint8_t> text;
    appendBigEndian32(text, fourCC("text"));
    appendBigEndian32(text, 0);
    appendBytes(text, { 'n', 'o', 'n', 'e', 0 });
    blocks.append(WTF::move(text));

    Vector<Tag> tags {
        { fourCC("wtpt"), 0 }, { fourCC("rXYZ"), 1 }, { fourCC("gXYZ"), 2 }, { fourCC("bXYZ"), 3 },
        { fourCC("rTRC"), 4 }, { fourCC("gTRC"), 4 }, { fourCC("bTRC"), 4 }, { fourCC("cprt"), 5 }
    };

    size_t offset = 128 + 4 + 12 * tags.size();
    Vector<size_t> blockOffsets;
    for (auto& block : blocks) {
        blockOffsets.append(offset);
        offset += (block.size() + 3) & ~static_cast<size_t>(3);
    }

    Vector<uint8_t> profile(FillWith { }, 128, 0);
    putBigEndian32(profile, 0, offset);
    putBigEndian32(profile, 8, 0x02100000);
    putBigEndian32(profile, 12, fourCC("mntr"));
    putBigEndian32(profile, 16, fourCC("RGB "));
    putBigEndian32(profile, 20, fourCC("XYZ "));
    profile[24] = 0x07; // 2026-01-01.
    profile[25] = 0xea;
    profile[27] = 1;
    profile[29] = 1;
    putBigEndian32(profile, 36, fourCC("acsp"));
    putBigEndian32(profile, 68, 0x0000f6d6);
    putBigEndian32(profile, 72, 0x00010000);
    putBigEndian32(profile, 76, 0x0000d32d);
    appendBigEndian32(profile, tags.size());
    for (auto& tag : tags) {
        appendBigEndian32(profile, tag.signature);
        appendBigEndian32(profile, blockOffsets[tag.blockIndex]);
        appendBigEndian32(profile, blocks[tag.blockIndex].size());
    }
    for (auto& block : blocks) {
        profile.append(block.span());
        while (profile.size() & 3)
            profile.append(0);
    }
    return profile;
}

// libpng

static void pngFailed(png_structp, png_const_charp)
{
    RELEASE_ASSERT_NOT_REACHED();
}

static void pngWarned(png_structp, png_const_charp)
{
}

static void pngAppend(png_structp png, png_bytep bytes, size_t length)
{
    auto* out = static_cast<Vector<uint8_t>*>(png_get_io_ptr(png));
    out->append(unsafeMakeSpan(static_cast<const uint8_t*>(bytes), length));
}

static void pngFlush(png_structp)
{
}

struct PNGOptions {
    unsigned width { 0 };
    unsigned height { 0 };
    int bitDepth { 8 };
    int colorType { PNG_COLOR_TYPE_RGB_ALPHA };
    bool interlaced { false };
    Vector<PaletteColor> palette;
    // One alpha value per palette entry, for a tRNS chunk.
    Vector<uint8_t> paletteAlpha;
    // The gAMA chunk's value, in units of 1/100000.
    std::optional<png_fixed_point> gamma;
    Vector<uint8_t> iccProfile;
    int compressionLevel { 1 };
};

// `rows` holds the image's rows, tightly packed, as libpng takes them for the options' colour type and depth.
static Vector<uint8_t> encodePNG(const PNGOptions& options, Vector<uint8_t>& rows)
{
    Vector<uint8_t> out;
    png_structp png = png_create_write_struct(PNG_LIBPNG_VER_STRING, nullptr, pngFailed, pngWarned);
    RELEASE_ASSERT(png);
    png_infop info = png_create_info_struct(png);
    RELEASE_ASSERT(info);
    png_set_write_fn(png, &out, pngAppend, pngFlush);
    png_set_compression_level(png, options.compressionLevel);
    png_set_filter(png, 0, PNG_ALL_FILTERS);
    png_set_IHDR(png, info, options.width, options.height, options.bitDepth, options.colorType, options.interlaced ? PNG_INTERLACE_ADAM7 : PNG_INTERLACE_NONE, PNG_COMPRESSION_TYPE_DEFAULT, PNG_FILTER_TYPE_DEFAULT);
    if (options.gamma)
        png_set_gAMA_fixed(png, info, *options.gamma);
    if (!options.iccProfile.isEmpty())
        png_set_iCCP(png, info, "ICC", PNG_COMPRESSION_TYPE_BASE, options.iccProfile.span().data(), options.iccProfile.size());
    if (options.colorType == PNG_COLOR_TYPE_PALETTE) {
        Vector<png_color> palette;
        for (auto& color : options.palette)
            palette.append({ color[0], color[1], color[2] });
        png_set_PLTE(png, info, palette.span().data(), palette.size());
        if (!options.paletteAlpha.isEmpty())
            png_set_tRNS(png, info, options.paletteAlpha.span().data(), options.paletteAlpha.size(), nullptr);
    }
    png_write_info(png, info);

    size_t rowBytes = png_get_rowbytes(png, info);
    RELEASE_ASSERT(rows.size() == rowBytes * options.height);
    Vector<png_bytep> rowPointers;
    for (unsigned y = 0; y < options.height; ++y)
        rowPointers.append(rows.mutableSpan().subspan(y * rowBytes, rowBytes).data());
    png_write_image(png, rowPointers.mutableSpan().data());
    png_write_end(png, nullptr);
    png_destroy_write_struct(&png, &info);
    return out;
}

static Vector<uint8_t> encodeRGBAPNG(unsigned width, unsigned height, Vector<uint8_t>& rgba)
{
    PNGOptions options;
    options.width = width;
    options.height = height;
    return encodePNG(options, rgba);
}

// The concatenated payloads of a PNG's IDAT chunks.
static Vector<uint8_t> idatPayload(const Vector<uint8_t>& png)
{
    Vector<uint8_t> payload;
    size_t offset = 8;
    while (offset + 12 <= png.size()) {
        size_t length = readBigEndian32(png.span(), offset);
        if (hasFourCC(png.span(), offset + 4, "IDAT"))
            payload.append(png.subspan(offset + 8, length));
        offset += 12 + length;
    }
    return payload;
}

// 30 frames over a 512x512 canvas: the first is the whole canvas and the default image, the others are sub-rectangles
// that cycle through the disposal methods and both blend operations.
static Vector<uint8_t> makeAPNG(Generator& generator, unsigned frameCount)
{
    constexpr unsigned canvas = 512;
    Vector<uint8_t> data { 0x89, 'P', 'N', 'G', '\r', '\n', 0x1a, '\n' };
    Vector<uint8_t> header;
    appendBigEndian32(header, canvas);
    appendBigEndian32(header, canvas);
    appendBytes(header, { 8, 6, 0, 0, 0 });
    appendPNGChunk(data, "IHDR", header.span());

    Vector<uint8_t> control;
    appendBigEndian32(control, frameCount);
    appendBigEndian32(control, 0);
    appendPNGChunk(data, "acTL", control.span());

    uint32_t sequence = 0;
    for (unsigned i = 0; i < frameCount; ++i) {
        unsigned width = canvas;
        unsigned height = canvas;
        unsigned x = 0;
        unsigned y = 0;
        if (i) {
            width = 48 + generator.below(209);
            height = 48 + generator.below(209);
            x = generator.below(canvas - width + 1);
            y = generator.below(canvas - height + 1);
        }
        auto pixels = noisyPixels(generator, width, height, 4, 3, true);
        auto frame = encodeRGBAPNG(width, height, pixels);
        auto stream = idatPayload(frame);

        Vector<uint8_t> frameControl;
        appendBigEndian32(frameControl, sequence++);
        appendBigEndian32(frameControl, width);
        appendBigEndian32(frameControl, height);
        appendBigEndian32(frameControl, x);
        appendBigEndian32(frameControl, y);
        appendBigEndian16(frameControl, 1 + generator.below(8));
        appendBigEndian16(frameControl, 100);
        appendBytes(frameControl, { static_cast<uint8_t>(i ? i % 3 : 0), static_cast<uint8_t>(i % 2) });
        appendPNGChunk(data, "fcTL", frameControl.span());

        if (!i)
            appendPNGChunk(data, "IDAT", stream.span());
        else {
            Vector<uint8_t> frameData;
            appendBigEndian32(frameData, sequence++);
            frameData.append(stream.span());
            appendPNGChunk(data, "fdAT", frameData.span());
        }
    }
    appendPNGChunk(data, "IEND", { });
    return data;
}

// libjpeg-turbo

static void jpegFailed(j_common_ptr)
{
    RELEASE_ASSERT_NOT_REACHED();
}

struct JPEGOptions {
    unsigned width { 0 };
    unsigned height { 0 };
    unsigned components { 3 };
    J_COLOR_SPACE inputSpace { JCS_RGB };
    J_COLOR_SPACE jpegSpace { JCS_YCbCr };
    int quality { 85 };
    // The luma component's sampling factors, 2x2 for 4:2:0 and 1x1 for 4:4:4. The other components use 1x1.
    int sampling { 2 };
    bool progressive { false };
    // In MCUs, 0 for none.
    unsigned restartInterval { 0 };
    // The EXIF orientation, 0 for no EXIF segment.
    unsigned orientation { 0 };
};

static Vector<uint8_t> encodeJPEG(const JPEGOptions& options, Vector<uint8_t>& pixels)
{
    jpeg_compress_struct compressor;
    jpeg_error_mgr errorManager;
    compressor.err = jpeg_std_error(&errorManager);
    errorManager.error_exit = jpegFailed;
    jpeg_create_compress(&compressor);
    unsigned char* buffer = nullptr;
    unsigned long size = 0;
    jpeg_mem_dest(&compressor, &buffer, &size);
    compressor.image_width = options.width;
    compressor.image_height = options.height;
    compressor.input_components = options.components;
    compressor.in_color_space = options.inputSpace;
    jpeg_set_defaults(&compressor);
    jpeg_set_colorspace(&compressor, options.jpegSpace);
    jpeg_set_quality(&compressor, options.quality, TRUE);
    compressor.dct_method = JDCT_ISLOW;
    if (options.components == 3) {
        compressor.comp_info[0].h_samp_factor = options.sampling;
        compressor.comp_info[0].v_samp_factor = options.sampling;
    }
    if (options.progressive)
        jpeg_simple_progression(&compressor);
    compressor.restart_interval = options.restartInterval;
    jpeg_start_compress(&compressor, TRUE);
    if (options.orientation) {
        // An APP1 segment: "Exif", a little-endian TIFF header and one IFD entry, the orientation tag.
        Vector<uint8_t> exif { 'E', 'x', 'i', 'f', 0, 0, 'I', 'I', 42, 0, 8, 0, 0, 0, 1, 0, 0x12, 0x01, 3, 0, 1, 0, 0, 0 };
        append16(exif, options.orientation);
        appendBytes(exif, { 0, 0, 0, 0, 0, 0 });
        jpeg_write_marker(&compressor, JPEG_APP0 + 1, exif.span().data(), exif.size());
    }
    size_t rowBytes = static_cast<size_t>(options.width) * options.components;
    while (compressor.next_scanline < compressor.image_height) {
        JSAMPROW row = pixels.mutableSpan().subspan(compressor.next_scanline * rowBytes, rowBytes).data();
        jpeg_write_scanlines(&compressor, &row, 1);
    }
    jpeg_finish_compress(&compressor);
    jpeg_destroy_compress(&compressor);
    Vector<uint8_t> out(unsafeMakeSpan(static_cast<const uint8_t*>(buffer), size));
    free(buffer);
    return out;
}

// libwebp

static Vector<uint8_t> encodeWebP(unsigned width, unsigned height, const Vector<uint8_t>& pixels, bool hasAlpha, bool lossless, float quality)
{
    WebPConfig config;
    RELEASE_ASSERT(WebPConfigInit(&config));
    config.lossless = lossless;
    config.quality = quality;
    config.exact = lossless;
    config.thread_level = 0;
    RELEASE_ASSERT(WebPValidateConfig(&config));
    WebPPicture picture;
    RELEASE_ASSERT(WebPPictureInit(&picture));
    picture.width = width;
    picture.height = height;
    picture.use_argb = lossless;
    if (hasAlpha)
        RELEASE_ASSERT(WebPPictureImportRGBA(&picture, pixels.span().data(), width * 4));
    else
        RELEASE_ASSERT(WebPPictureImportRGB(&picture, pixels.span().data(), width * 3));
    WebPMemoryWriter writer;
    WebPMemoryWriterInit(&writer);
    picture.writer = WebPMemoryWrite;
    picture.custom_ptr = &writer;
    RELEASE_ASSERT(WebPEncode(&config, &picture));
    WebPPictureFree(&picture);
    Vector<uint8_t> out(unsafeMakeSpan(static_cast<const uint8_t*>(writer.mem), writer.size));
    WebPMemoryWriterClear(&writer);
    return out;
}

static void appendLittleEndian24(Vector<uint8_t>& data, uint32_t value)
{
    appendBytes(data, { static_cast<uint8_t>(value), static_cast<uint8_t>(value >> 8), static_cast<uint8_t>(value >> 16) });
}

static void appendRIFFChunk(Vector<uint8_t>& data, const char (&type)[5], std::span<const uint8_t> payload)
{
    appendBytes(data, { static_cast<uint8_t>(type[0]), static_cast<uint8_t>(type[1]), static_cast<uint8_t>(type[2]), static_cast<uint8_t>(type[3]) });
    append32(data, payload.size());
    data.append(payload);
    if (payload.size() & 1)
        data.append(0);
}

// The chunks of a still WebP file that carry its image (ALPH, VP8, VP8L), without a VP8X header.
static Vector<uint8_t> webPImageChunks(const Vector<uint8_t>& file)
{
    Vector<uint8_t> chunks;
    size_t offset = 12;
    while (offset + 8 <= file.size()) {
        size_t length = readLittleEndian32(file.span(), offset + 4);
        size_t total = 8 + length + (length & 1);
        if (!hasFourCC(file.span(), offset, "VP8X"))
            chunks.append(file.subspan(offset, std::min(total, file.size() - offset)));
        offset += total;
    }
    return chunks;
}

// An animated WebP of `frameCount` frames over a 256x256 canvas: the first is the whole canvas, the others are
// sub-rectangles at even offsets. Frames alternate lossy, lossless and lossy with alpha, blend and no blend.
static Vector<uint8_t> makeAnimatedWebP(Generator& generator, unsigned frameCount)
{
    constexpr unsigned canvas = 256;
    Vector<uint8_t> body;
    appendBytes(body, { 'W', 'E', 'B', 'P' });
    Vector<uint8_t> extended;
    appendBytes(extended, { 0x12, 0, 0, 0 }); // Animation and alpha.
    appendLittleEndian24(extended, canvas - 1);
    appendLittleEndian24(extended, canvas - 1);
    appendRIFFChunk(body, "VP8X", extended.span());
    Vector<uint8_t> animation;
    append32(animation, 0xffffffff);
    append16(animation, 0);
    appendRIFFChunk(body, "ANIM", animation.span());

    for (unsigned i = 0; i < frameCount; ++i) {
        unsigned width = canvas;
        unsigned height = canvas;
        unsigned x = 0;
        unsigned y = 0;
        if (i) {
            width = 32 + generator.below(193);
            height = 32 + generator.below(193);
            x = generator.below(canvas - width + 1) & ~1u;
            y = generator.below(canvas - height + 1) & ~1u;
        }
        unsigned kind = i % 3;
        auto pixels = noisyPixels(generator, width, height, kind == 2 ? 4 : 3, 3, kind == 2);
        auto frame = encodeWebP(width, height, pixels, kind == 2, kind == 1, 75);

        Vector<uint8_t> payload;
        appendLittleEndian24(payload, x / 2);
        appendLittleEndian24(payload, y / 2);
        appendLittleEndian24(payload, width - 1);
        appendLittleEndian24(payload, height - 1);
        appendLittleEndian24(payload, 20 + generator.below(60));
        payload.append(static_cast<uint8_t>(((i % 4 == 3) ? 2 : 0) | (i % 5 == 4 ? 1 : 0)));
        payload.append(webPImageChunks(frame).span());
        appendRIFFChunk(body, "ANMF", payload.span());
    }

    Vector<uint8_t> data { 'R', 'I', 'F', 'F' };
    append32(data, body.size());
    data.append(body.span());
    return data;
}

#if USE(AVIF)

// libavif. Without an AV1 encoder in the library there is nothing to encode with, and the result is empty.
static std::optional<Vector<uint8_t>> encodeAVIF(unsigned width, unsigned height, Vector<Vector<uint8_t>>& framesRGBA)
{
    bool animated = framesRGBA.size() > 1;
    avifEncoder* encoder = avifEncoderCreate();
    RELEASE_ASSERT(encoder);
    encoder->speed = AVIF_SPEED_FASTEST;
    encoder->quality = 60;
    encoder->qualityAlpha = 60;
    encoder->maxThreads = 1;
    encoder->timescale = 1000;
    for (auto& pixels : framesRGBA) {
        avifImage* image = avifImageCreate(width, height, 8, AVIF_PIXEL_FORMAT_YUV420);
        RELEASE_ASSERT(image);
        avifRGBImage rgb;
        avifRGBImageSetDefaults(&rgb, image);
        rgb.format = AVIF_RGB_FORMAT_RGBA;
        rgb.depth = 8;
        rgb.pixels = pixels.mutableSpan().data();
        rgb.rowBytes = width * 4;
        avifResult result = avifImageRGBToYUV(image, &rgb);
        if (result == AVIF_RESULT_OK)
            result = avifEncoderAddImage(encoder, image, 40, animated ? AVIF_ADD_IMAGE_FLAG_NONE : AVIF_ADD_IMAGE_FLAG_SINGLE);
        avifImageDestroy(image);
        if (result != AVIF_RESULT_OK) {
            avifEncoderDestroy(encoder);
            return std::nullopt;
        }
    }
    avifRWData output = AVIF_DATA_EMPTY;
    avifResult result = avifEncoderFinish(encoder, &output);
    avifEncoderDestroy(encoder);
    if (result != AVIF_RESULT_OK) {
        avifRWDataFree(&output);
        return std::nullopt;
    }
    Vector<uint8_t> out(unsafeMakeSpan(static_cast<const uint8_t*>(output.data), output.size));
    avifRWDataFree(&output);
    return out;
}

#endif // USE(AVIF)

#if USE(JPEGXL)

// libjxl. One frame is a still, more are an animation of 40 ms frames that loops forever.
static Vector<uint8_t> encodeJPEGXL(unsigned width, unsigned height, const Vector<Vector<uint8_t>>& framesRGB, bool lossless)
{
    bool animated = framesRGB.size() > 1;
    JxlEncoder* encoder = JxlEncoderCreate(nullptr);
    RELEASE_ASSERT(encoder);
    JxlBasicInfo info;
    JxlEncoderInitBasicInfo(&info);
    info.xsize = width;
    info.ysize = height;
    info.bits_per_sample = 8;
    info.exponent_bits_per_sample = 0;
    info.num_color_channels = 3;
    info.uses_original_profile = lossless ? JXL_TRUE : JXL_FALSE;
    if (animated) {
        info.have_animation = JXL_TRUE;
        info.animation.tps_numerator = 1000;
        info.animation.tps_denominator = 1;
        info.animation.num_loops = 0;
        info.animation.have_timecodes = JXL_FALSE;
    }
    RELEASE_ASSERT(JxlEncoderSetBasicInfo(encoder, &info) == JXL_ENC_SUCCESS);
    JxlColorEncoding color;
    JxlColorEncodingSetToSRGB(&color, JXL_FALSE);
    RELEASE_ASSERT(JxlEncoderSetColorEncoding(encoder, &color) == JXL_ENC_SUCCESS);
    JxlEncoderFrameSettings* settings = JxlEncoderFrameSettingsCreate(encoder, nullptr);
    RELEASE_ASSERT(settings);
    RELEASE_ASSERT(JxlEncoderFrameSettingsSetOption(settings, JXL_ENC_FRAME_SETTING_EFFORT, 3) == JXL_ENC_SUCCESS);
    if (lossless)
        RELEASE_ASSERT(JxlEncoderSetFrameLossless(settings, JXL_TRUE) == JXL_ENC_SUCCESS);
    else
        RELEASE_ASSERT(JxlEncoderSetFrameDistance(settings, 1.0f) == JXL_ENC_SUCCESS);
    JxlPixelFormat format { 3, JXL_TYPE_UINT8, JXL_LITTLE_ENDIAN, 0 };
    for (auto& pixels : framesRGB) {
        if (animated) {
            JxlFrameHeader header;
            JxlEncoderInitFrameHeader(&header);
            header.duration = 40;
            RELEASE_ASSERT(JxlEncoderSetFrameHeader(settings, &header) == JXL_ENC_SUCCESS);
        }
        RELEASE_ASSERT(JxlEncoderAddImageFrame(settings, &format, pixels.span().data(), pixels.size()) == JXL_ENC_SUCCESS);
    }
    JxlEncoderCloseInput(encoder);

    constexpr size_t step = 64 * 1024;
    Vector<uint8_t> out;
    JxlEncoderStatus status;
    do {
        size_t offset = out.size();
        out.grow(offset + step);
        uint8_t* next = out.mutableSpan().subspan(offset).data();
        size_t available = step;
        status = JxlEncoderProcessOutput(encoder, &next, &available);
        out.shrink(offset + step - available);
    } while (status == JXL_ENC_NEED_MORE_OUTPUT);
    RELEASE_ASSERT(status == JXL_ENC_SUCCESS);
    JxlEncoderDestroy(encoder);
    return out;
}

#endif // USE(JPEGXL)

// The checkout's LayoutTests directory, which is there when the tests run from a checkout.
static std::optional<String> layoutTestsDirectory()
{
    Vector<String> candidates;
    if (auto* value = getenv("WEBKIT_LAYOUT_TESTS_DIR"); value && *value)
        candidates.append(String::fromLatin1(value));
#ifdef WEBKIT_SRC_DIR
    candidates.append(FileSystem::pathByAppendingComponent(StringView::fromLatin1(WEBKIT_SRC_DIR), "LayoutTests"_s));
#endif
    for (auto& candidate : candidates) {
        if (FileSystem::fileExists(candidate))
            return candidate;
    }
    return std::nullopt;
}

static Input unavailableInput(ASCIILiteral reason)
{
    Input input;
    input.skipReason = reason;
    return input;
}

// The data a page receives in 16 slices: the growing prefixes of the file, the last being the whole file.
static Input fedInPiecesInput(const Input& whole)
{
    if (whole.skipReason.characters())
        return whole;
    constexpr size_t slices = 16;
    auto& image = whole.images[0];
    auto file = image.data->span();
    Input input;
    input.bytes = file.size();
    input.chunkedMimeType = image.mimeType;
    for (size_t slice = 1; slice < slices; ++slice)
        input.chunkedPrefixes.append(SharedBuffer::create(file.first(file.size() * slice / slices)));
    input.chunkedPrefixes.append(SharedBuffer::create(file));
    return input;
}

// PNG

static Input largeRGBAPNGInput()
{
    Generator generator(0x504e4741);
    auto pixels = noisyPixels(generator, 1536, 1536, 4, 3, true);
    return singleImage(SharedBuffer::create(encodeRGBAPNG(1536, 1536, pixels)), "image/png"_s);
}

static Vector<uint8_t> makePalettePNG(Generator& generator, unsigned width, unsigned height, unsigned paletteSize, bool withTransparency)
{
    PNGOptions options;
    options.width = width;
    options.height = height;
    options.colorType = PNG_COLOR_TYPE_PALETTE;
    options.palette = randomPalette(generator, paletteSize);
    if (withTransparency) {
        for (unsigned i = 0; i < paletteSize; ++i)
            options.paletteAlpha.append(i % 4 ? static_cast<uint8_t>(i * 5) : 0);
    }
    auto rows = gradientIndices(generator, width, height, paletteSize, 2);
    return encodePNG(options, rows);
}

static Input palettePNGInput()
{
    Generator generator(0x504c5454);
    return singleImage(SharedBuffer::create(makePalettePNG(generator, 1024, 1024, 256, true)), "image/png"_s);
}

static Input adam7PNGInput()
{
    Generator generator(0x4144414d);
    PNGOptions options;
    options.width = 1024;
    options.height = 1024;
    options.interlaced = true;
    auto pixels = noisyPixels(generator, 1024, 1024, 4, 3, true);
    return singleImage(SharedBuffer::create(encodePNG(options, pixels)), "image/png"_s);
}

static Input grey16PNGInput()
{
    Generator generator(0x47523136);
    constexpr unsigned size = 1024;
    PNGOptions options;
    options.width = size;
    options.height = size;
    options.bitDepth = 16;
    options.colorType = PNG_COLOR_TYPE_GRAY;
    Vector<uint8_t> rows;
    for (unsigned y = 0; y < size; ++y) {
        for (unsigned x = 0; x < size; ++x)
            appendBigEndian16(rows, (x * 37 + y * 11) ^ (generator.next() & 0xff));
    }
    return singleImage(SharedBuffer::create(encodePNG(options, rows)), "image/png"_s);
}

static Input iccProfilePNGInput()
{
    Generator generator(0x49434350);
    PNGOptions options;
    options.width = 512;
    options.height = 512;
    options.colorType = PNG_COLOR_TYPE_RGB;
    options.iccProfile = makeICCProfile();
    auto pixels = noisyPixels(generator, 512, 512, 3, 3, false);
    return singleImage(SharedBuffer::create(encodePNG(options, pixels)), "image/png"_s);
}

static Input gammaPNGInput()
{
    Generator generator(0x47414d41);
    PNGOptions options;
    options.width = 1024;
    options.height = 1024;
    options.colorType = PNG_COLOR_TYPE_RGB;
    options.gamma = 45455;
    auto pixels = noisyPixels(generator, 1024, 1024, 3, 3, false);
    return singleImage(SharedBuffer::create(encodePNG(options, pixels)), "image/png"_s);
}

static Input animatedPNGInput()
{
    Generator generator(0x41504e47);
    return singleImage(SharedBuffer::create(makeAPNG(generator, 30)), "image/png"_s);
}

// Small PNGs of assorted sizes and kinds, each a new decoder.
static Input manySmallPNGsInput()
{
    Generator generator(0x534d504e);
    Input input;
    for (unsigned i = 0; i < 400; ++i) {
        unsigned width = 16 + generator.below(33);
        unsigned height = 16 + generator.below(33);
        PNGOptions options;
        options.width = width;
        options.height = height;
        options.compressionLevel = 6;
        Vector<uint8_t> data;
        switch (i % 4) {
        case 0: {
            auto pixels = noisyPixels(generator, width, height, 4, 2, true);
            data = encodePNG(options, pixels);
            break;
        }
        case 1: {
            options.colorType = PNG_COLOR_TYPE_RGB;
            auto pixels = noisyPixels(generator, width, height, 3, 2, false);
            data = encodePNG(options, pixels);
            break;
        }
        case 2:
            data = makePalettePNG(generator, width, height, 16, i % 8 == 2);
            break;
        default: {
            options.colorType = PNG_COLOR_TYPE_GRAY;
            auto pixels = noisyPixels(generator, width, height, 1, 2, false);
            data = encodePNG(options, pixels);
            break;
        }
        }
        appendImage(input, WTF::move(data), "image/png"_s);
    }
    return input;
}

// JPEG

static Input jpegInput(uint32_t seed, const JPEGOptions& options, unsigned noiseBits)
{
    Generator generator(seed);
    auto pixels = noisyPixels(generator, options.width, options.height, options.components, noiseBits, false);
    return singleImage(SharedBuffer::create(encodeJPEG(options, pixels)), "image/jpeg"_s);
}

static JPEGOptions jpegOptions(unsigned width, unsigned height)
{
    JPEGOptions options;
    options.width = width;
    options.height = height;
    return options;
}

static Input baselineJPEG420Input()
{
    return jpegInput(0x4a343230, jpegOptions(1536, 1024), 4);
}

static Input baselineJPEG444Input()
{
    auto options = jpegOptions(1536, 1024);
    options.sampling = 1;
    return jpegInput(0x4a343434, options, 4);
}

static Input progressiveJPEGInput()
{
    auto options = jpegOptions(1536, 1024);
    options.progressive = true;
    return jpegInput(0x4a505247, options, 4);
}

static Input cmykJPEGInput()
{
    auto options = jpegOptions(1024, 768);
    options.components = 4;
    options.inputSpace = JCS_CMYK;
    options.jpegSpace = JCS_CMYK;
    return jpegInput(0x4a434d4b, options, 4);
}

static Input greyJPEGInput()
{
    auto options = jpegOptions(2048, 1536);
    options.components = 1;
    options.inputSpace = JCS_GRAYSCALE;
    options.jpegSpace = JCS_GRAYSCALE;
    return jpegInput(0x4a475259, options, 4);
}

static Input exifOrientedJPEGInput()
{
    auto options = jpegOptions(1024, 768);
    options.orientation = 6;
    return jpegInput(0x4a455846, options, 4);
}

static Input restartMarkerJPEGInput()
{
    auto options = jpegOptions(1536, 1024);
    options.restartInterval = 32;
    return jpegInput(0x4a525354, options, 4);
}

static Vector<uint8_t> makeSmallJPEG(Generator& generator, unsigned width, unsigned height, unsigned kind)
{
    auto options = jpegOptions(width, height);
    if (kind == 1) {
        options.components = 1;
        options.inputSpace = JCS_GRAYSCALE;
        options.jpegSpace = JCS_GRAYSCALE;
    } else if (kind == 2)
        options.sampling = 1;
    auto pixels = noisyPixels(generator, width, height, options.components, 3, false);
    return encodeJPEG(options, pixels);
}

static Input manySmallJPEGsInput()
{
    Generator generator(0x534d4a50);
    Input input;
    for (unsigned i = 0; i < 400; ++i) {
        unsigned width = 16 + generator.below(49);
        unsigned height = 16 + generator.below(49);
        appendImage(input, makeSmallJPEG(generator, width, height, i % 3), "image/jpeg"_s);
    }
    return input;
}

// WebP

static Input webPInput(uint32_t seed, unsigned width, unsigned height, bool hasAlpha, bool lossless)
{
    Generator generator(seed);
    auto pixels = noisyPixels(generator, width, height, hasAlpha ? 4 : 3, 3, hasAlpha);
    return singleImage(SharedBuffer::create(encodeWebP(width, height, pixels, hasAlpha, lossless, 75)), "image/webp"_s);
}

static Input lossyWebPInput()
{
    return webPInput(0x57454250, 1024, 1024, false, false);
}

static Input losslessWebPInput()
{
    return webPInput(0x57454c4c, 768, 768, false, true);
}

static Input lossyAlphaWebPInput()
{
    return webPInput(0x57454150, 1024, 1024, true, false);
}

static Vector<uint8_t> animatedWebPFile()
{
    Generator generator(0x57414e4d);
    return makeAnimatedWebP(generator, 24);
}

static Input animatedWebPInput()
{
    return singleImage(SharedBuffer::create(animatedWebPFile()), "image/webp"_s);
}

static Input manySmallWebPsInput()
{
    Generator generator(0x534d5750);
    Input input;
    for (unsigned i = 0; i < 300; ++i) {
        unsigned width = 16 + generator.below(49);
        unsigned height = 16 + generator.below(49);
        bool hasAlpha = i % 3 == 2;
        auto pixels = noisyPixels(generator, width, height, hasAlpha ? 4 : 3, 3, hasAlpha);
        appendImage(input, encodeWebP(width, height, pixels, hasAlpha, i % 2, 75), "image/webp"_s);
    }
    return input;
}

// AVIF

#if USE(AVIF)

static std::optional<Vector<uint8_t>> layoutTestsFile(ASCIILiteral path)
{
    auto directory = layoutTestsDirectory();
    if (!directory)
        return std::nullopt;
    return FileSystem::readEntireFile(FileSystem::pathByAppendingComponent(*directory, StringView(path)));
}

static Input stillAVIFInput()
{
    Generator generator(0x41564946);
    Vector<Vector<uint8_t>> frames;
    frames.append(noisyPixels(generator, 1024, 1024, 4, 3, true));
    if (auto data = encodeAVIF(1024, 1024, frames))
        return singleImage(SharedBuffer::create(WTF::move(*data)), "image/avif"_s);
    if (auto data = layoutTestsFile("fast/images/resources/green-400x400.avif"_s))
        return singleImage(SharedBuffer::create(WTF::move(*data)), "image/avif"_s);
    return unavailableInput("libavif has no AV1 encoder and LayoutTests is not here"_s);
}

static Vector<uint8_t> animatedAVIFFile(bool& available)
{
    Generator generator(0x41564953);
    Vector<Vector<uint8_t>> frames;
    for (unsigned i = 0; i < 12; ++i)
        frames.append(noisyPixels(generator, 256, 256, 4, 3 + i % 3, true));
    available = true;
    if (auto data = encodeAVIF(256, 256, frames))
        return WTF::move(*data);
    if (auto data = layoutTestsFile("imported/w3c/web-platform-tests/images/animated-avif.avif"_s))
        return WTF::move(*data);
    available = false;
    return { };
}

static Input animatedAVIFInput()
{
    bool available = false;
    auto file = animatedAVIFFile(available);
    if (!available)
        return unavailableInput("libavif has no AV1 encoder and LayoutTests is not here"_s);
    return singleImage(SharedBuffer::create(WTF::move(file)), "image/avif"_s);
}

static Input manySmallAVIFsInput()
{
    Generator generator(0x534d4156);
    Input input;
    for (unsigned i = 0; i < 100; ++i) {
        unsigned width = 16 + generator.below(33);
        unsigned height = 16 + generator.below(33);
        Vector<Vector<uint8_t>> frames;
        frames.append(noisyPixels(generator, width, height, 4, 3, i % 2));
        auto data = encodeAVIF(width, height, frames);
        if (!data)
            return unavailableInput("libavif has no AV1 encoder"_s);
        appendImage(input, WTF::move(*data), "image/avif"_s);
    }
    return input;
}

#endif // USE(AVIF)

// JPEG XL

#if USE(JPEGXL)

static Input stillJPEGXLInput()
{
    Generator generator(0x4a584c53);
    Vector<Vector<uint8_t>> frames;
    frames.append(noisyPixels(generator, 1024, 1024, 3, 3, false));
    return singleImage(SharedBuffer::create(encodeJPEGXL(1024, 1024, frames, false)), "image/jxl"_s);
}

static Input animatedJPEGXLInput()
{
    Generator generator(0x4a584c41);
    Vector<Vector<uint8_t>> frames;
    for (unsigned i = 0; i < 12; ++i)
        frames.append(noisyPixels(generator, 256, 256, 3, 3 + i % 3, false));
    return singleImage(SharedBuffer::create(encodeJPEGXL(256, 256, frames, false)), "image/jxl"_s);
}

static Input manySmallJPEGXLsInput()
{
    Generator generator(0x534d4a58);
    Input input;
    for (unsigned i = 0; i < 100; ++i) {
        unsigned width = 16 + generator.below(33);
        unsigned height = 16 + generator.below(33);
        Vector<Vector<uint8_t>> frames;
        frames.append(noisyPixels(generator, width, height, 3, 3, false));
        appendImage(input, encodeJPEGXL(width, height, frames, i % 2), "image/jxl"_s);
    }
    return input;
}

#endif // USE(JPEGXL)

// The base: a 100-frame GIF decoded twice with the frame cache cleared between, and the same decode with queries
// from a second thread.

static Input gif100FramesInput()
{
    Generator generator(0x31303047);
    auto palette = randomPalette(generator, 256);
    Vector<GIFFrame> frames;
    for (unsigned i = 0; i < 100; ++i) {
        GIFFrame frame;
        if (!i) {
            frame.width = 256;
            frame.height = 256;
        } else {
            frame.width = 32 + generator.below(129);
            frame.height = 32 + generator.below(129);
            frame.x = generator.below(256 - frame.width + 1);
            frame.y = generator.below(256 - frame.height + 1);
            frame.disposalMethod = 1 + i % 3;
            frame.transparentIndex = 0;
        }
        frame.delay = 5 + generator.below(8);
        frame.indices = gradientIndices(generator, frame.width, frame.height, 256, 2);
        frames.append(WTF::move(frame));
    }
    return singleImage(makeGIF(256, 256, palette, frames, 0), "image/gif"_s);
}

static Input gif100FramesTwiceInput()
{
    auto input = gif100FramesInput();
    input.decodesTwice = true;
    return input;
}

static Input frameQueriesFromSecondThreadInput()
{
    auto input = gif100FramesInput();
    input.queriesFromSecondThread = true;
    return input;
}

// The mixed input: the images of the checkout's LayoutTests that the decoders cover, in file name order, as a page
// of them would be decoded.
static Input mixedLayoutTestsInput()
{
    auto directory = layoutTestsDirectory();
    if (!directory)
        return unavailableInput("LayoutTests is not here"_s);

    struct Kind {
        ASCIILiteral extension;
        ASCIILiteral mimeType;
    };
    static constexpr std::array<Kind, 9> kinds { {
        { ".png"_s, "image/png"_s }, { ".jpg"_s, "image/jpeg"_s }, { ".jpeg"_s, "image/jpeg"_s }, { ".webp"_s, "image/webp"_s },
        { ".avif"_s, "image/avif"_s }, { ".jxl"_s, "image/jxl"_s }, { ".gif"_s, "image/gif"_s }, { ".bmp"_s, "image/bmp"_s },
        { ".ico"_s, "image/x-icon"_s }
    } };
    static constexpr std::array<ASCIILiteral, 2> directories { "fast/images/png-suite/samples"_s, "fast/images/resources"_s };
    constexpr size_t maximumFileSize = 2 * 1024 * 1024;
    constexpr size_t maximumTotalSize = 24 * 1024 * 1024;

    Input input;
    for (auto relativePath : directories) {
        auto path = FileSystem::pathByAppendingComponent(*directory, StringView(relativePath));
        auto names = FileSystem::listDirectory(path);
        std::sort(names.begin(), names.end(), [](const String& a, const String& b) {
            return codePointCompareLessThan(a, b);
        });
        for (auto& name : names) {
            if (name.contains("-expected"_s))
                continue;
            ASCIILiteral mimeType;
            for (auto& kind : kinds) {
                if (name.endsWithIgnoringASCIICase(StringView(kind.extension)))
                    mimeType = kind.mimeType;
            }
            if (mimeType.isNull())
                continue;
            auto contents = FileSystem::readEntireFile(FileSystem::pathByAppendingComponent(path, name));
            if (!contents || contents->size() > maximumFileSize || input.bytes + contents->size() > maximumTotalSize)
                continue;
            appendImage(input, WTF::move(*contents), mimeType);
        }
    }
    if (input.images.isEmpty())
        return unavailableInput("LayoutTests has no images here"_s);
    return input;
}

// Malformed PNG, JPEG, WebP, AVIF and JPEG XL files: a valid file, its truncations, and copies with a byte changed at
// the start (where the signature and headers are) and anywhere.
static void appendMalformedVariants(Input& input, const Vector<uint8_t>& valid, ASCIILiteral mimeType, Generator& generator)
{
    appendImage(input, Vector<uint8_t>(valid), mimeType);
    for (unsigned sixteenth = 1; sixteenth < 16; sixteenth += 2)
        appendImage(input, prefixOf(valid, valid.size() * sixteenth / 16), mimeType);
    appendImage(input, prefixOf(valid, valid.size() - 1), mimeType);
    appendImage(input, prefixOf(valid, 12), mimeType);
    appendImage(input, prefixOf(valid, 0), mimeType);
    for (unsigned i = 0; i < 16; ++i) {
        Vector<uint8_t> corrupted(valid);
        size_t offset = i < 8 ? generator.below(static_cast<unsigned>(std::min<size_t>(64, valid.size()))) : generator.below(static_cast<unsigned>(valid.size()));
        corrupted[offset] ^= 1 << generator.below(8);
        appendImage(input, WTF::move(corrupted), mimeType);
    }
}

static void appendMalformedPNGs(Input& input, Generator& generator)
{
    auto pixels = noisyPixels(generator, 24, 24, 4, 3, true);
    auto png = encodeRGBAPNG(24, 24, pixels);
    appendMalformedVariants(input, png, "image/png"_s, generator);

    // A bad checksum on IHDR, on IDAT, a first chunk that is not IHDR, a zero width, a chunk longer than the file,
    // and no IEND.
    size_t idat = 8 + 12 + 13;
    auto badIHDRCRC = png;
    badIHDRCRC[8 + 8 + 13] ^= 0xff;
    appendImage(input, WTF::move(badIHDRCRC), "image/png"_s);
    auto badIDATCRC = png;
    badIDATCRC[png.size() - 12 - 1] ^= 0xff;
    appendImage(input, WTF::move(badIDATCRC), "image/png"_s);
    auto idatFirst = png;
    idatFirst[12] = 'I';
    idatFirst[13] = 'D';
    idatFirst[14] = 'A';
    idatFirst[15] = 'T';
    appendImage(input, WTF::move(idatFirst), "image/png"_s);
    auto zeroWidth = png;
    putBigEndian32(zeroWidth, 16, 0);
    appendImage(input, WTF::move(zeroWidth), "image/png"_s);
    auto longChunk = png;
    putBigEndian32(longChunk, idat, 0x7fffffff);
    appendImage(input, WTF::move(longChunk), "image/png"_s);
    appendImage(input, prefixOf(png, png.size() - 12), "image/png"_s);

    auto apng = makeAPNG(generator, 4);
    appendMalformedVariants(input, apng, "image/png"_s, generator);
}

static void appendMalformedJPEGs(Input& input, Generator& generator)
{
    auto options = jpegOptions(40, 40);
    auto pixels = noisyPixels(generator, 40, 40, 3, 3, false);
    auto baseline = encodeJPEG(options, pixels);
    appendMalformedVariants(input, baseline, "image/jpeg"_s, generator);

    options.progressive = true;
    options.restartInterval = 2;
    auto progressive = encodeJPEG(options, pixels);
    appendMalformedVariants(input, progressive, "image/jpeg"_s, generator);

    // The last two bytes are the end-of-image marker.
    appendImage(input, prefixOf(baseline, baseline.size() - 2), "image/jpeg"_s);
}

static void appendMalformedWebPs(Input& input, Generator& generator)
{
    auto pixels = noisyPixels(generator, 32, 32, 4, 3, true);
    appendMalformedVariants(input, encodeWebP(32, 32, pixels, true, false, 75), "image/webp"_s, generator);
    appendMalformedVariants(input, encodeWebP(32, 32, pixels, true, true, 75), "image/webp"_s, generator);
    appendMalformedVariants(input, makeAnimatedWebP(generator, 4), "image/webp"_s, generator);
}

#if USE(AVIF)

static void appendMalformedAVIFs(Input& input, Generator& generator)
{
    Vector<Vector<uint8_t>> frames;
    frames.append(noisyPixels(generator, 32, 32, 4, 3, true));
    if (auto data = encodeAVIF(32, 32, frames))
        appendMalformedVariants(input, *data, "image/avif"_s, generator);
}

#endif

#if USE(JPEGXL)

static void appendMalformedJPEGXLs(Input& input, Generator& generator)
{
    Vector<Vector<uint8_t>> frames;
    frames.append(noisyPixels(generator, 32, 32, 3, 3, false));
    appendMalformedVariants(input, encodeJPEGXL(32, 32, frames, false), "image/jxl"_s, generator);
    frames.append(noisyPixels(generator, 32, 32, 3, 3, false));
    appendMalformedVariants(input, encodeJPEGXL(32, 32, frames, false), "image/jxl"_s, generator);
}

#endif

static void appendMalformedEncodedImages(Input& input, Generator& generator)
{
    appendMalformedPNGs(input, generator);
    appendMalformedJPEGs(input, generator);
    appendMalformedWebPs(input, generator);
#if USE(AVIF)
    appendMalformedAVIFs(input, generator);
#endif
#if USE(JPEGXL)
    appendMalformedJPEGXLs(input, generator);
#endif
}

#endif // PLATFORM(GTK)

// Truncated and corrupt GIF, BMP, ICO and CUR files that take the decoders' failure paths, and some that each
// decoder tolerates; on GTK also PNG, JPEG, WebP, AVIF and JPEG XL files.
static Input malformedImagesInput()
{
    Generator generator(0x4d414c46);
    Input input;
    appendMalformedGIFs(input, generator);
    appendMalformedBMPs(input, generator);
    appendMalformedICOs(input, generator);
#if PLATFORM(GTK)
    appendMalformedEncodedImages(input, generator);
#endif
    return input;
}

// Decoding

// The frame's premultiplied BGRA pixels, copied unchanged into an image buffer of the same size and read back.
static RefPtr<PixelBuffer> readPixels(const PlatformImagePtr& platformImage)
{
    RefPtr image = NativeImage::create(PlatformImagePtr { platformImage });
    if (!image)
        return nullptr;
    auto size = image->size();
    RefPtr buffer = ImageBuffer::create(size, RenderingMode::Unaccelerated, RenderingPurpose::Unspecified, 1, ColorSpace::SRGB(), PixelFormat::BGRA8);
    if (!buffer)
        return nullptr;
    buffer->context().drawNativeImage(*image, FloatRect { { }, size }, FloatRect { { }, size }, { CompositeOperator::Copy, InterpolationQuality::DoNotInterpolate });
    return buffer->getPixelBuffer({ AlphaPremultiplication::Premultiplied, PixelFormat::BGRA8, ColorSpace::SRGB() }, { { }, size });
}

static void addPixels(Checksum& checksum, const PlatformImagePtr& platformImage)
{
    RefPtr pixels = readPixels(platformImage);
    if (!pixels) {
        checksum.add(0);
        return;
    }
    checksum.add(pixels->size().width());
    checksum.add(pixels->size().height());
    checksum.add(pixels->bytes());
}

// What every pass must agree on, checked after each timed pass.
struct Summary {
    uint64_t frames { 0 };
    uint64_t images { 0 };
    uint64_t completeFrames { 0 };
    uint64_t framesWithAlpha { 0 };

    friend bool operator==(const Summary&, const Summary&) = default;
};

#if PLATFORM(GTK)

// The library alone: each library decoding the same input, as the decoder drives it but without the decoder's own
// work (no frame cache, no premultiplication, no native image), into scratch memory.

static bool isChunk(std::span<const uint8_t> png, size_t offset, const char (&name)[5])
{
    return hasFourCC(png, offset, name);
}

// zlib's inflate of the IDAT stream, and for an animated PNG of each frame's IDAT or fdAT stream.
static void inflatePNGStreams(std::span<const uint8_t> file, Checksum* checksum, Vector<uint8_t>& scratch, Summary& summary)
{
    Vector<uint8_t> stream;
    auto inflateStream = [&] {
        if (stream.isEmpty())
            return;
        z_stream state { };
        RELEASE_ASSERT(inflateInit(&state) == Z_OK);
        state.next_in = stream.mutableSpan().data();
        state.avail_in = stream.size();
        uint64_t total = 0;
        int status;
        do {
            state.next_out = scratch.mutableSpan().data();
            state.avail_out = scratch.size();
            status = inflate(&state, Z_NO_FLUSH);
            RELEASE_ASSERT(status == Z_OK || status == Z_STREAM_END);
            total += scratch.size() - state.avail_out;
        } while (status != Z_STREAM_END);
        if (checksum) {
            checksum->add(total);
            checksum->add(state.adler);
        }
        inflateEnd(&state);
        stream.clear();
        ++summary.frames;
    };

    size_t offset = 8;
    while (offset + 12 <= file.size()) {
        size_t length = readBigEndian32(file, offset);
        auto payload = file.subspan(offset + 8, length);
        if (isChunk(file, offset + 4, "IDAT"))
            stream.append(payload);
        else if (isChunk(file, offset + 4, "fdAT"))
            stream.append(payload.subspan(4));
        else if (isChunk(file, offset + 4, "fcTL") || isChunk(file, offset + 4, "IEND"))
            inflateStream();
        offset += 12 + length;
    }
    inflateStream();
}

static void decodeJPEGAlone(std::span<const uint8_t> data, Checksum* checksum, Summary& summary)
{
    jpeg_decompress_struct decompressor;
    jpeg_error_mgr errorManager;
    decompressor.err = jpeg_std_error(&errorManager);
    errorManager.error_exit = jpegFailed;
    jpeg_create_decompress(&decompressor);
    jpeg_mem_src(&decompressor, data.data(), data.size());
    RELEASE_ASSERT(jpeg_read_header(&decompressor, TRUE) == JPEG_HEADER_OK);
    jpeg_start_decompress(&decompressor);
    Vector<uint8_t> row(FillWith { }, static_cast<size_t>(decompressor.output_width) * decompressor.output_components, 0);
    if (checksum) {
        checksum->add(decompressor.output_width);
        checksum->add(decompressor.output_height);
    }
    while (decompressor.output_scanline < decompressor.output_height) {
        JSAMPROW rowPointer = row.mutableSpan().data();
        jpeg_read_scanlines(&decompressor, &rowPointer, 1);
        if (checksum)
            checksum->add(row.span());
    }
    jpeg_finish_decompress(&decompressor);
    jpeg_destroy_decompress(&decompressor);
    ++summary.frames;
}

static void decodeWebPAlone(std::span<const uint8_t> data, Checksum* checksum, Vector<uint8_t>& scratch, Summary& summary)
{
    WebPBitstreamFeatures features;
    RELEASE_ASSERT(WebPGetFeatures(data.data(), data.size(), &features) == VP8_STATUS_OK);
    size_t frameBytes = static_cast<size_t>(features.width) * features.height * 4;
    if (scratch.size() < frameBytes)
        scratch.grow(frameBytes);
    if (!features.has_animation) {
        RELEASE_ASSERT(WebPDecodeRGBAInto(data.data(), data.size(), scratch.mutableSpan().data(), frameBytes, features.width * 4));
        if (checksum)
            checksum->add(scratch.span().first(frameBytes));
        ++summary.frames;
        return;
    }

    WebPAnimDecoderOptions options;
    RELEASE_ASSERT(WebPAnimDecoderOptionsInit(&options));
    options.color_mode = MODE_RGBA;
    options.use_threads = 0;
    WebPData webPData;
    WebPDataInit(&webPData);
    webPData.bytes = data.data();
    webPData.size = data.size();
    WebPAnimDecoder* decoder = WebPAnimDecoderNew(&webPData, &options);
    RELEASE_ASSERT(decoder);
    while (WebPAnimDecoderHasMoreFrames(decoder)) {
        uint8_t* frame = nullptr;
        int timestamp = 0;
        RELEASE_ASSERT(WebPAnimDecoderGetNext(decoder, &frame, &timestamp));
        if (checksum) {
            checksum->add(timestamp);
            checksum->add(unsafeMakeSpan(static_cast<const uint8_t*>(frame), frameBytes));
        }
        ++summary.frames;
    }
    WebPAnimDecoderDelete(decoder);
}

#if USE(AVIF)

static void decodeAVIFAlone(std::span<const uint8_t> data, Checksum* checksum, Summary& summary)
{
    avifDecoder* decoder = avifDecoderCreate();
    RELEASE_ASSERT(decoder);
    RELEASE_ASSERT(avifDecoderSetIOMemory(decoder, data.data(), data.size()) == AVIF_RESULT_OK);
    RELEASE_ASSERT(avifDecoderParse(decoder) == AVIF_RESULT_OK);
    while (avifDecoderNextImage(decoder) == AVIF_RESULT_OK) {
        avifRGBImage rgb;
        avifRGBImageSetDefaults(&rgb, decoder->image);
        rgb.format = AVIF_RGB_FORMAT_RGBA;
        rgb.depth = 8;
        RELEASE_ASSERT(avifRGBImageAllocatePixels(&rgb) == AVIF_RESULT_OK);
        RELEASE_ASSERT(avifImageYUVToRGB(decoder->image, &rgb) == AVIF_RESULT_OK);
        if (checksum)
            checksum->add(unsafeMakeSpan(static_cast<const uint8_t*>(rgb.pixels), static_cast<size_t>(rgb.rowBytes) * rgb.height));
        avifRGBImageFreePixels(&rgb);
        ++summary.frames;
    }
    avifDecoderDestroy(decoder);
}

#endif // USE(AVIF)

#if USE(JPEGXL)

static void decodeJPEGXLAlone(std::span<const uint8_t> data, Checksum* checksum, Vector<uint8_t>& scratch, Summary& summary)
{
    JxlDecoder* decoder = JxlDecoderCreate(nullptr);
    RELEASE_ASSERT(decoder);
    RELEASE_ASSERT(JxlDecoderSubscribeEvents(decoder, JXL_DEC_BASIC_INFO | JXL_DEC_FULL_IMAGE) == JXL_DEC_SUCCESS);
    RELEASE_ASSERT(JxlDecoderSetInput(decoder, data.data(), data.size()) == JXL_DEC_SUCCESS);
    JxlDecoderCloseInput(decoder);
    JxlPixelFormat format { 4, JXL_TYPE_UINT8, JXL_LITTLE_ENDIAN, 0 };
    size_t outputSize = 0;
    for (;;) {
        auto status = JxlDecoderProcessInput(decoder);
        if (status == JXL_DEC_SUCCESS)
            break;
        if (status == JXL_DEC_BASIC_INFO) {
            JxlBasicInfo info;
            RELEASE_ASSERT(JxlDecoderGetBasicInfo(decoder, &info) == JXL_DEC_SUCCESS);
            if (checksum) {
                checksum->add(info.xsize);
                checksum->add(info.ysize);
            }
        } else if (status == JXL_DEC_NEED_IMAGE_OUT_BUFFER) {
            size_t size = 0;
            RELEASE_ASSERT(JxlDecoderImageOutBufferSize(decoder, &format, &size) == JXL_DEC_SUCCESS);
            if (scratch.size() < size)
                scratch.grow(size);
            outputSize = size;
            RELEASE_ASSERT(JxlDecoderSetImageOutBuffer(decoder, &format, scratch.mutableSpan().data(), size) == JXL_DEC_SUCCESS);
        } else if (status == JXL_DEC_FULL_IMAGE) {
            // The output buffer holds the frame, which the next NEED_IMAGE_OUT_BUFFER event overwrites.
            if (checksum)
                checksum->add(scratch.span().first(outputSize));
            ++summary.frames;
        } else
            RELEASE_ASSERT_NOT_REACHED();
    }
    JxlDecoderDestroy(decoder);
}

#endif // USE(JPEGXL)

static void libraryOnlyPass(const Input& input, Checksum* checksum, Summary& summary)
{
    Vector<uint8_t> scratch(FillWith { }, 64 * 1024, 0);
    for (auto& image : input.images) {
        ++summary.images;
        auto data = image.data->span();
        String mimeType(image.mimeType);
        if (mimeType == "image/png"_s)
            inflatePNGStreams(data, checksum, scratch, summary);
        else if (mimeType == "image/jpeg"_s)
            decodeJPEGAlone(data, checksum, summary);
        else if (mimeType == "image/webp"_s)
            decodeWebPAlone(data, checksum, scratch, summary);
#if USE(AVIF)
        else if (mimeType == "image/avif"_s)
            decodeAVIFAlone(data, checksum, summary);
#endif
#if USE(JPEGXL)
        else if (mimeType == "image/jxl"_s)
            decodeJPEGXLAlone(data, checksum, scratch, summary);
#endif
        else
            RELEASE_ASSERT_NOT_REACHED();
    }
}

#endif // PLATFORM(GTK)


static void addFrame(ImageDecoder& decoder, size_t index, Checksum* checksum, Summary& summary)
{
    auto platformImage = decoder.createFrameImageAtIndex(index);
    bool complete = decoder.frameIsCompleteAtIndex(index);
    bool hasAlpha = decoder.frameHasAlphaAtIndex(index);
    ++summary.frames;
    summary.images += !!platformImage;
    summary.completeFrames += complete;
    summary.framesWithAlpha += hasAlpha;
    if (!checksum)
        return;
    auto size = decoder.frameSizeAtIndex(index);
    checksum->add(index);
    checksum->add(size.width());
    checksum->add(size.height());
    checksum->add(complete);
    checksum->add(hasAlpha);
    checksum->add(std::llround(decoder.frameDurationAtIndex(index).milliseconds()));
    if (platformImage)
        addPixels(*checksum, platformImage);
    else
        checksum->add(3);
}

static void addImageProperties(ImageDecoder& decoder, Checksum* checksum)
{
    if (!checksum)
        return;
    checksum->add(decoder.size().width());
    checksum->add(decoder.size().height());
    checksum->add(static_cast<int64_t>(decoder.repetitionCount()));
    auto hotSpot = decoder.hotSpot();
    checksum->add(hotSpot.has_value());
    if (hotSpot) {
        checksum->add(hotSpot->x());
        checksum->add(hotSpot->y());
    }
}

static void decodeOnePass(const Input& input, Checksum* checksum, Summary& summary)
{
    for (auto& image : input.images) {
        RefPtr decoder = ImageDecoder::create(image.data.get(), String(image.mimeType), AlphaOption::Premultiplied, GammaAndColorProfileOption::Applied);
        if (!decoder) {
            if (checksum)
                checksum->add(4);
            continue;
        }
        std::atomic<bool> stopQueries { false };
        RefPtr<Thread> queryThread;
        if (input.queriesFromSecondThread) {
            queryThread = Thread::create("ImageDecoderBench queries"_s, [decoder = decoder.get(), &stopQueries] {
                size_t index = 0;
                while (!stopQueries.load(std::memory_order_relaxed)) {
                    decoder->frameIsCompleteAtIndex(index % 8);
                    decoder->frameHasAlphaAtIndex(index % 8);
                    decoder->frameSizeAtIndex(index % 8);
                    decoder->isSizeAvailable();
                    ++index;
                }
            });
        }
        decoder->setData(image.data.get(), true);
        size_t frameCount = decoder->frameCount();
        if (checksum)
            checksum->add(frameCount);
        for (size_t index = 0; index < frameCount; ++index)
            addFrame(*decoder, index, checksum, summary);
        if (input.decodesTwice) {
            decoder->clearFrameBufferCache(frameCount);
            for (size_t index = 0; index < frameCount; ++index)
                addFrame(*decoder, index, checksum, summary);
        }
        if (queryThread) {
            stopQueries.store(true, std::memory_order_relaxed);
            queryThread->waitForCompletion();
        }
        addImageProperties(*decoder, checksum);
    }

    if (input.chunkedPrefixes.isEmpty())
        return;
    RefPtr decoder = ImageDecoder::create(input.chunkedPrefixes.first().get(), String(input.chunkedMimeType), AlphaOption::Premultiplied, GammaAndColorProfileOption::Applied);
    if (!decoder) {
        if (checksum)
            checksum->add(4);
        return;
    }
    size_t frameCount = 0;
    for (size_t i = 0; i < input.chunkedPrefixes.size(); ++i) {
        decoder->setData(input.chunkedPrefixes[i].get(), i + 1 == input.chunkedPrefixes.size());
        frameCount = decoder->frameCount();
        if (checksum)
            checksum->add(frameCount);
        if (frameCount)
            addFrame(*decoder, 0, checksum, summary);
    }
    // The rest of an animation, once all the data is there.
    for (size_t index = 1; index < frameCount; ++index)
        addFrame(*decoder, index, checksum, summary);
    addImageProperties(*decoder, checksum);
}

static bool environmentFlag(const char* name)
{
    auto* value = getenv(name);
    return value && *value && StringView::fromLatin1(value) != "0"_s;
}

static bool runsBenchmarks()
{
    return environmentFlag("WEBKIT_RUN_BENCHMARKS");
}

static bool printsChecksums()
{
    return environmentFlag("WEBKIT_PRINT_BENCH_CHECKSUMS");
}

enum class Pass : bool {
    Decoder,
    LibraryOnly
};

static void runPass(Pass pass, const Input& input, Checksum* checksum, Summary& summary)
{
#if PLATFORM(GTK)
    if (pass == Pass::LibraryOnly) {
        libraryOnlyPass(input, checksum, summary);
        return;
    }
#else
    RELEASE_ASSERT(pass == Pass::Decoder);
#endif
    decodeOnePass(input, checksum, summary);
}

// A zero iteration count makes the timing time one pass and repeat for about a second.
static void runBenchmark(ASCIILiteral name, const Input& input, unsigned iterations, uint64_t expectedChecksum, Pass pass = Pass::Decoder)
{
    Checksum checksum;
    Summary summary;
    runPass(pass, input, &checksum, summary);
    if (printsChecksums())
        SAFE_PRINTF("CHECKSUM %s 0x%016llx\n", name, static_cast<unsigned long long>(checksum.value));
    else
        EXPECT_EQ(checksum.value, expectedChecksum) << "checksum=" << std::hex << std::setfill('0') << std::setw(16) << checksum.value;

    if (!runsBenchmarks())
        return;

    if (!iterations) {
        Summary calibrationSummary;
        auto calibrationStart = MonotonicTime::now();
        runPass(pass, input, nullptr, calibrationSummary);
        double once = (MonotonicTime::now() - calibrationStart).seconds();
        iterations = std::max(1u, static_cast<unsigned>(std::ceil(1.0 / std::max(once, 1e-6))));
        if (printsChecksums())
            SAFE_PRINTF("ITERATIONS %s %u\n", name, iterations);
    }

    unsigned mismatches = 0;
    auto start = MonotonicTime::now();
    for (unsigned i = 0; i < iterations; ++i) {
        Summary iterationSummary;
        runPass(pass, input, nullptr, iterationSummary);
        if (iterationSummary != summary)
            ++mismatches;
    }
    double seconds = (MonotonicTime::now() - start).seconds();
    EXPECT_EQ(mismatches, 0u);

    double bytes = static_cast<double>(input.bytes) * iterations;
    SAFE_PRINTF("%s: %.1f ms %.1f MB/s checksum=%016llx\n", name, seconds * 1000, bytes / seconds / 1e6, static_cast<unsigned long long>(checksum.value));
}

#if PLATFORM(GTK)

// The expected checksums of the TESTs whose inputs the libraries encode, and the iteration counts that make each
// last about a second (0 measures one pass and picks the count).
//
// The expected checksums are the decoders' output, printed with WEBKIT_PRINT_BENCH_CHECKSUMS=1
// WEBKIT_RUN_BENCHMARKS=1, each TEST alone, twice with equal checksums. The iteration counts are the ones the timing
// calibration chose. The LibraryOnly TESTs' checksums are their own: they hash the library's output, not the
// decoder's.
struct InputExpectation {
    ASCIILiteral name;
    uint64_t checksum;
    unsigned iterations;
};

static constexpr auto inputExpectations = WTF::toArray<InputExpectation>({
    // Many small files and frame queries.
    { "ManySmallPNGs"_s, 0x08668ef97547ccb8ull, 75 },
    { "ManySmallJPEGs"_s, 0xafa008764b06b824ull, 147 },
    { "ManySmallWebPs"_s, 0x13696c232b7da45eull, 56 },
    { "ManySmallAVIFs"_s, 0xc1d7486440e973bdull, 138 },
    { "ManySmallJPEGXLs"_s, 0xafa94c11e3ff3396ull, 2 },
    { "GIF100FramesTwice"_s, 0x331327b61696f226ull, 40 },
    { "FrameQueriesFromSecondThread"_s, 0xd10e32853a4a3ccbull, 61 },
    // PNG.
    { "LargeRGBAPNG"_s, 0x82c67aa54c234478ull, 15 },
    { "PalettePNGWithTRNS"_s, 0x0f27eccf525f365cull, 55 },
    { "Adam7PNG"_s, 0x2a572b2555dc2364ull, 14 },
    { "Grey16PNG"_s, 0x9876f86e89b78fa7ull, 58 },
    { "ICCProfilePNG"_s, 0x100df2dca4e896f8ull, 70 },
    { "GammaPNG"_s, 0x3b2c40d9d1257127ull, 49 },
    { "AnimatedPNG30Frames"_s, 0x3a3a58dbaeb5e3a3ull, 27 },
    // JPEG.
    { "BaselineJPEG420"_s, 0x2f7d69e0812f329aull, 126 },
    { "BaselineJPEG444"_s, 0x4716ddeda1f226a8ull, 79 },
    { "ProgressiveJPEG"_s, 0x6c74a9a2a7ffd056ull, 60 },
    { "CMYKJPEG"_s, 0x6951a70944be9bf9ull, 84 },
    { "GreyJPEG"_s, 0x5177cfd5521cdb15ull, 70 },
    { "EXIFOrientedJPEG"_s, 0xf44a63256661ef97ull, 257 },
    { "RestartMarkerJPEG"_s, 0xe442232810cef0a3ull, 120 },
    // WebP.
    { "LossyWebP"_s, 0xd0aaa8e7a845543bull, 82 },
    { "LosslessWebP"_s, 0x7ef8e54dd64bc5e6ull, 80 },
    { "LossyAlphaWebP"_s, 0x95411b0151967022ull, 36 },
    { "AnimatedWebP"_s, 0xe640885fb6c9f8dfull, 94 },
    // AVIF.
    { "StillAVIF"_s, 0xa51550586fbd6e12ull, 56 },
    { "AnimatedAVIF"_s, 0x14c3925f7dd0d574ull, 69 },
    // JPEG XL.
    { "StillJPEGXL"_s, 0xb51a02f991b742faull, 17 },
    { "AnimatedJPEGXL"_s, 0x3fff3b2d6a897c1eull, 11 },
    // Fed in 16 slices.
    { "PNGFedInPieces"_s, 0xd654f6f49a100394ull, 15 },
    { "JPEGFedInPieces"_s, 0x841e161bf00c1677ull, 127 },
    { "ProgressiveJPEGFedInPieces"_s, 0xddda16ed946e6152ull, 17 },
    { "WebPFedInPieces"_s, 0xfb4420fd124870e1ull, 100 },
    { "AVIFFedInPieces"_s, 0x95b61fa6b55f7194ull, 56 },
    { "JPEGXLFedInPieces"_s, 0x1dc73d64e1777388ull, 17 },
    // Mixed, and the malformed images of every format.
    { "MixedLayoutTests"_s, 0xd774f00fde9b5c04ull, 1 },
    { "MalformedImages"_s, 0x45417b0854141599ull, 3 },
    // The same inputs decoded by the library alone.
    { "LargeRGBAPNGLibraryOnly"_s, 0xa6ac5e92f768c2d2ull, 34 },
    { "PalettePNGWithTRNSLibraryOnly"_s, 0xac08a4726d3e3a11ull, 405 },
    { "Adam7PNGLibraryOnly"_s, 0xfa24b05be242f042ull, 72 },
    { "Grey16PNGLibraryOnly"_s, 0x80c1c17b6104c658ull, 137 },
    { "ICCProfilePNGLibraryOnly"_s, 0xcf86e7001c3cba37ull, 343 },
    { "GammaPNGLibraryOnly"_s, 0x3afd84cbae0850feull, 86 },
    { "AnimatedPNG30FramesLibraryOnly"_s, 0x492200d426f4fb26ull, 81 },
    { "BaselineJPEG420LibraryOnly"_s, 0xdb4c4bf389e95d8full, 135 },
    { "BaselineJPEG444LibraryOnly"_s, 0x1e42451a9ccbf6edull, 81 },
    { "ProgressiveJPEGLibraryOnly"_s, 0x9e8ad5b2e2200969ull, 62 },
    { "CMYKJPEGLibraryOnly"_s, 0x20b80b2235a031d3ull, 100 },
    { "GreyJPEGLibraryOnly"_s, 0x9408be2dd301b2f7ull, 102 },
    { "EXIFOrientedJPEGLibraryOnly"_s, 0x7dfc114eab345303ull, 257 },
    { "RestartMarkerJPEGLibraryOnly"_s, 0x67b0780a868be906ull, 124 },
    { "LossyWebPLibraryOnly"_s, 0x8b9bd1fb9d65154aull, 120 },
    { "LosslessWebPLibraryOnly"_s, 0x68eac0f4ac16ff9full, 93 },
    { "LossyAlphaWebPLibraryOnly"_s, 0x4a06453e3c52e010ull, 59 },
    { "AnimatedWebPLibraryOnly"_s, 0x595d113fdff06be3ull, 120 },
    { "StillAVIFLibraryOnly"_s, 0xd1c8ff651774c9e9ull, 59 },
    { "AnimatedAVIFLibraryOnly"_s, 0xa566f405c58b1de4ull, 71 },
    { "StillJPEGXLLibraryOnly"_s, 0x9e75473fa76c3263ull, 26 },
    { "AnimatedJPEGXLLibraryOnly"_s, 0x60c1c60f4699fd26ull, 27 },
});

static void runInput(ASCIILiteral name, const Input& input, Pass pass = Pass::Decoder)
{
    if (input.skipReason.characters()) {
        GTEST_SKIP() << name.characters() << ": " << input.skipReason.characters();
        return;
    }
    for (auto& expectation : inputExpectations) {
        if (StringView(expectation.name) == StringView(name)) {
            runBenchmark(name, input, expectation.iterations, expectation.checksum, pass);
            return;
        }
    }
    FAIL() << "no row for " << name.characters() << " in inputExpectations";
}

#endif // PLATFORM(GTK)

} // namespace

TEST(ImageDecoderBench, LargeGIF)
{
    runBenchmark("LargeGIF"_s, largeGIFInput(), 70, 0x2b0c705e118cbc0dull);
}

TEST(ImageDecoderBench, AnimatedGIF)
{
    runBenchmark("AnimatedGIF"_s, animatedGIFInput(), 105, 0x17d9d2b3e93054d5ull);
}

TEST(ImageDecoderBench, InterlacedGIF)
{
    runBenchmark("InterlacedGIF"_s, interlacedGIFInput(), 290, 0x70b1dc0334180699ull);
}

TEST(ImageDecoderBench, BMP24)
{
    runBenchmark("BMP24"_s, bmp24Input(), 115, 0x7990f29d08cfce0cull);
}

TEST(ImageDecoderBench, BMP32Bitmask)
{
    runBenchmark("BMP32Bitmask"_s, bmp32BitmaskInput(), 30, 0xf760a9398fd61d11ull);
}

TEST(ImageDecoderBench, BMPRLE8)
{
    runBenchmark("BMPRLE8"_s, bmpRLE8Input(), 140, 0x2e1955b328d4d2a6ull);
}

TEST(ImageDecoderBench, ICOMultiSize)
{
    runBenchmark("ICOMultiSize"_s, icoMultiSizeInput(), 3400, 0x7b2d6500208dc60dull);
}

TEST(ImageDecoderBench, ManySmallGIFs)
{
    runBenchmark("ManySmallGIFs"_s, manySmallGIFsInput(), 140, 0xe8cfe74447705994ull);
}

TEST(ImageDecoderBench, BMPOtherDepths)
{
    runBenchmark("BMPOtherDepths"_s, bmpOtherDepthsInput(), 140, 0x64f7490929f9d5b1ull);
}

TEST(ImageDecoderBench, ICOCursor)
{
    runBenchmark("ICOCursor"_s, icoCursorInput(), 8000, 0x77b30174482b2080ull);
}

#if PLATFORM(GTK)

// MalformedImages also covers the five encoded formats here, so its checksum is the table's.
TEST(ImageDecoderBench, MalformedImages)
{
    runInput("MalformedImages"_s, malformedImagesInput());
}

// Many small files and frame queries

TEST(ImageDecoderBench, ManySmallPNGs)
{
    runInput("ManySmallPNGs"_s, manySmallPNGsInput());
}

TEST(ImageDecoderBench, ManySmallJPEGs)
{
    runInput("ManySmallJPEGs"_s, manySmallJPEGsInput());
}

TEST(ImageDecoderBench, ManySmallWebPs)
{
    runInput("ManySmallWebPs"_s, manySmallWebPsInput());
}

TEST(ImageDecoderBench, GIF100FramesTwice)
{
    runInput("GIF100FramesTwice"_s, gif100FramesTwiceInput());
}

TEST(ImageDecoderBench, FrameQueriesFromSecondThread)
{
    runInput("FrameQueriesFromSecondThread"_s, frameQueriesFromSecondThreadInput());
}

// PNG

TEST(ImageDecoderBench, LargeRGBAPNG)
{
    runInput("LargeRGBAPNG"_s, largeRGBAPNGInput());
}

TEST(ImageDecoderBench, PalettePNGWithTRNS)
{
    runInput("PalettePNGWithTRNS"_s, palettePNGInput());
}

TEST(ImageDecoderBench, Adam7PNG)
{
    runInput("Adam7PNG"_s, adam7PNGInput());
}

TEST(ImageDecoderBench, Grey16PNG)
{
    runInput("Grey16PNG"_s, grey16PNGInput());
}

TEST(ImageDecoderBench, ICCProfilePNG)
{
    runInput("ICCProfilePNG"_s, iccProfilePNGInput());
}

TEST(ImageDecoderBench, GammaPNG)
{
    runInput("GammaPNG"_s, gammaPNGInput());
}

TEST(ImageDecoderBench, AnimatedPNG30Frames)
{
    runInput("AnimatedPNG30Frames"_s, animatedPNGInput());
}

// JPEG

TEST(ImageDecoderBench, BaselineJPEG420)
{
    runInput("BaselineJPEG420"_s, baselineJPEG420Input());
}

TEST(ImageDecoderBench, BaselineJPEG444)
{
    runInput("BaselineJPEG444"_s, baselineJPEG444Input());
}

TEST(ImageDecoderBench, ProgressiveJPEG)
{
    runInput("ProgressiveJPEG"_s, progressiveJPEGInput());
}

TEST(ImageDecoderBench, CMYKJPEG)
{
    runInput("CMYKJPEG"_s, cmykJPEGInput());
}

TEST(ImageDecoderBench, GreyJPEG)
{
    runInput("GreyJPEG"_s, greyJPEGInput());
}

TEST(ImageDecoderBench, EXIFOrientedJPEG)
{
    runInput("EXIFOrientedJPEG"_s, exifOrientedJPEGInput());
}

TEST(ImageDecoderBench, RestartMarkerJPEG)
{
    runInput("RestartMarkerJPEG"_s, restartMarkerJPEGInput());
}

// WebP

TEST(ImageDecoderBench, LossyWebP)
{
    runInput("LossyWebP"_s, lossyWebPInput());
}

TEST(ImageDecoderBench, LosslessWebP)
{
    runInput("LosslessWebP"_s, losslessWebPInput());
}

TEST(ImageDecoderBench, LossyAlphaWebP)
{
    runInput("LossyAlphaWebP"_s, lossyAlphaWebPInput());
}

TEST(ImageDecoderBench, AnimatedWebP)
{
    runInput("AnimatedWebP"_s, animatedWebPInput());
}

#if USE(AVIF)

// AVIF

TEST(ImageDecoderBench, ManySmallAVIFs)
{
    runInput("ManySmallAVIFs"_s, manySmallAVIFsInput());
}

TEST(ImageDecoderBench, StillAVIF)
{
    runInput("StillAVIF"_s, stillAVIFInput());
}

TEST(ImageDecoderBench, AnimatedAVIF)
{
    runInput("AnimatedAVIF"_s, animatedAVIFInput());
}

#endif // USE(AVIF)

#if USE(JPEGXL)

// JPEG XL

TEST(ImageDecoderBench, ManySmallJPEGXLs)
{
    runInput("ManySmallJPEGXLs"_s, manySmallJPEGXLsInput());
}

TEST(ImageDecoderBench, StillJPEGXL)
{
    runInput("StillJPEGXL"_s, stillJPEGXLInput());
}

TEST(ImageDecoderBench, AnimatedJPEGXL)
{
    runInput("AnimatedJPEGXL"_s, animatedJPEGXLInput());
}

#endif // USE(JPEGXL)

// Fed in 16 slices

TEST(ImageDecoderBench, PNGFedInPieces)
{
    runInput("PNGFedInPieces"_s, fedInPiecesInput(largeRGBAPNGInput()));
}

TEST(ImageDecoderBench, JPEGFedInPieces)
{
    runInput("JPEGFedInPieces"_s, fedInPiecesInput(baselineJPEG420Input()));
}

TEST(ImageDecoderBench, ProgressiveJPEGFedInPieces)
{
    runInput("ProgressiveJPEGFedInPieces"_s, fedInPiecesInput(progressiveJPEGInput()));
}

TEST(ImageDecoderBench, WebPFedInPieces)
{
    runInput("WebPFedInPieces"_s, fedInPiecesInput(animatedWebPInput()));
}

#if USE(AVIF)

TEST(ImageDecoderBench, AVIFFedInPieces)
{
    runInput("AVIFFedInPieces"_s, fedInPiecesInput(stillAVIFInput()));
}

#endif

#if USE(JPEGXL)

TEST(ImageDecoderBench, JPEGXLFedInPieces)
{
    runInput("JPEGXLFedInPieces"_s, fedInPiecesInput(stillJPEGXLInput()));
}

#endif

// Mixed

TEST(ImageDecoderBench, MixedLayoutTests)
{
    runInput("MixedLayoutTests"_s, mixedLayoutTestsInput());
}

// The library alone on the same input

TEST(ImageDecoderBench, LargeRGBAPNGLibraryOnly)
{
    runInput("LargeRGBAPNGLibraryOnly"_s, largeRGBAPNGInput(), Pass::LibraryOnly);
}

TEST(ImageDecoderBench, PalettePNGWithTRNSLibraryOnly)
{
    runInput("PalettePNGWithTRNSLibraryOnly"_s, palettePNGInput(), Pass::LibraryOnly);
}

TEST(ImageDecoderBench, Adam7PNGLibraryOnly)
{
    runInput("Adam7PNGLibraryOnly"_s, adam7PNGInput(), Pass::LibraryOnly);
}

TEST(ImageDecoderBench, Grey16PNGLibraryOnly)
{
    runInput("Grey16PNGLibraryOnly"_s, grey16PNGInput(), Pass::LibraryOnly);
}

TEST(ImageDecoderBench, ICCProfilePNGLibraryOnly)
{
    runInput("ICCProfilePNGLibraryOnly"_s, iccProfilePNGInput(), Pass::LibraryOnly);
}

TEST(ImageDecoderBench, GammaPNGLibraryOnly)
{
    runInput("GammaPNGLibraryOnly"_s, gammaPNGInput(), Pass::LibraryOnly);
}

TEST(ImageDecoderBench, AnimatedPNG30FramesLibraryOnly)
{
    runInput("AnimatedPNG30FramesLibraryOnly"_s, animatedPNGInput(), Pass::LibraryOnly);
}

TEST(ImageDecoderBench, BaselineJPEG420LibraryOnly)
{
    runInput("BaselineJPEG420LibraryOnly"_s, baselineJPEG420Input(), Pass::LibraryOnly);
}

TEST(ImageDecoderBench, BaselineJPEG444LibraryOnly)
{
    runInput("BaselineJPEG444LibraryOnly"_s, baselineJPEG444Input(), Pass::LibraryOnly);
}

TEST(ImageDecoderBench, ProgressiveJPEGLibraryOnly)
{
    runInput("ProgressiveJPEGLibraryOnly"_s, progressiveJPEGInput(), Pass::LibraryOnly);
}

TEST(ImageDecoderBench, CMYKJPEGLibraryOnly)
{
    runInput("CMYKJPEGLibraryOnly"_s, cmykJPEGInput(), Pass::LibraryOnly);
}

TEST(ImageDecoderBench, GreyJPEGLibraryOnly)
{
    runInput("GreyJPEGLibraryOnly"_s, greyJPEGInput(), Pass::LibraryOnly);
}

TEST(ImageDecoderBench, EXIFOrientedJPEGLibraryOnly)
{
    runInput("EXIFOrientedJPEGLibraryOnly"_s, exifOrientedJPEGInput(), Pass::LibraryOnly);
}

TEST(ImageDecoderBench, RestartMarkerJPEGLibraryOnly)
{
    runInput("RestartMarkerJPEGLibraryOnly"_s, restartMarkerJPEGInput(), Pass::LibraryOnly);
}

TEST(ImageDecoderBench, LossyWebPLibraryOnly)
{
    runInput("LossyWebPLibraryOnly"_s, lossyWebPInput(), Pass::LibraryOnly);
}

TEST(ImageDecoderBench, LosslessWebPLibraryOnly)
{
    runInput("LosslessWebPLibraryOnly"_s, losslessWebPInput(), Pass::LibraryOnly);
}

TEST(ImageDecoderBench, LossyAlphaWebPLibraryOnly)
{
    runInput("LossyAlphaWebPLibraryOnly"_s, lossyAlphaWebPInput(), Pass::LibraryOnly);
}

TEST(ImageDecoderBench, AnimatedWebPLibraryOnly)
{
    runInput("AnimatedWebPLibraryOnly"_s, animatedWebPInput(), Pass::LibraryOnly);
}

#if USE(AVIF)

TEST(ImageDecoderBench, StillAVIFLibraryOnly)
{
    runInput("StillAVIFLibraryOnly"_s, stillAVIFInput(), Pass::LibraryOnly);
}

TEST(ImageDecoderBench, AnimatedAVIFLibraryOnly)
{
    runInput("AnimatedAVIFLibraryOnly"_s, animatedAVIFInput(), Pass::LibraryOnly);
}

#endif

#if USE(JPEGXL)

TEST(ImageDecoderBench, StillJPEGXLLibraryOnly)
{
    runInput("StillJPEGXLLibraryOnly"_s, stillJPEGXLInput(), Pass::LibraryOnly);
}

TEST(ImageDecoderBench, AnimatedJPEGXLLibraryOnly)
{
    runInput("AnimatedJPEGXLLibraryOnly"_s, animatedJPEGXLInput(), Pass::LibraryOnly);
}

#endif

#else // PLATFORM(GTK)

TEST(ImageDecoderBench, MalformedImages)
{
    runBenchmark("MalformedImages"_s, malformedImagesInput(), 1600, 0x72bb99adb38e3db2ull);
}

#endif // PLATFORM(GTK)

} // namespace TestWebKitAPI

#endif // !USE(CG)
