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

extension WebKit.RemoteLayerTreeContext {
    @cxx
    @implementation
    func deviceScaleFactor() -> Float {
        webPage().deviceScaleFactor()
    }

    @cxx
    @implementation
    func useIOSurfaceLosslessCompression() -> WebCore.UseLosslessCompression {
        webPage().isIOSurfaceLosslessCompressionEnabled() ? .Yes : .No
    }

    @cxx
    @implementation
    func drawingAreaIdentifier() -> WebKit.OptionalDrawingAreaIdentifier {
        guard let drawingArea = webPage().drawingArea() else {
            return .init()
        }
        return .init(drawingArea.identifier())
    }

    @cxx
    @implementation
    func displayColorSpace() -> WebKit.OptionalColorSpace {
        guard let drawingArea = webPage().drawingArea() else {
            return .init()
        }
        return drawingArea.displayColorSpace()
    }
}

extension WebKit.RemoteLayerTreeContext {
    @cxx
    @implementation
    func animationDidStart(_ layerID: WebCore.PlatformLayerIdentifier, _ key: WTF.String, _ startTime: WTF.MonotonicTime) {
        m_layersWithAnimations.get(layerID)?.animationStarted(key, startTime)
    }

    @cxx
    @implementation
    func animationDidEnd(_ layerID: WebCore.PlatformLayerIdentifier, _ key: WTF.String) {
        m_layersWithAnimations.get(layerID)?.animationEnded(key)
    }
}

extension WebKit.RemoteLayerTreeContext {
    @cxx
    @implementation
    func layerWillLeaveContext(_ layer: WebKit.PlatformCALayerRemote) {
        let layerID = layer.layerID()

        if let videoLayerID = Optional(fromCxx: m_videoLayers.take(layerID)) {
            willRemoveVideoLayer(videoLayerID)
        }

        _ = m_createdLayers.remove(layerID)
        _ = m_livePlatformLayers.remove(layerID)

        assert(!m_destroyedLayers.contains(layerID))
        m_destroyedLayers.append(consuming: layerID)

        _ = m_layersWithAnimations.remove(layerID)
    }

    @cxx
    @implementation
    func buildTransaction(
        _ transaction: WebKit.RemoteLayerTreeTransaction,
        _ rootLayer: WebCore.PlatformCALayer,
        _ rootFrameID: WebCore.FrameIdentifier
    ) {
        WTF.tracePoint(BuildTransactionStart)
        defer {
            WTF.tracePoint(BuildTransactionEnd)
        }

        // Fails only if the root layer is not a PlatformCALayerRemote.
        guard let rootLayerRemote = Self.platformCALayerRemote(rootLayer).get() else {
            preconditionFailure("buildTransaction with a root layer that is not a PlatformCALayerRemote")
        }
        transaction.setRootLayerID(rootLayerRemote.layerID())
        Self.setRemoteContextHostedIdentifier(transaction, rootFrameID)

        m_currentTransaction = .init(transaction)
        rootLayerRemote.recursiveBuildTransaction(self, transaction)
        let backingStoreCollection = backingStoreCollectionForSwift()
        backingStoreCollection.prepareBackingStoresForDisplay(transaction)
        _ = backingStoreCollection.paintReachableBackingStoreContents()

        m_currentTransaction = .init()

        moveCreatedAndDestroyedLayersToTransaction(transaction)
    }

    @cxx
    @implementation
    func gpuProcessConnectionWasDestroyed() {
        backingStoreCollectionForSwift().gpuProcessConnectionWasDestroyed()
    }

    @cxx
    @implementation
    func layerPropertyChangedWhileBuildingTransaction(_ layer: WebKit.PlatformCALayerRemote) {
        m_currentTransaction.get()?.layerPropertiesChanged(layer)
    }
}
