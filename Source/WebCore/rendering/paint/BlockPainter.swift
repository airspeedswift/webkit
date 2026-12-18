// Copyright (C) 1999 Lars Knoll (knoll@kde.org)
//           (C) 1999 Antti Koivisto (koivisto@kde.org)
//           (C) 2007 David Smith (catfish.man@gmail.com)
// Copyright (C) 2003-2026 Apple Inc. All rights reserved.
// Copyright (C) 2014-2016 Google Inc. All rights reserved.
// Copyright (C) Research In Motion Limited 2010. All rights reserved.
// Copyright (C) 2026 Samuel Weinig <sam@webkit.org>
//
// This library is free software; you can redistribute it and/or
// modify it under the terms of the GNU Library General Public
// License as published by the Free Software Foundation; either
// version 2 of the License, or (at your option) any later version.
//
// This library is distributed in the hope that it will be useful,
// but WITHOUT ANY WARRANTY; without even the implied warranty of
// MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the GNU
// Library General Public License for more details.
//
// You should have received a copy of the GNU Library General Public License
// along with this library; see the file COPYING.LIB.  If not, write to
// the Free Software Foundation, Inc., 51 Franklin Street, Fifth Floor,
// Boston, MA 02110-1301, USA.

internal import WebCore_Private

// MARK: - Geometry & Traversal Helpers

private func toFloatRect(_ rect: WebCore.LayoutRect) -> WebCore.FloatRect {
    WebCore.FloatRect(rect.x().toFloat(), rect.y().toFloat(), rect.width().toFloat(), rect.height().toFloat())
}

// A stacking container is painted one phase per walk.
private let stackingContainerPhaseCount: UInt8 = 5

private func stackingContainerPhase(at index: UInt8) -> WebCore.PaintPhase {
    switch index {
    case 0:
        return .BlockBackground
    case 1:
        return .ChildBlockBackgrounds
    case 2:
        return .Float
    case 3:
        return .Foreground
    case 4:
        return .Outline
    default:
        preconditionFailure("Invalid stacking container phase index")
    }
}

private func nextInInlineWalker(
    root: WebCore.RenderBlock,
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

// MARK: - Subtree Walk State

private struct SubtreeWalker {
    struct PaintInfoState {
        var phase: WebCore.PaintPhase
        var subtreePaintRoot: WebCore.RenderObject?
        var paintBehavior: WebCore.RenderLayer.PaintBehaviors
    }

    struct Parent {
        var savedPaintInfoState: PaintInfoState?
        var phase: WebCore.PaintPhase
        var pushedClip: Bool = false
    }

    struct StackingContainer {
        var depth: Int
        var savedPaintInfoState: PaintInfoState
        var phaseIndex: UInt8?
        var savedContext: Bool = false
    }

    var parentStack: [Parent] = []
    var stackingContainerStack: [StackingContainer] = []

    init() {
        parentStack.reserveCapacity(16)
        stackingContainerStack.reserveCapacity(4)
    }

    var currentParent: Parent {
        parentStack[parentStack.count - 1]
    }

    mutating func setCurrentParentPushedClip(_ pushedClip: Bool) {
        parentStack[parentStack.count - 1].pushedClip = pushedClip
    }

    mutating func pushParent(
        _ enclosingBlock: WebCore.RenderBlock?,
        _ paintInfo: WebCore.PaintInfoView
    ) {
        var savedPaintInfoState: PaintInfoState?
        if let enclosingBlock {
            savedPaintInfoState = PaintInfoState(
                phase: paintInfo.phase(),
                subtreePaintRoot: paintInfo.subtreePaintRoot(),
                paintBehavior: paintInfo.paintBehavior()
            )
            WebCore.Paint.BlockPainter.adjustPaintInfoForBlockChildrenSwift(enclosingBlock, paintInfo)
        }
        parentStack.append(Parent(savedPaintInfoState: savedPaintInfoState, phase: paintInfo.phase()))
    }

    mutating func popParent(_ paintInfo: WebCore.PaintInfoView) {
        let parent = parentStack.removeLast()
        if let state = parent.savedPaintInfoState {
            paintInfo.setPhase(state.phase)
            paintInfo.setSubtreePaintRoot(state.subtreePaintRoot)
            paintInfo.setPaintBehavior(state.paintBehavior)
        }
    }

    mutating func beginStackingContainer(
        _ block: WebCore.RenderBlock,
        _ enclosingBlock: WebCore.RenderBlock,
        _ paintOffset: WebCore.LayoutPoint,
        _ depth: Int,
        _ paintInfo: WebCore.PaintInfoView
    ) -> Bool {
        assert(!block.hasSelfPaintingLayer())

        let preservePhase = WebCore.Paint.BlockPainter.isNonPaintingTraversalPhaseSwift(paintInfo.phase())
        var stackingContainer = StackingContainer(
            depth: depth,
            savedPaintInfoState: PaintInfoState(
                phase: paintInfo.phase(),
                subtreePaintRoot: paintInfo.subtreePaintRoot(),
                paintBehavior: paintInfo.paintBehavior()
            ),
            phaseIndex: nil
        )

        if !enclosingBlock.isRenderBlockFlow() {
            // Grid and flex items paint in the foreground phase of their container, with the paint info
            // for its children. The non-painting traversal phases walk them once with the phase unchanged.
            if paintInfo.phase() != .Foreground && !preservePhase {
                return false
            }
            WebCore.Paint.BlockPainter.adjustPaintInfoForBlockChildrenSwift(enclosingBlock, paintInfo)
            if !preservePhase {
                stackingContainer.phaseIndex = 0
                paintInfo.setPhase(stackingContainerPhase(at: 0))
            }
            stackingContainerStack.append(stackingContainer)
            return true
        }

        // Floats paint in the float phase of their enclosing block flow. The non-painting traversal phases
        // walk them once with the phase unchanged.
        assert(block.isFloating())
        if paintInfo.phase() != .Float && !preservePhase {
            return false
        }
        // Layout skips the floats that line-clamp hides after the clamp point.
        if block.isForceHiddenByLineClamp() {
            return false
        }

        // The clip rect in the float's own coordinates, moved to where the float's border box paints.
        if var clipRect = block.blockEndClipRectForSwift(block).value {
            clipRect.moveBy(paintOffset)
            // Like the layer clip rects, this is within the area being painted (and so it is finite, which the conversion to float needs).
            clipRect.intersect(paintInfo.rect())
            let context = paintInfo.context()
            context.save()
            context.clip(toFloatRect(clipRect))
            stackingContainer.savedContext = true
        }

        if !preservePhase {
            stackingContainer.phaseIndex = 0
            paintInfo.setPhase(stackingContainerPhase(at: 0))
        }
        stackingContainerStack.append(stackingContainer)
        return true
    }

    mutating func endStackingContainer(_ paintInfo: WebCore.PaintInfoView) {
        let stackingContainer = stackingContainerStack.removeLast()
        paintInfo.setPhase(stackingContainer.savedPaintInfoState.phase)
        paintInfo.setSubtreePaintRoot(stackingContainer.savedPaintInfoState.subtreePaintRoot)
        paintInfo.setPaintBehavior(stackingContainer.savedPaintInfoState.paintBehavior)
        if stackingContainer.savedContext {
            paintInfo.context().restore()
        }
    }
}

// MARK: - Core Swift Implementations

extension WebCore.Paint.BlockPainter {
    private static func isExcludedFromNormalFlowPaintingSwift(_ child: WebCore.RenderBox) -> Bool {
        if child.isExcludedAndPlacedInBorder() || child.isOutsideListMarker() {
            return true
        }
        if child.isSkippedContent() {
            assert(child.isColumnSpanner())
            return true
        }
        return false
    }

    fileprivate static func isNonPaintingTraversalPhaseSwift(_ phase: WebCore.PaintPhase) -> Bool {
        phase == .Selection
            || phase == .TextClip
            || phase == .EventRegion
            || WebCore.Paint.BlockPainter.isAXCustomColorPhase(phase)
            || phase == .Accessibility
    }

    fileprivate static func adjustPaintInfoForBlockChildrenSwift(
        _ block: WebCore.RenderBlock,
        _ paintInfo: WebCore.PaintInfoView
    ) {
        let phaseForChildren: WebCore.PaintPhase
        switch paintInfo.phase() {
        case .ChildOutlines:
            phaseForChildren = .Outline
        case .ChildBlockBackgrounds:
            phaseForChildren = .ChildBlockBackground
        default:
            phaseForChildren = paintInfo.phase()
        }

        paintInfo.setPhase(phaseForChildren)
        paintInfo.updateSubtreePaintRootForChildren(block)

        if paintInfo.eventRegionContext() != nil {
            paintInfo.addPaintBehavior(.EventRegionIncludeBackground)
        }
    }

    private static func isVisualContentClippedOutSwift(
        _ block: WebCore.RenderBlock,
        _ paintInfo: WebCore.ConstPaintInfoView,
        _ adjustedPaintOffset: WebCore.LayoutPoint
    ) -> Bool {
        // FIXME: Could eliminate the isDocumentElementRenderer() check if we fix background painting so that the RenderView paints the root's background.
        if block.isDocumentElementRenderer() {
            return false
        }

        if paintInfo.hasPaintBehavior(.CompositedOverflowScrollContent)
            && block.hasLayer()
            && block.layer()?.usesCompositedScrolling() == true
        {
            return false
        }

        var overflowBox = block.visualOverflowRect()
        block.blockStartRelativeToPhysical(&overflowBox)
        overflowBox.moveBy(adjustedPaintOffset)
        return !overflowBox.intersects(paintInfo.rect())
    }

    private static func paintOverflowControlsSwift(
        _ block: WebCore.RenderBlock,
        _ paintInfo: WebCore.ConstPaintInfoView,
        _ phase: WebCore.PaintPhase,
        _ adjustedPaintOffset: WebCore.LayoutPoint
    ) {
        // Our scrollbar widgets paint exactly when we tell them to, so that they work properly with
        // z-index. We paint after we painted the background/border, so that the scrollbars will
        // sit above the background/border.
        if phase != .BlockBackground && phase != .ChildBlockBackground {
            return
        }
        if block.hasNonVisibleOverflow(),
            let layer = block.layer(),
            let scrollableArea = layer.scrollableArea(),
            block.usedVisibility() == .Visible,
            paintInfo.shouldPaintWithinRoot(block),
            !paintInfo.paintRootBackgroundOnly()
        {
            scrollableArea.paintOverflowControls(
                paintInfo.context(),
                paintInfo.paintBehavior(),
                WebCore.roundedIntPoint(adjustedPaintOffset),
                WebCore.snappedIntRect(paintInfo.rect()),
                false
            )
        }
    }

    private static func scrolledPaintOffsetSwift(
        _ block: WebCore.RenderBlock,
        _ paintOffset: WebCore.LayoutPoint
    ) -> WebCore.LayoutPoint {
        // Adjust our painting position if we're inside a scrolled layer (e.g., an overflow:auto div).
        let scrollPosition = block.scrollPosition()
        var scrolledOffset = paintOffset
        scrolledOffset.move(
            WebCore.LayoutSize(
                WebCore.LayoutUnit(-scrollPosition.x()),
                WebCore.LayoutUnit(-scrollPosition.y())
            )
        )
        return scrolledOffset
    }

    // The outside marker of a list item is excluded from its normal flow. It paints as a stacking container before the list item's own painting.
    private static func paintOutsideListMarkerSwift(
        _ block: WebCore.RenderBlock,
        _ paintInfo: WebCore.PaintInfoView,
        _ paintOffset: WebCore.LayoutPoint
    ) {
        guard let marker = WebCore.Paint.BlockPainter.listItemMarkerBox(block), !marker.hasSelfPaintingLayer() else {
            return
        }
        let childPoint = block.blockStartRelativeToPhysicalForChild(marker, paintOffset)
        marker.paintAsInlineBlockImpl(paintInfo, childPoint)
    }

    private static func paintDebugBoxShadowIfApplicableSwift(
        _ block: WebCore.RenderBlock,
        _ context: WebCore.LentGraphicsContext,
        _ paintRect: WebCore.LayoutRect
    ) {
        // FIXME: Use a more generic, modern-layout wide setting instead.
        if !block.settings().legacyLineLayoutVisualCoverageEnabled() {
            return
        }

        if !block.isRenderFlexibleBox() {
            return
        }

        let shadowExtent = WebCore.LayoutUnit(Int32(3))
        context.save()
        defer { context.restore() }

        var shadowRect = paintRect
        shadowRect.inflate(shadowExtent)
        context.clip(toFloatRect(shadowRect))
        context.setDropShadow(
            WebCore.GraphicsDropShadow(
                offset: WebCore.FloatSize(-shadowRect.width().toFloat(), 0),
                radius: 30,
                color: WebCore.makeSRGBAColor(0, 180, 230, 200),
                radiusMode: .Default,
                opacity: 1
            )
        )
        context.clipOut(toFloatRect(paintRect))
        shadowRect.move(shadowRect.width(), WebCore.LayoutUnit())
        context.fillRect(toFloatRect(shadowRect), WebCore.makeSRGBAColor(0, 0, 0, 255))
    }

    private static func paintExcludedChildrenInBorderSwift(
        _ block: WebCore.RenderBlock,
        _ paintInfo: WebCore.PaintInfoView,
        _ paintOffset: WebCore.LayoutPoint
    ) {
        if !block.isFieldset() {
            return
        }

        guard let box = block.findFieldsetLegend(WebCore.RenderBlock.FieldsetIgnoreFloatingOrOutOfFlow),
            box.isExcludedFromNormalLayout(),
            !box.hasSelfPaintingLayer()
        else {
            return
        }

        let childPoint = block.blockStartRelativeToPhysicalForChild(box, paintOffset)
        box.paintAsInlineBlockImpl(paintInfo, childPoint)
    }

    private static func paintColumnRulesSwift(
        _ block: WebCore.RenderBlock,
        _ paintInfo: WebCore.PaintInfoView,
        _ scrolledOffset: WebCore.LayoutPoint
    ) {
        guard let blockFlow = (block as WebCore.RenderObject).asRenderBlockFlow(),
            blockFlow.multiColumnFlow() != nil,
            !paintInfo.paintingDisabled()
        else {
            return
        }

        // Iterate over our children and paint the column rules as needed.
        var node = blockFlow.firstChild()
        while let current = node {
            if current.isRenderMultiColumnSet(), let columnSetBox = current.asRenderBox() {
                let childPoint = columnSetBox.location() + blockFlow.blockStartRelativeToPhysicalForChild(columnSetBox, scrolledOffset)
                WebCore.Paint.BlockPainter.paintMultiColumnSetRules(columnSetBox, paintInfo, childPoint)
            }
            node = current.nextSibling()
        }
    }

    private static func paintCaretsSwift(
        _ block: WebCore.RenderBlock,
        _ paintInfo: WebCore.PaintInfoView,
        _ paintOffset: WebCore.LayoutPoint
    ) {
        if paintInfo.phase() == .Foreground {
            WebCore.Paint.BlockPainter.paintCaretIfNeeded(block, paintInfo.context(), paintOffset, WebCore.CursorCaret)
            WebCore.Paint.BlockPainter.paintCaretIfNeeded(block, paintInfo.context(), paintOffset, WebCore.DragCaret)
        }
    }

    private static func paintBeforeContentsSwift(
        _ block: WebCore.RenderBlock,
        _ paintInfo: WebCore.PaintInfoView,
        _ paintOffset: WebCore.LayoutPoint
    ) -> WebCore.Paint.BlockPainter.ContentsAction {
        paintOutsideListMarkerSwift(block, paintInfo, paintOffset)

        let paintPhase = paintInfo.phase()
        let shouldPaintContent = !block.isSkippedContentRootForSwift()

        // 1. paint background, borders etc
        if (paintPhase == .BlockBackground || paintPhase == .ChildBlockBackground) && block.usedVisibility() == .Visible {
            if block.hasVisibleBoxDecorations() {
                WebCore.Paint.BoxDecorationPainter.paintBoxDecorationsSwift(block, paintInfo, paintOffset)
            }
            paintDebugBoxShadowIfApplicableSwift(block, paintInfo.context(), WebCore.LayoutRect(paintOffset, block.borderBoxSize()))
        }

        // Paint legends just above the border before we scroll or clip.
        if shouldPaintContent
            && (paintPhase == .BlockBackground || paintPhase == .ChildBlockBackground || paintPhase == .Selection)
        {
            paintExcludedChildrenInBorderSwift(block, paintInfo, paintOffset)
        }

        if (paintPhase == .Mask || paintPhase == .ClippingMask) && block.usedVisibility() == .Visible {
            WebCore.Paint.BlockPainter.paintMask(block, paintInfo, paintOffset, paintPhase == .ClippingMask)
            return .Stop
        }

        // If just painting the root background, then return.
        if paintInfo.paintRootBackgroundOnly() {
            return .Stop
        }

        if paintPhase == .Accessibility {
            WebCore.Paint.BlockPainter.takeAccessibilityBounds(block, paintInfo, paintOffset)
        }

        WebCore.Paint.BlockPainter.recordAXCustomColorBackdropIfNeeded(block, paintInfo, paintOffset)

        if paintPhase == .EventRegion {
            let borderRect = WebCore.LayoutRect(paintOffset, block.borderBoxSize())

            if paintInfo.hasPaintBehavior(.EventRegionIncludeBackground) && block.visibleToHitTesting(.init()) {
                WebCore.Paint.BlockPainter.uniteBlockEventRegion(block, paintInfo, borderRect)
            }

            if !paintInfo.hasPaintBehavior(.EventRegionIncludeForeground) {
                return .Stop
            }

            let enclosedBorderRect = WebCore.enclosingIntRect(borderRect)
            let eventRegionContainsBorderRect = paintInfo.eventRegionContext()?.contains(enclosedBorderRect) ?? false
            let initialNeedsTraverse =
                block.hasVisualOverflow()
                || block.containsFloats()
                || !eventRegionContainsBorderRect
                || block.view().needsEventRegionUpdateForNonCompositedFrame()

            let needsTraverseDescendants = WebCore.Paint.BlockPainter.needsTraverseDescendantsForEventRegion(
                block,
                paintInfo,
                borderRect,
                initialNeedsTraverse
            )

            if !needsTraverseDescendants {
                return .Stop
            }
        }

        let scrolledOffset = scrolledPaintOffsetSwift(block, paintOffset)

        // Column rules need to account for scrolling and clipping.
        // FIXME: Clipping of column rules does not work. We will need a separate paint phase for column rules I suspect in order to get
        // clipping correct (since it has to paint as background but is still considered "contents").
        if (paintPhase == .BlockBackground || paintPhase == .ChildBlockBackground) && block.usedVisibility() == .Visible {
            paintColumnRulesSwift(block, paintInfo, scrolledOffset)
        }

        // Done with backgrounds, borders and column rules.
        if paintPhase == .BlockBackground {
            return .Stop
        }

        if !shouldPaintContent || paintPhase == .SelfOutline {
            return .Skip
        }
        return .Paint
    }

    private static func paintAfterContentsSwift(
        _ block: WebCore.RenderBlock,
        _ paintInfo: WebCore.PaintInfoView,
        _ paintOffset: WebCore.LayoutPoint
    ) {
        let paintPhase = paintInfo.phase()
        let shouldPaintContent = !block.isSkippedContentRootForSwift()
        let scrolledOffset = scrolledPaintOffsetSwift(block, paintOffset)

        // 3. paint selection
        if !block.document().printing() {
            // Fill in gaps in selection on lines, between blocks and "empty space" when content is skipped.
            block.paintSelectionBody(paintInfo.asConst(), scrolledOffset)
        }

        // 5. paint outline.
        if (paintPhase == .Outline || paintPhase == .SelfOutline) && block.hasOutline() && block.usedVisibility() == .Visible {
            block.paintOutlineImpl(paintInfo, WebCore.LayoutRect(paintOffset, block.borderBoxSize()))
        }

        // 7. paint caret.
        // If the caret's node's render object's containing block is this block, and the paint action is PaintPhase::Foreground,
        // then paint the caret.
        if shouldPaintContent {
            paintCaretsSwift(block, paintInfo, paintOffset)
        }
    }

    private static func paintFloatSwift(
        _ paintInfo: WebCore.PaintInfoView,
        _ floatBox: WebCore.RenderBox,
        _ floatBoxLocation: WebCore.LayoutPoint
    ) {
        assert(floatBox.isFloating() && !floatBox.hasSelfPaintingLayer())

        let preservePhase = isNonPaintingTraversalPhaseSwift(paintInfo.phase())
        if paintInfo.phase() != .Float && !preservePhase {
            return
        }
        // Layout skips the floats that line-clamp hides after the clamp point.
        if floatBox.isForceHiddenByLineClamp() {
            return
        }

        var savedContext = false
        defer {
            if savedContext {
                paintInfo.context().restore()
            }
        }

        // The clip rect in the float's own coordinates, moved to where the float's border box paints.
        if var clipRect = floatBox.blockEndClipRectForSwift(floatBox).value {
            clipRect.moveBy(floatBoxLocation + floatBox.locationOffset())
            // Like the layer clip rects, this is within the area being painted (and so it is finite, which the conversion to float needs).
            clipRect.intersect(paintInfo.rect())
            paintInfo.context().save()
            savedContext = true
            paintInfo.context().clip(toFloatRect(clipRect))
        }

        if preservePhase {
            WebCore.Paint.BlockPainter.paintBox(floatBox, paintInfo, floatBoxLocation)
            return
        }

        // "Paint a stacking context given |root| and |canvas|, treating |root| as if it created a new stacking context" (css-position-4, paint a stacking container).
        let savedPhase = paintInfo.phase()
        for phase: WebCore.PaintPhase in [.BlockBackground, .ChildBlockBackgrounds, .Float, .Foreground, .Outline] {
            paintInfo.setPhase(phase)
            WebCore.Paint.BlockPainter.paintBox(floatBox, paintInfo, floatBoxLocation)
        }
        paintInfo.setPhase(savedPhase)
    }

    private static func paintChildSwift(
        _ block: WebCore.RenderBlock,
        _ paintInfo: WebCore.PaintInfoView,
        _ scrolledOffset: WebCore.LayoutPoint,
        _ child: WebCore.RenderBox,
        _ paintInfoForChild: WebCore.PaintInfoView,
        _ paintType: WebCore.Paint.BlockPainter.PaintBlockType = .Block
    ) {
        assert(!block.isSkippedContentRootForSwift())

        if isExcludedFromNormalFlowPaintingSwift(child) {
            return
        }

        let childPoint = block.blockStartRelativeToPhysicalForChild(child, scrolledOffset)
        if !child.hasSelfPaintingLayer() {
            if child.isFloating() {
                // Only a RenderBlockFlow places floats.
                if block.isRenderBlockFlow() {
                    paintFloatSwift(paintInfo, child, childPoint)
                }
            } else if paintType == .StackingContainer {
                child.paintAsInlineBlockImpl(paintInfoForChild, childPoint)
            } else {
                WebCore.Paint.BlockPainter.paintBox(child, paintInfoForChild, childPoint)
            }
        }
    }

    private static func paintChildWithAdjustedInfoSwift(
        _ block: WebCore.RenderBlock,
        _ paintInfo: WebCore.PaintInfoView,
        _ scrolledOffset: WebCore.LayoutPoint,
        _ child: WebCore.RenderBox,
        _ paintType: WebCore.Paint.BlockPainter.PaintBlockType = .Block
    ) {
        assert(!block.isSkippedContentRootForSwift())

        if isExcludedFromNormalFlowPaintingSwift(child) {
            return
        }

        let childPoint = block.blockStartRelativeToPhysicalForChild(child, scrolledOffset)
        if !child.hasSelfPaintingLayer() {
            if child.isFloating() {
                if block.isRenderBlockFlow() {
                    paintFloatSwift(paintInfo, child, childPoint)
                }
            } else {
                let savedPhase = paintInfo.phase()
                let savedRoot = paintInfo.subtreePaintRoot()
                let savedBehavior = paintInfo.paintBehavior()
                adjustPaintInfoForBlockChildrenSwift(block, paintInfo)
                if paintType == .StackingContainer {
                    child.paintAsInlineBlockImpl(paintInfo, childPoint)
                } else {
                    WebCore.Paint.BlockPainter.paintBox(child, paintInfo, childPoint)
                }
                paintInfo.setPhase(savedPhase)
                paintInfo.setSubtreePaintRoot(savedRoot)
                paintInfo.setPaintBehavior(savedBehavior)
            }
        }
    }

    private static func paintChildrenSwift(
        _ block: WebCore.RenderBlock,
        _ paintInfo: WebCore.PaintInfoView,
        _ scrolledOffset: WebCore.LayoutPoint,
        _ paintInfoForChild: WebCore.PaintInfoView
    ) {
        assert(!block.isSkippedContentRootForSwift())

        // Grids paint with PaintOrderIterator.
        assert(!block.isRenderGrid())

        if block.isRenderFlexibleBox() {
            let count = WebCore.Paint.BlockPainter.flexItemCount(block)
            for index in 0..<count {
                if let flexItem = WebCore.Paint.BlockPainter.flexItemAt(block, index) {
                    paintChildSwift(block, paintInfo, scrolledOffset, flexItem, paintInfoForChild, .StackingContainer)
                }
            }
            return
        }

        // We skip painting for invisible operators too to avoid some "missing character" glyph to appear if appropriate math fonts are not available.
        if WebCore.Paint.BlockPainter.shouldSkipPaintingMathMLChildren(block) {
            return
        }

        // Painting reaches the floats in the Float phase, after the block backgrounds. The non-painting traversal phases walk the tree
        // once, so they take the floats after the other children.
        let takesFloatsLast = isNonPaintingTraversalPhaseSwift(paintInfo.phase())
        var node = block.firstChild()
        while let current = node {
            if let child = current.asRenderBox() {
                if !(takesFloatsLast && child.isFloating()) {
                    paintChildSwift(block, paintInfo, scrolledOffset, child, paintInfoForChild)
                }
            }
            node = current.nextSibling()
        }
        if !takesFloatsLast {
            return
        }
        node = block.firstChild()
        while let current = node {
            if let child = current.asRenderBox(), child.isFloating() {
                paintChildSwift(block, paintInfo, scrolledOffset, child, paintInfoForChild)
            }
            node = current.nextSibling()
        }
    }

    private static func paintInlineChildrenSwift(
        _ block: WebCore.RenderBlock,
        _ paintInfo: WebCore.PaintInfoView,
        _ scrolledOffset: WebCore.LayoutPoint
    ) {
        assert(block.childrenInline())

        if block.isRenderSVGText() {
            WebCore.Paint.BlockPainter.paintSVGTextInlineChildren(block, paintInfo, scrolledOffset)
            return
        }

        WebCore.Paint.BlockPainter.paintInlineLayout(
            block,
            paintInfo,
            scrolledOffset,
            isNonPaintingTraversalPhaseSwift(paintInfo.phase())
        )
    }

    private static func paintBlockLevelContentInInlineSwift(
        _ block: WebCore.RenderBlock,
        _ paintInfo: WebCore.PaintInfoView,
        _ paintOffset: WebCore.LayoutPoint
    ) {
        assert(block.childrenInline())

        var current = block.firstChild()
        while let node = current {
            // paintInlineChildren() paints the floats.
            if let child = node.asRenderBox(), !child.isFloating() {
                paintChildWithAdjustedInfoSwift(block, paintInfo, paintOffset, child)
            }
            current = nextInInlineWalker(root: block, current: node)
        }
    }

    private static func paintContentsSwift(
        _ block: WebCore.RenderBlock,
        _ paintInfo: WebCore.PaintInfoView,
        _ scrolledOffset: WebCore.LayoutPoint
    ) {
        assert(!block.isSkippedContentRootForSwift())

        if block.childrenInline() {
            paintInlineChildrenSwift(block, paintInfo, scrolledOffset)
        } else {
            let savedPhase = paintInfo.phase()
            let savedRoot = paintInfo.subtreePaintRoot()
            let savedBehavior = paintInfo.paintBehavior()
            // Note: paintChildrenSwift uses paintInfo for floats and paintInfoForChild for non-floats.
            // Adjust for non-float children via paintChildWithAdjustedInfoSwift or save/restore per child.
            if block.isRenderFlexibleBox() {
                let count = WebCore.Paint.BlockPainter.flexItemCount(block)
                for index in 0..<count {
                    if let flexItem = WebCore.Paint.BlockPainter.flexItemAt(block, index) {
                        paintChildWithAdjustedInfoSwift(block, paintInfo, scrolledOffset, flexItem, .StackingContainer)
                    }
                }
            } else if !WebCore.Paint.BlockPainter.shouldSkipPaintingMathMLChildren(block) {
                let takesFloatsLast = isNonPaintingTraversalPhaseSwift(savedPhase)
                var node = block.firstChild()
                while let current = node {
                    if let child = current.asRenderBox(), !(takesFloatsLast && child.isFloating()) {
                        paintChildWithAdjustedInfoSwift(block, paintInfo, scrolledOffset, child)
                    }
                    node = current.nextSibling()
                }
                if takesFloatsLast {
                    node = block.firstChild()
                    while let current = node {
                        if let child = current.asRenderBox(), child.isFloating() {
                            paintChildWithAdjustedInfoSwift(block, paintInfo, scrolledOffset, child)
                        }
                        node = current.nextSibling()
                    }
                }
            }
            paintInfo.setPhase(savedPhase)
            paintInfo.setSubtreePaintRoot(savedRoot)
            paintInfo.setPaintBehavior(savedBehavior)
        }
    }

    private static func paintObjectSwift(
        _ block: WebCore.RenderBlock,
        _ paintInfo: WebCore.PaintInfoView,
        _ paintOffset: WebCore.LayoutPoint
    ) {
        let action = paintBeforeContentsSwift(block, paintInfo, paintOffset)
        if action == .Stop {
            return
        }
        if action == .Paint {
            paintContentsSwift(block, paintInfo, scrolledPaintOffsetSwift(block, paintOffset))
        }
        paintAfterContentsSwift(block, paintInfo, paintOffset)
    }

    private static func paintSubtreeSwift(
        _ root: WebCore.RenderBlock,
        _ paintInfo: WebCore.PaintInfoView,
        _ rootPaintOffset: WebCore.LayoutPoint,
        _ floatOrder: WebCore.Paint.PaintOrderIterator.FloatOrder
    ) {
        var iterator = WebCore.Paint.PaintOrderIterator(root, rootPaintOffset, .Forward, floatOrder)
        var walker = SubtreeWalker()

        while !iterator.atEnd() {
            defer { iterator.advance() }

            let block = iterator.block()
            let paintOffset = iterator.paintOffset()
            let event = iterator.event()

            if event == .EnterBlock {
                assert(walker.parentStack.count == iterator.depth() - 1)
                let enclosingBlock = iterator.enclosingBlock()
                if enclosingBlock != nil && isExcludedFromNormalFlowPaintingSwift(block) {
                    iterator.skipBlock()
                    continue
                }
                if block.isRenderListItem() && block.logicalHeight().rawValue() == 0 && block.hasNonVisibleOverflow() {
                    iterator.skipBlock()
                    continue
                }
                if iterator.isStackingContainer() {
                    // On a repeated walk the stacking container's own entry is on top. Nested ones are gone by then.
                    let isFirstWalk =
                        walker.stackingContainerStack.isEmpty
                        || walker.stackingContainerStack[walker.stackingContainerStack.count - 1].depth != iterator.depth()
                    if isFirstWalk {
                        guard let enclosing = enclosingBlock else {
                            preconditionFailure("Stacking container must have an enclosing block")
                        }
                        if !walker.beginStackingContainer(block, enclosing, paintOffset, iterator.depth(), paintInfo) {
                            iterator.skipBlock()
                            continue
                        }
                    }
                    // The paint info was set up by beginStackingContainer(), with the phase of the walk.
                    walker.pushParent(nil, paintInfo)
                } else {
                    walker.pushParent(enclosingBlock, paintInfo)
                }

                if isVisualContentClippedOutSwift(block, paintInfo.asConst(), paintOffset) {
                    walker.popParent(paintInfo)
                    // Every walk would be clipped out the same way.
                    if iterator.isStackingContainer() {
                        walker.endStackingContainer(paintInfo)
                    }
                    iterator.skipBlock()
                    continue
                }

                walker.setCurrentParentPushedClip(block.pushContentsClipImpl(paintInfo, paintOffset))
                continue
            }

            assert(walker.parentStack.count == iterator.depth())

            switch event {
            case .EnterBlock:
                assertionFailure()
            case .BeforeContents:
                switch paintBeforeContentsSwift(block, paintInfo, paintOffset) {
                case .Paint:
                    break
                case .Skip:
                    iterator.skipContents()
                case .Stop:
                    iterator.skipToLeave()
                @unknown default:
                    assertionFailure()
                }
            case .InlineContent:
                // Inline content gets the block's own paint info. It adjusts it for blocks-in-inline itself.
                paintInlineChildrenSwift(block, paintInfo, iterator.scrolledOffset())
            case .Child:
                let paintType: WebCore.Paint.BlockPainter.PaintBlockType = block.isRenderBlockFlow() ? .Block : .StackingContainer
                paintChildWithAdjustedInfoSwift(block, paintInfo, iterator.scrolledOffset(), iterator.child(), paintType)
            case .AfterContents:
                paintAfterContentsSwift(block, paintInfo, paintOffset)
            case .LeaveBlock:
                let currentParent = walker.currentParent
                if currentParent.pushedClip {
                    block.popContentsClipImpl(paintInfo, currentParent.phase, paintOffset)
                }
                paintOverflowControlsSwift(block, paintInfo.asConst(), currentParent.phase, paintOffset)
                walker.popParent(paintInfo)
                if iterator.isStackingContainer() {
                    let lastIndex = walker.stackingContainerStack.count - 1
                    assert(walker.stackingContainerStack[lastIndex].depth == iterator.depth())
                    if let currentPhaseIndex = walker.stackingContainerStack[lastIndex].phaseIndex,
                        currentPhaseIndex + 1 < stackingContainerPhaseCount
                    {
                        let nextPhaseIndex = currentPhaseIndex + 1
                        walker.stackingContainerStack[lastIndex].phaseIndex = nextPhaseIndex
                        paintInfo.setPhase(stackingContainerPhase(at: nextPhaseIndex))
                        iterator.reenterBlock()
                        break
                    }
                    walker.endStackingContainer(paintInfo)
                }
            @unknown default:
                assertionFailure()
            }
        }

        assert(walker.parentStack.isEmpty)
        assert(walker.stackingContainerStack.isEmpty)
    }

    private static func paintSwift(
        _ block: WebCore.RenderBlock,
        _ paintInfo: WebCore.PaintInfoView,
        _ paintOffset: WebCore.LayoutPoint
    ) {
        // Inline content is painted the same way with or without the walk, so it only pays off for blocks with block children.
        // List items paint their outside marker in the walk.
        let hasChildrenToWalk = !block.childrenInline() || block.isRenderListItem()
        if hasChildrenToWalk && WebCore.Paint.PaintOrderIterator.canIterate(block) {
            // The non-painting traversal phases walk the tree once, so they take the floats after the other children.
            let floatOrder: WebCore.Paint.PaintOrderIterator.FloatOrder =
                isNonPaintingTraversalPhaseSwift(paintInfo.phase()) ? .AfterOtherChildren : .TreeOrder
            paintSubtreeSwift(block, paintInfo, paintOffset, floatOrder)
            return
        }

        let adjustedPaintOffset = paintOffset + block.location()
        if isVisualContentClippedOutSwift(block, paintInfo.asConst(), adjustedPaintOffset) {
            return
        }

        let phase = paintInfo.phase()
        let pushedClip = block.pushContentsClipImpl(paintInfo, adjustedPaintOffset)
        block.paintObjectDirect(paintInfo, adjustedPaintOffset)
        if pushedClip {
            block.popContentsClipImpl(paintInfo, phase, adjustedPaintOffset)
        }

        paintOverflowControlsSwift(block, paintInfo.asConst(), phase, adjustedPaintOffset)
    }

    // MARK: - BlockPainter Implementation

    @cxx
    @implementation
    static func isExcludedFromNormalFlowPainting(_ child: borrowing WebCore.RenderBox) -> Bool {
        isExcludedFromNormalFlowPaintingSwift(copy child)
    }

    @cxx
    @implementation
    static func isNonPaintingTraversalPhase(_ phase: WebCore.PaintPhase) -> Bool {
        isNonPaintingTraversalPhaseSwift(phase)
    }

    @cxx
    @implementation
    static func adjustPaintInfoForBlockChildrenImpl(
        _ block: borrowing WebCore.RenderBlock,
        _ paintInfo: WebCore.PaintInfoView
    ) {
        adjustPaintInfoForBlockChildrenSwift(copy block, paintInfo)
    }

    @cxx
    @implementation
    static func isVisualContentClippedOutImpl(
        _ block: borrowing WebCore.RenderBlock,
        _ paintInfo: WebCore.ConstPaintInfoView,
        _ adjustedPaintOffset: WebCore.LayoutPoint
    ) -> Bool {
        isVisualContentClippedOutSwift(copy block, paintInfo, adjustedPaintOffset)
    }

    @cxx
    @implementation
    static func paintOverflowControlsImpl(
        _ block: borrowing WebCore.RenderBlock,
        _ paintInfo: WebCore.ConstPaintInfoView,
        _ phase: WebCore.PaintPhase,
        _ adjustedPaintOffset: WebCore.LayoutPoint
    ) {
        paintOverflowControlsSwift(copy block, paintInfo, phase, adjustedPaintOffset)
    }

    @cxx
    @implementation
    static func paintImpl(
        _ block: WebCore.RenderBlock,
        _ paintInfo: WebCore.PaintInfoView,
        _ paintOffset: WebCore.LayoutPoint
    ) {
        paintSwift(block, paintInfo, paintOffset)
    }

    @cxx
    @implementation
    static func paintObjectImpl(
        _ block: WebCore.RenderBlock,
        _ paintInfo: WebCore.PaintInfoView,
        _ paintOffset: WebCore.LayoutPoint
    ) {
        paintObjectSwift(block, paintInfo, paintOffset)
    }

    @cxx
    @implementation
    static func paintBeforeContentsImpl(
        _ block: WebCore.RenderBlock,
        _ paintInfo: WebCore.PaintInfoView,
        _ paintOffset: WebCore.LayoutPoint
    ) -> WebCore.Paint.BlockPainter.ContentsAction {
        paintBeforeContentsSwift(block, paintInfo, paintOffset)
    }

    @cxx
    @implementation
    static func paintAfterContentsImpl(
        _ block: WebCore.RenderBlock,
        _ paintInfo: WebCore.PaintInfoView,
        _ paintOffset: WebCore.LayoutPoint
    ) {
        paintAfterContentsSwift(block, paintInfo, paintOffset)
    }

    @cxx
    @implementation
    static func paintInlineChildrenImpl(
        _ block: WebCore.RenderBlock,
        _ paintInfo: WebCore.PaintInfoView,
        _ scrolledOffset: WebCore.LayoutPoint
    ) {
        paintInlineChildrenSwift(block, paintInfo, scrolledOffset)
    }

    @cxx
    @implementation
    static func paintChildrenImpl(
        _ block: WebCore.RenderBlock,
        _ paintInfo: WebCore.PaintInfoView,
        _ scrolledOffset: WebCore.LayoutPoint,
        _ paintInfoForChildren: WebCore.PaintInfoView
    ) {
        paintChildrenSwift(block, paintInfo, scrolledOffset, paintInfoForChildren)
    }

    @cxx
    @implementation
    static func paintChildImpl(
        _ block: WebCore.RenderBlock,
        _ paintInfo: WebCore.PaintInfoView,
        _ scrolledOffset: WebCore.LayoutPoint,
        _ child: WebCore.RenderBox,
        _ paintInfoForChild: WebCore.PaintInfoView,
        _ paintType: WebCore.Paint.BlockPainter.PaintBlockType
    ) {
        paintChildSwift(block, paintInfo, scrolledOffset, child, paintInfoForChild, paintType)
    }

    @cxx
    @implementation
    static func paintFloatImpl(
        _ paintInfo: WebCore.PaintInfoView,
        _ floatBox: WebCore.RenderBox,
        _ floatBoxLocation: WebCore.LayoutPoint
    ) {
        paintFloatSwift(paintInfo, floatBox, floatBoxLocation)
    }

    @cxx
    @implementation
    static func paintBlockLevelContentInInlineImpl(
        _ block: WebCore.RenderBlock,
        _ paintInfo: WebCore.PaintInfoView,
        _ paintOffset: WebCore.LayoutPoint
    ) {
        paintBlockLevelContentInInlineSwift(block, paintInfo, paintOffset)
    }
}
