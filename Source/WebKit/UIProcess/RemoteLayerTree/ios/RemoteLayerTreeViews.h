/*
 * Copyright (C) 2018-2023 Apple Inc. All rights reserved.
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

#if PLATFORM(IOS_FAMILY)

#import "RemoteLayerTreeLayers.h"
#import "UIKitSPI.h"
#import "WKBaseScrollView.h"
#if HAVE(MATERIAL_HOSTING)
#import "WKMaterialHostingSupport.h"
#endif
#import <WebCore/PlatformLayerIdentifier.h>
#import <wtf/HashSet.h>
#import <wtf/OptionSet.h>
#import <wtf/Vector.h>

OBJC_CLASS UIScrollView;

namespace WebCore {
class FloatRect;
class FloatSize;
class IntPoint;

enum class EventListenerRegionType : uint64_t;
enum class TouchAction : uint8_t;
}

namespace WebCore {
class IntRect;
}

namespace WebKit {
class RemoteLayerTreeHost;
class RemoteLayerTreeNode;
class WebPageProxy;
}

@protocol WKNativelyInteractible <NSObject>
@end

@protocol WKContentControlled <NSObject>
@end

@interface WKCompositingView : UIView <WKContentControlled>
@end

@interface UIView (WKHitTesting)
- (nullable UIView *)_web_findDescendantViewAtPoint:(CGPoint)point withEvent:(nullable UIEvent *)event;
@end

@interface WKTransformView : WKCompositingView
@end

@interface WKBackdropView : WKCompositingView
@end

@interface WKShapeView : WKCompositingView
@end

#if HAVE(CORE_MATERIAL)
@interface WKMaterialView : WKCompositingView
@end
#endif

#if HAVE(MATERIAL_HOSTING)
NS_HEADER_AUDIT_BEGIN(nullability, sendability)

@interface WKMaterialHostingView : WKCompositingView

@property (nonatomic, readonly) UIView *contentView;

- (void)updateHostingSize:(WebCore::FloatSize)size;
- (void)updateMaterialEffectType:(WKHostedMaterialEffectType)materialEffectType colorScheme:(WKHostedMaterialColorScheme)colorScheme cornerRadius:(CGFloat)cornerRadius;

@end

NS_HEADER_AUDIT_END(nullability, sendability)
#endif

@interface WKUIRemoteView : _UIRemoteView <WKContentControlled>
@end

NS_HEADER_AUDIT_BEGIN(nullability, sendability)

@interface WKChildScrollView : WKBaseScrollView <WKContentControlled>
- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gestureRecognizer shouldRequireFailureOfGestureRecognizer:(UIGestureRecognizer *)otherGestureRecognizer;
- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gestureRecognizer shouldBeRequiredToFailByGestureRecognizer:(UIGestureRecognizer *)otherGestureRecognizer;
@end

NS_HEADER_AUDIT_END(nullability, sendability)

#if USE(APPLE_INTERNAL_SDK)
#import <WebKitAdditions/WKSeparatedModelView.h>
#endif

NS_HEADER_AUDIT_BEGIN(nullability, sendability)

// The hit testing of the layer views, implemented in RemoteLayerTreeViews.swift. Option sets are passed as their raw
// values.
NS_SWIFT_UI_ACTOR
@interface WKRemoteLayerTreeHitTesting : NSObject
+ (uint8_t)touchActionsForPoint:(WebCore::IntPoint)point inRootView:(UIView *)rootView;
#if ENABLE(WHEEL_EVENT_REGIONS)
+ (uint64_t)eventListenerTypesAtPoint:(WebCore::IntPoint)point inRootView:(UIView *)rootView;
#endif
#if ENABLE(EDITABLE_REGION)
+ (BOOL)mayContainEditableElementsInRect:(WebCore::FloatRect)rect inRootView:(UIView *)rootView;
#endif
+ (NSArray<UIView *> *)descendantViewsAtPoint:(CGPoint)point inView:(UIView *)view withEvent:(nullable UIEvent *)event;
+ (BOOL)isChildScrollView:(WKChildScrollView *)scrollView scrolledByView:(UIView *)hitView;
+ (nullable UIScrollView *)findActingScrollParentForScrollView:(UIScrollView *)scrollView host:(const WebKit::RemoteLayerTreeHost&)host;
@end

NS_HEADER_AUDIT_END(nullability, sendability)

namespace WebKit {

// A node's event region and scroll container lists are returned by reference, which Swift cannot hold; the hit
// testing reads them through these.
bool eventRegionContainsPoint(const RemoteLayerTreeNode&, WebCore::IntPoint);
uint8_t eventRegionTouchActionsForPoint(const RemoteLayerTreeNode&, WebCore::IntPoint);
#if ENABLE(WHEEL_EVENT_REGIONS)
uint64_t eventRegionListenerTypesForPoint(const RemoteLayerTreeNode&, WebCore::IntPoint);
#endif
#if ENABLE(EDITABLE_REGION)
bool eventRegionIntersectsRect(const RemoteLayerTreeNode&, WebCore::IntRect);
bool eventRegionContainsRect(const RemoteLayerTreeNode&, WebCore::IntRect);
bool eventRegionHasEditableRegion(const RemoteLayerTreeNode&);
bool eventRegionContainsEditableElementsInRect(const RemoteLayerTreeNode&, WebCore::IntRect);
#endif
Vector<WebCore::PlatformLayerIdentifier> stationaryScrollContainerIDsOfNode(const RemoteLayerTreeNode&);
bool isActingScrollContainerOfNode(WebCore::PlatformLayerIdentifier, const RemoteLayerTreeNode&);
using PlatformLayerIdentifierHashSet = HashSet<WebCore::PlatformLayerIdentifier>;

#if PLATFORM(MACCATALYST)
// FIXME: Remove this accessor when Swift can see QuartzCoreSPI.h.
void disableHitTestingOnLayer(CALayer *);
#endif

OptionSet<WebCore::TouchAction> touchActionsForPoint(UIView *rootView, const WebCore::IntPoint&);

OptionSet<WebCore::EventListenerRegionType> eventListenerTypesAtPoint(UIView *rootView, const WebCore::IntPoint&);

#if ENABLE(EDITABLE_REGION)
bool mayContainEditableElementsInRect(UIView *rootView, const WebCore::FloatRect&);
#endif

}

#endif // PLATFORM(IOS_FAMILY)
