/**
 * Copyright (C) 2000 Lars Knoll (knoll@kde.org)
 * Copyright (C) 2000 Antti Koivisto (koivisto@kde.org)
 * Copyright (C) 2000 Dirk Mueller (mueller@kde.org)
 * Copyright (C) 2003-2023 Apple Inc. All rights reserved.
 * Copyright (C) 2006 Graham Dennis (graham.dennis@gmail.com)
 * Copyright (C) 2014-2021 Google Inc. All rights reserved.
 * Copyright (C) 2025 Samuel Weinig <sam@webkit.org>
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

#include <WebCore/FlowMode.h>
#include <WebCore/StyleComputedStyle.h>

#define COMPUTED_STYLE_PROPERTIES_GETTERS_INLINES_INCLUDE_TRAP 1
#include <WebCore/StyleComputedStyleProperties+GettersInlines.h>
#undef COMPUTED_STYLE_PROPERTIES_GETTERS_INLINES_INCLUDE_TRAP

namespace WebCore::Style {

inline bool ComputedStyle::columnSpanEqual(const ComputedStyle& other) const
{
    if (m_nonInheritedData.ptr() == other.m_nonInheritedData.ptr()
        || m_nonInheritedData->miscData.ptr() == other.m_nonInheritedData->miscData.ptr()
        || m_nonInheritedData->miscData->multiCol.ptr() == other.m_nonInheritedData->miscData->multiCol.ptr())
        return true;

    return m_nonInheritedData->miscData->multiCol->columnSpan == other.m_nonInheritedData->miscData->multiCol->columnSpan;
}

inline bool ComputedStyle::containerTypeAndNamesEqual(const ComputedStyle& other) const
{
    if (m_nonInheritedData.ptr() == other.m_nonInheritedData.ptr()
        || m_nonInheritedData->rareData.ptr() == other.m_nonInheritedData->rareData.ptr())
        return true;

    return containerType() == other.containerType() && containerNames() == other.containerNames();
}

inline bool ComputedStyle::scrollPaddingEqual(const ComputedStyle& other) const
{
    if (m_nonInheritedData.ptr() == other.m_nonInheritedData.ptr()
        || m_nonInheritedData->rareData.ptr() == other.m_nonInheritedData->rareData.ptr())
        return true;

    return m_nonInheritedData->rareData->scrollPadding == other.m_nonInheritedData->rareData->scrollPadding;
}

inline bool ComputedStyle::fontCascadeEqual(const ComputedStyle& other) const
{
    return m_inheritedData.ptr() == other.m_inheritedData.ptr()
        || m_inheritedData->fontData.ptr() == other.m_inheritedData->fontData.ptr()
        || m_inheritedData->fontData->fontCascade == other.m_inheritedData->fontData->fontCascade;
}

// MARK: - Derived values

inline bool ComputedStyle::collapseWhiteSpace() const
{
    return collapseWhiteSpace(whiteSpaceCollapse());
}

inline bool ComputedStyle::preserveNewline() const
{
    return preserveNewline(whiteSpaceCollapse());
}

inline bool ComputedStyle::affectsTransform() const
{
    return !transform().isNone()
        || !offsetPath().isNone()
        || !offsetPath().isNone()
        || !rotate().isNone()
        || !scale().isNone()
        || !translate().isNone();
}

// ignore non-standard ::-webkit-scrollbar when standard properties are in use
inline bool ComputedStyle::usesStandardScrollbarStyle() const
{
    return scrollbarWidth() != Style::ScrollbarWidth::Auto || !scrollbarColor().isAuto();
}

inline bool ComputedStyle::usesLegacyScrollbarStyle() const
{
    return hasPseudoStyle(PseudoElementType::WebKitScrollbar) && !usesStandardScrollbarStyle();
}

inline bool ComputedStyle::shouldPlaceVerticalScrollbarOnLeft() const
{
    return !writingMode().isAnyLeftToRight();
}

inline bool ComputedStyle::specifiesColumns() const
{
    return !columnCount().isAuto() || !columnWidth().isAuto() || !hasInlineColumnAxis();
}

inline bool ComputedStyle::hasExplicitlySetBorderRadius() const
{
    return hasExplicitlySetBorderBottomLeftRadius()
        || hasExplicitlySetBorderBottomRightRadius()
        || hasExplicitlySetBorderTopLeftRadius()
        || hasExplicitlySetBorderTopRightRadius();
}

// MARK: - Derived used values

inline UserModify ComputedStyle::usedUserModify() const
{
    return effectiveInert() ? UserModify::ReadOnly : userModify();
}

inline PointerEvents ComputedStyle::usedPointerEvents() const
{
    return effectiveInert() ? PointerEvents::None : pointerEvents();
}

inline TransformStyle3D ComputedStyle::usedTransformStyle3D() const
{
    return transformStyleForcedToFlat() ? TransformStyle3D::Flat : transformStyle3D();
}

// The setters of everything read here update ComputedStyle::hasZeroEffectiveBorderWidths().
template<BoxSide side> struct UsedBorderWidthsAccessor {
    static Style::LineWidth get(const BorderData& data)
    {
        using namespace CSS::Literals;

        if (!data.edges[side].hasVisibleStyle())
            return 0_css_px;
        if (data.borderImage->borderImage.borderImageWidth.overridesBorderWidths()) {
            if (auto fixedBorderWidthValue = data.borderImage->borderImage.borderImageWidth.values[side].tryFixed())
                return Style::LineWidth { fixedBorderWidthValue->unresolvedValue() };
        }
        return data.edges[side].width;
    }
};

// The border widths after the used-value rules: zero for border style none or hidden (css-backgrounds-3),
// and the fixed -webkit-border-image width when it overrides the border width. Unzoomed style values.
// Code with a renderer reads the resolved widths through UsedStyle.
inline decltype(auto) effectiveBorderWidths(const ComputedStyle& style)
{
    return RectEdgesView<true, BorderData, UsedBorderWidthsAccessor, LineWidth> {
        .data = style.border()
    };
}

// MARK: - Other Predicates

inline bool ComputedStyle::breakOnlyAfterWhiteSpace() const
{
    return whiteSpaceCollapse() == WhiteSpaceCollapse::Preserve || whiteSpaceCollapse() == WhiteSpaceCollapse::PreserveBreaks || whiteSpaceCollapse() == WhiteSpaceCollapse::BreakSpaces || lineBreak() == LineBreak::AfterWhiteSpace;
}

inline bool ComputedStyle::breakWords() const
{
    return wordBreak() == WordBreak::BreakWord || overflowWrap() == OverflowWrap::BreakWord || overflowWrap() == OverflowWrap::Anywhere;
}

constexpr bool ComputedStyle::collapseWhiteSpace(WhiteSpaceCollapse mode)
{
    return mode == WhiteSpaceCollapse::Collapse || mode == WhiteSpaceCollapse::PreserveBreaks;
}

inline bool ComputedStyle::hasInlineColumnAxis() const
{
    auto axis = columnAxis();
    return axis == ColumnAxis::Auto || writingMode().isHorizontal() == (axis == ColumnAxis::Horizontal);
}

inline bool ComputedStyle::isCollapsibleWhiteSpace(char16_t character) const
{
    switch (character) {
    case ' ':
    case '\t':
        return collapseWhiteSpace();
    case '\n':
        return !preserveNewline();
    default:
        return false;
    }
}


constexpr bool ComputedStyle::preserveNewline(WhiteSpaceCollapse mode)
{
    return mode == WhiteSpaceCollapse::Preserve || mode == WhiteSpaceCollapse::PreserveBreaks || mode == WhiteSpaceCollapse::BreakSpaces;
}

inline bool ComputedStyle::isInterCharacterRubyPosition() const
{
    auto rubyPosition = this->rubyPosition();
    return rubyPosition == RubyPosition::InterCharacter || rubyPosition == RubyPosition::LegacyInterCharacter;
}

// MARK: has*() functions

inline bool ComputedStyle::hasBackground() const
{
    return visitedDependentUsedBackgroundColor().isVisible()
        || Style::hasImageInAnyLayer(backgroundLayers());
}

inline bool ComputedStyle::hasBorderShape() const
{
    return !borderShape().isNone();
}

inline bool ComputedStyle::hasBorderRadiusOrBorderShape() const
{
    return border().hasBorderRadius() || hasBorderShape();
}

inline bool ComputedStyle::hasBorderImageOutsets() const
{
    return !borderImageSource().isNone() && !borderImageOutset().isZero();
}

inline bool ComputedStyle::hasInFlowPosition() const
{
    return position() == PositionType::Relative || position() == PositionType::Sticky;
}

inline bool ComputedStyle::hasMarkers() const
{
    return !markerStart().isNone() || !markerMid().isNone() || !markerEnd().isNone();
}

inline bool ComputedStyle::hasMask() const
{
    return Style::hasImageInAnyLayer(maskLayers()) || !maskBorderSource().isNone();
}

inline bool ComputedStyle::hasOutline() const
{
    return !effectiveOutlineWidth(*this).isZero();
}

inline bool ComputedStyle::hasOutlineInVisualOverflow() const
{
    auto outlineWidth = effectiveOutlineWidth(*this);
    return !outlineWidth.isZero() && (outlineWidth.unresolvedValue() + effectiveOutlineOffset(*this).unresolvedValue()) > 0;
}

inline bool ComputedStyle::hasOutOfFlowPosition() const
{
    return position() == PositionType::Absolute || position() == PositionType::Fixed;
}

inline bool ComputedStyle::hasPositionedMask() const
{
    return Style::hasImageInAnyLayer(maskLayers());
}

inline bool ComputedStyle::hasStaticBlockPosition(bool horizontal) const
{
    return horizontal
        ? (top().isAuto() && bottom().isAuto())
        : (left().isAuto() && right().isAuto());
}

inline bool ComputedStyle::hasStaticInlinePosition(bool horizontal) const
{
    return horizontal
        ? (left().isAuto() && right().isAuto())
        : (top().isAuto() && bottom().isAuto());
}

inline bool ComputedStyle::hasTransformRelatedProperty() const
{
    return !transform().isNone()
        || !offsetPath().isNone()
        || !rotate().isNone()
        || !scale().isNone()
        || !translate().isNone()
        || transformStyle3D() == TransformStyle3D::Preserve3D
        || !perspective().isNone();
}

inline bool ComputedStyle::has3DTransformOperation() const
{
    return transform().has3DOperation()
        || translate().is3DOperation()
        || scale().is3DOperation()
        || rotate().is3DOperation();
}

inline bool ComputedStyle::hasUsedAppearance() const
{
    return usedAppearance() != StyleAppearance::None && usedAppearance() != StyleAppearance::Base;
}

inline bool ComputedStyle::hasUsedContentNone() const
{
    return content().isNone() || (content().isNormal() && (pseudoElementType() == PseudoElementType::Before || pseudoElementType() == PseudoElementType::After));
}

inline bool ComputedStyle::hasViewportConstrainedPosition() const
{
    return position() == PositionType::Fixed || position() == PositionType::Sticky;
}

inline bool ComputedStyle::hasPositiveStrokeWidth() const
{
    if (!hasExplicitlySetStrokeWidth())
        return textStrokeWidth().isPositive();
    return strokeWidth().isPossiblyPositive();
}

// MARK: is*() functions

inline bool ComputedStyle::isColumnFlexDirection() const
{
    return flexDirection() == FlexDirection::Column || flexDirection() == FlexDirection::ColumnReverse;
}

inline bool ComputedStyle::isRowFlexDirection() const
{
    return flexDirection() == FlexDirection::Row || flexDirection() == FlexDirection::RowReverse;
}

inline bool ComputedStyle::isReverseFlexDirection() const
{
    return flexDirection() == FlexDirection::RowReverse || flexDirection() == FlexDirection::ColumnReverse;
}

inline FlowMode ComputedStyle::flexFlowMode() const
{
    return { writingMode(), isRowFlexDirection() ? LogicalBoxAxis::Inline : LogicalBoxAxis::Block,
        { toAxisDirection(flexDirection()), toAxisDirection(flexWrap()) } };
}

inline bool ComputedStyle::isFixedTableLayout() const
{
    if (tableLayout() != TableLayoutType::Fixed)
        return false;

    // A table is in fixed mode unless its inline size is auto or max-content (https://drafts.csswg.org/css-tables-3/#in-fixed-mode).
    // A calc-size() over either keyword is not the keyword itself, so it is in fixed mode too.
    auto& logicalWidth = this->logicalWidth();
    if (logicalWidth.isCalcSize())
        return true;
    return !logicalWidth.isAuto() && !logicalWidth.isMaxContent();
}

inline bool ComputedStyle::isOverflowVisible() const
{
    return overflowX() == Overflow::Visible || overflowY() == Overflow::Visible;
}

inline bool ComputedStyle::isSkippedRootOrSkippedContent() const
{
    return usedContentVisibility() != ContentVisibility::Visible;
}

inline BackfaceVisibility ComputedStyle::backfaceVisibilityForSwift() const
{
    return ComputedStyleProperties::backfaceVisibility();
}

inline bool ComputedStyle::hasFilterForSwift() const
{
    return !filter().isNone();
}

inline bool ComputedStyle::filterHasReferenceFilterForSwift() const
{
    return filter().hasReferenceFilter();
}

inline bool ComputedStyle::filterHasFilterThatAffectsOpacityForSwift() const
{
    return filter().hasFilterThatAffectsOpacity();
}

inline bool ComputedStyle::filterHasFilterThatMovesPixelsForSwift() const
{
    return filter().hasFilterThatMovesPixels();
}

inline PositionType ComputedStyle::positionForSwift() const
{
    return ComputedStyleProperties::position();
}

inline std::optional<PseudoElementType> ComputedStyle::pseudoElementTypeForSwift() const
{
    return ComputedStyleBase::pseudoElementType();
}

inline Isolation ComputedStyle::isolationForSwift() const
{
    return ComputedStyleProperties::isolation();
}

inline bool ComputedStyle::usedZIndexIsAutoForSwift() const
{
    return usedZIndex().isAuto();
}

inline bool ComputedStyle::willChangeCanCreateStackingContextForSwift() const
{
    return willChange().canCreateStackingContext();
}

inline bool ComputedStyle::willChangeCanBeBackdropRootForSwift() const
{
    return willChange().canBeBackdropRoot();
}

inline bool ComputedStyle::willChangeCanTriggerCompositingForSwift() const
{
    return willChange().canTriggerCompositing();
}

inline bool ComputedStyle::willChangeCanTriggerCompositingOnInlineForSwift() const
{
    return willChange().canTriggerCompositingOnInline();
}

inline bool ComputedStyle::opacityIsTransparentForSwift() const
{
    return opacity().isTransparent();
}

inline Visibility ComputedStyle::visibilityForSwift() const
{
    return ComputedStyleProperties::visibility();
}

inline bool ComputedStyle::isForceHiddenForSwift() const
{
    return ComputedStyleBase::isForceHidden();
}

inline ContentVisibility ComputedStyle::usedContentVisibilityForSwift() const
{
    return ComputedStyleBase::usedContentVisibility();
}

inline bool ComputedStyle::hasSameUsedZIndexForSwift(const ComputedStyle& other) const
{
    return usedZIndex() == other.usedZIndex();
}

inline bool ComputedStyle::hasSameWritingModeForSwift(const ComputedStyle& other) const
{
    return writingMode() == other.writingMode();
}

inline bool ComputedStyle::viewTransitionNameIsNoneForSwift() const
{
    return viewTransitionName().isNone();
}

inline bool ComputedStyle::perspectiveIsNoneForSwift() const
{
    return perspective().isNone();
}

inline bool ComputedStyle::hasBorderRadiusForSwift() const
{
    return border().hasBorderRadius();
}

inline bool ComputedStyle::hasResizeForSwift() const
{
    return resize() != Resize::None;
}

inline bool ComputedStyle::displayIsNoneForSwift() const
{
    return display() == DisplayType::None;
}

inline bool ComputedStyle::scrollbarWidthIsNoneForSwift() const
{
    return scrollbarWidth() == Style::ScrollbarWidth::None;
}

inline StyleAppearance ComputedStyle::usedAppearanceForSwift() const
{
    return usedAppearance();
}

inline OverscrollBehavior ComputedStyle::overscrollBehaviorXForSwift() const
{
    return overscrollBehaviorX();
}

inline OverscrollBehavior ComputedStyle::overscrollBehaviorYForSwift() const
{
    return overscrollBehaviorY();
}

inline Overflow ComputedStyle::overflowXForSwift() const
{
    return overflowX();
}

inline Overflow ComputedStyle::overflowYForSwift() const
{
    return overflowY();
}

inline bool ComputedStyle::hasLegacyLineClampForSwift() const
{
    return hasLegacyLineClamp();
}

inline float ComputedStyle::usedZoomForSwift() const
{
    return usedZoom();
}

inline BoxSizing ComputedStyle::boxSizingForSwift() const
{
    return boxSizing();
}

inline Resize ComputedStyle::resizeForSwift() const
{
    return resize();
}

inline bool ComputedStyle::borderHasVisibleBorderForSwift() const
{
    return border().hasVisibleBorder();
}

inline bool ComputedStyle::borderHasNonRoundCornerShapeForSwift() const
{
    return border().hasNonRoundCornerShape();
}

inline bool ComputedStyle::hasImageInAnyBackgroundLayerForSwift() const
{
    return Style::hasImageInAnyLayer(backgroundLayers());
}

inline unsigned ComputedStyle::backgroundLayersUsedLengthForSwift() const
{
    return backgroundLayers().usedLength();
}

inline FillBox ComputedStyle::backgroundFirstLayerClipForSwift() const
{
    return backgroundLayers().usedFirst().clip();
}

inline bool ComputedStyle::boxShadowIsNoneForSwift() const
{
    return boxShadow().isNone();
}

inline bool ComputedStyle::backdropFilterHasReferenceFilterForSwift() const
{
    return backdropFilter().hasReferenceFilter();
}

inline bool ComputedStyle::objectViewBoxIsNoneForSwift() const
{
    return objectViewBox().isNone();
}

inline bool ComputedStyle::clipPathIsNoneForSwift() const
{
    return clipPath().isNone();
}

inline ObjectFit ComputedStyle::objectFitForSwift() const
{
    return objectFit();
}

inline ImageRendering ComputedStyle::imageRenderingForSwift() const
{
    return imageRendering();
}

inline void ComputedStyle::applyTranslateForSwift(TransformationMatrix& matrix, const FloatSize& boxSize) const
{
    translate().apply(matrix, boxSize, usedZoomForLength());
}

inline void ComputedStyle::applyScaleForSwift(TransformationMatrix& matrix, const FloatSize& boxSize) const
{
    scale().apply(matrix, boxSize, usedZoomForLength());
}

inline void ComputedStyle::applyRotateForSwift(TransformationMatrix& matrix, const FloatSize& boxSize) const
{
    rotate().apply(matrix, boxSize, usedZoomForLength());
}

inline void ComputedStyle::applyTransformForSwift(TransformationMatrix& matrix, const FloatSize& boxSize) const
{
    transform().apply(matrix, boxSize, usedZoomForLength());
}

inline FieldSizing ComputedStyle::fieldSizingForSwift() const
{
    return fieldSizing();
}

inline OutlineStyle ComputedStyle::outlineStyleForSwift() const
{
    return outlineStyle();
}

inline bool ComputedStyle::isListMarkerStyleForSwift() const
{
    return isListMarkerStyle();
}

inline bool ComputedStyle::hasAutoOrPercentHeightOrAutoWidthForSwift() const
{
    return width().isSizingKeywordOrAuto() || height().isSizingKeywordOrAuto() || height().isPercentOrCalculated();
}

inline bool ComputedStyle::borderHasBorderForSwift() const
{
    return border().hasBorder();
}

inline bool ComputedStyle::borderHasVisibleBorderDecorationForSwift() const
{
    return border().hasVisibleBorderDecoration();
}

inline bool ComputedStyle::borderImageSourceIsNoneForSwift() const
{
    return borderImageSource().isNone();
}

inline bool ComputedStyle::writingModeIsHorizontalForSwift() const
{
    return writingMode().isHorizontal();
}

inline WhiteSpaceCollapse ComputedStyle::whiteSpaceCollapseForSwift() const
{
    return whiteSpaceCollapse();
}

inline TextWrapMode ComputedStyle::textWrapModeForSwift() const
{
    return textWrapMode();
}

inline BreakInside ComputedStyle::breakInsideForSwift() const
{
    return breakInside();
}

inline BreakBetween ComputedStyle::breakBeforeForSwift() const
{
    return breakBefore();
}

inline BreakBetween ComputedStyle::breakAfterForSwift() const
{
    return breakAfter();
}

inline Style::Display ComputedStyle::displayForSwift() const
{
    return display();
}

inline Style::Display ComputedStyle::originalDisplayForSwift() const
{
    return originalDisplay();
}

inline bool ComputedStyle::alignContentIsNormalForSwift() const
{
    return alignContent().isNormal();
}

inline ColumnSpan ComputedStyle::columnSpanForSwift() const
{
    return columnSpan();
}

inline LineAlign ComputedStyle::lineAlignForSwift() const
{
    return lineAlign();
}

inline Style::PreferredSize ComputedStyle::logicalWidthForSwift() const
{
    return logicalWidth();
}

inline Style::PreferredSize ComputedStyle::logicalHeightForSwift() const
{
    return logicalHeight();
}

inline bool ComputedStyle::logicalTopIsAutoForSwift() const
{
    return logicalTop().isAuto();
}

inline bool ComputedStyle::logicalBottomIsAutoForSwift() const
{
    return logicalBottom().isAuto();
}

inline bool ComputedStyle::flexBasisIsAutoForSwift() const
{
    return flexBasis().isAuto();
}

inline bool ComputedStyle::hasFirstLetterPseudoStyleForSwift() const
{
    return hasPseudoStyle(PseudoElementType::FirstLetter);
}

inline std::optional<Style::PseudoElementIdentifier> ComputedStyle::pseudoElementIdentifierForSwift() const
{
    return pseudoElementIdentifier();
}

inline float ComputedStyle::deviceScaleFactorForSwift() const
{
    return deviceScaleFactor();
}

inline Float ComputedStyle::floatingForSwift() const
{
    return floating();
}

inline bool ComputedStyle::imageOrientationIsFromImageForSwift() const
{
    return imageOrientation() == Style::ImageOrientation::FromImage;
}

inline bool ComputedStyle::usedContainLayoutForSwift() const
{
    return usedContain().contains(Style::ContainValue::Layout);
}

inline Style::ContainerType ComputedStyle::containerTypeForSwift() const
{
    return containerType();
}

inline bool ComputedStyle::scrollSnapAlignIsNoneForSwift() const
{
    return scrollSnapAlign().isNone();
}

inline bool ComputedStyle::anchorNamesIsNoneForSwift() const
{
    return anchorNames().isNone();
}

inline bool ComputedStyle::positionTryFallbacksIsNoneForSwift() const
{
    return positionTryFallbacks().isNone();
}

inline bool ComputedStyle::shapeOutsideIsNoneForSwift() const
{
    return shapeOutside().isNone();
}

inline bool ComputedStyle::boxReflectIsNoneForSwift() const
{
    return boxReflect().isNone();
}

inline BoxOrient ComputedStyle::boxOrientForSwift() const
{
    return boxOrient();
}

inline BoxAlignment ComputedStyle::boxAlignForSwift() const
{
    return boxAlign();
}

inline Style::TextAlign ComputedStyle::textAlignForSwift() const
{
    return textAlign();
}

inline bool ComputedStyle::positionAreaIsNoneForSwift() const
{
    return positionArea().isNone();
}

// MARK: - Logical getters

// MARK: logical inset value aliases

inline const Style::InsetEdge& ComputedStyle::logicalTop() const
{
    return insetBefore();
}

inline const Style::InsetEdge& ComputedStyle::logicalRight() const
{
    return insetLogicalRight();
}

inline const Style::InsetEdge& ComputedStyle::logicalBottom() const
{
    return insetAfter();
}

inline const Style::InsetEdge& ComputedStyle::logicalLeft() const
{
    return insetLogicalLeft();
}

// MARK: logical aggregate border values

inline const BorderValue& ComputedStyle::borderBefore() const
{
    return borderBefore(writingMode());
}

inline const BorderValue& ComputedStyle::borderAfter() const
{
    return borderAfter(writingMode());
}

inline const BorderValue& ComputedStyle::borderStart() const
{
    return borderStart(writingMode());
}

inline const BorderValue& ComputedStyle::borderEnd() const
{
    return borderEnd(writingMode());
}

// MARK: logical aspect-ratio values

inline Style::Number<CSS::Nonnegative> ComputedStyle::aspectRatioLogicalHeight() const
{
    return writingMode().isHorizontal() ? aspectRatio().height() : aspectRatio().width();
}

inline Style::Number<CSS::Nonnegative> ComputedStyle::aspectRatioLogicalWidth() const
{
    return writingMode().isHorizontal() ? aspectRatio().width() : aspectRatio().height();
}

inline double ComputedStyle::logicalAspectRatio() const
{
    auto ratio = this->aspectRatio().tryRatio();
    ASSERT(ratio);

    if (writingMode().isHorizontal())
        return ratio->numerator.value / ratio->denominator.value;
    return ratio->denominator.value / ratio->numerator.value;
}

inline BoxSizing ComputedStyle::boxSizingForAspectRatio() const
{
    return aspectRatio().isAutoAndRatio() ? BoxSizing::ContentBox : boxSizing();
}


// MARK: logical grid values

inline const Style::GapGutter& ComputedStyle::gap(Style::GridTrackSizingDirection direction) const
{
    return direction == Style::GridTrackSizingDirection::Columns ? columnGap() : rowGap();
}

inline const Style::GridTrackSizes& ComputedStyle::gridAutoList(Style::GridTrackSizingDirection direction) const
{
    return direction == Style::GridTrackSizingDirection::Columns ? gridAutoColumns() : gridAutoRows();
}

inline const Style::GridPosition& ComputedStyle::gridItemEnd(Style::GridTrackSizingDirection direction) const
{
    return direction == Style::GridTrackSizingDirection::Columns ? gridItemColumnEnd() : gridItemRowEnd();
}

inline const Style::GridPosition& ComputedStyle::gridItemStart(Style::GridTrackSizingDirection direction) const
{
    return direction == Style::GridTrackSizingDirection::Columns ? gridItemColumnStart() : gridItemRowStart();
}

inline const Style::GridTemplateList& ComputedStyle::gridTemplateList(Style::GridTrackSizingDirection direction) const
{
    return direction == Style::GridTrackSizingDirection::Columns ? gridTemplateColumns() : gridTemplateRows();
}

} // namespace WebCore::Style
