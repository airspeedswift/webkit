// Copyright (C) 1999 Lars Knoll (knoll@kde.org)
//           (C) 1999 Antti Koivisto (koivisto@kde.org)
//           (C) 2007 David Smith (catfish.man@gmail.com)
// Copyright (C) 2003-2026 Apple Inc. All rights reserved.
// Copyright (C) 2014-2016 Google Inc. All rights reserved.
// Copyright (C) Research In Motion Limited 2010. All rights reserved.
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

// MARK: - Pure Swift LayoutUnit & Tree Traversal Helpers

@inline(always)
private func maxLayoutUnit(_ a: WebCore.LayoutUnit, _ b: WebCore.LayoutUnit) -> WebCore.LayoutUnit {
    a.rawValue() > b.rawValue() ? a : b
}

@inline(always)
private func minLayoutUnit(_ a: WebCore.LayoutUnit, _ b: WebCore.LayoutUnit) -> WebCore.LayoutUnit {
    a.rawValue() < b.rawValue() ? a : b
}

@inline(always)
private func negateLayoutUnit(_ value: WebCore.LayoutUnit) -> WebCore.LayoutUnit {
    WebCore.LayoutUnit() - value
}

@inline(always)
private func isZeroLayoutUnit(_ value: WebCore.LayoutUnit) -> Bool {
    value.rawValue() == 0
}

@inline(always)
private func optionalLayoutUnit(_ value: WebCore.LayoutUnit?) -> WebCore.RenderBlockFlow.OptionalLayoutUnit {
    guard let value else {
        return .init()
    }
    return .init(value)
}

@inline(always)
private func makeLayoutUnitPair(_ first: WebCore.LayoutUnit, _ second: WebCore.LayoutUnit) -> WebCore.RenderBlockFlow.LayoutUnitPair {
    .init(first: first, second: second)
}

@inline(always)
private func < (lhs: WebCore.LayoutUnit, rhs: WebCore.LayoutUnit) -> Bool { lhs.rawValue() < rhs.rawValue() }
@inline(always)
private func > (lhs: WebCore.LayoutUnit, rhs: WebCore.LayoutUnit) -> Bool { lhs.rawValue() > rhs.rawValue() }
@inline(always)
private func <= (lhs: WebCore.LayoutUnit, rhs: WebCore.LayoutUnit) -> Bool { lhs.rawValue() <= rhs.rawValue() }
@inline(always)
private func >= (lhs: WebCore.LayoutUnit, rhs: WebCore.LayoutUnit) -> Bool { lhs.rawValue() >= rhs.rawValue() }
@inline(always)
private func == (lhs: WebCore.LayoutUnit, rhs: WebCore.LayoutUnit) -> Bool { lhs.rawValue() == rhs.rawValue() }
@inline(always)
private func != (lhs: WebCore.LayoutUnit, rhs: WebCore.LayoutUnit) -> Bool { lhs.rawValue() != rhs.rawValue() }
@inline(always)
private func optionalLayoutUnitsEqual(_ a: WebCore.LayoutUnit?, _ b: WebCore.LayoutUnit?) -> Bool {
    switch (a, b) {
    case (nil, nil): return true
    case (let x?, let y?): return x == y
    default: return false
    }
}

private func isSkippedContentRootOrSkippedContent(_ blockFlow: WebCore.RenderBlockFlow) -> Bool {
    blockFlow.isSkippedContentRootForSwift() || blockFlow.isSkippedContent()
}

private struct InlineSubtreeWalker {
    private let root: WebCore.RenderElement
    private var currentObject: WebCore.RenderObject?

    init(_ root: WebCore.RenderElement) {
        self.root = root
        self.currentObject = root.firstChild()
    }

    var current: WebCore.RenderObject? { currentObject }
    var atEnd: Bool { currentObject == nil }

    mutating func advance() {
        guard let node = currentObject else {
            return
        }
        if (node as WebCore.RenderObject).isInlineBox(), let element = node.asRenderElement(), let firstChild = element.firstChild() {
            currentObject = firstChild
            return
        }
        var cursor: WebCore.RenderObject? = node
        while let current = cursor {
            if let sibling = (current as WebCore.RenderObject).nextSibling() {
                currentObject = sibling
                return
            }
            guard let parent = (current as WebCore.RenderObject).parent(), !WebCore.RenderBlockFlow.isSameObject(parent, root) else {
                currentObject = nil
                return
            }
            cursor = parent
        }
        currentObject = nil
    }
}

private func nextObjectInPreOrder(_ current: WebCore.RenderObject, stayingWithin root: WebCore.RenderObject) -> WebCore.RenderObject? {
    if let element = current.asRenderElement(), let firstChild = element.firstChild() {
        return firstChild
    }
    return nextInPreOrderSkippingChildren(current, stayingWithin: root)
}

private func nextInPreOrderSkippingChildren(
    _ current: WebCore.RenderObject,
    stayingWithin root: WebCore.RenderObject
) -> WebCore.RenderObject? {
    var cursor: WebCore.RenderObject? = current
    while let node = cursor {
        if WebCore.RenderBlockFlow.isSameObject(node, root) {
            return nil
        }
        if let sibling = (node as WebCore.RenderObject).nextSibling() {
            return sibling
        }
        cursor = (node as WebCore.RenderObject).parent()
    }
    return nil
}

private enum PageValueEdge {
    case start
    case end
}

// MARK: - MarginInfo Construction, Intrinsic Widths, and Column Sizing

extension WebCore.RenderBlockFlow {
    fileprivate func computeMarginInfoSwift(
        _ ignoreScrollbarForAfterMargin: WebCore.RenderBlockFlow.MarginInfo.IgnoreScrollbarForAfterMargin
    ) -> WebCore.RenderBlockFlow.MarginInfo {
        assert(isRenderView() || (self as WebCore.RenderObject).parent() != nil)

        let canCollapseWithChildren = !createsNewFormattingContext() && !isRenderView()
        let canCollapseMarginBeforeWithChildren = canCollapseWithChildren && isZeroLayoutUnit(borderAndPaddingBefore())

        // We only collapse our bottom margin with our children's when our block size "behaves as auto"
        // (CSS Sizing 3) - auto, an intrinsic keyword, an unresolveable stretch, or a cyclic percentage. A
        // specified/resolvable height would risk odd visual effects when children overflow the parent yet
        // still collapse with it. We also don't collapse if we have any bottom border/padding.
        let canCollapseMarginAfterWithChildren: Bool = {
            if !canCollapseWithChildren {
                return false
            }
            if !logicalHeightBehavesAsAuto() {
                return false
            }
            if !isZeroLayoutUnit(borderAndPaddingAfter()) {
                return false
            }
            return ignoreScrollbarForAfterMargin == .Yes || (scrollbarLogicalHeight() == 0)
        }()

        let quirkContainer = isRenderTableCell() || isBody()

        // A block-start margin that our containing block trims away must not be collapsed with our children's
        // margins either, even though it is still part of our margin box. The side the containing block trims is
        // expressed in its own writing mode, so it is only our block-start margin when we share that writing mode:
        // for a block-opposing or perpendicular box it is a different edge, which does not seed the margins below.
        let blockStartMarginIsTrimmed: Bool = {
            if isWritingModeRoot() {
                return false
            }
            guard let containingBlock = (self as WebCore.RenderObject).parent()?.asRenderBlockFlow() else {
                return false
            }
            return containingBlock.shouldTrimChildMarginSwift(.BlockStart, self)
        }()

        let canCollapseOwnMarginBeforeWithChildren = canCollapseMarginBeforeWithChildren && !blockStartMarginIsTrimmed
        let positiveMargin = canCollapseOwnMarginBeforeWithChildren ? maxPositiveMarginBefore() : WebCore.LayoutUnit()
        let negativeMargin = canCollapseOwnMarginBeforeWithChildren ? maxNegativeMarginBefore() : WebCore.LayoutUnit()

        return WebCore.RenderBlockFlow.MarginInfo(
            canCollapseWithChildren,
            canCollapseMarginBeforeWithChildren,
            canCollapseMarginAfterWithChildren,
            quirkContainer,
            true,
            false,
            false,
            false,
            false,
            positiveMargin,
            negativeMargin,
            WebCore.LayoutUnit()
        )
    }

    fileprivate func previousSiblingWithOverhangingFloatsSwift() -> (block: WebCore.RenderBlockFlow?, parentHasFloats: Bool) {
        // Attempt to locate a previous sibling with overhanging floats. We skip any elements that are
        // out of flow (like floating/positioned elements), and we also skip over any objects that may have shifted
        // to avoid floats.
        var parentHasFloats = false
        var sibling = (self as WebCore.RenderObject).previousSibling()
        while let current = sibling {
            if let siblingBlock = current.asRenderBlockFlow() {
                if !siblingBlock.avoidsFloats() {
                    return (siblingBlock, parentHasFloats)
                }
            }
            if current.isFloating() {
                parentHasFloats = true
            }
            sibling = (current as WebCore.RenderObject).previousSibling()
        }
        return (nil, parentHasFloats)
    }

    fileprivate func rebuildFloatingObjectSetFromIntrudingFloatsSwift() {
        if isSkippedContentRootForLayout() {
            clearFloatingObjectsInSkippedContent()
            return
        }

        let mayHaveStaleFloatingObjects: Bool = {
            if styleIsSkippedRootOrSkippedContent() {
                return true
            }
            if let wasSkipped = wasSkippedDuringLastLayoutDueToContentVisibilityForSwift().value {
                return wasSkipped
            }
            return false
        }()
        if mayHaveStaleFloatingObjects {
            resetFloatingObjects()
        }

        var oldIntrudingFloats: [WebCore.RenderBox] = []

        if hasFloatingObjects() {
            setFloatingObjectsHorizontalWritingMode(isHorizontalWritingMode())
            if !childrenInline() {
                let count = floatingObjectCount()
                oldIntrudingFloats.reserveCapacity(Int(count))
                for index in 0..<count {
                    let floatingObject = floatingObjectViewAt(index)
                    if let renderer = floatingObject.renderer(), !floatingObject.isDescendant() {
                        if !oldIntrudingFloats.contains(where: { WebCore.RenderBlockFlow.isSameObject($0, renderer) }) {
                            oldIntrudingFloats.append(renderer)
                        }
                    }
                }
            }
            clearFloatingObjects()
        }

        // Inline blocks are covered by the isBlockLevelReplacedOrAtomicInline() check in the avoidFloats method.
        if avoidsFloats() || isDocumentElementRenderer() || isRenderView()
            || (self as WebCore.RenderObject).isFloatingOrOutOfFlowPositioned() || isRenderTableCell()
        {
            if !oldIntrudingFloats.isEmpty {
                markAllDescendantsWithFloatsForLayoutSwift(nil, true)
            }
            return
        }

        // Inline blocks are covered by the isBlockLevelReplacedOrAtomicInline() check in the avoidFloats method.
        let parentBlock: WebCore.RenderBlockFlow? = {
            if let blockFlowParent = (self as WebCore.RenderObject).parent()?.asRenderBlockFlow() {
                return blockFlowParent
            }
            if let parentObject = (self as WebCore.RenderObject).parent(), (parentObject as WebCore.RenderObject).isInlineBox() {
                return parentObject.containingBlock()?.asRenderBlockFlow()
            }
            return nil
        }()
        guard let parentBlock else {
            return
        }

        // We should not process floats if the parent node is not a RenderBlock. Otherwise, we will add
        // floats in an invalid context. This will cause a crash arising from a bad cast on the parent.
        // See <rdar://problem/8049753>, where float property is applied on a text node in a SVG.
        let (previousBlock, parentHasFloats) = previousSiblingWithOverhangingFloatsSwift()
        var logicalTopOffset = logicalTop()
        let parentHasIntrudingFloats =
            !parentHasFloats
            && (previousBlock.map { $0.isSelfCollapsingBlock() || $0.logicalTop() > logicalTopOffset } ?? true)
            && parentBlock.lowestFloatLogicalBottomSwift(WebCore.FloatingObjectType(rawValue: 3)) > logicalTopOffset
        if parentHasFloats || parentHasIntrudingFloats {
            addIntrudingFloatsSwift(parentBlock, parentBlock, parentBlock.logicalLeftOffsetForContent(), logicalTopOffset)
        }

        // First add in floats from the parent. Self-collapsing blocks let their parent track any floats that intrude into
        // them (as opposed to floats they contain themselves) so check for those here too. If margin collapsing has moved
        // us up past the top a previous sibling then we need to check for floats from the parent too.
        if let previousBlock {
            logicalTopOffset = logicalTopOffset - previousBlock.logicalTop()
            if previousBlock.lowestFloatLogicalBottomSwift(WebCore.FloatingObjectType(rawValue: 3)) > logicalTopOffset {
                addIntrudingFloatsSwift(previousBlock, parentBlock, WebCore.LayoutUnit(), logicalTopOffset)
            }
        }

        if !childrenInline() && !oldIntrudingFloats.isEmpty {
            // Add overhanging floats from the previous RenderBlock, but only if it has a float that intrudes into our space.
            let currentCount = floatingObjectCount()
            if currentCount < oldIntrudingFloats.count {
                markAllDescendantsWithFloatsForLayoutSwift(nil, true)
            } else {
                for index in 0..<currentCount {
                    let floatingObject = floatingObjectViewAt(index)
                    if let renderer = floatingObject.renderer() {
                        oldIntrudingFloats.removeAll { WebCore.RenderBlockFlow.isSameObject($0, renderer) }
                        if oldIntrudingFloats.isEmpty {
                            break
                        }
                    }
                }
                if !oldIntrudingFloats.isEmpty {
                    markAllDescendantsWithFloatsForLayoutSwift(nil, true)
                }
            }
        }
    }

    fileprivate func adjustIntrinsicLogicalWidthsForColumnsSwift(
        _ minLogicalWidth: inout WebCore.LayoutUnit,
        _ maxLogicalWidth: inout WebCore.LayoutUnit
    ) {
        if !styleColumnCountIsAuto() || !styleColumnWidthIsAuto() {
            // If there are previously intruding floats that no longer intrude, then children with floats
            // should also get layout because they might need their floating object lists cleared.
            let columnCount = styleColumnCountOrDefault(1)
            var columnWidth = WebCore.LayoutUnit()
            let colGap = columnGapSwift()
            let gapExtra = WebCore.LayoutUnit(columnCount - 1) * colGap
            if let evaluatedColumnWidth = evaluateStyleColumnWidthIfLength().value {
                columnWidth = evaluatedColumnWidth
                minLogicalWidth = minLayoutUnit(minLogicalWidth, columnWidth)
            } else {
                minLogicalWidth = minLogicalWidth * WebCore.LayoutUnit(columnCount) + gapExtra
            }
            // The min/max intrinsic widths calculated really tell how much space elements need when
            // laid out inside the columns. In order to eventually end up with the desired column width,
            // we need to convert them to values pertaining to the multicol container.
            maxLogicalWidth = maxLayoutUnit(maxLogicalWidth, columnWidth) * WebCore.LayoutUnit(columnCount) + gapExtra
        }
    }

    fileprivate func computeIntrinsicLogicalWidthContributionsSwift() -> WebCore.RenderBlockFlow.LayoutUnitPair {
        resetInlineIntrinsicWidthConstraintsIfNeeded()
        return computeBlockIntrinsicLogicalWidthContributionsBase()
    }

    fileprivate func computeIntrinsicLogicalWidthsSwift() -> WebCore.RenderBlockFlow.LayoutUnitPair {
        var minLogicalWidth = WebCore.LayoutUnit()
        var maxLogicalWidth = WebCore.LayoutUnit()

        var needAdjustIntrinsicLogicalWidthsForColumns = true
        if shouldApplySizeOrInlineSizeContainment() {
            if let width = explicitIntrinsicInnerLogicalWidthForSwift().value {
                minLogicalWidth = width
                maxLogicalWidth = width
                needAdjustIntrinsicLogicalWidthsForColumns = false
            }
        } else if childrenInline() {
            let widths = computeInlineIntrinsicLogicalWidthsSwift()
            minLogicalWidth = widths.first
            maxLogicalWidth = widths.second
        } else {
            let widths = computeBlockIntrinsicLogicalWidthsForSwift()
            minLogicalWidth = widths.first
            maxLogicalWidth = widths.second
        }

        maxLogicalWidth = maxLayoutUnit(minLogicalWidth, maxLogicalWidth)

        if needAdjustIntrinsicLogicalWidthsForColumns {
            adjustIntrinsicLogicalWidthsForColumnsSwift(&minLogicalWidth, &maxLogicalWidth)
        }

        // A horizontal marquee has no minimum width.
        if shouldResetMinimumWidthForHorizontalMarquee() {
            minLogicalWidth = WebCore.LayoutUnit()
        }

        if let adjustedFixedTableCellWidth = adjustedFixedTableCellIntrinsicLogicalWidth().value {
            maxLogicalWidth = maxLayoutUnit(minLogicalWidth, adjustedFixedTableCellWidth)
        }

        let scrollbarWidth = intrinsicScrollbarLogicalWidthIncludingGutter()
        return makeLayoutUnitPair(minLogicalWidth + scrollbarWidth, maxLogicalWidth + scrollbarWidth)
    }

    fileprivate func recomputeLogicalWidthAndColumnWidthSwift() -> Bool {
        let changed = recomputeLogicalWidth()
        let oldColumnWidth = computedColumnWidthSwift()
        computeColumnCountAndWidthForSwift()
        return changed || oldColumnWidth != computedColumnWidthSwift()
    }

    fileprivate func columnGapSwift() -> WebCore.LayoutUnit {
        // Calculate our column width and column count.
        // FIXME: Can overflow on fast/block/float/float-not-removed-from-next-sibling4.html, see https://bugs.webkit.org/show_bug.cgi?id=68744
        if styleColumnGapIsNormal() {
            return WebCore.LayoutUnit(Double(styleFontUsedSize()))
        }
        return evaluateStyleColumnGap(contentBoxLogicalWidth())
    }

    fileprivate func computeColumnCountAndWidthSwift() {
        // Calculate our column width and column count.
        // FIXME: Can overflow on fast/block/float/float-not-removed-from-next-sibling4.html, see https://bugs.webkit.org/show_bug.cgi?id=68744
        var desiredColumnCount: UInt32 = 1
        var desiredColumnWidth = contentBoxLogicalWidth()

        if documentIsPaginated() || (styleColumnCountIsAuto() && styleColumnWidthIsAuto()) || !styleHasInlineColumnAxis() {
            setComputedColumnCountAndWidthSwift(Int32(desiredColumnCount), desiredColumnWidth)
            return
        }

        let availWidth = desiredColumnWidth
        let colGap = columnGapSwift()
        let colWidth = maxLayoutUnit(WebCore.LayoutUnit(Int32(1)), evaluateStyleColumnWidthOrZero())
        let colCount = max(UInt32(1), styleColumnCountOrDefault(1))

        if styleColumnWidthIsAuto() && !styleColumnCountIsAuto() {
            desiredColumnCount = colCount
            let totalGap = WebCore.LayoutUnit(Int32(desiredColumnCount - 1)) * colGap
            desiredColumnWidth = maxLayoutUnit(
                WebCore.LayoutUnit(),
                (availWidth - totalGap) / WebCore.LayoutUnit(Int32(desiredColumnCount))
            )
        } else if !styleColumnWidthIsAuto() && styleColumnCountIsAuto() {
            let countFromWidth = ((availWidth + colGap) / (colWidth + colGap)).toUnsigned()
            desiredColumnCount = max(UInt32(1), countFromWidth)
            desiredColumnWidth = ((availWidth + colGap) / WebCore.LayoutUnit(Int32(desiredColumnCount))) - colGap
        } else {
            let countFromWidth = ((availWidth + colGap) / (colWidth + colGap)).toUnsigned()
            desiredColumnCount = max(min(colCount, countFromWidth), UInt32(1))
            desiredColumnWidth = ((availWidth + colGap) / WebCore.LayoutUnit(Int32(desiredColumnCount))) - colGap
        }
        setComputedColumnCountAndWidthSwift(Int32(desiredColumnCount), desiredColumnWidth)
    }

    fileprivate func willCreateColumnsSwift() -> Bool {
        // The following types are not supposed to create multicol context.
        if isRenderFileUploadControl() || isRenderTextControl() || isRenderListBox() {
            return false
        }
        if isRenderSVGBlock() {
            return false
        }
        if styleIsBlockRubyOrRubyText() {
            return false
        }
        if isRenderMathMLBlockForColumns() {
            return false
        }
        if firstChild() == nil {
            return false
        }
        if styleHasPseudoElementType() {
            return false
        }

        // If overflow-y is set to paged-x or paged-y on the body or html element, we'll handle the paginating in the RenderView instead.
        if styleOverflowYIsPaged() && !(isDocumentElementRenderer() || isBody()) {
            return true
        }
        if !styleSpecifiesColumns() {
            return false
        }

        // If overflow-y is set to paged-x or paged-y on the body or html element, we'll handle the paginating in the RenderView instead.
        if !styleHasInlineColumnAxis() {
            return true
        }
        if !styleColumnWidthIsAuto() {
            return true
        }
        if !styleColumnCountIsAuto() && (!isAppleBooksForColumns() || styleColumnCountOrDefault(0) > 1) {
            return true
        }

        assertionFailure()
        return false
    }

    fileprivate func setChildrenInlineSwift(_ value: Bool) {
        if childrenInline() && !value {
            destroyLineLayoutSwift()
        }
        setBlockChildrenInlineBase(value)
    }

    fileprivate func requiresFragmentedFlowSwift() -> Bool {
        willCreateColumnsSwift()
    }

    fileprivate func setComputedColumnCountAndWidthSwift(_ count: Int32, _ width: WebCore.LayoutUnit) {
        guard let flow = multiColumnFlow() else {
            return
        }
        flow.setColumnCountAndWidth(UInt32(count), width)
        flow.setProgressionIsInline(styleHasInlineColumnAxis())
        flow.setProgressionIsReversed(styleColumnProgressionIsReverse())
    }

    fileprivate func updateColumnProgressionFromStyleSwift(_ isInline: Bool, _ isReversed: Bool) {
        guard let flow = multiColumnFlow() else {
            return
        }

        var needsLayout = false
        if flow.progressionIsInline() != isInline {
            flow.setProgressionIsInline(isInline)
            needsLayout = true
        }
        if flow.progressionIsReversed() != isReversed {
            flow.setProgressionIsReversed(isReversed)
            needsLayout = true
        }
        if needsLayout {
            setNeedsLayoutAndInvalidateContentLogicalWidths()
        }
    }

    fileprivate func computedColumnWidthSwift() -> WebCore.LayoutUnit {
        if let flow = multiColumnFlow() {
            return flow.computedColumnWidth()
        }
        return contentBoxLogicalWidth()
    }

    fileprivate func computedColumnCountSwift() -> UInt32 {
        if let flow = multiColumnFlow() {
            return flow.computedColumnCount()
        }
        return 1
    }

    fileprivate func allowedLayoutOverflowSwift() -> WebCore.LayoutOptionalOutsets {
        var allowance = allowedLayoutOverflowBase()

        if !styleAlignContentIsNormal() && hasRareBlockFlowData() {
            let negShift = negateLayoutUnit(rareAlignContentShift())
            if isHorizontalWritingMode() {
                allowance.setTop(WebCore.RenderBox.OptionalLayoutUnit(negShift))
            } else {
                allowance.setLeft(WebCore.RenderBox.OptionalLayoutUnit(negShift))
            }
        }

        if multiColumnFlow() != nil && !styleColumnProgressionIsNormal() {
            if isHorizontalWritingMode() != !styleHasInlineColumnAxis() {
                allowance = allowance.xFlippedCopy()
            } else {
                allowance = allowance.yFlippedCopy()
            }
        }

        return allowance
    }
}

// MARK: - @cxx @implementation Entry Points (Group B)

extension WebCore.RenderBlockFlow {
    @cxx
    @implementation
    internal func computeMarginInfo(
        _ ignoreScrollbarForAfterMargin: WebCore.RenderBlockFlow.MarginInfo.IgnoreScrollbarForAfterMargin
    ) -> WebCore.RenderBlockFlow.MarginInfo {
        computeMarginInfoSwift(ignoreScrollbarForAfterMargin)
    }

    @cxx
    @implementation
    internal func rebuildFloatingObjectSetFromIntrudingFloats() {
        rebuildFloatingObjectSetFromIntrudingFloatsSwift()
    }

    @cxx
    @implementation
    internal func adjustIntrinsicLogicalWidthsForColumnsBody(
        _ minLogicalWidth: WebCore.LayoutUnit,
        _ maxLogicalWidth: WebCore.LayoutUnit
    ) -> WebCore.RenderBlockFlow.LayoutUnitPair {
        var minW = minLogicalWidth
        var maxW = maxLogicalWidth
        adjustIntrinsicLogicalWidthsForColumnsSwift(&minW, &maxW)
        return makeLayoutUnitPair(minW, maxW)
    }

    @cxx
    @implementation
    internal func computeIntrinsicLogicalWidthContributionsBody() -> WebCore.RenderBlockFlow.LayoutUnitPair {
        computeIntrinsicLogicalWidthContributionsSwift()
    }

    @cxx
    @implementation
    internal func computeIntrinsicLogicalWidthsBody() -> WebCore.RenderBlockFlow.LayoutUnitPair {
        computeIntrinsicLogicalWidthsSwift()
    }

    @cxx
    @implementation
    internal func recomputeLogicalWidthAndColumnWidth() -> Bool {
        recomputeLogicalWidthAndColumnWidthSwift()
    }

    @cxx
    @implementation
    internal func columnGap() -> WebCore.LayoutUnit {
        columnGapSwift()
    }

    @cxx
    @implementation
    internal func computeColumnCountAndWidth() {
        computeColumnCountAndWidthSwift()
    }

    @cxx
    @implementation
    internal func willCreateColumns() -> Bool {
        willCreateColumnsSwift()
    }

    @cxx
    @implementation
    internal override func setChildrenInline(_ value: Bool) {
        setChildrenInlineSwift(value)
    }

    @cxx
    @implementation
    internal func requiresFragmentedFlow() -> Bool {
        requiresFragmentedFlowSwift()
    }

    @cxx
    @implementation
    internal func setComputedColumnCountAndWidth(_ count: Int32, _ width: WebCore.LayoutUnit) {
        setComputedColumnCountAndWidthSwift(count, width)
    }

    @cxx
    @implementation
    internal func updateColumnProgressionFromStyleBody(_ isInline: Bool, _ isReversed: Bool) {
        updateColumnProgressionFromStyleSwift(isInline, isReversed)
    }

    @cxx
    @implementation
    internal func computedColumnWidth() -> WebCore.LayoutUnit {
        computedColumnWidthSwift()
    }

    @cxx
    @implementation
    internal func computedColumnCount() -> UInt32 {
        computedColumnCountSwift()
    }

    @cxx
    @implementation
    internal override func allowedLayoutOverflow() -> WebCore.LayoutOptionalOutsets {
        allowedLayoutOverflowSwift()
    }
}

// MARK: - Block Layout, Align-Content, Line-Clamp, and Percentage-Height Descendants

private func formattingContextRootIntrinsicLogicalWidthsDependOnOwnHeight(_ formattingContextRoot: WebCore.RenderBlock) -> Bool {
    assert(formattingContextRoot.createsNewFormattingContext())

    if WebCore.RenderBlockFlow.gridIntrinsicLogicalWidthsDependOnLogicalHeight(formattingContextRoot) {
        return true
    }
    if WebCore.RenderBlockFlow.flexBoxIntrinsicLogicalWidthsDependOnOwnHeight(formattingContextRoot) {
        return true
    }
    return false
}

private func contentFitsWithinMaximumLines(_ lineClampContainer: WebCore.RenderBlockFlow) -> Bool {
    // With line-clamp, trim-end applies to the last line before the clamp point (see LineBoxBuilder::applyTextBoxTrimOnLineBoxIfNeeded).
    var blockWithClampedLine: WebCore.RenderBlockFlow?
    var descendant: WebCore.RenderObject? = lineClampContainer
    while let current = descendant {
        if let blockFlow = current.asRenderBlockFlow(),
            blockFlow.childrenInline(),
            blockFlow.hasEllipsisInBlockDirectionOnLastFormattedLine()
        {
            blockWithClampedLine = blockFlow
            break
        }
        descendant = nextObjectInPreOrder(current, stayingWithin: lineClampContainer)
    }
    guard let clampedBlock = blockWithClampedLine, clampedBlock.inlineLayoutContentFitsWithinMaximumLines() else {
        return false
    }

    var cursor: WebCore.RenderObject? = clampedBlock
    while let renderer = cursor, !WebCore.RenderBlockFlow.isSameObject(renderer, lineClampContainer) {
        guard let parent = (renderer as WebCore.RenderObject).parent() else {
            break
        }
        if (parent as WebCore.RenderObject).isInlineBox() {
            cursor = parent
            continue
        }
        if let blockFlow = parent.asRenderBlockFlow(), blockFlow.childrenInline() {
            if !blockFlow.inlineLayoutContentFitsWithinMaximumLines() {
                return false
            }
            cursor = parent
            continue
        }
        // Laid out clamped, block-end margins may still take the line-clamp container past the block size limit (see LineClampUpdater::autoClampPoints).
        // Then the clamp point is the previous one.
        if renderer.nextInFlowSibling() != nil {
            return false
        }
        cursor = parent
    }
    return true
}

extension WebCore.RenderBlockFlow {
    fileprivate func layoutBlockWithNoChildrenBodySwift() {
        assert(firstChild() == nil)

        // Empty block containers produce empty formatting lines which may affect trim-start/end.
        rebuildFloatingObjectSetFromIntrudingFloatsSwift()

        (self as WebCore.RenderBox).updateLogicalWidth()

        if !isRenderTableCell() {
            initMaxMarginValues()
            setHasMarginBeforeQuirkForSwift(hasMarginBeforeQuirkForChild(self))
            setHasMarginAfterQuirkForSwift(hasMarginAfterQuirkForChild(self))
        }
        let emptyLineHeight = hasLineIfEmptyForSwift() ? lineHeightForSwift() : WebCore.LayoutUnit()
        setLogicalHeight(borderAndPaddingLogicalHeight() + scrollbarLogicalHeight() + emptyLineHeight)
        updateLogicalHeight()

        clearOverflow()
        addVisualEffectOverflow()
        addVisualOverflowFromTheme()

        if hasLayer() {
            updateLayerTransform()
        }
    }

    fileprivate func layoutBlockSetupSwift(
        _ relayoutChildren: WebCore.RelayoutChildren,
        _ pageLogicalHeight: WebCore.LayoutUnit
    ) -> WebCore.RenderBlockFlow.LayoutBlockSetupResult {
        // FIXME: RenderMarquee::computePosition may trigger layout by calling min/maxContentLogicalWidthContribution during didLayout.
        dirtyForLayoutFromPercentageHeightDescendantsIfBasisChangedSwift()

        var effectiveRelayout = relayoutChildren
        if recomputeLogicalWidthAndColumnWidthSwift() {
            effectiveRelayout = .Yes
        }

        if layoutStateHasLegacyLineClamp() && !isFieldset() {
            effectiveRelayout = .Yes
        }

        rebuildFloatingObjectSetFromIntrudingFloatsSwift()

        let previousHeight = logicalHeight()
        // Before computing our logical width, dirty the preferred widths of any percent-height
        // descendants with intrinsic aspect ratios. Our height may have changed, and those
        // descendants' preferred widths depend on our height transitively (via height: % and
        // aspect ratio). This must happen before recomputeLogicalWidthAndColumnWidth() so that
        // a shrink-to-fit width (e.g., a float) picks up the updated preferred widths. Descendants that resolve their
        // percentage against a basis that hasn't changed since they were last dirtied are left alone.
        resetLogicalHeightBeforeLayoutIfNeeded()

        let paginationCheck = checkForPaginationLogicalHeightChangeSwift(effectiveRelayout, pageLogicalHeight)
        return WebCore.RenderBlockFlow.LayoutBlockSetupResult(
            relayoutChildren: paginationCheck.relayoutChildren,
            previousHeight: previousHeight,
            pageLogicalHeight: paginationCheck.pageLogicalHeight,
            pageLogicalHeightChanged: paginationCheck.pageLogicalHeightChanged
        )
    }

    fileprivate func layoutBlockIterationBodySwift(
        _ relayoutChildren: WebCore.RelayoutChildren,
        _ isPaginated: Bool,
        _ previousHeight: WebCore.LayoutUnit
    ) -> WebCore.RenderBlockFlow.LayoutBlockIterationResult {
        var mutableRelayoutChildren = relayoutChildren
        preparePaginationBeforeBlockLayout(&mutableRelayoutChildren)
        let pageRemaining = isPaginated ? pageLogicalHeightForOffsetSwift(WebCore.LayoutUnit()) : WebCore.LayoutUnit()

        // We use four values, maxTopPos, maxTopNeg, maxBottomPos, and maxBottomNeg, to track
        // our current maximal positive and negative margins. These values are used when we
        // are collapsed with adjacent blocks, so for example, if you have block A and B
        // collapsing together, then you'd take the maximal positive margin from both A and B
        // and subtract it from the maximal negative margin from both A and B to get the
        // true collapsed margin. This algorithm is recursive, so when we finish layout()
        // our block knows its current maximal positive/negative values.
        //
        // Start out by setting our margin values to our current margins. Table cells have
        // no margins, so we don't fill in the values for table cells.
        let isCell = isRenderTableCell()
        if !isCell {
            initMaxMarginValues()
            setHasMarginBeforeQuirkForSwift(hasMarginBeforeQuirkForChild(self))
            setHasMarginAfterQuirkForSwift(hasMarginAfterQuirkForChild(self))
            setPaginationStrut(WebCore.LayoutUnit())
        }
        if firstChild() == nil && !isAnonymousBlock() {
            setChildrenInlineSwift(true)
        }
        dirtyForLayoutFromPercentageHeightDescendantsIfBasisChangedSwift()

        let childrenResult = layoutInFlowChildrenWrapper(mutableRelayoutChildren, previousHeight)
        // Expand our intrinsic height to encompass floats.
        let toAdd = borderAndPaddingAfter() + scrollbarLogicalHeight()
        let lowestFloat = lowestFloatLogicalBottomSwift(WebCore.FloatingObjectType(rawValue: 3))
        if lowestFloat > (logicalHeight() - toAdd) && createsNewFormattingContext() && !establishesLineClampContainerSwift() {
            setLogicalHeight(lowestFloat + toAdd)
        }
        let shouldContinue = shouldBreakAtLineToAvoidWidow()
        if shouldContinue {
            setEverHadLayout()
        }
        return WebCore.RenderBlockFlow.LayoutBlockIterationResult(
            relayoutChildren: mutableRelayoutChildren,
            repaintLogicalTop: childrenResult.repaintLogicalTop,
            repaintLogicalBottom: childrenResult.repaintLogicalBottom,
            maxFloatLogicalBottom: childrenResult.maxFloatLogicalBottom,
            pageRemaining: pageRemaining,
            shouldContinue: shouldContinue
        )
    }

    fileprivate func layoutBlockAfterLoopBeforeSecondStatePushSwift(
        _ isPaginated: Bool,
        _ pageRemaining: WebCore.LayoutUnit,
        _ repaintLogicalTop: WebCore.LayoutUnit,
        _ repaintLogicalBottom: WebCore.LayoutUnit
    ) -> WebCore.RenderBlockFlow.LayoutBlockPostLoopResult {
        let oldHeight = logicalHeight()
        var afterPaddingEdge = paddingBoxLogicalBottom()

        updateLogicalHeight()
        let newHeight = logicalHeight()

        // When min-height increases the block's height beyond the auto height, the last
        // child's bottom margin can no longer collapse through the parent (CSS2 8.3.1).
        // Reset the propagated after-margin to just the parent's own margin.
        if newHeight > oldHeight && styleLogicalHeightIsAuto() && !styleLogicalMinHeightIsAutoOrPossiblyZero() {
            let ownAfter = marginAfterForWritingMode()
            setMaxMarginAfterValuesSwift(
                maxLayoutUnit(WebCore.LayoutUnit(), ownAfter),
                maxLayoutUnit(WebCore.LayoutUnit(), negateLayoutUnit(ownAfter))
            )
        }

        var nextRepaintTop = repaintLogicalTop
        var nextRepaintBottom = repaintLogicalBottom
        var alignContentShift = WebCore.LayoutUnit()

        // Alignment isn't supported when fragmenting.
        let shouldApplyAlignContent =
            !(isPaginated && pageRemaining <= newHeight)
            && !isRenderTableCell()
            && !elementIsHTMLInput()
        if shouldApplyAlignContent {
            alignContentShift = shiftForAlignContentSwift(oldHeight, &nextRepaintTop, &nextRepaintBottom)
            afterPaddingEdge = afterPaddingEdge + alignContentShift
            if alignContentShift < WebCore.LayoutUnit() {
                setRareAlignContentShift(alignContentShift)
            }
        } else if hasRareBlockFlowData() {
            setRareAlignContentShift(WebCore.LayoutUnit())
        }

        return WebCore.RenderBlockFlow.LayoutBlockPostLoopResult(
            oldHeight: oldHeight,
            newHeight: newHeight,
            afterPaddingEdge: afterPaddingEdge,
            alignContentShift: alignContentShift,
            repaintLogicalTop: nextRepaintTop,
            repaintLogicalBottom: nextRepaintBottom
        )
    }

    fileprivate func layoutBlockOverflowAndOutOfFlowSwift(
        _ relayoutChildren: WebCore.RelayoutChildren,
        _ previousHeight: WebCore.LayoutUnit,
        _ oldHeight: WebCore.LayoutUnit,
        _ newHeight: WebCore.LayoutUnit,
        _ maxFloatLogicalBottom: WebCore.LayoutUnit,
        _ afterPaddingEdge: WebCore.LayoutUnit,
        _ alignContentShift: WebCore.LayoutUnit
    ) {
        if oldHeight != newHeight {
            if oldHeight > newHeight && maxFloatLogicalBottom > newHeight && !childrenInline() {
                // One of our children's floats may have become an overhanging float for us. We need to look for it.
                var child = firstChild()
                while let current = child {
                    if let blockFlow = current.asRenderBlockFlow(), !(blockFlow as WebCore.RenderObject).isFloatingOrOutOfFlowPositioned() {
                        if blockFlow.lowestFloatLogicalBottomSwift(WebCore.FloatingObjectType(rawValue: 3)) + blockFlow.logicalTop()
                            > newHeight
                        {
                            _ = addOverhangingFloatsSwift(blockFlow)
                        }
                    }
                    child = (current as WebCore.RenderObject).nextSibling()
                }
            }
        }

        // Add overflow from children (unless we're multi-column, since in that case all our child overflow is clipped anyway).
        var contentArea = blockStartRelativeContentBoxRect()
        if isHorizontalWritingMode() {
            contentArea.shiftMaxYEdgeTo(afterPaddingEdge - paddingAfter())
        } else {
            contentArea.shiftMaxXEdgeTo(afterPaddingEdge - paddingAfter())
        }
        updateInFlowDescendantTransformsAfterLayout()
        computeInFlowOverflowForBlockLayout(contentArea, isHorizontalWritingMode())

        if isDocumentElementRenderer() || previousHeight != newHeight || !isZeroLayoutUnit(alignContentShift) {
            layoutOutOfFlowBoxes(.Yes)
        } else {
            layoutOutOfFlowBoxes(relayoutChildren)
        }
        addOverflowFromOutOfFlowBoxesForSwift()
    }

    fileprivate func layoutBlockFinishAndPartialRepaintSwift(
        _ didFullRepaint: Bool,
        _ repaintLogicalTop: WebCore.LayoutUnit,
        _ repaintLogicalBottom: WebCore.LayoutUnit
    ) {
        // FIXME: This repaint logic should be moved into a separate helper function!
        // Repaint with our new bounds if they are different from our old bounds.
        if !didFullRepaint && repaintLogicalTop != repaintLogicalBottom && (usedVisibilityIsVisible() || enclosingLayerHasVisibleContent())
        {
            // FIXME: We could tighten up the left and right invalidation points if we let layoutInlineChildren fill them in based off the particular lines
            // it had to lay out. We wouldn't need the hasNonVisibleOverflow() hack in that case either.
            var repaintLogicalLeft = logicalLeftVisualOverflow()
            var repaintLogicalRight = logicalRightVisualOverflow()
            if hasNonVisibleOverflow() {
                // If we have clipped overflow, we should use layout overflow as well, since visual overflow from lines didn't propagate to our block's overflow.
                // Note the old code did this as well but even for overflow:visible. The addition of hasNonVisibleOverflow() at least tightens up the hack a bit.
                // layoutInlineChildren should be patched to compute the entire repaint rect.
                repaintLogicalLeft = minLayoutUnit(repaintLogicalLeft, logicalLeftLayoutOverflow())
                repaintLogicalRight = maxLayoutUnit(repaintLogicalRight, logicalRightLayoutOverflow())
            }

            var repaintRect: WebCore.LayoutRect
            if isHorizontalWritingMode() {
                repaintRect = WebCore.LayoutRect(
                    repaintLogicalLeft,
                    repaintLogicalTop,
                    repaintLogicalRight - repaintLogicalLeft,
                    repaintLogicalBottom - repaintLogicalTop
                )
            } else {
                repaintRect = WebCore.LayoutRect(
                    repaintLogicalTop,
                    repaintLogicalLeft,
                    repaintLogicalBottom - repaintLogicalTop,
                    repaintLogicalRight - repaintLogicalLeft
                )
            }

            if hasNonVisibleOverflow() {
                // Don't allow this rect to spill out of our overflow box.
                let scrollPos = scrollPositionForSwift()
                repaintRect.moveBy(WebCore.LayoutPoint(negateLayoutUnit(scrollPos.width()), negateLayoutUnit(scrollPos.height())))
                repaintRect.intersect(WebCore.LayoutRect(WebCore.LayoutPoint(), borderBoxSize()))
            }

            // Make sure the rect is still non-empty after intersecting for overflow above
            if !repaintRect.isEmpty() {
                repaintRectangleForSwift(repaintRect)
                if hasReflection() {
                    repaintRectangleForSwift(reflectedRect(repaintRect))
                }
            }
        }
    }

    fileprivate func dirtyForLayoutFromPercentageHeightDescendantSwift(_ descendant: WebCore.RenderBox) {
        // then we have to dirty preferred widths, since even enclosing blocks can become dirty as a result.
        // (A horizontal flexbox that contains an inline image wrapped in an anonymous block for example.)
        var ancestor = descendant.containingBlock()
        while let current = ancestor, !WebCore.RenderBlockFlow.isSameObject(current, self) {
            if (current as WebCore.RenderObject).isOutOfFlowPositioned() {
                return
            }
            ancestor = current.containingBlock()
        }

        // Also propagate into nested percent-height descendants: a block whose percent-height
        // children themselves have percent-height replaced elements with aspect ratios (e.g.
        // #target -> div[height:100%] -> canvas[height:100%]) needs its own descendants dirtied
        // so that the preferred widths cascade correctly up the tree.
        if let formattingContextRoot = descendant.asRenderBlock(),
            formattingContextRoot.createsNewFormattingContext(),
            formattingContextRootIntrinsicLogicalWidthsDependOnOwnHeight(formattingContextRoot)
        {
            descendant.invalidateContentLogicalWidths()
        }

        var cursor: WebCore.RenderElement? = descendant
        while let renderer = cursor, !WebCore.RenderBlockFlow.isSameObject(renderer, self), !renderer.normalChildNeedsLayout() {
            renderer.setChildNeedsLayoutOnlyThis()
            if let renderBox = renderer.asRenderBox() {
                // Also propagate into nested percent-height descendants: a block whose percent-height
                // children themselves have percent-height replaced elements with aspect ratios (e.g.
                // #target -> div[height:100%] -> canvas[height:100%]) needs its own descendants dirtied
                // so that the preferred widths cascade correctly up the tree.
                if renderBox.hasIntrinsicAspectRatio() || renderBox.styleAspectRatioHasRatio() {
                    renderBox.invalidateContentLogicalWidths()
                }
                // Descendants registered later resolve against the basis at that time, so forget the recorded one.
                if let blockFlow = renderBox.asRenderBlockFlow() {
                    blockFlow.dirtyForLayoutFromPercentageHeightDescendantsSwift()
                }
            }
            cursor = renderer.containerForSwift()
        }
    }

    fileprivate func dirtyForLayoutFromPercentageHeightDescendantsSwift() {
        let count = percentHeightDescendantCount()
        if count == 0 {
            return
        }
        for index in 0..<count {
            if let descendant = percentHeightDescendantAt(index) {
                dirtyForLayoutFromPercentageHeightDescendantSwift(descendant)
            }
        }
    }

    fileprivate func dirtyForLayoutFromPercentageHeightDescendantsIfBasisChangedSwift() {
        let count = percentHeightDescendantCount()
        if count == 0 {
            // See RenderBox::computePercentageLogicalHeightGeneric().
            if hasRareBlockFlowData() {
                setRareHasPercentageBasisForDescendants(false)
            }
            return
        }

        // See RenderBox::computePercentageLogicalHeightGeneric().
        let percentageBasis = availableLogicalHeightForPercentageComputationForSwift().value
        let hasRecordedBasis = hasRarePercentageBasisForDescendants()
        let recordedBasis = rarePercentageBasisForDescendants().value
        let percentageBasisIsUnchanged =
            !isRenderTableCell() && !isRenderView() && hasRecordedBasis && optionalLayoutUnitsEqual(recordedBasis, percentageBasis)
        setRarePercentageBasisForDescendants(optionalLayoutUnit(percentageBasis))
        let inQuirksMode = documentInQuirksMode()

        func resolvesOnlyAgainstPercentageBasis(_ descendant: WebCore.RenderBox) -> Bool {
            // Exit if no alignment necessary.
            if descendant.isRenderTable() && (descendant as WebCore.RenderObject).isOutOfFlowPositioned() {
                return false
            }
            let isHorizontal = descendant.isHorizontalWritingMode()
            var containingBlock = descendant.containingBlock()
            while let current = containingBlock {
                if current.isHorizontalWritingMode() != isHorizontal {
                    return false
                }
                if WebCore.RenderBlockFlow.isSameObject(current, self) {
                    return true
                }
                if inQuirksMode && !(current as WebCore.RenderObject).isAnonymous() {
                    return false
                }
                containingBlock = current.containingBlock()
            }
            return false
        }

        for index in 0..<count {
            guard let descendant = percentHeightDescendantAt(index) else {
                continue
            }
            if percentageBasisIsUnchanged && resolvesOnlyAgainstPercentageBasis(descendant) {
                continue
            }
            dirtyForLayoutFromPercentageHeightDescendantSwift(descendant)
        }
    }

    fileprivate func shiftForAlignContentSwift(
        _ intrinsicLogicalHeight: WebCore.LayoutUnit,
        _ repaintLogicalTop: inout WebCore.LayoutUnit,
        _ repaintLogicalBottom: inout WebCore.LayoutUnit
    ) -> WebCore.LayoutUnit {
        let resolved = resolvedAlignContentInfo()
        if resolved.isNormalOrStartward {
            return WebCore.LayoutUnit()
        }

        let computedLogicalHeight = logicalHeight()
        var space = computedLogicalHeight - intrinsicLogicalHeight
        if space <= WebCore.LayoutUnit() {
            if resolved.isOverflowSafe(isScrollContainerY()) {
                return WebCore.LayoutUnit()
            }
        }
        if resolved.isCentered {
            space = space / WebCore.LayoutUnit(Int32(2))
        }

        if hasInlineLayout() {
            shiftInlineLayoutLinesByInBlockDirection(space)
        } else {
            var child = firstChildBox()
            while let current = child {
                // "A point between two in-flow block-level sibling boxes in the line-clamp container's block formatting context."
                // https://drafts.csswg.org/css-overflow-4/#line-clamp-containers
                if !current.isFloating() {
                    setLogicalTopForChild(current, logicalTopForChild(current) + space)
                    if (current as WebCore.RenderObject).isOutOfFlowPositioned()
                        && current.styleHasStaticBlockPosition(isHorizontalWritingMode())
                    {
                        assert(current.layer() != nil)
                        if let childLayer = current.layer() {
                            childLayer.setStaticBlockPosition(childLayer.staticBlockPosition() + space)
                        }
                        current.setChildNeedsLayoutOnlyThis()
                    }
                }
                child = current.nextSiblingBox()
            }
        }
        if hasFloatingObjects() {
            shiftFloatingObjectsBy(space)
        }

        if space < WebCore.LayoutUnit() {
            repaintLogicalTop = repaintLogicalTop + space
        } else {
            repaintLogicalBottom = repaintLogicalBottom + space
        }

        return space
    }

    fileprivate func establishesLineClampContainerSwift() -> Bool {
        // FIXME: We should bail out sooner when subtree layout entry point is _inside_ a skipped subtree.
        lineClampShouldDiscardOverflow() && multiColumnFlow() == nil
    }

    fileprivate func layoutInFlowChildrenOnceSwift(
        _ relayoutChildren: WebCore.RelayoutChildren,
        _ previousHeight: WebCore.LayoutUnit
    ) -> WebCore.RenderBlockFlow.LayoutInFlowChildrenScopedResult {
        var repaintLogicalTop = WebCore.LayoutUnit()
        var repaintLogicalBottom = WebCore.LayoutUnit()
        var maxFloatLogicalBottom = WebCore.LayoutUnit()

        if childrenInline() {
            layoutInlineChildrenSwift(relayoutChildren, previousHeight, &repaintLogicalTop, &repaintLogicalBottom)
        } else {
            layoutBlockChildrenSwift(relayoutChildren, &maxFloatLogicalBottom)
        }

        let didTrimEndAtClampPoint = layoutStateDidTrimEndAtClampPoint()
        return WebCore.RenderBlockFlow.LayoutInFlowChildrenScopedResult(
            repaintLogicalTop: repaintLogicalTop,
            repaintLogicalBottom: repaintLogicalBottom,
            maxFloatLogicalBottom: maxFloatLogicalBottom,
            didTrimEndAtClampPoint: didTrimEndAtClampPoint
        )
    }

    fileprivate func prepareRelayoutForLineClampSwift() {
        rebuildFloatingObjectSetFromIntrudingFloatsSwift()
        var descendant = nextObjectInPreOrder(self, stayingWithin: self)
        while let current = descendant {
            if let box = current.asRenderBox() {
                box.setNeedsLayoutOnlyThis()
            }
            descendant = nextObjectInPreOrder(current, stayingWithin: self)
        }
    }

    fileprivate func layoutBlockChildrenSwift(
        _ relayoutChildren: WebCore.RelayoutChildren,
        _ maxFloatLogicalBottom: inout WebCore.LayoutUnit
    ) {
        assert(firstChild() != nil)

        setLogicalHeight(borderAndPaddingBefore())

        // Fieldsets need to find their legend and position it inside the border of the object.
        // The legend then gets skipped during normal layout. The same is true for ruby text.
        // It doesn't get included in the normal layout process but is instead skipped.
        var marginInfo = computeMarginInfoSwift(.No)

        let marginTrimBlockStartFromContainingBlock = layoutStateMarginTrimBlockStart()
        let newMarginTrimBlockStartForSubtree: Bool = {
            if styleMarginTrimContains(.BlockStart) {
                return true
            }
            if !marginInfo.canCollapseMarginBeforeWithChildren() && marginTrimBlockStartFromContainingBlock {
                return false
            }
            return marginTrimBlockStartFromContainingBlock
        }()

        var marginTrimBlockStart = newMarginTrimBlockStartForSubtree
        if marginTrimBlockStart != marginTrimBlockStartFromContainingBlock {
            setLayoutStateMarginTrimBlockStart(marginTrimBlockStart)
        }
        defer {
            if marginTrimBlockStart != marginTrimBlockStartFromContainingBlock {
                setLayoutStateMarginTrimBlockStart(marginTrimBlockStartFromContainingBlock)
            }
        }

        // Let's find out if this float box is (was) intruding to sibling boxes and mark them for layout accordingly.
        if hasFloatingObjects() {
            resetFloatingContextAndEnsurePlacedFloats()
        }

        // Let's find out if this float box is (was) intruding to sibling boxes and mark them for layout accordingly.
        layoutExcludedChildrenForSwift(relayoutChildren)

        let paginated = layoutStateIsPaginated()
        var previousFloatLogicalBottom = WebCore.LayoutUnit()
        maxFloatLogicalBottom = WebCore.LayoutUnit()

        var next = firstChildBox()
        while let child = next {
            next = child.nextSiblingBox()

            if child.isExcludedFromNormalLayout() {
                continue
            }

            if isSkippedContentForLayout(child) && !(isRenderMultiColumnFlow() || multiColumnFlow() != nil) {
                assert(child.isColumnSpanner())
                child.clearNeedsLayout()
                child.clearNeedsLayoutForSkippedContent()
                continue
            }

            updateBlockChildDirtyBitsBeforeLayoutForSwift(relayoutChildren, child)

            if (child as WebCore.RenderObject).isOutOfFlowPositioned() {
                if relayoutChildren == .Yes && positionedAlignmentDependsOnStaticPositionRectangleSize(child) {
                    child.setChildNeedsLayoutOnlyThis()
                }
                child.containingBlock()?.addOutOfFlowBox(child)
                adjustOutOfFlowBlockSwift(child, marginInfo)
                continue
            }

            if child.isFloating() {
                setChildForcedHiddenByLineClampIfAfterClampPoint(child)
                if child.isForceHiddenByLineClamp() {
                    skipLayoutForForcedHiddenByLineClamp(child)
                    continue
                }
                child.setIsClippedByLineClamp(isInsideLineClampContainer(child))

                // What follows this child is after the clamp point.
                if child.selfNeedsLayout() && child.everHadLayout() {
                    var nextSibling = (child as WebCore.RenderObject).nextSibling()
                    while let sibling = nextSibling {
                        if let block = sibling.asRenderBlockFlow() {
                            if !(block.avoidsFloats() && !block.shrinkToAvoidFloats()) {
                                if isSkippedContentRootOrSkippedContent(block) || block.containsFloatSwift(child) {
                                    block.markAllDescendantsWithFloatsForLayoutSwift(nil, true)
                                }
                            }
                        }
                        nextSibling = (sibling as WebCore.RenderObject).nextSibling()
                    }
                }

                insertFloatingBoxAndMarkForLayoutSwift(child)
                adjustFloatingBlockSwift(marginInfo)
                continue
            }

            layoutBlockChildSwift(
                child,
                &marginInfo,
                &previousFloatLogicalBottom,
                &maxFloatLogicalBottom,
                paginated: paginated,
                marginTrimBlockStart: &marginTrimBlockStart
            )

            // Only a block that is still at the block-start edge has its margin trimmed; a preceding line or block has already cleared that state.
            advanceLineClampIfAfterBox(child)
        }

        if styleMarginTrimContains(.BlockEnd) {
            adjustBlockEndChildrenForMarginTrimSwift()
        }
        // FIXME: A preceding sibling's block-end margin collapses through a self-collapsing child to the block-end
        // edge, so it is adjoining the trimmed edge and should be trimmed too, but it has already been accumulated
        // into MarginInfo by the time we get here and still contributes to our block size when we cannot collapse
        // with our children. The block-start edge handles the equivalent case with LayoutState::marginTrimBlockStart.
        // The trimmed margins themselves are discarded by marginValuesForChild, but any self collapsing child
        // at the block-end edge still needs its position adjusted to below the last non self-collapsing child in
        // its containing block, so walk back up the container to find them.
        // The children it positions are in flow, so their containing block is the block whose children it walks.
        let borderBoxLogicalHeight = handleAfterSideOfBlockSwift(&marginInfo, logicalHeight() - borderAndPaddingBefore())
        setLogicalHeight(borderBoxLogicalHeight)
    }

    fileprivate func layoutBlockChildFromInlineLayoutSwift(
        _ child: WebCore.RenderBox,
        _ contentHeight: WebCore.LayoutUnit,
        _ initialMarginInfo: WebCore.RenderBlockFlow.MarginInfo
    ) -> WebCore.RenderBlockFlow.BlockPositionAndMargin {
        // FIXME: A preceding sibling's block-end margin collapses through a self-collapsing child to the block-end
        // edge, so it is adjoining the trimmed edge and should be trimmed too, but it has already been accumulated
        // into MarginInfo by the time we get here and still contributes to our block size when we cannot collapse
        // with our children. The block-start edge handles the equivalent case with LayoutState::marginTrimBlockStart.
        // The trimmed margins themselves are discarded by marginValuesForChild, but any self collapsing child
        // at the block-end edge still needs its position adjusted to below the last non self-collapsing child in
        // its containing block, so walk back up the container to find them.
        // The children it positions are in flow, so their containing block is the block whose children it walks.
        setLogicalHeight(contentHeight)

        var marginInfo = initialMarginInfo
        var previousMarginTrimBlockStart: Bool?
        if styleMarginTrimContains(.BlockStart) && marginInfo.canCollapseWithMarginBefore() {
            // at the block-end edge still needs its position adjusted to below the last non self-collapsing child in
            // its containing block, so walk back up the container to find them.
            previousMarginTrimBlockStart = layoutStateMarginTrimBlockStart()
            setLayoutStateMarginTrimBlockStart(true)
        }

        var previousFloatLogicalBottom = WebCore.LayoutUnit()
        var maxFloatLogicalBottom = WebCore.LayoutUnit()
        var marginTrimBlockStart = layoutStateMarginTrimBlockStart()
        layoutBlockChildSwift(
            child,
            &marginInfo,
            &previousFloatLogicalBottom,
            &maxFloatLogicalBottom,
            paginated: layoutStateIsPaginated(),
            marginTrimBlockStart: &marginTrimBlockStart
        )

        if let saved = previousMarginTrimBlockStart {
            setLayoutStateMarginTrimBlockStart(saved)
        }

        return WebCore.RenderBlockFlow.BlockPositionAndMargin(
            childLogicalTop: logicalTopForChild(child),
            containerLogicalBottom: logicalHeight(),
            marginInfo: marginInfo
        )
    }

    fileprivate func adjustBlockEndChildrenForMarginTrimSwift() {
        assert(styleMarginTrimContains(.BlockEnd))
        // We hit another type of block child that doesn't apply to our search. We can just
        // end the search since nothing before this block can affect the bottom margin of the outer one we are trimming for.
        var containingBlock: WebCore.RenderBlockFlow = self
        var child = lastChildBox()
        while let current = child {
            if current.isExcludedFromNormalLayout() || !(current as WebCore.RenderObject).isInFlow() {
                child = current.previousSiblingBox()
                continue
            }

            if current.isSelfCollapsingBlock() {
                containingBlock.setLogicalTopForChild(current, containingBlock.logicalHeight())
                child = current.previousSiblingBox()
            } else if let nestedBlock = current.asRenderBlockFlow(),
                nestedBlock.isBlockContainer(),
                !nestedBlock.childrenInline(),
                !nestedBlock.styleMarginTrimContains(.BlockEnd)
            {
                // We hit another type of block child that doesn't apply to our search. We can just
                // end the search since nothing before this block can affect the bottom margin of the outer one we are trimming for.
                if !nestedBlock.computeMarginInfoSwift(.Yes).canCollapseMarginAfterWithChildren() {
                    break
                }
                containingBlock = nestedBlock
                child = current.lastChildBox()
            } else {
                // We hit another type of block child that doesn't apply to our search. We can just
                // end the search since nothing before this block can affect the bottom margin of the outer one we are trimming for.
                break
            }
        }
    }

    fileprivate func simplifiedNormalFlowLayoutSwift() {
        if !childrenInline() {
            simplifiedNormalFlowLayoutBase()
            return
        }

        var walker = InlineSubtreeWalker(self)
        while !walker.atEnd {
            if let renderer = walker.current {
                if let box = renderer.asRenderBox(), box.needsLayout() && !(box as WebCore.RenderObject).isOutOfFlowPositioned() {
                    box.layout()
                } else if renderer.isRenderText() || renderer.isRenderLineBreak() || (renderer as WebCore.RenderObject).isInlineBox() {
                    renderer.clearNeedsLayout()
                }
            }
            walker.advance()
        }

        if let damageRect = updateInlineLayoutOverflow().value {
            repaintRectangleForSwift(damageRect)
        }
    }

    fileprivate func computeAndSetLineLayoutPathSwift() {
        if lineLayoutPath() != WebCore.RenderBlockFlow.UndeterminedPath {
            return
        }
        setLineLayoutPathForSwift(WebCore.RenderBlockFlow.InlinePath)
    }

    fileprivate func layoutInlineChildrenSwift(
        _ relayoutChildren: WebCore.RelayoutChildren,
        _ previousHeight: WebCore.LayoutUnit,
        _ repaintLogicalTop: inout WebCore.LayoutUnit,
        _ repaintLogicalBottom: inout WebCore.LayoutUnit
    ) {
        layoutExcludedChildrenForSwift(relayoutChildren)
        computeAndSetLineLayoutPathSwift()
        layoutInlineContentSwift(relayoutChildren, previousHeight, &repaintLogicalTop, &repaintLogicalBottom)
    }

    fileprivate func performBlockStepSizingSwift(_ child: WebCore.RenderBox, _ blockStepSizeForChild: WebCore.LayoutUnit) {
        performBlockStepSizingHelper(child, blockStepSizeForChild, logicalMarginBoxHeightForChild(child))
    }

    fileprivate func layoutBlockChildSwift(
        _ child: WebCore.RenderBox,
        _ marginInfo: inout WebCore.RenderBlockFlow.MarginInfo,
        _ previousFloatLogicalBottom: inout WebCore.LayoutUnit,
        _ maxFloatLogicalBottom: inout WebCore.LayoutUnit,
        paginated: Bool,
        marginTrimBlockStart: inout Bool
    ) {
        // Cache our old rect so that we can dirty the proper repaint rects if the child moves.
        setChildForcedHiddenByLineClampIfAfterClampPoint(child)
        if child.isForceHiddenByLineClamp() {
            skipLayoutForForcedHiddenByLineClamp(child)
            return
        }

        let oldPosMarginBefore = maxPositiveMarginBefore()
        let oldNegMarginBefore = maxNegativeMarginBefore()

        // logicalTopEstimate, returned by estimateLogicalTopPosition, might be saturated for
        // very large elements. If it does the comparison with oldLogicalTop might yield a
        // false negative as adding and removing margins, borders etc from a saturated number
        // might yield incorrect results. If this is the case always mark for layout.
        child.computeAndSetBlockDirectionMargins(self)

        // logicalTopEstimate, returned by estimateLogicalTopPosition, might be saturated for
        // very large elements. If it does the comparison with oldLogicalTop might yield a
        // false negative as adding and removing margins, borders etc from a saturated number
        // might yield incorrect results. If this is the case always mark for layout.
        var estimateWithoutPagination = WebCore.LayoutUnit()
        let logicalTopEstimate = estimateLogicalTopPositionSwift(
            child,
            marginInfo,
            &estimateWithoutPagination,
            paginated: paginated,
            marginTrimBlockStart: marginTrimBlockStart
        )

        // If an element might be affected by the presence of floats, then always mark it for
        // layout.
        let oldRect = child.borderBoxRectInContainer()
        let oldLogicalTop = logicalTopForChild(child)

        let oldLayoutDelta = layoutDelta()

        // If an element might be affected by the presence of floats, then always mark it for
        // layout.
        setLogicalTopForChildWithDelta(child, logicalTopEstimate)
        estimateFragmentRangeForBoxChild(child)

        let childBlockFlow = child.asRenderBlockFlow()
        var markDescendantsWithFloats = false
        if logicalTopEstimate != oldLogicalTop && !child.avoidsFloats(), let childBlockFlow, childBlockFlow.containsFloatsSwift() {
            markDescendantsWithFloats = true
        } else if logicalTopEstimate.mightBeSaturated() {
            // Cache if we are at the top of the block right now.
            markDescendantsWithFloats = true
        } else if !child.avoidsFloats() || child.shrinkToAvoidFloats() {
            // Cache if we are at the top of the block right now.
            let fb = maxLayoutUnit(previousFloatLogicalBottom, lowestFloatLogicalBottomSwift(WebCore.FloatingObjectType(rawValue: 3)))
            if fb > logicalTopEstimate {
                markDescendantsWithFloats = true
            }
        }

        if let childBlockFlow {
            if markDescendantsWithFloats {
                childBlockFlow.markAllDescendantsWithFloatsForLayoutSwift(nil, true)
            }
            if !child.isWritingModeRoot() {
                previousFloatLogicalBottom = maxLayoutUnit(
                    previousFloatLogicalBottom,
                    oldLogicalTop + childBlockFlow.lowestFloatLogicalBottomSwift(WebCore.FloatingObjectType(rawValue: 3))
                )
            }
        }

        child.markForPaginationRelayoutIfNeeded()

        let childHadLayout = child.everHadLayout()
        if child.needsLayout() {
            child.layout()
        }

        if let blockStepSizeForChild = evaluatedChildBlockStepSize(child).value {
            performBlockStepSizingSwift(child, blockStepSizeForChild)
        }

        // The child's width depends on the line width. When the child shifts to clear an item, its width can
        // change (because it has more available line width). So mark the item as dirty.
        let atBeforeSideOfBlock = marginInfo.atBeforeSideOfBlock()
        let logicalTopBeforeClear = collapseMarginsSwift(
            child,
            &marginInfo,
            paginated: paginated,
            marginTrimBlockStart: marginTrimBlockStart
        )
        var logicalTopAfterClear = clearFloatsIfNeededSwift(
            child,
            &marginInfo,
            oldPosMarginBefore,
            oldNegMarginBefore,
            logicalTopBeforeClear
        )

        if paginated {
            logicalTopAfterClear = adjustBlockChildForPaginationSwift(
                logicalTopAfterClear,
                estimateWithoutPagination,
                child,
                atBeforeSideOfBlock && logicalTopBeforeClear == logicalTopAfterClear
            )
        }

        setLogicalTopForChildWithDelta(child, logicalTopAfterClear)

        // We are no longer at the top of the block if we encounter a non-empty child.
        // This has to be done after checking for clear, so that margins can be reset if a clear occurred.
        let widowBreak = paginated && (childBlockFlow?.shouldBreakAtLineToAvoidWidow() ?? false)
        if logicalTopAfterClear != logicalTopEstimate || child.needsLayout() || widowBreak {
            if child.shrinkToAvoidFloats() {
                child.setChildNeedsLayoutOnlyThis()
            }
            if let childBlockFlow {
                if !child.avoidsFloats() && childBlockFlow.containsFloatsSwift() {
                    childBlockFlow.markAllDescendantsWithFloatsForLayoutSwift(nil, true)
                }
                child.markForPaginationRelayoutIfNeeded()
            }
        }

        if updateFragmentRangeForBoxChild(child) {
            child.setNeedsLayoutOnlyThis()
        }

        // If the child moved, we have to repaint it as well as any floating/positioned
        // descendants. An exception is if we need a layout. In this case, we know we're going to
        child.layoutIfNeeded()

        // If the child moved, we have to repaint it as well as any floating/positioned
        // descendants. An exception is if we need a layout. In this case, we know we're going to
        // repaint ourselves (and the child) anyway.
        if marginInfo.atBeforeSideOfBlock() && !child.isSelfCollapsingBlock() {
            marginInfo.setAtBeforeSideOfBlock(false)
            if marginTrimBlockStart {
                setLayoutStateMarginTrimBlockStart(false)
                marginTrimBlockStart = false
            }
        }

        determineLogicalLeftPositionForChildSwift(child, WebCore.RenderBlock.ApplyLayoutDeltaMode(rawValue: 0))

        // Check for an after page/column break.
        setLogicalHeight(logicalHeight() + logicalHeightForChildForFragmentationSwift(child))

        if let childBlockFlow, childBlockFlow.containsFloatsSwift() {
            maxFloatLogicalBottom = maxLayoutUnit(maxFloatLogicalBottom, addOverhangingFloatsSwift(childBlockFlow))
        }

        let childOffset = child.location() - oldRect.location()
        if !isZeroLayoutUnit(childOffset.width()) || !isZeroLayoutUnit(childOffset.height()) {
            addLayoutDelta(childOffset)

            // https://drafts.csswg.org/css-position-3/#staticpos-rect
            // > Boxes in the top layer always use the initial containing block as their static-position rectangle.
            // In other cases, we compute the static position as usual.
            if childHadLayout && !selfNeedsLayout() && child.checkForRepaintDuringLayout() {
                child.repaintDuringLayoutIfMoved(oldRect)
            }
        }

        if !childHadLayout && child.checkForRepaintDuringLayout() {
            child.repaint()
        }

        if paginated {
            if let fragmentedFlow = enclosingFragmentedFlow() {
                fragmentedFlow.fragmentedFlowDescendantBoxLaidOut(child)
            }
            let newHeight = applyAfterBreakSwift(child, logicalHeight(), &marginInfo)
            if newHeight != borderBoxHeight() {
                setLogicalHeight(newHeight)
            }
        }

        assert(layoutDeltaMatches(oldLayoutDelta))
    }

    fileprivate func layoutExcludedChildrenSwift(_ relayoutChildren: WebCore.RelayoutChildren) {
        layoutExcludedChildrenBase(relayoutChildren)

        guard let fragmentedFlow = multiColumnFlow() else {
            return
        }

        WebCore.RenderBlockFlow.setExcludedFromNormalLayoutSwift(fragmentedFlow, true)
        setLogicalTopForChild(fragmentedFlow, borderAndPaddingBefore())

        if relayoutChildren == .Yes {
            fragmentedFlow.setChildNeedsLayoutOnlyThis()
        }

        if fragmentedFlow.needsLayout() {
            var columnSet = fragmentedFlow.firstMultiColumnSet()
            while let current = columnSet {
                current.prepareForLayout(!fragmentedFlow.inBalancingPass())
                columnSet = current.nextSiblingMultiColumnSet()
            }
            fragmentedFlow.invalidateFragmentsOnlyThis()
            fragmentedFlow.setNeedsHeightsRecalculation(true)
            fragmentedFlow.layout()
        } else {
            // We don't actually update any of the variables. We just subclassed to adjust our column height.
            fragmentedFlow.setNeedsHeightsRecalculation(false)
        }
        determineLogicalLeftPositionForChildSwift(fragmentedFlow, WebCore.RenderBlock.ApplyLayoutDeltaMode(rawValue: 1))
    }

    fileprivate func checkForPaginationLogicalHeightChangeSwift(
        _ relayoutChildren: WebCore.RelayoutChildren,
        _ pageLogicalHeight: WebCore.LayoutUnit
    ) -> (relayoutChildren: WebCore.RelayoutChildren, pageLogicalHeight: WebCore.LayoutUnit, pageLogicalHeightChanged: Bool) {
        var nextRelayout = relayoutChildren
        var nextPageHeight = pageLogicalHeight
        var pageHeightChanged = false

        // and thereby eating every top margin. It should be trivial to clean up and get rid of this
        // hack once the old multicol implementation is gone (see also RenderView::pushLayoutStateForPagination).
        if !isRenderFragmentedFlow() && multiColumnFlow() == nil {
            return (nextRelayout, nextPageHeight, pageHeightChanged)
        }

        // FIXME: This is a hack to always make sure we have a page logical height, if said height
        // is known. The page logical height thing in RenderLayoutState is meaningless for flow
        // thread-based pagination (page height isn't necessarily uniform throughout the flow
        // thread), but as long as it is used universally as a means to determine whether page
        // height is known or not, we need this. Page height is unknown when column balancing is
        // enabled and flow thread height is still unknown (i.e. during the first layout pass). When
        // it's unknown, we need to prevent the pagination code from assuming page breaks everywhere
        // and thereby eating every top margin. It should be trivial to clean up and get rid of this
        // hack once the old multicol implementation is gone (see also RenderView::pushLayoutStateForPagination).
        if let fragmentedFlow = multiColumnFlow() {
            var newColumnHeight = WebCore.LayoutUnit()
            if hasDefiniteLogicalHeight() || frameViewIsPaginated() {
                let computedExtent = computeLogicalHeightExtentForPagination(WebCore.LayoutUnit(), logicalTop())
                newColumnHeight = maxLayoutUnit(
                    computedExtent - borderAndPaddingLogicalHeight() - scrollbarLogicalHeight(),
                    WebCore.LayoutUnit()
                )
                if fragmentedFlow.columnHeightAvailable() != newColumnHeight {
                    nextRelayout = .Yes
                }
            }
            fragmentedFlow.setColumnHeightAvailable(newColumnHeight)
        } else if let fragmentedFlow = asRenderFragmentedFlow() {
            // FIXME: This is a hack to always make sure we have a page logical height, if said height
            // is known. The page logical height thing in RenderLayoutState is meaningless for flow
            // thread-based pagination (page height isn't necessarily uniform throughout the flow
            // thread), but as long as it is used universally as a means to determine whether page
            // height is known or not, we need this. Page height is unknown when column balancing is
            // enabled and flow thread height is still unknown (i.e. during the first layout pass). When
            // it's unknown, we need to prevent the pagination code from assuming page breaks everywhere
            // and thereby eating every top margin. It should be trivial to clean up and get rid of this
            // hack once the old multicol implementation is gone (see also RenderView::pushLayoutStateForPagination).
            nextPageHeight = fragmentedFlow.isPageLogicalHeightKnown() ? WebCore.LayoutUnit(Int32(1)) : WebCore.LayoutUnit()
            pageHeightChanged = fragmentedFlow.pageLogicalSizeChanged()
        }

        return (nextRelayout, nextPageHeight, pageHeightChanged)
    }

    fileprivate func relayoutForPaginationSwift() -> Bool {
        guard let flow = multiColumnFlow(), flow.shouldRelayoutForPagination() else {
            return false
        }

        flow.setNeedsHeightsRecalculation(false)
        flow.setInBalancingPass(true)

        var needsRelayout = false
        var neededRelayout = false
        var firstPass = true
        repeat {
            // FIXME: We should just kick off a subtree layout here (if needed at all) see webkit.org/b/172947.
            needsRelayout = false
            var multicolSet = flow.firstMultiColumnSet()
            while let current = multicolSet {
                if current.recalculateColumnHeight(firstPass) {
                    needsRelayout = true
                }
                if needsRelayout {
                    // FIXME: We should just kick off a subtree layout here (if needed at all) see webkit.org/b/172947.
                    current.setChildNeedsLayoutOnlyThis()
                }
                multicolSet = current.nextSiblingMultiColumnSet()
            }
            if needsRelayout {
                // Since we eagerly remove the display content here, repaints issued between this invalidation (triggered by style change/content mutation) and the subsequent layout would produce empty rects.
                neededRelayout = true
                flow.setChildNeedsLayoutOnlyThis()
                setChildNeedsLayoutOnlyThis()
                layoutBlock(.No, WebCore.LayoutUnit())
            }
            firstPass = false
        } while needsRelayout

        flow.setInBalancingPass(false)
        return neededRelayout
    }
}

// MARK: - @cxx @implementation Entry Points (Block Layout)

extension WebCore.RenderBlockFlow {
    @cxx
    @implementation
    internal func layoutBlockWithNoChildrenBody() {
        layoutBlockWithNoChildrenBodySwift()
    }

    @cxx
    @implementation
    internal func layoutBlockSetup(
        _ relayoutChildren: WebCore.RelayoutChildren,
        _ pageLogicalHeight: WebCore.LayoutUnit
    ) -> WebCore.RenderBlockFlow.LayoutBlockSetupResult {
        layoutBlockSetupSwift(relayoutChildren, pageLogicalHeight)
    }

    @cxx
    @implementation
    internal func layoutBlockIterationBody(
        _ relayoutChildren: WebCore.RelayoutChildren,
        _ isPaginated: Bool,
        _ previousHeight: WebCore.LayoutUnit
    ) -> WebCore.RenderBlockFlow.LayoutBlockIterationResult {
        layoutBlockIterationBodySwift(relayoutChildren, isPaginated, previousHeight)
    }

    @cxx
    @implementation
    internal func layoutBlockAfterLoopBeforeSecondStatePush(
        _ isPaginated: Bool,
        _ pageRemaining: WebCore.LayoutUnit,
        _ repaintLogicalTop: WebCore.LayoutUnit,
        _ repaintLogicalBottom: WebCore.LayoutUnit
    ) -> WebCore.RenderBlockFlow.LayoutBlockPostLoopResult {
        layoutBlockAfterLoopBeforeSecondStatePushSwift(isPaginated, pageRemaining, repaintLogicalTop, repaintLogicalBottom)
    }

    @cxx
    @implementation
    internal func layoutBlockOverflowAndOutOfFlow(
        _ relayoutChildren: WebCore.RelayoutChildren,
        _ previousHeight: WebCore.LayoutUnit,
        _ oldHeight: WebCore.LayoutUnit,
        _ newHeight: WebCore.LayoutUnit,
        _ maxFloatLogicalBottom: WebCore.LayoutUnit,
        _ afterPaddingEdge: WebCore.LayoutUnit,
        _ alignContentShift: WebCore.LayoutUnit
    ) {
        layoutBlockOverflowAndOutOfFlowSwift(
            relayoutChildren,
            previousHeight,
            oldHeight,
            newHeight,
            maxFloatLogicalBottom,
            afterPaddingEdge,
            alignContentShift
        )
    }

    @cxx
    @implementation
    internal func layoutBlockFinishAndPartialRepaint(
        _ didFullRepaint: Bool,
        _ repaintLogicalTop: WebCore.LayoutUnit,
        _ repaintLogicalBottom: WebCore.LayoutUnit
    ) {
        layoutBlockFinishAndPartialRepaintSwift(didFullRepaint, repaintLogicalTop, repaintLogicalBottom)
    }

    @cxx
    @implementation
    internal func dirtyForLayoutFromPercentageHeightDescendant(_ descendant: WebCore.RenderBox) {
        dirtyForLayoutFromPercentageHeightDescendantSwift(descendant)
    }

    @cxx
    @implementation
    internal func dirtyForLayoutFromPercentageHeightDescendants() {
        dirtyForLayoutFromPercentageHeightDescendantsSwift()
    }

    @cxx
    @implementation
    internal func dirtyForLayoutFromPercentageHeightDescendantsIfBasisChanged() {
        dirtyForLayoutFromPercentageHeightDescendantsIfBasisChangedSwift()
    }

    @cxx
    @implementation
    internal func shiftForAlignContentBody(
        _ intrinsicLogicalHeight: WebCore.LayoutUnit,
        _ repaintLogicalTop: WebCore.LayoutUnit,
        _ repaintLogicalBottom: WebCore.LayoutUnit
    ) -> WebCore.RenderBlockFlow.ShiftAlignContentResult {
        var top = repaintLogicalTop
        var bottom = repaintLogicalBottom
        let space = shiftForAlignContentSwift(intrinsicLogicalHeight, &top, &bottom)
        return WebCore.RenderBlockFlow.ShiftAlignContentResult(shift: space, repaintLogicalTop: top, repaintLogicalBottom: bottom)
    }

    @cxx
    @implementation
    internal func establishesLineClampContainer() -> Bool {
        establishesLineClampContainerSwift()
    }

    @cxx
    @implementation
    internal func layoutInFlowChildrenOnce(
        _ relayoutChildren: WebCore.RelayoutChildren,
        _ previousHeight: WebCore.LayoutUnit
    ) -> WebCore.RenderBlockFlow.LayoutInFlowChildrenScopedResult {
        layoutInFlowChildrenOnceSwift(relayoutChildren, previousHeight)
    }

    @cxx
    @implementation
    internal func prepareRelayoutForLineClamp() {
        prepareRelayoutForLineClampSwift()
    }

    @cxx
    @implementation
    internal func contentFitsWithinMaximumLinesForSwift() -> Bool {
        contentFitsWithinMaximumLines(self)
    }

    @cxx
    @implementation
    internal func layoutBlockChildrenBody(_ relayoutChildren: WebCore.RelayoutChildren) -> WebCore.LayoutUnit {
        var maxFloatLogicalBottom = WebCore.LayoutUnit()
        layoutBlockChildrenSwift(relayoutChildren, &maxFloatLogicalBottom)
        return maxFloatLogicalBottom
    }

    @cxx
    @implementation
    internal func layoutBlockChildFromInlineLayout(
        _ child: WebCore.RenderBox,
        _ contentHeight: WebCore.LayoutUnit,
        _ marginInfo: WebCore.RenderBlockFlow.MarginInfo
    ) -> WebCore.RenderBlockFlow.BlockPositionAndMargin {
        layoutBlockChildFromInlineLayoutSwift(child, contentHeight, marginInfo)
    }

    @cxx
    @implementation
    internal func adjustBlockEndChildrenForMarginTrim() {
        adjustBlockEndChildrenForMarginTrimSwift()
    }

    @cxx
    @implementation
    internal override func simplifiedNormalFlowLayout() {
        simplifiedNormalFlowLayoutSwift()
    }

    @cxx
    @implementation
    internal func computeAndSetLineLayoutPath() {
        computeAndSetLineLayoutPathSwift()
    }

    @cxx
    @implementation
    internal func layoutInlineChildrenBody(
        _ relayoutChildren: WebCore.RelayoutChildren,
        _ previousHeight: WebCore.LayoutUnit
    ) -> WebCore.RenderBlockFlow.LayoutUnitPair {
        var repaintTop = WebCore.LayoutUnit()
        var repaintBottom = WebCore.LayoutUnit()
        layoutInlineChildrenSwift(relayoutChildren, previousHeight, &repaintTop, &repaintBottom)
        return makeLayoutUnitPair(repaintTop, repaintBottom)
    }

    @cxx
    @implementation
    internal func performBlockStepSizing(_ child: WebCore.RenderBox, _ blockStepSizeForChild: WebCore.LayoutUnit) {
        performBlockStepSizingSwift(child, blockStepSizeForChild)
    }

    @cxx
    @implementation
    internal func layoutBlockChildBody(
        _ child: WebCore.RenderBox,
        _ marginInfo: WebCore.RenderBlockFlow.MarginInfo,
        _ previousFloatLogicalBottom: WebCore.LayoutUnit,
        _ maxFloatLogicalBottom: WebCore.LayoutUnit
    ) -> WebCore.RenderBlockFlow.LayoutBlockChildResult {
        var updatedMarginInfo = marginInfo
        var prevFloat = previousFloatLogicalBottom
        var maxFloat = maxFloatLogicalBottom
        var marginTrimBlockStart = layoutStateMarginTrimBlockStart()
        layoutBlockChildSwift(
            child,
            &updatedMarginInfo,
            &prevFloat,
            &maxFloat,
            paginated: layoutStateIsPaginated(),
            marginTrimBlockStart: &marginTrimBlockStart
        )
        return WebCore.RenderBlockFlow.LayoutBlockChildResult(
            marginInfo: updatedMarginInfo,
            previousFloatLogicalBottom: prevFloat,
            maxFloatLogicalBottom: maxFloat
        )
    }

    @cxx
    @implementation
    internal override func layoutExcludedChildren(_ relayoutChildren: WebCore.RelayoutChildren) {
        layoutExcludedChildrenSwift(relayoutChildren)
    }

    @cxx
    @implementation
    internal func relayoutForPagination() -> Bool {
        relayoutForPaginationSwift()
    }
}

// MARK: - Margin Collapsing and Child Positioning

extension WebCore.RenderBlockFlow {
    fileprivate func adjustOutOfFlowBlockSwift(_ child: WebCore.RenderBox, _ marginInfo: WebCore.RenderBlockFlow.MarginInfo) {
        let isHorizontal = isHorizontalWritingMode()
        let hasStaticBlockPosition = child.styleHasStaticBlockPosition(isHorizontal)

        var blockPosition = WebCore.LayoutUnit()
        var inlinePosition = WebCore.LayoutUnit()

        // https://drafts.csswg.org/css-position-3/#staticpos-rect
        // > Boxes in the top layer always use the initial containing block as their static-position rectangle.
        // In other cases, we compute the static position as usual.
        if !child.elementIsInTopLayer() {
            blockPosition = logicalHeight()
            if !marginInfo.canCollapseWithMarginBefore() {
                // Positioned blocks don't collapse margins, so add the margin provided by
                // the container now. The child's own margin is added later when calculating its logical top.
                let collapsedBeforePos = marginInfo.positiveMargin()
                let collapsedBeforeNeg = marginInfo.negativeMargin()
                blockPosition = blockPosition + collapsedBeforePos - collapsedBeforeNeg
            }

            if child.styleOriginalDisplayIsInlineType() {
                inlinePosition = staticInlinePositionForOriginalDisplayInlineSwift(blockPosition)
            } else {
                inlinePosition = startOffsetForContent()
            }
        }

        if let childLayer = child.layer(), childLayer.staticBlockPosition() != blockPosition {
            childLayer.setStaticBlockPosition(blockPosition)
            if hasStaticBlockPosition {
                child.setChildNeedsLayoutOnlyThis()
            }
        }

        setStaticInlinePositionForChildSwift(child, inlinePosition)
    }

    fileprivate func determineLogicalLeftPositionForChildSwift(
        _ child: WebCore.RenderBox,
        _ applyDelta: WebCore.RenderBlock.ApplyLayoutDeltaMode
    ) {
        var startPosition = borderAndPaddingStart()
        let initialStartPosition = startPosition
        let wm = (self as WebCore.RenderObject).writingMode()
        let isHorizontal = wm.isHorizontal()
        let isLogicalLeftInlineStart = wm.isLogicalLeftInlineStart()
        let directionSign = isLogicalLeftInlineStart ? WebCore.LayoutUnit(Int32(1)) : WebCore.LayoutUnit(Int32(-1))
        if isHorizontal {
            if shouldPlaceVerticalScrollbarOnLeft() || styleScrollbarGutterIsStableBothEdges() {
                let verticalScrollbarWidthClampedToContentBox = minLayoutUnit(
                    WebCore.LayoutUnit(verticalScrollbarWidthForSwift()),
                    maxLayoutUnit(WebCore.LayoutUnit(), logicalWidth() - borderAndPaddingLogicalWidth())
                )
                startPosition = startPosition + directionSign * verticalScrollbarWidthClampedToContentBox
            }
        } else if styleScrollbarGutterIsStableBothEdges() {
            startPosition = startPosition + directionSign * WebCore.LayoutUnit(horizontalScrollbarHeightForSwift())
        }

        let childMarginStart = marginStartForChild(child)
        var newPosition = startPosition + childMarginStart

        var positionToAvoidFloats = WebCore.LayoutUnit()
        if child.avoidsFloats() && containsFloatsSwift() {
            positionToAvoidFloats = startOffsetForLine(logicalTopForChild(child), logicalHeightForChild(child))
        }

        let childMarginStartIsAuto = childMarginStartIsAutoForWritingMode(child)
        // If the child has an offset from the content edge to avoid floats then use that, otherwise let any negative
        // margin pull it back over the content edge or any positive margin push it out.
        // If the child is being centred then the margin calculated to do that has factored in any offset required to
        // avoid floats, so use it if necessary.
        if styleTextAlignIsWebKitCenter() || childMarginStartIsAuto {
            newPosition = maxLayoutUnit(newPosition, positionToAvoidFloats + childMarginStart)
        } else if positionToAvoidFloats > initialStartPosition {
            newPosition = maxLayoutUnit(newPosition, positionToAvoidFloats)
        }

        var cachedContentBoxLogicalWidth: WebCore.LayoutUnit?
        // justify-self self-alignment shifts a block-level box within its containing
        // block's free inline space. Unlike auto margins and the legacy -webkit-* text-
        // align values (which are folded into the used margins), this is a separate
        // inline offset, so the used margins keep their specified values.
        // https://drafts.csswg.org/css-align-3/#justify-block
        let inlineOffsetForJustifySelf: WebCore.LayoutUnit = {
            if (child as WebCore.RenderObject).isAnonymous() || (child as WebCore.RenderObject).isFloatingOrOutOfFlowPositioned()
                || (child as WebCore.RenderObject).isInline()
            {
                return WebCore.LayoutUnit()
            }
            if childMarginStartIsAuto || childMarginEndIsAutoForWritingMode(child) {
                return WebCore.LayoutUnit()
            }
            let contentWidth = contentBoxLogicalWidth()
            cachedContentBoxLogicalWidth = contentWidth
            let extraSpace = contentWidth - logicalWidthForChild(child) - childMarginStart - marginEndForChild(child)
            return inlineOffsetForChildJustifySelf(child, extraSpace)
        }()
        newPosition = newPosition + inlineOffsetForJustifySelf

        let logicalLeft: WebCore.LayoutUnit
        if isLogicalLeftInlineStart {
            logicalLeft = newPosition
        } else {
            let totalAvailableLogicalWidth = borderAndPaddingLogicalWidth() + (cachedContentBoxLogicalWidth ?? contentBoxLogicalWidth())
            logicalLeft = totalAvailableLogicalWidth - newPosition - logicalWidthForChild(child)
        }
        setLogicalLeftForChildWithMode(child, logicalLeft, applyDelta)
    }

    fileprivate func adjustFloatingBlockSwift(_ marginInfo: WebCore.RenderBlockFlow.MarginInfo) {
        // The float should be positioned taking into account the bottom margin
        // of the previous flow. We add that margin into the height, get the
        // float positioned properly, and then subtract the margin out of the
        // height again. In the case of self-collapsing blocks, we always just
        // use the top margins, since the self-collapsing block collapsed its
        // own bottom margin into its top margin.
        //
        // Note also that the previous flow may collapse its margin into the top of
        // our block. If this is the case, then we do not add the margin in to our
        // height when computing the position of the float. This condition can be tested
        // for by simply calling canCollapseWithMarginBefore. See
        // http://www.hixie.ch/tests/adhoc/css/box/block/margin-collapse/046.html for
        // an example of this scenario.
        let marginOffset = marginInfo.canCollapseWithMarginBefore() ? WebCore.LayoutUnit() : marginInfo.margin()
        setLogicalHeight(logicalHeight() + marginOffset)
        _ = positionNewFloatsSwift()
        setLogicalHeight(logicalHeight() - marginOffset)
    }

    fileprivate func setStaticInlinePositionForChildSwift(_ child: WebCore.RenderBox, _ inlinePosition: WebCore.LayoutUnit) {
        child.layer()?.setStaticInlinePosition(inlinePosition)
    }

    fileprivate func staticInlinePositionForOriginalDisplayInlineSwift(_ logicalTop: WebCore.LayoutUnit) -> WebCore.LayoutUnit {
        let textAlign = styleTextAlignForSwift()
        var logicalLeft = logicalLeftOffsetForLineForSwift(logicalTop).toFloat()
        let logicalRight = logicalRightOffsetForLineForSwift(logicalTop).toFloat()

        let wm = (self as WebCore.RenderObject).writingMode()
        var isRightAligned = false
        switch textAlign {
        case .Left, .WebKitLeft:
            break
        case .Right, .WebKitRight:
            isRightAligned = true
        case .Center, .WebKitCenter:
            logicalLeft += (logicalRight - logicalLeft) / 2
        case .Justify, .Start:
            if wm.isBidiRTL() {
                isRightAligned = true
            }
        case .End:
            if wm.isBidiLTR() {
                isRightAligned = true
            }
        @unknown default:
            break
        }

        if isRightAligned == wm.isLogicalLeftLineLeft() {
            logicalLeft = logicalRight
        }

        if !wm.isLogicalLeftInlineStart() {
            return WebCore.LayoutUnit(Double(logicalWidth().toFloat() - logicalLeft))
        }
        return WebCore.LayoutUnit(Double(logicalLeft))
    }

    fileprivate func marginValuesForChildSwift(
        _ child: WebCore.RenderBox,
        marginTrimBlockStart: Bool? = nil
    ) -> WebCore.MarginValues {
        var childBeforePositive = WebCore.LayoutUnit()
        var childBeforeNegative = WebCore.LayoutUnit()
        var childAfterPositive = WebCore.LayoutUnit()
        var childAfterNegative = WebCore.LayoutUnit()

        var beforeMargin = WebCore.LayoutUnit()
        var afterMargin = WebCore.LayoutUnit()

        let childRenderBlock = child.asRenderBlockFlow()

        // The child has a different directionality. If the child is parallel, then it's just
        // flipped relative to us. We can use the margins for the opposite edges.
        if !child.isWritingModeRoot() {
            if let childRenderBlock {
                childBeforePositive = childRenderBlock.maxPositiveMarginBefore()
                childBeforeNegative = childRenderBlock.maxNegativeMarginBefore()
                childAfterPositive = childRenderBlock.maxPositiveMarginAfter()
                childAfterNegative = childRenderBlock.maxNegativeMarginAfter()
            } else {
                beforeMargin = child.marginBeforeForOwnWritingMode()
                afterMargin = child.marginAfterForOwnWritingMode()
            }
        } else if child.isHorizontalWritingMode() == isHorizontalWritingMode() {
            // The child is perpendicular to us, which means its margins don't collapse but are on the
            // "logical left/right" sides of the child box. We can just return the raw margin in this case.
            if let childRenderBlock {
                childBeforePositive = childRenderBlock.maxPositiveMarginAfter()
                childBeforeNegative = childRenderBlock.maxNegativeMarginAfter()
                childAfterPositive = childRenderBlock.maxPositiveMarginBefore()
                childAfterNegative = childRenderBlock.maxNegativeMarginBefore()
            } else {
                beforeMargin = child.marginAfterForOwnWritingMode()
                afterMargin = child.marginBeforeForOwnWritingMode()
            }
        } else {
            // Resolve uncollapsing margins into their positive/negative buckets.
            beforeMargin = marginBeforeForChild(child)
            afterMargin = marginAfterForChild(child)
        }

        // The block-start margin is trimmed either because this is the first in-flow child of a margin-trimming
        // container, or because the layout state flag says it collapses through to the block-start edge of a
        // margin-trimming ancestor. That flag is only set while we are still at the block-start edge, so it cannot
        // reach a child that is preceded by an in-flow sibling with content. See layoutBlockChildren and the
        // clearing in layoutBlockChild.
        if !isZeroLayoutUnit(beforeMargin) {
            if beforeMargin > WebCore.LayoutUnit() {
                childBeforePositive = beforeMargin
            } else {
                childBeforeNegative = negateLayoutUnit(beforeMargin)
            }
        }
        if !isZeroLayoutUnit(afterMargin) {
            if afterMargin > WebCore.LayoutUnit() {
                childAfterPositive = afterMargin
            } else {
                childAfterNegative = negateLayoutUnit(afterMargin)
            }
        }

        // The block-start margin is trimmed either because this is the first in-flow child of a margin-trimming
        // container, or because the layout state flag says it collapses through to the block-start edge of a
        // margin-trimming ancestor. That flag is only set while we are still at the block-start edge, so it cannot
        // reach a child that is preceded by an in-flow sibling with content. See layoutBlockChildren and the
        // clearing in layoutBlockChild.
        let blockStartMarginIsTrimmed =
            shouldTrimChildMarginSwift(.BlockStart, child) || (marginTrimBlockStart ?? layoutStateMarginTrimBlockStart())
        let blockEndMarginIsTrimmed = shouldTrimChildMarginSwift(.BlockEnd, child)

        let selfCollapsingMarginsAreTrimmed = (blockStartMarginIsTrimmed || blockEndMarginIsTrimmed) && child.isSelfCollapsingBlock()

        if blockStartMarginIsTrimmed || selfCollapsingMarginsAreTrimmed {
            childBeforePositive = WebCore.LayoutUnit()
            childBeforeNegative = WebCore.LayoutUnit()
        }
        if blockEndMarginIsTrimmed || selfCollapsingMarginsAreTrimmed {
            childAfterPositive = WebCore.LayoutUnit()
            childAfterNegative = WebCore.LayoutUnit()
        }

        return WebCore.MarginValues(childBeforePositive, childBeforeNegative, childAfterPositive, childAfterNegative)
    }

    fileprivate func childrenPreventSelfCollapsingSwift() -> Bool {
        if !childrenInline() {
            return childrenPreventSelfCollapsingBase()
        }
        if hasInlineLayout() {
            return !inlineLayoutIsSelfCollapsingContent()
        }
        // Containers with no children.
        return false
    }

    fileprivate func collapseMarginsSwift(
        _ child: WebCore.RenderBox,
        _ marginInfo: inout WebCore.RenderBlockFlow.MarginInfo,
        paginated: Bool? = nil,
        marginTrimBlockStart: Bool? = nil
    ) -> WebCore.LayoutUnit {
        let logicalTopBeforeMarginCollapse = logicalHeight()
        let logicalTopAfterMarginCollapse = collapseMarginsWithChildInfoSwift(
            child,
            &marginInfo,
            paginated: paginated,
            marginTrimBlockStart: marginTrimBlockStart
        )
        let marginCollapseMovedParentRendererUp = logicalTopAfterMarginCollapse < logicalTopBeforeMarginCollapse

        // If margin collapsing with the child did not move the parent up, we don't have to recalculate intruding floats.
        // This should be handled in `rebuildFloatingObjectSetFromIntrudingFloats`.
        if !marginCollapseMovedParentRendererUp {
            return logicalTopAfterMarginCollapse
        }

        // Search for and handle potential intruding floats from previous siblings if margin collapsing moves the parent upward.
        var previousSibling = (child as WebCore.RenderObject).previousSibling()
        while let current = previousSibling {
            if let previousBlockSibling = current.asRenderBlockFlow(), !previousBlockSibling.createsNewFormattingContext() {
                if previousBlockSibling.logicalTop()
                    + previousBlockSibling.lowestFloatLogicalBottomSwift(WebCore.FloatingObjectType(rawValue: 3))
                    <= logicalTopAfterMarginCollapse
                {
                    break
                }
                // If |child| is a self-collapsing block it may have collapsed into a previous sibling and although it hasn't reduced the height of the parent yet
                // any floats from the parent will now overhang.
                let oldLogicalHeight = logicalHeight()
                setLogicalHeight(logicalTopAfterMarginCollapse)
                if previousBlockSibling.containsFloatsSwift() && !previousBlockSibling.avoidsFloats() {
                    _ = addOverhangingFloatsSwift(previousBlockSibling)
                }
                setLogicalHeight(oldLogicalHeight)
            }
            previousSibling = (current as WebCore.RenderObject).previousSibling()
        }

        // If |child|'s previous sibling is or contains a self-collapsing block that cleared a float and margin collapsing resulted in |child| moving up
        // into the margin area of the self-collapsing block then the float it clears is now intruding into |child|. Layout again so that we can look for
        // floats in the parent that overhang |child|'s new logical top.
        assert(marginCollapseMovedParentRendererUp)
        if containsFloatsSwift() && !child.avoidsFloats()
            && lowestFloatLogicalBottomSwift(WebCore.FloatingObjectType(rawValue: 3)) > logicalTopAfterMarginCollapse
        {
            child.setNeedsLayoutOnlyThis()
        }
        return logicalTopAfterMarginCollapse
    }

    fileprivate func selfCollapsingMarginBeforeWithClearSwift(_ candidate: WebCore.RenderObject?) -> WebCore.LayoutUnit? {
        guard let candidateBlockFlow = candidate?.asRenderBlockFlow() else {
            return nil
        }
        if !candidateBlockFlow.isSelfCollapsingBlock() {
            return nil
        }
        if WebCore.RenderBlockFlow.usedClearForBoxSwift(candidateBlockFlow) == .None || !containsFloatsSwift() {
            return nil
        }

        let clear = computedClearDeltaForChildSwift(candidateBlockFlow, candidateBlockFlow.logicalHeight())
        // Just because a block box has the clear property set, it does not mean we always get clearance (e.g. when the box is below the cleared floats)
        if clear < candidateBlockFlow.logicalBottom() {
            return nil
        }
        return marginValuesForChildSwift(candidateBlockFlow).positiveMarginBefore()
    }

    fileprivate func collapseMarginsWithChildInfoSwift(
        _ child: WebCore.RenderBox?,
        _ marginInfo: inout WebCore.RenderBlockFlow.MarginInfo,
        paginated: Bool? = nil,
        marginTrimBlockStart: Bool? = nil
    ) -> WebCore.LayoutUnit {
        let childIsSelfCollapsing = child?.isSelfCollapsingBlock() ?? false
        let beforeQuirk = child.map { (self as WebCore.RenderBlock).hasMarginBeforeQuirk($0) } ?? false
        let afterQuirk = child.map { (self as WebCore.RenderBlock).hasMarginAfterQuirk($0) } ?? false
        assert(!(marginTrimBlockStart ?? layoutStateMarginTrimBlockStart()) || marginInfo.atBeforeSideOfBlock())

        let childMargins =
            child.map { marginValuesForChildSwift($0, marginTrimBlockStart: marginTrimBlockStart) }
            ?? WebCore.MarginValues(WebCore.LayoutUnit(), WebCore.LayoutUnit(), WebCore.LayoutUnit(), WebCore.LayoutUnit())
        var posTop = childMargins.positiveMarginBefore()
        var negTop = childMargins.negativeMarginBefore()

        // For self-collapsing blocks, collapse our bottom margins into our
        // top to get new posTop and negTop values.
        if childIsSelfCollapsing {
            posTop = maxLayoutUnit(posTop, childMargins.positiveMarginAfter())
            negTop = maxLayoutUnit(negTop, childMargins.negativeMarginAfter())
        }

        if marginInfo.canCollapseWithMarginBefore() {
            // This child is collapsing with the top of the
            // block. If it has larger margin values, then we need to update
            // our own maximal values.
            if !documentInQuirksMode() || !marginInfo.quirkContainer() || !beforeQuirk {
                setMaxMarginBeforeValuesSwift(
                    maxLayoutUnit(posTop, maxPositiveMarginBefore()),
                    maxLayoutUnit(negTop, maxNegativeMarginBefore())
                )
            }

            // The minute any of the margins involved isn't a quirk, don't
            // collapse it away, even if the margin is smaller (www.webreference.com
            // has an example of this, a <dt> with 0.8em author-specified inside
            // a <dl> inside a <td>.
            if !marginInfo.determinedMarginBeforeQuirk() && !beforeQuirk && !isZeroLayoutUnit(posTop - negTop) {
                setHasMarginBeforeQuirkForSwift(false)
                marginInfo.setDeterminedMarginBeforeQuirk(true)
            }

            if !marginInfo.determinedMarginBeforeQuirk() && beforeQuirk && isZeroLayoutUnit(marginBeforeForWritingMode()) {
                // We have no top margin and our top child has a quirky margin.
                // We will pick up this quirky margin and pass it through.
                // This deals with the <td><div><p> case.
                // Don't do this for a block that split two inlines though. You do
                // still apply margins in this case.
                setHasMarginBeforeQuirkForSwift(true)
            }
        }

        if marginInfo.quirkContainer() && marginInfo.atBeforeSideOfBlock() && !isZeroLayoutUnit(posTop - negTop) {
            marginInfo.setHasMarginBeforeQuirk(beforeQuirk)
        }

        let logicalTopBeforeMarginCollapse = logicalHeight()
        var logicalTopAfterMarginCollapse = logicalTopBeforeMarginCollapse

        // If the child's previous sibling is a self-collapsing block that cleared a float then its top border edge has been set at the bottom border edge
        // of the float. Since we want to collapse the child's top margin with the self-collapsing block's top and bottom margins we need to adjust our parent's height to match the
        // margin top of the self-collapsing block. If the resulting collapsed margin leaves the child still intruding into the float then we will want to clear it.
        if !marginInfo.canCollapseWithMarginBefore(), let child {
            if let value = selfCollapsingMarginBeforeWithClearSwift((child as WebCore.RenderObject).previousSibling()) {
                setLogicalHeight(logicalHeight() - value)
            }
        }

        if childIsSelfCollapsing {
            // This child has no height. We need to compute our
            // position before we collapse the child's margins together,
            // so that we can get an accurate position for the zero-height block.
            let collapsedBeforePos = maxLayoutUnit(marginInfo.positiveMargin(), childMargins.positiveMarginBefore())
            let collapsedBeforeNeg = maxLayoutUnit(marginInfo.negativeMargin(), childMargins.negativeMarginBefore())
            marginInfo.setMargin(collapsedBeforePos, collapsedBeforeNeg)

            // Now collapse the child's margins together, which means examining our
            // bottom margin values as well.
            marginInfo.setPositiveMarginIfLarger(childMargins.positiveMarginAfter())
            marginInfo.setNegativeMarginIfLarger(childMargins.negativeMarginAfter())

            if !marginInfo.canCollapseWithMarginBefore() {
                // We need to make sure that the position of the self-collapsing block
                // is correct, since it could have overflowing content
                // that needs to be positioned correctly (e.g., a block that
                // had a specified height of 0 but that actually had subcontent).
                logicalTopAfterMarginCollapse = logicalHeight() + collapsedBeforePos - collapsedBeforeNeg
            }
        } else {
            if !marginInfo.atBeforeSideOfBlock()
                || (!marginInfo.canCollapseMarginBeforeWithChildren()
                    && (!documentInQuirksMode() || !marginInfo.quirkContainer() || !marginInfo.hasMarginBeforeQuirk()))
            {
                // We're collapsing with a previous sibling's margins and not
                // with the top of the block.
                let collapsed = maxLayoutUnit(marginInfo.positiveMargin(), posTop) - maxLayoutUnit(marginInfo.negativeMargin(), negTop)
                setLogicalHeight(logicalHeight() + collapsed)
                logicalTopAfterMarginCollapse = logicalHeight()
            }

            marginInfo.setPositiveMargin(childMargins.positiveMarginAfter())
            marginInfo.setNegativeMargin(childMargins.negativeMarginAfter())

            if !isZeroLayoutUnit(marginInfo.margin()) {
                marginInfo.setHasMarginAfterQuirk(afterQuirk)
            }
        }

        // If margins would pull us past the top of the next page, then we need to pull back and pretend like the margins
        // collapsed into the page edge.
        if (paginated ?? layoutStateIsPaginated()) && hasNonZeroLayoutStatePageLogicalHeight()
            && logicalTopAfterMarginCollapse > logicalTopBeforeMarginCollapse
            && hasNextPageSwift(logicalTopBeforeMarginCollapse)
        {
            let logicalTopBeforePagination = logicalTopAfterMarginCollapse
            logicalTopAfterMarginCollapse = minLayoutUnit(
                logicalTopAfterMarginCollapse,
                nextPageLogicalTopSwift(logicalTopBeforeMarginCollapse, WebCore.RenderBlockFlow.ExcludePageBoundary)
            )
            setLogicalHeight(logicalHeight() + (logicalTopAfterMarginCollapse - logicalTopBeforePagination))
        }

        return logicalTopAfterMarginCollapse
    }

    fileprivate func isChildEligibleForMarginTrimSwift(_ marginTrimSide: WebCore.Style.MarginTrimSide, _ child: WebCore.RenderBox) -> Bool {
        assert(styleMarginTrimContains(marginTrimSide))
        if !child.styleDisplayIsBlockType() {
            return false
        }
        // https://drafts.csswg.org/css-box-4/#margin-trim-block
        // 3.3.1. Trimming Block Container Content
        // For block containers specifically, margin-trim discards:
        switch marginTrimSide {
        case .BlockStart:
            return firstInFlowChildBox().map { WebCore.RenderBlockFlow.isSameObject($0, child) } ?? false
        case .BlockEnd:
            return lastInFlowChildBox().map { WebCore.RenderBlockFlow.isSameObject($0, child) } ?? false
        @unknown default:
            assertionFailure()
            return false
        }
    }

    fileprivate func shouldTrimChildMarginSwift(_ marginTrimSide: WebCore.Style.MarginTrimSide, _ child: WebCore.RenderBox) -> Bool {
        styleMarginTrimContains(marginTrimSide) && isChildEligibleForMarginTrimSwift(marginTrimSide, child)
    }

    fileprivate func clearFloatsIfNeededSwift(
        _ child: WebCore.RenderBox,
        _ marginInfo: inout WebCore.RenderBlockFlow.MarginInfo,
        _ oldTopPosMargin: WebCore.LayoutUnit,
        _ oldTopNegMargin: WebCore.LayoutUnit,
        _ yPos: WebCore.LayoutUnit
    ) -> WebCore.LayoutUnit {
        let heightIncrease = computedClearDeltaForChildSwift(child, yPos)
        if isZeroLayoutUnit(heightIncrease) {
            return yPos
        }

        if child.isSelfCollapsingBlock() {
            // For self-collapsing blocks that clear, they can still collapse their
            // margins with following siblings. Reset the current margins to represent
            // the self-collapsing block's margins only.
            let childMargins = marginValuesForChildSwift(child)
            marginInfo.setPositiveMargin(maxLayoutUnit(childMargins.positiveMarginBefore(), childMargins.positiveMarginAfter()))
            marginInfo.setNegativeMargin(maxLayoutUnit(childMargins.negativeMarginBefore(), childMargins.negativeMarginAfter()))

            // CSS2.1 states:
            // "If the top and bottom margins of an element with clearance are adjoining, its margins collapse with
            // the adjoining margins of following siblings but that resulting margin does not collapse with the bottom margin of the parent block."
            // So the parent's bottom margin cannot collapse through this block or any subsequent self-collapsing blocks. Check subsequent siblings
            // for a block with height - if none is found then don't allow the margins to collapse with the parent.
            var wouldCollapseMarginsWithParent = marginInfo.canCollapseMarginAfterWithChildren()
            var curr = child.nextSiblingBox()
            while let sibling = curr, wouldCollapseMarginsWithParent {
                if !(sibling as WebCore.RenderObject).isFloatingOrOutOfFlowPositioned() && !sibling.isSelfCollapsingBlock() {
                    wouldCollapseMarginsWithParent = false
                }
                curr = sibling.nextSiblingBox()
            }
            if wouldCollapseMarginsWithParent {
                marginInfo.setCanCollapseMarginAfterWithChildren(false)
            }

            // For now set the border-top of |child| flush with the bottom border-edge of the float so it can layout any floating or positioned children of
            // its own at the correct vertical position. If subsequent siblings attempt to collapse with |child|'s margins in |collapseMargins| we will
            // adjust the height of the parent to |child|'s margin top (which if it is positive sits up 'inside' the float it's clearing) so that all three
            // margins can collapse at the correct vertical position.
            // Per CSS2.1 we need to ensure that any negative margin-top clears |child| beyond the bottom border-edge of the float so that the top border edge of the child
            // (i.e. its clearance)  is at a position that satisfies the equation: "the amount of clearance is set so that clearance + margin-top = [height of float],
            // i.e., clearance = [height of float] - margin-top".
            setLogicalHeight(child.logicalTop() + childMargins.negativeMarginBefore())
        } else {
            setLogicalHeight(logicalHeight() + heightIncrease)
        }

        if marginInfo.canCollapseWithMarginBefore() {
            // We can no longer collapse with the top of the block since a clear
            // occurred. The empty blocks collapse into the cleared block.
            // https://www.w3.org/TR/CSS2/visuren.html#clearance
            // "CSS2.1 - Computing the clearance of an element on which 'clear' is set is done..."
            setMaxMarginBeforeValuesSwift(oldTopPosMargin, oldTopNegMargin)
            marginInfo.setAtBeforeSideOfBlock(false)
        }

        return yPos + heightIncrease
    }

    fileprivate func marginBeforeEstimateForChildSwift(
        _ child: WebCore.RenderBox,
        _ positiveMarginBefore: inout WebCore.LayoutUnit,
        _ negativeMarginBefore: inout WebCore.LayoutUnit,
        marginTrimBlockStart: Bool? = nil
    ) {
        // Give up if in quirks mode and we're a body/table cell and the top margin of the child box is quirky.
        // Give up if the child specified -webkit-margin-collapse: separate that prevents collapsing.
        if documentInQuirksMode() && (self as WebCore.RenderBlock).hasMarginBeforeQuirk(child) && (isRenderTableCell() || isBody()) {
            return
        }

        // If we are trimming the block start margins then that means
        // grandchild margins we would collapse with below are discarded along with it
        // (i.e. they would have no effect on the estimate).
        if shouldTrimChildMarginSwift(.BlockStart, child) || (marginTrimBlockStart ?? layoutStateMarginTrimBlockStart()) {
            return
        }

        let beforeChildMargin = marginBeforeForChild(child)
        positiveMarginBefore = maxLayoutUnit(positiveMarginBefore, beforeChildMargin)
        negativeMarginBefore = maxLayoutUnit(negativeMarginBefore, negateLayoutUnit(beforeChildMargin))

        guard let childBlock = child.asRenderBlockFlow() else {
            return
        }
        if childBlock.childrenInline() || childBlock.isWritingModeRoot() {
            return
        }
        if !childBlock.computeMarginInfoSwift(.Yes).canCollapseMarginBeforeWithChildren() {
            return
        }

        var grandchildBox = childBlock.firstChildBox()
        while let current = grandchildBox {
            if !(current as WebCore.RenderObject).isFloatingOrOutOfFlowPositioned() {
                break
            }
            grandchildBox = current.nextSiblingBox()
        }
        guard let grandchild = grandchildBox else {
            return
        }

        // Make sure to update the block margins now for the grandchild box so that we're looking at current values.
        if grandchild.needsLayout() {
            grandchild.computeAndSetBlockDirectionMargins(self)
            if let grandchildBlock = grandchild.asRenderBlock() {
                WebCore.RenderBlockFlow.setBlockHasMarginBeforeQuirkForSwift(
                    grandchildBlock,
                    WebCore.RenderBlockFlow.hasMarginBeforeQuirkForChild(grandchild)
                )
                WebCore.RenderBlockFlow.setBlockHasMarginAfterQuirkForSwift(
                    grandchildBlock,
                    WebCore.RenderBlockFlow.hasMarginAfterQuirkForChild(grandchild)
                )
            }
        }

        // If we have a 'clear' value but also have a margin we may not actually require clearance to move past any floats.
        // If that's the case we want to be sure we estimate the correct position including margins after any floats rather
        // than use 'clearance' later which could give us the wrong position.
        let grandchildMarginBefore =
            childBlock.shouldTrimChildMarginSwift(.BlockStart, grandchild)
            ? WebCore.LayoutUnit()
            : childBlock.marginBeforeForChild(grandchild)
        if WebCore.RenderBlockFlow.usedClearForBoxSwift(grandchild) != .None && isZeroLayoutUnit(grandchildMarginBefore) {
            return
        }

        childBlock.marginBeforeEstimateForChildSwift(grandchild, &positiveMarginBefore, &negativeMarginBefore)
    }

    fileprivate func estimateLogicalTopPositionSwift(
        _ child: WebCore.RenderBox,
        _ marginInfo: WebCore.RenderBlockFlow.MarginInfo,
        _ estimateWithoutPagination: inout WebCore.LayoutUnit,
        paginated: Bool? = nil,
        marginTrimBlockStart: Bool? = nil
    ) -> WebCore.LayoutUnit {
        // FIXME: We need to eliminate the estimation of vertical position, because when it's wrong we sometimes trigger a pathological
        // relayout if there are intruding floats.
        var logicalTopEstimate = logicalHeight()
        if !marginInfo.canCollapseWithMarginBefore() {
            var positiveMarginBefore = WebCore.LayoutUnit()
            var negativeMarginBefore = WebCore.LayoutUnit()
            if child.selfNeedsLayout() {
                marginBeforeEstimateForChildSwift(
                    child,
                    &positiveMarginBefore,
                    &negativeMarginBefore,
                    marginTrimBlockStart: marginTrimBlockStart
                )
            } else {
                // Use the cached collapsed margin values from a previous layout. Most of the time they
                // will be right.
                let marginValues = marginValuesForChildSwift(child, marginTrimBlockStart: marginTrimBlockStart)
                positiveMarginBefore = maxLayoutUnit(positiveMarginBefore, marginValues.positiveMarginBefore())
                negativeMarginBefore = maxLayoutUnit(negativeMarginBefore, marginValues.negativeMarginBefore())
            }

            logicalTopEstimate =
                logicalTopEstimate
                + maxLayoutUnit(marginInfo.positiveMargin(), positiveMarginBefore)
                - maxLayoutUnit(marginInfo.negativeMargin(), negativeMarginBefore)
        }

        let isPaginated = paginated ?? layoutStateIsPaginated()
        // Adjust logicalTopEstimate down to the next page if the margins are so large that we don't fit on the current
        // page.
        if isPaginated && hasNonZeroLayoutStatePageLogicalHeight()
            && logicalTopEstimate > logicalHeight()
            && hasNextPageSwift(logicalHeight())
        {
            logicalTopEstimate = minLayoutUnit(
                logicalTopEstimate,
                nextPageLogicalTopSwift(logicalHeight(), WebCore.RenderBlockFlow.ExcludePageBoundary)
            )
        }

        logicalTopEstimate = logicalTopEstimate + computedClearDeltaForChildSwift(child, logicalTopEstimate)
        estimateWithoutPagination = logicalTopEstimate

        if isPaginated {
            logicalTopEstimate = applyBeforeBreakSwift(child, logicalTopEstimate)
            logicalTopEstimate = adjustForUnsplittableChildSwift(child, logicalTopEstimate, WebCore.LayoutUnit(), WebCore.LayoutUnit())

            if !child.selfNeedsLayout(), let block = child.asRenderBlock() {
                logicalTopEstimate = logicalTopEstimate + block.paginationStrut()
            }
        }

        return logicalTopEstimate
    }

    fileprivate func setCollapsedBottomMarginSwift(_ marginInfo: WebCore.RenderBlockFlow.MarginInfo) {
        if marginInfo.canCollapseWithMarginAfter() && !marginInfo.canCollapseWithMarginBefore() {
            let shouldTrimBlockEndMargin = styleMarginTrimContains(.BlockEnd)
            let propagatedPositiveMargin = shouldTrimBlockEndMargin ? WebCore.LayoutUnit() : marginInfo.positiveMargin()
            let propagatedNegativeMargin = shouldTrimBlockEndMargin ? WebCore.LayoutUnit() : marginInfo.negativeMargin()
            setMaxMarginAfterValuesSwift(
                maxLayoutUnit(maxPositiveMarginAfter(), propagatedPositiveMargin),
                maxLayoutUnit(maxNegativeMarginAfter(), propagatedNegativeMargin)
            )

            if !marginInfo.hasMarginAfterQuirk() {
                setHasMarginAfterQuirkForSwift(false)
            }

            if marginInfo.hasMarginAfterQuirk() && isZeroLayoutUnit(marginAfterForWritingMode()) {
                // We have no bottom margin and our last child has a quirky margin.
                // We will pick up this quirky margin and pass it through.
                // This deals with the <td><div><p> case.
                setHasMarginAfterQuirkForSwift(true)
            }
        }
    }

    fileprivate func handleAfterSideOfBlockSwift(
        _ marginInfo: inout WebCore.RenderBlockFlow.MarginInfo,
        _ contentBoxLogicalHeight: WebCore.LayoutUnit
    ) -> WebCore.LayoutUnit {
        marginInfo.setAtAfterSideOfBlock(true)

        // We have no bottom margin and our last child has a quirky margin.
        // We will pick up this quirky margin and pass it through.
        // This deals with the <td><div><p> case.
        var borderBoxLogicalHeight = borderAndPaddingBefore() + contentBoxLogicalHeight
        if let selfCollapsingMargin = selfCollapsingMarginBeforeWithClearSwift(lastChild()) {
            borderBoxLogicalHeight = borderBoxLogicalHeight - selfCollapsingMargin
        }

        // bottom edge of the float that the child clears. The correct vertical position for the margin-collapsing we want
        if !marginInfo.canCollapseWithMarginAfter() && !marginInfo.canCollapseWithMarginBefore()
            && (!documentInQuirksMode() || !marginInfo.quirkContainer() || !marginInfo.hasMarginAfterQuirk())
        {
            borderBoxLogicalHeight = borderBoxLogicalHeight + marginInfo.margin()
        }

        borderBoxLogicalHeight = borderBoxLogicalHeight + borderAndPaddingAfter() + scrollbarLogicalHeight()

        // If we can't collapse with children then add in the bottom margin.
        borderBoxLogicalHeight = maxLayoutUnit(borderBoxLogicalHeight, borderAndPaddingLogicalHeight() + scrollbarLogicalHeight())

        setCollapsedBottomMarginSwift(marginInfo)
        return borderBoxLogicalHeight
    }

    fileprivate func setMaxMarginBeforeValuesSwift(_ pos: WebCore.LayoutUnit, _ neg: WebCore.LayoutUnit) {
        if !hasRareBlockFlowData() {
            let ownBefore = marginBeforeForWritingMode()
            let defaultPos = maxLayoutUnit(ownBefore, WebCore.LayoutUnit())
            let defaultNeg = maxLayoutUnit(negateLayoutUnit(ownBefore), WebCore.LayoutUnit())
            if pos == defaultPos && neg == defaultNeg {
                return
            }
            materializeRareBlockFlowData()
        }
        setRareMarginBeforeValues(pos, neg)
    }

    fileprivate func setMaxMarginAfterValuesSwift(_ pos: WebCore.LayoutUnit, _ neg: WebCore.LayoutUnit) {
        if !hasRareBlockFlowData() {
            let ownAfter = marginAfterForWritingMode()
            let defaultPos = maxLayoutUnit(ownAfter, WebCore.LayoutUnit())
            let defaultNeg = maxLayoutUnit(negateLayoutUnit(ownAfter), WebCore.LayoutUnit())
            if pos == defaultPos && neg == defaultNeg {
                return
            }
            materializeRareBlockFlowData()
        }
        setRareMarginAfterValues(pos, neg)
    }
}

// MARK: - @cxx @implementation Entry Points (Margin Collapsing & Positioning)

extension WebCore.RenderBlockFlow {
    @cxx
    @implementation
    internal func adjustOutOfFlowBlockBody(_ child: WebCore.RenderBox, _ marginInfo: WebCore.RenderBlockFlow.MarginInfo) {
        adjustOutOfFlowBlockSwift(child, marginInfo)
    }

    @cxx
    @implementation
    internal func determineLogicalLeftPositionForChild(_ child: WebCore.RenderBox, _ applyDelta: WebCore.RenderBlock.ApplyLayoutDeltaMode) {
        determineLogicalLeftPositionForChildSwift(child, applyDelta)
    }

    @cxx
    @implementation
    internal func adjustFloatingBlockBody(_ marginInfo: WebCore.RenderBlockFlow.MarginInfo) {
        adjustFloatingBlockSwift(marginInfo)
    }

    @cxx
    @implementation
    internal func setStaticInlinePositionForChild(_ child: WebCore.RenderBox, _ inlinePosition: WebCore.LayoutUnit) {
        setStaticInlinePositionForChildSwift(child, inlinePosition)
    }

    @cxx
    @implementation
    internal func staticInlinePositionForOriginalDisplayInline(_ logicalTop: WebCore.LayoutUnit) -> WebCore.LayoutUnit {
        staticInlinePositionForOriginalDisplayInlineSwift(logicalTop)
    }

    @cxx
    @implementation
    internal func marginValuesForChild(_ child: WebCore.RenderBox) -> WebCore.MarginValues {
        marginValuesForChildSwift(child)
    }

    @cxx
    @implementation
    internal override func childrenPreventSelfCollapsing() -> Bool {
        childrenPreventSelfCollapsingSwift()
    }

    @cxx
    @implementation
    internal func collapseMarginsBody(
        _ child: WebCore.RenderBox,
        _ marginInfo: WebCore.RenderBlockFlow.MarginInfo
    ) -> WebCore.RenderBlockFlow.LayoutUnitAndMarginInfo {
        var updatedMarginInfo = marginInfo
        let result = collapseMarginsSwift(child, &updatedMarginInfo)
        return WebCore.RenderBlockFlow.LayoutUnitAndMarginInfo(value: result, marginInfo: updatedMarginInfo)
    }

    @cxx
    @implementation
    internal func selfCollapsingMarginBeforeWithClearBody(
        _ candidate: WebCore.RenderObject?
    ) -> WebCore.RenderBlockFlow.OptionalLayoutUnit {
        optionalLayoutUnit(selfCollapsingMarginBeforeWithClearSwift(candidate))
    }

    @cxx
    @implementation
    internal func collapseMarginsWithChildInfoBody(
        _ child: WebCore.RenderBox?,
        _ marginInfo: WebCore.RenderBlockFlow.MarginInfo
    ) -> WebCore.RenderBlockFlow.LayoutUnitAndMarginInfo {
        var updatedMarginInfo = marginInfo
        let result = collapseMarginsWithChildInfoSwift(child, &updatedMarginInfo)
        return WebCore.RenderBlockFlow.LayoutUnitAndMarginInfo(value: result, marginInfo: updatedMarginInfo)
    }

    @cxx
    @implementation
    internal func isChildEligibleForMarginTrim(
        _ marginTrimSide: WebCore.Style.MarginTrimSide,
        _ child: borrowing WebCore.RenderBox
    ) -> Bool {
        isChildEligibleForMarginTrimSwift(marginTrimSide, child)
    }

    @cxx
    @implementation
    internal func clearFloatsIfNeededBody(
        _ child: WebCore.RenderBox,
        _ marginInfo: WebCore.RenderBlockFlow.MarginInfo,
        _ oldTopPosMargin: WebCore.LayoutUnit,
        _ oldTopNegMargin: WebCore.LayoutUnit,
        _ yPos: WebCore.LayoutUnit
    ) -> WebCore.RenderBlockFlow.LayoutUnitAndMarginInfo {
        var updatedMarginInfo = marginInfo
        let result = clearFloatsIfNeededSwift(child, &updatedMarginInfo, oldTopPosMargin, oldTopNegMargin, yPos)
        return WebCore.RenderBlockFlow.LayoutUnitAndMarginInfo(value: result, marginInfo: updatedMarginInfo)
    }

    @cxx
    @implementation
    internal func marginBeforeEstimateForChildBody(
        _ child: WebCore.RenderBox,
        _ positiveMarginBefore: WebCore.LayoutUnit,
        _ negativeMarginBefore: WebCore.LayoutUnit
    ) -> WebCore.RenderBlockFlow.LayoutUnitPair {
        var pos = positiveMarginBefore
        var neg = negativeMarginBefore
        marginBeforeEstimateForChildSwift(child, &pos, &neg)
        return makeLayoutUnitPair(pos, neg)
    }

    @cxx
    @implementation
    internal func estimateLogicalTopPositionBody(
        _ child: WebCore.RenderBox,
        _ marginInfo: WebCore.RenderBlockFlow.MarginInfo
    ) -> WebCore.RenderBlockFlow.LayoutUnitPair {
        var estimateWithoutPagination = WebCore.LayoutUnit()
        let estimate = estimateLogicalTopPositionSwift(child, marginInfo, &estimateWithoutPagination)
        return makeLayoutUnitPair(estimate, estimateWithoutPagination)
    }

    @cxx
    @implementation
    internal func setCollapsedBottomMarginBody(_ marginInfo: WebCore.RenderBlockFlow.MarginInfo) {
        setCollapsedBottomMarginSwift(marginInfo)
    }

    @cxx
    @implementation
    internal func handleAfterSideOfBlockBody(
        _ marginInfo: WebCore.RenderBlockFlow.MarginInfo,
        _ contentBoxLogicalHeight: WebCore.LayoutUnit
    ) -> WebCore.RenderBlockFlow.LayoutUnitAndMarginInfo {
        var updatedMarginInfo = marginInfo
        let result = handleAfterSideOfBlockSwift(&updatedMarginInfo, contentBoxLogicalHeight)
        return WebCore.RenderBlockFlow.LayoutUnitAndMarginInfo(value: result, marginInfo: updatedMarginInfo)
    }

    @cxx
    @implementation
    internal func setMaxMarginBeforeValues(_ pos: WebCore.LayoutUnit, _ neg: WebCore.LayoutUnit) {
        setMaxMarginBeforeValuesSwift(pos, neg)
    }

    @cxx
    @implementation
    internal func setMaxMarginAfterValues(_ pos: WebCore.LayoutUnit, _ neg: WebCore.LayoutUnit) {
        setMaxMarginAfterValuesSwift(pos, neg)
    }
}

// MARK: - Pagination and Fragmentation

private func inNormalFlow(_ child: WebCore.RenderBox) -> Bool {
    let viewObject = child.viewForSwift()
    var curr = child.containingBlock()
    while let current = curr, !WebCore.RenderBlockFlow.isSameObject(current, viewObject) {
        if current.isRenderFragmentedFlow() {
            return true
        }
        if (current as WebCore.RenderObject).isFloatingOrOutOfFlowPositioned() {
            return false
        }
        curr = current.containingBlock()
    }
    return true
}

// Update our bottom collapsed margin info.
private func usedPageValue(_ renderer: WebCore.RenderElement) -> WTF.AtomString {
    var ancestor: WebCore.RenderElement? = renderer
    while let current = ancestor {
        if let name = current.stylePageNameValue().value {
            return name
        }
        ancestor = (current as WebCore.RenderObject).parent()
    }
    return WebCore.RenderBlockFlow.emptyAtomStringForSwift()
}

private func firstOrLastInFlowChild(_ box: WebCore.RenderBox, _ edge: PageValueEdge) -> WebCore.RenderBox? {
    guard let blockFlow = box.asRenderBlockFlow(), !blockFlow.childrenInline() else {
        return nil
    }
    // https://drafts.csswg.org/css-page-3/#using-named-pages
    if let multiColumnFlow = blockFlow.multiColumnFlow() {
        return multiColumnFlow
    }
    let child = edge == .start ? blockFlow.firstInFlowChildBox() : blockFlow.lastInFlowChildBox()
    if let child, let spanner = WebCore.RenderBlockFlow.spannerOfMultiColumnPlaceholder(child) {
        return spanner
    }
    return child
}

private func startOrEndPageName(_ box: WebCore.RenderBox, _ edge: PageValueEdge) -> WTF.AtomString {
    var name = WTF.AtomString()
    var descendant: WebCore.RenderBox? = box
    while let current = descendant {
        if let value = current.stylePageNameValue().value {
            name = value
        }
        descendant = firstOrLastInFlowChild(current, edge)
    }
    return name
}

private func pageValuesForceBreakBefore(_ parent: WebCore.RenderBlockFlow, _ child: WebCore.RenderBox) -> Bool {
    // A multicol container's content is in its flow. Column sets and spanners are siblings of the flow.
    if !parent.layoutContextHasRenderersWithNamedPage() || parent.multiColumnFlow() != nil || parent.childrenInline() {
        return false
    }
    guard let previous = child.previousInFlowSiblingBox() else {
        return false
    }
    let endName = startOrEndPageName(previous, .end)
    let startName = startOrEndPageName(child, .start)
    if endName == startName {
        return false
    }
    let parentUsedValue = usedPageValue(parent)
    let resolvedEnd = endName.isNull() ? parentUsedValue : endName
    let resolvedStart = startName.isNull() ? parentUsedValue : startName
    return resolvedEnd != resolvedStart
}

private func calculateMinimumPageHeight(
    _ lineBox: WebCore.RenderBlockFlow.LineBoxPaginationInfo,
    _ lineTop: WebCore.LayoutUnit,
    _ lineBottom: WebCore.LayoutUnit
) -> WebCore.LayoutUnit {
    // has already done so. The column balancer needs to know how much it has to stretch
    // the columns to make more content fit. If no breaks are reported (but do occur),
    let effectiveLineTop = lineBox.hasMinimumLineTopOverPreviousLines ? lineBox.minimumLineTopOverPreviousLines : lineTop
    return lineBottom - effectiveLineTop
}

private func needsAppleMailPaginationQuirk(_ renderer: WebCore.RenderBlockFlow) -> Bool {
    renderer.appleMailPaginationQuirkApplies()
}

private func clearShouldBreakAtLineToAvoidWidowIfNeeded(_ blockFlow: WebCore.RenderBlockFlow) {
    if !blockFlow.shouldBreakAtLineToAvoidWidow() {
        return
    }
    blockFlow.clearShouldBreakAtLineToAvoidWidowSwift()
    blockFlow.setDidBreakAtLineToAvoidWidowSwift()
}

extension WebCore.RenderBlockFlow {
    fileprivate func applyBeforeBreakSwift(_ child: WebCore.RenderBox, _ logicalOffset: WebCore.LayoutUnit) -> WebCore.LayoutUnit {
        // A multicol container's content is in its flow. Column sets and spanners are siblings of the flow.
        let fragmentedFlow = enclosingFragmentedFlow()
        let isInsideMulticolFlow = fragmentedFlow != nil
        let checkColumnBreaks =
            (fragmentedFlow?.shouldCheckColumnBreaks() ?? false)
            && (!shouldApplyLayoutContainment() || (child as WebCore.RenderObject).previousSibling() != nil)
        let checkPageBreaks = !checkColumnBreaks && hasNonZeroLayoutStatePageLogicalHeight()
        let checkBeforeAlways =
            (checkColumnBreaks && child.styleBreakBeforeIsColumn())
            || (checkPageBreaks && (child.styleBreakBeforeAlwaysPageBreak() || pageValuesForceBreakBefore(self, child)))
        if checkBeforeAlways && inNormalFlow(child) && hasNextPageSwift(logicalOffset) {
            if checkColumnBreaks && isInsideMulticolFlow, let fragmentedFlow {
                if let offsetBreakAdjustment =
                    fragmentedFlow.addForcedFragmentBreakForSwift(
                        self,
                        offsetFromLogicalTopOfFirstPageForSwift() + logicalOffset,
                        child,
                        true
                    )
                    .value
                {
                    return logicalOffset + offsetBreakAdjustment
                }
            }
            return nextPageLogicalTopSwift(logicalOffset, WebCore.RenderBlockFlow.IncludePageBoundary)
        }
        return logicalOffset
    }

    fileprivate func applyAfterBreakSwift(
        _ child: WebCore.RenderBox,
        _ logicalOffset: WebCore.LayoutUnit,
        _ marginInfo: inout WebCore.RenderBlockFlow.MarginInfo
    ) -> WebCore.LayoutUnit {
        // FIXME: Add page break checking here when we support printing.
        let fragmentedFlow = enclosingFragmentedFlow()
        let isInsideMulticolFlow = fragmentedFlow != nil
        let checkColumnBreaks = fragmentedFlow?.shouldCheckColumnBreaks() ?? false
        let checkPageBreaks = !checkColumnBreaks && hasNonZeroLayoutStatePageLogicalHeight()
        let checkAfterAlways =
            (checkColumnBreaks && child.styleBreakAfterIsColumn())
            || (checkPageBreaks && child.styleBreakAfterAlwaysPageBreak())
        if checkAfterAlways && inNormalFlow(child) && hasNextPageSwift(logicalOffset) {
            // FIXME: Add page break checking here when we support printing.
            marginInfo.clearMargin()

            if checkColumnBreaks && isInsideMulticolFlow, let fragmentedFlow {
                if let offsetBreakAdjustment =
                    fragmentedFlow.addForcedFragmentBreakForSwift(
                        self,
                        offsetFromLogicalTopOfFirstPageForSwift() + logicalOffset,
                        child,
                        false
                    )
                    .value
                {
                    return logicalOffset + offsetBreakAdjustment
                }
            }
            return nextPageLogicalTopSwift(logicalOffset, WebCore.RenderBlockFlow.IncludePageBoundary)
        }
        return logicalOffset
    }

    fileprivate func adjustBlockChildForPaginationSwift(
        _ logicalTopAfterClear: WebCore.LayoutUnit,
        _ estimateWithoutPagination: WebCore.LayoutUnit,
        _ child: WebCore.RenderBox,
        _ atBeforeSideOfBlock: Bool
    ) -> WebCore.LayoutUnit {
        let childRenderBlock = child.asRenderBlock()

        if estimateWithoutPagination != logicalTopAfterClear {
            // FIXME: Add page break checking here when we support printing.
            setLogicalHeight(logicalTopAfterClear)
            setLogicalTopForChildWithDelta(child, logicalTopAfterClear)

            if child.shrinkToAvoidFloats() {
                // So our margin doesn't participate in the next collapsing steps.
                child.setChildNeedsLayoutOnlyThis()
            }

            if let childRenderBlock {
                if !child.avoidsFloats() && childRenderBlock.containsFloats() {
                    childRenderBlock.asRenderBlockFlow()?.markAllDescendantsWithFloatsForLayoutSwift(nil, true)
                }
                child.markForPaginationRelayoutIfNeeded()
            }

            child.layoutIfNeeded()
        }

        let oldTop = logicalTopAfterClear
        var result = applyBeforeBreakSwift(child, logicalTopAfterClear)

        if child.shouldApplySizeContainment() {
            adjustSizeContainmentChildForPaginationSwift(child, result)
        }

        let logicalTopBeforeUnsplittableAdjustment = result
        let logicalTopAfterUnsplittableAdjustment = adjustForUnsplittableChildSwift(
            child,
            result,
            WebCore.LayoutUnit(),
            WebCore.LayoutUnit()
        )

        var paginationStrut = WebCore.LayoutUnit()
        let unsplittableAdjustmentDelta = logicalTopAfterUnsplittableAdjustment - logicalTopBeforeUnsplittableAdjustment
        let childLogicalHeight = child.logicalHeight()
        if !isZeroLayoutUnit(unsplittableAdjustmentDelta) {
            setPageBreakSwift(result, childLogicalHeight - unsplittableAdjustmentDelta)
            paginationStrut = unsplittableAdjustmentDelta
        } else if let childRenderBlock, !isZeroLayoutUnit(childRenderBlock.paginationStrut()) {
            paginationStrut = childRenderBlock.paginationStrut()
        }

        if !isZeroLayoutUnit(paginationStrut) {
            // Our guess was wrong. Make the child lay itself out again.
            if atBeforeSideOfBlock && oldTop == result && !(self as WebCore.RenderObject).isOutOfFlowPositioned() && !isRenderTableCell() {
                setPaginationStrut(result + paginationStrut)
                childRenderBlock?.setPaginationStrut(WebCore.LayoutUnit())
            } else {
                result = result + paginationStrut
            }
        }

        if isZeroLayoutUnit(unsplittableAdjustmentDelta) {
            let pageLogicalHeight = pageLogicalHeightForOffsetSwift(result)
            if !isZeroLayoutUnit(pageLogicalHeight) {
                let remainingLogicalHeight = pageRemainingLogicalHeightForOffsetSwift(result, WebCore.RenderBlockFlow.ExcludePageBoundary)
                let spaceShortage = child.logicalHeight() - remainingLogicalHeight
                if spaceShortage > WebCore.LayoutUnit() {
                    // For replaced elements and scrolled elements, we want to shift them to the next page if they don't fit on the current one.
                    let spaceShortageInLastColumn = WebCore.RenderBlockFlow.intModForSwift(spaceShortage, pageLogicalHeight)
                    setPageBreakSwift(result, !isZeroLayoutUnit(spaceShortageInLastColumn) ? spaceShortageInLastColumn : spaceShortage)
                } else if remainingLogicalHeight == pageLogicalHeight
                    && !isZeroLayoutUnit(offsetFromLogicalTopOfFirstPageForSwift() + child.logicalTop())
                {
                    // We are willing to propagate out to our parent block as long as we were at the top of the block prior
                    // to collapsing our margins, and as long as we didn't clear or move as a result of other pagination.
                    setPageBreakSwift(result, childLogicalHeight)
                }
            }
        }

        // FIXME: Should really check if we're exceeding the page height before propagating the strut, but we don't
        // have all the information to do so (the strut only has the remaining amount to push). Gecko gets this wrong too
        // and pushes to the next page anyway, so not too concerned about it.
        setLogicalHeight(logicalHeight() + (result - oldTop))
        return result
    }

    fileprivate func computeLineAdjustmentForPaginationSwift(
        _ lineBox: WebCore.RenderBlockFlow.LineBoxPaginationInfo,
        _ delta: WebCore.LayoutUnit,
        _ initialFloatMinimumBottom: WebCore.LayoutUnit
    ) -> WebCore.RenderBlockFlow.LinePaginationAdjustment {
        // FIXME: Paginating using line overflow isn't all fine. See FIXME in
        // adjustLinePositionForPagination() for more details.
        if lineBox.isBlockInInline {
            clearShouldBreakAtLineToAvoidWidowIfNeeded(self)
            return WebCore.RenderBlockFlow.LinePaginationAdjustment()
        }

        let logicalOverflowTop = WebCore.LayoutUnit(Double(lineBox.inkOverflowLogicalTop))
        let logicalOverflowBottom = WebCore.LayoutUnit(Double(lineBox.inkOverflowLogicalBottom))
        let logicalOverflowHeight = logicalOverflowBottom - logicalOverflowTop
        let logicalTop = WebCore.LayoutUnit(Double(lineBox.logicalTop))
        var logicalOffset = minLayoutUnit(logicalTop, logicalOverflowTop)

        var floatMinimumBottom = initialFloatMinimumBottom
        if !isZeroLayoutUnit(floatMinimumBottom) {
            // In blocks-in-inline case the nested block has been adjusted already by the block layout code.
            let floatHeight = floatMinimumBottom - logicalTop
            if floatHeight > pageLogicalHeightForOffsetSwift(floatMinimumBottom) {
                floatMinimumBottom = WebCore.LayoutUnit()
            }
        }

        var logicalBottom = maxLayoutUnit(
            maxLayoutUnit(WebCore.LayoutUnit(Double(lineBox.logicalBottom)), logicalOverflowBottom),
            floatMinimumBottom
        )
        var lineHeight = logicalBottom - logicalOffset

        updateMinimumPageHeightSwift(logicalOffset, calculateMinimumPageHeight(lineBox, logicalOffset, logicalBottom))
        logicalOffset = logicalOffset + delta

        var pageLogicalHeight = pageLogicalHeightForOffsetSwift(logicalOffset)
        if isZeroLayoutUnit(pageLogicalHeight) || !hasNextPageSwift(logicalOffset) {
            clearShouldBreakAtLineToAvoidWidowIfNeeded(self)
            return WebCore.RenderBlockFlow.LinePaginationAdjustment()
        }

        let fragmentedFlow = enclosingFragmentedFlow()
        let hasUniformPageLogicalHeight = fragmentedFlow?.fragmentsHaveUniformLogicalHeight() ?? true

        if hasUniformPageLogicalHeight && logicalOverflowHeight > pageLogicalHeight {
            // Don't push a float to the next page if it is taller than the page.
            logicalOffset = lineBox.leafBoxTop
            logicalBottom = lineBox.leafBoxBottom
            lineHeight = logicalBottom - logicalOffset
            if logicalOffset == WebCore.LayoutUnit.max() || lineHeight > pageLogicalHeight {
                // Don't push a float to the next page if it is taller than the page.
                clearShouldBreakAtLineToAvoidWidowIfNeeded(self)
                return WebCore.RenderBlockFlow.LinePaginationAdjustment()
            }
            pageLogicalHeight = pageLogicalHeightForOffsetSwift(logicalOffset)
        }

        var remainingLogicalHeight = pageRemainingLogicalHeightForOffsetSwift(logicalOffset, WebCore.RenderBlockFlow.ExcludePageBoundary)

        let lineNumber = lineBox.lineIndex + 1
        if remainingLogicalHeight < lineHeight || (shouldBreakAtLineToAvoidWidow() && lineBreakToAvoidWidow() == lineNumber) {
            if lineBreakToAvoidWidow() == lineNumber {
                clearShouldBreakAtLineToAvoidWidowIfNeeded(self)
            }
            if !hasUniformPageLogicalHeight
                && !pushToNextPageWithMinimumLogicalHeightSwift(&remainingLogicalHeight, logicalOffset, lineHeight)
            {
                return WebCore.RenderBlockFlow.LinePaginationAdjustment()
            }
            if lineHeight > pageLogicalHeight {
                // this will be a real-world issue. For now we don't try to deal with this problem.
                remainingLogicalHeight =
                    remainingLogicalHeight
                    - minLayoutUnit(lineHeight - pageLogicalHeight, maxLayoutUnit(WebCore.LayoutUnit(), logicalOverflowTop - logicalTop))
            }
            let totalLogicalHeight = lineHeight + maxLayoutUnit(WebCore.LayoutUnit(), logicalOffset)
            let pageLogicalHeightAtNewOffset =
                hasUniformPageLogicalHeight
                ? pageLogicalHeight
                : pageLogicalHeightForOffsetSwift(logicalOffset + remainingLogicalHeight)

            setPageBreakSwift(logicalOffset, lineHeight - remainingLogicalHeight)

            let avoidFirstLinePageBreak =
                lineBox.isFirst && totalLogicalHeight < pageLogicalHeightAtNewOffset && isZeroLayoutUnit(floatMinimumBottom)
            let orphansValue = styleOrphansValueIfSpecified()
            let affectedByOrphans = orphansValue > 0 && orphansValue >= UInt32(max(Int32(0), lineNumber))

            if (avoidFirstLinePageBreak || affectedByOrphans) && !(self as WebCore.RenderObject).isOutOfFlowPositioned()
                && !isRenderTableCell()
            {
                if needsAppleMailPaginationQuirk(self) {
                    return WebCore.RenderBlockFlow.LinePaginationAdjustment()
                }
                let firstLineBoxOverflowTop = WebCore.LayoutUnit(Double(firstLineBoxInkOverflowLogicalTop()))
                let firstLineUpperOverhang = maxLayoutUnit(negateLayoutUnit(firstLineBoxOverflowTop), WebCore.LayoutUnit())
                setPaginationStrut(remainingLogicalHeight + logicalOffset + firstLineUpperOverhang)
                return WebCore.RenderBlockFlow.LinePaginationAdjustment()
            }

            return WebCore.RenderBlockFlow.LinePaginationAdjustment(strut: remainingLogicalHeight, isFirstAfterPageBreak: true)
        }

        if remainingLogicalHeight == pageLogicalHeight {
            let isFirstLine = lineBox.isFirst
            if !isFirstLine || !isZeroLayoutUnit(offsetFromLogicalTopOfFirstPageForSwift()) {
                setPageBreakSwift(logicalOffset, lineHeight)
            }
            return WebCore.RenderBlockFlow.LinePaginationAdjustment(strut: WebCore.LayoutUnit(), isFirstAfterPageBreak: !isFirstLine)
        }

        return WebCore.RenderBlockFlow.LinePaginationAdjustment()
    }

    fileprivate func setBreakAtLineToAvoidWidowSwift(_ lineToBreak: Int32) {
        assert(lineToBreak >= 0)
        assert(!didBreakAtLineToAvoidWidow())
        setRareLineBreakToAvoidWidow(lineToBreak)
    }

    fileprivate func setDidBreakAtLineToAvoidWidowSwift() {
        assert(!shouldBreakAtLineToAvoidWidow())
        if !hasRareBlockFlowData() {
            return
        }
        setRareDidBreakAtLineToAvoidWidow(true)
    }

    fileprivate func clearDidBreakAtLineToAvoidWidowSwift() {
        if !hasRareBlockFlowData() {
            return
        }
        setRareDidBreakAtLineToAvoidWidow(false)
    }

    fileprivate func clearShouldBreakAtLineToAvoidWidowSwift() {
        assert(shouldBreakAtLineToAvoidWidow())
        if !hasRareBlockFlowData() {
            return
        }
        setRareLineBreakToAvoidWidow(-1)
    }

    fileprivate func hasNextPageSwift(_ logicalOffset: WebCore.LayoutUnit) -> Bool {
        assert(layoutStateIsPaginated())

        guard let fragmentedFlow = enclosingFragmentedFlow() else {
            return true
        }

        let pageOffset = offsetFromLogicalTopOfFirstPageForSwift() + logicalOffset
        guard let fragment = fragmentedFlow.fragmentAtBlockOffsetForSwift(self, pageOffset, true) else {
            return false
        }

        if fragment.isLastFragment() {
            return true
        }

        return fragmentedFlow.hasNextFragmentAfter(self, fragment)
    }

    fileprivate func adjustForUnsplittableChildSwift(
        _ child: WebCore.RenderBox,
        _ logicalOffset: WebCore.LayoutUnit,
        _ childBeforeMargin: WebCore.LayoutUnit,
        _ childAfterMargin: WebCore.LayoutUnit
    ) -> WebCore.LayoutUnit {
        // Increase our logical height to ensure that lines all get pushed along with the letter.
        let isUnsplittable = childBoxIsUnsplittableForFragmentationForSwift(child)
        if !isUnsplittable {
            guard WebCore.RenderBlockFlow.isNonImplFlexibleBox(child) else {
                return logicalOffset
            }
        }

        let fragmentedFlow = enclosingFragmentedFlow()
        let childLogicalHeight = logicalHeightForChild(child) + childBeforeMargin + childAfterMargin
        let pageLogicalHeight = pageLogicalHeightForOffsetSwift(logicalOffset)
        let hasUniformPageLogicalHeight = fragmentedFlow?.fragmentsHaveUniformLogicalHeight() ?? true
        if isUnsplittable {
            updateMinimumPageHeightSwift(logicalOffset, childLogicalHeight)
        }
        if isZeroLayoutUnit(pageLogicalHeight) || (hasUniformPageLogicalHeight && childLogicalHeight > pageLogicalHeight)
            || !hasNextPageSwift(logicalOffset)
        {
            return logicalOffset
        }

        var remainingLogicalHeight = pageRemainingLogicalHeightForOffsetSwift(logicalOffset, WebCore.RenderBlockFlow.ExcludePageBoundary)
        if remainingLogicalHeight < childLogicalHeight {
            if !hasUniformPageLogicalHeight
                && !pushToNextPageWithMinimumLogicalHeightSwift(&remainingLogicalHeight, logicalOffset, childLogicalHeight)
            {
                return logicalOffset
            }
            let result = logicalOffset + remainingLogicalHeight
            let isInitialLetter = child.isFloating() && child.isInitialLetterBox()
            if isInitialLetter {
                // While in layout and the columnsets are not balanced yet, we keep finding the same (infinite tall) column over and over again.
                setLogicalHeight(logicalOffset + remainingLogicalHeight)
            }
            return result
        }

        return logicalOffset
    }

    fileprivate func pushToNextPageWithMinimumLogicalHeightSwift(
        _ adjustment: inout WebCore.LayoutUnit,
        _ logicalOffset: WebCore.LayoutUnit,
        _ minimumLogicalHeight: WebCore.LayoutUnit
    ) -> Bool {
        var checkFragment = false
        let fragmentedFlow = enclosingFragmentedFlow()
        var currentFragmentContainer: WebCore.RenderFragmentContainer?
        var pageLogicalHeight = pageLogicalHeightForOffsetSwift(logicalOffset + adjustment)
        while !isZeroLayoutUnit(pageLogicalHeight) {
            if minimumLogicalHeight <= pageLogicalHeight {
                return true
            }
            let adjustedOffset = logicalOffset + adjustment
            if !hasNextPageSwift(adjustedOffset) {
                return false
            }
            if let fragmentedFlow {
                // The logicalOffset is in our coordinate space.  We can add in our pushed offset.
                let nextFragmentContainer = fragmentedFlow.fragmentAtBlockOffsetForSwift(self, adjustedOffset, true)
                assert(nextFragmentContainer != nil)
                if let next = nextFragmentContainer, let current = currentFragmentContainer,
                    WebCore.RenderBlockFlow.isSameObject(next, current)
                {
                    return false
                }
                currentFragmentContainer = nextFragmentContainer
            }
            adjustment = adjustment + pageLogicalHeight
            checkFragment = true
            pageLogicalHeight = pageLogicalHeightForOffsetSwift(logicalOffset + adjustment)
        }
        return !checkFragment
    }

    fileprivate func setPageBreakSwift(_ offset: WebCore.LayoutUnit, _ spaceShortage: WebCore.LayoutUnit) {
        if let fragmentedFlow = enclosingFragmentedFlow() {
            fragmentedFlow.setPageBreakForSwift(self, offsetFromLogicalTopOfFirstPageForSwift() + offset, spaceShortage)
        }
    }

    fileprivate func updateMinimumPageHeightSwift(_ offset: WebCore.LayoutUnit, _ minHeight: WebCore.LayoutUnit) {
        if let fragmentedFlow = enclosingFragmentedFlow() {
            fragmentedFlow.updateMinimumPageHeightForSwift(self, offsetFromLogicalTopOfFirstPageForSwift() + offset, minHeight)
        }
    }

    fileprivate func nextPageLogicalTopSwift(
        _ logicalOffset: WebCore.LayoutUnit,
        _ pageBoundaryRule: WebCore.RenderBlockFlow.PageBoundaryRule
    ) -> WebCore.LayoutUnit {
        let pageLogicalHeight = pageLogicalHeightForOffsetSwift(logicalOffset)
        if isZeroLayoutUnit(pageLogicalHeight) {
            return logicalOffset
        }

        let remainingLogicalHeight = pageRemainingLogicalHeightForOffsetSwift(logicalOffset, WebCore.RenderBlockFlow.IncludePageBoundary)
        if pageBoundaryRule == WebCore.RenderBlockFlow.ExcludePageBoundary {
            return logicalOffset + (!isZeroLayoutUnit(remainingLogicalHeight) ? remainingLogicalHeight : pageLogicalHeight)
        }
        return logicalOffset + remainingLogicalHeight
    }

    fileprivate func pageLogicalTopForOffsetSwift(_ offset: WebCore.LayoutUnit) -> WebCore.LayoutUnit {
        // Now check for a flow thread.
        let pageLogicalHeight = layoutStatePageLogicalHeight()
        if isZeroLayoutUnit(pageLogicalHeight) {
            return WebCore.LayoutUnit()
        }

        let firstPageLogicalTop = isHorizontalWritingMode() ? layoutStatePageOffset().height() : layoutStatePageOffset().width()
        let blockLogicalTop = isHorizontalWritingMode() ? layoutStateLayoutOffset().height() : layoutStateLayoutOffset().width()

        let cumulativeOffset = offset + blockLogicalTop
        if let fragmentedFlow = enclosingFragmentedFlow() {
            return firstPageLogicalTop + fragmentedFlow.pageLogicalTopForOffset(cumulativeOffset - firstPageLogicalTop)
        }

        let remainder = WebCore.roundToInt(cumulativeOffset - firstPageLogicalTop) % WebCore.roundToInt(pageLogicalHeight)
        return cumulativeOffset - WebCore.LayoutUnit(remainder)
    }

    fileprivate func pageLogicalHeightForOffsetSwift(_ offset: WebCore.LayoutUnit) -> WebCore.LayoutUnit {
        // If includeBoundaryPoint is true the line exactly on the top edge of a
        // column will act as being part of the previous column.
        let pageLogicalHeight = layoutStatePageLogicalHeight()
        if isZeroLayoutUnit(pageLogicalHeight) {
            return WebCore.LayoutUnit()
        }

        if let fragmentedFlow = enclosingFragmentedFlow() {
            return fragmentedFlow.pageLogicalHeightForOffset(offset + offsetFromLogicalTopOfFirstPageForSwift())
        }
        return pageLogicalHeight
    }

    fileprivate func pageRemainingLogicalHeightForOffsetSwift(
        _ initialOffset: WebCore.LayoutUnit,
        _ pageBoundaryRule: WebCore.RenderBlockFlow.PageBoundaryRule
    ) -> WebCore.LayoutUnit {
        let offset = initialOffset + offsetFromLogicalTopOfFirstPageForSwift()

        if let fragmentedFlow = enclosingFragmentedFlow() {
            return fragmentedFlow.pageRemainingLogicalHeightForOffset(offset, pageBoundaryRule)
        }

        let pageLogicalHeight = layoutStatePageLogicalHeight()
        var remainingHeight = pageLogicalHeight - WebCore.intMod(offset, pageLogicalHeight)
        if pageBoundaryRule == WebCore.RenderBlockFlow.IncludePageBoundary {
            // If includeBoundaryPoint is true the line exactly on the top edge of a
            // column will act as being part of the previous column.
            remainingHeight = WebCore.intMod(remainingHeight, pageLogicalHeight)
        }
        return remainingHeight
    }

    fileprivate func logicalHeightForChildForFragmentationSwift(_ child: WebCore.RenderBox) -> WebCore.LayoutUnit {
        logicalHeightForChild(child)
    }

    fileprivate func adjustSizeContainmentChildForPaginationSwift(_ child: WebCore.RenderBox, _ offset: WebCore.LayoutUnit) {
        if !child.shouldApplySizeContainment() {
            return
        }

        let overflowRect = child.layoutOverflowRect()
        let childOverflowHeight = child.isHorizontalWritingMode() ? overflowRect.maxY() : overflowRect.maxX()
        let childLogicalHeight = maxLayoutUnit(child.logicalHeight(), childOverflowHeight)

        let remainingLogicalHeight = pageRemainingLogicalHeightForOffsetSwift(offset, WebCore.RenderBlockFlow.ExcludePageBoundary)
        let spaceShortage = childLogicalHeight - remainingLogicalHeight
        if spaceShortage <= WebCore.LayoutUnit() {
            return
        }

        if let fragmentedFlow = enclosingFragmentedFlow() {
            fragmentedFlow.updateSpaceShortageForSizeContainmentForSwift(
                self,
                offsetFromLogicalTopOfFirstPageForSwift() + offset,
                spaceShortage
            )
        }
    }

    fileprivate func needsLayoutAfterFragmentRangeChangeSwift() -> Bool {
        // Only check the gaps between the root line boxes. We deliberately ignore overflow because
        // experience has shown that hit tests on an exploded text node can fail when within the
        // overflow fragment.
        if !containsFloatsSwift() || createsNewFormattingContext() {
            return false
        }
        return true
    }
}

// MARK: - @cxx @implementation Entry Points (Pagination & Fragmentation)

extension WebCore.RenderBlockFlow {
    @cxx
    @implementation
    internal func applyBeforeBreak(_ child: WebCore.RenderBox, _ logicalOffset: WebCore.LayoutUnit) -> WebCore.LayoutUnit {
        applyBeforeBreakSwift(child, logicalOffset)
    }

    @cxx
    @implementation
    internal func applyAfterBreakBody(
        _ child: WebCore.RenderBox,
        _ logicalOffset: WebCore.LayoutUnit,
        _ marginInfo: WebCore.RenderBlockFlow.MarginInfo
    ) -> WebCore.RenderBlockFlow.LayoutUnitAndMarginInfo {
        var updatedMarginInfo = marginInfo
        let result = applyAfterBreakSwift(child, logicalOffset, &updatedMarginInfo)
        return WebCore.RenderBlockFlow.LayoutUnitAndMarginInfo(value: result, marginInfo: updatedMarginInfo)
    }

    @cxx
    @implementation
    internal func adjustBlockChildForPagination(
        _ logicalTopAfterClear: WebCore.LayoutUnit,
        _ estimateWithoutPagination: WebCore.LayoutUnit,
        _ child: WebCore.RenderBox,
        _ atBeforeSideOfBlock: Bool
    ) -> WebCore.LayoutUnit {
        adjustBlockChildForPaginationSwift(logicalTopAfterClear, estimateWithoutPagination, child, atBeforeSideOfBlock)
    }

    @cxx
    @implementation
    internal func computeLineAdjustmentForPaginationBody(
        _ lineBox: WebCore.RenderBlockFlow.LineBoxPaginationInfo,
        _ delta: WebCore.LayoutUnit,
        _ floatMinimumBottom: WebCore.LayoutUnit
    ) -> WebCore.RenderBlockFlow.LinePaginationAdjustment {
        computeLineAdjustmentForPaginationSwift(lineBox, delta, floatMinimumBottom)
    }

    @cxx
    @implementation
    internal func setBreakAtLineToAvoidWidow(_ lineToBreak: Int32) {
        setBreakAtLineToAvoidWidowSwift(lineToBreak)
    }

    @cxx
    @implementation
    internal func setDidBreakAtLineToAvoidWidow() {
        setDidBreakAtLineToAvoidWidowSwift()
    }

    @cxx
    @implementation
    internal func clearDidBreakAtLineToAvoidWidow() {
        clearDidBreakAtLineToAvoidWidowSwift()
    }

    @cxx
    @implementation
    internal func clearShouldBreakAtLineToAvoidWidow() {
        clearShouldBreakAtLineToAvoidWidowSwift()
    }

    @cxx
    @implementation
    internal func hasNextPage(_ logicalOffset: WebCore.LayoutUnit) -> Bool {
        hasNextPageSwift(logicalOffset)
    }

    @cxx
    @implementation
    internal func adjustForUnsplittableChild(
        _ child: WebCore.RenderBox,
        _ logicalOffset: WebCore.LayoutUnit,
        _ childBeforeMargin: WebCore.LayoutUnit,
        _ childAfterMargin: WebCore.LayoutUnit
    ) -> WebCore.LayoutUnit {
        adjustForUnsplittableChildSwift(child, logicalOffset, childBeforeMargin, childAfterMargin)
    }

    @cxx
    @implementation
    internal func pushToNextPageWithMinimumLogicalHeightBody(
        _ adjustment: WebCore.LayoutUnit,
        _ logicalOffset: WebCore.LayoutUnit,
        _ minimumLogicalHeight: WebCore.LayoutUnit
    ) -> WebCore.RenderBlockFlow.PushToNextPageResult {
        var updatedAdjustment = adjustment
        let ok = pushToNextPageWithMinimumLogicalHeightSwift(&updatedAdjustment, logicalOffset, minimumLogicalHeight)
        return WebCore.RenderBlockFlow.PushToNextPageResult(didPush: ok, adjustment: updatedAdjustment)
    }

    @cxx
    @implementation
    internal func setPageBreak(_ offset: WebCore.LayoutUnit, _ spaceShortage: WebCore.LayoutUnit) {
        setPageBreakSwift(offset, spaceShortage)
    }

    @cxx
    @implementation
    internal func updateMinimumPageHeight(_ offset: WebCore.LayoutUnit, _ minHeight: WebCore.LayoutUnit) {
        updateMinimumPageHeightSwift(offset, minHeight)
    }

    @cxx
    @implementation
    internal func nextPageLogicalTop(
        _ logicalOffset: WebCore.LayoutUnit,
        _ pageBoundaryRule: WebCore.RenderBlockFlow.PageBoundaryRule
    ) -> WebCore.LayoutUnit {
        nextPageLogicalTopSwift(logicalOffset, pageBoundaryRule)
    }

    @cxx
    @implementation
    internal func pageLogicalTopForOffset(_ offset: WebCore.LayoutUnit) -> WebCore.LayoutUnit {
        pageLogicalTopForOffsetSwift(offset)
    }

    @cxx
    @implementation
    internal func pageLogicalHeightForOffset(_ offset: WebCore.LayoutUnit) -> WebCore.LayoutUnit {
        pageLogicalHeightForOffsetSwift(offset)
    }

    @cxx
    @implementation
    internal func pageRemainingLogicalHeightForOffset(
        _ offset: WebCore.LayoutUnit,
        _ pageBoundaryRule: WebCore.RenderBlockFlow.PageBoundaryRule
    ) -> WebCore.LayoutUnit {
        pageRemainingLogicalHeightForOffsetSwift(offset, pageBoundaryRule)
    }

    @cxx
    @implementation
    internal func logicalHeightForChildForFragmentation(_ child: borrowing WebCore.RenderBox) -> WebCore.LayoutUnit {
        logicalHeightForChildForFragmentationSwift(child)
    }

    @cxx
    @implementation
    internal func adjustSizeContainmentChildForPagination(_ child: WebCore.RenderBox, _ offset: WebCore.LayoutUnit) {
        adjustSizeContainmentChildForPaginationSwift(child, offset)
    }

    @cxx
    @implementation
    internal override func needsLayoutAfterFragmentRangeChange() -> Bool {
        needsLayoutAfterFragmentRangeChangeSwift()
    }
}

// MARK: - Floating Objects, Style Updates, and Float Overflow/Clipping

extension WebCore.RenderBlockFlow {
    @inline(always)
    fileprivate func logicalTopForFloatView(_ floatingObject: WebCore.FloatingObjectView) -> WebCore.LayoutUnit {
        let rect = floatingObject.frameRect()
        return isHorizontalWritingMode() ? rect.y() : rect.x()
    }

    @inline(always)
    fileprivate func logicalBottomForFloatView(_ floatingObject: WebCore.FloatingObjectView) -> WebCore.LayoutUnit {
        let rect = floatingObject.frameRect()
        return isHorizontalWritingMode() ? rect.maxY() : rect.maxX()
    }

    @inline(always)
    fileprivate func logicalWidthForFloatView(_ floatingObject: WebCore.FloatingObjectView) -> WebCore.LayoutUnit {
        let rect = floatingObject.frameRect()
        return isHorizontalWritingMode() ? rect.width() : rect.height()
    }

    fileprivate func containsFloatsSwift() -> Bool {
        floatingObjectCount() > 0
    }

    fileprivate func containsFloatSwift(_ renderer: WebCore.RenderBox) -> Bool {
        hasFloatingObjectForRenderer(renderer)
    }

    fileprivate func subtreeContainsFloatSwift(_ renderer: WebCore.RenderBox) -> Bool {
        if containsFloatSwift(renderer) {
            return true
        }
        var descendant = nextObjectInPreOrder(self, stayingWithin: self)
        while let current = descendant {
            if let blockFlow = current.asRenderBlockFlow(), blockFlow.containsFloatSwift(renderer) {
                return true
            }
            descendant = nextObjectInPreOrder(current, stayingWithin: self)
        }
        return false
    }

    fileprivate func subtreeContainsFloatsSwift() -> Bool {
        if containsFloatsSwift() {
            return true
        }
        var descendant = nextObjectInPreOrder(self, stayingWithin: self)
        while let current = descendant {
            if let blockFlow = current.asRenderBlockFlow(), blockFlow.containsFloatsSwift() {
                return true
            }
            descendant = nextObjectInPreOrder(current, stayingWithin: self)
        }
        return false
    }

    fileprivate func hasOverhangingFloatsSwift() -> Bool {
        (self as WebCore.RenderObject).parent() != nil && containsFloatsSwift()
            && lowestFloatLogicalBottomSwift(WebCore.FloatingObjectType(rawValue: 3)) > logicalHeight()
    }

    fileprivate func styleDidChangeAfterBaseSwift(_ isLayoutDiff: Bool, _ columnsNeedLayout: Bool) {
        // After our style changed, if we lose our ability to propagate floats into next sibling
        // blocks, then we need to find the top most parent containing that overhanging float and
        // then mark its descendants with floats for layout and clear all floats from its next
        // sibling blocks that exist in our floating objects list. See bug 56299 and 62875.
        let canPropagateFloatIntoSibling = !(self as WebCore.RenderObject).isFloatingOrOutOfFlowPositioned() && !avoidsFloats()
        if isLayoutDiff && WebCore.RenderBlockFlow.previousCanPropagateFloatIntoSibling() && !canPropagateFloatIntoSibling
            && hasOverhangingFloatsSwift()
        {
            var parentBlock: WebCore.RenderBlockFlow = self
            var ancestor = (self as WebCore.RenderObject).parent()
            while let current = ancestor {
                if let ancestorBlockFlow = current.asRenderBlockFlow() {
                    if ancestorBlockFlow.isRenderView() {
                        break
                    }
                    if ancestorBlockFlow.hasOverhangingFloatsSwift() {
                        let count = floatingObjectCount()
                        for index in 0..<count {
                            let floatingObject = floatingObjectViewAt(index)
                            if let renderer = floatingObject.renderer(), ancestorBlockFlow.hasOverhangingFloatSwift(renderer) {
                                parentBlock = ancestorBlockFlow
                                break
                            }
                        }
                    }
                }
                ancestor = (current as WebCore.RenderObject).parent()
            }

            parentBlock.markAllDescendantsWithFloatsForLayoutSwift(nil, true)
            parentBlock.markSiblingsWithFloatsForLayoutSwift(nil)
        }

        if isLayoutDiff && selfNeedsLayout() && childrenInline() {
            var walker = InlineSubtreeWalker(self)
            while !walker.atEnd {
                walker.current?.invalidateContentLogicalWidths()
                walker.advance()
            }
        }

        if multiColumnFlow() != nil {
            updateStylesForColumnChildrenSwift(columnsNeedLayout)
        }
    }

    fileprivate func updateStylesForColumnChildrenSwift(_ columnsNeedLayout: Bool) {
        var child = firstChildBox()
        while let current = child, current.isRenderFragmentedFlow() || current.isRenderMultiColumnSet() {
            applyAnonymousBlockFlowStyleToColumnChild(current)
            if columnsNeedLayout {
                current.setNeedsLayoutAndInvalidateContentLogicalWidths()
            }
            child = current.nextSiblingBox()
        }
    }

    fileprivate func styleWillChangeBeforeBaseSwift(_ isLayoutDiff: Bool, _ positionChangedToOutOfFlow: Bool) {
        let canPropagate = hasInitializedStyle() && !(self as WebCore.RenderObject).isFloatingOrOutOfFlowPositioned() && !avoidsFloats()
        WebCore.RenderBlockFlow.setPreviousCanPropagateFloatIntoSibling(canPropagate)

        if hasInitializedStyle() && (self as WebCore.RenderObject).parent() != nil && isLayoutDiff && positionChangedToOutOfFlow {
            if containsFloatsSwift() && !isFloating() && !(self as WebCore.RenderObject).isOutOfFlowPositioned() {
                markAllDescendantsWithFloatsForLayoutSwift(nil, true)
            }
        }
    }

    fileprivate func addFloatsToNewParentSwift(_ toBlockFlow: WebCore.RenderBlockFlow) {
        // When a portion of the render tree is being detached, anonymous blocks
        // will be combined as their children are deleted. In this process, the
        // anonymous block later in the tree is merged into the one preceeding it.
        // It can happen that the later block (this) contains floats that the
        // previous block (toBlockFlow) did not contain, and thus are not in the
        // floating objects list for toBlockFlow. This can result in toBlockFlow
        // containing floats that are not in its floating objects list, but are in
        // the floating objects lists of siblings and parents. This can cause
        // problems when the float itself is deleted, since the deletion code
        // assumes that if a float is not in its containing block's floating
        // objects list, it isn't in any floating objects list. In order to
        // preserve this condition (removing it has serious performance
        // implications), we need to copy the floating objects from the old block
        // (this) to the new block (toBlockFlow). The float's metrics will likely
        // all be wrong, but since toBlockFlow is already marked for layout, this
        // will get fixed before anything gets displayed.
        // See bug https://bugs.webkit.org/show_bug.cgi?id=115566
        if !hasFloatingObjects() {
            return
        }
        if isSkippedContentForLayout(toBlockFlow) {
            return
        }
        if !toBlockFlow.hasFloatingObjects() {
            toBlockFlow.ensureFloatingObjects()
        }

        let count = floatingObjectCount()
        for index in 0..<count {
            let floatingObject = floatingObjectViewAt(index)
            guard let renderer = floatingObject.renderer() else {
                continue
            }
            if toBlockFlow.containsFloatSwift(renderer) {
                continue
            }
            cloneFloatingObjectToNewParentAt(index, toBlockFlow)
        }
    }

    fileprivate func computeInFlowOverflowSwift(
        _ contentArea: WebCore.LayoutRect,
        _ recomputeFloats: Bool,
        _ marginsExtendX: Bool,
        _ marginsExtendY: Bool
    ) {
        computeInFlowOverflowBase(contentArea, recomputeFloats, marginsExtendX, marginsExtendY)

        if !hasFloatingObjects() {
            return
        }
        let shouldIncludeFloats = multiColumnFlow() == nil && (recomputeFloats || createsNewFormattingContext() || hasSelfPaintingLayer())

        // Painting and hit testing reach the floats of this block, overhanging ones included, through its ink overflow.
        // Floats with a layer of their own are included too, since the layer can stop painting itself without this block being laid out again.
        let count = floatingObjectCount()
        for index in 0..<count {
            let floatingObject = floatingObjectViewAt(index)
            guard let floatBox = floatingObject.renderer(), floatingObject.isDescendant() else {
                continue
            }
            if shouldIncludeFloats {
                addOverflowFromFloatBoxAt(index)
            }
            if let containingBlock = floatBox.containingBlock(), WebCore.RenderBlockFlow.isSameObject(containingBlock, self) {
                if !paintContainmentApplies() && !hasPotentiallyScrollableOverflow() {
                    var floatInkOverflowRect = floatBox.visualOverflowRectForPropagationForWritingMode(self)
                    floatInkOverflowRect.move(floatingObject.locationOffsetOfBorderBox())
                    if let fragmentedFlow = enclosingFragmentedFlow() {
                        fragmentedFlow.addFragmentsVisualOverflowForSwift(self, floatInkOverflowRect)
                    }
                    addVisualOverflow(floatInkOverflowRect)
                }
            }
        }
    }

    fileprivate func clipOutFloatingBoxesSwift(
        _ rootBlock: WebCore.RenderBlock,
        _ paintInfo: WebCore.ConstPaintInfoView,
        _ rootBlockPhysicalPosition: WebCore.LayoutPoint,
        _ offsetFromRootBlock: WebCore.LayoutSize
    ) {
        if !hasFloatingObjects() {
            return
        }

        let context = paintInfo.context()
        let count = floatingObjectCount()
        for index in 0..<count {
            let floatingObject = floatingObjectViewAt(index)
            guard let renderer = floatingObject.renderer() else {
                continue
            }
            var floatBox = WebCore.LayoutRect(
                offsetFromRootBlock.width(),
                offsetFromRootBlock.height(),
                renderer.borderBoxWidth(),
                renderer.borderBoxHeight()
            )
            floatBox.move(floatingObject.locationOffsetOfBorderBox())
            floatBox = rootBlock.blockStartRelativeToPhysicalRect(floatBox)
            floatBox.move(rootBlockPhysicalPosition.x(), rootBlockPhysicalPosition.y())
            context.clipOut(WebCore.FloatRect(WebCore.snappedIntRect(floatBox)))
        }
    }

    fileprivate func insertFloatingBoxAndMarkForLayoutSwift(_ floatBox: WebCore.RenderBox) {
        // We are unsplittable if we're a block flow root.
        let isChildRenderBlock = floatBox.isRenderBlock()
        if isChildRenderBlock && !floatBox.needsLayout() && layoutStatePageLogicalHeightChanged() {
            floatBox.setChildNeedsLayoutOnlyThis()
        }

        let needsBlockDirectionLocationSetBeforeLayout = isChildRenderBlock && layoutStateNeedsBlockDirectionLocationSetBeforeLayout()
        if !needsBlockDirectionLocationSetBeforeLayout || isWritingModeRoot() {
            floatBox.layoutIfNeeded()
        } else {
            floatBox.updateLogicalWidth()
            floatBox.computeAndSetBlockDirectionMargins(self)
        }

        let floatWidth = logicalWidthForChild(floatBox) + marginStartForChild(floatBox) + marginEndForChild(floatBox)
        insertFloatingBoxAndSetLogicalWidth(floatBox, floatWidth)
    }

    fileprivate func logicalLeftOffsetForPositioningFloatSwift(
        _ logicalTop: WebCore.LayoutUnit,
        _ fixedOffset: WebCore.LayoutUnit,
        _ heightRemaining: inout WebCore.LayoutUnit?
    ) -> WebCore.LayoutUnit {
        var offset = fixedOffset
        if hasLeftFloatingObjects() {
            let result = floatingObjectsLogicalLeftOffsetForPositioningFloat(fixedOffset, logicalTop, optionalLayoutUnit(heightRemaining))
            offset = result.offset
            if heightRemaining != nil {
                heightRemaining = result.heightRemaining
            }
        }
        return adjustLogicalLeftOffsetForLineForSwift(offset)
    }

    fileprivate func logicalRightOffsetForPositioningFloatSwift(
        _ logicalTop: WebCore.LayoutUnit,
        _ fixedOffset: WebCore.LayoutUnit,
        _ heightRemaining: inout WebCore.LayoutUnit?
    ) -> WebCore.LayoutUnit {
        var offset = fixedOffset
        if hasRightFloatingObjects() {
            let result = floatingObjectsLogicalRightOffsetForPositioningFloat(fixedOffset, logicalTop, optionalLayoutUnit(heightRemaining))
            offset = result.offset
            if heightRemaining != nil {
                heightRemaining = result.heightRemaining
            }
        }
        return adjustLogicalRightOffsetForLineForSwift(offset)
    }

    fileprivate func computeLogicalLocationForFloatAtSwift(_ index: Int, _ logicalTopOffset: inout WebCore.LayoutUnit) {
        let floatingObject = floatingObjectViewAt(index)
        guard let childBox = floatingObject.renderer() else {
            return
        }

        let isInitialLetter = childBox.isInitialLetterBox()
        if isInitialLetter, let lowestLetterBottom = lowestInitialLetterLogicalBottomSwift() {
            let letterClearance = lowestLetterBottom - logicalTopOffset
            if letterClearance > WebCore.LayoutUnit() {
                logicalTopOffset = logicalTopOffset + letterClearance
                setLogicalHeight(logicalHeight() + letterClearance)
            }
        }

        let floatLogicalLeft: WebCore.LayoutUnit
        if styleLineAlignIsNone() {
            let isLeftToRight = (self as WebCore.RenderObject).writingMode().isLogicalLeftInlineStart()
            let borderBoxInlineSize = logicalWidth()
            let contentBoxLogicalLeft = logicalLeftOffsetForContent()
            let contentBoxLogicalWidth = logicalRightOffsetForContent() - contentBoxLogicalLeft
            let contentBoxInlineStart =
                isLeftToRight
                ? contentBoxLogicalLeft
                : borderBoxInlineSize - (contentBoxLogicalLeft + contentBoxLogicalWidth)

            let marginStart = marginStartForChild(childBox)
            let marginEnd = marginEndForChild(childBox)
            let marginBefore = marginBeforeForChild(childBox)
            let borderBoxLogicalWidth = logicalWidthForFloatView(floatingObject) - marginStart - marginEnd

            let borderBoxTopLeft = positionFloatFromFloatingContext(
                childBox,
                contentBoxInlineStart,
                contentBoxLogicalWidth,
                logicalTopOffset,
                borderBoxLogicalWidth,
                logicalHeightForChild(childBox),
                marginStart,
                marginEnd,
                marginBefore,
                marginAfterForChild(childBox)
            )
            logicalTopOffset = borderBoxTopLeft.y() - marginBefore
            let borderBoxLogicalLeft =
                isLeftToRight
                ? borderBoxTopLeft.x()
                : borderBoxInlineSize - (borderBoxTopLeft.x() + borderBoxLogicalWidth)
            floatLogicalLeft = borderBoxLogicalLeft - (isLeftToRight ? marginStart : marginEnd)
        } else {
            var logicalLeftOffset = logicalLeftOffsetForContent()
            var logicalRightOffset = logicalRightOffsetForContent()
            var floatLogicalWidth = minLayoutUnit(logicalWidthForFloatView(floatingObject), logicalRightOffset - logicalLeftOffset)
            let insideFragmentedFlow = enclosingFragmentedFlow() != nil

            if WebCore.RenderBlockFlow.usedFloatForBoxSwift(childBox) == .Left {
                var heightRemainingLeft: WebCore.LayoutUnit? = WebCore.LayoutUnit(Int32(1))
                var heightRemainingRight: WebCore.LayoutUnit? = WebCore.LayoutUnit(Int32(1))
                var candidateLeft = logicalLeftOffsetForPositioningFloatSwift(logicalTopOffset, logicalLeftOffset, &heightRemainingLeft)
                while logicalRightOffsetForPositioningFloatSwift(logicalTopOffset, logicalRightOffset, &heightRemainingRight)
                    - candidateLeft < floatLogicalWidth
                {
                    logicalTopOffset =
                        logicalTopOffset
                        + minLayoutUnit(
                            heightRemainingLeft ?? WebCore.LayoutUnit(Int32(1)),
                            heightRemainingRight ?? WebCore.LayoutUnit(Int32(1))
                        )
                    candidateLeft = logicalLeftOffsetForPositioningFloatSwift(logicalTopOffset, logicalLeftOffset, &heightRemainingLeft)
                    if insideFragmentedFlow {
                        // Have to re-evaluate all of our offsets, since they may have changed.
                        logicalRightOffset = logicalRightOffsetForContent()
                        logicalLeftOffset = logicalLeftOffsetForContent()
                        floatLogicalWidth = minLayoutUnit(logicalWidthForFloatView(floatingObject), logicalRightOffset - logicalLeftOffset)
                    }
                }
                floatLogicalLeft = maxLayoutUnit(logicalLeftOffset - borderAndPaddingLogicalLeft(), candidateLeft)
            } else {
                var heightRemainingLeft: WebCore.LayoutUnit? = WebCore.LayoutUnit(Int32(1))
                var heightRemainingRight: WebCore.LayoutUnit? = WebCore.LayoutUnit(Int32(1))
                var candidateLeft = logicalRightOffsetForPositioningFloatSwift(logicalTopOffset, logicalRightOffset, &heightRemainingRight)
                while candidateLeft - logicalLeftOffsetForPositioningFloatSwift(logicalTopOffset, logicalLeftOffset, &heightRemainingLeft)
                    < floatLogicalWidth
                {
                    logicalTopOffset =
                        logicalTopOffset
                        + minLayoutUnit(
                            heightRemainingLeft ?? WebCore.LayoutUnit(Int32(1)),
                            heightRemainingRight ?? WebCore.LayoutUnit(Int32(1))
                        )
                    candidateLeft = logicalRightOffsetForPositioningFloatSwift(logicalTopOffset, logicalRightOffset, &heightRemainingRight)
                    if insideFragmentedFlow {
                        logicalRightOffset = logicalRightOffsetForContent()
                        logicalLeftOffset = logicalLeftOffsetForContent()
                        floatLogicalWidth = minLayoutUnit(logicalWidthForFloatView(floatingObject), logicalRightOffset - logicalLeftOffset)
                    }
                }
                // Have to re-evaluate all of our offsets, since they may have changed.
                floatLogicalLeft = candidateLeft - logicalWidthForFloatView(floatingObject)
            }
        }

        let isLeftToRight = (self as WebCore.RenderObject).writingMode().isLogicalLeftInlineStart()
        let childLogicalLeftMargin = isLeftToRight ? marginStartForChild(childBox) : marginEndForChild(childBox)
        var childBeforeMargin = marginBeforeForChild(childBox)

        if isInitialLetter {
            adjustInitialLetterPositionSwift(childBox, &logicalTopOffset, &childBeforeMargin)
        }

        setLogicalLeftForChild(childBox, floatLogicalLeft + childLogicalLeftMargin)
        setLogicalTopForChild(childBox, logicalTopOffset + childBeforeMargin)
        setFloatGeometryAt(index, floatLogicalLeft, logicalTopOffset, childLogicalLeftMargin, childBeforeMargin)
    }

    fileprivate func adjustInitialLetterPositionSwift(
        _ childBox: WebCore.RenderBox,
        _ logicalTopOffset: inout WebCore.LayoutUnit,
        _ marginBeforeOffset: inout WebCore.LayoutUnit
    ) {
        let metrics = firstLinePrimaryFontMetricsForInitialLetter()
        if !metrics.hasCapHeight {
            return
        }

        let heightOfLine = lineHeightForSwift()
        let beforeMarginBorderPadding = childBox.borderAndPaddingBefore() + childBox.marginBeforeForOwnWritingMode()

        // Make an adjustment to align with the cap height of a theoretical block line.
        let adjustment =
            WebCore.LayoutUnit(metrics.intAscent)
            + (heightOfLine - WebCore.LayoutUnit(metrics.intHeight)) / WebCore.LayoutUnit(Int32(2))
            - WebCore.LayoutUnit(metrics.intCapHeight)
            - beforeMarginBorderPadding
        logicalTopOffset = logicalTopOffset + adjustment

        // Make an adjustment to align with the cap height of a theoretical block line.
        let dropHeightDelta = childBox.initialLetterDropHeightDelta()

        // Make an adjustment to align with the cap height of a theoretical block line.
        if dropHeightDelta < 0 {
            marginBeforeOffset = marginBeforeOffset + WebCore.LayoutUnit(-dropHeightDelta) * heightOfLine
        }

        // For sunken and raised caps, we have to make some adjustments. Test if we're sunken or raised (dropHeightDelta will be
        // positive for raised and negative for sunken).
        if dropHeightDelta > 0 {
            setLogicalHeight(logicalHeight() + WebCore.LayoutUnit(dropHeightDelta) * heightOfLine)
        }
    }

    fileprivate func positionNewFloatsSwift() -> Bool {
        let count = floatingObjectCount()
        if count == 0 {
            return false
        }

        // If all floats have already been positioned, then we have no work to do.
        if floatingObjectViewAt(count - 1).isPlaced() {
            return false
        }

        // If all floats have already been positioned, then we have no work to do.
        var startIndex = count - 1
        var lastPlacedIndex: Int?
        while startIndex > 0 {
            startIndex -= 1
            if floatingObjectViewAt(startIndex).isPlaced() {
                lastPlacedIndex = startIndex
                startIndex += 1
                break
            }
        }

        var logicalTop = logicalHeight()
        // The float cannot start above the top position of the last positioned float.
        if let lastPlacedIndex {
            logicalTop = maxLayoutUnit(logicalTopForFloatView(floatingObjectViewAt(lastPlacedIndex)), logicalTop)
        }

        for index in startIndex..<count {
            let floatingObject = floatingObjectViewAt(index)
            guard let childBox = floatingObject.renderer() else {
                continue
            }
            // Now walk through the set of unpositioned floats and place them.
            guard let containingBlock = childBox.containingBlock(), WebCore.RenderBlockFlow.isSameObject(containingBlock, self) else {
                continue
            }

            let oldRect = childBox.borderBoxRectInContainer()
            let childBoxUsedClear = WebCore.RenderBlockFlow.usedClearForBoxSwift(childBox)
            if childBoxUsedClear == .Left || childBoxUsedClear == .Both {
                logicalTop = maxLayoutUnit(lowestFloatLogicalBottomSwift(WebCore.FloatingObjectType(rawValue: 1)), logicalTop)
            }
            if childBoxUsedClear == .Right || childBoxUsedClear == .Both {
                logicalTop = maxLayoutUnit(lowestFloatLogicalBottomSwift(WebCore.FloatingObjectType(rawValue: 2)), logicalTop)
            }

            computeLogicalLocationForFloatAtSwift(index, &logicalTop)
            let childLogicalTop = logicalTopForChild(childBox)

            estimateFragmentRangeForBoxChild(childBox)
            childBox.markForPaginationRelayoutIfNeeded()
            childBox.layoutIfNeeded()

            if layoutStateIsPaginated() {
                // If we are unsplittable and don't fit, then we need to move down.
                // We include our margins as part of the unsplittable area.
                var newLogicalTop = adjustForUnsplittableChildSwift(
                    childBox,
                    logicalTop,
                    childLogicalTop - logicalTop,
                    marginAfterForChild(childBox)
                )

                // If we are unsplittable and don't fit, then we need to move down.
                // We include our margins as part of the unsplittable area.
                let childBlock = childBox.asRenderBlock()
                if let childBlock, !isZeroLayoutUnit(childBlock.paginationStrut()) {
                    newLogicalTop = newLogicalTop + childBlock.paginationStrut()
                    childBlock.setPaginationStrut(WebCore.LayoutUnit())
                }

                if newLogicalTop != logicalTop {
                    computeLogicalLocationForFloatAtSwift(index, &newLogicalTop)
                    childBlock?.setChildNeedsLayoutOnlyThis()
                    childBox.layoutIfNeeded()
                    logicalTop = newLogicalTop
                }

                if updateFragmentRangeForBoxChild(childBox) {
                    childBox.setNeedsLayoutOnlyThis()
                    childBox.layoutIfNeeded()
                }
            }

            let floatHeight =
                logicalHeightForChildForFragmentationSwift(childBox) + (logicalTopForChild(childBox) - logicalTop)
                + marginAfterForChild(childBox)
            finalizePlacedFloatAt(index, childBox, floatHeight)

            if childBox.checkForRepaintDuringLayout() {
                childBox.repaintDuringLayoutIfMoved(oldRect)
            }
        }
        return true
    }

    fileprivate func logicalLeftFloatOffsetForLineSwift(
        _ logicalTop: WebCore.LayoutUnit,
        _ fixedOffset: WebCore.LayoutUnit,
        _ logicalHeight: WebCore.LayoutUnit
    ) -> WebCore.LayoutUnit {
        if !hasLeftFloatingObjects() {
            return fixedOffset
        }
        if !isInRenderTreeLayout() {
            return floatingObjectsLogicalLeftOffset(fixedOffset, logicalTop, logicalHeight)
        }
        if let leftEdge = floatEdgesFromFloatingContextSwift(logicalTop, logicalHeight).first.value {
            return maxLayoutUnit(fixedOffset, leftEdge)
        }
        return fixedOffset
    }

    fileprivate func logicalRightFloatOffsetForLineSwift(
        _ logicalTop: WebCore.LayoutUnit,
        _ fixedOffset: WebCore.LayoutUnit,
        _ logicalHeight: WebCore.LayoutUnit
    ) -> WebCore.LayoutUnit {
        if !hasRightFloatingObjects() {
            return fixedOffset
        }
        if !isInRenderTreeLayout() {
            return floatingObjectsLogicalRightOffset(fixedOffset, logicalTop, logicalHeight)
        }
        if let rightEdge = floatEdgesFromFloatingContextSwift(logicalTop, logicalHeight).second.value {
            return minLayoutUnit(fixedOffset, rightEdge)
        }
        return fixedOffset
    }

    fileprivate func floatEdgesFromFloatingContextSwift(
        _ logicalTop: WebCore.LayoutUnit,
        _ logicalHeight: WebCore.LayoutUnit
    ) -> WebCore.RenderBlockFlow.OptionalLayoutUnitPair {
        let constraints = floatingContextConstraintsForRange(logicalTop, logicalHeight)
        // Outside of the block's child layout (e.g. when a child is laid out as a layout root), build a list just for this call.
        let isLeftToRight = (self as WebCore.RenderObject).writingMode().isLogicalLeftInlineStart()
        let width = logicalWidth()

        func logicalPosition(_ edge: WebCore.LayoutUnit?) -> WebCore.LayoutUnit? {
            guard let edge else {
                return nil
            }
            return isLeftToRight ? edge : width - edge
        }

        let startEdge = logicalPosition(constraints.first.value)
        let endEdge = logicalPosition(constraints.second.value)
        if isLeftToRight {
            return WebCore.RenderBlockFlow.OptionalLayoutUnitPair(first: optionalLayoutUnit(startEdge), second: optionalLayoutUnit(endEdge))
        }
        return WebCore.RenderBlockFlow.OptionalLayoutUnitPair(first: optionalLayoutUnit(endEdge), second: optionalLayoutUnit(startEdge))
    }

    fileprivate func nextFloatLogicalBottomBelowForBlockSwift(_ logicalHeight: WebCore.LayoutUnit) -> WebCore.LayoutUnit {
        if !hasFloatingObjects() {
            return logicalHeight
        }
        return nextPlacedFloatBottomBelow(logicalHeight)
    }

    fileprivate func lowestFloatLogicalBottomSwift(_ floatType: WebCore.FloatingObjectType) -> WebCore.LayoutUnit {
        if !hasFloatingObjects() {
            return WebCore.LayoutUnit()
        }
        if hasKeptPlacedFloats() {
            // Outside of the block's child layout (e.g. when a child is laid out as a layout root), build a list just for this call.
            let isLeftToRight = (self as WebCore.RenderObject).writingMode().isLogicalLeftInlineStart()
            var side: WebCore.Clear = .Both
            if floatType == WebCore.FloatingObjectType(rawValue: 1) {
                side = isLeftToRight ? .InlineStart : .InlineEnd
            } else if floatType == WebCore.FloatingObjectType(rawValue: 2) {
                side = isLeftToRight ? .InlineEnd : .InlineStart
            }
            if let lowest = keptPlacedFloatsLowestPositionOnBlockAxis(side).value {
                return maxLayoutUnit(WebCore.LayoutUnit(), lowest)
            }
            return WebCore.LayoutUnit()
        }

        var lowestFloatBottom = WebCore.LayoutUnit()
        let count = floatingObjectCount()
        for index in 0..<count {
            let floatingObject = floatingObjectViewAt(index)
            if floatingObject.isPlaced() && (floatingObject.type().rawValue & floatType.rawValue) != 0 {
                lowestFloatBottom = maxLayoutUnit(lowestFloatBottom, logicalBottomForFloatView(floatingObject))
            }
        }
        return lowestFloatBottom
    }

    fileprivate func lowestInitialLetterLogicalBottomSwift() -> WebCore.LayoutUnit? {
        if !hasFloatingObjects() {
            return nil
        }
        var lowestFloatBottom: WebCore.LayoutUnit?
        let count = floatingObjectCount()
        for index in 0..<count {
            let floatingObject = floatingObjectViewAt(index)
            guard let renderer = floatingObject.renderer() else {
                continue
            }
            if floatingObject.isPlaced() && renderer.isInitialLetterBox() {
                lowestFloatBottom = maxLayoutUnit(lowestFloatBottom ?? WebCore.LayoutUnit(), logicalBottomForFloatView(floatingObject))
            }
        }
        return lowestFloatBottom
    }

    fileprivate func addOverhangingFloatsSwift(_ child: WebCore.RenderBlockFlow) -> WebCore.LayoutUnit {
        assert(!isSkippedContentForLayout(self))
        // Prevent floats from being added to the canvas by the root element, e.g., <html>.
        if !child.containsFloatsSwift() || child.createsNewFormattingContext() {
            return WebCore.LayoutUnit()
        }

        let childLogicalTop = child.logicalTop()
        let childLogicalLeft = child.logicalLeft()
        var lowestFloatLogicalBottom = WebCore.LayoutUnit()

        let count = child.floatingObjectCount()
        for index in 0..<count {
            let floatingObject = child.floatingObjectViewAt(index)
            guard let renderer = floatingObject.renderer() else {
                continue
            }
            let floatLogicalBottom = minLayoutUnit(logicalBottomForFloatView(floatingObject), WebCore.LayoutUnit.max() - childLogicalTop)
            let logicalBottom = childLogicalTop + floatLogicalBottom
            lowestFloatLogicalBottom = maxLayoutUnit(lowestFloatLogicalBottom, logicalBottom)

            if logicalBottom > logicalHeight() {
                if !containsFloatSwift(renderer) {
                    let offset =
                        isHorizontalWritingMode()
                        ? WebCore.LayoutSize(negateLayoutUnit(childLogicalLeft), negateLayoutUnit(childLogicalTop))
                        : WebCore.LayoutSize(negateLayoutUnit(childLogicalTop), negateLayoutUnit(childLogicalLeft))
                    if !hasFloatingObjects() {
                        ensureFloatingObjects()
                    }
                    copyFloatingObjectFromContainerAt(child, index, offset, true)
                }
            } else {
                // If the object is not in the list, we add it now.
                if floatingObject.isDescendant() {
                    child.addOverflowFromFloatBoxAt(index)
                }
            }
        }
        return lowestFloatLogicalBottom
    }

    fileprivate func hasOverhangingFloatSwift(_ renderer: WebCore.RenderBox) -> Bool {
        if !hasFloatingObjects() || (self as WebCore.RenderObject).parent() == nil {
            return false
        }
        guard let floatingObject = floatingObjectViewForRenderer(renderer).value else {
            return false
        }
        return logicalBottomForFloatView(floatingObject) > logicalHeight()
    }

    fileprivate func addIntrudingFloatsSwift(
        _ previousBlock: WebCore.RenderBlockFlow,
        _ container: WebCore.RenderBlockFlow,
        _ initialLogicalLeftOffset: WebCore.LayoutUnit,
        _ logicalTopOffset: WebCore.LayoutUnit
    ) {
        assert(!avoidsFloats())
        assert(!isSkippedContentForLayout(self))

        // If we create our own block formatting context then our contents don't interact with floats outside it, even those from our parent.
        if createsNewFormattingContext() {
            return
        }
        if !previousBlock.hasFloatingObjects() {
            return
        }

        let logicalLeftOffset = initialLogicalLeftOffset + marginLogicalLeft()
        let isSameContainer = WebCore.RenderBlockFlow.isSameObject(previousBlock, container)
        let count = previousBlock.floatingObjectCount()
        for index in 0..<count {
            let previousBlockFloatingObject = previousBlock.floatingObjectViewAt(index)
            guard let renderer = previousBlockFloatingObject.renderer() else {
                continue
            }
            if logicalBottomForFloatView(previousBlockFloatingObject) > logicalTopOffset {
                if !hasFloatingObjects() || !containsFloatSwift(renderer) {
                    if !hasFloatingObjects() {
                        ensureFloatingObjects()
                    }
                    // If the parent or previous sibling doesn't have any floats to add, don't bother.
                    let offset: WebCore.LayoutSize
                    if isHorizontalWritingMode() {
                        let marginAdjust = !isSameContainer ? previousBlock.marginLeft() : WebCore.LayoutUnit()
                        offset = WebCore.LayoutSize(logicalLeftOffset - marginAdjust, logicalTopOffset)
                    } else {
                        let marginAdjust = !isSameContainer ? previousBlock.marginTop() : WebCore.LayoutUnit()
                        offset = WebCore.LayoutSize(logicalTopOffset, logicalLeftOffset - marginAdjust)
                    }
                    copyFloatingObjectFromContainerAt(previousBlock, index, offset, false)
                }
            }
        }
    }

    fileprivate func markAllDescendantsWithFloatsForLayoutSwift(_ floatToRemove: WebCore.RenderBox?, _ inLayout: Bool) {
        if !everHadLayout() && !containsFloatsSwift() {
            return
        }

        let markParentsOnlyThis = inLayout
        setChildNeedsLayoutForMarking(markParentsOnlyThis)

        if let floatToRemove {
            if isSkippedContentRootOrSkippedContent(self) {
                clearNeedsLayoutHadSkippedLayout()
                // The float set of skipped content may refer to destroyed floats, so it is not searched for this one, and the placed
                // float list goes as a whole, as when it is built from the set, it leaves out destroyed floats (see FloatingObjects::makePlacedFloats()).
                if hasFloatingObjects() {
                    clearFloatingObjectsPlacedFloats()
                }
            } else {
                removeFloatingBox(floatToRemove)
            }
        } else if childrenInline() {
            return
        }

        var walker = InlineSubtreeWalker(self)
        while !walker.atEnd {
            if let block = walker.current?.asRenderBlock() {
                if floatToRemove != nil || !(block as WebCore.RenderObject).isFloatingOrOutOfFlowPositioned() {
                    if let blockFlow = block.asRenderBlockFlow() {
                        let shouldCheckSubtree =
                            isSkippedContentRootOrSkippedContent(blockFlow)
                            || (floatToRemove.map { blockFlow.subtreeContainsFloatSwift($0) } ?? blockFlow.subtreeContainsFloatsSwift())
                            || blockFlow.shrinkToAvoidFloats()
                        if shouldCheckSubtree {
                            blockFlow.markAllDescendantsWithFloatsForLayoutSwift(floatToRemove, inLayout)
                        }
                    } else if block.shrinkToAvoidFloats() && block.everHadLayout() {
                        block.setChildNeedsLayoutForMarking(markParentsOnlyThis)
                    }
                }
            }
            walker.advance()
        }
    }

    fileprivate func markSiblingsWithFloatsForLayoutSwift(_ floatToRemove: WebCore.RenderBox?) {
        assert(floatToRemove.map { $0.isFloating() } ?? true)

        func markSiblingsWithIntrusiveFloat(_ floatBoxToRemove: WebCore.RenderBox) {
            var nextSibling = (self as WebCore.RenderObject).nextSibling()
            while let current = nextSibling {
                if let nextSiblingBlockFlow = current.asRenderBlockFlow() {
                    if isSkippedContentRootOrSkippedContent(nextSiblingBlockFlow)
                        || nextSiblingBlockFlow.containsFloatSwift(floatBoxToRemove)
                    {
                        nextSiblingBlockFlow.markAllDescendantsWithFloatsForLayoutSwift(floatBoxToRemove, true)
                    }
                }
                nextSibling = (current as WebCore.RenderObject).nextSibling()
            }
        }

        if let floatToRemove {
            markSiblingsWithIntrusiveFloat(floatToRemove)
            return
        }

        if !hasFloatingObjects() {
            return
        }

        let count = floatingObjectCount()
        for index in 0..<count {
            let floatingObject = floatingObjectViewAt(index)
            if let renderer = floatingObject.renderer() {
                markSiblingsWithIntrusiveFloat(renderer)
            }
        }
    }

    fileprivate func computedClearDeltaForChildSwift(_ child: WebCore.RenderBox, _ logicalTop: WebCore.LayoutUnit) -> WebCore.LayoutUnit {
        if !containsFloatsSwift() {
            return WebCore.LayoutUnit()
        }

        let usedClear = WebCore.RenderBlockFlow.usedClearForBoxSwift(child)
        let clearSet = usedClear != .None
        var logicalBottom = WebCore.LayoutUnit()
        switch usedClear {
        case .None:
            break
        case .Left:
            logicalBottom = lowestFloatLogicalBottomSwift(WebCore.FloatingObjectType(rawValue: 1))
        case .Right:
            logicalBottom = lowestFloatLogicalBottomSwift(WebCore.FloatingObjectType(rawValue: 2))
        case .Both:
            logicalBottom = lowestFloatLogicalBottomSwift(WebCore.FloatingObjectType(rawValue: 3))
        @unknown default:
            break
        }

        // At least one float is present. We need to perform the clearance computation.
        let result = clearSet ? maxLayoutUnit(WebCore.LayoutUnit(), logicalBottom - logicalTop) : WebCore.LayoutUnit()
        if isZeroLayoutUnit(result) && child.avoidsFloats() {
            var newLogicalTop = logicalTop
            while true {
                let childLogicalHeight = logicalHeightForChild(child)
                let availableLogicalWidthAtNewLogicalTopOffset = availableLogicalWidthForLine(newLogicalTop, childLogicalHeight)
                if availableLogicalWidthAtNewLogicalTopOffset == availableLogicalWidthForContent() {
                    return newLogicalTop - logicalTop
                }

                let oldBorderBox = child.borderBoxRect()
                let childBorderBoxLogicalWidthAtOldLogicalTopOffset =
                    isHorizontalWritingMode() ? oldBorderBox.width() : oldBorderBox.height()

                // We also clear floats if we are too big to sit on the same line as a float (and wish to avoid floats by default).
                let childOldLogicalWidth = child.logicalWidth()
                let childOldMarginLeft = child.marginLeft()
                let childOldMarginRight = child.marginRight()
                let childOldLogicalTop = child.logicalTop()

                child.setLogicalTop(newLogicalTop)
                child.updateLogicalWidth()
                let newBorderBox = child.borderBoxRect()
                let childBorderBoxLogicalWidth = isHorizontalWritingMode() ? newBorderBox.width() : newBorderBox.height()

                child.setLogicalTop(childOldLogicalTop)
                child.setLogicalWidth(childOldLogicalWidth)
                child.setMarginLeft(childOldMarginLeft)
                child.setMarginRight(childOldMarginRight)

                // FIXME: None of this is right for perpendicular writing-mode children.
                let fitsNextToFloat: Bool = {
                    if endOffsetForLine(newLogicalTop, childLogicalHeight) <= endOffsetForContent() {
                        return childBorderBoxLogicalWidth <= availableLogicalWidthAtNewLogicalTopOffset
                    }
                    let positionToAvoidFloats = startOffsetForLine(newLogicalTop, childLogicalHeight) - startOffsetForContent()
                    let marginOffset = maxLayoutUnit(marginStartForChild(child), positionToAvoidFloats) - positionToAvoidFloats
                    return marginOffset + childBorderBoxLogicalWidth <= availableLogicalWidthAtNewLogicalTopOffset
                }()
                if fitsNextToFloat {
                    //
                    //   |  margin left  |   border box   |
                    //   |   float    ||       available       |
                    if childBorderBoxLogicalWidthAtOldLogicalTopOffset != childBorderBoxLogicalWidth {
                        child.setChildNeedsLayoutOnlyThis()
                    }
                    return newLogicalTop - logicalTop
                }

                newLogicalTop = nextFloatLogicalBottomBelowForBlockSwift(newLogicalTop)
                assert(newLogicalTop >= logicalTop)
                if newLogicalTop < logicalTop {
                    break
                }
            }
            assertionFailure()
        }
        return result
    }
}

// MARK: - @cxx @implementation Entry Points (Floats & Style)

extension WebCore.RenderBlockFlow {
    @cxx
    @implementation
    internal override func containsFloats() -> Bool {
        containsFloatsSwift()
    }

    @cxx
    @implementation
    internal func containsFloat(_ renderer: borrowing WebCore.RenderBox) -> Bool {
        containsFloatSwift(renderer)
    }

    @cxx
    @implementation
    internal func subtreeContainsFloat(_ renderer: borrowing WebCore.RenderBox) -> Bool {
        subtreeContainsFloatSwift(renderer)
    }

    @cxx
    @implementation
    internal func subtreeContainsFloats() -> Bool {
        subtreeContainsFloatsSwift()
    }

    @cxx
    @implementation
    internal func styleDidChangeAfterBase(_ isLayoutDiff: Bool, _ columnsNeedLayout: Bool) {
        styleDidChangeAfterBaseSwift(isLayoutDiff, columnsNeedLayout)
    }

    @cxx
    @implementation
    internal func updateStylesForColumnChildrenBody(_ columnsNeedLayout: Bool) {
        updateStylesForColumnChildrenSwift(columnsNeedLayout)
    }

    @cxx
    @implementation
    internal func styleWillChangeBeforeBase(_ isLayoutDiff: Bool, _ positionChangedToOutOfFlow: Bool) {
        styleWillChangeBeforeBaseSwift(isLayoutDiff, positionChangedToOutOfFlow)
    }

    @cxx
    @implementation
    internal func addFloatsToNewParent(_ toBlockFlow: WebCore.RenderBlockFlow) {
        addFloatsToNewParentSwift(toBlockFlow)
    }

    @cxx
    @implementation
    internal func computeInFlowOverflowBody(
        _ contentArea: WebCore.LayoutRect,
        _ recomputeFloats: Bool,
        _ marginsExtendX: Bool,
        _ marginsExtendY: Bool
    ) {
        computeInFlowOverflowSwift(contentArea, recomputeFloats, marginsExtendX, marginsExtendY)
    }

    @cxx
    @implementation
    internal func clipOutFloatingBoxesBody(
        _ rootBlock: WebCore.RenderBlock,
        _ paintInfo: WebCore.ConstPaintInfoView,
        _ rootBlockPhysicalPosition: WebCore.LayoutPoint,
        _ offsetFromRootBlock: WebCore.LayoutSize
    ) {
        clipOutFloatingBoxesSwift(rootBlock, paintInfo, rootBlockPhysicalPosition, offsetFromRootBlock)
    }

    @cxx
    @implementation
    internal func insertFloatingBoxAndMarkForLayout(_ floatBox: WebCore.RenderBox) {
        insertFloatingBoxAndMarkForLayoutSwift(floatBox)
    }

    @cxx
    @implementation
    internal func positionNewFloats() -> Bool {
        positionNewFloatsSwift()
    }

    @cxx
    @implementation
    internal override func logicalLeftFloatOffsetForLine(
        _ logicalTop: WebCore.LayoutUnit,
        _ fixedOffset: WebCore.LayoutUnit,
        _ logicalHeight: WebCore.LayoutUnit
    ) -> WebCore.LayoutUnit {
        logicalLeftFloatOffsetForLineSwift(logicalTop, fixedOffset, logicalHeight)
    }

    @cxx
    @implementation
    internal override func logicalRightFloatOffsetForLine(
        _ logicalTop: WebCore.LayoutUnit,
        _ fixedOffset: WebCore.LayoutUnit,
        _ logicalHeight: WebCore.LayoutUnit
    ) -> WebCore.LayoutUnit {
        logicalRightFloatOffsetForLineSwift(logicalTop, fixedOffset, logicalHeight)
    }

    @cxx
    @implementation
    internal func floatEdgesFromFloatingContext(
        _ logicalTop: WebCore.LayoutUnit,
        _ logicalHeight: WebCore.LayoutUnit
    ) -> WebCore.RenderBlockFlow.OptionalLayoutUnitPair {
        floatEdgesFromFloatingContextSwift(logicalTop, logicalHeight)
    }

    @cxx
    @implementation
    internal func nextFloatLogicalBottomBelowForBlock(_ logicalHeight: WebCore.LayoutUnit) -> WebCore.LayoutUnit {
        nextFloatLogicalBottomBelowForBlockSwift(logicalHeight)
    }

    @cxx
    @implementation
    internal func lowestFloatLogicalBottom() -> WebCore.LayoutUnit {
        lowestFloatLogicalBottomSwift(WebCore.FloatingObjectType(rawValue: 3))
    }

    @cxx
    @implementation
    internal func lowestFloatLogicalBottom(_ floatType: WebCore.FloatingObjectType) -> WebCore.LayoutUnit {
        lowestFloatLogicalBottomSwift(floatType)
    }

    @cxx
    @implementation
    internal func lowestInitialLetterLogicalBottom() -> WebCore.RenderBlockFlow.OptionalLayoutUnit {
        optionalLayoutUnit(lowestInitialLetterLogicalBottomSwift())
    }

    @cxx
    @implementation
    internal func addOverhangingFloats(_ child: WebCore.RenderBlockFlow) -> WebCore.LayoutUnit {
        addOverhangingFloatsSwift(child)
    }

    @cxx
    @implementation
    internal func hasOverhangingFloat(_ renderer: WebCore.RenderBox) -> Bool {
        hasOverhangingFloatSwift(renderer)
    }

    @cxx
    @implementation
    internal func addIntrudingFloats(
        _ previousBlock: WebCore.RenderBlockFlow?,
        _ container: WebCore.RenderBlockFlow?,
        _ logicalLeftOffset: WebCore.LayoutUnit,
        _ logicalTopOffset: WebCore.LayoutUnit
    ) {
        guard let previousBlock, let container else {
            return
        }
        addIntrudingFloatsSwift(previousBlock, container, logicalLeftOffset, logicalTopOffset)
    }

    @cxx
    @implementation
    internal func markAllDescendantsWithFloatsForLayout(_ floatToRemove: WebCore.RenderBox?, _ inLayout: Bool) {
        markAllDescendantsWithFloatsForLayoutSwift(floatToRemove, inLayout)
    }

    @cxx
    @implementation
    internal func markSiblingsWithFloatsForLayout(_ floatToRemove: WebCore.RenderBox?) {
        markSiblingsWithFloatsForLayoutSwift(floatToRemove)
    }

    @cxx
    @implementation
    internal func computedClearDeltaForChild(_ child: WebCore.RenderBox, _ logicalTop: WebCore.LayoutUnit) -> WebCore.LayoutUnit {
        computedClearDeltaForChildSwift(child, logicalTop)
    }
}

// MARK: - Inline Layout, Overflow, Baselines, Selection Gaps, Hit Testing, and Text Autosizing

private func setFullRepaintOnParentInlineBoxLayerIfNeeded(_ renderer: WebCore.RenderText) {
    // Inline layout decides again what line-clamp hides after the clamp point (see InlineFormattingContext::resetBoxGeometriesForDiscardedContent).
    if !renderer.needsLayout() {
        return
    }
    guard let parent = (renderer as WebCore.RenderObject).parent() else {
        assertionFailure()
        return
    }
    if !parent.isInline() || !parent.hasLayer() {
        return
    }
    parent.asRenderLayerModelObject()?.layer()?.setRepaintStatusNeedsFullRepaint()
}

extension WebCore.RenderBlockFlow {
    fileprivate func addOverflowFromInlineChildrenSwift() {
        if hasInlineLayout() {
            collectInlineLayoutOverflow()
        }
    }

    fileprivate func addOverflowFromInFlowChildrenSwift(_ recomputeFloats: Bool, _ marginsExtendX: Bool, _ marginsExtendY: Bool) {
        if childrenInline() {
            addOverflowFromInlineChildrenSwift()
            // If this block is flowed inside a flow thread, make sure its overflow is propagated to the containing fragments.
            if hasOverflowForSwift(), let flow = enclosingFragmentedFlow() {
                flow.addFragmentsVisualOverflowForSwift(self, visualOverflowRect())
            }
        } else {
            addOverflowFromInFlowChildrenBase(recomputeFloats, marginsExtendX, marginsExtendY)
        }
    }

    fileprivate func firstLineBaselineSwift() -> WebCore.LayoutUnit? {
        if isWritingModeRoot() && !isGridItem() && !isFlexItem() {
            return nil
        }
        if shouldApplyLayoutContainment() {
            return nil
        }
        if !childrenInline() {
            return firstLineBaselineBase().value
        }
        if hasInlineLayout() {
            return inlineLayoutFirstLineBaseline().value
        }
        if hasLineIfEmptyForSwift() {
            return borderAndPaddingBefore() + WebCore.LayoutUnit(Double(lineHeightForEmptyContentFirstLine()))
        }
        return nil
    }

    fileprivate func lastLineBaselineSwift() -> WebCore.LayoutUnit? {
        if isWritingModeRoot() && !isGridItem() && !isFlexItem() {
            return nil
        }
        if shouldApplyLayoutContainment() {
            return nil
        }
        if !childrenInline() {
            return lastLineBaselineBase().value
        }
        if hasInlineLayout() {
            return inlineLayoutLastLineBaseline().value
        }
        if hasLineIfEmptyForSwift() {
            return borderAndPaddingBefore() + WebCore.LayoutUnit(Double(lineHeightForEmptyContentOwnStyle()))
        }
        return nil
    }

    fileprivate func adjustEnclosingTopForPrecedingBlockSwift(_ initialTop: WebCore.LayoutUnit) -> WebCore.LayoutUnit {
        let state = selectionState()
        if state != .Inside && state != .End {
            return initialTop
        }
        if isSelectionRoot() {
            return initialTop
        }

        var offsetToBlockBefore = WebCore.LayoutSize()

        let blockBefore: WebCore.RenderBlockFlow? = {
            var object: WebCore.RenderElement? = self
            var sibling: WebCore.RenderObject?
            repeat {
                sibling = (object as WebCore.RenderObject?)?.previousInFlowSibling()
                while let currentSibling = sibling {
                    if let siblingBlock = currentSibling.asRenderBlock(), !siblingBlock.isSelectionRoot() {
                        break
                    }
                    sibling = currentSibling.previousInFlowSibling()
                }

                if let objectBlock = object?.asRenderBlock() {
                    offsetToBlockBefore = offsetToBlockBefore - WebCore.LayoutSize(objectBlock.logicalLeft(), objectBlock.logicalTop())
                }
                object = (object as WebCore.RenderObject?)?.parent()
            } while sibling == nil && (object?.asRenderBlock().map { !$0.isSelectionRoot() } ?? false)

            guard let foundSibling = sibling, var beforeBlock = foundSibling.asRenderBlock() else {
                return nil
            }

            offsetToBlockBefore = offsetToBlockBefore + WebCore.LayoutSize(beforeBlock.logicalLeft(), beforeBlock.logicalTop())

            var child = beforeBlock.lastChild()
            while let childBlock = child?.asRenderBlock() {
                beforeBlock = childBlock
                offsetToBlockBefore = offsetToBlockBefore + WebCore.LayoutSize(beforeBlock.logicalLeft(), beforeBlock.logicalTop())
                child = beforeBlock.lastChild()
            }
            return beforeBlock.asRenderBlockFlow()
        }()

        guard let blockBefore else {
            return initialTop
        }
        // A line carrying nothing but a block level box still has gaps to fill: that box's own, and the ones beside it.
        if isZeroLayoutUnit(offsetToBlockBefore.height()) {
            return initialTop
        }

        let lastLineSelection = blockBefore.lastLineBoxSelectionBottomIfInsideOrStart()
        if lastLineSelection.applies {
            let lastLineSelectionBottom = lastLineSelection.logicalBottom + offsetToBlockBefore.height().toFloat()
            return maxLayoutUnit(initialTop, WebCore.LayoutUnit(Double(lastLineSelectionBottom)))
        }
        return initialTop
    }

    fileprivate func setMultiColumnFlowSwift(_ fragmentedFlow: WebCore.RenderMultiColumnFlow) {
        assert(!hasRareBlockFlowData() || multiColumnFlow() == nil)
        setRareMultiColumnFlow(fragmentedFlow)
    }

    fileprivate func clearMultiColumnFlowSwift() {
        assert(hasRareBlockFlowData())
        assert(multiColumnFlow() != nil)
        clearRareMultiColumnFlow()
    }

    fileprivate func lineCountSwift() -> Int32 {
        if !childrenInline() {
            assertionFailure()
            return 0
        }
        if hasInlineLayout() {
            return inlineLayoutLineCount()
        }
        return 0
    }

    fileprivate func containsNonZeroBidiLevelSwift() -> Bool {
        inlineLayoutContainsNonZeroBidiLevel()
    }

    fileprivate func hasContentfulInlineOrBlockLineSwift() -> Bool {
        hasInlineLayout() && inlineLayoutHasContentfulInlineOrBlockLine()
    }

    fileprivate func hasContentfulInlineLineSwift() -> Bool {
        hasInlineLayout() && inlineLayoutHasContentfulInlineLine()
    }

    fileprivate func hasBlocksInInlineLayoutSwift() -> Bool {
        hasInlineLayout() && inlineLayoutHasBlocks()
    }

    fileprivate func destroyLineLayoutSwift() {
        setLineLayoutPathForSwift(WebCore.RenderBlockFlow.UndeterminedPath)
        clearInlineLayout()
    }

    fileprivate func invalidateLineLayoutSwift(_ invalidationReason: WebCore.RenderBlockFlow.InvalidationReason) {
        if lineLayoutPath() == WebCore.RenderBlockFlow.UndeterminedPath {
            return
        }

        func issueNeedsLayoutIfApplicable() {
            if selfNeedsLayout() || normalChildNeedsLayout() {
                return
            }
            // The line this content sits on consumes the margin after of the preceding block level box as the
            // spacing before the line, so nothing is left to collapse with the container's margin after.
            setNeedsLayoutForSwift()
        }

        if hasInlineLayout() && !hasPreviousInlineLayoutContentTopAndBottom() {
            let bounds = inlineContentTopAndBottomIncludingInkOverflowSwift()
            setPreviousInlineLayoutContentTopAndBottom(WebCore.LayoutUnit(Double(bounds.first)), WebCore.LayoutUnit(Double(bounds.second)))
        }

        switch invalidationReason {
        case WebCore.RenderBlockFlow.InternalMove:
            deferAXRecomputeIsIgnoredForElement()
        case WebCore.RenderBlockFlow.ContentChange:
            // Do not interfere with margin collapsing.
            repaint()
            var walker = InlineSubtreeWalker(self)
            while !walker.atEnd {
                if let renderer = walker.current, renderer.everHadLayout() {
                    if !(renderer as WebCore.RenderObject).isInFlow(), let element = renderer.asRenderElement(),
                        inlineLayoutContainsElement(element)
                    {
                        renderer.repaint()
                    }
                    renderer.invalidateContentLogicalWidths()
                }
                walker.advance()
            }
            issueNeedsLayoutIfApplicable()
        case WebCore.RenderBlockFlow.InsertionOrRemoval:
            // FIXME: This should be some narrower test.
            repaint()
            setLineLayoutPathForSwift(WebCore.RenderBlockFlow.UndeterminedPath)
            issueNeedsLayoutIfApplicable()
        default:
            break
        }

        clearInlineLayout()
    }

    fileprivate func layoutSimpleBlockContentInInlineSwift(_ marginInfo: inout WebCore.RenderBlockFlow.MarginInfo) -> Bool {
        if !hasInlineLayout() || !inlineLayoutHasContent() {
            return false
        }
        // Although this box is not expected to change position or size (since no self-layout is set),
        // we treat layout as starting at the box's top margin to avoid confusion when the container performs layout on it.
        // This logic is copied from estimateLogicalTopPosition.
        if isRenderTableCell() {
            return false
        }

        var updatedMarginInfo = marginInfo
        let succeeded: Bool = {
            var walker = InlineSubtreeWalker(self)
            while !walker.atEnd {
                guard let renderer = walker.current else {
                    walker.advance()
                    continue
                }
                assert(!renderer.selfNeedsLayout())

                guard let blockRenderer = renderer.asRenderBox(), blockRenderer.isBlockLevelBox() else {
                    // Although this box is not expected to change position or size (since no self-layout is set),
                    // we treat layout as starting at the box's top margin to avoid confusion when the container performs layout on it.
                    // This logic is copied from estimateLogicalTopPosition.
                    let isContentfulInline: Bool = {
                        if let text = renderer.asRenderText() {
                            return text.hasRenderedText()
                        }
                        return !(renderer as WebCore.RenderObject).isInlineBox()
                            && !(renderer as WebCore.RenderObject).isFloatingOrOutOfFlowPositioned()
                    }()
                    if isContentfulInline {
                        updatedMarginInfo.setMargin(WebCore.LayoutUnit(), WebCore.LayoutUnit())
                        updatedMarginInfo.setAtBeforeSideOfBlock(false)
                    }
                    walker.advance()
                    continue
                }

                let childLogicalHeight = blockRenderer.logicalHeight()
                let isEligible: Bool = {
                    if !(blockRenderer as WebCore.RenderObject).isInFlow() || isZeroLayoutUnit(childLogicalHeight) {
                        return false
                    }
                    // Repaints (on self) are normally issued either during layout using LayoutRepainter inside ::layout() functions (#1)
                    // or after layout, while recursing the layer tree (#2).
                    // Additionally, repaint at the block level (#3) takes care of regular in-flow content.
                    // However in case of text content, we don't have (#1), (#2) is primarily a geometry diff type of repaint meaning
                    // no repaint happens unless content size changes (or full repaint bit is set on the layer)
                    // and (#3) only works when the block container and the text content share the same layer.
                    // Here we mark the parent inline box's layer dirty to trigger repaint at (#2).
                    if blockRenderer.isRenderTable() {
                        return false
                    }
                    if let renderBlock = blockRenderer.asRenderBlock() {
                        return !renderBlock.containsFloats()
                    }
                    return true
                }()
                if !isEligible {
                    return false
                }

                if !hasInlineIteratorBoxFor(blockRenderer) {
                    assertionFailure()
                    return false
                }

                let borderBoxLogicalTop = logicalTopForChild(blockRenderer)
                var marginBoxLogicalTop = borderBoxLogicalTop
                if !updatedMarginInfo.canCollapseWithMarginBefore() {
                    // Repaints (on self) are normally issued either during layout using LayoutRepainter inside ::layout() functions (#1)
                    // or after layout, while recursing the layer tree (#2).
                    // Additionally, repaint at the block level (#3) takes care of regular in-flow content.
                    // However in case of text content, we don't have (#1), (#2) is primarily a geometry diff type of repaint meaning
                    // no repaint happens unless content size changes (or full repaint bit is set on the layer)
                    // and (#3) only works when the block container and the text content share the same layer.
                    // Here we mark the parent inline box's layer dirty to trigger repaint at (#2).
                    let marginValues = marginValuesForChildSwift(blockRenderer)
                    marginBoxLogicalTop =
                        marginBoxLogicalTop
                        - (maxLayoutUnit(updatedMarginInfo.positiveMargin(), marginValues.positiveMarginBefore())
                            - maxLayoutUnit(updatedMarginInfo.negativeMargin(), marginValues.negativeMarginBefore()))
                }

                let positioned = layoutBlockChildFromInlineLayoutSwift(blockRenderer, marginBoxLogicalTop, updatedMarginInfo)
                updatedMarginInfo = positioned.marginInfo

                let shouldFallback =
                    childLogicalHeight != blockRenderer.logicalHeight()
                    || (blockRenderer.asRenderBlock()?.containsFloats() ?? false)
                if shouldFallback {
                    return false
                }
                setLogicalTopForChild(blockRenderer, borderBoxLogicalTop)
                walker.advance()
            }
            return true
        }()

        marginInfo = updatedMarginInfo
        if !succeeded {
            rebuildFloatingObjectSetFromIntrudingFloatsSwift()
            return false
        }

        _ = updateInlineLayoutOverflow()
        return true
    }

    fileprivate func inlineContentTopAndBottomIncludingInkOverflowSwift() -> WebCore.RenderBlockFlow.FloatPair {
        if hasPreviousInlineLayoutContentTopAndBottom() {
            return previousInlineLayoutContentTopAndBottomAsFloatPair()
        }
        if !hasInlineLayout() {
            return WebCore.RenderBlockFlow.FloatPair(first: 0, second: 0)
        }
        return computeInlineContentTopAndBottomFromLineBoxes()
    }

    fileprivate func markInlineContentDirtyForLayoutSwift(
        _ relayoutChildren: WebCore.RelayoutChildren
    ) -> WebCore.RenderBlockFlow.InlineContentStatus {
        var contentNeedsNormalChildLayoutOnly: Bool?
        var hasInFlowBlockLevelElement = false
        var hasDirtyInFlowBlockLevelElement = false
        var hasSimpleOutOfFlowContentOnly = !hasLineIfEmptyForSwift()
        let hasSimpleStaticPositionByStyle = styleHasSimpleStaticPositionForInlineLevelOutOfFlowChildren()

        var walker = InlineSubtreeWalker(self)
        while !walker.atEnd {
            guard let renderer = walker.current else {
                walker.advance()
                continue
            }
            let box = renderer.asRenderBox()
            let isInFlowBlockLevelElement =
                (box?.isBlockLevelBox() ?? false) && (box.map { ($0 as WebCore.RenderObject).isInFlow() } ?? false)
            hasInFlowBlockLevelElement = hasInFlowBlockLevelElement || isInFlowBlockLevelElement
            hasDirtyInFlowBlockLevelElement =
                hasDirtyInFlowBlockLevelElement || (isInFlowBlockLevelElement && (box?.needsLayout() ?? false))

            let excluded = renderer.isExcludedFromNormalLayout()
            let childNeedsLayout =
                !excluded
                && (relayoutChildren == .Yes || ((box?.hasRelativeDimensions() ?? false) && !(box?.isBlockLevelBox() ?? false)))
            let childNeedsIntrinsicWidthComputation =
                !excluded
                && relayoutChildren == .Yes
                && (box?.shouldInvalidateContentWidths() ?? false)

            if childNeedsLayout {
                renderer.setNeedsLayoutOnlyThis()
            }
            if childNeedsIntrinsicWidthComputation {
                renderer.invalidateContentLogicalWidthsOnlyThis()
            }
            // We've already clamped this flex container at a previous flex item.
            if let element = renderer.asRenderElement(), element.isForceHiddenByLineClamp() {
                clearElementForcedHiddenByLineClamp(element)
            }

            if (renderer as WebCore.RenderObject).isOutOfFlowPositioned(), let box {
                renderer.containingBlock()?.addOutOfFlowBox(box)
                // We've already clamped this flex container at a previous flex item.
                if box.styleHasParentRelativeHeightOrTopForSimpleOutOfFlow() {
                    hasSimpleOutOfFlowContentOnly = false
                }
                if hasSimpleOutOfFlowContentOnly && box.styleOriginalDisplayIsInlineType() {
                    hasSimpleOutOfFlowContentOnly = hasSimpleStaticPositionByStyle
                }
            } else {
                hasSimpleOutOfFlowContentOnly = false
            }

            if !renderer.needsLayout() && !renderer.hasInvalidContentLogicalWidths() {
                walker.advance()
                continue
            }

            if let renderText = renderer.asRenderText() {
                setFullRepaintOnParentInlineBoxLayerIfNeeded(renderText)
            }

            if let inlineLevelBox = box {
                // In order to really trigger full repaint, the block container has to have the self layout flag set.
                // Without having it set, repaint after layout logic (see RenderElement::repaintAfterLayoutIfNeeded) only issues repaint on the diff of
                // before/after repaint bounds. It results in incorrect repaint when the inline content changes (new text) and expands the same time.
                // (it only affects shrink-to-fit type of containers).
                // FIXME: We have the exact damaged rect here, should be able to issue repaint on both inline and block directions.
                let shouldTriggerFullLayout =
                    inlineLevelBox.isInline()
                    && (inlineLevelBox.needsSimplifiedNormalFlowLayout() || inlineLevelBox.normalChildNeedsLayout()
                        || inlineLevelBox.outOfFlowChildNeedsLayout())
                    && hasInlineLayout()
                if shouldTriggerFullLayout {
                    notifyInlineLayoutBoxContentWillChange(inlineLevelBox)
                    contentNeedsNormalChildLayoutOnly = false
                }
            }

            // In order to really trigger full repaint, the block container has to have the self layout flag set.
            // Without having it set, repaint after layout logic (see RenderElement::repaintAfterLayoutIfNeeded) only issues repaint on the diff of
            if renderer.needsLayout() {
                contentNeedsNormalChildLayoutOnly =
                    (contentNeedsNormalChildLayoutOnly ?? true) && renderer.needsNormalChildOrSimplifiedLayoutOnly()
            }

            if renderer.isRenderLineBreak() || renderer.isRenderText() || (renderer as WebCore.RenderObject).isInlineBox() {
                renderer.clearNeedsLayout()
            }

            notifyAXTextRunsChangedIfEnabled(renderer)
            walker.advance()
        }

        let onlyBlockResult: Int8 = {
            guard hasInFlowBlockLevelElement, let value = contentNeedsNormalChildLayoutOnly else {
                return -1
            }
            return value ? 1 : 0
        }()
        return WebCore.RenderBlockFlow.makeInlineContentStatus(
            hasSimpleOutOfFlowContentOnly,
            hasDirtyInFlowBlockLevelElement,
            onlyBlockResult >= 0,
            onlyBlockResult > 0
        )
    }

    fileprivate func updateLineClampStateAndLogicalHeightAfterLayoutSwift() -> WebCore.LayoutUnit? {
        if !layoutStateHasLegacyLineClamp() || (self as WebCore.RenderObject).isFloatingOrOutOfFlowPositioned() {
            return nil
        }
        return updateLegacyLineClampAfterInlineLayout().value
    }

    fileprivate func updateRepaintTopAndBottomAfterLayoutSwift(
        _ relayoutChildren: WebCore.RelayoutChildren,
        _ hasPartialRepaintRect: Bool,
        _ partialRepaintRect: WebCore.LayoutRect,
        _ oldContentTopAndBottom: WebCore.RenderBlockFlow.FloatPair,
        _ repaintLogicalTop: inout WebCore.LayoutUnit,
        _ repaintLogicalBottom: inout WebCore.LayoutUnit
    ) {
        let isFullLayout = selfNeedsLayout() || relayoutChildren == .Yes
        if isFullLayout {
            if !selfNeedsLayout() {
                // Pass empty rect as partialRepaintRect because child blocks issue their own repaints if needed.
                setNeedsLayoutOnlyThis()
            }
            // Pass empty rect as partialRepaintRect because child blocks issue their own repaints if needed.
            repaintLogicalTop = WebCore.LayoutUnit()
            repaintLogicalBottom = WebCore.LayoutUnit()
            return
        }

        if hasPartialRepaintRect {
            repaintLogicalTop = partialRepaintRect.y()
            repaintLogicalBottom = partialRepaintRect.maxY()
            return
        }

        let contentTopAndBottom = inlineContentTopAndBottomIncludingInkOverflowSwift()
        let damageTop = min(oldContentTopAndBottom.first, contentTopAndBottom.first)
        let damageBottom = max(oldContentTopAndBottom.second, contentTopAndBottom.second)

        repaintLogicalTop = minLayoutUnit(WebCore.LayoutUnit.fromFloatFloor(damageTop), borderAndPaddingBefore())
        repaintLogicalBottom = maxLayoutUnit(WebCore.LayoutUnit.fromFloatCeil(damageBottom), logicalHeight())
    }

    fileprivate func layoutInlineContentSwift(
        _ relayoutChildren: WebCore.RelayoutChildren,
        _ previousHeight: WebCore.LayoutUnit,
        _ repaintLogicalTop: inout WebCore.LayoutUnit,
        _ repaintLogicalBottom: inout WebCore.LayoutUnit
    ) {
        let inlineContentStatus = markInlineContentDirtyForLayoutSwift(relayoutChildren)
        if inlineContentStatus.hasSimpleOutOfFlowContentOnly {
            clearInlineLayout()
            setStaticPositionsForSimpleOutOfFlowContentSwift()
            setLogicalHeight(borderAndPaddingLogicalHeight() + scrollbarLogicalHeight())
            return
        }

        let oldContentTopAndBottom = inlineContentTopAndBottomIncludingInkOverflowSwift()
        clearPreviousInlineLayoutContentTopAndBottom()

        if inlineContentStatusOnlyBlockContentNeedsLayout(inlineContentStatus) == true {
            var marginInfo = computeMarginInfoSwift(.No)
            if layoutSimpleBlockContentInInlineSwift(&marginInfo) {
                setLogicalHeight(previousHeight)
                _ = handleAfterSideOfBlockSwift(&marginInfo, previousHeight - (borderAndPaddingLogicalHeight() + scrollbarLogicalHeight()))
                // We have nothing but out-of-flow boxes so we don't need to run the actual line layout.
                // Instead, we can just set the static positions to the point where all these boxes would end up.
                // This is a common case when using transforms to animate positioned boxes.
                updateRepaintTopAndBottomAfterLayoutSwift(
                    relayoutChildren,
                    true,
                    WebCore.LayoutRect(),
                    oldContentTopAndBottom,
                    &repaintLogicalTop,
                    &repaintLogicalBottom
                )
                return
            }
        }

        assert(containingBlock() != nil || isRenderView())
        let containingWidth = containingBlock() != nil ? containingBlockLogicalWidthForContentForSwift() : WebCore.LayoutUnit()
        var marginInfo = computeMarginInfoSwift(.No)
        let forceFullLayout = relayoutChildren == .Yes || inlineContentStatus.hasDirtyInFlowBlockLevelElement
        let layoutResult = runInlineLayout(containingWidth, marginInfo, forceFullLayout)
        marginInfo = layoutResult.marginInfo

        let contentBoxHeight: WebCore.LayoutUnit = {
            if let clampedContentHeight = updateLineClampStateAndLogicalHeightAfterLayoutSwift() {
                return clampedContentHeight
            }
            if hasContentfulInlineOrBlockLineSwift() {
                return inlineLayoutContentLogicalHeight()
            }
            if hasLineIfEmptyForSwift() {
                return lineHeightForSwift()
            }
            return WebCore.LayoutUnit()
        }()
        let borderBoxLogicalHeight = handleAfterSideOfBlockSwift(&marginInfo, contentBoxHeight)
        setLogicalHeight(borderBoxLogicalHeight)
        updateRepaintTopAndBottomAfterLayoutSwift(
            relayoutChildren,
            layoutResult.hasPartialRepaintRect,
            layoutResult.partialRepaintRect,
            oldContentTopAndBottom,
            &repaintLogicalTop,
            &repaintLogicalBottom
        )

        notifyAXLaidOutInlineContent()
    }

    fileprivate func setStaticPositionsForSimpleOutOfFlowContentSwift() {
        assert(childrenInline())
        // We disallow resizing for text input fields and textarea to address <rdar://problem/5792987> and <rdar://problem/8021123>
        let staticPosition = WebCore.LayoutPoint(borderAndPaddingStart(), borderAndPaddingBefore())

        var walker = InlineSubtreeWalker(self)
        while !walker.atEnd {
            if let renderer = walker.current?.asRenderBox(), let layer = renderer.layer() {
                assert((renderer as WebCore.RenderObject).isOutOfFlowPositioned())
                let previousStaticPosition = WebCore.LayoutPoint(layer.staticInlinePosition(), layer.staticBlockPosition())
                let delta = staticPosition - previousStaticPosition
                let hasStaticInlinePositioning = renderer.styleHasStaticInlinePosition(isHorizontalWritingMode())

                layer.setStaticInlinePosition(staticPosition.x())
                layer.setStaticBlockPosition(staticPosition.y())

                if !delta.isZero() && hasStaticInlinePositioning {
                    renderer.setChildNeedsLayoutOnlyThis()
                }
            }
            walker.advance()
        }
    }

    fileprivate func computeInlineIntrinsicLogicalWidthsSwift() -> WebCore.RenderBlockFlow.LayoutUnitPair {
        assert(!shouldApplyInlineSizeContainment())

        if firstChild() == nil {
            return makeLayoutUnitPair(WebCore.LayoutUnit(), WebCore.LayoutUnit())
        }

        computeAndSetLineLayoutPath()
        let intrinsicLogicalWidths = computeInlineLayoutIntrinsicWidthConstraints()

        var walker = InlineSubtreeWalker(self)
        while !walker.atEnd {
            if let renderer = walker.current {
                if !(renderer as WebCore.RenderObject).isOutOfFlowPositioned() && !renderer.isOutsideListMarker() {
                    // namespace WebCore
                    renderer.clearContentLogicalWidthsInvalidation()
                }
            }
            walker.advance()
        }
        return intrinsicLogicalWidths
    }
}

// MARK: - @cxx @implementation Entry Points (Inline, Baselines, Selection, Hit Testing, Text Autosizing)

extension WebCore.RenderBlockFlow {
    @cxx
    @implementation
    internal func addOverflowFromInlineChildren() {
        addOverflowFromInlineChildrenSwift()
    }

    @cxx
    @implementation
    internal func addOverflowFromInFlowChildrenBody(_ recomputeFloats: Bool, _ marginsExtendX: Bool, _ marginsExtendY: Bool) {
        addOverflowFromInFlowChildrenSwift(recomputeFloats, marginsExtendX, marginsExtendY)
    }

    @cxx
    @implementation
    internal func firstLineBaselineBody() -> WebCore.RenderBlockFlow.OptionalLayoutUnit {
        optionalLayoutUnit(firstLineBaselineSwift())
    }

    @cxx
    @implementation
    internal func lastLineBaselineBody() -> WebCore.RenderBlockFlow.OptionalLayoutUnit {
        optionalLayoutUnit(lastLineBaselineSwift())
    }

    @cxx
    @implementation
    internal func adjustEnclosingTopForPrecedingBlock(_ top: WebCore.LayoutUnit) -> WebCore.LayoutUnit {
        adjustEnclosingTopForPrecedingBlockSwift(top)
    }

    @cxx
    @implementation
    internal func setMultiColumnFlow(_ fragmentedFlow: WebCore.RenderMultiColumnFlow) {
        setMultiColumnFlowSwift(fragmentedFlow)
    }

    @cxx
    @implementation
    internal func clearMultiColumnFlow() {
        clearMultiColumnFlowSwift()
    }

    @cxx
    @implementation
    internal func lineCount() -> Int32 {
        lineCountSwift()
    }

    @cxx
    @implementation
    internal func containsNonZeroBidiLevel() -> Bool {
        containsNonZeroBidiLevelSwift()
    }

    /// C++ `RenderBlockFlow::hasContentfulInlineOrBlockLine` implementation.
    @cxx
    @implementation
    internal func hasContentfulInlineOrBlockLine() -> Bool {
        hasContentfulInlineOrBlockLineSwift()
    }

    /// C++ `RenderBlockFlow::hasContentfulInlineLine` implementation.
    @cxx
    @implementation
    internal func hasContentfulInlineLine() -> Bool {
        hasContentfulInlineLineSwift()
    }

    /// C++ `RenderBlockFlow::hasBlocksInInlineLayout` implementation.
    @cxx
    @implementation
    internal func hasBlocksInInlineLayout() -> Bool {
        hasBlocksInInlineLayoutSwift()
    }

    /// C++ `RenderBlockFlow::destroyLineLayout` implementation.
    @cxx
    @implementation
    internal func destroyLineLayout() {
        destroyLineLayoutSwift()
    }

    /// C++ `RenderBlockFlow::invalidateLineLayout` implementation.
    @cxx
    @implementation
    internal func invalidateLineLayout(_ invalidationReason: WebCore.RenderBlockFlow.InvalidationReason) {
        invalidateLineLayoutSwift(invalidationReason)
    }

    /// C++ `RenderBlockFlow::layoutSimpleBlockContentInInlineBody` implementation.
    @cxx
    @implementation
    internal func layoutSimpleBlockContentInInlineBody(
        _ marginInfo: WebCore.RenderBlockFlow.MarginInfo
    ) -> WebCore.RenderBlockFlow.BoolAndMarginInfo {
        var updatedMarginInfo = marginInfo
        let result = layoutSimpleBlockContentInInlineSwift(&updatedMarginInfo)
        return WebCore.RenderBlockFlow.BoolAndMarginInfo(value: result, marginInfo: updatedMarginInfo)
    }

    /// C++ `RenderBlockFlow::inlineContentTopAndBottomIncludingInkOverflow` implementation.
    @cxx
    @implementation
    internal func inlineContentTopAndBottomIncludingInkOverflow() -> WebCore.RenderBlockFlow.FloatPair {
        inlineContentTopAndBottomIncludingInkOverflowSwift()
    }

    /// C++ `RenderBlockFlow::markInlineContentDirtyForLayout` implementation.
    @cxx
    @implementation
    internal func markInlineContentDirtyForLayout(
        _ relayoutChildren: WebCore.RelayoutChildren
    ) -> WebCore.RenderBlockFlow.InlineContentStatus {
        markInlineContentDirtyForLayoutSwift(relayoutChildren)
    }

    /// C++ `RenderBlockFlow::updateLineClampStateAndLogicalHeightAfterLayout` implementation.
    @cxx
    @implementation
    internal func updateLineClampStateAndLogicalHeightAfterLayout() -> WebCore.RenderBlockFlow.OptionalLayoutUnit {
        optionalLayoutUnit(updateLineClampStateAndLogicalHeightAfterLayoutSwift())
    }

    /// C++ `RenderBlockFlow::updateRepaintTopAndBottomAfterLayoutBody` implementation.
    @cxx
    @implementation
    internal func updateRepaintTopAndBottomAfterLayoutBody(
        _ relayoutChildren: WebCore.RelayoutChildren,
        _ hasPartialRepaintRect: Bool,
        _ partialRepaintRect: WebCore.LayoutRect,
        _ oldContentTopAndBottom: WebCore.RenderBlockFlow.FloatPair
    ) -> WebCore.RenderBlockFlow.LayoutUnitPair {
        var top = WebCore.LayoutUnit()
        var bottom = WebCore.LayoutUnit()
        updateRepaintTopAndBottomAfterLayoutSwift(
            relayoutChildren,
            hasPartialRepaintRect,
            partialRepaintRect,
            oldContentTopAndBottom,
            &top,
            &bottom
        )
        return makeLayoutUnitPair(top, bottom)
    }

    /// C++ `RenderBlockFlow::layoutInlineContentBody` implementation.
    @cxx
    @implementation
    internal func layoutInlineContentBody(
        _ relayoutChildren: WebCore.RelayoutChildren,
        _ previousHeight: WebCore.LayoutUnit
    ) -> WebCore.RenderBlockFlow.LayoutUnitPair {
        var top = WebCore.LayoutUnit()
        var bottom = WebCore.LayoutUnit()
        layoutInlineContentSwift(relayoutChildren, previousHeight, &top, &bottom)
        return makeLayoutUnitPair(top, bottom)
    }

    /// C++ `RenderBlockFlow::setStaticPositionsForSimpleOutOfFlowContent` implementation.
    @cxx
    @implementation
    internal func setStaticPositionsForSimpleOutOfFlowContent() {
        setStaticPositionsForSimpleOutOfFlowContentSwift()
    }

    /// C++ `RenderBlockFlow::computeInlineIntrinsicLogicalWidths` implementation.
    @cxx
    @implementation
    internal func computeInlineIntrinsicLogicalWidths() -> WebCore.RenderBlockFlow.LayoutUnitPair {
        computeInlineIntrinsicLogicalWidthsSwift()
    }
}

// MARK: - Compact Packed Flags & Cross-Class Forwarding Helpers

extension WebCore.RenderBlockFlow {
    @inline(always)
    fileprivate func hasColumnStyleFlag(_ bit: UInt8) -> Bool { (columnStyleFlags() & (1 << bit)) != 0 }
    @inline(always)
    fileprivate func hasPaginationOrContextFlag(_ bit: UInt8) -> Bool { (paginationAndLayoutContextFlags() & (1 << bit)) != 0 }
    @inline(always)
    fileprivate func hasFloatingFlag(_ bit: UInt8) -> Bool { (floatingObjectsFlags() & (1 << bit)) != 0 }
    @inline(always)
    fileprivate func hasInlineFlag(_ bit: UInt16) -> Bool { (inlineLayoutFlags() & (1 << bit)) != 0 }

    @inline(always)
    fileprivate func styleAlignContentIsNormal() -> Bool { resolvedAlignContentInfo().isNormal }
    @inline(always)
    fileprivate func styleColumnCountIsAuto() -> Bool { hasColumnStyleFlag(0) }
    @inline(always)
    fileprivate func styleColumnGapIsNormal() -> Bool { hasColumnStyleFlag(1) }
    @inline(always)
    fileprivate func styleColumnProgressionIsNormal() -> Bool { hasColumnStyleFlag(2) }
    @inline(always)
    fileprivate func styleColumnProgressionIsReverse() -> Bool { hasColumnStyleFlag(3) }
    @inline(always)
    fileprivate func styleColumnWidthIsAuto() -> Bool { hasColumnStyleFlag(4) }
    @inline(always)
    fileprivate func styleHasInlineColumnAxis() -> Bool { hasColumnStyleFlag(5) }
    @inline(always)
    fileprivate func styleIsBlockRubyOrRubyText() -> Bool {
        let d = self[.Style].display().value
        return d == .BlockRuby || d == .RubyText
    }
    @inline(always)
    fileprivate func styleLineAlignIsNone() -> Bool { self[.Style].lineAlign() == .None }
    @inline(always)
    fileprivate func styleLogicalHeightIsAuto() -> Bool { self[.Style].logicalHeight().isAuto() }
    @inline(always)
    fileprivate func styleOverflowYIsPaged() -> Bool {
        let oy = self[.Style].overflowY()
        return oy == .PagedX || oy == .PagedY
    }
    @inline(always)
    fileprivate func styleScrollbarGutterIsStableBothEdges() -> Bool {
        (self as WebCore.RenderBox).styleScrollbarGutter().isStableBothEdges()
    }
    @inline(always)
    fileprivate func styleSpecifiesColumns() -> Bool { hasColumnStyleFlag(6) }
    @inline(always)
    fileprivate func styleTextAlignIsWebKitCenter() -> Bool { self[.Style].textAlign() == .WebKitCenter }
    @inline(always)
    fileprivate func styleIsSkippedRootOrSkippedContent() -> Bool {
        isSkippedContentRootForSwift() || (self as WebCore.RenderObject).isSkippedContent()
    }
    @inline(always)
    fileprivate func usedVisibilityIsVisible() -> Bool {
        if (self as WebCore.RenderElement).isForceHiddenByLineClamp() || self[.Style].isForceHidden() {
            return false
        }
        return self[.Style].visibility() == .Visible
    }
    @inline(always)
    fileprivate func lineClampShouldDiscardOverflow() -> Bool { shouldDiscardOverflowForLineClamp() }
    @inline(always)
    fileprivate func documentInQuirksMode() -> Bool { (self as WebCore.RenderObject).document().inQuirksMode() }
    @inline(always)
    fileprivate func documentIsPaginated() -> Bool { (self as WebCore.RenderObject).document().paginated() }
    @inline(always)
    fileprivate func frameViewIsPaginated() -> Bool { hasPaginationOrContextFlag(0) }
    @inline(always)
    fileprivate func isAppleBooksForColumns() -> Bool { isAppleBooksOrMailPaginationQuirk(false) }
    @inline(always)
    fileprivate func isRenderMathMLBlockForColumns() -> Bool { (self as WebCore.RenderObject).isRenderMathMLBlock() }
    @inline(always)
    fileprivate func isInRenderTreeLayout() -> Bool { hasPaginationOrContextFlag(1) }
    @inline(always)
    fileprivate func appleMailPaginationQuirkApplies() -> Bool { isAppleBooksOrMailPaginationQuirk(true) }
    @inline(always)
    fileprivate func layoutContextHasRenderersWithNamedPage() -> Bool { hasPaginationOrContextFlag(2) }
    @inline(always)
    fileprivate func layoutStateDidTrimEndAtClampPoint() -> Bool { hasPaginationOrContextFlag(3) }
    @inline(always)
    fileprivate func layoutStateHasLegacyLineClamp() -> Bool { hasPaginationOrContextFlag(4) }
    @inline(always)
    fileprivate func layoutStateIsPaginated() -> Bool { (self as WebCore.RenderBlock).layoutStateInfo().isPaginated }
    @inline(always)
    fileprivate func layoutStateMarginTrimBlockStart() -> Bool { hasPaginationOrContextFlag(5) }
    @inline(always)
    fileprivate func layoutStateNeedsBlockDirectionLocationSetBeforeLayout() -> Bool {
        (self as WebCore.RenderBlock).layoutStateInfo().needsBlockDirectionLocationSetBeforeLayout
    }
    @inline(always)
    fileprivate func layoutStatePageLogicalHeightChanged() -> Bool {
        (self as WebCore.RenderBlock).layoutStateInfo().pageLogicalHeightChanged
    }
    @inline(always)
    fileprivate func hasNonZeroLayoutStatePageLogicalHeight() -> Bool {
        (self as WebCore.RenderBlock).layoutStateInfo().pageLogicalHeight.rawValue() != 0
    }
    @inline(always)
    fileprivate func enclosingLayerHasVisibleContent() -> Bool {
        (self as WebCore.RenderObject).enclosingLayer()?.hasVisibleContent() ?? false
    }
    @inline(always)
    fileprivate func hasFloatingObjects() -> Bool { hasFloatingFlag(0) }
    @inline(always)
    fileprivate func hasLeftFloatingObjects() -> Bool { hasFloatingFlag(1) }
    @inline(always)
    fileprivate func hasRightFloatingObjects() -> Bool { hasFloatingFlag(2) }
    @inline(always)
    fileprivate func hasKeptPlacedFloats() -> Bool { hasFloatingFlag(3) }
    @inline(always)
    fileprivate func hasInlineLayout() -> Bool { hasInlineFlag(0) }
    @inline(always)
    fileprivate func inlineLayoutHasContent() -> Bool { hasInlineFlag(1) }
    @inline(always)
    fileprivate func inlineLayoutHasBlocks() -> Bool { hasInlineFlag(2) }
    @inline(always)
    fileprivate func inlineLayoutHasContentfulInlineLine() -> Bool { hasInlineFlag(3) }
    @inline(always)
    fileprivate func inlineLayoutHasContentfulInlineOrBlockLine() -> Bool { hasInlineFlag(4) }
    @inline(always)
    fileprivate func inlineLayoutIsSelfCollapsingContent() -> Bool { hasInlineFlag(5) }
    @inline(always)
    fileprivate func inlineLayoutContainsNonZeroBidiLevel() -> Bool { hasBidiLineBox() }
    @inline(always)
    fileprivate func inlineLayoutContentFitsWithinMaximumLines() -> Bool { hasInlineFlag(6) }
    @inline(always)
    fileprivate func hasPreviousInlineLayoutContentTopAndBottom() -> Bool { hasInlineFlag(7) }
    @inline(always)
    fileprivate func hasEllipsisInBlockDirectionOnLastFormattedLine() -> Bool { hasInlineFlag(8) }
    @inline(always)
    fileprivate func isSkippedContentRootForLayout() -> Bool {
        WebCore.RenderBlock.isSkippedContentRootForLayout(self as WebCore.RenderBox)
    }
    @inline(always)
    fileprivate func shouldResetMinimumWidthForHorizontalMarquee() -> Bool { hasHorizontalMarquee() }
    @inline(always)
    fileprivate func styleHasSimpleStaticPositionForInlineLevelOutOfFlowChildren() -> Bool { hasSimpleOOFChildLayout() }

    @inline(always)
    fileprivate func childMarginStartIsAutoForWritingMode(_ child: WebCore.RenderBox) -> Bool {
        WebCore.RenderBlockFlow.childMarginStartIsAutoForWritingMode(self, child)
    }
    @inline(always)
    fileprivate func childMarginEndIsAutoForWritingMode(_ child: WebCore.RenderBox) -> Bool {
        WebCore.RenderBlockFlow.childMarginEndIsAutoForWritingMode(self, child)
    }
    @inline(always)
    fileprivate static func hasMarginBeforeQuirkForChild(_ child: WebCore.RenderBox) -> Bool {
        WebCore.RenderBlock.styleMarginBeforeHasQuirk(child)
    }
    @inline(always)
    fileprivate static func hasMarginAfterQuirkForChild(_ child: WebCore.RenderBox) -> Bool {
        WebCore.RenderBlock.styleMarginAfterHasQuirk(child)
    }
    @inline(always)
    fileprivate func hasMarginBeforeQuirkForChild(_ child: WebCore.RenderBox) -> Bool {
        WebCore.RenderBlock.styleMarginBeforeHasQuirk(child)
    }
    @inline(always)
    fileprivate func hasMarginAfterQuirkForChild(_ child: WebCore.RenderBox) -> Bool {
        WebCore.RenderBlock.styleMarginAfterHasQuirk(child)
    }
    @inline(always)
    fileprivate func isInsideLineClampContainer(_ obj: WebCore.RenderObject) -> Bool {
        WebCore.RenderBlockFlow.isInsideLineClampContainer(obj)
    }
    @inline(always)
    fileprivate func marginBeforeForWritingMode() -> WebCore.LayoutUnit {
        (self as WebCore.RenderBox).marginBefore((self as WebCore.RenderObject).writingMode())
    }
    @inline(always)
    fileprivate func marginAfterForWritingMode() -> WebCore.LayoutUnit {
        (self as WebCore.RenderBox).marginAfter((self as WebCore.RenderObject).writingMode())
    }
    @inline(always)
    fileprivate func inlineContentStatusOnlyBlockContentNeedsLayout(_ status: WebCore.RenderBlockFlow.InlineContentStatus) -> Bool? {
        status.onlyBlockContentNeedsLayout.value
    }
    @inline(always)
    fileprivate static func isSameObject(_ a: WebCore.RenderObject?, _ b: WebCore.RenderObject?) -> Bool {
        WebCore.RenderObject.isSameRenderer(a, b)
    }
    @inline(always)
    fileprivate static func isSameBlockFlow(_ a: WebCore.RenderBlockFlow?, _ b: WebCore.RenderBlockFlow?) -> Bool {
        WebCore.RenderObject.isSameRenderer(a, b)
    }
    @inline(always)
    fileprivate static func isSameFragmentContainer(_ a: WebCore.RenderFragmentContainer?, _ b: WebCore.RenderFragmentContainer?) -> Bool {
        WebCore.RenderObject.isSameRenderer(a, b)
    }
    @inline(always)
    fileprivate static func usedClearForBoxSwift(_ box: WebCore.RenderBox) -> WebCore.UsedClear { WebCore.RenderBlock.usedClearForBox(box) }
    @inline(always)
    fileprivate static func usedFloatForBoxSwift(_ box: WebCore.RenderBox) -> WebCore.UsedFloat { WebCore.RenderBlock.usedFloatForBox(box) }
    @inline(always)
    fileprivate static func setExcludedFromNormalLayoutSwift(_ box: WebCore.RenderBox, _ excluded: Bool) {
        WebCore.RenderBlock.setExcludedFromNormalLayoutForSwift(box as WebCore.RenderObject, excluded)
    }
    @inline(always)
    fileprivate func hasOverflowForSwift() -> Bool { hasVisualOverflow() || hasLayoutOverflow() }
    @inline(always)
    fileprivate func styleTextAlignForSwift() -> WebCore.Style.TextAlign { self[.Style].textAlign() }
    @inline(always)
    fileprivate func styleHasPseudoElementType() -> Bool { self[.Style].pseudoElementType().hasValue }
    @inline(always)
    fileprivate func evaluateStyleColumnWidthOrZero() -> WebCore.LayoutUnit {
        evaluateStyleColumnWidthIfLength().value ?? WebCore.LayoutUnit()
    }
    @inline(always)
    fileprivate func clearFloatingObjectsInSkippedContent() { clearFloatingObjects() }
    @inline(always)
    fileprivate func addLayoutDelta(_ s: WebCore.LayoutSize) { (self as WebCore.RenderBlock).addLayoutDeltaToContext(s) }
    @inline(always)
    fileprivate func layoutDeltaMatches(_ s: WebCore.LayoutSize) -> Bool { layoutDelta() == s }
    @inline(always)
    fileprivate func layoutStatePageLogicalOffset(_ top: WebCore.LayoutUnit) -> WebCore.LayoutUnit {
        (self as WebCore.RenderBlock).layoutStatePageLogicalOffsetForSelf(top)
    }
    @inline(always)
    fileprivate func layoutStatePageLogicalHeight() -> WebCore.LayoutUnit {
        (self as WebCore.RenderBlock).layoutStateInfo().pageLogicalHeight
    }
    @inline(always)
    fileprivate func layoutStateLayoutOffset() -> WebCore.LayoutSize {
        (self as WebCore.RenderBlock).layoutStateInfo().layoutOffset
    }
    @inline(always)
    fileprivate func layoutStatePageOffset() -> WebCore.LayoutSize {
        (self as WebCore.RenderBlock).layoutStateInfo().pageOffset
    }
    @inline(always)
    fileprivate func computeLogicalHeightExtentForPagination(_ top: WebCore.LayoutUnit, _ h: WebCore.LayoutUnit) -> WebCore.LayoutUnit {
        (self as WebCore.RenderBox).computeLogicalHeight(h, top).extent
    }
    @inline(always)
    fileprivate func repaintRectangleForSwift(_ r: WebCore.LayoutRect) {
        (self as WebCore.RenderObject).repaintRectangleBoolSwift(r, true)
    }
    @inline(always)
    fileprivate func setNeedsLayoutForSwift() {
        (self as WebCore.RenderObject).setNeedsLayout(.ContainingBlockChain)
    }
    @inline(always)
    fileprivate func clearNeedsLayoutHadSkippedLayout() {
        (self as WebCore.RenderElement).clearNeedsLayoutForSkippedContent()
    }
    @inline(always)
    fileprivate func explicitIntrinsicInnerLogicalWidthForSwift() -> WebCore.RenderBlockFlow.OptionalLayoutUnit {
        (self as WebCore.RenderBox).explicitIntrinsicInnerLogicalWidth()
    }
    @inline(always)
    fileprivate func computeBlockIntrinsicLogicalWidthsForSwift() -> WebCore.RenderBlockFlow.LayoutUnitPair {
        (self as WebCore.RenderBlock).computeBlockIntrinsicLogicalWidthsImpl()
    }
    @inline(always)
    fileprivate func simplifiedNormalFlowLayoutBase() {
        (self as WebCore.RenderBlock).simplifiedNormalFlowLayoutImpl()
    }
    @inline(always)
    fileprivate func layoutExcludedChildrenBase(_ rc: WebCore.RelayoutChildren) {
        (self as WebCore.RenderBlock).layoutExcludedChildrenImpl(rc)
    }
    @inline(always)
    fileprivate func childrenPreventSelfCollapsingBase() -> Bool {
        (self as WebCore.RenderBlock).childrenPreventSelfCollapsingImpl()
    }
    @inline(always)
    fileprivate func computeInFlowOverflowBase(_ r: WebCore.LayoutRect, _ f: Bool, _ x: Bool, _ y: Bool) {
        var opts = WebCore.RenderBox.ComputeOverflowOptionSet()
        if f { opts.add(WebCore.RenderBox.ComputeOverflowOptionSet(.RecomputeFloats)) }
        if x { opts.add(WebCore.RenderBox.ComputeOverflowOptionSet(.MarginsExtendContentAreaX)) }
        if y { opts.add(WebCore.RenderBox.ComputeOverflowOptionSet(.MarginsExtendContentAreaY)) }
        (self as WebCore.RenderBlock).computeInFlowOverflowImpl(r, opts)
    }
    @inline(always)
    fileprivate func setRareMarginBeforeValues(_ p: WebCore.LayoutUnit, _ n: WebCore.LayoutUnit) { setRareMarginValues(true, p, n) }
    @inline(always)
    fileprivate func setRareMarginAfterValues(_ p: WebCore.LayoutUnit, _ n: WebCore.LayoutUnit) { setRareMarginValues(false, p, n) }
    @inline(always)
    fileprivate func floatingObjectsLogicalLeftOffsetForPositioningFloat(
        _ fixed: WebCore.LayoutUnit,
        _ top: WebCore.LayoutUnit,
        _ hr: WebCore.RenderBlockFlow.OptionalLayoutUnit
    ) -> WebCore.RenderBlockFlow.FloatPositioningOffsetResult {
        floatingObjectsLogicalOffsetForPositioningFloat(true, fixed, top, hr)
    }
    @inline(always)
    fileprivate func floatingObjectsLogicalRightOffsetForPositioningFloat(
        _ fixed: WebCore.LayoutUnit,
        _ top: WebCore.LayoutUnit,
        _ hr: WebCore.RenderBlockFlow.OptionalLayoutUnit
    ) -> WebCore.RenderBlockFlow.FloatPositioningOffsetResult {
        floatingObjectsLogicalOffsetForPositioningFloat(false, fixed, top, hr)
    }
    @inline(always)
    fileprivate func floatingObjectsLogicalLeftOffset(
        _ fixed: WebCore.LayoutUnit,
        _ top: WebCore.LayoutUnit,
        _ h: WebCore.LayoutUnit
    ) -> WebCore.LayoutUnit {
        floatingObjectsLogicalOffset(true, fixed, top, h)
    }
    @inline(always)
    fileprivate func floatingObjectsLogicalRightOffset(
        _ fixed: WebCore.LayoutUnit,
        _ top: WebCore.LayoutUnit,
        _ h: WebCore.LayoutUnit
    ) -> WebCore.LayoutUnit {
        floatingObjectsLogicalOffset(false, fixed, top, h)
    }
    @inline(always)
    fileprivate func lineHeightForEmptyContentFirstLine() -> Float { lineHeightForEmptyContent(true) }
    @inline(always)
    fileprivate func lineHeightForEmptyContentOwnStyle() -> Float { lineHeightForEmptyContent(false) }
    @inline(always)
    fileprivate static func toRenderBlockFlow(_ o: WebCore.RenderObject) -> WebCore.RenderBlockFlow? { o.asRenderBlockFlow() }
    @inline(always)
    fileprivate static func toRenderText(_ o: WebCore.RenderObject) -> WebCore.RenderText? { o.asRenderText() }
    @inline(always)
    fileprivate static func intModForSwift(_ a: WebCore.LayoutUnit, _ b: WebCore.LayoutUnit) -> WebCore.LayoutUnit {
        WebCore.LayoutUnit.fromRawValue(a.rawValue() % b.rawValue())
    }
    @inline(always)
    fileprivate static func emptyAtomStringForSwift() -> WTF.AtomString { WTF.AtomString() }
    @inline(always)
    fileprivate static func makeInlineContentStatus(
        _ a: Bool,
        _ b: Bool,
        _ hasOnly: Bool,
        _ onlyVal: Bool
    ) -> WebCore.RenderBlockFlow.InlineContentStatus {
        WebCore.RenderBlockFlow.InlineContentStatus(
            hasSimpleOutOfFlowContentOnly: a,
            hasDirtyInFlowBlockLevelElement: b,
            onlyBlockContentNeedsLayout: hasOnly
                ? WebCore.RenderBlockFlow.OptionalBool(onlyVal)
                : WebCore.RenderBlockFlow.OptionalBool()
        )
    }
}

extension WebCore.RenderObject {
    @inline(always)
    fileprivate func asRenderFragmentedFlow() -> WebCore.RenderFragmentedFlow? { WebCore.RenderBlockFlow.toRenderFragmentedFlow(self) }
    @inline(always)
    fileprivate func containerForSwift() -> WebCore.RenderElement? { container() }
    @inline(always)
    fileprivate func viewForSwift() -> WebCore.RenderView? { view() }
    @inline(always)
    fileprivate func setNeedsLayoutOnlyThis() { setNeedsLayout(.OnlyThis) }
    @inline(always)
    fileprivate func setChildNeedsLayoutOnlyThis() { asRenderElement()?.setChildNeedsLayout(.OnlyThis) }
    @inline(always)
    fileprivate func setChildNeedsLayoutForMarking(_ onlyThis: Bool) {
        asRenderElement()?.setChildNeedsLayout(onlyThis ? .OnlyThis : .ContainingBlockChain)
    }
    @inline(always)
    fileprivate func invalidateContentLogicalWidthsOnlyThis() { invalidateContentLogicalWidths(.OnlyThis) }
    @inline(always)
    fileprivate func styleHasStaticBlockPosition(_ isHorizontal: Bool) -> Bool {
        WebCore.RenderBlock.styleHasStaticPosition(self, true, isHorizontal)
    }
    @inline(always)
    fileprivate func styleHasStaticInlinePosition(_ isHorizontal: Bool) -> Bool {
        WebCore.RenderBlock.styleHasStaticPosition(self, false, isHorizontal)
    }
    @inline(always)
    fileprivate func wasSkippedDuringLastLayoutDueToContentVisibilityForSwift() -> WebCore.RenderBlockFlow.OptionalBool {
        wasSkippedDuringLastLayoutDueToContentVisibility()
    }
    @inline(always)
    fileprivate func stylePageNameValue() -> WebCore.RenderBlockFlow.OptionalAtomString { WebCore.RenderBlockFlow.stylePageNameValue(self) }
    @inline(always)
    fileprivate func styleBreakAfterAlwaysPageBreak() -> Bool {
        let b = self[.Style].breakAfter()
        return b == .Page || b == .LeftPage || b == .RightPage || b == .RectoPage || b == .VersoPage
    }
    @inline(always)
    fileprivate func styleBreakAfterIsColumn() -> Bool { self[.Style].breakAfter() == .Column }
    @inline(always)
    fileprivate func styleBreakBeforeAlwaysPageBreak() -> Bool {
        let b = self[.Style].breakBefore()
        return b == .Page || b == .LeftPage || b == .RightPage || b == .RectoPage || b == .VersoPage
    }
    @inline(always)
    fileprivate func styleBreakBeforeIsColumn() -> Bool { self[.Style].breakBefore() == .Column }
    @inline(always)
    fileprivate func styleDisplayIsBlockType() -> Bool { self[.Style].display().isBlockType() }
    @inline(always)
    fileprivate func styleOriginalDisplayIsInlineType() -> Bool { self[.Style].originalDisplay().isInlineType() }
    @inline(always)
    fileprivate func styleAspectRatioHasRatio() -> Bool { asRenderBox()?.hasStyleAspectRatio() ?? false }
    @inline(always)
    fileprivate func styleHasParentRelativeHeightOrTopForSimpleOutOfFlow() -> Bool {
        WebCore.RenderBlockFlow.hasParentRelativeHeightOrTopForSimpleOOF(self)
    }
    @inline(always)
    fileprivate func isInitialLetterBox() -> Bool { WebCore.RenderBlockFlow.isInitialLetterBox(self) }
    @inline(always)
    fileprivate func elementIsInTopLayer() -> Bool { asRenderElement()?.element()?.isInTopLayer() ?? false }
}

extension WebCore.RenderBox {
    @inline(always)
    fileprivate func marginBeforeForOwnWritingMode() -> WebCore.LayoutUnit { marginBefore((self as WebCore.RenderObject).writingMode()) }
    @inline(always)
    fileprivate func marginAfterForOwnWritingMode() -> WebCore.LayoutUnit { marginAfter((self as WebCore.RenderObject).writingMode()) }
    @inline(always)
    fileprivate func initialLetterDropHeightDelta() -> Int32 { WebCore.RenderBlockFlow.initialLetterDropHeightDelta(self) }
    @inline(always)
    fileprivate func visualOverflowRectForPropagationForWritingMode(_ blockFlow: WebCore.RenderBlockFlow) -> WebCore.LayoutRect {
        visualOverflowRectForPropagation((blockFlow as WebCore.RenderObject).writingMode())
    }
    @inline(always)
    fileprivate func availableLogicalHeightForPercentageComputationForSwift() -> WebCore.RenderBlockFlow.OptionalLayoutUnit {
        if let block = (self as WebCore.RenderObject).asRenderBlock() {
            return block.availableLogicalHeightForPercentageComputationImpl()
        }
        return WebCore.RenderBlockFlow.OptionalLayoutUnit()
    }
}

extension WebCore.RenderBlock {
    @inline(always)
    fileprivate func blockStartRelativeToPhysicalRect(_ rect: WebCore.LayoutRect) -> WebCore.LayoutRect {
        (self as WebCore.RenderBox).blockStartRelativeToPhysicalLayoutRectSwift(rect)
    }
}

extension WebCore.RenderFragmentedFlow {
    @inline(always)
    fileprivate func addForcedFragmentBreakForSwift(
        _ block: WebCore.RenderBlockFlow,
        _ offset: WebCore.LayoutUnit,
        _ child: WebCore.RenderBox,
        _ isBefore: Bool
    ) -> WebCore.RenderBlockFlow.OptionalLayoutUnit {
        WebCore.RenderBlockFlow.addForcedFragmentBreakForSwift(self, block, offset, child, isBefore)
    }
    @inline(always)
    fileprivate func addFragmentsVisualOverflowForSwift(_ block: WebCore.RenderBlockFlow, _ rect: WebCore.LayoutRect) {
        WebCore.RenderBlockFlow.addFragmentsVisualOverflowForSwift(self, block, rect)
    }
    @inline(always)
    fileprivate func fragmentAtBlockOffsetForSwift(
        _ block: WebCore.RenderBlockFlow,
        _ offset: WebCore.LayoutUnit,
        _ extendLastFragment: Bool
    ) -> WebCore.RenderFragmentContainer? { WebCore.RenderBlockFlow.fragmentAtBlockOffsetForSwift(self, block, offset, extendLastFragment) }
    @inline(always)
    fileprivate func hasNextFragmentAfter(_ block: WebCore.RenderBlockFlow, _ fragment: WebCore.RenderFragmentContainer) -> Bool {
        WebCore.RenderBlockFlow.hasNextFragmentAfter(self, block, fragment)
    }
    @inline(always)
    fileprivate func invalidateFragmentsOnlyThis() { WebCore.RenderBlockFlow.invalidateFragmentsOnlyThis(self) }
    @inline(always)
    fileprivate func setPageBreakForSwift(
        _ block: WebCore.RenderBlockFlow,
        _ offset: WebCore.LayoutUnit,
        _ spaceShortage: WebCore.LayoutUnit
    ) { WebCore.RenderBlockFlow.setPageBreakForSwift(self, block, offset, spaceShortage) }
    @inline(always)
    fileprivate func updateMinimumPageHeightForSwift(
        _ block: WebCore.RenderBlockFlow,
        _ offset: WebCore.LayoutUnit,
        _ minHeight: WebCore.LayoutUnit
    ) { WebCore.RenderBlockFlow.updateMinimumPageHeightForSwift(self, block, offset, minHeight) }
    @inline(always)
    fileprivate func updateSpaceShortageForSizeContainmentForSwift(
        _ block: WebCore.RenderBlockFlow,
        _ offset: WebCore.LayoutUnit,
        _ shortage: WebCore.LayoutUnit
    ) { WebCore.RenderBlockFlow.updateSpaceShortageForSizeContainmentForSwift(self, block, offset, shortage) }
}

extension WebCore.RenderLayer {
    @inline(always)
    fileprivate func setRepaintStatusNeedsFullRepaint() { setRepaintStatus(.NeedsFullRepaint) }
}
