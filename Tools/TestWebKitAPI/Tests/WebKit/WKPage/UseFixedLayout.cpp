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

// Waits for a reply from the web process, which arrives after every message it sent before it.
static void waitForWebProcess(WKPageRef page)
{
    didRunScript = false;
    WKPageEvaluateJavaScriptInMainFrame(page, Util::toWK("0").get(), nullptr, didEvaluateScript);
    Util::run(&didRunScript);
}

// The web process answers a change of fixed layout with UseFixedLayoutDidChange, whose value the page then keeps.
TEST(WebKit, UseFixedLayoutDidChange)
{
    WKRetainPtr<WKContextRef> context = adoptWK(WKContextCreateWithConfiguration(nullptr));
    PlatformWebView webView(context.get());

    WKPageNavigationClientV0 navigationClient;
    zeroBytes(navigationClient);
    navigationClient.base.version = 0;
    navigationClient.didFinishNavigation = didFinishNavigation;
    WKPageSetPageNavigationClient(webView.page(), &navigationClient.base);

    WKPageLoadURL(webView.page(), adoptWK(WKURLCreateWithUTF8CString("about:blank")).get());
    Util::run(&didFinishLoad);
    EXPECT_FALSE(WKPageUseFixedLayout(webView.page()));

    WKPageSetUseFixedLayout(webView.page(), true);
    waitForWebProcess(webView.page());
    EXPECT_TRUE(WKPageUseFixedLayout(webView.page()));

    WKPageSetUseFixedLayout(webView.page(), false);
    waitForWebProcess(webView.page());
    EXPECT_FALSE(WKPageUseFixedLayout(webView.page()));
}

} // namespace TestWebKitAPI

#endif
