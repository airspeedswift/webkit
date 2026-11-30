// Copyright (C) 2012-2023 Apple Inc. All rights reserved.
// Copyright (C) 2026 Apple Inc. All rights reserved.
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

import CoreGraphics
import QuartzCore
import WebKit_Internal

private enum CommitDelayState: UInt8 {
    case pending
    case delayed
    case intentionallyDeferred
}

private struct PendingCommit: CustomStringConvertible {
    var transactionID: WebKit.TransactionID
    var pendingMessage: WebKit.PendingCommitMessage
    var delayState: CommitDelayState

    var description: Swift.String {
        "{ \(transactionID.objectValue().toUInt64()), pending(\(pendingMessage)), delay(\(delayState)) }"
    }
}

private struct ProcessState {
    let webPageID: WebCore.PageIdentifier?
    var pendingCommits: [PendingCommit] = []
    var nextLayerTreeTransactionID: WebKit.TransactionID
    var committedLayerTreeTransactionID: WebKit.TransactionID?
    var delayedCommits: UInt32 = 0

    init(webProcessIdentifier: WebCore.ProcessIdentifier, webPageID: WebCore.PageIdentifier? = nil) {
        self.webPageID = webPageID
        nextLayerTreeTransactionID = WebKit.TransactionID(WebKit.TransactionIdentifier(), webProcessIdentifier).next()
        pendingCommits.insert(
            .init(
                transactionID: nextLayerTreeTransactionID,
                pendingMessage: .NotifyPendingCommitLayerTree,
                delayState: .intentionallyDeferred
            ),
            at: 0
        )
        nextLayerTreeTransactionID = nextLayerTreeTransactionID.next()
    }

    func canSendDisplayDidRefresh(_ drawingArea: WebKit.RemoteLayerTreeDrawingAreaProxy) -> Bool {
        if pendingCommits.count >= 2 {
            return false
        }
        if pendingCommits.count == 1 {
            return drawingArea.allowMultipleCommitLayerTreePending() && pendingCommits[0].pendingMessage == .CommitLayerTree
                && delayedCommits >= 4
        }
        return true
    }

    var firstCommitIsIntentionallyDeferred: Bool {
        pendingCommits.first?.delayState == .intentionallyDeferred
    }

    /// Marks the newest commit delayed if it is still pending, and counts it.
    ///
    /// Returns whether it did.
    mutating func delayNewestCommitIfPending() -> Bool {
        guard pendingCommits[pendingCommits.count - 1].delayState == .pending else {
            return false
        }
        pendingCommits[pendingCommits.count - 1].delayState = .delayed
        delayedCommits &+= 1
        return true
    }

    /// Expects the next frame's commit first.
    mutating func beginNextCommit() {
        pendingCommits.insert(
            .init(transactionID: nextLayerTreeTransactionID, pendingMessage: .NotifyPendingCommitLayerTree, delayState: .pending),
            at: 0
        )
        nextLayerTreeTransactionID = nextLayerTreeTransactionID.next()
    }
}

private enum ProcessKey: Hashable {
    case webPageProxy
    case remotePage(UInt64)
}

@objc
@implementation
extension WKRemoteLayerTreeDrawingAreaState {
    @nonobjc
    fileprivate final var webPageProxyState: ProcessState
    @nonobjc
    fileprivate final var remotePageStates: [UInt64: ProcessState] = [:]
    @nonobjc
    fileprivate final var frameDurations = FrameDurations()

    init(webProcessIdentifier: UInt64) {
        webPageProxyState = ProcessState(webProcessIdentifier: WebCore.ProcessIdentifier(webProcessIdentifier))
        super.init()
    }

    @nonobjc
    fileprivate final subscript(key: ProcessKey) -> ProcessState {
        get {
            switch key {
            case .webPageProxy:
                webPageProxyState
            case .remotePage(let identifier):
                // swift-format-ignore: NeverForceUnwrap
                remotePageStates[identifier]!
            }
        }
        set {
            switch key {
            case .webPageProxy:
                webPageProxyState = newValue
            case .remotePage(let identifier):
                remotePageStates[identifier] = newValue
            }
        }
    }

    /// Changes a process's state in place.
    ///
    /// The subscript's get and set would copy it, and its pending commits as soon as they change, which the display
    /// refresh and each commit do.
    @nonobjc
    @inline(always)
    fileprivate final func modifyState<Result>(_ key: ProcessKey, _ body: (inout ProcessState) -> Result) -> Result {
        switch key {
        case .webPageProxy:
            return body(&webPageProxyState)
        case .remotePage(let identifier):
            // swift-format-ignore: NeverForceUnwrap
            return body(&remotePageStates[identifier]!)
        }
    }

    /// Reads a process's state without copying it, as the subscript's get does.
    @nonobjc
    @inline(always)
    fileprivate final func readState<Result, Failure>(
        _ key: ProcessKey,
        _ body: (borrowing ProcessState) throws(Failure) -> Result
    ) throws(Failure) -> Result {
        switch key {
        case .webPageProxy:
            return try body(webPageProxyState)
        case .remotePage(let identifier):
            // swift-format-ignore: NeverForceUnwrap
            return try body(remotePageStates[identifier]!)
        }
    }

    @nonobjc
    fileprivate final var allProcessKeys: [ProcessKey] {
        [.webPageProxy] + remotePageStates.keys.sorted().map { .remotePage($0) }
    }
}

private let slowFrameIndicatorWidth = 180
private let slowFrameIndicatorHeight = 40

/// The durations of the most recent frames, oldest first, as many as the slow frame indicator is wide.
private struct FrameDurations: RandomAccessCollection {
    private var durations: [Double] = []
    private var oldest = 0

    var startIndex: Int { 0 }
    var endIndex: Int { durations.count }

    subscript(position: Int) -> Double {
        durations[(oldest + position) % durations.count]
    }

    /// Adds a frame's duration, dropping the oldest once there are as many as the indicator is wide.
    mutating func append(_ duration: Double) {
        guard durations.count == slowFrameIndicatorWidth else {
            durations.append(duration)
            return
        }
        durations[oldest] = duration
        oldest = oldest == slowFrameIndicatorWidth - 1 ? 0 : oldest + 1
    }
}

extension WebKit.RemoteLayerTreeDrawingAreaProxy {
    // MARK: Process states

    // A remote page key is made only for a state that exists: this finds one, and the testing SPI's caller passes the
    // identifier of a connection that has one.
    private func processKey(for connection: IPC.Connection) -> ProcessKey {
        processKey(for: connection, in: state())
    }

    private func processKey(for connection: IPC.Connection, in state: WKRemoteLayerTreeDrawingAreaState) -> ProcessKey {
        if state.remotePageStates.isEmpty {
            precondition(isWebProcessConnection(connection))
            return .webPageProxy
        }
        return processKey(for: connection, amongRemotePagesOf: state)
    }

    // The key for the identifier of a remote page's process, or 0 for the page's own, which C++ finds from the connection
    // (remotePageProcessIdentifier()) so that Swift does not take a reference to the connection.
    private func processKey(forRemotePage identifier: UInt64) -> ProcessKey {
        identifier == 0 ? .webPageProxy : .remotePage(identifier)
    }

    // Kept out of line so that a page with no remote pages takes no reference to a process or the connection.
    @inline(never)
    private func processKey(for connection: IPC.Connection, amongRemotePagesOf state: WKRemoteLayerTreeDrawingAreaState) -> ProcessKey {
        for identifier in state.remotePageStates.keys {
            if let webProcess = WebKit.WebProcessProxy.processForIdentifier(WebCore.ProcessIdentifier(identifier)).get(),
                webProcess.hasConnection(connection)
            {
                return .remotePage(identifier)
            }
        }
        precondition(isWebProcessConnection(connection))
        return .webPageProxy
    }

    @cxx
    @implementation
    func addRemotePageProcessState(_ processIdentifier: WebCore.ProcessIdentifier, _ webPageID: WebCore.PageIdentifier) {
        let key = processIdentifier.toUInt64()
        if state().remotePageStates[key] == nil {
            state().remotePageStates[key] = ProcessState(webProcessIdentifier: processIdentifier, webPageID: webPageID)
        }
    }

    @cxx
    @implementation
    func removeRemotePageProcessState(_ processIdentifier: WebCore.ProcessIdentifier) {
        assert(state().remotePageStates[processIdentifier.toUInt64()] != nil)
        state().remotePageStates[processIdentifier.toUInt64()] = nil
    }

    @cxx
    @implementation
    func addRemotePageDrawingAreaProxy(_ proxy: WebKit.RemotePageDrawingAreaProxy) {
        addRemotePageProcessState(proxy.process().coreProcessIdentifier(), proxy.webPageID())
    }

    @cxx
    @implementation
    func removeRemotePageDrawingAreaProxy(_ proxy: WebKit.RemotePageDrawingAreaProxy) {
        let process = proxy.process()
        removeRemotePageProcessState(process.coreProcessIdentifier())

        // The process may outlive its part in this page.
        remoteLayerTreeHostIfExists()?.removeDisplayOnlyImagesForProcess(process.coreProcessIdentifier())

        if process.hasConnection() {
            // Keep the connection alive across the call.
            let connection = process.connection()
            flushOutstandingPresentationUpdateCallbacks(connection)
        }
    }

    @cxx
    @implementation
    func remotePageProcessIdentifiers() -> WebKit.ProcessIdentifierVector {
        let state = state()
        var identifiers = WebKit.ProcessIdentifierVector()
        identifiers.reserveCapacity(state.remotePageStates.count)
        for identifier in state.remotePageStates.keys {
            identifiers.append(consuming: WebCore.ProcessIdentifier(identifier))
        }
        return identifiers
    }

    @cxx
    @implementation
    func nextMainFrameLayerTreeTransactionID() -> WebKit.TransactionID {
        let state = state().webPageProxyState
        if let first = state.pendingCommits.first, first.pendingMessage == .NotifyPendingCommitLayerTree {
            return first.transactionID
        }
        return state.nextLayerTreeTransactionID
    }

    @cxx
    @implementation
    func lastCommittedMainFrameLayerTreeTransactionID() -> WebKit.TransactionID {
        state().webPageProxyState.committedLayerTreeTransactionID
            ?? WebKit.TransactionID(WebKit.TransactionIdentifier(), webProcessProxy().coreProcessIdentifier())
    }

    @cxx
    @implementation
    func allowMultipleCommitLayerTreePending() -> Bool {
        guard let page = page() else {
            return false
        }
        return page.preferences().allowMultipleCommitLayerTreePending()
    }

    private func isFromPreviousWebPage(_ state: ProcessState, _ webPageID: WebCore.PageIdentifier, messageName: Swift.String) -> Bool {
        guard let currentWebPageID = state.webPageID, currentWebPageID.toUInt64() != webPageID.toUInt64() else {
            return false
        }
        WebKit.LogChannel.RemoteLayerTree().releaseLog
            .log(
                "RemoteLayerTreeDrawingAreaProxy(\(self.drawingAreaIdentifier().toUInt64()))::\(messageName, privacy: .public): ignoring message from previous WebPage \(webPageID.toUInt64()) (current WebPage \(currentWebPageID.toUInt64()))"
            )
        return true
    }

    // MARK: Commit messages

    @cxx
    @implementation
    func notifyPendingCommitLayerTree(
        _ connection: IPC.Connection,
        _ transactionID: WebKit.OptionalTransactionID,
        _ webPageID: WebCore.PageIdentifier
    ) {
        dispatchMessage(on: connection) { () throws(InvalidMessage) in
            let key = processKey(for: connection)
            var state = state()[key]
            WebKit.LogChannel.RemoteLayerTree().debugLog
                .log(
                    "RemoteLayerTreeDrawingAreaProxy::notifyPendingCommitLayerTree \(Swift.String(describing: transactionID.value)) old state: \(state.pendingCommits)"
                )
            if isFromPreviousWebPage(state, webPageID, messageName: "notifyPendingCommitLayerTree") {
                return
            }

            if let transactionID = transactionID.value {
                if state.pendingCommits.isEmpty {
                    // The very first commit is initiated by WebContent, all others get
                    // started in response to displayDidRefresh.
                    try messageCheck {
                        state.nextLayerTreeTransactionID.objectValue().toUInt64() == WebKit.TransactionIdentifier().next().toUInt64()
                    }
                    try messageCheck { state.nextLayerTreeTransactionID.isEqual(transactionID) }
                    state.pendingCommits.insert(
                        .init(transactionID: transactionID, pendingMessage: .NotifyFlushingLayerTree, delayState: .pending),
                        at: 0
                    )
                    state.nextLayerTreeTransactionID = transactionID.next()
                } else {
                    try messageCheck {
                        state.pendingCommits[0].pendingMessage == .NotifyPendingCommitLayerTree
                            && state.pendingCommits[0].transactionID.isEqual(transactionID)
                    }
                    state.pendingCommits[0].pendingMessage = .NotifyFlushingLayerTree
                }
                self.state()[key] = state
                return
            }

            // This frame is still pending, it'll be sent when the WebProcess decides it's ready.
            // Use the IntentionallyDeferred state so that we don't think that it's late
            // when displayDidRefresh arrives.
            try messageCheck { !state.pendingCommits.isEmpty && state.pendingCommits[0].pendingMessage == .NotifyPendingCommitLayerTree }
            state.pendingCommits[0].delayState = .intentionallyDeferred
            self.state()[key] = state

            maybePauseDisplayRefreshCallbacks()

            #if ENABLE_ASYNC_SCROLLING
            if let page = page(), let scrollingCoordinatorProxy = page.scrollingCoordinatorProxy() {
                scrollingCoordinatorProxy.applyScrollingTreeLayerPositionsAfterCommit()
                scrollingCoordinatorProxy.flushMainThreadTransactionIfNeeded()
            }
            #endif
        }
    }

    @cxx
    @implementation
    func notifyFlushingLayerTree(_ connection: IPC.Connection, _ transactionID: WebKit.TransactionID, _ webPageID: WebCore.PageIdentifier) {
        dispatchMessage(on: connection) { () throws(InvalidMessage) in
            let key = processKey(for: connection)
            var state = state()[key]
            WebKit.LogChannel.RemoteLayerTree().debugLog
                .log(
                    "RemoteLayerTreeDrawingAreaProxy::notifyFlushingLayerTree \(transactionID.objectValue().toUInt64()) old state: \(state.pendingCommits)"
                )
            if isFromPreviousWebPage(state, webPageID, messageName: "notifyFlushingLayerTree") {
                return
            }

            try messageCheck {
                !state.pendingCommits.isEmpty
                    && state.pendingCommits[0].pendingMessage == .NotifyFlushingLayerTree
                    && state.pendingCommits[0].transactionID.isEqual(transactionID)
            }
            state.pendingCommits[0].pendingMessage = .CommitLayerTree
            self.state()[key] = state

            if state.canSendDisplayDidRefresh(self) && state.pendingCommits[0].delayState == .delayed {
                WebKit.LogChannel.RemoteLayerTree().debugLog
                    .log("RemoteLayerTreeDrawingAreaProxy::notifyFlushingLayerTree - sending missed didRefreshDisplay")
                didRefreshDisplay(connection)
            }
        }
    }

    @cxx
    @implementation
    func validateCommitLayerTree(
        _ connection: IPC.Connection,
        _ webPageID: WebCore.PageIdentifier,
        _ transactionID: WebKit.TransactionID,
        _ hasMainFrameData: Bool
    ) -> Bool {
        var accepted = false
        dispatchMessage(on: connection) { () throws(InvalidMessage) in
            accepted = try checkCommitLayerTree(connection, webPageID, transactionID, hasMainFrameData)
        }
        return accepted
    }

    /// The part of commitLayerTree() after its walk of the transactions' backing stores: takes the commit off the
    /// pending ones and applies the bundle's page state. `page` is the drawing area's page, which commitLayerTree holds.
    @cxx
    @implementation
    func takeCommitAndApplyPageState(
        _ page: WebKit.WebPageProxy?,
        _ connection: IPC.Connection,
        _ transactionID: WebKit.TransactionID,
        _ editorState: WebKit.OptionalEditorState,
        _ mainFrameData: WebKit.OptionalMainFrameData,
        _ pageData: WebKit.PageData
    ) -> WebKit.CommitLayerTreeDisposition {
        let completedCommitWasDelayed = takeCompletedCommit(connection, transactionID)
        guard let page else {
            return .Dropped
        }
        commitBundlePageState(page, connection, editorState, mainFrameData, pageData, transactionID)
        return completedCommitWasDelayed ? .Delayed : .NotDelayed
    }

    // Returns false for a commit from a previous web page, which is dropped without marking the message invalid. Inlined into
    // its one caller, whose references to the drawing area and the connection it then shares.
    @inline(always)
    private func checkCommitLayerTree(
        _ connection: IPC.Connection,
        _ webPageID: WebCore.PageIdentifier,
        _ transactionID: WebKit.TransactionID,
        _ hasMainFrameData: Bool
    ) throws(InvalidMessage) -> Bool {
        let isCurrentWebPage = try state()
            .readState(processKey(for: connection)) { (state: borrowing ProcessState) throws(InvalidMessage) in
                #if !LOG_DISABLED
                let pendingCommits = state.pendingCommits
                WebKit.LogChannel.RemoteLayerTree().debugLog
                    .log("RemoteLayerTreeDrawingAreaProxy::commitLayerTree old state: \(pendingCommits)")
                #endif
                if isFromPreviousWebPage(state, webPageID, messageName: "commitLayerTree") {
                    return false
                }
                try messageCheck { !state.pendingCommits.isEmpty }
                try messageCheck { state.pendingCommits.last?.pendingMessage == .CommitLayerTree }
                try messageCheck { state.pendingCommits.last?.transactionID.isEqual(transactionID) == true }
                try messageCheck { state.committedLayerTreeTransactionID.map { transactionID.isEqual($0.next()) } ?? true }
                return true
            }
        guard isCurrentWebPage else {
            return false
        }

        if hasMainFrameData {
            try messageCheck { isWebProcessConnection(connection) }
        }
        return true
    }

    // Inlined into takeCommitAndApplyPageState(), whose references to the drawing area and the connection it then shares.
    @inline(always)
    private func takeCompletedCommit(_ connection: IPC.Connection, _ transactionID: WebKit.TransactionID) -> Bool {
        let state = state()
        return state.modifyState(processKey(for: connection, in: state)) { state in
            state.committedLayerTreeTransactionID = transactionID
            return state.pendingCommits.removeLast().delayState == .delayed
        }
    }

    // Only finishCommitLayerTree() calls this. A call through a C++ declaration would count references to the drawing area
    // and the connection again; inlined, it shares its caller's.
    @inline(always)
    private func didCompleteCommit(_ connection: IPC.Connection, _ completedCommitWasDelayed: Bool, _ frameDuration: Double?) {
        let state = state()
        if let frameDuration {
            state.frameDurations.append(frameDuration)
        }

        let key = processKey(for: connection, in: state)
        if completedCommitWasDelayed && state.readState(key, { $0.canSendDisplayDidRefresh(self) }) {
            WebKit.LogChannel.RemoteLayerTree().debugLog
                .log("RemoteLayerTreeDrawingAreaProxy::commitLayerTree - sending missed didRefreshDisplay")
            didRefreshDisplay(connection)
        } else if state.readState(key, { $0.pendingCommits.isEmpty }) {
            WebKit.LogChannel.RemoteLayerTree().debugLog
                .log("RemoteLayerTreeDrawingAreaProxy::commitLayerTree all pending commits received, waiting for display did refresh")
        }
        if !completedCommitWasDelayed {
            state.modifyState(key) { state in
                if state.delayedCommits != 0 {
                    state.delayedCommits -= 1
                }
            }
        }
    }

    // MARK: Display refresh

    @cxx
    @implementation
    func maybePauseDisplayRefreshCallbacks() -> Bool {
        let state = state()
        guard state.webPageProxyState.firstCommitIsIntentionallyDeferred,
            state.remotePageStates.values.allSatisfy(\.firstCommitIsIntentionallyDeferred)
        else {
            return false
        }
        pauseDisplayRefreshCallbacks()
        return true
    }

    // Whether to send DisplayDidRefresh to the process, once its commit state and the scrolling tree are ready for it.
    // `page` is the drawing area's page, which the caller has looked up and holds.
    private func prepareDisplayDidRefresh(_ key: ProcessKey, _ page: WebKit.WebPageProxy?) -> Bool {
        let canSend = state()
            .modifyState(key) { state in
                if !state.canSendDisplayDidRefresh(self) {
                    assert(!state.pendingCommits.isEmpty)
                    if state.delayNewestCommitIfPending() {
                        WebKit.LogChannel.RemoteLayerTree().debugLog
                            .log("RemoteLayerTreeDrawingAreaProxy::didRefreshDisplay still waiting on commit, marked as delayed")
                    }
                    return false
                }
                state.beginNextCommit()
                let pendingCommits = state.pendingCommits
                WebKit.LogChannel.RemoteLayerTree().debugLog
                    .log("RemoteLayerTreeDrawingAreaProxy::didRefreshDisplay new state \(pendingCommits)")
                return true
            }
        guard canSend else {
            return false
        }

        if key == .webPageProxy, let page, let scrollingCoordinatorProxy = page.scrollingCoordinatorProxy() {
            scrollingCoordinatorProxy.sendScrollingTreeNodeUpdate()
        }
        return true
    }

    private func didRefreshDisplay(_ key: ProcessKey, _ connection: IPC.Connection, _ page: WebKit.WebPageProxy?) -> IPC.Error {
        prepareDisplayDidRefresh(key, page) ? sendDisplayDidRefresh(connection) : .NoError
    }

    private func didRefreshDisplay(_ connection: IPC.Connection?) {
        guard let page = page(), page.hasRunningProcess() else {
            return
        }

        if let connection {
            _ = didRefreshDisplay(processKey(for: connection), connection, page)
        } else {
            // The page's process first, then the remote pages' in identifier order, as allProcessKeys gives them, with no
            // array for the page's process. The processes send through C++, so that Swift takes no reference to their
            // connections.
            let webProcess = webProcessProxy()
            if webProcess.hasConnection(), prepareDisplayDidRefresh(.webPageProxy, page) {
                _ = sendDisplayDidRefreshToProcess(webProcess)
            }
            if !state().remotePageStates.isEmpty {
                for identifier in state().remotePageStates.keys.sorted() {
                    guard let process = WebKit.WebProcessProxy.processForIdentifier(WebCore.ProcessIdentifier(identifier)).get() else {
                        continue
                    }
                    if process.hasConnection(), prepareDisplayDidRefresh(.remotePage(identifier), page) {
                        _ = sendDisplayDidRefreshToProcess(process)
                    }
                }
            }
        }

        if maybePauseDisplayRefreshCallbacks() {
            return
        }

        page.didUpdateActivityState()
    }

    @cxx
    @implementation
    func didRefreshDisplay() {
        didRefreshDisplay(nil)
    }

    private static let activityStateUpdateTimeout: Double = {
        if let value = UserDefaults.standard.object(forKey: "WebKitOverrideActivityStateUpdateTimeout") as? NSNumber {
            return value.doubleValue
        }
        return 0.25
    }()

    @cxx
    @implementation
    func waitForDidUpdateActivityState(_ activityStateChangeID: WebKit.ActivityStateChangeID) {
        assert(activityStateChangeID != WebKit.ActivityStateChangeAsynchronous)

        guard webProcessProxy().hasConnection(), activityStateChangeID != WebKit.ActivityStateChangeAsynchronous else {
            return
        }

        let connection = webProcessProxy().connection()
        let startTime = WTF.MonotonicTime.now()

        while true {
            let error: IPC.Error
            if let first = state().webPageProxyState.pendingCommits.first {
                // Only the most recent outstanding frame can be in NotifyPendingCommitLayerTree state
                let remaining =
                    Self.activityStateUpdateTimeout
                    - (WTF.MonotonicTime.now().secondsSinceEpoch().value() - startTime.secondsSinceEpoch().value())
                error = waitForPendingCommitMessage(connection, first.pendingMessage, WTF.Seconds(remaining))
            } else {
                error = didRefreshDisplay(.webPageProxy, connection, page())
            }

            if error != .NoError || activityStateChangeID <= m_activityStateChangeID {
                return
            }
        }
    }

    // MARK: Slow frame indicator

    @cxx
    @implementation
    func drawSlowFrameIndicator(_ context: CGContext?) {
        guard let context else {
            return
        }
        context.clear(CGRect(x: 0, y: 0, width: slowFrameIndicatorWidth, height: slowFrameIndicatorHeight))

        let frameInterval = 1.0 / (displayNominalFramesPerSecond().value.map { Double($0) } ?? Double(WebCore.FullSpeedFramesPerSecond))
        let frameDurations = state().frameDurations
        for (offset, duration) in frameDurations.enumerated() {
            let frameIntervals = Float(duration / frameInterval)
            let isSlow = frameIntervals > 1.0
            let height = min(slowFrameIndicatorHeight, Int((frameIntervals * 10).rounded()))

            context.setFillColor(
                isSlow ? CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1) : CGColor(srgbRed: 0, green: 1, blue: 0, alpha: 0.5)
            )
            context.fill(
                CGRect(
                    x: slowFrameIndicatorWidth - frameDurations.count + offset,
                    y: slowFrameIndicatorHeight - height,
                    width: 1,
                    height: height
                )
            )
        }
    }

    // MARK: Testing

    @cxx
    @implementation
    func committedLayerTreeTransactionIDOfProcessForTesting(_ remotePageProcessIdentifier: UInt64) -> WebKit.OptionalTransactionID {
        let key = processKey(forRemotePage: remotePageProcessIdentifier)
        guard let transactionID = state().readState(key, { state in state.committedLayerTreeTransactionID }) else {
            return .init()
        }
        return .init(transactionID)
    }

    @cxx
    @implementation
    func primePendingCommitForTesting(_ remotePageProcessIdentifier: UInt64, _ transactionID: WebKit.TransactionID) {
        state()
            .modifyState(processKey(forRemotePage: remotePageProcessIdentifier)) { state in
                state.pendingCommits.removeAll(keepingCapacity: true)
                state.pendingCommits.append(.init(transactionID: transactionID, pendingMessage: .CommitLayerTree, delayState: .pending))
                if state.nextLayerTreeTransactionID.objectValue().toUInt64() <= transactionID.objectValue().toUInt64() {
                    state.nextLayerTreeTransactionID = transactionID.next()
                }
            }
    }

    @cxx
    @implementation
    func commitStateForTestingAsText() -> WTF.String {
        var text = ""
        for key in state().allProcessKeys {
            let processIdentifier: UInt64
            switch key {
            case .webPageProxy:
                processIdentifier = webProcessProxy().coreProcessIdentifier().toUInt64()
            case .remotePage(let identifier):
                guard WebKit.WebProcessProxy.processForIdentifier(WebCore.ProcessIdentifier(identifier)).get() != nil else {
                    continue
                }
                processIdentifier = identifier
            }
            let state = state()[key]
            let committed = state.committedLayerTreeTransactionID.map { "\($0.objectValue().toUInt64())" } ?? "none"
            let pending = state.pendingCommits.map {
                "\($0.transactionID.objectValue().toUInt64()):\($0.pendingMessage.rawValue):\($0.delayState.rawValue)"
            }
            text +=
                "process \(processIdentifier) committed=\(committed) next=\(state.nextLayerTreeTransactionID.objectValue().toUInt64()) delayed=\(state.delayedCommits) pending=[\(pending.joined(separator: ","))]\n"
        }
        text +=
            "nonEmptyTransactions=\(m_countOfTransactionsWithNonEmptyLayerChanges) frameDurations=\(state().frameDurations.count) hasDetachedRootLayer=\(m_hasDetachedRootLayer ? 1 : 0)\n"
        return WTF.String(text)
    }

    /// Calls `body` with the page's own web process and then with each live remote page process, as C++'s
    /// `forEachProcess` does.
    func forEachProcess(_ body: (WebKit.WebProcessProxy) -> Void) {
        body(webProcessProxy())
        for identifier in Array(remotePageProcessIdentifiers()) {
            if let webProcess = WebKit.WebProcessProxy.processForIdentifier(identifier).get() {
                body(webProcess)
            }
        }
    }

    @cxx
    @implementation
    func processesForTesting() -> WebKit.WebProcessProxyVector {
        var processes = WebKit.WebProcessProxyVector()
        processes.append(consuming: .init(webProcessProxy()))
        var identifiers = Array(remotePageProcessIdentifiers())
        identifiers.sort { $0.toUInt64() < $1.toUInt64() }
        for identifier in identifiers {
            if let process = WebKit.WebProcessProxy.processForIdentifier(identifier).get() {
                processes.append(consuming: .init(process))
            }
        }
        return processes
    }
}

private let indicatorInset: Float = 10

private func cgPoint(_ point: WebCore.FloatPoint) -> CGPoint {
    CGPoint(x: CGFloat(point.x()), y: CGFloat(point.y()))
}

extension WebKit.RemoteLayerTreeDrawingAreaProxy {
    // MARK: Commit

    /// Runs `body` with the layer and scrolling trees locked for a commit, on the main thread.
    private func withLayerAndScrollingTreesLockedForCommit<Result>(
        _ scrollingCoordinatorProxy: WebKit.RemoteScrollingCoordinatorProxy,
        _ body: () -> Result
    ) -> Result {
        unsafe scrollingCoordinatorProxy.willCommitLayerAndScrollingTrees() // U5(commit locks): taken here, released by the defer below
        defer {
            unsafe scrollingCoordinatorProxy.didCommitLayerAndScrollingTrees() // U5(commit locks): taken above in this function
        }
        return body()
    }

    @cxx
    @implementation
    func configureDebugIndicatorLayers() {
        guard let tileMapHostLayer = m_tileMapHostLayer.get(), let exposedRectIndicatorLayer = m_exposedRectIndicatorLayer.get()
        else {
            preconditionFailure("initializeDebugIndicator() creates both layers first")
        }
        let actionDisablingDelegate = WebActionDisablingCALayerDelegate.shared()

        tileMapHostLayer.name = "Tile map host"
        tileMapHostLayer.delegate = actionDisablingDelegate
        tileMapHostLayer.anchorPoint = .zero
        tileMapHostLayer.opacity = 0.8
        tileMapHostLayer.masksToBounds = true
        tileMapHostLayer.borderWidth = 2
        tileMapHostLayer.backgroundColor = CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.6)
        tileMapHostLayer.borderColor = CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1)

        exposedRectIndicatorLayer.delegate = actionDisablingDelegate
        exposedRectIndicatorLayer.anchorPoint = .zero
        exposedRectIndicatorLayer.borderColor = CGColor(srgbRed: 0, green: 1, blue: 0, alpha: 1)
    }

    private static let kSlowFrameIndicatorWidth: CGFloat = 180
    private static let kSlowFrameIndicatorHeight: CGFloat = 40

    @cxx
    @implementation
    func configureSlowFrameIndicatorLayer() {
        guard let slowFrameIndicatorLayer = m_slowFrameIndicatorLayer.get() else {
            preconditionFailure("initializeSlowFrameIndicator() creates the layer first")
        }

        slowFrameIndicatorLayer.name = "Slow frame indicator"
        slowFrameIndicatorLayer.delegate = WebActionDisablingCALayerDelegate.shared()
        slowFrameIndicatorLayer.anchorPoint = .zero
        slowFrameIndicatorLayer.position = cgPoint(indicatorLocation())
        slowFrameIndicatorLayer.bounds = CGRect(x: 0, y: 0, width: Self.kSlowFrameIndicatorWidth, height: Self.kSlowFrameIndicatorHeight)
        slowFrameIndicatorLayer.backgroundColor = CGColor(gray: 0, alpha: 0.1)
    }

    // Inlined into its one caller, whose references to the drawing area, the connection and the transaction it then shares.
    @inline(always)
    @MainActor
    private func commitMainLayerTree(
        _ page: WebKit.WebPageProxy,
        _ connection: IPC.Connection,
        _ layerTreeTransaction: borrowing WebKit.RemoteLayerTreeTransaction,
        _ mainFrameData: WebKit.OptionalMainFrameData
    ) {
        if layerTreeTransaction.hasAnyLayerChanges() {
            m_countOfTransactionsWithNonEmptyLayerChanges += 1
        }

        guard let remoteLayerTreeHost = remoteLayerTreeHostIfExists(),
            remoteLayerTreeHost.updateLayerTree(connection, layerTreeTransaction, mainFrameData, 1)
        else {
            return
        }

        if m_replyForUnhidingContent.asOptional().hasValue {
            remoteLayerTreeHost.detachRootLayer()
            return
        }

        if m_hasDetachedRootLayer {
            WebKit.LogChannel.RemoteLayerTree().releaseLog
                .log("RemoteLayerTreeDrawingAreaProxy(\(self.drawingAreaIdentifier().toUInt64())) Unhiding layer tree")
        }
        page.setRemoteLayerTreeRootNode(remoteLayerTreeHost.rootNode().get())
        m_hasDetachedRootLayer = false
    }

    @MainActor
    private func commitDebugIndicatorLayerTree(
        _ connection: IPC.Connection,
        _ layerTreeTransaction: borrowing WebKit.RemoteLayerTreeTransaction,
        _ mainFrameData: WebKit.OptionalMainFrameData
    ) {
        guard let debugIndicatorLayerTreeHost = debugIndicatorLayerTreeHost(),
            let scrollingCoordinatorProxy = page()?.scrollingCoordinatorProxy()
        else {
            return
        }

        let scale = indicatorScale(layerTreeTransaction.contentsSize())
        let rootLayerChanged = withLayerAndScrollingTreesLockedForCommit(scrollingCoordinatorProxy) {
            debugIndicatorLayerTreeHost.updateLayerTree(connection, layerTreeTransaction, mainFrameData, scale)
        }
        #if WTF_PLATFORM_MAC
        let scrollPosition = layerTreeTransaction.scrollPosition()
        #else
        let scrollPosition = WebCore.IntPoint()
        #endif
        updateDebugIndicator(layerTreeTransaction.contentsSize(), rootLayerChanged, scale, scrollPosition)
        debugIndicatorLayerTreeHost.rootLayer().get()?.name = "Indicator host root"
    }

    @cxx
    @implementation
    @MainActor
    func remotePageProcessDidTerminate(_ processIdentifier: WebCore.ProcessIdentifier) {
        guard let remoteLayerTreeHost = remoteLayerTreeHostIfExists() else {
            return
        }

        remoteLayerTreeHost.removeDisplayOnlyImagesForProcess(processIdentifier)

        if let scrollingCoordinator = page()?.scrollingCoordinatorProxy() {
            withLayerAndScrollingTreesLockedForCommit(scrollingCoordinator) {
                #if ENABLE_THREADED_ANIMATIONS
                scrollingCoordinator.removeTimelines(processIdentifier)
                #endif
                remoteLayerTreeHost.remotePageProcessDidTerminate(processIdentifier)
            }
        }
    }

    // MARK: Sizing

    @cxx
    @implementation
    func sizeDidChange() {
        guard let page = page(), page.hasRunningProcess() else {
            return
        }
        page.scrollingCoordinatorProxy()?.viewSizeDidChange()

        if m_isWaitingForDidUpdateGeometry {
            return
        }
        sendUpdateGeometry()
    }

    @cxx
    @implementation
    func didUpdateGeometry() {
        assert(m_isWaitingForDidUpdateGeometry)

        m_isWaitingForDidUpdateGeometry = false

        guard let page = page() else {
            return
        }

        let minimumSizeForAutoLayout = page.minimumSizeForAutoLayout()
        let sizeToContentAutoSizeMaximumSize = page.sizeToContentAutoSizeMaximumSize()

        // If the WKView was resized while we were waiting for a DidUpdateGeometry reply from the web process,
        // we need to resend the new size here.
        if !(m_lastSentSize == size())
            || !(m_lastSentMinimumSizeForAutoLayout == minimumSizeForAutoLayout)
            || !(m_lastSentSizeToContentAutoSizeMaximumSize == sizeToContentAutoSizeMaximumSize)
        {
            sendUpdateGeometry()
        }
    }

    @cxx
    @implementation
    func minimumSizeForAutoLayoutDidChange() {
        guard let page = page(), page.hasRunningProcess() else {
            return
        }

        if m_isWaitingForDidUpdateGeometry {
            return
        }

        sendUpdateGeometry()
    }

    @cxx
    @implementation
    func sizeToContentAutoSizeMaximumSizeDidChange() {
        guard let page = page(), page.hasRunningProcess() else {
            return
        }

        if m_isWaitingForDidUpdateGeometry {
            return
        }

        sendUpdateGeometry()
    }

    @cxx
    @implementation
    func viewWillStartLiveResize() {
        page()?.scrollingCoordinatorProxy()?.viewWillStartLiveResize()
    }

    @cxx
    @implementation
    func viewWillEndLiveResize() {
        page()?.scrollingCoordinatorProxy()?.viewWillEndLiveResize()
    }

    // MARK: Content visibility

    @cxx
    @implementation
    @MainActor
    func hideContentUntilAnyUpdate() {
        guard let remoteLayerTreeHost = remoteLayerTreeHostIfExists() else {
            return
        }
        WebKit.LogChannel.RemoteLayerTree().releaseLog
            .log("RemoteLayerTreeDrawingAreaProxy(\(self.drawingAreaIdentifier().toUInt64()))::hideContentUntilAnyUpdate")
        remoteLayerTreeHost.detachRootLayer()
        m_hasDetachedRootLayer = true
    }

    @cxx
    @implementation
    func hasVisibleContent() -> Bool {
        remoteLayerTreeHost().rootLayer().get() != nil
    }

    // MARK: Debug indicators

    @cxx
    @implementation
    func updateDebugIndicatorPosition() {
        m_slowFrameIndicatorLayer.get()?.position = cgPoint(indicatorLocation())

        guard let tileMapHostLayer = m_tileMapHostLayer.get() else {
            return
        }

        tileMapHostLayer.position = cgPoint(indicatorLocation())
    }

    @cxx
    @implementation
    func indicatorScale(_ contentsSize: WebCore.IntSize) -> Float {
        // Pick a good scale.
        guard let page = page() else {
            return 1
        }

        let viewSize = page.viewSize()

        var scale: Float = 1
        if !contentsSize.isEmpty() {
            let widthScale = min((Float(viewSize.width()) - 2 * indicatorInset) / Float(contentsSize.width()), 0.05)
            scale = min(widthScale, (Float(viewSize.height()) - 2 * indicatorInset) / Float(contentsSize.height()))
        }

        return scale
    }

    @cxx
    @implementation
    func updateDebugIndicator() {
        // FIXME: we should also update live information during scale.
        updateDebugIndicatorPosition()
    }

    @cxx
    @implementation
    func updateDebugIndicator(
        _ contentsSize: WebCore.IntSize,
        _ rootLayerChanged: Bool,
        _ scale: Float,
        _ scrollPosition: WebCore.IntPoint
    ) {
        // The tile map host and exposed rect layers are made with the debug indicator's layer tree host.
        guard let tileMapHostLayer = m_tileMapHostLayer.get(), let exposedRectIndicatorLayer = m_exposedRectIndicatorLayer.get()
        else {
            return
        }

        // Make sure we're the last sublayer.
        let rootLayer = remoteLayerTreeHost().rootLayer().get()
        tileMapHostLayer.removeFromSuperlayer()
        rootLayer?.addSublayer(tileMapHostLayer)

        tileMapHostLayer.bounds = CGRect(x: 0, y: 0, width: CGFloat(contentsSize.width()), height: CGFloat(contentsSize.height()))
        tileMapHostLayer.position = cgPoint(indicatorLocation())
        tileMapHostLayer.transform = CATransform3DMakeScale(CGFloat(scale), CGFloat(scale), 1)

        if rootLayerChanged {
            tileMapHostLayer.sublayers = []
            if let debugIndicatorRootLayer = debugIndicatorLayerTreeHost()?.rootLayer().get() {
                tileMapHostLayer.addSublayer(debugIndicatorRootLayer)
            }
            tileMapHostLayer.addSublayer(exposedRectIndicatorLayer)
        }

        let indicatorBorderWidth: Float = 1
        let counterScaledBorder = indicatorBorderWidth / scale

        exposedRectIndicatorLayer.borderWidth = CGFloat(counterScaledBorder)

        guard let page = page() else {
            return
        }

        #if WTF_PLATFORM_IOS_FAMILY
        let scaledExposedRect = page.exposedContentRect()
        #else
        var scaledExposedRect = Optional(fromCxx: page.viewExposedRect()) ?? WebCore.FloatRect()
        let counterScale = Float(1 / page.pageScaleFactor())
        scaledExposedRect.scale(counterScale)
        #endif
        exposedRectIndicatorLayer.position = cgPoint(scaledExposedRect.location())
        exposedRectIndicatorLayer.bounds = CGRect(
            x: 0,
            y: 0,
            width: CGFloat(scaledExposedRect.width()),
            height: CGFloat(scaledExposedRect.height())
        )
    }

    @cxx
    @implementation
    func updateSlowFrameIndicator() {
        guard let slowFrameIndicatorLayer = m_slowFrameIndicatorLayer.get() else {
            return
        }

        // Make sure we're the last sublayer.
        slowFrameIndicatorLayer.removeFromSuperlayer()
        remoteLayerTreeHost().rootLayer().get()?.addSublayer(slowFrameIndicatorLayer)

        slowFrameIndicatorLayer.setNeedsDisplay()
    }

    // MARK: Display-only images

    @cxx
    @implementation
    func releaseDisplayOnlyImage(_ image: WebKit.RemoteSnapshotIdentifier) {
        remoteLayerTreeHostIfExists()?.releaseDisplayOnlyImage(image)
    }

    @cxx
    @implementation
    func startDisplayOnlyImage(_ image: WebKit.RemoteSnapshotIdentifier) -> Bool {
        remoteLayerTreeHostIfExists()?.startDisplayOnlyImage(image) ?? false
    }
}

#if ENABLE_GAZE_GLOW_FOR_INTERACTION_REGIONS
extension WebKit.RemoteLayerTreeDrawingAreaProxy {
    // MARK: Interaction regions

    @cxx
    @implementation
    func updateDeferredInteractionRegions() {
        remoteLayerTreeHostIfExists()?.updateDeferredInteractionRegions()
    }
}
#endif

#if ENABLE_THREADED_ANIMATIONS

// MARK: Animations

extension WebKit.RemoteLayerTreeDrawingAreaProxy {
    @cxx
    @implementation
    func animationStackForNodeWithIDForTesting(_ layerID: WebCore.PlatformLayerIdentifier) -> WebKit.RemoteAnimationStackConstPtr {
        guard let remoteLayerTreeHost = remoteLayerTreeHostIfExists() else {
            return .init()
        }
        return remoteLayerTreeHost.animationStackForNodeWithIDForTesting(layerID)
    }
}

#endif

extension WebKit.RemoteLayerTreeDrawingAreaProxy {
    @cxx
    @implementation
    @MainActor
    func commitLayerTreeTransaction(
        _ page: WebKit.WebPageProxy,
        _ connection: IPC.Connection,
        _ layerTreeTransaction: borrowing WebKit.RemoteLayerTreeTransaction,
        _ scrollingTreeTransaction: borrowing WebKit.RemoteScrollingCoordinatorTransaction,
        _ mainFrameData: WebKit.OptionalMainFrameData,
        _ pageData: WebKit.PageData,
        _ transactionID: WebKit.TransactionID
    ) {
        WTF.tracePoint(CommitLayerTreeStart)
        defer {
            WTF.tracePoint(CommitLayerTreeEnd)
        }

        #if !LOG_DISABLED
        let layerTreeDescription = layerTreeTransaction.description().description
        let scrollingTreeDescription = scrollingTreeTransaction.description().description
        WebKit.LogChannel.RemoteLayerTree().debugLog
            .log("RemoteLayerTreeDrawingAreaProxy::commitLayerTree transaction:\(layerTreeDescription)")
        WebKit.LogChannel.RemoteLayerTree().debugLog
            .log("RemoteLayerTreeDrawingAreaProxy::commitLayerTree scrolling tree:\(scrollingTreeDescription)")
        #endif

        defer {
            page.layerTreeCommitComplete()
        }

        guard let scrollingCoordinatorProxy = page.scrollingCoordinatorProxy() else {
            return
        }

        let requestedScroll = withLayerAndScrollingTreesLockedForCommit(scrollingCoordinatorProxy) {
            commitMainLayerTree(page, connection, layerTreeTransaction, mainFrameData)
            return scrollingCoordinatorProxy.commitScrollingTreeState(
                connection,
                scrollingTreeTransaction,
                layerTreeTransaction.remoteContextHostedIdentifier().asOptional()
            )
        }

        page.didCommitLayerTree(layerTreeTransaction, mainFrameData, pageData, transactionID)
        didCommitLayerTree(connection, layerTreeTransaction, scrollingTreeTransaction, mainFrameData, transactionID)

        scrollingCoordinatorProxy.applyScrollingTreeLayerPositionsAfterCommit()

        #if HAVE_NSREFRESHCONTROLLER
        if mainFrameData.hasValue, !layerTreeTransaction.remoteContextHostedIdentifier().asOptional().hasValue {
            updateTopScrollStretch(scrollingCoordinatorProxy)
        }
        #endif

        #if WTF_PLATFORM_IOS_FAMILY
        page.adjustLayersForLayoutViewport(
            page.unobscuredContentRect().location(),
            page.unconstrainedLayoutViewportRect(),
            page.displayedContentScale()
        )
        #endif

        // Requested scroll position updates from the scrolling tree transaction are handled after didCommitLayerTree(),
        // which has updated the view size from the content size.
        if requestedScroll.size() != 0 {
            scrollingCoordinatorProxy.adjustMainFrameDelegatedScrollPosition(requestedScroll)
        }

        #if ENABLE_OVERLAY_REGIONS_IN_EVENT_REGION
        updateOverlayRegions(scrollingCoordinatorProxy, layerTreeTransaction)
        #endif

        if m_debugIndicatorLayerTreeHost.get() != nil, mainFrameData.hasValue {
            commitDebugIndicatorLayerTree(connection, layerTreeTransaction, mainFrameData)
        }
    }
}

extension WebKit.RemoteLayerTreeDrawingAreaProxy {
    // Inlined into takeCommitAndApplyPageState(), the one place that reads the bundle's page state.
    @inline(always)
    private func commitBundlePageState(
        _ page: WebKit.WebPageProxy,
        _ connection: IPC.Connection,
        _ editorState: WebKit.OptionalEditorState,
        _ mainFrameData: WebKit.OptionalMainFrameData,
        _ pageData: WebKit.PageData,
        _ transactionID: WebKit.TransactionID
    ) {
        if let editorState = editorState.value {
            if page.updateEditorState(connection, consuming: editorState, .Yes) {
                page.dispatchDidUpdateEditorState()
                #if ENABLE_WRITING_TOOLS
                page.updateWritingToolsAvailability()
                #endif
            }
        }

        guard let mainFrameData = mainFrameData.value else {
            return
        }

        m_activityStateChangeID = mainFrameData.activityStateChangeID

        // Process any callbacks for unhiding content early, so that we set the root node during the same CA
        // transaction.
        let callbackIDs = pageData.callbackIDs
        for callbackIndex in 0..<callbackIDs.size() {
            if let replyForUnhidingContent = m_replyForUnhidingContent.asOptional().value,
                callbackIDs[callbackIndex].toUInt64() == replyForUnhidingContent.toUInt64()
            {
                let identifier = self.drawingAreaIdentifier().toUInt64()
                WebKit.LogChannel.RemoteLayerTree().releaseLog
                    .log("RemoteLayerTreeDrawingAreaProxy(\(identifier))::hideContentUntilPendingUpdate completed")
                m_replyForUnhidingContent = .init()
                break
            }
        }

        page.didCommitMainFrameData(mainFrameData, transactionID)

        let milestones = mainFrameData.newlyReachedPaintingMilestones
        if !milestones.isEmpty() {
            page.didReachLayoutMilestone(milestones, WTF.WallTime.now())
        }
    }

    @cxx
    @implementation
    func replyToCommitLayerTreeCallbacks(_ page: WebKit.WebPageProxy, _ connection: IPC.Connection, _ pageData: WebKit.PageData) {
        page.scrollingCoordinatorProxy()?.establishLayerTreeScrollingRelations(connection)

        let callbackIDs = pageData.callbackIDs
        for callbackIndex in 0..<callbackIDs.size() {
            let callbackID = callbackIDs[callbackIndex]
            removeOutstandingPresentationUpdateCallback(connection, callbackID)
            Self.replyToTransactionCallback(connection, callbackID)
        }
    }

    @cxx
    @implementation
    func finishCommitLayerTree(
        _ page: WebKit.WebPageProxy,
        _ connection: IPC.Connection,
        _ completedCommitWasDelayed: Bool,
        _ startTime: WTF.MonotonicTime
    ) {
        var frameDuration: Double?
        if page.isViewVisible() {
            let duration = WTF.MonotonicTime.now().secondsSinceEpoch().value() - startTime.secondsSinceEpoch().value()
            let framesPerSecond = displayNominalFramesPerSecond().value ?? WebCore.FullSpeedFramesPerSecond
            if duration > 1.0 / Double(framesPerSecond) {
                emitSlowFrameSignpost()
            }
            frameDuration = duration
        }

        didCompleteCommit(connection, completedCommitWasDelayed, frameDuration)

        updateSlowFrameIndicator()
        scheduleDisplayRefreshCallbacks()

        page.scrollingCoordinatorProxy()?.flushMainThreadTransactionIfNeeded()
    }
}

// The debug indicator's location and the top scroll stretch, which read the page.
extension WebKit.RemoteLayerTreeDrawingAreaProxy {
    @cxx
    @implementation
    func indicatorLocation() -> WebCore.FloatPoint {
        guard let page = page() else {
            return WebCore.FloatPoint()
        }

        let indicatorInset: Float = 10
        #if WTF_PLATFORM_IOS_FAMILY
        var location = page.unobscuredContentRect().location().expandedTo(WebCore.FloatPoint())
        location = location.expandedTo(page.exposedContentRect().location())

        let absoluteInset = Float(Double(indicatorInset) / page.displayedContentScale())
        location.move(absoluteInset, absoluteInset)
        #else
        let insets = page.obscuredContentInsets()
        var location = WebCore.FloatPoint(insets[.Left], insets[.Top])

        location.move(indicatorInset, indicatorInset)
        location.scale(Float(1 / page.pageScaleFactor()))
        #endif
        return location
    }

    #if HAVE_NSREFRESHCONTROLLER
    @cxx
    @implementation
    func updateTopScrollStretch(_ scrollingCoordinatorProxy: WebKit.RemoteScrollingCoordinatorProxy) {
        guard let page = page() else {
            return
        }
        let scrollPosition = scrollingCoordinatorProxy.currentMainFrameScrollPosition()
        let scrollOrigin = scrollingCoordinatorProxy.scrollOrigin()
        Self.topScrollStretchDidChange(page, max(0, Float(-scrollOrigin.y()) - scrollPosition.y()))
    }
    #endif
}
