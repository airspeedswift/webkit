// Copyright (C) 1999 Lars Knoll (knoll@kde.org)
//           (C) 1999 Antti Koivisto (koivisto@kde.org)
//           (C) 2007 David Smith (catfish.man@gmail.com)
// Copyright (C) 2003-2026 Apple Inc. All rights reserved.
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

// MARK: - Private Geometry & LayoutUnit Helpers

private func maxLayoutUnit(_ a: WebCore.LayoutUnit, _ b: WebCore.LayoutUnit) -> WebCore.LayoutUnit {
    a.rawValue() > b.rawValue() ? a : b
}

private func minLayoutUnit(_ a: WebCore.LayoutUnit, _ b: WebCore.LayoutUnit) -> WebCore.LayoutUnit {
    a.rawValue() < b.rawValue() ? a : b
}

private func halfLayoutUnit(_ value: WebCore.LayoutUnit) -> WebCore.LayoutUnit {
    WebCore.LayoutUnit.fromRawValue(value.rawValue() / 2)
}

private func zeroLayoutUnit() -> WebCore.LayoutUnit {
    WebCore.LayoutUnit()
}

private func optionalLayoutUnit(_ value: WebCore.LayoutUnit?) -> WebCore.RenderBox.OptionalLayoutUnit {
    guard let value else {
        return .init()
    }
    return .init(value)
}

private func toFloatRect(_ rect: WebCore.LayoutRect) -> WebCore.FloatRect {
    WebCore.FloatRect(rect.x().toFloat(), rect.y().toFloat(), rect.width().toFloat(), rect.height().toFloat())
}

// The offset of one of the out-of-flow boxes of the block from the block. An out-of-flow box in an inline box is positioned relative
// to the inline box, which is in the coordinate space of its own containing block.
private func offsetFromBlock(
    _ block: WebCore.RenderBlock,
    _ outOfFlowBox: WebCore.RenderBox
) -> WebCore.LayoutSize {
    let outOfFlowObj = outOfFlowBox as WebCore.RenderObject
    guard let container = outOfFlowObj.containerSwift(),
        let inlineBox = (container).asRenderBoxModelObject(),
        (inlineBox as WebCore.RenderObject).isInlineBox(),
        outOfFlowObj.isOutOfFlowPositioned()
    else {
        return outOfFlowBox.locationOffset()
    }

    let firstFragmentLocation = inlineBox.blockStartRelativeFirstFragmentBorderBoxRect().location()
    var offset = WebCore.LayoutSize(
        outOfFlowBox.locationOffset().width() + firstFragmentLocation.x(),
        outOfFlowBox.locationOffset().height() + firstFragmentLocation.y()
    )
    var containingBlock = (inlineBox as WebCore.RenderObject).containingBlockSwift()
    let blockObj = block as WebCore.RenderObject
    while let cb = containingBlock, !WebCore.RenderObject.isSameRenderer(cb as WebCore.RenderObject, blockObj) {
        let cbOffset = cb.locationOffset()
        offset = WebCore.LayoutSize(offset.width() + cbOffset.width(), offset.height() + cbOffset.height())
        containingBlock = (cb as WebCore.RenderObject).containingBlockSwift()
    }
    return offset
}

private func markFixedPositionBoxForLayoutIfNeeded(
    _ positionedChild: WebCore.RenderBox,
    _ containingBlock: WebCore.RenderBoxModelObject
) {
    let childObj = positionedChild as WebCore.RenderObject
    if childObj[.Style].position() != .Fixed {
        return
    }

    let cbHorizontal = (containingBlock as WebCore.RenderObject).isHorizontalWritingMode()
    let hasStaticBlockPosition = childObj[.Style].hasStaticBlockPosition(cbHorizontal)
    let hasStaticInlinePosition = childObj[.Style].hasStaticInlinePosition(cbHorizontal)
    if !hasStaticBlockPosition && !hasStaticInlinePosition {
        return
    }

    var parent = childObj.parent()
    while let current = parent {
        let currentObj = current as WebCore.RenderObject
        if currentObj.isRenderView() || currentObj[.Style].position() == .Absolute {
            break
        }
        parent = currentObj.parent()
    }
    guard let absoluteAncestor = parent, (absoluteAncestor as WebCore.RenderObject)[.Style].position() == .Absolute else {
        return
    }

    if hasStaticInlinePosition {
        var computedValues = WebCore.RenderBox.LogicalExtentComputedValues()
        positionedChild.computeLogicalWidth(&computedValues)
        let newLeft = computedValues.position
        if newLeft.rawValue() != positionedChild.logicalLeft().rawValue() {
            (positionedChild as WebCore.RenderElement).setChildNeedsLayout(.OnlyThis)
        }
    } else if hasStaticBlockPosition {
        let logicalTop = positionedChild.logicalTop()
        if logicalTop.rawValue() != positionedChild.computeLogicalHeight(positionedChild.logicalHeight(), logicalTop).position.rawValue() {
            (positionedChild as WebCore.RenderElement).setChildNeedsLayout(.OnlyThis)
        }
    }
}

extension WebCore.RenderBlock {
    private func isEditingBoundary(_ ancestor: WebCore.RenderElement?, _ child: WebCore.RenderBox) -> Bool {
        guard let ancestor else {
            return true
        }
        let ancestorObj = ancestor as WebCore.RenderObject
        guard let ancestorParent = ancestorObj.parent() else {
            return true
        }
        if ancestorObj.hasLayer() && (ancestorParent as WebCore.RenderObject).isRenderView() {
            return true
        }
        guard let elemA = ancestorObj.asRenderElement()?.nonPseudoElement(),
            let elemB = (child as WebCore.RenderElement).nonPseudoElement()
        else {
            return false
        }
        return elemA.hasEditableStyle() == elemB.hasEditableStyle()
    }

    private func isChildHitTestCandidate(_ box: WebCore.RenderBox, _ source: WebCore.HitTestSource) -> Bool {
        let boxObj = box as WebCore.RenderObject
        let isVisible =
            source == .Script
            ? boxObj[.Style].visibility() == .Visible
            : WebCore.RenderBlock.isUsedVisibilityVisible(boxObj)
        return box.borderBoxHeight().rawValue() != 0
            && isVisible
            && !boxObj.isOutOfFlowPositioned()
            && !boxObj.isRenderFragmentedFlow()
    }

    private func isRenderBlockFlowOrRenderButton(_ renderElement: WebCore.RenderElement) -> Bool {
        // We include isRenderButton in this check because buttons are implemented
        // using flex box but should still support first-line|first-letter.
        // The flex box and specs require that flex box and grid do not support
        // first-line|first-letter, though.
        // FIXME: Remove when buttons are implemented with align-items instead of
        // flex box.
        let obj = renderElement as WebCore.RenderObject
        return obj.isRenderBlockFlow() || obj.isRenderButton()
    }

    private func findFirstLetterBlock(_ start: WebCore.RenderBlock) -> WebCore.RenderBlock? {
        var firstLetterBlock: WebCore.RenderBlock = start
        while true {
            let blockObj = firstLetterBlock as WebCore.RenderObject
            let blockElem = firstLetterBlock as WebCore.RenderElement
            let canHaveFirstLetterRenderer =
                blockObj[.Style].hasFirstLetterPseudoStyle()
                && blockElem.canHaveGeneratedChildren()
                && isRenderBlockFlowOrRenderButton(blockElem)
            if canHaveFirstLetterRenderer {
                return firstLetterBlock
            }

            guard let parentElement = blockObj.parent() else {
                return nil
            }
            let parentObj = parentElement as WebCore.RenderObject
            if blockObj.isBlockLevelReplacedOrAtomicInline()
                || !WebCore.RenderObject.isSameRenderer(parentElement.firstChild(), blockObj)
                || !isRenderBlockFlowOrRenderButton(parentElement)
            {
                return nil
            }
            guard let parentBlock = parentObj.asRenderBlock() else {
                return nil
            }
            firstLetterBlock = parentBlock
        }
    }

    private func canComputeFragmentRangeForBox(
        _ parentBlock: WebCore.RenderBlock,
        _ childBox: WebCore.RenderBox,
        _ enclosingFragmentedFlow: WebCore.RenderFragmentedFlow
    ) -> Bool {
        if !enclosingFragmentedFlow.hasFragments() {
            return false
        }
        if !childBox.canHaveOutsideFragmentRange() {
            return false
        }
        return enclosingFragmentedFlow.hasCachedFragmentRangeForBox(parentBlock as WebCore.RenderBox)
    }

    // MARK: - Internal Pure-Swift Helpers (Shared by @cxx @implementation Entry Points)

    fileprivate static func isUsedVisibilityVisible(_ obj: WebCore.RenderObject) -> Bool {
        if let elem = obj.asRenderElement() ?? obj.parent() {
            if elem.isForceHiddenByLineClamp() || obj[.Style].isForceHidden() {
                return false
            }
        }
        return obj[.Style].visibility() == .Visible
    }

    fileprivate static func hasNonPseudoElement(_ obj: WebCore.RenderObject) -> Bool {
        obj.asRenderElement()?.nonPseudoElement() != nil
    }

    @inline(always)
    fileprivate func styleDisplayIsBlockFlowRoot() -> Bool { self[.Style].display().value == .BlockFlowRoot }
    @inline(always)
    fileprivate func styleDisplayIsFlexOrGrid() -> Bool {
        self[.Style].display().isFlexibleBoxIncludingDeprecatedOrGridFormattingContextBox()
    }
    @inline(always)
    fileprivate func styleIsSubgridInEitherAxis() -> Bool { isSubgridInEitherAxis() }
    @inline(always)
    fileprivate func styleAlignContentIsNormal() -> Bool { self[.Style].alignContentIsNormal() }
    @inline(always)
    fileprivate func styleColumnSpanIsAll() -> Bool { self[.Style].columnSpan() == .All }
    fileprivate func styleHasLineAlign() -> Bool { self[.Style].lineAlign() != .None }
    fileprivate func styleWhiteSpacePreservesNewlines() -> Bool {
        let ws = self[.Style].whiteSpaceCollapse()
        return ws == .Preserve || ws == .PreserveBreaks
    }
    fileprivate func styleTextWrapIsNoWrap() -> Bool { self[.Style].textWrapMode() == .NoWrap }
    fileprivate func styleLogicalTopIsAuto() -> Bool { self[.Style].logicalTopIsAuto() }
    fileprivate func styleLogicalBottomIsAuto() -> Bool { self[.Style].logicalBottomIsAuto() }
    fileprivate func styleFlexBasisIsAuto() -> Bool { self[.Style].flexBasisIsAuto() }
    fileprivate func styleLogicalWidthIsFixed() -> Bool { self[.Style].logicalWidth().isFixed() }
    fileprivate func styleLogicalWidthIsSpecified() -> Bool { self[.Style].logicalWidth().isSpecified() }
    fileprivate func styleLogicalHeightIsFixed() -> Bool { self[.Style].logicalHeight().isFixed() }
    fileprivate func styleLogicalHeightIsAutoOrIntrinsic() -> Bool {
        let h = self[.Style].logicalHeight()
        return h.isAuto() || h.isIntrinsic()
    }
    fileprivate func styleLogicalHeightIsPercentOrCalculated() -> Bool { self[.Style].logicalHeight().isPercentOrCalculated() }
    fileprivate func styleLogicalHeightIsStretch() -> Bool { self[.Style].logicalHeight().isStretch() }
    fileprivate func styleLogicalHeightIsSpecified() -> Bool { self[.Style].logicalHeight().isSpecified() }
    fileprivate func styleHasFirstLetterPseudoStyle() -> Bool { self[.Style].hasFirstLetterPseudoStyle() }
    fileprivate func styleIsListMarkerStyle() -> Bool { self[.Style].isListMarkerStyle() }
    fileprivate func hasElement() -> Bool { (self as WebCore.RenderElement).element() != nil }
    fileprivate func hasRootEditableElement() -> Bool {
        (self as WebCore.RenderElement).element()?.isRootEditableElement() ?? false
    }
    fileprivate func isSkippedContentRootForSelf() -> Bool {
        WebCore.RenderBlock.isSkippedContentRootForLayout(self as WebCore.RenderBox)
    }
    fileprivate func styleLogicalWidthIsMaxContent() -> Bool { self[.Style].logicalWidth().isMaxContent() }
    fileprivate func styleLogicalWidthIsMinContent() -> Bool { self[.Style].logicalWidth().isMinContent() }
    fileprivate func isOwnUsedVisibilityVisible() -> Bool {
        WebCore.RenderBlock.isUsedVisibilityVisible(self as WebCore.RenderObject)
    }

    fileprivate func hasLayoutState() -> Bool { layoutStateInfo().hasLayoutState }
    fileprivate func layoutStateIsPaginatedForSelf() -> Bool { layoutStateInfo().isPaginated }
    fileprivate func layoutStateRendererIsSelf() -> Bool { layoutStateInfo().rendererIsSelf }
    fileprivate func layoutStatePageLogicalHeightChanged() -> Bool { layoutStateInfo().pageLogicalHeightChanged }
    fileprivate func layoutStateNeedsBlockDirectionLocationSetBeforeLayout(_: WebCore.RenderBox) -> Bool {
        layoutStateInfo().needsBlockDirectionLocationSetBeforeLayout
    }
    fileprivate func layoutStatePageLogicalHeight() -> WebCore.LayoutUnit { layoutStateInfo().pageLogicalHeight }
    fileprivate func layoutStateLayoutOffset() -> WebCore.LayoutSize { layoutStateInfo().layoutOffset }
    fileprivate func layoutStateLineGridOffset() -> WebCore.LayoutSize { layoutStateInfo().lineGridOffset }
    fileprivate func layoutStateLineGrid() -> WebCore.RenderBlock? { layoutStateLineGridForSwift() }
    fileprivate func layoutStateOffsetMinusPageOffset() -> WebCore.LayoutSize {
        let info = layoutStateInfo()
        return WebCore.LayoutSize(
            info.layoutOffset.width() - info.pageOffset.width(),
            info.layoutOffset.height() - info.pageOffset.height()
        )
    }

    fileprivate func renderBoxBorderTop() -> WebCore.LayoutUnit { renderBoxBorderTopForSwift() }
    fileprivate func renderBoxBorderLeft() -> WebCore.LayoutUnit { renderBoxBorderLeftForSwift() }
    fileprivate func renderBoxBorderBottom() -> WebCore.LayoutUnit { renderBoxBorderBottomForSwift() }
    fileprivate func renderBoxBorderRight() -> WebCore.LayoutUnit { renderBoxBorderRightForSwift() }
    fileprivate func renderBoxBorderBefore() -> WebCore.LayoutUnit { renderBoxBorderBeforeForSwift() }
}

extension WebCore.RenderBlock {
    internal func childrenPreventSelfCollapsingImpl() -> Bool {
        // Whether or not we collapse is dependent on whether all our normal flow children
        // are also self-collapsing.
        var child = firstChildBox()
        while let current = child {
            let childObj = current as WebCore.RenderObject
            if !childObj.isFloatingOrOutOfFlowPositioned() && !current.isSelfCollapsingBlock() {
                return true
            }
            child = current.nextSiblingBox()
        }
        return false
    }

    fileprivate func isSelfCollapsingBlockImpl() -> Bool {
        // We are not self-collapsing if we
        // (a) have a non-zero height according to layout (an optimization to avoid wasting time)
        // (b) are a table,
        // (c) have border/padding,
        // (d) have a min-height
        // (e) have specified that one of our margins can't collapse using a CSS extension
        let obj = self as WebCore.RenderObject
        if obj.isOutOfFlowPositioned() {
            return false
        }

        if logicalHeight().rawValue() > 0
            || obj.isRenderTable()
            || borderAndPaddingLogicalHeight().rawValue() != 0
            || styleLogicalMinHeightIsPositiveForSelfCollapsing()
        {
            return false
        }

        let heightIsZeroOrAuto: Bool
        switch styleLogicalHeightSelfCollapsingKind() {
        case .ZeroOrAuto:
            heightIsZeroOrAuto = true
        case .NonZeroPercentageOrCalc:
            // While in quirks mode there's always a fixed height ancestor to resolve percent value against (ICB),
            // in standards mode we can only use the containing block.
            if obj.document().inQuirksMode() {
                heightIsZeroOrAuto = false
            } else if let cb = obj.containingBlockSwift() {
                let cbObj = cb as WebCore.RenderObject
                heightIsZeroOrAuto = cbObj.isRenderView() || !cb.styleLogicalHeightIsFixed()
            } else {
                assertionFailure()
                heightIsZeroOrAuto = false
            }
        case .Other:
            heightIsZeroOrAuto = false
        @unknown default:
            heightIsZeroOrAuto = false
        }

        if heightIsZeroOrAuto {
            // If the height is 0 or auto, then whether or not we are a self-collapsing block depends
            // on whether we have content that is all self-collapsing or not.
            return !createsNewFormattingContextImpl() && !callChildrenPreventSelfCollapsing()
        }

        return false
    }

    fileprivate func sizesAffectedByScrollbarsForSubtreeRootImpl() -> WebCore.RenderBlock.LogicalBoxAxisSet {
        let obj = self as WebCore.RenderObject
        if obj.isRenderView() {
            return WebCore.RenderBlock.LogicalBoxAxisSet()
        }

        // FIXME: This list contains content that should be supported
        // but need additional invesigation to get working correctly.
        if obj.writingMode().computedTextDirection() == .RTL {
            return WebCore.RenderBlock.LogicalBoxAxisSet()
        }

        if layoutContextHasSubtreeScrollbarChangesState() {
            return WebCore.RenderBlock.LogicalBoxAxisSet()
        }

        var result = WebCore.RenderBlock.LogicalBoxAxisSet()
        if styleLogicalWidthAffectedByInlineScrollbar() || sizesLogicalWidthToFitContent() {
            result.add(WebCore.RenderBlock.LogicalBoxAxisSet(WebCore.LogicalBoxAxis.Inline))
        }

        let heightIsAutoOrIntrinsic = styleLogicalHeightIsAutoOrIntrinsic()
        if self[.Style].display().isFlexibleBox() && (self as WebCore.RenderElement).isBlockLevelBox() && heightIsAutoOrIntrinsic {
            result.add(WebCore.RenderBlock.LogicalBoxAxisSet(WebCore.LogicalBoxAxis.Block))
        }
        if obj.isRenderGrid() && heightIsAutoOrIntrinsic {
            result.add(WebCore.RenderBlock.LogicalBoxAxisSet(WebCore.LogicalBoxAxis.Block))
        }
        return result
    }

    fileprivate func canContainDescendantScrollbarChangesImpl() -> Bool {
        layoutContextHasSubtreeScrollbarChangesState() && styleLogicalWidthIsFixed()
    }

    fileprivate func clearLayoutOverflowImpl() {
        if !hasRenderOverflow() {
            return
        }

        if visualOverflowRect() == borderBoxRect() {
            // FIXME: Implement complete solution for fragments overflow.
            clearOverflow()
            return
        }

        setOverflowLayoutRectAndContentArea(borderBoxRect(), blockStartRelativeContentBoxRect())
    }

    fileprivate func addVisualOverflowFromThemeImpl() {
        let obj = self as WebCore.RenderObject
        if self[.Style].usedAppearance() == .None {
            return
        }

        let inflatedRect = adjustRepaintRectForTheme(toFloatRect(borderBoxRect()))
        addVisualOverflow(WebCore.LayoutRect(WebCore.snappedIntRect(WebCore.LayoutRect(inflatedRect))))

        if let fragmentedFlow = obj.enclosingFragmentedFlow() {
            fragmentedFlow.addFragmentsVisualOverflowFromTheme(self)
        }
    }

    internal func computeInFlowOverflowImpl(
        _ contentArea: WebCore.LayoutRect,
        _ options: WebCore.RenderBox.ComputeOverflowOptionSet
    ) {
        // Overflow is always relative to the border-box of the element in question.
        // Therefore, if the element has a vertical scrollbar placed on the left, an overflow rect at x=2px would conceptually intersect the scrollbar.
        clearOverflow()
        addOverflowFromInFlowChildrenForSwift(options)

        if hasPotentiallyScrollableOverflow() || (self as WebCore.RenderObject).isRenderView() {
            if !blockStartRelativeContentBoxRect().contains(contentArea) {
                ensureOverflowForSwift()
            }
            if hasRenderOverflow() {
                addContentOverflowToRenderOverflow(contentArea)
                addLayoutOverflow(scrollablePaddingAreaOverflowRect())
            }
        }

        // Add visual overflow from box-shadow, border-image-outset and outline.
        addVisualEffectOverflow()

        // Add visual overflow from theme.
        addVisualOverflowFromThemeImpl()
    }

    /// Adds layout overflow contributed by a single out-of-flow descendant box.
    @cxx
    @implementation
    public func addOverflowFromOutOfFlowBoxSwift(_ outOfFlowBox: WebCore.RenderBox) {
        // Fixed positioned elements don't contribute to layout overflow, since they don't scroll with the content.
        if outOfFlowBox[.Style].position() == .Absolute {
            addOverflowWithRendererOffsetForSwift(outOfFlowBox, offsetFromBlock(self, outOfFlowBox))
        }
    }

    fileprivate func addOverflowFromOutOfFlowBoxesImpl() {
        forEachOutOfFlowBoxForOverflow()
    }

    fileprivate func setLogicalLeftForChildImpl(
        _ child: WebCore.RenderBox,
        _ logicalLeft: WebCore.LayoutUnit,
        _ applyDelta: WebCore.RenderBlock.ApplyLayoutDeltaMode
    ) {
        let obj = self as WebCore.RenderObject
        if obj.isHorizontalWritingMode() {
            if applyDelta == WebCore.RenderBlock.ApplyLayoutDelta {
                addLayoutDeltaToContext(WebCore.LayoutSize(child.x() - logicalLeft, zeroLayoutUnit()))
            }
            child.setX(logicalLeft)
        } else {
            if applyDelta == WebCore.RenderBlock.ApplyLayoutDelta {
                addLayoutDeltaToContext(WebCore.LayoutSize(zeroLayoutUnit(), child.y() - logicalLeft))
            }
            child.setY(logicalLeft)
        }
    }

    fileprivate func setLogicalTopForChildImpl(
        _ child: WebCore.RenderBox,
        _ logicalTop: WebCore.LayoutUnit,
        _ applyDelta: WebCore.RenderBlock.ApplyLayoutDeltaMode
    ) {
        let obj = self as WebCore.RenderObject
        if obj.isHorizontalWritingMode() {
            if applyDelta == WebCore.RenderBlock.ApplyLayoutDelta {
                addLayoutDeltaToContext(WebCore.LayoutSize(zeroLayoutUnit(), child.y() - logicalTop))
            }
            child.setY(logicalTop)
        } else {
            if applyDelta == WebCore.RenderBlock.ApplyLayoutDelta {
                addLayoutDeltaToContext(WebCore.LayoutSize(child.x() - logicalTop, zeroLayoutUnit()))
            }
            child.setX(logicalTop)
        }
    }

    fileprivate func canPerformSimplifiedLayoutImpl() -> Bool {
        let obj = self as WebCore.RenderObject
        if obj.selfNeedsLayout() || obj.normalChildNeedsLayout() || obj.outOfFlowChildNeedsStaticPositionLayout() {
            return false
        }
        if obj.wasSkippedDuringLastLayoutDueToContentVisibility().value ?? false {
            return false
        }
        if isSkippedContentRootForSelf()
            && (obj.outOfFlowChildNeedsLayout() || (self as WebCore.RenderElement).canContainFixedPositionObjectsForSwift())
        {
            return false
        }
        if isSkippedContentRootForSelf(), let first = (self as WebCore.RenderElement).firstChild() {
            if first.wasSkippedDuringLastLayoutDueToContentVisibility().value ?? false {
                return false
            }
        }
        return obj.outOfFlowChildNeedsLayout() || obj.needsSimplifiedNormalFlowLayout()
    }

    fileprivate func simplifiedLayoutBodyImpl() -> Bool {
        let obj = self as WebCore.RenderObject
        var didOutOfFlowMovement = false
        if obj.needsOutOfFlowMovementLayout() {
            if !tryLayoutDoingOutOfFlowMovementOnly() {
                return false
            }
            didOutOfFlowMovement = true
        }

        // Lay out positioned descendants or objects that just need to recompute overflow.
        if obj.needsSimplifiedNormalFlowLayout() {
            callSimplifiedNormalFlowLayout()
        }

        // Recompute our overflow information.
        // FIXME: Skip recalculation if we didn't actually relayout our in-flow boxes and don't have cached overflow.
        let contentArea = hasRenderOverflow() ? renderOverflowContentArea() : blockStartRelativeContentBoxRect()
        callComputeInFlowOverflow(
            contentArea,
            WebCore.RenderBox.ComputeOverflowOptionSet(WebCore.RenderBox.ComputeOverflowOptions.RecomputeFloats)
        )

        // Lay out our positioned objects if our positioned child bit is set.
        // Also, if an absolute position element inside a relative positioned container moves, and the absolute element has a fixed position
        // child, neither the fixed element nor its container learn of the movement since outOfFlowChildNeedsLayout() is only marked as far as the
        // relative positioned container. So if we can have fixed pos objects in our positioned objects list check if any of them
        // are statically positioned and thus need to move with their absolute ancestors.
        let canContainFixedPosObjects = (self as WebCore.RenderElement).canContainFixedPositionObjectsForSwift()
        if obj.outOfFlowChildNeedsLayout() || canContainFixedPosObjects {
            let fixedOnly: WebCore.FixedPositionObjectsOnly =
                (!obj.outOfFlowChildNeedsLayout() && canContainFixedPosObjects) ? .Yes : .No
            layoutOutOfFlowBoxesImpl(.No, fixedOnly)
        }
        addOverflowFromOutOfFlowBoxesImpl()

        // Transform-origin depends on box size. When simplified layout doesn't change our
        // dimensions, the transform computed in styleChanged() is still valid.
        // However, tryLayoutDoingOutOfFlowMovementOnly() may change our height, requiring a
        // transform update.
        if didOutOfFlowMovement {
            updateLayerTransform()
        }

        return true
    }

    fileprivate func layoutOutOfFlowBoxImpl(
        _ outOfFlowBox: WebCore.RenderBox,
        _ containingBlock: WebCore.RenderBoxModelObject,
        _ relayoutChildren: WebCore.RelayoutChildren,
        _ fixedPositionObjectsOnly: WebCore.FixedPositionObjectsOnly
    ) {
        let outOfFlowObj = outOfFlowBox as WebCore.RenderObject
        assert(outOfFlowObj.isOutOfFlowPositioned())

        let cbObj = containingBlock as WebCore.RenderObject
        // A box that skips its contents also contains its out-of-flow descendants (layout containment). An inline box can't skip its contents.
        if let cbBox = (cbObj).asRenderBox(), WebCore.RenderBlock.isSkippedContentRootForLayout(cbBox) {
            (outOfFlowBox as WebCore.RenderElement).clearNeedsLayoutForSkippedContent()
            return
        }

        WebCore.RenderBlock.setGridAreaContentSizeIfGrid(containingBlock, outOfFlowBox)

        // An inline box has no fragment range or layout state of its own, so fragmentation and pagination use its block container.
        let enclosingBlock: WebCore.RenderBlock
        if cbObj.isInlineBox() {
            guard let blockContainer = WebCore.RenderBlock.inlineBoxBlockContainer(containingBlock) else {
                assertionFailure()
                return
            }
            enclosingBlock = blockContainer
        } else {
            guard let block = cbObj.asRenderBlock() else {
                assertionFailure()
                return
            }
            enclosingBlock = block
        }

        enclosingBlock.estimateFragmentRangeForBoxChildImpl(outOfFlowBox)

        // A fixed position element with an absolute positioned ancestor has no way of knowing if the latter has changed position. So
        // if this is a fixed position element, mark it for layout if it has an abspos ancestor and needs to move with that ancestor, i.e.
        // it has static position.
        markFixedPositionBoxForLayoutIfNeeded(outOfFlowBox, containingBlock)
        if fixedPositionObjectsOnly == .Yes {
            outOfFlowBox.layoutIfNeeded()
            return
        }

        // When a non-positioned block element moves, it may have positioned children that are implicitly positioned relative to the
        // non-positioned block.  Rather than trying to detect all of these movement cases, we just always lay out positioned
        // objects that are positioned implicitly like this.  Such objects are rare, and so in typical DHTML menu usage (where everything is
        // positioned explicitly) this should not incur a performance penalty.
        let cbHorizontal = cbObj.isHorizontalWritingMode()
        let needsLayout: Bool
        if relayoutChildren == .Yes {
            needsLayout = true
        } else if let parent = outOfFlowObj.parent(),
            WebCore.RenderObject.isSameRenderer(parent as WebCore.RenderObject, cbObj)
        {
            needsLayout = false
        } else if WebCore.RenderBlock.styleHasStaticPosition(outOfFlowObj, cbHorizontal, true) {
            needsLayout = true
        } else if WebCore.RenderBlock.styleHasStaticPosition(outOfFlowObj, !cbHorizontal, true) {
            // FIXME: We could just set the logical left on this out-of-flow box since the box itself does not really need layout (we are just moving an out-of-flow renderer here).
            needsLayout = outOfFlowBox.logicalLeft().rawValue() != WebCore.RenderBlock.computedInlineStaticDistance(outOfFlowBox).rawValue()
        } else {
            needsLayout = false
        }

        if needsLayout {
            (outOfFlowBox as WebCore.RenderElement).setChildNeedsLayout(.OnlyThis)
        }

        // If relayoutChildren is set and the child has percentage padding or an embedded content box, we also need to invalidate the childs pref widths.
        if relayoutChildren == .Yes && outOfFlowBox.shouldInvalidateContentWidths() {
            outOfFlowObj.invalidateContentLogicalWidths(.OnlyThis)
        }

        outOfFlowBox.markForPaginationRelayoutIfNeeded()

        // We don't have to do a full layout.  We just have to update our position. Try that first. If we have shrink-to-fit width
        // and we hit the available width constraint, the layoutIfNeeded() will catch it and do a full layout.
        if outOfFlowObj.needsOutOfFlowMovementLayoutOnly() && outOfFlowBox.tryLayoutDoingOutOfFlowMovementOnly() {
            if WebCore.RenderBlock.isAnchorPositioned(outOfFlowBox) {
                WebCore.RenderBlock.captureAnchorScrollSnapshots(outOfFlowBox)
            }
            // The motion path transform depends on the box's position within its containing block.
            if WebCore.RenderBlock.motionPathNeedsUpdateAfterContainingBlockLayout(outOfFlowBox) {
                outOfFlowBox.updateLayerTransform()
            }
            outOfFlowObj.clearNeedsLayout()
        }

        // If we are paginated or in a line grid, compute a vertical position for our object now.
        // If it's wrong we'll lay out again.
        var oldLogicalTop = zeroLayoutUnit()
        let needsBlockDirectionLocationSetBeforeLayout =
            outOfFlowObj.needsLayout() && enclosingBlock.layoutStateInfo().needsBlockDirectionLocationSetBeforeLayout
        if needsBlockDirectionLocationSetBeforeLayout {
            if cbHorizontal == outOfFlowObj.isHorizontalWritingMode() {
                outOfFlowBox.updateLogicalHeight()
            } else {
                outOfFlowBox.updateLogicalWidth()
            }
            oldLogicalTop = cbHorizontal ? outOfFlowBox.y() : outOfFlowBox.x()
        }

        outOfFlowBox.layoutIfNeeded()

        var layoutChanged = false
        if let parent = outOfFlowObj.parent(),
            let flexibleBox = (parent as WebCore.RenderObject).asRenderFlexibleBox(),
            flexibleBox.setStaticPositionForPositionedLayout(outOfFlowBox)
        {
            // The static position of an abspos child of a flexbox depends on its size
            // (for example, they can be centered). So we may have to reposition the
            // item after layout.
            // FIXME: We could probably avoid a layout here and just reposition?
            layoutChanged = true
        }

        // Lay out again if our estimate was wrong.
        let currentLogicalTop = cbHorizontal ? outOfFlowBox.y() : outOfFlowBox.x()
        if layoutChanged || (needsBlockDirectionLocationSetBeforeLayout && currentLogicalTop.rawValue() != oldLogicalTop.rawValue()) {
            (outOfFlowBox as WebCore.RenderElement).setChildNeedsLayout(.OnlyThis)
            outOfFlowBox.layoutIfNeeded()
        }

        if enclosingBlock.updateFragmentRangeForBoxChildImpl(outOfFlowBox) {
            outOfFlowObj.setNeedsLayout(.OnlyThis)
            outOfFlowBox.layoutIfNeeded()
        }

        if enclosingBlock.layoutStateInfo().isPaginated {
            if let blockFlow = (enclosingBlock as WebCore.RenderObject).asRenderBlockFlow() {
                let offset = offsetFromBlock(enclosingBlock, outOfFlowBox)
                blockFlow.adjustSizeContainmentChildForPagination(
                    outOfFlowBox,
                    outOfFlowObj.isHorizontalWritingMode() ? offset.height() : offset.width()
                )
            }
        }
    }

    /// Lays out a single out-of-flow descendant box.
    @cxx
    @implementation
    public func layoutOutOfFlowBoxSwift(
        _ descendant: WebCore.RenderBox,
        _ relayoutChildren: WebCore.RelayoutChildren,
        _ fixedPositionObjectsOnly: WebCore.FixedPositionObjectsOnly
    ) {
        layoutOutOfFlowBoxImpl(
            descendant,
            self as WebCore.RenderBoxModelObject,
            relayoutChildren,
            fixedPositionObjectsOnly
        )
    }

    fileprivate func layoutOutOfFlowBoxesImpl(
        _ relayoutChildren: WebCore.RelayoutChildren,
        _ fixedPositionObjectsOnly: WebCore.FixedPositionObjectsOnly
    ) {
        // Do not cache outOfFlowDescendants->end() in a local variable, since |outOfFlowDescendants| can be mutated
        // as it is walked. We always need to fetch the new end() value dynamically.
        if !forEachOutOfFlowBoxForLayout(relayoutChildren, fixedPositionObjectsOnly) {
            return
        }
        setOutOfFlowChildNeedsLayoutBitForSwift(false)
    }

    fileprivate func establishesIndependentFormattingContextImpl() -> Bool {
        if establishesIndependentFormattingContextForOwnStyle() {
            return true
        }

        // flow-root "always establishes a new block formatting context for its contents", and "unless otherwise specified,
        // however, establishing a new formatting context creates an independent formatting context."
        // https://drafts.csswg.org/css-display-3/#valdef-display-flow-root
        if styleDisplayIsBlockFlowRoot() {
            return true
        }

        if isGridItem() {
            // Grid items establish a new independent formatting context, unless they're a subgrid
            // https://drafts.csswg.org/css-grid-2/#grid-item-display
            if !styleIsSubgridInEitherAxis() {
                return true
            }
            // Grid lanes layout makes grid items not subgrids.
            return parentIsGridLanes()
        }

        return false
    }

    fileprivate func createsNewFormattingContextImpl() -> Bool {
        let obj = self as WebCore.RenderObject
        let elem = self as WebCore.RenderElement
        // Writing-mode changes establish an independent block formatting context
        // if the box is a block-container.
        // https://drafts.csswg.org/css-writing-modes/#block-flow
        if elem.isBlockContainer() {
            if elem.isWritingModeRoot() || !self[.Style].alignContentIsNormal() {
                return true
            }
        }
        let display = self[.Style].display()
        if display.isFlexibleBoxIncludingDeprecatedOrGridFormattingContextBox()
            || display.value == .BlockFlowRoot
        {
            return true
        }
        if obj.isNonReplacedAtomicInlineLevelBox()
            || isFlexItemIncludingDeprecated()
            || obj.isRenderTable()
            || obj.isRenderTableCell()
            || obj.isRenderTableCaption()
            || obj.isFieldset()
            || obj.isDocumentElementRenderer()
            || obj.isRenderFragmentedFlow()
            || obj.isRenderOrLegacyRenderSVGForeignObject()
            || self[.Style].specifiesColumns()
            || self[.Style].columnSpan() == .All
            || establishesIndependentFormattingContextForOwnStyle()
        {
            return true
        }
        if isGridItem() {
            if !styleIsSubgridInEitherAxis() {
                return true
            }
            return parentIsGridLanes()
        }
        return false
    }

    fileprivate func isSelectionRootImpl() -> Bool {
        let obj = self as WebCore.RenderObject
        if obj.isPseudoElement() {
            return false
        }
        assert(hasElement() || obj.isAnonymous())

        // FIXME: Eventually tables should have to learn how to fill gaps between cells, at least in simple non-spanning cases.
        if obj.isRenderTable() {
            return false
        }

        if obj.isBody()
            || obj.isDocumentElementRenderer()
            || hasNonVisibleOverflow()
            || obj.isPositioned()
            || obj.isFloating()
            || obj.isRenderTableCell()
            || obj.isNonReplacedAtomicInlineLevelBox()
            || obj.isTransformed()
            || obj.hasReflection()
            || (self as WebCore.RenderElement).hasMask()
            || (self as WebCore.RenderElement).isWritingModeRoot()
            || obj.isRenderFragmentedFlow()
            || styleColumnSpanIsAll()
            || isFlexItemIncludingDeprecated()
            || isGridItem()
        {
            return true
        }

        return isSelectionStartRootEditableElement()
    }

    fileprivate func shouldPaintSelectionGapsImpl() -> Bool {
        let obj = self as WebCore.RenderObject
        return obj.selectionState() != .None
            && WebCore.RenderBlock.isUsedVisibilityVisible(obj)
            && isSelectionRootImpl()
    }

    fileprivate func logicalRectToPhysicalRectImpl(
        _ rootBlockPhysicalPosition: WebCore.LayoutPoint,
        _ logicalRect: WebCore.LayoutRect
    ) -> WebCore.LayoutRect {
        var result: WebCore.LayoutRect
        if (self as WebCore.RenderObject).isHorizontalWritingMode() {
            result = logicalRect
        } else {
            result = WebCore.LayoutRect(logicalRect.y(), logicalRect.x(), logicalRect.height(), logicalRect.width())
        }
        blockStartRelativeToPhysical(&result)
        result.moveBy(rootBlockPhysicalPosition)
        return result
    }

    fileprivate func logicalLeftOffsetForContentImpl() -> WebCore.LayoutUnit {
        let obj = self as WebCore.RenderObject
        var logicalLeftOffset =
            obj.writingMode().isHorizontal()
            ? callBorderLeft() + paddingLeft()
            : callBorderTop() + paddingTop()
        if obj.isHorizontalWritingMode() && shouldPlaceVerticalScrollbarOnLeft() {
            logicalLeftOffset += WebCore.LayoutUnit(verticalScrollbarWidthForSwift())
        }
        return logicalLeftOffset
    }

    fileprivate func logicalRightOffsetForContentImpl() -> WebCore.LayoutUnit {
        let obj = self as WebCore.RenderObject
        var logicalRightOffset =
            obj.writingMode().isHorizontal()
            ? callBorderLeft() + paddingLeft()
            : callBorderTop() + paddingTop()
        if obj.isHorizontalWritingMode() && shouldPlaceVerticalScrollbarOnLeft() {
            logicalRightOffset += WebCore.LayoutUnit(verticalScrollbarWidthForSwift())
        }
        logicalRightOffset += contentBoxLogicalWidth()
        return logicalRightOffset
    }

    fileprivate func positionForPointRespectingEditingBoundariesImpl(
        _ child: WebCore.RenderBox,
        _ pointInParentCoordinates: WebCore.LayoutPoint,
        _ source: WebCore.HitTestSource
    ) -> WebCore.PositionWithAffinity {
        // FIXME: This function should go on RenderObject as an instance method. Then
        // all cases in which positionForPoint recurs could call this instead to
        // prevent crossing editable boundaries. This would require many tests.
        let childObj = child as WebCore.RenderObject
        var childLocation = child.location()
        if childObj.isInFlowPositioned() {
            let relOffset = (child as WebCore.RenderBoxModelObject).offsetForInFlowPositionSwift()
            childLocation = WebCore.LayoutPoint(
                childLocation.x() + relOffset.width(),
                childLocation.y() + relOffset.height()
            )
        }

        // FIXME: This is wrong if the child's writing-mode is different from the parent's.
        let pointInChildCoordinates = WebCore.LayoutPoint(
            pointInParentCoordinates.x() - childLocation.x(),
            pointInParentCoordinates.y() - childLocation.y()
        )

        // If this is an anonymous renderer, we just recur normally
        if !WebCore.RenderBlock.hasNonPseudoElement(childObj) {
            return WebCore.RenderBlock.positionForPointWithoutFragment(child, pointInChildCoordinates, source)
        }

        // Otherwise, first make sure that the editability of the parent and child agree.
        // If they don't agree, then we return a visible position just before or after the child
        var ancestor: WebCore.RenderElement? = self as WebCore.RenderElement
        while let current = ancestor, !WebCore.RenderBlock.hasNonPseudoElement(current as WebCore.RenderObject) {
            ancestor = (current as WebCore.RenderObject).parent()
        }

        // If we can't find an ancestor to check editability on, or editability is unchanged, we recur like normal
        if isEditingBoundary(ancestor, child) {
            return WebCore.RenderBlock.positionForPointWithoutFragment(child, pointInChildCoordinates, source)
        }

        // Otherwise return before or after the child, depending on if the click was to the logical left or logical right of the child
        let childMiddle = halfLayoutUnit(logicalWidthForChild(child))
        let logicalLeft =
            (self as WebCore.RenderObject).isHorizontalWritingMode()
            ? pointInChildCoordinates.x()
            : pointInChildCoordinates.y()
        guard ancestor != nil else {
            return WebCore.RenderBlock.positionForPointWithoutFragment(child, pointInChildCoordinates, source)
        }
        return createBoundaryPositionForChild(child as WebCore.RenderObject, !(logicalLeft.rawValue() < childMiddle.rawValue()))
    }

    fileprivate func offsetFromLogicalTopOfFirstPageImpl() -> WebCore.LayoutUnit {
        let obj = self as WebCore.RenderObject
        if hasLayoutState() && !layoutStateIsPaginatedForSelf() {
            return zeroLayoutUnit()
        }

        if let fragmentedFlow = obj.enclosingFragmentedFlow() {
            return fragmentedFlow.offsetFromLogicalTopOfFirstFragment(self as WebCore.RenderBox)
        }

        if hasLayoutState() {
            assert(layoutStateRendererIsSelf())
            let offsetDelta = layoutStateOffsetMinusPageOffset()
            return obj.isHorizontalWritingMode() ? offsetDelta.height() : offsetDelta.width()
        }

        assertionFailure()
        return zeroLayoutUnit()
    }

    fileprivate func childBoxIsUnsplittableForFragmentationImpl(_ child: WebCore.RenderBox) -> Bool {
        let obj = self as WebCore.RenderObject
        let fragmentedFlow = obj.enclosingFragmentedFlow()
        let checkColumnBreaks = fragmentedFlow?.shouldCheckColumnBreaks() ?? false
        let checkPageBreaks = !checkColumnBreaks && layoutStatePageLogicalHeight().rawValue() != 0
        let breakInside = child[.Style].breakInside()
        return child.isUnsplittableForPagination()
            || breakInside == .Avoid
            || (checkColumnBreaks && breakInside == .AvoidColumn)
            || (checkPageBreaks && breakInside == .AvoidPage)
    }

    fileprivate func computeFragmentRangeForBoxChildImpl(_ box: WebCore.RenderBox) {
        let obj = self as WebCore.RenderObject
        guard let fragmentedFlow = obj.enclosingFragmentedFlow() else {
            assertionFailure()
            return
        }
        assert(canComputeFragmentRangeForBox(self, box, fragmentedFlow))
        assert((box as WebCore.RenderObject).fragmentedFlowState() == .InsideFlow)

        let offsetFromLogicalTopOfFirstFragment = box.offsetFromLogicalTopOfFirstPage()
        let startFragment = fragmentedFlow.fragmentAtBlockOffset(
            self as WebCore.RenderBox,
            offsetFromLogicalTopOfFirstFragment,
            true
        )
        let endFragment: WebCore.RenderFragmentContainer?
        if childBoxIsUnsplittableForFragmentationImpl(box) {
            endFragment = startFragment
        } else {
            endFragment = fragmentedFlow.fragmentAtBlockOffset(
                self as WebCore.RenderBox,
                offsetFromLogicalTopOfFirstFragment + logicalHeightForChild(box),
                true
            )
        }

        fragmentedFlow.setFragmentRangeForBox(box, startFragment, endFragment)
    }

    fileprivate func estimateFragmentRangeForBoxChildImpl(_ box: WebCore.RenderBox) {
        let obj = self as WebCore.RenderObject
        guard let fragmentedFlow = obj.enclosingFragmentedFlow(),
            (box as WebCore.RenderObject).fragmentedFlowState() != .NotInsideFlow,
            canComputeFragmentRangeForBox(self, box, fragmentedFlow)
        else {
            return
        }

        if childBoxIsUnsplittableForFragmentationImpl(box) {
            computeFragmentRangeForBoxChildImpl(box)
            return
        }

        let estimatedValues = box.computeLogicalHeight(
            WebCore.RenderFragmentedFlow.maxLogicalHeight(),
            logicalTopForChild(box)
        )
        let offsetFromLogicalTopOfFirstFragment = box.offsetFromLogicalTopOfFirstPage()
        let startFragment = fragmentedFlow.fragmentAtBlockOffset(
            self as WebCore.RenderBox,
            offsetFromLogicalTopOfFirstFragment,
            true
        )
        let endFragment = fragmentedFlow.fragmentAtBlockOffset(
            self as WebCore.RenderBox,
            offsetFromLogicalTopOfFirstFragment + estimatedValues.extent,
            true
        )

        fragmentedFlow.setFragmentRangeForBox(box, startFragment, endFragment)
    }

    fileprivate func updateFragmentRangeForBoxChildImpl(_ box: WebCore.RenderBox) -> Bool {
        let obj = self as WebCore.RenderObject
        guard let fragmentedFlow = obj.enclosingFragmentedFlow(),
            (box as WebCore.RenderObject).fragmentedFlowState() != .NotInsideFlow,
            canComputeFragmentRangeForBox(self, box, fragmentedFlow)
        else {
            return false
        }

        let oldRange = WebCore.RenderBlock.fragmentRangeForBox(fragmentedFlow, box)
        computeFragmentRangeForBoxChildImpl(box)
        let newRange = WebCore.RenderBlock.fragmentRangeForBox(fragmentedFlow, box)

        // Changing the start fragment means we shift everything and a relayout is needed.
        if !newRange.startEquals(oldRange) {
            return true
        }

        // The fragment range of the box has changed. Some boxes (e.g floats) may have been positioned assuming
        // a different range.
        if box.needsLayoutAfterFragmentRangeChange()
            && !newRange.endEquals(oldRange)
        {
            return true
        }

        return false
    }

    fileprivate func fixedLogicalWidthContributionImpl(
        _ logicalWidth: WebCore.Style.PreferredSize
    ) -> WebCore.LayoutUnit? {
        let obj = self as WebCore.RenderObject
        let fixedWidth = tryPositiveOrZeroFixedLogicalWidth(logicalWidth)
        guard let fixedWidthVal = Optional(fromCxx: fixedWidth) else {
            return nil
        }

        // A table cell's fixed width is a minimum rather than the size it contributes, and a zero-width
        // deprecated flex item still flexes, so its 0 is not a usable fixed width either.
        if obj.isRenderTableCell() || (isDeprecatedFlexItem() && fixedWidthVal.toInt() == 0) {
            return nil
        }
        // A stretch() takes its margins off, resolved against zero as intrinsicLogicalMarginStartAndEnd() resolves them when adding them back.
        return adjustContentBoxLogicalWidthForBoxSizing(
            logicalWidth,
            fixedWidthVal,
            .init(zeroLayoutUnit())
        )
    }

    fileprivate func logicalWidthContributionsForSizeImpl(
        _ logicalWidth: WebCore.Style.PreferredSize,
        _ initialMinContentLogicalWidth: WebCore.LayoutUnit,
        _ initialMaxContentLogicalWidth: WebCore.LayoutUnit
    ) -> WebCore.RenderBox.LayoutUnitPair {
        var minContentLogicalWidth = initialMinContentLogicalWidth
        var maxContentLogicalWidth = initialMaxContentLogicalWidth

        // Either intrinsic keyword makes both contributions that one size, so the box neither shrinks below
        // it nor grows past it. Both sit behind the aspect-ratio branch in the caller: a ratio transfers the
        // block size across, and that transferred size is what the keyword then stands for, not the content
        // based one, which for an empty box with `height: 100px; aspect-ratio: 1/1` would be zero.
        if let contribution = fixedLogicalWidthContributionImpl(logicalWidth) {
            return .init(first: contribution, second: contribution)
        }

        if logicalWidth.isMinContent() {
            maxContentLogicalWidth = minContentLogicalWidth
        } else if logicalWidth.isMaxContent() {
            minContentLogicalWidth = maxContentLogicalWidth
        } else if logicalWidth.isFitContentFunction() {
            // For a percentage argument, "For a preferred size property, treat it as fit-content", which contributes the content sizes.
            return fitContentFunctionContentLogicalWidthContributionForSize(
                logicalWidth,
                minContentLogicalWidth,
                maxContentLogicalWidth
            )
        }

        if !logicalWidth.isCalcSize() {
            return .init(first: minContentLogicalWidth, second: maxContentLogicalWidth)
        }

        return .init(
            first: resolveCalcSizeLogicalWidthForPreferredSize(logicalWidth, minContentLogicalWidth),
            second: resolveCalcSizeLogicalWidthForPreferredSize(logicalWidth, maxContentLogicalWidth)
        )
    }

    fileprivate func computeChildIntrinsicLogicalWidthsImpl(
        _ childBox: WebCore.RenderBox
    ) -> WebCore.RenderBox.LayoutUnitPair {
        assert((childBox as WebCore.RenderObject).isHorizontalWritingMode() == (self as WebCore.RenderObject).isHorizontalWritingMode())

        // When this is a flex container, set up the cross-axis size override on the
        // child so that its preferred-widths computation sees the flex line's cross
        // size in scope. Previously this was a virtual hook the flex container
        // overrode; folded inline since flex is the only container that needs it.
        let contributions: WebCore.RenderBox.LayoutUnitPair
        if (self as WebCore.RenderObject).isRenderFlexibleBox() {
            contributions = childIntrinsicLogicalWidthsInFlexCrossSizeScope(childBox)
        } else {
            contributions = .init(
                first: childBox.minContentLogicalWidthContribution(),
                second: childBox.maxContentLogicalWidthContribution()
            )
        }

        var minLogicalWidth = contributions.first
        var maxLogicalWidth = contributions.second

        // For non-replaced blocks if the inline size is min|max-content or a definite
        // size the min|max-content contribution is that size plus border, padding and
        // margin https://drafts.csswg.org/css-sizing/#block-intrinsic
        let childObj = childBox as WebCore.RenderObject
        if childObj.isRenderBlock() {
            let childLogicalWidth = childBox[.Style].logicalWidth()
            if childLogicalWidth.isMaxContent() {
                minLogicalWidth = maxLogicalWidth
            } else if childLogicalWidth.isMinContent() {
                maxLogicalWidth = minLogicalWidth
            }
        }

        return .init(first: minLogicalWidth, second: maxLogicalWidth)
    }

    fileprivate func computeIntrinsicLogicalWidthsForFieldsetLegendImpl() -> WebCore.RenderBox.LayoutUnitPair {
        let obj = self as WebCore.RenderObject
        if !obj.isFieldset() {
            return .init(first: zeroLayoutUnit(), second: zeroLayoutUnit())
        }

        guard let legend = findFieldsetLegend(WebCore.RenderBlock.FieldsetIgnoreFloatingOrOutOfFlow) else {
            return .init(first: zeroLayoutUnit(), second: zeroLayoutUnit())
        }

        WebCore.RenderBlock.setExcludedFromNormalLayoutForSwift(legend as WebCore.RenderObject, true)

        let legendMinContent: WebCore.LayoutUnit
        let legendMaxContent: WebCore.LayoutUnit
        if obj.writingMode().isOrthogonal((legend as WebCore.RenderObject).writingMode()) {
            let intrinsicBlockSize = legend.computeIntrinsicLogicalHeight()
            legendMinContent = intrinsicBlockSize
            legendMaxContent = intrinsicBlockSize
        } else {
            let pair = computeChildIntrinsicLogicalWidthsImpl(legend)
            legendMinContent = pair.first
            legendMaxContent = pair.second
        }

        // These are going to be added in later, so we subtract them out to reflect the
        // fact that the legend is outside the scrollable area.
        let scrollbarWidth = intrinsicScrollbarLogicalWidthIncludingGutter()
        let marginPair = intrinsicLogicalMarginStartAndEndImpl(legend)
        let margin = marginPair.first + marginPair.second
        return .init(
            first: legendMinContent - scrollbarWidth + margin,
            second: legendMaxContent - scrollbarWidth + margin
        )
    }

    fileprivate func intrinsicLogicalMarginStartAndEndImpl(
        _ child: WebCore.RenderBox
    ) -> WebCore.RenderBox.LayoutUnitPair {
        // Resolving against a zero reference makes auto and percentage margins 0 (only the fixed
        // part of a calc() contributes), as required when computing min/max width.
        childUsedIntrinsicMarginStartAndEnd(child)
    }

    internal func computeBlockIntrinsicLogicalWidthsImpl() -> WebCore.RenderBox.LayoutUnitPair {
        let obj = self as WebCore.RenderObject
        assert(!(self as WebCore.RenderElement).shouldApplyInlineSizeContainment())
        guard let containingBlock = obj.containingBlockSwift() else {
            assertionFailure()
            return .init(first: zeroLayoutUnit(), second: zeroLayoutUnit())
        }

        let legendWidths = callComputeIntrinsicLogicalWidthsForFieldsetLegend()
        var minLogicalWidth = legendWidths.first
        var maxLogicalWidth = legendWidths.second

        var floatLeftWidth = zeroLayoutUnit()
        var floatRightWidth = zeroLayoutUnit()
        let nowrap = styleTextWrapIsNoWrap() && self[.Style].whiteSpaceCollapse() == .Collapse

        var child = firstChildBox()
        while let childBox = child {
            let childObj = childBox as WebCore.RenderObject
            // Positioned children don't affect the min/max width. Legends in fieldsets are skipped here
            // since they compute outside of any one layout system, and an outside list marker hangs outside
            // the content box. Other children excluded from normal layout are only used with block flows,
            // so it's ok to calculate them here.
            if childObj.isOutOfFlowPositioned()
                || childBox.isExcludedAndPlacedInBorder()
                || childObj.isOutsideListMarker()
            {
                child = childBox.nextSiblingBox()
                continue
            }

            // Either the box itself of its content avoids floats.
            let childAvoidsFloats =
                childBox.avoidsFloats() || ((childBox as WebCore.RenderElement).isAnonymousBlock() && childObj.childrenInline())
            if childObj.isFloating() || childAvoidsFloats {
                let floatTotalWidth = floatLeftWidth + floatRightWidth
                let childUsedClear = WebCore.RenderBlock.usedClearForBox(childBox)
                if childUsedClear == .Left || childUsedClear == .Both {
                    maxLogicalWidth = maxLayoutUnit(floatTotalWidth, maxLogicalWidth)
                    floatLeftWidth = zeroLayoutUnit()
                }
                if childUsedClear == .Right || childUsedClear == .Both {
                    maxLogicalWidth = maxLayoutUnit(floatTotalWidth, maxLogicalWidth)
                    floatRightWidth = zeroLayoutUnit()
                }
            }

            let margins = intrinsicLogicalMarginStartAndEndImpl(childBox)
            let marginStart = margins.first
            let marginEnd = margins.second
            let margin = marginStart + marginEnd

            // An orthogonal child contributes its block-axis size (its logical height) to our inline axis
            let childMinContent: WebCore.LayoutUnit
            let childMaxContent: WebCore.LayoutUnit
            if obj.writingMode().isOrthogonal(childObj.writingMode()) {
                let intrinsicBlockSize = childBox.computeIntrinsicLogicalHeight()
                childMinContent = intrinsicBlockSize
                childMaxContent = intrinsicBlockSize
            } else {
                let pair = computeChildIntrinsicLogicalWidthsImpl(childBox)
                childMinContent = pair.first
                childMaxContent = pair.second
            }

            var logicalWidth = childMinContent + margin
            minLogicalWidth = maxLayoutUnit(logicalWidth, minLogicalWidth)

            // IE ignores tables for calculation of nowrap. Makes some sense.
            if nowrap && !childObj.isRenderTable() {
                maxLogicalWidth = maxLayoutUnit(logicalWidth, maxLogicalWidth)
            }

            logicalWidth = childMaxContent + margin

            if !childObj.isFloating() {
                if childAvoidsFloats {
                    // Determine a left and right max value based off whether or not the floats can fit in the
                    // margins of the object.  For negative margins, we will attempt to overlap the float if the negative margin
                    // is smaller than the float width.
                    let ltr = (containingBlock as WebCore.RenderObject).writingMode().isLogicalLeftInlineStart()
                    let marginLogicalLeft = ltr ? marginStart : marginEnd
                    let marginLogicalRight = ltr ? marginEnd : marginStart
                    let maxLeft =
                        marginLogicalLeft.rawValue() > 0
                        ? maxLayoutUnit(floatLeftWidth, marginLogicalLeft)
                        : floatLeftWidth + marginLogicalLeft
                    let maxRight =
                        marginLogicalRight.rawValue() > 0
                        ? maxLayoutUnit(floatRightWidth, marginLogicalRight)
                        : floatRightWidth + marginLogicalRight
                    logicalWidth = childMaxContent + maxLeft + maxRight
                    logicalWidth = maxLayoutUnit(logicalWidth, floatLeftWidth + floatRightWidth)
                } else {
                    maxLogicalWidth = maxLayoutUnit(floatLeftWidth + floatRightWidth, maxLogicalWidth)
                }
                floatLeftWidth = zeroLayoutUnit()
                floatRightWidth = zeroLayoutUnit()
            }

            if childObj.isFloating() {
                if WebCore.RenderBlock.usedFloatForBox(childBox) == .Left {
                    floatLeftWidth += logicalWidth
                } else {
                    floatRightWidth += logicalWidth
                }
            } else {
                maxLogicalWidth = maxLayoutUnit(logicalWidth, maxLogicalWidth)
            }

            child = childBox.nextSiblingBox()
        }

        // Always make sure these values are non-negative.
        minLogicalWidth = maxLayoutUnit(zeroLayoutUnit(), minLogicalWidth)
        maxLogicalWidth = maxLayoutUnit(zeroLayoutUnit(), maxLogicalWidth)

        maxLogicalWidth = maxLayoutUnit(floatLeftWidth + floatRightWidth, maxLogicalWidth)

        return .init(first: minLogicalWidth, second: maxLogicalWidth)
    }

    internal func computeIntrinsicLogicalWidthsImpl() -> WebCore.RenderBox.LayoutUnitPair {
        let obj = self as WebCore.RenderObject
        let elem = self as WebCore.RenderElement
        assert(!obj.childrenInline())

        var minLogicalWidth = zeroLayoutUnit()
        var maxLogicalWidth = zeroLayoutUnit()

        if elem.shouldApplySizeOrInlineSizeContainment() {
            if let widthVal = Optional(fromCxx: explicitIntrinsicInnerLogicalWidth()) {
                minLogicalWidth = widthVal
                maxLogicalWidth = widthVal
            }
        } else if !elem.shouldApplyInlineSizeContainment() {
            let pair = computeBlockIntrinsicLogicalWidthsImpl()
            minLogicalWidth = pair.first
            maxLogicalWidth = pair.second
        }

        maxLogicalWidth = maxLayoutUnit(minLogicalWidth, maxLogicalWidth)

        let scrollbarWidth = intrinsicScrollbarLogicalWidthIncludingGutter()
        return .init(first: minLogicalWidth + scrollbarWidth, second: maxLogicalWidth + scrollbarWidth)
    }

    fileprivate func hasDefiniteLogicalHeightForPercentageResolutionFromStyleImpl() -> Bool {
        let obj = self as WebCore.RenderObject
        // Whether a percentage or stretch block-size on a descendant resolves to a definite value against this
        // block, from style alone - no transient flex/grid overriding sizes, and no percent-height descendant
        // registration (unlike percentageLogicalHeightIsResolvable). This answers whether THIS block is a definite
        // resolution basis for its descendants; it is NOT "is my own height definite" - a viewport-stretched quirks
        // <body> or an aspect-ratio box answers true while its own height still behaves as auto.
        if obj.isRenderView() || stretchesToViewport() {
            return true
        }

        if obj.isOutOfFlowPositioned() && !styleLogicalTopIsAuto() && !styleLogicalBottomIsAuto() {
            return true
        }

        // An out-of-flow box always gets computed used dimensions, even when an ancestor's style height is
        // auto. Percentage and stretch heights resolve against those used dimensions, so they are definite -
        // matching the out-of-flow early-bail in containingBlockForAutoHeightDetectionGeneric.
        if obj.isOutOfFlowPositioned() {
            if styleLogicalHeightIsPercentOrCalculated() || styleLogicalHeightIsStretch() {
                return true
            }
        }

        if isGridItem() && gridAreaContentLogicalHeight().hasValue {
            return true
        }

        if isFlexItem() {
            // §9.8 rule 3: stretched cross-axis items have definite cross size.
            // §9.8 rule 2: definite flex-basis makes post-flexing main size definite.
            // §9.8 rule 1: definite container main size makes all items definite.
            switch flexItemDefiniteHeightRule() {
            case .Definite:
                return true
            case .Indefinite:
                break
            case .CheckParentFlexContainer:
                if let parent = obj.parent(),
                    let parentBlock = (parent as WebCore.RenderObject).asRenderBlock(),
                    parentBlock.hasDefiniteLogicalHeightForPercentageResolutionFromStyle()
                {
                    return true
                }
            @unknown default:
                break
            }
        }

        // Percentage and stretch heights are only definite if the ancestor they resolve against is definite.
        let ancestorHasDefiniteHeight: () -> Bool = {
            var ancestor = obj.containingBlockSwift()
            while let current = ancestor {
                if !current.shouldSkipForPercentageResolution() {
                    return current.hasDefiniteLogicalHeightForPercentageResolutionFromStyle()
                }
                ancestor = (current as WebCore.RenderObject).containingBlockSwift()
            }
            assertionFailure()
            return false
        }

        if styleLogicalHeightIsPercentOrCalculated() {
            if obj.document().inQuirksMode() {
                // In quirks mode, percentage heights resolve freely unless inside a flex container (does not apply to stretch).
                guard let ancestor = obj.containingBlockSwift() else {
                    return true
                }
                return !(ancestor as WebCore.RenderObject).isFlexibleBoxIncludingDeprecated()
            }
            return ancestorHasDefiniteHeight()
        }

        if styleLogicalHeightIsStretch() {
            return ancestorHasDefiniteHeight()
        }

        if shouldComputeLogicalHeightFromAspectRatio() {
            return true
        }

        return !styleLogicalHeightIsAutoOrIntrinsic()
    }

    fileprivate func borderTopImpl() -> WebCore.LayoutUnit {
        if !(self as WebCore.RenderObject).writingMode().isBlockTopToBottom() {
            return renderBoxBorderTop()
        }
        let intrinsicBorder = intrinsicBorderForFieldset()
        if intrinsicBorder.rawValue() == 0 {
            return renderBoxBorderTop()
        }
        return renderBoxBorderTop() + intrinsicBorder
    }

    fileprivate func borderLeftImpl() -> WebCore.LayoutUnit {
        if !(self as WebCore.RenderObject).writingMode().isBlockLeftToRight() {
            return renderBoxBorderLeft()
        }
        let intrinsicBorder = intrinsicBorderForFieldset()
        if intrinsicBorder.rawValue() == 0 {
            return renderBoxBorderLeft()
        }
        return renderBoxBorderLeft() + intrinsicBorder
    }

    fileprivate func borderBottomImpl() -> WebCore.LayoutUnit {
        if (self as WebCore.RenderObject).writingMode().blockDirection() != .BottomToTop {
            return renderBoxBorderBottom()
        }
        let intrinsicBorder = intrinsicBorderForFieldset()
        if intrinsicBorder.rawValue() == 0 {
            return renderBoxBorderBottom()
        }
        return renderBoxBorderBottom() + intrinsicBorder
    }

    fileprivate func borderRightImpl() -> WebCore.LayoutUnit {
        if (self as WebCore.RenderObject).writingMode().blockDirection() != .RightToLeft {
            return renderBoxBorderRight()
        }
        let intrinsicBorder = intrinsicBorderForFieldset()
        if intrinsicBorder.rawValue() == 0 {
            return renderBoxBorderRight()
        }
        return renderBoxBorderRight() + intrinsicBorder
    }

    fileprivate func borderBeforeImpl() -> WebCore.LayoutUnit {
        renderBoxBorderBefore() + intrinsicBorderForFieldset()
    }
}

// MARK: - Self-Collapsing

extension WebCore.RenderBlock {
    /// Returns whether children prevent this block from self-collapsing.
    @cxx
    @implementation
    public func childrenPreventSelfCollapsing() -> Bool {
        childrenPreventSelfCollapsingImpl()
    }

    @cxx
    @implementation
    public override func isSelfCollapsingBlock() -> Bool {
        isSelfCollapsingBlockImpl()
    }
}

// MARK: - Layout Helpers

extension WebCore.RenderBlock {
    /// Returns the logical axes whose sizes are affected by scrollbars for a subtree root.
    @cxx
    @implementation
    public func sizesAffectedByScrollbarsForSubtreeRootSwift() -> WebCore.RenderBlock.LogicalBoxAxisSet {
        sizesAffectedByScrollbarsForSubtreeRootImpl()
    }

    /// Returns whether this block can contain descendant scrollbar changes without relayout propagation.
    @cxx
    @implementation
    public func canContainDescendantScrollbarChangesSwift() -> Bool {
        canContainDescendantScrollbarChangesImpl()
    }

    /// Recomputes the block's logical width and returns whether it or its border/padding changed.
    @cxx
    @implementation
    public func recomputeLogicalWidth() -> Bool {
        let oldWidth = logicalWidth()

        (self as WebCore.RenderBox).updateLogicalWidth()

        let hasBorderOrPaddingChanged = hasBorderOrPaddingLogicalWidthChanged()
        setShouldForceRelayoutChildren(false)

        return oldWidth.rawValue() != logicalWidth().rawValue() || hasBorderOrPaddingChanged
    }
}

// MARK: - Overflow, Child Positioning & Simplified Layout

extension WebCore.RenderBlock {
    /// Computes overflow from in-flow children and updates the block's overflow rects.
    @cxx
    @implementation
    public func computeInFlowOverflow(
        _ contentArea: WebCore.LayoutRect,
        _ options: WebCore.RenderBox.ComputeOverflowOptionSet
    ) {
        computeInFlowOverflowImpl(contentArea, options)
    }

    /// Clears the block's layout overflow to its client box.
    @cxx
    @implementation
    public func clearLayoutOverflow() {
        clearLayoutOverflowImpl()
    }

    /// Adds overflow from out-of-flow positioned descendant boxes.
    @cxx
    @implementation
    public func addOverflowFromOutOfFlowBoxes() {
        addOverflowFromOutOfFlowBoxesImpl()
    }

    /// Adds visual overflow contributed by native theme rendering.
    @cxx
    @implementation
    public func addVisualOverflowFromTheme() {
        addVisualOverflowFromThemeImpl()
    }

    /// Sets a child box's logical left offset, optionally applying layout delta.
    @cxx
    @implementation
    public func setLogicalLeftForChild(
        _ child: WebCore.RenderBox,
        _ logicalLeft: WebCore.LayoutUnit,
        _ applyDelta: WebCore.RenderBlock.ApplyLayoutDeltaMode
    ) {
        setLogicalLeftForChildImpl(child, logicalLeft, applyDelta)
    }

    /// Sets a child box's logical top offset, optionally applying layout delta.
    @cxx
    @implementation
    public func setLogicalTopForChild(
        _ child: WebCore.RenderBox,
        _ logicalTop: WebCore.LayoutUnit,
        _ applyDelta: WebCore.RenderBlock.ApplyLayoutDeltaMode
    ) {
        setLogicalTopForChildImpl(child, logicalTop, applyDelta)
    }

    /// Updates a block child's dirty layout and intrinsic width bits before layout.
    @cxx
    @implementation
    public func updateBlockChildDirtyBitsBeforeLayout(
        _ relayoutChildren: WebCore.RelayoutChildren,
        _ child: WebCore.RenderBox
    ) {
        let childObj = child as WebCore.RenderObject
        if childObj.isOutOfFlowPositioned() {
            return
        }

        // FIXME: Technically percentage height objects only need a relayout if their percentage isn't going to be turned into
        // an auto value. Add a method to determine this, so that we can avoid the relayout.
        let childHasRelativeHeight = child.hasRelativePhysicalHeightForSwift()
        if relayoutChildren == .Yes || (childHasRelativeHeight && !(self as WebCore.RenderObject).isRenderView()) {
            (child as WebCore.RenderElement).setChildNeedsLayout(.OnlyThis)
        }

        // If relayoutChildren is set and the child has percentage padding or an embedded content box, we also need to invalidate the childs pref widths.
        if relayoutChildren == .Yes && child.shouldInvalidateContentWidths() {
            childObj.invalidateContentLogicalWidths(.OnlyThis)
        }
    }

    internal func simplifiedNormalFlowLayoutImpl() {
        assert(!(self as WebCore.RenderObject).childrenInline())

        var child = firstChildBox()
        while let box = child {
            if !(box as WebCore.RenderObject).isOutOfFlowPositioned() {
                box.layoutIfNeeded()
            }
            child = box.nextSiblingBox()
        }
    }

    /// Performs simplified normal-flow layout on in-flow child boxes.
    @cxx
    @implementation
    public func simplifiedNormalFlowLayout() {
        simplifiedNormalFlowLayoutImpl()
    }

    /// Returns whether this block can perform a simplified layout pass.
    @cxx
    @implementation
    public func canPerformSimplifiedLayout() -> Bool {
        canPerformSimplifiedLayoutImpl()
    }

    /// Runs the simplified layout pass and returns whether it succeeded.
    @cxx
    @implementation
    public func simplifiedLayoutBodySwift() -> Bool {
        simplifiedLayoutBodyImpl()
    }
}

// MARK: - Out-of-Flow Layout & Formatting Contexts

extension WebCore.RenderBlock {
    /// Computes the intrinsic logical start and end margins for a child box.
    @cxx
    @implementation
    public func intrinsicLogicalMarginStartAndEnd(
        _ child: borrowing WebCore.RenderBox
    ) -> WebCore.RenderBox.LayoutUnitPair {
        intrinsicLogicalMarginStartAndEndImpl(child)
    }

    /// Lays out out-of-flow positioned boxes contained by this block.
    @cxx
    @implementation
    public func layoutOutOfFlowBoxes(
        _ relayoutChildren: WebCore.RelayoutChildren,
        _ fixedPositionObjectsOnly: WebCore.FixedPositionObjectsOnly
    ) {
        layoutOutOfFlowBoxesImpl(relayoutChildren, fixedPositionObjectsOnly)
    }

    @cxx
    @implementation
    public override func markForPaginationRelayoutIfNeeded() {
        let obj = self as WebCore.RenderObject
        if obj.needsLayout() || !hasLayoutState() || !layoutStateIsPaginatedForSelf() {
            return
        }

        if layoutStatePageLogicalHeightChanged()
            || (layoutStatePageLogicalHeight().rawValue() != 0
                && layoutStatePageLogicalOffsetForSelf(logicalTop()).rawValue() != pageLogicalOffset().rawValue())
        {
            (self as WebCore.RenderElement).setChildNeedsLayout(.OnlyThis)
        }
    }

    /// Returns whether this block establishes an independent formatting context.
    @cxx
    @implementation
    public func establishesIndependentFormattingContext() -> Bool {
        establishesIndependentFormattingContextImpl()
    }

    /// Returns whether this block creates a new formatting context.
    @cxx
    @implementation
    public func createsNewFormattingContext() -> Bool {
        createsNewFormattingContextImpl()
    }
}

// MARK: - Selection Gaps & Painting Selection

extension WebCore.RenderBlock {
    @cxx
    @implementation
    public override func shouldPaintSelectionGaps() -> Bool {
        shouldPaintSelectionGapsImpl()
    }

    /// Returns whether this block is a selection root for gap painting.
    @cxx
    @implementation
    public func isSelectionRoot() -> Bool {
        isSelectionRootImpl()
    }

    /// Computes selection gap rects for repainting relative to a repaint container.
    @cxx
    @implementation
    public func selectionGapRectsForRepaint(
        _ repaintContainer: WebCore.RenderLayerModelObject?
    ) -> WebCore.GapRects {
        let obj = self as WebCore.RenderObject
        assert(!obj.needsLayout())

        if !callShouldPaintSelectionGaps() {
            return WebCore.GapRects()
        }

        let containerPoint = originToContainerPointWithTransforms(repaintContainer)
        let scrollPos = scrollPosition()
        let offsetFromRepaintContainer = WebCore.LayoutPoint(
            WebCore.LayoutUnit(Double(containerPoint.x()) - Double(scrollPos.x())),
            WebCore.LayoutUnit(Double(containerPoint.y()) - Double(scrollPos.y()))
        )

        return runSelectionGapsWithRootCacheForRepaint(offsetFromRepaintContainer)
    }

    /// Paints selection gaps for this block and records their bounds on the enclosing layer.
    @cxx
    @implementation
    public func paintSelectionSwift(
        _ paintInfo: WebCore.ConstPaintInfoView,
        _ paintOffset: WebCore.LayoutPoint
    ) {
        paintSelectionBody(paintInfo, paintOffset)
    }

    internal func paintSelectionBody(
        _ paintInfo: WebCore.ConstPaintInfoView,
        _ paintOffset: WebCore.LayoutPoint
    ) {
        if callShouldPaintSelectionGaps() && paintInfo.phase() == .Foreground {
            assert(isSelectionRootImpl())
            let context = paintInfo.context()
            context.save()
            var gapRectsBounds = runSelectionGapsWithRootCacheForPaint(paintOffset, paintInfo)
            context.restore()

            if !gapRectsBounds.isEmpty() {
                let obj = self as WebCore.RenderObject
                if let renderLayer = obj.enclosingLayer() {
                    gapRectsBounds.moveBy(WebCore.LayoutPoint(zeroLayoutUnit() - paintOffset.x(), zeroLayoutUnit() - paintOffset.y()))
                    if !obj.hasLayer() {
                        let layerRenderer = renderLayer.renderer()
                        let mappedBounds =
                            obj.localToContainerQuadForSwift(
                                WebCore.FloatQuad(
                                    WebCore.FloatRect(
                                        gapRectsBounds.x().toFloat(),
                                        gapRectsBounds.y().toFloat(),
                                        gapRectsBounds.width().toFloat(),
                                        gapRectsBounds.height().toFloat()
                                    )
                                ),
                                layerRenderer
                            )
                            .enclosingBoundingBox()
                        gapRectsBounds = WebCore.LayoutRect(mappedBounds)
                        if let layerBox = renderLayer.renderBox() {
                            let layerScroll = layerBox.scrollPosition()
                            gapRectsBounds.moveBy(
                                WebCore.LayoutPoint(
                                    WebCore.LayoutUnit(layerScroll.x()),
                                    WebCore.LayoutUnit(layerScroll.y())
                                )
                            )
                        }
                    }
                    renderLayer.addBlockSelectionGapsBounds(gapRectsBounds)
                }
            }
        }
    }

    /// Converts a logical rect within this block to a physical rect.
    @cxx
    @implementation
    public func logicalRectToPhysicalRectBody(
        _ rootBlockPhysicalPosition: WebCore.LayoutPoint,
        _ logicalRect: WebCore.LayoutRect
    ) -> WebCore.LayoutRect {
        logicalRectToPhysicalRectImpl(rootBlockPhysicalPosition, logicalRect)
    }
}

// MARK: - Containing Block, Text Indent, Line Offsets & Hit Testing

extension WebCore.RenderBlock {
    /// Removes all percent-height descendants under the given parent box.
    @cxx
    @implementation
    public static func clearPercentHeightDescendantsFrom(_ parent: WebCore.RenderBox) {
        if !hasPercentHeightContainerMap() {
            return
        }

        let parentObj = parent as WebCore.RenderObject
        var child = (parent as WebCore.RenderElement).firstChild()
        while let current = child {
            if let box = (current).asRenderBox() {
                removePercentHeightDescendant(box)
            }
            child = current.nextInPreOrder(parentObj)
        }
    }

    /// Returns whether this block is a containing block ancestor of the given renderer.
    @cxx
    @implementation
    public func isContainingBlockAncestorFor(_ renderer: WebCore.RenderObject) -> Bool {
        let selfObj = self as WebCore.RenderObject
        var ancestor = renderer.containingBlockSwift()
        while let current = ancestor {
            if WebCore.RenderObject.isSameRenderer(current as WebCore.RenderObject, selfObj) {
                return true
            }
            ancestor = (current as WebCore.RenderObject).containingBlockSwift()
        }
        return false
    }

    /// Computes the resolved text-indent offset for this block.
    @cxx
    @implementation
    public func textIndentOffset() -> WebCore.LayoutUnit {
        let cw = styleTextIndentIsPercentOrCalculated() ? contentBoxLogicalWidth() : zeroLayoutUnit()
        return evaluateStyleTextIndent(cw)
    }

    /// Returns the logical left offset of this block's content area.
    @cxx
    @implementation
    public func logicalLeftOffsetForContent() -> WebCore.LayoutUnit {
        logicalLeftOffsetForContentImpl()
    }

    /// Returns the logical right offset of this block's content area.
    @cxx
    @implementation
    public func logicalRightOffsetForContent() -> WebCore.LayoutUnit {
        logicalRightOffsetForContentImpl()
    }

    /// Adjusts a line's logical left offset to align with the active character line grid.
    @cxx
    @implementation
    public func adjustLogicalLeftOffsetForLine(_ offsetFromFloats: WebCore.LayoutUnit) -> WebCore.LayoutUnit {
        var left = offsetFromFloats
        let obj = self as WebCore.RenderObject

        if !styleHasLineAlign() {
            return left
        }

        // Push in our left offset so that it is aligned with the character grid.
        guard let lineGrid = layoutStateLineGrid() else {
            return left
        }
        if (lineGrid as WebCore.RenderObject).writingMode().computedWritingMode() != obj.writingMode().computedWritingMode() {
            return left
        }

        // FIXME: Should letter-spacing apply? This is complicated since it doesn't apply at the edge?
        let maxCharWidth = lineGrid.primaryFontMaxCharWidth()
        if maxCharWidth == 0 {
            return left
        }

        let gridHorizontal = (lineGrid as WebCore.RenderObject).isHorizontalWritingMode()
        let lineGridOffset = gridHorizontal ? layoutStateLineGridOffset().width() : layoutStateLineGridOffset().height()
        let layoutOffset = gridHorizontal ? layoutStateLayoutOffset().width() : layoutStateLayoutOffset().height()

        // Push in to the nearest character width (truncated so that we pixel snap left).
        // FIXME: Should be patched when subpixel layout lands, since this calculation doesn't have to pixel snap
        // any more (https://bugs.webkit.org/show_bug.cgi?id=79946).
        // FIXME: This is wrong for RTL (https://bugs.webkit.org/show_bug.cgi?id=79945).
        // FIXME: This doesn't work with columns or fragments (https://bugs.webkit.org/show_bug.cgi?id=79942).
        // FIXME: This doesn't work when the inline position of the object isn't set ahead of time.
        // FIXME: Dynamic changes to the font or to the inline position need to result in a deep relayout.
        // (https://bugs.webkit.org/show_bug.cgi?id=79944)
        let shifted = (left + layoutOffset - lineGridOffset).toFloat()
        let innerMod = shifted.truncatingRemainder(dividingBy: maxCharWidth)
        let remainder = (maxCharWidth - innerMod).truncatingRemainder(dividingBy: maxCharWidth)
        left += WebCore.LayoutUnit(Double(remainder))
        return left
    }

    /// Adjusts a line's logical right offset to align with the active character line grid.
    @cxx
    @implementation
    public func adjustLogicalRightOffsetForLine(_ offsetFromFloats: WebCore.LayoutUnit) -> WebCore.LayoutUnit {
        var right = offsetFromFloats
        let obj = self as WebCore.RenderObject

        if !styleHasLineAlign() {
            return right
        }

        // Push in our right offset so that it is aligned with the character grid.
        guard let lineGrid = layoutStateLineGrid() else {
            return right
        }
        if (lineGrid as WebCore.RenderObject).writingMode().computedWritingMode() != obj.writingMode().computedWritingMode() {
            return right
        }

        // FIXME: Should letter-spacing apply? This is complicated since it doesn't apply at the edge?
        let maxCharWidth = lineGrid.primaryFontMaxCharWidth()
        if maxCharWidth == 0 {
            return right
        }

        let gridHorizontal = (lineGrid as WebCore.RenderObject).isHorizontalWritingMode()
        let lineGridOffset = gridHorizontal ? layoutStateLineGridOffset().width() : layoutStateLineGridOffset().height()
        let layoutOffset = gridHorizontal ? layoutStateLayoutOffset().width() : layoutStateLayoutOffset().height()

        // Push in to the nearest character width (truncated so that we pixel snap right).
        // FIXME: Should be patched when subpixel layout lands, since this calculation doesn't have to pixel snap
        // any more (https://bugs.webkit.org/show_bug.cgi?id=79946).
        // FIXME: This is wrong for RTL (https://bugs.webkit.org/show_bug.cgi?id=79945).
        // FIXME: This doesn't work with columns or fragments (https://bugs.webkit.org/show_bug.cgi?id=79942).
        // FIXME: This doesn't work when the inline position of the object isn't set ahead of time.
        // FIXME: Dynamic changes to the font or to the inline position need to result in a deep relayout.
        // (https://bugs.webkit.org/show_bug.cgi?id=79944)
        let shifted = (right + layoutOffset - lineGridOffset).toFloat()
        let innerMod = shifted.truncatingRemainder(dividingBy: maxCharWidth)
        let remainder = innerMod.truncatingRemainder(dividingBy: maxCharWidth)
        right -= WebCore.LayoutUnit(Double(remainder.rounded(.up)))
        return right
    }

    /// Computes the caret position for a point in a child while respecting editing boundaries.
    @cxx
    @implementation
    public static func positionForPointRespectingEditingBoundariesSwift(
        _ parent: WebCore.RenderBlock,
        _ child: WebCore.RenderBox,
        _ pointInParentCoordinates: WebCore.LayoutPoint,
        _ source: WebCore.HitTestSource
    ) -> WebCore.PositionWithAffinity {
        parent.positionForPointRespectingEditingBoundariesImpl(child, pointInParentCoordinates, source)
    }

    /// Computes the caret position for a point within this block.
    @cxx
    @implementation
    public func positionForPointBody(
        _ point: WebCore.LayoutPoint,
        _ source: WebCore.HitTestSource,
        _ initialFragment: WebCore.RenderFragmentContainer?
    ) -> WebCore.PositionWithAffinity {
        let obj = self as WebCore.RenderObject
        if obj.isRenderTable() {
            return renderBoxPositionForPoint(point, source, initialFragment)
        }

        if obj.isBlockLevelReplacedOrAtomicInline() {
            // FIXME: This seems wrong when the object's writing-mode doesn't match the line's writing-mode.
            let isHorizontal = obj.isHorizontalWritingMode()
            let pointLogicalLeft = isHorizontal ? point.x() : point.y()
            let pointLogicalTop = isHorizontal ? point.y() : point.x()

            if pointLogicalLeft.rawValue() < 0 {
                return obj.createPositionWithAffinity(caretMinOffsetForSwift(), .Downstream)
            }
            if pointLogicalLeft.rawValue() >= logicalWidth().rawValue() {
                return obj.createPositionWithAffinity(caretMaxOffsetForSwift(), .Downstream)
            }
            if pointLogicalTop.rawValue() < 0 {
                return obj.createPositionWithAffinity(caretMinOffsetForSwift(), .Downstream)
            }
            if pointLogicalTop.rawValue() >= logicalHeight().rawValue() {
                return obj.createPositionWithAffinity(caretMaxOffsetForSwift(), .Downstream)
            }
        }
        if obj.isFlexibleBoxIncludingDeprecated() || obj.isRenderGrid() {
            return renderBoxPositionForPoint(point, source, initialFragment)
        }

        var pointInContents = point
        offsetForContents(&pointInContents)
        var pointInLogicalContents = pointInContents
        if !obj.isHorizontalWritingMode() {
            pointInLogicalContents = pointInLogicalContents.transposedPoint()
        }

        if obj.childrenInline() {
            // The line boxes this walk visits do not include the floats, so a container with a block level box on a line
            // answers a point above its content with that box. Take the leading floats here instead, the way the block
            // level children walk below does.
            if containsFloats(),
                let blockFlow = obj.asRenderBlockFlow(),
                blockFlow.hasBlocksInInlineLayout()
            {
                var child = firstChildBox()
                while let childBox = child {
                    if !(childBox as WebCore.RenderObject).isFloating() {
                        break
                    }
                    if isChildHitTestCandidate(childBox, source)
                        && pointInLogicalContents.y().rawValue()
                            < (logicalTopForChild(childBox) + logicalHeightForChild(childBox)).rawValue()
                    {
                        return positionForPointRespectingEditingBoundariesImpl(childBox, pointInContents, source)
                    }
                    child = childBox.nextSiblingBox()
                }
            }
            return positionForPointWithInlineChildren(pointInLogicalContents, source)
        }

        var lastCandidateBox = lastChildBox()

        let fragmentAtPoint = fragmentAtBlockOffset(pointInLogicalContents.y())
        let fragment = initialFragment ?? fragmentAtPoint

        // Valid candidates in a FragmentedFlow must be rendered by the fragment.
        let isChildHitTestCandidateInFragment: (WebCore.RenderBox) -> Bool = { box in
            if !self.isChildHitTestCandidate(box, source) {
                return false
            }
            guard let fragment else {
                return true
            }
            if let block = (box as WebCore.RenderObject).asRenderBlock() {
                return WebCore.RenderObject.isSameRenderer(block.fragmentAtBlockOffset(pointInLogicalContents.y()), fragment)
            }
            return WebCore.RenderObject.isSameRenderer(fragmentAtPoint, fragment)
        }

        while let candidate = lastCandidateBox, !isChildHitTestCandidateInFragment(candidate) {
            lastCandidateBox = candidate.previousSiblingBox()
        }

        // Hit testing includes a box's physical top and left edges, which are its block-end edges in vertical-rl and horizontal-bt.
        let boxesIncludeBlockEndEdge = obj.writingMode().isBlockFlipped()
        if let lastCandidate = lastCandidateBox {
            let lastLogicalTop = logicalTopForChild(lastCandidate)
            if pointInLogicalContents.y().rawValue() > lastLogicalTop.rawValue()
                || (!boxesIncludeBlockEndEdge && pointInLogicalContents.y() == lastLogicalTop)
            {
                return positionForPointRespectingEditingBoundariesImpl(lastCandidate, pointInContents, source)
            }

            var child = firstChildBox()
            while let childBox = child {
                if !isChildHitTestCandidateInFragment(childBox) {
                    child = childBox.nextSiblingBox()
                    continue
                }
                var childLogicalBottom = logicalTopForChild(childBox) + logicalHeightForChild(childBox)
                if let blockFlow = (childBox as WebCore.RenderObject).asRenderBlockFlow() {
                    childLogicalBottom = maxLayoutUnit(childLogicalBottom, blockFlow.lowestFloatLogicalBottom())
                }
                // We hit child if our click is above the bottom of its padding box (like IE6/7 and FF3).
                if pointInLogicalContents.y().rawValue() < childLogicalBottom.rawValue()
                    || (boxesIncludeBlockEndEdge && pointInLogicalContents.y() == childLogicalBottom)
                {
                    return positionForPointRespectingEditingBoundariesImpl(childBox, pointInContents, source)
                }
                child = childBox.nextSiblingBox()
            }
        }

        // We only get here if there are no hit test candidate children below the click.
        return renderBoxPositionForPoint(point, source, fragment)
    }

    @cxx
    @implementation
    public override func computeIntrinsicLogicalWidths() -> WebCore.RenderBox.LayoutUnitPair {
        computeIntrinsicLogicalWidthsImpl()
    }

    /// Returns the fixed logical width contribution for a preferred size, if any.
    @cxx
    @implementation
    public func fixedLogicalWidthContributionBody(
        _ logicalWidth: WebCore.Style.PreferredSize
    ) -> WebCore.RenderBox.OptionalLayoutUnit {
        optionalLayoutUnit(fixedLogicalWidthContributionImpl(logicalWidth))
    }

    /// Computes min and max logical width contributions for a given preferred size.
    @cxx
    @implementation
    public func logicalWidthContributionsForSizeBody(
        _ logicalWidth: WebCore.Style.PreferredSize,
        _ minContentLogicalWidth: WebCore.LayoutUnit,
        _ maxContentLogicalWidth: WebCore.LayoutUnit
    ) -> WebCore.RenderBox.LayoutUnitPair {
        logicalWidthContributionsForSizeImpl(logicalWidth, minContentLogicalWidth, maxContentLogicalWidth)
    }

    @cxx
    @implementation
    public override func computeIntrinsicLogicalWidthContributions() -> WebCore.RenderBox.LayoutUnitPair {
        assert((self as WebCore.RenderObject).hasInvalidContentLogicalWidths())

        let overridingOpt = Optional(fromCxx: overridingLogicalWidthForFlexBasisComputation())
        let logicalWidth = overridingOpt ?? self[.Style].logicalWidth()
        if let contribution = fixedLogicalWidthContributionImpl(logicalWidth) {
            return .init(first: contribution, second: contribution)
        }

        if shouldComputeLogicalWidthFromAspectRatio() {
            var maxContentLogicalWidth = maxLayoutUnit(
                zeroLayoutUnit(),
                (Optional(fromCxx: computeLogicalWidthFromAspectRatioForSwift()) ?? zeroLayoutUnit()) - borderAndPaddingLogicalWidth()
            )
            var minContentLogicalWidth = maxContentLogicalWidth
            let appliedMinMax = applyAutomaticContentBasedMinimumSizeForSwift(minContentLogicalWidth, maxContentLogicalWidth)
            minContentLogicalWidth = appliedMinMax.first
            maxContentLogicalWidth = appliedMinMax.second
            return .init(first: minContentLogicalWidth, second: maxContentLogicalWidth)
        }

        var contentWidths = callComputeIntrinsicLogicalWidths()
        if overridingOpt != nil && logicalWidth.isCalcSize() && logicalWidth.isAuto() {
            // A flex-basis used as the main size, where `auto` means the width property rather than the width this box would otherwise take.
            contentWidths = logicalWidthContributionsForSizeImpl(
                self[.Style].logicalWidth(),
                contentWidths.first,
                contentWidths.second
            )
        }
        return logicalWidthContributionsForSizeImpl(logicalWidth, contentWidths.first, contentWidths.second)
    }

    /// Computes intrinsic min and max logical widths for block-level children.
    @cxx
    @implementation
    public func computeBlockIntrinsicLogicalWidths() -> WebCore.RenderBox.LayoutUnitPair {
        computeBlockIntrinsicLogicalWidthsImpl()
    }

    /// Computes intrinsic min and max logical widths for a single child box.
    @cxx
    @implementation
    public func computeChildIntrinsicLogicalWidths(
        _ childBox: WebCore.RenderBox
    ) -> WebCore.RenderBox.LayoutUnitPair {
        computeChildIntrinsicLogicalWidthsImpl(childBox)
    }

    /// Returns whether this block reserves a line box when empty.
    @cxx
    @implementation
    public func hasLineIfEmpty() -> Bool {
        hasRootEditableElement()
    }

    @cxx
    @implementation
    public override func firstLineBaseline() -> WebCore.RenderBox.OptionalLayoutUnit {
        let elem = self as WebCore.RenderElement
        if elem.shouldApplyLayoutContainment() {
            return .init()
        }

        if elem.isWritingModeRoot() && !isFlexItem() {
            return .init()
        }

        var child = firstInFlowChildBox()
        while let current = child {
            let childObj = current as WebCore.RenderObject
            if (childObj.isLegend() && childObj.isExcludedFromNormalLayout()) || childObj.isOutsideListMarker() {
                child = current.nextInFlowSiblingBox()
                continue
            }
            if let baselineVal = Optional(fromCxx: current.firstLineBaseline()) {
                return .init(current.logicalTop() + baselineVal)
            }
            child = current.nextInFlowSiblingBox()
        }
        return .init()
    }

    @cxx
    @implementation
    public override func lastLineBaseline() -> WebCore.RenderBox.OptionalLayoutUnit {
        let obj = self as WebCore.RenderObject
        let elem = self as WebCore.RenderElement
        if elem.shouldApplyLayoutContainment() {
            return .init()
        }

        if elem.isWritingModeRoot() && !isFlexItem() {
            return .init()
        }

        var child = lastInFlowChildBox()
        while let current = child {
            let childObj = current as WebCore.RenderObject
            let childElem = current as WebCore.RenderElement
            if (childObj.isLegend() && childObj.isExcludedFromNormalLayout()) || childObj.isOutsideListMarker() {
                child = current.previousInFlowSiblingBox()
                continue
            }
            // CSS Align §9.1: for legacy reasons a block container that is a block-axis scroll container has its last baseline at its block-end margin edge.
            let isBlockAxisScrollContainer =
                childObj.isRenderBlockFlow()
                && !childElem.isWritingModeRoot()
                && (childObj.isHorizontalWritingMode() ? current.isScrollContainerY() : current.isScrollContainerX())
            if isBlockAxisScrollContainer {
                return .init(current.logicalTop() + current.logicalHeight() + current.marginAfter(obj.writingMode()))
            }
            if let baselineVal = Optional(fromCxx: current.lastLineBaseline()) {
                return .init(current.logicalTop() + baselineVal)
            }
            child = current.previousInFlowSiblingBox()
        }
        return .init()
    }

    /// Finds the first-letter renderer and its container for this block.
    @cxx
    @implementation
    public func firstLetterAndContainerSwift(
        _ skipThisAsFirstLetter: WebCore.RenderObject?
    ) -> WebCore.RenderBlock.FirstLetterAndContainer {
        // Don't recur
        if Optional(fromCxx: self[.Style].pseudoElementType()) == .FirstLetter {
            return .init()
        }

        // FIXME: We need to destroy the first-letter object if it is no longer the first child. Need to find
        // an efficient way to check for that situation though before implementing anything.
        guard let initialBlock = findFirstLetterBlock(self) else {
            return .init()
        }
        var firstLetterContainer: WebCore.RenderElement = initialBlock as WebCore.RenderElement

        // Drill into inlines looking for our first text descendant.
        var firstLetter = firstLetterContainer.firstChild()
        while let candidate = firstLetter {
            if candidate.isRenderText() {
                if let skip = skipThisAsFirstLetter,
                    WebCore.RenderObject.isSameRenderer(candidate, skip)
                {
                    firstLetter = candidate.nextSibling()
                    continue
                }
                break
            }

            guard let current = (candidate).asRenderElement() else {
                break
            }
            if candidate[.Style].isListMarkerStyle() {
                firstLetter = candidate.nextSibling()
            } else if candidate.isFloatingOrOutOfFlowPositioned() {
                if Optional(fromCxx: candidate[.Style].pseudoElementType()) == .FirstLetter {
                    firstLetter = current.firstChild()
                    break
                }
                firstLetter = candidate.nextSibling()
            } else if candidate.isBlockLevelReplacedOrAtomicInline()
                || candidate.isRenderButton()
                || candidate.isRenderMenuList()
            {
                break
            } else if candidate.isFlexibleBoxIncludingDeprecated() || candidate.isRenderGrid() {
                return .init()
            } else if candidate[.Style].hasFirstLetterPseudoStyle() && current.canHaveGeneratedChildren() {
                // We found a lower-level node with first-letter, which supersedes the higher-level style
                firstLetterContainer = current
                firstLetter = current.firstChild()
            } else {
                firstLetter = current.firstChild()
            }
        }

        guard let foundFirstLetter = firstLetter else {
            return .init()
        }

        return .init(foundFirstLetter, firstLetterContainer)
    }
}

// MARK: - Pagination, Fragmentation, Collapsed Margins & Margin Quirks

extension WebCore.RenderBlock {
    @cxx
    @implementation
    public override func resetEnclosingFragmentedFlowAndChildInfoIncludingDescendants(
        _ initialFragmentedFlow: WebCore.RenderFragmentedFlow?
    ) {
        if (self as WebCore.RenderObject).fragmentedFlowState() == .NotInsideFlow {
            return
        }

        let fragmentedFlow = cachedEnclosingFragmentedFlow() ?? initialFragmentedFlow
        setCachedEnclosingFragmentedFlowNeedsUpdate()
        callRenderElementResetEnclosingFragmentedFlowAndChildInfoIncludingDescendants(fragmentedFlow)
    }

    @cxx
    @implementation
    public override func offsetFromLogicalTopOfFirstPage() -> WebCore.LayoutUnit {
        offsetFromLogicalTopOfFirstPageImpl()
    }

    /// Returns whether a child box cannot be split across fragmentation boundaries.
    @cxx
    @implementation
    public func childBoxIsUnsplittableForFragmentation(_ child: borrowing WebCore.RenderBox) -> Bool {
        childBoxIsUnsplittableForFragmentationImpl(child)
    }

    /// Computes and caches the fragment range for a child box.
    @cxx
    @implementation
    public func computeFragmentRangeForBoxChild(_ box: borrowing WebCore.RenderBox) {
        computeFragmentRangeForBoxChildImpl(box)
    }

    /// Estimates the fragment range for a child box before layout.
    @cxx
    @implementation
    public func estimateFragmentRangeForBoxChild(_ box: borrowing WebCore.RenderBox) {
        estimateFragmentRangeForBoxChildImpl(box)
    }

    /// Updates the fragment range for a child box and returns whether it changed.
    @cxx
    @implementation
    public func updateFragmentRangeForBoxChild(_ box: borrowing WebCore.RenderBox) -> Bool {
        updateFragmentRangeForBoxChildImpl(box)
    }

    /// Returns the collapsed block-start margin for a child box.
    @cxx
    @implementation
    public func collapsedMarginBeforeForChild(_ child: borrowing WebCore.RenderBox) -> WebCore.LayoutUnit {
        let childBox = copy child
        let childObj = childBox as WebCore.RenderObject
        let childElem = childBox as WebCore.RenderElement
        // If the child has the same directionality as we do, then we can just return its
        // collapsed margin.
        if !childElem.isWritingModeRoot() {
            return childBox.collapsedMarginBefore()
        }

        // The child has a different directionality.  If the child is parallel, then it's just
        // flipped relative to us.  We can use the collapsed margin for the opposite edge.
        if childObj.isHorizontalWritingMode() == (self as WebCore.RenderObject).isHorizontalWritingMode() {
            return childBox.collapsedMarginAfter()
        }

        // The child is perpendicular to us, which means its margins don't collapse but are on the
        // "logical left/right" sides of the child box.  We can just return the raw margin in this case.
        return marginBeforeForChild(childBox as WebCore.RenderBoxModelObject)
    }

    /// Returns the collapsed block-end margin for a child box.
    @cxx
    @implementation
    public func collapsedMarginAfterForChild(_ child: borrowing WebCore.RenderBox) -> WebCore.LayoutUnit {
        let childBox = copy child
        let childObj = childBox as WebCore.RenderObject
        let childElem = childBox as WebCore.RenderElement
        // If the child has the same directionality as we do, then we can just return its
        // collapsed margin.
        if !childElem.isWritingModeRoot() {
            return childBox.collapsedMarginAfter()
        }

        // The child has a different directionality.  If the child is parallel, then it's just
        // flipped relative to us.  We can use the collapsed margin for the opposite edge.
        if childObj.isHorizontalWritingMode() == (self as WebCore.RenderObject).isHorizontalWritingMode() {
            return childBox.collapsedMarginBefore()
        }

        // The child is perpendicular to us, which means its margins don't collapse but are on the
        // "logical left/right" side of the child box.  We can just return the raw margin in this case.
        return marginAfterForChild(childBox as WebCore.RenderBoxModelObject)
    }

    /// Returns whether a child box has a block-start margin quirk.
    @cxx
    @implementation
    public func hasMarginBeforeQuirk(_ child: borrowing WebCore.RenderBox) -> Bool {
        let childBox = copy child
        let childObj = childBox as WebCore.RenderObject
        let childElem = childBox as WebCore.RenderElement
        // If the child has the same directionality as we do, then we can just return its
        // margin quirk.
        if !childElem.isWritingModeRoot() {
            if let childBlock = childObj.asRenderBlock() {
                return childBlock.hasMarginBeforeQuirk()
            }
            return WebCore.RenderBlock.styleMarginBeforeHasQuirk(childBox)
        }

        // The child has a different directionality. If the child is parallel, then it's just
        // flipped relative to us. We can use the opposite edge.
        if childObj.isHorizontalWritingMode() == (self as WebCore.RenderObject).isHorizontalWritingMode() {
            if let childBlock = childObj.asRenderBlock() {
                return childBlock.hasMarginAfterQuirk()
            }
            return WebCore.RenderBlock.styleMarginAfterHasQuirk(childBox)
        }

        // The child is perpendicular to us and box sides are never quirky in html.css, and we don't really care about
        // whether or not authors specified quirky ems, since they're an implementation detail.
        return false
    }

    /// Returns whether a child box has a block-end margin quirk.
    @cxx
    @implementation
    public func hasMarginAfterQuirk(_ child: borrowing WebCore.RenderBox) -> Bool {
        let childBox = copy child
        let childObj = childBox as WebCore.RenderObject
        let childElem = childBox as WebCore.RenderElement
        // If the child has the same directionality as we do, then we can just return its
        // margin quirk.
        if !childElem.isWritingModeRoot() {
            if let childBlock = childObj.asRenderBlock() {
                return childBlock.hasMarginAfterQuirk()
            }
            return WebCore.RenderBlock.styleMarginAfterHasQuirk(childBox)
        }

        // The child has a different directionality. If the child is parallel, then it's just
        // flipped relative to us. We can use the opposite edge.
        if childObj.isHorizontalWritingMode() == (self as WebCore.RenderObject).isHorizontalWritingMode() {
            if let childBlock = childObj.asRenderBlock() {
                return childBlock.hasMarginBeforeQuirk()
            }
            return WebCore.RenderBlock.styleMarginBeforeHasQuirk(childBox)
        }

        // The child is perpendicular to us and box sides are never quirky in html.css, and we don't really care about
        // whether or not authors specified quirky ems, since they're an implementation detail.
        return false
    }
}

// MARK: - Percentage Height Resolution

extension WebCore.RenderBlock {
    @cxx
    @implementation
    public override func hasDefiniteLogicalHeightForPercentageResolutionFromStyle() -> Bool {
        hasDefiniteLogicalHeightForPercentageResolutionFromStyleImpl()
    }

    internal func availableLogicalHeightForPercentageComputationImpl() -> WebCore.RenderBox.OptionalLayoutUnit {
        availableLogicalHeightForPercentageComputationBody()
    }

    @cxx
    @implementation
    public override func availableLogicalHeightForPercentageComputation() -> WebCore.RenderBox.OptionalLayoutUnit {
        availableLogicalHeightForPercentageComputationBody()
    }

    fileprivate func availableLogicalHeightForPercentageComputationBody() -> WebCore.RenderBox.OptionalLayoutUnit {
        let obj = self as WebCore.RenderObject
        // For anonymous blocks that are skipped during percentage height calculation,
        // we consider them to have an indefinite height.
        if skipContainingBlockForPercentHeightCalculationForSwift(self, false) {
            return .init()
        }

        if isFlexItem(),
            let parent = obj.parent(),
            let flexContainer = (parent as WebCore.RenderObject).asRenderFlexibleBox()
        {
            if let overridingForFlexVal = Optional(
                fromCxx: flexContainer.usedFlexItemOverridingLogicalHeightForPercentageResolution(self as WebCore.RenderBox)
            ) {
                return .init(contentBoxLogicalHeight(overridingForFlexVal))
            }
        }

        if isGridItem() {
            if let overridingForGridVal = Optional(fromCxx: overridingBorderBoxLogicalHeight()) {
                return .init(contentBoxLogicalHeight(overridingForGridVal))
            }
        }

        // Shadow content of a replaced element, sized by RenderReplaced::layoutShadowContent().
        if let parent = obj.parent(), (parent as WebCore.RenderObject).isRenderReplaced() {
            if let overridingVal = Optional(fromCxx: overridingBorderBoxLogicalHeight()) {
                return .init(contentBoxLogicalHeight(overridingVal))
            }
        }

        if let fixedHeightVal = Optional(fromCxx: tryFixedLogicalHeightZoomed()) {
            var flexBasisOverridesHeight = false
            if isFlexItem(),
                let parent = obj.parent(),
                let flexContainer = (parent as WebCore.RenderObject).asRenderFlexibleBox()
            {
                // When flex-basis is anything other than 'auto', it overrides the
                // specified main axis size. The logical height should not be
                // definite for percentage children when it IS the main axis,
                // because the flex algorithm will use flex-basis, not the CSS
                // height. logicalHeight is the item's block axis (vertical for
                // horizontal WM, horizontal for vertical WM). It aligns with the
                // main axis when they point in different physical directions.
                flexBasisOverridesHeight =
                    !styleFlexBasisIsAuto()
                    && WebCore.RenderBlock.isFlexContainerHorizontalFlowForSwift(flexContainer) != obj.isHorizontalWritingMode()
            }

            if !flexBasisOverridesHeight {
                let logicalHeight = self[.Style].logicalHeight()
                let contentBoxHeight = adjustPreferredHeightForBoxSizing(
                    logicalHeight,
                    fixedHeightVal,
                    containingBlockLogicalWidthForBoxSizing(logicalHeight)
                )
                return .init(
                    maxLayoutUnit(
                        zeroLayoutUnit(),
                        constrainContentBoxLogicalHeightByMinMax(contentBoxHeight - scrollbarLogicalHeight(), .init())
                    )
                )
            }
        }

        if shouldComputeLogicalHeightFromAspectRatio() {
            // blockSizeFromAspectRatio() derives the block size from logicalWidth(). While this box measures its own intrinsic widths it has no inline size yet,
            if !styleLogicalWidthIsSpecified() && isComputingIntrinsicLogicalWidthForSelf() {
                return .init()
            }

            return blockSizeFromAspectRatioForOwnStyle()
        }

        if obj.isOutOfFlowPositioned() && (styleLogicalHeightIsSpecified() || hasFullyConstrainedLogicalHeight()) {
            // Don't allow this to affect the block' size() member variable, since this
            // can get called while the block is still laying out its kids.
            return .init(
                maxLayoutUnit(
                    zeroLayoutUnit(),
                    (self as WebCore.RenderBox).computeLogicalHeight(logicalHeight(), zeroLayoutUnit()).extent
                        - borderAndPaddingLogicalHeight()
                        - scrollbarLogicalHeight()
                )
            )
        }

        // `stretch` resolves to the containing block's available size (a definite
        // length) when the containing block itself has a definite height. Treat it
        // as definite for percentage/stretch resolution of children.
        if styleLogicalHeightIsStretch() && Optional(fromCxx: availableLogicalHeightForPercentageComputationImpl()) != nil {
            return .init(
                maxLayoutUnit(
                    zeroLayoutUnit(),
                    (self as WebCore.RenderBox).computeLogicalHeight(logicalHeight(), zeroLayoutUnit()).extent
                        - borderAndPaddingLogicalHeight()
                        - scrollbarLogicalHeight()
                )
            )
        }

        if styleLogicalHeightIsPercentOrCalculated() {
            let logicalHeight = self[.Style].logicalHeight()
            if let heightWithScrollbarVal = Optional(fromCxx: computePercentageLogicalHeight(logicalHeight)) {
                let contentBoxHeightWithScrollbar = adjustPreferredHeightForBoxSizing(
                    logicalHeight,
                    heightWithScrollbarVal,
                    WebCore.RenderBox.OptionalLayoutUnit(containingBlockLogicalWidthForContentForSwift())
                )
                // We need to adjust for min/max height because this method does not handle the min/max of the current block, its caller does.
                // So the return value from the recursive call will not have been adjusted yet.
                return .init(
                    maxLayoutUnit(
                        zeroLayoutUnit(),
                        constrainContentBoxLogicalHeightByMinMax(
                            contentBoxHeightWithScrollbar - scrollbarLogicalHeight(),
                            .init()
                        )
                    )
                )
            }
            return .init()
        }

        if obj.isRenderView() {
            return .init(obj.view().pageOrViewLogicalHeight())
        }

        return .init()
    }
}

// MARK: - Fieldset Legend, Borders, Box Sizing & Overflow Bottom

extension WebCore.RenderBlock {
    internal func layoutExcludedChildrenImpl(_ relayoutChildren: WebCore.RelayoutChildren) {
        let obj = self as WebCore.RenderObject
        if !obj.isFieldset() {
            return
        }

        setIntrinsicBorderForFieldset(zeroLayoutUnit())
        setIntrinsicMarginBeforeForFieldset(zeroLayoutUnit())

        guard let legend = findFieldsetLegend(WebCore.RenderBlock.FieldsetIgnoreFloatingOrOutOfFlow) else {
            return
        }

        let legendObj = legend as WebCore.RenderObject
        WebCore.RenderBlock.setExcludedFromNormalLayoutForSwift(legendObj, true)

        var child = firstChildBox()
        while let current = child {
            let currentObj = current as WebCore.RenderObject
            if !WebCore.RenderObject.isSameRenderer(currentObj, legendObj) && currentObj.isLegend() {
                WebCore.RenderBlock.setExcludedFromNormalLayoutForSwift(currentObj, false)
            }
            child = current.nextSiblingBox()
        }

        if relayoutChildren == .Yes {
            (legend as WebCore.RenderElement).setChildNeedsLayout(.OnlyThis)
        }
        legend.layoutIfNeeded()

        let logicalLeft: WebCore.LayoutUnit
        if obj.writingMode().isBidiLTR() {
            switch legendObj[.Style].textAlign() {
            case .Center:
                logicalLeft = halfLayoutUnit(logicalWidth() - logicalWidthForChild(legend))
            case .Right:
                logicalLeft = logicalWidth() - borderAndPaddingEnd() - logicalWidthForChild(legend)
            default:
                logicalLeft = borderAndPaddingStart() + marginStartForChild(legend as WebCore.RenderBoxModelObject)
            }
        } else {
            switch legendObj[.Style].textAlign() {
            case .Left:
                logicalLeft = borderAndPaddingStart()
            case .Center:
                // Make sure that the extra pixel goes to the end side in RTL (since it went to the end side
                // in LTR).
                let centeredWidth = logicalWidth() - logicalWidthForChild(legend)
                logicalLeft = centeredWidth - halfLayoutUnit(centeredWidth)
            default:
                logicalLeft =
                    logicalWidth()
                    - borderAndPaddingStart()
                    - marginStartForChild(legend as WebCore.RenderBoxModelObject)
                    - logicalWidthForChild(legend)
            }
        }

        setLogicalLeftForChildImpl(legend, logicalLeft, WebCore.RenderBlock.DoNotApplyLayoutDelta)

        let fieldsetBorderBefore = callBorderBefore()
        let legendLogicalHeight = logicalHeightForChild(legend)
        let blockFlow = obj.asRenderBlockFlow()
        let legendBeforeMargin =
            (blockFlow?.shouldTrimChildMargin(.BlockStart, legend) ?? false)
            ? zeroLayoutUnit()
            : marginBeforeForChild(legend as WebCore.RenderBoxModelObject)
        let legendAfterMargin =
            (blockFlow?.shouldTrimChildMargin(.BlockEnd, legend) ?? false)
            ? zeroLayoutUnit()
            : marginAfterForChild(legend as WebCore.RenderBoxModelObject)
        let topPositionForLegend = maxLayoutUnit(zeroLayoutUnit(), halfLayoutUnit(fieldsetBorderBefore - legendLogicalHeight))
        let bottomPositionForLegend = topPositionForLegend + legendLogicalHeight + legendAfterMargin

        // Place the legend now.
        setLogicalTopForChildImpl(legend, topPositionForLegend, WebCore.RenderBlock.DoNotApplyLayoutDelta)

        // If the bottom of the legend (including its after margin) is below the fieldset border,
        // then we need to add in sufficient intrinsic border to account for this gap.
        // FIXME: Consider dropping support for the after margin of the legend. Not sure other
        // browsers support that anyway.
        if bottomPositionForLegend.rawValue() > fieldsetBorderBefore.rawValue() {
            setIntrinsicBorderForFieldset(bottomPositionForLegend - fieldsetBorderBefore)
        }

        if legendBeforeMargin.rawValue() > 0 {
            setIntrinsicMarginBeforeForFieldset(legendBeforeMargin)
        }

        // Now that the legend is included in the border extent, we can set our logical height
        // to the borderBefore (which includes the legend and its after margin if they were bigger
        // than the actual fieldset border) and then add in our padding before.
        setLogicalHeight(borderAndPaddingBefore())
    }

    /// Lays out children excluded from normal flow, such as fieldset legends.
    @cxx
    @implementation
    public func layoutExcludedChildren(_ relayoutChildren: WebCore.RelayoutChildren) {
        layoutExcludedChildrenImpl(relayoutChildren)
    }

    /// Adjusts the border box rect for painting, accounting for fieldset legends.
    @cxx
    @implementation
    public func adjustBorderBoxRectForPaintingBody(_ paintRect: WebCore.LayoutRect) -> WebCore.LayoutRect {
        var paintRect = paintRect
        let obj = self as WebCore.RenderObject
        if !obj.isFieldset() || intrinsicBorderForFieldset().rawValue() == 0 {
            return paintRect
        }

        guard let legend = findFieldsetLegend(WebCore.RenderBlock.FieldsetIgnoreFloatingOrOutOfFlow) else {
            return paintRect
        }

        let wm = obj.writingMode()
        if wm.isHorizontal() {
            let yOff = maxLayoutUnit(zeroLayoutUnit(), halfLayoutUnit(legend.borderBoxHeight() - renderBoxBorderBefore()))
            paintRect.setHeight(paintRect.height() - yOff)
            if wm.isBlockTopToBottom() {
                paintRect.setY(paintRect.y() + yOff)
            }
        } else {
            let xOff = maxLayoutUnit(zeroLayoutUnit(), halfLayoutUnit(legend.borderBoxWidth() - renderBoxBorderBefore()))
            paintRect.setWidth(paintRect.width() - xOff)
            if wm.isBlockLeftToRight() {
                paintRect.setX(paintRect.x() + xOff)
            }
        }
        return paintRect
    }

    /// Returns the rect to clip out from the border when painting a fieldset legend.
    @cxx
    @implementation
    public func paintRectToClipOutFromBorderBody(_ paintRect: WebCore.LayoutRect) -> WebCore.LayoutRect {
        var clipRect = WebCore.LayoutRect()
        let obj = self as WebCore.RenderObject
        if !obj.isFieldset() {
            return clipRect
        }
        guard let legend = findFieldsetLegend(WebCore.RenderBlock.FieldsetIgnoreFloatingOrOutOfFlow) else {
            return clipRect
        }

        let borderExtent = renderBoxBorderBefore()
        let wm = obj.writingMode()
        if wm.isHorizontal() {
            clipRect.setX(paintRect.x() + legend.x())
            clipRect.setY(
                wm.isBlockTopToBottom()
                    ? paintRect.y()
                    : paintRect.y() + paintRect.height() - borderExtent
            )
            clipRect.setWidth(legend.borderBoxWidth())
            clipRect.setHeight(borderExtent)
            // When the legend overlaps a non-block-start border (e.g. via negative
            // margin), extend the clip in the block direction to cover the legend's
            // layout box so that border behind it is not painted.
            if borderExtent.rawValue() == 0 {
                let adjustment =
                    intrinsicBorderForFieldset().rawValue() != 0
                    ? maxLayoutUnit(zeroLayoutUnit(), halfLayoutUnit(legend.borderBoxHeight() - borderExtent))
                    : zeroLayoutUnit()
                clipRect.setY(paintRect.y() + legend.y() - adjustment)
                clipRect.setHeight(legend.borderBoxHeight())
            }
        } else {
            clipRect.setX(
                wm.isBlockLeftToRight()
                    ? paintRect.x()
                    : paintRect.x() + paintRect.width() - borderExtent
            )
            clipRect.setY(paintRect.y() + legend.y())
            clipRect.setWidth(borderExtent)
            clipRect.setHeight(legend.borderBoxHeight())
            if borderExtent.rawValue() == 0 {
                let adjustment =
                    intrinsicBorderForFieldset().rawValue() != 0
                    ? maxLayoutUnit(zeroLayoutUnit(), halfLayoutUnit(legend.borderBoxWidth() - borderExtent))
                    : zeroLayoutUnit()
                clipRect.setX(paintRect.x() + legend.x() - adjustment)
                clipRect.setWidth(legend.borderBoxWidth())
            }
        }
        return clipRect
    }

    @cxx
    @implementation
    public override func borderWidths() -> WebCore.BorderShape.LayoutUnitEdges {
        if !(self as WebCore.RenderObject).isFieldset() || intrinsicBorderForFieldset().rawValue() == 0 {
            return renderBoxBorderWidthsForSwift()
        }

        return WebCore.BorderShape.LayoutUnitEdges(
            callBorderTop(),
            callBorderRight(),
            callBorderBottom(),
            callBorderLeft()
        )
    }

    @cxx
    @implementation
    public override func borderTop() -> WebCore.LayoutUnit {
        borderTopImpl()
    }

    @cxx
    @implementation
    public override func borderLeft() -> WebCore.LayoutUnit {
        borderLeftImpl()
    }

    @cxx
    @implementation
    public override func borderBottom() -> WebCore.LayoutUnit {
        borderBottomImpl()
    }

    @cxx
    @implementation
    public override func borderRight() -> WebCore.LayoutUnit {
        borderRightImpl()
    }

    @cxx
    @implementation
    public override func borderBefore() -> WebCore.LayoutUnit {
        borderBeforeImpl()
    }

    @cxx
    @implementation
    public override func marginBefore(_ writingMode: WebCore.WritingMode) -> WebCore.LayoutUnit {
        renderBoxMarginBefore(writingMode) + intrinsicMarginBeforeForFieldset()
    }

    /// Computes intrinsic min and max logical widths for a fieldset legend.
    @cxx
    @implementation
    public func computeIntrinsicLogicalWidthsForFieldsetLegend() -> WebCore.RenderBox.LayoutUnitPair {
        computeIntrinsicLogicalWidthsForFieldsetLegendImpl()
    }

    @cxx
    @implementation
    public override func adjustBorderBoxLogicalHeightForBoxSizing(_ height: WebCore.LayoutUnit) -> WebCore.LayoutUnit {
        // FIXME: We're doing this to match other browsers even though it's questionable.
        // Shouldn't height:100px mean the fieldset content gets 100px of height even if the
        // resulting fieldset becomes much taller because of the legend?
        let bordersPlusPadding = borderAndPaddingLogicalHeight()
        if (self as WebCore.RenderObject)[.Style].boxSizing() == .ContentBox {
            return height + bordersPlusPadding - intrinsicBorderForFieldset()
        }
        return maxLayoutUnit(height, bordersPlusPadding)
    }

    @cxx
    @implementation
    public override func adjustContentBoxLogicalHeightForBoxSizing(
        _ height: WebCore.RenderBox.OptionalLayoutUnit
    ) -> WebCore.LayoutUnit {
        // FIXME: We're doing this to match other browsers even though it's questionable.
        // Shouldn't height:100px mean the fieldset content gets 100px of height even if the
        // resulting fieldset becomes much taller because of the legend?
        guard var result = Optional(fromCxx: height) else {
            return zeroLayoutUnit()
        }
        if (self as WebCore.RenderObject)[.Style].boxSizing() == .BorderBox {
            result -= borderAndPaddingLogicalHeight()
        } else {
            result -= intrinsicBorderForFieldset()
        }
        return maxLayoutUnit(zeroLayoutUnit(), result)
    }

    @cxx
    @implementation
    public override func adjustIntrinsicLogicalHeightForBoxSizing(_ height: WebCore.LayoutUnit) -> WebCore.LayoutUnit {
        if (self as WebCore.RenderObject)[.Style].boxSizing() == .BorderBox {
            return height + borderAndPaddingLogicalHeight()
        }
        return height + intrinsicBorderForFieldset()
    }

    @cxx
    @implementation
    public override func intrinsicSize() -> WebCore.LayoutSize {
        if !(self as WebCore.RenderObject)[.Style].hasUsedAppearance() {
            return WebCore.LayoutSize()
        }

        // CSS UI 4: widgets are replaced elements, but WebKit has them as RenderBlock with appearance (not RenderReplaced).
        // Provide intrinsic size from the theme so they participate in replaced-element sizing paths.
        return themeControlIntrinsicSize()
    }

    /// Computes the layout overflow logical bottom for a grid or flex container.
    @cxx
    @implementation
    public static func layoutOverflowLogicalBottom(_ renderer: borrowing WebCore.RenderBlock) -> WebCore.LayoutUnit {
        let block = copy renderer
        let obj = block as WebCore.RenderObject
        assert(obj.isRenderGrid() || obj.isRenderFlexibleBox())

        var maxChildLogicalBottom = zeroLayoutUnit()
        var child = block.firstChildBox()
        while let current = child {
            if !(current as WebCore.RenderObject).isOutOfFlowPositioned() {
                let childLogicalBottom =
                    block.logicalTopForChild(current)
                    + block.logicalHeightForChild(current)
                    + block.marginAfterForChild(current as WebCore.RenderBoxModelObject)
                maxChildLogicalBottom = maxLayoutUnit(maxChildLogicalBottom, childLogicalBottom)
            }
            child = current.nextSiblingBox()
        }
        return maxLayoutUnit(block.paddingBoxLogicalBottom(), maxChildLogicalBottom + block.paddingAfter())
    }
}
