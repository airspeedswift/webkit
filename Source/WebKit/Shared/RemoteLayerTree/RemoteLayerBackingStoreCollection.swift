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

// Which of a web process's backing stores are live, unparented and reachable in the current flush.

extension WebKit.RemoteLayerBackingStoreCollection {
    @cxx
    @implementation
    func volatilityTimerFired() {
        markAllBackingStoreVolatileFromTimer()
    }
}

extension WebKit.RemoteLayerBackingStoreCollection {
    @cxx
    @implementation
    func backingStoreWasCreated(_ backingStore: WebKit.RemoteLayerBackingStore) {
        addToBackingStoreSet(.Live, backingStore)
    }

    @cxx
    @implementation
    func backingStoreWillBeDestroyed(_ backingStore: WebKit.RemoteLayerBackingStore) {
        removeFromBackingStoreSet(.Live, backingStore)
        removeFromBackingStoreSet(.Unparented, backingStore)
    }

    // The return value says whether the backing store needs to be included in the transaction.
    @cxx
    @implementation
    func backingStoreWillBeDisplayed(_ backingStore: WebKit.RemoteLayerBackingStore) -> Bool {
        assert(m_inLayerFlush)
        addToBackingStoreSet(.ReachableInLatestFlush, backingStore)

        let wasUnparented = backingStoreSetContains(.Unparented, backingStore)

        if backingStore.needsDisplay() || wasUnparented {
            addToBackingStoreSet(.NeedingDisplay, backingStore)
        }

        guard wasUnparented else {
            return false
        }

        addToBackingStoreSet(.Live, backingStore)
        removeFromBackingStoreSet(.Unparented, backingStore)
        return true
    }

    @cxx
    @implementation
    func backingStoreWillBeDisplayedWithRenderingSuppression(_ backingStore: WebKit.RemoteLayerBackingStore) -> Bool {
        assert(m_inLayerFlush)
        addToBackingStoreSet(.ReachableInLatestFlush, backingStore)

        assert(!backingStoreSetContains(.Unparented, backingStore))
        return false
    }

    @cxx
    @implementation
    func backingStoreBecameUnreachable(_ backingStore: WebKit.RemoteLayerBackingStore) {
        guard removeFromBackingStoreSet(.Live, backingStore) else {
            return
        }
        addToBackingStoreSet(.Unparented, backingStore)

        // This will not succeed in marking all buffers as volatile, because the commit unparenting the layer hasn't
        // made it to the UI process yet. The volatility timer will finish marking the remaining buffers later.
        markBackingStoreVolatileAfterReachabilityChange(backingStore)
    }

    @cxx
    @implementation
    func willBuildTransaction() {
        clearBackingStoreSet(.NeedingDisplay)
    }
}

extension WebKit.RemoteLayerBackingStoreCollection {
    /// Calls `body` with each backing store in `set`. `body` must not change `set`.
    private func forEachBackingStore(in set: WebKit.RemoteLayerBackingStoreSet, _ body: (WebKit.RemoteLayerBackingStore) -> Void) {
        var current = nextInBackingStoreSet(set, nil)
        while let backingStore = current {
            body(backingStore)
            current = nextInBackingStoreSet(set, backingStore)
        }
    }

    @cxx
    @implementation
    func prepareBackingStoresNeedingDisplay(_ transaction: WebKit.RemoteLayerTreeTransaction) {
        forEachBackingStore(in: .NeedingDisplay) { backingStore in
            let layer = backingStore.layer()
            layer.notePropertyChanged(.BackingStoreChanged)
            transaction.layerPropertiesChanged(layer)
            backingStore.prepareToDisplay()
        }
    }

    @cxx
    @implementation
    func paintReachableBackingStoreContents() -> Bool {
        var anyNonEmptyDirtyRegion = false
        forEachBackingStore(in: .NeedingDisplay) { backingStore in
            if !backingStore.hasEmptyDirtyRegion() {
                anyNonEmptyDirtyRegion = true
            }
            backingStore.paintContents()
        }
        forEachBackingStore(in: .NeedingDisplay) { backingStore in
            backingStore.flush()
        }
        return anyNonEmptyDirtyRegion
    }

    @cxx
    @implementation
    func willFlushLayers() {
        WebKit.LogChannel.RemoteLayerBuffers().debugLog.log("\nRemoteLayerBackingStoreCollection::willFlushLayers()")

        m_inLayerFlush = true
        clearBackingStoreSet(.ReachableInLatestFlush)
    }

    @cxx
    @implementation
    func willCommitLayerTree(_ transaction: WebKit.RemoteLayerTreeTransaction) {
        assert(m_inLayerFlush)
        var newlyUnreachableLayerIDs = WebKit.PlatformLayerIdentifierVector()
        forEachBackingStore(in: .Live) { backingStore in
            if !backingStoreSetContains(.ReachableInLatestFlush, backingStore) {
                newlyUnreachableLayerIDs.append(consuming: backingStore.layer().layerID())
            }
        }

        transaction.setLayerIDsWithNewlyUnreachableBackingStore(newlyUnreachableLayerIDs)
    }

    @cxx
    @implementation
    func updateUnreachableBackingStores() -> Bool {
        var newlyUnreachableBackingStore: [WebKit.RemoteLayerBackingStore] = []
        forEachBackingStore(in: .Live) { backingStore in
            if !backingStoreSetContains(.ReachableInLatestFlush, backingStore) {
                newlyUnreachableBackingStore.append(backingStore)
            }
        }

        for backingStore in newlyUnreachableBackingStore {
            backingStoreBecameUnreachable(backingStore)
        }

        return !newlyUnreachableBackingStore.isEmpty
    }

    @cxx
    @implementation
    func scheduleVolatilityTimer() {
        if isVolatilityTimerActive() {
            return
        }

        startRepeatingVolatilityTimer()
    }

    @cxx
    @implementation
    func gpuProcessConnectionWasDestroyed() {
        forEachBackingStore(in: .Live) { backingStore in
            backingStore.setNeedsDisplay()
        }

        forEachBackingStore(in: .Unparented) { backingStore in
            backingStore.setNeedsDisplay()
        }
    }
}
