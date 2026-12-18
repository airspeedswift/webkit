// Copyright (C) 2000 Lars Knoll (knoll@kde.org)
//           (C) 2000 Antti Koivisto (koivisto@kde.org)
//           (C) 2000 Dirk Mueller (mueller@kde.org)
// Copyright (C) 2003-2017 Apple Inc. All rights reserved.
// Copyright (C) 2025-2026 Samuel Weinig <sam@webkit.org>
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

// MARK: - Private Geometry Types

private struct SliceExtents {
    var top: WebCore.LayoutUnit
    var right: WebCore.LayoutUnit
    var bottom: WebCore.LayoutUnit
    var left: WebCore.LayoutUnit
}

private struct PieceRects {
    var topLeft = WebCore.FloatRect()
    var left = WebCore.FloatRect()
    var bottomLeft = WebCore.FloatRect()
    var topRight = WebCore.FloatRect()
    var right = WebCore.FloatRect()
    var bottomRight = WebCore.FloatRect()
    var top = WebCore.FloatRect()
    var bottom = WebCore.FloatRect()
    var middle = WebCore.FloatRect()

    subscript(_ piece: WebCore.ImagePiece) -> WebCore.FloatRect {
        get {
            switch piece {
            case .TopLeft: return topLeft
            case .Left: return left
            case .BottomLeft: return bottomLeft
            case .TopRight: return topRight
            case .Right: return right
            case .BottomRight: return bottomRight
            case .Top: return top
            case .Bottom: return bottom
            case .Middle: return middle
            @unknown default:
                assertionFailure()
                return WebCore.FloatRect()
            }
        }
        set {
            switch piece {
            case .TopLeft: topLeft = newValue
            case .Left: left = newValue
            case .BottomLeft: bottomLeft = newValue
            case .TopRight: topRight = newValue
            case .Right: right = newValue
            case .BottomRight: bottomRight = newValue
            case .Top: top = newValue
            case .Bottom: bottom = newValue
            case .Middle: middle = newValue
            @unknown default:
                assertionFailure()
            }
        }
    }
}

private struct PieceScales {
    var topLeft = WebCore.FloatSize(1, 1)
    var left = WebCore.FloatSize(1, 1)
    var bottomLeft = WebCore.FloatSize(1, 1)
    var topRight = WebCore.FloatSize(1, 1)
    var right = WebCore.FloatSize(1, 1)
    var bottomRight = WebCore.FloatSize(1, 1)
    var top = WebCore.FloatSize(1, 1)
    var bottom = WebCore.FloatSize(1, 1)
    var middle = WebCore.FloatSize(1, 1)

    subscript(_ piece: WebCore.ImagePiece) -> WebCore.FloatSize {
        get {
            switch piece {
            case .TopLeft: return topLeft
            case .Left: return left
            case .BottomLeft: return bottomLeft
            case .TopRight: return topRight
            case .Right: return right
            case .BottomRight: return bottomRight
            case .Top: return top
            case .Bottom: return bottom
            case .Middle: return middle
            @unknown default:
                assertionFailure()
                return WebCore.FloatSize(1, 1)
            }
        }
        set {
            switch piece {
            case .TopLeft: topLeft = newValue
            case .Left: left = newValue
            case .BottomLeft: bottomLeft = newValue
            case .TopRight: topRight = newValue
            case .Right: right = newValue
            case .BottomRight: bottomRight = newValue
            case .Top: top = newValue
            case .Bottom: bottom = newValue
            case .Middle: middle = newValue
            @unknown default:
                assertionFailure()
            }
        }
    }
}

// MARK: - Private Slice & Tile Helpers

private func maxLayoutUnit(_ a: WebCore.LayoutUnit, _ b: WebCore.LayoutUnit) -> WebCore.LayoutUnit {
    a.rawValue() > b.rawValue() ? a : b
}

private func isCornerPiece(_ piece: WebCore.ImagePiece) -> Bool {
    piece == .TopLeft || piece == .TopRight || piece == .BottomLeft || piece == .BottomRight
}

private func isHorizontalPiece(_ piece: WebCore.ImagePiece) -> Bool {
    piece == .Top || piece == .Bottom || piece == .Middle
}

private func sliceExtents(from edges: WebCore.BorderShape.LayoutUnitEdges) -> SliceExtents {
    SliceExtents(
        top: edges.topVal,
        right: edges.rightVal,
        bottom: edges.bottomVal,
        left: edges.leftVal
    )
}

private func scaleSlicesIfNeeded(
    _ size: WebCore.LayoutSize,
    _ slices: inout SliceExtents,
    _ deviceScaleFactor: Float
) {
    let minSliceExtent = WebCore.LayoutUnit(Double(Float(1.0) / deviceScaleFactor))
    let width = maxLayoutUnit(minSliceExtent, slices.left + slices.right)
    let height = maxLayoutUnit(minSliceExtent, slices.top + slices.bottom)

    let sliceScaleFactor = min(size.width().toFloat() / width.toFloat(), size.height().toFloat() / height.toFloat())
    if sliceScaleFactor >= 1 {
        return
    }

    // All slices are reduced by multiplying them by sliceScaleFactor.
    slices.top = WebCore.LayoutUnit(Double(slices.top.toFloat() * sliceScaleFactor))
    slices.right = WebCore.LayoutUnit(Double(slices.right.toFloat() * sliceScaleFactor))
    slices.bottom = WebCore.LayoutUnit(Double(slices.bottom.toFloat() * sliceScaleFactor))
    slices.left = WebCore.LayoutUnit(Double(slices.left.toFloat() * sliceScaleFactor))
}

private func isEmptyPieceRect(
    _ piece: WebCore.ImagePiece,
    _ destinationRects: PieceRects,
    _ sourceRects: PieceRects
) -> Bool {
    destinationRects[piece].isEmpty() || sourceRects[piece].isEmpty()
}

private func computeNineRects(
    _ outer: WebCore.FloatRect,
    _ slices: SliceExtents,
    _ deviceScaleFactor: Float
) -> PieceRects {
    var inner = outer
    inner.move(slices.left.toFloat(), slices.top.toFloat())
    inner.contract((slices.left + slices.right).toFloat(), (slices.top + slices.bottom).toFloat())
    assert(outer.contains(inner))

    let outerX = WebCore.LayoutUnit(Double(outer.x()))
    let outerY = WebCore.LayoutUnit(Double(outer.y()))
    let innerX = WebCore.LayoutUnit(Double(inner.x()))
    let innerY = WebCore.LayoutUnit(Double(inner.y()))
    let innerMaxX = WebCore.LayoutUnit(Double(inner.maxX()))
    let innerMaxY = WebCore.LayoutUnit(Double(inner.maxY()))
    let innerHeight = WebCore.LayoutUnit(Double(inner.height()))
    let innerWidth = WebCore.LayoutUnit(Double(inner.width()))

    var rects = PieceRects()
    rects[.TopLeft] = WebCore.snapRectToDevicePixels(outerX, outerY, slices.left, slices.top, deviceScaleFactor)
    rects[.BottomLeft] = WebCore.snapRectToDevicePixels(outerX, innerMaxY, slices.left, slices.bottom, deviceScaleFactor)
    rects[.Left] = WebCore.snapRectToDevicePixels(outerX, innerY, slices.left, innerHeight, deviceScaleFactor)

    rects[.TopRight] = WebCore.snapRectToDevicePixels(innerMaxX, outerY, slices.right, slices.top, deviceScaleFactor)
    rects[.BottomRight] = WebCore.snapRectToDevicePixels(innerMaxX, innerMaxY, slices.right, slices.bottom, deviceScaleFactor)
    rects[.Right] = WebCore.snapRectToDevicePixels(innerMaxX, innerY, slices.right, innerHeight, deviceScaleFactor)

    rects[.Top] = WebCore.snapRectToDevicePixels(innerX, outerY, innerWidth, slices.top, deviceScaleFactor)
    rects[.Bottom] = WebCore.snapRectToDevicePixels(innerX, innerMaxY, innerWidth, slices.bottom, deviceScaleFactor)

    rects[.Middle] = WebCore.snapRectToDevicePixels(innerX, innerY, innerWidth, innerHeight, deviceScaleFactor)

    return rects
}

private func computeSideTileScale(
    _ piece: WebCore.ImagePiece,
    _ destinationRects: PieceRects,
    _ sourceRects: PieceRects
) -> WebCore.FloatSize {
    assert(!isCornerPiece(piece) && piece != .Middle)
    if isEmptyPieceRect(piece, destinationRects, sourceRects) {
        return WebCore.FloatSize(1, 1)
    }

    let scale: Float
    if isHorizontalPiece(piece) {
        scale = destinationRects[piece].height() / sourceRects[piece].height()
    } else {
        scale = destinationRects[piece].width() / sourceRects[piece].width()
    }

    return WebCore.FloatSize(scale, scale)
}

private func computeMiddleTileScale(
    _ scales: PieceScales,
    _ destinationRects: PieceRects,
    _ sourceRects: PieceRects,
    _ hRule: WebCore.NinePieceImageRule,
    _ vRule: WebCore.NinePieceImageRule
) -> WebCore.FloatSize {
    var scale = WebCore.FloatSize(1, 1)
    if isEmptyPieceRect(.Middle, destinationRects, sourceRects) {
        return scale
    }

    // Unlike the side pieces, the middle piece can have "stretch" specified in one axis but not the other.
    // In fact the side pieces don't even use the scale factor unless they have a rule other than "stretch".
    if hRule == .Stretch {
        scale.setWidth(destinationRects[.Middle].width() / sourceRects[.Middle].width())
    } else if !isEmptyPieceRect(.Top, destinationRects, sourceRects) {
        scale.setWidth(scales[.Top].width())
    } else if !isEmptyPieceRect(.Bottom, destinationRects, sourceRects) {
        scale.setWidth(scales[.Bottom].width())
    }

    if vRule == .Stretch {
        scale.setHeight(destinationRects[.Middle].height() / sourceRects[.Middle].height())
    } else if !isEmptyPieceRect(.Left, destinationRects, sourceRects) {
        scale.setHeight(scales[.Left].height())
    } else if !isEmptyPieceRect(.Right, destinationRects, sourceRects) {
        scale.setHeight(scales[.Right].height())
    }

    return scale
}

private func computeTileScales(
    _ destinationRects: PieceRects,
    _ sourceRects: PieceRects,
    _ hRule: WebCore.NinePieceImageRule,
    _ vRule: WebCore.NinePieceImageRule
) -> PieceScales {
    var scales = PieceScales()

    scales[.Top] = computeSideTileScale(.Top, destinationRects, sourceRects)
    scales[.Right] = computeSideTileScale(.Right, destinationRects, sourceRects)
    scales[.Bottom] = computeSideTileScale(.Bottom, destinationRects, sourceRects)
    scales[.Left] = computeSideTileScale(.Left, destinationRects, sourceRects)

    scales[.Middle] = computeMiddleTileScale(scales, destinationRects, sourceRects, hRule, vRule)

    return scales
}

// MARK: - Painter Entry Point

extension WebCore.Paint.NinePieceImagePainter {
    @cxx
    @implementation
    static func computeNinePieceGeometryImpl(
        _ spec: WebCore.Paint.NinePieceImagePainter.NinePieceImageSpec,
        _ destination: WebCore.LayoutRect,
        _ source: WebCore.LayoutSize,
        _ deviceScaleFactor: Float
    ) -> WebCore.NinePieceGeometry {
        let sourceSlices = sliceExtents(from: spec.sourceSlices)
        var destinationSlices = sliceExtents(from: spec.destinationSlices)

        scaleSlicesIfNeeded(destination.size(), &destinationSlices, deviceScaleFactor)

        let destinationOuter = WebCore.FloatRect(
            destination.x().toFloat(),
            destination.y().toFloat(),
            destination.width().toFloat(),
            destination.height().toFloat()
        )
        let sourceOuter = WebCore.FloatRect(0, 0, source.width().toFloat(), source.height().toFloat())

        let destinationRects = computeNineRects(destinationOuter, destinationSlices, deviceScaleFactor)
        let sourceRects = computeNineRects(sourceOuter, sourceSlices, deviceScaleFactor)

        let tileScales = computeTileScales(destinationRects, sourceRects, spec.horizontalRule, spec.verticalRule)

        var geometry = WebCore.NinePieceGeometry()
        for piece: WebCore.ImagePiece in [.TopLeft, .Left, .BottomLeft, .TopRight, .Right, .BottomRight, .Top, .Bottom, .Middle] {
            setPiece(&geometry, piece, destinationRects[piece], sourceRects[piece], tileScales[piece])
        }
        geometry.horizontalRule = spec.horizontalRule
        geometry.verticalRule = spec.verticalRule
        geometry.fill = spec.hasFill
        return geometry
    }
}
