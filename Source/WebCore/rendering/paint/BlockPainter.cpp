/*
 * Copyright (C) 1999 Lars Knoll (knoll@kde.org)
 *           (C) 1999 Antti Koivisto (koivisto@kde.org)
 *           (C) 2007 David Smith (catfish.man@gmail.com)
 * Copyright (C) 2003-2026 Apple Inc. All rights reserved.
 * Copyright (C) 2014-2016 Google Inc. All rights reserved.
 * Copyright (C) Research In Motion Limited 2010. All rights reserved.
 * Copyright (C) 2026 Samuel Weinig <sam@webkit.org>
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
 */

#include "config.h"
#include "BlockPainter.h"

#include "AccessibilityRegionContext.h"
#include "BorderShape.h"
#include "BoxDecorationPainter.h"
#include "EventRegion.h"
#include "FrameSelection.h"
#include "GraphicsContext.h"
#include "HTMLTextFormControlElement.h"
#include "LayoutIntegrationFlexLayout.h"
#include "LayoutIntegrationLineLayout.h"
#include "LocalFrame.h"
#include "LocalFrameInlines.h"
#include "Logging.h"
#include "MaskPainter.h"
#include "Page.h"
#include "PaintInfo.h"
#include "PaintInfoInlines.h"
#include "RenderBlockFlowInlines.h"
#include "RenderBoxInlines.h"
#include "RenderElementInlines.h"
#include "RenderElementStyleInlines.h"
#include "RenderFlexibleBox.h"
#include "RenderListItem.h"
#include "RenderMathMLOperator.h"
#include "RenderMultiColumnSet.h"
#include "RenderObjectInlines.h"
#include "RenderSVGText.h"
#include "RenderTextControl.h"
#include "RenderView.h"
#include "Settings.h"
#include "StyleComputedStyle+GettersInlines.h"

namespace WebCore {
namespace Paint {

void BlockPainter::adjustPaintInfoForBlockChildren(const RenderBlock& block, PaintInfo& paintInfo)
{
    adjustPaintInfoForBlockChildrenImpl(block, PaintInfoView { paintInfo });
}

bool BlockPainter::isVisualContentClippedOut(const RenderBlock& block, const PaintInfo& paintInfo, const LayoutPoint& adjustedPaintOffset)
{
    return isVisualContentClippedOutImpl(block, ConstPaintInfoView { paintInfo }, adjustedPaintOffset);
}

void BlockPainter::paintOverflowControls(const RenderBlock& block, const PaintInfo& paintInfo, PaintPhase phase, const LayoutPoint& adjustedPaintOffset)
{
    paintOverflowControlsImpl(block, ConstPaintInfoView { paintInfo }, phase, adjustedPaintOffset);
}

void BlockPainter::paint(RenderBlock& block, PaintInfo& paintInfo, const LayoutPoint& paintOffset)
{
    paintImpl(block, PaintInfoView { paintInfo }, paintOffset);
}

PaintInfo BlockPainter::paintInfoForBlockChildren(const RenderBlock& block, const PaintInfo& paintInfo)
{
    PaintInfo paintInfoForChildren(paintInfo);
    adjustPaintInfoForBlockChildren(block, paintInfoForChildren);
    return paintInfoForChildren;
}

void BlockPainter::paintChildren(RenderBlock& block, PaintInfo& paintInfo, const LayoutPoint& scrolledOffset, PaintInfo& paintInfoForChild)
{
    paintChildrenImpl(block, PaintInfoView { paintInfo }, scrolledOffset, PaintInfoView { paintInfoForChild });
}

void BlockPainter::paintChild(RenderBlock& block, PaintInfo& paintInfo, const LayoutPoint& scrolledOffset, RenderBox& child, PaintInfo& paintInfoForChild, PaintBlockType paintType)
{
    paintChildImpl(block, PaintInfoView { paintInfo }, scrolledOffset, child, PaintInfoView { paintInfoForChild }, paintType);
}

void BlockPainter::paintObject(RenderBlock& block, PaintInfo& paintInfo, const LayoutPoint& paintOffset)
{
    paintObjectImpl(block, PaintInfoView { paintInfo }, paintOffset);
}

BlockPainter::ContentsAction BlockPainter::paintBeforeContents(RenderBlock& block, PaintInfo& paintInfo, const LayoutPoint& paintOffset)
{
    return paintBeforeContentsImpl(block, PaintInfoView { paintInfo }, paintOffset);
}

void BlockPainter::paintAfterContents(RenderBlock& block, PaintInfo& paintInfo, const LayoutPoint& paintOffset)
{
    paintAfterContentsImpl(block, PaintInfoView { paintInfo }, paintOffset);
}

void BlockPainter::paintFloat(PaintInfo& paintInfo, RenderBox& floatBox, const LayoutPoint& floatBoxLocation)
{
    paintFloatImpl(PaintInfoView { paintInfo }, floatBox, floatBoxLocation);
}

void BlockPainter::paintInlineChildren(RenderBlock& block, PaintInfo& paintInfo, const LayoutPoint& scrolledOffset)
{
    paintInlineChildrenImpl(block, PaintInfoView { paintInfo }, scrolledOffset);
}

void BlockPainter::paintBlockLevelContentInInline(RenderBlock& block, PaintInfo& paintInfo, const LayoutPoint& paintOffset)
{
    paintBlockLevelContentInInlineImpl(block, PaintInfoView { paintInfo }, paintOffset);
}

RenderBlockFlow* BlockPainter::listItemMarkerBox(const RenderBlock& block)
{
    CheckedPtr listItem = dynamicDowncast<RenderListItem>(block);
    if (!listItem)
        return nullptr;
    return listItem->markerBox();
}

void BlockPainter::paintBox(RenderBox& box, NOESCAPE PaintInfoView paintInfo, LayoutPoint paintOffset)
{
    box.paint(*paintInfo, paintOffset);
}

void BlockPainter::paintMask(RenderBlock& block, NOESCAPE PaintInfoView paintInfo, LayoutPoint paintOffset, bool isClippingMask)
{
    if (isClippingMask)
        MaskPainter { block, *paintInfo, paintOffset }.paintClippingMask();
    else
        MaskPainter { block, *paintInfo, paintOffset }.paintMask();
}

void BlockPainter::paintMultiColumnSetRules(RenderBox& box, NOESCAPE PaintInfoView paintInfo, LayoutPoint childPoint)
{
    downcast<RenderMultiColumnSet>(box).paintColumnRules(*paintInfo, childPoint);
}

void BlockPainter::paintSVGTextInlineChildren(RenderBlock& block, NOESCAPE PaintInfoView paintInfo, LayoutPoint scrolledOffset)
{
    downcast<RenderSVGText>(block).paintInlineChildren(*paintInfo, scrolledOffset);
}

void BlockPainter::takeAccessibilityBounds(RenderBlock& block, NOESCAPE PaintInfoView paintInfo, LayoutPoint paintOffset)
{
    protect((*paintInfo).accessibilityRegionContext())->takeBounds(block, paintOffset);
}

size_t BlockPainter::flexItemCount(const RenderBlock& block)
{
    CheckedPtr flexBox = dynamicDowncast<RenderFlexibleBox>(block);
    return flexBox ? flexBox->flexLayout().flexItems().size() : 0;
}

RenderBox* BlockPainter::flexItemAt(const RenderBlock& block, size_t index)
{
    return downcast<RenderFlexibleBox>(block).flexLayout().flexItems()[index].get();
}

bool BlockPainter::shouldSkipPaintingMathMLChildren(const RenderBlock& block)
{
#if ENABLE(MATHML)
    if (CheckedPtr mathOperator = dynamicDowncast<RenderMathMLOperator>(block); mathOperator && mathOperator->paintsOperatorInsteadOfChildren())
        return true;
    if (CheckedPtr token = dynamicDowncast<RenderMathMLToken>(block); token && token->hasMathVariantGlyph())
        return true;
#else
    UNUSED_PARAM(block);
#endif
    return false;
}

void BlockPainter::paintInlineLayout(RenderBlock& block, NOESCAPE PaintInfoView paintInfo, LayoutPoint scrolledOffset, bool isNonPaintingTraversal)
{
    CheckedPtr blockFlow = dynamicDowncast<RenderBlockFlow>(block);
    if (!blockFlow)
        return;
    CheckedPtr inlineLayout = blockFlow->inlineLayout();
    if (!inlineLayout)
        return;

    bool hasFloats = inlineLayout->hasFloats();
    if ((*paintInfo).phase == PaintPhase::Float && hasFloats) {
        auto paintInfoForChildren = paintInfoForBlockChildren(*blockFlow, *paintInfo);
        for (auto& child : inlineLayout->floatsAndBlockLevelBoxesInTreeOrder()) {
            // Like InlineContentPainter.
            if (!child->isFloating() && !(*paintInfo).shouldPaintWithinRoot(child))
                continue;
            paintChild(*blockFlow, *paintInfo, scrolledOffset, child, paintInfoForChildren);
        }
        return;
    }

    inlineLayout->paint(*paintInfo, scrolledOffset);

    if (isNonPaintingTraversal && hasFloats) {
        for (auto& child : inlineLayout->floatsAndBlockLevelBoxesInTreeOrder()) {
            if (child->isFloating() && !child->hasSelfPaintingLayer())
                paintFloat(*paintInfo, child, blockFlow->blockStartRelativeToPhysicalForChild(child, scrolledOffset));
        }
    }
}

void BlockPainter::paintCaretIfNeeded(const RenderBlock& block, NOESCAPE LentGraphicsContext context, LayoutPoint paintOffset, CaretType type)
{
    if (type == CursorCaret) {
        auto& selection = block.frame().selection();
        if (selection.caretRendererWithoutUpdatingLayout() != &block)
            return;
        if (selection.selection().hasEditableStyle() || block.settings().caretBrowsingEnabled())
            selection.paintCaret(*context, paintOffset);
        return;
    }

    auto& dragCaret = block.page().dragCaretController();
    if (dragCaret.caretRenderer() != &block)
        return;
    if (dragCaret.isContentEditable() || block.settings().caretBrowsingEnabled()) {
        Ref frame = block.frame();
        dragCaret.paintDragCaret(frame.ptr(), *context, paintOffset);
    }
}

bool BlockPainter::isAXCustomColorPhase(PaintPhase phase)
{
#if ENABLE(AX_CUSTOM_COLOR_MODE)
    return phase == PaintPhase::AXCustomColorCollectBackgrounds;
#else
    UNUSED_PARAM(phase);
    return false;
#endif
}

void BlockPainter::recordAXCustomColorBackdropIfNeeded(const RenderBlock& block, NOESCAPE PaintInfoView paintInfo, LayoutPoint paintOffset)
{
#if ENABLE(AX_CUSTOM_COLOR_MODE)
    if ((*paintInfo).phase == PaintPhase::AXCustomColorCollectBackgrounds)
        protect((*paintInfo).axCustomColorBackdropContext())->recordBackdrop(block, FloatRect { LayoutRect(paintOffset, block.borderBoxSize()) }, (*paintInfo).paintBehavior);
#else
    UNUSED_PARAM(block);
    UNUSED_PARAM(paintInfo);
    UNUSED_PARAM(paintOffset);
#endif
}

void BlockPainter::uniteBlockEventRegion(const RenderBlock& block, NOESCAPE PaintInfoView paintInfo, LayoutRect borderRect)
{
    Ref document = block.document();
    CheckedPtr eventRegionContext = (*paintInfo).eventRegionContext();
    auto borderShape = BorderShape::shapeForBorderRect(block.usedStyle(), borderRect);
    LOG_WITH_STREAM(EventRegions, stream << "RenderBlock " << block << " uniting region " << borderShape.deprecatedRoundedRect() << " event listener types " << block.style().eventListenerRegionTypes());
    bool overrideUserModifyIsEditable = block.isRenderTextControl() && protect(downcast<RenderTextControl>(block).textFormControlElement())->isInnerTextElementEditable();
    eventRegionContext->unite(borderShape.deprecatedPixelSnappedRoundedRect(document->deviceScaleFactor()), block, protect(block.style()), overrideUserModifyIsEditable);
}

bool BlockPainter::needsTraverseDescendantsForEventRegion(const RenderBlock& block, NOESCAPE PaintInfoView paintInfo, LayoutRect borderRect, bool needsTraverseDescendants)
{
    UNUSED_PARAM(borderRect);
    Ref document = block.document();
    CheckedPtr eventRegionContext = (*paintInfo).eventRegionContext();
    LOG_WITH_STREAM(EventRegions, stream << "RenderBlock " << block << " needsTraverseDescendants for event region: hasVisualOverflow: " << block.hasVisualOverflow() << " containsFloats: "
        << block.containsFloats() << " border box is outside current region: " << !eventRegionContext->contains(enclosingIntRect(borderRect)) << " needsEventRegionUpdateForNonCompositedFrame:" << block.view().needsEventRegionUpdateForNonCompositedFrame());
#if ENABLE(TOUCH_ACTION_REGIONS)
    needsTraverseDescendants |= document->mayHaveElementsWithNonAutoTouchAction();
    LOG_WITH_STREAM(EventRegions, stream << "  may have touch-action elements: " << document->mayHaveElementsWithNonAutoTouchAction());
#endif
#if ENABLE(WHEEL_EVENT_REGIONS)
    needsTraverseDescendants |= document->hasWheelEventHandlers() || document->mayHaveListBoxes();
    LOG_WITH_STREAM(EventRegions, stream << "  has wheel event handlers: " << document->hasWheelEventHandlers() << " may have list boxes: " << document->mayHaveListBoxes());
#endif
#if ENABLE(EDITABLE_REGION)
    if (!block.isRenderTextControl()) {
        needsTraverseDescendants |= document->mayHaveEditableElements() && protect(block.page())->shouldBuildEditableRegion();
        LOG_WITH_STREAM(EventRegions, stream << "  needs editable event region: " << (document->mayHaveEditableElements() && block.page().shouldBuildEditableRegion()));
    }
#endif
#if ENABLE(INTERACTION_REGIONS_IN_EVENT_REGION)
    needsTraverseDescendants |= block.page().shouldBuildInteractionRegions();
#endif
#if ENABLE(TOUCH_EVENT_REGIONS)
    ASSERT_IMPLIES(!needsTraverseDescendants, !block.hasVisualOverflow() && !block.containsFloats());
    if (!needsTraverseDescendants && document->shouldUseTouchEventRegions() && document->hasTouchEventHandlers()) {
        needsTraverseDescendants = eventRegionContext->mayHaveDescendantTouchEventTargets(block)
            || !eventRegionContext->touchEventListenerRegionsContain(enclosingIntRect(borderRect), block.style().eventListenerRegionTypes());
        LOG_WITH_STREAM(EventRegions, stream << "  needs to traverse descendants for touch event listeners: " << needsTraverseDescendants);
    }
#endif
    return needsTraverseDescendants;
}

} // namespace Paint
} // namespace WebCore
