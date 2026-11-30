/*
 * Copyright (C) 2012-2025 Apple Inc. All rights reserved.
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
#import "RemoteLayerTreeDrawingAreaProxy.h"

#import "DrawingAreaMessages.h"
#import "DrawingAreaProxyMessages.h"
#import "LayerProperties.h"
#import "Logging.h"
#import "MessageSenderInlines.h"
#import "ProcessThrottler.h"
#import "RemoteLayerTreeCommitBundle.h"
#import "RemoteLayerTreeDrawingAreaProxyMessages.h"
#import "RemotePageProxy.h"
#import "RemoteScrollingCoordinatorProxy.h"
#import "RemoteScrollingTreeCocoa.h"
#import "WKRemoteLayerTreeDrawingAreaState.h"
#if PLATFORM(IOS_FAMILY) && ENABLE(OVERLAY_REGIONS_IN_EVENT_REGION)
#import "RemoteScrollingCoordinatorProxyIOS.h"
#endif
#import "WebFrameProxy.h"
#import "WebPageMessages.h"
#import "WebPageProxy.h"
#import "WebProcessProxy.h"
#import "WindowKind.h"
#import <QuartzCore/CATextLayer.h>
#import <QuartzCore/QuartzCore.h>
#import <WebCore/AnimationFrameRate.h>
#import <WebCore/IOSurfacePool.h>
#import <WebCore/ScrollTypes.h>
#import <WebCore/ScrollView.h>
#import <pal/spi/cocoa/QuartzCoreSPI.h>
#import <wtf/Borrow.h>
#import <wtf/CallbackAggregator.h>
#import <wtf/MachSendRight.h>
#import <wtf/StdLibExtras.h>
#import <wtf/SystemTracing.h>
#import <wtf/TZoneMallocInlines.h>

@interface _WKSlowFrameHUDLayer : CALayer {
    WeakPtr<WebKit::RemoteLayerTreeDrawingAreaProxy> _drawingArea;
}
- (id)initWithDrawingArea:(WebKit::RemoteLayerTreeDrawingAreaProxy*)drawingArea;
@end

@implementation _WKSlowFrameHUDLayer
- (id)initWithDrawingArea:(WebKit::RemoteLayerTreeDrawingAreaProxy*)drawingArea
{
    self = [super init];
    if (!self)
        return nil;
    _drawingArea = drawingArea;
    return self;
}

- (void)drawInContext:(CGContextRef)cgContext
{
    if (RefPtr drawingArea = _drawingArea.get())
        drawingArea->drawSlowFrameIndicator(cgContext);
}
@end

namespace WebKit {
using namespace IPC;
using namespace WebCore;



WTF_MAKE_TZONE_ALLOCATED_IMPL(RemoteLayerTreeDrawingAreaProxy);

RemoteLayerTreeDrawingAreaProxy::RemoteLayerTreeDrawingAreaProxy(WebPageProxy& pageProxy, WebProcessProxy& webProcessProxy)
    : DrawingAreaProxy(pageProxy, webProcessProxy)
    , m_remoteLayerTreeHost(makeUnique<RemoteLayerTreeHost>(*this, RemoteLayerTreeHost::Role::Primary))
    , m_state(adoptNS([[WKRemoteLayerTreeDrawingAreaState alloc] initWithWebProcessIdentifier:webProcessProxy.coreProcessIdentifier().toUInt64()]))
{
    // We don't want to pool surfaces in the UI process.
    // FIXME: We should do this somewhere else.
    IOSurfacePool::sharedPoolSingleton().setPoolSize(0);

    if (protect(pageProxy.preferences())->tiledScrollingIndicatorVisible())
        initializeDebugIndicator();

    if (protect(pageProxy.preferences())->slowFrameIndicatorVisible())
        initializeSlowFrameIndicator();
}

RemoteLayerTreeDrawingAreaProxy::~RemoteLayerTreeDrawingAreaProxy() = default;

WKRemoteLayerTreeDrawingAreaState *RemoteLayerTreeDrawingAreaProxy::state() const
{
    return m_state.get();
}

std::span<IPC::ReceiverName> RemoteLayerTreeDrawingAreaProxy::messageReceiverNames() const
{
    static std::array<IPC::ReceiverName, 2> names { Messages::DrawingAreaProxy::messageReceiverName(), Messages::RemoteLayerTreeDrawingAreaProxy::messageReceiverName() };
    return { names };
}

std::unique_ptr<RemoteLayerTreeHost> RemoteLayerTreeDrawingAreaProxy::detachRemoteLayerTreeHost()
{
    m_remoteLayerTreeHost->detachFromDrawingArea();
    return WTF::move(m_remoteLayerTreeHost);
}

void RemoteLayerTreeDrawingAreaProxy::deviceScaleFactorDidChange(CompletionHandler<void()>&& completionHandler)
{
    Ref aggregator = CallbackAggregator::create(WTF::move(completionHandler));
    forEachProcess([&](WebProcessProxy& webProcess) {
        if (RefPtr page = this->page())
            webProcess.sendWithAsyncReply(Messages::DrawingArea::SetDeviceScaleFactor(page->deviceScaleFactor()), [aggregator] { }, identifier());
    });
}

void RemoteLayerTreeDrawingAreaProxy::sendUpdateGeometry()
{
    RefPtr page = this->page();
    if (!page)
        return;

    m_lastSentMinimumSizeForAutoLayout = page->minimumSizeForAutoLayout();
    m_lastSentSizeToContentAutoSizeMaximumSize = page->sizeToContentAutoSizeMaximumSize();
    m_lastSentSize = size();

    dispatchSetObscuredContentInsets();

    m_isWaitingForDidUpdateGeometry = true;
    sendWithAsyncReply(Messages::DrawingArea::UpdateGeometry(size(), false /* flushSynchronously */, MachSendRight()), [weakThis = WeakPtr { this }] {
        if (RefPtr protectedThis = weakThis)
            protectedThis->didUpdateGeometry();
    });
}

bool RemoteLayerTreeDrawingAreaProxy::isWebProcessConnection(const IPC::Connection& connection) const
{
    return webProcessProxy().hasConnection(connection);
}

IPC::Connection* RemoteLayerTreeDrawingAreaProxy::connectionForIdentifier(WebCore::ProcessIdentifier processIdentifier)
{
    RefPtr webProcess = WebProcessProxy::processForIdentifier(processIdentifier);
    if (webProcess && webProcess->hasConnection())
        return &webProcess->connection();
    return nullptr;
}

MachSendRight RemoteLayerTreeDrawingAreaProxy::createFence()
{
    return DrawingAreaProxy::createFence();
}

void RemoteLayerTreeDrawingAreaProxy::forEachProcess(NOESCAPE const Function<void(WebProcessProxy&)>& callback)
{
    callback(webProcessProxy());
    for (auto identifier : remotePageProcessIdentifiers()) {
        if (RefPtr webProcess = WebProcessProxy::processForIdentifier(identifier))
            callback(*webProcess);
    }
}

void RemoteLayerTreeDrawingAreaProxy::commitLayerTree(IPC::Connection& connection, const RemoteLayerTreeCommitBundle& bundle, RemoteLayerTreeFullState&&, HashMap<ImageBufferSetIdentifier, std::unique_ptr<BufferSetBackendHandle>>&& handlesMap)
{
    // FIXME: If not empty, use RemoteLayerTreeFullState to create a mirror of the layer tree.
    LOG_WITH_STREAM(RemoteLayerTree, stream << "RemoteLayerTreeDrawingAreaProxy::commitLayerTree page data: " << bundle.pageData.description());
    if (bundle.mainFrameData)
        LOG_WITH_STREAM(RemoteLayerTree, stream << "RemoteLayerTreeDrawingAreaProxy::commitLayerTree main frame data: " << bundle.mainFrameData->description());
    LOG_WITH_STREAM(RemoteLayerTree, stream << "RemoteLayerTreeDrawingAreaProxy::commitLayerTree bundle data: " << bundle.description());
    if (!validateCommitLayerTree(connection, bundle.webPageID, bundle.transactionID, !!bundle.mainFrameData))
        return;

    // The `sendRights` vector must have __block scope to be captured by
    // the commit handler block below without the need to copy it.
    __block Vector<MachSendRight, 16> sendRights;
    Borrow borrowedTransactions = bundle.transactions;
    for (auto& transaction : borrowedTransactions) {
        // commitLayerTreeTransaction consumes the incoming buffers, so we need to grab them first.
        CheckedRef removeLayerTreeTransaction = transaction.first.get();
        for (auto& [layerID, properties] : removeLayerTreeTransaction->changedLayerProperties()) {
            removeLayerTreeTransaction->noteChangedLayerForSwift(layerID, properties.get());
            auto* backingStoreProperties = properties->backingStoreOrProperties.properties.get();
            if (!backingStoreProperties)
                continue;
            if (backingStoreProperties->bufferSetIdentifier()) {
                auto iter = handlesMap.find(*backingStoreProperties->bufferSetIdentifier());
                if (iter != handlesMap.end())
                    backingStoreProperties->setBackendHandle(*iter->value);
            }
            if (const auto& backendHandle = backingStoreProperties->bufferHandle()) {
                if (const auto* sendRight = std::get_if<MachSendRight>(&backendHandle.value()))
                    sendRights.append(*sendRight);
            }
        }
    }

    RefPtr page = this->page();
    auto disposition = takeCommitAndApplyPageState(page.get(), connection, bundle.transactionID, bundle.editorState, bundle.mainFrameData, bundle.pageData);
    if (disposition == CommitLayerTreeDisposition::Dropped)
        return;
    ASSERT(page);
    bool completedCommitWasDelayed = disposition == CommitLayerTreeDisposition::Delayed;

    for (auto& [frameID, edges] : borrow(bundle.fixedContainerEdges))
        page->didReceiveFixedContainerEdges(connection, frameID, edges);

    WeakPtr weakThis { *this };

    for (auto& transaction : borrowedTransactions) {
        commitLayerTreeTransaction(*page, connection, CheckedRef { transaction.first.get() }.get(), CheckedRef { transaction.second.get() }.get(), transaction.first->remoteContextHostedIdentifier() ? std::nullopt : bundle.mainFrameData, bundle.pageData, bundle.transactionID);
        if (!weakThis)
            return;
    }

    replyToCommitLayerTreeCallbacks(*page, connection, bundle.pageData);

    // Keep IOSurface send rights alive until the transaction is commited, otherwise we will
    // prematurely drop the only reference to them, and `inUse` will be wrong for a brief window.
    if (!sendRights.isEmpty())
        [CATransaction addCommitHandler:^{ sendRights.clear(); } forPhase:kCATransactionPhasePostCommit];

    finishCommitLayerTree(*page, connection, completedCommitWasDelayed, bundle.startTime);
}

void RemoteLayerTreeDrawingAreaProxy::replyToTransactionCallback(IPC::Connection& connection, IPC::AsyncReplyID callbackID)
{
    if (auto callback = connection.takeAsyncReplyHandler(callbackID))
        callback(nullptr, nullptr);
}

void RemoteLayerTreeDrawingAreaProxy::emitSlowFrameSignpost()
{
    WTFEmitSignpost(this, WebKitPerformance, "slowFrame");
}

#if ENABLE(TOUCH_EVENT_REGIONS)
WebCore::TrackingType RemoteLayerTreeDrawingAreaProxy::eventTrackingTypeForPoint(WebCore::EventTrackingRegions::EventType eventType, IntPoint location)
{
    RefPtr page = this->page();
    if (!page)
        return WebCore::TrackingType::NotTracking;
    Ref preferences = page->preferences();
    if (!preferences->alwaysUseTouchEventRegions() && !preferences->siteIsolationEnabled())
        return WebCore::TrackingType::NotTracking;

    FloatPoint localLocation = location;
    RetainPtr rootLayer = remoteLayerTreeHost().rootLayer();
    return eventRegionForPoint(rootLayer.get(), localLocation).transform([eventType, &localLocation](const WebCore::EventRegion& eventRegion) {
        return eventRegion.eventTrackingTypeForPoint(eventType, roundedIntPoint(localLocation));
    }).value_or(WebCore::TrackingType::NotTracking);
}
#endif

#if HAVE(NSREFRESHCONTROLLER)
void RemoteLayerTreeDrawingAreaProxy::topScrollStretchDidChange(WebPageProxy& page, float topScrollStretch)
{
    if (RefPtr pageClient = page.pageClient())
        pageClient->topScrollStretchDidChange(topScrollStretch);
}
#endif

#if ENABLE(OVERLAY_REGIONS_IN_EVENT_REGION)
void RemoteLayerTreeDrawingAreaProxy::updateOverlayRegions(RemoteScrollingCoordinatorProxy& scrollingCoordinatorProxy, const RemoteLayerTreeTransaction& layerTreeTransaction)
{
    if (layerTreeTransaction.changedLayerProperties().size() || layerTreeTransaction.destroyedLayers().size())
        scrollingCoordinatorProxy.updateOverlayRegions(layerTreeTransaction.destroyedLayers());
}
#endif

#if PLATFORM(MAC)
RetainPtr<CALayer> RemoteLayerTreeDrawingAreaProxy::headerBannerLayer() const
{
    RefPtr page = this->page();
    return page ? page->headerBannerLayer() : nil;
}

RetainPtr<CALayer> RemoteLayerTreeDrawingAreaProxy::footerBannerLayer() const
{
    RefPtr page = this->page();
    return page ? page->footerBannerLayer() : nil;
}
#endif

void RemoteLayerTreeDrawingAreaProxy::commitLayerTreeForTesting(IPC::Connection& connection, RemoteLayerTreeCommitBundle&& bundle, RemoteLayerTreeFullState&& fullState, HashMap<ImageBufferSetIdentifier, std::unique_ptr<BufferSetBackendHandle>>&& handlesMap, bool primePendingCommit)
{
    if (primePendingCommit)
        primePendingCommitForTesting(remotePageProcessIdentifier(connection), bundle.transactionID);
    commitLayerTree(connection, bundle, WTF::move(fullState), WTF::move(handlesMap));
}

void RemoteLayerTreeDrawingAreaProxy::asyncSetLayerContents(IPC::Connection& connection, WebCore::PlatformLayerIdentifier layerID, RemoteLayerBackingStoreProperties&& properties)
{
    MESSAGE_CHECK_BASE(layerID.processIdentifier() == WebProcessProxy::fromConnection(connection)->coreProcessIdentifier(), connection);
    m_remoteLayerTreeHost->asyncSetLayerContents(layerID, WTF::move(properties));
}

void RemoteLayerTreeDrawingAreaProxy::setLayerContentsFromAnotherProcess(WebCore::PlatformLayerIdentifier layerID, RemoteLayerBackingStoreProperties&& properties)
{
    m_remoteLayerTreeHost->asyncSetLayerContents(layerID, WTF::move(properties));
}

bool RemoteLayerTreeDrawingAreaProxy::completeDisplayOnlyImage(RemoteSnapshotIdentifier image, ImageBufferBackendHandle&& handle)
{
    return m_remoteLayerTreeHost && m_remoteLayerTreeHost->completeDisplayOnlyImage(image, WTF::move(handle));
}

void RemoteLayerTreeDrawingAreaProxy::acceleratedAnimationDidStart(WebCore::PlatformLayerIdentifier layerID, const String& key, MonotonicTime startTime)
{
    if (RefPtr connection = connectionForIdentifier(layerID.processIdentifier()))
        connection->send(Messages::DrawingArea::AcceleratedAnimationDidStart(layerID, key, startTime), identifier());
}

void RemoteLayerTreeDrawingAreaProxy::acceleratedAnimationDidEnd(WebCore::PlatformLayerIdentifier layerID, const String& key)
{
    if (RefPtr connection = connectionForIdentifier(layerID.processIdentifier()))
        connection->send(Messages::DrawingArea::AcceleratedAnimationDidEnd(layerID, key), identifier());
}


void RemoteLayerTreeDrawingAreaProxy::initializeDebugIndicator()
{
    lazyInitialize(m_debugIndicatorLayerTreeHost, makeUnique<RemoteLayerTreeHost>(*this, RemoteLayerTreeHost::Role::DebugIndicator));

    lazyInitialize(m_tileMapHostLayer, adoptNS([[CALayer alloc] init]));
    lazyInitialize(m_exposedRectIndicatorLayer, adoptNS([[CALayer alloc] init]));
    configureDebugIndicatorLayers();
}

void RemoteLayerTreeDrawingAreaProxy::initializeSlowFrameIndicator()
{
    lazyInitialize(m_slowFrameIndicatorLayer, adoptNS([[_WKSlowFrameHUDLayer alloc] initWithDrawingArea:this]));
    configureSlowFrameIndicatorLayer();
}

IPC::Error RemoteLayerTreeDrawingAreaProxy::sendDisplayDidRefresh(IPC::Connection& connection)
{
    // Waiting for CA to commit is insufficient, because the render server can still be
    // using our backing store. We can improve this by waiting for the render server to commit
    // if we find API to do so, but for now we will make extra buffers if need be.
    return connection.send(Messages::DrawingArea::DisplayDidRefresh(MonotonicTime::now()), identifier());
}

IPC::Error RemoteLayerTreeDrawingAreaProxy::sendDisplayDidRefreshToProcess(WebProcessProxy& process)
{
    // Nothing known drops the connection after the caller's hasConnection(), but the caller sends scrolling tree updates first.
    if (!process.hasConnection())
        return IPC::Error::NoError;
    return sendDisplayDidRefresh(process.connection());
}

uint64_t RemoteLayerTreeDrawingAreaProxy::remotePageProcessIdentifier(const IPC::Connection& connection) const
{
    if (isWebProcessConnection(connection))
        return 0;
    return WebProcessProxy::fromConnection(connection)->coreProcessIdentifier().toUInt64();
}

std::optional<TransactionID> RemoteLayerTreeDrawingAreaProxy::committedLayerTreeTransactionIDForTesting(IPC::Connection& connection)
{
    return committedLayerTreeTransactionIDOfProcessForTesting(remotePageProcessIdentifier(connection));
}

IPC::Error RemoteLayerTreeDrawingAreaProxy::waitForPendingCommitMessage(IPC::Connection& connection, PendingCommitMessage message, Seconds timeout)
{
    switch (message) {
    case PendingCommitMessage::NotifyPendingCommitLayerTree:
        return connection.waitForAndDispatchImmediately<Messages::RemoteLayerTreeDrawingAreaProxy::NotifyPendingCommitLayerTree>(identifier(), timeout, IPC::WaitForOption::InterruptWaitingIfSyncMessageArrives);
    case PendingCommitMessage::NotifyFlushingLayerTree:
        return connection.waitForAndDispatchImmediately<Messages::RemoteLayerTreeDrawingAreaProxy::NotifyFlushingLayerTree>(identifier(), timeout, IPC::WaitForOption::InterruptWaitingIfSyncMessageArrives);
    case PendingCommitMessage::CommitLayerTree:
        return connection.waitForAndDispatchImmediately<Messages::RemoteLayerTreeDrawingAreaProxy::CommitLayerTree>(identifier(), timeout, IPC::WaitForOption::InterruptWaitingIfSyncMessageArrives);
    }
    RELEASE_ASSERT_NOT_REACHED();
}

void RemoteLayerTreeDrawingAreaProxy::hideContentUntilPendingUpdate()
{
    if (!m_remoteLayerTreeHost)
        return;
    RELEASE_LOG(RemoteLayerTree, "RemoteLayerTreeDrawingAreaProxy(%" PRIu64 ")::hideContentUntilPendingUpdate", identifier().toUInt64());
    m_replyForUnhidingContent = webProcessProxy().sendWithAsyncReply(Messages::DrawingArea::DispatchAfterEnsuringDrawing(), [] () { }, messageSenderDestinationID(), { }, WebProcessProxy::ShouldStartProcessThrottlerActivity::No);
    m_remoteLayerTreeHost->detachRootLayer();
    m_hasDetachedRootLayer = true;
}

RetainPtr<CALayer> RemoteLayerTreeDrawingAreaProxy::layerWithIDForTesting(WebCore::PlatformLayerIdentifier layerID) const
{
    return m_remoteLayerTreeHost->layerWithIDForTesting(layerID);
}

#if ENABLE(THREADED_ANIMATIONS)
void RemoteLayerTreeDrawingAreaProxy::updateTimelinesRegistration(WebCore::ProcessIdentifier processIdentifier, const WebCore::AcceleratedTimelinesUpdate& timelinesUpdate, MonotonicTime now)
{
    if (RefPtr page = this->page()) {
        if (RefPtr scrollingCoordinatorProxy = page->scrollingCoordinatorProxy())
            scrollingCoordinatorProxy->updateTimelinesRegistration(processIdentifier, timelinesUpdate, now);
    }
}

RefPtr<const RemoteAnimationTimeline> RemoteLayerTreeDrawingAreaProxy::timeline(const TimelineID& timelineID) const
{
    if (RefPtr page = this->page()) {
        if (RefPtr scrollingCoordinatorProxy = page->scrollingCoordinatorProxy())
            return scrollingCoordinatorProxy->timeline(timelineID);
    }
    return nullptr;
}
#endif // ENABLE(THREADED_ANIMATIONS)

} // namespace WebKit
