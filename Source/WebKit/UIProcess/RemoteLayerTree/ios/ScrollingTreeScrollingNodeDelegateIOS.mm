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

#import "config.h"
#import "PageClient.h"
#import "ScrollingTreeScrollingNodeDelegateIOS.h"

#if PLATFORM(IOS_FAMILY)

#import "RemoteLayerTreeViews.h"
#import "RemoteScrollingCoordinatorProxyIOS.h"
#import "RemoteScrollingTree.h"
#import "UIKitSPI.h"
#import "UIKitUtilities.h"
#import "WKBaseScrollView.h"
#import "WKScrollView.h"
#import "WebPageProxy.h"
#import <QuartzCore/QuartzCore.h>
#import <UIKit/UIPanGestureRecognizer.h>
#import <UIKit/UIScrollView.h>
#import <WebCore/ColorCocoa.h>
#import <WebCore/ScrollSnapOffsetsInfo.h>
#import <WebCore/ScrollingStateOverflowScrollingNode.h>
#import <WebCore/ScrollingTree.h>
#import <WebCore/ScrollingTreeFrameScrollingNode.h>
#import <WebCore/ScrollingTreeScrollingNode.h>
#import <wtf/Scope.h>
#import <wtf/SystemTracing.h>
#import <wtf/TZoneMallocInlines.h>

// Swift cannot write through UIKit's target content offset pointer without an unsafe operation.
@interface WKScrollingNodeScrollViewDelegate (WKTargetContentOffset)
@end

@implementation WKScrollingNodeScrollViewDelegate (WKTargetContentOffset)

- (void)scrollViewWillEndDragging:(UIScrollView *)scrollView withVelocity:(CGPoint)velocity targetContentOffset:(inout CGPoint *)targetContentOffset
{
    *targetContentOffset = [self scrollViewWillEndDragging:scrollView withVelocity:velocity proposedTargetContentOffset:*targetContentOffset];
}

@end

namespace WebKit {
using namespace WebCore;

WTF_MAKE_TZONE_ALLOCATED_IMPL(ScrollingTreeScrollingNodeDelegateIOS);

ScrollingTreeScrollingNodeDelegateIOS::ScrollingTreeScrollingNodeDelegateIOS(ScrollingTreeScrollingNode& scrollingNode)
    : ScrollingTreeScrollingNodeDelegate(scrollingNode)
{
}

ScrollingTreeScrollingNodeDelegateIOS::~ScrollingTreeScrollingNodeDelegateIOS()
{
    [m_scrollViewDelegate resignAsDelegateOfScrollViewForLayer:protect(scrollLayer()).get()];
}

void ScrollingTreeScrollingNodeDelegateIOS::commitStateBeforeChildren(const ScrollingStateScrollingNode& scrollingStateNode)
{
    if (scrollingStateNode.hasChangedProperty(ScrollingStateNode::Property::ScrollContainerLayer))
        m_scrollLayer = static_cast<CALayer*>(scrollingStateNode.scrollContainerLayer());
}

void ScrollingTreeScrollingNodeDelegateIOS::updateScrollViewForOverscrollBehavior(UIScrollView *scrollView, const WebCore::OverscrollBehavior horizontalOverscrollBehavior, WebCore::OverscrollBehavior verticalOverscrollBehavior, AllowOverscrollToPreventScrollPropagation allowPropogation)
{
    if (RetainPtr wkScrollView = dynamic_objc_cast<WKScrollView>(scrollView))
        [wkScrollView _setBouncesInternal:horizontalOverscrollBehavior != WebCore::OverscrollBehavior::None vertical: verticalOverscrollBehavior != WebCore::OverscrollBehavior::None];
    else {
        scrollView.bouncesHorizontally = horizontalOverscrollBehavior != OverscrollBehavior::None;
        scrollView.bouncesVertically = verticalOverscrollBehavior != OverscrollBehavior::None;
    }
    if (allowPropogation == AllowOverscrollToPreventScrollPropagation::Yes) {
        [scrollView _wk_setTransfersHorizontalScrollingToParent:horizontalOverscrollBehavior == OverscrollBehavior::Auto];
        [scrollView _wk_setTransfersVerticalScrollingToParent:verticalOverscrollBehavior == OverscrollBehavior::Auto];
    }
}

void ScrollingTreeScrollingNodeDelegateIOS::beginScrollingPerformanceTestInterval(ScrollPerfIntervalState state)
{
    if (state == ScrollPerfIntervalState::FingerDown)
        WTFBeginSignpostAlways(nullptr, ScrollingPerformanceTestFingerDownInterval, "isAnimation=YES;");
    else if (state == ScrollPerfIntervalState::Momentum)
        WTFBeginSignpostAlways(nullptr, ScrollingPerformanceTestMomentumInterval, "isAnimation=YES;");
}

void ScrollingTreeScrollingNodeDelegateIOS::endScrollingPerformanceTestInterval(ScrollPerfIntervalState state)
{
    if (state == ScrollPerfIntervalState::FingerDown)
        WTFEndSignpostAlways(nullptr, ScrollingPerformanceTestFingerDownInterval, "isAnimation=YES;");
    else if (state == ScrollPerfIntervalState::Momentum)
        WTFEndSignpostAlways(nullptr, ScrollingPerformanceTestMomentumInterval, "isAnimation=YES;");
}

RefPtr<RemoteScrollingCoordinatorProxy> ScrollingTreeScrollingNodeDelegateIOS::scrollingCoordinatorProxy() const
{
    return downcast<RemoteScrollingTree>(scrollingTree())->scrollingCoordinatorProxy();
}

RefPtr<RemoteScrollingCoordinatorProxyIOS> ScrollingTreeScrollingNodeDelegateIOS::scrollingCoordinatorProxyIOS() const
{
    return dynamicDowncast<RemoteScrollingCoordinatorProxyIOS>(scrollingCoordinatorProxy());
}

WKScrollingNodeScrollViewDelegate *ScrollingTreeScrollingNodeDelegateIOS::ensureScrollViewDelegate()
{
    if (!m_scrollViewDelegate)
        lazyInitialize(m_scrollViewDelegate, adoptNS([[WKScrollingNodeScrollViewDelegate alloc] initWithScrollingTreeNodeDelegate:*this]));
    return m_scrollViewDelegate.get();
}

UIColor *ScrollingTreeScrollingNodeDelegateIOS::scrollIndicatorColorOf(const ScrollingStateScrollingNode& scrollingStateNode)
{
    auto& scrollbarColor = scrollingStateNode.scrollbarColor();
    return scrollbarColor ? cocoaColor(scrollbarColor->thumbColor).autorelease() : nil;
}

void ScrollingTreeScrollingNodeDelegateIOS::scrollViewDidScroll(const FloatPoint& scrollOffset, bool inUserInteraction)
{
    if (m_updatingFromStateNode)
        return;

    auto scrollPosition = ScrollableArea::scrollPositionFromOffset(scrollOffset, toFloatSize(scrollOrigin()));

    // Scroll updates sent to the web process carry only a position, so mark user scrolls as
    // delta scrolls here.
    scrollingTree()->setIsApplyingDeltaScroll(inUserInteraction);
    auto clearApplyingDeltaScroll = WTF::makeScopeExit([&] {
        scrollingTree()->setIsApplyingDeltaScroll(false);
    });

    scrollingNode()->wasScrolledByDelegatedScrolling(scrollPosition, { }, inUserInteraction ? ScrollingLayerPositionAction::Sync : ScrollingLayerPositionAction::Set);
}

WKBaseScrollView *ScrollingTreeScrollingNodeDelegateIOS::scrollView() const
{
    if (auto* delegate = protect(scrollLayer()).get().delegate) {
        ASSERT(is_objc<WKBaseScrollView>(delegate));
        return dynamic_objc_cast<WKBaseScrollView>(delegate);
    }
    return nullptr;
}

bool ScrollingTreeScrollingNodeDelegateIOS::isSimulatingCompatibilityPointerTouches(WebPageProxy& page)
{
    RefPtr pageClient = page.pageClient();
    return pageClient && pageClient->isSimulatingCompatibilityPointerTouches();
}

std::optional<unsigned> ScrollingTreeScrollingNodeDelegateIOS::activeTouchIdentifierForGestureRecognizer(WebPageProxy& page, UIGestureRecognizer *gestureRecognizer)
{
    RefPtr pageClient = page.pageClient();
    return pageClient ? pageClient->activeTouchIdentifierForGestureRecognizer(gestureRecognizer) : std::nullopt;
}

void ScrollingTreeScrollingNodeDelegateIOS::cancelPointersForGestureRecognizer(WebPageProxy& page, UIGestureRecognizer *gestureRecognizer)
{
    if (RefPtr pageClient = page.pageClient())
        pageClient->cancelPointersForGestureRecognizer(gestureRecognizer);
}

#if HAVE(UISCROLLVIEW_ASYNCHRONOUS_SCROLL_EVENT_HANDLING)
void ScrollingTreeScrollingNodeDelegateIOS::handleAsynchronousCancelableScrollEvent(WebPageProxy& page, WKBaseScrollView *scrollView, id update, void (^completion)(BOOL handled))
{
    if (RefPtr pageClient = page.pageClient())
        pageClient->handleAsynchronousCancelableScrollEvent(scrollView, update, completion);
}
#endif

} // namespace WebKit

#endif // PLATFORM(IOS_FAMILY)
