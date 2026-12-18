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

/*
 * Copyright (C) 1999 Lars Knoll (knoll@kde.org)
 *           (C) 1999 Antti Koivisto (koivisto@kde.org)
 *           (C) 2005 Allan Sandfeld Jensen (kde@carewolf.com)
 * Copyright (C) 2005-2026 Samuel Weinig (sam@webkit.org)
 * Copyright (C) 2005-2026 Apple Inc. All rights reserved.
 * Copyright (C) 2010-2018 Google Inc. All rights reserved.
 *
 * This library is free software; you can redistribute it and/or
 * modify it under the terms of the GNU Library General Public
 * License as published by the Free Software Foundation; either
 * version 2 of the License, or (at your option) any later version.
 *
 * This library is distributed in the hope that it will be useful,
 * but WITHOUT ANY WARRANTY; without even the implied warranty of
 * MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the GNU
 * Library General Public License for more details.
 *
 * You should have received a copy of the GNU Library General Public License
 * along with this library; see the file COPYING.LIB.  If not, write to
 * the Free Software Foundation, Inc., 51 Franklin Street, Fifth Floor,
 * Boston, MA 02110-1301, USA.
 */

// RenderElement's part in RenderLayer's tree: where a renderer's layer goes in the layer tree, and the layers of a
// subtree added to, removed from or moved within it. WebCore.RenderElement names this file in SWIFT_PRIVATE_FILEID.

public import WebCore_Private

private func maxStyleDifferenceResult(
    _ lhs: WebCore.Style.DifferenceResult,
    _ rhs: WebCore.Style.DifferenceResult
) -> WebCore.Style.DifferenceResult {
    lhs.rawValue >= rhs.rawValue ? lhs : rhs
}

private func layoutMin(_ lhs: WebCore.LayoutUnit, _ rhs: WebCore.LayoutUnit) -> WebCore.LayoutUnit {
    lhs.rawValue() <= rhs.rawValue() ? lhs : rhs
}

private func layoutMax(_ lhs: WebCore.LayoutUnit, _ rhs: WebCore.LayoutUnit) -> WebCore.LayoutUnit {
    lhs.rawValue() >= rhs.rawValue() ? lhs : rhs
}

private func layoutPointsEqual(_ lhs: WebCore.LayoutPoint, _ rhs: WebCore.LayoutPoint) -> Bool {
    lhs.x().rawValue() == rhs.x().rawValue() && lhs.y().rawValue() == rhs.y().rawValue()
}

private func layoutSizesEqual(_ lhs: WebCore.LayoutSize, _ rhs: WebCore.LayoutSize) -> Bool {
    lhs.width().rawValue() == rhs.width().rawValue() && lhs.height().rawValue() == rhs.height().rawValue()
}

private func layoutRectsEqual(_ lhs: WebCore.LayoutRect, _ rhs: WebCore.LayoutRect) -> Bool {
    layoutPointsEqual(lhs.location(), rhs.location()) && layoutSizesEqual(lhs.size(), rhs.size())
}

// RenderObject's parent(): a RenderElement also sees its layout box's parent().
func parentRendererOfRenderObject(_ renderer: WebCore.RenderObject) -> WebCore.RenderElement? {
    renderer.parent()
}

extension WebCore.RenderElement {
    /// C++ `RenderElement::setMayHaveLayerInSubtreeIncludingAncestors` implementation.
    @cxx
    @implementation
    public func setMayHaveLayerInSubtreeIncludingAncestors() {
        m_mayHaveLayerInSubtree = 1
        var renderer = parentRendererOfRenderObject(self)
        while let current = renderer, current.m_mayHaveLayerInSubtree == 0 {
            current.m_mayHaveLayerInSubtree = 1
            renderer = parentRendererOfRenderObject(current)
        }
    }

    // The layer of this renderer or of a renderer after it in tree order whose parent layer is parentLayer.
    private func findNextLayer(
        _ parentLayer: WebCore.RenderLayer,
        _ siblingToTraverseFrom: WebCore.RenderObject?,
        _ checkParent: Bool
    ) -> WebCore.RenderLayer? {
        let parentHandle = parentLayer.ownerHandleValue

        // Step 1: If our layer is a child of the desired parent, then return our layer.
        let ourLayer = hasLayer() ? asRenderLayerModelObject()!.layer() : nil
        let ourHandle = ourLayer?.ownerHandleValue ?? 0
        if let ourLayer, (ourLayer.parent()?.ownerHandleValue ?? 0) == parentHandle {
            return ourLayer
        }

        // Step 2: If we don't have a layer, or our layer is the desired parent, then descend
        // into our siblings trying to find the next layer whose parent is the desired parent.
        if ourLayer == nil || ourHandle == parentHandle {
            var child = siblingToTraverseFrom != nil ? siblingToTraverseFrom!.nextSibling() : firstChild()
            while let current = child {
                if let element = current.asRenderElement(), element.mayHaveLayerInSubtree() {
                    if let nextLayer = element.findNextLayer(parentLayer, nil, false) {
                        return nextLayer
                    }
                }
                child = current.nextSibling()
            }
        }

        // Step 3: If our layer is the desired parent layer, then we're finished. We didn't
        // find anything.
        if ourHandle == parentHandle {
            return nil
        }

        // Step 4: If |checkParent| is set, climb up to our parent and check its siblings that
        // follow us to see if we can locate a layer.
        if checkParent, let parent = parentRendererOfRenderObject(self) {
            return parent.findNextLayer(parentLayer, self, true)
        }
        return nil
    }

    func nextSiblingLayerRespectingTopLayer(_ parentLayer: WebCore.RenderLayer) -> WebCore.RenderLayer? {
        if let layerModelObject = asRenderLayerModelObject(), isInTopLayerOrBackdropForSwift() {
            assert(layerModelObject.hasLayer())
            return WebCore.RenderLayer.topLayerRenderLayerAfter(view(), layerModelObject.layer()!)
        }
        let parent = parentRendererOfRenderObject(self)!
        // The layer found is a child of parentLayer, so there is none when parentLayer has no children.
        if parentLayer.lastChild() == nil {
            return nil
        }
        return parent.findNextLayer(parentLayer, self, true)
    }

    func parentLayerRespectingTopLayer() -> WebCore.RenderLayer? {
        if hasLayer() && isInTopLayerOrBackdropForSwift() {
            return view().layer()
        }
        return parentRendererOfRenderObject(self)!.enclosingLayer()
    }

    /// C++ `RenderElement::linkLayerParent` implementation.
    @cxx
    @implementation
    public func linkLayerParent() -> UInt64 {
        parentLayerRespectingTopLayer()?.ownerHandleValue ?? 0
    }

    /// C++ `RenderElement::addLayers` implementation.
    @cxx
    @implementation
    public func addLayers(_ insertedRenderer: borrowing WebCore.RenderElement, _ parentLayer: WebCore.RenderLayer) {
        addLayersInSubtree(copy insertedRenderer, parentLayer)
    }

    private func addLayersInSubtree(_ insertedRenderer: WebCore.RenderElement, _ parentLayer: WebCore.RenderLayer) {
        if hasLayer() {
            let layer = asRenderLayerModelObject()!.layer()!
            var layerToUse = parentLayer
            if isInTopLayerOrBackdropForSwift() {
                // The special handling of a toplayer/backdrop content may result in trying to insert the associated
                // layer twice as we connect subtrees.
                if let parentOfLayer = layer.parent() {
                    assert(parentOfLayer.ownerHandleValue == (view().layer()?.ownerHandleValue ?? 0))
                    return
                }
                layerToUse = insertedRenderer.view().layer()!
            }
            let beforeChild = insertedRenderer.nextSiblingLayerRespectingTopLayer(layerToUse)
            layerToUse.addChildLinks(layer, before: beforeChild)
            return
        }

        var child = firstChild()
        while let current = child {
            if let element = current.asRenderElement(), element.mayHaveLayerInSubtree() {
                element.addLayersInSubtree(insertedRenderer, parentLayer)
            }
            child = current.nextSibling()
        }
    }

    /// C++ `RenderElement::removeLayers` implementation.
    @cxx
    @implementation
    public func removeLayers() {
        removeLayersInSubtree()
    }

    func removeLayersInSubtree() {
        guard let parentLayer = parentLayerRespectingTopLayer() else {
            return
        }

        if hasLayer() {
            parentLayer.removeChildLinks(asRenderLayerModelObject()!.layer()!)
            return
        }

        var child = firstChild()
        while let current = child {
            if let element = current.asRenderElement(), element.mayHaveLayerInSubtree() {
                element.removeLayersInSubtree()
            }
            child = current.nextSibling()
        }
    }

    func moveLayersInSubtree(_ newParent: WebCore.RenderLayer) {
        if hasLayer() {
            if isInTopLayerOrBackdropForSwift() {
                return
            }
            asRenderLayerModelObject()!.layer()!.moveToParentLinks(newParent)
            return
        }

        var child = firstChild()
        while let current = child {
            if let element = current.asRenderElement(), element.mayHaveLayerInSubtree() {
                element.moveLayersInSubtree(newParent)
            }
            child = current.nextSibling()
        }
    }

    /// C++ `RenderElement::layerCreationAllowedForSubtree` implementation.
    @cxx
    @implementation
    public func layerCreationAllowedForSubtree() -> Bool {
        isLayerCreationAllowedForSubtree
    }

    // Read by RenderLayerModelObject; the protected C++ member does not import.
    var isLayerCreationAllowedForSubtree: Bool {
        // In LBSE layers are always created regardless of there position in the render tree.
        // Consider the SVG document fragment: "<defs><mask><rect transform="scale(2)".../>"
        // To paint the <rect> into the mask image, the rect needs to be transformed -
        // which is handled via RenderLayer in LBSE, unlike as in the legacy engine where no
        // layers are involved for any SVG painting features. In the legacy engine we could
        // simply omit the layer creation for any children of a <defs> element (or in general
        // any "hidden container"). For LBSE layers are needed for painting, even if a
        // RenderSVGHiddenContainer is in the render tree ancestor chain -- however they are
        // never painted directly, only indirectly through the "LegacyRenderSVGResourceContainer
        // elements (such as LegacyRenderSVGResourceClipper, RenderSVGResourceMasker, etc.)
        if document().settings().layerBasedSVGEngineEnabled() {
            return true
        }

        var ancestor = parentRendererOfRenderObject(self)
        while let current = ancestor {
            if current.isLegacyRenderSVGHiddenContainer() {
                return false
            }
            ancestor = parentRendererOfRenderObject(current)
        }
        return true
    }

    /// C++ `RenderElement::hasSelfPaintingLayer` implementation.
    @cxx
    @implementation
    public func hasSelfPaintingLayer() -> Bool {
        if !hasLayer() {
            return false
        }
        return asRenderLayerModelObject()!.layer()?.isSelfPaintingLayer() ?? false
    }

    /// C++ `RenderElement::setMayHaveNonScalingStrokeInSubtreeIncludingAncestors` implementation.
    @cxx
    @implementation
    public func setMayHaveNonScalingStrokeInSubtreeIncludingAncestors() {
        m_mayHaveNonScalingStrokeInSubtree = 1

        var ancestor = parentRendererOfRenderObject(self)
        while let current = ancestor, !current.isRenderSVGRoot(), current.m_mayHaveNonScalingStrokeInSubtree == 0 {
            current.m_mayHaveNonScalingStrokeInSubtree = 1
            ancestor = parentRendererOfRenderObject(current)
        }
    }

    // MARK: Top layer

    /// C++ `RenderElement::establishesTopLayerWillChange` implementation.
    @cxx
    @implementation
    public func establishesTopLayerWillChange() {
        if let layer = asRenderLayerModelObject()?.layer() {
            layer.topLayerWillChange()
        }

        // RenderObject's isOutOfFlowPositioned(): the renderer also sees its layout box's.
        let object: WebCore.RenderObject = self
        guard let renderBox = asRenderBox(), object.isOutOfFlowPositioned() else {
            return
        }

        // Remove from the current containing block's out-of-flow list. The renderer will be
        // re-inserted into the correct containing block's list during the next layout.
        WebCore.RenderBoxModelObject.removeOutOfFlowBox(renderBox)
        if let parent = WebCore.RenderObject.containingBlockForPositionType(.Static, renderBox) {
            parent.setChildNeedsLayout()
        }
        renderBox.setNeedsLayout()
    }

    /// C++ `RenderElement::establishesTopLayerDidChange` implementation.
    @cxx
    @implementation
    public func establishesTopLayerDidChange() {
        if let layer = asRenderLayerModelObject()?.layer() {
            layer.topLayerDidChange()
        }
    }

    /// C++ `RenderElement::markRendererDirtyAfterTopLayerChange` implementation.
    @cxx
    @implementation
    public static func markRendererDirtyAfterTopLayerChange(
        _ renderer: WebCore.RenderElement?,
        _ containingBlockBeforeStyleResolution: WebCore.RenderBoxModelObject?
    ) {
        guard let renderBox = renderer?.asRenderBox(), let renderBoxParent = parentRendererOfRenderObject(renderBox),
            let containingBlockBeforeStyleResolution
        else {
            return
        }
        let newContainingBlock = renderBox.containingBlock()
        assert(newContainingBlock != nil)
        if WebCore.RenderObject.isSameRenderer(containingBlockBeforeStyleResolution, newContainingBlock) {
            return
        }

        // Let's carry out the same set of tasks we would normally do when containing block changes for out-of-flow content in
        // RenderBox::styleWillChange.
        let object: WebCore.RenderObject = renderBox
        if !object.isOutOfFlowPositioned() {
            return
        }

        WebCore.RenderBoxModelObject.removeOutOfFlowBox(renderBox)
        // This is to make sure we insert the box to the correct containing block list during static position computation.
        renderBoxParent.setChildNeedsLayout()
        newContainingBlock!.setChildNeedsLayout()
        renderBox.setNeedsLayout()
    }

    // MARK: Child attachment and tree lifecycle

    /// C++ `RenderElement::didAttachChild` implementation.
    @cxx
    @implementation
    public func didAttachChild(_ child: borrowing WebCore.RenderObject, _ beforeChild: WebCore.RenderObject?) {
        let childRef = copy child
        if childRef.isRenderText() {
            WebCore.RenderElement.notifyTextChildAttached(childRef)
        }

        // The following only applies to the legacy SVG engine -- LBSE always creates layers
        // independent of the position in the render tree, see comment in layerCreationAllowedForSubtree().
        // SVG creates renderers for <g display="none">, as SVG requires children of hidden
        // <g>s to have renderers - at least that's how our implementation works. Consider:
        // <g display="none"><foreignObject><body style="position: relative">FOO...
        // - requiresLayer() would return true for the <body>, creating a new RenderLayer
        // - when the document is painted, both layers are painted. The <body> layer doesn't
        //   know that it's inside a "hidden SVG subtree", and thus paints, even if it shouldn't.
        // To avoid the problem alltogether, detect early if we're inside a hidden SVG subtree
        // and stop creating layers at all for these cases - they're not used anyways.
        if childRef.hasLayer() && !isLayerCreationAllowedForSubtree {
            WebCore.RenderElement.removeOnlyThisLayerHelper(childRef)
        }
    }

    /// C++ `RenderElement::dirtyEnclosingLayerSVGChildrenIfNeeded` implementation.
    @cxx
    @implementation
    public func dirtyEnclosingLayerSVGChildrenIfNeeded() {
        assert(isSVGLayerAwareRenderer())
        if !hasLayer() && document().settings().layerBasedSVGEngineEnabled() {
            if let layer = enclosingLayer(), layer.isSVGLayer() {
                layer.dirtyChildrenInDOMOrderForSVG()
            }
        }
    }

    /// C++ `RenderElement::insertedIntoTree` implementation.
    @cxx
    @implementation
    public override func insertedIntoTree() {
        if m_mayHaveLayerInSubtree != 0 {
            setMayHaveLayerInSubtreeIncludingAncestors()
        }

        if m_mayHaveNonScalingStrokeInSubtree != 0 {
            setMayHaveNonScalingStrokeInSubtreeIncludingAncestors()
        }

        // Keep our layer hierarchy updated. Optimize for the common case where we don't have any children
        // and don't have a layer attached to ourselves.
        if firstChild() != nil || hasLayer() {
            if let parentLayer = layerParent() {
                addLayersInSubtree(self, parentLayer)
            }
        }

        // If |this| is visible but this object was not, tell the layer it has some visible content
        // that needs to be drawn and layer visibility optimization can't be used
        let selfObject: WebCore.RenderObject = self
        if let parent = parentRendererOfRenderObject(self),
            (parent as WebCore.RenderObject).usedVisibility() != .Visible && selfObject.usedVisibility() == .Visible
                && !hasSelfPaintingLayer()
        {
            if let parentLayer = layerParent() {
                parentLayer.dirtyVisibleContentStatus()
            }
        }

        // Dirty the enclosing layer's SVG children list when a non-layer SVG renderer is inserted.
        // Layer children are handled by RenderLayer::addChild -> dirtyPaintOrderListsOnChildChange.
        if isSVGLayerAwareRenderer() {
            dirtyEnclosingLayerSVGChildrenIfNeeded()
        }

        renderObjectInsertedIntoTree()
    }

    /// C++ `RenderElement::willBeRemovedFromTree` implementation.
    @cxx
    @implementation
    public override func willBeRemovedFromTree() {
        if isLegend() {
            if let fieldset = parentRendererOfRenderObject(self)?.asRenderBlock(), fieldset.isFieldset() {
                fieldset.setIntrinsicBorderForFieldset(WebCore.LayoutUnit())
            }
        }

        // If we remove a visible child from an invisible parent, we don't know the layer visibility any more.
        let selfObject: WebCore.RenderObject = self
        if let parent = parentRendererOfRenderObject(self),
            (parent as WebCore.RenderObject).usedVisibility() != .Visible && selfObject.usedVisibility() == .Visible
                && !hasSelfPaintingLayer()
        {
            // FIXME: should get parent layer. Necessary?
            if let enclosingLayer = parent.enclosingLayer() {
                enclosingLayer.dirtyVisibleContentStatus()
            }
        }

        // Dirty the enclosing layer's SVG children list when a non-layer SVG renderer is removed.
        // Layer children are handled by RenderLayer::removeChild -> dirtyPaintOrderListsOnChildChange.
        if isSVGLayerAwareRenderer() {
            dirtyEnclosingLayerSVGChildrenIfNeeded()
        }

        // Keep our layer hierarchy updated.
        if firstChild() != nil || hasLayer() {
            removeLayersInSubtree()
        }

        renderObjectWillBeRemovedFromTree()
    }

    /// C++ `RenderElement::clearSubtreeLayoutRootIfNeeded` implementation.
    @cxx
    @implementation
    public func clearSubtreeLayoutRootIfNeeded() {
        if renderTreeBeingDestroyed() {
            return
        }

        if !queryLayoutContextFlagHelper(0) {
            return
        }

        // Normally when a renderer is detached from the tree, the appropriate dirty bits get set
        // which ensures that this renderer is no longer the layout root.
        assertionFailure()

        // This indicates a failure to layout the child, which is why
        // the layout root is still set to |this|. Make sure to clear it
        // since we are getting destroyed.
        performLayoutContextActionHelper(0)
    }

    // MARK: Layout invalidation and execution

    fileprivate func setContainingBlockNeedsLayoutForOverflowChangeImpl() {
        if !isRenderBox() || isRenderSVGBlock() {
            return
        }
        // The main thread does not follow an accelerated animation frame by frame, so the overflow would snapshot
        // an arbitrary point of it. The style change that ends the animation updates the overflow.
        if isRunningOrAboutToRunAcceleratedTransformRelatedAnimation() {
            return
        }
        guard let containingBlock = self.containingBlock(), !containingBlock.isRenderSVGBlock() else {
            return
        }
        assert(!containingBlock.isSetNeedsLayoutForbiddenHelper())
        if containingBlock.overflowChangesMayAffectLayout() {
            containingBlock.setNeedsLayout()
            return
        }
        if containingBlock.needsSimplifiedNormalFlowLayout() {
            return
        }
        containingBlock.willInvalidateLayoutForInspector()
        containingBlock.setNeedsSimplifiedNormalFlowLayoutBitHelper(true)
        scheduleLayoutHelper(containingBlock.markContainingBlocksForLayoutHelper())
    }

    // Recomputes the scrollable overflow this box contributes to, without laying out or repainting the box itself.
    /// C++ `RenderElement::setContainingBlockNeedsLayoutForOverflowChange` implementation.
    @cxx
    @implementation
    public func setContainingBlockNeedsLayoutForOverflowChange() {
        setContainingBlockNeedsLayoutForOverflowChangeImpl()
    }

    fileprivate func setNeedsLayoutForOverflowChangeImpl() {
        assert(!isSetNeedsLayoutForbiddenHelper())
        // FIXME: Eagerly preventing simplified layout due to the (unlikely) possibility of a size change
        // is possibly wasteful. We could in theory detect an actual change during layout, and
        // unwind back to restart proper layout.
        if overflowChangesMayAffectLayout() {
            setNeedsLayout()
            return
        }
        if needsSimplifiedNormalFlowLayout() {
            return
        }
        willInvalidateLayoutForInspector()
        setNeedsSimplifiedNormalFlowLayoutBitHelper(true)
        scheduleLayoutHelper(markContainingBlocksForLayoutHelper())
        if hasLayer() {
            setLayerNeedsFullRepaintHelper()
        }
    }

    /// C++ `RenderElement::setNeedsLayoutForOverflowChange` implementation.
    @cxx
    @implementation
    public func setNeedsLayoutForOverflowChange() {
        setNeedsLayoutForOverflowChangeImpl()
    }

    fileprivate func setOutOfFlowChildNeedsStaticPositionLayoutImpl() {
        // FIXME: Currently this dirty bit has a very limited useage but should be expanded to
        // optimize all kinds of out-of-flow cases.
        // It's also assumed that regular, positioned child related bits are already set.
        assert(!isSetNeedsLayoutForbiddenHelper())
        assert(
            outOfFlowChildNeedsLayout() || selfNeedsLayout() || needsSimplifiedNormalFlowLayout()
                || parentRendererOfRenderObject(self) == nil
        )
        willInvalidateLayoutForInspector()
        setOutOfFlowChildNeedsStaticPositionLayoutBitHelper(true)
    }

    /// C++ `RenderElement::setOutOfFlowChildNeedsStaticPositionLayout` implementation.
    @cxx
    @implementation
    public func setOutOfFlowChildNeedsStaticPositionLayout() {
        setOutOfFlowChildNeedsStaticPositionLayoutImpl()
    }

    /// C++ `RenderElement::layout` implementation.
    @cxx
    @implementation
    public func layout() {
        assert(needsLayout())
        var child = firstChild()
        while let current = child {
            if current.needsLayout() {
                current.asRenderElement()?.layoutVirtual()
            }
            assert(!current.needsLayout())
            child = current.nextSibling()
        }
        clearNeedsLayout()
    }

    private func clearNeedsLayoutForSkippedContentDescendants() {
        var child = firstChild()
        while let current = child {
            if let element = current.asRenderElement() {
                element.clearNeedsLayoutForSkippedContentDescendants()
            }
            current.clearNeedsLayout(.Yes)
            child = current.nextSibling()
        }
    }

    /// C++ `RenderElement::clearNeedsLayoutForSkippedContent` implementation.
    @cxx
    @implementation
    public func clearNeedsLayoutForSkippedContent() {
        clearNeedsLayoutForSkippedContentDescendants()
        clearNeedsLayout(.Yes)
    }

    /// C++ `RenderElement::layoutIfNeeded` implementation.
    @cxx
    @implementation
    public func layoutIfNeeded() {
        if !needsLayout() {
            return
        }
        // FIXME: Replace this with ASSERT after fixing FC layout code not calling into child layout.
        if queryLayoutContextFlagHelper(1) {
            clearNeedsLayoutForSkippedContent()
            return
        }
        layoutVirtual()
        captureAnchorScrollSnapshotsIfNeeded()
    }

    // MARK: Visibility and viewport callbacks

    /// C++ `RenderElement::mayCauseRepaintInsideViewportBody` implementation.
    @cxx
    @implementation
    public func mayCauseRepaintInsideViewportBody(_ hasViewportRect: Bool, _ viewportRect: WebCore.IntRect) -> Bool {
        let frameView = view().frameView()
        if frameView.isOffscreen() {
            return false
        }

        if !hasNonVisibleOverflow() {
            // FIXME: Computing the overflow rect is expensive if any descendant has
            // its own self-painting layer. As a result, we prefer to abort early in
            // this case and assume it may cause us to repaint inside the viewport.
            if !hasLayer() || asRenderLayerModelObject()?.layer()?.firstChild() != nil {
                return true
            }
        }

        // Compute viewport rect if it was not provided.
        let visibleRect = hasViewportRect ? viewportRect : frameView.windowToContents(frameView.windowClipRect())
        return visibleRect.intersects(WebCore.enclosingIntRect(absoluteClippedOverflowRectForRepaint()))
    }

    /// C++ `RenderElement::isVisibleIgnoringGeometry` implementation.
    @cxx
    @implementation
    public func isVisibleIgnoringGeometry() -> Bool {
        if areActiveDOMObjectsSuspended() {
            return false
        }
        let selfObject: WebCore.RenderObject = self
        if selfObject.usedVisibility() != .Visible {
            return false
        }
        if view().frameView().isOffscreen() {
            return false
        }
        return true
    }

    private func isDocumentElementOrBodyWithPropagatedRootBackground() -> Bool {
        if isDocumentElementRenderer() {
            return true
        }
        if !isBody() {
            return false
        }
        let docElementRenderer = document().documentElement()?.renderer()
        return docElementRenderer?.hasBackground() != true
    }

    /// C++ `RenderElement::isVisibleInDocumentRect` implementation.
    @cxx
    @implementation
    public func isVisibleInDocumentRect(_ documentRect: WebCore.IntRect) -> Bool {
        if !isVisibleIgnoringGeometry() {
            return false
        }

        // Use background rect if we are the root or if we are the body and the background is propagated to the root.
        // FIXME: This is overly conservative as the image may not be a background-image, in which case it will not
        // be propagated to the root. At this point, we unfortunately don't have access to the image anymore so we
        // can no longer check if it is a background image.
        let backgroundIsPaintedByRoot = isDocumentElementOrBodyWithPropagatedRootBackground()
        let backgroundPaintingRect =
            backgroundIsPaintedByRoot ? view().backgroundRect() : absoluteClippedOverflowRectForRepaint()
        if !documentRect.intersects(WebCore.enclosingIntRect(backgroundPaintingRect)) {
            return false
        }
        return true
    }

    /// C++ `RenderElement::isInsideEntirelyHiddenLayer` implementation.
    @cxx
    @implementation
    public func isInsideEntirelyHiddenLayer() -> Bool {
        if isSVGLayerAwareRenderer() && document().settings().layerBasedSVGEngineEnabled()
            && enclosingLayer()?.enclosingHiddenOrResourceContainerForSVG() != nil
        {
            return true
        }
        let selfObject: WebCore.RenderObject = self
        if selfObject.usedVisibility() == .Visible {
            return false
        }
        guard let layer = enclosingLayer() else {
            return false
        }
        return !layer.hasVisibleContent()
    }

    /// C++ `RenderElement::registerForVisibleInViewportCallback` implementation.
    @cxx
    @implementation
    public func registerForVisibleInViewportCallback() {
        if m_isRegisteredForVisibleInViewportCallback != 0 {
            return
        }
        m_isRegisteredForVisibleInViewportCallback = 1
        view().registerForVisibleInViewportCallback(self)
    }

    /// C++ `RenderElement::unregisterForVisibleInViewportCallback` implementation.
    @cxx
    @implementation
    public func unregisterForVisibleInViewportCallback() {
        if m_isRegisteredForVisibleInViewportCallback == 0 {
            return
        }
        m_isRegisteredForVisibleInViewportCallback = 0
        view().unregisterForVisibleInViewportCallback(self)
    }

    /// C++ `RenderElement::setVisibleInViewportState` implementation.
    @cxx
    @implementation
    public func setVisibleInViewportState(_ state: WebCore.VisibleInViewportState) {
        if state == visibleInViewportState() {
            return
        }
        m_visibleInViewportState = UInt32(state.rawValue)
        visibleInViewportStateChangedVirtual()
    }

    /// C++ `RenderElement::visibleInViewportStateChanged` implementation.
    @cxx
    @implementation
    public func visibleInViewportStateChanged() {
        assertionFailure()
    }

    func isVisibleInViewportSwift() -> Bool {
        let frameView = view().frameView()
        let visibleRect = frameView.windowToContents(frameView.windowClipRect())
        return isVisibleInDocumentRect(visibleRect)
    }

    /// C++ `RenderElement::isVisibleInViewport` implementation.
    @cxx
    @implementation
    public func isVisibleInViewport() -> Bool {
        isVisibleInViewportSwift()
    }

    // MARK: Queries, overflow, containment, and SVG repaint

    /// C++ `RenderElement::hasOutlineAnnotation` implementation.
    @cxx
    @implementation
    public func hasOutlineAnnotation() -> Bool {
        guard let element = element() else {
            return false
        }
        return element.isLink()
            && (document().printing() || view().frameView().paintBehavior().contains(.AnnotateLinks))
    }

    /// C++ `RenderElement::isBeforeContent` implementation.
    @cxx
    @implementation
    public static func isBeforeContent(_ renderer: WebCore.RenderElement?) -> Bool {
        renderer?.isBeforeContent() ?? false
    }

    /// C++ `RenderElement::isAfterContent` implementation.
    @cxx
    @implementation
    public static func isAfterContent(_ renderer: WebCore.RenderElement?) -> Bool {
        renderer?.isAfterContent() ?? false
    }

    /// C++ `RenderElement::isBeforeOrAfterContent` implementation.
    @cxx
    @implementation
    public static func isBeforeOrAfterContent(_ renderer: WebCore.RenderElement?) -> Bool {
        renderer?.isBeforeOrAfterContent() ?? false
    }

    /// C++ `RenderElement::requiresRenderingConsolidationForViewTransition` implementation.
    @cxx
    @implementation
    public func requiresRenderingConsolidationForViewTransition() -> Bool {
        hasViewTransitionName() || capturedInViewTransition()
    }

    /// C++ `RenderElement::isViewTransitionRoot` implementation.
    @cxx
    @implementation
    public func isViewTransitionRoot() -> Bool {
        self[.Style].pseudoElementType().value == .ViewTransition
    }

    /// C++ `RenderElement::checkForRepaintDuringLayout` implementation.
    @cxx
    @implementation
    public func checkForRepaintDuringLayout() -> Bool {
        if !everHadLayout() || hasSelfPaintingLayer() || queryLayoutContextFlagHelper(2) {
            return false
        }

        // Descendants of SVG hidden/resource containers (<defs>, <clipPath>, <mask>, <pattern>)
        // are never painted directly under LBSE, and anonymous SVG containers delegate repaints
        // to their children's self-painting layers. Tracking repaints during layout for either
        // case is wasted work.
        if isSVGLayerAwareRenderer() && document().settings().layerBasedSVGEngineEnabled() {
            let object: WebCore.RenderObject = self
            if isRenderSVGContainer() && object.isAnonymous() {
                return false
            }
            if hasEnclosingSVGHiddenContainer() {
                return false
            }
        }

        return true
    }

    @inline(always)
    func effectiveOverflowXSwift() -> WebCore.Overflow {
        let overflowX = self[.Style].overflowX()
        if paintContainmentApplies() && overflowX == .Visible {
            return .Clip
        }
        return overflowX
    }

    /// C++ `RenderElement::effectiveOverflowX` implementation.
    @cxx
    @implementation
    public func effectiveOverflowX() -> WebCore.Overflow {
        effectiveOverflowXSwift()
    }

    @inline(always)
    func effectiveOverflowYSwift() -> WebCore.Overflow {
        let overflowY = self[.Style].overflowY()
        if paintContainmentApplies() && overflowY == .Visible {
            return .Clip
        }
        return overflowY
    }

    /// C++ `RenderElement::effectiveOverflowY` implementation.
    @cxx
    @implementation
    public func effectiveOverflowY() -> WebCore.Overflow {
        effectiveOverflowYSwift()
    }

    /// C++ `RenderElement::repaintRendererOrClientsOfReferencedSVGResources` implementation.
    @cxx
    @implementation
    public func repaintRendererOrClientsOfReferencedSVGResources() {
        if !hasEnclosingSVGResourceContainer() {
            repaintOldAndNewPositionsForSVGRenderer()
            return
        }
        // This implicitly checks if LBSE is activated. If not, no 'RenderSVGResourceContainer' objects are present in the render tree.
        repaintAllClientsOfEnclosingSVGResourceContainer()
    }

    fileprivate func repaintClientsOfReferencedSVGResourcesImpl() {
        if !document().settings().layerBasedSVGEngineEnabled() {
            return
        }
        repaintAllClientsOfEnclosingSVGResourceContainer()
    }

    /// C++ `RenderElement::repaintClientsOfReferencedSVGResources` implementation.
    @cxx
    @implementation
    public func repaintClientsOfReferencedSVGResources() {
        repaintClientsOfReferencedSVGResourcesImpl()
    }

    /// C++ `RenderElement::repaintOldAndNewPositionsForSVGRenderer` implementation.
    @cxx
    @implementation
    public func repaintOldAndNewPositionsForSVGRenderer() {
        let layerForUpdate: WebCore.RenderLayer? = {
            if !document().settings().layerBasedSVGEngineEnabled() {
                return nil
            }
            // Don't attempt to update anything during layout - the post-layout phase will invoke RenderLayer::updateLayerPosition(), if necessary.
            if queryLayoutContextFlagHelper(3) {
                return nil
            }
            // If no layers are available, always use the renderer based repaint() logic.
            if !hasLayer() {
                return nil
            }
            // Use the cheaper update mechanism for all SVG renderers -- in proper subtrees, that do not need layout themselves.
            if !isSVGLayerAwareRenderer() || needsLayout() {
                return nil
            }
            return asRenderLayerModelObject()?.layer()
        }()

        // LBSE: Instead of repainting the current boundaries, utilize RenderLayer::updateLayerPositionsAfterStyleChange() to repaint
        // the old and the new repaint boundaries, if they differ -- instead of just the new boundaries.
        if let layer = layerForUpdate {
            layer.setSelfAndDescendantsNeedPositionUpdate()
            performLayoutContextActionHelper(1)
            return
        }

        repaint()
    }

    // MARK: Style propagation and destruction

    /// C++ `RenderElement::adjustStyleDifference` implementation.
    @cxx
    @implementation
    public func adjustStyleDifference(_ inputDiff: WebCore.Style.Difference) -> WebCore.Style.Difference {
        var diff = inputDiff

        let canRecomputeOverflowWithoutLayout: Bool = {
            // Nothing under an SVG root runs simplified layout.
            if !isRenderOrLegacyRenderSVGRoot()
                && (isSVGLayerAwareRenderer() || isRenderSVGBlock() || isLegacyRenderSVGModelObject())
            {
                return false
            }
            // An out-of-flow box reaches its new position through simplified layout's movement only path.
            let object: WebCore.RenderObject = self
            if object.isOutOfFlowPositioned() {
                return false
            }
            // RenderTextControlSingleLine::layout() mutates the inner renderers' style heights and resets them on
            // the next pass, so its geometry depends on how many times it has run. Keep the full layout it has
            // always had rather than make its 1px rounding depend on this optimization.
            if isRenderTextControl() {
                return false
            }
            // Let's still trigger layout on content with legacy line layout.
            if object.isInlineBox() && !isInLineLayoutHelper() {
                return false
            }
            return true
        }()

        if diff.result == .Overflow && !canRecomputeOverflowWithoutLayout {
            diff.result = .Layout
        }

        // If transform changed, and we are not composited, need to do a layout. A composited layer only
        // needs its ancestors' overflow updated (see setNeedsLayoutForStyleDifference()).
        if diff.contextSensitiveProperties.contains(.Transform) {
            if !hasLayer() || !(asRenderLayerModelObject()?.layer()?.isComposited() ?? false) {
                if !hasLayer() {
                    diff.result = maxStyleDifferenceResult(diff.result, .Layout)
                } else {
                    // We need to set at least Overflow, but if OutOfFlowMovementOnly is already set
                    // then we actually need OverflowAndOutOfFlowMovement.
                    let target: WebCore.Style.DifferenceResult =
                        (diff.result == .LayoutOutOfFlowMovementOnly) ? .OverflowAndOutOfFlowMovement : .Overflow
                    diff.result = maxStyleDifferenceResult(diff.result, target)
                }
            } else {
                diff.result = maxStyleDifferenceResult(diff.result, .RecompositeLayer)
            }
        }

        if diff.contextSensitiveProperties.contains(.Opacity) {
            if !hasLayer() || !(asRenderLayerModelObject()?.layer()?.isComposited() ?? false) {
                diff.result = maxStyleDifferenceResult(diff.result, .RepaintLayer)
            } else {
                diff.result = maxStyleDifferenceResult(diff.result, .RecompositeLayer)
            }
        }

        if diff.contextSensitiveProperties.contains(.ClipPath) {
            if hasLayer() && (asRenderLayerModelObject()?.layer()?.willCompositeClipPath() ?? false) {
                diff.result = maxStyleDifferenceResult(diff.result, .RecompositeLayer)
            } else {
                diff.result = maxStyleDifferenceResult(diff.result, .Repaint)
            }
        }

        if diff.contextSensitiveProperties.contains(.WillChange) {
            if self[.Style].willChangeCanTriggerCompositing() {
                diff.result = maxStyleDifferenceResult(diff.result, .RecompositeLayer)
            }
        }

        if diff.contextSensitiveProperties.contains(.Filter) && hasLayer(),
            let layer = asRenderLayerModelObject()?.layer()
        {
            if !layer.isComposited() || layer.shouldPaintWithFilters() {
                diff.result = maxStyleDifferenceResult(diff.result, .RepaintLayer)
            } else {
                diff.result = maxStyleDifferenceResult(diff.result, .RecompositeLayer)
            }
        }

        if isHTMLMarquee() {
            diff.result = maxStyleDifferenceResult(diff.result, .Layout)
        }

        // The answer to requiresLayer() for plugins, iframes, and canvas can change without the actual
        // style changing, since it depends on whether we decide to composite these elements. When the
        // layer status of one of these elements changes, we need to force a layout.
        if diff.result.rawValue < WebCore.Style.DifferenceResult.Layout.rawValue {
            if let modelObject = asRenderLayerModelObject(), hasLayer() != modelObject.requiresLayer() {
                diff.result = .Layout
            }
        }

        // If we have no layer(), just treat a RepaintLayer hint as a normal Repaint.
        if diff.result == .RepaintLayer && !hasLayer() {
            diff.result = .Repaint
        }

        return diff
    }

    fileprivate func shouldRepaintForStyleDifferenceImpl(_ diff: WebCore.Style.Difference) -> Bool {
        if diff.result == .Repaint {
            return true
        }

        if diff.result == .RepaintIfText {
            if hasNonWhitespaceTextContent() {
                return true
            }
            var child = firstChild()
            while let current = child {
                if let blockChild = current.asRenderBlock(), blockChild.isAnonymousBlock(),
                    blockChild.hasNonWhitespaceTextContent()
                {
                    return true
                }
                child = current.nextSibling()
            }
        }

        return false
    }

    /// C++ `RenderElement::shouldRepaintForStyleDifference` implementation.
    @cxx
    @implementation
    public func shouldRepaintForStyleDifference(_ diff: WebCore.Style.Difference) -> Bool {
        shouldRepaintForStyleDifferenceImpl(diff)
    }

    /// C++ `RenderElement::repaintAfterLayoutIfNeededBody` implementation.
    @cxx
    @implementation
    public func repaintAfterLayoutIfNeededBody(
        _ repaintContainerArg: WebCore.RenderLayerModelObject?,
        _ requiresFullRepaint: WebCore.RequiresFullRepaint,
        _ oldRects: WebCore.RenderObject.RepaintRects,
        _ newRects: WebCore.RenderObject.RepaintRects
    ) -> Bool {
        if view().printing() {
            return false
        }

        let oldClippedOverflowRect = oldRects.clippedOverflowRect
        let newClippedOverflowRect = newRects.clippedOverflowRect
        let oldOutlineBoundsOpt = oldRects.outlineBoundsRect.value
        let newOutlineBoundsOpt = newRects.outlineBoundsRect.value
        let haveOutlineBoundsRects = oldOutlineBoundsOpt != nil && newOutlineBoundsOpt != nil

        if oldClippedOverflowRect.isEmpty() && newClippedOverflowRect.isEmpty() {
            return true
        }

        func mustFullRepaintOnSizeChange(_ oldOutlineBounds: WebCore.LayoutRect, _ newOutlineBounds: WebCore.LayoutRect) -> Bool {
            if hasFilter() && !computeFilterOutsetsImpl().isZero() {
                return true
            }
            return mustFullRepaintOnSizeChangeHelper(oldOutlineBounds, newOutlineBounds)
        }

        let fullRepaint: Bool = {
            if requiresFullRepaint == .Yes {
                return true
            }

            if oldClippedOverflowRect.isEmpty() || newClippedOverflowRect.isEmpty() {
                return true
            }

            if !oldClippedOverflowRect.intersects(newClippedOverflowRect) {
                return true
            }

            guard let oldOutlineBounds = oldOutlineBoundsOpt, let newOutlineBounds = newOutlineBoundsOpt else {
                return false
            }

            // If our outline bounds rect moved, we have to repaint everything.
            if !layoutPointsEqual(oldOutlineBounds.location(), newOutlineBounds.location()) {
                return true
            }

            // If our outline bounds rect resized (as a proxy for a border box resize),
            // we have to repaint if we paint content that scales with the size.
            if !layoutSizesEqual(oldOutlineBounds.size(), newOutlineBounds.size())
                && mustFullRepaintOnSizeChange(oldOutlineBounds, newOutlineBounds)
            {
                return true
            }

            return false
        }()

        let repaintContainer: WebCore.RenderLayerModelObject = repaintContainerArg ?? view()

        if fullRepaint {
            if newClippedOverflowRect.contains(oldClippedOverflowRect) {
                repaintUsingContainerSwift(repaintContainer, newClippedOverflowRect)
            } else if oldClippedOverflowRect.contains(newClippedOverflowRect) {
                repaintUsingContainerSwift(repaintContainer, oldClippedOverflowRect)
            } else {
                repaintUsingContainerSwift(repaintContainer, oldClippedOverflowRect)
                repaintUsingContainerSwift(repaintContainer, newClippedOverflowRect)
            }
            return true
        }

        if oldRects == newRects {
            return false
        }

        let zero = WebCore.LayoutUnit()

        let deltaLeft = newClippedOverflowRect.x() - oldClippedOverflowRect.x()
        if deltaLeft.rawValue() > 0 {
            repaintUsingContainerSwift(
                repaintContainer,
                WebCore.LayoutRect(
                    oldClippedOverflowRect.x(),
                    oldClippedOverflowRect.y(),
                    deltaLeft,
                    oldClippedOverflowRect.height()
                )
            )
        } else if deltaLeft.rawValue() < 0 {
            repaintUsingContainerSwift(
                repaintContainer,
                WebCore.LayoutRect(
                    newClippedOverflowRect.x(),
                    newClippedOverflowRect.y(),
                    WebCore.LayoutUnit() - deltaLeft,
                    newClippedOverflowRect.height()
                )
            )
        }

        let deltaRight = newClippedOverflowRect.maxX() - oldClippedOverflowRect.maxX()
        if deltaRight.rawValue() > 0 {
            repaintUsingContainerSwift(
                repaintContainer,
                WebCore.LayoutRect(
                    oldClippedOverflowRect.maxX(),
                    newClippedOverflowRect.y(),
                    deltaRight,
                    newClippedOverflowRect.height()
                )
            )
        } else if deltaRight.rawValue() < 0 {
            repaintUsingContainerSwift(
                repaintContainer,
                WebCore.LayoutRect(
                    newClippedOverflowRect.maxX(),
                    oldClippedOverflowRect.y(),
                    WebCore.LayoutUnit() - deltaRight,
                    oldClippedOverflowRect.height()
                )
            )
        }

        let deltaTop = newClippedOverflowRect.y() - oldClippedOverflowRect.y()
        if deltaTop.rawValue() > 0 {
            repaintUsingContainerSwift(
                repaintContainer,
                WebCore.LayoutRect(
                    oldClippedOverflowRect.x(),
                    oldClippedOverflowRect.y(),
                    oldClippedOverflowRect.width(),
                    deltaTop
                )
            )
        } else if deltaTop.rawValue() < 0 {
            repaintUsingContainerSwift(
                repaintContainer,
                WebCore.LayoutRect(
                    newClippedOverflowRect.x(),
                    newClippedOverflowRect.y(),
                    newClippedOverflowRect.width(),
                    WebCore.LayoutUnit() - deltaTop
                )
            )
        }

        let deltaBottom = newClippedOverflowRect.maxY() - oldClippedOverflowRect.maxY()
        if deltaBottom.rawValue() > 0 {
            repaintUsingContainerSwift(
                repaintContainer,
                WebCore.LayoutRect(
                    newClippedOverflowRect.x(),
                    oldClippedOverflowRect.maxY(),
                    newClippedOverflowRect.width(),
                    deltaBottom
                )
            )
        } else if deltaBottom.rawValue() < 0 {
            repaintUsingContainerSwift(
                repaintContainer,
                WebCore.LayoutRect(
                    oldClippedOverflowRect.x(),
                    newClippedOverflowRect.maxY(),
                    oldClippedOverflowRect.width(),
                    WebCore.LayoutUnit() - deltaBottom
                )
            )
        }

        guard haveOutlineBoundsRects, let oldOutlineBoundsRect = oldOutlineBoundsOpt,
            let newOutlineBoundsRect = newOutlineBoundsOpt,
            !layoutRectsEqual(oldOutlineBoundsRect, newOutlineBoundsRect)
        else {
            return false
        }

        // Repainting the delta of the old and new clipped overflow rects is not sufficient when the box has outlines border and shadows,
        // because a size change has to repaint those areas affected by such decorations.
        // It's not really correct to do math here with oldOutlineBoundsRect/newOutlineBoundsRect and local shadow/radius values, since
        // oldOutlineBoundsRect/newOutlineBoundsRect are in the coordinate space of the repaint container, and have been mapped through ancestor transforms.
        let metrics = repaintDecorationMetricsHelper()
        let rawWidthDelta = newOutlineBoundsRect.width() - oldOutlineBoundsRect.width()
        let rawHeightDelta = newOutlineBoundsRect.height() - oldOutlineBoundsRect.height()
        let sizeDeltaWidth = rawWidthDelta.rawValue() < 0 ? WebCore.LayoutUnit() - rawWidthDelta : rawWidthDelta
        let sizeDeltaHeight = rawHeightDelta.rawValue() < 0 ? WebCore.LayoutUnit() - rawHeightDelta : rawHeightDelta

        if sizeDeltaWidth.rawValue() != 0 {
            let outlineRightInsetExtent = metrics.outlineOffset.rawValue() < 0 ? zero - metrics.outlineOffset : zero
            // Turn negative box shadow offset into inset.
            let insetRight = layoutMin(metrics.insetShadowRight, metrics.shadowLeft)
            let boxShadowRightInsetExtent =
                insetRight.rawValue() < 0
                ? layoutMin(zero - insetRight, layoutMin(newClippedOverflowRect.width(), oldClippedOverflowRect.width()))
                : zero
            // Outline starts at the border box while box shadow starts at the padding box.
            let insetExtent = layoutMax(outlineRightInsetExtent, metrics.borderRightExtent + boxShadowRightInsetExtent)
            // Outset "content" is outside of the border box (e.g. regular outline and box shadow).
            let outsetExtent = layoutMax(metrics.outlineWidth, metrics.shadowRight)
            let decorationRightExtent = insetExtent + outsetExtent
            // Both inset and outset "decorations" are within the "outline and box shadow" box.
            let decorationLeft =
                newOutlineBoundsRect.x() + layoutMin(newOutlineBoundsRect.width(), oldOutlineBoundsRect.width())
                - decorationRightExtent
            let clippedBoundsRight = layoutMin(newClippedOverflowRect.maxX(), oldClippedOverflowRect.maxX())
            var damageExtentWithinClippedOverflow = clippedBoundsRight - decorationLeft
            if damageExtentWithinClippedOverflow.rawValue() > 0 {
                damageExtentWithinClippedOverflow = layoutMin(
                    sizeDeltaWidth + decorationRightExtent,
                    damageExtentWithinClippedOverflow
                )
                let damagedRect = WebCore.LayoutRect(
                    decorationLeft,
                    newOutlineBoundsRect.y(),
                    damageExtentWithinClippedOverflow,
                    layoutMax(newOutlineBoundsRect.height(), oldOutlineBoundsRect.height())
                )
                repaintUsingContainerSwift(repaintContainer, damagedRect)
            }
        }

        if sizeDeltaHeight.rawValue() != 0 {
            let outlineBottomInsetExtent = metrics.outlineOffset.rawValue() < 0 ? zero - metrics.outlineOffset : zero
            // Turn negative box shadow offset into inset.
            let insetBottom = layoutMin(metrics.insetShadowBottom, metrics.shadowTop)
            let boxShadowBottomInsetExtent =
                insetBottom.rawValue() < 0
                ? layoutMin(zero - insetBottom, layoutMin(newClippedOverflowRect.height(), oldClippedOverflowRect.height()))
                : zero
            // Outline starts at the border box while box shadow starts at the padding box.
            let insetExtent = layoutMax(
                outlineBottomInsetExtent,
                metrics.borderBottomExtent + boxShadowBottomInsetExtent
            )
            // Outset "content" is outside of the border box (e.g. regular outline and box shadow).
            let outsetExtent = layoutMax(metrics.outlineWidth, metrics.shadowBottom)
            let decorationBottomExtent = insetExtent + outsetExtent
            // Both inset and outset "decorations" are within the "outline and box shadow" box.
            let decorationTop =
                layoutMin(newOutlineBoundsRect.maxY(), oldOutlineBoundsRect.maxY()) - decorationBottomExtent
            let clippedBoundsBottom = layoutMin(newClippedOverflowRect.maxY(), oldClippedOverflowRect.maxY())
            var damageExtentWithinClippedOverflow = clippedBoundsBottom - decorationTop
            if damageExtentWithinClippedOverflow.rawValue() > 0 {
                damageExtentWithinClippedOverflow = layoutMin(
                    sizeDeltaHeight + decorationBottomExtent,
                    damageExtentWithinClippedOverflow
                )
                let damagedRect = WebCore.LayoutRect(
                    newOutlineBoundsRect.x(),
                    decorationTop,
                    layoutMax(newOutlineBoundsRect.width(), oldOutlineBoundsRect.width()),
                    damageExtentWithinClippedOverflow
                )
                repaintUsingContainerSwift(repaintContainer, damagedRect)
            }
        }

        return false
    }

    fileprivate func updateOutlineAutoAncestorImpl(_ hasOutlineAuto: Bool) {
        if let spanner = multiColumnSpannerIfPlaceholderHelper() {
            (spanner as WebCore.RenderObject).setHasOutlineAutoAncestor(hasOutlineAuto)
            spanner.updateOutlineAutoAncestorImpl(hasOutlineAuto)
        }

        var child = firstChild()
        while let current = child {
            if hasOutlineAuto != current.hasOutlineAutoAncestor() {
                current.setHasOutlineAutoAncestor(hasOutlineAuto)
                if let element = current.asRenderElement() {
                    if element[.Style].outlineStyle() != .Auto {
                        element.updateOutlineAutoAncestorImpl(hasOutlineAuto)
                    }
                }
            }
            child = current.nextSibling()
        }
    }

    /// C++ `RenderElement::updateOutlineAutoAncestor` implementation.
    @cxx
    @implementation
    public func updateOutlineAutoAncestor(_ hasOutlineAuto: Bool) {
        updateOutlineAutoAncestorImpl(hasOutlineAuto)
    }

    /// C++ `RenderElement::strokeBoundingBoxInLocalCoordinates` implementation.
    @cxx
    @implementation
    public func strokeBoundingBoxInLocalCoordinates() -> WebCore.FloatRect {
        // Map from SVG user space to the LBSE local coordinate system, anchored at nominalSVGLayoutLocation().
        // FIXME: RenderSVGInline returns the bounding box of its <text>, not that of the <tspan> itself.
        var boundingBox = strokeBoundingBox()
        if !document().settings().layerBasedSVGEngineEnabled() || !isSVGLayerAwareDescendantRenderer() {
            return boundingBox
        }
        let nominal = svgTextOrLayerNominalLocationHelper()
        boundingBox.moveBy(WebCore.FloatPoint(-nominal.x(), -nominal.y()))
        return boundingBox
    }

    private func computeLeadingCorner() -> WebCore.RenderElement.AnchorPointResult {
        if isSVGRenderer() {
            let corner = localToAbsoluteStrokeBoundingBoxHelper().minXMinYCorner()
            return WebCore.RenderElement.AnchorPointResult(point: corner, insideFixed: false, found: true)
        }

        if !isInline() || isBlockLevelReplacedOrAtomicInline() {
            return localToAbsolutePointWithFixedHelper(self, WebCore.FloatPoint())
        }

        // find the next text/image child, to get a position
        var current: WebCore.RenderObject? = self
        while let o = current {
            let previous = o
            if let child = o.firstChildSlow() {
                current = child
            } else if let sibling = o.nextSibling() {
                current = sibling
            } else {
                var walk: WebCore.RenderObject? = o
                var next: WebCore.RenderObject? = nil
                while next == nil, let parent = walk.flatMap(parentRendererOfRenderObject) {
                    walk = parent
                    next = (parent as WebCore.RenderObject).nextSibling()
                }
                current = next
                if current == nil {
                    break
                }
            }

            guard let target = current else {
                break
            }
            if !target.isInline() || target.isBlockLevelReplacedOrAtomicInline() {
                return localToAbsolutePointWithFixedHelper(target, WebCore.FloatPoint())
            }

            if isNodeEqualToElementHelper(previous) && target.isRenderText() && !textHasLeftmostTextBoxHelper(target) {
                // do nothing - skip unrendered whitespace that is a child or next sibling of the anchor
            } else if target.isRenderText() || target.isBlockLevelReplacedOrAtomicInline() {
                var point = WebCore.FloatPoint()
                if target.isRenderText() {
                    // Use the text's own bounding box rather than the line box top, so that an inline
                    // element sharing a tall line (e.g. with a large image) scrolls to its actual
                    // position. This mirrors getTrailingCorner()'s use of linesBoundingBox().
                    if textHasLeftmostTextBoxHelper(target) {
                        let loc = textLinesBoundingBoxHelper(target).location()
                        point.moveBy(WebCore.FloatPoint(loc.x().toFloat(), loc.y().toFloat()))
                    }
                } else if let box = target.asRenderBox() {
                    let loc = box.location()
                    point.moveBy(WebCore.FloatPoint(loc.x().toFloat(), loc.y().toFloat()))
                }
                if let container = target.container() {
                    return localToAbsolutePointWithFixedHelper(container, point)
                }
                return WebCore.RenderElement.AnchorPointResult(point: point, insideFixed: false, found: true)
            }
        }

        // If the target doesn't have any children or siblings that could be used to calculate the scroll position, we must be
        // at the end of the document. Scroll to the bottom. FIXME: who said anything about scrolling?
        if current == nil, let frameView = document().view() {
            return WebCore.RenderElement.AnchorPointResult(
                point: WebCore.FloatPoint(0, Float(frameView.contentsHeight())),
                insideFixed: false,
                found: true
            )
        }
        return WebCore.RenderElement.AnchorPointResult(point: WebCore.FloatPoint(), insideFixed: false, found: false)
    }

    private func computeTrailingCorner() -> WebCore.RenderElement.AnchorPointResult {
        if isSVGRenderer() {
            let corner = localToAbsoluteStrokeBoundingBoxHelper().maxXMaxYCorner()
            return WebCore.RenderElement.AnchorPointResult(point: corner, insideFixed: false, found: true)
        }

        if !isInline() || isBlockLevelReplacedOrAtomicInline() {
            let size = asRenderBox()?.borderBoxSize() ?? WebCore.LayoutSize()
            return localToAbsolutePointWithFixedHelper(
                self,
                WebCore.FloatPoint(size.width().toFloat(), size.height().toFloat())
            )
        }

        // find the last text/image child, to get a position
        var current: WebCore.RenderObject? = self
        while let o = current {
            if let child = o.lastChildSlow() {
                current = child
            } else if let sibling = o.previousSibling() {
                current = sibling
            } else {
                var walk: WebCore.RenderObject? = o
                var prev: WebCore.RenderObject? = nil
                while prev == nil {
                    guard let parent = walk.flatMap(parentRendererOfRenderObject) else {
                        return WebCore.RenderElement.AnchorPointResult(
                            point: WebCore.FloatPoint(),
                            insideFixed: false,
                            found: false
                        )
                    }
                    walk = parent
                    prev = (parent as WebCore.RenderObject).previousSibling()
                }
                current = prev
            }

            guard let target = current else {
                break
            }
            if target.isRenderText() || target.isBlockLevelReplacedOrAtomicInline() {
                var point = WebCore.FloatPoint()
                if target.isRenderText() {
                    let linesBox = textLinesBoundingBoxHelper(target)
                    let zero = WebCore.LayoutUnit()
                    if linesBox.maxX() == zero && linesBox.maxY() == zero {
                        continue
                    }
                    let corner = linesBox.maxXMaxYCorner()
                    point.moveBy(WebCore.FloatPoint(corner.x().toFloat(), corner.y().toFloat()))
                    if let container = target.container() {
                        return localToAbsolutePointWithFixedHelper(container, point)
                    }
                    return WebCore.RenderElement.AnchorPointResult(point: point, insideFixed: false, found: true)
                }
                // Like the leading corner, map from the box itself, whose location may not be in the coordinate space of its container (e.g. an
                // out-of-flow box positioned relative to an inline box).
                let size = target.asRenderBox()?.borderBoxSize() ?? WebCore.LayoutSize()
                return localToAbsolutePointWithFixedHelper(
                    target,
                    WebCore.FloatPoint(size.width().toFloat(), size.height().toFloat())
                )
            }
        }
        return WebCore.RenderElement.AnchorPointResult(point: WebCore.FloatPoint(), insideFixed: false, found: true)
    }

    fileprivate func absoluteAnchorRectBodyImpl() -> WebCore.RenderElement.AnchorRectResult {
        let leadingResult = computeLeadingCorner()
        let trailingResult = computeTrailingCorner()
        let leading = leadingResult.point
        let trailing = trailingResult.point

        var upperLeft = leading
        var lowerRight = trailing

        // Vertical writing modes might mean the leading point is not in the top left
        if !isInline() || isBlockLevelReplacedOrAtomicInline() {
            upperLeft = WebCore.FloatPoint(min(leading.x(), trailing.x()), min(leading.y(), trailing.y()))
            lowerRight = WebCore.FloatPoint(max(leading.x(), trailing.x()), max(leading.y(), trailing.y()))
        }

        let expanded = lowerRight.expandedTo(upperLeft)
        let rect = WebCore.enclosingLayoutRect(
            WebCore.FloatRect(
                upperLeft,
                WebCore.FloatSize(expanded.x() - upperLeft.x(), expanded.y() - upperLeft.y())
            )
        )
        return WebCore.RenderElement.AnchorRectResult(rect: rect, insideFixed: leadingResult.insideFixed)
    }

    /// C++ `RenderElement::absoluteAnchorRectBody` implementation.
    @cxx
    @implementation
    public func absoluteAnchorRectBody() -> WebCore.RenderElement.AnchorRectResult {
        absoluteAnchorRectBodyImpl()
    }

    /// C++ `RenderElement::referenceBoxRect` implementation.
    @cxx
    @implementation
    public func referenceBoxRect(_ boxType: WebCore.CSSBoxType) -> WebCore.FloatRect {
        // CSS box model code is implemented in RenderBox::referenceBoxRect().
        // For the legacy SVG engine, RenderElement is the only class that's
        // present in the ancestor chain of all SVG renderers. In LBSE the
        // common class is RenderLayerModelObject. Once the legacy SVG engine
        // is removed this function should be moved to RenderLayerModelObject.
        // As this method is used by both SVG engines, we need to place it
        // here in RenderElement, as temporary solution.
        if !isSVGElementOrSVGViewportContainerHelper() {
            return WebCore.FloatRect()
        }

        func alignReferenceBox(_ input: WebCore.FloatRect) -> WebCore.FloatRect {
            // The CSS borderBoxRect() is defined to start at an origin of (0, 0).
            // A possible shift of a CSS box (e.g. due to non-static position + top/left properties)
            // does not effect the borderBoxRect() location. The location information
            // is propagated upon paint time, e.g. via 'paintOffset' when calling RenderObject::paint(),
            // or by altering the RenderLayer TransformationMatrix to include the 'offsetFromAncestor'
            // right in the transformation matrix, when CSS transformations are present (see RenderLayer
            // paintLayerByApplyingTransform() for details).
            //
            // To mimic the expectation for SVG, 'fill-box' must behave the same: if we'd include
            // the 'referenceBox' location in the returned rect, we'd apply the (x, y) location
            // information for the SVG renderer twice. We would shift the 'transform-origin' by (x, y)
            // and at the same time alter the CTM in RenderLayer::paintLayerByApplyingTransform() by
            // including a translation to the enclosing transformed ancestor ('offsetFromAncestor').
            // Avoid that, and move by -nominalSVGLayoutLocation().
            var referenceBox = input
            if isSVGLayerAwareRenderer() && !isRenderSVGRoot() && document().settings().layerBasedSVGEngineEnabled(),
                let modelObject = asRenderLayerModelObject()
            {
                let loc = modelObject.nominalSVGLayoutLocation()
                referenceBox.moveBy(WebCore.FloatPoint(-loc.x().toFloat(), -loc.y().toFloat()))
            }
            return referenceBox
        }

        switch boxType {
        case .ContentBox, .PaddingBox, .FillBox:
            return alignReferenceBox(objectBoundingBox())
        case .BoxMissing, .BorderBox, .HalfBorderBox, .MarginBox, .StrokeBox:
            return alignReferenceBox(strokeBoundingBox())
        case .ViewBox:
            return alignReferenceBox(WebCore.FloatRect(WebCore.FloatPoint(), determineSVGViewportSizeHelper()))
        @unknown default:
            assertionFailure()
            return WebCore.FloatRect()
        }
    }
}

// MARK: - Stage 4 Private Style & Traversal Helpers

private enum AutosizingHeightKind {
    case fixed
    case overflow
    case flexible
}

@inline(always)
private func rendererHasBackground(_ renderer: WebCore.RenderElement?) -> Bool {
    renderer?.hasBackground() ?? false
}

@inline(always)
private func isLayoutStyleDiff(_ diff: WebCore.Style.Difference) -> Bool {
    switch diff.result {
    case .Equal, .Repaint, .RepaintIfText, .RepaintLayer, .NewStyle:
        return false
    case .Overflow, .RecompositeLayer:
        return diff.contextSensitiveProperties.contains(.Transform)
    case .LayoutOutOfFlowMovementOnly, .OverflowAndOutOfFlowMovement, .Layout:
        return true
    @unknown default:
        return false
    }
}

private func nextInInlineWalker(
    root: WebCore.RenderElement,
    current: WebCore.RenderObject
) -> WebCore.RenderObject? {
    if current.isInlineBox(), let first = current.asRenderElement()?.firstChild() {
        return first
    }
    var node: WebCore.RenderObject? = current
    while let candidate = node, !WebCore.RenderObject.isSameRenderer(candidate, root) {
        if let sibling = candidate.nextSibling() {
            return sibling
        }
        node = candidate.parent()
    }
    return nil
}

private func nextDescendant(
    of root: WebCore.RenderObject,
    after current: WebCore.RenderObject
) -> WebCore.RenderObject? {
    if let first = current.asRenderElement()?.firstChild() {
        return first
    }
    var walk: WebCore.RenderObject? = current
    while let node = walk, !WebCore.RenderObject.isSameRenderer(node, root) {
        if let sibling = node.nextSibling() {
            return sibling
        }
        walk = node.parent()
    }
    return nil
}

private func forEachDescendant(
    of root: WebCore.RenderElement,
    _ body: (WebCore.RenderObject) -> Void
) {
    var current = root.firstChild()
    while let node = current {
        body(node)
        current = nextDescendant(of: root, after: node)
    }
}

private func findNearestScrollAnchoringAncestor(
    for renderer: WebCore.RenderElement
) -> WebCore.RenderLayerModelObject? {
    // At this point we can't find the appropriate enclosing ScrollAnchoringController, because we haven't done layout.
    // We will, however, have created a ScrollAnchoringController for potentially scrollable ancestors, so store
    // the bit there. It will be propagated later. FIXME: Propagation not implemented yet.
    // Note that this doesn't do a containing block walk; the spec talks about "element within the scrollable element".
    var ancestor = parentRendererOfRenderObject(renderer)
    while let current = ancestor {
        if current.hasLayer(),
            let modelObject = current.asRenderLayerModelObject(),
            modelObject.layer()?.scrollableArea() != nil
        {
            return modelObject
        }
        ancestor = parentRendererOfRenderObject(current)
    }
    return nil
}

private enum RequiredPreStyleChangeRepaint {
    case none
    case rendererOnly
    case rendererAndDescendantsRenderersWithLayers
}

// MARK: - RenderElement Stage 4 Implementation

extension WebCore.RenderElement {
    private static func includeNonFixedHeight(_ renderer: WebCore.RenderObject) -> AutosizingHeightKind {
        if let resolvedHeight = resolvedFixedStyleHeightForAutosizingForSwift(renderer).value {
            if let block = renderer.asRenderBlock() {
                // For fixed height styles, if the overflow size of the element spills out of the specified
                // height, assume we can apply text auto-sizing.
                if block.effectiveOverflowY() == .Visible
                    && WebCore.LayoutUnit(Double(resolvedHeight)).rawValue() < block.layoutOverflowRect().maxY().rawValue()
                {
                    return .overflow
                }
            }
            return .fixed
        }
        return .flexible
    }

    private static func traverseNextForTextAutosizing(
        from start: WebCore.RenderObject,
        stayWithin: WebCore.RenderObject,
        currentDepth: inout Int,
        newFixedDepth: inout Int
    ) -> WebCore.RenderObject? {
        var child = start.firstChildSlow()
        while let current = child {
            let overflowType = includeNonFixedHeight(current)
            if overflowType != .fixed {
                currentDepth += 1
                if overflowType == .overflow {
                    newFixedDepth = currentDepth
                }
                assert(current.isDescendantOf(stayWithin))
                return current
            }
            child = current.nextSibling()
        }

        if WebCore.RenderObject.isSameRenderer(start, stayWithin) {
            return nil
        }

        var node: WebCore.RenderObject? = start
        while let current = node {
            var walk: WebCore.RenderObject? = current
            while let candidate = walk,
                candidate.nextSibling() == nil,
                !WebCore.RenderObject.isSameRenderer(candidate.parent(), stayWithin)
            {
                walk = candidate.parent()
                currentDepth -= 1
            }
            guard let candidate = walk else {
                return nil
            }

            var sibling = candidate.nextSibling()
            while let next = sibling {
                let overflowType = includeNonFixedHeight(next)
                if overflowType != .fixed {
                    if overflowType == .overflow {
                        newFixedDepth = currentDepth
                    }
                    assert(candidate.nextSibling().map { $0.isDescendantOf(stayWithin) } ?? true)
                    return next
                }
                sibling = next.nextSibling()
            }

            guard !WebCore.RenderObject.isSameRenderer(candidate.parent(), stayWithin) else {
                return nil
            }
            node = candidate.parent()
            currentDepth -= 1
        }
        return nil
    }

    fileprivate func hasNonWhitespaceTextContent() -> Bool {
        if !childrenInline() {
            return false
        }

        if let blockContainer = asRenderBlockFlow() {
            var current = blockContainer.firstChild()
            while let node = current {
                if let textRenderer = node.asRenderText(), !textRenderer.containsOnlyCollapsibleWhitespace() {
                    return true
                }
                current = nextInInlineWalker(root: blockContainer, current: node)
            }
            return false
        }

        var child = firstChild()
        while let current = child {
            if let textRenderer = current.asRenderText(), !textRenderer.containsOnlyCollapsibleWhitespace() {
                return true
            }
            child = current.nextSibling()
        }
        return false
    }

    private func computeRequiredRepaintBeforeStyleChange(
        _ diff: WebCore.Style.Difference,
        _ info: WebCore.RenderElement.RepaintBeforeStyleChangeInfo
    ) -> RequiredPreStyleChangeRepaint {
        guard let parentRenderer = parentRendererOfRenderObject(self) else {
            // Can't resolve absolute coordinates.
            return .none
        }

        if isRenderLayerModelObject() && hasLayer() {
            if diff.result == .RepaintLayer {
                return .rendererAndDescendantsRenderersWithLayers
            }

            if diff.result == .Layout || diff.result == .Overflow {
                // Certain style changes require layer repaint, since the layer could end up being destroyed.
                if info.layerMayGetDestroyed {
                    return .rendererAndDescendantsRenderersWithLayers
                }
            }
        }

        if shouldRepaintForStyleDifferenceImpl(diff) {
            return .rendererOnly
        }

        if diff.result == .Overflow && !diff.contextSensitiveProperties.contains(.Transform) {
            return .rendererOnly
        }

        if info.outlineSizeDecreased {
            return .rendererOnly
        }

        if let modelObject = asRenderLayerModelObject() {
            // If we don't have a layer yet, but we are going to get one because of transform or opacity, then we need to repaint the old position of the object.
            if !modelObject.hasLayer() && info.willHaveLayer {
                return .rendererOnly
            }
        }

        // Note that RenderObject::setNeedsLayout issues setLayerNeedsFullRepaint on renderers with layers.
        if isRenderBox() {
            if info.oldPositionWasStaticAndChanged {
                assert(diff.result == .Layout)
                return .rendererOnly
            }

            if info.willBecomeHiddenSkippedContent {
                assert(diff.result == .Layout)
                return .rendererOnly
            }
        }

        if diff.result.rawValue > WebCore.Style.DifferenceResult.RepaintLayer.rawValue && info.visibilityChanged {
            if let enclosing = enclosingLayer() {
                let rendererWillBeHidden = !info.newVisibilityIsVisible
                let isLayerRenderer = WebCore.RenderObject.isSameRenderer(self, enclosing.renderer())
                if rendererWillBeHidden && enclosing.hasVisibleContent()
                    && (isLayerRenderer
                        || !(!enclosing.renderer().isForceHiddenByLineClamp()
                            && !enclosing.renderer()[.Style].isForceHidden()
                            && enclosing.renderer()[.Style].visibility() == .Visible))
                {
                    return .rendererOnly
                }
            }
        }

        if diff.result == .Layout && parentRenderer.writingMode().isBlockFlipped() {
            // FIXME: Repaint during (after) layout is currently broken for flipped writing modes in block direction (mostly affecting vertical-rl) (see webkit.org/b/70762)
            // This repaint call here ensures we invalidate at least the current rect which should cover the non-moving type of cases.
            return .rendererOnly
        }

        return .none
    }

    fileprivate func repaintBeforeStyleChangeImpl(
        _ diff: WebCore.Style.Difference,
        _ info: WebCore.RenderElement.RepaintBeforeStyleChangeInfo
    ) -> Bool {
        let required = computeRequiredRepaintBeforeStyleChange(diff, info)

        if required == .rendererAndDescendantsRenderersWithLayers {
            assert(hasLayer())
            asRenderLayerModelObject()?.layer()?.repaintIncludingDescendants()
            return true
        }

        if required == .rendererOnly {
            if (self as WebCore.RenderObject).isOutOfFlowPositioned(),
                let layer = asRenderLayerModelObject()?.layer(),
                layer.isSelfPaintingLayer()
            {
                if info.oldVisibilityWasHidden {
                    // Repaint on hidden renderer is a no-op.
                    return false
                }
                if let cachedRect = layer.cachedClippedOverflowRect().value {
                    repaintUsingContainerSwift(containerForRepaintSwift().renderer, cachedRect)
                    return true
                }
            }
            repaint()
            return true
        }

        return false
    }

    /// C++ `RenderElement::repaintBeforeStyleChangeSwift` implementation.
    @cxx
    @implementation
    public func repaintBeforeStyleChangeSwift(
        _ diff: WebCore.Style.Difference,
        _ info: WebCore.RenderElement.RepaintBeforeStyleChangeInfo
    ) -> Bool {
        repaintBeforeStyleChangeImpl(diff, info)
    }

    private func invalidateEnclosingFragmentedFlowInfoIfNeeded(_ info: WebCore.RenderElement.StyleWillChangeInfo) {
        if fragmentedFlowState() == .NotInsideFlow {
            return
        }
        assert(locateEnclosingFragmentedFlow() != nil)
        if !info.positionChanged {
            return
        }
        let newContainingBlock = WebCore.RenderObject.containingBlockForPositionType(info.newPosition, self)
        let currentContainingBlock = containingBlock()
        assert(currentContainingBlock != nil && newContainingBlock != nil)
        guard let newContainingBlock,
            !WebCore.RenderObject.isSameRenderer(currentContainingBlock, newContainingBlock)
        else {
            return
        }
        if let enclosingFlow = locateEnclosingFragmentedFlow(),
            !(newContainingBlock as WebCore.RenderObject).isDescendantOf(enclosingFlow)
        {
            enclosingFlow.removeFlowChildInfo(self)
        }
    }

    fileprivate func styleWillChangeImpl(
        _ diff: WebCore.Style.Difference,
        _ info: WebCore.RenderElement.StyleWillChangeInfo
    ) {
        assert(info.allowsUserInstalledFonts)

        if info.hasOldStyle {
            // If our z-index changes value or our visibility changes,
            // we need to dirty our stacking context's z-order list.
            if info.visibilityChanged {
                document().invalidateRenderingDependentRegions()
            }

            if info.visibilityChanged || info.inertChanged {
                notifyAXObjectCacheInertOrVisibilityChangeForSwift()
            }

            // Keep layer hierarchy visibility bits up to date if visibility or skipped content state changes.
            if info.visibilityOnlyChanged {
                enclosingLayer()?.dirtyVisibleContentStatusIncludingAncestors()
            }

            if info.usedContentVisibilityChanged {
                enclosingLayer()?.dirtyVisibleContentStatus()
            }

            if info.needsEventRegionInvalidation {
                // Usually the event region gets updated as a result of paint invalidation. Here we need to request an update explicitly.
                enclosingLayer()?.invalidateEventRegion(.Style)
            }

            let selfObject = self as WebCore.RenderObject
            if selfObject.isFloating() && info.floatingChanged {
                // For changes in float styles, we need to conceivably remove ourselves
                // from the floating objects list.
                asRenderBox()?.removeFloatingOrOutOfFlowChildFromBlockLists()
            } else if selfObject.isOutOfFlowPositioned() && info.positionChanged {
                // For changes in positioning styles, we need to conceivably remove ourselves
                // from the positioned objects list.
                asRenderBox()?.removeFloatingOrOutOfFlowChildFromBlockLists()
            }

            invalidateEnclosingFragmentedFlowInfoIfNeeded(info)

            // reset style flags
            if diff.result == .Layout || diff.result == .LayoutOutOfFlowMovementOnly {
                selfObject.setFloating(false)
                selfObject.clearPositionedState()
            }

            selfObject.setHorizontalWritingMode(true)
            selfObject.setHasVisibleBoxDecorations(false)
            selfObject.setHasNonVisibleOverflow(false)
            selfObject.setHasTransformRelatedProperty(false)
            selfObject.setHasReflection(false)
        }

        if info.hadOutline != info.hasOutline {
            if info.hasOutline {
                view().incrementRendersWithOutline()
            } else {
                view().decrementRendersWithOutline()
            }
        }

        if info.hadNamedPage != info.hasNamedPage {
            updateNamedPageRendererCountForSwift(info.hasNamedPage)
        }

        if info.hadPixelMovingFilter != info.hasPixelMovingFilter {
            if info.hasPixelMovingFilter {
                view().incrementRenderersWithPixelMovingFilter()
            } else {
                view().decrementRenderersWithPixelMovingFilter()
            }
        }

        var newStyleSlowScroll = false
        if info.hasFixedBackgroundImage && !document().settings().fixedBackgroundsPaintRelativeToDocument() {
            newStyleSlowScroll = true
            let drawsRootBackground =
                isDocumentElementRenderer()
                || (isBody() && !rendererHasBackground(document().documentElement()?.renderer()))
            if drawsRootBackground && info.hasEntirelyFixedBackground
                && view().compositor().supportsFixedRootBackgroundCompositing()
            {
                newStyleSlowScroll = false
            }
        }

        let frameView = view().frameView()
        if frameView.hasSlowRepaintObject(self) {
            if !newStyleSlowScroll {
                frameView.removeSlowRepaintObject(self)
            }
        } else if newStyleSlowScroll {
            frameView.addSlowRepaintObject(self)
        }

        if isDocumentElementRenderer() || isBody() {
            frameView.updateExtendBackgroundIfNecessary()
        }
    }

    /// C++ `RenderElement::styleWillChangeSwift` implementation.
    @cxx
    @implementation
    public func styleWillChangeSwift(
        _ diff: WebCore.Style.Difference,
        _ info: WebCore.RenderElement.StyleWillChangeInfo
    ) {
        styleWillChangeImpl(diff, info)
    }

    fileprivate func styleDidChangeImpl(
        _ diff: WebCore.Style.Difference,
        _ info: WebCore.RenderElement.StyleDidChangeInfo
    ) {
        if diff.result.rawValue >= WebCore.Style.DifferenceResult.Repaint.rawValue {
            updateReferencedSVGResources()
            if info.hasOldStyle && diff.result.rawValue <= WebCore.Style.DifferenceResult.RepaintLayer.rawValue {
                repaintClientsOfReferencedSVGResourcesImpl()
            }
        }

        if parentRendererOfRenderObject(self) == nil {
            return
        }

        // When effective style containment changes, quote and counter scoping
        // boundaries change, so all quotes and the counter tree need to be recalculated.
        if info.hasOldStyle && element() != nil {
            if info.oldAppliesStyleContainment != shouldApplyStyleContainment() {
                view().setHasQuotesNeedingUpdate(true)
                view().setHasCounterTreeNeedingUpdate(true)
            }
        }

        if diff.result == .Layout || diff.result == .Overflow {
            // If the object already needs layout, then setNeedsLayout won't do
            // any work. But if the containing block has changed, then we may need
            // to mark the new containing blocks for layout. The change that can
            // directly affect the containing block of this object is a change to
            // the position style.
            if needsLayout() && info.positionChanged {
                scheduleLayoutHelper(markContainingBlocksForLayoutHelper())
            }
        }

        setNeedsLayoutForStyleDifferenceImpl(diff, info.requiresLayerRepaintForOutOfFlowMovement)

        // In paginated layout, descendants with page auto use this page value, and their break points are checked when their parent lays out.
        if info.pageNameChanged && document().paginated() {
            forEachDescendant(of: self) { descendant in
                if let box = descendant.asRenderBox() {
                    box.setNeedsLayout(.OnlyThis)
                }
            }
        }

        if (self as WebCore.RenderObject).isOutOfFlowPositioned() && info.originalDisplayIsBlockTypeChanged {
            if let ancestor = WebCore.RenderObject.containingBlockForPositionType(.Static, self) {
                ancestor.setNeedsLayout(.ContainingBlockChain)
                ancestor.setOutOfFlowChildNeedsStaticPositionLayoutImpl()
            }
        }

        // Don't check for repaint here; we need to wait until the layer has been
        // updated by subclasses before we know if we have to repaint (in setStyle()).
        if info.cursorChanged {
            scheduleCursorUpdateIfNeededForSwift()
        }

        let hasOutlineAuto = self[.Style].outlineStyle() == .Auto
        if hasOutlineAuto != info.hadOutlineAuto {
            updateOutlineAutoAncestorImpl(hasOutlineAuto)
            let outlineSize = hasOutlineAuto ? usedStyleOutlineSize() : info.oldEffectiveOutlineSize
            issueRepaintForOutlineAutoImpl(outlineSize)
        }

        if document().settings().cssScrollAnchoringEnabled() && isLayoutStyleDiff(diff) && info.scrollAnchoringSuppressionChanged {
            // https://drafts.csswg.org/css-scroll-anchoring/#suppression-triggers
            // Any change to the computed value of the position property...
            if info.outOfFlowPositionChanged {
                notifyScrollAnchoringControllerForSwift(findNearestScrollAnchoringAncestor(for: self))
            }

            logScrollAnchoringSuppressionStyleChangeForSwift()
            setScrollAnchoringSuppressionStyleChanged(true)
        }
    }

    /// C++ `RenderElement::styleDidChangeSwift` implementation.
    @cxx
    @implementation
    public func styleDidChangeSwift(
        _ diff: WebCore.Style.Difference,
        _ info: WebCore.RenderElement.StyleDidChangeInfo
    ) {
        styleDidChangeImpl(diff, info)
    }

    fileprivate func setNeedsOutOfFlowMovementLayoutImpl(_ requiresLayerRepaint: Bool) {
        assert(!isSetNeedsLayoutForbiddenHelper())
        if needsOutOfFlowMovementLayout() {
            return
        }
        willInvalidateLayoutForInspector()
        setNeedsOutOfFlowMovementLayoutBit(true)
        scheduleLayoutHelper(markContainingBlocksForLayoutHelper())
        if hasLayer() {
            if requiresLayerRepaint {
                setLayerNeedsFullRepaintHelper()
            } else {
                setLayerNeedsFullRepaintForOutOfFlowMovementLayout()
            }
        }
    }

    /// C++ `RenderElement::setNeedsOutOfFlowMovementLayoutSwift` implementation.
    @cxx
    @implementation
    public func setNeedsOutOfFlowMovementLayoutSwift(_ requiresLayerRepaint: Bool) {
        setNeedsOutOfFlowMovementLayoutImpl(requiresLayerRepaint)
    }

    fileprivate func clearChildNeedsLayoutImpl() {
        setNormalChildNeedsLayoutBit(false)
        setOutOfFlowChildNeedsLayoutBit(false)
        setNeedsSimplifiedNormalFlowLayoutBitHelper(false)
        setNeedsOutOfFlowMovementLayoutBit(false)
        setOutOfFlowChildNeedsStaticPositionLayoutBitHelper(false)
    }

    /// C++ `RenderElement::clearChildNeedsLayout` implementation.
    @cxx
    @implementation
    public func clearChildNeedsLayout() {
        clearChildNeedsLayoutImpl()
    }

    fileprivate func setNeedsLayoutForStyleDifferenceImpl(
        _ diff: WebCore.Style.Difference,
        _ requiresLayerRepaint: Bool
    ) {
        if diff.result == .Layout {
            setNeedsLayoutAndInvalidateContentLogicalWidths()
        } else if diff.result == .LayoutOutOfFlowMovementOnly {
            setNeedsOutOfFlowMovementLayoutImpl(requiresLayerRepaint)
        } else if diff.result == .OverflowAndOutOfFlowMovement {
            setNeedsOutOfFlowMovementLayoutImpl(requiresLayerRepaint)
            setNeedsLayoutForOverflowChangeImpl()
        } else if diff.result == .Overflow {
            setNeedsLayoutForOverflowChangeImpl()
        } else if diff.result.rawValue < WebCore.Style.DifferenceResult.LayoutOutOfFlowMovementOnly.rawValue
            && diff.contextSensitiveProperties.contains(.Transform)
        {
            setContainingBlockNeedsLayoutForOverflowChangeImpl()
        }
    }

    /// C++ `RenderElement::setNeedsLayoutForStyleDifferenceSwift` implementation.
    @cxx
    @implementation
    public func setNeedsLayoutForStyleDifferenceSwift(
        _ diff: WebCore.Style.Difference,
        _ requiresLayerRepaint: Bool
    ) {
        setNeedsLayoutForStyleDifferenceImpl(diff, requiresLayerRepaint)
    }

    @inline(always)
    private func paintSinglePhase(
        _ phase: WebCore.PaintPhase,
        _ paintInfo: WebCore.PaintInfoView,
        _ childPoint: WebCore.LayoutPoint
    ) {
        paintInfo.setPhase(phase)
        paintWithViewForSwift(paintInfo, childPoint)
    }

    internal func paintAsInlineBlockImpl(
        _ paintInfo: WebCore.PaintInfoView,
        _ childPoint: WebCore.LayoutPoint
    ) {
        // Paint all phases atomically, as though the element established its own stacking context.
        // (See Appendix E.2, section 6.4 on inline block/table/replaced elements in the CSS2.1 specification.)
        // This is also used by other elements (e.g. flex items and grid items).
        let currentPhase = paintInfo.phase()
        let paintPhaseToUse: WebCore.PaintPhase = isExcludedAndPlacedInBorder() ? currentPhase : .Foreground
        let paintsAllPhasesAtomically =
            currentPhase == .Selection
            || currentPhase == .TextClip
            || currentPhase == .EventRegion
            || currentPhase == .Accessibility
            || WebCore.RenderElement.isAXCustomColorPaintPhaseForSwift(currentPhase)
        if paintsAllPhasesAtomically {
            paintWithViewForSwift(paintInfo, childPoint)
        } else if currentPhase == paintPhaseToUse {
            paintSinglePhase(.BlockBackground, paintInfo, childPoint)
            paintSinglePhase(.ChildBlockBackgrounds, paintInfo, childPoint)
            paintSinglePhase(.Float, paintInfo, childPoint)
            paintSinglePhase(.Foreground, paintInfo, childPoint)
            paintSinglePhase(.Outline, paintInfo, childPoint)

            // Reset |paintInfo| to the original phase.
            paintInfo.setPhase(paintPhaseToUse)
        }
    }

    /// C++ `RenderElement::paintAsInlineBlockSwift` implementation.
    @cxx
    @implementation
    public func paintAsInlineBlockSwift(
        _ paintInfo: WebCore.PaintInfoView,
        _ childPoint: WebCore.LayoutPoint
    ) {
        paintAsInlineBlockImpl(paintInfo, childPoint)
    }

    fileprivate func computeFilterOutsetsImpl() -> WebCore.IntBoxExtent {
        if !hasFilter() {
            return WebCore.IntBoxExtent()
        }

        if let outsets = calculateStyleFilterOutsetsForSwift().value {
            return outsets
        }

        // FIXME: Need to compute outsets for reference filters: webkit.org/b/237538.
        return WebCore.IntBoxExtent()
    }

    /// C++ `RenderElement::computeFilterOutsets` implementation.
    @cxx
    @implementation
    public func computeFilterOutsets() -> WebCore.IntBoxExtent {
        computeFilterOutsetsImpl()
    }

    fileprivate func borderImageIsLoadedAndCanBeRenderedImpl() -> Bool {
        assert(self[.Style].borderHasBorder())
        return borderImageCanRenderAndIsLoadedForSwift()
    }

    /// C++ `RenderElement::borderImageIsLoadedAndCanBeRendered` implementation.
    @cxx
    @implementation
    public func borderImageIsLoadedAndCanBeRendered() -> Bool {
        borderImageIsLoadedAndCanBeRenderedImpl()
    }

    fileprivate func allowsAnimationImpl() -> Bool {
        if let imageAllowed = htmlImageElementAllowsAnimationForSwift().value {
            return imageAllowed
        }
        return page().imageAnimationEnabled()
    }

    /// C++ `RenderElement::allowsAnimation` implementation.
    @cxx
    @implementation
    override public func allowsAnimation() -> Bool {
        allowsAnimationImpl()
    }

    fileprivate func selectionBackgroundColorImpl() -> WebCore.Color {
        if self[.Style].usedUserSelect() == .None {
            return WebCore.Color()
        }

        let colorOptions = styleColorOptions(.Rendering)

        if selectionShouldShowBlockCursorAndIsCaretForSwift() {
            return transformSelectionBackgroundColorForSwift(.init(), colorOptions)
        }

        var pseudoStyleCandidate: WebCore.RenderElement? = self
        if (self as WebCore.RenderObject).isAnonymous() {
            pseudoStyleCandidate = firstNonAnonymousAncestor()
        }

        if let candidate = pseudoStyleCandidate,
            let authorColor = candidate.authorSelectionBackgroundColorForSwift().value
        {
            return transformSelectionBackgroundColorForSwift(.init(authorColor), colorOptions)
        }

        return selectionBackgroundColorForSwift(frameSelectionIsFocusedAndActiveForSwift(), colorOptions)
    }

    /// C++ `RenderElement::selectionBackgroundColor` implementation.
    @cxx
    @implementation
    public func selectionBackgroundColor() -> WebCore.Color {
        selectionBackgroundColorImpl()
    }

    fileprivate func absoluteAnchorRectWithScrollMarginImpl() -> WebCore.RenderElement.MarginRectResult {
        let anchorResult = absoluteAnchorRectBodyImpl()
        let anchorRect = anchorResult.rect

        if scrollMarginBoxIsZeroForSwift() {
            return WebCore.RenderElement.MarginRectResult(
                marginRect: anchorRect,
                anchorRect: anchorRect,
                insideFixed: anchorResult.insideFixed
            )
        }

        // The scroll snap specification says that the scroll-margin should be applied in the
        // coordinate system of the scroll container and applied to the rectangular bounding
        // box of the transformed border box of the target element.
        // See https://www.w3.org/TR/css-scroll-snap-1/#scroll-margin.
        var marginRect = anchorRect
        marginRect.expand(scrollMarginExtentForRectForSwift(anchorRect))
        return WebCore.RenderElement.MarginRectResult(
            marginRect: marginRect,
            anchorRect: anchorRect,
            insideFixed: anchorResult.insideFixed
        )
    }

    /// C++ `RenderElement::absoluteAnchorRectWithScrollMarginBody` implementation.
    @cxx
    @implementation
    public func absoluteAnchorRectWithScrollMarginBody() -> WebCore.RenderElement.MarginRectResult {
        absoluteAnchorRectWithScrollMarginImpl()
    }

    internal func paintOutlineImpl(
        _ paintInfo: WebCore.PaintInfoView,
        _ paintRect: WebCore.LayoutRect
    ) {
        if paintInfo.paintingDisabled() {
            return
        }

        if !hasOutline() {
            return
        }

        paintOutlineWithOutlinePainterForSwift(paintInfo, paintRect)
    }

    /// C++ `RenderElement::paintOutlineSwift` implementation.
    @cxx
    @implementation
    public func paintOutlineSwift(
        _ paintInfo: WebCore.PaintInfoView,
        _ paintRect: WebCore.LayoutRect
    ) {
        paintOutlineImpl(paintInfo, paintRect)
    }

    fileprivate func issueRepaintForOutlineAutoImpl(_ outlineSize: Float) {
        collectAndIssueRepaintForOutlineAutoForSwift(outlineSize)
    }

    /// C++ `RenderElement::issueRepaintForOutlineAuto` implementation.
    @cxx
    @implementation
    public func issueRepaintForOutlineAuto(_ outlineSize: Float) {
        issueRepaintForOutlineAutoImpl(outlineSize)
    }

    @MainActor
    fileprivate func pushOntoGeometryMapImpl(
        _ geometryMapHandle: UInt64,
        _ repaintContainer: WebCore.RenderLayerModelObject?,
        _ container: WebCore.RenderElement?,
        _ containerSkipped: Bool
    ) {
        guard let container else {
            return
        }
        let isFixedPos = isFixedPositioned()
        var adjustmentForSkippedAncestor = WebCore.LayoutSize()
        if containerSkipped, let repaintContainer {
            // There can't be a transform between repaintContainer and container, because transforms create containers, so it should be safe
            // to just subtract the delta between the ancestor and container.
            let delta = repaintContainer.offsetFromAncestorContainer(container)
            adjustmentForSkippedAncestor = WebCore.LayoutSize(WebCore.LayoutUnit() - delta.width(), WebCore.LayoutUnit() - delta.height())
        }

        let offsetDependsOnPoint =
            (container.isRenderBox() && container.writingMode().isBlockFlipped())
            || container.isRenderFragmentedFlow()
        var containerOffset = offsetFromContainerWithPointForSwift(container, WebCore.LayoutPoint())

        let preserve3D = participatesInPreserve3DSwift()
        let flags = RenderGeometryMapRegistry.shared.mapCoordinatesFlags(geometryMapHandle)
        let useTransforms = (flags & WebCore.MapCoordinatesMode.UseTransforms.rawValue) != 0
        if shouldUseTransformFromContainerSwift(container) && useTransforms {
            var transform = WebCore.TransformationMatrix()
            computeTransformFromContainerSwift(containerOffset, into: &transform)
            transform.translateRightBy(
                adjustmentForSkippedAncestor.width().toDouble(),
                adjustmentForSkippedAncestor.height().toDouble()
            )
            RenderGeometryMapRegistry.shared.pushTransform(
                geometryMapHandle,
                self,
                transform,
                preserve3D,
                offsetDependsOnPoint,
                isFixedPos,
                isTransformed()
            )
        } else {
            containerOffset = WebCore.LayoutSize(
                containerOffset.width() + adjustmentForSkippedAncestor.width(),
                containerOffset.height() + adjustmentForSkippedAncestor.height()
            )
            RenderGeometryMapRegistry.shared.pushOffset(
                geometryMapHandle,
                self,
                containerOffset,
                preserve3D,
                offsetDependsOnPoint,
                isFixedPos,
                isTransformed()
            )
        }
    }

    /// C++ `RenderElement::pushOntoGeometryMapSwift` implementation.
    @cxx
    @implementation
    @MainActor
    public func pushOntoGeometryMapSwift(
        _ geometryMapHandle: UInt64,
        _ repaintContainer: WebCore.RenderLayerModelObject?,
        _ container: WebCore.RenderElement?,
        _ containerSkipped: Bool
    ) {
        pushOntoGeometryMapImpl(geometryMapHandle, repaintContainer, container, containerSkipped)
    }

    @MainActor
    fileprivate func pushMappingToContainerImpl(
        _ ancestorToStopAt: WebCore.RenderLayerModelObject?,
        _ geometryMapHandle: UInt64
    ) -> WebCore.RenderElement? {
        assert(!WebCore.RenderObject.isSameRenderer(ancestorToStopAt, self))

        guard let container = parentRendererOfRenderObject(self) else {
            return nil
        }

        // FIXME: this should call offsetFromContainer to share code, but I'm not sure it's ever called.
        var offset = WebCore.LayoutSize()
        if let box = container.asRenderBox() {
            let scrollPos = box.layer()?.scrollableArea()?.scrollPosition() ?? WebCore.ScrollPosition()
            offset = WebCore.LayoutSize(WebCore.LayoutUnit(-scrollPos.x()), WebCore.LayoutUnit(-scrollPos.y()))
        }

        RenderGeometryMapRegistry.shared.pushOffset(
            geometryMapHandle,
            self,
            offset,
            false,
            false,
            false,
            false
        )

        return container
    }

    /// C++ `RenderElement::pushMappingToContainerSwift` implementation.
    @cxx
    @implementation
    @MainActor
    public func pushMappingToContainerSwift(
        _ ancestorToStopAt: WebCore.RenderLayerModelObject?,
        _ geometryMapHandle: UInt64
    ) -> WebCore.RenderObject.RendererSlot {
        WebCore.RenderObject.RendererSlot(pushMappingToContainerImpl(ancestorToStopAt, geometryMapHandle))
    }

    fileprivate func offsetParentImpl() -> WebCore.RenderBoxModelObject? {
        // If any of the following holds true return null and stop this algorithm:
        // A is the root element.
        // A is the HTML body element.
        // The computed value of the position property for element A is fixed.
        if isDocumentElementRenderer() || isBody() || (isFixedPositioned() && (container()?.isRenderView() ?? false)) {
            return nil
        }

        // If A is an area HTML element which has a map HTML element somewhere in the ancestor
        // chain return the nearest ancestor map HTML element and stop this algorithm.
        // FIXME: Implement!

        // Return the nearest ancestor element of A for which at least one of the following is
        // true and stop this algorithm if such an ancestor is found:
        //     * The element is a containing block of absolutely-positioned descendants (regardless
        //       of whether there are any absolutely-positioned descendants).
        //     * The element is a containing block of fixed-positioned descendants.
        //     * It is the HTML body element.
        //     * The computed value of the position property of A is static and the ancestor
        //       is one of the following HTML elements: td, th, or table.
        //     * Our own extension: if there is a difference in the effective zoom
        let skipTables = (self as WebCore.RenderObject).isPositioned()
        let isFixed = isFixedPositioned()
        var currZoom = self[.Style].usedZoom()
        var current = parentRendererOfRenderObject(self)
        while let candidate = current {
            if candidate.element() != nil {
                if candidate.isBody() {
                    break
                }
                let canContain =
                    isFixed
                    ? candidate.canContainFixedPositionObjectsForSwift()
                    : candidate.canContainAbsolutelyPositionedObjectsForSwift()
                if canContain {
                    break
                }
            }

            if !skipTables && candidate.isHTMLTableOrTableCellElementForSwift() {
                break
            }

            let newZoom = candidate[.Style].usedZoom()
            if currZoom != newZoom {
                break
            }
            currZoom = newZoom
            current = parentRendererOfRenderObject(candidate)
        }

        return current?.asRenderBoxModelObject()
    }

    /// C++ `RenderElement::offsetParentBody` implementation.
    @cxx
    @implementation
    public func offsetParentBody() -> WebCore.RenderObject.RendererSlot {
        WebCore.RenderObject.RendererSlot(offsetParentImpl())
    }

    fileprivate func nearestNonAnonymousContainingBlockIncludingSelfImpl() -> WebCore.RenderBlock? {
        var renderer: WebCore.RenderElement? = self
        while let current = renderer {
            if let block = current.asRenderBlock(), !block.isAnonymousBlock() {
                return block
            }
            renderer = current.containingBlock()
        }
        return nil
    }

    /// C++ `RenderElement::nearestNonAnonymousContainingBlockIncludingSelfBody` implementation.
    @cxx
    @implementation
    public func nearestNonAnonymousContainingBlockIncludingSelfBody() -> WebCore.RenderObject.RendererSlot {
        WebCore.RenderObject.RendererSlot(nearestNonAnonymousContainingBlockIncludingSelfImpl())
    }

    fileprivate func hasViewTransitionNameImpl() -> Bool {
        !self[.Style].viewTransitionNameIsNone()
    }

    /// C++ `RenderElement::hasViewTransitionName` implementation.
    @cxx
    @implementation
    public func hasViewTransitionName() -> Bool {
        hasViewTransitionNameImpl()
    }

    fileprivate func imageOrientationImpl() -> WebCore.ImageOrientation {
        if htmlImageElementDisallowsOrientationOverrideForSwift() {
            return WebCore.ImageOrientation(.FromImage)
        }
        return WebCore.ImageOrientation(self[.Style].imageOrientationIsFromImage() ? .FromImage : .None)
    }

    /// C++ `RenderElement::imageOrientation` implementation.
    @cxx
    @implementation
    public func imageOrientation() -> WebCore.ImageOrientation {
        imageOrientationImpl()
    }

    fileprivate func adjustFragmentedFlowStateOnContainingBlockChangeIfNeededImpl(
        _ mayNotBeContainingBlockAnymore: Bool
    ) {
        if !mayNotBeContainingBlockAnymore {
            return
        }

        // Invalidate the containing block caches.
        if let block = asRenderBlock() {
            block.callResetEnclosingFragmentedFlowAndChildInfoIncludingDescendantsForSwift(nil)
        } else {
            // Relatively positioned inline boxes can have absolutely positioned block descendants. We need to reset them as well.
            forEachDescendant(of: self) { descendant in
                if let block = descendant.asRenderBlock() {
                    block.callResetEnclosingFragmentedFlowAndChildInfoIncludingDescendantsForSwift(nil)
                }
            }
        }

        // Adjust the flow tread state on the subtree.
        setFragmentedFlowState(WebCore.RenderElement.computedFragmentedFlowState(self))
        forEachDescendant(of: self) { descendant in
            descendant.setFragmentedFlowState(WebCore.RenderElement.computedFragmentedFlowState(descendant))
        }
    }

    /// C++ `RenderElement::adjustFragmentedFlowStateOnContainingBlockChangeIfNeededSwift` implementation.
    @cxx
    @implementation
    public func adjustFragmentedFlowStateOnContainingBlockChangeIfNeededSwift(
        _ mayNotBeContainingBlockAnymore: Bool
    ) {
        adjustFragmentedFlowStateOnContainingBlockChangeIfNeededImpl(mayNotBeContainingBlockAnymore)
    }

    fileprivate func removeFromRenderFragmentedFlowImpl() {
        assert(fragmentedFlowState() != .NotInsideFlow)
        // Sometimes we remove the element from the flow, but it's not destroyed at that time.
        // It's only until later when we actually destroy it and remove all the children from it.
        // Currently, that happens for firstLetter elements and list markers.
        // Pass in the flow thread so that we don't have to look it up for all the children.
        removeFromRenderFragmentedFlowIncludingDescendantsImpl(true)
    }

    /// C++ `RenderElement::removeFromRenderFragmentedFlow` implementation.
    @cxx
    @implementation
    public func removeFromRenderFragmentedFlow() {
        removeFromRenderFragmentedFlowImpl()
    }

    fileprivate func removeFromRenderFragmentedFlowIncludingDescendantsImpl(_ shouldUpdateStateArg: Bool) {
        // Once we reach another flow thread we don't need to update the flow thread state
        // but we have to continue cleanup the flow thread info.
        var shouldUpdateState = shouldUpdateStateArg
        if isRenderFragmentedFlow() {
            shouldUpdateState = false
        }

        var child = firstChild()
        while let current = child {
            if let element = current.asRenderElement() {
                element.removeFromRenderFragmentedFlowIncludingDescendantsImpl(shouldUpdateState)
            } else if shouldUpdateState {
                current.setFragmentedFlowState(.NotInsideFlow)
            }
            child = current.nextSibling()
        }

        // We have to ask for our containing flow thread as it may be above the removed sub-tree.
        var enclosingFlow = enclosingFragmentedFlow()
        while let flow = enclosingFlow {
            flow.removeFlowChildInfo(self)

            if flow.fragmentedFlowState() == .NotInsideFlow {
                break
            }
            guard let flowParent = parentRendererOfRenderObject(flow) else {
                break
            }
            enclosingFlow = flowParent.enclosingFragmentedFlow()
        }

        if let block = asRenderBlock() {
            block.setCachedEnclosingFragmentedFlowNeedsUpdate()
        }

        if shouldUpdateState {
            setFragmentedFlowState(.NotInsideFlow)
        }
    }

    /// C++ `RenderElement::removeFromRenderFragmentedFlowIncludingDescendants` implementation.
    @cxx
    @implementation
    public func removeFromRenderFragmentedFlowIncludingDescendants(_ shouldUpdateState: Bool) {
        removeFromRenderFragmentedFlowIncludingDescendantsImpl(shouldUpdateState)
    }

    fileprivate func resetEnclosingFragmentedFlowAndChildInfoIncludingDescendantsImpl(
        _ fragmentedFlow: WebCore.RenderFragmentedFlow?
    ) {
        if let fragmentedFlow {
            fragmentedFlow.removeFlowChildInfo(self)
        }

        var child = firstChild()
        while let current = child {
            if let element = current.asRenderElement() {
                element.callResetEnclosingFragmentedFlowAndChildInfoIncludingDescendantsForSwift(fragmentedFlow)
            }
            child = current.nextSibling()
        }
    }

    /// C++ `RenderElement::resetEnclosingFragmentedFlowAndChildInfoIncludingDescendants` implementation.
    @cxx
    @implementation
    public func resetEnclosingFragmentedFlowAndChildInfoIncludingDescendants(
        _ fragmentedFlow: WebCore.RenderFragmentedFlow?
    ) {
        resetEnclosingFragmentedFlowAndChildInfoIncludingDescendantsImpl(fragmentedFlow)
    }

    fileprivate func adjustFontSizesOnBlocksImpl(_ size: Float, _ visibleWidth: Float) {
        if !updateOrResetTextAutoSizingForSwift(false) {
            return
        }

        let fixedHeightDepth = Int(WebCore.RenderElement.textAutoSizingFixedHeightDepthForSwift())
        var depthStack: [Int] = []
        var currentDepth = 0
        var newFixedDepth = 0

        // We don't apply autosizing to nodes with fixed height normally.
        // But we apply it to nodes which are located deep enough
        // (nesting depth is greater than some const) inside of a parent block
        // which has fixed height but its content overflows intentionally.
        var descendant = Self.traverseNextForTextAutosizing(
            from: self,
            stayWithin: self,
            currentDepth: &currentDepth,
            newFixedDepth: &newFixedDepth
        )
        while let current = descendant {
            while let last = depthStack.last, currentDepth <= last {
                depthStack.removeLast()
            }
            if newFixedDepth != 0 {
                depthStack.append(newFixedDepth)
            }

            if let blockFlow = current.asRenderBlockFlow(),
                !blockFlow.isRenderListItem(),
                depthStack.isEmpty || currentDepth - depthStack[depthStack.count - 1] > fixedHeightDepth
            {
                blockFlow.adjustFontSizes(size, visibleWidth)
            }
            newFixedDepth = 0
            descendant = Self.traverseNextForTextAutosizing(
                from: current,
                stayWithin: self,
                currentDepth: &currentDepth,
                newFixedDepth: &newFixedDepth
            )
        }

        // Remove style from auto-sizing table that are no longer valid.
        _ = updateOrResetTextAutoSizingForSwift(false)
    }

    /// C++ `RenderElement::adjustFontSizesOnBlocks` implementation.
    @cxx
    @implementation
    public func adjustFontSizesOnBlocks(_ size: Float, _ visibleWidth: Float) {
        adjustFontSizesOnBlocksImpl(size, visibleWidth)
    }

    fileprivate func resetTextAutosizingImpl() {
        if !updateOrResetTextAutoSizingForSwift(true) {
            return
        }

        let fixedHeightDepth = Int(WebCore.RenderElement.textAutoSizingFixedHeightDepthForSwift())
        var depthStack: [Int] = []
        var currentDepth = 0
        var newFixedDepth = 0

        var descendant = Self.traverseNextForTextAutosizing(
            from: self,
            stayWithin: self,
            currentDepth: &currentDepth,
            newFixedDepth: &newFixedDepth
        )
        while let current = descendant {
            while let last = depthStack.last, currentDepth <= last {
                depthStack.removeLast()
            }
            if newFixedDepth != 0 {
                depthStack.append(newFixedDepth)
            }

            if let blockFlow = current.asRenderBlockFlow(),
                !blockFlow.isRenderListItem(),
                depthStack.isEmpty || currentDepth - depthStack[depthStack.count - 1] > fixedHeightDepth
            {
                blockFlow.resetFontSize()
            }
            newFixedDepth = 0
            descendant = Self.traverseNextForTextAutosizing(
                from: current,
                stayWithin: self,
                currentDepth: &currentDepth,
                newFixedDepth: &newFixedDepth
            )
        }
    }

    /// C++ `RenderElement::resetTextAutosizing` implementation.
    @cxx
    @implementation
    public func resetTextAutosizing() {
        resetTextAutosizingImpl()
    }

    fileprivate func hasEligibleContainmentForSizeQueryImpl() -> Bool {
        let containerType = self[.Style].containerType()
        if containerType.hasSize() {
            return shouldApplySizeContainment()
        }
        if containerType.hasInlineSize() {
            return shouldApplyInlineSizeContainment()
        }
        // `scroll-state` (without a size axis) establishes no size containment, same as `normal`.
        if containerType.isNormal() || containerType.hasScrollState() {
            return true
        }
        assertionFailure()
        return false
    }

    /// C++ `RenderElement::hasEligibleContainmentForSizeQuery` implementation.
    @cxx
    @implementation
    public func hasEligibleContainmentForSizeQuery() -> Bool {
        hasEligibleContainmentForSizeQueryImpl()
    }

    fileprivate func drawableCanvasImpl() -> WebCore.RenderHTMLCanvas? {
        var ancestor = parentRendererOfRenderObject(self)
        while let current = ancestor {
            if let canvas = current.asRenderHTMLCanvasForSwift() {
                return canvas.hasDrawableContent() ? canvas : nil
            }
            ancestor = parentRendererOfRenderObject(current)
        }
        return nil
    }

    /// C++ `RenderElement::drawableCanvasBody` implementation.
    @cxx
    @implementation
    public func drawableCanvasBody() -> WebCore.RenderObject.RendererSlot {
        WebCore.RenderObject.RendererSlot(drawableCanvasImpl())
    }
}
