/*
 * Copyright (C) 2017 Igalia S.L. All rights reserved.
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

#import "ScrollPerfIntervalState.h"
#import "WKBaseScrollView.h"
#import "WKBrowserEngineDefinitions.h"
#import <UIKit/UIScrollView.h>
#import <WebCore/ScrollingCoordinator.h>
#import <WebCore/ScrollingStateScrollingNode.h>
#import <WebCore/ScrollingTreeScrollingNode.h>
#import <WebCore/ScrollingTreeScrollingNodeDelegate.h>
#import <wtf/TZoneMalloc.h>
#import <wtf/WeakPtr.h>

@class CALayer;
@class UIColor;
@class UIScrollView;
@class WKBaseScrollView;
@class WKChildScrollView;
@class WKBEScrollViewScrollUpdate;
@class WKBEScrollView;
@class WKScrollingNodeScrollViewDelegate;

namespace WebCore {

class FloatPoint;
class FloatRect;
class FloatSize;
class ScrollingTreeScrollingNode;

}

namespace WebKit {

class RemoteScrollingCoordinatorProxy;
class RemoteScrollingCoordinatorProxyIOS;
class WebPageProxy;

// FIXME: Remove this alias when Swift can name a C++ class template specialization.
using AnimatedScrollTypes = EnumSet<WebCore::AnimatedScrollType>;

class SWIFT_PRIVATE_FILEID("WebKit/ScrollingTreeScrollingNodeDelegateIOS.swift") ScrollingTreeScrollingNodeDelegateIOS final : public WebCore::ScrollingTreeScrollingNodeDelegate, public CanMakeWeakPtr<ScrollingTreeScrollingNodeDelegateIOS> {
    WTF_MAKE_TZONE_ALLOCATED(ScrollingTreeScrollingNodeDelegateIOS);
    WTF_OVERRIDE_DELETE_FOR_CHECKED_PTR(ScrollingTreeScrollingNodeDelegateIOS);
public:
    
    enum class AllowOverscrollToPreventScrollPropagation : bool { No, Yes };
    
    explicit ScrollingTreeScrollingNodeDelegateIOS(WebCore::ScrollingTreeScrollingNode&);
    ~ScrollingTreeScrollingNodeDelegateIOS() final;

    void scrollWillStart() const;
    void scrollViewWillStartPanGesture() const;
    void scrollViewDidScroll(const WebCore::FloatPoint& scrollOffset, bool inUserInteraction);
    bool isScrollingPerformanceTestingEnabled() const;

    void currentSnapPointIndicesDidChange(std::optional<unsigned> horizontal, std::optional<unsigned> vertical) const;
    CALayer *scrollLayer() const { return m_scrollLayer.get(); }

    void resetScrollViewDelegate();
    void commitStateBeforeChildren(const WebCore::ScrollingStateScrollingNode&);
    void commitStateAfterChildren(const WebCore::ScrollingStateScrollingNode&);

    void repositionScrollingLayers();

    OptionSet<WebCore::TouchAction> activeTouchActions() const { return m_activeTouchActions; }
    void clearActiveTouchActions() { m_activeTouchActions = { }; }
    WKBaseScrollView *scrollView() const;

    bool startAnimatedScrollToPosition(WebCore::FloatPoint, WebCore::ScrollAnimationCurve) final;
    void stopAnimatedScroll(AnimatedScrollTypes) final;

    void serviceScrollAnimation(MonotonicTime) final { }
    
    static void updateScrollViewForOverscrollBehavior(UIScrollView *, const WebCore::OverscrollBehavior, const WebCore::OverscrollBehavior, AllowOverscrollToPreventScrollPropagation);

    static void beginScrollingPerformanceTestInterval(ScrollPerfIntervalState);
    static void endScrollingPerformanceTestInterval(ScrollPerfIntervalState);

private:
    using WebCore::ScrollingTreeScrollingNodeDelegate::scrollingTree;
    using WebCore::ScrollingTreeScrollingNodeDelegate::reachableContentsSize;
    RefPtr<RemoteScrollingCoordinatorProxy> scrollingCoordinatorProxy() const;
    RefPtr<RemoteScrollingCoordinatorProxyIOS> scrollingCoordinatorProxyIOS() const;
    WKScrollingNodeScrollViewDelegate *ensureScrollViewDelegate();

    // FIXME: Remove these accessors when Swift can see PageClient.
    static bool isSimulatingCompatibilityPointerTouches(WebPageProxy&);
    static std::optional<unsigned> activeTouchIdentifierForGestureRecognizer(WebPageProxy&, UIGestureRecognizer *);
    static void cancelPointersForGestureRecognizer(WebPageProxy&, UIGestureRecognizer *);
#if HAVE(UISCROLLVIEW_ASYNCHRONOUS_SCROLL_EVENT_HANDLING)
    // The update is a WKBEScrollViewScrollUpdate, typed id because Swift names that type differently in the simulator.
    static void handleAsynchronousCancelableScrollEvent(WebPageProxy&, WKBaseScrollView *, id update, void (^completion)(BOOL handled));
#endif

    // FIXME: Remove these accessors when Swift can read a value a C++ getter returns by reference, and call a function that returns a RetainPtr.
    static WebCore::ScrollableAreaParameters scrollableAreaParametersOf(const WebCore::ScrollingStateScrollingNode& node) { return node.scrollableAreaParameters(); }
    static UIColor *scrollIndicatorColorOf(const WebCore::ScrollingStateScrollingNode&);

    WebCore::ScrollingNodeID scrollingNodeID() const { return scrollingNode()->scrollingNodeID(); }

    RetainPtr<CALayer> m_scrollLayer;
#if ENABLE(INTERACTION_REGIONS_IN_EVENT_REGION)
    const RetainPtr<CALayer> m_interactionRegionsLayer;
#endif
    const RetainPtr<CALayer> m_scrolledContentsLayer;
    const RetainPtr<WKScrollingNodeScrollViewDelegate> m_scrollViewDelegate;
    OptionSet<WebCore::TouchAction> m_activeTouchActions { };
    bool m_updatingFromStateNode { false };
} DERIVED_CLASS_SWIFT_SHARED_REFERENCE(.incrementCheckedPtrCount, .decrementCheckedPtrCount);

using WeakPtrScrollingTreeScrollingNodeDelegateIOS = WeakPtr<ScrollingTreeScrollingNodeDelegateIOS>;

} // namespace WebKit

NS_HEADER_AUDIT_BEGIN(nullability, sendability)

@interface WKScrollingNodeScrollViewDelegate : NSObject <WKBEScrollViewDelegate, WKBaseScrollViewDelegate>

- (instancetype)initWithScrollingTreeNodeDelegate:(WebKit::ScrollingTreeScrollingNodeDelegateIOS&)delegate NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;

- (CGPoint)scrollViewWillEndDragging:(UIScrollView *)scrollView withVelocity:(CGPoint)velocity proposedTargetContentOffset:(CGPoint)targetContentOffset;
- (void)resignAsDelegateOfScrollViewForLayer:(nullable CALayer *)layer;

- (nullable WKBEScrollView *)parentScrollViewForScrollView:(WKBEScrollView *)scrollView;
#if HAVE(UISCROLLVIEW_ASYNCHRONOUS_SCROLL_EVENT_HANDLING)
- (void)scrollView:(WKBaseScrollView *)scrollView handleScrollUpdate:(WKBEScrollViewScrollUpdate *)update completion:(void (^)(BOOL handled))completion NS_SWIFT_NAME(scrollView(_:handle:completion:));
#endif

#if !USE(BROWSERENGINEKIT)
- (nullable UIScrollView *)_actingParentScrollViewForScrollView:(WKBaseScrollView *)scrollView;
#if HAVE(UISCROLLVIEW_ASYNCHRONOUS_SCROLL_EVENT_HANDLING)
- (void)_scrollView:(WKChildScrollView *)scrollView asynchronouslyHandleScrollEvent:(WKBEScrollViewScrollUpdate *)scrollEvent completion:(void (^)(BOOL handled))completion;
#endif
#endif

@end

NS_HEADER_AUDIT_END(nullability, sendability)

#endif // PLATFORM(IOS_FAMILY)
