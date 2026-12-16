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
static bool didAskToClose;

static void didFinishNavigation(WKPageRef, WKNavigationRef, WKTypeRef, const void*)
{
    didFinishLoad = true;
}

static void didEvaluateScript(WKTypeRef, WKErrorRef, void*)
{
    didRunScript = true;
}

static void closePage(WKPageRef, const void*)
{
    didAskToClose = true;
}

// Waits for a reply from the web process, which arrives after every message it sent before it.
static void waitForWebProcess(WKPageRef page)
{
    didRunScript = false;
    WKPageEvaluateJavaScriptInMainFrame(page, Util::toWK("0").get(), nullptr, didEvaluateScript);
    Util::run(&didRunScript);
}

// A web process busy for longer than the try-close timeout does not answer in time, so the page asks its client to
// close without the answer.
TEST(WebKit, PageTryCloseTimeout)
{
    WKRetainPtr<WKContextRef> context = adoptWK(WKContextCreateWithConfiguration(nullptr));
    PlatformWebView webView(context.get());
    WKPageRef page = webView.page();

    WKPageNavigationClientV0 navigationClient;
    zeroBytes(navigationClient);
    navigationClient.base.version = 0;
    navigationClient.didFinishNavigation = didFinishNavigation;
    WKPageSetPageNavigationClient(page, &navigationClient.base);

    WKPageUIClientV0 uiClient;
    zeroBytes(uiClient);
    uiClient.base.version = 0;
    uiClient.close = closePage;
    WKPageSetPageUIClient(page, &uiClient.base);

    // The beforeunload listener disables sudden termination, so tryClose waits for the web process.
    WKPageLoadHTMLString(page, Util::toWK("<script>addEventListener('beforeunload', () => { });</script>").get(), nullptr);
    Util::run(&didFinishLoad);
    waitForWebProcess(page);

    WKPageTryRestoreScrollPosition(page);
    waitForWebProcess(page);

    // The script keeps the web process from reading the try-close message for a second.
    didRunScript = false;
    WKPageEvaluateJavaScriptInMainFrame(page, Util::toWK("const start = Date.now(); while (Date.now() - start < 1000) { }").get(), nullptr, didEvaluateScript);
    EXPECT_FALSE(WKPageTryClose(page));
    Util::run(&didAskToClose);
    EXPECT_FALSE(didRunScript);
    Util::run(&didRunScript);
}

} // namespace TestWebKitAPI

#endif // WK_HAVE_C_SPI
