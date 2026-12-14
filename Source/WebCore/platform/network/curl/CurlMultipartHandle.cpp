/*
 * Copyright (C) 2013 University of Szeged
 * Copyright (C) 2018 Sony Interactive Entertainment Inc.
 * All rights reserved.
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
 * THIS SOFTWARE IS PROVIDED BY UNIVERSITY OF SZEGED ``AS IS'' AND ANY
 * EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE
 * IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR
 * PURPOSE ARE DISCLAIMED.  IN NO EVENT SHALL UNIVERSITY OF SZEGED OR
 * CONTRIBUTORS BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL,
 * EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT LIMITED TO,
 * PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF USE, DATA, OR
 * PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON ANY THEORY
 * OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT
 * (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE
 * OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
 */

#include "config.h"
#include "CurlMultipartHandle.h"

#if USE(CURL)

#include "CurlMultipartHandleClient.h"
#include "CurlResponse.h"
#include "WebCore-Swift.h"
#include <wtf/TZoneMallocInlines.h>

namespace WebCore {

struct CurlMultipartHandleSwiftParser {
    WTF_MAKE_STRUCT_TZONE_ALLOCATED(CurlMultipartHandleSwiftParser);

    explicit CurlMultipartHandleSwiftParser(String&& boundary)
        : parser(CurlMultipartParser::init(WTF::move(boundary)))
    {
    }

    CurlMultipartParser parser;
};

WTF_MAKE_STRUCT_TZONE_ALLOCATED_IMPL(CurlMultipartHandleSwiftParser);
WTF_MAKE_TZONE_ALLOCATED_IMPL(CurlMultipartHandle);

std::unique_ptr<CurlMultipartHandle> CurlMultipartHandle::createIfNeeded(CurlMultipartHandleClient& client, const CurlResponse& response)
{
    auto boundary = curlMultipartBoundaryForResponse(response.headers);
    if (boundary.isNull())
        return nullptr;
    return makeUnique<CurlMultipartHandle>(client, makeUnique<CurlMultipartHandleSwiftParser>(WTF::move(boundary)));
}

CurlMultipartHandle::CurlMultipartHandle(CurlMultipartHandleClient& client, std::unique_ptr<CurlMultipartHandleSwiftParser>&& parser)
    : m_client(client)
    , m_parser(WTF::move(parser))
{
}

CurlMultipartHandle::~CurlMultipartHandle() = default;

void CurlMultipartHandle::dispatchEvents()
{
    while (true) {
        auto event = m_parser->parser.takeEvent();
        switch (event.kind) {
        case CurlMultipartEvent::Kind::None:
            return;
        case CurlMultipartEvent::Kind::Header:
            m_client->didReceiveHeaderFromMultipart(WTF::move(event.headers));
            break;
        case CurlMultipartEvent::Kind::Data:
            m_client->didReceiveDataFromMultipart(event.data.span());
            break;
        case CurlMultipartEvent::Kind::Complete:
            m_client->didCompleteFromMultipart();
            break;
        }
    }
}

void CurlMultipartHandle::didReceiveMessage(std::span<const uint8_t> receivedData)
{
    curlMultipartParserDidReceiveMessage(m_parser->parser, receivedData);
    dispatchEvents();
}

void CurlMultipartHandle::didCompleteMessage()
{
    m_parser->parser.didCompleteMessage();
    dispatchEvents();
}

void CurlMultipartHandle::completeHeaderProcessing()
{
    m_parser->parser.completeHeaderProcessing();
    dispatchEvents();
}

bool CurlMultipartHandle::completed() const
{
    return m_parser->parser.isCompleted();
}

bool CurlMultipartHandle::hasError() const
{
    return m_parser->parser.isInError();
}

} // namespace WebCore

#endif
