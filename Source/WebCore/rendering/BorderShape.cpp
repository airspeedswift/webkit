/*
 * Copyright (C) 2024 Apple Inc. All rights reserved.
 * Copyright (C) 2026 Samuel Weinig <sam@webkit.org>
 *
 * Redistribution and use in source and binary forms, with or without
 * modification, are permitted provided that the following conditions
 * are met:
 *
 * 1. Redistributions of source code must retain the above
 *    copyright notice, this list of conditions and the following
 *    disclaimer.
 * 2. Redistributions in binary form must reproduce the above
 *    copyright notice, this list of conditions and the following
 *    disclaimer in the documentation and/or other materials
 *    provided with the distribution.
 *
 * THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDER "AS IS" AND ANY
 * EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE
 * IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR
 * PURPOSE ARE DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT HOLDER BE
 * LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY,
 * OR CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT LIMITED TO,
 * PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF USE, DATA, OR
 * PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON ANY
 * THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR
 * TORT (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF
 * THE USE OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF
 * SUCH DAMAGE.
 */

#include "config.h"
#include "BorderShape.h"

#include "BorderData.h"
#include "GraphicsContext.h"
#include "HitTestLocation.h"
#include "LayoutRect.h"
#include "LayoutRoundedRect.h"
#include "Path.h"
#include "PathOperation.h"
#include "RenderCoreSwiftViews.h"
#include "StyleBorderShape.h"
#include "StyleComputedStyle+GettersInlines.h"
#include "UsedStyle.h"

namespace WebCore {

NODELETE static RectCorners<float> cornerCurvaturesFromStyle(const Style::ComputedStyle& style)
{
    auto& border = style.border();
    return {
        static_cast<float>(border.topLeftCornerShape().superellipse->value),
        static_cast<float>(border.topRightCornerShape().superellipse->value),
        static_cast<float>(border.bottomLeftCornerShape().superellipse->value),
        static_cast<float>(border.bottomRightCornerShape().superellipse->value)
    };
}

// FIXME: (rdar://192229333) Implement directly in Swift once @cxx @implementation supports const-reference parameters on static methods.
float BorderShape::constrainedRadiiScale(const LayoutRect& borderRect, const LayoutRoundedRectRadii& radii, const RectCorners<float>& cornerCurvatures)
{
    return constrainedRadiiScaleImpl(borderRect, radii, cornerCurvatures);
}

BorderShape BorderShape::shapeForBorderRect(const UsedStyle& usedStyle, const LayoutRect& borderRect, RectEdges<bool> closedEdges)
{
    return shapeForBorderRect(usedStyle, borderRect, usedStyle.borderWidths(), closedEdges);
}

// FIXME: Move UsedStyle extraction to Swift once UsedStyle and Style::ComputedStyle are bridged to Swift.
BorderShape BorderShape::shapeForBorderRect(const UsedStyle& usedStyle, const LayoutRect& borderRect, const RectEdges<LayoutUnit>& overrideBorderWidths, RectEdges<bool> closedEdges)
{
    auto& style = usedStyle.computedStyle();
    bool useBorderRadius = usedStyle.hasBorderRadius() && !style.hasBorderShape();
    auto radii = useBorderRadius ? usedStyle.borderRadii(borderRect.size()) : LayoutRoundedRectRadii { };
    auto cornerCurvatures = useBorderRadius ? cornerCurvaturesFromStyle(style) : RectCorners<float> { 1.0f, 1.0f, 1.0f, 1.0f };

    auto shape = makeShapeForBorderRect(borderRect, overrideBorderWidths, closedEdges, useBorderRadius, radii, cornerCurvatures);
    shape.applyBorderShapeStyle(style);
    return shape;
}

// FIXME: Move UsedStyle extraction to Swift once UsedStyle and Style::ComputedStyle are bridged to Swift.
BorderShape BorderShape::shapeForOffsetRect(const UsedStyle& usedStyle, const LayoutRect& borderRect, const LayoutRect& offsetRect, const RectEdges<LayoutUnit>& edgeWidths, RectEdges<bool> closedEdges)
{
    auto& style = usedStyle.computedStyle();
    bool useBorderRadius = usedStyle.hasBorderRadius() && !style.hasBorderShape();
    auto radii = useBorderRadius ? usedStyle.borderRadii(borderRect.size()) : LayoutRoundedRectRadii { };
    auto cornerCurvatures = useBorderRadius ? cornerCurvaturesFromStyle(style) : RectCorners<float> { 1.0f, 1.0f, 1.0f, 1.0f };

    return makeShapeForOffsetRect(borderRect, offsetRect, edgeWidths, closedEdges, useBorderRadius, radii, cornerCurvatures);
}

BorderShape::BorderShape(const LayoutRect& borderRect, const RectEdges<LayoutUnit>& borderWidths)
    : m_borderRect(borderRect)
    , m_innerEdgeRect(computeInnerEdgeRoundedRect(m_borderRect, borderWidths))
    , m_borderWidths(borderWidths)
{
}

BorderShape::BorderShape(const LayoutRect& borderRect, const RectEdges<LayoutUnit>& borderWidths, const LayoutRoundedRectRadii& radii)
    : m_borderRect(borderRect, radii)
    , m_innerEdgeRect(computeInnerEdgeRoundedRect(m_borderRect, borderWidths))
    , m_borderWidths(borderWidths)
{
    // The caller should have adjusted the radii already.
    ASSERT(m_borderRect.isRenderable());
}

BorderShape::BorderShape(const LayoutRect& borderRect, const RectEdges<LayoutUnit>& borderWidths, const LayoutRoundedRectRadii& radii, const RectCorners<float>& cornerCurvatures)
    : m_borderRect(borderRect, radii)
    , m_innerEdgeRect(computeInnerEdgeRoundedRect(m_borderRect, borderWidths))
    , m_borderWidths(borderWidths)
    , m_cornerCurvatures(cornerCurvatures)
{
    // The caller should have adjusted the radii already.
    ASSERT(m_borderRect.isRenderable());
}

void BorderShape::setBorderShapePathOperations(RefPtr<PathOperation>&& outer, RefPtr<PathOperation>&& inner, Style::ZoomFactor zoom)
{
    m_outerPathOperation = WTF::move(outer);
    m_innerPathOperation = WTF::move(inner);
    m_zoom = zoom;
}

void BorderShape::applyBorderShapeStyle(const Style::ComputedStyle& style)
{
    auto& borderShape = style.borderShape();
    if (borderShape.isNone())
        return;

    setBorderShapePathOperations(borderShape.outerOperation(), borderShape.innerOperation(), style.usedZoomForLength());
}

BorderShape BorderShape::shapeWithBorderWidths(const RectEdges<LayoutUnit>& borderWidths) const
{
    auto shape = BorderShape(m_borderRect.rect(), borderWidths, m_borderRect.radii(), m_cornerCurvatures);
    shape.m_offsetReferenceRect = m_offsetReferenceRect;
    shape.m_outerPathOperation = m_outerPathOperation;
    shape.m_innerPathOperation = m_innerPathOperation;
    shape.m_zoom = m_zoom;
    return shape;
}

LayoutRoundedRect BorderShape::deprecatedRoundedRect() const
{
    return m_borderRect;
}

LayoutRoundedRect BorderShape::deprecatedInnerRoundedRect() const
{
    return m_innerEdgeRect;
}

// FIXME: (rdar://192181049) Implement BorderShape instance methods directly in Swift once @cxx @implementation supports value-type instance methods.
FloatRoundedRect BorderShape::deprecatedPixelSnappedRoundedRect(float deviceScaleFactor) const
{
    return deprecatedPixelSnappedRoundedRectImpl(BorderShapeView { *this }, deviceScaleFactor);
}

FloatRoundedRect BorderShape::deprecatedPixelSnappedInnerRoundedRect(float deviceScaleFactor) const
{
    return deprecatedPixelSnappedInnerRoundedRectImpl(BorderShapeView { *this }, deviceScaleFactor);
}

FloatRect BorderShape::snappedOuterRect(float deviceScaleFactor) const
{
    return snappedOuterRectImpl(BorderShapeView { *this }, deviceScaleFactor);
}

FloatRect BorderShape::snappedInnerRect(float deviceScaleFactor) const
{
    return snappedInnerRectImpl(BorderShapeView { *this }, deviceScaleFactor);
}

bool BorderShape::innerShapeContains(const LayoutRect& rect) const
{
    return innerShapeContainsImpl(BorderShapeView { *this }, rect);
}

bool BorderShape::outerShapeContains(const LayoutRect& rect) const
{
    return outerShapeContainsImpl(BorderShapeView { *this }, rect);
}

bool BorderShape::shapeIntersectsHitTestLocation(const HitTestLocation& hitTestLocation, float deviceScaleFactor) const
{
    return shapeIntersectsHitTestLocationImpl(BorderShapeView { *this }, HitTestLocationView { hitTestLocation }, deviceScaleFactor);
}

bool BorderShape::allCornersClippedOut(const LayoutRect& rect) const
{
    return allCornersClippedOutImpl(BorderShapeView { *this }, rect);
}

bool BorderShape::outerShapeIsRectangular() const
{
    return outerShapeIsRectangularImpl(BorderShapeView { *this });
}

bool BorderShape::innerShapeIsRectangular() const
{
    return innerShapeIsRectangularImpl(BorderShapeView { *this });
}

void BorderShape::move(LayoutSize offset)
{
    m_borderRect.move(offset);
    m_innerEdgeRect.move(offset);
    if (m_offsetReferenceRect)
        m_offsetReferenceRect->move(offset);
}

void BorderShape::inflate(LayoutUnit amount)
{
    m_borderRect.inflateWithRadii(amount);
    m_innerEdgeRect = computeInnerEdgeRoundedRect(m_borderRect, m_borderWidths);
}

bool BorderShape::hasNonRoundCornerShape() const
{
    return hasNonRoundCornerShapeImpl(BorderShapeView { *this });
}

Vector<FloatPoint> BorderShape::outerShapeAsPolygon(float tolerance) const
{
    return outerShapeAsPolygonImpl(BorderShapeView { *this }, tolerance);
}

Vector<FloatPoint> BorderShape::innerShapeAsPolygon(float tolerance) const
{
    return innerShapeAsPolygonImpl(BorderShapeView { *this }, tolerance);
}

// FIXME: (rdar://192229333) Implement directly in Swift once @cxx @implementation supports const-reference parameters on static methods.
std::optional<Path> BorderShape::pathForShapedRect(const FloatRoundedRect& roundedRect, const RectCorners<float>& cornerCurvatures)
{
    return pathForShapedRectImpl(roundedRect, cornerCurvatures);
}

FloatRect BorderShape::borderShapeReferenceRect(const PathOperation& operation, bool isInnerShape, float deviceScaleFactor) const
{
    return borderShapeReferenceRectImpl(BorderShapeView { *this }, operation.referenceBox(), isInnerShape, deviceScaleFactor);
}

Path BorderShape::pathForBorderShape(const PathOperation& operation, bool isInnerShape, float deviceScaleFactor) const
{
    if (auto* shapeOperation = dynamicDowncast<ShapePathOperation>(operation))
        return shapeOperation->pathForReferenceRect(borderShapeReferenceRect(operation, isInnerShape, deviceScaleFactor), m_zoom);

    ASSERT_NOT_REACHED();
    return { };
}

Path BorderShape::pathForOuterShape(float deviceScaleFactor) const
{
    return pathForOuterShapeImpl(BorderShapeView { *this }, deviceScaleFactor);
}

Path BorderShape::pathForInnerShape(float deviceScaleFactor) const
{
    return pathForInnerShapeImpl(BorderShapeView { *this }, deviceScaleFactor);
}

void BorderShape::addOuterShapeToPath(Path& path, float deviceScaleFactor) const
{
    path = addOuterShapeToPathImpl(BorderShapeView { *this }, WTF::move(path), deviceScaleFactor);
}

void BorderShape::addInnerShapeToPath(Path& path, float deviceScaleFactor) const
{
    path = addInnerShapeToPathImpl(BorderShapeView { *this }, WTF::move(path), deviceScaleFactor);
}

std::optional<Path> BorderShape::pathForBorderArea(float deviceScaleFactor) const
{
    return pathForBorderAreaImpl(BorderShapeView { *this }, deviceScaleFactor);
}

void BorderShape::clipToOuterShape(GraphicsContext& context, float deviceScaleFactor) const
{
    clipToOuterShapeImpl(BorderShapeView { *this }, LentGraphicsContext { context }, deviceScaleFactor);
}

void BorderShape::clipToInnerShape(GraphicsContext& context, float deviceScaleFactor) const
{
    clipToInnerShapeImpl(BorderShapeView { *this }, LentGraphicsContext { context }, deviceScaleFactor);
}

void BorderShape::clipOutOuterShape(GraphicsContext& context, float deviceScaleFactor) const
{
    clipOutOuterShapeImpl(BorderShapeView { *this }, LentGraphicsContext { context }, deviceScaleFactor);
}

void BorderShape::clipOutInnerShape(GraphicsContext& context, float deviceScaleFactor) const
{
    clipOutInnerShapeImpl(BorderShapeView { *this }, LentGraphicsContext { context }, deviceScaleFactor);
}

void BorderShape::fillOuterShape(GraphicsContext& context, const Color& color, float deviceScaleFactor) const
{
    fillOuterShapeImpl(BorderShapeView { *this }, LentGraphicsContext { context }, color, deviceScaleFactor);
}

void BorderShape::fillInnerShape(GraphicsContext& context, const Color& color, float deviceScaleFactor) const
{
    fillInnerShapeImpl(BorderShapeView { *this }, LentGraphicsContext { context }, color, deviceScaleFactor);
}

void BorderShape::fillRectWithInnerHoleShape(GraphicsContext& context, const LayoutRect& outerRect, const Color& color, float deviceScaleFactor) const
{
    fillRectWithInnerHoleShapeImpl(BorderShapeView { *this }, LentGraphicsContext { context }, outerRect, color, deviceScaleFactor);
}

// FIXME: Implement directly in Swift once @cxx @implementation supports const-reference parameters on static methods.
LayoutRoundedRect BorderShape::computeInnerEdgeRoundedRect(const LayoutRoundedRect& borderRoundedRect, const RectEdges<LayoutUnit>& borderWidths)
{
    return computeInnerEdgeRoundedRectImpl(borderRoundedRect, borderWidths);
}

} // namespace WebCore
