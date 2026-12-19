// Copyright (C) 2010-2026 Apple Inc. All rights reserved.
//
// Redistribution and use in source and binary forms, with or without
// modification, are permitted provided that the following conditions
// are met:
// 1. Redistributions of source code must retain the above copyright
//    notice, this list of conditions and the following disclaimer.
// 2. Redistributions in binary form must reproduce the above copyright
//    notice, this list of conditions and the following disclaimer in the
//    documentation and/or other materials provided with the distribution.
//
// THIS SOFTWARE IS PROVIDED BY APPLE INC. AND ITS CONTRIBUTORS ``AS IS''
// AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO,
// THE IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR
// PURPOSE ARE DISCLAIMED. IN NO EVENT SHALL APPLE INC. OR ITS CONTRIBUTORS
// BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR
// CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF
// SUBSTITUTE GOODS OR SERVICES; LOSS OF USE, DATA, OR PROFITS; OR BUSINESS
// INTERRUPTION) HOWEVER CAUSED AND ON ANY THEORY OF LIABILITY, WHETHER IN
// CONTRACT, STRICT LIABILITY, OR TORT (INCLUDING NEGLIGENCE OR OTHERWISE)
// ARISING IN ANY WAY OUT OF THE USE OF THIS SOFTWARE, EVEN IF ADVISED OF
// THE POSSIBILITY OF SUCH DAMAGE.

import WebKit_Internal

// Members of WebPageProxy that forward to the page client.
extension WebKit.WebPageProxy {
    // MARK: View

    @cxx
    @implementation
    func pageScaleFactorDidChange() {
        pageClient()?.pageScaleFactorDidChange()
    }

    @cxx
    @implementation
    func processDidUpdateThrottleState() {
        pageClient()?.processDidUpdateThrottleState()
    }

    @cxx
    @implementation
    func willBeginViewGesture() {
        pageClient()?.willBeginViewGesture()
    }

    @cxx
    @implementation
    func didEndViewGesture() {
        pageClient()?.didEndViewGesture()
    }

    @cxx
    @implementation
    func didChangeBackgroundColor() {
        pageClient()?.didChangeBackgroundColor()
    }

    #if !WTF_PLATFORM_COCOA
    @cxx
    @implementation
    func exitAcceleratedCompositingMode() {
        pageClient()?.exitAcceleratedCompositingMode()
    }
    #endif

    @cxx
    @implementation
    func willRecordNavigationSnapshot(_ item: WebKit.WebBackForwardListItem) {
        pageClient()?.willRecordNavigationSnapshot(item)
    }

    // MARK: Media

    @cxx
    @implementation
    func videoControlsManagerDidChange() {
        pageClient()?.videoControlsManagerDidChange()
    }

    @cxx
    @implementation
    func videosInElementFullscreenChanged() {
        pageClient()?.videosInElementFullscreenChanged()
    }

    @cxx
    @implementation
    func hasActiveNowPlayingSessionChanged(_ hasActiveNowPlayingSession: Bool) {
        pageClient()?.hasActiveNowPlayingSessionChanged(hasActiveNowPlayingSession)
    }

    // MARK: Context menu

    #if ENABLE_CONTEXT_MENUS
    // Don't send `Messages.WebPage.DidShowContextMenu`: it was sent eagerly when the context menu was requested,
    // whatever became of that request.
    @cxx
    @implementation
    func didShowContextMenu() {
        pageClient()?.didShowContextMenu()
    }
    #endif
}

// Members of WebPageProxy that read a value from the page client, with the value C++ used when there is no client.
extension WebKit.WebPageProxy {
    @cxx
    @implementation
    func viewScrollPosition() -> WebCore.FloatPoint {
        pageClient()?.viewScrollPosition() ?? .init()
    }

    @cxx
    @implementation
    func viewSize() -> WebCore.IntSize {
        pageClient()?.viewSize() ?? .init()
    }

    @cxx
    @implementation
    func useDarkAppearance() -> Bool {
        pageClient()?.effectiveAppearanceIsDark() ?? false
    }

    @cxx
    @implementation
    func useElevatedUserInterfaceLevel() -> Bool {
        pageClient()?.effectiveUserInterfaceLevelIsElevated() ?? false
    }

    @cxx
    @implementation
    func canStartNavigationSwipeAtLastInteractionLocation() -> Bool {
        pageClient()?.canStartNavigationSwipeAtLastInteractionLocation() ?? true
    }
}

// Members of WebPageProxy that forward a request to the page client.
extension WebKit.WebPageProxy {
    @cxx
    @implementation
    func requestScroll(
        _ scrollPosition: WebCore.FloatPoint,
        _ scrollOrigin: WebCore.IntPoint,
        _ animated: WebCore.ScrollIsAnimated,
        _ interruptAnimation: WebCore.InterruptScrollAnimation
    ) {
        pageClient()?.requestScroll(scrollPosition, scrollOrigin, animated, interruptAnimation)
    }

    @cxx
    @implementation
    func syncRootViewToScreen(_ viewRect: WebCore.IntRect) -> WebCore.IntRect {
        pageClient()?.rootViewToScreen(viewRect) ?? .init()
    }

    @cxx
    @implementation
    func clearAllEditCommands() {
        pageClient()?.clearAllEditCommands()
    }
}

// Members of WebPageProxy that set state on the page client.
extension WebKit.WebPageProxy {
    @cxx
    @implementation
    func setCursorHiddenUntilMouseMoves(_ hiddenUntilMouseMoves: Bool) {
        pageClient()?.setCursorHiddenUntilMouseMoves(hiddenUntilMouseMoves)
    }
}
