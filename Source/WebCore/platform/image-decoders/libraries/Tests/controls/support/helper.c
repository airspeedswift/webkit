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

#include "helper.h"

#include <avif/avif.h>
#include <jxl/encode.h>
#include <stdio.h>
#include <signal.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/resource.h>
#include <sys/wait.h>
#include <unistd.h>
#include <webp/encode.h>
#include <zlib.h>

uint8_t* ctl_guard_end(size_t count)
{
    size_t page = (size_t)sysconf(_SC_PAGESIZE);
    size_t mapped = (count + page - 1) / page * page;
    uint8_t* base = mmap(NULL, mapped + page, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
    if (base == MAP_FAILED)
        abort();
    if (mprotect(base + mapped, page, PROT_NONE))
        abort();
    memset(base, 0, mapped);
    return base + mapped - count;
}

static void noise(uint8_t* pixels, size_t count)
{
    uint32_t state = 12345;
    for (size_t i = 0; i < count; ++i) {
        state = state * 1664525u + 1013904223u;
        pixels[i] = (uint8_t)(state >> 24);
    }
}

size_t ctl_webp(uint32_t width, uint32_t height, uint8_t* output, size_t capacity)
{
    uint8_t* pixels = malloc((size_t)width * height * 4);
    noise(pixels, (size_t)width * height * 4);
    uint8_t* encoded = NULL;
    size_t size = WebPEncodeLosslessRGBA(pixels, width, height, width * 4, &encoded);
    free(pixels);
    if (!size || size > capacity) {
        WebPFree(encoded);
        return 0;
    }
    memcpy(output, encoded, size);
    WebPFree(encoded);
    return size;
}

size_t ctl_jxl(uint32_t width, uint32_t height, uint8_t* output, size_t capacity)
{
    uint8_t* pixels = malloc((size_t)width * height * 3);
    noise(pixels, (size_t)width * height * 3);
    JxlEncoder* encoder = JxlEncoderCreate(NULL);
    JxlBasicInfo info;
    JxlEncoderInitBasicInfo(&info);
    info.xsize = width;
    info.ysize = height;
    info.bits_per_sample = 8;
    info.uses_original_profile = JXL_TRUE;
    JxlColorEncoding color;
    JxlColorEncodingSetToSRGB(&color, JXL_FALSE);
    JxlPixelFormat format = { 3, JXL_TYPE_UINT8, JXL_NATIVE_ENDIAN, 0 };
    size_t size = 0;
    if (JxlEncoderSetBasicInfo(encoder, &info) == JXL_ENC_SUCCESS && JxlEncoderSetColorEncoding(encoder, &color) == JXL_ENC_SUCCESS) {
        JxlEncoderFrameSettings* settings = JxlEncoderFrameSettingsCreate(encoder, NULL);
        JxlEncoderSetFrameLossless(settings, JXL_TRUE);
        if (JxlEncoderAddImageFrame(settings, &format, pixels, (size_t)width * height * 3) == JXL_ENC_SUCCESS) {
            JxlEncoderCloseInput(encoder);
            JxlEncoderStatus status;
            do {
                uint8_t* next = output + size;
                size_t available = capacity - size;
                status = JxlEncoderProcessOutput(encoder, &next, &available);
                size = (size_t)(next - output);
                if (status == JXL_ENC_NEED_MORE_OUTPUT) {
                    size = 0;
                    break;
                }
            } while (status != JXL_ENC_SUCCESS && status != JXL_ENC_ERROR);
            if (status != JXL_ENC_SUCCESS)
                size = 0;
        }
    }
    JxlEncoderDestroy(encoder);
    free(pixels);
    return size;
}

// A `frames`-image AV1 sequence of `width` x `height` noise through libavif's own encoder. Every image but the last is forced to
// be a keyframe (so each decodes on its own), and the last is not: the sample table then lists its sync samples (libavif writes no
// sync sample box when every sample is one, and its reader then takes only the first as a keyframe).
size_t ctl_avif_sequence(uint32_t width, uint32_t height, uint32_t frames, uint8_t* output, size_t capacity)
{
    size_t size = 0;
    avifEncoder* encoder = avifEncoderCreate();
    if (!encoder)
        return 0;
    encoder->speed = AVIF_SPEED_FASTEST;
    encoder->timescale = 1;
    encoder->quality = 60;
    avifRWData raw = AVIF_DATA_EMPTY;
    avifResult result = AVIF_RESULT_OK;
    for (uint32_t frame = 0; frame < frames && result == AVIF_RESULT_OK; ++frame) {
        avifImage* image = avifImageCreate(width, height, 8, AVIF_PIXEL_FORMAT_YUV420);
        if (!image || avifImageAllocatePlanes(image, AVIF_PLANES_YUV) != AVIF_RESULT_OK) {
            avifImageDestroy(image);
            result = AVIF_RESULT_OUT_OF_MEMORY;
            break;
        }
        for (int plane = 0; plane < 3; ++plane) {
            uint32_t planeWidth = plane ? (width + 1) / 2 : width;
            uint32_t planeHeight = plane ? (height + 1) / 2 : height;
            uint32_t state = 12345 + (frame + 1 < frames ? frame : frame - 1) * 7919 + plane;
            for (uint32_t y = 0; y < planeHeight; ++y) {
                uint8_t* row = image->yuvPlanes[plane] + (size_t)y * image->yuvRowBytes[plane];
                for (uint32_t x = 0; x < planeWidth; ++x) {
                    state = state * 1664525u + 1013904223u;
                    row[x] = (uint8_t)(state >> 24);
                }
            }
        }
        result = avifEncoderAddImage(encoder, image, 1, frame + 1 < frames ? AVIF_ADD_IMAGE_FLAG_FORCE_KEYFRAME : AVIF_ADD_IMAGE_FLAG_NONE);
        avifImageDestroy(image);
    }
    if (result == AVIF_RESULT_OK)
        result = avifEncoderFinish(encoder, &raw);
    if (result == AVIF_RESULT_OK && raw.size <= capacity) {
        memcpy(output, raw.data, raw.size);
        size = raw.size;
    }
    avifRWDataFree(&raw);
    avifEncoderDestroy(encoder);
    return size;
}

size_t ctl_deflate(const uint8_t* input, size_t count, uint8_t* output, size_t capacity)
{
    uLongf size = (uLongf)capacity;
    if (compress2(output, &size, input, (uLong)count, 6) != Z_OK)
        return 0;
    return (size_t)size;
}

int ctl_run_child(void (*body)(void))
{
    fflush(NULL);
    pid_t child = fork();
    if (child < 0)
        abort();
    if (!child) {
        struct rlimit none = { 0, 0 };
        setrlimit(RLIMIT_CORE, &none);
        body();
        _exit(0);
    }
    int status = 0;
    if (waitpid(child, &status, 0) != child)
        abort();
    if (WIFSIGNALED(status))
        return 128 + WTERMSIG(status);
    return WEXITSTATUS(status);
}

void ctl_die_by(int number)
{
    struct rlimit none = { 0, 0 };
    setrlimit(RLIMIT_CORE, &none);
    signal(number, SIG_DFL);
    raise(number);
    _exit(99);
}
