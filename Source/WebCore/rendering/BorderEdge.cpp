/*
 * Copyright (C) 2014 Apple Inc. All rights reserved.
 * Copyright (C) 2026 Samuel Weinig <sam@webkit.org>
 *
 * Redistribution and use in source and binary forms, with or without
 * modification, are permitted provided that the following conditions
 * are met:
 *
 * 1.  Redistributions of source code must retain the above copyright
 *     notice, this list of conditions and the following disclaimer.
 * 2.  Redistributions in binary form must reproduce the above copyright
 *     notice, this list of conditions and the following disclaimer in the
 *     documentation and/or other materials provided with the distribution.
 *
 * THIS SOFTWARE IS PROVIDED BY APPLE AND ITS CONTRIBUTORS "AS IS" AND ANY
 * EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE IMPLIED
 * WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR PURPOSE ARE
 * DISCLAIMED. IN NO EVENT SHALL APPLE OR ITS CONTRIBUTORS BE LIABLE FOR ANY
 * DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES
 * (INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES;
 * LOSS OF USE, DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND
 * ON ANY THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT
 * (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE OF
 * THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
 */

#include "config.h"
#include "BorderEdge.h"

#include "Color.h"
#include "LayoutUnit.h"
#include "RenderObject.h"
#include "StyleComputedStyle+GettersInlines.h"
#include "StylePrimitiveNumericTypes+Evaluation.h"
#include "UsedStyle.h"

namespace WebCore {

BorderEdge::BorderEdge(float edgeWidth, Color edgeColor, BorderStyle edgeStyle, bool edgeIsTransparent, bool edgeIsPresent, float devicePixelRatio)
    : m_color(edgeColor)
    , m_width(edgeWidth)
    , m_devicePixelRatio(devicePixelRatio)
    , m_style(edgeStyle)
    , m_isTransparent(edgeIsTransparent)
    , m_isPresent(edgeIsPresent)
{
    if (edgeStyle == BorderStyle::Double && edgeWidth < borderWidthInDevicePixel(3))
        m_style = BorderStyle::Solid;
    m_flooredToDevicePixelWidth = floorf(edgeWidth * devicePixelRatio) / devicePixelRatio;
}

// FIXME: Move borderEdges to Swift once UsedStyle and Style::ColorPropertyResolver are bridged to Swift.
BorderEdges borderEdges(const UsedStyle& usedStyle, float deviceScaleFactor, RectEdges<bool> closedEdges, LayoutSize inflation, bool setColorsToBlack)
{
    auto& style = usedStyle.computedStyle();
    auto borderWidths = usedStyle.borderWidths<float>();
    auto resolveColor = [&]<CSSPropertyID borderColorProperty> {
        return setColorsToBlack ? Color::black : Style::ColorPropertyResolver<Style::ColorPropertyTraits<PropertyNameConstant<borderColorProperty>>> { style }.visitedDependentColorApplyingColorFilter();
    };
    RectEdges<Color> colors {
        resolveColor.template operator()<CSSPropertyID::BorderTopColor>(),
        resolveColor.template operator()<CSSPropertyID::BorderRightColor>(),
        resolveColor.template operator()<CSSPropertyID::BorderBottomColor>(),
        resolveColor.template operator()<CSSPropertyID::BorderLeftColor>(),
    };
    RectEdges<BorderStyle> styles {
        style.borderTopStyle(),
        style.borderRightStyle(),
        style.borderBottomStyle(),
        style.borderLeftStyle(),
    };
    RectEdges<bool> transparentEdges {
        style.borderTopColor().isKnownTransparent(),
        style.borderRightColor().isKnownTransparent(),
        style.borderBottomColor().isKnownTransparent(),
        style.borderLeftColor().isKnownTransparent(),
    };
    return BorderEdge::makeBorderEdgesImpl(borderWidths, colors, styles, transparentEdges, closedEdges, inflation, setColorsToBlack, deviceScaleFactor);
}

// FIXME: Move borderEdgesForOutline to Swift once UsedStyle is bridged to Swift.
BorderEdges borderEdgesForOutline(const UsedStyle& usedStyle, const Color& color, BorderStyle borderStyle, float deviceScaleFactor)
{
    return BorderEdge::borderEdgesForOutlineImpl(usedStyle.outlineWidth<float>(), color, borderStyle, deviceScaleFactor);
}

// FIXME: (rdar://192181049) Implement directly on BorderEdge in Swift once @cxx @implementation supports value-type instance methods.
bool BorderEdge::obscuresBackgroundEdge(float scale) const
{
    return obscuresBackgroundEdgeImpl(*this, scale);
}

bool BorderEdge::obscuresBackground() const
{
    return obscuresBackgroundImpl(*this);
}

// FIXME: (rdar://192181049, rdar://192229333) Implement directly on BorderEdge in Swift once @cxx @implementation supports value-type instance methods and out-reference parameters.
void BorderEdge::getDoubleBorderStripeWidths(LayoutUnit& outerWidth, LayoutUnit& innerWidth) const
{
    auto result = doubleBorderStripeWidthsImpl(*this);
    outerWidth = result.outerWidth;
    innerWidth = result.innerWidth;
}

} // namespace WebCore
