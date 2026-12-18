/*

Copyright (C) 2016-2017 Apple Inc. All rights reserved.

Redistribution and use in source and binary forms, with or without
modification, are permitted provided that the following conditions
are met:
1.  Redistributions of source code must retain the above copyright
    notice, this list of conditions and the following disclaimer.
2.  Redistributions in binary form must reproduce the above copyright
    notice, this list of conditions and the following disclaimer in the
    documentation and/or other materials provided with the distribution.

THIS SOFTWARE IS PROVIDED BY APPLE INC. AND ITS CONTRIBUTORS ``AS IS'' AND ANY
EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE IMPLIED
WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR PURPOSE ARE
DISCLAIMED. IN NO EVENT SHALL APPLE INC. OR ITS CONTRIBUTORS BE LIABLE FOR ANY
DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES
(INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES;
LOSS OF USE, DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON
ANY THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT
(INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE OF THIS
SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.

*/

#pragma once

#include <WebCore/Exception.h>
#include <wtf/CrossThreadCopier.h>
#include <wtf/SwiftBridging.h>

namespace WebCore {

#ifdef __swift__
// Swift only: an allowlist, so a pointer-like type under a qualifier nobody foresaw fails closed.
template<typename U> inline constexpr bool IsAllowedResultForSwift = std::is_arithmetic_v<U> || std::is_enum_v<U>
    || std::is_class_v<U> || std::is_union_v<U>;
#endif

// ~Sendable: the value is often a Ref, whose count is not atomic. The release functions are unsafe in Swift:
// they move the value out, so a second call, or releaseException() on a value, reads a moved-from or
// inactive member, which only debug builds assert against.
template<typename T> class __attribute__((swift_attr("~Sendable"))) ExceptionOr {
#ifdef __swift__
    static_assert(IsAllowedResultForSwift<T>, "the result would hold an object it does not keep alive");
#endif
public:
    using ReturnType = T;

    ExceptionOr(Exception&&);
    ExceptionOr(ReturnType&&);
    template<typename OtherType>
        requires std::is_scalar_v<OtherType> && std::convertible_to<OtherType, ReturnType>
    ExceptionOr(const OtherType&);


    bool hasException() const;
    const Exception& exception() const LIFETIME_BOUND;
    SWIFT_UNSAFE Exception releaseException();
    SWIFT_UNSAFE const ReturnType& returnValue() const LIFETIME_BOUND;
    SWIFT_UNSAFE ReturnType releaseReturnValue();
    ExceptionOr<T> isolatedCopy() const;
    
private:
    std::expected<ReturnType, Exception> m_value;
#if ASSERT_ENABLED
    bool m_wasReleased { false };
#endif
};

#ifdef __swift__
template<typename T> class __attribute__((swift_attr("~Sendable"))) __attribute__((swift_attr("unsafe"))) ExceptionOr<T*> {
public:
    using ReturnType = T*;

    ExceptionOr(Exception&& exception)
        : m_value(makeUnexpected(WTF::move(exception)))
    {
    }
    ExceptionOr(ReturnType&& returnValue)
        : m_value(WTF::move(returnValue))
    {
    }

    bool hasException() const { return !m_value.has_value(); }
    const Exception& exception() const LIFETIME_BOUND
    {
        ASSERT(!m_wasReleased);
        return m_value.error();
    }
    SWIFT_UNSAFE Exception releaseException()
    {
        ASSERT(!std::exchange(m_wasReleased, true));
        return WTF::move(m_value.error());
    }
    SWIFT_UNSAFE ReturnType releaseReturnValue()
    {
        ASSERT(!std::exchange(m_wasReleased, true));
        return WTF::move(m_value.value());
    }

private:
    std::expected<ReturnType, Exception> m_value;
#if ASSERT_ENABLED
    bool m_wasReleased { false };
#endif
};

static_assert(sizeof(ExceptionOr<void*>) == sizeof(ExceptionOr<uintptr_t>) && alignof(ExceptionOr<void*>) == alignof(ExceptionOr<uintptr_t>),
    "ExceptionOr<T*> for Swift must have the members of the primary template");
#endif

template<typename T> class __attribute__((swift_attr("~Sendable"))) __attribute__((swift_attr("unsafe"))) ExceptionOr<T&> {
public:
    using ReturnType = T&;
    using ReturnReferenceType = T;

    ExceptionOr(Exception&&);
    ExceptionOr(ReturnReferenceType&);

    bool hasException() const;
    const Exception& exception() const LIFETIME_BOUND;
    SWIFT_UNSAFE Exception releaseException();
    SWIFT_UNSAFE const ReturnReferenceType& returnValue() const LIFETIME_BOUND;
    SWIFT_UNSAFE ReturnReferenceType& releaseReturnValue();
    
private:
    ExceptionOr<ReturnReferenceType*> m_value;
};

template<> class __attribute__((swift_attr("~Sendable"))) ExceptionOr<void> {
public:
    using ReturnType = void;

    ExceptionOr(Exception&&);
    ExceptionOr() = default;

    bool hasException() const;
    const Exception& exception() const LIFETIME_BOUND;
    SWIFT_UNSAFE Exception releaseException();
    ExceptionOr<void> isolatedCopy() const;

private:
    std::expected<void, Exception> m_value;
#if ASSERT_ENABLED
    bool m_wasReleased { false };
#endif
};

template<typename ReturnType> inline ExceptionOr<ReturnType>::ExceptionOr(Exception&& exception)
    : m_value(makeUnexpected(WTF::move(exception)))
{
}

template<typename ReturnType> inline ExceptionOr<ReturnType>::ExceptionOr(ReturnType&& returnValue)
    : m_value(WTF::move(returnValue))
{
}

template<typename ReturnType>
template<typename OtherType>
    requires std::is_scalar_v<OtherType> && std::convertible_to<OtherType, ReturnType>
inline ExceptionOr<ReturnType>::ExceptionOr(const OtherType& returnValue)
    : m_value(static_cast<ReturnType>(returnValue))
{
}

template<typename ReturnType> inline bool ExceptionOr<ReturnType>::hasException() const
{
    return !m_value.has_value();
}

template<typename ReturnType> inline const Exception& ExceptionOr<ReturnType>::exception() const
{
    ASSERT(!m_wasReleased);
    return m_value.error();
}

template<typename ReturnType> inline Exception ExceptionOr<ReturnType>::releaseException()
{
    ASSERT(!std::exchange(m_wasReleased, true));
    return WTF::move(m_value.error());
}

template<typename ReturnType> inline const ReturnType& ExceptionOr<ReturnType>::returnValue() const
{
    ASSERT(!m_wasReleased);
    return m_value.value();
}

template<typename ReturnType> inline ReturnType ExceptionOr<ReturnType>::releaseReturnValue()
{
    ASSERT(!std::exchange(m_wasReleased, true));
    return WTF::move(m_value.value());
}

template<typename ReturnReferenceType> inline ExceptionOr<ReturnReferenceType&>::ExceptionOr(Exception&& exception)
    : m_value(WTF::move(exception))
{
}

template<typename ReturnReferenceType> inline ExceptionOr<ReturnReferenceType&>::ExceptionOr(ReturnReferenceType& returnValue)
    : m_value(&returnValue)
{
#ifdef __swift__
    static_assert(!std::is_reference_v<ReturnType>, "the result would hold an object it does not keep alive");
#endif
}

template<typename ReturnReferenceType> inline bool ExceptionOr<ReturnReferenceType&>::hasException() const
{
    return m_value.hasException();
}

template<typename ReturnReferenceType> inline const Exception& ExceptionOr<ReturnReferenceType&>::exception() const
{
    return m_value.exception();
}

template<typename ReturnReferenceType> inline Exception ExceptionOr<ReturnReferenceType&>::releaseException()
{
    return m_value.releaseException();
}

template<typename ReturnReferenceType> inline const ReturnReferenceType& ExceptionOr<ReturnReferenceType&>::returnValue() const
{
#ifdef __swift__
    static_assert(!std::is_reference_v<ReturnType>, "the result would hold an object it does not keep alive");
#endif
    return *m_value.returnValue();
}

template<typename ReturnReferenceType> inline ReturnReferenceType& ExceptionOr<ReturnReferenceType&>::releaseReturnValue()
{
    return *m_value.releaseReturnValue();
}

inline ExceptionOr<void>::ExceptionOr(Exception&& exception)
    : m_value(makeUnexpected(WTF::move(exception)))
{
}

inline bool ExceptionOr<void>::hasException() const
{
    return !m_value.has_value();
}

inline const Exception& ExceptionOr<void>::exception() const
{
    ASSERT(!m_wasReleased);
    return m_value.error();
}

inline Exception ExceptionOr<void>::releaseException()
{
    ASSERT(!std::exchange(m_wasReleased, true));
    return WTF::move(m_value.error());
}

template <typename T> inline constexpr bool IsExceptionOr = WTF::IsTemplate<std::decay_t<T>, ExceptionOr>::value;

template <typename T, bool isExceptionOr = IsExceptionOr<T>> struct TypeOrExceptionOrUnderlyingTypeImpl;
template <typename T> struct TypeOrExceptionOrUnderlyingTypeImpl<T, true> { using Type = typename T::ReturnType; };
template <typename T> struct TypeOrExceptionOrUnderlyingTypeImpl<T, false> { using Type = T; };
template <typename T> using TypeOrExceptionOrUnderlyingType = typename TypeOrExceptionOrUnderlyingTypeImpl<T>::Type;

}

namespace WTF {
template<typename T> struct CrossThreadCopierBase<false, false, WebCore::ExceptionOr<T> > {
    using Type = WebCore::ExceptionOr<T>;
    static constexpr bool IsNeeded = true;
    static Type copy(const Type& source)
    {
        if (source.hasException())
            return crossThreadCopy(source.exception());
        return crossThreadCopy(source.returnValue());
    }
    static Type copy(Type&& source)
    {
        if (source.hasException())
            return crossThreadCopy(source.releaseException());
        return crossThreadCopy(source.releaseReturnValue());
    }
};

template<> struct CrossThreadCopierBase<false, false, WebCore::ExceptionOr<void> > {
    using Type = WebCore::ExceptionOr<void>;
    static constexpr bool IsNeeded = true;
    static Type copy(const Type& source)
    {
        if (source.hasException())
            return crossThreadCopy(source.exception());
        return { };
    }
    static Type copy(Type&& source)
    {
        if (source.hasException())
            return crossThreadCopy(source.releaseException());
        return { };
    }
};

}

namespace WebCore {

template<typename T> inline ExceptionOr<T> ExceptionOr<T>::isolatedCopy() const
{
    return WTF::crossThreadCopy(*this);
}

inline ExceptionOr<void> ExceptionOr<void>::isolatedCopy() const
{
    return WTF::crossThreadCopy(*this);
}

}
