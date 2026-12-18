/*
 * Copyright (C) 2025 Apple Inc. All rights reserved.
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

#include <WebCore/ExceptionData.h>
#include <WebCore/ExceptionOr.h>
#include <WebCore/FetchRequestDestination.h>
#include <WebCore/FetchRequestMode.h>
#include <WebCore/HTTPParsers.h>
#include <WebCore/RouterSourceDict.h>
#include <WebCore/RouterSourceEnum.h>
#include <WebCore/RunningStatus.h>
#include <WebCore/URLPattern.h>
#include <WebCore/URLPatternInit.h>
#include <WebCore/URLPatternOptions.h>
#include <optional>
#include <wtf/CrossThreadCopier.h>
#include <wtf/Vector.h>
#include <wtf/text/WTFString.h>

namespace WebCore {

struct ServiceWorkerRoutePattern {
    WEBCORE_EXPORT static ServiceWorkerRoutePattern isolatedCopyOf(ServiceWorkerRoutePattern);
    ServiceWorkerRoutePattern isolatedCopy() && { return isolatedCopyOf(WTF::move(*this)); }
    ServiceWorkerRoutePattern isolatedCopy() const & { return isolatedCopyOf(*this); }

    // Swift cannot build URLPattern's input variant nor read its ExceptionOr result safely: compiling stays C++.
    inline bool matches(const URL&) const;

    using Component = String;

    bool shouldIgnoreCase { false };
    Component protocol;
    Component username;
    Component password;
    Component hostname;
    Component port;
    Component pathname;
    Component search;
    Component hash;
};

struct ServiceWorkerRouteCondition {
    WTF_DEPRECATED_MAKE_STRUCT_FAST_ALLOCATED(ServiceWorkerRouteCondition);

    ServiceWorkerRouteCondition isolatedCopy() &&
    {
        return std::as_const(*this).isolatedCopy();
    }

    ServiceWorkerRouteCondition isolatedCopy() const &
    {
        std::unique_ptr<ServiceWorkerRouteCondition> notConditionCopy;
        if (notCondition)
            notConditionCopy = makeUnique<ServiceWorkerRouteCondition>(notCondition->isolatedCopy());
        return {
            crossThreadCopy(urlPattern),
            crossThreadCopy(requestMethod),
            requestMode,
            requestDestination,
            runningStatus,
            crossThreadCopy(orConditions),
            WTF::move(notConditionCopy)
        };
    }

    ServiceWorkerRouteCondition copy() const
    {
        std::unique_ptr<ServiceWorkerRouteCondition> notConditionCopy;
        if (notCondition)
            notConditionCopy = makeUnique<ServiceWorkerRouteCondition>(notCondition->copy());

        return {
            urlPattern,
            requestMethod,
            requestMode,
            requestDestination,
            runningStatus,
            orConditions.map([](auto& condition) { return condition.copy(); }),
            WTF::move(notConditionCopy)
        };
    }

    // The not-condition, by reference so that a match does not copy it, through a subscript that asserts it is set.
    enum class NotConditionTag : uint8_t { Condition };
    bool hasNotCondition() const { return !!notCondition; }
    // Reading the pattern out of the optional would copy its eight strings per match.
    bool urlPatternMatches(const URL& url) const { return !urlPattern || urlPattern->matches(url); }
    const ServiceWorkerRouteCondition& operator[](NotConditionTag) const LIFETIME_BOUND { RELEASE_ASSERT(notCondition); return *notCondition; }
    ServiceWorkerRouteCondition& operator[](NotConditionTag) LIFETIME_BOUND { RELEASE_ASSERT(notCondition); return *notCondition; }

    // Swift's matches() reads the condition through these rather than its members: a Swift 6.5 compiler built with
    // assertions stops in its move-only checker on any member read of this non-copyable struct when it is built for
    // Windows ("Attempted to set out-of-bounds range!").
    size_t orConditionCount() const { return orConditions.size(); }
    const ServiceWorkerRouteCondition& operator[](size_t index) const LIFETIME_BOUND { return orConditions[index]; }
    ServiceWorkerRouteCondition& operator[](size_t index) LIFETIME_BOUND { return orConditions[index]; }
    bool requestMethodMatches(const String& method) const { return requestMethod.isNull() || requestMethod == method; }
    String requestMethodValue() const { return requestMethod; }
    void normalizeRequestMethod() { requestMethod = normalizeHTTPMethod(requestMethod); }
    inline std::optional<ExceptionData> validateURLPattern() const;
    std::optional<FetchRequestMode> requestModeValue() const { return requestMode; }
    std::optional<FetchRequestDestination> requestDestinationValue() const { return requestDestination; }
    std::optional<RunningStatus> runningStatusValue() const { return runningStatus; }

    std::optional<ServiceWorkerRoutePattern> urlPattern;
    String requestMethod;
    std::optional<FetchRequestMode> requestMode;
    std::optional<FetchRequestDestination> requestDestination;
    std::optional<RunningStatus> runningStatus;

    Vector<ServiceWorkerRouteCondition> orConditions;
    std::unique_ptr<ServiceWorkerRouteCondition> notCondition;
};

using RouterSource = Variant<RouterSourceDict, RouterSourceEnum>;

// Swift cannot construct a C++ Variant.
inline RouterSource makeRouterSource(RouterSourceEnum source) { return source; }

static inline RouterSource crossThreadCopyRouterSource(const RouterSource& source)
{
    return WTF::switchOn(source, [](const RouterSourceDict& dict) -> RouterSource {
        return dict.isolatedCopy();
    }, [](auto value) -> RouterSource {
        return value;
    });
}

struct ServiceWorkerRoute {
    ServiceWorkerRouteCondition condition;
    RouterSource source;

    ServiceWorkerRoute copy() const { return { condition.copy(), source }; }
    ServiceWorkerRoute isolatedCopy() &&
    {
        return std::as_const(*this).isolatedCopy();
    }
    ServiceWorkerRoute isolatedCopy() const &
    {
        return {
            condition.isolatedCopy(),
            crossThreadCopyRouterSource(source)
        };
    }
};

using OptionalExceptionData = std::optional<ExceptionData>;

static inline ExceptionOr<Ref<URLPattern>> compileRoutePattern(const ServiceWorkerRoutePattern& pattern)
{
    URLPatternInit init {
        .protocol = pattern.protocol,
        .username = pattern.username,
        .password = pattern.password,
        .hostname = pattern.hostname,
        .port = pattern.port,
        .pathname = pattern.pathname,
        .search = pattern.search,
        .hash = pattern.hash,
        .baseURL = { },
    };
    return URLPattern::createWithoutRegExpSupport(WTF::move(init), { }, { .ignoreCase = pattern.shouldIgnoreCase });
}

inline bool ServiceWorkerRoutePattern::matches(const URL& url) const
{
    auto maybePattern = compileRoutePattern(*this);
    if (maybePattern.hasException())
        return false;
    Ref pattern = maybePattern.releaseReturnValue();
    return pattern->testWithoutRegExp(url);
}

inline std::optional<ExceptionData> ServiceWorkerRouteCondition::validateURLPattern() const
{
    if (!urlPattern)
        return { };
    auto maybePattern = compileRoutePattern(*urlPattern);
    if (!maybePattern.hasException())
        return { };
    auto exception = maybePattern.releaseException();
    return ExceptionData { exception.code(), exception.releaseMessage() };
}

} // namespace WebCore
