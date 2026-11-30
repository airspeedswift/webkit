// Copyright (C) 2014-2015 Apple Inc. All rights reserved.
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

// Called on the main thread, where iOS commits and scrolls its scrolling tree.
extension WebKit.RemoteScrollingCoordinatorProxyIOS {
    @cxx
    @implementation
    func currentLayoutViewport() -> WebCore.FloatRect {
        // FIXME: does this give a different value to the last value pushed onto us?
        let page = webPageProxy()
        return page.computeLayoutViewportRect(
            page.unobscuredContentRect(),
            page.unobscuredContentRectRespectingInputViewBounds(),
            page.layoutViewportRect(),
            page.displayedContentScale(),
            .Unconstrained
        )
    }

    @cxx
    @implementation
    override func scrollingTreeNodeWillStartPanGesture(_ nodeID: WebCore.ScrollingNodeID) {
        webPageProxy().scrollingNodeScrollViewWillStartPanGesture(nodeID)
    }

    @cxx
    @implementation
    override func scrollingTreeNodeWillStartScroll(_ nodeID: WebCore.ScrollingNodeID) {
        webPageProxy().scrollingNodeScrollWillStartScroll(WebCore.OptionalScrollingNodeID(nodeID))

        addNodeWithActiveUserScroll(nodeID)
        sendUIStateChangedIfNecessary()
    }

    #if ENABLE_OVERLAY_REGIONS_IN_EVENT_REGION
    @cxx
    @implementation
    override func overlayRegionsEnabledChanged() {
        m_needsOverlayRegionScrollViewSelection = true
        #if ENABLE_OVERLAY_REGIONS_REMOTE_EFFECT
        selectOverlayRegionScrollViewIfNeeded()
        #else
        updateOverlayRegions(WebKit.PlatformLayerIdentifierVector())
        #endif
    }
    #endif

    // This is not called for the main scroll view.
    @cxx
    @implementation
    override func scrollingTreeNodeDidEndScroll(_ nodeID: WebCore.ScrollingNodeID) {
        webPageProxy().scrollingNodeScrollDidEndScroll(WebCore.OptionalScrollingNodeID(nodeID))

        removeNodeWithActiveUserScroll(nodeID)
        sendUIStateChangedIfNecessary()

        #if ENABLE_GAZE_GLOW_FOR_INTERACTION_REGIONS
        drawingAreaIOS().updateDeferredInteractionRegions()
        #endif
    }

    @cxx
    @implementation
    override func setRootNodeIsInUserScroll(_ value: Bool) {
        // FIXME: Locking
        guard let rootNode = mainFrameScrollingNode else {
            return
        }

        if value {
            addNodeWithActiveUserScroll(rootNode.scrollingNodeID())
        } else {
            removeNodeWithActiveUserScroll(rootNode.scrollingNodeID())
        }

        sendUIStateChangedIfNecessary()
    }

    @cxx
    @implementation
    func activeTouchActionsForTouchIdentifier(_ touchIdentifier: UInt32) -> WebKit.TouchActionSet {
        m_touchActionsByTouchIdentifier.get(touchIdentifier)
    }

    @cxx
    @implementation
    func clearTouchActionsForTouchIdentifier(_ touchIdentifier: UInt32) {
        m_touchActionsByTouchIdentifier.remove(touchIdentifier)
    }

    #if ENABLE_THREADED_ANIMATIONS
    @cxx
    @implementation
    override func progressBasedTimelinesWereUpdatedForNode(_ node: borrowing WebCore.ScrollingTreeScrollingNode) {
        let scrollingNodeID = node.scrollingNodeID()
        updateAnimationStacks { $0.isDependentOnScrollingNodeWithID(scrollingNodeID) }
    }
    #endif

    @cxx
    @implementation
    override func displayDidRefresh(_: WebCore.PlatformDisplayID) {
        #if ENABLE_THREADED_ANIMATIONS
        updateTimeDependentAnimationStacks()
        drawingAreaIOS().updateHighImpactMonotonicAnimations()
        #endif
    }

    // MARK: Main frame scroll snapping

    @cxx
    @implementation
    func adjustTargetScrollOffsetForSnapping(
        _ maxScrollOffset: CGSize,
        _ zoomScale: CGFloat,
        _ velocity: CGPoint,
        _ currentScrollOffset: CGPoint,
        _ targetScrollOffset: CGPoint
    ) -> CGPoint {
        guard let rootNode = mainFrameScrollingNode else {
            return targetScrollOffset
        }

        var targetScrollOffset = targetScrollOffset

        // The bounds checking with maxScrollOffsets is to ensure that we won't interfere with rubber-banding when scrolling to the edge of the page.
        if rootNode.shouldSnapForMainFrameScrolling(.Horizontal) {
            let snap = closestSnapOffsetForMainFrameScrolling(
                .Horizontal,
                zoomScale,
                currentScrollOffset.x,
                WebCore.FloatPoint(targetScrollOffset),
                Float(velocity.x)
            )
            if targetScrollOffset.x > 0 && targetScrollOffset.x < maxScrollOffset.width {
                targetScrollOffset.x = CGFloat(min(snap.offset, Float(maxScrollOffset.width)))
            }

            rootNode.setCurrentHorizontalSnapPointIndex(snap.index)
        }

        if rootNode.shouldSnapForMainFrameScrolling(.Vertical) {
            let snap = closestSnapOffsetForMainFrameScrolling(
                .Vertical,
                zoomScale,
                currentScrollOffset.y,
                WebCore.FloatPoint(targetScrollOffset),
                Float(velocity.y)
            )
            if targetScrollOffset.y > 0 && targetScrollOffset.y < maxScrollOffset.height {
                targetScrollOffset.y = CGFloat(min(snap.offset, Float(maxScrollOffset.height)))
            }

            rootNode.setCurrentVerticalSnapPointIndex(snap.index)
        }

        return targetScrollOffset
    }

    @cxx
    @implementation
    func shouldSetScrollViewDecelerationRateFast() -> Bool {
        guard let rootNode = mainFrameScrollingNode else {
            return false
        }

        return rootNode.shouldSnapForMainFrameScrolling(.Horizontal) || rootNode.shouldSnapForMainFrameScrolling(.Vertical)
    }

    @cxx
    @implementation
    func hasActiveSnapPoint() -> Bool {
        guard let rootNode = mainFrameScrollingNode else {
            return false
        }

        let snapOffsetsInfo = rootNode.snapOffsetsInfoValue()
        let horizontal = snapOffsetsInfo.horizontalSnapOffsets
        let vertical = snapOffsetsInfo.verticalSnapOffsets

        if horizontal.isEmpty() && vertical.isEmpty() {
            return false
        }

        if !horizontal.isEmpty(), let index = Optional(fromCxx: rootNode.currentHorizontalSnapPointIndex()),
            Int(index) >= horizontal.size()
        {
            return false
        }
        if !vertical.isEmpty(), let index = Optional(fromCxx: rootNode.currentVerticalSnapPointIndex()),
            Int(index) >= vertical.size()
        {
            return false
        }

        return true
    }

    @cxx
    @implementation
    func scrollOffsetSnappedToNearestSnapPoint(_ currentScrollOffset: CGPoint, _ zoomScale: CGFloat) -> CGPoint {
        assert(hasActiveSnapPoint())

        guard let rootNode = mainFrameScrollingNode else {
            return currentScrollOffset
        }

        let snapOffsetsInfo = rootNode.snapOffsetsInfoValue()
        var currentScrollOffset = currentScrollOffset

        // The bounds checking with maxScrollOffsets is to ensure that we won't interfere with rubber-banding when scrolling to the edge of the page.
        let horizontal = snapOffsetsInfo.horizontalSnapOffsets
        if let index = Optional(fromCxx: rootNode.currentHorizontalSnapPointIndex()), Int(index) < horizontal.size() {
            currentScrollOffset.x = CGFloat(horizontal[Int(index)].offset) * zoomScale
        }

        let vertical = snapOffsetsInfo.verticalSnapOffsets
        if let index = Optional(fromCxx: rootNode.currentVerticalSnapPointIndex()), Int(index) < vertical.size() {
            currentScrollOffset.y = CGFloat(vertical[Int(index)].offset) * zoomScale
        }

        return currentScrollOffset
    }

    @cxx
    @implementation
    func updateSnapIndicesForMainFrameOffset(_ scrollOffset: CGPoint, _ zoomScale: CGFloat) {
        guard let rootNode = mainFrameScrollingNode else {
            return
        }

        if rootNode.shouldSnapForMainFrameScrolling(.Horizontal) {
            let snap = closestSnapOffsetForMainFrameScrolling(
                .Horizontal,
                zoomScale,
                scrollOffset.x,
                WebCore.FloatPoint(scrollOffset),
                0
            )
            rootNode.setCurrentHorizontalSnapPointIndex(snap.index)
        }

        if rootNode.shouldSnapForMainFrameScrolling(.Vertical) {
            let snap = closestSnapOffsetForMainFrameScrolling(
                .Vertical,
                zoomScale,
                scrollOffset.y,
                WebCore.FloatPoint(scrollOffset),
                0
            )
            rootNode.setCurrentVerticalSnapPointIndex(snap.index)
        }
    }

    private var mainFrameScrollingNode: WebCore.ScrollingTreeFrameScrollingNode? {
        unsafe scrollingTree().rootNode() // U5(main thread): its structure is written only on the main thread
    }

    private func closestSnapOffsetForMainFrameScrolling(
        _ axis: WebCore.ScrollEventAxis,
        _ zoomScale: CGFloat,
        _ currentScrollOffset: CGFloat,
        _ scrollDestination: WebCore.FloatPoint,
        _ velocity: Float
    ) -> (offset: Float, index: WebCore.OptionalSnapPointIndex) {
        guard let rootNode = mainFrameScrollingNode else {
            preconditionFailure("snapping is computed only while the main frame has a scrolling node")
        }

        var scrollDestination = scrollDestination
        scrollDestination.scale(Float(1.0 / zoomScale))
        let scaledCurrentScrollOffset = Float(currentScrollOffset / zoomScale)
        let closest = rootNode.snapOffsetsInfoValue()
            .closestSnapOffset(
                axis,
                rootNode.layoutViewport().size(),
                scrollDestination,
                velocity,
                .init(scaledCurrentScrollOffset),
                .Closest
            )
        return (Float(CGFloat(closest.first) * zoomScale), closest.second)
    }
}

// The layers of the scrolling state nodes a commit brings: the web process sends layer IDs, and each layer property the
// commit changed is pointed at the UI process's layer for its ID, before the scrolling tree commits the state tree. The
// node's own layer and its scroll container layer are left as they are when the host has no node for the ID; the others
// become nil. Called on the main thread.
extension WebKit.RemoteScrollingCoordinatorProxyIOS {
    @cxx
    @implementation
    func connectLayersOfStateNode(_ node: WebCore.ScrollingStateNode, _ layerTreeHost: borrowing WebKit.RemoteLayerTreeHost) {
        if node.hasChangedProperty(.Layer) {
            let platformLayerID = WebKit.RemoteScrollingCoordinatorProxy.layerIDOfStateNode(node, .Layer)
            if let remoteLayerTreeNode = layerTreeHost.nodeForID(platformLayerID) {
                WebKit.RemoteScrollingCoordinatorProxy.setLayerOfStateNode(node, .Layer, remoteLayerTreeNode.layer())
            }
            #if ENABLE_OVERLAY_REGIONS_IN_EVENT_REGION
            if let layerID = platformLayerID.value {
                let nodeID = node.scrollingNodeID()
                if node.isFixedNode() || node.isStickyNode() {
                    addFixedOrStickyOverlayRegionNode(layerID, nodeID)
                    #if ENABLE_OVERLAY_REGIONS_REMOTE_EFFECT
                    addOverlayRegionLayerIDOfFixedOrStickyNode(nodeID, layerID)
                    updateOverlayRegionForNode(nodeID)
                    #endif
                }
                if node.isScrollingNode() {
                    addOverlayRegionScrollingNode(layerID, nodeID)
                    m_needsOverlayRegionScrollViewSelection = true
                }
            }
            #endif
        }

        #if ENABLE_OVERLAY_REGIONS_IN_EVENT_REGION
        if node.hasChangedProperty(.SnapOffsetsInfo)
            || node.hasChangedProperty(.TotalContentsSize)
            || node.hasChangedProperty(.ScrollableAreaParams)
            || node.hasChangedProperty(.ScrollContainerLayer)
            || node.hasChangedProperty(.ScrolledContentsLayer)
        {
            m_needsOverlayRegionScrollViewSelection = true
        }
        if node.hasChangedProperty(.TotalContentsSize) {
            m_needsOverlayRegionBehaviorUpdate = true
        }
        #endif

        switch node.nodeType() {
        case .Overflow, .PluginScrolling:
            Self.connectLayerIfHostHasNode(.ScrollContainerLayer, of: node, layerTreeHost)
            Self.connectLayer(.ScrolledContentsLayer, of: node, layerTreeHost)
        case .MainFrame, .Subframe:
            Self.connectLayerIfHostHasNode(.ScrollContainerLayer, of: node, layerTreeHost)
            Self.connectLayer(.ScrolledContentsLayer, of: node, layerTreeHost)
            Self.connectLayer(.CounterScrollingLayer, of: node, layerTreeHost)
            // FIXME: we should never have header and footer layers coming from the WebProcess.
            Self.connectLayer(.HeaderLayer, of: node, layerTreeHost)
            Self.connectLayer(.FooterLayer, of: node, layerTreeHost)
        case .Sticky:
            Self.connectLayer(.ViewportAnchorLayer, of: node, layerTreeHost)
        default:
            break
        }
    }

    private static func connectLayer(
        _ property: WebCore.ScrollingStateNodeProperty,
        of node: WebCore.ScrollingStateNode,
        _ layerTreeHost: borrowing WebKit.RemoteLayerTreeHost
    ) {
        guard node.hasChangedProperty(property) else {
            return
        }
        let layerID = WebKit.RemoteScrollingCoordinatorProxy.layerIDOfStateNode(node, property)
        WebKit.RemoteScrollingCoordinatorProxy.setLayerOfStateNode(node, property, layerTreeHost.layerForID(layerID).get())
    }

    private static func connectLayerIfHostHasNode(
        _ property: WebCore.ScrollingStateNodeProperty,
        of node: WebCore.ScrollingStateNode,
        _ layerTreeHost: borrowing WebKit.RemoteLayerTreeHost
    ) {
        guard node.hasChangedProperty(property),
            let remoteLayerTreeNode = layerTreeHost.nodeForID(WebKit.RemoteScrollingCoordinatorProxy.layerIDOfStateNode(node, property))
        else {
            return
        }
        WebKit.RemoteScrollingCoordinatorProxy.setLayerOfStateNode(node, property, remoteLayerTreeNode.layer())
    }
}

// MARK: Overlay regions

#if ENABLE_OVERLAY_REGIONS_IN_EVENT_REGION
// Called on the main thread, after a layer tree commit or a change of the overlay regions preference.
extension WebKit.RemoteScrollingCoordinatorProxyIOS {
    @cxx
    @implementation
    @MainActor
    func updateOverlayRegionsAfterLayersWereDestroyed(_ destroyedLayers: WebKit.OverlayRegionDestroyedLayerIDs) {
        // Iterates a copy: iterating the parameter in place needs an unsafe for-in.
        let layerIDs = destroyedLayers
        for layerID in layerIDs {
            #if ENABLE_OVERLAY_REGIONS_REMOTE_EFFECT
            if let nodeID = m_fixedAndStickyScrollingNodesByLayerID.takeOptional(layerID).value {
                m_layerIDsByFixedAndStickyScrollingNodeID.remove(nodeID)
            }
            #else
            _ = m_fixedAndStickyScrollingNodesByLayerID.remove(layerID)
            #endif
            if m_scrollingNodesByLayerID.remove(layerID) {
                m_needsOverlayRegionScrollViewSelection = true
            }
        }

        selectOverlayRegionScrollViewIfNeeded()
        #if !ENABLE_OVERLAY_REGIONS_REMOTE_EFFECT
        updateOverlayRegionLayers()
        #endif
    }

    @cxx
    @implementation
    @MainActor
    func selectOverlayRegionScrollViewIfNeeded() {
        guard m_needsOverlayRegionScrollViewSelection else {
            return
        }

        m_needsOverlayRegionScrollViewSelection = false
        let needsBehaviorUpdate = m_needsOverlayRegionBehaviorUpdate
        m_needsOverlayRegionBehaviorUpdate = false

        let page = webPageProxy()

        var newSelectedScrollView: WKBaseScrollView? = nil

        if page.preferences().overlayRegionsEnabled() {
            guard let cocoaView = page.cocoaView().get() else {
                return
            }

            // The web view's scroll view is a WKScrollView, a WKBaseScrollView.
            guard let mainScrollView = cocoaView.scrollView as? WKBaseScrollView else {
                return
            }

            let rootNode = unsafe scrollingTree().rootNode() // U5(main thread): its structure is written only on the main thread
            if hasScrollableOrZoomedMainFrame()
                && overlayRegionScrollViewCanHaveOverlayRegions(mainScrollView, mainScrollView)
                && rootNode?.snapOffsetsInfoValue().isEmpty() == true
            {
                newSelectedScrollView = mainScrollView
            } else {
                var candidateScrollViews: [WKBaseScrollView] = []
                let candidateNodeIDs = overlayRegionCandidateNodeIDs()
                for scrollingNodeID in candidateNodeIDs {
                    let treeNode = unsafe scrollingTree().nodeForID(.init(scrollingNodeID)) // U5(main thread): written only there
                    guard let scrollingNode = treeNode.flatMap({ WebCore.asScrollingTreeScrollingNode($0) }) else {
                        continue
                    }
                    if let scrollView = scrollViewForScrollingNodeID(.init(scrollingNodeID)) as? WKBaseScrollView,
                        scrollingNode.snapOffsetsInfoValue().isEmpty()
                    {
                        candidateScrollViews.append(scrollView)
                    }
                }

                candidateScrollViews.sort { first, second in
                    first.frame.size.width * first.frame.size.height > second.frame.size.width * second.frame.size.height
                }

                newSelectedScrollView = candidateScrollViews.first {
                    overlayRegionScrollViewCanHaveOverlayRegions($0, mainScrollView)
                }
            }
        }

        let selectedScrollView = m_selectedOverlayRegionScrollView.get()
        if newSelectedScrollView === selectedScrollView {
            if let newSelectedScrollView, needsBehaviorUpdate {
                newSelectedScrollView._updateOverlayRegionsBehavior(true)
            }
            return
        }

        if let selectedScrollView {
            selectedScrollView._updateOverlayRegionsBehavior(false)
            #if !ENABLE_OVERLAY_REGIONS_REMOTE_EFFECT
            m_lastOverlayRegionRects.clear()
            #endif
        }

        if let newSelectedScrollView {
            newSelectedScrollView._updateOverlayRegionsBehavior(true)

            var relatedLayers = WebKit.OverlayRegionRelatedLayerSet()
            let candidateNodeIDs = overlayRegionCandidateNodeIDs()
            for scrollingNodeID in candidateNodeIDs where scrollViewForScrollingNodeID(.init(scrollingNodeID)) === newSelectedScrollView {
                let relatedNodeIDs = overflowRelatedNodeIDs(scrollingNodeID)
                for relatedNodeID in relatedNodeIDs {
                    let treeNode = unsafe scrollingTree().nodeForID(.init(relatedNodeID)) // U5(main thread): written only there
                    if let proxyNode = treeNode.flatMap({ WebCore.asScrollingTreeOverflowScrollProxyNode($0) }),
                        let layer = proxyNode.layer(),
                        let layerID = WebKit.RemoteLayerTreeNode.layerID(layer).value
                    {
                        relatedLayers.addVoid(layerID)
                    }
                }
                break
            }

            if !relatedLayers.isEmpty() {
                newSelectedScrollView._associateRelatedLayers(
                    forOverlayRegions: relatedLayers,
                    with: drawingAreaIOS().remoteLayerTreeHost()
                )
            }
        }

        m_selectedOverlayRegionScrollView = .init(newSelectedScrollView)

        #if ENABLE_OVERLAY_REGIONS_REMOTE_EFFECT
        updateAllFixedAndStickyOverlayRegions()
        #endif
    }

    #if !ENABLE_OVERLAY_REGIONS_REMOTE_EFFECT
    @cxx
    @implementation
    @MainActor
    func updateOverlayRegionLayers() {
        let page = webPageProxy()
        guard page.preferences().overlayRegionsEnabled() else {
            return
        }

        guard let targetScrollView = m_selectedOverlayRegionScrollView.get() else {
            m_lastOverlayRegionRects.clear()
            return
        }

        let stable = page.cocoaView().get()?._is(inStableState: targetScrollView) ?? false
        guard stable else {
            return
        }

        let layerTreeHost = drawingAreaIOS().remoteLayerTreeHost()

        var overlayRegionRects = WebKit.OverlayRegionRectSet()

        var cachedTargetScrollViewAncestors: Set<UIView>? = nil
        func targetScrollViewAncestors() -> Set<UIView> {
            if let cachedTargetScrollViewAncestors {
                return cachedTargetScrollViewAncestors
            }
            var ancestors = Set<UIView>()
            var scrollViewAncestor = targetScrollView.superview
            while let ancestor = scrollViewAncestor {
                ancestors.insert(ancestor)
                if ancestor is WKWebView {
                    break
                }
                scrollViewAncestor = ancestor.superview
            }
            cachedTargetScrollViewAncestors = ancestors
            return ancestors
        }

        func clip(_ region: inout WebCore.Region, to ancestor: UIView, in overlayView: UIView) {
            if ancestor.clipsToBounds || ancestor.layer.mask != nil {
                let ancestorRect = ancestor.convert(ancestor.bounds, to: overlayView)
                region.intersect(WebCore.Region(WebCore.enclosingIntRect(WebCore.FloatRect(ancestorRect))))
            }
        }

        func traverseAndAddRects(_ node: WebKit.RemoteLayerTreeNode?, _ enclosingScrollView: WKBaseScrollView?) {
            guard let node, let overlayView = node.uiView() else {
                return
            }
            if overlayView is WKBaseScrollView {
                return
            }

            var enclosingScrollView = enclosingScrollView
            func traverse() {
                for sublayer in node.layer()?.sublayers ?? [] {
                    traverseAndAddRects(WebKit.RemoteLayerTreeNode.forCALayer(sublayer), enclosingScrollView)
                }
            }

            var clippedRegion = Self.eventRegionOf(node)

            // Simply traverse containers without event regions.
            if clippedRegion.isEmpty() {
                traverse()
                return
            }

            var needsClipping = true

            if enclosingScrollView == nil {
                var overlayAncestors = Set<UIView>()
                var nextAncestor: UIView? = overlayView
                while let overlayAncestor = nextAncestor {
                    overlayAncestors.insert(overlayAncestor)
                    clip(&clippedRegion, to: overlayAncestor, in: overlayView)
                    if let scrollView = overlayAncestor as? WKBaseScrollView {
                        enclosingScrollView = scrollView
                        break
                    }
                    nextAncestor = overlayAncestor.superview
                }
                needsClipping = false

                guard let enclosingScrollView else {
                    return
                }

                // Ignore this subtree.
                if enclosingScrollView !== targetScrollView
                    && !overlayRegionDrawsAboveScrollView(overlayAncestors, targetScrollViewAncestors())
                {
                    return
                }
            }

            if needsClipping {
                var nextAncestor: UIView? = overlayView
                while let overlayAncestor = nextAncestor {
                    clip(&clippedRegion, to: overlayAncestor, in: overlayView)
                    if overlayAncestor === enclosingScrollView {
                        break
                    }
                    nextAncestor = overlayAncestor.superview
                }
            }

            let frame = targetScrollView.frame
            let toView = targetScrollView.superview
            let regionRects = clippedRegion.rects()
            for regionRect in regionRects {
                let rect = overlayView.convert(overlayRegionCGRect(regionRect), to: toView)
                let offsetRect = rect.offsetBy(dx: -frame.origin.x, dy: -frame.origin.y)
                overlayRegionRects.addVoid(WebCore.enclosingIntRect(WebCore.FloatRect(offsetRect)))
            }

            traverse()
        }

        // Iterates a copy: iterating the container in place needs an unsafe for-in.
        let fixedAndStickyNodes = m_fixedAndStickyScrollingNodesByLayerID
        for layerAndNodeID in fixedAndStickyNodes {
            let treeNode = unsafe scrollingTree().nodeForID(.init(layerAndNodeID.value)) // U5(main thread): written only there
            if let stickyNode = treeNode.flatMap({ WebCore.asScrollingTreeStickyNode($0) }) {
                let isSticking = unsafe stickyNode.isCurrentlySticking() // U5(main thread): written only there
                if !isSticking {
                    continue
                }
            }

            traverseAndAddRects(layerTreeHost.nodeForID(.init(layerAndNodeID.key)), nil)
        }

        if setLastOverlayRegionRectsIfChanged(overlayRegionRects) {
            targetScrollView._updateOverlayRegionRects(overlayRegionRects, whileStable: stable)
        }
    }
    #endif
}

@MainActor
private func overlayRegionScrollViewCanHaveOverlayRegions(
    _ scrollView: WKBaseScrollView,
    _ mainScrollView: WKBaseScrollView
) -> Bool {
    if !scrollView._hasEnoughContentForOverlayRegions() {
        return false
    }

    if scrollView === mainScrollView {
        return true
    }

    let mainScrollViewArea = mainScrollView.bounds.size.width * mainScrollView.bounds.size.height
    let scrollViewArea = scrollView.bounds.size.width * scrollView.bounds.size.height
    return scrollViewArea > mainScrollViewArea / 2
}

// Only the closest common ancestor can return: the child on the way down of every other common ancestor is itself a
// common ancestor, which ends its loop. So the order in which the set is walked does not change the answer.
@MainActor
private func overlayRegionDrawsAboveScrollView(
    _ overlayAncestors: Set<UIView>,
    _ targetScrollViewAncestors: Set<UIView>
) -> Bool {
    let commonAncestors = overlayAncestors.intersection(targetScrollViewAncestors)
    for ancestor in commonAncestors {
        var foundOverlaySubtree = false
        for subview in ancestor.subviews {
            if commonAncestors.contains(subview) {
                break
            }
            if overlayAncestors.contains(subview) {
                foundOverlaySubtree = true
            }
            if targetScrollViewAncestors.contains(subview) {
                return !foundOverlaySubtree
            }
        }
    }
    return false
}

private func overlayRegionCGRect(_ rect: WebCore.IntRect) -> CGRect {
    CGRect(x: CGFloat(rect.x()), y: CGFloat(rect.y()), width: CGFloat(rect.width()), height: CGFloat(rect.height()))
}
#endif // ENABLE_OVERLAY_REGIONS_IN_EVENT_REGION

#if ENABLE_GAZE_GLOW_FOR_INTERACTION_REGIONS
extension WebKit.RemoteScrollingCoordinatorProxyIOS {
    /// The scroll views of the nodes the user is scrolling that hide interaction regions.
    @MainActor
    func scrollViewsHidingInteractionRegions() -> [UIScrollView] {
        let nodeIDs = nodesWithActiveUserScrolls()
        var scrollViews: [UIScrollView] = []
        for nodeID in nodeIDs {
            if let scrollView = scrollViewForScrollingNodeID(.init(nodeID)), scrollView._wk_isHidingInteractionRegions {
                scrollViews.append(scrollView)
            }
        }
        return scrollViews
    }
}
#endif

extension WebCore.ScrollingTreeScrollingNode {
    fileprivate func shouldSnapForMainFrameScrolling(_ axis: WebCore.ScrollEventAxis) -> Bool {
        !snapOffsetsInfoValue().offsetsForAxis(axis).isEmpty()
    }
}

// MARK: Animated nodes

#if ENABLE_THREADED_ANIMATIONS
extension WebKit.RemoteScrollingCoordinatorProxyIOS {
    @cxx
    @implementation
    override func animationsWereAddedToNode(_ node: WebKit.RemoteLayerTreeNode) {
        m_animatedNodeLayerIDs.addVoid(node.layerID())
        if let registry = monotonicTimelineRegistry(), !registry.isEmpty() {
            drawingAreaIOS().scheduleDisplayRefreshCallbacksForMonotonicAnimations()
        }
    }

    @cxx
    @implementation
    override func animationsWereRemovedFromNode(_ node: WebKit.RemoteLayerTreeNode) {
        _ = m_animatedNodeLayerIDs.remove(node.layerID())
        let hasMonotonicTimelines = monotonicTimelineRegistry().map { !$0.isEmpty() } ?? false
        if m_animatedNodeLayerIDs.isEmpty() || !hasMonotonicTimelines {
            drawingAreaIOS().pauseDisplayRefreshCallbacksForMonotonicAnimations()
        } else if node.hasHighImpactMonotonicAnimations() {
            drawingAreaIOS().highImpactMonotonicAnimationsWereRemoved()
        }
    }

    @cxx
    @implementation
    override func removeTimelines(_ processIdentifier: WebCore.ProcessIdentifier) {
        scrollingTree().removeTimelines(processIdentifier)
        if let registry = monotonicTimelineRegistry() {
            registry.remove(processIdentifier)
            if registry.isEmpty() {
                m_monotonicTimelineRegistry.reset()
            }
        }
    }

    @cxx
    @implementation
    func updateTimeDependentAnimationStacks() {
        guard let registry = monotonicTimelineRegistry() else {
            return
        }

        // FIXME: Rather than using 'now' at the point this is called, we
        // should probably be using the timestamp of the (next?) display
        // link update or vblank refresh.
        registry.advanceCurrentTime(WTF.MonotonicTime.now())

        updateAnimationStacks { $0.hasTimeBasedAnimations() }
    }

    /// Applies the effects of every animated node's stack that `predicate` selects, and forgets the nodes whose stack
    /// is now empty.
    fileprivate func updateAnimationStacks(_ predicate: (WebKit.RemoteAnimationStack) -> Bool) {
        WTF.tracePoint(RemoteLayerTreeAnimationsUpdateStart, UInt64(m_animatedNodeLayerIDs.size()))
        defer {
            WTF.tracePoint(RemoteLayerTreeAnimationsUpdateEnd)
        }

        let layerTreeHost = drawingAreaIOS().remoteLayerTreeHost()

        let animatedNodeLayerIDs = m_animatedNodeLayerIDs
        m_animatedNodeLayerIDs.clear()
        for animatedNodeLayerID in animatedNodeLayerIDs {
            guard let animatedNode = layerTreeHost.nodeForID(.init(animatedNodeLayerID)),
                let animationStack = animatedNode.animationStack()
            else {
                preconditionFailure("an animated node's layer is in the tree and has an animation stack")
            }
            if predicate(animationStack) {
                animationStack.applyEffectsFromMainThread(animatedNode.layer(), animatedNode.backdropRootIsOpaque())
            }

            // We can clear the effect stack if it's empty, but the previous
            // call to applyEffects() is important so that the base values
            // were re-applied.
            if !animationStack.isEmpty() {
                m_animatedNodeLayerIDs.addVoid(animatedNodeLayerID)
            }
        }
    }

    @cxx
    @implementation
    @MainActor
    override func hasHighImpactMonotonicAnimations() -> Bool {
        let layerTreeHost = drawingAreaIOS().remoteLayerTreeHost()
        let webViewLayer = webPageProxy().cocoaView().get()?.layer
        // Iterates a copy: iterating the container in place needs an unsafe for-in.
        let animatedNodeLayerIDs = m_animatedNodeLayerIDs
        for animatedNodeLayerID in animatedNodeLayerIDs {
            guard let animatedNode = layerTreeHost.nodeForID(.init(animatedNodeLayerID)) else {
                continue
            }
            if animatedNode.hasHighImpactMonotonicAnimations()
                && animatedNode.animatedContentMayBeVisible(in: webViewLayer)
            {
                return true
            }
        }
        return false
    }

    @cxx
    @implementation
    override func timelinesForScrollingNodeIDForTesting(
        _ scrollingNodeID: WebCore.ScrollingNodeID
    ) -> WebKit.RemoteProgressBasedTimelineSet {
        scrollingTree().timelinesForScrollingNodeIDForTesting(scrollingNodeID)
    }

    @cxx
    @implementation
    override func monotonicTimelinesForProcessForTesting(
        _ processIdentifier: WebCore.ProcessIdentifier
    ) -> WebKit.RemoteMonotonicTimelineSet {
        guard let monotonicTimelineRegistry = monotonicTimelineRegistry() else {
            return .init()
        }
        return monotonicTimelineRegistry.timelinesForProcessForTesting(processIdentifier)
    }
}
#endif // ENABLE_THREADED_ANIMATIONS

#endif // WTF_PLATFORM_IOS_FAMILY
