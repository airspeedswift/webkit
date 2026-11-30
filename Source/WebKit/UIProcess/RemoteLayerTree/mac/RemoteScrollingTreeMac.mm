/*
 * Copyright (C) 2014-2025 Apple Inc. All rights reserved.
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
#import "RemoteScrollingTreeMac.h"

#if PLATFORM(MAC) && ENABLE(UI_SIDE_COMPOSITING)

#import "Logging.h"
#import "RemoteLayerTreeHost.h"
#import "RemoteLayerTreeNode.h"
#import "RemoteScrollingCoordinatorProxy.h"
#import "RemoteScrollingTreeCocoa.h"
#import <WebCore/EventRegion.h>
#import <WebCore/FrameView.h>
#import <WebCore/LocalFrameView.h>
#import <WebCore/ScrollingThread.h>
#import <WebCore/ScrollingTreeFrameScrollingNodeMac.h>
#import <WebCore/ScrollingTreeOverflowScrollProxyNode.h>
#import <WebCore/ScrollingTreePositionedNode.h>
#import <WebCore/WebCoreCALayerExtras.h>
#import <pal/spi/cocoa/QuartzCoreSPI.h>
#import <wtf/BlockPtr.h>
#import <wtf/SetForScope.h>
#import <wtf/TZoneMallocInlines.h>
#import <wtf/text/TextStream.h>

namespace WebKit {

WTF_MAKE_TZONE_ALLOCATED_IMPL(RemoteScrollingTreeMac);

using namespace WebCore;

Ref<RemoteScrollingTree> RemoteScrollingTree::create(RemoteScrollingCoordinatorProxy& scrollingCoordinator)
{
    return adoptRef(*new RemoteScrollingTreeMac(scrollingCoordinator));
}

RemoteScrollingTreeMac::RemoteScrollingTreeMac(RemoteScrollingCoordinatorProxy& scrollingCoordinator)
    : RemoteScrollingTree(scrollingCoordinator)
{
    ASSERT(isMainRunLoop());
    ScrollingThread::dispatch([protectedThis = Ref { *this }]() {
        if ([CATransaction respondsToSelector:@selector(setDisableImplicitTransactionMainThreadAssert:)])
            [CATransaction setDisableImplicitTransactionMainThreadAssert:YES];

        [CATransaction setDefaultDisableRunLoopObserverCommits:YES];
    });
}

RemoteScrollingTreeMac::~RemoteScrollingTreeMac() = default;

void RemoteScrollingTreeMac::dispatchToScrollingThread(void (^block)(void))
{
    ScrollingThread::dispatch(makeBlockPtr(block));
}

void RemoteScrollingTreeMac::lockLayersForHitTesting()
{
    m_layerHitTestMutex.lock();
}

void RemoteScrollingTreeMac::unlockLayersForHitTesting()
{
    m_layerHitTestMutex.unlock();
}

static std::optional<ScrollingNodeID> scrollingNodeIDForLayer(CALayer *layer)
{
    RefPtr layerTreeNode = RemoteLayerTreeNode::forCALayer(layer);
    if (!layerTreeNode)
        return std::nullopt;

    return layerTreeNode->scrollingNodeID();
}

bool RemoteScrollingTreeMac::isScrolledBy(ScrollingNodeID scrollingNodeID, CALayer *hitLayer) const
{
    for (RetainPtr layer = hitLayer; layer; layer = [layer superlayer]) {
        auto nodeID = scrollingNodeIDForLayer(layer.get());
        if (nodeID == scrollingNodeID)
            return true;

        RefPtr scrollingNode = nodeForID(nodeID);
        if (RefPtr scollProxyNode = dynamicDowncast<ScrollingTreeOverflowScrollProxyNode>(scrollingNode)) {
            auto actingOverflowScrollingNodeID = scollProxyNode->overflowScrollingNodeID();
            if (actingOverflowScrollingNodeID == scrollingNodeID)
                return true;
        }

        if (RefPtr positionedNode = dynamicDowncast<ScrollingTreePositionedNode>(scrollingNode)) {
            if (positionedNode->relatedOverflowScrollingNodes().contains(scrollingNodeID))
                return false;
        }
    }

    return false;
}

RemoteScrollingTreeMacLayersAtPoint RemoteScrollingTreeMac::layersAtPointToCheckForScrolling(FloatPoint point, bool& hasAnyNonInteractiveScrollingLayers)
{
    RefPtr rootScrollingNode = rootNode();
    if (!rootScrollingNode)
        return { };

    ASSERT_WITH_SECURITY_IMPLICATION(m_layerHitTestMutex.isLocked());

    RetainPtr scrolledContentsLayer { static_cast<CALayer*>(rootScrollingNode->scrolledContentsLayer()) };

    auto rootContentsLayerPosition = LocalFrameView::positionForRootContentLayer(rootScrollingNode->currentScrollPosition(), { }, rootScrollingNode->obscuredContentInsets(), rootScrollingNode->headerHeight());
    auto pointInContentsLayer = point;
    pointInContentsLayer.moveBy(rootContentsLayerPosition);

    auto layersAtPoint = WebCore::layersAtPointToCheckForScrolling(layerEventRegionContainsPoint, scrollingNodeIDForLayer, scrolledContentsLayer.get(), pointInContentsLayer, hasAnyNonInteractiveScrollingLayers);

    LOG_WITH_STREAM(UIHitTesting, stream << "RemoteScrollingTreeMac " << this << " scrollingNodeForPoint " << point << " (converted to layer point " << pointInContentsLayer << ") found " << layersAtPoint.size() << " layers");
#if !LOG_DISABLED
    for (auto [layer, point] : layersAtPoint)
        LOG_WITH_STREAM(UIHitTesting, stream << " layer " << [layer description] << " scrolling node " << scrollingNodeIDForLayer(layer.get()));
#endif

    return layersAtPoint;
}

static void collectHitTestableScrollbarLayers(const ScrollingTreeNode& node, HashSet<RetainPtr<CALayer>>& scrollbarLayers)
{
    if (RefPtr scrollingNode = dynamicDowncast<ScrollingTreeScrollingNode>(node)) {
        for (RetainPtr layer : scrollingNode->hitTestableScrollbarLayers())
            scrollbarLayers.add(WTF::move(layer));
    }

    for (const Ref<ScrollingTreeNode>& child : node.children())
        collectHitTestableScrollbarLayers(child, scrollbarLayers);
}

bool RemoteScrollingTreeMac::isPointInScrollbar(FloatPoint locationInViewCoordinates)
{
    RefPtr rootScrollingNode = rootNode();
    if (!rootScrollingNode)
        return false;

    HitTestLocker hitTestLocker { *this };

    RefPtr scrollingCoordinatorProxy = this->scrollingCoordinatorProxy();
    if (!scrollingCoordinatorProxy)
        return false;

    const auto* layerTreeHost = scrollingCoordinatorProxy->layerTreeHost();
    if (!layerTreeHost)
        return false;

    RetainPtr viewCoordinateLayer = layerTreeHost->rootLayer();
    if (!viewCoordinateLayer)
        return false;

    HashSet<RetainPtr<CALayer>> scrollbarLayers;
    collectHitTestableScrollbarLayers(*rootScrollingNode, scrollbarLayers);
    if (scrollbarLayers.isEmpty())
        return false;

    Vector<LayerAndPoint, 16> layersAtPoint;
    collectDescendantLayersAtPoint(layersAtPoint, viewCoordinateLayer, locationInViewCoordinates, [&scrollbarLayers](CALayer *layer, CGPoint localPoint) {
        return scrollbarLayers.contains(layer) || layerEventRegionContainsPoint(layer, localPoint);
    });

    if (layersAtPoint.isEmpty())
        return false;

    return scrollbarLayers.contains(layersAtPoint.last().layer);
}

#if ENABLE(WHEEL_EVENT_REGIONS)
OptionSet<EventListenerRegionType> RemoteScrollingTreeMac::eventListenerRegionTypesForPoint(FloatPoint point) const
{
    RefPtr rootScrollingNode = downcast<ScrollingTreeFrameScrollingNodeMac>(rootNode());
    if (!rootScrollingNode)
        return { };

    ASSERT_WITH_SECURITY_IMPLICATION(m_layerHitTestMutex.isLocked());

    auto rootContentsLayer = rootScrollingNode->rootContentsLayer();

    return eventRegionForPoint(rootScrollingNode->rootContentsLayer().get(), point).transform([&point](const WebCore::EventRegion& eventRegion) {
        return eventRegion.eventListenerRegionTypesForPoint(roundedIntPoint(point));
    }).value_or(OptionSet<EventListenerRegionType> { });
}
#endif

} // namespace WebKit

#endif // PLATFORM(MAC) && ENABLE(UI_SIDE_COMPOSITING)
