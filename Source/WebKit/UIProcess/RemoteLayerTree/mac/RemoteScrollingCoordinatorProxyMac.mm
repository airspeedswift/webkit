/*
 * Copyright (C) 2022-2025 Apple Inc. All rights reserved.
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
#import "RemoteScrollingCoordinatorProxyMac.h"

#if PLATFORM(MAC) && ENABLE(UI_SIDE_COMPOSITING)

#import "RemoteLayerTreeDrawingAreaProxy.h"
#import "RemoteLayerTreeDrawingAreaProxyMac.h"
#import "RemoteLayerTreeEventDispatcher.h"
#import "WebPageProxy.h"
#import <WebCore/ScrollingStateOverflowScrollProxyNode.h>
#import <WebCore/ScrollingStatePositionedNode.h>
#import <WebCore/ScrollingStateTree.h>
#import <WebCore/ScrollingTreeFrameScrollingNode.h>
#import <WebCore/ScrollingTreeOverflowScrollProxyNode.h>
#import <WebCore/ScrollingTreeOverflowScrollingNode.h>
#import <WebCore/ScrollingTreePluginScrollingNode.h>
#import <WebCore/ScrollingTreePositionedNode.h>
#import <WebCore/WheelEventDeltaFilter.h>
#import <wtf/TZoneMallocInlines.h>

namespace WebKit {

WTF_MAKE_TZONE_ALLOCATED_IMPL(RemoteScrollingCoordinatorProxyMac);

using namespace WebCore;

RemoteScrollingCoordinatorProxyMac::RemoteScrollingCoordinatorProxyMac(WebPageProxy& webPageProxy)
    : RemoteScrollingCoordinatorProxy(webPageProxy)
    , m_eventDispatcher(RemoteLayerTreeEventDispatcher::create(*this, webPageProxy.webPageIDInMainFrameProcess()))
{
    m_eventDispatcher->setScrollingTree(&scrollingTree());
}

RemoteScrollingCoordinatorProxyMac::~RemoteScrollingCoordinatorProxyMac()
{
    if (!m_isInvalidated)
        m_eventDispatcher->invalidate();
}

RefPtr<RemoteLayerTreeDrawingAreaProxyMac> RemoteScrollingCoordinatorProxyMac::drawingAreaMac() const
{
    return dynamicDowncast<RemoteLayerTreeDrawingAreaProxyMac>(protect(webPageProxy())->drawingArea());
}

void RemoteScrollingCoordinatorProxyMac::wheelEventHandlingCompleted(const PlatformWheelEvent& wheelEvent, std::optional<FrameIdentifier> defaultHandlingFrameID, std::optional<ScrollingNodeID> scrollingNodeID, std::optional<WheelScrollGestureState> gestureState, bool wasHandled)
{
    m_eventDispatcher->wheelEventHandlingCompleted(wheelEvent, defaultHandlingFrameID, scrollingNodeID, gestureState, wasHandled);
}

void RemoteScrollingCoordinatorProxyMac::connectStateNodeLayers(ScrollingStateTree& stateTree, const RemoteLayerTreeHost& layerTreeHost)
{
    for (auto& node : stateTree.nodeMap().values())
        connectLayersOfStateNode(node.get(), layerTreeHost);
}

void RemoteScrollingCoordinatorProxyMac::willCommitLayerAndScrollingTrees()
{
    scrollingTree().lockLayersForHitTesting();
#if ENABLE(THREADED_ANIMATIONS)
    m_eventDispatcher->lockForAnimationChanges();
#endif
}

void RemoteScrollingCoordinatorProxyMac::didCommitLayerAndScrollingTrees()
{
    scrollingTree().unlockLayersForHitTesting();
#if ENABLE(THREADED_ANIMATIONS)
    m_eventDispatcher->unlockForAnimationChanges();
#endif
}

void RemoteScrollingCoordinatorProxyMac::displayDidRefreshInEventDispatcher(PlatformDisplayID displayID)
{
    m_eventDispatcher->mainThreadDisplayDidRefresh(displayID);
}

void RemoteScrollingCoordinatorProxyMac::flushMainThreadTransactionIfNeededInEventDispatcher()
{
    m_eventDispatcher->flushMainThreadTransactionIfNeeded();
}

void RemoteScrollingCoordinatorProxyMac::renderingUpdateCompleteInEventDispatcher()
{
    m_eventDispatcher->renderingUpdateComplete();
}

#if ENABLE(THREADED_ANIMATIONS)
void RemoteScrollingCoordinatorProxyMac::updateTimelinesRegistration(WebCore::ProcessIdentifier processIdentifier, const WebCore::AcceleratedTimelinesUpdate& timelinesUpdate, MonotonicTime now)
{
    m_eventDispatcher->updateTimelinesRegistration(processIdentifier, timelinesUpdate, now);
}

RefPtr<const RemoteAnimationTimeline> RemoteScrollingCoordinatorProxyMac::timeline(const TimelineID& timelineID) const
{
    return m_eventDispatcher->timeline(timelineID);
}

String RemoteScrollingCoordinatorProxyMac::animationStackJSONForNodeWithIDForTesting(WebCore::PlatformLayerIdentifier layerID) const
{
    String json = emptyString();
    m_eventDispatcher->lockForAnimationChanges();
    if (RefPtr animationStack = m_eventDispatcher->animationStackForNodeWithIDForTesting(layerID))
        json = animationStack->toJSONForTesting()->toJSONString();
    m_eventDispatcher->unlockForAnimationChanges();
    return json;
}

HashSet<Ref<RemoteMonotonicTimeline>> RemoteScrollingCoordinatorProxyMac::monotonicTimelinesForProcessForTesting(WebCore::ProcessIdentifier processIdentifier) const
{
    m_eventDispatcher->lockForAnimationChanges();
    auto timelines = m_eventDispatcher->monotonicTimelinesForProcessForTesting(processIdentifier);
    m_eventDispatcher->unlockForAnimationChanges();
    return timelines;
}
#endif

} // namespace WebKit

#endif // PLATFORM(MAC) && ENABLE(UI_SIDE_COMPOSITING)
