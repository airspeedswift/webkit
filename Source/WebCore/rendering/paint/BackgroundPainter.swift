// Copyright (C) 1999 Lars Knoll (knoll@kde.org)
//           (C) 1999 Antti Koivisto (koivisto@kde.org)
//           (C) 2005 Allan Sandfeld Jensen (kde@carewolf.com)
//           (C) 2005, 2006 Samuel Weinig (sam.weinig@gmail.com)
// Copyright (C) 2005-2026 Apple Inc. All rights reserved.
// Copyright (C) 2010-2013 Google Inc. All rights reserved.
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

// MARK: - LayoutUnit & Geometry Helpers

private func maxLayoutUnit(_ a: WebCore.LayoutUnit, _ b: WebCore.LayoutUnit) -> WebCore.LayoutUnit {
    a.rawValue() > b.rawValue() ? a : b
}

private func minLayoutUnit(_ a: WebCore.LayoutUnit, _ b: WebCore.LayoutUnit) -> WebCore.LayoutUnit {
    a.rawValue() < b.rawValue() ? a : b
}

private func toFloatRect(_ rect: WebCore.LayoutRect) -> WebCore.FloatRect {
    WebCore.FloatRect(rect.x().toFloat(), rect.y().toFloat(), rect.width().toFloat(), rect.height().toFloat())
}

private func phaseForRepeat(_ positionWithOffset: WebCore.LayoutUnit, _ period: WebCore.LayoutUnit) -> WebCore.LayoutUnit {
    if period.rawValue() == 0 {
        return WebCore.LayoutUnit()
    }
    let remainder = positionWithOffset.toFloat().truncatingRemainder(dividingBy: period.toFloat())
    return WebCore.LayoutUnit(Double(period.toFloat() - remainder))
}

private func getSpace(_ areaSize: WebCore.LayoutUnit, _ tileSize: WebCore.LayoutUnit) -> WebCore.LayoutUnit? {
    let numberOfTiles = (areaSize / tileSize).toInt()
    if numberOfTiles > 1 {
        return (areaSize - WebCore.LayoutUnit(Int32(numberOfTiles)) * tileSize)
            / WebCore.LayoutUnit(Int32(numberOfTiles - 1))
    }
    return nil
}

private func pixelSnapBackgroundImageGeometryForPainting(
    _ destinationRect: inout WebCore.LayoutRect,
    _ tileSize: inout WebCore.LayoutSize,
    _ phase: inout WebCore.LayoutSize,
    _ space: inout WebCore.LayoutSize,
    _ scaleFactor: Float
) {
    tileSize = WebCore.LayoutSize(
        WebCore.snapRectToDevicePixels(WebCore.LayoutRect(destinationRect.location(), tileSize), scaleFactor).size()
    )
    phase = WebCore.LayoutSize(
        WebCore.snapRectToDevicePixels(WebCore.LayoutRect(destinationRect.location(), phase), scaleFactor).size()
    )
    space = WebCore.LayoutSize(
        WebCore.snapRectToDevicePixels(WebCore.LayoutRect(WebCore.LayoutPoint(), space), scaleFactor).size()
    )
    destinationRect = WebCore.LayoutRect(WebCore.snapRectToDevicePixels(destinationRect, scaleFactor))
}

extension WebCore.Paint.BackgroundPainter {
    private static func applyBoxShadowForBackground(
        _ context: WebCore.LentGraphicsContext,
        _ renderer: WebCore.RenderBoxModelObject
    ) {
        if let shadow = WebCore.Paint.BackgroundPainter.firstNonInsetBoxShadowForBackground(renderer).value {
            context.setDropShadow(shadow)
        }
    }

    private static func shouldInflateBorderRectForShadow(
        _ hasOpaqueBackground: Bool,
        _ context: WebCore.LentGraphicsContext
    ) -> Bool {
        if !hasOpaqueBackground {
            return false
        }

        // FIXME: The function to decide on the policy based on the transform should be a named function.
        // FIXME: It's not clear if this check is right. What about integral scale factors?
        let transform = context.getCTM()
        if transform.a() != 1 || (transform.d() != 1 && transform.d() != -1) || transform.b() != 0 || transform.c() != 0 {
            return true
        }

        return false
    }

    private static func areaCastingShadowInHole(
        _ holeRect: WebCore.LayoutRect,
        _ shadowExtent: WebCore.LayoutUnit,
        _ shadowSpread: WebCore.LayoutUnit,
        _ shadowOffset: WebCore.LayoutSize
    ) -> WebCore.LayoutRect {
        var bounds = holeRect
        bounds.inflate(shadowExtent)

        if shadowSpread.rawValue() < 0 {
            bounds.inflate(WebCore.LayoutUnit() - shadowSpread)
        }

        var offsetBounds = bounds
        offsetBounds.move(WebCore.LayoutSize() - shadowOffset)
        return WebCore.unionRect(bounds, offsetBounds)
    }

    private static func compositeOperatorForBackgroundColor(
        _ renderer: WebCore.RenderBoxModelObject,
        _ backgroundColor: WebCore.Color
    ) -> WebCore.CompositeOperator {
        if renderer.document().settings().punchOutWhiteBackgroundsInDarkMode()
            && WebCore.Color.isWhiteColor(backgroundColor)
            && renderer.useDarkAppearance()
        {
            return .DestinationOut
        }
        return .SourceOver
    }

    internal static func clipBorderRectOuterShape(
        _ renderer: WebCore.RenderBoxModelObject,
        _ rect: WebCore.LayoutRect,
        _ context: WebCore.LentGraphicsContext,
        _ deviceScaleFactor: Float
    ) {
        let borderShape = shapeForBorderRect(renderer, rect, WebCore.BorderShape.BoolEdges(true, true, true, true))
        clipBorderShape(borderShape, context, deviceScaleFactor, .Outer)
    }

    // MARK: - Background Ownership & Shadow Eligibility

    private static func paintsOwnBackgroundSwift(_ renderer: WebCore.RenderBoxModelObject) -> Bool {
        let obj = renderer as WebCore.RenderObject
        if !obj.isBody() {
            return true
        }
        if renderer.shouldApplyAnyContainment() {
            return true
        }

        // Per CSS Backgrounds spec, the background of <body> is used as the root background,
        // hence it'll be painted by the root background painter. <body> only paints its background
        // if the root element has defined a background independent of the body, or if the <body>'s
        // parent is not the document element's renderer (e.g. inside SVG foreignObject).
        guard let documentElementRenderer = renderer.document().documentElement()?.renderer() else {
            return true
        }
        let docObj = documentElementRenderer as WebCore.RenderObject
        return documentElementRenderer.shouldApplyAnyContainment()
            || documentElementRenderer.hasBackground()
            || !WebCore.RenderObject.isSameRenderer(docObj, obj.parent())
    }

    internal static func boxShadowShouldBeAppliedToBackgroundSwift(
        _ renderer: WebCore.RenderBoxModelObject,
        _ paintOffset: WebCore.LayoutPoint,
        _ bleedAvoidance: WebCore.BleedAvoidance,
        _ inlineBox: WebCore.Paint.BackgroundPainter.InlineBoxInfo
    ) -> Bool {
        if bleedAvoidance != .None {
            return false
        }

        if renderer[.Style].hasUsedAppearance() {
            return false
        }

        let shadowStyleInfo = WebCore.Paint.BackgroundPainter.backgroundStyleInfo(renderer)
        if !shadowStyleInfo.hasSingleNonInsetZeroSpreadBoxShadow {
            return false
        }

        let backgroundColor = renderer[.Style].visitedDependentUsedBackgroundColorApplyingColorFilter(.init())
        if !backgroundColor.isOpaque() {
            return false
        }

        if shadowStyleInfo.lastLayerClip != .BorderBox {
            return false
        }

        let hasLastLayerImage = shadowStyleInfo.lastLayerHasImage
        if hasLastLayerImage && renderer[.Style].hasBorderRadius() {
            return false
        }

        if inlineBox.hasValue {
            // The checks here match how paintFillLayer() decides whether to clip (if it does, the shadow
            // would be clipped out, so it has to be drawn separately).
            let canApplyToInlineBox: Bool
            if inlineBox.isRootInlineBox {
                canApplyToInlineBox = true
            } else if !inlineBox.hasAdjacentInlineBoxes {
                canApplyToInlineBox = true
            } else {
                let hasFillImage = hasLastLayerImage && inlineBox.lastBackgroundLayerCanRenderForInlineRenderer
                canApplyToInlineBox = !hasFillImage && !inlineBox.inlineRendererHasBorderRadius
            }
            if !canApplyToInlineBox {
                return false
            }
        }

        if (renderer as WebCore.RenderObject).hasNonVisibleOverflow()
            && shadowStyleInfo.lastLayerAttachment == .LocalBackground
        {
            return false
        }

        if (renderer as WebCore.RenderObject).isRenderTableCell() {
            return false
        }

        return true
    }

    // MARK: - Root & Element Background Painting

    private static func paintRootBoxFillLayersSwift(
        _ renderer: WebCore.RenderBoxModelObject,
        _ paintInfo: WebCore.ConstPaintInfoView,
        _ overrideClip: WebCore.Paint.BackgroundPainter.OptionalFillBox,
        _ overrideOrigin: WebCore.Paint.BackgroundPainter.OptionalFillBox
    ) {
        assert((renderer as WebCore.RenderObject).isDocumentElementRenderer())
        if paintInfo.skipRootBackground() {
            return
        }

        let view = (renderer as WebCore.RenderObject).view()
        guard let rootBackgroundRenderer = view.rendererForRootBackground() else {
            return
        }

        let backgroundColor = rootBackgroundRenderer[.Style]
            .visitedDependentUsedBackgroundColorApplyingColorFilter(
                paintInfo.paintBehavior()
            )
        let compositeOp = compositeOperatorForBackgroundColor(renderer, backgroundColor)
        let backgroundRect = view.backgroundRect()

        WebCore.Paint.BackgroundPainter.paintBackgroundLayersForStyleOwner(
            renderer,
            paintInfo,
            overrideClip,
            overrideOrigin,
            backgroundColor,
            rootBackgroundRenderer,
            backgroundRect,
            .None,
            compositeOp,
            rootBackgroundRenderer
        )
    }

    internal static func paintBackgroundSwift(
        _ renderer: WebCore.RenderBoxModelObject,
        _ paintInfo: WebCore.ConstPaintInfoView,
        _ overrideClip: WebCore.Paint.BackgroundPainter.OptionalFillBox,
        _ overrideOrigin: WebCore.Paint.BackgroundPainter.OptionalFillBox,
        _ paintRect: WebCore.LayoutRect,
        _ bleedAvoidance: WebCore.BleedAvoidance
    ) {
        if (renderer as WebCore.RenderObject).isDocumentElementRenderer() {
            paintRootBoxFillLayersSwift(renderer, paintInfo, overrideClip, overrideOrigin)
            return
        }

        if !paintsOwnBackgroundSwift(renderer) {
            return
        }

        if let renderBox = (renderer as WebCore.RenderObject).asRenderBox() {
            if renderBox.backgroundIsKnownToBeObscured(paintRect.location())
                && ((renderer as WebCore.RenderObject).isRenderImage()
                    || !boxShadowShouldBeAppliedToBackgroundSwift(
                        renderBox,
                        paintRect.location(),
                        bleedAvoidance,
                        WebCore.Paint.BackgroundPainter.InlineBoxInfo()
                    ))
            {
                return
            }
        }

        let backgroundColor = renderer[.Style]
            .visitedDependentUsedBackgroundColorApplyingColorFilter(
                paintInfo.paintBehavior()
            )
        let compositeOp = compositeOperatorForBackgroundColor(renderer, backgroundColor)

        WebCore.Paint.BackgroundPainter.paintBackgroundLayersForStyleOwner(
            renderer,
            paintInfo,
            overrideClip,
            overrideOrigin,
            backgroundColor,
            renderer,
            paintRect,
            bleedAvoidance,
            compositeOp,
            nil
        )

        WebCore.Paint.BackgroundPainter.paintAXSurfaceHairlineIfNecessary(paintInfo.context(), renderer, paintRect)
    }

    // MARK: - Single Fill Layer Painting

    private static func borderShapeRespectingBleedAvoidance(
        _ renderer: WebCore.RenderBoxModelObject,
        _ context: WebCore.LentGraphicsContext,
        _ rect: WebCore.LayoutRect,
        _ bleedAvoidance: WebCore.BleedAvoidance,
        _ snappingScaleFactor: Float,
        _ closedEdges: WebCore.BorderShape.BoolEdges,
        _ shrinkForBleedAvoidance: Bool = true
    ) -> WebCore.BorderShape {
        var borderRect = rect
        if shrinkForBleedAvoidance && bleedAvoidance == .ShrinkBackground {
            // Ideally we'd use the border rect, but add a device pixel of additional inset to preserve corner shape.
            borderRect = WebCore.Paint.BorderPainter.shrinkRectByOneDevicePixelSwift(
                context.getCTM(),
                borderRect,
                snappingScaleFactor
            )
        }
        return WebCore.Paint.BackgroundPainter.shapeForBorderRect(renderer, borderRect, closedEdges)
    }

    private static func paintSimpleColorBackgroundFastPath(
        _ renderer: WebCore.RenderBoxModelObject,
        _ context: WebCore.LentGraphicsContext,
        _ rect: WebCore.LayoutRect,
        _ pixelSnappedRect: WebCore.FloatRect,
        _ bgColor: WebCore.Color,
        _ bleedAvoidance: WebCore.BleedAvoidance,
        _ inlineBoxIterator: WebCore.Paint.BackgroundPainter.InlineBoxInfo,
        _ closedEdges: WebCore.BorderShape.BoolEdges,
        _ hasRoundedBorder: Bool,
        _ snappingScaleFactor: Float,
        _ op: WebCore.CompositeOperator
    ) {
        if !bgColor.isVisible() {
            return
        }

        let applyBoxShadowToBackground = boxShadowShouldBeAppliedToBackgroundSwift(
            renderer,
            rect.location(),
            bleedAvoidance,
            inlineBoxIterator
        )
        if applyBoxShadowToBackground {
            context.save()
        }
        defer {
            if applyBoxShadowToBackground {
                context.restore()
            }
        }
        if applyBoxShadowToBackground {
            applyBoxShadowForBackground(context, renderer)
        }

        if hasRoundedBorder && bleedAvoidance != .UseTransparencyLayer {
            let borderShape = borderShapeRespectingBleedAvoidance(
                renderer,
                context,
                rect,
                bleedAvoidance,
                snappingScaleFactor,
                closedEdges
            )
            let previousOperator = context.compositeOperation()
            let saveRestoreCompositeOp = op != previousOperator
            if saveRestoreCompositeOp {
                context.setCompositeOperation(op)
            }

            WebCore.Paint.BackgroundPainter.fillBorderShape(
                borderShape,
                context,
                bgColor,
                snappingScaleFactor,
                bleedAvoidance == .BackgroundOverBorder
            )

            if saveRestoreCompositeOp {
                context.setCompositeOperation(previousOperator)
            }
        } else {
            context.fillRect(pixelSnappedRect, bgColor, op)
        }
    }

    private static func resolveClipForBorder(
        _ hasRoundedBorder: Bool,
        _ layerClip: WebCore.FillBox,
        _ bleedAvoidance: WebCore.BleedAvoidance
    ) -> WebCore.FillBox? {
        if !hasRoundedBorder {
            return nil
        }

        // FillBox::BorderBox radius clipping is taken care of by BleedAvoidance::UseTransparencyLayer
        if layerClip == .BorderBox && bleedAvoidance == .UseTransparencyLayer {
            return nil
        }

        if bleedAvoidance == .BackgroundOverBorder {
            return .PaddingBox
        }

        return layerClip
    }

    private static func applyBorderClip(
        _ clipBox: WebCore.FillBox,
        _ renderer: WebCore.RenderBoxModelObject,
        _ context: WebCore.LentGraphicsContext,
        _ rect: WebCore.LayoutRect,
        _ bleedAvoidance: WebCore.BleedAvoidance,
        _ closedEdges: WebCore.BorderShape.BoolEdges,
        _ isBorderFill: Bool,
        _ snappingScaleFactor: Float
    ) {
        switch clipBox {
        case .BorderBox, .BorderArea, .BorderAreaText, .Text, .NoClip:
            let borderShape = borderShapeRespectingBleedAvoidance(
                renderer,
                context,
                rect,
                bleedAvoidance,
                snappingScaleFactor,
                closedEdges,
                isBorderFill
            )
            WebCore.Paint.BackgroundPainter.clipBorderShape(borderShape, context, snappingScaleFactor, .Outer)
        case .PaddingBox:
            let borderShape = borderShapeRespectingBleedAvoidance(
                renderer,
                context,
                rect,
                bleedAvoidance,
                snappingScaleFactor,
                closedEdges,
                isBorderFill
            )
            WebCore.Paint.BackgroundPainter.clipBorderShape(borderShape, context, snappingScaleFactor, .Inner)
        case .ContentBox:
            let borderShape = renderer.borderShapeForContentClippingDirect(
                rect,
                WebCore.BorderShape.BoolEdges(true, true, true, true)
            )
            WebCore.Paint.BackgroundPainter.clipBorderShape(borderShape, context, snappingScaleFactor, .Inner)
        @unknown default:
            assertionFailure()
        }
    }

    private static func paintFillLayerSwift(
        _ renderer: WebCore.RenderBoxModelObject,
        _ paintInfo: WebCore.ConstPaintInfoView,
        _ overrideClip: WebCore.Paint.BackgroundPainter.OptionalFillBox,
        _ overrideOrigin: WebCore.Paint.BackgroundPainter.OptionalFillBox,
        _ color: WebCore.Color,
        _ layer: WebCore.FillLayerView,
        _ isLast: Bool,
        _ zoom: WebCore.Style.ZoomFactor,
        _ rect: WebCore.LayoutRect,
        _ bleedAvoidance: WebCore.BleedAvoidance,
        _ inlineBoxIterator: WebCore.Paint.BackgroundPainter.InlineBoxInfo,
        _ backgroundImageStrip: WebCore.LayoutRect,
        _ op: WebCore.CompositeOperator,
        _ backgroundObject: WebCore.RenderElement?,
        _ initialBaseBgColorUsage: WebCore.Paint.BaseBackgroundColorUsage
    ) {
        let context = paintInfo.context()
        if (context.paintingDisabled() && !context.detectingContentfulPaint()) || rect.isEmpty() {
            return
        }

        let closedEdges =
            inlineBoxIterator.hasValue
            ? inlineBoxIterator.closedEdges
            : WebCore.BorderShape.BoolEdges(true, true, true, true)

        let obj = renderer as WebCore.RenderObject
        let isRoot = obj.isDocumentElementRenderer()
        let layerProps = layer.properties(renderer, isLast && (color.isVisible() || isRoot))
        var layerClip = overrideClip.value ?? layerProps.clip

        let hasClosedStartOrEndEdge =
            obj.writingMode().isHorizontal()
            ? (closedEdges.leftVal || closedEdges.rightVal)
            : (closedEdges.topVal || closedEdges.bottomVal)
        let hasRoundedBorder =
            (renderer[.Style].hasBorderRadius() && hasClosedStartOrEndEdge)
            || renderer[.Style].hasBorderShape()
        let clippedWithLocalScrolling = obj.hasNonVisibleOverflow() && layerProps.attachment == .LocalBackground
        let isBorderFill = layerClip == .BorderBox

        var bgColor = color
        var shouldPaintBackgroundImage = layerProps.imageCanRender

        if context.detectingContentfulPaint() {
            if !context.contentfulPaintDetected() && shouldPaintBackgroundImage && layerProps.hasCachedImage {
                if WebCore.Paint.BackgroundPainter.backgroundStyleInfo(renderer).firstLayerSizeIsEmpty {
                    context.setContentfulPaintDetected()
                }
                return
            }
        }

        if context.invalidatingImagesWithAsyncDecodes() {
            if shouldPaintBackgroundImage {
                layer.updateAsyncDecodingClient(renderer, false)
            }
            return
        }

        var forceBackgroundToWhite = false
        let document = obj.document()
        if document.printing() {
            if WebCore.Paint.BackgroundPainter.backgroundStyleInfo(renderer).usesEconomyPrintColorAdjust {
                forceBackgroundToWhite = true
            }

            if document.settings().shouldPrintBackgrounds() {
                forceBackgroundToWhite = false
            }
        }

        // When printing backgrounds is disabled or using economy mode,
        // change existing background colors and images to a solid white background.
        // If there's no bg color or image, leave it untouched to avoid affecting transparency.
        // We don't try to avoid loading the background images, because this style flag is only set
        // when printing, and at that point we've already loaded the background images anyway. (To avoid
        // loading the background images we'd have to do this check when applying styles rather than
        // while rendering.)
        if forceBackgroundToWhite {
            // Note that we can't reuse this variable below because the bgColor might be changed
            let shouldPaintBackgroundColor = isLast && bgColor.isVisible()
            if shouldPaintBackgroundImage || shouldPaintBackgroundColor {
                bgColor = WebCore.makeSRGBAColor(255, 255, 255, 255)
                shouldPaintBackgroundImage = false
            }

            if layerClip == .Text || layerClip == .BorderAreaText {
                layerClip = .BorderBox
            }
        }

        var baseBgColorUsage = initialBaseBgColorUsage
        let baseBgColorOnly = baseBgColorUsage == WebCore.Paint.BaseBackgroundColorOnly
        if baseBgColorOnly && (!isRoot || !isLast || bgColor.isOpaque()) {
            return
        }

        let snappingScaleFactor = document.pixelSnappingScaleFactor()
        let pixelSnappedRect = WebCore.snapRectToDevicePixels(rect, snappingScaleFactor)

        // Fast path for drawing simple color backgrounds.
        if !isRoot && !clippedWithLocalScrolling && !shouldPaintBackgroundImage && isBorderFill && isLast {
            paintSimpleColorBackgroundFastPath(
                renderer,
                context,
                rect,
                pixelSnappedRect,
                bgColor,
                bleedAvoidance,
                inlineBoxIterator,
                closedEdges,
                hasRoundedBorder,
                snappingScaleFactor,
                op
            )
            return
        }

        let clipForBorder = resolveClipForBorder(hasRoundedBorder, layerClip, bleedAvoidance)
        if let clipBox = clipForBorder {
            context.save()
            applyBorderClip(
                clipBox,
                renderer,
                context,
                rect,
                bleedAvoidance,
                closedEdges,
                isBorderFill,
                snappingScaleFactor
            )
        }
        defer {
            if clipForBorder != nil {
                context.restore()
            }
        }

        let zero = WebCore.LayoutUnit()
        let closedLeft = closedEdges.leftVal
        let closedRight = closedEdges.rightVal
        let bLeft = closedLeft ? renderer.borderLeft() : zero
        let bRight = closedRight ? renderer.borderRight() : zero
        let pLeft = closedLeft ? renderer.paddingLeft() : zero
        let pRight = closedRight ? renderer.paddingRight() : zero

        if clippedWithLocalScrolling {
            context.save()
        }
        defer {
            if clippedWithLocalScrolling {
                context.restore()
            }
        }

        var scrolledPaintRect = rect
        if clippedWithLocalScrolling, let renderBox = obj.asRenderBox() {
            // Clip to the overflow area.
            context.clip(toFloatRect(renderBox.overflowClipRect(rect.location(), .IgnoreOverlayScrollbarSize, .BlockBackground)))

            // Adjust the paint rect to reflect a scrolled content box with borders at the ends.
            let scrollPos = WebCore.LayoutPoint(renderBox.scrollPosition())
            scrolledPaintRect.moveBy(WebCore.LayoutPoint(WebCore.LayoutUnit() - scrollPos.x(), WebCore.LayoutUnit() - scrollPos.y()))
            if let boxLayer = renderBox.layer() {
                let scrollSize = WebCore.LayoutSize(WebCore.LayoutUnit(boxLayer.scrollWidth()), WebCore.LayoutUnit(boxLayer.scrollHeight()))
                scrolledPaintRect.setWidth(bLeft + scrollSize.width() + bRight)
                scrolledPaintRect.setHeight(renderer.borderTop() + scrollSize.height() + renderer.borderBottom())
            }
        }

        var didSaveBackgroundClipState = false
        defer {
            if didSaveBackgroundClipState {
                context.restore()
            }
        }

        var layerBlendMode = layerProps.blendMode

        var didBeginOuterTransparencyLayer = false
        defer {
            if didBeginOuterTransparencyLayer {
                context.endTransparencyLayer()
            }
        }

        var didBeginInnerTransparencyLayer = false
        defer {
            if didBeginInnerTransparencyLayer {
                context.endTransparencyLayer()
            }
        }

        func setupMaskingBackgroundClip(
            _ borderRect: WebCore.LayoutRect,
            _ paintKind: WebCore.Paint.BackgroundPainter.MaskingClipPaintKind
        ) {
            var transparencyLayerBounds = WebCore.snapRectToDevicePixels(rect, snappingScaleFactor)
            transparencyLayerBounds.intersect(WebCore.snapRectToDevicePixels(paintInfo.rect(), snappingScaleFactor))
            transparencyLayerBounds.inflate(1)

            // The last layer is blended over the background color below, so only change the blend mode here for non-last layers.
            if layerBlendMode != .Normal && !isLast {
                context.setCompositeOperation(context.compositeOperation(), layerBlendMode)
                layerBlendMode = .Normal
            }

            if !didSaveBackgroundClipState {
                context.save()
                didSaveBackgroundClipState = true
            }
            context.clip(transparencyLayerBounds)
            context.beginTransparencyLayer(1)
            didBeginOuterTransparencyLayer = true

            if context.renderingMode() == .PDFDocument {
                // CG doesn't support some compositing operations when printing, so clip using an imageBuffer instead.
                let printBufferResolution: Float = 3.0 // Chosen to result in output that is not too blurry.
                let didClip = WebCore.Paint.BackgroundPainter.paintAndClipMaskBufferForPDF(
                    renderer,
                    context,
                    borderRect,
                    transparencyLayerBounds,
                    printBufferResolution,
                    scrolledPaintRect,
                    paintKind
                )
                if !didClip {
                    return
                }
            } else {
                WebCore.Paint.BackgroundPainter.paintMaskingClipContent(
                    renderer,
                    context,
                    borderRect,
                    transparencyLayerBounds,
                    scrolledPaintRect,
                    paintKind
                )
                context.setCompositeOperation(.SourceIn)
            }

            context.beginTransparencyLayer(1)
            didBeginInnerTransparencyLayer = true
            context.setCompositeOperation(.SourceOver)
        }

        let paddingOrContentClipRect: WebCore.LayoutRect?
        if layerClip == .PaddingBox || layerClip == .ContentBox {
            let includePadding = layerClip == .ContentBox
            let padLeft = includePadding ? pLeft : zero
            let padTop = includePadding ? renderer.paddingTop() : zero
            let padRight = includePadding ? pRight : zero
            let padBottom = includePadding ? renderer.paddingBottom() : zero
            paddingOrContentClipRect = WebCore.LayoutRect(
                scrolledPaintRect.x() + bLeft + padLeft,
                scrolledPaintRect.y() + renderer.borderTop() + padTop,
                scrolledPaintRect.width() - bLeft - bRight - (padLeft + padRight),
                scrolledPaintRect.height() - renderer.borderTop() - renderer.borderBottom() - (padTop + padBottom)
            )
        } else {
            paddingOrContentClipRect = nil
        }

        switch layerClip {
        case .BorderBox:
            break
        case .PaddingBox, .ContentBox:
            // Clip to the padding or content boxes as necessary.
            if clipForBorder == nil, let clipRect = paddingOrContentClipRect {
                if !didSaveBackgroundClipState {
                    context.save()
                    didSaveBackgroundClipState = true
                }
                context.clip(toFloatRect(clipRect))
            }
        case .Text:
            // We have to draw our text into a mask that can then be used to clip background drawing.
            // First figure out how big the mask has to be. It should be no bigger than what we need
            // to actually render, so we should intersect the dirty rect with the border box of the background.
            setupMaskingBackgroundClip(rect, .Text)
        case .BorderArea:
            if let borderAreaPath = WebCore.Paint.BackgroundPainter
                .pathForBorderArea(
                    renderer,
                    rect,
                    snappingScaleFactor,
                    closedEdges
                )
                .value
            {
                if !didSaveBackgroundClipState {
                    context.save()
                    didSaveBackgroundClipState = true
                }
                context.clipPath(borderAreaPath, .EvenOdd)
            } else {
                setupMaskingBackgroundClip(rect, .BorderArea)
            }
        case .BorderAreaText:
            setupMaskingBackgroundClip(rect, .BorderAreaText)
        case .NoClip:
            break
        @unknown default:
            assertionFailure()
        }

        var isOpaqueRoot = false
        if isRoot {
            let view = obj.view()
            let shouldPaintBaseBackground = view.rootElementShouldPaintBaseBackground()
            isOpaqueRoot = !isLast || bgColor.isOpaque() || shouldPaintBaseBackground
            if !shouldPaintBaseBackground {
                baseBgColorUsage = WebCore.Paint.BaseBackgroundColorSkip
            }

            view.frameView().setContentIsOpaque(isOpaqueRoot)
        }

        // Paint the color first underneath all images, culled if background image occludes it.
        // FIXME: In the bgLayer.hasFiniteBounds() case, we could improve the culling test
        // by verifying whether the background image covers the entire layout rect.
        if isLast {
            var backgroundRect = scrolledPaintRect
            let applyBoxShadowToBackground = boxShadowShouldBeAppliedToBackgroundSwift(
                renderer,
                rect.location(),
                bleedAvoidance,
                inlineBoxIterator
            )
            if applyBoxShadowToBackground || !shouldPaintBackgroundImage || !layerProps.hasOpaqueImage
                || !layerProps.hasRepeatXY || layerProps.sizeIsEmpty
            {
                if !applyBoxShadowToBackground {
                    backgroundRect.intersect(paintInfo.rect())
                }

                // If we have an alpha and we are painting the root element, blend with the base background color.
                var baseColor = WebCore.Color()
                var shouldClearBackground = false
                if baseBgColorUsage != WebCore.Paint.BaseBackgroundColorSkip && isOpaqueRoot {
                    baseColor = obj.view().frameView().baseBackgroundColor()
                    if !baseColor.isVisible() {
                        shouldClearBackground = true
                    }
                }

                if applyBoxShadowToBackground {
                    context.save()
                }
                defer {
                    if applyBoxShadowToBackground {
                        context.restore()
                    }
                }
                if applyBoxShadowToBackground {
                    applyBoxShadowForBackground(context, renderer)
                }

                let backgroundRectForPainting = WebCore.snapRectToDevicePixels(backgroundRect, snappingScaleFactor)
                if baseColor.isVisible() {
                    if !baseBgColorOnly && bgColor.isVisible() {
                        baseColor = WebCore.blendSourceOver(baseColor, bgColor)
                    }
                    context.fillRect(backgroundRectForPainting, baseColor, .Copy)
                } else if !baseBgColorOnly && bgColor.isVisible() {
                    var operation = context.compositeOperation()
                    if shouldClearBackground {
                        // We're punching out the background when op is DestinationOut.
                        operation = op == .DestinationOut ? op : .Copy
                    }
                    context.fillRect(backgroundRectForPainting, bgColor, operation)
                } else if shouldClearBackground {
                    context.clearRect(backgroundRectForPainting)
                }
            }
        }

        // no progressive loading of the background image
        if !baseBgColorOnly && shouldPaintBackgroundImage {
            // Multiline inline boxes paint like the image was one long strip spanning lines. The backgroundImageStrip is this fictional rectangle.
            let imageRect = backgroundImageStrip.isEmpty() ? scrolledPaintRect : backgroundImageStrip
            let paintOffset = backgroundImageStrip.isEmpty() ? rect.location() : backgroundImageStrip.location()
            var geometry = calculateFillLayerImageGeometrySwift(
                renderer,
                paintInfo.paintContainer(),
                layer,
                zoom,
                paintOffset,
                imageRect,
                overrideOrigin,
                cachedLayerProps: layerProps
            )

            let clientForBackgroundImage: WebCore.RenderElement = backgroundObject ?? (renderer as WebCore.RenderElement)

            geometry.clip(WebCore.LayoutRect(pixelSnappedRect))
            // Clip the destination too so drawTiled() can skip tiling when one tile covers the visible area.
            if let clipRect = paddingOrContentClipRect {
                geometry.clip(WebCore.LayoutRect(WebCore.encloseRectToDevicePixels(clipRect, snappingScaleFactor)))
            }
            let isFirstLine = inlineBoxIterator.hasValue && inlineBoxIterator.isFirstLine
            if !geometry.destinationRect.isEmpty() && layer.canDrawAtSize(clientForBackgroundImage, geometry.tileSize) {
                // image-orientation does not apply to mask images (https://drafts.csswg.org/css-images-3/#propdef-image-orientation).
                // Inflate to cover the layer's subpixel offset, which paintOffset includes but m_paintInfo.rect doesn't.
                var dirtyRect = paintInfo.rect()
                dirtyRect.inflate(WebCore.LayoutUnit(Int32(1)))
                // Clip only drawing to the dirty rect, since paint timing and AX color inversion need the full destination.
                var dirtyGeometry = geometry
                dirtyGeometry.clip(
                    WebCore.LayoutRect(
                        WebCore.encloseRectToDevicePixels(
                            WebCore.intersection(geometry.destinationRect, dirtyRect),
                            snappingScaleFactor
                        )
                    )
                )

                let compositeForDraw =
                    op == .SourceOver
                    ? (isLast ? layerProps.compositeForPaintingLast : layerProps.compositeForPaintingNormal)
                    : op
                let drawResult = layer.drawTiledImage(
                    context,
                    renderer,
                    clientForBackgroundImage,
                    paintInfo,
                    geometry.destinationRect,
                    geometry.tileSize,
                    geometry.tileSizeWithoutPixelSnapping,
                    dirtyGeometry.destinationRect,
                    dirtyGeometry.relativePhase(),
                    dirtyGeometry.tileSize,
                    dirtyGeometry.spaceSize,
                    compositeForDraw,
                    layerBlendMode,
                    isFirstLine
                )

                if drawResult == .DidRequestDecoding {
                    assert(layerProps.hasCachedImage)
                    layer.updateAsyncDecodingClient(renderer, true)
                }

                if drawResult != .DidNothing && !context.paintingDisabled() {
                    if let element = renderer.element() {
                        element.setHasEverPaintedImages(true)
                    }

                    layer.notifyDidPaintImageIfComplete(renderer, geometry.destinationRect)
                }
            }
        }
    }

    // MARK: - Rounded Inner Rect Clipping

    private static func clipRoundedInnerRectSwift(
        _ context: WebCore.LentGraphicsContext,
        _ clipRect: WebCore.FloatRoundedRect
    ) {
        if !clipRect.isRenderable() {
            var adjustedClipRect = clipRect
            adjustedClipRect.adjustRadii()
            context.clipRoundedRect(adjustedClipRect)
            return
        }

        context.clipRoundedRect(clipRect)
    }

    // MARK: - Fill Layer Image Geometry

    private static func calculateFillLayerImageGeometrySwift(
        _ renderer: WebCore.RenderBoxModelObject,
        _ paintContainer: WebCore.RenderLayerModelObject?,
        _ fillLayer: WebCore.FillLayerView,
        _ zoom: WebCore.Style.ZoomFactor,
        _ paintOffset: WebCore.LayoutPoint,
        _ borderBoxRect: WebCore.LayoutRect,
        _ overrideOrigin: WebCore.Paint.BackgroundPainter.OptionalFillBox,
        cachedLayerProps: WebCore.FillLayerProperties? = nil
    ) -> WebCore.Paint.BackgroundImageGeometry {
        let obj = renderer as WebCore.RenderObject
        let view = obj.view()

        var left = WebCore.LayoutUnit()
        var top = WebCore.LayoutUnit()
        var positioningAreaSize = WebCore.LayoutSize()

        // Determine the background positioning area and set destination rect to the background painting area.
        // Destination rect will be adjusted later if the background is non-repeating.
        let layerProps = cachedLayerProps ?? fillLayer.properties(renderer, false)
        let enclosingLayer = obj.enclosingLayer()
        let isTransformed = obj.isTransformed() || (enclosingLayer?.hasTransformedAncestor() ?? false)
        let fixedAttachment = layerProps.attachment == .FixedBackground && !isTransformed

        var destinationRect = borderBoxRect
        let snappingScaleFactor = obj.document().pixelSnappingScaleFactor()

        if !fixedAttachment {
            var right = WebCore.LayoutUnit()
            var bottom = WebCore.LayoutUnit()
            // Scroll and Local.
            let fillLayerOrigin = overrideOrigin.value ?? layerProps.origin
            if fillLayerOrigin != .BorderBox {
                left = renderer.borderLeft()
                right = renderer.borderRight()
                top = renderer.borderTop()
                bottom = renderer.borderBottom()
                if fillLayerOrigin == .ContentBox {
                    left = left + renderer.paddingLeft()
                    right = right + renderer.paddingRight()
                    top = top + renderer.paddingTop()
                    bottom = bottom + renderer.paddingBottom()
                }
            }

            // The background of the box generated by the root element covers the entire canvas including
            // its margins. Since those were added in already, we have to factor them out when computing
            // the background positioning area.
            if obj.isDocumentElementRenderer(), let renderBox = obj.asRenderBox() {
                positioningAreaSize = renderBox.borderBoxSize() - WebCore.LayoutSize(left + right, top + bottom)
                positioningAreaSize = WebCore.LayoutSize(
                    WebCore.snapSizeToDevicePixel(positioningAreaSize, WebCore.LayoutPoint(), snappingScaleFactor)
                )
                if obj.writingMode().isBlockFlipped() {
                    let physicalRootBorderBox = view.blockStartRelativeToPhysicalLayoutRectSwift(renderBox.borderBoxRectInContainer())
                    left = left + (physicalRootBorderBox.x() - borderBoxRect.x())
                    top = top + (physicalRootBorderBox.y() - borderBoxRect.y())
                }
                let frameView = view.frameView()
                if frameView.hasExtendedBackgroundRectForPainting() {
                    let extendedBackgroundRect = frameView.extendedBackgroundRectForPainting()
                    left = left + (renderer.marginLeft() - extendedBackgroundRect.x())
                    top = top + (renderer.marginTop() - extendedBackgroundRect.y())
                }
            } else {
                positioningAreaSize = borderBoxRect.size() - WebCore.LayoutSize(left + right, top + bottom)
                positioningAreaSize = WebCore.LayoutSize(
                    WebCore.snapRectToDevicePixels(WebCore.LayoutRect(paintOffset, positioningAreaSize), snappingScaleFactor).size()
                )
            }
        } else {
            var viewportRect = WebCore.LayoutRect()
            var obscuredContentInsets = WebCore.FloatBoxExtent()

            if obj.settings().fixedBackgroundsPaintRelativeToDocument() {
                viewportRect = WebCore.LayoutRect(view.unscaledDocumentRect())
            } else {
                let frameView = view.frameView()
                let useFixedLayout = frameView.useFixedLayout() && !frameView.fixedLayoutSize().isEmpty()

                if useFixedLayout {
                    // Use the fixedLayoutSize() when useFixedLayout() because the rendering will scale
                    // down the frameView to to fit in the current viewport.
                    viewportRect.setSize(WebCore.LayoutSize(frameView.fixedLayoutSize()))
                } else {
                    viewportRect.setSize(WebCore.LayoutSize(frameView.sizeForVisibleContent()))
                }

                if renderer.fixedBackgroundPaintsInLocalCoordinates() {
                    if !useFixedLayout {
                        // Shifting location by the content insets is needed for layout tests which expect
                        // layout to be shifted when calling window.internals.setObscuredContentInsets().
                        obscuredContentInsets = frameView.obscuredContentInsets(.WebCoreInset)
                        viewportRect.setLocation(
                            WebCore.LayoutPoint(
                                WebCore.LayoutUnit(Double(-obscuredContentInsets.valueAt(.Left))),
                                WebCore.LayoutUnit(Double(-obscuredContentInsets.valueAt(.Top)))
                            )
                        )
                    }
                } else if useFixedLayout || frameView.frameScaleFactor() != 1 {
                    // scrollPositionForFixedPosition() is adjusted for page scale and it does not include
                    // insets so do not add it to the calculation below.
                    viewportRect.setLocation(frameView.scrollPositionForFixedPosition())
                } else {
                    // documentScrollPositionRelativeToViewOrigin() is already adjusted for content insets
                    // so we need to account for that in calculating the phase size
                    obscuredContentInsets = frameView.obscuredContentInsets(.WebCoreInset)
                    viewportRect.setLocation(WebCore.LayoutPoint(frameView.documentScrollPositionRelativeToViewOrigin()))
                }

                left = WebCore.LayoutUnit(Double(left.toFloat() + obscuredContentInsets.valueAt(.Left)))
                top = WebCore.LayoutUnit(Double(top.toFloat() + obscuredContentInsets.valueAt(.Top)))
            }

            if let paintContainer {
                let containerOrigin = paintContainer.localToAbsoluteForSwift()
                viewportRect.moveBy(
                    WebCore.LayoutPoint(
                        WebCore.LayoutUnit(Double(-containerOrigin.x())),
                        WebCore.LayoutUnit(Double(-containerOrigin.y()))
                    )
                )
            }

            destinationRect = viewportRect
            positioningAreaSize = destinationRect.size()
            positioningAreaSize.setWidth(
                WebCore.LayoutUnit(Double(positioningAreaSize.width().toFloat() - obscuredContentInsets.valueAt(.Left)))
            )
            positioningAreaSize.setHeight(
                WebCore.LayoutUnit(Double(positioningAreaSize.height().toFloat() - obscuredContentInsets.valueAt(.Top)))
            )
            positioningAreaSize = WebCore.LayoutSize(
                WebCore.snapRectToDevicePixels(
                    WebCore.LayoutRect(destinationRect.location(), positioningAreaSize),
                    snappingScaleFactor
                )
                .size()
            )
        }

        var tileSize = calculateFillTileSizeSwift(renderer, fillLayer, layerProps, zoom, positioningAreaSize)

        var backgroundRepeatX = layerProps.repeatX
        var backgroundRepeatY = layerProps.repeatY
        let availableWidth = positioningAreaSize.width() - tileSize.width()
        let availableHeight = positioningAreaSize.height() - tileSize.height()

        let zero = WebCore.LayoutUnit()
        var spaceSize = WebCore.LayoutSize()
        var phase = WebCore.LayoutSize()

        let evaluatedPosition = fillLayer.evaluatePosition(WebCore.LayoutSize(availableWidth, availableHeight), zoom)
        var computedXPosition = evaluatedPosition.x()
        let hasSpecifiedWidth = layerProps.sizeKind == .LengthSize && !layerProps.sizeWidthIsAuto
        let hasSpecifiedHeight = layerProps.sizeKind == .LengthSize && !layerProps.sizeHeightIsAuto
        if backgroundRepeatX == .Round && positioningAreaSize.width().rawValue() > 0 && tileSize.width().rawValue() > 0 {
            let numTiles = max(Int32(1), WebCore.roundToInt(positioningAreaSize.width() / tileSize.width()))
            if !hasSpecifiedHeight && backgroundRepeatY != .Round {
                tileSize.setHeight(
                    tileSize.height() * positioningAreaSize.width()
                        / (WebCore.LayoutUnit(numTiles) * tileSize.width())
                )
            }

            tileSize.setWidth(positioningAreaSize.width() / WebCore.LayoutUnit(numTiles))
            phase.setWidth(phaseForRepeat(computedXPosition + left, tileSize.width()))
        }

        var computedYPosition = evaluatedPosition.y()
        if backgroundRepeatY == .Round && positioningAreaSize.height().rawValue() > 0 && tileSize.height().rawValue() > 0 {
            let numTiles = max(Int32(1), WebCore.roundToInt(positioningAreaSize.height() / tileSize.height()))
            if !hasSpecifiedWidth && backgroundRepeatX != .Round {
                tileSize.setWidth(
                    tileSize.width() * positioningAreaSize.height()
                        / (WebCore.LayoutUnit(numTiles) * tileSize.height())
                )
            }

            tileSize.setHeight(positioningAreaSize.height() / WebCore.LayoutUnit(numTiles))
            phase.setHeight(phaseForRepeat(computedYPosition + top, tileSize.height()))
        }

        if backgroundRepeatX == .Repeat {
            phase.setWidth(phaseForRepeat(computedXPosition + left, tileSize.width()))
            spaceSize.setWidth(zero)
        } else if backgroundRepeatX == .Space && tileSize.width().rawValue() > 0 {
            if let space = getSpace(positioningAreaSize.width(), tileSize.width()) {
                let actualWidth = tileSize.width() + space
                computedXPosition = zero
                spaceSize.setWidth(space)
                spaceSize.setHeight(zero)
                phase.setWidth(phaseForRepeat(computedXPosition + left, actualWidth))
            } else {
                backgroundRepeatX = .NoRepeat
            }
        }

        if backgroundRepeatX == .NoRepeat {
            var xOffset = left + computedXPosition
            if xOffset.rawValue() > 0 {
                destinationRect.move(xOffset, zero)
            }
            xOffset = minLayoutUnit(xOffset, zero)
            phase.setWidth(zero - xOffset)
            destinationRect.setWidth(tileSize.width() + xOffset)
            spaceSize.setWidth(zero)
        }

        if backgroundRepeatY == .Repeat {
            phase.setHeight(phaseForRepeat(computedYPosition + top, tileSize.height()))
            spaceSize.setHeight(zero)
        } else if backgroundRepeatY == .Space && tileSize.height().rawValue() > 0 {
            if let space = getSpace(positioningAreaSize.height(), tileSize.height()) {
                let actualHeight = tileSize.height() + space
                computedYPosition = zero
                spaceSize.setHeight(space)
                phase.setHeight(phaseForRepeat(computedYPosition + top, actualHeight))
            } else {
                backgroundRepeatY = .NoRepeat
            }
        }

        if backgroundRepeatY == .NoRepeat {
            var yOffset = top + computedYPosition
            if yOffset.rawValue() > 0 {
                destinationRect.move(zero, yOffset)
            }
            yOffset = minLayoutUnit(yOffset, zero)
            phase.setHeight(zero - yOffset)
            destinationRect.setHeight(tileSize.height() + yOffset)
            spaceSize.setHeight(zero)
        }

        if fixedAttachment {
            let attachmentPoint = borderBoxRect.location()
            phase.expand(
                maxLayoutUnit(attachmentPoint.x() - destinationRect.x(), zero),
                maxLayoutUnit(attachmentPoint.y() - destinationRect.y(), zero)
            )
        }

        destinationRect.intersect(borderBoxRect)

        let tileSizeWithoutPixelSnapping = tileSize
        pixelSnapBackgroundImageGeometryForPainting(&destinationRect, &tileSize, &phase, &spaceSize, snappingScaleFactor)

        return WebCore.Paint.BackgroundImageGeometry(
            destinationRect,
            tileSizeWithoutPixelSnapping,
            tileSize,
            phase,
            spaceSize,
            fixedAttachment
        )
    }

    // MARK: - Fill Tile Size

    private static func calculateFillTileSizeSwift(
        _ renderer: WebCore.RenderBoxModelObject,
        _ fillLayer: WebCore.FillLayerView,
        _ layerProps: WebCore.FillLayerProperties,
        _ zoom: WebCore.Style.ZoomFactor,
        _ positioningAreaSize: WebCore.LayoutSize
    ) -> WebCore.LayoutSize {
        let devicePixelSize = WebCore.LayoutUnit(1.0 / Double((renderer as WebCore.RenderObject).document().deviceScaleFactor()))
        let hasImage = layerProps.hasStyleImage
        let sizeKind = layerProps.sizeKind
        let needsImageMetrics =
            hasImage && !(sizeKind == .LengthSize && !layerProps.sizeWidthIsAuto && !layerProps.sizeHeightIsAuto)

        let imageMetrics = needsImageMetrics ? fillLayer.imageMetrics(renderer, positioningAreaSize) : nil
        let imageIntrinsicSize: WebCore.LayoutSize
        if let metrics = imageMetrics {
            var intrinsic = metrics.intrinsicDimensions
            let inverseResolution = Float(1.0 / layerProps.imageResolutionValue)
            intrinsic.scale(inverseResolution, inverseResolution)
            imageIntrinsicSize = intrinsic
        } else {
            imageIntrinsicSize = positioningAreaSize
        }

        switch sizeKind {
        case .Cover, .Contain:
            let isContain = sizeKind == .Contain
            func resolveKeywordSize(_ aspectRatio: WebCore.FloatSize) -> WebCore.LayoutSize {
                let tileSize = fillLayer.resolveKeywordTileSize(positioningAreaSize, aspectRatio, isContain)
                if tileSize.isEmpty() {
                    return WebCore.LayoutSize()
                }
                return tileSize.expandedTo(WebCore.LayoutSize(devicePixelSize, devicePixelSize))
            }

            if let metrics = imageMetrics {
                guard let naturalAspectRatio = metrics.naturalAspectRatio.value else {
                    return positioningAreaSize
                }
                if imageIntrinsicSize.isEmpty() {
                    return resolveKeywordSize(naturalAspectRatio)
                }
            } else if imageIntrinsicSize.isEmpty() {
                return WebCore.LayoutSize()
            }

            return resolveKeywordSize(
                WebCore.FloatSize(imageIntrinsicSize.width().toFloat(), imageIntrinsicSize.height().toFloat())
            )

        case .LengthSize:
            let zero = WebCore.LayoutUnit()
            var tileSize = positioningAreaSize

            let widthIsAuto = layerProps.sizeWidthIsAuto
            let heightIsAuto = layerProps.sizeHeightIsAuto

            let specifiedSize = fillLayer.evaluateSpecifiedSize(positioningAreaSize, zoom)
            if let resolvedWidth = specifiedSize.width.value {
                // Non-zero resolved value should always produce some content.
                tileSize.setWidth(resolvedWidth.rawValue() == 0 ? zero : maxLayoutUnit(devicePixelSize, resolvedWidth))
            }

            if let resolvedHeight = specifiedSize.height.value {
                // Non-zero resolved value should always produce some content.
                tileSize.setHeight(resolvedHeight.rawValue() == 0 ? zero : maxLayoutUnit(devicePixelSize, resolvedHeight))
            }

            // If one of the values is auto we have to use the appropriate
            // scale to maintain our aspect ratio.
            let hasNaturalAspectRatio = imageMetrics?.naturalAspectRatio.value != nil
            if widthIsAuto && !heightIsAuto {
                if hasNaturalAspectRatio && imageIntrinsicSize.height().rawValue() != 0 {
                    tileSize.setWidth(imageIntrinsicSize.width() * tileSize.height() / imageIntrinsicSize.height())
                } else {
                    tileSize.setWidth(imageIntrinsicSize.width())
                }
            } else if !widthIsAuto && heightIsAuto {
                if hasNaturalAspectRatio && imageIntrinsicSize.width().rawValue() != 0 {
                    tileSize.setHeight(imageIntrinsicSize.height() * tileSize.width() / imageIntrinsicSize.width())
                } else {
                    tileSize.setHeight(imageIntrinsicSize.height())
                }
            } else if widthIsAuto && heightIsAuto {
                // If both width and height are auto, use the image's intrinsic size.
                tileSize = imageIntrinsicSize
            }

            tileSize.clampNegativeToZero()
            return tileSize

        @unknown default:
            assertionFailure()
            return WebCore.LayoutSize()
        }
    }

    // MARK: - Box Shadow Painting

    private static func paintOutsetBoxShadow(
        _ paintRect: WebCore.LayoutRect,
        _ borderShape: WebCore.BorderShape,
        _ closedEdges: WebCore.BorderShape.BoolEdges,
        _ paintInfo: WebCore.ConstPaintInfoView,
        _ context: WebCore.LentGraphicsContext,
        _ snappingScaleFactor: Float,
        _ hasBorderRadius: Bool,
        _ hasOpaqueBackground: Bool,
        _ shadow: WebCore.Paint.BackgroundPainter.ResolvedBoxShadow
    ) {
        let zero = WebCore.LayoutUnit()
        let two = WebCore.LayoutUnit(Int32(2))
        let one = WebCore.LayoutUnit(Int32(1))

        var shadowShape: WebCore.BorderShape
        if shadow.spread.rawValue() == 0 {
            shadowShape = borderShape
        } else {
            var spreadRect = paintRect
            if shadow.spread.rawValue() < 0 {
                let inflateX = maxLayoutUnit(shadow.spread, (zero - paintRect.width()) / two)
                let inflateY = maxLayoutUnit(shadow.spread, (zero - paintRect.height()) / two)
                spreadRect.inflate(WebCore.LayoutSize(inflateX, inflateY))
            } else {
                spreadRect.inflate(shadow.spread)
            }
            shadowShape = WebCore.Paint.BackgroundPainter.activeUsedStyleShapeForOffsetRect(
                paintRect,
                spreadRect,
                WebCore.BorderShape.LayoutUnitEdges(zero, zero, zero, zero),
                closedEdges
            )
        }

        if shadowShape.isEmpty() {
            return
        }

        // If the box is opaque, it is unnecessary to clip it out. However, doing so saves time
        // when painting the shadow. On the other hand, it introduces subpixel gaps along the
        // corners. Those are avoided by insetting the clipping path by one pixel.
        var adjustedBorderShape = borderShape
        if shouldInflateBorderRectForShadow(hasOpaqueBackground, context) {
            adjustedBorderShape.inflate(zero - one)
        }

        var shadowRect = paintRect
        shadowRect.inflate(shadow.paintingExtent + shadow.spread)
        shadowRect.move(shadow.offset)

        if !closedEdges.leftVal {
            shadowRect.shiftXEdgeTo(paintRect.x())
        }
        if !closedEdges.topVal {
            shadowRect.shiftYEdgeTo(paintRect.y())
        }
        if !closedEdges.rightVal {
            shadowRect.shiftMaxXEdgeTo(paintRect.maxX())
        }
        if !closedEdges.bottomVal {
            shadowRect.shiftMaxYEdgeTo(paintRect.maxY())
        }

        let pixelSnappedShadowRect = WebCore.snapRectToDevicePixels(shadowRect, snappingScaleFactor)

        context.save()
        defer { context.restore() }
        context.clip(pixelSnappedShadowRect)

        // Move the fill just outside the clip, adding at least 1 pixel of separation so that the fill does not
        // bleed in (due to antialiasing) if the context is transformed.
        let xOffset =
            paintRect.width() + maxLayoutUnit(zero, shadow.offset.width()) + shadow.paintingExtent
            + two * shadow.spread + one
        let extraOffset = WebCore.LayoutSize(WebCore.LayoutUnit(xOffset.ceil()), zero)
        let adjustedShadowOffset = shadow.offset - extraOffset
        shadowShape.move(extraOffset)

        let pixelSnappedFillRect = shadowShape.snappedOuterRect(snappingScaleFactor)

        let shadowRectOrigin = shadowShape.borderRect().location() + adjustedShadowOffset
        let snappedShadowOrigin = WebCore.FloatPoint(
            WebCore.roundToDevicePixel(shadowRectOrigin.x(), snappingScaleFactor, false),
            WebCore.roundToDevicePixel(shadowRectOrigin.y(), snappingScaleFactor, false)
        )
        let snappedShadowOffset = snappedShadowOrigin - pixelSnappedFillRect.location()

        context.setDropShadow(
            WebCore.GraphicsDropShadow(
                offset: snappedShadowOffset,
                radius: shadow.blurRadius,
                color: shadow.color,
                radiusMode: shadow.isWebkitBoxShadow ? .Legacy : .Default,
                opacity: 1
            )
        )

        WebCore.Paint.BackgroundPainter.clipBorderShape(adjustedBorderShape, context, snappingScaleFactor, .OutOuter)

        let black = WebCore.makeSRGBAColor(0, 0, 0, 255)
        if hasBorderRadius {
            var influenceShape = WebCore.Paint.BackgroundPainter.activeUsedStyleShapeForBorderRect(
                shadowRect,
                WebCore.BorderShape.BoolEdges(true, true, true, true)
            )
            var influenceRadii = influenceShape.radii()
            influenceRadii.expand(two * shadow.paintingExtent + shadow.spread)
            influenceShape.setRadii(influenceRadii)

            if !shadowShape.requiresPathBasedRendering() && !shadowShape.hasNonRoundCornerShape()
                && influenceShape.outerShapeContains(paintInfo.rect())
            {
                context.fillRect(shadowShape.snappedOuterRect(snappingScaleFactor), black)
            } else {
                WebCore.Paint.BackgroundPainter.fillBorderShape(shadowShape, context, black, snappingScaleFactor, false)
            }
        } else {
            context.fillRect(pixelSnappedFillRect, black)
        }
    }

    private static func paintInsetBoxShadow(
        _ paintRect: WebCore.LayoutRect,
        _ borderShape: WebCore.BorderShape,
        _ closedEdges: WebCore.BorderShape.BoolEdges,
        _ context: WebCore.LentGraphicsContext,
        _ snappingScaleFactor: Float,
        _ shadow: WebCore.Paint.BackgroundPainter.ResolvedBoxShadow
    ) {
        // Inset shadow.
        let zero = WebCore.LayoutUnit()
        let two = WebCore.LayoutUnit(Int32(2))
        let one = WebCore.LayoutUnit(Int32(1))

        let existingWidths = borderShape.borderWidths()
        let borderWidthsWithSpread = WebCore.BorderShape.LayoutUnitEdges(
            existingWidths.topVal + shadow.spread,
            existingWidths.rightVal + shadow.spread,
            existingWidths.bottomVal + shadow.spread,
            existingWidths.leftVal + shadow.spread
        )

        var outerRectExpandedToObscureOpenEdges = paintRect
        let shadowInfluence = shadow.paintingExtent + shadow.spread

        if !closedEdges.leftVal {
            outerRectExpandedToObscureOpenEdges.shiftXEdgeBy(zero - (maxLayoutUnit(shadow.offset.width(), zero) + shadowInfluence))
        }
        if !closedEdges.topVal {
            outerRectExpandedToObscureOpenEdges.shiftYEdgeBy(zero - (maxLayoutUnit(shadow.offset.height(), zero) + shadowInfluence))
        }
        if !closedEdges.rightVal {
            outerRectExpandedToObscureOpenEdges.setWidth(
                outerRectExpandedToObscureOpenEdges.width() - minLayoutUnit(shadow.offset.width(), zero) + shadowInfluence
            )
        }
        if !closedEdges.bottomVal {
            outerRectExpandedToObscureOpenEdges.setHeight(
                outerRectExpandedToObscureOpenEdges.height() - minLayoutUnit(shadow.offset.height(), zero) + shadowInfluence
            )
        }

        var shapeForInnerHole = WebCore.BorderShape(
            outerRectExpandedToObscureOpenEdges,
            borderWidthsWithSpread,
            borderShape.radii(),
            borderShape.cornerCurvatures()
        )
        // The shadow is cast by everything outside the inner border-shape path.
        shapeForInnerHole.copyBorderShapeFrom(borderShape)
        if shapeForInnerHole.snappedInnerRect(snappingScaleFactor).isEmpty() {
            WebCore.Paint.BackgroundPainter.fillBorderShape(borderShape, context, shadow.color, snappingScaleFactor, true)
            return
        }

        let fillColor = shadow.color.opaqueColor()
        let shadowCastingRect = areaCastingShadowInHole(
            borderShape.innerEdgeRect(),
            shadow.paintingExtent,
            shadow.spread,
            shadow.offset
        )

        context.save()
        defer { context.restore() }

        WebCore.Paint.BackgroundPainter.clipBorderShape(borderShape, context, snappingScaleFactor, .Inner)

        let xOffset =
            two * paintRect.width() + maxLayoutUnit(zero, shadow.offset.width()) + shadow.paintingExtent
            - two * shadow.spread + one
        let extraOffset = WebCore.LayoutSize(WebCore.LayoutUnit(xOffset.ceil()), zero)

        context.translate(WebCore.FloatSize(extraOffset.width().toFloat(), extraOffset.height().toFloat()))
        let adjustedShadowOffset = shadow.offset - extraOffset

        let snappedShadowOffset = WebCore.roundSizeToDevicePixels(adjustedShadowOffset, snappingScaleFactor)
        context.setDropShadow(
            WebCore.GraphicsDropShadow(
                offset: snappedShadowOffset,
                radius: shadow.blurRadius,
                color: shadow.color,
                radiusMode: shadow.isWebkitBoxShadow ? .Legacy : .Default,
                opacity: 1
            )
        )

        WebCore.Paint.BackgroundPainter.fillRectWithInnerHoleShape(
            shapeForInnerHole,
            context,
            shadowCastingRect,
            fillColor,
            snappingScaleFactor
        )
    }

    private static func paintBoxShadowSwift(
        _ renderer: WebCore.RenderBoxModelObject,
        _ paintInfo: WebCore.ConstPaintInfoView,
        _ paintRect: WebCore.LayoutRect,
        _ shadowStyle: WebCore.Style.ShadowStyle,
        _ closedEdges: WebCore.BorderShape.BoolEdges
    ) {
        // FIXME: Deal with border-image. Would be great to use border-image as a mask.
        let context = paintInfo.context()
        let styleInfo = WebCore.Paint.BackgroundPainter.activeUsedStyleInfo(paintInfo.paintBehavior())
        if context.paintingDisabled() || styleInfo.boxShadowCount == 0 {
            return
        }

        var cachedBorderShape: WebCore.BorderShape?
        let hasBorderRadius = styleInfo.hasBorderRadiusOrBorderShape
        let snappingScaleFactor = (renderer as WebCore.RenderObject).document().pixelSnappingScaleFactor()
        let hasOpaqueBackground = styleInfo.hasOpaqueBackground

        for index in 0..<styleInfo.boxShadowCount {
            let shadow = WebCore.Paint.BackgroundPainter.activeUsedStyleResolvedBoxShadowAt(index)
            if shadow.shadowStyle != shadowStyle {
                continue
            }

            if shadow.offset.isZero() && shadow.blurRadius == 0 && shadow.spread.rawValue() == 0 {
                continue
            }

            let borderShape: WebCore.BorderShape
            if let existing = cachedBorderShape {
                borderShape = existing
            } else {
                let computed = WebCore.Paint.BackgroundPainter.activeUsedStyleShapeForBorderRect(paintRect, closedEdges)
                cachedBorderShape = computed
                borderShape = computed
            }

            if shadow.shadowStyle != .Inset {
                paintOutsetBoxShadow(
                    paintRect,
                    borderShape,
                    closedEdges,
                    paintInfo,
                    context,
                    snappingScaleFactor,
                    hasBorderRadius,
                    hasOpaqueBackground,
                    shadow
                )
            } else {
                paintInsetBoxShadow(
                    paintRect,
                    borderShape,
                    closedEdges,
                    context,
                    snappingScaleFactor,
                    shadow
                )
            }
        }
    }

    // MARK: - BackgroundPainter Implementation

    @cxx
    @implementation
    static func paintBackgroundImpl(
        _ renderer: WebCore.RenderBoxModelObject,
        _ paintInfo: WebCore.ConstPaintInfoView,
        _ overrideClip: WebCore.Paint.BackgroundPainter.OptionalFillBox,
        _ overrideOrigin: WebCore.Paint.BackgroundPainter.OptionalFillBox,
        _ paintRect: WebCore.LayoutRect,
        _ bleedAvoidance: WebCore.BleedAvoidance
    ) {
        paintBackgroundSwift(renderer, paintInfo, overrideClip, overrideOrigin, paintRect, bleedAvoidance)
    }

    @cxx
    @implementation
    static func paintsOwnBackgroundImpl(_ renderer: borrowing WebCore.RenderBoxModelObject) -> Bool {
        paintsOwnBackgroundSwift(copy renderer)
    }

    @cxx
    @implementation
    static func paintFillLayerSwiftImpl(
        _ renderer: WebCore.RenderBoxModelObject,
        _ paintInfo: WebCore.ConstPaintInfoView,
        _ overrideClip: WebCore.Paint.BackgroundPainter.OptionalFillBox,
        _ overrideOrigin: WebCore.Paint.BackgroundPainter.OptionalFillBox,
        _ color: WebCore.Color,
        _ layer: WebCore.FillLayerView,
        _ isLast: Bool,
        _ zoom: WebCore.Style.ZoomFactor,
        _ rect: WebCore.LayoutRect,
        _ bleedAvoidance: WebCore.BleedAvoidance,
        _ inlineBoxIterator: WebCore.Paint.BackgroundPainter.InlineBoxInfo,
        _ backgroundImageStrip: WebCore.LayoutRect,
        _ op: WebCore.CompositeOperator,
        _ backgroundObject: WebCore.RenderElement?,
        _ baseBgColorUsage: WebCore.Paint.BaseBackgroundColorUsage
    ) {
        paintFillLayerSwift(
            renderer,
            paintInfo,
            overrideClip,
            overrideOrigin,
            color,
            layer,
            isLast,
            zoom,
            rect,
            bleedAvoidance,
            inlineBoxIterator,
            backgroundImageStrip,
            op,
            backgroundObject,
            baseBgColorUsage
        )
    }

    @cxx
    @implementation
    static func clipRoundedInnerRectImpl(
        _ context: WebCore.LentGraphicsContext,
        _ clipRect: WebCore.FloatRoundedRect
    ) {
        clipRoundedInnerRectSwift(context, clipRect)
    }

    @cxx
    @implementation
    static func calculateFillLayerImageGeometrySwiftImpl(
        _ renderer: borrowing WebCore.RenderBoxModelObject,
        _ paintContainer: WebCore.RenderLayerModelObject?,
        _ fillLayer: WebCore.FillLayerView,
        _ zoom: WebCore.Style.ZoomFactor,
        _ paintOffset: WebCore.LayoutPoint,
        _ borderBoxRect: WebCore.LayoutRect,
        _ overrideOrigin: WebCore.Paint.BackgroundPainter.OptionalFillBox
    ) -> WebCore.Paint.BackgroundImageGeometry {
        calculateFillLayerImageGeometrySwift(
            copy renderer,
            paintContainer,
            fillLayer,
            zoom,
            paintOffset,
            borderBoxRect,
            overrideOrigin
        )
    }

    @cxx
    @implementation
    static func paintBoxShadowImpl(
        _ renderer: WebCore.RenderBoxModelObject,
        _ paintInfo: WebCore.ConstPaintInfoView,
        _ paintRect: WebCore.LayoutRect,
        _ shadowStyle: WebCore.Style.ShadowStyle,
        _ closedEdges: WebCore.BorderShape.BoolEdges
    ) {
        paintBoxShadowSwift(renderer, paintInfo, paintRect, shadowStyle, closedEdges)
    }

    @cxx
    @implementation
    static func boxShadowShouldBeAppliedToBackgroundImpl(
        _ renderer: borrowing WebCore.RenderBoxModelObject,
        _ paintOffset: WebCore.LayoutPoint,
        _ bleedAvoidance: WebCore.BleedAvoidance,
        _ inlineBox: WebCore.Paint.BackgroundPainter.InlineBoxInfo
    ) -> Bool {
        boxShadowShouldBeAppliedToBackgroundSwift(copy renderer, paintOffset, bleedAvoidance, inlineBox)
    }
}
