/*
 * Copyright (C) 1999 Lars Knoll (knoll@kde.org)
 *           (C) 1999 Antti Koivisto (koivisto@kde.org)
 *           (C) 2005 Allan Sandfeld Jensen (kde@carewolf.com)
 *           (C) 2005, 2006 Samuel Weinig (sam.weinig@gmail.com)
 * Copyright (C) 2005-2026 Apple Inc. All rights reserved.
 * Copyright (C) 2010-2013 Google Inc. All rights reserved.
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
#include "BackgroundPainter.h"

#include "BorderPainter.h"
#include "BorderShape.h"
#include "CachedImage.h"
#include "ColorBlending.h"
#include "ContainerNodeInlines.h"
#include "FloatRoundedRect.h"
#include "GeometryUtilities.h"
#include "GraphicsContext.h"
#include "ImageBuffer.h"
#include "InlineIteratorInlineBox.h"
#include "NativeImage.h"
#include "ObjectSizeNegotiation.h"
#include "PaintInfo.h"
#include "RenderBoxInlines.h"
#include "RenderBoxModelObjectInlines.h"
#include "RenderCoreSwiftViews.h"
#include "RenderElementInlines.h"
#include "RenderElementStyleInlines.h"
#include "RenderImage.h"
#include "RenderLayer.h"
#include "RenderLayerBacking.h"
#include "RenderObjectInlines.h"
#include "RenderTableCell.h"
#include "RenderView.h"
#include "Settings.h"
#include "StyleBackgroundImageSizing.h"
#include "StyleBoxShadow.h"
#include "StyleMaskImageSizing.h"
#include "StylePrimitiveNumericTypes+Evaluation.h"
#include "TextBoxPainter.h"
#include <wtf/SetForScope.h>

#if ENABLE(AX_CUSTOM_COLOR_MODE)
#include <WebKitAdditions/AXCustomColorModeController.h>
#include <WebKitAdditions/BackgroundPainterAdditions.cpp>
#endif

namespace WebCore {

template<typename> struct FillLayerSizingKind;
template<> struct FillLayerSizingKind<Style::BackgroundLayer> {
    using type = Style::BackgroundImageSizing;
};
template<> struct FillLayerSizingKind<Style::MaskLayer> {
    using type = Style::MaskImageSizing;
};

template<typename Func>
static decltype(auto) visitFillLayer(const Style::BackgroundLayer* bg, const Style::MaskLayer* mask, Func&& func)
{
    if (bg)
        return func(*bg);
    RELEASE_ASSERT(mask);
    return func(*mask);
}

FillLayerProperties FillLayerView::properties(const RenderElement& renderer, bool checkOpaque) const
{
    return visitFillLayer(m_backgroundLayer, m_maskLayer, [&](const auto& layer) -> FillLayerProperties {
        RefPtr image = layer.image().tryStyleImage();
        auto sizeKind = FillLayerSizeKind::LengthSize;
        bool widthIsAuto = false;
        bool heightIsAuto = false;
        WTF::switchOn(layer.size(),
            [&](const CSS::Keyword::Cover&) {
                sizeKind = FillLayerSizeKind::Cover;
            },
            [&](const CSS::Keyword::Contain&) {
                sizeKind = FillLayerSizeKind::Contain;
            },
            [&](const Style::BackgroundSize::LengthSize& lengthSize) {
                widthIsAuto = lengthSize.width().isAuto();
                heightIsAuto = lengthSize.height().isAuto();
            }
        );
        return {
            .clip = layer.clip(),
            .origin = layer.origin(),
            .attachment = layer.attachment(),
            .blendMode = layer.blendMode(),
            .repeatX = layer.repeat().x(),
            .repeatY = layer.repeat().y(),
            .sizeKind = sizeKind,
            .compositeForPaintingNormal = layer.compositeForPainting(false),
            .compositeForPaintingLast = layer.compositeForPainting(true),
            .imageResolutionValue = image ? image->imageResolution().value : 1.0,
            .hasRepeatXY = layer.hasRepeatXY(),
            .sizeIsEmpty = layer.size().isEmpty(),
            .sizeWidthIsAuto = widthIsAuto,
            .sizeHeightIsAuto = heightIsAuto,
            .hasStyleImage = image != nullptr,
            .hasCachedImage = image && image->hasCachedImage(),
            .hasOpaqueImage = checkOpaque && layer.hasRepeatXY() && !layer.size().isEmpty() && layer.hasOpaqueImage(renderer),
            .imageCanRender = image && image->canRender(&renderer),
        };
    });
}

bool FillLayerView::canDrawAtSize(const RenderElement& renderer, LayoutSize size) const
{
    return visitFillLayer(m_backgroundLayer, m_maskLayer, [&](const auto& layer) {
        RefPtr image = layer.image().tryStyleImage();
        return image && image->canDrawAtSize(renderer, size);
    });
}

void FillLayerView::updateAsyncDecodingClient(const RenderBoxModelObject& renderer, bool add) const
{
    visitFillLayer(m_backgroundLayer, m_maskLayer, [&](const auto& layer) {
        if (RefPtr image = layer.image().tryStyleImage()) {
            if (add) {
                ASSERT(image->hasCachedImage());
                image->addClientWaitingForAsyncDecoding(renderer.styleImageClient());
            } else
                image->removeAllClientsWaitingForAsyncDecoding();
        }
    });
}

void FillLayerView::notifyDidPaintImageIfComplete(const RenderBoxModelObject& renderer, LayoutRect destinationRect) const
{
    visitFillLayer(m_backgroundLayer, m_maskLayer, [&](const auto& layer) {
        RefPtr bgImage = layer.image().tryStyleImage();
        if (!bgImage)
            return;
        if (RefPtr image = bgImage->cachedImage(); image && image->currentFrameIsComplete()) {
            if (auto styleable = Styleable::fromRenderer(renderer))
                renderer.document().didPaintImage(styleable->element, image, destinationRect);
        }
    });
}

LayoutPoint FillLayerView::evaluatePosition(LayoutSize availableSize, Style::ZoomFactor zoom) const
{
    return visitFillLayer(m_backgroundLayer, m_maskLayer, [&](const auto& layer) {
        return LayoutPoint {
            Style::evaluate<LayoutUnit>(layer.positionX(), availableSize.width(), zoom),
            Style::evaluate<LayoutUnit>(layer.positionY(), availableSize.height(), zoom)
        };
    });
}

FillLayerImageMetrics FillLayerView::imageMetrics(const RenderBoxModelObject& renderer, LayoutSize positioningAreaSize) const
{
    return visitFillLayer(m_backgroundLayer, m_maskLayer, [&](const auto& layer) -> FillLayerImageMetrics {
        using Layer = std::decay_t<decltype(layer)>;
        using Sizing = typename FillLayerSizingKind<Layer>::type;
        RefPtr image = layer.image().tryStyleImage();
        if (!image)
            return { positioningAreaSize, std::nullopt };
        Sizing layerSizing {
            positioningAreaSize,
            ObjectSizeNegotiation::SpecifiedSize::none(),
            ObjectSizeNegotiation::SizingConstraint::None
        };
        return {
            renderer.calculateImageIntrinsicDimensions(*image, layerSizing, RenderBoxModelObject::ScaleByUsedZoom::Yes),
            image->naturalDimensions(renderer, layerSizing).aspectRatio,
        };
    });
}

LayoutSize FillLayerView::resolveKeywordTileSize(LayoutSize positioningAreaSize, FloatSize aspectRatio, bool isContain) const
{
    return visitFillLayer(m_backgroundLayer, m_maskLayer, [&](const auto& layer) -> LayoutSize {
        using Layer = std::decay_t<decltype(layer)>;
        using Sizing = typename FillLayerSizingKind<Layer>::type;
        Sizing sizing {
            FloatSize { positioningAreaSize },
            ObjectSizeNegotiation::SpecifiedSize::none(),
            isContain ? ObjectSizeNegotiation::SizingConstraint::Contain : ObjectSizeNegotiation::SizingConstraint::Cover
        };
        auto naturalDimensions = NaturalDimensions {
            .width = std::nullopt,
            .height = std::nullopt,
            .aspectRatio = aspectRatio
        };
        return LayoutSize { sizing.resolve(naturalDimensions).size() };
    });
}

FillLayerSpecifiedSize FillLayerView::evaluateSpecifiedSize(LayoutSize availableSize, Style::ZoomFactor zoom) const
{
    return visitFillLayer(m_backgroundLayer, m_maskLayer, [&](const auto& layer) -> FillLayerSpecifiedSize {
        return WTF::switchOn(layer.size(),
            [&](const Style::BackgroundSize::LengthSize& lengthSize) -> FillLayerSpecifiedSize {
                auto evaluateDimension = [&](const auto& dimension, LayoutUnit available) -> std::optional<LayoutUnit> {
                    if (auto fixed = dimension.tryFixed())
                        return Style::evaluate<LayoutUnit>(*fixed, zoom);
                    if (dimension.isPercentOrCalculated())
                        return Style::evaluate<LayoutUnit>(dimension, available, zoom);
                    return std::nullopt;
                };
                return {
                    .width = evaluateDimension(lengthSize.width(), availableSize.width()),
                    .height = evaluateDimension(lengthSize.height(), availableSize.height())
                };
            },
            [](const auto&) -> FillLayerSpecifiedSize {
                return { };
            }
        );
    });
}

ImageDrawResult FillLayerView::drawTiledImage(NOESCAPE LentGraphicsContext context, const RenderBoxModelObject& renderer, const RenderElement& clientForBackgroundImage, NOESCAPE ConstPaintInfoView paintInfo, LayoutRect fullDestRect, LayoutSize fullTileSize, LayoutSize tileSizeWithoutPixelSnapping, LayoutRect dirtyDestRect, LayoutSize dirtyRelativePhase, LayoutSize dirtyTileSize, LayoutSize dirtySpaceSize, CompositeOperator compositeOp, BlendMode blendMode, bool isFirstLine) const
{
    return visitFillLayer(m_backgroundLayer, m_maskLayer, [&](const auto& layer) -> ImageDrawResult {
        using Layer = std::decay_t<decltype(layer)>;
        RefPtr bgImage = layer.image().tryStyleImage();
        if (!bgImage)
            return ImageDrawResult::DidNothing;

        // image-orientation does not apply to mask images (https://drafts.csswg.org/css-images-3/#propdef-image-orientation).
        auto orientation = [&] {
            if constexpr (std::is_same_v<Layer, Style::MaskLayer>)
                return ImageOrientation(ImageOrientation::Orientation::FromImage);
            else
                return renderer.imageOrientation();
        }();

        auto concreteObjectSize = ConcreteObjectSize::fixed(tileSizeWithoutPixelSnapping);

#if ENABLE(AX_CUSTOM_COLOR_MODE)
        auto invertContent = [&] {
            if (bgImage->drawsSVGImage())
                return AXCustomColorModeController::shouldInvertSVGImage(clientForBackgroundImage, *bgImage) ? InvertContent::Yes : InvertContent::No;
            if constexpr (std::is_same_v<Layer, Style::MaskLayer>)
                return InvertContent::No;
            if (AXCustomColorModeController::shouldForceInvertBitmapImage(clientForBackgroundImage, *bgImage))
                return InvertContent::Forced;
            return AXCustomColorModeController::shouldInvertBackgroundImage(clientForBackgroundImage, *bgImage, fullDestRect.size(), fullTileSize) ? InvertContent::Yes : InvertContent::No;
        };
#else
        UNUSED_PARAM(fullDestRect);
        UNUSED_PARAM(fullTileSize);
#endif

        auto& document = renderer.document();
        ImageDrawDescriptor descriptor {
            concreteObjectSize,
            compositeOp,
            blendMode,
            bgImage->decodingModeForImageDraw(renderer, *paintInfo),
            orientation,
            bgImage->interpolationQualityForImageDraw(*context, renderer, concreteObjectSize, &layer, fullTileSize),
            layer.maskMode() == Style::MaskMode::Luminance ? DrawLuminanceMask::Yes : DrawLuminanceMask::No,
            document.settings().imageSubsamplingEnabled() ? AllowImageSubsampling::Yes : AllowImageSubsampling::No,
#if ENABLE(AX_CUSTOM_COLOR_MODE)
            invertContent(),
#endif
            document.settings().showDebugBorders() ? ShowDebugBackground::Yes : ShowDebugBackground::No,
            document.settings().hdrAcceleratedApplyGainMapEnabled() ? AllowAcceleratedApplyGainMap::Yes : AllowAcceleratedApplyGainMap::No,
            (*paintInfo).paintBehavior.contains(PaintBehavior::DrawsHDRContent) ? DrawsHDRContent::Yes : DrawsHDRContent::No,
            renderer.style().dynamicRangeLimit().toPlatformDynamicRangeLimit()
        };

        return bgImage->drawTiled(*context, clientForBackgroundImage, descriptor, dirtyDestRect, toLayoutPoint(dirtyRelativePhase), dirtyTileSize, dirtySpaceSize, isFirstLine);
    });
}

namespace Paint {

namespace {
static const InlineIterator::InlineBoxIterator* s_activeInlineBoxIterator { nullptr };
static const UsedStyle* s_activeUsedStyle { nullptr };
}

static BackgroundPainter::InlineBoxInfo makeInlineBoxInfo(const RenderBoxModelObject& renderer, const InlineIterator::InlineBoxIterator& inlineBox)
{
    if (!inlineBox)
        return { };

    auto& inlineRenderer = inlineBox->renderer();
    auto& lastLayer = renderer.style().backgroundLayers().usedLast();
    bool canRender = lastLayer.hasImage() && lastLayer.image().tryStyleImage()->canRender(&inlineRenderer);

    return {
        .hasValue = true,
        .closedEdges = inlineBox->closedEdges(),
        .isFirstLine = inlineBox->lineBox().isFirst(),
        .isRootInlineBox = inlineBox->isRootInlineBox(),
        .hasAdjacentInlineBoxes = inlineBox->nextInlineBoxLineLeftward() || inlineBox->nextInlineBoxLineRightward(),
        .inlineRendererHasBorderRadius = inlineRenderer.usedStyle().hasBorderRadius(),
        .lastBackgroundLayerCanRenderForInlineRenderer = canRender,
    };
}

BackgroundImageGeometry::BackgroundImageGeometry(const LayoutRect& destinationRect, const LayoutSize& tileSizeWithoutPixelSnapping, const LayoutSize& tileSize, const LayoutSize& phase, const LayoutSize& spaceSize, bool fixedAttachment)
    : destinationRect(destinationRect)
    , destinationOrigin(destinationRect.location())
    , tileSizeWithoutPixelSnapping(tileSizeWithoutPixelSnapping)
    , tileSize(tileSize)
    , phase(phase)
    , spaceSize(spaceSize)
    , hasNonLocalGeometry(fixedAttachment)
{
}

BackgroundPainter::BackgroundPainter(RenderBoxModelObject& renderer, const PaintInfo& paintInfo)
    : m_renderer(renderer)
    , m_paintInfo(paintInfo)
{
    if (m_renderer.isDocumentElementRenderer())
        m_overrideClip = FillBox::NoClip;
}

void BackgroundPainter::paintBackground(const LayoutRect& paintRect, BleedAvoidance bleedAvoidance) const
{
    paintBackgroundImpl(m_renderer, ConstPaintInfoView { m_paintInfo }, m_overrideClip, m_overrideOrigin, paintRect, bleedAvoidance);
}

bool BackgroundPainter::paintsOwnBackground(const RenderBoxModelObject& renderer)
{
    return paintsOwnBackgroundImpl(renderer);
}

template<typename Layers>
void BackgroundPainter::paintFillLayersImpl(const Color& color, const Layers& fillLayers, Style::ZoomFactor zoom, const LayoutRect& rect, BleedAvoidance bleedAvoidance, CompositeOperator op, RenderElement* backgroundObject) const
{
    bool shouldDrawBackgroundInSeparateBuffer = false;

    Style::computeClipMax(fillLayers);

    for (auto& layer : fillLayers.usedValues()) {
        if (layer.blendMode() != BlendMode::Normal)
            shouldDrawBackgroundInSeparateBuffer = true;

        // Stop traversal when an opaque layer is encountered.
        if (layer.clipOccludesNextLayers()
            && layer.hasOpaqueImage(m_renderer)
            && layer.image().tryStyleImage()->canRender(&m_renderer)
            && layer.hasRepeatXY()
            && layer.blendMode() == BlendMode::Normal
            && !boxShadowShouldBeAppliedToBackground(m_renderer, rect.location(), bleedAvoidance, { }))
            break;
    }

    auto& context = m_paintInfo.context();
    auto baseBgColorUsage = BaseBackgroundColorUse;

    if (shouldDrawBackgroundInSeparateBuffer) {
        paintFillLayerImpl(color, FillLayerToPaint<typename Layers::value_type> { .layer = fillLayers.usedLast(), .isLast = true, .zoom = zoom }, rect, bleedAvoidance, { }, { }, op, backgroundObject, BaseBackgroundColorOnly);
        baseBgColorUsage = BaseBackgroundColorSkip;
        context.beginTransparencyLayer(1);
    }

    for (auto& layer : fillLayers.usedValues() | std::views::reverse)
        paintFillLayerImpl(color, FillLayerToPaint<typename Layers::value_type> { .layer = layer, .isLast = &layer == &fillLayers.usedLast(), .zoom = zoom }, rect, bleedAvoidance, { }, { }, op, backgroundObject, baseBgColorUsage);

    if (shouldDrawBackgroundInSeparateBuffer)
        context.endTransparencyLayer();
}

void BackgroundPainter::paintFillLayers(const Color& c, const Style::BackgroundLayers& fillLayers, Style::ZoomFactor zoom, const LayoutRect& rect, BleedAvoidance bleedAvoidance, CompositeOperator op, RenderElement* backgroundObject) const
{
    paintFillLayersImpl(c, fillLayers, zoom, rect, bleedAvoidance, op, backgroundObject);
}

void BackgroundPainter::paintFillLayers(const Color& c, const Style::MaskLayers& fillLayers, Style::ZoomFactor zoom, const LayoutRect& rect, BleedAvoidance bleedAvoidance, CompositeOperator op, RenderElement* backgroundObject) const
{
    paintFillLayersImpl(c, fillLayers, zoom, rect, bleedAvoidance, op, backgroundObject);
}

template<typename Layer>
void BackgroundPainter::paintFillLayerImpl(const Color& c, const FillLayerToPaint<Layer>& layer, const LayoutRect& rect, BleedAvoidance bleedAvoidance, const InlineIterator::InlineBoxIterator& inlineBoxIterator, const LayoutRect& backgroundImageStrip, CompositeOperator op, RenderElement* backgroundObject, BaseBackgroundColorUsage baseBgColorUsage) const
{
    SetForScope activeInlineBox(s_activeInlineBoxIterator, &inlineBoxIterator);
    paintFillLayerSwiftImpl(m_renderer, ConstPaintInfoView { m_paintInfo }, m_overrideClip, m_overrideOrigin, c, FillLayerView { layer.layer }, layer.isLast, layer.zoom, rect, bleedAvoidance, makeInlineBoxInfo(m_renderer, inlineBoxIterator), backgroundImageStrip, op, backgroundObject, baseBgColorUsage);
}

void BackgroundPainter::paintFillLayer(const Color& c, const FillLayerToPaint<Style::BackgroundLayer>& layer, const LayoutRect& rect, BleedAvoidance bleedAvoidance, const InlineIterator::InlineBoxIterator& inlineBoxIterator, const LayoutRect& backgroundImageStrip, CompositeOperator op, RenderElement* backgroundObject, BaseBackgroundColorUsage baseBgColorUsage) const
{
    paintFillLayerImpl(c, layer, rect, bleedAvoidance, inlineBoxIterator, backgroundImageStrip, op, backgroundObject, baseBgColorUsage);
}

void BackgroundPainter::paintFillLayer(const Color& c, const FillLayerToPaint<Style::MaskLayer>& layer, const LayoutRect& rect, BleedAvoidance bleedAvoidance, const InlineIterator::InlineBoxIterator& inlineBoxIterator, const LayoutRect& backgroundImageStrip, CompositeOperator op, RenderElement* backgroundObject, BaseBackgroundColorUsage baseBgColorUsage) const
{
    paintFillLayerImpl(c, layer, rect, bleedAvoidance, inlineBoxIterator, backgroundImageStrip, op, backgroundObject, baseBgColorUsage);
}

void BackgroundPainter::clipRoundedInnerRect(GraphicsContext& context, const FloatRoundedRect& clipRect)
{
    clipRoundedInnerRectImpl(LentGraphicsContext { context }, clipRect);
}

template<typename Layer>
BackgroundImageGeometry BackgroundPainter::calculateFillLayerImageGeometryImpl(const RenderBoxModelObject& renderer, const RenderLayerModelObject* paintContainer, const Layer& fillLayer, Style::ZoomFactor zoom, const LayoutPoint& paintOffset, const LayoutRect& borderBoxRect, std::optional<FillBox> overrideOrigin)
{
    return calculateFillLayerImageGeometrySwiftImpl(renderer, paintContainer, FillLayerView { fillLayer }, zoom, paintOffset, borderBoxRect, overrideOrigin);
}

BackgroundImageGeometry BackgroundPainter::calculateFillLayerImageGeometry(const RenderBoxModelObject& renderer, const RenderLayerModelObject* paintContainer, const Style::BackgroundLayer& fillLayer, Style::ZoomFactor zoom, const LayoutPoint& paintOffset, const LayoutRect& borderBoxRect, std::optional<FillBox> overrideOrigin)
{
    return calculateFillLayerImageGeometryImpl(renderer, paintContainer, fillLayer, zoom, paintOffset, borderBoxRect, overrideOrigin);
}

BackgroundImageGeometry BackgroundPainter::calculateFillLayerImageGeometry(const RenderBoxModelObject& renderer, const RenderLayerModelObject* paintContainer, const Style::MaskLayer& fillLayer, Style::ZoomFactor zoom, const LayoutPoint& paintOffset, const LayoutRect& borderBoxRect, std::optional<FillBox> overrideOrigin)
{
    return calculateFillLayerImageGeometryImpl(renderer, paintContainer, fillLayer, zoom, paintOffset, borderBoxRect, overrideOrigin);
}

void BackgroundPainter::paintBoxShadow(const LayoutRect& paintRect, const UsedStyle& usedStyle, Style::ShadowStyle shadowStyle, RectEdges<bool> closedEdges) const
{
    SetForScope activeUsedStyle(s_activeUsedStyle, &usedStyle);
    paintBoxShadowImpl(m_renderer, ConstPaintInfoView { m_paintInfo }, paintRect, shadowStyle, closedEdges);
}

bool BackgroundPainter::boxShadowShouldBeAppliedToBackground(const RenderBoxModelObject& renderer, const LayoutPoint& paintOffset, BleedAvoidance bleedAvoidance, const InlineIterator::InlineBoxIterator& inlineBox)
{
    if (!boxShadowShouldBeAppliedToBackgroundImpl(renderer, paintOffset, bleedAvoidance, makeInlineBoxInfo(renderer, inlineBox)))
        return false;

    if (auto* imageRenderer = dynamicDowncast<RenderImage>(renderer))
        return !const_cast<RenderImage&>(*imageRenderer).backgroundIsKnownToBeObscured(paintOffset);

    return true;
}

const Document& BackgroundPainter::document() const
{
    return m_renderer.document();
}

const RenderView& BackgroundPainter::view() const
{
    return m_renderer.view();
}

static Color resolveBoxShadowColor(const Style::ComputedStyle& style, const Style::BoxShadow& shadow)
{
    Style::ColorResolver colorResolver { style };
#if ENABLE(AX_CUSTOM_COLOR_MODE)
    return AXCustomColorModeController::shadowColor(colorResolver, style, shadow);
#else
    return colorResolver.colorResolvingCurrentColorApplyingColorFilter(shadow.color);
#endif
}

BackgroundPainter::BackgroundStyleInfo BackgroundPainter::backgroundStyleInfo(const RenderBoxModelObject& renderer)
{
    auto& style = renderer.style();
    auto& shadows = style.boxShadow();
    bool hasSingleNonInsetZeroSpread = shadows.size() == 1 && !Style::isInset(shadows[0]) && shadows[0].spread.isZero();
    auto& layers = style.backgroundLayers();
    auto& lastLayer = layers.usedLast();
    return {
        .lastLayerClip = lastLayer.clip(),
        .lastLayerAttachment = lastLayer.attachment(),
        .hasSingleNonInsetZeroSpreadBoxShadow = hasSingleNonInsetZeroSpread,
        .lastLayerHasImage = lastLayer.hasImage(),
        .firstLayerSizeIsEmpty = layers.usedFirst().size().isEmpty(),
        .usesEconomyPrintColorAdjust = style.printColorAdjust() == PrintColorAdjust::Economy,
    };
}

void BackgroundPainter::paintBackgroundLayersForStyleOwner(RenderBoxModelObject& renderer, NOESCAPE ConstPaintInfoView paintInfo, OptionalFillBox overrideClip, OptionalFillBox overrideOrigin, Color color, const RenderElement& styleOwner, LayoutRect rect, BleedAvoidance bleedAvoidance, CompositeOperator op, RenderElement* backgroundObject)
{
    BackgroundPainter painter { renderer, *paintInfo };
    painter.m_overrideClip = overrideClip;
    painter.m_overrideOrigin = overrideOrigin;
    auto& style = styleOwner.style();
    painter.paintFillLayers(color, style.backgroundLayers(), style.usedZoomForLength(), rect, bleedAvoidance, op, backgroundObject);
}

std::optional<GraphicsDropShadow> BackgroundPainter::firstNonInsetBoxShadowForBackground(const RenderBoxModelObject& renderer)
{
    auto& style = renderer.style();
    auto& shadows = style.boxShadow();
    if (shadows.isNone() || Style::isInset(shadows[0]))
        return std::nullopt;
    auto& shadow = shadows[0];
    auto zoomFactor = style.usedZoomForLength();
    FloatSize shadowOffset {
        static_cast<float>(shadow.location.x().resolveZoom(zoomFactor)),
        static_cast<float>(shadow.location.y().resolveZoom(zoomFactor))
    };
    return GraphicsDropShadow { shadowOffset, shadow.blur.resolveZoom(zoomFactor), resolveBoxShadowColor(style, shadow), shadow.isWebkitBoxShadow ? ShadowRadiusMode::Legacy : ShadowRadiusMode::Default };
}

BorderShape BackgroundPainter::shapeForBorderRect(const RenderBoxModelObject& renderer, LayoutRect rect, BorderShape::BoolEdges closedEdges)
{
    return BorderShape::shapeForBorderRect(renderer.usedStyle(), rect, closedEdges);
}

std::optional<Path> BackgroundPainter::pathForBorderArea(const RenderBoxModelObject& renderer, LayoutRect rect, float deviceScaleFactor, BorderShape::BoolEdges closedEdges)
{
    return BorderPainter::pathForBorderArea(rect, renderer.usedStyle(), deviceScaleFactor, closedEdges);
}

void BackgroundPainter::fillBorderShape(const BorderShape& shape, NOESCAPE LentGraphicsContext context, Color color, float deviceScaleFactor, bool isInner)
{
    if (isInner)
        shape.fillInnerShape(*context, color, deviceScaleFactor);
    else
        shape.fillOuterShape(*context, color, deviceScaleFactor);
}

void BackgroundPainter::clipBorderShape(const BorderShape& shape, NOESCAPE LentGraphicsContext context, float deviceScaleFactor, BorderShapeClipKind kind)
{
    switch (kind) {
    case BorderShapeClipKind::Outer:
        shape.clipToOuterShape(*context, deviceScaleFactor);
        break;
    case BorderShapeClipKind::Inner:
        shape.clipToInnerShape(*context, deviceScaleFactor);
        break;
    case BorderShapeClipKind::OutOuter:
        shape.clipOutOuterShape(*context, deviceScaleFactor);
        break;
    }
}

void BackgroundPainter::fillRectWithInnerHoleShape(const BorderShape& shape, NOESCAPE LentGraphicsContext context, LayoutRect outerRect, Color color, float deviceScaleFactor)
{
    shape.fillRectWithInnerHoleShape(*context, outerRect, color, deviceScaleFactor);
}

void BackgroundPainter::paintAXSurfaceHairlineIfNecessary(NOESCAPE LentGraphicsContext context, const RenderBoxModelObject& renderer, LayoutRect paintRect)
{
#if ENABLE(AX_CUSTOM_COLOR_MODE)
    BackgroundPainterAdditions::paintAXSurfaceHairlineIfNecessary(*context, renderer, paintRect);
#else
    UNUSED_PARAM(context);
    UNUSED_PARAM(renderer);
    UNUSED_PARAM(paintRect);
#endif
}

void BackgroundPainter::paintMaskingClipContent(RenderBoxModelObject& renderer, NOESCAPE LentGraphicsContext context, LayoutRect borderRect, FloatRect paintRect, LayoutRect scrolledPaintRect, MaskingClipPaintKind paintKind)
{
    const auto& inlineBoxIterator = s_activeInlineBoxIterator ? *s_activeInlineBoxIterator : InlineIterator::InlineBoxIterator { };
    if (paintKind != MaskingClipPaintKind::Text) {
        auto borderPaintInfo = PaintInfo { *context, LayoutRect { paintRect }, PaintPhase::BlockBackground, PaintBehavior::ForceBlackBorder };
        BorderPainter { renderer, borderPaintInfo }.paintBorder(borderRect, renderer.usedStyle());
    }
    if (paintKind != MaskingClipPaintKind::BorderArea)
        renderer.paintMaskForTextFillBox(*context, paintRect, inlineBoxIterator, scrolledPaintRect);
}

bool BackgroundPainter::paintAndClipMaskBufferForPDF(RenderBoxModelObject& renderer, NOESCAPE LentGraphicsContext context, LayoutRect borderRect, FloatRect transparencyLayerBounds, float printBufferResolution, LayoutRect scrolledPaintRect, MaskingClipPaintKind paintKind)
{
    RefPtr maskImage = (*context).createImageBuffer(transparencyLayerBounds.size(), printBufferResolution);
    if (!maskImage)
        return false;

    auto& maskContext = maskImage->context();
    maskContext.translate(-transparencyLayerBounds.location());
    paintMaskingClipContent(renderer, LentGraphicsContext { maskContext }, borderRect, transparencyLayerBounds, scrolledPaintRect, paintKind);

    RefPtr maskNativeImage = ImageBuffer::sinkIntoNativeImage(WTF::move(maskImage));
    if (!maskNativeImage)
        return false;
    (*context).clipToNativeImage(*maskNativeImage, transparencyLayerBounds);
    return true;
}

BackgroundPainter::ActiveUsedStyleInfo BackgroundPainter::activeUsedStyleInfo(OptionSet<PaintBehavior> paintBehavior)
{
    RELEASE_ASSERT(s_activeUsedStyle);
    auto& style = s_activeUsedStyle->computedStyle();
    return {
        .boxShadowCount = style.boxShadow().size(),
        .hasBorderRadiusOrBorderShape = s_activeUsedStyle->hasBorderRadius() || style.hasBorderShape(),
        .hasOpaqueBackground = style.visitedDependentUsedBackgroundColorApplyingColorFilter(paintBehavior).isOpaque(),
    };
}

BackgroundPainter::ResolvedBoxShadow BackgroundPainter::activeUsedStyleResolvedBoxShadowAt(size_t index)
{
    RELEASE_ASSERT(s_activeUsedStyle);
    auto& style = s_activeUsedStyle->computedStyle();
    auto& shadow = style.boxShadow()[index];
    auto zoomFactor = style.usedZoomForLength();
    return {
        .offset = LayoutSize(shadow.location.x().resolveZoom(zoomFactor), shadow.location.y().resolveZoom(zoomFactor)),
        .paintingExtent = Style::paintingExtent(shadow, zoomFactor),
        .spread = LayoutUnit(shadow.spread.resolveZoom(zoomFactor)),
        .blurRadius = shadow.blur.resolveZoom(zoomFactor),
        .color = resolveBoxShadowColor(style, shadow),
        .shadowStyle = Style::shadowStyle(shadow),
        .isWebkitBoxShadow = shadow.isWebkitBoxShadow,
    };
}

BorderShape BackgroundPainter::activeUsedStyleShapeForBorderRect(LayoutRect paintRect, BorderShape::BoolEdges closedEdges)
{
    RELEASE_ASSERT(s_activeUsedStyle);
    return BorderShape::shapeForBorderRect(*s_activeUsedStyle, paintRect, closedEdges);
}

BorderShape BackgroundPainter::activeUsedStyleShapeForOffsetRect(LayoutRect borderRect, LayoutRect offsetRect, BorderShape::LayoutUnitEdges edgeWidths, BorderShape::BoolEdges closedEdges)
{
    RELEASE_ASSERT(s_activeUsedStyle);
    return BorderShape::shapeForOffsetRect(*s_activeUsedStyle, borderRect, offsetRect, edgeWidths, closedEdges);
}

} // namespace Paint
} // namespace WebCore
