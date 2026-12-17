/*
 * Copyright (C) 2026 Apple Inc. All rights reserved.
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

#include "config.h"

#if WK_HAVE_C_SPI

#include "Helpers/PlatformUtilities.h"
#include "Helpers/PlatformWebView.h"
#include <WebKit/WKPagePrivate.h>

namespace TestWebKitAPI {

static bool didFinishLoad;
static bool didRunScript;

static void didFinishNavigation(WKPageRef, WKNavigationRef, WKTypeRef, const void*)
{
    didFinishLoad = true;
}

static void didEvaluateScript(WKTypeRef, WKErrorRef, void*)
{
    didRunScript = true;
}

static void didProcessPendingEvents(void* context)
{
    *static_cast<bool*>(context) = true;
}

static void countPendingEventsCallback(void* context)
{
    ++*static_cast<unsigned*>(context);
}

// Waits for a reply from the web process, which arrives after every message it sent before it.
static void waitForWebProcess(WKPageRef page)
{
    didRunScript = false;
    WKPageEvaluateJavaScriptInMainFrame(page, Util::toWK("0").get(), nullptr, didEvaluateScript);
    Util::run(&didRunScript);
}

// Each setter stores its value and sends it to the web process; setting the same value again changes nothing.
// The getters read what the setters stored.
TEST(WebKit, PageSettersRoundTrip)
{
    WKRetainPtr<WKContextRef> context = adoptWK(WKContextCreateWithConfiguration(nullptr));
    PlatformWebView webView(context.get());
    WKPageRef page = webView.page();

    WKPageNavigationClientV0 navigationClient;
    zeroBytes(navigationClient);
    navigationClient.base.version = 0;
    navigationClient.didFinishNavigation = didFinishNavigation;
    WKPageSetPageNavigationClient(page, &navigationClient.base);

    WKPageLoadURL(page, adoptWK(WKURLCreateWithUTF8CString("about:blank")).get());
    Util::run(&didFinishLoad);

    bool scrollbarAnimationsSuppressed = WKPageAreScrollbarAnimationsSuppressed(page);
    WKPageSetSuppressScrollbarAnimations(page, !scrollbarAnimationsSuppressed);
    EXPECT_EQ(!scrollbarAnimationsSuppressed, WKPageAreScrollbarAnimationsSuppressed(page));
    WKPageSetSuppressScrollbarAnimations(page, !scrollbarAnimationsSuppressed);
    EXPECT_EQ(!scrollbarAnimationsSuppressed, WKPageAreScrollbarAnimationsSuppressed(page));
    WKPageSetSuppressScrollbarAnimations(page, scrollbarAnimationsSuppressed);
    EXPECT_EQ(scrollbarAnimationsSuppressed, WKPageAreScrollbarAnimationsSuppressed(page));

    bool verticalRubberBanding = WKPageVerticalRubberBandingIsEnabled(page);
    WKPageSetEnableVerticalRubberBanding(page, !verticalRubberBanding);
    EXPECT_EQ(!verticalRubberBanding, WKPageVerticalRubberBandingIsEnabled(page));
    WKPageSetEnableVerticalRubberBanding(page, !verticalRubberBanding);
    EXPECT_EQ(!verticalRubberBanding, WKPageVerticalRubberBandingIsEnabled(page));
    WKPageSetEnableVerticalRubberBanding(page, verticalRubberBanding);
    EXPECT_EQ(verticalRubberBanding, WKPageVerticalRubberBandingIsEnabled(page));

    bool horizontalRubberBanding = WKPageHorizontalRubberBandingIsEnabled(page);
    WKPageSetEnableHorizontalRubberBanding(page, !horizontalRubberBanding);
    EXPECT_EQ(!horizontalRubberBanding, WKPageHorizontalRubberBandingIsEnabled(page));
    WKPageSetEnableHorizontalRubberBanding(page, !horizontalRubberBanding);
    EXPECT_EQ(!horizontalRubberBanding, WKPageHorizontalRubberBandingIsEnabled(page));
    WKPageSetEnableHorizontalRubberBanding(page, horizontalRubberBanding);
    EXPECT_EQ(horizontalRubberBanding, WKPageHorizontalRubberBandingIsEnabled(page));

    bool backgroundExtendsBeyondPage = WKPageBackgroundExtendsBeyondPage(page);
    WKPageSetBackgroundExtendsBeyondPage(page, !backgroundExtendsBeyondPage);
    EXPECT_EQ(!backgroundExtendsBeyondPage, WKPageBackgroundExtendsBeyondPage(page));
    WKPageSetBackgroundExtendsBeyondPage(page, backgroundExtendsBeyondPage);
    EXPECT_EQ(backgroundExtendsBeyondPage, WKPageBackgroundExtendsBeyondPage(page));

    EXPECT_EQ(kWKPaginationModeUnpaginated, WKPageGetPaginationMode(page));
    WKPageSetPaginationMode(page, kWKPaginationModeTopToBottom);
    EXPECT_EQ(kWKPaginationModeTopToBottom, WKPageGetPaginationMode(page));
    WKPageSetPaginationMode(page, kWKPaginationModeTopToBottom);
    EXPECT_EQ(kWKPaginationModeTopToBottom, WKPageGetPaginationMode(page));

    bool behavesLikeColumns = WKPageGetPaginationBehavesLikeColumns(page);
    WKPageSetPaginationBehavesLikeColumns(page, !behavesLikeColumns);
    EXPECT_EQ(!behavesLikeColumns, WKPageGetPaginationBehavesLikeColumns(page));
    WKPageSetPaginationBehavesLikeColumns(page, behavesLikeColumns);
    EXPECT_EQ(behavesLikeColumns, WKPageGetPaginationBehavesLikeColumns(page));

    WKPageSetPageLength(page, 300);
    EXPECT_EQ(300, WKPageGetPageLength(page));
    WKPageSetPageLength(page, 300);
    EXPECT_EQ(300, WKPageGetPageLength(page));

    WKPageSetGapBetweenPages(page, 20);
    EXPECT_EQ(20, WKPageGetGapBetweenPages(page));
    WKPageSetGapBetweenPages(page, 20);
    EXPECT_EQ(20, WKPageGetGapBetweenPages(page));

    waitForWebProcess(page);

    WKPageSetGapBetweenPages(page, 0);
    WKPageSetPageLength(page, 0);
    WKPageSetPaginationMode(page, kWKPaginationModeUnpaginated);
    EXPECT_EQ(kWKPaginationModeUnpaginated, WKPageGetPaginationMode(page));
    EXPECT_EQ(0, WKPageGetPageLength(page));
    EXPECT_EQ(0, WKPageGetGapBetweenPages(page));

    EXPECT_EQ(kWKScrollPinningBehaviorDoNotPin, WKPageGetScrollPinningBehavior(page));
    WKPageSetScrollPinningBehavior(page, kWKScrollPinningBehaviorPinToTop);
    EXPECT_EQ(kWKScrollPinningBehaviorPinToTop, WKPageGetScrollPinningBehavior(page));
    WKPageSetScrollPinningBehavior(page, kWKScrollPinningBehaviorPinToBottom);
    EXPECT_EQ(kWKScrollPinningBehaviorPinToBottom, WKPageGetScrollPinningBehavior(page));
    WKPageSetScrollPinningBehavior(page, kWKScrollPinningBehaviorDoNotPin);
    EXPECT_EQ(kWKScrollPinningBehaviorDoNotPin, WKPageGetScrollPinningBehavior(page));

    WKPageSetMaintainsInactiveSelection(page, true);
    WKPageSetMaintainsInactiveSelection(page, false);

    // These send to every web content process of the page; with nothing to hide or clear, they change nothing.
    WKPageHideFindUI(page);
    WKPageClearLoadedSubresourceDomains(page);
    WKPageHideFindUI(page);

    // Setting the value the page already has reaches the setter's early return; each change is sent to every web content process.
    WKPageSetMayStartMediaWhenInWindow(page, true);
    WKPageSetMayStartMediaWhenInWindow(page, false);
    WKPageSetMayStartMediaWhenInWindow(page, false);
    WKPageSetMayStartMediaWhenInWindow(page, true);

    WKPageSetMediaVolume(page, 0.5);
    WKPageSetMediaVolume(page, 0.5);
    WKPageSetMediaVolume(page, 1);

    // Setting the same zoom factor again reaches the setter's early return; each change is sent to every web content process.
    double textZoomFactor = WKPageGetTextZoomFactor(page);
    WKPageSetTextZoomFactor(page, 2);
    EXPECT_EQ(2, WKPageGetTextZoomFactor(page));
    WKPageSetTextZoomFactor(page, 2);
    WKPageSetTextZoomFactor(page, textZoomFactor);
    EXPECT_EQ(textZoomFactor, WKPageGetTextZoomFactor(page));

    double pageZoomFactor = WKPageGetPageZoomFactor(page);
    WKPageSetPageZoomFactor(page, 1.5);
    EXPECT_EQ(1.5, WKPageGetPageZoomFactor(page));
    WKPageSetPageZoomFactor(page, 1.5);
    WKPageSetPageZoomFactor(page, pageZoomFactor);
    EXPECT_EQ(pageZoomFactor, WKPageGetPageZoomFactor(page));

    WKPageSetPageAndTextZoomFactors(page, 1.25, 1.5);
    EXPECT_EQ(1.25, WKPageGetPageZoomFactor(page));
    EXPECT_EQ(1.5, WKPageGetTextZoomFactor(page));
    WKPageSetPageAndTextZoomFactors(page, pageZoomFactor, textZoomFactor);
    EXPECT_EQ(pageZoomFactor, WKPageGetPageZoomFactor(page));
    EXPECT_EQ(textZoomFactor, WKPageGetTextZoomFactor(page));

    // about:blank is a text document in the main frame, so both text zoom and a text encoding apply to it.
    EXPECT_TRUE(WKPageSupportsTextZoom(page));
    EXPECT_TRUE(WKPageSupportsTextEncoding(page));

    // Setting the same name again reaches the setter's early return; each change is sent to the web content process.
    WKPageSetCustomTextEncodingName(page, Util::toWK("ISO-8859-1").get());
    EXPECT_WK_STREQ("ISO-8859-1", adoptWK(WKPageCopyCustomTextEncodingName(page)));
    WKPageSetCustomTextEncodingName(page, Util::toWK("ISO-8859-1").get());
    WKPageSetCustomTextEncodingName(page, Util::toWK("").get());
    EXPECT_WK_STREQ("", adoptWK(WKPageCopyCustomTextEncodingName(page)));

    // With no custom user agent, a new application name changes the standard user agent; the same name again changes nothing.
    auto applicationName = adoptWK(WKPageCopyApplicationNameForUserAgent(page));
    WKPageSetApplicationNameForUserAgent(page, Util::toWK("PageSettersRoundTrip/1.0").get());
    EXPECT_WK_STREQ("PageSettersRoundTrip/1.0", adoptWK(WKPageCopyApplicationNameForUserAgent(page)));
    WKPageSetApplicationNameForUserAgent(page, Util::toWK("PageSettersRoundTrip/1.0").get());
    WKPageSetApplicationNameForUserAgent(page, applicationName.get());
    EXPECT_WK_STREQ(applicationName, adoptWK(WKPageCopyApplicationNameForUserAgent(page)));

    WKSize fixedLayoutSize = WKPageFixedLayoutSize(page);
    WKPageSetFixedLayoutSize(page, WKSizeMake(320, 240));
    EXPECT_EQ(320, WKPageFixedLayoutSize(page).width);
    EXPECT_EQ(240, WKPageFixedLayoutSize(page).height);
    WKPageSetFixedLayoutSize(page, fixedLayoutSize);
    EXPECT_EQ(fixedLayoutSize.width, WKPageFixedLayoutSize(page).width);
    EXPECT_EQ(fixedLayoutSize.height, WKPageFixedLayoutSize(page).height);

    // With no event pending, each callback runs once the queue is found empty.
    bool didProcessMouseEvents = false;
    WKPageDoAfterProcessingAllPendingMouseEvents(page, &didProcessMouseEvents, didProcessPendingEvents);
    Util::run(&didProcessMouseEvents);
#if !PLATFORM(COCOA)
    bool didProcessKeyEvents = false;
    WKPageDoAfterProcessingAllPendingKeyEvents(page, &didProcessKeyEvents, didProcessPendingEvents);
    Util::run(&didProcessKeyEvents);
#endif

    // With an event still waiting for the web process, each callback is queued and runs once, after the event.
    unsigned mouseCallbackCount = 0;
    webView.simulateMouseMove(10, 20);
    WKPageDoAfterProcessingAllPendingMouseEvents(page, &mouseCallbackCount, countPendingEventsCallback);
    EXPECT_EQ(0u, mouseCallbackCount);
    Util::waitFor([&] {
        return mouseCallbackCount > 0;
    });
    waitForWebProcess(page);
    EXPECT_EQ(1u, mouseCallbackCount);
#if !PLATFORM(COCOA)
    unsigned keyCallbackCount = 0;
    webView.simulateSpacebarKeyPress();
    WKPageDoAfterProcessingAllPendingKeyEvents(page, &keyCallbackCount, countPendingEventsCallback);
    EXPECT_EQ(0u, keyCallbackCount);
    Util::waitFor([&] {
        return keyCallbackCount > 0;
    });
    waitForWebProcess(page);
    EXPECT_EQ(1u, keyCallbackCount);
#endif

    // The page still answers after all the messages above.
    waitForWebProcess(page);
}

} // namespace TestWebKitAPI

#endif
