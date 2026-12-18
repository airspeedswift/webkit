/*
 * Copyright (C) 1999 Lars Knoll (knoll@kde.org)
 *           (C) 1999 Antti Koivisto (koivisto@kde.org)
 *           (C) 2005 Allan Sandfeld Jensen (kde@carewolf.com)
 * Copyright (C) 2005-2025 Samuel Weinig (sam@webkit.org)
 * Copyright (C) 2005-2025 Apple Inc. All rights reserved.
 * Copyright (C) 2015-2019 Google Inc. All rights reserved.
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
 *
 */

#include "config.h"
#include "RenderBox.h"

#include "AnchorPositionEvaluator.h"
#include "BackgroundPainter.h"
#include "BorderPainter.h"
#include "BorderShape.h"
#include "ContainerNodeInlines.h"
#include "CSSFilter.h"
#include "CSSFontSelector.h"
#include "Document.h"
#include "EditingInlines.h"
#include "EventHandler.h"
#include "FlexFormattingUtils.h"
#include "FloatQuad.h"
#include "FloatRoundedRect.h"
#include "FloatingObjects.h"
#include "FontBaseline.h"
#include "GraphicsContext.h"
#include "HTMLBodyElement.h"
#include "HTMLButtonElement.h"
#include "HTMLFieldSetElement.h"
#include "HTMLFrameOwnerElement.h"
#include "HTMLHtmlElement.h"
#include "HTMLImageElement.h"
#include "HTMLInputElement.h"
#include "HTMLLegendElement.h"
#include "HTMLNames.h"
#include "HTMLSelectElement.h"
#include "HTMLTableElement.h"
#include "HTMLTextAreaElement.h"
#include "HitTestResult.h"
#include "InlineIteratorBoxInlines.h"
#include "InlineIteratorInlineBox.h"
#include "InlineIteratorLineBox.h"
#include "InlineRunAndOffset.h"
#include "LayoutIntegrationLineLayout.h"
#include "LegacyRenderSVGResourceClipper.h"
#include "LineClampUpdater.h"
#include "LocalFrame.h"
#include "LocalFrameViewInlines.h"
#include "Page.h"
#include "PaintInfo.h"
#include "PositionedLayoutConstraints.h"
#include "RenderBlockFlowInlines.h"
#include "RenderBlockInlines.h"
#include "RenderBoxFragmentInfo.h"
#include "RenderBoxInlines.h"
#include "RenderChildIterator.h"
#include "RenderCoreSwiftViews.h"
#include "RenderDeprecatedFlexibleBox.h"
#include "RenderElementInlines.h"
#include "RenderElementStyleInlines.h"
#include "RenderFlexibleBox.h"
#include "RenderFragmentContainer.h"
#include "RenderGeometryMap.h"
#include "RenderGrid.h"
#include "RenderImage.h"
#include "RenderIterator.h"
#include "RenderLayerCompositor.h"
#include "RenderLayerInlines.h"
#include "RenderLayerScrollableArea.h"
#include "RenderLayoutState.h"
#include "RenderListItem.h"
#include "RenderMathMLBlock.h"
#include "RenderMultiColumnFlow.h"
#include "RenderObjectInlines.h"
#include "RenderSVGResourceClipper.h"
#include "RenderTableCellInlines.h"
#include "RenderTableCell.h"
#include "RenderTheme.h"
#include "RenderView.h"
#include "ResizeObserverSize.h"
#include "SVGClipPathElement.h"
#include "SVGElementTypeHelpers.h"
#include "ScrollAnimator.h"
#include "ScrollbarTheme.h"
#include "ScrollbarsController.h"
#include "Settings.h"
#include "StyleBackgroundImageSizing.h"
#include "StyleBoxShadow.h"
#include "StyleComputedStyle+GettersInlines.h"
#include "StyleComputedStyle+InitialInlines.h"
#include "StylePrimitiveNumericTypes+Evaluation.h"
#include "StylePrimitiveNumericTypes+EvaluationMinimum.h"
#include "StyleSelfAlignmentData.h"
#include "StyleSizing.h"
#include "StyleTransformResolver.h"
#include "TransformOperationData.h"
#include "TransformState.h"
#include <algorithm>
#include <math.h>
#include <wtf/Assertions.h>
#include <wtf/RuntimeApplicationChecks.h>
#include <wtf/ScopedLambda.h>
#include <wtf/SetForScope.h>
#include <wtf/StackStats.h>
#include <wtf/TZoneMallocInlines.h>

#if ENABLE(SPATIAL_PORTAL)
#include "ElementAncestorIteratorInlines.h"
#include "HTMLModelElement.h"
#include "SpatialPortalController.h"
#include "StylePortalTransform.h"
#include "TypedElementDescendantIteratorInlines.h"
#endif

#if ENABLE(SMART_IMAGE_RESIZER)
#include <WebKitAdditions/RenderBoxAdditions.cpp>
#endif

namespace WebCore {

WTF_MAKE_TZONE_ALLOCATED_IMPL(RenderBox);

struct SameSizeAsRenderBox : public RenderBoxModelObject {
    virtual ~SameSizeAsRenderBox() = default;
    LayoutRect borderBoxRectInContainer;
    LayoutBoxExtent marginBox;
    LayoutUnit preferredLogicalWidths[2];
    void* pointers[2];
};

static_assert(sizeof(RenderBox) == sizeof(SameSizeAsRenderBox), "RenderBox should stay small");

using namespace HTMLNames;

struct RenderBoxOverridingSizes {
    WTF_MAKE_TZONE_ALLOCATED_INLINE(RenderBoxOverridingSizes);
public:
    std::optional<LayoutUnit> borderBoxLogicalWidth;
    std::optional<LayoutUnit> borderBoxLogicalHeight;
    std::optional<Style::PreferredSize> logicalWidthForFlexBasisComputation;
    std::optional<Style::PreferredSize> logicalHeightForFlexBasisComputation;
    // FIXME: We should store these based on physical direction.
    std::optional<RenderBox::GridAreaSize> gridAreaContentLogicalWidth;
    std::optional<RenderBox::GridAreaSize> gridAreaContentLogicalHeight;
};

// Size of border belt for autoscroll. When mouse pointer in border belt,
// autoscroll is started.
bool RenderBox::s_hadNonVisibleOverflow = false;

#if ASSERT_ENABLED
static bool canHaveBoxInfoInFragment(auto& renderer)
{
    return !renderer.isFloating()
        && !renderer.isBlockLevelReplacedOrAtomicInline()
        && !renderer.isInline()
        && !renderer.isRenderTableCell()
        && renderer.isRenderBlock()
        && !renderer.isRenderSVGBlock();
}
#endif

RenderBox::RenderBox(Type type, Element& element, UniqueRef<Style::ComputedStyle>&& style, OptionSet<TypeFlag> flags, TypeSpecificFlags typeSpecificFlags)
    : RenderBoxModelObject(type, element, WTF::move(style), flags | TypeFlag::IsBox, typeSpecificFlags)
{
    ASSERT(isRenderBox());
}

RenderBox::RenderBox(Type type, Document& document, UniqueRef<Style::ComputedStyle>&& style, OptionSet<TypeFlag> flags, TypeSpecificFlags typeSpecificFlags)
    : RenderBoxModelObject(type, document, WTF::move(style), flags | TypeFlag::IsBox, typeSpecificFlags)
{
    ASSERT(isRenderBox());
}

// Do not add any code in below destructor. Add it to willBeDestroyed() instead.
RenderBox::~RenderBox() = default;

void RenderBox::willBeDestroyed()
{
    willBeDestroyedBody();
}

RenderFragmentContainer* RenderBox::clampToStartAndEndFragments(RenderFragmentContainer* fragment) const
{
    CheckedPtr fragmentedFlow = enclosingFragmentedFlow();

    ASSERT(isRenderView() || (fragment && fragmentedFlow));
    if (isRenderView())
        return fragment;

    RenderFragmentContainer* startFragment = nullptr;
    RenderFragmentContainer* endFragment = nullptr;
    if (!fragmentedFlow->getFragmentRangeForBox(*this, startFragment, endFragment))
        return fragment;

    if (fragment->logicalTopForFragmentedFlowContent() < startFragment->logicalTopForFragmentedFlowContent())
        return startFragment;
    if (fragment->logicalTopForFragmentedFlowContent() > endFragment->logicalTopForFragmentedFlowContent())
        return endFragment;

    return fragment;
}

void RenderBox::styleWillChange(Style::Difference diff, const Style::ComputedStyle& newStyle)
{
    const Style::ComputedStyle* oldStyle = hasInitializedStyle() ? &style() : nullptr;
    StyleWillChangeInfo info;
    if (oldStyle) {
        info.hasOldStyle = true;
        info.oldHadEntirelyFixedBackground = Style::hasEntirelyFixedBackground(oldStyle->backgroundLayers());
        info.positionChanged = oldStyle->position() != newStyle.position();
        info.oldPositionWasStatic = oldStyle->position() == PositionType::Static;
        info.oldHadOutOfFlowPosition = oldStyle->hasOutOfFlowPosition();
        info.oldHadScrollSnapAlign = !oldStyle->scrollSnapAlign().isNone();
        info.oldHadSizeContainment = oldStyle->containerType().hasSizeContainment();
        info.oldHadScrollState = oldStyle->containerType().hasScrollState();
        info.oldHadPositionTryFallbacks = !oldStyle->positionTryFallbacks().isNone();
        info.anchorPositionedChanged = Style::AnchorPositionEvaluator::isAnchorPositioned(newStyle) != Style::AnchorPositionEvaluator::isAnchorPositioned(*oldStyle);
    }
    info.newHasEntirelyFixedBackground = Style::hasEntirelyFixedBackground(newStyle.backgroundLayers());
    info.newHasOutOfFlowPosition = newStyle.hasOutOfFlowPosition();
    info.newHasScrollSnapAlign = !newStyle.scrollSnapAlign().isNone();
    info.newHasSizeContainment = newStyle.containerType().hasSizeContainment();
    info.newHasScrollState = newStyle.containerType().hasScrollState();
    info.newHasPositionTryFallbacks = !newStyle.positionTryFallbacks().isNone();
    styleWillChangeSwift(diff, info);
    RenderBoxModelObject::styleWillChange(diff, newStyle);
}

#if ENABLE(SPATIAL_PORTAL)
static bool isNestedInsideSpatialPortal(const Element& element)
{
    for (Ref ancestor : ancestorsOfType<Element>(element)) {
        if (ancestor->establishesSpatialPortal())
            return true;
    }
    return false;
}

static PortalActionKind portalActionKind(PortalActionType portalAction)
{
    switch (portalAction) {
    case PortalActionType::None:
        return PortalActionKind::None;
    case PortalActionType::Orbit:
        return PortalActionKind::Orbit;
    }
    RELEASE_ASSERT_NOT_REACHED();
}

// `portal-action: orbit` requires `auto` to be part of the `portal-transform`.
static PortalActionKind usedPortalActionKind(PortalActionKind portalAction, const Style::PortalTransform& portalTransform)
{
    if (!portalTransform.hasAuto())
        return PortalActionKind::None;
    return portalAction;
}

static void pushSpatialPortalProperties(Element& element, const RenderBox& box)
{
    auto& style = box.style();
    if (CheckedPtr controller = element.spatialPortalController()) {
        controller->updatePortalTransform(box);
        controller->setPortalAction(usedPortalActionKind(portalActionKind(style.portalAction()), style.portalTransform()));
    }
}

#if ENABLE(MODEL_ELEMENT_ENVIRONMENT_MAP)
static void notifyEnvironmentMapStyleDidChange(Element& element)
{
    if (CheckedPtr controller = element.spatialPortalController())
        controller->environmentMapStyleDidChange();
}
#endif

static void updateSpatialPortalController(Element& element)
{
    bool hadController = element.establishesSpatialPortal();

    CheckedPtr box = dynamicDowncast<RenderBox>(element.renderer());
    if (box && box->style().spatial() == SpatialType::Portal && !isNestedInsideSpatialPortal(element))
        element.ensureSpatialPortalController();
    else
        element.clearSpatialPortalController();

    if (box && hadController != element.establishesSpatialPortal()) {
        pushSpatialPortalProperties(element, *box);
#if ENABLE(MODEL_ELEMENT_ENVIRONMENT_MAP)
        notifyEnvironmentMapStyleDidChange(element);
#endif

        if (CheckedPtr layer = box->layer()) {
            layer->setNeedsCompositingConfigurationUpdate();
            layer->setDescendantsNeedCompositingRequirementsTraversal();
        }
    }
}

static void spatialPortalStyleDidChange(Element& element)
{
    updateSpatialPortalController(element);

    for (Ref descendant : descendantsOfType<Element>(element)) {
        if (CheckedPtr box = dynamicDowncast<RenderBox>(descendant->renderer()); box && box->style().spatial() == SpatialType::Portal)
            updateSpatialPortalController(descendant);
    }

    for (Ref model : descendantsOfType<HTMLModelElement>(element))
        model->spatialPortalContextDidChange();
}
#endif

static bool hasEquivalentGridPositioningStyle(const Style::ComputedStyle& a, const Style::ComputedStyle& b)
{
    return a.gridItemColumnStart() == b.gridItemColumnStart()
        && a.gridItemColumnEnd() == b.gridItemColumnEnd()
        && a.gridItemRowStart() == b.gridItemRowStart()
        && a.gridItemRowEnd() == b.gridItemRowEnd()
        && a.order() == b.order();
}

void RenderBox::styleDidChange(Style::Difference diff, const Style::ComputedStyle* oldStyle)
{
    RenderBoxModelObject::styleDidChange(diff, oldStyle);

    const Style::ComputedStyle& newStyle = style();
#if ENABLE(SMART_IMAGE_RESIZER)
    if (imageResizerNeedsUpdateDueToStyleChange(oldStyle, newStyle))
        view().setSmartImageResizerNeedsUpdate();
#endif

    StyleDidChangeInfo info;
    info.newHasShapeOutside = !newStyle.shapeOutside().isNone();
    info.newHasOutOfFlowPosition = newStyle.hasOutOfFlowPosition();
    info.newIsAnchorPositioned = Style::AnchorPositionEvaluator::isAnchorPositioned(newStyle);
    if (oldStyle) {
        info.hasOldStyle = true;
        info.marginBeforeChanged = oldStyle->marginBefore() != newStyle.marginBefore();
        info.writingModeHorizontalChanged = oldStyle->writingMode().isHorizontal() != newStyle.writingMode().isHorizontal();
        info.oldUsedZoom = oldStyle->usedZoom();
        info.verticalScrollbarOnLeftChanged = oldStyle->shouldPlaceVerticalScrollbarOnLeft() != newStyle.shouldPlaceVerticalScrollbarOnLeft();
        info.scrollbarWidthChanged = oldStyle->scrollbarWidth() != newStyle.scrollbarWidth();
        info.scrollbarColorChanged = oldStyle->scrollbarColor() != newStyle.scrollbarColor();
        info.oldHadShapeOutside = !oldStyle->shapeOutside().isNone();
        info.shapeOutsideChanged = newStyle.shapeOutside() != oldStyle->shapeOutside();
        info.skipGridItemPlacement = (oldStyle->hasOutOfFlowPosition() && newStyle.hasOutOfFlowPosition())
            || hasEquivalentGridPositioningStyle(newStyle, *oldStyle);
        info.oldHadOutOfFlowPosition = oldStyle->hasOutOfFlowPosition();
        info.oldWasAnchorPositioned = Style::AnchorPositionEvaluator::isAnchorPositioned(*oldStyle);
        info.overflowVisibleChanged = oldStyle->isOverflowVisible() != newStyle.isOverflowVisible();
    } else
        info.shapeOutsideChanged = info.newHasShapeOutside;

    styleDidChangeSwift(diff, info);

#if ENABLE(DARK_MODE_CSS)
    if (layer() && oldStyle && oldStyle->colorScheme() != newStyle.colorScheme()) {
        if (CheckedPtr scrollableArea = layer()->scrollableArea())
            scrollableArea->invalidateScrollbars();
    }
#endif

    if ((isDocumentElementRenderer() || isBody()) && diff != Style::DifferenceResult::Equal)
        view().compositor().rootOrBodyStyleChanged(*this, oldStyle);

#if ENABLE(SPATIAL_PORTAL)
    if (RefPtr element = this->element()) {
        auto oldSpatial = oldStyle ? oldStyle->spatial() : SpatialType::None;
        if (oldSpatial != newStyle.spatial())
            spatialPortalStyleDidChange(*element);

        if (newStyle.spatial() == SpatialType::Portal) {
            pushSpatialPortalProperties(*element, *this);
#if ENABLE(MODEL_ELEMENT_ENVIRONMENT_MAP)
            if (!oldStyle || oldStyle->environmentMap() != newStyle.environmentMap())
                notifyEnvironmentMapStyleDidChange(*element);
#endif
        }
    }
#endif
}

void RenderBox::updateGridPositionAfterStyleChange(const Style::ComputedStyle& style, const Style::ComputedStyle* oldStyle)
{
    bool skipPlacement = oldStyle && ((oldStyle->hasOutOfFlowPosition() && style.hasOutOfFlowPosition())
        || hasEquivalentGridPositioningStyle(style, *oldStyle));
    updateGridPositionAfterStyleChangeSwift(oldStyle != nullptr, skipPlacement);
}

void RenderBox::updateShapeOutsideInfoAfterStyleChange(const Style::ComputedStyle& style, const Style::ComputedStyle* oldStyle, Style::Difference diff)
{
    bool isNone = style.shapeOutside().isNone();
    bool changed = oldStyle ? (style.shapeOutside() != oldStyle->shapeOutside()) : !isNone;
    updateShapeOutsideInfoAfterStyleChangeSwift(isNone, changed, diff);
}

bool RenderBox::computeHasTransformRelatedProperty(const Style::ComputedStyle& styleToUse) const
{
    return computeHasTransformRelatedPropertySwift(styleToUse.hasTransformRelatedProperty(), styleToUse.backfaceVisibility() == BackfaceVisibility::Hidden);
}

void RenderBox::layout()
{
    StackStats::LayoutCheckPoint layoutCheckPoint;
    ASSERT(needsLayout());

    RenderObject* child = firstChild();
    if (!child) {
        clearNeedsLayout();
        return;
    }

    LayoutStateMaintainer statePusher(*this, locationOffset(), writingMode().isBlockFlipped());
    while (child) {
        if (child->needsLayout())
            downcast<RenderElement>(*child).layout();
        ASSERT(!child->needsLayout());
        child = child->nextSibling();
    }
    invalidateBackgroundObscurationStatus();
    clearNeedsLayout();
}

void RenderBox::setScrollLeft(int newLeft, const ScrollPositionChangeOptions& options)
{
    setScrollLeftSwift(newLeft, options);
}

void RenderBox::setScrollTop(int newTop, const ScrollPositionChangeOptions& options)
{
    setScrollTopSwift(newTop, options);
}

void RenderBox::setScrollPosition(const ScrollPosition& position, const ScrollPositionChangeOptions& options)
{
    setScrollPositionSwift(position, options);
}

Vector<FloatRect> RenderBox::localBorderBoxRects() const
{
    return { FloatRect { { }, borderBoxSize() } };
}

void RenderBox::absoluteQuads(Vector<FloatQuad>& quads, bool* wasFixed) const
{
    if (CheckedPtr fragmentedFlow = enclosingFragmentedFlow(); fragmentedFlow && fragmentedFlow->absoluteQuadsForBox(quads, wasFixed, *this))
        return;

    RenderBoxModelObject::absoluteQuads(quads, wasFixed);
}

void RenderBox::applyTransform(TransformationMatrix& t, const Style::ComputedStyle& style, const FloatRect& boundingBox, OptionSet<Style::TransformResolverOption> options) const
{
    Style::TransformResolver::applyTransform(t, style, TransformOperationData(boundingBox, this), options);
}

void RenderBox::constrainLogicalMinMaxSizesByAspectRatio(LayoutUnit& computedMinSize, LayoutUnit& computedMaxSize, LayoutUnit computedSize, MinimumSizeIsAutomaticContentBased minimumSizeType, ConstrainDimension dimension) const
{
    std::tie(computedMinSize, computedMaxSize) = constrainLogicalMinMaxSizesByAspectRatioBody(computedMinSize, computedMaxSize, computedSize, minimumSizeType == MinimumSizeIsAutomaticContentBased::Yes, dimension == ConstrainDimension::Width);
}

IntRect absoluteInteractionBounds(const RenderObject& renderer)
{
    return RenderBox::absoluteInteractionBoundsSwift(&renderer);
}

#if ENABLE(CSS_TAP_HIGHLIGHT_COLOR)
Color tapHighlightColor(const RenderObject& renderer)
{
    return renderer.style().tapHighlightColorResolvingCurrentColor();
}
#endif

ScrollbarWidth scrollbarWidth(const RenderObject& renderer)
{
    return Style::toPlatform(renderer.style().scrollbarWidth());
}

LayoutRect RenderBox::outlineBoundsForRepaint(const RenderLayerModelObject* repaintContainer, const RenderGeometryMap* geometryMap) const
{
    return outlineBoundsForRepaintSwift(repaintContainer, geometryMap != nullptr, geometryMap ? geometryMap->handleForSwift() : 0);
}

bool RenderBox::scrollLayer(ScrollDirection direction, ScrollGranularity granularity, unsigned stepCount, Element** stopElement)
{
    auto result = scrollLayerSwift(direction, granularity, stepCount, stopElement != nullptr);
    if (stopElement && result.updatedStopElement)
        *stopElement = result.stopElement;
    return result.scrolled;
}

bool RenderBox::scroll(ScrollDirection direction, ScrollGranularity granularity, unsigned stepCount, Element** stopElement, RenderBox* startBox, const IntPoint& wheelEventAbsolutePoint)
{
    auto result = scrollSwift(direction, granularity, stepCount, stopElement != nullptr, stopElement ? *stopElement : nullptr, startBox, wheelEventAbsolutePoint);
    if (result.shouldDelegateToContainingBlock) {
        auto* containingBlock = this->containingBlock();
        if (containingBlock && containingBlock->isInlineBox())
            containingBlock = containingBlock->containingBlock();
        if (containingBlock && !is<RenderView>(*containingBlock))
            return containingBlock->scroll(direction, granularity, stepCount, stopElement, startBox, wheelEventAbsolutePoint);
        return false;
    }
    if (stopElement && result.updatedStopElement)
        *stopElement = result.stopElement;
    return result.scrolled;
}

bool RenderBox::logicalScroll(ScrollLogicalDirection direction, ScrollGranularity granularity, unsigned stepCount, Element** stopElement)
{
    auto result = logicalScrollSwift(direction, granularity, stepCount, stopElement != nullptr, stopElement ? *stopElement : nullptr);
    if (result.shouldDelegateToContainingBlock) {
        auto* containingBlock = this->containingBlock();
        if (containingBlock && containingBlock->isInlineBox())
            containingBlock = containingBlock->containingBlock();
        if (containingBlock && !is<RenderView>(*containingBlock))
            return containingBlock->logicalScroll(direction, granularity, stepCount, stopElement);
        return false;
    }
    if (stopElement && result.updatedStopElement)
        *stopElement = result.stopElement;
    return result.scrolled;
}

RenderBox* RenderBox::findAutoscrollable(RenderObject* renderer)
{
    return findAutoscrollableSwift(renderer).value;
}

void RenderBox::autoscroll(const IntPoint& position)
{
    autoscrollSwift(position);
}

IntSize RenderBox::calculateAutoscrollDirection(const IntPoint& windowPoint) const
{
    return calculateAutoscrollDirectionSwift(windowPoint);
}

void RenderBox::panScroll(const IntPoint& source)
{
    panScrollSwift(source);
}

bool RenderBox::applyCachedClipAndScrollPosition(RepaintRects& rects, const RenderLayerModelObject* container, const VisibleRectContext& context) const
{
    if (!context.scrollContainerClipRectAdjuster) {
        auto result = applyCachedClipAndScrollPositionBody(rects, container, context.options.toRaw(), false);
        rects = result.value;
        return result.hasValue;
    }
    auto* previous = swapActiveVisibleRectContext(&context);
    auto result = applyCachedClipAndScrollPositionBody(rects, container, context.options.toRaw(), true);
    swapActiveVisibleRectContext(previous);
    rects = result.value;
    return result.hasValue;
}

void RenderBox::computeIntrinsicLogicalWidthContributionsIfNeeded()
{
    if (!hasInvalidContentLogicalWidths())
        return;

    SetLayoutNeededForbiddenScope layoutForbiddenScope(*this);
    auto intrinsicWidthComputationScope = IntrinsicLogicalWidthComputationScope { view().frameView().layoutContext(), *this };
    auto [minContentLogicalWidth, maxContentLogicalWidth] = computeIntrinsicLogicalWidthContributions();

    // A RenderReplaced transfers sizes through its natural aspect ratio itself.
    if (!isRenderReplaced() && !style().logicalWidth().isFixed() && shouldComputeLogicalHeightFromAspectRatio())
        applyTransferredMinMaxSizesFromAspectRatio(minContentLogicalWidth, maxContentLogicalWidth);

    auto borderAndPadding = borderAndPaddingLogicalWidth();
    m_minContentLogicalWidthContribution = minContentLogicalWidth + borderAndPadding;
    m_maxContentLogicalWidthContribution = maxContentLogicalWidth + borderAndPadding;
    clearContentLogicalWidthsInvalidation();
}

std::pair<LayoutUnit, LayoutUnit> RenderBox::intrinsicLogicalWidthContributionsIgnoringMinMax() const
{
    const_cast<RenderBox&>(*this).computeIntrinsicLogicalWidthContributionsIfNeeded();
    return { m_minContentLogicalWidthContribution, m_maxContentLogicalWidthContribution };
}

RenderBoxOverridingSizes& RenderBox::ensureOverridingSizes()
{
    if (!m_overridingSizes)
        lazyInitialize(m_overridingSizes, makeUnique<RenderBoxOverridingSizes>());
    return *m_overridingSizes;
}

void RenderBox::setOverridingBorderBoxLogicalHeight(LayoutUnit height)
{
    ensureOverridingSizes().borderBoxLogicalHeight = height;
}

void RenderBox::setOverridingBorderBoxLogicalWidth(LayoutUnit width)
{
    ensureOverridingSizes().borderBoxLogicalWidth = width;
}

void RenderBox::clearOverridingBorderBoxLogicalHeight()
{
    if (m_overridingSizes)
        m_overridingSizes->borderBoxLogicalHeight = std::nullopt;
}

void RenderBox::clearOverridingBorderBoxLogicalWidth()
{
    if (m_overridingSizes)
        m_overridingSizes->borderBoxLogicalWidth = std::nullopt;
}

void RenderBox::clearOverridingSize()
{
    clearOverridingBorderBoxLogicalHeight();
    clearOverridingBorderBoxLogicalWidth();
}

std::optional<LayoutUnit> RenderBox::overridingBorderBoxLogicalWidth() const
{
    return m_overridingSizes ? m_overridingSizes->borderBoxLogicalWidth : std::nullopt;
}

std::optional<LayoutUnit> RenderBox::overridingBorderBoxLogicalHeight() const
{
    return m_overridingSizes ? m_overridingSizes->borderBoxLogicalHeight : std::nullopt;
}

std::optional<RenderBox::GridAreaSize> RenderBox::gridAreaContentWidth(WritingMode writingMode) const
{
    if (writingMode.isHorizontal())
        return gridAreaContentLogicalWidth();
    return gridAreaContentLogicalHeight();
}

std::optional<RenderBox::GridAreaSize> RenderBox::gridAreaContentHeight(WritingMode writingMode) const
{
    if (writingMode.isHorizontal())
        return gridAreaContentLogicalHeight();
    return gridAreaContentLogicalWidth();
}

std::optional<RenderBox::GridAreaSize> RenderBox::gridAreaContentLogicalWidth() const
{
    return m_overridingSizes ? m_overridingSizes->gridAreaContentLogicalWidth : std::nullopt;
}

std::optional<RenderBox::GridAreaSize> RenderBox::gridAreaContentLogicalHeight() const
{
    return m_overridingSizes ? m_overridingSizes->gridAreaContentLogicalHeight : std::nullopt;
}

void RenderBox::setGridAreaContentLogicalWidth(GridAreaSize logicalWidth)
{
    ensureOverridingSizes().gridAreaContentLogicalWidth = logicalWidth;
}

void RenderBox::setGridAreaContentLogicalHeight(GridAreaSize logicalHeight)
{
    ensureOverridingSizes().gridAreaContentLogicalHeight = logicalHeight;
}

void RenderBox::clearGridAreaContentSize()
{
    if (!m_overridingSizes)
        return;
    m_overridingSizes->gridAreaContentLogicalWidth = std::nullopt;
    m_overridingSizes->gridAreaContentLogicalHeight = std::nullopt;
}

void RenderBox::clearGridAreaContentLogicalHeight()
{
    if (m_overridingSizes)
        m_overridingSizes->gridAreaContentLogicalHeight = std::nullopt;
}

std::optional<Style::PreferredSize> RenderBox::overridingLogicalHeightForFlexBasisComputation() const
{
    return m_overridingSizes ? m_overridingSizes->logicalHeightForFlexBasisComputation : std::nullopt;
}

void RenderBox::setOverridingBorderBoxLogicalHeightForFlexBasisComputation(const Style::PreferredSize& logicalHeight)
{
    ensureOverridingSizes().logicalHeightForFlexBasisComputation = logicalHeight;
}

void RenderBox::clearOverridingLogicalHeightForFlexBasisComputation()
{
    if (m_overridingSizes)
        m_overridingSizes->logicalHeightForFlexBasisComputation = std::nullopt;
}

std::optional<Style::PreferredSize> RenderBox::overridingLogicalWidthForFlexBasisComputation() const
{
    return m_overridingSizes ? m_overridingSizes->logicalWidthForFlexBasisComputation : std::nullopt;
}

void RenderBox::setOverridingBorderBoxLogicalWidthForFlexBasisComputation(const Style::PreferredSize& logicalWidth)
{
    ensureOverridingSizes().logicalWidthForFlexBasisComputation = logicalWidth;
}

void RenderBox::clearOverridingLogicalWidthForFlexBasisComputation()
{
    if (m_overridingSizes)
        m_overridingSizes->logicalWidthForFlexBasisComputation = std::nullopt;
}

bool RenderBox::hitTestVisualOverflow(const HitTestLocation& hitTestLocation, const LayoutPoint& accumulatedOffset) const
{
    if (isRenderView())
        return true;
    return hitTestVisualOverflowBody(HitTestLocationView { hitTestLocation }, accumulatedOffset);
}

bool RenderBox::hitTestClipPath(const HitTestLocation& hitTestLocation, const LayoutPoint& accumulatedOffset) const
{
    if (!hasClipPath())
        return true;
    return hitTestClipPathBody(HitTestLocationView { hitTestLocation }, accumulatedOffset);
}

bool RenderBox::hitTestBorderRadius(const HitTestLocation& hitTestLocation, const LayoutPoint& accumulatedOffset) const
{
    if (isRenderView() || !usedStyle().hasBorderRadius())
        return true;
    return hitTestBorderRadiusBody(HitTestLocationView { hitTestLocation }, accumulatedOffset);
}

bool RenderBox::nodeAtPoint(const HitTestRequest& request, HitTestResult& result, const HitTestLocation& locationInContainer, const LayoutPoint& accumulatedOffset, HitTestAction action)
{
    return nodeAtPointBody(request, HitTestResultView { result }, HitTestLocationView { locationInContainer }, accumulatedOffset, action);
}

// --------------------- painting stuff -------------------------------

ControlPart* RenderBox::ensureControlPart()
{
    auto& rareData = ensureRareData();
    auto type = style().usedAppearance();

    // Some form-controls may change because of zooming without recreating
    // a new renderer (e.g Menulist <-> MenulistButton).
    if (!rareData.controlPart || type != rareData.controlPart->type())
        rareData.controlPart = theme().createControlPart(*this);

    return rareData.controlPart.get();
}

ControlPart* RenderBox::ensureControlPartForRenderer()
{
    return theme().canCreateControlPartForRenderer(*this) ? ensureControlPart() : nullptr;
}

ControlPart* RenderBox::ensureControlPartForBorderOnly()
{
    return theme().canCreateControlPartForBorderOnly(*this) ? ensureControlPart() : nullptr;
}

ControlPart* RenderBox::ensureControlPartForDecorations()
{
    return theme().canCreateControlPartForDecorations(*this) ? ensureControlPart() : nullptr;
}

bool RenderBox::getBackgroundPaintedExtent(const LayoutPoint& paintOffset, LayoutRect& paintedExtent) const
{
    auto result = getBackgroundPaintedExtentSwift(paintOffset);
    paintedExtent = result.paintedExtent;
    return result.isLocal;
}

bool RenderBox::backgroundIsKnownToBeOpaqueInRect(const LayoutRect& localRect) const
{
    return backgroundIsKnownToBeOpaqueInRectBody(localRect);
}

bool RenderBox::foregroundIsKnownToBeOpaqueInRect(const LayoutRect& localRect, unsigned maxDepthToTest) const
{
    return foregroundIsKnownToBeOpaqueInRectSwift(localRect, maxDepthToTest);
}

bool RenderBox::computeBackgroundIsKnownToBeObscured(const LayoutPoint& paintOffset)
{
    return computeBackgroundIsKnownToBeObscuredSwift(paintOffset);
}

LayoutRect RenderBox::maskClipRect(const LayoutPoint& paintOffset)
{
    return maskClipRectSwift(paintOffset);
}

void RenderBox::incrementVisuallyNonEmptyPixelCountIfNeeded(const IntSize& size)
{
    incrementVisuallyNonEmptyPixelCountIfNeededSwift(size);
}

static const Style::Image* s_currentChangedImage = nullptr;

void RenderBox::imageChanged(const Style::Image& image, const IntRect*)
{
    SetForScope scope(s_currentChangedImage, &image);
    imageChangedSwift();
}

void RenderBox::clipToPaddingBoxShape(GraphicsContext& context, const LayoutPoint& accumulatedOffset, float deviceScaleFactor) const
{
    clipToPaddingBoxShapeSwift(LentGraphicsContext { context }, accumulatedOffset, deviceScaleFactor);
}

void RenderBox::clipToContentBoxShape(GraphicsContext& context, const LayoutPoint& accumulatedOffset, float deviceScaleFactor) const
{
    clipToContentBoxShapeSwift(LentGraphicsContext { context }, accumulatedOffset, deviceScaleFactor);
}

bool RenderBox::pushContentsClip(PaintInfo& paintInfo, const LayoutPoint& accumulatedOffset)
{
    return pushContentsClipSwift(PaintInfoView { paintInfo }, accumulatedOffset);
}

void RenderBox::popContentsClip(PaintInfo& paintInfo, PaintPhase originalPhase, const LayoutPoint& accumulatedOffset)
{
    popContentsClipSwift(PaintInfoView { paintInfo }, originalPhase, accumulatedOffset);
}

LayoutRect RenderBox::clipRect(const LayoutPoint& location) const
{
    return clipRectSwift(location);
}

LayoutRect RenderBox::overflowClipRect(const LayoutPoint& location, OverlayScrollbarSizeRelevancy relevancy, PaintPhase phase) const
{
    return overflowClipRectBody(location, relevancy, phase);
}

LayoutUnit RenderBox::paddingBoxLogicalWidth() const
{
    return paddingBoxLogicalWidthBody();
}

LayoutUnit RenderBox::paddingBoxLogicalHeight() const
{
    return paddingBoxLogicalHeightBody();
}

bool RenderBox::canBeProgramaticallyScrolled() const
{
    return canBeProgramaticallyScrolledBody();
}

std::optional<double> RenderBox::preferredAspectRatio() const
{
    return preferredAspectRatioBody();
}

FloatSize RenderBox::styleAspectRatioLogicalSize() const
{
    return FloatSize::narrowPrecision(style().aspectRatioLogicalWidth().value, style().aspectRatioLogicalHeight().value);
}

bool RenderBox::hasRelativeLogicalHeight() const
{
    return hasRelativeLogicalHeightBody();
}

LayoutOptionalOutsets RenderBox::allowedLayoutOverflow() const
{
    return allowedLayoutOverflowBody();
}

LayoutUnit RenderBox::adjustIntrinsicLogicalHeightForBoxSizing(LayoutUnit height) const
{
    return adjustIntrinsicLogicalHeightForBoxSizingBody(height);
}

std::optional<LayoutRect> RenderBox::blockEndClipRectForSwift(const RenderElement& paintingRoot) const
{
    return LineClampUpdater::blockEndClipRect(*this, paintingRoot);
}

bool RenderBox::isSkippedContentRootForSwift() const
{
    return isSkippedContentRoot(*this);
}

void RenderBox::mapAbsoluteToLocalPoint(OptionSet<MapCoordinatesMode> mode, TransformState& transformState) const
{
    runMapAbsoluteToLocalPoint(mode, transformState);
}

LayoutSize RenderBox::offsetFromContainer(const RenderElement& container, const LayoutPoint& point, bool* offsetDependsOnPoint) const
{
    auto baseOffset = RenderBoxModelObject::offsetFromContainer(container, point, offsetDependsOnPoint);
    return offsetFromContainerSwift(baseOffset, &container);
}

void RenderBox::repaintDuringLayoutIfMoved(const LayoutRect& oldRect)
{
    repaintDuringLayoutIfMovedSwift(oldRect);
}

void RenderBox::computeLogicalWidth(LogicalExtentComputedValues& computedValues) const
{
    computedValues = computeLogicalWidthSwift();
}

LayoutUnit RenderBox::fillAvailableMeasure(LayoutUnit availableLogicalWidth, LayoutUnit& marginStart, LayoutUnit& marginEnd) const
{
    auto result = fillAvailableMeasureBody(availableLogicalWidth);
    marginStart = result.marginStart;
    marginEnd = result.marginEnd;
    return result.width;
}

void RenderBox::computeInlineDirectionMargins(const RenderBoxModelObject& containingBlock, LayoutUnit containerWidth, std::optional<LayoutUnit> availableSpaceAdjustedWithFloats, LayoutUnit childWidth, LayoutUnit& marginStart, LayoutUnit& marginEnd) const
{
    auto margins = computeInlineDirectionMarginsSwift(&containingBlock, containerWidth, availableSpaceAdjustedWithFloats, childWidth);
    marginStart = margins.first;
    marginEnd = margins.second;
}

RenderBoxFragmentInfo* RenderBox::renderBoxFragmentInfo(RenderFragmentContainer* fragment, RenderBoxFragmentInfoFlags cacheFlag) const
{
    if (!fragment)
        return nullptr;
    RenderBoxFragmentInfo* boxInfo = fragment->renderBoxFragmentInfo(*this);
    if (boxInfo && cacheFlag == RenderBoxFragmentInfoFlags::CacheRenderBoxFragmentInfo)
        return boxInfo;
    return nullptr;
}

LayoutUnit RenderBox::computeIntrinsicLogicalHeight()
{
    auto orthogonalIntrinsicContributionLayoutScope = OrthogonalIntrinsicContributionLayoutScope { view().frameView().layoutContext(), *this };
    return computeIntrinsicLogicalHeightBody();
}

std::pair<LayoutUnit, LayoutUnit> RenderBox::computeIntrinsicLogicalWidthContributions()
{
    ASSERT(hasInvalidContentLogicalWidths());
    return { };
}

void RenderBox::constrainIntrinsicLogicalWidthContributionsByMinMax(LayoutUnit& minContentLogicalWidthContribution, LayoutUnit& maxContentLogicalWidthContribution) const
{
    auto result = constrainIntrinsicLogicalWidthContributionsByMinMaxSwift(minContentLogicalWidthContribution, maxContentLogicalWidthContribution);
    minContentLogicalWidthContribution = result.first;
    maxContentLogicalWidthContribution = result.second;
}

void RenderBox::computeBlockDirectionMargins(const RenderBoxModelObject& containingBlock, LayoutUnit& marginBefore, LayoutUnit& marginAfter) const
{
    auto margins = computeBlockDirectionMarginsSwift(&containingBlock);
    marginBefore = margins.first;
    marginAfter = margins.second;
}

void RenderBox::computeOutOfFlowPositionedLogicalWidth(LogicalExtentComputedValues& computedValues) const
{
    ASSERT(isOutOfFlowPositioned());
    if (CheckedPtr replaced = dynamicDowncast<RenderReplaced>(this))
        return replaced->computeReplacedOutOfFlowPositionedLogicalWidth(computedValues);
    computedValues = runWithPositionedLayoutConstraints(LogicalBoxAxis::Inline, computedValues);
}

void RenderBox::computeOutOfFlowPositionedLogicalHeight(LogicalExtentComputedValues& computedValues) const
{
    ASSERT(isOutOfFlowPositioned());
    if (CheckedPtr replaced = dynamicDowncast<RenderReplaced>(this))
        return replaced->computeReplacedOutOfFlowPositionedLogicalHeight(computedValues);
    computedValues = runWithPositionedLayoutConstraints(LogicalBoxAxis::Block, computedValues);
}

PositionWithAffinity RenderBox::positionForPoint(const LayoutPoint& point, HitTestSource source, const RenderFragmentContainer* fragment)
{
    return positionForPointBody(point, source, fragment);
}

void RenderBox::addOverflowFromFloatBox(const FloatingObject& floatBox)
{
    addOverflowFromFloatBoxSwift(FloatingObjectView { floatBox });
}

RenderOverflow& RenderBox::ensureOverflow()
{
    if (!m_overflow)
        m_overflow = makeUnique<RenderOverflow>(blockStartRelativePaddingBoxRect(), borderBoxRect(), blockStartRelativeContentBoxRect());

    return *m_overflow;
}

void RenderBox::blockStartRelativeToPhysical(LayoutRect& rect) const
{
    rect = blockStartRelativeToPhysicalLayoutRectSwift(rect);
}

void RenderBox::blockStartRelativeToPhysical(FloatRect& rect) const
{
    rect = blockStartRelativeToPhysicalFloatRectSwift(rect);
}

void RenderBox::blockStartRelativeToPhysical(RepaintRects& rects) const
{
    rects = blockStartRelativeToPhysicalRepaintRectsSwift(rects);
}

void RenderBox::applyAutomaticContentBasedMinimumSize(LayoutUnit& minLogicalWidth, LayoutUnit& maxLogicalWidth) const
{
    std::tie(minLogicalWidth, maxLogicalWidth) = applyAutomaticContentBasedMinimumSizeBody(minLogicalWidth, maxLogicalWidth);
}

void RenderBox::applyTransferredMinMaxSizesFromAspectRatio(LayoutUnit& minContentLogicalWidth, LayoutUnit& maxContentLogicalWidth) const
{
    std::tie(minContentLogicalWidth, maxContentLogicalWidth) = applyTransferredMinMaxSizesFromAspectRatioBody(minContentLogicalWidth, maxContentLogicalWidth);
}

LayoutBoxExtent RenderBox::scrollPaddingForViewportRect(const LayoutRect& viewportRect)
{
    return Style::extentForRect(style().scrollPaddingBox(), viewportRect, style().usedZoomForLength());
}

using ShapeOutsideInfoMap = SingleThreadWeakHashMap<const RenderBox, std::unique_ptr<ShapeOutsideInfo>>;
NODELETE static ShapeOutsideInfoMap& shapeOutsideInfoMap()
{
    static NeverDestroyed<ShapeOutsideInfoMap> staticInfoMap;
    return staticInfoMap;
}

ShapeOutsideInfo* RenderBox::shapeOutsideInfo() const
{
    if (!renderBoxHasShapeOutsideInfo())
        return nullptr;

    if (!ShapeOutsideInfo::isEnabledFor(*this))
        return nullptr;

    return shapeOutsideInfoMap().get(*this);
}

ShapeOutsideInfo& RenderBox::ensureShapeOutsideInfo()
{
    setRenderBoxHasShapeOutsideInfo(true);
    return *shapeOutsideInfoMap().ensure(*this, [&] {
        return makeUnique<ShapeOutsideInfo>(*this);
    }).iterator->value;
}

void RenderBox::removeShapeOutsideInfo()
{
    if (!renderBoxHasShapeOutsideInfo())
        return;

    setRenderBoxHasShapeOutsideInfo(false);
    shapeOutsideInfoMap().remove(*this);
    if (layoutBox().shape())
        layoutBox().setShape({ });
}

bool RenderBox::fixedElementLaysOutRelativeToFrame(const LocalFrameView& frameView) const
{
    return fixedElementLaysOutRelativeToFrameSwift(&frameView);
}

LayoutBoxExtent RenderBox::boxShadowOutsetExtent() const
{
    return Style::shadowOutsetExtent(style().boxShadow(), style().usedZoomForLength());
}

int RenderBox::evaluatedReflectionOffset(LayoutUnit referenceLength) const
{
    return Style::evaluate<int>(style().boxReflect().tryReflection()->offset, referenceLength, style().usedZoomForLength());
}

bool RenderBox::borderShapeIntersectsHitTestLocation(LayoutRect borderRect, NOESCAPE HitTestLocationView hitTestLocation) const
{
    return BorderShape::shapeForBorderRect(usedStyle(), borderRect).shapeIntersectsHitTestLocation(*hitTestLocation, style().deviceScaleFactor());
}

bool RenderBox::basicShapeClipPathContainsPoint(LayoutPoint localPoint) const
{
    auto clipPath = style().clipPath().tryBasicShape();
    if (!clipPath)
        return false;
    return Style::path(clipPath->shape(), referenceBoxRect(clipPath->referenceBox()), style().usedZoomForLength()).contains(localPoint, Style::windRule(clipPath->shape()));
}

bool RenderBox::referenceClipPathHitsPoint(LayoutPoint localPoint) const
{
    auto clipPath = style().clipPath().tryReference();
    if (!clipPath)
        return true;
    RefPtr element = protect(document())->getElementById(clipPath->fragment());
    if (!is<SVGClipPathElement>(element) || !element->renderer())
        return true;
    if (CheckedPtr clipper = dynamicDowncast<RenderSVGResourceClipper>(element->renderer()))
        return clipper->hitTestClipContent(FloatRect { borderBoxRect() }, localPoint);
    if (CheckedPtr clipper = dynamicDowncast<LegacyRenderSVGResourceClipper>(element->renderer()))
        return clipper->hitTestClipContent(FloatRect { borderBoxRect() }, FloatPoint { localPoint });
    return true;
}

bool RenderBox::hitTestChildAtPoint(RenderObject& child, HitTestRequest request, NOESCAPE HitTestResultView result, NOESCAPE HitTestLocationView locationInContainer, LayoutPoint adjustedLocation, HitTestAction action)
{
    return child.nodeAtPoint(request, *result, *locationInContainer, adjustedLocation, action);
}

void RenderBox::updateHitTestResultAtPoint(NOESCAPE HitTestResultView result, LayoutPoint localPoint) const
{
    updateHitTestResult(*result, localPoint);
}

bool RenderBox::addHitTestResultNode(NOESCAPE HitTestResultView result, HitTestRequest request, NOESCAPE HitTestLocationView locationInContainer, LayoutPoint localPoint, LayoutRect boundsRect) const
{
    updateHitTestResult(*result, localPoint);
    return (*result).addNodeToListBasedTestResult(protect(nodeForHitTest()).get(), request, *locationInContainer, boundsRect) == HitTestProgress::Stop;
}

bool RenderBox::nodeAtPointInRenderBoxModelObject(HitTestRequest request, NOESCAPE HitTestResultView result, NOESCAPE HitTestLocationView locationInContainer, LayoutPoint accumulatedOffset, HitTestAction action)
{
    return RenderBoxModelObject::nodeAtPoint(request, *result, *locationInContainer, accumulatedOffset, action);
}

bool RenderBox::isPercentHeightResolveDisabled() const
{
    return view().frameView().layoutContext().isPercentHeightResolveDisabledFor(*this);
}

LayoutUnit RenderBox::computeIntrinsicSizingKeywordWidthInScope(Style::PreferredSize logicalWidth, LayoutUnit availableWidth, LayoutUnit borderAndPadding) const
{
    IntrinsicLogicalWidthComputationScope scope { view().frameView().layoutContext(), *this };
    return computeSizingKeywordLogicalWidthUsing(logicalWidth, availableWidth, borderAndPadding);
}

LayoutUnit RenderBox::computeIntrinsicSizingKeywordWidthInScope(Style::MinimumSize logicalWidth, LayoutUnit availableWidth, LayoutUnit borderAndPadding) const
{
    IntrinsicLogicalWidthComputationScope scope { view().frameView().layoutContext(), *this };
    return computeSizingKeywordLogicalWidthUsing(logicalWidth, availableWidth, borderAndPadding);
}

LayoutUnit RenderBox::computeIntrinsicSizingKeywordWidthInScope(Style::MaximumSize logicalWidth, LayoutUnit availableWidth, LayoutUnit borderAndPadding) const
{
    IntrinsicLogicalWidthComputationScope scope { view().frameView().layoutContext(), *this };
    return computeSizingKeywordLogicalWidthUsing(logicalWidth, availableWidth, borderAndPadding);
}

LayoutUnit RenderBox::computeIntrinsicSizingKeywordWidthInScope(Style::FlexBasis logicalWidth, LayoutUnit availableWidth, LayoutUnit borderAndPadding) const
{
    IntrinsicLogicalWidthComputationScope scope { view().frameView().layoutContext(), *this };
    return computeSizingKeywordLogicalWidthUsing(logicalWidth, availableWidth, borderAndPadding);
}

RenderBox::LayoutUnitPair RenderBox::computeIntrinsicLogicalWidthsInScope() const
{
    IntrinsicLogicalWidthComputationScope scope { protect(view().frameView().layoutContext()), *this };
    return computeIntrinsicLogicalWidths();
}

RenderBox::LayoutUnitPair RenderBox::usedBlockDirectionMarginsForContainingBlockWidth() const
{
    return {
        usedStyle().marginBefore(ReferenceSize::ContainingBlockLogicalWidth).value_or(0_lu),
        usedStyle().marginAfter(ReferenceSize::ContainingBlockLogicalWidth).value_or(0_lu)
    };
}

bool RenderBox::isNonMockIOSTheme()
{
#if PLATFORM(IOS_FAMILY)
    return !ScrollbarTheme::theme().isMockTheme();
#else
    return false;
#endif
}

Style::MinimumSize RenderBox::minContentMinimumSize()
{
    return CSS::Keyword::MinContent { };
}

Style::MinimumSize RenderBox::fixedMinimumSize(float value)
{
    return Style::MinimumSize::Fixed { value };
}

Style::PreferredSize RenderBox::hundredPercentPreferredSize()
{
    return Style::PreferredSize::Percentage { 100 };
}

bool RenderBox::hasExplicitBlockJustifySelf(const RenderBlockFlow& blockContainer) const
{
    return !style().justifySelf().resolve(&blockContainer.style()).isNormalStretchOrLegacy();
}

float RenderBox::firstLineUsedLineHeight() const
{
    return firstLineStyle().usedLineHeight();
}

const RenderReplaced* RenderBox::asRenderReplaced(const RenderObject& renderer)
{
    return dynamicDowncast<RenderReplaced>(&renderer);
}

Style::PreferredSize RenderBox::stylePreferredSize(bool isLogical, bool isWidth) const
{
    if (isLogical)
        return isWidth ? style().logicalWidth() : style().logicalHeight();
    return isWidth ? style().width() : style().height();
}

Style::MinimumSize RenderBox::styleMinimumSize(bool isLogical, bool isWidth) const
{
    if (isLogical)
        return isWidth ? style().logicalMinWidth() : style().logicalMinHeight();
    return isWidth ? style().minWidth() : style().minHeight();
}

Style::MaximumSize RenderBox::styleMaximumSize(bool isLogical, bool isWidth) const
{
    if (isLogical)
        return isWidth ? style().logicalMaxWidth() : style().logicalMaxHeight();
    return isWidth ? style().maxWidth() : style().maxHeight();
}

Style::ZoomFactor RenderBox::styleUsedZoomForLength() const
{
    return style().usedZoomForLength();
}

LayoutUnit RenderBox::resolveNonnegativeLengthZoom(NonnegativeLength length, Style::ZoomFactor zoom)
{
    return LayoutUnit { length.resolveZoom(zoom) };
}

bool RenderBox::arePreferredSizesEqual(Style::PreferredSize a, Style::PreferredSize b)
{
    return a == b;
}

uint8_t RenderBox::boxElementFlags() const
{
    RefPtr el = element();
    if (!el)
        return 0;
    return (el->hasEditableStyle() ? 1 : 0)
        | (isAnyOf<HTMLInputElement, HTMLSelectElement, HTMLButtonElement, HTMLTextAreaElement, HTMLLegendElement>(el.get()) ? 2 : 0)
        | ((is<HTMLFormControlElement>(el) && !is<HTMLFieldSetElement>(el)) ? 4 : 0)
        | (is<HTMLTableElement>(el) ? 8 : 0);
}

Style::ScrollbarGutter RenderBox::styleScrollbarGutter() const
{
    return style().scrollbarGutter();
}

LayoutBoxExtent RenderBox::styleBorderImageOutsets() const
{
    return style().borderImageOutsets(style().deviceScaleFactor());
}

std::optional<ReflectionDirection> RenderBox::styleReflectionDirection() const
{
    if (auto reflection = style().boxReflect().tryReflection())
        return reflection->direction;
    return std::nullopt;
}

uint8_t RenderBox::styleClipPathKind() const
{
    if (style().clipPath().isBasicShape())
        return 1;
    if (style().clipPath().isReference())
        return 2;
    return 0;
}

Style::ContainIntrinsicSize RenderBox::styleContainIntrinsicSize(bool isWidth) const
{
    return isWidth ? style().containIntrinsicWidth() : style().containIntrinsicHeight();
}

RenderBox::OptionalLayoutUnit RenderBox::styleContainIntrinsicLength(bool isWidth) const
{
    auto length = isWidth ? style().containIntrinsicWidth().tryLength() : style().containIntrinsicHeight().tryLength();
    if (!length)
        return std::nullopt;
    return LayoutUnit { length->resolveZoom(style().usedZoomForLength()) };
}

uint8_t RenderBox::elementLayoutFlags(const RenderElement& element)
{
    const auto& s = element.style();
    auto display = s.display();
    auto dir = s.marqueeDirection();
    return ((display == Style::DisplayType::BlockFlow || display == Style::DisplayType::InlineFlowRoot) ? 1 : 0)
        | (s.logicalWidth().isFixed() ? 2 : 0)
        | ((dir == MarqueeDirection::Auto || dir == MarqueeDirection::Forward || dir == MarqueeDirection::Backward || dir == MarqueeDirection::Left || dir == MarqueeDirection::Right) ? 4 : 0)
        | (s.flexWrap().isMultiline() ? 8 : 0)
        | ((s.boxOrient() == BoxOrient::Vertical && s.boxAlign() == BoxAlignment::Stretch) ? 16 : 0)
        | ((s.boxOrient() == BoxOrient::Horizontal || s.boxAlign() != BoxAlignment::Stretch) ? 32 : 0);
}

uint8_t RenderBox::tableCellLayoutFlags(const RenderBox& cell)
{
    auto* tableCell = dynamicDowncast<RenderTableCell>(cell);
    if (!tableCell)
        return 0;
    auto* table = tableCell->table();
    return (table ? 1 : 0)
        | ((table && table->style().logicalHeight().isAuto()) ? 2 : 0)
        | (tableCell->isComputingPreferredSize() ? 4 : 0)
        | (tableCell->isOrthogonal() ? 8 : 0);
}

void RenderBox::addFragmentsVisualEffectOverflowIfNeeded()
{
    if (CheckedPtr fragmentedFlow = enclosingFragmentedFlow())
        fragmentedFlow->addFragmentsVisualEffectOverflow(*this);
}

void RenderBox::addFragmentsOverflowFromChildIfNeeded(const RenderBox& renderer, LayoutSize offsetFromThis)
{
    if (CheckedPtr fragmentedFlow = enclosingFragmentedFlow())
        fragmentedFlow->addFragmentsOverflowFromChild(*this, renderer, offsetFromThis);
}

bool RenderBox::addFragmentsVisualOverflowIfNeeded(LayoutRect visualOverflowRect)
{
    if (CheckedPtr fragmentedFlow = enclosingFragmentedFlow()) {
        fragmentedFlow->addFragmentsVisualOverflow(*this, visualOverflowRect);
        return true;
    }
    return false;
}

void RenderBox::clearFragmentsOverflowIfNeeded()
{
    if (CheckedPtr fragmentedFlow = enclosingFragmentedFlow())
        fragmentedFlow->clearFragmentsOverflow(*this);
}

std::pair<LayoutUnit, LayoutUnit> RenderBox::positionedContainingSizes(LogicalBoxAxis axis) const
{
    PositionedLayoutConstraints constraints(*this, axis);
    return { constraints.containingSize(), constraints.containingInlineSize() };
}

LayoutUnit RenderBox::evaluatedMinimumMargin(LogicalBoxSide side, LayoutUnit availableWidth) const
{
    auto zoom = style().usedZoomForLength();
    switch (side) {
    case LogicalBoxSide::InlineStart:
        return Style::evaluateMinimum<LayoutUnit>(style().marginStart(), availableWidth, zoom);
    case LogicalBoxSide::InlineEnd:
        return Style::evaluateMinimum<LayoutUnit>(style().marginEnd(), availableWidth, zoom);
    case LogicalBoxSide::BlockStart:
        return Style::evaluateMinimum<LayoutUnit>(style().marginBefore(), availableWidth, zoom);
    case LogicalBoxSide::BlockEnd:
        return Style::evaluateMinimum<LayoutUnit>(style().marginAfter(), availableWidth, zoom);
    default:
        ASSERT_NOT_REACHED();
        return 0_lu;
    }
}

LayoutUnit RenderBox::evaluatePreferredSize(Style::PreferredSize size, LayoutUnit ref, Style::ZoomFactor zoom)
{
    return Style::evaluate<LayoutUnit>(size, ref, zoom);
}

LayoutUnit RenderBox::evaluateMinimumSize(Style::MinimumSize size, LayoutUnit ref, Style::ZoomFactor zoom)
{
    return Style::evaluate<LayoutUnit>(size, ref, zoom);
}

LayoutUnit RenderBox::evaluateMaximumSize(Style::MaximumSize size, LayoutUnit ref, Style::ZoomFactor zoom)
{
    return Style::evaluate<LayoutUnit>(size, ref, zoom);
}

LayoutUnit RenderBox::evaluateFlexBasis(Style::FlexBasis size, LayoutUnit ref, Style::ZoomFactor zoom)
{
    return Style::evaluate<LayoutUnit>(size, ref, zoom);
}

LayoutUnit RenderBox::evaluateLengthPercentage(Style::LengthPercentage<CSS::NonnegativeLayoutUnitClamped, float> size, LayoutUnit ref, Style::ZoomFactor zoom)
{
    return Style::evaluate<LayoutUnit>(size, ref, zoom);
}

LayoutUnit RenderBox::evaluateCalcSize(Style::UnevaluatedCalcSize size, LayoutUnit ref, Style::ZoomFactor zoom)
{
    return Style::evaluate<LayoutUnit>(size, ref, zoom);
}

LayoutUnit RenderBox::evaluateCalculation(Style::UnevaluatedCalculation<CSS::LengthPercentage<CSS::NonnegativeLayoutUnitClamped, float>> size, LayoutUnit ref, Style::ZoomFactor zoom)
{
    return Style::evaluate<LayoutUnit>(size, ref, zoom);
}

LayoutUnit RenderBox::evaluatePercentage(Style::Percentage<CSS::NonnegativeLayoutUnitClamped, float> size, LayoutUnit ref)
{
    return Style::evaluate<LayoutUnit>(size, ref);
}

LayoutUnit RenderBox::evaluateMinimumSizeZero(Style::MinimumSize size, Style::ZoomFactor zoom)
{
    return Style::evaluateMinimum<LayoutUnit>(size, 0_lu, zoom);
}

bool RenderBox::isFlexContainerHorizontalFlow(const RenderFlexibleBox& flexBox)
{
    return FlexFormattingUtils::isHorizontalFlow(flexBox);
}

bool RenderBox::flexItemUsesContentBasedMinimumBlockSize(const RenderBox& box)
{
    return FlexFormattingUtils::useContentBasedMinimumBlockSize(box);
}

bool RenderBox::flexItemMainAxisIsInlineAxis(const RenderBlock& block)
{
    return FlexFormattingUtils::mainAxisIsFlexItemInlineAxis(block);
}

bool RenderBox::flexItemHasDefiniteCrossSize(const RenderBlock& block)
{
    return FlexFormattingUtils::hasDefiniteCrossSizeForFlexItem(block);
}

bool RenderBox::isAutoscrollRendererInFrameEventHandler() const
{
    return frame().eventHandler().autoscrollRenderer() == this;
}

void RenderBox::stopFrameEventHandlerAutoscrollTimer() const
{
    frame().eventHandler().stopAutoscrollTimer(true);
}

void RenderBox::unregisterAnchorScrollAdjusterForSelf() const
{
    layoutContext().unregisterAnchorScrollAdjusterFor(*this);
}

void RenderBox::removeScrollerFromAnchorScrollAdjustersForSelf() const
{
    layoutContext().removeScrollerFromAnchorScrollAdjusters(*this);
}

void RenderBox::clearSpatialPortalControllerIfNeededOnDestroy()
{
#if ENABLE(SPATIAL_PORTAL)
    if (hasInitializedStyle() && style().spatial() == SpatialType::Portal && !renderTreeBeingDestroyed()) {
        if (RefPtr element = this->element())
            element->clearSpatialPortalController();
    }
#endif
}

bool RenderBox::hasFragmentRangeInEnclosingFlow() const
{
    if (CheckedPtr fragmentedFlow = enclosingFragmentedFlow(); fragmentedFlow && fragmentedFlow->hasValidFragmentInfo())
        return fragmentedFlow->hasCachedFragmentRangeForBox(*this);
    return false;
}

void RenderBox::markParentGridNeedsItemPlacement()
{
    if (CheckedPtr parentGrid = dynamicDowncast<RenderGrid>(parent()))
        parentGrid->setNeedsItemPlacement();
}

void RenderBox::markShapeOutsideInfoDirty()
{
    ensureShapeOutsideInfo().markShapeAsDirty();
}

void RenderBox::issueOverflowEraseRepaints()
{
    issueRepaint(visualOverflowRect(), ClipRepaintToLayer::Yes, ForceRepaint::Yes);
    issueRepaint(layoutOverflowRect(), ClipRepaintToLayer::Yes, ForceRepaint::Yes);
}

bool RenderBox::isRenderGridComputingTrackSizes(const RenderObject& renderer)
{
    CheckedPtr grid = dynamicDowncast<RenderGrid>(&renderer);
    return grid && grid->isComputingTrackSizes();
}

bool RenderBox::isDeprecatedFlexBoxStretchingChildren(const RenderObject& renderer)
{
    CheckedPtr flexBox = dynamicDowncast<RenderDeprecatedFlexibleBox>(&renderer);
    return flexBox && flexBox->isStretchingChildren();
}

RenderBox::OptionalLayoutUnit RenderBox::fragmentedFlowFirstFragmentContentSize(const RenderBlock& containingBlock, bool isInlineAxis)
{
    CheckedPtr fragmentedFlow = dynamicDowncast<RenderFragmentedFlow>(&containingBlock);
    if (!fragmentedFlow)
        return std::nullopt;
    return isInlineAxis ? fragmentedFlow->contentLogicalWidthOfFirstFragment() : fragmentedFlow->contentLogicalHeightOfFirstFragment();
}

RenderBox::OptionalLayoutUnit RenderBox::enclosingFlowFragmentLogicalWidth(const RenderBlock& containingBlock, BoxAxis physicalAxis) const
{
    CheckedPtr enclosingFlow = enclosingFragmentedFlow();
    if (!enclosingFlow || enclosingFlow->writingMode().inlineAxis() != physicalAxis)
        return std::nullopt;
    LayoutUnit pageOffset = containingBlock.offsetFromLogicalTopOfFirstPage();
    RenderFragmentContainer* fragment = containingBlock.fragmentAtBlockOffset(pageOffset);
    if (!fragment)
        return std::nullopt;
    RenderBoxFragmentInfo* boxInfo = containingBlock.renderBoxFragmentInfo(fragment);
    if (!boxInfo)
        return std::nullopt;
    return boxInfo->logicalWidth();
}

bool RenderBox::shouldSkipChildInFlowFragment(const RenderBox& renderer, const RenderFragmentContainer* fragment) const
{
    CheckedPtr fragmentedFlow = dynamicDowncast<RenderFragmentedFlow>(this);
    if (!fragmentedFlow)
        return false;
    ASSERT(fragment || fragmentedFlow->isSkippedContent());
    return !fragmentedFlow->objectShouldFragmentInFlowFragment(&renderer, fragment);
}

void RenderBox::notifyRootLayerConfigurationChanged() const
{
    view().compositor().rootLayerConfigurationChanged();
}

bool RenderBox::isInTopLayerOrBackdropForSelf() const
{
    return isInTopLayerOrBackdrop(style(), element());
}

void RenderBox::notifyScrollbarLayoutDirectionChanged(RenderLayer& layer, TextDirection direction) const
{
    if (CheckedPtr scrollableArea = layer.scrollableArea())
        scrollableArea->scrollbarsController().scrollbarLayoutDirectionChanged(direction == TextDirection::RTL ? UserInterfaceLayoutDirection::RTL : UserInterfaceLayoutDirection::LTR);
}

void RenderBox::notifyScrollbarWidthChanged(bool isDocElementRenderer, RenderLayer& layer) const
{
    auto width = Style::toPlatform(style().scrollbarWidth());
    if (isDocElementRenderer)
        view().frameView().scrollbarWidthChanged(width);
    else if (CheckedPtr scrollableArea = layer.scrollableArea())
        scrollableArea->scrollbarWidthChanged(width);
}

void RenderBox::notifyScrollbarColorDidChange(bool isDocElementRenderer, RenderLayer& layer) const
{
    const auto& newStyle = style();
    std::optional<ScrollbarColor> scrollbarColor;
    if (auto value = newStyle.scrollbarColor().tryValue()) {
        Style::ColorResolver colorResolver { newStyle };
        scrollbarColor = ScrollbarColor {
            .thumbColor = colorResolver.colorResolvingCurrentColorApplyingColorFilter(value->thumb),
            .trackColor = colorResolver.colorResolvingCurrentColorApplyingColorFilter(value->track)
        };
    }
    if (isDocElementRenderer)
        view().frameView().scrollbarColorDidChange(scrollbarColor);
    else if (auto* scrollableArea = layer.scrollableArea())
        scrollableArea->scrollbarColorDidChange(scrollbarColor);
}

void RenderBox::invalidateAnchorDependenciesForScrollerSelf() const
{
    layoutContext().invalidateAnchorDependenciesForScroller(*this);
}

bool RenderBox::bodyOverflowPropagatesToViewport() const
{
    Ref documentElement = *document().documentElement();
    auto& documentElementRenderer = *documentElement->renderer();
    return is<HTMLHtmlElement>(documentElement)
        && document().body() == element()
        && documentElementRenderer.effectiveOverflowX() == Overflow::Visible
        && style().usedContain().isNone()
        && documentElementRenderer.style().usedContain().isNone();
}

bool RenderBox::parentElementRendererHasPreserve3D() const
{
    if (!element())
        return false;
    auto* parent = element()->parentElement();
    if (!parent)
        return false;
    auto* parentRenderer = parent->renderer();
    return parentRenderer && parentRenderer->style().usedTransformStyle3D() == TransformStyle3D::Preserve3D;
}

void RenderBox::setupWheelEventMonitorForLayer(RenderLayer& layer) const
{
    if (CheckedPtr scrollableArea = layer.scrollableArea()) {
        Ref page = scrollableArea->layer().renderer().page();
        if (!page->isMonitoringWheelEvents())
            return;
        scrollableArea->scrollAnimator().setWheelEventTestMonitor(page->wheelEventTestMonitor());
    }
}

LayoutRoundedRectRadii RenderBox::borderShapeRadiiForRect(LayoutRect rect) const
{
    return BorderShape::shapeForBorderRect(usedStyle(), rect).radii();
}

IntRect RenderBox::localToAbsoluteQuadEnclosingBoundingBox(FloatRect rect) const
{
    return localToAbsoluteQuad(rect).enclosingBoundingBox();
}

FloatQuad RenderBox::localToContainerQuadForBox(FloatRect rect, const RenderLayerModelObject* repaintContainer) const
{
    return localToContainerQuad(rect, repaintContainer);
}

RenderBox::BorderWidthsFloat RenderBox::usedBorderWidthsForObject(const RenderObject& renderer)
{
    auto widths = renderer.usedStyle().borderWidths();
    return { widths.left().toFloat(), widths.right().toFloat(), widths.top().toFloat(), widths.bottom().toFloat() };
}

bool RenderBox::isSameElement(const Element* other) const
{
    return element() == other;
}

Color RenderBox::visitedDependentUsedBackgroundColor() const
{
    return style().visitedDependentUsedBackgroundColorApplyingColorFilter();
}

bool RenderBox::paintsOwnBackgroundForSelf() const
{
    return Paint::BackgroundPainter::paintsOwnBackground(*this);
}

template<typename Fn>
static decltype(auto) withFillLayersForKind(const RenderBox& box, RenderBox::FillLayerListKind kind, Fn&& fn)
{
    switch (kind) {
    case RenderBox::FillLayerListKind::Background:
        return fn(box.style().backgroundLayers());
    case RenderBox::FillLayerListKind::Mask:
        return fn(box.style().maskLayers());
    case RenderBox::FillLayerListKind::FirstLineBackground:
        return fn(box.style().pseudoElementStyle({ PseudoElementType::FirstLine })->backgroundLayers());
    case RenderBox::FillLayerListKind::FirstLineMask:
        return fn(box.style().pseudoElementStyle({ PseudoElementType::FirstLine })->maskLayers());
    }
    RELEASE_ASSERT_NOT_REACHED();
}

uint32_t RenderBox::fillLayerCount(FillLayerListKind kind) const
{
    return withFillLayersForKind(*this, kind, [](const auto& layers) -> uint32_t {
        uint32_t count = 0;
        for ([[maybe_unused]] auto& layer : layers.usedValues())
            ++count;
        return count;
    });
}

RenderBox::FillLayerEntryInfo RenderBox::fillLayerEntryInfo(FillLayerListKind kind, uint32_t index) const
{
    return withFillLayersForKind(*this, kind, [&](const auto& layers) -> FillLayerEntryInfo {
        uint32_t i = 0;
        for (auto& layer : layers.usedValues()) {
            if (i++ == index) {
                RefPtr layerImage = layer.image().tryStyleImage();
                bool matches = layerImage && layerImage.get() == s_currentChangedImage && (layerImage->isLoaded(this) || layerImage->canRender(this));
                return { !!layerImage, layer.clip(), matches };
            }
        }
        return { };
    });
}

RenderBox::BackgroundImageGeometryResult RenderBox::calculateFillLayerImageGeometry(const RenderBox& targetBox, FillLayerListKind kind, uint32_t index, Style::ZoomFactor zoom, LayoutPoint paintOffset, LayoutRect destRect) const
{
    return withFillLayersForKind(*this, kind, [&](const auto& layers) -> BackgroundImageGeometryResult {
        uint32_t i = 0;
        for (auto& layer : layers.usedValues()) {
            if (i++ == index) {
                auto geometry = Paint::BackgroundPainter::calculateFillLayerImageGeometry(targetBox, nullptr, layer, zoom, paintOffset, destRect);
                return { geometry.hasNonLocalGeometry, geometry.destinationRect };
            }
        }
        return { };
    });
}

bool RenderBox::hasMaskBorderSource() const
{
    return !style().maskBorderSource().isNone();
}

LayoutBoxExtent RenderBox::styleMaskBorderOutsets() const
{
    return style().maskBorderOutsets(style().deviceScaleFactor());
}

uint8_t RenderBox::currentChangedImageFlags() const
{
    uint8_t flags = 0;
    if (s_currentChangedImage) {
        if (style().borderImageSource().tryStyleImage().get() == s_currentChangedImage)
            flags |= 1;
        if (style().maskBorderSource().tryStyleImage().get() == s_currentChangedImage)
            flags |= 2;
        if (style().shapeOutside().tryStyleImage().get() == s_currentChangedImage)
            flags |= 4;
        bool isNonEmpty = false;
        if (Style::findLayerUsedImage(style().maskLayers(), *s_currentChangedImage, isNonEmpty))
            flags |= 8;
        isNonEmpty = false;
        if (Style::findLayerUsedImage(style().backgroundLayers(), *s_currentChangedImage, isNonEmpty)) {
            flags |= 16;
            if (isNonEmpty)
                flags |= 32;
        }
    }
    return flags;
}

uint8_t RenderBox::layoutContextFlags() const
{
    auto& ctx = view().frameView().layoutContext();
    auto* state = ctx.layoutState();
    return (ctx.isInRenderTreeLayout() ? 1 : 0)
        | (ctx.isInOrthogonalIntrinsicContributionLayout(*this) ? 2 : 0)
        | (state ? 4 : 0)
        | ((state && state->isPaginated()) ? 8 : 0);
}

bool RenderBox::hasFirstLinePseudoStyle() const
{
    return style().pseudoElementStyle({ PseudoElementType::FirstLine }) != nullptr;
}

Style::ZoomFactor RenderBox::firstLineUsedZoomForLength() const
{
    return style().pseudoElementStyle({ PseudoElementType::FirstLine })->usedZoomForLength();
}

IntSize RenderBox::currentChangedImageIntrinsicPixelSize(LayoutSize borderBoxSize) const
{
    if (!s_currentChangedImage)
        return { };
    bool isNonEmpty = false;
    RefPtr styleImage = Style::findLayerUsedImage(style().backgroundLayers(), *s_currentChangedImage, isNonEmpty);
    if (!styleImage)
        return { };
    return flooredIntSize(calculateImageIntrinsicDimensions(*styleImage, Style::BackgroundImageSizing {
        borderBoxSize,
        ObjectSizeNegotiation::SpecifiedSize::none(),
        ObjectSizeNegotiation::SizingConstraint::None,
    }, ScaleByUsedZoom::Yes));
}

void RenderBox::notifyDocumentDidLoadBackgroundImageForCurrentChangedImage() const
{
    if (!s_currentChangedImage)
        return;
    bool isNonEmpty = false;
    RefPtr styleImage = Style::findLayerUsedImage(style().backgroundLayers(), *s_currentChangedImage, isNonEmpty);
    if (!styleImage)
        return;
    if (auto styleable = Styleable::fromRenderer(*this))
        protect(document())->didLoadImage(styleable->element, protect(styleImage->cachedImage()));
}

void RenderBox::clipBorderShapeInnerForRect(NOESCAPE LentGraphicsContext context, LayoutRect rect, float deviceScaleFactor, bool isContentBox) const
{
    auto borderShape = isContentBox
        ? borderShapeForContentClipping(rect)
        : BorderShape::shapeForBorderRect(usedStyle(), rect);
    borderShape.clipToInnerShape(*context, deviceScaleFactor);
}

void RenderBox::paintObjectWithPaintInfoView(NOESCAPE PaintInfoView paintInfo, LayoutPoint accumulatedOffset)
{
    paintObject(*paintInfo, accumulatedOffset);
}

RenderBox::ResolvedClipRectEdges RenderBox::resolvedClipRectEdges() const
{
    return WTF::switchOn(style().clip(),
        [&](const CSS::Keyword::Auto&) -> ResolvedClipRectEdges {
            return { };
        },
        [&](const Style::ClipRect& rect) -> ResolvedClipRectEdges {
            auto zoom = style().usedZoomForLength();
            ResolvedClipRectEdges result;
            result.hasClipRect = true;
            if (auto v = rect.value->left().tryLength())
                result.left = LayoutUnit { v->resolveZoom(zoom) };
            if (auto v = rect.value->right().tryLength())
                result.right = LayoutUnit { v->resolveZoom(zoom) };
            if (auto v = rect.value->top().tryLength())
                result.top = LayoutUnit { v->resolveZoom(zoom) };
            if (auto v = rect.value->bottom().tryLength())
                result.bottom = LayoutUnit { v->resolveZoom(zoom) };
            return result;
        }
    );
}

bool RenderBox::isFormControlElementForSelf() const
{
    return is<HTMLFormControlElement>(element());
}

bool RenderBox::isSpatialPortalStyleForSelf() const
{
#if ENABLE(SPATIAL_PORTAL)
    return style().spatial() == SpatialType::Portal;
#else
    return false;
#endif
}

RenderBox::LayoutUnitPair RenderBox::usedInlineDirectionMarginsForWidth(LayoutUnit containerLogicalWidth) const
{
    auto zoom = style().usedZoomForLength();
    return {
        Style::evaluateMinimum<LayoutUnit>(style().marginStart(), containerLogicalWidth, zoom),
        Style::evaluateMinimum<LayoutUnit>(style().marginEnd(), containerLogicalWidth, zoom)
    };
}

RenderBox::LayoutUnitPair RenderBox::usedBlockDirectionMarginsForWritingModeAndWidth(WritingMode writingMode, LayoutUnit availableSpace) const
{
    auto zoom = style().usedZoomForLength();
    return {
        Style::evaluateMinimum<LayoutUnit>(style().marginBefore(writingMode), availableSpace, zoom),
        Style::evaluateMinimum<LayoutUnit>(style().marginAfter(writingMode), availableSpace, zoom)
    };
}

Style::MarginEdge RenderBox::styleMarginEdge(WritingMode writingMode, bool isEnd) const
{
    return isEnd ? style().marginEnd(writingMode) : style().marginStart(writingMode);
}

LayoutUnit RenderBox::evaluateMarginEdge(Style::MarginEdge edge, LayoutUnit availableWidth, Style::ZoomFactor zoom, bool isMinimum)
{
    return isMinimum ? Style::evaluateMinimum<LayoutUnit>(edge, availableWidth, zoom) : Style::evaluate<LayoutUnit>(edge, availableWidth, zoom);
}

Style::MarginEdge RenderBox::zeroMarginEdge()
{
    return Style::MarginEdge::Fixed { 0 };
}

LayoutUnit RenderBox::renderBoxBorderAndPaddingLogicalHeight() const
{
    return RenderBox::borderBefore() + RenderBox::borderAfter() + RenderBox::paddingBefore() + RenderBox::paddingAfter();
}

LayoutUnit RenderBox::blockSizeFromAspectRatioForOwnStyle(LayoutUnit inlineSize) const
{
    auto& styleToUse = style();
    return blockSizeFromAspectRatio(horizontalBorderAndPaddingExtent(), verticalBorderAndPaddingExtent(), styleToUse.logicalAspectRatio(), styleToUse.boxSizingForAspectRatio(), inlineSize, styleToUse.aspectRatio(), isRenderReplaced());
}

RenderBox::LayoutUnitPair RenderBox::intrinsicLogicalWidthContributionsIgnoringMinMaxPair()
{
    auto pair = intrinsicLogicalWidthContributionsIgnoringMinMax();
    return { pair.first, pair.second };
}

LayoutUnit RenderBox::measureKeywordLogicalWidthInScope(bool isMaxContent) const
{
    SetLayoutNeededForbiddenScope layoutForbiddenScope(*this);
    std::optional<IntrinsicLogicalWidthComputationScope> intrinsicWidthComputationScope;
    if (!view().frameView().layoutContext().isComputingIntrinsicLogicalWidthFor(*this))
        intrinsicWidthComputationScope.emplace(view().frameView().layoutContext(), *this);
    if (isMaxContent)
        return computeSizingKeywordLogicalWidthUsing(CSS::Keyword::MaxContent { }, contentBoxLogicalWidth(), { });
    return computeSizingKeywordLogicalWidthUsing(CSS::Keyword::MinContent { }, contentBoxLogicalWidth(), { });
}

LayoutUnit RenderBox::computeFitContentFunctionLogicalWidthInScope(NonnegativeLengthPercentage arg, LayoutUnit containingSize, LayoutUnit bordersPlusPadding) const
{
    IntrinsicLogicalWidthComputationScope scope { view().frameView().layoutContext(), *this };
    return computeFitContentFunctionLogicalWidthUsing(arg, containingSize, bordersPlusPadding);
}

RenderBox::LayoutUnitPair RenderBox::computeMinMaxLogicalWidthFromAspectRatioPair() const
{
    auto pair = computeMinMaxLogicalWidthFromAspectRatio();
    return { pair.first, pair.second };
}

Style::MaximumSize RenderBox::fixedMaximumSize(LayoutUnit value)
{
    return Style::MaximumSize::Fixed { value };
}

RenderBox::LogicalExtentComputedValues RenderBox::computeReplacedOutOfFlowPositionedValues(const RenderReplaced& replaced, LogicalBoxAxis axis, LogicalExtentComputedValues values) const
{
    if (axis == LogicalBoxAxis::Inline)
        replaced.computeReplacedOutOfFlowPositionedLogicalWidth(values);
    else
        replaced.computeReplacedOutOfFlowPositionedLogicalHeight(values);
    return values;
}

static PositionedLayoutConstraints* s_currentPositionedConstraints = nullptr;

RenderBox::LogicalExtentComputedValues RenderBox::runWithPositionedLayoutConstraints(LogicalBoxAxis axis, LogicalExtentComputedValues values) const
{
    PositionedLayoutConstraints constraints(*this, axis);
    constraints.computeInsets();
    PositionedConstraintsSnapshot snapshot {
        .container = &constraints.container(),
        .containingSize = constraints.containingSize(),
        .containingInlineSize = constraints.containingInlineSize(),
        .bordersPlusPadding = constraints.bordersPlusPadding(),
        .insetBeforeValue = constraints.insetBeforeValue(),
        .insetAfterValue = constraints.insetAfterValue(),
        .insetFitsContent = constraints.insetFitsContent(),
        .stretchApplies = constraints.alignmentAppliesStretch(ItemPosition::Stretch),
        .availableContentSpace = constraints.availableContentSpace(),
        .isOrthogonal = constraints.isOrthogonal(),
    };
    SetForScope scope(s_currentPositionedConstraints, &constraints);
    if (axis == LogicalBoxAxis::Inline)
        return computeOutOfFlowPositionedLogicalWidthWithConstraintsSwift(values, snapshot);
    return computeOutOfFlowPositionedLogicalHeightWithConstraintsSwift(values, snapshot);
}

RenderBox::LogicalExtentComputedValues RenderBox::resolvePositionForCurrentConstraints(LogicalBoxAxis axis, LogicalExtentComputedValues values) const
{
    ASSERT(s_currentPositionedConstraints);
    s_currentPositionedConstraints->resolvePosition(values);
    if (axis == LogicalBoxAxis::Inline)
        s_currentPositionedConstraints->fixupLogicalLeftPosition(values);
    else
        s_currentPositionedConstraints->adjustLogicalTopWithLogicalHeightIfNeeded(values);
    return values;
}

PositionWithAffinity RenderBox::createBoundaryPositionForNonPseudoElement(bool isLast, bool includeEmptyElement) const
{
    if (isLast)
        return createPositionWithAffinity(lastPositionInOrAfterNode(protect(nonPseudoElement())));
    if (!includeEmptyElement && !nonPseudoElement())
        return createPositionWithAffinity(Position());
    return createPositionWithAffinity(firstPositionInOrBeforeNode(protect(nonPseudoElement())));
}

RenderBox::OptionalLayoutUnit RenderBox::fragmentLogicalLeftForBlock(const RenderBlock& container, LayoutUnit cbPageOffset)
{
    RenderFragmentContainer* cbFragment = container.fragmentAtBlockOffset(cbPageOffset);
    if (!cbFragment)
        return std::nullopt;
    RenderBoxFragmentInfo* boxInfo = container.renderBoxFragmentInfo(cbFragment);
    if (!boxInfo)
        return std::nullopt;
    return boxInfo->logicalLeft();
}

bool RenderBox::hasStyleAspectRatio() const
{
    return style().aspectRatio().hasRatio();
}

} // namespace WebCore
