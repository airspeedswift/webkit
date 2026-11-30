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

import WebCore_Private
import WebKit_Internal

#if ENABLE_UI_SIDE_COMPOSITING

private typealias TextStream = RemoteLayerTreeTextStream
private typealias Property = WebCore.ScrollingStateNodeProperty

extension RemoteLayerTreeTextStream {
    // TextStream::dumpProperty(name, value) for a C++ value: its text is written one group further in.
    fileprivate mutating func dumpScrollingProperty(_ name: String, cxx format: (Int32) -> WTF.String) {
        let value = format(Int32(indent + 1)).description
        dumpProperty(name, value)
    }

    // A property whose WebCore accessor returns a reference, which Swift does not import, written by C++.
    fileprivate mutating func appendReferenceProperty(_ node: WebCore.ScrollingStateNode, _ property: WebCore.ScrollingStateNodeProperty) {
        append(WebKit.RemoteScrollingCoordinatorTransaction.referencePropertyText(node, property, Int32(indent)).description)
    }

    // TextStream << value for a C++ value, written at the current indent.
    fileprivate mutating func appendScrollingValue(cxx format: (Int32) -> WTF.String) {
        append(format(Int32(indent)).description)
    }
}

extension WebKit.RemoteScrollingCoordinatorTransaction {
    @cxx
    @implementation
    static func describe(_ clearScrollLatching: Bool, _ stateTree: WebCore.ScrollingStateTree?) -> WTF.String {
        var ts = TextStream()

        if clearScrollLatching {
            ts.dumpProperty("clear scroll latching", TextStream.format(clearScrollLatching))
        }

        ts.startGroup()
        ts.append("scrolling state tree")

        if let stateTree {
            if !stateTree.hasChangedProperties() {
                ts.append(" - no changes")
            } else {
                dumpStateTree(&ts, stateTree)
            }
        } else {
            ts.append(" - none")
        }

        ts.endGroup()

        return ts.release
    }

    // The transaction dumps only the properties that changed.
    private static func dumpStateTree(_ ts: inout TextStream, _ stateTree: WebCore.ScrollingStateTree) {
        ts.dumpProperty("has changed properties", TextStream.format(stateTree.hasChangedProperties()))
        ts.dumpProperty("has new root node", TextStream.format(stateTree.hasNewRootStateNode()))

        if let rootNode = stateTree.rootStateNode().get() {
            dumpNodeRecursively(&ts, WebCore.asScrollingStateNode(rootNode))
        }
    }

    private static func dumpNodeRecursively(_ ts: inout TextStream, _ node: WebCore.ScrollingStateNode) {
        ts.group { ts in
            let nodeID = node.scrollingNodeID()
            ts.append("node ")
            ts.appendScrollingValue { WebKit.textForSwift(nodeID, $0) }
            dumpNode(&ts, node)

            if WebCore.scrollingStateChildAtIndex(node, 0) != nil {
                ts.group { ts in
                    ts.append("children")
                    var index = 0
                    while let child = WebCore.scrollingStateChildAtIndex(node, index) {
                        dumpNodeRecursively(&ts, child)
                        index += 1
                    }
                }
            }
        }
    }

    private static func dumpNode(_ ts: inout TextStream, _ node: WebCore.ScrollingStateNode) {
        let nodeType = node.nodeType()
        ts.dumpScrollingProperty("type") { WebKit.textForSwift(nodeType, $0) }

        if node.hasChangedProperty(.Layer) {
            ts.appendReferenceProperty(node, .Layer)
        }

        switch nodeType {
        case .MainFrame, .Subframe:
            if let frameNode = WebCore.asScrollingStateFrameScrollingNode(node) {
                dumpFrameScrollingNode(&ts, frameNode, node)
            }
        case .PluginScrolling, .Overflow:
            if let scrollingNode = WebCore.asScrollingStateScrollingNode(node) {
                dumpScrollingNode(&ts, scrollingNode, node)
            }
        case .OverflowProxy:
            if let proxyNode = WebCore.asScrollingStateOverflowScrollProxyNode(node), proxyNode.hasChangedProperty(.OverflowScrollingNode) {
                let overflowScrollingNode = proxyNode.overflowScrollingNode()
                ts.dumpScrollingProperty("overflow-scrolling-node") { WebKit.textForSwift(overflowScrollingNode, $0) }
            }
        case .Fixed:
            if let fixedNode = WebCore.asScrollingStateFixedNode(node), fixedNode.hasChangedProperty(.ViewportConstraints) {
                let constraints = fixedNode.viewportConstraintsCopy()
                ts.appendScrollingValue { WebKit.textForSwift(constraints, $0) }
            }
        case .Sticky:
            if let stickyNode = WebCore.asScrollingStateStickyNode(node), stickyNode.hasChangedProperty(.ViewportConstraints) {
                let constraints = stickyNode.viewportConstraintsCopy()
                ts.appendScrollingValue { WebKit.textForSwift(constraints, $0) }
            }
        case .Positioned:
            if let positionedNode = WebCore.asScrollingStatePositionedNode(node) {
                if positionedNode.hasChangedProperty(.RelatedOverflowScrollingNodes) {
                    ts.appendReferenceProperty(node, .RelatedOverflowScrollingNodes)
                }
                if positionedNode.hasChangedProperty(.LayoutConstraintData) {
                    ts.appendReferenceProperty(node, .LayoutConstraintData)
                }
            }
        case .FrameHosting, .PluginHosting:
            break
        @unknown default:
            break
        }
    }

    private static func dumpScrollingNode(
        _ ts: inout TextStream,
        _ node: WebCore.ScrollingStateScrollingNode,
        _ baseNode: WebCore.ScrollingStateNode
    ) {
        if node.hasChangedProperty(.ScrollableAreaSize) {
            let size = node.scrollableAreaSize()
            ts.dumpScrollingProperty("scrollable-area-size") { WebKit.textForSwift(size, $0) }
        }
        if node.hasChangedProperty(.TotalContentsSize) {
            let size = node.totalContentsSize()
            ts.dumpScrollingProperty("total-contents-size") { WebKit.textForSwift(size, $0) }
        }
        if node.hasChangedProperty(.ReachableContentsSize) {
            let size = node.reachableContentsSize()
            ts.dumpScrollingProperty("reachable-contents-size") { WebKit.textForSwift(size, $0) }
        }
        if node.hasChangedProperty(.ScrollPosition) {
            let position = node.scrollPosition()
            ts.dumpScrollingProperty("scroll-position") { WebKit.textForSwift(position, $0) }
        }
        if node.hasChangedProperty(.ScrollOrigin) {
            let origin = node.scrollOrigin()
            ts.dumpScrollingProperty("scroll-origin") { WebKit.textForSwift(origin, $0) }
        }
        if node.hasChangedProperty(.RequestedScrollPosition) {
            ts.appendReferenceProperty(baseNode, .RequestedScrollPosition)
        }
        if node.hasChangedProperty(.ScrollContainerLayer) {
            ts.appendReferenceProperty(baseNode, .ScrollContainerLayer)
        }
        if node.hasChangedProperty(.ScrolledContentsLayer) {
            ts.appendReferenceProperty(baseNode, .ScrolledContentsLayer)
        }
        if node.hasChangedProperty(.SnapOffsetsInfo) {
            ts.appendReferenceProperty(baseNode, .SnapOffsetsInfo)
        }
        if node.hasChangedProperty(.CurrentHorizontalSnapOffsetIndex) {
            let index = node.currentHorizontalSnapPointIndex()
            ts.dumpScrollingProperty("current horizontal snap point index") { WebKit.textForSwift(index, $0) }
        }
        if node.hasChangedProperty(.CurrentVerticalSnapOffsetIndex) {
            let index = node.currentVerticalSnapPointIndex()
            ts.dumpScrollingProperty("current vertical snap point index") { WebKit.textForSwift(index, $0) }
        }
        #if ENABLE_SCROLLING_THREAD
        if node.hasChangedProperty(.ReasonsForSynchronousScrolling) {
            let reasons = node.synchronousScrollingReasons()
            ts.dumpScrollingProperty("synchronous scrolling reasons") { WebKit.textForSwift(reasons, $0) }
        }
        #endif
        if node.hasChangedProperty(.IsMonitoringWheelEvents) {
            ts.dumpProperty("is monitoring wheel events", TextStream.format(node.isMonitoringWheelEvents()))
        }
        if node.hasChangedProperty(.KeyboardScrollData) {
            dumpKeyboardScrollData(&ts, node.keyboardScrollData())
        }
    }

    private static func dumpKeyboardScrollData(_ ts: inout TextStream, _ keyboardScrollData: WebCore.RequestedKeyboardScrollData) {
        switch keyboardScrollData.action {
        case .StartAnimation:
            guard let keyboardScroll = keyboardScrollData.keyboardScroll.value else {
                return
            }
            ts.dumpProperty("keyboard-scroll-data-action", "start animation")
            let offset = keyboardScroll.offset
            let maximumVelocity = keyboardScroll.maximumVelocity
            let force = keyboardScroll.force
            let granularity = keyboardScroll.granularity
            let direction = keyboardScroll.direction
            ts.dumpScrollingProperty("keyboard-scroll-data-scroll-offset") { WebKit.textForSwift(offset, $0) }
            ts.dumpScrollingProperty("keyboard-scroll-data-scroll-maximum-velocity") { WebKit.textForSwift(maximumVelocity, $0) }
            ts.dumpScrollingProperty("keyboard-scroll-data-scroll-force") { WebKit.textForSwift(force, $0) }
            ts.dumpScrollingProperty("keyboard-scroll-data-scroll-granularity") { WebKit.textForSwift(granularity, $0) }
            ts.dumpScrollingProperty("keyboard-scroll-data-scroll-direction") { WebKit.textForSwift(direction, $0) }
        case .StopWithAnimation:
            ts.dumpProperty("keyboard-scroll-data-action", "stop with animation")
        case .StopImmediately:
            ts.dumpProperty("keyboard-scroll-data-action", "stop immediately")
        @unknown default:
            break
        }
    }

    private static func dumpFrameScrollingNode(
        _ ts: inout TextStream,
        _ node: WebCore.ScrollingStateFrameScrollingNode,
        _ baseNode: WebCore.ScrollingStateNode
    ) {
        if let scrollingNode = WebCore.asScrollingStateScrollingNode(baseNode) {
            dumpScrollingNode(&ts, scrollingNode, baseNode)
        }

        if node.hasChangedProperty(.FrameScaleFactor) {
            ts.dumpProperty("frame-scale-factor", TextStream.format(Double(node.frameScaleFactor())))
        }
        if node.hasChangedProperty(.EventTrackingRegion) {
            ts.append(eventTrackingRegionsText(node, Int32(ts.indent)).description)
        }

        // FIXME: dump scrollableAreaParameters
        // FIXME: dump scrollBehaviorForFixedElements

        if node.hasChangedProperty(.HeaderHeight) {
            ts.dumpProperty("header-height", String(node.headerHeight()))
        }
        if node.hasChangedProperty(.FooterHeight) {
            ts.dumpProperty("footer-height", String(node.footerHeight()))
        }
        if node.hasChangedProperty(.ObscuredContentInsets) {
            let insets = node.obscuredContentInsets()
            ts.dumpScrollingProperty("content-insets") { WebKit.textForSwift(insets, $0) }
        }
        if node.hasChangedProperty(.FrameScaleFactor) {
            ts.dumpProperty("frame-scale-factor", TextStream.format(Double(node.frameScaleFactor())))
        }
        if node.hasChangedProperty(.InsetClipLayer) {
            ts.appendReferenceProperty(baseNode, .InsetClipLayer)
        }
        if node.hasChangedProperty(.ContentShadowLayer) {
            ts.appendReferenceProperty(baseNode, .ContentShadowLayer)
        }
        if node.hasChangedProperty(.HeaderLayer) {
            ts.appendReferenceProperty(baseNode, .HeaderLayer)
        }
        if node.hasChangedProperty(.FooterLayer) {
            ts.appendReferenceProperty(baseNode, .FooterLayer)
        }
    }
}

#endif // ENABLE_UI_SIDE_COMPOSITING
