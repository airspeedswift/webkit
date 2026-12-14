/*
 * Copyright (C) 2023 Sony Interactive Entertainment Inc.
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

#include <WebCore/CurlMultipartHandle.h>
#include <WebCore/CurlMultipartHandleClient.h>
#include <WebCore/CurlResponse.h>
#include <WebCore/SharedBuffer.h>
#include <wtf/StdLibExtras.h>
#include <wtf/text/MakeString.h>
#include <wtf/text/StringCommon.h>

namespace TestWebKitAPI {

namespace Curl {

using namespace WebCore;

static CurlResponse createCurlResponse(std::optional<String> contentType = "multipart/x-mixed-replace"_s, std::optional<String> boundary = "boundary"_s)
{
    CurlResponse response;

    response.headers.append("x-dummy-pre-header: dummy\r\n"_s);

    if (contentType && boundary)
        response.headers.append(makeString("Content-type: "_s, *contentType, "; boundary=\""_s, *boundary, '"', "\r\n"_s));
    else if (contentType)
        response.headers.append(makeString("Content-type: "_s, *contentType, ";\r\n"_s));

    response.headers.append("x-dummy-post-header: dummy\r\n"_s);

    return response;
}

class MultipartHandleClient final : public CurlMultipartHandleClient, public CanMakeCheckedPtr<MultipartHandleClient, WTF::DefaultedOperatorEqual::No, WTF::CheckedPtrDeleteCheckException::Yes> {
    WTF_DEPRECATED_MAKE_FAST_ALLOCATED(MultipartHandleClient);
    WTF_OVERRIDE_DELETE_FOR_CHECKED_PTR(MultipartHandleClient);
public:
    void setMultipartHandle();

    void didReceiveHeaderFromMultipart(Vector<String>&& headers) final
    {
        for (auto header : headers)
            m_headers.append(WTF::move(header));
    }

    void didReceiveDataFromMultipart(std::span<const uint8_t> receivedData) final
    {
        m_data.append(receivedData);
    }

    void didCompleteFromMultipart() final
    {
        m_didComplete = true;
    }

    void clear()
    {
        m_headers.clear();
        m_data.clear();
        m_didComplete = false;
    }

    void clearHeaders() { m_headers.clear(); }

    const Vector<String>& headers() { return m_headers; }
    const Vector<uint8_t>& data() { return m_data; }
    bool complete() { return m_didComplete; }

private:
    // CheckedPtr interface
    uint32_t checkedPtrCount() const final { return CanMakeCheckedPtr::checkedPtrCount(); }
    uint32_t checkedPtrCountWithoutThreadCheck() const final { return CanMakeCheckedPtr::checkedPtrCountWithoutThreadCheck(); }
    void incrementCheckedPtrCount() const final { CanMakeCheckedPtr::incrementCheckedPtrCount(); }
    void decrementCheckedPtrCount() const final { CanMakeCheckedPtr::decrementCheckedPtrCount(); }
    void setDidBeginCheckedPtrDeletion() final { CanMakeCheckedPtr::setDidBeginCheckedPtrDeletion(); }

    Vector<String> m_headers;
    Vector<uint8_t> m_data;
    bool m_didComplete { false };
};

class CurlMultipartHandleTests : public testing::Test {
public:
    CurlMultipartHandleTests() = default;
};

TEST(CurlMultipartHandleTests, CreateCurlMultipartHandle)
{
    MultipartHandleClient client;

    // Content-Type header is missing
    auto curlResponse = createCurlResponse(std::nullopt, std::nullopt);
    auto handle = CurlMultipartHandle::createIfNeeded(client, curlResponse);
    EXPECT_FALSE(handle);

    // Not multipart/x-mixed-replace
    curlResponse = createCurlResponse("text/html"_s, std::nullopt);
    handle = CurlMultipartHandle::createIfNeeded(client, curlResponse);
    EXPECT_FALSE(handle);

    curlResponse = createCurlResponse("multipart/mixed"_s, "boundary"_s);
    handle = CurlMultipartHandle::createIfNeeded(client, curlResponse);
    EXPECT_FALSE(handle);

    // boundary is not set for multipart/x-mixed-replace
    curlResponse = createCurlResponse("multipart/x-mixed-replace"_s, std::nullopt);
    handle = CurlMultipartHandle::createIfNeeded(client, curlResponse);
    EXPECT_FALSE(handle);

    // Normal case
    curlResponse = createCurlResponse();
    handle = CurlMultipartHandle::createIfNeeded(client, curlResponse);
    EXPECT_TRUE(handle);
}

TEST(CurlMultipartHandleTests, SimpleMessage)
{
    auto data =
        " This is the preamble.--boundary\r\nContent-type: text/plain\r\n\r\n"
        "ABCDEF"
        "\r\n--boundary\r\nContent-type: text/html\r\n\r\n"
        "<html></html>"
        "\r\n--boundary--\r\n This is the epilogue."_span8;

    MultipartHandleClient client;

    auto curlResponse = createCurlResponse();
    auto handle = CurlMultipartHandle::createIfNeeded(client, curlResponse);

    handle->didReceiveMessage(byteCast<uint8_t>(data));
    EXPECT_EQ(client.headers().size(), 1);
    EXPECT_TRUE(client.headers().at(0) == "Content-type: text/plain\r\n"_s);
    client.clear();

    handle->completeHeaderProcessing();
    EXPECT_TRUE(spanHasPrefix(client.data().span(), "ABCDEF"_span));
    EXPECT_EQ(client.headers().size(), 1);
    EXPECT_TRUE(client.headers().at(0) == "Content-type: text/html\r\n"_s);
    client.clear();

    handle->completeHeaderProcessing();
    EXPECT_TRUE(spanHasPrefix(client.data().span(), "<html></html>"_span));
    EXPECT_TRUE(!client.complete());

    handle->didCompleteMessage();
    EXPECT_TRUE(client.complete());
}

TEST(CurlMultipartHandleTests, NoHeader)
{
    auto data =
        "--boundary\r\n\r\n\r\n"
        "ABCDEF"
        "\r\n--boundary--\r\n"_span8;

    MultipartHandleClient client;

    auto curlResponse = createCurlResponse();
    auto handle = CurlMultipartHandle::createIfNeeded(client, curlResponse);

    handle->didReceiveMessage(byteCast<uint8_t>(data));
    EXPECT_EQ(client.headers().size(), 0);

    handle->completeHeaderProcessing();
    EXPECT_TRUE(spanHasPrefix(client.data().span(), "ABCDEF"_span));

    handle->didCompleteMessage();
    EXPECT_TRUE(client.complete());
}

TEST(CurlMultipartHandleTests, NoBody)
{
    auto data =
        "--boundary\r\nContent-type: text/plain\r\n\r\n"
        "\r\n--boundary  \r\nContent-type: text/html\r\n\r\n"
        "\r\n--boundary--\r\n"_span8;

    MultipartHandleClient client;

    auto curlResponse = createCurlResponse();
    auto handle = CurlMultipartHandle::createIfNeeded(client, curlResponse);

    handle->didReceiveMessage(byteCast<uint8_t>(data));
    EXPECT_EQ(client.headers().size(), 1);
    EXPECT_TRUE(client.headers().at(0) == "Content-type: text/plain\r\n"_s);
    client.clear();

    handle->completeHeaderProcessing();
    EXPECT_EQ(client.data().size(), 0);
    EXPECT_EQ(client.headers().size(), 1);
    EXPECT_TRUE(client.headers().at(0) == "Content-type: text/html\r\n"_s);
    client.clear();

    handle->completeHeaderProcessing();
    EXPECT_EQ(client.data().size(), 0);
    EXPECT_TRUE(!client.complete());

    handle->didCompleteMessage();
    EXPECT_TRUE(client.complete());
}

TEST(CurlMultipartHandleTests, TransportPadding)
{
    auto data =
        " This is the preamble.--boundary     \r\nContent-type: text/plain\r\n\r\n"
        "ABCDEF"
        "\r\n--boundary  \r\nContent-type: text/html\r\n\r\n"
        "<html></html>"
        "\r\n--boundary--\r\n This is the epilogue."_span8;

    MultipartHandleClient client;

    auto curlResponse = createCurlResponse();
    auto handle = CurlMultipartHandle::createIfNeeded(client, curlResponse);

    handle->didReceiveMessage(byteCast<uint8_t>(data));
    EXPECT_EQ(client.headers().size(), 1);
    EXPECT_TRUE(client.headers().at(0) == "Content-type: text/plain\r\n"_s);
    client.clear();

    handle->completeHeaderProcessing();
    EXPECT_TRUE(spanHasPrefix(client.data().span(), "ABCDEF"_span));
    EXPECT_EQ(client.headers().size(), 1);
    EXPECT_TRUE(client.headers().at(0) == "Content-type: text/html\r\n"_s);
    client.clear();

    handle->completeHeaderProcessing();
    EXPECT_TRUE(spanHasPrefix(client.data().span(), "<html></html>"_span));
    EXPECT_TRUE(!client.complete());

    handle->didCompleteMessage();
    EXPECT_TRUE(client.complete());
}

TEST(CurlMultipartHandleTests, NoEndOfBoundary)
{
    auto data =
        "--boundary\r\nContent-type: text/plain\r\n\r\n"
        "ABCDEF"
        "\r\n--boundary\r\nContent-type: text/html\r\n\r\n"
        "<html></html>"_span8;

    MultipartHandleClient client;

    auto curlResponse = createCurlResponse();
    auto handle = CurlMultipartHandle::createIfNeeded(client, curlResponse);

    handle->didReceiveMessage(byteCast<uint8_t>(data));
    EXPECT_EQ(client.headers().size(), 1);
    EXPECT_TRUE(client.headers().at(0) == "Content-type: text/plain\r\n"_s);
    client.clear();

    handle->completeHeaderProcessing();
    EXPECT_TRUE(spanHasPrefix(client.data().span(), "ABCDEF"_span));
    EXPECT_EQ(client.headers().size(), 1);
    EXPECT_TRUE(client.headers().at(0) == "Content-type: text/html\r\n"_s);
    client.clear();

    handle->completeHeaderProcessing();
    // Retain "Initial CRLF + (boundary - 1)" bytes.
    EXPECT_TRUE(spanHasPrefix(client.data().span(), "<h"_span));
    EXPECT_TRUE(!client.complete());

    handle->didCompleteMessage();
    EXPECT_TRUE(spanHasPrefix(client.data().span(), "<html></html>"_span));
    EXPECT_TRUE(client.complete());
}

TEST(CurlMultipartHandleTests, NoEndOfBoundaryAfterCompleted)
{
    auto data =
        "--boundary\r\nContent-type: text/plain\r\n\r\n"
        "ABCDEF"
        "\r\n--boundary\r\nContent-type: text/html\r\n\r\n"
        "<html></html>"_span8;

    MultipartHandleClient client;

    auto curlResponse = createCurlResponse();
    auto handle = CurlMultipartHandle::createIfNeeded(client, curlResponse);

    handle->didReceiveMessage(byteCast<uint8_t>(data));
    EXPECT_EQ(client.headers().size(), 1);
    EXPECT_TRUE(client.headers().at(0) == "Content-type: text/plain\r\n"_s);

    handle->didCompleteMessage();
    EXPECT_TRUE(!client.complete());
    client.clear();

    handle->completeHeaderProcessing();
    EXPECT_TRUE(spanHasPrefix(client.data().span(), "ABCDEF"_span));
    EXPECT_EQ(client.headers().size(), 1);
    EXPECT_TRUE(client.headers().at(0) == "Content-type: text/html\r\n"_s);
    EXPECT_TRUE(!client.complete());
    client.clear();

    handle->completeHeaderProcessing();
    EXPECT_TRUE(spanHasPrefix(client.data().span(), "<html></html>"_span));
    EXPECT_TRUE(client.complete());
}

TEST(CurlMultipartHandleTests, NoCloseDelimiter)
{
    auto data =
        "--boundary\r\nContent-type: text/plain\r\n\r\n"
        "ABCDEF"
        "\r\n--boundary\r\nContent-type: text/html\r\n\r\n"
        "<html></html>"
        "\r\n--boundary\r\n"_span8;

    MultipartHandleClient client;

    auto curlResponse = createCurlResponse();
    auto handle = CurlMultipartHandle::createIfNeeded(client, curlResponse);

    handle->didReceiveMessage(byteCast<uint8_t>(data));
    EXPECT_EQ(client.headers().size(), 1);
    EXPECT_TRUE(client.headers().at(0) == "Content-type: text/plain\r\n"_s);
    client.clear();

    handle->completeHeaderProcessing();
    EXPECT_TRUE(spanHasPrefix(client.data().span(), "ABCDEF"_span));
    EXPECT_EQ(client.headers().size(), 1);
    EXPECT_TRUE(client.headers().at(0) == "Content-type: text/html\r\n"_s);
    client.clear();

    handle->completeHeaderProcessing();
    // Retain "Initial CRLF + (boundary - 1)" bytes
    EXPECT_TRUE(spanHasPrefix(client.data().span(), "<h"_span));
    EXPECT_TRUE(!client.complete());

    handle->didCompleteMessage();
    EXPECT_TRUE(spanHasPrefix(client.data().span(), "<html></html>"_span));
    EXPECT_TRUE(client.complete());
}

TEST(CurlMultipartHandleTests, NoCloseDelimiterAfterCompleted)
{
    auto data =
        "--boundary\r\nContent-type: text/plain\r\n\r\n"
        "ABCDEF"
        "\r\n--boundary\r\nContent-type: text/html\r\n\r\n"
        "<html></html>"
        "\r\n--boundary\r\n"_span8;

    MultipartHandleClient client;

    auto curlResponse = createCurlResponse();
    auto handle = CurlMultipartHandle::createIfNeeded(client, curlResponse);

    handle->didReceiveMessage(byteCast<uint8_t>(data));
    EXPECT_EQ(client.headers().size(), 1);
    EXPECT_TRUE(client.headers().at(0) == "Content-type: text/plain\r\n"_s);

    handle->didCompleteMessage();
    EXPECT_TRUE(!client.complete());
    client.clear();

    handle->completeHeaderProcessing();
    EXPECT_TRUE(spanHasPrefix(client.data().span(), "ABCDEF"_span));
    EXPECT_EQ(client.headers().size(), 1);
    EXPECT_TRUE(client.headers().at(0) == "Content-type: text/html\r\n"_s);
    EXPECT_TRUE(!client.complete());
    client.clear();

    handle->completeHeaderProcessing();
    EXPECT_TRUE(spanHasPrefix(client.data().span(), "<html></html>"_span));
    EXPECT_TRUE(client.complete());
}

TEST(CurlMultipartHandleTests, CloseDelimiter)
{
    auto data =
        "--boundary\r\nContent-type: text/plain\r\n\r\n"
        "ABCDEF"
        "\r\n--boundary\r\nContent-type: text/html\r\n\r\n"
        "<html></html>"
        "\r\n--boundary--\r\n"_span8;

    MultipartHandleClient client;

    auto curlResponse = createCurlResponse();
    auto handle = CurlMultipartHandle::createIfNeeded(client, curlResponse);

    handle->didReceiveMessage(byteCast<uint8_t>(data));
    EXPECT_EQ(client.headers().size(), 1);
    EXPECT_TRUE(client.headers().at(0) == "Content-type: text/plain\r\n"_s);
    client.clear();

    handle->completeHeaderProcessing();
    EXPECT_TRUE(spanHasPrefix(client.data().span(), "ABCDEF"_span));
    EXPECT_EQ(client.headers().size(), 1);
    EXPECT_TRUE(client.headers().at(0) == "Content-type: text/html\r\n"_s);
    client.clear();

    handle->completeHeaderProcessing();
    EXPECT_TRUE(spanHasPrefix(client.data().span(), "<html></html>"_span));
    EXPECT_TRUE(!client.complete());

    handle->didCompleteMessage();
    EXPECT_TRUE(client.complete());
}

TEST(CurlMultipartHandleTests, CloseDelimiterAfterCompleted)
{
    auto data =
        "--boundary\r\nContent-type: text/plain\r\n\r\n"
        "ABCDEF"
        "\r\n--boundary\r\nContent-type: text/html\r\n\r\n"
        "<html></html>"
        "\r\n--boundary--\r\n"_span8;

    MultipartHandleClient client;

    auto curlResponse = createCurlResponse();
    auto handle = CurlMultipartHandle::createIfNeeded(client, curlResponse);

    handle->didReceiveMessage(byteCast<uint8_t>(data));
    EXPECT_EQ(client.headers().size(), 1);
    EXPECT_TRUE(client.headers().at(0) == "Content-type: text/plain\r\n"_s);

    handle->didCompleteMessage();
    EXPECT_TRUE(!client.complete());
    client.clear();

    handle->completeHeaderProcessing();
    EXPECT_TRUE(spanHasPrefix(client.data().span(), "ABCDEF"_span));
    EXPECT_EQ(client.headers().size(), 1);
    EXPECT_TRUE(client.headers().at(0) == "Content-type: text/html\r\n"_s);
    EXPECT_TRUE(!client.complete());
    client.clear();

    handle->completeHeaderProcessing();
    EXPECT_TRUE(spanHasPrefix(client.data().span(), "<html></html>"_span));
    EXPECT_TRUE(client.complete());
}

TEST(CurlMultipartHandleTests, DivideFirstDelimiter)
{
    auto data = "--bound"_span8;

    auto nextData = "ary\r\nContent-type: text/plain\r\n\r\n"
        "ABCDEF"
        "\r\n--boundary\r\nContent-type: text/html\r\n\r\n"
        "<html></html>"
        "\r\n--boundary--\r\n"_span8;

    MultipartHandleClient client;

    auto curlResponse = createCurlResponse();
    auto handle = CurlMultipartHandle::createIfNeeded(client, curlResponse);

    handle->didReceiveMessage(byteCast<uint8_t>(data));
    EXPECT_EQ(client.headers().size(), 0);

    handle->didReceiveMessage(byteCast<uint8_t>(nextData));
    EXPECT_EQ(client.headers().size(), 1);
    EXPECT_TRUE(client.headers().at(0) == "Content-type: text/plain\r\n"_s);
    client.clear();

    handle->completeHeaderProcessing();
    EXPECT_TRUE(spanHasPrefix(client.data().span(), "ABCDEF"_span));
    EXPECT_EQ(client.headers().size(), 1);
    EXPECT_TRUE(client.headers().at(0) == "Content-type: text/html\r\n"_s);
    client.clear();

    handle->completeHeaderProcessing();
    EXPECT_TRUE(spanHasPrefix(client.data().span(), "<html></html>"_span));
    EXPECT_TRUE(!client.complete());

    handle->didCompleteMessage();
    EXPECT_TRUE(client.complete());
}

TEST(CurlMultipartHandleTests, DivideSecondDelimiter)
{
    auto data = "--boundary\r\nContent-type: text/plain\r\n\r\n"
        "ABCDEF"
        "\r\n--b"_span8;

    auto nextData = "oundary\r\nContent-type: text/html\r\n\r\n"
        "<html></html>"
        "\r\n--boundary--\r\n"_span8;

    MultipartHandleClient client;

    auto curlResponse = createCurlResponse();
    auto handle = CurlMultipartHandle::createIfNeeded(client, curlResponse);

    handle->didReceiveMessage(byteCast<uint8_t>(data));
    EXPECT_EQ(client.headers().size(), 1);
    EXPECT_TRUE(client.headers().at(0) == "Content-type: text/plain\r\n"_s);
    client.clear();

    handle->completeHeaderProcessing();
    EXPECT_EQ(client.headers().size(), 0);

    handle->didReceiveMessage(byteCast<uint8_t>(nextData));
    EXPECT_TRUE(spanHasPrefix(client.data().span(), "ABCDEF"_span));
    EXPECT_EQ(client.headers().size(), 1);
    EXPECT_TRUE(client.headers().at(0) == "Content-type: text/html\r\n"_s);
    client.clear();

    handle->completeHeaderProcessing();
    EXPECT_TRUE(spanHasPrefix(client.data().span(), "<html></html>"_span));
    EXPECT_TRUE(!client.complete());

    handle->didCompleteMessage();
    EXPECT_TRUE(client.complete());
}

TEST(CurlMultipartHandleTests, DivideLastDelimiter)
{
    auto data = "--boundary\r\nContent-type: text/plain\r\n\r\n"
        "ABCDEF"
        "\r\n--boundary\r\nContent-type: text/html\r\n\r\n"
        "<html></html>"
        "\r\n--boundar"_span8;

    auto nextData = "y--\r\n"_span8;

    MultipartHandleClient client;

    auto curlResponse = createCurlResponse();
    auto handle = CurlMultipartHandle::createIfNeeded(client, curlResponse);

    handle->didReceiveMessage(byteCast<uint8_t>(data));
    EXPECT_EQ(client.headers().size(), 1);
    EXPECT_TRUE(client.headers().at(0) == "Content-type: text/plain\r\n"_s);
    client.clear();

    handle->completeHeaderProcessing();
    EXPECT_TRUE(spanHasPrefix(client.data().span(), "ABCDEF"_span));
    EXPECT_EQ(client.headers().size(), 1);
    EXPECT_TRUE(client.headers().at(0) == "Content-type: text/html\r\n"_s);
    client.clear();

    handle->completeHeaderProcessing();
    // Retain "Initial CRLF + (boundary - 1)" bytes
    EXPECT_TRUE(spanHasPrefix(client.data().span(), "<h"_span));
    EXPECT_TRUE(!client.complete());

    handle->didReceiveMessage(byteCast<uint8_t>(nextData));
    EXPECT_TRUE(spanHasPrefix(client.data().span(), "<html></html>"_span));

    handle->didCompleteMessage();
    EXPECT_TRUE(client.complete());
}

TEST(CurlMultipartHandleTests, DivideCloseDelimiter)
{
    auto data = "--boundary\r\nContent-type: text/plain\r\n\r\n"
        "ABCDEF"
        "\r\n--boundary\r\nContent-type: text/html\r\n\r\n"
        "<html></html>"
        "\r\n--boundary"_span8;

    auto nextData = "--\r\n"_span8;

    MultipartHandleClient client;

    auto curlResponse = createCurlResponse();
    auto handle = CurlMultipartHandle::createIfNeeded(client, curlResponse);

    handle->didReceiveMessage(byteCast<uint8_t>(data));
    EXPECT_EQ(client.headers().size(), 1);
    EXPECT_TRUE(client.headers().at(0) == "Content-type: text/plain\r\n"_s);
    client.clear();

    handle->completeHeaderProcessing();
    EXPECT_TRUE(spanHasPrefix(client.data().span(), "ABCDEF"_span));
    EXPECT_EQ(client.headers().size(), 1);
    EXPECT_TRUE(client.headers().at(0) == "Content-type: text/html\r\n"_s);
    client.clear();

    handle->completeHeaderProcessing();
    // Retain "Initial CRLF + (boundary - 1)" bytes
    EXPECT_TRUE(spanHasPrefix(client.data().span(), "<h"_span));
    EXPECT_TRUE(!client.complete());

    handle->didReceiveMessage(byteCast<uint8_t>(nextData));
    EXPECT_TRUE(spanHasPrefix(client.data().span(), "<html></html>"_span));

    handle->didCompleteMessage();
    EXPECT_TRUE(client.complete());
}

TEST(CurlMultipartHandleTests, DivideTransportPadding)
{
    auto data = "--boundary  \r\nContent-type: text/plain\r\n\r\n"
        "ABCDEF"
        "\r\n--boundary      "_span8;

    auto nextData =
        "  \r\nContent-type: text/html\r\n\r\n"
        "<html></html>"
        "\r\n--boundary--        \r\n"_span8;

    MultipartHandleClient client;

    auto curlResponse = createCurlResponse();
    auto handle = CurlMultipartHandle::createIfNeeded(client, curlResponse);

    handle->didReceiveMessage(byteCast<uint8_t>(data));
    EXPECT_EQ(client.headers().size(), 1);
    EXPECT_TRUE(client.headers().at(0) == "Content-type: text/plain\r\n"_s);
    client.clear();

    handle->completeHeaderProcessing();
    EXPECT_EQ(client.headers().size(), 0);
    EXPECT_TRUE(spanHasPrefix(client.data().span(), "ABCDEF"_span));

    handle->didReceiveMessage(byteCast<uint8_t>(nextData));
    EXPECT_EQ(client.headers().size(), 1);
    EXPECT_TRUE(client.headers().at(0) == "Content-type: text/html\r\n"_s);
    client.clear();

    handle->completeHeaderProcessing();
    EXPECT_TRUE(spanHasPrefix(client.data().span(), "<html></html>"_span));
    EXPECT_TRUE(!client.complete());

    handle->didCompleteMessage();
    EXPECT_TRUE(client.complete());
}

TEST(CurlMultipartHandleTests, DivideHeader)
{
    auto data = "--boundary\r\nContent-type: text/plain\r\n\r\n"
        "ABCDEF"
        "\r\n--boundary\r\nContent-type: t"_span8;

    auto nextData = "ext/html\r\n\r\n"
        "<html></html>"
        "\r\n--boundary--\r\n"_span8;

    MultipartHandleClient client;

    auto curlResponse = createCurlResponse();
    auto handle = CurlMultipartHandle::createIfNeeded(client, curlResponse);

    handle->didReceiveMessage(byteCast<uint8_t>(data));
    EXPECT_EQ(client.headers().size(), 1);
    EXPECT_TRUE(client.headers().at(0) == "Content-type: text/plain\r\n"_s);
    client.clear();

    handle->completeHeaderProcessing();
    EXPECT_TRUE(spanHasPrefix(client.data().span(), "ABCDEF"_span));
    EXPECT_EQ(client.headers().size(), 0);

    handle->didReceiveMessage(byteCast<uint8_t>(nextData));
    EXPECT_EQ(client.headers().size(), 1);
    EXPECT_TRUE(client.headers().at(0) == "Content-type: text/html\r\n"_s);
    client.clear();

    handle->completeHeaderProcessing();
    EXPECT_TRUE(spanHasPrefix(client.data().span(), "<html></html>"_span));
    EXPECT_TRUE(!client.complete());

    handle->didCompleteMessage();
    EXPECT_TRUE(client.complete());
}

TEST(CurlMultipartHandleTests, DivideBody)
{
    auto data = "--boundary\r\nContent-type: text/plain\r\n\r\n"
        "ABC"_span8;

    auto secondData = "DEF"
        "\r\n--boundary\r\nContent-type: text/html\r\n\r\n"
        "<h"_span8;

    auto lastData = "tml></html>"
        "\r\n--boundary--\r\n"_span8;

    MultipartHandleClient client;

    auto curlResponse = createCurlResponse();
    auto handle = CurlMultipartHandle::createIfNeeded(client, curlResponse);

    handle->didReceiveMessage(byteCast<uint8_t>(data));
    EXPECT_EQ(client.headers().size(), 1);
    EXPECT_TRUE(client.headers().at(0) == "Content-type: text/plain\r\n"_s);
    client.clear();

    handle->completeHeaderProcessing();
    EXPECT_EQ(client.data().size(), 0);

    handle->didReceiveMessage(byteCast<uint8_t>(secondData));
    EXPECT_TRUE(spanHasPrefix(client.data().span(), "ABCDEF"_span));
    EXPECT_EQ(client.headers().size(), 1);
    EXPECT_TRUE(client.headers().at(0) == "Content-type: text/html\r\n"_s);
    client.clear();

    handle->completeHeaderProcessing();
    EXPECT_EQ(client.data().size(), 0);

    handle->didReceiveMessage(byteCast<uint8_t>(lastData));
    EXPECT_TRUE(spanHasPrefix(client.data().span(), "<html></html>"_span));
    EXPECT_TRUE(!client.complete());

    handle->didCompleteMessage();
    EXPECT_TRUE(client.complete());
}

TEST(CurlMultipartHandleTests, CompleteWhileHeaderProcessing)
{
    auto data = "--boundary\r\nContent-type: text/plain\r\n\r\n"
        "ABC"_span8;

    auto secondData = "DEF"
        "\r\n--boundary\r\nContent-type: text/html\r\n\r\n"
        "<h"_span8;

    auto lastData = "tml></html>"_span8;

    MultipartHandleClient client;

    auto curlResponse = createCurlResponse();
    auto handle = CurlMultipartHandle::createIfNeeded(client, curlResponse);

    handle->didReceiveMessage(byteCast<uint8_t>(data));
    EXPECT_EQ(client.headers().size(), 1);
    EXPECT_TRUE(client.headers().at(0) == "Content-type: text/plain\r\n"_s);
    EXPECT_EQ(client.data().size(), 0);
    client.clear();

    handle->didReceiveMessage(byteCast<uint8_t>(secondData));
    EXPECT_EQ(client.headers().size(), 0);
    EXPECT_EQ(client.data().size(), 0);

    handle->didReceiveMessage(byteCast<uint8_t>(lastData));
    EXPECT_EQ(client.headers().size(), 0);
    EXPECT_EQ(client.data().size(), 0);

    handle->didCompleteMessage();
    EXPECT_EQ(client.headers().size(), 0);
    EXPECT_EQ(client.data().size(), 0);
    EXPECT_TRUE(!client.complete());

    handle->completeHeaderProcessing();
    EXPECT_TRUE(spanHasPrefix(client.data().span(), "ABCDEF"_span));
    EXPECT_EQ(client.headers().size(), 1);
    EXPECT_TRUE(client.headers().at(0) == "Content-type: text/html\r\n"_s);
    EXPECT_TRUE(!client.complete());
    client.clear();

    handle->completeHeaderProcessing();
    EXPECT_TRUE(spanHasPrefix(client.data().span(), "<html></html>"_span));
    EXPECT_TRUE(client.complete());
}

TEST(CurlMultipartHandleTests, MaxHeaderSize)
{
    Vector<uint8_t> data;
    data.append("--boundary\r\n"_span8);

    for (auto i = 0; i < 300 * 1024 - 4; i++)
        data.append('a');

    data.append("\r\n\r\n"_span8);
    data.append("\r\n--boundary\r\n"_span8);

    for (auto i = 0; i < 300 * 1024 - 3; i++)
        data.append('a');

    data.append("\r\n\r\n"_span8);

    MultipartHandleClient client;

    auto curlResponse = createCurlResponse();
    auto handle = CurlMultipartHandle::createIfNeeded(client, curlResponse);

    handle->didReceiveMessage(data.span());
    handle->didCompleteMessage();
    EXPECT_FALSE(handle->hasError());

    handle->completeHeaderProcessing();
    EXPECT_TRUE(handle->hasError());
}

// The parser's buffer keeps consumed bytes behind a read offset and removes them before an append once there are 32 KB
// of them. After the part's headers the buffer is empty; a body of 32 KB + 11 + delta bytes is flushed but for the
// 11 bytes ("--boundary" and one) it keeps, which puts the read offset at 32 KB + delta before the next append.
static void checkBodyAcrossCompactionThreshold(int delta)
{
    constexpr size_t compactionThreshold = 32 * 1024;
    constexpr size_t retainedTail = 11;

    MultipartHandleClient client;
    auto curlResponse = createCurlResponse();
    auto handle = CurlMultipartHandle::createIfNeeded(client, curlResponse);

    handle->didReceiveMessage(byteCast<uint8_t>("--boundary\r\nContent-type: text/plain\r\n\r\n"_span8));
    EXPECT_EQ(client.headers().size(), 1u);
    client.clear();
    handle->completeHeaderProcessing();

    Vector<uint8_t> body;
    for (size_t i = 0; i < compactionThreshold + retainedTail + delta; i++)
        body.append('a' + i % 26);
    handle->didReceiveMessage(body.span());
    EXPECT_EQ(client.data().size(), body.size() - retainedTail);

    Vector<uint8_t> more;
    for (size_t i = 0; i < 100; i++)
        more.append('A' + i % 26);
    handle->didReceiveMessage(more.span());

    handle->didReceiveMessage(byteCast<uint8_t>("\r\n--boundary--\r\n"_span8));
    handle->didCompleteMessage();

    Vector<uint8_t> expected;
    expected.append(body.span());
    expected.append(more.span());
    EXPECT_FALSE(handle->hasError());
    EXPECT_TRUE(client.complete());
    EXPECT_TRUE(client.data() == expected);
}

TEST(CurlMultipartHandleTests, CompactionThresholdMinusOne)
{
    checkBodyAcrossCompactionThreshold(-1);
}

TEST(CurlMultipartHandleTests, CompactionThreshold)
{
    checkBodyAcrossCompactionThreshold(0);
}

TEST(CurlMultipartHandleTests, CompactionThresholdPlusOne)
{
    checkBodyAcrossCompactionThreshold(1);
}

// A header block of 32 KB + delta bytes, its terminator included: the buffer starts with 32 KB and grows past it.
static void checkHeaderBlockAroundInitialCapacity(int delta)
{
    constexpr size_t initialCapacity = 32 * 1024;
    auto prefix = "x-long: "_span8;
    auto terminator = "\r\n\r\n"_span8;

    Vector<uint8_t> data;
    data.append("--boundary\r\n"_span8);
    Vector<uint8_t> header;
    header.append(prefix);
    while (header.size() < initialCapacity + delta - terminator.size())
        header.append('v');
    data.append(header.span());
    data.append(terminator);

    MultipartHandleClient client;
    auto curlResponse = createCurlResponse();
    auto handle = CurlMultipartHandle::createIfNeeded(client, curlResponse);

    // The block arrives in pieces of 1000 bytes, so it is in the buffer across several appends.
    for (size_t offset = 0; offset < data.size(); offset += 1000)
        handle->didReceiveMessage(data.subspan(offset, std::min<size_t>(1000, data.size() - offset)));

    EXPECT_FALSE(handle->hasError());
    ASSERT_EQ(client.headers().size(), 1u);
    EXPECT_EQ(client.headers().at(0).length(), header.size() + 2);
}

TEST(CurlMultipartHandleTests, HeaderBlockInitialCapacityMinusOne)
{
    checkHeaderBlockAroundInitialCapacity(-1);
}

TEST(CurlMultipartHandleTests, HeaderBlockInitialCapacity)
{
    checkHeaderBlockAroundInitialCapacity(0);
}

TEST(CurlMultipartHandleTests, HeaderBlockInitialCapacityPlusOne)
{
    checkHeaderBlockAroundInitialCapacity(1);
}

// Pieces around curl's CURL_MAX_WRITE_SIZE (16 KB), and larger, as a fake transfer may give them.
static void checkBodyInPiecesOf(size_t pieceSize)
{
    Vector<uint8_t> body;
    for (size_t i = 0; i < 3 * pieceSize + 7; i++)
        body.append('a' + i % 26);

    Vector<uint8_t> data;
    data.append("--boundary\r\nContent-type: text/plain\r\n\r\n"_span8);
    data.append(body.span());
    data.append("\r\n--boundary--\r\n"_span8);

    MultipartHandleClient client;
    auto curlResponse = createCurlResponse();
    auto handle = CurlMultipartHandle::createIfNeeded(client, curlResponse);

    for (size_t offset = 0; offset < data.size(); offset += pieceSize) {
        handle->didReceiveMessage(data.subspan(offset, std::min(pieceSize, data.size() - offset)));
        if (client.headers().size()) {
            client.clearHeaders();
            handle->completeHeaderProcessing();
        }
    }
    handle->didCompleteMessage();

    EXPECT_FALSE(handle->hasError());
    EXPECT_TRUE(client.complete());
    EXPECT_TRUE(client.data() == body);
}

TEST(CurlMultipartHandleTests, Pieces16383)
{
    checkBodyInPiecesOf(16383);
}

TEST(CurlMultipartHandleTests, Pieces16384)
{
    checkBodyInPiecesOf(16384);
}

TEST(CurlMultipartHandleTests, Pieces16385)
{
    checkBodyInPiecesOf(16385);
}

TEST(CurlMultipartHandleTests, Pieces65536)
{
    checkBodyInPiecesOf(65536);
}

}

}

#endif // USE(CURL)
