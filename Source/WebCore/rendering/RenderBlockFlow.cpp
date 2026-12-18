/*
 * Copyright (C) 1999 Lars Knoll (knoll@kde.org)
 *           (C) 1999 Antti Koivisto (koivisto@kde.org)
 *           (C) 2007 David Smith (catfish.man@gmail.com)
 * Copyright (C) 2003-2026 Apple Inc. All rights reserved.
 * Copyright (C) 2014-2016 Google Inc. All rights reserved.
 * Copyright (C) Research In Motion Limited 2010. All rights reserved.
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
#include "RenderBlockFlow.h"
#include "RenderCoreSwiftViews.h"

#include "AXObjectCache.h"
#include "BlockStepSizing.h"
#include "DocumentView.h"
#include "Editor.h"
#include "ElementInlines.h"
#include "FloatingContext.h"
#include "FloatingObjects.h"
#include "FrameSelection.h"
#include "HTMLInputElement.h"
#include "HTMLTextAreaElement.h"
#include "HitTestLocation.h"
#include "InlineContentCache.h"
#include "InlineIteratorBoxInlines.h"
#include "InlineIteratorInlineBox.h"
#include "InlineIteratorLineBoxInlines.h"
#include "InlineIteratorLogicalOrderTraversal.h"
#include "InlineIteratorTextBox.h"
#include "InlineWalker.h"
#include "LayoutIntegrationLineLayout.h"
#include "LayoutRepainter.h"
#include "LineClampUpdater.h"
#include "LineSelection.h"
#include "LocalFrame.h"
#include "Logging.h"
#include "LogicalSelectionOffsetCachesInlines.h"
#include "PositionedLayoutConstraints.h"
#include "RenderAncestorIterator.h"
#include "RenderBlockFlowInlines.h"
#include "RenderBlockInlines.h"
#include "RenderBoxInlines.h"
#include "RenderCounter.h"
#include "RenderDeprecatedFlexibleBox.h"
#include "RenderDescendantIterator.h"
#include "RenderElementInlines.h"
#include "RenderElementStyleInlines.h"
#include "FlexFormattingUtils.h"
#include "RenderFlexibleBox.h"
#include "RenderGrid.h"
#include "RenderIterator.h"
#include "RenderLayer.h"
#include "RenderLayerScrollableArea.h"
#include "RenderLayoutState.h"
#include "RenderLineBreak.h"
#include "RenderListItem.h"
#include "RenderMarquee.h"
#include "RenderMultiColumnFlow.h"
#include "RenderMultiColumnSet.h"
#include "RenderMultiColumnSpannerPlaceholder.h"
#include "RenderObjectInlines.h"
#include "RenderTableCellInlines.h"
#include "RenderText.h"
#include "RenderTreeBuilder.h"
#include "RenderView.h"
#include "Settings.h"
#include "ShapeOutsideInfo.h"
#include "StylePrimitiveNumericTypes+Evaluation.h"
#include "StyleSelfAlignmentData.h"
#include "TextAutoSizing.h"
#include "TextBoxTrimmer.h"
#include "TextUtil.h"
#include "VisiblePosition.h"
#include <ranges>
#include <wtf/Scope.h>
#include <wtf/TZoneMallocInlines.h>
#include <wtf/unicode/CharacterNames.h>

#if PLATFORM(COCOA)
#include <wtf/cocoa/RuntimeApplicationChecksCocoa.h>
#endif

namespace WebCore {

WTF_MAKE_TZONE_ALLOCATED_IMPL(RenderBlockFlow);
WTF_MAKE_TZONE_ALLOCATED_IMPL(RenderBlockFlowRareData);

bool RenderBlock::s_canPropagateFloatIntoSibling = false;

struct SameSizeAsMarginInfo {
    uint32_t bitfields : 16;
    LayoutUnit margins[2];
    LayoutUnit marginBeforeWithClearance;
};

static_assert(sizeof(MarginValues) == sizeof(LayoutUnit[4]), "MarginValues should stay small");
static_assert(sizeof(RenderBlockFlow::MarginInfo) == sizeof(SameSizeAsMarginInfo), "MarginInfo should stay small");

RenderBlockFlowRareData::RenderBlockFlowRareData(const RenderBlockFlow& block)
    : m_margins(positiveMarginBeforeDefault(block), negativeMarginBeforeDefault(block), positiveMarginAfterDefault(block), negativeMarginAfterDefault(block))
    , m_lineBreakToAvoidWidow(-1)
    , m_didBreakAtLineToAvoidWidow(false)
    , m_hasPercentageBasisForDescendants(false)
{
}

RenderBlockFlowRareData::~RenderBlockFlowRareData() = default;

Layout::InlineContentCache& RenderBlockFlow::ensureInlineContentCache()
{
    if (!m_inlineContentCache)
        m_inlineContentCache = makeUnique<Layout::InlineContentCache>();
    return *m_inlineContentCache;
}

void RenderBlockFlow::resetInlineContentCache()
{
    m_inlineContentCache = nullptr;
}


RenderBlockFlow::MarginInfo::MarginInfo(bool canCollapseWithChildren, bool canCollapseMarginBeforeWithChildren, bool canCollapseMarginAfterWithChildren, bool quirkContainer, bool atBeforeSideOfBlock, bool atAfterSideOfBlock,  bool hasMarginBeforeQuirk, bool hasMarginAfterQuirk, bool determinedMarginBeforeQuirk, LayoutUnit positiveMargin, LayoutUnit negativeMargin, LayoutUnit marginBeforeWithClearance)
    : m_canCollapseWithChildren(canCollapseWithChildren)
    , m_canCollapseMarginBeforeWithChildren(canCollapseMarginBeforeWithChildren)
    , m_canCollapseMarginAfterWithChildren(canCollapseMarginAfterWithChildren)
    , m_quirkContainer(quirkContainer)
    , m_atBeforeSideOfBlock(atBeforeSideOfBlock)
    , m_atAfterSideOfBlock(atAfterSideOfBlock)
    , m_hasMarginBeforeQuirk(hasMarginBeforeQuirk)
    , m_hasMarginAfterQuirk(hasMarginAfterQuirk)
    , m_determinedMarginBeforeQuirk(determinedMarginBeforeQuirk)
    , m_positiveMargin(positiveMargin)
    , m_negativeMargin(negativeMargin)
    , m_marginBeforeWithClearance(marginBeforeWithClearance)
{
}

RenderBlockFlow::RenderBlockFlow(Type type, Element& element, UniqueRef<Style::ComputedStyle>&& style, OptionSet<BlockFlowFlag> flags)
    : RenderBlock(type, element, WTF::move(style), { }, flags)
    , m_widthForTextAutosizing(-1)
    , m_lineCountForTextAutosizing(NOT_SET)
{
    ASSERT(isRenderBlockFlow());
    setChildrenInline(true);
}

RenderBlockFlow::RenderBlockFlow(Type type, Document& document, UniqueRef<Style::ComputedStyle>&& style, OptionSet<BlockFlowFlag> flags)
    : RenderBlock(type, document, WTF::move(style), { }, flags)
    , m_widthForTextAutosizing(-1)
    , m_lineCountForTextAutosizing(NOT_SET)
{
    ASSERT(isRenderBlockFlow());
    setChildrenInline(true);
}

// Do not add any code in below destructor. Add it to willBeDestroyed() instead.
RenderBlockFlow::~RenderBlockFlow() = default;

void RenderBlockFlow::willBeDestroyed()
{
    RenderBlock::willBeDestroyed();
}

RenderMultiColumnFlow* RenderBlockFlow::multiColumnFlowSlowCase() const
{
    return rareBlockFlowData()->m_multiColumnFlow.get();
}

LayoutIntegration::LineLayout& RenderBlockFlow::ensureInlineLayout()
{
    if (!inlineLayout())
        m_lineLayout = makeUnique<LayoutIntegration::LineLayout>(*this);
    return *inlineLayout();
}


void RenderBlockFlow::createFloatingObjects()
{
    m_floatingObjects = makeUnique<FloatingObjects>(*this);
}


FloatingObject& RenderBlockFlow::insertFloatingBox(RenderBox& floatBox)
{
    ASSERT(floatBox.isFloating());
    ASSERT(!layoutContext().isSkippedContentForLayout(*this));

    if (!m_floatingObjects)
        createFloatingObjects();

    auto& floatingObjectSet = m_floatingObjects->set();
    auto it = floatingObjectSet.find<FloatingObjectHashTranslator>(floatBox);
    if (it != floatingObjectSet.end())
        return *it->get();

    return *m_floatingObjects->add(FloatingObject::create(floatBox));
}

void RenderBlockFlow::placeFloatingBox(FloatingObject& floatingObject, const LayoutRect& frameRect, LayoutSize marginOffset)
{
    if (!m_floatingObjects) {
        ASSERT_NOT_REACHED();
        return;
    }
    m_floatingObjects->place(floatingObject, frameRect, marginOffset);
}

void RenderBlockFlow::removeFloatingBox(RenderBox& floatBox)
{
    if (!m_floatingObjects)
        return;

    auto& floatingObjectSet = m_floatingObjects->set();
    auto it = floatingObjectSet.find<FloatingObjectHashTranslator>(floatBox);
    if (it != floatingObjectSet.end())
        m_floatingObjects->remove(it->get());
}


GapRects RenderBlockFlow::inlineSelectionGaps(RenderBlock& rootBlock, const LayoutPoint& rootBlockPhysicalPosition, const LayoutSize& offsetFromRootBlock,
    LayoutUnit& lastLogicalTop, LayoutUnit& lastLogicalLeft, LayoutUnit& lastLogicalRight, const LogicalSelectionOffsetCaches& cache, const PaintInfo* paintInfo)
{
    ASSERT(!isSkippedContent());

    auto updateLastLogicalValues = [&](auto logicalTop, auto logicalLeft, auto logicalRight) {
        lastLogicalTop = logicalTop;
        lastLogicalLeft = logicalLeft;
        lastLogicalRight = logicalRight;
    };

    bool containsStart = selectionState() == HighlightState::Start || selectionState() == HighlightState::Both;
    if (isSkippedContentRoot(*this)) {
        if (containsStart)
            updateLastLogicalValues(blockDirectionOffset(rootBlock, offsetFromRootBlock) + logicalHeight(), logicalLeftOffsetForContent(), logicalRightOffsetForContent());
        return { };
    }

    // A line carrying nothing but a block level box still has gaps to fill: that box's own, and the ones beside it.
    auto hasInlineContent = inlineLayout() && inlineLayout()->hasContentfulInlineOrBlockLine();
    if (!hasInlineContent) {
        // Update our lastLogicalTop to be the bottom of the block. <hr>s or empty blocks with height can trip this case.
        if (containsStart)
            updateLastLogicalValues(blockDirectionOffset(rootBlock, offsetFromRootBlock) + logicalHeight(), logicalLeftSelectionOffset(rootBlock, logicalHeight(), cache), logicalRightSelectionOffset(rootBlock, logicalHeight(), cache));
        return { };
    }

    auto hasSelectedChildren = [&](const InlineIterator::LineBoxIterator& lineBox) {
        return LineSelection::selectionState(*lineBox) != RenderObject::HighlightState::None;
    };

    auto lineSelectionGap = [&](const InlineIterator::LineBoxIterator& lineBox, LayoutUnit selTop, LayoutUnit selHeight) -> GapRects {
        auto lineState = LineSelection::selectionState(*lineBox);

        bool leftGap, rightGap;
        getSelectionGapInfo(lineState, leftGap, rightGap);

        GapRects result;

        auto firstSelectedBox = [&] -> InlineIterator::LeafBoxIterator {
            for (auto& box : lineBox->leafBoxes()) {
                if (box.selectionState() != RenderObject::HighlightState::None)
                    return box;
            }
            return { };
        }();

        auto lastSelectedBox = [&] -> InlineIterator::LeafBoxIterator {
            for (auto& box : lineBox->leafBoxes() | std::views::reverse) {
                if (box.selectionState() != RenderObject::HighlightState::None)
                    return box;
            }
            return { };
        }();

        // The selected text's own background meets these gaps at the box edges, so take them the same way TextBoxPainter does.
        auto boxLogicalRect = [](const InlineIterator::LeafBoxIterator& box) {
            return LineSelection::logicalRectForPainting(box->logicalRectIgnoringInlineDirection());
        };

        if (leftGap) {
            result.uniteLeft(logicalLeftSelectionGap(rootBlock, rootBlockPhysicalPosition, offsetFromRootBlock, protect(firstSelectedBox->renderer().parent()).get(), boxLogicalRect(firstSelectedBox).x(),
                selTop, selHeight, cache, paintInfo));
        }
        if (rightGap) {
            result.uniteRight(logicalRightSelectionGap(rootBlock, rootBlockPhysicalPosition, offsetFromRootBlock, protect(lastSelectedBox->renderer().parent()).get(), boxLogicalRect(lastSelectedBox).maxX(),
                selTop, selHeight, cache, paintInfo));
        }

        // When dealing with bidi text, a non-contiguous selection region is possible.
        // e.g. The logical text aaaAAAbbb (capitals denote RTL text and non-capitals LTR) is layed out
        // visually as 3 text runs |aaa|bbb|AAA| if we select 4 characters from the start of the text the
        // selection will look like (underline denotes selection):
        // |aaa|bbb|AAA|
        //  ___       _
        // We can see that the |bbb| run is not part of the selection while the runs around it are.
        if (firstSelectedBox && firstSelectedBox != lastSelectedBox) {
            // Now fill in any gaps on the line that occurred between two selected elements.
            auto lastLogicalLeft = boxLogicalRect(firstSelectedBox).maxX();
            bool isPreviousBoxSelected = firstSelectedBox->selectionState() != RenderObject::HighlightState::None;
            for (auto box = firstSelectedBox; box; box.traverseLineRightwardOnLine()) {
                if (box->selectionState() != RenderObject::HighlightState::None) {
                    auto selectedBoxLogicalRect = boxLogicalRect(box);
                    LayoutRect logicalRect { lastLogicalLeft, selTop, selectedBoxLogicalRect.x() - lastLogicalLeft, selHeight };
                    logicalRect.move(isHorizontalWritingMode() ? offsetFromRootBlock : LayoutSize(offsetFromRootBlock.height(), offsetFromRootBlock.width()));
                    LayoutRect gapRect = rootBlock.logicalRectToPhysicalRect(rootBlockPhysicalPosition, logicalRect);
                    if (isPreviousBoxSelected && gapRect.width() > 0 && gapRect.height() > 0) {
                        if (paintInfo && box->renderer().parent()->usedStyle().visibility() == UsedVisibility::Visible)
                            paintInfo->context().fillRect(snapRectToDevicePixels(gapRect, document().deviceScaleFactor()), protect(box->renderer().parent())->selectionBackgroundColor());
                        // VisibleSelection may be non-contiguous, see comment above.
                        result.uniteCenter(gapRect);
                    }
                    lastLogicalLeft = selectedBoxLogicalRect.maxX();
                }
                if (box == lastSelectedBox)
                    break;
                isPreviousBoxSelected = box->selectionState() != RenderObject::HighlightState::None;
            }
        }

        return result;
    };

    auto childCache = LogicalSelectionOffsetCaches { *this, cache };

    InlineIterator::LineBoxIterator lastSelectedLineBox;
    auto lineBox = InlineIterator::firstLineBoxFor(*this);
    for (; lineBox && !hasSelectedChildren(lineBox); lineBox.traverseNext()) { }

    GapRects result;

    // Now paint the gaps for the lines.
    for (; lineBox && hasSelectedChildren(lineBox); lineBox.traverseNext()) {
        auto lineSelectionRect = LineSelection::logicalRectForPainting({ FloatPoint { lineBox->contentLogicalLeft(), LineSelection::logicalTopAdjustedForPrecedingBlock(*lineBox) },
            FloatPoint { lineBox->contentLogicalRight(), LineSelection::logicalBottom(*lineBox) } });
        auto selectionTop = lineSelectionRect.y();
        auto selectionHeight = lineSelectionRect.height();

        auto lineState = LineSelection::selectionState(*lineBox);

        CheckedPtr blockContainerWithOwnGaps = [&] -> CheckedPtr<RenderBlock> {
            // A block level box on a line that lays out content of its own fills its own gaps, so ask it for them
            // instead of filling gaps around it, the way blockSelectionGaps chooses between the two per block child.
            auto blockLevelBox = lineBox->blockLevelBox();
            if (!blockLevelBox || blockLevelBox->selectionState() == RenderObject::HighlightState::None)
                return { };
            CheckedPtr blockContainer = dynamicDowncast<RenderBlock>(const_cast<RenderObject&>(blockLevelBox->renderer()));
            if (!blockContainer || blockContainer->shouldPaintSelectionGaps() || blockContainer->canBeSelectionLeaf())
                return { };
            return blockContainer;
        }();

        // Fill the gap above this line the way the block path fills the gap above a block level child, from the
        // bottom of the content before it. The first selected line has no content of ours above it, so it keeps
        // deferring to whoever laid out what precedes us.
        auto fillGapAboveLine = [&] {
            if (blockContainerWithOwnGaps)
                return false;
            if (lastSelectedLineBox)
                return lineState == RenderObject::HighlightState::End || lineState == RenderObject::HighlightState::Inside;
            return !containsStart && selectionState() != HighlightState::Start && selectionState() != HighlightState::Both;
        };
        if (fillGapAboveLine())
            result.uniteCenter(blockSelectionGap(rootBlock, rootBlockPhysicalPosition, offsetFromRootBlock, lastLogicalTop, lastLogicalLeft, lastLogicalRight, selectionTop, cache, paintInfo));

        auto logicalRect = lineSelectionRect;
        logicalRect.move(isHorizontalWritingMode() ? offsetFromRootBlock : offsetFromRootBlock.transposedSize());
        LayoutRect physicalRect = rootBlock.logicalRectToPhysicalRect(rootBlockPhysicalPosition, logicalRect);
        if (blockContainerWithOwnGaps) {
            result.unite(blockContainerWithOwnGaps->selectionGaps(rootBlock, rootBlockPhysicalPosition,
                LayoutSize(offsetFromRootBlock.width() + blockContainerWithOwnGaps->x(), offsetFromRootBlock.height() + blockContainerWithOwnGaps->y()),
                lastLogicalTop, lastLogicalLeft, lastLogicalRight, childCache, paintInfo));
        } else if (!paintInfo || (isHorizontalWritingMode() && physicalRect.y() < paintInfo->rect.maxY() && physicalRect.maxY() > paintInfo->rect.y())
            || (!isHorizontalWritingMode() && physicalRect.x() < paintInfo->rect.maxX() && physicalRect.maxX() > paintInfo->rect.x()))
            result.unite(lineSelectionGap(lineBox, selectionTop, selectionHeight));

        // Fill the bottom of this line forward so the next line's gap starts from it. The block path does the same
        // per block level child; updating only after the loop leaves every line but the first with a stale value.
        auto lineSelectionBottom = LayoutUnit { LineSelection::logicalBottom(*lineBox) };
        updateLastLogicalValues(blockDirectionOffset(rootBlock, offsetFromRootBlock) + lineSelectionBottom,
            logicalLeftSelectionOffset(rootBlock, lineSelectionBottom, cache), logicalRightSelectionOffset(rootBlock, lineSelectionBottom, cache));

        lastSelectedLineBox = lineBox;
    }

    if (containsStart && !lastSelectedLineBox) {
        // VisibleSelection must start just after our last line.
        lastSelectedLineBox = InlineIterator::lastLineBoxFor(*this);
    }

    if (lastSelectedLineBox && selectionState() != HighlightState::End && selectionState() != HighlightState::Both) {
        // Update our lastY to be the bottom of the last selected line.
        auto lastLineSelectionBottom = LayoutUnit { LineSelection::logicalBottom(*lastSelectedLineBox) };
        updateLastLogicalValues(blockDirectionOffset(rootBlock, offsetFromRootBlock) + lastLineSelectionBottom, logicalLeftSelectionOffset(rootBlock, lastLineSelectionBottom, cache), logicalRightSelectionOffset(rootBlock, lastLineSelectionBottom, cache));
    }
    return result;
}


static Position positionForRun(const RenderBlockFlow& flow, InlineIterator::BoxIterator box, bool start)
{
    if (!box)
        return Position();

    if (!box->renderer().nonPseudoNode())
        return makeDeprecatedLegacyPosition(flow.nonPseudoElement(), start ? flow.caretMinOffset() : flow.caretMaxOffset());

    if (!box->isText()) {
        CheckedRef renderer = box->renderer();
        return makeDeprecatedLegacyPosition(renderer->nonPseudoNode(), start ? renderer->caretMinOffset() : renderer->caretMaxOffset());
    }

    auto textBox = InlineIterator::TextBoxIterator { box };
    return makeDeprecatedLegacyPosition(textBox->renderer().nonPseudoNode(), start ? textBox->start() : textBox->end());
}

RenderText* RenderBlockFlow::findClosestTextAtAbsolutePoint(const FloatPoint& point)
{
    // A light, non-recursive version of RenderBlock::positionForCoordinates that looks at
    // whether a point lies within the gaps between its root line boxes, to be called against
    // a node returned from elementAtPoint. We make the assumption that either the node or one
    // of its immediate children contains the root line boxes in question.
    // See <rdar://problem/6824650> for context.

    RenderBlock* block = this;

    FloatPoint localPoint = block->absoluteToLocal(point);

    if (!block->childrenInline()) {
        // Look among our immediate children for an alternate box that contains the point.
        for (RenderBox* child = block->firstChildBox(); child; child = child->nextSiblingBox()) {
            if (!child->borderBoxHeight() || child->usedStyle().visibility() != UsedVisibility::Visible || child->isFloatingOrOutOfFlowPositioned())
                continue;
            float top = child->y();

            RenderBox* nextChild = child->nextSiblingBox();
            while (nextChild && nextChild->isFloatingOrOutOfFlowPositioned())
                nextChild = nextChild->nextSiblingBox();
            if (!nextChild) {
                if (localPoint.y() >= top) {
                    block = downcast<RenderBlock>(child);
                    break;
                }
                continue;
            }

            float bottom = nextChild->y();

            if (localPoint.y() >= top && localPoint.y() < bottom) {
                if (auto* childAsBlock = dynamicDowncast<RenderBlock>(*child)) {
                    block = childAsBlock;
                    break;
                }
            }
        }

        if (!block->childrenInline())
            return nullptr;

        localPoint = block->absoluteToLocal(point);
    }

    CheckedRef blockFlow = downcast<RenderBlockFlow>(*block);

    // Only check the gaps between the root line boxes. We deliberately ignore overflow because
    // experience has shown that hit tests on an exploded text node can fail when within the
    // overflow fragment.
    auto previousRootInlineBoxBottom = std::optional<float> { };
    for (auto& box : InlineIterator::rootInlineBoxesFor(blockFlow)) {
        if (previousRootInlineBoxBottom) {
            if (localPoint.y() < *previousRootInlineBoxBottom)
                return nullptr;

            if (localPoint.y() > *previousRootInlineBoxBottom && localPoint.y() < box.logicalTop()) {
                if (auto closestBox = closestBoxForHorizontalPosition(box.lineBox(), localPoint.x())) {
                    if (auto* textRenderer = dynamicDowncast<RenderText>(closestBox->renderer()))
                        return const_cast<RenderText*>(textRenderer);
                }
            }
        }
        previousRootInlineBoxBottom = box.logicalBottom();
    }
    return nullptr;
}

PositionWithAffinity RenderBlockFlow::positionForPointWithInlineChildren(const LayoutPoint& pointInLogicalContents, HitTestSource source)
{
    ASSERT(childrenInline());

    auto firstLineBox = InlineIterator::firstLineBoxFor(*this);

    if (!firstLineBox)
        return createPositionWithAffinity(0, Affinity::Downstream);

    bool linesAreFlipped = writingMode().isLineInverted();
    // Hit testing includes a box's physical top and left edges, which are its block-end edges in vertical-rl and horizontal-bt.
    bool boxesIncludeBlockEndEdge = writingMode().isBlockFlipped();

    // look for the closest line box in the root box which is at the passed-in y coordinate
    InlineIterator::LeafBoxIterator closestBox;
    InlineIterator::LineBoxIterator firstLineBoxWithChildren;
    InlineIterator::LineBoxIterator lastLineBoxWithChildren;
    for (auto lineBox = firstLineBox; lineBox; lineBox.traverseNext()) {
        if (!lineBox->lineLeftmostLeafBox())
            continue;
        if (!firstLineBoxWithChildren)
            firstLineBoxWithChildren = lineBox;

        if (!linesAreFlipped && lineBox->isFirstAfterPageBreak()
            && (pointInLogicalContents.y() < lineBox->logicalTop() || (boxesIncludeBlockEndEdge && pointInLogicalContents.y() == lineBox->logicalTop())))
            break;

        lastLineBoxWithChildren = lineBox;

        // check if this root line box is located at this y coordinate
        auto lineBottom = lineBox->contentLogicalBottomAdjustedForFollowingLineBox();
        if (pointInLogicalContents.y() < lineBottom || (boxesIncludeBlockEndEdge && pointInLogicalContents.y() == lineBottom)) {
            if (linesAreFlipped) {
                auto nextLineBoxWithChildren = lineBox->next();
                while (nextLineBoxWithChildren && !nextLineBoxWithChildren->lineLeftmostLeafBox())
                    nextLineBoxWithChildren.traverseNext();

                if (nextLineBoxWithChildren && nextLineBoxWithChildren->isFirstAfterPageBreak()
                    && (pointInLogicalContents.y() > nextLineBoxWithChildren->logicalTop() || (!boxesIncludeBlockEndEdge && pointInLogicalContents.y() == nextLineBoxWithChildren->logicalTop())))
                    continue;
            }
            closestBox = closestBoxForHorizontalPosition(*lineBox, pointInLogicalContents.x());
            if (closestBox)
                break;
        }
    }

    bool moveCaretToBoundary = protect(frame())->editor().behavior().shouldMoveCaretToHorizontalBoundaryWhenPastTopOrBottom();

    if (!moveCaretToBoundary && !closestBox && lastLineBoxWithChildren) {
        // y coordinate is below last root line box, pretend we hit it
        closestBox = closestBoxForHorizontalPosition(*lastLineBoxWithChildren, pointInLogicalContents.x());
    }

    if (closestBox) {
        if (moveCaretToBoundary) {
            auto firstLineWithChildrenTop = LayoutUnit { std::min(previousLineBoxContentBottomOrBorderAndPadding(*firstLineBoxWithChildren), firstLineBoxWithChildren->contentLogicalTop()) };
            if (pointInLogicalContents.y() < firstLineWithChildrenTop
                || (boxesIncludeBlockEndEdge && pointInLogicalContents.y() == firstLineWithChildrenTop)) {
                auto box = firstLineBoxWithChildren->lineLeftmostLeafBox();
                if (box->isLineBreak()) {
                    if (auto next = box->nextLineRightwardOnLineIgnoringLineBreak())
                        box = next;
                }
                // y coordinate is above first root line box, so return the start of the first
                return positionForRun(*this, box, true);
            }
        }

        // pass the box a top position that is inside it
        auto point = LayoutPoint { pointInLogicalContents.x(), contentStartInBlockDirection(closestBox->lineBox()) };
        if (!isHorizontalWritingMode())
            point = point.transposedPoint();
        if (closestBox->renderer().isBlockLevelReplacedOrAtomicInline())
            return positionForPointRespectingEditingBoundaries(*this, protect(const_cast<RenderBox&>(downcast<RenderBox>(closestBox->renderer()))), point, source);
        return protect(const_cast<RenderObject&>(closestBox->renderer()))->positionForPoint(point, source, nullptr);
    }

    if (lastLineBoxWithChildren) {
        // We hit this case for Mac behavior when the Y coordinate is below the last box.
        if (auto blockBox = lastLineBoxWithChildren->blockLevelBox()) {
            CheckedRef childBlockRenderer = const_cast<RenderBox&>(downcast<RenderBox>(blockBox->renderer()));
            return positionForPointRespectingEditingBoundaries(*this, childBlockRenderer, pointInLogicalContents, source);
        }
        ASSERT(moveCaretToBoundary);
        InlineIterator::LineLogicalOrderCache orderCache;
        if (auto logicallyLastBox = InlineIterator::lastLeafOnLineInLogicalOrderWithNode(lastLineBoxWithChildren, orderCache))
            return positionForRun(*this, logicallyLastBox, false);
    }

    // Can't reach this. We have a root line box, but it has no kids.
    // FIXME: This should ASSERT_NOT_REACHED(), but clicking on placeholder text
    // seems to hit this code path.
    return createPositionWithAffinity(0, Affinity::Downstream);
}

Position RenderBlockFlow::positionForPoint(const LayoutPoint& point, HitTestSource source)
{
    return positionForPoint(point, source, nullptr).position();
}

PositionWithAffinity RenderBlockFlow::positionForPoint(const LayoutPoint& point, HitTestSource source, const RenderFragmentContainer*)
{
    return RenderBlock::positionForPoint(point, source, nullptr);
}


#if ENABLE(TREE_DEBUGGING)
void RenderBlockFlow::outputFloatingObjects(WTF::TextStream& stream, int depth) const
{
    if (!floatingObjectSet())
        return;

    for (auto& floatingObject : *floatingObjectSet()) {
        int printedCharacters = 0;
        while (++printedCharacters <= depth * 2)
            stream << " ";

        stream << "             ";
        stream << "floating object " << *floatingObject;
        stream.nextLine();
    }
}

void RenderBlockFlow::outputLineTree(WTF::TextStream& stream, int depth) const
{
    if (auto* inlineLayout = this->inlineLayout())
        inlineLayout->outputLineTree(stream, depth);
}
#endif

RenderBlockFlowRareData& RenderBlockFlow::ensureRareBlockFlowData()
{
    if (hasRareBlockFlowData())
        return *m_rareBlockFlowData;
    materializeRareBlockFlowData();
    return *m_rareBlockFlowData;
}

void RenderBlockFlow::materializeRareBlockFlowData()
{
    ASSERT(!hasRareBlockFlowData());
    lazyInitialize(m_rareBlockFlowData, makeUnique<RenderBlockFlowRareData>(*this));
}

static inline bool isVisibleRenderText(const RenderObject& renderer)
{
    auto* renderText = dynamicDowncast<RenderText>(renderer);
    if (!renderText)
        return false;

    return !renderText->linesBoundingBox().isEmpty() && !renderText->text().containsOnly<isASCIIWhitespace>();
}

NODELETE static inline bool resizeTextPermitted(const RenderObject& renderer)
{
    // We disallow resizing for text input fields and textarea to address <rdar://problem/5792987> and <rdar://problem/8021123>
    for (auto* ancestor = renderer.parent(); ancestor; ancestor = ancestor->parent()) {
        // Get the first non-shadow HTMLElement and see if it's an input.
        if (auto* element = dynamicDowncast<HTMLElement>(ancestor->element()); element && !element->isInShadowTree())
            return !is<HTMLInputElement>(*element) && !is<HTMLTextAreaElement>(*element);
    }
    return true;
}

NODELETE static bool isNonBlocksOrNonFixedHeightListItems(const RenderObject& renderer)
{
    if (!renderer.isRenderBlock())
        return true;
    if (auto* renderListItem = dynamicDowncast<RenderListItem>(renderer))
        return !renderListItem->style().height().isFixed();
    return false;
}

// For now, we auto size single lines of text the same as multiple lines.
// We've been experimenting with low values for single lines of text.
static inline float oneLineTextMultiplier(RenderObject& renderer, float size)
{
    const float coefficient = renderer.settings().oneLineTextMultiplierCoefficient();
    return std::max((1.0f / log10f(size) * coefficient), 1.0f);
}

static inline float textMultiplier(RenderObject& renderer, float size)
{
    const float coefficient = renderer.settings().multiLineTextMultiplierCoefficient();
    return std::max((1.0f / log10f(size) * coefficient), 1.0f);
}

void RenderBlockFlow::adjustFontSizes(float size, float visibleWidth)
{
    LOG(TextAutosizing, "RenderBlockFlow %p adjustFontSizes, size=%f visibleWidth=%f, borderBoxWidth()=%f. Bailing: %d", this, size, visibleWidth, borderBoxWidth().toFloat(), visibleWidth >= borderBoxWidth());

    // Don't do any work if the block is smaller than the visible area.
    if (visibleWidth >= borderBoxWidth())
        return;

    unsigned lineCount = m_lineCountForTextAutosizing;
    if (lineCount == NOT_SET) {
        if (usedStyle().visibility() != UsedVisibility::Visible)
            lineCount = NO_LINE;
        else {
            auto lineCountIgnoringBlockLevelBoxes = [](const RenderBlockFlow& blockContainer) -> size_t {
                if (auto* inlineLayout = blockContainer.inlineLayout())
                    return inlineLayout->lineCountIgnoringBlockLevelBoxes();
                return blockContainer.lineCount();
            };

            size_t lineCountInBlock = 0;
            if (childrenInline())
                lineCountInBlock = lineCountIgnoringBlockLevelBoxes(*this);
            else {
                for (auto& listItem : childrenOfType<RenderListItem>(*this)) {
                    if (!listItem.childrenInline() || listItem.usedStyle().visibility() != UsedVisibility::Visible)
                        continue;
                    lineCountInBlock += lineCountIgnoringBlockLevelBoxes(listItem);
                    if (lineCountInBlock > 1)
                        break;
                }
            }
            lineCount = !lineCountInBlock ? NO_LINE : lineCountInBlock == 1 ? ONE_LINE : MULTI_LINE;
        }
    }

    ASSERT(lineCount != NOT_SET);
    if (lineCount == NO_LINE)
        return;

    float actualWidth = m_widthForTextAutosizing != -1 ? static_cast<float>(m_widthForTextAutosizing) : static_cast<float>(borderBoxWidth());
    float scale = visibleWidth / actualWidth;
    float minFontSize = roundf(size / scale);

    for (CheckedPtr descendant = RenderObjectTraversal::firstChild(*this); descendant; ) {
        if (!isNonBlocksOrNonFixedHeightListItems(*descendant)) {
            descendant = RenderObjectTraversal::nextSkippingChildren(*descendant, this);
            continue;
        }
        if (!isVisibleRenderText(*descendant) || !resizeTextPermitted(*descendant)) {
            descendant = RenderObjectTraversal::next(*descendant, this);
            continue;
        }

        CheckedRef text = downcast<RenderText>(*descendant);
        CheckedRef oldStyle = text->style();
        auto& fontDescription = oldStyle->fontDescription();
        float computedSize = fontDescription.computedSize();
        float scaledSize = roundf(computedSize * scale);
        if (scaledSize > 0 && scaledSize < minFontSize) {
            // Record the width of the block and the line count the first time we resize text and use it from then on for text resizing.
            // This makes text resizing consistent even if the block's width or line count changes (which can be caused by text resizing itself 5159915).
            if (m_lineCountForTextAutosizing == NOT_SET)
                m_lineCountForTextAutosizing = lineCount;
            if (m_widthForTextAutosizing == -1)
                m_widthForTextAutosizing = actualWidth;

            float lineTextMultiplier = lineCount == ONE_LINE ? oneLineTextMultiplier(text.get(), computedSize) : textMultiplier(text.get(), computedSize);
            float candidateNewSize = roundf(std::min(minFontSize, computedSize * lineTextMultiplier));

            if (candidateNewSize > computedSize && candidateNewSize != fontDescription.usedSize() && text->textNode() && oldStyle->textSizeAdjust().isAuto())
                protect(document())->textAutoSizing().addTextNode(*protect(text->textNode()), candidateNewSize);
        }

        descendant = RenderObjectTraversal::nextSkippingChildren(text.get(), this);
    }
}


RenderBlockFlow::MarginInfo::MarginInfo(const RenderBlockFlow& block, IgnoreScrollbarForAfterMargin ignoreScrollbarForAfterMargin)
{
    *this = block.computeMarginInfo(ignoreScrollbarForAfterMargin);
}

void RenderBlockFlow::adjustIntrinsicLogicalWidthsForColumns(LayoutUnit& minLogicalWidth, LayoutUnit& maxLogicalWidth) const
{
    auto [minW, maxW] = adjustIntrinsicLogicalWidthsForColumnsBody(minLogicalWidth, maxLogicalWidth);
    minLogicalWidth = minW;
    maxLogicalWidth = maxW;
}

std::pair<LayoutUnit, LayoutUnit> RenderBlockFlow::computeIntrinsicLogicalWidthContributions()
{
    return computeIntrinsicLogicalWidthContributionsBody();
}

std::pair<LayoutUnit, LayoutUnit> RenderBlockFlow::computeIntrinsicLogicalWidths() const
{
    return computeIntrinsicLogicalWidthsBody();
}

void RenderBlockFlow::updateColumnProgressionFromStyle(const Style::ComputedStyle& style)
{
    updateColumnProgressionFromStyleBody(style.hasInlineColumnAxis(), style.columnProgression() == ColumnProgression::Reverse);
}

void RenderBlockFlow::layoutBlockWithNoChildren()
{
    ASSERT(!firstChild());
    auto textBoxTrimmer = TextBoxTrimmer { *this };
    auto repainter = LayoutRepainter { *this };
    layoutBlockWithNoChildrenBody();
    repainter.repaintAfterLayout();
}

void RenderBlockFlow::layoutBlock(RelayoutChildren relayoutChildren, LayoutUnit pageLogicalHeight)
{
    ASSERT(needsLayout());
    if (relayoutChildren == RelayoutChildren::No && simplifiedLayout())
        return;

    auto* layoutState = view().frameView().layoutContext().layoutState();
    bool isPaginated = layoutState && layoutState->isPaginated();
    if (!firstChild() && !isPaginated && !is<RenderMultiColumnSet>(*this) && (parent() && parent()->isBlockContainer()))
        return layoutBlockWithNoChildren();

    LayoutRepainter repainter(*this);
    auto setup = layoutBlockSetup(relayoutChildren, pageLogicalHeight);
    relayoutChildren = setup.relayoutChildren;
    LayoutUnit previousHeight = setup.previousHeight;
    pageLogicalHeight = setup.pageLogicalHeight;
    bool pageLogicalHeightChanged = setup.pageLogicalHeightChanged;

    LayoutUnit repaintLogicalTop;
    LayoutUnit repaintLogicalBottom;
    LayoutUnit maxFloatLogicalBottom;
    LayoutUnit pageRemaining;
    const Style::ComputedStyle& styleToUse = style();
    do {
        LayoutStateMaintainer statePusher(*this, locationOffset(), isTransformed() || hasReflection() || styleToUse.writingMode().isBlockFlipped(), pageLogicalHeight, pageLogicalHeightChanged);
        auto iter = layoutBlockIterationBody(relayoutChildren, isPaginated, previousHeight);
        relayoutChildren = iter.relayoutChildren;
        repaintLogicalTop = iter.repaintLogicalTop;
        repaintLogicalBottom = iter.repaintLogicalBottom;
        maxFloatLogicalBottom = iter.maxFloatLogicalBottom;
        pageRemaining = iter.pageRemaining;
        if (iter.shouldContinue)
            continue;
        break;
    } while (true);

    if (relayoutForPagination()) {
        ASSERT(!shouldBreakAtLineToAvoidWidow());
        return;
    }

    auto post = layoutBlockAfterLoopBeforeSecondStatePush(isPaginated, pageRemaining, repaintLogicalTop, repaintLogicalBottom);
    repaintLogicalTop = post.repaintLogicalTop;
    repaintLogicalBottom = post.repaintLogicalBottom;
    {
        LayoutStateMaintainer statePusher(*this, locationOffset(), isTransformed() || hasReflection() || styleToUse.writingMode().isBlockFlipped(), pageLogicalHeight, pageLogicalHeightChanged);
        layoutBlockOverflowAndOutOfFlow(relayoutChildren, previousHeight, post.oldHeight, post.newHeight, maxFloatLogicalBottom, post.afterPaddingEdge, post.alignContentShift);
    }
    if (auto* state = view().frameView().layoutContext().layoutState(); state && state->pageLogicalHeight())
        setPageLogicalOffset(state->pageLogicalOffset(this, logicalTop()));
    updateLayerTransform();
    bool didFullRepaint = repainter.repaintAfterLayout();
    layoutBlockFinishAndPartialRepaint(didFullRepaint, repaintLogicalTop, repaintLogicalBottom);
}

LayoutUnit RenderBlockFlow::shiftForAlignContent(LayoutUnit intrinsicLogicalHeight, LayoutUnit& repaintLogicalTop, LayoutUnit& repaintLogicalBottom)
{
    auto r = shiftForAlignContentBody(intrinsicLogicalHeight, repaintLogicalTop, repaintLogicalBottom);
    repaintLogicalTop = r.repaintLogicalTop;
    repaintLogicalBottom = r.repaintLogicalBottom;
    return r.shift;
}

void RenderBlockFlow::layoutInFlowChildren(RelayoutChildren relayoutChildren, LayoutUnit previousHeight, LayoutUnit& repaintLogicalTop, LayoutUnit& repaintLogicalBottom, LayoutUnit& maxFloatLogicalBottom)
{
    if (!firstChild()) {
        auto textBoxTrimmer = TextBoxTrimmer { *this };
        auto logicalHeight = borderAndPaddingLogicalHeight() + scrollbarLogicalHeight();
        if (hasLineIfEmpty())
            logicalHeight += lineHeight();
        setLogicalHeight(logicalHeight);
        repaintLogicalTop = { };
        repaintLogicalBottom = { };
        maxFloatLogicalBottom = { };
        return;
    }
    if ((layoutContext().isSkippedContentRootForLayout(*this) || layoutContext().isSkippedContentForLayout(*this)) && !(isRenderMultiColumnFlow() || multiColumnFlow())) {
        clearNeedsLayoutForSkippedContent();
        return;
    }
    bool didTrimEndAtClampPoint = false;
    {
        auto textBoxTrimmer = TextBoxTrimmer { *this };
        auto lineClampUpdater = LineClampUpdater { *this };
        auto* layoutState = view().frameView().layoutContext().layoutState();
        auto runOnce = [&](RelayoutChildren rc) {
            auto r = layoutInFlowChildrenOnce(rc, previousHeight);
            repaintLogicalTop = r.repaintLogicalTop;
            repaintLogicalBottom = r.repaintLogicalBottom;
            maxFloatLogicalBottom = r.maxFloatLogicalBottom;
            didTrimEndAtClampPoint = r.didTrimEndAtClampPoint;
        };
        runOnce((layoutState && layoutState->lineClamp()) ? RelayoutChildren::Yes : relayoutChildren);
        auto relayoutContent = [&] {
            prepareRelayoutForLineClamp();
            runOnce(RelayoutChildren::Yes);
        };
        auto clampAtAutoClampPointIfNeeded = [&] {
            auto autoClampPoints = lineClampUpdater.autoClampPoints();
            if (autoClampPoints.isEmpty())
                return false;
            do {
                lineClampUpdater.setAutoClampPoint(autoClampPoints.takeLast());
                relayoutContent();
            } while (!autoClampPoints.isEmpty() && !lineClampUpdater.fitsAutoClampBlockSizeLimit());
            return true;
        };
        bool didClamp = clampAtAutoClampPointIfNeeded();
        if (!didClamp && lineClampUpdater.isAutoLineClampRoot() && lineClampUpdater.hasConstrainedTextWrapContent()) {
            lineClampUpdater.setIsStableTextWrap(false);
            relayoutContent();
            clampAtAutoClampPointIfNeeded();
        } else if (!didClamp && lineClampUpdater.isLineClampRoot() && contentFitsWithinMaximumLinesForSwift()) {
            lineClampUpdater.setMaximumLines(std::numeric_limits<size_t>::max());
            relayoutContent();
        }
        auto lineClamp = layoutState ? layoutState->lineClamp() : std::nullopt;
        didTrimEndAtClampPoint = lineClamp && lineClamp->shouldTrimEndAtClampPoint && !lineClamp->maximumLines;
    }
    if (!didTrimEndAtClampPoint) {
        if (CheckedPtr rootForLastFormattedLine = TextBoxTrimmer::lastInlineFormattingContextRootForTrimEnd(*this)) {
            ASSERT(rootForLastFormattedLine != this);
            for (CheckedPtr<RenderBoxModelObject> ancestor = rootForLastFormattedLine; ancestor && ancestor != this; ancestor = ancestor->containingBlock())
                ancestor->setNeedsLayout(MarkingBehavior::OnlyThis);
            auto textBoxTrimmer = TextBoxTrimmer { *this, *rootForLastFormattedLine };
            childrenInline() ? layoutInlineChildren(RelayoutChildren::No, previousHeight, repaintLogicalTop, repaintLogicalBottom) : layoutBlockChildren(RelayoutChildren::No, maxFloatLogicalBottom);
        }
    }
}

void RenderBlockFlow::adjustOutOfFlowBlock(RenderBox& child, const MarginInfo& marginInfo) { adjustOutOfFlowBlockBody(child, marginInfo); }
void RenderBlockFlow::adjustFloatingBlock(const MarginInfo& marginInfo) { adjustFloatingBlockBody(marginInfo); }
void RenderBlockFlow::setCollapsedBottomMargin(const MarginInfo& marginInfo) { setCollapsedBottomMarginBody(marginInfo); }
bool RenderBlockFlow::flexBoxIntrinsicLogicalWidthsDependOnOwnHeight(const RenderObject& o)
{
    auto* flexBox = dynamicDowncast<RenderFlexibleBox>(o);
    if (!flexBox)
        return false;
    if (flexBox->intrinsicLogicalWidthsDependOnLogicalHeight())
        return true;
    if (FlexFormattingUtils::isMultiline(*flexBox))
        return false;
    return FlexFormattingUtils::hasStretchedFlexItemWithAspectRatio(*flexBox);
}
bool RenderBlockFlow::isNonImplFlexibleBox(const RenderBox& child)
{
    auto* flexBox = dynamicDowncast<RenderFlexibleBox>(child);
    return flexBox && !flexBox->isFlexibleBoxImpl();
}
LayoutSize RenderBlockFlow::scrollPositionForSwift() const
{
    auto p = scrollPosition();
    return LayoutSize(p.x(), p.y());
}

void RenderBlockFlow::layoutBlockChildren(RelayoutChildren relayoutChildren, LayoutUnit& maxFloatLogicalBottom) { maxFloatLogicalBottom = layoutBlockChildrenBody(relayoutChildren); }
void RenderBlockFlow::layoutInlineChildren(RelayoutChildren relayoutChildren, LayoutUnit previousHeight, LayoutUnit& top, LayoutUnit& bottom)
{
    auto [t, b] = layoutInlineChildrenBody(relayoutChildren, previousHeight);
    top = t;
    bottom = b;
}
void RenderBlockFlow::layoutBlockChild(RenderBox& child, MarginInfo& marginInfo, LayoutUnit& prevFloat, LayoutUnit& maxFloat)
{
    auto r = layoutBlockChildBody(child, marginInfo, prevFloat, maxFloat);
    marginInfo = r.marginInfo;
    prevFloat = r.previousFloatLogicalBottom;
    maxFloat = r.maxFloatLogicalBottom;
}
LayoutUnit RenderBlockFlow::collapseMargins(RenderBox& child, MarginInfo& marginInfo)
{
    auto r = collapseMarginsBody(child, marginInfo);
    marginInfo = r.marginInfo;
    return r.value;
}
std::optional<LayoutUnit> RenderBlockFlow::selfCollapsingMarginBeforeWithClear(RenderObject* candidate) { return selfCollapsingMarginBeforeWithClearBody(candidate); }
LayoutUnit RenderBlockFlow::collapseMarginsWithChildInfo(RenderBox* child, MarginInfo& marginInfo)
{
    auto r = collapseMarginsWithChildInfoBody(child, marginInfo);
    marginInfo = r.marginInfo;
    return r.value;
}
LayoutUnit RenderBlockFlow::clearFloatsIfNeeded(RenderBox& child, MarginInfo& marginInfo, LayoutUnit oldPos, LayoutUnit oldNeg, LayoutUnit yPos)
{
    auto r = clearFloatsIfNeededBody(child, marginInfo, oldPos, oldNeg, yPos);
    marginInfo = r.marginInfo;
    return r.value;
}
void RenderBlockFlow::marginBeforeEstimateForChild(RenderBox& child, LayoutUnit& pos, LayoutUnit& neg) const
{
    auto [p, n] = marginBeforeEstimateForChildBody(child, pos, neg);
    pos = p;
    neg = n;
}
LayoutUnit RenderBlockFlow::estimateLogicalTopPosition(RenderBox& child, const MarginInfo& marginInfo, LayoutUnit& est)
{
    auto [r, e] = estimateLogicalTopPositionBody(child, marginInfo);
    est = e;
    return r;
}
LayoutUnit RenderBlockFlow::handleAfterSideOfBlock(MarginInfo& marginInfo, LayoutUnit contentBoxLogicalHeight)
{
    auto r = handleAfterSideOfBlockBody(marginInfo, contentBoxLogicalHeight);
    marginInfo = r.marginInfo;
    return r.value;
}
LayoutUnit RenderBlockFlow::applyAfterBreak(RenderBox& child, LayoutUnit logicalOffset, MarginInfo& marginInfo)
{
    auto r = applyAfterBreakBody(child, logicalOffset, marginInfo);
    marginInfo = r.marginInfo;
    return r.value;
}
bool RenderBlockFlow::pushToNextPageWithMinimumLogicalHeight(LayoutUnit& adjustment, LayoutUnit logicalOffset, LayoutUnit minHeight) const
{
    auto r = pushToNextPageWithMinimumLogicalHeightBody(adjustment, logicalOffset, minHeight);
    adjustment = r.adjustment;
    return r.didPush;
}

RenderBlockFlow::LinePaginationAdjustment RenderBlockFlow::computeLineAdjustmentForPagination(const InlineIterator::LineBoxIterator& lineBox, LayoutUnit delta, LayoutUnit floatMinimumBottom)
{
    LineBoxPaginationInfo info;
    info.isBlockInInline = lineBox->lineLeftmostLeafBox() && lineBox->lineLeftmostLeafBox()->isBlockLevelBox();
    if (!info.isBlockInInline) {
        info.inkOverflowLogicalTop = lineBox->inkOverflowLogicalTop();
        info.inkOverflowLogicalBottom = lineBox->inkOverflowLogicalBottom();
        info.logicalTop = lineBox->logicalTop();
        info.logicalBottom = lineBox->logicalBottom();
        info.lineIndex = static_cast<int32_t>(lineBox->lineIndex());
        info.isFirst = lineBox->isFirst();
        unsigned minLines = std::max<unsigned>(style().orphans().tryValue().value_or(1).value, style().widows().tryValue().value_or(1).value);
        if (minLines > 1) {
            auto line = lineBox;
            for (unsigned i = 1; i < minLines && line->previous(); ++i)
                line = line->previous();
            info.hasMinimumLineTopOverPreviousLines = true;
            info.minimumLineTopOverPreviousLines = LayoutUnit { std::min(line->logicalTop(), line->inkOverflowLogicalTop()) };
        }
        auto lineTop = LayoutUnit::max(), lineBottom = LayoutUnit::min();
        for (auto& box : lineBox->leafBoxes()) {
            lineTop = std::min(lineTop, LayoutUnit { box.logicalTop() });
            lineBottom = std::max(lineBottom, LayoutUnit { box.logicalBottom() });
        }
        info.leafBoxTop = lineTop;
        info.leafBoxBottom = lineBottom;
    }
    return computeLineAdjustmentForPaginationBody(info, delta, floatMinimumBottom);
}

void RenderBlockFlow::styleWillChange(Style::Difference diff, const Style::ComputedStyle& newStyle)
{
    styleWillChangeBeforeBase(diff == Style::DifferenceResult::Layout, !isOutOfFlowPositioned() && newStyle.hasOutOfFlowPosition());
    RenderBlock::styleWillChange(diff, newStyle);
}

void RenderBlockFlow::styleDidChange(Style::Difference diff, const Style::ComputedStyle* oldStyle)
{
    RenderBlock::styleDidChange(diff, oldStyle);
    bool columnsNeedLayout = oldStyle && (oldStyle->columnCount() != style().columnCount() || oldStyle->columnWidth() != style().columnWidth());
    styleDidChangeAfterBase(diff == Style::DifferenceResult::Layout, columnsNeedLayout);
}

void RenderBlockFlow::updateStylesForColumnChildren(const Style::ComputedStyle* oldStyle)
{
    bool columnsNeedLayout = oldStyle && (oldStyle->columnCount() != style().columnCount() || oldStyle->columnWidth() != style().columnWidth());
    updateStylesForColumnChildrenBody(columnsNeedLayout);
}

void RenderBlockFlow::computeInFlowOverflow(LayoutRect contentArea, OptionSet<ComputeOverflowOptions> options)
{
    computeInFlowOverflowBody(contentArea, options.contains(ComputeOverflowOptions::RecomputeFloats), options.contains(ComputeOverflowOptions::MarginsExtendContentAreaX), options.contains(ComputeOverflowOptions::MarginsExtendContentAreaY));
}

void RenderBlockFlow::clipOutFloatingBoxes(RenderBlock& rootBlock, const PaintInfo* paintInfo, const LayoutPoint& pos, const LayoutSize& offset)
{
    if (paintInfo)
        clipOutFloatingBoxesBody(rootBlock, ConstPaintInfoView(*paintInfo), pos, offset);
}

void RenderBlockFlow::addOverflowFromInFlowChildren(OptionSet<ComputeOverflowOptions> options)
{
    addOverflowFromInFlowChildrenBody(options.contains(ComputeOverflowOptions::RecomputeFloats), options.contains(ComputeOverflowOptions::MarginsExtendContentAreaX), options.contains(ComputeOverflowOptions::MarginsExtendContentAreaY));
}

std::optional<LayoutUnit> RenderBlockFlow::firstLineBaseline() const { return firstLineBaselineBody(); }
std::optional<LayoutUnit> RenderBlockFlow::lastLineBaseline() const { return lastLineBaselineBody(); }
bool RenderBlockFlow::layoutSimpleBlockContentInInline(MarginInfo& marginInfo)
{
    auto r = layoutSimpleBlockContentInInlineBody(marginInfo);
    marginInfo = r.marginInfo;
    return r.value;
}
void RenderBlockFlow::updateRepaintTopAndBottomAfterLayout(RelayoutChildren rc, std::optional<LayoutRect> rect, std::pair<float, float> oldBounds, LayoutUnit& top, LayoutUnit& bottom)
{
    auto [t, b] = updateRepaintTopAndBottomAfterLayoutBody(rc, rect.has_value(), rect.value_or(LayoutRect { }), oldBounds);
    top = t;
    bottom = b;
}
void RenderBlockFlow::layoutInlineContent(RelayoutChildren rc, LayoutUnit previousHeight, LayoutUnit& top, LayoutUnit& bottom)
{
    auto [t, b] = layoutInlineContentBody(rc, previousHeight);
    top = t;
    bottom = b;
}

uint8_t RenderBlockFlow::columnStyleFlags() const
{
    const auto& s = style();
    return (s.columnCount().isAuto() ? (1u << 0) : 0)
        | (s.columnGap().isNormal() ? (1u << 1) : 0)
        | (s.columnProgression() == ColumnProgression::Normal ? (1u << 2) : 0)
        | (s.columnProgression() == ColumnProgression::Reverse ? (1u << 3) : 0)
        | (s.columnWidth().isAuto() ? (1u << 4) : 0)
        | (s.hasInlineColumnAxis() ? (1u << 5) : 0)
        | (s.specifiesColumns() ? (1u << 6) : 0);
}

uint8_t RenderBlockFlow::paginationAndLayoutContextFlags() const
{
    auto& fv = view().frameView();
    auto& ctx = fv.layoutContext();
    auto* state = ctx.layoutState();
    auto lineClamp = state ? state->lineClamp() : std::nullopt;
    return (fv.pagination().mode != Pagination::Mode::Unpaginated ? (1u << 0) : 0)
        | (ctx.isInRenderTreeLayout() ? (1u << 1) : 0)
        | (ctx.hasRenderersWithNamedPage() ? (1u << 2) : 0)
        | ((lineClamp && lineClamp->shouldTrimEndAtClampPoint && !lineClamp->maximumLines) ? (1u << 3) : 0)
        | ((state && state->legacyLineClamp()) ? (1u << 4) : 0)
        | ((state && state->marginTrimBlockStart()) ? (1u << 5) : 0);
}

uint8_t RenderBlockFlow::floatingObjectsFlags() const
{
    auto* fo = m_floatingObjects.get();
    if (!fo)
        return 0;
    return (1u << 0)
        | (fo->hasLeftObjects() ? (1u << 1) : 0)
        | (fo->hasRightObjects() ? (1u << 2) : 0)
        | (fo->keptPlacedFloats() ? (1u << 3) : 0);
}

uint16_t RenderBlockFlow::inlineLayoutFlags() const
{
    auto* il = inlineLayout();
    uint16_t flags = m_previousInlineLayoutContentTopAndBottomIncludingInkOverflow.has_value() ? (1u << 7) : 0;
    if (!il)
        return flags;
    return flags
        | (1u << 0)
        | (il->hasContent() ? (1u << 1) : 0)
        | (il->hasBlocks() ? (1u << 2) : 0)
        | (il->hasContentfulInlineLine() ? (1u << 3) : 0)
        | (il->hasContentfulInlineOrBlockLine() ? (1u << 4) : 0)
        | (il->isSelfCollapsingContent() ? (1u << 5) : 0)
        | (il->contentFitsWithinMaximumLines() ? (1u << 6) : 0)
        | (il->hasEllipsisInBlockDirectionOnLastFormattedLine() ? (1u << 8) : 0);
}

bool RenderBlockFlow::hasBidiLineBox() const
{
    for (auto& lb : InlineIterator::lineBoxesFor(*this)) {
        for (auto& b : lb.leafBoxes()) {
            if (b.bidiLevel())
                return true;
        }
    }
    return false;
}

bool RenderBlockFlow::isAppleBooksOrMailPaginationQuirk(bool mail) const
{
    if (mail)
        return settings().appleMailPaginationQuirkEnabled() && element() && element()->idForStyleResolution() == "messageContentContainer"_s;
#if PLATFORM(COCOA)
    return WTF::CocoaApplication::isAppleBooks();
#else
    return false;
#endif
}

bool RenderBlockFlow::shouldDiscardOverflowForLineClamp() const { return LineClampUpdater::shouldDiscardOverflow(*this); }
bool RenderBlockFlow::styleLogicalMinHeightIsAutoOrPossiblyZero() const { return style().logicalMinHeight().isAuto() || style().logicalMinHeight().isPossiblyZero(); }
bool RenderBlockFlow::hasRarePercentageBasisForDescendants() const { return hasRareBlockFlowData() && rareBlockFlowData()->m_hasPercentageBasisForDescendants; }
bool RenderBlockFlow::elementIsHTMLInput() const { return is<HTMLInputElement>(element()); }
bool RenderBlockFlow::hasHorizontalMarquee() const { return style().textWrapMode() == TextWrapMode::NoWrap && layer() && layer()->scrollableArea() && layer()->scrollableArea()->marquee() && layer()->scrollableArea()->marquee()->isHorizontal(); }
bool RenderBlockFlow::hasSimpleOOFChildLayout() const
{
    const auto& s = style();
    return s.writingMode().isHorizontal() && s.writingMode().isBidiLTR() && s.textAlign() == Style::TextAlign::Start && s.textIndent().amount.isKnownZero() && !hasNonVisibleOverflow();
}
bool RenderBlockFlow::hasParentRelativeHeightOrTopForSimpleOOF(const RenderObject& obj)
{
    const auto& s = obj.style();
    return s.height().isPercentOrCalculated() || s.top().isPercentOrCalculated() || !s.bottom().isAuto();
}
bool RenderBlockFlow::isInitialLetterBox(const RenderObject& obj)
{
    const auto& s = obj.style();
    return s.pseudoElementType() == PseudoElementType::FirstLetter && s.initialLetter().drop() > 0;
}

RenderFragmentedFlow* RenderBlockFlow::toRenderFragmentedFlow(RenderObject& o) { return dynamicDowncast<RenderFragmentedFlow>(&o); }
RenderBox* RenderBlockFlow::spannerOfMultiColumnPlaceholder(const RenderObject& o)
{
    auto* p = dynamicDowncast<RenderMultiColumnSpannerPlaceholder>(o);
    return p ? p->spanner() : nullptr;
}
bool RenderBlockFlow::childMarginStartIsAutoForWritingMode(const RenderBlockFlow& p, const RenderBox& c) { return c.style().marginStart(p.writingMode()).isAuto(); }
bool RenderBlockFlow::childMarginEndIsAutoForWritingMode(const RenderBlockFlow& p, const RenderBox& c) { return c.style().marginEnd(p.writingMode()).isAuto(); }
bool RenderBlockFlow::isInsideLineClampContainer(const RenderObject& o) { return LineClampUpdater::isInsideLineClampContainer(o); }
std::optional<AtomString> RenderBlockFlow::stylePageNameValue(const RenderObject& o)
{
    if (auto v = o.style().pageName().tryValue())
        return v->value;
    return std::nullopt;
}
int RenderBlockFlow::initialLetterDropHeightDelta(const RenderBox& c) { return c.style().initialLetter().drop() - c.style().initialLetter().height(); }
bool RenderBlockFlow::flexBoxIsMultiline(const RenderFlexibleBox& f) { return FlexFormattingUtils::isMultiline(f); }
bool RenderBlockFlow::flexBoxHasStretchedItemWithAspectRatio(const RenderFlexibleBox& f) { return FlexFormattingUtils::hasStretchedFlexItemWithAspectRatio(f); }
bool RenderBlockFlow::gridIntrinsicLogicalWidthsDependOnLogicalHeight(const RenderObject& o)
{
    auto* g = dynamicDowncast<RenderGrid>(o);
    return g && g->intrinsicLogicalWidthsDependOnLogicalHeight();
}
RenderBlockFlow::OptionalLayoutUnit RenderBlockFlow::addForcedFragmentBreakForSwift(RenderFragmentedFlow& f, const RenderBlockFlow& b, LayoutUnit off, RenderBox& c, bool isBefore)
{
    LayoutUnit adj;
    return f.addForcedFragmentBreak(&b, off, &c, isBefore, &adj) ? std::optional<LayoutUnit>(adj) : std::nullopt;
}
void RenderBlockFlow::addFragmentsVisualOverflowForSwift(RenderFragmentedFlow& f, const RenderBlockFlow& b, LayoutRect r) { f.addFragmentsVisualOverflow(b, r); }
RenderFragmentContainer* RenderBlockFlow::fragmentAtBlockOffsetForSwift(RenderFragmentedFlow& f, const RenderBlockFlow& b, LayoutUnit off, bool ext) { return f.fragmentAtBlockOffset(&b, off, ext); }
bool RenderBlockFlow::hasNextFragmentAfter(RenderFragmentedFlow& f, const RenderBlockFlow& b, const RenderFragmentContainer& c)
{
    RenderFragmentContainer* s = nullptr;
    RenderFragmentContainer* e = nullptr;
    f.getFragmentRangeForBox(b, s, e);
    return e && &c != e;
}
void RenderBlockFlow::invalidateFragmentsOnlyThis(RenderFragmentedFlow& f) { f.invalidateFragments(MarkingBehavior::OnlyThis); }
void RenderBlockFlow::setPageBreakForSwift(RenderFragmentedFlow& f, const RenderBlockFlow& b, LayoutUnit off, LayoutUnit s) { f.setPageBreak(&b, off, s); }
void RenderBlockFlow::updateMinimumPageHeightForSwift(RenderFragmentedFlow& f, const RenderBlockFlow& b, LayoutUnit off, LayoutUnit h) { f.updateMinimumPageHeight(&b, off, h); }
void RenderBlockFlow::updateSpaceShortageForSizeContainmentForSwift(RenderFragmentedFlow& f, const RenderBlockFlow& b, LayoutUnit off, LayoutUnit s) { f.updateSpaceShortageForSizeContainment(&b, off, s); }
bool RenderBlockFlow::previousCanPropagateFloatIntoSibling() { return s_canPropagateFloatIntoSibling; }
void RenderBlockFlow::setPreviousCanPropagateFloatIntoSibling(bool v) { s_canPropagateFloatIntoSibling = v; }

RenderBlockFlow::LayoutUnitPair RenderBlockFlow::computeBlockIntrinsicLogicalWidthContributionsBase() { return RenderBlock::computeIntrinsicLogicalWidthContributions(); }
LayoutOptionalOutsets RenderBlockFlow::allowedLayoutOverflowBase() const { return RenderBlock::allowedLayoutOverflow(); }
void RenderBlockFlow::setBlockChildrenInlineBase(bool v) { RenderBlock::setChildrenInline(v); }
void RenderBlockFlow::computeInFlowOverflowForBlockLayout(LayoutRect r, bool isHoriz) { computeInFlowOverflow(r, isHoriz ? ComputeOverflowOptions::MarginsExtendContentAreaX : ComputeOverflowOptions::MarginsExtendContentAreaY); }
void RenderBlockFlow::addOverflowFromInFlowChildrenBase(bool f, bool x, bool y)
{
    OptionSet<ComputeOverflowOptions> o;
    if (f)
        o.add(ComputeOverflowOptions::RecomputeFloats);
    if (x)
        o.add(ComputeOverflowOptions::MarginsExtendContentAreaX);
    if (y)
        o.add(ComputeOverflowOptions::MarginsExtendContentAreaY);
    RenderBlock::addOverflowFromInFlowChildren(o);
}
RenderBlockFlow::OptionalLayoutUnit RenderBlockFlow::firstLineBaselineBase() const { return RenderBlock::firstLineBaseline(); }
RenderBlockFlow::OptionalLayoutUnit RenderBlockFlow::lastLineBaselineBase() const { return RenderBlock::lastLineBaseline(); }
RenderBlockFlow::LayoutInFlowChildrenScopedResult RenderBlockFlow::layoutInFlowChildrenWrapper(RelayoutChildren rc, LayoutUnit prev)
{
    LayoutInFlowChildrenScopedResult r;
    layoutInFlowChildren(rc, prev, r.repaintLogicalTop, r.repaintLogicalBottom, r.maxFloatLogicalBottom);
    return r;
}
RenderBlockFlow::OptionalLayoutUnit RenderBlockFlow::adjustedFixedTableCellIntrinsicLogicalWidth() const
{
    auto* cell = dynamicDowncast<RenderTableCell>(*this);
    if (!cell)
        return std::nullopt;
    auto [tableCellWidth, usedZoom] = cell->styleOrColLogicalWidth();
    if (auto fixedTableCellWidth = tableCellWidth.tryFixed(); fixedTableCellWidth && fixedTableCellWidth->isPositive())
        return adjustContentBoxLogicalWidthForBoxSizing(tableCellWidth, LayoutUnit { fixedTableCellWidth->resolveZoom(style().usedZoomForLength()) }, 0_lu);
    return std::nullopt;
}
RenderBlockFlow::OptionalLayoutUnit RenderBlockFlow::evaluateStyleColumnWidthIfLength() const
{
    if (auto w = style().columnWidth().tryLength())
        return Style::evaluate<LayoutUnit>(*w, style().usedZoomForLength());
    return std::nullopt;
}
LayoutUnit RenderBlockFlow::evaluateStyleColumnGap(LayoutUnit w) const { return Style::evaluate<LayoutUnit>(style().columnGap(), w, style().usedZoomForLength()); }
unsigned RenderBlockFlow::styleColumnCountOrDefault(unsigned d) const { return style().columnCount().tryValue().value_or(d).value; }
float RenderBlockFlow::styleFontUsedSize() const { return style().fontDescription().computedSize(); }
uint32_t RenderBlockFlow::styleOrphansValueIfSpecified() const { return style().orphans().tryValue().value_or(0).value; }
bool RenderBlockFlow::styleMarginTrimContains(Style::MarginTrimSide s) const { return style().marginTrim().contains(s); }
void RenderBlockFlow::resetInlineIntrinsicWidthConstraintsIfNeeded()
{
    if (auto* il = inlineLayout())
        il->resetIntrinsicWidthConstraints();
}
LayoutUnit RenderBlockFlow::rareAlignContentShift() const { return hasRareBlockFlowData() ? rareBlockFlowData()->m_alignContentShift : 0_lu; }
void RenderBlockFlow::setRareAlignContentShift(LayoutUnit v)
{
    if (v < 0)
        ensureRareBlockFlowData().m_alignContentShift = v;
    else if (hasRareBlockFlowData())
        rareBlockFlowData()->m_alignContentShift = { };
}
RenderBlockFlow::OptionalLayoutUnit RenderBlockFlow::rarePercentageBasisForDescendants() const { return hasRareBlockFlowData() ? rareBlockFlowData()->m_percentageBasisForDescendants : std::nullopt; }
void RenderBlockFlow::setRarePercentageBasisForDescendants(OptionalLayoutUnit v) { ensureRareBlockFlowData().m_percentageBasisForDescendants = v; }
void RenderBlockFlow::setRareHasPercentageBasisForDescendants(bool v)
{
    if (v)
        ensureRareBlockFlowData().m_hasPercentageBasisForDescendants = true;
    else if (hasRareBlockFlowData())
        rareBlockFlowData()->m_hasPercentageBasisForDescendants = false;
}
void RenderBlockFlow::setRareLineBreakToAvoidWidow(int v) { ensureRareBlockFlowData().m_lineBreakToAvoidWidow = v; }
void RenderBlockFlow::setRareDidBreakAtLineToAvoidWidow(bool v) { ensureRareBlockFlowData().m_didBreakAtLineToAvoidWidow = v; }
void RenderBlockFlow::setRareMarginValues(bool isBefore, LayoutUnit p, LayoutUnit n)
{
    auto& m = ensureRareBlockFlowData().m_margins;
    if (isBefore) {
        m.setPositiveMarginBefore(p);
        m.setNegativeMarginBefore(n);
    } else {
        m.setPositiveMarginAfter(p);
        m.setNegativeMarginAfter(n);
    }
}
void RenderBlockFlow::setRareMultiColumnFlow(RenderMultiColumnFlow& f) { ensureRareBlockFlowData().m_multiColumnFlow = f; }
void RenderBlockFlow::clearRareMultiColumnFlow() { rareBlockFlowData()->m_multiColumnFlow = { }; }
size_t RenderBlockFlow::percentHeightDescendantCount() const
{
    auto* s = percentHeightDescendants();
    return s ? s->computeSize() : 0;
}
RenderBox* RenderBlockFlow::percentHeightDescendantAt(size_t idx) const
{
    auto* s = percentHeightDescendants();
    if (!s)
        return nullptr;
    size_t i = 0;
    for (auto& d : *s) {
        if (i++ == idx)
            return &d;
    }
    return nullptr;
}
RenderBlockFlow::ResolvedAlignContentInfo RenderBlockFlow::resolvedAlignContentInfo() const
{
    auto a = style().alignContent().resolve();
    return { a.isNormal(), a.isNormal() || a.isStartward(), a.isCentered(), a.overflow() == OverflowAlignment::Safe || a.position() == ContentPosition::Normal, a.overflow() == OverflowAlignment::Default };
}
void RenderBlockFlow::shiftInlineLayoutLinesByInBlockDirection(LayoutUnit s)
{
    if (CheckedPtr il = inlineLayout())
        il->shiftLinesByInBlockDirection(s);
}
void RenderBlockFlow::shiftFloatingObjectsBy(LayoutUnit s)
{
    if (m_floatingObjects)
        m_floatingObjects->shiftFloatsBy(s);
}
void RenderBlockFlow::setLayoutStateMarginTrimBlockStart(bool v)
{
    if (auto* s = view().frameView().layoutContext().layoutState())
        s->setMarginTrimBlockStart(v);
}
void RenderBlockFlow::resetFloatingContextAndEnsurePlacedFloats()
{
    if (m_floatingObjects)
        { m_floatingObjects->clearFloatingContext();
    m_floatingObjects->placedFloats();
    }
}
void RenderBlockFlow::resetFloatingObjects() { m_floatingObjects = nullptr; }
void RenderBlockFlow::clearFloatingObjects()
{
    if (m_floatingObjects)
        m_floatingObjects->clear();
}
void RenderBlockFlow::clearFloatingObjectsPlacedFloats()
{
    if (m_floatingObjects)
        m_floatingObjects->clearPlacedFloats();
}
void RenderBlockFlow::ensureFloatingObjects()
{
    if (!m_floatingObjects)
        createFloatingObjects();
}
void RenderBlockFlow::setFloatingObjectsHorizontalWritingMode(bool v)
{
    if (m_floatingObjects)
        m_floatingObjects->setHorizontalWritingMode(v);
}
size_t RenderBlockFlow::floatingObjectCount() const { return m_floatingObjects ? m_floatingObjects->set().size() : 0; }
FloatingObjectView RenderBlockFlow::floatingObjectViewAt(size_t idx) const
{
    auto it = m_floatingObjects->set().begin();
    std::advance(it, idx);
    return FloatingObjectView(**it);
}
std::optional<FloatingObjectView> RenderBlockFlow::floatingObjectViewForRenderer(const RenderBox& r) const
{
    if (!m_floatingObjects)
        return std::nullopt;
    auto it = m_floatingObjects->set().find<FloatingObjectHashTranslator>(r);
    return it != m_floatingObjects->set().end() ? std::optional<FloatingObjectView>(FloatingObjectView(**it)) : std::nullopt;
}
bool RenderBlockFlow::hasFloatingObjectForRenderer(const RenderBox& r) const { return m_floatingObjects && m_floatingObjects->set().contains<FloatingObjectHashTranslator>(r); }
void RenderBlockFlow::addOverflowFromFloatBoxAt(size_t idx)
{
    auto it = m_floatingObjects->set().begin();
    std::advance(it, idx);
    if (auto* r = (*it)->renderer())
        addOverflowWithRendererOffset(*r, (*it)->locationOffsetOfBorderBox());
}
void RenderBlockFlow::cloneFloatingObjectToNewParentAt(size_t idx, RenderBlockFlow& to) const
{
    auto it = m_floatingObjects->set().begin();
    std::advance(it, idx);
    to.m_floatingObjects->add((*it)->cloneForNewParent());
}
void RenderBlockFlow::copyFloatingObjectFromContainerAt(const RenderBlockFlow& src, size_t idx, LayoutSize off, bool isDesc)
{
    auto it = src.m_floatingObjects->set().begin();
    std::advance(it, idx);
    m_floatingObjects->add((*it)->copyToNewContainer(off, isDesc));
}
void RenderBlockFlow::insertFloatingBoxAndSetLogicalWidth(RenderBox& b, LayoutUnit w)
{
    auto& f = insertFloatingBox(b);
    setLogicalWidthForFloat(f, w);
}
void RenderBlockFlow::setFloatGeometryAt(size_t idx, LayoutUnit left, LayoutUnit top, LayoutUnit logicalMargin, LayoutUnit beforeMargin)
{
    auto it = m_floatingObjects->set().begin();
    std::advance(it, idx);
    auto& f = **it;
    setLogicalLeftForFloat(f, left);
    setLogicalTopForFloat(f, top);
    setLogicalMarginsForFloat(f, logicalMargin, beforeMargin);
}
void RenderBlockFlow::finalizePlacedFloatAt(size_t idx, RenderBox& childBox, LayoutUnit h)
{
    auto it = m_floatingObjects->set().begin();
    std::advance(it, idx);
    auto& f = **it;
    setLogicalHeightForFloat(f, h);
    if (ShapeOutsideInfo* shapeOutside = childBox.shapeOutsideInfo()) {
        shapeOutside->invalidateForSizeChangeIfNeeded();
        childBox.layoutBox().setShape(&shapeOutside->computedShape());
    } else if (childBox.layoutBox().shape())
        childBox.layoutBox().setShape({ });
    m_floatingObjects->addPlacedObject(&f);
}
LayoutPoint RenderBlockFlow::positionFloatFromFloatingContext(const RenderBox& child, LayoutUnit inlineStart, LayoutUnit cw, LayoutUnit topOff, LayoutUnit bw, LayoutUnit bh, LayoutUnit ms, LayoutUnit me, LayoutUnit mb, LayoutUnit ma)
{
    Layout::BoxGeometry g;
    g.setTopLeft({ inlineStart + ms, topOff + mb });
    g.setContentBoxWidth(bw);
    g.setContentBoxHeight(bh);
    g.setBorder({ });
    g.setPadding({ });
    g.setHorizontalMargin({ ms, me });
    g.setVerticalMargin({ mb, ma });
    return m_floatingObjects->floatingContext().positionForFloat(child.layoutBox(), g, { { }, { inlineStart, cw } });
}
RenderBlockFlow::FloatPositioningOffsetResult RenderBlockFlow::floatingObjectsLogicalOffsetForPositioningFloat(bool isLeft, LayoutUnit fixed, LayoutUnit top, OptionalLayoutUnit hr) const
{
    LayoutUnit rem = hr.value_or(0_lu);
    LayoutUnit off = isLeft
        ? m_floatingObjects->logicalLeftOffsetForPositioningFloat(fixed, top, hr ? &rem : nullptr)
        : m_floatingObjects->logicalRightOffsetForPositioningFloat(fixed, top, hr ? &rem : nullptr);
    return { off, rem };
}

LayoutUnit RenderBlockFlow::floatingObjectsLogicalOffset(bool isLeft, LayoutUnit fixed, LayoutUnit top, LayoutUnit h) const
{
    return isLeft ? m_floatingObjects->logicalLeftOffset(fixed, top, h) : m_floatingObjects->logicalRightOffset(fixed, top, h);
}
RenderBlockFlow::OptionalLayoutUnitPair RenderBlockFlow::floatingContextConstraintsForRange(LayoutUnit top, LayoutUnit h) const
{
    auto candidateTop = Layout::AxisPosition<Layout::FormattingContextRoot> { top };
    auto candidateBottom = candidateTop + h;
    auto constraints = [&] {
        if (m_floatingObjects->keptPlacedFloats())
            return m_floatingObjects->floatingContext().constraints(candidateTop, candidateBottom, Layout::FloatingContext::MayBeAboveLastFloat::Yes);
        auto placedFloats = m_floatingObjects->makePlacedFloats();
        return Layout::FloatingContext { layoutBox(), *placedFloats, { }, logicalWidth() }.constraints(candidateTop, candidateBottom, Layout::FloatingContext::MayBeAboveLastFloat::Yes);
    }();
    return { constraints.start ? std::optional<LayoutUnit>(constraints.start->x().value()) : std::nullopt, constraints.end ? std::optional<LayoutUnit>(constraints.end->x().value()) : std::nullopt };
}
LayoutUnit RenderBlockFlow::nextPlacedFloatBottomBelow(LayoutUnit logicalHeight) const
{
    if (!m_floatingObjects)
        return logicalHeight;
    std::unique_ptr<Layout::PlacedFloats> tmp;
    auto* pf = m_floatingObjects->keptPlacedFloats();
    if (!pf) {
        tmp = m_floatingObjects->makePlacedFloats();
        pf = tmp.get();
    }
    std::optional<LayoutUnit> next;
    for (auto& item : pf->list()) {
        if (!item.marginBoxSize().height())
            continue;
        auto b = item.marginBoxBottom().value();
        if (b > logicalHeight && (!next || b < *next))
            next = b;
    }
    return next.value_or(0_lu);
}
RenderBlockFlow::OptionalLayoutUnit RenderBlockFlow::keptPlacedFloatsLowestPositionOnBlockAxis(Clear side) const
{
    if (!m_floatingObjects)
        return std::nullopt;
    auto* pf = m_floatingObjects->keptPlacedFloats();
    if (!pf)
        return std::nullopt;
    if (auto pos = pf->lowestPositionOnBlockAxis(side))
        return pos->value();
    return std::nullopt;
}
void RenderBlockFlow::setChildForcedHiddenByLineClampIfAfterClampPoint(RenderBox& c) { LineClampUpdater::setIsForcedHidden(c, LineClampUpdater::isAfterClampPoint(c)); }
void RenderBlockFlow::skipLayoutForForcedHiddenByLineClamp(RenderBox& c) { LineClampUpdater::skipLayoutForForcedHidden(c); }
void RenderBlockFlow::advanceLineClampIfAfterBox(RenderBox& c)
{
    if (auto* s = view().frameView().layoutContext().layoutState(); s && s->lineClamp() && s->lineClamp()->clampAfterBox == &c)
        s->setLineClamp(RenderLayoutState::LineClamp { 0, s->lineClamp()->shouldDiscardOverflow, { }, false, false, s->lineClamp()->shouldTrimEndAtClampPoint });
}
void RenderBlockFlow::clearElementForcedHiddenByLineClamp(RenderElement& e) { LineClampUpdater::setIsForcedHidden(e, false); }
bool RenderBlockFlow::isSkippedContentForLayout(const RenderBox& c) const { return layoutContext().isSkippedContentForLayout(c); }
bool RenderBlockFlow::positionedAlignmentDependsOnStaticPositionRectangleSize(const RenderBox& c) const { return PositionedLayoutConstraints::alignmentDependsOnStaticPositionRectangleSize(c); }
RenderBlockFlow::OptionalLayoutUnit RenderBlockFlow::evaluatedChildBlockStepSize(const RenderBox& c) const
{
    auto& s = c.style();
    if (auto step = s.blockStepSize().tryLength(); step && BlockStepSizing::childHasSupportedStyle(s))
        return Style::evaluate<LayoutUnit>(*step, s.usedZoomForLength());
    return std::nullopt;
}
void RenderBlockFlow::performBlockStepSizingHelper(RenderBox& c, LayoutUnit step, LayoutUnit h) const
{
    auto extra = BlockStepSizing::computeExtraSpace(step, h);
    if (!extra)
        return;
    switch (c.style().blockStepInsert()) {
    case BlockStepInsert::MarginBox: BlockStepSizing::distributeExtraSpaceToChildMargins(c, extra, writingMode()); break;
    case BlockStepInsert::ContentBox: BlockStepSizing::distributeExtraSpaceToChildContentArea(c, extra, writingMode()); break;
    case BlockStepInsert::PaddingBox: BlockStepSizing::distributeExtraSpaceToChildPadding(c, extra, writingMode()); break;
    }
}
LayoutUnit RenderBlockFlow::inlineOffsetForChildJustifySelf(const RenderBox& c, LayoutUnit extra) const
{
    auto justifySelf = c.style().justifySelf().resolve(&style());
    if (justifySelf.isNormalStretchOrLegacy())
        return { };
    if (justifySelf.overflow() == OverflowAlignment::Safe)
        extra = std::max(0_lu, extra);
    return StyleSelfAlignmentData::adjustmentFromStartEdge(extra, justifySelf.position(), LogicalBoxAxis::Inline, writingMode(), c.writingMode());
}
void RenderBlockFlow::setLogicalLeftForChildWithMode(RenderBox& child, LayoutUnit left, ApplyLayoutDeltaMode mode)
{
    setLogicalLeftForChild(child, left, mode);
}
void RenderBlockFlow::setLogicalTopForChildWithDelta(RenderBox& c, LayoutUnit t) { setLogicalTopForChild(c, t, ApplyLayoutDelta); }
LayoutUnit RenderBlockFlow::logicalLeftOffsetForLineForSwift(LayoutUnit y) const { return logicalLeftOffsetForLine(y); }
LayoutUnit RenderBlockFlow::logicalRightOffsetForLineForSwift(LayoutUnit y) const { return logicalRightOffsetForLine(y); }
LayoutUnit RenderBlockFlow::lineHeightForSwift() const { return lineHeight(); }
float RenderBlockFlow::lineHeightForEmptyContent(bool firstLine) const
{
    auto& s = firstLine ? firstLineStyle() : style();
    auto& m = s.metricsOfPrimaryFont();
    return m.ascent() + (s.usedLineHeight() - m.height()) / 2.f;
}
void RenderBlockFlow::applyAnonymousBlockFlowStyleToColumnChild(RenderBox& c) { c.setStyle(Style::ComputedStyle::createAnonymousStyleWithDisplay(protect(style()), Style::DisplayType::BlockFlow)); }
RenderBlockFlow::InitialLetterFontMetrics RenderBlockFlow::firstLinePrimaryFontMetricsForInitialLetter() const
{
    auto& m = firstLineStyle().metricsOfPrimaryFont();
    return { static_cast<bool>(m.capHeight()), m.intAscent(), m.intHeight(), m.intCapHeight() };
}
float RenderBlockFlow::firstLineBoxInkOverflowLogicalTop() const
{
    auto lb = InlineIterator::firstLineBoxFor(*this);
    return lb ? lb->inkOverflowLogicalTop() : 0;
}
RenderBlockFlow::LastLineSelectionInfo RenderBlockFlow::lastLineBoxSelectionBottomIfInsideOrStart() const
{
    auto lb = InlineIterator::lastLineBoxFor(*this);
    if (!lb)
        return { };
    auto state = LineSelection::selectionState(*lb);
    if (state == RenderObject::HighlightState::Inside || state == RenderObject::HighlightState::Start)
        return { true, LineSelection::logicalBottom(*lb) };
    return { };
}
void RenderBlockFlow::clearInlineLayout() { m_lineLayout = nullptr; }
void RenderBlockFlow::setLineLayoutPathForSwift(LineLayoutPath p) { setLineLayoutPath(p); }
void RenderBlockFlow::deferAXRecomputeIsIgnoredForElement()
{
    if (CheckedPtr c = document().existingAXObjectCache())
        c->deferRecomputeIsIgnored(element());
}
bool RenderBlockFlow::inlineLayoutContainsElement(const RenderElement& e) const { return inlineLayout() && inlineLayout()->contains(e); }
void RenderBlockFlow::collectInlineLayoutOverflow()
{
    if (auto* il = inlineLayout())
        il->collectOverflow();
}
std::optional<LayoutRect> RenderBlockFlow::updateInlineLayoutOverflow() { return inlineLayout() ? inlineLayout()->updateOverflow() : std::nullopt; }
RenderBlockFlow::OptionalLayoutUnit RenderBlockFlow::inlineLayoutFirstLineBaseline() const { return inlineLayout() ? inlineLayout()->firstLineBaseline() : std::nullopt; }
RenderBlockFlow::OptionalLayoutUnit RenderBlockFlow::inlineLayoutLastLineBaseline() const { return inlineLayout() ? inlineLayout()->lastLineBaseline() : std::nullopt; }
int RenderBlockFlow::inlineLayoutLineCount() const { return inlineLayout() ? inlineLayout()->lineCount() : 0; }
LayoutUnit RenderBlockFlow::inlineLayoutContentLogicalHeight() const { return inlineLayout() ? inlineLayout()->contentLogicalHeight() : 0_lu; }
bool RenderBlockFlow::hasInlineIteratorBoxFor(const RenderBox& b) const { return static_cast<bool>(InlineIterator::boxFor(b)); }
RenderBlockFlow::FloatPair RenderBlockFlow::previousInlineLayoutContentTopAndBottomAsFloatPair() const
{
    auto [t, b] = *m_previousInlineLayoutContentTopAndBottomIncludingInkOverflow;
    return { t.toFloat(), b.toFloat() };
}
void RenderBlockFlow::setPreviousInlineLayoutContentTopAndBottom(LayoutUnit t, LayoutUnit b) { m_previousInlineLayoutContentTopAndBottomIncludingInkOverflow = std::pair { t, b }; }
void RenderBlockFlow::clearPreviousInlineLayoutContentTopAndBottom() { m_previousInlineLayoutContentTopAndBottomIncludingInkOverflow = { }; }
RenderBlockFlow::FloatPair RenderBlockFlow::computeInlineContentTopAndBottomFromLineBoxes() const
{
    auto first = InlineIterator::firstLineBoxFor(*this);
    auto last = InlineIterator::lastLineBoxFor(*this);
    if (!first)
        return { 0.f, 0.f };
    auto logicalTop = std::min(first->logicalTop(), first->contentLogicalTop());
    auto logicalBottom = std::max(last->logicalBottom(), last->contentLogicalBottom());
    if (!inlineLayout()->hasInkOverflow())
        return { logicalTop, logicalBottom };
    for (auto lineBox = first; lineBox; lineBox.traverseNext()) {
        logicalTop = std::min(logicalTop, lineBox->inkOverflowLogicalTop());
        logicalBottom = std::max(logicalBottom, lineBox->inkOverflowLogicalBottom());
    }
    return { logicalTop, logicalBottom };
}
void RenderBlockFlow::notifyInlineLayoutBoxContentWillChange(const RenderBox& b)
{
    if (auto* il = inlineLayout())
        il->boxContentWillChange(b);
}
void RenderBlockFlow::notifyAXTextRunsChangedIfEnabled(const RenderObject& o)
{
    if (CheckedPtr c = document().existingAXObjectCache())
        c->onTextRunsChanged(o);
}
void RenderBlockFlow::notifyAXLaidOutInlineContent()
{
    if (CheckedPtr c = document().existingAXObjectCache())
        c->onLaidOutInlineContent(*this);
}
RenderBlockFlow::OptionalLayoutUnit RenderBlockFlow::updateLegacyLineClampAfterInlineLayout()
{
    auto* state = view().frameView().layoutContext().layoutState();
    if (!state)
        return std::nullopt;
    auto legacyLineClamp = state->legacyLineClamp();
    if (!legacyLineClamp || isFloatingOrOutOfFlowPositioned())
        return std::nullopt;
    CheckedRef il = *inlineLayout();
    legacyLineClamp->currentLineCount += il->lineCount();
    if (legacyLineClamp->clampedRenderer) {
        state->setLegacyLineClamp(*legacyLineClamp);
        return std::nullopt;
    }
    auto clampedHeight = il->clampedContentLogicalHeight();
    if (!clampedHeight && legacyLineClamp->currentLineCount == legacyLineClamp->maximumLineCount)
        clampedHeight = LayoutUnit { il->contentLogicalHeight() };
    if (clampedHeight) {
        legacyLineClamp->clampedContentLogicalHeight = clampedHeight;
        legacyLineClamp->clampedRenderer = this;
        state->setLegacyLineClamp(*legacyLineClamp);
        return clampedHeight;
    }
    state->setLegacyLineClamp(*legacyLineClamp);
    return std::nullopt;
}
RenderBlockFlow::InlineLayoutRunResult RenderBlockFlow::runInlineLayout(LayoutUnit cw, MarginInfo marginInfo, bool forceFull)
{
    auto& il = ensureInlineLayout();
    il.updateFormattingContextGeometries(cw);
    auto rect = il.layout(marginInfo, forceFull ? LayoutIntegration::LineLayout::ForceFullLayout::Yes : LayoutIntegration::LineLayout::ForceFullLayout::No);
    return { marginInfo, rect.has_value(), rect.value_or(LayoutRect { }) };
}
RenderBlockFlow::LayoutUnitPair RenderBlockFlow::computeInlineLayoutIntrinsicWidthConstraints()
{
    auto [minW, maxW] = ensureInlineLayout().computeIntrinsicWidthConstraints();
    return { minW, maxW };
}

bool RenderBlockFlow::shouldTrimChildMargin(Style::MarginTrimSide marginTrimSide, const RenderBox& child) const
{
    return style().marginTrim().contains(marginTrimSide) && isChildEligibleForMarginTrim(marginTrimSide, child);
}

} // namespace WebCore
