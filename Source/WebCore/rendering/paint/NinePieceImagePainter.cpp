/*
 * Copyright (C) 2000 Lars Knoll (knoll@kde.org)
 *           (C) 2000 Antti Koivisto (koivisto@kde.org)
 *           (C) 2000 Dirk Mueller (mueller@kde.org)
 * Copyright (C) 2003-2017 Apple Inc. All rights reserved.
 * Copyright (C) 2025-2026 Samuel Weinig <sam@webkit.org>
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
#include "NinePieceImagePainter.h"

#include "BoxExtents.h"
#include "GraphicsContext.h"
#include "ImageDrawDescriptor.h"
#include "ImageQualityController.h"
#include "LayoutRect.h"
#include "NinePieceGeometry.h"
#include "RenderStyleConstants.h"
#include "StyleComputedStyle+GettersInlines.h"
#include "StyleImage.h"
#include "StylePrimitiveNumericTypes+Evaluation.h"
#include "UsedStyle.h"

#if ENABLE(AX_CUSTOM_COLOR_MODE)
#include <WebKitAdditions/AXCustomColorModeController.h>
#endif

namespace WebCore {
namespace Paint {

template<typename WidthValue>
static LayoutUnit computeSlice(const WidthValue& length, LayoutUnit width, LayoutUnit slice, LayoutUnit extent, const Style::ZoomFactor& zoom)
{
    return WTF::switchOn(length,
        [&](const typename WidthValue::LengthPercentage& value) {
            return Style::evaluate<LayoutUnit>(value, extent, zoom);
        },
        [&](const typename WidthValue::Number& value) {
            return LayoutUnit { value.value * width };
        },
        [&](const CSS::Keyword::Auto&) {
            return slice;
        }
    );
}

template<typename WidthValues>
static LayoutBoxExtent computeSlices(const LayoutSize& size, const WidthValues& widths, const FloatBoxExtent& borderWidths, const LayoutBoxExtent& slices, const Style::ZoomFactor& zoom)
{
    return {
        computeSlice(widths.values.top(),    LayoutUnit(borderWidths.top()),    slices.top(),    size.height(), zoom),
        computeSlice(widths.values.right(),  LayoutUnit(borderWidths.right()),  slices.right(),  size.width(), zoom),
        computeSlice(widths.values.bottom(), LayoutUnit(borderWidths.bottom()), slices.bottom(), size.height(), zoom),
        computeSlice(widths.values.left(),   LayoutUnit(borderWidths.left()),   slices.left(),   size.width(), zoom),
    };
}

template<typename SliceValues>
static LayoutBoxExtent computeSlices(const LayoutSize& size, const SliceValues& slices, Style::Resolution<> resolution)
{
    return {
        LayoutUnit { std::min(size.height(),  Style::evaluate<LayoutUnit>(slices.values.top(),    size.height())) * resolution.value },
        LayoutUnit { std::min(size.width(),   Style::evaluate<LayoutUnit>(slices.values.right(),  size.width()))  * resolution.value },
        LayoutUnit { std::min(size.height(),  Style::evaluate<LayoutUnit>(slices.values.bottom(), size.height())) * resolution.value },
        LayoutUnit { std::min(size.width(),   Style::evaluate<LayoutUnit>(slices.values.left(),   size.width()))  * resolution.value },
    };
}

template<typename T>
void NinePieceImagePainter::paintImpl(const T& ninePieceImage, GraphicsContext& graphicsContext, const RenderElement& renderer, const UsedStyle& usedStyle, const LayoutRect& destination, const LayoutSize& source, float deviceScaleFactor, ImageDrawDescriptor descriptor)
{
    auto styleImage = ninePieceImage.source().tryStyleImage();
    ASSERT(styleImage);
    ASSERT(styleImage->isLoaded(&renderer));

    auto& style = usedStyle.computedStyle();
    auto zoom = style.usedZoomForLength();

    auto sourceSlices = computeSlices(source, ninePieceImage.slice(), styleImage->imageResolution());
    auto destinationSlices = computeSlices(destination.size(), ninePieceImage.width(), usedStyle.borderWidths(), sourceSlices, zoom);

    if (!styleImage->canDrawAtSize(renderer, source))
        return;

    auto geometry = NinePieceImagePainter::computeNinePieceGeometryImpl({
        .destinationSlices = destinationSlices,
        .sourceSlices = sourceSlices,
        .horizontalRule = ninePieceImage.repeat().horizontalRule(),
        .verticalRule = ninePieceImage.repeat().verticalRule(),
        .hasFill = ninePieceImage.slice().fill.has_value(),
    }, destination, source, deviceScaleFactor);

    InterpolationQualityMaintainer interpolationMaintainer(graphicsContext, ImageQualityController::interpolationQualityFromStyle(style));

#if ENABLE(AX_CUSTOM_COLOR_MODE)
    auto invertContent = [&] {
        if (styleImage->drawsSVGImage())
            return AXCustomColorModeController::shouldInvertSVGImage(renderer, *styleImage) ? InvertContent::Yes : InvertContent::No;
        if constexpr (std::is_same_v<T, Style::MaskBorder>)
            return InvertContent::No;
        return AXCustomColorModeController::shouldForceInvertBitmapImage(renderer, *styleImage) ? InvertContent::Forced : InvertContent::No;
    };
    descriptor = { descriptor, invertContent() };
#endif

    styleImage->drawNinePiece(graphicsContext, renderer, descriptor, geometry);
}

// MARK: - Painter entry point

void NinePieceImagePainter::paint(const Style::BorderImage& ninePieceImage, GraphicsContext& graphicsContext, const RenderElement& renderer, const UsedStyle& usedStyle, const LayoutRect& destination, const LayoutSize& source, float deviceScaleFactor, const ImageDrawDescriptor& descriptor)
{
    return paintImpl(ninePieceImage, graphicsContext, renderer, usedStyle, destination, source, deviceScaleFactor, descriptor);
}

void NinePieceImagePainter::paint(const Style::MaskBorder& ninePieceImage, GraphicsContext& graphicsContext, const RenderElement& renderer, const UsedStyle& usedStyle, const LayoutRect& destination, const LayoutSize& source, float deviceScaleFactor, const ImageDrawDescriptor& descriptor)
{
    return paintImpl(ninePieceImage, graphicsContext, renderer, usedStyle, destination, source, deviceScaleFactor, descriptor);
}

} // namespace Paint
} // namespace WebCore
