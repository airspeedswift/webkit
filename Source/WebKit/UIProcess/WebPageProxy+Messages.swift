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

extension WTF.String {
    // A null string for nil, as the C++ decoder gives for an absent string.
    fileprivate init(_ string: Swift.String?) {
        self = string.map { WTF.String($0) } ?? WTF.String()
    }
}

// Handlers of WebPageProxy.messages.in's SwiftTypes messages, called by WebPageProxyMessageReceiver.swift.
extension WebKit.WebPageProxy {
    func setRenderTreeSize(connection: IPC.Connection, treeSize: UInt64) {
        storeRenderTreeSize(treeSize)
    }

    func didChangeScrollbarsForMainFrame(connection: IPC.Connection, hasHorizontalScrollbar: Bool, hasVerticalScrollbar: Bool) {
        storeMainFrameScrollbars(horizontal: hasHorizontalScrollbar, vertical: hasVerticalScrollbar)
    }

    func didChangePageCount(connection: IPC.Connection, pageCount: UInt32) {
        storePageCount(pageCount)
    }

    func setCanShortCircuitHorizontalWheelEvents(connection: IPC.Connection, canShortCircuitHorizontalWheelEvents: Bool) {
        storeCanShortCircuitHorizontalWheelEventsForMainFrameProcess(canShortCircuitHorizontalWheelEvents)
    }

    func pluginScaleFactorDidChange(connection: IPC.Connection, zoomFactor: Double) throws(InvalidMessage) {
        try messageCheck { WebKit.isValidScaleFactor(zoomFactor) }
        storePluginScaleFactor(zoomFactor)
    }

    func pluginZoomFactorDidChange(connection: IPC.Connection, zoomFactor: Double) throws(InvalidMessage) {
        try messageCheck { WebKit.isValidScaleFactor(zoomFactor) }
        storePluginZoomFactor(zoomFactor)
    }

    func mainFramePluginHandlesPageScaleGestureDidChange(
        connection: IPC.Connection,
        mainFramePluginHandlesPageScaleGesture: Bool,
        minScale: Double,
        maxScale: Double
    ) {
        storeMainFramePluginPageScaleGesture(handles: mainFramePluginHandlesPageScaleGesture, minScale: minScale, maxScale: maxScale)
    }

    func updateSpellingUIWithMisspelledWord(connection: IPC.Connection, misspelledWord: String?) {
        WebKit.TextChecker.updateSpellingUIWithMisspelledWord(spellDocumentTag(), WTF.String(misspelledWord))
    }

    func learnWord(connection: IPC.Connection, word: String?) throws(InvalidMessage) {
        try messageCheck { takePendingLearnOrIgnoreWordMessage() }
        WebKit.TextChecker.learnWord(spellDocumentTag(), WTF.String(word))
    }

    func ignoreWord(connection: IPC.Connection, word: String?) throws(InvalidMessage) {
        try messageCheck { takePendingLearnOrIgnoreWordMessage() }
        WebKit.TextChecker.ignoreWord(spellDocumentTag(), WTF.String(word))
    }

    func didChangeInspectorFrontendCount(connection: IPC.Connection, count: UInt32) {
        didChangeInspectorFrontendCount(count)
    }

    func useFixedLayoutDidChange(connection: IPC.Connection, useFixedLayout: Bool) {
        storeUseFixedLayout(useFixedLayout)
    }

    func setHasExecutedAppBoundBehaviorBeforeNavigation(connection: IPC.Connection) {
        markExecutedAppBoundBehaviorBeforeNavigation()
    }

    func spellingUIIsShowing(connection: IPC.Connection) -> Bool {
        WebKit.TextChecker.spellingUIIsShowing()
    }

    func didRestoreScrollPosition(connection: IPC.Connection) {
        pageClient()?.didRestoreScrollPosition()
    }

    func performSwitchHapticFeedback(connection: IPC.Connection) {
        pageClient()?.performSwitchHapticFeedback()
    }

    func requestScrollToRect(connection: IPC.Connection, targetRect: IPCTypes.FloatRect, origin: IPCTypes.FloatPoint) {
        let rect = WebCore.FloatRect(targetRect.location.x, targetRect.location.y, targetRect.size.width, targetRect.size.height)
        pageClient()?.requestScrollToRect(rect, WebCore.FloatPoint(origin.x, origin.y))
    }

    func configureLoggingChannel(
        connection: IPC.Connection,
        channelName: String?,
        state: WTFLogChannelState,
        level: IPCTypes.WTFLogLevel
    ) {
        #if !RELEASE_LOG_DISABLED
        // The decoder accepts only the values WTFLogLevel declares.
        guard let level = WTFLogLevel(rawValue: level.rawValue) else {
            return
        }
        let channel = WebKit.getLogChannel(WTF.String(channelName))
        channel?.state = state
        channel?.level = level
        #endif
    }
}
