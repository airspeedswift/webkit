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

// A stand-in for the libjxl functions the layer's JXLDecoder calls, linked into a trap program so that the library
// delivers rows when and how an honest libjxl never does. SHIM_JXL picks what the program sees:
//   outside    the image-out callback is called from JxlDecoderRewind, not from JxlDecoderProcessInput
//   nocontext  JxlDecoderProcessInput calls the callback with no context
//   row        JxlDecoderProcessInput delivers one valid row, then returns
//   clean      JxlDecoderProcessInput delivers rows outside the 4x2 image and past its right edge
//   guard-cut  one row at (2,0) of a thousand pixels, whose first 2 pixels end at an inaccessible page (the negative controls)
//   guard-drop rows at (4,0) and (0,2), outside the image, at an inaccessible page
// The image is always 4x2.

#include <jxl/decode.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <unistd.h>

struct Shim {
    JxlImageOutCallback callback;
    void* opaque;
};

static int mode(const char* name)
{
    const char* value = getenv("SHIM_JXL");
    return value && !strcmp(value, name);
}

JxlDecoder* JxlDecoderCreate(const JxlMemoryManager* memoryManager)
{
    (void)memoryManager;
    return (JxlDecoder*)calloc(1, sizeof(struct Shim));
}

void JxlDecoderDestroy(JxlDecoder* decoder)
{
    free(decoder);
}

JxlDecoderStatus JxlDecoderSubscribeEvents(JxlDecoder* decoder, int events)
{
    (void)decoder;
    (void)events;
    return JXL_DEC_SUCCESS;
}

void JxlDecoderRewind(JxlDecoder* decoder)
{
    static uint8_t pixels[400];
    struct Shim* shim = (struct Shim*)decoder;
    if (mode("outside") && shim->callback)
        shim->callback(shim->opaque, 0, 0, 1, pixels);
}

void JxlDecoderSkipFrames(JxlDecoder* decoder, size_t amount)
{
    (void)decoder;
    (void)amount;
}

JxlDecoderStatus JxlDecoderSetInput(JxlDecoder* decoder, const uint8_t* data, size_t size)
{
    (void)decoder;
    (void)data;
    (void)size;
    return JXL_DEC_SUCCESS;
}

size_t JxlDecoderReleaseInput(JxlDecoder* decoder)
{
    (void)decoder;
    return 0;
}

JxlDecoderStatus JxlDecoderGetBasicInfo(const JxlDecoder* decoder, JxlBasicInfo* info)
{
    (void)decoder;
    memset(info, 0, sizeof(*info));
    info->xsize = 4;
    info->ysize = 2;
    return JXL_DEC_SUCCESS;
}

JxlDecoderStatus JxlDecoderSetImageOutCallback(JxlDecoder* decoder, const JxlPixelFormat* format, JxlImageOutCallback callback, void* opaque)
{
    struct Shim* shim = (struct Shim*)decoder;
    (void)format;
    shim->callback = callback;
    shim->opaque = opaque;
    return JXL_DEC_SUCCESS;
}

// The end of a mapping whose next page is inaccessible.
static uint8_t* guardEnd(void)
{
    size_t page = (size_t)sysconf(_SC_PAGESIZE);
    uint8_t* base = mmap(NULL, 2 * page, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
    if (base == MAP_FAILED || mprotect(base + page, page, PROT_NONE))
        abort();
    return base + page;
}

JxlDecoderStatus JxlDecoderProcessInput(JxlDecoder* decoder)
{
    static uint8_t pixels[400];
    struct Shim* shim = (struct Shim*)decoder;
    memset(pixels, 7, sizeof(pixels));
    if (mode("nocontext"))
        shim->callback(NULL, 0, 0, 1, pixels);
    else if (mode("row"))
        shim->callback(shim->opaque, 0, 0, 1, pixels);
    else if (mode("guard-cut"))
        shim->callback(shim->opaque, 2, 0, 1000, guardEnd() - 8);
    else if (mode("guard-drop")) {
        uint8_t* end = guardEnd();
        shim->callback(shim->opaque, 4, 0, 1, end);
        shim->callback(shim->opaque, 0, 2, 1, end);
    } else if (mode("clean")) {
        void* o = shim->opaque;
        shim->callback(o, 4, 0, 1, pixels);
        shim->callback(o, 0, 2, 1, pixels);
        shim->callback(o, (size_t)-1, 0, 1, pixels);
        shim->callback(o, 0, (size_t)-1, 1, pixels);
        shim->callback(o, 2, 0, 100, pixels);
        shim->callback(o, 3, 1, 1, pixels);
        shim->callback(o, 1, 1, 0, pixels);
    }
    return JXL_DEC_SUCCESS;
}
