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

#if ENABLE(UI_SIDE_COMPOSITING)
#include "RemoteScrollingCoordinatorProxy.h"

#include "MessageSenderInlines.h"
#include "NativeWebWheelEvent.h"
#include "RemoteLayerTreeDrawingAreaProxy.h"
#include "RemoteLayerTreeScrollingPerformanceData.h"
#include "RemoteScrollingCoordinator.h"
#include "RemoteScrollingCoordinatorMessages.h"
#include "RemoteScrollingCoordinatorTransaction.h"
#include "WebEventConversion.h"
#include "WebPageProxy.h"
#include "WebProcessProxy.h"
#include <WebCore/ScrollingStateFrameScrollingNode.h>
#include <WebCore/ScrollingStateScrollingNode.h>
#include <WebCore/ScrollingStateStickyNode.h>
#include <WebCore/ScrollingStateTree.h>
#include <WebCore/ScrollingTreeFrameScrollingNode.h>
#include <WebCore/ScrollingTreeOverflowScrollProxyNode.h>
#include <WebCore/ScrollingTreeOverflowScrollingNode.h>
#include <WebCore/ScrollingTreePositionedNode.h>
#include <wtf/RuntimeApplicationChecks.h>
#include <wtf/TZoneMallocInlines.h>

#include "WebKit-Swift.h"

namespace WebKit {
using namespace WebCore;

#define MESSAGE_CHECK_WITH_RETURN_VALUE(assertion, returnValue) MESSAGE_CHECK_WITH_RETURN_VALUE_BASE(assertion, connection, returnValue)

WTF_MAKE_TZONE_ALLOCATED_IMPL(RemoteScrollingCoordinatorProxy);

RemoteScrollingCoordinatorProxy::RemoteScrollingCoordinatorProxy(WebPageProxy& webPageProxy)
    : m_webPageProxy(webPageProxy)
    , m_scrollingTree(RemoteScrollingTree::create(*this))
{
}

RemoteScrollingCoordinatorProxy::~RemoteScrollingCoordinatorProxy()
{
    m_scrollingTree->invalidate();
}

void RemoteScrollingCoordinatorProxy::invalidate()
{
    m_isInvalidated = true;
    m_scrollingTree->invalidate();
}

WebPageProxy& RemoteScrollingCoordinatorProxy::webPageProxy() const
{
    return m_webPageProxy.get();
}

const RemoteLayerTreeHost* RemoteScrollingCoordinatorProxy::layerTreeHost() const
{
    if (auto* remoteDrawingArea = dynamicDowncast<RemoteLayerTreeDrawingAreaProxy>(m_webPageProxy->drawingArea()))
        return &remoteDrawingArea->remoteLayerTreeHost();
    ASSERT_NOT_REACHED();
    return nullptr;
}

ScrollRequestData RemoteScrollingCoordinatorProxy::commitScrollingTreeState(IPC::Connection& connection, const RemoteScrollingCoordinatorTransaction& transaction, std::optional<LayerHostingContextIdentifier> identifier)
{
    m_scrollRequestData.clear();

    auto stateTree = WTF::move(const_cast<RemoteScrollingCoordinatorTransaction&>(transaction).scrollingStateTree());

    if (auto frameID = transaction.rootFrameIdentifier(); identifier && frameID && m_framesAwaitingFullScrollingTreeCommit.contains(*frameID)) {
        if (!transaction.isFullCommit() && !stateTree->hasNewRootStateNode()) {
            respondToScrollRequestsInDiscardedCommit(*stateTree, *frameID);
            if (transaction.clearScrollLatching())
                m_scrollingTree->clearLatchedNode();
            return { };
        }
        m_framesAwaitingFullScrollingTreeCommit.remove(*frameID);
    }

    if (stateTree->hasChangedProperties()) {
        auto* layerTreeHost = this->layerTreeHost();
        if (!layerTreeHost) {
            ASSERT_NOT_REACHED();
            return { };
        }

        stateTree->setRootFrameIdentifier(transaction.rootFrameIdentifier());

        ASSERT(stateTree);
        connectStateNodeLayers(*stateTree, *layerTreeHost);
        bool succeeded = m_scrollingTree->commitTreeState(WTF::move(stateTree), identifier);

        MESSAGE_CHECK_WITH_RETURN_VALUE(succeeded, ScrollRequestData());
    }

    if (transaction.clearScrollLatching())
        m_scrollingTree->clearLatchedNode();

    return std::exchange(m_scrollRequestData, { });
}

ScrollingStateNodeVector RemoteScrollingCoordinatorProxy::stateNodesForSwift(const ScrollingStateTree& stateTree)
{
    return copyToVector(stateTree.nodeMap().values());
}

ScrollRequestData RemoteScrollingCoordinatorProxy::requestedScrollDataForSwift(const ScrollingStateScrollingNode& node)
{
    return node.requestedScrollData();
}

void RemoteScrollingCoordinatorProxy::handleWheelEvent(Ref<WebWheelEvent> wheelEvent, RectEdges<WebCore::RubberBandingBehavior> rubberBandableEdges)
{
#if !(PLATFORM(MAC) && ENABLE(UI_SIDE_COMPOSITING))
    auto platformWheelEvent = platform(wheelEvent);

    // Replicate the hack in EventDispatcher::internalWheelEvent(). We could pass rubberBandableEdges all the way through the
    // WebProcess and back via the ScrollingTree, but we only ever need to consult it here.
    m_scrollingTree->setClientAllowedMainFrameRubberBandableEdges(rubberBandableEdges);

    auto processingSteps = m_scrollingTree->determineWheelEventProcessing(platformWheelEvent);
    if (!processingSteps.contains(WheelEventProcessingSteps::AsyncScrolling)) {
        continueWheelEventHandling(WTF::move(wheelEvent), { processingSteps, false });
        return;
    }

    m_scrollingTree->willProcessWheelEvent();

    auto filteredEvent = filteredWheelEvent(platformWheelEvent);
    auto result = m_scrollingTree->handleWheelEvent(filteredEvent, processingSteps);
    didReceiveWheelEvent(result.wasHandled);

    continueWheelEventHandling(WTF::move(wheelEvent), result);
#else
    UNUSED_PARAM(wheelEvent);
    UNUSED_PARAM(rubberBandableEdges);
#endif
}

void RemoteScrollingCoordinatorProxy::continueWheelEventHandling(Ref<WebWheelEvent> wheelEvent, WheelEventHandlingResult result)
{
    bool willStartSwipe = m_scrollingTree->willWheelEventStartSwipeGesture(platform(wheelEvent));
    protect(webPageProxy())->continueWheelEventHandling(WTF::move(wheelEvent), result, willStartSwipe);
}

void RemoteScrollingCoordinatorProxy::currentSnapPointIndicesDidChange(WebCore::ScrollingNodeID nodeID, std::optional<unsigned> horizontal, std::optional<unsigned> vertical)
{
    protect(webPageProxy())->sendToProcessContainingFrame(m_scrollingTree->frameIDForScrollingNodeID(nodeID), Messages::RemoteScrollingCoordinator::CurrentSnapPointIndicesChangedForNode(nodeID, horizontal, vertical));
}

ScrollingTreePositionedNodeVector RemoteScrollingCoordinatorProxy::activePositionedNodesInScrollingTree()
{
    return m_scrollingTree->activePositionedNodesForSwift();
}

ScrollingTreeOverflowScrollProxyNodeVector RemoteScrollingCoordinatorProxy::activeOverflowScrollProxyNodesInScrollingTree()
{
    return m_scrollingTree->activeOverflowScrollProxyNodesForSwift();
}

RefPtr<ScrollingTreeOverflowScrollingNode> RemoteScrollingCoordinatorProxy::overflowScrollingNodeInScrollingTree(std::optional<ScrollingNodeID> nodeID)
{
    return m_scrollingTree->overflowScrollingNodeForSwift(nodeID);
}

bool RemoteScrollingCoordinatorProxy::isPositionUpdateForSwift(const ScrollUpdate& update)
{
    auto* updateData = std::get_if<ScrollUpdateData>(&update.data);
    return updateData && updateData->updateType == ScrollUpdateType::PositionUpdate;
}

bool RemoteScrollingCoordinatorProxy::recordScrollForPerformanceData(const ScrollUpdate& update)
{
    Ref webPageProxy = this->webPageProxy();
    auto* scrollPerfData = webPageProxy->scrollingPerformanceData();
    auto& updateData = std::get<ScrollUpdateData>(update.data);
    if (!scrollPerfData || !updateData.layoutViewportOriginOrOverrideRect)
        return true;

    // updateData.layoutViewportOriginOrOverrideRect is set for frame scrolls and is an origin (point)
    if (!std::holds_alternative<FloatPoint>(*updateData.layoutViewportOriginOrOverrideRect)) {
        ASSERT_NOT_REACHED();
        return false;
    }

    auto layoutViewport = m_scrollingTree->layoutViewport();
    layoutViewport.setLocation(std::get<FloatPoint>(*updateData.layoutViewportOriginOrOverrideRect));
    scrollPerfData->didScroll(layoutViewport);
    return true;
}

#if !LOG_DISABLED
String RemoteScrollingCoordinatorProxy::descriptionForSwift(const ScrollUpdate& update)
{
    TextStream stream;
    stream << update;
    return stream.release();
}
#endif

void RemoteScrollingCoordinatorProxy::receivedLastScrollingTreeNodeUpdateReply()
{
    LOG_WITH_STREAM(Scrolling, stream << "RemoteScrollingCoordinatorProxy::receivedLastScrollingTreeNodeUpdateReply - has pending updates " << m_scrollingTree->hasPendingScrollUpdates());
    m_waitingForDidScrollReply = false;

    if (!m_scrollingTree->hasPendingScrollUpdates())
        return;

    RunLoop::mainSingleton().dispatch([weakThis = WeakPtr { *this }]() {
        if (RefPtr protectedThis = weakThis)
            protectedThis->sendScrollingTreeNodeUpdate();
    });
}

void RemoteScrollingCoordinatorProxy::sendUIStateChangedIfNecessary()
{
    if (!m_uiState.changes())
        return;

    protect(webPageProxy())->forEachWebContentProcess([&](auto& process, auto pageID) {
        process.send(Messages::RemoteScrollingCoordinator::ScrollingStateInUIProcessChanged(m_uiState), pageID);
    });
    m_uiState.clearChanges();
}

void RemoteScrollingCoordinatorProxy::reportSynchronousScrollingReasonsChanged(MonotonicTime timestamp, OptionSet<SynchronousScrollingReason> reasons)
{
    if (WebKit::RemoteLayerTreeScrollingPerformanceData* scrollPerfData = m_webPageProxy->scrollingPerformanceData())
        scrollPerfData->didChangeSynchronousScrollingReasons(timestamp, reasons.toRaw());
}

void RemoteScrollingCoordinatorProxy::receivedWheelEventWithPhases(PlatformWheelEventPhase phase, PlatformWheelEventPhase momentumPhase)
{
    protect(protect(webPageProxy())->legacyMainFrameProcess())->send(Messages::RemoteScrollingCoordinator::ReceivedWheelEventWithPhases(phase, momentumPhase), m_webPageProxy->webPageIDInMainFrameProcess());
}

void RemoteScrollingCoordinatorProxy::deferWheelEventTestCompletionForReason(std::optional<ScrollingNodeID> nodeID, WheelEventTestMonitor::DeferReason reason)
{
    if (isMonitoringWheelEvents() && nodeID)
        protect(protect(webPageProxy())->legacyMainFrameProcess())->send(Messages::RemoteScrollingCoordinator::StartDeferringScrollingTestCompletionForNode(*nodeID, reason), m_webPageProxy->webPageIDInMainFrameProcess());
}

void RemoteScrollingCoordinatorProxy::removeWheelEventTestCompletionDeferralForReason(std::optional<ScrollingNodeID> nodeID, WheelEventTestMonitor::DeferReason reason)
{
    if (isMonitoringWheelEvents() && nodeID)
        protect(protect(webPageProxy())->legacyMainFrameProcess())->send(Messages::RemoteScrollingCoordinator::StopDeferringScrollingTestCompletionForNode(*nodeID, reason), m_webPageProxy->webPageIDInMainFrameProcess());
}

void RemoteScrollingCoordinatorProxy::scrollingTreeNodeScrollbarVisibilityDidChange(WebCore::ScrollingNodeID nodeID, ScrollbarOrientation orientation, bool isVisible)
{
    protect(webPageProxy())->sendToProcessContainingFrame(m_scrollingTree->frameIDForScrollingNodeID(nodeID), Messages::RemoteScrollingCoordinator::ScrollingTreeNodeScrollbarVisibilityDidChange(nodeID, orientation, isVisible));
}

void RemoteScrollingCoordinatorProxy::requestFullScrollingTreeCommitForFrame(WebCore::FrameIdentifier frameID)
{
    ASSERT(!m_framesAwaitingFullScrollingTreeCommit.contains(frameID));
    m_framesAwaitingFullScrollingTreeCommit.add(frameID);
    protect(webPageProxy())->sendToProcessContainingFrame(frameID, Messages::RemoteScrollingCoordinator::RequestFullScrollingTreeCommit(frameID));
}

void RemoteScrollingCoordinatorProxy::scrollingTreeNodeScrollbarMinimumThumbLengthDidChange(WebCore::ScrollingNodeID nodeID, ScrollbarOrientation orientation, int minimumThumbLength)
{
    protect(webPageProxy())->sendToProcessContainingFrame(m_scrollingTree->frameIDForScrollingNodeID(nodeID), Messages::RemoteScrollingCoordinator::ScrollingTreeNodeScrollbarMinimumThumbLengthDidChange(nodeID, orientation, minimumThumbLength));
}

std::optional<PlatformLayerIdentifier> RemoteScrollingCoordinatorProxy::layerIDOfStateNode(const ScrollingStateNode& node, ScrollingStateNode::Property property)
{
    switch (property) {
    case ScrollingStateNode::Property::Layer:
        return node.layer().layerID();
    case ScrollingStateNode::Property::ScrollContainerLayer:
        return downcast<ScrollingStateScrollingNode>(node).scrollContainerLayer().layerID();
    case ScrollingStateNode::Property::ScrolledContentsLayer:
        return downcast<ScrollingStateScrollingNode>(node).scrolledContentsLayer().layerID();
    case ScrollingStateNode::Property::VerticalScrollbarLayer:
        return downcast<ScrollingStateScrollingNode>(node).verticalScrollbarLayer().layerID();
    case ScrollingStateNode::Property::HorizontalScrollbarLayer:
        return downcast<ScrollingStateScrollingNode>(node).horizontalScrollbarLayer().layerID();
    case ScrollingStateNode::Property::CounterScrollingLayer:
        return downcast<ScrollingStateFrameScrollingNode>(node).counterScrollingLayer().layerID();
    case ScrollingStateNode::Property::InsetClipLayer:
        return downcast<ScrollingStateFrameScrollingNode>(node).insetClipLayer().layerID();
    case ScrollingStateNode::Property::ContentShadowLayer:
        return downcast<ScrollingStateFrameScrollingNode>(node).contentShadowLayer().layerID();
    case ScrollingStateNode::Property::HeaderLayer:
        return downcast<ScrollingStateFrameScrollingNode>(node).headerLayer().layerID();
    case ScrollingStateNode::Property::FooterLayer:
        return downcast<ScrollingStateFrameScrollingNode>(node).footerLayer().layerID();
    case ScrollingStateNode::Property::RootContentsLayer:
        return downcast<ScrollingStateFrameScrollingNode>(node).rootContentsLayer().layerID();
    case ScrollingStateNode::Property::ViewportAnchorLayer:
        return downcast<ScrollingStateStickyNode>(node).viewportAnchorLayer().layerID();
    default:
        RELEASE_ASSERT_NOT_REACHED();
    }
}

#undef MESSAGE_CHECK_WITH_RETURN_VALUE

} // namespace WebKit

#endif // ENABLE(UI_SIDE_COMPOSITING)
