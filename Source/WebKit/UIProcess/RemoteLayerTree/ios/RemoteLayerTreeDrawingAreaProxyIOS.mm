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
#import "RemoteLayerTreeDrawingAreaProxyIOS.h"

#if PLATFORM(IOS_FAMILY)

#import "CAFrameRateRangeUtilities.h"
#import "PageClient.h"
#import "RemoteLayerTreeCommitBundle.h"
#import "RemoteLayerTreeScrollingPerformanceData.h"
#import "RemoteScrollingCoordinatorProxyIOS.h"
#import "WebPageProxy.h"
#import "WebPreferences.h"
#import "WebProcessProxy.h"
#import <QuartzCore/CADisplayLink.h>
#import <UIKit/UIScreen.h>
#import <WebCore/LocalFrameView.h>
#import <WebCore/ScrollView.h>
#import <pal/spi/cocoa/QuartzCoreSPI.h>
#import <wtf/TZoneMallocInlines.h>

static void* displayRefreshRateObservationContext = &displayRefreshRateObservationContext;

@implementation WKDisplayLinkHandler (RefreshRateObservation)

- (void)startObservingRefreshRateOfDisplayLink:(CADisplayLink *)displayLink
{
    [displayLink addObserver:self forKeyPath:@"display.refreshRate" options:NSKeyValueObservingOptionNew context:displayRefreshRateObservationContext];
}

- (void)stopObservingRefreshRateOfDisplayLink:(CADisplayLink *)displayLink
{
    [displayLink removeObserver:self forKeyPath:@"display.refreshRate" context:displayRefreshRateObservationContext];
}

- (void)observeValueForKeyPath:(NSString *)keyPath ofObject:(id)object change:(NSDictionary *)change context:(void *)context
{
    if (context != displayRefreshRateObservationContext)
        return;
    [self didChangeNominalFramesPerSecond];
}

@end

namespace WebKit {
using namespace IPC;
using namespace WebCore;

WTF_MAKE_TZONE_ALLOCATED_IMPL(RemoteLayerTreeDrawingAreaProxyIOS);

Ref<RemoteLayerTreeDrawingAreaProxyIOS> RemoteLayerTreeDrawingAreaProxyIOS::create(WebPageProxy& page, WebProcessProxy& webProcessProxy)
{
    return adoptRef(*new RemoteLayerTreeDrawingAreaProxyIOS(page, webProcessProxy));
}

RemoteLayerTreeDrawingAreaProxyIOS::RemoteLayerTreeDrawingAreaProxyIOS(WebPageProxy& pageProxy, WebProcessProxy& webProcessProxy)
    : RemoteLayerTreeDrawingAreaProxy(pageProxy, webProcessProxy)
{
}

RemoteLayerTreeDrawingAreaProxyIOS::~RemoteLayerTreeDrawingAreaProxyIOS()
{
    [m_displayLinkHandler invalidate];
}

Ref<RemoteScrollingCoordinatorProxy> RemoteLayerTreeDrawingAreaProxyIOS::createScrollingCoordinatorProxy() const
{
    return adoptRef(*new RemoteScrollingCoordinatorProxyIOS(*protect(page())));
}

WKDisplayLinkHandler *RemoteLayerTreeDrawingAreaProxyIOS::displayLinkHandler()
{
    if (!m_displayLinkHandler)
        lazyInitialize(m_displayLinkHandler, adoptNS([[WKDisplayLinkHandler alloc] initWithDrawingAreaProxy:*this]));
    return m_displayLinkHandler.get();
}

bool RemoteLayerTreeDrawingAreaProxyIOS::webProcessHasConnection(IPC::Connection& connection) const
{
    return webProcessProxy().hasConnection(connection);
}

double RemoteLayerTreeDrawingAreaProxyIOS::maximumRefreshRate(CADisplayLink *displayLink)
{
    return displayLink.maximumRefreshRate;
}

#if HAVE(CORE_ANIMATION_FRAME_RATE_RANGE)
FramesPerSecond RemoteLayerTreeDrawingAreaProxyIOS::setHighFrameRateRange(CADisplayLink *displayLink, bool preferPageRenderingUpdatesNear60FPSEnabled)
{
    auto frameRateRange = highFrameRateRange();
    [displayLink setPreferredFrameRateRange:frameRateRange];
    [displayLink setHighFrameRateReason:preferPageRenderingUpdatesNear60FPSEnabled ? webAnimationHighFrameRateReason : preferPageRenderingUpdatesNear60FPSDisabledHighFrameRateReason];
    return frameRateRange.maximum;
}
#endif

UIScreen *RemoteLayerTreeDrawingAreaProxyIOS::screenForDisplayLink() const
{
    RefPtr page = this->page();
    if (!page)
        return nil;

    RefPtr pageClient = page->pageClient();
    if (!pageClient)
        return nil;

    return pageClient->screen();
}

UIView *RemoteLayerTreeDrawingAreaProxyIOS::viewWithLayerIDForTesting(WebCore::PlatformLayerIdentifier layerID) const
{
    if (RefPtr node = m_remoteLayerTreeHost->nodeForID(layerID))
        return node->uiView();
    return nil;
}

void RemoteLayerTreeDrawingAreaProxyIOS::didCommitLayerTree(IPC::Connection&, const RemoteLayerTreeTransaction& transaction, const RemoteScrollingCoordinatorTransaction&, const std::optional<MainFrameData>& mainFrameData, const TransactionID&)
{
#if ENABLE(THREADED_ANIMATIONS)
    updateHighImpactMonotonicAnimations();
#endif

    if (!mainFrameData)
        return;

    RefPtr page = this->page();
    if (!page)
        return;

    Ref scrollingCoordinatorProxy = *page->scrollingCoordinatorProxy();
    page->setScrollPerformanceDataCollectionEnabled(scrollingCoordinatorProxy->scrollingPerformanceTestingEnabled());

    if (transaction.createdLayers().size() > 0) {
        if (auto* scrollPerfData = page->scrollingPerformanceData()) {
            auto visibleRect = WebCore::FloatRect(transaction.scrollPosition(), mainFrameData->baseLayoutViewportSize);
            scrollPerfData->didCommitLayerTree(visibleRect);
        }
    }
}

} // namespace WebKit

#endif // PLATFORM(IOS_FAMILY)
