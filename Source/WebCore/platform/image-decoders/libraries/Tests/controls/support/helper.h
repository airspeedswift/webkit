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

// What the negative controls' stress programs need from C: memory that ends at an unmapped page, fixtures encoded by
// the libraries themselves, and a child process that must die by a trap.

#pragma once

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

// `count` writable bytes immediately followed by an inaccessible page: a read or write past the end faults.
uint8_t* ctl_guard_end(size_t count);

// A `width` x `height` lossless WebP, a JPEG XL codestream (RGB) and a zlib stream of `input`, written to `output`
// (`capacity` bytes): the size, or 0 when the library fails or the output does not fit.
size_t ctl_webp(uint32_t width, uint32_t height, uint8_t* output, size_t capacity);
size_t ctl_jxl(uint32_t width, uint32_t height, uint8_t* output, size_t capacity);
// A multi-image AV1 sequence (AVIF), images before the last keyframes and the last deliberately not, of noise, written to `output`: the size, or 0.
size_t ctl_avif_sequence(uint32_t width, uint32_t height, uint32_t frames, uint8_t* output, size_t capacity);
size_t ctl_deflate(const uint8_t* input, size_t count, uint8_t* output, size_t capacity);

// Runs `body` in a child process and returns how it ended: its exit status, or 128 + the signal that killed it.
int ctl_run_child(void (*body)(void));

// Ends this process by `signal` (default action), as the child's death did.
void ctl_die_by(int signal);

#ifdef __cplusplus
}
#endif
