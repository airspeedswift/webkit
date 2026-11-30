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

#include "config.h"
#include "RemoteScrollingTree.h"
#include <wtf/TZoneMallocInlines.h>

#if ENABLE(UI_SIDE_COMPOSITING)

#include "RemoteLayerTreeHost.h"
#include "RemoteScrollingCoordinatorProxy.h"
#include <WebCore/AcceleratedTimeline.h>
#include <WebCore/ScrollingTreeFixedNodeCocoa.h>
#include <WebCore/ScrollingTreeFrameHostingNode.h>
#include <WebCore/ScrollingTreeFrameScrollingNode.h>
#include <WebCore/ScrollingTreeOverflowScrollProxyNodeCocoa.h>
#include <WebCore/ScrollingTreeOverflowScrollingNode.h>
#include <WebCore/ScrollingTreePluginHostingNode.h>
#include <WebCore/ScrollingTreePluginScrollingNode.h>
#include <WebCore/ScrollingTreePositionedNodeCocoa.h>
#include <WebCore/ScrollingTreeScrollingNode.h>
#include <WebCore/ScrollingTreeStickyNodeCocoa.h>

namespace WebKit {

WTF_MAKE_TZONE_ALLOCATED_IMPL(RemoteScrollingTree);

using namespace WebCore;

RemoteScrollingTree::RemoteScrollingTree(RemoteScrollingCoordinatorProxy& scrollingCoordinator)
    : m_scrollingCoordinatorProxy(WeakPtr { scrollingCoordinator })
{
}

RemoteScrollingTree::~RemoteScrollingTree() = default;

void RemoteScrollingTree::invalidate()
{
    ASSERT_WITH_SECURITY_IMPLICATION(isMainRunLoop());
    Locker locker { m_treeLock };
    m_scrollingCoordinatorProxy = nullptr;
    removeAllNodes();
}

RemoteScrollingCoordinatorProxy* RemoteScrollingTree::scrollingCoordinatorProxy() const
{
    ASSERT_WITH_SECURITY_IMPLICATION(isMainRunLoop());
    return m_scrollingCoordinatorProxy.get();
}

RefPtr<RemoteScrollingCoordinatorProxy> RemoteScrollingTree::scrollingCoordinatorProxyIfExists() const
{
    return m_scrollingCoordinatorProxy.get();
}

RequestsScrollHandling RemoteScrollingTree::scrollingTreeNodeRequestsScroll(ScrollingNodeID nodeID, RequestedScrollData request)
{
    ASSERT_WITH_SECURITY_IMPLICATION(isMainRunLoop());

    RefPtr scrollingCoordinatorProxy = m_scrollingCoordinatorProxy;
    if (!scrollingCoordinatorProxy)
        return RequestsScrollHandling::Unhandled;

    return scrollingCoordinatorProxy->scrollingTreeNodeRequestsScroll(nodeID, request);
}

bool RemoteScrollingTree::scrollingTreeNodeRequestsKeyboardScroll(ScrollingNodeID nodeID, RequestedKeyboardScrollData request)
{
    ASSERT_WITH_SECURITY_IMPLICATION(isMainRunLoop());

    RefPtr scrollingCoordinatorProxy = m_scrollingCoordinatorProxy;
    if (!scrollingCoordinatorProxy)
        return false;

    return scrollingCoordinatorProxy->scrollingTreeNodeRequestsKeyboardScroll(nodeID, request);
}

Ref<ScrollingTreeNode> RemoteScrollingTree::createScrollingTreeNode(ScrollingNodeType nodeType, ScrollingNodeID nodeID)
{
    switch (nodeType) {
    case ScrollingNodeType::MainFrame:
    case ScrollingNodeType::Subframe:
    case ScrollingNodeType::Overflow:
    case ScrollingNodeType::PluginScrolling:
        ASSERT_NOT_REACHED(); // Subclass should have handled this.
        break;

    case ScrollingNodeType::FrameHosting:
        return ScrollingTreeFrameHostingNode::create(*this, nodeID);
    case ScrollingNodeType::PluginHosting:
        return ScrollingTreePluginHostingNode::create(*this, nodeID);
    case ScrollingNodeType::OverflowProxy:
        return ScrollingTreeOverflowScrollProxyNodeCocoa::create(*this, nodeID);
    case ScrollingNodeType::Fixed:
        return ScrollingTreeFixedNodeCocoa::create(*this, nodeID);
    case ScrollingNodeType::Sticky:
        return ScrollingTreeStickyNodeCocoa::create(*this, nodeID);
    case ScrollingNodeType::Positioned:
        return ScrollingTreePositionedNodeCocoa::create(*this, nodeID);
    }
    ASSERT_NOT_REACHED();
    return ScrollingTreeFixedNodeCocoa::create(*this, nodeID);
}

void RemoteScrollingTree::propagateSynchronousScrollingReasons(const HashSet<ScrollingNodeID>& synchronousScrollingNodes)
{
    m_hasNodesWithSynchronousScrollingReasons = !synchronousScrollingNodes.isEmpty();
}

void RemoteScrollingTree::tryToApplyLayerPositions()
{
    ASSERT(!isMainRunLoop());
    Locker locker { m_treeLock };
    if (m_hasNodesWithSynchronousScrollingReasons)
        return;

    applyLayerPositionsInternal();
}

#if ENABLE(THREADED_ANIMATIONS)
void RemoteScrollingTree::updateTimelinesRegistration(WebCore::ProcessIdentifier processIdentifier, const WebCore::AcceleratedTimelinesUpdate& timelinesUpdate)
{
    ASSERT(isMainRunLoop());
    Locker locker { m_progressBasedTimelineRegistryLock };
    if (!m_progressBasedTimelineRegistry)
        m_progressBasedTimelineRegistry = makeUnique<RemoteProgressBasedTimelineRegistry>();
    m_progressBasedTimelineRegistry->update(*this, processIdentifier, timelinesUpdate);
    if (m_progressBasedTimelineRegistry->isEmpty())
        m_progressBasedTimelineRegistry = nullptr;
}

void RemoteScrollingTree::removeTimelines(WebCore::ProcessIdentifier processIdentifier)
{
    ASSERT(isMainRunLoop());
    Locker locker { m_progressBasedTimelineRegistryLock };
    if (!m_progressBasedTimelineRegistry)
        return;
    m_progressBasedTimelineRegistry->remove(processIdentifier);
    if (m_progressBasedTimelineRegistry->isEmpty())
        m_progressBasedTimelineRegistry = nullptr;
}

RefPtr<const RemoteAnimationTimeline> RemoteScrollingTree::timeline(const TimelineID& timelineID) const
{
    Locker locker { m_progressBasedTimelineRegistryLock };
    if (m_progressBasedTimelineRegistry)
        return m_progressBasedTimelineRegistry->get(timelineID);
    return nullptr;
}

void RemoteScrollingTree::updateProgressBasedTimelinesForNode(const WebCore::ScrollingTreeScrollingNode& node)
{
    Locker locker { m_progressBasedTimelineRegistryLock };
    if (m_progressBasedTimelineRegistry)
        m_progressBasedTimelineRegistry->updateTimelinesForNode(node);
}

HashSet<Ref<RemoteProgressBasedTimeline>> RemoteScrollingTree::timelinesForScrollingNodeIDForTesting(WebCore::ScrollingNodeID scrollingNodeID) const
{
    Locker locker { m_progressBasedTimelineRegistryLock };
    if (m_progressBasedTimelineRegistry)
        return m_progressBasedTimelineRegistry->timelinesForScrollingNodeIDForTesting(scrollingNodeID);
    return { };
}
#endif

ScrollingTreePositionedNodeVector RemoteScrollingTree::activePositionedNodesForSwift()
{
    return copyToVector(activePositionedNodes());
}

ScrollingTreeOverflowScrollProxyNodeVector RemoteScrollingTree::activeOverflowScrollProxyNodesForSwift()
{
    return copyToVector(activeOverflowScrollProxyNodes());
}

RefPtr<ScrollingTreeOverflowScrollingNode> RemoteScrollingTree::overflowScrollingNodeForSwift(std::optional<ScrollingNodeID> nodeID)
{
    RefPtr overflowNode = dynamicDowncast<ScrollingTreeOverflowScrollingNode>(nodeForID(nodeID));
    ASSERT(overflowNode);
    return overflowNode;
}

ScrollingNodeIDVector RemoteScrollingTree::relatedOverflowScrollingNodesForSwift(const ScrollingTreePositionedNode& positionedNode)
{
    return positionedNode.relatedOverflowScrollingNodes();
}

} // namespace WebKit

#endif // ENABLE(UI_SIDE_COMPOSITING)
