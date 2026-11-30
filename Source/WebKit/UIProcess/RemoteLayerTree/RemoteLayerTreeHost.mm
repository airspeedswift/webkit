/*
 * Copyright (C) 2012-2023 Apple Inc. All rights reserved.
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
#import "RemoteLayerTreeHost.h"

#import "Logging.h"
#import "RemoteLayerBackingStore.h"
#import "RemoteLayerTreeCommitBundle.h"
#import "RemoteLayerTreeDrawingAreaProxy.h"
#import "RemoteLayerTreeExceptionBarrier.h"
#import "RemoteLayerTreeTransaction.h"
#import "VideoPresentationManagerProxy.h"
#import "WKAnimationDelegate.h"
#import "WebKit-Swift.h"
#import "WebPageProxy.h"
#import "WebProcessProxy.h"
#import "WindowKind.h"
#import <QuartzCore/QuartzCore.h>
#import <WebCore/ColorSpace.h>
#import <WebCore/GraphicsContextCG.h>
#import <WebCore/IOSurface.h>
#import <WebCore/PlatformLayer.h>
#import <WebCore/ShareableBitmap.h>
#import <WebCore/WebCoreCALayerExtras.h>
#import <pal/spi/cocoa/QuartzCoreSPI.h>
#import <wtf/TZoneMallocInlines.h>
#import <wtf/cocoa/TypeCastsCocoa.h>
#import <wtf/cocoa/VectorCocoa.h>

#if PLATFORM(IOS_FAMILY)
#import <UIKit/UIView.h>
#if ENABLE(GAZE_GLOW_FOR_INTERACTION_REGIONS)
#import "RemoteLayerTreeInteractionRegionLayers.h"
#import "RemoteScrollingCoordinatorProxyIOS.h"
#import "UIKitUtilities.h"
#import "WKRemoteLayerTreeInteractionRegionState.h"
#import "WKWebView.h"
#endif
#endif

#import <pal/cocoa/CoreMaterialSoftLink.h>
#import <pal/cocoa/QuartzCoreSoftLink.h>

namespace WebKit {
using namespace WebCore;

WTF_MAKE_TZONE_ALLOCATED_IMPL(RemoteLayerTreeHost);

RemoteLayerTreeHost::RemoteLayerTreeHost(RemoteLayerTreeDrawingAreaProxy& drawingArea, Role role)
    : m_drawingArea(drawingArea)
#if ENABLE(GAZE_GLOW_FOR_INTERACTION_REGIONS)
    , m_interactionRegionState(adoptNS([[WKRemoteLayerTreeInteractionRegionState alloc] init]))
#endif
    , m_role(role)
{
}

RemoteLayerTreeHost::~RemoteLayerTreeHost()
{
    for (auto& delegate : m_animationDelegates.values())
        [delegate.get() invalidate];

    clearLayers();
}

WKAnimationDelegate *RemoteLayerTreeHost::ensureAnimationDelegateForSwift(WebCore::PlatformLayerIdentifier layerID)
{
    auto& delegate = m_animationDelegates.add(layerID, nullptr).iterator->value;
    if (!delegate)
        delegate = adoptNS([[WKAnimationDelegate alloc] initWithLayerID:layerID layerTreeHost:this]);
    return delegate.get();
}

RemoteLayerTreeDrawingAreaProxy& RemoteLayerTreeHost::drawingArea() const
{
    return *m_drawingArea;
}


#if ENABLE(GAZE_GLOW_FOR_INTERACTION_REGIONS)
RemoteScrollingCoordinatorProxyIOS* RemoteLayerTreeHost::scrollingCoordinatorProxyIOS(WebPageProxy& page)
{
    return dynamicDowncast<RemoteScrollingCoordinatorProxyIOS>(page.scrollingCoordinatorProxy());
}
#endif

void RemoteLayerTreeHost::logMissingRootLayer(std::optional<WebCore::PlatformLayerIdentifier> rootLayerID) const
{
    RELEASE_LOG(ViewState, "%p RemoteLayerTreeHost::updateLayerTree - failed to find root layer with ID %llu", this, rootLayerID ? rootLayerID->object().toUInt64() : 0);
}

void RemoteLayerTreeHost::logMissingLayer(WebCore::PlatformLayerIdentifier layerID) const
{
    // We have evidence that this can still happen, but don't know how (see r241899 for one already-fixed cause).
    RELEASE_LOG(ViewState, "%p RemoteLayerTreeHost::updateLayerTree - failed to find layer with ID %llu", this, layerID.object().toUInt64());
}

void RemoteLayerTreeHost::addHostedLayer(WebCore::ProcessIdentifier processIdentifier, WebCore::LayerHostingContextIdentifier contextHostedID, WebCore::PlatformLayerIdentifier layerID)
{
    m_hostedLayers.set(contextHostedID, layerID);
    m_hostedLayersInProcess.ensure(processIdentifier, [] {
        return HashSet<WebCore::PlatformLayerIdentifier>();
    }).iterator->value.add(layerID);
}

#if ENABLE(THREADED_ANIMATIONS)
void RemoteLayerTreeHost::updateTimelinesRegistration(WebCore::ProcessIdentifier processIdentifier, const RemoteLayerTreeTransaction& transaction)
{
    if (!transaction.timelinesUpdate().isEmpty())
        protect(*m_drawingArea)->updateTimelinesRegistration(processIdentifier, transaction.timelinesUpdate(), MonotonicTime::now());
}
#endif

void RemoteLayerTreeHost::asyncSetLayerContents(PlatformLayerIdentifier layerID, WebKit::RemoteLayerBackingStoreProperties&& properties)
{
    RefPtr node = nodeForID(layerID);
    if (!node)
        return;

    node->applyBackingStore(this, properties);
}

bool RemoteLayerTreeHost::startDisplayOnlyImage(RemoteSnapshotIdentifier image)
{
    return m_displayOnlyImages.add(image, nullptr).isNewEntry;
}

bool RemoteLayerTreeHost::completeDisplayOnlyImage(RemoteSnapshotIdentifier image, ImageBufferBackendHandle&& handle)
{
    auto iterator = m_displayOnlyImages.find(image);
    if (iterator == m_displayOnlyImages.end())
        return false;
    auto contents = RemoteLayerBackingStoreProperties::layerContentsBufferFromBackendHandle(WTF::move(handle), true);
    if (!contents.buffer)
        return false;
    iterator->value = WTF::move(contents.buffer);
    return true;
}

void RemoteLayerTreeHost::animationDidStart(std::optional<WebCore::PlatformLayerIdentifier> layerID, CAAnimation *animation, MonotonicTime startTime)
{
    if (layerID)
        remoteLayerTreeHostAnimationDidStart(this, *layerID, animation, startTime);
}

void RemoteLayerTreeHost::animationDidEnd(std::optional<WebCore::PlatformLayerIdentifier> layerID, CAAnimation *animation)
{
    if (layerID)
        remoteLayerTreeHostAnimationDidEnd(this, *layerID, animation);
}

RetainPtr<CALayer> RemoteLayerTreeHost::layerWithIDForTesting(WebCore::PlatformLayerIdentifier layerID) const
{
    return layerForID(layerID);
}

Vector<WebCore::PlatformLayerIdentifier> RemoteLayerTreeHost::layerIDsForTesting() const
{
    auto layerIDs = copyToVector(m_nodes.keys());
    std::ranges::sort(layerIDs, [](auto& a, auto& b) {
        return std::tuple { a.processIdentifier().toUInt64(), a.object().toUInt64() } < std::tuple { b.processIdentifier().toUInt64(), b.object().toUInt64() };
    });
    return layerIDs;
}

RetainPtr<CALayer> RemoteLayerTreeHost::layerForID(std::optional<WebCore::PlatformLayerIdentifier> layerID) const
{
    RefPtr node = nodeForID(layerID);
    if (!node)
        return nil;
    return node->layer();
}

bool RemoteLayerTreeHost::setSublayersFromChildren(CALayer *layer, const Vector<WebCore::PlatformLayerIdentifier>& children) const
{
    return WKRemoteLayerTreeBarrierSetSublayers(layer, createNSArray(children, [&](auto& child) -> CALayer * {
        // FIXME: Static analysis false positive. This context is NODELETE.
        SUPPRESS_UNRETAINED_LOCAL auto* childNode = m_nodes.get(child);
        ASSERT(childNode);
        if (!childNode)
            return nil;
#if PLATFORM(IOS_FAMILY)
        ASSERT(!childNode->uiView());
#endif
        return childNode->layer();
    }).get());
}

RetainPtr<CALayer> RemoteLayerTreeHost::rootLayer() const
{
    RefPtr rootNode = m_rootNode.get();
    return rootNode ? rootNode->layer() : nil;
}

void RemoteLayerTreeHost::createLayer(const IPC::Connection& connection, const RemoteLayerTreeTransaction::LayerCreationProperties& properties)
{
    ASSERT(!m_nodes.contains(*properties.layerID));

    auto node = makeNode(connection, properties);
    RetainPtr layer = node->layer();
    if ([layer respondsToSelector:@selector(setUsesWebKitBehavior:)]) {
        [layer setUsesWebKitBehavior:YES];
        if ([layer isKindOfClass:[CATransformLayer class]])
            [layer setSortsSublayers:YES];
        else
            [layer setSortsSublayers:NO];
    }

    if (auto* hostIdentifier = std::get_if<WebCore::LayerHostingContextIdentifier>(&properties.additionalData)) {
        m_hostingLayers.set(*hostIdentifier, *properties.layerID);
        if (RefPtr hostedNode = nodeForID(m_hostedLayers.getOptional(*hostIdentifier)))
            hostedNode->addToHostingNode(*node);
    }

    m_nodes.add(*properties.layerID, node.releaseNonNull());
}

#if !PLATFORM(IOS_FAMILY)
RefPtr<RemoteLayerTreeNode> RemoteLayerTreeHost::makeNode(const IPC::Connection& connection, const RemoteLayerTreeTransaction::LayerCreationProperties& properties)
{
    auto makeWithLayer = [&] (RetainPtr<CALayer>&& layer) {
        return RemoteLayerTreeNode::create(*properties.layerID, properties.hostIdentifier(), WTF::move(layer));
    };

    switch (properties.type) {
    case PlatformCALayer::LayerType::LayerTypeLayer:
    case PlatformCALayer::LayerType::LayerTypeWebLayer:
    case PlatformCALayer::LayerType::LayerTypeRootLayer:
    case PlatformCALayer::LayerType::LayerTypeSimpleLayer:
    case PlatformCALayer::LayerType::LayerTypeTiledBackingLayer:
    case PlatformCALayer::LayerType::LayerTypePageTiledBackingLayer:
    case PlatformCALayer::LayerType::LayerTypeTiledBackingTileLayer:
    case PlatformCALayer::LayerType::LayerTypeScrollContainerLayer:
#if ENABLE(MODEL_ELEMENT)
    case PlatformCALayer::LayerType::LayerTypeModelLayer:
#endif
#if HAVE(CORE_ANIMATION_SEPARATED_LAYERS)
    case PlatformCALayer::LayerType::LayerTypeSeparatedImageLayer:
#endif
    case PlatformCALayer::LayerType::LayerTypeHost:
    case PlatformCALayer::LayerType::LayerTypeContentsProvidedLayer: {
        auto layer = RemoteLayerTreeNode::createWithPlainLayer(*properties.layerID);
        // So that the scrolling thread's performance logging code can find all the tiles, mark this as being a tile.
        if (properties.type == PlatformCALayer::LayerType::LayerTypeTiledBackingTileLayer)
            [protect(layer->layer()) setValue:@YES forKey:@"isTile"];
        return layer;
    }

    case PlatformCALayer::LayerType::LayerTypeTransformLayer:
        return makeWithLayer(adoptNS([[CATransformLayer alloc] init]));

#if HAVE(AVKIT)
    case PlatformCALayer::LayerType::LayerTypeCustom:
    case PlatformCALayer::LayerType::LayerTypeAVPlayerLayer:
        if (m_role != Role::DebugIndicator && properties.videoElementData) {
            RefPtr page = drawingArea().page();
            if (RefPtr videoManager = page ? page->videoPresentationManager() : nullptr) {
                auto playerIdentifier = PlaybackSessionContextIdentifier { properties.videoElementData->playerIdentifier, WebProcessProxy::fromConnection(connection)->coreProcessIdentifier() };
                m_videoLayers.add(*properties.layerID, playerIdentifier);
                return makeWithLayer(videoManager->createLayerWithID(playerIdentifier, { properties.hostingContextID() }, properties.videoElementData->initialSize, properties.videoElementData->naturalSize, properties.hostingDeviceScaleFactor()));
            }
        }
        break;
#endif

    default:
        break;
    }
    return makeNode(*properties.layerID, properties.hostIdentifier(), properties.type, properties.hostingContextID(), properties.preservesFlip());
}
#endif

} // namespace WebKit

#if !PLATFORM(IOS_FAMILY)
@implementation CALayer (WKRemoteLayerTreeHost)

+ (CALayer *)_wk_makeBackdropLayer
{
    return [[CABackdropLayer alloc] init];
}

#if HAVE(CORE_MATERIAL)
+ (CALayer *)_wk_makeMaterialLayer
{
    return [PAL::allocMTMaterialLayerInstance() init];
}
#endif

@end
#endif

