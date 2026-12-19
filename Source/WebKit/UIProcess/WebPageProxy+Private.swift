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

private let resetRecentCrashCountDelay = WTF.Seconds(30)

extension API.Navigation {
    fileprivate borrowing func originatingFrameIDCopy() -> WebCore.FrameIdentifier? {
        // FIXME: (rdar://145054011) Remove `unsafe` when possible.
        #if compiler(>=6.2) && hasFeature(ImportUnsafeCxxMethodsAsAlwaysUnsafe)
        unsafe originatingFrameInfo().pointee.value?.frameID // Safety: copied out while the navigation is borrowed.
        #else
        unsafe __originatingFrameInfoUnsafe().pointee.value?.frameID // Safety: copied out while the navigation is borrowed.
        #endif
    }
}

// The members of WebPageProxy that are Swift and read or write its private members. The class's
// SWIFT_PRIVATE_FILEID names this file, so only this file can reach them; the message handlers in
// WebPageProxy+Messages.swift write them through the members here.
extension WebKit.WebPageProxy {
    func storeRenderTreeSize(_ treeSize: UInt64) {
        m_renderTreeSize = treeSize
    }

    func storeUseFixedLayout(_ useFixedLayout: Bool) {
        m_useFixedLayout = useFixedLayout
    }

    func storeMainFrameScrollbars(horizontal: Bool, vertical: Bool) {
        m_mainFrameHasHorizontalScrollbar = horizontal
        m_mainFrameHasVerticalScrollbar = vertical
    }

    func storePageCount(_ pageCount: UInt32) {
        m_pageCount = pageCount
    }

    func storeCanShortCircuitHorizontalWheelEventsForMainFrameProcess(_ canShortCircuit: Bool) {
        if m_canShortCircuitHorizontalWheelEvents == canShortCircuit {
            return
        }

        m_canShortCircuitHorizontalWheelEventsForMainFrameProcess = canShortCircuit
        updateCanShortCircuitHorizontalWheelEvents()
    }

    @cxx
    @implementation
    func setHasFocusedElementWithUserInteraction(_ value: Bool) {
        m_hasFocusedElementWithUserInteraction = value
    }

    @cxx
    @implementation
    func willHandleHorizontalScrollEvents() -> Bool {
        !m_canShortCircuitHorizontalWheelEvents
    }

    @cxx
    @implementation
    func hasRunningProcess() -> Bool {
        // A page that has been explicitly closed is never valid.
        if m_isClosed {
            return false
        }

        return legacyMainFrameProcess().state() != .Terminated
    }

    @cxx
    @implementation
    func legacyMainFrameProcessID() -> WTF.ProcessID {
        if m_isClosed {
            return 0
        }

        return legacyMainFrameProcess().processID()
    }

    @cxx
    @implementation
    func willAcquireUniversalFileReadSandboxExtension(_ process: WebKit.WebProcessProxy) {
        m_mayHaveUniversalFileReadSandboxExtension = true
        process.willAcquireUniversalFileReadSandboxExtension()
    }

    func storeMainFramePluginPageScaleGesture(handles: Bool, minScale: Double, maxScale: Double) {
        m_mainFramePluginHandlesPageScaleGesture = handles
        m_pluginMinZoomFactor = .init(minScale)
        m_pluginMaxZoomFactor = .init(maxScale)
    }

    func takePendingLearnOrIgnoreWordMessage() -> Bool {
        guard m_pendingLearnOrIgnoreWordMessageCount != 0 else {
            return false
        }
        m_pendingLearnOrIgnoreWordMessageCount -= 1
        return true
    }

    func storePluginScaleFactor(_ scaleFactor: Double) {
        m_pluginScaleFactor = scaleFactor
    }

    func storePluginZoomFactor(_ zoomFactor: Double) {
        m_pluginZoomFactor = zoomFactor
    }

    func markExecutedAppBoundBehaviorBeforeNavigation() {
        m_hasExecutedAppBoundBehaviorBeforeNavigation = true
    }

    @cxx
    @implementation
    func setUseFixedLayout(_ fixed: Bool) {
        // This check is fine as the value is initialized in the web process as part of the creation parameters.
        guard fixed != m_useFixedLayout else {
            return
        }

        m_useFixedLayout = fixed
        if !fixed {
            WebKit.WebPageProxy.Internals.fromPage(self).fixedLayoutSize = WebCore.IntSize()
        }

        guard hasRunningProcess() else {
            return
        }
        Messages.WebPage.sendSetUseFixedLayout(legacyMainFrameProcess(), webPageIDInMainFrameProcess().toUInt64(), fixed)
    }

    @cxx
    @implementation
    func setFixedLayoutSize(_ size: WebCore.IntSize) {
        let internals = WebKit.WebPageProxy.Internals.fromPage(self)
        if size.width() == internals.fixedLayoutSize.width() && size.height() == internals.fixedLayoutSize.height() {
            return
        }

        internals.fixedLayoutSize = size

        guard hasRunningProcess() else {
            return
        }
        Messages.WebPage.sendSetFixedLayoutSize(
            legacyMainFrameProcess(),
            webPageIDInMainFrameProcess().toUInt64(),
            size
        )
    }

    @cxx
    @implementation
    func setDefaultUnobscuredSize(_ size: WebCore.FloatSize) {
        let internals = WebKit.WebPageProxy.Internals.fromPage(self)
        if size.width() == internals.defaultUnobscuredSize.width()
            && size.height() == internals.defaultUnobscuredSize.height()
        {
            return
        }

        internals.defaultUnobscuredSize = size

        guard hasRunningProcess() else {
            return
        }
        Messages.WebPage.sendSetDefaultUnobscuredSize(
            legacyMainFrameProcess(),
            webPageIDInMainFrameProcess().toUInt64(),
            size
        )
    }

    @cxx
    @implementation
    func setMinimumUnobscuredSize(_ size: WebCore.FloatSize) {
        let internals = WebKit.WebPageProxy.Internals.fromPage(self)
        if size.width() == internals.minimumUnobscuredSize.width()
            && size.height() == internals.minimumUnobscuredSize.height()
        {
            return
        }

        internals.minimumUnobscuredSize = size

        guard hasRunningProcess() else {
            return
        }
        Messages.WebPage.sendSetMinimumUnobscuredSize(
            legacyMainFrameProcess(),
            webPageIDInMainFrameProcess().toUInt64(),
            size
        )
    }

    @cxx
    @implementation
    func setMaximumUnobscuredSize(_ size: WebCore.FloatSize) {
        let internals = WebKit.WebPageProxy.Internals.fromPage(self)
        if size.width() == internals.maximumUnobscuredSize.width()
            && size.height() == internals.maximumUnobscuredSize.height()
        {
            return
        }

        internals.maximumUnobscuredSize = size

        guard hasRunningProcess() else {
            return
        }
        Messages.WebPage.sendSetMaximumUnobscuredSize(
            legacyMainFrameProcess(),
            webPageIDInMainFrameProcess().toUInt64(),
            size
        )
    }

    @cxx
    @implementation
    func setSuppressScrollbarAnimations(_ suppressAnimations: Bool) {
        guard suppressAnimations != m_suppressScrollbarAnimations else {
            return
        }

        m_suppressScrollbarAnimations = suppressAnimations

        guard hasRunningProcess() else {
            return
        }
        Messages.WebPage.sendSetSuppressScrollbarAnimations(
            legacyMainFrameProcess(),
            webPageIDInMainFrameProcess().toUInt64(),
            suppressAnimations
        )
    }

    @cxx
    @implementation
    func setEnableVerticalRubberBanding(_ enableVerticalRubberBanding: Bool) {
        guard enableVerticalRubberBanding != m_enableVerticalRubberBanding else {
            return
        }

        m_enableVerticalRubberBanding = enableVerticalRubberBanding

        guard hasRunningProcess() else {
            return
        }
        Messages.WebPage.sendSetEnableVerticalRubberBanding(
            legacyMainFrameProcess(),
            webPageIDInMainFrameProcess().toUInt64(),
            enableVerticalRubberBanding
        )
    }

    @cxx
    @implementation
    func setEnableHorizontalRubberBanding(_ enableHorizontalRubberBanding: Bool) {
        guard enableHorizontalRubberBanding != m_enableHorizontalRubberBanding else {
            return
        }

        m_enableHorizontalRubberBanding = enableHorizontalRubberBanding

        guard hasRunningProcess() else {
            return
        }
        Messages.WebPage.sendSetEnableHorizontalRubberBanding(
            legacyMainFrameProcess(),
            webPageIDInMainFrameProcess().toUInt64(),
            enableHorizontalRubberBanding
        )
    }

    @cxx
    @implementation
    func setPaginationMode(_ mode: WebCore.PaginationMode) {
        guard mode != m_paginationMode else {
            return
        }

        m_paginationMode = mode

        guard hasRunningProcess() else {
            return
        }
        Messages.WebPage.sendSetPaginationMode(legacyMainFrameProcess(), webPageIDInMainFrameProcess().toUInt64(), mode)
    }

    @cxx
    @implementation
    func setPaginationBehavesLikeColumns(_ behavesLikeColumns: Bool) {
        guard behavesLikeColumns != m_paginationBehavesLikeColumns else {
            return
        }

        m_paginationBehavesLikeColumns = behavesLikeColumns

        guard hasRunningProcess() else {
            return
        }
        Messages.WebPage.sendSetPaginationBehavesLikeColumns(
            legacyMainFrameProcess(),
            webPageIDInMainFrameProcess().toUInt64(),
            behavesLikeColumns
        )
    }

    @cxx
    @implementation
    func setPageLength(_ pageLength: Double) {
        guard pageLength != m_pageLength else {
            return
        }

        m_pageLength = pageLength

        guard hasRunningProcess() else {
            return
        }
        Messages.WebPage.sendSetPageLength(legacyMainFrameProcess(), webPageIDInMainFrameProcess().toUInt64(), pageLength)
    }

    @cxx
    @implementation
    func setGapBetweenPages(_ gap: Double) {
        guard gap != m_gapBetweenPages else {
            return
        }

        m_gapBetweenPages = gap

        guard hasRunningProcess() else {
            return
        }
        Messages.WebPage.sendSetGapBetweenPages(legacyMainFrameProcess(), webPageIDInMainFrameProcess().toUInt64(), gap)
    }

    @cxx
    @implementation
    func setShouldScaleViewToFitDocument(_ shouldScaleViewToFitDocument: Bool) {
        guard shouldScaleViewToFitDocument != m_shouldScaleViewToFitDocument else {
            return
        }

        m_shouldScaleViewToFitDocument = shouldScaleViewToFitDocument

        guard hasRunningProcess() else {
            return
        }
        Messages.WebPage.sendSetShouldScaleViewToFitDocument(
            legacyMainFrameProcess(),
            webPageIDInMainFrameProcess().toUInt64(),
            shouldScaleViewToFitDocument
        )
    }

    @cxx
    @implementation
    func setAutoSizingShouldExpandToViewHeight(_ shouldExpand: Bool) {
        guard shouldExpand != m_autoSizingShouldExpandToViewHeight else {
            return
        }

        m_autoSizingShouldExpandToViewHeight = shouldExpand

        guard hasRunningProcess() else {
            return
        }
        Messages.WebPage.sendSetAutoSizingShouldExpandToViewHeight(
            legacyMainFrameProcess(),
            webPageIDInMainFrameProcess().toUInt64(),
            shouldExpand
        )
    }

    @cxx
    @implementation
    func setScrollPinningBehavior(_ pinning: WebCore.ScrollPinningBehavior) {
        let internals = WebKit.WebPageProxy.Internals.fromPage(self)
        guard pinning != internals.scrollPinningBehavior else {
            return
        }

        internals.scrollPinningBehavior = pinning

        guard hasRunningProcess() else {
            return
        }
        Messages.WebPage.sendSetScrollPinningBehavior(legacyMainFrameProcess(), webPageIDInMainFrameProcess().toUInt64(), pinning)
    }

    @cxx
    @implementation
    func setNeedsScrollGeometryUpdates(_ needsScrollGeometryUpdates: Bool) {
        guard needsScrollGeometryUpdates != m_needsScrollGeometryUpdates else {
            return
        }

        m_needsScrollGeometryUpdates = needsScrollGeometryUpdates
        Messages.WebPage.sendSetNeedsScrollGeometryUpdates(
            legacyMainFrameProcess(),
            webPageIDInMainFrameProcess().toUInt64(),
            needsScrollGeometryUpdates
        )
    }

    @cxx
    @implementation
    func setMaintainsInactiveSelection(_ newValue: Bool) {
        m_maintainsInactiveSelection = newValue
    }

    /// The text checker's spelling guesses for a word, with the null string standing for nil.
    func getGuessesForWord(connection: IPC.Connection, word: String?, context: String?, insertionPoint: Int32) -> [String?] {
        func wtfString(_ string: String?) -> WTF.String {
            string.map { WTF.String(utf16Units: Array($0.utf16)) } ?? WTF.String()
        }
        var guesses = WebKit.TextCheckerGuesses()
        WebKit.TextChecker.getGuessesForWord(
            spellDocumentTag(),
            wtfString(word),
            wtfString(context),
            insertionPoint,
            &guesses,
            m_initialCapitalizationEnabled
        )
        return (0..<guesses.size())
            .map {
                let guess = guesses[$0]
                return guess.isNull() ? nil : String(decoding: guess.utf16Units, as: Unicode.UTF16.self)
            }
    }

    @cxx
    @implementation
    func didUpdateRenderingAfterCommittingLoad() {
        guard !m_hasUpdatedRenderingAfterDidCommitLoad else {
            return
        }

        m_hasUpdatedRenderingAfterDidCommitLoad = true
        stopMakingViewBlankDueToLackOfRenderingUpdateIfNecessary()
    }

    @cxx
    @implementation
    func resetRecentCrashCount() {
        m_recentCrashCount = 0
    }

    @cxx
    @implementation
    func resetRecentCrashCountSoon() {
        WebKit.WebPageProxy.Internals.fromPage(self).resetRecentCrashCountTimer.startOneShot(resetRecentCrashCountDelay)
    }

    @cxx
    @implementation
    func didFinishProcessingAllPendingMouseEvents() {
        flushPendingMouseEventCallbacks()
    }

    @cxx
    @implementation
    func discardQueuedMouseEvents() {
        let internals = WebKit.WebPageProxy.Internals.fromPage(self)
        while internals.mouseEventQueue.size() > 1 {
            internals.mouseEventQueue.removeLast()
        }
    }

    @cxx
    @implementation
    func remoteFrameMouseEventTimedOut() {
        guard !WebKit.WebPageProxy.Internals.fromPage(self).mouseEventQueue.isEmpty() else {
            return
        }

        let log = WebKit.LogChannel.MouseHandling().releaseLog
        log.error(
            "\(releaseLogPrefix(), privacy: .public)remoteFrameMouseEventTimedOut: Giving up on a mouse event sent to a subframe process"
        )
        mouseEventHandlingCompleted(false, nil)
    }

    @cxx
    @implementation
    func isNoLongerAssociatedWithRemotePage(_: WebKit.RemotePageProxy) {
        WebKit.WebPageProxy.Internals.fromPage(self).updatePlayingMediaDidChangeTimer.startOneShot(WTF.Seconds(0))
    }

    @cxx
    @implementation
    func didFinishProcessingAllPendingKeyEvents() {
        flushPendingKeyEventCallbacks()
    }

    @cxx
    @implementation
    func defaultUnobscuredSize() -> WebCore.FloatSize {
        WebKit.WebPageProxy.Internals.fromPage(self).defaultUnobscuredSize
    }

    @cxx
    @implementation
    func alwaysBounceVertical() -> Bool {
        WebKit.WebPageProxy.Internals.fromPage(self).alwaysBounceVertical
    }

    @cxx
    @implementation
    func setAlwaysBounceVertical(_ value: Bool) {
        WebKit.WebPageProxy.Internals.fromPage(self).alwaysBounceVertical = value
    }

    @cxx
    @implementation
    func setAlwaysBounceHorizontal(_ value: Bool) {
        WebKit.WebPageProxy.Internals.fromPage(self).alwaysBounceHorizontal = value
    }

    @cxx
    @implementation
    func isPageOpenedByDOMShowingInitialEmptyDocument() -> Bool {
        openedByDOM() && !hasCommittedAnyProvisionalLoads()
    }

    @cxx
    @implementation
    func alwaysBounceHorizontal() -> Bool {
        WebKit.WebPageProxy.Internals.fromPage(self).alwaysBounceHorizontal
    }

    @cxx
    @implementation
    func backgroundExtendsBeyondPage() -> Bool {
        m_backgroundExtendsBeyondPage
    }

    @cxx
    @implementation
    func verticalRubberBandingIsEnabled() -> Bool {
        m_enableVerticalRubberBanding
    }

    @cxx
    @implementation
    func horizontalRubberBandingIsEnabled() -> Bool {
        m_enableHorizontalRubberBanding
    }

    @cxx
    @implementation
    func effectiveAppearanceDidChange() {
        setUseColorAppearance(useDarkAppearance(), useElevatedUserInterfaceLevel())
    }

    @cxx
    @implementation
    func minimumUnobscuredSize() -> WebCore.FloatSize {
        WebKit.WebPageProxy.Internals.fromPage(self).minimumUnobscuredSize
    }

    @cxx
    @implementation
    func maximumUnobscuredSize() -> WebCore.FloatSize {
        WebKit.WebPageProxy.Internals.fromPage(self).maximumUnobscuredSize
    }

    @cxx
    @implementation
    func visibleScrollerThumbRect() -> WebCore.IntRect {
        WebKit.WebPageProxy.Internals.fromPage(self).visibleScrollerThumbRect
    }

    @cxx
    @implementation
    func scrollPinningBehavior() -> WebCore.ScrollPinningBehavior {
        WebKit.WebPageProxy.Internals.fromPage(self).scrollPinningBehavior
    }

    @cxx
    @implementation
    func isInWindow() -> Bool {
        WebKit.WebPageProxy.Internals.fromPage(self).activityState.contains(.IsInWindow)
    }

    @cxx
    @implementation
    func isViewVisible() -> Bool {
        WebKit.WebPageProxy.Internals.fromPage(self).activityState.contains(.IsVisible)
    }

    @cxx
    @implementation
    func isViewFocused() -> Bool {
        WebKit.WebPageProxy.Internals.fromPage(self).activityState.contains(.IsFocused)
    }

    @cxx
    @implementation
    func isViewWindowActive() -> Bool {
        WebKit.WebPageProxy.Internals.fromPage(self).activityState.contains(.WindowIsActive)
    }

    @cxx
    @implementation
    func isAudioMuted() -> Bool {
        WebKit.WebPageProxy.Internals.fromPage(self).mutedState.contains(.AudioIsMuted)
    }

    @cxx
    @implementation
    func mutedStateFlags() -> WebCore.MediaProducerMutedStateFlags {
        WebKit.WebPageProxy.Internals.fromPage(self).mutedState
    }

    @cxx
    @implementation
    func windowKind() -> WebKit.WindowKind {
        WebKit.WebPageProxy.Internals.fromPage(self).windowKind
    }

    @cxx
    @implementation
    func isPlayingAudio() -> Bool {
        WebKit.WebPageProxy.Internals.fromPage(self).mediaState.contains(.IsPlayingAudio)
    }

    @cxx
    @implementation
    func hasMediaStreaming() -> Bool {
        WebKit.WebPageProxy.Internals.fromPage(self).mediaState.contains(.HasStreamingActivity)
    }

    @cxx
    @implementation
    func hasProtectedMedia() -> Bool {
        WebKit.WebPageProxy.Internals.fromPage(self).mediaState.contains(.HasProtectedMedia)
    }

    @cxx
    @implementation
    func hasActiveAudioStream() -> Bool {
        WebKit.WebPageProxy.Internals.fromPage(self).mediaState.contains(.HasActiveAudioCaptureDevice)
    }

    @cxx
    @implementation
    func hasActiveVideoStream() -> Bool {
        WebKit.WebPageProxy.Internals.fromPage(self).mediaState.contains(.HasActiveVideoCaptureDevice)
    }

    @cxx
    @implementation
    func minimumSizeForAutoLayout() -> WebCore.IntSize {
        WebKit.WebPageProxy.Internals.fromPage(self).minimumSizeForAutoLayout
    }

    @cxx
    @implementation
    func sizeToContentAutoSizeMaximumSize() -> WebCore.IntSize {
        WebKit.WebPageProxy.Internals.fromPage(self).sizeToContentAutoSizeMaximumSize
    }

    #if ENABLE_DRAG_SUPPORT
    @cxx
    @implementation
    func currentDragCaretRect() -> WebCore.IntRect {
        WebKit.WebPageProxy.Internals.fromPage(self).currentDragCaretRect
    }

    @cxx
    @implementation
    func currentDragCaretEditableElementRect() -> WebCore.IntRect {
        WebKit.WebPageProxy.Internals.fromPage(self).currentDragCaretEditableElementRect
    }
    #endif

    // The page whose frame started the navigation, when it shares this page's browsing context group.
    @cxx
    @implementation
    func downloadOriginatingPage(_ navigation: API.Navigation?) -> WebKit.RefWebPageProxy {
        guard let frameID = navigation?.originatingFrameIDCopy(),
            let page = WebKit.WebFrameProxy.webFrame(WebKit.OptionalFrameIdentifier(frameID))?.page(),
            page.browsingContextGroup().identifier().toUInt64() == browsingContextGroup().identifier().toUInt64()
        else {
            return WebKit.RefWebPageProxy(self)
        }
        return WebKit.RefWebPageProxy(page)
    }

    @cxx
    @implementation
    func decideReceivedPolicy(
        _ processReceivingPolicyDecision: WebKit.WebProcessProxy,
        _ action: WebCore.PolicyAction,
        _ navigation: API.Navigation?,
        _ navigationAction: API.NavigationAction,
        _ willContinueLoadInNewProcess: WebKit.WebPageProxy.WillContinueLoadInNewProcess,
        _ completionHandler: WebKit.WebPageProxy.PolicyDecisionCompletionHandlerArgument
    ) {
        let pageLoadState = WebKit.WebPageProxy.Internals.fromPage(self).pageLoadStateForSwift()
        var transaction = pageLoadState.transaction()
        let continuesInNewProcess = willContinueLoadInNewProcess == .Yes

        if action == .Ignore, !continuesInNewProcess, let navigation,
            pageLoadState.isPendingAPIRequestForSwift(navigation.navigationID())
        {
            pageLoadState.clearPendingAPIRequestForSwift(&transaction)
        }

        if action == .Ignore || action == .Download, !continuesInNewProcess, let navigation {
            restoreBackForwardListCurrentItemAfterCanceledTraversal(navigation)
        }

        let safeBrowsingCheckOngoing: WebKit.SafeBrowsingCheckOngoing = navigation?.safeBrowsingCheckOngoing() == true ? .Yes : .No

        if action == .Download {
            startDownloadForPolicyDecision(
                processReceivingPolicyDecision,
                navigation,
                WebKit.WebPageProxy.RefNavigationAction(navigationAction),
                safeBrowsingCheckOngoing,
                consuming: completionHandler.take()
            )
            // Consuming the transaction ends it, after the decision, as the end of its scope does.
            _ = consume transaction
            return
        }

        // Only a used navigation has an unpartitioned storage site.
        let unpartitionedStorageSite = (action == .Use ? navigation?.unpartitionedStorageSiteCopy() : nil) ?? .init()

        var agentClusterAssignment = WebCore.AgentClusterAssignment()
        if action == .Use {
            let url = navigationAction.requestURL()
            let isMainFrame = navigationAction.protectedTargetFrame().get()?.isMainFrame() ?? true
            let request = WebKit.AgentClusterRequest.forNavigationAction(
                url,
                topLevelCreationURL(url, isMainFrame),
                navigation?.hasSubstituteData() == true ? .Yes : .No
            )
            // Without a navigation, no commit records the keying, so it is recorded now.
            let assigned = browsingContextGroupForCommittingNavigation(navigation).get()
                .assignAgentCluster(request, navigation == nil ? .Now : .OnCommit)
            agentClusterAssignment = assigned.first
            navigation?.setAgentClusterAssignment(request.origin, assigned.first, consuming: assigned.second)
        }

        completePolicyDecision(
            action,
            navigation,
            safeBrowsingCheckOngoing,
            agentClusterAssignment,
            unpartitionedStorageSite,
            consuming: completionHandler.take()
        )
        _ = consume transaction
    }

    @cxx
    @implementation
    func decideNavigationResponsePolicy(
        _ action: WebCore.PolicyAction,
        _ navigation: API.Navigation?,
        _ navigationResponse: API.NavigationResponse,
        _ completionHandler: WebKit.WebPageProxy.PolicyDecisionCompletionHandlerArgument
    ) {
        let pageLoadState = WebKit.WebPageProxy.Internals.fromPage(self).pageLoadStateForSwift()
        var transaction = pageLoadState.transaction()

        if action == .Ignore, let navigation, pageLoadState.isPendingAPIRequestForSwift(navigation.navigationID()) {
            pageLoadState.clearPendingAPIRequestForSwift(&transaction)
        }

        let agentClusterAssignment =
            action == .Use
            ? assignAgentClusterForNavigationResponse(navigation, navigationResponse) : WebCore.AgentClusterAssignment()

        // A response decision carries no unpartitioned storage site.
        completePolicyDecision(
            action,
            navigation,
            .No,
            agentClusterAssignment,
            .init(),
            consuming: completionHandler.take()
        )
        _ = consume transaction
    }

    // FIXME: Consolidate with dismissContentRelativeChildWindows
    @cxx
    @implementation
    func closeOverlayedViews() {
        hideValidationMessage()
        endDataListSuggestions()
        endColorPicker()
        endDateTimePicker()
    }

    @cxx
    @implementation
    func tryCloseTimedOut() {
        let log = WebKit.LogChannel.Process().releaseLog
        log.error(
            "\(releaseLogPrefix(), privacy: .public)tryCloseTimedOut: Timed out waiting for the process to respond to the WebPage::TryClose IPC, closing the page now"
        )
        askClientToClose()
    }

    @cxx
    @implementation
    func tryRestoreScrollPosition() {
        let log = WebKit.LogChannel.Loading().releaseLog
        log.log("\(releaseLogPrefix(), privacy: .public)tryRestoreScrollPosition:")

        guard hasRunningProcess() else {
            log.log("\(releaseLogPrefix(), privacy: .public)tryRestoreScrollPosition: page is not valid")
            return
        }

        Messages.WebPage.sendTryRestoreScrollPosition(legacyMainFrameProcess(), webPageIDInMainFrameProcess().toUInt64())
    }

    @cxx
    @implementation
    func clearAudibleActivity() {
        let log = WebKit.LogChannel.ProcessSuspension().releaseLog
        log.log(
            "\(releaseLogPrefix(), privacy: .public)clearAudibleActivity: UIProcess is releasing a foreground assertion because we are no longer playing audio"
        )
        dropAudibleActivity()
        #if ENABLE_EXTENSION_CAPABILITIES
        updateMediaCapability()
        #endif
    }

    @cxx
    @implementation
    func mainFrameProcessDidTerminate(_ process: WebKit.WebProcessProxy) {
        clearStateForTerminatedProcess(process)

        if preferences().siteIsolationEnabled() {
            browsingContextGroup().processDidTerminate(self, process)
        }
    }

    @cxx
    @implementation
    func dispatchProcessDidTerminate(
        _ processID: ProcessID,
        _ scope: WebKit.ProcessTerminationScope,
        _ reason: WebKit.ProcessTerminationReason
    ) {
        var reason = reason
        if scope != .MainFrame && reason == .Crash {
            reason = .NonMainFrameWebContentProcessCrash
        }

        let log = WebKit.LogChannel.Loading().releaseLog
        log.error(
            "\(releaseLogPrefix(), privacy: .public)dispatchProcessDidTerminate: terminatedPID=\(processID, privacy: .public) (\(WTF.String(WebKit.processTerminationScopeToString(scope)).description, privacy: .public)), reason=\(WTF.String(WebKit.processTerminationReasonToString(reason)).description, privacy: .public)"
        )

        if m_isClosed {
            return
        }

        switch scope {
        case .NoFrames:
            break
        case .Subframes:
            coalesceSubframeProcessTerminationEvent(reason)
        case .MainFrame:
            notifyClientOfMainFrameProcessTerminationEvent(reason)
        @unknown default:
            break
        }
    }

    @cxx
    @implementation
    func notifyClientOfMainFrameProcessTerminationEvent(_ reason: WebKit.ProcessTerminationReason) {
        WebKit.WebPageProxy.Internals.fromPage(self).subframeTerminationEvent = .init()
        notifyClientOfProcessTermination(reason, .MainFrame)
    }

    @cxx
    @implementation
    func themeColor() -> WebCore.Color {
        WebKit.WebPageProxy.Internals.fromPage(self).themeColor
    }

    @cxx
    @implementation
    func underlayColor() -> WebCore.Color {
        WebKit.WebPageProxy.Internals.fromPage(self).underlayColor
    }

    @cxx
    @implementation
    func underPageBackgroundColorIgnoringPlatformColor() -> WebCore.Color {
        let internals = WebKit.WebPageProxy.Internals.fromPage(self)
        if internals.underPageBackgroundColorOverride.isValid() {
            return internals.underPageBackgroundColorOverride
        }
        if internals.pageExtendedBackgroundColor.isValid() {
            return internals.pageExtendedBackgroundColor
        }
        return WebCore.Color()
    }

    @cxx
    @implementation
    func underPageBackgroundColor() -> WebCore.Color {
        let color = underPageBackgroundColorIgnoringPlatformColor()
        if color.isValid() {
            return color
        }
        return platformUnderPageBackgroundColor()
    }

    @cxx
    @implementation
    func pageExtendedBackgroundColor() -> WebCore.Color {
        WebKit.WebPageProxy.Internals.fromPage(self).pageExtendedBackgroundColor
    }

    @cxx
    @implementation
    func sampledPageTopColor() -> WebCore.Color {
        WebKit.WebPageProxy.Internals.fromPage(self).sampledPageTopColor
    }

    @cxx
    @implementation
    func underPageBackgroundColorOverride() -> WebCore.Color {
        WebKit.WebPageProxy.Internals.fromPage(self).underPageBackgroundColorOverride
    }

    @cxx
    @implementation
    func pinnedState() -> WebKit.BoolRectEdges {
        WebKit.WebPageProxy.Internals.fromPage(self).mainFramePinnedState
    }

    @cxx
    @implementation
    func rubberBandableEdges() -> WebKit.BoolRectEdges {
        WebKit.WebPageProxy.Internals.fromPage(self).rubberBandableEdges
    }

    @cxx
    @implementation
    func setRubberBandableEdges(_ edges: WebKit.BoolRectEdges) {
        WebKit.WebPageProxy.Internals.fromPage(self).rubberBandableEdges = edges
    }

    @cxx
    @implementation
    func setRubberBandsAtLeft(_ rubberBandsAtLeft: Bool) {
        WebKit.WebPageProxy.Internals.fromPage(self).rubberBandableEdges.setLeft(rubberBandsAtLeft)
    }

    @cxx
    @implementation
    func setRubberBandsAtRight(_ rubberBandsAtRight: Bool) {
        WebKit.WebPageProxy.Internals.fromPage(self).rubberBandableEdges.setRight(rubberBandsAtRight)
    }

    @cxx
    @implementation
    func setRubberBandsAtTop(_ rubberBandsAtTop: Bool) {
        WebKit.WebPageProxy.Internals.fromPage(self).rubberBandableEdges.setTop(rubberBandsAtTop)
    }

    @cxx
    @implementation
    func setRubberBandsAtBottom(_ rubberBandsAtBottom: Bool) {
        WebKit.WebPageProxy.Internals.fromPage(self).rubberBandableEdges.setBottom(rubberBandsAtBottom)
    }

    @cxx
    @implementation
    func canRunModal() -> Bool {
        hasRunningProcess() && m_canRunModal
    }

    // FIXME (118840): We should probably only support this for text documents, not all non-image documents.
    @cxx
    @implementation
    func supportsTextEncoding() -> Bool {
        guard let mainFrame = mainFrame() else {
            return false
        }
        return !mainFrame.isDisplayingStandaloneImageDocument()
    }

    // FIXME (118840): This should also return false for standalone media and plug-in documents.
    @cxx
    @implementation
    func supportsTextZoom() -> Bool {
        guard let mainFrame = mainFrame() else {
            return false
        }
        return !mainFrame.isDisplayingStandaloneImageDocument()
    }

    // Zoom factor for non-PDF pages persists across page loads. A separate member holds the PDF zoom, so a normal page
    // never uses it.
    @cxx
    @implementation
    func pageZoomFactor() -> Double {
        m_mainFramePluginHandlesPageScaleGesture ? m_pluginZoomFactor : m_pageZoomFactor
    }

    // PDF documents use zoom and scale factors to size themselves in the window. They are stored separately, and the
    // main frame decides which one is returned.
    @cxx
    @implementation
    func pageScaleFactor() -> Double {
        m_mainFramePluginHandlesPageScaleGesture ? m_pluginScaleFactor : m_pageScaleFactor
    }

    @cxx
    @implementation
    func hasQueuedKeyEvent() -> Bool {
        !WebKit.WebPageProxy.Internals.fromPage(self).keyEventQueue.isEmpty()
    }

    @cxx
    @implementation
    func isProcessingKeyboardEvents() -> Bool {
        !WebKit.WebPageProxy.Internals.fromPage(self).keyEventQueue.isEmpty()
    }

    // Runs `action` now when no key event is queued, or else when the last queued one has been processed.
    @cxx
    @implementation
    func doAfterProcessingAllPendingKeyEvents(_ action: WebKit.WebPageProxy.VoidCompletionHandlerArgument) {
        var handler = action.take()
        if !isProcessingKeyboardEvents() {
            handler()
            return
        }
        WebKit.WebPageProxy.Internals.fromPage(self).callbackHandlersAfterProcessingPendingKeyEvents
            .append(consuming: handler)
    }

    @cxx
    @implementation
    func isProcessingMouseEvents() -> Bool {
        !WebKit.WebPageProxy.Internals.fromPage(self).mouseEventQueue.isEmpty()
    }

    // Runs `action` now when no mouse event is queued, or else when the last queued one has been processed.
    @cxx
    @implementation
    func doAfterProcessingAllPendingMouseEvents(_ action: WebKit.WebPageProxy.VoidCompletionHandlerArgument) {
        var handler = action.take()
        if !isProcessingMouseEvents() {
            handler()
            return
        }
        WebKit.WebPageProxy.Internals.fromPage(self).callbackHandlersAfterProcessingPendingMouseEvents
            .append(consuming: handler)
    }

    // Runs `completionHandler` now when the page has no web process, or else after the next activity state change.
    @cxx
    @implementation
    func installActivityStateChangeCompletionHandler(_ completionHandler: WebKit.WebPageProxy.VoidCompletionHandlerArgument) {
        var handler = completionHandler.take()
        if !hasRunningProcess() {
            handler()
            return
        }
        m_nextActivityStateChangeCallbacks.append(consuming: handler)
    }

    @cxx
    @implementation
    func authorizeDownloadForProcess(
        _ processReceivingPolicyDecision: WebKit.WebProcessProxy,
        _ downloadID: WebKit.DownloadID,
        _ completionHandler: WebKit.WebPageProxy.VoidCompletionHandlerArgument
    ) {
        let handler = completionHandler.take()
        websiteDataStore().networkProcess()
            .authorizeDownloadForWebProcess(processReceivingPolicyDecision, downloadID, consuming: handler)
    }

    @cxx
    @implementation
    func networkRequestsInProgressDidChange() {
        var hasNetworkRequestsInProgress = m_hasNetworkRequestsInProgress
        for remotePage in browsingContextGroup().remotePages(self) {
            hasNetworkRequestsInProgress = hasNetworkRequestsInProgress || remotePage.ptr().hasNetworkRequestsInProgress()
        }

        let pageLoadState = WebKit.WebPageProxy.Internals.fromPage(self).pageLoadStateForSwift()
        var transaction = pageLoadState.transaction()
        pageLoadState.setNetworkRequestsInProgressForSwift(&transaction, hasNetworkRequestsInProgress)
    }

    @cxx
    @implementation
    func setNetworkRequestsInProgress(_ networkRequestsInProgress: Bool) {
        m_hasNetworkRequestsInProgress = networkRequestsInProgress

        let pageLoadState = WebKit.WebPageProxy.Internals.fromPage(self).pageLoadStateForSwift()
        var transaction = pageLoadState.transaction()
        var hasNetworkRequestsInProgress = networkRequestsInProgress
        for remotePage in browsingContextGroup().remotePages(self) {
            hasNetworkRequestsInProgress = hasNetworkRequestsInProgress || remotePage.ptr().hasNetworkRequestsInProgress()
        }

        pageLoadState.setNetworkRequestsInProgressForSwift(&transaction, hasNetworkRequestsInProgress)
    }

    @cxx
    @implementation
    func updateCanShortCircuitHorizontalWheelEvents() {
        var canShortCircuit = m_canShortCircuitHorizontalWheelEventsForMainFrameProcess
        for remotePage in browsingContextGroup().remotePages(self) {
            canShortCircuit = canShortCircuit && remotePage.ptr().canShortCircuitHorizontalWheelEvents()
        }
        m_canShortCircuitHorizontalWheelEvents = canShortCircuit
    }

    @cxx
    @implementation
    func hideFindUI() {
        for page in webContentProcessPages() {
            Messages.WebPage.sendHideFindUI(page.process.ptr(), page.pageID.toUInt64())
        }
    }

    @cxx
    @implementation
    func clearLoadedSubresourceDomains() {
        for page in webContentProcessPages() {
            Messages.WebPage.sendClearLoadedSubresourceDomains(page.process.ptr(), page.pageID.toUInt64())
        }
    }

    @cxx
    @implementation
    func setCanUseCredentialStorage(_ canUseCredentialStorage: Bool) {
        m_canUseCredentialStorage = canUseCredentialStorage
        for page in webContentProcessPages() {
            Messages.WebPage.sendSetCanUseCredentialStorage(
                page.process.ptr(),
                page.pageID.toUInt64(),
                canUseCredentialStorage
            )
        }
    }

    @cxx
    @implementation
    func setShouldDispatchFakeMouseMoveEvents(_ shouldDispatchFakeMouseMoveEvents: Bool) {
        m_shouldDispatchFakeMouseMoveEvents = shouldDispatchFakeMouseMoveEvents
        for page in webContentProcessPages() {
            Messages.WebPage.sendSetShouldDispatchFakeMouseMoveEvents(
                page.process.ptr(),
                page.pageID.toUInt64(),
                shouldDispatchFakeMouseMoveEvents
            )
        }
    }

    @cxx
    @implementation
    func clearAllDecoratedFoundText() {
        for page in webContentProcessPages() {
            Messages.WebPage.sendClearAllDecoratedFoundText(page.process.ptr(), page.pageID.toUInt64())
        }
    }

    @cxx
    @implementation
    func didBeginTextSearchOperation() {
        for page in webContentProcessPages() {
            Messages.WebPage.sendDidBeginTextSearchOperation(page.process.ptr(), page.pageID.toUInt64())
        }
    }

    @cxx
    @implementation
    func resetPointerCapture() {
        for page in webContentProcessPages() {
            Messages.WebPage.sendResetPointerCapture(page.process.ptr(), page.pageID.toUInt64())
        }
    }

    @cxx
    @implementation
    func setIsTakingSnapshotsForApplicationSuspension(_ isTakingSnapshotsForApplicationSuspension: Bool) {
        m_isTakingSnapshotsForApplicationSuspension = isTakingSnapshotsForApplicationSuspension
        for page in webContentProcessPages() {
            Messages.WebPage.sendSetIsTakingSnapshotsForApplicationSuspension(
                page.process.ptr(),
                page.pageID.toUInt64(),
                isTakingSnapshotsForApplicationSuspension
            )
        }
    }

    @cxx
    @implementation
    func simulateDeviceMotionChange(
        _ xAcceleration: Double,
        _ yAcceleration: Double,
        _ zAcceleration: Double,
        _ xAccelerationIncludingGravity: Double,
        _ yAccelerationIncludingGravity: Double,
        _ zAccelerationIncludingGravity: Double,
        _ xRotationRate: Double,
        _ yRotationRate: Double,
        _ zRotationRate: Double
    ) {
        for page in webContentProcessPages() {
            Messages.WebPage.sendSimulateDeviceMotionChange(
                page.process.ptr(),
                page.pageID.toUInt64(),
                xAcceleration,
                yAcceleration,
                zAcceleration,
                xAccelerationIncludingGravity,
                yAccelerationIncludingGravity,
                zAccelerationIncludingGravity,
                xRotationRate,
                yRotationRate,
                zRotationRate
            )
        }
    }

    @cxx
    @implementation
    func simulateDeviceOrientationChange(_ alpha: Double, _ beta: Double, _ gamma: Double) {
        for page in webContentProcessPages() {
            Messages.WebPage.sendSimulateDeviceOrientationChange(page.process.ptr(), page.pageID.toUInt64(), alpha, beta, gamma)
        }
    }

    @cxx
    @implementation
    func fixedLayoutSize() -> WebCore.IntSize {
        WebKit.WebPageProxy.Internals.fromPage(self).fixedLayoutSize
    }

    @cxx
    @implementation
    func viewExposedRect() -> WebKit.OptionalFloatRect {
        WebKit.WebPageProxy.Internals.fromPage(self).viewExposedRect
    }

    @cxx
    @implementation
    func resumeActiveDOMObjectsAndAnimations() {
        guard hasRunningProcess(), m_areActiveDOMObjectsAndAnimationsSuspended else {
            return
        }

        m_areActiveDOMObjectsAndAnimationsSuspended = false
        for page in webContentProcessPages() {
            Messages.WebPage.sendResumeActiveDOMObjectsAndAnimations(page.process.ptr(), page.pageID.toUInt64())
        }
    }

    @cxx
    @implementation
    func suspendActiveDOMObjectsAndAnimations() {
        guard hasRunningProcess(), !m_areActiveDOMObjectsAndAnimationsSuspended else {
            return
        }

        m_areActiveDOMObjectsAndAnimationsSuspended = true
        for page in webContentProcessPages() {
            Messages.WebPage.sendSuspendActiveDOMObjectsAndAnimations(page.process.ptr(), page.pageID.toUInt64())
        }
    }

    @cxx
    @implementation
    func setAlwaysShowsHorizontalScroller(_ alwaysShowsHorizontalScroller: Bool) {
        guard alwaysShowsHorizontalScroller != m_alwaysShowsHorizontalScroller else {
            return
        }

        m_alwaysShowsHorizontalScroller = alwaysShowsHorizontalScroller
        guard hasRunningProcess() else {
            return
        }
        for page in webContentProcessPages() {
            Messages.WebPage.sendSetAlwaysShowsHorizontalScroller(
                page.process.ptr(),
                page.pageID.toUInt64(),
                alwaysShowsHorizontalScroller
            )
        }
    }

    @cxx
    @implementation
    func setAlwaysShowsVerticalScroller(_ alwaysShowsVerticalScroller: Bool) {
        guard alwaysShowsVerticalScroller != m_alwaysShowsVerticalScroller else {
            return
        }

        m_alwaysShowsVerticalScroller = alwaysShowsVerticalScroller
        guard hasRunningProcess() else {
            return
        }
        for page in webContentProcessPages() {
            Messages.WebPage.sendSetAlwaysShowsVerticalScroller(page.process.ptr(), page.pageID.toUInt64(), alwaysShowsVerticalScroller)
        }
    }

    @cxx
    @implementation
    func setNeedsFontAttributes(_ needsFontAttributes: Bool) {
        guard needsFontAttributes != m_needsFontAttributes else {
            return
        }

        m_needsFontAttributes = needsFontAttributes
        guard hasRunningProcess() else {
            return
        }
        for page in webContentProcessPages() {
            Messages.WebPage.sendSetNeedsFontAttributes(page.process.ptr(), page.pageID.toUInt64(), needsFontAttributes)
        }
    }

    @cxx
    @implementation
    func setEditable(_ editable: Bool) {
        guard editable != m_isEditable else {
            return
        }

        m_isEditable = editable
        guard hasRunningProcess() else {
            return
        }
        for page in webContentProcessPages() {
            Messages.WebPage.sendSetEditable(page.process.ptr(), page.pageID.toUInt64(), editable)
        }
    }

    @cxx
    @implementation
    func setMayStartMediaWhenInWindow(_ mayStartMedia: Bool) {
        guard mayStartMedia != m_mayStartMediaWhenInWindow else {
            return
        }

        m_mayStartMediaWhenInWindow = mayStartMedia
        guard hasRunningProcess() else {
            return
        }
        for page in webContentProcessPages() {
            Messages.WebPage.sendSetMayStartMediaWhenInWindow(page.process.ptr(), page.pageID.toUInt64(), mayStartMedia)
        }
    }

    @cxx
    @implementation
    func setBackgroundExtendsBeyondPage(_ backgroundExtendsBeyondPage: Bool) {
        guard backgroundExtendsBeyondPage != m_backgroundExtendsBeyondPage else {
            return
        }

        m_backgroundExtendsBeyondPage = backgroundExtendsBeyondPage
        guard hasRunningProcess() else {
            return
        }
        for page in webContentProcessPages() {
            Messages.WebPage.sendSetBackgroundExtendsBeyondPage(
                page.process.ptr(),
                page.pageID.toUInt64(),
                backgroundExtendsBeyondPage
            )
        }
    }

    @cxx
    @implementation
    func setTextZoomFactor(_ zoomFactor: Double) {
        guard m_mainFramePluginHandlesPageScaleGesture || m_textZoomFactor != zoomFactor else {
            return
        }

        m_textZoomFactor = zoomFactor
        guard hasRunningProcess() else {
            return
        }
        for page in webContentProcessPages() {
            Messages.WebPage.sendDidSetTextZoomFactor(page.process.ptr(), page.pageID.toUInt64(), m_textZoomFactor)
        }
    }

    @cxx
    @implementation
    func setPageZoomFactor(_ zoomFactor: Double) {
        guard m_mainFramePluginHandlesPageScaleGesture || m_pageZoomFactor != zoomFactor else {
            return
        }

        closeOverlayedViews()

        m_pageZoomFactor = zoomFactor
        guard hasRunningProcess() else {
            return
        }
        for page in webContentProcessPages() {
            Messages.WebPage.sendDidSetPageZoomFactor(page.process.ptr(), page.pageID.toUInt64(), m_pageZoomFactor)
        }
    }

    @cxx
    @implementation
    func setPageAndTextZoomFactors(_ pageZoomFactor: Double, _ textZoomFactor: Double) {
        setPageZoomFactor(pageZoomFactor)
        setTextZoomFactor(textZoomFactor)
    }

    @cxx
    @implementation
    func setUseDarkAppearanceForTesting(_ useDarkAppearance: Bool) {
        setUseColorAppearance(useDarkAppearance, useElevatedUserInterfaceLevel())
    }

    @cxx
    @implementation
    func effectivePageAppearance() -> WebKit.WebPageProxy.EffectivePageAppearance {
        WebKit.WebPageProxy.Internals.fromPage(self).effectivePageAppearance
    }

    @cxx
    @implementation
    func updatePlayingMediaDidChangeTimerFired() {
        updatePlayingMediaDidChange(.Yes)
    }

    @cxx
    @implementation
    func viewportSizeForCSSViewportUnits() -> WebCore.FloatSize {
        WebKit.WebPageProxy.Internals.fromPage(self).viewportSizeForCSSViewportUnits.value ?? WebCore.FloatSize()
    }

    @cxx
    @implementation
    func setMediaVolume(_ volume: Float) {
        guard volume != m_mediaVolume else {
            return
        }

        m_mediaVolume = volume
        guard hasRunningProcess() else {
            return
        }
        for page in webContentProcessPages() {
            Messages.WebPage.sendSetMediaVolume(page.process.ptr(), page.pageID.toUInt64(), volume)
        }
    }

    @cxx
    @implementation
    func setUserInterfaceLayoutDirection(_ direction: WebCore.UserInterfaceLayoutDirection) {
        guard hasRunningProcess() else {
            return
        }
        let rawDirection: UInt32 = direction == .RTL ? 1 : 0
        for page in webContentProcessPages() {
            Messages.WebPage.sendSetUserInterfaceLayoutDirection(page.process.ptr(), page.pageID.toUInt64(), rawDirection)
        }
    }

    @cxx
    @implementation
    func setOverriddenMediaType(_ mediaType: WTF.String) {
        m_overriddenMediaType = mediaType
        for page in webContentProcessPages() {
            Messages.WebPage.sendSetOverriddenMediaType(page.process.ptr(), page.pageID.toUInt64(), mediaType)
        }
    }

    @cxx
    @implementation
    func setCustomTextEncodingName(_ encodingName: WTF.String) {
        if m_customTextEncodingName == encodingName {
            return
        }

        m_customTextEncodingName = encodingName

        guard hasRunningProcess() else {
            return
        }
        Messages.WebPage.sendSetCustomTextEncodingName(
            legacyMainFrameProcess(),
            webPageIDInMainFrameProcess().toUInt64(),
            encodingName
        )
    }

    @cxx
    @implementation
    func setBackgroundColor(_ color: WebKit.OptionalColor) {
        let internals = WebKit.WebPageProxy.Internals.fromPage(self)
        let current = internals.backgroundColor
        if let newColor = color.value, let currentColor = current.value {
            if newColor == currentColor {
                return
            }
        } else if color.hasValue == current.hasValue {
            return
        }

        internals.backgroundColor = color
        guard hasRunningProcess() else {
            return
        }
        for page in webContentProcessPages() {
            Messages.WebPage.sendSetBackgroundColor(page.process.ptr(), page.pageID.toUInt64(), color)
        }
    }

    @cxx
    @implementation
    func deviceScaleFactor() -> Float {
        customDeviceScaleFactor().value ?? intrinsicDeviceScaleFactor()
    }

    @cxx
    @implementation
    func contentInversion() -> WebKit.ContentInversion {
        WebKit.WebPageProxy.Internals.fromPage(self).contentInversion
    }

    @cxx
    @implementation
    func setContentInversion(_ contentInversion: WebKit.ContentInversion) {
        let internals = WebKit.WebPageProxy.Internals.fromPage(self)
        guard contentInversion != internals.contentInversion else {
            return
        }

        internals.contentInversion = contentInversion
        guard hasRunningProcess() else {
            return
        }
        for page in webContentProcessPages() {
            Messages.WebPage.sendSetContentInversion(page.process.ptr(), page.pageID.toUInt64(), contentInversion)
        }
    }

    @cxx
    @implementation
    func setDevicePostureType(_ type: WebCore.DevicePostureType) {
        let internals = WebKit.WebPageProxy.Internals.fromPage(self)
        guard Optional(fromCxx: internals.currentDevicePostureType) != type else {
            return
        }

        internals.currentDevicePostureType = .init(type)
        guard hasRunningProcess() else {
            return
        }
        for page in webContentProcessPages() {
            Messages.WebPage.sendSetDevicePostureType(page.process.ptr(), page.pageID.toUInt64(), type)
        }
    }

    /// The prefix of the page's release log lines.
    private func releaseLogPrefix() -> Swift.String {
        "\(releaseLogPointer().description) - [pageProxyID=\(identifier().toUInt64()), webPageID=\(webPageIDInMainFrameProcess().toUInt64()), PID=\(legacyMainFrameProcess().processID())] WebPageProxy::"
    }
}

// Members of WebPageProxy that reach the page's frames or the process of a message's connection.
extension WebKit.WebPageProxy {
    @cxx
    @implementation
    func isConnectionOfMainFrame(_ connection: borrowing IPC.Connection) -> Bool {
        let process = WebKit.WebProcessProxy.fromConnection(connection)
        return contentsMatch(process.ptr().coreProcessIdentifier(), legacyMainFrameProcess().coreProcessIdentifier())
    }

    @cxx
    @implementation
    func closePage(_ connection: IPC.Connection) {
        guard isConnectionOfMainFrame(connection) else {
            Messages.WebPage.sendCloseFromRemoteFrame(legacyMainFrameProcess(), webPageIDInMainFrameProcess().toUInt64())
            return
        }
        askClientToClose()
    }

    @cxx
    @implementation
    func sharedPreferencesForWebProcess(_ connection: IPC.Connection) -> WebKit.OptionalSharedPreferencesForWebProcess {
        WebKit.WebProcessProxy.fromConnection(connection).ptr().sharedPreferencesForWebProcess()
    }

    @cxx
    @implementation
    func dispatchLoadEventToFrameOwnerElement(_ frameID: WebCore.FrameIdentifier) {
        guard let frame = WebKit.WebFrameProxy.webFrame(WebKit.OptionalFrameIdentifier(frameID)),
            let parentFrame = frame.parentFrame()
        else {
            return
        }
        let parentFrameID = WebKit.OptionalFrameIdentifier(parentFrame.frameID())
        Messages.WebPage.sendDispatchLoadEventToFrameOwnerElement(
            sendTargetProcess(parentFrameID),
            sendTargetPageID(parentFrameID).toUInt64(),
            frameID
        )
    }

    @cxx
    @implementation
    func hasCommittedFrameInProcess(_ process: borrowing WebKit.WebProcessProxy) -> Bool {
        var frame = m_mainFrame.get()
        while let current = frame {
            if contentsMatch(current.process().coreProcessIdentifier(), process.coreProcessIdentifier()) {
                return true
            }
            frame = current.traverseNext().frame.get()
        }
        return false
    }
}

// Members of WebPageProxy that start the page's first process or track the frame under the mouse.
extension WebKit.WebPageProxy {
    @cxx
    @implementation
    func launchInitialProcessIfNecessary() {
        guard legacyMainFrameProcess().isDummyProcessProxy() else {
            return
        }
        // The same URL as WTF::aboutBlankURL(), which Swift sees only as a pointer to the shared value.
        let aboutBlank = WTF.URL.fromAbsoluteString(WTF.String(stringLiteral: "about:blank"))
        launchProcess(WebCore.Site(aboutBlank), .InitialProcess)
    }

    @cxx
    @implementation
    func mouseMoveWasHandledInFrame(_ frameID: WebCore.FrameIdentifier) {
        let internals = WebKit.WebPageProxy.Internals.fromPage(self)
        let previousFrameID = internals.lastFrameHandlingMouseMove
        internals.lastFrameHandlingMouseMove = WebKit.OptionalFrameIdentifier(frameID)
        guard let previous = previousFrameID.value, !contentsMatch(previous, frameID),
            WebKit.WebFrameProxy.webFrame(previousFrameID) != nil
        else {
            return
        }
        Messages.WebPage.sendMouseDidLeaveLocalRoot(
            sendTargetProcess(previousFrameID),
            sendTargetPageID(previousFrameID).toUInt64(),
            previous
        )
    }
}

// Members of WebPageProxy that update page state and tell the page client, or act for a process.
extension WebKit.WebPageProxy {
    @cxx
    @implementation
    func setAllowsLayoutViewportHeightExpansion(_ value: Bool) {
        let internals = WebKit.WebPageProxy.Internals.fromPage(self)
        guard internals.allowsLayoutViewportHeightExpansion != value else {
            return
        }
        internals.allowsLayoutViewportHeightExpansion = value
        pageClient()?.scheduleVisibleContentRectUpdate()
    }

    @cxx
    @implementation
    func effectivePageAppearanceMightHaveChanged() {
        let newAppearance = computeEffectivePageAppearance()
        let internals = WebKit.WebPageProxy.Internals.fromPage(self)
        guard internals.effectivePageAppearance != newAppearance else {
            return
        }
        pageClient()?.effectivePageAppearanceWillChange()
        internals.effectivePageAppearance = newAppearance
        pageClient()?.effectivePageAppearanceDidChange()
    }

    @cxx
    @implementation
    func sendPageLevelStorageAccessToProcess(_ process: WebKit.WebProcessProxy, _ pageID: WebCore.PageIdentifier) {
        for entry in m_domainsWithPageLevelStorageAccess {
            for resourceDomain in entry.value {
                Messages.WebPage.sendAddDomainWithPageLevelStorageAccess(process, pageID.toUInt64(), entry.key, resourceDomain)
            }
        }
    }

    @cxx
    @implementation
    func didDestroyNavigation(_ connection: IPC.Connection, _ navigationID: WebCore.NavigationIdentifier) {
        didDestroyNavigationShared(consuming: WebKit.WebProcessProxy.fromConnection(connection), navigationID)
    }

    @cxx
    @implementation
    func stopMakingViewBlankDueToLackOfRenderingUpdateIfNecessary() {
        guard m_madeViewBlankDueToLackOfRenderingUpdate else {
            return
        }
        assert(m_hasUpdatedRenderingAfterDidCommitLoad)
        let log = WebKit.LogChannel.Process().releaseLog
        log.log("\(releaseLogPrefix(), privacy: .public)stopMakingViewBlankDueToLackOfRenderingUpdateIfNecessary:")
        pageClient()?.makeViewBlank(false)
        m_madeViewBlankDueToLackOfRenderingUpdate = false
    }
}
