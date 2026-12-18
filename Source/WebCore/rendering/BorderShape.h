/*
 * Copyright (C) 2024 Apple Inc. All rights reserved.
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

#pragma once

#include "CornerShapeUtilities.h"
#include "FloatRoundedRect.h"
#include "LayoutRoundedRect.h"
#include "PathOperation.h"
#include "PathUtilities.h"
#include "RectCorners.h"
#include "RectEdges.h"
#include "RenderStyleConstants.h"
#include "StyleZoomPrimitives.h"
#include <optional>
#include <wtf/SwiftBridging.h>
#include <wtf/Vector.h>

namespace WebCore {

class Color;
class GraphicsContext;
class FloatRect;
class BorderShapeView;
class HitTestLocation;
class HitTestLocationView;
class LentGraphicsContext;
class Path;

class UsedStyle;

// BorderShape is used to fill and clip to the shape formed by the border and padding boxes with border-radius.
// In future, this may be a more complex shape than a rounded rect, so accessors that return rounded rects
// are deprecated.
class BorderShape {
    friend class BorderShapeView;
public:
    static BorderShape shapeForBorderRect(const UsedStyle&, const LayoutRect& borderRect, RectEdges<bool> closedEdges = { true });
    // overrideBorderWidths describe custom insets from the border box, used instead of the border widths from the style.
    static BorderShape shapeForBorderRect(const UsedStyle&, const LayoutRect& borderRect, const RectEdges<LayoutUnit>& overrideBorderWidths, RectEdges<bool> closedEdges = { true });

    // Create a BorderShape suitable for rendering an outline or shadow. borderRect is provided to
    // allow for scaling the corner radii; radii expand outward or shrink inward based on the offset
    // between borderRect and offsetRect.
    static BorderShape shapeForOffsetRect(const UsedStyle&, const LayoutRect& borderRect, const LayoutRect& offsetRect, const RectEdges<LayoutUnit>& edgeWidths, RectEdges<bool> closedEdges = { true });

    BorderShape(const LayoutRect& borderRect, const RectEdges<LayoutUnit>& borderWidths);
    BorderShape(const LayoutRect& borderRect, const RectEdges<LayoutUnit>& borderWidths, const LayoutRoundedRectRadii&);
    BorderShape(const LayoutRect& borderRect, const RectEdges<LayoutUnit>& borderWidths, const LayoutRoundedRectRadii&, const RectCorners<float>& cornerCurvatures);

    BorderShape(const BorderShape&) = default;

    // Applies the `border-shape` property; subsequent painting and clipping uses its path(s) instead of the rounded rect.
    void setBorderShapePathOperations(RefPtr<PathOperation>&& outer, RefPtr<PathOperation>&& inner, Style::ZoomFactor);

    // Takes the border-shape (but not the radii or corner shapes) from `other`.
    void copyBorderShapeFrom(const BorderShape& other) { m_outerPathOperation = other.m_outerPathOperation; m_innerPathOperation = other.m_innerPathOperation; m_zoom = other.m_zoom; }

    // True when `border-shape` is not `none`.
    bool requiresPathBasedRendering() const { return !!m_outerPathOperation; }
    // True for the single-shape ("stroke") form of `border-shape`.
    bool hasSingleBorderShape() const { return m_outerPathOperation && !m_innerPathOperation; }

    BorderShape shapeWithBorderWidths(const RectEdges<LayoutUnit>&) const;

    LayoutRect borderRect() const { return m_borderRect.rect(); }
    LayoutRect innerEdgeRect() const { return m_innerEdgeRect.rect(); }

    // Takes `closedEdges` into account.
    RectEdges<LayoutUnit> borderWidths() const { return m_borderWidths; }

    NODELETE LayoutRoundedRect deprecatedRoundedRect() const;
    NODELETE LayoutRoundedRect deprecatedInnerRoundedRect() const;
    FloatRoundedRect deprecatedPixelSnappedRoundedRect(float deviceScaleFactor) const;
    FloatRoundedRect deprecatedPixelSnappedInnerRoundedRect(float deviceScaleFactor) const;

    // Returns true if the given rect is entirely inside the inner/outer shape.
    NODELETE bool innerShapeContains(const LayoutRect&) const;
    NODELETE bool outerShapeContains(const LayoutRect&) const;

    bool shapeIntersectsHitTestLocation(const HitTestLocation&, float deviceScaleFactor) const;

    static std::optional<Path> pathForShapedRect(const FloatRoundedRect&, const RectCorners<float>& cornerCurvatures);

    // https://drafts.csswg.org/css-borders-4/#corner-shape-constrain-radii, combined with the
    // adjacent-corner constraint. Callers building radii by hand must scale them by this.
    static float constrainedRadiiScale(const LayoutRect& borderRect, const LayoutRoundedRectRadii&, const RectCorners<float>& cornerCurvatures);

    // Polyline approximations of the border and padding edges, in layout coordinates, accurate to within
    // `tolerance`. Returns an empty vecotr when every corner is round, since callers can use rounded rect functions in that case.
    Vector<FloatPoint> outerShapeAsPolygon(float tolerance = defaultPathFlatteningTolerance) const;
    Vector<FloatPoint> innerShapeAsPolygon(float tolerance = defaultPathFlatteningTolerance) const;

    // Returns true if no corner regions of the outer border intersect the given rect,
    // meaning border painting can use simpler rectangular paths.
    NODELETE bool allCornersClippedOut(const LayoutRect&) const;

    LayoutRoundedRectRadii radii() const { return m_borderRect.radii(); }
    void setRadii(const LayoutRoundedRectRadii& radii) { m_borderRect.setRadii(radii); }

    RectCorners<float> cornerCurvatures() const { return m_cornerCurvatures; }

    // Note that the inner edge isn't necessarily a rounded rect, but the radii still represent where the straight edge sections terminate.
    const LayoutRoundedRectRadii& innerEdgeRadii() const LIFETIME_BOUND { return m_innerEdgeRect.radii(); }

    FloatRect snappedOuterRect(float deviceScaleFactor) const;
    FloatRect snappedInnerRect(float deviceScaleFactor) const;

    bool hasNonZeroRadii() const { return m_borderRect.hasNonZeroRadii(); }

    NODELETE bool outerShapeIsRectangular() const;
    NODELETE bool innerShapeIsRectangular() const;

    NODELETE bool hasNonRoundCornerShape() const;

    bool isEmpty() const { return m_borderRect.rect().isEmpty(); }

    NODELETE void move(LayoutSize);

    // This will inflate the m_borderRect, and scale the radii up accordingly. Note that this changes the meaning of "inner shape" which will no longer correspond to the padding box.
    void inflate(LayoutUnit);

    Path pathForOuterShape(float deviceScaleFactor) const;
    Path pathForInnerShape(float deviceScaleFactor) const;

    void addOuterShapeToPath(Path&, float deviceScaleFactor) const;
    void addInnerShapeToPath(Path&, float deviceScaleFactor) const;

    // Returns nullopt for a single `border-shape`, which has no well-defined border area path.
    std::optional<Path> pathForBorderArea(float deviceScaleFactor) const;

    void clipToOuterShape(GraphicsContext&, float deviceScaleFactor) const;
    void clipToInnerShape(GraphicsContext&, float deviceScaleFactor) const;

    void clipOutOuterShape(GraphicsContext&, float deviceScaleFactor) const;
    void clipOutInnerShape(GraphicsContext&, float deviceScaleFactor) const;

    void fillOuterShape(GraphicsContext&, const Color&, float deviceScaleFactor) const;
    void fillInnerShape(GraphicsContext&, const Color&, float deviceScaleFactor) const;

    void fillRectWithInnerHoleShape(GraphicsContext&, const LayoutRect& outerRect, const Color&, float deviceScaleFactor) const;

    using LayoutUnitEdges = RectEdges<LayoutUnit>;
    using BoolEdges = RectEdges<bool>;
    using FloatCorners = RectCorners<float>;
    using CornerInputCorners = RectCorners<CornerInput>;
    using OptionalPath = std::optional<Path>;
    using OptionalFloatRect = std::optional<FloatRect>;
    using FloatPointVector = Vector<FloatPoint>;

    struct BorderContourPathResult {
        Path path;
        ContourResult result;
    };

private:
    // FIXME: Move borderContourPath wrapper to Swift when CornerShapeUtilities takes std::optional<FloatRect> instead of const FloatRect*.
    static BorderContourPathResult makeBorderContourPath(CornerInputCorners corners, OptionalFloatRect targetRect, ContourStart start = ContourStart::FirstCorner)
    {
        Path path;
        auto result = borderContourPath(path, corners, targetRect ? &*targetRect : nullptr, start);
        return { WTF::move(path), result };
    }

    // FIXME: (rdar://192229333) Remove value-copying accessors once Swift C++ interop imports const-reference value getters safely without UnsafePointer.
    static FloatRect rectValue(FloatRoundedRect r) { return r.rect(); }
    static CornerRadii radiiValue(FloatRoundedRect r) { return r.radii(); }
    static LayoutRect rectValue(LayoutRoundedRect r) { return r.rect(); }
    static LayoutRoundedRectRadii radiiValue(LayoutRoundedRect r) { return r.radii(); }
    static LayoutSize topLeftValue(LayoutRoundedRectRadii r) { return r.topLeft(); }
    static LayoutSize topRightValue(LayoutRoundedRectRadii r) { return r.topRight(); }
    static LayoutSize bottomLeftValue(LayoutRoundedRectRadii r) { return r.bottomLeft(); }
    static LayoutSize bottomRightValue(LayoutRoundedRectRadii r) { return r.bottomRight(); }
    static FloatSize topLeftValue(CornerRadii r) { return r.topLeft(); }
    static FloatSize topRightValue(CornerRadii r) { return r.topRight(); }
    static FloatSize bottomLeftValue(CornerRadii r) { return r.bottomLeft(); }
    static FloatSize bottomRightValue(CornerRadii r) { return r.bottomRight(); }

    static float constrainedRadiiScaleImpl(LayoutRect, LayoutRoundedRectRadii, FloatCorners);
    static BorderShape makeShapeForBorderRect(LayoutRect, LayoutUnitEdges, BoolEdges, bool, LayoutRoundedRectRadii, FloatCorners);
    static BorderShape makeShapeForOffsetRect(LayoutRect, LayoutRect, LayoutUnitEdges, BoolEdges, bool, LayoutRoundedRectRadii, FloatCorners);
    static LayoutRoundedRect computeInnerEdgeRoundedRectImpl(LayoutRoundedRect, LayoutUnitEdges);
    static FloatRoundedRect deprecatedPixelSnappedRoundedRectImpl(BorderShapeView, float);
    static FloatRoundedRect deprecatedPixelSnappedInnerRoundedRectImpl(BorderShapeView, float);
    static FloatRect snappedOuterRectImpl(BorderShapeView, float);
    static FloatRect snappedInnerRectImpl(BorderShapeView, float);
    static bool innerShapeContainsImpl(BorderShapeView, LayoutRect);
    static bool outerShapeContainsImpl(BorderShapeView, LayoutRect);
    static bool shapeIntersectsHitTestLocationImpl(BorderShapeView, HitTestLocationView, float);
    static bool allCornersClippedOutImpl(BorderShapeView, LayoutRect);
    static bool outerShapeIsRectangularImpl(BorderShapeView);
    static bool innerShapeIsRectangularImpl(BorderShapeView);
    static bool hasNonRoundCornerShapeImpl(BorderShapeView);
    static FloatPointVector outerShapeAsPolygonImpl(BorderShapeView, float);
    static FloatPointVector innerShapeAsPolygonImpl(BorderShapeView, float);
    static OptionalPath pathForShapedRectImpl(FloatRoundedRect, FloatCorners);
    static FloatRect borderShapeReferenceRectImpl(BorderShapeView, CSSBoxType, bool, float);
    static Path pathForOuterShapeImpl(BorderShapeView, float);
    static Path pathForInnerShapeImpl(BorderShapeView, float);
    static Path addOuterShapeToPathImpl(BorderShapeView, Path, float);
    static Path addInnerShapeToPathImpl(BorderShapeView, Path, float);
    static OptionalPath pathForBorderAreaImpl(BorderShapeView, float);
    static void clipToOuterShapeImpl(BorderShapeView, LentGraphicsContext, float);
    static void clipToInnerShapeImpl(BorderShapeView, LentGraphicsContext, float);
    static void clipOutOuterShapeImpl(BorderShapeView, LentGraphicsContext, float);
    static void clipOutInnerShapeImpl(BorderShapeView, LentGraphicsContext, float);
    static void fillOuterShapeImpl(BorderShapeView, LentGraphicsContext, Color, float);
    static void fillInnerShapeImpl(BorderShapeView, LentGraphicsContext, Color, float);
    static void fillRectWithInnerHoleShapeImpl(BorderShapeView, LentGraphicsContext, LayoutRect, Color, float);
    void setOffsetReferenceRect(LayoutRoundedRect rect) { m_offsetReferenceRect = rect; }
    static LayoutRoundedRect computeInnerEdgeRoundedRect(const LayoutRoundedRect& borderRoundedRect, const RectEdges<LayoutUnit>& borderWidths);

    LayoutRoundedRect m_borderRect;
    LayoutRoundedRect m_innerEdgeRect;
    RectEdges<LayoutUnit> m_borderWidths;
    RectCorners<float> m_cornerCurvatures { 1.0f, 1.0f, 1.0f, 1.0f };

    std::optional<LayoutRoundedRect> m_offsetReferenceRect;

    void applyBorderShapeStyle(const Style::ComputedStyle&);
    FloatRect borderShapeReferenceRect(const PathOperation&, bool isInnerShape, float deviceScaleFactor) const;
    Path pathForBorderShape(const PathOperation&, bool isInnerShape, float deviceScaleFactor) const;

    // From the `border-shape` property. Both null when the property is `none`; the inner one is only set for the two-shape form.
    SWIFT_UNAVAILABLE_IN_SWIFT RefPtr<PathOperation> m_outerPathOperation;
    SWIFT_UNAVAILABLE_IN_SWIFT RefPtr<PathOperation> m_innerPathOperation;
    Style::ZoomFactor m_zoom { Style::ZoomFactor::none() };
} SWIFT_PRIVATE_FILEID("WebCore/BorderShape.swift");

} // namespace WebCore
