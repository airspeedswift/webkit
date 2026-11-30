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
#import "RemoteLayerTreeViews.h"

#if PLATFORM(IOS_FAMILY)

#import "RemoteLayerTreeHost.h"
#import "RemoteLayerTreeLayers.h"
#import "RemoteLayerTreeNode.h"
#import "UIKitSPI.h"
#import <WebCore/Region.h>
#import <WebCore/RenderStyleConstants.h>
#import <WebCore/TouchAction.h>
#import <WebCore/WebCoreCALayerExtras.h>
#import <pal/spi/cocoa/QuartzCoreSPI.h>
#import <wtf/SoftLinking.h>
#import <wtf/cocoa/TypeCastsCocoa.h>

#if HAVE(CORE_ANIMATION_SEPARATED_LAYERS)
#import "WKSeparatedImageView.h"
#endif

#import <pal/cocoa/CoreMaterialSoftLink.h>

namespace WebKit {

#if ENABLE(EDITABLE_REGION)

bool mayContainEditableElementsInRect(UIView *rootView, const WebCore::FloatRect& rect)
{
    return [WKRemoteLayerTreeHitTesting mayContainEditableElementsInRect:rect inRootView:rootView];
}

bool eventRegionIntersectsRect(const RemoteLayerTreeNode& node, WebCore::IntRect rect)
{
    return node.eventRegion().intersects(rect);
}

bool eventRegionContainsRect(const RemoteLayerTreeNode& node, WebCore::IntRect rect)
{
    return node.eventRegion().contains(rect);
}

bool eventRegionHasEditableRegion(const RemoteLayerTreeNode& node)
{
    return node.eventRegion().hasEditableRegion();
}

bool eventRegionContainsEditableElementsInRect(const RemoteLayerTreeNode& node, WebCore::IntRect rect)
{
    return node.eventRegion().containsEditableElementsInRect(rect);
}

#endif // ENABLE(EDITABLE_REGION)

bool eventRegionContainsPoint(const RemoteLayerTreeNode& node, WebCore::IntPoint point)
{
    return node.eventRegion().contains(point);
}

uint8_t eventRegionTouchActionsForPoint(const RemoteLayerTreeNode& node, WebCore::IntPoint point)
{
    return node.eventRegion().touchActionsForPoint(point).toRaw();
}

Vector<WebCore::PlatformLayerIdentifier> stationaryScrollContainerIDsOfNode(const RemoteLayerTreeNode& node)
{
    return node.stationaryScrollContainerIDs();
}

bool isActingScrollContainerOfNode(WebCore::PlatformLayerIdentifier layerID, const RemoteLayerTreeNode& node)
{
    return node.actingScrollContainerID() == layerID;
}

OptionSet<WebCore::TouchAction> touchActionsForPoint(UIView *rootView, const WebCore::IntPoint& point)
{
    return OptionSet<WebCore::TouchAction>::fromRaw([WKRemoteLayerTreeHitTesting touchActionsForPoint:point inRootView:rootView]);
}

#if ENABLE(WHEEL_EVENT_REGIONS)
OptionSet<WebCore::EventListenerRegionType> eventListenerTypesAtPoint(UIView *rootView, const WebCore::IntPoint& point)
{
    return OptionSet<WebCore::EventListenerRegionType>::fromRaw([WKRemoteLayerTreeHitTesting eventListenerTypesAtPoint:point inRootView:rootView]);
}

uint64_t eventRegionListenerTypesForPoint(const RemoteLayerTreeNode& node, WebCore::IntPoint point)
{
    return node.eventRegion().eventListenerRegionTypesForPoint(point).toRaw();
}
#endif

#if PLATFORM(MACCATALYST)
void disableHitTestingOnLayer(CALayer *layer)
{
    layer.allowsHitTesting = NO;
}
#endif

}

// Swift cannot implement this class: the iOS build counts its @implementation extension as having public members, of a
// class from WebKit_Internal, which WebKit does not import publicly.
@implementation WKCompositingView

+ (Class)layerClass
{
    return [WKCompositingLayer class];
}

- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event
{
    return [self _web_findDescendantViewAtPoint:point withEvent:event];
}

- (NSString *)description
{
    return WebKit::RemoteLayerTreeNode::appendLayerDescription(super.description, self.layer);
}

@end

@implementation WKTransformView

+ (Class)layerClass
{
    return [CATransformLayer class];
}

@end

@implementation WKBackdropView

+ (Class)layerClass
{
    return [CABackdropLayer class];
}

@end

@implementation WKShapeView

+ (Class)layerClass
{
    return [CAShapeLayer class];
}

@end

#if HAVE(CORE_MATERIAL)

@implementation WKMaterialView

+ (Class)layerClass
{
    return PAL::getMTMaterialLayerClassSingleton();
}

@end

#endif

#if HAVE(CORE_ANIMATION_SEPARATED_LAYERS)
@interface WKSeparatedImageView (WKContentControlled) <WKContentControlled>
@end
@implementation WKSeparatedImageView (WKContentControlled)
@end
#endif

// UIView's description is not main-actor isolated, and the layer is.
@interface WKUIRemoteView (WKDescription)
@end

@implementation WKUIRemoteView (WKDescription)

- (NSString *)description
{
    return WebKit::RemoteLayerTreeNode::appendLayerDescription(super.description, self.layer);
}

@end

#endif // PLATFORM(IOS_FAMILY)
