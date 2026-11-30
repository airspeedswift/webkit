/*
 * Copyright (C) 2022 Apple Inc. All rights reserved.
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

#if PLATFORM(IOS_FAMILY)

#include "RemoteScrollingCoordinatorProxy.h"
#include <wtf/TZoneMalloc.h>

#if ENABLE(OVERLAY_REGIONS_IN_EVENT_REGION)
#include <WebCore/IntRectHash.h>
#include <WebCore/Region.h>
#include <utility>
#endif

#if ENABLE(THREADED_ANIMATIONS)
#import "RemoteMonotonicTimelineRegistry.h"
#endif

OBJC_CLASS UIScrollView;
OBJC_CLASS WKBaseScrollView;

namespace WebCore {
enum class TouchAction : uint8_t;
}

namespace WebKit {

class RemoteLayerTreeDrawingAreaProxyIOS;
class RemoteLayerTreeNode;

#if ENABLE(OVERLAY_REGIONS_IN_EVENT_REGION)
using OverlayRegionRectSet = HashSet<WebCore::IntRect>;
using OverlayRegionRelatedLayerSet = HashSet<WebCore::PlatformLayerIdentifier>;
using OverlayRegionScrollingNodeIDs = Vector<WebCore::ScrollingNodeID>;
using OverlayRegionDestroyedLayerIDs = Vector<WebCore::PlatformLayerIdentifier>;
#endif

// A name Swift can spell for the touch actions of a touch.
using TouchActionSet = OptionSet<WebCore::TouchAction>;

class SWIFT_PRIVATE_FILEID("WebKit/RemoteScrollingCoordinatorProxyIOS.swift") RemoteScrollingCoordinatorProxyIOS final : public RemoteScrollingCoordinatorProxy {
    WTF_MAKE_TZONE_ALLOCATED(RemoteScrollingCoordinatorProxyIOS);
public:
    explicit RemoteScrollingCoordinatorProxyIOS(WebPageProxy&);
    ~RemoteScrollingCoordinatorProxyIOS();

    UIScrollView *scrollViewForScrollingNodeID(std::optional<WebCore::ScrollingNodeID>) const;
#if ENABLE(GAZE_GLOW_FOR_INTERACTION_REGIONS)
    HashSet<WebCore::ScrollingNodeID> nodesWithActiveUserScrolls() const { return m_uiState.nodesWithActiveUserScrolls(); }
#endif

    OptionSet<WebCore::TouchAction> activeTouchActionsForTouchIdentifier(unsigned touchIdentifier) const;
    void setTouchActionsForTouchIdentifier(OptionSet<WebCore::TouchAction>, unsigned);
    void clearTouchActionsForTouchIdentifier(unsigned);

    bool shouldSetScrollViewDecelerationRateFast() const;
    void setRootNodeIsInUserScroll(bool) override;

    CGPoint adjustTargetScrollOffsetForSnapping(CGSize maxScrollOffset, CGFloat zoomScale, CGPoint velocity, CGPoint currentScrollOffset, CGPoint targetScrollOffset);
    bool hasActiveSnapPoint() const;
    CGPoint scrollOffsetSnappedToNearestSnapPoint(CGPoint scrollOffset, CGFloat zoomScale) const;

    void updateSnapIndicesForMainFrameOffset(CGPoint scrollOffset, CGFloat zoomScale);

#if ENABLE(OVERLAY_REGIONS_IN_EVENT_REGION)
    void updateOverlayRegions(const Vector<WebCore::PlatformLayerIdentifier>& destroyedLayers = { }) override;
    void overlayRegionsEnabledChanged() override;
#endif

#if ENABLE(THREADED_ANIMATIONS)
    void animationsWereAddedToNode(RemoteLayerTreeNode&) override WTF_IGNORES_THREAD_SAFETY_ANALYSIS;
    void animationsWereRemovedFromNode(RemoteLayerTreeNode&) override;
    void updateTimelinesRegistration(WebCore::ProcessIdentifier, const WebCore::AcceleratedTimelinesUpdate&, MonotonicTime) override;
    void removeTimelines(WebCore::ProcessIdentifier) override;
    RefPtr<const RemoteAnimationTimeline> timeline(const TimelineID&) const override;
    HashSet<Ref<RemoteProgressBasedTimeline>> timelinesForScrollingNodeIDForTesting(WebCore::ScrollingNodeID) const override;
    HashSet<Ref<RemoteMonotonicTimeline>> monotonicTimelinesForProcessForTesting(WebCore::ProcessIdentifier) const override;
    void progressBasedTimelinesWereUpdatedForNode(const WebCore::ScrollingTreeScrollingNode&) override;
    SWIFT_MAIN_ACTOR bool hasHighImpactMonotonicAnimations() const override;
#endif

    void displayDidRefresh(WebCore::PlatformDisplayID) override;

private:
    RemoteLayerTreeDrawingAreaProxyIOS& drawingAreaIOS() const;

    void scrollingTreeNodeWillStartPanGesture(WebCore::ScrollingNodeID) override;
    void scrollingTreeNodeWillStartScroll(WebCore::ScrollingNodeID) override;
    void scrollingTreeNodeDidEndScroll(WebCore::ScrollingNodeID) override;

    void connectStateNodeLayers(WebCore::ScrollingStateTree&, const RemoteLayerTreeHost&) override;
    // Swift cannot walk the state tree's node map: the override calls this for each of its nodes.
    void connectLayersOfStateNode(WebCore::ScrollingStateNode&, const RemoteLayerTreeHost&);

#if ENABLE(OVERLAY_REGIONS_IN_EVENT_REGION)
    void updateOverlayRegionsAfterLayersWereDestroyed(OverlayRegionDestroyedLayerIDs);
    void selectOverlayRegionScrollViewIfNeeded();

    // By-value views of state Swift cannot walk in place (a stored HashMap, a lifetime-bound getter).
    OverlayRegionScrollingNodeIDs overlayRegionCandidateNodeIDs() const { return copyToVector(m_scrollingNodesByLayerID.values()); }
    OverlayRegionScrollingNodeIDs overflowRelatedNodeIDs(WebCore::ScrollingNodeID);
    static WebCore::Region eventRegionOf(const RemoteLayerTreeNode&);
    // Swift cannot call HashMap::add (a template), so the state node walk adds through these.
    void addFixedOrStickyOverlayRegionNode(WebCore::PlatformLayerIdentifier layerID, WebCore::ScrollingNodeID nodeID) { m_fixedAndStickyScrollingNodesByLayerID.add(layerID, nodeID); }
    void addOverlayRegionScrollingNode(WebCore::PlatformLayerIdentifier layerID, WebCore::ScrollingNodeID nodeID) { m_scrollingNodesByLayerID.add(layerID, nodeID); }
#if ENABLE(OVERLAY_REGIONS_REMOTE_EFFECT)
    void updateAllFixedAndStickyOverlayRegions();
    void updateOverlayRegionForNode(WebCore::ScrollingNodeID);
    void addOverlayRegionLayerIDOfFixedOrStickyNode(WebCore::ScrollingNodeID nodeID, WebCore::PlatformLayerIdentifier layerID) { m_layerIDsByFixedAndStickyScrollingNodeID.add(nodeID, layerID); }
    bool nodeQualifiesForOverlayRegionExclusions(const RemoteLayerTreeNode&, bool) const;

    void stickyScrollingTreeNodeBeganSticking(WebCore::ScrollingNodeID) override;
    void stickyScrollingTreeNodeEndedSticking(WebCore::ScrollingNodeID) override;
    void scrollingTreeNodeWillBeRemoved(WebCore::ScrollingNodeID) override;
#else
    void updateOverlayRegionLayers();
#endif
#endif

    WebCore::FloatRect currentLayoutViewport() const;

    using RemoteScrollingCoordinatorProxy::scrollingTree;
    using RemoteScrollingCoordinatorProxy::sendUIStateChangedIfNecessary;

#if ENABLE(THREADED_ANIMATIONS)
    void updateTimeDependentAnimationStacks();
    RemoteMonotonicTimelineRegistry* monotonicTimelineRegistry() const { return m_monotonicTimelineRegistry.get(); }
#endif

    HashMap<unsigned, OptionSet<WebCore::TouchAction>> m_touchActionsByTouchIdentifier;

#if ENABLE(OVERLAY_REGIONS_IN_EVENT_REGION)
    HashMap<WebCore::PlatformLayerIdentifier, WebCore::ScrollingNodeID> m_scrollingNodesByLayerID;
    HashMap<WebCore::PlatformLayerIdentifier, WebCore::ScrollingNodeID> m_fixedAndStickyScrollingNodesByLayerID;
#if ENABLE(OVERLAY_REGIONS_REMOTE_EFFECT)
    HashMap<WebCore::ScrollingNodeID, WebCore::PlatformLayerIdentifier> m_layerIDsByFixedAndStickyScrollingNodeID;
#else
    bool setLastOverlayRegionRectsIfChanged(OverlayRegionRectSet rects)
    {
        if (rects == m_lastOverlayRegionRects)
            return false;
        m_lastOverlayRegionRects = WTF::move(rects);
        return true;
    }

    OverlayRegionRectSet m_lastOverlayRegionRects;
#endif

    bool m_needsOverlayRegionScrollViewSelection { false };
    bool m_needsOverlayRegionBehaviorUpdate { false };
    RetainPtr<WKBaseScrollView> m_selectedOverlayRegionScrollView;
#endif

#if ENABLE(THREADED_ANIMATIONS)
    HashSet<WebCore::PlatformLayerIdentifier> m_animatedNodeLayerIDs;
    std::unique_ptr<RemoteMonotonicTimelineRegistry> m_monotonicTimelineRegistry;
#endif
};

} // namespace WebKit

SPECIALIZE_TYPE_TRAITS_REMOTE_SCROLLING_COORDINATOR_PROXY(RemoteScrollingCoordinatorProxyIOS, isRemoteScrollingCoordinatorProxyIOS());

#endif // PLATFORM(IOS_FAMILY)
