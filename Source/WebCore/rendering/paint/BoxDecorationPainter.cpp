/*
 * Copyright (C) 1997 Martin Jones (mjones@kde.org)
 *           (C) 1997 Torben Weis (weis@kde.org)
 *           (C) 1998 Waldo Bastian (bastian@kde.org)
 *           (C) 1999 Lars Knoll (knoll@kde.org)
 *           (C) 1999 Antti Koivisto (koivisto@kde.org)
 *           (C) 2005 Allan Sandfeld Jensen (kde@carewolf.com)
 * Copyright (C) 2005-2025 Samuel Weinig (sam@webkit.org)
 * Copyright (C) 2003-2026 Apple Inc. All rights reserved.
 * Copyright (C) 2014-2019 Google Inc. All rights reserved.
 * Copyright (C) 2006 Alexey Proskuryakov (ap@nypop.com)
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
#include "BoxDecorationPainter.h"

#include "BackgroundPainter.h"
#include "BorderPainter.h"
#include "BorderShape.h"
#include "GraphicsContext.h"
#include "InlineIteratorInlineBox.h"
#include "PaintInfo.h"
#include "RenderBoxInlines.h"
#include "RenderBoxModelObjectInlines.h"
#include "RenderElementInlines.h"
#include "RenderElementStyleInlines.h"
#include "RenderTable.h"
#include "RenderTableCell.h"
#include "RenderTheme.h"
#include "RenderView.h"
#include "StyleComputedStyle+GettersInlines.h"
#include "StyleImage.h"
#include "TablePainter.h"

namespace WebCore {
namespace Paint {

BoxDecorationPainter::BoxDecorationPainter(RenderBox& renderer, PaintInfo& paintInfo, const LayoutPoint& paintOffset)
    : m_renderer(renderer)
    , m_paintInfo(paintInfo)
    , m_paintOffset(paintOffset)
{
}

void BoxDecorationPainter::paintBoxDecorations()
{
    paintBoxDecorationsImpl(m_renderer.get(), PaintInfoView { m_paintInfo }, m_paintOffset);
}

BoxDecorationPainter::TableDecorationInfo BoxDecorationPainter::tableDecorationInfo(const RenderBox& renderer)
{
    if (CheckedPtr cell = dynamicDowncast<RenderTableCell>(renderer))
        return { cell->isHiddenEmptyCell(), cell->table()->collapseBorders() };
    return { false, downcast<RenderTable>(renderer).collapseBorders() };
}

LayoutRect BoxDecorationPainter::adjustedPaintRect(RenderBox& renderer, LayoutRect rect, bool applyTheme)
{
    renderer.adjustBorderBoxRectForPainting(rect);
    if (applyTheme)
        return renderer.theme().adjustedPaintRect(renderer, rect);
    return rect;
}

bool BoxDecorationPainter::themeMayNeedBleedAvoidance(const RenderBox& renderer)
{
    return renderer.theme().mayNeedBleedAvoidance(renderer.style());
}

bool BoxDecorationPainter::paintTheme(RenderBox& renderer, NOESCAPE PaintInfoView paintInfo, LayoutRect paintRect, ThemePaintKind kind)
{
    auto& theme = renderer.theme();
    if (kind == ThemePaintKind::Renderer) {
        if (RefPtr control = renderer.ensureControlPartForRenderer())
            return theme.paint(renderer, *control, *paintInfo, paintRect);
        return theme.paint(renderer, *paintInfo, paintRect);
    }
    if (kind == ThemePaintKind::Decorations) {
        if (RefPtr control = renderer.ensureControlPartForDecorations())
            theme.paint(renderer, *control, *paintInfo, paintRect);
        else
            theme.paintDecorations(renderer, *paintInfo, paintRect);
        return false;
    }
    if (RefPtr control = renderer.ensureControlPartForBorderOnly())
        return theme.paint(renderer, *control, *paintInfo, paintRect);
    return theme.paintBorderOnly(renderer, *paintInfo);
}

bool BoxDecorationPainter::rendererHasVisibleOpaqueUntransformedStyle(const RenderElement& renderer)
{
    CheckedRef style = renderer.style();
    return renderer.usedStyle().visibility() == UsedVisibility::Visible
        && style->opacity().isOpaque()
        && style->transform().isNone()
        && style->offsetPath().isNone();
}

BoxDecorationPainter::FirstBackgroundLayerInfo BoxDecorationPainter::firstBackgroundLayerInfo(const RenderBox& renderer)
{
    auto& topLayer = renderer.style().backgroundLayers().usedFirst();
    return {
        .attachment = topLayer.attachment(),
        .hasImage = topLayer.hasImage(),
        .hasOpaqueRepeatingRenderableImage = topLayer.hasOpaqueImage(renderer) && topLayer.hasRepeatXY() && topLayer.image().tryStyleImage()->canRender(&renderer),
    };
}

void BoxDecorationPainter::paintBoxShadow(RenderBox& renderer, NOESCAPE PaintInfoView paintInfo, LayoutRect rect, Style::ShadowStyle shadowStyle)
{
    BackgroundPainter { renderer, *paintInfo }.paintBoxShadow(rect, renderer.usedStyle(), shadowStyle);
}

void BoxDecorationPainter::paintBorder(const RenderBox& renderer, NOESCAPE PaintInfoView paintInfo, LayoutRect rect, BleedAvoidance bleedAvoidance)
{
    BorderPainter { renderer, *paintInfo }.paintBorder(rect, renderer.usedStyle(), bleedAvoidance);
}

void BoxDecorationPainter::paintTableBackgroundsBehindCell(RenderBox& renderer, NOESCAPE PaintInfoView paintInfo, LayoutPoint paintOffset)
{
    auto& cell = downcast<RenderTableCell>(renderer);
    TablePainter::paintBackgroundsBehindCell(cell, *paintInfo, paintOffset, cell, paintOffset);
}

} // namespace Paint
} // namespace WebCore
