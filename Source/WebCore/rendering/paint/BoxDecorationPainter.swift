// Copyright (C) 1997 Martin Jones (mjones@kde.org)
//           (C) 1997 Torben Weis (weis@kde.org)
//           (C) 1998 Waldo Bastian (bastian@kde.org)
//           (C) 1999 Lars Knoll (knoll@kde.org)
//           (C) 1999 Antti Koivisto (koivisto@kde.org)
//           (C) 2005 Allan Sandfeld Jensen (kde@carewolf.com)
// Copyright (C) 2005-2025 Samuel Weinig (sam@webkit.org)
// Copyright (C) 2003-2026 Apple Inc. All rights reserved.
// Copyright (C) 2014-2019 Google Inc. All rights reserved.
// Copyright (C) 2006 Alexey Proskuryakov (ap@nypop.com)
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

// MARK: - Private Helpers

private func toFloatRect(_ rect: WebCore.LayoutRect) -> WebCore.FloatRect {
    WebCore.FloatRect(rect.x().toFloat(), rect.y().toFloat(), rect.width().toFloat(), rect.height().toFloat())
}

extension WebCore.Paint.BoxDecorationPainter {
    private static func boxShadowShouldBeAppliedToBackgroundSwift(
        _ renderer: WebCore.RenderBox,
        _ paintOffset: WebCore.LayoutPoint,
        _ bleedAvoidance: WebCore.BleedAvoidance
    ) -> Bool {
        if !WebCore.Paint.BackgroundPainter.boxShadowShouldBeAppliedToBackgroundSwift(
            renderer,
            paintOffset,
            bleedAvoidance,
            WebCore.Paint.BackgroundPainter.InlineBoxInfo()
        ) {
            return false
        }
        if renderer.isRenderImage() {
            return !renderer.backgroundIsKnownToBeObscured(paintOffset)
        }
        return true
    }

    private static func paintBackgroundDirect(
        _ renderer: WebCore.RenderBox,
        _ paintInfo: WebCore.PaintInfoView,
        _ rect: WebCore.LayoutRect,
        _ bleedAvoidance: WebCore.BleedAvoidance
    ) {
        let overrideClip =
            renderer.isDocumentElementRenderer()
            ? WebCore.Paint.BackgroundPainter.OptionalFillBox(.NoClip)
            : WebCore.Paint.BackgroundPainter.OptionalFillBox()
        WebCore.Paint.BackgroundPainter.paintBackgroundSwift(
            renderer,
            paintInfo.asConst(),
            overrideClip,
            WebCore.Paint.BackgroundPainter.OptionalFillBox(),
            rect,
            bleedAvoidance
        )
    }

    private static func rendererObscuresBackground(_ rootElement: WebCore.RenderElement) -> Bool {
        if !WebCore.Paint.BoxDecorationPainter.rendererHasVisibleOpaqueUntransformedStyle(rootElement) {
            return false
        }

        if rootElement[.Style].hasBorderRadius() {
            return false
        }

        if rootElement.isComposited() {
            return false
        }

        if rootElement.hasClipPath() && rootElement.isRenderOrLegacyRenderSVGRoot() {
            return false
        }

        guard let rendererForBackground = rootElement.view().rendererForRootBackground() else {
            return false
        }

        let firstClip = rendererForBackground[.Style].backgroundFirstLayerClip()
        if firstClip == .Text || firstClip == .BorderAreaText {
            return false
        }

        return true
    }

    private static func backgroundHasOpaqueTopLayerSwift(_ renderer: WebCore.RenderBox) -> Bool {
        if renderer[.Style].backgroundFirstLayerClip() != .BorderBox {
            return false
        }

        let firstLayerInfo = WebCore.Paint.BoxDecorationPainter.firstBackgroundLayerInfo(renderer)

        // Clipped with local scrolling
        if renderer.hasNonVisibleOverflow() && firstLayerInfo.attachment == .LocalBackground {
            return false
        }

        if firstLayerInfo.hasOpaqueRepeatingRenderableImage {
            return true
        }

        // If there is only one layer and no image, check whether the background color is opaque.
        if renderer[.Style].backgroundLayersUsedLength() == 1 && !firstLayerInfo.hasImage {
            let bgColor = renderer[.Style].visitedDependentUsedBackgroundColorApplyingColorFilter(.init())
            if bgColor.isOpaque() {
                return true
            }
        }

        return false
    }

    private static func determineBleedAvoidanceSwift(
        _ renderer: WebCore.RenderBox,
        _ paintInfo: WebCore.PaintInfoView
    ) -> WebCore.BleedAvoidance {
        let context = paintInfo.context()
        if context.paintingDisabled() {
            return .None
        }

        if !renderer[.Style].hasBackground()
            || !renderer[.Style].borderHasBorder()
            || !renderer[.Style].hasBorderRadius()
            || renderer.borderImageIsLoadedAndCanBeRendered()
        {
            return .None
        }

        if !WebCore.Paint.BoxDecorationPainter.themeMayNeedBleedAvoidance(renderer) {
            return .None
        }

        let ctm = context.getCTM()
        var contextScaling = WebCore.FloatSize(Float(ctm.xScale()), Float(ctm.yScale()))

        // Because LayoutRoundedRect uses IntRect internally the inset applied by the
        // BleedAvoidance::ShrinkBackground strategy cannot be less than one integer
        // layout coordinate, even with subpixel layout enabled. To take that into
        // account, we clamp the contextScaling to 1.0 for the following test so
        // that borderObscuresBackgroundEdge can only return true if the border
        // widths are greater than 2 in both layout coordinates and screen
        // coordinates.
        // This precaution will become obsolete if LayoutRoundedRect is ever promoted to
        // a sub-pixel representation.
        if contextScaling.width() > 1 {
            contextScaling.setWidth(1)
        }
        if contextScaling.height() > 1 {
            contextScaling.setHeight(1)
        }

        if renderer.borderObscuresBackgroundEdge(contextScaling) {
            return .ShrinkBackground
        }

        if !renderer[.Style].hasUsedAppearance()
            && renderer.borderObscuresBackground()
            && backgroundHasOpaqueTopLayerSwift(renderer)
        {
            return .BackgroundOverBorder
        }

        return .UseTransparencyLayer
    }

    private static func paintViewBackgroundSwift(
        _ view: WebCore.RenderView,
        _ paintInfo: WebCore.PaintInfoView
    ) {
        // Check to see if we are enclosed by a layer that requires complex painting rules. If so, we cannot blit
        // when scrolling, and we need to use slow repaints. Examples of layers that require this are transparent layers,
        // layers with reflections, or transformed layers.
        // FIXME: This needs to be dynamic. We should be able to go back to blitting if we ever stop being inside
        // a transform, transparency layer, etc.
        let document = view.document()
        let frameView = view.frameView()
        var element = document.ownerElement()
        while let currentElement = element, let elementRenderer = currentElement.renderer() {
            if let layer = elementRenderer.enclosingLayer() {
                if layer.cannotBlitToWindow() {
                    frameView.setCannotBlitToWindow()
                    break
                }

                if let compositingLayer = layer.enclosingRepaintTargetLayer(WebCore.IncludeSelf),
                    let backing = compositingLayer.backing(),
                    !backing.paintsIntoWindow()
                {
                    frameView.setCannotBlitToWindow()
                    break
                }
            }
            element = currentElement.document().ownerElement()
        }

        if !view.shouldPaintBaseBackground() {
            return
        }

        if paintInfo.skipRootBackground() {
            return
        }

        var rootFillsViewport = false
        var rootObscuresBackground = false
        var shouldPropagateBackgroundPaintingToInitialContainingBlock = true
        if let rootRenderer = document.documentElement()?.renderer() {
            // The document element's renderer is currently forced to be a block, but may not always be.
            if let rootBox = rootRenderer.asRenderBox() {
                rootFillsViewport =
                    rootBox.x().rawValue() == 0
                    && rootBox.y().rawValue() == 0
                    && rootBox.borderBoxWidth().rawValue() >= view.borderBoxWidth().rawValue()
                    && rootBox.borderBoxHeight().rawValue() >= view.borderBoxHeight().rawValue()
            }
            rootObscuresBackground = rendererObscuresBackground(rootRenderer)
            shouldPropagateBackgroundPaintingToInitialContainingBlock = view.rendererForRootBackground() != nil
        }

        view.compositor().rootBackgroundColorOrTransparencyChanged()

        let pageScaleFactor: Float = document.page()?.pageScaleFactor() ?? 1

        // If painting will entirely fill the view, no need to fill the background.
        if rootFillsViewport
            && rootObscuresBackground
            && pageScaleFactor >= 1
            && view.rootElementShouldPaintBaseBackground()
        {
            return
        }

        // This code typically only executes if the root element's visibility has been set to hidden,
        // if there is a transform on the <html>, or if there is a page scale factor less than 1.
        // Only fill with a background color (typically white) if we're the root document,
        // since iframes/frames with no background in the child document should show the parent's background.
        // We use the base background color unless the backgroundShouldExtendBeyondPage setting is set,
        // in which case we use the document's background color.
        // FIXME: This needs to be dynamic. We should be able to go back to blitting if we ever stop being transparent.
        if frameView.isTransparent() {
            frameView.setCannotBlitToWindow() // The parent must show behind the child.
        } else {
            let documentBackgroundColor = frameView.documentBackgroundColor()
            let useDocumentBackgroundColor =
                shouldPropagateBackgroundPaintingToInitialContainingBlock
                && view.settings().backgroundShouldExtendBeyondPage()
                && documentBackgroundColor.isValid()
            let backgroundColor = useDocumentBackgroundColor ? documentBackgroundColor : frameView.baseBackgroundColor()
            let context = paintInfo.context()
            let paintRect = toFloatRect(paintInfo.rect())
            if backgroundColor.isVisible() {
                let previousOperator = context.compositeOperation()
                context.setCompositeOperation(.Copy)
                context.fillRect(paintRect, backgroundColor)
                context.setCompositeOperation(previousOperator)
            } else {
                context.clearRect(paintRect)
            }
        }
    }

    private static func paintTableDecorationsSwift(
        _ table: WebCore.RenderBox,
        _ paintInfo: WebCore.PaintInfoView,
        _ paintOffset: WebCore.LayoutPoint
    ) {
        let rect = WebCore.Paint.BoxDecorationPainter.adjustedPaintRect(
            table,
            WebCore.LayoutRect(paintOffset, table.borderBoxSize()),
            false
        )

        let bleedAvoidance = determineBleedAvoidanceSwift(table, paintInfo)
        if !boxShadowShouldBeAppliedToBackgroundSwift(table, rect.location(), bleedAvoidance) {
            WebCore.Paint.BoxDecorationPainter.paintBoxShadow(table, paintInfo, rect, .Normal)
        }

        let context = paintInfo.context()
        let useTransparencyLayer = bleedAvoidance == .UseTransparencyLayer
        if useTransparencyLayer {
            // To avoid the background color bleeding out behind the border, we'll render background and border
            // into a transparency layer, and then clip that in one go (which requires setting up the clip before
            // beginning the layer).
            context.save()
            WebCore.Paint.BackgroundPainter.clipBorderRectOuterShape(
                table,
                rect,
                context,
                table[.Style].deviceScaleFactor()
            )
            context.beginTransparencyLayer(1)
        }
        defer {
            if useTransparencyLayer {
                context.restore()
            }
        }

        paintBackgroundDirect(table, paintInfo, rect, bleedAvoidance)
        WebCore.Paint.BoxDecorationPainter.paintBoxShadow(table, paintInfo, rect, .Inset)

        if table[.Style].borderHasVisibleBorderDecoration()
            && !WebCore.Paint.BoxDecorationPainter.tableDecorationInfo(table).collapseBorders
        {
            WebCore.Paint.BoxDecorationPainter.paintBorder(table, paintInfo, rect, .None)
        }

        if useTransparencyLayer {
            context.endTransparencyLayer()
        }
    }

    private static func paintTableCellDecorationsSwift(
        _ cell: WebCore.RenderBox,
        _ paintInfo: WebCore.PaintInfoView,
        _ paintOffset: WebCore.LayoutPoint
    ) {
        let cellInfo = WebCore.Paint.BoxDecorationPainter.tableDecorationInfo(cell)
        if cellInfo.isHiddenEmptyCell {
            return
        }

        let paintRect = WebCore.Paint.BoxDecorationPainter.adjustedPaintRect(
            cell,
            WebCore.LayoutRect(paintOffset, cell.borderBoxSize()),
            false
        )

        WebCore.Paint.BoxDecorationPainter.paintBoxShadow(cell, paintInfo, paintRect, .Normal)

        // Paint our cell background.
        WebCore.Paint.BoxDecorationPainter.paintTableBackgroundsBehindCell(cell, paintInfo, paintOffset)

        // For collapsed borders, we expand from inner edge to outer edge for inset shadow painting.
        let collapseBorders = cellInfo.collapseBorders
        var insetShadowRect = paintRect
        if collapseBorders {
            let cellEdges = WebCore.BorderShape.LayoutUnitEdges(
                cell.borderTop(),
                cell.borderRight(),
                cell.borderBottom(),
                cell.borderLeft()
            )
            insetShadowRect.expand(cellEdges)
        }

        WebCore.Paint.BoxDecorationPainter.paintBoxShadow(cell, paintInfo, insetShadowRect, .Inset)

        if !cell[.Style].borderHasBorder() || collapseBorders {
            return
        }

        WebCore.Paint.BoxDecorationPainter.paintBorder(cell, paintInfo, paintRect, .None)
    }

    internal static func paintBoxDecorationsSwift(
        _ renderer: WebCore.RenderBox,
        _ paintInfo: WebCore.PaintInfoView,
        _ paintOffset: WebCore.LayoutPoint
    ) {
        if !paintInfo.shouldPaintWithinRoot(renderer) {
            return
        }

        if let view = renderer.asRenderView() {
            paintViewBackgroundSwift(view, paintInfo)
            return
        }
        if renderer.isRenderTable() {
            paintTableDecorationsSwift(renderer, paintInfo, paintOffset)
            return
        }
        if renderer.isRenderTableCell() {
            paintTableCellDecorationsSwift(renderer, paintInfo, paintOffset)
            return
        }

        var paintRect = renderer.borderBoxRect()
        paintRect.moveBy(paintOffset)
        paintRect = WebCore.Paint.BoxDecorationPainter.adjustedPaintRect(renderer, paintRect, true)

        let bleedAvoidance = determineBleedAvoidanceSwift(renderer, paintInfo)

        // FIXME: Should eventually give the theme control over whether the box shadow should paint, since controls could have
        // custom shadows of their own.
        if !boxShadowShouldBeAppliedToBackgroundSwift(renderer, paintRect.location(), bleedAvoidance) {
            WebCore.Paint.BoxDecorationPainter.paintBoxShadow(renderer, paintInfo, paintRect, .Normal)
        }

        let context = paintInfo.context()
        let useTransparencyLayer = bleedAvoidance == .UseTransparencyLayer
        if useTransparencyLayer {
            // To avoid the background color bleeding out behind the border, we'll render background and border
            // into a transparency layer, and then clip that in one go (which requires setting up the clip before
            // beginning the layer).
            context.save()
            WebCore.Paint.BackgroundPainter.clipBorderRectOuterShape(
                renderer,
                paintRect,
                context,
                renderer.document().pixelSnappingScaleFactor()
            )
            context.beginTransparencyLayer(1)
        }
        defer {
            if useTransparencyLayer {
                context.restore()
            }
        }

        let hasUsedAppearance = renderer[.Style].hasUsedAppearance()

        // If we have a native theme appearance, paint that before painting our background.
        // The theme will tell us whether or not we should also paint the CSS background.
        var borderOrBackgroundPaintingIsNeeded = true
        if hasUsedAppearance {
            borderOrBackgroundPaintingIsNeeded = WebCore.Paint.BoxDecorationPainter.paintTheme(renderer, paintInfo, paintRect, .Renderer)
        }

        if borderOrBackgroundPaintingIsNeeded {
            if bleedAvoidance == .BackgroundOverBorder {
                WebCore.Paint.BoxDecorationPainter.paintBorder(renderer, paintInfo, paintRect, bleedAvoidance)
            }

            paintBackgroundDirect(renderer, paintInfo, paintRect, bleedAvoidance)

            if hasUsedAppearance {
                _ = WebCore.Paint.BoxDecorationPainter.paintTheme(renderer, paintInfo, paintRect, .Decorations)
            }
        }

        WebCore.Paint.BoxDecorationPainter.paintBoxShadow(renderer, paintInfo, paintRect, .Inset)

        if bleedAvoidance != .BackgroundOverBorder {
            var paintCSSBorder = false

            if !hasUsedAppearance {
                paintCSSBorder = true
            } else if borderOrBackgroundPaintingIsNeeded {
                // The theme will tell us whether or not we should also paint the CSS border.
                paintCSSBorder = WebCore.Paint.BoxDecorationPainter.paintTheme(renderer, paintInfo, paintRect, .BorderOnly)
            }

            if paintCSSBorder
                && (renderer[.Style].borderHasVisibleBorderDecoration()
                    || renderer[.Style].hasBorderShape())
            {
                WebCore.Paint.BoxDecorationPainter.paintBorder(renderer, paintInfo, paintRect, bleedAvoidance)
            }
        }

        if useTransparencyLayer {
            context.endTransparencyLayer()
        }
    }

    // MARK: - BoxDecorationPainter Implementation

    @cxx
    @implementation
    static func paintBoxDecorationsImpl(
        _ renderer: WebCore.RenderBox,
        _ paintInfo: WebCore.PaintInfoView,
        _ paintOffset: WebCore.LayoutPoint
    ) {
        paintBoxDecorationsSwift(renderer, paintInfo, paintOffset)
    }
}
