/*
 * Copyright (C) 2000 Lars Knoll (knoll@kde.org)
 *           (C) 2000 Antti Koivisto (koivisto@kde.org)
 *           (C) 2000 Dirk Mueller (mueller@kde.org)
 * Copyright (C) 2003-2017 Apple Inc. All rights reserved.
 * Copyright (C) 2025 Samuel Weinig <sam@webkit.org>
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

#include "LayoutRect.h"
#include "LayoutSize.h"
#include "NinePieceGeometry.h"
#include "RectEdges.h"
#include <wtf/Forward.h>
#include <wtf/SwiftBridging.h>

namespace WebCore {

class GraphicsContext;
class LayoutRect;
class LayoutSize;
class RenderElement;

enum class CompositeOperator : uint8_t;

struct ImageDrawDescriptor;

class UsedStyle;

namespace Style {
class ComputedStyle;
struct BorderImage;
struct MaskBorder;
}

namespace Paint {

class NinePieceImagePainter {
public:
    struct NinePieceImageSpec {
        RectEdges<LayoutUnit> destinationSlices;
        RectEdges<LayoutUnit> sourceSlices;
        NinePieceImageRule horizontalRule { NinePieceImageRule::Stretch };
        NinePieceImageRule verticalRule { NinePieceImageRule::Stretch };
        bool hasFill { false };
    };

    static void paint(const Style::BorderImage&, GraphicsContext&, const RenderElement&, const UsedStyle&, const LayoutRect& destination, const LayoutSize& source, float deviceScaleFactor, const ImageDrawDescriptor&);
    static void paint(const Style::MaskBorder&, GraphicsContext&, const RenderElement&, const UsedStyle&, const LayoutRect& destination, const LayoutSize& source, float deviceScaleFactor, const ImageDrawDescriptor&);

private:
    // FIXME: Remove setPiece once Swift C++ interop supports EnumeratedArray subscripting directly.
    static void setPiece(NinePieceGeometry& geometry, ImagePiece piece, FloatRect destinationRect, FloatRect sourceRect, FloatSize tileScale)
    {
        geometry.destinationRects[piece] = destinationRect;
        geometry.sourceRects[piece] = sourceRect;
        geometry.tileScales[piece] = tileScale;
    }

    template<typename T>
    SWIFT_UNAVAILABLE_IN_SWIFT static void paintImpl(const T&, GraphicsContext&, const RenderElement&, const UsedStyle&, const LayoutRect& destination, const LayoutSize& source, float deviceScaleFactor, ImageDrawDescriptor);

    static NinePieceGeometry computeNinePieceGeometryImpl(NinePieceImageSpec, LayoutRect destination, LayoutSize source, float deviceScaleFactor);
} SWIFT_PRIVATE_FILEID("WebCore/NinePieceImagePainter.swift");

} // namespace Paint
} // namespace WebCore
