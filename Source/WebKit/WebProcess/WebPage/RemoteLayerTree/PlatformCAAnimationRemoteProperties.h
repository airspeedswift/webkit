/*
 * Copyright (C) 2014-2023 Apple Inc. All rights reserved.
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
 * THIS SOFTWARE IS PROVIDED BY APPLE INC. ``AS IS'' AND ANY
 * EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE
 * IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR
 * PURPOSE ARE DISCLAIMED.  IN NO EVENT SHALL APPLE INC. OR
 * CONTRIBUTORS BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL,
 * EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT LIMITED TO,
 * PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF USE, DATA, OR
 * PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON ANY THEORY
 * OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT
 * (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE
 * OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
 */

#pragma once

#include <WebCore/PlatformCAAnimation.h>
#include <WebCore/TimingFunction.h>
#include <wtf/Forward.h>
#include <wtf/SwiftBridging.h>

namespace WebKit {

// SWIFT_ESCAPABLE holds only while every member owns what it holds.
struct SWIFT_ESCAPABLE PlatformCAAnimationRemoteProperties {
    String keyPath;
    WebCore::PlatformCAAnimation::AnimationType animationType { WebCore::PlatformCAAnimation::AnimationType::Basic };

    CFTimeInterval beginTime { 0 };
    double duration { 0 };
    double timeOffset { 0 };
    float repeatCount { 1 };
    float speed { 1 };

    WebCore::PlatformCAAnimation::FillModeType fillMode { WebCore::PlatformCAAnimation::FillModeType::NoFillMode };
    WebCore::PlatformCAAnimation::ValueFunctionType valueFunction { WebCore::PlatformCAAnimation::ValueFunctionType::NoValueFunction };
    RefPtr<WebCore::TimingFunction> timingFunction;

    bool autoReverses { false };
    bool removedOnCompletion { true };
    bool additive { false };
    bool reverseTimingFunctions { false };
    bool hasExplicitBeginTime { false };

    // For basic animations, these vectors have two entries. For keyframe animations, two or more.
    // timingFunctions has n-1 entries.
    using KeyframeValue = Variant<float, WebCore::Color, WebCore::FloatPoint3D, WebCore::TransformationMatrix, Ref<WebCore::FilterOperation>>;
    Vector<KeyframeValue> keyValues;
    Vector<float> keyTimes;
    Vector<Ref<WebCore::TimingFunction>> timingFunctions;

    Vector<PlatformCAAnimationRemoteProperties> animations;

    // The TextStream text of the animation at the given indent (PlatformCAAnimationRemote.swift).
    static String describe(PlatformCAAnimationRemoteProperties, int indent);

    // Swift has no form of a Variant: the animation builder reads a key value by the alternative it holds.
    std::optional<float> keyValueNumberForSwift(size_t index) const { return keyValueForSwift<float>(index); }
    std::optional<WebCore::Color> keyValueColorForSwift(size_t index) const { return keyValueForSwift<WebCore::Color>(index); }
    std::optional<WebCore::FloatPoint3D> keyValuePointForSwift(size_t index) const { return keyValueForSwift<WebCore::FloatPoint3D>(index); }
    std::optional<WebCore::TransformationMatrix> keyValueTransformForSwift(size_t index) const { return keyValueForSwift<WebCore::TransformationMatrix>(index); }
    // Nor can it make one: Swift sets a basic animation's from (0) or to (1) value through these.
    void setKeyValueForSwift(size_t index, float value) { keyValues[index] = KeyframeValue { value }; }
    void setKeyValueForSwift(size_t index, WebCore::TransformationMatrix value) { keyValues[index] = KeyframeValue { value }; }
    void setKeyValueForSwift(size_t index, WebCore::FloatPoint3D value) { keyValues[index] = KeyframeValue { value }; }
    void setKeyValueForSwift(size_t index, WebCore::Color value) { keyValues[index] = KeyframeValue { WTF::move(value) }; }
    void setKeyValueForSwift(size_t index, const WebCore::FilterOperation& operation) { keyValues[index] = KeyframeValue { operation.clone() }; }
    RefPtr<WebCore::FilterOperation> keyValueFilterForSwift(size_t index) const
    {
        auto* filter = std::get_if<Ref<WebCore::FilterOperation>>(&keyValues[index]);
        return filter ? filter->ptr() : nullptr;
    }

private:
    template<typename T> std::optional<T> keyValueForSwift(size_t index) const
    {
        auto* value = std::get_if<T>(&keyValues[index]);
        return value ? std::optional<T> { *value } : std::nullopt;
    }
};

// The colour's 8-bit sRGB components, packed red first: its conversion is a template Swift cannot instantiate.
inline uint32_t packedSRGBAForSwift(const WebCore::Color& color) { return WebCore::PackedColor::RGBA { color.toColorTypeLossy<WebCore::SRGBA<uint8_t>>().resolved() }.value; }

} // namespace WebKit
