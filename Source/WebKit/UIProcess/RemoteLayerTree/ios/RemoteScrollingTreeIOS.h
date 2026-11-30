/*
 * Copyright (C) 2014 Apple Inc. All rights reserved.
 *
 * Redistribution and use in source and binary forms, with or without
 * modification, are permitted provided that the following conditions
 * are met:
 * 1. Redistributions of source code must retain the above copyright
 *    notice, this list of conditions and the following disclaimer.
 * 2. Redistributions in binary form must reproduce the above copyright
 *    notice, this list of conditions and the following disclaimer in the
 *    documentation and/or other materials provided with the distribution.
 *
 * THIS SOFTWARE IS PROVIDED BY APPLE INC. AND ITS CONTRIBUTORS ``AS IS''
 * AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO,
 * THE IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR
 * PURPOSE ARE DISCLAIMED. IN NO EVENT SHALL APPLE INC. OR ITS CONTRIBUTORS
 * BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR
 * CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF
 * SUBSTITUTE GOODS OR SERVICES; LOSS OF USE, DATA, OR PROFITS; OR BUSINESS
 * INTERRUPTION) HOWEVER CAUSED AND ON ANY THEORY OF LIABILITY, WHETHER IN
 * CONTRACT, STRICT LIABILITY, OR TORT (INCLUDING NEGLIGENCE OR OTHERWISE)
 * ARISING IN ANY WAY OUT OF THE USE OF THIS SOFTWARE, EVEN IF ADVISED OF
 * THE POSSIBILITY OF SUCH DAMAGE.
 */

#pragma once

#if PLATFORM(IOS_FAMILY) && ENABLE(UI_SIDE_COMPOSITING)

#include "RemoteScrollingTree.h"
#include <wtf/TZoneMalloc.h>

namespace WebKit {

class RemoteScrollingCoordinatorProxy;

// For Swift, which cannot name a template specialization.
using RefScrollingTreeNodeIOS = Ref<WebCore::ScrollingTreeNode>;

class SWIFT_PRIVATE_FILEID("WebKit/RemoteScrollingTreeIOS.swift") RemoteScrollingTreeIOS final : public RemoteScrollingTree {
    WTF_MAKE_TZONE_ALLOCATED(RemoteScrollingTreeIOS);
public:
    explicit RemoteScrollingTreeIOS(RemoteScrollingCoordinatorProxy&);
    virtual ~RemoteScrollingTreeIOS();

private:
    RefScrollingTreeNodeIOS createScrollingTreeNode(WebCore::ScrollingNodeType, WebCore::ScrollingNodeID) final;
    // For Swift, whose super call reaches ScrollingTree's pure virtual member instead of RemoteScrollingTree's.
    RefScrollingTreeNodeIOS createRemoteScrollingTreeNode(WebCore::ScrollingNodeType nodeType, WebCore::ScrollingNodeID nodeID) { return RemoteScrollingTree::createScrollingTreeNode(nodeType, nodeID); }

    void scrollingTreeNodeDidScroll(WebCore::ScrollingTreeScrollingNode&, WebCore::ScrollingLayerPositionAction) final;
    void scrollingTreeNodeWillStartPanGesture(WebCore::ScrollingNodeID) final;

    // The base classes' protected members are visible only from their own Swift files. Swift's super binds to the
    // first class that declares a member, so it cannot reach RemoteScrollingTree's override of ScrollingTree's member.
    using RemoteScrollingTree::scrollingCoordinatorProxyIfExists;
    void scrollingTreeNodeDidScrollInRemoteScrollingTreeFromSwift(WebCore::ScrollingTreeScrollingNode& node, WebCore::ScrollingLayerPositionAction action) { RemoteScrollingTree::scrollingTreeNodeDidScroll(node, action); }
};

} // namespace WebKit

#endif // PLATFORM(IOS_FAMILY) && ENABLE(UI_SIDE_COMPOSITING)
