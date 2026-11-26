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

// A stand-in for the libwebp demux functions and WebPIDecGetRGB, linked into a trap program so that the library
// reports what an honest libwebp never does (the layer's checks of its answers are then reachable). SHIM_WEBP picks:
//   fragment       a fragment that lies outside the demuxed bytes
//   rows           a decoded row count above the frame's height
//   rows-huge      a decoded row count of 2^24, which no allocation holds (the negative controls' reads fault)
//   rows-negative  a negative decoded row count
//   width          a decoded width above the frame's
//   narrow         a decoded width below the frame's
//   stride         a stride that is not the configured one
//   huge           a frame 600000000 pixels wide (its stride overflows a C int)
//   negative       a frame of -97x-61 (a positive size with a negative stride)
//   negative-width a frame of -97x61 (a negative size)
//   negative-height a frame of 97x-61 (a negative size)
//   zero           a frame of 0x0 (a partial frame whose header has not arrived)
//   ok             consistent answers
// Everything else in the program is the real libwebp.

#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <webp/decode.h>
#include <webp/demux.h>

static const uint8_t* demuxedBytes;

static int mode(const char* name)
{
    const char* value = getenv("SHIM_WEBP");
    return value && !strcmp(value, name);
}

WebPDemuxer* WebPDemuxInternal(const WebPData* data, int allowPartial, WebPDemuxState* state, int version)
{
    (void)allowPartial;
    (void)version;
    demuxedBytes = data->bytes;
    if (state)
        *state = WEBP_DEMUX_DONE;
    return (WebPDemuxer*)malloc(1);
}

void WebPDemuxDelete(WebPDemuxer* demuxer)
{
    free(demuxer);
}

uint32_t WebPDemuxGetI(const WebPDemuxer* demuxer, WebPFormatFeature feature)
{
    (void)demuxer;
    (void)feature;
    return 1;
}

int WebPDemuxGetFrame(const WebPDemuxer* demuxer, int frameNumber, WebPIterator* iterator)
{
    (void)demuxer;
    memset(iterator, 0, sizeof(*iterator));
    iterator->frame_num = frameNumber;
    iterator->num_frames = 1;
    iterator->width = mode("huge") ? 600000000 : mode("negative") || mode("negative-width") ? -97 : mode("negative-height") ? 97 : mode("zero") ? 0 : 4;
    iterator->height = mode("huge") ? 1 : mode("negative") || mode("negative-height") ? -61 : mode("negative-width") ? 61 : mode("zero") ? 0 : 2;
    iterator->fragment.bytes = mode("fragment") ? demuxedBytes + 1000 : demuxedBytes;
    iterator->fragment.size = 1;
    return 1;
}

void WebPDemuxReleaseIterator(WebPIterator* iterator)
{
    (void)iterator;
}

uint8_t* WebPIDecGetRGB(const WebPIDecoder* decoder, int* lastY, int* width, int* height, int* stride)
{
    static uint8_t pixels[64];
    (void)decoder;
    *lastY = mode("rows") ? 3 : mode("rows-huge") ? 1 << 24 : mode("rows-negative") ? -1 : 1;
    *width = mode("width") ? 5 : mode("narrow") ? 3 : 4;
    *height = 2;
    *stride = mode("stride") ? 20 : 16;
    return pixels;
}
