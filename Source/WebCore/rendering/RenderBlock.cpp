/*
 * Copyright (C) 1999 Lars Knoll (knoll@kde.org)
 *           (C) 1999 Antti Koivisto (koivisto@kde.org)
 *           (C) 2007 David Smith (catfish.man@gmail.com)
 * Copyright (C) 2003-2025 Apple Inc. All rights reserved.
 * Copyright (C) Research In Motion Limited 2010. All rights reserved.
 * Copyright (C) 2026 Samuel Weinig <sam@webkit.org>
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

#include "config.h"
#include "RenderBlock.h"

#include "AXObjectCache.h"
#include "BlockHitTester.h"
#include "BlockPainter.h"
#include "BorderShape.h"
#include "BoxDecorationPainter.h"
#include "ContainerNodeInlines.h"
#include "Editor.h"
#include "Element.h"
#include "ElementInlines.h"
#include "EventRegion.h"
#include "FlexFormattingUtils.h"
#include "FloatQuad.h"
#include "FontCascadeInlines.h"
#include "FrameSelection.h"
#include "GraphicsContext.h"
#include "HTMLNames.h"
#include "HTMLTextFormControlElement.h"
#include "HitTestLocation.h"
#include "HitTestResult.h"
#include "ImageBuffer.h"
#include "InlineIteratorInlineBox.h"
#include "LayoutIntegrationLineLayout.h"
#include "LayoutRepainter.h"
#include "LayoutScope.h"
#include "LocalFrame.h"
#include "LocalFrameView.h"
#include "Logging.h"
#include "LogicalSelectionOffsetCachesInlines.h"
#include "MaskPainter.h"
#include "MotionPath.h"
#include "OutlinePainter.h"
#include "Page.h"
#include "PaintInfo.h"
#include "PaintInfoInlines.h"
#include "PositionedLayoutConstraints.h"
#include "RelayoutScopeForScrollbarChange.h"
#include "RenderBlockFlow.h"
#include "RenderBlockFlowInlines.h"
#include "RenderBlockInlines.h"
#include "RenderBoxFragmentInfo.h"
#include "RenderBoxInlines.h"
#include "RenderButton.h"
#include "RenderChildIterator.h"
#include "RenderDeprecatedFlexibleBox.h"
#include "RenderElementInlines.h"
#include "RenderElementStyleInlines.h"
#include "RenderFlexibleBox.h"
#include "RenderFragmentedFlow.h"
#include "RenderGrid.h"
#include "RenderIterator.h"
#include "RenderLayer.h"
#include "RenderLayerScrollableArea.h"
#include "RenderLayoutState.h"
#include "RenderMenuList.h"
#include "RenderObjectInlines.h"
#include "RenderReplaced.h"
#include "RenderTableCell.h"
#include "RenderTextControl.h"
#include "RenderTextFragment.h"
#include "RenderTheme.h"
#include "RenderTreeBuilder.h"
#include "RenderTreePosition.h"
#include "RenderView.h"
#include "ScrollbarUpdateScope.h"
#include "Settings.h"
#include "ShadowRoot.h"
#include "ShapeOutsideInfo.h"
#include "StyleContainmentCheckerInlines.h"
#include "StyleDocumentScope.h"
#include "StylePrimitiveNumericTypes+Evaluation.h"
#include "StylePrimitiveNumericTypes+EvaluationMinimum.h"
#include "TextUtil.h"
#include "TransformState.h"
#include <wtf/HexNumber.h>
#include <wtf/NeverDestroyed.h>
#include <wtf/SetForScope.h>
#include <wtf/StackStats.h>
#include <wtf/TZoneMallocInlines.h>
#include <wtf/text/TextStream.h>

namespace WebCore {

using namespace HTMLNames;
using namespace WTF::Unicode;

WTF_MAKE_TZONE_ALLOCATED_IMPL(RenderBlock);

struct SameSizeAsRenderBlock : public RenderBox {
};

static_assert(sizeof(RenderBlock) == sizeof(SameSizeAsRenderBlock), "RenderBlock should stay small");

using TrackedDescendantsMap = SingleThreadWeakHashMap<const RenderBlock, std::unique_ptr<TrackedRendererListHashSet>>;
using TrackedContainerMap = SingleThreadWeakHashMap<const RenderBox, SingleThreadWeakHashSet<const RenderBlock>>;

static TrackedDescendantsMap* percentHeightDescendantsMap;
static TrackedContainerMap* percentHeightContainerMap;

static void insertIntoTrackedRendererMaps(const RenderBlock& container, RenderBox& descendant)
{
    if (!percentHeightDescendantsMap) {
        percentHeightDescendantsMap = new TrackedDescendantsMap;
        percentHeightContainerMap = new TrackedContainerMap;
    }
    
    auto& descendantSet = percentHeightDescendantsMap->ensure(container, [] {
        return makeUnique<TrackedRendererListHashSet>();
    }).iterator->value;

    bool added = descendantSet->add(descendant).isNewEntry;
    if (!added) {
#if ASSERT_ENABLED
        auto it = percentHeightContainerMap->find(descendant);
        ASSERT(it != percentHeightContainerMap->end());
        ASSERT(it->value.contains(container));
#endif
        return;
    }
    
    auto& containerSet = percentHeightContainerMap->add(descendant, SingleThreadWeakHashSet<const RenderBlock>()).iterator->value;
    ASSERT(!containerSet.contains(container));
    containerSet.add(container);
}

static void removeFromTrackedRendererMaps(RenderBox& descendant)
{
    if (!percentHeightDescendantsMap)
        return;
    
    auto containerSet = percentHeightContainerMap->take(descendant);
    for (auto& container : containerSet) {
        // FIXME: Disabling this assert temporarily until we fix the layout
        // bugs associated with positioned objects not properly cleared from
        // their ancestor chain before being moved. See webkit bug 93766.
        // ASSERT(descendant->isDescendantOf(container));
        auto descendantsMapIterator = percentHeightDescendantsMap->find(container);
        ASSERT(descendantsMapIterator != percentHeightDescendantsMap->end());
        if (descendantsMapIterator == percentHeightDescendantsMap->end())
            continue;
        auto& descendantSet = descendantsMapIterator->value;
        ASSERT(descendantSet->contains(descendant));
        descendantSet->remove(descendant);
        if (descendantSet->computeIsEmpty())
            percentHeightDescendantsMap->remove(descendantsMapIterator);
    }
}

// Allocated only when some of these fields have non-default values

struct RenderBlockRareData {
    WTF_MAKE_TZONE_ALLOCATED_INLINE(RenderBlockRareData);
    WTF_MAKE_NONCOPYABLE(RenderBlockRareData);
public:
    RenderBlockRareData()
    {
    }

    LayoutUnit m_paginationStrut;
    LayoutUnit m_pageLogicalOffset;
    LayoutUnit m_intrinsicBorderForFieldset;
    LayoutUnit m_intrinsicMarginBeforeForFieldset;
    
    std::optional<SingleThreadWeakPtr<RenderFragmentedFlow>> m_enclosingFragmentedFlow;
};

using RenderBlockRareDataMap = SingleThreadWeakHashMap<const RenderBlock, std::unique_ptr<RenderBlockRareData>>;
static RenderBlockRareDataMap* gRareDataMap;

RenderBlock::RenderBlock(Type type, Element& element, UniqueRef<Style::ComputedStyle>&& style, OptionSet<TypeFlag> baseTypeFlags, TypeSpecificFlags typeSpecificFlags)
    : RenderBox(type, element, WTF::move(style), baseTypeFlags | TypeFlag::IsRenderBlock, typeSpecificFlags)
{
    ASSERT(isRenderBlock());
}

RenderBlock::RenderBlock(Type type, Document& document, UniqueRef<Style::ComputedStyle>&& style, OptionSet<TypeFlag> baseTypeFlags, TypeSpecificFlags typeSpecificFlags)
    : RenderBox(type, document, WTF::move(style), baseTypeFlags | TypeFlag::IsRenderBlock, typeSpecificFlags)
{
    ASSERT(isRenderBlock());
}

RenderBlock::~RenderBlock()
{
    // Blocks can be added to gRareDataMap during willBeDestroyed(), so this code can't move there.
    if (renderBlockHasRareData())
        gRareDataMap->remove(*this);

    // Do not add any more code here. Add it to willBeDestroyed() instead.
}

void RenderBlock::styleWillChange(Style::Difference diff, const Style::ComputedStyle& newStyle)
{
    const Style::ComputedStyle* oldStyle = hasInitializedStyle() ? &style() : nullptr;
    setBlockLevelReplacedOrAtomicInline(newStyle.display().isInlineType());
    if (oldStyle) {
        if (isLegend() && oldStyle->floating() == Float::None && newStyle.floating() != Float::None)
            setIsExcludedFromNormalLayout(false);
    }
    RenderBox::styleWillChange(diff, newStyle);
}

bool RenderBlock::scrollbarWidthDidChange(const Style::ComputedStyle& oldStyle, const Style::ComputedStyle& newStyle, ScrollbarOrientation orientation)
{
    return (orientation == ScrollbarOrientation::Vertical ? includeVerticalScrollbarSize() : includeHorizontalScrollbarSize()) && oldStyle.scrollbarWidth() != newStyle.scrollbarWidth();
}

bool RenderBlock::contentBoxLogicalWidthChanged(const Style::ComputedStyle& oldStyle, const Style::ComputedStyle& newStyle)
{
    if (newStyle.writingMode().isHorizontal()) {
        return Style::effectiveBorderWidths(oldStyle).left() != Style::effectiveBorderWidths(newStyle).left()
            || Style::effectiveBorderWidths(oldStyle).right() != Style::effectiveBorderWidths(newStyle).right()
            || oldStyle.paddingLeft() != newStyle.paddingLeft()
            || oldStyle.paddingRight() != newStyle.paddingRight()
            || scrollbarWidthDidChange(oldStyle, newStyle, ScrollbarOrientation::Vertical);
    }

    return Style::effectiveBorderWidths(oldStyle).top() != Style::effectiveBorderWidths(newStyle).top()
        || Style::effectiveBorderWidths(oldStyle).bottom() != Style::effectiveBorderWidths(newStyle).bottom()
        || oldStyle.paddingTop() != newStyle.paddingTop()
        || oldStyle.paddingBottom() != newStyle.paddingBottom()
        || scrollbarWidthDidChange(oldStyle, newStyle, ScrollbarOrientation::Horizontal);
}

bool RenderBlock::paddingBoxLogicalHeightChanged(const Style::ComputedStyle& oldStyle, const Style::ComputedStyle& newStyle)
{
    auto scrollbarHeightDidChange = [&] (auto orientation) {
        return (orientation == ScrollbarOrientation::Vertical ? includeVerticalScrollbarSize() : includeHorizontalScrollbarSize()) && oldStyle.scrollbarWidth() != newStyle.scrollbarWidth();
    };
    if (newStyle.writingMode().isHorizontal())
        return Style::effectiveBorderWidths(oldStyle).top() != Style::effectiveBorderWidths(newStyle).top() || Style::effectiveBorderWidths(oldStyle).bottom() != Style::effectiveBorderWidths(newStyle).bottom() || scrollbarHeightDidChange(ScrollbarOrientation::Horizontal);
    return Style::effectiveBorderWidths(oldStyle).left() != Style::effectiveBorderWidths(newStyle).left() || Style::effectiveBorderWidths(oldStyle).right() != Style::effectiveBorderWidths(newStyle).right() || scrollbarHeightDidChange(ScrollbarOrientation::Vertical);
}

void RenderBlock::styleDidChange(Style::Difference diff, const Style::ComputedStyle* oldStyle)
{
    RenderBox::styleDidChange(diff, oldStyle);

    if (oldStyle)
        adjustFragmentedFlowStateOnContainingBlockChangeIfNeeded(*oldStyle, style());

    propagateStyleToAnonymousChildren(StylePropagationType::BlockAndRubyChildren);

    // It's possible for our border/padding to change, but for the overall logical width of the block to
    // end up being the same. We keep track of this change so in layoutBlock, we can know to set relayoutChildren=true.
    if (oldStyle && diff == Style::DifferenceResult::Layout && needsLayout()) {
        // Out-of-flow boxes anchored to the padding box.
        if (contentBoxLogicalWidthChanged(*oldStyle, style()) || (outOfFlowBoxes() && paddingBoxLogicalHeightChanged(*oldStyle, style())))
            setShouldForceRelayoutChildren(true);
    }
}

void RenderBlock::beginUpdateScrollInfoAfterLayoutTransaction()
{
    ++view().frameView().layoutContext().updateScrollInfoAfterLayoutTransaction().nestedCount;
}

void RenderBlock::endAndCommitUpdateScrollInfoAfterLayoutTransaction()
{
    auto* transaction = view().frameView().layoutContext().updateScrollInfoAfterLayoutTransactionIfExists();
    RELEASE_ASSERT(transaction && transaction->nestedCount);
    if (--transaction->nestedCount)
        return;

    // Calling RenderLayer::updateScrollInfoAfterLayout() may cause its associated block to layout again and
    // updates its scroll info (i.e. call RenderBlock::updateScrollInfoAfterLayout()). We decrement the nestedCount first
    // so that all subsequent calls to RenderBlock::updateScrollInfoAfterLayout() are dispatched immediately.
    // That is, to ensure that such subsequent calls aren't added to |transaction| while we are processing it.
    auto blocksToUpdate = copyToVector(transaction->blocks);
    transaction->blocks.clear();

    for (auto block : blocksToUpdate) {
        if (block->hasControlClip() && block->hasRenderOverflow())
            block->clearLayoutOverflow();
        if (block->hasNonVisibleOverflow())
            RelayoutScopeForScrollbarChange relayoutScope { *block, InOverflowRelayout::No };

        // The scrollbar relayout above may have re-dirtied out-of-flow descendants of ancestor containing blocks
        // (e.g. via prepareOutOfFlowBoxForPositionedLayout). Process them now since those containing blocks have
        // already completed their own layoutOutOfFlowBoxes pass.
        for (CheckedPtr ancestor = block->parent(); ancestor && ancestor != this; ancestor = ancestor->parent()) {
            CheckedPtr renderBlock = dynamicDowncast<RenderBlock>(*ancestor);
            if (!renderBlock || !renderBlock->outOfFlowChildNeedsLayout())
                continue;
            renderBlock->layoutOutOfFlowBoxes(RelayoutChildren::No);
        }
    }
}

NODELETE static inline bool isDelayingUpdateScrollInfoAfterLayout(const RenderBlock& renderer)
{
    auto* transaction = renderer.view().frameView().layoutContext().updateScrollInfoAfterLayoutTransactionIfExists();
    // FIXME: https://bugs.webkit.org/show_bug.cgi?id=97937
    // Workaround for now. We cannot delay the scroll info for overflow
    // for items with opposite writing directions, as the contents needs
    // to overflow in that direction
    return transaction && transaction->nestedCount && !renderer.writingMode().isBlockFlipped();
};

std::optional<ScrollbarUpdateScope> RenderBlock::updateScrollInfoAfterLayout()
{
    auto hasNonVisibleOverflow = this->hasNonVisibleOverflow();

    if (isDelayingUpdateScrollInfoAfterLayout(*this)) {
        auto shouldUpdate = hasNonVisibleOverflow || hasControlClip();
        if (shouldUpdate) {
            view().frameView().layoutContext().updateScrollInfoAfterLayoutTransactionIfExists()->blocks.add(*this);
            return { };
        }
    }

    if (hasNonVisibleOverflow && layer())
        return layer()->updateScrollInfoAfterLayout();

    return { };
}

void RenderBlock::relayoutRenderBlockForScrollbarChange(RenderBlock& block)
{
    if (block.sizesLogicalWidthToFitContent())
        block.invalidateContentLogicalWidths();
    block.setNeedsLayout(MarkingBehavior::OnlyThis);
    auto scope = LayoutScope { block, InOverflowRelayout::Yes };
    block.layoutBlock(RelayoutChildren::Yes);
}

// Query containers that a style-interleaved layout sized without laying out their content.
struct QueryContainerSkippedByInterleavedLayout {
    LayoutSize borderBoxSizeBeforeInterleavedLayout;
    std::optional<RenderObject::NeedsLayoutState> needsLayoutStateToRestore;
};

static SingleThreadWeakHashMap<RenderBlock, QueryContainerSkippedByInterleavedLayout>& queryContainersSkippedByInterleavedLayout()
{
    static NeverDestroyed<SingleThreadWeakHashMap<RenderBlock, QueryContainerSkippedByInterleavedLayout>> containers;
    return containers;
}

void RenderBlock::restoreLayoutBitsAfterInterleavedLayout()
{
    for (auto [container, state] : queryContainersSkippedByInterleavedLayout()) {
        auto needsLayoutState = std::exchange(state.needsLayoutStateToRestore, std::nullopt);
        if (!needsLayoutState)
            continue;
        container.restoreNeedsLayoutState(*needsLayoutState);
        // The ancestors were laid out during the interleaved layout.
        container.scheduleLayout(container.markContainingBlocksForLayout());
    }
}

void RenderBlock::layout()
{
    StackStats::LayoutCheckPoint layoutCheckPoint;

    auto& layoutContext = this->layoutContext();

    // A style-interleaved layout runs before the descendants of query containers have their style resolved.
    // It only needs the size of these containers, so don't lay out content that is about to be restyled.
    // The block size of a grid with size containment depends on its tracks, so it is laid out normally.
    if (document().styleScope().isQueryContainerWithUnresolvedDescendants(element()) && !(isRenderGrid() && shouldApplySizeContainment())) {
        auto& state = queryContainersSkippedByInterleavedLayout().ensure(*this, [&] {
            return QueryContainerSkippedByInterleavedLayout { borderBoxSize(), { } };
        }).iterator->value;
        state.needsLayoutStateToRestore = needsLayoutState();

        // Keep the block size from the last layout, unless size containment determines it.
        // The descendants keep their layout bits, so the layout after style resolution lays out the content.
        updateLogicalWidth();
        updateLogicalHeight();
        clearNeedsLayout();
        return;
    }

    // The size computed by the interleaved layout was only for evaluating container queries.
    // Start from the earlier size, so the layout handles a size change as usual.
    if (auto& containers = queryContainersSkippedByInterleavedLayout(); !containers.computeIsEmpty() && containers.contains(*this))
        setBorderBoxSize(containers.take(*this).borderBoxSizeBeforeInterleavedLayout);

    // Table cells call layoutBlock directly, so don't add any logic here. Put code into layoutBlock().
    {
        auto scope = LayoutScope { *this };
        if (auto sizesAffectedForSubtreeRoot = sizesAffectedByScrollbarsForSubtreeRootSwift()) {
            SubtreeScrollbarChangesStateScope subtreeScrollbarChangesStateScope(layoutContext, *this, sizesAffectedForSubtreeRoot);
            SubtreeScrollbarChangesHandler descendantScrollbarChangesHandler(*this);
            layoutBlock(RelayoutChildren::No);
        } else if (canContainDescendantScrollbarChangesSwift()) {
            SubtreeScrollbarChangesHandler descendantScrollbarChangesHandler(*this);
            layoutBlock(RelayoutChildren::No);
        } else
            layoutBlock(RelayoutChildren::No);
    }

    // It's safe to check for control clip here, since controls can never be table cells.
    // If we have a lightweight clip, there can never be any overflow from children.
    if (hasControlClip() && m_overflow && !isDelayingUpdateScrollInfoAfterLayout(*this))
        clearLayoutOverflow();

    invalidateBackgroundObscurationStatus();
}

RenderBlockRareData* RenderBlock::blockRareData() const
{
    if (!renderBlockHasRareData())
        return nullptr;
    ASSERT(gRareDataMap);
    return gRareDataMap->get(*this);
}

RenderBlockRareData& RenderBlock::ensureBlockRareData()
{
    if (!gRareDataMap)
        gRareDataMap = new RenderBlockRareDataMap;

    return *gRareDataMap->ensure(*this, [this] {
        setRenderBlockHasRareData(true);
        return makeUnique<RenderBlockRareData>();
    }).iterator->value;
}

void RenderBlock::preparePaginationBeforeBlockLayout(RelayoutChildren& relayoutChildren)
{
    // Fragments changing widths can force us to relayout our children.
    if (CheckedPtr fragmentedFlow = enclosingFragmentedFlow())
        fragmentedFlow->logicalWidthChangedInFragmentsForBlock(*this, relayoutChildren);
}

void RenderBlock::layoutBlock(RelayoutChildren, LayoutUnit)
{
    ASSERT_NOT_REACHED();
}

// Overflow is always relative to the border-box of the element in question.
// Therefore, if the element has a vertical scrollbar placed on the left, an overflow rect at x=2px would conceptually intersect the scrollbar.
bool RenderBlock::simplifiedLayout()
{
    if (!canPerformSimplifiedLayout())
        return false;

    // Out-of-flow movements issue their own repaints.
    auto checkForRepaint = !needsSimplifiedNormalFlowLayout() ? std::optional { LayoutRepainter::CheckForRepaint::No } : std::nullopt;
    auto repainter = LayoutRepainter { *this, checkForRepaint };
    LayoutStateMaintainer statePusher(*this, locationOffset(), isTransformed() || hasReflection() || writingMode().isBlockFlipped());
    if (!simplifiedLayoutBodySwift())
        return false;
    {
        RelayoutScopeForScrollbarChange relayoutScope { *this, InOverflowRelayout::No };
    }
    clearNeedsLayout();
    repainter.repaintAfterLayout();
    return true;
}

bool RenderBlock::establishesIndependentFormattingContextIgnoringDisplayType(const Style::ComputedStyle& style) const
{
    RefPtr element = this->element();
    if (!element) {
        ASSERT(isAnonymous());
        return false;
    }

    auto isBlockBoxWithPotentiallyScrollableOverflow = [&] {
        return style.display().isBlockType()
            && style.display().doesGenerateBlockContainer()
            && hasNonVisibleOverflow()
            && (isScrollableOverflow(style.overflowX()) || isScrollableOverflow(style.overflowY()));
    };

    return style.floating() != Float::None
        || style.hasOutOfFlowPosition()
        || isBlockBoxWithPotentiallyScrollableOverflow()
        || style.usedContain().contains(Style::ContainValue::Layout)
        || style.containerType().hasSizeContainment()
        || Style::ContainmentChecker { style, *element }.shouldApplyPaintContainment()
        || (style.display().isBlockType() && !style.blockStepSize().isNone())
        || (style.display().doesGenerateBlockContainer() && (style.overflowContinue() == OverflowContinue::Discard || style.overflowContinue() == OverflowContinue::Collapse));
}

void RenderBlock::paint(PaintInfo& paintInfo, const LayoutPoint& paintOffset)
{
    Paint::BlockPainter::paint(*this, paintInfo, paintOffset);
}

void RenderBlock::paintObject(PaintInfo& paintInfo, const LayoutPoint& paintOffset)
{
    Paint::BlockPainter::paintObject(*this, paintInfo, paintOffset);
}

void RenderBlock::paintSelection(PaintInfo& paintInfo, const LayoutPoint& paintOffset)
{
#if ENABLE(TEXT_SELECTION)
    paintSelectionSwift(ConstPaintInfoView { paintInfo }, paintOffset);
#else
    UNUSED_PARAM(paintInfo);
    UNUSED_PARAM(paintOffset);
#endif
}

static void clipOutOutOfFlowBoxes(const PaintInfo& paintInfo, const RenderBlock& containingBlock, const LayoutPoint& containingBlockPhysicalPosition)
{
    auto* outOfFlowBoxes = containingBlock.outOfFlowBoxes();
    if (!outOfFlowBoxes)
        return;

    for (auto& outOfFlowBox : *outOfFlowBoxes) {
        LayoutRect borderBox { outOfFlowBox.location(), outOfFlowBox.borderBoxSize() };
        containingBlock.blockStartRelativeToPhysical(borderBox);
        borderBox.moveBy(containingBlockPhysicalPosition);
        paintInfo.context().clipOut(snapRectToDevicePixels(borderBox, containingBlock.document().deviceScaleFactor()));
    }
}

LayoutUnit blockDirectionOffset(RenderBlock& rootBlock, const LayoutSize& offsetFromRootBlock)
{
    return rootBlock.isHorizontalWritingMode() ? offsetFromRootBlock.height() : offsetFromRootBlock.width();
}

LayoutUnit inlineDirectionOffset(RenderBlock& rootBlock, const LayoutSize& offsetFromRootBlock)
{
    return rootBlock.isHorizontalWritingMode() ? offsetFromRootBlock.width() : offsetFromRootBlock.height();
}

GapRects RenderBlock::selectionGaps(RenderBlock& rootBlock, const LayoutPoint& rootBlockPhysicalPosition, const LayoutSize& offsetFromRootBlock,
    LayoutUnit& lastLogicalTop, LayoutUnit& lastLogicalLeft, LayoutUnit& lastLogicalRight, const LogicalSelectionOffsetCaches& cache, const PaintInfo* paintInfo)
{
    // IMPORTANT: Callers of this method that intend for painting to happen need to do a save/restore.
    // Clip out floating and positioned objects when painting selection gaps.
    if (paintInfo) {
        // Note that we don't clip out overflow for positioned objects.  We just stick to the border box.
        LayoutRect physicalBlockRect(offsetFromRootBlock.width(), offsetFromRootBlock.height(), borderBoxWidth(), borderBoxHeight());
        rootBlock.blockStartRelativeToPhysical(physicalBlockRect);
        physicalBlockRect.moveBy(rootBlockPhysicalPosition);
        clipOutOutOfFlowBoxes(*paintInfo, *this, physicalBlockRect.location());
        if (isBody() || isDocumentElementRenderer()) { // The <body> must make sure to examine its containingBlock's positioned objects.
            // Their boxes are mapped to the border box of this block, which paints at physicalBlockRect unless this block is scrolled.
            auto borderBoxPosition = physicalBlockRect.location() + toLayoutSize(scrollPosition());
            for (CheckedPtr ancestor = containingBlock(); ancestor && !is<RenderView>(*ancestor); ancestor = ancestor->containingBlock()) {
                auto* outOfFlowBoxes = ancestor->outOfFlowBoxes();
                if (!outOfFlowBoxes)
                    continue;
                for (CheckedRef outOfFlowBox : *outOfFlowBoxes) {
                    auto borderBox = LayoutRect { absoluteToLocalQuad(outOfFlowBox->localToAbsoluteQuad(FloatRect { outOfFlowBox->borderBoxRect() })).boundingBox() };
                    borderBox.moveBy(borderBoxPosition);
                    paintInfo->context().clipOut(snapRectToDevicePixels(borderBox, document().deviceScaleFactor()));
                }
            }
        }
        clipOutFloatingBoxes(rootBlock, paintInfo, rootBlockPhysicalPosition, offsetFromRootBlock);
    }

    // FIXME: overflow: auto/scroll fragments need more math here, since painting in the border box is different from painting in the padding box (one is scrolled, the other is fixed).
    if (!is<RenderBlockFlow>(*this)) {
        // FIXME: Make multi-column selection gap filling work someday.
        return { };
    }

    if (isFlexItem() || isGridItem() || isDeprecatedFlexItem()) {
        // FIXME: Adding a selection gap to these blocks would produce correct (visual) result only if we could also paint selection gaps between them,
        // as we do for blocks in a BFC. Returning an empty gap rect here means we only paint the selection over the content,
        // as opposed to expand it all the way to the end of the container.
        return { };
    }

    if (isTransformed() || style().columnSpan() == ColumnSpan::All || isRenderFragmentedFlow()) {
        // FIXME: We should learn how to gap fill multiple columns and transforms eventually.
        lastLogicalTop = blockDirectionOffset(rootBlock, offsetFromRootBlock) + logicalHeight();
        lastLogicalLeft = logicalLeftSelectionOffset(rootBlock, logicalHeight(), cache);
        lastLogicalRight = logicalRightSelectionOffset(rootBlock, logicalHeight(), cache);
        return { };
    }

    // Intrinsic padding counts as padding, so a short cell in a tall row stops at its content.
    bool isTableCell = isRenderTableCell();
    if (isTableCell) {
        auto contentLogicalTop = borderAndPaddingBefore();
        lastLogicalTop = blockDirectionOffset(rootBlock, offsetFromRootBlock) + contentLogicalTop;
        lastLogicalLeft = logicalLeftSelectionOffset(rootBlock, contentLogicalTop, cache);
        lastLogicalRight = logicalRightSelectionOffset(rootBlock, contentLogicalTop, cache);
    }

    GapRects result;
    if (childrenInline())
        result = inlineSelectionGaps(rootBlock, rootBlockPhysicalPosition, offsetFromRootBlock, lastLogicalTop, lastLogicalLeft, lastLogicalRight, cache, paintInfo);
    else
        result = blockSelectionGaps(rootBlock, rootBlockPhysicalPosition, offsetFromRootBlock, lastLogicalTop, lastLogicalLeft, lastLogicalRight, cache, paintInfo);

    // Fill the vertical gap all the way to the bottom of our block if the selection extends past our block.
    if (&rootBlock == this && (selectionState() != HighlightState::Both && selectionState() != HighlightState::End)) {
        auto logicalBottom = isTableCell ? logicalHeight() - borderAndPaddingAfter() : logicalHeight();
        result.uniteCenter(blockSelectionGap(rootBlock, rootBlockPhysicalPosition, offsetFromRootBlock,
            lastLogicalTop, lastLogicalLeft, lastLogicalRight, logicalBottom, cache, paintInfo));
    }

    return result;
}

NODELETE GapRects RenderBlock::inlineSelectionGaps(RenderBlock&, const LayoutPoint&, const LayoutSize&, LayoutUnit&, LayoutUnit&, LayoutUnit&, const LogicalSelectionOffsetCaches&, const PaintInfo*)
{
    ASSERT_NOT_REACHED();
    return GapRects();
}

GapRects RenderBlock::blockSelectionGaps(RenderBlock& rootBlock, const LayoutPoint& rootBlockPhysicalPosition, const LayoutSize& offsetFromRootBlock,
    LayoutUnit& lastLogicalTop, LayoutUnit& lastLogicalLeft, LayoutUnit& lastLogicalRight, const LogicalSelectionOffsetCaches& cache, const PaintInfo* paintInfo)
{
    ASSERT(!isSkippedContent());

    if (isSkippedContentRoot(*this))
        return { };

    // Jump right to the first block child that contains some selected objects.
    CheckedPtr<RenderBox> curr;
    for (curr = firstChildBox(); curr && curr->selectionState() == HighlightState::None; curr = curr->nextSiblingBox()) { }
    
    if (!curr)
        return { };

    LogicalSelectionOffsetCaches childCache(*this, cache);

    GapRects result;
    for (bool sawSelectionEnd = false; curr && !sawSelectionEnd; curr = curr->nextSiblingBox()) {
        HighlightState childState = curr->selectionState();
        if (childState == HighlightState::Both || childState == HighlightState::End)
            sawSelectionEnd = true;

        if (curr->isFloatingOrOutOfFlowPositioned())
            continue; // We must be a normal flow object in order to even be considered.

        if (curr->isInFlowPositioned() && curr->hasLayer()) {
            // If the relposition offset is anything other than 0, then treat this just like an absolute positioned element.
            // Just disregard it completely.
            LayoutSize relOffset = curr->layer()->offsetForInFlowPosition();
            if (relOffset.width() || relOffset.height())
                continue;
        }

        // FIXME: Eventually we won't special-case table and other layout roots like this.
        auto propagatesSelectionToChildren = isAnyOf<RenderTable, RenderFlexibleBox, RenderDeprecatedFlexibleBox, RenderGrid>(*curr);
        auto paintsOwnSelection = curr->shouldPaintSelectionGaps() || propagatesSelectionToChildren;
        bool fillBlockGaps = paintsOwnSelection || (curr->canBeSelectionLeaf() && childState != HighlightState::None);
        if (fillBlockGaps) {
            // We need to fill the vertical gap above this object.
            if (childState == HighlightState::End || childState == HighlightState::Inside) {
                // Fill the gap above the object.
                result.uniteCenter(blockSelectionGap(rootBlock, rootBlockPhysicalPosition, offsetFromRootBlock,
                    lastLogicalTop, lastLogicalLeft, lastLogicalRight, curr->logicalTop(), cache, paintInfo));
            }

            // Only fill side gaps for objects that paint their own selection if we know for sure the selection is going to extend all the way *past*
            // our object.  We know this if the selection did not end inside our object.
            if (paintsOwnSelection && (childState == HighlightState::Start || sawSelectionEnd))
                childState = HighlightState::None;

            // Fill side gaps on this object based off its state.
            bool leftGap, rightGap;
            getSelectionGapInfo(childState, leftGap, rightGap);

            if (leftGap)
                result.uniteLeft(logicalLeftSelectionGap(rootBlock, rootBlockPhysicalPosition, offsetFromRootBlock, this, curr->logicalLeft(), curr->logicalTop(), curr->logicalHeight(), cache, paintInfo));
            if (rightGap)
                result.uniteRight(logicalRightSelectionGap(rootBlock, rootBlockPhysicalPosition, offsetFromRootBlock, this, curr->logicalRight(), curr->logicalTop(), curr->logicalHeight(), cache, paintInfo));

            // Update lastLogicalTop to be just underneath the object.  lastLogicalLeft and lastLogicalRight extend as far as
            // they can without bumping into floating or positioned objects.  Ideally they will go right up
            // to the border of the root selection block.
            lastLogicalTop = blockDirectionOffset(rootBlock, offsetFromRootBlock) + curr->logicalBottom();
            lastLogicalLeft = logicalLeftSelectionOffset(rootBlock, curr->logicalBottom(), cache);
            lastLogicalRight = logicalRightSelectionOffset(rootBlock, curr->logicalBottom(), cache);
        } else if (childState != HighlightState::None) {
            if (CheckedPtr renderBlock = dynamicDowncast<RenderBlock>(*curr)) {
                // We must be a block that has some selected object inside it, so recur.
                result.unite(renderBlock->selectionGaps(rootBlock, rootBlockPhysicalPosition, LayoutSize(offsetFromRootBlock.width() + curr->x(), offsetFromRootBlock.height() + curr->y()),
                    lastLogicalTop, lastLogicalLeft, lastLogicalRight, childCache, paintInfo));
            }
        }
    }
    return result;
}

LayoutRect RenderBlock::blockSelectionGap(RenderBlock& rootBlock, const LayoutPoint& rootBlockPhysicalPosition, const LayoutSize& offsetFromRootBlock,
    LayoutUnit lastLogicalTop, LayoutUnit lastLogicalLeft, LayoutUnit lastLogicalRight, LayoutUnit logicalBottom, const LogicalSelectionOffsetCaches& cache, const PaintInfo* paintInfo)
{
    LayoutUnit logicalTop = lastLogicalTop;
    LayoutUnit logicalHeight = blockDirectionOffset(rootBlock, offsetFromRootBlock) + logicalBottom - logicalTop;
    if (logicalHeight <= 0)
        return LayoutRect();

    // Get the selection offsets for the bottom of the gap
    LayoutUnit logicalLeft = std::max(lastLogicalLeft, logicalLeftSelectionOffset(rootBlock, logicalBottom, cache));
    LayoutUnit logicalRight = std::min(lastLogicalRight, logicalRightSelectionOffset(rootBlock, logicalBottom, cache));
    LayoutUnit logicalWidth = logicalRight - logicalLeft;
    if (logicalWidth <= 0)
        return LayoutRect();

    LayoutRect gapRect = rootBlock.logicalRectToPhysicalRect(rootBlockPhysicalPosition, LayoutRect(logicalLeft, logicalTop, logicalWidth, logicalHeight));
    if (paintInfo)
        paintInfo->context().fillRect(snapRectToDevicePixels(gapRect, document().deviceScaleFactor()), selectionBackgroundColor());
    return gapRect;
}

LayoutRect RenderBlock::logicalLeftSelectionGap(RenderBlock& rootBlock, const LayoutPoint& rootBlockPhysicalPosition, const LayoutSize& offsetFromRootBlock, RenderElement* selObj, LayoutUnit logicalLeft, LayoutUnit logicalTop, LayoutUnit logicalHeight, const LogicalSelectionOffsetCaches& cache, const PaintInfo* paintInfo)
{
    LayoutUnit rootBlockLogicalTop = blockDirectionOffset(rootBlock, offsetFromRootBlock) + logicalTop;
    LayoutUnit rootBlockLogicalLeft = std::max(logicalLeftSelectionOffset(rootBlock, logicalTop, cache), logicalLeftSelectionOffset(rootBlock, logicalTop + logicalHeight, cache));
    LayoutUnit rootBlockLogicalRight = std::min(inlineDirectionOffset(rootBlock, offsetFromRootBlock) + logicalLeft,
        std::min(logicalRightSelectionOffset(rootBlock, logicalTop, cache), logicalRightSelectionOffset(rootBlock, logicalTop + logicalHeight, cache)));
    LayoutUnit rootBlockLogicalWidth = rootBlockLogicalRight - rootBlockLogicalLeft;
    if (rootBlockLogicalWidth <= 0)
        return LayoutRect();

    LayoutRect gapRect = rootBlock.logicalRectToPhysicalRect(rootBlockPhysicalPosition, LayoutRect(rootBlockLogicalLeft, rootBlockLogicalTop, rootBlockLogicalWidth, logicalHeight));
    if (paintInfo)
        paintInfo->context().fillRect(snapRectToDevicePixels(gapRect, document().deviceScaleFactor()), selObj->selectionBackgroundColor());
    return gapRect;
}

LayoutRect RenderBlock::logicalRightSelectionGap(RenderBlock& rootBlock, const LayoutPoint& rootBlockPhysicalPosition, const LayoutSize& offsetFromRootBlock, RenderElement* selObj, LayoutUnit logicalRight, LayoutUnit logicalTop, LayoutUnit logicalHeight, const LogicalSelectionOffsetCaches& cache, const PaintInfo* paintInfo)
{
    LayoutUnit rootBlockLogicalTop = blockDirectionOffset(rootBlock, offsetFromRootBlock) + logicalTop;
    LayoutUnit rootBlockLogicalLeft = std::max(inlineDirectionOffset(rootBlock, offsetFromRootBlock) + logicalRight,
        std::max(logicalLeftSelectionOffset(rootBlock, logicalTop, cache), logicalLeftSelectionOffset(rootBlock, logicalTop + logicalHeight, cache)));
    LayoutUnit rootBlockLogicalRight = std::min(logicalRightSelectionOffset(rootBlock, logicalTop, cache), logicalRightSelectionOffset(rootBlock, logicalTop + logicalHeight, cache));
    LayoutUnit rootBlockLogicalWidth = rootBlockLogicalRight - rootBlockLogicalLeft;
    if (rootBlockLogicalWidth <= 0)
        return LayoutRect();

    LayoutRect gapRect = rootBlock.logicalRectToPhysicalRect(rootBlockPhysicalPosition, LayoutRect(rootBlockLogicalLeft, rootBlockLogicalTop, rootBlockLogicalWidth, logicalHeight));
    if (paintInfo)
        paintInfo->context().fillRect(snapRectToDevicePixels(gapRect, document().deviceScaleFactor()), selObj->selectionBackgroundColor());
    return gapRect;
}

void RenderBlock::getSelectionGapInfo(HighlightState state, bool& leftGap, bool& rightGap)
{
    bool ltr = writingMode().isLogicalLeftInlineStart();
    leftGap = (state == RenderObject::HighlightState::Inside) || (state == RenderObject::HighlightState::End && ltr) || (state == RenderObject::HighlightState::Start && !ltr);
    rightGap = (state == RenderObject::HighlightState::Inside) || (state == RenderObject::HighlightState::Start && ltr) || (state == RenderObject::HighlightState::End && !ltr);
}

LayoutUnit RenderBlock::logicalLeftSelectionOffset(RenderBlock& rootBlock, LayoutUnit position, const LogicalSelectionOffsetCaches& cache)
{
    LayoutUnit logicalLeft = logicalLeftOffsetForLine(position);
    if (logicalLeft == logicalLeftOffsetForContent()) {
        if (&rootBlock != this) // The border can potentially be further extended by our containingBlock().
            return cache.containingBlockInfo(*this).logicalLeftSelectionOffset(rootBlock, position + logicalTop());
        return logicalLeft;
    }

    auto* containingBlock = this;
    const LogicalSelectionOffsetCaches* currentCache = &cache;
    while (containingBlock != &rootBlock) {
        logicalLeft += containingBlock->logicalLeft();

        ASSERT(currentCache);
        auto info = currentCache->containingBlockInfo(*containingBlock);
        containingBlock = info.block();
        if (!containingBlock)
            break;
        currentCache = info.cache();
    }
    return logicalLeft;
}

LayoutUnit RenderBlock::logicalRightSelectionOffset(RenderBlock& rootBlock, LayoutUnit position, const LogicalSelectionOffsetCaches& cache)
{
    LayoutUnit logicalRight = logicalRightOffsetForLine(position);
    if (logicalRight == logicalRightOffsetForContent()) {
        if (&rootBlock != this) // The border can potentially be further extended by our containingBlock().
            return cache.containingBlockInfo(*this).logicalRightSelectionOffset(rootBlock, position + logicalTop());
        return logicalRight;
    }

    auto* containingBlock = this;
    const LogicalSelectionOffsetCaches* currentCache = &cache;
    while (containingBlock != &rootBlock) {
        logicalRight += containingBlock->logicalLeft();

        ASSERT(currentCache);
        auto info = currentCache->containingBlockInfo(*containingBlock);
        containingBlock = info.block();
        if (!containingBlock)
            break;
        currentCache = info.cache();
    }
    return logicalRight;
}

void RenderBlock::addPercentHeightDescendant(RenderBox& descendant)
{
    insertIntoTrackedRendererMaps(*this, descendant);
}

void RenderBlock::removePercentHeightDescendant(RenderBox& descendant)
{
    // We query the map directly, rather than looking at style's
    // logicalHeight()/logicalMinHeight()/logicalMaxHeight() since those
    // can change with writing mode/directional changes.
    removeFromTrackedRendererMaps(descendant);
}

TrackedRendererListHashSet* RenderBlock::percentHeightDescendants() const
{
    return percentHeightDescendantsMap ? percentHeightDescendantsMap->get(*this) : nullptr;
}

bool RenderBlock::hasPercentHeightContainerMap()
{
    return percentHeightContainerMap;
}

bool RenderBlock::isPointInOverflowControl(HitTestResult& result, const LayoutPoint& locationInContainer, const LayoutPoint& accumulatedOffset)
{
    if (!scrollsOverflow())
        return false;
    if (CheckedPtr scrollableArea = layer() ? layer()->scrollableArea() : nullptr)
        return scrollableArea->hitTestOverflowControls(HitTestResultView { result }, roundedIntPoint(locationInContainer - toLayoutSize(accumulatedOffset)));
    return false;
}

Node* RenderBlock::nodeForHitTest() const
{
    if (auto type = style().pseudoElementType()) {
        switch (*type) {
        case PseudoElementType::Backdrop:
            // If we're a ::backdrop pseudo-element, we should hit-test to the element that generated it.
            // This matches the behavior that other browsers have.
            for (auto& element : document().topLayerElements()) {
                if (!element->renderer())
                    continue;
                ASSERT(element->renderer()->pseudoElementRenderer(PseudoElementType::Backdrop));
                if (protect(element->renderer())->pseudoElementRenderer(PseudoElementType::Backdrop) == this)
                    return element.ptr();
            }
            ASSERT_NOT_REACHED();
            break;

        case PseudoElementType::ViewTransition:
        case PseudoElementType::ViewTransitionGroup:
        case PseudoElementType::ViewTransitionImagePair:
            // The view transition pseudo-elements should hit-test to their originating element (the document element).
            return document().documentElement();

        case PseudoElementType::Marker:
            // Only an outside marker is a block (an inside one is an inline box). It has no element of its own: hitting it is hitting its list item.
            return RenderBox::nodeForHitTest();

        default:
            break;
        }
    }

    return element();
}

bool RenderBlock::nodeAtPoint(const HitTestRequest& request, HitTestResult& result, const HitTestLocation& locationInContainer, const LayoutPoint& accumulatedOffset, HitTestAction hitTestAction)
{
    return Paint::BlockHitTester::hitTest(*this, request, result, locationInContainer, accumulatedOffset, hitTestAction);
}

PositionWithAffinity positionForPointRespectingEditingBoundaries(RenderBlock& parent, RenderBox& child, const LayoutPoint& pointInParentCoordinates, HitTestSource source)
{
    return RenderBlock::positionForPointRespectingEditingBoundariesSwift(parent, child, pointInParentCoordinates, source);
}

PositionWithAffinity RenderBlock::positionForPointWithInlineChildren(const LayoutPoint&, HitTestSource)
{
    ASSERT_NOT_REACHED();
    return PositionWithAffinity();
}

void RenderBlock::offsetForContents(LayoutPoint& offset) const
{
    offset = blockStartRelativeToPhysical(offset);
    offset += toLayoutSize(scrollPosition());
    offset = physicalToBlockStartRelative(offset);
}

std::pair<RenderObject*, RenderElement*> RenderBlock::firstLetterAndContainer(RenderObject* skipThisAsFirstLetter)
{
    auto result = firstLetterAndContainerSwift(skipThisAsFirstLetter);
    return { result.firstLetter(), result.container() };
}

RenderFragmentedFlow* RenderBlock::cachedEnclosingFragmentedFlow() const
{
    RenderBlockRareData* rareData = blockRareData();

    if (!rareData || !rareData->m_enclosingFragmentedFlow)
        return nullptr;

    return rareData->m_enclosingFragmentedFlow.value().get();
}

bool RenderBlock::cachedEnclosingFragmentedFlowNeedsUpdate() const
{
    RenderBlockRareData* rareData = blockRareData();

    if (!rareData || !rareData->m_enclosingFragmentedFlow)
        return true;

    return false;
}

void RenderBlock::setCachedEnclosingFragmentedFlowNeedsUpdate()
{
    RenderBlockRareData& rareData = ensureBlockRareData();
    rareData.m_enclosingFragmentedFlow = std::nullopt;
}

RenderFragmentedFlow* RenderBlock::updateCachedEnclosingFragmentedFlow(RenderFragmentedFlow* fragmentedFlow) const
{
    if (!fragmentedFlow) {
        if (auto* rareData = const_cast<RenderBlock&>(*this).blockRareData())
            rareData->m_enclosingFragmentedFlow = { };
        return { };
    }

    const_cast<RenderBlock&>(*this).ensureBlockRareData().m_enclosingFragmentedFlow = fragmentedFlow;
    return fragmentedFlow;
}

RenderFragmentedFlow* RenderBlock::locateEnclosingFragmentedFlow() const
{
    RenderBlockRareData* rareData = blockRareData();
    if (!rareData || !rareData->m_enclosingFragmentedFlow)
        return updateCachedEnclosingFragmentedFlow(protect(RenderBox::locateEnclosingFragmentedFlow()));

    ASSERT(rareData->m_enclosingFragmentedFlow.value() == RenderBox::locateEnclosingFragmentedFlow());
    return rareData->m_enclosingFragmentedFlow.value().get();
}

LayoutUnit RenderBlock::paginationStrut() const
{
    RenderBlockRareData* rareData = blockRareData();
    return rareData ? rareData->m_paginationStrut : 0_lu;
}

LayoutUnit RenderBlock::pageLogicalOffset() const
{
    RenderBlockRareData* rareData = blockRareData();
    return rareData ? rareData->m_pageLogicalOffset : 0_lu;
}

void RenderBlock::setPaginationStrut(LayoutUnit strut)
{
    RenderBlockRareData* rareData = blockRareData();
    if (!rareData) {
        if (!strut)
            return;
        rareData = &ensureBlockRareData();
    }
    rareData->m_paginationStrut = strut;
}

void RenderBlock::setPageLogicalOffset(LayoutUnit logicalOffset)
{
    RenderBlockRareData* rareData = blockRareData();
    if (!rareData) {
        if (!logicalOffset)
            return;
        rareData = &ensureBlockRareData();
    }
    rareData->m_pageLogicalOffset = logicalOffset;
}

RenderFragmentContainer* RenderBlock::fragmentAtBlockOffset(LayoutUnit blockOffset) const
{
    if (CheckedPtr fragmentedFlow = enclosingFragmentedFlow(); fragmentedFlow && fragmentedFlow->hasValidFragmentInfo())
        return fragmentedFlow->fragmentAtBlockOffset(this, offsetFromLogicalTopOfFirstPage() + blockOffset, true);

    return nullptr;
}

ASCIILiteral RenderBlock::renderName() const
{
    if (isBody())
        return "RenderBody"_s; // FIXME: Temporary hack until we know that the regression tests pass.
    if (isFieldset())
        return "RenderFieldSet"_s; // FIXME: Remove eventually, but done to keep tests from breaking.
    if (isFloating())
        return "RenderBlock (floating)"_s;
    if (isOutOfFlowPositioned())
        return "RenderBlock (positioned)"_s;
    if (isAnonymousBlock())
        return "RenderBlock (anonymous)"_s;
    // FIXME: Temporary hack while the new generated content system is being implemented.
    if (isPseudoElement())
        return "RenderBlock (generated)"_s;
    if (isAnonymous())
        return "RenderBlock (generated)"_s;
    if (isRelativelyPositioned())
        return "RenderBlock (relative positioned)"_s;
    if (isStickilyPositioned())
        return "RenderBlock (sticky positioned)"_s;
    return "RenderBlock"_s;
}

String RenderBlock::debugDescription() const
{
    if (isViewTransitionPseudo()) {
        StringBuilder builder;

        builder.append(renderName(), " 0x"_s, hex(reinterpret_cast<uintptr_t>(this), Lowercase));

        builder.append(" ::view-transition"_s);
        if (style().pseudoElementType() != PseudoElementType::ViewTransition) {
            builder.append("-"_s, style().pseudoElementType() == PseudoElementType::ViewTransitionGroup ? "group("_s : "image-pair("_s);
            builder.append(style().pseudoElementNameArgument(), ')');
        }
        return builder.toString();
    }

    return RenderObject::debugDescription();
}

static TextRun constructTextRunFromString(String&& string, const Style::ComputedStyle& style, ExpansionBehavior expansion, TextRunFlags flags)
{
    auto textDirection = TextDirection::LTR;
    bool directionalOverride = style.rtlOrdering() == Order::Visual;
    if (flags != DefaultTextRunFlags) {
        if (flags & RespectDirection)
            textDirection = style.writingMode().bidiDirection();
        if (flags & RespectDirectionOverride)
            directionalOverride |= isOverride(style.unicodeBidi());
    }

    // This replacement doesn't affect string indices. We're replacing a single Unicode code unit with another Unicode code unit.
    auto updatedString = RenderBlock::updateSecurityDiscCharacters(style, WTF::move(string));
    return TextRun(WTF::move(updatedString), 0, 0, expansion, textDirection, directionalOverride);
}

TextRun RenderBlock::constructTextRun(StringView stringView, const Style::ComputedStyle& style, ExpansionBehavior expansion, TextRunFlags flags)
{
    // The TextRun does not own the characters, the caller must keep them alive while the TextRun is used.
    return constructTextRunFromString(stringView.toStringWithoutCopying(), style, expansion, flags);
}

TextRun RenderBlock::constructTextRun(const String& string, const Style::ComputedStyle& style, ExpansionBehavior expansion, TextRunFlags flags)
{
    return constructTextRunFromString(String { string.isNull() ? emptyString() : string }, style, expansion, flags);
}

TextRun RenderBlock::constructTextRun(const AtomString& atomString, const Style::ComputedStyle& style, ExpansionBehavior expansion, TextRunFlags flags)
{
    return constructTextRun(atomString.string(), style, expansion, flags);
}

TextRun RenderBlock::constructTextRun(const RenderText& text, const Style::ComputedStyle& style, ExpansionBehavior expansion)
{
    return constructTextRun(text.stringView(), style, expansion);
}

TextRun RenderBlock::constructTextRun(const RenderText& text, unsigned offset, unsigned length, const Style::ComputedStyle& style, ExpansionBehavior expansion)
{
    unsigned stop = offset + length;
    ASSERT(stop <= text.text().length());
    auto run = constructTextRun(text.stringView(offset, stop), style, expansion);
    // Measure with the same direction and override as inline layout, see Layout::TextUtil::width().
    if (auto direction = Layout::TextUtil::overridingDirection(text)) {
        run.setDirection(*direction);
        run.setDirectionalOverride(true);
    }
    return run;
}

TextRun RenderBlock::constructTextRun(std::span<const Latin1Character> characters, const Style::ComputedStyle& style, ExpansionBehavior expansion)
{
    return constructTextRun(StringView { characters }, style, expansion);
}

TextRun RenderBlock::constructTextRun(std::span<const char16_t> characters, const Style::ComputedStyle& style, ExpansionBehavior expansion)
{
    return constructTextRun(StringView { characters }, style, expansion);
}

RenderBox* RenderBlock::findFieldsetLegend(FieldsetFindLegendOption option) const
{
    if (isSkippedContentRoot(*this))
        return { };

    for (auto& legend : childrenOfType<RenderBox>(*this)) {
        if (option == FieldsetIgnoreFloatingOrOutOfFlow && legend.isFloatingOrOutOfFlowPositioned())
            continue;
        if (legend.isLegend())
            return const_cast<RenderBox*>(&legend);
    }
    return { };
}

void RenderBlock::adjustBorderBoxRectForPainting(LayoutRect& paintRect)
{
    paintRect = adjustBorderBoxRectForPaintingBody(paintRect);
}

LayoutUnit RenderBlock::intrinsicBorderForFieldset() const
{
    auto* rareData = blockRareData();
    return rareData ? rareData->m_intrinsicBorderForFieldset : 0_lu;
}

void RenderBlock::setIntrinsicBorderForFieldset(LayoutUnit padding)
{
    auto* rareData = blockRareData();
    if (!rareData) {
        if (!padding)
            return;
        rareData = &ensureBlockRareData();
    }
    rareData->m_intrinsicBorderForFieldset = padding;
}

LayoutUnit RenderBlock::intrinsicMarginBeforeForFieldset() const
{
    auto* rareData = blockRareData();
    return rareData ? rareData->m_intrinsicMarginBeforeForFieldset : 0_lu;
}

void RenderBlock::setIntrinsicMarginBeforeForFieldset(LayoutUnit margin)
{
    auto* rareData = blockRareData();
    if (!rareData) {
        if (!margin)
            return;
        rareData = &ensureBlockRareData();
    }
    rareData->m_intrinsicMarginBeforeForFieldset = margin;
}

String RenderBlock::updateSecurityDiscCharacters(const Style::ComputedStyle& style, String&& string)
{
#if !PLATFORM(COCOA)
    UNUSED_PARAM(style);
    return WTF::move(string);
#else
    if (style.textSecurity() == TextSecurity::None)
        return WTF::move(string);
    // This PUA character in the system font is used to render password field dots on Cocoa platforms.
    constexpr char16_t textSecurityDiscPUACodePoint = 0xF79A;
    Ref font = protect(style.fontCascade())->primaryFont();
    if (!(font->platformData().isSystemFont() && font->glyphForCharacter(textSecurityDiscPUACodePoint)))
        return WTF::move(string);

    // See RenderText::setRenderedText()
#if PLATFORM(IOS_FAMILY)
    constexpr char16_t discCharacterToReplace = blackCircle;
#else
    constexpr char16_t discCharacterToReplace = bullet;
#endif

    return makeStringByReplacingAll(string, discCharacterToReplace, textSecurityDiscPUACodePoint);
#endif
}

void RenderBlock::updateInFlowDescendantTransformsAfterLayout()
{
    auto boxes = view().frameView().layoutContext().takeBoxesNeedingTransformUpdateAfterContainerLayout(*this);
    for (auto& box : boxes) {
        if (box && box->hasLayer() && !box->isOutOfFlowPositioned())
            box->layer()->updateTransform();
    }
}

// FIXME: Remove Swift interop helpers once C++ style bitfields, layoutState, and theme APIs
// are directly importable in Swift.
LayoutRect RenderBlock::logicalRectToPhysicalRect(const LayoutPoint& rootBlockPhysicalPosition, const LayoutRect& logicalRect) const
{
    return logicalRectToPhysicalRectBody(rootBlockPhysicalPosition, logicalRect);
}

PositionWithAffinity RenderBlock::positionForPoint(const LayoutPoint& point, HitTestSource source, const RenderFragmentContainer* initialFragment)
{
    return positionForPointBody(point, source, initialFragment);
}

std::optional<LayoutUnit> RenderBlock::fixedLogicalWidthContribution(const Style::PreferredSize& logicalWidth) const
{
    return fixedLogicalWidthContributionBody(logicalWidth);
}

std::pair<LayoutUnit, LayoutUnit> RenderBlock::logicalWidthContributionsForSize(const Style::PreferredSize& logicalWidth, LayoutUnit minContentLogicalWidth, LayoutUnit maxContentLogicalWidth) const
{
    return logicalWidthContributionsForSizeBody(logicalWidth, minContentLogicalWidth, maxContentLogicalWidth);
}

LayoutRect RenderBlock::paintRectToClipOutFromBorder(const LayoutRect& paintRect)
{
    return paintRectToClipOutFromBorderBody(paintRect);
}

bool RenderBlock::isSubgridInEitherAxis() const
{
    return style().gridTemplateColumns().subgrid || style().gridTemplateRows().subgrid;
}

bool RenderBlock::styleTextIndentIsPercentOrCalculated() const
{
    return style().textIndent().amount.isPercentOrCalculated();
}

bool RenderBlock::establishesIndependentFormattingContextForOwnStyle() const
{
    return establishesIndependentFormattingContextIgnoringDisplayType(style());
}

bool RenderBlock::isComputingIntrinsicLogicalWidthForSelf() const
{
    return view().frameView().layoutContext().isComputingIntrinsicLogicalWidthFor(*this);
}

bool RenderBlock::layoutContextHasSubtreeScrollbarChangesState() const
{
    return view().frameView().layoutContext().subtreeScrollbarChangesState().has_value();
}

bool RenderBlock::isSkippedContentRootForLayout(const RenderBox& box)
{
    return box.layoutContext().isSkippedContentRootForLayout(box);
}

bool RenderBlock::styleHasStaticPosition(const RenderObject& renderer, bool isBlock, bool isHorizontal)
{
    return isBlock ? renderer.style().hasStaticBlockPosition(isHorizontal) : renderer.style().hasStaticInlinePosition(isHorizontal);
}

void RenderBlock::setGridAreaContentSizeIfGrid(RenderBoxModelObject& containingBlock, RenderBox& outOfFlowBox)
{
    if (CheckedPtr grid = dynamicDowncast<RenderGrid>(containingBlock))
        grid->setGridAreaContentSizeForOutOfFlow(outOfFlowBox);
}

RenderBlock* RenderBlock::inlineBoxBlockContainer(const RenderBoxModelObject& containingBlock)
{
    return LayoutIntegration::LineLayout::blockContainer(containingBlock);
}

LayoutUnit RenderBlock::computedInlineStaticDistance(const RenderBox& outOfFlowBox)
{
    return PositionedLayoutConstraints { outOfFlowBox, LogicalBoxAxis::Inline }.computedInlineStaticDistance();
}

bool RenderBlock::isAnchorPositioned(const RenderBox& outOfFlowBox)
{
    return Style::AnchorPositionEvaluator::isAnchorPositioned(outOfFlowBox.style());
}

void RenderBlock::captureAnchorScrollSnapshots(RenderBox& outOfFlowBox)
{
    Style::AnchorPositionEvaluator::captureScrollSnapshots(outOfFlowBox);
}

bool RenderBlock::motionPathNeedsUpdateAfterContainingBlockLayout(const RenderBox& outOfFlowBox)
{
    return MotionPath::needsUpdateAfterContainingBlockLayout(outOfFlowBox.style().offsetPath());
}

bool RenderBlock::isFlexContainerHorizontalFlowForSwift(const RenderFlexibleBox& flexContainer)
{
    return FlexFormattingUtils::isHorizontalFlow(flexContainer);
}

UsedClear RenderBlock::usedClearForBox(const RenderBox& box)
{
    return box.usedStyle().clear();
}

UsedFloat RenderBlock::usedFloatForBox(const RenderBox& box)
{
    return box.usedStyle().floating();
}

bool RenderBlock::styleMarginBeforeHasQuirk(const RenderBox& box)
{
    return box.style().marginBefore().hasQuirk();
}

bool RenderBlock::styleMarginAfterHasQuirk(const RenderBox& box)
{
    return box.style().marginAfter().hasQuirk();
}

LayoutUnit RenderBlock::adjustPreferredHeightForBoxSizing(Style::PreferredSize logicalHeight, LayoutUnit computedLogicalHeight, std::optional<LayoutUnit> containingBlockLogicalWidth) const
{
    return adjustContentBoxLogicalHeightForBoxSizing(logicalHeight, computedLogicalHeight, containingBlockLogicalWidth);
}

std::optional<LayoutUnit> RenderBlock::tryPositiveOrZeroFixedLogicalWidth(Style::PreferredSize size) const
{
    auto fixed = size.tryFixed();
    if (!fixed || !fixed->isPositiveOrZero())
        return std::nullopt;
    return LayoutUnit { fixed->resolveZoom(style().usedZoomForLength()) };
}

RenderBlock::LayoutStateInfo RenderBlock::layoutStateInfo() const
{
    auto* state = view().frameView().layoutContext().layoutState();
    if (!state)
        return { };
    return {
        true,
        state->isPaginated(),
#if ASSERT_ENABLED
        state->renderer() == this,
#else
        false,
#endif
        state->pageLogicalHeightChanged(),
        state->needsBlockDirectionLocationSetBeforeLayout(),
        state->pageLogicalHeight(),
        state->layoutOffset(),
        state->pageOffset(),
        state->lineGridOffset()
    };
}

RenderBlock* RenderBlock::layoutStateLineGridForSwift() const
{
    auto* state = view().frameView().layoutContext().layoutState();
    return state ? state->lineGrid() : nullptr;
}

LayoutUnit RenderBlock::layoutStatePageLogicalOffsetForSelf(LayoutUnit logicalTop)
{
    auto* state = view().frameView().layoutContext().layoutState();
    return state ? state->pageLogicalOffset(this, logicalTop) : 0_lu;
}

void RenderBlock::addLayoutDeltaToContext(LayoutSize delta) const
{
    view().frameView().layoutContext().addLayoutDelta(delta);
}

void RenderBlock::forEachOutOfFlowBoxForOverflow()
{
    auto* boxes = outOfFlowBoxes();
    if (!boxes)
        return;
    for (auto& outOfFlowBox : *boxes)
        addOverflowFromOutOfFlowBoxSwift(outOfFlowBox);
}

bool RenderBlock::forEachOutOfFlowBoxForLayout(RelayoutChildren relayoutChildren, FixedPositionObjectsOnly fixedPositionObjectsOnly)
{
    auto* boxes = outOfFlowBoxes();
    if (!boxes)
        return false;
    for (auto& descendant : *boxes)
        layoutOutOfFlowBoxSwift(descendant, relayoutChildren, fixedPositionObjectsOnly);
    return true;
}

bool RenderBlock::parentIsGridLanes() const
{
    auto* parentGrid = dynamicDowncast<RenderGrid>(parent());
    return parentGrid && parentGrid->isGridLanes();
}

bool RenderBlock::isSelectionStartRootEditableElement() const
{
    if (RefPtr start = document().selection().selection().rootEditableElement())
        return start == element();
    return false;
}

PositionWithAffinity RenderBlock::createBoundaryPositionForChild(const RenderObject& child, bool isAfter) const
{
    auto* elemObj = dynamicDowncast<RenderElement>(child);
    RefPtr elem = elemObj ? elemObj->nonPseudoElement() : nullptr;
    if (!elem)
        return { };
    return createPositionWithAffinity(elem->computeNodeIndex() + (isAfter ? 1 : 0), isAfter ? Affinity::Upstream : Affinity::Downstream);
}

bool RenderBlock::styleLogicalMinHeightIsPositiveForSelfCollapsing() const
{
    return WTF::switchOn(style().logicalMinHeight(),
        [](const Style::MinimumSize::Fixed& v) { return v.isPositive(); },
        [](const Style::MinimumSize::Percentage& v) { return v.isPositive(); },
        [](const Style::PreferredSize::Calc&) { return true; },
        [](const Style::PreferredSize::CalcSize&) { return true; },
        [](const auto&) {
            return false;
        }
    );
}

RenderBlock::SelfCollapsingHeightKind RenderBlock::styleLogicalHeightSelfCollapsingKind() const
{
    return WTF::switchOn(style().logicalHeight(),
        [](const Style::PreferredSize::Fixed& v) { return v.isZero() ? SelfCollapsingHeightKind::ZeroOrAuto : SelfCollapsingHeightKind::Other; },
        [](const CSS::Keyword::Auto&) { return SelfCollapsingHeightKind::ZeroOrAuto; },
        [](const Style::PreferredSize::Percentage& v) { return v.isZero() ? SelfCollapsingHeightKind::ZeroOrAuto : SelfCollapsingHeightKind::NonZeroPercentageOrCalc; },
        [](const Style::PreferredSize::Calc&) { return SelfCollapsingHeightKind::NonZeroPercentageOrCalc; },
        [](const Style::PreferredSize::CalcSize&) { return SelfCollapsingHeightKind::NonZeroPercentageOrCalc; },
        [](const auto&) {
            return SelfCollapsingHeightKind::Other;
        }
    );
}

bool RenderBlock::styleLogicalWidthAffectedByInlineScrollbar() const
{
    const auto& w = style().logicalWidth();
    return !w.isFixed() && (w.isIntrinsic() || w.isMinIntrinsic() || sizesLogicalWidthToFitContent());
}

LayoutUnit RenderBlock::evaluateStyleTextIndent(LayoutUnit referenceWidth) const
{
    return Style::evaluate<LayoutUnit>(style().textIndent().amount, referenceWidth, style().usedZoomForLength());
}

float RenderBlock::primaryFontMaxCharWidth() const
{
    return style().fontCascade().primaryFont().maxCharWidth();
}

std::optional<LayoutUnit> RenderBlock::tryFixedLogicalHeightZoomed() const
{
    if (auto fixed = style().logicalHeight().tryFixed())
        return LayoutUnit { fixed->resolveZoom(style().usedZoomForLength()) };
    return std::nullopt;
}

std::pair<LayoutUnit, LayoutUnit> RenderBlock::fitContentFunctionContentLogicalWidthContributionForSize(Style::PreferredSize size, LayoutUnit minW, LayoutUnit maxW) const
{
    if (size.isFitContentFunction()) {
        if (auto contribution = fitContentFunctionContentLogicalWidthContribution(size.fitContentArgument(), minW, maxW))
            return { *contribution, *contribution };
    }
    return { minW, maxW };
}

LayoutUnit RenderBlock::resolveCalcSizeLogicalWidthForPreferredSize(Style::PreferredSize size, LayoutUnit basis) const
{
    return size.isCalcSize() ? resolveCalcSizeLogicalWidth(size.calcSize(), basis, 0_lu) : basis;
}

std::pair<LayoutUnit, LayoutUnit> RenderBlock::childIntrinsicLogicalWidthsInFlexCrossSizeScope(RenderBox& child) const
{
    auto definiteCrossSizeScope = LayoutIntegration::FlexItemDefiniteCrossSizeScope { child, LayoutIntegration::FlexItemDefiniteCrossSizeScope::InvalidateContentWidths::Yes };
    auto intrinsicWidthComputationScope = LayoutIntegration::FlexItemIntrinsicWidthComputationScope { child };
    return { child.minContentLogicalWidthContribution(), child.maxContentLogicalWidthContribution() };
}

std::pair<LayoutUnit, LayoutUnit> RenderBlock::childUsedIntrinsicMarginStartAndEnd(const RenderBox& child) const
{
    auto used = child.usedStyle();
    return { used.marginStart(writingMode(), 0_lu).value_or(0_lu), used.marginEnd(writingMode(), 0_lu).value_or(0_lu) };
}

RenderBlock::FlexItemDefiniteHeightRule RenderBlock::flexItemDefiniteHeightRule() const
{
    if (FlexFormattingUtils::mainAxisIsFlexItemInlineAxis(*this))
        return FlexFormattingUtils::alignmentForFlexItem(*this) == ItemPosition::Stretch ? FlexItemDefiniteHeightRule::Definite : FlexItemDefiniteHeightRule::Indefinite;
    auto flexBasis = FlexFormattingUtils::flexBasisForFlexItem(*this);
    if (!flexBasis.isAuto() && !flexBasis.isContent() && !flexBasis.isPercentOrCalculated() && !flexBasis.isIntrinsic())
        return FlexItemDefiniteHeightRule::Definite;
    return FlexItemDefiniteHeightRule::CheckParentFlexContainer;
}

std::optional<LayoutUnit> RenderBlock::blockSizeFromAspectRatioForOwnStyle() const
{
    if (!style().aspectRatio().hasRatio())
        return std::nullopt;
    return blockSizeFromAspectRatio(horizontalBorderAndPaddingExtent(), verticalBorderAndPaddingExtent(), style().logicalAspectRatio(), style().boxSizingForAspectRatio(), logicalWidth(), style().aspectRatio(), isRenderReplaced());
}

LayoutSize RenderBlock::themeControlIntrinsicSize() const
{
    auto controlSize = theme().controlSize(style().usedAppearance(), style().fontCascade(), { Style::PreferredSize { CSS::Keyword::Auto { } }, Style::PreferredSize { CSS::Keyword::Auto { } } }, 1.0f);
    LayoutUnit width;
    if (auto fixedWidth = controlSize.width().tryFixed())
        width = LayoutUnit { fixedWidth->resolveZoom(style().usedZoomForLength()) };
    LayoutUnit height;
    if (auto fixedHeight = controlSize.height().tryFixed())
        height = LayoutUnit { fixedHeight->resolveZoom(style().usedZoomForLength()) };
    return { width, height };
}

FloatRect RenderBlock::adjustRepaintRectForTheme(FloatRect rect) const
{
    theme().adjustRepaintRect(*this, rect);
    return rect;
}

void RenderBlock::setOverflowLayoutRectAndContentArea(LayoutRect layoutRect, LayoutRect contentArea)
{
    auto& overflow = ensureOverflow();
    overflow.setLayoutOverflow(layoutRect);
    overflow.setContentArea(contentArea);
}

void RenderBlock::addContentOverflowToRenderOverflow(LayoutRect rect)
{
    ensureOverflow().addContentOverflow(rect);
}

LayoutRect RenderBlock::renderOverflowContentArea() const
{
    return m_overflow ? m_overflow->contentArea() : blockStartRelativeContentBoxRect();
}

GapRects RenderBlock::runSelectionGapsWithRootCacheForRepaint(LayoutPoint offset)
{
    LogicalSelectionOffsetCaches cache;
    LayoutUnit lastTop;
    LayoutUnit lastLeft = logicalLeftSelectionOffset(*this, lastTop, cache);
    LayoutUnit lastRight = logicalRightSelectionOffset(*this, lastTop, cache);
    return selectionGaps(*this, offset, LayoutSize(), lastTop, lastLeft, lastRight, cache);
}

LayoutRect RenderBlock::runSelectionGapsWithRootCacheForPaint(LayoutPoint offset, NOESCAPE ConstPaintInfoView paintInfo)
{
    LogicalSelectionOffsetCaches cache;
    LayoutUnit lastTop;
    LayoutUnit lastLeft = logicalLeftSelectionOffset(*this, lastTop, cache);
    LayoutUnit lastRight = logicalRightSelectionOffset(*this, lastTop, cache);
    return selectionGaps(*this, offset, LayoutSize(), lastTop, lastLeft, lastRight, cache, paintInfo.pointer());
}

RenderBlock::FragmentRange RenderBlock::fragmentRangeForBox(const RenderFragmentedFlow& flow, const RenderBox& box)
{
    RenderFragmentContainer* start = nullptr;
    RenderFragmentContainer* end = nullptr;
    flow.getFragmentRangeForBox(box, start, end);
    return { start, end };
}

} // namespace WebCore
