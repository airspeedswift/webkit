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

#pragma once

#include "ImageBufferBackendHandle.h"
#include "PlaybackSessionContextIdentifier.h"
#include "RemoteLayerTreeNode.h"
#include "RemoteLayerTreeTransaction.h"
#include "RemoteSnapshotIdentifier.h"
#include <WebCore/PlatformCALayer.h>
#include <WebCore/ProcessIdentifier.h>
#include <wtf/CheckedRef.h>
#include <wtf/HashMap.h>
#include <wtf/RetainPtr.h>
#include <wtf/TZoneMalloc.h>

#if PLATFORM(IOS_FAMILY) && ENABLE(MODEL_PROCESS)
#include <WebCore/NodeIdentifier.h>
#endif

OBJC_CLASS CAAnimation;
OBJC_CLASS WKAnimationDelegate;
#if ENABLE(GAZE_GLOW_FOR_INTERACTION_REGIONS)
OBJC_CLASS UIScrollView;
OBJC_CLASS WKRemoteLayerTreeInteractionRegionState;
#endif

namespace IPC {
class Connection;
}

namespace WebKit {

class RemoteLayerTreeDrawingAreaProxy;
class RemoteScrollingCoordinatorProxyIOS;
class WebPageProxy;

// Swift spells the layer identifiers the host's members take through this name.
using OptionalPlatformLayerIdentifier = std::optional<WebCore::PlatformLayerIdentifier>;
using MarkableRemoteSnapshotIdentifier = Markable<RemoteSnapshotIdentifier>;
using RefPtrRemoteLayerTreeNode = RefPtr<RemoteLayerTreeNode>;
using PlatformLayerIdentifierVector = Vector<WebCore::PlatformLayerIdentifier>;
struct MainFrameData;

#if ENABLE(THREADED_ANIMATIONS)
class RemoteAnimationStack;
class RemoteAnimationTimeline;
#endif

class SWIFT_PRIVATE_FILEID("WebKit/RemoteLayerTreeHost.swift") __attribute__((swift_attr("~Sendable"))) RemoteLayerTreeHost : public CanMakeCheckedPtr<RemoteLayerTreeHost> {
    WTF_MAKE_TZONE_ALLOCATED(RemoteLayerTreeHost);
    WTF_OVERRIDE_DELETE_FOR_CHECKED_PTR(RemoteLayerTreeHost);
public:
    // Secondary hosts build another tree from the same transactions, without page-wide side effects.
    enum class Role : uint8_t { Primary, DebugIndicator };

    RemoteLayerTreeHost(RemoteLayerTreeDrawingAreaProxy&, Role);
    ~RemoteLayerTreeHost();

    Role role() const { return m_role; }
    bool isPrimary() const { return m_role == Role::Primary; }

    RemoteLayerTreeNode* nodeForID(std::optional<WebCore::PlatformLayerIdentifier> layerID) const { return layerID ? m_nodes.get(*layerID) : nullptr; }
    RefPtr<RemoteLayerTreeNode> rootNode() const { return m_rootNode.get(); }

    RetainPtr<CALayer> layerForID(std::optional<WebCore::PlatformLayerIdentifier>) const;
    RetainPtr<CALayer> rootLayer() const;

    NODELETE RemoteLayerTreeDrawingAreaProxy& drawingArea() const;

    // Returns true if the root layer changed. The main frame data is taken by value: Swift implements this, and a
    // const reference would let a C++ caller change it during the call.
    SWIFT_MAIN_ACTOR bool updateLayerTree(const IPC::Connection&, const RemoteLayerTreeTransaction&, std::optional<MainFrameData>, float indicatorScaleFactor  = 1);
    void asyncSetLayerContents(WebCore::PlatformLayerIdentifier, RemoteLayerBackingStoreProperties&&);

    // Held here rather than handed back to the process that asked for it, which must not see the
    // pixels. That process names it when it wants one of its layers to display it.
    bool startDisplayOnlyImage(RemoteSnapshotIdentifier);
    // Only completes an image still started, so that one released, or dropped along with its process,
    // stays dropped.
    bool completeDisplayOnlyImage(RemoteSnapshotIdentifier, ImageBufferBackendHandle&&);
    void releaseDisplayOnlyImage(RemoteSnapshotIdentifier);
    void removeDisplayOnlyImagesForProcess(WebCore::ProcessIdentifier);

    typedef HashMap<WebCore::PlatformLayerIdentifier, RetainPtr<WKAnimationDelegate>> LayerAnimationDelegateMap;
    LayerAnimationDelegateMap& animationDelegates() LIFETIME_BOUND { return m_animationDelegates; }
    // The layer's animation delegate, made the first time it is asked for. The host owns it until the layer goes.
    WKAnimationDelegate *ensureAnimationDelegateForSwift(WebCore::PlatformLayerIdentifier);

    void animationDidStart(std::optional<WebCore::PlatformLayerIdentifier>, CAAnimation *, MonotonicTime startTime);
    void animationDidEnd(std::optional<WebCore::PlatformLayerIdentifier>, CAAnimation *);

#if ENABLE(THREADED_ANIMATIONS)
    void animationsWereAddedToNode(RemoteLayerTreeNode&);
    void animationsWereRemovedFromNode(RemoteLayerTreeNode&);
    // By value: Swift can implement a const reference parameter only as unsafe.
    RefPtr<const RemoteAnimationTimeline> timeline(TimelineID) const;
    RefPtr<const RemoteAnimationStack> animationStackForNodeWithIDForTesting(WebCore::PlatformLayerIdentifier) const;
#endif

    NODELETE void detachFromDrawingArea();
    SWIFT_MAIN_ACTOR void clearLayers();

    // Detach the root layer; it will be reattached upon the next incoming commit.
    SWIFT_MAIN_ACTOR void detachRootLayer();

    RetainPtr<CALayer> layerWithIDForTesting(WebCore::PlatformLayerIdentifier) const;
    Vector<WebCore::PlatformLayerIdentifier> layerIDsForTesting() const;

    NODELETE bool replayDynamicContentScalingDisplayListsIntoBackingStore() const;
    bool threadedAnimationsEnabled() const;

    bool cssUnprefixedBackdropFilterEnabled() const;

    SWIFT_MAIN_ACTOR void remotePageProcessDidTerminate(WebCore::ProcessIdentifier);

#if ENABLE(GAZE_GLOW_FOR_INTERACTION_REGIONS)
    SWIFT_MAIN_ACTOR void updateOrDeferInteractionRegions(RemoteLayerTreeNode&);
    void updateDeferredInteractionRegions();
#endif

private:

    void createLayer(const IPC::Connection&, const RemoteLayerTreeTransaction::LayerCreationProperties&);
    // The transaction's list of creation properties does not import into Swift, so Swift names one by its index.
    void createLayerForSwift(const IPC::Connection& connection, const RemoteLayerTreeTransaction& transaction, size_t index) { createLayer(connection, transaction.createdLayers()[index]); }
    RefPtr<RemoteLayerTreeNode> makeNode(const IPC::Connection&, const RemoteLayerTreeTransaction::LayerCreationProperties&);
    RefPtrRemoteLayerTreeNode makeNode(WebCore::PlatformLayerIdentifier, std::optional<WebCore::LayerHostingContextIdentifier>, WebCore::PlatformCALayer::LayerType, uint32_t hostingContextID, bool preservesFlip);

    bool updateBannerLayers(OptionalPlatformLayerIdentifier scrolledContentsLayerID);

    // For Swift, which cannot read the created layers' list or the timelines update, nor assign a weak pointer or
    // add to a HashMap.
    void createLayers(const IPC::Connection&, const RemoteLayerTreeTransaction&);
    // Swift compares two nodes, or prints the host's address, only through an unsafe bit cast: a foreign reference is not
    // AnyObject, so neither === nor ObjectIdentifier takes one.
    bool replaceRootNode(RemoteLayerTreeNode* node)
    {
        if (m_rootNode.get() == node)
            return false;
        m_rootNode = node;
        return true;
    }
    // These log the host's address, which Swift reaches only through an unsafe bit cast.
    void logMissingRootLayer(std::optional<WebCore::PlatformLayerIdentifier>) const;
    void logMissingLayer(WebCore::PlatformLayerIdentifier) const;
    void addHostedLayer(WebCore::ProcessIdentifier, WebCore::LayerHostingContextIdentifier, WebCore::PlatformLayerIdentifier);
#if ENABLE(THREADED_ANIMATIONS)
    void updateTimelinesRegistration(WebCore::ProcessIdentifier, const RemoteLayerTreeTransaction&);
#endif

    SWIFT_MAIN_ACTOR void applyHierarchyUpdates(const RemoteLayerTreeTransaction&);
    // FIXME: Set the sublayers from Swift once a body that makes several C++ calls on a node it looked up no longer retains that node (rdar://191135319), and a [CALayer] reaches Core Animation as an NSArray without bridging into a new array.
    bool setSublayersFromChildren(CALayer *, const Vector<WebCore::PlatformLayerIdentifier>& children) const;
    SWIFT_MAIN_ACTOR void applyChangedLayerProperties(const RemoteLayerTreeTransaction&, WebCore::ProcessIdentifier sender, float indicatorScaleFactor);

    void applyDisplayOnlyImage(RemoteLayerTreeNode&, WebCore::ProcessIdentifier sender, MarkableRemoteSnapshotIdentifier);
    SWIFT_MAIN_ACTOR void layerWillBeRemoved(WebCore::ProcessIdentifier, WebCore::PlatformLayerIdentifier);
    // FIXME: Take the node in Swift once a member implementation no longer retains self and its parameters across its C++ calls (rdar://191135319).
    RefPtr<RemoteLayerTreeNode> takeNode(WebCore::PlatformLayerIdentifier layerID) { return m_nodes.take(layerID); }
    void platformLayerWillBeRemoved(WebCore::PlatformLayerIdentifier);
    void setHostedLayersInProcess(WebCore::ProcessIdentifier processIdentifier, HashSet<WebCore::PlatformLayerIdentifier> layerIDs) { m_hostedLayersInProcess.set(processIdentifier, WTF::move(layerIDs)); }

#if ENABLE(GAZE_GLOW_FOR_INTERACTION_REGIONS)
    SWIFT_MAIN_ACTOR void updateScrollViewsHidingInteractionRegions();
    SWIFT_MAIN_ACTOR void updateDeferredInteractionRegionsAfterCommit();
    // Swift cannot downcast a C++ reference type.
    static RemoteScrollingCoordinatorProxyIOS* scrollingCoordinatorProxyIOS(WebPageProxy&);
#endif

    WeakPtr<RemoteLayerTreeDrawingAreaProxy> m_drawingArea;
    ThreadSafeWeakPtr<RemoteLayerTreeNode> m_rootNode;
    HashMap<WebCore::PlatformLayerIdentifier, RefPtr<RemoteLayerTreeNode>> m_nodes;
    HashMap<WebCore::LayerHostingContextIdentifier, WebCore::PlatformLayerIdentifier> m_hostingLayers;
    HashMap<WebCore::LayerHostingContextIdentifier, WebCore::PlatformLayerIdentifier> m_hostedLayers;
    HashMap<WebCore::ProcessIdentifier, HashSet<WebCore::PlatformLayerIdentifier>> m_hostedLayersInProcess;
    HashMap<WebCore::PlatformLayerIdentifier, RetainPtr<WKAnimationDelegate>> m_animationDelegates;
    HashMap<RemoteSnapshotIdentifier, RetainPtr<id>> m_displayOnlyImages;
#if HAVE(AVKIT)
    HashMap<WebCore::PlatformLayerIdentifier, PlaybackSessionContextIdentifier> m_videoLayers;
#endif
#if PLATFORM(IOS_FAMILY) && ENABLE(MODEL_PROCESS)
    HashSet<WebCore::PlatformLayerIdentifier> m_modelLayers;
#endif
#if ENABLE(GAZE_GLOW_FOR_INTERACTION_REGIONS)
    HashSet<WebCore::PlatformLayerIdentifier> m_layersWithDeferredInteractionRegionUpdates;
    const RetainPtr<WKRemoteLayerTreeInteractionRegionState> m_interactionRegionState;
#endif
    const Role m_role;
} SWIFT_SHARED_REFERENCE(.incrementCheckedPtrCount, .decrementCheckedPtrCount) SWIFT_RETURNED_AS_UNRETAINED_BY_DEFAULT;

} // namespace WebKit

#if defined(__OBJC__) && !PLATFORM(IOS_FAMILY)
// For RemoteLayerTreeHost.swift's makeNode: the layer classes Swift cannot name. CABackdropLayer is QuartzCore SPI, and
// MTMaterialLayer is soft linked.
@interface CALayer (WKRemoteLayerTreeHost)
+ (CALayer *)_wk_makeBackdropLayer NS_RETURNS_RETAINED;
#if HAVE(CORE_MATERIAL)
+ (CALayer *)_wk_makeMaterialLayer NS_RETURNS_RETAINED;
#endif
@end
#endif
