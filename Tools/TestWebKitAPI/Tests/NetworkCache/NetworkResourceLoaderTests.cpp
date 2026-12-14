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

#if PLATFORM(WIN)

#include "Helpers/Test.h"
#include "NetworkCacheTestSupport.h"
#include "NetworkResourceLoaderTestSupport.h"
#include <wtf/FileSystem.h>
#include <wtf/text/CString.h>
#include <wtf/text/WTFString.h>

namespace TestWebKitAPI {

static constexpr uint64_t loaderTestSessionID = 4243;
static constexpr const char* loaderTestURL = "http://example.com/loader.js";

static String makeLoaderTestDirectory()
{
    auto path = FileSystem::createTemporaryFile("NetworkResourceLoaderTests"_s);
    FileSystem::deleteFile(path);
    return path;
}

// The loader's session is persistent, as a session with a cache is: its network session gets a service worker
// registration directory, which the connection to the web process needs to start the session's service worker server.
// The first test in the process creates the session, with a directory under its own.
static bool installLoaderTestSession(const String& directory)
{
    if (!NCTSInstallSession(loaderTestSessionID, 0))
        return false;
    auto serviceWorkerDirectory = makeUTF8CString(FileSystem::pathByAppendingComponent(directory, "ServiceWorkers"_s));
    return NRLTS_InstallNetworkSession(loaderTestSessionID, reinterpret_cast<const char*>(serviceWorkerDirectory.span().data()));
}

// A loader dropped while its cache retrieve is outstanding. Its completion finds no loader and returns, the retrieved
// entry is released, and no token is left behind.
TEST(NetworkResourceLoader, LoaderDeathDuringRetrieve)
{
    auto directory = makeLoaderTestDirectory();
    ASSERT_TRUE(installLoaderTestSession(directory));
    auto path = makeUTF8CString(directory);
    auto pathString = reinterpret_cast<const char*>(path.span().data());
    {
        auto cache = NCTSCacheOpen(pathString, 1, loaderTestSessionID);
        ASSERT_NE(cache, 0u);
        NCTSRequest request { loaderTestURL, nullptr, nullptr, nullptr, 2 /* ReturnCacheDataElseLoad */, -1, 0, 1 };
        NCTSResponse response { loaderTestURL, "text/javascript", 200, "Cache-Control: max-age=3600\nContent-Type: text/javascript\n" };
        const uint8_t body[] = { 'l', 'o', 'a', 'd', 'e', 'r' };
        ASSERT_EQ(NCTSCacheStore(cache, &request, &response, body, sizeof(body)), 1);
        ASSERT_EQ(NCTSCacheSync(cache), 0);
        NCTSCacheClose(cache);
    }

    EXPECT_EQ(NRLTS_LoaderDeathDuringRetrieve(pathString, loaderTestSessionID, loaderTestURL), 1);
    EXPECT_EQ(NRLTS_TokenCount(), 0u);
    FileSystem::deleteNonEmptyDirectory(directory);
}

static void expectParkedHandlersAnsweredInOrder(int forValidation)
{
    auto directory = makeLoaderTestDirectory();
    ASSERT_TRUE(installLoaderTestSession(directory));
    auto path = makeUTF8CString(directory);
    auto pathString = reinterpret_cast<const char*>(path.span().data());
    NRLTSHandlerAnswer answers[4] { };
    size_t answerCount = 0;
    int entryAliveAfter = 1;
    ASSERT_EQ(NRLTS_LoaderDeathWithParkedHandlers(pathString, loaderTestSessionID, loaderTestURL, forValidation, answers, 4, &answerCount, &entryAliveAfter), 1);
    ASSERT_EQ(answerCount, 2u);
    for (unsigned i = 0; i < 2; ++i) {
        EXPECT_EQ(answers[i].order, i);
        EXPECT_TRUE(answers[i].answeredIgnore);
        EXPECT_TRUE(answers[i].entryAlive);
    }
    EXPECT_FALSE(entryAliveAfter);
    EXPECT_EQ(NRLTS_TokenCount(), 0u);
    FileSystem::deleteNonEmptyDirectory(directory);
}

// A loader destroyed while it holds the entry waiting for ContinueDidReceiveResponse and two parked response handlers:
// the destructor answers each handler Ignore once, in park order, with the entry still alive, and the entry is released
// after the destructor.
TEST(NetworkResourceLoader, LoaderDeathWithEntryWaitingForContinueDidReceiveResponse)
{
    expectParkedHandlersAnsweredInOrder(0);
}

// As above, with the loader's entry for validation.
TEST(NetworkResourceLoader, LoaderDeathWithEntryForValidation)
{
    expectParkedHandlersAnsweredInOrder(1);
}

} // namespace TestWebKitAPI

#endif // PLATFORM(WIN)
