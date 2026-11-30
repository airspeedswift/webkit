// Copyright (C) 2014-2025 Apple Inc. All rights reserved.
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

#if os(macOS)

import WebKit_Internal
internal import QuartzCore
internal import wtf.Core.cocoa.MainThreadBlocks

// The tree calls these on the scrolling thread or the main thread, and they hand on to the coordinator proxy, which
// lives on the main thread.
extension WebKit.RemoteScrollingTreeMac {
    private static func withScrollingCoordinatorProxy(
        _ handle: WebKit.RemoteScrollingTreeMacHandle,
        _ body: @escaping @Sendable @MainActor (WebKit.RemoteScrollingCoordinatorProxy) -> Void
    ) {
        WTF.callOnMainRunLoopWithBlock {
            if let scrollingCoordinatorProxy = Self.scrollingCoordinatorProxyOnMainRunLoop(handle) {
                body(scrollingCoordinatorProxy)
            }
        }
    }

    @cxx
    @implementation
    override func scrollingTreeNodeWillStartScroll(_ nodeID: WebCore.ScrollingNodeID) {
        Self.withScrollingCoordinatorProxy(.init(self)) { $0.scrollingTreeNodeWillStartScroll(nodeID) }
    }

    @cxx
    @implementation
    override func scrollingTreeNodeDidEndScroll(_ nodeID: WebCore.ScrollingNodeID) {
        Self.withScrollingCoordinatorProxy(.init(self)) { $0.scrollingTreeNodeDidEndScroll(nodeID) }
    }

    @cxx
    @implementation
    override func scrollingTreeNodeDidBeginScrollSnapping(_ nodeID: WebCore.ScrollingNodeID) {
        Self.withScrollingCoordinatorProxy(.init(self)) { $0.scrollingTreeNodeDidBeginScrollSnapping(nodeID) }
    }

    @cxx
    @implementation
    override func scrollingTreeNodeDidEndScrollSnapping(_ nodeID: WebCore.ScrollingNodeID) {
        Self.withScrollingCoordinatorProxy(.init(self)) { $0.scrollingTreeNodeDidEndScrollSnapping(nodeID) }
    }

    @cxx
    @implementation
    override func hasNodeWithAnimatedScrollChanged(_ hasNodeWithAnimatedScroll: Bool) {
        Self.withScrollingCoordinatorProxy(.init(self)) { $0.hasNodeWithAnimatedScrollChanged(hasNodeWithAnimatedScroll) }
    }

    @cxx
    @implementation
    override func didAddPendingScrollUpdate() {
        // Runs at once when already on the main run loop, so it does not use withScrollingCoordinatorProxy().
        let handle = WebKit.RemoteScrollingTreeMacHandle(self)
        WTF.ensureOnMainRunLoopWithBlock {
            Self.scrollingCoordinatorProxyOnMainRunLoop(handle)?.scrollingThreadAddedPendingUpdate()
        }
    }

    @cxx
    @implementation
    override func currentSnapPointIndicesDidChange(
        _ nodeID: WebCore.ScrollingNodeID,
        _ horizontal: WebCore.OptionalSnapPointIndex,
        _ vertical: WebCore.OptionalSnapPointIndex
    ) {
        Self.withScrollingCoordinatorProxy(.init(self)) {
            $0.currentSnapPointIndicesDidChange(nodeID, horizontal, vertical)
        }
    }

    @cxx
    @implementation
    override func reportExposedUnfilledArea(_ time: WTF.MonotonicTime, _ unfilledArea: CUnsignedInt) {
        Self.withScrollingCoordinatorProxy(.init(self)) { $0.reportExposedUnfilledArea(time, unfilledArea) }
    }

    @cxx
    @implementation
    override func reportSynchronousScrollingReasonsChanged(
        _ timestamp: WTF.MonotonicTime,
        _ reasons: WebCore.SynchronousScrollingReasons
    ) {
        Self.withScrollingCoordinatorProxy(.init(self)) {
            $0.reportSynchronousScrollingReasonsChanged(timestamp, reasons)
        }
    }

    @cxx
    @implementation
    override func receivedWheelEventWithPhases(
        _ phase: WebCore.PlatformWheelEventPhase,
        _ momentumPhase: WebCore.PlatformWheelEventPhase
    ) {
        Self.withScrollingCoordinatorProxy(.init(self)) { $0.receivedWheelEventWithPhases(phase, momentumPhase) }
    }

    @cxx
    @implementation
    override func deferWheelEventTestCompletionForReason(
        _ nodeID: WebCore.ScrollingNodeID,
        _ reason: WebCore.WheelEventTestMonitor.DeferReason
    ) {
        guard isMonitoringWheelEvents() else {
            return
        }
        Self.withScrollingCoordinatorProxy(.init(self)) {
            $0.deferWheelEventTestCompletionForReason(.init(nodeID), reason)
        }
    }

    @cxx
    @implementation
    override func removeWheelEventTestCompletionDeferralForReason(
        _ nodeID: WebCore.ScrollingNodeID,
        _ reason: WebCore.WheelEventTestMonitor.DeferReason
    ) {
        guard isMonitoringWheelEvents() else {
            return
        }
        Self.withScrollingCoordinatorProxy(.init(self)) {
            $0.removeWheelEventTestCompletionDeferralForReason(.init(nodeID), reason)
        }
    }

    @cxx
    @implementation
    override func scrollingTreeNodeScrollbarVisibilityDidChange(
        _ nodeID: WebCore.ScrollingNodeID,
        _ orientation: WebCore.ScrollbarOrientation,
        _ isVisible: Bool
    ) {
        Self.withScrollingCoordinatorProxy(.init(self)) {
            $0.scrollingTreeNodeScrollbarVisibilityDidChange(nodeID, orientation, isVisible)
        }
    }

    @cxx
    @implementation
    override func scrollingTreeNodeScrollbarMinimumThumbLengthDidChange(
        _ nodeID: WebCore.ScrollingNodeID,
        _ orientation: WebCore.ScrollbarOrientation,
        _ minimumThumbLength: Int32
    ) {
        Self.withScrollingCoordinatorProxy(.init(self)) {
            $0.scrollingTreeNodeScrollbarMinimumThumbLengthDidChange(nodeID, orientation, minimumThumbLength)
        }
    }
}

// Scroll updates and the scrolling tree's own state, on the thread the tree calls them on.
extension WebKit.RemoteScrollingTreeMac {
    @cxx
    @implementation
    override func clearNodesWithUserScrollInProgress() {
        let handle = WebKit.RemoteScrollingTreeMacHandle(self)
        WTF.callOnMainRunLoopWithBlock {
            Self.clearNodesWithUserScrollInProgressInRemoteScrollingTreeFromSwift(handle)
        }
    }

    @cxx
    @implementation
    override func setRubberBandingInProgressForNode(_ nodeID: WebCore.ScrollingNodeID, _ isRubberBanding: Bool) {
        super.setRubberBandingInProgressForNode(nodeID, isRubberBanding)
        Self.withScrollingCoordinatorProxy(.init(self)) {
            $0.setRubberBandingInProgressForNode(nodeID, isRubberBanding)
        }
    }

    @cxx
    @implementation
    override func scrollingTreeNodeDidScroll(
        _ node: WebCore.ScrollingTreeScrollingNode,
        _ action: WebCore.ScrollingLayerPositionAction
    ) {
        // super binds to ScrollingTree's member, the first class that declares it, skipping RemoteScrollingTree's override.
        super.scrollingTreeNodeDidScroll(node, action)
        #if ENABLE_THREADED_ANIMATIONS
        updateProgressBasedTimelinesForNode(node)
        #endif

        var layoutViewportOrigin = WebKit.OptionalFloatPoint()
        if let frameScrollingNode = WebCore.asScrollingTreeFrameScrollingNode(node) {
            layoutViewportOrigin = WebKit.OptionalFloatPoint(frameScrollingNode.layoutViewport().location())
        }

        if isHandlingProgrammaticScroll() {
            return
        }

        addPendingScrollUpdateFromSwift(
            Self.positionUpdate(
                node.scrollingNodeID(),
                node.currentScrollPosition(),
                action,
                layoutViewportOrigin,
                relativityForScrollUpdate()
            )
        )
    }

    @cxx
    @implementation
    override func scrollingTreeNodeDidStopAnimatedScroll(_ node: WebCore.ScrollingTreeScrollingNode) {
        addPendingScrollUpdateFromSwift(
            Self.scrollUpdate(node.scrollingNodeID(), .AnimatedScrollDidEnd)
        )
    }

    @cxx
    @implementation
    override func scrollingTreeNodeDidStopWheelEventScroll(_ node: WebCore.ScrollingTreeScrollingNode) {
        assert(WebCore.ScrollingThread.isCurrentThread())
        addPendingScrollUpdateFromSwift(
            Self.scrollUpdate(node.scrollingNodeID(), .WheelEventScrollDidEnd)
        )
    }

    @cxx
    @implementation
    override func displayDidRefresh(_ displayID: WebCore.PlatformDisplayID) {
        assert(WebCore.ScrollingThread.isCurrentThread())

        // FIXME: Share timestamp with the rest of the update.
        serviceScrollAnimationsFromSwift(lockTree(), WTF.MonotonicTime.now())
    }

    /// Called on the scrolling thread once the web process has handled the event, or declined it.
    @cxx
    @implementation
    func handleCopiedWheelEventAfterDefaultHandling(
        _ wheelEvent: WebCore.PlatformWheelEvent,
        _ defaultHandlingFrameID: WebKit.OptionalFrameIdentifier,
        _ targetNodeID: WebCore.OptionalScrollingNodeID,
        _ gestureState: WebCore.OptionalWheelScrollGestureState,
        _ wasHandled: Bool
    ) -> WebCore.WheelEventHandlingResult {
        let defaultHandlingFrameID = Optional(fromCxx: defaultHandlingFrameID)
        let targetNodeID = Optional(fromCxx: targetNodeID)
        var gestureState = Optional(fromCxx: gestureState)
        WebCore.LogChannel.Scrolling().debugLog
            .log(
                "RemoteScrollingTreeMac::handleWheelEventAfterDefaultHandling - defaultHandlingFrameID \(Swift.String(describing: defaultHandlingFrameID?.toUInt64())) targetNodeID \(Swift.String(describing: targetNodeID?.toString().description)) gestureState \(Swift.String(describing: gestureState?.rawValue)) wasHandled \(wasHandled)"
            )

        assert(WebCore.ScrollingThread.isCurrentThread())

        if targetNodeID == nil && (wasHandled || defaultHandlingFrameID == nil) {
            return WebCore.WheelEventHandlingResult()
        }

        // The lock, not a ScrollingTreeLockedAccess: handleWheelEventWithNode() makes the access itself.
        let tree = lockTreeForWheelEvent()

        let hostedRootNode = defaultHandlingFrameID.flatMap { tree.hostedRootNodeForFrame($0).get() }
        if targetNodeID == nil && hostedRootNode == nil {
            return WebCore.WheelEventHandlingResult()
        }

        if targetNodeID == nil && wheelEvent.isGestureStart() {
            gestureState = .NonBlocking
        }

        let isNonBlocking = (gestureState ?? .Blocking) == .NonBlocking

        let previousAllowLatching = tree.exchangeAllowLatching(isNonBlocking)
        defer {
            tree.setAllowLatching(previousAllowLatching)
        }

        guard let targetNodeID else {
            guard let hostedRootNode else {
                preconditionFailure("checked above")
            }
            WebCore.LogChannel.Scrolling().debugLog
                .log(
                    "RemoteScrollingTreeMac::handleWheelEventAfterDefaultHandling - the process of hosted root node \(hostedRootNode.scrollingNodeID().toString().description) did not handle the event, propagating it to the parent frame"
                )
            return tree.handleWheelEventWithNode(
                wheelEvent,
                isNonBlocking,
                tree.parentOfNode(hostedRootNode).get(),
                .Propagate
            )
        }

        let targetNode = tree.nodeForID(targetNodeID).get()
        let hostedRootNodeCannotScroll =
            hostedRootNode.map {
                $0.scrollingNodeID().isEqual(targetNodeID) && !$0.allowsHorizontalScrolling() && !$0.allowsVerticalScrolling()
            } ?? false
        return tree.handleWheelEventWithNode(
            wheelEvent,
            isNonBlocking,
            targetNode,
            hostedRootNodeCannotScroll ? .Propagate : .NodeOnly
        )
    }

    /// Called with the tree lock held, by ScrollingTreeLockedAccess::handleWheelEventPhase(), its only caller.
    @cxx
    @implementation
    override func handleWheelEventPhase(_ nodeID: WebCore.ScrollingNodeID, _ phase: WebCore.PlatformWheelEventPhase) {
        let optionalNodeID = WebCore.OptionalScrollingNodeID(nodeID)
        let targetNode = unsafe nodeForID(optionalNodeID) // U5(m_treeLock): held by ScrollingTreeLockedAccess, the only caller
        if let node = targetNode.flatMap({ WebCore.asScrollingTreeScrollingNode($0) }) {
            node.handleWheelEventPhase(phase)
        }
    }
}

// Hit testing for wheel events, on the scrolling thread with the tree's layers held.
extension WebKit.RemoteScrollingTreeMac {
    /// The frontmost scrolling node that scrolls the frontmost interactive layer at point, or the root node.
    ///
    /// Called by ScrollingTree::handleWheelEvent(), which holds the tree lock and the layers for hit testing.
    @cxx
    @implementation
    override func scrollingNodeForPoint(_ point: WebCore.FloatPoint) -> WebKit.RefPtrScrollingTreeNode {
        guard let rootScrollingNode = unsafe rootNode() else { // U5(m_treeLock): held by handleWheelEvent, the caller
            return .init()
        }

        var hasAnyNonInteractiveScrollingLayers = false
        let layersAtPoint = unsafe layersAtPointToCheckForScrolling( // U5(m_layerHitTestMutex): held by the caller
            point,
            &hasAnyNonInteractiveScrollingLayers
        )

        var frontmostInteractiveLayer: CALayer?
        let scrollingNodeForLayer = { (layer: CALayer) -> WebCore.ScrollingTreeNode? in
            guard let nodeID = WebKit.RemoteLayerTreeNode.forCALayer(layer).flatMap({ Optional(fromCxx: $0.scrollingNodeID()) })
            else {
                return nil
            }
            let scrollingNode = unsafe self.nodeForID(WebCore.OptionalScrollingNodeID(nodeID)) // U5(m_treeLock): held by the caller
            guard let scrollingNode, WebCore.asScrollingTreeScrollingNode(scrollingNode) != nil,
                let frontmostInteractiveLayer
            else {
                return nil
            }
            guard self.isScrolledBy(nodeID, frontmostInteractiveLayer) else {
                return nil
            }
            WebKit.LogChannel.UIHitTesting().debugLog
                .log("RemoteScrollingTreeMac scrollingNodeForPoint found scrolling node \(nodeID.toString().description)")
            return scrollingNode
        }

        for index in 0..<layersAtPoint.size() {
            let entry = layersAtPoint[index]
            guard let layer = entry.layer.get(),
                WebKit.layerEventRegionContainsPoint(layer, CGPoint(x: CGFloat(entry.point.x()), y: CGFloat(entry.point.y())))
            else {
                continue
            }

            if frontmostInteractiveLayer == nil {
                frontmostInteractiveLayer = layer
            }

            if let scrollingNode = scrollingNodeForLayer(layer) {
                return .init(scrollingNode)
            }

            // This layer may be scrolled by some other layer further back which may itself be non-interactive.
            if hasAnyNonInteractiveScrollingLayers {
                for behindIndex in (index + 1)..<layersAtPoint.size() {
                    if let behindLayer = layersAtPoint[behindIndex].layer.get(), let scrollingNode = scrollingNodeForLayer(behindLayer) {
                        return .init(scrollingNode)
                    }
                }
            }
        }

        WebKit.LogChannel.UIHitTesting().debugLog
            .log("RemoteScrollingTreeMac scrollingNodeForPoint found no scrollable layers; using root node")
        return .init(rootScrollingNode)
    }
}

// Scroll animations that scrolling nodes request during a commit, started on the scrolling thread once it ends.
extension WebKit.RemoteScrollingTreeMac {
    /// Called on the main thread by the commit, which holds the tree lock.
    @cxx
    @implementation
    override func didCommitTree() {
        assert(WTF.isMainRunLoop())

        guard unsafe hasPendingScrollAnimations() else { // U5(m_treeLock): held by the commit, the only caller
            return
        }

        let handle = WebKit.RemoteScrollingTreeMacHandle(self)
        Self.dispatchToScrollingThread { // U6: captures only the handle; the block takes m_treeLock itself
            Self.treeOnScrollingThread(handle).get()?.startPendingScrollAnimations()
        }
    }

    private func startPendingScrollAnimations() {
        assert(WebCore.ScrollingThread.isCurrentThread())

        let tree = lockTreeForWheelEvent()

        let nodesWithPendingScrollAnimations = tree.takePendingScrollAnimations()
        for index in 0..<nodesWithPendingScrollAnimations.size() {
            let pending = nodesWithPendingScrollAnimations[index]
            guard let targetNode = tree.nodeForID(pending.key).get().flatMap({ WebCore.asScrollingTreeScrollingNode($0) })
            else {
                continue
            }

            WebCore.LogChannel.Scrolling().debugLog
                .log(
                    "RemoteScrollingTreeMac::startPendingScrollAnimations() for node \(pending.key.toString().description) with request type \(pending.value.requestType.rawValue)"
                )

            let finalPosition = pending.value.destinationPosition(targetNode.currentScrollPosition())
            _ = unsafe targetNode.startAnimatedScrollToPosition(finalPosition, pending.value.animationCurve) // U5(m_treeLock): held by tree
        }

        let nodesWithPendingKeyboardScrollAnimations = tree.takePendingKeyboardScrollAnimations()
        for index in 0..<nodesWithPendingKeyboardScrollAnimations.size() {
            let pending = nodesWithPendingKeyboardScrollAnimations[index]
            guard let targetNode = tree.nodeForID(pending.key).get().flatMap({ WebCore.asScrollingTreeScrollingNode($0) })
            else {
                continue
            }

            unsafe targetNode.handleKeyboardScrollRequest(pending.value) // U5(m_treeLock): held by tree
        }
    }

    /// Called with the tree lock held, by the scrolling node that requests the scroll.
    @cxx
    @implementation
    override func scrollingTreeNodeRequestsScroll(
        _ nodeID: WebCore.ScrollingNodeID,
        _ request: WebCore.RequestedScrollData
    ) -> WebCore.RequestsScrollHandling {
        guard WebCore.isAnimatedUpdate(request.requestType) else {
            return .Unhandled
        }
        unsafe setPendingScrollAnimation(nodeID, request) // U5(m_treeLock): held by the requesting node's caller
        return .Handled
    }

    /// Called with the tree lock held, by the scrolling node that requests the scroll.
    @cxx
    @implementation
    override func scrollingTreeNodeRequestsKeyboardScroll(
        _ nodeID: WebCore.ScrollingNodeID,
        _ request: WebCore.RequestedKeyboardScrollData
    ) -> Bool {
        unsafe setPendingKeyboardScrollAnimation(nodeID, request) // U5(m_treeLock): held by the requesting node's caller
        return true
    }
}

// The main frame's rubber band, which the main thread changes; the scrolling thread runs it.
extension WebKit.RemoteScrollingTreeMac {
    @cxx
    @implementation
    override func triggerMainFrameRubberBandSnapBack() {
        assert(WTF.isMainRunLoop())
        let handle = WebKit.RemoteScrollingTreeMacHandle(self)
        Self.dispatchToScrollingThread { // U6: captures only the handle; the block takes m_treeLock itself
            guard let tree = Self.treeOnScrollingThread(handle).get() else {
                return
            }
            let lockedTree = tree.lockTreeForWheelEvent()
            if let rootScrollingNode = lockedTree.rootFrameScrollingNodeMac().get() {
                unsafe rootScrollingNode.startRubberBandSnapBack() // U5(m_treeLock): held by lockedTree
            }
        }
    }

    @cxx
    @implementation
    override func mainFrameRubberBandTargetOffsetDidChange() {
        assert(WTF.isMainRunLoop())
        let handle = WebKit.RemoteScrollingTreeMacHandle(self)
        Self.dispatchToScrollingThread { // U6: captures only the handle; the block takes m_treeLock itself
            guard let tree = Self.treeOnScrollingThread(handle).get() else {
                return
            }
            let lockedTree = tree.lockTreeForWheelEvent()
            if let rootScrollingNode = lockedTree.rootFrameScrollingNodeMac().get() {
                unsafe rootScrollingNode.rubberBandTargetOffsetDidChange() // U5(m_treeLock): held by lockedTree
            }
        }
    }
}

// "Default handling" is the web process's: synchronous scrolling and DOM event handling. On a gesture's first event,
// the scrolling thread waits a short time for the main thread to say how the web process handled it.
extension WebKit.RemoteScrollingTreeMac {
    /// Called on the scrolling thread.
    @cxx
    @implementation
    func willSendEventForDefaultHandling() {
        assert(WebCore.ScrollingThread.isCurrentThread())

        lockTreeForWheelEvent().setReceivedBeganEventFromMainThread(false)
    }

    /// Called on the scrolling thread.
    @cxx
    @implementation
    func waitForCopiedEventDefaultHandlingCompletion(_ wheelEvent: WebCore.PlatformWheelEvent) {
        assert(WebCore.ScrollingThread.isCurrentThread())

        guard wheelEvent.isGestureStart() else {
            return
        }

        let tree = lockTreeForWheelEvent()

        let maxAllowableEventProcessingDelay = 0.050
        let startTime = WTF.MonotonicTime.now().secondsSinceEpoch().value()
        let timeoutTime = WTF.MonotonicTime.fromRawSeconds(startTime + maxAllowableEventProcessingDelay)

        let receivedEvent = tree.waitForBeganEventFromMainThread(timeoutTime)
        if !receivedEvent {
            // Timed out, go asynchronous.
            tree.setGestureState(.init(.NonBlocking))
        }

        WebCore.LogChannel.Scrolling().debugLog
            .log(
                "RemoteScrollingTreeMac::waitForEventDefaultHandlingCompletion took \((WTF.MonotonicTime.now().secondsSinceEpoch().value() - startTime) * 1000)ms - timed out \(!receivedEvent) gesture state is \(Swift.String(describing: Optional(fromCxx: tree.gestureState())?.rawValue))"
            )
    }

    /// Called on the main thread when the web process has handled the event.
    @cxx
    @implementation
    func receivedCopiedEventAfterDefaultHandling(
        _ wheelEvent: WebCore.PlatformWheelEvent,
        _ gestureState: WebCore.OptionalWheelScrollGestureState
    ) {
        WebCore.LogChannel.Scrolling().debugLog
            .log(
                "RemoteScrollingTreeMac::receivedEventAfterDefaultHandling - gestureState \(Swift.String(describing: Optional(fromCxx: gestureState)?.rawValue))"
            )

        assert(WTF.isMainRunLoop())

        guard wheelEvent.isGestureStart() else {
            return
        }

        let tree = lockTreeForWheelEvent()

        if tree.receivedBeganEventFromMainThread() {
            return
        }

        tree.setGestureState(gestureState)

        tree.setReceivedBeganEventFromMainThread(true)
        tree.notifyReceivedBeganEventFromMainThread()
    }
}

extension WebKit.RemoteScrollingTreeMac {
    @cxx
    @implementation
    override func createScrollingTreeNode(
        _ nodeType: WebCore.ScrollingNodeType,
        _ nodeID: WebCore.ScrollingNodeID
    ) -> WebKit.RefScrollingTreeNode {
        switch nodeType {
        case .MainFrame, .Subframe:
            return .init(WebKit.ScrollingTreeFrameScrollingNodeRemoteMac.create(self, nodeType, nodeID).ptr())
        case .Overflow:
            return .init(WebKit.ScrollingTreeOverflowScrollingNodeRemoteMac.create(self, nodeID).ptr())
        case .PluginScrolling:
            return .init(WebKit.ScrollingTreePluginScrollingNodeRemoteMac.create(self, nodeID).ptr())
        default:
            return createRemoteScrollingTreeNode(nodeType, nodeID)
        }
    }
}

#endif // os(macOS)
