/*
 * Copyright (C) 1999 Lars Knoll (knoll@kde.org)
 *           (C) 1999 Antti Koivisto (koivisto@kde.org)
 *           (C) 2005 Allan Sandfeld Jensen (kde@carewolf.com)
 *           (C) 2005, 2006 Samuel Weinig (sam.weinig@gmail.com)
 * Copyright (C) 2005-2025 Apple Inc. All rights reserved.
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
 *
 */

#include "config.h"
#include "RenderBoxModelObject.h"

#include "BitmapImage.h"
#include "BorderEdge.h"
#include "BorderShape.h"
#include "CachedImage.h"
#include "Document.h"
#include "HTMLImageElement.h"
#include "ImageBuffer.h"
#include "ImageQualityController.h"
#include "ImageSizingContext.h"
#include "InlineIteratorBoxInlines.h"
#include "InlineIteratorInlineBox.h"
#include "LayoutIntegrationLineLayout.h"
#include "LocalFrameView.h"
#include "PositionedLayoutConstraints.h"
#include "RenderBlock.h"
#include "RenderBoxInlines.h"
#include "RenderBoxModelObjectInlines.h"
#include "RenderElementInlines.h"
#include "RenderElementStyleInlines.h"
#include "RenderFragmentContainer.h"
#include "RenderLayer.h"
#include "RenderLayerInlines.h"
#include "RenderLayoutState.h"
#include "RenderMultiColumnFlow.h"
#include "RenderObjectInlines.h"
#include "RenderText.h"
#include "RenderTextFragment.h"
#include "RenderView.h"
#include "ScrollingConstraints.h"
#include "StyleImage.h"
#include "StylePrimitiveNumericTypes+Evaluation.h"
#include "Styleable.h"
#include "TextBoxPainter.h"
#include "TransformState.h"
#include "UsedStyleReferenceSize.h"
#include <wtf/NeverDestroyed.h>
#include <wtf/SetForScope.h>
#include <wtf/TZoneMallocInlines.h>

namespace WebCore {

WTF_MAKE_TZONE_ALLOCATED_IMPL(RenderBoxModelObject);

LayoutUnit borderLeft(const RenderBoxModelObject& renderer)
{
    return renderer.borderLeft();
}

LayoutUnit borderTop(const RenderBoxModelObject& renderer)
{
    return renderer.borderTop();
}

LayoutUnit paddingLeft(const RenderBoxModelObject& renderer)
{
    return renderer.paddingLeft();
}

LayoutUnit paddingTop(const RenderBoxModelObject& renderer)
{
    return renderer.paddingTop();
}

using FirstLetterRemainingTextMap = SingleThreadWeakHashMap<const RenderBoxModelObject, SingleThreadWeakPtr<RenderTextFragment>>;

NODELETE static FirstLetterRemainingTextMap& firstLetterRemainingTextMap()
{
    static NeverDestroyed<FirstLetterRemainingTextMap> map;
    return map;
}

bool isEmptyInline(const RenderBoxModelObject& renderer)
{
    return !renderer.firstContentfulChildSwift().renderer();
}

RenderObject* firstContentfulChild(RenderBoxModelObject& renderer)
{
    return renderer.firstContentfulChildSwift().renderer();
}

void RenderBoxModelObject::styleWillChange(Style::Difference diff, const Style::ComputedStyle& newStyle)
{
    const auto* oldStyle = hasInitializedStyle() ? &style() : nullptr;
    styleWillChangeSwift(
        diff,
        oldStyle != nullptr,
        oldStyle && canContainFixedPositionObjects(oldStyle),
        oldStyle && canContainAbsolutelyPositionedObjects(oldStyle),
        canContainFixedPositionObjects(&newStyle),
        canContainAbsolutelyPositionedObjects(&newStyle),
        oldStyle && Style::AnchorPositionEvaluator::isAnchor(*oldStyle),
        Style::AnchorPositionEvaluator::isAnchor(newStyle)
    );
    RenderLayerModelObject::styleWillChange(diff, newStyle);
}

void RenderBoxModelObject::styleDidChange(Style::Difference diff, const Style::ComputedStyle* oldStyle)
{
    RenderLayerModelObject::styleDidChange(diff, oldStyle);
    if (isInlineBox())
        propagateStyleToAnonymousChildren(StylePropagationType::BlockAndRubyChildren);
}

void RenderBoxModelObject::setSelectionState(HighlightState state)
{
    setSelectionStateSwift(state);
}

LayoutUnit RenderBoxModelObject::paddingBoxLogicalHeight() const
{
    return paddingBoxLogicalHeightSwift();
}

bool RenderBoxModelObject::borderObscuresBackgroundEdge(const FloatSize& contextScale) const
{
    return borderObscuresBackgroundEdgeSwift(contextScale);
}

BorderShape RenderBoxModelObject::borderShapeForContentClipping(const LayoutRect& borderBoxRect, BorderShape::BoolEdges closedEdges) const
{
    return borderShapeForContentClippingSwift(borderBoxRect, closedEdges);
}

PositionWithAffinity RenderBoxModelObject::positionForPoint(const LayoutPoint& point, HitTestSource source, const RenderFragmentContainer* fragment)
{
    return positionForPointSwift(point, source, fragment);
}

void RenderBoxModelObject::callRenderLayerModelObjectSetSelectionState(HighlightState state)
{
    RenderLayerModelObject::setSelectionState(state);
}

void RenderBoxModelObject::callSetSelectionState(HighlightState state)
{
    setSelectionState(state);
}

void RenderBoxModelObject::callRenderLayerModelObjectUpdateFromStyle()
{
    RenderLayerModelObject::updateFromStyle();
}

BorderEdges RenderBoxModelObject::borderEdgesForSwift() const
{
    return borderEdges(usedStyle(), document().deviceScaleFactor());
}

BorderShape RenderBoxModelObject::shapeForBorderRectForSwift(LayoutRect rect, RectEdges<LayoutUnit> insets, RectEdges<bool> closedEdges) const
{
    return BorderShape::shapeForBorderRect(usedStyle(), rect, insets, closedEdges);
}

size_t RenderBoxModelObject::outOfFlowBoxCount() const
{
    auto* boxes = outOfFlowBoxes();
    return boxes ? boxes->computeSize() : 0;
}

RenderBox* RenderBoxModelObject::outOfFlowBoxAt(size_t index) const
{
    auto* boxes = outOfFlowBoxes();
    if (!boxes)
        return nullptr;
    size_t i = 0;
    for (auto& box : *boxes) {
        if (i == index)
            return &box;
        ++i;
    }
    return nullptr;
}

bool RenderBoxModelObject::hasContainingLineLayout() const
{
    return !!LayoutIntegration::LineLayout::containing(*this);
}

RenderBoxModelObject::RenderBoxModelObject(Type type, Element& element, UniqueRef<Style::ComputedStyle>&& style, OptionSet<TypeFlag> baseTypeFlags, TypeSpecificFlags typeSpecificFlags)
    : RenderLayerModelObject(type, element, WTF::move(style), baseTypeFlags | TypeFlag::IsBoxModelObject, typeSpecificFlags)
{
    ASSERT(isRenderBoxModelObject());
    setChildrenInline(isInlineBox());
}

RenderBoxModelObject::RenderBoxModelObject(Type type, Document& document, UniqueRef<Style::ComputedStyle>&& style, OptionSet<TypeFlag> baseTypeFlags, TypeSpecificFlags typeSpecificFlags)
    : RenderLayerModelObject(type, document, WTF::move(style), baseTypeFlags | TypeFlag::IsBoxModelObject, typeSpecificFlags)
{
    ASSERT(isRenderBoxModelObject());
    setChildrenInline(isInlineBox());
}

RenderBoxModelObject::RenderBoxModelObject(Type type, Element& element, UniqueRef<Style::ComputedStyle>&& style)
    : RenderBoxModelObject(type, element, WTF::move(style), TypeFlag::IsInlineBox, { })
{
}

RenderBoxModelObject::RenderBoxModelObject(Type type, Document& document, UniqueRef<Style::ComputedStyle>&& style)
    : RenderBoxModelObject(type, document, WTF::move(style), TypeFlag::IsInlineBox, { })
{
}

RenderBoxModelObject::~RenderBoxModelObject()
{
    // Do not add any code here. Add it to willBeDestroyed() instead.
}

ASCIILiteral RenderBoxModelObject::renderName() const
{
    if (isInlineBox()) {
        // FIXME: Inline boxes still report the RenderInline name to keep render tree dump based test results unchanged.
        if (isRelativelyPositioned())
            return "RenderInline (relative positioned)"_s;
        if (isStickilyPositioned())
            return "RenderInline (sticky positioned)"_s;
        if (isPseudoElement() || isAnonymous())
            return "RenderInline (generated)"_s;
        return "RenderInline"_s;
    }
    ASSERT_NOT_REACHED();
    return { };
}

void RenderBoxModelObject::willBeDestroyed()
{
    if (!renderTreeBeingDestroyed())
        protect(view())->imageQualityController().rendererWillBeDestroyed(*this);

    RenderLayerModelObject::willBeDestroyed();
}

// Most boxes have no border and no padding. Checking the style flags first avoids constructing a UsedStyle.
RectEdges<LayoutUnit> RenderBoxModelObject::borderWidths() const { return style().hasZeroEffectiveBorderWidths() ? RectEdges<LayoutUnit> { } : usedStyle().borderWidths(); }

LayoutUnit RenderBoxModelObject::borderTop() const { return style().hasZeroEffectiveBorderWidths() ? 0_lu : usedStyle().borderTopWidth(); }
LayoutUnit RenderBoxModelObject::borderBottom() const { return style().hasZeroEffectiveBorderWidths() ? 0_lu : usedStyle().borderBottomWidth(); }
LayoutUnit RenderBoxModelObject::borderLeft() const { return style().hasZeroEffectiveBorderWidths() ? 0_lu : usedStyle().borderLeftWidth(); }
LayoutUnit RenderBoxModelObject::borderRight() const { return style().hasZeroEffectiveBorderWidths() ? 0_lu : usedStyle().borderRightWidth(); }
LayoutUnit RenderBoxModelObject::borderBefore() const { return style().hasZeroEffectiveBorderWidths() ? 0_lu : usedStyle().borderWidthBefore(); }
LayoutUnit RenderBoxModelObject::borderAfter() const { return style().hasZeroEffectiveBorderWidths() ? 0_lu : usedStyle().borderWidthAfter(); }
LayoutUnit RenderBoxModelObject::borderStart() const { return style().hasZeroEffectiveBorderWidths() ? 0_lu : usedStyle().borderWidthStart(); }
LayoutUnit RenderBoxModelObject::borderEnd() const { return style().hasZeroEffectiveBorderWidths() ? 0_lu : usedStyle().borderWidthEnd(); }

LayoutUnit RenderBoxModelObject::computedCSSPaddingTop() const { return style().hasZeroPadding() ? 0_lu : usedStyle().paddingTop(ReferenceSize::ContainingBlockLogicalWidth); }
LayoutUnit RenderBoxModelObject::computedCSSPaddingBottom() const { return style().hasZeroPadding() ? 0_lu : usedStyle().paddingBottom(ReferenceSize::ContainingBlockLogicalWidth); }
LayoutUnit RenderBoxModelObject::computedCSSPaddingLeft() const { return style().hasZeroPadding() ? 0_lu : usedStyle().paddingLeft(ReferenceSize::ContainingBlockLogicalWidth); }
LayoutUnit RenderBoxModelObject::computedCSSPaddingRight() const { return style().hasZeroPadding() ? 0_lu : usedStyle().paddingRight(ReferenceSize::ContainingBlockLogicalWidth); }
LayoutUnit RenderBoxModelObject::computedCSSPaddingBefore() const { return style().hasZeroPadding() ? 0_lu : usedStyle().paddingBefore(ReferenceSize::ContainingBlockLogicalWidth); }
LayoutUnit RenderBoxModelObject::computedCSSPaddingAfter() const { return style().hasZeroPadding() ? 0_lu : usedStyle().paddingAfter(ReferenceSize::ContainingBlockLogicalWidth); }
LayoutUnit RenderBoxModelObject::computedCSSPaddingStart() const { return style().hasZeroPadding() ? 0_lu : usedStyle().paddingStart(ReferenceSize::ContainingBlockLogicalWidth); }
LayoutUnit RenderBoxModelObject::computedCSSPaddingEnd() const { return style().hasZeroPadding() ? 0_lu : usedStyle().paddingEnd(ReferenceSize::ContainingBlockLogicalWidth); }

RenderBlock* RenderBoxModelObject::containingBlockForAutoHeightDetection(const Style::PreferredSize& logicalHeight) const
{
    if (!logicalHeight.isPercentOrCalculated())
        return nullptr;
    auto* block = containingBlockForAutoHeightDetectionImpl().renderer();
    return downcast<RenderBlock>(block);
}

RenderBlock* RenderBoxModelObject::containingBlockForAutoHeightDetection(const Style::MinimumSize& logicalHeight) const
{
    if (!logicalHeight.isPercentOrCalculated())
        return nullptr;
    auto* block = containingBlockForAutoHeightDetectionImpl().renderer();
    return downcast<RenderBlock>(block);
}

RenderBlock* RenderBoxModelObject::containingBlockForAutoHeightDetection(const Style::MaximumSize& logicalHeight) const
{
    if (!logicalHeight.isPercentOrCalculated())
        return nullptr;
    auto* block = containingBlockForAutoHeightDetectionImpl().renderer();
    return downcast<RenderBlock>(block);
}

DecodingMode RenderBoxModelObject::decodingModeForImageDraw(const Image& image, const PaintInfo& paintInfo) const
{
    RefPtr imgElement = dynamicDowncast<HTMLImageElement>(element());
    return decodingModeForImageDrawBody(dynamicDowncast<BitmapImage>(&image), paintInfo.paintBehavior, imgElement ? imgElement->decodingMode() : DecodingMode::Auto);
}

bool RenderBoxModelObject::bitmapImageMayOverlapOtherClients(const BitmapImage& bitmapImage) const
{
    auto observer = bitmapImage.imageObserver();
    return observer && observer->numberOfClients() > 1 && bitmapImage.currentFrameDecodingOptions().decodingMode() == DecodingMode::Asynchronous;
}

void RenderBoxModelObject::verifyDefiniteHeightConsistencyIfEnabled(const RenderBox& containingBlock, bool hasDefiniteHeightByStyleOnly) const
{
#if ASSERT_ENABLED
    // The fast path is more correct than the slow path for these cases.
    auto& logicalHeight = containingBlock.style().logicalHeight();
    if (is<RenderView>(containingBlock) || containingBlock.shouldComputeLogicalHeightFromAspectRatio() || containingBlock.stretchesToViewport() || logicalHeight.isStretch() || logicalHeight.isPercentOrCalculated() || logicalHeight.isIntrinsic())
        return;

    for (auto* ancestor = containingBlock.parent(); ancestor; ancestor = ancestor->parent()) {
        // Only compare post-layout - the slow path's results are unreliable mid-layout.
        if (ancestor->needsLayout())
            return;
    }
    auto containingBlockHasDefiniteHeight = !containingBlock.hasAutoHeightOrContainingBlockWithAutoHeight(RenderBox::UpdatePercentageHeightDescendants::No);
    ASSERT(hasDefiniteHeightByStyleOnly == containingBlockHasDefiniteHeight);
#else
    UNUSED_PARAM(containingBlock);
    UNUSED_PARAM(hasDefiniteHeightByStyleOnly);
#endif
}

LayoutUnit RenderBoxModelObject::evaluateInsetLength(BoxSide side, LayoutUnit referenceSize) const
{
    const auto& s = style();
    switch (side) {
    case BoxSide::Top:
        return Style::evaluate<LayoutUnit>(s.top(), referenceSize, s.usedZoomForLength());
    case BoxSide::Right:
        return Style::evaluate<LayoutUnit>(s.right(), referenceSize, s.usedZoomForLength());
    case BoxSide::Bottom:
        return Style::evaluate<LayoutUnit>(s.bottom(), referenceSize, s.usedZoomForLength());
    case BoxSide::Left:
        return Style::evaluate<LayoutUnit>(s.left(), referenceSize, s.usedZoomForLength());
    }
    ASSERT_NOT_REACHED();
    return { };
}

float RenderBoxModelObject::evaluateInsetFloat(BoxSide side, float referenceSize) const
{
    const auto& s = style();
    switch (side) {
    case BoxSide::Top:
        return Style::evaluate<float>(s.top(), referenceSize, s.usedZoomForLength());
    case BoxSide::Right:
        return Style::evaluate<float>(s.right(), referenceSize, s.usedZoomForLength());
    case BoxSide::Bottom:
        return Style::evaluate<float>(s.bottom(), referenceSize, s.usedZoomForLength());
    case BoxSide::Left:
        return Style::evaluate<float>(s.left(), referenceSize, s.usedZoomForLength());
    }
    ASSERT_NOT_REACHED();
    return 0;
}

LayoutBoxExtent RenderBoxModelObject::stickyMinMargin(LayoutUnit maxWidth) const
{
    return {
        usedStyle().marginTop(maxWidth).value_or(0_lu),
        usedStyle().marginRight(maxWidth).value_or(0_lu),
        usedStyle().marginBottom(maxWidth).value_or(0_lu),
        usedStyle().marginLeft(maxWidth).value_or(0_lu)
    };
}

std::pair<const RenderBox&, const RenderLayer*> RenderBoxModelObject::enclosingClippingBoxForStickyPosition() const
{
    ASSERT(isStickilyPositioned());
    auto* clipLayer = hasLayer() ? layer()->enclosingOverflowClipLayer(ExcludeSelf) : nullptr;
    const RenderBox& box = clipLayer ? downcast<RenderBox>(clipLayer->renderer()) : view();
    return { box, clipLayer };
}

void RenderBoxModelObject::applyStickyConstraintsData(StickyPositionViewportConstraints& constraints, const StickyConstraintsData& data, FloatRect constrainingRect)
{
    constraints.setConstrainingRectAtLastLayout(constrainingRect);
    constraints.setContainingBlockRect(data.containingBlockRect);
    constraints.setStickyBoxRect(data.stickyBoxRect);
    constraints.setLeftOffset(data.leftOffset);
    constraints.setRightOffset(data.rightOffset);
    constraints.setTopOffset(data.topOffset);
    constraints.setBottomOffset(data.bottomOffset);
    constraints.setAnchorEdges(data.anchorEdges);
}

void RenderBoxModelObject::computeStickyPositionConstraints(StickyPositionViewportConstraints& constraints, const FloatRect& constrainingRect) const
{
    applyStickyConstraintsData(constraints, computeStickyPositionConstraintsData(constrainingRect), constrainingRect);
}

void RenderBoxModelObject::paintMaskForTextFillBox(GraphicsContext& context, const FloatRect& paintRect, const InlineIterator::InlineBoxIterator& inlineBox, const LayoutRect& scrolledPaintRect)
{
    // Now add the text to the clip. We do this by painting using a special paint phase that signals to
    // the painter it should just modify the clip.
    PaintInfo maskInfo(context, LayoutRect { paintRect }, PaintPhase::TextClip, PaintBehavior::ForceBlackText);
    if (inlineBox) {
        auto paintOffset = scrolledPaintRect.location() - toLayoutSize(LayoutPoint(inlineBox->blockStartRelativePhysicalRect().location()));

        for (auto& box : inlineBox->leafDescendants()) {
            if (!box.isText())
                continue;
            Paint::TextBoxPainter { box.inlineContent(), box.displayBox(), protect(box.displayBox().style()), maskInfo, paintOffset }.paint();
        }
        return;
    }

    auto* renderBox = dynamicDowncast<RenderBox>(*this);
    auto localOffset = renderBox ? renderBox->locationOffset() : LayoutSize();
    paint(maskInfo, scrolledPaintRect.location() - localOffset);
}

LayoutSize RenderBoxModelObject::calculateImageIntrinsicDimensions(const Style::Image& image, const ImageSizingContext& sizing, ScaleByUsedZoom scaleByUsedZoom) const
{
    auto reported = image.naturalDimensions(*this, sizing);

    LayoutSize resolvedSize(reported.width.value_or(0), reported.height.value_or(0));
    LayoutSize minimumSize(resolvedSize.width() > 0 ? 1 : 0, resolvedSize.height() > 0 ? 1 : 0);
    if (scaleByUsedZoom == ScaleByUsedZoom::Yes)
        resolvedSize.scale(style().usedZoom());
    resolvedSize.clampToMinimumSize(minimumSize);

    NaturalDimensions naturalDimensions;
    if (resolvedSize.width() > 0)
        naturalDimensions.width = resolvedSize.width().toFloat();
    if (resolvedSize.height() > 0)
        naturalDimensions.height = resolvedSize.height().toFloat();
    naturalDimensions.aspectRatio = reported.aspectRatio;

    auto concreteObjectSize = sizing.resolve(naturalDimensions).size();

    return { LayoutUnit::fromFloatRound(concreteObjectSize.width()), LayoutUnit::fromFloatRound(concreteObjectSize.height()) };
}

void RenderBoxModelObject::imageChanged(const Style::Image& image, const IntRect*)
{
    if (!parent())
        return;

    bool isNonEmpty;
    RefPtr styleImage = Style::findLayerUsedImage(style().backgroundLayers(), image, isNonEmpty);
    if (styleImage && isNonEmpty) {
        if (auto styleable = Styleable::fromRenderer(*this))
            protect(document())->didLoadImage(styleable->element, protect(styleImage->cachedImage()));
    }
    // FIXME: We can do better.
    repaint();
}

RenderTextFragment* RenderBoxModelObject::firstLetterRemainingText() const
{
    if (!isFirstLetter())
        return nullptr;
    return firstLetterRemainingTextMap().get(*this);
}

void RenderBoxModelObject::setFirstLetterRemainingText(RenderTextFragment& remainingText)
{
    ASSERT(isFirstLetter());
    firstLetterRemainingTextMap().set(*this, remainingText);
}

void RenderBoxModelObject::clearFirstLetterRemainingText()
{
    ASSERT(isFirstLetter());
    firstLetterRemainingTextMap().remove(*this);
}

void RenderBoxModelObject::mapAbsoluteToLocalPoint(OptionSet<MapCoordinatesMode> mode, TransformState& transformState) const
{
    runMapAbsoluteToLocalPoint(mode, transformState);
}

void RenderBoxModelObject::applyTransform(TransformationMatrix&, const Style::ComputedStyle&, const FloatRect&, OptionSet<Style::TransformResolverOption>) const
{
    // applyTransform() is only used through RenderLayer*, which only invokes this for RenderBox derived renderers, thus not for
    // inline boxes or RenderLineBreak.
    ASSERT_NOT_REACHED();
}

class OutOfFlowDescendantsMap {
public:
    void addDescendant(const RenderBoxModelObject& containingBlock, RenderBox& outOfFlowDescendant)
    {
        // Protect against double insert where a descendant would end up with multiple containing blocks.
        auto previousContainingBlock = m_containerMap.get(outOfFlowDescendant);
        if (previousContainingBlock && previousContainingBlock != &containingBlock) {
            if (auto* descendants = m_descendantsMap.get(*previousContainingBlock))
                descendants->remove(outOfFlowDescendant);
        }

        auto& descendants = m_descendantsMap.ensure(containingBlock, [] {
            return makeUnique<TrackedRendererListHashSet>();
        }).iterator->value;

        auto isNewEntry = false;
        if (!is<RenderView>(containingBlock) || descendants->computeIsEmpty())
            isNewEntry = descendants->add(outOfFlowDescendant).isNewEntry;
        else if (outOfFlowDescendant.isFixedPositioned() || isInTopLayerOrBackdrop(outOfFlowDescendant.style(), outOfFlowDescendant.element()))
            isNewEntry = descendants->appendOrMoveToLast(outOfFlowDescendant).isNewEntry;
        else {
            auto ensureLayoutDependentBoxPosition = [&] {
                // RenderView is a special containing block as it may hold both absolute and fixed positioned containing blocks.
                // When a fixed positioned box is also a descendant of an absolute positioned box anchored to the RenderView,
                // we have to make sure that the absolute positioned box is inserted before the fixed box to follow
                // block layout dependency.
                for (auto it = descendants->begin(); it != descendants->end(); ++it) {
                    if (it->isFixedPositioned()) {
                        isNewEntry = descendants->insertBefore(it, outOfFlowDescendant).isNewEntry;
                        return;
                    }
                }
                isNewEntry = descendants->appendOrMoveToLast(outOfFlowDescendant).isNewEntry;
            };
            ensureLayoutDependentBoxPosition();
        }

        if (!isNewEntry) {
            ASSERT(m_containerMap.contains(outOfFlowDescendant));
            return;
        }
        m_containerMap.set(outOfFlowDescendant, containingBlock);
    }

    void removeDescendant(const RenderBox& outOfFlowDescendant)
    {
        auto containingBlock = m_containerMap.take(outOfFlowDescendant);
        if (!containingBlock)
            return;

        auto descendantsIterator = m_descendantsMap.find(*containingBlock.get());
        ASSERT(descendantsIterator != m_descendantsMap.end());
        if (descendantsIterator == m_descendantsMap.end())
            return;

        auto& descendants = descendantsIterator->value;
        ASSERT(descendants->contains(const_cast<RenderBox&>(outOfFlowDescendant)));

        descendants->remove(const_cast<RenderBox&>(outOfFlowDescendant));
        if (descendants->computeIsEmpty())
            m_descendantsMap.remove(descendantsIterator);
    }

    void removeContainingBlock(const RenderBoxModelObject& containingBlock)
    {
        auto descendants = m_descendantsMap.take(containingBlock);
        if (!descendants)
            return;

        for (auto& renderer : *descendants)
            m_containerMap.remove(renderer);
    }

    NODELETE TrackedRendererListHashSet* positionedRenderers(const RenderBoxModelObject& containingBlock) const
    {
        return m_descendantsMap.get(containingBlock);
    }

private:
    using DescendantsMap = SingleThreadWeakHashMap<const RenderBoxModelObject, std::unique_ptr<TrackedRendererListHashSet>>;
    using ContainerMap = SingleThreadWeakHashMap<const RenderBox, SingleThreadWeakPtr<const RenderBoxModelObject>>;

    DescendantsMap m_descendantsMap;
    ContainerMap m_containerMap;
};

NODELETE static OutOfFlowDescendantsMap& outOfFlowDescendantsMap()
{
    static NeverDestroyed<OutOfFlowDescendantsMap> mapForOutOfFlowDescendants;
    return mapForOutOfFlowDescendants;
}

TrackedRendererListHashSet* RenderBoxModelObject::outOfFlowBoxes() const
{
    return outOfFlowDescendantsMap().positionedRenderers(*this);
}

void RenderBoxModelObject::addOutOfFlowDescendantToMap(RenderBox& outOfFlowBox) const
{
    outOfFlowDescendantsMap().addDescendant(*this, outOfFlowBox);
}

void RenderBoxModelObject::removeOutOfFlowBox(const RenderBox& rendererToRemove)
{
    outOfFlowDescendantsMap().removeDescendant(rendererToRemove);
}

void RenderBoxModelObject::removeOutOfFlowBoxesIfNeededOnStyleChange(const Style::ComputedStyle& oldStyle, const Style::ComputedStyle& newStyle)
{
    removeOutOfFlowBoxesIfNeededOnStyleChangeSwift(
        canContainFixedPositionObjects(&oldStyle),
        canContainAbsolutelyPositionedObjects(&oldStyle),
        canContainFixedPositionObjects(&newStyle),
        canContainAbsolutelyPositionedObjects(&newStyle)
    );
}

const RenderElement* RenderBoxModelObject::pushMappingToContainer(const RenderLayerModelObject* ancestorToStopAt, RenderGeometryMap& geometryMap) const
{
    ASSERT(ancestorToStopAt != this);

    bool ancestorSkipped;
    RenderElement* container = this->container(ancestorToStopAt, ancestorSkipped);
    if (!container)
        return nullptr;

    pushOntoGeometryMap(geometryMap, ancestorToStopAt, container, ancestorSkipped);
    return ancestorSkipped ? ancestorToStopAt : container;
}

bool RenderBoxModelObject::isInLayout() const
{
    return view().frameView().layoutContext().isInLayout();
}

LayoutSize RenderBoxModelObject::layoutStatePaintOffset() const
{
    auto* layoutState = view().frameView().layoutContext().layoutState();
    return layoutState ? layoutState->paintOffset() : LayoutSize();
}

std::optional<LayoutRect> RenderBoxModelObject::layoutStateClipRect() const
{
    auto* layoutState = view().frameView().layoutContext().layoutState();
    return (layoutState && layoutState->isClipped()) ? std::optional<LayoutRect>(layoutState->clipRect()) : std::nullopt;
}

LayoutRect RenderBoxModelObject::firstFragmentBorderBoxRect() const
{
    if (CheckedPtr lineLayout = LayoutIntegration::LineLayout::containing(*this))
        return lineLayout->firstInlineBoxRect(*this);
    return { };
}

LayoutRect RenderBoxModelObject::blockStartRelativeFirstFragmentBorderBoxRect() const
{
    if (CheckedPtr lineLayout = LayoutIntegration::LineLayout::containing(*this))
        return lineLayout->blockStartRelativeFirstInlineBoxRect(*this);
    return { };
}

LayoutUnit RenderBoxModelObject::marginTop() const
{
    return usedStyle().marginTop(ReferenceSize::ContainingBlockLogicalWidth).value_or(0_lu);
}

LayoutUnit RenderBoxModelObject::marginBottom() const
{
    return usedStyle().marginBottom(ReferenceSize::ContainingBlockLogicalWidth).value_or(0_lu);
}

LayoutUnit RenderBoxModelObject::marginLeft() const
{
    return usedStyle().marginLeft(ReferenceSize::ContainingBlockLogicalWidth).value_or(0_lu);
}

LayoutUnit RenderBoxModelObject::marginRight() const
{
    return usedStyle().marginRight(ReferenceSize::ContainingBlockLogicalWidth).value_or(0_lu);
}

LayoutUnit RenderBoxModelObject::marginBefore(const WritingMode writingMode) const
{
    return usedStyle().marginBefore(writingMode, ReferenceSize::ContainingBlockLogicalWidth).value_or(0_lu);
}

LayoutUnit RenderBoxModelObject::marginAfter(const WritingMode writingMode) const
{
    return usedStyle().marginAfter(writingMode, ReferenceSize::ContainingBlockLogicalWidth).value_or(0_lu);
}

LayoutUnit RenderBoxModelObject::marginStart(const WritingMode writingMode) const
{
    return usedStyle().marginStart(writingMode, ReferenceSize::ContainingBlockLogicalWidth).value_or(0_lu);
}

LayoutUnit RenderBoxModelObject::marginEnd(const WritingMode writingMode) const
{
    return usedStyle().marginEnd(writingMode, ReferenceSize::ContainingBlockLogicalWidth).value_or(0_lu);
}

LayoutUnit RenderBoxModelObject::paddingBoxLogicalWidth() const
{
    if (!LayoutIntegration::LineLayout::containing(*this))
        return { };

    auto firstInlineBox = InlineIterator::lineLeftmostInlineBoxFor(*this);
    if (!firstInlineBox)
        return { };

    auto lastInlineBox = firstInlineBox;
    while (auto next = std::ranges::next(lastInlineBox))
        lastInlineBox = next;

    auto firstInlineBoxPaddingBoxLeft = LayoutUnit { };
    auto lastInlineBoxPaddingBoxRight = LayoutUnit { };
    if (writingMode().isBidiLTR()) {
        firstInlineBoxPaddingBoxLeft = firstInlineBox->logicalLeftIgnoringInlineDirection() + borderStart();
        lastInlineBoxPaddingBoxRight = lastInlineBox->logicalRightIgnoringInlineDirection() - borderEnd();
    } else {
        lastInlineBoxPaddingBoxRight = firstInlineBox->logicalRightIgnoringInlineDirection() - borderStart();
        firstInlineBoxPaddingBoxLeft = lastInlineBox->logicalLeftIgnoringInlineDirection() + borderEnd();
    }
    return std::max(0_lu, lastInlineBoxPaddingBoxRight - firstInlineBoxPaddingBoxLeft);
}

void RenderBoxModelObject::absoluteQuads(Vector<FloatQuad>& quads, bool* wasFixed) const
{
    for (auto rect : localBorderBoxRects())
        quads.append(localToAbsoluteQuad(rect, MapCoordinatesMode::UseTransforms, wasFixed));
}

LayoutSize RenderBoxModelObject::offsetFromContainer(const RenderElement& container, const LayoutPoint& point, bool* offsetDependsOnPoint) const
{
    if (offsetDependsOnPoint)
        *offsetDependsOnPoint |= (is<RenderBox>(container) && container.writingMode().isBlockFlipped()) || is<RenderFragmentedFlow>(container);
    return offsetFromContainerBody(container, point);
}

void RenderBoxModelObject::mapLocalToContainer(const RenderLayerModelObject* ancestorContainer, TransformState& transformState, OptionSet<MapCoordinatesMode> mode, bool* wasFixed) const
{
    runMapLocalToContainer(ancestorContainer, transformState, mode, wasFixed);
}

LayoutRect RenderBoxModelObject::borderBoxRectInContainer() const
{
    auto boundingBoxOfFragments = [&] -> IntRect {
        if (auto* layout = LayoutIntegration::LineLayout::containing(*this)) {
            if (!layout->contains(*this)) {
                // Repaint may be issued on subtrees during content mutation with newly inserted renderers
                // (or we just forgot to initiate layout before querying geometry on stale content after moving inline boxes between blocks).
                ASSERT(needsLayout());
                return { };
            }
            if (isRenderSVGInline()) {
                // FIXME: Always build the bounding box like this. LineLayouyt::enclosingBorderBoxRectFor does not include
                // any post-layout box adjustments.
                FloatRect result;
                for (auto& box : InlineIterator::inlineBoxesFor(*this))
                    result.unite(box.blockStartRelativePhysicalRect());
                return enclosingIntRect(result);
            }
            return enclosingIntRect(layout->enclosingBorderBoxRectFor(*this));
        }
        return { };
    };

    return boundingBoxOfFragments();
}

LayoutRect RenderBoxModelObject::visualOverflowRect() const
{
    // Newly inserted renderers have no display boxes yet, and get an empty rect.
    if (auto* layout = LayoutIntegration::LineLayout::containing(*this))
        return layout->inkOverflowBoundingBoxRectFor(*this);
    return { };
}

Vector<FloatRect> RenderBoxModelObject::localBorderBoxRects() const
{
    if (CheckedPtr lineLayout = LayoutIntegration::LineLayout::containing(*this)) {
        auto inlineBoxRects = lineLayout->collectInlineBoxRects(*this);
        if (inlineBoxRects.isEmpty())
            return { FloatRect { } };
        return inlineBoxRects;
    }
    return { FloatRect { } };
}

void RenderBoxModelObject::boundingRects(Vector<LayoutRect>& rects, const LayoutPoint& accumulatedOffset) const
{
    for (auto rect : localBorderBoxRects()) {
        auto adjustedRect = LayoutRect { rect };
        adjustedRect.moveBy(accumulatedOffset);
        rects.append(adjustedRect);
    }
}

auto RenderBoxModelObject::computeVisibleRectsInContainer(const RepaintRects& rects, const RenderLayerModelObject* container, const VisibleRectContext& context, VisibleRectState state) const -> std::optional<RepaintRects>
{
    return runComputeVisibleRectsInContainer(rects, container, context, state);
}

} // namespace WebCore
