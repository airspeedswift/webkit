/*
 * Copyright (C) 2014-2015 Apple Inc. All rights reserved.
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

#import "config.h"
#import "RemoteScrollingCoordinatorProxyIOS.h"

#if PLATFORM(IOS_FAMILY)

#import "RemoteLayerTreeDrawingAreaProxyIOS.h"
#import "RemoteLayerTreeHost.h"
#import "RemoteLayerTreeNode.h"
#import "ScrollingTreeFrameScrollingNodeRemoteIOS.h"
#import "ScrollingTreeOverflowScrollingNodeIOS.h"
#import "ScrollingTreePluginScrollingNodeIOS.h"
#import "WKBaseScrollView.h"
#import "WKWebView.h"
#import "WebPageProxy.h"
#import "WebProcessProxy.h"
#import <WebCore/LocalFrameView.h>
#import <WebCore/ScrollSnapOffsetsInfo.h>
#import <WebCore/ScrollTypes.h>
#import <WebCore/ScrollingStateFrameScrollingNode.h>
#import <WebCore/ScrollingStateOverflowScrollProxyNode.h>
#import <WebCore/ScrollingStateOverflowScrollingNode.h>
#import <WebCore/ScrollingStatePluginScrollingNode.h>
#import <WebCore/ScrollingStatePositionedNode.h>
#import <WebCore/ScrollingStateStickyNode.h>
#import <WebCore/ScrollingStateTree.h>
#import <WebCore/ScrollingTreeFrameScrollingNode.h>
#import <WebCore/ScrollingTreeOverflowScrollProxyNode.h>
#import <WebCore/ScrollingTreeOverflowScrollingNode.h>
#import <WebCore/ScrollingTreePluginScrollingNode.h>
#import <WebCore/ScrollingTreePositionedNode.h>
#import <WebCore/ScrollingTreeStickyNodeCocoa.h>
#import <tuple>
#import <wtf/SystemTracing.h>
#import <wtf/TZoneMallocInlines.h>

#if ENABLE(OVERLAY_REGIONS_IN_EVENT_REGION)
#import "WKWebViewIOS.h"
#endif

#if ENABLE(GAZE_GLOW_FOR_INTERACTION_REGIONS)
#import "UIKitUtilities.h"
#endif

namespace WebKit {

WTF_MAKE_TZONE_ALLOCATED_IMPL(RemoteScrollingCoordinatorProxyIOS);

using namespace WebCore;

RemoteScrollingCoordinatorProxyIOS::RemoteScrollingCoordinatorProxyIOS(WebPageProxy& webPageProxy)
    : RemoteScrollingCoordinatorProxy(webPageProxy)
{
}

// Out of line so that the key function, and with it the vtable, stays in C++ (which has no RTTI): the first other
// virtual member is implemented in Swift.
RemoteScrollingCoordinatorProxyIOS::~RemoteScrollingCoordinatorProxyIOS() = default;

void RemoteScrollingCoordinatorProxyIOS::setTouchActionsForTouchIdentifier(OptionSet<TouchAction> touchActions, unsigned touchIdentifier)
{
    m_touchActionsByTouchIdentifier.set(touchIdentifier, touchActions);
}

UIScrollView *RemoteScrollingCoordinatorProxyIOS::scrollViewForScrollingNodeID(std::optional<ScrollingNodeID> nodeID) const
{
    RefPtr treeNode = scrollingTree().nodeForID(nodeID);

    if (RefPtr overflowScrollingNode = dynamicDowncast<ScrollingTreeOverflowScrollingNodeIOS>(treeNode))
        return overflowScrollingNode->scrollView();

    if (RefPtr frameScrollingNode = dynamicDowncast<ScrollingTreeFrameScrollingNodeRemoteIOS>(treeNode))
        return frameScrollingNode->scrollView();

    if (RefPtr pluginScrollingNode = dynamicDowncast<ScrollingTreePluginScrollingNodeIOS>(treeNode))
        return pluginScrollingNode->scrollView();

    return nil;
}


#if ENABLE(OVERLAY_REGIONS_IN_EVENT_REGION)

void RemoteScrollingCoordinatorProxyIOS::updateOverlayRegions(const Vector<WebCore::PlatformLayerIdentifier>& destroyedLayers)
{
    // Swift takes the vector by value: an implementation taking it by reference would be unsafe.
    updateOverlayRegionsAfterLayersWereDestroyed(Vector { destroyedLayers });
}

auto RemoteScrollingCoordinatorProxyIOS::overflowRelatedNodeIDs(ScrollingNodeID scrollingNodeID) -> OverlayRegionScrollingNodeIDs
{
    auto& relatedNodesMap = scrollingTree().overflowRelatedNodes();
    auto relatedIterator = relatedNodesMap.find(scrollingNodeID);
    if (relatedIterator == relatedNodesMap.end())
        return { };
    return relatedIterator->value;
}

WebCore::Region RemoteScrollingCoordinatorProxyIOS::eventRegionOf(const RemoteLayerTreeNode& node)
{
    return node.eventRegion().region();
}

#if ENABLE(OVERLAY_REGIONS_REMOTE_EFFECT)

static bool overlayDrawsAboveScrollView(const HashSet<RetainPtr<UIView>>& overlayAncestors, const HashSet<RetainPtr<UIView>>& targetScrollViewAncestors)
{
    auto commonAncestors = overlayAncestors.intersectionWith(targetScrollViewAncestors);
    if (commonAncestors.isEmpty())
        return false;

    for (RetainPtr ancestor : commonAncestors) {
        bool foundOverlaySubtree = false;
        for (UIView* subview in [ancestor subviews]) {
            if (commonAncestors.contains(subview))
                break;

            if (overlayAncestors.contains(subview))
                foundOverlaySubtree = true;
            if (targetScrollViewAncestors.contains(subview))
                return !foundOverlaySubtree;
        }
    }

    return false;
}

void RemoteScrollingCoordinatorProxyIOS::updateAllFixedAndStickyOverlayRegions()
{
    for (auto& [layerID, scrollingNodeID] : m_fixedAndStickyScrollingNodesByLayerID)
        updateOverlayRegionForNode(scrollingNodeID);
}

void RemoteScrollingCoordinatorProxyIOS::updateOverlayRegionForNode(WebCore::ScrollingNodeID nodeID)
{
    auto layerIDIterator = m_layerIDsByFixedAndStickyScrollingNodeID.find(nodeID);
    if (layerIDIterator == m_layerIDsByFixedAndStickyScrollingNodeID.end())
        return;

    auto& layerTreeHost = drawingAreaIOS().remoteLayerTreeHost();
    RefPtr node = layerTreeHost.nodeForID(layerIDIterator->value);
    if (!node)
        return;

    RefPtr scrollingNode = scrollingTree().nodeForID(nodeID);
    if (!scrollingNode)
        return;

    node->setIsFixedSubtreeRoot(true);

    bool isStickyNode = scrollingNode->isStickyNode();
    bool isCurrentlySticking = isStickyNode && downcast<ScrollingTreeStickyNodeCocoa>(*scrollingNode).isCurrentlySticking();

    bool shouldHaveExclusions = nodeQualifiesForOverlayRegionExclusions(*node, isStickyNode);
    if (isStickyNode && !isCurrentlySticking)
        shouldHaveExclusions = false;
    node->updateExclusionRegionAndDescendants(shouldHaveExclusions);
}

bool RemoteScrollingCoordinatorProxyIOS::nodeQualifiesForOverlayRegionExclusions(const RemoteLayerTreeNode& node, bool isStickyNode) const
{
    if (!m_selectedOverlayRegionScrollView)
        return false;

    RetainPtr overlayView = node.uiView();
    if (!overlayView)
        return false;

    RetainPtr<WKBaseScrollView> enclosingScrollView;
    HashSet<RetainPtr<UIView>> overlayAncestors;

    auto& layerTreeHost = drawingAreaIOS().remoteLayerTreeHost();
    for (RetainPtr<UIView> ancestor = overlayView; ancestor; ancestor = [ancestor superview]) {
        overlayAncestors.add(ancestor);

        if (RefPtr ancestorNode = RemoteLayerTreeNode::forCALayer([ancestor layer])) {
            if (auto actingScrollContainerID = ancestorNode->actingScrollContainerID()) {
                if (RefPtr actingNode = layerTreeHost.nodeForID(*actingScrollContainerID))
                    enclosingScrollView = dynamic_objc_cast<WKBaseScrollView>(actingNode->uiView());
                break;
            }
        }

        if (RetainPtr scrollView = dynamic_objc_cast<WKBaseScrollView>(ancestor.get())) {
            enclosingScrollView = scrollView;
            break;
        }
    }

    if (!enclosingScrollView)
        return false;

    if (enclosingScrollView == m_selectedOverlayRegionScrollView)
        return true;

    if (isStickyNode)
        return false;

    HashSet<RetainPtr<UIView>> targetScrollViewAncestors;
    for (RetainPtr<UIView> ancestor = [m_selectedOverlayRegionScrollView superview]; ancestor; ancestor = [ancestor superview]) {
        targetScrollViewAncestors.add(ancestor);
        if ([ancestor isKindOfClass:[WKWebView class]])
            break;
    }

    return overlayDrawsAboveScrollView(overlayAncestors, targetScrollViewAncestors);
}

void RemoteScrollingCoordinatorProxyIOS::stickyScrollingTreeNodeBeganSticking(WebCore::ScrollingNodeID nodeID)
{
    RemoteScrollingCoordinatorProxy::stickyScrollingTreeNodeBeganSticking(nodeID);
    updateOverlayRegionForNode(nodeID);
}

void RemoteScrollingCoordinatorProxyIOS::stickyScrollingTreeNodeEndedSticking(WebCore::ScrollingNodeID nodeID)
{
    updateOverlayRegionForNode(nodeID);
}

void RemoteScrollingCoordinatorProxyIOS::scrollingTreeNodeWillBeRemoved(WebCore::ScrollingNodeID nodeID)
{
    auto layerIDIterator = m_layerIDsByFixedAndStickyScrollingNodeID.find(nodeID);
    if (layerIDIterator == m_layerIDsByFixedAndStickyScrollingNodeID.end())
        return;

    auto layerID = layerIDIterator->value;
    m_layerIDsByFixedAndStickyScrollingNodeID.remove(layerIDIterator);
    m_fixedAndStickyScrollingNodesByLayerID.remove(layerID);

    auto& layerTreeHost = drawingAreaIOS().remoteLayerTreeHost();
    RefPtr node = layerTreeHost.nodeForID(layerID);
    if (node) {
        node->setIsFixedSubtreeRoot(false);
        node->updateExclusionRegionAndDescendants(false);
    }
}

#endif // ENABLE(OVERLAY_REGIONS_REMOTE_EFFECT)

#endif // ENABLE(OVERLAY_REGIONS_IN_EVENT_REGION)

void RemoteScrollingCoordinatorProxyIOS::connectStateNodeLayers(ScrollingStateTree& stateTree, const RemoteLayerTreeHost& layerTreeHost)
{
    for (auto& node : stateTree.nodeMap().values())
        connectLayersOfStateNode(node.get(), layerTreeHost);
}

RemoteLayerTreeDrawingAreaProxyIOS& RemoteScrollingCoordinatorProxyIOS::drawingAreaIOS() const
{
    return *downcast<RemoteLayerTreeDrawingAreaProxyIOS>(webPageProxy().drawingArea());
}

#if ENABLE(THREADED_ANIMATIONS)
void RemoteScrollingCoordinatorProxyIOS::updateTimelinesRegistration(WebCore::ProcessIdentifier processIdentifier, const WebCore::AcceleratedTimelinesUpdate& timelinesUpdate, MonotonicTime now)
{
    scrollingTree().updateTimelinesRegistration(processIdentifier, timelinesUpdate);
    if (!m_monotonicTimelineRegistry)
        m_monotonicTimelineRegistry = makeUnique<RemoteMonotonicTimelineRegistry>();
    m_monotonicTimelineRegistry->update(processIdentifier, timelinesUpdate, now);
    if (m_monotonicTimelineRegistry->isEmpty())
        m_monotonicTimelineRegistry = nullptr;
}

RefPtr<const RemoteAnimationTimeline> RemoteScrollingCoordinatorProxyIOS::timeline(const TimelineID& timelineID) const
{
    if (m_monotonicTimelineRegistry) {
        if (RefPtr timeline = m_monotonicTimelineRegistry->get(timelineID))
            return timeline;
    }
    return scrollingTree().timeline(timelineID);
}

#endif

#undef MESSAGE_CHECK

} // namespace WebKit

#endif // PLATFORM(IOS_FAMILY)
