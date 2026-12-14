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

#pragma once

// What the curl back end's multipart and cookie parsers (CurlMultipartHandle.swift, CookieUtil.swift) need from C++
// that Swift cannot spell itself: the types they exchange with their C++ callers, and by-value forms of the calls that
// take a StringView or a std::optional.

#include "Cookie.h"
#include "ParsedContentType.h"
#include <optional>
#include <span>
#include <wtf/URL.h>
#include <wtf/Vector.h>
#include <wtf/WallTime.h>
#include <wtf/text/WTFString.h>

namespace WebCore {

using CurlMultipartHeaderVector = Vector<String>;

// One of a multipart parser's client calls, which the parser queues for CurlMultipartHandle's C++ client: the parser's
// client is a Swift protocol (CurlMultipartParserClient), and the C++ handle takes the queued calls after each of its
// calls into the parser. Kind::None is an empty queue.
struct CurlMultipartEvent {
    enum class Kind : uint8_t { None, Header, Data, Complete };

    Kind kind { Kind::None };
    Vector<String> headers;
    Vector<uint8_t> data;
};

inline CurlMultipartEvent curlMultipartHeaderEvent(const CurlMultipartHeaderVector& headers) { return { CurlMultipartEvent::Kind::Header, headers, { } }; }
inline CurlMultipartEvent curlMultipartDataEvent(std::span<const uint8_t> data NOESCAPE) { return { CurlMultipartEvent::Kind::Data, { }, Vector<uint8_t> { data } }; }
inline CurlMultipartEvent curlMultipartCompleteEvent() { return { CurlMultipartEvent::Kind::Complete, { }, { } }; }

// A parsed cookie, or none: the Swift returns this, and CookieUtil::parseCookieHeader's std::optional is made from it.
struct CurlParsedCookie {
    Cookie cookie;
    bool isValid { false };
};

// ParsedContentType::create's result as the multipart Swift reads it: a std::optional of a move-only type is not a
// CxxOptional. The MIME type and the named parameter's value; isValid is false where the value does not parse.
struct CurlParsedContentType {
    bool isValid { false };
    String mimeType;
    String parameter;
};

inline CurlParsedContentType curlParseContentType(const String& value, const String& parameterName)
{
    auto contentType = ParsedContentType::create(value);
    if (!contentType)
        return { };
    return { true, contentType->mimeType(), contentType->parameterValueForName(parameterName) };
}

inline bool curlCookieHostIsIPAddress(const String& host) { return URL::hostIsIPAddress(host); }
inline double curlCookieWallTimeNowSeconds() { return WallTime::now().secondsSinceEpoch().value(); }
inline std::optional<double> curlCookieExpires(double milliseconds) { return milliseconds; }
inline std::optional<double> curlCookieNoExpires() { return std::nullopt; }

} // namespace WebCore
