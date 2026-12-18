// Copyright (C) 1999 Lars Knoll (knoll@kde.org)
//           (C) 1999 Antti Koivisto (koivisto@kde.org)
//           (C) 2005 Allan Sandfeld Jensen (kde@carewolf.com)
//           (C) 2005, 2006 Samuel Weinig (sam.weinig@gmail.com)
// Copyright (C) 2005-2022, 2026 Apple Inc. All rights reserved.
// Copyright (C) 2010 Google Inc. All rights reserved.
//
// This library is free software; you can redistribute it and/or
// modify it under the terms of the GNU Library General Public
// License as published by the Free Software Foundation; either
// version 2 of the License, or (at your option) any later version.
//
// This library is distributed in the hope that it will be useful,
// but WITHOUT ANY WARRANTY; without even the implied warranty of
// MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the GNU
// Library General Public License for more details.
//
// You should have received a copy of the GNU Library General Public License
// along with this library; see the file COPYING.LIB.  If not, write to
// the Free Software Foundation, Inc., 51 Franklin Street, Fifth Floor,
// Boston, MA 02110-1301, USA.

internal import WebCore_Private

// MARK: - Private Support Types & Accessor Helpers

private struct BorderSideSet: OptionSet {
    let rawValue: UInt8

    static let top = BorderSideSet(rawValue: 1 << 0)
    static let right = BorderSideSet(rawValue: 1 << 1)
    static let bottom = BorderSideSet(rawValue: 1 << 2)
    static let left = BorderSideSet(rawValue: 1 << 3)

    init(rawValue: UInt8) {
        self.rawValue = rawValue
    }

    init(_ side: WebCore.BoxSide) {
        switch side {
        case .Top:
            self = .top
        case .Right:
            self = .right
        case .Bottom:
            self = .bottom
        case .Left:
            self = .left
        @unknown default:
            assertionFailure()
            self = []
        }
    }

    init(_ first: WebCore.BoxSide, _ second: WebCore.BoxSide) {
        self = BorderSideSet(first).union(BorderSideSet(second))
    }

    var includesAdjacentEdges: Bool {
        let hasHorizontal = contains(.top) || contains(.bottom)
        let hasVertical = contains(.left) || contains(.right)
        return hasHorizontal && hasVertical
    }
}

private let allBorderSides: [WebCore.BoxSide] = [.Top, .Right, .Bottom, .Left]

extension WebCore.BorderEdges {
    fileprivate func edge(at side: WebCore.BoxSide) -> WebCore.BorderEdge {
        valueAt(side)
    }
}

private func makeQuadPath(
    _ p0: WebCore.FloatPoint,
    _ p1: WebCore.FloatPoint,
    _ p2: WebCore.FloatPoint,
    _ p3: WebCore.FloatPoint
) -> WebCore.Path {
    var path = WebCore.Path()
    path.moveTo(p0)
    path.addLineTo(p1)
    path.addLineTo(p2)
    path.addLineTo(p3)
    path.closeSubpath()
    return path
}

private func makePentagonPath(
    _ p0: WebCore.FloatPoint,
    _ p1: WebCore.FloatPoint,
    _ p2: WebCore.FloatPoint,
    _ p3: WebCore.FloatPoint,
    _ p4: WebCore.FloatPoint
) -> WebCore.Path {
    var path = WebCore.Path()
    path.moveTo(p0)
    path.addLineTo(p1)
    path.addLineTo(p2)
    path.addLineTo(p3)
    path.addLineTo(p4)
    path.closeSubpath()
    return path
}

private func floatMidpoint(_ a: Float, _ b: Float) -> Float {
    let high = Float.greatestFiniteMagnitude / 2
    if abs(a) <= high && abs(b) <= high {
        return (a + b) / 2
    }
    return a / 2 + b / 2
}

private func doubleBorderStripeWidths(_ edge: WebCore.BorderEdge) -> (outer: WebCore.LayoutUnit, inner: WebCore.LayoutUnit) {
    let fullWidth = WebCore.LayoutUnit(Double(edge.widthForPainting()))
    let dpr = edge.devicePixelRatio()
    let innerWidth = WebCore.LayoutUnit(
        Double(WebCore.ceilToDevicePixel((fullWidth * WebCore.LayoutUnit(Int32(2))) / WebCore.LayoutUnit(Int32(3)), dpr))
    )
    let outerWidth = WebCore.LayoutUnit(
        Double(WebCore.floorToDevicePixel(fullWidth / WebCore.LayoutUnit(Int32(3)), dpr))
    )
    return (outer: outerWidth, inner: innerWidth)
}

private func doubleBorderThirdInsets(
    _ edges: WebCore.BorderEdges
) -> (outer: WebCore.BorderShape.LayoutUnitEdges, inner: WebCore.BorderShape.LayoutUnitEdges) {
    let top = doubleBorderStripeWidths(edges.edge(at: .Top))
    let right = doubleBorderStripeWidths(edges.edge(at: .Right))
    let bottom = doubleBorderStripeWidths(edges.edge(at: .Bottom))
    let left = doubleBorderStripeWidths(edges.edge(at: .Left))
    return (
        outer: WebCore.BorderShape.LayoutUnitEdges(top.outer, right.outer, bottom.outer, left.outer),
        inner: WebCore.BorderShape.LayoutUnitEdges(top.inner, right.inner, bottom.inner, left.inner)
    )
}

private func edgesShareColor(_ firstEdge: WebCore.BorderEdge, _ secondEdge: WebCore.BorderEdge) -> Bool {
    WebCore.equalIgnoringSemanticColor(firstEdge.colorValue(), secondEdge.colorValue())
}

// MARK: - Private Style & Edge Classification Helpers

private func borderStyleFillsBorderArea(_ style: WebCore.BorderStyle) -> Bool {
    switch style {
    case .None, .Hidden, .Inset, .Groove, .Outset, .Ridge, .Solid:
        return true
    case .Dotted, .Dashed, .Double:
        return false
    @unknown default:
        return true
    }
}

private func styleRequiresClipPolygon(_ style: WebCore.BorderStyle) -> Bool {
    switch style {
    case .None, .Hidden, .Inset, .Groove, .Outset, .Ridge, .Solid, .Double:
        return false
    case .Dotted, .Dashed:
        // These are drawn with a stroke, so we have to clip to get corner miters.
        return true
    @unknown default:
        return false
    }
}

private func borderStyleHasInnerDetail(_ style: WebCore.BorderStyle) -> Bool {
    switch style {
    case .None, .Hidden, .Inset, .Outset, .Solid, .Dotted, .Dashed:
        return false
    case .Groove, .Ridge, .Double:
        return true
    @unknown default:
        return false
    }
}

private func borderStyleIsDottedOrDashed(_ style: WebCore.BorderStyle) -> Bool {
    style == .Dotted || style == .Dashed
}

private func computeDecorationHasAllSimpleEdges(_ edges: WebCore.BorderEdges) -> Bool {
    for side in allBorderSides {
        let currEdge = edges.edge(at: side)
        if currEdge.widthForPainting() == 0 {
            continue
        }
        if !borderStyleFillsBorderArea(currEdge.style()) {
            return false
        }
    }
    return true
}

private func computeDecorationHasAllSolidEdges(_ edges: WebCore.BorderEdges) -> Bool {
    for side in allBorderSides {
        let currEdge = edges.edge(at: side)
        if currEdge.presentButInvisible() || currEdge.widthForPainting() == 0 {
            continue
        }
        if currEdge.style() != .Solid {
            return false
        }
    }
    return true
}

private func calculateSideRect(
    _ outerBorderRect: WebCore.LayoutRect,
    _ edges: WebCore.BorderEdges,
    _ side: WebCore.BoxSide
) -> WebCore.LayoutRect {
    var sideRect = outerBorderRect
    let width = WebCore.LayoutUnit(Double(edges.edge(at: side).widthForPainting()))

    switch side {
    case .Top:
        sideRect.setHeight(width)
    case .Right:
        sideRect.shiftXEdgeTo(sideRect.maxX() - width)
    case .Bottom:
        sideRect.shiftYEdgeTo(sideRect.maxY() - width)
    case .Left:
        sideRect.setWidth(width)
    @unknown default:
        assertionFailure()
    }

    return sideRect
}

private func computeSizeForDevicePixel(
    _ transform: WebCore.AffineTransform,
    _ devicePixelRatio: Float
) -> WebCore.LayoutSize {
    let xScale = Float(1.0 / transform.xScale())
    let yScale = Float(1.0 / transform.yScale())
    return WebCore.LayoutSize(
        WebCore.FloatSize(
            WebCore.ceilToDevicePixel(xScale, devicePixelRatio),
            WebCore.ceilToDevicePixel(yScale, devicePixelRatio)
        )
    )
}

private func computeShrinkRectByOneDevicePixel(
    _ transform: WebCore.AffineTransform,
    _ rect: WebCore.LayoutRect,
    _ devicePixelRatio: Float
) -> WebCore.LayoutRect {
    var shrunkRect = rect
    let devicePixelUnits = computeSizeForDevicePixel(transform, devicePixelRatio)
    let zero = WebCore.LayoutUnit()
    shrunkRect.inflateX(zero - devicePixelUnits.width())
    shrunkRect.inflateY(zero - devicePixelUnits.height())
    return shrunkRect
}

// https://drafts.csswg.org/css-borders-4/#border-shape-relevant-side
private func computeRelevantSideForBorderShape(
    _ edges: WebCore.BorderEdges,
    _ writingMode: WebCore.WritingMode
) -> WebCore.BoxSide {
    let logicalSides: [WebCore.LogicalBoxSide] = [.BlockStart, .InlineStart, .BlockEnd, .InlineEnd]
    for logicalSide in logicalSides {
        let side = WebCore.mapSideLogicalToPhysical(writingMode, logicalSide)
        if edges.edge(at: side).style() != .None {
            return side
        }
    }
    return WebCore.mapSideLogicalToPhysical(writingMode, .BlockStart)
}

// MARK: - Private Corner & Join Helpers

// BorderStyle::Outset darkens the bottom and right (and maybe lightens the top and left)
// BorderStyle::Inset darkens the top and left (and maybe lightens the bottom and right)
private func borderStyleHasUnmatchedColorsAtCorner(
    _ style: WebCore.BorderStyle,
    _ side: WebCore.BoxSide,
    _ adjacentSide: WebCore.BoxSide
) -> Bool {
    // These styles match at the top/left and bottom/right.
    if style == .Inset || style == .Groove || style == .Ridge || style == .Outset {
        let topRightSides: BorderSideSet = [.top, .right]
        let bottomLeftSides: BorderSideSet = [.bottom, .left]
        let usedSides = BorderSideSet(side, adjacentSide)
        return usedSides == topRightSides || usedSides == bottomLeftSides
    }
    return false
}

private func colorsMatchAtCorner(
    _ side: WebCore.BoxSide,
    _ adjacentSide: WebCore.BoxSide,
    _ edges: WebCore.BorderEdges
) -> Bool {
    let edge = edges.edge(at: side)
    let adjacentEdge = edges.edge(at: adjacentSide)

    if edge.shouldRender() != adjacentEdge.shouldRender() {
        return false
    }

    if !edgesShareColor(edge, adjacentEdge) {
        return false
    }

    return !borderStyleHasUnmatchedColorsAtCorner(edge.style(), side, adjacentSide)
}

private func colorNeedsAntiAliasAtCorner(
    _ side: WebCore.BoxSide,
    _ adjacentSide: WebCore.BoxSide,
    _ edges: WebCore.BorderEdges
) -> Bool {
    let edge = edges.edge(at: side)
    let adjacentEdge = edges.edge(at: adjacentSide)

    if edge.colorValue().isOpaque() {
        return false
    }

    if edge.shouldRender() != adjacentEdge.shouldRender() {
        return false
    }

    if !edgesShareColor(edge, adjacentEdge) {
        return true
    }

    return borderStyleHasUnmatchedColorsAtCorner(edge.style(), side, adjacentSide)
}

// This assumes that we draw in order: top, bottom, left, right.
private func willBeOverdrawn(
    _ side: WebCore.BoxSide,
    _ adjacentSide: WebCore.BoxSide,
    _ edges: WebCore.BorderEdges
) -> Bool {
    switch side {
    case .Top, .Bottom:
        let edge = edges.edge(at: side)
        let adjacentEdge = edges.edge(at: adjacentSide)

        if adjacentEdge.presentButInvisible() {
            return false
        }

        if !edgesShareColor(edge, adjacentEdge) && !adjacentEdge.colorValue().isOpaque() {
            return false
        }

        if !borderStyleFillsBorderArea(adjacentEdge.style()) {
            return false
        }

        return true
    case .Left, .Right:
        // These draw last, so are never overdrawn.
        return false
    @unknown default:
        return false
    }
}

private func borderStylesRequireMitre(
    _ side: WebCore.BoxSide,
    _ adjacentSide: WebCore.BoxSide,
    _ style: WebCore.BorderStyle,
    _ adjacentStyle: WebCore.BorderStyle
) -> Bool {
    if style == .Double || adjacentStyle == .Double || adjacentStyle == .Groove || adjacentStyle == .Ridge {
        return true
    }

    if borderStyleIsDottedOrDashed(style) != borderStyleIsDottedOrDashed(adjacentStyle) {
        return true
    }

    if style != adjacentStyle {
        return true
    }

    return borderStyleHasUnmatchedColorsAtCorner(style, side, adjacentSide)
}

private func joinRequiresMitre(
    _ side: WebCore.BoxSide,
    _ adjacentSide: WebCore.BoxSide,
    _ edges: WebCore.BorderEdges,
    _ allowOverdraw: Bool
) -> Bool {
    let edge = edges.edge(at: side)
    let adjacentEdge = edges.edge(at: adjacentSide)

    if (edge.isTransparent() && adjacentEdge.isTransparent()) || !adjacentEdge.isPresent() {
        return false
    }

    if allowOverdraw && willBeOverdrawn(side, adjacentSide, edges) {
        return false
    }

    if !edgesShareColor(edge, adjacentEdge) {
        return true
    }

    if borderStylesRequireMitre(side, adjacentSide, edge.style(), adjacentEdge.style()) {
        return true
    }

    return false
}

// MARK: - Private Painting Helpers

private func computeShouldAntialiasLines(_ context: WebCore.LentGraphicsContext) -> Bool {
    // FIXME: We may want to not antialias when scaled by an integral value,
    // and we may want to antialias when translated by a non-integral value.
    !context.getCTM().isIdentityOrTranslationOrFlipped()
}

// This never changes the alpha of the color, so it's OK that callers don't check for PaintBehavior::ForceBlackBorder.
private func computeCalculateBorderStyleColor(
    _ style: WebCore.BorderStyle,
    _ side: WebCore.BoxSide,
    _ color: WebCore.Color
) -> WebCore.Color {
    assert(style == .Inset || style == .Outset)

    // This values were derived empirically.
    let baseDarkColorLuminance = Double(Float(0.014443844))
    let baseLightColorLuminance = Double(Float(0.83077))

    let shouldDarken = (side == .Top || side == .Left) == (style == .Inset)

    let isVeryDarkColor = color.luminance() <= baseDarkColorLuminance
    let isVeryLightColor = color.luminance() > baseLightColorLuminance

    // Special case very dark colors to give them extra contrast.
    if isVeryDarkColor {
        return shouldDarken ? color.lightened() : color.lightened().lightened()
    }

    // Here we will darken the border decoration color when needed.
    if shouldDarken {
        return color.darkened()
    }

    return isVeryLightColor ? color : color.lightened()
}

// https://drafts.csswg.org/css-borders-4/#border-shape-syntax
private func computePaintBorderShape(
    _ context: WebCore.LentGraphicsContext,
    _ borderShape: WebCore.BorderShapeView,
    _ sides: WebCore.Paint.BorderPainter.SidesData,
    _ deviceScaleFactor: Float
) {
    let edge = sides.edges.edge(at: sides.relevantSideForBorderShape)
    let edgeColor = edge.colorValue()
    if !edgeColor.isVisible() {
        return
    }

    if borderShape.hasSingleBorderShape() {
        // Stroke mode: stroke the path using the relevant side's width and color.
        if edge.width().rawValue() == 0 {
            return
        }

        context.save()
        defer { context.restore() }
        context.setStrokeStyle(.SolidStroke)
        context.setStrokeThickness(edge.width().toFloat())
        context.setStrokeColor(edgeColor)
        context.strokePath(WebCore.BorderShape.pathForOuterShapeSwift(borderShape, deviceScaleFactor))
        return
    }

    // Fill mode: fill the area between the outer and inner shapes with the relevant side's color.
    var path = WebCore.BorderShape.pathForOuterShapeSwift(borderShape, deviceScaleFactor)
    path = WebCore.BorderShape.addInnerShapeToPathSwift(borderShape, path, deviceScaleFactor)

    context.save()
    defer { context.restore() }
    context.setFillRule(.EvenOdd)
    context.setFillColor(edgeColor)
    context.fillPath(path)
}

private func computeClipBorderSidePolygon(
    _ context: WebCore.LentGraphicsContext,
    _ borderShape: WebCore.BorderShapeView,
    _ side: WebCore.BoxSide,
    _ firstEdgeMatches: Bool,
    _ secondEdgeMatches: Bool,
    _ deviceScaleFactor: Float
) {
    let outerRect = WebCore.BorderShape.snappedOuterRectSwift(borderShape, deviceScaleFactor)
    let innerRect = WebCore.BorderShape.snappedInnerRectSwift(borderShape, deviceScaleFactor)
    let innerRadii = borderShape.innerEdgeRoundedRect().radiiVal

    // For each side, create a quad that encompasses all parts of that side that may draw,
    // including areas inside the innerBorder.
    //
    //         0----------------3
    //       0  \              /  0
    //       |\  1----------- 2  /|
    //       | 1                1 |
    //       | |                | |
    //       | |                | |
    //       | 2                2 |
    //       |/  1------------2  \|
    //       3  /              \  3
    //         0----------------3
    var q0: WebCore.FloatPoint
    var q1: WebCore.FloatPoint
    var q2: WebCore.FloatPoint
    var q3: WebCore.FloatPoint

    switch side {
    case .Top:
        q0 = outerRect.minXMinYCorner()
        q1 = innerRect.minXMinYCorner()
        q2 = innerRect.maxXMinYCorner()
        q3 = outerRect.maxXMinYCorner()

        if !innerRadii.topLeftVal.isZero() {
            q1 =
                WebCore.findIntersection(
                    outerRect.minXMinYCorner(),
                    innerRect.minXMinYCorner(),
                    innerRect.minXMaxYCorner(),
                    innerRect.maxXMinYCorner()
                )
                .value ?? q1
        }

        if !innerRadii.topRightVal.isZero() {
            q2 =
                WebCore.findIntersection(
                    outerRect.maxXMinYCorner(),
                    innerRect.maxXMinYCorner(),
                    innerRect.minXMinYCorner(),
                    innerRect.maxXMaxYCorner()
                )
                .value ?? q2
        }

    case .Left:
        q0 = outerRect.minXMinYCorner()
        q1 = innerRect.minXMinYCorner()
        q2 = innerRect.minXMaxYCorner()
        q3 = outerRect.minXMaxYCorner()

        if !innerRadii.topLeftVal.isZero() {
            q1 =
                WebCore.findIntersection(
                    outerRect.minXMinYCorner(),
                    innerRect.minXMinYCorner(),
                    innerRect.minXMaxYCorner(),
                    innerRect.maxXMinYCorner()
                )
                .value ?? q1
        }

        if !innerRadii.bottomLeftVal.isZero() {
            q2 =
                WebCore.findIntersection(
                    outerRect.minXMaxYCorner(),
                    innerRect.minXMaxYCorner(),
                    innerRect.minXMinYCorner(),
                    innerRect.maxXMaxYCorner()
                )
                .value ?? q2
        }

    case .Bottom:
        q0 = outerRect.minXMaxYCorner()
        q1 = innerRect.minXMaxYCorner()
        q2 = innerRect.maxXMaxYCorner()
        q3 = outerRect.maxXMaxYCorner()

        if !innerRadii.bottomLeftVal.isZero() {
            q1 =
                WebCore.findIntersection(
                    outerRect.minXMaxYCorner(),
                    innerRect.minXMaxYCorner(),
                    innerRect.minXMinYCorner(),
                    innerRect.maxXMaxYCorner()
                )
                .value ?? q1
        }

        if !innerRadii.bottomRightVal.isZero() {
            q2 =
                WebCore.findIntersection(
                    outerRect.maxXMaxYCorner(),
                    innerRect.maxXMaxYCorner(),
                    innerRect.maxXMinYCorner(),
                    innerRect.minXMaxYCorner()
                )
                .value ?? q2
        }

    case .Right:
        q0 = outerRect.maxXMinYCorner()
        q1 = innerRect.maxXMinYCorner()
        q2 = innerRect.maxXMaxYCorner()
        q3 = outerRect.maxXMaxYCorner()

        if !innerRadii.topRightVal.isZero() {
            q1 =
                WebCore.findIntersection(
                    outerRect.maxXMinYCorner(),
                    innerRect.maxXMinYCorner(),
                    innerRect.minXMinYCorner(),
                    innerRect.maxXMaxYCorner()
                )
                .value ?? q1
        }

        if !innerRadii.bottomRightVal.isZero() {
            q2 =
                WebCore.findIntersection(
                    outerRect.maxXMaxYCorner(),
                    innerRect.maxXMaxYCorner(),
                    innerRect.maxXMinYCorner(),
                    innerRect.minXMaxYCorner()
                )
                .value ?? q2
        }

    @unknown default:
        assertionFailure()
        return
    }

    // If the border matches both of its adjacent sides, don't anti-alias the clip, and
    // if neither side matches, anti-alias the clip.
    if firstEdgeMatches == secondEdgeMatches {
        let wasAntialiased = context.shouldAntialias()
        context.setShouldAntialias(!firstEdgeMatches)
        context.clipPath(makeQuadPath(q0, q1, q2, q3), .NonZero)
        context.setShouldAntialias(wasAntialiased)
        return
    }

    // Square off the end which shouldn't be affected by antialiasing, and clip.
    let isHorizontal = side == .Top || side == .Bottom
    let firstCorner =
        isHorizontal
        ? WebCore.FloatPoint(q3.x(), q2.y())
        : WebCore.FloatPoint(q2.x(), q3.y())
    let firstQuadPath = makePentagonPath(q0, q1, q2, firstCorner, q3)

    let wasAntialiased = context.shouldAntialias()
    context.setShouldAntialias(!firstEdgeMatches)
    context.clipPath(firstQuadPath, .NonZero)

    let secondCorner =
        isHorizontal
        ? WebCore.FloatPoint(q0.x(), q1.y())
        : WebCore.FloatPoint(q1.x(), q0.y())
    let secondQuadPath = makePentagonPath(q0, secondCorner, q1, q2, q3)

    // Antialiasing affects the second side.
    context.setShouldAntialias(!secondEdgeMatches)
    context.clipPath(secondQuadPath, .NonZero)

    context.setShouldAntialias(wasAntialiased)
}

private func computeDrawBoxSideFromPath(
    _ context: WebCore.LentGraphicsContext,
    _ borderShape: WebCore.BorderShapeView,
    _ borderPath: WebCore.Path,
    _ edges: WebCore.BorderEdges,
    _ thickness: Float,
    _ drawThickness: Float,
    _ side: WebCore.BoxSide,
    _ color: WebCore.Color,
    _ borderStyle: WebCore.BorderStyle,
    _ bleedAvoidance: WebCore.BleedAvoidance,
    _ deviceScaleFactor: Float
) {
    if thickness <= 0 {
        return
    }

    var effectiveStyle = borderStyle
    if effectiveStyle == .Double && thickness < 3 {
        effectiveStyle = .Solid
    }

    var paintColor = color

    switch effectiveStyle {
    case .None, .Hidden:
        return

    case .Dotted, .Dashed:
        context.setStrokeColor(paintColor)

        // The stroke is doubled here because the provided path is the
        // outside edge of the border so half the stroke is clipped off.
        // The extra multiplier is so that the clipping mask can antialias
        // the edges to prevent jaggies.
        context.setStrokeThickness(drawThickness * 2 * Float(1.1))
        context.setStrokeStyle(effectiveStyle == .Dashed ? .DashedStroke : .DottedStroke)

        // If the number of dashes that fit in the path is odd and non-integral then we
        // will have an awkwardly-sized dash at the end of the path. To try to avoid that
        // here, we simply make the whitespace dashes ever so slightly bigger.
        // FIXME: This could be even better if we tried to manipulate the dash offset
        // and possibly the gapLength to get the corners dash-symmetrical.
        let dashLength = thickness * (effectiveStyle == .Dashed ? Float(3.0) : Float(1.0))
        var gapLength = dashLength
        let numberOfDashes = borderPath.length() / dashLength
        // Don't try to show dashes if we have less than 2 dashes + 2 gaps.
        // FIXME: should do this test per side.
        if numberOfDashes >= 4 {
            if numberOfDashes < Float(Int32.max) {
                let truncatedDashes = Int32(numberOfDashes)
                let evenNumberOfFullDashes = (truncatedDashes % 2) == 0
                let integralNumberOfDashes = (numberOfDashes - Float(truncatedDashes)) == 0
                if !evenNumberOfFullDashes && !integralNumberOfDashes {
                    let numberOfGaps = numberOfDashes / 2
                    gapLength += dashLength / numberOfGaps
                }
            }

            context.setLineDashPair(dashLength, gapLength, dashLength)
        }

        // FIXME: stroking the border path causes issues with tight corners:
        // https://bugs.webkit.org/show_bug.cgi?id=58711
        // Also, to get the best appearance we should stroke a path between the two borders.
        context.strokePath(borderPath)
        return

    case .Double:
        let thirdInsets = doubleBorderThirdInsets(edges)

        // Draw inner border line
        do {
            context.save()
            defer { context.restore() }

            borderShape.clipInnerShapeWithBorderWidths(context, thirdInsets.inner, deviceScaleFactor, false)
            computeDrawBoxSideFromPath(
                context,
                borderShape,
                borderPath,
                edges,
                thickness,
                drawThickness,
                side,
                paintColor,
                .Solid,
                bleedAvoidance,
                deviceScaleFactor
            )
        }

        // Draw outer border line
        borderShape.clipInnerShapeWithBorderWidths(context, thirdInsets.outer, deviceScaleFactor, true)
        computeDrawBoxSideFromPath(
            context,
            borderShape,
            borderPath,
            edges,
            thickness,
            drawThickness,
            side,
            paintColor,
            .Solid,
            bleedAvoidance,
            deviceScaleFactor
        )
        return

    case .Ridge, .Groove:
        let s1: WebCore.BorderStyle = effectiveStyle == .Groove ? .Inset : .Outset
        let s2: WebCore.BorderStyle = effectiveStyle == .Groove ? .Outset : .Inset

        // Paint full border
        computeDrawBoxSideFromPath(
            context,
            borderShape,
            borderPath,
            edges,
            thickness,
            drawThickness,
            side,
            paintColor,
            s1,
            bleedAvoidance,
            deviceScaleFactor
        )

        // Paint inner only
        context.save()
        defer { context.restore() }

        let midWidths = WebCore.BorderShape.LayoutUnitEdges(
            WebCore.LayoutUnit(Double(edges.edge(at: .Top).widthForPainting() / 2)),
            WebCore.LayoutUnit(Double(edges.edge(at: .Right).widthForPainting() / 2)),
            WebCore.LayoutUnit(Double(edges.edge(at: .Bottom).widthForPainting() / 2)),
            WebCore.LayoutUnit(Double(edges.edge(at: .Left).widthForPainting() / 2))
        )
        borderShape.clipInnerShapeWithBorderWidths(context, midWidths, deviceScaleFactor, false)

        computeDrawBoxSideFromPath(
            context,
            borderShape,
            borderPath,
            edges,
            thickness,
            drawThickness,
            side,
            paintColor,
            s2,
            bleedAvoidance,
            deviceScaleFactor
        )
        return

    case .Inset, .Outset:
        paintColor = computeCalculateBorderStyleColor(effectiveStyle, side, paintColor)

    case .Solid:
        break

    @unknown default:
        break
    }

    context.setStrokeStyle(.NoStroke)
    context.setFillColor(paintColor)

    let borderRect = WebCore.BorderShape.snappedOuterRectSwift(borderShape, deviceScaleFactor)
    context.drawRect(borderRect, 1)
}

private func computeDrawLineForBoxSide(
    _ context: WebCore.LentGraphicsContext,
    _ deviceScaleFactor: Float,
    _ rect: WebCore.FloatRect,
    _ side: WebCore.BoxSide,
    _ color: WebCore.Color,
    _ borderStyle: WebCore.BorderStyle,
    _ adjacentWidth1: Float,
    _ adjacentWidth2: Float,
    _ antialias: Bool
) {
    func drawBorderRect(_ rect: WebCore.FloatRect) {
        if rect.isEmpty() {
            return
        }
        context.drawRect(rect, 1)
    }

    func drawLineFor(
        _ rect: WebCore.FloatRect,
        _ side: WebCore.BoxSide,
        _ borderStyle: WebCore.BorderStyle,
        _ adjacent: WebCore.FloatSize
    ) {
        if rect.isEmpty() {
            return
        }
        computeDrawLineForBoxSide(
            context,
            deviceScaleFactor,
            rect,
            side,
            color,
            borderStyle,
            adjacent.width(),
            adjacent.height(),
            antialias
        )
    }

    var x1 = rect.x()
    var x2 = rect.maxX()
    var y1 = rect.y()
    var y2 = rect.maxY()
    let thickness: Float
    let length: Float
    if side == .Top || side == .Bottom {
        thickness = y2 - y1
        length = x2 - x1
    } else {
        thickness = x2 - x1
        length = y2 - y1
    }

    // FIXME: We really would like this check to be an ASSERT as we don't want to draw empty borders. However
    // nothing guarantees that the following recursive calls to drawLineForBoxSide will have non-null dimensions.
    if thickness == 0 || length == 0 {
        return
    }

    var effectiveStyle = borderStyle
    if effectiveStyle == .Double && (thickness * deviceScaleFactor) < 3 {
        effectiveStyle = .Solid
    }

    var paintColor = color

    switch effectiveStyle {
    case .None, .Hidden:
        return

    case .Dotted, .Dashed:
        let wasAntialiased = context.shouldAntialias()
        let oldStrokeStyle = context.strokeStyle()
        context.setShouldAntialias(antialias)
        context.setStrokeColor(paintColor)
        context.setStrokeThickness(thickness)
        context.setStrokeStyle(effectiveStyle == .Dashed ? .DashedStroke : .DottedStroke)
        context.drawLine(
            WebCore.roundPointToDevicePixels(WebCore.LayoutPoint(WebCore.FloatPoint(x1, y1)), deviceScaleFactor, true, true),
            WebCore.roundPointToDevicePixels(WebCore.LayoutPoint(WebCore.FloatPoint(x2, y2)), deviceScaleFactor, true, true)
        )
        context.setShouldAntialias(wasAntialiased)
        context.setStrokeStyle(oldStrokeStyle)

    case .Double:
        let thirdOfThickness = WebCore.ceilToDevicePixel(thickness / 3, deviceScaleFactor)
        assert(thirdOfThickness != 0)

        if adjacentWidth1 == 0 && adjacentWidth2 == 0 {
            let oldStrokeStyle = context.strokeStyle()
            context.setStrokeStyle(.NoStroke)
            context.setFillColor(paintColor)

            let wasAntialiased = context.shouldAntialias()
            context.setShouldAntialias(antialias)

            switch side {
            case .Top, .Bottom:
                drawBorderRect(
                    WebCore.snapRectToDevicePixels(
                        WebCore.LayoutRect(WebCore.FloatPoint(x1, y1), WebCore.FloatSize(length, thirdOfThickness)),
                        deviceScaleFactor
                    )
                )
                drawBorderRect(
                    WebCore.snapRectToDevicePixels(
                        WebCore.LayoutRect(
                            WebCore.FloatPoint(x1, y2 - thirdOfThickness),
                            WebCore.FloatSize(length, thirdOfThickness)
                        ),
                        deviceScaleFactor
                    )
                )
            case .Left, .Right:
                drawBorderRect(
                    WebCore.snapRectToDevicePixels(
                        WebCore.LayoutRect(WebCore.FloatPoint(x1, y1), WebCore.FloatSize(thirdOfThickness, length)),
                        deviceScaleFactor
                    )
                )
                drawBorderRect(
                    WebCore.snapRectToDevicePixels(
                        WebCore.LayoutRect(
                            WebCore.FloatPoint(x2 - thirdOfThickness, y1),
                            WebCore.FloatSize(thirdOfThickness, length)
                        ),
                        deviceScaleFactor
                    )
                )
            @unknown default:
                break
            }

            context.setShouldAntialias(wasAntialiased)
            context.setStrokeStyle(oldStrokeStyle)
        } else {
            let adjacent1BigThird = WebCore.ceilToDevicePixel(adjacentWidth1 / 3, deviceScaleFactor)
            let adjacent2BigThird = WebCore.ceilToDevicePixel(adjacentWidth2 / 3, deviceScaleFactor)
            let adjacentThirds = WebCore.FloatSize(adjacent1BigThird, adjacent2BigThird)

            let offset1 = WebCore.floorToDevicePixel(abs(adjacentWidth1) * 2 / 3, deviceScaleFactor)
            let offset2 = WebCore.floorToDevicePixel(abs(adjacentWidth2) * 2 / 3, deviceScaleFactor)

            let mitreOffset1: Float = adjacentWidth1 < 0 ? offset1 : 0
            let mitreOffset2: Float = adjacentWidth1 > 0 ? offset1 : 0
            let mitreOffset3: Float = adjacentWidth2 < 0 ? offset2 : 0
            let mitreOffset4: Float = adjacentWidth2 > 0 ? offset2 : 0

            switch side {
            case .Top:
                let firstRect = WebCore.snapRectToDevicePixels(
                    WebCore.LayoutRect(
                        WebCore.FloatPoint(x1 + mitreOffset1, y1),
                        WebCore.FloatSize((x2 - mitreOffset3) - (x1 + mitreOffset1), thirdOfThickness)
                    ),
                    deviceScaleFactor
                )
                drawLineFor(firstRect, side, .Solid, adjacentThirds)

                let secondRect = WebCore.snapRectToDevicePixels(
                    WebCore.LayoutRect(
                        WebCore.FloatPoint(x1 + mitreOffset2, y2 - thirdOfThickness),
                        WebCore.FloatSize((x2 - mitreOffset4) - (x1 + mitreOffset2), thirdOfThickness)
                    ),
                    deviceScaleFactor
                )
                drawLineFor(secondRect, side, .Solid, adjacentThirds)

            case .Left:
                let firstRect = WebCore.snapRectToDevicePixels(
                    WebCore.LayoutRect(
                        WebCore.FloatPoint(x1, y1 + mitreOffset1),
                        WebCore.FloatSize(thirdOfThickness, (y2 - mitreOffset3) - (y1 + mitreOffset1))
                    ),
                    deviceScaleFactor
                )
                drawLineFor(firstRect, side, .Solid, adjacentThirds)

                let secondRect = WebCore.snapRectToDevicePixels(
                    WebCore.LayoutRect(
                        WebCore.FloatPoint(x2 - thirdOfThickness, y1 + mitreOffset2),
                        WebCore.FloatSize(thirdOfThickness, (y2 - mitreOffset4) - (y1 + mitreOffset2))
                    ),
                    deviceScaleFactor
                )
                drawLineFor(secondRect, side, .Solid, adjacentThirds)

            case .Bottom:
                let firstRect = WebCore.snapRectToDevicePixels(
                    WebCore.LayoutRect(
                        WebCore.FloatPoint(x1 + mitreOffset2, y1),
                        WebCore.FloatSize((x2 - mitreOffset4) - (x1 + mitreOffset2), thirdOfThickness)
                    ),
                    deviceScaleFactor
                )
                drawLineFor(firstRect, side, .Solid, adjacentThirds)

                let secondRect = WebCore.snapRectToDevicePixels(
                    WebCore.LayoutRect(
                        WebCore.FloatPoint(x1 + mitreOffset1, y2 - thirdOfThickness),
                        WebCore.FloatSize((x2 - mitreOffset3) - (x1 + mitreOffset1), thirdOfThickness)
                    ),
                    deviceScaleFactor
                )
                drawLineFor(secondRect, side, .Solid, adjacentThirds)

            case .Right:
                let firstRect = WebCore.snapRectToDevicePixels(
                    WebCore.LayoutRect(
                        WebCore.FloatPoint(x1, y1 + mitreOffset2),
                        WebCore.FloatSize(thirdOfThickness, (y2 - mitreOffset4) - (y1 + mitreOffset2))
                    ),
                    deviceScaleFactor
                )
                drawLineFor(firstRect, side, .Solid, adjacentThirds)

                let secondRect = WebCore.snapRectToDevicePixels(
                    WebCore.LayoutRect(
                        WebCore.FloatPoint(x2 - thirdOfThickness, y1 + mitreOffset1),
                        WebCore.FloatSize(thirdOfThickness, (y2 - mitreOffset3) - (y1 + mitreOffset1))
                    ),
                    deviceScaleFactor
                )
                drawLineFor(secondRect, side, .Solid, adjacentThirds)

            @unknown default:
                break
            }
        }

    case .Ridge, .Groove:
        let s1: WebCore.BorderStyle = effectiveStyle == .Groove ? .Inset : .Outset
        let s2: WebCore.BorderStyle = effectiveStyle == .Groove ? .Outset : .Inset

        let adjacent1BigHalf = WebCore.ceilToDevicePixel(adjacentWidth1 / 2, deviceScaleFactor)
        let adjacent2BigHalf = WebCore.ceilToDevicePixel(adjacentWidth2 / 2, deviceScaleFactor)
        let adjacent1SmallHalf = WebCore.floorToDevicePixel(adjacentWidth1 / 2, deviceScaleFactor)
        let adjacent2SmallHalf = WebCore.floorToDevicePixel(adjacentWidth2 / 2, deviceScaleFactor)

        let isTopOrLeft = side == .Top || side == .Left
        let isBottomOrRight = side == .Bottom || side == .Right

        let offset1: Float =
            ((isTopOrLeft && adjacentWidth1 < 0) || (isBottomOrRight && adjacentWidth1 > 0))
            ? WebCore.floorToDevicePixel(adjacentWidth1 / 2, deviceScaleFactor)
            : 0
        let offset2: Float =
            ((isTopOrLeft && adjacentWidth2 < 0) || (isBottomOrRight && adjacentWidth2 > 0))
            ? WebCore.ceilToDevicePixel(adjacentWidth2 / 2, deviceScaleFactor)
            : 0
        let offset3: Float =
            ((isTopOrLeft && adjacentWidth1 > 0) || (isBottomOrRight && adjacentWidth1 < 0))
            ? WebCore.floorToDevicePixel(abs(adjacentWidth1) / 2, deviceScaleFactor)
            : 0
        let offset4: Float =
            ((isTopOrLeft && adjacentWidth2 > 0) || (isBottomOrRight && adjacentWidth2 < 0))
            ? WebCore.ceilToDevicePixel(adjacentWidth2 / 2, deviceScaleFactor)
            : 0

        let adjustedX = WebCore.ceilToDevicePixel(floatMidpoint(x1, x2), deviceScaleFactor)
        let adjustedY = WebCore.ceilToDevicePixel(floatMidpoint(y1, y2), deviceScaleFactor)
        // Quads can't use the default snapping rect functions.
        x1 = WebCore.roundToDevicePixel(x1, deviceScaleFactor, false)
        x2 = WebCore.roundToDevicePixel(x2, deviceScaleFactor, false)
        y1 = WebCore.roundToDevicePixel(y1, deviceScaleFactor, false)
        y2 = WebCore.roundToDevicePixel(y2, deviceScaleFactor, false)

        let bigHalf = WebCore.FloatSize(adjacent1BigHalf, adjacent2BigHalf)
        let smallHalf = WebCore.FloatSize(adjacent1SmallHalf, adjacent2SmallHalf)

        switch side {
        case .Top:
            drawLineFor(
                WebCore.FloatRect(WebCore.FloatPoint(x1 + offset1, y1), WebCore.FloatPoint(x2 - offset2, adjustedY)),
                side,
                s1,
                bigHalf
            )
            drawLineFor(
                WebCore.FloatRect(WebCore.FloatPoint(x1 + offset3, adjustedY), WebCore.FloatPoint(x2 - offset4, y2)),
                side,
                s2,
                smallHalf
            )
        case .Left:
            drawLineFor(
                WebCore.FloatRect(WebCore.FloatPoint(x1, y1 + offset1), WebCore.FloatPoint(adjustedX, y2 - offset2)),
                side,
                s1,
                bigHalf
            )
            drawLineFor(
                WebCore.FloatRect(WebCore.FloatPoint(adjustedX, y1 + offset3), WebCore.FloatPoint(x2, y2 - offset4)),
                side,
                s2,
                smallHalf
            )
        case .Bottom:
            drawLineFor(
                WebCore.FloatRect(WebCore.FloatPoint(x1 + offset1, y1), WebCore.FloatPoint(x2 - offset2, adjustedY)),
                side,
                s2,
                bigHalf
            )
            drawLineFor(
                WebCore.FloatRect(WebCore.FloatPoint(x1 + offset3, adjustedY), WebCore.FloatPoint(x2 - offset4, y2)),
                side,
                s1,
                smallHalf
            )
        case .Right:
            drawLineFor(
                WebCore.FloatRect(WebCore.FloatPoint(x1, y1 + offset1), WebCore.FloatPoint(adjustedX, y2 - offset2)),
                side,
                s2,
                bigHalf
            )
            drawLineFor(
                WebCore.FloatRect(WebCore.FloatPoint(adjustedX, y1 + offset3), WebCore.FloatPoint(x2, y2 - offset4)),
                side,
                s1,
                smallHalf
            )
        @unknown default:
            break
        }

    case .Inset, .Outset:
        paintColor = computeCalculateBorderStyleColor(effectiveStyle, side, paintColor)
        fallthrough

    case .Solid:
        let oldStrokeStyle = context.strokeStyle()
        assert(x2 >= x1)
        assert(y2 >= y1)
        if adjacentWidth1 == 0 && adjacentWidth2 == 0 {
            context.setStrokeStyle(.NoStroke)
            context.setFillColor(paintColor)
            let wasAntialiased = context.shouldAntialias()
            context.setShouldAntialias(antialias)
            drawBorderRect(
                WebCore.snapRectToDevicePixels(
                    WebCore.LayoutRect(WebCore.FloatPoint(x1, y1), WebCore.FloatSize(x2 - x1, y2 - y1)),
                    deviceScaleFactor
                )
            )
            context.setShouldAntialias(wasAntialiased)
            context.setStrokeStyle(oldStrokeStyle)
            return
        }

        // FIXME: These roundings should be replaced by ASSERT(device pixel positioned) when all the callers have transitioned to device pixels.
        x1 = WebCore.roundToDevicePixel(x1, deviceScaleFactor, false)
        y1 = WebCore.roundToDevicePixel(y1, deviceScaleFactor, false)
        x2 = WebCore.roundToDevicePixel(x2, deviceScaleFactor, false)
        y2 = WebCore.roundToDevicePixel(y2, deviceScaleFactor, false)

        let quadPath: WebCore.Path
        switch side {
        case .Top:
            quadPath = makeQuadPath(
                WebCore.FloatPoint(x1 + max(-adjacentWidth1, 0), y1),
                WebCore.FloatPoint(x1 + max(adjacentWidth1, 0), y2),
                WebCore.FloatPoint(x2 - max(adjacentWidth2, 0), y2),
                WebCore.FloatPoint(x2 - max(-adjacentWidth2, 0), y1)
            )
        case .Bottom:
            quadPath = makeQuadPath(
                WebCore.FloatPoint(x1 + max(adjacentWidth1, 0), y1),
                WebCore.FloatPoint(x1 + max(-adjacentWidth1, 0), y2),
                WebCore.FloatPoint(x2 - max(-adjacentWidth2, 0), y2),
                WebCore.FloatPoint(x2 - max(adjacentWidth2, 0), y1)
            )
        case .Left:
            quadPath = makeQuadPath(
                WebCore.FloatPoint(x1, y1 + max(-adjacentWidth1, 0)),
                WebCore.FloatPoint(x1, y2 - max(-adjacentWidth2, 0)),
                WebCore.FloatPoint(x2, y2 - max(adjacentWidth2, 0)),
                WebCore.FloatPoint(x2, y1 + max(adjacentWidth1, 0))
            )
        case .Right:
            quadPath = makeQuadPath(
                WebCore.FloatPoint(x1, y1 + max(adjacentWidth1, 0)),
                WebCore.FloatPoint(x1, y2 - max(adjacentWidth2, 0)),
                WebCore.FloatPoint(x2, y2 - max(-adjacentWidth2, 0)),
                WebCore.FloatPoint(x2, y1 + max(-adjacentWidth1, 0))
            )
        @unknown default:
            assertionFailure()
            return
        }

        context.setStrokeStyle(.NoStroke)
        context.setFillColor(paintColor)
        let wasAntialiased = context.shouldAntialias()
        context.setShouldAntialias(antialias)
        context.fillPath(quadPath)
        context.setShouldAntialias(wasAntialiased)
        context.setStrokeStyle(oldStrokeStyle)

    @unknown default:
        break
    }
}

private func computePaintOneBorderSide(
    _ context: WebCore.LentGraphicsContext,
    _ borderShape: WebCore.BorderShapeView,
    _ sides: WebCore.Paint.BorderPainter.SidesData,
    _ sideRect: WebCore.LayoutRect,
    _ side: WebCore.BoxSide,
    _ adjacentSide1: WebCore.BoxSide,
    _ adjacentSide2: WebCore.BoxSide,
    _ path: WebCore.Path?,
    _ antialias: Bool,
    _ overrideColor: WebCore.Color?,
    _ deviceScaleFactor: Float
) {
    let edgeToRender = sides.edges.edge(at: side)
    assert(edgeToRender.widthForPainting() != 0)
    let adjacentEdge1 = sides.edges.edge(at: adjacentSide1)
    let adjacentEdge2 = sides.edges.edge(at: adjacentSide2)

    var mitreAdjacentSide1 = joinRequiresMitre(side, adjacentSide1, sides.edges, !antialias)
    var mitreAdjacentSide2 = joinRequiresMitre(side, adjacentSide2, sides.edges, !antialias)

    let adjacentSide1StylesMatch = colorsMatchAtCorner(side, adjacentSide1, sides.edges)
    let adjacentSide2StylesMatch = colorsMatchAtCorner(side, adjacentSide2, sides.edges)

    let colorToPaint = overrideColor ?? edgeToRender.colorValue()

    if let path {
        context.save()
        defer { context.restore() }

        computeClipBorderSidePolygon(
            context,
            borderShape,
            side,
            adjacentSide1StylesMatch,
            adjacentSide2StylesMatch,
            deviceScaleFactor
        )

        let thickness = max(
            max(edgeToRender.widthForPainting(), adjacentEdge1.widthForPainting()),
            adjacentEdge2.widthForPainting()
        )
        computeDrawBoxSideFromPath(
            context,
            borderShape,
            path,
            sides.edges,
            edgeToRender.widthForPainting(),
            thickness,
            side,
            colorToPaint,
            edgeToRender.style(),
            sides.bleedAvoidance,
            deviceScaleFactor
        )
    } else {
        let clipForStyle = styleRequiresClipPolygon(edgeToRender.style()) && (mitreAdjacentSide1 || mitreAdjacentSide2)
        let clipAdjacentSide1 = colorNeedsAntiAliasAtCorner(side, adjacentSide1, sides.edges) && mitreAdjacentSide1
        let clipAdjacentSide2 = colorNeedsAntiAliasAtCorner(side, adjacentSide2, sides.edges) && mitreAdjacentSide2
        let shouldClip = clipForStyle || clipAdjacentSide1 || clipAdjacentSide2

        if shouldClip {
            context.save()
        }
        defer {
            if shouldClip {
                context.restore()
            }
        }

        if shouldClip {
            let aliasAdjacentSide1 = clipAdjacentSide1 || (clipForStyle && mitreAdjacentSide1)
            let aliasAdjacentSide2 = clipAdjacentSide2 || (clipForStyle && mitreAdjacentSide2)
            computeClipBorderSidePolygon(
                context,
                borderShape,
                side,
                !aliasAdjacentSide1,
                !aliasAdjacentSide2,
                deviceScaleFactor
            )
            // Since we clipped, no need to draw with a mitre.
            mitreAdjacentSide1 = false
            mitreAdjacentSide2 = false
        }

        let floatSideRect = WebCore.FloatRect(
            sideRect.x().toFloat(),
            sideRect.y().toFloat(),
            sideRect.width().toFloat(),
            sideRect.height().toFloat()
        )
        computeDrawLineForBoxSide(
            context,
            deviceScaleFactor,
            floatSideRect,
            side,
            colorToPaint,
            edgeToRender.style(),
            mitreAdjacentSide1 ? adjacentEdge1.widthForPainting() : 0,
            mitreAdjacentSide2 ? adjacentEdge2.widthForPainting() : 0,
            antialias
        )
    }
}

private func computePaintBorderSides(
    _ context: WebCore.LentGraphicsContext,
    _ borderShape: WebCore.BorderShapeView,
    _ sides: WebCore.Paint.BorderPainter.SidesData,
    _ edgeSet: BorderSideSet,
    _ antialias: Bool,
    _ overrideColor: WebCore.Color?,
    _ deviceScaleFactor: Float
) {
    let roundedPath: WebCore.Path? =
        sides.outerEdgeIsRectangular ? nil : WebCore.BorderShape.pathForOuterShapeSwift(borderShape, deviceScaleFactor)
    let innerEdgeRadii = borderShape.innerEdgeRoundedRect().radiiVal
    let borderWidths = borderShape.borderWidths()

    // The inner border adjustment for bleed avoidance mode BleedAvoidance::BackgroundOverBorder
    // is only applied to sideRect, which is okay since BleedAvoidance::BackgroundOverBorder
    // is only to be used for solid borders and the shape of the border painted by drawBoxSideFromPath
    // only depends on sideRect when painting solid borders.
    func paintOneSide(
        _ side: WebCore.BoxSide,
        _ adjacentSide1: WebCore.BoxSide,
        _ adjacentSide2: WebCore.BoxSide
    ) {
        let edge = sides.edges.edge(at: side)
        if !edge.shouldRender() || !edgeSet.contains(BorderSideSet(side)) {
            return
        }

        var sideRect = borderShape.borderRoundedRect().rectVal
        let firstRadius: WebCore.LayoutSize
        let secondRadius: WebCore.LayoutSize

        switch side {
        case .Top:
            sideRect.setHeight(borderWidths.topVal)
            firstRadius = innerEdgeRadii.topLeftVal
            secondRadius = innerEdgeRadii.topRightVal
        case .Right:
            sideRect.shiftXEdgeTo(sideRect.maxX() - borderWidths.rightVal)
            firstRadius = innerEdgeRadii.bottomRightVal
            secondRadius = innerEdgeRadii.topRightVal
        case .Bottom:
            sideRect.shiftYEdgeTo(sideRect.maxY() - borderWidths.bottomVal)
            firstRadius = innerEdgeRadii.bottomLeftVal
            secondRadius = innerEdgeRadii.bottomRightVal
        case .Left:
            sideRect.setWidth(borderWidths.leftVal)
            firstRadius = innerEdgeRadii.bottomLeftVal
            secondRadius = innerEdgeRadii.topLeftVal
        @unknown default:
            assertionFailure()
            return
        }

        let borderWillArcInnerEdge = !firstRadius.isEmpty() || !secondRadius.isEmpty()
        let usePath =
            !sides.outerEdgeIsRectangular
            && (borderStyleHasInnerDetail(edge.style())
                || borderWillArcInnerEdge
                || WebCore.BorderShape.hasNonRoundCornerShapeSwift(borderShape))

        computePaintOneBorderSide(
            context,
            borderShape,
            sides,
            sideRect,
            side,
            adjacentSide1,
            adjacentSide2,
            usePath ? roundedPath : nil,
            antialias,
            overrideColor,
            deviceScaleFactor
        )
    }

    paintOneSide(.Top, .Left, .Right)
    paintOneSide(.Bottom, .Left, .Right)
    paintOneSide(.Left, .Top, .Bottom)
    paintOneSide(.Right, .Top, .Bottom)
}

private func computePaintTranslucentBorderSides(
    _ context: WebCore.LentGraphicsContext,
    _ borderShape: WebCore.BorderShapeView,
    _ sides: WebCore.Paint.BorderPainter.SidesData,
    _ initialEdgesToDraw: BorderSideSet,
    _ antialias: Bool,
    _ deviceScaleFactor: Float
) {
    // willBeOverdrawn assumes that we draw in order: top, bottom, left, right.
    // This is different from BoxSide enum order.
    let paintOrderSides: [WebCore.BoxSide] = [.Top, .Bottom, .Left, .Right]
    var edgesToDraw = initialEdgesToDraw

    while !edgesToDraw.isEmpty {
        // Find undrawn edges sharing a color.
        var commonColor = WebCore.Color()
        var commonColorEdgeSet: BorderSideSet = []

        for side in paintOrderSides {
            let sideBit = BorderSideSet(side)
            if !edgesToDraw.contains(sideBit) {
                continue
            }

            let edgeColor = sides.edges.edge(at: side).colorValue()
            let includeEdge: Bool
            if commonColorEdgeSet.isEmpty {
                commonColor = edgeColor
                includeEdge = true
            } else {
                includeEdge = WebCore.equalIgnoringSemanticColor(edgeColor, commonColor)
            }

            if includeEdge {
                commonColorEdgeSet.insert(sideBit)
            }
        }

        let useTransparencyLayer = commonColorEdgeSet.includesAdjacentEdges && !commonColor.isOpaque()
        if useTransparencyLayer {
            context.beginTransparencyLayer(commonColor.alphaAsFloat())
            commonColor = commonColor.opaqueColor()
        }

        computePaintBorderSides(
            context,
            borderShape,
            sides,
            commonColorEdgeSet,
            antialias,
            commonColor,
            deviceScaleFactor
        )

        if useTransparencyLayer {
            context.endTransparencyLayer()
        }

        edgesToDraw.subtract(commonColorEdgeSet)
    }
}

private func computePaintSides(
    _ context: WebCore.LentGraphicsContext,
    _ paintInfoRect: WebCore.LayoutRect,
    _ borderShape: WebCore.BorderShapeView,
    _ sides: WebCore.Paint.BorderPainter.SidesData,
    _ deviceScaleFactor: Float
) {
    assert(!context.paintingDisabled())

    if borderShape.requiresPathBasedRendering() {
        computePaintBorderShape(context, borderShape, sides, deviceScaleFactor)
        return
    }

    // If no borders intersects with the dirty area, we can skip the painting.
    if WebCore.BorderShape.innerShapeContainsSwift(borderShape, paintInfoRect) {
        return
    }

    var haveAlphaColor = false
    var haveAllDoubleEdges = true
    var numEdgesVisible = 4
    var allEdgesShareColor = true
    var firstVisibleSide: WebCore.BoxSide?
    var edgesToDraw: BorderSideSet = []

    for boxSide in allBorderSides {
        let currEdge = sides.edges.edge(at: boxSide)

        if currEdge.shouldRender() {
            edgesToDraw.insert(BorderSideSet(boxSide))
        }

        if currEdge.presentButInvisible() {
            numEdgesVisible -= 1
            allEdgesShareColor = false
            continue
        }

        if currEdge.widthForPainting() == 0 {
            numEdgesVisible -= 1
            continue
        }

        let currColor = currEdge.colorValue()
        if let firstSide = firstVisibleSide {
            if !WebCore.equalIgnoringSemanticColor(currColor, sides.edges.edge(at: firstSide).colorValue()) {
                allEdgesShareColor = false
            }
        } else {
            firstVisibleSide = boxSide
        }

        if !currColor.isOpaque() {
            haveAlphaColor = true
        }

        if currEdge.style() != .Double {
            haveAllDoubleEdges = false
        }
    }

    if (sides.haveAllSolidEdges || haveAllDoubleEdges) && allEdgesShareColor {
        // Fast path for drawing all solid edges and all unrounded double edges which need path-based rendering because of rounding or alpha colors.
        if numEdgesVisible == 4 && (!sides.outerEdgeIsRectangular || haveAlphaColor), let firstSide = firstVisibleSide {
            let uniformColor = sides.edges.edge(at: firstSide).colorValue()
            if sides.haveAllSolidEdges {
                var path = WebCore.BorderShape.pathForOuterShapeSwift(borderShape, deviceScaleFactor)
                path = WebCore.BorderShape.addInnerShapeToPathSwift(borderShape, path, deviceScaleFactor)
                context.setFillRule(.EvenOdd)
                context.setFillColor(uniformColor)
                context.fillPath(path)
                return
            }

            if haveAllDoubleEdges {
                let thirdInsets = doubleBorderThirdInsets(sides.edges)
                var path = WebCore.BorderShape.pathForOuterShapeSwift(borderShape, deviceScaleFactor)
                path = borderShape.addingInnerShapeWithBorderWidthsToPath(path, thirdInsets.outer, deviceScaleFactor)
                path = borderShape.addingInnerShapeWithBorderWidthsToPath(path, thirdInsets.inner, deviceScaleFactor)
                path = WebCore.BorderShape.addInnerShapeToPathSwift(borderShape, path, deviceScaleFactor)
                context.setFillRule(.EvenOdd)
                context.setFillColor(uniformColor)
                context.fillPath(path)
                return
            }
        }

        // Avoid creating transparent layers
        if sides.haveAllSolidEdges
            && numEdgesVisible != 4
            && sides.outerEdgeIsRectangular
            && haveAlphaColor,
            let firstSide = firstVisibleSide
        {
            let outerBorderRect = borderShape.borderRoundedRect().rectVal
            var path = WebCore.Path()
            for side in allBorderSides where sides.edges.edge(at: side).shouldRender() {
                path.addRect(
                    WebCore.snapRectToDevicePixels(
                        calculateSideRect(outerBorderRect, sides.edges, side),
                        deviceScaleFactor
                    )
                )
            }

            context.setFillRule(.NonZero)
            context.setFillColor(sides.edges.edge(at: firstSide).colorValue())
            context.fillPath(path)
            return
        }
    }

    let clipToOuterBorder = !sides.outerEdgeIsRectangular
    let shouldSaveState = clipToOuterBorder && !sides.appliedClipAlready
    if shouldSaveState {
        context.save()
    }
    defer {
        if shouldSaveState {
            context.restore()
        }
    }

    if clipToOuterBorder {
        // Clip to the inner and outer radii rects.
        if sides.bleedAvoidance != .UseTransparencyLayer {
            WebCore.BorderShape.clipToOuterShapeSwift(borderShape, context, deviceScaleFactor)
        }
        WebCore.BorderShape.clipOutInnerShapeSwift(borderShape, context, deviceScaleFactor)
    }

    // If only one edge visible antialiasing doesn't create seams
    let antialias = computeShouldAntialiasLines(context) || numEdgesVisible == 1
    if haveAlphaColor {
        computePaintTranslucentBorderSides(context, borderShape, sides, edgesToDraw, antialias, deviceScaleFactor)
    } else {
        computePaintBorderSides(context, borderShape, sides, edgesToDraw, antialias, nil, deviceScaleFactor)
    }
}

// MARK: - BorderPainter Implementation

extension WebCore.Paint.BorderPainter {
    @cxx
    @implementation
    static func decorationHasAllSimpleEdgesImpl(_ edges: WebCore.BorderEdges) -> Bool {
        computeDecorationHasAllSimpleEdges(edges)
    }

    @cxx
    @implementation
    static func decorationHasAllSolidEdgesImpl(_ edges: WebCore.BorderEdges) -> Bool {
        computeDecorationHasAllSolidEdges(edges)
    }

    @cxx
    @implementation
    static func sizeForDevicePixelImpl(
        _ transform: WebCore.AffineTransform,
        _ devicePixelRatio: Float
    ) -> WebCore.LayoutSize {
        computeSizeForDevicePixel(transform, devicePixelRatio)
    }

    internal static func shrinkRectByOneDevicePixelSwift(
        _ ctm: WebCore.AffineTransform,
        _ rect: WebCore.LayoutRect,
        _ devicePixelRatio: Float
    ) -> WebCore.LayoutRect {
        shrinkRectByOneDevicePixelImpl(ctm, rect, devicePixelRatio)
    }

    @cxx
    @implementation
    static func shrinkRectByOneDevicePixelImpl(
        _ transform: WebCore.AffineTransform,
        _ rect: WebCore.LayoutRect,
        _ devicePixelRatio: Float
    ) -> WebCore.LayoutRect {
        computeShrinkRectByOneDevicePixel(transform, rect, devicePixelRatio)
    }

    @cxx
    @implementation
    static func shouldAntialiasLinesImpl(_ context: WebCore.LentGraphicsContext) -> Bool {
        computeShouldAntialiasLines(context)
    }

    @cxx
    @implementation
    static func paintBorderSidesImpl(
        _ context: WebCore.LentGraphicsContext,
        _ paintInfoRect: WebCore.LayoutRect,
        _ borderShape: WebCore.BorderShapeView,
        _ edges: WebCore.BorderEdges,
        _ bleedAvoidance: WebCore.BleedAvoidance,
        _ closedEdges: WebCore.BorderShape.BoolEdges,
        _ appliedClipAlready: Bool,
        _ writingMode: WebCore.WritingMode,
        _ deviceScaleFactor: Float
    ) {
        let haveAllSolidEdges = computeDecorationHasAllSolidEdges(edges)
        let outerEdgeIsRectangular =
            !borderShape.borderRoundedRect().hasNonZeroRadii()
            || (haveAllSolidEdges && WebCore.BorderShape.allCornersClippedOutSwift(borderShape, paintInfoRect))
        let innerEdgeIsRectangular = WebCore.BorderShape.innerShapeIsRectangularSwift(borderShape)
        let sides = WebCore.Paint.BorderPainter.SidesData(
            edges: edges,
            haveAllSolidEdges: haveAllSolidEdges,
            outerEdgeIsRectangular: outerEdgeIsRectangular,
            innerEdgeIsRectangular: innerEdgeIsRectangular,
            bleedAvoidance: bleedAvoidance,
            closedEdges: closedEdges,
            appliedClipAlready: appliedClipAlready,
            relevantSideForBorderShape: computeRelevantSideForBorderShape(edges, writingMode)
        )
        computePaintSides(context, paintInfoRect, borderShape, sides, deviceScaleFactor)
    }

    @cxx
    @implementation
    static func paintSidesImpl(
        _ context: WebCore.LentGraphicsContext,
        _ paintInfoRect: WebCore.LayoutRect,
        _ borderShape: WebCore.BorderShapeView,
        _ sides: WebCore.Paint.BorderPainter.SidesData,
        _ deviceScaleFactor: Float
    ) {
        computePaintSides(context, paintInfoRect, borderShape, sides, deviceScaleFactor)
    }

    @cxx
    @implementation
    static func drawLineForBoxSideImpl(
        _ context: WebCore.LentGraphicsContext,
        _ deviceScaleFactor: Float,
        _ rect: WebCore.FloatRect,
        _ side: WebCore.BoxSide,
        _ color: WebCore.Color,
        _ borderStyle: WebCore.BorderStyle,
        _ adjacentWidth1: Float,
        _ adjacentWidth2: Float,
        _ antialias: Bool
    ) {
        computeDrawLineForBoxSide(
            context,
            deviceScaleFactor,
            rect,
            side,
            color,
            borderStyle,
            adjacentWidth1,
            adjacentWidth2,
            antialias
        )
    }
}
