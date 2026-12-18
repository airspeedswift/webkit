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

#include "BorderShape.h"
#include "GraphicsTypes.h"
#include "RenderBoxModelObject.h"
#include "StyleShadow.h"
#include "StyleZoomPrimitives.h"
#include <wtf/SwiftBridging.h>

namespace WebCore {

class ConstPaintInfoView;
class FillLayerView;
class FloatRoundedRect;
class GraphicsContext;
class LentGraphicsContext;
class LocalFrameView;
class Path;
class RenderBox;
class RenderView;
class UsedStyle;
class WritingMode;
struct GraphicsDropShadow;

namespace Paint {

enum BaseBackgroundColorUsage {
    BaseBackgroundColorUse,
    BaseBackgroundColorOnly,
    BaseBackgroundColorSkip
};

struct BackgroundImageGeometry {
    NODELETE BackgroundImageGeometry(const LayoutRect& destinationRect, const LayoutSize& tileSizeWithoutPixelSnapping, const LayoutSize& tileSize, const LayoutSize& phase, const LayoutSize& spaceSize, bool fixedAttachment);

    LayoutSize relativePhase() const
    {
        LayoutSize relativePhase = phase;
        relativePhase += destinationRect.location() - destinationOrigin;
        return relativePhase;
    }

    void clip(const LayoutRect& clipRect) { destinationRect.intersect(clipRect); }

    LayoutRect destinationRect;
    LayoutPoint destinationOrigin;
    LayoutSize tileSizeWithoutPixelSnapping;
    LayoutSize tileSize;
    LayoutSize phase;
    LayoutSize spaceSize;
    bool hasNonLocalGeometry; // Has background-attachment: fixed. Implies that we can't always cheaply compute destRect.
};

template<typename Layer>
struct FillLayerToPaint {
    const Layer& layer;
    bool isLast;
    Style::ZoomFactor zoom;
};

class BackgroundPainter {
public:
    using OptionalFillBox = std::optional<FillBox>;

    enum class MaskingClipPaintKind : uint8_t {
        Text,
        BorderArea,
        BorderAreaText,
    };

    enum class BorderShapeClipKind : uint8_t {
        Outer,
        Inner,
        OutOuter,
    };

    struct BackgroundStyleInfo {
        FillBox lastLayerClip;
        FillAttachment lastLayerAttachment;
        bool hasSingleNonInsetZeroSpreadBoxShadow;
        bool lastLayerHasImage;
        bool firstLayerSizeIsEmpty;
        bool usesEconomyPrintColorAdjust;
    };

    struct ActiveUsedStyleInfo {
        size_t boxShadowCount;
        bool hasBorderRadiusOrBorderShape;
        bool hasOpaqueBackground;
    };

    struct InlineBoxInfo {
        bool hasValue { false };
        RectEdges<bool> closedEdges { true };
        bool isFirstLine { false };
        bool isRootInlineBox { false };
        bool hasAdjacentInlineBoxes { false };
        bool inlineRendererHasBorderRadius { false };
        bool lastBackgroundLayerCanRenderForInlineRenderer { false };
    };

    struct ResolvedBoxShadow {
        LayoutSize offset;
        LayoutUnit paintingExtent;
        LayoutUnit spread;
        float blurRadius { 0 };
        Color color;
        Style::ShadowStyle shadowStyle;
        bool isWebkitBoxShadow { false };
    };

    SWIFT_UNAVAILABLE_IN_SWIFT BackgroundPainter(RenderBoxModelObject&, const PaintInfo&);

    void setOverrideClip(FillBox overrideClip) { m_overrideClip = overrideClip; }
    void setOverrideOrigin(FillBox overrideOrigin) { m_overrideOrigin = overrideOrigin; }

    void paintBackground(const LayoutRect&, BleedAvoidance) const;

    void paintFillLayers(const Color&, const Style::BackgroundLayers&, Style::ZoomFactor, const LayoutRect&, BleedAvoidance, CompositeOperator, RenderElement* backgroundObject = nullptr) const;
    void paintFillLayer(const Color&, const FillLayerToPaint<Style::BackgroundLayer>&, const LayoutRect&, BleedAvoidance, const InlineIterator::InlineBoxIterator&, const LayoutRect& backgroundImageStrip = { }, CompositeOperator = CompositeOperator::SourceOver, RenderElement* backgroundObject = nullptr, BaseBackgroundColorUsage = BaseBackgroundColorUse) const;

    void paintFillLayers(const Color&, const Style::MaskLayers&, Style::ZoomFactor, const LayoutRect&, BleedAvoidance, CompositeOperator, RenderElement* backgroundObject = nullptr) const;
    void paintFillLayer(const Color&, const FillLayerToPaint<Style::MaskLayer>&, const LayoutRect&, BleedAvoidance, const InlineIterator::InlineBoxIterator&, const LayoutRect& backgroundImageStrip = { }, CompositeOperator = CompositeOperator::SourceOver, RenderElement* backgroundObject = nullptr, BaseBackgroundColorUsage = BaseBackgroundColorUse) const;

    void paintBoxShadow(const LayoutRect&, const UsedStyle&, Style::ShadowStyle, RectEdges<bool> closedEdges = { true, true, true, true }) const;

    static bool paintsOwnBackground(const RenderBoxModelObject&);
    static BackgroundImageGeometry calculateFillLayerImageGeometry(const RenderBoxModelObject&, const RenderLayerModelObject* paintContainer, const Style::BackgroundLayer&, Style::ZoomFactor, const LayoutPoint& paintOffset, const LayoutRect& borderBoxRect, std::optional<FillBox> overrideOrigin = std::nullopt);
    static BackgroundImageGeometry calculateFillLayerImageGeometry(const RenderBoxModelObject&, const RenderLayerModelObject* paintContainer, const Style::MaskLayer&, Style::ZoomFactor, const LayoutPoint& paintOffset, const LayoutRect& borderBoxRect, std::optional<FillBox> overrideOrigin = std::nullopt);
    static void clipRoundedInnerRect(GraphicsContext&, const FloatRoundedRect& clipRect);
    static bool boxShadowShouldBeAppliedToBackground(const RenderBoxModelObject&, const LayoutPoint& paintOffset, BleedAvoidance, const InlineIterator::InlineBoxIterator&);

private:
    template<typename LayerList> void paintFillLayersImpl(const Color&, const LayerList&, Style::ZoomFactor, const LayoutRect&, BleedAvoidance, CompositeOperator, RenderElement* backgroundObject = nullptr) const;
    template<typename Layer> void paintFillLayerImpl(const Color&, const FillLayerToPaint<Layer>&, const LayoutRect&, BleedAvoidance, const InlineIterator::InlineBoxIterator&, const LayoutRect& backgroundImageStrip = { }, CompositeOperator = CompositeOperator::SourceOver, RenderElement* backgroundObject = nullptr, BaseBackgroundColorUsage = BaseBackgroundColorUse) const;
    template<typename Layer> static BackgroundImageGeometry calculateFillLayerImageGeometryImpl(const RenderBoxModelObject&, const RenderLayerModelObject* paintContainer, const Layer&, Style::ZoomFactor, const LayoutPoint& paintOffset, const LayoutRect& borderBoxRect, std::optional<FillBox> overrideOrigin = std::nullopt);

    static void paintBackgroundImpl(RenderBoxModelObject&, NOESCAPE ConstPaintInfoView, OptionalFillBox, OptionalFillBox, LayoutRect, BleedAvoidance);
    static bool paintsOwnBackgroundImpl(const RenderBoxModelObject&);
    static void paintFillLayerSwiftImpl(RenderBoxModelObject&, NOESCAPE ConstPaintInfoView, OptionalFillBox, OptionalFillBox, Color, NOESCAPE FillLayerView, bool isLast, Style::ZoomFactor, LayoutRect, BleedAvoidance, InlineBoxInfo, LayoutRect backgroundImageStrip, CompositeOperator, RenderElement* backgroundObject, BaseBackgroundColorUsage);
    static void clipRoundedInnerRectImpl(NOESCAPE LentGraphicsContext, FloatRoundedRect);
    static BackgroundImageGeometry calculateFillLayerImageGeometrySwiftImpl(const RenderBoxModelObject&, const RenderLayerModelObject* paintContainer, NOESCAPE FillLayerView, Style::ZoomFactor, LayoutPoint paintOffset, LayoutRect borderBoxRect, OptionalFillBox overrideOrigin);
    static void paintBoxShadowImpl(RenderBoxModelObject&, NOESCAPE ConstPaintInfoView, LayoutRect, Style::ShadowStyle, BorderShape::BoolEdges);
    static bool boxShadowShouldBeAppliedToBackgroundImpl(const RenderBoxModelObject&, LayoutPoint, BleedAvoidance, InlineBoxInfo);

    // FIXME: Remove these C++ style/border/masking helpers once UsedStyle, Style::ComputedStyle, and BorderPainter callers are directly importable in Swift.
    static BackgroundStyleInfo backgroundStyleInfo(const RenderBoxModelObject&);
    static void paintBackgroundLayersForStyleOwner(RenderBoxModelObject&, NOESCAPE ConstPaintInfoView, OptionalFillBox, OptionalFillBox, Color, const RenderElement& styleOwner, LayoutRect, BleedAvoidance, CompositeOperator, RenderElement* backgroundObject);
    static std::optional<GraphicsDropShadow> firstNonInsetBoxShadowForBackground(const RenderBoxModelObject&);
    static BorderShape shapeForBorderRect(const RenderBoxModelObject&, LayoutRect, BorderShape::BoolEdges);
    static std::optional<Path> pathForBorderArea(const RenderBoxModelObject&, LayoutRect, float, BorderShape::BoolEdges);
    static void fillBorderShape(const BorderShape&, NOESCAPE LentGraphicsContext, Color, float, bool isInner);
    static void clipBorderShape(const BorderShape&, NOESCAPE LentGraphicsContext, float, BorderShapeClipKind);
    static void fillRectWithInnerHoleShape(const BorderShape&, NOESCAPE LentGraphicsContext, LayoutRect, Color, float);
    static void paintAXSurfaceHairlineIfNecessary(NOESCAPE LentGraphicsContext, const RenderBoxModelObject&, LayoutRect);
    static void paintMaskingClipContent(RenderBoxModelObject&, NOESCAPE LentGraphicsContext, LayoutRect borderRect, FloatRect paintRect, LayoutRect scrolledPaintRect, MaskingClipPaintKind);
    static bool paintAndClipMaskBufferForPDF(RenderBoxModelObject&, NOESCAPE LentGraphicsContext, LayoutRect borderRect, FloatRect transparencyLayerBounds, float printBufferResolution, LayoutRect scrolledPaintRect, MaskingClipPaintKind);
    static ActiveUsedStyleInfo activeUsedStyleInfo(OptionSet<PaintBehavior>);
    static ResolvedBoxShadow activeUsedStyleResolvedBoxShadowAt(size_t);
    static BorderShape activeUsedStyleShapeForBorderRect(LayoutRect, BorderShape::BoolEdges);
    static BorderShape activeUsedStyleShapeForOffsetRect(LayoutRect borderRect, LayoutRect offsetRect, BorderShape::LayoutUnitEdges, BorderShape::BoolEdges);

    NODELETE const Document& document() const;
    NODELETE const RenderView& view() const;

    SWIFT_UNAVAILABLE_IN_SWIFT RenderBoxModelObject& m_renderer;
    SWIFT_UNAVAILABLE_IN_SWIFT const PaintInfo& m_paintInfo;
    std::optional<FillBox> m_overrideClip;
    std::optional<FillBox> m_overrideOrigin;
} SWIFT_PRIVATE_FILEID("WebCore/BackgroundPainter.swift");

} // namespace Paint

// FIXME: Remove once all clients use Paint::BackgroundPainter.
using BackgroundPainter = Paint::BackgroundPainter;

} // namespace WebCore
