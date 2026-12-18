/*
 * Copyright (C) 1999 Lars Knoll (knoll@kde.org)
 *           (C) 1999 Antti Koivisto (koivisto@kde.org)
 * Copyright (C) 2003-2022 Apple Inc. All rights reserved.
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

#pragma once

#include "BorderData.h"
#include "BorderEdge.h"
#include "BorderShape.h"
#include "GraphicsTypes.h"
#include "RenderBoxModelObject.h"
#include "RenderElement.h"
#include <wtf/SwiftBridging.h>

namespace WebCore {

class AffineTransform;
class BorderShape;
class BorderShapeView;
class LentGraphicsContext;
class UsedStyle;
class WritingMode;

namespace Paint {

class BorderPainter {
public:
    struct SidesData {
        BorderEdges edges;
        bool haveAllSolidEdges { true };
        bool outerEdgeIsRectangular { true };
        bool innerEdgeIsRectangular { true };
        BleedAvoidance bleedAvoidance { BleedAvoidance::None };
        RectEdges<bool> closedEdges { true };
        bool appliedClipAlready { false };
        BoxSide relevantSideForBorderShape { BoxSide::Top };
    };

    SWIFT_UNAVAILABLE_IN_SWIFT BorderPainter(const RenderElement&, const PaintInfo&);

    void paintBorder(const LayoutRect&, const UsedStyle&, BleedAvoidance = BleedAvoidance::None, RectEdges<bool> closedEdges = { true }) const;

    bool paintNinePieceImage(const LayoutRect&, const UsedStyle&, const Style::BorderImage&, CompositeOperator = CompositeOperator::SourceOver) const;
    bool paintNinePieceImage(const LayoutRect&, const UsedStyle&, const Style::MaskBorder&, CompositeOperator = CompositeOperator::SourceOver) const;

    static void drawLineForBoxSide(GraphicsContext&, const Document&, const FloatRect&, BoxSide, Color, BorderStyle, float adjacentWidth1, float adjacentWidth2, bool antialias = false);

    static std::optional<Path> pathForBorderArea(const LayoutRect&, const UsedStyle&, float deviceScaleFactor, RectEdges<bool> closedEdges = { true });

    static bool shouldAntialiasLines(GraphicsContext&);
    NODELETE static bool decorationHasAllSolidEdges(const RectEdges<BorderEdge>&);

private:
    friend class OutlinePainter;

    struct SWIFT_UNAVAILABLE_IN_SWIFT Sides {
        const BorderEdges& edges;
        bool haveAllSolidEdges { true };
        bool outerEdgeIsRectangular { true };
        bool innerEdgeIsRectangular { true };
        BleedAvoidance bleedAvoidance { BleedAvoidance::None };
        RectEdges<bool> closedEdges = { true };
        bool appliedClipAlready { false };
        BoxSide relevantSideForBorderShape { BoxSide::Top };
    };
    void paintSides(const BorderShape&, const Sides&) const;

    template<typename T>
    bool paintNinePieceImageImpl(const LayoutRect&, const UsedStyle&, const T&, CompositeOperator = CompositeOperator::SourceOver) const;

    friend LayoutRect shrinkRectByOneDevicePixel(const GraphicsContext&, const LayoutRect&, float);

    static bool decorationHasAllSimpleEdgesImpl(BorderEdges);
    static bool decorationHasAllSolidEdgesImpl(BorderEdges);
    static LayoutSize sizeForDevicePixelImpl(AffineTransform, float);
    static LayoutRect shrinkRectByOneDevicePixelImpl(AffineTransform, LayoutRect, float);
    static bool shouldAntialiasLinesImpl(NOESCAPE LentGraphicsContext);
    static void paintBorderSidesImpl(NOESCAPE LentGraphicsContext, LayoutRect, NOESCAPE BorderShapeView, BorderEdges, BleedAvoidance, BorderShape::BoolEdges, bool, WritingMode, float);
    static void paintSidesImpl(NOESCAPE LentGraphicsContext, LayoutRect, NOESCAPE BorderShapeView, SidesData, float);
    static void drawLineForBoxSideImpl(NOESCAPE LentGraphicsContext, float, FloatRect, BoxSide, Color, BorderStyle, float, float, bool);

    NODELETE const Document& document() const;

    SWIFT_UNAVAILABLE_IN_SWIFT CheckedRef<const RenderElement> m_renderer;
    SWIFT_UNAVAILABLE_IN_SWIFT const PaintInfo& m_paintInfo;
} SWIFT_PRIVATE_FILEID("WebCore/BorderPainter.swift");

LayoutRect shrinkRectByOneDevicePixel(const GraphicsContext&, const LayoutRect&, float devicePixelRatio);

} // namespace Paint
} // namespace WebCore
