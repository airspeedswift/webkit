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

#include <WebCore/LocalNetworkAccess.h>
#include <WebCore/PrivateClickMeasurement.h>
#include <expected>
#include <optional>

namespace WebKit {

// Swift reads a std::expected's value and error only through value() and error(), which return references and so
// import as unsafe, and it does not deduce a function template's arguments from a std::expected. So each std::expected
// Swift reads has a name here and two functions that copy its value or its error out.

using LocalNetworkAccessCheckResult = std::expected<WebCore::LocalNetworkAccessRequirement, WebCore::ResourceError>;

inline std::optional<WebCore::LocalNetworkAccessRequirement> expectedValue(const LocalNetworkAccessCheckResult& result)
{
    if (!result)
        return std::nullopt;
    return *result;
}

inline std::optional<WebCore::ResourceError> expectedError(const LocalNetworkAccessCheckResult& result)
{
    if (result)
        return std::nullopt;
    return result.error();
}

using AttributionTriggerDataResult = std::expected<WebCore::PCM::AttributionTriggerData, String>;

inline std::optional<WebCore::PCM::AttributionTriggerData> expectedValue(const AttributionTriggerDataResult& result)
{
    if (!result)
        return std::nullopt;
    return *result;
}

inline std::optional<String> expectedError(const AttributionTriggerDataResult& result)
{
    if (result)
        return std::nullopt;
    return result.error();
}

} // namespace WebKit
