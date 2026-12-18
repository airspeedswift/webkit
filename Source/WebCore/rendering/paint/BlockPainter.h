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

#pragma once

#include "LayoutPoint.h"
#include "PaintPhase.h"
#include "RenderBlock.h"
#include <wtf/CheckedPtr.h>
#include <wtf/CheckedRef.h>
#include <wtf/OptionSet.h>
#include <wtf/SwiftBridging.h>
#include <wtf/Vector.h>

namespace WebCore {

class ConstPaintInfoView;
class LentGraphicsContext;
class PaintInfoView;
class RenderBlockFlow;
class RenderBox;
struct GraphicsDropShadow;
struct PaintInfo;

namespace LayoutIntegration {
class LineLayout;
}

namespace Paint {

// The static functions paint one block. paint() walks the block's subtree with PaintOrderIterator
// when the subtree can be iterated, using a BlockPainter instance for the walk.
class BlockPainter {
public:
    static void paint(RenderBlock&, PaintInfo&, const LayoutPoint& paintOffset);
    static void paintObject(RenderBlock&, PaintInfo&, const LayoutPoint& paintOffset);

    enum class ContentsAction : uint8_t { Paint, Skip, Stop };
    // The parts of paintObject() before and after the contents.
    static ContentsAction paintBeforeContents(RenderBlock&, PaintInfo&, const LayoutPoint& paintOffset);
    static void paintAfterContents(RenderBlock&, PaintInfo&, const LayoutPoint& paintOffset);

    static void paintInlineChildren(RenderBlock&, PaintInfo&, const LayoutPoint& scrolledOffset);
    static void paintChildren(RenderBlock&, PaintInfo&, const LayoutPoint& scrolledOffset, PaintInfo& paintInfoForChildren);

    enum class PaintBlockType : bool { Block, StackingContainer };
    static void paintChild(RenderBlock&, PaintInfo&, const LayoutPoint& scrolledOffset, RenderBox&, PaintInfo& paintInfoForChild, PaintBlockType = PaintBlockType::Block);
    static void paintFloat(PaintInfo&, RenderBox&, const LayoutPoint& floatBoxLocation);

    static void paintBlockLevelContentInInline(RenderBlock&, PaintInfo&, const LayoutPoint& paintOffset);

    static PaintInfo paintInfoForBlockChildren(const RenderBlock&, const PaintInfo&);
    static void adjustPaintInfoForBlockChildren(const RenderBlock&, PaintInfo&);

    // Whether the containing block skips the child when painting its children in normal flow, because it is painted elsewhere or not at all.
    static bool isExcludedFromNormalFlowPainting(const RenderBox&);

    static bool isNonPaintingTraversalPhase(PaintPhase);
    static bool isVisualContentClippedOut(const RenderBlock&, const PaintInfo&, const LayoutPoint& adjustedPaintOffset);
    static void paintOverflowControls(const RenderBlock&, const PaintInfo&, PaintPhase, const LayoutPoint& adjustedPaintOffset);

private:
    static void adjustPaintInfoForBlockChildrenImpl(const RenderBlock&, NOESCAPE PaintInfoView);
    static bool isVisualContentClippedOutImpl(const RenderBlock&, NOESCAPE ConstPaintInfoView, LayoutPoint);
    static void paintOverflowControlsImpl(const RenderBlock&, NOESCAPE ConstPaintInfoView, PaintPhase, LayoutPoint);
    static void paintImpl(RenderBlock&, NOESCAPE PaintInfoView, LayoutPoint);
    static void paintObjectImpl(RenderBlock&, NOESCAPE PaintInfoView, LayoutPoint);
    static ContentsAction paintBeforeContentsImpl(RenderBlock&, NOESCAPE PaintInfoView, LayoutPoint);
    static void paintAfterContentsImpl(RenderBlock&, NOESCAPE PaintInfoView, LayoutPoint);
    static void paintInlineChildrenImpl(RenderBlock&, NOESCAPE PaintInfoView, LayoutPoint);
    static void paintChildrenImpl(RenderBlock&, NOESCAPE PaintInfoView, LayoutPoint, NOESCAPE PaintInfoView);
    static void paintChildImpl(RenderBlock&, NOESCAPE PaintInfoView, LayoutPoint, RenderBox&, NOESCAPE PaintInfoView, PaintBlockType);
    static void paintFloatImpl(NOESCAPE PaintInfoView, RenderBox&, LayoutPoint);
    static void paintBlockLevelContentInInlineImpl(RenderBlock&, NOESCAPE PaintInfoView, LayoutPoint);

    // FIXME: Remove these C++ helpers once RenderFlexibleBox, LineLayout, Caret, and event-region logging are directly importable in Swift.
    static RenderBlockFlow* listItemMarkerBox(const RenderBlock&);
    static void paintBox(RenderBox&, NOESCAPE PaintInfoView, LayoutPoint);
    static void paintMask(RenderBlock&, NOESCAPE PaintInfoView, LayoutPoint, bool isClippingMask);
    static void paintMultiColumnSetRules(RenderBox&, NOESCAPE PaintInfoView, LayoutPoint);
    static void paintSVGTextInlineChildren(RenderBlock&, NOESCAPE PaintInfoView, LayoutPoint);
    static void takeAccessibilityBounds(RenderBlock&, NOESCAPE PaintInfoView, LayoutPoint);
    static size_t flexItemCount(const RenderBlock&);
    static RenderBox* flexItemAt(const RenderBlock&, size_t);
    static bool shouldSkipPaintingMathMLChildren(const RenderBlock&);
    static void paintInlineLayout(RenderBlock&, NOESCAPE PaintInfoView, LayoutPoint, bool isNonPaintingTraversal);
    static void paintCaretIfNeeded(const RenderBlock&, NOESCAPE LentGraphicsContext, LayoutPoint, CaretType);
    static bool isAXCustomColorPhase(PaintPhase);
    static void recordAXCustomColorBackdropIfNeeded(const RenderBlock&, NOESCAPE PaintInfoView, LayoutPoint);
    static void uniteBlockEventRegion(const RenderBlock&, NOESCAPE PaintInfoView, LayoutRect);
    static bool needsTraverseDescendantsForEventRegion(const RenderBlock&, NOESCAPE PaintInfoView, LayoutRect, bool alreadyNeedsTraverse);
} SWIFT_PRIVATE_FILEID("WebCore/BlockPainter.swift");

} // namespace Paint
} // namespace WebCore
