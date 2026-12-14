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

import WebKit_Internal

// The scheduler's limits, the C++'s.
private let maximumActiveCountForLowPriority = 2
private let maximumTrackedHTTP1XOrigins = 128

// Loads the scheduler names without keeping them alive, in the order they were added, as WTF's WeakListHashSet did. A
// load is named by its Swift state's token and held by a WeakPtr: a load that is gone is skipped, never started.
// FIXME: Make this private once a private type links under ThinLTO on Windows ("Invalid weak external").
struct NetworkLoadList {
    private var order: [UInt64] = []
    private var loads: [UInt64: WebKit.WeakPtrNetworkLoad] = [:]

    // Adds a load not yet in the list at its end; a load already in it keeps its place.
    mutating func add(_ load: WebKit.NetworkLoad) {
        let token = load.identifier()
        guard loads[token] == nil else {
            return
        }
        loads[token] = WebKit.WeakPtrNetworkLoad(load, .Yes)
        order.append(token)
    }

    // Whether the load was in the list.
    @discardableResult
    mutating func remove(_ token: UInt64) -> Bool {
        guard loads.removeValue(forKey: token) != nil else {
            return false
        }
        if let index = order.firstIndex(of: token) {
            order.remove(at: index)
        }
        return true
    }

    // The first load still alive, taken from the list (WeakListHashSet::tryTakeFirst).
    mutating func takeFirst() -> WebKit.NetworkLoad? {
        while !order.isEmpty {
            let token = order.removeFirst()
            if let load = loads.removeValue(forKey: token)?.get() {
                return load
            }
        }
        return nil
    }

    // The loads still alive, in order.
    var liveLoads: [WebKit.NetworkLoad] {
        order.compactMap { loads[$0]?.get() }
    }

    // WeakHashSet::computeSize: the loads still alive.
    var liveCount: Int {
        order.reduce(0) { count, token in loads[token]?.get() == nil ? count : count + 1 }
    }

    var isEmptyOfLiveLoads: Bool {
        liveCount == 0
    }
}

// The loads of one host of one page in prioritized scheduling (NetworkLoadScheduler::HostContext): low-priority loads
// wait while two are active.
// FIXME: Make this private once a private type links under ThinLTO on Windows ("Invalid weak external").
@MainActor
final class NetworkLoadHostContext {
    private var activeLoads = NetworkLoadList()
    private var pendingLoads = NetworkLoadList()

    func schedule(_ load: WebKit.NetworkLoad) {
        let startImmediately =
            load.currentRequestPriority().rawValue > WebCore.ResourceLoadPriority.Low.rawValue
            || load.currentRequestIsConditional()
            || !shouldDelayLowPriority
        if startImmediately {
            start(load)
            return
        }
        pendingLoads.add(load)
    }

    func unschedule(_ token: UInt64) {
        activeLoads.remove(token)
        pendingLoads.remove(token)

        if shouldDelayLowPriority {
            return
        }
        if let firstPendingLoad = pendingLoads.takeFirst() {
            start(firstPendingLoad)
        }
    }

    func prioritize(_ load: WebKit.NetworkLoad) {
        load.reprioritizeRequest(nextPriority(load.requestPriority()))

        if !pendingLoads.remove(load.identifier()) {
            return
        }
        start(load)
    }

    // ~HostContext: the loads still waiting start when their context goes.
    func startPendingLoads() {
        for load in pendingLoads.liveLoads {
            start(load)
        }
    }

    private var shouldDelayLowPriority: Bool {
        activeLoads.liveCount >= maximumActiveCountForLowPriority
    }

    private func start(_ load: WebKit.NetworkLoad) {
        activeLoads.add(load)
        load.start()
    }
}

// WebCore's ++ on ResourceLoadPriority: the next priority, VeryHigh staying VeryHigh.
private func nextPriority(_ priority: WebCore.ResourceLoadPriority) -> WebCore.ResourceLoadPriority {
    switch priority {
    case .VeryLow:
        .Low
    case .Low:
        .Medium
    case .Medium:
        .High
    case .High, .VeryHigh:
        .VeryHigh
    @unknown default:
        .VeryHigh
    }
}

// A main resource load's key for its pending preconnects: the origin's protocol, host and port, and the user agent
// (part of the HTTP connection cache key that coalesces sockets with an HTTPS proxy, rdar://59434166). A null string
// counts as the empty one.
// FIXME: Make this private once a private type links under ThinLTO on Windows ("Invalid weak external").
struct NetworkMainResourceLoadKey: Hashable {
    let protocolHostAndPort: [UInt16]
    let userAgent: [UInt16]

    init(_ protocolHostAndPort: borrowing WTF.String, _ userAgent: borrowing WTF.String) {
        self.protocolHostAndPort = Array(protocolHostAndPort.utf16Units)
        self.userAgent = Array(userAgent.utf16Units)
    }
}

// A main resource key's preconnects in flight and the loads waiting on them. The count is the C++'s unsigned, and
// wraps as it did.
// FIXME: Make this private once a private type links under ThinLTO on Windows ("Invalid weak external").
@MainActor
final class NetworkPendingMainResourcePreconnect {
    var pendingPreconnects: UInt32 = 1
    var pendingLoads = NetworkLoadList()
}

// A network session's load scheduler (NetworkLoadScheduler), the part that is Swift's: it lasts as long as the
// scheduler's C++, which names it by a token in networkLoadSchedulerStates.
@MainActor
final class NetworkLoadSchedulerState {
    // Pages in prioritized scheduling, each with its hosts' contexts.
    var pageContexts: [UInt64: [[UInt16]: NetworkLoadHostContext]] = [:]
    var pendingMainResourcePreconnects: [NetworkMainResourceLoadKey: NetworkPendingMainResourcePreconnect] = [:]
    var http1XOrigins = Set<[UInt16]>()

    // The contexts of a page that goes start the loads they hold.
    func removePageContext(_ page: UInt64) {
        guard let hosts = pageContexts.removeValue(forKey: page) else {
            return
        }
        for context in hosts.values {
            context.startPendingLoads()
        }
    }

    func removeEveryPageContext() {
        for page in Array(pageContexts.keys) {
            removePageContext(page)
        }
    }
}

@MainActor
var networkLoadSchedulerStates = NetworkLoaderTokenTable<NetworkLoadSchedulerState>()

extension WebKit.NetworkLoadScheduler {
    @cxx
    @implementation
    @MainActor
    func createSwiftState() -> UInt64 {
        networkLoadSchedulerStates.insert(NetworkLoadSchedulerState())
    }

    // The scheduler's destruction destroys its page contexts, whose pending loads start then.
    @cxx
    @implementation
    @MainActor
    static func destroySwiftState(_ token: UInt64) {
        networkLoadSchedulerStates.take(token).removeEveryPageContext()
    }

    @MainActor
    private var state: NetworkLoadSchedulerState {
        guard let state = networkLoadSchedulerStates.object(swiftStateToken()) else {
            preconditionFailure("The load scheduler has no Swift state")
        }
        return state
    }

    @cxx
    @implementation
    @MainActor
    func schedule(_ load: WebKit.NetworkLoad) {
        if load.currentRequestIsTopSite() {
            scheduleMainResourceLoad(load)
        } else {
            scheduleLoad(load)
        }
    }

    // A load that goes, or whose task is gone, before it completes.
    @cxx
    @implementation
    @MainActor
    func unschedule(_ load: WebKit.NetworkLoad) {
        if load.currentRequestIsTopSite() {
            unscheduleMainResourceLoad(load, protocol: nil)
        } else {
            unscheduleLoad(load)
        }
    }

    // A load that completed, with its metrics: a main resource load records its origin's protocol.
    @cxx
    @implementation
    @MainActor
    func unscheduleCompletedLoad(_ load: WebKit.NetworkLoad, _ metrics: WebCore.NetworkLoadMetrics) {
        if load.currentRequestIsTopSite() {
            unscheduleMainResourceLoad(load, protocol: metrics.`protocol`)
        } else {
            unscheduleLoad(load)
        }
    }

    @cxx
    @implementation
    @MainActor
    func startedPreconnectForMainResource(_ url: WTF.URL, _ userAgent: WTF.String) {
        let key = NetworkMainResourceLoadKey(url.protocolHostAndPort(), userAgent)
        if let info = state.pendingMainResourcePreconnects[key] {
            info.pendingPreconnects &+= 1
            return
        }
        state.pendingMainResourcePreconnects[key] = NetworkPendingMainResourcePreconnect()
    }

    @cxx
    @implementation
    @MainActor
    func finishedPreconnectForMainResource(
        _ url: WTF.URL,
        _ userAgent: WTF.String,
        _ error: WebCore.ResourceError
    ) {
        let key = NetworkMainResourceLoadKey(url.protocolHostAndPort(), userAgent)
        guard let info = state.pendingMainResourcePreconnects[key] else {
            return
        }
        if let load = info.pendingLoads.takeFirst() {
            WebKit.LogChannel.Network().releaseLog
                .log(
                    "NetworkLoadScheduler::finishedPreconnectForMainResource (error: \(error.type().rawValue)) starting delayed main resource load \(load.identifier()); \(info.pendingPreconnects) pending preconnects; \(info.pendingLoads.liveCount) total pending loads"
                )
            load.start()
        } else {
            info.pendingPreconnects &-= 1
        }
        maybePrunePreconnectInfo(key)
    }

    @cxx
    @implementation
    @MainActor
    func setResourceLoadSchedulingMode(_ page: WebCore.PageIdentifier, _ mode: WebCore.LoadSchedulingMode) {
        switch mode {
        case .Prioritized:
            if state.pageContexts[page.toUInt64()] == nil {
                state.pageContexts[page.toUInt64()] = [:]
            }
        case .Direct:
            state.removePageContext(page.toUInt64())
        @unknown default:
            break
        }
    }

    @cxx
    @implementation
    @MainActor
    func prioritizeLoads(_ loads: WebKit.NetworkLoadVector) {
        for index in 0..<loads.size() {
            let load = loads[index].get()
            contextForLoad(load)?.prioritize(load)
        }
    }

    @cxx
    @implementation
    @MainActor
    func clearPageData(_ page: WebCore.PageIdentifier) {
        state.removePageContext(page.toUInt64())
    }

    @MainActor
    private func scheduleLoad(_ load: WebKit.NetworkLoad) {
        guard let context = contextForLoad(load) else {
            load.start()
            return
        }
        context.schedule(load)
    }

    @MainActor
    private func unscheduleLoad(_ load: WebKit.NetworkLoad) {
        contextForLoad(load)?.unschedule(load.identifier())
    }

    @MainActor
    private func scheduleMainResourceLoad(_ load: WebKit.NetworkLoad) {
        let protocolHostAndPort = load.urlCopy().protocolHostAndPort()
        guard state.http1XOrigins.contains(Array(protocolHostAndPort.utf16Units)) else {
            load.start()
            return
        }
        let key = NetworkMainResourceLoadKey(protocolHostAndPort, load.requestUserAgent())
        guard let info = state.pendingMainResourcePreconnects[key], info.pendingPreconnects > 0 else {
            load.start()
            return
        }
        info.pendingPreconnects -= 1
        info.pendingLoads.add(load)
        // The C++ printed the scheduler's and the load's addresses; the load's identifier names it here.
        WebKit.LogChannel.Network().releaseLog
            .log(
                "NetworkLoadScheduler::scheduleMainResourceLoad deferring load \(load.identifier()); \(info.pendingPreconnects) pending preconnects; \(info.pendingLoads.liveCount) pending loads"
            )
    }

    @MainActor
    private func unscheduleMainResourceLoad(_ load: WebKit.NetworkLoad, protocol alpnProtocolID: WTF.String?) {
        let protocolHostAndPort = load.urlCopy().protocolHostAndPort()
        if let alpnProtocolID {
            updateOriginProtocolInfo(Array(protocolHostAndPort.utf16Units), alpnProtocolID)
        }
        let key = NetworkMainResourceLoadKey(protocolHostAndPort, load.requestUserAgent())
        guard let info = state.pendingMainResourcePreconnects[key] else {
            return
        }
        if info.pendingLoads.remove(load.identifier()) {
            maybePrunePreconnectInfo(key)
        }
    }

    @MainActor
    private func maybePrunePreconnectInfo(_ key: NetworkMainResourceLoadKey) {
        guard let info = state.pendingMainResourcePreconnects[key] else {
            return
        }
        if info.pendingPreconnects == 0 && info.pendingLoads.isEmptyOfLiveLoads {
            state.pendingMainResourcePreconnects[key] = nil
        }
    }

    // An origin last seen on HTTP/1.1 defers its main resource loads behind its preconnects. At the limit an origin
    // chosen at random is forgotten first, as the C++'s HashSet::random() did.
    @MainActor
    private func updateOriginProtocolInfo(_ protocolHostAndPort: [UInt16], _ alpnProtocolID: borrowing WTF.String) {
        guard Array(alpnProtocolID.utf16Units) == Array("http/1.1".utf16) else {
            state.http1XOrigins.remove(protocolHostAndPort)
            return
        }
        if state.http1XOrigins.count >= maximumTrackedHTTP1XOrigins, let evicted = state.http1XOrigins.randomElement() {
            state.http1XOrigins.remove(evicted)
        }
        state.http1XOrigins.insert(protocolHostAndPort)
    }

    // Only HTTP loads of a page in prioritized scheduling have a context; a load with no page has none.
    @MainActor
    private func contextForLoad(_ load: WebKit.NetworkLoad) -> NetworkLoadHostContext? {
        let url = load.urlCopy()
        // A page identifier is never 0 (ObjectIdentifier), so 0 is a load with no page.
        let pageKey = load.webPageKey()
        guard url.protocolIsInHTTPFamily(), pageKey != 0 else {
            return nil
        }
        guard var hosts = state.pageContexts[pageKey] else {
            return nil
        }
        // The host's characters, as the C++'s url.host().toString(), read by position: host() is a view.
        let hostStart = url.hostStart()
        let hostEnd = url.hostEnd()
        let host = hostEnd > hostStart ? Array(url.stringCopy().substring(hostStart, hostEnd - hostStart).utf16Units) : []
        if let context = hosts[host] {
            return context
        }
        let context = NetworkLoadHostContext()
        hosts[host] = context
        state.pageContexts[pageKey] = hosts
        return context
    }

    // For the tests: the origins tracked as HTTP/1.1, at most maximumTrackedHTTP1XOrigins.
    @cxx
    @implementation
    @MainActor
    func http1XOriginCountForTesting() -> Int {
        state.http1XOrigins.count
    }

    // For the tests: records an origin's protocol as a completed main resource load's metrics would.
    @cxx
    @implementation
    @MainActor
    func updateOriginProtocolInfoForTesting(_ protocolHostAndPort: WTF.String, _ alpnProtocolID: WTF.String) {
        updateOriginProtocolInfo(Array(protocolHostAndPort.utf16Units), alpnProtocolID)
    }
}
