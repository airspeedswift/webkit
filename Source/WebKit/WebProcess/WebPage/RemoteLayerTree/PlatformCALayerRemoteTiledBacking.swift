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

// The tiled backing layer's properties live in its tile controller, which draws the layer's tiles.
extension WebKit.PlatformCALayerRemoteTiledBacking {
    @cxx
    @implementation
    override func setNeedsDisplay() {
        m_tileController.get().setNeedsDisplay()
    }

    @cxx
    @implementation
    override func isOpaque() -> Bool {
        m_tileController.get().tilesAreOpaque()
    }

    @cxx
    @implementation
    override func setOpaque(_ opaque: Bool) {
        m_tileController.get().setTilesOpaque(opaque)
    }

    @cxx
    @implementation
    override func acceleratesDrawing() -> Bool {
        m_tileController.get().acceleratesDrawing()
    }

    @cxx
    @implementation
    override func setAcceleratesDrawing(_ acceleratesDrawing: Bool) {
        m_tileController.get().setAcceleratesDrawing(acceleratesDrawing)
    }

    @cxx
    @implementation
    override func contentsFormat() -> WebCore.ContentsFormat {
        m_tileController.get().contentsFormat()
    }

    @cxx
    @implementation
    override func setContentsFormat(_ contentsFormat: WebCore.ContentsFormat) {
        m_tileController.get().setContentsFormat(contentsFormat)
    }

    @cxx
    @implementation
    override func contentsScale() -> Float {
        m_tileController.get().contentsScale()
    }

    @cxx
    @implementation
    override func setBorderWidth(_ borderWidth: Float) {
        m_tileController.get().setTileDebugBorderWidth(borderWidth / 2)
    }
}

// The tiled backing layer's dirty rects and debug border, whose C++ virtuals take a reference and forward the value here.
extension WebKit.PlatformCALayerRemoteTiledBacking {
    @cxx
    @implementation
    func setTilesNeedDisplayInRect(_ dirtyRect: WebCore.FloatRect) {
        m_tileController.get().setNeedsDisplayInRect(WebCore.enclosingIntRect(dirtyRect))
    }

    @cxx
    @implementation
    func setTileDebugBorderColor(_ color: WebCore.Color) {
        m_tileController.get().setTileDebugBorderColor(color)
    }

    @cxx
    @implementation
    func setTiledBoundsByValue(_ bounds: WebCore.FloatRect) {
        setBoundsByValue(bounds)
        m_tileController.get().tileCacheLayerBoundsChanged()
    }

    #if HAVE_SUPPORT_HDR_DISPLAY
    @cxx
    @implementation
    override func setNeedsDisplayIfEDRHeadroomExceeds(_ headroom: Float) -> Bool {
        m_tileController.get().setNeedsDisplayIfEDRHeadroomExceeds(headroom)
    }
    #endif
}
