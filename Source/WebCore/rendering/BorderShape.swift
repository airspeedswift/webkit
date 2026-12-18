// Copyright (C) 2024-2026 Apple Inc. All rights reserved.
// Copyright (C) 2026 Samuel Weinig <sam@webkit.org>
//
// Redistribution and use in source and binary forms, with or without
// modification, are permitted provided that the following conditions
// are met:
//
// 1. Redistributions of source code must retain the above
//    copyright notice, this list of conditions and the following
//    disclaimer.
// 2. Redistributions in binary form must reproduce the above
//    copyright notice, this list of conditions and the following
//    disclaimer in the documentation and/or other materials
//    provided with the distribution.
//
// THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDER "AS IS" AND ANY
// EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE
// IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR
// PURPOSE ARE DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT HOLDER BE
// LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY,
// OR CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT LIMITED TO,
// PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF USE, DATA, OR
// PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON ANY
// THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR
// TORT (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF
// THE USE OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF
// SUCH DAMAGE.

// Copyright (C) 2014 Apple Inc. All rights reserved.
// Copyright (C) 2026 Samuel Weinig <sam@webkit.org>
//
// Redistribution and use in source and binary forms, with or without
// modification, are permitted provided that the following conditions
// are met:
//
// 1.  Redistributions of source code must retain the above copyright
//     notice, this list of conditions and the following disclaimer.
// 2.  Redistributions in binary form must reproduce the above copyright
//     notice, this list of conditions and the following disclaimer in the
//     documentation and/or other materials provided with the distribution.
//
// THIS SOFTWARE IS PROVIDED BY APPLE AND ITS CONTRIBUTORS "AS IS" AND ANY
// EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE IMPLIED
// WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR PURPOSE ARE
// DISCLAIMED. IN NO EVENT SHALL APPLE OR ITS CONTRIBUTORS BE LIABLE FOR ANY
// DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES
// (INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES;
// LOSS OF USE, DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND
// ON ANY THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT
// (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE OF
// THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.

internal import WebCore_Private

// MARK: - Geometry Helpers

extension WebCore.BorderShape {
    @inline(always)
    fileprivate static func floatRoundedRectValue(_ r: WebCore.FloatRoundedRect) -> WebCore.FloatRect { rectValue(r) }
    @inline(always)
    fileprivate static func floatRoundedRectRadii(_ r: WebCore.FloatRoundedRect) -> WebCore.CornerRadii { radiiValue(r) }
    @inline(always)
    fileprivate static func layoutRoundedRectValue(_ r: WebCore.LayoutRoundedRect) -> WebCore.LayoutRect { rectValue(r) }
    @inline(always)
    fileprivate static func layoutRoundedRectRadii(_ r: WebCore.LayoutRoundedRect) -> WebCore.LayoutRoundedRectRadii { radiiValue(r) }
    @inline(always)
    fileprivate static func layoutRadiiTopLeft(_ r: WebCore.LayoutRoundedRectRadii) -> WebCore.LayoutSize { topLeftValue(r) }
    @inline(always)
    fileprivate static func layoutRadiiTopRight(_ r: WebCore.LayoutRoundedRectRadii) -> WebCore.LayoutSize { topRightValue(r) }
    @inline(always)
    fileprivate static func layoutRadiiBottomLeft(_ r: WebCore.LayoutRoundedRectRadii) -> WebCore.LayoutSize { bottomLeftValue(r) }
    @inline(always)
    fileprivate static func layoutRadiiBottomRight(_ r: WebCore.LayoutRoundedRectRadii) -> WebCore.LayoutSize { bottomRightValue(r) }
    @inline(always)
    fileprivate static func cornerRadiiTopLeft(_ r: WebCore.CornerRadii) -> WebCore.FloatSize { topLeftValue(r) }
    @inline(always)
    fileprivate static func cornerRadiiTopRight(_ r: WebCore.CornerRadii) -> WebCore.FloatSize { topRightValue(r) }
    @inline(always)
    fileprivate static func cornerRadiiBottomLeft(_ r: WebCore.CornerRadii) -> WebCore.FloatSize { bottomLeftValue(r) }
    @inline(always)
    fileprivate static func cornerRadiiBottomRight(_ r: WebCore.CornerRadii) -> WebCore.FloatSize { bottomRightValue(r) }
    @inline(always)
    fileprivate static func borderContourPath(
        _ corners: WebCore.BorderShape.CornerInputCorners,
        _ targetRect: WebCore.BorderShape.OptionalFloatRect,
        _ start: WebCore.ContourStart
    ) -> WebCore.BorderShape.BorderContourPathResult {
        makeBorderContourPath(corners, targetRect, start)
    }
    @inline(always)
    fileprivate static func optionalFloatRect(_ rect: WebCore.FloatRect) -> WebCore.BorderShape.OptionalFloatRect {
        WebCore.BorderShape.OptionalFloatRect(rect)
    }
    @inline(always)
    fileprivate static func emptyOptionalFloatRect() -> WebCore.BorderShape.OptionalFloatRect {
        WebCore.BorderShape.OptionalFloatRect()
    }
}

extension WebCore.FloatRoundedRect {
    @inline(always)
    fileprivate var rectVal: WebCore.FloatRect { WebCore.BorderShape.floatRoundedRectValue(self) }
    @inline(always)
    fileprivate var radiiVal: WebCore.CornerRadii { WebCore.BorderShape.floatRoundedRectRadii(self) }
}

extension WebCore.LayoutRoundedRect {
    @inline(always)
    internal var rectVal: WebCore.LayoutRect { WebCore.BorderShape.layoutRoundedRectValue(self) }
    @inline(always)
    internal var radiiVal: WebCore.LayoutRoundedRectRadii { WebCore.BorderShape.layoutRoundedRectRadii(self) }
}

extension WebCore.LayoutRoundedRectRadii {
    @inline(always)
    internal var topLeftVal: WebCore.LayoutSize { WebCore.BorderShape.layoutRadiiTopLeft(self) }
    @inline(always)
    internal var topRightVal: WebCore.LayoutSize { WebCore.BorderShape.layoutRadiiTopRight(self) }
    @inline(always)
    internal var bottomLeftVal: WebCore.LayoutSize { WebCore.BorderShape.layoutRadiiBottomLeft(self) }
    @inline(always)
    internal var bottomRightVal: WebCore.LayoutSize { WebCore.BorderShape.layoutRadiiBottomRight(self) }
}

extension WebCore.CornerRadii {
    @inline(always)
    fileprivate var topLeftVal: WebCore.FloatSize { WebCore.BorderShape.cornerRadiiTopLeft(self) }
    @inline(always)
    fileprivate var topRightVal: WebCore.FloatSize { WebCore.BorderShape.cornerRadiiTopRight(self) }
    @inline(always)
    fileprivate var bottomLeftVal: WebCore.FloatSize { WebCore.BorderShape.cornerRadiiBottomLeft(self) }
    @inline(always)
    fileprivate var bottomRightVal: WebCore.FloatSize { WebCore.BorderShape.cornerRadiiBottomRight(self) }
}

extension WebCore.BorderShape.LayoutUnitEdges {
    @inline(always)
    internal var topVal: WebCore.LayoutUnit { valueAt(.Top) }
    @inline(always)
    internal var rightVal: WebCore.LayoutUnit { valueAt(.Right) }
    @inline(always)
    internal var bottomVal: WebCore.LayoutUnit { valueAt(.Bottom) }
    @inline(always)
    internal var leftVal: WebCore.LayoutUnit { valueAt(.Left) }
}

extension WebCore.BorderShape.BoolEdges {
    @inline(always)
    internal var topVal: Bool { valueAt(.Top) }
    @inline(always)
    internal var rightVal: Bool { valueAt(.Right) }
    @inline(always)
    internal var bottomVal: Bool { valueAt(.Bottom) }
    @inline(always)
    internal var leftVal: Bool { valueAt(.Left) }
}

extension WebCore.BorderShape.FloatCorners {
    @inline(always)
    fileprivate var topLeftVal: Float { valueAt(.TopLeft) }
    @inline(always)
    fileprivate var topRightVal: Float { valueAt(.TopRight) }
    @inline(always)
    fileprivate var bottomLeftVal: Float { valueAt(.BottomLeft) }
    @inline(always)
    fileprivate var bottomRightVal: Float { valueAt(.BottomRight) }
}

extension WebCore.BorderShape.CornerInputCorners {
    @inline(always)
    fileprivate var topLeftVal: WebCore.CornerInput { valueAt(.TopLeft) }
    @inline(always)
    fileprivate var topRightVal: WebCore.CornerInput { valueAt(.TopRight) }
    @inline(always)
    fileprivate var bottomLeftVal: WebCore.CornerInput { valueAt(.BottomLeft) }
    @inline(always)
    fileprivate var bottomRightVal: WebCore.CornerInput { valueAt(.BottomRight) }
}

extension WebCore.BorderEdge.FloatEdges {
    @inline(always)
    fileprivate var topVal: Float { valueAt(.Top) }
    @inline(always)
    fileprivate var rightVal: Float { valueAt(.Right) }
    @inline(always)
    fileprivate var bottomVal: Float { valueAt(.Bottom) }
    @inline(always)
    fileprivate var leftVal: Float { valueAt(.Left) }
}

extension WebCore.BorderEdge.ColorEdges {
    @inline(always)
    fileprivate var topVal: WebCore.Color { valueAt(.Top) }
    @inline(always)
    fileprivate var rightVal: WebCore.Color { valueAt(.Right) }
    @inline(always)
    fileprivate var bottomVal: WebCore.Color { valueAt(.Bottom) }
    @inline(always)
    fileprivate var leftVal: WebCore.Color { valueAt(.Left) }
}

extension WebCore.BorderEdge.BorderStyleEdges {
    @inline(always)
    fileprivate var topVal: WebCore.BorderStyle { valueAt(.Top) }
    @inline(always)
    fileprivate var rightVal: WebCore.BorderStyle { valueAt(.Right) }
    @inline(always)
    fileprivate var bottomVal: WebCore.BorderStyle { valueAt(.Bottom) }
    @inline(always)
    fileprivate var leftVal: WebCore.BorderStyle { valueAt(.Left) }
}

// MARK: - Private Corner & Radii Helpers

private func maxLayoutUnit(_ a: WebCore.LayoutUnit, _ b: WebCore.LayoutUnit) -> WebCore.LayoutUnit {
    a.rawValue() > b.rawValue() ? a : b
}

private func zeroRadiiForOpenEdges(
    _ radii: inout WebCore.LayoutRoundedRectRadii,
    _ closedEdges: WebCore.BorderShape.BoolEdges
) {
    let zero = WebCore.LayoutSize()
    if !closedEdges.topVal {
        radii.setTopLeft(zero)
        radii.setTopRight(zero)
    }
    if !closedEdges.rightVal {
        radii.setTopRight(zero)
        radii.setBottomRight(zero)
    }
    if !closedEdges.bottomVal {
        radii.setBottomRight(zero)
        radii.setBottomLeft(zero)
    }
    if !closedEdges.leftVal {
        radii.setBottomLeft(zero)
        radii.setTopLeft(zero)
    }
}

private func applyClosedEdges(
    _ widths: WebCore.BorderShape.LayoutUnitEdges,
    _ closedEdges: WebCore.BorderShape.BoolEdges
) -> WebCore.BorderShape.LayoutUnitEdges {
    let zero = WebCore.LayoutUnit()
    return WebCore.BorderShape.LayoutUnitEdges(
        closedEdges.topVal ? widths.topVal : zero,
        closedEdges.rightVal ? widths.rightVal : zero,
        closedEdges.bottomVal ? widths.bottomVal : zero,
        closedEdges.leftVal ? widths.leftVal : zero
    )
}

private func addRoundedRectToPath(_ roundedRect: WebCore.FloatRoundedRect, _ path: inout WebCore.Path) {
    if roundedRect.hasNonZeroRadii() {
        path.addRoundedRect(roundedRect, .PreferNative)
    } else {
        path.addRect(roundedRect.rectVal)
    }
}

private func buildCornerInputs(
    _ outerSnapped: WebCore.FloatRoundedRect,
    _ cornerCurvatures: WebCore.BorderShape.FloatCorners,
    _ leftWidth: Double,
    _ topWidth: Double,
    _ rightWidth: Double,
    _ bottomWidth: Double
) -> WebCore.BorderShape.CornerInputCorners {
    let tr = outerSnapped.topRightCorner()
    let br = outerSnapped.bottomRightCorner()
    let bl = outerSnapped.bottomLeftCorner()
    let tl = outerSnapped.topLeftCorner()

    var cornerRects = WebCore.BorderShape.CornerInputCorners()
    cornerRects.setTopRight(
        WebCore.CornerInput(
            x: Double(tr.x()),
            y: Double(tr.y()),
            width: Double(tr.width()),
            height: Double(tr.height()),
            curvature: Double(cornerCurvatures.topRightVal),
            startInset: topWidth,
            endInset: rightWidth,
            orientation: .TopRight
        )
    )
    cornerRects.setBottomRight(
        WebCore.CornerInput(
            x: Double(br.x()),
            y: Double(br.y()),
            width: Double(br.width()),
            height: Double(br.height()),
            curvature: Double(cornerCurvatures.bottomRightVal),
            startInset: rightWidth,
            endInset: bottomWidth,
            orientation: .BottomRight
        )
    )
    cornerRects.setBottomLeft(
        WebCore.CornerInput(
            x: Double(bl.x()),
            y: Double(bl.y()),
            width: Double(bl.width()),
            height: Double(bl.height()),
            curvature: Double(cornerCurvatures.bottomLeftVal),
            startInset: bottomWidth,
            endInset: leftWidth,
            orientation: .BottomLeft
        )
    )
    cornerRects.setTopLeft(
        WebCore.CornerInput(
            x: Double(tl.x()),
            y: Double(tl.y()),
            width: Double(tl.width()),
            height: Double(tl.height()),
            curvature: Double(cornerCurvatures.topLeftVal),
            startInset: leftWidth,
            endInset: topWidth,
            orientation: .TopLeft
        )
    )
    return cornerRects
}

// Bevel, notch and square corners have no radius to expand or inset the way round and superellipse corners do.
private func cornerIsRebuiltFromReference(_ curvature: Float) -> Bool {
    curvature == 0.0 || curvature.isInfinite
}

// Bevel, notch, and square have no radius to expand or inset (the way round/superellipse corners are offset), so they're rebuilt by offsetting the border-box corner to the moved rect.
// Returns true if any corner was rebuilt.
private func rebuildOffsetCornersFromReference(
    _ contourCorners: inout WebCore.BorderShape.CornerInputCorners,
    _ borderBoxReference: WebCore.FloatRoundedRect?,
    _ cornerCurvatures: WebCore.BorderShape.FloatCorners,
    _ contourRect: WebCore.FloatRect
) -> Bool {
    guard let snappedReference = borderBoxReference else {
        return false
    }

    let hasCornerNeedingRebuild =
        cornerIsRebuiltFromReference(cornerCurvatures.topLeftVal)
        || cornerIsRebuiltFromReference(cornerCurvatures.topRightVal)
        || cornerIsRebuiltFromReference(cornerCurvatures.bottomLeftVal)
        || cornerIsRebuiltFromReference(cornerCurvatures.bottomRightVal)
    if !hasCornerNeedingRebuild {
        return false
    }

    let snappedReferenceRect = snappedReference.rectVal
    let leftOffset = Double(snappedReferenceRect.x() - contourRect.x())
    let topOffset = Double(snappedReferenceRect.y() - contourRect.y())
    let rightOffset = Double(contourRect.maxX() - snappedReferenceRect.maxX())
    let bottomOffset = Double(contourRect.maxY() - snappedReferenceRect.maxY())

    let rebuiltCorners = buildCornerInputs(
        snappedReference,
        cornerCurvatures,
        -leftOffset,
        -topOffset,
        -rightOffset,
        -bottomOffset
    )

    if cornerIsRebuiltFromReference(cornerCurvatures.topLeftVal) {
        contourCorners.setTopLeft(rebuiltCorners.topLeftVal)
    }
    if cornerIsRebuiltFromReference(cornerCurvatures.topRightVal) {
        contourCorners.setTopRight(rebuiltCorners.topRightVal)
    }
    if cornerIsRebuiltFromReference(cornerCurvatures.bottomLeftVal) {
        contourCorners.setBottomLeft(rebuiltCorners.bottomLeftVal)
    }
    if cornerIsRebuiltFromReference(cornerCurvatures.bottomRightVal) {
        contourCorners.setBottomRight(rebuiltCorners.bottomRightVal)
    }

    return true
}

private func isShaped(
    _ curvature: Float,
    _ radius: WebCore.LayoutSize,
    _ shapingRadius: WebCore.LayoutSize
) -> Bool {
    if curvature == 1.0 {
        return false
    }
    return !(cornerIsRebuiltFromReference(curvature) ? shapingRadius : radius).isEmpty()
}

private func cornersHaveConvexSuperellipse(_ cornerCurvatures: WebCore.BorderShape.FloatCorners) -> Bool {
    func isConvexSuperellipse(_ curvature: Float) -> Bool {
        curvature.isFinite && curvature > 1.0
    }
    return isConvexSuperellipse(cornerCurvatures.topLeftVal)
        || isConvexSuperellipse(cornerCurvatures.topRightVal)
        || isConvexSuperellipse(cornerCurvatures.bottomLeftVal)
        || isConvexSuperellipse(cornerCurvatures.bottomRightVal)
}

// "Aligned-to-curve offset" generates the moved contour by offsetting the border-box corner curve at
// constant distance (see makeAlignedToCurveOffsetContour), not by scaling radii. Only needed for corners
// whose shape can't be reproduced by scaling: finite superellipses with curvature < 1 and != 0.
private func cornersUseAlignedToCurveOffset(_ cornerCurvatures: WebCore.BorderShape.FloatCorners) -> Bool {
    func usesAlignedOffset(_ curvature: Float) -> Bool {
        curvature.isFinite && curvature < 1.0 && curvature != 0.0
    }
    return usesAlignedOffset(cornerCurvatures.topLeftVal)
        || usesAlignedOffset(cornerCurvatures.topRightVal)
        || usesAlignedOffset(cornerCurvatures.bottomLeftVal)
        || usesAlignedOffset(cornerCurvatures.bottomRightVal)
}

// Offset the border-box reference curve to targetRect at constant thickness: outset corners miter out to the edges along their tangent, inset corners trim to the rect.
private func makeAlignedToCurveOffsetContour(
    _ referenceSnapped: WebCore.FloatRoundedRect,
    _ cornerCurvatures: WebCore.BorderShape.FloatCorners,
    _ targetRect: WebCore.FloatRect
) -> WebCore.BorderShape.BorderContourPathResult {
    let referenceRect = referenceSnapped.rectVal
    let leftOffset = Double(referenceRect.x() - targetRect.x())
    let topOffset = Double(referenceRect.y() - targetRect.y())
    let rightOffset = Double(targetRect.maxX() - referenceRect.maxX())
    let bottomOffset = Double(targetRect.maxY() - referenceRect.maxY())

    let referenceCorners = buildCornerInputs(
        referenceSnapped,
        cornerCurvatures,
        -leftOffset,
        -topOffset,
        -rightOffset,
        -bottomOffset
    )

    return WebCore.BorderShape.borderContourPath(
        referenceCorners,
        WebCore.BorderShape.optionalFloatRect(targetRect),
        .FirstCorner
    )
}

private func makeOuterCornerShapeContour(
    _ outerSnapped: WebCore.FloatRoundedRect,
    _ cornerCurvatures: WebCore.BorderShape.FloatCorners,
    _ offsetReferenceRect: WebCore.FloatRoundedRect?
) -> WebCore.BorderShape.BorderContourPathResult {
    let outerRect = outerSnapped.rectVal
    var cornerRects = buildCornerInputs(outerSnapped, cornerCurvatures, 0, 0, 0, 0)
    let didRebuildCorners = rebuildOffsetCornersFromReference(&cornerRects, offsetReferenceRect, cornerCurvatures, outerRect)
    let targetRect =
        didRebuildCorners
        ? WebCore.BorderShape.optionalFloatRect(outerRect)
        : WebCore.BorderShape.emptyOptionalFloatRect()
    return WebCore.BorderShape.borderContourPath(cornerRects, targetRect, .FirstCorner)
}

private func makeInnerCornerShapeContour(
    _ outerSnapped: WebCore.FloatRoundedRect,
    _ innerSnapped: WebCore.FloatRoundedRect,
    _ cornerCurvatures: WebCore.BorderShape.FloatCorners,
    _ offsetReferenceRect: WebCore.FloatRoundedRect?
) -> WebCore.BorderShape.BorderContourPathResult {
    let outerRect = outerSnapped.rectVal
    let innerRect = innerSnapped.rectVal

    let leftWidth = Double(innerRect.x() - outerRect.x())
    let topWidth = Double(innerRect.y() - outerRect.y())
    let rightWidth = Double(outerRect.maxX() - innerRect.maxX())
    let bottomWidth = Double(outerRect.maxY() - innerRect.maxY())

    var cornerRects = buildCornerInputs(outerSnapped, cornerCurvatures, leftWidth, topWidth, rightWidth, bottomWidth)
    _ = rebuildOffsetCornersFromReference(&cornerRects, offsetReferenceRect, cornerCurvatures, innerRect)
    return WebCore.BorderShape.borderContourPath(
        cornerRects,
        WebCore.BorderShape.optionalFloatRect(innerRect),
        .FirstCorner
    )
}

private func pathForOuterRoundedRect(_ outerSnapped: WebCore.FloatRoundedRect) -> WebCore.Path {
    var path = WebCore.Path()
    addRoundedRectToPath(outerSnapped, &path)
    return path
}

private func pathForInnerRoundedRect(_ innerSnapped: WebCore.FloatRoundedRect) -> WebCore.Path {
    assert(innerSnapped.isRenderable())
    var path = WebCore.Path()
    addRoundedRectToPath(innerSnapped, &path)
    return path
}

private func snappedOffsetReferenceRect(
    _ shape: WebCore.BorderShapeView,
    _ deviceScaleFactor: Float
) -> WebCore.FloatRoundedRect? {
    guard let reference = shape.offsetReferenceRoundedRect().value else {
        return nil
    }
    return reference.pixelSnappedRoundedRectForPainting(deviceScaleFactor)
}

private func offsetReferenceRect(_ shape: WebCore.BorderShapeView) -> WebCore.FloatRoundedRect? {
    guard let reference = shape.offsetReferenceRoundedRect().value else {
        return nil
    }
    return WebCore.FloatRoundedRect(reference)
}

private func pathForOuterCornerShape(
    _ cornerCurvatures: WebCore.BorderShape.FloatCorners,
    _ outerSnapped: WebCore.FloatRoundedRect,
    _ snappedOffsetReference: WebCore.FloatRoundedRect?
) -> WebCore.Path {
    if let snappedOffsetReference,
        cornersUseAlignedToCurveOffset(cornerCurvatures) || cornersHaveConvexSuperellipse(cornerCurvatures)
    {
        let aligned = makeAlignedToCurveOffsetContour(snappedOffsetReference, cornerCurvatures, outerSnapped.rectVal)
        if aligned.result == WebCore.ContourResult.Empty || !aligned.path.isEmpty() {
            return aligned.path
        }
    }

    let contour = makeOuterCornerShapeContour(outerSnapped, cornerCurvatures, snappedOffsetReference)
    if contour.result == WebCore.ContourResult.Empty || !contour.path.isEmpty() {
        return contour.path
    }

    return pathForOuterRoundedRect(outerSnapped)
}

private func pathForInnerCornerShape(
    _ cornerCurvatures: WebCore.BorderShape.FloatCorners,
    _ outerSnapped: WebCore.FloatRoundedRect,
    _ innerSnapped: WebCore.FloatRoundedRect,
    _ snappedOffsetReference: WebCore.FloatRoundedRect?
) -> WebCore.Path {
    if let snappedOffsetReference,
        cornersUseAlignedToCurveOffset(cornerCurvatures) || cornersHaveConvexSuperellipse(cornerCurvatures)
    {
        let aligned = makeAlignedToCurveOffsetContour(snappedOffsetReference, cornerCurvatures, innerSnapped.rectVal)
        if aligned.result == WebCore.ContourResult.Empty || !aligned.path.isEmpty() {
            return aligned.path
        }
    }

    let contour = makeInnerCornerShapeContour(outerSnapped, innerSnapped, cornerCurvatures, snappedOffsetReference)
    if contour.result == WebCore.ContourResult.Empty {
        return contour.path
    }
    if contour.path.isEmpty() {
        return pathForInnerRoundedRect(innerSnapped)
    }

    return contour.path
}

private func snappedInnerEdgeRectForPainting(
    _ shape: WebCore.BorderShapeView,
    _ deviceScaleFactor: Float
) -> WebCore.FloatRoundedRect {
    // Derive the inner rect from the already-snapped outer rect, insetting each side by the width
    // rounded to whole device pixels, so the gap (border/spread thickness) is equal on every side
    // regardless of sub-pixel position.
    let outerSnapped = shape.borderRoundedRect().pixelSnappedRoundedRectForPainting(deviceScaleFactor)
    let outerRect = outerSnapped.rectVal
    let borderWidths = shape.borderWidths()

    let topWidth = WebCore.roundToDevicePixel(borderWidths.topVal, deviceScaleFactor, false)
    let rightWidth = WebCore.roundToDevicePixel(borderWidths.rightVal, deviceScaleFactor, false)
    let bottomWidth = WebCore.roundToDevicePixel(borderWidths.bottomVal, deviceScaleFactor, false)
    let leftWidth = WebCore.roundToDevicePixel(borderWidths.leftVal, deviceScaleFactor, false)

    let innerWidth = outerRect.width() - leftWidth - rightWidth
    let innerHeight = outerRect.height() - topWidth - bottomWidth
    let innerRect = WebCore.FloatRect(
        outerRect.x() + leftWidth,
        outerRect.y() + topWidth,
        innerWidth > 0.0 ? innerWidth : 0.0,
        innerHeight > 0.0 ? innerHeight : 0.0
    )

    var innerSnapped = shape.innerEdgeRoundedRect().pixelSnappedRoundedRectForPainting(deviceScaleFactor)
    innerSnapped.setRect(innerRect)
    if !innerSnapped.isRenderable() {
        innerSnapped.adjustRadii()
    }
    return innerSnapped
}

private func computeSnappedOuterRect(
    _ shape: WebCore.BorderShapeView,
    _ deviceScaleFactor: Float
) -> WebCore.FloatRect {
    WebCore.snapRectToDevicePixels(shape.borderRoundedRect().rectVal, deviceScaleFactor)
}

private func computeSnappedInnerRect(
    _ shape: WebCore.BorderShapeView,
    _ deviceScaleFactor: Float
) -> WebCore.FloatRect {
    WebCore.snapRectToDevicePixels(shape.innerEdgeRoundedRect().rectVal, deviceScaleFactor)
}

private func computeHasNonRoundCornerShape(_ shape: WebCore.BorderShapeView) -> Bool {
    let radii = shape.borderRoundedRect().radiiVal
    let shapingRadii = shape.offsetReferenceRoundedRect().value?.radiiVal ?? radii
    let curvatures = shape.cornerCurvatures()

    return isShaped(curvatures.topLeftVal, radii.topLeftVal, shapingRadii.topLeftVal)
        || isShaped(curvatures.topRightVal, radii.topRightVal, shapingRadii.topRightVal)
        || isShaped(curvatures.bottomLeftVal, radii.bottomLeftVal, shapingRadii.bottomLeftVal)
        || isShaped(curvatures.bottomRightVal, radii.bottomRightVal, shapingRadii.bottomRightVal)
}

private func computePathForOuterShape(
    _ shape: WebCore.BorderShapeView,
    _ deviceScaleFactor: Float
) -> WebCore.Path {
    if shape.requiresPathBasedRendering() {
        return shape.pathForOuterBorderShape(deviceScaleFactor)
    }

    let outerSnapped = shape.borderRoundedRect().pixelSnappedRoundedRectForPainting(deviceScaleFactor)
    if computeHasNonRoundCornerShape(shape) {
        return pathForOuterCornerShape(
            shape.cornerCurvatures(),
            outerSnapped,
            snappedOffsetReferenceRect(shape, deviceScaleFactor)
        )
    }
    return pathForOuterRoundedRect(outerSnapped)
}

private func computePathForInnerShape(
    _ shape: WebCore.BorderShapeView,
    _ deviceScaleFactor: Float
) -> WebCore.Path {
    if shape.requiresPathBasedRendering() {
        // With a single shape, the inner edge of the stroke is approximated by evaluating the shape against the padding box.
        // FIXME: Inset the path by half the stroke width instead.
        return shape.pathForInnerBorderShape(deviceScaleFactor)
    }

    let outerSnapped = shape.borderRoundedRect().pixelSnappedRoundedRectForPainting(deviceScaleFactor)
    let innerSnapped = shape.innerEdgeRoundedRect().pixelSnappedRoundedRectForPainting(deviceScaleFactor)
    if computeHasNonRoundCornerShape(shape) {
        return pathForInnerCornerShape(
            shape.cornerCurvatures(),
            outerSnapped,
            innerSnapped,
            snappedOffsetReferenceRect(shape, deviceScaleFactor)
        )
    }

    return pathForInnerRoundedRect(innerSnapped)
}

// MARK: - BorderShape Implementation

extension WebCore.BorderShape {
    @cxx
    @implementation
    static func constrainedRadiiScaleImpl(
        _ borderRect: WebCore.LayoutRect,
        _ radii: WebCore.LayoutRoundedRectRadii,
        _ cornerCurvatures: WebCore.BorderShape.FloatCorners
    ) -> Float {
        let floatRounded = WebCore.FloatRoundedRect(WebCore.LayoutRoundedRect(borderRect, radii))
        let adjacent = WebCore.calcBorderRadiiConstraintScaleFor(floatRounded.rectVal, floatRounded.radiiVal)

        let cornerRects = buildCornerInputs(floatRounded, cornerCurvatures, 0, 0, 0, 0)
        let opposite = Float(WebCore.oppositeCornerScaleFactor(cornerRects))

        return min(adjacent, opposite)
    }

    @cxx
    @implementation
    static func makeShapeForBorderRect(
        _ borderRect: WebCore.LayoutRect,
        _ overrideBorderWidths: WebCore.BorderShape.LayoutUnitEdges,
        _ closedEdges: WebCore.BorderShape.BoolEdges,
        _ hasBorderRadiusWithoutBorderShape: Bool,
        _ styleRadii: WebCore.LayoutRoundedRectRadii,
        _ cornerCurvatures: WebCore.BorderShape.FloatCorners
    ) -> WebCore.BorderShape {
        let usedBorderWidths = applyClosedEdges(overrideBorderWidths, closedEdges)

        // https://drafts.csswg.org/css-borders-4/#border-shape-radius-interaction
        // border-radius is ignored (and corner-shape with it) when border-shape is not none.
        if hasBorderRadiusWithoutBorderShape {
            var radii = styleRadii
            radii.scale(constrainedRadiiScaleImpl(borderRect, radii, cornerCurvatures))
            zeroRadiiForOpenEdges(&radii, closedEdges)

            if !radii.areRenderableInRect(borderRect) {
                radii.makeRenderableInRect(borderRect)
            }

            return WebCore.BorderShape(borderRect, usedBorderWidths, radii, cornerCurvatures)
        }

        return WebCore.BorderShape(borderRect, usedBorderWidths)
    }

    @cxx
    @implementation
    static func makeShapeForOffsetRect(
        _ borderRect: WebCore.LayoutRect,
        _ offsetRect: WebCore.LayoutRect,
        _ edgeWidths: WebCore.BorderShape.LayoutUnitEdges,
        _ closedEdges: WebCore.BorderShape.BoolEdges,
        _ hasBorderRadiusWithoutBorderShape: Bool,
        _ styleRadii: WebCore.LayoutRoundedRectRadii,
        _ cornerCurvatures: WebCore.BorderShape.FloatCorners
    ) -> WebCore.BorderShape {
        let usedEdgeWidths = applyClosedEdges(edgeWidths, closedEdges)

        // https://drafts.csswg.org/css-borders-4/#border-shape-radius-interaction
        // border-radius is ignored when border-shape is not none.
        if hasBorderRadiusWithoutBorderShape {
            var radii = styleRadii
            // Copy the unmodified border-box radii for the offset reference, before we expand them for the offset rect.
            var referenceRadii = radii

            let leftDelta = borderRect.x() - offsetRect.x()
            let topDelta = borderRect.y() - offsetRect.y()
            let rightDelta = offsetRect.maxX() - borderRect.maxX()
            let bottomDelta = offsetRect.maxY() - borderRect.maxY()

            radii.expand(topDelta, bottomDelta, leftDelta, rightDelta)
            zeroRadiiForOpenEdges(&radii, closedEdges)

            if !radii.areRenderableInRect(offsetRect) {
                radii.makeRenderableInRect(offsetRect)
            }

            var shape = WebCore.BorderShape(offsetRect, usedEdgeWidths, radii, cornerCurvatures)

            // Always record the border-box shape for offset shapes: corners with no radius to expand or inset (bevel,
            // notch, square) are rebuilt by offsetting this reference curve to the moved rect
            let floatReference = WebCore.FloatRoundedRect(WebCore.LayoutRoundedRect(borderRect, referenceRadii))
            referenceRadii.scale(WebCore.calcBorderRadiiConstraintScaleFor(floatReference.rectVal, floatReference.radiiVal))
            zeroRadiiForOpenEdges(&referenceRadii, closedEdges)
            if !referenceRadii.areRenderableInRect(borderRect) {
                referenceRadii.makeRenderableInRect(borderRect)
            }
            shape.setOffsetReferenceRect(WebCore.LayoutRoundedRect(borderRect, referenceRadii))

            return shape
        }

        return WebCore.BorderShape(offsetRect, usedEdgeWidths)
    }

    @cxx
    @implementation
    static func computeInnerEdgeRoundedRectImpl(
        _ borderRoundedRect: WebCore.LayoutRoundedRect,
        _ borderWidths: WebCore.BorderShape.LayoutUnitEdges
    ) -> WebCore.LayoutRoundedRect {
        let borderRect = borderRoundedRect.rectVal
        let zero = WebCore.LayoutUnit()
        let width = maxLayoutUnit(zero, borderRect.width() - borderWidths.leftVal - borderWidths.rightVal)
        let height = maxLayoutUnit(zero, borderRect.height() - borderWidths.topVal - borderWidths.bottomVal)
        let innerRect = WebCore.LayoutRect(
            borderRect.x() + borderWidths.leftVal,
            borderRect.y() + borderWidths.topVal,
            width,
            height
        )

        var innerEdgeRect = WebCore.LayoutRoundedRect(innerRect, WebCore.LayoutRoundedRectRadii())
        if borderRoundedRect.hasNonZeroRadii() {
            var innerRadii = borderRoundedRect.radiiVal
            innerRadii.shrink(borderWidths.topVal, borderWidths.bottomVal, borderWidths.leftVal, borderWidths.rightVal)
            innerEdgeRect.setRadii(innerRadii)

            if !innerEdgeRect.isRenderable() {
                innerEdgeRect.adjustRadii()
            }
        }

        return innerEdgeRect
    }

    @cxx
    @implementation
    static func deprecatedPixelSnappedRoundedRectImpl(
        _ shape: WebCore.BorderShapeView,
        _ deviceScaleFactor: Float
    ) -> WebCore.FloatRoundedRect {
        shape.borderRoundedRect().pixelSnappedRoundedRectForPainting(deviceScaleFactor)
    }

    @cxx
    @implementation
    static func deprecatedPixelSnappedInnerRoundedRectImpl(
        _ shape: WebCore.BorderShapeView,
        _ deviceScaleFactor: Float
    ) -> WebCore.FloatRoundedRect {
        shape.innerEdgeRoundedRect().pixelSnappedRoundedRectForPainting(deviceScaleFactor)
    }

    @cxx
    @implementation
    static func snappedOuterRectImpl(
        _ shape: WebCore.BorderShapeView,
        _ deviceScaleFactor: Float
    ) -> WebCore.FloatRect {
        computeSnappedOuterRect(shape, deviceScaleFactor)
    }

    @cxx
    @implementation
    static func snappedInnerRectImpl(
        _ shape: WebCore.BorderShapeView,
        _ deviceScaleFactor: Float
    ) -> WebCore.FloatRect {
        computeSnappedInnerRect(shape, deviceScaleFactor)
    }

    @cxx
    @implementation
    static func innerShapeContainsImpl(
        _ shape: WebCore.BorderShapeView,
        _ rect: WebCore.LayoutRect
    ) -> Bool {
        innerShapeContainsSwift(shape, rect)
    }

    @cxx
    @implementation
    static func outerShapeContainsImpl(
        _ shape: WebCore.BorderShapeView,
        _ rect: WebCore.LayoutRect
    ) -> Bool {
        shape.borderRoundedRect().contains(rect)
    }

    @cxx
    @implementation
    static func shapeIntersectsHitTestLocationImpl(
        _ shape: WebCore.BorderShapeView,
        _ hitTestLocation: WebCore.HitTestLocationView,
        _ deviceScaleFactor: Float
    ) -> Bool {
        // FIXME: This needs to handle area hit-testing
        if !shape.requiresPathBasedRendering() && !computeHasNonRoundCornerShape(shape) {
            return hitTestLocation.intersects(shape.borderRoundedRect())
        }

        if !hitTestLocation.intersects(computeSnappedOuterRect(shape, deviceScaleFactor)) {
            return false
        }

        // Non-zero winding, so overlapping concave corners read as covered rather than punching a hole.
        let point = hitTestLocation.point()
        return computePathForOuterShape(shape, deviceScaleFactor)
            .contains(
                WebCore.FloatPoint(point.x().toFloat(), point.y().toFloat()),
                .NonZero
            )
    }

    @cxx
    @implementation
    static func allCornersClippedOutImpl(
        _ shape: WebCore.BorderShapeView,
        _ rect: WebCore.LayoutRect
    ) -> Bool {
        allCornersClippedOutSwift(shape, rect)
    }

    @cxx
    @implementation
    static func outerShapeIsRectangularImpl(_ shape: WebCore.BorderShapeView) -> Bool {
        !shape.requiresPathBasedRendering() && !computeHasNonRoundCornerShape(shape) && !shape.borderRoundedRect().hasNonZeroRadii()
    }

    @cxx
    @implementation
    static func innerShapeIsRectangularImpl(_ shape: WebCore.BorderShapeView) -> Bool {
        innerShapeIsRectangularSwift(shape)
    }

    @cxx
    @implementation
    static func hasNonRoundCornerShapeImpl(_ shape: WebCore.BorderShapeView) -> Bool {
        computeHasNonRoundCornerShape(shape)
    }

    @cxx
    @implementation
    static func outerShapeAsPolygonImpl(
        _ shape: WebCore.BorderShapeView,
        _ tolerance: Float
    ) -> WebCore.BorderShape.FloatPointVector {
        if !computeHasNonRoundCornerShape(shape) {
            return WebCore.BorderShape.FloatPointVector()
        }

        // This doesn't do pixel snapping, but the result is used for layout purposes, so that's OK.
        let path = pathForOuterCornerShape(
            shape.cornerCurvatures(),
            WebCore.FloatRoundedRect(shape.borderRoundedRect()),
            offsetReferenceRect(shape)
        )
        return WebCore.PathUtilities.flattenPathToContour(path, tolerance)
    }

    @cxx
    @implementation
    static func innerShapeAsPolygonImpl(
        _ shape: WebCore.BorderShapeView,
        _ tolerance: Float
    ) -> WebCore.BorderShape.FloatPointVector {
        if !computeHasNonRoundCornerShape(shape) {
            return WebCore.BorderShape.FloatPointVector()
        }

        // This doesn't do pixel snapping, but the result is used for layout purposes, so that's OK.
        let path = pathForInnerCornerShape(
            shape.cornerCurvatures(),
            WebCore.FloatRoundedRect(shape.borderRoundedRect()),
            WebCore.FloatRoundedRect(shape.innerEdgeRoundedRect()),
            offsetReferenceRect(shape)
        )
        return WebCore.PathUtilities.flattenPathToContour(path, tolerance)
    }

    @cxx
    @implementation
    static func pathForShapedRectImpl(
        _ roundedRect: WebCore.FloatRoundedRect,
        _ cornerCurvatures: WebCore.BorderShape.FloatCorners
    ) -> WebCore.BorderShape.OptionalPath {
        let radii = roundedRect.radiiVal
        func isRound(_ curvature: Float, _ radius: WebCore.FloatSize) -> Bool {
            curvature == 1.0 || radius.isEmpty()
        }

        if isRound(cornerCurvatures.topLeftVal, radii.topLeftVal)
            && isRound(cornerCurvatures.topRightVal, radii.topRightVal)
            && isRound(cornerCurvatures.bottomLeftVal, radii.bottomLeftVal)
            && isRound(cornerCurvatures.bottomRightVal, radii.bottomRightVal)
        {
            return WebCore.BorderShape.OptionalPath()
        }

        let cornerRects = buildCornerInputs(roundedRect, cornerCurvatures, 0, 0, 0, 0)
        let contour = WebCore.BorderShape.makeBorderContourPath(
            cornerRects,
            WebCore.BorderShape.OptionalFloatRect(),
            .TopEdge
        )
        return WebCore.BorderShape.OptionalPath(contour.path)
    }

    // https://drafts.csswg.org/css-borders-4/#border-shape-geometry-box
    @cxx
    @implementation
    static func borderShapeReferenceRectImpl(
        _ shape: WebCore.BorderShapeView,
        _ referenceBox: WebCore.CSSBoxType,
        _ isInnerShape: Bool,
        _ deviceScaleFactor: Float
    ) -> WebCore.FloatRect {
        func snappedHalfBorderBox() -> WebCore.FloatRect {
            let widths = shape.borderWidths()
            let two = WebCore.LayoutUnit(Int32(2))
            var halfBorderBox = shape.borderRoundedRect().rectVal
            halfBorderBox.shiftXEdgeTo(halfBorderBox.x() + widths.leftVal / two)
            halfBorderBox.shiftMaxXEdgeTo(halfBorderBox.maxX() - widths.rightVal / two)
            halfBorderBox.shiftYEdgeTo(halfBorderBox.y() + widths.topVal / two)
            halfBorderBox.shiftMaxYEdgeTo(halfBorderBox.maxY() - widths.bottomVal / two)
            return WebCore.snapRectToDevicePixels(halfBorderBox, deviceScaleFactor)
        }

        switch referenceBox {
        case .BoxMissing:
            // A single shape defaults to half-border-box, so that the stroke is centered on the border.
            if shape.hasSingleBorderShape() && !isInnerShape {
                return snappedHalfBorderBox()
            }
            // Two shapes default to the border box (outer) and the padding box (inner).
            return isInnerShape
                ? computeSnappedInnerRect(shape, deviceScaleFactor)
                : computeSnappedOuterRect(shape, deviceScaleFactor)
        case .HalfBorderBox:
            return snappedHalfBorderBox()
        case .PaddingBox:
            return computeSnappedInnerRect(shape, deviceScaleFactor)
        case .BorderBox:
            return computeSnappedOuterRect(shape, deviceScaleFactor)
        case .MarginBox, .ContentBox, .FillBox, .StrokeBox, .ViewBox:
            // FIXME: BorderShape doesn't know about the margin or content boxes yet.
            return computeSnappedOuterRect(shape, deviceScaleFactor)
        @unknown default:
            assertionFailure()
            return computeSnappedOuterRect(shape, deviceScaleFactor)
        }
    }

    @cxx
    @implementation
    static func pathForOuterShapeImpl(
        _ shape: WebCore.BorderShapeView,
        _ deviceScaleFactor: Float
    ) -> WebCore.Path {
        computePathForOuterShape(shape, deviceScaleFactor)
    }

    @cxx
    @implementation
    static func pathForInnerShapeImpl(
        _ shape: WebCore.BorderShapeView,
        _ deviceScaleFactor: Float
    ) -> WebCore.Path {
        computePathForInnerShape(shape, deviceScaleFactor)
    }

    @cxx
    @implementation
    static func addOuterShapeToPathImpl(
        _ shape: WebCore.BorderShapeView,
        _ initialPath: WebCore.Path,
        _ deviceScaleFactor: Float
    ) -> WebCore.Path {
        var path = initialPath
        if shape.requiresPathBasedRendering() {
            path.addPath(computePathForOuterShape(shape, deviceScaleFactor), WebCore.AffineTransform())
            return path
        }

        let outerSnapped = shape.borderRoundedRect().pixelSnappedRoundedRectForPainting(deviceScaleFactor)
        if computeHasNonRoundCornerShape(shape) {
            path.addPath(
                pathForOuterCornerShape(
                    shape.cornerCurvatures(),
                    outerSnapped,
                    snappedOffsetReferenceRect(shape, deviceScaleFactor)
                ),
                WebCore.AffineTransform()
            )
            return path
        }
        addRoundedRectToPath(outerSnapped, &path)
        return path
    }

    @cxx
    @implementation
    static func addInnerShapeToPathImpl(
        _ shape: WebCore.BorderShapeView,
        _ initialPath: WebCore.Path,
        _ deviceScaleFactor: Float
    ) -> WebCore.Path {
        addInnerShapeToPathSwift(shape, initialPath, deviceScaleFactor)
    }

    @cxx
    @implementation
    static func pathForBorderAreaImpl(
        _ shape: WebCore.BorderShapeView,
        _ deviceScaleFactor: Float
    ) -> WebCore.BorderShape.OptionalPath {
        if shape.requiresPathBasedRendering() {
            if shape.hasSingleBorderShape() {
                return WebCore.BorderShape.OptionalPath()
            }

            var path = WebCore.Path()
            path.addPath(computePathForOuterShape(shape, deviceScaleFactor), WebCore.AffineTransform())
            path.addPath(computePathForInnerShape(shape, deviceScaleFactor), WebCore.AffineTransform())
            return WebCore.BorderShape.OptionalPath(path)
        }

        if computeHasNonRoundCornerShape(shape) {
            let outerSnapped = shape.borderRoundedRect().pixelSnappedRoundedRectForPainting(deviceScaleFactor)
            let innerSnapped = shape.innerEdgeRoundedRect().pixelSnappedRoundedRectForPainting(deviceScaleFactor)
            let offsetRef = snappedOffsetReferenceRect(shape, deviceScaleFactor)
            let curvatures = shape.cornerCurvatures()

            var path = WebCore.Path()
            path.addPath(pathForOuterCornerShape(curvatures, outerSnapped, offsetRef), WebCore.AffineTransform())
            path.addPath(pathForInnerCornerShape(curvatures, outerSnapped, innerSnapped, offsetRef), WebCore.AffineTransform())
            return WebCore.BorderShape.OptionalPath(path)
        }

        let outerSnapped = shape.borderRoundedRect().pixelSnappedRoundedRectForPainting(deviceScaleFactor)
        let innerSnapped = shape.innerEdgeRoundedRect().pixelSnappedRoundedRectForPainting(deviceScaleFactor)

        assert(innerSnapped.isRenderable())

        var path = WebCore.Path()
        addRoundedRectToPath(outerSnapped, &path)
        addRoundedRectToPath(innerSnapped, &path)
        return WebCore.BorderShape.OptionalPath(path)
    }

    @cxx
    @implementation
    static func clipToOuterShapeImpl(
        _ shape: WebCore.BorderShapeView,
        _ context: WebCore.LentGraphicsContext,
        _ deviceScaleFactor: Float
    ) {
        clipToOuterShapeSwift(shape, context, deviceScaleFactor)
    }

    @cxx
    @implementation
    static func clipToInnerShapeImpl(
        _ shape: WebCore.BorderShapeView,
        _ context: WebCore.LentGraphicsContext,
        _ deviceScaleFactor: Float
    ) {
        if shape.requiresPathBasedRendering() {
            context.clipPath(computePathForInnerShape(shape, deviceScaleFactor), .EvenOdd)
            return
        }

        let outerSnapped = shape.borderRoundedRect().pixelSnappedRoundedRectForPainting(deviceScaleFactor)
        let innerSnapped = shape.innerEdgeRoundedRect().pixelSnappedRoundedRectForPainting(deviceScaleFactor)
        if computeHasNonRoundCornerShape(shape) {
            context.clipPath(
                pathForInnerCornerShape(
                    shape.cornerCurvatures(),
                    outerSnapped,
                    innerSnapped,
                    snappedOffsetReferenceRect(shape, deviceScaleFactor)
                ),
                .EvenOdd
            )
            return
        }

        assert(innerSnapped.isRenderable())
        if innerSnapped.hasNonZeroRadii() {
            context.clipRoundedRect(innerSnapped)
        } else {
            context.clip(innerSnapped.rectVal)
        }
    }

    @cxx
    @implementation
    static func clipOutOuterShapeImpl(
        _ shape: WebCore.BorderShapeView,
        _ context: WebCore.LentGraphicsContext,
        _ deviceScaleFactor: Float
    ) {
        if shape.requiresPathBasedRendering() {
            context.clipOut(computePathForOuterShape(shape, deviceScaleFactor))
            return
        }

        let outerSnapped = shape.borderRoundedRect().pixelSnappedRoundedRectForPainting(deviceScaleFactor)
        if outerSnapped.isEmpty() {
            return
        }

        if computeHasNonRoundCornerShape(shape) {
            context.clipOut(
                pathForOuterCornerShape(
                    shape.cornerCurvatures(),
                    outerSnapped,
                    snappedOffsetReferenceRect(shape, deviceScaleFactor)
                )
            )
            return
        }

        if outerSnapped.hasNonZeroRadii() {
            context.clipOutRoundedRect(outerSnapped)
        } else {
            context.clipOut(outerSnapped.rectVal)
        }
    }

    @cxx
    @implementation
    static func clipOutInnerShapeImpl(
        _ shape: WebCore.BorderShapeView,
        _ context: WebCore.LentGraphicsContext,
        _ deviceScaleFactor: Float
    ) {
        clipOutInnerShapeSwift(shape, context, deviceScaleFactor)
    }

    @cxx
    @implementation
    static func fillOuterShapeImpl(
        _ shape: WebCore.BorderShapeView,
        _ context: WebCore.LentGraphicsContext,
        _ color: WebCore.Color,
        _ deviceScaleFactor: Float
    ) {
        if shape.requiresPathBasedRendering() {
            context.setFillColor(color)
            context.fillPath(computePathForOuterShape(shape, deviceScaleFactor))
            return
        }

        let outerSnapped = shape.borderRoundedRect().pixelSnappedRoundedRectForPainting(deviceScaleFactor)
        if computeHasNonRoundCornerShape(shape) {
            context.setFillColor(color)
            context.fillPath(
                pathForOuterCornerShape(
                    shape.cornerCurvatures(),
                    outerSnapped,
                    snappedOffsetReferenceRect(shape, deviceScaleFactor)
                )
            )
            return
        }

        if outerSnapped.hasNonZeroRadii() {
            context.fillRoundedRect(outerSnapped, color)
        } else {
            context.fillRect(outerSnapped.rectVal, color)
        }
    }

    @cxx
    @implementation
    static func fillInnerShapeImpl(
        _ shape: WebCore.BorderShapeView,
        _ context: WebCore.LentGraphicsContext,
        _ color: WebCore.Color,
        _ deviceScaleFactor: Float
    ) {
        if shape.requiresPathBasedRendering() {
            context.setFillColor(color)
            context.fillPath(computePathForInnerShape(shape, deviceScaleFactor))
            return
        }

        let outerSnapped = shape.borderRoundedRect().pixelSnappedRoundedRectForPainting(deviceScaleFactor)
        let innerSnapped = shape.innerEdgeRoundedRect().pixelSnappedRoundedRectForPainting(deviceScaleFactor)
        if computeHasNonRoundCornerShape(shape) {
            context.setFillColor(color)
            context.fillPath(
                pathForInnerCornerShape(
                    shape.cornerCurvatures(),
                    outerSnapped,
                    innerSnapped,
                    snappedOffsetReferenceRect(shape, deviceScaleFactor)
                )
            )
            return
        }

        assert(innerSnapped.isRenderable())
        if innerSnapped.hasNonZeroRadii() {
            context.fillRoundedRect(innerSnapped, color)
        } else {
            context.fillRect(innerSnapped.rectVal, color)
        }
    }

    internal static func pathForOuterShapeSwift(_ shape: WebCore.BorderShapeView, _ scale: Float) -> WebCore.Path {
        computePathForOuterShape(shape, scale)
    }

    internal static func addInnerShapeToPathSwift(
        _ shape: WebCore.BorderShapeView,
        _ initialPath: WebCore.Path,
        _ deviceScaleFactor: Float
    ) -> WebCore.Path {
        var path = initialPath
        if shape.requiresPathBasedRendering() {
            path.addPath(computePathForInnerShape(shape, deviceScaleFactor), WebCore.AffineTransform())
            return path
        }

        let outerSnapped = shape.borderRoundedRect().pixelSnappedRoundedRectForPainting(deviceScaleFactor)
        let innerSnapped = shape.innerEdgeRoundedRect().pixelSnappedRoundedRectForPainting(deviceScaleFactor)
        if computeHasNonRoundCornerShape(shape) {
            path.addPath(
                pathForInnerCornerShape(
                    shape.cornerCurvatures(),
                    outerSnapped,
                    innerSnapped,
                    snappedOffsetReferenceRect(shape, deviceScaleFactor)
                ),
                WebCore.AffineTransform()
            )
            return path
        }
        assert(innerSnapped.isRenderable())
        addRoundedRectToPath(innerSnapped, &path)
        return path
    }

    internal static func snappedOuterRectSwift(_ shape: WebCore.BorderShapeView, _ scale: Float) -> WebCore.FloatRect {
        computeSnappedOuterRect(shape, scale)
    }

    internal static func snappedInnerRectSwift(_ shape: WebCore.BorderShapeView, _ scale: Float) -> WebCore.FloatRect {
        computeSnappedInnerRect(shape, scale)
    }

    internal static func hasNonRoundCornerShapeSwift(_ shape: WebCore.BorderShapeView) -> Bool {
        computeHasNonRoundCornerShape(shape)
    }

    internal static func innerShapeContainsSwift(_ shape: WebCore.BorderShapeView, _ rect: WebCore.LayoutRect) -> Bool {
        shape.innerEdgeRoundedRect().contains(rect)
    }

    internal static func clipToOuterShapeSwift(
        _ shape: WebCore.BorderShapeView,
        _ context: WebCore.LentGraphicsContext,
        _ deviceScaleFactor: Float
    ) {
        if shape.requiresPathBasedRendering() {
            context.clipPath(computePathForOuterShape(shape, deviceScaleFactor), .EvenOdd)
            return
        }

        let outerSnapped = shape.borderRoundedRect().pixelSnappedRoundedRectForPainting(deviceScaleFactor)
        if computeHasNonRoundCornerShape(shape) {
            context.clipPath(
                pathForOuterCornerShape(
                    shape.cornerCurvatures(),
                    outerSnapped,
                    snappedOffsetReferenceRect(shape, deviceScaleFactor)
                ),
                .EvenOdd
            )
            return
        }

        if outerSnapped.hasNonZeroRadii() {
            context.clipRoundedRect(outerSnapped)
        } else {
            context.clip(outerSnapped.rectVal)
        }
    }

    internal static func clipOutInnerShapeSwift(
        _ shape: WebCore.BorderShapeView,
        _ context: WebCore.LentGraphicsContext,
        _ deviceScaleFactor: Float
    ) {
        if shape.requiresPathBasedRendering() {
            context.clipOut(computePathForInnerShape(shape, deviceScaleFactor))
            return
        }

        let outerSnapped = shape.borderRoundedRect().pixelSnappedRoundedRectForPainting(deviceScaleFactor)
        let innerSnapped = shape.innerEdgeRoundedRect().pixelSnappedRoundedRectForPainting(deviceScaleFactor)
        if innerSnapped.isEmpty() {
            return
        }

        if computeHasNonRoundCornerShape(shape) {
            context.clipOut(
                pathForInnerCornerShape(
                    shape.cornerCurvatures(),
                    outerSnapped,
                    innerSnapped,
                    snappedOffsetReferenceRect(shape, deviceScaleFactor)
                )
            )
            return
        }

        if innerSnapped.hasNonZeroRadii() {
            context.clipOutRoundedRect(innerSnapped)
        } else {
            context.clipOut(innerSnapped.rectVal)
        }
    }

    internal static func allCornersClippedOutSwift(_ shape: WebCore.BorderShapeView, _ rect: WebCore.LayoutRect) -> Bool {
        let borderRounded = shape.borderRoundedRect()
        if !borderRounded.hasNonZeroRadii() {
            return true
        }

        let borderRect = borderRounded.rectVal
        if rect.contains(borderRect) {
            return false
        }

        let radii = borderRounded.radiiVal

        let topLeftRect = WebCore.LayoutRect(borderRect.location(), radii.topLeftVal)
        if rect.intersects(topLeftRect) {
            return false
        }

        var topRightRect = WebCore.LayoutRect(borderRect.location(), radii.topRightVal)
        topRightRect.setX(borderRect.maxX() - topRightRect.width())
        if rect.intersects(topRightRect) {
            return false
        }

        var bottomLeftRect = WebCore.LayoutRect(borderRect.location(), radii.bottomLeftVal)
        bottomLeftRect.setY(borderRect.maxY() - bottomLeftRect.height())
        if rect.intersects(bottomLeftRect) {
            return false
        }

        var bottomRightRect = WebCore.LayoutRect(borderRect.location(), radii.bottomRightVal)
        bottomRightRect.setX(borderRect.maxX() - bottomRightRect.width())
        bottomRightRect.setY(borderRect.maxY() - bottomRightRect.height())
        if rect.intersects(bottomRightRect) {
            return false
        }

        return true
    }

    internal static func innerShapeIsRectangularSwift(_ shape: WebCore.BorderShapeView) -> Bool {
        !shape.requiresPathBasedRendering() && !computeHasNonRoundCornerShape(shape) && !shape.innerEdgeRoundedRect().hasNonZeroRadii()
    }

    @cxx
    @implementation
    static func fillRectWithInnerHoleShapeImpl(
        _ shape: WebCore.BorderShapeView,
        _ context: WebCore.LentGraphicsContext,
        _ outerRect: WebCore.LayoutRect,
        _ color: WebCore.Color,
        _ deviceScaleFactor: Float
    ) {
        let outerSnapped = WebCore.snapRectToDevicePixels(outerRect, deviceScaleFactor)

        if shape.requiresPathBasedRendering() || computeHasNonRoundCornerShape(shape) {
            var path = WebCore.Path()
            path.addRect(outerSnapped)
            path.addPath(computePathForInnerShape(shape, deviceScaleFactor), WebCore.AffineTransform())
            context.setFillRule(.EvenOdd)
            context.setFillColor(color)
            context.fillPath(path)
            return
        }

        let innerSnapped = snappedInnerEdgeRectForPainting(shape, deviceScaleFactor)
        assert(innerSnapped.isRenderable())
        context.fillRectWithRoundedHole(outerSnapped, innerSnapped, color)
    }
}

// MARK: - BorderEdge Implementation

extension WebCore.BorderEdge {
    @cxx
    @implementation
    static func makeBorderEdgesImpl(
        _ evaluatedWidths: WebCore.BorderEdge.FloatEdges,
        _ colors: WebCore.BorderEdge.ColorEdges,
        _ styles: WebCore.BorderEdge.BorderStyleEdges,
        _ isTransparentEdges: WebCore.BorderEdge.BoolEdges,
        _ closedEdges: WebCore.BorderEdge.BoolEdges,
        _ inflation: WebCore.LayoutSize,
        _ setColorsToBlack: Bool,
        _ deviceScaleFactor: Float
    ) -> WebCore.BorderEdges {
        func makeEdge(
            _ evaluatedWidth: Float,
            _ edgeInflation: Float,
            _ color: WebCore.Color,
            _ borderStyle: WebCore.BorderStyle,
            _ isTransparent: Bool,
            _ isPresent: Bool
        ) -> WebCore.BorderEdge {
            let inflatedWidth = evaluatedWidth != 0 ? evaluatedWidth + edgeInflation : evaluatedWidth
            return WebCore.BorderEdge(
                inflatedWidth,
                color,
                borderStyle,
                !setColorsToBlack && isTransparent,
                isPresent,
                deviceScaleFactor
            )
        }

        return WebCore.BorderEdges(
            makeEdge(
                evaluatedWidths.topVal,
                inflation.height().toFloat(),
                colors.topVal,
                styles.topVal,
                isTransparentEdges.topVal,
                closedEdges.topVal
            ),
            makeEdge(
                evaluatedWidths.rightVal,
                inflation.width().toFloat(),
                colors.rightVal,
                styles.rightVal,
                isTransparentEdges.rightVal,
                closedEdges.rightVal
            ),
            makeEdge(
                evaluatedWidths.bottomVal,
                inflation.height().toFloat(),
                colors.bottomVal,
                styles.bottomVal,
                isTransparentEdges.bottomVal,
                closedEdges.bottomVal
            ),
            makeEdge(
                evaluatedWidths.leftVal,
                inflation.width().toFloat(),
                colors.leftVal,
                styles.leftVal,
                isTransparentEdges.leftVal,
                closedEdges.leftVal
            )
        )
    }

    @cxx
    @implementation
    static func borderEdgesForOutlineImpl(
        _ size: Float,
        _ color: WebCore.Color,
        _ borderStyle: WebCore.BorderStyle,
        _ deviceScaleFactor: Float
    ) -> WebCore.BorderEdges {
        let isTransparent = color.isValid() && !color.isVisible()
        let edge = WebCore.BorderEdge(size, color, borderStyle, isTransparent, true, deviceScaleFactor)
        return WebCore.BorderEdges(edge, edge, edge, edge)
    }

    @cxx
    @implementation
    static func obscuresBackgroundEdgeImpl(
        _ edge: WebCore.BorderEdge,
        _ scale: Float
    ) -> Bool {
        let dpr = edge.devicePixelRatio()
        let twoDevicePixels = WebCore.LayoutUnit(Double(Float(2) / dpr)).toFloat()
        if !edge.isPresent()
            || edge.isTransparent()
            || (edge.width().toFloat() * scale) < twoDevicePixels
            || !edge.colorValue().isOpaque()
            || edge.style() == .Hidden
        {
            return false
        }

        if edge.style() == .Dotted || edge.style() == .Dashed {
            return false
        }

        if edge.style() == .Double {
            // The outer band needs to be >= 2px wide at unit scale.
            let fiveDevicePixels = WebCore.LayoutUnit(Double(Float(5) / dpr)).toFloat()
            return edge.width().toFloat() >= scale * fiveDevicePixels
        }

        return true
    }

    @cxx
    @implementation
    static func obscuresBackgroundImpl(_ edge: WebCore.BorderEdge) -> Bool {
        if !edge.isPresent() || edge.isTransparent() || !edge.colorValue().isOpaque() || edge.style() == .Hidden {
            return false
        }

        if edge.style() == .Dotted || edge.style() == .Dashed || edge.style() == .Double {
            return false
        }

        return true
    }

    @cxx
    @implementation
    static func doubleBorderStripeWidthsImpl(
        _ edge: WebCore.BorderEdge
    ) -> WebCore.BorderEdge.DoubleBorderStripeWidths {
        let fullWidth = WebCore.LayoutUnit(Double(edge.widthForPainting()))
        let dpr = edge.devicePixelRatio()
        let innerWidth = WebCore.LayoutUnit(
            Double(WebCore.ceilToDevicePixel((fullWidth * WebCore.LayoutUnit(Int32(2))) / WebCore.LayoutUnit(Int32(3)), dpr))
        )
        let outerWidth = WebCore.LayoutUnit(
            Double(WebCore.floorToDevicePixel(fullWidth / WebCore.LayoutUnit(Int32(3)), dpr))
        )
        return WebCore.BorderEdge.DoubleBorderStripeWidths(outerWidth: outerWidth, innerWidth: innerWidth)
    }
}
