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

#if WK_HAVE_C_SPI && PLATFORM(WIN)

#include "Helpers/PlatformUtilities.h"
#include "Helpers/PlatformWebView.h"
#include "Helpers/Test.h"
#include <WebKit/WKRetainPtr.h>

namespace TestWebKitAPI {

static bool didFinishLoad;
static bool javaScriptDone;

static void didFinishNavigation(WKPageRef, WKNavigationRef, WKTypeRef, const void*)
{
    didFinishLoad = true;
}

static void didEvaluateJavaScript(WKTypeRef, WKErrorRef error, void*)
{
    EXPECT_NULL(error);
    javaScriptDone = true;
}

static void roundTripToWebProcess(WKPageRef page)
{
    javaScriptDone = false;
    WKPageEvaluateJavaScriptInMainFrame(page, Util::toWK("1").get(), nullptr, didEvaluateJavaScript);
    Util::run(&javaScriptDone);
}

// TestWebKitAPI's PlatformWebView never calls WKViewSetIsInWindow, so the page's in-window activity state stays unset
// until the view says otherwise: entering and leaving the window changes IsInWindow, which dispatchActivityStateChange
// reads back through WebPageProxy::isInWindow (viewDidEnterWindow / viewDidLeaveWindow).
TEST(WebKit, ViewEntersAndLeavesWindow)
{
    didFinishLoad = false;

    WKRetainPtr<WKContextRef> context = adoptWK(WKContextCreateWithConfiguration(nullptr));
    PlatformWebView webView(context.get());
    WKPageRef page = webView.page();

    WKPageNavigationClientV0 navigationClient;
    zeroBytes(navigationClient);
    navigationClient.base.version = 0;
    navigationClient.didFinishNavigation = didFinishNavigation;
    WKPageSetPageNavigationClient(page, &navigationClient.base);

    WKPageLoadHTMLString(page, Util::toWK("<body>in window</body>").get(), nullptr);
    Util::run(&didFinishLoad);

    WKViewSetIsInWindow(webView.platformView(), true);
    roundTripToWebProcess(page);
    WKViewSetIsInWindow(webView.platformView(), false);
    roundTripToWebProcess(page);
    WKViewSetIsInWindow(webView.platformView(), true);
    roundTripToWebProcess(page);
}

// WebPageProxy::setFixedLayoutSize returns early only when both the width and the height equal the stored size, so the
// height is compared only after an equal width: the stored size starts at 0x0, and a change of height alone is sent on.
TEST(WebKit, SetFixedLayoutSizeComparesHeightAfterWidth)
{
    didFinishLoad = false;
    WKRetainPtr<WKContextRef> context = adoptWK(WKContextCreateWithConfiguration(nullptr));
    PlatformWebView webView(context.get());
    WKPageRef page = webView.page();

    WKPageNavigationClientV0 navigationClient;
    zeroBytes(navigationClient);
    navigationClient.base.version = 0;
    navigationClient.didFinishNavigation = didFinishNavigation;
    WKPageSetPageNavigationClient(page, &navigationClient.base);

    WKPageLoadHTMLString(page, Util::toWK("<body>fixed layout</body>").get(), nullptr);
    Util::run(&didFinishLoad);

    WKPageSetUseFixedLayout(page, true);

    WKPageSetFixedLayoutSize(page, WKSizeMake(0, 120)); // same width as the initial 0x0, different height
    EXPECT_EQ(0.0, WKPageFixedLayoutSize(page).width);
    EXPECT_EQ(120.0, WKPageFixedLayoutSize(page).height);

    WKPageSetFixedLayoutSize(page, WKSizeMake(0, 120)); // equal in both: nothing to send
    EXPECT_EQ(120.0, WKPageFixedLayoutSize(page).height);

    WKPageSetFixedLayoutSize(page, WKSizeMake(320, 120)); // width differs: the height is not compared
    EXPECT_EQ(320.0, WKPageFixedLayoutSize(page).width);
    EXPECT_EQ(120.0, WKPageFixedLayoutSize(page).height);

    roundTripToWebProcess(page);
}

} // namespace TestWebKitAPI

#endif // WK_HAVE_C_SPI && PLATFORM(WIN)
