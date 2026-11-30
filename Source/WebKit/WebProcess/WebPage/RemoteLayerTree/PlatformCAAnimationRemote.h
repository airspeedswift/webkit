/*
 * Copyright (C) 2014-2020 Apple Inc. All rights reserved.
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

#include "PlatformCAAnimationRemoteProperties.h"
#include <WebCore/PlatformCAAnimation.h>
#include <wtf/HashMap.h>
#include <wtf/HashSet.h>
#include <wtf/RetainPtr.h>

namespace WTF {
class TextStream;
};

OBJC_CLASS CALayer;
OBJC_CLASS CAAnimation;
OBJC_CLASS CAMediaTimingFunction;
OBJC_CLASS NSValue;

namespace WebKit {

class RemoteLayerTreeHost;

class SWIFT_PRIVATE_FILEID("WebKit/PlatformCAAnimationRemote.swift") PlatformCAAnimationRemote final : public WebCore::PlatformCAAnimation {
public:
    static Ref<PlatformCAAnimation> create(AnimationType, const String& keyPath);

    virtual ~PlatformCAAnimationRemote() = default;

    bool isPlatformCAAnimationRemote() const override { return true; }

    Ref<PlatformCAAnimation> copy() const override;

    String keyPath() const override;

    CFTimeInterval beginTime() const override;
    void setBeginTime(CFTimeInterval) override;

    CFTimeInterval duration() const override;
    void setDuration(CFTimeInterval) override;

    float speed() const override;
    void setSpeed(float) override;

    CFTimeInterval timeOffset() const override;
    void setTimeOffset(CFTimeInterval) override;

    float repeatCount() const override;
    void setRepeatCount(float) override;

    bool autoreverses() const override;
    void setAutoreverses(bool) override;

    FillModeType fillMode() const override;
    void setFillMode(FillModeType) override;

    void setTimingFunction(const WebCore::TimingFunction*, bool reverse = false) override;
    void copyTimingFunctionFrom(const WebCore::PlatformCAAnimation&) override;

    bool isRemovedOnCompletion() const override;
    void setRemovedOnCompletion(bool) override;

    bool isAdditive() const override;
    void setAdditive(bool) override;

    ValueFunctionType valueFunction() const override;
    void setValueFunction(ValueFunctionType) override;

    // Basic-animation properties.
    void setFromValue(float) override;
    void setFromValue(const WebCore::TransformationMatrix& value) override { setFromTransformByValue(value); }
    void setFromValue(const WebCore::FloatPoint3D& value) override { setFromPointByValue(value); }
    void setFromValue(const WebCore::Color& value) override { setFromColorByValue(value); }
    void setFromValue(const WebCore::FilterOperation&) override;
    void copyFromValueFrom(const WebCore::PlatformCAAnimation&) override;

    void setToValue(float) override;
    void setToValue(const WebCore::TransformationMatrix& value) override { setToTransformByValue(value); }
    void setToValue(const WebCore::FloatPoint3D& value) override { setToPointByValue(value); }
    void setToValue(const WebCore::Color& value) override { setToColorByValue(value); }
    void setToValue(const WebCore::FilterOperation&) override;
    void copyToValueFrom(const WebCore::PlatformCAAnimation&) override;

    // Keyframe-animation properties.
    void setValues(const Vector<float>&) override;
    void setValues(const Vector<WebCore::TransformationMatrix>&) override;
    void setValues(const Vector<WebCore::FloatPoint3D>&) override;
    void setValues(const Vector<WebCore::Color>&) override;
    void setValues(const Vector<Ref<WebCore::FilterOperation>>&) override;
    void copyValuesFrom(const WebCore::PlatformCAAnimation&) override;

    void setKeyTimes(const Vector<float>&) override;
    void copyKeyTimesFrom(const WebCore::PlatformCAAnimation&) override;

    void setTimingFunctions(const Vector<Ref<const WebCore::TimingFunction>>&, bool reverse) override;
    void copyTimingFunctionsFrom(const WebCore::PlatformCAAnimation&) override;

    // Animation group properties.
    void setAnimations(const Vector<Ref<PlatformCAAnimation>>&) final;
    void copyAnimationsFrom(const PlatformCAAnimation&) final;

    AnimationType animationType() const { return m_properties.animationType; }
    void setHasExplicitBeginTime(bool hasExplicitBeginTime) { m_properties.hasExplicitBeginTime = hasExplicitBeginTime; }
    bool hasExplicitBeginTime() const { return m_properties.hasExplicitBeginTime; }

    void didStart(CFTimeInterval beginTime) { m_properties.beginTime = beginTime; }

    using KeyframeValue = PlatformCAAnimationRemoteProperties::KeyframeValue;
    using Properties = PlatformCAAnimationRemoteProperties;

    const Properties& properties() const LIFETIME_BOUND { return m_properties; }

    typedef Vector<std::pair<String, Properties>> AnimationsList;

private:
    // Swift implements these, and the overrides above forward to them: a Swift override of a virtual that borrows a
    // C++ value must be unsafe.
    void setFromTransformByValue(WebCore::TransformationMatrix);
    void setFromPointByValue(WebCore::FloatPoint3D);
    void setFromColorByValue(WebCore::Color);
    void setToTransformByValue(WebCore::TransformationMatrix);
    void setToPointByValue(WebCore::FloatPoint3D);
    void setToColorByValue(WebCore::Color);

    PlatformCAAnimationRemote(AnimationType, const String& keyPath);

    Properties m_properties;
};

WTF::TextStream& operator<<(WTF::TextStream&, const PlatformCAAnimationRemote::Properties&);

// For Swift's animation builder. Core Animation can throw on a value a web process chose: these make the value inside
// an exception handler, so that no exception reaches a Swift frame, and set `threw` if one was thrown.
RetainPtr<CAMediaTimingFunction> mediaTimingFunctionForSwift(const WebCore::TimingFunction&, bool reverse, bool& threw);
RetainPtr<NSValue> filterValueForSwift(const WebCore::FilterOperation&, bool& threw);
// Quartz Core SPI, which Swift cannot see.
void setHighFrameRateForSwift(CAAnimation *);
void setDoesNotInheritTimingForSwift(CALayer *);
inline RefPtr<const WebCore::SpringTimingFunction> springTimingFunctionForSwift(const WebCore::TimingFunction& function) { return dynamicDowncast<WebCore::SpringTimingFunction>(function); }

} // namespace WebKit

SPECIALIZE_TYPE_TRAITS_CAANIMATION(WebKit::PlatformCAAnimationRemote, isPlatformCAAnimationRemote())

namespace WebKit {

// Swift cannot spell a specialization of Ref, which copy() returns.
using PlatformCAAnimationRefForSwift = Ref<WebCore::PlatformCAAnimation>;

// Swift has no downcast<>: copy() and the copy*From members reach the other animation as the remote class through this.
inline const PlatformCAAnimationRemote& asPlatformCAAnimationRemoteForSwift(const WebCore::PlatformCAAnimation& animation) { return downcast<PlatformCAAnimationRemote>(animation); }

} // namespace WebKit
