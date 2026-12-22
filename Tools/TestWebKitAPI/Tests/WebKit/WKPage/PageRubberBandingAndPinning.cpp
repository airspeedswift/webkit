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

static void waitForWebProcess(WKPageRef page)
{
    didRunScript = false;
    WKPageEvaluateJavaScriptInMainFrame(page, Util::toWK("0").get(), nullptr, didEvaluateScript);
    Util::run(&didRunScript);
}

// The rubber-band edge setters, the pinned-state and horizontal scroll queries, centering the selection
// and the dark appearance override, which no other test calls on this port.
TEST(WebKit, PageRubberBandingAndPinning)
{
    WKRetainPtr<WKContextRef> context = adoptWK(WKContextCreateWithConfiguration(nullptr));
    PlatformWebView webView(context.get());
    WKPageRef page = webView.page();

    WKPageNavigationClientV0 navigationClient;
    zeroBytes(navigationClient);
    navigationClient.base.version = 0;
    navigationClient.didFinishNavigation = didFinishNavigation;
    WKPageSetPageNavigationClient(page, &navigationClient.base);

    WKPageLoadHTMLString(page, Util::toWK("<body><p id='p'>text</p><script>getSelection().selectAllChildren(document.getElementById('p'));</script></body>").get(), nullptr);
    Util::run(&didFinishLoad);

    bool left = WKPageRubberBandsAtLeft(page);
    WKPageSetRubberBandsAtLeft(page, !left);
    EXPECT_EQ(!left, WKPageRubberBandsAtLeft(page));
    WKPageSetRubberBandsAtLeft(page, left);
    EXPECT_EQ(left, WKPageRubberBandsAtLeft(page));

    bool right = WKPageRubberBandsAtRight(page);
    WKPageSetRubberBandsAtRight(page, !right);
    EXPECT_EQ(!right, WKPageRubberBandsAtRight(page));
    WKPageSetRubberBandsAtRight(page, right);
    EXPECT_EQ(right, WKPageRubberBandsAtRight(page));

    bool top = WKPageRubberBandsAtTop(page);
    WKPageSetRubberBandsAtTop(page, !top);
    EXPECT_EQ(!top, WKPageRubberBandsAtTop(page));
    WKPageSetRubberBandsAtTop(page, top);
    EXPECT_EQ(top, WKPageRubberBandsAtTop(page));

    bool bottom = WKPageRubberBandsAtBottom(page);
    WKPageSetRubberBandsAtBottom(page, !bottom);
    EXPECT_EQ(!bottom, WKPageRubberBandsAtBottom(page));
    WKPageSetRubberBandsAtBottom(page, bottom);
    EXPECT_EQ(bottom, WKPageRubberBandsAtBottom(page));

    // A page that fits the view is pinned on every side.
    waitForWebProcess(page);
    EXPECT_TRUE(WKPageIsPinnedToLeftSide(page));
    EXPECT_TRUE(WKPageIsPinnedToRightSide(page));
    EXPECT_TRUE(WKPageIsPinnedToTopSide(page));
    EXPECT_TRUE(WKPageIsPinnedToBottomSide(page));

    bool handlesHorizontalScroll = WKPageWillHandleHorizontalScrollEvents(page);
    EXPECT_EQ(handlesHorizontalScroll, WKPageWillHandleHorizontalScrollEvents(page));

    WKPageCenterSelectionInVisibleArea(page);
    waitForWebProcess(page);

    WKPageSetUseDarkAppearanceForTesting(page, true);
    waitForWebProcess(page);
    WKPageSetUseDarkAppearanceForTesting(page, false);
    waitForWebProcess(page);
}

} // namespace TestWebKitAPI

#endif // WK_HAVE_C_SPI
