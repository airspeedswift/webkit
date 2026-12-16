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

#if USE(CURL)

#include "Helpers/Utilities.h"
#include <WebCore/CertificateInfo.h>
#include <WebCore/CurlContext.h>
#include <WebCore/CurlRequest.h>
#include <WebCore/CurlResponse.h>
#include <WebCore/CurlSwiftBoundary.h>
#include <WebCore/NetworkLoadMetrics.h>
#include <WebCore/ResourceError.h>
#include <WebCore/ResourceRequest.h>
#include <WebCore/SharedBuffer.h>
#include <limits>
#include <wtf/Box.h>
#include <wtf/FileHandle.h>
#include <wtf/FileSystem.h>
#include <wtf/URL.h>

using namespace WebCore;

namespace TestWebKitAPI {

namespace Curl {

TEST(CurlSwiftBoundary, CallbackByteCount)
{
    constexpr auto maximum = std::numeric_limits<size_t>::max();

    EXPECT_EQ(curlCallbackByteCount(0, 0), 0u);
    EXPECT_EQ(curlCallbackByteCount(1, 0), 0u);
    EXPECT_EQ(curlCallbackByteCount(1, 16384), 16384u);
    EXPECT_EQ(curlCallbackByteCount(maximum, 1), maximum);
    EXPECT_EQ(curlCallbackByteCount(maximum / 2, 2), maximum - 1);
    EXPECT_FALSE(curlCallbackByteCount(maximum / 2 + 1, 2));
    EXPECT_FALSE(curlCallbackByteCount(maximum, 2));
}

TEST(CurlSwiftBoundary, ReadCallbackResult)
{
    constexpr size_t bytes = 16384;

    EXPECT_EQ(curlReadCallbackResult(0, bytes), 0u);
    EXPECT_EQ(curlReadCallbackResult(bytes - 1, bytes), bytes - 1);
    EXPECT_EQ(curlReadCallbackResult(bytes, bytes), bytes);
    EXPECT_EQ(curlReadCallbackResult(bytes + 1, bytes), static_cast<size_t>(CURL_READFUNC_ABORT));
    EXPECT_EQ(curlReadCallbackResult(-1, bytes), static_cast<size_t>(CURL_READFUNC_ABORT));
}

// A transfer the Swift does not know fails through the production trampolines: the write callback answers 0 (a write
// error) and the read callback aborts.
TEST(CurlSwiftBoundary, UnknownTransferFails)
{
    constexpr CurlTransferIdentifier unknown = std::numeric_limits<CurlTransferIdentifier>::max();
    String path;
    std::array<uint8_t, 4> body { 'a', 'b', 'c', 'd' };
    {
        auto temporary = FileSystem::openTemporaryFile("CurlSwiftBoundary"_s);
        path = temporary.first;
        ASSERT_TRUE(temporary.second);
        EXPECT_EQ(temporary.second.write(std::span<const uint8_t> { body }).value_or(0), body.size());
    }
    auto url = makeUTF8CString(URL::fileURLWithFileSystemPath(path).string());

    // A download.
    ASSERT_TRUE(curlEasyCreate(unknown));
    EXPECT_EQ(curlEasySet(unknown, CURLOPT_PROTOCOLS_STR, 0), CURLE_OK);
    EXPECT_EQ(curlEasySet(unknown, CURLOPT_URL, url), CURLE_OK);
    EXPECT_EQ(curlEasySet(unknown, CURLOPT_HEADERFUNCTION, 0), CURLE_OK);
    EXPECT_EQ(curlEasyPerform(unknown), CURLE_WRITE_ERROR);
    curlEasyDestroy(unknown);

    // An upload.
    ASSERT_TRUE(curlEasyCreate(unknown));
    EXPECT_EQ(curlEasySet(unknown, CURLOPT_PROTOCOLS_STR, 0), CURLE_OK);
    EXPECT_EQ(curlEasySet(unknown, CURLOPT_URL, url), CURLE_OK);
    EXPECT_EQ(curlEasySet(unknown, CURLOPT_UPLOAD, 1), CURLE_OK);
    EXPECT_EQ(curlEasySet(unknown, CURLOPT_READFUNCTION, 0), CURLE_OK);
    EXPECT_EQ(curlEasyPerform(unknown), CURLE_ABORTED_BY_CALLBACK);
    curlEasyDestroy(unknown);

    // A handle that is gone fails every call.
    EXPECT_EQ(curlEasyPerform(unknown), CURLE_FAILED_INIT);
    EXPECT_EQ(curlEasySet(unknown, CURLOPT_HEADERFUNCTION, 0), CURLE_FAILED_INIT);
    EXPECT_EQ(curlEasySet(unknown, CURLOPT_URL, url), CURLE_FAILED_INIT);

    FileSystem::deleteFile(path);
}

// Notifications that each add one to the count.
static CurlRequestNotifications countingNotifications(Box<unsigned> count)
{
    return {
        .didSendData = [count](CurlRequest&, unsigned long long, unsigned long long) { ++*count; },
        .didReceiveResponse = [count](CurlRequest&, CurlResponse) { ++*count; },
        .didReceiveData = [count](CurlRequest&, Ref<SharedBuffer>) { ++*count; },
        .didComplete = [count](CurlRequest&, NetworkLoadMetrics) { ++*count; },
        .didFailWithError = [count](CurlRequest&, ResourceError, CertificateInfo) { ++*count; },
    };
}

// A file's request cancelled before its response completes was never the scheduler's: the cancel alone lets the request
// and its transfer go, and the client hears nothing after it.
TEST(CurlSwiftBoundary, CancelledFileRequestEndsItsTransfer)
{
    String path;
    {
        auto temporary = FileSystem::openTemporaryFile("CurlSwiftBoundary"_s);
        path = temporary.first;
        ASSERT_TRUE(temporary.second);
    }
    auto notifications = Box<unsigned>::create(0u);
    {
        auto request = CurlRequest::create(ResourceRequest { URL::fileURLWithFileSystemPath(path) }, countingNotifications(notifications));
        EXPECT_EQ(curlTransferCountForTests(), 1u);
        request->resume();
        request->cancel();
    }

    constexpr unsigned maximumCycles = 500;
    for (unsigned cycle = 0; curlTransferCountForTests() && cycle < maximumCycles; ++cycle)
        Util::runFor(10_ms);
    EXPECT_EQ(curlTransferCountForTests(), 0u);
    EXPECT_EQ(*notifications, 0u);

    FileSystem::deleteFile(path);
}

} // namespace Curl

} // namespace TestWebKitAPI

#endif // USE(CURL)
