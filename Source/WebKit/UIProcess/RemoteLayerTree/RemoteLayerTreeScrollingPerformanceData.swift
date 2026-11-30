// Copyright (C) 2015 Apple Inc. All rights reserved.
// Copyright (C) 2026 Apple Inc. All rights reserved.
//
// Redistribution and use in source and binary forms, with or without
// modification, are permitted provided that the following conditions
// are met:
// 1. Redistributions of source code must retain the above copyright
//    notice, this list of conditions and the following disclaimer.
// 2. Redistributions in binary form must reproduce the above copyright
//    notice, this list of conditions and the following disclaimer in the
//    documentation and/or other materials provided with the distribution.
//
// THIS SOFTWARE IS PROVIDED BY APPLE INC. AND ITS CONTRIBUTORS ``AS IS''
// AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO,
// THE IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR
// PURPOSE ARE DISCLAIMED. IN NO EVENT SHALL APPLE INC. OR ITS CONTRIBUTORS
// BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR
// CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF
// SUBSTITUTE GOODS OR SERVICES; LOSS OF USE, DATA, OR PROFITS; OR BUSINESS
// INTERRUPTION) HOWEVER CAUSED AND ON ANY THEORY OF LIABILITY, WHETHER IN
// CONTRACT, STRICT LIABILITY, OR TORT (INCLUDING NEGLIGENCE OR OTHERWISE)
// ARISING IN ANY WAY OUT OF THE USE OF THIS SOFTWARE, EVEN IF ADVISED OF
// THE POSSIBILITY OF SUCH DAMAGE.

import QuartzCore
import WebKit_Internal

#if WTF_PLATFORM_IOS_FAMILY
import UIKit
#endif

extension WebKit.RemoteLayerTreeScrollingPerformanceData {
    @cxx
    @implementation
    @MainActor
    func didCommitLayerTree(_ visibleRect: WebCore.FloatRect) {
        // FIXME: maybe we only care about newly created tiles?
        appendBlankPixelCount(ScrollingLogEvent.Filled, UInt64(blankPixelCount(visibleRect)))
        logData()
    }

    @cxx
    @implementation
    @MainActor
    func didScroll(_ visibleRect: WebCore.FloatRect) {
        let pixelCount = blankPixelCount(visibleRect)
        guard pixelCount != 0 || m_lastUnfilledArea != 0 else {
            return
        }
        m_lastUnfilledArea = UInt64(pixelCount)
        appendBlankPixelCount(ScrollingLogEvent.Exposed, UInt64(pixelCount))
        logData()
    }

    @cxx
    @implementation
    func didChangeSynchronousScrollingReasons(_ timestamp: WTF.MonotonicTime, _ scrollingChangeData: UInt64) {
        appendSynchronousScrollingChange(timestamp, scrollingChangeData)
        logData()
    }

    @cxx
    @implementation
    func appendSynchronousScrollingChange(_ timestamp: WTF.MonotonicTime, _ scrollingChangeData: UInt64) {
        m_events.append(consuming: ScrollingLogEvent(timestamp, timestamp, ScrollingLogEvent.SwitchedScrollingMode, scrollingChangeData))
    }

    @cxx
    @implementation
    func logData() {
        if let page = m_drawingArea.get().page() {
            // Iterates a copy: iterating the container in place needs an unsafe for-in.
            let events = m_events
            for event in events {
                let scrollingEvent: WebCore.PerformanceLoggingClient.ScrollingEvent
                switch event.eventType {
                case ScrollingLogEvent.SwitchedScrollingMode:
                    scrollingEvent = .SwitchedScrollingMode
                case ScrollingLogEvent.Exposed:
                    scrollingEvent = .ExposedTilelessArea
                case ScrollingLogEvent.Filled:
                    scrollingEvent = .FilledTile
                default:
                    continue
                }
                page.logScrollingEvent(UInt32(scrollingEvent.rawValue), event.startTime, event.value)
            }
        }
        m_events.clear()
    }

    // MARK: Unfilled area

    @MainActor
    private static func tileGridContainerLayer(in layer: CALayer?, named name: Swift.String) -> CALayer? {
        for sublayer in layer?.sublayers ?? [] {
            if sublayer.name == name {
                return sublayer
            }
            if let foundLayer = tileGridContainerLayer(in: sublayer, named: name) {
                return foundLayer
            }
        }

        #if WTF_PLATFORM_IOS_FAMILY
        if let view = layer?.delegate as? UIView {
            for subview in view.subviews {
                if let foundLayer = tileGridContainerLayer(in: subview.layer, named: name) {
                    return foundLayer
                }
            }
        }
        #endif

        return nil
    }

    @cxx
    @implementation
    @MainActor
    func blankPixelCount(_ visibleRect: WebCore.FloatRect) -> CUnsignedInt {
        let rootLayer = m_drawingArea.get().remoteLayerTreeHost().rootLayer()

        guard
            let tileGridContainer = Self.tileGridContainerLayer(
                in: rootLayer.get(),
                named: WebCore.TileController.tileGridContainerLayerName().description
            )
        else {
            NSLog("Failed to find TileGrid Container Layer")
            return .max
        }

        var visibleRectExcludingToolbar = visibleRect
        if visibleRectExcludingToolbar.y() < 0 {
            visibleRectExcludingToolbar.setY(0)
        }

        var paintedVisibleTileRegion = WebCore.Region()

        for tileLayer in tileGridContainer.sublayers ?? [] {
            if tileLayer.contents == nil {
                continue
            }
            var tileRect = WebCore.FloatRect(tileLayer.convert(tileLayer.bounds, to: tileGridContainer))

            tileRect.intersect(visibleRectExcludingToolbar)

            if !tileRect.isEmpty() {
                paintedVisibleTileRegion.unite(WebCore.Region(WebCore.enclosingIntRect(tileRect)))
            }
        }

        var uncoveredRegion = WebCore.Region(WebCore.enclosingIntRect(visibleRectExcludingToolbar))
        uncoveredRegion.subtract(paintedVisibleTileRegion)

        return CUnsignedInt(truncatingIfNeeded: uncoveredRegion.totalArea())
    }
}
