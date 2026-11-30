// Copyright (C) 2018-2023 Apple Inc. All rights reserved.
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

#if WTF_PLATFORM_IOS_FAMILY
import UIKit
#endif

// MARK: Hierarchy

extension WebKit.RemoteLayerTreeNode {
    @cxx
    @implementation
    @MainActor
    func detachFromParent() {
        #if ENABLE_GAZE_GLOW_FOR_INTERACTION_REGIONS
        removeInteractionRegionsContainer()
        #endif
        #if WTF_PLATFORM_IOS_FAMILY
        if let view = uiView() {
            view.removeFromSuperview()
            return
        }
        #endif
        self.layer().removeFromSuperlayer()
    }

    @cxx
    @implementation
    @MainActor
    func addToHostingNode(_ hostingNode: WebKit.RemoteLayerTreeNode) {
        #if WTF_PLATFORM_IOS_FAMILY
        let hostingView = hostingNode.uiView()
        if let view = uiView(), view.superview !== hostingView {
            hostingView?.addSubview(view)
        }
        assert(hostingView?.subviews.count == 1)
        #else
        let hostingLayer: CALayer = hostingNode.layer()
        let layer: CALayer = self.layer()
        if layer.superlayer !== hostingLayer {
            hostingLayer.addSublayer(layer)
        }
        assert(hostingLayer.sublayers?.count == 1)
        #endif
    }

    @cxx
    @implementation
    @MainActor
    func removeFromHostingNode() {
        #if WTF_PLATFORM_IOS_FAMILY
        uiView()?.removeFromSuperview()
        #else
        self.layer().removeFromSuperlayer()
        #endif
    }
}

// MARK: Interaction regions

#if ENABLE_GAZE_GLOW_FOR_INTERACTION_REGIONS
private let interactionRegionContainerKey = "WKInteractionRegionContainer"

extension WebKit.RemoteLayerTreeNode {
    @cxx
    @implementation
    @MainActor
    func createInteractionRegionsContainerIfNeeded() {
        if m_interactionRegionsContainer.get() != nil {
            return
        }

        setInteractionRegionsContainer(UIView())
        didCreateInteractionRegionsContainer()
    }

    @cxx
    @implementation
    @MainActor
    func didCreateInteractionRegionsContainer() {
        let containerLayer = m_interactionRegionsContainer.get()?.layer
        containerLayer?.name = "InteractionRegions Container"
        containerLayer?.setValue(true, forKey: interactionRegionContainerKey)

        repositionInteractionRegionsContainerIfNeeded()
        propagateInteractionRegionsChangeInHierarchy(.Yes)
    }

    @cxx
    @implementation
    @MainActor
    func removeInteractionRegionsContainer() {
        guard let container = m_interactionRegionsContainer.get() else {
            return
        }

        container.removeFromSuperview()
        m_interactionRegionsContainer = .init()

        propagateInteractionRegionsChangeInHierarchy(.Unknown)
    }

    @cxx
    @implementation
    @MainActor
    func updateInteractionRegionAfterHierarchyChange() {
        repositionInteractionRegionsContainerIfNeeded()

        let hasInteractionRegionsDescendant = Self.anySublayerHasInteractionRegions(self.layer())
        if m_hasInteractionRegionsDescendant == hasInteractionRegionsDescendant {
            return
        }

        setHasInteractionRegionsDescendant(hasInteractionRegionsDescendant)
        propagateInteractionRegionsChangeInHierarchy(hasInteractionRegionsDescendant ? .Yes : .Unknown)
    }

    @cxx
    @implementation
    func hasInteractionRegions() -> Bool {
        m_hasInteractionRegionsDescendant || m_interactionRegionsContainer.get() != nil
    }

    @cxx
    @implementation
    @MainActor
    func repositionInteractionRegionsContainerIfNeeded() {
        guard let container = m_interactionRegionsContainer.get() else {
            return
        }
        guard let view = uiView() else {
            preconditionFailure("only a node with a view has an interaction regions container")
        }

        var insertionPoint = 0
        for subview in view.subviews {
            if subview.layer.value(forKey: interactionRegionContainerKey) != nil {
                continue
            }

            // Don't go above views we don't own.
            guard let subnode = Self.forCALayer(subview.layer), !subnode.hasInteractionRegions() else {
                break
            }

            insertionPoint += 1
        }

        // We searched through the subviews, so insertionPoint is always <= subviews.count.
        let subviews = view.subviews
        assert(insertionPoint <= subviews.count)
        if insertionPoint == subviews.count || subviews[insertionPoint] !== container {
            container.removeFromSuperview()
            view.insertSubview(container, at: insertionPoint)
        }
    }

    @cxx
    @implementation
    @MainActor
    private func propagateInteractionRegionsChangeInHierarchy(_ interactionRegionsInSubtree: InteractionRegionsInSubtree) {
        var interactionRegionsInSubtree = interactionRegionsInSubtree
        var parentNode = Self.forCALayer(self.layer().superlayer)
        while let node = parentNode {
            defer {
                parentNode = Self.forCALayer(node.layer().superlayer)
            }

            node.repositionInteractionRegionsContainerIfNeeded()

            let originalFlag = node.hasInteractionRegionsDescendant()

            if originalFlag && interactionRegionsInSubtree == .Yes {
                break
            }

            if interactionRegionsInSubtree == .Yes {
                node.setHasInteractionRegionsDescendant(true)
                continue
            }

            let hasInteractionRegionsDescendant = Self.anySublayerHasInteractionRegions(node.layer())

            if originalFlag == hasInteractionRegionsDescendant {
                break
            }

            node.setHasInteractionRegionsDescendant(hasInteractionRegionsDescendant)
            if hasInteractionRegionsDescendant {
                interactionRegionsInSubtree = .Yes
            }
        }
    }

    private static func anySublayerHasInteractionRegions(_ layer: CALayer) -> Bool {
        (layer.sublayers ?? [])
            .contains { sublayer in
                Self.forCALayer(sublayer)?.hasInteractionRegions() ?? false
            }
    }
}
#endif

#if ENABLE_THREADED_ANIMATIONS
#if WTF_PLATFORM_IOS_FAMILY
// Content within this fraction of a scroll view's size outside of its visible area may soon be
// scrolled into view, so it is considered visible.
private let scrollViewVisibilityMarginRatio: CGFloat = 0.5
#endif

extension WebKit.RemoteLayerTreeNode {
    func animatedContentMayBeVisible(in webViewLayer: CALayer?) -> Bool {
        // Without a known extent, the animated content could be anywhere.
        guard let animationExtent = Optional(fromCxx: m_animationExtent) else {
            return true
        }

        let layer: CALayer = self.layer()
        // This layer is not in the hierarchy yet, we'll find out once the commit is applied.
        guard var ancestor = layer.superlayer else {
            return true
        }

        guard let webViewLayer else {
            return true
        }

        // The extent is in the layer's coordinate space without its transform, which is what time-based animations
        // change, so map it to the superlayer's coordinate space using only the layer's position.
        let bounds = layer.bounds
        let anchorPoint = layer.anchorPoint
        let position = layer.position
        var rect = CGRect(
            x: CGFloat(animationExtent.x()),
            y: CGFloat(animationExtent.y()),
            width: CGFloat(animationExtent.width()),
            height: CGFloat(animationExtent.height())
        )
        .offsetBy(
            dx: position.x - bounds.origin.x - anchorPoint.x * bounds.size.width,
            dy: position.y - bounds.origin.y - anchorPoint.y * bounds.size.height
        )

        while true {
            // Layers outside of the web view's layer don't affect the visibility of its content.
            if ancestor === webViewLayer {
                return true
            }

            if ancestor.isHidden || ancestor.opacity == 0 {
                return false
            }

            if ancestor.masksToBounds {
                var clipRect = ancestor.bounds
                #if WTF_PLATFORM_IOS_FAMILY
                if ancestor.delegate is UIScrollView {
                    clipRect = clipRect.insetBy(
                        dx: -clipRect.size.width * scrollViewVisibilityMarginRatio,
                        dy: -clipRect.size.height * scrollViewVisibilityMarginRatio
                    )
                }
                #endif
                rect = rect.intersection(clipRect)
                if rect.isEmpty {
                    return false
                }
            }

            guard let superlayer = ancestor.superlayer else {
                return true
            }
            rect = ancestor.convert(rect, to: superlayer)
            ancestor = superlayer
        }
    }
}
#endif
