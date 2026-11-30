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

// Core Animation throws an NSException on some values a web process can send. An Objective-C exception must never
// unwind through a Swift frame, so Swift sends each message that can throw through one of these functions instead of
// sending it itself. Each one sends exactly one message inside the same @try that BEGIN_BLOCK_OBJC_EXCEPTIONS opens:
// an exception is reported (ReportBlockedObjCException, which asserts in debug builds) and swallowed, and the function
// returns NO (or nil). No exception leaves these functions, and none takes a block, so no Swift code runs inside the
// @try. A message shape the Swift needs that is not here is added here, one function per shape.

#import <Foundation/Foundation.h>
#import <QuartzCore/QuartzCore.h>
#import <wtf/Platform.h>

#if PLATFORM(IOS_FAMILY)
#import <UIKit/UIKit.h>
#endif

NS_HEADER_AUDIT_BEGIN(nullability, sendability)

#ifdef __cplusplus
extern "C" {
#endif

BOOL WKRemoteLayerTreeBarrierAddAnimation(CALayer *, CAAnimation *, NSString *key);
BOOL WKRemoteLayerTreeBarrierRemoveAnimation(CALayer *, NSString *key);
CAAnimation * _Nullable WKRemoteLayerTreeBarrierAnimationForKey(CALayer *, NSString *key);

// One timing property of an animation the web process described; the spring ones need a CASpringAnimation.
typedef NS_ENUM(NSInteger, WKRemoteLayerTreeAnimationTimingProperty) {
    WKRemoteLayerTreeAnimationTimingPropertyBeginTime,
    WKRemoteLayerTreeAnimationTimingPropertyDuration,
    WKRemoteLayerTreeAnimationTimingPropertyTimeOffset,
    WKRemoteLayerTreeAnimationTimingPropertyRepeatCount,
    WKRemoteLayerTreeAnimationTimingPropertySpeed,
    WKRemoteLayerTreeAnimationTimingPropertySpringMass,
    WKRemoteLayerTreeAnimationTimingPropertySpringStiffness,
    WKRemoteLayerTreeAnimationTimingPropertySpringDamping,
    WKRemoteLayerTreeAnimationTimingPropertySpringInitialVelocity,
};
BOOL WKRemoteLayerTreeBarrierSetAnimationTimingProperty(CAAnimation *, WKRemoteLayerTreeAnimationTimingProperty, double);
BOOL WKRemoteLayerTreeBarrierSetTransform(CALayer *, CATransform3D);
BOOL WKRemoteLayerTreeBarrierSetPosition(CALayer *, CGPoint);
BOOL WKRemoteLayerTreeBarrierSetBounds(CALayer *, CGRect);
BOOL WKRemoteLayerTreeBarrierSetShadowPath(CALayer *, CGPathRef _Nullable);
BOOL WKRemoteLayerTreeBarrierSetShapePath(CAShapeLayer *, CGPathRef _Nullable);
BOOL WKRemoteLayerTreeBarrierSetSublayers(CALayer *, NSArray<CALayer *> *);
BOOL WKRemoteLayerTreeBarrierSetMask(CALayer *, CALayer * _Nullable mask);

#if PLATFORM(IOS_FAMILY)
BOOL WKRemoteLayerTreeBarrierInsertSubview(UIView *, UIView *subview, NSInteger index);
BOOL WKRemoteLayerTreeBarrierRemoveFromSuperview(UIView *);
BOOL WKRemoteLayerTreeBarrierSetScrollViewDelegate(UIScrollView *, id<UIScrollViewDelegate> _Nullable);
BOOL WKRemoteLayerTreeBarrierSetContentOffset(UIScrollView *, CGPoint);
BOOL WKRemoteLayerTreeBarrierSetContentOffsetAnimated(UIScrollView *, CGPoint, BOOL animated);
BOOL WKRemoteLayerTreeBarrierStopScrollingAndZooming(UIScrollView *);
BOOL WKRemoteLayerTreeBarrierSetContentSize(UIScrollView *, CGSize);
BOOL WKRemoteLayerTreeBarrierSetContentInset(UIScrollView *, UIEdgeInsets);
BOOL WKRemoteLayerTreeBarrierSetTracksImmediatelyWhileDecelerating(UIScrollView *, BOOL);
BOOL WKRemoteLayerTreeBarrierSetAvoidsJumpOnInterruptedBounce(UIScrollView *, BOOL);
#if HAVE(UISCROLLVIEW_DECELERATION_TRACKING_BEHAVIOR)
BOOL WKRemoteLayerTreeBarrierSetAdaptiveDecelerationTracking(UIScrollView *);
#endif
#if HAVE(UIKIT_SCROLLBAR_COLOR_SPI)
BOOL WKRemoteLayerTreeBarrierSetHorizontalScrollIndicatorColor(UIScrollView *, UIColor * _Nullable);
BOOL WKRemoteLayerTreeBarrierSetVerticalScrollIndicatorColor(UIScrollView *, UIColor * _Nullable);
#endif
#endif

#ifdef __cplusplus
}
#endif

NS_HEADER_AUDIT_END(nullability, sendability)
