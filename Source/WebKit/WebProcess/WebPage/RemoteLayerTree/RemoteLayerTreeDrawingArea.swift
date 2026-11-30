// Copyright (C) 2014-2025 Apple Inc. All rights reserved.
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

extension WebKit.RemoteLayerTreeDrawingArea {
    @cxx
    @implementation
    override func setNeedsDisplay() {
    }

    @cxx
    @implementation
    override func setLayerTreeStateIsFrozen(_ isFrozen: Bool) {
        guard m_isRenderingSuspended != isFrozen else {
            return
        }

        WTF.tracePoint(isFrozen ? LayerTreeFreezeStart : LayerTreeFreezeEnd)
        m_isRenderingSuspended = isFrozen

        if !m_isRenderingSuspended && m_hasDeferredRenderingUpdate {
            m_hasDeferredRenderingUpdate = false
            startRenderingUpdateTimer()
        }
    }

    @cxx
    @implementation
    override func triggerRenderingUpdate() {
        if m_isRenderingSuspended {
            m_hasDeferredRenderingUpdate = true
            return
        }

        startRenderingUpdateTimer()
    }

    @cxx
    @implementation
    override func setViewExposedRect(_ viewExposedRect: WebKit.OptionalFloatRect) {
        m_viewExposedRect = viewExposedRect

        page().localMainFrameView()?.setViewExposedRect(m_viewExposedRect)
    }

    @cxx
    @implementation
    func gpuProcessConnectionWasDestroyed() {
        m_remoteLayerTreeContext.ptr().gpuProcessConnectionWasDestroyed()
    }

    @cxx
    @implementation
    func didCompleteRenderingUpdateDisplayFlush(_ flushSucceeded: Bool) {
        page().didFlushLayerTreeAtTime(WTF.MonotonicTime.now(), flushSucceeded)
    }

    @cxx
    @implementation
    override func delegatedScrollingMode() -> WebCore.DelegatedScrollingMode {
        .DelegatedToNativeScrollView
    }

    @cxx
    @implementation
    override func updateRenderingWithForcedRepaint() {
        if m_isRenderingSuspended {
            return
        }

        page().corePage()?.forceRepaintAllFrames()
        updateRendering()
    }

    @cxx
    @implementation
    override func buildFullLayerTreeState() {
        assert(!m_hasPendingFullStateRequest)

        m_hasPendingFullStateRequest = true
        triggerRenderingUpdateThroughDrawingArea()
    }

    @cxx
    @implementation
    func startRenderingUpdateTimer() {
        if isUpdateRenderingTimerActive() {
            return
        }
        if !hasUpdateStartTime() {
            setUpdateStartTime(WTF.MonotonicTime.now())
        }
        startUpdateRenderingTimer()
    }

    @cxx
    @implementation
    override func dispatchAfterEnsuringDrawing(_ callbackID: IPC.AsyncReplyID) {
        // Assume that if someone is listening for this transaction's completion, that they want it to
        // be a "complete" paint (including images that would normally be asynchronously decoding).
        m_pendingCallbackIDs.append(consuming: callbackID)
        triggerRenderingUpdateThroughDrawingArea()
    }

    @cxx
    @implementation
    override func displayDidRefresh(_ start: WTF.MonotonicTime) {
        // FIXME: This should use a counted replacement for setLayerTreeStateIsFrozen, but
        // the callers of that function are not strictly paired.

        let wasWaitingForBackingStoreSwap = m_waitingForBackingStoreSwap
        m_waitingForBackingStoreSwap = false

        if m_deferredRenderingUpdateWhileWaitingForBackingStoreSwap || (m_isScheduled && !isScheduleRenderingTimerActive()) {
            setUpdateStartTime(start)
            triggerRenderingUpdateThroughDrawingArea()
            m_deferredRenderingUpdateWhileWaitingForBackingStoreSwap = false
            m_isScheduled = false
        } else if wasWaitingForBackingStoreSwap && isUpdateRenderingTimerActive() {
            m_deferredRenderingUpdateWhileWaitingForBackingStoreSwap = true
        } else {
            sendNotifyPendingCommitLayerTreeWithoutTransaction()
        }
    }

    @cxx
    @implementation
    func scheduleRenderingUpdateTimerFired() {
        triggerRenderingUpdateThroughDrawingArea()
        m_isScheduled = false
    }

    @cxx
    @implementation
    override func renderingUpdateFramesPerSecondChanged() {
        // The C++ dereferenced the page without a check; a missing page still stops here.
        guard let page = page().corePage() else {
            preconditionFailure("renderingUpdateFramesPerSecondChanged without a page")
        }
        let preferredFramesPerSecond = page.preferredRenderingUpdateFramesPerSecond()

        if let framesPerSecond = Optional(fromCxx: preferredFramesPerSecond),
            framesPerSecond != Optional(fromCxx: m_preferredFramesPerSecond)
        {
            setPreferredFramesPerSecond(framesPerSecond)
        }

        m_preferredFramesPerSecond = preferredFramesPerSecond
        m_preferredRenderingUpdateInterval = page.preferredRenderingUpdateInterval()
    }

    @cxx
    @implementation
    func updateRendering() {
        if m_isRenderingSuspended {
            m_hasDeferredRenderingUpdate = true
            return
        }

        if m_waitingForBackingStoreSwap {
            m_deferredRenderingUpdateWhileWaitingForBackingStoreSwap = true
            return
        }

        // This function is not reentrant, e.g. a rAF callback may force repaint.
        if m_inUpdateRendering {
            return
        }

        if !hasUpdateStartTime() {
            setUpdateStartTime(WTF.MonotonicTime.now())
        }

        let webPage = page()
        guard webPage.hasRootFrames() else {
            return
        }

        scaleViewToFitDocumentIfNeeded()

        m_inUpdateRendering = true
        defer {
            m_inUpdateRendering = false
        }
        webPage.updateRendering()
        webPage.flushPendingIntrinsicContentSizeUpdate()

        var visibleRect = WebCore.FloatRect(WebCore.FloatPoint(), WebCore.FloatSize(pageSize()))
        if let exposedRect = webPage.localMainFrameView().flatMap({ Optional(fromCxx: $0.viewExposedRect()) }) {
            visibleRect.intersect(exposedRect)
        }

        webPage.finalizeRenderingUpdate(.init())

        willStartRenderingUpdateDisplay()

        // Because our view-relative overlay root layer is not attached to the FrameView's GraphicsLayer tree, we need to flush it manually.
        for index in 0..<m_rootLayers.size() {
            m_rootLayers[index].viewOverlayRootLayer.get()?.flushCompositingState(visibleRect)
        }

        commitRenderingUpdate()
    }

    @cxx
    @implementation
    override func adoptLayersFromDrawingArea(_ oldDrawingArea: WebKit.DrawingArea) {
        // The C++ downcast was unchecked; a drawing area of another type stops here.
        guard let oldArea = Self.remoteLayerTreeDrawingArea(oldDrawingArea).get() else {
            preconditionFailure("adoptLayersFromDrawingArea from a drawing area of another type")
        }
        m_remoteLayerTreeContext.ptr().adoptLayersFromContext(oldArea.m_remoteLayerTreeContext.ptr())

        // RenderLayerCompositor::setIsInWindow() bails out while m_rootLayerAttachment is set, so a page that already
        // attached to the old drawing area never attaches to the new one; take the attachment over here.
        for oldIndex in 0..<oldArea.m_rootLayers.size() {
            guard let index = rootLayerIndex(oldArea.m_rootLayers[oldIndex].frameID) else {
                continue
            }
            assert(m_rootLayers[index].contentLayer.get() == nil)
            m_rootLayers[index].contentLayer = oldArea.m_rootLayers[oldIndex].contentLayer
            oldArea.m_rootLayers[oldIndex].contentLayer = .init()

            // Unlike the root layer, a view overlay can already be attached here: updatePreferences() runs
            // first and DebugPageOverlays::settingsChanged() reaches the chrome client synchronously.
            if oldArea.m_rootLayers[oldIndex].viewOverlayRootLayer.get() != nil {
                m_rootLayers[index].viewOverlayRootLayer = oldArea.m_rootLayers[oldIndex].viewOverlayRootLayer
                oldArea.m_rootLayers[oldIndex].viewOverlayRootLayer = .init()
            }
            // The size comes from mainFrameContentSizeChanged(), which a restore need not produce again.
            m_rootLayers[index].layer.ptr().setSize(Self.layerSize(oldArea.m_rootLayers[oldIndex].layer.ptr()))
        }

        updateRootLayers()
        triggerRenderingUpdateThroughDrawingArea()
    }

    @cxx
    @implementation
    func updateWebPageGeometry(_ viewSize: WebCore.IntSize) {
        let webPage = page()
        let maximumSize = webPage.sizeToContentAutoSizeMaximumSize()
        if webPage.minimumSizeForAutoLayout().width() == 0 || webPage.autoSizingShouldExpandToViewHeight()
            || (maximumSize.width() == 0 && maximumSize.height() == 0)
        {
            webPage.setSize(viewSize)
        }

        if webPage.autoSizingShouldExpandToViewHeight(), let frameView = webPage.localMainFrameView() {
            frameView.setAutoSizeFixedMinimumHeight(viewSize.height())
        }

        webPage.layoutIfNeeded()

        triggerRenderingUpdateThroughDrawingArea()
    }

    @cxx
    @implementation
    override func scheduleRenderingUpdate() -> Bool {
        if m_isScheduled {
            return true
        }

        WTF.tracePoint(RemoteLayerTreeScheduleRenderingUpdate, m_waitingForBackingStoreSwap ? 1 : 0)

        m_isScheduled = true

        guard Optional(fromCxx: m_preferredFramesPerSecond) != nil else {
            startScheduleRenderingTimer()
            return true
        }
        if !displayDidRefreshIsPending() {
            triggerRenderingUpdateOnMainRunLoop()
        }
        return true
    }

    private func rootLayerIndex(_ frameID: WebCore.FrameIdentifier) -> Int? {
        for index in 0..<m_rootLayers.size() where m_rootLayers[index].frameID.toUInt64() == frameID.toUInt64() {
            return index
        }
        assertionFailure()
        return nil
    }

    // Swift cannot call its own implementation of a C++ override, so the call goes through the base class.
    private func triggerRenderingUpdateThroughDrawingArea() {
        let drawingArea: WebKit.DrawingArea = self
        drawingArea.triggerRenderingUpdate()
    }
}

extension WebKit.RemoteLayerTreeDrawingArea {
    @cxx
    @implementation
    func updateRootLayers() {
        for index in 0..<m_rootLayers.size() {
            var children = WebKit.GraphicsLayerVector()
            if let contentLayer = m_rootLayers[index].contentLayer.get() {
                children.append(consuming: .init(contentLayer))
                if let viewOverlayRootLayer = m_rootLayers[index].viewOverlayRootLayer.get() {
                    children.append(consuming: .init(viewOverlayRootLayer))
                }
            }
            _ = m_rootLayers[index].layer.ptr().setChildren(consuming: children)
        }
    }
}

extension WebKit.RemoteLayerTreeDrawingArea {
    @cxx
    @implementation
    override func setRootCompositingLayer(_ frame: WebCore.Frame, _ rootGraphicsLayer: WebCore.GraphicsLayer?) {
        for index in 0..<m_rootLayers.size() where m_rootLayers[index].frameID.toUInt64() == frame.frameID().toUInt64() {
            m_rootLayers[index].contentLayer = .init(rootGraphicsLayer)
        }
        updateRootLayers()
        triggerRenderingUpdateThroughDrawingArea()
    }
}
