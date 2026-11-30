/*
 * Copyright (C) 2022-2025 Apple Inc. All rights reserved.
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
#import "RemoteLayerTreeDrawingAreaProxyMac.h"

#if PLATFORM(MAC)

#import "APIPageConfiguration.h"
#import "DrawingArea.h"
#import "DrawingAreaMessages.h"
#import "MessageSenderInlines.h"
#import "RemoteLayerTreeCommitBundle.h"
#import "RemoteLayerTreeScrollingPerformanceData.h"
#import "RemoteScrollingCoordinatorProxyMac.h"
#import "TransientZoomState.h"
#import "WebPageProxy.h"
#import "WebPreferences.h"
#import "WebProcessPool.h"
#import "WebProcessProxy.h"
#import <QuartzCore/QuartzCore.h>
#import <WebCore/FloatPoint.h>
#import <WebCore/GeometryUtilities.h>
#import <WebCore/LayoutRect.h>
#import <WebCore/NSScrollerImpDetails.h>
#import <pal/spi/cocoa/QuartzCoreSPI.h>
#import <pal/spi/mac/NSScrollerImpSPI.h>
#import <wtf/ApproximateTime.h>
#import <wtf/BlockPtr.h>
#import <wtf/TZoneMallocInlines.h>
#import <wtf/text/TextStream.h>

namespace WebKit {
using namespace WebCore;

WTF_MAKE_TZONE_ALLOCATED_IMPL(RemoteLayerTreeDrawingAreaProxyMac);


class RemoteLayerTreeDisplayLinkClient final : public DisplayLink::Client, public ThreadSafeRefCounted<RemoteLayerTreeDisplayLinkClient> {
    WTF_MAKE_TZONE_ALLOCATED(RemoteLayerTreeDisplayLinkClient);
    WTF_OVERRIDE_DELETE_FOR_CHECKED_PTR(RemoteLayerTreeDisplayLinkClient);
public:
    static Ref<RemoteLayerTreeDisplayLinkClient> create(WebPageProxyIdentifier pageID)
    {
        return adoptRef(*new RemoteLayerTreeDisplayLinkClient(pageID));
    }

private:
    explicit RemoteLayerTreeDisplayLinkClient(WebPageProxyIdentifier pageID)
        : m_pageIdentifier(pageID)
    {
    }

    void displayLinkFired(WebCore::PlatformDisplayID, WebCore::DisplayUpdate, bool wantsFullSpeedUpdates, bool anyObserverWantsCallback) override;

    WebPageProxyIdentifier m_pageIdentifier;
    // NaN means no pending dispatch. Otherwise, stores the ApproximateTime when the pending dispatch was posted.
    std::atomic<double> m_pendingMainThreadDispatchTime { std::numeric_limits<double>::quiet_NaN() };
};

WTF_MAKE_TZONE_ALLOCATED_IMPL(RemoteLayerTreeDisplayLinkClient);

// This is called off the main thread.
void RemoteLayerTreeDisplayLinkClient::displayLinkFired(WebCore::PlatformDisplayID /* displayID */, WebCore::DisplayUpdate /* displayUpdate */, bool /* wantsFullSpeedUpdates */, bool /* anyObserverWantsCallback */)
{
    auto now = ApproximateTime::now().secondsSinceEpoch().value();
    auto existingTime = m_pendingMainThreadDispatchTime.load(std::memory_order_relaxed);

    if (!std::isnan(existingTime)) {
        auto pendingDuration = Seconds(now - existingTime);
        static constexpr auto timeoutDuration = 500_ms;
        if (pendingDuration < timeoutDuration)
            return;

        RELEASE_LOG_ERROR(DisplayLink, "RemoteLayerTreeDisplayLinkClient %p: pending main thread dispatch stuck for %.2fs, forcing dispatch", this, pendingDuration.value());
    }

    m_pendingMainThreadDispatchTime.store(now, std::memory_order_relaxed);

    RunLoop::mainSingleton().dispatch([this, protectedThis = Ref { *this }]() {
        m_pendingMainThreadDispatchTime.store(std::numeric_limits<double>::quiet_NaN(), std::memory_order_relaxed);

        RefPtr page = WebProcessProxy::webPage(m_pageIdentifier);
        if (!page)
            return;

        RefPtr drawingArea = dynamicDowncast<RemoteLayerTreeDrawingAreaProxy>(page->drawingArea());
        if (!drawingArea)
            return;

        drawingArea->didRefreshDisplay();
    });
}

Ref<RemoteLayerTreeDrawingAreaProxyMac> RemoteLayerTreeDrawingAreaProxyMac::create(WebPageProxy& page, WebProcessProxy& webProcessProxy)
{
    return adoptRef(*new RemoteLayerTreeDrawingAreaProxyMac(page, webProcessProxy));
}

RemoteLayerTreeDrawingAreaProxyMac::RemoteLayerTreeDrawingAreaProxyMac(WebPageProxy& pageProxy, WebProcessProxy& webProcessProxy)
    : RemoteLayerTreeDrawingAreaProxy(pageProxy, webProcessProxy)
    , m_displayLinkClient(RemoteLayerTreeDisplayLinkClient::create(pageProxy.identifier()))
    , m_processPool(pageProxy.configuration().processPool())
{
}

RemoteLayerTreeDrawingAreaProxyMac::~RemoteLayerTreeDrawingAreaProxyMac()
{
    if (RefPtr processPool = m_processPool.get())
        processPool->displayLinks().stopDisplayLinks(m_displayLinkClient);
}

Ref<RemoteScrollingCoordinatorProxy> RemoteLayerTreeDrawingAreaProxyMac::createScrollingCoordinatorProxy() const
{
    return adoptRef(*new RemoteScrollingCoordinatorProxyMac(*protect(page())));
}

DisplayLink* RemoteLayerTreeDrawingAreaProxyMac::existingDisplayLink()
{
    if (!m_displayID)
        return nullptr;

    RefPtr page = this->page();
    if (!page)
        return nullptr;

    return page->configuration().processPool().displayLinks().existingDisplayLinkForDisplay(*m_displayID);
}

DisplayLink& RemoteLayerTreeDrawingAreaProxyMac::displayLink()
{
    ASSERT(m_displayID);

    auto& displayLinks = protect(page()->configuration())->processPool().displayLinks();
    return displayLinks.displayLinkForDisplay(*m_displayID);
}

DisplayLink::Client& RemoteLayerTreeDrawingAreaProxyMac::displayLinkClient() const
{
    return m_displayLinkClient;
}

String RemoteLayerTreeDrawingAreaProxyMac::logIdentifier() const
{
    TextStream stream;
    stream << this;
    return stream.release();
}

void RemoteLayerTreeDrawingAreaProxyMac::didCommitLayerTree(IPC::Connection&, const RemoteLayerTreeTransaction& transaction, const RemoteScrollingCoordinatorTransaction&, const std::optional<MainFrameData>& mainFrameData, const TransactionID& transactionID)
{
    if (!mainFrameData)
        return;

    didCommitMainFrameLayerTree(*mainFrameData, transactionID);

    // Swift reaches the scrolling performance data only as unsafe: the page returns it as a lifetime-bound pointer.
    if (transaction.createdLayers().size() > 0) {
        RefPtr page = this->page();
        if (WebKit::RemoteLayerTreeScrollingPerformanceData* scrollPerfData = page->scrollingPerformanceData())
            scrollPerfData->didCommitLayerTree(LayoutRect(transaction.scrollPosition(), mainFrameData->baseLayoutViewportSize));
    }

    layoutBannerLayers(transaction);
}

#if ENABLE(HORIZONTAL_BANNER_VIEW_OVERLAYS)
void RemoteLayerTreeDrawingAreaProxyMac::updateTransientZoomStateForScrollPocket(std::optional<TransientZoomState> state)
{
    if (RefPtr page = this->page()) {
        if (RefPtr pageClient = page->pageClient())
            pageClient->didUpdateTransientZoomStateForScrollPocket(state);
    }
}
#endif

void RemoteLayerTreeDrawingAreaProxyMac::sendAdjustTransientZoom(double scale, FloatPoint originInLayerForPageScale)
{
    // FIXME: Only send these messages as fast as the web process is responding to them.
    send(Messages::DrawingArea::AdjustTransientZoom(scale, originInLayerForPageScale));
}

RemoteLayerTreeDrawingAreaProxyMac* RemoteLayerTreeDrawingAreaProxyMac::fromPage(WebPageProxy& page)
{
    return downcast<RemoteLayerTreeDrawingAreaProxyMac>(page.drawingArea());
}

void RemoteLayerTreeDrawingAreaProxyMac::sendColorSpace(WebProcessProxy& webProcess, const WebCore::ColorSpace& colorSpace)
{
    webProcess.send(Messages::DrawingArea::SetColorSpace(colorSpace), identifier());
}

uint64_t RemoteLayerTreeDrawingAreaProxyMac::installIncomingSyncMessageCallback(IPC::Connection& connection, void (^callback)(void))
{
    return connection.installIncomingSyncMessageCallback([callback = makeBlockPtr(callback)] {
        callback();
    });
}


} // namespace WebKit

#endif // PLATFORM(MAC)
