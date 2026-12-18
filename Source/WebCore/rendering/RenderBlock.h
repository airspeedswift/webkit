/*
 * Copyright (C) 1999 Lars Knoll (knoll@kde.org)
 *           (C) 1999 Antti Koivisto (koivisto@kde.org)
 *           (C) 2007 David Smith (catfish.man@gmail.com)
 * Copyright (C) 2003, 2004, 2005, 2006, 2007, 2008, 2009, 2010 Apple Inc. All rights reserved.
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

#pragma once

#include <WebCore/GapRects.h>
#include <WebCore/RenderBox.h>
#include <WebCore/TextRun.h>
#include <memory>
#include <wtf/WeakListHashSet.h>

namespace WebCore {

class ConstPaintInfoView;
class LayoutScope;
class LogicalSelectionOffsetCaches;
class RelayoutScopeForScrollbarChange;
class RenderFlexibleBox;
class RenderText;
class ScrollbarUpdateScope;

struct PaintInfo;
struct RenderBlockRareData;

namespace Paint {
class BlockHitTester;
class BlockPainter;
}


enum CaretType { CursorCaret, DragCaret };
enum class RelayoutChildren : bool { No, Yes };
enum class FixedPositionObjectsOnly : bool { No, Yes };

enum TextRunFlag {
    DefaultTextRunFlags = 0,
    RespectDirection = 1 << 0,
    RespectDirectionOverride = 1 << 1
};

typedef unsigned TextRunFlags;

class RenderBlock : public RenderBox {
    WTF_MAKE_TZONE_ALLOCATED(RenderBlock);
    WTF_OVERRIDE_DELETE_FOR_CHECKED_PTR(RenderBlock);
    friend class RelayoutScopeForScrollbarChange;
    friend class Paint::BlockHitTester;
    friend class Paint::BlockPainter;
public:
    // FIXME: This is temporary to allow us to move code from RenderBlock into RenderBlockFlow that accesses member variables that we haven't moved out of
    // RenderBlock yet.
    friend class LayoutScope;
    friend class RenderBlockFlow;
    virtual ~RenderBlock();

    static bool isAnchorPositioned(const RenderBox&);
    static RenderBlock* inlineBoxBlockContainer(const RenderBoxModelObject&);
    std::optional<LayoutUnit> availableLogicalHeightForPercentageComputation() const final;

protected:
    RenderBlock(Type, Element&, UniqueRef<Style::ComputedStyle>&&, OptionSet<TypeFlag>, TypeSpecificFlags = { });
    RenderBlock(Type, Document&, UniqueRef<Style::ComputedStyle>&&, OptionSet<TypeFlag>, TypeSpecificFlags = { });

public:
    using LogicalBoxAxisSet = EnumSet<LogicalBoxAxis>;

    enum class SelfCollapsingHeightKind : uint8_t {
        ZeroOrAuto,
        NonZeroPercentageOrCalc,
        Other,
    };

    enum class FlexItemDefiniteHeightRule : uint8_t {
        Definite,
        Indefinite,
        CheckParentFlexContainer,
    };

    struct FirstLetterAndContainer {
        FirstLetterAndContainer() = default;
        FirstLetterAndContainer(RenderObject* firstLetter, RenderElement* container)
            : m_firstLetter(firstLetter)
            , m_container(container)
        {
        }
        RenderObject* firstLetter() const { return m_firstLetter.get(); }
        RenderElement* container() const { return m_container.get(); }
    private:
        CheckedPtr<RenderObject> m_firstLetter;
        CheckedPtr<RenderElement> m_container;
    };

    struct FragmentRange {
        FragmentRange() = default;
        FragmentRange(RenderObject* start, RenderObject* end)
            : m_start(start)
            , m_end(end)
        {
        }
        bool startEquals(FragmentRange other) const { return m_start == other.m_start; }
        bool endEquals(FragmentRange other) const { return m_end == other.m_end; }
    private:
        CheckedPtr<RenderObject> m_start;
        CheckedPtr<RenderObject> m_end;
    };

    struct LayoutStateInfo {
        bool hasLayoutState { false };
        bool isPaginated { false };
        bool rendererIsSelf { false };
        bool pageLogicalHeightChanged { false };
        bool needsBlockDirectionLocationSetBeforeLayout { false };
        LayoutUnit pageLogicalHeight;
        LayoutSize layoutOffset;
        LayoutSize pageOffset;
        LayoutSize lineGridOffset;
    };

    static PositionWithAffinity positionForPointRespectingEditingBoundariesSwift(RenderBlock&, RenderBox&, LayoutPoint, HitTestSource);

    // Shared Swift helpers used by RenderBlock.swift and RenderBlockFlow.swift.
    static bool isSkippedContentRootForLayout(const RenderBox&);
    static bool styleHasStaticPosition(const RenderObject&, bool isBlock, bool isHorizontal);
    LayoutStateInfo layoutStateInfo() const;
    LayoutUnit layoutStatePageLogicalOffsetForSelf(LayoutUnit);
    void addLayoutDeltaToContext(LayoutSize) const;
    static void setExcludedFromNormalLayoutForSwift(RenderObject& obj, bool v) { obj.setIsExcludedFromNormalLayout(v); }
    int verticalScrollbarWidthForSwift() const { return verticalScrollbarWidth(); }
    LayoutUnit containingBlockLogicalWidthForContentForSwift() const { return containingBlockLogicalWidthForContent(); }
    static UsedClear usedClearForBox(const RenderBox&);
    static UsedFloat usedFloatForBox(const RenderBox&);
    static bool styleMarginBeforeHasQuirk(const RenderBox&);
    static bool styleMarginAfterHasQuirk(const RenderBox&);

    String debugDescription() const override;

    virtual void layoutBlock(RelayoutChildren, LayoutUnit pageLogicalHeight = 0_lu);

    void addPercentHeightDescendant(RenderBox&);
    static void removePercentHeightDescendant(RenderBox&);
    NODELETE TrackedRendererListHashSet* percentHeightDescendants() const LIFETIME_BOUND;
    bool hasPercentHeightDescendants() const
    {
        const auto* renderers = percentHeightDescendants();
        return renderers && !renderers->computeIsEmpty();
    }
    NODELETE static bool hasPercentHeightContainerMap();
    static void clearPercentHeightDescendantsFrom(RenderBox&);

    bool isContainingBlockAncestorFor(RenderObject&) const;

    SWIFT_UNSAFE void setHasMarginBeforeQuirk(bool b) { setRenderBlockHasMarginBeforeQuirk(b); }
    SWIFT_UNSAFE void setHasMarginAfterQuirk(bool b) { setRenderBlockHasMarginAfterQuirk(b); }
    void setShouldForceRelayoutChildren(bool b) { setRenderBlockShouldForceRelayoutChildren(b); }

    bool hasMarginBeforeQuirk() const { return renderBlockHasMarginBeforeQuirk(); }
    bool hasMarginAfterQuirk() const { return renderBlockHasMarginAfterQuirk(); }
    bool hasBorderOrPaddingLogicalWidthChanged() const { return renderBlockShouldForceRelayoutChildren(); }

    NODELETE bool hasMarginBeforeQuirk(const RenderBox& child) const;
    NODELETE bool hasMarginAfterQuirk(const RenderBox& child) const;

    void markForPaginationRelayoutIfNeeded() override;
    
    // FIXME-BLOCKFLOW: Remove virtualizaion when all of the line layout code has been moved out of RenderBlock
    virtual bool containsFloats() const { return false; }

    inline LayoutUnit availableLogicalWidthForLine(LayoutUnit position, LayoutUnit logicalHeight) const;
    LayoutUnit logicalRightOffsetForLine(LayoutUnit position, LayoutUnit logicalHeight = 0_lu) const;
    LayoutUnit logicalLeftOffsetForLine(LayoutUnit position, LayoutUnit logicalHeight = 0_lu) const;
    inline LayoutUnit startOffsetForLine(LayoutUnit position, LayoutUnit logicalHeight) const;
    inline LayoutUnit endOffsetForLine(LayoutUnit position, LayoutUnit logicalHeight) const;

    LayoutUnit textIndentOffset() const;

    PositionWithAffinity positionForPoint(const LayoutPoint&, HitTestSource, const RenderFragmentContainer*) override;

    GapRects selectionGapRectsForRepaint(const RenderLayerModelObject* repaintContainer);
    LayoutRect logicalLeftSelectionGap(RenderBlock& rootBlock, const LayoutPoint& rootBlockPhysicalPosition, const LayoutSize& offsetFromRootBlock, RenderElement* selObj, LayoutUnit logicalLeft, LayoutUnit logicalTop, LayoutUnit logicalHeight, const LogicalSelectionOffsetCaches&, const PaintInfo*);
    LayoutRect logicalRightSelectionGap(RenderBlock& rootBlock, const LayoutPoint& rootBlockPhysicalPosition, const LayoutSize& offsetFromRootBlock, RenderElement* selObj, LayoutUnit logicalRight, LayoutUnit logicalTop, LayoutUnit logicalHeight, const LogicalSelectionOffsetCaches&, const PaintInfo*);
    NODELETE void getSelectionGapInfo(HighlightState, bool& leftGap, bool& rightGap);
    bool isSelectionRoot() const;

    NODELETE LayoutRect logicalRectToPhysicalRect(const LayoutPoint& physicalPosition, const LayoutRect& logicalRect) const;

    bool establishesIndependentFormattingContext() const;
    bool createsNewFormattingContext() const;

    static TextRun constructTextRun(StringView, const Style::ComputedStyle&,
        ExpansionBehavior = ExpansionBehavior::defaultBehavior(), TextRunFlags = DefaultTextRunFlags);
    static TextRun constructTextRun(const String&, const Style::ComputedStyle&,
        ExpansionBehavior = ExpansionBehavior::defaultBehavior(), TextRunFlags = DefaultTextRunFlags);
    static TextRun constructTextRun(const AtomString&, const Style::ComputedStyle&,
        ExpansionBehavior = ExpansionBehavior::defaultBehavior(), TextRunFlags = DefaultTextRunFlags);
    static TextRun constructTextRun(const RenderText&, const Style::ComputedStyle&,
        ExpansionBehavior = ExpansionBehavior::defaultBehavior());
    static TextRun constructTextRun(const RenderText&, unsigned offset, unsigned length, const Style::ComputedStyle&,
        ExpansionBehavior = ExpansionBehavior::defaultBehavior());
    static TextRun constructTextRun(std::span<const Latin1Character> characters, const Style::ComputedStyle&,
        ExpansionBehavior = ExpansionBehavior::defaultBehavior());
    static TextRun constructTextRun(std::span<const char16_t> characters, const Style::ComputedStyle&,
        ExpansionBehavior = ExpansionBehavior::defaultBehavior());

    NODELETE LayoutUnit paginationStrut() const;
    void setPaginationStrut(LayoutUnit);

    // The page logical offset is the object's offset from the top of the page in the page progression
    // direction (so an x-offset in vertical text and a y-offset for horizontal text).
    NODELETE LayoutUnit pageLogicalOffset() const;
    void setPageLogicalOffset(LayoutUnit);

    // Fieldset legends that are taller than the fieldset border add in intrinsic border
    // in order to ensure that content gets properly pushed down across all layout systems
    // (flexbox, block, etc.)
    NODELETE LayoutUnit intrinsicBorderForFieldset() const;
    void setIntrinsicBorderForFieldset(LayoutUnit);

    // Fieldset legends with a block-start margin shift the whole fieldset down rather than moving
    // the legend within the border, by adding that margin onto the fieldset's own margin-before.
    NODELETE LayoutUnit intrinsicMarginBeforeForFieldset() const;
    void setIntrinsicMarginBeforeForFieldset(LayoutUnit);

    RectEdges<LayoutUnit> borderWidths() const override;
    LayoutUnit borderTop() const override;
    LayoutUnit borderBottom() const override;
    LayoutUnit borderLeft() const override;
    LayoutUnit borderRight() const override;

    LayoutUnit borderBefore() const override;

    LayoutUnit marginBefore(WritingMode) const override;

    using RenderBox::adjustBorderBoxLogicalHeightForBoxSizing;
    using RenderBox::adjustContentBoxLogicalHeightForBoxSizing;
    LayoutUnit adjustBorderBoxLogicalHeightForBoxSizing(LayoutUnit height) const override;
    LayoutUnit adjustContentBoxLogicalHeightForBoxSizing(std::optional<LayoutUnit> height) const override;
    LayoutUnit adjustIntrinsicLogicalHeightForBoxSizing(LayoutUnit height) const override;
    
    // Accessors for logical width/height and margins in the containing block's block-flow direction.
    enum ApplyLayoutDeltaMode { ApplyLayoutDelta, DoNotApplyLayoutDelta };
    LayoutUnit logicalWidthForChild(const RenderBox& child) const { return isHorizontalWritingMode() ? child.borderBoxWidth() : child.borderBoxHeight(); }
    LayoutUnit logicalHeightForChild(const RenderBox& child) const { return isHorizontalWritingMode() ? child.borderBoxHeight() : child.borderBoxWidth(); }
    inline LayoutUnit logicalMarginBoxHeightForChild(const RenderBox& child) const;
    LayoutSize logicalSizeForChild(const RenderBox& child) const { return isHorizontalWritingMode() ? child.borderBoxSize() : child.borderBoxSize().transposedSize(); }
    LayoutUnit logicalTopForChild(const RenderBox& child) const { return isHorizontalWritingMode() ? child.y() : child.x(); }
    LayoutUnit logicalLeftForChild(const RenderBox& child) const { return isHorizontalWritingMode() ? child.x() : child.y(); }
    NODELETE void setLogicalLeftForChild(RenderBox& child, LayoutUnit logicalLeft, ApplyLayoutDeltaMode = DoNotApplyLayoutDelta);
    NODELETE void setLogicalTopForChild(RenderBox& child, LayoutUnit logicalTop, ApplyLayoutDeltaMode = DoNotApplyLayoutDelta);
    LayoutUnit marginBeforeForChild(const RenderBoxModelObject& child) const { return child.marginBefore(writingMode()); }
    LayoutUnit marginAfterForChild(const RenderBoxModelObject& child) const { return child.marginAfter(writingMode()); }
    LayoutUnit marginStartForChild(const RenderBoxModelObject& child) const { return child.marginStart(writingMode()); }
    LayoutUnit marginEndForChild(const RenderBoxModelObject& child) const { return child.marginEnd(writingMode()); }
    void setMarginBeforeForChild(RenderBox& child, LayoutUnit value) const { child.setMarginBefore(value, writingMode()); }
    void setMarginAfterForChild(RenderBox& child, LayoutUnit value) const { child.setMarginAfter(value, writingMode()); }
    LayoutUnit collapsedMarginBeforeForChild(const RenderBox& child) const;
    LayoutUnit collapsedMarginAfterForChild(const RenderBox& child) const;

    std::pair<RenderObject*, RenderElement*> firstLetterAndContainer(RenderObject* skipThisAsFirstLetter = nullptr);

    virtual void scrollbarsChanged(bool /*horizontalScrollbarChanged*/, bool /*verticalScrollbarChanged*/) { }

    LayoutUnit availableLogicalWidthForContent() const
    { 
        return std::max(0_lu, logicalRightOffsetForContent() - logicalLeftOffsetForContent());
    }
    LayoutUnit logicalLeftOffsetForContent() const;
    LayoutUnit logicalRightOffsetForContent() const;
    LayoutUnit startOffsetForContent() const;
    LayoutUnit endOffsetForContent() const;

    LayoutUnit logicalLeftSelectionOffset(RenderBlock& rootBlock, LayoutUnit position, const LogicalSelectionOffsetCaches&);
    LayoutUnit logicalRightSelectionOffset(RenderBlock& rootBlock, LayoutUnit position, const LogicalSelectionOffsetCaches&);

    bool canHaveChildren() const override { return true; }
    virtual bool canDropAnonymousBlockChild() const { return true; }

    NODELETE RenderFragmentedFlow* cachedEnclosingFragmentedFlow() const;
    void setCachedEnclosingFragmentedFlowNeedsUpdate();
    virtual bool cachedEnclosingFragmentedFlowNeedsUpdate() const;
    void resetEnclosingFragmentedFlowAndChildInfoIncludingDescendants(RenderFragmentedFlow* = nullptr) final;

    bool hasDefiniteLogicalHeightForPercentageResolutionFromStyle() const final;

    static String updateSecurityDiscCharacters(const Style::ComputedStyle&, String&&);

    virtual bool hasLineIfEmpty() const;

    void updateInFlowDescendantTransformsAfterLayout();

    virtual bool canPerformSimplifiedLayout() const;

    LayoutUnit offsetFromLogicalTopOfFirstPage() const override;
    RenderFragmentContainer* fragmentAtBlockOffset(LayoutUnit) const;

    void clearLayoutOverflow();

    // Adjust from painting offsets to the local coords of this renderer
    void offsetForContents(LayoutPoint&) const;

    enum FieldsetFindLegendOption { FieldsetIgnoreFloatingOrOutOfFlow, FieldsetIncludeFloatingOrOutOfFlow };
    RenderBox* findFieldsetLegend(FieldsetFindLegendOption = FieldsetIgnoreFloatingOrOutOfFlow) const;
    virtual void layoutExcludedChildren(RelayoutChildren);
    virtual std::pair<LayoutUnit, LayoutUnit> computeIntrinsicLogicalWidthsForFieldsetLegend() const;

    void adjustBorderBoxRectForPainting(LayoutRect&) override;
    LayoutRect paintRectToClipOutFromBorder(const LayoutRect&) override;

    Node* nodeForHitTest() const override;

    void layoutOutOfFlowBoxes(RelayoutChildren, FixedPositionObjectsOnly = FixedPositionObjectsOnly::No);

    void estimateFragmentRangeForBoxChild(const RenderBox&) const;
    bool updateFragmentRangeForBoxChild(const RenderBox&) const;

    static void relayoutRenderBlockForScrollbarChange(RenderBlock&);

    // Gives the query containers that a style-interleaved layout sized without laying out their content back their
    // layout bits, so the layout after style resolution lays them out.
    static void restoreLayoutBitsAfterInterleavedLayout();

protected:
    RenderFragmentedFlow* locateEnclosingFragmentedFlow() const override;
    bool establishesIndependentFormattingContextIgnoringDisplayType(const Style::ComputedStyle&) const;

    void layout() override;


    std::pair<LayoutUnit, LayoutUnit> intrinsicLogicalMarginStartAndEnd(const RenderBox&) const;
    inline LayoutUnit marginIntrinsicLogicalWidthForChild(const RenderBox&) const;

    void paint(PaintInfo&, const LayoutPoint&) override;
    void paintObject(PaintInfo&, const LayoutPoint&) override;

    bool nodeAtPoint(const HitTestRequest&, HitTestResult&, const HitTestLocation& locationInContainer, const LayoutPoint& accumulatedOffset, HitTestAction) override;

    std::pair<LayoutUnit, LayoutUnit> computeIntrinsicLogicalWidths() const override;
    std::pair<LayoutUnit, LayoutUnit> computeIntrinsicLogicalWidthContributions() override;
    std::optional<LayoutUnit> fixedLogicalWidthContribution(const Style::PreferredSize&) const;
    std::pair<LayoutUnit, LayoutUnit> logicalWidthContributionsForSize(const Style::PreferredSize&, LayoutUnit minContentLogicalWidth, LayoutUnit maxContentLogicalWidth) const;
    
    std::optional<LayoutUnit> firstLineBaseline() const override;
    std::optional<LayoutUnit> lastLineBaseline() const override;

    // Delay updating scrollbars until endAndCommitUpdateScrollInfoAfterLayoutTransaction() is called. These functions are used
    // when a flexbox is laying out its descendants. If multiple calls are made to beginUpdateScrollInfoAfterLayoutTransaction()
    // then endAndCommitUpdateScrollInfoAfterLayoutTransaction() will do nothing until it is called the same number of times.
    SWIFT_UNAVAILABLE_IN_SWIFT void beginUpdateScrollInfoAfterLayoutTransaction();
    SWIFT_UNAVAILABLE_IN_SWIFT void endAndCommitUpdateScrollInfoAfterLayoutTransaction();

    SWIFT_UNAVAILABLE_IN_SWIFT void removeFromUpdateScrollInfoAfterLayoutTransaction();

    std::optional<ScrollbarUpdateScope> updateScrollInfoAfterLayout();

    void styleWillChange(Style::Difference, const Style::ComputedStyle& newStyle) override;
    void styleDidChange(Style::Difference, const Style::ComputedStyle* oldStyle) override;

    bool simplifiedLayout();
    virtual void simplifiedNormalFlowLayout();

    bool childBoxIsUnsplittableForFragmentation(const RenderBox& child) const;

    static LayoutUnit layoutOverflowLogicalBottom(const RenderBlock&);

    virtual bool isPointInOverflowControl(HitTestResult&, const LayoutPoint& locationInContainer, const LayoutPoint& accumulatedOffset);

    virtual void computeInFlowOverflow(LayoutRect contentArea, OptionSet<ComputeOverflowOptions> = { });
    void addOverflowFromOutOfFlowBoxes();
    void addVisualOverflowFromTheme();

    void computeFragmentRangeForBoxChild(const RenderBox&) const;

    void updateBlockChildDirtyBitsBeforeLayout(RelayoutChildren, RenderBox&);

    void preparePaginationBeforeBlockLayout(RelayoutChildren&);

    std::pair<LayoutUnit, LayoutUnit> computeChildIntrinsicLogicalWidths(RenderBox&) const;

    RenderBlockRareData& ensureBlockRareData() LIFETIME_BOUND;
    NODELETE RenderBlockRareData* blockRareData() const LIFETIME_BOUND;
    bool recomputeLogicalWidth();

    LayoutSize intrinsicSize() const override;

    // Hit-tests a fieldset's legend, which is excluded from normal layout and placed in the border,
    // so it is positioned against the unscrolled offset rather than the scrolled content.

private:
    // FIXME-BLOCKFLOW: Remove virtualizaion when all callers have moved to RenderBlockFlow
    virtual LayoutUnit logicalRightFloatOffsetForLine(LayoutUnit, LayoutUnit fixedOffset, LayoutUnit) const { return fixedOffset; };
    // FIXME-BLOCKFLOW: Remove virtualizaion when all callers have moved to RenderBlockFlow
    virtual LayoutUnit logicalLeftFloatOffsetForLine(LayoutUnit, LayoutUnit fixedOffset, LayoutUnit) const { return fixedOffset; }
    LayoutUnit adjustLogicalRightOffsetForLine(LayoutUnit offsetFromFloats) const;
    LayoutUnit adjustLogicalLeftOffsetForLine(LayoutUnit offsetFromFloats) const;

    ASCIILiteral renderName() const override;

    bool isSelfCollapsingBlock() const override;
    virtual bool childrenPreventSelfCollapsing() const;

    void paintSelection(PaintInfo&, const LayoutPoint&);


    std::pair<LayoutUnit, LayoutUnit> computeBlockIntrinsicLogicalWidths() const;
    

    LayoutRect selectionRectForRepaint(const RenderLayerModelObject* repaintContainer, bool /*clipToVisibleContent*/) final
    {
        return selectionGapRectsForRepaint(repaintContainer);
    }
    bool shouldPaintSelectionGaps() const final;
    GapRects selectionGaps(RenderBlock& rootBlock, const LayoutPoint& rootBlockPhysicalPosition, const LayoutSize& offsetFromRootBlock,
        LayoutUnit& lastLogicalTop, LayoutUnit& lastLogicalLeft, LayoutUnit& lastLogicalRight, const LogicalSelectionOffsetCaches&, const PaintInfo* = 0);
    // FIXME-BLOCKFLOW: Remove virtualizaion when all callers have moved to RenderBlockFlow
    virtual GapRects inlineSelectionGaps(RenderBlock& rootBlock, const LayoutPoint& rootBlockPhysicalPosition, const LayoutSize& offsetFromRootBlock,
        LayoutUnit& lastLogicalTop, LayoutUnit& lastLogicalLeft, LayoutUnit& lastLogicalRight, const LogicalSelectionOffsetCaches&, const PaintInfo*);
    GapRects blockSelectionGaps(RenderBlock& rootBlock, const LayoutPoint& rootBlockPhysicalPosition, const LayoutSize& offsetFromRootBlock,
        LayoutUnit& lastLogicalTop, LayoutUnit& lastLogicalLeft, LayoutUnit& lastLogicalRight, const LogicalSelectionOffsetCaches&, const PaintInfo*);
    LayoutRect blockSelectionGap(RenderBlock& rootBlock, const LayoutPoint& rootBlockPhysicalPosition, const LayoutSize& offsetFromRootBlock,
        LayoutUnit lastLogicalTop, LayoutUnit lastLogicalLeft, LayoutUnit lastLogicalRight, LayoutUnit logicalBottom, const LogicalSelectionOffsetCaches&, const PaintInfo*);

    // FIXME-BLOCKFLOW: Remove virtualizaion when all callers have moved to RenderBlockFlow
    virtual void clipOutFloatingBoxes(RenderBlock&, const PaintInfo*, const LayoutPoint&, const LayoutSize&) { };

    virtual PositionWithAffinity positionForPointWithInlineChildren(const LayoutPoint&, HitTestSource);

    RenderFragmentedFlow* updateCachedEnclosingFragmentedFlow(RenderFragmentedFlow*) const;


    bool contentBoxLogicalWidthChanged(const Style::ComputedStyle&, const Style::ComputedStyle&);
    bool paddingBoxLogicalHeightChanged(const Style::ComputedStyle& oldStyle, const Style::ComputedStyle& newStyle);
    bool scrollbarWidthDidChange(const Style::ComputedStyle&, const Style::ComputedStyle&, ScrollbarOrientation);

    // FIXME: Remove Swift interop forwarders and helpers once C++ RAII scopes, inout parameters,
    // and non-copyable ComputedStyle references are directly expressible in Swift.
    LogicalBoxAxisSet sizesAffectedByScrollbarsForSubtreeRootSwift() const;
    bool canContainDescendantScrollbarChangesSwift() const;
    bool simplifiedLayoutBodySwift();
    void paintSelectionSwift(NOESCAPE ConstPaintInfoView, LayoutPoint);
    FirstLetterAndContainer firstLetterAndContainerSwift(RenderObject* skipThisAsFirstLetter);
    LayoutRect adjustBorderBoxRectForPaintingBody(LayoutRect);
    LayoutRect logicalRectToPhysicalRectBody(LayoutPoint, LayoutRect) const;
    PositionWithAffinity positionForPointBody(LayoutPoint, HitTestSource, const RenderFragmentContainer*);
    std::optional<LayoutUnit> fixedLogicalWidthContributionBody(Style::PreferredSize) const;
    std::pair<LayoutUnit, LayoutUnit> logicalWidthContributionsForSizeBody(Style::PreferredSize, LayoutUnit, LayoutUnit) const;
    LayoutRect paintRectToClipOutFromBorderBody(LayoutRect);

    bool isSubgridInEitherAxis() const;
    bool styleTextIndentIsPercentOrCalculated() const;
    bool establishesIndependentFormattingContextForOwnStyle() const;
    bool isComputingIntrinsicLogicalWidthForSelf() const;
    bool layoutContextHasSubtreeScrollbarChangesState() const;
    RenderBlock* layoutStateLineGridForSwift() const;
    void forEachOutOfFlowBoxForOverflow();
    bool forEachOutOfFlowBoxForLayout(RelayoutChildren, FixedPositionObjectsOnly);
    void addOverflowFromOutOfFlowBoxSwift(RenderBox&);
    void layoutOutOfFlowBoxSwift(RenderBox&, RelayoutChildren, FixedPositionObjectsOnly);
    bool parentIsGridLanes() const;
    static void setGridAreaContentSizeIfGrid(RenderBoxModelObject&, RenderBox&);
    static LayoutUnit computedInlineStaticDistance(const RenderBox&);
    static void captureAnchorScrollSnapshots(RenderBox&);
    static bool motionPathNeedsUpdateAfterContainingBlockLayout(const RenderBox&);
    bool isSelectionStartRootEditableElement() const;
    PositionWithAffinity createBoundaryPositionForChild(const RenderObject&, bool isAfter) const;
    static PositionWithAffinity positionForPointWithoutFragment(RenderBox& box, LayoutPoint point, HitTestSource source) { return box.positionForPoint(point, source, nullptr); }
    void setOutOfFlowChildNeedsLayoutBitForSwift(bool v) { setOutOfFlowChildNeedsLayoutBit(v); }
    void addOverflowFromInFlowChildrenForSwift(OptionSet<ComputeOverflowOptions> options) { addOverflowFromInFlowChildren(options); }
    void addOverflowWithRendererOffsetForSwift(RenderBox& child, LayoutSize offset) { addOverflowWithRendererOffset(child, offset); }
    int caretMinOffsetForSwift() const { return caretMinOffset(); }
    int caretMaxOffsetForSwift() const { return caretMaxOffset(); }
    std::optional<LayoutUnit> computeLogicalWidthFromAspectRatioForSwift() const { return computeLogicalWidthFromAspectRatio(); }
    std::pair<LayoutUnit, LayoutUnit> applyAutomaticContentBasedMinimumSizeForSwift(LayoutUnit minW, LayoutUnit maxW) const { applyAutomaticContentBasedMinimumSize(minW, maxW); return { minW, maxW }; }
    bool skipContainingBlockForPercentHeightCalculationForSwift(const RenderBlock& cb, bool isPerpendicular) const { return skipContainingBlockForPercentHeightCalculation(cb, isPerpendicular); }
    LayoutUnit adjustPreferredHeightForBoxSizing(Style::PreferredSize, LayoutUnit, std::optional<LayoutUnit>) const;
    static bool isFlexContainerHorizontalFlowForSwift(const RenderFlexibleBox&);
    std::optional<LayoutUnit> tryPositiveOrZeroFixedLogicalWidth(Style::PreferredSize) const;
    void callSimplifiedNormalFlowLayout() { simplifiedNormalFlowLayout(); }
    bool callChildrenPreventSelfCollapsing() const { return childrenPreventSelfCollapsing(); }
    void callComputeInFlowOverflow(LayoutRect contentArea, OptionSet<ComputeOverflowOptions> options) { computeInFlowOverflow(contentArea, options); }
    LayoutUnit callBorderLeft() const { return borderLeft(); }
    LayoutUnit callBorderTop() const { return borderTop(); }
    LayoutUnit callBorderRight() const { return borderRight(); }
    LayoutUnit callBorderBottom() const { return borderBottom(); }
    LayoutUnit callBorderBefore() const { return borderBefore(); }
    bool callShouldPaintSelectionGaps() const { return shouldPaintSelectionGaps(); }
    std::pair<LayoutUnit, LayoutUnit> callComputeIntrinsicLogicalWidthsForFieldsetLegend() const { return computeIntrinsicLogicalWidthsForFieldsetLegend(); }
    std::pair<LayoutUnit, LayoutUnit> callComputeIntrinsicLogicalWidths() const { return computeIntrinsicLogicalWidths(); }
    void callRenderElementResetEnclosingFragmentedFlowAndChildInfoIncludingDescendants(RenderFragmentedFlow* flow) { RenderElement::resetEnclosingFragmentedFlowAndChildInfoIncludingDescendants(flow); }
    PositionWithAffinity renderBoxPositionForPoint(LayoutPoint point, HitTestSource source, const RenderFragmentContainer* fragment) { return RenderBox::positionForPoint(point, source, fragment); }
    RectEdges<LayoutUnit> renderBoxBorderWidthsForSwift() const { return RenderBox::borderWidths(); }
    LayoutUnit renderBoxBorderTopForSwift() const { return RenderBox::borderTop(); }
    LayoutUnit renderBoxBorderLeftForSwift() const { return RenderBox::borderLeft(); }
    LayoutUnit renderBoxBorderBottomForSwift() const { return RenderBox::borderBottom(); }
    LayoutUnit renderBoxBorderRightForSwift() const { return RenderBox::borderRight(); }
    LayoutUnit renderBoxBorderBeforeForSwift() const { return RenderBox::borderBefore(); }
    void ensureOverflowForSwift() { ensureOverflow(); }
    FloatPoint originToContainerPointWithTransforms(const RenderLayerModelObject* container) const { return localToContainerPoint({ }, container, MapCoordinatesMode::UseTransforms); }
    LayoutUnit renderBoxMarginBefore(WritingMode mode) const { return RenderBox::marginBefore(mode); }
    bool styleLogicalMinHeightIsPositiveForSelfCollapsing() const;
    SelfCollapsingHeightKind styleLogicalHeightSelfCollapsingKind() const;
    bool styleLogicalWidthAffectedByInlineScrollbar() const;
    LayoutUnit evaluateStyleTextIndent(LayoutUnit) const;
    float primaryFontMaxCharWidth() const;
    std::optional<LayoutUnit> tryFixedLogicalHeightZoomed() const;
    std::pair<LayoutUnit, LayoutUnit> fitContentFunctionContentLogicalWidthContributionForSize(Style::PreferredSize, LayoutUnit, LayoutUnit) const;
    LayoutUnit resolveCalcSizeLogicalWidthForPreferredSize(Style::PreferredSize, LayoutUnit) const;
    std::pair<LayoutUnit, LayoutUnit> childIntrinsicLogicalWidthsInFlexCrossSizeScope(RenderBox&) const;
    std::pair<LayoutUnit, LayoutUnit> childUsedIntrinsicMarginStartAndEnd(const RenderBox&) const;
    FlexItemDefiniteHeightRule flexItemDefiniteHeightRule() const;
    std::optional<LayoutUnit> blockSizeFromAspectRatioForOwnStyle() const;
    LayoutSize themeControlIntrinsicSize() const;
    FloatRect adjustRepaintRectForTheme(FloatRect) const;
    void setOverflowLayoutRectAndContentArea(LayoutRect, LayoutRect);
    void addContentOverflowToRenderOverflow(LayoutRect);
    LayoutRect renderOverflowContentArea() const;
    GapRects runSelectionGapsWithRootCacheForRepaint(LayoutPoint);
    LayoutRect runSelectionGapsWithRootCacheForPaint(LayoutPoint, NOESCAPE ConstPaintInfoView);
    static FragmentRange fragmentRangeForBox(const RenderFragmentedFlow&, const RenderBox&);

private:
    // Used to store state between styleWillChange and styleDidChange
    static bool s_canPropagateFloatIntoSibling;

    // Swift retains, releases and receives one as it does a RenderObject.
} DERIVED_CLASS_SWIFT_SHARED_REFERENCE(.incrementCheckedPtrCount, .decrementCheckedPtrCount) SWIFT_PRIVATE_FILEID("WebCore/RenderBlock.swift");

NODELETE LayoutUnit blockDirectionOffset(RenderBlock& rootBlock, const LayoutSize& offsetFromRootBlock);
NODELETE LayoutUnit inlineDirectionOffset(RenderBlock& rootBlock, const LayoutSize& offsetFromRootBlock);
PositionWithAffinity positionForPointRespectingEditingBoundaries(RenderBlock&, RenderBox&, const LayoutPoint&, HitTestSource);

} // namespace WebCore

SPECIALIZE_TYPE_TRAITS_RENDER_OBJECT(RenderBlock, isRenderBlock())
