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

#import "config.h"
#import "RemoteLayerTreeTransaction.h"

#import "ArgumentCoders.h"
#import "LayerProperties.h"
#import "PlatformCALayerRemote.h"
#import "RemoteLayerBackingStore.h"
#import "RemoteLayerTreeTextForSwift.h"
#import <QuartzCore/QuartzCore.h>
#import <WebCore/EventRegion.h>
#import <WebCore/GraphicsLayer.h>
#import <WebCore/Model.h>
#import <WebCore/TimingFunction.h>
#import <ranges>
#import <wtf/RuntimeApplicationChecks.h>
#import <wtf/TZoneMallocInlines.h>
#import <wtf/text/CString.h>
#import <wtf/text/MakeString.h>
#import <wtf/text/TextStream.h>

#if ENABLE(MODEL_PROCESS)
#import <WebCore/ModelContext.h>
#endif

namespace WebKit {

WTF_MAKE_TZONE_ALLOCATED_IMPL(RemoteLayerTreeTransaction);

RemoteLayerTreeTransaction::RemoteLayerTreeTransaction() = default;

RemoteLayerTreeTransaction::~RemoteLayerTreeTransaction() = default;

void RemoteLayerTreeTransaction::layerPropertiesChanged(PlatformCALayerRemote& remoteLayer)
{
    ASSERT(isInWebProcess());
    m_changedLayers.changedLayers.add(remoteLayer);
}

void RemoteLayerTreeTransaction::setCreatedLayers(Vector<LayerCreationProperties> createdLayers)
{
    m_createdLayers = WTF::move(createdLayers);
}

void RemoteLayerTreeTransaction::setDestroyedLayerIDs(Vector<WebCore::PlatformLayerIdentifier> destroyedLayerIDs)
{
    m_destroyedLayerIDs = WTF::move(destroyedLayerIDs);
}

void RemoteLayerTreeTransaction::setLayerIDsWithNewlyUnreachableBackingStore(Vector<WebCore::PlatformLayerIdentifier> layerIDsWithNewlyUnreachableBackingStore)
{
    m_layerIDsWithNewlyUnreachableBackingStore = WTF::move(layerIDsWithNewlyUnreachableBackingStore);
}

#if !defined(NDEBUG) || !LOG_DISABLED

void RemoteLayerTreeTransaction::dump() const
{
    SAFE_WTFLOGALWAYS("%s", description().utf8());
}

#endif // !defined(NDEBUG) || !LOG_DISABLED

Vector<WebCore::PlatformLayerIdentifier> RemoteLayerTreeTransaction::sortedChangedLayerIDsForSwift() const
{
    auto layerIDs = copyToVector(m_changedLayers.changedLayerProperties.keys());
    std::ranges::sort(layerIDs, { }, &WebCore::PlatformLayerIdentifier::object);
    return layerIDs;
}

const LayerProperties& RemoteLayerTreeTransaction::changedLayerPropertiesForSwift(WebCore::PlatformLayerIdentifier layerID) const
{
    auto* properties = m_changedLayers.changedLayerProperties.get(layerID);
    RELEASE_ASSERT(properties);
    return *properties;
}

String LayerProperties::backingStorePropertiesTextForSwift(int indent) const
{
    return textForSwift(*backingStoreOrProperties.properties, indent);
}

HashSet<Ref<PlatformCALayerRemote>>& RemoteLayerTreeTransaction::changedLayers()
{
    ASSERT(isInWebProcess());
    return m_changedLayers.changedLayers;
}

const LayerPropertiesMap& RemoteLayerTreeTransaction::changedLayerProperties() const
{
    ASSERT(!isInAuxiliaryProcess());
    return m_changedLayers.changedLayerProperties;
}

LayerPropertiesMap& RemoteLayerTreeTransaction::changedLayerProperties()
{
    ASSERT(!isInAuxiliaryProcess());
    m_changedLayersForSwift.clear();
    return m_changedLayers.changedLayerProperties;
}

void RemoteLayerTreeTransaction::noteChangedLayerForSwift(WebCore::PlatformLayerIdentifier layerID, const LayerProperties& properties)
{
    ASSERT(!isInAuxiliaryProcess());
    if (!m_changedLayersForSwift.capacity())
        m_changedLayersForSwift.reserveCapacity(m_changedLayers.changedLayerProperties.size());
    m_changedLayersForSwift.append({ layerID, &properties });
}

ChangedLayers::ChangedLayers() = default;

ChangedLayers::~ChangedLayers() = default;

ChangedLayers::ChangedLayers(ChangedLayers&&) = default;

ChangedLayers& ChangedLayers::operator=(ChangedLayers&&) = default;

ChangedLayers::ChangedLayers(LayerPropertiesMap&& changedLayerProperties)
    : changedLayerProperties(WTF::move(changedLayerProperties)) { }

RemoteLayerTreeTransaction::LayerCreationProperties::LayerCreationProperties() = default;

RemoteLayerTreeTransaction::LayerCreationProperties::LayerCreationProperties(LayerCreationProperties&&) = default;

auto RemoteLayerTreeTransaction::LayerCreationProperties::operator=(LayerCreationProperties&&) -> LayerCreationProperties& = default;

RemoteLayerBackingStoreOrProperties::~RemoteLayerBackingStoreOrProperties() = default;

RemoteLayerTreeTransaction::LayerCreationProperties::LayerCreationProperties(Markable<WebCore::PlatformLayerIdentifier> layerID, WebCore::PlatformCALayer::LayerType type, std::optional<RemoteLayerTreeTransaction::LayerCreationProperties::VideoElementData>&& videoElementData, RemoteLayerTreeTransaction::LayerCreationProperties::AdditionalData&& additionalData)
    : layerID(layerID)
    , type(type)
    , videoElementData(WTF::move(videoElementData))
    , additionalData(WTF::move(additionalData)) { }

String RemoteLayerTreeTransaction::LayerCreationProperties::modelTextForSwift() const
{
#if ENABLE(MODEL_ELEMENT)
    if (auto* model = std::get_if<Ref<WebCore::Model>>(&additionalData))
        return textForSwift(model->get(), 0);
#endif
    return { };
}

std::optional<WebCore::LayerHostingContextIdentifier> RemoteLayerTreeTransaction::LayerCreationProperties::hostIdentifier() const
{
    if (auto* identifier = std::get_if<WebCore::LayerHostingContextIdentifier>(&additionalData))
        return *identifier;
    return std::nullopt;
}

uint32_t RemoteLayerTreeTransaction::LayerCreationProperties::hostingContextID() const
{
#if ENABLE(MODEL_PROCESS)
    if (auto* modelContext = std::get_if<Ref<WebCore::ModelContext>>(&additionalData))
        return (*modelContext)->modelContentsLayerHostingContextIdentifier().toUInt64();
#endif

    if (auto* customData = std::get_if<CustomData>(&additionalData))
        return customData->hostingContextID;
    return 0;
}

#if ENABLE(MACH_PORT_LAYER_HOSTING)
std::optional<WTF::MachSendRightAnnotated> RemoteLayerTreeTransaction::LayerCreationProperties::sendRightAnnotated() const
{
    if (auto* customData = std::get_if<CustomData>(&additionalData))
        return customData->sendRightAnnotated;
    return std::nullopt;
}
#endif

bool RemoteLayerTreeTransaction::LayerCreationProperties::preservesFlip() const
{
    if (auto* customData = std::get_if<CustomData>(&additionalData))
        return customData->preservesFlip;
    return false;
}

float RemoteLayerTreeTransaction::LayerCreationProperties::hostingDeviceScaleFactor() const
{
    if (auto* customData = std::get_if<CustomData>(&additionalData))
        return customData->hostingDeviceScaleFactor;
    return 1;
}

#if ENABLE(MODEL_PROCESS)
RefPtr<WebCore::ModelContext> RemoteLayerTreeTransaction::LayerCreationProperties::modelContext() const
{
    auto* modelContext = std::get_if<Ref<WebCore::ModelContext>>(&additionalData);
    if (!modelContext)
        return nullptr;
    return modelContext->ptr();
}
#endif

} // namespace WebKit

namespace IPC {

void ArgumentCoder<WebKit::ChangedLayers>::encode(Encoder& encoder, const WebKit::ChangedLayers& instance)
{
    // Although the data is not stored as a LayerPropertiesMap in the web content process, we want it to
    // decode as a LayerPropertiesMap in the UI process without doing any unnecessary transformations or allocations.
    if (instance.changedLayers.isEmpty() && !instance.changedLayerProperties.isEmpty()) {
        // Testing: the UI process's map, encoded as the web process would have encoded the same layers.
        encoder << instance.changedLayerProperties.size();
        for (const auto& [layerID, properties] : instance.changedLayerProperties) {
            encoder << layerID;
            encoder << properties.get();
        }
        return;
    }
    ASSERT(isInWebProcess());
    encoder << instance.changedLayers.size();
    for (const auto& layer : instance.changedLayers) {
        encoder << layer->layerID();
        encoder << layer->properties();
    }
}

template<> struct ArgumentCoder<WebKit::RemoteLayerBackingStore> {
    static void encode(Encoder& encoder, const WebKit::RemoteLayerBackingStore& store)
    {
        store.encode(encoder);
    }
    // This intentionally has no decode because it is only decoded as a RemoteLayerBackingStoreProperties.
};

void ArgumentCoder<WebKit::RemoteLayerBackingStoreOrProperties>::encode(Encoder& encoder, const WebKit::RemoteLayerBackingStoreOrProperties& instance)
{
    // The web content process has a std::unique_ptr<RemoteLayerBackingStore> but we want it to decode
    // in the UI process as a std::unique_ptr<RemoteLayerBackingStoreProperties>.
    if (instance.properties) {
        // Testing: the UI process's properties, encoded as the web process would have encoded the store.
        encoder << true;
        encoder << WTF::move(*instance.properties);
        return;
    }
    ASSERT(isInWebProcess());
    CheckedPtr store = instance.store.get();
    bool hasFrontBuffer = store && store->hasFrontBuffer();
    encoder << hasFrontBuffer;
    if (hasFrontBuffer)
        encoder << *store;
}

}
