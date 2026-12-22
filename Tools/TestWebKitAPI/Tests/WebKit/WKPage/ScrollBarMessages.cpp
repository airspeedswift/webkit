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
#include <WebKit/WKNumber.h>
#include <WebKit/WKRetainPtr.h>
#include <windows.h>

namespace TestWebKitAPI {

static bool didFinishLoad;
static bool javaScriptDone;
static double javaScriptNumber;

static void didFinishNavigation(WKPageRef, WKNavigationRef, WKTypeRef, const void*)
{
    didFinishLoad = true;
}

static void didEvaluateJavaScript(WKTypeRef result, WKErrorRef error, void*)
{
    EXPECT_NULL(error);
    javaScriptNumber = result && WKGetTypeID(result) == WKDoubleGetTypeID() ? WKDoubleGetValue(static_cast<WKDoubleRef>(result)) : -1;
    javaScriptDone = true;
}

static double evaluateNumber(WKPageRef page, const char* script)
{
    javaScriptDone = false;
    WKPageEvaluateJavaScriptInMainFrame(page, Util::toWK(script).get(), nullptr, didEvaluateJavaScript);
    Util::run(&javaScriptDone);
    return javaScriptNumber;
}

// The view's WM_VSCROLL and WM_HSCROLL handlers scroll the page through WebPageProxy::scrollBy.
TEST(WebKit, ScrollBarMessages)
{
    WKRetainPtr<WKContextRef> context = adoptWK(WKContextCreateWithConfiguration(nullptr));
    PlatformWebView webView(context.get());
    WKPageRef page = webView.page();
    HWND viewWindow = WKViewGetWindow(webView.platformView());

    WKPageNavigationClientV0 navigationClient;
    zeroBytes(navigationClient);
    navigationClient.base.version = 0;
    navigationClient.didFinishNavigation = didFinishNavigation;
    WKPageSetPageNavigationClient(page, &navigationClient.base);

    WKPageLoadHTMLString(page, Util::toWK("<body style='margin:0'><div style='width:5000px;height:5000px'></div></body>").get(), nullptr);
    Util::run(&didFinishLoad);
    EXPECT_EQ(0, evaluateNumber(page, "scrollY"));

    ::SendMessageW(viewWindow, WM_VSCROLL, MAKEWPARAM(SB_LINEDOWN, 0), 0);
    ::SendMessageW(viewWindow, WM_HSCROLL, MAKEWPARAM(SB_LINERIGHT, 0), 0);
    // The scroll is a message to the web process; a script evaluated after it sees its result.
    EXPECT_GT(evaluateNumber(page, "scrollY"), 0);
    EXPECT_GT(evaluateNumber(page, "scrollX"), 0);

    ::SendMessageW(viewWindow, WM_VSCROLL, MAKEWPARAM(SB_PAGEUP, 0), 0);
    ::SendMessageW(viewWindow, WM_HSCROLL, MAKEWPARAM(SB_PAGELEFT, 0), 0);
    EXPECT_EQ(0, evaluateNumber(page, "scrollY"));
    EXPECT_EQ(0, evaluateNumber(page, "scrollX"));
}

} // namespace TestWebKitAPI

#endif // WK_HAVE_C_SPI && PLATFORM(WIN)
