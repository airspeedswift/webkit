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
static bool didClose;

static void didFinishNavigation(WKPageRef, WKNavigationRef, WKTypeRef, const void*)
{
    didFinishLoad = true;
}

static void closeCallback(WKPageRef, const void*)
{
    didClose = true;
}

// A page with one history entry may close itself: window.close() makes the web process send ClosePage from the main
// frame's own connection (WebChromeClient::closeWindow -> WebPage::sendClose), and the UI process asks its client to close.
TEST(WebKit, WindowCloseAsksClientToClose)
{
    WKRetainPtr<WKContextRef> context = adoptWK(WKContextCreateWithConfiguration(nullptr));
    PlatformWebView webView(context.get());
    WKPageRef page = webView.page();

    WKPageNavigationClientV0 navigationClient;
    zeroBytes(navigationClient);
    navigationClient.base.version = 0;
    navigationClient.didFinishNavigation = didFinishNavigation;
    WKPageSetPageNavigationClient(page, &navigationClient.base);

    WKPageUIClientV8 uiClient;
    zeroBytes(uiClient);
    uiClient.base.version = 8;
    uiClient.close = closeCallback;
    WKPageSetPageUIClient(page, &uiClient.base);

    WKPageLoadHTMLString(page, Util::toWK("<body>close me</body>").get(), nullptr);
    Util::run(&didFinishLoad);

    WKPageEvaluateJavaScriptInMainFrame(page, Util::toWK("window.close()").get(), nullptr, nullptr);
    Util::run(&didClose);
}

} // namespace TestWebKitAPI

#endif // WK_HAVE_C_SPI && PLATFORM(WIN)
