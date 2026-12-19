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

extension WebKit.NetworkSession {
    @cxx
    @implementation
    func setShouldDowngradeReferrerForTesting(_ enabled: Bool) {
        m_downgradeReferrer = enabled
    }

    @cxx
    @implementation
    func shouldDowngradeReferrer() -> Bool {
        m_downgradeReferrer
    }

    @cxx
    @implementation
    func setShouldSendPrivateTokenIPCForTesting(_ enabled: Bool) {
        m_shouldSendPrivateTokenIPCForTesting = enabled
    }
}

// MARK: Private Click Measurement

extension WebKit.NetworkSession {
    @cxx
    @implementation
    func setPrivateClickMeasurementDebugMode(_ enabled: Bool) {
        guard m_privateClickMeasurementDebugModeEnabled != enabled else {
            return
        }

        m_privateClickMeasurementDebugModeEnabled = enabled
        m_privateClickMeasurement.get().setDebugModeIsEnabled(enabled)
    }

    @cxx
    @implementation
    func setPrivateClickMeasurementPrivateRelayEnforcement(_ enabled: Bool) {
        guard m_privateClickMeasurementPrivateRelayEnforcementEnabled != enabled else {
            return
        }

        m_privateClickMeasurementPrivateRelayEnforcementEnabled = enabled
        m_privateClickMeasurement.get().setPrivateRelayEnforcementIsEnabled(enabled)
    }

    @cxx
    @implementation
    func setPrivateClickMeasurementOverrideTimerForTesting(_ value: Bool) {
        m_privateClickMeasurement.get().setOverrideTimerForTesting(value)
    }

    @cxx
    @implementation
    func markPrivateClickMeasurementsAsExpiredForTesting() {
        m_privateClickMeasurement.get().markAllUnattributedAsExpiredForTesting()
    }

    @cxx
    @implementation
    func setPrivateClickMeasurementEphemeralMeasurementForTesting(_ value: Bool) {
        m_isRunningEphemeralMeasurementTest = value
    }

    @cxx
    @implementation
    func dumpPrivateClickMeasurement(_ reply: WebKit.NetworkSession.StringReply) {
        m_privateClickMeasurement.get().toStringForTesting(consuming: reply.take())
    }

    @cxx
    @implementation
    func clearPrivateClickMeasurement(_ reply: WebKit.NetworkSession.VoidReply) {
        m_privateClickMeasurement.get().clear(consuming: reply.take())
        m_ephemeralMeasurement = .init()
        m_isRunningEphemeralMeasurementTest = false
    }

    @cxx
    @implementation
    func clearPrivateClickMeasurementForRegistrableDomain(
        _ domain: WebCore.RegistrableDomain,
        _ reply: WebKit.NetworkSession.VoidReply
    ) {
        m_privateClickMeasurement.get().clearForRegistrableDomain(consuming: domain, consuming: reply.take())
    }

    @cxx
    @implementation
    func markAttributedPrivateClickMeasurementsAsExpiredForTesting(_ reply: WebKit.NetworkSession.VoidReply) {
        m_privateClickMeasurement.get().markAttributedPrivateClickMeasurementsAsExpiredForTesting(consuming: reply.take())
    }

    @cxx
    @implementation
    func destroyPrivateClickMeasurementStore(_ reply: WebKit.NetworkSession.VoidReply) {
        m_privateClickMeasurement.get().destroyStoreForTesting(consuming: reply.take())
    }

    @cxx
    @implementation
    func firePrivateClickMeasurementTimerImmediatelyForTesting() {
        m_privateClickMeasurement.get().startTimerImmediatelyForTesting()
    }

    @cxx
    @implementation
    func allowTLSCertificateChainForLocalPCMTesting(_ certificateInfo: WebCore.CertificateInfo) {
        m_privateClickMeasurement.get().allowTLSCertificateChainForLocalPCMTesting(certificateInfo)
    }

    @cxx
    @implementation
    func setPrivateClickMeasurementTokenPublicKeyURLForTesting(_ url: WTF.URL) {
        m_privateClickMeasurement.get().setTokenPublicKeyURLForTesting(url)
    }

    @cxx
    @implementation
    func setPrivateClickMeasurementTokenSignatureURLForTesting(_ url: WTF.URL) {
        m_privateClickMeasurement.get().setTokenSignatureURLForTesting(url)
    }

    @cxx
    @implementation
    func setPrivateClickMeasurementAttributionReportURLsForTesting(_ sourceURL: WTF.URL, _ destinationURL: WTF.URL) {
        m_privateClickMeasurement.get().setAttributionReportURLsForTesting(sourceURL, destinationURL)
    }

    // FIXME: Switch to non-mocked test data once the right cryptography library is available in open source.
    @cxx
    @implementation
    func setPCMFraudPreventionValuesForTesting(
        _ unlinkableToken: WTF.String,
        _ secretToken: WTF.String,
        _ signature: WTF.String,
        _ keyID: WTF.String
    ) {
        m_privateClickMeasurement.get().setPCMFraudPreventionValuesForTesting(unlinkableToken, secretToken, signature, keyID)
    }

    @cxx
    @implementation
    func simulatePrivateClickMeasurementConversion(
        _ priority: Int32,
        _ triggerData: Int32,
        _ sourceURL: WTF.URL,
        _ destinationURL: WTF.URL
    ) {
        let destinationSite = WebCore.RegistrableDomain(destinationURL)
        guard destinationSite.matches(Self.url(fromAbsoluteString: WTF.String("https://pcmdestination.example"))) else {
            return
        }

        var request = WebCore.ResourceRequest(consuming: sourceURL)
        request.setHTTPReferrer(destinationURL.strippedForUseAsReferrer().string)
        request.setFirstPartyForCookies(destinationURL)

        var attributionTriggerData = WebCore.PCM.AttributionTriggerData()
        attributionTriggerData.data = UInt8(truncatingIfNeeded: triggerData)
        attributionTriggerData.priority = UInt8(truncatingIfNeeded: priority)
        handlePrivateClickMeasurementConversion(
            consuming: attributionTriggerData,
            sourceURL,
            request,
            consuming: WTF.String()
        )
    }

    // Safe: URL's String constructor is unsafe only for its text encoding pointer, which is left null (the default).
    private static func url(fromAbsoluteString string: WTF.String) -> WTF.URL {
        unsafe WTF.URL(string)
    }
}

// MARK: Tracking prevention

extension WebKit.NetworkSession {
    @cxx
    @implementation
    func isTrackingPreventionEnabled() -> Bool {
        resourceLoadStatisticsStore != nil
    }

    @cxx
    @implementation
    @MainActor
    func setThirdPartyCookieBlockingMode(_ blockingMode: WebCore.ThirdPartyCookieBlockingMode) {
        assert(resourceLoadStatisticsStore != nil)
        m_thirdPartyCookieBlockingMode = blockingMode
        resourceLoadStatisticsStore?.setThirdPartyCookieBlockingMode(blockingMode)
    }

    @cxx
    @implementation
    @MainActor
    func setShouldEnbleSameSiteStrictEnforcement(_ enabled: WebCore.SameSiteStrictEnforcementEnabled) {
        assert(resourceLoadStatisticsStore != nil)
        m_sameSiteStrictEnforcementEnabled = enabled
        resourceLoadStatisticsStore?.setSameSiteStrictEnforcementEnabled(enabled)
    }

    @cxx
    @implementation
    func resetFirstPartyDNSData() {
        m_firstPartyHostCNAMEDomains.clear()
        m_firstPartyHostIPAddresses.clear()
        m_thirdPartyCNAMEDomainForTesting = .init()
    }

    private var resourceLoadStatisticsStore: WebKit.WebResourceLoadStatisticsStore? {
        // Safe: the session holds the store in a RefPtr, and Swift retains the reference it returns.
        unsafe resourceLoadStatistics()
    }
}

// MARK: Storage session

extension WebKit.NetworkSession {
    @cxx
    @implementation
    @MainActor
    func setExemptAllowlistedCookiesFromITP(_ exempt: Bool) {
        WebKit.NetworkProcess.singleton().protectedStorageSession(m_sessionID).get()?.setExemptAllowlistedCookiesFromITP(exempt)
    }

    @cxx
    @implementation
    static func isResourceFromKnownCrossSiteTracker(
        _ firstParty: WTF.URL,
        _ resource: WTF.URL
    ) -> WebCore.IsKnownCrossSiteTracker {
        var request = WebCore.ResourceRequest(consuming: resource)
        request.setFirstPartyForCookies(firstParty)
        return isRequestToKnownCrossSiteTracker(request)
    }
}

// MARK: Service workers

extension WebKit.NetworkSession {
    @cxx
    @implementation
    func setInspectionForServiceWorkersAllowed(_ inspectable: Bool) {
        guard m_inspectionForServiceWorkersAllowed != inspectable else {
            return
        }

        m_inspectionForServiceWorkersAllowed = inspectable

        m_swServer.get()?.setInspectable(inspectable ? .Yes : .No)
    }
}

// MARK: Memory pressure

extension WebKit.NetworkSession {
    @cxx
    @implementation
    @MainActor
    func lowMemoryHandler(_: WTF.Critical) {
        clearPrefetchCache()

        m_swServer.get()?.handleLowMemoryWarning()
        m_storageManager.get().handleLowMemoryWarning()
    }
}

// MARK: Service worker connections

extension WebKit.NetworkSession {
    @cxx
    @implementation
    func registerSWServerConnection(_ connection: WebKit.WebSWServerConnection) {
        let store = webSWOriginStore()
        assert(store != nil)
        store?.registerSWServerConnection(connection)
    }

    @cxx
    @implementation
    func unregisterSWServerConnection(_ connection: WebKit.WebSWServerConnection) {
        webSWOriginStore()?.unregisterSWServerConnection(connection)
    }

    // Safety: swOriginStore() points into the service worker server the session holds in a RefPtr, and the store is
    // reference counted, so the value returned here retains it before the session can drop the server.
    private func webSWOriginStore() -> WebKit.WebSWOriginStore? {
        unsafe swOriginStore()
    }
}

// MARK: HTTPS connection timing

// How many of the latest HTTPS connection establishment times the session keeps.
let maximumRecentHTTPSConnectionTimings = 25

// An exponentially weighted moving average of the connection times, oldest first, with alpha 0.75:
// s_0 = x_0, the mean of all the times, and s_t = alpha * x_(t-1) + (1 - alpha) * s_(t-1).
// Swift fuses no multiplication and addition, so this matches the C++ built with -ffp-contract=off.
func httpsConnectionTimesMovingAverage(_ connectionTimes: [Double]) -> Double {
    let alphaSmoothing = 0.75
    var average = connectionTimes.reduce(0, +) / Double(connectionTimes.count)
    for timing in connectionTimes {
        average = alphaSmoothing * timing + (1 - alphaSmoothing) * average
    }
    return average
}

extension WebKit.NetworkSession {
    @cxx
    @implementation
    @MainActor
    func recordHTTPSConnectionTiming(_ metrics: WebCore.NetworkLoadMetrics) {
        let minimumConnectionTimeout = 3.0
        let computedTimeoutScalingFactor = 1.5

        if metrics.reusedConnection() {
            return
        }

        let secureConnectionStart = metrics.secureConnectionStart.secondsSinceEpoch().value()
        if secureConnectionStart == WebCore.reusedTLSConnectionSentinel.secondsSinceEpoch().value() {
            return
        }

        let connectionEstablishmentTime = metrics.connectEnd.secondsSinceEpoch().value() - secureConnectionStart
        if connectionEstablishmentTime <= 0 {
            return
        }

        let state = state
        if state.recentHTTPSConnectionTimings.count >= maximumRecentHTTPSConnectionTimings {
            state.recentHTTPSConnectionTimings.removeFirst()
        }
        state.recentHTTPSConnectionTimings.append(connectionEstablishmentTime)

        let newMovingAverage = max(
            minimumConnectionTimeout,
            httpsConnectionTimesMovingAverage(state.recentHTTPSConnectionTimings) * computedTimeoutScalingFactor
        )
        if newMovingAverage != state.currentHTTPSConnectionMovingAverage {
            state.currentHTTPSConnectionMovingAverage = newMovingAverage
            WebKit.LogChannel.Network().releaseLog
                .log(
                    "NetworkSession::recordHTTPSConnectionTiming: Updating moving average: \(newMovingAverage, privacy: .public)"
                )
        }
    }

    @cxx
    @implementation
    @MainActor
    func currentHTTPSConnectionAverageTiming() -> Double {
        state.currentHTTPSConnectionMovingAverage
    }
}

// MARK: IP address space overrides for testing

// Connections to this address and port are classified as this address space.
struct NetworkSessionIPAddressSpaceOverride {
    let address: WebCore.IPAddress
    let port: UInt16
    let space: WebCore.IPAddressSpace
}

// The address space an override names: "local", "public" or "loopback", compared code unit by code unit.
func networkSessionIPAddressSpace(named name: ArraySlice<UInt16>) -> WebCore.IPAddressSpace? {
    if name.elementsEqual("local".utf16) {
        return .Local
    }
    if name.elementsEqual("public".utf16) {
        return .Public
    }
    if name.elementsEqual("loopback".utf16) {
        return .Loopback
    }
    return nil
}

extension WebKit.NetworkSession {
    @cxx
    @implementation
    @MainActor
    func setIPAddressSpaceOverridesForTesting(_ overrides: WTF.String) {
        let state = state
        state.ipAddressSpaceOverridesForTesting = []
        if overrides.isEmpty() {
            return
        }

        // Each entry is <address>:<port>=<space>, e.g. "127.0.0.1:8802=local".
        let comma = UInt16(UInt8(ascii: ","))
        let colonSign = UInt16(UInt8(ascii: ":"))
        let equalsSign = UInt16(UInt8(ascii: "="))
        for entry in overrides.utf16Units.split(separator: comma) {
            guard let equals = entry.lastIndex(of: equalsSign), let colon = entry.lastIndex(of: colonSign),
                colon < equals
            else {
                assertionFailure("Malformed IP address space override")
                continue
            }

            let address = WebCore.IPAddress.fromString(WTF.String(utf16Units: Array(entry[..<colon]))).value
            let port: UInt16? = entry[(colon + 1)..<equals].parseUnsignedInteger()
            let space = networkSessionIPAddressSpace(named: entry[(equals + 1)...])
            guard let address, let port, let space else {
                assertionFailure("Malformed IP address space override")
                continue
            }

            state.ipAddressSpaceOverridesForTesting.append(
                NetworkSessionIPAddressSpaceOverride(address: address, port: port, space: space)
            )
        }
    }

    @cxx
    @implementation
    @MainActor
    func classifyConnectionAddressSpaceForPort(
        _ resolvedIPAddress: WebKit.OptionalIPAddress,
        _ hasPort: Bool,
        _ port: UInt16
    ) -> WebCore.IPAddressSpace {
        guard let resolvedIPAddress = resolvedIPAddress.value else {
            return .Unknown
        }

        // Checked first, so a test can describe a space a loopback-only server could not otherwise produce.
        if hasPort {
            for candidate in state.ipAddressSpaceOverridesForTesting
            where candidate.port == port && candidate.address == resolvedIPAddress {
                return candidate.space
            }
        }

        return WebCore.classifyIPAddressSpace(resolvedIPAddress)
    }
}

// MARK: Loaders awaiting a web process transfer

// How long a loader stays parked for its destination web process to claim it.
let parkedNetworkResourceLoaderLifetime = Duration.seconds(30)

// The web process claims of a parked loader that arrive before the UI process names its destination.
// Cap the number of pending claims to prevent the WebContent process from allocating many claims in the
// NetworkProcess. This limit on claims covers claims from all processes.
let maximumPendingLoaderClaims = 4

// A claim that arrived before the destination was known: the connection, by its process and its Swift state's
// token (as a weak reference, a connection that is gone finds nothing), and the load's parameters, taken once.
@MainActor
final class PendingLoaderClaim {
    let webProcess: WebCore.ProcessIdentifier
    let connectionToken: UInt64
    let loadParameters: WebKit.NetworkResourceLoadParametersArgument

    init(
        webProcess: WebCore.ProcessIdentifier,
        connectionToken: UInt64,
        loadParameters: WebKit.NetworkResourceLoadParametersArgument
    ) {
        self.webProcess = webProcess
        self.connectionToken = connectionToken
        self.loadParameters = loadParameters
    }

    // The C++ held a WeakPtr to the claiming connection. A web process has one connection here (the network process's
    // map is keyed by its identifier), so a token that does not match means the claimer's connection has gone, as a
    // null WeakPtr did.
    var connection: WebKit.NetworkConnectionToWebProcess? {
        guard let connection = WebKit.NetworkProcess.singleton().protectedWebProcessConnection(webProcess).get(),
            connection.swiftStateToken() == connectionToken
        else {
            return nil
        }
        return connection
    }
}

// A loader parked while the UI process decides where its response goes. A synthetic entry for the tests has no
// loader and never expires.
@MainActor
final class ParkedNetworkResourceLoader {
    var loader: WebKit.NetworkResourceLoader?
    var destinationWebProcess: WebCore.ProcessIdentifier?
    var pendingClaims: [PendingLoaderClaim] = []
    var expiration: Task<Void, Never>?

    init(loader: WebKit.NetworkResourceLoader?) {
        self.loader = loader
    }

    func takeLoader() -> WebKit.NetworkResourceLoader? {
        expiration?.cancel()
        expiration = nil
        defer {
            loader = nil
        }
        return loader
    }
}

// A session's Swift state, which lasts as long as the session's C++, which names it by a token in networkSessionStates.
@MainActor
final class NetworkSessionState: Sendable {
    // The parked loaders, by their NetworkResourceLoadIdentifier.
    var parkedLoaders: [UInt64: ParkedNetworkResourceLoader] = [:]

    // The latest establishment times of new HTTPS connections in seconds, oldest first, at most
    // maximumRecentHTTPSConnectionTimings, and the connection timeout computed from them (0 before the first).
    var recentHTTPSConnectionTimings: [Double] = []
    var currentHTTPSConnectionMovingAverage = 0.0

    // The addresses and ports whose connections a test classifies as another address space, in the order given.
    var ipAddressSpaceOverridesForTesting: [NetworkSessionIPAddressSpaceOverride] = []

    // The loads kept alive after their web process let them go, until they finish or the session goes, by their
    // NetworkResourceLoadIdentifier, which the network process makes unique to each loader.
    var keptAliveLoads: [UInt64: WebKit.NetworkResourceLoader] = [:]

    // The session's cross-origin prefetches, until a main frame load takes one.
    let prefetchCache = PrefetchCache()

    func takeParkedLoader(_ identifier: WebKit.NetworkResourceLoadIdentifier) -> ParkedNetworkResourceLoader? {
        let parkedLoader = parkedLoaders.removeValue(forKey: identifier.toUInt64())
        parkedLoader?.expiration?.cancel()
        return parkedLoader
    }
}

// Every session's Swift state, by the token its C++ holds.
@MainActor
var networkSessionStates = NetworkLoaderTokenTable<NetworkSessionState>()

extension WebKit.NetworkSession {
    @cxx
    @implementation
    @MainActor
    func createSwiftState() -> UInt64 {
        networkSessionStates.insert(NetworkSessionState())
    }

    @cxx
    @implementation
    @MainActor
    static func destroySwiftState(_ token: UInt64) {
        // Aborted while the state is still there, as a load that finishes may ask to be removed.
        if let state = networkSessionStates.object(token) {
            let keptAliveLoads = Array(state.keptAliveLoads.values)
            state.keptAliveLoads = [:]
            for loader in keptAliveLoads {
                loader.abort()
            }
        }
        for parkedLoader in networkSessionStates.take(token).parkedLoaders.values {
            parkedLoader.expiration?.cancel()
        }
    }

    @MainActor
    var state: NetworkSessionState {
        guard let state = networkSessionStates.object(swiftStateToken()) else {
            preconditionFailure("The session has no Swift state")
        }
        return state
    }

    @cxx
    @implementation
    @MainActor
    func clearPrefetchCache() {
        state.prefetchCache.clear()
    }

    @cxx
    @implementation
    @MainActor
    func storeInPrefetchCache(
        _ url: WTF.URL,
        _ response: WebCore.ResourceResponse,
        _ privateRelayed: WebKit.PrivateRelayed,
        _ buffer: WebKit.NetworkCache.FragmentedBufferPtr
    ) {
        state.prefetchCache.store(url, response, privateRelayed, buffer)
    }

    @cxx
    @implementation
    @MainActor
    func addKeptAliveLoad(_ loader: WebKit.NetworkResourceLoader) {
        assert(m_sessionID == loader.sessionID())
        let state = state
        let identifier = loader.identifier().toUInt64()
        assert(state.keptAliveLoads[identifier] == nil)
        state.keptAliveLoads[identifier] = loader
    }

    @cxx
    @implementation
    @MainActor
    func removeKeptAliveLoad(_ loader: WebKit.NetworkResourceLoader) {
        assert(m_sessionID == loader.sessionID())
        let removedLoader = state.keptAliveLoads.removeValue(forKey: loader.identifier().toUInt64())
        assert(removedLoader != nil)
    }

    @cxx
    @implementation
    @MainActor
    func addLoaderAwaitingWebProcessTransfer(_ loader: WebKit.NetworkResourceLoader) {
        assert(m_sessionID == loader.sessionID())
        let identifier = loader.identifier().toUInt64()
        assert(state.parkedLoaders[identifier] == nil)
        let parkedLoader = ParkedNetworkResourceLoader(loader: loader)
        let token = swiftStateToken()
        parkedLoader.expiration = Task { @MainActor [weak parkedLoader] in
            try? await Task.sleep(for: parkedNetworkResourceLoaderLifetime, clock: .continuous)
            guard !Task.isCancelled, let parkedLoader, let state = networkSessionStates.object(token),
                state.parkedLoaders[identifier] === parkedLoader
            else {
                return
            }
            state.parkedLoaders[identifier] = nil
            parkedLoader.takeLoader()?.abort()
        }
        state.parkedLoaders[identifier] = parkedLoader
    }

    @cxx
    @implementation
    @MainActor
    func setParkedLoaderDestinationAndResolvePendingClaims(
        _ identifier: WebKit.NetworkResourceLoadIdentifier,
        _ destinationWebProcess: WebCore.ProcessIdentifier
    ) {
        let state = state
        guard let parkedLoader = state.parkedLoaders[identifier.toUInt64()] else {
            return
        }
        parkedLoader.destinationWebProcess = destinationWebProcess

        // Walk pending claims. The one whose caller matches the destination completes the transfer; any others were
        // sent by processes that were not nominated for this loader and are terminated.
        let pendingClaims = parkedLoader.pendingClaims
        parkedLoader.pendingClaims = []
        var transferred = false
        for claim in pendingClaims {
            guard let connection = claim.connection else {
                continue
            }
            if claim.webProcess.toUInt64() != destinationWebProcess.toUInt64() {
                connection.terminateForInvalidLoaderResumeClaim()
            } else if !transferred {
                _ = state.takeParkedLoader(identifier)
                if let loader = parkedLoader.takeLoader() {
                    connection.completeQueuedExistingLoaderResume(loader, claim.loadParameters.take())
                }
                transferred = true
            }
            // If transferred and the identifiers match: a duplicate from the correct process, ignored.
        }
    }

    @cxx
    @implementation
    @MainActor
    func claimLoaderAwaitingWebProcessTransfer(
        _ identifier: WebKit.NetworkResourceLoadIdentifier,
        _ caller: WebKit.NetworkConnectionToWebProcess,
        _ loadParameters: WebKit.NetworkResourceLoadParametersArgument
    ) -> WebKit.NetworkSession.LoaderAwaitingWebProcessTransferOutcome {
        let state = state
        guard let parkedLoader = state.parkedLoaders[identifier.toUInt64()] else {
            preconditionFailure("The claimed loader is not parked")
        }
        let callerWebProcess = caller.webProcessIdentifier()
        guard let destination = parkedLoader.destinationWebProcess else {
            guard parkedLoader.pendingClaims.count < maximumPendingLoaderClaims else {
                return .PendingClaimsFull
            }
            parkedLoader.pendingClaims.append(
                PendingLoaderClaim(
                    webProcess: callerWebProcess,
                    connectionToken: caller.swiftStateToken(),
                    loadParameters: loadParameters
                )
            )
            return .Pending
        }
        guard destination.toUInt64() == callerWebProcess.toUInt64() else {
            return .WrongCaller
        }
        _ = state.takeParkedLoader(identifier)
        if let loader = parkedLoader.takeLoader() {
            caller.completeQueuedExistingLoaderResume(loader, loadParameters.take())
        }
        return .Success
    }

    @cxx
    @implementation
    @MainActor
    func takeParkedLoaderForOriginalProcess(
        _ identifier: WebKit.NetworkResourceLoadIdentifier
    ) -> WebKit.RefPtrNetworkResourceLoader {
        WebKit.RefPtrNetworkResourceLoader(state.takeParkedLoader(identifier)?.takeLoader())
    }

    @cxx
    @implementation
    @MainActor
    func removeLoaderWaitingWebProcessTransfer(_ identifier: WebKit.NetworkResourceLoadIdentifier) {
        state.takeParkedLoader(identifier)?.takeLoader()?.abort()
    }

    @cxx
    @implementation
    @MainActor
    func loadersAwaitingWebProcessTransferCount() -> Int {
        state.parkedLoaders.count
    }

    @cxx
    @implementation
    @MainActor
    func hasLoaderAwaitingWebProcessTransfer(_ identifier: WebKit.NetworkResourceLoadIdentifier) -> Bool {
        state.parkedLoaders[identifier.toUInt64()] != nil
    }
}

#if ENABLE_IPC_TESTING_API
extension WebKit.NetworkSession {
    @cxx
    @implementation
    @MainActor
    func addSyntheticLoaderAwaitingWebProcessTransferForTesting(
        _ identifier: WebKit.NetworkResourceLoadIdentifier,
        _ destination: WebCore.ProcessIdentifier
    ) -> Bool {
        let state = state
        guard state.parkedLoaders[identifier.toUInt64()] == nil else {
            return false
        }
        let parkedLoader = ParkedNetworkResourceLoader(loader: nil)
        parkedLoader.destinationWebProcess = destination
        state.parkedLoaders[identifier.toUInt64()] = parkedLoader
        return true
    }

    @cxx
    @implementation
    @MainActor
    func removeSyntheticLoaderAwaitingWebProcessTransferForTesting(_ identifier: WebKit.NetworkResourceLoadIdentifier) {
        _ = state.takeParkedLoader(identifier)
    }
}
#endif

// MARK: Resource load statistics

extension WebKit.NetworkSession {
    @cxx
    @implementation
    @MainActor
    func setTrackingPreventionEnabled(_ enabled: Bool) {
        assert(!m_isInvalidated)
        let isCurrentlyEnabled = resourceLoadStatisticsStore != nil
        if isCurrentlyEnabled == enabled {
            return
        }

        WebKit.LogChannel.Storage().releaseLog
            .log(
                "\(self.logIdentifier().description, privacy: .public) - NetworkSession::setTrackingPreventionEnabled: sessionID=\(self.m_sessionID.toUInt64(), privacy: .public), enabled=\(enabled ? 1 : 0, privacy: .public)"
            )

        WebKit.NetworkProcess.singleton().protectedStorageSession(m_sessionID).get()?.setTrackingPreventionEnabled(enabled)
        guard enabled else {
            destroyResourceLoadStatistics(.init(consuming: .init {}))
            return
        }

        let isEphemeral: WebCore.ResourceLoadStatistics.IsEphemeral = m_sessionID.isEphemeral() ? .Yes : .No
        let resourceLoadStatistics = WebKit.WebResourceLoadStatisticsStore.create(
            self,
            m_resourceLoadStatisticsDirectory,
            m_shouldIncludeLocalhostInResourceLoadStatistics,
            isEphemeral
        )
        let store = resourceLoadStatistics.get()
        m_resourceLoadStatistics = .init(store)
        if !m_sessionID.isEphemeral() {
            store.populateMemoryStoreFromDisk()
        }
        if m_enableResourceLoadStatisticsDebugMode == .Yes {
            store.setResourceLoadStatisticsDebugMode(true)
        }
        // This should always be forwarded since debug mode may be enabled at runtime.
        if !m_resourceLoadStatisticsManualPrevalentResource.isEmpty() {
            store.setPrevalentResourceForDebugMode(m_resourceLoadStatisticsManualPrevalentResource)
        }
        forwardResourceLoadStatisticsSettings()
    }

    @cxx
    @implementation
    @MainActor
    func forwardResourceLoadStatisticsSettings() {
        guard let store = resourceLoadStatisticsStore else {
            preconditionFailure("The session has no resource load statistics store")
        }
        store.setThirdPartyCookieBlockingMode(m_thirdPartyCookieBlockingMode)
        store.setSameSiteStrictEnforcementEnabled(m_sameSiteStrictEnforcementEnabled)
        store.setFirstPartyWebsiteDataRemovalMode(m_firstPartyWebsiteDataRemovalMode)
        store.setStandaloneApplicationDomain(m_standaloneApplicationDomain)
        store.setPersistedDomains(persistedDomainsVector())
    }

    @cxx
    @implementation
    @MainActor
    func destroyResourceLoadStatistics(_ reply: WebKit.NetworkSession.VoidReply) {
        guard let store = resourceLoadStatisticsStore else {
            var completionHandler = reply.take()
            completionHandler()
            return
        }
        store.didDestroyNetworkSession(consuming: reply.take())
        m_resourceLoadStatistics = .init()
    }

    @cxx
    @implementation
    @MainActor
    func setPersistedDomains(_ domains: WebKit.NetworkLoaderRegistrableDomainSet) {
        m_persistedDomains = domains
        resourceLoadStatisticsStore?.setPersistedDomains(persistedDomainsVector())
    }
}

// MARK: Website data

extension WebKit.NetworkSession {
    // Deletes the website data of the given domains, after making their cookies same-site strict first.
    @cxx
    @implementation
    @MainActor
    func deleteAndRestrictWebsiteDataForRegistrableDomains(
        _ dataTypes: WebKit.NetworkSession.WebsiteDataTypes,
        _ domains: WebKit.RegistrableDomainsToDeleteOrRestrictWebsiteDataFor,
        _ reply: WebKit.NetworkSession.RegistrableDomainSetReply
    ) {
        var domains = domains
        if let storageSession = WebKit.NetworkProcess.singleton().protectedStorageSession(m_sessionID).get() {
            for domain in domains.domainsToEnforceSameSiteStrictFor {
                storageSession.setAllCookiesToSameSiteStrict(domain, consuming: .init {})
            }
        }
        domains.domainsToEnforceSameSiteStrictFor.clear()
        WebKit.NetworkProcess.singleton()
            .deleteAndRestrictWebsiteDataForRegistrableDomains(
                m_sessionID,
                dataTypes,
                consuming: domains,
                consuming: reply.take()
            )
    }
}

// The session's website data query, bundle identifiers, navigation preloaders and background fetches.
extension WebKit.NetworkSession {
    @cxx
    @implementation
    @MainActor
    func registrableDomainsWithWebsiteData(
        _ dataTypes: WebKit.NetworkSession.WebsiteDataTypes,
        _ reply: WebKit.NetworkSession.RegistrableDomainSetReply
    ) {
        WebKit.NetworkProcess.singleton().registrableDomainsWithWebsiteData(m_sessionID, dataTypes, consuming: reply.take())
    }

    @cxx
    @implementation
    func attributedBundleIdentifierFromPageIdentifier(_ identifier: WebKit.WebPageProxyIdentifier) -> WTF.String {
        m_attributedBundleIdentifierFromPageIdentifiers.get(identifier)
    }

    @cxx
    @implementation
    func removeNavigationPreloaderTask(_ task: WebKit.ServiceWorkerFetchTask) {
        removeNavigationPreloader(task.fetchIdentifier())
    }

    // Safety: the map is the session's own member, changed only on the session's thread, and remove() drops the weak
    // reference by key without dereferencing the task.
    private func removeNavigationPreloader(_ identifier: WebCore.FetchIdentifier) {
        _ = unsafe m_navigationPreloaders.remove(identifier)
    }

    @cxx
    @implementation
    func createBackgroundFetchStore() -> WebKit.RefBackgroundFetchStore {
        WebKit.RefBackgroundFetchStore(backgroundFetchStore())
    }

    // Safety: ensureBackgroundFetchStore() returns a reference to the store the session holds in a RefPtr until it is
    // destroyed, and the store is reference counted, so the value returned here retains it before the call returns.
    private func backgroundFetchStore() -> WebKit.BackgroundFetchStoreImpl {
        unsafe ensureBackgroundFetchStore()
    }

    @cxx
    @implementation
    func getAllBackgroundFetchIdentifiers(_ reply: WebKit.NetworkSession.StringVectorReply) {
        backgroundFetchStore().getAllBackgroundFetchIdentifiers(consuming: reply.take())
    }

    @cxx
    @implementation
    func getBackgroundFetchState(_ identifier: WTF.String, _ reply: WebKit.NetworkSession.BackgroundFetchStateReply) {
        backgroundFetchStore().getBackgroundFetchState(identifier, consuming: reply.take())
    }

    @cxx
    @implementation
    func abortBackgroundFetch(_ identifier: WTF.String, _ reply: WebKit.NetworkSession.VoidReply) {
        backgroundFetchStore().abortBackgroundFetch(identifier, consuming: reply.take())
    }

    @cxx
    @implementation
    func pauseBackgroundFetch(_ identifier: WTF.String, _ reply: WebKit.NetworkSession.VoidReply) {
        backgroundFetchStore().pauseBackgroundFetch(identifier, consuming: reply.take())
    }

    @cxx
    @implementation
    func resumeBackgroundFetch(_ identifier: WTF.String, _ reply: WebKit.NetworkSession.VoidReply) {
        backgroundFetchStore().resumeBackgroundFetch(identifier, consuming: reply.take())
    }

    @cxx
    @implementation
    func clickBackgroundFetch(_ identifier: WTF.String, _ reply: WebKit.NetworkSession.VoidReply) {
        backgroundFetchStore().clickBackgroundFetch(identifier, consuming: reply.take())
    }
}
