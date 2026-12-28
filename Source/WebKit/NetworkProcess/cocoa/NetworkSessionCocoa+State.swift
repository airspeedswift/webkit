// Copyright (C) 2015-2025 Apple Inc. All rights reserved.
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

#if WTF_PLATFORM_COCOA

import Foundation
import Synchronization
import WebKit_Internal
import os

// A lock region that removes or replaces an object returns it, and the caller drops it with `_ =`, so that it is
// released after the lock: a session wrapper's deinit messages its session.

/// The NetworkSession log, which every file of the network session writes to.
let networkSessionLog = os.Logger(subsystem: "com.apple.WebKit", category: "NetworkSession")

// MARK: Session wrappers

/// The task identifiers of a session's tasks, as its delegate reaches them.
struct SessionTaskMaps: Sendable {
    var dataTaskMap: [Int: WebKit.NetworkDataTaskCocoaWeakPtr] = [:]
    var downloadMap: [Int: WebKit.DownloadID] = [:]
    var webSocketDataTaskMap: [Int: WebKit.WebSocketTaskWeakPtr] = [:]
}

/// A session's task maps, which its wrapper and its delegate share, so the delegate reaches its tasks with no reference
/// to the wrapper.
///
/// It keeps no C++ object alive: it holds task identifiers, weak pointers and download IDs.
final class SharedSessionTaskMaps: Sendable {
    private let maps = Mutex(SessionTaskMaps())

    /// Reads or changes the task maps, with no other lock taken and no call made in `body`.
    func withTaskMaps<Result: Sendable>(_ body: (inout SessionTaskMaps) -> Result) -> Result {
        maps.withLock { body(&$0) }
    }
}

/// An `NSURLSession`, its delegate and the tasks the delegate reaches by task identifier.
///
/// Main thread only, which Swift does not check: the session's delegate queue is the main queue.
final class SessionWrapper: Sendable {
    private struct State {
        var session: URLSession?
        var delegate: WKNetworkSessionDelegate?
        #if ENABLE_ADVANCED_PRIVACY_PROTECTIONS
        var isConfiguredForAdvancedPrivacyProtections = false
        #endif
    }

    private let state = Mutex(State())
    private let taskMaps = SharedSessionTaskMaps()

    var session: URLSession? {
        state.withLock { $0.session }
    }

    var delegate: WKNetworkSessionDelegate? {
        state.withLock { $0.delegate }
    }

    var isInitialized: Bool {
        session != nil
    }

    #if ENABLE_ADVANCED_PRIVACY_PROTECTIONS
    var isConfiguredForAdvancedPrivacyProtections: Bool {
        get { state.withLock { $0.isConfiguredForAdvancedPrivacyProtections } }
        set { state.withLock { $0.isConfiguredForAdvancedPrivacyProtections = newValue } }
    }
    #endif

    // The delegate stops reaching the task maps first, so it never sees a wrapper that is ending.
    deinit {
        let (session, delegate) = state.withLock { ($0.session, $0.delegate) }
        delegate?.sessionInvalidated()
        session?.invalidateAndCancel()
    }

    // FIXME: The following `isParentProcessAFullWebBrowser` check is inaccurate in Safari on macOS.
    // Main thread only, which Swift does not check.
    func initialize(
        _ configuration: URLSessionConfiguration,
        for networkSession: WebKit.NetworkSessionCocoa,
        in sessionState: NetworkSessionCocoaState,
        storedCredentialsPolicy: WebCore.StoredCredentialsPolicy
    ) {
        var isFullBrowser = WebKit.isParentProcessAFullWebBrowserForNetworkProcess()
        #if WTF_PLATFORM_MAC
        isFullBrowser = WTF.MacApplication.isSafari()
        #endif
        if configuration._sourceApplicationSecondaryIdentifier == nil && isFullBrowser {
            configuration._sourceApplicationSecondaryIdentifier = "com.apple.WebKit.InAppBrowser"
        }

        networkSession.applyProxyConfigurationToSessionConfiguration(configuration)

        let delegate = WKNetworkSessionDelegate(
            sessionState: sessionState,
            taskMaps: taskMaps,
            withCredentials: storedCredentialsPolicy == .Use
        )
        let session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: .main)
        _ = state.withLock { state in
            (exchange(&state.session, with: session), exchange(&state.delegate, with: delegate))
        }
    }

    /// Clears the session once a replaced session becomes invalid, so the wrapper is kept only for its web sockets.
    func sessionDidBecomeInvalid() {
        _ = state.withLock { $0.session.take() }
    }

    /// Reads or changes the task maps, with no other lock taken and no call made in `body`.
    func withTaskMaps<Result: Sendable>(_ body: (inout SessionTaskMaps) -> Result) -> Result {
        taskMaps.withTaskMaps(body)
    }

    var isFinishedReplacedSession: Bool {
        session == nil && taskMaps.withTaskMaps { $0.webSocketDataTaskMap.isEmpty }
    }

    func invalidateAndCancel() {
        let (session, delegate) = state.withLock { ($0.session, $0.delegate) }
        session?.invalidateAndCancel()
        delegate?.sessionInvalidated()
    }

    fileprivate func initializeWithoutCredentialStorageIfNeeded(
        copying sessionWithCredentialStorage: SessionWrapper,
        for networkSession: WebKit.NetworkSessionCocoa,
        in sessionState: NetworkSessionCocoaState
    ) -> SessionWrapper {
        if isInitialized {
            return self
        }
        guard let configuration = sessionWithCredentialStorage.session?.configuration.copy() as? URLSessionConfiguration else {
            preconditionFailure("The session with credential storage is initialized first.")
        }
        configuration.urlCredentialStorage = nil
        configuration._shouldSkipPreferredClientCertificateLookup = true

        initialize(configuration, for: networkSession, in: sessionState, storedCredentialsPolicy: .DoNotUse)
        return self
    }

    /// A wrapper whose new session has the session's current proxies, or nil without a session.
    ///
    /// The session finishes the tasks it has.
    fileprivate func replacement(
        for networkSession: WebKit.NetworkSessionCocoa,
        in sessionState: NetworkSessionCocoaState
    ) -> SessionWrapper? {
        guard let session, let delegate else {
            return nil
        }

        let replacement = SessionWrapper()
        replacement.initialize(
            session.configuration,
            for: networkSession,
            in: sessionState,
            storedCredentialsPolicy: delegate.withCredentials ? .Use : .DoNotUse
        )
        #if ENABLE_ADVANCED_PRIVACY_PROTECTIONS
        // The tracker lookup callback is on the session's network context, so set it up again.
        if isConfiguredForAdvancedPrivacyProtections, let replacementSession = replacement.session {
            WebKit.configureForAdvancedPrivacyProtections(replacementSession)
            replacement.isConfiguredForAdvancedPrivacyProtections = true
        }
        #endif

        session.finishTasksAndInvalidate()
        return replacement
    }
}

/// The sessions of one first-party domain, or of app-bound loads.
///
/// Main thread only, which Swift does not check.
final class IsolatedSession: Sendable {
    let sessionWithCredentialStorage: SessionWrapper
    let sessionWithoutCredentialStorage: SessionWrapper

    init(
        sessionWithCredentialStorage: SessionWrapper = SessionWrapper(),
        sessionWithoutCredentialStorage: SessionWrapper = SessionWrapper()
    ) {
        self.sessionWithCredentialStorage = sessionWithCredentialStorage
        self.sessionWithoutCredentialStorage = sessionWithoutCredentialStorage
    }

    func initializeSessionWithoutCredentialStorageIfNeeded(
        for networkSession: WebKit.NetworkSessionCocoa,
        in sessionState: NetworkSessionCocoaState
    ) -> SessionWrapper {
        sessionWithoutCredentialStorage.initializeWithoutCredentialStorageIfNeeded(
            copying: sessionWithCredentialStorage,
            for: networkSession,
            in: sessionState
        )
    }

    fileprivate func invalidateAndCancel() {
        sessionWithCredentialStorage.invalidateAndCancel()
        sessionWithoutCredentialStorage.invalidateAndCancel()
    }

    /// The same sessions, each with a session replaced by one with the current proxies, or nil if none has a session.
    fileprivate func replacement(
        for networkSession: WebKit.NetworkSessionCocoa,
        in sessionState: NetworkSessionCocoaState,
        replacing replacedSessionWrappers: inout [SessionWrapper]
    ) -> IsolatedSession? {
        let withCredentialStorage = sessionWithCredentialStorage.replacement(for: networkSession, in: sessionState)
        let withoutCredentialStorage = sessionWithoutCredentialStorage.replacement(for: networkSession, in: sessionState)
        guard withCredentialStorage != nil || withoutCredentialStorage != nil else {
            return nil
        }

        if withCredentialStorage != nil {
            replacedSessionWrappers.append(sessionWithCredentialStorage)
        }
        if withoutCredentialStorage != nil {
            replacedSessionWrappers.append(sessionWithoutCredentialStorage)
        }
        return IsolatedSession(
            sessionWithCredentialStorage: withCredentialStorage ?? sessionWithCredentialStorage,
            sessionWithoutCredentialStorage: withoutCredentialStorage ?? sessionWithoutCredentialStorage
        )
    }
}

/// A domain's length and a digest of its code units with ASCII case folded, equal for domains a `RegistrableDomain`
/// key treats as equal, so that a lookup compares the units of only the entries whose digest matches.
private struct IsolatedSessionDomainDigest: Equatable, Sendable {
    let length: Int
    let bits: UInt64

    static func foldingASCIICase(_ unit: UInt16) -> UInt16 {
        unit >= 0x41 && unit <= 0x5A ? unit | 0x20 : unit
    }

    private static func adding(_ unit: UInt16, to bits: UInt64) -> UInt64 {
        ((bits &<< 7) | (bits &>> 57)) ^ UInt64(foldingASCIICase(unit))
    }

    init(_ domain: borrowing WTF.String) {
        var bits: UInt64 = 0
        if domain.is8Bit() {
            let characters: Span<WTF.Latin1Character> = domain.span8()
            for index in characters.indices {
                bits = Self.adding(UInt16(characters[index].value), to: bits)
            }
        } else {
            let characters: Span<UInt16> = domain.checkedSpan16()
            for index in characters.indices {
                bits = Self.adding(characters[index], to: bits)
            }
        }
        length = Int(domain.length())
        self.bits = bits
    }

    init(units: [UInt16]) {
        length = units.count
        bits = units.reduce(0) { Self.adding($1, to: $0) }
    }
}

/// An isolated session, the first-party domain it is for and when it was last used, which the session set's lock covers.
private struct IsolatedSessionEntry: Sendable {
    /// The domain's UTF-16 code units, as first added.
    let domain: [UInt16]
    let digest: IsolatedSessionDomainDigest
    var session: IsolatedSession
    var lastUsed: WTF.WallTime

    init(domain: [UInt16], session: IsolatedSession, lastUsed: WTF.WallTime) {
        self.domain = domain
        digest = IsolatedSessionDomainDigest(units: domain)
        self.session = session
        self.lastUsed = lastUsed
    }

    /// Whether `firstPartyDomain`, whose digest is `digest`, is this entry's domain, ignoring ASCII case as a
    /// `RegistrableDomain` key does.
    func isFor(_ firstPartyDomain: borrowing WTF.String, digest: IsolatedSessionDomainDigest) -> Bool {
        // Equal digests have equal lengths, so the indices below are the entry's too.
        guard digest == self.digest else {
            return false
        }
        let foldingASCIICase = IsolatedSessionDomainDigest.foldingASCIICase
        if firstPartyDomain.is8Bit() {
            let characters: Span<WTF.Latin1Character> = firstPartyDomain.span8()
            for index in characters.indices
            where foldingASCIICase(UInt16(characters[index].value)) != foldingASCIICase(domain[index]) {
                return false
            }
            return true
        }
        let characters: Span<UInt16> = firstPartyDomain.checkedSpan16()
        for index in characters.indices where foldingASCIICase(characters[index]) != foldingASCIICase(domain[index]) {
            return false
        }
        return true
    }
}

// MARK: Session sets

/// The sessions of the default set, or of the pages that share network parameters.
///
/// Main thread only, which Swift does not check.
final class SessionSet: Sendable {
    private static let maxNumberOfIsolatedSessions = 10

    private struct State {
        var sessionWithCredentialStorage = SessionWrapper()
        var sessionWithoutCredentialStorage = SessionWrapper()
        var ephemeralStatelessSession = SessionWrapper()
        var appBoundSession: IsolatedSession?
        var isolatedSessions: [IsolatedSessionEntry] = []
    }

    private let state = Mutex(State())

    var sessionWithCredentialStorage: SessionWrapper {
        state.withLock { $0.sessionWithCredentialStorage }
    }

    var appBoundSession: IsolatedSession? {
        state.withLock { $0.appBoundSession }
    }

    /// The configuration the set's other sessions copy.
    private var configurationWithCredentialStorage: URLSessionConfiguration {
        guard let configuration = sessionWithCredentialStorage.session?.configuration else {
            preconditionFailure("A session set's session with credential storage is initialized when the set is made.")
        }
        return configuration
    }

    func hasIsolatedSession(for domain: WTF.String) -> Bool {
        let digest = IsolatedSessionDomainDigest(domain)
        return state.withLock { $0.isolatedSessions.contains { $0.isFor(domain, digest: digest) } }
    }

    func initialize(
        _ configuration: URLSessionConfiguration,
        for networkSession: WebKit.NetworkSessionCocoa,
        in sessionState: NetworkSessionCocoaState
    ) {
        sessionWithCredentialStorage.initialize(configuration, for: networkSession, in: sessionState, storedCredentialsPolicy: .Use)
        if configuration.httpCookieStorage?.cookieAcceptPolicy == .never {
            networkSessionLog.log("Creating network session with ID \(networkSession.sessionID().toUInt64()) that will not accept cookies.")
        }
    }

    func initializeEphemeralStatelessSessionIfNeeded(
        for networkSession: WebKit.NetworkSessionCocoa,
        in sessionState: NetworkSessionCocoaState
    ) -> SessionWrapper {
        let ephemeralStatelessSession = state.withLock { $0.ephemeralStatelessSession }
        if ephemeralStatelessSession.isInitialized {
            return ephemeralStatelessSession
        }
        let existingConfiguration = configurationWithCredentialStorage

        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieAcceptPolicy = .never
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.allowsCellularAccess = existingConfiguration.allowsCellularAccess
        configuration.connectionProxyDictionary = existingConfiguration.connectionProxyDictionary

        #if ENABLE_TLS_1_2_DEFAULT_MINIMUM
        configuration.tlsMinimumSupportedProtocolVersion =
            networkSession.isLegacyTLSAllowed() ? existingConfiguration.tlsMinimumSupportedProtocolVersion : .TLSv12
        #endif

        configuration._shouldSkipPreferredClientCertificateLookup = true
        configuration._sourceApplicationAuditTokenData = existingConfiguration._sourceApplicationAuditTokenData
        configuration._sourceApplicationSecondaryIdentifier = existingConfiguration._sourceApplicationSecondaryIdentifier
        #if WTF_PLATFORM_IOS_FAMILY
        configuration._ctDataConnectionServiceType = existingConfiguration._ctDataConnectionServiceType
        #endif

        ephemeralStatelessSession.initialize(
            configuration,
            for: networkSession,
            in: sessionState,
            storedCredentialsPolicy: .EphemeralStateless
        )
        return ephemeralStatelessSession
    }

    func initializeSessionWithoutCredentialStorageIfNeeded(
        for networkSession: WebKit.NetworkSessionCocoa,
        in sessionState: NetworkSessionCocoaState
    ) -> SessionWrapper {
        let (sessionWithoutCredentialStorage, sessionWithCredentialStorage) = state.withLock {
            ($0.sessionWithoutCredentialStorage, $0.sessionWithCredentialStorage)
        }
        return sessionWithoutCredentialStorage.initializeWithoutCredentialStorageIfNeeded(
            copying: sessionWithCredentialStorage,
            for: networkSession,
            in: sessionState
        )
    }

    func isolatedSession(
        _ storedCredentialsPolicy: WebCore.StoredCredentialsPolicy,
        for firstPartyDomain: WTF.String,
        in networkSession: WebKit.NetworkSessionCocoa,
        _ sessionState: NetworkSessionCocoaState
    ) -> SessionWrapper {
        let digest = IsolatedSessionDomainDigest(firstPartyDomain)
        let now = WTF.WallTime.now()
        let existing = state.withLock { state -> IsolatedSession? in
            guard let index = state.isolatedSessions.firstIndex(where: { $0.isFor(firstPartyDomain, digest: digest) }) else {
                return nil
            }
            state.isolatedSessions[index].lastUsed = now
            return state.isolatedSessions[index].session
        }
        let entry: IsolatedSession
        var isolatedSessionCount: Int?
        if let existing {
            entry = existing
        } else {
            let fresh = IsolatedSession()
            fresh.sessionWithCredentialStorage.initialize(
                configurationWithCredentialStorage,
                for: networkSession,
                in: sessionState,
                storedCredentialsPolicy: .Use
            )
            let newEntry = IsolatedSessionEntry(domain: firstPartyDomain.utf16Units, session: fresh, lastUsed: WTF.WallTime.now())
            // Every caller is on the main thread, so no entry for the domain was added since the lookup above.
            isolatedSessionCount = state.withLock { state in
                state.isolatedSessions.append(newEntry)
                return state.isolatedSessions.count
            }
            entry = fresh
        }

        let sessionWrapper: SessionWrapper
        switch storedCredentialsPolicy {
        case .Use:
            sessionWrapper = entry.sessionWithCredentialStorage
        case .DoNotUse:
            sessionWrapper = entry.initializeSessionWithoutCredentialStorageIfNeeded(for: networkSession, in: sessionState)
        case .EphemeralStateless:
            sessionWrapper = initializeEphemeralStatelessSessionIfNeeded(for: networkSession, in: sessionState)
        @unknown default:
            preconditionFailure()
        }

        if let isolatedSessionCount, isolatedSessionCount > Self.maxNumberOfIsolatedSessions {
            _ = removeLeastRecentlyUsedIsolatedSession()
        }

        return sessionWrapper
    }

    // Removes the domain whose session was used longest before now, or the empty domain if none was. On equal times
    // the domain whose code units sort first goes.
    private func removeLeastRecentlyUsedIsolatedSession() -> IsolatedSessionEntry? {
        let now = WTF.WallTime.now().secondsSinceEpoch().value()
        let (removed, count) = state.withLock { state in
            var indexToRemove: Int?
            var domainToRemove: [UInt16] = []
            var oldestTimestamp = now
            for (index, entry) in state.isolatedSessions.enumerated() {
                let lastUsed = entry.lastUsed.secondsSinceEpoch().value()
                if lastUsed < oldestTimestamp
                    || (lastUsed == oldestTimestamp && lastUsed < now && entry.domain.lexicographicallyPrecedes(domainToRemove))
                {
                    oldestTimestamp = lastUsed
                    indexToRemove = index
                    domainToRemove = entry.domain
                }
            }
            return (indexToRemove.map { state.isolatedSessions.remove(at: $0) }, state.isolatedSessions.count)
        }
        precondition(count <= Self.maxNumberOfIsolatedSessions)
        return removed
    }

    #if ENABLE_APP_BOUND_DOMAINS
    func ensureAppBoundSession(for networkSession: WebKit.NetworkSessionCocoa, in sessionState: NetworkSessionCocoaState) -> IsolatedSession
    {
        if let appBoundSession {
            return appBoundSession
        }

        let appBoundSession = IsolatedSession()
        appBoundSession.sessionWithCredentialStorage.initialize(
            configurationWithCredentialStorage,
            for: networkSession,
            in: sessionState,
            storedCredentialsPolicy: .Use
        )
        _ = state.withLock { exchange(&$0.appBoundSession, with: appBoundSession) }
        return appBoundSession
    }

    func clearAppBoundSession() {
        _ = state.withLock { $0.appBoundSession.take() }
    }
    #endif

    func clearIsolatedSessions() {
        _ = state.withLock { exchange(&$0.isolatedSessions, with: []) }
    }

    func invalidateAndCancel() {
        let current = state.withLock { $0 }
        let wrappers = [current.sessionWithCredentialStorage, current.sessionWithoutCredentialStorage, current.ephemeralStatelessSession]
        for wrapper in wrappers {
            wrapper.session?.invalidateAndCancel()
        }
        for wrapper in wrappers {
            wrapper.delegate?.sessionInvalidated()
        }

        for entry in current.isolatedSessions {
            entry.session.invalidateAndCancel()
        }
        clearIsolatedSessions()

        current.appBoundSession?.invalidateAndCancel()
    }

    /// Gives each wrapper with a session a replacement with the session's current proxies, and returns the replaced
    /// wrappers, whose sessions finish the tasks they have.
    func replaceSessionWrappers(
        for networkSession: WebKit.NetworkSessionCocoa,
        in sessionState: NetworkSessionCocoaState
    ) -> [SessionWrapper] {
        // `current` keeps every object the region below displaces alive until it returns.
        let current = state.withLock { $0 }
        var replacedSessionWrappers: [SessionWrapper] = []

        let withCredentialStorage = current.sessionWithCredentialStorage.replacement(for: networkSession, in: sessionState)
        let withoutCredentialStorage = current.sessionWithoutCredentialStorage.replacement(for: networkSession, in: sessionState)
        let ephemeralStateless = current.ephemeralStatelessSession.replacement(for: networkSession, in: sessionState)
        for (replacement, replaced) in [
            (withCredentialStorage, current.sessionWithCredentialStorage),
            (withoutCredentialStorage, current.sessionWithoutCredentialStorage),
            (ephemeralStateless, current.ephemeralStatelessSession),
        ] where replacement != nil {
            replacedSessionWrappers.append(replaced)
        }
        let appBoundSession = current.appBoundSession?
            .replacement(for: networkSession, in: sessionState, replacing: &replacedSessionWrappers)
        var isolatedSessions: [(replaced: IsolatedSession, replacement: IsolatedSession)] = []
        for entry in current.isolatedSessions {
            if let replacement = entry.session.replacement(for: networkSession, in: sessionState, replacing: &replacedSessionWrappers) {
                isolatedSessions.append((entry.session, replacement))
            }
        }

        state.withLock { state in
            state.sessionWithCredentialStorage = withCredentialStorage ?? state.sessionWithCredentialStorage
            state.sessionWithoutCredentialStorage = withoutCredentialStorage ?? state.sessionWithoutCredentialStorage
            state.ephemeralStatelessSession = ephemeralStateless ?? state.ephemeralStatelessSession
            state.appBoundSession = appBoundSession ?? state.appBoundSession
            // The replacement keeps the entry's last use.
            for (replaced, replacement) in isolatedSessions {
                if let index = state.isolatedSessions.firstIndex(where: { $0.session === replaced }) {
                    state.isolatedSessions[index].session = replacement
                }
            }
        }
        return replacedSessionWrappers
    }
}

// MARK: The session's state

/// The Swift state of a NetworkSessionCocoa, from its constructor to its destructor.
///
/// Main thread only, which Swift does not check.
final class NetworkSessionCocoaState: Sendable {
    private struct WeakSessionSet: Sendable {
        weak var sessionSet: SessionSet?
    }

    private struct State {
        var perPageSessionSets: [UInt64: SessionSet] = [:]
        // Keyed by UTF-16 code units, as String's operator== compares: Swift.String would merge canonically equivalent
        // identifiers and lone surrogates.
        var perParametersSessionSets: [[UInt16]: WeakSessionSet] = [:]
        var replacedSessionWrappers: [SessionWrapper] = []
    }

    let defaultSessionSet = SessionSet()
    private let state = Mutex(State())

    func sessionSet(for pageID: WebKit.OptionalWebPageProxyIdentifier) -> SessionSet {
        guard let pageID = Optional(fromCxx: pageID), let sessionSet = state.withLock({ $0.perPageSessionSets[pageID.toUInt64()] }) else {
            return defaultSessionSet
        }
        return sessionSet
    }

    var perPageSessionSets: [SessionSet] {
        state.withLock { Array($0.perPageSessionSets.values) }
    }

    /// Each session set once: pages with the same network parameters share one.
    var uniqueSessionSets: [SessionSet] {
        let (perPage, perParameters) = state.withLock { state in
            (Array(state.perPageSessionSets.values), state.perParametersSessionSets.values.compactMap(\.sessionSet))
        }
        var sessionSets = [defaultSessionSet]
        var seen: Set<ObjectIdentifier> = [ObjectIdentifier(defaultSessionSet)]
        for set in perPage + perParameters where seen.insert(ObjectIdentifier(set)).inserted {
            sessionSets.append(set)
        }
        return sessionSets
    }

    /// The page's session set: the one of pages with the same network parameters, or a new one, which is returned
    /// as `added` for its sessions to be made.
    func addSessionSet(
        for pageID: WebKit.WebPageProxyIdentifier,
        attributedBundleIdentifier: [UInt16]
    ) -> (sessionSet: SessionSet, added: Bool) {
        state.withLock { state in
            let pageKey = pageID.toUInt64()
            if let sessionSet = state.perParametersSessionSets[attributedBundleIdentifier]?.sessionSet {
                if state.perPageSessionSets[pageKey] == nil {
                    state.perPageSessionSets[pageKey] = sessionSet
                }
                return (sessionSet, false)
            }

            assert(state.perPageSessionSets[pageKey] == nil)
            let sessionSet = state.perPageSessionSets[pageKey] ?? SessionSet()
            state.perPageSessionSets[pageKey] = sessionSet
            state.perParametersSessionSets[attributedBundleIdentifier] = WeakSessionSet(sessionSet: sessionSet)
            return (sessionSet, true)
        }
    }

    func removeSessionSet(for pageID: WebKit.WebPageProxyIdentifier) -> SessionSet? {
        state.withLock { $0.perPageSessionSets.removeValue(forKey: pageID.toUInt64()) }
    }

    func takeReplacedSessionWrappers() -> [SessionWrapper] {
        state.withLock { exchange(&$0.replacedSessionWrappers, with: []) }
    }

    func addReplacedSessionWrappers(_ sessionWrappers: [SessionWrapper]) {
        state.withLock { $0.replacedSessionWrappers += sessionWrappers }
    }

    // A replaced session only becomes invalid once its tasks finish, but a web socket channel can outlive
    // its task, and remove the task from the map later, so the wrapper also waits for that.
    func removeFinishedReplacedSessionWrappers() {
        // Whether a wrapper is finished takes its own lock, so it is read before the removal's region.
        let finished = Set(state.withLock { $0.replacedSessionWrappers }.filter(\.isFinishedReplacedSession).map(ObjectIdentifier.init))
        _ = state.withLock { state in
            let removed = state.replacedSessionWrappers.filter { finished.contains(ObjectIdentifier($0)) }
            state.replacedSessionWrappers.removeAll { finished.contains(ObjectIdentifier($0)) }
            return removed
        }
    }

    func replacedSessionDidBecomeInvalid(_ session: URLSession) {
        let replacedSessionWrappers = state.withLock { $0.replacedSessionWrappers }
        guard let sessionWrapper = replacedSessionWrappers.first(where: { $0.session === session }) else {
            assertionFailure()
            return
        }

        sessionWrapper.sessionDidBecomeInvalid()
        removeFinishedReplacedSessionWrappers()
    }
}

private let networkSessionCocoaStates = StateTable<NetworkSessionCocoaState>()

// The C++ reference getter `string()` imports as an unsafe pointer, and is read inside this one member, which copies the
// value out while the caller holds the domain.

/// The registrable domain's string, copied.
private func registrableDomainString(_ domain: WebCore.RegistrableDomain) -> WTF.String {
    #if compiler(>=6.2) && hasFeature(ImportUnsafeCxxMethodsAsAlwaysUnsafe)
    unsafe domain.string().pointee // copied out while the caller holds the domain
    #else
    unsafe domain.__stringUnsafe().pointee // copied out while the caller holds the domain
    #endif
}

extension WebKit.NetworkSessionCocoa {
    /// The state is created in the constructor and taken in the destructor, both on the main thread, and only the
    /// network process's main thread reaches it between them.
    var state: NetworkSessionCocoaState {
        networkSessionCocoaStates.withState(for: swiftKey()) { $0 }
    }

    @cxx
    @implementation
    func initializeState() {
        networkSessionCocoaStates.insert(for: swiftKey()) { NetworkSessionCocoaState() }
    }

    @cxx
    @implementation
    static func destroyState(_ swiftKey: UInt64) {
        _ = networkSessionCocoaStates.take(for: swiftKey)
    }

    func initializeEphemeralStatelessSessionIfNeeded(_ pageID: WebKit.OptionalWebPageProxyIdentifier) -> SessionWrapper {
        let state = self.state
        return state.sessionSet(for: pageID).initializeEphemeralStatelessSessionIfNeeded(for: self, in: state)
    }

    // FIXME: The following `isParentProcessAFullWebBrowser` check is inaccurate in Safari on macOS.
    // Main thread only, which Swift does not check.
    func sessionWrapperForTask(
        _ pageID: WebKit.OptionalWebPageProxyIdentifier,
        firstPartyDomain: WebCore.RegistrableDomain,
        firstPartyDomainString: WTF.String,
        _ storedCredentialsPolicy: WebCore.StoredCredentialsPolicy,
        _ navigatingToAppBoundDomain: WebKit.OptionalNavigatingToAppBoundDomain
    ) -> SessionWrapper {
        var shouldBeConsideredAppBound = Optional(fromCxx: navigatingToAppBoundDomain) ?? .Yes
        if WebKit.isParentProcessAFullWebBrowserForNetworkProcess() {
            shouldBeConsideredAppBound = .No
        }

        let state = self.state
        var shouldUseIsolatedSession = false
        if let storageSession = networkStorageSession() {
            shouldUseIsolatedSession = storageSession.shouldBlockThirdPartyCookiesButKeepFirstPartyCookiesFor(firstPartyDomain)
        } else {
            assertionFailure()
        }
        if shouldUseIsolatedSession {
            return state.sessionSet(for: pageID)
                .isolatedSession(storedCredentialsPolicy, for: firstPartyDomainString, in: self, state)
        }

        #if ENABLE_APP_BOUND_DOMAINS
        if shouldBeConsideredAppBound == .Yes {
            return appBoundSession(pageID, storedCredentialsPolicy, state)
        }
        #endif

        switch storedCredentialsPolicy {
        case .Use:
            return state.sessionSet(for: pageID).sessionWithCredentialStorage
        case .DoNotUse:
            return state.sessionSet(for: pageID).initializeSessionWithoutCredentialStorageIfNeeded(for: self, in: state)
        case .EphemeralStateless:
            return initializeEphemeralStatelessSessionIfNeeded(pageID)
        @unknown default:
            preconditionFailure()
        }
    }

    #if ENABLE_APP_BOUND_DOMAINS
    private func appBoundSession(
        _ pageID: WebKit.OptionalWebPageProxyIdentifier,
        _ storedCredentialsPolicy: WebCore.StoredCredentialsPolicy,
        _ state: NetworkSessionCocoaState
    ) -> SessionWrapper {
        let appBoundSession = state.sessionSet(for: pageID).ensureAppBoundSession(for: self, in: state)

        switch storedCredentialsPolicy {
        case .Use:
            return appBoundSession.sessionWithCredentialStorage
        case .DoNotUse:
            return appBoundSession.initializeSessionWithoutCredentialStorageIfNeeded(for: self, in: state)
        case .EphemeralStateless:
            return initializeEphemeralStatelessSessionIfNeeded(pageID)
        @unknown default:
            preconditionFailure()
        }
    }

    @cxx
    @implementation
    override func hasAppBoundSession() -> Bool {
        let state = self.state
        return state.defaultSessionSet.appBoundSession != nil || state.perPageSessionSets.contains { $0.appBoundSession != nil }
    }

    @cxx
    @implementation
    override func clearAppBoundSession() {
        let state = self.state
        state.defaultSessionSet.clearAppBoundSession()
        for sessionSet in state.perPageSessionSets {
            sessionSet.clearAppBoundSession()
        }
    }
    #endif

    @cxx
    @implementation
    override func hasIsolatedSession(_ registrableDomain: WebCore.RegistrableDomain) -> Bool {
        let domain = registrableDomainString(registrableDomain)
        let state = self.state
        return state.defaultSessionSet.hasIsolatedSession(for: domain)
            || state.perPageSessionSets.contains { $0.hasIsolatedSession(for: domain) }
    }

    @cxx
    @implementation
    override func clearIsolatedSessions() {
        let state = self.state
        state.defaultSessionSet.clearIsolatedSessions()
        for sessionSet in state.perPageSessionSets {
            sessionSet.clearIsolatedSessions()
        }
    }

    @cxx
    @implementation
    override func invalidateAndCancel() {
        super.invalidateAndCancel()
        invalidateAndCancelSessionSets()
    }

    @cxx
    @implementation
    func invalidateAndCancelSessionSets() {
        let state = self.state
        state.defaultSessionSet.invalidateAndCancel()
        for sessionSet in state.perPageSessionSets {
            sessionSet.invalidateAndCancel()
        }

        for sessionWrapper in state.takeReplacedSessionWrappers() {
            sessionWrapper.invalidateAndCancel()
        }
    }

    // The callers are NetworkSessionCocoa.mm's credential members and NetworkProcessCocoa.mm's HSTS members.
    var hstsStorage: _NSHSTSStorage? {
        state.defaultSessionSet.sessionWithCredentialStorage.session?.configuration._hstsStorage
    }

    var nsCredentialStorage: URLCredentialStorage? {
        state.defaultSessionSet.sessionWithCredentialStorage.session?.configuration.urlCredentialStorage
    }

    // MARK: Per-page session sets

    @cxx
    @implementation
    func addSessionSet(_ pageID: WebKit.WebPageProxyIdentifier, _ attributedBundleIdentifier: WTF.String) -> Bool {
        let state = self.state
        let (sessionSet, added) = state.addSessionSet(for: pageID, attributedBundleIdentifier: attributedBundleIdentifier.utf16Units)
        guard added else {
            return false
        }
        guard
            let configuration = state.defaultSessionSet.sessionWithCredentialStorage.session?.configuration.copy()
                as? URLSessionConfiguration
        else {
            preconditionFailure("The default session set is initialized in the constructor.")
        }

        #if USE_APPLE_INTERNAL_SDK
        configuration._attributedBundleIdentifier = attributedBundleIdentifier.createNSString().get()
        #endif
        sessionSet.initialize(configuration, for: self, in: state)
        return true
    }

    @cxx
    @implementation
    func removeSessionSet(_ pageID: WebKit.WebPageProxyIdentifier) {
        _ = state.removeSessionSet(for: pageID)
    }

    @cxx
    @implementation
    override func countNonDefaultSessionSets() -> Int {
        Set(state.perPageSessionSets.map(ObjectIdentifier.init)).count
    }

    // MARK: Alternative services

    private var alternativeServicesStorage: _NSHTTPAlternativeServicesStorage? {
        state.defaultSessionSet.sessionWithCredentialStorage.session?.configuration._alternativeServicesStorage
    }

    @cxx
    @implementation
    override func hostNamesWithAlternativeServices() -> WebKit.SecurityOriginDataVector {
        var origins = WebKit.SecurityOriginDataVector()
        for entry in alternativeServicesStorage?.httpServiceEntries(with: .empty()) ?? [] {
            origins.append(
                consuming: WebCore.SecurityOriginData(
                    WTF.String("https"),
                    WTF.String(entry.host),
                    .init(UInt16(truncatingIfNeeded: entry.port))
                )
            )
        }
        return origins
    }

    @cxx
    @implementation
    override func deleteAlternativeServicesForHostNames(_ hosts: WebKit.StringVector) {
        let storage = alternativeServicesStorage
        for index in 0..<hosts.size() {
            storage?.removeHTTPAlternativeServiceEntries(withRegistrableDomain: hosts[index].createNSString().get())
        }
    }

    @cxx
    @implementation
    override func clearAlternativeServices(_ modifiedSince: WTF.WallTime) {
        let date = Date(timeIntervalSince1970: modifiedSince.secondsSinceEpoch().value())
        alternativeServicesStorage?.removeHTTPAlternativeServiceEntriesCreated(after: date)
    }

    // MARK: Proxy configuration

    // A session keeps reusing its pooled connections, which still take the old route, so give each
    // session wrapper a replacement with the new proxies. A replaced wrapper lets its session finish
    // the tasks it already has, and keeps their maps until then, so those loads complete normally.
    @cxx
    @implementation
    func replaceSessionsWithUpdatedProxyConfigurations() {
        let state = self.state
        for sessionSet in state.uniqueSessionSets {
            state.addReplacedSessionWrappers(sessionSet.replaceSessionWrappers(for: self, in: state))
        }
    }
}

/// The default session set, from the constructor, which stays C++ and passes the configuration it built.
@_expose(Cxx)
func networkSessionCocoaInitializeDefaultSessionSet(_ networkSession: WebKit.NetworkSessionCocoa, _ configuration: URLSessionConfiguration)
{
    let state = networkSession.state
    state.defaultSessionSet.initialize(configuration, for: networkSession, in: state)
}

/// The URLSession that runs a task for this page, first-party domain and credential policy, for the C++ that creates tasks.
@_expose(Cxx)
func networkSessionCocoaURLSessionForTask(
    _ networkSession: WebKit.NetworkSessionCocoa,
    _ pageID: WebKit.OptionalWebPageProxyIdentifier,
    _ firstPartyDomain: WebCore.RegistrableDomain,
    _ firstPartyDomainString: WTF.String,
    _ storedCredentialsPolicy: WebCore.StoredCredentialsPolicy,
    _ navigatingToAppBoundDomain: WebKit.OptionalNavigatingToAppBoundDomain
) -> URLSession? {
    networkSession.sessionWrapperForTask(
        pageID,
        firstPartyDomain: firstPartyDomain,
        firstPartyDomainString: firstPartyDomainString,
        storedCredentialsPolicy,
        navigatingToAppBoundDomain
    )
    .session
}

#endif
