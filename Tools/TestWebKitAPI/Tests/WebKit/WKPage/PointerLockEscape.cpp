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
#include <WebKit/WKPageFullScreenClient.h>
#include <WebKit/WKRetainPtr.h>
#include <windows.h>

namespace TestWebKitAPI {

static bool didFinishLoad;
static bool didRequestPointerLock;
static bool didLosePointerLock;
static bool javaScriptDone;
static bool javaScriptResult;

static void didFinishNavigation(WKPageRef, WKNavigationRef, WKTypeRef, const void*)
{
    didFinishLoad = true;
}

static void requestPointerLock(WKPageRef, WKCompletionListenerRef listener, const void*)
{
    didRequestPointerLock = true;
    WKCompletionListenerComplete(listener, nullptr);
}

static void didLosePointerLockCallback(WKPageRef, const void*)
{
    didLosePointerLock = true;
}

static void didEvaluateJavaScript(WKTypeRef result, WKErrorRef error, void*)
{
    EXPECT_NULL(error);
    javaScriptResult = result && WKGetTypeID(result) == WKBooleanGetTypeID() && WKBooleanGetValue(static_cast<WKBooleanRef>(result));
    javaScriptDone = true;
}

static bool evaluateBoolean(WKPageRef page, const char* script)
{
    javaScriptDone = false;
    WKPageEvaluateJavaScriptInMainFrame(page, Util::toWK(script).get(), nullptr, didEvaluateJavaScript);
    Util::run(&javaScriptDone);
    return javaScriptResult;
}

// Escape while the pointer is locked unlocks it and asks the UI process to show the cursor again
// (PointerLockController::requestPointerUnlockAndForceCursorVisible, then the SetCursorHiddenUntilMouseMoves message).
TEST(WebKit, PointerLockEscapeShowsCursor)
{
    WKRetainPtr<WKContextRef> context = adoptWK(WKContextCreateWithConfiguration(nullptr));
    PlatformWebView webView(context.get());
    WKPageRef page = webView.page();

    HWND viewWindow = WKViewGetWindow(webView.platformView());
    HWND hostWindow = ::GetAncestor(viewWindow, GA_ROOT);
    ::ShowWindow(hostWindow, SW_SHOW);
    ::SetForegroundWindow(hostWindow);
    ::SetFocus(viewWindow);

    WKPageNavigationClientV0 navigationClient;
    zeroBytes(navigationClient);
    navigationClient.base.version = 0;
    navigationClient.didFinishNavigation = didFinishNavigation;
    WKPageSetPageNavigationClient(page, &navigationClient.base);

    WKPageUIClientV8 uiClient;
    zeroBytes(uiClient);
    uiClient.base.version = 8;
    uiClient.requestPointerLock = requestPointerLock;
    uiClient.didLosePointerLock = didLosePointerLockCallback;
    WKPageSetPageUIClient(page, &uiClient.base);

    WKPageLoadHTMLString(page, Util::toWK("<body style='margin:0'><div id='target' style='width:800px;height:600px'></div>"
        "<script>document.getElementById('target').onmousedown = () => document.getElementById('target').requestPointerLock();</script></body>").get(), nullptr);
    Util::run(&didFinishLoad);

    ::SendMessageW(viewWindow, WM_RBUTTONDOWN, 0, MAKELPARAM(100, 100));
    ::SendMessageW(viewWindow, WM_RBUTTONUP, 0, MAKELPARAM(100, 100));
    Util::run(&didRequestPointerLock);

    while (!evaluateBoolean(page, "document.pointerLockElement === document.getElementById('target')"))
        Util::spinRunLoop(10);

    // These values match a press of Escape (scan code 0x01).
    ::SendMessageW(viewWindow, WM_KEYDOWN, VK_ESCAPE, 1 | (0x01 << 16));
    ::SendMessageW(viewWindow, WM_KEYUP, VK_ESCAPE, 1 | (0x01 << 16) | (1 << 30) | (1u << 31));
    Util::run(&didLosePointerLock);

    // The web process sends SetCursorHiddenUntilMouseMoves before it answers this script.
    EXPECT_TRUE(evaluateBoolean(page, "document.pointerLockElement === null"));
}

} // namespace TestWebKitAPI

#endif // WK_HAVE_C_SPI && PLATFORM(WIN)
