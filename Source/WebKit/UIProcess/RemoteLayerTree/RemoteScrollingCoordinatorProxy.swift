// Copyright (C) 2014 Apple Inc. All rights reserved.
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

import WebKit_Internal

/// Called on the main thread, for each scroll request on the main frame that RemoteScrollingCoordinatorProxy hands to
/// the page as a delegated scroll, with the request's ScrollRequestType. Returns whether the scrolling tree is told to
/// fire scrollend for it: a programmatic scroll that is not animated fires it at once, an animated one when its
/// animation ends.
@_expose(Cxx)
@used
nonisolated func remoteScrollRequestFiresScrollEnd(_ requestType: UInt8) -> Bool {
    switch WebCore.ScrollRequestType(rawValue: requestType) {
    case .PositionUpdate, .DeltaUpdate, .ImplicitDeltaUpdate:
        true
    default:
        false
    }
}

// RemoteScrollingCoordinatorProxy's members are called on the main thread. The scrolling tree's structure (its root
// and node map) is written only by commitTreeState() and invalidate(), which run on the main thread, so the members
// that read it here do so without the tree lock.
extension WebKit.RemoteScrollingCoordinatorProxy {
    @cxx
    @implementation
    func rootScrollingNodeID() -> WebCore.OptionalScrollingNodeID {
        let rootNode = unsafe scrollingTree().rootNode() // U5(main thread): its structure is written only on the main thread
        guard let rootNode else {
            return WebCore.OptionalScrollingNodeID()
        }
        return WebCore.OptionalScrollingNodeID(rootNode.scrollingNodeID())
    }

    @cxx
    @implementation
    func hasScrollableMainFrame() -> Bool {
        let rootNode = unsafe scrollingTree().rootNode() // U5(main thread): its structure is written only on the main thread
        guard let rootNode else {
            return false
        }
        return rootNode.canHaveScrollbars()
    }

    @cxx
    @implementation
    func hasScrollableOrZoomedMainFrame() -> Bool {
        let rootNode = unsafe scrollingTree().rootNode() // U5(main thread): its structure is written only on the main thread
        guard let rootNode else {
            return false
        }
        return rootNode.canHaveScrollbars() || rootNode.visualViewportIsSmallerThanLayoutViewport()
    }

    @cxx
    @implementation
    func scrollbarStateForScrollingNodeID(_ scrollingNodeID: WebCore.OptionalScrollingNodeID, _ isVertical: Bool) -> WTF.String {
        let node = unsafe scrollingTree().nodeForID(scrollingNodeID) // U5(main thread): its structure is written only on the main thread
        guard let scrollingNode = node.flatMap({ WebCore.asScrollingTreeScrollingNode($0) }) else {
            return WTF.String("")
        }
        return scrollingNode.scrollbarStateForOrientation(isVertical ? .Vertical : .Horizontal)
    }

    @cxx
    @implementation
    func eventTrackingTypeForPoint(
        _ eventType: WebCore.EventTrackingRegionsEventType,
        _ point: WebCore.IntPoint
    ) -> WebCore.TrackingType {
        scrollingTree().eventTrackingTypeForPoint(eventType, point)
    }

    @cxx
    @implementation
    func isPointInScrollbar(_ point: WebCore.FloatPoint) -> Bool {
        scrollingTree().isPointInScrollbar(point)
    }

    @cxx
    @implementation
    func viewportChangedViaDelegatedScrolling(
        _ scrollPosition: WebCore.FloatPoint,
        _ layoutViewport: WebCore.FloatRect,
        _ scale: Double
    ) {
        scrollingTree().mainFrameViewportChangedViaDelegatedScrolling(scrollPosition, layoutViewport, scale)
    }

    @cxx
    @implementation
    func applyScrollingTreeLayerPositionsAfterCommit() {
        scrollingTree().applyLayerPositions()
    }

    @cxx
    @implementation
    func scrollingTreeNodeRequestsKeyboardScroll(
        _: WebCore.ScrollingNodeID,
        _: WebCore.RequestedKeyboardScrollData
    ) -> Bool {
        false
    }

    @cxx
    @implementation
    func mainFrameScrollbarWidth() -> WebCore.ScrollbarWidth {
        scrollingTree().mainFrameScrollbarWidth()
    }

    @cxx
    @implementation
    func mainFrameHorizontalOverscrollBehavior() -> WebCore.OverscrollBehavior {
        scrollingTree().mainFrameHorizontalOverscrollBehavior()
    }

    @cxx
    @implementation
    func mainFrameVerticalOverscrollBehavior() -> WebCore.OverscrollBehavior {
        scrollingTree().mainFrameVerticalOverscrollBehavior()
    }

    @cxx
    @implementation
    func isCommittingScrollingTreeState() -> Bool {
        scrollingTree().inCommitTreeState()
    }

    @cxx
    @implementation
    func scrollOrigin() -> WebCore.IntPoint {
        scrollingTree().mainFrameScrollOrigin()
    }

    @cxx
    @implementation
    func headerHeight() -> CInt {
        scrollingTree().mainFrameHeaderHeight()
    }

    @cxx
    @implementation
    func footerHeight() -> CInt {
        scrollingTree().mainFrameFooterHeight()
    }

    @cxx
    @implementation
    func mainFrameScaleFactor() -> Float {
        scrollingTree().mainFrameScaleFactor()
    }

    @cxx
    @implementation
    func setDelegatedPageScaleFactor(_ scale: Float) {
        scrollingTree().setMainFrameDelegatedPageScaleFactor(scale)
    }

    @cxx
    @implementation
    func totalContentsSize() -> WebCore.FloatSize {
        scrollingTree().totalContentsSize()
    }

    @cxx
    @implementation
    func sizeForVisibleContent() -> WebCore.FloatSize {
        scrollingTree().mainFrameSizeForVisibleContent()
    }

    @cxx
    @implementation
    func displayDidRefresh(_ displayID: WebCore.PlatformDisplayID) {
        scrollingTree().displayDidRefresh(displayID)
    }

    @cxx
    @implementation
    func reportExposedUnfilledArea(_: WTF.MonotonicTime, _: CUnsignedInt) {
    }

    @cxx
    @implementation
    func viewWillStartLiveResize() {
        scrollingTree().viewWillStartLiveResize()
    }

    @cxx
    @implementation
    func viewWillEndLiveResize() {
        scrollingTree().viewWillEndLiveResize()
    }

    @cxx
    @implementation
    func viewSizeDidChange() {
        scrollingTree().viewSizeDidChange()
    }

    @cxx
    @implementation
    func overlayScrollbarsEnabled() -> Bool {
        scrollingTree().overlayScrollbarsEnabled()
    }

    @cxx
    @implementation
    func scrollingPerformanceTestingEnabled() -> Bool {
        scrollingTree().scrollingPerformanceTestingEnabled()
    }

    @cxx
    @implementation
    func isMonitoringWheelEvents() -> Bool {
        scrollingTree().isMonitoringWheelEvents()
    }

    @cxx
    @implementation
    func hasFixedOrSticky() -> Bool {
        scrollingTree().hasFixedOrSticky()
    }

    @cxx
    @implementation
    func stickyScrollingTreeNodeBeganSticking(_: WebCore.ScrollingNodeID) {
        webPageProxy().stickyScrollingTreeNodeBeganSticking()
    }

    @cxx
    @implementation
    func reportFilledVisibleFreshTile(_ timestamp: WTF.MonotonicTime, _ unfilledArea: CUnsignedInt) {
        let event = WebCore.PerformanceLoggingClient.ScrollingEvent.FilledTile
        webPageProxy().logScrollingEvent(UInt32(event.rawValue), timestamp, UInt64(unfilledArea))
    }

    @cxx
    @implementation
    func mainFrameScrollbarColor() -> WebCore.OptionalScrollbarColor {
        scrollingTree().mainFrameScrollbarColor()
    }

    /// Called on the main thread, by the web view and the drawing area.
    @cxx
    @implementation
    func currentMainFrameScrollPosition() -> WebCore.FloatPoint {
        unsafe scrollingTree().mainFrameScrollPosition() // U5(main thread): its structure is written only on the main thread
    }

    /// Called on the main thread, by the web view and the drawing area.
    @cxx
    @implementation
    func obscuredContentInsets() -> WebCore.FloatBoxExtent {
        unsafe scrollingTree().mainFrameObscuredContentInsets() // U5(main thread): its structure is written only on the main thread
    }

    /// Called on the main thread, by the web page's pinned-state query for a gesture.
    @cxx
    @implementation
    func pinnedStateIncludingAncestorsAtPoint(_ point: WebCore.FloatPoint) -> WebCore.RectEdgesBool {
        let tree = scrollingTree()
        return unsafe tree.pinnedStateIncludingAncestorsAtPoint(point) // U5(main thread): its structure is written only on the main thread
    }

    /// Called on the main thread, by the web view's testing interface.
    @cxx
    @implementation
    func scrollingTreeAsText() -> WTF.String {
        let behaviors = WebCore.ScrollingStateTreeAsTextBehaviors()
        return unsafe scrollingTree().scrollingTreeAsText(behaviors) // U5(main thread): its structure is written only on the main thread
    }

    /// Called on the main thread, by the web view's testing interface.
    @cxx
    @implementation
    func scrollingTreeIncludingNodeIDsAsText() -> WTF.String {
        let behaviors = WebCore.ScrollingStateTreeAsTextBehaviors(.IncludeNodeIDs)
        return unsafe scrollingTree().scrollingTreeAsText(behaviors) // U5(main thread): its structure is written only on the main thread
    }

    /// Called on the main thread, by the web view's testing interface.
    @cxx
    @implementation
    func rubberbandHyperbolicCoefficientForTesting() -> Float {
        let tree = scrollingTree()
        return unsafe tree.rubberbandHyperbolicCoefficientForTesting() // U5(main thread): its structure is written only on the main thread
    }

    #if HAVE_NSREFRESHCONTROLLER
    @cxx
    @implementation
    func setTopScrollStretchForRefreshController(_ offset: Float) {
        let scrollingTree = scrollingTree()
        let previousOffset = scrollingTree.topScrollStretchForRefreshController()
        scrollingTree.setTopScrollStretchForRefreshController(offset)

        if offset < previousOffset {
            scrollingTree.triggerMainFrameRubberBandSnapBack()
        } else if offset > previousOffset {
            scrollingTree.mainFrameRubberBandTargetOffsetDidChange()
        }
    }

    @cxx
    @implementation
    func setRefreshControllerSnappingThreshold(_ offset: Float) {
        scrollingTree().setRefreshControllerSnappingThreshold(offset)
    }

    @cxx
    @implementation
    func setHasRefreshController(_ hasBannerView: Bool) {
        scrollingTree().setHasRefreshController(hasBannerView)
    }
    #endif

    @cxx
    @implementation
    func computeVisibleContentRect() -> WebCore.FloatRect {
        let scrollPosition = currentMainFrameScrollPosition()
        var visibleContentRect = scrollingTree().layoutViewport()
        visibleContentRect.setX(scrollPosition.x())
        visibleContentRect.setY(scrollPosition.y())
        return visibleContentRect
    }

    @cxx
    @implementation
    func resetStateAfterProcessExited() {
        m_uiState.reset()
    }

    @cxx
    @implementation
    func scrollingTreeNodeRequestsScroll(
        _ scrolledNodeID: WebCore.ScrollingNodeID,
        _ request: WebCore.RequestedScrollData
    ) -> WebCore.RequestsScrollHandling {
        guard let rootNodeID = Optional(fromCxx: rootScrollingNodeID()), rootNodeID.isEqual(scrolledNodeID) else {
            return .Unhandled
        }
        m_scrollRequestData.append(consuming: request)
        return .Delayed
    }

    @cxx
    @implementation
    func scrollingThreadAddedPendingUpdate() {
        WebKit.LogChannel.Scrolling().debugLog
            .log(
                "RemoteScrollingCoordinatorProxy::scrollingThreadAddedPendingUpdate - waitingForDidScrollReply \(self.m_waitingForDidScrollReply)"
            )

        if m_waitingForDidScrollReply {
            return
        }

        sendScrollingTreeNodeUpdate()
    }

    @cxx
    @implementation
    func adjustMainFrameDelegatedScrollPosition(_ requestData: WebCore.ScrollRequestData) {
        // Note that this comes from the scrolling tree, and is not updated live when -requestScroll is called below.
        var scrollPosition = currentMainFrameScrollPosition()
        let page = webPageProxy()

        // Iterates a copy: iterating the parameter in place needs an unsafe for-in.
        let requests = copy requestData
        for request in requests {
            switch request.requestType {
            case .PositionUpdate, .AnimatedPositionUpdate, .DeltaUpdate, .AnimatedDeltaUpdate, .ImplicitDeltaUpdate:
                scrollPosition = request.destinationPosition(scrollPosition)
                let animated = WebCore.isAnimatedUpdate(request.requestType)
                WebKit.LogChannel.Scrolling().debugLog
                    .log(
                        "RemoteScrollingCoordinatorProxy::adjustViewScrollPosition requesting scroll to (\(scrollPosition.x()),\(scrollPosition.y())) animated \(animated)"
                    )
                page.requestScroll(scrollPosition, scrollOrigin(), animated ? .Yes : .No, .No)
            case .CancelAnimatedScroll:
                page.requestScroll(scrollPosition, scrollOrigin(), .No, .Yes)
            @unknown default:
                break
            }

            guard let rootNodeID = Optional(fromCxx: rootScrollingNodeID()) else {
                continue
            }
            precondition(request.identifierValue() != 0)
            let firesScrollEnd = remoteScrollRequestFiresScrollEnd(request.requestType.rawValue)
            scrollingTree()
                .didHandleScrollRequestForNode(
                    rootNodeID,
                    request.requestType,
                    scrollPosition,
                    firesScrollEnd ? .Yes : .No,
                    request.identifier
                )
        }
    }
}

extension WebKit.RemoteScrollingCoordinatorProxy {
    /// Tells layers about the scroll views that control them without being their ancestors, or that do not control
    /// them although they are, so that overlap hit testing is correct.
    @cxx
    @implementation
    func establishLayerTreeScrollingRelations(_ connection: IPC.Connection) {
        guard let remoteLayerTreeHost = layerTreeHost() else {
            assertionFailure("establishLayerTreeScrollingRelations() without a layer tree host")
            return
        }

        // Iterates a copy: iterating the container in place needs an unsafe for-in.
        let layersWithScrollingRelations = m_layersWithScrollingRelations
        for layerID in layersWithScrollingRelations {
            if let layerNode = remoteLayerTreeHost.nodeForID(.init(layerID)) {
                layerNode.setActingScrollContainerID(nil)
                layerNode.setStationaryScrollContainerIDs(consuming: WebKit.PlatformLayerIdentifierVector())
            }
        }
        m_layersWithScrollingRelations.clear()

        // Usually a scroll view scrolls its descendant layers. In some positioning cases it also controls
        // non-descendants, or doesn't control a descendant.
        let positionedNodesAreValid = dispatchMessage(on: connection) { () throws(InvalidMessage) in
            let positionedNodes = activePositionedNodesInScrollingTree()
            for positionedNodeIndex in 0..<positionedNodes.size() {
                let positionedNode = positionedNodes[positionedNodeIndex].ptr()
                var stationaryScrollContainerIDs = WebKit.PlatformLayerIdentifierVector()
                let relatedOverflowNodeIDs = WebKit.RemoteScrollingTree.relatedOverflowScrollingNodesForSwift(positionedNode)
                for overflowNodeIndex in 0..<relatedOverflowNodeIDs.size() {
                    let overflowNodeID = relatedOverflowNodeIDs[overflowNodeIndex]
                    guard let overflowNode = overflowScrollingNodeInScrollingTree(.init(overflowNodeID)).get() else {
                        continue
                    }
                    let layerID = Optional(fromCxx: WebKit.RemoteLayerTreeNode.layerID(overflowNode.scrollContainerPlatformLayer()))
                    try messageCheck { layerID != nil }
                    if let layerID {
                        stationaryScrollContainerIDs.append(consuming: layerID)
                    }
                }
                if let layerNode = WebKit.RemoteLayerTreeNode.forCALayer(positionedNode.layer()) {
                    layerNode.setStationaryScrollContainerIDs(consuming: stationaryScrollContainerIDs)
                    addLayerWithScrollingRelations(layerNode.layerID())
                }
            }
        }
        guard positionedNodesAreValid else {
            return
        }

        let scrollProxyNodes = activeOverflowScrollProxyNodesInScrollingTree()
        for scrollProxyNodeIndex in 0..<scrollProxyNodes.size() {
            let scrollProxyNode = scrollProxyNodes[scrollProxyNodeIndex].ptr()
            guard let overflowNode = overflowScrollingNodeInScrollingTree(scrollProxyNode.overflowScrollingNodeID()).get() else {
                continue
            }
            if let layerNode = WebKit.RemoteLayerTreeNode.forCALayer(scrollProxyNode.layer()) {
                layerNode.setActingScrollContainerID(WebKit.RemoteLayerTreeNode.layerID(overflowNode.scrollContainerPlatformLayer()))
                addLayerWithScrollingRelations(layerNode.layerID())
            }
        }
    }
}

extension WebKit.RemoteScrollingCoordinatorProxy {
    @cxx
    @implementation
    func sendScrollingTreeNodeUpdate() {
        let webPageProxy = webPageProxy()
        if webPageProxy.scrollingUpdatesDisabledForTesting() || m_isInvalidated {
            return
        }

        var mainFrameScrollPositionChanged = false
        let rootNodeID = Optional(fromCxx: rootScrollingNodeID())

        let scrollUpdates = takePendingScrollUpdatesFromScrollingTree()
        let count = scrollUpdates.size()
        for index in 0..<count {
            let update = scrollUpdates[index]
            let isLastUpdate = index == count - 1

            if Self.isPositionUpdateForSwift(update) {
                webPageProxy.scrollingNodeScrollViewDidScroll(update.nodeID)
                if let rootNodeID, rootNodeID.isEqual(update.nodeID) {
                    mainFrameScrollPositionChanged = true
                }
                guard recordScrollForPerformanceData(update) else {
                    continue
                }
            }

            #if !LOG_DISABLED
            WebKit.LogChannel.Scrolling().debugLog
                .log(
                    "RemoteScrollingCoordinatorProxy::sendScrollingTreeNodeUpdate \(Self.descriptionForSwift(update).description) isLastUpdate \(isLastUpdate)"
                )
            #endif

            webPageProxy.sendScrollUpdateForNode(frameIDInScrollingTree(update.nodeID), update, isLastUpdate)
            m_waitingForDidScrollReply = true
        }

        if mainFrameScrollPositionChanged {
            mainFrameScrollPositionDidChange()
        }

        #if ENABLE_ACCESSIBILITY_LOCAL_FRAME
        if count != 0 {
            webPageProxy.scheduleAccessibilityFrameGeometryUpdate()
        }
        #endif
    }
}

extension WebKit.RemoteScrollingCoordinatorProxy {
    @cxx
    @implementation
    func respondToScrollRequestsInDiscardedCommit(_ stateTree: borrowing WebCore.ScrollingStateTree, _ frameID: WebCore.FrameIdentifier) {
        let webPageProxy = webPageProxy()
        let nodes = Self.stateNodesForSwift(stateTree)
        for nodeIndex in 0..<nodes.size() {
            guard let scrollingNode = WebCore.asScrollingStateScrollingNode(nodes[nodeIndex].ptr()),
                scrollingNode.hasChangedProperty(.RequestedScrollPosition)
            else {
                continue
            }

            let requests = Self.requestedScrollDataForSwift(scrollingNode)
            for requestIndex in 0..<requests.size() {
                let request = requests[requestIndex]
                guard request.identifier.asOptional().hasValue else {
                    continue
                }

                let firesScrollEnd =
                    request.requestType != WebCore.ScrollRequestType.CancelAnimatedScroll && !WebCore.isAnimatedUpdate(request.requestType)
                let update = Self.discardedScrollRequestResponse(
                    scrollingNode.scrollingNodeID(),
                    request.requestType,
                    firesScrollEnd ? .Yes : .No,
                    request.identifier
                )
                webPageProxy.sendScrollUpdateForNode(.init(frameID), update, false)
            }
        }
    }
}

// The UI state's sets change in place by key; whether one changed decides the change to report.
extension WebKit.RemoteScrollingCoordinatorProxy {
    @cxx
    @implementation
    func addNodeWithActiveUserScroll(_ nodeID: WebCore.ScrollingNodeID) {
        if m_uiState.addNode(.UserScrollNodes, nodeID) {
            m_uiState.addChange(.UserScrollNodes)
        }
    }

    @cxx
    @implementation
    func removeNodeWithActiveUserScroll(_ nodeID: WebCore.ScrollingNodeID) {
        if m_uiState.removeNode(.UserScrollNodes, nodeID) {
            m_uiState.addChange(.UserScrollNodes)
        }
    }

    @cxx
    @implementation
    func clearNodesWithActiveUserScroll() {
        if m_uiState.clearNodes(.UserScrollNodes) {
            m_uiState.addChange(.UserScrollNodes)
        }
    }

    @cxx
    @implementation
    func addNodeWithActiveScrollSnap(_ nodeID: WebCore.ScrollingNodeID) {
        if m_uiState.addNode(.ScrollSnapNodes, nodeID) {
            m_uiState.addChange(.ScrollSnapNodes)
        }
    }

    @cxx
    @implementation
    func removeNodeWithActiveScrollSnap(_ nodeID: WebCore.ScrollingNodeID) {
        if m_uiState.removeNode(.ScrollSnapNodes, nodeID) {
            m_uiState.addChange(.ScrollSnapNodes)
        }
    }

    @cxx
    @implementation
    func addNodeWithActiveRubberband(_ nodeID: WebCore.ScrollingNodeID) {
        if m_uiState.addNode(.RubberbandingNodes, nodeID) {
            m_uiState.addChange(.RubberbandingNodes)
        }
    }

    @cxx
    @implementation
    func removeNodeWithActiveRubberband(_ nodeID: WebCore.ScrollingNodeID) {
        if m_uiState.removeNode(.RubberbandingNodes, nodeID) {
            m_uiState.addChange(.RubberbandingNodes)
        }
    }
}

// Points a layer property of a scrolling state node at a UI process layer: Mac and iOS connect each changed layer
// property of a committed node to the UI process's layer for its ID. The property is a layer property of the node's
// type; any other is a caller error.
extension WebKit.RemoteScrollingCoordinatorProxy {
    static func setLayerOfStateNode(
        _ node: WebCore.ScrollingStateNode,
        _ property: WebCore.ScrollingStateNodeProperty,
        _ layer: CALayer?
    ) {
        let representation = WebCore.LayerRepresentation(layer)
        switch property {
        case .Layer:
            node.setLayer(representation)
        case .ScrollContainerLayer:
            scrollingNode(node).setScrollContainerLayer(representation)
        case .ScrolledContentsLayer:
            scrollingNode(node).setScrolledContentsLayer(representation)
        case .VerticalScrollbarLayer:
            scrollingNode(node).setVerticalScrollbarLayer(representation)
        case .HorizontalScrollbarLayer:
            scrollingNode(node).setHorizontalScrollbarLayer(representation)
        case .CounterScrollingLayer:
            frameScrollingNode(node).setCounterScrollingLayer(representation)
        case .InsetClipLayer:
            frameScrollingNode(node).setInsetClipLayer(representation)
        case .ContentShadowLayer:
            frameScrollingNode(node).setContentShadowLayer(representation)
        case .HeaderLayer:
            frameScrollingNode(node).setHeaderLayer(representation)
        case .FooterLayer:
            frameScrollingNode(node).setFooterLayer(representation)
        case .RootContentsLayer:
            frameScrollingNode(node).setRootContentsLayer(representation)
        case .ViewportAnchorLayer:
            stickyNode(node).setViewportAnchorLayer(representation)
        default:
            preconditionFailure("not a layer property")
        }
    }

    // The C++ downcast, which is a release assert on the node's type.
    private static func scrollingNode(_ node: WebCore.ScrollingStateNode) -> WebCore.ScrollingStateScrollingNode {
        guard let scrollingNode = WebCore.asScrollingStateScrollingNode(node) else {
            preconditionFailure("not a scrolling node")
        }
        return scrollingNode
    }

    private static func frameScrollingNode(_ node: WebCore.ScrollingStateNode) -> WebCore.ScrollingStateFrameScrollingNode {
        guard let frameScrollingNode = WebCore.asScrollingStateFrameScrollingNode(node) else {
            preconditionFailure("not a frame scrolling node")
        }
        return frameScrollingNode
    }

    private static func stickyNode(_ node: WebCore.ScrollingStateNode) -> WebCore.ScrollingStateStickyNode {
        guard let stickyNode = WebCore.asScrollingStateStickyNode(node) else {
            preconditionFailure("not a sticky node")
        }
        return stickyNode
    }
}

// The UI state's node sets are changed in place, so keeping the changes copies no set. Each returns whether the set the
// change names changed.
extension WebKit.RemoteScrollingUIState {
    fileprivate mutating func removeNode(_ change: WebKit.RemoteScrollingUIStateChanges, _ nodeID: WebCore.ScrollingNodeID) -> Bool {
        switch change {
        case .ScrollSnapNodes:
            m_nodesWithActiveScrollSnap.remove(nodeID)
        case .UserScrollNodes:
            m_nodesWithActiveUserScrolls.remove(nodeID)
        case .RubberbandingNodes:
            m_nodesWithActiveRubberband.remove(nodeID)
        @unknown default:
            preconditionFailure("not a node set")
        }
    }

    fileprivate mutating func clearNodes(_ change: WebKit.RemoteScrollingUIStateChanges) -> Bool {
        switch change {
        case .ScrollSnapNodes:
            if m_nodesWithActiveScrollSnap.isEmpty() {
                return false
            }
            m_nodesWithActiveScrollSnap.clear()
        case .UserScrollNodes:
            if m_nodesWithActiveUserScrolls.isEmpty() {
                return false
            }
            m_nodesWithActiveUserScrolls.clear()
        case .RubberbandingNodes:
            if m_nodesWithActiveRubberband.isEmpty() {
                return false
            }
            m_nodesWithActiveRubberband.clear()
        @unknown default:
            preconditionFailure("not a node set")
        }
        return true
    }
}
