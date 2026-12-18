/*
 * Copyright (C) 1999 Lars Knoll (knoll@kde.org)
 *           (C) 1999 Antti Koivisto (koivisto@kde.org)
 *           (C) 2005 Allan Sandfeld Jensen (kde@carewolf.com)
 *           (C) 2005, 2006 Samuel Weinig (sam.weinig@gmail.com)
 * Copyright (C) 2005-2022 Apple Inc. All rights reserved.
 * Copyright (C) 2010 Google Inc. All rights reserved.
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
#include "BorderPainter.h"

#include "BorderData.h"
#include "BorderEdge.h"
#include "BorderShape.h"
#include "GraphicsContext.h"
#include "NinePieceImagePainter.h"
#include "PaintInfo.h"
#include "RenderBoxModelObject.h"
#include "RenderCoreSwiftViews.h"
#include "RenderElementInlines.h"
#include "RenderObjectDocument.h"
#include "StyleBorderImageSizing.h"
#include "StyleComputedStyle+GettersInlines.h"
#include "StyleMaskBorderSizing.h"
#include "UsedStyle.h"

namespace WebCore {
namespace Paint {

template<typename> struct NinePieceImageSizingKind;
template<> struct NinePieceImageSizingKind<Style::BorderImage> { using type = Style::BorderImageSizing; };
template<> struct NinePieceImageSizingKind<Style::MaskBorder> { using type = Style::MaskBorderSizing; };

BorderPainter::BorderPainter(const RenderElement& renderer, const PaintInfo& paintInfo)
    : m_renderer(renderer)
    , m_paintInfo(paintInfo)
{
}

std::optional<Path> BorderPainter::pathForBorderArea(const LayoutRect& rect, const UsedStyle& usedStyle, float deviceScaleFactor, RectEdges<bool> closedEdges)
{
    auto edges = borderEdges(usedStyle, deviceScaleFactor, closedEdges);
    if (!decorationHasAllSimpleEdgesImpl(edges))
        return std::nullopt;

    auto borderShape = BorderShape::shapeForBorderRect(usedStyle, rect, closedEdges);
    return borderShape.pathForBorderArea(deviceScaleFactor);
}

LayoutRect shrinkRectByOneDevicePixel(const GraphicsContext& context, const LayoutRect& rect, float devicePixelRatio)
{
    return BorderPainter::shrinkRectByOneDevicePixelImpl(context.getCTM(), rect, devicePixelRatio);
}

bool BorderPainter::decorationHasAllSolidEdges(const RectEdges<BorderEdge>& edges)
{
    return decorationHasAllSolidEdgesImpl(edges);
}

void BorderPainter::paintBorder(const LayoutRect& rect, const UsedStyle& usedStyle, BleedAvoidance bleedAvoidance, RectEdges<bool> closedEdges) const
{
    auto& style = usedStyle.computedStyle();
    auto& graphicsContext = m_paintInfo.context();

    if (graphicsContext.paintingDisabled())
        return;

    auto paintsBorderImage = [&](LayoutRect rect, const Style::BorderImage& borderImage) {
        auto image = borderImage.source().tryImage();
        if (!image)
            return false;

        if (!protect(image->value)->isLoaded(m_renderer.ptr()))
            return false;

        if (!protect(image->value)->canRender(m_renderer.ptr()))
            return false;

        auto rectWithOutsets = rect;
        rectWithOutsets.expand(style.imageOutsets(borderImage, style.deviceScaleFactor()));
        return !rectWithOutsets.isEmpty();
    };

    if (rect.isEmpty() && !paintsBorderImage(rect, style.borderImage()))
        return;

    auto rectToClipOut = const_cast<RenderElement&>(m_renderer.get()).paintRectToClipOutFromBorder(rect);
    bool appliedClipAlready = !rectToClipOut.isEmpty();
    GraphicsContextStateSaver stateSave(graphicsContext, appliedClipAlready);
    if (!rectToClipOut.isEmpty())
        graphicsContext.clipOut(snapRectToDevicePixels(rectToClipOut, document().deviceScaleFactor()));

    // border-image is not affected by border-radius.
    if (paintNinePieceImage(rect, usedStyle, style.borderImage()))
        return;

    auto [shape, edges] = [&] {
        switch (bleedAvoidance) {
        case BleedAvoidance::None:
        case BleedAvoidance::ShrinkBackground:
        case BleedAvoidance::UseTransparencyLayer:
            return std::tuple<BorderShape, BorderEdges> {
                BorderShape::shapeForBorderRect(usedStyle, rect, closedEdges),
                borderEdges(usedStyle, document().deviceScaleFactor(), closedEdges, { }, m_paintInfo.paintBehavior.contains(PaintBehavior::ForceBlackBorder))
            };

        case BleedAvoidance::BackgroundOverBorder: {
            // Shrink the inner edge so there's no gap between the border and the background, which will be painted atop.
            auto shrinkAmount = sizeForDevicePixelImpl(m_paintInfo.context().getCTM(), document().deviceScaleFactor());
            auto edges = borderEdges(usedStyle, document().deviceScaleFactor(), closedEdges, shrinkAmount, m_paintInfo.paintBehavior.contains(PaintBehavior::ForceBlackBorder));
            auto borderWidths = RectEdges<LayoutUnit> {
                edges.top().width(),
                edges.right().width(),
                edges.bottom().width(),
                edges.left().width()
            };

            return std::tuple<BorderShape, BorderEdges> {
                BorderShape::shapeForBorderRect(usedStyle, rect, borderWidths, closedEdges),
                WTF::move(edges)
            };
        }
        }

        return std::tuple<BorderShape, BorderEdges> { BorderShape({ }, { 0_lu }), { } };
    }();

    paintBorderSidesImpl(LentGraphicsContext { graphicsContext }, m_paintInfo.rect, BorderShapeView { shape }, edges, bleedAvoidance, closedEdges, appliedClipAlready, style.writingMode(), document().deviceScaleFactor());
}

void BorderPainter::paintSides(const BorderShape& borderShape, const Sides& sides) const
{
    SidesData data {
        .edges = sides.edges,
        .haveAllSolidEdges = sides.haveAllSolidEdges,
        .outerEdgeIsRectangular = sides.outerEdgeIsRectangular,
        .innerEdgeIsRectangular = sides.innerEdgeIsRectangular,
        .bleedAvoidance = sides.bleedAvoidance,
        .closedEdges = sides.closedEdges,
        .appliedClipAlready = sides.appliedClipAlready,
        .relevantSideForBorderShape = sides.relevantSideForBorderShape,
    };
    paintSidesImpl(LentGraphicsContext { m_paintInfo.context() }, m_paintInfo.rect, BorderShapeView { borderShape }, data, document().deviceScaleFactor());
}

template<typename T>
bool BorderPainter::paintNinePieceImageImpl(const LayoutRect& rect, const UsedStyle& usedStyle, const T& ninePieceImage, CompositeOperator op) const
{
    auto& style = usedStyle.computedStyle();
    auto image = ninePieceImage.source().tryStyleImage();
    if (!image)
        return false;

    if (!image->isLoaded(m_renderer.ptr()))
        return true; // Never paint a nine-piece image incrementally, but don't paint the fallback borders either.

    if (!image->canRender(m_renderer.ptr()))
        return false;

    CheckedPtr modelObject = dynamicDowncast<RenderBoxModelObject>(m_renderer);
    if (!modelObject)
        return false;

    // FIXME: border-image is broken with full page zooming when tiling has to happen, since the tiling function
    // doesn't have any understanding of the zoom that is in effect on the tile.
    float deviceScaleFactor = document().deviceScaleFactor();

    LayoutRect rectWithOutsets = rect;
    rectWithOutsets.expand(style.imageOutsets(ninePieceImage, deviceScaleFactor));
    LayoutRect destination = LayoutRect(snapRectToDevicePixels(rectWithOutsets, deviceScaleFactor));

    using Sizing = typename NinePieceImageSizingKind<T>::type;

    auto source = modelObject->calculateImageIntrinsicDimensions(*image, Sizing { destination.size() }, RenderBoxModelObject::ScaleByUsedZoom::No);

    ImageDrawDescriptor descriptor {
        ConcreteObjectSize::fixed(FloatSize(source)),
        op,
        m_renderer->imageOrientation(),
        m_paintInfo.paintBehavior.contains(PaintBehavior::DrawsHDRContent) ? DrawsHDRContent::Yes : DrawsHDRContent::No,
        style.dynamicRangeLimit().toPlatformDynamicRangeLimit()
    };

    NinePieceImagePainter::paint(ninePieceImage, m_paintInfo.context(), m_renderer, usedStyle, destination, source, deviceScaleFactor, descriptor);
    return true;
}

bool BorderPainter::paintNinePieceImage(const LayoutRect& rect, const UsedStyle& usedStyle, const Style::BorderImage& borderImage, CompositeOperator op) const
{
    return paintNinePieceImageImpl(rect, usedStyle, borderImage, op);
}

bool BorderPainter::paintNinePieceImage(const LayoutRect& rect, const UsedStyle& usedStyle, const Style::MaskBorder& maskBorder, CompositeOperator op) const
{
    return paintNinePieceImageImpl(rect, usedStyle, maskBorder, op);
}

void BorderPainter::drawLineForBoxSide(GraphicsContext& graphicsContext, const Document& document, const FloatRect& rect, BoxSide side, Color color, BorderStyle borderStyle, float adjacentWidth1, float adjacentWidth2, bool antialias)
{
    drawLineForBoxSideImpl(LentGraphicsContext { graphicsContext }, document.deviceScaleFactor(), rect, side, color, borderStyle, adjacentWidth1, adjacentWidth2, antialias);
}

bool BorderPainter::shouldAntialiasLines(GraphicsContext& context)
{
    return shouldAntialiasLinesImpl(LentGraphicsContext { context });
}

const Document& BorderPainter::document() const
{
    return m_renderer->document();
}

} // namespace Paint
} // namespace WebCore
