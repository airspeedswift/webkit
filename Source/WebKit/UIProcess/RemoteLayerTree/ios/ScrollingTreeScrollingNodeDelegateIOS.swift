// Copyright (C) 2017 Igalia S.L. All rights reserved.
// Copyright (C) 2026 Apple Inc. All rights reserved.
//
// Redistribution and use in source and binary forms, with or without
// modification, are permitted provided that the following conditions
// are met:
// 1. Redistributions of source code must retain the above copyright
//    notice, this list of conditions and the following disclaimer.
// 2. Redistributions in binary form must reproduce the above copyright
//    notice, this list of conditions and the following disclaimer in the
//    documentation and/or other materials provided with the distribution.
//
// THIS SOFTWARE IS PROVIDED BY APPLE INC. AND ITS CONTRIBUTORS ``AS IS''
// AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO,
// THE IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR
// PURPOSE ARE DISCLAIMED. IN NO EVENT SHALL APPLE INC. OR ITS CONTRIBUTORS
// BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR
// CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF
// SUBSTITUTE GOODS OR SERVICES; LOSS OF USE, DATA, OR PROFITS; OR BUSINESS
// INTERRUPTION) HOWEVER CAUSED AND ON ANY THEORY OF LIABILITY, WHETHER IN
// CONTRACT, STRICT LIABILITY, OR TORT (INCLUDING NEGLIGENCE OR OTHERWISE)
// ARISING IN ANY WAY OUT OF THE USE OF THIS SOFTWARE, EVEN IF ADVISED OF
// THE POSSIBILITY OF SUCH DAMAGE.

#if WTF_PLATFORM_IOS_FAMILY

import WebKit_Internal

#if USE_BROWSERENGINEKIT
import BrowserEngineKit
#endif

extension WebKit.ScrollingTreeScrollingNodeDelegateIOS {
    @cxx
    @implementation
    func scrollWillStart() {
        liveScrollingTree.scrollingTreeNodeWillStartScroll(scrollingNodeID())
    }

    @cxx
    @implementation
    func scrollViewWillStartPanGesture() {
        liveScrollingTree.scrollingTreeNodeWillStartPanGesture(scrollingNodeID())
    }

    @cxx
    @implementation
    func isScrollingPerformanceTestingEnabled() -> Bool {
        liveScrollingTree.scrollingPerformanceTestingEnabled()
    }

    @cxx
    @implementation
    func currentSnapPointIndicesDidChange(_ horizontal: WebCore.OptionalSnapPointIndex, _ vertical: WebCore.OptionalSnapPointIndex) {
        if m_updatingFromStateNode {
            return
        }

        liveScrollingTree.currentSnapPointIndicesDidChange(scrollingNodeID(), horizontal, vertical)
    }

    @cxx
    @implementation
    @MainActor
    func resetScrollViewDelegate() {
        guard let scrollView = scrollLayer()?.delegate as? UIScrollView else {
            return
        }

        WKRemoteLayerTreeBarrierSetScrollViewDelegate(scrollView, nil)
    }

    @cxx
    @implementation
    @MainActor
    override func startAnimatedScrollToPosition(_ scrollPosition: WebCore.FloatPoint, _: WebCore.ScrollAnimationCurve) -> Bool {
        let origin = mutableScrollingNode().get().scrollOrigin()
        let scrollOffset = CGPoint(
            x: CGFloat(scrollPosition.x() + Float(origin.x())),
            y: CGFloat(scrollPosition.y() + Float(origin.y()))
        )

        if let scrollView = scrollView() {
            WKRemoteLayerTreeBarrierSetContentOffsetAnimated(scrollView, scrollOffset, true)
        }
        return true
    }

    @cxx
    @implementation
    @MainActor
    override func stopAnimatedScroll(_ scrollTypesToStop: WebKit.AnimatedScrollTypes) {
        guard let scrollView = scrollView() else {
            return
        }

        let stopScrolling =
            (scrollTypesToStop.contains(.User) && scrollView.isDecelerating)
            || (scrollTypesToStop.contains(.Programmatic) && scrollView.isScrollAnimating)
        if stopScrolling {
            WKRemoteLayerTreeBarrierStopScrollingAndZooming(scrollView)
        }
    }

    @cxx
    @implementation
    @MainActor
    func repositionScrollingLayers() {
        guard let scrollView = scrollView(), !scrollView._wk_isScrollAnimating else {
            return
        }

        let scrollOffset = mutableScrollingNode().get().currentScrollOffset()
        WKRemoteLayerTreeBarrierSetContentOffset(scrollView, CGPoint(x: CGFloat(scrollOffset.x()), y: CGFloat(scrollOffset.y())))
    }

    @cxx
    @implementation
    @MainActor
    func commitStateAfterChildren(_ scrollingStateNode: borrowing WebCore.ScrollingStateScrollingNode) {
        let wasUpdatingFromStateNode = m_updatingFromStateNode
        m_updatingFromStateNode = true
        defer {
            m_updatingFromStateNode = wasUpdatingFromStateNode
        }

        if scrollingStateNode.hasChangedProperty(.ScrollContainerLayer)
            || scrollingStateNode.hasChangedProperty(.TotalContentsSize)
            || scrollingStateNode.hasChangedProperty(.ReachableContentsSize)
            || scrollingStateNode.hasChangedProperty(.ScrollPosition)
            || scrollingStateNode.hasChangedProperty(.ScrollOrigin)
            || scrollingStateNode.hasChangedProperty(.ScrollableAreaParams)
        {
            updateScrollViewGeometry(for: scrollingStateNode)
        }

        // FIXME: If only one axis snaps in 2D scrolling, the other axis will decelerate fast as well. Is this what we want?
        let scrollingNode = mutableScrollingNode().get()
        if scrollingStateNode.hasChangedProperty(.SnapOffsetsInfo) {
            let snapOffsetsInfo = scrollingNode.snapOffsetsInfoValue()
            let snaps = !snapOffsetsInfo.horizontalSnapOffsets.isEmpty() || !snapOffsetsInfo.verticalSnapOffsets.isEmpty()
            scrollView()?.decelerationRate = snaps ? .fast : .normal
        }

        if scrollingStateNode.hasChangedProperty(.ScrollableAreaParams), let scrollView = scrollView() {
            scrollView.showsHorizontalScrollIndicator = scrollingNode.horizontalNativeScrollbarVisibility() != .HiddenByStyle
            scrollView.showsVerticalScrollIndicator = scrollingNode.verticalNativeScrollbarVisibility() != .HiddenByStyle
            scrollView.isScrollEnabled = scrollingNode.canHaveScrollbars()
        }

        if scrollingStateNode.hasChangedProperty(.ScrollbarWidth), let scrollView = scrollView() {
            let showsScrollIndicators =
                scrollingStateNode.scrollbarWidth() != .None
                && scrollingNode.horizontalNativeScrollbarVisibility() != .HiddenByStyle
            scrollView.showsHorizontalScrollIndicator = showsScrollIndicators
            scrollView.showsVerticalScrollIndicator = showsScrollIndicators
        }

        #if HAVE_UIKIT_SCROLLBAR_COLOR_SPI
        if scrollingStateNode.hasChangedProperty(.ScrollbarColor), let scrollView = scrollView() {
            let thumbColor = Self.scrollIndicatorColorOf(scrollingStateNode)
            if WKRemoteLayerTreeBarrierSetHorizontalScrollIndicatorColor(scrollView, thumbColor) {
                WKRemoteLayerTreeBarrierSetVerticalScrollIndicatorColor(scrollView, thumbColor)
            }
        }
        #endif
    }

    @MainActor
    private func updateScrollViewGeometry(for scrollingStateNode: borrowing WebCore.ScrollingStateScrollingNode) {
        let scrollView = scrollView()
        if scrollingStateNode.hasChangedProperty(.ScrollContainerLayer) {
            let scrollViewDelegate = ensureScrollViewDelegate()
            guard let scrollView else {
                return
            }

            scrollView.scrollsToTop = false
            guard WKRemoteLayerTreeBarrierSetScrollViewDelegate(scrollView, scrollViewDelegate) else {
                return
            }
            scrollView.baseScrollViewDelegate = scrollViewDelegate
            guard configureDeceleration(of: scrollView) else {
                return
            }
        }
        guard let scrollView else {
            return
        }

        var recomputeInsets = scrollingStateNode.hasChangedProperty(.TotalContentsSize)
        if scrollingStateNode.hasChangedProperty(.ReachableContentsSize) {
            let reachableContentsSize = scrollingStateNode.reachableContentsSize()
            let contentSize = CGSize(width: CGFloat(reachableContentsSize.width()), height: CGFloat(reachableContentsSize.height()))
            guard WKRemoteLayerTreeBarrierSetContentSize(scrollView, contentSize) else {
                return
            }
            recomputeInsets = true
        }
        if scrollingStateNode.hasChangedProperty(.ScrollableAreaParams) {
            let params = Self.scrollableAreaParametersOf(scrollingStateNode)
            Self.updateScrollViewForOverscrollBehavior(
                scrollView,
                params.horizontalOverscrollBehavior,
                params.verticalOverscrollBehavior,
                .Yes
            )
        }
        if scrollingStateNode.hasChangedProperty(.ScrollOrigin) {
            recomputeInsets = true
        }

        if recomputeInsets {
            let scrollingNode = mutableScrollingNode().get()
            let scrollOrigin = scrollingNode.scrollOrigin()
            let reachableContentsSize = reachableContentsSize()
            let totalContentsSize = scrollingNode.totalContentsSize()
            var insets = UIEdgeInsets.zero
            // With RTL or bottom-to-top scrolling (non-zero origin), we need extra space on the left or top.
            if scrollOrigin.x() != 0 {
                insets.left = CGFloat(reachableContentsSize.width() - totalContentsSize.width())
            }
            if scrollOrigin.y() != 0 {
                insets.top = CGFloat(reachableContentsSize.height() - totalContentsSize.height())
            }
            WKRemoteLayerTreeBarrierSetContentInset(scrollView, insets)
        }
    }

    @MainActor
    private func configureDeceleration(of scrollView: WKBaseScrollView) -> Bool {
        #if HAVE_UISCROLLVIEW_DECELERATION_TRACKING_BEHAVIOR
        let useAdaptiveDecelerationTracking =
            scrollingCoordinatorProxy().get()?.webPageProxy().preferences().scrollViewAdaptiveDecelerationTrackingEnabled() ?? false
        if useAdaptiveDecelerationTracking {
            guard scrollView.responds(to: Selector(("_setDecelerationTrackingBehavior:"))) else {
                return true
            }
            return WKRemoteLayerTreeBarrierSetAdaptiveDecelerationTracking(scrollView)
        }
        #endif

        guard scrollView.responds(to: Selector(("_setAvoidsJumpOnInterruptedBounce:"))) else {
            return true
        }
        return WKRemoteLayerTreeBarrierSetTracksImmediatelyWhileDecelerating(scrollView, false)
            && WKRemoteLayerTreeBarrierSetAvoidsJumpOnInterruptedBounce(scrollView, true)
    }

    @MainActor
    fileprivate func findActingScrollParent(for scrollView: UIScrollView) -> UIScrollView? {
        assert(scrollView === self.scrollView())

        guard let host = scrollingCoordinatorProxy().get()?.layerTreeHost() else {
            return nil
        }
        return WKRemoteLayerTreeHitTesting.findActingScrollParent(for: scrollView, host: host)
    }

    @MainActor
    fileprivate var shouldAllowPanGestureRecognizerToReceiveTouches: Bool {
        guard let scrollingCoordinatorProxy = scrollingCoordinatorProxy().get() else {
            return true
        }
        return !Self.isSimulatingCompatibilityPointerTouches(scrollingCoordinatorProxy.webPageProxy())
    }

    @MainActor
    fileprivate func computeActiveTouchActions(for gestureRecognizer: UIGestureRecognizer) {
        guard let scrollingCoordinatorProxy = scrollingCoordinatorProxyIOS().get(),
            let touchIdentifier = Optional(
                fromCxx: Self.activeTouchIdentifierForGestureRecognizer(scrollingCoordinatorProxy.webPageProxy(), gestureRecognizer)
            )
        else {
            return
        }
        m_activeTouchActions = scrollingCoordinatorProxy.activeTouchActionsForTouchIdentifier(touchIdentifier)
    }

    @MainActor
    fileprivate func cancelPointers(for gestureRecognizer: UIGestureRecognizer?) {
        guard let scrollingCoordinatorProxy = scrollingCoordinatorProxy().get() else {
            return
        }
        Self.cancelPointersForGestureRecognizer(scrollingCoordinatorProxy.webPageProxy(), gestureRecognizer)
    }

    #if HAVE_UISCROLLVIEW_ASYNCHRONOUS_SCROLL_EVENT_HANDLING
    @MainActor
    fileprivate func handleAsynchronousCancelableScrollEvent(
        _ scrollView: WKBaseScrollView,
        _ update: Any,
        _ completion: @escaping (Bool) -> Void
    ) {
        guard let scrollingCoordinatorProxy = scrollingCoordinatorProxy().get() else {
            return
        }
        Self.handleAsynchronousCancelableScrollEvent(scrollingCoordinatorProxy.webPageProxy(), scrollView, update, completion)
    }
    #endif

    fileprivate func scrollDidEnd() {
        let scrollingNode = mutableScrollingNode().get()
        liveScrollingTree.scrollingTreeNodeDidEndScroll(scrollingNode.scrollingNodeID())
        liveScrollingTree.scrollingTreeNodeDidStopWheelEventScroll(scrollingNode)
    }

    private var liveScrollingTree: WebCore.ScrollingTree {
        guard let scrollingTree = scrollingTree().get() else {
            preconditionFailure("a delegate is used only while its node's tree is alive")
        }
        return scrollingTree
    }
}

@objc
@implementation
extension WKScrollingNodeScrollViewDelegate {
    @nonobjc
    private final let scrollingTreeNodeDelegate: WebKit.WeakPtrScrollingTreeScrollingNodeDelegateIOS
    @nonobjc
    private final var scrollPerfIntervalState: ScrollPerfIntervalState = .Inactive
    @nonobjc
    private final var pendingSnapContentOffset: CGPoint?
    @nonobjc
    private final var isAnimatingToSnapContentOffset = false
    @nonobjc
    private final var inUserInteraction = false

    init(scrollingTreeNodeDelegate delegate: WebKit.ScrollingTreeScrollingNodeDelegateIOS) {
        scrollingTreeNodeDelegate = WebKit.WeakPtrScrollingTreeScrollingNodeDelegateIOS(delegate, .Yes)
        super.init()
    }

    @objc(resignAsDelegateOfScrollViewForLayer:)
    func resignAsDelegateOfScrollView(for layer: CALayer?) {
        // The scrollView may have been adopted by another node, so only clear the delegate if it's ours.
        guard let scrollView = layer?.delegate as? UIScrollView, scrollView.delegate === self else {
            return
        }

        WKRemoteLayerTreeBarrierSetScrollViewDelegate(scrollView, nil)
    }

    #if !USE_BROWSERENGINEKIT
    // swift-format-ignore: NoLeadingUnderscores
    // The name of a private UIKit delegate method.
    @objc(_actingParentScrollViewForScrollView:)
    func _actingParentScrollView(for scrollView: WKBaseScrollView) -> UIScrollView? {
        parentScrollView(for: scrollView)
    }
    #endif

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard let delegate = scrollingTreeNodeDelegate.get() else {
            return
        }

        if let baseScrollView = scrollView as? WKBaseScrollView {
            baseScrollView.updateInteractiveScrollVelocity()
        }

        if scrollPerfIntervalState != .Inactive && scrollView._wk_isScrolledBeyondExtents {
            endScrollPerfInterval()
        }

        delegate.scrollViewDidScroll(WebCore.FloatPoint(scrollView.contentOffset), inUserInteraction)
    }

    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
        guard let delegate = scrollingTreeNodeDelegate.get() else {
            return
        }

        if delegate.isScrollingPerformanceTestingEnabled() {
            if scrollPerfIntervalState == .Momentum {
                endScrollPerfInterval()
            }
            if scrollPerfIntervalState == .Inactive {
                beginScrollPerfInterval(.FingerDown)
            }
        }

        inUserInteraction = true
        pendingSnapContentOffset = nil
        isAnimatingToSnapContentOffset = false

        if scrollView.panGestureRecognizer.state == .began {
            delegate.scrollViewWillStartPanGesture()
        }
        delegate.scrollWillStart()
    }

    func scrollViewWillEndDragging(
        _ scrollView: UIScrollView,
        withVelocity velocity: CGPoint,
        proposedTargetContentOffset: CGPoint
    ) -> CGPoint {
        guard let delegate = scrollingTreeNodeDelegate.get() else {
            return proposedTargetContentOffset
        }

        var targetContentOffset = proposedTargetContentOffset
        adjustTargetContentOffset(&targetContentOffset, of: scrollView, withVelocity: velocity, for: delegate)
        return targetContentOffset
    }

    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate: Bool) {
        guard let delegate = scrollingTreeNodeDelegate.get() else {
            return
        }

        if delegate.isScrollingPerformanceTestingEnabled() {
            if scrollPerfIntervalState == .FingerDown {
                endScrollPerfInterval()
            }
            if willDecelerate && scrollPerfIntervalState == .Inactive {
                beginScrollPerfInterval(.Momentum)
            }
        }

        if let pendingSnapContentOffset = pendingSnapContentOffset.take(), !willDecelerate {
            isAnimatingToSnapContentOffset = true
            scrollView.setContentOffset(pendingSnapContentOffset, animated: true)
            return
        }

        if inUserInteraction && !willDecelerate {
            endUserInteraction(in: scrollView, for: delegate)
            delegate.scrollDidEnd()
        }
    }

    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
        guard let delegate = scrollingTreeNodeDelegate.get() else {
            return
        }

        if delegate.isScrollingPerformanceTestingEnabled() && scrollPerfIntervalState == .Momentum {
            endScrollPerfInterval()
        }

        if inUserInteraction {
            endUserInteraction(in: scrollView, for: delegate)
            delegate.scrollDidEnd()
        }
    }

    func scrollViewDidEndScrollingAnimation(_ scrollView: UIScrollView) {
        guard let delegate = scrollingTreeNodeDelegate.get() else {
            return
        }

        if exchange(&isAnimatingToSnapContentOffset, with: false) && inUserInteraction {
            endUserInteraction(in: scrollView, for: delegate)
        }

        delegate.scrollDidEnd()
    }

    @objc(scrollViewWillBeginZooming:withView:)
    func scrollViewWillBeginZooming(_ scrollView: UIScrollView, with view: UIView?) {
        cancelPointers(for: scrollView.pinchGestureRecognizer)
    }

    // MARK: WKBaseScrollViewDelegate

    @objc(shouldAllowPanGestureRecognizerToReceiveTouchesInScrollView:)
    func shouldAllowPanGestureRecognizerToReceiveTouches(in scrollView: WKBaseScrollView) -> Bool {
        guard let delegate = scrollingTreeNodeDelegate.get() else {
            return true
        }

        return delegate.shouldAllowPanGestureRecognizerToReceiveTouches
    }

    @objc(axesToPreventScrollingForPanGestureInScrollView:)
    func axesToPreventScrollingForPanGesture(in scrollView: WKBaseScrollView) -> UIAxis {
        guard let delegate = scrollingTreeNodeDelegate.get() else {
            return []
        }

        let panGestureRecognizer = scrollView.panGestureRecognizer
        delegate.computeActiveTouchActions(for: panGestureRecognizer)

        let touchActions = TouchActions(rawValue: delegate.activeTouchActions().toRaw())
        if touchActions.isEmpty {
            cancelPointers(for: panGestureRecognizer)
            return []
        }

        if !touchActions.isDisjoint(with: [.auto, .manipulation]) {
            return []
        }

        var axesToPrevent: UIAxis = []
        if !touchActions.contains(.panX) {
            axesToPrevent.insert(.horizontal)
        }
        if !touchActions.contains(.panY) {
            axesToPrevent.insert(.vertical)
        }

        let translation = panGestureRecognizer.translation(in: scrollView)
        if (touchActions.contains(.panX) && abs(translation.x) > .ulpOfOne)
            || (touchActions.contains(.panY) && abs(translation.y) > .ulpOfOne)
        {
            cancelPointers(for: panGestureRecognizer)
        }

        return axesToPrevent
    }

    // MARK: WKBEScrollViewDelegate

    // The module's view of WKBrowserEngineDefinitions.h names BrowserEngineKit's scroll view types only where
    // BrowserEngineKit is used outside the simulator.
    #if USE_BROWSERENGINEKIT && (!WTF_PLATFORM_IOS_SIMULATOR || HAVE_WEBGPU_IOS_SIMULATOR_OPENGL_SUPPORT)
    func parentScrollView(for scrollView: BEScrollView) -> BEScrollView? {
        actingParentScrollView(for: scrollView) as? BEScrollView
    }

    #if HAVE_UISCROLLVIEW_ASYNCHRONOUS_SCROLL_EVENT_HANDLING
    func scrollView(
        _ scrollView: WKBaseScrollView,
        handle update: BEScrollViewScrollUpdate,
        completion: @escaping (Bool) -> Void
    ) {
        guard let delegate = scrollingTreeNodeDelegate.get() else {
            return
        }

        delegate.handleAsynchronousCancelableScrollEvent(scrollView, update, completion)
    }
    #endif
    #else
    @objc(parentScrollViewForScrollView:)
    func parentScrollView(for scrollView: UIScrollView) -> UIScrollView? {
        #if USE_BROWSERENGINEKIT
        actingParentScrollView(for: scrollView) as? BEScrollView
        #else
        actingParentScrollView(for: scrollView)
        #endif
    }

    #if HAVE_UISCROLLVIEW_ASYNCHRONOUS_SCROLL_EVENT_HANDLING
    @objc(scrollView:handleScrollUpdate:completion:)
    func scrollView(
        _ scrollView: WKBaseScrollView,
        handle update: UIScrollEvent,
        completion: @escaping (Bool) -> Void
    ) {
        guard let delegate = scrollingTreeNodeDelegate.get() else {
            return
        }

        delegate.handleAsynchronousCancelableScrollEvent(scrollView, update, completion)
    }

    #if !USE_BROWSERENGINEKIT
    // swift-format-ignore: NoLeadingUnderscores
    // The name of a private UIKit delegate method.
    @objc(_scrollView:asynchronouslyHandleScrollEvent:completion:)
    func _scrollView(
        _ scrollView: WKChildScrollView,
        asynchronouslyHandle scrollEvent: UIScrollEvent,
        completion: @escaping (Bool) -> Void
    ) {
        self.scrollView(scrollView, handle: scrollEvent, completion: completion)
    }
    #endif
    #endif
    #endif
}

extension WKScrollingNodeScrollViewDelegate {
    private struct TouchActions: OptionSet {
        let rawValue: UInt8

        static let auto = Self(rawValue: WebCore.TouchAction.Auto.rawValue)
        static let manipulation = Self(rawValue: WebCore.TouchAction.Manipulation.rawValue)
        static let panX = Self(rawValue: WebCore.TouchAction.PanX.rawValue)
        static let panY = Self(rawValue: WebCore.TouchAction.PanY.rawValue)
    }

    private func beginScrollPerfInterval(_ state: ScrollPerfIntervalState) {
        WebKit.ScrollingTreeScrollingNodeDelegateIOS.beginScrollingPerformanceTestInterval(state)
        scrollPerfIntervalState = state
    }

    private func endScrollPerfInterval() {
        WebKit.ScrollingTreeScrollingNodeDelegateIOS.endScrollingPerformanceTestInterval(scrollPerfIntervalState)
        scrollPerfIntervalState = .Inactive
    }

    private func endUserInteraction(in scrollView: UIScrollView, for delegate: WebKit.ScrollingTreeScrollingNodeDelegateIOS) {
        inUserInteraction = false
        delegate.scrollViewDidScroll(WebCore.FloatPoint(scrollView.contentOffset), inUserInteraction)
    }

    private func actingParentScrollView(for scrollView: UIScrollView) -> UIScrollView? {
        guard let delegate = scrollingTreeNodeDelegate.get() else {
            return nil
        }

        // An "acting parent" is a non-ancestor scrolling parent. We tell this to UIKit so it can propagate scrolls correctly.
        return delegate.findActingScrollParent(for: scrollView)
    }

    private func cancelPointers(for gestureRecognizer: UIGestureRecognizer?) {
        guard let delegate = scrollingTreeNodeDelegate.get() else {
            return
        }

        delegate.cancelPointers(for: gestureRecognizer)
    }

    private func adjustTargetContentOffset(
        _ targetContentOffset: inout CGPoint,
        of scrollView: UIScrollView,
        withVelocity velocity: CGPoint,
        for delegate: WebKit.ScrollingTreeScrollingNodeDelegateIOS
    ) {
        if !scrollView.isZooming {
            let touchActions = TouchActions(rawValue: delegate.activeTouchActions().toRaw())
            delegate.clearActiveTouchActions()

            if !touchActions.isEmpty && touchActions.isDisjoint(with: [.auto, .manipulation]) {
                let axesToPreventMomentumScrolling = (scrollView as? WKBaseScrollView)?.axesToPreventMomentumScrolling ?? []
                if !touchActions.contains(.panX) || axesToPreventMomentumScrolling.contains(.horizontal) {
                    targetContentOffset.x = scrollView.contentOffset.x
                }
                if !touchActions.contains(.panY) || axesToPreventMomentumScrolling.contains(.vertical) {
                    targetContentOffset.y = scrollView.contentOffset.y
                }
            }
        }

        let scrollingNode = delegate.mutableScrollingNode().get()
        let originalHorizontalSnapPosition = Optional(fromCxx: scrollingNode.currentHorizontalSnapPointIndex())
        let originalVerticalSnapPosition = Optional(fromCxx: scrollingNode.currentVerticalSnapPointIndex())

        let viewportSize = WebCore.FloatSize(Float(scrollView.bounds.width), Float(scrollView.bounds.height))
        let snapOffsetsInfo = scrollingNode.snapOffsetsInfoValue()
        if !snapOffsetsInfo.horizontalSnapOffsets.isEmpty() {
            let closest = snapOffsetsInfo.closestSnapOffset(
                .Horizontal,
                viewportSize,
                WebCore.FloatPoint(targetContentOffset),
                Float(velocity.x),
                .init(Float(scrollView.contentOffset.x)),
                .Closest
            )
            scrollingNode.setCurrentHorizontalSnapPointIndex(closest.second)
            if targetContentOffset.x >= 0 && targetContentOffset.x <= scrollView.contentSize.width {
                targetContentOffset.x = CGFloat(closest.first)
            }
        }

        if !snapOffsetsInfo.verticalSnapOffsets.isEmpty() {
            let closest = snapOffsetsInfo.closestSnapOffset(
                .Vertical,
                viewportSize,
                WebCore.FloatPoint(targetContentOffset),
                Float(velocity.y),
                .init(Float(scrollView.contentOffset.y)),
                .Closest
            )
            scrollingNode.setCurrentVerticalSnapPointIndex(closest.second)
            if targetContentOffset.y >= 0 && targetContentOffset.y <= scrollView.contentSize.height {
                targetContentOffset.y = CGFloat(closest.first)
            }
        }

        // FIXME: Remove this workaround once UIKit no longer decelerates very slowly towards a target that lies against the
        // direction of the velocity (rdar://189252768). This happens when flicking past the last snap position. Stop the
        // momentum here and animate to the snap position once dragging ends.
        let currentContentOffset = scrollView.contentOffset
        if !snapOffsetsInfo.isEmpty()
            && ((targetContentOffset.x - currentContentOffset.x) * velocity.x < 0
                || (targetContentOffset.y - currentContentOffset.y) * velocity.y < 0)
        {
            pendingSnapContentOffset = targetContentOffset
            targetContentOffset = currentContentOffset
        }

        let horizontalSnapPosition = scrollingNode.currentHorizontalSnapPointIndex()
        let verticalSnapPosition = scrollingNode.currentVerticalSnapPointIndex()
        if originalHorizontalSnapPosition != Optional(fromCxx: horizontalSnapPosition)
            || originalVerticalSnapPosition != Optional(fromCxx: verticalSnapPosition)
        {
            delegate.currentSnapPointIndicesDidChange(horizontalSnapPosition, verticalSnapPosition)
        }
    }
}

#endif // WTF_PLATFORM_IOS_FAMILY
