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

#pragma once

#include "CurlMultipartHandleClient.h"
#include <span>
#include <wtf/CheckedRef.h>
#include <wtf/Forward.h>
#include <wtf/SwiftBridging.h>
#include <wtf/TZoneMalloc.h>

namespace WebCore {

class CurlResponse;
struct CurlMultipartHandleSwiftParser;

// The C++ callers' handle on a multipart/x-mixed-replace parser, whose state and logic are Swift's
// (CurlMultipartParser, CurlMultipartHandle.swift). Each member forwards to it, then makes the client calls the parser
// queued.
class SWIFT_PRIVATE_FILEID("WebCore/CurlMultipartHandle.swift") CurlMultipartHandle {
    WTF_MAKE_TZONE_ALLOCATED(CurlMultipartHandle);
public:
    WEBCORE_EXPORT static std::unique_ptr<CurlMultipartHandle> createIfNeeded(CurlMultipartHandleClient&, const CurlResponse&);

    CurlMultipartHandle(CurlMultipartHandleClient&, std::unique_ptr<CurlMultipartHandleSwiftParser>&&);
    WEBCORE_EXPORT ~CurlMultipartHandle();

    WEBCORE_EXPORT void didReceiveMessage(std::span<const uint8_t>);
    WEBCORE_EXPORT void didCompleteMessage();

    WEBCORE_EXPORT void completeHeaderProcessing();

    WEBCORE_EXPORT bool completed() const;
    WEBCORE_EXPORT bool hasError() const;

private:
    void dispatchEvents();

    const CheckedRef<CurlMultipartHandleClient> m_client;
    const std::unique_ptr<CurlMultipartHandleSwiftParser> m_parser;
};

} // namespace WebCore
