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

#import "config.h"
#import "PlatformCAAnimationRemote.h"

#import "ArgumentCoders.h"
#import "CAFrameRateRangeUtilities.h"
#import "RemoteLayerTreeHost.h"
#import "WKAnimationDelegate.h"
#import <QuartzCore/QuartzCore.h>
#import <WebCore/GraphicsLayer.h>
#import <WebCore/PlatformCAAnimationCocoa.h>
#import <WebCore/PlatformCAFilters.h>
#import <WebCore/TimingFunction.h>
#import <pal/spi/cocoa/QuartzCoreSPI.h>
#import <wtf/BlockObjCExceptions.h>
#import <wtf/Borrow.h>
#import <wtf/RetainPtr.h>
#import <wtf/cocoa/VectorCocoa.h>
#import <wtf/text/TextStream.h>

static MonotonicTime mediaTimeToCurrentTime(CFTimeInterval t)
{
    return WTF::MonotonicTime::now() + Seconds(t - CACurrentMediaTime());
}

NSString * const WKExplicitBeginTimeFlag = @"WKPlatformCAAnimationExplicitBeginTimeFlag";

@interface WKAnimationDelegate () <CAAnimationDelegate>
@end

@implementation WKAnimationDelegate

- (instancetype)initWithLayerID:(WebCore::PlatformLayerIdentifier)layerID layerTreeHost:(WebKit::RemoteLayerTreeHost*)layerTreeHost
{
    if ((self = [super init])) {
        _layerID = layerID;
        _layerTreeHost = layerTreeHost;
    }
    return self;
}

- (void)invalidate
{
    _layerTreeHost = nullptr;
}

- (void)animationDidStart:(CAAnimation *)animation
{
    if (!_layerTreeHost)
        return;

    bool hasExplicitBeginTime = [[animation valueForKey:WKExplicitBeginTimeFlag] boolValue];
    MonotonicTime startTime;

    if (hasExplicitBeginTime) {
        // We don't know what time CA used to commit the animation, so just use the current time
        // (even though this will be slightly off).
        startTime = mediaTimeToCurrentTime(CACurrentMediaTime());
    } else
        startTime = mediaTimeToCurrentTime([animation beginTime]);

    _layerTreeHost->animationDidStart(_layerID, animation, startTime);
}

- (void)animationDidStop:(CAAnimation *)animation finished:(BOOL)finished
{
    if (!_layerTreeHost)
        return;

    _layerTreeHost->animationDidEnd(_layerID, animation);
}

@end

namespace WebKit {
using namespace WebCore;

template<typename T> static Vector<PlatformCAAnimationRemote::KeyframeValue> toKeyframeValueVector(const Vector<T>& values)
{
    return values.map([](auto& value) {
        return PlatformCAAnimationRemote::KeyframeValue { value };
    });
}

Ref<PlatformCAAnimation> PlatformCAAnimationRemote::create(PlatformCAAnimation::AnimationType type, const String& keyPath)
{
    return adoptRef(*new PlatformCAAnimationRemote(type, keyPath));
}

PlatformCAAnimationRemote::PlatformCAAnimationRemote(AnimationType type, const String& keyPath)
    : PlatformCAAnimation(type)
{
    ASSERT(PlatformCAAnimation::isValidKeyPath(keyPath, type));
    m_properties.keyPath = keyPath;
    m_properties.animationType = type;
}

// Keyframe-animation properties.
void PlatformCAAnimationRemote::setValues(const Vector<float>& values)
{
    if (animationType() != AnimationType::Keyframe)
        return;

    m_properties.keyValues = toKeyframeValueVector(values);
}

void PlatformCAAnimationRemote::setValues(const Vector<TransformationMatrix>& values)
{
    if (animationType() != AnimationType::Keyframe)
        return;

    m_properties.keyValues = toKeyframeValueVector(values);
}

void PlatformCAAnimationRemote::setValues(const Vector<FloatPoint3D>& values)
{
    if (animationType() != AnimationType::Keyframe)
        return;

    m_properties.keyValues = toKeyframeValueVector(values);
}

void PlatformCAAnimationRemote::setValues(const Vector<Color>& values)
{
    if (animationType() != AnimationType::Keyframe)
        return;

    m_properties.keyValues = toKeyframeValueVector(values);
}

void PlatformCAAnimationRemote::setValues(const Vector<Ref<FilterOperation>>& values)
{
    if (animationType() != AnimationType::Keyframe)
        return;

    m_properties.keyValues = toKeyframeValueVector(values);
}

void PlatformCAAnimationRemote::setKeyTimes(const Vector<float>& keyTimes)
{
    m_properties.keyTimes = keyTimes;
}

void PlatformCAAnimationRemote::setTimingFunctions(const Vector<Ref<const TimingFunction>>& values, bool reverse)
{
    m_properties.timingFunctions = values.map([](auto& value) {
        return value->clone();
    });
    m_properties.reverseTimingFunctions = reverse;
}

void PlatformCAAnimationRemote::setAnimations(const Vector<Ref<PlatformCAAnimation>>& values)
{
    m_properties.animations = values.map([](auto& value) {
        return downcast<PlatformCAAnimationRemote>(value).properties();
    });
}

RetainPtr<CAMediaTimingFunction> mediaTimingFunctionForSwift(const TimingFunction& function, bool reverse, bool& threw)
{
    threw = true;
    RetainPtr<CAMediaTimingFunction> result;
    BEGIN_BLOCK_OBJC_EXCEPTIONS
    result = toCAMediaTimingFunction(function, reverse);
    threw = false;
    END_BLOCK_OBJC_EXCEPTIONS
    return result;
}

void setHighFrameRateForSwift(CAAnimation *animation)
{
#if HAVE(CORE_ANIMATION_FRAME_RATE_RANGE)
    // Opt into a higher frame-rate for displays that support higher refresh rates.
    [animation setPreferredFrameRateRange:WebKit::highFrameRateRange()];
    [animation setHighFrameRateReason:WebKit::webAnimationHighFrameRateReason];
#else
    UNUSED_PARAM(animation);
#endif
}

void setDoesNotInheritTimingForSwift(CALayer *layer)
{
    [layer setInheritsTiming:NO];
}

RetainPtr<NSValue> filterValueForSwift(const FilterOperation& operation, bool& threw)
{
    threw = true;
    RetainPtr<NSValue> result;
    BEGIN_BLOCK_OBJC_EXCEPTIONS
    result = PlatformCAFilters::filterValueForOperation(operation);
    threw = false;
    END_BLOCK_OBJC_EXCEPTIONS
    return result;
}

TextStream& operator<<(TextStream& ts, const PlatformCAAnimationRemote::Properties& animation)
{
    return ts << PlatformCAAnimationRemoteProperties::describe(animation, ts.indent());
}

} // namespace WebKit
