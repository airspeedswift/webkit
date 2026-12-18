// Copyright (C) 1999 Lars Knoll (knoll@kde.org)
//           (C) 1999 Antti Koivisto (koivisto@kde.org)
//           (C) 2005 Allan Sandfeld Jensen (kde@carewolf.com)
// Copyright (C) 2005-2025 Samuel Weinig (sam@webkit.org)
// Copyright (C) 2005-2026 Apple Inc. All rights reserved.
// Copyright (C) 2015-2019 Google Inc. All rights reserved.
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

@inline(always)
private func maxLayoutUnit(_ a: WebCore.LayoutUnit, _ b: WebCore.LayoutUnit) -> WebCore.LayoutUnit {
    a.rawValue() > b.rawValue() ? a : b
}

@inline(always)
private func minLayoutUnit(_ a: WebCore.LayoutUnit, _ b: WebCore.LayoutUnit) -> WebCore.LayoutUnit {
    a.rawValue() < b.rawValue() ? a : b
}

@inline(always)
private func inlineSizeFromAspectRatio(
    _ borderPaddingInlineSum: WebCore.LayoutUnit,
    _ borderPaddingBlockSum: WebCore.LayoutUnit,
    _ aspectRatioValue: Double,
    _ boxSizing: WebCore.BoxSizing,
    _ isAspectRatio: Bool,
    _ blockSize: WebCore.LayoutUnit,
    _ isRenderReplaced: Bool
) -> WebCore.LayoutUnit {
    if boxSizing == .BorderBox && isAspectRatio && !isRenderReplaced {
        return maxLayoutUnit(borderPaddingInlineSum, WebCore.LayoutUnit(blockSize.toDouble() * aspectRatioValue))
    }
    return WebCore.LayoutUnit((blockSize - borderPaddingBlockSum).toDouble() * aspectRatioValue) + borderPaddingInlineSum
}

@inline(always)
private func computeBlockSizeFromAspectRatio(
    _ borderPaddingInlineSum: WebCore.LayoutUnit,
    _ borderPaddingBlockSum: WebCore.LayoutUnit,
    _ aspectRatioValue: Double,
    _ boxSizing: WebCore.BoxSizing,
    _ isAspectRatio: Bool,
    _ inlineSize: WebCore.LayoutUnit,
    _ isRenderReplaced: Bool
) -> WebCore.LayoutUnit {
    if boxSizing == .BorderBox && isAspectRatio && !isRenderReplaced {
        return maxLayoutUnit(borderPaddingBlockSum, WebCore.LayoutUnit(inlineSize.toDouble() / aspectRatioValue))
    }
    return WebCore.LayoutUnit((inlineSize - borderPaddingInlineSum).toDouble() / aspectRatioValue) + borderPaddingBlockSum
}

@inline(always)
private func clampLayoutUnit(_ value: WebCore.LayoutUnit, _ low: WebCore.LayoutUnit, _ high: WebCore.LayoutUnit) -> WebCore.LayoutUnit {
    minLayoutUnit(maxLayoutUnit(value, low), high)
}

@inline(always)
private func toFloatRect(_ rect: WebCore.LayoutRect) -> WebCore.FloatRect {
    WebCore.FloatRect(rect.x().toFloat(), rect.y().toFloat(), rect.width().toFloat(), rect.height().toFloat())
}

@inline(always)
private func optionalLayoutUnit(_ value: WebCore.LayoutUnit?) -> WebCore.RenderBox.OptionalLayoutUnit {
    guard let value else {
        return .init()
    }
    return .init(value)
}

private enum CSSSizingKind {
    case preferred
    case minimum
    case maximum
    case flexBasis
}

extension WebCore.RenderBox {
    @inline(always)
    fileprivate static func evalPreferredSize(
        _ size: WebCore.Style.PreferredSize,
        _ ref: WebCore.LayoutUnit,
        _ zoom: WebCore.Style.ZoomFactor
    ) -> WebCore.LayoutUnit {
        evaluatePreferredSize(size, ref, zoom)
    }
    @inline(always)
    fileprivate static func evalMinimumSize(
        _ size: WebCore.Style.MinimumSize,
        _ ref: WebCore.LayoutUnit,
        _ zoom: WebCore.Style.ZoomFactor
    ) -> WebCore.LayoutUnit {
        evaluateMinimumSize(size, ref, zoom)
    }
    @inline(always)
    fileprivate static func evalMaximumSize(
        _ size: WebCore.Style.MaximumSize,
        _ ref: WebCore.LayoutUnit,
        _ zoom: WebCore.Style.ZoomFactor
    ) -> WebCore.LayoutUnit {
        evaluateMaximumSize(size, ref, zoom)
    }
    @inline(always)
    fileprivate static func evalFlexBasis(
        _ size: WebCore.Style.FlexBasis,
        _ ref: WebCore.LayoutUnit,
        _ zoom: WebCore.Style.ZoomFactor
    ) -> WebCore.LayoutUnit {
        evaluateFlexBasis(size, ref, zoom)
    }
    @inline(always)
    fileprivate static func evalPercentage(_ size: WebCore.RenderBox.NonnegativePercentage, _ ref: WebCore.LayoutUnit) -> WebCore.LayoutUnit
    {
        evaluatePercentage(size, ref)
    }
    @inline(always)
    fileprivate static func evalCalculation(
        _ size: WebCore.RenderBox.NonnegativeCalculation,
        _ ref: WebCore.LayoutUnit,
        _ zoom: WebCore.Style.ZoomFactor
    ) -> WebCore.LayoutUnit {
        evaluateCalculation(size, ref, zoom)
    }
    @inline(always)
    fileprivate static func evalCalcSize(
        _ size: WebCore.Style.UnevaluatedCalcSize,
        _ ref: WebCore.LayoutUnit,
        _ zoom: WebCore.Style.ZoomFactor
    ) -> WebCore.LayoutUnit {
        evaluateCalcSize(size, ref, zoom)
    }
    @inline(always)
    fileprivate static func preferredSizesEqual(_ a: WebCore.Style.PreferredSize, _ b: WebCore.Style.PreferredSize) -> Bool {
        arePreferredSizesEqual(a, b)
    }
    @inline(always)
    fileprivate func computeIntrinsicKeywordWidth(
        _ size: WebCore.Style.PreferredSize,
        _ availableWidth: WebCore.LayoutUnit,
        _ borderAndPadding: WebCore.LayoutUnit
    ) -> WebCore.LayoutUnit {
        computeIntrinsicSizingKeywordWidthInScope(size, availableWidth, borderAndPadding)
    }
    @inline(always)
    fileprivate func computeIntrinsicKeywordWidth(
        _ size: WebCore.Style.MinimumSize,
        _ availableWidth: WebCore.LayoutUnit,
        _ borderAndPadding: WebCore.LayoutUnit
    ) -> WebCore.LayoutUnit {
        computeIntrinsicSizingKeywordWidthInScope(size, availableWidth, borderAndPadding)
    }
    @inline(always)
    fileprivate func computeIntrinsicKeywordWidth(
        _ size: WebCore.Style.MaximumSize,
        _ availableWidth: WebCore.LayoutUnit,
        _ borderAndPadding: WebCore.LayoutUnit
    ) -> WebCore.LayoutUnit {
        computeIntrinsicSizingKeywordWidthInScope(size, availableWidth, borderAndPadding)
    }
    @inline(always)
    fileprivate func computeIntrinsicKeywordWidth(
        _ size: WebCore.Style.FlexBasis,
        _ availableWidth: WebCore.LayoutUnit,
        _ borderAndPadding: WebCore.LayoutUnit
    ) -> WebCore.LayoutUnit {
        computeIntrinsicSizingKeywordWidthInScope(size, availableWidth, borderAndPadding)
    }
    @inline(always)
    fileprivate func computeKeywordLogicalContentHeight(
        _ size: WebCore.Style.PreferredSize,
        _ intrinsicContentHeight: WebCore.RenderBox.OptionalLayoutUnit,
        _ borderAndPadding: WebCore.LayoutUnit
    ) -> WebCore.LayoutUnit? {
        computeSizingKeywordLogicalContentHeightUsing(size, intrinsicContentHeight, borderAndPadding).value
    }
    @inline(always)
    fileprivate func computeKeywordLogicalContentHeight(
        _ size: WebCore.Style.MinimumSize,
        _ intrinsicContentHeight: WebCore.RenderBox.OptionalLayoutUnit,
        _ borderAndPadding: WebCore.LayoutUnit
    ) -> WebCore.LayoutUnit? {
        computeSizingKeywordLogicalContentHeightUsing(size, intrinsicContentHeight, borderAndPadding).value
    }
    @inline(always)
    fileprivate func computeKeywordLogicalContentHeight(
        _ size: WebCore.Style.MaximumSize,
        _ intrinsicContentHeight: WebCore.RenderBox.OptionalLayoutUnit,
        _ borderAndPadding: WebCore.LayoutUnit
    ) -> WebCore.LayoutUnit? {
        computeSizingKeywordLogicalContentHeightUsing(size, intrinsicContentHeight, borderAndPadding).value
    }
    @inline(always)
    fileprivate func computeKeywordLogicalContentHeight(
        _ size: WebCore.Style.FlexBasis,
        _ intrinsicContentHeight: WebCore.RenderBox.OptionalLayoutUnit,
        _ borderAndPadding: WebCore.LayoutUnit
    ) -> WebCore.LayoutUnit? {
        computeSizingKeywordLogicalContentHeightUsing(size, intrinsicContentHeight, borderAndPadding).value
    }
}

private protocol PercentageHeightEvaluatable {
    func evaluatePercentageHeight(availableHeight: WebCore.LayoutUnit, zoom: WebCore.Style.ZoomFactor) -> WebCore.LayoutUnit
}

extension WebCore.Style.PreferredSize: PercentageHeightEvaluatable {
    fileprivate func evaluatePercentageHeight(availableHeight: WebCore.LayoutUnit, zoom: WebCore.Style.ZoomFactor) -> WebCore.LayoutUnit {
        WebCore.RenderBox.evalPreferredSize(self, availableHeight, zoom)
    }
}

extension WebCore.Style.MinimumSize: PercentageHeightEvaluatable {
    fileprivate func evaluatePercentageHeight(availableHeight: WebCore.LayoutUnit, zoom: WebCore.Style.ZoomFactor) -> WebCore.LayoutUnit {
        WebCore.RenderBox.evalMinimumSize(self, availableHeight, zoom)
    }
}

extension WebCore.Style.MaximumSize: PercentageHeightEvaluatable {
    fileprivate func evaluatePercentageHeight(availableHeight: WebCore.LayoutUnit, zoom: WebCore.Style.ZoomFactor) -> WebCore.LayoutUnit {
        WebCore.RenderBox.evalMaximumSize(self, availableHeight, zoom)
    }
}

extension WebCore.Style.FlexBasis: PercentageHeightEvaluatable {
    fileprivate func evaluatePercentageHeight(availableHeight: WebCore.LayoutUnit, zoom: WebCore.Style.ZoomFactor) -> WebCore.LayoutUnit {
        WebCore.RenderBox.evalFlexBasis(self, availableHeight, zoom)
    }
}

extension WebCore.RenderBox.NonnegativePercentage: PercentageHeightEvaluatable {
    fileprivate func evaluatePercentageHeight(availableHeight: WebCore.LayoutUnit, zoom _: WebCore.Style.ZoomFactor) -> WebCore.LayoutUnit {
        WebCore.RenderBox.evalPercentage(self, availableHeight)
    }
}

extension WebCore.RenderBox.NonnegativeCalculation: PercentageHeightEvaluatable {
    fileprivate func evaluatePercentageHeight(availableHeight: WebCore.LayoutUnit, zoom: WebCore.Style.ZoomFactor) -> WebCore.LayoutUnit {
        WebCore.RenderBox.evalCalculation(self, availableHeight, zoom)
    }
}

extension WebCore.Style.UnevaluatedCalcSize: PercentageHeightEvaluatable {
    fileprivate func evaluatePercentageHeight(availableHeight: WebCore.LayoutUnit, zoom: WebCore.Style.ZoomFactor) -> WebCore.LayoutUnit {
        WebCore.RenderBox.evalCalcSize(self, availableHeight, zoom)
    }
}

private protocol CSSSizingLength: PercentageHeightEvaluatable {
    static var sizingKind: CSSSizingKind { get }
    func isSpecified() -> Bool
    func isFixed() -> Bool
    func isPercent() -> Bool
    func isCalculated() -> Bool
    func isPercentOrCalculated() -> Bool
    func isCalcSize() -> Bool
    func calcSize() -> WebCore.Style.UnevaluatedCalcSize
    func isStretchFunction() -> Bool
    func isFitContentFunction() -> Bool
    func fitContentArgument() -> WebCore.RenderBox.NonnegativeLengthPercentage
    func isMinContent() -> Bool
    func isMaxContent() -> Bool
    func isFitContent() -> Bool
    func isStretch() -> Bool
    func isFillAvailable() -> Bool
    func isIntrinsicKeyword() -> Bool
    func isMinIntrinsic() -> Bool
    func isIntrinsic() -> Bool
    func isIntrinsicOrStretch() -> Bool
    func isAutoKeyword() -> Bool
    func tryFixedDimension() -> WebCore.RenderBox.NonnegativeLength?
    func computeIntrinsicWidthInScope(
        on box: WebCore.RenderBox,
        availableWidth: WebCore.LayoutUnit,
        borderAndPadding: WebCore.LayoutUnit
    ) -> WebCore.LayoutUnit
    func computeReplacedHeightIfApplicable(
        on replaced: WebCore.RenderReplaced,
        borderAndPaddingHeight: WebCore.LayoutUnit
    ) -> WebCore.LayoutUnit?
    func computePercentageHeightDispatch(on box: WebCore.RenderBox) -> WebCore.LayoutUnit?
    func computeSizingKeywordContentHeightDispatch(
        on box: WebCore.RenderBox,
        intrinsicContentHeight: WebCore.RenderBox.OptionalLayoutUnit,
        borderAndPadding: WebCore.LayoutUnit
    ) -> WebCore.LayoutUnit?
    func matchesPreferredLogicalHeight(_ other: WebCore.Style.PreferredSize) -> Bool
}

extension WebCore.Style.PreferredSize: CSSSizingLength {
    fileprivate static var sizingKind: CSSSizingKind { .preferred }
    fileprivate func isAutoKeyword() -> Bool { isAuto() }
    fileprivate func tryFixedDimension() -> WebCore.RenderBox.NonnegativeLength? { tryFixed().value }
    fileprivate func computeIntrinsicWidthInScope(
        on box: WebCore.RenderBox,
        availableWidth: WebCore.LayoutUnit,
        borderAndPadding: WebCore.LayoutUnit
    ) -> WebCore.LayoutUnit {
        box.computeIntrinsicKeywordWidth(self, availableWidth, borderAndPadding)
    }
    fileprivate func computeReplacedHeightIfApplicable(
        on _: WebCore.RenderReplaced,
        borderAndPaddingHeight _: WebCore.LayoutUnit
    ) -> WebCore.LayoutUnit? {
        nil
    }
    fileprivate func computePercentageHeightDispatch(on box: WebCore.RenderBox) -> WebCore.LayoutUnit? {
        box.computePercentageLogicalHeight(self, .Yes).value
    }
    fileprivate func computeSizingKeywordContentHeightDispatch(
        on box: WebCore.RenderBox,
        intrinsicContentHeight: WebCore.RenderBox.OptionalLayoutUnit,
        borderAndPadding: WebCore.LayoutUnit
    ) -> WebCore.LayoutUnit? {
        box.computeKeywordLogicalContentHeight(self, intrinsicContentHeight, borderAndPadding)
    }
    fileprivate func matchesPreferredLogicalHeight(_ other: WebCore.Style.PreferredSize) -> Bool {
        WebCore.RenderBox.preferredSizesEqual(self, other)
    }
}

extension WebCore.Style.MinimumSize: CSSSizingLength {
    fileprivate static var sizingKind: CSSSizingKind { .minimum }
    fileprivate func isAutoKeyword() -> Bool { isAuto() }
    fileprivate func tryFixedDimension() -> WebCore.RenderBox.NonnegativeLength? { tryFixed().value }
    fileprivate func computeIntrinsicWidthInScope(
        on box: WebCore.RenderBox,
        availableWidth: WebCore.LayoutUnit,
        borderAndPadding: WebCore.LayoutUnit
    ) -> WebCore.LayoutUnit {
        box.computeIntrinsicKeywordWidth(self, availableWidth, borderAndPadding)
    }
    fileprivate func computeReplacedHeightIfApplicable(
        on replaced: WebCore.RenderReplaced,
        borderAndPaddingHeight: WebCore.LayoutUnit
    ) -> WebCore.LayoutUnit? {
        if !replaced.replacedMinLogicalHeightComputesAsNone() {
            return replaced.computeReplacedLogicalHeightUsing(self) + borderAndPaddingHeight
        }
        return nil
    }
    fileprivate func computePercentageHeightDispatch(on box: WebCore.RenderBox) -> WebCore.LayoutUnit? {
        box.computePercentageLogicalHeight(self, .Yes).value
    }
    fileprivate func computeSizingKeywordContentHeightDispatch(
        on box: WebCore.RenderBox,
        intrinsicContentHeight: WebCore.RenderBox.OptionalLayoutUnit,
        borderAndPadding: WebCore.LayoutUnit
    ) -> WebCore.LayoutUnit? {
        box.computeKeywordLogicalContentHeight(self, intrinsicContentHeight, borderAndPadding)
    }
    fileprivate func matchesPreferredLogicalHeight(_: WebCore.Style.PreferredSize) -> Bool {
        false
    }
}

extension WebCore.Style.MaximumSize: CSSSizingLength {
    fileprivate static var sizingKind: CSSSizingKind { .maximum }
    fileprivate func isAutoKeyword() -> Bool { false }
    fileprivate func tryFixedDimension() -> WebCore.RenderBox.NonnegativeLength? { tryFixed().value }
    fileprivate func computeIntrinsicWidthInScope(
        on box: WebCore.RenderBox,
        availableWidth: WebCore.LayoutUnit,
        borderAndPadding: WebCore.LayoutUnit
    ) -> WebCore.LayoutUnit {
        box.computeIntrinsicKeywordWidth(self, availableWidth, borderAndPadding)
    }
    fileprivate func computeReplacedHeightIfApplicable(
        on replaced: WebCore.RenderReplaced,
        borderAndPaddingHeight: WebCore.LayoutUnit
    ) -> WebCore.LayoutUnit? {
        if !replaced.replacedMaxLogicalHeightComputesAsNone() {
            return replaced.computeReplacedLogicalHeightUsing(self) + borderAndPaddingHeight
        }
        return nil
    }
    fileprivate func computePercentageHeightDispatch(on box: WebCore.RenderBox) -> WebCore.LayoutUnit? {
        box.computePercentageLogicalHeight(self, .Yes).value
    }
    fileprivate func computeSizingKeywordContentHeightDispatch(
        on box: WebCore.RenderBox,
        intrinsicContentHeight: WebCore.RenderBox.OptionalLayoutUnit,
        borderAndPadding: WebCore.LayoutUnit
    ) -> WebCore.LayoutUnit? {
        box.computeKeywordLogicalContentHeight(self, intrinsicContentHeight, borderAndPadding)
    }
    fileprivate func matchesPreferredLogicalHeight(_: WebCore.Style.PreferredSize) -> Bool {
        false
    }
}

extension WebCore.Style.FlexBasis: CSSSizingLength {
    fileprivate static var sizingKind: CSSSizingKind { .flexBasis }
    fileprivate func isAutoKeyword() -> Bool { isAuto() }
    fileprivate func tryFixedDimension() -> WebCore.RenderBox.NonnegativeLength? { tryFixed().value }
    fileprivate func computeIntrinsicWidthInScope(
        on box: WebCore.RenderBox,
        availableWidth: WebCore.LayoutUnit,
        borderAndPadding: WebCore.LayoutUnit
    ) -> WebCore.LayoutUnit {
        box.computeIntrinsicKeywordWidth(self, availableWidth, borderAndPadding)
    }
    fileprivate func computeReplacedHeightIfApplicable(
        on _: WebCore.RenderReplaced,
        borderAndPaddingHeight _: WebCore.LayoutUnit
    ) -> WebCore.LayoutUnit? {
        nil
    }
    fileprivate func computePercentageHeightDispatch(on box: WebCore.RenderBox) -> WebCore.LayoutUnit? {
        box.computePercentageLogicalHeight(self, .Yes).value
    }
    fileprivate func computeSizingKeywordContentHeightDispatch(
        on box: WebCore.RenderBox,
        intrinsicContentHeight: WebCore.RenderBox.OptionalLayoutUnit,
        borderAndPadding: WebCore.LayoutUnit
    ) -> WebCore.LayoutUnit? {
        box.computeKeywordLogicalContentHeight(self, intrinsicContentHeight, borderAndPadding)
    }
    fileprivate func matchesPreferredLogicalHeight(_: WebCore.Style.PreferredSize) -> Bool {
        false
    }
}

private func isOrthogonal(_ renderer: borrowing WebCore.RenderBox, _ ancestor: borrowing WebCore.RenderElement) -> Bool {
    (renderer as WebCore.RenderObject).isHorizontalWritingMode() != (ancestor as WebCore.RenderObject).isHorizontalWritingMode()
}

extension WebCore.RenderBox {
    // CSS Sizing 4 §6.1: in block layout, if the parent has no block-start/end border or
    // padding and is not an independent formatting context, treat the element's margin on
    // that side as zero for the purpose of calculating the stretch size.
    fileprivate static func marginForStretchInParentBlockAxis(
        _ box: borrowing WebCore.RenderBox,
        _ containingBlock: borrowing WebCore.RenderBoxModelObject,
        _ initialMarginStart: WebCore.LayoutUnit,
        _ initialMarginEnd: WebCore.LayoutUnit
    ) -> WebCore.LayoutUnit {
        var marginOnParentBlockStart = initialMarginStart
        var marginOnParentBlockEnd = initialMarginEnd
        let boxObj = box as WebCore.RenderObject
        let cbObj = containingBlock as WebCore.RenderObject
        if let blockFlow = cbObj.asRenderBlockFlow(),
            !boxObj.isOutOfFlowPositioned(),
            !blockFlow.childrenInline(),
            !blockFlow.createsNewFormattingContext()
        {
            if blockFlow.borderBefore() == WebCore.LayoutUnit() && blockFlow.paddingBefore() == WebCore.LayoutUnit() {
                marginOnParentBlockStart = WebCore.LayoutUnit()
            }
            if blockFlow.borderAfter() == WebCore.LayoutUnit() && blockFlow.paddingAfter() == WebCore.LayoutUnit() {
                marginOnParentBlockEnd = WebCore.LayoutUnit()
            }
        }
        return marginOnParentBlockStart + marginOnParentBlockEnd
    }

    fileprivate static func tableCellShouldHaveZeroInitialSize(
        _ tableCell: borrowing WebCore.RenderBox,
        _ child: borrowing WebCore.RenderBox,
        _ scrollsOverflowY: Bool
    ) -> Bool {
        // Normally we would let the cell size intrinsically, but scrolling overflow has to be
        // treated differently, since WinIE lets scrolled overflow fragments shrink as needed.
        // While we can't get all cases right, we can at least detect when the cell has a specified
        // height or when the table has a specified height. In these cases we want to initially have
        // no size and allow the flexing of the table or the cell to its specified height to cause us
        // to grow to fill the space. This could end up being wrong in some cases, but it is
        // preferable to the alternative (sizing intrinsically and making the row end up too big).
        if !scrollsOverflowY {
            return false
        }
        if tableCellHasTable(tableCell) {
            let cellLogicalHeight = tableCell.stylePreferredSize(true, false)
            if tableCellTableHasAutoLogicalHeight(tableCell) && (cellLogicalHeight.isAuto() || cellLogicalHeight.isPercentOrCalculated()) {
                return false
            }
        }
        if (child as WebCore.RenderObject).isBlockLevelReplacedOrAtomicInline() {
            return false
        }
        if child.isNonFieldSetFormControlElement() {
            return false
        }
        return true
    }

    fileprivate static func shouldComputeLogicalWidthFromAspectRatioAndInsets(_ renderer: WebCore.RenderBox) -> Bool {
        let obj = renderer as WebCore.RenderObject
        if !obj.isOutOfFlowPositioned() {
            return false
        }

        if !renderer.stylePreferredSize(true, true).isAuto() {
            // Not applicable for aspect ratio computation.
            return false
        }
        // When both left and right are set, the out-of-flow positioned box is horizontally constrained and aspect ratio for the logical width is not applicable.
        let hasConstrainedWidth = renderer.hasConstrainedLogicalHorizontalInsets() || renderer.intrinsicLogicalWidth().rawValue() != 0
        if hasConstrainedWidth {
            return false
        }

        // When both top and bottom are set, the out-of-flow positioned box is vertically constrained and it can be used as if it had a non-auto height value.
        if !renderer.hasConstrainedLogicalVerticalInsets() {
            return false
        }
        // FIXME: This could probably be omitted and let the callers handle the height check (as they seem to be doing anyway).
        return renderer.stylePreferredSize(true, false).isAuto()
    }

    fileprivate static func containingBlockForStretchResolution(_ box: WebCore.RenderBox) -> WebCore.RenderBoxModelObject? {
        func isIgnoredAsContainingBlock(_ candidate: WebCore.RenderBoxModelObject) -> Bool {
            let candidateObj = candidate as WebCore.RenderObject
            // Flow threads (multicol/paged) are invisible to the DOM; their children should
            // resolve against the multicol or paged container.
            if candidateObj.isRenderFragmentedFlow() {
                return true
            }

            // Only anonymous boxes are subject to the CSS 2 Section 9.2.1.1 "ignored when
            // resolving values" rule. RenderView and view-transition pseudos are excluded
            // because they are not anonymous boxes in the spec sense.
            if !candidate.shouldSkipForPercentageResolution() {
                return false
            }

            // Among anonymous boxes, only the implementation-detail kinds are spec-ignored:
            // block-flow wrappers around inlines that have block siblings, multicol flow
            // threads, and inline-flow-root wrappers for ruby runs. Anonymous flex items,
            // grid items, table cells, and ruby bases are CSS-mandated structures that
            // remain as legitimate containing blocks.
            return elementStyleIsBlockOrInlineFlowRoot(candidate)
        }

        // Walks past anonymous boxes that the CSS 2 Section 9.2.1.1 rule says to ignore
        // when resolving values that would refer to them, returning the first ancestor
        // that is a legitimate containing block for value resolution.
        var ancestor = containingBlockForObject(box as WebCore.RenderObject)
        while let current = ancestor, isIgnoredAsContainingBlock(current) {
            ancestor = containingBlockForObject(current as WebCore.RenderObject)
        }
        return ancestor
    }

    fileprivate static func containingBlockForObject(_ obj: borrowing WebCore.RenderObject) -> WebCore.RenderBoxModelObject? {
        if obj.isOutOfFlowPositioned(),
            let inlineContainer = obj.containerSwift(),
            (inlineContainer as WebCore.RenderObject).isInlineBox(),
            let inlineBox = inlineContainer.asRenderBoxModelObject()
        {
            return inlineBox
        }
        return obj.containingBlockSwift()
    }
}

private func convertOutsetsToOverflowCoordinates(_ outsets: inout WebCore.LayoutBoxExtent, _ writingMode: WebCore.WritingMode) {
    switch writingMode.blockDirection() {
    case .TopToBottom, .LeftToRight:
        break
    case .BottomToTop:
        outsets = outsets.yFlippedCopy()
    case .RightToLeft:
        outsets = outsets.xFlippedCopy()
    @unknown default:
        break
    }
}

private func shouldMarginInlineEndContributeToScrollableOverflow(_ renderer: WebCore.RenderBox) -> Bool {
    let obj = renderer as WebCore.RenderObject
    guard let parent = obj.parent() else {
        return false
    }
    let isSupportedContent =
        renderer.isGridItem()
        || renderer.isFlexItemIncludingDeprecated()
        || (obj.isInFlow() && parent.isBlockContainer())
    if !isSupportedContent {
        return false
    }

    let overflowX = parent[.Style].overflowX()
    if overflowX != .Visible && overflowX != .Clip {
        return true
    }
    let overflowY = parent[.Style].overflowY()
    return overflowY != .Visible && overflowY != .Clip
}

extension WebCore.RenderBox {
    @inline(always)
    fileprivate func containingBlockForObject() -> WebCore.RenderBoxModelObject? {
        WebCore.RenderBox.containingBlockForObject(self as WebCore.RenderObject)
    }

    @inline(always)
    private func isResolveableStretchSize<S: CSSSizingLength>(_ size: S) -> Bool {
        size.isStretch() && (size.isFillAvailable() || isBlockSizeResolvableForStretch())
    }

    @inline(always)
    private func isUnresolveableStretchSize<S: CSSSizingLength>(_ size: S) -> Bool {
        size.isStretch() && !size.isFillAvailable() && !isBlockSizeResolvableForStretch()
    }

    @inline(always)
    private func convertBlockStartRelativeAndPhysical(_ rect: WebCore.LayoutRect) -> WebCore.LayoutRect {
        let obj = self as WebCore.RenderObject
        if !obj.writingMode().isBlockFlipped() {
            return rect
        }
        var result = rect
        if obj.isHorizontalWritingMode() {
            result.setY(borderBoxHeight() - rect.maxY())
        } else {
            result.setX(borderBoxWidth() - rect.maxX())
        }
        return result
    }

    @inline(always)
    fileprivate func hasConstrainedLogicalHorizontalInsets() -> Bool {
        (boxStyleFlags() & 1) != 0
    }

    @inline(always)
    fileprivate func hasConstrainedLogicalVerticalInsets() -> Bool {
        (boxStyleFlags() & 2) != 0
    }

    @inline(always)
    fileprivate func styleHasAspectRatio() -> Bool {
        (boxStyleFlags() & 4) != 0
    }

    @inline(always)
    fileprivate func styleAspectRatioIsRatio() -> Bool {
        (boxStyleFlags() & 8) != 0
    }

    @inline(always)
    fileprivate func styleHasPercentOrCalcInlinePadding() -> Bool {
        (boxStyleFlags() & 16) != 0
    }

    @inline(always)
    fileprivate func styleHasMarqueeBehavior() -> Bool {
        (boxStyleFlags() & 32) != 0
    }

    @inline(always)
    fileprivate func styleHasFirstLetterDrop() -> Bool {
        (boxStyleFlags() & 64) != 0
    }

    @inline(always)
    fileprivate func hasEditableElementStyle() -> Bool {
        (boxElementFlags() & 1) != 0
    }

    @inline(always)
    fileprivate func isIntrinsicWidthFormControlElement() -> Bool {
        (boxElementFlags() & 2) != 0
    }

    @inline(always)
    fileprivate func isNonFieldSetFormControlElement() -> Bool {
        (boxElementFlags() & 4) != 0
    }

    @inline(always)
    fileprivate func isHTMLTableElement() -> Bool {
        (boxElementFlags() & 8) != 0
    }

    @inline(always)
    fileprivate static func elementStyleIsBlockOrInlineFlowRoot(_ element: borrowing WebCore.RenderElement) -> Bool {
        (elementLayoutFlags(element) & 1) != 0
    }

    @inline(always)
    fileprivate static func elementHasFixedLogicalWidth(_ element: borrowing WebCore.RenderElement) -> Bool {
        (elementLayoutFlags(element) & 2) != 0
    }

    @inline(always)
    fileprivate static func parentMarqueeIsHorizontal(_ element: borrowing WebCore.RenderElement) -> Bool {
        (elementLayoutFlags(element) & 4) != 0
    }

    @inline(always)
    fileprivate static func elementIsMultilineFlex(_ element: borrowing WebCore.RenderElement) -> Bool {
        (elementLayoutFlags(element) & 8) != 0
    }

    @inline(always)
    fileprivate static func elementIsDeprecatedColumnStretch(_ element: borrowing WebCore.RenderElement) -> Bool {
        (elementLayoutFlags(element) & 16) != 0
    }

    @inline(always)
    fileprivate static func elementIsDeprecatedHorizontalOrNonStretch(_ element: borrowing WebCore.RenderElement) -> Bool {
        (elementLayoutFlags(element) & 32) != 0
    }

    @inline(always)
    fileprivate static func tableCellHasTable(_ cell: borrowing WebCore.RenderBox) -> Bool {
        (tableCellLayoutFlags(cell) & 1) != 0
    }

    @inline(always)
    fileprivate static func tableCellTableHasAutoLogicalHeight(_ cell: borrowing WebCore.RenderBox) -> Bool {
        (tableCellLayoutFlags(cell) & 2) != 0
    }

    /// C++ `RenderBox::scrollWidth` implementation.
    @cxx
    @implementation
    public func scrollWidth() -> Int32 {
        if hasPotentiallyScrollableOverflow(), let renderLayer = layer() {
            return renderLayer.scrollWidth()
        }
        // For objects with visible overflow, this matches IE.
        if (self as WebCore.RenderObject).writingMode().isLogicalLeftInlineStart() {
            // FIXME: This should use snappedIntSize() instead with absolute coordinates.
            return WebCore.roundToInt(maxLayoutUnit(self.paddingBoxWidth(), layoutOverflowRect().maxX() - borderLeft()))
        }
        return WebCore.roundToInt(self.paddingBoxWidth() - minLayoutUnit(WebCore.LayoutUnit(), layoutOverflowRect().x() - borderLeft()))
    }

    /// C++ `RenderBox::scrollHeight` implementation.
    @cxx
    @implementation
    public func scrollHeight() -> Int32 {
        if hasPotentiallyScrollableOverflow(), let renderLayer = layer() {
            return renderLayer.scrollHeight()
        }
        // For objects with visible overflow, this matches IE.
        // FIXME: Need to work right with writing modes.
        // FIXME: This should use snappedIntSize() instead with absolute coordinates.
        return WebCore.roundToInt(maxLayoutUnit(self.paddingBoxHeight(), layoutOverflowRect().maxY() - borderTop()))
    }

    /// C++ `RenderBox::scrollLeft` implementation.
    @cxx
    @implementation
    public func scrollLeft() -> Int32 {
        guard hasNonVisibleOverflow(), let scrollableArea = layer()?.scrollableArea() else {
            return 0
        }
        return scrollableArea.scrollPosition().x()
    }

    /// C++ `RenderBox::scrollTop` implementation.
    @cxx
    @implementation
    public func scrollTop() -> Int32 {
        guard hasNonVisibleOverflow(), let scrollableArea = layer()?.scrollableArea() else {
            return 0
        }
        return scrollableArea.scrollPosition().y()
    }

    /// C++ `RenderBox::constrainLogicalMinMaxSizesByAspectRatio` body implementation.
    @cxx
    @implementation
    public func constrainLogicalMinMaxSizesByAspectRatioBody(
        _ initialMinSize: WebCore.LayoutUnit,
        _ initialMaxSize: WebCore.LayoutUnit,
        _ computedSize: WebCore.LayoutUnit,
        _ minimumSizeIsAutomaticContentBased: Bool,
        _ isWidth: Bool
    ) -> WebCore.RenderBox.LayoutUnitPair {
        var computedMinSize = initialMinSize
        var computedMaxSize = initialMaxSize
        // TODO: Here we use isSpecified() to present the definite value. This is not quite correct, for the definite value should also include
        // a size of the initial containing block and the “stretch-fit” sizing of non-replaced blocks if they have definite values.
        // See https://www.w3.org/TR/css-sizing-3/#definite
        assert(styleHasAspectRatio() || (preferredAspectRatio().value ?? 0.0) != 0.0)
        let logicalSize = stylePreferredSize(true, isWidth)
        // https://www.w3.org/TR/css-sizing-4/#aspect-ratio-minimum
        if minimumSizeIsAutomaticContentBased {
            // Only use Automatic Content-based Minimum Sizes in the ratio-dependent axis.
            if logicalSize.isSpecified() {
                computedMinSize = minLayoutUnit(computedMinSize, computedSize)
            }
            computedMinSize = minLayoutUnit(computedMinSize, computedMaxSize)
        }

        if logicalSize.isSpecified() {
            return WebCore.RenderBox.LayoutUnitPair(first: computedMinSize, second: computedMaxSize)
        }

        // Sizing constraints in either axis (the origin axis) should be transferred through the preferred aspect ratio. See https://www.w3.org/TR/css-sizing-4/#aspect-ratio-size-transfers
        let shouldCheckTransferredMinSize = !styleMinimumSize(true, isWidth).isSpecified()
        let shouldCheckTransferredMaxSize = !styleMaximumSize(true, isWidth).isSpecified()
        if !shouldCheckTransferredMaxSize && !shouldCheckTransferredMinSize {
            return WebCore.RenderBox.LayoutUnitPair(first: computedMinSize, second: computedMaxSize)
        }

        let transferredPair = isWidth ? computeMinMaxLogicalWidthFromAspectRatio() : computeMinMaxLogicalHeightFromAspectRatio()
        var transferredLogicalMinSize = transferredPair.first
        var transferredLogicalMaxSize = transferredPair.second
        if shouldCheckTransferredMaxSize && transferredLogicalMaxSize.rawValue() != WebCore.LayoutUnit.max().rawValue() {
            // The transferred max size should be floored by the definite minimum size.
            if !shouldCheckTransferredMinSize && !minimumSizeIsAutomaticContentBased {
                transferredLogicalMaxSize = maxLayoutUnit(transferredLogicalMaxSize, computedMinSize)
            }
            computedMaxSize = minLayoutUnit(computedMaxSize, transferredLogicalMaxSize)
        }

        if shouldCheckTransferredMinSize && transferredLogicalMinSize.rawValue() > 0 {
            // The transferred min size should be capped by the definite maximum size.
            if !shouldCheckTransferredMaxSize {
                transferredLogicalMinSize = minLayoutUnit(transferredLogicalMinSize, computedMaxSize)
            }
            computedMinSize = maxLayoutUnit(computedMinSize, transferredLogicalMinSize)
        }

        return WebCore.RenderBox.LayoutUnitPair(first: computedMinSize, second: computedMaxSize)
    }

    /// C++ `RenderBox::constrainLogicalWidthByMinMax` implementation.
    @cxx
    @implementation
    public func constrainLogicalWidthByMinMax(
        _ initialLogicalWidth: WebCore.LayoutUnit,
        _ availableWidth: WebCore.LayoutUnit,
        _ containingBlock: borrowing WebCore.RenderBoxModelObject,
        _ allowIntrinsic: WebCore.RenderBox.AllowIntrinsic
    ) -> WebCore.LayoutUnit {
        var logicalWidth = initialLogicalWidth
        let styleMaxWidth = styleMaximumSize(true, true)
        var computedMaxWidth = WebCore.LayoutUnit.max()
        if !styleMaxWidth.isNone() && (allowIntrinsic == .Yes || !styleMaxWidth.isIntrinsic()) {
            computedMaxWidth = computeLogicalWidthUsing(styleMaxWidth, availableWidth, containingBlock)
        }

        let styleMinWidth = styleMinimumSize(true, true)
        if allowIntrinsic == .No && styleMinWidth.isIntrinsic() {
            return minLayoutUnit(logicalWidth, computedMaxWidth)
        }

        var logicalMinWidth = styleMinWidth
        var minimumSizeIsAutomaticContentBased = false
        let shouldComputeAutomaticMinimumFromAspectRatio: () -> Bool = {
            // "The automatic minimum size in the ratio-dependent axis of a box with a preferred aspect ratio
            //  that is neither a replaced element nor a scroll container is its min-content size capped by
            //  its maximum size." https://www.w3.org/TR/css-sizing-4/#aspect-ratio-minimum
            if !logicalMinWidth.isAuto() {
                return false
            }
            if !self.shouldComputeLogicalWidthFromAspectRatio() {
                return false
            }
            if (self as WebCore.RenderObject).isRenderReplaced() {
                return false
            }
            let width = self.stylePreferredSize(true, true)
            if !width.isAuto() && !width.isMinContent() && !width.isMaxContent() {
                return false
            }
            if (self as WebCore.RenderElement).effectiveOverflowInlineDirection() != .Visible {
                return false
            }
            // A stretched flex/grid item's cross size is determined by the container, not the aspect ratio.
            if self.hasStretchedLogicalWidth() {
                return false
            }
            return true
        }
        if shouldComputeAutomaticMinimumFromAspectRatio() {
            logicalMinWidth = WebCore.RenderBox.minContentMinimumSize()
            minimumSizeIsAutomaticContentBased = true
        }
        var computedMinWidth = computeLogicalWidthUsing(logicalMinWidth, availableWidth, containingBlock)

        if styleHasAspectRatio() {
            let constrained = constrainLogicalMinMaxSizesByAspectRatioBody(
                computedMinWidth,
                computedMaxWidth,
                logicalWidth,
                minimumSizeIsAutomaticContentBased,
                true
            )
            computedMinWidth = constrained.first
            computedMaxWidth = constrained.second
        }

        logicalWidth = minLayoutUnit(logicalWidth, computedMaxWidth)
        return maxLayoutUnit(logicalWidth, computedMinWidth)
    }

    /// C++ `RenderBox::constrainLogicalHeightByMinMax` implementation.
    @cxx
    @implementation
    public func constrainLogicalHeightByMinMax(
        _ initialLogicalHeight: WebCore.LayoutUnit,
        _ intrinsicContentHeight: WebCore.RenderBox.OptionalLayoutUnit,
        _ isComputingIntrinsicSize: WebCore.IsComputingIntrinsicSize
    ) -> WebCore.LayoutUnit {
        var logicalHeight = initialLogicalHeight
        let styleMaxHeight = styleMaximumSize(true, false)
        var computedLogicalMaxHeight: WebCore.LayoutUnit?
        if !styleMaxHeight.isNone() {
            // Per CSS Sizing 3 section 5.1 rule (a), the entire value of a max-size
            // property containing a cyclic percentage is treated as the initial value
            // (none) for intrinsic size contributions.
            if isComputingIntrinsicSize == .No || !styleMaxHeight.isPercentOrCalculated() {
                computedLogicalMaxHeight = computeLogicalHeightUsing(styleMaxHeight, intrinsicContentHeight).value
            }
        }

        var logicalMinHeight = styleMinimumSize(true, false)
        var minimumSizeIsAutomaticContentBased = false
        let intrinsicHeightValue = intrinsicContentHeight.value
        let shouldComputeAutomaticMinimumFromAspectRatio: () -> Bool = {
            // "The automatic minimum size in the ratio-dependent axis of a box with a preferred aspect ratio
            //  that is neither a replaced element nor a scroll container is its min-content size capped by
            //  its maximum size." https://www.w3.org/TR/css-sizing-4/#aspect-ratio-minimum
            if !logicalMinHeight.isAuto() {
                return false
            }
            if !self.shouldComputeLogicalHeightFromAspectRatio() {
                return false
            }
            if (self as WebCore.RenderObject).isRenderReplaced() {
                return false
            }
            if intrinsicHeightValue == nil {
                return false
            }
            if (self as WebCore.RenderElement).effectiveOverflowBlockDirection() != .Visible {
                return false
            }
            // Stretch only overrides the automatic minimum when the container has a definite cross size.
            if self.hasStretchedLogicalHeight(),
                let cb = (self as WebCore.RenderObject).containingBlockSwift(),
                cb.hasDefiniteLogicalHeight()
            {
                return false
            }
            return true
        }
        if shouldComputeAutomaticMinimumFromAspectRatio(), let intrinsicHeight = intrinsicHeightValue {
            var heightFromAspectRatio =
                computeBlockSizeFromAspectRatio(
                    borderAndPaddingLogicalWidth(),
                    borderAndPaddingLogicalHeight(),
                    self[.Style].logicalAspectRatio(),
                    self[.Style].boxSizingForAspectRatio(),
                    styleAspectRatioIsRatio(),
                    logicalWidth(),
                    (self as WebCore.RenderObject).isRenderReplaced()
                ) - borderAndPaddingLogicalHeight()
            if firstChild() != nil {
                heightFromAspectRatio = maxLayoutUnit(heightFromAspectRatio, intrinsicHeight)
            }
            if logicalMinHeight.isCalcSize() {
                heightFromAspectRatio = resolveCalcSizeLogicalHeight(
                    logicalMinHeight.calcSize(),
                    heightFromAspectRatio,
                    WebCore.LayoutUnit()
                )
            }
            logicalMinHeight = WebCore.RenderBox.fixedMinimumSize(heightFromAspectRatio.toFloat() / styleUsedZoomForLength().value)
            minimumSizeIsAutomaticContentBased = true
        }

        let computedLogicalMinHeight: WebCore.LayoutUnit? = {
            // In the block axis min-content and max-content are the automatic size (https://drafts.csswg.org/css-sizing-3/#valdef-width-min-content),
            // and a box whose height comes from its aspect ratio gets its automatic size through that ratio, not from its content.
            if (logicalMinHeight.isMinContent() || logicalMinHeight.isMaxContent())
                && shouldComputeLogicalHeightFromAspectRatio()
                && !(self as WebCore.RenderObject).isRenderReplaced()
            {
                return computeBlockSizeFromAspectRatio(
                    borderAndPaddingLogicalWidth(),
                    borderAndPaddingLogicalHeight(),
                    self[.Style].logicalAspectRatio(),
                    self[.Style].boxSizingForAspectRatio(),
                    styleAspectRatioIsRatio(),
                    logicalWidth(),
                    (self as WebCore.RenderObject).isRenderReplaced()
                )
            }
            if isComputingIntrinsicSize == .Yes && logicalMinHeight.isPercentOrCalculated() {
                // Per CSS Sizing 3, cyclic percentage min-size values resolve with the
                // percentage treated as 0 during intrinsic size contributions.
                return adjustBorderBoxLogicalHeightForBoxSizing(
                    WebCore.RenderBox.evaluateMinimumSizeZero(logicalMinHeight, styleUsedZoomForLength())
                )
            }
            return computeLogicalHeightUsing(logicalMinHeight, intrinsicContentHeight).value
        }()
        var maxHeight = computedLogicalMaxHeight ?? WebCore.LayoutUnit.max()
        var minHeight = computedLogicalMinHeight ?? WebCore.LayoutUnit()
        if styleHasAspectRatio() {
            let constrained = constrainLogicalMinMaxSizesByAspectRatioBody(
                minHeight,
                maxHeight,
                logicalHeight,
                minimumSizeIsAutomaticContentBased,
                false
            )
            minHeight = constrained.first
            maxHeight = constrained.second
        }
        logicalHeight = minLayoutUnit(logicalHeight, maxHeight)
        return maxLayoutUnit(logicalHeight, minHeight)
    }

    /// C++ `RenderBox::constrainContentBoxLogicalHeightByMinMax` implementation.
    @cxx
    @implementation
    public func constrainContentBoxLogicalHeightByMinMax(
        _ initialLogicalHeight: WebCore.LayoutUnit,
        _ intrinsicContentHeight: WebCore.RenderBox.OptionalLayoutUnit
    ) -> WebCore.LayoutUnit {
        // If the min/max height and logical height are both percentages we take advantage of already knowing the current resolved percentage height
        // to avoid recursing up through our containing blocks again to determine it.
        var logicalHeight = initialLogicalHeight

        let percentageLogicalHeight = stylePreferredSize(true, false).tryPercentage().value

        let logicalMaxHeight = styleMaximumSize(true, false)
        if !logicalMaxHeight.isNone() {
            if let percentageLogicalMaxHeight = logicalMaxHeight.tryPercentage().value, let percentageLogicalHeight {
                let availableLogicalHeight = (logicalHeight.toFloat() / percentageLogicalHeight.value) * 100.0
                logicalHeight = minLayoutUnit(
                    logicalHeight,
                    WebCore.RenderBox.evaluatePercentage(percentageLogicalMaxHeight, WebCore.LayoutUnit(Double(availableLogicalHeight)))
                )
            } else if let computedContentLogicalMaxHeight = computeContentLogicalHeight(logicalMaxHeight, intrinsicContentHeight).value {
                logicalHeight = minLayoutUnit(logicalHeight, computedContentLogicalMaxHeight)
            }
        }

        let logicalMinHeight = styleMinimumSize(true, false)
        if let percentageLogicalMinHeight = logicalMinHeight.tryPercentage().value, let percentageLogicalHeight {
            let availableLogicalHeight = (logicalHeight.toFloat() / percentageLogicalHeight.value) * 100.0
            logicalHeight = maxLayoutUnit(
                logicalHeight,
                WebCore.RenderBox.evaluatePercentage(percentageLogicalMinHeight, WebCore.LayoutUnit(Double(availableLogicalHeight)))
            )
        } else if let computedContentLogicalMinHeight = computeContentLogicalHeight(logicalMinHeight, intrinsicContentHeight).value {
            logicalHeight = maxLayoutUnit(logicalHeight, computedContentLogicalMinHeight)
        }

        return logicalHeight
    }

    /// C++ `RenderBox::halfBorderBoxRect` implementation.
    @cxx
    @implementation
    public func halfBorderBoxRect() -> WebCore.LayoutRect {
        let two = WebCore.LayoutUnit(Int32(2))
        let halfLeft = borderLeft() / two
        let halfTop = borderTop() / two
        let halfRight = borderRight() / two
        let halfBottom = borderBottom() / two
        return WebCore.LayoutRect(
            halfLeft,
            halfTop,
            borderBoxWidth() - halfLeft - halfRight,
            borderBoxHeight() - halfTop - halfBottom
        )
    }

    /// C++ `RenderBox::paddingBoxRect` implementation.
    @cxx
    @implementation
    public func paddingBoxRect() -> WebCore.LayoutRect {
        var offsetForScrollbar = WebCore.LayoutUnit()
        var verticalBarWidth = WebCore.LayoutUnit()
        var horizontalBarHeight = WebCore.LayoutUnit()
        if hasNonVisibleOverflow() {
            verticalBarWidth = WebCore.LayoutUnit(resolvedVerticalScrollbarWidthSwift())
            offsetForScrollbar = shouldPlaceVerticalScrollbarOnLeft() ? verticalBarWidth : WebCore.LayoutUnit()
            horizontalBarHeight = WebCore.LayoutUnit(resolvedHorizontalScrollbarHeightSwift())
        }

        let widths = borderWidths()
        let left = widths.valueAt(.Left)
        let right = widths.valueAt(.Right)
        let top = widths.valueAt(.Top)
        let bottom = widths.valueAt(.Bottom)
        return WebCore.LayoutRect(
            left + offsetForScrollbar,
            top,
            borderBoxWidth() - left - right - verticalBarWidth,
            borderBoxHeight() - top - bottom - horizontalBarHeight
        )
    }

    /// C++ `RenderBox::contentBoxLocation` implementation.
    @cxx
    @implementation
    public func contentBoxLocation() -> WebCore.LayoutPoint {
        let gutter = styleScrollbarGutter()
        let verticalScrollbarSpace =
            (shouldPlaceVerticalScrollbarOnLeft() || gutter.isStableBothEdges())
            ? WebCore.LayoutUnit(resolvedVerticalScrollbarWidthSwift())
            : WebCore.LayoutUnit()
        let horizontalScrollbarSpace =
            gutter.isStableBothEdges()
            ? WebCore.LayoutUnit(resolvedHorizontalScrollbarHeightSwift())
            : WebCore.LayoutUnit()
        return WebCore.LayoutPoint(
            borderLeft() + paddingLeft() + verticalScrollbarSpace,
            borderTop() + paddingTop() + horizontalScrollbarSpace
        )
    }

    /// C++ `RenderBox::referenceBoxRect` implementation.
    @cxx
    @implementation
    public override func referenceBoxRect(_ boxType: WebCore.CSSBoxType) -> WebCore.FloatRect {
        switch boxType {
        case .ContentBox, .FillBox:
            return toFloatRect(contentBoxRect())
        case .PaddingBox:
            return toFloatRect(paddingBoxRect())
        case .MarginBox:
            return toFloatRect(marginBoxRect())
        case .HalfBorderBox:
            return toFloatRect(halfBorderBoxRect())
        // stroke-box, view-box compute to border-box for HTML elements.
        case .StrokeBox, .ViewBox, .BorderBox, .BoxMissing:
            return toFloatRect(borderBoxRect())
        @unknown default:
            assertionFailure()
            return WebCore.FloatRect()
        }
    }

    /// C++ `RenderBox::absoluteContentBox` implementation.
    @cxx
    @implementation
    public func absoluteContentBox() -> WebCore.IntRect {
        // This is wrong with transforms and flipped writing modes.
        var rect = WebCore.snappedIntRect(contentBoxRect())
        let absPos = (self as WebCore.RenderObject).localToAbsoluteForSwift()
        rect.move(Int32(absPos.x()), Int32(absPos.y()))
        return rect
    }

    /// C++ `RenderBox::absoluteContentQuad` implementation.
    @cxx
    @implementation
    public func absoluteContentQuad() -> WebCore.FloatQuad {
        let rect = contentBoxRect()
        return (self as WebCore.RenderObject).localToAbsoluteQuadForSwift(WebCore.FloatQuad(toFloatRect(rect)))
    }

    /// C++ `RenderBox::reflectionOffset` implementation.
    @cxx
    @implementation
    public func reflectionOffset() -> Int32 {
        guard let direction = styleReflectionDirection().value else {
            return 0
        }
        if direction == .Left || direction == .Right {
            return evaluatedReflectionOffset(borderBoxWidth())
        }
        return evaluatedReflectionOffset(borderBoxHeight())
    }

    /// C++ `RenderBox::reflectedRect` implementation.
    @cxx
    @implementation
    public func reflectedRect(_ r: WebCore.LayoutRect) -> WebCore.LayoutRect {
        guard let direction = styleReflectionDirection().value else {
            return WebCore.LayoutRect()
        }

        let box = borderBoxRect()
        var result = r
        let offset = WebCore.LayoutUnit(reflectionOffset())
        switch direction {
        case .Below:
            result.setY(box.maxY() + offset + (box.maxY() - r.maxY()))
        case .Above:
            result.setY(box.y() - offset - box.height() + (box.maxY() - r.maxY()))
        case .Left:
            result.setX(box.x() - offset - box.width() + (box.maxX() - r.maxX()))
        case .Right:
            result.setX(box.maxX() + offset + (box.maxX() - r.maxX()))
        @unknown default:
            break
        }
        return result
    }

    @inline(always)
    func includeVerticalScrollbarSizeSwift() -> Bool {
        guard hasNonVisibleOverflow() else {
            return false
        }
        let overflowY = self[.Style].overflowY()
        guard overflowY == .Scroll || overflowY == .Auto || (overflowY == .Hidden && !styleScrollbarGutter().isAuto()) else {
            return false
        }
        guard hasLayer(), !(layer()?.hasOverlayScrollbars() ?? false) else {
            return false
        }
        return true
    }

    /// C++ `RenderBox::includeVerticalScrollbarSize` implementation.
    @cxx
    @implementation
    public func includeVerticalScrollbarSize() -> Bool {
        includeVerticalScrollbarSizeSwift()
    }

    @inline(always)
    func includeHorizontalScrollbarSizeSwift() -> Bool {
        guard hasNonVisibleOverflow() else {
            return false
        }
        let overflowX = self[.Style].overflowX()
        guard overflowX == .Scroll || overflowX == .Auto || (overflowX == .Hidden && !styleScrollbarGutter().isAuto()) else {
            return false
        }
        guard hasLayer(), !(layer()?.hasOverlayScrollbars() ?? false) else {
            return false
        }
        return true
    }

    /// C++ `RenderBox::includeHorizontalScrollbarSize` implementation.
    @cxx
    @implementation
    public func includeHorizontalScrollbarSize() -> Bool {
        includeHorizontalScrollbarSizeSwift()
    }

    @inline(always)
    func verticalScrollbarWidthSwift() -> Int32 {
        guard hasNonVisibleOverflow(), includeVerticalScrollbarSizeSwift() else {
            return 0
        }
        return layer()?.scrollableArea()?
            .verticalScrollbarWidth(.IgnoreOverlayScrollbarSize, (self as WebCore.RenderObject).isHorizontalWritingMode()) ?? 0
    }

    /// C++ `RenderBox::verticalScrollbarWidth` implementation.
    @cxx
    @implementation
    public func verticalScrollbarWidth() -> Int32 {
        verticalScrollbarWidthSwift()
    }

    @inline(always)
    func horizontalScrollbarHeightSwift() -> Int32 {
        guard hasNonVisibleOverflow(), includeHorizontalScrollbarSizeSwift() else {
            return 0
        }
        return layer()?.scrollableArea()?
            .horizontalScrollbarHeight(.IgnoreOverlayScrollbarSize, (self as WebCore.RenderObject).isHorizontalWritingMode()) ?? 0
    }

    /// C++ `RenderBox::horizontalScrollbarHeight` implementation.
    @cxx
    @implementation
    public func horizontalScrollbarHeight() -> Int32 {
        horizontalScrollbarHeightSwift()
    }

    @inline(always)
    private func resolvedVerticalScrollbarWidthSwift() -> Int32 {
        if (self as WebCore.RenderObject).isRenderListBox() {
            return (self as WebCore.RenderObject).isHorizontalWritingMode() ? scrollbarLogicalWidth() : scrollbarLogicalHeight()
        }
        return verticalScrollbarWidthSwift()
    }

    @inline(always)
    private func resolvedHorizontalScrollbarHeightSwift() -> Int32 {
        if (self as WebCore.RenderObject).isRenderListBox() {
            return (self as WebCore.RenderObject).isHorizontalWritingMode() ? scrollbarLogicalHeight() : scrollbarLogicalWidth()
        }
        return horizontalScrollbarHeightSwift()
    }

    /// C++ `RenderBox::intrinsicScrollbarLogicalWidthIncludingGutter` implementation.
    @cxx
    @implementation
    public func intrinsicScrollbarLogicalWidthIncludingGutter() -> Int32 {
        if !hasNonVisibleOverflow() {
            return 0
        }

        let shouldIncludeScrollbarGutter: (WebCore.Style.ScrollbarGutter, Bool, WebCore.Overflow) -> Bool = {
            gutter,
            hasVisibleOverflow,
            overflow in
            (overflow == .Auto && (!gutter.isAuto() || hasVisibleOverflow)) || (overflow == .Hidden && !gutter.isAuto())
        }

        let gutter = styleScrollbarGutter()
        if (self as WebCore.RenderObject).isHorizontalWritingMode()
            && ((self[.Style].overflowY() == .Scroll
                || shouldIncludeScrollbarGutter(gutter, hasScrollableOverflowY(), self[.Style].overflowY())) && !canUseOverlayScrollbars())
        {
            let width = resolvedVerticalScrollbarWidthSwift()
            return gutter.isStableBothEdges() ? width * 2 : width
        }

        if !(self as WebCore.RenderObject).isHorizontalWritingMode()
            && ((self[.Style].overflowX() == .Scroll
                || shouldIncludeScrollbarGutter(gutter, hasScrollableOverflowX(), self[.Style].overflowX())) && !canUseOverlayScrollbars())
        {
            let height = resolvedHorizontalScrollbarHeightSwift()
            return gutter.isStableBothEdges() ? height * 2 : height
        }

        return 0
    }

    /// C++ `RenderBox::canBeScrolledAndHasScrollableArea` implementation.
    @cxx
    @implementation
    public func canBeScrolledAndHasScrollableArea() -> Bool {
        canBeProgramaticallyScrolled() && (hasHorizontalOverflow() || hasVerticalOverflow())
    }

    /// C++ `RenderBox::isScrollableOrRubberbandableBox` implementation.
    @cxx
    @implementation
    public override func isScrollableOrRubberbandableBox() -> Bool {
        canBeScrolledAndHasScrollableArea()
    }

    /// C++ `RenderBox::requiresLayerWithScrollableArea` implementation.
    @cxx
    @implementation
    public func requiresLayerWithScrollableArea() -> Bool {
        let obj = self as WebCore.RenderObject
        // FIXME: This is wrong; these boxes' layers should not need ScrollableAreas via RenderLayer.
        if obj.isRenderView() || obj.isDocumentElementRenderer() {
            return true
        }

        if hasPotentiallyScrollableOverflow() {
            return true
        }

        if self[.Style].resize() != .None {
            return true
        }

        if isHTMLMarquee() && styleHasMarqueeBehavior() {
            return true
        }

        return false
    }

    // FIXME: This is badly named. overflow:hidden can be programmatically scrolled, yet this returns false in that case.
    /// C++ `RenderBox::canBeProgramaticallyScrolled` implementation.
    @cxx
    @implementation
    public func canBeProgramaticallyScrolledBody() -> Bool {
        if (self as WebCore.RenderObject).isRenderView() {
            return true
        }

        if !hasPotentiallyScrollableOverflow() {
            return false
        }

        if hasScrollableOverflowX() || hasScrollableOverflowY() {
            return true
        }

        return hasEditableElementStyle()
    }

    @inline(always)
    func usesCompositedScrollingSwift() -> Bool {
        hasNonVisibleOverflow() && hasLayer() && (layer()?.usesCompositedScrolling() ?? false)
    }

    /// C++ `RenderBox::usesCompositedScrolling` implementation.
    @cxx
    @implementation
    public func usesCompositedScrolling() -> Bool {
        usesCompositedScrollingSwift()
    }

    /// C++ `RenderBox::canUseOverlayScrollbars` implementation.
    @cxx
    @implementation
    public func canUseOverlayScrollbars() -> Bool {
        !self[.Style].usesLegacyScrollbarStyle() && (self as WebCore.RenderObject).page().scrollbarStyle() == .Overlay
    }

    /// C++ `RenderBox::hasAutoScrollbar` implementation.
    @cxx
    @implementation
    public func hasAutoScrollbar(_ orientation: WebCore.ScrollbarOrientation) -> Bool {
        if !hasNonVisibleOverflow() {
            return false
        }

        let isAutoOrScrollWithOverlayScrollbar: (WebCore.Overflow) -> Bool = { overflow in
            overflow == .Auto || (overflow == .Scroll && self.canUseOverlayScrollbars())
        }

        switch orientation {
        case .Horizontal:
            return isAutoOrScrollWithOverlayScrollbar(self[.Style].overflowX())
        case .Vertical:
            return isAutoOrScrollWithOverlayScrollbar(self[.Style].overflowY())
        @unknown default:
            return false
        }
    }

    /// C++ `RenderBox::hasAlwaysPresentScrollbar` implementation.
    @cxx
    @implementation
    public func hasAlwaysPresentScrollbar(_ orientation: WebCore.ScrollbarOrientation) -> Bool {
        if !hasNonVisibleOverflow() {
            return false
        }

        let isAlwaysVisibleScrollbar: (WebCore.Overflow) -> Bool = { overflow in
            overflow == .Scroll && !self.canUseOverlayScrollbars()
        }

        switch orientation {
        case .Horizontal:
            return isAlwaysVisibleScrollbar(self[.Style].overflowX())
        case .Vertical:
            return isAlwaysVisibleScrollbar(self[.Style].overflowY())
        @unknown default:
            return false
        }
    }

    /// C++ `RenderBox::shouldInvalidateContentWidths` implementation.
    @cxx
    @implementation
    public func shouldInvalidateContentWidths() -> Bool {
        // A stretched flex or grid item transfers the size it is stretched to through its aspect ratio,
        // so its cached contribution is only valid for the cross/block size of the layout that measured it.
        let flags = boxStyleFlags()
        return (flags & 16) != 0
            || ((flags & 4) != 0
                && (hasRelativeLogicalHeight() || ((isFlexItem() || isGridItem()) && hasStretchedLogicalHeight())))
    }

    @inline(always)
    func scrollPositionSwift() -> WebCore.ScrollPosition {
        if !hasPotentiallyScrollableOverflow() {
            return WebCore.ScrollPosition(0, 0)
        }

        assert(hasLayer())
        return layer()?.scrollableArea()?.scrollPosition() ?? WebCore.ScrollPosition(0, 0)
    }

    /// C++ `RenderBox::scrollPosition` implementation.
    @cxx
    @implementation
    public func scrollPosition() -> WebCore.ScrollPosition {
        scrollPositionSwift()
    }

    @inline(always)
    func constrainedScrollPositionSwift() -> WebCore.ScrollPosition {
        if !hasPotentiallyScrollableOverflow() {
            return WebCore.ScrollPosition(0, 0)
        }

        assert(hasLayer())
        guard let scrollableArea = layer()?.scrollableArea() else {
            return WebCore.ScrollPosition(0, 0)
        }

        return scrollableArea.constrainedScrollPosition(scrollableArea.scrollPosition())
    }

    /// C++ `RenderBox::constrainedScrollPosition` implementation.
    @cxx
    @implementation
    public func constrainedScrollPosition() -> WebCore.ScrollPosition {
        constrainedScrollPositionSwift()
    }

    @inline(always)
    func cachedSizeForOverflowClipSwift() -> WebCore.LayoutSize {
        assert(hasNonVisibleOverflow())
        assert(hasLayer())
        return layer()?.rect().size() ?? WebCore.LayoutSize()
    }

    /// C++ `RenderBox::cachedSizeForOverflowClip` implementation.
    @cxx
    @implementation
    public func cachedSizeForOverflowClip() -> WebCore.LayoutSize {
        cachedSizeForOverflowClipSwift()
    }

    private func adjustBorderBoxLogicalWidthForBoxSizingValue(
        isStretchFunction: Bool,
        computedLogicalWidth: WebCore.LayoutUnit,
        containingBlockLogicalWidth: WebCore.LayoutUnit?
    ) -> WebCore.LayoutUnit {
        if !isStretchFunction {
            return adjustBorderBoxLogicalWidthForBoxSizing(computedLogicalWidth)
        }
        // Margins don't apply to table cells, so their margin box is their border box.
        if (self as WebCore.RenderObject).isRenderTableCell() {
            return maxLayoutUnit(computedLogicalWidth, borderAndPaddingLogicalWidth())
        }
        // stretch(): "Fit the margin box to the size specified by the argument"
        // Margin percentages always resolve against the containing block's inline size.
        guard let cbWidth = containingBlockLogicalWidth else {
            assertionFailure()
            return borderAndPaddingLogicalWidth()
        }
        let margins = evaluatedMinimumMargin(.InlineStart, cbWidth) + evaluatedMinimumMargin(.InlineEnd, cbWidth)
        return maxLayoutUnit(computedLogicalWidth - margins, borderAndPaddingLogicalWidth())
    }

    private func adjustBorderBoxLogicalWidthForBoxSizingGeneric<S: CSSSizingLength>(
        _ logicalWidth: S,
        _ computedLogicalWidth: WebCore.LayoutUnit,
        _ containingBlockLogicalWidth: WebCore.LayoutUnit?
    ) -> WebCore.LayoutUnit {
        adjustBorderBoxLogicalWidthForBoxSizingValue(
            isStretchFunction: logicalWidth.isStretchFunction(),
            computedLogicalWidth: computedLogicalWidth,
            containingBlockLogicalWidth: containingBlockLogicalWidth
        )
    }

    private func adjustContentBoxLogicalWidthForBoxSizingGeneric<S: CSSSizingLength>(
        _ logicalWidth: S,
        _ computedLogicalWidth: WebCore.LayoutUnit,
        _ containingBlockLogicalWidth: WebCore.LayoutUnit?
    ) -> WebCore.LayoutUnit {
        if !logicalWidth.isStretchFunction() {
            return adjustContentBoxLogicalWidthForBoxSizing(computedLogicalWidth)
        }
        return adjustBorderBoxLogicalWidthForBoxSizingGeneric(logicalWidth, computedLogicalWidth, containingBlockLogicalWidth)
            - borderAndPaddingLogicalWidth()
    }

    // stretch() in the block axis. Margin percentages resolve against the containing block's inline size here too,
    // and the margins are taken off whole, whether or not they collapse.
    private func adjustBorderBoxLogicalHeightForBoxSizingGeneric<S: CSSSizingLength>(
        _ logicalHeight: S,
        _ computedLogicalHeight: WebCore.LayoutUnit,
        _ containingBlockLogicalWidth: WebCore.LayoutUnit?
    ) -> WebCore.LayoutUnit {
        if !logicalHeight.isStretchFunction() {
            return adjustBorderBoxLogicalHeightForBoxSizing(computedLogicalHeight)
        }
        if (self as WebCore.RenderObject).isRenderTableCell() {
            return maxLayoutUnit(computedLogicalHeight, borderAndPaddingLogicalHeight())
        }
        guard let cbWidth = containingBlockLogicalWidth else {
            assertionFailure()
            return borderAndPaddingLogicalHeight()
        }
        let margins = evaluatedMinimumMargin(.BlockStart, cbWidth) + evaluatedMinimumMargin(.BlockEnd, cbWidth)
        return maxLayoutUnit(computedLogicalHeight - margins, borderAndPaddingLogicalHeight())
    }

    private func adjustContentBoxLogicalHeightForBoxSizingGeneric<S: CSSSizingLength>(
        _ logicalHeight: S,
        _ computedLogicalHeight: WebCore.LayoutUnit,
        _ containingBlockLogicalWidth: WebCore.LayoutUnit?
    ) -> WebCore.LayoutUnit {
        if !logicalHeight.isStretchFunction() {
            return adjustContentBoxLogicalHeightForBoxSizing(optionalLayoutUnit(computedLogicalHeight))
        }
        return adjustBorderBoxLogicalHeightForBoxSizingGeneric(logicalHeight, computedLogicalHeight, containingBlockLogicalWidth)
            - borderAndPaddingLogicalHeight()
    }

    @inline(always)
    private func containingBlockLogicalWidthForBoxSizingGeneric<S: CSSSizingLength>(_ size: S) -> WebCore.LayoutUnit? {
        if !size.isStretchFunction() {
            return nil
        }
        return self.containingBlockLogicalWidthForContent()
    }

    /// C++ `RenderBox::adjustBorderBoxLogicalWidthForBoxSizing` implementation.
    @cxx
    @implementation
    public func adjustBorderBoxLogicalWidthForBoxSizing(_ logicalWidth: WebCore.RenderBox.NonnegativeLength) -> WebCore.LayoutUnit {
        let width = WebCore.RenderBox.resolveNonnegativeLengthZoom(logicalWidth, styleUsedZoomForLength())
        if self[.Style].boxSizing() == .ContentBox {
            return width + borderAndPaddingLogicalWidth()
        }
        return maxLayoutUnit(width, borderAndPaddingLogicalWidth())
    }

    /// C++ `RenderBox::adjustBorderBoxLogicalWidthForBoxSizing` implementation.
    @cxx
    @implementation
    public func adjustBorderBoxLogicalWidthForBoxSizing(_ computedLogicalWidth: WebCore.LayoutUnit) -> WebCore.LayoutUnit {
        let bordersPlusPadding = borderAndPaddingLogicalWidth()
        if self[.Style].boxSizing() == .ContentBox {
            return computedLogicalWidth + bordersPlusPadding
        }
        return maxLayoutUnit(computedLogicalWidth, bordersPlusPadding)
    }

    /// C++ `RenderBox::adjustBorderBoxLogicalWidthForBoxSizing` implementation.
    @cxx
    @implementation
    public func adjustBorderBoxLogicalWidthForBoxSizing(
        _ logicalWidth: WebCore.Style.PreferredSize,
        _ computedLogicalWidth: WebCore.LayoutUnit,
        _ containingBlockLogicalWidth: WebCore.RenderBox.OptionalLayoutUnit
    ) -> WebCore.LayoutUnit {
        adjustBorderBoxLogicalWidthForBoxSizingGeneric(logicalWidth, computedLogicalWidth, containingBlockLogicalWidth.value)
    }

    /// C++ `RenderBox::adjustBorderBoxLogicalWidthForBoxSizing` implementation.
    @cxx
    @implementation
    public func adjustBorderBoxLogicalWidthForBoxSizing(
        _ logicalWidth: WebCore.Style.MinimumSize,
        _ computedLogicalWidth: WebCore.LayoutUnit,
        _ containingBlockLogicalWidth: WebCore.RenderBox.OptionalLayoutUnit
    ) -> WebCore.LayoutUnit {
        adjustBorderBoxLogicalWidthForBoxSizingGeneric(logicalWidth, computedLogicalWidth, containingBlockLogicalWidth.value)
    }

    /// C++ `RenderBox::adjustBorderBoxLogicalWidthForBoxSizing` implementation.
    @cxx
    @implementation
    public func adjustBorderBoxLogicalWidthForBoxSizing(
        _ logicalWidth: WebCore.Style.MaximumSize,
        _ computedLogicalWidth: WebCore.LayoutUnit,
        _ containingBlockLogicalWidth: WebCore.RenderBox.OptionalLayoutUnit
    ) -> WebCore.LayoutUnit {
        adjustBorderBoxLogicalWidthForBoxSizingGeneric(logicalWidth, computedLogicalWidth, containingBlockLogicalWidth.value)
    }

    /// C++ `RenderBox::adjustBorderBoxLogicalHeightForBoxSizing` implementation.
    @cxx
    @implementation
    public func adjustBorderBoxLogicalHeightForBoxSizing(_ height: WebCore.LayoutUnit) -> WebCore.LayoutUnit {
        let bordersPlusPadding = borderAndPaddingLogicalHeight()
        if self[.Style].boxSizing() == .ContentBox {
            return height + bordersPlusPadding
        }
        return maxLayoutUnit(height, bordersPlusPadding)
    }

    /// C++ `RenderBox::adjustContentBoxLogicalWidthForBoxSizing` implementation.
    @cxx
    @implementation
    public func adjustContentBoxLogicalWidthForBoxSizing(_ logicalWidth: WebCore.RenderBox.NonnegativeLength) -> WebCore.LayoutUnit {
        let width = WebCore.RenderBox.resolveNonnegativeLengthZoom(logicalWidth, styleUsedZoomForLength())
        if self[.Style].boxSizing() == .ContentBox {
            return maxLayoutUnit(WebCore.LayoutUnit(), width)
        }
        return maxLayoutUnit(WebCore.LayoutUnit(), width - borderAndPaddingLogicalWidth())
    }

    /// C++ `RenderBox::adjustContentBoxLogicalWidthForBoxSizing` implementation.
    @cxx
    @implementation
    public func adjustContentBoxLogicalWidthForBoxSizing(_ computedLogicalWidth: WebCore.LayoutUnit) -> WebCore.LayoutUnit {
        if self[.Style].boxSizing() == .ContentBox {
            return maxLayoutUnit(WebCore.LayoutUnit(), computedLogicalWidth)
        }
        return maxLayoutUnit(WebCore.LayoutUnit(), computedLogicalWidth - borderAndPaddingLogicalWidth())
    }

    /// C++ `RenderBox::adjustContentBoxLogicalWidthForBoxSizing` implementation.
    @cxx
    @implementation
    public func adjustContentBoxLogicalWidthForBoxSizing(
        _ logicalWidth: WebCore.Style.PreferredSize,
        _ computedLogicalWidth: WebCore.LayoutUnit,
        _ containingBlockLogicalWidth: WebCore.RenderBox.OptionalLayoutUnit
    ) -> WebCore.LayoutUnit {
        adjustContentBoxLogicalWidthForBoxSizingGeneric(logicalWidth, computedLogicalWidth, containingBlockLogicalWidth.value)
    }

    /// C++ `RenderBox::adjustContentBoxLogicalWidthForBoxSizing` implementation.
    @cxx
    @implementation
    public func adjustContentBoxLogicalWidthForBoxSizing(
        _ logicalWidth: WebCore.Style.MinimumSize,
        _ computedLogicalWidth: WebCore.LayoutUnit,
        _ containingBlockLogicalWidth: WebCore.RenderBox.OptionalLayoutUnit
    ) -> WebCore.LayoutUnit {
        adjustContentBoxLogicalWidthForBoxSizingGeneric(logicalWidth, computedLogicalWidth, containingBlockLogicalWidth.value)
    }

    /// C++ `RenderBox::adjustContentBoxLogicalWidthForBoxSizing` implementation.
    @cxx
    @implementation
    public func adjustContentBoxLogicalWidthForBoxSizing(
        _ logicalWidth: WebCore.Style.MaximumSize,
        _ computedLogicalWidth: WebCore.LayoutUnit,
        _ containingBlockLogicalWidth: WebCore.RenderBox.OptionalLayoutUnit
    ) -> WebCore.LayoutUnit {
        adjustContentBoxLogicalWidthForBoxSizingGeneric(logicalWidth, computedLogicalWidth, containingBlockLogicalWidth.value)
    }

    /// C++ `RenderBox::adjustContentBoxLogicalHeightForBoxSizing` implementation.
    @cxx
    @implementation
    public func adjustContentBoxLogicalHeightForBoxSizing(_ height: WebCore.RenderBox.OptionalLayoutUnit) -> WebCore.LayoutUnit {
        guard var result = height.value else {
            return WebCore.LayoutUnit()
        }
        if self[.Style].boxSizing() == .BorderBox {
            result -= borderAndPaddingLogicalHeight()
        }
        return maxLayoutUnit(WebCore.LayoutUnit(), result)
    }

    /// C++ `RenderBox::adjustIntrinsicLogicalHeightForBoxSizing` implementation.
    @cxx
    @implementation
    public func adjustIntrinsicLogicalHeightForBoxSizingBody(_ height: WebCore.LayoutUnit) -> WebCore.LayoutUnit {
        if self[.Style].boxSizing() == .BorderBox {
            return height + borderAndPaddingLogicalHeight()
        }
        return height
    }

    /// C++ `RenderBox::adjustBorderBoxLogicalHeightForBoxSizing` implementation.
    @cxx
    @implementation
    public func adjustBorderBoxLogicalHeightForBoxSizing(
        _ logicalHeight: WebCore.Style.PreferredSize,
        _ computedLogicalHeight: WebCore.LayoutUnit,
        _ containingBlockLogicalWidth: WebCore.RenderBox.OptionalLayoutUnit
    ) -> WebCore.LayoutUnit {
        adjustBorderBoxLogicalHeightForBoxSizingGeneric(logicalHeight, computedLogicalHeight, containingBlockLogicalWidth.value)
    }

    /// C++ `RenderBox::adjustBorderBoxLogicalHeightForBoxSizing` implementation.
    @cxx
    @implementation
    public func adjustBorderBoxLogicalHeightForBoxSizing(
        _ logicalHeight: WebCore.Style.MinimumSize,
        _ computedLogicalHeight: WebCore.LayoutUnit,
        _ containingBlockLogicalWidth: WebCore.RenderBox.OptionalLayoutUnit
    ) -> WebCore.LayoutUnit {
        adjustBorderBoxLogicalHeightForBoxSizingGeneric(logicalHeight, computedLogicalHeight, containingBlockLogicalWidth.value)
    }

    /// C++ `RenderBox::adjustBorderBoxLogicalHeightForBoxSizing` implementation.
    @cxx
    @implementation
    public func adjustBorderBoxLogicalHeightForBoxSizing(
        _ logicalHeight: WebCore.Style.MaximumSize,
        _ computedLogicalHeight: WebCore.LayoutUnit,
        _ containingBlockLogicalWidth: WebCore.RenderBox.OptionalLayoutUnit
    ) -> WebCore.LayoutUnit {
        adjustBorderBoxLogicalHeightForBoxSizingGeneric(logicalHeight, computedLogicalHeight, containingBlockLogicalWidth.value)
    }

    /// C++ `RenderBox::adjustContentBoxLogicalHeightForBoxSizing` implementation.
    @cxx
    @implementation
    public func adjustContentBoxLogicalHeightForBoxSizing(
        _ logicalHeight: WebCore.Style.PreferredSize,
        _ computedLogicalHeight: WebCore.LayoutUnit,
        _ containingBlockLogicalWidth: WebCore.RenderBox.OptionalLayoutUnit
    ) -> WebCore.LayoutUnit {
        adjustContentBoxLogicalHeightForBoxSizingGeneric(logicalHeight, computedLogicalHeight, containingBlockLogicalWidth.value)
    }

    /// C++ `RenderBox::adjustContentBoxLogicalHeightForBoxSizing` implementation.
    @cxx
    @implementation
    public func adjustContentBoxLogicalHeightForBoxSizing(
        _ logicalHeight: WebCore.Style.MinimumSize,
        _ computedLogicalHeight: WebCore.LayoutUnit,
        _ containingBlockLogicalWidth: WebCore.RenderBox.OptionalLayoutUnit
    ) -> WebCore.LayoutUnit {
        adjustContentBoxLogicalHeightForBoxSizingGeneric(logicalHeight, computedLogicalHeight, containingBlockLogicalWidth.value)
    }

    /// C++ `RenderBox::adjustContentBoxLogicalHeightForBoxSizing` implementation.
    @cxx
    @implementation
    public func adjustContentBoxLogicalHeightForBoxSizing(
        _ logicalHeight: WebCore.Style.MaximumSize,
        _ computedLogicalHeight: WebCore.LayoutUnit,
        _ containingBlockLogicalWidth: WebCore.RenderBox.OptionalLayoutUnit
    ) -> WebCore.LayoutUnit {
        adjustContentBoxLogicalHeightForBoxSizingGeneric(logicalHeight, computedLogicalHeight, containingBlockLogicalWidth.value)
    }

    // Hit Testing
    @inline(always)
    func hitTestVisualOverflowSwift(_ hitTestLocation: WebCore.HitTestLocationView, _ adjustedLocation: WebCore.LayoutPoint) -> Bool {
        if (self as WebCore.RenderObject).isRenderView() {
            return true
        }

        var overflowBox = convertBlockStartRelativeAndPhysical(visualOverflowRectSwift())
        overflowBox.moveBy(adjustedLocation)
        return hitTestLocation.intersects(overflowBox)
    }

    /// C++ `RenderBox::hitTestVisualOverflowBody` implementation.
    @cxx
    @implementation
    public func hitTestVisualOverflowBody(_ hitTestLocation: WebCore.HitTestLocationView, _ accumulatedOffset: WebCore.LayoutPoint) -> Bool
    {
        hitTestVisualOverflowSwift(hitTestLocation, accumulatedOffset + location())
    }

    @inline(always)
    func hitTestClipPathSwift(_ hitTestPoint: WebCore.LayoutPoint, _ adjustedLocation: WebCore.LayoutPoint) -> Bool {
        guard (self as WebCore.RenderElement).hasClipPath() else {
            return true
        }

        let hitTestLocationInLocalCoordinates = hitTestPoint - WebCore.toLayoutSize(adjustedLocation)
        let clipPathKind = styleClipPathKind()
        if clipPathKind == 1 {
            return basicShapeClipPathContainsPoint(hitTestLocationInLocalCoordinates)
        }
        if clipPathKind == 2 {
            return referenceClipPathHitsPoint(hitTestLocationInLocalCoordinates)
        }
        return true
    }

    @inline(always)
    func hitTestClipPathSwift(_ hitTestLocation: WebCore.HitTestLocationView, _ adjustedLocation: WebCore.LayoutPoint) -> Bool {
        hitTestClipPathSwift(hitTestLocation.point(), adjustedLocation)
    }

    /// C++ `RenderBox::hitTestClipPathBody` implementation.
    @cxx
    @implementation
    public func hitTestClipPathBody(_ hitTestLocation: WebCore.HitTestLocationView, _ accumulatedOffset: WebCore.LayoutPoint) -> Bool {
        hitTestClipPathSwift(hitTestLocation, accumulatedOffset + location())
    }

    @inline(always)
    func hitTestBorderRadiusSwift(_ hitTestLocation: WebCore.HitTestLocationView, _ adjustedLocation: WebCore.LayoutPoint) -> Bool {
        if (self as WebCore.RenderObject).isRenderView() || !self[.Style].hasBorderRadius() {
            return true
        }

        var borderRect = borderBoxRect()
        borderRect.moveBy(adjustedLocation)

        return borderShapeIntersectsHitTestLocation(borderRect, hitTestLocation)
    }

    /// C++ `RenderBox::hitTestBorderRadiusBody` implementation.
    @cxx
    @implementation
    public func hitTestBorderRadiusBody(_ hitTestLocation: WebCore.HitTestLocationView, _ accumulatedOffset: WebCore.LayoutPoint) -> Bool {
        hitTestBorderRadiusSwift(hitTestLocation, accumulatedOffset + location())
    }

    /// C++ `RenderBox::nodeAtPointBody` implementation.
    @cxx
    @implementation
    public func nodeAtPointBody(
        _ request: WebCore.HitTestRequest,
        _ result: WebCore.HitTestResultView,
        _ locationInContainer: WebCore.HitTestLocationView,
        _ accumulatedOffset: WebCore.LayoutPoint,
        _ action: WebCore.HitTestAction
    ) -> Bool {
        let adjustedLocation = accumulatedOffset + location()

        // Check kids first.
        var child = lastChild()
        while let current = child {
            if !current.hasLayer()
                && WebCore.RenderBox.hitTestChildAtPoint(current, request, result, locationInContainer, adjustedLocation, action)
            {
                updateHitTestResultAtPoint(result, locationInContainer.point() - WebCore.toLayoutSize(adjustedLocation))
                return true
            }
            child = current.previousSibling()
        }

        // Check our bounds next. For this purpose always assume that we can only be hit in the
        // foreground phase (which is true for replaced elements like images).
        var boundsRect = borderBoxRect()
        boundsRect.moveBy(adjustedLocation)
        if visibleToHitTesting(.init(request)) && action == .Foreground && locationInContainer.intersects(boundsRect) {
            if !hitTestVisualOverflowSwift(locationInContainer, adjustedLocation) {
                return false
            }

            if !hitTestClipPathSwift(locationInContainer, adjustedLocation) {
                return false
            }

            if !hitTestBorderRadiusSwift(locationInContainer, adjustedLocation) {
                return false
            }

            let localPoint = locationInContainer.point() - WebCore.toLayoutSize(adjustedLocation)
            if addHitTestResultNode(result, request, locationInContainer, localPoint, boundsRect) {
                return true
            }
        }

        return nodeAtPointInRenderBoxModelObject(request, result, locationInContainer, accumulatedOffset, action)
    }

    /// C++ `RenderBox::overflowClipRectBody` implementation.
    @cxx
    @implementation
    public func overflowClipRectBody(
        _ location: WebCore.LayoutPoint,
        _ relevancy: WebCore.OverlayScrollbarSizeRelevancy,
        _ phase: WebCore.PaintPhase
    ) -> WebCore.LayoutRect {
        _ = phase
        var clipRect = borderBoxRect()
        clipRect.setLocation(location + clipRect.location() + WebCore.LayoutSize(borderLeft(), borderTop()))
        clipRect.setSize(clipRect.size() - WebCore.LayoutSize(borderLeft() + borderRight(), borderTop() + borderBottom()))
        if self[.Style].overflowX() == .Clip && self[.Style].overflowY() == .Visible {
            clipRect.expandToInfiniteY()
        } else if self[.Style].overflowY() == .Clip && self[.Style].overflowX() == .Visible {
            clipRect.expandToInfiniteX()
        }

        // Subtract out scrollbars if we have them.
        if let scrollableArea = layer()?.scrollableArea() {
            let isHorizontal = (self as WebCore.RenderObject).isHorizontalWritingMode()
            let verticalWidth = WebCore.LayoutUnit(scrollableArea.verticalScrollbarWidth(relevancy, isHorizontal))
            let horizontalHeight = WebCore.LayoutUnit(scrollableArea.horizontalScrollbarHeight(relevancy, isHorizontal))
            if shouldPlaceVerticalScrollbarOnLeft() {
                clipRect.move(verticalWidth, WebCore.LayoutUnit())
            }
            clipRect.contract(verticalWidth, horizontalHeight)
        }

        return clipRect
    }

    /// C++ `RenderBox::shrinkLogicalWidthToAvoidFloats` implementation.
    @cxx
    @implementation
    public func shrinkLogicalWidthToAvoidFloats(
        _ childMarginStart: WebCore.LayoutUnit,
        _ childMarginEnd: WebCore.LayoutUnit,
        _ containingBlock: borrowing WebCore.RenderBlock,
        _ logicalHeight: WebCore.RenderBox.OptionalLayoutUnit
    ) -> WebCore.LayoutUnit {
        let logicalTopPosition = logicalTop()
        let resolvedLogicalHeight = logicalHeight.value ?? containingBlock.logicalHeightForChild(self)
        var result =
            containingBlock.availableLogicalWidthForLine(logicalTopPosition, resolvedLogicalHeight)
            - childMarginStart - childMarginEnd

        let isLogicalLeftInlineStart = (containingBlock as WebCore.RenderObject).writingMode().isLogicalLeftInlineStart()
        // We need to see if margins on either the start side or the end side can contain the floats in question. If they can,
        // then just using the line width is inaccurate. In the case where a float completely fits, we don't need to use the line
        // offset at all, but can instead push all the way to the content edge of the containing block. In the case where the float
        // doesn't fit, we can use the line offset, but we need to grow it by the margin to reflect the fact that the margin was
        // "consumed" by the float. Negative margins aren't consumed by the float, and so we ignore them.
        if childMarginStart.rawValue() > 0 {
            let startContentSide =
                isLogicalLeftInlineStart
                ? containingBlock.logicalLeftOffsetForContent()
                : (containingBlock as WebCore.RenderBox).logicalWidth() - containingBlock.logicalRightOffsetForContent()
            let startContentSideWithMargin = startContentSide + childMarginStart
            let startOffset = containingBlock.startOffsetForLine(logicalTopPosition, resolvedLogicalHeight)
            if startOffset.rawValue() > startContentSideWithMargin.rawValue() {
                result += childMarginStart
            } else {
                result += startOffset - startContentSide
            }
        }

        if childMarginEnd.rawValue() > 0 {
            let endContentSide =
                !isLogicalLeftInlineStart
                ? containingBlock.logicalLeftOffsetForContent()
                : (containingBlock as WebCore.RenderBox).logicalWidth() - containingBlock.logicalRightOffsetForContent()
            let endContentSideWithMargin = endContentSide + childMarginEnd
            let endOffset = containingBlock.endOffsetForLine(logicalTopPosition, resolvedLogicalHeight)
            if endOffset.rawValue() > endContentSideWithMargin.rawValue() {
                result += childMarginEnd
            } else {
                result += endOffset - endContentSide
            }
        }

        return result
    }

    fileprivate func containingBlockLogicalWidthForContentImpl() -> WebCore.LayoutUnit {
        guard let containingBlock = containingBlockForObject() else {
            // Should not be called on detached renderer (e.g. during initial style setting).
            assertionFailure()
            return WebCore.LayoutUnit()
        }

        if (self as WebCore.RenderObject).isOutOfFlowPositioned() {
            return positionedContainingSizes(.Inline).second
        }

        if isGridItem() {
            assert((containingBlock as WebCore.RenderObject).isRenderGrid())
            if let outerGridWidth = gridAreaContentLogicalWidth().value {
                return outerGridWidth.value ?? WebCore.LayoutUnit()
            }
        }

        return containingBlock.contentBoxLogicalWidth()
    }

    /// C++ `RenderBox::containingBlockLogicalWidthForContent` implementation.
    @cxx
    @implementation
    override public func containingBlockLogicalWidthForContent() -> WebCore.LayoutUnit {
        containingBlockLogicalWidthForContentImpl()
    }

    /// C++ `RenderBox::containingBlockLogicalHeightForContent` implementation.
    @cxx
    @implementation
    public func containingBlockLogicalHeightForContent(_ heightType: WebCore.AvailableLogicalHeightType) -> WebCore.LayoutUnit {
        if isGridItem() {
            if let outerGridHeight = gridAreaContentLogicalHeight().value, let resolvedGridHeight = outerGridHeight.value {
                // FIXME: Containing block for a grid item is the grid area it's located in. We need to return whatever
                // height value we get from gridAreaContentLogicalHeight() here, including std::nullopt.
                return resolvedGridHeight
            }
        }

        if let containingBlock = containingBlockForObject() {
            return containingBlock.availableLogicalHeight(heightType)
        }

        assertionFailure()
        return WebCore.LayoutUnit()
    }

    /// C++ `RenderBox::perpendicularContainingBlockLogicalHeight` implementation.
    @cxx
    @implementation
    public func perpendicularContainingBlockLogicalHeight() -> WebCore.LayoutUnit {
        if isGridItem() {
            if let outerGridHeight = gridAreaContentLogicalHeight().value, let resolvedGridHeight = outerGridHeight.value {
                return resolvedGridHeight
            }
        }

        guard let containingBlock = (self as WebCore.RenderObject).containingBlockSwift() else {
            assertionFailure()
            return WebCore.LayoutUnit()
        }
        if let overridingLogicalHeight = containingBlock.overridingBorderBoxLogicalHeight().value {
            return containingBlock.contentBoxLogicalHeight(overridingLogicalHeight)
        }

        let logicalHeight = containingBlock.stylePreferredSize(true, false)

        // FIXME: For now just support fixed heights.  Eventually should support percentage heights as well.
        if let fixedLogicalHeight = logicalHeight.tryFixed().value {
            // Use the content box logical height as specified by the style.
            return containingBlock.adjustContentBoxLogicalHeightForBoxSizingGeneric(
                logicalHeight,
                WebCore.RenderBox.resolveNonnegativeLengthZoom(fixedLogicalHeight, containingBlock.styleUsedZoomForLength()),
                containingBlock.containingBlockLogicalWidthForBoxSizingGeneric(logicalHeight)
            )
        }

        let layoutSize = (self as WebCore.RenderObject).view().frameView().layoutSize()
        let fillFallbackExtent =
            (containingBlock as WebCore.RenderObject).writingMode().isHorizontal()
            ? WebCore.LayoutUnit(layoutSize.height())
            : WebCore.LayoutUnit(layoutSize.width())
        let containingBlockMaxHeight = containingBlock.styleMaximumSize(true, false)
        let containingBlockHasIndefiniteHeight: () -> Bool = {
            // When the containing block's block size is indefinite, the orthogonal
            // child's available inline space is indefinite. Use the viewport fallback
            // per CSS Writing Modes 4, 7.3.1.
            if !logicalHeight.isAuto() {
                return false
            }
            // max-height provides a constraint per the spec's fallback rules.
            if !containingBlockMaxHeight.isNone() && !containingBlockMaxHeight.isMaxContent() {
                return false
            }
            // Quirks mode percentage walk can make auto-height blocks effectively definite.
            if (self as WebCore.RenderObject).document().inQuirksMode() {
                return false
            }
            // Multicol flow threads get their height from the column.
            if (containingBlock as WebCore.RenderObject).isRenderMultiColumnFlow() {
                return false
            }
            // Aspect ratio gives a definite height even with auto.
            if containingBlock.shouldComputeLogicalHeightFromAspectRatio() {
                return false
            }
            return true
        }
        let renderViewBlock = (self as WebCore.RenderObject).view() as WebCore.RenderBlock
        if containingBlockHasIndefiniteHeight() {
            renderViewBlock.addPercentHeightDescendant(self)
            return fillFallbackExtent
        }
        let fillAvailableExtent = containingBlock.availableLogicalHeight(.ExcludeMarginBorderPadding)
        renderViewBlock.addPercentHeightDescendant(self)
        // FIXME: https://bugs.webkit.org/show_bug.cgi?id=158286 We also need to perform the same percentHeightDescendant treatment to the element which dictates the return value for containingBlock()->availableLogicalHeight() above.
        return minLayoutUnit(fillAvailableExtent, fillFallbackExtent)
    }

    /// C++ `RenderBox::fillAvailableMeasure` implementation.
    @cxx
    @implementation
    public func fillAvailableMeasure(_ availableLogicalWidth: WebCore.LayoutUnit) -> WebCore.LayoutUnit {
        fillAvailableMeasureBody(availableLogicalWidth).width
    }

    /// C++ `RenderBox::fillAvailableMeasureBody` implementation.
    @cxx
    @implementation
    public func fillAvailableMeasureBody(_ availableLogicalWidth: WebCore.LayoutUnit) -> WebCore.RenderBox.FillAvailableMeasureResult {
        guard let container = containingBlockForObject() else {
            assertionFailure()
            return WebCore.RenderBox.FillAvailableMeasureResult()
        }
        let isOrthogonalElement =
            (self as WebCore.RenderObject).isHorizontalWritingMode() != (container as WebCore.RenderObject).isHorizontalWritingMode()
        let availableSizeForResolvingMargin = isOrthogonalElement ? self.containingBlockLogicalWidthForContent() : availableLogicalWidth
        let marginStart = evaluatedMinimumMargin(.InlineStart, availableSizeForResolvingMargin)
        let marginEnd = evaluatedMinimumMargin(.InlineEnd, availableSizeForResolvingMargin)
        return WebCore.RenderBox.FillAvailableMeasureResult(
            width: availableLogicalWidth - marginStart - marginEnd,
            marginStart: marginStart,
            marginEnd: marginEnd
        )
    }

    private func computeIntrinsicKeywordLogicalWidthsPair(_ borderAndPadding: WebCore.LayoutUnit) -> WebCore.RenderBox.LayoutUnitPair {
        if shouldComputeLogicalWidthFromAspectRatio() {
            let initialMax = computeLogicalWidthFromAspectRatio() - borderAndPadding
            let adjusted = applyAutomaticContentBasedMinimumSizeBody(initialMax, initialMax)
            return adjusted
        }

        if let renderReplaced = WebCore.RenderBox.asRenderReplaced(self as WebCore.RenderObject) {
            // For replaced elements with an intrinsic aspect ratio (e.g. <img>) and a
            // specified block size, compute the transferred min/max-content inline size
            // through the intrinsic ratio rather than using the raw natural width.
            if let preferredRatio = renderReplaced.preferredAspectRatio().value, stylePreferredSize(true, false).isSpecified() {
                let computedValues = callComputeLogicalHeight(logicalHeight(), logicalTop())
                let contentBlockSize = maxLayoutUnit(WebCore.LayoutUnit(), computedValues.extent - borderAndPaddingLogicalHeight())
                let maxLogicalWidth = WebCore.LayoutUnit(Double(contentBlockSize.toFloat()) * preferredRatio)
                return WebCore.RenderBox.LayoutUnitPair(first: maxLogicalWidth, second: maxLogicalWidth)
            }
        }
        return computeIntrinsicKeywordLogicalWidths()
    }

    /// C++ `RenderBox::computeSizingKeywordLogicalWidthUsing` implementation.
    @cxx
    @implementation
    public func computeSizingKeywordLogicalWidthUsing(
        _ keyword: WebCore.CSS.Keyword.Stretch,
        _ availableLogicalWidth: WebCore.LayoutUnit,
        _ borderAndPadding: WebCore.LayoutUnit
    ) -> WebCore.LayoutUnit {
        _ = keyword
        let measured = fillAvailableMeasureBody(availableLogicalWidth)
        let marginStart = measured.marginStart
        let marginEnd = measured.marginEnd
        var logicalWidthResult = measured.width

        guard let containingBlock = containingBlockForObject() else {
            assertionFailure()
            return logicalWidthResult
        }

        // When the child is orthogonal, its inline axis maps to the parent's block axis.
        // Adjust margins per CSS Sizing 4 §6.1.
        if isOrthogonal(self, containingBlock) {
            let inlineMatchesBlock =
                (self as WebCore.RenderObject).writingMode().inlineDirection()
                == (containingBlock as WebCore.RenderObject).writingMode().blockDirection()
            let adjustedMargin = WebCore.RenderBox.marginForStretchInParentBlockAxis(
                self,
                containingBlock,
                inlineMatchesBlock ? marginStart : marginEnd,
                inlineMatchesBlock ? marginEnd : marginStart
            )
            logicalWidthResult += (marginStart + marginEnd) - adjustedMargin
        }

        // Floats resolve stretch against the containing block (CSS Sizing 4, 6.1), not the space remaining after other floats.
        let isNonFloatingBlockThatAvoidsFloats = !(self as WebCore.RenderObject).isFloating() && avoidsFloats()
        if let block = (containingBlock as WebCore.RenderObject).asRenderBlock(),
            isNonFloatingBlockThatAvoidsFloats,
            block.containsFloats()
        {
            logicalWidthResult = minLayoutUnit(logicalWidthResult, shrinkLogicalWidthToAvoidFloats(marginStart, marginEnd, block, .init()))
        }

        return maxLayoutUnit(borderAndPadding, logicalWidthResult)
    }

    /// C++ `RenderBox::computeSizingKeywordLogicalWidthUsing` implementation.
    @cxx
    @implementation
    public func computeSizingKeywordLogicalWidthUsing(
        _ keyword: WebCore.CSS.Keyword.WebkitFillAvailable,
        _ availableLogicalWidth: WebCore.LayoutUnit,
        _ borderAndPadding: WebCore.LayoutUnit
    ) -> WebCore.LayoutUnit {
        _ = keyword
        // -webkit-fill-available resolves as stretch in the inline axis.
        return computeSizingKeywordLogicalWidthUsing(WebCore.CSS.Keyword.Stretch(), availableLogicalWidth, borderAndPadding)
    }

    /// C++ `RenderBox::computeSizingKeywordLogicalWidthUsing` implementation.
    @cxx
    @implementation
    public func computeSizingKeywordLogicalWidthUsing(
        _ keyword: WebCore.CSS.Keyword.MaxContent,
        _ availableLogicalWidth: WebCore.LayoutUnit,
        _ borderAndPadding: WebCore.LayoutUnit
    ) -> WebCore.LayoutUnit {
        _ = keyword
        _ = availableLogicalWidth
        let widths = computeIntrinsicKeywordLogicalWidthsPair(borderAndPadding)
        return widths.second + borderAndPadding
    }

    /// C++ `RenderBox::computeSizingKeywordLogicalWidthUsing` implementation.
    @cxx
    @implementation
    public func computeSizingKeywordLogicalWidthUsing(
        _ keyword: WebCore.CSS.Keyword.MinContent,
        _ availableLogicalWidth: WebCore.LayoutUnit,
        _ borderAndPadding: WebCore.LayoutUnit
    ) -> WebCore.LayoutUnit {
        _ = keyword
        _ = availableLogicalWidth
        let widths = computeIntrinsicKeywordLogicalWidthsPair(borderAndPadding)
        return widths.first + borderAndPadding
    }

    /// C++ `RenderBox::computeSizingKeywordLogicalWidthUsing` implementation.
    @cxx
    @implementation
    public func computeSizingKeywordLogicalWidthUsing(
        _ keyword: WebCore.CSS.Keyword.MinIntrinsic,
        _ availableLogicalWidth: WebCore.LayoutUnit,
        _ borderAndPadding: WebCore.LayoutUnit
    ) -> WebCore.LayoutUnit {
        _ = keyword
        // Legacy min-intrinsic resolves as min-content.
        return computeSizingKeywordLogicalWidthUsing(WebCore.CSS.Keyword.MinContent(), availableLogicalWidth, borderAndPadding)
    }

    /// C++ `RenderBox::computeSizingKeywordLogicalWidthUsing` implementation.
    @cxx
    @implementation
    public func computeSizingKeywordLogicalWidthUsing(
        _ keyword: WebCore.CSS.Keyword.FitContent,
        _ availableLogicalWidth: WebCore.LayoutUnit,
        _ borderAndPadding: WebCore.LayoutUnit
    ) -> WebCore.LayoutUnit {
        _ = keyword
        let widths = computeIntrinsicKeywordLogicalWidthsPair(borderAndPadding)
        return maxLayoutUnit(
            widths.first + borderAndPadding,
            minLayoutUnit(widths.second + borderAndPadding, fillAvailableMeasure(availableLogicalWidth))
        )
    }

    // fit-content(<length-percentage>) is "min(max-content, max(min-content, stretch(<length-percentage>)))".
    // https://drafts.csswg.org/css-sizing-4/#funcdef-width-fit-content
    /// C++ `RenderBox::computeFitContentFunctionLogicalWidthUsing` implementation.
    @cxx
    @implementation
    public func computeFitContentFunctionLogicalWidthUsing(
        _ argument: WebCore.RenderBox.NonnegativeLengthPercentage,
        _ availableLogicalWidth: WebCore.LayoutUnit,
        _ borderAndPadding: WebCore.LayoutUnit
    ) -> WebCore.LayoutUnit {
        let evaluated = WebCore.RenderBox.evaluateLengthPercentage(argument, availableLogicalWidth, styleUsedZoomForLength())
        let stretchLogicalWidth = adjustBorderBoxLogicalWidthForBoxSizingValue(
            isStretchFunction: true,
            computedLogicalWidth: evaluated,
            containingBlockLogicalWidth: self.containingBlockLogicalWidthForContent()
        )

        let widths = computeIntrinsicKeywordLogicalWidthsPair(borderAndPadding)
        return maxLayoutUnit(
            widths.first + borderAndPadding,
            minLayoutUnit(widths.second + borderAndPadding, stretchLogicalWidth)
        )
    }

    // A fixed argument gives a size that doesn't depend on the available space, so it is also the box's min-content
    // and max-content contribution. A percentage one is left to the caller: "For fit-content(), if the
    // <length-percentage> expression on its own would resolve to the property's initial value, then instead [...]"
    // https://drafts.csswg.org/css-sizing-4/#cyclic-percentage-contribution
    /// C++ `RenderBox::fitContentFunctionContentLogicalWidthContribution` implementation.
    @cxx
    @implementation
    public func fitContentFunctionContentLogicalWidthContribution(
        _ argument: WebCore.RenderBox.NonnegativeLengthPercentage,
        _ minContentLogicalWidth: WebCore.LayoutUnit,
        _ maxContentLogicalWidth: WebCore.LayoutUnit
    ) -> WebCore.RenderBox.OptionalLayoutUnit {
        guard let fixedArgument = argument.tryFixed().value else {
            return .init()
        }

        // Margins resolve against zero in the intrinsic size contributions.
        let evaluated = WebCore.RenderBox.resolveNonnegativeLengthZoom(fixedArgument, styleUsedZoomForLength())
        let stretchBorderBoxLogicalWidth = adjustBorderBoxLogicalWidthForBoxSizingValue(
            isStretchFunction: true,
            computedLogicalWidth: evaluated,
            containingBlockLogicalWidth: WebCore.LayoutUnit()
        )
        let stretchContentLogicalWidth = stretchBorderBoxLogicalWidth - borderAndPaddingLogicalWidth()
        return .init(maxLayoutUnit(minContentLogicalWidth, minLayoutUnit(maxContentLogicalWidth, stretchContentLogicalWidth)))
    }

    private func computeSizingKeywordLogicalWidthUsingGeneric<S: CSSSizingLength>(
        _ logicalWidth: S,
        _ availableLogicalWidth: WebCore.LayoutUnit,
        _ borderAndPadding: WebCore.LayoutUnit
    ) -> WebCore.LayoutUnit {
        if logicalWidth.isFitContentFunction() {
            return computeFitContentFunctionLogicalWidthUsing(logicalWidth.fitContentArgument(), availableLogicalWidth, borderAndPadding)
        }

        let keywordLogicalWidth: WebCore.LayoutUnit
        if logicalWidth.isMinContent() {
            keywordLogicalWidth = computeSizingKeywordLogicalWidthUsing(
                WebCore.CSS.Keyword.MinContent(),
                availableLogicalWidth,
                borderAndPadding
            )
        } else if logicalWidth.isMaxContent() {
            keywordLogicalWidth = computeSizingKeywordLogicalWidthUsing(
                WebCore.CSS.Keyword.MaxContent(),
                availableLogicalWidth,
                borderAndPadding
            )
        } else if logicalWidth.isFitContent() {
            keywordLogicalWidth = computeSizingKeywordLogicalWidthUsing(
                WebCore.CSS.Keyword.FitContent(),
                availableLogicalWidth,
                borderAndPadding
            )
        } else if logicalWidth.isFillAvailable() {
            keywordLogicalWidth = computeSizingKeywordLogicalWidthUsing(
                WebCore.CSS.Keyword.WebkitFillAvailable(),
                availableLogicalWidth,
                borderAndPadding
            )
        } else if logicalWidth.isStretch() {
            keywordLogicalWidth = computeSizingKeywordLogicalWidthUsing(
                WebCore.CSS.Keyword.Stretch(),
                availableLogicalWidth,
                borderAndPadding
            )
        } else if logicalWidth.isMinIntrinsic() {
            keywordLogicalWidth = computeSizingKeywordLogicalWidthUsing(
                WebCore.CSS.Keyword.MinIntrinsic(),
                availableLogicalWidth,
                borderAndPadding
            )
        } else {
            assertionFailure()
            keywordLogicalWidth = WebCore.LayoutUnit()
        }

        if !logicalWidth.isCalcSize() {
            return keywordLogicalWidth
        }

        let keywordContentLogicalWidth = maxLayoutUnit(WebCore.LayoutUnit(), keywordLogicalWidth - borderAndPadding)
        return resolveCalcSizeLogicalWidth(logicalWidth.calcSize(), keywordContentLogicalWidth, availableLogicalWidth) + borderAndPadding
    }

    /// C++ `RenderBox::resolveCalcSizeContentSize` implementation.
    @cxx
    @implementation
    public func resolveCalcSizeContentSize(
        _ calcSize: WebCore.Style.UnevaluatedCalcSize,
        _ keywordContentSize: WebCore.LayoutUnit,
        _ percentResolutionSize: WebCore.LayoutUnit,
        _ borderAndPadding: WebCore.LayoutUnit
    ) -> WebCore.LayoutUnit {
        let isContentBox = self[.Style].boxSizing() == .ContentBox
        let basis = isContentBox ? keywordContentSize : keywordContentSize + borderAndPadding
        let evaluated = calcSize.evaluate(
            Double(percentResolutionSize.toFloat()),
            styleUsedZoomForLength(),
            Double(basis.toFloat())
        )
        let resolved = WebCore.LayoutUnit.fromFloatRound(Float(evaluated))
        return isContentBox ? resolved : maxLayoutUnit(WebCore.LayoutUnit(), resolved - borderAndPadding)
    }

    /// C++ `RenderBox::resolveCalcSizeLogicalWidth` implementation.
    @cxx
    @implementation
    public func resolveCalcSizeLogicalWidth(
        _ calcSize: WebCore.Style.UnevaluatedCalcSize,
        _ keywordContentLogicalWidth: WebCore.LayoutUnit,
        _ percentResolutionLogicalWidth: WebCore.LayoutUnit
    ) -> WebCore.LayoutUnit {
        resolveCalcSizeContentSize(calcSize, keywordContentLogicalWidth, percentResolutionLogicalWidth, borderAndPaddingLogicalWidth())
    }

    /// C++ `RenderBox::resolveCalcSizeLogicalHeight` implementation.
    @cxx
    @implementation
    public func resolveCalcSizeLogicalHeight(
        _ calcSize: WebCore.Style.UnevaluatedCalcSize,
        _ keywordContentLogicalHeight: WebCore.LayoutUnit,
        _ percentageBaseLogicalHeight: WebCore.LayoutUnit
    ) -> WebCore.LayoutUnit {
        resolveCalcSizeContentSize(calcSize, keywordContentLogicalHeight, percentageBaseLogicalHeight, borderAndPaddingLogicalHeight())
    }

    /// C++ `RenderBox::computeSizingKeywordLogicalWidthUsing` implementation.
    @cxx
    @implementation
    public func computeSizingKeywordLogicalWidthUsing(
        _ logicalWidth: WebCore.Style.PreferredSize,
        _ availableLogicalWidth: WebCore.LayoutUnit,
        _ borderAndPadding: WebCore.LayoutUnit
    ) -> WebCore.LayoutUnit {
        computeSizingKeywordLogicalWidthUsingGeneric(logicalWidth, availableLogicalWidth, borderAndPadding)
    }

    /// C++ `RenderBox::computeSizingKeywordLogicalWidthUsing` implementation.
    @cxx
    @implementation
    public func computeSizingKeywordLogicalWidthUsing(
        _ logicalWidth: WebCore.Style.MinimumSize,
        _ availableLogicalWidth: WebCore.LayoutUnit,
        _ borderAndPadding: WebCore.LayoutUnit
    ) -> WebCore.LayoutUnit {
        computeSizingKeywordLogicalWidthUsingGeneric(logicalWidth, availableLogicalWidth, borderAndPadding)
    }

    /// C++ `RenderBox::computeSizingKeywordLogicalWidthUsing` implementation.
    @cxx
    @implementation
    public func computeSizingKeywordLogicalWidthUsing(
        _ logicalWidth: WebCore.Style.MaximumSize,
        _ availableLogicalWidth: WebCore.LayoutUnit,
        _ borderAndPadding: WebCore.LayoutUnit
    ) -> WebCore.LayoutUnit {
        computeSizingKeywordLogicalWidthUsingGeneric(logicalWidth, availableLogicalWidth, borderAndPadding)
    }

    /// C++ `RenderBox::computeSizingKeywordLogicalWidthUsing` implementation.
    @cxx
    @implementation
    public func computeSizingKeywordLogicalWidthUsing(
        _ logicalWidth: WebCore.Style.FlexBasis,
        _ availableLogicalWidth: WebCore.LayoutUnit,
        _ borderAndPadding: WebCore.LayoutUnit
    ) -> WebCore.LayoutUnit {
        computeSizingKeywordLogicalWidthUsingGeneric(logicalWidth, availableLogicalWidth, borderAndPadding)
    }

    private func computeLogicalWidthUsingGeneric<S: CSSSizingLength>(
        _ logicalWidth: S,
        _ availableLogicalWidth: WebCore.LayoutUnit,
        _ containingBlock: borrowing WebCore.RenderBoxModelObject
    ) -> WebCore.LayoutUnit {
        if S.sizingKind == .minimum && logicalWidth.isAutoKeyword() {
            return borderAndPaddingLogicalWidth()
        }

        if logicalWidth.isSpecified() {
            // FIXME: If the containing block flow is perpendicular to our direction we need to use the available logical height instead.
            return adjustBorderBoxLogicalWidthForBoxSizingGeneric(
                logicalWidth,
                logicalWidth.evaluatePercentageHeight(availableHeight: availableLogicalWidth, zoom: styleUsedZoomForLength()),
                containingBlockLogicalWidthForBoxSizingGeneric(logicalWidth)
            )
        }

        if logicalWidth.isStretch() {
            return computeSizingKeywordLogicalWidthUsingGeneric(logicalWidth, availableLogicalWidth, borderAndPaddingLogicalWidth())
        }
        if logicalWidth.isIntrinsic() || logicalWidth.isMinIntrinsic() {
            return logicalWidth.computeIntrinsicWidthInScope(
                on: self,
                availableWidth: availableLogicalWidth,
                borderAndPadding: borderAndPaddingLogicalWidth()
            )
        }

        let measured = fillAvailableMeasureBody(availableLogicalWidth)
        let marginStart = measured.marginStart
        let marginEnd = measured.marginEnd
        var logicalWidthResult = measured.width

        if let block = (containingBlock as WebCore.RenderObject).asRenderBlock(),
            shrinkToAvoidFloats(),
            block.containsFloats()
        {
            logicalWidthResult = minLayoutUnit(logicalWidthResult, shrinkLogicalWidthToAvoidFloats(marginStart, marginEnd, block, .init()))
        }

        if S.sizingKind == .preferred || S.sizingKind == .flexBasis {
            // In calc-size(auto, size * 2), `auto` stands for the width the box would have taken.
            // max-width has no auto, and min-width: auto returned above.
            if logicalWidth.isCalcSize() && logicalWidth.isAutoKeyword() {
                return computeCalcSizeOnAutoLogicalWidth(logicalWidth, logicalWidthResult, availableLogicalWidth)
            }

            if sizesLogicalWidthToFitContent() {
                return maxLayoutUnit(
                    callMinContentLogicalWidthContribution(),
                    minLayoutUnit(callMaxContentLogicalWidthContribution(), logicalWidthResult)
                )
            }
        }

        return logicalWidthResult
    }

    private func computeCalcSizeOnAutoLogicalWidth<S: CSSSizingLength>(
        _ logicalWidth: S,
        _ initialAutoLogicalWidth: WebCore.LayoutUnit,
        _ availableLogicalWidth: WebCore.LayoutUnit
    ) -> WebCore.LayoutUnit {
        var autoLogicalWidth = initialAutoLogicalWidth
        if sizesLogicalWidthToFitContent() {
            let intrinsicWidths = computeIntrinsicLogicalWidthsInScope()
            let borderAndPadding = borderAndPaddingLogicalWidth()
            autoLogicalWidth = maxLayoutUnit(
                intrinsicWidths.first + borderAndPadding,
                minLayoutUnit(intrinsicWidths.second + borderAndPadding, autoLogicalWidth)
            )
        }

        let borderAndPadding = borderAndPaddingLogicalWidth()
        return resolveCalcSizeLogicalWidth(
            logicalWidth.calcSize(),
            maxLayoutUnit(WebCore.LayoutUnit(), autoLogicalWidth - borderAndPadding),
            availableLogicalWidth
        ) + borderAndPadding
    }

    /// C++ `RenderBox::computeLogicalWidthUsing` implementation.
    @cxx
    @implementation
    public func computeLogicalWidthUsing(
        _ logicalWidth: WebCore.Style.PreferredSize,
        _ availableLogicalWidth: WebCore.LayoutUnit,
        _ containingBlock: borrowing WebCore.RenderBoxModelObject
    ) -> WebCore.LayoutUnit {
        computeLogicalWidthUsingGeneric(logicalWidth, availableLogicalWidth, containingBlock)
    }

    /// C++ `RenderBox::computeLogicalWidthUsing` implementation.
    @cxx
    @implementation
    public func computeLogicalWidthUsing(
        _ logicalWidth: WebCore.Style.MinimumSize,
        _ availableLogicalWidth: WebCore.LayoutUnit,
        _ containingBlock: borrowing WebCore.RenderBoxModelObject
    ) -> WebCore.LayoutUnit {
        computeLogicalWidthUsingGeneric(logicalWidth, availableLogicalWidth, containingBlock)
    }

    /// C++ `RenderBox::computeLogicalWidthUsing` implementation.
    @cxx
    @implementation
    public func computeLogicalWidthUsing(
        _ logicalWidth: WebCore.Style.MaximumSize,
        _ availableLogicalWidth: WebCore.LayoutUnit,
        _ containingBlock: borrowing WebCore.RenderBoxModelObject
    ) -> WebCore.LayoutUnit {
        computeLogicalWidthUsingGeneric(logicalWidth, availableLogicalWidth, containingBlock)
    }

    /// C++ `RenderBox::computeLogicalWidthUsing` implementation.
    @cxx
    @implementation
    public func computeLogicalWidthUsing(
        _ logicalWidth: WebCore.Style.FlexBasis,
        _ availableLogicalWidth: WebCore.LayoutUnit,
        _ containingBlock: borrowing WebCore.RenderBoxModelObject
    ) -> WebCore.LayoutUnit {
        computeLogicalWidthUsingGeneric(logicalWidth, availableLogicalWidth, containingBlock)
    }

    /// C++ `RenderBox::isStretchingColumnFlexItem` implementation.
    @cxx
    @implementation
    public func isStretchingColumnFlexItem() -> Bool {
        guard let parentRenderer = (self as WebCore.RenderObject).parent() else {
            return false
        }
        let parentObj = parentRenderer as WebCore.RenderObject
        if parentObj.isRenderDeprecatedFlexibleBox() && WebCore.RenderBox.elementIsDeprecatedColumnStretch(parentRenderer) {
            return true
        }

        // We don't stretch multiline flexboxes because they need to apply line spacing (align-content) first.
        if parentObj.asRenderFlexibleBox() != nil
            && !WebCore.RenderBox.elementIsMultilineFlex(parentRenderer)
            && parentRenderer[.Style].isColumnFlexDirection()
            && hasStretchedLogicalWidth()
        {
            return true
        }
        return false
    }

    /// C++ `RenderBox::sizesLogicalWidthToFitContent` implementation.
    @cxx
    @implementation
    public func sizesLogicalWidthToFitContent() -> Bool {
        let obj = self as WebCore.RenderObject
        // Marquees in WinIE are like a mixture of blocks and inline-blocks.  They size as though they're blocks,
        // but they allow text to sit on the same line as the marquee.
        if obj.isFloating() || (obj.isNonReplacedAtomicInlineLevelBox() && !isHTMLMarquee()) {
            return true
        }

        if isGridItem() {
            return !hasStretchedLogicalWidth()
        }

        // This code may look a bit strange.  Basically width:intrinsic should clamp the size when testing both
        // min-width and width.  max-width is only clamped if it is also intrinsic.
        let logicalWidth = stylePreferredSize(true, true)
        if logicalWidth.isIntrinsicKeyword() {
            return true
        }

        guard let parentRenderer = obj.parent() else {
            assertionFailure()
            return false
        }
        let parentObj = parentRenderer as WebCore.RenderObject

        // Children of a horizontal marquee do not fill the container by default.
        // FIXME: Need to deal with MarqueeDirection::Auto value properly. It could be vertical.
        // FIXME: Think about block-flow here.  Need to find out how marquee direction relates to
        // block-flow (as well as how marquee overflow should relate to block flow).
        // https://bugs.webkit.org/show_bug.cgi?id=46472
        if parentRenderer.isHTMLMarquee() {
            if WebCore.RenderBox.parentMarqueeIsHorizontal(parentRenderer) {
                return true
            }
        }

        // RenderMathMLBlocks take the size of their content, not of their container.
        if parentObj.isRenderMathMLBlock() {
            return true
        }

        // Flexible box items should shrink wrap, so we lay them out at their intrinsic widths.
        // In the case of columns that have a stretch alignment, we layout at the stretched size
        // to avoid an extra layout when applying alignment.
        if parentObj.asRenderFlexibleBox() != nil {
            // For multiline columns, we need to apply align-content first, so we can't stretch now.
            if !parentRenderer[.Style].isColumnFlexDirection() || WebCore.RenderBox.elementIsMultilineFlex(parentRenderer) {
                return true
            }
            if !hasStretchedLogicalWidth() {
                return true
            }
        }

        // Flexible horizontal boxes lay out children at their intrinsic widths.  Also vertical boxes
        // that don't stretch their kids lay out their children at their intrinsic widths.
        // FIXME: Think about block-flow here.
        // https://bugs.webkit.org/show_bug.cgi?id=46473
        if parentObj.isRenderDeprecatedFlexibleBox() && WebCore.RenderBox.elementIsDeprecatedHorizontalOrNonStretch(parentRenderer) {
            return true
        }

        // Button, input, select, textarea, and legend treat width value of 'auto' as 'intrinsic' unless it's in a
        // stretching column flexbox.
        // FIXME: Think about block-flow here.
        // https://bugs.webkit.org/show_bug.cgi?id=46473
        if logicalWidth.isAuto() && !isStretchingColumnFlexItem() && isIntrinsicWidthFormControlElement() {
            return true
        }

        if let cb = containingBlockForObject(),
            obj.isHorizontalWritingMode() != (cb as WebCore.RenderObject).isHorizontalWritingMode()
        {
            return true
        }

        if obj.isOutOfFlowPositioned() && logicalWidth.isAuto() && !shouldComputeLogicalWidthFromAspectRatio() {
            return !hasConstrainedLogicalHorizontalInsets()
        }

        // A block-level box whose justify-self is an explicit alignment (i.e. neither normal nor stretch) is sized to fit-content,
        // so there is free space to align it within its containing block along the inline axis.
        // https://drafts.csswg.org/css-align-3/#justify-block
        let isBlockLevelInFlowBox = !obj.isInline() && !obj.isFloatingOrOutOfFlowPositioned() && !obj.isAnonymous()
        if isBlockLevelInFlowBox,
            let cb = containingBlockForObject(),
            let blockContainer = (cb as WebCore.RenderObject).asRenderBlockFlow()
        {
            if hasExplicitBlockJustifySelf(blockContainer) {
                return true
            }
        }

        return false
    }

    private func computeLogicalHeightUsingGeneric<S: CSSSizingLength>(
        _ logicalHeight: S,
        _ intrinsicContentHeight: WebCore.RenderBox.OptionalLayoutUnit
    ) -> WebCore.RenderBox.OptionalLayoutUnit {
        if let replaced = WebCore.RenderBox.asRenderReplaced(self as WebCore.RenderObject) {
            return optionalLayoutUnit(
                logicalHeight.computeReplacedHeightIfApplicable(on: replaced, borderAndPaddingHeight: borderAndPaddingLogicalHeight())
            )
        }

        // On flex-basis, `auto` means the block size property rather than the height this box would otherwise take.
        let shouldUseBlockSizePropertyForAutoBasis: Bool = {
            // Only the block size property has an auto to stand in for, and only it can be compared with one.
            if S.sizingKind != .preferred {
                return false
            }
            if !logicalHeight.isCalcSize() || !logicalHeight.isAutoKeyword() {
                return false
            }
            guard let overridingLogicalHeight = overridingLogicalHeightForFlexBasisComputation().value,
                logicalHeight.matchesPreferredLogicalHeight(overridingLogicalHeight)
            else {
                return false
            }

            // The same value on both properties would resolve the calculation against its own result.
            let styleLogicalHeight = stylePreferredSize(true, false)
            let styleLogicalHeightResolves = !styleLogicalHeight.isAuto() || styleLogicalHeight.isCalcSize()
            return styleLogicalHeightResolves && !logicalHeight.matchesPreferredLogicalHeight(styleLogicalHeight)
        }()

        let contentHeightForAutoBasis: WebCore.RenderBox.OptionalLayoutUnit = {
            if shouldUseBlockSizePropertyForAutoBasis {
                if let borderBoxLogicalHeight = computeLogicalHeightUsing(stylePreferredSize(true, false), intrinsicContentHeight).value {
                    return .init(maxLayoutUnit(WebCore.LayoutUnit(), borderBoxLogicalHeight - borderAndPaddingLogicalHeight()))
                }
            }
            return intrinsicContentHeight
        }()

        if let computedContentAndScrollbarLogicalHeight = computeContentAndScrollbarLogicalHeightUsing(
            logicalHeight,
            contentHeightForAutoBasis
        ) {
            return .init(
                adjustBorderBoxLogicalHeightForBoxSizingGeneric(
                    logicalHeight,
                    computedContentAndScrollbarLogicalHeight,
                    containingBlockLogicalWidthForBoxSizingGeneric(logicalHeight)
                )
            )
        }
        return .init()
    }

    /// C++ `RenderBox::computeLogicalHeightUsing` implementation.
    @cxx
    @implementation
    public func computeLogicalHeightUsing(
        _ logicalHeight: WebCore.Style.PreferredSize,
        _ intrinsicContentHeight: WebCore.RenderBox.OptionalLayoutUnit
    ) -> WebCore.RenderBox.OptionalLayoutUnit {
        computeLogicalHeightUsingGeneric(logicalHeight, intrinsicContentHeight)
    }

    /// C++ `RenderBox::computeLogicalHeightUsing` implementation.
    @cxx
    @implementation
    public func computeLogicalHeightUsing(
        _ logicalHeight: WebCore.Style.MinimumSize,
        _ intrinsicContentHeight: WebCore.RenderBox.OptionalLayoutUnit
    ) -> WebCore.RenderBox.OptionalLayoutUnit {
        computeLogicalHeightUsingGeneric(logicalHeight, intrinsicContentHeight)
    }

    /// C++ `RenderBox::computeLogicalHeightUsing` implementation.
    @cxx
    @implementation
    public func computeLogicalHeightUsing(
        _ logicalHeight: WebCore.Style.MaximumSize,
        _ intrinsicContentHeight: WebCore.RenderBox.OptionalLayoutUnit
    ) -> WebCore.RenderBox.OptionalLayoutUnit {
        computeLogicalHeightUsingGeneric(logicalHeight, intrinsicContentHeight)
    }

    private func computeContentLogicalHeightGeneric<S: CSSSizingLength>(
        _ logicalHeight: S,
        _ intrinsicContentHeight: WebCore.RenderBox.OptionalLayoutUnit
    ) -> WebCore.RenderBox.OptionalLayoutUnit {
        if let computedContentAndScrollbarLogicalHeight = computeContentAndScrollbarLogicalHeightUsing(
            logicalHeight,
            intrinsicContentHeight
        ) {
            let adjusted =
                adjustContentBoxLogicalHeightForBoxSizingGeneric(
                    logicalHeight,
                    computedContentAndScrollbarLogicalHeight,
                    containingBlockLogicalWidthForBoxSizingGeneric(logicalHeight)
                ) - scrollbarLogicalHeight()
            return .init(maxLayoutUnit(WebCore.LayoutUnit(), adjusted))
        }
        return .init()
    }

    /// C++ `RenderBox::computeContentLogicalHeight` implementation.
    @cxx
    @implementation
    public func computeContentLogicalHeight(
        _ logicalHeight: WebCore.Style.PreferredSize,
        _ intrinsicContentHeight: WebCore.RenderBox.OptionalLayoutUnit
    ) -> WebCore.RenderBox.OptionalLayoutUnit {
        computeContentLogicalHeightGeneric(logicalHeight, intrinsicContentHeight)
    }

    /// C++ `RenderBox::computeContentLogicalHeight` implementation.
    @cxx
    @implementation
    public func computeContentLogicalHeight(
        _ logicalHeight: WebCore.Style.MinimumSize,
        _ intrinsicContentHeight: WebCore.RenderBox.OptionalLayoutUnit
    ) -> WebCore.RenderBox.OptionalLayoutUnit {
        computeContentLogicalHeightGeneric(logicalHeight, intrinsicContentHeight)
    }

    /// C++ `RenderBox::computeContentLogicalHeight` implementation.
    @cxx
    @implementation
    public func computeContentLogicalHeight(
        _ logicalHeight: WebCore.Style.MaximumSize,
        _ intrinsicContentHeight: WebCore.RenderBox.OptionalLayoutUnit
    ) -> WebCore.RenderBox.OptionalLayoutUnit {
        computeContentLogicalHeightGeneric(logicalHeight, intrinsicContentHeight)
    }

    /// C++ `RenderBox::computeContentLogicalHeight` implementation.
    @cxx
    @implementation
    public func computeContentLogicalHeight(
        _ logicalHeight: WebCore.Style.FlexBasis,
        _ intrinsicContentHeight: WebCore.RenderBox.OptionalLayoutUnit
    ) -> WebCore.RenderBox.OptionalLayoutUnit {
        computeContentLogicalHeightGeneric(logicalHeight, intrinsicContentHeight)
    }

    /// C++ `RenderBox::blockAxisMarginForStretch` implementation.
    @cxx
    @implementation
    public func blockAxisMarginForStretch() -> WebCore.LayoutUnit {
        guard let containingBlock = containingBlockForObject() else {
            assertionFailure()
            return WebCore.LayoutUnit()
        }

        let margins = usedBlockDirectionMarginsForContainingBlockWidth()
        let marginLogicalBefore = margins.first
        let marginLogicalAfter = margins.second

        // When the child is non-orthogonal, its block axis maps to the parent's block axis.
        // Adjust margins per CSS Sizing 4 §6.1.
        if !isOrthogonal(self, containingBlock) {
            let blockDirectionsMatch =
                (self as WebCore.RenderObject).writingMode().blockDirection()
                == (containingBlock as WebCore.RenderObject).writingMode().blockDirection()
            return WebCore.RenderBox.marginForStretchInParentBlockAxis(
                self,
                containingBlock,
                blockDirectionsMatch ? marginLogicalBefore : marginLogicalAfter,
                blockDirectionsMatch ? marginLogicalAfter : marginLogicalBefore
            )
        }

        return marginLogicalBefore + marginLogicalAfter
    }

    private func computeSizingKeywordLogicalContentHeightUsingGeneric<S: CSSSizingLength>(
        _ logicalHeight: S,
        _ intrinsicContentHeight: WebCore.RenderBox.OptionalLayoutUnit,
        _ borderAndPadding: WebCore.LayoutUnit
    ) -> WebCore.RenderBox.OptionalLayoutUnit {
        let intrinsicHeightValue = intrinsicContentHeight.value
        let intrinsic: () -> WebCore.LayoutUnit? = {
            if let intrinsicHeightValue {
                return self.adjustIntrinsicLogicalHeightForBoxSizing(intrinsicHeightValue)
            }
            return nil
        }

        let minMaxContent: () -> WebCore.LayoutUnit? = {
            // FIXME: The CSS sizing spec is considering changing what min-content/max-content should resolve to.
            // If that happens, this code will have to change.
            let obj = self as WebCore.RenderObject
            if obj.isRenderImage() {
                let computedFixedLogicalWidth = self.stylePreferredSize(true, true).tryFixed().value
                let preferredRatio = self.preferredAspectRatioAsSize()
                if let computedFixedLogicalWidth, !self.styleHasAspectRatio(), !preferredRatio.isEmpty() {
                    return WebCore.resolveHeightForRatio(
                        self.borderAndPaddingLogicalWidth(),
                        self.borderAndPaddingLogicalHeight(),
                        WebCore.RenderBox.resolveNonnegativeLengthZoom(computedFixedLogicalWidth, self.styleUsedZoomForLength()),
                        Double(preferredRatio.transposedSize().aspectRatio()),
                        .ContentBox
                    )
                }
                let heightFromCrossAxisOverrideAndAspectRatio: () -> WebCore.LayoutUnit? = {
                    // When the width comes from a flex cross-axis override (e.g. stretch in a
                    // column flex container), use it to compute the min-content height through
                    // the aspect ratio.
                    guard self.isFlexItem(),
                        let parentObj = obj.parent(),
                        let flexParent = parentObj.asRenderFlexibleBox(),
                        !WebCore.RenderBox.isFlexContainerHorizontalFlow(flexParent)
                    else {
                        return nil
                    }
                    if let overridingWidth = self.overridingBorderBoxLogicalWidth().value, !preferredRatio.isEmpty() {
                        return WebCore.resolveHeightForRatio(
                            self.borderAndPaddingLogicalWidth(),
                            self.borderAndPaddingLogicalHeight(),
                            self.contentBoxLogicalWidth(overridingWidth),
                            Double(preferredRatio.transposedSize().aspectRatio()),
                            .ContentBox
                        )
                    }
                    return nil
                }
                if let height = heightFromCrossAxisOverrideAndAspectRatio() {
                    return height
                }
            }
            return intrinsic()
        }

        let keywordLogicalHeight: WebCore.LayoutUnit?
        if logicalHeight.isMinContent() || logicalHeight.isMaxContent() {
            keywordLogicalHeight = minMaxContent()
        } else if logicalHeight.isIntrinsicKeyword() || logicalHeight.isMinIntrinsic() || logicalHeight.isFitContent() {
            keywordLogicalHeight = intrinsic()
        } else if logicalHeight.isFillAvailable() {
            // Legacy -webkit-fill-available preserves pre-stretch-keyword behavior:
            // resolve through the containing block chain unconditionally, without the
            // stretch keyword's "indefinite containing block falls back to initial value" rule.
            guard let cb = containingBlockForObject() else {
                assertionFailure()
                return nil
            }
            keywordLogicalHeight = cb.availableLogicalHeight(.ExcludeMarginBorderPadding) - borderAndPadding
        } else if logicalHeight.isStretch() {
            guard let containingBlock = containingBlockForObject() else {
                assertionFailure()
                return nil
            }
            let availableSpace: WebCore.LayoutUnit? = {
                if isGridItem() {
                    if isOrthogonal(self, containingBlock) {
                        return self.containingBlockLogicalWidthForContent()
                    }
                    // gridAreaContentLogicalHeight() is optional<optional<LayoutUnit>>:
                    // - empty outer: not set at all (shouldn't happen for grid items)
                    // - outer set, inner nullopt: grid area height not yet resolved (auto tracks during intrinsic sizing)
                    // - outer set, inner has value: grid area height is definite
                    // When the grid area is not yet resolved, stretch doesn't resolve.
                    guard let outerGridSize = self.gridAreaContentLogicalHeight().value,
                        let innerGridSize = outerGridSize.value
                    else {
                        return nil
                    }
                    return innerGridSize
                }

                if !isOrthogonal(self, containingBlock) {
                    let renderViewBlock = (self as WebCore.RenderObject).view() as WebCore.RenderBlock
                    renderViewBlock.addPercentHeightDescendant(self)
                }
                if !self.isBlockSizeResolvableForStretch() {
                    return nil
                }
                if isOrthogonal(self, containingBlock) {
                    return self.containingBlockLogicalWidthForContent()
                }
                return containingBlock.availableLogicalHeight(.ExcludeMarginBorderPadding)
            }()
            if let availableSpace {
                keywordLogicalHeight = maxLayoutUnit(WebCore.LayoutUnit(), availableSpace - borderAndPadding - blockAxisMarginForStretch())
            } else {
                keywordLogicalHeight = nil
            }
        } else if logicalHeight.isAutoKeyword() {
            if S.sizingKind == .minimum {
                // An automatic minimum is zero, unless it is the flex item's content based minimum.
                if intrinsicHeightValue == nil
                    || !isFlexItem()
                    || !WebCore.RenderBox.flexItemUsesContentBasedMinimumBlockSize(self)
                {
                    keywordLogicalHeight = WebCore.LayoutUnit()
                } else {
                    keywordLogicalHeight = intrinsic()
                }
            } else {
                keywordLogicalHeight = intrinsic()
            }
        } else {
            assertionFailure()
            keywordLogicalHeight = WebCore.LayoutUnit()
        }

        guard let resolvedKeywordHeight = keywordLogicalHeight else {
            return .init()
        }
        if !logicalHeight.isCalcSize() {
            return .init(resolvedKeywordHeight)
        }

        let calcSize = logicalHeight.calcSize()
        let percentageBaseLogicalHeight: WebCore.LayoutUnit = {
            if !calcSize.hasPercentage() {
                return WebCore.LayoutUnit()
            }
            if let resolved = computePercentageLogicalHeight(WebCore.RenderBox.hundredPercentPreferredSize(), .Yes).value {
                return resolved
            }
            if let containingBlock = (self as WebCore.RenderObject).containingBlockSwift() {
                return containingBlock.availableLogicalHeightForPercentageComputation().value ?? WebCore.LayoutUnit()
            }
            return WebCore.LayoutUnit()
        }()
        let keywordContentLogicalHeight = adjustContentBoxLogicalHeightForBoxSizing(optionalLayoutUnit(resolvedKeywordHeight))
        return .init(
            adjustIntrinsicLogicalHeightForBoxSizing(
                resolveCalcSizeLogicalHeight(calcSize, keywordContentLogicalHeight, percentageBaseLogicalHeight)
            )
        )
    }

    /// C++ `RenderBox::computeSizingKeywordLogicalContentHeightUsing` implementation.
    @cxx
    @implementation
    public func computeSizingKeywordLogicalContentHeightUsing(
        _ logicalHeight: WebCore.Style.PreferredSize,
        _ intrinsicContentHeight: WebCore.RenderBox.OptionalLayoutUnit,
        _ borderAndPadding: WebCore.LayoutUnit
    ) -> WebCore.RenderBox.OptionalLayoutUnit {
        computeSizingKeywordLogicalContentHeightUsingGeneric(logicalHeight, intrinsicContentHeight, borderAndPadding)
    }

    /// C++ `RenderBox::computeSizingKeywordLogicalContentHeightUsing` implementation.
    @cxx
    @implementation
    public func computeSizingKeywordLogicalContentHeightUsing(
        _ logicalHeight: WebCore.Style.MinimumSize,
        _ intrinsicContentHeight: WebCore.RenderBox.OptionalLayoutUnit,
        _ borderAndPadding: WebCore.LayoutUnit
    ) -> WebCore.RenderBox.OptionalLayoutUnit {
        computeSizingKeywordLogicalContentHeightUsingGeneric(logicalHeight, intrinsicContentHeight, borderAndPadding)
    }

    /// C++ `RenderBox::computeSizingKeywordLogicalContentHeightUsing` implementation.
    @cxx
    @implementation
    public func computeSizingKeywordLogicalContentHeightUsing(
        _ logicalHeight: WebCore.Style.MaximumSize,
        _ intrinsicContentHeight: WebCore.RenderBox.OptionalLayoutUnit,
        _ borderAndPadding: WebCore.LayoutUnit
    ) -> WebCore.RenderBox.OptionalLayoutUnit {
        computeSizingKeywordLogicalContentHeightUsingGeneric(logicalHeight, intrinsicContentHeight, borderAndPadding)
    }

    /// C++ `RenderBox::computeSizingKeywordLogicalContentHeightUsing` implementation.
    @cxx
    @implementation
    public func computeSizingKeywordLogicalContentHeightUsing(
        _ logicalHeight: WebCore.Style.FlexBasis,
        _ intrinsicContentHeight: WebCore.RenderBox.OptionalLayoutUnit,
        _ borderAndPadding: WebCore.LayoutUnit
    ) -> WebCore.RenderBox.OptionalLayoutUnit {
        computeSizingKeywordLogicalContentHeightUsingGeneric(logicalHeight, intrinsicContentHeight, borderAndPadding)
    }

    private func computeContentAndScrollbarLogicalHeightUsing<S: CSSSizingLength>(
        _ logicalHeight: S,
        _ intrinsicContentHeight: WebCore.RenderBox.OptionalLayoutUnit
    ) -> WebCore.LayoutUnit? {
        let keywordSize: () -> WebCore.LayoutUnit? = {
            // FIXME: The CSS sizing spec is considering changing what min-content/max-content should resolve to.
            // If that happens, this code will have to change.
            logicalHeight.computeSizingKeywordContentHeightDispatch(
                on: self,
                intrinsicContentHeight: intrinsicContentHeight,
                borderAndPadding: self.borderAndPaddingLogicalHeight()
            )
        }

        if let fixedLogicalHeight = logicalHeight.tryFixedDimension() {
            return WebCore.RenderBox.resolveNonnegativeLengthZoom(fixedLogicalHeight, styleUsedZoomForLength())
        }
        if logicalHeight.isPercent() || logicalHeight.isCalculated() {
            return logicalHeight.computePercentageHeightDispatch(on: self)
        }
        if logicalHeight.isCalcSize() {
            let calcSize = logicalHeight.calcSize()
            if !calcSize.behavesAsKeyword() {
                if let result = logicalHeight.computePercentageHeightDispatch(on: self) {
                    return result
                }
                // A percentage basis against an indefinite containing block leaves the function behaving
                // as the basis does.
                if calcSize.basisHasPercentage() {
                    return nil
                }
                // Percentages in the calculation resolve against zero when indefinite.
                return WebCore.RenderBox.evaluateCalcSize(calcSize, WebCore.LayoutUnit(), styleUsedZoomForLength())
            }
        }
        if logicalHeight.isMinContent()
            || logicalHeight.isMaxContent()
            || logicalHeight.isFitContent()
            || logicalHeight.isIntrinsicKeyword()
            || logicalHeight.isMinIntrinsic()
        {
            return keywordSize()
        }
        if logicalHeight.isStretch() {
            if let result = keywordSize() {
                return adjustIntrinsicLogicalHeightForBoxSizing(result)
            }
            return nil
        }
        if logicalHeight.isAutoKeyword() {
            if S.sizingKind != .minimum && !logicalHeight.isCalcSize() {
                return nil
            }
            return keywordSize()
        }
        return nil
    }

    /// C++ `RenderBox::skipContainingBlockForPercentHeightCalculation` implementation.
    @cxx
    @implementation
    public func skipContainingBlockForPercentHeightCalculation(
        _ containingBlock: borrowing WebCore.RenderBox,
        _ isPerpendicularWritingMode: Bool
    ) -> Bool {
        let containingBlock = copy containingBlock
        let cbObj = containingBlock as WebCore.RenderObject
        // Flow threads for multicol or paged overflow should be skipped. They are invisible to the DOM,
        // and percent heights of children should be resolved against the multicol or paged container.
        if cbObj.isRenderFragmentedFlow() && !isPerpendicularWritingMode {
            return true
        }

        // If the writing mode of the containing block is orthogonal to ours, it means
        // that we shouldn't skip anything, since we're going to resolve the
        // percentage height against a containing block *width*.
        if isPerpendicularWritingMode {
            return false
        }

        // Anonymous blocks should not impede percentage resolution on a child.
        // Examples of such anonymous blocks are blocks wrapped around inlines that
        // have block siblings (from the CSS spec) and multicol flow threads (an
        // implementation detail). Another implementation detail, ruby runs, create
        // anonymous inline-blocks, so skip those too. All other types of anonymous
        // objects, such as table-cells and flexboxes, will be treated as if they were
        // non-anonymous.
        if containingBlock.shouldSkipForPercentageResolution() {
            return WebCore.RenderBox.elementStyleIsBlockOrInlineFlowRoot(containingBlock)
        }

        // For quirks mode, we skip most auto-height containing blocks when computing percentages.
        let shouldSkipContainingBlockInQuirksMode: () -> Bool = {
            assert((self as WebCore.RenderObject).document().inQuirksMode())
            if cbObj.isRenderTableCell() {
                return false
            }
            if cbObj.isOutOfFlowPositioned() {
                return false
            }
            if cbObj.isRenderGrid() {
                return false
            }
            if cbObj.isFlexibleBoxIncludingDeprecated() {
                return false
            }
            if cbObj.isRenderView() {
                return false
            }
            if let cbParent = cbObj.parent(),
                (cbParent as WebCore.RenderObject).isRenderReplaced(),
                containingBlock.overridingBorderBoxLogicalHeight().value != nil
            {
                return false
            }
            if !containingBlock.stylePreferredSize(true, false).isAuto() {
                return false
            }
            if containingBlock.isFlexItem(),
                let cbParent = cbObj.parent(),
                let flexParent = cbParent.asRenderFlexibleBox(),
                flexParent.canUseFlexItemForPercentageResolution(containingBlock)
            {
                return false
            }
            return true
        }
        return (self as WebCore.RenderObject).document().inQuirksMode() && shouldSkipContainingBlockInQuirksMode()
    }

    private func computePercentageLogicalHeightGeneric<P: PercentageHeightEvaluatable>(
        _ logicalHeight: P,
        _ updateDescendants: WebCore.RenderBox.UpdatePercentageHeightDescendants
    ) -> WebCore.RenderBox.OptionalLayoutUnit {
        let obj = self as WebCore.RenderObject
        var skippedAutoHeightContainingBlock = false
        var currentContainingBlock = obj.containingBlockSwift()
        var containingBlockChild: WebCore.RenderBox = self
        var rootMarginBorderPaddingHeight = WebCore.LayoutUnit()
        let isHorizontal = obj.isHorizontalWritingMode()
        while let cb = currentContainingBlock,
            !(cb as WebCore.RenderObject).isRenderView(),
            skipContainingBlockForPercentHeightCalculation(cb, isHorizontal != (cb as WebCore.RenderObject).isHorizontalWritingMode())
        {
            let cbObj = cb as WebCore.RenderObject
            if cbObj.isBody() || cbObj.isDocumentElementRenderer() {
                let cbWritingMode = cbObj.writingMode()
                rootMarginBorderPaddingHeight +=
                    cb.marginBefore(cbWritingMode) + cb.marginAfter(cbWritingMode) + cb.borderAndPaddingLogicalHeight()
            }
            skippedAutoHeightContainingBlock = true
            containingBlockChild = cb
            currentContainingBlock = cbObj.containingBlockSwift()
        }
        guard let containingBlock = currentContainingBlock else {
            return .init()
        }
        if updateDescendants == .Yes {
            containingBlock.addPercentHeightDescendant(self)
        }

        let cbObj = containingBlock as WebCore.RenderObject
        if cbObj.isRenderView() && obj.view().frameView().isAutoSizeEnabled() {
            // Dynamic height units like percentage don't play well with autosizing when we don't have a definite viewport size. Let's treat percentage as auto instead.
            return .init()
        }

        if isFlexItem() && isPercentHeightResolveDisabled() {
            return .init()
        }

        let isOrthogonalToContainingBlock = isHorizontal != cbObj.isHorizontalWritingMode()
        var overridingAvailableSize: WebCore.LayoutUnit?
        if isGridItem() {
            let gridSizeOpt = isOrthogonalToContainingBlock ? gridAreaContentLogicalWidth() : gridAreaContentLogicalHeight()
            if let outerGridSize = gridSizeOpt.value {
                guard let innerGridSize = outerGridSize.value else {
                    return .init()
                }
                overridingAvailableSize = innerGridSize
            }
        }
        if cbObj.isRenderTableCell() && !isOrthogonalToContainingBlock {
            if skippedAutoHeightContainingBlock {
                return .init()
            }
            // Table cells violate what the CSS spec says to do with heights. Basically we
            // don't care if the cell specified a height or not. We just always make ourselves
            // be a percentage of the cell's current content height.
            // However, when the cell has an unresolvable percentage height (percentage
            // height on the cell with an auto-height table), we should not use the
            // overriding height from row layout to resolve children's percentage heights.
            let cellHasUnresolvablePercentageHeight =
                containingBlock.stylePreferredSize(true, false).isPercentOrCalculated()
                && WebCore.RenderBox.tableCellTableHasAutoLogicalHeight(containingBlock)
            let tableCellLogicalHeight =
                cellHasUnresolvablePercentageHeight ? nil : containingBlock.overridingBorderBoxLogicalHeight().value
            guard let tableCellLogicalHeight else {
                return WebCore.RenderBox.tableCellShouldHaveZeroInitialSize(containingBlock, self, scrollsOverflowY())
                    ? .init(WebCore.LayoutUnit())
                    : .init()
            }
            // Note: can't use contentBoxLogicalHeight here on table cells due to intrinsic padding.
            overridingAvailableSize =
                tableCellLogicalHeight
                - containingBlock.computedCSSPaddingBefore()
                - containingBlock.computedCSSPaddingAfter()
                - containingBlock.borderLogicalHeight()
                - WebCore.LayoutUnit(containingBlock.scrollbarLogicalHeight())
        }

        var availableHeight: WebCore.LayoutUnit? =
            overridingAvailableSize
            ?? (!isOrthogonalToContainingBlock
                ? containingBlock.availableLogicalHeightForPercentageComputation().value
                : containingBlockChild.containingBlockLogicalWidthForContent())

        let availableHeightForQuirksPercentageResolution: () -> WebCore.LayoutUnit? = {
            // Quirks spec §3.5 step 4: the walk stops at flex containers because they
            // are not block containers. The flex container may have auto height, making
            // availableLogicalHeightForPercentageComputation return nullopt, but during
            // cross-axis stretch layout its used content height is known.
            if availableHeight != nil || !skippedAutoHeightContainingBlock {
                return availableHeight
            }
            guard let flexContainer = cbObj.asRenderFlexibleBox(),
                flexContainer.isInCrossAxisStretchLayout()
            else {
                return nil
            }
            return containingBlock.contentBoxLogicalHeight()
        }
        availableHeight = availableHeightForQuirksPercentageResolution()

        guard let resolvedAvailableHeight = availableHeight else {
            return .init()
        }

        let tablePaddingAdjustment =
            (obj.isRenderTable() && obj.isOutOfFlowPositioned())
            ? (containingBlock.paddingBefore() + containingBlock.paddingAfter())
            : WebCore.LayoutUnit()
        let baseLength = resolvedAvailableHeight - rootMarginBorderPaddingHeight + tablePaddingAdjustment
        var result = logicalHeight.evaluatePercentageHeight(availableHeight: baseLength, zoom: styleUsedZoomForLength())

        // |overridingLogicalHeight| is the maximum height made available by the
        // cell to its percent height children when we decide they can determine the
        // height of the cell. If the percent height child is box-sizing:content-box
        // then we must subtract the border and padding from the cell's
        // |availableHeight| (given by |overridingLogicalHeight|) to arrive
        // at the child's computed height.
        let shouldSubtractBorderAndPadding: Bool = {
            if obj.isRenderTable() {
                return isHTMLTableElement() || self[.Style].boxSizing() == .BorderBox
            }
            return cbObj.isRenderTableCell()
                && !skippedAutoHeightContainingBlock
                && containingBlock.overridingBorderBoxLogicalHeight().value != nil
                && self[.Style].boxSizing() == .ContentBox
        }()
        if shouldSubtractBorderAndPadding {
            result -= borderAndPaddingLogicalHeight()
            return .init(maxLayoutUnit(WebCore.LayoutUnit(), result))
        }
        return .init(result)
    }

    /// C++ `RenderBox::computePercentageLogicalHeight` implementation.
    @cxx
    @implementation
    public func computePercentageLogicalHeight(
        _ logicalHeight: WebCore.Style.PreferredSize,
        _ updateDescendants: WebCore.RenderBox.UpdatePercentageHeightDescendants
    ) -> WebCore.RenderBox.OptionalLayoutUnit {
        let resolved = computePercentageLogicalHeightGeneric(logicalHeight, updateDescendants)
        if resolved.value != nil {
            return resolved
        }
        if self[.Style].hasUsedAppearance() {
            // CSS Sizing 3: an unresolvable percentage behaves as auto.
            // CSS UI 4: widgets are laid out like replaced elements, so auto means intrinsic size.
            let intrinsicHeight = intrinsicLogicalHeight()
            if intrinsicHeight.rawValue() != 0 {
                return .init(intrinsicHeight)
            }
        }
        return .init()
    }

    /// C++ `RenderBox::computePercentageLogicalHeight` implementation.
    @cxx
    @implementation
    public func computePercentageLogicalHeight(
        _ logicalHeight: WebCore.Style.MinimumSize,
        _ updateDescendants: WebCore.RenderBox.UpdatePercentageHeightDescendants
    ) -> WebCore.RenderBox.OptionalLayoutUnit {
        computePercentageLogicalHeightGeneric(logicalHeight, updateDescendants)
    }

    /// C++ `RenderBox::computePercentageLogicalHeight` implementation.
    @cxx
    @implementation
    public func computePercentageLogicalHeight(
        _ logicalHeight: WebCore.Style.MaximumSize,
        _ updateDescendants: WebCore.RenderBox.UpdatePercentageHeightDescendants
    ) -> WebCore.RenderBox.OptionalLayoutUnit {
        computePercentageLogicalHeightGeneric(logicalHeight, updateDescendants)
    }

    /// C++ `RenderBox::computePercentageLogicalHeight` implementation.
    @cxx
    @implementation
    public func computePercentageLogicalHeight(
        _ logicalHeight: WebCore.Style.FlexBasis,
        _ updateDescendants: WebCore.RenderBox.UpdatePercentageHeightDescendants
    ) -> WebCore.RenderBox.OptionalLayoutUnit {
        computePercentageLogicalHeightGeneric(logicalHeight, updateDescendants)
    }

    /// C++ `RenderBox::computePercentageLogicalHeight` implementation.
    @cxx
    @implementation
    public func computePercentageLogicalHeight(
        _ logicalHeight: WebCore.RenderBox.NonnegativePercentage,
        _ updateDescendants: WebCore.RenderBox.UpdatePercentageHeightDescendants
    ) -> WebCore.RenderBox.OptionalLayoutUnit {
        computePercentageLogicalHeightGeneric(logicalHeight, updateDescendants)
    }

    /// C++ `RenderBox::computePercentageLogicalHeight` implementation.
    @cxx
    @implementation
    public func computePercentageLogicalHeight(
        _ logicalHeight: WebCore.RenderBox.NonnegativeCalculation,
        _ updateDescendants: WebCore.RenderBox.UpdatePercentageHeightDescendants
    ) -> WebCore.RenderBox.OptionalLayoutUnit {
        computePercentageLogicalHeightGeneric(logicalHeight, updateDescendants)
    }

    /// C++ `RenderBox::computePercentageLogicalHeight` implementation.
    @cxx
    @implementation
    public func computePercentageLogicalHeight(
        _ logicalHeight: WebCore.Style.UnevaluatedCalcSize,
        _ updateDescendants: WebCore.RenderBox.UpdatePercentageHeightDescendants
    ) -> WebCore.RenderBox.OptionalLayoutUnit {
        computePercentageLogicalHeightGeneric(logicalHeight, updateDescendants)
    }

    fileprivate func availableLogicalHeightImpl(_ heightType: WebCore.AvailableLogicalHeightType) -> WebCore.LayoutUnit {
        constrainContentBoxLogicalHeightByMinMax(availableLogicalHeightUsing(stylePreferredSize(true, false), heightType), .init())
    }

    /// C++ `RenderBox::availableLogicalHeight` implementation.
    @cxx
    @implementation
    public override func availableLogicalHeight(_ heightType: WebCore.AvailableLogicalHeightType) -> WebCore.LayoutUnit {
        availableLogicalHeightImpl(heightType)
    }

    /// C++ `RenderBox::availableLogicalHeightUsing` implementation.
    @cxx
    @implementation
    public func availableLogicalHeightUsing(
        _ logicalHeight: WebCore.Style.PreferredSize,
        _ heightType: WebCore.AvailableLogicalHeightType
    ) -> WebCore.LayoutUnit {
        let obj = self as WebCore.RenderObject
        // We need to stop here, since we don't want to increase the height of the table
        // artificially.  We're going to rely on this cell getting expanded to some new
        // height, and then when we lay out again we'll use the calculation below.
        if obj.isRenderTableCell() && (logicalHeight.isAuto() || logicalHeight.isPercentOrCalculated()) {
            if let overridingLogicalHeight = overridingBorderBoxLogicalHeight().value {
                return overridingLogicalHeight - computedCSSPaddingBefore() - computedCSSPaddingAfter() - borderBefore() - borderAfter()
                    - scrollbarLogicalHeight()
            }
            return self.logicalHeight() - borderAndPaddingLogicalHeight()
        }

        if isFlexItem(),
            let parentObj = obj.parent(),
            let flexParent = parentObj.asRenderFlexibleBox(),
            let usedFlexHeight = flexParent.usedFlexItemOverridingLogicalHeightForPercentageResolution(self).value
        {
            return contentBoxLogicalHeight(usedFlexHeight)
        }

        if shouldComputeLogicalHeightFromAspectRatio() {
            let bpHeight = borderAndPaddingLogicalHeight()
            let borderBoxLogicalHeight = computeBlockSizeFromAspectRatio(
                borderAndPaddingLogicalWidth(),
                bpHeight,
                self[.Style].logicalAspectRatio(),
                self[.Style].boxSizingForAspectRatio(),
                styleAspectRatioIsRatio(),
                logicalWidth(),
                obj.isRenderReplaced()
            )
            if heightType == .ExcludeMarginBorderPadding {
                return borderBoxLogicalHeight - bpHeight
            }
            return borderBoxLogicalHeight
        }

        if logicalHeight.isPercentOrCalculated() && obj.isOutOfFlowPositioned() && !obj.isRenderFragmentedFlow() {
            let containingSizes = positionedContainingSizes(.Block)
            let evaluated = WebCore.RenderBox.evaluatePreferredSize(logicalHeight, containingSizes.first, styleUsedZoomForLength())
            return adjustContentBoxLogicalHeightForBoxSizing(logicalHeight, evaluated, .init(containingSizes.second))
        }

        if let computedContentAndScrollbarLogicalHeight = computeContentAndScrollbarLogicalHeightUsing(logicalHeight, .init()) {
            let adjusted =
                adjustContentBoxLogicalHeightForBoxSizingGeneric(
                    logicalHeight,
                    computedContentAndScrollbarLogicalHeight,
                    containingBlockLogicalWidthForBoxSizingGeneric(logicalHeight)
                ) - scrollbarLogicalHeight()
            return maxLayoutUnit(WebCore.LayoutUnit(), adjusted)
        }

        // Height of absolutely positioned, non-replaced elements section 5.3 rule 5
        // https://www.w3.org/TR/css-position-3/#abs-non-replaced-height
        if let block = obj.asRenderBlock(),
            obj.isOutOfFlowPositioned(),
            stylePreferredSize(true, false).isAuto(),
            hasConstrainedLogicalVerticalInsets()
        {
            let computedValues = block.computeLogicalHeight(block.logicalHeight(), WebCore.LayoutUnit())
            return computedValues.extent - block.borderAndPaddingLogicalHeight() - block.scrollbarLogicalHeight()
        }

        guard let cb = containingBlockForObject() else {
            assertionFailure()
            return WebCore.LayoutUnit()
        }
        var availableHeight =
            isOrthogonal(self, cb)
            ? self.containingBlockLogicalWidthForContent()
            : containingBlockLogicalHeightForContent(heightType)
        if heightType == .ExcludeMarginBorderPadding {
            // FIXME: Margin collapsing hasn't happened yet, so this incorrectly removes collapsed margins.
            let wm = obj.writingMode()
            availableHeight -= marginBefore(wm) + marginAfter(wm) + borderAndPaddingLogicalHeight()
        }
        return availableHeight
    }

    /// C++ `RenderBox::paddingBoxLogicalWidth` implementation.
    @cxx
    @implementation
    public func paddingBoxLogicalWidthBody() -> WebCore.LayoutUnit {
        (self as WebCore.RenderObject).writingMode().isHorizontal() ? self.paddingBoxWidth() : self.paddingBoxHeight()
    }

    /// C++ `RenderBox::paddingBoxLogicalHeight` implementation.
    @cxx
    @implementation
    public func paddingBoxLogicalHeightBody() -> WebCore.LayoutUnit {
        (self as WebCore.RenderObject).writingMode().isHorizontal() ? self.paddingBoxHeight() : self.paddingBoxWidth()
    }

    @inline(always)
    func visualOverflowRectSwift() -> WebCore.LayoutRect {
        hasRenderOverflow() ? visualOverflowRect() : borderBoxRect()
    }

    @inline(always)
    func layoutOverflowRectSwift() -> WebCore.LayoutRect {
        hasRenderOverflow() ? layoutOverflowRect() : blockStartRelativePaddingBoxRectSwift()
    }

    /// C++ `RenderBox::addVisualEffectOverflow` implementation.
    @cxx
    @implementation
    public func addVisualEffectOverflow() {
        let hasBoxShadow = !self[.Style].boxShadowIsNone()
        let hasBorderImageOutsets = self[.Style].hasBorderImageOutsets()
        let hasOutline = self[.Style].hasOutlineInVisualOverflow()
        let hasInflatingFilters = (self as WebCore.RenderElement).hasFilter() && !computeFilterOutsets().isZero()

        if !hasBoxShadow && !hasBorderImageOutsets && !hasOutline && !hasInflatingFilters {
            return
        }

        addVisualOverflowSwift(applyVisualEffectOverflowSwift(borderBoxRect(), WebCore.RenderBox.VisualEffectOverflowOptions()))

        addFragmentsVisualEffectOverflowIfNeeded()
    }

    func applyVisualEffectOverflowSwift(
        _ borderBox: WebCore.LayoutRect,
        _ options: WebCore.RenderBox.VisualEffectOverflowOptions
    ) -> WebCore.LayoutRect {
        var overflowMinX = borderBox.x()
        var overflowMaxX = borderBox.maxX()
        var overflowMinY = borderBox.y()
        var overflowMaxY = borderBox.maxY()

        let wm = (self as WebCore.RenderObject).writingMode()

        // Compute box-shadow overflow first.
        if !self[.Style].boxShadowIsNone() {
            var shadowOutsets = boxShadowOutsetExtent()
            // Box-shadow extent's left and top are negative when extends to left and top, respectively, so negate to convert to outsets.
            shadowOutsets.setLeft(WebCore.LayoutUnit() - shadowOutsets.valueAt(.Left))
            shadowOutsets.setTop(WebCore.LayoutUnit() - shadowOutsets.valueAt(.Top))
            convertOutsetsToOverflowCoordinates(&shadowOutsets, wm)

            overflowMinX = borderBox.x() - shadowOutsets.valueAt(.Left)
            overflowMaxX = borderBox.maxX() + shadowOutsets.valueAt(.Right)
            overflowMinY = borderBox.y() - shadowOutsets.valueAt(.Top)
            overflowMaxY = borderBox.maxY() + shadowOutsets.valueAt(.Bottom)
        }

        // Now compute border-image-outset overflow.
        if self[.Style].hasBorderImageOutsets() {
            var borderOutsets = styleBorderImageOutsets()
            convertOutsetsToOverflowCoordinates(&borderOutsets, wm)

            overflowMinX = minLayoutUnit(overflowMinX, borderBox.x() - borderOutsets.valueAt(.Left))
            overflowMaxX = maxLayoutUnit(overflowMaxX, borderBox.maxX() + borderOutsets.valueAt(.Right))
            overflowMinY = minLayoutUnit(overflowMinY, borderBox.y() - borderOutsets.valueAt(.Top))
            overflowMaxY = maxLayoutUnit(overflowMaxY, borderBox.maxY() + borderOutsets.valueAt(.Bottom))
        }

        if self[.Style].hasOutlineInVisualOverflow() {
            let outlineSize = WebCore.LayoutUnit(Double((self as WebCore.RenderObject).usedStyleOutlineSizeSwift()))
            overflowMinX = minLayoutUnit(overflowMinX, borderBox.x() - outlineSize)
            overflowMaxX = maxLayoutUnit(overflowMaxX, borderBox.maxX() + outlineSize)
            overflowMinY = minLayoutUnit(overflowMinY, borderBox.y() - outlineSize)
            overflowMaxY = maxLayoutUnit(overflowMaxY, borderBox.maxY() + outlineSize)
        }

        if (self as WebCore.RenderElement).hasFilter() && !options.contains(.ExcludeFilterOutsets) {
            var outsets = WebCore.toLayoutBoxExtent(computeFilterOutsets())
            convertOutsetsToOverflowCoordinates(&outsets, wm)

            overflowMinX = minLayoutUnit(overflowMinX, borderBox.x() - outsets.valueAt(.Left))
            overflowMaxX = maxLayoutUnit(overflowMaxX, borderBox.maxX() + outsets.valueAt(.Right))
            overflowMinY = minLayoutUnit(overflowMinY, borderBox.y() - outsets.valueAt(.Top))
            overflowMaxY = maxLayoutUnit(overflowMaxY, borderBox.maxY() + outsets.valueAt(.Bottom))
        }

        // Add in the final overflow with shadows and outsets combined.
        return WebCore.LayoutRect(overflowMinX, overflowMinY, overflowMaxX - overflowMinX, overflowMaxY - overflowMinY)
    }

    /// C++ `RenderBox::applyVisualEffectOverflow` implementation.
    @cxx
    @implementation
    public func applyVisualEffectOverflow(
        _ borderBox: WebCore.LayoutRect,
        _ options: WebCore.RenderBox.VisualEffectOverflowOptions
    ) -> WebCore.LayoutRect {
        applyVisualEffectOverflowSwift(borderBox, options)
    }

    /// C++ `RenderBox::addOverflowFromInFlowChildren` implementation.
    @cxx
    @implementation
    public func addOverflowFromInFlowChildren(_ options: WebCore.RenderBox.ComputeOverflowOptionSet) {
        var child = firstChild()
        while let current = child {
            if !current.isOutsideListMarker() && !current.isFloatingOrOutOfFlowPositioned(),
                let childBox = current.asRenderBox(),
                !(childBox as WebCore.RenderElement).isForceHiddenByLineClamp()
            {
                addOverflowWithRendererOffsetSwift(childBox, childBox.locationOffset(), options)
            }
            child = current.nextSibling()
        }
    }

    /// C++ `RenderBox::addOverflowFromContainedBox` implementation.
    @cxx
    @implementation
    public func addOverflowFromContainedBox(_ child: borrowing WebCore.RenderBox, _ options: WebCore.RenderBox.ComputeOverflowOptionSet) {
        assert(!(child as WebCore.RenderObject).isFloating())
        addOverflowWithRendererOffsetSwift(child, child.locationOffset(), options)
    }

    @inline(never)
    func addOverflowWithRendererOffsetSwift(
        _ renderer: borrowing WebCore.RenderBox,
        _ offsetFromThis: WebCore.LayoutSize,
        _ options: WebCore.RenderBox.ComputeOverflowOptionSet
    ) {
        // Never allow flow threads to propagate overflow up to a parent.
        if renderer.isRenderFragmentedFlow() {
            return
        }

        let selfObj = self as WebCore.RenderObject
        let insideFragmentedFlow = selfObj.fragmentedFlowState() != .NotInsideFlow
        if insideFragmentedFlow {
            addFragmentsOverflowFromChildIfNeeded(renderer, offsetFromThis)
        }

        let wm = selfObj.writingMode()
        if !options.contains(.DoesNotContributeToScrollableOverflow) {
            // Only propagate layout overflow from the child if the child isn't clipping its overflow. If it is, then
            // its overflow is internal to it, and we don't care about it. layoutOverflowRectForPropagation takes care of this
            // and just propagates the border box rect instead.
            var childLayoutOverflowRect = renderer.layoutOverflowRectForPropagationSwift(wm)
            childLayoutOverflowRect.move(offsetFromThis)
            addLayoutOverflowSwift(childLayoutOverflowRect)

            let extendsMargins =
                options.contains(.MarginsExtendLayoutOverflow)
                || options.contains(.MarginsExtendContentAreaX)
                || options.contains(.MarginsExtendContentAreaY)
            if (hasPotentiallyScrollableOverflow() || selfObj.isRenderView()) && extendsMargins {
                addMarginBoxOverflowSwift(renderer, offsetFromThis, options)
            }
        }

        if selfObj.paintContainmentApplies() {
            return
        }

        // Add in visual overflow from the child. Even if the child clips its overflow, it may still
        // have visual overflow of its own set from box shadows or reflections. It is unnecessary to propagate this
        // overflow if we are clipping our own overflow.
        if hasPotentiallyScrollableOverflow() {
            return
        }

        var childVisualOverflowRect = renderer.visualOverflowRectForPropagationSwift(wm)
        childVisualOverflowRect.move(offsetFromThis)
        // If this block is flowed inside a flow thread, make sure its overflow is propagated to the containing fragments.
        let addedToFragments = insideFragmentedFlow && addFragmentsVisualOverflowIfNeeded(childVisualOverflowRect)
        if !addedToFragments
            && renderer.hasSelfPaintingLayer()
            && !(self as WebCore.RenderElement).hasFilter()
        {
            // Update our visual overflow in case the child spills out the block, but only if we were going to paint
            // the child block ourselves.
            return
        }
        addVisualOverflowSwift(childVisualOverflowRect)
    }

    // 'offsetFromThis' is normally the renderer's position (RenderBox::location()).
    // However in case of a float box, it may belong to a different container
    // (but is intrusive to this container hence calling this function),
    // meaning that the renderer's position may not be the same as its actual offset from this container.
    /// C++ `RenderBox::addOverflowWithRendererOffset` implementation.
    @cxx
    @implementation
    public func addOverflowWithRendererOffset(
        _ renderer: borrowing WebCore.RenderBox,
        _ offsetFromThis: WebCore.LayoutSize,
        _ options: WebCore.RenderBox.ComputeOverflowOptionSet
    ) {
        addOverflowWithRendererOffsetSwift(renderer, offsetFromThis, options)
    }

    /// C++ `RenderBox::hasLayoutOverflow` implementation.
    @cxx
    @implementation
    public func hasLayoutOverflow() -> Bool {
        if !hasRenderOverflow() {
            return false
        }
        return !blockStartRelativePaddingBoxRectSwift().contains(layoutOverflowRect())
    }

    /// C++ `RenderBox::allowedLayoutOverflow` implementation.
    @cxx
    @implementation
    public func allowedLayoutOverflowBody() -> WebCore.LayoutOptionalOutsets {
        var allowance = WebCore.LayoutOptionalOutsets()
        let zero = WebCore.RenderBox.OptionalLayoutUnit(WebCore.LayoutUnit())
        let wm = (self as WebCore.RenderObject).writingMode()

        // Overflow is in the block's block-start relative coordinate space and thus is reversed
        // for horizontal-bt and vertical-rl writing modes. This means we can
        // treat horizontal-tb/bt as the same and vertical-lr/rl as the same.
        if wm.isHorizontal() {
            allowance.setTop(zero)
            if wm.isInlineLeftToRight() {
                allowance.setLeft(zero)
            } else {
                allowance.setRight(zero)
            }
        } else {
            allowance.setLeft(zero)
            if wm.isInlineTopToBottom() {
                allowance.setTop(zero)
            } else {
                allowance.setBottom(zero)
            }
        }

        return allowance
    }

    @inline(always)
    func clampToAllowedLayoutOverflowSwift(
        _ rect: WebCore.LayoutRect,
        _ blockStartRelativePaddingBoxRect: WebCore.LayoutRect
    ) -> WebCore.LayoutRect {
        let allowance = allowedLayoutOverflow()
        var clippedRect = rect
        // Non-negative values indicate a limit, let's apply them.
        if let topAllowance = allowance.valueAt(.Top).value {
            clippedRect.shiftYEdgeTo(maxLayoutUnit(rect.y(), blockStartRelativePaddingBoxRect.y() - topAllowance))
        }
        if let bottomAllowance = allowance.valueAt(.Bottom).value {
            clippedRect.shiftMaxYEdgeTo(minLayoutUnit(rect.maxY(), blockStartRelativePaddingBoxRect.maxY() + bottomAllowance))
        }
        if let leftAllowance = allowance.valueAt(.Left).value {
            clippedRect.shiftXEdgeTo(maxLayoutUnit(rect.x(), blockStartRelativePaddingBoxRect.x() - leftAllowance))
        }
        if let rightAllowance = allowance.valueAt(.Right).value {
            clippedRect.shiftMaxXEdgeTo(minLayoutUnit(rect.maxX(), blockStartRelativePaddingBoxRect.maxX() + rightAllowance))
        }
        return clippedRect
    }

    /// C++ `RenderBox::clampToAllowedLayoutOverflow` implementation.
    @cxx
    @implementation
    public func clampToAllowedLayoutOverflow(
        _ rect: WebCore.LayoutRect,
        _ blockStartRelativePaddingBoxRect: WebCore.LayoutRect
    ) -> WebCore.LayoutRect {
        clampToAllowedLayoutOverflowSwift(rect, blockStartRelativePaddingBoxRect)
    }

    @inline(always)
    func addLayoutOverflowSwift(_ rect: WebCore.LayoutRect) {
        let clientBox = blockStartRelativePaddingBoxRectSwift()
        if clientBox.contains(rect) || rect.isEmpty() {
            return
        }

        // For overflow clip objects, we don't want to propagate overflow into unreachable areas.
        if hasPotentiallyScrollableOverflow() || (self as WebCore.RenderObject).isRenderView() {
            let clippedRect = clampToAllowedLayoutOverflowSwift(rect, clientBox)

            // Now re-test with the adjusted rectangle and see if it has become unreachable or fully
            // contained.
            if clientBox.contains(clippedRect) || clippedRect.isEmpty() {
                return
            }

            addOverflowLayoutRect(clippedRect)
        } else {
            addOverflowLayoutRect(rect)
        }
    }

    /// C++ `RenderBox::addLayoutOverflow` implementation.
    @cxx
    @implementation
    public func addLayoutOverflow(_ rect: WebCore.LayoutRect) {
        addLayoutOverflowSwift(rect)
    }

    @inline(always)
    func addVisualOverflowSwift(_ rect: WebCore.LayoutRect) {
        let borderBox = borderBoxRect()
        if borderBox.contains(rect) || rect.isEmpty() {
            return
        }

        addOverflowVisualRect(rect)
    }

    /// C++ `RenderBox::addVisualOverflow` implementation.
    @cxx
    @implementation
    public func addVisualOverflow(_ rect: WebCore.LayoutRect) {
        addVisualOverflowSwift(rect)
    }

    @inline(never)
    func addMarginBoxOverflowSwift(
        _ renderer: borrowing WebCore.RenderBox,
        _ offsetFromThis: WebCore.LayoutSize,
        _ options: WebCore.RenderBox.ComputeOverflowOptionSet
    ) {
        var childMarginRect = renderer.marginBoxRect()
        childMarginRect.move(offsetFromThis)

        let contentArea = scrollableContentAreaOverflowRect()
        if contentArea.contains(childMarginRect) {
            // Quick-check short circuit.
            return
        }

        // Some in-flow boxes (e.g. grid items) only extend the layout overflow edge.
        if options.contains(.MarginsExtendLayoutOverflow) {
            let clippedChildMarginRect = clampToAllowedLayoutOverflowSwift(childMarginRect, blockStartRelativePaddingBoxRectSwift())
            if !layoutOverflowRectSwift().contains(clippedChildMarginRect) {
                addOverflowLayoutRect(clippedChildMarginRect)
            }
            // If you need this to work, remove the return statement.
            assert(!options.contains(.MarginsExtendContentAreaX) && !options.contains(.MarginsExtendContentAreaY))
            return
        }

        // Some in-flow boxes (e.g. flex items) extend the content overflow edge as well.
        if options.contains(.MarginsExtendContentAreaX) && !contentArea.containsX(childMarginRect) {
            addOverflowContentX(childMarginRect)
        }
        if options.contains(.MarginsExtendContentAreaY) && !contentArea.containsY(childMarginRect) {
            addOverflowContentY(childMarginRect)
        }
    }

    /// C++ `RenderBox::addMarginBoxOverflow` implementation.
    @cxx
    @implementation
    public func addMarginBoxOverflow(
        _ renderer: borrowing WebCore.RenderBox,
        _ offsetFromThis: WebCore.LayoutSize,
        _ options: WebCore.RenderBox.ComputeOverflowOptionSet
    ) {
        addMarginBoxOverflowSwift(copy renderer, offsetFromThis, options)
    }

    /// C++ `RenderBox::clearOverflow` implementation.
    @cxx
    @implementation
    public func clearOverflow() {
        resetOverflowStorage()
        clearFragmentsOverflowIfNeeded()
    }

    /// C++ `RenderBox::percentageLogicalHeightIsResolvable` implementation.
    @cxx
    @implementation
    public func percentageLogicalHeightIsResolvable() -> Bool {
        // Do this to avoid duplicating all the logic that already exists when computing an actual percentage height.
        computePercentageLogicalHeight(WebCore.RenderBox.hundredPercentPreferredSize(), .Yes).value != nil
    }

    /// C++ `RenderBox::hasUnsplittableScrollingOverflow` implementation.
    @cxx
    @implementation
    public func hasUnsplittableScrollingOverflow() -> Bool {
        // We will paginate as long as we don't scroll overflow in the pagination direction.
        let isHorizontal = (self as WebCore.RenderObject).isHorizontalWritingMode()
        if (isHorizontal && !scrollsOverflowY()) || (!isHorizontal && !scrollsOverflowX()) {
            return false
        }

        // Fragmenting scrollbars is only problematic in interactive media, e.g. multicol on a
        // screen. If we're printing, which is non-interactive media, we should allow objects with
        // non-visible overflow to be paginated as normally.
        if (self as WebCore.RenderObject).document().printing() {
            return false
        }

        // We do have overflow. We'll still be willing to paginate as long as the block
        // has auto logical height, auto or undefined max-logical-height and a zero or auto min-logical-height.
        // Note this is just a heuristic, and it's still possible to have overflow under these
        // conditions, but it should work out to be good enough for common cases. Paginating overflow
        // with scrollbars present is not the end of the world and is what we used to do in the old model anyway.
        let maxHeight = styleMaximumSize(true, false)
        let minHeight = styleMinimumSize(true, false)
        return stylePreferredSize(true, false).isSpecified()
            || (maxHeight.isSpecified() && (!maxHeight.isPercentOrCalculated() || percentageLogicalHeightIsResolvable()))
            || (minHeight.isSpecified() && minHeight.isPossiblyPositive()
                && (!minHeight.isPercentOrCalculated() || percentageLogicalHeightIsResolvable()))
    }

    /// C++ `RenderBox::isUnsplittableForPagination` implementation.
    @cxx
    @implementation
    public func isUnsplittableForPagination() -> Bool {
        let obj = self as WebCore.RenderObject
        return obj.isBlockLevelReplacedOrAtomicInline()
            || isNonFieldSetFormControlElement()
            || hasUnsplittableScrollingOverflow()
            || (obj.parent() != nil && (self as WebCore.RenderElement).isWritingModeRoot())
            || (obj.isFloating() && styleHasFirstLetterDrop())
            || (self as WebCore.RenderElement).shouldApplySizeContainment()
    }

    /// C++ `RenderBox::lineHeight` implementation.
    @cxx
    @implementation
    public func lineHeight() -> WebCore.LayoutUnit {
        let obj = self as WebCore.RenderObject
        if obj.asRenderBlock() != nil {
            return WebCore.LayoutUnit.fromFloatCeil(firstLineUsedLineHeight())
        }

        if obj.isBlockLevelReplacedOrAtomicInline() {
            let wm = obj.writingMode()
            return marginBefore(wm) + logicalHeight() + marginAfter(wm)
        }

        return WebCore.LayoutUnit()
    }

    @inline(always)
    func applyPaintGeometryTransformToRectSwift(_ initialRect: WebCore.LayoutRect) -> WebCore.LayoutRect {
        // If we are relatively positioned or if we have a transform, then we have to convert
        // this rectangle into physical coordinates, apply relative positioning and transforms
        // to it, and then convert it back.
        // It ensures that the overflow rect tracks the paint geometry and not the inflow layout position.
        let obj = self as WebCore.RenderObject
        let transformed = obj.isTransformed()
        // While a stickily positioned renderer is also inflow positioned, they stretch the overflow rect with their inflow geometry
        // (as opposed to the paint geometry) because they are not stationary.
        let paintGeometryAffectsOverflow = transformed || (obj.isInFlowPositioned() && !obj.isStickilyPositioned())

        if !paintGeometryAffectsOverflow {
            return initialRect
        }

        var rect = convertBlockStartRelativeAndPhysical(initialRect)

        var containerOffset = WebCore.LayoutSize()
        if obj.isInFlowPositioned() {
            containerOffset = (self as WebCore.RenderBoxModelObject).offsetForInFlowPositionSwift()
        }

        if transformed || obj.shouldUseTransformFromContainerSwift(obj.containerSwift()) {
            var transform = WebCore.TransformationMatrix()
            obj.computeTransformFromContainerSwift(containerOffset, into: &transform)
            rect = transform.mapRect(rect)
        } else {
            rect.move(containerOffset)
        }

        // Now we need to convert back.
        return convertBlockStartRelativeAndPhysical(rect)
    }

    /// C++ `RenderBox::applyPaintGeometryTransformToRect` implementation.
    @cxx
    @implementation
    public func applyPaintGeometryTransformToRect(_ initialRect: WebCore.LayoutRect) -> WebCore.LayoutRect {
        applyPaintGeometryTransformToRectSwift(initialRect)
    }

    /// C++ `RenderBox::logicalVisualOverflowRectForPropagation` implementation.
    @cxx
    @implementation
    public func logicalVisualOverflowRectForPropagation(_ parentWritingMode: WebCore.WritingMode) -> WebCore.LayoutRect {
        let rect = visualOverflowRectForPropagationSwift(parentWritingMode)
        if !parentWritingMode.isHorizontal() {
            return rect.transposedRect()
        }
        return rect
    }

    @inline(always)
    func convertRectToParentWritingModeSwift(
        _ initialRect: WebCore.LayoutRect,
        _ parentWritingMode: WebCore.WritingMode
    ) -> WebCore.LayoutRect {
        let wm = (self as WebCore.RenderObject).writingMode()
        // If the writing modes of the child and parent match, then we don't have to
        // do anything fancy. Just return the result.
        if parentWritingMode.blockDirection() == wm.blockDirection() {
            return initialRect
        }

        var rect = initialRect
        // We are putting ourselves into our parent's coordinate space. If there is a flipped block mismatch
        // in a particular axis, then we have to flip the rect along that axis.
        if wm.blockDirection() == .RightToLeft || parentWritingMode.blockDirection() == .RightToLeft {
            rect.setX(borderBoxWidth() - rect.maxX())
        } else if wm.blockDirection() == .BottomToTop || parentWritingMode.blockDirection() == .BottomToTop {
            rect.setY(borderBoxHeight() - rect.maxY())
        }

        return rect
    }

    /// C++ `RenderBox::convertRectToParentWritingMode` implementation.
    @cxx
    @implementation
    public func convertRectToParentWritingMode(
        _ initialRect: WebCore.LayoutRect,
        _ parentWritingMode: WebCore.WritingMode
    ) -> WebCore.LayoutRect {
        convertRectToParentWritingModeSwift(initialRect, parentWritingMode)
    }

    func visualOverflowRectForPropagationSwift(_ parentWritingMode: WebCore.WritingMode) -> WebCore.LayoutRect {
        let rect = applyPaintGeometryTransformToRectSwift(visualOverflowRectSwift())
        return convertRectToParentWritingModeSwift(rect, parentWritingMode)
    }

    /// C++ `RenderBox::visualOverflowRectForPropagation` implementation.
    @cxx
    @implementation
    public func visualOverflowRectForPropagation(_ parentWritingMode: WebCore.WritingMode) -> WebCore.LayoutRect {
        visualOverflowRectForPropagationSwift(parentWritingMode)
    }

    /// C++ `RenderBox::logicalLayoutOverflowRectForPropagation` implementation.
    @cxx
    @implementation
    public func logicalLayoutOverflowRectForPropagation(_ parentWritingMode: WebCore.WritingMode) -> WebCore.LayoutRect {
        let rect = layoutOverflowRectForPropagationSwift(parentWritingMode)
        if !parentWritingMode.isHorizontal() {
            return rect.transposedRect()
        }
        return rect
    }

    func layoutOverflowRectForPropagationSwift(_ parentWritingMode: WebCore.WritingMode) -> WebCore.LayoutRect {
        // Only propagate interior layout overflow if we don't completely clip it.
        var rect = borderBoxRect()
        // As per https://drafts.csswg.org/css-overflow-3/#scrollable, both flex and grid items margins' should contribute to the scrollable overflow area.
        if shouldMarginInlineEndContributeToScrollableOverflow(self) {
            let endMargin = maxLayoutUnit(WebCore.LayoutUnit(), marginEnd(parentWritingMode))
            if parentWritingMode.isHorizontal() {
                rect.setWidth(rect.width() + endMargin)
            } else {
                rect.setHeight(rect.height() + endMargin)
            }
        }

        if !(self as WebCore.RenderElement).shouldApplyLayoutContainment() {
            if hasNonVisibleOverflow() {
                if self[.Style].overflowX() == .Clip && self[.Style].overflowY() == .Visible {
                    var clippedOverflowRect = layoutOverflowRectSwift()
                    clippedOverflowRect.setX(rect.x())
                    clippedOverflowRect.setWidth(rect.width())
                    rect.unite(clippedOverflowRect)
                } else if self[.Style].overflowY() == .Clip && self[.Style].overflowX() == .Visible {
                    var clippedOverflowRect = layoutOverflowRectSwift()
                    clippedOverflowRect.setY(rect.y())
                    clippedOverflowRect.setHeight(rect.height())
                    rect.unite(clippedOverflowRect)
                }
            } else {
                rect.unite(layoutOverflowRectSwift())
            }
        }

        rect = applyPaintGeometryTransformToRectSwift(rect)
        return convertRectToParentWritingModeSwift(rect, parentWritingMode)
    }

    /// C++ `RenderBox::layoutOverflowRectForPropagation` implementation.
    @cxx
    @implementation
    public func layoutOverflowRectForPropagation(_ parentWritingMode: WebCore.WritingMode) -> WebCore.LayoutRect {
        layoutOverflowRectForPropagationSwift(parentWritingMode)
    }

    func blockStartRelativePaddingBoxRectSwift() -> WebCore.LayoutRect {
        // Overflow rectangles are block-start relative, so the block axis coordinate needs converting in vertical-rl and
        // horizontal-bt writing modes. Apart from that, this method does the same as paddingBoxRect().
        var rect = convertBlockStartRelativeAndPhysical(paddingBoxRectIncludingScrollbar())
        if hasNonVisibleOverflow() {
            // Subtract space occupied by scrollbars. They are at their physical edge in this coordinate
            // system, so order is important here: first convert, then subtract scrollbars.
            let vWidth = WebCore.LayoutUnit(resolvedVerticalScrollbarWidthSwift())
            let hHeight = WebCore.LayoutUnit(resolvedHorizontalScrollbarHeightSwift())
            if (self as WebCore.RenderObject).isHorizontalWritingMode() && shouldPlaceVerticalScrollbarOnLeft() {
                rect.move(vWidth, WebCore.LayoutUnit())
            }
            rect.contract(vWidth, hHeight)
        }
        return rect
    }

    /// C++ `RenderBox::blockStartRelativePaddingBoxRect` implementation.
    @cxx
    @implementation
    public func blockStartRelativePaddingBoxRect() -> WebCore.LayoutRect {
        blockStartRelativePaddingBoxRectSwift()
    }

    @inline(always)
    func blockStartRelativeToPhysicalForChildSwift(
        _ child: borrowing WebCore.RenderBox,
        _ point: WebCore.LayoutPoint
    ) -> WebCore.LayoutPoint {
        if !writingMode().isBlockFlipped() {
            return point
        }

        let two = WebCore.LayoutUnit(Int32(2))
        // The child is going to add in its x() and y(), so we have to make sure it ends up in
        // the right place.
        if isHorizontalWritingMode() {
            return WebCore.LayoutPoint(point.x(), point.y() + borderBoxHeight() - child.borderBoxHeight() - (two * child.y()))
        }
        return WebCore.LayoutPoint(point.x() + borderBoxWidth() - child.borderBoxWidth() - (two * child.x()), point.y())
    }

    /// C++ `RenderBox::blockStartRelativeToPhysicalForChild` implementation.
    @cxx
    @implementation
    public override func blockStartRelativeToPhysicalForChild(
        _ child: borrowing WebCore.RenderBox,
        _ point: WebCore.LayoutPoint
    ) -> WebCore.LayoutPoint {
        blockStartRelativeToPhysicalForChildSwift(child, point)
    }

    /// C++ `RenderBox::blockStartRelativeToPhysical` implementation.
    @cxx
    @implementation
    public func blockStartRelativeToPhysical(_ position: WebCore.LayoutUnit) -> WebCore.LayoutUnit {
        if !(self as WebCore.RenderObject).writingMode().isBlockFlipped() {
            return position
        }
        return logicalHeight() - position
    }

    @inline(always)
    func blockStartRelativeToPhysicalPointSwift(_ position: WebCore.LayoutPoint) -> WebCore.LayoutPoint {
        let obj = self as WebCore.RenderObject
        if !obj.writingMode().isBlockFlipped() {
            return position
        }
        return obj.isHorizontalWritingMode()
            ? WebCore.LayoutPoint(position.x(), borderBoxHeight() - position.y())
            : WebCore.LayoutPoint(borderBoxWidth() - position.x(), position.y())
    }

    @inline(always)
    func blockStartRelativeToPhysicalSwift(_ rects: inout WebCore.RenderObject.RepaintRects) {
        let obj = self as WebCore.RenderObject
        if !obj.writingMode().isBlockFlipped() {
            return
        }
        rects.blockStartRelativeToPhysical(borderBoxSize(), obj.isHorizontalWritingMode())
    }

    /// C++ `RenderBox::blockStartRelativeToPhysical` implementation.
    @cxx
    @implementation
    public func blockStartRelativeToPhysical(_ position: WebCore.LayoutPoint) -> WebCore.LayoutPoint {
        blockStartRelativeToPhysicalPointSwift(position)
    }

    /// C++ `RenderBox::blockStartRelativeToPhysical` implementation.
    @cxx
    @implementation
    public func blockStartRelativeToPhysical(_ offset: WebCore.LayoutSize) -> WebCore.LayoutSize {
        let obj = self as WebCore.RenderObject
        if !obj.writingMode().isBlockFlipped() {
            return offset
        }
        return obj.isHorizontalWritingMode()
            ? WebCore.LayoutSize(offset.width(), borderBoxHeight() - offset.height())
            : WebCore.LayoutSize(borderBoxWidth() - offset.width(), offset.height())
    }

    /// C++ `RenderBox::blockStartRelativeToPhysical` implementation.
    @cxx
    @implementation
    public func blockStartRelativeToPhysical(_ position: WebCore.FloatPoint) -> WebCore.FloatPoint {
        let obj = self as WebCore.RenderObject
        if !obj.writingMode().isBlockFlipped() {
            return position
        }
        return obj.isHorizontalWritingMode()
            ? WebCore.FloatPoint(position.x(), borderBoxHeight().toFloat() - position.y())
            : WebCore.FloatPoint(borderBoxWidth().toFloat() - position.x(), position.y())
    }

    func topLeftLocationFromBlockStartRelativeSwift() -> WebCore.LayoutPoint {
        let obj = self as WebCore.RenderObject
        assert(obj.view().frameView().hasFlippedBlockRenderers())

        if obj.isOutOfFlowPositioned() {
            // A box positioned relative to an inline box is converted within the inline box.
            if let container = obj.containerSwift(),
                (container as WebCore.RenderObject).isInlineBox(),
                let inlineBox = container.asRenderBoxModelObject()
            {
                return inlineBox.blockStartRelativeToPhysicalForChild(self, location())
            }
        }

        guard let containerBlock = obj.containingBlockSwift() else {
            return location()
        }
        if WebCore.RenderObject.isSameRenderer(containerBlock as WebCore.RenderObject, obj) {
            return location()
        }
        return containerBlock.blockStartRelativeToPhysicalForChildSwift(self, location())
    }

    @inline(always)
    func topLeftLocationOffsetSwift() -> WebCore.LayoutSize {
        let obj = self as WebCore.RenderObject
        if !obj.view().frameView().hasFlippedBlockRenderers() {
            return locationOffset()
        }
        return WebCore.toLayoutSize(topLeftLocationFromBlockStartRelativeSwift())
    }

    /// C++ `RenderBox::topLeftLocationFromBlockStartRelative` implementation.
    @cxx
    @implementation
    public func topLeftLocationFromBlockStartRelative() -> WebCore.LayoutPoint {
        topLeftLocationFromBlockStartRelativeSwift()
    }

    /// C++ `RenderBox::shouldIgnoreAspectRatio` implementation.
    @cxx
    @implementation
    public func shouldIgnoreAspectRatio() -> Bool {
        !styleHasAspectRatio() || (self as WebCore.RenderObject).isTablePart()
    }

    /// C++ `RenderBox::isBlockSizeResolvableForStretch` implementation.
    @cxx
    @implementation
    public func isBlockSizeResolvableForStretch() -> Bool {
        // css-sizing-4 Section 6.7 defines stretch as behaving like 100%, so stretch
        // resolution shares the percent rule from CSS 2 Section 9.2.1.1.
        guard let containingBlockForStretch = WebCore.RenderBox.containingBlockForStretchResolution(self) else {
            return false
        }

        // The containing block rectangle of an inline box has a definite size.
        if (containingBlockForStretch as WebCore.RenderObject).isInlineBox() {
            return true
        }

        guard let containingBlock = (containingBlockForStretch as WebCore.RenderObject).asRenderBlock() else {
            assertionFailure()
            return false
        }

        // Orthogonal children's block axis maps to the parent's inline axis, which is always definite.
        if isOrthogonal(self, containingBlock) {
            return true
        }

        // The containing block has a directly resolvable height (fixed, percentage, etc.)
        if containingBlock.hasDefiniteLogicalHeight() || containingBlock.stretchesToViewport() {
            return true
        }

        // hasDefiniteLogicalHeight() is timing-dependent for flex items: it returns false during
        // "after main axis item sizing" because the overriding cross size hasn't been set yet.
        // hasDefiniteCrossSizeForFlexItem() answers the same question based purely on style
        // (container cross size is definite + item will be stretched).
        // This only applies when the flex item's block axis is the cross axis (row flex).
        // For column flex, the block axis is the main axis and hasDefiniteLogicalHeight()
        // already gives the correct answer during that phase.
        if containingBlock.isFlexItem() {
            return WebCore.RenderBox.flexItemMainAxisIsInlineAxis(containingBlock)
                && WebCore.RenderBox.flexItemHasDefiniteCrossSize(containingBlock)
        }

        return false
    }

    /// C++ `RenderBox::logicalHeightBehavesAsAuto` implementation.
    @cxx
    @implementation
    public func logicalHeightBehavesAsAuto() -> Bool {
        let height = stylePreferredSize(true, false)
        if height.isAuto() || height.isIntrinsic() || isUnresolveableStretchSize(height) {
            return true
        }
        // A percentage/calc that does not resolve against the containing block behaves as auto. Resolvability
        // is checked from the containing block's style only (hasDefiniteLogicalHeightForPercentageResolutionFromStyle), so this stays
        // side-effect-free (no percent-height descendant registration) and independent of transient layout
        // state - unlike percentageLogicalHeightIsResolvable().
        let obj = self as WebCore.RenderObject
        if !obj.isOutOfFlowPositioned() && height.isPercentOrCalculated() {
            guard let containingBlock = obj.containingBlockSwift() else {
                return false
            }
            return !containingBlock.hasDefiniteLogicalHeightForPercentageResolutionFromStyle()
        }
        return false
    }

    /// C++ `RenderBox::shouldComputeLogicalHeightFromAspectRatio` implementation.
    @cxx
    @implementation
    public func shouldComputeLogicalHeightFromAspectRatio() -> Bool {
        if shouldIgnoreAspectRatio() {
            return false
        }

        if WebCore.RenderBox.shouldComputeLogicalWidthFromAspectRatioAndInsets(self) {
            return false
        }

        let h = stylePreferredSize(true, false)
        return h.isAuto()
            || h.isIntrinsic()
            || isUnresolveableStretchSize(h)
            || (!(self as WebCore.RenderObject).isOutOfFlowPositioned() && h.isPercentOrCalculated()
                && !percentageLogicalHeightIsResolvable())
    }

    /// C++ `RenderBox::hasFullyConstrainedLogicalHeight` implementation.
    @cxx
    @implementation
    public func hasFullyConstrainedLogicalHeight() -> Bool {
        // CSS Sizing 3 section 3.2.1: "If the size is being computed in a context where
        // it is fully constrained (e.g., because both inset properties are specified), the resulting size is definite."
        (self as WebCore.RenderObject).isOutOfFlowPositioned()
            && stylePreferredSize(true, false).isAuto()
            && hasConstrainedLogicalVerticalInsets()
    }

    /// C++ `RenderBox::shouldComputeLogicalWidthFromAspectRatio` implementation.
    @cxx
    @implementation
    public func shouldComputeLogicalWidthFromAspectRatio() -> Bool {
        if shouldIgnoreAspectRatio() {
            return false
        }

        let obj = self as WebCore.RenderObject
        let styleLogicalHeight = stylePreferredSize(true, false)
        if isGridItem() {
            if obj.isRenderReplaced() {
                if hasStretchedLogicalWidth() && hasStretchedLogicalHeight() {
                    return false
                }
            } else if hasStretchedLogicalWidth(.Explicit) {
                return false
            }
            if stylePreferredSize(true, true).isPercentOrCalculated(),
                let parentRenderer = obj.parent(),
                WebCore.RenderBox.elementHasFixedLogicalWidth(parentRenderer)
            {
                return false
            }
        }

        let isResolvablePercentageHeight =
            styleLogicalHeight.isPercentOrCalculated()
            && (obj.isOutOfFlowPositioned() || percentageLogicalHeightIsResolvable())
        return overridingBorderBoxLogicalHeight().value != nil
            || WebCore.RenderBox.shouldComputeLogicalWidthFromAspectRatioAndInsets(self)
            || styleLogicalHeight.isFixed()
            || isResolvablePercentageHeight
            || isResolveableStretchSize(styleLogicalHeight)
    }

    /// C++ `RenderBox::computeLogicalWidthFromAspectRatio` implementation.
    @cxx
    @implementation
    public func computeLogicalWidthFromAspectRatio() -> WebCore.LayoutUnit {
        assert(preferredAspectRatio().value != nil)

        let computedValues = callComputeLogicalHeight(logicalHeight(), logicalTop())
        let logicalHeightForAspectRatio = computedValues.extent
        return inlineSizeFromAspectRatio(
            horizontalBorderAndPaddingExtent(),
            verticalBorderAndPaddingExtent(),
            preferredAspectRatio().value ?? 0.0,
            self[.Style].boxSizingForAspectRatio(),
            styleAspectRatioIsRatio(),
            logicalHeightForAspectRatio,
            (self as WebCore.RenderObject).isRenderReplaced()
        )
    }

    /// C++ `RenderBox::applyAutomaticContentBasedMinimumSizeBody` implementation.
    @cxx
    @implementation
    public func applyAutomaticContentBasedMinimumSizeBody(
        _ initialMinLogicalWidth: WebCore.LayoutUnit,
        _ initialMaxLogicalWidth: WebCore.LayoutUnit
    ) -> WebCore.RenderBox.LayoutUnitPair {
        var minLogicalWidth = initialMinLogicalWidth
        var maxLogicalWidth = initialMaxLogicalWidth
        let logicalMinWidth = styleMinimumSize(true, true)
        if firstChild() == nil || !logicalMinWidth.isAuto() {
            return WebCore.RenderBox.LayoutUnitPair(first: minLogicalWidth, second: maxLogicalWidth)
        }
        // "The automatic minimum size in the ratio-dependent axis of a box with a preferred
        // aspect ratio that is neither a replaced element nor a scroll container is its
        // min-content size capped by its maximum size." https://www.w3.org/TR/css-sizing-4/#aspect-ratio-minimum
        var minContentLogicalWidth = computeIntrinsicKeywordLogicalWidths().first
        if logicalMinWidth.isCalcSize() {
            let calcSizeLogicalMinWidth = logicalMinWidth.calcSize()
            minContentLogicalWidth = resolveCalcSizeLogicalWidth(calcSizeLogicalMinWidth, minContentLogicalWidth, WebCore.LayoutUnit())
        }
        minLogicalWidth = maxLayoutUnit(minLogicalWidth, minContentLogicalWidth)
        maxLogicalWidth = maxLayoutUnit(maxLogicalWidth, minLogicalWidth)
        return WebCore.RenderBox.LayoutUnitPair(first: minLogicalWidth, second: maxLogicalWidth)
    }

    /// C++ `RenderBox::preferredAspectRatio` implementation.
    @cxx
    @implementation
    public func preferredAspectRatioBody() -> WebCore.RenderBox.OptionalDouble {
        if styleHasAspectRatio() {
            return .init(self[.Style].logicalAspectRatio())
        }
        assertionFailure()
        return .init()
    }

    /// C++ `RenderBox::preferredAspectRatioAsSize` implementation.
    @cxx
    @implementation
    public func preferredAspectRatioAsSize() -> WebCore.FloatSize {
        if styleHasAspectRatio() {
            return styleAspectRatioLogicalSize()
        }
        return WebCore.FloatSize()
    }

    /// C++ `RenderBox::applyTransferredMinMaxSizesFromAspectRatioBody` implementation.
    @cxx
    @implementation
    public func applyTransferredMinMaxSizesFromAspectRatioBody(
        _ initialMinContentLogicalWidth: WebCore.LayoutUnit,
        _ initialMaxContentLogicalWidth: WebCore.LayoutUnit
    ) -> WebCore.RenderBox.LayoutUnitPair {
        assert(preferredAspectRatio().value != nil)

        let transferred = computeMinMaxLogicalWidthFromAspectRatio()
        let borderAndPadding = borderAndPaddingLogicalWidth()
        let transferredMin = maxLayoutUnit(transferred.first - borderAndPadding, WebCore.LayoutUnit())
        let transferredMax = maxLayoutUnit(transferred.second - borderAndPadding, WebCore.LayoutUnit())
        let minContentLogicalWidth = clampLayoutUnit(initialMinContentLogicalWidth, transferredMin, transferredMax)
        let maxContentLogicalWidth = clampLayoutUnit(initialMaxContentLogicalWidth, transferredMin, transferredMax)
        return WebCore.RenderBox.LayoutUnitPair(first: minContentLogicalWidth, second: maxContentLogicalWidth)
    }

    /// C++ `RenderBox::computeMinMaxLogicalWidthFromAspectRatio` implementation.
    @cxx
    @implementation
    public func computeMinMaxLogicalWidthFromAspectRatio() -> WebCore.RenderBox.LayoutUnitPair {
        var transferredMinSize = WebCore.LayoutUnit()
        var transferredMaxSize = WebCore.LayoutUnit.max()
        guard let aspectRatio = preferredAspectRatio().value else {
            return WebCore.RenderBox.LayoutUnitPair(first: transferredMinSize, second: transferredMaxSize)
        }

        // Transfer the block axis's own min/max-height only (css-sizing-4 aspect-ratio-size-transfers). constrainLogicalHeightByMinMax()
        // would also apply the min/max-width already transferred to the block axis, sending it back to the inline axis it came from.
        let minHeight = styleMinimumSize(true, false)
        let maxHeight = styleMaximumSize(true, false)
        let isRatio = styleAspectRatioIsRatio()
        let blockMinSize =
            (minHeight.isSpecified() || minHeight.isStretch())
            ? (computeLogicalHeightUsing(minHeight, .init()).value ?? WebCore.LayoutUnit())
            : WebCore.LayoutUnit()
        let isReplaced = (self as WebCore.RenderObject).isRenderReplaced()
        if blockMinSize.rawValue() != 0 {
            transferredMinSize = inlineSizeFromAspectRatio(
                borderAndPaddingLogicalWidth(),
                borderAndPaddingLogicalHeight(),
                aspectRatio,
                self[.Style].boxSizingForAspectRatio(),
                isRatio,
                blockMinSize,
                isReplaced
            )
        }
        if maxHeight.isSpecified() || maxHeight.isStretch() {
            if let blockMaxSize = computeLogicalHeightUsing(maxHeight, .init()).value {
                transferredMaxSize = inlineSizeFromAspectRatio(
                    borderAndPaddingLogicalWidth(),
                    borderAndPaddingLogicalHeight(),
                    aspectRatio,
                    self[.Style].boxSizingForAspectRatio(),
                    isRatio,
                    maxLayoutUnit(blockMaxSize, blockMinSize),
                    isReplaced
                )
            }
        }
        // Spec says the transferred max size should be floored by the transferred min size
        transferredMaxSize = maxLayoutUnit(transferredMinSize, transferredMaxSize)
        return WebCore.RenderBox.LayoutUnitPair(first: transferredMinSize, second: transferredMaxSize)
    }

    /// C++ `RenderBox::computeMinMaxLogicalHeightFromAspectRatio` implementation.
    @cxx
    @implementation
    public func computeMinMaxLogicalHeightFromAspectRatio() -> WebCore.RenderBox.LayoutUnitPair {
        var transferredMinSize = WebCore.LayoutUnit()
        var transferredMaxSize = WebCore.LayoutUnit.max()
        guard let aspectRatio = preferredAspectRatio().value else {
            return WebCore.RenderBox.LayoutUnitPair(first: transferredMinSize, second: transferredMaxSize)
        }

        let isReplaced = (self as WebCore.RenderObject).isRenderReplaced()
        let minWidth = styleMinimumSize(true, true)
        let maxWidth = styleMaximumSize(true, true)
        let isRatio = styleAspectRatioIsRatio()
        if minWidth.isSpecified() || minWidth.isStretch(), let cb = containingBlockForObject() {
            let inlineMinSize = computeLogicalWidthUsing(minWidth, self.containingBlockLogicalWidthForContent(), cb)
            if inlineMinSize.rawValue() > 0 {
                transferredMinSize = computeBlockSizeFromAspectRatio(
                    borderAndPaddingLogicalWidth(),
                    borderAndPaddingLogicalHeight(),
                    aspectRatio,
                    self[.Style].boxSizingForAspectRatio(),
                    isRatio,
                    inlineMinSize,
                    isReplaced
                )
            }
        }

        if maxWidth.isSpecified() || maxWidth.isStretch(), let cb = containingBlockForObject() {
            let inlineMaxSize = computeLogicalWidthUsing(maxWidth, self.containingBlockLogicalWidthForContent(), cb)
            if inlineMaxSize.rawValue() != WebCore.LayoutUnit.max().rawValue() {
                transferredMaxSize = computeBlockSizeFromAspectRatio(
                    borderAndPaddingLogicalWidth(),
                    borderAndPaddingLogicalHeight(),
                    aspectRatio,
                    self[.Style].boxSizingForAspectRatio(),
                    isRatio,
                    inlineMaxSize,
                    isReplaced
                )
            }
        }
        // Spec says the transferred max size should be floored by the transferred min size
        transferredMaxSize = maxLayoutUnit(transferredMinSize, transferredMaxSize)
        return WebCore.RenderBox.LayoutUnitPair(first: transferredMinSize, second: transferredMaxSize)
    }

    /// C++ `RenderBox::hasRelativeDimensions` implementation.
    @cxx
    @implementation
    public func hasRelativeDimensions() -> Bool {
        let h = stylePreferredSize(false, false)
        let w = stylePreferredSize(false, true)
        let maxH = styleMaximumSize(false, false)
        let maxW = styleMaximumSize(false, true)
        let minH = styleMinimumSize(false, false)
        let minW = styleMinimumSize(false, true)
        return h.isPercentOrCalculated() || w.isPercentOrCalculated()
            || maxH.isPercentOrCalculated() || maxW.isPercentOrCalculated()
            || minH.isPercentOrCalculated() || minW.isPercentOrCalculated()
            || h.isStretch() || w.isStretch()
            || maxH.isStretch() || maxW.isStretch()
            || minH.isStretch() || minW.isStretch()
    }

    /// C++ `RenderBox::hasRelativeLogicalHeight` implementation.
    @cxx
    @implementation
    public func hasRelativeLogicalHeightBody() -> Bool {
        let h = stylePreferredSize(true, false)
        let minH = styleMinimumSize(true, false)
        let maxH = styleMaximumSize(true, false)
        return h.isPercentOrCalculated()
            || minH.isPercentOrCalculated()
            || maxH.isPercentOrCalculated()
            || h.isStretch()
            || minH.isStretch()
            || maxH.isStretch()
    }

    /// C++ `RenderBox::hasRelativeLogicalWidth` implementation.
    @cxx
    @implementation
    public func hasRelativeLogicalWidth() -> Bool {
        let w = stylePreferredSize(true, true)
        let minW = styleMinimumSize(true, true)
        let maxW = styleMaximumSize(true, true)
        return w.isPercentOrCalculated()
            || minW.isPercentOrCalculated()
            || maxW.isPercentOrCalculated()
            || w.isStretch()
            || minW.isStretch()
            || maxW.isStretch()
    }

    /// C++ `RenderBox::intrinsicLogicalWidth` implementation.
    @cxx
    @implementation
    public func intrinsicLogicalWidth() -> WebCore.LayoutUnit {
        (self as WebCore.RenderObject).writingMode().isHorizontal() ? intrinsicSize().width() : intrinsicSize().height()
    }

    /// C++ `RenderBox::shouldIgnoreLogicalMinMaxHeightSizes` implementation.
    @cxx
    @implementation
    public func shouldIgnoreLogicalMinMaxHeightSizes() -> Bool {
        let obj = self as WebCore.RenderObject
        if !isFlexItem() {
            return false
        }
        if let parentObj = obj.parent(), let flexBox = parentObj.asRenderFlexibleBox() {
            return flexBox.isComputingFlexBaseSizes()
                && obj.writingMode().isHorizontal() != WebCore.RenderBox.isFlexContainerHorizontalFlow(flexBox)
        }
        assertionFailure()
        return false
    }

    /// C++ `RenderBox::explicitIntrinsicInnerWidth` implementation.
    @cxx
    @implementation
    public func explicitIntrinsicInnerWidth() -> WebCore.RenderBox.OptionalLayoutUnit {
        let obj = self as WebCore.RenderObject
        let elem = self as WebCore.RenderElement
        assert(obj.isHorizontalWritingMode() ? elem.shouldApplySizeOrInlineSizeContainment() : elem.shouldApplySizeContainment())

        let containIntrinsicWidth = styleContainIntrinsicSize(true)
        if containIntrinsicWidth.isNone() {
            return .init()
        }

        if containIntrinsicWidth.hasAuto() && isSkippedContentRootForSwift() {
            // If auto is specified and the element has a last remembered size and is currently skipping its contents,
            // its explicit intrinsic inner size in the corresponding axis is the last remembered size in that axis.
            // https://drafts.csswg.org/css-sizing-4/#intrinsic-size-override
            if let el = (self as WebCore.RenderElement).element() {
                let remembered = obj.isHorizontalWritingMode() ? el.lastRememberedLogicalWidth() : el.lastRememberedLogicalHeight()
                if let width = remembered.value {
                    return .init(width)
                }
            }
        }

        let resolvedLength = styleContainIntrinsicLength(true)
        if resolvedLength.value != nil {
            return resolvedLength
        }

        assert(containIntrinsicWidth.isAutoAndNone())
        return .init()
    }

    /// C++ `RenderBox::explicitIntrinsicInnerHeight` implementation.
    @cxx
    @implementation
    public func explicitIntrinsicInnerHeight() -> WebCore.RenderBox.OptionalLayoutUnit {
        let obj = self as WebCore.RenderObject
        let elem = self as WebCore.RenderElement
        assert(obj.isHorizontalWritingMode() ? elem.shouldApplySizeContainment() : elem.shouldApplySizeOrInlineSizeContainment())

        let containIntrinsicHeight = styleContainIntrinsicSize(false)
        if containIntrinsicHeight.isNone() {
            return .init()
        }

        if containIntrinsicHeight.hasAuto() && isSkippedContentRootForSwift() {
            // If auto is specified and the element has a last remembered size and is currently skipping its contents,
            // its explicit intrinsic inner size in the corresponding axis is the last remembered size in that axis.
            // https://drafts.csswg.org/css-sizing-4/#intrinsic-size-override
            if let el = (self as WebCore.RenderElement).element() {
                let remembered = obj.isHorizontalWritingMode() ? el.lastRememberedLogicalHeight() : el.lastRememberedLogicalWidth()
                if let height = remembered.value {
                    return .init(height)
                }
            }
        }

        let resolvedLength = styleContainIntrinsicLength(false)
        if resolvedLength.value != nil {
            return resolvedLength
        }

        assert(containIntrinsicHeight.isAutoAndNone())
        return .init()
    }

    /// C++ `RenderBox::hasAutoHeightOrContainingBlockWithAutoHeight` implementation.
    @cxx
    @implementation
    public func hasAutoHeightOrContainingBlockWithAutoHeight(
        _ updatePercentageDescendants: WebCore.RenderBox.UpdatePercentageHeightDescendants
    ) -> Bool {
        let obj = self as WebCore.RenderObject
        let logicalHeight = stylePreferredSize(true, false)
        let containingBlock = containingBlockForAutoHeightDetection(logicalHeight)

        if updatePercentageDescendants == .Yes && logicalHeight.isPercentOrCalculated(), let containingBlock {
            containingBlock.addPercentHeightDescendant(self)
        }

        if isFlexItem(),
            let parentObj = obj.parent(),
            let flexParent = parentObj.asRenderFlexibleBox(),
            flexParent.canUseFlexItemForPercentageResolution(self)
        {
            return false
        }

        if isGridItem() {
            if let outerGridHeight = gridAreaContentLogicalHeight().value {
                return outerGridHeight.value == nil
            }
        }

        let isOutOfFlowPositionedWithImplicitHeight =
            obj.isOutOfFlowPositioned()
            && hasConstrainedLogicalVerticalInsets()
        if logicalHeight.isAuto() && !isOutOfFlowPositionedWithImplicitHeight {
            return true
        }

        // We need the containing block to have a definite block-size in order to resolve the block-size of the descendant,
        // except when in quirks mode. Flexboxes follow strict behavior even in quirks mode, though.
        guard let containingBlock else {
            return false
        }
        if (self as WebCore.RenderObject).document().inQuirksMode()
            && !(containingBlock as WebCore.RenderObject).isFlexibleBoxIncludingDeprecated()
        {
            return false
        }

        return !containingBlock.hasDefiniteLogicalHeight()
    }

    /// C++ `RenderBox::overflowChangesMayAffectLayout` implementation.
    @cxx
    @implementation
    public override func overflowChangesMayAffectLayout() -> Bool {
        if self[.Style].overflowY() != .Auto && self[.Style].overflowX() != .Auto {
            return false
        }

        if self[.Style].usesLegacyScrollbarStyle() {
            return true
        }

        // FIXME: Bug 273167
        if WebCore.RenderBox.isNonMockIOSTheme() {
            return false
        }
        return (self as WebCore.RenderObject).page().scrollbarStyle() != .Overlay
    }

    func localOutlineBoundsRepaintRectSwift() -> WebCore.LayoutRect {
        applyVisualEffectOverflow(borderBoundingBox(), WebCore.RenderBox.VisualEffectOverflowOptions())
    }

    /// C++ `RenderBox::localOutlineBoundsRepaintRect` implementation.
    @cxx
    @implementation
    public func localOutlineBoundsRepaintRect() -> WebCore.LayoutRect {
        localOutlineBoundsRepaintRectSwift()
    }

    /// C++ `RenderBox::localRectsForRepaint` implementation.
    @cxx
    @implementation
    public override func localRectsForRepaint(_ repaintOutlineBounds: WebCore.RepaintOutlineBounds) -> WebCore.RenderObject.RepaintRects {
        localRectsForRepaintBoxSwift(repaintOutlineBounds)
    }

    /// C++ `RenderBox::applyCachedClipAndScrollPosition` body implementation.
    @cxx
    @implementation
    public func applyCachedClipAndScrollPositionBody(
        _ initialRects: WebCore.RenderObject.RepaintRects,
        _ container: WebCore.RenderLayerModelObject?,
        _ contextOptions: UInt8,
        _ hasScrollContainerClipRectAdjuster: Bool
    ) -> WebCore.RenderObject.OptionalRepaintRects {
        var rects = initialRects
        let intersects = applyCachedClipAndScrollPositionSwift(&rects, container, contextOptions, hasScrollContainerClipRectAdjuster)
        return intersects ? WebCore.RenderObject.OptionalRepaintRects(rects) : WebCore.RenderObject.OptionalRepaintRects()
    }

    /// C++ `RenderBox::computeVisibleRectsUsingPaintOffset` implementation.
    @cxx
    @implementation
    public override func computeVisibleRectsUsingPaintOffset(
        _ rects: WebCore.RenderObject.RepaintRects
    ) -> WebCore.RenderObject.RepaintRects {
        (self as WebCore.RenderBoxModelObject).computeVisibleRectsUsingPaintOffsetSwift(rects)
    }
}

// Size of border belt for autoscroll. When mouse pointer in border belt,
// autoscroll is started.
private let autoscrollBeltSize: Int32 = 20
private let backgroundObscurationTestMaxDepth: UInt32 = 4

private func shouldFlipBeforeAfterMargins(
    _ containingBlockWritingMode: WebCore.WritingMode,
    _ childWritingMode: WebCore.WritingMode
) -> Bool {
    assert(containingBlockWritingMode.isOrthogonal(childWritingMode))
    let childBlockFlowDirection = childWritingMode.blockDirection()
    var shouldFlip = false
    switch containingBlockWritingMode.blockDirection() {
    case .TopToBottom:
        shouldFlip = childBlockFlowDirection == .RightToLeft
    case .BottomToTop:
        shouldFlip = childBlockFlowDirection == .RightToLeft
    case .RightToLeft:
        shouldFlip = childBlockFlowDirection == .BottomToTop
    case .LeftToRight:
        shouldFlip = childBlockFlowDirection == .BottomToTop
    @unknown default:
        shouldFlip = false
    }

    if containingBlockWritingMode.isInlineFlipped() {
        shouldFlip = !shouldFlip
    }

    return shouldFlip
}

@inline(always)
private func getScrollableContainingBlockRange(
    _ containingBlock: WebCore.RenderBox,
    _ physicalAxis: WebCore.BoxAxis
) -> WebCore.LayoutRange {
    if physicalAxis == .Horizontal {
        // PositionedLayoutConstraints expects us to not have adjusted for left-side scrollbars yet.
        // FIXME: Get PositionedLayoutConstraints to work in pre-corrected coordinates instead of doing "fixup" afterwards.
        var range = containingBlock.scrollablePaddingAreaOverflowRect().xRange()
        if (containingBlock as WebCore.RenderObject).isHorizontalWritingMode()
            && containingBlock.shouldPlaceVerticalScrollbarOnLeft()
        {
            range.moveBy(WebCore.LayoutUnit(-containingBlock.verticalScrollbarWidth()))
        }
        return range
    }
    return containingBlock.scrollablePaddingAreaOverflowRect().yRange()
}

private enum PositionedSizingKind {
    case preferred
    case minimum
    case maximum
}

extension WebCore.RenderBox {
    private static func outermostBlockContainingFloatingObject(_ box: WebCore.RenderBox) -> WebCore.RenderBlockFlow? {
        assert((box as WebCore.RenderObject).isFloating())
        var parentBlock: WebCore.RenderBlockFlow?
        var current = (box as WebCore.RenderObject).parent()
        while let ancestor = current {
            if let blockFlow = ancestor.asRenderBlockFlow() {
                if parentBlock == nil || blockFlow.containsFloat(box) {
                    parentBlock = blockFlow
                }
            }
            current = (ancestor as WebCore.RenderObject).parent()
        }
        return parentBlock
    }

    private static func isCandidateForOpaquenessTest(_ childBox: WebCore.RenderBox) -> Bool {
        let childObj = childBox as WebCore.RenderObject
        if childObj[.Style].position() != .Static {
            let cb = childObj.containingBlock()
            let parent = childObj.parent()
            if !WebCore.RenderObject.isSameRenderer(cb, parent) {
                return false
            }
        }
        if !(!childBox.isForceHiddenByLineClamp() && !childBox[.Style].isForceHidden() && childBox[.Style].visibility() == .Visible) {
            return false
        }
        if !childObj[.Style].shapeOutsideIsNone() {
            return false
        }
        if (childBox as WebCore.RenderElement).hasClip() {
            return false
        }
        if childBox.borderBoxWidth().rawValue() == 0 || childBox.borderBoxHeight().rawValue() == 0 {
            return false
        }
        if let childLayer = (childBox as WebCore.RenderLayerModelObject).layer() {
            if childLayer.isComposited() {
                return false
            }
            // FIXME: Deal with z-index.
            if !childObj[.Style].usedZIndexIsAuto() {
                return false
            }
            if childLayer.isTransformed() || childLayer.isTransparent() || childLayer.hasFilter() {
                return false
            }
            if !childBox.scrollPosition().isZero() {
                return false
            }
        }
        return true
    }

    // MARK: - Lifecycle & Fragmentation

    fileprivate func willBeDestroyedImpl() {
        let obj = self as WebCore.RenderObject
        if isAutoscrollRendererInFrameEventHandler() {
            stopFrameEventHandlerAutoscrollTimer()
        }

        if hasInitializedStyle() {
            if !self[.Style].scrollSnapAlignIsNone() {
                obj.view().unregisterBoxWithScrollSnapPositions(self)
            }
            let containerType = self[.Style].containerType()
            if containerType.hasSizeContainment() {
                obj.view().unregisterContainerQueryBox(self)
            }
            if containerType.hasScrollState() {
                obj.view().unregisterScrollStateQueryBox(self)
            }
            if !self[.Style].anchorNamesIsNone() {
                obj.view().unregisterAnchor(self)
            }
            if !self[.Style].positionTryFallbacksIsNone() {
                obj.view().unregisterPositionTryBox(self)
            }
            // Keep this in sync with styleDidChange().
            if WebCore.RenderBlock.isAnchorPositioned(self) {
                unregisterAnchorScrollAdjusterForSelf()
            }
            // Keep this in sync with AnchorScrollAdjuster::addSnapshot() calls.
            if hasPotentiallyScrollableOverflow() {
                removeScrollerFromAnchorScrollAdjustersForSelf()
            }
        }

        clearSpatialPortalControllerIfNeededOnDestroy()
        callRenderBoxModelObjectWillBeDestroyed()
    }

    /// C++ `RenderBox::willBeDestroyedBody` implementation.
    @cxx
    @implementation
    public func willBeDestroyedBody() {
        willBeDestroyedImpl()
    }

    fileprivate func hasFragmentRangeInFragmentedFlowImpl() -> Bool {
        hasFragmentRangeInEnclosingFlow()
    }

    /// C++ `RenderBox::hasFragmentRangeInFragmentedFlow` implementation.
    @cxx
    @implementation
    public func hasFragmentRangeInFragmentedFlow() -> Bool {
        hasFragmentRangeInFragmentedFlowImpl()
    }

    fileprivate func removeFloatingAndInvalidateForLayoutImpl() {
        let obj = self as WebCore.RenderObject
        assert(obj.isFloating())

        if obj.renderTreeBeingDestroyed() {
            return
        }

        if let ancestor = WebCore.RenderBox.outermostBlockContainingFloatingObject(self) {
            ancestor.markSiblingsWithFloatsForLayout(self)
            ancestor.markAllDescendantsWithFloatsForLayout(self, false)
        }
    }

    /// C++ `RenderBox::removeFloatingAndInvalidateForLayout` implementation.
    @cxx
    @implementation
    public func removeFloatingAndInvalidateForLayout() {
        removeFloatingAndInvalidateForLayoutImpl()
    }

    fileprivate func removeFloatingOrOutOfFlowChildFromBlockListsImpl() {
        let obj = self as WebCore.RenderObject
        assert(!obj.renderTreeBeingDestroyed())

        if obj.isFloating() {
            removeFloatingAndInvalidateForLayoutImpl()
            return
        }

        if obj.isOutOfFlowPositioned() {
            WebCore.RenderBoxModelObject.removeOutOfFlowBox(self)
            return
        }

        assertionFailure()
    }

    /// C++ `RenderBox::removeFloatingOrOutOfFlowChildFromBlockLists` implementation.
    @cxx
    @implementation
    public func removeFloatingOrOutOfFlowChildFromBlockLists() {
        removeFloatingOrOutOfFlowChildFromBlockListsImpl()
    }

    // MARK: - Style Changes

    fileprivate func styleWillChangeImpl(
        _ diff: WebCore.Style.Difference,
        _ info: WebCore.RenderBox.StyleWillChangeInfo
    ) {
        let obj = self as WebCore.RenderObject
        WebCore.RenderBox.setHadNonVisibleOverflow(obj.hasNonVisibleOverflow())

        if info.hasOldStyle {
            // The background of the root element or the body element could propagate up to
            // the canvas. Issue full repaint, when our style changes substantially.
            if diff.result.rawValue >= WebCore.Style.DifferenceResult.Repaint.rawValue && (obj.isDocumentElementRenderer() || obj.isBody())
            {
                obj.view().repaintRootContents()
                if info.oldHadEntirelyFixedBackground != info.newHasEntirelyFixedBackground {
                    notifyRootLayerConfigurationChanged()
                }
            }

            // When a layout hint happens and an object's position style changes, we have to do a layout
            // to dirty the render tree using the old position value now.
            if diff.result == .Layout, let parent = obj.parent(), info.positionChanged {
                if !info.oldHadOutOfFlowPosition && info.newHasOutOfFlowPosition {
                    // We are about to go out of flow. Before that takes place, we need to mark the
                    // current containing block chain for preferred widths recalculation.
                    obj.setNeedsLayoutAndInvalidateContentLogicalWidths()
                    if let flexContainer = parent.asRenderFlexibleBox() {
                        flexContainer.flexItemWillBeRemoved(self)
                    }
                    if isInTopLayerOrBackdropForSelf() {
                        // Since top layer's containing block is driven by the associated element's state (see Element::isInTopLayerOrBackdrop)
                        // and this state is set before styleWillChange call, dirtying ancestors starting from _this_ fails to mark the current ancestor chain properly.
                        parent.setChildNeedsLayout()
                    }
                } else {
                    scheduleLayoutHelper(markContainingBlocksForLayout())
                }

                if !info.oldPositionWasStatic && info.newHasOutOfFlowPosition {
                    parent.setChildNeedsLayout()
                }
                if obj.isFloating() && !obj.isOutOfFlowPositioned() && info.newHasOutOfFlowPosition {
                    removeFloatingOrOutOfFlowChildFromBlockListsImpl()
                }
            }
        } else if obj.isBody() {
            obj.view().repaintRootContents()
        }

        if info.newHasScrollSnapAlign || (info.hasOldStyle && info.oldHadScrollSnapAlign) {
            if info.newHasScrollSnapAlign {
                obj.view().registerBoxWithScrollSnapPositions(self)
            } else {
                obj.view().unregisterBoxWithScrollSnapPositions(self)
            }
        }

        if info.newHasSizeContainment {
            obj.view().registerContainerQueryBox(self)
        } else if info.hasOldStyle && info.oldHadSizeContainment {
            obj.view().unregisterContainerQueryBox(self)
        }

        // A pseudo-element is never selected as a query container, so there is nothing to track for it.
        if info.newHasScrollState && (nonPseudoElement() != nil) {
            obj.view().registerScrollStateQueryBox(self)
        } else if info.hasOldStyle && info.oldHadScrollState {
            obj.view().unregisterScrollStateQueryBox(self)
        }

        if info.newHasPositionTryFallbacks && info.newHasOutOfFlowPosition {
            obj.view().registerPositionTryBox(self)
        } else if info.hasOldStyle && info.oldHadPositionTryFallbacks && info.oldHadOutOfFlowPosition {
            obj.view().unregisterPositionTryBox(self)
        }

        if info.hasOldStyle && info.anchorPositionedChanged {
            view().frameView().clearCachedHasAnchorPositionedViewportConstrainedObjects()
        }
    }

    /// C++ `RenderBox::styleWillChangeSwift` implementation.
    @cxx
    @implementation
    public func styleWillChangeSwift(
        _ diff: WebCore.Style.Difference,
        _ info: WebCore.RenderBox.StyleWillChangeInfo
    ) {
        styleWillChangeImpl(diff, info)
    }

    fileprivate func invalidateAncestorBackgroundObscurationStatusImpl() {
        var parentToInvalidate = (self as WebCore.RenderObject).parent()
        var depth: UInt32 = 0
        while depth < backgroundObscurationTestMaxDepth, let current = parentToInvalidate {
            (current as WebCore.RenderObject).invalidateBackgroundObscurationStatus()
            parentToInvalidate = (current as WebCore.RenderObject).parent()
            depth += 1
        }
    }

    /// C++ `RenderBox::invalidateAncestorBackgroundObscurationStatus` implementation.
    @cxx
    @implementation
    public func invalidateAncestorBackgroundObscurationStatus() {
        invalidateAncestorBackgroundObscurationStatusImpl()
    }

    fileprivate func styleDidChangeScrollbarsImpl(
        _ info: WebCore.RenderBox.StyleDidChangeInfo,
        _ isDocElementRenderer: Bool
    ) {
        let obj = self as WebCore.RenderObject
        guard let ownLayer = (self as WebCore.RenderLayerModelObject).layer(), info.hasOldStyle else {
            return
        }

        // If our zoom factor changes and we have a defined scrollLeft/Top, we need to adjust that value into the
        // new zoomed coordinate space.
        let newUsedZoom = self[.Style].usedZoom()
        if obj.hasNonVisibleOverflow() && info.oldUsedZoom != newUsedZoom {
            if let scrollableArea = ownLayer.scrollableArea() {
                var position = scrollableArea.scrollPosition()
                let zoomScaleFactor = newUsedZoom / info.oldUsedZoom
                position.scale(zoomScaleFactor)
                scrollableArea.setPostLayoutScrollPosition(.init(position))
            }
        }

        if info.verticalScrollbarOnLeftChanged {
            notifyScrollbarLayoutDirectionChanged(
                ownLayer,
                shouldPlaceVerticalScrollbarOnLeft() ? .RTL : .LTR
            )
        }

        if info.scrollbarWidthChanged {
            notifyScrollbarWidthChanged(isDocElementRenderer, ownLayer)
        }

        if info.scrollbarColorChanged {
            notifyScrollbarColorDidChange(isDocElementRenderer, ownLayer)
        }
    }

    fileprivate func styleDidChangeImpl(
        _ diff: WebCore.Style.Difference,
        _ info: WebCore.RenderBox.StyleDidChangeInfo
    ) {
        let obj = self as WebCore.RenderObject

        if obj.needsLayout() && info.hasOldStyle {
            WebCore.RenderBlock.removePercentHeightDescendant(self)

            // Normally we can do optimized positioning layout for absolute/fixed positioned objects. There is one special case, however, which is
            // when the positioned object's margin-before is changed. In this case the parent has to get a layout in order to run margin collapsing
            // to determine the new static position.
            if obj.isOutOfFlowPositioned()
                && self[.Style].hasStaticBlockPosition(obj.isHorizontalWritingMode())
                && info.marginBeforeChanged,
                let parent = obj.parent(),
                !(parent as WebCore.RenderObject).normalChildNeedsLayout()
            {
                parent.setChildNeedsLayout()
            }
        }

        if WebCore.RenderBlock.hasPercentHeightContainerMap()
            && (self as WebCore.RenderElement).firstChild() != nil
            && info.hasOldStyle
            && info.writingModeHorizontalChanged
        {
            WebCore.RenderBlock.clearPercentHeightDescendantsFrom(self)
        }

        let isDocElementRenderer = obj.isDocumentElementRenderer()
        styleDidChangeScrollbarsImpl(info, isDocElementRenderer)

        // Our opaqueness might have changed without triggering layout.
        if diff.result.rawValue >= WebCore.Style.DifferenceResult.Repaint.rawValue
            && diff.result.rawValue <= WebCore.Style.DifferenceResult.RepaintLayer.rawValue
        {
            invalidateAncestorBackgroundObscurationStatusImpl()
        }

        let isBodyRenderer = obj.isBody()
        if isDocElementRenderer || isBodyRenderer {
            view().frameView().recalculateScrollbarOverlayStyle()
        }

        if (info.hasOldStyle && info.oldHadShapeOutside) || info.newHasShapeOutside {
            updateShapeOutsideInfoAfterStyleChangeImpl(!info.newHasShapeOutside, info.shapeOutsideChanged, diff)
        }
        updateGridPositionAfterStyleChangeImpl(info.hasOldStyle, info.skipGridItemPlacement)

        // Changing the position from/to absolute can potentially create/remove flex/grid items, as absolutely positioned
        // children of a flex/grid box are out-of-flow, and thus, not flex/grid items. This means that we need to clear
        // any override content size set by our container, because it would likely be incorrect after the style change.
        if obj.isOutOfFlowPositioned(),
            let parent = obj.parent(),
            (parent as WebCore.RenderObject)[.Style].display().isFlexibleBoxIncludingDeprecatedOrGridFormattingContextBox()
        {
            clearOverridingSize()
        }

        if info.hasOldStyle && info.oldHadOutOfFlowPosition != info.newHasOutOfFlowPosition {
            clearGridAreaContentSize()
            if let cb = obj.containingBlock(), info.oldHadOutOfFlowPosition {
                // When going from out-of-flow to inflow, the containing block gains new descendant content and its preferred width becomes invalid.
                (cb as WebCore.RenderObject).setNeedsLayoutAndInvalidateContentLogicalWidths()
            }
        }

        if info.hasOldStyle && info.oldWasAnchorPositioned && !info.newIsAnchorPositioned {
            // Only out-of-flow code manages these, so if we're changing we need to clear them.
            // Keep this in sync with willBeDestroyed().
            unregisterAnchorScrollAdjusterForSelf()
        }

        if ((self as WebCore.RenderLayerModelObject).layer() != nil && diff.result == .Layout && obj.hasNonVisibleOverflow())
            || (info.hasOldStyle && info.overflowVisibleChanged)
        {
            invalidateAnchorDependenciesForScrollerSelf()
        }
    }

    /// C++ `RenderBox::styleDidChangeSwift` implementation.
    @cxx
    @implementation
    public func styleDidChangeSwift(
        _ diff: WebCore.Style.Difference,
        _ info: WebCore.RenderBox.StyleDidChangeInfo
    ) {
        styleDidChangeImpl(diff, info)
    }

    fileprivate func updateGridPositionAfterStyleChangeImpl(
        _ hasOldStyle: Bool,
        _ skipPlacement: Bool
    ) {
        if !hasOldStyle {
            return
        }
        // Positioned items don't participate on the layout of the grid,
        // so we don't need to mark the grid as dirty if they change positions.
        if skipPlacement {
            return
        }

        // It should be possible to not dirty the grid in some cases (like moving an
        // explicitly placed grid item).
        // For now, it's more simple to just always recompute the grid.
        markParentGridNeedsItemPlacement()
    }

    /// C++ `RenderBox::updateGridPositionAfterStyleChangeSwift` implementation.
    @cxx
    @implementation
    public func updateGridPositionAfterStyleChangeSwift(
        _ hasOldStyle: Bool,
        _ skipPlacement: Bool
    ) {
        updateGridPositionAfterStyleChangeImpl(hasOldStyle, skipPlacement)
    }

    fileprivate func updateShapeOutsideInfoAfterStyleChangeImpl(
        _ isNone: Bool,
        _ shapeOutsideChanged: Bool,
        _ diff: WebCore.Style.Difference
    ) {
        if diff.result.rawValue <= WebCore.Style.DifferenceResult.RecompositeLayer.rawValue {
            return
        }

        if isNone {
            removeShapeOutsideInfo()
        } else {
            markShapeOutsideInfoDirty()
        }

        if !isNone || shapeOutsideChanged {
            markShapeOutsideDependentsForLayout()
        }
    }

    /// C++ `RenderBox::updateShapeOutsideInfoAfterStyleChangeSwift` implementation.
    @cxx
    @implementation
    public func updateShapeOutsideInfoAfterStyleChangeSwift(
        _ isNone: Bool,
        _ shapeOutsideChanged: Bool,
        _ diff: WebCore.Style.Difference
    ) {
        updateShapeOutsideInfoAfterStyleChangeImpl(isNone, shapeOutsideChanged, diff)
    }

    fileprivate func updateFromStyleImpl() {
        callRenderBoxModelObjectUpdateFromStyle()

        let obj = self as WebCore.RenderObject
        let isDocElementRenderer = obj.isDocumentElementRenderer()
        let isViewObject = obj.isRenderView()

        // The root and the RenderView always paint their backgrounds/borders.
        if isDocElementRenderer || isViewObject {
            obj.setHasVisibleBoxDecorations(true)
        }

        obj.setFloating(!obj.isOutOfFlowPositioned() && self[.Style].floating() != .None)

        // We also handle <body> and <html>, whose overflow applies to the viewport.
        if !((self as WebCore.RenderElement).effectiveOverflowX() == .Visible
            && (self as WebCore.RenderElement).effectiveOverflowY() == .Visible)
            && !isDocElementRenderer
            && obj.isRenderBlock()
        {
            var boxHasNonVisibleOverflow = true
            if obj.isBody() {
                // Overflow on the body can propagate to the viewport under the following conditions.
                // (1) The root element is <html>.
                // (2) We are the primary <body> (can be checked by looking at document.body).
                // (3) The root element has visible overflow.
                // (4) No containment is set either on the body or on the html document element.
                if bodyOverflowPropagatesToViewport() {
                    boxHasNonVisibleOverflow = false
                }
            }
            // Check for overflow clip.
            // It's sufficient to just check one direction, since it's illegal to have visible on only one overflow value.
            if boxHasNonVisibleOverflow {
                if !WebCore.RenderBox.hadNonVisibleOverflow() && hasRenderOverflow() {
                    // Erase the overflow.
                    // Overflow changes have to result in immediate repaints of the entire layout overflow area because
                    // repaints issued by removal of descendants get clipped using the updated style when they shouldn't.
                    issueOverflowEraseRepaints()
                }
                obj.setHasNonVisibleOverflow()
            }
        }
        obj.setHasTransformRelatedProperty(
            computeHasTransformRelatedPropertyImpl(
                self[.Style].hasTransformRelatedProperty(),
                self[.Style].backfaceVisibility() == .Hidden
            )
        )
        obj.setHasReflection(!self[.Style].boxReflectIsNone())
    }

    /// C++ `RenderBox::updateFromStyle` implementation.
    @cxx
    @implementation
    public override func updateFromStyle() {
        updateFromStyleImpl()
    }

    fileprivate func computeHasTransformRelatedPropertyImpl(
        _ hasTransformRelatedProperty: Bool,
        _ backfaceHidden: Bool
    ) -> Bool {
        if hasTransformRelatedProperty {
            return true
        }

        if !(self as WebCore.RenderObject).settings().css3DTransformBackfaceVisibilityInteroperabilityEnabled() {
            return false
        }

        if !backfaceHidden {
            return false
        }

        return parentElementRendererHasPreserve3D()
    }

    /// C++ `RenderBox::computeHasTransformRelatedPropertySwift` implementation.
    @cxx
    @implementation
    public func computeHasTransformRelatedPropertySwift(
        _ hasTransformRelatedProperty: Bool,
        _ backfaceHidden: Bool
    ) -> Bool {
        computeHasTransformRelatedPropertyImpl(hasTransformRelatedProperty, backfaceHidden)
    }

    fileprivate func shouldResetLogicalHeightBeforeLayoutImpl() -> Bool {
        // A flex item resets its logical height while its container is stretching items along the cross axis, so the
        // stretch relayout starts from a clean height. This runs inside the item's own layout, after its LayoutRepainter
        // has captured the pre-stretch bounds, so repaint stays minimal (see webkit.org/b/204380).
        guard let parent = (self as WebCore.RenderObject).parent(),
            let flexBoxParent = parent.asRenderFlexibleBox()
        else {
            return false
        }
        return flexBoxParent.isInCrossAxisStretchLayout()
    }

    /// C++ `RenderBox::shouldResetLogicalHeightBeforeLayout` implementation.
    @cxx
    @implementation
    public func shouldResetLogicalHeightBeforeLayout() -> Bool {
        shouldResetLogicalHeightBeforeLayoutImpl()
    }

    fileprivate func resetLogicalHeightBeforeLayoutIfNeededImpl() {
        if callShouldResetLogicalHeightBeforeLayout() {
            setLogicalHeight(WebCore.LayoutUnit())
        }
    }

    /// C++ `RenderBox::resetLogicalHeightBeforeLayoutIfNeeded` implementation.
    @cxx
    @implementation
    public func resetLogicalHeightBeforeLayoutIfNeeded() {
        resetLogicalHeightBeforeLayoutIfNeededImpl()
    }

    // MARK: - Scrolling & Autoscroll

    fileprivate func setScrollLeftImpl(
        _ newLeft: Int32,
        _ options: WebCore.ScrollPositionChangeOptions
    ) {
        if !hasPotentiallyScrollableOverflow() {
            return
        }
        guard let ownLayer = (self as WebCore.RenderLayerModelObject).layer() else {
            return
        }
        setupWheelEventMonitorForLayer(ownLayer)
        ownLayer.scrollableArea()?.scrollToXPosition(newLeft, options)
    }

    /// C++ `RenderBox::setScrollLeftSwift` implementation.
    @cxx
    @implementation
    public func setScrollLeftSwift(
        _ newLeft: Int32,
        _ options: WebCore.ScrollPositionChangeOptions
    ) {
        setScrollLeftImpl(newLeft, options)
    }

    fileprivate func setScrollTopImpl(
        _ newTop: Int32,
        _ options: WebCore.ScrollPositionChangeOptions
    ) {
        if !hasPotentiallyScrollableOverflow() {
            return
        }
        guard let ownLayer = (self as WebCore.RenderLayerModelObject).layer() else {
            return
        }
        setupWheelEventMonitorForLayer(ownLayer)
        ownLayer.scrollableArea()?.scrollToYPosition(newTop, options)
    }

    /// C++ `RenderBox::setScrollTopSwift` implementation.
    @cxx
    @implementation
    public func setScrollTopSwift(
        _ newTop: Int32,
        _ options: WebCore.ScrollPositionChangeOptions
    ) {
        setScrollTopImpl(newTop, options)
    }

    fileprivate func setScrollPositionImpl(
        _ position: WebCore.ScrollPosition,
        _ options: WebCore.ScrollPositionChangeOptions
    ) {
        if !hasPotentiallyScrollableOverflow() {
            return
        }
        guard let ownLayer = (self as WebCore.RenderLayerModelObject).layer() else {
            return
        }
        setupWheelEventMonitorForLayer(ownLayer)
        ownLayer.scrollableArea()?.setScrollPosition(position, options)
    }

    /// C++ `RenderBox::setScrollPositionSwift` implementation.
    @cxx
    @implementation
    public func setScrollPositionSwift(
        _ position: WebCore.ScrollPosition,
        _ options: WebCore.ScrollPositionChangeOptions
    ) {
        setScrollPositionImpl(position, options)
    }

    fileprivate func borderRadiiImpl() -> WebCore.LayoutRoundedRectRadii {
        borderShapeRadiiForRect(paddingBoxRectIncludingScrollbar())
    }

    /// C++ `RenderBox::borderRadii` implementation.
    @cxx
    @implementation
    public func borderRadii() -> WebCore.LayoutRoundedRectRadii {
        borderRadiiImpl()
    }

    fileprivate static func absoluteInteractionBoundsImpl(_ renderer: WebCore.RenderObject) -> WebCore.IntRect {
        if let box = renderer.asRenderBox() {
            let rect: WebCore.FloatRect
            // FIXME: want borders or not?
            if (box as WebCore.RenderObject)[.Style].isOverflowVisible() {
                let layoutRect = box.layoutOverflowRect()
                rect = WebCore.FloatRect(
                    layoutRect.x().toFloat(),
                    layoutRect.y().toFloat(),
                    layoutRect.width().toFloat(),
                    layoutRect.height().toFloat()
                )
            } else {
                let paddingRect = WebCore.LayoutRect(
                    box.borderLeft(),
                    box.borderTop(),
                    box.paddingBoxWidth(),
                    box.paddingBoxHeight()
                )
                rect = WebCore.FloatRect(
                    paddingRect.x().toFloat(),
                    paddingRect.y().toFloat(),
                    paddingRect.width().toFloat(),
                    paddingRect.height().toFloat()
                )
            }
            return box.localToAbsoluteQuadEnclosingBoundingBox(rect)
        }

        let borderWidths = WebCore.RenderBox.usedBorderWidthsForObject(renderer)
        var boundingBox = WebCore.FloatRect(renderer.absoluteBoundingBoxRectForSwift(true))
        // This is wrong. It's subtracting borders after converting to absolute coords on something that probably doesn't represent a rectangular element.
        boundingBox.move(borderWidths.left, borderWidths.top)
        boundingBox.setWidth(boundingBox.width() - borderWidths.left - borderWidths.right)
        boundingBox.setHeight(boundingBox.height() - borderWidths.bottom - borderWidths.top)
        return WebCore.enclosingIntRect(boundingBox)
    }

    /// C++ `RenderBox::absoluteInteractionBoundsSwift` implementation.
    @cxx
    @implementation
    public static func absoluteInteractionBoundsSwift(_ renderer: WebCore.RenderObject?) -> WebCore.IntRect {
        guard let renderer else {
            return WebCore.IntRect()
        }
        return absoluteInteractionBoundsImpl(renderer)
    }

    @MainActor
    fileprivate func outlineBoundsForRepaintImpl(
        _ repaintContainer: WebCore.RenderLayerModelObject?,
        _ hasGeometryMap: Bool,
        _ geometryMapHandle: UInt64
    ) -> WebCore.LayoutRect {
        var box = localOutlineBoundsRepaintRectSwift()
        let obj = self as WebCore.RenderObject

        if !WebCore.isSameLayerModelContainer(repaintContainer, obj) {
            let containerRelativeQuad: WebCore.FloatQuad
            let floatRect = WebCore.FloatRect(
                box.x().toFloat(),
                box.y().toFloat(),
                box.width().toFloat(),
                box.height().toFloat()
            )
            if hasGeometryMap {
                containerRelativeQuad = RenderGeometryMapRegistry.shared.mapRectToContainer(
                    geometryMapHandle,
                    floatRect,
                    repaintContainer
                )
            } else {
                containerRelativeQuad = localToContainerQuadForBox(
                    floatRect,
                    repaintContainer
                )
            }
            box = WebCore.LayoutRect(containerRelativeQuad.boundingBox())
        }

        // FIXME: layoutDelta needs to be applied in parts before/after transforms and
        // repaint containers. https://bugs.webkit.org/show_bug.cgi?id=23308
        box.move(obj.layoutDeltaSwift())

        return WebCore.LayoutRect(WebCore.snapRectToDevicePixels(box, obj.document().deviceScaleFactor()))
    }

    /// C++ `RenderBox::outlineBoundsForRepaintSwift` implementation.
    @cxx
    @implementation
    @MainActor
    public func outlineBoundsForRepaintSwift(
        _ repaintContainer: WebCore.RenderLayerModelObject?,
        _ hasGeometryMap: Bool,
        _ geometryMapHandle: UInt64
    ) -> WebCore.LayoutRect {
        outlineBoundsForRepaintImpl(repaintContainer, hasGeometryMap, geometryMapHandle)
    }

    fileprivate func scrollLayerImpl(
        _ direction: WebCore.ScrollDirection,
        _ granularity: WebCore.ScrollGranularity,
        _ stepCount: UInt32,
        _ hasStopElementOut: Bool
    ) -> WebCore.RenderBox.ScrollResult {
        if let ownLayer = (self as WebCore.RenderLayerModelObject).layer(),
            let scrollableArea = ownLayer.scrollableArea(),
            scrollableArea.scroll(direction, granularity, stepCount)
        {
            return WebCore.RenderBox.ScrollResult(
                scrolled: true,
                updatedStopElement: hasStopElementOut,
                shouldDelegateToContainingBlock: false,
                stopElement: hasStopElementOut ? element() : nil
            )
        }
        return WebCore.RenderBox.ScrollResult(
            scrolled: false,
            updatedStopElement: false,
            shouldDelegateToContainingBlock: false,
            stopElement: nil
        )
    }

    /// C++ `RenderBox::scrollLayerSwift` implementation.
    @cxx
    @implementation
    public func scrollLayerSwift(
        _ direction: WebCore.ScrollDirection,
        _ granularity: WebCore.ScrollGranularity,
        _ stepCount: UInt32,
        _ hasStopElementOut: Bool
    ) -> WebCore.RenderBox.ScrollResult {
        scrollLayerImpl(direction, granularity, stepCount, hasStopElementOut)
    }

    fileprivate func scrollImpl(
        _ direction: WebCore.ScrollDirection,
        _ granularity: WebCore.ScrollGranularity,
        _ stepCount: UInt32,
        _ hasStopElementOut: Bool,
        _ currentStopElement: WebCore.Element?,
        _ startBox: WebCore.RenderBox?,
        _ wheelEventAbsolutePoint: WebCore.IntPoint
    ) -> WebCore.RenderBox.ScrollResult {
        let layerResult = scrollLayerImpl(direction, granularity, stepCount, hasStopElementOut)
        if layerResult.scrolled {
            return layerResult
        }

        if hasStopElementOut && isSameElement(currentStopElement) {
            return WebCore.RenderBox.ScrollResult(
                scrolled: true,
                updatedStopElement: false,
                shouldDelegateToContainingBlock: false,
                stopElement: nil
            )
        }

        return WebCore.RenderBox.ScrollResult(
            scrolled: false,
            updatedStopElement: false,
            shouldDelegateToContainingBlock: true,
            stopElement: nil
        )
    }

    /// C++ `RenderBox::scrollSwift` implementation.
    @cxx
    @implementation
    public func scrollSwift(
        _ direction: WebCore.ScrollDirection,
        _ granularity: WebCore.ScrollGranularity,
        _ stepCount: UInt32,
        _ hasStopElementOut: Bool,
        _ currentStopElement: WebCore.Element?,
        _ startBox: WebCore.RenderBox?,
        _ wheelEventAbsolutePoint: WebCore.IntPoint
    ) -> WebCore.RenderBox.ScrollResult {
        scrollImpl(direction, granularity, stepCount, hasStopElementOut, currentStopElement, startBox, wheelEventAbsolutePoint)
    }

    fileprivate func logicalScrollImpl(
        _ direction: WebCore.ScrollLogicalDirection,
        _ granularity: WebCore.ScrollGranularity,
        _ stepCount: UInt32,
        _ hasStopElementOut: Bool,
        _ currentStopElement: WebCore.Element?
    ) -> WebCore.RenderBox.ScrollResult {
        var scrolled = false
        let obj = self as WebCore.RenderObject

        if let ownLayer = (self as WebCore.RenderLayerModelObject).layer(),
            let scrollableArea = ownLayer.scrollableArea()
        {
            let isHorizontal = obj.isHorizontalWritingMode()
            let isBlockFlipped = obj.writingMode().isBlockFlipped()
            #if WTF_PLATFORM_COCOA
            // On Mac only we reset the inline direction position when doing a document scroll (e.g., hitting Home/End).
            if granularity == .Document {
                scrolled = scrollableArea.scroll(
                    WebCore.logicalToPhysical(WebCore.ScrollInlineDirectionBackward, isHorizontal, isBlockFlipped),
                    .Document,
                    stepCount
                )
            }
            #endif
            if scrollableArea.scroll(
                WebCore.logicalToPhysical(direction, isHorizontal, isBlockFlipped),
                granularity,
                stepCount
            ) {
                scrolled = true
            }

            if scrolled {
                return WebCore.RenderBox.ScrollResult(
                    scrolled: true,
                    updatedStopElement: hasStopElementOut,
                    shouldDelegateToContainingBlock: false,
                    stopElement: hasStopElementOut ? element() : nil
                )
            }
        }

        if hasStopElementOut && isSameElement(currentStopElement) {
            return WebCore.RenderBox.ScrollResult(
                scrolled: true,
                updatedStopElement: false,
                shouldDelegateToContainingBlock: false,
                stopElement: nil
            )
        }

        return WebCore.RenderBox.ScrollResult(
            scrolled: false,
            updatedStopElement: false,
            shouldDelegateToContainingBlock: true,
            stopElement: nil
        )
    }

    /// C++ `RenderBox::logicalScrollSwift` implementation.
    @cxx
    @implementation
    public func logicalScrollSwift(
        _ direction: WebCore.ScrollLogicalDirection,
        _ granularity: WebCore.ScrollGranularity,
        _ stepCount: UInt32,
        _ hasStopElementOut: Bool,
        _ currentStopElement: WebCore.Element?
    ) -> WebCore.RenderBox.ScrollResult {
        logicalScrollImpl(direction, granularity, stepCount, hasStopElementOut, currentStopElement)
    }

    fileprivate func autoscrollImpl(_ position: WebCore.IntPoint) {
        if let ownLayer = (self as WebCore.RenderLayerModelObject).layer() {
            ownLayer.autoscroll(position)
        }
    }

    /// C++ `RenderBox::autoscrollSwift` implementation.
    @cxx
    @implementation
    public func autoscrollSwift(_ position: WebCore.IntPoint) {
        autoscrollImpl(position)
    }

    // There are two kinds of renderer that can autoscroll.
    fileprivate func canAutoscrollImpl() -> Bool {
        let obj = self as WebCore.RenderObject
        if obj.isRenderView() {
            return view().frameView().isScrollable()
        }

        // Check for a box that can be scrolled in its own right.
        if canBeScrolledAndHasScrollableArea() {
            return true
        }

        return false
    }

    /// C++ `RenderBox::canAutoscroll` implementation.
    @cxx
    @implementation
    public func canAutoscroll() -> Bool {
        canAutoscrollImpl()
    }

    // If specified point is in border belt, returned offset denotes direction of
    // scrolling.
    fileprivate func calculateAutoscrollDirectionImpl(_ windowPoint: WebCore.IntPoint) -> WebCore.IntSize {
        let obj = self as WebCore.RenderObject
        let box = obj.absoluteBoundingBoxRectForSwift(true)
        let windowBox = view().frameView().contentsToWindow(box)

        var windowAutoscrollPoint = windowPoint

        if windowAutoscrollPoint.x() < windowBox.x() + autoscrollBeltSize {
            windowAutoscrollPoint.move(-autoscrollBeltSize, 0)
        } else if windowAutoscrollPoint.x() > windowBox.maxX() - autoscrollBeltSize {
            windowAutoscrollPoint.move(autoscrollBeltSize, 0)
        }

        if windowAutoscrollPoint.y() < windowBox.y() + autoscrollBeltSize {
            windowAutoscrollPoint.move(0, -autoscrollBeltSize)
        } else if windowAutoscrollPoint.y() > windowBox.maxY() - autoscrollBeltSize {
            windowAutoscrollPoint.move(0, autoscrollBeltSize)
        }

        return windowAutoscrollPoint - windowPoint
    }

    /// C++ `RenderBox::calculateAutoscrollDirectionSwift` implementation.
    @cxx
    @implementation
    public func calculateAutoscrollDirectionSwift(_ windowPoint: WebCore.IntPoint) -> WebCore.IntSize {
        calculateAutoscrollDirectionImpl(windowPoint)
    }

    fileprivate static func findAutoscrollableImpl(_ initialRenderer: WebCore.RenderObject?) -> WebCore.RenderBox? {
        var renderer = initialRenderer
        while let current = renderer {
            if let box = current.asRenderBox(), box.canAutoscrollImpl() {
                return box
            }
            if current.isRenderView(), let ownerRenderer = current.document().ownerElement()?.renderer() {
                renderer = ownerRenderer
            } else {
                renderer = current.parent()
            }
        }
        return nil
    }

    /// C++ `RenderBox::findAutoscrollableSwift` implementation.
    @cxx
    @implementation
    public static func findAutoscrollableSwift(_ renderer: WebCore.RenderObject?) -> WebCore.RenderBox.RenderBoxResult {
        WebCore.RenderBox.RenderBoxResult(value: findAutoscrollableImpl(renderer))
    }

    fileprivate func panScrollImpl(_ source: WebCore.IntPoint) {
        if let ownLayer = (self as WebCore.RenderLayerModelObject).layer(),
            let scrollableArea = ownLayer.scrollableArea()
        {
            scrollableArea.panScrollFromPoint(source)
        }
    }

    /// C++ `RenderBox::panScrollSwift` implementation.
    @cxx
    @implementation
    public func panScrollSwift(_ source: WebCore.IntPoint) {
        panScrollImpl(source)
    }

    // MARK: - Painting, Opaqueness, Clipping & Images

    fileprivate func getBackgroundPaintedExtentImpl(
        _ paintOffset: WebCore.LayoutPoint
    ) -> WebCore.RenderBox.BackgroundPaintedExtentResult {
        assert((self as WebCore.RenderElement).hasBackground())
        let backgroundRect = WebCore.LayoutRect(WebCore.snappedIntRect(borderBoxRect()))

        let backgroundColor = visitedDependentUsedBackgroundColor()
        if backgroundColor.isVisible() {
            return WebCore.RenderBox.BackgroundPaintedExtentResult(
                isLocal: true,
                paintedExtent: backgroundRect
            )
        }

        if !fillLayerEntryInfo(.Background, 0).hasImage || fillLayerCount(.Background) > 1 {
            return WebCore.RenderBox.BackgroundPaintedExtentResult(
                isLocal: true,
                paintedExtent: backgroundRect
            )
        }

        let geometry = calculateFillLayerImageGeometry(
            self,
            .Background,
            0,
            styleUsedZoomForLength(),
            paintOffset,
            backgroundRect
        )
        return WebCore.RenderBox.BackgroundPaintedExtentResult(
            isLocal: !geometry.hasNonLocalGeometry,
            paintedExtent: geometry.destinationRect
        )
    }

    /// C++ `RenderBox::getBackgroundPaintedExtentSwift` implementation.
    @cxx
    @implementation
    public func getBackgroundPaintedExtentSwift(
        _ paintOffset: WebCore.LayoutPoint
    ) -> WebCore.RenderBox.BackgroundPaintedExtentResult {
        getBackgroundPaintedExtentImpl(paintOffset)
    }

    fileprivate func backgroundIsKnownToBeOpaqueInRectImpl(_ localRect: WebCore.LayoutRect) -> Bool {
        if !paintsOwnBackgroundForSelf() {
            return false
        }

        let backgroundColor = visitedDependentUsedBackgroundColor()
        if !backgroundColor.isOpaque() {
            return false
        }

        // If the element has appearance, it might be painted by theme.
        // We cannot be sure if theme paints the background opaque.
        // In this case it is safe to not assume opaqueness.
        // FIXME: May be ask theme if it paints opaque.
        if self[.Style].hasUsedAppearance() {
            return false
        }
        // FIXME: Check the opaqueness of background images.

        if (self as WebCore.RenderElement).hasClip() || (self as WebCore.RenderElement).hasClipPath() {
            return false
        }

        // FIXME: Use rounded rect if border radius is present.
        if self[.Style].hasBorderRadius() {
            return false
        }

        // FIXME: The background color clip is defined by the last layer.
        if fillLayerCount(.Background) > 1 {
            return false
        }

        let backgroundRect: WebCore.LayoutRect
        switch fillLayerEntryInfo(.Background, 0).clip {
        case .BorderBox:
            backgroundRect = borderBoxRect()
        case .PaddingBox:
            backgroundRect = paddingBoxRect()
        case .ContentBox:
            backgroundRect = contentBoxRect()
        default:
            backgroundRect = WebCore.LayoutRect()
        }
        return backgroundRect.contains(localRect)
    }

    /// C++ `RenderBox::backgroundIsKnownToBeOpaqueInRectBody` implementation.
    @cxx
    @implementation
    public func backgroundIsKnownToBeOpaqueInRectBody(_ localRect: WebCore.LayoutRect) -> Bool {
        backgroundIsKnownToBeOpaqueInRectImpl(localRect)
    }

    fileprivate func foregroundIsKnownToBeOpaqueInRectImpl(
        _ localRect: WebCore.LayoutRect,
        _ maxDepthToTest: UInt32
    ) -> Bool {
        assert(!isSkippedContentRootForSwift())

        if maxDepthToTest == 0 {
            return false
        }

        var child = (self as WebCore.RenderElement).firstChild()
        while let current = child {
            if let childBox = current.asRenderBox() {
                if WebCore.RenderBox.isCandidateForOpaquenessTest(childBox) {
                    var childLocation = childBox.location()
                    if (childBox as WebCore.RenderObject).isRelativelyPositioned() {
                        childLocation.move((childBox as WebCore.RenderBoxModelObject).relativePositionOffset())
                    }
                    var childLocalRect = localRect
                    childLocalRect.moveBy(
                        WebCore.LayoutPoint(
                            WebCore.LayoutUnit() - childLocation.x(),
                            WebCore.LayoutUnit() - childLocation.y()
                        )
                    )
                    if childLocalRect.y().rawValue() < 0 || childLocalRect.x().rawValue() < 0 {
                        // If there is unobscured area above/left of a static positioned box then the rect is probably not covered.
                        if (childBox as WebCore.RenderObject)[.Style].position() == .Static {
                            return false
                        }
                    } else if childLocalRect.maxY().rawValue() <= childBox.borderBoxHeight().rawValue()
                        && childLocalRect.maxX().rawValue() <= childBox.borderBoxWidth().rawValue()
                    {
                        if childBox.backgroundIsKnownToBeOpaqueInRect(childLocalRect) {
                            return true
                        }
                        if !childBox.isSkippedContentRootForSwift() {
                            if childBox.callForegroundIsKnownToBeOpaqueInRect(childLocalRect, maxDepthToTest - 1) {
                                return true
                            }
                        }
                    }
                }
            }
            child = current.nextSibling()
        }
        return false
    }

    /// C++ `RenderBox::foregroundIsKnownToBeOpaqueInRectSwift` implementation.
    @cxx
    @implementation
    public func foregroundIsKnownToBeOpaqueInRectSwift(
        _ localRect: WebCore.LayoutRect,
        _ maxDepthToTest: UInt32
    ) -> Bool {
        foregroundIsKnownToBeOpaqueInRectImpl(localRect, maxDepthToTest)
    }

    fileprivate func computeBackgroundIsKnownToBeObscuredImpl(_ paintOffset: WebCore.LayoutPoint) -> Bool {
        assert(!isSkippedContentRootForSwift())
        // Test to see if the children trivially obscure the background.
        // FIXME: This test can be much more comprehensive.
        let obj = self as WebCore.RenderObject
        if !(self as WebCore.RenderElement).hasBackground() {
            return false
        }
        // Root background painting is special.
        if obj.isDocumentElementRenderer() {
            return false
        }

        let extent = getBackgroundPaintedExtentImpl(paintOffset)
        if !extent.isLocal {
            return false
        }

        if let ownLayer = (self as WebCore.RenderLayerModelObject).layer(),
            let scrollableArea = ownLayer.scrollableArea(),
            scrollableArea.scrollingMayRevealBackground()
        {
            return false
        }
        return callForegroundIsKnownToBeOpaqueInRect(extent.paintedExtent, backgroundObscurationTestMaxDepth)
    }

    /// C++ `RenderBox::computeBackgroundIsKnownToBeObscuredSwift` implementation.
    @cxx
    @implementation
    public func computeBackgroundIsKnownToBeObscuredSwift(_ paintOffset: WebCore.LayoutPoint) -> Bool {
        computeBackgroundIsKnownToBeObscuredImpl(paintOffset)
    }

    fileprivate func maskClipRectImpl(_ paintOffset: WebCore.LayoutPoint) -> WebCore.LayoutRect {
        if hasMaskBorderSource() {
            var borderImageRect = borderBoxRect()
            // Apply outsets to the border box.
            borderImageRect.expand(styleMaskBorderOutsets())
            return borderImageRect
        }

        let zoom = styleUsedZoomForLength()
        var result = WebCore.LayoutRect()
        let borderBox = borderBoxRect()
        let count = fillLayerCount(.Mask)
        var index: UInt32 = 0
        while index < count {
            if fillLayerEntryInfo(.Mask, index).hasImage {
                // Masks should never have fixed attachment, so it's OK for paintContainer to be null.
                let geometry = calculateFillLayerImageGeometry(
                    self,
                    .Mask,
                    index,
                    zoom,
                    paintOffset,
                    borderBox
                )
                result.unite(geometry.destinationRect)
            }
            index += 1
        }
        return result
    }

    /// C++ `RenderBox::maskClipRectSwift` implementation.
    @cxx
    @implementation
    public func maskClipRectSwift(_ paintOffset: WebCore.LayoutPoint) -> WebCore.LayoutRect {
        maskClipRectImpl(paintOffset)
    }

    fileprivate func incrementVisuallyNonEmptyPixelCountIfNeededImpl(_ size: WebCore.IntSize) {
        if didContributeToVisuallyNonEmptyPixelCount() {
            return
        }

        view().frameView().incrementVisuallyNonEmptyPixelCount(size)
        setDidContributeToVisuallyNonEmptyPixelCount()
    }

    /// C++ `RenderBox::incrementVisuallyNonEmptyPixelCountIfNeededSwift` implementation.
    @cxx
    @implementation
    public func incrementVisuallyNonEmptyPixelCountIfNeededSwift(_ size: WebCore.IntSize) {
        incrementVisuallyNonEmptyPixelCountIfNeededImpl(size)
    }

    fileprivate func repaintLayerRectsForImageImpl(
        _ kind: WebCore.RenderBox.FillLayerListKind,
        _ zoom: WebCore.Style.ZoomFactor,
        _ drawingBackground: Bool
    ) -> Bool {
        let obj = self as WebCore.RenderObject
        var rendererRect = WebCore.LayoutRect()
        var layerRenderer: WebCore.RenderBox?

        let count = fillLayerCount(kind)
        var index: UInt32 = 0
        while index < count {
            if fillLayerEntryInfo(kind, index).matchesChangedImage {
                // Now that we know this image is being used, compute the renderer and the rect if we haven't already.
                let drawingRootBackground =
                    drawingBackground
                    && (obj.isDocumentElementRenderer()
                        || (obj.isBody() && !(document().documentElement()?.renderer()?.hasBackground() ?? false)))
                if layerRenderer == nil {
                    if drawingRootBackground {
                        let renderView = obj.view()
                        var targetBox: WebCore.RenderBox = renderView
                        let rw = WebCore.LayoutUnit(view().frameView().contentsWidth())
                        let rh = WebCore.LayoutUnit(view().frameView().contentsHeight())

                        let widthExtent = maxLayoutUnit(
                            targetBox.borderBoxWidth()
                                + targetBox.horizontalMarginExtent()
                                + targetBox.borderLeft()
                                + targetBox.borderRight(),
                            rw
                        )
                        let heightExtent = maxLayoutUnit(
                            targetBox.borderBoxHeight()
                                + targetBox.verticalMarginExtent()
                                + targetBox.borderTop()
                                + targetBox.borderBottom(),
                            rh
                        )
                        rendererRect = WebCore.LayoutRect(
                            WebCore.LayoutUnit() - targetBox.marginLeft(),
                            WebCore.LayoutUnit() - targetBox.marginTop(),
                            widthExtent,
                            heightExtent
                        )

                        // If we're drawing the root background, then we want to use the bounds of the view
                        // (since root backgrounds cover the canvas, not just the element). If the root element
                        // is composited though, we need to issue the repaint to that root element.
                        if let docElemBox = document().documentElement()?.renderer()?.asRenderBox(),
                            let rendererLayer = (docElemBox as WebCore.RenderLayerModelObject).layer(),
                            rendererLayer.isComposited()
                        {
                            targetBox = docElemBox
                        }
                        layerRenderer = targetBox
                    } else {
                        layerRenderer = self
                        rendererRect = borderBoxRect()
                    }
                }

                guard let activeRenderer = layerRenderer else {
                    index += 1
                    continue
                }

                // FIXME: Figure out how to pass absolute position to calculateFillLayerImageGeometry (for pixel snapping)
                let geometry = calculateFillLayerImageGeometry(
                    activeRenderer,
                    kind,
                    index,
                    zoom,
                    WebCore.LayoutPoint(),
                    rendererRect
                )
                if geometry.hasNonLocalGeometry {
                    // Rather than incur the costs of computing the paintContainer for renderers with fixed backgrounds
                    // in order to get the right destRect, just repaint the entire renderer.
                    (activeRenderer as WebCore.RenderObject).repaint()
                    return true
                }

                var rectToRepaint = geometry.destinationRect
                var shouldClipToLayer = true

                // If this is the root background layer, we may need to extend the repaintRect if the FrameView has an
                // extendedBackground. We should only extend the rect if it is already extending the full width or height
                // of the rendererRect.
                if drawingRootBackground && view().frameView().hasExtendedBackgroundRectForPainting() {
                    shouldClipToLayer = false
                    let extendedBackgroundRect = view().frameView().extendedBackgroundRectForPainting()
                    if rectToRepaint.width().rawValue() == rendererRect.width().rawValue() {
                        rectToRepaint.move(WebCore.LayoutUnit(extendedBackgroundRect.x()), WebCore.LayoutUnit())
                        rectToRepaint.setWidth(WebCore.LayoutUnit(extendedBackgroundRect.width()))
                    }
                    if rectToRepaint.height().rawValue() == rendererRect.height().rawValue() {
                        rectToRepaint.move(WebCore.LayoutUnit(), WebCore.LayoutUnit(extendedBackgroundRect.y()))
                        rectToRepaint.setHeight(WebCore.LayoutUnit(extendedBackgroundRect.height()))
                    }
                }

                activeRenderer.repaintRectangle(rectToRepaint, shouldClipToLayer)
                if geometry.destinationRect == rendererRect {
                    return true
                }
            }
            index += 1
        }
        return false
    }

    fileprivate func imageChangedImpl() {
        let obj = self as WebCore.RenderObject
        if (currentChangedImageFlags() & 1) != 0 {
            if obj.parent() != nil {
                obj.repaint()
            }
            return
        }

        if (currentChangedImageFlags() & 2) != 0 {
            if obj.parent() != nil {
                obj.repaint()
            }
            return
        }

        if (layoutContextFlags() & 1) == 0 && obj.isFloating() {
            if (currentChangedImageFlags() & 4) != 0 {
                markShapeOutsideInfoDirty()
                markShapeOutsideDependentsForLayout()
            }
        }

        var didFullRepaint = false
        if obj.parent() != nil {
            let zoom = styleUsedZoomForLength()
            didFullRepaint = repaintLayerRectsForImageImpl(.Background, zoom, true)
            if !didFullRepaint {
                didFullRepaint = repaintLayerRectsForImageImpl(.Mask, zoom, false)
            }
            if !didFullRepaint && hasFirstLinePseudoStyle() {
                let firstLineZoom = firstLineUsedZoomForLength()
                didFullRepaint = repaintLayerRectsForImageImpl(.FirstLineBackground, firstLineZoom, true)
                if !didFullRepaint {
                    didFullRepaint = repaintLayerRectsForImageImpl(.FirstLineMask, firstLineZoom, false)
                }
            }
        }

        let changedFlags = currentChangedImageFlags()
        if (changedFlags & 16) != 0 && (changedFlags & 32) != 0 {
            incrementVisuallyNonEmptyPixelCountIfNeededImpl(
                currentChangedImageIntrinsicPixelSize(borderBoxRect().size())
            )
            notifyDocumentDidLoadBackgroundImageForCurrentChangedImage()
        }

        if !(self as WebCore.RenderLayerModelObject).isComposited() {
            return
        }

        if let ownLayer = (self as WebCore.RenderLayerModelObject).layer() {
            if ownLayer.hasCompositedMask() && ((currentChangedImageFlags() & 8) != 0) {
                ownLayer.contentChanged(.MaskImage)
            }
            if (changedFlags & 16) != 0 {
                ownLayer.contentChanged(.BackgroundImage)
            }
        }
    }

    /// C++ `RenderBox::imageChangedSwift` implementation.
    @cxx
    @implementation
    public func imageChangedSwift() {
        imageChangedImpl()
    }

    fileprivate func clipToPaddingBoxShapeImpl(
        _ context: WebCore.LentGraphicsContext,
        _ accumulatedOffset: WebCore.LayoutPoint,
        _ deviceScaleFactor: Float
    ) {
        clipBorderShapeInnerForRect(
            context,
            WebCore.LayoutRect(accumulatedOffset, borderBoxSize()),
            deviceScaleFactor,
            false
        )
    }

    /// C++ `RenderBox::clipToPaddingBoxShapeSwift` implementation.
    @cxx
    @implementation
    public func clipToPaddingBoxShapeSwift(
        _ context: WebCore.LentGraphicsContext,
        _ accumulatedOffset: WebCore.LayoutPoint,
        _ deviceScaleFactor: Float
    ) {
        clipToPaddingBoxShapeImpl(context, accumulatedOffset, deviceScaleFactor)
    }

    fileprivate func clipToContentBoxShapeImpl(
        _ context: WebCore.LentGraphicsContext,
        _ accumulatedOffset: WebCore.LayoutPoint,
        _ deviceScaleFactor: Float
    ) {
        clipBorderShapeInnerForRect(
            context,
            WebCore.LayoutRect(accumulatedOffset, borderBoxSize()),
            deviceScaleFactor,
            true
        )
    }

    /// C++ `RenderBox::clipToContentBoxShapeSwift` implementation.
    @cxx
    @implementation
    public func clipToContentBoxShapeSwift(
        _ context: WebCore.LentGraphicsContext,
        _ accumulatedOffset: WebCore.LayoutPoint,
        _ deviceScaleFactor: Float
    ) {
        clipToContentBoxShapeImpl(context, accumulatedOffset, deviceScaleFactor)
    }

    internal func paintObjectDirect(
        _ paintInfo: WebCore.PaintInfoView,
        _ accumulatedOffset: WebCore.LayoutPoint
    ) {
        paintObjectWithPaintInfoView(paintInfo, accumulatedOffset)
    }

    internal func pushContentsClipImpl(
        _ paintInfo: WebCore.PaintInfoView,
        _ accumulatedOffset: WebCore.LayoutPoint
    ) -> Bool {
        let phase = paintInfo.phase()
        if phase == .BlockBackground || phase == .SelfOutline || phase == .Mask {
            return false
        }

        let isControlClip = phase != .EventRegion && hasControlClip()
        let isOverflowClip =
            (self as WebCore.RenderObject).hasNonVisibleOverflow()
            && !((self as WebCore.RenderLayerModelObject).layer()?.isSelfPaintingLayer() ?? false)

        if !isControlClip && !isOverflowClip {
            return false
        }

        if phase == .Outline {
            paintInfo.setPhase(.ChildOutlines)
        } else if phase == .ChildBlockBackground {
            paintInfo.setPhase(.BlockBackground)
            paintObjectWithPaintInfoView(paintInfo, accumulatedOffset)
            paintInfo.setPhase(.ChildBlockBackgrounds)
        }

        let snappingScaleFactor = (self as WebCore.RenderObject).document().pixelSnappingScaleFactor()
        let rawClipRect =
            isControlClip
            ? controlClipRect(accumulatedOffset)
            : overflowClipRect(accumulatedOffset, .IgnoreOverlayScrollbarSize, paintInfo.phase())
        let clipRect = WebCore.snapRectToDevicePixels(rawClipRect, snappingScaleFactor)
        let context = paintInfo.context()
        context.save()
        if self[.Style].hasBorderRadius() {
            clipToPaddingBoxShapeImpl(context, accumulatedOffset, snappingScaleFactor)
        }

        context.clip(clipRect)

        let updatedPhase = paintInfo.phase()
        if updatedPhase == .EventRegion || updatedPhase == .Accessibility {
            paintInfo.pushRegionContextClip(WebCore.enclosingIntRect(clipRect))
        }

        return true
    }

    /// C++ `RenderBox::pushContentsClipSwift` implementation.
    @cxx
    @implementation
    public func pushContentsClipSwift(
        _ paintInfo: WebCore.PaintInfoView,
        _ accumulatedOffset: WebCore.LayoutPoint
    ) -> Bool {
        pushContentsClipImpl(paintInfo, accumulatedOffset)
    }

    internal func popContentsClipImpl(
        _ paintInfo: WebCore.PaintInfoView,
        _ originalPhase: WebCore.PaintPhase,
        _ accumulatedOffset: WebCore.LayoutPoint
    ) {
        assert(
            hasControlClip()
                || ((self as WebCore.RenderObject).hasNonVisibleOverflow()
                    && !((self as WebCore.RenderLayerModelObject).layer()?.isSelfPaintingLayer() ?? false))
        )

        let phase = paintInfo.phase()
        if phase == .EventRegion || phase == .Accessibility {
            paintInfo.popRegionContextClip()
        }

        paintInfo.context().restore()
        if originalPhase == .Outline {
            paintInfo.setPhase(.SelfOutline)
            paintObjectWithPaintInfoView(paintInfo, accumulatedOffset)
            paintInfo.setPhase(originalPhase)
        } else if originalPhase == .ChildBlockBackground {
            paintInfo.setPhase(originalPhase)
        }
    }

    /// C++ `RenderBox::popContentsClipSwift` implementation.
    @cxx
    @implementation
    public func popContentsClipSwift(
        _ paintInfo: WebCore.PaintInfoView,
        _ originalPhase: WebCore.PaintPhase,
        _ accumulatedOffset: WebCore.LayoutPoint
    ) {
        popContentsClipImpl(paintInfo, originalPhase, accumulatedOffset)
    }

    fileprivate func clipRectImpl(_ location: WebCore.LayoutPoint) -> WebCore.LayoutRect {
        let borderBox = borderBoxRect()
        var result = WebCore.LayoutRect(borderBox.location() + location, borderBox.size())

        let resolvedClip = resolvedClipRectEdges()
        if !resolvedClip.hasClipRect {
            return result
        }

        if let clipLeft = resolvedClip.left.value {
            result.move(clipLeft, WebCore.LayoutUnit())
            result.contract(clipLeft, WebCore.LayoutUnit())
        }

        // We don't use the fragment-specific border box's width and height since clip offsets are (stupidly) specified
        // from the left and top edges. Therefore it's better to avoid constraining to smaller widths and heights.

        if let clipRight = resolvedClip.right.value {
            result.contract(borderBoxWidth() - clipRight, WebCore.LayoutUnit())
        }

        if let clipTop = resolvedClip.top.value {
            result.move(WebCore.LayoutUnit(), clipTop)
            result.contract(WebCore.LayoutUnit(), clipTop)
        }

        if let clipBottom = resolvedClip.bottom.value {
            result.contract(WebCore.LayoutUnit(), borderBoxHeight() - clipBottom)
        }

        return result
    }

    /// C++ `RenderBox::clipRectSwift` implementation.
    @cxx
    @implementation
    public func clipRectSwift(_ location: WebCore.LayoutPoint) -> WebCore.LayoutRect {
        clipRectImpl(location)
    }

    // MARK: - Coordinate Mapping & Logical Width / Height Layout

    fileprivate func offsetFromContainerImpl(
        _ baseOffset: WebCore.LayoutSize,
        _ container: WebCore.RenderElement
    ) -> WebCore.LayoutSize {
        let obj = self as WebCore.RenderObject
        let containerObj = container as WebCore.RenderObject

        if obj.isOutOfFlowPositioned() && containerObj.isInlineBox(),
            let inlineBox = container.asRenderBoxModelObject()
        {
            // An out-of-flow box is only mapped to an inline box when the inline box is its containing block. The box is positioned relative
            // to the border box of the inline box's first fragment, which is in the coordinate space of the inline box's block container.
            var borderBox = WebCore.LayoutRect(
                location() + WebCore.toLayoutSize(inlineBox.blockStartRelativeFirstFragmentBorderBoxRect().location()),
                borderBoxSize()
            )
            if containerObj.writingMode().isBlockFlipped() {
                if let blockContainer = WebCore.RenderBlock.inlineBoxBlockContainer(inlineBox) {
                    borderBox = blockContainer.blockStartRelativeToPhysicalLayoutRectImpl(borderBox)
                }
            }
            return baseOffset + WebCore.toLayoutSize(borderBox.location())
        }

        var offset = baseOffset
        if !obj.isInline() || obj.isBlockLevelReplacedOrAtomicInline() {
            offset = offset + topLeftLocationOffset()
        }
        return offset
    }

    /// C++ `RenderBox::offsetFromContainerSwift` implementation.
    @cxx
    @implementation
    public func offsetFromContainerSwift(
        _ baseOffset: WebCore.LayoutSize,
        _ container: WebCore.RenderElement?
    ) -> WebCore.LayoutSize {
        guard let container else {
            return baseOffset
        }
        return offsetFromContainerImpl(baseOffset, container)
    }

    fileprivate func repaintDuringLayoutIfMovedImpl(_ oldRect: WebCore.LayoutRect) {
        if oldRect.x().rawValue() != borderBoxRectInContainer().x().rawValue()
            || oldRect.y().rawValue() != borderBoxRectInContainer().y().rawValue()
        {
            let newRect = borderBoxRectInContainer()
            // The child moved. Invalidate the object's old and new positions. We have to do this
            // since the object may not have gotten a layout.
            setBorderBoxRectInContainer(oldRect)
            (self as WebCore.RenderObject).repaint()
            setBorderBoxRectInContainer(newRect)
            (self as WebCore.RenderObject).repaint()
        }
    }

    /// C++ `RenderBox::repaintDuringLayoutIfMovedSwift` implementation.
    @cxx
    @implementation
    public func repaintDuringLayoutIfMovedSwift(_ oldRect: WebCore.LayoutRect) {
        repaintDuringLayoutIfMovedImpl(oldRect)
    }

    fileprivate func updateLogicalWidthImpl() {
        let computedValues = computeLogicalWidthImpl()
        setLogicalWidth(computedValues.extent)
        setLogicalLeft(computedValues.position)
        setMarginStart(computedValues.margins.start)
        setMarginEnd(computedValues.margins.end)
    }

    /// C++ `RenderBox::updateLogicalWidth` implementation.
    @cxx
    @implementation
    public func updateLogicalWidth() {
        updateLogicalWidthImpl()
    }

    fileprivate func computeLogicalWidthExtentImpl(
        _ treatAsReplaced: Bool,
        _ usedLogicalWidthLength: WebCore.Style.PreferredSize,
        _ containerLogicalWidth: WebCore.LayoutUnit,
        _ containingBlock: WebCore.RenderBoxModelObject,
        _ hasPerpendicularContainingBlock: Bool
    ) -> WebCore.LayoutUnit {
        if let overridingLogicalWidth = overridingBorderBoxLogicalWidth().value {
            return overridingLogicalWidth
        }
        if treatAsReplaced, let replaced = WebCore.RenderBox.asRenderReplaced(self) {
            return replaced.computeReplacedLogicalWidth(.No) + borderAndPaddingLogicalWidth()
        }

        let containerWidthInInlineDirection =
            !hasPerpendicularContainingBlock ? containerLogicalWidth : perpendicularContainingBlockLogicalHeight()
        // CSS Sizing 4 section 5.1: "A preferred aspect ratio only ever has an effect if at least one of the
        // box's sizes is automatic." Width is the ratio-dependent axis here; it must be auto for the
        // aspect ratio to determine it. (Height as ratio-dependent is handled by shouldComputeLogicalHeightFromAspectRatio.)
        let styleLogicalWidth = stylePreferredSize(true, true)
        if styleLogicalWidth.isAuto() && shouldComputeLogicalWidthFromAspectRatio() {
            var logicalWidthFromAspectRatio = computeLogicalWidthFromAspectRatio()
            if styleLogicalWidth.isCalcSize() {
                logicalWidthFromAspectRatio =
                    resolveCalcSizeLogicalWidth(
                        styleLogicalWidth.calcSize(),
                        maxLayoutUnit(WebCore.LayoutUnit(), logicalWidthFromAspectRatio - borderAndPaddingLogicalWidth()),
                        containerWidthInInlineDirection
                    ) + borderAndPaddingLogicalWidth()
            }
            return constrainLogicalWidthByMinMax(
                logicalWidthFromAspectRatio,
                containerWidthInInlineDirection,
                containingBlock,
                .No
            )
        }

        let preferredWidth = computeLogicalWidthUsingGeneric(
            usedLogicalWidthLength,
            containerWidthInInlineDirection,
            containingBlock
        )
        return constrainLogicalWidthByMinMax(preferredWidth, containerWidthInInlineDirection, containingBlock, .Yes)
    }

    fileprivate func shouldIgnoreOverconstrainedMarginImpl(
        _ containingBlock: WebCore.RenderBoxModelObject,
        _ containerLogicalWidth: WebCore.LayoutUnit,
        _ hasPerpendicularContainingBlock: Bool,
        _ computedValues: WebCore.RenderBox.LogicalExtentComputedValues
    ) -> Bool {
        let obj = self as WebCore.RenderObject
        if isGridItem() || isFlexItemIncludingDeprecated() {
            return true
        }
        // Is this replaced inline?
        if obj.isFloating() || obj.isInline() {
            return true
        }
        // RenderMathMLBlocks take the size of their content so we must not adjust the margin to fill the container size.
        if (containingBlock as WebCore.RenderObject).isRenderMathMLBlock() {
            return true
        }
        if hasPerpendicularContainingBlock {
            return true
        }
        if shouldMarginInlineEndContributeToScrollableOverflow(self) {
            return true
        }
        // A block-level box with an explicit justify-self is aligned within its containing block, so the over-constraint is resolved by alignment
        // rather than by adjusting a margin, leaving the used margins at their specified values.
        // https://drafts.csswg.org/css-align-3/#justify-block
        if let blockFlow = (containingBlock as WebCore.RenderObject).asRenderBlockFlow(), !obj.isAnonymous() {
            if hasExplicitBlockJustifySelf(blockFlow) {
                return true
            }
        }
        return containerLogicalWidth.rawValue() == 0
            || containerLogicalWidth.rawValue()
                == (computedValues.extent + computedValues.margins.start + computedValues.margins.end).rawValue()
    }

    fileprivate func computeLogicalWidthImpl() -> WebCore.RenderBox.LogicalExtentComputedValues {
        let obj = self as WebCore.RenderObject
        var computedValues = WebCore.RenderBox.LogicalExtentComputedValues()
        computedValues.extent = logicalWidth()
        computedValues.position = logicalLeft()
        computedValues.margins.start = marginStart(obj.writingMode())
        computedValues.margins.end = marginEnd(obj.writingMode())

        if obj.isOutOfFlowPositioned() {
            assert(overridingBorderBoxLogicalWidth().value == nil)
            assert(overridingLogicalWidthForFlexBasisComputation().value == nil)
            // FIXME: This calculation is not patched for block-flow yet.
            // https://bugs.webkit.org/show_bug.cgi?id=46500
            return computeOutOfFlowPositionedLogicalWidthImpl(computedValues)
        }

        // The parent box is flexing us, so it has increased or decreased our width. Use the width from the style context.
        // FIXME: Account for block-flow in flexible boxes (webkit.org/b/46418)
        if let parent = obj.parent(),
            (parent as WebCore.RenderObject).isFlexibleBoxIncludingDeprecated(),
            let overridingWidth = overridingBorderBoxLogicalWidth().value
        {
            computedValues.extent = overridingWidth
            return computedValues
        }

        // FIXME: Stretching is the only reason why we don't want the box to be treated as a replaced element, so we could perhaps
        // refactor all this logic, not only for flex and grid since alignment is intended to be applied to any block.
        var treatAsReplaced = false
        if let parent = obj.parent(), let replaced = WebCore.RenderBox.asRenderReplaced(self) {
            // FIXME: Account for block-flow in flexible boxes.
            // https://bugs.webkit.org/show_bug.cgi?id=46418
            let parentObj = parent as WebCore.RenderObject
            let inVerticalBox =
                parentObj.isRenderDeprecatedFlexibleBox()
                && parentObj[.Style].boxOrient() == .Vertical
            let stretching = parentObj[.Style].boxAlign() == .Stretch
            if !inVerticalBox || !stretching {
                treatAsReplaced = !isGridItem() || !hasStretchedLogicalWidth()
            }
            _ = replaced
        }

        let usedLogicalWidthLength =
            overridingLogicalWidthForFlexBasisComputation().value ?? stylePreferredSize(true, true)

        let containerLogicalWidth = maxLayoutUnit(WebCore.LayoutUnit(), callContainingBlockLogicalWidthForContent())
        if obj.isInline(), let replaced = WebCore.RenderBox.asRenderReplaced(self) {
            // just calculate margins
            let inlineMargins = usedInlineDirectionMarginsForWidth(containerLogicalWidth)
            computedValues.margins.start = inlineMargins.first
            computedValues.margins.end = inlineMargins.second
            if treatAsReplaced {
                let evaluatedWidth = replaced.computeReplacedLogicalWidth(.No)
                let totalWidth = evaluatedWidth + borderAndPaddingLogicalWidth()
                computedValues.extent = maxLayoutUnit(totalWidth, callMinContentLogicalWidthContribution())
            }
            return computedValues
        }

        guard let containingBlock = obj.containingBlock() else {
            return computedValues
        }
        let cbObj = containingBlock as WebCore.RenderObject
        let hasPerpendicularContainingBlock = cbObj.isHorizontalWritingMode() != obj.isHorizontalWritingMode()

        // Width calculations
        computedValues.extent = computeLogicalWidthExtentImpl(
            treatAsReplaced,
            usedLogicalWidthLength,
            containerLogicalWidth,
            containingBlock,
            hasPerpendicularContainingBlock
        )

        // Margin calculations.
        if hasPerpendicularContainingBlock || obj.isFloating() || obj.isInline() {
            let inlineMargins = usedInlineDirectionMarginsForWidth(containerLogicalWidth)
            computedValues.margins.start = inlineMargins.first
            computedValues.margins.end = inlineMargins.second
            if hasPerpendicularContainingBlock,
                let blockFlow = (containingBlock as WebCore.RenderObject).asRenderBlockFlow()
            {
                if blockFlow.shouldTrimChildMargin(.BlockStart, self) {
                    computedValues.margins.start = WebCore.LayoutUnit()
                }
                if blockFlow.shouldTrimChildMargin(.BlockEnd, self) {
                    computedValues.margins.end = WebCore.LayoutUnit()
                }
            }
        } else {
            var containerLogicalWidthForAutoMargins = containerLogicalWidth
            if let block = cbObj.asRenderBlock(), avoidsFloatsImpl(), block.containsFloats() {
                containerLogicalWidthForAutoMargins = block.availableLogicalWidthForLine(
                    logicalTop(),
                    callAvailableLogicalHeight(.IncludeMarginBorderPadding)
                )
            }
            let hasInvertedDirection = cbObj.writingMode().isInlineOpposing(obj.writingMode())
            let margins = computeInlineDirectionMarginsImpl(
                containingBlock,
                containerLogicalWidth,
                containerLogicalWidthForAutoMargins,
                computedValues.extent
            )
            if hasInvertedDirection {
                computedValues.margins.end = margins.first
                computedValues.margins.start = margins.second
            } else {
                computedValues.margins.start = margins.first
                computedValues.margins.end = margins.second
            }
        }

        if !shouldIgnoreOverconstrainedMarginImpl(
            containingBlock,
            containerLogicalWidth,
            hasPerpendicularContainingBlock,
            computedValues
        ) {
            let availableSpaceForMargin = containerLogicalWidth - computedValues.extent
            let hasInvertedDirection = cbObj.writingMode().isInlineOpposing(obj.writingMode())
            if hasInvertedDirection {
                computedValues.margins.start = availableSpaceForMargin - computedValues.margins.end
            } else {
                computedValues.margins.end = availableSpaceForMargin - computedValues.margins.start
            }
        }

        return computedValues
    }

    /// C++ `RenderBox::computeLogicalWidthSwift` implementation.
    @cxx
    @implementation
    public func computeLogicalWidthSwift() -> WebCore.RenderBox.LogicalExtentComputedValues {
        computeLogicalWidthImpl()
    }

    fileprivate func computeInlineDirectionMarginsImpl(
        _ containingBlock: WebCore.RenderBoxModelObject,
        _ containerWidth: WebCore.LayoutUnit,
        _ availableSpaceAdjustedWithFloats: WebCore.LayoutUnit?,
        _ childWidth: WebCore.LayoutUnit
    ) -> WebCore.RenderBox.LayoutUnitPair {
        let obj = self as WebCore.RenderObject
        let cbObj = containingBlock as WebCore.RenderObject
        let cbWritingMode = cbObj.writingMode()
        let zoomFactor = styleUsedZoomForLength()

        var marginStartLength = styleMarginEdge(cbWritingMode, false)
        var marginEndLength = styleMarginEdge(cbWritingMode, true)

        // Floats, and inline-level boxes such as inline blocks/tables, don't have their margins increased.
        if obj.isFloating() || obj.isInline() {
            return WebCore.RenderBox.LayoutUnitPair(
                first: WebCore.RenderBox.evaluateMarginEdge(marginStartLength, containerWidth, zoomFactor, true),
                second: WebCore.RenderBox.evaluateMarginEdge(marginEndLength, containerWidth, zoomFactor, true)
            )
        }

        if containingBlock.asRenderFlexibleBox() != nil {
            // We need to let flexbox handle the margin adjustment - otherwise, flexbox
            // will think we're wider than we actually are and calculate line sizes
            // wrong. See also http://dev.w3.org/csswg/css-flexbox/#auto-margins
            if marginStartLength.isAuto() {
                marginStartLength = WebCore.RenderBox.zeroMarginEdge()
            }
            if marginEndLength.isAuto() {
                marginEndLength = WebCore.RenderBox.zeroMarginEdge()
            }
        }

        if WebCore.RenderBox.isRenderGridComputingTrackSizes(containingBlock) {
            if marginStartLength.isAuto() {
                marginStartLength = WebCore.RenderBox.zeroMarginEdge()
            }
            if marginEndLength.isAuto() {
                marginEndLength = WebCore.RenderBox.zeroMarginEdge()
            }
        }

        let containerWidthForMarginAuto = availableSpaceAdjustedWithFloats ?? containerWidth
        // When justify-self provides a modern alignment, it is applied at positioning time with
        // unadjusted margins and supersedes the legacy -webkit-* text-align folding here. A legacy
        // (or normal/stretch) value yields to that folding instead.
        // https://drafts.csswg.org/css-align-3/#justify-block
        let blockFlowCB = (containingBlock as WebCore.RenderObject).asRenderBlockFlow()
        let justifySelfYieldsToTextAlign: Bool
        if let blockFlowCB, !obj.isAnonymous() {
            justifySelfYieldsToTextAlign = !hasExplicitBlockJustifySelf(blockFlowCB)
        } else {
            justifySelfYieldsToTextAlign = true
        }

        // Case One: The object is being centered in the containing block's available logical width.
        let marginAutoCenter =
            marginStartLength.isAuto()
            && marginEndLength.isAuto()
            && childWidth.rawValue() < containerWidthForMarginAuto.rawValue()
        let alignModeCenter =
            justifySelfYieldsToTextAlign
            && cbObj[.Style].textAlign() == .WebKitCenter
            && !marginStartLength.isAuto()
            && !marginEndLength.isAuto()
        if marginAutoCenter || alignModeCenter {
            // Other browsers center the margin box for align=center elements so we match them here.
            let marginStartWidth = WebCore.RenderBox.evaluateMarginEdge(
                marginStartLength,
                containerWidthForMarginAuto,
                zoomFactor,
                true
            )
            let marginEndWidth = WebCore.RenderBox.evaluateMarginEdge(
                marginEndLength,
                containerWidthForMarginAuto,
                zoomFactor,
                true
            )
            let centeredMarginBoxStart = maxLayoutUnit(
                WebCore.LayoutUnit(),
                WebCore.LayoutUnit.fromRawValue(
                    (containerWidthForMarginAuto - childWidth - marginStartWidth - marginEndWidth).rawValue() / 2
                )
            )
            let marginStart = centeredMarginBoxStart + marginStartWidth
            let marginEnd = containerWidthForMarginAuto - childWidth - marginStart + marginEndWidth
            return WebCore.RenderBox.LayoutUnitPair(first: marginStart, second: marginEnd)
        }

        // Case Two: The object is being pushed to the start of the containing block's available logical width.
        if marginEndLength.isAuto() && childWidth.rawValue() < containerWidthForMarginAuto.rawValue() {
            let marginStart = WebCore.RenderBox.evaluateMarginEdge(
                marginStartLength,
                containerWidthForMarginAuto,
                zoomFactor,
                false
            )
            let marginEnd = containerWidthForMarginAuto - childWidth - marginStart
            return WebCore.RenderBox.LayoutUnitPair(first: marginStart, second: marginEnd)
        }

        // Case Three: The object is being pushed to the end of the containing block's available logical width.
        let isBidiLTR = cbWritingMode.isBidiLTR()
        let pushToEndFromTextAlign =
            justifySelfYieldsToTextAlign
            && !marginEndLength.isAuto()
            && ((!isBidiLTR && cbObj[.Style].textAlign() == .WebKitLeft)
                || (isBidiLTR && cbObj[.Style].textAlign() == .WebKitRight))
        if (marginStartLength.isAuto() || pushToEndFromTextAlign)
            && childWidth.rawValue() < containerWidthForMarginAuto.rawValue()
        {
            let marginEnd = WebCore.RenderBox.evaluateMarginEdge(
                marginEndLength,
                containerWidthForMarginAuto,
                zoomFactor,
                false
            )
            let marginStart = containerWidthForMarginAuto - childWidth - marginEnd
            return WebCore.RenderBox.LayoutUnitPair(first: marginStart, second: marginEnd)
        }

        // Case Four: Either no auto margins, or our width is >= the container width (css2.1, 10.3.3). In that case
        // auto margins will just turn into 0.
        return WebCore.RenderBox.LayoutUnitPair(
            first: WebCore.RenderBox.evaluateMarginEdge(marginStartLength, containerWidth, zoomFactor, true),
            second: WebCore.RenderBox.evaluateMarginEdge(marginEndLength, containerWidth, zoomFactor, true)
        )
    }

    /// C++ `RenderBox::computeInlineDirectionMarginsSwift` implementation.
    @cxx
    @implementation
    public func computeInlineDirectionMarginsSwift(
        _ containingBlock: WebCore.RenderBoxModelObject?,
        _ containerWidth: WebCore.LayoutUnit,
        _ availableSpaceAdjustedWithFloats: WebCore.RenderBox.OptionalLayoutUnit,
        _ childWidth: WebCore.LayoutUnit
    ) -> WebCore.RenderBox.LayoutUnitPair {
        guard let containingBlock else {
            return WebCore.RenderBox.LayoutUnitPair(first: WebCore.LayoutUnit(), second: WebCore.LayoutUnit())
        }
        return computeInlineDirectionMarginsImpl(
            containingBlock,
            containerWidth,
            availableSpaceAdjustedWithFloats.value,
            childWidth
        )
    }

    fileprivate func overrideLogicalHeightForSizeContainmentImpl() {
        let intrinsicHeight: WebCore.LayoutUnit
        if let height = explicitIntrinsicInnerLogicalHeight().value {
            intrinsicHeight = height
        } else if (self as WebCore.RenderObject).isRenderMenuList() {
            // RenderMenuList has its own theme, if there isn't explicitIntrinsicInnerLogicalHeight,
            // as a size containment, it should be treated as if there is no content, and the height
            // should the original logical height for theme.
            return
        } else {
            intrinsicHeight = WebCore.LayoutUnit()
        }

        // We need the exact width of border and padding here, yet we can't use borderAndPadding* interfaces.
        // Because these interfaces evetually call borderAfter/Before, and RenderBlock::borderBefore
        // adds extra border to fieldset by adding intrinsicBorderForFieldset which is not needed here.
        let borderAndPadding = renderBoxBorderAndPaddingLogicalHeight()
        setLogicalHeight(intrinsicHeight + borderAndPadding + WebCore.LayoutUnit(scrollbarLogicalHeight()))
    }

    /// C++ `RenderBox::overrideLogicalHeightForSizeContainment` implementation.
    @cxx
    @implementation
    public func overrideLogicalHeightForSizeContainment() {
        overrideLogicalHeightForSizeContainmentImpl()
    }

    fileprivate func updateLogicalHeightImpl() {
        if (self as WebCore.RenderElement).shouldApplySizeContainment()
            && !(self as WebCore.RenderObject).isRenderGrid()
        {
            overrideLogicalHeightForSizeContainmentImpl()
        }

        if let parent = (self as WebCore.RenderObject).parent(),
            let flexContainer = parent.asRenderFlexibleBox()
        {
            flexContainer.setFlexItemContentLogicalHeightFromLayout(self, contentBoxLogicalHeight())
        }

        let computedValues = callComputeLogicalHeight(logicalHeight(), logicalTop())
        setLogicalHeight(computedValues.extent)
        setLogicalTop(computedValues.position)
        setMarginBefore(computedValues.margins.before)
        setMarginAfter(computedValues.margins.after)
    }

    /// C++ `RenderBox::updateLogicalHeight` implementation.
    @cxx
    @implementation
    public func updateLogicalHeight() {
        updateLogicalHeightImpl()
    }

    fileprivate func usedLogicalHeightFromContextImpl(
        _ parent: WebCore.RenderElement,
        _ logicalHeight: WebCore.LayoutUnit
    ) -> WebCore.LayoutUnit? {
        let obj = self as WebCore.RenderObject
        // Tables use the passed-in height (not the style height or the aspect ratio, which RenderTable::layout() applies) even when
        // they are flex/grid items.
        if obj.isRenderTable() {
            return logicalHeight
        }

        let parentObj = parent as WebCore.RenderObject
        if parent.asRenderFlexibleBox() != nil {
            if overridingLogicalHeightForFlexBasisComputation().value != nil {
                assert(overridingBorderBoxLogicalHeight().value == nil)
                return nil
            }
            if let overridingHeight = overridingBorderBoxLogicalHeight().value {
                return overridingHeight
            }
            if let replaced = WebCore.RenderBox.asRenderReplaced(self) {
                return replaced.computeReplacedLogicalHeight(.init()) + borderAndPaddingLogicalHeight()
            }
            return nil
        }

        if parentObj.isRenderDeprecatedFlexibleBox() {
            if let overridingHeight = overridingBorderBoxLogicalHeight().value {
                return overridingHeight
            }

            let inHorizontalBox = parentObj[.Style].boxOrient() == .Horizontal
            let stretching = parentObj[.Style].boxAlign() == .Stretch
            if let replaced = WebCore.RenderBox.asRenderReplaced(self), !inHorizontalBox || !stretching {
                return replaced.computeReplacedLogicalHeight(.init())
                    + borderAndPaddingLogicalHeight()
            }

            // Block children of horizontal flexible boxes fill the height of the box.
            if stylePreferredSize(true, false).isAuto()
                && inHorizontalBox
                && WebCore.RenderBox.isDeprecatedFlexBoxStretchingChildren(parentObj),
                let flexBox = parentObj.asRenderBox()
            {
                return flexBox.contentBoxLogicalHeight()
                    - marginBefore(obj.writingMode())
                    - marginAfter(obj.writingMode())
            }
            return nil
        }

        if parent.isRenderGrid() {
            if let overridingHeight = overridingBorderBoxLogicalHeight().value {
                return overridingHeight
            }
            if let replaced = WebCore.RenderBox.asRenderReplaced(self) {
                return replaced.computeReplacedLogicalHeight(.init()) + borderAndPaddingLogicalHeight()
            }
            return nil
        }

        // Shadow content of a replaced element, sized by RenderReplaced::layoutShadowContent().
        if WebCore.RenderBox.asRenderReplaced(parentObj) != nil {
            if let overridingHeight = overridingBorderBoxLogicalHeight().value {
                return overridingHeight
            }
        }

        if let replaced = WebCore.RenderBox.asRenderReplaced(self) {
            return replaced.computeReplacedLogicalHeight(.init()) + borderAndPaddingLogicalHeight()
        }

        return nil
    }

    fileprivate func computeUsedLogicalHeightImpl(
        _ parent: WebCore.RenderElement,
        _ logicalHeight: WebCore.LayoutUnit,
        _ computedLogicalHeight: WebCore.Style.PreferredSize,
        _ fallbackExtent: WebCore.LayoutUnit
    ) -> WebCore.LayoutUnit {
        // When this box is being laid out only to measure its intrinsic size
        // contribution (e.g. an orthogonal child probed by its block container),
        // its own min/max block-size must resolve per the intrinsic-size rules of
        // CSS Sizing 3 section 5.1 rather than against the not-yet-known container.
        let isComputingIntrinsicSize: WebCore.IsComputingIntrinsicSize =
            ((layoutContextFlags() & 2) != 0) ? .Yes : .No
        if let heightFromFormattingContext = usedLogicalHeightFromContextImpl(parent, logicalHeight) {
            return heightFromFormattingContext
        }

        // Callers passing LayoutUnit::max() for logicalHeight means an indefinite height, so
        // translate this to a nullopt intrinsic height for further logical height computations.
        var intrinsicHeight: WebCore.LayoutUnit? =
            logicalHeight.rawValue() != WebCore.LayoutUnit.max().rawValue() ? logicalHeight : nil

        if shouldComputeLogicalHeightFromAspectRatio() {
            if let h = intrinsicHeight, self[.Style].boxSizing() == .ContentBox {
                intrinsicHeight = h - renderBoxBorderAndPaddingLogicalHeight()
            }
            var heightFromAspectRatio = blockSizeFromAspectRatioForOwnStyle(logicalWidth())
            if computedLogicalHeight.isCalcSize() {
                let keywordContentLogicalHeight = maxLayoutUnit(
                    WebCore.LayoutUnit(),
                    heightFromAspectRatio - borderAndPaddingLogicalHeight()
                )
                heightFromAspectRatio = adjustBorderBoxLogicalHeightForBoxSizing(
                    resolveCalcSizeLogicalHeight(
                        computedLogicalHeight.calcSize(),
                        keywordContentLogicalHeight,
                        WebCore.LayoutUnit()
                    )
                )
            }
            return constrainLogicalHeightByMinMax(
                heightFromAspectRatio,
                intrinsicHeight.map { .init($0) } ?? .init(),
                isComputingIntrinsicSize
            )
        }

        if let h = intrinsicHeight {
            intrinsicHeight = h - borderAndPaddingLogicalHeight()
        }
        let optIntrinsic: WebCore.RenderBox.OptionalLayoutUnit = intrinsicHeight.map { .init($0) } ?? .init()
        let mainOrPreferredHeight =
            computeLogicalHeightUsing(computedLogicalHeight, optIntrinsic).value ?? fallbackExtent
        return constrainLogicalHeightByMinMax(mainOrPreferredHeight, optIntrinsic, isComputingIntrinsicSize)
    }

    fileprivate func computeLogicalHeightImpl(
        _ logicalHeight: WebCore.LayoutUnit,
        _ logicalTop: WebCore.LayoutUnit
    ) -> WebCore.RenderBox.LogicalExtentComputedValues {
        let obj = self as WebCore.RenderObject
        var computedValues = WebCore.RenderBox.LogicalExtentComputedValues()
        computedValues.extent = logicalHeight
        computedValues.position = logicalTop

        // Inline non-replaced elements do not support a height property.
        if obj.isInline() && !obj.isBlockLevelReplacedOrAtomicInline() {
            return computedValues
        }

        // Let's allow the table cell to compute its preferred size.
        if (self as WebCore.RenderObject).isRenderTableCell() && !((WebCore.RenderBox.tableCellLayoutFlags(self) & 4) != 0) {
            // Use the value set by table layout for orthogonal cells which in this case the logical width of the cell from the table's point of view.
            // see RenderTableCell::setCellLogicalWidth.
            if (WebCore.RenderBox.tableCellLayoutFlags(self) & 8) != 0 {
                computedValues.extent = overridingBorderBoxLogicalHeight().value ?? computedValues.extent
            }
            return computedValues
        }

        if obj.isOutOfFlowPositioned() {
            return computeOutOfFlowPositionedLogicalHeightImpl(computedValues)
        }

        guard let parent = obj.parent() else {
            return computedValues
        }

        let computedLogicalHeight: WebCore.Style.PreferredSize
        if parent.asRenderFlexibleBox() != nil,
            let overridingHeight = overridingLogicalHeightForFlexBasisComputation().value
        {
            assert(overridingBorderBoxLogicalHeight().value == nil)
            computedLogicalHeight = overridingHeight
        } else {
            computedLogicalHeight = stylePreferredSize(true, false)
        }

        computedValues.extent = computeUsedLogicalHeightImpl(
            parent,
            logicalHeight,
            computedLogicalHeight,
            computedValues.extent
        )

        if let containingBlock = obj.containingBlock() {
            let cbObj = containingBlock as WebCore.RenderObject
            let hasPerpendicularContainingBlock = cbObj.isHorizontalWritingMode() != obj.isHorizontalWritingMode()
            let shouldFlipBeforeAfter =
                hasPerpendicularContainingBlock
                ? shouldFlipBeforeAfterMargins(cbObj.writingMode(), obj.writingMode())
                : cbObj.writingMode().isBlockOpposing(obj.writingMode())

            let computedMargins: WebCore.RenderBox.LayoutUnitPair
            if hasPerpendicularContainingBlock {
                computedMargins = computeInlineDirectionMarginsImpl(
                    containingBlock,
                    callContainingBlockLogicalWidthForContent(),
                    nil,
                    computedValues.extent
                )
            } else {
                computedMargins = computeBlockDirectionMarginsImpl(containingBlock)
            }
            computedValues.margins.before = shouldFlipBeforeAfter ? computedMargins.second : computedMargins.first
            computedValues.margins.after = shouldFlipBeforeAfter ? computedMargins.first : computedMargins.second
        }

        // WinIE quirk: The <html> block always fills the entire canvas in quirks mode. The <body> always fills the
        // <html> block in quirks mode. Only apply this quirk if the block is normal flow and no height
        // is specified. When we're printing, we also need this quirk if the body or root has a percentage
        // height since we don't set a height in RenderView when we're printing. So without this quirk, the
        // height has nothing to be a percentage of, and it ends up being 0. That is bad.
        var paginatedContentNeedsBaseHeight = false
        if obj.document().printing() && computedLogicalHeight.isPercentOrCalculated() && !obj.isInline() {
            if obj.isDocumentElementRenderer() {
                paginatedContentNeedsBaseHeight = true
            } else if obj.isBody(),
                let docElemRenderer = document().documentElement()?.renderer(),
                WebCore.RenderObject.isSameRenderer(parent, docElemRenderer)
            {
                paginatedContentNeedsBaseHeight = docElemRenderer[.Style].logicalHeight().isPercentOrCalculated()
            }
        }

        if stretchesToViewport() || paginatedContentNeedsBaseHeight {
            let margins = collapsedMarginBefore() + collapsedMarginAfter()
            let visibleHeight = obj.view().pageOrViewLogicalHeight()
            if obj.isDocumentElementRenderer() {
                computedValues.extent = maxLayoutUnit(computedValues.extent, visibleHeight - margins)
            } else if let parentBox = (parent as WebCore.RenderObject).asRenderBox() {
                let parentWM = (parent as WebCore.RenderObject).writingMode()
                let marginsBordersPadding =
                    margins
                    + parentBox.marginBefore(parentWM)
                    + parentBox.marginAfter(parentWM)
                    + parentBox.borderAndPaddingLogicalHeight()
                computedValues.extent = maxLayoutUnit(computedValues.extent, visibleHeight - marginsBordersPadding)
            }
        }

        return computedValues
    }

    /// C++ `RenderBox::computeLogicalHeight` implementation.
    @cxx
    @implementation
    public func computeLogicalHeight(
        _ logicalHeight: WebCore.LayoutUnit,
        _ logicalTop: WebCore.LayoutUnit
    ) -> WebCore.RenderBox.LogicalExtentComputedValues {
        computeLogicalHeightImpl(logicalHeight, logicalTop)
    }

    fileprivate func computeLogicalHeightForIntrinsicWidthContributionImpl() -> WebCore.LayoutUnit {
        // FIXME:: We should probably return something other than just
        // border + padding, but for now we have no good way to do anything else
        // without layout, so we just use that.
        var estimatedHeight = borderAndPaddingLogicalHeight()
        if (self as WebCore.RenderElement).shouldApplySizeContainment() {
            if let height = explicitIntrinsicInnerLogicalHeight().value {
                estimatedHeight = estimatedHeight + height + WebCore.LayoutUnit(scrollbarLogicalHeight())
            }
        }
        let intrinsicHeight = WebCore.RenderBox.OptionalLayoutUnit(estimatedHeight - borderAndPaddingLogicalHeight())
        let resolvedHeight = computeLogicalHeightUsing(stylePreferredSize(true, false), intrinsicHeight).value ?? estimatedHeight
        return constrainLogicalHeightByMinMax(resolvedHeight, intrinsicHeight, .Yes)
    }

    /// C++ `RenderBox::computeLogicalHeightForIntrinsicWidthContribution` implementation.
    @cxx
    @implementation
    public func computeLogicalHeightForIntrinsicWidthContribution() -> WebCore.LayoutUnit {
        computeLogicalHeightForIntrinsicWidthContributionImpl()
    }

    fileprivate func computeIntrinsicLogicalHeightBodyImpl() -> WebCore.LayoutUnit {
        let obj = self as WebCore.RenderObject
        // The block-axis size of an already-laid-out box is simply its logical height.
        if !obj.needsLayout() {
            return logicalHeight()
        }

        let logicalWidthSize = stylePreferredSize(true, true)
        if let fixedWidth = logicalWidthSize.tryFixed().value, shouldComputeLogicalHeightFromAspectRatio() {
            let resolvedWidth = WebCore.RenderBox.resolveNonnegativeLengthZoom(
                fixedWidth,
                styleUsedZoomForLength()
            )
            return blockSizeFromAspectRatioForOwnStyle(resolvedWidth)
        }

        // Lay the box out to compute its content-based logical height, then setNeedsLayout() so it lays
        // out again during the normal layout pass. Marking only this box (OnlyThis), and not its
        // descendants, is enough: a descendant whose logical height resolves against this box (a
        // percentage/calc logical height, or stretch/fill-available) is added to this box's
        // percentHeightDescendants while laying out here, so dirtyForLayoutFromPercentageHeightDescendants()
        // marks it for layout when this box lays out again and it resolves against the final logical
        // height. A descendant that does not resolve against this box's logical height is unaffected and need not lay out again.
        (self as WebCore.RenderElement).layoutIfNeeded()
        let blockSize = logicalHeight()
        obj.setNeedsLayout(.OnlyThis)
        return blockSize
    }

    /// C++ `RenderBox::computeIntrinsicLogicalHeightBody` implementation.
    @cxx
    @implementation
    public func computeIntrinsicLogicalHeightBody() -> WebCore.LayoutUnit {
        computeIntrinsicLogicalHeightBodyImpl()
    }

    fileprivate func minContentLogicalWidthContributionImpl() -> WebCore.LayoutUnit {
        let raw = intrinsicLogicalWidthContributionsIgnoringMinMaxPair()
        let constrained = callConstrainIntrinsicLogicalWidthContributionsByMinMax(raw.first, raw.second)
        return constrained.first
    }

    /// C++ `RenderBox::minContentLogicalWidthContribution` implementation.
    @cxx
    @implementation
    public func minContentLogicalWidthContribution() -> WebCore.LayoutUnit {
        minContentLogicalWidthContributionImpl()
    }

    fileprivate func maxContentLogicalWidthContributionImpl() -> WebCore.LayoutUnit {
        let raw = intrinsicLogicalWidthContributionsIgnoringMinMaxPair()
        let constrained = callConstrainIntrinsicLogicalWidthContributionsByMinMax(raw.first, raw.second)
        return constrained.second
    }

    /// C++ `RenderBox::maxContentLogicalWidthContribution` implementation.
    @cxx
    @implementation
    public func maxContentLogicalWidthContribution() -> WebCore.LayoutUnit {
        maxContentLogicalWidthContributionImpl()
    }

    fileprivate func hasFixedLogicalWidthForIntrinsicContributionImpl() -> Bool {
        let logicalWidth = overridingLogicalWidthForFlexBasisComputation().value ?? stylePreferredSize(true, true)
        if logicalWidth.isFitContentFunction() {
            return logicalWidth.fitContentArgument().isFixed()
        }
        guard let fixedWidth = logicalWidth.tryFixed().value else {
            return false
        }
        if !fixedWidth.isPositiveOrZero() {
            return false
        }
        let zoomedInt = WebCore.RenderBox.resolveNonnegativeLengthZoom(fixedWidth, styleUsedZoomForLength()).toInt()
        return !(isDeprecatedFlexItem() && zoomedInt == 0)
    }

    fileprivate func constrainIntrinsicLogicalWidthContributionsByMinMaxImpl(
        _ initialMin: WebCore.LayoutUnit,
        _ initialMax: WebCore.LayoutUnit
    ) -> WebCore.RenderBox.LayoutUnitPair {
        let minLogicalWidth = styleMinimumSize(true, true)
        let maxLogicalWidth = styleMaximumSize(true, true)
        if minLogicalWidth.isAuto() && maxLogicalWidth.isNone() {
            return WebCore.RenderBox.LayoutUnitPair(first: initialMin, second: initialMax)
        }

        // min-width and max-width apply to the content box.
        let borderAndPadding = borderAndPaddingLogicalWidth()
        var minIntrinsicLogicalWidth = initialMin - borderAndPadding
        var maxIntrinsicLogicalWidth = initialMax - borderAndPadding

        // A fixed inline width has already replaced the contributions with itself in
        // computeIntrinsicLogicalWidthContributions(), so a keyword minimum or maximum cannot read the
        // content based size back out of them and has to measure it again. So has a fit-content() with a
        // fixed argument.
        // (A zero-width deprecated flex item still flexes, so its 0 is not a usable fixed width.)
        let hasFixedWidth = hasFixedLogicalWidthForIntrinsicContributionImpl()
        let zoom = styleUsedZoomForLength()

        // A fit-content() bound clamps its argument between the box's own min-content and max-content sizes. A percentage
        // argument resolves to the initial value here, so "For a maximum size property, treat it as max-content. For a
        // minimum size property, treat it as min-content." (https://drafts.csswg.org/css-sizing-4/#cyclic-percentage-contribution)
        // Otherwise a keyword bound is the box's own min-content/max-content size, which includes the min/max sizes transferred
        // through the aspect ratio: an indefinite maximum doesn't cap those (CSS Sizing 4 section 5.3).
        // A stretch() bound takes its margins off, resolved against zero as the contributions resolve them.
        let usedMaxLogicalWidth: WebCore.LayoutUnit
        if let fixedMax = maxLogicalWidth.tryFixed().value {
            // FIXME: We should be able to handle other values for the max logical width here.
            let resolved = WebCore.RenderBox.resolveNonnegativeLengthZoom(fixedMax, zoom)
            usedMaxLogicalWidth = adjustContentBoxLogicalWidthForBoxSizing(
                maxLogicalWidth,
                resolved,
                .init(WebCore.LayoutUnit())
            )
        } else if maxLogicalWidth.isFitContentFunction() {
            let minW = hasFixedWidth ? measureKeywordLogicalWidthInScope(false) : minIntrinsicLogicalWidth
            let maxW = hasFixedWidth ? measureKeywordLogicalWidthInScope(true) : maxIntrinsicLogicalWidth
            usedMaxLogicalWidth =
                fitContentFunctionContentLogicalWidthContribution(maxLogicalWidth.fitContentArgument(), minW, maxW).value
                ?? maxW
        } else if maxLogicalWidth.isMinContent() || maxLogicalWidth.isMaxContent() {
            let isMax = maxLogicalWidth.isMaxContent()
            var keywordWidth =
                hasFixedWidth
                ? measureKeywordLogicalWidthInScope(isMax)
                : (isMax ? maxIntrinsicLogicalWidth : minIntrinsicLogicalWidth)
            if maxLogicalWidth.isCalcSize() {
                keywordWidth = resolveCalcSizeLogicalWidth(maxLogicalWidth.calcSize(), keywordWidth, WebCore.LayoutUnit())
            }
            usedMaxLogicalWidth = keywordWidth
        } else {
            usedMaxLogicalWidth = WebCore.LayoutUnit.max()
        }

        let usedMinLogicalWidth: WebCore.LayoutUnit
        if let fixedMin = minLogicalWidth.tryFixed().value, fixedMin.isPositive() {
            // FIXME: We should be able to handle other values for the min logical width here.
            let resolved = WebCore.RenderBox.resolveNonnegativeLengthZoom(fixedMin, zoom)
            usedMinLogicalWidth = adjustContentBoxLogicalWidthForBoxSizing(
                minLogicalWidth,
                resolved,
                .init(WebCore.LayoutUnit())
            )
        } else if minLogicalWidth.isFitContentFunction() {
            let minW = hasFixedWidth ? measureKeywordLogicalWidthInScope(false) : minIntrinsicLogicalWidth
            let maxW = hasFixedWidth ? measureKeywordLogicalWidthInScope(true) : maxIntrinsicLogicalWidth
            usedMinLogicalWidth =
                fitContentFunctionContentLogicalWidthContribution(minLogicalWidth.fitContentArgument(), minW, maxW).value
                ?? minW
        } else if minLogicalWidth.isMinContent() || minLogicalWidth.isMaxContent() {
            // A min-content minimum floors the contribution at the box's own min-content size,
            // so a smaller max-width cannot clamp it below that (min wins over max).
            let isMax = minLogicalWidth.isMaxContent()
            var keywordWidth =
                hasFixedWidth
                ? measureKeywordLogicalWidthInScope(isMax)
                : (isMax ? maxIntrinsicLogicalWidth : minIntrinsicLogicalWidth)
            if minLogicalWidth.isCalcSize() {
                keywordWidth = resolveCalcSizeLogicalWidth(minLogicalWidth.calcSize(), keywordWidth, WebCore.LayoutUnit())
            }
            usedMinLogicalWidth = keywordWidth
        } else {
            usedMinLogicalWidth = WebCore.LayoutUnit()
        }

        maxIntrinsicLogicalWidth = minLayoutUnit(maxIntrinsicLogicalWidth, usedMaxLogicalWidth)
        minIntrinsicLogicalWidth = minLayoutUnit(minIntrinsicLogicalWidth, usedMaxLogicalWidth)

        maxIntrinsicLogicalWidth = maxLayoutUnit(maxIntrinsicLogicalWidth, usedMinLogicalWidth)
        minIntrinsicLogicalWidth = maxLayoutUnit(minIntrinsicLogicalWidth, usedMinLogicalWidth)

        return WebCore.RenderBox.LayoutUnitPair(
            first: minIntrinsicLogicalWidth + borderAndPadding,
            second: maxIntrinsicLogicalWidth + borderAndPadding
        )
    }

    /// C++ `RenderBox::constrainIntrinsicLogicalWidthContributionsByMinMaxSwift` implementation.
    @cxx
    @implementation
    public func constrainIntrinsicLogicalWidthContributionsByMinMaxSwift(
        _ minContribution: WebCore.LayoutUnit,
        _ maxContribution: WebCore.LayoutUnit
    ) -> WebCore.RenderBox.LayoutUnitPair {
        constrainIntrinsicLogicalWidthContributionsByMinMaxImpl(minContribution, maxContribution)
    }

    fileprivate func computeBlockDirectionMarginsImpl(
        _ containingBlock: WebCore.RenderBoxModelObject
    ) -> WebCore.RenderBox.LayoutUnitPair {
        // First assert that we're not calling this method on box types that don't support margins.
        let obj = self as WebCore.RenderObject
        assert(!obj.isRenderTableCell())
        assert(!obj.isRenderTableRow())
        assert(!obj.isRenderTableSection())
        assert(!obj.isRenderTableCol())

        // Margins are calculated with respect to the logical width of the containing block (8.3)
        let availableSpace = callContainingBlockLogicalWidthForContent()
        return usedBlockDirectionMarginsForWritingModeAndWidth(
            (containingBlock as WebCore.RenderObject).writingMode(),
            availableSpace
        )
    }

    /// C++ `RenderBox::computeBlockDirectionMarginsSwift` implementation.
    @cxx
    @implementation
    public func computeBlockDirectionMarginsSwift(
        _ containingBlock: WebCore.RenderBoxModelObject?
    ) -> WebCore.RenderBox.LayoutUnitPair {
        guard let containingBlock else {
            return WebCore.RenderBox.LayoutUnitPair(first: WebCore.LayoutUnit(), second: WebCore.LayoutUnit())
        }
        return computeBlockDirectionMarginsImpl(containingBlock)
    }

    fileprivate func computeAndSetBlockDirectionMarginsImpl(_ containingBlock: WebCore.RenderBlock) {
        let margins = computeBlockDirectionMarginsImpl(containingBlock)
        containingBlock.setMarginBeforeForChild(self, margins.first)
        containingBlock.setMarginAfterForChild(self, margins.second)
    }

    /// C++ `RenderBox::computeAndSetBlockDirectionMargins` implementation.
    @cxx
    @implementation
    public func computeAndSetBlockDirectionMargins(_ containingBlock: borrowing WebCore.RenderBlock) {
        computeAndSetBlockDirectionMarginsImpl(containingBlock)
    }

    // MARK: - Positioned Layout

    fileprivate func containingBlockRangeForPositionedImpl(
        _ container: WebCore.RenderBoxModelObject,
        _ physicalAxis: WebCore.BoxAxis
    ) -> WebCore.LayoutRange {
        let containerObj = container as WebCore.RenderObject
        assert(
            (container as WebCore.RenderElement).canContainAbsolutelyPositionedObjectsForSwift()
                || (container as WebCore.RenderElement).canContainFixedPositionObjectsForSwift()
        )

        let isContainerInlineAxis = physicalAxis == containerObj.writingMode().inlineAxis()
        let startEdge = isContainerInlineAxis ? container.borderLogicalLeft() : container.borderBefore()

        if (self as WebCore.RenderElement).isFixedPositioned(),
            let renderView = containerObj.asRenderView()
        {
            return isContainerInlineAxis
                ? WebCore.LayoutRange(startEdge, renderView.clientLogicalWidthForFixedPosition())
                : WebCore.LayoutRange(startEdge, renderView.clientLogicalHeightForFixedPosition())
        }

        // Inline containing blocks are formed by positioned (e.g. relative, sticky) inline boxes and by inline boxes with (backdrop-)filter.
        // A replaced element with children (e.g. a positioned canvas with drawable content) is a containing block as well.
        if containerObj.isInlineBox() || WebCore.RenderBox.asRenderReplaced(containerObj) != nil {
            return isContainerInlineAxis
                ? WebCore.LayoutRange(startEdge, container.paddingBoxLogicalWidth())
                : WebCore.LayoutRange(startEdge, container.paddingBoxLogicalHeight())
        }

        // The block that keeps this out-of-flow box: the container itself, or the nearest non-anonymous block for a container that
        // is not a block (e.g. a positioned table section).
        guard let containingBlock = container.nearestNonAnonymousContainingBlockIncludingSelf() else {
            assertionFailure()
            return WebCore.LayoutRange()
        }

        if let firstFragmentSize = WebCore.RenderBox.fragmentedFlowFirstFragmentContentSize(containingBlock, isContainerInlineAxis).value {
            return WebCore.LayoutRange(startEdge, firstFragmentSize)
        }

        if var size = enclosingFlowFragmentLogicalWidth(containingBlock, physicalAxis).value {
            let cbBox = containingBlock as WebCore.RenderBox
            if physicalAxis == .Horizontal {
                size = size - (cbBox.borderBoxWidth() - cbBox.paddingBoxWidth())
            } else {
                size = size - (cbBox.borderBoxHeight() - cbBox.paddingBoxHeight())
            }
            return WebCore.LayoutRange(startEdge, maxLayoutUnit(WebCore.LayoutUnit(), size))
        }

        let cbBox = containingBlock as WebCore.RenderBox
        if !self[.Style].positionAreaIsNone()
            && cbBox.hasRenderOverflow()
            && cbBox.hasPotentiallyScrollableOverflow()
        {
            return getScrollableContainingBlockRange(cbBox, physicalAxis)
        }

        return physicalAxis == .Horizontal
            ? WebCore.LayoutRange(startEdge, cbBox.paddingBoxWidth())
            : WebCore.LayoutRange(startEdge, cbBox.paddingBoxHeight())
    }

    /// C++ `RenderBox::containingBlockRangeForPositioned` implementation.
    @cxx
    @implementation
    public func containingBlockRangeForPositioned(
        _ container: borrowing WebCore.RenderBoxModelObject,
        _ physicalAxis: WebCore.BoxAxis
    ) -> WebCore.LayoutRange {
        containingBlockRangeForPositionedImpl(container, physicalAxis)
    }

    fileprivate func computeOutOfFlowPositionedWidthFallbackImpl(
        _ inlineConstraints: WebCore.RenderBox.PositionedConstraintsSnapshot
    ) -> WebCore.LayoutUnit {
        let shrinkToFit = inlineConstraints.insetFitsContent || !inlineConstraints.stretchApplies
        if shrinkToFit {
            let preferredWidth = callMaxContentLogicalWidthContribution() - inlineConstraints.bordersPlusPadding
            let preferredMinWidth = callMinContentLogicalWidthContribution() - inlineConstraints.bordersPlusPadding
            return minLayoutUnit(maxLayoutUnit(preferredMinWidth, inlineConstraints.availableContentSpace), preferredWidth)
        }
        return inlineConstraints.availableContentSpace
    }

    fileprivate func computeOutOfFlowPositionedLogicalWidthUsingPreferredImpl(
        _ logicalWidth: WebCore.Style.PreferredSize,
        _ inlineConstraints: WebCore.RenderBox.PositionedConstraintsSnapshot
    ) -> WebCore.LayoutUnit {
        let bordersPlusPadding = inlineConstraints.bordersPlusPadding
        let containingSize = inlineConstraints.containingSize
        let containingInlineSize = inlineConstraints.containingInlineSize
        let zoom = styleUsedZoomForLength()

        let keywordLogicalWidth: WebCore.LayoutUnit
        if let fixedWidth = logicalWidth.tryFixed().value {
            let resolved = WebCore.RenderBox.resolveNonnegativeLengthZoom(fixedWidth, zoom)
            keywordLogicalWidth = adjustContentBoxLogicalWidthForBoxSizing(logicalWidth, resolved, .init(containingInlineSize))
        } else if let pctWidth = logicalWidth.tryPercentage().value {
            let resolved = WebCore.RenderBox.evaluatePercentage(pctWidth, containingSize)
            keywordLogicalWidth = adjustContentBoxLogicalWidthForBoxSizing(logicalWidth, resolved, .init(containingInlineSize))
        } else if logicalWidth.isCalculated() && !logicalWidth.isCalcSize() {
            let resolved = logicalWidth.evaluatePercentageHeight(availableHeight: containingSize, zoom: zoom)
            keywordLogicalWidth = adjustContentBoxLogicalWidthForBoxSizing(logicalWidth, resolved, .init(containingInlineSize))
        } else if logicalWidth.isCalcSize() && !logicalWidth.calcSize().behavesAsKeyword() {
            let resolved = WebCore.RenderBox.evaluateCalcSize(logicalWidth.calcSize(), containingSize, zoom)
            keywordLogicalWidth = adjustContentBoxLogicalWidthForBoxSizing(resolved)
        } else if logicalWidth.isFitContentFunction() {
            // "The <length-percentage> argument is resolved exactly as for <length-percentage> values standing alone",
            // so against the containing block rather than the space the insets leave.
            let measured = computeFitContentFunctionLogicalWidthInScope(
                logicalWidth.fitContentArgument(),
                containingSize,
                bordersPlusPadding
            )
            keywordLogicalWidth = maxLayoutUnit(WebCore.LayoutUnit(), measured - bordersPlusPadding)
        } else if logicalWidth.isStretch() || logicalWidth.isFillAvailable() {
            keywordLogicalWidth = inlineConstraints.availableContentSpace
        } else if logicalWidth.isFitContent() || logicalWidth.isMinContent() || logicalWidth.isMaxContent() {
            let availableSpace = containingSize - inlineConstraints.insetBeforeValue - inlineConstraints.insetAfterValue
            let measured = computeIntrinsicSizingKeywordWidthInScope(logicalWidth, availableSpace, bordersPlusPadding)
            keywordLogicalWidth = maxLayoutUnit(WebCore.LayoutUnit(), measured - bordersPlusPadding)
        } else if logicalWidth.isIntrinsic() {
            if shouldComputeLogicalWidthFromAspectRatio() {
                keywordLogicalWidth = containingSize
            } else {
                keywordLogicalWidth = computeOutOfFlowPositionedWidthFallbackImpl(inlineConstraints)
            }
        } else if logicalWidth.isAuto() {
            if shouldComputeLogicalWidthFromAspectRatio(), let cb = (self as WebCore.RenderObject).containingBlock() {
                let widthFromAR = constrainLogicalWidthByMinMax(
                    computeLogicalWidthFromAspectRatio(),
                    containingSize,
                    cb,
                    .No
                )
                keywordLogicalWidth =
                    self[.Style].boxSizingForAspectRatio() == .BorderBox
                    ? widthFromAR
                    : widthFromAR - bordersPlusPadding
            } else {
                keywordLogicalWidth = computeOutOfFlowPositionedWidthFallbackImpl(inlineConstraints)
            }
        } else {
            keywordLogicalWidth = containingSize
        }

        if logicalWidth.isCalcSize() {
            let calcSizeWidth = logicalWidth.calcSize()
            if calcSizeWidth.behavesAsKeyword() {
                return resolveCalcSizeLogicalWidth(calcSizeWidth, keywordLogicalWidth, containingSize)
            }
        }
        return keywordLogicalWidth
    }

    fileprivate func computeOutOfFlowPositionedLogicalWidthUsingMinimumImpl(
        _ logicalWidth: WebCore.Style.MinimumSize,
        _ inlineConstraints: WebCore.RenderBox.PositionedConstraintsSnapshot
    ) -> WebCore.LayoutUnit {
        let bordersPlusPadding = inlineConstraints.bordersPlusPadding
        let containingSize = inlineConstraints.containingSize
        let containingInlineSize = inlineConstraints.containingInlineSize
        let zoom = styleUsedZoomForLength()

        let keywordLogicalWidth: WebCore.LayoutUnit
        if let fixedWidth = logicalWidth.tryFixed().value {
            let resolved = WebCore.RenderBox.resolveNonnegativeLengthZoom(fixedWidth, zoom)
            keywordLogicalWidth = adjustContentBoxLogicalWidthForBoxSizing(logicalWidth, resolved, .init(containingInlineSize))
        } else if let pctWidth = logicalWidth.tryPercentage().value {
            let resolved = WebCore.RenderBox.evaluatePercentage(pctWidth, containingSize)
            keywordLogicalWidth = adjustContentBoxLogicalWidthForBoxSizing(logicalWidth, resolved, .init(containingInlineSize))
        } else if logicalWidth.isCalculated() && !logicalWidth.isCalcSize() {
            let resolved = logicalWidth.evaluatePercentageHeight(availableHeight: containingSize, zoom: zoom)
            keywordLogicalWidth = adjustContentBoxLogicalWidthForBoxSizing(logicalWidth, resolved, .init(containingInlineSize))
        } else if logicalWidth.isCalcSize() && !logicalWidth.calcSize().behavesAsKeyword() {
            let resolved = WebCore.RenderBox.evaluateCalcSize(logicalWidth.calcSize(), containingSize, zoom)
            keywordLogicalWidth = adjustContentBoxLogicalWidthForBoxSizing(resolved)
        } else if logicalWidth.isFitContentFunction() {
            let measured = computeFitContentFunctionLogicalWidthInScope(
                logicalWidth.fitContentArgument(),
                containingSize,
                bordersPlusPadding
            )
            keywordLogicalWidth = maxLayoutUnit(WebCore.LayoutUnit(), measured - bordersPlusPadding)
        } else if logicalWidth.isStretch() || logicalWidth.isFillAvailable() {
            keywordLogicalWidth = inlineConstraints.availableContentSpace
        } else if logicalWidth.isFitContent() || logicalWidth.isMinContent() || logicalWidth.isMaxContent() {
            let availableSpace = containingSize - inlineConstraints.insetBeforeValue - inlineConstraints.insetAfterValue
            let measured = computeIntrinsicSizingKeywordWidthInScope(logicalWidth, availableSpace, bordersPlusPadding)
            keywordLogicalWidth = maxLayoutUnit(WebCore.LayoutUnit(), measured - bordersPlusPadding)
        } else if logicalWidth.isIntrinsic() {
            if shouldComputeLogicalWidthFromAspectRatio() {
                keywordLogicalWidth = containingSize
            } else {
                keywordLogicalWidth = computeOutOfFlowPositionedWidthFallbackImpl(inlineConstraints)
            }
        } else if logicalWidth.isAuto() {
            if shouldComputeLogicalWidthFromAspectRatio() {
                let widths = computeIntrinsicLogicalWidthsInScope()
                keywordLogicalWidth = widths.first
            } else {
                keywordLogicalWidth = WebCore.LayoutUnit()
            }
        } else {
            keywordLogicalWidth = containingSize
        }

        if logicalWidth.isCalcSize() {
            let calcSizeWidth = logicalWidth.calcSize()
            if calcSizeWidth.behavesAsKeyword() {
                return resolveCalcSizeLogicalWidth(calcSizeWidth, keywordLogicalWidth, containingSize)
            }
        }
        return keywordLogicalWidth
    }

    fileprivate func computeOutOfFlowPositionedLogicalWidthUsingMaximumImpl(
        _ logicalWidth: WebCore.Style.MaximumSize,
        _ inlineConstraints: WebCore.RenderBox.PositionedConstraintsSnapshot
    ) -> WebCore.LayoutUnit {
        let bordersPlusPadding = inlineConstraints.bordersPlusPadding
        let containingSize = inlineConstraints.containingSize
        let containingInlineSize = inlineConstraints.containingInlineSize
        let zoom = styleUsedZoomForLength()

        let keywordLogicalWidth: WebCore.LayoutUnit
        if let fixedWidth = logicalWidth.tryFixed().value {
            let resolved = WebCore.RenderBox.resolveNonnegativeLengthZoom(fixedWidth, zoom)
            keywordLogicalWidth = adjustContentBoxLogicalWidthForBoxSizing(logicalWidth, resolved, .init(containingInlineSize))
        } else if let pctWidth = logicalWidth.tryPercentage().value {
            let resolved = WebCore.RenderBox.evaluatePercentage(pctWidth, containingSize)
            keywordLogicalWidth = adjustContentBoxLogicalWidthForBoxSizing(logicalWidth, resolved, .init(containingInlineSize))
        } else if logicalWidth.isCalculated() && !logicalWidth.isCalcSize() {
            let resolved = logicalWidth.evaluatePercentageHeight(availableHeight: containingSize, zoom: zoom)
            keywordLogicalWidth = adjustContentBoxLogicalWidthForBoxSizing(logicalWidth, resolved, .init(containingInlineSize))
        } else if logicalWidth.isCalcSize() && !logicalWidth.calcSize().behavesAsKeyword() {
            let resolved = WebCore.RenderBox.evaluateCalcSize(logicalWidth.calcSize(), containingSize, zoom)
            keywordLogicalWidth = adjustContentBoxLogicalWidthForBoxSizing(resolved)
        } else if logicalWidth.isFitContentFunction() {
            let measured = computeFitContentFunctionLogicalWidthInScope(
                logicalWidth.fitContentArgument(),
                containingSize,
                bordersPlusPadding
            )
            keywordLogicalWidth = maxLayoutUnit(WebCore.LayoutUnit(), measured - bordersPlusPadding)
        } else if logicalWidth.isStretch() || logicalWidth.isFillAvailable() {
            keywordLogicalWidth = inlineConstraints.availableContentSpace
        } else if logicalWidth.isFitContent() || logicalWidth.isMinContent() || logicalWidth.isMaxContent() {
            let availableSpace = containingSize - inlineConstraints.insetBeforeValue - inlineConstraints.insetAfterValue
            let measured = computeIntrinsicSizingKeywordWidthInScope(logicalWidth, availableSpace, bordersPlusPadding)
            keywordLogicalWidth = maxLayoutUnit(WebCore.LayoutUnit(), measured - bordersPlusPadding)
        } else if logicalWidth.isIntrinsic() {
            if shouldComputeLogicalWidthFromAspectRatio() {
                keywordLogicalWidth = containingSize
            } else {
                keywordLogicalWidth = computeOutOfFlowPositionedWidthFallbackImpl(inlineConstraints)
            }
        } else {
            keywordLogicalWidth = containingSize
        }

        if logicalWidth.isCalcSize() {
            let calcSizeWidth = logicalWidth.calcSize()
            if calcSizeWidth.behavesAsKeyword() {
                return resolveCalcSizeLogicalWidth(calcSizeWidth, keywordLogicalWidth, containingSize)
            }
        }
        return keywordLogicalWidth
    }

    fileprivate func computeOutOfFlowPositionedLogicalWidthWithConstraintsImpl(
        _ initialValues: WebCore.RenderBox.LogicalExtentComputedValues,
        _ inlineConstraints: WebCore.RenderBox.PositionedConstraintsSnapshot
    ) -> WebCore.RenderBox.LogicalExtentComputedValues {
        var computedValues = initialValues
        let obj = self as WebCore.RenderObject

        // Calculate the used width. See CSS2 § 10.3.7.
        let styleLogicalWidth = stylePreferredSize(true, true)
        var usedWidth = computeOutOfFlowPositionedLogicalWidthUsingPreferredImpl(styleLogicalWidth, inlineConstraints)

        var transferredMinSize = WebCore.LayoutUnit.min()
        var transferredMaxSize = WebCore.LayoutUnit.max()
        if shouldComputeLogicalHeightFromAspectRatio() {
            let transferred = computeMinMaxLogicalWidthFromAspectRatioPair()
            transferredMinSize = transferred.first
            transferredMaxSize = transferred.second
        }

        // Clamp by max-width.
        var usedMaxWidth = WebCore.LayoutUnit.max()
        let logicalMaxWidth = styleMaximumSize(true, true)
        if !logicalMaxWidth.isNone() {
            usedMaxWidth = computeOutOfFlowPositionedLogicalWidthUsingMaximumImpl(logicalMaxWidth, inlineConstraints)
        }
        if transferredMaxSize.rawValue() < usedMaxWidth.rawValue() {
            usedMaxWidth = computeOutOfFlowPositionedLogicalWidthUsingMaximumImpl(
                WebCore.RenderBox.fixedMaximumSize(transferredMaxSize),
                inlineConstraints
            )
        }
        if usedWidth.rawValue() > usedMaxWidth.rawValue() {
            usedWidth = usedMaxWidth
        }

        // Clamp by min-width.
        var usedMinWidth = WebCore.LayoutUnit.min()
        let logicalMinWidth = styleMinimumSize(true, true)
        if !logicalMinWidth.isKnownZero() {
            usedMinWidth = computeOutOfFlowPositionedLogicalWidthUsingMinimumImpl(logicalMinWidth, inlineConstraints)
        }
        if transferredMinSize.rawValue() > usedMinWidth.rawValue() {
            usedMinWidth = computeOutOfFlowPositionedLogicalWidthUsingMinimumImpl(
                WebCore.RenderBox.fixedMinimumSize(transferredMinSize.toFloat()),
                inlineConstraints
            )
        }

        if obj.isRenderTable() {
            // The used width of a table is the greater of the resolved table width, and the used min-width of the table.
            usedMinWidth = maxLayoutUnit(
                usedMinWidth,
                callMinContentLogicalWidthContribution() - inlineConstraints.bordersPlusPadding
            )
        }

        if usedWidth.rawValue() < usedMinWidth.rawValue() {
            usedWidth = usedMinWidth
        }

        let hasWidthBorderBoxAspectRatio =
            hasStyleAspectRatio()
            && self[.Style].boxSizingForAspectRatio() == .BorderBox
            && styleLogicalWidth.isAuto()

        // Set the final width value.
        computedValues.extent =
            hasWidthBorderBoxAspectRatio ? usedWidth : usedWidth + inlineConstraints.bordersPlusPadding

        // Calculate the position.
        computedValues = resolvePositionForCurrentConstraints(.Inline, computedValues)

        // Adjust logicalLeft if we need to for the flipped version of our writing mode in fragments.
        // FIXME: Add support for other types of objects as containerBlock, not only RenderBlock.
        if (enclosingFragmentedFlow() != nil) && (self as WebCore.RenderElement).isWritingModeRoot() && inlineConstraints.isOrthogonal {
            if let container = inlineConstraints.container?.asRenderBlock() {
                let cbPageOffset = container.offsetFromLogicalTopOfFirstPage()
                if let fragmentLogicalLeft = WebCore.RenderBox.fragmentLogicalLeftForBlock(container, cbPageOffset).value {
                    computedValues.position = computedValues.position + fragmentLogicalLeft
                }
            }
        }

        return computedValues
    }

    fileprivate func computeOutOfFlowPositionedLogicalWidthImpl(
        _ initialValues: WebCore.RenderBox.LogicalExtentComputedValues
    ) -> WebCore.RenderBox.LogicalExtentComputedValues {
        assert((self as WebCore.RenderObject).isOutOfFlowPositioned())
        if let replaced = WebCore.RenderBox.asRenderReplaced(self) {
            return computeReplacedOutOfFlowPositionedValues(replaced, .Inline, initialValues)
        }
        // QUESTIONS
        // FIXME 1: Should we still deal with these the cases of 'left' or 'right' having
        // the type 'static' in determining whether to calculate the static distance?
        // NOTE: 'static' is not a legal value for 'left' or 'right' as of CSS 2.1.
        // FIXME 2: Can perhaps optimize out cases when max-width/min-width are greater
        // than or less than the computed width(). Be careful of box-sizing and
        // percentage issues.
        // The following is based off of the W3C Working Draft from April 11, 2006 of
        // CSS 2.1: Section 10.3.7 "Absolutely positioned, non-replaced elements"
        // <http://www.w3.org/TR/CSS21/visudet.html#abs-non-replaced-width>
        // (block-style-comments in this function and in computeOutOfFlowPositionedLogicalWidthUsing()
        // correspond to text from the spec)
        return runWithPositionedLayoutConstraints(.Inline, initialValues)
    }

    /// C++ `RenderBox::computeOutOfFlowPositionedLogicalWidthWithConstraintsSwift` implementation.
    @cxx
    @implementation
    public func computeOutOfFlowPositionedLogicalWidthWithConstraintsSwift(
        _ initialValues: WebCore.RenderBox.LogicalExtentComputedValues,
        _ inlineConstraints: WebCore.RenderBox.PositionedConstraintsSnapshot
    ) -> WebCore.RenderBox.LogicalExtentComputedValues {
        computeOutOfFlowPositionedLogicalWidthWithConstraintsImpl(initialValues, inlineConstraints)
    }

    fileprivate func computeOutOfFlowPositionedLogicalHeightUsingPreferredImpl(
        _ logicalHeight: WebCore.Style.PreferredSize,
        _ computedHeight: WebCore.LayoutUnit,
        _ blockConstraints: WebCore.RenderBox.PositionedConstraintsSnapshot
    ) -> WebCore.LayoutUnit {
        let bordersPlusPadding = blockConstraints.bordersPlusPadding
        let contentLogicalHeight = computedHeight - bordersPlusPadding

        // Table height is determined by content when height is auto (tables don't stretch to fill insets).
        if (self as WebCore.RenderObject).isRenderTable() && logicalHeight.isAuto() {
            return contentLogicalHeight
        }

        let fromAspectRatio = shouldComputeLogicalHeightFromAspectRatio()
        let logicalHeightIsAuto = logicalHeight.isAuto() && !fromAspectRatio

        if !logicalHeightIsAuto {
            if logicalHeight.isFillAvailable() {
                let keywordHeight =
                    computeSizingKeywordLogicalContentHeightUsing(
                        logicalHeight,
                        .init(contentLogicalHeight),
                        bordersPlusPadding
                    )
                    .value ?? WebCore.LayoutUnit()
                return adjustContentBoxLogicalHeightForBoxSizing(.init(keywordHeight))
            }
            if logicalHeight.isStretch() {
                return blockConstraints.availableContentSpace
            }
            // Intrinsic sizing keywords behave as auto in the block axis, so they resolve through the aspect ratio too.
            if fromAspectRatio {
                let resolvedLogicalHeight = blockSizeFromAspectRatioForOwnStyle(logicalWidth())
                return maxLayoutUnit(WebCore.LayoutUnit(), resolvedLogicalHeight - bordersPlusPadding)
            }
            if logicalHeight.isIntrinsic() {
                let keywordHeight =
                    computeSizingKeywordLogicalContentHeightUsing(
                        logicalHeight,
                        .init(contentLogicalHeight),
                        bordersPlusPadding
                    )
                    .value ?? WebCore.LayoutUnit()
                return adjustContentBoxLogicalHeightForBoxSizing(.init(keywordHeight))
            }
            let evaluated = WebCore.RenderBox.evaluatePreferredSize(
                logicalHeight,
                blockConstraints.containingSize,
                styleUsedZoomForLength()
            )
            return adjustContentBoxLogicalHeightForBoxSizing(
                logicalHeight,
                evaluated,
                .init(blockConstraints.containingInlineSize)
            )
        }

        let shrinkToFit = blockConstraints.insetFitsContent || !blockConstraints.stretchApplies
        if !shrinkToFit {
            return blockConstraints.availableContentSpace
        }

        return contentLogicalHeight
    }

    fileprivate func computeOutOfFlowPositionedLogicalHeightUsingMinimumImpl(
        _ originalLogicalHeight: WebCore.Style.MinimumSize,
        _ computedHeight: WebCore.LayoutUnit,
        _ blockConstraints: WebCore.RenderBox.PositionedConstraintsSnapshot
    ) -> WebCore.LayoutUnit {
        let bordersPlusPadding = blockConstraints.bordersPlusPadding
        let contentLogicalHeight = computedHeight - bordersPlusPadding

        var logicalHeight = originalLogicalHeight
        if logicalHeight.isAuto() {
            if shouldComputeLogicalHeightFromAspectRatio() {
                logicalHeight = WebCore.RenderBox.fixedMinimumSize(computedHeight.toFloat())
            } else {
                logicalHeight = WebCore.RenderBox.fixedMinimumSize(0)
            }
        }

        if logicalHeight.isFillAvailable() || logicalHeight.isIntrinsic() {
            let keywordHeight =
                computeSizingKeywordLogicalContentHeightUsing(
                    logicalHeight,
                    .init(contentLogicalHeight),
                    bordersPlusPadding
                )
                .value ?? WebCore.LayoutUnit()
            return adjustContentBoxLogicalHeightForBoxSizing(.init(keywordHeight))
        }
        if logicalHeight.isStretch() {
            return blockConstraints.availableContentSpace
        }
        let evaluated = WebCore.RenderBox.evaluateMinimumSize(
            logicalHeight,
            blockConstraints.containingSize,
            styleUsedZoomForLength()
        )
        return adjustContentBoxLogicalHeightForBoxSizing(
            logicalHeight,
            evaluated,
            .init(blockConstraints.containingInlineSize)
        )
    }

    fileprivate func computeOutOfFlowPositionedLogicalHeightUsingMaximumImpl(
        _ logicalHeight: WebCore.Style.MaximumSize,
        _ computedHeight: WebCore.LayoutUnit,
        _ blockConstraints: WebCore.RenderBox.PositionedConstraintsSnapshot
    ) -> WebCore.LayoutUnit {
        let bordersPlusPadding = blockConstraints.bordersPlusPadding
        let contentLogicalHeight = computedHeight - bordersPlusPadding

        if logicalHeight.isFillAvailable() || logicalHeight.isIntrinsic() {
            let keywordHeight =
                computeSizingKeywordLogicalContentHeightUsing(
                    logicalHeight,
                    .init(contentLogicalHeight),
                    bordersPlusPadding
                )
                .value ?? WebCore.LayoutUnit()
            return adjustContentBoxLogicalHeightForBoxSizing(.init(keywordHeight))
        }
        if logicalHeight.isStretch() {
            return blockConstraints.availableContentSpace
        }
        let evaluated = WebCore.RenderBox.evaluateMaximumSize(
            logicalHeight,
            blockConstraints.containingSize,
            styleUsedZoomForLength()
        )
        return adjustContentBoxLogicalHeightForBoxSizing(
            logicalHeight,
            evaluated,
            .init(blockConstraints.containingInlineSize)
        )
    }

    fileprivate func computeOutOfFlowPositionedLogicalHeightWithConstraintsImpl(
        _ initialValues: WebCore.RenderBox.LogicalExtentComputedValues,
        _ blockConstraints: WebCore.RenderBox.PositionedConstraintsSnapshot
    ) -> WebCore.RenderBox.LogicalExtentComputedValues {
        var computedValues = initialValues
        let obj = self as WebCore.RenderObject

        // Calculate the used height. See CSS2 § 10.6.4.
        let computedHeight = computedValues.extent
        var usedHeight = computeOutOfFlowPositionedLogicalHeightUsingPreferredImpl(
            stylePreferredSize(true, false),
            computedHeight,
            blockConstraints
        )

        // Clamp by max-height.
        let logicalMaxHeight = styleMaximumSize(true, false)
        if !logicalMaxHeight.isNone() {
            let usedMaxHeight = computeOutOfFlowPositionedLogicalHeightUsingMaximumImpl(
                logicalMaxHeight,
                computedHeight,
                blockConstraints
            )
            if usedHeight.rawValue() > usedMaxHeight.rawValue() {
                usedHeight = usedMaxHeight
            }
        }

        // Clamp by min-height.
        let logicalMinHeight = styleMinimumSize(true, false)
        if logicalMinHeight.isAuto() || !logicalMinHeight.isKnownZero() {
            let usedMinHeight = computeOutOfFlowPositionedLogicalHeightUsingMinimumImpl(
                logicalMinHeight,
                computedHeight,
                blockConstraints
            )
            if usedHeight.rawValue() < usedMinHeight.rawValue() {
                usedHeight = usedMinHeight
            }
        }

        // Set the final height value.
        if obj.isRenderTable() {
            // Table content can expand the table beyond the specified height. The out-of-flow constraint
            // equation can produce a height smaller than content (e.g. height: 100% of a 0px
            // containing block). In-flow tables don't need this because their logicalHeight
            // is the accumulated section height and nothing overrides it.
            usedHeight = maxLayoutUnit(usedHeight, computedValues.extent - blockConstraints.bordersPlusPadding)
        }

        computedValues.extent = usedHeight + blockConstraints.bordersPlusPadding

        // Calculate the position.
        computedValues = resolvePositionForCurrentConstraints(.Block, computedValues)

        // Adjust logicalTop if we need to for perpendicular writing modes in fragments.
        // FIXME: Add support for other types of objects as containerBlock, not only RenderBlock.
        if (enclosingFragmentedFlow() != nil) && blockConstraints.isOrthogonal {
            if let container = blockConstraints.container?.asRenderBlock() {
                let cbPageOffset = container.offsetFromLogicalTopOfFirstPage() - logicalLeft()
                if let fragmentLogicalLeft = WebCore.RenderBox.fragmentLogicalLeftForBlock(container, cbPageOffset).value {
                    computedValues.position = computedValues.position + fragmentLogicalLeft
                }
            }
        }

        return computedValues
    }

    fileprivate func computeOutOfFlowPositionedLogicalHeightImpl(
        _ initialValues: WebCore.RenderBox.LogicalExtentComputedValues
    ) -> WebCore.RenderBox.LogicalExtentComputedValues {
        assert((self as WebCore.RenderObject).isOutOfFlowPositioned())
        if let replaced = WebCore.RenderBox.asRenderReplaced(self) {
            return computeReplacedOutOfFlowPositionedValues(replaced, .Block, initialValues)
        }
        return runWithPositionedLayoutConstraints(.Block, initialValues)
    }

    /// C++ `RenderBox::computeOutOfFlowPositionedLogicalHeightWithConstraintsSwift` implementation.
    @cxx
    @implementation
    public func computeOutOfFlowPositionedLogicalHeightWithConstraintsSwift(
        _ initialValues: WebCore.RenderBox.LogicalExtentComputedValues,
        _ blockConstraints: WebCore.RenderBox.PositionedConstraintsSnapshot
    ) -> WebCore.RenderBox.LogicalExtentComputedValues {
        computeOutOfFlowPositionedLogicalHeightWithConstraintsImpl(initialValues, blockConstraints)
    }

    // MARK: - Hit Testing, Floats, Overflow & Layers

    fileprivate func positionForPointImpl(
        _ point: WebCore.LayoutPoint,
        _ source: WebCore.HitTestSource,
        _ fragment: WebCore.RenderFragmentContainer?
    ) -> WebCore.PositionWithAffinity {
        let obj = self as WebCore.RenderObject
        // no children...return this render object's element, if there is one, and offset 0
        if (self as WebCore.RenderElement).firstChild() == nil {
            return createBoundaryPositionForNonPseudoElement(false, false)
        }

        if obj.isRenderTable() && (nonPseudoElement() != nil) {
            let right = contentBoxRect().width() + horizontalBorderAndPaddingExtent()
            let bottom = contentBoxRect().height() + verticalBorderAndPaddingExtent()

            if point.x().rawValue() < 0
                || point.x().rawValue() > right.rawValue()
                || point.y().rawValue() < 0
                || point.y().rawValue() > bottom.rawValue()
            {
                if point.x().rawValue() <= right.rawValue() / 2 {
                    return createBoundaryPositionForNonPseudoElement(false, true)
                }
                return createBoundaryPositionForNonPseudoElement(true, false)
            }
        }

        // Pass off to the closest child.
        var minDist = WebCore.LayoutUnit.max()
        var closestRenderer: WebCore.RenderBox?
        var child = (self as WebCore.RenderElement).firstChild()
        while let current = child {
            if let renderer = current.asRenderBox() {
                if shouldSkipChildInFlowFragment(renderer, fragment) {
                    child = current.nextSibling()
                    continue
                }

                let rendererObj = renderer as WebCore.RenderObject
                let hasNoContent =
                    (renderer as WebCore.RenderElement).firstChild() == nil
                    && !rendererObj.isInline()
                    && rendererObj.asRenderBlockFlow() == nil
                let isInvisible =
                    source == .Script
                    ? renderer[.Style].visibility() != .Visible
                    : !(!renderer.isForceHiddenByLineClamp()
                        && !renderer[.Style].isForceHidden()
                        && renderer[.Style].visibility() == .Visible)
                if hasNoContent || isInvisible {
                    child = current.nextSibling()
                    continue
                }

                let top = renderer.borderTop() + renderer.paddingTop() + renderer.y()
                let bottom = top + renderer.contentBoxHeight()
                let left = renderer.borderLeft() + renderer.paddingLeft() + renderer.x()
                let right = left + renderer.contentBoxWidth()

                if point.x().rawValue() <= right.rawValue()
                    && point.x().rawValue() >= left.rawValue()
                    && point.y().rawValue() >= top.rawValue()
                    && point.y().rawValue() <= bottom.rawValue()
                {
                    return (renderer as WebCore.RenderObject)
                        .positionForPoint(
                            point - renderer.locationOffset(),
                            source,
                            fragment
                        )
                }

                // Find the distance from (x, y) to the box. Split the space around the box into 8 pieces
                // and use a different compare depending on which piece (x, y) is in.
                let cmp: WebCore.LayoutPoint
                if point.x().rawValue() > right.rawValue() {
                    if point.y().rawValue() < top.rawValue() {
                        cmp = WebCore.LayoutPoint(right, top)
                    } else if point.y().rawValue() > bottom.rawValue() {
                        cmp = WebCore.LayoutPoint(right, bottom)
                    } else {
                        cmp = WebCore.LayoutPoint(right, point.y())
                    }
                } else if point.x().rawValue() < left.rawValue() {
                    if point.y().rawValue() < top.rawValue() {
                        cmp = WebCore.LayoutPoint(left, top)
                    } else if point.y().rawValue() > bottom.rawValue() {
                        cmp = WebCore.LayoutPoint(left, bottom)
                    } else {
                        cmp = WebCore.LayoutPoint(left, point.y())
                    }
                } else {
                    if point.y().rawValue() < top.rawValue() {
                        cmp = WebCore.LayoutPoint(point.x(), top)
                    } else {
                        cmp = WebCore.LayoutPoint(point.x(), bottom)
                    }
                }

                let difference = cmp - point
                let dist = difference.width() * difference.width() + difference.height() * difference.height()
                if dist.rawValue() < minDist.rawValue() {
                    closestRenderer = renderer
                    minDist = dist
                }
            }
            child = current.nextSibling()
        }

        if let closestRenderer {
            return (closestRenderer as WebCore.RenderObject)
                .positionForPoint(
                    point - closestRenderer.locationOffset(),
                    source,
                    fragment
                )
        }

        return createBoundaryPositionForNonPseudoElement(false, true)
    }

    /// C++ `RenderBox::positionForPointBody` implementation.
    @cxx
    @implementation
    public func positionForPointBody(
        _ point: WebCore.LayoutPoint,
        _ source: WebCore.HitTestSource,
        _ fragment: WebCore.RenderFragmentContainer?
    ) -> WebCore.PositionWithAffinity {
        positionForPointImpl(point, source, fragment)
    }

    fileprivate func shrinkToAvoidFloatsImpl() -> Bool {
        // Floating objects don't shrink. Objects that don't avoid floats don't shrink. Non-inline box type of inline level elements don't shrink.
        let obj = self as WebCore.RenderObject
        if obj.isInline() || obj.isFloating() || !avoidsFloatsImpl() {
            return false
        }

        // Only auto width objects can possibly shrink to avoid floats.
        return stylePreferredSize(false, true).isAuto()
    }

    /// C++ `RenderBox::shrinkToAvoidFloats` implementation.
    @cxx
    @implementation
    public func shrinkToAvoidFloats() -> Bool {
        shrinkToAvoidFloatsImpl()
    }

    fileprivate func avoidsFloatsImpl() -> Bool {
        if WebCore.RenderBox.asRenderReplaced(self) != nil
            || (self as WebCore.RenderObject).isLegend()
            || isFormControlElementForSelf()
        {
            return true
        }

        if (self as WebCore.RenderObject).isRenderMathMLBlock() {
            return true
        }

        if let renderBlock = (self as WebCore.RenderObject).asRenderBlock() {
            return renderBlock.createsNewFormattingContext()
        }

        return false
    }

    /// C++ `RenderBox::avoidsFloats` implementation.
    @cxx
    @implementation
    public func avoidsFloats() -> Bool {
        avoidsFloatsImpl()
    }

    fileprivate func addOverflowFromFloatBoxImpl(_ floatBox: WebCore.FloatingObjectView) {
        guard let floatRenderer = floatBox.renderer() else {
            return
        }
        let blockFlow = (self as WebCore.RenderObject).asRenderBlockFlow()
        let options: WebCore.RenderBox.ComputeOverflowOptionSet =
            (blockFlow?.establishesLineClampContainer() ?? false)
            ? WebCore.RenderBox.doesNotContributeToScrollableOverflowOption()
            : WebCore.RenderBox.ComputeOverflowOptionSet()
        addOverflowWithRendererOffset(floatRenderer, floatBox.locationOffsetOfBorderBox(), options)
    }

    /// C++ `RenderBox::addOverflowFromFloatBoxSwift` implementation.
    @cxx
    @implementation
    public func addOverflowFromFloatBoxSwift(_ floatBox: WebCore.FloatingObjectView) {
        addOverflowFromFloatBoxImpl(floatBox)
    }

    fileprivate func blockStartRelativeToPhysicalLayoutRectImpl(
        _ initialRect: WebCore.LayoutRect
    ) -> WebCore.LayoutRect {
        let obj = self as WebCore.RenderObject
        if !obj.writingMode().isBlockFlipped() {
            return initialRect
        }

        var rect = initialRect
        if obj.isHorizontalWritingMode() {
            rect.setY(borderBoxHeight() - rect.maxY())
        } else {
            rect.setX(borderBoxWidth() - rect.maxX())
        }
        return rect
    }

    /// C++ `RenderBox::blockStartRelativeToPhysicalLayoutRectSwift` implementation.
    @cxx
    @implementation
    public func blockStartRelativeToPhysicalLayoutRectSwift(
        _ rect: WebCore.LayoutRect
    ) -> WebCore.LayoutRect {
        blockStartRelativeToPhysicalLayoutRectImpl(rect)
    }

    fileprivate func blockStartRelativeToPhysicalFloatRectImpl(
        _ initialRect: WebCore.FloatRect
    ) -> WebCore.FloatRect {
        let obj = self as WebCore.RenderObject
        if !obj.writingMode().isBlockFlipped() {
            return initialRect
        }

        var rect = initialRect
        if obj.isHorizontalWritingMode() {
            rect.setY(borderBoxHeight().toFloat() - rect.maxY())
        } else {
            rect.setX(borderBoxWidth().toFloat() - rect.maxX())
        }
        return rect
    }

    /// C++ `RenderBox::blockStartRelativeToPhysicalFloatRectSwift` implementation.
    @cxx
    @implementation
    public func blockStartRelativeToPhysicalFloatRectSwift(
        _ rect: WebCore.FloatRect
    ) -> WebCore.FloatRect {
        blockStartRelativeToPhysicalFloatRectImpl(rect)
    }

    fileprivate func blockStartRelativeToPhysicalRepaintRectsImpl(
        _ initialRects: WebCore.RenderObject.RepaintRects
    ) -> WebCore.RenderObject.RepaintRects {
        let obj = self as WebCore.RenderObject
        if !obj.writingMode().isBlockFlipped() {
            return initialRects
        }

        var rects = initialRects
        rects.blockStartRelativeToPhysical(borderBoxSize(), obj.isHorizontalWritingMode())
        return rects
    }

    /// C++ `RenderBox::blockStartRelativeToPhysicalRepaintRectsSwift` implementation.
    @cxx
    @implementation
    public func blockStartRelativeToPhysicalRepaintRectsSwift(
        _ rects: WebCore.RenderObject.RepaintRects
    ) -> WebCore.RenderObject.RepaintRects {
        blockStartRelativeToPhysicalRepaintRectsImpl(rects)
    }

    fileprivate func offsetFromLogicalTopOfFirstPageImpl() -> WebCore.LayoutUnit {
        let obj = self as WebCore.RenderObject
        if (layoutContextFlags() & 4) != 0 {
            if (layoutContextFlags() & 8) == 0 {
                return WebCore.LayoutUnit()
            }
        } else if enclosingFragmentedFlow() == nil {
            return WebCore.LayoutUnit()
        }

        if let containerObj = obj.container(),
            let inlineBox = containerObj.asRenderBoxModelObject(),
            (containerObj as WebCore.RenderObject).isInlineBox() && obj.isOutOfFlowPositioned()
        {
            // The box is positioned relative to the inline box, which is positioned in its block container.
            let inlineBoxOffset = WebCore.toLayoutSize(inlineBox.blockStartRelativeFirstFragmentBorderBoxRect().location())
            let logicalTopInBlockContainer =
                logicalTop() + (containerObj.isHorizontalWritingMode() ? inlineBoxOffset.height() : inlineBoxOffset.width())
            if let blockContainer = WebCore.RenderBlock.inlineBoxBlockContainer(inlineBox) {
                return blockContainer.offsetFromLogicalTopOfFirstPage() + logicalTopInBlockContainer
            }
            return logicalTopInBlockContainer
        }

        if let cb = obj.containingBlock() {
            return cb.offsetFromLogicalTopOfFirstPage() + logicalTop()
        }
        return logicalTop()
    }

    /// C++ `RenderBox::offsetFromLogicalTopOfFirstPageBody` implementation.
    @cxx
    @implementation
    public func offsetFromLogicalTopOfFirstPage() -> WebCore.LayoutUnit {
        offsetFromLogicalTopOfFirstPageImpl()
    }

    // hasAutoZIndex only returns true if the element is positioned or a flex-item since
    // position:static elements that are not flex-items get their z-index coerced to auto.
    fileprivate func requiresLayerImpl() -> Bool {
        let obj = self as WebCore.RenderObject
        return callRenderBoxModelObjectRequiresLayer()
            || obj.isDocumentElementRenderer()
            || obj.hasTransformRelatedProperty()
            || (self as WebCore.RenderElement).hasHiddenBackface()
            || obj.hasReflection()
            || obj.isRenderViewTransitionCapture()
            || obj.hasNonVisibleOverflow()
            || self[.Style].specifiesColumns()
            || self[.Style].usedContainLayout()
            || isSpatialPortalStyleForSelf()
            || !self[.Style].usedZIndexIsAuto()
    }

    /// C++ `RenderBox::requiresLayerBody` implementation.
    @cxx
    @implementation
    override public func requiresLayer() -> Bool {
        requiresLayerImpl()
    }

    fileprivate func fixedElementLaysOutRelativeToFrameImpl(_ frameView: WebCore.LocalFrameView) -> Bool {
        let obj = self as WebCore.RenderObject
        guard (self as WebCore.RenderElement).isFixedPositioned(), let container = obj.container() else {
            return false
        }
        return container.isRenderView() && frameView.fixedElementsLayoutRelativeToFrame()
    }

    @inline(always)
    internal func hasRelativePhysicalHeightForSwift() -> Bool {
        stylePreferredSize(false, false).isPercentOrCalculated()
            || styleMinimumSize(false, false).isPercentOrCalculated()
            || styleMaximumSize(false, false).isPercentOrCalculated()
    }

    /// C++ `RenderBox::fixedElementLaysOutRelativeToFrameSwift` implementation.
    @cxx
    @implementation
    public func fixedElementLaysOutRelativeToFrameSwift(_ frameView: WebCore.LocalFrameView?) -> Bool {
        guard let frameView else {
            return false
        }
        return fixedElementLaysOutRelativeToFrameImpl(frameView)
    }
}
