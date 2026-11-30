/*
 * Copyright (C) 2014-2023 Apple Inc. All rights reserved.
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

#if ENABLE(UI_SIDE_COMPOSITING)

#include "RemoteScrollingCoordinatorTransaction.h"

#include <WebCore/GraphicsLayer.h>
#include <WebCore/ScrollTypes.h>
#include <WebCore/ScrollingStateFixedNode.h>
#include <WebCore/ScrollingStateFrameHostingNode.h>
#include <WebCore/ScrollingStateFrameScrollingNode.h>
#include <WebCore/ScrollingStateOverflowScrollProxyNode.h>
#include <WebCore/ScrollingStateOverflowScrollingNode.h>
#include <WebCore/ScrollingStatePluginHostingNode.h>
#include <WebCore/ScrollingStatePluginScrollingNode.h>
#include <WebCore/ScrollingStatePositionedNode.h>
#include <WebCore/ScrollingStateStickyNode.h>
#include <WebCore/ScrollingStateTree.h>
#include <wtf/text/CString.h>
#include <wtf/text/TextStream.h>

namespace WebKit {
using namespace WebCore;

WTF_MAKE_TZONE_ALLOCATED_IMPL(RemoteScrollingCoordinatorTransaction);

RemoteScrollingCoordinatorTransaction::RemoteScrollingCoordinatorTransaction() = default;

RemoteScrollingCoordinatorTransaction::RemoteScrollingCoordinatorTransaction(std::unique_ptr<WebCore::ScrollingStateTree>&& scrollingStateTree, bool clearScrollLatching, std::optional<WebCore::FrameIdentifier> frameID, bool isFullCommit, FromDeserialization fromDeserialization)
    : m_scrollingStateTree(WTF::move(scrollingStateTree))
    , m_clearScrollLatching(clearScrollLatching)
    , m_isFullCommit(isFullCommit)
    , m_rootFrameID(frameID)
{
    if (!m_scrollingStateTree)
        m_scrollingStateTree = WebCore::ScrollingStateTree::create().moveToUniquePtr();
    if (fromDeserialization == FromDeserialization::Yes)
        CheckedRef { *m_scrollingStateTree }->attachDeserializedNodes();
}

RemoteScrollingCoordinatorTransaction::RemoteScrollingCoordinatorTransaction(RemoteScrollingCoordinatorTransaction&&) = default;

RemoteScrollingCoordinatorTransaction& RemoteScrollingCoordinatorTransaction::operator=(RemoteScrollingCoordinatorTransaction&&) = default;

RemoteScrollingCoordinatorTransaction::~RemoteScrollingCoordinatorTransaction() = default;

// The transaction's description is in RemoteScrollingCoordinatorTransaction.swift.
String RemoteScrollingCoordinatorTransaction::eventTrackingRegionsText(const ScrollingStateFrameScrollingNode& node, int indent)
{
    TextStream ts;
    ts.increaseIndent(indent);
    {
        TextStream::GroupScope group(ts);
        ts << "asynchronous-event-tracking-region"_s;
        for (auto rect : node.eventTrackingRegions().asynchronousDispatchRegion.rects()) {
            ts << '\n';
            ts.writeIndent();
            ts << rect;
        }
    }
    for (const auto& synchronousEventRegion : node.eventTrackingRegions().eventSpecificSynchronousDispatchRegions) {
        TextStream::GroupScope group(ts);
        ts << "synchronous-event-tracking-region for event "_s << EventTrackingRegions::eventName(synchronousEventRegion.key);

        for (auto rect : synchronousEventRegion.value.rects()) {
            ts << '\n';
            ts.writeIndent();
            ts << rect;
        }
    }
    return ts.release();
}

String RemoteScrollingCoordinatorTransaction::referencePropertyText(const ScrollingStateNode& node, ScrollingStateNodeProperty property, int indent)
{
    TextStream ts;
    ts.increaseIndent(indent);
    using enum ScrollingStateNodeProperty;
    switch (property) {
    case Layer:
        ts.dumpProperty("layer"_s, node.layer().layerID());
        break;
    case RequestedScrollPosition:
        ts.dumpProperty("requested-scroll"_s, downcast<ScrollingStateScrollingNode>(node).requestedScrollData());
        break;
    case ScrollContainerLayer:
        ts.dumpProperty("scroll-container-layer"_s, downcast<ScrollingStateScrollingNode>(node).scrollContainerLayer().layerID());
        break;
    case ScrolledContentsLayer:
        ts.dumpProperty("scrolled-contents-layer"_s, downcast<ScrollingStateScrollingNode>(node).scrolledContentsLayer().layerID());
        break;
    case SnapOffsetsInfo: {
        auto& snapOffsetsInfo = downcast<ScrollingStateScrollingNode>(node).snapOffsetsInfo();
        ts.dumpProperty("horizontal snap offsets"_s, snapOffsetsInfo.horizontalSnapOffsets);
        ts.dumpProperty("vertical snap offsets"_s, snapOffsetsInfo.verticalSnapOffsets);
        break;
    }
    case InsetClipLayer:
        ts.dumpProperty("clip-inset-layer"_s, downcast<ScrollingStateFrameScrollingNode>(node).insetClipLayer().layerID());
        break;
    case ContentShadowLayer:
        ts.dumpProperty("content-shadow-layer"_s, downcast<ScrollingStateFrameScrollingNode>(node).contentShadowLayer().layerID());
        break;
    case HeaderLayer:
        ts.dumpProperty("header-layer"_s, downcast<ScrollingStateFrameScrollingNode>(node).headerLayer().layerID());
        break;
    case FooterLayer:
        ts.dumpProperty("footer-layer"_s, downcast<ScrollingStateFrameScrollingNode>(node).footerLayer().layerID());
        break;
    case RelatedOverflowScrollingNodes:
        ts << downcast<ScrollingStatePositionedNode>(node).relatedOverflowScrollingNodes();
        break;
    case LayoutConstraintData:
        ts << downcast<ScrollingStatePositionedNode>(node).layoutConstraints();
        break;
    default:
        ASSERT_NOT_REACHED();
        break;
    }
    return ts.release();
}

#if !defined(NDEBUG) || !LOG_DISABLED
void RemoteScrollingCoordinatorTransaction::dump() const
{
    SAFE_WTFLOGALWAYS("%s", description().utf8());
}
#endif // !defined(NDEBUG) || !LOG_DISABLED

} // namespace WebKit

#endif // ENABLE(UI_SIDE_COMPOSITING)
