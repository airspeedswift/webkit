// Copyright (C) 2013-2021 Apple Inc. All rights reserved.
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

import WebKit_Internal

// The web process's half of a layer's backing store: what needs painting, and in which pixel format.

extension WebKit.RemoteLayerBackingStore {
    @cxx
    @implementation
    func clearBackingStore() {
        m_cleared = true
    }

    @cxx
    @implementation
    func setNeedsDisplay(_ rect: WebCore.IntRect) {
        m_dirtyRegion.unite(WebCore.Region(WebCore.intersection(layerBounds(), rect)))
    }

    @cxx
    @implementation
    func setNeedsDisplay() {
        m_dirtyRegion.unite(WebCore.Region(layerBounds()))
        #if HAVE_SUPPORT_HDR_DISPLAY
        m_maxPaintedEDRHeadroom = 1
        m_maxRequestedEDRHeadroom = 1
        #endif
    }

    #if HAVE_SUPPORT_HDR_DISPLAY
    @cxx
    @implementation
    func setNeedsDisplayIfEDRHeadroomExceeds(_ headroom: Float) -> Bool {
        if m_maxPaintedEDRHeadroom > headroom {
            setNeedsDisplay()
            return true
        }
        let wasTonemapped = m_maxRequestedEDRHeadroom > m_maxPaintedEDRHeadroom
        if m_maxPaintedEDRHeadroom < headroom && wasTonemapped {
            setNeedsDisplay()
            return true
        }
        return false
    }
    #endif

    @cxx
    @implementation
    func layerBounds() -> WebCore.IntRect {
        WebCore.IntRect(WebCore.IntPoint(), WebCore.expandedIntSize(m_parameters.size))
    }

    @cxx
    @implementation
    func pixelFormat() -> WebCore.PixelFormat {
        switch contentsFormat() {
        case .RGBA8:
            return m_parameters.isOpaque ? .BGRX8 : .BGRA8
        #if ENABLE_PIXEL_FORMAT_RGB10
        case .RGBA10:
            return m_parameters.isOpaque ? .RGB10 : .RGB10A8
        #endif
        #if ENABLE_PIXEL_FORMAT_RGBA16F
        case .RGBA16F:
            return .RGBA16F
        #endif
        @unknown default:
            fatalError()
        }
    }

    @cxx
    @implementation
    func bytesPerPixel() -> UInt32 {
        WebCore.contentsFormatBytesPerPixel(contentsFormat(), m_parameters.isOpaque)
    }

    @cxx
    @implementation
    func supportsPartialRepaint() -> Bool {
        #if ENABLE_RE_DYNAMIC_CONTENT_SCALING
        // FIXME: Find a way to support partial repaint for backing store that
        // includes a display list without allowing unbounded memory growth.
        if m_parameters.includeDisplayList == .Yes {
            return false
        }
        #endif
        let maxSmallLayerBackingArea: UInt64 = 64 * 64
        return WebCore.ImageBuffer.calculateBackendSize(m_parameters.size, m_parameters.scale).unclampedArea() > maxSmallLayerBackingArea
    }

    @cxx
    @implementation
    func frontBufferMayBeVolatile() -> Bool {
        guard let bufferSet = m_bufferSet.get() else {
            return false
        }
        return bufferSet.requestedVolatility().contains(.Front)
    }

    @cxx
    @implementation
    func prepareToDisplay() {
        if performDelegatedLayerDisplay() {
            return
        }
        guard let bufferSet = bufferSet() else {
            return
        }
        if !hasFrontBuffer() || !supportsPartialRepaint() {
            setNeedsDisplay()
        }
        dirtyRepaintCounterIfNecessary()
        bufferSet.prepareToDisplay(m_dirtyRegion, supportsPartialRepaint(), hasEmptyDirtyRegion(), drawingRequiresClearedPixels())
        m_contentsBufferHandle = .init()
    }

    @cxx
    @implementation
    func submitDrawingCommands() {
        m_bufferSet.get()?.submitDrawingCommands()
    }

    @cxx
    @implementation
    func flush() {
        if m_needsFlush {
            appendFrontBufferFlusher()
            m_needsFlush = false
        }
    }

    @cxx
    @implementation
    func layerWillBeDisplayed() -> Bool {
        guard let collection = backingStoreCollectionForSwift() else {
            assertionFailure()
            return false
        }
        return collection.backingStoreWillBeDisplayed(self)
    }

    @cxx
    @implementation
    func layerWillBeDisplayedWithRenderingSuppression() -> Bool {
        guard let collection = backingStoreCollectionForSwift() else {
            assertionFailure()
            return false
        }
        return collection.backingStoreWillBeDisplayedWithRenderingSuppression(self)
    }

    @cxx
    @implementation
    func purgeFrontBufferForTesting() {
        backingStoreCollectionForSwift()?.purgeFrontBufferForTesting(self)
    }

    @cxx
    @implementation
    func purgeBackBufferForTesting() {
        backingStoreCollectionForSwift()?.purgeBackBufferForTesting(self)
    }

    @cxx
    @implementation
    func markFrontBufferVolatileForTesting() {
        backingStoreCollectionForSwift()?.markFrontBufferVolatileForTesting(self)
    }

    @cxx
    @implementation
    func hasFrontBuffer() -> Bool {
        if m_contentsBufferHandle.hasValue {
            return true
        }
        return !m_cleared && !(m_bufferSet.get()?.remoteFrontBufferIsMissing() ?? false)
    }
}

// MARK: Dumps

extension WebKit.RemoteLayerBackingStore {
    @cxx
    @implementation
    func dumpText(_ indent: Int32) -> WTF.String {
        var ts = RemoteLayerTreeTextStream(indent: Int(indent))
        let bufferSet = m_bufferSet
        ts.dumpProperty("buffer set", WebKit.textForSwift(bufferSet, indent + 1).description)
        ts.dumpProperty("is opaque", RemoteLayerTreeTextStream.format(isOpaque()))
        #if HAVE_SUPPORT_HDR_DISPLAY
        ts.dumpProperty("requested-headroom", RemoteLayerTreeTextStream.format(Double(m_maxRequestedEDRHeadroom)))
        ts.dumpProperty("painted-headroom", RemoteLayerTreeTextStream.format(Double(m_maxPaintedEDRHeadroom)))
        #endif
        return ts.release
    }

    @cxx
    @implementation
    static func needsDisplayReasonText(_ reason: WebKit.BackingStoreNeedsDisplayReason) -> WTF.String {
        let text: String =
            switch reason {
            case .None: "none"
            case .NoFrontBuffer: "no front buffer"
            case .FrontBufferIsVolatile: "volatile front buffer"
            case .FrontBufferHasNoSharingHandle: "no front buffer sharing handle"
            case .HasDirtyRegion: "has dirty region"
            @unknown default: ""
            }
        return WTF.String(text)
    }
}

extension WebKit.RemoteLayerBackingStoreProperties {
    @cxx
    @implementation
    static func describe(
        _ frontBufferInfo: WebKit.OptionalBufferAndBackendInfo,
        _ backBufferInfo: WebKit.OptionalBufferAndBackendInfo,
        _ secondaryBackBufferInfo: WebKit.OptionalBufferAndBackendInfo,
        _ hasBufferHandle: Bool,
        _ maxRequestedEDRHeadroom: Float,
        _ indent: Int32
    ) -> WTF.String {
        var ts = RemoteLayerTreeTextStream(indent: Int(indent))
        let buffers = [
            ("front buffer", frontBufferInfo),
            ("back buffer", backBufferInfo),
            ("secondaryBack buffer", secondaryBackBufferInfo),
        ]
        for (name, bufferInfo) in buffers {
            ts.group { ts in
                ts.append(name + " ")
                if let bufferInfo = bufferInfo.value {
                    let resourceIdentifier = bufferInfo.resourceIdentifier
                    ts.append(WebKit.textForSwift(resourceIdentifier, Int32(ts.indent)).description)
                    ts.append(" backend generation " + String(bufferInfo.backendGeneration))
                } else {
                    ts.append("none")
                }
            }
        }

        ts.dumpProperty("has buffer handle", RemoteLayerTreeTextStream.format(hasBufferHandle))
        #if HAVE_SUPPORT_HDR_DISPLAY
        ts.dumpProperty("requested-headroom", RemoteLayerTreeTextStream.format(Double(maxRequestedEDRHeadroom)))
        #endif
        return ts.release
    }
}
