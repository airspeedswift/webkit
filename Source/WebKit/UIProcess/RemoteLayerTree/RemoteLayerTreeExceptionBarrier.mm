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

#import "config.h"
#import "RemoteLayerTreeExceptionBarrier.h"

#import <wtf/BlockObjCExceptions.h>
#import <wtf/cocoa/TypeCastsCocoa.h>

#if PLATFORM(IOS_FAMILY)
#import "UIKitSPI.h"
#import "UIKitUtilities.h"
#endif

BOOL WKRemoteLayerTreeBarrierAddAnimation(CALayer *layer, CAAnimation *animation, NSString *key)
{
    BEGIN_BLOCK_OBJC_EXCEPTIONS
    [layer addAnimation:animation forKey:key];
    return YES;
    END_BLOCK_OBJC_EXCEPTIONS
    return NO;
}

BOOL WKRemoteLayerTreeBarrierRemoveAnimation(CALayer *layer, NSString *key)
{
    BEGIN_BLOCK_OBJC_EXCEPTIONS
    [layer removeAnimationForKey:key];
    return YES;
    END_BLOCK_OBJC_EXCEPTIONS
    return NO;
}

CAAnimation *WKRemoteLayerTreeBarrierAnimationForKey(CALayer *layer, NSString *key)
{
    BEGIN_BLOCK_OBJC_EXCEPTIONS
    return [layer animationForKey:key];
    END_BLOCK_OBJC_EXCEPTIONS
    return nil;
}

BOOL WKRemoteLayerTreeBarrierSetAnimationTimingProperty(CAAnimation *animation, WKRemoteLayerTreeAnimationTimingProperty property, double value)
{
    BEGIN_BLOCK_OBJC_EXCEPTIONS
    switch (property) {
    case WKRemoteLayerTreeAnimationTimingPropertyBeginTime:
        [animation setBeginTime:value];
        return YES;
    case WKRemoteLayerTreeAnimationTimingPropertyDuration:
        [animation setDuration:value];
        return YES;
    case WKRemoteLayerTreeAnimationTimingPropertyTimeOffset:
        [animation setTimeOffset:value];
        return YES;
    case WKRemoteLayerTreeAnimationTimingPropertyRepeatCount:
        [animation setRepeatCount:value];
        return YES;
    case WKRemoteLayerTreeAnimationTimingPropertySpeed:
        [animation setSpeed:value];
        return YES;
    case WKRemoteLayerTreeAnimationTimingPropertySpringMass:
        [checked_objc_cast<CASpringAnimation>(animation) setMass:value];
        return YES;
    case WKRemoteLayerTreeAnimationTimingPropertySpringStiffness:
        [checked_objc_cast<CASpringAnimation>(animation) setStiffness:value];
        return YES;
    case WKRemoteLayerTreeAnimationTimingPropertySpringDamping:
        [checked_objc_cast<CASpringAnimation>(animation) setDamping:value];
        return YES;
    case WKRemoteLayerTreeAnimationTimingPropertySpringInitialVelocity:
        [checked_objc_cast<CASpringAnimation>(animation) setInitialVelocity:value];
        return YES;
    }
    END_BLOCK_OBJC_EXCEPTIONS
    return NO;
}

BOOL WKRemoteLayerTreeBarrierSetTransform(CALayer *layer, CATransform3D transform)
{
    BEGIN_BLOCK_OBJC_EXCEPTIONS
    [layer setTransform:transform];
    return YES;
    END_BLOCK_OBJC_EXCEPTIONS
    return NO;
}

BOOL WKRemoteLayerTreeBarrierSetPosition(CALayer *layer, CGPoint position)
{
    BEGIN_BLOCK_OBJC_EXCEPTIONS
    [layer setPosition:position];
    return YES;
    END_BLOCK_OBJC_EXCEPTIONS
    return NO;
}

BOOL WKRemoteLayerTreeBarrierSetBounds(CALayer *layer, CGRect bounds)
{
    BEGIN_BLOCK_OBJC_EXCEPTIONS
    [layer setBounds:bounds];
    return YES;
    END_BLOCK_OBJC_EXCEPTIONS
    return NO;
}

BOOL WKRemoteLayerTreeBarrierSetShadowPath(CALayer *layer, CGPathRef path)
{
    BEGIN_BLOCK_OBJC_EXCEPTIONS
    [layer setShadowPath:path];
    return YES;
    END_BLOCK_OBJC_EXCEPTIONS
    return NO;
}

BOOL WKRemoteLayerTreeBarrierSetShapePath(CAShapeLayer *layer, CGPathRef path)
{
    BEGIN_BLOCK_OBJC_EXCEPTIONS
    [layer setPath:path];
    return YES;
    END_BLOCK_OBJC_EXCEPTIONS
    return NO;
}

BOOL WKRemoteLayerTreeBarrierSetSublayers(CALayer *layer, NSArray<CALayer *> *sublayers)
{
    BEGIN_BLOCK_OBJC_EXCEPTIONS
    [layer setSublayers:sublayers];
    return YES;
    END_BLOCK_OBJC_EXCEPTIONS
    return NO;
}

BOOL WKRemoteLayerTreeBarrierSetMask(CALayer *layer, CALayer *mask)
{
    BEGIN_BLOCK_OBJC_EXCEPTIONS
    [layer setMask:mask];
    return YES;
    END_BLOCK_OBJC_EXCEPTIONS
    return NO;
}

#if PLATFORM(IOS_FAMILY)

BOOL WKRemoteLayerTreeBarrierInsertSubview(UIView *view, UIView *subview, NSInteger index)
{
    BEGIN_BLOCK_OBJC_EXCEPTIONS
    [view insertSubview:subview atIndex:index];
    return YES;
    END_BLOCK_OBJC_EXCEPTIONS
    return NO;
}

BOOL WKRemoteLayerTreeBarrierRemoveFromSuperview(UIView *view)
{
    BEGIN_BLOCK_OBJC_EXCEPTIONS
    [view removeFromSuperview];
    return YES;
    END_BLOCK_OBJC_EXCEPTIONS
    return NO;
}

BOOL WKRemoteLayerTreeBarrierSetScrollViewDelegate(UIScrollView *scrollView, id<UIScrollViewDelegate> delegate)
{
    BEGIN_BLOCK_OBJC_EXCEPTIONS
    [scrollView setDelegate:delegate];
    return YES;
    END_BLOCK_OBJC_EXCEPTIONS
    return NO;
}

BOOL WKRemoteLayerTreeBarrierSetContentOffset(UIScrollView *scrollView, CGPoint contentOffset)
{
    BEGIN_BLOCK_OBJC_EXCEPTIONS
    [scrollView setContentOffset:contentOffset];
    return YES;
    END_BLOCK_OBJC_EXCEPTIONS
    return NO;
}

BOOL WKRemoteLayerTreeBarrierSetContentOffsetAnimated(UIScrollView *scrollView, CGPoint contentOffset, BOOL animated)
{
    BEGIN_BLOCK_OBJC_EXCEPTIONS
    [scrollView setContentOffset:contentOffset animated:animated];
    return YES;
    END_BLOCK_OBJC_EXCEPTIONS
    return NO;
}

BOOL WKRemoteLayerTreeBarrierStopScrollingAndZooming(UIScrollView *scrollView)
{
    BEGIN_BLOCK_OBJC_EXCEPTIONS
    [scrollView _wk_stopScrollingAndZooming];
    return YES;
    END_BLOCK_OBJC_EXCEPTIONS
    return NO;
}

BOOL WKRemoteLayerTreeBarrierSetContentSize(UIScrollView *scrollView, CGSize contentSize)
{
    BEGIN_BLOCK_OBJC_EXCEPTIONS
    [scrollView setContentSize:contentSize];
    return YES;
    END_BLOCK_OBJC_EXCEPTIONS
    return NO;
}

BOOL WKRemoteLayerTreeBarrierSetContentInset(UIScrollView *scrollView, UIEdgeInsets contentInset)
{
    BEGIN_BLOCK_OBJC_EXCEPTIONS
    [scrollView setContentInset:contentInset];
    return YES;
    END_BLOCK_OBJC_EXCEPTIONS
    return NO;
}

BOOL WKRemoteLayerTreeBarrierSetTracksImmediatelyWhileDecelerating(UIScrollView *scrollView, BOOL tracksImmediatelyWhileDecelerating)
{
    BEGIN_BLOCK_OBJC_EXCEPTIONS
ALLOW_DEPRECATED_DECLARATIONS_BEGIN
    [scrollView setTracksImmediatelyWhileDecelerating:tracksImmediatelyWhileDecelerating];
ALLOW_DEPRECATED_DECLARATIONS_END
    return YES;
    END_BLOCK_OBJC_EXCEPTIONS
    return NO;
}

BOOL WKRemoteLayerTreeBarrierSetAvoidsJumpOnInterruptedBounce(UIScrollView *scrollView, BOOL avoidsJumpOnInterruptedBounce)
{
    BEGIN_BLOCK_OBJC_EXCEPTIONS
ALLOW_DEPRECATED_DECLARATIONS_BEGIN
    [scrollView _setAvoidsJumpOnInterruptedBounce:avoidsJumpOnInterruptedBounce];
ALLOW_DEPRECATED_DECLARATIONS_END
    return YES;
    END_BLOCK_OBJC_EXCEPTIONS
    return NO;
}

#if HAVE(UISCROLLVIEW_DECELERATION_TRACKING_BEHAVIOR)
BOOL WKRemoteLayerTreeBarrierSetAdaptiveDecelerationTracking(UIScrollView *scrollView)
{
    BEGIN_BLOCK_OBJC_EXCEPTIONS
    [scrollView _setDecelerationTrackingBehavior:_UIScrollViewDecelerationTrackingBehaviorAdaptive];
    return YES;
    END_BLOCK_OBJC_EXCEPTIONS
    return NO;
}

#endif

#if HAVE(UIKIT_SCROLLBAR_COLOR_SPI)

BOOL WKRemoteLayerTreeBarrierSetHorizontalScrollIndicatorColor(UIScrollView *scrollView, UIColor *color)
{
    BEGIN_BLOCK_OBJC_EXCEPTIONS
    [scrollView _setHorizontalScrollIndicatorColor:color];
    return YES;
    END_BLOCK_OBJC_EXCEPTIONS
    return NO;
}

BOOL WKRemoteLayerTreeBarrierSetVerticalScrollIndicatorColor(UIScrollView *scrollView, UIColor *color)
{
    BEGIN_BLOCK_OBJC_EXCEPTIONS
    [scrollView _setVerticalScrollIndicatorColor:color];
    return YES;
    END_BLOCK_OBJC_EXCEPTIONS
    return NO;
}

#endif

#endif // PLATFORM(IOS_FAMILY)
