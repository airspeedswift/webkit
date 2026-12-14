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

// The resource loader's lifetime cases for the in-tree tests (TestNetworkCache, NetworkResourceLoaderTests.cpp). Plain C
// types only, main thread only, as NetworkCacheTestSupport.h. The session must be installed first: its storage session
// with NCTSInstallSession (no network session), then its network session with NRLTS_InstallNetworkSession.

#pragma once

#include <stddef.h>
#include <stdint.h>

#if defined(_WIN32)
#if defined(BUILDING_WebKit)
#define NRLTS_EXPORT __declspec(dllexport)
#else
#define NRLTS_EXPORT __declspec(dllimport)
#endif
#else
#define NRLTS_EXPORT __attribute__((visibility("default")))
#endif

#ifdef __cplusplus
extern "C" {
#endif

// Creates the network session of the persistent session `sessionID`, whose storage session NCTSInstallSession has
// installed, with `serviceWorkerDirectory` as its service worker registration directory: a connection to a web process
// starts the session's service worker server, which a persistent session has only with that directory. Returns 1, also
// if the network session exists and has the directory; 0 if it exists without it, or for an ephemeral session.
NRLTS_EXPORT int NRLTS_InstallNetworkSession(uint64_t sessionID, const char* serviceWorkerDirectory);

// The objects the loader's token tables hold (networkLoaderTokenCountForTesting), 0 at each test's end.
NRLTS_EXPORT size_t NRLTS_TokenCount(void);

// A loader of `url` in a cache opened at `cachePath` (TestingMode) starts its cache retrieve, then loses its last
// reference before the main loop turns. Spins the main loop until the cache's storage is idle, then closes the cache.
// Returns 1, 0 if the loader could not be made, -1 if the reads do not settle in 10 s.
NRLTS_EXPORT int NRLTS_LoaderDeathDuringRetrieve(const char* cachePath, uint64_t sessionID, const char* url);

// One answer to a response handler a loader had parked: its place in the park order (0 first), whether the policy it
// was given is Ignore, and whether the loader's cache entry was still alive when it was answered.
typedef struct NRLTSHandlerAnswer {
    unsigned order;
    int answeredIgnore;
    int entryAlive;
} NRLTSHandlerAnswer;

// A loader of `url` holds a cache entry made by a cache opened at `cachePath` (TestingMode): the entry waiting for
// ContinueDidReceiveResponse (forValidation 0) or its entry for validation (1). It parks two response handlers and is
// then destroyed. Writes the answers, in the order they came, to `answers` (up to capacity), their number to
// *answerCount, and whether the entry is alive after the destructor to *entryAliveAfter. Returns 1, 0 if the loader or
// the entry could not be made.
NRLTS_EXPORT int NRLTS_LoaderDeathWithParkedHandlers(const char* cachePath, uint64_t sessionID, const char* url, int forValidation, NRLTSHandlerAnswer* answers, size_t capacity, size_t* answerCount, int* entryAliveAfter);

#ifdef __cplusplus
}
#endif
