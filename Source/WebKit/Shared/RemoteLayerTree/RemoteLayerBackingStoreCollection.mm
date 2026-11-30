 /*
 * Copyright (C) 2014-2025 Apple Inc. All rights reserved.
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
#import "RemoteLayerBackingStoreCollection.h"

#import "ImageBufferShareableBitmapBackend.h"
#import "Logging.h"
#import "PlatformCALayerRemote.h"
#import "PrepareBackingStoreBuffersData.h"
#import "RemoteImageBufferSetProxy.h"
#import "RemoteLayerBackingStore.h"
#import "RemoteLayerTreeContext.h"
#import "RemoteRenderingBackendProxy.h"
#import <WebCore/IOSurfacePool.h>
#import <WebCore/ImageBuffer.h>
#import <wtf/TZoneMallocInlines.h>
#import <wtf/text/TextStream.h>

namespace WebKit {

WTF_MAKE_TZONE_ALLOCATED_IMPL(RemoteLayerBackingStoreCollection);

RemoteLayerBackingStoreCollection::RemoteLayerBackingStoreCollection(RemoteLayerTreeContext& layerTreeContext)
    : m_layerTreeContext(layerTreeContext)
    , m_volatilityTimer(*this, &RemoteLayerBackingStoreCollection::volatilityTimerFired)
{
}

RemoteLayerBackingStoreCollection::~RemoteLayerBackingStoreCollection() = default;

void RemoteLayerBackingStoreCollection::ref() const
{
    return m_layerTreeContext->ref();
}

void RemoteLayerBackingStoreCollection::deref() const
{
    return m_layerTreeContext->deref();
}

void RemoteLayerBackingStoreCollection::prepareBackingStoresForDisplay(RemoteLayerTreeTransaction& transaction)
{
    Ref remoteRenderingBackend = protect(layerTreeContext())->ensureRemoteRenderingBackendProxy();
    remoteRenderingBackend->startPreparingImageBufferSetsForDisplay();
    prepareBackingStoresNeedingDisplay(transaction);
    remoteRenderingBackend->endPreparingImageBufferSetsForDisplay();
}

Vector<std::unique_ptr<ThreadSafeImageBufferSetFlusher>> RemoteLayerBackingStoreCollection::didFlushLayers(RemoteLayerTreeTransaction& transaction)
{
    bool needToScheduleVolatilityTimer = false;

    Vector<std::unique_ptr<ThreadSafeImageBufferSetFlusher>> flushers;
    for (auto& layer : transaction.changedLayers()) {
        if (layer->properties().changedProperties & LayerChange::BackingStoreChanged) {
            needToScheduleVolatilityTimer = true;
            if (CheckedPtr store = layer->properties().backingStoreOrProperties.store.get())
                flushers.appendVector(store->takePendingFlushers());
        }

        layer->didCommit();
    }

    m_inLayerFlush = false;

    if (updateUnreachableBackingStores())
        needToScheduleVolatilityTimer = true;

    if (needToScheduleVolatilityTimer)
        scheduleVolatilityTimer();

    return flushers;
}

WeakHashSet<RemoteLayerBackingStore>& RemoteLayerBackingStoreCollection::backingStoreSet(RemoteLayerBackingStoreSet which)
{
    switch (which) {
    case RemoteLayerBackingStoreSet::Live:
        return m_liveBackingStore;
    case RemoteLayerBackingStoreSet::Unparented:
        return m_unparentedBackingStore;
    case RemoteLayerBackingStoreSet::ReachableInLatestFlush:
        return m_reachableBackingStoreInLatestFlush;
    case RemoteLayerBackingStoreSet::NeedingDisplay:
        return m_backingStoresNeedingDisplay;
    }
    RELEASE_ASSERT_NOT_REACHED();
}

RemoteLayerBackingStore* RemoteLayerBackingStoreCollection::nextInBackingStoreSet(RemoteLayerBackingStoreSet which, RemoteLayerBackingStore* current)
{
    auto& set = backingStoreSet(which);
    auto position = set.begin();
    if (current) {
        position = set.find(*current);
        RELEASE_ASSERT(position != set.end());
        ++position;
    }
    for (; position != set.end(); ++position) {
        if (auto* backingStore = position.get())
            return backingStore;
    }
    return nullptr;
}

void RemoteLayerBackingStoreCollection::purgeFrontBufferForTesting(RemoteLayerBackingStore& backingStore)
{
    if (RefPtr bufferSet = backingStore.bufferSet()) {
        Vector<std::pair<Ref<RemoteImageBufferSetProxy>, OptionSet<BufferInSetType>>> identifiers;
        OptionSet<BufferInSetType> bufferTypes { BufferInSetType::Front };
        identifiers.append(std::make_pair(Ref { *bufferSet }, bufferTypes));
        sendMarkBuffersVolatile(WTF::move(identifiers), [](bool) { }, true);
    }
}

void RemoteLayerBackingStoreCollection::purgeBackBufferForTesting(RemoteLayerBackingStore& backingStore)
{
    if (RefPtr bufferSet = backingStore.bufferSet()) {
        Vector<std::pair<Ref<RemoteImageBufferSetProxy>, OptionSet<BufferInSetType>>> identifiers;
        OptionSet<BufferInSetType> bufferTypes { BufferInSetType::Back, BufferInSetType::SecondaryBack };
        identifiers.append(std::make_pair(Ref { *bufferSet }, bufferTypes));
        sendMarkBuffersVolatile(WTF::move(identifiers), [](bool) { }, true);
    }
}

void RemoteLayerBackingStoreCollection::markFrontBufferVolatileForTesting(RemoteLayerBackingStore& backingStore)
{
    if (RefPtr bufferSet = backingStore.bufferSet()) {
        Vector<std::pair<Ref<RemoteImageBufferSetProxy>, OptionSet<BufferInSetType>>> identifiers;
        OptionSet<BufferInSetType> bufferTypes { BufferInSetType::Front };
        identifiers.append(std::make_pair(Ref { *bufferSet }, bufferTypes));
        sendMarkBuffersVolatile(WTF::move(identifiers), [](bool) { });
    }
}

void RemoteLayerBackingStoreCollection::markBackingStoreVolatileAfterReachabilityChange(RemoteLayerBackingStore& backingStore)
{
    Vector<std::pair<Ref<RemoteImageBufferSetProxy>, OptionSet<BufferInSetType>>> identifiers;
    collectRemoteRenderingBackingStoreBufferIdentifiersToMarkVolatile(backingStore, { }, { }, identifiers);

    if (identifiers.isEmpty())
        return;

    sendMarkBuffersVolatile(WTF::move(identifiers), [weakThis = WeakPtr { *this }](bool succeeded) {
        LOG_WITH_STREAM(RemoteLayerBuffers, stream << "RemoteLayerBackingStoreCollection::markBackingStoreVolatileAfterReachabilityChange - succeeded " << succeeded);
        if (!succeeded) {
            if (RefPtr protectedThis = weakThis)
                protectedThis->scheduleVolatilityTimer();
        }
    });
}

void RemoteLayerBackingStoreCollection::tryMarkAllBackingStoreVolatile(CompletionHandler<void(bool)>&& completionHandler)
{
    Vector<std::pair<Ref<RemoteImageBufferSetProxy>, OptionSet<BufferInSetType>>> identifiers;
    bool collectedAllRemoteRenderingBuffers = collectAllRemoteRenderingBufferIdentifiersToMarkVolatile(VolatilityMarkingBehavior::IgnoreReachability, VolatilityMarkingBehavior::IgnoreReachability, identifiers);

    LOG_WITH_STREAM(RemoteLayerBuffers, stream << "RemoteLayerBackingStoreCollection::tryMarkAllBackingStoreVolatile pid " << getpid() << " - live " << m_liveBackingStore.computeSize() << ", unparented " << m_unparentedBackingStore.computeSize() << " " << identifiers);

    if (identifiers.isEmpty()) {
        completionHandler(collectedAllRemoteRenderingBuffers);
        return;
    }

    sendMarkBuffersVolatile(WTF::move(identifiers), [collectedAllRemoteRenderingBuffers, completionHandler = WTF::move(completionHandler)](bool succeeded) mutable {
        LOG_WITH_STREAM(RemoteLayerBuffers, stream << "RemoteLayerBackingStoreCollection::tryMarkAllBackingStoreVolatile - collectedall " << collectedAllRemoteRenderingBuffers << ", succeeded " << succeeded);
        completionHandler(collectedAllRemoteRenderingBuffers && succeeded);
    });
}

void RemoteLayerBackingStoreCollection::markAllBackingStoreVolatileFromTimer()
{
    Vector<std::pair<Ref<RemoteImageBufferSetProxy>, OptionSet<BufferInSetType>>> identifiers;
    bool collectedAllRemoteRenderingBuffers = collectAllRemoteRenderingBufferIdentifiersToMarkVolatile(VolatilityMarkingBehavior::ConsiderTimeSinceLastDisplay, { }, identifiers);

    LOG_WITH_STREAM(RemoteLayerBuffers, stream << "RemoteLayerBackingStoreCollection::markAllBackingStoreVolatileFromTimer pid " << getpid() << " - live " << m_liveBackingStore.computeSize() << ", unparented " << m_unparentedBackingStore.computeSize() << ", " << identifiers.size() << " buffers to set volatile: " << identifiers);

    if (identifiers.isEmpty()) {
        if (collectedAllRemoteRenderingBuffers)
            m_volatilityTimer.stop();
        return;
    }

    sendMarkBuffersVolatile(WTF::move(identifiers), [collectedAllRemoteRenderingBuffers, weakThis = WeakPtr { *this }](bool succeeded) {
        LOG_WITH_STREAM(RemoteLayerBuffers, stream << "sendMarkBuffersVolatile complete - collectedall " << collectedAllRemoteRenderingBuffers << ", succeeded " << succeeded);
        if (!weakThis)
            return;

        if (collectedAllRemoteRenderingBuffers && succeeded)
            weakThis->m_volatilityTimer.stop();
    });
}

bool RemoteLayerBackingStoreCollection::collectRemoteRenderingBackingStoreBufferIdentifiersToMarkVolatile(RemoteLayerBackingStore& backingStore, OptionSet<VolatilityMarkingBehavior> markingBehavior, MonotonicTime now, Vector<std::pair<Ref<RemoteImageBufferSetProxy>, OptionSet<BufferInSetType>>>& identifiers)
{
    ASSERT(!m_inLayerFlush);
    RefPtr bufferSet = backingStore.bufferSet();
    if (!bufferSet)
        return true;

    if (markingBehavior.contains(VolatilityMarkingBehavior::ConsiderTimeSinceLastDisplay)) {
        auto timeSinceLastDisplay = now - backingStore.lastDisplayTime();
        if (timeSinceLastDisplay < volatileBackingStoreAgeThreshold) {
            if (timeSinceLastDisplay >= volatileSecondaryBackingStoreAgeThreshold && !bufferSet->confirmedVolatility().contains(BufferInSetType::SecondaryBack))
                identifiers.append(std::make_pair(Ref { *bufferSet }, BufferInSetType::SecondaryBack));
            return false;
        }
    }

    OptionSet<BufferInSetType> bufferTypes { BufferInSetType::Back, BufferInSetType::SecondaryBack };

    if (!m_reachableBackingStoreInLatestFlush.contains(backingStore) || markingBehavior.contains(VolatilityMarkingBehavior::IgnoreReachability))
        bufferTypes.add(BufferInSetType::Front);

    if (!(bufferTypes - bufferSet->confirmedVolatility()).isEmpty())
        identifiers.append(std::make_pair(Ref { *bufferSet }, bufferTypes));

    return true;
}

bool RemoteLayerBackingStoreCollection::collectAllRemoteRenderingBufferIdentifiersToMarkVolatile(OptionSet<VolatilityMarkingBehavior> liveBackingStoreMarkingBehavior, OptionSet<VolatilityMarkingBehavior> unparentedBackingStoreMarkingBehavior, Vector<std::pair<Ref<RemoteImageBufferSetProxy>, OptionSet<BufferInSetType>>>& identifiers)
{
    bool completed = true;
    auto now = MonotonicTime::now();

    for (CheckedRef backingStore : m_liveBackingStore)
        completed &= collectRemoteRenderingBackingStoreBufferIdentifiersToMarkVolatile(backingStore, liveBackingStoreMarkingBehavior, now, identifiers);

    for (CheckedRef backingStore : m_unparentedBackingStore)
        completed &= collectRemoteRenderingBackingStoreBufferIdentifiersToMarkVolatile(backingStore, unparentedBackingStoreMarkingBehavior, now, identifiers);

    return completed;
}


void RemoteLayerBackingStoreCollection::sendMarkBuffersVolatile(Vector<std::pair<Ref<RemoteImageBufferSetProxy>, OptionSet<BufferInSetType>>>&& identifiers, CompletionHandler<void(bool)>&& completionHandler, bool forcePurge)
{
    Ref remoteRenderingBackend = protect(layerTreeContext())->ensureRemoteRenderingBackendProxy();

    remoteRenderingBackend->markSurfacesVolatile(WTF::move(identifiers), [completionHandler = WTF::move(completionHandler)](bool markedAllVolatile) mutable {
        LOG_WITH_STREAM(RemoteLayerBuffers, stream << "RemoteLayerBackingStoreCollection::sendMarkBuffersVolatile: marked all volatile " << markedAllVolatile);
        completionHandler(markedAllVolatile);
    }, forcePurge);
}

RemoteLayerTreeContext& RemoteLayerBackingStoreCollection::layerTreeContext() const
{
    return m_layerTreeContext.get();
}

} // namespace WebKit
