// Copyright (C) 2012-2023 Apple Inc. All rights reserved.
// Copyright (C) 2026 Apple Inc. All rights reserved.
//
// Redistribution and use in source and binary forms, with or without
// modification, are permitted provided that the following conditions
// are met:
// 1. Redistributions of source code must retain the above copyright
//    notice, this list of conditions and the following disclaimer.
// 2. Redistributions in binary form must reproduce the above copyright
//    notice, this list of conditions and the following disclaimer in the
//    documentation and/or other materials provided with the distribution.
//
// THIS SOFTWARE IS PROVIDED BY APPLE INC. AND ITS CONTRIBUTORS ``AS IS''
// AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO,
// THE IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR
// PURPOSE ARE DISCLAIMED. IN NO EVENT SHALL APPLE INC. OR ITS CONTRIBUTORS
// BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR
// CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF
// SUBSTITUTE GOODS OR SERVICES; LOSS OF USE, DATA, OR PROFITS; OR BUSINESS
// INTERRUPTION) HOWEVER CAUSED AND ON ANY THEORY OF LIABILITY, WHETHER IN
// CONTRACT, STRICT LIABILITY, OR TORT (INCLUDING NEGLIGENCE OR OTHERWISE)
// ARISING IN ANY WAY OUT OF THE USE OF THIS SOFTWARE, EVEN IF ADVISED OF
// THE POSSIBILITY OF SUCH DAMAGE.

import QuartzCore
import WebKit_Internal

// MARK: Preferences

extension WebKit.RemoteLayerTreeHost {
    @cxx
    @implementation
    func replayDynamicContentScalingDisplayListsIntoBackingStore() -> Bool {
        #if ENABLE_RE_DYNAMIC_CONTENT_SCALING
        guard let page = drawingArea().page() else {
            return false
        }
        return page.preferences().replayCGDisplayListsIntoBackingStore()
        #else
        return false
        #endif
    }

    @cxx
    @implementation
    func threadedAnimationsEnabled() -> Bool {
        guard let page = drawingArea().page() else {
            return false
        }
        let preferences = page.preferences()
        return preferences.threadedScrollDrivenAnimationsEnabled() || preferences.threadedTimeBasedAnimationsEnabled()
    }

    @cxx
    @implementation
    func cssUnprefixedBackdropFilterEnabled() -> Bool {
        guard let page = drawingArea().page() else {
            return false
        }
        return page.preferences().cssUnprefixedBackdropFilterEnabled()
    }
}

// MARK: Banner layers

#if WTF_PLATFORM_MAC
extension WebKit.RemoteLayerTreeHost {
    private static func updateBannerLayer(_ bannerLayer: CALayer?, in scrolledContentsLayer: CALayer) -> Bool {
        guard let bannerLayer, bannerLayer.superlayer !== scrolledContentsLayer else {
            return false
        }
        scrolledContentsLayer.addSublayer(bannerLayer)
        return true
    }

    @cxx
    @implementation
    func updateBannerLayers(_ scrolledContentsLayerID: WebKit.OptionalPlatformLayerIdentifier) -> Bool {
        guard let scrolledContentsLayer = layerForID(scrolledContentsLayerID).get() else {
            return false
        }

        let drawingArea = drawingArea()
        let headerBannerLayerChanged = Self.updateBannerLayer(drawingArea.headerBannerLayer().get(), in: scrolledContentsLayer)
        let footerBannerLayerChanged = Self.updateBannerLayer(drawingArea.footerBannerLayer().get(), in: scrolledContentsLayer)
        return headerBannerLayerChanged || footerBannerLayerChanged
    }
}
#endif

// MARK: Updating the layer tree

extension WebKit.RemoteLayerTreeHost {
    @cxx
    @implementation
    func createLayers(_ connection: borrowing IPC.Connection, _ transaction: borrowing WebKit.RemoteLayerTreeTransaction) {
        for index in 0..<transaction.createdLayerCountForSwift() {
            createLayerForSwift(connection, transaction, index)
        }
    }

    @cxx
    @implementation
    @MainActor
    func updateLayerTree(
        _ connection: borrowing IPC.Connection,
        _ transaction: borrowing WebKit.RemoteLayerTreeTransaction,
        _ mainFrameData: WebKit.OptionalMainFrameData,
        _ indicatorScaleFactor: Float
    ) -> Bool {
        guard m_drawingArea.get() != nil else {
            return false
        }

        guard let sender = WebKit.AuxiliaryProcessProxy.fromConnection(connection) else {
            assertionFailure("A layer tree commit from a connection with no process")
            return false
        }
        let processIdentifier = sender.coreProcessIdentifier()

        createLayers(connection, transaction)

        var rootLayerChanged = false
        let rootNode = nodeForID(transaction.rootLayerID())

        if rootNode == nil {
            logMissingRootLayer(transaction.rootLayerID())
        }

        if mainFrameData.hasValue, replaceRootNode(rootNode) {
            rootLayerChanged = true
        }

        applyHierarchyUpdates(transaction)

        if let contextHostedID = transaction.remoteContextHostedIdentifier().asOptional().value, let rootNode {
            // The hosting context identifier is reused across a cross-process navigation, so the outgoing process's
            // root layer is still parented here. Detach it before hosting the incoming one, or it stays visible until
            // that process exits.
            if let previousLayerID = m_hostedLayers.getOptional(contextHostedID).value,
                !previousLayerID.isEqual(rootNode.layerID())
            {
                nodeForID(.init(previousLayerID))?.removeFromHostingNode()
            }
            addHostedLayer(processIdentifier, contextHostedID, rootNode.layerID())
            rootNode.setRemoteContextHostedIdentifier(contextHostedID)
            if let remoteRootNode = nodeForID(m_hostingLayers.getOptional(contextHostedID)) {
                rootNode.addToHostingNode(remoteRootNode)
            }
        }

        #if ENABLE_THREADED_ANIMATIONS
        // FIXME: with site isolation, a single process can send multiple transactions.
        // https://bugs.webkit.org/show_bug.cgi?id=301261
        if isPrimary() && threadedAnimationsEnabled() {
            updateTimelinesRegistration(processIdentifier, transaction)
        }
        #endif

        #if ENABLE_GAZE_GLOW_FOR_INTERACTION_REGIONS
        updateScrollViewsHidingInteractionRegions()
        #endif

        applyChangedLayerProperties(transaction, processIdentifier, indicatorScaleFactor)

        for index in 0..<transaction.destroyedLayerCountForSwift() {
            layerWillBeRemoved(processIdentifier, transaction.destroyedLayerIDForSwift(index))
        }

        // Drop the contents of any layers which were unparented; the Web process will re-send the backing store in the
        // commit that reparents them.
        for index in 0..<transaction.newlyUnreachableLayerCountForSwift() {
            let node = nodeForID(.init(transaction.newlyUnreachableLayerIDForSwift(index)))
            assert(node != nil, "No node for a layer whose backing store became unreachable")
            if let node {
                node.layer()?.contents = nil
                node.setAsyncContentsIdentifier(.init())
            }
        }

        #if ENABLE_GAZE_GLOW_FOR_INTERACTION_REGIONS
        updateDeferredInteractionRegionsAfterCommit()
        #endif

        #if WTF_PLATFORM_MAC
        let scrolledContentsLayerID = mainFrameData.value.map { $0.scrolledContentsLayerID.asOptional() } ?? .init()
        if isPrimary() && updateBannerLayers(scrolledContentsLayerID) {
            rootLayerChanged = true
        }
        #endif

        return rootLayerChanged
    }
}

#if WTF_PLATFORM_IOS_FAMILY
extension UIView {
    /// Sets the subviews to `newSubviews` in order, and removes the WKContentControlled subviews after them.
    ///
    /// It keeps the others. Returns false if UIKit raised an Objective-C exception. A view that owns its hierarchy overrides it.
    @objc(_web_setSubviews:)
    func webSetSubviews(_ newSubviews: [UIView]) -> Bool {
        let oldSubviewCount = subviews.count

        // This does not handle interleaved UIView and CALayer children of a UIView, so there must be no
        // CALayer children that are not backed by a UIView.
        assert(oldSubviewCount == (layer.sublayers?.count ?? 0))

        var index = 0
        while index < newSubviews.count {
            let newSubview = newSubviews[index]
            if index >= oldSubviewCount || subviews[index] !== newSubview {
                // New or moved subview.
                guard WKRemoteLayerTreeBarrierInsertSubview(self, newSubview, index) else {
                    return false
                }
            }
            index += 1
        }

        // Remove views at the end.
        let viewsToRemove = subviews.dropFirst(index).filter { $0 is any WKContentControlled }
        for view in viewsToRemove {
            guard WKRemoteLayerTreeBarrierRemoveFromSuperview(view) else {
                return false
            }
        }
        return true
    }
}
#endif

// MARK: Applying changed layers

extension WebKit.RemoteLayerTreeHost {
    private func changedLayerNode(
        _ layerID: WebCore.PlatformLayerIdentifier
    ) -> WebKit.RemoteLayerTreeNode? {
        guard let node = nodeForID(.init(layerID)) else {
            assertionFailure("No node for a changed layer")
            logMissingLayer(layerID)
            return nil
        }
        return node
    }

    @cxx
    @implementation
    @MainActor
    func applyHierarchyUpdates(_ transaction: borrowing WebKit.RemoteLayerTreeTransaction) {
        for index in 0..<transaction.changedLayerCountForSwift() {
            let changedLayer = WebKit.RemoteLayerTreeTransaction.ChangedLayerIndex(value: index)
            guard let node = changedLayerNode(transaction.changedLayerIDForSwift(changedLayer)) else {
                continue
            }
            applyHierarchyUpdates(node, transaction[changedLayer])
        }
    }

    /// Sets a changed layer's children: as subviews where the tree has views for them, and as sublayers otherwise.
    ///
    /// An Objective-C exception from UIKit or Core Animation skips the rest of this layer's update.
    @MainActor
    private func applyHierarchyUpdates(_ node: WebKit.RemoteLayerTreeNode, _ properties: borrowing WebKit.LayerProperties) {
        guard properties.changedProperties.contains(.ChildrenChanged) else {
            return
        }

        #if WTF_PLATFORM_IOS_FAMILY
        if applySubviews(node, properties) {
            return
        }
        #endif

        applySublayers(node, properties)
    }

    #if WTF_PLATFORM_IOS_FAMILY
    /// Returns false, having changed nothing, if the node's children are layers rather than views.
    @MainActor
    private func applySubviews(_ node: WebKit.RemoteLayerTreeNode, _ properties: borrowing WebKit.LayerProperties) -> Bool {
        let childCount = properties.children.size()
        let uiView = node.uiView()
        let hasViewChildren =
            if let uiView, !uiView.subviews.isEmpty {
                true
            } else if childCount > 0 {
                nodeForID(.init(properties.children[0]))?.uiView() != nil
            } else {
                false
            }
        guard hasViewChildren else {
            return false
        }
        assert(uiView != nil)

        var view = uiView
        #if HAVE_MATERIAL_HOSTING
        if let materialHostingView = view as? WKMaterialHostingView {
            view = materialHostingView.contentView
        }
        #endif

        var subviews: [UIView] = []
        subviews.reserveCapacity(childCount)
        for index in 0..<childCount {
            let childView = nodeForID(.init(properties.children[index]))?.uiView()
            assert(childView != nil)
            if let childView {
                subviews.append(childView)
            }
        }
        if let view {
            guard view.webSetSubviews(subviews) else {
                return true
            }
        }

        #if ENABLE_GAZE_GLOW_FOR_INTERACTION_REGIONS
        node.updateInteractionRegionAfterHierarchyChange()
        #endif
        #if ENABLE_OVERLAY_REGIONS_REMOTE_EFFECT
        node.updateOverlayRegionAfterHierarchyChange()
        #endif
        return true
    }
    #endif

    @MainActor
    private func applySublayers(_ node: WebKit.RemoteLayerTreeNode, _ properties: borrowing WebKit.LayerProperties) {
        var layer = node.layer()
        #if HAVE_MATERIAL_HOSTING
        if let hostingLayer = layer, let contentLayer = WKMaterialHostingSupport.contentLayer(forMaterialHostingLayer: hostingLayer) {
            layer = contentLayer
        }
        #endif

        if let layer {
            guard setSublayersFromChildren(layer, properties.children) else {
                return
            }
        }

        #if ENABLE_OVERLAY_REGIONS_REMOTE_EFFECT
        node.updateOverlayRegionAfterHierarchyChange()
        #endif
    }

    @cxx
    @implementation
    @MainActor
    func applyChangedLayerProperties(
        _ transaction: borrowing WebKit.RemoteLayerTreeTransaction,
        _ sender: WebCore.ProcessIdentifier,
        _ indicatorScaleFactor: Float
    ) {
        var clonesToUpdate: [LayerAndClone] = []

        for index in 0..<transaction.changedLayerCountForSwift() {
            let changedLayer = WebKit.RemoteLayerTreeTransaction.ChangedLayerIndex(value: index)
            let layerID = transaction.changedLayerIDForSwift(changedLayer)
            guard let node = changedLayerNode(layerID) else {
                continue
            }
            if let clone = applyChangedLayer(node, transaction[changedLayer], sender, indicatorScaleFactor) {
                clonesToUpdate.append(LayerAndClone(layerID: layerID, cloneLayerID: clone))
            }
        }

        for layerAndClone in clonesToUpdate {
            nodeForID(.init(layerAndClone.layerID))?.layer()?.contents = nodeForID(.init(layerAndClone.cloneLayerID))?.layer()?.contents
        }
    }

    private struct LayerAndClone {
        let layerID: WebCore.PlatformLayerIdentifier
        let cloneLayerID: WebCore.PlatformLayerIdentifier
    }

    /// Returns the layer whose contents this layer clones, if that changed.
    @MainActor
    private func applyChangedLayer(
        _ node: WebKit.RemoteLayerTreeNode,
        _ properties: borrowing WebKit.LayerProperties,
        _ sender: WebCore.ProcessIdentifier,
        _ indicatorScaleFactor: Float
    ) -> WebCore.PlatformLayerIdentifier? {
        let cloneLayerID = properties.changedProperties.contains(.ClonedContentsChanged) ? properties.clonedLayerID.asOptional().value : nil
        let layer = node.layer()

        applyProperties(node, layer, properties)

        if properties.changedProperties.contains(.DisplayOnlyImageChanged) {
            applyDisplayOnlyImage(node, sender, properties.displayOnlyImage)
        }

        if m_role == .DebugIndicator, let layer {
            if properties.changedProperties.contains(.BorderWidthChanged) {
                layer.borderWidth = CGFloat(properties.borderWidth / indicatorScaleFactor)
            }
            layer.masksToBounds = false
        }

        return cloneLayerID
    }

    @MainActor
    private func applyProperties(_ node: WebKit.RemoteLayerTreeNode, _ layer: CALayer?, _ properties: borrowing WebKit.LayerProperties) {
        guard applyRemoteLayerTreePropertiesBeforeMask(node, layer, self, properties) else {
            return
        }
        guard updateMask(layer, properties) else {
            return
        }
        applyPropertiesAfterMask(node, properties)
    }

    @MainActor
    private func applyPropertiesAfterMask(_ node: WebKit.RemoteLayerTreeNode, _ properties: borrowing WebKit.LayerProperties) {
        #if ENABLE_GAZE_GLOW_FOR_INTERACTION_REGIONS || HAVE_CORE_ANIMATION_SEPARATED_LAYERS || ENABLE_OVERLAY_REGIONS_REMOTE_EFFECT
        if properties.changedProperties.contains(.VisibleRectChanged) {
            node.setVisibleRect(properties.visibleRect)
        }
        #endif

        #if ENABLE_GAZE_GLOW_FOR_INTERACTION_REGIONS
        if properties.changedProperties.contains(.EventRegionChanged) || properties.changedProperties.contains(.VisibleRectChanged) {
            updateOrDeferInteractionRegions(node)
        }
        #endif

        #if HAVE_CORE_ANIMATION_SEPARATED_LAYERS
        guard WebKit.RemoteLayerTreePropertyApplier.applySeparatedPropertiesToNode(node, properties) else {
            return
        }
        #endif

        #if ENABLE_OVERLAY_REGIONS_REMOTE_EFFECT
        if properties.changedProperties.contains(.VisibleRectChanged) {
            node.visibleRectChangedForOverlayRegions()
        }
        #endif

        #if ENABLE_SCROLLING_THREAD
        if properties.changedProperties.contains(.ScrollingNodeIDChanged) {
            node.setScrollingNodeID(properties.scrollingNodeID.asOptional())
        }
        #endif

        #if WTF_PLATFORM_IOS_FAMILY
        if let view = node.uiView() {
            _ = WebKit.RemoteLayerTreePropertyApplier.applyPropertiesToUIView(view, properties)
        }
        #endif
    }

    /// Returns false if Core Animation threw on the mask (the web process chooses the mask layer), and the rest of the
    /// layer's properties are skipped.
    private func updateMask(_ maskOwnerLayer: CALayer?, _ properties: borrowing WebKit.LayerProperties) -> Bool {
        guard properties.changedProperties.contains(.MaskLayerChanged) else {
            return true
        }

        guard let maskLayerID = properties.maskLayerID.asOptional().value else {
            maskOwnerLayer?.mask = nil
            return true
        }

        guard let maskNode = nodeForID(.init(maskLayerID)) else {
            assertionFailure("No node for a mask layer")
            return true
        }

        let maskLayer = maskNode.layer()
        maskLayer?.removeFromSuperlayer()

        guard let maskOwnerLayer else {
            return true
        }
        return WKRemoteLayerTreeBarrierSetMask(maskOwnerLayer, maskLayer)
    }
}

// MARK: Animations

extension WebKit.RemoteLayerTreeHost {
    #if ENABLE_THREADED_ANIMATIONS
    // These call the scrolling coordinator themselves, once per layer whose animations change: a call through the
    // drawing area's forwarder would retain the node a second time.
    @cxx
    @implementation
    func animationsWereAddedToNode(_ node: WebKit.RemoteLayerTreeNode) {
        guard isPrimary(), let page = drawingArea().page(), let scrollingCoordinatorProxy = page.scrollingCoordinatorProxy() else {
            return
        }
        scrollingCoordinatorProxy.animationsWereAddedToNode(node)
    }

    @cxx
    @implementation
    func animationsWereRemovedFromNode(_ node: WebKit.RemoteLayerTreeNode) {
        guard isPrimary(), let page = drawingArea().page(), let scrollingCoordinatorProxy = page.scrollingCoordinatorProxy() else {
            return
        }
        scrollingCoordinatorProxy.animationsWereRemovedFromNode(node)
    }
    #endif
}

// MARK: Animation delegate callbacks

extension WebKit.RemoteLayerTreeHost {
    /// The key under which `layer` holds `animation`, if it still holds it.
    fileprivate static func key(of animation: CAAnimation, in layer: CALayer) -> String? {
        layer.animationKeys()?.first { layer.animation(forKey: $0) === animation }
    }

    /// The layer and key the web process knows `animation` by, if this host reports animations and still has both.
    fileprivate func key(of animation: CAAnimation, on layerID: WebCore.PlatformLayerIdentifier) -> WTF.String? {
        guard m_drawingArea.get() != nil, isPrimary(), let layer = layerForID(.init(layerID)).get(),
            let key = Self.key(of: animation, in: layer), !key.isEmpty
        else {
            return nil
        }
        return WTF.String(key)
    }
}

// The host's animation delegate callbacks take a CAAnimation, which a C++ member implemented in Swift cannot. The
// C++ members take the layer identifier unwrapped: Swift does not expose a std::optional parameter to C++.
@_expose(Cxx)
func remoteLayerTreeHostAnimationDidStart(
    _ host: WebKit.RemoteLayerTreeHost,
    _ layerID: consuming WebCore.PlatformLayerIdentifier,
    _ animation: CAAnimation,
    _ startTime: WTF.MonotonicTime
) {
    guard let key = host.key(of: animation, on: layerID) else {
        return
    }
    host.drawingArea().acceleratedAnimationDidStart(layerID, key, startTime)
}

@_expose(Cxx)
func remoteLayerTreeHostAnimationDidEnd(
    _ host: WebKit.RemoteLayerTreeHost,
    _ layerID: consuming WebCore.PlatformLayerIdentifier,
    _ animation: CAAnimation
) {
    guard let key = host.key(of: animation, on: layerID) else {
        return
    }
    host.drawingArea().acceleratedAnimationDidEnd(layerID, key)
}

// MARK: Detaching

extension WebKit.RemoteLayerTreeHost {
    @cxx
    @implementation
    func detachFromDrawingArea() {
        m_drawingArea = .init()
    }

    @cxx
    @implementation
    @MainActor
    func detachRootLayer() {
        let rootNode = m_rootNode.get()
        m_rootNode = .init()
        rootNode.get()?.detachFromParent()
    }
}

// MARK: Clearing layers

extension WebKit.RemoteLayerTreeHost {
    @cxx
    @implementation
    @MainActor
    func clearLayers() {
        // Iterates a copy: iterating the container in place needs an unsafe for-in.
        let nodes = m_nodes
        for entry in nodes {
            _ = m_animationDelegates.remove(entry.key)
            entry.value.get()?.detachFromParent()
        }

        m_nodes.clear()
        m_rootNode = .init()
        #if ENABLE_GAZE_GLOW_FOR_INTERACTION_REGIONS
        m_layersWithDeferredInteractionRegionUpdates.clear()
        m_interactionRegionState.get()?.glowLayerPool.removeAll()
        #endif
    }

    @cxx
    @implementation
    @MainActor
    func remotePageProcessDidTerminate(_ processIdentifier: WebCore.ProcessIdentifier) {
        let layerIDs = m_hostedLayersInProcess.take(processIdentifier)
        for layerID in layerIDs {
            layerWillBeRemoved(processIdentifier, layerID)
        }

        #if ENABLE_THREADED_ANIMATIONS
        let nodes = m_nodes
        for entry in nodes where entry.key.processIdentifier().toUInt64() == processIdentifier.toUInt64() {
            entry.value.get()?.clearAcceleratedEffectsAndBaseValues(self)
        }
        #endif
    }
}

// MARK: Removing layers

extension WebKit.RemoteLayerTreeHost {
    @cxx
    @implementation
    @MainActor
    func layerWillBeRemoved(_ processIdentifier: WebCore.ProcessIdentifier, _ layerID: WebCore.PlatformLayerIdentifier) {
        if !m_animationDelegates.isEmpty() {
            m_animationDelegates.take(layerID).get()?.invalidate()
        }

        if let node = takeNode(layerID).get() {
            #if ENABLE_THREADED_ANIMATIONS && WTF_PLATFORM_IOS_FAMILY
            // The iOS scrolling coordinator also pauses its display refresh callbacks here, animations or none.
            animationsWereRemovedFromNode(node)
            #elseif ENABLE_THREADED_ANIMATIONS
            if node.hadAnimationsAdded() {
                animationsWereRemovedFromNode(node)
            }
            #endif
            // A hosting context identifier outlives the layers on both of its sides, so its entry may already have
            // been reassigned to a layer that is still in use. Only clear an entry that still refers to the layer
            // going away.
            if let hostingIdentifier = node.remoteContextHostingIdentifier().asOptional().value,
                m_hostingLayers.getOptional(hostingIdentifier).value?.isEqual(layerID) == true
            {
                _ = m_hostingLayers.remove(hostingIdentifier)
            }
            if let hostedIdentifier = node.remoteContextHostedIdentifier().asOptional().value {
                // The hosting node retains this layer, so dropping the node does not stop it being drawn.
                node.removeFromHostingNode()

                if m_hostedLayers.getOptional(hostedIdentifier).value?.isEqual(layerID) == true {
                    _ = m_hostedLayers.remove(hostedIdentifier)
                }

                if m_hostedLayersInProcess.contains(processIdentifier) {
                    var layerIDs = m_hostedLayersInProcess.take(processIdentifier)
                    _ = layerIDs.remove(layerID)
                    if !layerIDs.isEmpty() {
                        setHostedLayersInProcess(processIdentifier, layerIDs)
                    }
                }
            }
        }

        platformLayerWillBeRemoved(layerID)

        #if ENABLE_GAZE_GLOW_FOR_INTERACTION_REGIONS
        _ = m_layersWithDeferredInteractionRegionUpdates.remove(layerID)
        #endif
    }

    @cxx
    @implementation
    func platformLayerWillBeRemoved(_ layerID: WebCore.PlatformLayerIdentifier) {
        #if HAVE_AVKIT
        if let videoLayerID = m_videoLayers.getOptional(layerID).value {
            drawingArea().page()?.videoPresentationManager()?.willRemoveLayerForID(videoLayerID)
            _ = m_videoLayers.remove(layerID)
        }
        #endif

        #if WTF_PLATFORM_IOS_FAMILY && ENABLE_MODEL_PROCESS
        if m_modelLayers.contains(layerID) {
            if let page = drawingArea().page(), let portalPresentationManager = page.portalPresentationManagerProxy().get() {
                portalPresentationManager.invalidateModel(layerID)
            }
            _ = m_modelLayers.remove(layerID)
        }
        #endif
    }
}

// MARK: Display-only images

extension WebKit.RemoteLayerTreeHost {
    @cxx
    @implementation
    func releaseDisplayOnlyImage(_ image: WebKit.RemoteSnapshotIdentifier) {
        _ = m_displayOnlyImages.remove(image)
    }

    @cxx
    @implementation
    func removeDisplayOnlyImagesForProcess(_ processIdentifier: WebCore.ProcessIdentifier) {
        // Only the minting process can release or display one, so nothing else would drop them.
        // Iterates a copy: the loop removes from the container.
        let displayOnlyImages = m_displayOnlyImages
        for entry in displayOnlyImages where entry.key.processIdentifier().toUInt64() == processIdentifier.toUInt64() {
            _ = m_displayOnlyImages.remove(entry.key)
        }
    }

    @cxx
    @implementation
    func applyDisplayOnlyImage(
        _ node: WebKit.RemoteLayerTreeNode,
        _ sender: WebCore.ProcessIdentifier,
        _ image: WebKit.MarkableRemoteSnapshotIdentifier
    ) {
        // Only the process that minted an image may display it, and only on its own layers. Both identifiers are
        // chosen by the sender, so both are checked against it.
        var contents: Any?
        if let image = image.asOptional().value, image.processIdentifier().toUInt64() == sender.toUInt64(),
            node.layerID().processIdentifier().toUInt64() == sender.toUInt64()
        {
            contents = m_displayOnlyImages.get(image)
        }

        let layer = node.layer()
        if let contents {
            layer?.contents = contents
        } else {
            layer?._web_clearContents()
        }
    }
}

// MARK: Interaction regions

#if ENABLE_GAZE_GLOW_FOR_INTERACTION_REGIONS
@objc
@implementation
extension WKRemoteLayerTreeInteractionRegionState {
    @nonobjc
    final var mainScrollViewHidesInteractionRegions = false
    @nonobjc
    final var scrollViewsHidingInteractionRegions: [UIScrollView] = []
    @nonobjc
    final var glowLayerPool: [CALayer] = []
}

private let interactionRegionGlowLayerPoolCapacity = 128

extension WebKit.RemoteLayerTreeHost {
    @cxx
    @implementation
    @MainActor
    func updateScrollViewsHidingInteractionRegions() {
        guard let state = m_interactionRegionState.get() else {
            return
        }
        state.mainScrollViewHidesInteractionRegions = false
        state.scrollViewsHidingInteractionRegions = []

        guard isPrimary(), let page = drawingArea().page() else {
            return
        }

        if page.cocoaView().get()?.scrollView._wk_isHidingInteractionRegions == true {
            state.mainScrollViewHidesInteractionRegions = true
            return
        }

        if let scrollingCoordinator = Self.scrollingCoordinatorProxyIOS(page) {
            state.scrollViewsHidingInteractionRegions = scrollingCoordinator.scrollViewsHidingInteractionRegions()
        }
    }

    @MainActor
    private func shouldDeferInteractionRegionUpdate(_ node: WebKit.RemoteLayerTreeNode) -> Bool {
        guard let state = m_interactionRegionState.get() else {
            return false
        }
        if state.mainScrollViewHidesInteractionRegions {
            return true
        }

        guard let view = node.uiView() else {
            return false
        }
        return state.scrollViewsHidingInteractionRegions.contains { scrollView in
            view === scrollView || scrollView._wk_isAncestor(of: view)
        }
    }

    @cxx
    @implementation
    @MainActor
    func updateDeferredInteractionRegionsAfterCommit() {
        guard let state = m_interactionRegionState.get() else {
            return
        }
        if !state.mainScrollViewHidesInteractionRegions && state.scrollViewsHidingInteractionRegions.isEmpty {
            updateDeferredInteractionRegions()
        }
        state.mainScrollViewHidesInteractionRegions = false
        state.scrollViewsHidingInteractionRegions = []
    }

    func takeInteractionRegionGlowLayer() -> CALayer? {
        m_interactionRegionState.get()?.glowLayerPool.popLast()
    }

    func reclaimInteractionRegionGlowLayer(_ layer: CALayer) {
        guard let state = m_interactionRegionState.get(),
            state.glowLayerPool.count < interactionRegionGlowLayerPoolCapacity
        else {
            return
        }
        state.glowLayerPool.append(layer)
    }

    @cxx
    @implementation
    func updateDeferredInteractionRegions() {
        let layerIDs = m_layersWithDeferredInteractionRegionUpdates
        m_layersWithDeferredInteractionRegionUpdates.clear()
        for layerID in layerIDs {
            if let node = nodeForID(.init(layerID)) {
                WebKit.updateLayersForInteractionRegions(node, self)
            }
        }
    }

    @cxx
    @implementation
    @MainActor
    func updateOrDeferInteractionRegions(_ node: WebKit.RemoteLayerTreeNode) {
        if shouldDeferInteractionRegionUpdate(node) {
            m_layersWithDeferredInteractionRegionUpdates.addVoid(node.layerID())
            return
        }

        WebKit.updateLayersForInteractionRegions(node, self)
    }
}
#endif

// MARK: Making nodes

#if !WTF_PLATFORM_IOS_FAMILY
extension WebKit.RemoteLayerTreeHost {
    // The C++ makeNode makes the plain and transform layers, the commonest, and the video layers, whose managers Swift cannot
    // reach, and hands every other layer type here.
    @cxx
    @implementation
    @MainActor
    func makeNode(
        _ layerID: WebCore.PlatformLayerIdentifier,
        _ hostIdentifier: WebCore.OptionalLayerHostingContextIdentifier,
        _ type: WebCore.PlatformCALayer.LayerType,
        _ hostingContextID: UInt32,
        _ preservesFlip: Bool
    ) -> WebKit.RefPtrRemoteLayerTreeNode {
        func makeWithLayer(_ layer: CALayer) -> WebKit.RefPtrRemoteLayerTreeNode {
            WebKit.RefPtrRemoteLayerTreeNode(WebKit.RemoteLayerTreeNode.createWithLayer(layerID, .init(hostIdentifier), layer).get())
        }

        switch type {
        case .LayerTypeCustom, .LayerTypeAVPlayerLayer:
            if role() == .DebugIndicator {
                return WebKit.RefPtrRemoteLayerTreeNode(WebKit.RemoteLayerTreeNode.createWithPlainLayer(layerID).get())
            }
            return makeWithLayer(CALayer._web_renderLayer(withContextID: hostingContextID, shouldPreserveFlip: preservesFlip))
        case .LayerTypeShapeLayer:
            return makeWithLayer(CAShapeLayer())
        case .LayerTypeBackdropLayer:
            return makeWithLayer(CALayer._wk_makeBackdrop())
        #if HAVE_CORE_MATERIAL
        case .LayerTypeMaterialLayer:
            return makeWithLayer(CALayer._wk_makeMaterial())
        #endif
        #if HAVE_MATERIAL_HOSTING
        case .LayerTypeMaterialHostingLayer:
            if !WKMaterialHostingSupport.isMaterialHostingAvailable() {
                return makeWithLayer(CALayer())
            }
            return makeWithLayer(WKMaterialHostingSupport.hostingLayer())
        #endif
        default:
            assertionFailure("the C++ makeNode makes this layer type")
            return WebKit.RefPtrRemoteLayerTreeNode()
        }
    }
}
#else
extension WebKit.RemoteLayerTreeHost {
    // The C++ makeNode makes the video, model, remote and separated image views, whose classes and managers Swift cannot name or
    // reach, and hands every other layer type here. Each layer is the layer of a view.
    @cxx
    @implementation
    @MainActor
    func makeNode(
        _ layerID: WebCore.PlatformLayerIdentifier,
        _ hostIdentifier: WebCore.OptionalLayerHostingContextIdentifier,
        _ type: WebCore.PlatformCALayer.LayerType,
        _ hostingContextID: UInt32,
        _ preservesFlip: Bool
    ) -> WebKit.RefPtrRemoteLayerTreeNode {
        func makeWithView(_ view: UIView) -> WebKit.RefPtrRemoteLayerTreeNode {
            WebKit.RefPtrRemoteLayerTreeNode(WebKit.RemoteLayerTreeNode.createWithView(layerID, .init(hostIdentifier), view).get())
        }

        switch type {
        case .LayerTypeLayer, .LayerTypeWebLayer, .LayerTypeRootLayer, .LayerTypeSimpleLayer, .LayerTypeTiledBackingLayer,
            .LayerTypePageTiledBackingLayer, .LayerTypeContentsProvidedLayer, .LayerTypeHost:
            return makeWithView(WKCompositingView())
        case .LayerTypeTiledBackingTileLayer:
            return WebKit.RefPtrRemoteLayerTreeNode(WebKit.RemoteLayerTreeNode.createWithPlainLayer(layerID).get())
        case .LayerTypeBackdropLayer:
            return makeWithView(WKBackdropView())
        case .LayerTypeTransformLayer:
            return makeWithView(WKTransformView())
        case .LayerTypeShapeLayer:
            return makeWithView(WKShapeView())
        case .LayerTypeScrollContainerLayer:
            if role() != .DebugIndicator {
                return makeWithView(WKChildScrollView())
            }
            // The debug indicator parents views under layers, which can cause crashes with UIScrollView.
            return makeWithView(UIView())
        #if HAVE_CORE_MATERIAL
        case .LayerTypeMaterialLayer:
            return makeWithView(WKMaterialView())
        #endif
        #if HAVE_MATERIAL_HOSTING
        case .LayerTypeMaterialHostingLayer:
            if !WKMaterialHostingSupport.isMaterialHostingAvailable() {
                return makeWithView(WKCompositingView())
            }
            return makeWithView(WKMaterialHostingView())
        #endif
        default:
            assertionFailure("the C++ makeNode makes this layer type")
            return WebKit.RefPtrRemoteLayerTreeNode()
        }
    }
}
#endif

#if ENABLE_THREADED_ANIMATIONS
extension WebKit.RemoteLayerTreeHost {
    @cxx
    @implementation
    func animationStackForNodeWithIDForTesting(_ layerID: WebCore.PlatformLayerIdentifier) -> WebKit.RemoteAnimationStackConstPtr {
        guard let node = nodeForID(.init(layerID)) else {
            return .init()
        }
        return .init(node.animationStack())
    }

    @cxx
    @implementation
    func timeline(_ timelineID: WebKit.TimelineID) -> WebKit.RemoteAnimationTimelineConstPtr {
        drawingArea().timeline(timelineID)
    }
}
#endif
