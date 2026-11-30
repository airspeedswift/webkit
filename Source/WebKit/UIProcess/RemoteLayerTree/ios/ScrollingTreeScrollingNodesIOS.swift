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

extension WebKit.ScrollingTreeOverflowScrollingNodeIOS {
    @cxx
    @implementation
    override func commitStateBeforeChildren(_ stateNode: borrowing WebCore.ScrollingStateNode) -> Bool {
        guard let scrollingStateNode = WebCore.asScrollingStateScrollingNode(stateNode) else {
            return false
        }

        let delegate = delegate()
        if stateNode.hasChangedProperty(.ScrollContainerLayer) {
            delegate.resetScrollViewDelegate()
        }

        guard commitStateBeforeChildrenFromSwift(stateNode) else {
            return false
        }

        delegate.commitStateBeforeChildren(scrollingStateNode)
        return true
    }

    @cxx
    @implementation
    override func commitStateAfterChildren(_ stateNode: borrowing WebCore.ScrollingStateNode) -> Bool {
        guard let scrollingStateNode = WebCore.asScrollingStateScrollingNode(stateNode) else {
            return false
        }

        delegate().commitStateAfterChildren(scrollingStateNode)

        return commitStateAfterChildrenFromSwift(stateNode)
    }
}

extension WebKit.ScrollingTreeOverflowScrollingNodeIOS {
    @cxx
    @implementation
    override func repositionScrollingLayers() {
        delegate().repositionScrollingLayers()
    }

    @cxx
    @implementation
    @MainActor
    override func scrollbarStateForOrientation(_ orientation: WebCore.ScrollbarOrientation) -> WTF.String {
        scrollingNodeScrollbarStateForTesting(scrollView(), orientation)
    }
}

extension WebKit.ScrollingTreePluginScrollingNodeIOS {
    @cxx
    @implementation
    override func commitStateBeforeChildren(_ stateNode: borrowing WebCore.ScrollingStateNode) -> Bool {
        guard let scrollingStateNode = WebCore.asScrollingStateScrollingNode(stateNode) else {
            return false
        }

        let delegate = delegate()
        if stateNode.hasChangedProperty(.ScrollContainerLayer) {
            delegate.resetScrollViewDelegate()
        }

        guard commitStateBeforeChildrenFromSwift(stateNode) else {
            return false
        }

        delegate.commitStateBeforeChildren(scrollingStateNode)
        return true
    }

    @cxx
    @implementation
    override func commitStateAfterChildren(_ stateNode: borrowing WebCore.ScrollingStateNode) -> Bool {
        guard let scrollingStateNode = WebCore.asScrollingStateScrollingNode(stateNode) else {
            return false
        }

        delegate().commitStateAfterChildren(scrollingStateNode)

        return commitStateAfterChildrenFromSwift(stateNode)
    }
}

extension WebKit.ScrollingTreePluginScrollingNodeIOS {
    @cxx
    @implementation
    override func repositionScrollingLayers() {
        delegate().repositionScrollingLayers()
    }
}

#endif // WTF_PLATFORM_IOS_FAMILY
