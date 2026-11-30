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

#if ENABLE(UI_SIDE_COMPOSITING)

#include <WebCore/ScrollingConstraints.h>
#include <WebCore/ScrollingCoordinatorTypes.h>
#include <WebCore/ScrollingTree.h>
#include <WebCore/WheelEventTestMonitor.h>
#include <wtf/TZoneMalloc.h>
#include <wtf/WeakPtr.h>

#if ENABLE(THREADED_ANIMATIONS)
#include "RemoteProgressBasedTimelineRegistry.h"
#endif

namespace WebCore {
class PlatformMouseEvent;
class ScrollingTreeOverflowScrollingNode;
#if ENABLE(THREADED_ANIMATIONS)
class ScrollingTreeScrollingNode;
#endif
};

namespace WebKit {

class RemoteScrollingCoordinatorProxy;

// The scroll update builders' layout viewport origin, which Swift spells through this name.
using OptionalFloatPoint = std::optional<WebCore::FloatPoint>;
// The scroll request identifier the scrolling tree hands back, which Swift spells through this name; WebCore's own
// name for it is in ThreadedScrollingTree.h, which builds only with a scrolling thread (not on iOS).
using MarkableScrollRequestIdentifier = Markable<WebCore::ScrollRequestIdentifier>;

#if ENABLE(THREADED_ANIMATIONS)
class RemoteAnimationTimeline;
#endif

using ScrollingTreePositionedNodeVector = Vector<Ref<WebCore::ScrollingTreePositionedNode>>;
using ScrollingTreeOverflowScrollProxyNodeVector = Vector<Ref<WebCore::ScrollingTreeOverflowScrollProxyNode>>;
using ScrollingNodeIDVector = Vector<WebCore::ScrollingNodeID>;

class SWIFT_PRIVATE_FILEID("WebKit/RemoteScrollingTree.swift") RemoteScrollingTree : public WebCore::ScrollingTree {
    WTF_MAKE_TZONE_ALLOCATED(RemoteScrollingTree);
public:
    static Ref<RemoteScrollingTree> create(RemoteScrollingCoordinatorProxy&);
    virtual ~RemoteScrollingTree();

    bool isRemoteScrollingTree() const final { return true; }

    SWIFT_UNSAFE void invalidate() final;

    virtual void willSendEventForDefaultHandling(const WebCore::PlatformWheelEvent&) { }
    virtual void waitForEventDefaultHandlingCompletion(const WebCore::PlatformWheelEvent&) { }
    virtual void receivedEventAfterDefaultHandling(const WebCore::PlatformWheelEvent&, std::optional<WebCore::WheelScrollGestureState>) { };
    virtual WebCore::WheelEventHandlingResult handleWheelEventAfterDefaultHandling(const WebCore::PlatformWheelEvent&, std::optional<WebCore::FrameIdentifier> /* defaultHandlingFrameID */, std::optional<WebCore::ScrollingNodeID>, std::optional<WebCore::WheelScrollGestureState>, bool /* wasHandled */) { return WebCore::WheelEventHandlingResult::unhandled(); }

    virtual bool isPointInScrollbar(WebCore::FloatPoint locationInViewCoordinates) { return false; }

    SWIFT_UNSAFE NODELETE RemoteScrollingCoordinatorProxy* scrollingCoordinatorProxy() const;

    void scrollingTreeNodeDidScroll(WebCore::ScrollingTreeScrollingNode&, WebCore::ScrollingLayerPositionAction = WebCore::ScrollingLayerPositionAction::Sync) override;
    void scrollingTreeNodeDidStopAnimatedScroll(WebCore::ScrollingTreeScrollingNode&) override;
    void scrollingTreeNodeDidStopWheelEventScroll(WebCore::ScrollingTreeScrollingNode&) override;
    SWIFT_UNSAFE WebCore::RequestsScrollHandling scrollingTreeNodeRequestsScroll(WebCore::ScrollingNodeID, WebCore::RequestedScrollData) override;
    SWIFT_UNSAFE bool scrollingTreeNodeRequestsKeyboardScroll(WebCore::ScrollingNodeID, WebCore::RequestedKeyboardScrollData) override;

    void didHandleScrollRequestForNode(WebCore::ScrollingNodeID, WebCore::ScrollRequestType, WebCore::FloatPoint scrollPosition, WebCore::ShouldFireScrollEnd, Markable<WebCore::ScrollRequestIdentifier>) override;

    void scrollingTreeNodeWillStartScroll(WebCore::ScrollingNodeID) override;
    void scrollingTreeNodeDidEndScroll(WebCore::ScrollingNodeID) override;
    void clearNodesWithUserScrollInProgress() override;

    void scrollingTreeNodeDidBeginScrollSnapping(WebCore::ScrollingNodeID) override;
    void scrollingTreeNodeDidEndScrollSnapping(WebCore::ScrollingNodeID) override;

    void stickyScrollingTreeNodeBeganSticking(WebCore::ScrollingNodeID) final;

    void hostedSubtreeNeedsFullCommit(WebCore::FrameIdentifier) final;
#if ENABLE(OVERLAY_REGIONS_REMOTE_EFFECT)
    void stickyScrollingTreeNodeEndedSticking(WebCore::ScrollingNodeID) final;
    void scrollingTreeNodeWillBeRemoved(WebCore::ScrollingNodeID) final;
#endif

    void currentSnapPointIndicesDidChange(WebCore::ScrollingNodeID, std::optional<unsigned> horizontal, std::optional<unsigned> vertical) override;
    void reportExposedUnfilledArea(MonotonicTime, unsigned unfilledArea) override;
    void reportSynchronousScrollingReasonsChanged(MonotonicTime, OptionSet<WebCore::SynchronousScrollingReason>) override;

    void tryToApplyLayerPositions();

    // Swift cannot construct ScrollUpdate's Variant member.
    static WebCore::ScrollUpdate scrollUpdate(WebCore::ScrollingNodeID nodeID, WebCore::ScrollUpdateType updateType) { return { .nodeID = nodeID, .scrollPosition = { }, .data = WebCore::ScrollUpdateData { .updateType = updateType } }; }
    static WebCore::ScrollUpdate positionUpdate(WebCore::ScrollingNodeID nodeID, WebCore::FloatPoint scrollPosition, WebCore::ScrollingLayerPositionAction action, OptionalFloatPoint layoutViewportOrigin, std::optional<WebCore::ScrollRelativity> scrollRelativity) { return { .nodeID = nodeID, .scrollPosition = scrollPosition, .data = WebCore::ScrollUpdateData { .updateType = WebCore::ScrollUpdateType::PositionUpdate, .updateLayerPositionAction = action, .layoutViewportOriginOrOverrideRect = layoutViewportOrigin, .scrollRelativity = scrollRelativity } }; }

#if HAVE(NSREFRESHCONTROLLER)
    float topScrollStretchForRefreshController() const override { return m_topScrollStretchForRefreshController; }
    void setTopScrollStretchForRefreshController(float height) { m_topScrollStretchForRefreshController = height; }
    float refreshControllerSnappingThreshold() const override { return m_refreshControllerSnappingThreshold; }
    void setRefreshControllerSnappingThreshold(float height) { m_refreshControllerSnappingThreshold = height; }
    void triggerMainFrameRubberBandSnapBack() override { }

    bool hasRefreshController() const override { return m_hasRefreshController; }
    void setHasRefreshController(bool hasRefreshController) { m_hasRefreshController = hasRefreshController; }
#endif

#if ENABLE(THREADED_ANIMATIONS)
    void updateTimelinesRegistration(WebCore::ProcessIdentifier, const WebCore::AcceleratedTimelinesUpdate&);
    void removeTimelines(WebCore::ProcessIdentifier);
    RefPtr<const RemoteAnimationTimeline> timeline(const TimelineID&) const;
    HashSet<Ref<RemoteProgressBasedTimeline>> timelinesForScrollingNodeIDForTesting(WebCore::ScrollingNodeID) const;
    void updateProgressBasedTimelinesForNode(const WebCore::ScrollingTreeScrollingNode&);
#endif

    // WebCore keeps the active node sets unavailable in Swift; these copy them.
    ScrollingTreePositionedNodeVector activePositionedNodesForSwift();
    ScrollingTreeOverflowScrollProxyNodeVector activeOverflowScrollProxyNodesForSwift();
    // Swift cannot downcast between C++ classes, nor look a node up without holding the tree lock.
    RefPtr<WebCore::ScrollingTreeOverflowScrollingNode> overflowScrollingNodeForSwift(std::optional<WebCore::ScrollingNodeID>);
    // Swift does not import the reference ScrollingTreePositionedNode returns; this copies it.
    static ScrollingNodeIDVector relatedOverflowScrollingNodesForSwift(const WebCore::ScrollingTreePositionedNode&);

protected:
    explicit RemoteScrollingTree(RemoteScrollingCoordinatorProxy&);

    Ref<WebCore::ScrollingTreeNode> createScrollingTreeNode(WebCore::ScrollingNodeType, WebCore::ScrollingNodeID) override;

    void receivedWheelEventWithPhases(WebCore::PlatformWheelEventPhase phase, WebCore::PlatformWheelEventPhase momentumPhase) override;
    void deferWheelEventTestCompletionForReason(WebCore::ScrollingNodeID, WebCore::WheelEventTestMonitor::DeferReason) override;
    void removeWheelEventTestCompletionDeferralForReason(WebCore::ScrollingNodeID, WebCore::WheelEventTestMonitor::DeferReason) override;
    SWIFT_UNSAFE void propagateSynchronousScrollingReasons(const HashSet<WebCore::ScrollingNodeID>&) WTF_REQUIRES_LOCK(m_treeLock) override;

    // This gets nulled out via invalidate(), since the scrolling thread can hold a ref to the ScrollingTree after the RemoteScrollingCoordinatorProxy has gone away.
    SWIFT_UNAVAILABLE_IN_SWIFT WeakPtr<RemoteScrollingCoordinatorProxy> m_scrollingCoordinatorProxy;
    SWIFT_UNAVAILABLE_IN_SWIFT bool m_hasNodesWithSynchronousScrollingReasons WTF_GUARDED_BY_LOCK(m_treeLock) { false };
#if HAVE(NSREFRESHCONTROLLER)
    float m_topScrollStretchForRefreshController { 0 };
    float m_refreshControllerSnappingThreshold { 0 };
    bool m_hasRefreshController { false };
#endif

#if ENABLE(THREADED_ANIMATIONS)
private:
    void didAddPendingScrollUpdate() override;

    mutable Lock m_progressBasedTimelineRegistryLock;
    SWIFT_UNAVAILABLE_IN_SWIFT std::unique_ptr<RemoteProgressBasedTimelineRegistry> m_progressBasedTimelineRegistry WTF_GUARDED_BY_LOCK(m_progressBasedTimelineRegistryLock);
#endif

protected:
    // The proxy as the C++ reads it, a counted reference from the WeakPtr Swift cannot hold.
    RefPtr<RemoteScrollingCoordinatorProxy> scrollingCoordinatorProxyIfExists() const;

private:
    // ScrollingTree's protected addPendingScrollUpdate is visible only from ScrollingTree.swift's FILEID.
    void addPendingScrollUpdateFromSwift(WebCore::ScrollUpdate update) { addPendingScrollUpdate(WTF::move(update)); }
    static WebCore::ScrollUpdate scrollRequestResponse(WebCore::ScrollingNodeID nodeID, WebCore::ScrollRequestType requestType, WebCore::FloatPoint scrollPosition, WebCore::ShouldFireScrollEnd shouldFireScrollEnd, Markable<WebCore::ScrollRequestIdentifier> requestIdentifier)
    {
        ASSERT(requestIdentifier);
        return { .nodeID = nodeID, .scrollPosition = scrollPosition, .shouldFireScrollEnd = shouldFireScrollEnd, .data = WebCore::ScrollRequestResponseData { .requestType = requestType, .responseIdentifier = *requestIdentifier } };
    }
} DERIVED_CLASS_SWIFT_SHARED_REFERENCE(.ref, .deref);

} // namespace WebKit

SPECIALIZE_TYPE_TRAITS_SCROLLING_TREE(WebKit::RemoteScrollingTree, isRemoteScrollingTree());

#endif // ENABLE(UI_SIDE_COMPOSITING)
