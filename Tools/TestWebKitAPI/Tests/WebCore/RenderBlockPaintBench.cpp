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

#include "config.h"
#include "TestPageHarness.h"

#include <WebCore/CSSPropertyNames.h>
#include <WebCore/CSSValueKeywords.h>
#include <WebCore/Color.h>
#include <WebCore/ColorSpaceName.h>
#include <WebCore/ContainerNodeInlines.h>
#include <WebCore/DisplayList.h>
#include <WebCore/DisplayListItems.h>
#include <WebCore/DisplayListRecorderImpl.h>
#include <WebCore/Document.h>
#include <WebCore/DocumentView.h>
#include <WebCore/Element.h>
#include <WebCore/ExceptionOr.h>
#include <WebCore/FloatPoint.h>
#include <WebCore/FloatQuad.h>
#include <WebCore/FloatRect.h>
#include <WebCore/FloatRoundedRect.h>
#include <WebCore/FloatSize.h>
#include <WebCore/HTMLDivElement.h>
#include <WebCore/HTMLNames.h>
#include <WebCore/HitTestRequest.h>
#include <WebCore/HitTestResult.h>
#include <WebCore/IntPoint.h>
#include <WebCore/IntRect.h>
#include <WebCore/LayoutRect.h>
#include <WebCore/LayoutRoundedRect.h>
#include <WebCore/LayoutUnit.h>
#include <WebCore/LocalFrameView.h>
#include <WebCore/Page.h>
#include <WebCore/Path.h>
#include <WebCore/RenderBlock.h>
#include <WebCore/RenderBox.h>
#include <WebCore/RenderBoxModelObject.h>
#include <WebCore/RenderElement.h>
#include <WebCore/RenderLayerModelObject.h>
#include <WebCore/RenderObject.h>
#include <WebCore/RenderView.h>
#include <WebCore/SelectionGeometry.h>
#include <WebCore/Settings.h>
#include <WebCore/SimpleRange.h>
#include <WebCore/StyledElement.h>
#include <bit>
#include <cstdio>
#include <cstdlib>
#include <iterator>
#include <wtf/HashMap.h>
#include <wtf/MonotonicTime.h>
#include <wtf/StdLibExtras.h>
#include <wtf/Variant.h>
#include <wtf/Vector.h>
#include <wtf/text/AtomString.h>
#include <wtf/text/MakeString.h>
#include <wtf/text/StringBuilder.h>

// A benchmark of WebCore's block layout and box painting layer (RenderBlock, RenderBlockFlow,
// BorderShape, BorderEdge, BackgroundPainter, BorderPainter, NinePieceImagePainter, BlockPainter,
// BoxDecorationPainter, and the remaining paint/block paths in RenderBox, RenderBoxModelObject,
// RenderElement, and RenderObject).
//
// Every shape calls exported production WebCore entry points on laid-out DOM scenes so one
// TestWebKitAPI binary measures any build of WebCore.
//
// Each TEST runs one pass and compares its checksum with the recorded value. With
// WEBKIT_RUN_BENCHMARKS=1 in the environment it runs a fixed number of passes (calibrated to at
// least a second so process cycles compare identically across builds) and prints
//     <Shape>: <ms> ms <n> MB/s checksum=<digest of the first pass>
// where the rate counts nominal bytes processed per operation/item so shapes report comparable
// throughput.

namespace TestWebKitAPI {

namespace {

class PaintBenchRng {
public:
    explicit PaintBenchRng(uint64_t seed)
        : m_state(seed)
    {
    }

    uint32_t next()
    {
        m_state = m_state * 6364136223846793005ULL + 1442695040888963407ULL;
        return static_cast<uint32_t>(m_state >> 33);
    }

    unsigned below(unsigned limit) { return next() % limit; }
    int between(int low, int high) { return low + static_cast<int>(below(static_cast<unsigned>(high - low + 1))); }

private:
    uint64_t m_state;
};

class PaintBenchDigest {
public:
    void mix(uint64_t value)
    {
        for (unsigned i = 0; i < 8; ++i) {
            m_value ^= (value >> (i * 8)) & 0xff;
            m_value *= 0x100000001b3ULL;
        }
    }

    void mixFloat(float value)
    {
        float normalized = value == 0.0f ? 0.0f : value;
        mix(std::bit_cast<uint32_t>(normalized));
    }

    void mixLayoutUnit(WebCore::LayoutUnit value)
    {
        mix(static_cast<uint32_t>(value.rawValue()));
    }

    void mixIntRect(const WebCore::IntRect& rect)
    {
        mix(static_cast<uint32_t>(rect.x()));
        mix(static_cast<uint32_t>(rect.y()));
        mix(static_cast<uint32_t>(rect.width()));
        mix(static_cast<uint32_t>(rect.height()));
    }

    void mixLayoutPoint(const WebCore::LayoutPoint& point)
    {
        mixLayoutUnit(point.x());
        mixLayoutUnit(point.y());
    }

    void mixLayoutSize(const WebCore::LayoutSize& size)
    {
        mixLayoutUnit(size.width());
        mixLayoutUnit(size.height());
    }

    void mixLayoutRect(const WebCore::LayoutRect& rect)
    {
        mixLayoutUnit(rect.x());
        mixLayoutUnit(rect.y());
        mixLayoutUnit(rect.width());
        mixLayoutUnit(rect.height());
    }

    void mixFloatPoint(const WebCore::FloatPoint& point)
    {
        mixFloat(point.x());
        mixFloat(point.y());
    }

    void mixFloatSize(const WebCore::FloatSize& size)
    {
        mixFloat(size.width());
        mixFloat(size.height());
    }

    void mixFloatRect(const WebCore::FloatRect& rect)
    {
        mixFloat(rect.x());
        mixFloat(rect.y());
        mixFloat(rect.width());
        mixFloat(rect.height());
    }

    void mixFloatQuad(const WebCore::FloatQuad& quad)
    {
        mixFloatPoint(quad.p1());
        mixFloatPoint(quad.p2());
        mixFloatPoint(quad.p3());
        mixFloatPoint(quad.p4());
    }

    void mixFloatRoundedRect(const WebCore::FloatRoundedRect& roundedRect)
    {
        mixFloatRect(roundedRect.rect());
        const auto& radii = roundedRect.radii();
        mixFloatSize(radii.topLeft());
        mixFloatSize(radii.topRight());
        mixFloatSize(radii.bottomLeft());
        mixFloatSize(radii.bottomRight());
    }

    void mixColor(const WebCore::Color& color)
    {
        if (auto srgba = color.tryGetAsSRGBABytes()) {
            auto [r, g, b, a] = srgba->resolved();
            mix(static_cast<uint32_t>(r) | (static_cast<uint32_t>(g) << 8) | (static_cast<uint32_t>(b) << 16) | (static_cast<uint32_t>(a) << 24));
            return;
        }
        auto components = color.toResolvedColorComponentsInColorSpace(WebCore::ColorSpaceName::SRGB);
        for (float component : components.components)
            mixFloat(component);
    }

    void mixDisplayList(const WebCore::DisplayList::DisplayList& displayList)
    {
        auto items = displayList.items();
        size_t startIndex = 0;
        if (!items.empty()) {
            WTF::switchOn(items[0],
                [&](const WebCore::DisplayList::FillRectWithColor& fillRectColor) {
                    if (auto srgba = fillRectColor.color().tryGetAsSRGBABytes(); srgba && srgba->resolved() == WebCore::SRGBA<uint8_t> { 255, 64, 255 })
                        startIndex = 1;
                },
                [](const auto&) {
                });
        }
        mix(items.size() - startIndex);
        for (size_t i = startIndex; i < items.size(); ++i) {
            const auto& item = items[i];
            mix(item.index());
            WTF::switchOn(item,
                [&](const WebCore::DisplayList::Clip& clip) {
                    mixFloatRect(clip.rect());
                },
                [&](const WebCore::DisplayList::ClipOut& clipOut) {
                    mixFloatRect(clipOut.rect());
                },
                [&](const WebCore::DisplayList::ClipRoundedRect& clipRounded) {
                    mixFloatRoundedRect(clipRounded.rect());
                },
                [&](const WebCore::DisplayList::ClipOutRoundedRect& clipOutRounded) {
                    mixFloatRoundedRect(clipOutRounded.rect());
                },
                [&](const WebCore::DisplayList::ClipPath& clipPath) {
                    mixFloatRect(clipPath.path().fastBoundingRect());
                    mix(static_cast<uint64_t>(clipPath.windRule()));
                },
                [&](const WebCore::DisplayList::ClipOutToPath& clipOutPath) {
                    mixFloatRect(clipOutPath.path().fastBoundingRect());
                },
                [&](const WebCore::DisplayList::Translate& translate) {
                    mixFloat(translate.x());
                    mixFloat(translate.y());
                },
                [&](const WebCore::DisplayList::Scale& scale) {
                    mixFloatSize(scale.amount());
                },
                [&](const WebCore::DisplayList::SetInlineFillColor& setFill) {
                    mixColor(setFill.color());
                },
                [&](const WebCore::DisplayList::DrawLine& drawLine) {
                    mixFloatPoint(drawLine.point1());
                    mixFloatPoint(drawLine.point2());
                },
                [&](const WebCore::DisplayList::DrawRect& drawRect) {
                    mixFloatRect(drawRect.rect());
                    mixFloat(drawRect.borderThickness());
                },
                [&](const WebCore::DisplayList::DrawPath& drawPath) {
                    mixFloatRect(drawPath.path().fastBoundingRect());
                },
                [&](const WebCore::DisplayList::FillRect& fillRect) {
                    mixFloatRect(fillRect.rect());
                },
                [&](const WebCore::DisplayList::FillRectWithColor& fillRectColor) {
                    mixFloatRect(fillRectColor.rect());
                    mixColor(fillRectColor.color());
                },
                [&](const WebCore::DisplayList::FillRectWithGradient& fillGradient) {
                    mixFloatRect(fillGradient.rect());
                },
                [&](const WebCore::DisplayList::FillRectWithGradientAndSpaceTransform& fillGradientTransform) {
                    mixFloatRect(fillGradientTransform.rect());
                },
                [&](const WebCore::DisplayList::FillCompositedRect& fillComposited) {
                    mixFloatRect(fillComposited.rect());
                    mixColor(fillComposited.color());
                },
                [&](const WebCore::DisplayList::FillRoundedRect& fillRounded) {
                    mixFloatRoundedRect(fillRounded.roundedRect());
                    mixColor(fillRounded.color());
                },
                [&](const WebCore::DisplayList::FillRectWithRoundedHole& fillHole) {
                    mixFloatRect(fillHole.rect());
                    mixFloatRoundedRect(fillHole.roundedHoleRect());
                    mixColor(fillHole.color());
                },
                [&](const WebCore::DisplayList::FillPath& fillPath) {
                    mixFloatRect(fillPath.path().fastBoundingRect());
                },
                [&](const WebCore::DisplayList::FillEllipse& fillEllipse) {
                    mixFloatRect(fillEllipse.rect());
                },
                [&](const WebCore::DisplayList::StrokeRect& strokeRect) {
                    mixFloatRect(strokeRect.rect());
                    mixFloat(strokeRect.lineWidth());
                },
                [&](const WebCore::DisplayList::StrokePath& strokePath) {
                    mixFloatRect(strokePath.path().fastBoundingRect());
                },
                [&](const WebCore::DisplayList::StrokeEllipse& strokeEllipse) {
                    mixFloatRect(strokeEllipse.rect());
                },
                [&](const WebCore::DisplayList::ClearRect& clearRect) {
                    mixFloatRect(clearRect.rect());
                },
                [&](const auto&) {
                });
        }
    }

    uint64_t value() const { return m_value; }

private:
    uint64_t m_value { 0xcbf29ce484222325ULL };
};

struct PaintPassResult {
    uint64_t checksum { 0 };
    uint64_t bytes { 0 };
};

class PaintMarkupBuilder {
public:
    explicit PaintMarkupBuilder(uint64_t seed)
        : m_rng(seed)
    {
    }

    PaintBenchRng& rng() { return m_rng; }
    unsigned count() const { return m_count; }

    WTF::String markup(WTF::ASCIILiteral extraStyle = ""_s, bool quirksMode = false)
    {
        WTF::ASCIILiteral doctype = quirksMode ? ""_s : "<!DOCTYPE html>"_s;
        return WTF::makeString(
            doctype,
            "<html><head><style>html, body { margin: 0; padding: 0; } "_s,
            extraStyle,
            "</style></head><body>"_s,
            m_body.toString(),
            "</body></html>"_s);
    }

    template<typename Style>
    unsigned open(Style style)
    {
        unsigned id = m_count++;
        m_body.append("<div id=\"p"_s, id, "\" style=\""_s, style, "\">"_s);
        return id;
    }

    template<typename Style>
    unsigned openWithClass(WTF::ASCIILiteral className, Style style)
    {
        unsigned id = m_count++;
        m_body.append("<div id=\"p"_s, id, "\" class=\""_s, className, "\" style=\""_s, style, "\">"_s);
        return id;
    }

    template<typename Style>
    unsigned openTag(WTF::ASCIILiteral tag, WTF::ASCIILiteral attributes, Style style)
    {
        unsigned id = m_count++;
        m_body.append("<"_s, tag, " id=\"p"_s, id, "\""_s);
        if (!attributes.isEmpty())
            m_body.append(" "_s, attributes);
        m_body.append(" style=\""_s, style, "\">"_s);
        return id;
    }

    void text(WTF::ASCIILiteral content) { m_body.append(content); }
    void close() { m_body.append("</div>"_s); }
    void closeTag(WTF::ASCIILiteral tag) { m_body.append("</"_s, tag, ">"_s); }

    template<typename Style>
    unsigned leaf(Style style, WTF::ASCIILiteral content = ""_s)
    {
        unsigned id = open(style);
        if (!content.isEmpty())
            m_body.append(content);
        close();
        return id;
    }

    template<typename Style>
    unsigned leafWithClass(WTF::ASCIILiteral className, Style style, WTF::ASCIILiteral content = ""_s)
    {
        unsigned id = openWithClass(className, style);
        if (!content.isEmpty())
            m_body.append(content);
        close();
        return id;
    }

private:
    PaintBenchRng m_rng;
    unsigned m_count { 0 };
    WTF::StringBuilder m_body;
};

class PaintScene {
public:
    PaintScene(const WTF::String& html, unsigned elementCount, WebCore::TestPageOptions options = { })
        : m_harness(TestPageHarness::create(WTF::move(options)))
    {
        m_harness.loadHTML(html);
        m_elements.reserveInitialCapacity(elementCount);
        for (unsigned i = 0; i < elementCount; ++i) {
            WTF::RefPtr element = m_harness.getElementById(WTF::makeString("p"_s, i));
            RELEASE_ASSERT(element);
            m_elementIds.add(element.get(), i);
            m_elements.append(element.releaseNonNull());
        }
        document().updateLayout();
    }

    WebCore::Page& page() { return m_harness.page(); }
    WebCore::Document& document() { return m_harness.document(); }
    WebCore::LocalFrame& frame() { return m_harness.frame(); }

    WebCore::LocalFrameView& frameView()
    {
        WebCore::LocalFrameView* view = frame().view();
        RELEASE_ASSERT(view);
        return *view;
    }

    WebCore::RenderView& renderView()
    {
        WebCore::RenderView* view = document().renderView();
        RELEASE_ASSERT(view);
        return *view;
    }

    WebCore::Element& element(unsigned id) { return m_elements[id].get(); }
    WebCore::StyledElement& styled(unsigned id) { return WTF::downcast<WebCore::StyledElement>(m_elements[id]); }

    unsigned idOf(const WebCore::Element* element) const
    {
        if (!element)
            return 0;
        auto it = m_elementIds.find(element);
        return it == m_elementIds.end() ? 0 : 1 + it->value;
    }

    WebCore::RenderBox* boxOf(unsigned id)
    {
        return WTF::dynamicDowncast<WebCore::RenderBox>(element(id).renderer());
    }

    WebCore::RenderObject* rendererOf(unsigned id)
    {
        return element(id).renderer();
    }

    WTF::Ref<const WebCore::DisplayList::DisplayList> paintToDisplayList(const WebCore::IntRect& dirtyRect)
    {
        WTF::Ref recorder = WebCore::DisplayList::RecorderImpl::create(WebCore::FloatRect(dirtyRect));
        frameView().paintContents(recorder.get(), dirtyRect);
        return recorder->takeDisplayList();
    }

    void relayout() { document().updateLayout(); }

private:
    TestPageHarness m_harness;
    WTF::Vector<WTF::Ref<WebCore::Element>> m_elements;
    WTF::HashMap<const WebCore::Element*, unsigned> m_elementIds;
};

bool benchmarksEnabled()
{
    const char* value = getenv("WEBKIT_RUN_BENCHMARKS");
    return value && *value && *value != '0';
}

// Keeps the optimizer from dropping repeated passes under WEBKIT_RUN_BENCHMARKS=1.
volatile uint64_t renderBlockPaintBenchmarkSink = 0;

template<typename Pass>
void runPaintShape(WTF::ASCIILiteral name, uint64_t expectedChecksum, uint64_t minBytes, unsigned benchmarkPasses, Pass&& pass)
{
    WTF::MonotonicTime start = WTF::MonotonicTime::now();
    PaintPassResult first = pass();
    uint64_t totalBytes = first.bytes;
    if (benchmarksEnabled()) {
        for (unsigned i = 1; i < benchmarkPasses; ++i) {
            PaintPassResult next = pass();
            renderBlockPaintBenchmarkSink = next.checksum;
            totalBytes += next.bytes;
        }
    }
    WTF::Seconds elapsed = WTF::MonotonicTime::now() - start;
    double megabytes = static_cast<double>(totalBytes) / 1e6;
    double rate = elapsed.seconds() > 0 ? megabytes / elapsed.seconds() : 0.0;
    SAFE_PRINTF("%s: %.1f ms %.2f MB/s checksum=%016llx\n", name, elapsed.milliseconds(), rate, static_cast<unsigned long long>(first.checksum));
    fflush(stdout);
    if (minBytes)
        EXPECT_GE(first.bytes, minBytes);
    if (!benchmarksEnabled())
        EXPECT_EQ(first.checksum, expectedChecksum);
}

// Nominal bytes per query/item so MB/s stays on a readable scale across shapes.
constexpr uint64_t kBytesPerBoxQuery = 64;
constexpr uint64_t kBytesPerHitTest = 128;
constexpr uint64_t kBytesPerDisplayListItem = 48;

} // namespace

// Empty test to measure process start-up cost.
TEST(RenderBlockPaintBench, StartUp)
{
}

// Deep and wide block formatting contexts with positive, negative, and self-collapsing margins,
// percentage heights, min/max-height constraints, margin-trim, and mixed writing modes:
// exercises RenderBlock::layoutBlock, RenderBlockFlow::layoutBlock, layoutBlockChildren,
// layoutBlockChild, marginBeforeEstimateForChild, and collapseMargins.
TEST(RenderBlockPaintBench, BlockLayoutAndMarginCollapse)
{
    constexpr uint64_t expectedChecksum = 0xb64221dc2dc00b56ULL;
    PaintMarkupBuilder builder(301);
    WTF::Vector<unsigned> mutatedIds;
    WTF::Vector<unsigned> probeIds;
    WTF::Vector<int> originalMargins;
    WTF::Vector<int> originalHeights;

    builder.open("position:relative;width:780px;"_s);
    for (unsigned section = 0; section < 28; ++section) {
        WTF::ASCIILiteral writingMode = !(section % 7) ? "writing-mode:vertical-rl;height:220px;"_s : "writing-mode:horizontal-tb;"_s;
        WTF::ASCIILiteral marginTrim = !(section % 4) ? "margin-trim:block;"_s : ""_s;
        unsigned outer = builder.open(WTF::makeString(
            "width:740px;padding:"_s, (section % 2) ? "0"_s : "4px 6px"_s,
            ";border-top:"_s, (section % 3) ? "0"_s : "1px solid #333"_s,
            ";margin-top:"_s, 6 + static_cast<int>(section % 5) * 4, "px;margin-bottom:"_s,
            4 + static_cast<int>(section % 4) * 3, "px;"_s, writingMode, marginTrim));
        probeIds.append(outer);

        // Nested auto-height and percentage-height wrappers for margin collapsing across block boundaries.
        builder.open("min-height:48px;max-height:360px;margin-top:10px;margin-bottom:8px;"_s);
        builder.open("margin-top:14px;margin-bottom:-6px;"_s);

        // Self-collapsing empty blocks.
        for (unsigned empty = 0; empty < 3; ++empty)
            builder.leaf(WTF::makeString("margin-top:"_s, 8 + static_cast<int>(empty) * 4, "px;margin-bottom:"_s, 12 - static_cast<int>(empty) * 3, "px;"_s));

        for (unsigned item = 0; item < 16; ++item) {
            int mt = (item % 4 == 2) ? -6 - static_cast<int>(item % 5) * 2 : 4 + static_cast<int>(item % 6) * 3;
            int mb = (item % 5 == 3) ? -4 : 6 + static_cast<int>(item % 4) * 2;
            int h = 10 + static_cast<int>((section * 5 + item * 7) % 24);
            WTF::ASCIILiteral sizing = (item % 2) ? "box-sizing:border-box;"_s : "box-sizing:content-box;"_s;
            unsigned id = builder.leaf(WTF::makeString(
                "width:"_s, 180 + static_cast<int>((item * 29) % 480), "px;height:"_s, h,
                "px;min-height:8px;max-height:42px;margin-top:"_s, mt, "px;margin-bottom:"_s, mb,
                "px;padding:1px 2px;"_s, sizing));
            if (!(item % 4)) {
                mutatedIds.append(id);
                originalMargins.append(mt);
                originalHeights.append(h);
            }
            if (!(item % 3))
                probeIds.append(id);
        }

        // Explicit-height container with percentage-height child blocks.
        builder.open("height:64px;margin-top:6px;margin-bottom:6px;border:1px solid #888;"_s);
        probeIds.append(builder.leaf("height:40%;margin-top:4px;margin-bottom:4px;"_s));
        probeIds.append(builder.leaf("height:35%;min-height:12px;margin-top:-2px;"_s));
        builder.close();

        builder.close();
        builder.close();
        builder.close();
    }
    builder.close();

    PaintScene scene(builder.markup(), builder.count());

    runPaintShape("BlockLayoutAndMarginCollapse"_s, expectedChecksum, probeIds.size() * kBytesPerBoxQuery, 800, [&] {
        PaintBenchDigest digest;
        uint64_t bytes = 0;
        for (bool shifted : { true, false }) {
            for (unsigned i = 0; i < mutatedIds.size(); ++i) {
                int mt = shifted ? (originalMargins[i] >= 0 ? -10 : 18) : originalMargins[i];
                int h = shifted ? originalHeights[i] + 12 : originalHeights[i];
                auto& styled = scene.styled(mutatedIds[i]);
                styled.setInlineStyleProperty(WebCore::CSSPropertyID::MarginTop, WTF::makeString(mt, "px"_s));
                styled.setInlineStyleProperty(WebCore::CSSPropertyID::Height, WTF::makeString(h, "px"_s));
            }
            scene.relayout();
            for (unsigned id : probeIds) {
                auto& element = scene.element(id);
                digest.mixFloatRect(element.boundingClientRect());
                digest.mix(static_cast<uint32_t>(element.offsetTop()));
                digest.mix(static_cast<uint32_t>(element.offsetHeight()));
                bytes += kBytesPerBoxQuery;
            }
            digest.mixIntRect(scene.renderView().documentRect());
        }
        return PaintPassResult { digest.value(), bytes };
    });
}

// Multi-float columns, overhanging floats, clearance, BFC boxes avoiding floats, and shape-outside:
// exercises RenderBlockFlow::insertFloatingBox, placeFloatingBox, positionNewFloats,
// addOverflowFromFloats, and RenderBox::shrinkToAvoidFloats / avoidsFloats.
TEST(RenderBlockPaintBench, BlockFlowFloatsAndClear)
{
    constexpr uint64_t expectedChecksum = 0x6306e326bbf21966ULL;
    PaintMarkupBuilder builder(302);
    WTF::Vector<unsigned> mutatedFloatIds;
    WTF::Vector<int> originalFloatWidths;
    WTF::Vector<int> originalFloatHeights;
    WTF::Vector<unsigned> clearToggleIds;
    WTF::Vector<unsigned> probeIds;

    builder.open("position:relative;width:780px;font:12px/1.3 sans-serif;"_s);
    for (unsigned group = 0; group < 22; ++group) {
        unsigned container = builder.open("width:740px;padding:4px;margin:6px 0;border:1px solid #444;overflow:hidden;"_s);
        probeIds.append(container);

        for (unsigned f = 0; f < 10; ++f) {
            bool isLeft = !(f % 2);
            int w = 48 + static_cast<int>((group * 11 + f * 17) % 96);
            int h = 24 + static_cast<int>((group * 7 + f * 13) % 52);
            WTF::ASCIILiteral shapeOutside = !(f % 5)
                ? "shape-outside:circle(45% at 50% 50%);"_s
                : ((f % 5 == 3) ? "shape-outside:inset(2px round 6px);"_s : ""_s);
            unsigned floatId = builder.leaf(WTF::makeString(
                "float:"_s, isLeft ? "left"_s : "right"_s,
                ";width:"_s, w, "px;height:"_s, h, "px;margin:2px 4px;border:1px solid #666;"_s, shapeOutside));
            if (!(f % 3)) {
                mutatedFloatIds.append(floatId);
                originalFloatWidths.append(w);
                originalFloatHeights.append(h);
            }
            probeIds.append(floatId);

            // Normal-flow block with overhanging float intrusion.
            unsigned flowId = builder.leaf("margin:3px 0;min-height:16px;"_s, "Flow text beside floats."_s);
            probeIds.append(flowId);

            // BFC block that avoids floats (shrinkToAvoidFloats).
            if (!(f % 2)) {
                unsigned bfcId = builder.leaf("overflow:hidden;height:20px;margin:2px 0;border:1px solid #999;"_s);
                probeIds.append(bfcId);
            }

            // Cleared block every 3 floats.
            if (!(f % 3)) {
                WTF::ASCIILiteral clearVal = !(f % 6) ? "left"_s : "both"_s;
                unsigned clearedId = builder.leaf(WTF::makeString("clear:"_s, clearVal, ";height:12px;margin:2px 0;"_s));
                clearToggleIds.append(clearedId);
                probeIds.append(clearedId);
            }
        }
        builder.close();
    }
    builder.close();

    PaintScene scene(builder.markup(), builder.count());

    runPaintShape("BlockFlowFloatsAndClear"_s, expectedChecksum, probeIds.size() * kBytesPerBoxQuery, 300, [&] {
        PaintBenchDigest digest;
        uint64_t bytes = 0;
        for (bool resized : { true, false }) {
            for (unsigned i = 0; i < mutatedFloatIds.size(); ++i) {
                int w = resized ? originalFloatWidths[i] + 34 : originalFloatWidths[i];
                int h = resized ? originalFloatHeights[i] + 18 : originalFloatHeights[i];
                auto& styled = scene.styled(mutatedFloatIds[i]);
                styled.setInlineStyleProperty(WebCore::CSSPropertyID::Width, WTF::makeString(w, "px"_s));
                styled.setInlineStyleProperty(WebCore::CSSPropertyID::Height, WTF::makeString(h, "px"_s));
            }
            for (unsigned i = 0; i < clearToggleIds.size(); ++i) {
                auto& styled = scene.styled(clearToggleIds[i]);
                if (resized)
                    styled.setInlineStyleProperty(WebCore::CSSPropertyID::Clear, WebCore::CSSValueID::Right);
                else
                    styled.setInlineStyleProperty(WebCore::CSSPropertyID::Clear, !(i % 2) ? WebCore::CSSValueID::Left : WebCore::CSSValueID::Both);
            }
            scene.relayout();
            for (unsigned id : probeIds) {
                auto& element = scene.element(id);
                digest.mix(static_cast<uint32_t>(element.offsetLeft()));
                digest.mix(static_cast<uint32_t>(element.offsetTop()));
                digest.mix(static_cast<uint32_t>(element.offsetWidth()));
                digest.mix(static_cast<uint32_t>(element.offsetHeight()));
                if (auto* box = scene.boxOf(id))
                    digest.mixIntRect(box->pixelSnappedAbsoluteClippedOverflowRect());
                bytes += kBytesPerBoxQuery;
            }
            digest.mixIntRect(scene.renderView().documentRect());
        }
        return PaintPassResult { digest.value(), bytes };
    });
}

// Deep and wide trees with overflowing children, negative margins, box-shadows, transforms, and
// mixed horizontal/vertical writing modes: exercises RenderBlockFlow and RenderBox layout and
// visual overflow-rect propagation on relayout.
TEST(RenderBlockPaintBench, OverflowRectPropagation)
{
    constexpr uint64_t expectedChecksum = 0x9f358c8cc4671144ULL;
    PaintMarkupBuilder builder(303);
    WTF::Vector<unsigned> containerIds;
    WTF::Vector<unsigned> mutatedLeafIds;
    WTF::Vector<int> originalWidths;

    builder.open("position:relative;width:780px;"_s);
    for (unsigned branch = 0; branch < 30; ++branch) {
        WTF::ASCIILiteral writingMode = !(branch % 5) ? "writing-mode:vertical-rl;"_s : "writing-mode:horizontal-tb;"_s;
        WTF::ASCIILiteral overflowMode = !(branch % 3) ? "overflow:auto;"_s : ((branch % 3 == 1) ? "overflow:hidden;"_s : "overflow:visible;"_s);
        unsigned outer = builder.open(WTF::makeString(
            "position:relative;width:240px;height:60px;padding:4px;border:1px solid #333;margin:6px;"_s,
            writingMode, overflowMode));
        containerIds.append(outer);

        for (unsigned depth = 0; depth < 5; ++depth) {
            unsigned nested = builder.open("position:relative;width:180px;height:40px;overflow:visible;margin-left:-4px;"_s);
            containerIds.append(nested);
        }
        for (unsigned child = 0; child < 22; ++child) {
            int w = 40 + static_cast<int>((branch * 7 + child * 13) % 160);
            int marginLeft = static_cast<int>((child % 5) * 6) - 12;
            unsigned leaf = builder.leaf(WTF::makeString(
                "width:"_s, w, "px;height:14px;margin-left:"_s, marginLeft,
                "px;box-shadow:6px 4px 8px rgba(0,0,0,0.4);outline:2px solid #444;transform:translateX("_s,
                static_cast<int>(child % 4) * 3, "px);"_s));
            if (!(child % 4)) {
                mutatedLeafIds.append(leaf);
                originalWidths.append(w);
            }
        }
        for (unsigned depth = 0; depth < 5; ++depth)
            builder.close();
        builder.close();
    }
    builder.close();

    PaintScene scene(builder.markup(), builder.count());

    runPaintShape("OverflowRectPropagation"_s, expectedChecksum, containerIds.size() * kBytesPerBoxQuery, 650, [&] {
        PaintBenchDigest digest;
        uint64_t bytes = 0;
        for (bool expanded : { true, false }) {
            for (unsigned i = 0; i < mutatedLeafIds.size(); ++i) {
                int w = expanded ? originalWidths[i] + 90 : originalWidths[i];
                int m = expanded ? -24 : (static_cast<int>(i % 5) * 6 - 12);
                auto& styled = scene.styled(mutatedLeafIds[i]);
                styled.setInlineStyleProperty(WebCore::CSSPropertyID::Width, WTF::makeString(w, "px"_s));
                styled.setInlineStyleProperty(WebCore::CSSPropertyID::MarginLeft, WTF::makeString(m, "px"_s));
            }
            scene.relayout();
            for (unsigned id : containerIds) {
                auto& element = scene.element(id);
                digest.mix(static_cast<uint32_t>(element.scrollWidth()));
                digest.mix(static_cast<uint32_t>(element.scrollHeight()));
                if (auto* box = scene.boxOf(id)) {
                    digest.mixIntRect(box->pixelSnappedAbsoluteClippedOverflowRect());
                    digest.mixLayoutRect(box->blockStartRelativePaddingBoxRect());
                }
                bytes += kBytesPerBoxQuery * 2;
            }
            digest.mixIntRect(scene.renderView().documentRect());
        }
        return PaintPassResult { digest.value(), bytes };
    });
}

// Composited page with shallow (<= 32) and deep (38 > 32) transform chains, viewport-constrained
// fixed layers, and clipped/scrolled ancestors: exercises RenderGeometryMap ancestor walks across
// RenderBlockFlow and RenderBoxModelObject under scroll and composited transform updates.
TEST(RenderBlockPaintBench, RenderGeometryMapWalk)
{
    constexpr uint64_t expectedChecksum = 0x2dabeb9c6d995d08ULL;
    PaintMarkupBuilder builder(304);
    WTF::Vector<unsigned> animatedIds;
    WTF::Vector<unsigned> probeIds;

    builder.open("position:relative;width:780px;height:2400px;"_s);
    probeIds.append(builder.leaf("position:fixed;left:12px;top:12px;width:160px;height:36px;transform:translateZ(0);z-index:10;"_s));

    for (unsigned group = 0; group < 36; ++group) {
        unsigned outer = builder.open(WTF::makeString(
            "position:relative;overflow:hidden;width:720px;height:56px;margin:8px;transform:translate3d("_s,
            (group % 5) * 3, "px,0,0);will-change:transform;"_s));
        if (!(group % 3))
            animatedIds.append(outer);
        probeIds.append(outer);

        for (unsigned depth = 0; depth < 4; ++depth) {
            unsigned nested = builder.open(WTF::makeString(
                "position:relative;left:"_s, 6 + depth * 4, "px;top:2px;transform:translateX("_s,
                2 * depth, "px) scale(0.98);opacity:0.95;"_s));
            probeIds.append(nested);
        }
        for (unsigned child = 0; child < 6; ++child) {
            unsigned leaf = builder.leaf(WTF::makeString(
                "position:absolute;left:"_s, 20 + child * 90, "px;top:6px;width:70px;height:28px;transform:translateZ(0) rotate("_s,
                static_cast<int>(child % 3) - 1, "deg);"_s));
            probeIds.append(leaf);
        }
        for (unsigned depth = 0; depth < 4; ++depth)
            builder.close();
        builder.close();
    }

    constexpr unsigned deepChainDepth = 38;
    for (unsigned depth = 0; depth < deepChainDepth; ++depth) {
        unsigned nested = builder.open(WTF::makeString(
            "position:relative;left:2px;top:1px;overflow:hidden;transform:translate3d("_s,
            (depth % 3) + 1, "px,1px,0);"_s));
        if (!(depth % 6)) {
            animatedIds.append(nested);
            probeIds.append(nested);
        }
    }
    probeIds.append(builder.leaf("position:relative;width:40px;height:20px;transform:translateZ(0);"_s));
    for (unsigned depth = 0; depth < deepChainDepth; ++depth)
        builder.close();
    builder.close();

    WebCore::TestPageOptions options;
    options.configureSettings = [](WebCore::Settings& settings) {
        settings.setAcceleratedCompositingEnabled(true);
    };
    PaintScene scene(builder.markup(), builder.count(), WTF::move(options));
    scene.frameView().enterCompositingMode();
    scene.frameView().updateLayoutAndStyleIfNeededRecursive();
    scene.frameView().flushCompositingStateIncludingSubframes();

    runPaintShape("RenderGeometryMapWalk"_s, expectedChecksum, probeIds.size() * kBytesPerBoxQuery, 550, [&] {
        PaintBenchDigest digest;
        uint64_t bytes = 0;
        constexpr int scrollOffsets[] = { 120, 360, 640, 0 };
        for (int y : scrollOffsets) {
            scene.frameView().setScrollPosition(WebCore::IntPoint(0, y));
            scene.frameView().flushCompositingStateIncludingSubframes();
            digest.mix(scene.renderView().usesCompositing());
            digest.mixIntRect(scene.renderView().documentRect());
            bytes += probeIds.size() * kBytesPerBoxQuery;
        }
        for (bool shifted : { true, false }) {
            for (unsigned i = 0; i < animatedIds.size(); ++i) {
                int dx = shifted ? 17 + static_cast<int>(i % 7) : static_cast<int>((i * 3) % 15);
                scene.styled(animatedIds[i]).setInlineStyleProperty(WebCore::CSSPropertyID::Transform, WTF::makeString("translate3d("_s, dx, "px,0,0)"_s));
            }
            scene.frameView().updateLayoutAndStyleIfNeededRecursive();
            scene.frameView().flushCompositingStateIncludingSubframes();
            for (unsigned i = 0; i < probeIds.size(); i += 4) {
                if (auto* box = scene.boxOf(probeIds[i])) {
                    digest.mixIntRect(box->absoluteBoundingBoxRect(true));
                    digest.mixIntRect(box->pixelSnappedAbsoluteClippedOverflowRect());
                    bytes += kBytesPerBoxQuery * 2;
                }
            }
        }
        return PaintPassResult { digest.value(), bytes };
    });
}

// Grid of boxes with rounded corners, oversized constrained radii, corner-shape curvatures
// (round, bevel, scoop, notch, squircle, superellipse), border-shape path operations, inner
// overflow clipping, box-shadow offset shapes, and outline shapes, painted and hit-tested at
// 1x, 2x, and 3x deviceScaleFactor: exercises BorderShape geometry, snapping, and path paths.
TEST(RenderBlockPaintBench, BorderShapeAndCornerGeometry)
{
    constexpr uint64_t expectedChecksum = 0xc3ad95b20b95caadULL;
    PaintMarkupBuilder builder(305);

    constexpr WTF::ASCIILiteral cornerShapes[] = {
        "corner-shape:round;"_s,
        "corner-shape:bevel;"_s,
        "corner-shape:scoop;"_s,
        "corner-shape:notch;"_s,
        "corner-shape:squircle;"_s,
        "corner-shape:bevel notch squircle scoop;"_s,
        "corner-shape:superellipse(0.5);"_s,
        "corner-shape:superellipse(2);"_s,
    };

    builder.open("position:relative;width:780px;height:580px;overflow:hidden;"_s);
    for (unsigned i = 0; i < 120; ++i) {
        int col = static_cast<int>(i % 12);
        int row = static_cast<int>(i / 12);
        int left = 8 + col * 64;
        int top = 6 + row * 56;
        int r1 = 8 + static_cast<int>((i * 7) % 34); // Oversized radii exercise constrainedRadiiScale.
        int r2 = 6 + static_cast<int>((i * 11) % 28);
        WTF::StringBuilder style;
        style.append("position:absolute;left:"_s, left, "px;top:"_s, top,
            "px;width:54px;height:44px;box-sizing:border-box;overflow:hidden;"_s,
            "border-style:solid;border-width:"_s, 2 + (i % 4), "px "_s, 3 + (i % 3), "px "_s, 2 + ((i + 1) % 4), "px "_s, 1 + (i % 5), "px;"_s,
            "border-color:#246 #468 #68a #8ac;background:#eef;"_s,
            "border-radius:"_s, r1, "px "_s, r2, "px "_s, r1 / 2 + 4, "px "_s, r2 / 2 + 3, "px;"_s,
            cornerShapes[i % std::size(cornerShapes)]);
        if (!(i % 6))
            style.append("box-shadow:3px 2px 4px 1px rgba(0,0,0,0.35), inset 2px 2px 3px rgba(20,40,80,0.25);"_s);
        if (!(i % 5))
            style.append("outline:2px solid #933;outline-offset:2px;"_s);
        if (!(i % 10))
            style.append("border-shape:shape(from 0% 0%, line to 100% 0%, line to 85% 100%, line to 15% 100%, close);"_s);
        builder.open(style.toString());
        builder.leaf("width:100%;height:100%;background:rgba(40,120,200,0.2);"_s);
        builder.close();
    }
    builder.close();

    WebCore::TestPageOptions options;
    options.configureSettings = [](WebCore::Settings& settings) {
        settings.setCSSCornerShapeEnabled(true);
        settings.setCSSBorderShapeEnabled(true);
    };
    PaintScene scene(builder.markup(), builder.count(), WTF::move(options));
    const WebCore::IntRect paintRect(0, 0, 780, 580);

    WTF::Vector<WebCore::IntPoint> hitPoints;
    hitPoints.reserveInitialCapacity(240);
    for (unsigned i = 0; i < 120; ++i) {
        int col = static_cast<int>(i % 12);
        int row = static_cast<int>(i / 12);
        int left = 8 + col * 64;
        int top = 6 + row * 56;
        // Sample near corner and near center of each shaped box.
        hitPoints.append(WebCore::IntPoint(left + 4, top + 4));
        hitPoints.append(WebCore::IntPoint(left + 27, top + 22));
    }

    runPaintShape("BorderShapeAndCornerGeometry"_s, expectedChecksum, 10000, 100, [&] {
        PaintBenchDigest digest;
        uint64_t bytes = 0;
        constexpr float scales[] = { 1.0f, 2.0f, 3.0f };
        const WebCore::HitTestRequest hitRequest(WebCore::HitTestSource::User);
        for (float scale : scales) {
            scene.page().setDeviceScaleFactor(scale);
            WTF::Ref displayList = scene.paintToDisplayList(paintRect);
            digest.mixDisplayList(displayList.get());
            bytes += displayList->items().size() * kBytesPerDisplayListItem;
        }
        scene.page().setDeviceScaleFactor(2.0f);
        for (const auto& point : hitPoints) {
            WebCore::HitTestResult result(point);
            bool hit = scene.document().hitTest(hitRequest, result);
            digest.mix(hit);
            digest.mix(scene.idOf(result.innerNonSharedElement()));
            bytes += kBytesPerHitTest;
        }
        scene.page().setDeviceScaleFactor(1.0f);
        return PaintPassResult { digest.value(), bytes };
    });
}

// Multi-layer backgrounds (repeat, space, round, no-repeat, gradients, clip/origin, attachment,
// root box propagation) and inset/outset box-shadows with blur, spread, and border-radius:
// exercises Paint::BackgroundPainter via LocalFrameView::paintContents into DisplayList::RecorderImpl.
TEST(RenderBlockPaintBench, BackgroundAndBoxShadowPaint)
{
    constexpr uint64_t expectedChecksum = 0xca9e8a839e80eb0dULL;
    PaintMarkupBuilder builder(306);

    constexpr WTF::ASCIILiteral repeatModes[] = {
        "repeat"_s,
        "space"_s,
        "round"_s,
        "no-repeat"_s,
    };
    constexpr WTF::ASCIILiteral clipModes[] = {
        "border-box"_s,
        "padding-box"_s,
        "content-box"_s,
    };
    constexpr WTF::ASCIILiteral attachmentModes[] = {
        "scroll"_s,
        "local"_s,
        "fixed"_s,
    };

    builder.open("position:relative;width:780px;height:580px;overflow:hidden;"_s);
    for (unsigned i = 0; i < 120; ++i) {
        int col = static_cast<int>(i % 10);
        int row = static_cast<int>(i / 10);
        int left = 8 + col * 76;
        int top = 6 + row * 47;
        WTF::ASCIILiteral repeat = repeatModes[i % std::size(repeatModes)];
        WTF::ASCIILiteral clip = clipModes[i % std::size(clipModes)];
        WTF::ASCIILiteral origin = clipModes[(i + 1) % std::size(clipModes)];
        WTF::ASCIILiteral attachment = attachmentModes[i % std::size(attachmentModes)];

        builder.leaf(WTF::makeString(
            "position:absolute;left:"_s, left, "px;top:"_s, top,
            "px;width:66px;height:38px;padding:4px;border:3px solid rgba(30,50,70,0.5);box-sizing:border-box;"_s,
            "border-radius:"_s, (i % 5) * 4, "px;"_s,
            "background-color:rgba(210,225,245,0.85);"_s,
            "background-image:linear-gradient(45deg, rgba(220,40,40,0.45), rgba(40,40,220,0.45)), "_s,
            "radial-gradient(circle at 30% 30%, rgba(255,220,60,0.5), transparent 70%), "_s,
            "repeating-linear-gradient(-45deg, rgba(20,160,80,0.3) 0 4px, transparent 4px 8px);"_s,
            "background-size:18px 14px, 24px 20px, 12px 12px;"_s,
            "background-repeat:"_s, repeat, ", no-repeat, "_s, repeat, ";"_s,
            "background-clip:"_s, clip, ";background-origin:"_s, origin, ";background-attachment:"_s, attachment, ";"_s,
            "box-shadow:3px 4px 6px 1px rgba(0,0,0,0.3), -2px -1px 3px rgba(0,40,90,0.2), inset 2px 3px 4px 1px rgba(255,255,255,0.45), inset -2px -2px 3px rgba(0,0,0,0.25);"_s));
    }
    builder.close();

    WTF::ASCIILiteral rootBackgroundStyle =
        "html { background: linear-gradient(180deg, #f4f7fb, #e2e9f3); } "_s
        "body { background: radial-gradient(circle at 20% 20%, rgba(80,120,200,0.12), transparent 60%); }"_s;
    PaintScene scene(builder.markup(rootBackgroundStyle), builder.count());
    const WebCore::IntRect fullRect(0, 0, 780, 580);
    const WebCore::IntRect subRect(120, 90, 420, 310);

    runPaintShape("BackgroundAndBoxShadowPaint"_s, expectedChecksum, 20000, 1100, [&] {
        PaintBenchDigest digest;
        uint64_t bytes = 0;
        for (const WebCore::IntRect& dirtyRect : { fullRect, subRect }) {
            WTF::Ref displayList = scene.paintToDisplayList(dirtyRect);
            digest.mixDisplayList(displayList.get());
            bytes += displayList->items().size() * kBytesPerDisplayListItem;
        }
        return PaintPassResult { digest.value(), bytes };
    });
}

// All BorderStyle values, double-border stripe width boundaries (1px-7px), translucent and
// mismatched-side borders with rounded corners, plus 9-piece border-image and mask-border slices
// (including overflowing slices triggering scaleSlicesIfNeeded): exercises BorderPainter,
// BorderEdge, and NinePieceImagePainter across 1x and 2x deviceScaleFactor.
TEST(RenderBlockPaintBench, BorderAndNinePiecePaint)
{
    constexpr uint64_t expectedChecksum = 0x08e0add96607224cULL;
    PaintMarkupBuilder builder(307);

    constexpr WTF::ASCIILiteral borderStyles[] = {
        "solid"_s,
        "double"_s,
        "dotted"_s,
        "dashed"_s,
        "groove"_s,
        "ridge"_s,
        "inset"_s,
        "outset"_s,
    };
    constexpr WTF::ASCIILiteral ninePieceRepeats[] = {
        "stretch"_s,
        "repeat"_s,
        "round"_s,
        "space"_s,
    };

    builder.open("position:relative;width:780px;height:580px;overflow:hidden;"_s);
    // 96 styled/translucent/mismatched/double-stripe border boxes.
    for (unsigned i = 0; i < 96; ++i) {
        int col = static_cast<int>(i % 12);
        int row = static_cast<int>(i / 12);
        int left = 8 + col * 64;
        int top = 6 + row * 48;
        WTF::ASCIILiteral styleTop = borderStyles[i % std::size(borderStyles)];
        WTF::ASCIILiteral styleRight = borderStyles[(i + 1) % std::size(borderStyles)];
        WTF::ASCIILiteral styleBottom = borderStyles[(i + 2) % std::size(borderStyles)];
        WTF::ASCIILiteral styleLeft = borderStyles[(i + 3) % std::size(borderStyles)];
        bool isDoubleBoundary = (i < 24);
        int wTop = isDoubleBoundary ? static_cast<int>(1 + (i % 7)) : static_cast<int>(2 + (i % 6));
        int wRight = isDoubleBoundary ? wTop : static_cast<int>(1 + ((i + 2) % 6));
        int wBottom = isDoubleBoundary ? wTop : static_cast<int>(2 + ((i + 3) % 5));
        int wLeft = isDoubleBoundary ? wTop : static_cast<int>(1 + ((i + 4) % 7));
        bool translucent = !(i % 3);

        WTF::StringBuilder style;
        style.append("position:absolute;left:"_s, left, "px;top:"_s, top,
            "px;width:54px;height:38px;box-sizing:border-box;background:#fafafa;"_s,
            "border-width:"_s, wTop, "px "_s, wRight, "px "_s, wBottom, "px "_s, wLeft, "px;"_s);
        if (isDoubleBoundary)
            style.append("border-style:double;"_s);
        else
            style.append("border-style:"_s, styleTop, " "_s, styleRight, " "_s, styleBottom, " "_s, styleLeft, ";"_s);

        if (translucent)
            style.append("border-color:rgba(180,30,30,0.55) rgba(30,150,50,0.55) rgba(30,60,190,0.55) rgba(170,110,20,0.55);"_s);
        else
            style.append("border-color:#b22 #284 #24a #a71;"_s);

        if (!(i % 2))
            style.append("border-radius:"_s, 4 + (i % 5) * 3, "px "_s, 2 + (i % 4) * 3, "px;"_s);

        builder.leaf(style.toString());
    }

    // 32 9-piece border-image and mask-border boxes (normal + overflowing slices).
    for (unsigned i = 0; i < 32; ++i) {
        int col = static_cast<int>(i % 8);
        int row = static_cast<int>(i / 8);
        int left = 8 + col * 96;
        int top = 396 + row * 45;
        WTF::ASCIILiteral hRepeat = ninePieceRepeats[i % std::size(ninePieceRepeats)];
        WTF::ASCIILiteral vRepeat = ninePieceRepeats[(i + 1) % std::size(ninePieceRepeats)];
        bool overflowSlice = !(i % 3);
        int sliceA = overflowSlice ? 34 : 10;
        int sliceB = overflowSlice ? 38 : 12;
        WTF::ASCIILiteral fillKeyword = !(i % 2) ? " fill"_s : ""_s;

        WTF::StringBuilder style;
        style.append("position:absolute;left:"_s, left, "px;top:"_s, top,
            "px;width:86px;height:36px;box-sizing:border-box;border:8px solid transparent;background:#eef2f8;"_s,
            "border-image-source:linear-gradient(135deg, #c33 0%, #3a6 50%, #36c 100%);"_s,
            "border-image-slice:"_s, sliceA, " "_s, sliceB, " "_s, sliceA + 2, " "_s, sliceB + 2, fillKeyword, ";"_s,
            "border-image-width:"_s, overflowSlice ? "24px"_s : "8px"_s, ";"_s,
            "border-image-outset:2px;border-image-repeat:"_s, hRepeat, " "_s, vRepeat, ";"_s);
        if (!(i % 4)) {
            style.append(
                "-webkit-mask-box-image-source:linear-gradient(45deg, #000, rgba(0,0,0,0.4));"_s,
                "-webkit-mask-box-image-slice:8 10 8 10 fill;-webkit-mask-box-image-width:6px;"_s,
                "-webkit-mask-box-image-repeat:"_s, hRepeat, " "_s, vRepeat, ";"_s);
        }
        builder.leaf(style.toString());
    }
    builder.close();

    PaintScene scene(builder.markup(), builder.count());
    const WebCore::IntRect paintRect(0, 0, 780, 580);

    runPaintShape("BorderAndNinePiecePaint"_s, expectedChecksum, 20000, 600, [&] {
        PaintBenchDigest digest;
        uint64_t bytes = 0;
        for (float scale : { 1.0f, 2.0f }) {
            scene.page().setDeviceScaleFactor(scale);
            WTF::Ref displayList = scene.paintToDisplayList(paintRect);
            digest.mixDisplayList(displayList.get());
            bytes += displayList->items().size() * kBytesPerDisplayListItem;
        }
        scene.page().setDeviceScaleFactor(1.0f);
        return PaintPassResult { digest.value(), bytes };
    });
}

// Realistic layered block + multi-column + float + stacking-container + table/table-cell +
// scrollable overflow-control page painted through LocalFrameView::paintContents into
// DisplayList::RecorderImpl: exercises Paint::BlockPainter and Paint::BoxDecorationPainter.
TEST(RenderBlockPaintBench, BlockTreePaintAndDecorations)
{
    constexpr uint64_t expectedChecksum = 0x54a66b890426bbd5ULL;
    PaintMarkupBuilder builder(308);
    WTF::Vector<unsigned> scrollerIds;

    builder.open("position:relative;width:780px;font:12px/1.35 sans-serif;background:#f8f9fb;padding:6px;box-sizing:border-box;"_s);

    // Multi-column sections with column rules and floats.
    for (unsigned mc = 0; mc < 3; ++mc) {
        builder.open("column-count:3;column-gap:14px;column-rule:2px solid #567;border:2px solid #345;border-radius:6px;background:#fff;padding:6px;margin-bottom:8px;"_s);
        for (unsigned p = 0; p < 6; ++p) {
            if (!(p % 3))
                builder.leaf("float:left;width:28px;height:18px;margin:2px 4px;background:#cde;border:1px solid #468;"_s);
            builder.leaf("margin:2px 0;padding:2px;background:#f2f5f9;border-left:2px solid #789;"_s, "Multi-column block paragraph content."_s);
        }
        builder.close();
    }

    // Nested stacking containers with negative/positive z-index and bleed-avoidance rounded boxes.
    builder.open("position:relative;z-index:0;border:2px solid #222;border-radius:8px;background:#e9eef5;padding:6px;margin-bottom:8px;overflow:hidden;"_s);
    for (unsigned s = 0; s < 8; ++s) {
        int z = static_cast<int>(s % 4) - 1;
        builder.open(WTF::makeString(
            "position:relative;z-index:"_s, z, ";display:inline-block;width:170px;height:52px;margin:4px;padding:4px;"_s,
            "border:2px solid #335;border-radius:6px;background:#fff;box-sizing:border-box;opacity:"_s,
            !(s % 3) ? "0.92"_s : "1"_s, ";"_s));
        builder.leaf("float:right;width:24px;height:24px;border:1px solid #668;border-radius:4px;background:#dce;"_s);
        builder.leaf("overflow:hidden;height:36px;"_s, "Stacking block item"_s);
        builder.close();
    }
    builder.close();

    // Tables with separate and collapsed borders, cell backgrounds, and rounded decorations.
    for (unsigned t = 0; t < 2; ++t) {
        WTF::ASCIILiteral collapse = t ? "border-collapse:collapse;"_s : "border-collapse:separate;border-spacing:3px;"_s;
        builder.openTag("table"_s, ""_s, WTF::makeString(
            "width:756px;margin-bottom:8px;border:2px solid #334;border-radius:4px;background:#eef;"_s, collapse));
        for (unsigned row = 0; row < 5; ++row) {
            builder.openTag("tr"_s, ""_s, (row % 2) ? "background:#f6f8fc;"_s : "background:#fff;"_s);
            for (unsigned col = 0; col < 6; ++col) {
                builder.openTag("td"_s, ""_s, WTF::makeString(
                    "border:1px solid #678;padding:3px 5px;background:"_s,
                    !((row + col) % 3) ? "#dde7f5"_s : "#fff"_s, ";"_s));
                if ((row + col) % 4)
                    builder.text("Cell"_s);
                builder.closeTag("td"_s);
            }
            builder.closeTag("tr"_s);
        }
        builder.closeTag("table"_s);
    }

    // Scrollable overflow:auto containers exercising overflow-control painting and bleed avoidance.
    for (unsigned sc = 0; sc < 4; ++sc) {
        unsigned scroller = builder.open(
            "display:inline-block;overflow:auto;width:176px;height:78px;margin:4px;padding:4px;border:2px solid #345;border-radius:6px;background:#fff;box-sizing:border-box;"_s);
        scrollerIds.append(scroller);
        builder.open("width:260px;height:140px;background:linear-gradient(90deg, #f0f4fa, #dce6f5);"_s);
        for (unsigned line = 0; line < 6; ++line)
            builder.leaf("height:18px;margin:2px;border:1px solid #9ab;background:#fff;"_s, "Scrollable row"_s);
        builder.close();
        builder.close();
    }
    builder.close();

    PaintScene scene(builder.markup(), builder.count());
    const WebCore::IntRect paintRect(0, 0, 780, 580);

    runPaintShape("BlockTreePaintAndDecorations"_s, expectedChecksum, 20000, 2600, [&] {
        PaintBenchDigest digest;
        uint64_t bytes = 0;
        for (int scrollOffset : { 0, 48 }) {
            for (unsigned scrollerId : scrollerIds)
                scene.element(scrollerId).setScrollTop(scrollOffset);
            scene.frameView().setScrollPosition(WebCore::IntPoint(0, scrollOffset));
            WTF::Ref displayList = scene.paintToDisplayList(paintRect);
            digest.mixDisplayList(displayList.get());
            bytes += displayList->items().size() * kBytesPerDisplayListItem;
        }
        for (unsigned scrollerId : scrollerIds)
            scene.element(scrollerId).setScrollTop(0);
        scene.frameView().setScrollPosition(WebCore::IntPoint(0, 0));
        return PaintPassResult { digest.value(), bytes };
    });
}

// Remaining spine paths across RenderBox, RenderBoxModelObject, RenderElement, and RenderObject:
// out-of-flow positioned sizing (insets, percentages, min/max, margin:auto), ::before/::after
// pseudo-element style resolution, selection geometry collection, absoluteFocusRingQuads,
// subtreePaintRootRect, and computeRectForRepaint.
TEST(RenderBlockPaintBench, RemainingSpinePaintAndBlock)
{
    constexpr uint64_t expectedChecksum = 0xc3ab267841025a6fULL;
    PaintMarkupBuilder builder(309);
    WTF::Vector<unsigned> positionedIds;
    WTF::Vector<unsigned> pseudoHostIds;
    WTF::Vector<unsigned> selectionContainerIds;
    WTF::Vector<unsigned> repaintTargetIds;

    WTF::ASCIILiteral pseudoStyle =
        ".card::before { content: \"[\"; display: inline-block; padding: 1px 3px; border: 1px solid #456; background: #def; } "_s
        ".card::after { content: \"]\"; display: inline-block; padding: 1px 3px; border: 1px solid #654; background: #fed; } "_s
        ".card.active::before { content: \"*\"; background: #bdf; border-width: 2px; } "_s
        ".card.active::after { content: \"!\"; background: #fdb; border-width: 2px; }"_s;

    builder.open("position:relative;width:780px;height:580px;font:13px/1.35 sans-serif;"_s);
    for (unsigned group = 0; group < 18; ++group) {
        unsigned container = builder.open("position:relative;width:740px;height:74px;margin:4px;padding:6px;border:1px solid #444;overflow:hidden;box-sizing:border-box;"_s);
        repaintTargetIds.append(container);

        // Out-of-flow positioned boxes with inset, percentage, min/max, and margin:auto sizing.
        unsigned absInset = builder.leaf("position:absolute;left:12px;right:480px;top:6px;bottom:34px;min-width:80px;max-width:260px;border:1px solid #357;background:#eef;"_s);
        unsigned absAuto = builder.leaf("position:absolute;left:280px;right:240px;top:0;bottom:0;width:120px;height:28px;margin:auto;border:1px solid #573;background:#efe;"_s);
        unsigned absPercent = builder.leaf("position:absolute;left:68%;top:15%;width:24%;height:55%;min-height:18px;max-height:48px;border:1px solid #735;background:#fee;"_s);
        positionedIds.append(absInset);
        positionedIds.append(absAuto);
        positionedIds.append(absPercent);
        repaintTargetIds.append(absInset);
        repaintTargetIds.append(absPercent);

        // Pseudo-element host with selectable multi-word text for selection & focus-ring queries.
        unsigned host = builder.leafWithClass("card"_s,
            "position:relative;display:inline-block;margin-left:8px;margin-top:34px;padding:2px 4px;outline:1px solid #248;"_s,
            "Selectable block text line for selection geometry and focus ring quads."_s);
        pseudoHostIds.append(host);
        selectionContainerIds.append(host);
        repaintTargetIds.append(host);

        builder.close();
    }
    positionedIds.append(builder.leaf("position:fixed;right:12px;bottom:12px;width:96px;height:24px;border:1px solid #222;background:#ffd;"_s));
    builder.close();

    PaintScene scene(builder.markup(pseudoStyle), builder.count());
    const WebCore::IntRect paintSubRect(0, 0, 780, 260);
    const WebCore::LayoutRect dirtyRect(WebCore::LayoutUnit(2), WebCore::LayoutUnit(2), WebCore::LayoutUnit(24), WebCore::LayoutUnit(16));

    runPaintShape("RemainingSpinePaintAndBlock"_s, expectedChecksum, repaintTargetIds.size() * kBytesPerBoxQuery, 850, [&] {
        PaintBenchDigest digest;
        uint64_t bytes = 0;

        for (bool active : { true, false }) {
            for (unsigned i = 0; i < positionedIds.size(); i += 3) {
                auto& styled = scene.styled(positionedIds[i]);
                styled.setInlineStyleProperty(WebCore::CSSPropertyID::Left, active ? "24px"_s : "12px"_s);
                styled.setInlineStyleProperty(WebCore::CSSPropertyID::Top, active ? "10px"_s : "6px"_s);
            }
            for (unsigned hostId : pseudoHostIds)
                scene.element(hostId).setAttribute(WebCore::HTMLNames::classAttr, active ? WTF::AtomString("card active"_s) : WTF::AtomString("card"_s));

            scene.relayout();

            // Selection geometry collection.
            for (unsigned selId : selectionContainerIds) {
                auto range = WebCore::makeRangeSelectingNodeContents(scene.element(selId));
                auto selection = WebCore::RenderObject::collectSelectionGeometries(range);
                digest.mix(selection.geometries.size());
                for (const auto& geometry : selection.geometries)
                    digest.mixIntRect(geometry.rect());
                auto rawGeometries = WebCore::RenderObject::collectSelectionGeometriesWithoutUnionInteriorLines(range);
                digest.mix(rawGeometries.size());
                auto textQuads = WebCore::RenderObject::absoluteTextQuads(range);
                digest.mix(textQuads.size());
                for (const auto& quad : textQuads)
                    digest.mixFloatQuad(quad);
                bytes += kBytesPerBoxQuery * 3;
            }

            // Focus-ring quads, subtreePaintRootRect, and repaint rect computation.
            WTF::Vector<WebCore::FloatQuad> focusQuads;
            for (unsigned targetId : repaintTargetIds) {
                if (auto* renderer = scene.rendererOf(targetId)) {
                    focusQuads.clear();
                    renderer->absoluteFocusRingQuads(focusQuads);
                    digest.mix(focusQuads.size());
                    for (const auto& quad : focusQuads)
                        digest.mixFloatQuad(quad);

                    WebCore::LayoutRect topLevelRect;
                    digest.mixLayoutRect(renderer->subtreePaintRootRect(topLevelRect));
                    digest.mixLayoutRect(topLevelRect);
                    digest.mixIntRect(renderer->pixelSnappedAbsoluteClippedOverflowRect());
                    renderer->repaintRectangle(dirtyRect, true);
                    bytes += kBytesPerBoxQuery * 3;
                }
            }

            // Paint mutated sub-rect into DisplayList.
            WTF::Ref displayList = scene.paintToDisplayList(paintSubRect);
            digest.mixDisplayList(displayList.get());
            bytes += displayList->items().size() * kBytesPerDisplayListItem;
        }
        return PaintPassResult { digest.value(), bytes };
    });
}

} // namespace TestWebKitAPI
