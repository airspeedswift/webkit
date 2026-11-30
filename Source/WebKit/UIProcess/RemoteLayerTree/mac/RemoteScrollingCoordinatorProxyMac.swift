// Copyright (C) 2022-2025 Apple Inc. All rights reserved.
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

// The layers of the scrolling state nodes a commit brings: the web process sends layer IDs, and each layer property the
// commit changed is pointed at the UI process's layer for its ID (nil when the host has none), before the scrolling tree
// commits the state tree. Called on the main thread.
extension WebKit.RemoteScrollingCoordinatorProxyMac {
    @cxx
    @implementation
    func connectLayersOfStateNode(_ node: WebCore.ScrollingStateNode, _ layerTreeHost: borrowing WebKit.RemoteLayerTreeHost) {
        Self.connectLayer(.Layer, of: node, layerTreeHost)

        switch node.nodeType() {
        case .MainFrame, .Subframe:
            Self.connectLayer(.ScrollContainerLayer, of: node, layerTreeHost)
            Self.connectLayer(.ScrolledContentsLayer, of: node, layerTreeHost)
            Self.connectLayer(.CounterScrollingLayer, of: node, layerTreeHost)
            Self.connectLayer(.InsetClipLayer, of: node, layerTreeHost)
            Self.connectLayer(.ContentShadowLayer, of: node, layerTreeHost)
            // FIXME: we should never have header and footer layers coming from the WebProcess.
            Self.connectLayer(.HeaderLayer, of: node, layerTreeHost)
            Self.connectLayer(.FooterLayer, of: node, layerTreeHost)
            Self.connectLayer(.VerticalScrollbarLayer, of: node, layerTreeHost)
            Self.connectLayer(.HorizontalScrollbarLayer, of: node, layerTreeHost)
            Self.connectLayer(.RootContentsLayer, of: node, layerTreeHost)
        case .Overflow, .PluginScrolling:
            Self.connectLayer(.ScrollContainerLayer, of: node, layerTreeHost)
            Self.connectLayer(.ScrolledContentsLayer, of: node, layerTreeHost)
            Self.connectLayer(.VerticalScrollbarLayer, of: node, layerTreeHost)
            Self.connectLayer(.HorizontalScrollbarLayer, of: node, layerTreeHost)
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
}

// RemoteScrollingCoordinatorProxyMac's members are called on the main thread. The ones that hand on to the event
// dispatcher call one of its members; the dispatcher takes its own locks.
extension WebKit.RemoteScrollingCoordinatorProxyMac {
    @cxx
    @implementation
    override func scrollingTreeNodeRequestsScroll(
        _: WebCore.ScrollingNodeID,
        _: WebCore.RequestedScrollData
    ) -> WebCore.RequestsScrollHandling {
        // Unlike iOS, we handle scrolling requests for the main frame in the same way we handle them for subscrollers.
        .Unhandled
    }

    @cxx
    @implementation
    override func scrollingTreeNodeRequestsKeyboardScroll(
        _: WebCore.ScrollingNodeID,
        _: WebCore.RequestedKeyboardScrollData
    ) -> Bool {
        // Unlike iOS, we handle scrolling requests for the main frame in the same way we handle them for subscrollers.
        false
    }

    @cxx
    @implementation
    override func hasNodeWithAnimatedScrollChanged(_ hasAnimatedScrolls: Bool) {
        m_eventDispatcher.ptr().hasNodeWithAnimatedScrollChanged(hasAnimatedScrolls)
    }

    @cxx
    @implementation
    override func displayDidRefresh(_ displayID: WebCore.PlatformDisplayID) {
        displayDidRefreshInEventDispatcher(displayID)
    }

    @cxx
    @implementation
    override func windowScreenWillChange() {
        m_eventDispatcher.ptr().windowScreenWillChange()
    }

    @cxx
    @implementation
    override func windowScreenDidChange(
        _ displayID: WebCore.PlatformDisplayID,
        _ nominalFramesPerSecond: WebCore.OptionalFramesPerSecond
    ) {
        m_eventDispatcher.ptr().windowScreenDidChange(displayID, nominalFramesPerSecond)
    }

    @cxx
    @implementation
    override func invalidate() {
        if isInvalidated() {
            return
        }

        m_eventDispatcher.ptr().invalidate()
        // Swift calls the base class's member directly, not through the vtable.
        super.invalidate()
    }

    @cxx
    @implementation
    override func applyScrollingTreeLayerPositionsAfterCommit() {
        super.applyScrollingTreeLayerPositionsAfterCommit()
        renderingUpdateCompleteInEventDispatcher()
    }

    @cxx
    @implementation
    override func handleWheelEvent(
        _ wheelEvent: WebKit.RefWebWheelEvent,
        _ rubberBandableEdges: WebCore.RectEdgesRubberBandingBehavior
    ) {
        m_eventDispatcher.ptr().handleWheelEvent(wheelEvent, rubberBandableEdges)
    }

    @cxx
    @implementation
    override func cacheWheelEventScrollingAccelerationCurve(_ nativeWheelEvent: borrowing WebKit.NativeWebWheelEvent) {
        m_eventDispatcher.ptr().cacheWheelEventScrollingAccelerationCurve(nativeWheelEvent)
    }

    @cxx
    @implementation
    override func scrollingTreeNodeWillStartScroll(_ nodeID: WebCore.ScrollingNodeID) {
        addNodeWithActiveUserScroll(nodeID)
        sendUIStateChangedIfNecessary()
    }

    @cxx
    @implementation
    override func scrollingTreeNodeDidEndScroll(_ nodeID: WebCore.ScrollingNodeID) {
        removeNodeWithActiveUserScroll(nodeID)
        sendUIStateChangedIfNecessary()

        // Updates sent during the scroll were unstable, so the web process deferred layout. Send a stable one now
        // that the gesture is over.
        guard let rootNodeID = Optional(fromCxx: rootScrollingNodeID()), rootNodeID.isEqual(nodeID),
            let drawingArea = drawingAreaMac().get()
        else {
            return
        }
        drawingArea.updateLayoutViewportForScroll(.Yes)
    }

    @cxx
    @implementation
    override func clearNodesWithUserScrollInProgress() {
        clearNodesWithActiveUserScroll()
        sendUIStateChangedIfNecessary()
    }

    @cxx
    @implementation
    override func scrollingTreeNodeDidBeginScrollSnapping(_ nodeID: WebCore.ScrollingNodeID) {
        addNodeWithActiveScrollSnap(nodeID)
        sendUIStateChangedIfNecessary()
    }

    @cxx
    @implementation
    override func setRubberBandingInProgressForNode(_ nodeID: WebCore.ScrollingNodeID, _ isRubberBanding: Bool) {
        if isRubberBanding {
            if scrollingPerformanceTestingEnabled() {
                #if ENABLE_THREADED_ANIMATIONS
                m_eventDispatcher.ptr().didStartRubberbanding()
                #endif
                let event = WebCore.PerformanceLoggingClient.ScrollingEvent.StartedRubberbanding
                webPageProxy().logScrollingEvent(UInt32(event.rawValue), WTF.MonotonicTime.now(), 0)
            }
            addNodeWithActiveRubberband(nodeID)
        } else {
            removeNodeWithActiveRubberband(nodeID)
        }

        sendUIStateChangedIfNecessary()
    }

    @cxx
    @implementation
    override func scrollingTreeNodeDidEndScrollSnapping(_ nodeID: WebCore.ScrollingNodeID) {
        removeNodeWithActiveScrollSnap(nodeID)
        sendUIStateChangedIfNecessary()
    }

    @cxx
    @implementation
    override func mainFrameScrollPositionDidChange() {
        // We own the scroll position the layout viewport comes from, so push the new viewport ourselves.
        // scrollingTreeNodeDidEndScroll() sends the stable update once the scroll is done.
        guard let drawingArea = drawingAreaMac().get() else {
            return
        }
        drawingArea.updateLayoutViewportForScroll(.No)
    }

    @cxx
    @implementation
    override func flushMainThreadTransactionIfNeeded() {
        flushMainThreadTransactionIfNeededInEventDispatcher()
    }

    #if ENABLE_THREADED_ANIMATIONS
    @cxx
    @implementation
    override func animationsWereAddedToNode(_ node: WebKit.RemoteLayerTreeNode) {
        unsafe m_eventDispatcher.ptr().animationsWereAddedToNode(node) // U5(m_animationLock): held by the commit
    }

    @cxx
    @implementation
    override func animationsWereRemovedFromNode(_ node: WebKit.RemoteLayerTreeNode) {
        unsafe m_eventDispatcher.ptr().animationsWereRemovedFromNode(node) // U5(m_animationLock): held by the commit
    }

    @cxx
    @implementation
    override func removeTimelines(_ processIdentifier: WebCore.ProcessIdentifier) {
        unsafe m_eventDispatcher.ptr().removeTimelines(processIdentifier) // U5(m_animationLock): held by the commit
    }

    @cxx
    @implementation
    override func timelinesForScrollingNodeIDForTesting(
        _ scrollingNodeID: WebCore.ScrollingNodeID
    ) -> WebKit.RemoteProgressBasedTimelineSet {
        m_eventDispatcher.ptr().timelinesForScrollingNodeIDForTesting(scrollingNodeID)
    }
    #endif
}

#endif // os(macOS)
