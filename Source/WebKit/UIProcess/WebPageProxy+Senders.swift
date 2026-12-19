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

// Members of WebPageProxy whose whole work is one message to the web page in the main frame's process.
extension WebKit.WebPageProxy {
    // MARK: Scrolling

    @cxx
    @implementation
    func scrollBy(_ direction: WebCore.ScrollDirection, _ granularity: WebCore.ScrollGranularity) {
        guard hasRunningProcess() else {
            return
        }
        Messages.WebPage.sendScrollBy(legacyMainFrameProcess(), webPageIDInMainFrameProcess().toUInt64(), direction, granularity)
    }

    @cxx
    @implementation
    func scrollToRect(_ targetRect: WebCore.FloatRect, _ origin: WebCore.FloatPoint) {
        Messages.WebPage.sendScrollToRect(legacyMainFrameProcess(), webPageIDInMainFrameProcess().toUInt64(), targetRect, origin)
    }

    @cxx
    @implementation
    func setContentOffset(_ x: WebKit.OptionalInt, _ y: WebKit.OptionalInt, _ animated: WebCore.ScrollIsAnimated) {
        Messages.WebPage.sendSetContentOffset(legacyMainFrameProcess(), webPageIDInMainFrameProcess().toUInt64(), x, y, animated)
    }

    @cxx
    @implementation
    func scrollToEdge(_ edges: WebKit.BoolRectEdges, _ animated: WebCore.ScrollIsAnimated) {
        Messages.WebPage.sendScrollToEdge(legacyMainFrameProcess(), webPageIDInMainFrameProcess().toUInt64(), edges, animated)
    }

    // MARK: Navigation

    @cxx
    @implementation
    func backForwardRemovedItem(_ frameItemID: WebCore.BackForwardFrameItemIdentifier) {
        Messages.WebPage.sendDidRemoveBackForwardItem(legacyMainFrameProcess(), webPageIDInMainFrameProcess().toUInt64(), frameItemID)
    }

    @cxx
    @implementation
    func didCommitCrossSiteLoadWithDataTransferFromPrevalentResource() {
        guard hasRunningProcess() else {
            return
        }
        Messages.WebPage.sendWasLoadedWithDataTransferFromPrevalentResource(
            legacyMainFrameProcess(),
            webPageIDInMainFrameProcess().toUInt64()
        )
    }

    @cxx
    @implementation
    func useRedirectionForCurrentNavigation(_ response: WebCore.ResourceResponse) {
        assert(response.isRedirection())
        Messages.WebPage.sendUseRedirectionForCurrentNavigation(
            legacyMainFrameProcess(),
            webPageIDInMainFrameProcess().toUInt64(),
            response
        )
    }

    // MARK: Window

    #if ENABLE_REMOTE_INSPECTOR
    @cxx
    @implementation
    func setIndicating(_ indicating: Bool) {
        guard hasRunningProcess() else {
            return
        }
        Messages.WebPage.sendSetIndicating(legacyMainFrameProcess(), webPageIDInMainFrameProcess().toUInt64(), indicating)
    }
    #endif

    @cxx
    @implementation
    func setNeedsDOMWindowResizeEvent() {
        Messages.WebPage.sendSetNeedsDOMWindowResizeEvent(legacyMainFrameProcess(), webPageIDInMainFrameProcess().toUInt64())
    }

    // MARK: Testing

    @cxx
    @implementation
    func generateTestReport(_ message: WTF.String, _ group: WTF.String) {
        Messages.WebPage.sendGenerateTestReport(legacyMainFrameProcess(), webPageIDInMainFrameProcess().toUInt64(), message, group)
    }
}

// The focused frame and the focused-or-main frame that the senders below pass sendTargetProcess() and sendTargetPageID().
extension WebKit.WebPageProxy {
    fileprivate func focusedFrameID() -> WebKit.OptionalFrameIdentifier {
        guard let frame = focusedFrame() else {
            return WebKit.OptionalFrameIdentifier()
        }
        return WebKit.OptionalFrameIdentifier(frame.frameID())
    }

    fileprivate func focusedOrMainFrameID() -> WebKit.OptionalFrameIdentifier {
        guard let frame = focusedOrMainFrame() else {
            return WebKit.OptionalFrameIdentifier()
        }
        return WebKit.OptionalFrameIdentifier(frame.frameID())
    }
}

// Members of WebPageProxy whose whole work is one message to the web page in the focused frame's process, or the
// main frame's when no frame has focus: the process and page that sendToFocusedOrMainFrameProcess() picks.
extension WebKit.WebPageProxy {
    // MARK: Editing

    @cxx
    @implementation
    func changeFontAttributes(_ changes: WebCore.FontAttributeChanges) {
        guard hasRunningProcess() else {
            return
        }
        let frameID = focusedOrMainFrameID()
        Messages.WebPage.sendChangeFontAttributes(sendTargetProcess(frameID), sendTargetPageID(frameID).toUInt64(), changes)
    }

    @cxx
    @implementation
    func restoreSelectionInFocusedEditableElement() {
        guard hasRunningProcess() else {
            return
        }
        let frameID = focusedOrMainFrameID()
        Messages.WebPage.sendRestoreSelectionInFocusedEditableElement(sendTargetProcess(frameID), sendTargetPageID(frameID).toUInt64())
    }

    @cxx
    @implementation
    func increaseListLevel() {
        guard hasRunningProcess() else {
            return
        }
        let frameID = focusedOrMainFrameID()
        Messages.WebPage.sendIncreaseListLevel(sendTargetProcess(frameID), sendTargetPageID(frameID).toUInt64())
    }

    @cxx
    @implementation
    func decreaseListLevel() {
        guard hasRunningProcess() else {
            return
        }
        let frameID = focusedOrMainFrameID()
        Messages.WebPage.sendDecreaseListLevel(sendTargetProcess(frameID), sendTargetPageID(frameID).toUInt64())
    }

    @cxx
    @implementation
    func changeListType() {
        guard hasRunningProcess() else {
            return
        }
        let frameID = focusedOrMainFrameID()
        Messages.WebPage.sendChangeListType(sendTargetProcess(frameID), sendTargetPageID(frameID).toUInt64())
    }

    @cxx
    @implementation
    func applyBlockPresentationIntent(_ intent: WebCore.BlockPresentationIntent) {
        guard hasRunningProcess() else {
            return
        }
        let frameID = focusedOrMainFrameID()
        Messages.WebPage.sendApplyBlockPresentationIntent(sendTargetProcess(frameID), sendTargetPageID(frameID).toUInt64(), intent)
    }

    @cxx
    @implementation
    func setBaseWritingDirection(_ direction: WebCore.WritingDirection) {
        guard hasRunningProcess() else {
            return
        }
        let frameID = focusedOrMainFrameID()
        Messages.WebPage.sendSetBaseWritingDirection(sendTargetProcess(frameID), sendTargetPageID(frameID).toUInt64(), direction)
    }

    @cxx
    @implementation
    func selectAll() {
        guard hasRunningProcess() else {
            return
        }
        let frameID = focusedOrMainFrameID()
        Messages.WebPage.sendSelectAll(sendTargetProcess(frameID), sendTargetPageID(frameID).toUInt64())
    }

    @cxx
    @implementation
    func centerSelectionInVisibleArea() {
        guard hasRunningProcess() else {
            return
        }
        let frameID = focusedOrMainFrameID()
        Messages.WebPage.sendCenterSelectionInVisibleArea(sendTargetProcess(frameID), sendTargetPageID(frameID).toUInt64())
    }

    @cxx
    @implementation
    func closeCurrentTypingCommand() {
        guard hasRunningProcess() else {
            return
        }
        let frameID = focusedOrMainFrameID()
        Messages.WebPage.sendCloseCurrentTypingCommand(sendTargetProcess(frameID), sendTargetPageID(frameID).toUInt64())
    }

    // MARK: Spelling

    @cxx
    @implementation
    func advanceToNextMisspelling(_ startBeforeSelection: Bool) {
        let frameID = focusedOrMainFrameID()
        Messages.WebPage.sendAdvanceToNextMisspelling(
            sendTargetProcess(frameID),
            sendTargetPageID(frameID).toUInt64(),
            startBeforeSelection
        )
    }

    @cxx
    @implementation
    func changeSpellingToWord(_ word: WTF.String) {
        guard !word.isEmpty() else {
            return
        }
        let frameID = focusedOrMainFrameID()
        Messages.WebPage.sendChangeSpellingToWord(sendTargetProcess(frameID), sendTargetPageID(frameID).toUInt64(), word)
    }

    // MARK: Context menu

    @cxx
    @implementation
    func copyLinkWithHighlight() {
        let frameID = focusedOrMainFrameID()
        Messages.WebPage.sendCopyLinkWithHighlight(sendTargetProcess(frameID), sendTargetPageID(frameID).toUInt64())
    }

    #if ENABLE_CONTEXT_MENUS
    @cxx
    @implementation
    func handleContextMenuKeyEvent() {
        let frameID = focusedOrMainFrameID()
        Messages.WebPage.sendContextMenuForKeyEvent(sendTargetProcess(frameID), sendTargetPageID(frameID).toUInt64())
    }
    #endif
}

// Members of WebPageProxy whose whole work is one message to the web page in a given frame's process: the process
// and page that sendToProcessContainingFrame() picks, the main frame's when there is no frame.
extension WebKit.WebPageProxy {
    @cxx
    @implementation
    func clearSelection(_ frameID: WebKit.OptionalFrameIdentifier) {
        guard hasRunningProcess() else {
            return
        }
        Messages.WebPage.sendClearSelection(sendTargetProcess(frameID), sendTargetPageID(frameID).toUInt64())
    }

    // FIXME: (rdar://178266745) It is unclear if this function is needed.
    // EWS testing shows that removing it doesn't break any tests but more
    // thorough manual testing should be done before removing.
    @cxx
    @implementation
    func scheduleFullEditorStateUpdate() {
        guard hasRunningProcess() else {
            return
        }
        let frameID = focusedFrameID()
        Messages.WebPage.sendScheduleFullEditorStateUpdate(sendTargetProcess(frameID), sendTargetPageID(frameID).toUInt64())
    }

    @cxx
    @implementation
    func didSelectOption(_ selectedOption: WTF.String, _ targetFrameID: WebKit.OptionalFrameIdentifier) {
        guard hasRunningProcess() else {
            return
        }
        Messages.WebPage.sendDidSelectDataListOption(
            sendTargetProcess(targetFrameID),
            sendTargetPageID(targetFrameID).toUInt64(),
            selectedOption
        )
    }

    #if ENABLE_DRAG_SUPPORT
    @cxx
    @implementation
    func dragCancelled(_ frameID: WebKit.OptionalFrameIdentifier) {
        guard hasRunningProcess() else {
            return
        }
        Messages.WebPage.sendDragCancelled(sendTargetProcess(frameID), sendTargetPageID(frameID).toUInt64(), frameID)
    }
    #endif

    @cxx
    @implementation
    func addConsoleMessage(
        _ frameID: WebCore.FrameIdentifier,
        _ messageSource: JSC.MessageSource,
        _ messageLevel: JSC.MessageLevel,
        _ message: WTF.String,
        _ requestID: WebKit.OptionalResourceLoaderIdentifier
    ) {
        let targetFrameID = WebKit.OptionalFrameIdentifier(frameID)
        Messages.WebPage.sendAddConsoleMessage(
            sendTargetProcess(targetFrameID),
            sendTargetPageID(targetFrameID).toUInt64(),
            frameID,
            messageSource,
            messageLevel,
            message,
            requestID
        )
    }
}

// Members of WebPageProxy whose whole work is one message to the web page in a process the caller names.
extension WebKit.WebPageProxy {
    #if ENABLE_VIDEO
    @cxx
    @implementation
    func setCaptionDisplaySettingsPreviewProfileID(_ process: WebKit.WebProcessProxy, _ profileID: WTF.String) {
        Messages.WebPage.sendSetCaptionDisplaySettingsPreviewProfileID(process, webPageIDInProcess(process).toUInt64(), profileID)
    }

    @cxx
    @implementation
    func showCaptionDisplaySettingsPreview(_ process: WebKit.WebProcessProxy, _ identifier: WebCore.HTMLMediaElementIdentifier) {
        Messages.WebPage.sendShowCaptionDisplaySettingsPreview(process, webPageIDInProcess(process).toUInt64(), identifier)
    }

    @cxx
    @implementation
    func hideCaptionDisplaySettingsPreview(_ process: WebKit.WebProcessProxy, _ identifier: WebCore.HTMLMediaElementIdentifier) {
        Messages.WebPage.sendHideCaptionDisplaySettingsPreview(process, webPageIDInProcess(process).toUInt64(), identifier)
    }
    #endif
}
