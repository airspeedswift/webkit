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

#pragma once

#include "RenderBoxModelObject.h"
#include <wtf/SwiftBridging.h>

namespace WebCore {

class GraphicsContext;
class LentGraphicsContext;
class PaintInfoView;
class RenderBox;
class RenderTable;
class RenderTableCell;
class RenderView;
struct PaintInfo;

namespace Style {
enum class ShadowStyle : bool;
}

namespace Paint {

class BoxDecorationPainter {
public:
    SWIFT_UNAVAILABLE_IN_SWIFT BoxDecorationPainter(RenderBox&, PaintInfo&, const LayoutPoint& paintOffset);

    void paintBoxDecorations();

private:
    struct FirstBackgroundLayerInfo {
        FillAttachment attachment;
        bool hasImage;
        bool hasOpaqueRepeatingRenderableImage;
    };

    struct TableDecorationInfo {
        bool isHiddenEmptyCell;
        bool collapseBorders;
    };

    enum class ThemePaintKind : uint8_t {
        Renderer,
        Decorations,
        BorderOnly,
    };

    static void paintBoxDecorationsImpl(RenderBox&, NOESCAPE PaintInfoView, LayoutPoint);

    // FIXME: Remove these C++ style/table/theme helpers once RenderTable, RenderTableCell, RenderTheme, and Style::ComputedStyle are directly importable in Swift.
    static TableDecorationInfo tableDecorationInfo(const RenderBox&);
    static LayoutRect adjustedPaintRect(RenderBox&, LayoutRect, bool applyTheme);
    static bool themeMayNeedBleedAvoidance(const RenderBox&);
    static bool paintTheme(RenderBox&, NOESCAPE PaintInfoView, LayoutRect, ThemePaintKind);
    static bool rendererHasVisibleOpaqueUntransformedStyle(const RenderElement&);
    static FirstBackgroundLayerInfo firstBackgroundLayerInfo(const RenderBox&);
    static void paintBoxShadow(RenderBox&, NOESCAPE PaintInfoView, LayoutRect, Style::ShadowStyle);
    static void paintBorder(const RenderBox&, NOESCAPE PaintInfoView, LayoutRect, BleedAvoidance);
    static void paintTableBackgroundsBehindCell(RenderBox&, NOESCAPE PaintInfoView, LayoutPoint);

    SWIFT_UNAVAILABLE_IN_SWIFT const CheckedRef<RenderBox> m_renderer;
    SWIFT_UNAVAILABLE_IN_SWIFT PaintInfo& m_paintInfo;
    const LayoutPoint m_paintOffset;
} SWIFT_PRIVATE_FILEID("WebCore/BoxDecorationPainter.swift");

} // namespace Paint
} // namespace WebCore
