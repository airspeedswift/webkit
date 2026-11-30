// Copyright (C) 2019 Apple Inc. All rights reserved.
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

// The iOS frame scrolling node's bodies.

#if WTF_PLATFORM_IOS_FAMILY

import WebKit_Internal

extension WebKit.ScrollingTreeFrameScrollingNodeRemoteIOS {
    @cxx
    @implementation
    override func minimumScrollPosition() -> WebCore.FloatPoint {
        var position = WebCore.FloatPoint() - scrollOriginSize

        if isRootNode() && liveScrollingTree.scrollPinningBehavior() == .PinToBottom {
            position.setY(maximumScrollPositionForSwift().y())
        }

        return position
    }

    @cxx
    @implementation
    override func maximumScrollPosition() -> WebCore.FloatPoint {
        let contentSizePoint = WebCore.FloatPoint(totalContentsSizeForRubberBand() - scrollableAreaSize())
        var position = (contentSizePoint - scrollOriginSize).expandedTo(WebCore.FloatPoint())

        if isRootNode() && liveScrollingTree.scrollPinningBehavior() == .PinToTop {
            position.setY(minimumScrollPositionForSwift().y())
        }

        return position
    }

    @cxx
    @implementation
    override func commitStateAfterChildren(_ stateNode: borrowing WebCore.ScrollingStateNode) -> Bool {
        if let delegate = delegate() {
            guard let scrollingStateNode = WebCore.asScrollingStateFrameScrollingNode(stateNode) else {
                return false
            }

            delegate.commitStateAfterChildren(scrollingStateNode)
        }

        return commitStateAfterChildrenFromSwift(stateNode)
    }

    @cxx
    @implementation
    override func repositionScrollingLayers() {
        delegate()?.repositionScrollingLayers()
    }

    @cxx
    @implementation
    override func repositionRelatedLayers() {
        let layoutViewport = layoutViewport()
        if let counterScrollingLayer = m_counterScrollingLayer.get(),
            !WKRemoteLayerTreeBarrierSetPosition(counterScrollingLayer, cgPoint(layoutViewport.location()))
        {
            return
        }
        if let headerLayer = m_headerLayer.get(),
            !WKRemoteLayerTreeBarrierSetPosition(headerLayer, cgPoint(WebCore.FloatPoint(layoutViewport.x(), 0)))
        {
            return
        }
        if let footerLayer = m_footerLayer.get() {
            let footerY = totalContentsSize().height() - Float(footerHeight())
            _ = WKRemoteLayerTreeBarrierSetPosition(footerLayer, cgPoint(WebCore.FloatPoint(layoutViewport.x(), footerY)))
        }
    }

    @cxx
    @implementation
    @MainActor
    override func scrollbarStateForOrientation(_ orientation: WebCore.ScrollbarOrientation) -> WTF.String {
        scrollingNodeScrollbarStateForTesting(scrollView(), orientation)
    }

    private var liveScrollingTree: WebCore.ScrollingTree {
        guard let scrollingTree = scrollingTree().get() else {
            preconditionFailure("a node is used only while its tree is alive")
        }
        return scrollingTree
    }

    private var scrollOriginSize: WebCore.FloatSize { WebCore.toFloatSize(WebCore.FloatPoint(scrollOrigin())) }
}

private func cgPoint(_ point: WebCore.FloatPoint) -> CGPoint {
    CGPoint(x: CGFloat(point.x()), y: CGFloat(point.y()))
}

/// The scrollbar state the iOS frame and overflow scrolling nodes report for testing: "none" when the scroll view hides
/// the indicator, then the indicator colour where UIKit has one.
@MainActor
func scrollingNodeScrollbarStateForTesting(_ scrollView: WKBaseScrollView?, _ orientation: WebCore.ScrollbarOrientation) -> WTF.String {
    guard let scrollView else {
        return WTF.String("")
    }
    let horizontal = orientation == .Horizontal
    var text = (horizontal ? scrollView.showsHorizontalScrollIndicator : scrollView.showsVerticalScrollIndicator) ? "" : "none"
    #if HAVE_UIKIT_SCROLLBAR_COLOR_SPI
    if let color = horizontal ? scrollView._horizontalScrollIndicatorColor : scrollView._verticalScrollIndicatorColor {
        text += WebCore.colorFromCocoaColor(color).debugDescription().description
    }
    #endif
    return WTF.String(text)
}

#endif // WTF_PLATFORM_IOS_FAMILY
