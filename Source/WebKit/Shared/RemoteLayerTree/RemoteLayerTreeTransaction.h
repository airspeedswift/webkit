/*
 * Copyright (C) 2012-2023 Apple Inc. All rights reserved.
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

#pragma once

#include "DrawingAreaInfo.h"
#include "PlatformCAAnimationRemote.h"
#include "PlaybackSessionContextIdentifier.h"
#include "RemoteLayerBackingStore.h"
#include <WebCore/FloatPoint3D.h>
#include <WebCore/FloatSize.h>
#include <WebCore/HTMLMediaElementIdentifier.h>
#include <WebCore/MediaPlayerEnums.h>
#include <WebCore/PlatformCALayer.h>
#include <WebCore/ScrollTypes.h>
#include <wtf/CheckedPtr.h>
#include <wtf/HashMap.h>
#include <wtf/HashSet.h>
#include <wtf/TZoneMalloc.h>
#include <wtf/UniqueRef.h>
#include <wtf/text/StringHash.h>
#include <wtf/text/WTFString.h>

#if ENABLE(THREADED_ANIMATIONS)
#include <WebCore/AcceleratedEffectStackUpdater.h>
#endif

#if ENABLE(MODEL_ELEMENT)
#include <WebCore/Model.h>
#endif

#if ENABLE(MODEL_PROCESS)
#include <WebCore/ModelContext.h>
#endif

#if ENABLE(MACH_PORT_LAYER_HOSTING)
#include <wtf/MachSendRightAnnotated.h>
#endif

namespace WebKit {

struct LayerProperties;
typedef HashMap<WebCore::PlatformLayerIdentifier, UniqueRef<LayerProperties>> LayerPropertiesMap;

struct ChangedLayers {
    HashSet<Ref<PlatformCALayerRemote>> changedLayers; // Only used in the Web process.
    LayerPropertiesMap changedLayerProperties; // Only used in the UI process.

    ChangedLayers();
    ChangedLayers(ChangedLayers&&);
    ChangedLayers& operator=(ChangedLayers&&);
    ChangedLayers(LayerPropertiesMap&&);
    ~ChangedLayers();
};

class SWIFT_PRIVATE_FILEID("WebKit/RemoteLayerTreeTransaction.swift") __attribute__((swift_attr("~Sendable"))) RemoteLayerTreeTransaction final : public CanMakeCheckedPtr<RemoteLayerTreeTransaction> {
    WTF_MAKE_TZONE_ALLOCATED(RemoteLayerTreeTransaction);
    WTF_OVERRIDE_DELETE_FOR_CHECKED_PTR(RemoteLayerTreeTransaction);
public:
    struct LayerCreationProperties {
        struct NoAdditionalData { };
        struct CustomData {
            uint32_t hostingContextID { 0 };
#if ENABLE(MACH_PORT_LAYER_HOSTING)
            std::optional<WTF::MachSendRightAnnotated> sendRightAnnotated;
#endif
            float hostingDeviceScaleFactor { 1 };
            bool preservesFlip { false };
        };
        struct VideoElementData {
            WebCore::HTMLMediaElementIdentifier playerIdentifier;
            WebCore::FloatSize initialSize;
            WebCore::FloatSize naturalSize;
        };
        using AdditionalData = Variant<
            NoAdditionalData, // PlatformCALayerRemote and PlatformCALayerRemoteTiledBacking
            CustomData, // PlatformCALayerRemoteCustom
#if ENABLE(MODEL_ELEMENT)
            Ref<WebCore::Model>, // PlatformCALayerRemoteModelHosting
#if ENABLE(MODEL_PROCESS)
            Ref<WebCore::ModelContext>, // PlatformCALayerRemoteCustom
#endif
#endif
            WebCore::LayerHostingContextIdentifier // PlatformCALayerRemoteHost
        >;

        Markable<WebCore::PlatformLayerIdentifier> layerID;
        WebCore::PlatformCALayer::LayerType type { WebCore::PlatformCALayer::LayerType::LayerTypeLayer };
        std::optional<VideoElementData> videoElementData;
        AdditionalData additionalData;

        LayerCreationProperties();
        LayerCreationProperties(Markable<WebCore::PlatformLayerIdentifier>, WebCore::PlatformCALayer::LayerType, std::optional<VideoElementData>&&, AdditionalData&&);
        LayerCreationProperties(LayerCreationProperties&&);
        LayerCreationProperties& operator=(LayerCreationProperties&&);

        std::optional<WebCore::LayerHostingContextIdentifier> hostIdentifier() const;
        uint32_t hostingContextID() const;
#if ENABLE(MACH_PORT_LAYER_HOSTING)
        std::optional<WTF::MachSendRightAnnotated> sendRightAnnotated() const;
#endif
        bool preservesFlip() const;
        float hostingDeviceScaleFactor() const;
        String modelTextForSwift() const;

#if ENABLE(MODEL_PROCESS)
        RefPtr<WebCore::ModelContext> modelContext() const;
#endif
    };

    RemoteLayerTreeTransaction();
    ~RemoteLayerTreeTransaction();

    std::optional<WebCore::PlatformLayerIdentifier> rootLayerID() const { return m_rootLayerID.asOptional(); }
    NODELETE void setRootLayerID(WebCore::PlatformLayerIdentifier);
    void copyRootStateFrom(const RemoteLayerTreeTransaction&);
    void layerPropertiesChanged(PlatformCALayerRemote&);
    void setCreatedLayers(Vector<LayerCreationProperties>);
    void setDestroyedLayerIDs(Vector<WebCore::PlatformLayerIdentifier>);
    void setLayerIDsWithNewlyUnreachableBackingStore(Vector<WebCore::PlatformLayerIdentifier>);

    String description() const; // RemoteLayerTreeTransaction.swift
#if !defined(NDEBUG) || !LOG_DISABLED
    void dump() const;
#endif
    
    NODELETE bool hasAnyLayerChanges() const;
    // FIXME: Remove when Swift can read a HashSet of Ref (not yet SWIFT_ESCAPABLE).
    bool hasChangedLayers() const { return m_changedLayers.changedLayers.size() || m_changedLayers.changedLayerProperties.size(); }

    const Vector<LayerCreationProperties>& createdLayers() const LIFETIME_BOUND { return m_createdLayers; }
    const Vector<WebCore::PlatformLayerIdentifier>& destroyedLayers() const LIFETIME_BOUND { return m_destroyedLayerIDs; }
    const Vector<WebCore::PlatformLayerIdentifier>& layerIDsWithNewlyUnreachableBackingStore() const LIFETIME_BOUND { return m_layerIDsWithNewlyUnreachableBackingStore; }
    // Swift reads these lists by index: it does not import the lifetime-bound references above.
    size_t createdLayerCountForSwift() const { return m_createdLayers.size(); }
    size_t destroyedLayerCountForSwift() const { return m_destroyedLayerIDs.size(); }
    WebCore::PlatformLayerIdentifier destroyedLayerIDForSwift(size_t index) const { return m_destroyedLayerIDs[index]; }
    Vector<WebCore::PlatformLayerIdentifier> destroyedLayerIDsForSwift() const { return m_destroyedLayerIDs; }
    struct CreatedLayerIndex {
        size_t value;
    };
    const LayerCreationProperties& operator[](CreatedLayerIndex index) const LIFETIME_BOUND { return m_createdLayers[index.value]; }
    size_t newlyUnreachableLayerCountForSwift() const { return m_layerIDsWithNewlyUnreachableBackingStore.size(); }
    WebCore::PlatformLayerIdentifier newlyUnreachableLayerIDForSwift(size_t index) const { return m_layerIDsWithNewlyUnreachableBackingStore[index]; }

    NODELETE HashSet<Ref<PlatformCALayerRemote>>& changedLayers() LIFETIME_BOUND;

    NODELETE const LayerPropertiesMap& changedLayerProperties() const LIFETIME_BOUND;
    NODELETE LayerPropertiesMap& changedLayerProperties() LIFETIME_BOUND;

    // Swift reads the changed layers through these, in the map's order, as commitLayerTree() notes them before Swift runs.
    // FIXME: Delete when Swift can iterate LayerPropertiesMap.
    struct ChangedLayerIndex {
        size_t value;
    };
    SWIFT_UNSAFE void noteChangedLayerForSwift(WebCore::PlatformLayerIdentifier, const LayerProperties&);
    // description() reads the changed layers sorted by layer ID, and does not change the list above.
    Vector<WebCore::PlatformLayerIdentifier> sortedChangedLayerIDsForSwift() const;
    const LayerProperties& operator[](WebCore::PlatformLayerIdentifier layerID) const LIFETIME_BOUND { return changedLayerPropertiesForSwift(layerID); }
    const LayerProperties& changedLayerPropertiesForSwift(WebCore::PlatformLayerIdentifier) const LIFETIME_BOUND;
    size_t changedLayerCountForSwift() const
    {
        ASSERT(m_changedLayersForSwift.size() == m_changedLayers.changedLayerProperties.size());
        return m_changedLayersForSwift.size();
    }
    WebCore::PlatformLayerIdentifier changedLayerIDForSwift(ChangedLayerIndex index) const
    {
        RELEASE_ASSERT(index.value < m_changedLayersForSwift.size());
        return m_changedLayersForSwift[index.value].first;
    }
    const LayerProperties& operator[](ChangedLayerIndex index) const LIFETIME_BOUND { return changedLayerPropertiesForSwift(index); }
    const LayerProperties& changedLayerPropertiesForSwift(ChangedLayerIndex index) const LIFETIME_BOUND
    {
        RELEASE_ASSERT(index.value < m_changedLayersForSwift.size());
        return *m_changedLayersForSwift[index.value].second;
    }

    void setRemoteContextHostedIdentifier(Markable<WebCore::LayerHostingContextIdentifier> identifier) { m_remoteContextHostedIdentifier = identifier; }
    Markable<WebCore::LayerHostingContextIdentifier> remoteContextHostedIdentifier() const { return m_remoteContextHostedIdentifier; }

    WebCore::IntSize contentsSize() const { return m_contentsSize; }
    void setContentsSize(const WebCore::IntSize& size) { m_contentsSize = size; };

    WebCore::IntSize scrollGeometryContentSize() const { return m_scrollGeometryContentSize; }
    void setScrollGeometryContentSize(const WebCore::IntSize& size) { m_scrollGeometryContentSize = size; };

    WebCore::IntPoint scrollOrigin() const { return m_scrollOrigin; }
    void setScrollOrigin(const WebCore::IntPoint& origin) { m_scrollOrigin = origin; };

    WebCore::IntPoint scrollPosition() const { return m_scrollPosition; }
    void setScrollPosition(WebCore::IntPoint p) { m_scrollPosition = p; }

#if ENABLE(THREADED_ANIMATIONS)
    const WebCore::AcceleratedTimelinesUpdate& timelinesUpdate() const LIFETIME_BOUND { return m_timelinesUpdate; }
    void setTimelinesUpdate(WebCore::AcceleratedTimelinesUpdate&& timelinesUpdate) { m_timelinesUpdate = WTF::move(timelinesUpdate); }
#endif

private:
    friend struct IPC::ArgumentCoder<RemoteLayerTreeTransaction>;

    Markable<WebCore::PlatformLayerIdentifier> m_rootLayerID;
    ChangedLayers m_changedLayers;
    Vector<std::pair<WebCore::PlatformLayerIdentifier, const LayerProperties*>> m_changedLayersForSwift; // Only used in the UI process.

    Markable<WebCore::LayerHostingContextIdentifier> m_remoteContextHostedIdentifier;

    Vector<LayerCreationProperties> m_createdLayers;
    Vector<WebCore::PlatformLayerIdentifier> m_destroyedLayerIDs;
    Vector<WebCore::PlatformLayerIdentifier> m_layerIDsWithNewlyUnreachableBackingStore;

    WebCore::IntSize m_contentsSize;
    WebCore::IntSize m_scrollGeometryContentSize;
    WebCore::IntPoint m_scrollOrigin;
    WebCore::IntPoint m_scrollPosition;

#if ENABLE(THREADED_ANIMATIONS)
    WebCore::AcceleratedTimelinesUpdate m_timelinesUpdate;
#endif
} SWIFT_SHARED_REFERENCE(.incrementCheckedPtrCount, .decrementCheckedPtrCount) SWIFT_RETURNED_AS_UNRETAINED_BY_DEFAULT;

using RemoteLayerTreeFullState = Vector<UniqueRef<RemoteLayerTreeTransaction>>;

} // namespace WebKit
