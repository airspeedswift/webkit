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

// Scroll updates for the scrolling coordinator proxy, and the notifications the tree hands on to it.
extension WebKit.RemoteScrollingTree {
    @cxx
    @implementation
    override func scrollingTreeNodeDidScroll(
        _ node: WebCore.ScrollingTreeScrollingNode,
        _ scrollingLayerPositionAction: WebCore.ScrollingLayerPositionAction
    ) {
        assert(WTF.RunLoop.isMain())
        super.scrollingTreeNodeDidScroll(node, scrollingLayerPositionAction)

        var layoutViewportOrigin = WebKit.OptionalFloatPoint()
        if let frameScrollingNode = WebCore.asScrollingTreeFrameScrollingNode(node) {
            layoutViewportOrigin = WebKit.OptionalFloatPoint(frameScrollingNode.layoutViewport().location())
        }

        addPendingScrollUpdateFromSwift(
            Self.positionUpdate(
                node.scrollingNodeID(),
                node.currentScrollPosition(),
                scrollingLayerPositionAction,
                layoutViewportOrigin,
                relativityForScrollUpdate()
            )
        )
    }

    @cxx
    @implementation
    override func scrollingTreeNodeDidStopAnimatedScroll(_ node: WebCore.ScrollingTreeScrollingNode) {
        assert(WTF.RunLoop.isMain())
        addPendingScrollUpdateFromSwift(Self.scrollUpdate(node.scrollingNodeID(), .AnimatedScrollDidEnd))
    }

    @cxx
    @implementation
    override func scrollingTreeNodeDidStopWheelEventScroll(_ node: WebCore.ScrollingTreeScrollingNode) {
        assert(WTF.RunLoop.isMain())
        addPendingScrollUpdateFromSwift(Self.scrollUpdate(node.scrollingNodeID(), .WheelEventScrollDidEnd))
    }

    @cxx
    @implementation
    override func didHandleScrollRequestForNode(
        _ nodeID: WebCore.ScrollingNodeID,
        _ requestType: WebCore.ScrollRequestType,
        _ scrollPosition: WebCore.FloatPoint,
        _ shouldFireScrollEnd: WebCore.ShouldFireScrollEnd,
        _ requestIdentifier: WebKit.MarkableScrollRequestIdentifier
    ) {
        addPendingScrollUpdateFromSwift(
            Self.scrollRequestResponse(nodeID, requestType, scrollPosition, shouldFireScrollEnd, requestIdentifier)
        )
    }

    @cxx
    @implementation
    override func didAddPendingScrollUpdate() {
        scrollingCoordinatorProxyIfExists().get()?.scrollingThreadAddedPendingUpdate()
    }

    @cxx
    @implementation
    override func scrollingTreeNodeWillStartScroll(_ nodeID: WebCore.ScrollingNodeID) {
        scrollingCoordinatorProxyIfExists().get()?.scrollingTreeNodeWillStartScroll(nodeID)
    }

    @cxx
    @implementation
    override func scrollingTreeNodeDidEndScroll(_ nodeID: WebCore.ScrollingNodeID) {
        scrollingCoordinatorProxyIfExists().get()?.scrollingTreeNodeDidEndScroll(nodeID)
    }

    @cxx
    @implementation
    override func clearNodesWithUserScrollInProgress() {
        super.clearNodesWithUserScrollInProgress()
        scrollingCoordinatorProxyIfExists().get()?.clearNodesWithUserScrollInProgress()
    }

    @cxx
    @implementation
    override func scrollingTreeNodeDidBeginScrollSnapping(_ nodeID: WebCore.ScrollingNodeID) {
        scrollingCoordinatorProxyIfExists().get()?.scrollingTreeNodeDidBeginScrollSnapping(nodeID)
    }

    @cxx
    @implementation
    override func scrollingTreeNodeDidEndScrollSnapping(_ nodeID: WebCore.ScrollingNodeID) {
        scrollingCoordinatorProxyIfExists().get()?.scrollingTreeNodeDidEndScrollSnapping(nodeID)
    }

    @cxx
    @implementation
    override func stickyScrollingTreeNodeBeganSticking(_ nodeID: WebCore.ScrollingNodeID) {
        scrollingCoordinatorProxyIfExists().get()?.stickyScrollingTreeNodeBeganSticking(nodeID)
    }

    @cxx
    @implementation
    override func hostedSubtreeNeedsFullCommit(_ frameID: WebCore.FrameIdentifier) {
        scrollingCoordinatorProxyIfExists().get()?.requestFullScrollingTreeCommitForFrame(frameID)
    }

    @cxx
    @implementation
    override func currentSnapPointIndicesDidChange(
        _ nodeID: WebCore.ScrollingNodeID,
        _ horizontal: WebCore.OptionalSnapPointIndex,
        _ vertical: WebCore.OptionalSnapPointIndex
    ) {
        assert(WTF.RunLoop.isMain())
        scrollingCoordinatorProxyIfExists().get()?.currentSnapPointIndicesDidChange(nodeID, horizontal, vertical)
    }

    @cxx
    @implementation
    override func reportExposedUnfilledArea(_ time: WTF.MonotonicTime, _ unfilledArea: CUnsignedInt) {
        assert(WTF.RunLoop.isMain())
        scrollingCoordinatorProxyIfExists().get()?.reportExposedUnfilledArea(time, unfilledArea)
    }

    @cxx
    @implementation
    override func reportSynchronousScrollingReasonsChanged(
        _ timestamp: WTF.MonotonicTime,
        _ reasons: WebCore.SynchronousScrollingReasons
    ) {
        assert(WTF.RunLoop.isMain())
        scrollingCoordinatorProxyIfExists().get()?.reportSynchronousScrollingReasonsChanged(timestamp, reasons)
    }

    @cxx
    @implementation
    override func receivedWheelEventWithPhases(
        _ phase: WebCore.PlatformWheelEventPhase,
        _ momentumPhase: WebCore.PlatformWheelEventPhase
    ) {
        assert(WTF.RunLoop.isMain())
        scrollingCoordinatorProxyIfExists().get()?.receivedWheelEventWithPhases(phase, momentumPhase)
    }

    @cxx
    @implementation
    override func deferWheelEventTestCompletionForReason(
        _ nodeID: WebCore.ScrollingNodeID,
        _ reason: WebCore.WheelEventTestMonitor.DeferReason
    ) {
        assert(WTF.RunLoop.isMain())
        guard let scrollingCoordinatorProxy = scrollingCoordinatorProxyIfExists().get(), isMonitoringWheelEvents() else {
            return
        }
        scrollingCoordinatorProxy.deferWheelEventTestCompletionForReason(.init(nodeID), reason)
    }

    @cxx
    @implementation
    override func removeWheelEventTestCompletionDeferralForReason(
        _ nodeID: WebCore.ScrollingNodeID,
        _ reason: WebCore.WheelEventTestMonitor.DeferReason
    ) {
        assert(WTF.RunLoop.isMain())
        guard let scrollingCoordinatorProxy = scrollingCoordinatorProxyIfExists().get(), isMonitoringWheelEvents() else {
            return
        }
        scrollingCoordinatorProxy.removeWheelEventTestCompletionDeferralForReason(.init(nodeID), reason)
    }

    #if ENABLE_OVERLAY_REGIONS_REMOTE_EFFECT
    @cxx
    @implementation
    override func stickyScrollingTreeNodeEndedSticking(_ nodeID: WebCore.ScrollingNodeID) {
        scrollingCoordinatorProxyIfExists().get()?.stickyScrollingTreeNodeEndedSticking(nodeID)
    }

    @cxx
    @implementation
    override func scrollingTreeNodeWillBeRemoved(_ nodeID: WebCore.ScrollingNodeID) {
        scrollingCoordinatorProxyIfExists().get()?.scrollingTreeNodeWillBeRemoved(nodeID)
    }
    #endif
}
