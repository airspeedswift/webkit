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

extension WebKit.RemoteScrollingTreeIOS {
    @cxx
    @implementation
    override func scrollingTreeNodeDidScroll(
        _ node: WebCore.ScrollingTreeScrollingNode,
        _ scrollingLayerPositionAction: WebCore.ScrollingLayerPositionAction
    ) {
        assert(WTF.RunLoop.isMain())

        #if ENABLE_THREADED_ANIMATIONS
        updateProgressBasedTimelinesForNode(node)
        scrollingCoordinatorProxyIfExists().get()?.progressBasedTimelinesWereUpdatedForNode(node)
        #endif

        // Scroll updates for the main frame on iOS are sent via WebPageProxy::updateVisibleContentRects()
        if node.isRootNode() {
            // super binds to ScrollingTree's member, the first class that declares it, skipping RemoteScrollingTree's override.
            super.scrollingTreeNodeDidScroll(node, scrollingLayerPositionAction)
            return
        }

        scrollingTreeNodeDidScrollInRemoteScrollingTreeFromSwift(node, scrollingLayerPositionAction)
    }

    @cxx
    @implementation
    override func scrollingTreeNodeWillStartPanGesture(_ nodeID: WebCore.ScrollingNodeID) {
        scrollingCoordinatorProxyIfExists().get()?.scrollingTreeNodeWillStartPanGesture(nodeID)
    }

    @cxx
    @implementation
    override func createScrollingTreeNode(
        _ nodeType: WebCore.ScrollingNodeType,
        _ nodeID: WebCore.ScrollingNodeID
    ) -> WebKit.RefScrollingTreeNodeIOS {
        switch nodeType {
        case .MainFrame, .Subframe:
            return .init(WebKit.ScrollingTreeFrameScrollingNodeRemoteIOS.create(self, nodeType, nodeID).ptr())
        case .Overflow:
            return .init(WebKit.ScrollingTreeOverflowScrollingNodeIOS.create(self, nodeID).ptr())
        case .PluginScrolling:
            return .init(WebKit.ScrollingTreePluginScrollingNodeIOS.create(self, nodeID).ptr())
        default:
            return createRemoteScrollingTreeNode(nodeType, nodeID)
        }
    }
}

#endif // WTF_PLATFORM_IOS_FAMILY
