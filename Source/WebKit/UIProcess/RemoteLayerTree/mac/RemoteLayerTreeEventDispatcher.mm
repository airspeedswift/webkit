/*
 * Copyright (C) 2023-2025 Apple Inc. All rights reserved.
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
#import "RemoteLayerTreeEventDispatcher.h"

#if PLATFORM(MAC)

#import "APIPageConfiguration.h"
#import "DisplayLink.h"
#import "Logging.h"
#import "NativeWebWheelEvent.h"
#import "RemoteScrollingCoordinatorProxyMac.h"
#import "WebEventConversion.h"
#import "WebPageProxy.h"
#import "WebProcessPool.h"
#import <QuartzCore/CALayer.h>
#import <WebCore/PlatformWheelEvent.h>
#import <WebCore/ScrollingCoordinatorTypes.h>
#import <WebCore/ScrollingNodeID.h>
#import <WebCore/ScrollingThread.h>
#import <WebCore/WheelEventDeltaFilter.h>
#import <wtf/SystemTracing.h>
#import <wtf/TZoneMallocInlines.h>

#if ENABLE(THREADED_ANIMATIONS)
#import "RemoteMonotonicTimeline.h"
#endif

#import "WebKit-Swift.h"

namespace WebKit {
using namespace WebCore;

class RemoteLayerTreeEventDispatcherDisplayLinkClient final : public DisplayLink::Client {
public:
    WTF_MAKE_TZONE_ALLOCATED_INLINE(RemoteLayerTreeEventDispatcherDisplayLinkClient);
    WTF_OVERRIDE_DELETE_FOR_CHECKED_PTR(RemoteLayerTreeEventDispatcherDisplayLinkClient);
public:
    explicit RemoteLayerTreeEventDispatcherDisplayLinkClient(RemoteLayerTreeEventDispatcher& eventDispatcher)
        : m_eventDispatcher(&eventDispatcher)
    {
    }
    
    void invalidate()
    {
        Locker locker(m_eventDispatcherLock);
        m_eventDispatcher = nullptr;
    }

private:
    // This is called on the display link callback thread.
    void displayLinkFired(PlatformDisplayID displayID, DisplayUpdate, bool wantsFullSpeedUpdates, bool anyObserverWantsCallback) override
    {
        RefPtr<RemoteLayerTreeEventDispatcher> eventDispatcher;
        {
            Locker locker(m_eventDispatcherLock);
            eventDispatcher = m_eventDispatcher;
        }

        if (!eventDispatcher)
            return;

        if (!eventDispatcher->scrollingThreadNeedsDisplayDidRefresh())
            return;

        ScrollingThread::dispatch([dispatcher = Ref { *eventDispatcher }, displayID] {
            dispatcher->didRefreshDisplay(displayID);
        });
    }
    
    Lock m_eventDispatcherLock;
    RefPtr<RemoteLayerTreeEventDispatcher> m_eventDispatcher WTF_GUARDED_BY_LOCK(m_eventDispatcherLock);
};


Ref<RemoteLayerTreeEventDispatcher> RemoteLayerTreeEventDispatcher::create(RemoteScrollingCoordinatorProxyMac& scrollingCoordinator, PageIdentifier pageIdentifier)
{
    return adoptRef(*new RemoteLayerTreeEventDispatcher(scrollingCoordinator, pageIdentifier));
}

static constexpr Seconds wheelEventHysteresisDuration { 500_ms };

WTF_MAKE_TZONE_ALLOCATED_IMPL(RemoteLayerTreeEventDispatcher);

RemoteLayerTreeEventDispatcher::RemoteLayerTreeEventDispatcher(RemoteScrollingCoordinatorProxyMac& scrollingCoordinator, PageIdentifier pageIdentifier)
    : m_scrollingCoordinator(WeakPtr { scrollingCoordinator })
    , m_pageIdentifier(pageIdentifier)
    , m_processPool(protect(scrollingCoordinator.webPageProxy().configuration())->processPool())
    , m_wheelEventDeltaFilter(WheelEventDeltaFilter::create())
    , m_displayLinkClient(makeUnique<RemoteLayerTreeEventDispatcherDisplayLinkClient>(*this))
    , m_wheelEventActivityHysteresis([weakThis = ThreadSafeWeakPtr { *this }](PAL::HysteresisState state) {
        if (RefPtr protectedThis = weakThis)
            protectedThis->wheelEventHysteresisUpdated(state);
    }, wheelEventHysteresisDuration)
    , m_signpostState(makeUniqueWithoutFastMallocCheck<RemoteLayerTreeEventDispatcherSignpostState>(RemoteLayerTreeEventDispatcherSignpostState::init()))
    , m_synchronizationState(makeUniqueWithoutFastMallocCheck<RemoteLayerTreeEventDispatcherState>(RemoteLayerTreeEventDispatcherState::init()))
#if ENABLE(MOMENTUM_EVENT_DISPATCHER)
    , m_momentumEventDispatcher(WTF::makeUnique<MomentumEventDispatcher>(*this))
#endif
{
}

RemoteLayerTreeEventDispatcher::~RemoteLayerTreeEventDispatcher()
{
    ASSERT(!m_displayRefreshObserverID);
    ASSERT(!m_delayedRenderingUpdateDetectionTimer);
#if ENABLE(MOMENTUM_EVENT_DISPATCHER)
    ASSERT(!m_momentumEventDispatcher);
#endif
}

RefPtr<RemoteScrollingTree> RemoteLayerTreeEventDispatcher::scrollingTree()
{
    RefPtr<RemoteScrollingTree> result;
    {
        Locker locker { m_scrollingTreeLock };
        result = m_scrollingTree;
    }
    
    return result;
}

// The phase test stays here, so the Swift body (and its retains of the event and the dispatcher) runs only when a momentum phase begins, not for every wheel event.
void RemoteLayerTreeEventDispatcher::cacheWheelEventScrollingAccelerationCurve(const NativeWebWheelEvent& wheelEvent)
{
    if (wheelEvent.momentumPhase() == WebWheelEvent::Phase::Began)
        cacheScrollingAccelerationCurveForMomentumBegan(wheelEvent);
}

void RemoteLayerTreeEventDispatcher::handleWheelEvent(Ref<WebWheelEvent> wheelEvent, RectEdges<WebCore::RubberBandingBehavior> rubberBandableEdges)
{
    ASSERT(isMainRunLoop());

    auto scrollingTree = this->scrollingTree();
    if (scrollingTree && scrollingTree->scrollingPerformanceTestingEnabled()) {
        if (wheelEvent->phase() == WebWheelEvent::Phase::Began)
            startFingerDownSignpostInterval();

        if (wheelEvent->phase() == WebWheelEvent::Phase::Ended)
            endFingerDownSignpostInterval();
    }

    willHandleWheelEvent(wheelEvent.copyRef());

    ScrollingThread::dispatch([dispatcher = Ref { *this }, wheelEvent = WTF::move(wheelEvent), rubberBandableEdges] {
        dispatcher->scrollingThreadHandleWheelEvent(wheelEvent, rubberBandableEdges);
    });
}

void RemoteLayerTreeEventDispatcher::wheelEventHandlingCompleted(const PlatformWheelEvent& wheelEvent, std::optional<FrameIdentifier> defaultHandlingFrameID, std::optional<ScrollingNodeID> scrollingNodeID, std::optional<WheelScrollGestureState> gestureState, bool wasHandled)
{
    copiedWheelEventHandlingCompleted(PlatformWheelEvent { wheelEvent }, defaultHandlingFrameID, scrollingNodeID, gestureState, wasHandled);
}

RefPtrRemoteScrollingCoordinatorProxyMac RemoteLayerTreeEventDispatcher::scrollingCoordinatorOnMainRunLoop(const RemoteLayerTreeEventDispatcherHandle& handle)
{
    return handle.object().m_scrollingCoordinator.get();
}

PlatformWheelEvent RemoteLayerTreeEventDispatcher::filteredWheelEvent(const PlatformWheelEvent& wheelEvent)
{
    m_wheelEventDeltaFilter->updateFromEvent(wheelEvent);

    auto filteredEvent = wheelEvent;
    if (WheelEventDeltaFilter::shouldApplyFilteringForEvent(wheelEvent))
        filteredEvent = m_wheelEventDeltaFilter->eventCopyWithFilteredDeltas(wheelEvent);
    else if (WheelEventDeltaFilter::shouldIncludeVelocityForEvent(wheelEvent))
        filteredEvent = m_wheelEventDeltaFilter->eventCopyWithVelocity(wheelEvent);

    return filteredEvent;
}

DisplayLink::Client& RemoteLayerTreeEventDispatcher::displayLinkClient() const
{
    RELEASE_ASSERT(m_displayLinkClient);
    return *m_displayLinkClient;
}

void RemoteLayerTreeEventDispatcher::invalidateDisplayLinkClient()
{
    protect(m_displayLinkClient)->invalidate();
}

void RemoteLayerTreeEventDispatcher::destroyDisplayLinkClient()
{
    m_displayLinkClient = nullptr;
}

void RemoteLayerTreeEventDispatcher::removeDisplayLinkClient()
{
    LOG_WITH_STREAM(DisplayLink, stream << "[UI ] RemoteLayerTreeEventDispatcher::removeDisplayLinkClient");

    if (RefPtr processPool = m_processPool.get())
        processPool->displayLinks().stopDisplayLinks(*protect(m_displayLinkClient));
    m_displayRefreshObserverID = { };
}

void RemoteLayerTreeEventDispatcher::startOrStopDisplayLinkOnMainThread()
{
    ASSERT(isMainRunLoop());

    if (needsDisplayLink()) {
        if (!m_displayRefreshObserverID)
            startDisplayLinkObserver();
    } else if (m_displayRefreshObserverID)
        stopDisplayLinkObserver();
}

bool RemoteLayerTreeEventDispatcher::needsDisplayLink()
{
#if ENABLE(MOMENTUM_EVENT_DISPATCHER)
    if (m_momentumEventDispatcherNeedsDisplayLink)
        return true;
#endif
    if (m_wheelEventActivityHysteresis.state() == PAL::HysteresisState::Started)
        return true;

#if ENABLE(THREADED_ANIMATIONS)
    {
        Locker lock { m_animationLock };
        if (m_monotonicTimelineRegistry && !m_monotonicTimelineRegistry->isEmpty())
            return true;
    }
#endif

    RefPtr scrollingTree = this->scrollingTree();
    return scrollingTree && scrollingTree->hasNodeWithActiveScrollAnimations();
}

void RemoteLayerTreeEventDispatcher::scheduleDelayedRenderingUpdateDetectionTimer(Seconds delay)
{
    ASSERT(ScrollingThread::isCurrentThread());

    if (!m_delayedRenderingUpdateDetectionTimer)
        m_delayedRenderingUpdateDetectionTimer = makeUnique<RunLoop::Timer>(RunLoop::currentSingleton(), "RemoteLayerTreeEventDispatcher::DelayedRenderingUpdateDetectionTimer"_s, [weakThis = ThreadSafeWeakPtr { *this }] {
            auto strongThis = weakThis.get();
            if (strongThis)
                strongThis->delayedRenderingUpdateDetectionTimerFired();
        });

    m_delayedRenderingUpdateDetectionTimer->startOneShot(delay);
}

void RemoteLayerTreeEventDispatcher::waitForRenderingUpdateCompletionOrTimeout()
{
    ASSERT(ScrollingThread::isCurrentThread());
    ASSERT_WITH_SECURITY_IMPLICATION(m_scrollingTreeLock.isLocked());

    remoteEventDispatcherWillWaitForRenderingUpdate(*m_synchronizationState, m_delayedRenderingUpdateDetectionTimer && m_delayedRenderingUpdateDetectionTimer->isActive());
    if (m_delayedRenderingUpdateDetectionTimer)
        m_delayedRenderingUpdateDetectionTimer->stop();

    auto currentTime = MonotonicTime::now();
    RefPtr scrollingTree = m_scrollingTree;
    auto timeout = remoteEventDispatcherRenderingUpdateTimeout(*m_synchronizationState, currentTime.secondsSinceEpoch().value(), scrollingTree->frameDuration().value(), scrollingTree->maxAllowableRenderingUpdateDurationForSynchronization().value());
    auto timeoutTime = MonotonicTime::fromRawSeconds(timeout.timeoutTime());
    if (timeout.wasClamped()) {
        RELEASE_LOG_ERROR(DisplayLink, "%p - [webPageID=%" PRIu64 "] RemoteLayerTreeEventDispatcher::waitForRenderingUpdateCompletionOrTimeout - bad timeout %.2fms into the future (frame duration %.2fms)", this, m_pageIdentifier.toUInt64(),
            (MonotonicTime::fromRawSeconds(timeout.unclampedTimeoutTime()) - currentTime).milliseconds(), scrollingTree->frameDuration().milliseconds());
    }

    bool becameIdle = m_stateCondition.waitUntil(m_scrollingTreeLock, timeoutTime, [&] {
        assertIsHeld(m_scrollingTreeLock);
        return remoteEventDispatcherIsIdle(*m_synchronizationState);
    });

    ASSERT(m_scrollingTreeLock.isLocked());

    if (!becameIdle) {
        remoteEventDispatcherRenderingUpdateWaitTimedOut(*m_synchronizationState);
        // At this point we know the main thread is taking too long in the rendering update,
        // so we give up trying to sync with the main thread and update layers here on the scrolling thread.
        // Dispatch to allow for the scrolling thread to handle any outstanding wheel events before we commit layers.
        ScrollingThread::dispatch([protectedThis = Ref { *this }]() {
            protectedThis->updateLayerPositionsAndAnimations();
        });
        tracePoint(ScrollingThreadRenderUpdateSyncEnd, 1);
    } else
        tracePoint(ScrollingThreadRenderUpdateSyncEnd);
}

bool RemoteLayerTreeEventDispatcher::scrollingTreeWasRecentlyActive()
{
    auto scrollingTree = this->scrollingTree();
    if (!scrollingTree)
        return false;

    if (scrollingTree->hasRecentActivity())
        return true;

    return false;
}

void RemoteLayerTreeEventDispatcher::waitForScrollingThreadToWaitForRenderingUpdate()
{
    BinarySemaphore semaphore;
    ScrollingThread::dispatch([protectedThis = Ref { *this }, &semaphore]() {
        Locker treeLocker { protectedThis->m_scrollingTreeLock };
        semaphore.signal();
        protectedThis->waitForRenderingUpdateCompletionOrTimeout();
    });
    semaphore.wait();
}

void RemoteLayerTreeEventDispatcher::renderingUpdateComplete()
{
    ASSERT(isMainRunLoop());

    bool appliedAnimatedValues = false;
#if ENABLE(THREADED_ANIMATIONS)
    // We only want to update scroll-driven animations in this situation
    // as time-based animations will always be udpated from the scrolling
    // following a call to didRefreshDisplay().
    appliedAnimatedValues = updateAnimations(AnimationStacksToUpdate::ProgressBasedOnly);
#endif

    Locker locker { m_scrollingTreeLock };

    if (remoteEventDispatcherRenderingUpdateComplete(*m_synchronizationState, appliedAnimatedValues))
        m_stateCondition.notifyOne();
}

bool RemoteLayerTreeEventDispatcherTreeLockAccess::displayDidRefresh(MonotonicTime now) const
{
    auto action = remoteEventDispatcherDisplayDidRefresh(*m_owner->m_synchronizationState, now.secondsSinceEpoch().value());
    if (action.schedulesRenderingUpdateDetection())
        m_owner->scheduleDelayedRenderingUpdateDetectionTimer(Seconds { action.renderingUpdateDetectionDelay() });
    return action.needsUpdateLayerPositionsAndAnimations();
}

bool RemoteLayerTreeEventDispatcherTreeLockAccess::mainThreadWillStartRenderingUpdate() const
{
    return remoteEventDispatcherMainThreadWillStartRenderingUpdate(*m_owner->m_synchronizationState);
}

void RemoteLayerTreeEventDispatcherTreeLockAccess::mainThreadDidStartRenderingUpdate() const
{
    remoteEventDispatcherMainThreadDidStartRenderingUpdate(*m_owner->m_synchronizationState);
}

bool RemoteLayerTreeEventDispatcherTreeLockAccess::takeNeedsMainThreadFlush() const
{
    return remoteEventDispatcherTakeNeedsMainThreadFlush(*m_owner->m_synchronizationState);
}

#if ENABLE(THREADED_ANIMATIONS)
void RemoteLayerTreeEventDispatcher::lockForAnimationChanges()
{
    ASSERT(isMainRunLoop());
    m_animationLock.lock();
}

void RemoteLayerTreeEventDispatcher::unlockForAnimationChanges()
{
    ASSERT(isMainRunLoop());
    m_animationLock.unlock();
    startOrStopDisplayLink();
}

void RemoteLayerTreeEventDispatcher::updateTimelinesRegistration(WebCore::ProcessIdentifier processIdentifier, const WebCore::AcceleratedTimelinesUpdate& timelinesUpdate, MonotonicTime now)
{
    assertIsHeld(m_animationLock);
    if (auto scrollingTree = this->scrollingTree())
        scrollingTree->updateTimelinesRegistration(processIdentifier, timelinesUpdate);
    if (!m_monotonicTimelineRegistry)
        m_monotonicTimelineRegistry = makeUnique<RemoteMonotonicTimelineRegistry>();
    m_monotonicTimelineRegistry->update(processIdentifier, timelinesUpdate, now);
    if (m_monotonicTimelineRegistry->isEmpty())
        m_monotonicTimelineRegistry = nullptr;
}

RefPtr<const RemoteAnimationStack> RemoteLayerTreeEventDispatcher::animationStackForNodeWithIDForTesting(WebCore::PlatformLayerIdentifier layerID) const
{
    assertIsHeld(m_animationLock);
    return m_animationStacks.get(layerID);
}
#endif

void RemoteLayerTreeEventDispatcher::startFingerDownSignpostInterval()
{
    if (remoteEventDispatcherStartFingerDownInterval(*m_signpostState))
        WTFBeginSignpostAlways(nullptr, ScrollingPerformanceTestFingerDownInterval, "isAnimation=YES;");
}

void RemoteLayerTreeEventDispatcher::endFingerDownSignpostInterval()
{
    if (remoteEventDispatcherEndFingerDownInterval(*m_signpostState))
        WTFEndSignpostAlways(nullptr, ScrollingPerformanceTestFingerDownInterval, "isAnimation=YES;");
}

void RemoteLayerTreeEventDispatcher::startMomentumSignpostInterval()
{
    if (remoteEventDispatcherStartMomentumInterval(*m_signpostState))
        WTFBeginSignpostAlways(nullptr, ScrollingPerformanceTestMomentumInterval, "isAnimation=YES;");
}

void RemoteLayerTreeEventDispatcher::endMomentumSignpostInterval()
{
    if (remoteEventDispatcherEndMomentumInterval(*m_signpostState))
        WTFEndSignpostAlways(nullptr, ScrollingPerformanceTestMomentumInterval, "isAnimation=YES;");
}

#if ENABLE(MOMENTUM_EVENT_DISPATCHER)
bool RemoteLayerTreeEventDispatcher::syntheticWheelEventEndsMomentumSignpostInterval(const WebWheelEvent& event)
{
    return remoteEventDispatcherSyntheticEventEndsMomentumInterval(*m_signpostState, event.delta().height(), event.momentumPhase() == WebWheelEvent::Phase::Ended);
}

void RemoteLayerTreeEventDispatcher::stopDisplayDidRefreshCallbacks(PlatformDisplayID)
{
    ASSERT(m_momentumEventDispatcherNeedsDisplayLink);
    m_momentumEventDispatcherNeedsDisplayLink = false;
    assertIsHeld(m_momentumEventDispatcherLock);
    if (m_momentumEventDispatcher)
        startOrStopDisplayLink();
}

#if ENABLE(MOMENTUM_EVENT_DISPATCHER_TEMPORARY_LOGGING)
void RemoteLayerTreeEventDispatcher::flushMomentumEventLoggingSoon()
{
    RunLoop::currentSingleton().dispatchAfter(1_s, [protectedThis = Ref { *this }] {
        Lock locker { protectedThis->m_momentumEventDispatcherLock };
        if (protectedThis->m_momentumEventDispatcher)
            protectedThis->m_momentumEventDispatcher->flushLog();
    });
}
#endif // ENABLE(MOMENTUM_EVENT_DISPATCHER_TEMPORARY_LOGGING)
#endif // ENABLE(MOMENTUM_EVENT_DISPATCHER)

} // namespace WebKit

#endif // PLATFORM(MAC)
