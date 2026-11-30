/*
 * Copyright (C) 2013-2025 Apple Inc. All rights reserved.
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
 * THIS SOFTWARE IS PROVIDED BY APPLE INC. ``AS IS'' AND ANY
 * EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE
 * IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR
 * PURPOSE ARE DISCLAIMED.  IN NO EVENT SHALL APPLE INC. OR
 * CONTRIBUTORS BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL,
 * EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT LIMITED TO,
 * PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF USE, DATA, OR
 * PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON ANY THEORY
 * OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT
 * (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE
 * OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
 */

#import "config.h"
#import "PlatformCALayerRemote.h"

#import "PlatformCALayerRemoteCustom.h"
#import "PlatformCALayerRemoteModelHosting.h"
#import "PlatformCALayerRemoteTiledBacking.h"
#import "RemoteLayerBackingStore.h"
#import "RemoteLayerTreeContext.h"
#import "RemoteLayerTreePropertyApplier.h"
#import <WebCore/AnimationUtilities.h>
#import <WebCore/ColorSpaceCG.h>
#import <WebCore/ContentsFormatCocoa.h>
#import <WebCore/GraphicsContext.h>
#import <WebCore/HTMLVideoElement.h>
#import <WebCore/PlatformCAFilters.h>
#import <WebCore/PlatformCALayerCocoa.h>
#import <WebCore/TiledBacking.h>
#import <wtf/Borrow.h>
#import <wtf/PointerComparison.h>

#if ENABLE(THREADED_ANIMATIONS)
#import <WebCore/AcceleratedEffect.h>
#import <WebCore/AcceleratedEffectValues.h>
#endif

#if ENABLE(MODEL_PROCESS)
#import <WebCore/ModelContext.h>
#endif

namespace WebKit {
using namespace WebCore;

Ref<PlatformCALayerRemote> PlatformCALayerRemote::create(PlatformCALayer::LayerType layerType, PlatformCALayerClient* owner, RemoteLayerTreeContext& context)
{
    RefPtr<PlatformCALayerRemote> layer;

    if (layerType == WebCore::PlatformCALayer::LayerType::LayerTypeTiledBackingLayer || layerType == WebCore::PlatformCALayer::LayerType::LayerTypePageTiledBackingLayer)
        layer = adoptRef(new PlatformCALayerRemoteTiledBacking(layerType, owner, context));
    else
        layer = adoptRef(new PlatformCALayerRemote(layerType, owner, context));

    context.layerDidEnterContext(*layer, layerType);

    return layer.releaseNonNull();
}

Ref<PlatformCALayerRemote> PlatformCALayerRemote::create(PlatformLayer *platformLayer, PlatformCALayerClient* owner, RemoteLayerTreeContext& context)
{
    return PlatformCALayerRemoteCustom::create(platformLayer, owner, context);
}

#if ENABLE(MODEL_PROCESS)
Ref<PlatformCALayerRemote> PlatformCALayerRemote::create(Ref<WebCore::ModelContext> modelContext, WebCore::PlatformCALayerClient* owner, RemoteLayerTreeContext& context)
{
    return PlatformCALayerRemoteCustom::create(modelContext, owner, context);
}
#endif

#if ENABLE(MODEL_ELEMENT)
Ref<PlatformCALayerRemote> PlatformCALayerRemote::create(Ref<WebCore::Model> model, WebCore::PlatformCALayerClient* owner, RemoteLayerTreeContext& context)
{
    return PlatformCALayerRemoteModelHosting::create(model, owner, context);
}
#endif

#if HAVE(AVKIT)
Ref<PlatformCALayerRemote> PlatformCALayerRemote::create(WebCore::HTMLVideoElement& videoElement, WebCore::PlatformCALayerClient* owner, RemoteLayerTreeContext& context)
{
    return PlatformCALayerRemoteCustom::create(videoElement, owner, context);
}
#endif

Ref<PlatformCALayerRemote> PlatformCALayerRemote::create(const PlatformCALayerRemote& other, WebCore::PlatformCALayerClient* owner, RemoteLayerTreeContext& context)
{
    auto layer = adoptRef(*new PlatformCALayerRemote(other, owner, context));

    context.layerDidEnterContext(layer.get(), other.layerType());

    return layer;
}

PlatformCALayerRemote::PlatformCALayerRemote(LayerType layerType, PlatformCALayerClient* owner, RemoteLayerTreeContext& context)
    : PlatformCALayer(layerType, owner)
    , m_context(&context)
{
    if (owner && layerType != PlatformCALayer::LayerType::LayerTypeContentsProvidedLayer && layerType != PlatformCALayer::LayerType::LayerTypeTransformLayer) {
        m_properties.contentsScale = owner->platformCALayerDeviceScaleFactor();
        m_properties.notePropertiesChanged(LayerChange::ContentsScaleChanged);
    }
}

PlatformCALayerRemote::PlatformCALayerRemote(const PlatformCALayerRemote& other, PlatformCALayerClient* owner, RemoteLayerTreeContext& context)
    : PlatformCALayer(other.layerType(), owner)
    , m_acceleratesDrawing(other.acceleratesDrawing())
    , m_context(&context)
{
}

Ref<PlatformCALayer> PlatformCALayerRemote::clone(PlatformCALayerClient* owner) const
{
    RELEASE_ASSERT(m_context.get());
    Ref clone = PlatformCALayerRemote::create(*this, owner, *protect(context()));

    updateClonedLayerProperties(clone);

    clone->setClonedLayer(this);
    return WTF::move(clone);
}

PlatformCALayerRemote::~PlatformCALayerRemote()
{
    for (const auto& layer : m_children)
        downcast<PlatformCALayerRemote>(*layer).m_superlayer = nullptr;

    if (RefPtr context = m_context.get())
        context->layerWillLeaveContext(*this);
}

void PlatformCALayerRemote::populateCreationProperties(RemoteLayerTreeTransaction::LayerCreationProperties& properties, const RemoteLayerTreeContext& context, PlatformCALayer::LayerType type)
{
    properties.layerID = layerID();
    properties.type = type;
}

void PlatformCALayerRemote::recursiveBuildTransaction(RemoteLayerTreeContext& context, RemoteLayerTreeTransaction& transaction)
{
    ASSERT(!m_properties.backingStoreOrProperties.store || owner());
    RELEASE_ASSERT_WITH_SECURITY_IMPLICATION(&context == m_context);

    if (owner() && owner()->platformCALayerRenderingIsSuppressedIncludingDescendants()) {
        // Rendering is suppressed, so don't include any mutations from this subtree
        // in the transaction. We do still mark all existing layers as will be displayed though,
        // to prevent the previous contents from being discarded.
        recursiveMarkWillBeDisplayedWithRenderingSuppresion();
        return;
    }

    bool usesBackingStore = owner() && (owner()->platformCALayerDrawsContent() || owner()->platformCALayerDelegatesDisplay(this));
    if (m_properties.backingStoreOrProperties.store && !usesBackingStore) {
        m_properties.backingStoreOrProperties.store = nullptr;
        m_properties.notePropertiesChanged(LayerChange::BackingStoreChanged);
    }

    CheckedPtr store = m_properties.backingStoreOrProperties.store.get();
    if (store && m_properties.backingStoreAttached && store->layerWillBeDisplayed())
        m_properties.notePropertiesChanged(LayerChange::BackingStoreChanged);

    if (m_properties.changedProperties) {
        updateChildrenPropertyIfNeeded();

        if (!sendsPropertiesToUIProcess()) {
            RemoteLayerTreePropertyApplier::applyPropertiesToLayer(platformLayer(), nullptr, nullptr, m_properties);
            didCommit();
            return;
        }

        transaction.layerPropertiesChanged(*this);
    }

    for (size_t i = 0; i < m_children.size(); ++i) {
        Ref child = downcast<PlatformCALayerRemote>(*m_children[i]);
        ASSERT(child->superlayer() == this);
        child->recursiveBuildTransaction(context, transaction);
    }

    if (RefPtr maskLayer = downcast<PlatformCALayerRemote>(m_maskLayer))
        maskLayer->recursiveBuildTransaction(context, transaction);
}

bool PlatformCALayerRemote::sendsPropertiesToUIProcess() const
{
    // FIXME: this is only necessary when blockMediaLayerRehostingInWebContentProcess() is disabled.
    // Once that setting is made unnecessary, remove this check as well.
    return type() != PlatformCALayer::Type::RemoteCustom || downcast<PlatformCALayerRemoteCustom>(*this).hasVideo();
}

void PlatformCALayerRemote::didCommit()
{
    m_properties.animationChanges.addedAnimations.clear();
    m_properties.animationChanges.keysOfAnimationsToRemove.clear();
    m_properties.resetChangedProperties();
}

void PlatformCALayerRemote::ensureBackingStore()
{
    ASSERT(owner());
    ASSERT(m_properties.backingStoreAttached);

    if (m_context && !m_properties.backingStoreOrProperties.store)
        m_properties.backingStoreOrProperties.store = makeUnique<RemoteLayerBackingStore>(*this);

    updateBackingStore();
}

#if ENABLE(RE_DYNAMIC_CONTENT_SCALING)
bool PlatformCALayerRemote::allowsDynamicContentScaling() const
{
    return owner() && owner()->platformCALayerAllowsDynamicContentScaling(this);
}

IncludeDynamicContentScalingDisplayList PlatformCALayerRemote::shouldIncludeDisplayListInBackingStore() const
{
    if (m_context && !m_context->useDynamicContentScalingDisplayListsForDOMRendering())
        return IncludeDynamicContentScalingDisplayList::No;
    if (!allowsDynamicContentScaling())
        return IncludeDynamicContentScalingDisplayList::No;
    return IncludeDynamicContentScalingDisplayList::Yes;
}
#endif

PlatformCALayer* PlatformCALayerRemote::superlayer() const
{
    return m_superlayer.get();
}

void PlatformCALayerRemote::removeFromSuperlayer()
{
    if (RefPtr superlayer = m_superlayer.get())
        superlayer->removeSublayer(this);
}

void PlatformCALayerRemote::removeSublayer(PlatformCALayerRemote* layer)
{
    size_t childIndex = m_children.find(layer);
    if (childIndex != notFound)
        m_children.removeAt(childIndex);
    layer->m_superlayer = nullptr;
    m_properties.notePropertiesChanged(LayerChange::ChildrenChanged);
}

void PlatformCALayerRemote::setSublayers(const PlatformCALayerList& list)
{
    removeAllSublayers();
    m_children = list;

    for (const auto& layer : borrow(list)) {
        layer->removeFromSuperlayer();
        downcast<PlatformCALayerRemote>(*layer).m_superlayer = *this;
    }

    m_properties.notePropertiesChanged(LayerChange::ChildrenChanged);
}

void PlatformCALayerRemote::appendSublayer(PlatformCALayer& layer)
{
    Ref<PlatformCALayer> protectedLayer(layer);

    layer.removeFromSuperlayer();
    m_children.append(&layer);
    downcast<PlatformCALayerRemote>(layer).m_superlayer = *this;
    m_properties.notePropertiesChanged(LayerChange::ChildrenChanged);
}

void PlatformCALayerRemote::insertSublayer(PlatformCALayer& layer, size_t index)
{
    Ref<PlatformCALayer> protectedLayer(layer);

    layer.removeFromSuperlayer();
    m_children.insert(index, &layer);
    downcast<PlatformCALayerRemote>(layer).m_superlayer = *this;
    m_properties.notePropertiesChanged(LayerChange::ChildrenChanged);
}

void PlatformCALayerRemote::replaceSublayer(PlatformCALayer& reference, PlatformCALayer& layer)
{
    ASSERT(reference.superlayer() == this);
    Ref<PlatformCALayer> protectedLayer(layer);

    layer.removeFromSuperlayer();
    size_t referenceIndex = m_children.find(&reference);
    if (referenceIndex != notFound) {
        Ref { *m_children[referenceIndex] }->removeFromSuperlayer();
        m_children.insert(referenceIndex, &layer);
        downcast<PlatformCALayerRemote>(layer).m_superlayer = *this;
    }

    m_properties.notePropertiesChanged(LayerChange::ChildrenChanged);
}

void PlatformCALayerRemote::adoptSublayers(PlatformCALayer& source)
{
    PlatformCALayerList layersToMove = downcast<PlatformCALayerRemote>(source).m_children;

    if (const PlatformCALayerList* customLayers = source.customSublayers()) {
        for (const auto& layer : borrow(*customLayers)) {
            size_t layerIndex = layersToMove.find(layer);
            if (layerIndex != notFound)
                layersToMove.removeAt(layerIndex);
        }
    }

    setSublayers(layersToMove);
}

void PlatformCALayerRemote::addAnimationForKey(const String& key, PlatformCAAnimation& animation)
{
    auto addResult = m_animations.set(key, animation);
    bool appendToAddedAnimations = true;
    if (!addResult.isNewEntry) {
        // There is already an animation for this key. If the animation has not been sent to the UI
        // process yet, we update the key properties before it happens. Otherwise, we just append it
        // to the list of animations to be added: updateRemoteLayerAnimations()
        // will actually take care of replacing the existing animation.
        for (auto& keyAnimationPair : borrow(m_properties.animationChanges.addedAnimations)) {
            if (keyAnimationPair.first == key) {
                keyAnimationPair.second = downcast<PlatformCAAnimationRemote>(animation).properties();
                appendToAddedAnimations = false;
                break;
            }
        }
    }
    if (appendToAddedAnimations)
        m_properties.animationChanges.addedAnimations.append(std::pair<String, PlatformCAAnimationRemote::Properties>(key, downcast<PlatformCAAnimationRemote>(animation).properties()));
    
    m_properties.notePropertiesChanged(LayerChange::AnimationsChanged);

    if (RefPtr context = m_context.get())
        context->willStartAnimationOnLayer(*this);
}

void PlatformCALayerRemote::removeAnimationForKey(const String& key)
{
    if (m_animations.remove(key)) {
        m_properties.animationChanges.addedAnimations.removeFirstMatching([&key](auto& pair) {
            return pair.first == key;
        });
    }
    m_properties.animationChanges.keysOfAnimationsToRemove.add(key);
    m_properties.notePropertiesChanged(LayerChange::AnimationsChanged);
}

RefPtr<PlatformCAAnimation> PlatformCALayerRemote::animationForKey(const String& key)
{
    return m_animations.get(key);
}

NODELETE static inline bool isEquivalentLayer(const PlatformCALayer* layer, const std::optional<PlatformLayerIdentifier>& layerID)
{
    auto newLayerID = layer ? std::optional { layer->layerID() } : std::nullopt;
    return layerID == newLayerID;
}

void PlatformCALayerRemote::animationStarted(const String& key, MonotonicTime beginTime)
{
    auto it = m_animations.find(key);
    if (it != m_animations.end())
        downcast<PlatformCAAnimationRemote>(it->value.get()).didStart(currentTimeToMediaTime(beginTime));

    if (m_owner)
        m_owner->platformCALayerAnimationStarted(key, beginTime);
}

void PlatformCALayerRemote::animationEnded(const String& key)
{
    if (m_owner)
        m_owner->platformCALayerAnimationEnded(key);
}

void PlatformCALayerRemote::setMaskLayer(RefPtr<WebCore::PlatformCALayer>&& layer)
{
    if (isEquivalentLayer(layer.get(), m_properties.maskLayerID))
        return;

    PlatformCALayer::setMaskLayer(WTF::move(layer));

    if (auto* layer = maskLayer())
        m_properties.maskLayerID = layer->layerID();
    else
        m_properties.maskLayerID = { };

    m_properties.notePropertiesChanged(LayerChange::MaskLayerChanged);
}

void PlatformCALayerRemote::setClonedLayer(const PlatformCALayer* layer)
{
    if (isEquivalentLayer(layer, m_properties.clonedLayerID))
        return;

    if (layer)
        m_properties.clonedLayerID = layer->layerID();
    else
        m_properties.clonedLayerID = { };

    m_properties.notePropertiesChanged(LayerChange::ClonedContentsChanged);
}

TransformationMatrix PlatformCALayerRemote::transform() const
{
    return m_properties.transform ? *m_properties.transform : TransformationMatrix();
}

void PlatformCALayerRemote::setTransform(const TransformationMatrix& value)
{
    m_properties.transform = makeUnique<TransformationMatrix>(value);
    m_properties.notePropertiesChanged(LayerChange::TransformChanged);
}

TransformationMatrix PlatformCALayerRemote::sublayerTransform() const
{
    return m_properties.sublayerTransform ? *m_properties.sublayerTransform : TransformationMatrix();
}

void PlatformCALayerRemote::setSublayerTransform(const TransformationMatrix& value)
{
    m_properties.sublayerTransform = makeUnique<TransformationMatrix>(value);
    m_properties.notePropertiesChanged(LayerChange::SublayerTransformChanged);
}

#if ENABLE(INTERACTION_REGIONS_IN_EVENT_REGION)
void PlatformCALayerRemote::setVisibleRect(const FloatRect& value)
{
    m_properties.visibleRect = value;
    m_properties.notePropertiesChanged(LayerChange::VisibleRectChanged);
}
#endif

CFTypeRef PlatformCALayerRemote::contents() const
{
    return nullptr;
}

void PlatformCALayerRemote::setContents(CFTypeRef value)
{
    m_properties.displayOnlyImage = { };
    if (CheckedPtr store = m_properties.backingStoreOrProperties.store.get(); store && !value)
        store->clearBackingStore();
}

void PlatformCALayerRemote::setDelegatedContents(const PlatformCALayerDelegatedContents& contents)
{
    setRemoteDelegatedContents({ ImageBufferBackendHandle { MachSendRight { contents.surface } }, contents.finishedFence, std::nullopt });
}

void PlatformCALayerRemote::setRemoteDelegatedContents(const PlatformCALayerRemoteDelegatedContents& contents)
{
    ASSERT(m_acceleratesDrawing);
    m_properties.displayOnlyImage = { };
    ensureBackingStore();
    protect(m_properties.backingStoreOrProperties.store)->setDelegatedContents(contents);
}

void PlatformCALayerRemote::setDisplayOnlyImage(RemoteSnapshotIdentifier image)
{
    if (m_properties.displayOnlyImage == image)
        return;

    m_properties.displayOnlyImage = image;
    m_properties.notePropertiesChanged(LayerChange::DisplayOnlyImageChanged);
}

void PlatformCALayerRemote::setFilters(const FilterOperations& filters)
{
    m_properties.filters = makeUnique<FilterOperations>(filters);
    m_properties.notePropertiesChanged(LayerChange::FiltersChanged);
}

void PlatformCALayerRemote::copyFiltersFrom(const PlatformCALayer& sourceLayer)
{
    if (const FilterOperations* filters = downcast<PlatformCALayerRemote>(sourceLayer).m_properties.filters.get())
        setFilters(*filters);
    else if (m_properties.filters)
        m_properties.filters = nullptr;

    m_properties.notePropertiesChanged(LayerChange::FiltersChanged);
}

bool PlatformCALayerRemote::filtersCanBeComposited(const FilterOperations& filters)
{
    return PlatformCALayerCocoa::filtersCanBeComposited(filters);
}

void PlatformCALayerRemote::setContentsScale(float value)
{
    if (m_layerType == PlatformCALayer::LayerType::LayerTypeTransformLayer)
        return;

    m_properties.contentsScale = value;
    m_properties.notePropertiesChanged(LayerChange::ContentsScaleChanged);

    updateBackingStore();
}

FloatRoundedRect PlatformCALayerRemote::shapeRoundedRect() const
{
    return m_properties.shapeRoundedRect ? *m_properties.shapeRoundedRect : FloatRoundedRect(FloatRect());
}

void PlatformCALayerRemote::setShapeRoundedRect(const FloatRoundedRect& roundedRect)
{
    if (m_properties.shapeRoundedRect && *m_properties.shapeRoundedRect == roundedRect)
        return;

    m_properties.shapeRoundedRect = makeUnique<FloatRoundedRect>(roundedRect);
    m_properties.notePropertiesChanged(LayerChange::ShapeRoundedRectChanged);
}

Ref<PlatformCALayer> PlatformCALayerRemote::createCompatibleLayer(PlatformCALayer::LayerType layerType, PlatformCALayerClient* client) const
{
    RELEASE_ASSERT(m_context.get());
    return PlatformCALayerRemote::create(layerType, client, *protect(context()));
}

void PlatformCALayerRemote::enumerateRectsBeingDrawn(WebCore::GraphicsContext& context, void (^block)(WebCore::FloatRect))
{
    protect(m_properties.backingStoreOrProperties.store)->enumerateRectsBeingDrawn(context, block);
}

#if ENABLE(THREADED_ANIMATIONS)
void PlatformCALayerRemote::clearAcceleratedEffectsAndBaseValues()
{
    m_properties.animationChanges.effects = { };
    m_properties.animationChanges.baseValues = { };

    m_properties.notePropertiesChanged(LayerChange::AnimationsChanged);
}

void PlatformCALayerRemote::setAcceleratedEffectsAndBaseValues(const AcceleratedEffects& effects, const AcceleratedEffectValues& baseValues)
{
    m_properties.animationChanges.effects = effects;
    m_properties.animationChanges.baseValues = baseValues;

    m_properties.notePropertiesChanged(LayerChange::AnimationsChanged);
}

#endif

void PlatformCALayerRemote::purgeFrontBufferForTesting()
{
    if (CheckedPtr store = m_properties.backingStoreOrProperties.store.get())
        return store->purgeFrontBufferForTesting();
}

void PlatformCALayerRemote::purgeBackBufferForTesting()
{
    if (CheckedPtr store = m_properties.backingStoreOrProperties.store.get())
        return store->purgeBackBufferForTesting();
}

void PlatformCALayerRemote::markFrontBufferVolatileForTesting()
{
    if (CheckedPtr store = m_properties.backingStoreOrProperties.store.get())
        store->markFrontBufferVolatileForTesting();
}

} // namespace WebKit

