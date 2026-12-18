/*
 * Copyright (C) 2026 Apple Inc. All rights reserved.
 *
 * Redistribution and use in source and binary forms, with or without
 * modification, are permitted provided that the following conditions
 * are met:
 * 1. Redistributions of source code must retain the above copyright
 *    notice, this list of conditions and the following disclaimer.
 * 2. Redistributions in binary form must reproduce the above copyright
 *    notice, this list of conditions and the following disclaimer in the
 *    documentation and/or other materials provided with the distribution.
 *
 * THIS SOFTWARE IS PROVIDED BY APPLE INC. AND ITS CONTRIBUTORS ``AS IS''
 * AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO,
 * THE IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR
 * PURPOSE ARE DISCLAIMED. IN NO EVENT SHALL APPLE INC. OR ITS CONTRIBUTORS
 * BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR
 * CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF
 * SUBSTITUTE GOODS OR SERVICES; LOSS OF USE, DATA, OR PROFITS; OR BUSINESS
 * INTERRUPTION) HOWEVER CAUSED AND ON ANY THEORY OF LIABILITY, WHETHER IN
 * CONTRACT, STRICT LIABILITY, OR TORT (INCLUDING NEGLIGENCE OR OTHERWISE)
 * ARISING IN ANY WAY OUT OF THE USE OF THIS SOFTWARE, EVEN IF ADVISED OF
 * THE POSSIBILITY OF SUCH DAMAGE.
 */

#pragma once

#include <WebCore/AffineTransform.h>
#include <WebCore/BorderShape.h>
#include <WebCore/FloatPoint.h>
#include <WebCore/FloatQuad.h>
#include <WebCore/FloatRoundedRect.h>
#include <WebCore/FloatingObjects.h>
#include <WebCore/GraphicsContext.h>
#include <WebCore/GraphicsTypes.h>
#include <WebCore/HitTestLocation.h>
#include <WebCore/ImageTypes.h>
#include <WebCore/IntRect.h>
#include <WebCore/LayoutRect.h>
#include <WebCore/LayoutRoundedRect.h>
#include <WebCore/LayoutSize.h>
#include <WebCore/LayoutUnit.h>
#include <WebCore/LocalFrameViewInlines.h>
#include <WebCore/LocalFrameViewLayoutContext.h>
#include <WebCore/PaintInfo.h>
#include <WebCore/Path.h>
#include <WebCore/RenderBox.h>
#include <WebCore/RenderLayer.h>
#include <WebCore/RenderLayerScrollableArea.h>
#include <WebCore/RenderLayerStyleInlines.h>
#include <WebCore/RenderView.h>
#include <WebCore/TransformState.h>
#include <WebCore/TransformationMatrix.h>
#include <span>
#include <type_traits>
#include <wtf/SwiftBridging.h>
#include <wtf/WeakPtr.h>
#include <wtf/text/TextStream.h>
#include <wtf/text/WTFString.h>

namespace WebCore {

inline Color makeSRGBAColor(uint8_t r, uint8_t g, uint8_t b, uint8_t a = 255)
{
    return SRGBA<uint8_t> { r, g, b, a };
}

class RenderBoxModelObject;
class RenderElement;
class RenderLayer;
class RenderObject;

namespace Style {
struct BackgroundLayer;
struct MaskLayer;
}

// FIXME: Drop TransformStateView and TextStreamView when WebKit's C++ callers of
// TransformState and TextStream move to Swift.
class SWIFT_VIEW TransformStateView {
public:
    TransformStateView() = delete;
    explicit TransformStateView(TransformState& state LIFETIME_BOUND)
        : m_state(&state)
    {
    }

    SWIFT_UNAVAILABLE_IN_SWIFT
    TransformState& operator*() const LIFETIME_BOUND
    {
        return *m_state;
    }

    FloatPoint mappedPoint() const
    {
        return m_state->mappedPoint();
    }

    FloatQuad mappedQuad() const
    {
        return m_state->mappedQuad();
    }

    void move(LayoutUnit x, LayoutUnit y, TransformState::TransformAccumulation accumulate = TransformState::FlattenTransform) const
    {
        m_state->move(x, y, accumulate);
    }

    void move(LayoutSize offset, TransformState::TransformAccumulation accumulate = TransformState::FlattenTransform) const
    {
        m_state->move(offset, accumulate);
    }

    void applyTransform(const AffineTransform& transform, TransformState::TransformAccumulation accumulate = TransformState::FlattenTransform) const
    {
        m_state->applyTransform(transform, accumulate);
    }

    void applyTransform(const TransformationMatrix& matrix, TransformState::TransformAccumulation accumulate = TransformState::FlattenTransform) const
    {
        m_state->applyTransform(matrix, accumulate);
    }

private:
    TransformState* m_state;
};

class SWIFT_VIEW HitTestLocationView {
public:
    HitTestLocationView() = delete;
    explicit HitTestLocationView(const HitTestLocation& location LIFETIME_BOUND)
        : m_location(&location)
    {
    }

    const HitTestLocation& operator*() const LIFETIME_BOUND
    {
        return *m_location;
    }

    LayoutPoint point() const
    {
        return m_location->point();
    }

    bool intersects(const LayoutRect& rect) const
    {
        return m_location->intersects(rect);
    }

    bool intersects(const LayoutRoundedRect& rect) const
    {
        return m_location->intersects(rect);
    }

    bool intersects(const FloatRect& rect) const
    {
        return m_location->intersects(rect);
    }

private:
    const HitTestLocation* m_location;
};

class SWIFT_VIEW TextStreamView {
public:
    TextStreamView() = delete;
    explicit TextStreamView(WTF::TextStream& stream LIFETIME_BOUND)
        : m_stream(&stream)
    {
    }

    SWIFT_UNAVAILABLE_IN_SWIFT
    WTF::TextStream& operator*() const LIFETIME_BOUND
    {
        return *m_stream;
    }

    void increaseIndent(int amount = 1) const
    {
        m_stream->increaseIndent(amount);
    }

    void decreaseIndent(int amount = 1) const
    {
        m_stream->decreaseIndent(amount);
    }

    void writeIndent() const
    {
        m_stream->writeIndent();
    }

    void appendUTF8([[clang::noescape]] std::span<const uint8_t> characters) const
    {
        m_stream->appendUTF8(characters);
    }

    void writeString(const String& value) const
    {
        *m_stream << value;
    }

    void writeBool(bool value) const
    {
        *m_stream << value;
    }

    void writeInt(int value) const
    {
        *m_stream << value;
    }

    void writeUInt(unsigned value) const
    {
        *m_stream << value;
    }

    void writeUInt64(uint64_t value) const
    {
        *m_stream << static_cast<unsigned long long>(value);
    }

    void writeLayoutUnit(LayoutUnit value) const
    {
        *m_stream << value;
    }

    void writeIntRect(IntRect value) const
    {
        *m_stream << value;
    }

    void writeLayoutRect(LayoutRect value) const
    {
        *m_stream << value;
    }

    void writeRendererAddress(const RenderObject& renderer) const
    {
        *m_stream << static_cast<const void*>(&renderer);
    }

    void writeLayerAddress(const RenderLayer& layer) const
    {
        *m_stream << static_cast<const void*>(&layer);
    }

private:
    WTF::TextStream* m_stream;
};

// A read-only BorderShape lent from C++ to Swift for the duration of one synchronous call.
// FIXME: Drop BorderShapeView once @cxx @implementation supports value-type instance methods (rdar://192181049).
class SWIFT_VIEW SWIFT_NONSENDABLE BorderShapeView {
public:
    BorderShapeView() = delete;
    SWIFT_UNAVAILABLE_IN_SWIFT explicit BorderShapeView(const BorderShape& shape LIFETIME_BOUND)
        : m_shape(&shape)
    {
    }
    BorderShapeView(const BorderShapeView&) = default;
    BorderShapeView& operator=(const BorderShapeView&) = delete;
    ~BorderShapeView() { }

    LayoutRoundedRect borderRoundedRect() const { return m_shape->m_borderRect; }
    LayoutRoundedRect innerEdgeRoundedRect() const { return m_shape->m_innerEdgeRect; }
    RectEdges<LayoutUnit> borderWidths() const { return m_shape->m_borderWidths; }
    RectCorners<float> cornerCurvatures() const { return m_shape->m_cornerCurvatures; }
    std::optional<LayoutRoundedRect> offsetReferenceRoundedRect() const { return m_shape->m_offsetReferenceRect; }
    bool requiresPathBasedRendering() const { return !!m_shape->m_outerPathOperation; }
    bool hasSingleBorderShape() const { return m_shape->m_outerPathOperation && !m_shape->m_innerPathOperation; }

    // Null-safe even if called when requiresPathBasedRendering() is false.
    Path pathForOuterBorderShape(float deviceScaleFactor) const
    {
        if (RefPtr op = m_shape->m_outerPathOperation)
            return m_shape->pathForBorderShape(*op, false, deviceScaleFactor);
        return { };
    }

    Path pathForInnerBorderShape(float deviceScaleFactor) const
    {
        if (RefPtr op = m_shape->m_innerPathOperation)
            return m_shape->pathForBorderShape(*op, true, deviceScaleFactor);
        if (RefPtr op = m_shape->m_outerPathOperation)
            return m_shape->pathForBorderShape(*op, true, deviceScaleFactor);
        return { };
    }

    Path addingInnerShapeWithBorderWidthsToPath(Path path, RectEdges<LayoutUnit> widths, float deviceScaleFactor) const
    {
        m_shape->shapeWithBorderWidths(widths).addInnerShapeToPath(path, deviceScaleFactor);
        return path;
    }

    void clipInnerShapeWithBorderWidths(NOESCAPE LentGraphicsContext context, RectEdges<LayoutUnit> widths, float deviceScaleFactor, bool clipOut) const
    {
        auto shape = m_shape->shapeWithBorderWidths(widths);
        if (clipOut)
            shape.clipOutInnerShape(*context, deviceScaleFactor);
        else
            shape.clipToInnerShape(*context, deviceScaleFactor);
    }

private:
    const BorderShape* m_shape;
};
static_assert(!std::is_trivially_destructible_v<BorderShapeView>);

enum class FillLayerSizeKind : uint8_t {
    Cover,
    Contain,
    LengthSize,
};

struct FillLayerProperties {
    FillBox clip;
    FillBox origin;
    FillAttachment attachment;
    BlendMode blendMode;
    FillRepeat repeatX;
    FillRepeat repeatY;
    FillLayerSizeKind sizeKind;
    CompositeOperator compositeForPaintingNormal;
    CompositeOperator compositeForPaintingLast;
    double imageResolutionValue;
    bool hasRepeatXY;
    bool sizeIsEmpty;
    bool sizeWidthIsAuto;
    bool sizeHeightIsAuto;
    bool hasStyleImage;
    bool hasCachedImage;
    bool hasOpaqueImage;
    bool imageCanRender;
};

struct FillLayerSpecifiedSize {
    std::optional<LayoutUnit> width;
    std::optional<LayoutUnit> height;
};

struct FillLayerImageMetrics {
    LayoutSize intrinsicDimensions;
    std::optional<FloatSize> naturalAspectRatio;
};

// A read-only Style::BackgroundLayer or Style::MaskLayer lent from C++ to Swift for one synchronous call.
// Unifies background and mask layer painting without duplicating generic code across both layer types.
// FIXME: Drop FillLayerView once Style::BackgroundLayer and Style::MaskLayer are directly importable in Swift.
class SWIFT_VIEW SWIFT_NONSENDABLE FillLayerView {
public:
    FillLayerView() = delete;
    SWIFT_UNAVAILABLE_IN_SWIFT explicit FillLayerView(const Style::BackgroundLayer& layer LIFETIME_BOUND)
        : m_backgroundLayer(&layer)
    {
    }
    SWIFT_UNAVAILABLE_IN_SWIFT explicit FillLayerView(const Style::MaskLayer& layer LIFETIME_BOUND)
        : m_maskLayer(&layer)
    {
    }
    FillLayerView(const FillLayerView&) = default;
    FillLayerView& operator=(const FillLayerView&) = delete;
    ~FillLayerView() { }

    FillLayerProperties properties(const RenderElement&, bool checkOpaque = false) const;
    bool canDrawAtSize(const RenderElement&, LayoutSize) const;
    void updateAsyncDecodingClient(const RenderBoxModelObject&, bool add) const;
    void notifyDidPaintImageIfComplete(const RenderBoxModelObject&, LayoutRect) const;

    LayoutPoint evaluatePosition(LayoutSize availableSize, Style::ZoomFactor) const;
    FillLayerImageMetrics imageMetrics(const RenderBoxModelObject&, LayoutSize positioningAreaSize) const;
    LayoutSize resolveKeywordTileSize(LayoutSize positioningAreaSize, FloatSize aspectRatio, bool isContain) const;
    FillLayerSpecifiedSize evaluateSpecifiedSize(LayoutSize availableSize, Style::ZoomFactor) const;

    ImageDrawResult drawTiledImage(NOESCAPE LentGraphicsContext, const RenderBoxModelObject&, const RenderElement& client, NOESCAPE ConstPaintInfoView, LayoutRect fullDestRect, LayoutSize fullTileSize, LayoutSize tileSizeWithoutPixelSnapping, LayoutRect dirtyDestRect, LayoutSize dirtyRelativePhase, LayoutSize dirtyTileSize, LayoutSize dirtySpaceSize, CompositeOperator, BlendMode, bool isFirstLine) const;

private:
    const Style::BackgroundLayer* m_backgroundLayer { nullptr };
    const Style::MaskLayer* m_maskLayer { nullptr };
};
static_assert(!std::is_trivially_destructible_v<FillLayerView>);

// A self-contained value snapshot of a FloatingObject, storing POD geometry by value and a
// SingleThreadWeakPtr<RenderBox> so renderer() returns null if the box is destroyed during layout.
// FIXME: Drop FloatingObjectView once FloatingObject moves to Swift.
class SWIFT_SELF_CONTAINED SWIFT_NONSENDABLE FloatingObjectView {
public:
    FloatingObjectView() = delete;
    SWIFT_UNAVAILABLE_IN_SWIFT explicit FloatingObjectView(const FloatingObject& floatingObject)
        : m_renderer(floatingObject.m_renderer)
        , m_frameRect(floatingObject.isPlaced() ? floatingObject.frameRect() : LayoutRect { LayoutPoint { }, LayoutSize { floatingObject.width(), floatingObject.height() } })
        , m_marginOffset(floatingObject.isPlaced() ? floatingObject.marginOffset() : LayoutSize { })
        , m_type(floatingObject.type())
        , m_isDescendant(floatingObject.isDescendant())
        , m_isPlaced(floatingObject.isPlaced())
    {
    }
    FloatingObjectView(const FloatingObjectView&) = default;
    FloatingObjectView& operator=(const FloatingObjectView&) = default;
    FloatingObjectView(FloatingObjectView&&) = default;
    FloatingObjectView& operator=(FloatingObjectView&&) = default;
    ~FloatingObjectView() { }

    RenderBox* renderer() const { return m_renderer.get(); }
    FloatingObjectType type() const { return m_type; }
    bool isPlaced() const { return m_isPlaced; }
    bool isDescendant() const { return m_isDescendant; }
    LayoutRect frameRect() const { return m_frameRect; }
    LayoutSize locationOffsetOfBorderBox() const
    {
        return LayoutSize(m_frameRect.location().x() + m_marginOffset.width(), m_frameRect.location().y() + m_marginOffset.height());
    }

private:
    SingleThreadWeakPtr<RenderBox> m_renderer;
    LayoutRect m_frameRect;
    LayoutSize m_marginOffset;
    FloatingObjectType m_type;
    bool m_isDescendant;
    bool m_isPlaced;
};
static_assert(!std::is_trivially_destructible_v<FloatingObjectView>);

inline const RenderView* RenderObject::asRenderView() const
{
    return dynamicDowncast<RenderView>(*this);
}

inline const RenderBlock* RenderObject::asRenderBlock() const
{
    return dynamicDowncast<RenderBlock>(*this);
}

inline bool renderLayerHasTransform(const RenderLayer& layer)
{
    return layer.transform();
}

inline bool RenderBoxModelObject::isPaintOffsetCacheEnabled() const
{
    return view().frameView().layoutContext().isPaintOffsetCacheEnabled();
}

inline LayoutSize RenderBoxModelObject::layerOffsetForInFlowPosition() const
{
    auto* layer = this->layer();
    return layer ? layer->offsetForInFlowPosition() : LayoutSize { };
}

inline FloatRect RenderBoxModelObject::localToContainerBoundingBox(const RenderObject& renderer, LayoutRect rect, const RenderBox* container, OptionSet<MapCoordinatesMode> mode)
{
    return renderer.localToContainerQuad(FloatRect(rect), container, mode).boundingBox();
}

ALWAYS_INLINE bool isSameLayerModelContainer(const RenderLayerModelObject* container, const RenderObject* other)
{
    return container == other;
}

ALWAYS_INLINE LayoutSize RenderObject::layoutDelta() const
{
    return view().frameView().layoutContext().layoutDelta();
}

ALWAYS_INLINE uint16_t RenderBox::boxStyleFlags() const
{
    const auto& s = style();
    return ((!s.logicalLeft().isAuto() && !s.logicalRight().isAuto()) ? 1 : 0)
        | ((!s.logicalTop().isAuto() && !s.logicalBottom().isAuto()) ? 2 : 0)
        | (s.aspectRatio().hasRatio() ? 4 : 0)
        | (s.aspectRatio().isRatio() ? 8 : 0)
        | ((s.paddingStart().isPercentOrCalculated() || s.paddingEnd().isPercentOrCalculated()) ? 16 : 0)
        | (s.marqueeBehavior() != MarqueeBehavior::None ? 32 : 0)
        | ((s.pseudoElementType() == PseudoElementType::FirstLetter && s.initialLetter().drop() > 0) ? 64 : 0);
}

} // namespace WebCore
