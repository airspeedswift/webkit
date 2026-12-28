// Copyright (C) 2014-2026 Apple Inc. All rights reserved.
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

#if WTF_PLATFORM_COCOA
import Foundation
#endif

// Every port compiles this extension. Its members are in this file because NetworkProcess's SWIFT_PRIVATE_FILEID names it,
// which lets them reach its private members.
@MainActor
extension WebKit.NetworkProcess {
    /// Registers the scheme as secure, in the process-wide registry.
    @cxx
    @implementation
    func registerURLSchemeAsSecure(_ scheme: WTF.String) {
        WebCore.LegacySchemeRegistry.registerURLSchemeAsSecure(scheme)
    }

    /// Registers the scheme as one whose loads bypass Content Security Policy, in the process-wide registry.
    @cxx
    @implementation
    func registerURLSchemeAsBypassingContentSecurityPolicy(_ scheme: WTF.String) {
        WebCore.LegacySchemeRegistry.registerURLSchemeAsBypassingContentSecurityPolicy(scheme)
    }

    /// Registers the scheme as local, in the process-wide registry.
    @cxx
    @implementation
    func registerURLSchemeAsLocal(_ scheme: WTF.String) {
        WebCore.LegacySchemeRegistry.registerURLSchemeAsLocal(scheme)
    }

    /// Turns Private Click Measurement on or off for the process.
    @cxx
    @implementation
    func setPrivateClickMeasurementEnabled(_ enabled: Bool) {
        m_privateClickMeasurementEnabled = enabled
    }

    /// Whether Private Click Measurement is on for the process.
    @cxx
    @implementation
    func privateClickMeasurementEnabled() -> Bool {
        m_privateClickMeasurementEnabled
    }

    #if HAVE_ENHANCED_SECURITY_LINKS
    /// Whether Enhanced Security Links are on for the process.
    @cxx
    @implementation
    func isEnhancedSecurityLinksEnabled() -> Bool {
        m_isEnhancedSecurityLinksEnabled
    }
    #endif

    /// Lets Web Inspector inspect the session's service workers, or not, if the session exists.
    @cxx
    @implementation
    func setInspectionForServiceWorkersAllowed(_ sessionID: PAL.SessionID, _ inspectable: Bool) {
        networkSession(sessionID)?.setInspectionForServiceWorkersAllowed(inspectable)
    }

    /// Lets the sessions drop what they can, unless memory pressure handling is suppressed.
    @cxx
    @implementation
    func lowMemoryHandler(_ critical: WTF.Critical) {
        if m_suppressMemoryPressureHandler {
            return
        }
        WTF.releaseFastMallocFreeMemory()
        forEachNetworkSession(.init({ session in session.lowMemoryHandler(critical) }))
    }

    /// Lets the session trust the certificate chain, for local Private Click Measurement tests, if the session exists.
    @cxx
    @implementation
    func allowTLSCertificateChainForLocalPCMTesting(_ sessionID: PAL.SessionID, _ certificateInfo: WebCore.CertificateInfo) {
        networkSession(sessionID)?.allowTLSCertificateChainForLocalPCMTesting(certificateInfo)
    }

    /// A random delay in [10 ms, 110 ms) before a load to a closed port fails.
    @cxx
    @implementation
    static func randomClosedPortDelay() -> WTF.Seconds {
        WTF.Seconds(0.010 + WTF.cryptographicallyRandomUnitInterval() * 0.100)
    }

    /// Whether the web process may use the URL's registrable domain as a first party for cookies.
    @cxx
    @implementation
    func allowsFirstPartyForCookies(_ processIdentifier: WebCore.ProcessIdentifier, _ firstParty: WTF.URL) -> Bool {
        allowsFirstPartyForCookies(processIdentifier, WebCore.RegistrableDomain(firstParty))
    }

    /// Lets the web process use the site, and its registrable domain, as a first party for cookies, then replies.
    func addAllowedFirstPartyForCookies(
        connection: IPC.Connection,
        processIdentifier: IPCTypes.ProcessIdentifier,
        firstPartyForCookies: CxxDecodedArguments.NetworkProcess.AddAllowedFirstPartyForCookiesFirstPartyForCookies,
        loadedWebArchive: IPCTypes.LoadedWebArchive,
        reply: consuming NetworkProcessAddAllowedFirstPartyForCookiesReply
    ) {
        let processIdentifier = WebCore.ProcessIdentifier(processIdentifier.rawValue)
        let firstPartyForCookies = IPC.CxxDecodedTakers.NetworkProcess.takeDecoded(firstPartyForCookies)
        // Record every site that has a real scheme. Site::isEmpty() is not the test to use here: it reports the
        // registrable domain, which RegistrableDomain sets to "nullOrigin" for any empty host, so it is true for a
        // file: or custom-scheme first party as well as for an opaque one. Site::protocol() is empty only for the
        // invalidProtocol sentinel an opaque origin collapses to, which is the one case worth dropping.
        if !siteProtocolIsEmpty(firstPartyForCookies) {
            addAllowedFirstPartySite(processIdentifier, firstPartyForCookies)
        }
        // The completion handler sends the reply, the one time it is called.
        var pending = Optional(reply)
        addAllowedFirstPartyDomainForCookies(
            processIdentifier,
            consuming: registrableDomainOfSite(firstPartyForCookies),
            loadedWebArchive == .yes ? .Yes : .No,
            consuming: .init { pending.take()?.send() }
        )
    }

    /// Publishes whether any web process is streaming media, at most once in ten seconds, on Cocoa; elsewhere it does nothing.
    func notifyMediaStreamingActivity(connection: IPC.Connection, activity: Bool) {
        #if WTF_PLATFORM_COCOA
        publishMediaStreamingActivity(activity)
        #endif
    }
}

/// Whether the site's scheme is empty.
private func siteProtocolIsEmpty(_ site: borrowing WebCore.Site) -> Bool {
    // The site is borrowed for the call, so the reference its accessor returns is valid while it is read.
    #if compiler(>=6.2) && hasFeature(ImportUnsafeCxxMethodsAsAlwaysUnsafe)
    unsafe site.protocol().pointee.isEmpty() // read while the caller holds the site
    #else
    unsafe site.__protocolUnsafe().pointee.isEmpty() // read while the caller holds the site
    #endif
}

/// A copy of the site's registrable domain.
private func registrableDomainOfSite(_ site: borrowing WebCore.Site) -> WebCore.RegistrableDomain {
    // The site is borrowed for the call, so the reference its accessor returns is valid while the value is copied out.
    #if compiler(>=6.2) && hasFeature(ImportUnsafeCxxMethodsAsAlwaysUnsafe)
    unsafe site.domain().pointee // copied out while the caller holds the site
    #else
    unsafe site.__domainUnsafe().pointee // copied out while the caller holds the site
    #endif
}

#if WTF_PLATFORM_COCOA

@MainActor
extension WebKit.NetworkProcess {
    /// Drops the proxy configurations of the session, if it exists.
    @cxx
    @implementation
    func clearProxyConfigData(_ sessionID: PAL.SessionID) {
        networkSession(sessionID)?.clearProxyConfigData()
    }

    /// Deletes the hosts from the session's HSTS store, if the session is a Cocoa one.
    ///
    /// Main thread only, which Swift does not check. This extension is on the main actor.
    @cxx
    @implementation
    func deleteHSTSCacheForHostNames(_ sessionID: PAL.SessionID, _ hostNames: WebKit.StringVector) {
        guard let storage = WebKit.networkSessionCocoaForSessionID(sessionID)?.hstsStorage else {
            return
        }
        for index in 0..<hostNames.size() {
            storage.resetHSTS(forHost: hostNames[index].createNSString().get())
        }
    }

    /// Forgets the HSTS hosts the session learned since the time, if the session is a Cocoa one.
    ///
    /// Main thread only, which Swift does not check. This extension is on the main actor.
    @cxx
    @implementation
    func clearHSTSCache(_ sessionID: PAL.SessionID, _ modifiedSince: WTF.WallTime) {
        WebKit.networkSessionCocoaForSessionID(sessionID)?.hstsStorage?
            .resetHSTSHosts(since: Date(timeIntervalSince1970: modifiedSince.secondsSinceEpoch().value()))
    }

    /// Saves the session's cookies and then calls the handler on the main run loop.
    ///
    /// With no session it calls the handler at once. Main thread only, which Swift does not check. This extension is on the main actor.
    @cxx
    @implementation
    func platformFlushCookies(_ sessionID: PAL.SessionID, _ completion: WebKit.VoidCompletionHandlerArgument) {
        assert(WTF.hasProcessPrivilege(.CanAccessRawCookies))
        guard let networkStorageSession = storageSession(sessionID) else {
            var handler = completion.take()
            handler()
            return
        }
        // CFNetwork may call the save's block on a background queue, so the handler is called from the main run loop.
        let box = MainThreadVoidHandler(completion)
        networkStorageSession.nsCookieStorage().get()?
            ._saveCookies {
                WTF.callOnMainRunLoopWithBlock {
                    // Safety: callOnMainRunLoopWithBlock runs this on the main run loop, the main thread.
                    MainActor.assumeIsolated {
                        box.call()
                    }
                }
            }
    }

    /// The audit token of the process that launched this one, where the platform uses it; nil otherwise.
    @cxx
    @implementation
    func sourceApplicationAuditToken() -> WebKit.NetworkProcess.OptionalAuditToken {
        #if USE_SOURCE_APPLICATION_AUDIT_DATA
        assert(parentProcessConnection() != nil)
        guard let connection = parentProcessConnection() else {
            return WebKit.NetworkProcess.OptionalAuditToken()
        }
        return connection.getAuditToken()
        #else
        return WebKit.NetworkProcess.OptionalAuditToken()
        #endif
    }

    /// The UI process's bundle identifier, or this process's main bundle's if the UI process did not give one.
    @cxx
    @implementation
    func uiProcessBundleIdentifier() -> WTF.String {
        if m_uiProcessBundleIdentifier.isNull() {
            m_uiProcessBundleIdentifier = WTF.String(CFBundleGetIdentifier(CFBundleGetMainBundle()))
        }
        return m_uiProcessBundleIdentifier
    }
}

/// The `WebKitEnableHTTPPipelining` application preference, or nil if it is unset or not a boolean.
private func httpPipeliningPreference() -> Bool? {
    var keyExistsAndHasValidFormat: DarwinBoolean = false
    // The out-parameter is a local that outlives the call, which writes it once, before the call returns.
    let prefValue = unsafe CFPreferencesGetAppBooleanValue(
        "WebKitEnableHTTPPipelining" as CFString,
        kCFPreferencesCurrentApplication,
        &keyExistsAndHasValidFormat
    )
    return keyExistsAndHasValidFormat.boolValue ? prefValue : nil
}

/// Sets CFNetwork's connection limits for the network process and reads the pipelining preference, as
/// `initializeNetworkSettings` did; `NetworkProcess::platformInitializeNetworkProcessCocoa` calls it once.
@_expose(Cxx)
func networkProcessInitializeNetworkSettings() {
    let preferredConnectionCount: Int32 = 6

    _CFNetworkHTTPConnectionCacheSetLimit(kHTTPLoadWidth, preferredConnectionCount)

    if let prefValue = httpPipeliningPreference() {
        WebCore.ResourceRequest.setHTTPPipeliningEnabled(prefValue)
    }

    if WebCore.ResourceRequest.resourcePrioritiesEnabled() {
        let fastLaneConnectionCount: Int32 = 1

        _CFNetworkHTTPConnectionCacheSetLimit(
            kHTTPPriorityNumLevels,
            Int32(truncatingIfNeeded: WebCore.resourceLoadPriorityCount)
        )
        _CFNetworkHTTPConnectionCacheSetLimit(
            kHTTPMinimumFastLanePriority,
            Int32(truncatingIfNeeded: WebCore.toPlatformRequestPriority(WebCore.ResourceLoadPriority.Medium))
        )
        _CFNetworkHTTPConnectionCacheSetLimit(kHTTPNumFastLanes, fastLaneConnectionCount)
    }
}

/// Replaces the shared URL cache with one of no capacity, so nothing creates a default one on disk later.
///
/// `NetworkProcess::platformInitializeNetworkProcessCocoa` calls it once, in the place its own lines were.
@_expose(Cxx)
func networkProcessDisableSharedURLCache() {
    URLCache.shared = URLCache(memoryCapacity: 0, diskCapacity: 0, diskPath: nil)
}

private let mediaStreamingActivityLog = os.Logger(subsystem: "com.apple.WebKit", category: "IPC")

/// The published media streaming activity of this process, kept where the main thread reads it: the network process is a singleton.
///
/// The notification token is the process's own member, which its destructor cancels.
@MainActor
private enum MediaStreamingActivity {
    static let notificationName = "com.apple.WebKit.mediaStreamingActivity"
    // Every observer of that notification is woken up by it, so the published state is rate-limited:
    // content toggling streaming rapidly gets coalesced into the state it settles on.
    static let notificationInterval = SuspendingClock.Duration.seconds(10)

    static var lastNotificationTime: SuspendingClock.Instant?
    static var notified: Bool?
    static var pending: Bool?
    static var flushScheduled = false

    static func logFailure(_ function: String, _ status: UInt32) {
        mediaStreamingActivityLog.error(
            "\(function, privacy: .public)() for \(notificationName) failed with status (\(Int32(bitPattern: status))) 0x\(status, format: .hex(uppercase: true))"
        )
    }
}

@MainActor
extension WebKit.NetworkProcess {
    /// Publishes whether any web process is streaming media, at most once in ten seconds.
    private func publishMediaStreamingActivity(_ activity: Bool) {
        typealias State = MediaStreamingActivity
        if State.notified == activity {
            State.pending = nil
            return
        }
        if State.notified != nil, let last = State.lastNotificationTime {
            let remaining = State.notificationInterval - last.duration(to: .now)
            if remaining > .zero {
                State.pending = activity
                if State.flushScheduled {
                    return
                }
                State.flushScheduled = true
                let (seconds, attoseconds) = remaining.components
                WTF.RunLoop.mainSingleton()
                    .dispatchAfter(
                        WTF.Seconds(Double(seconds) + Double(attoseconds) * 1e-18),
                        consuming: .init({
                            // Safety: the main run loop's dispatchAfter runs this on the main thread.
                            MainActor.assumeIsolated {
                                State.flushScheduled = false
                                if let pending = State.pending {
                                    State.pending = nil
                                    self.publishMediaStreamingActivity(pending)
                                }
                            }
                        })
                    )
                return
            }
        }
        State.pending = nil

        if m_mediaStreamingActivitityToken == NOTIFY_TOKEN_INVALID {
            var token = NOTIFY_TOKEN_INVALID
            // The out-parameter is a local that outlives the call, which writes it once, before the call returns.
            let status = unsafe notify_register_check(State.notificationName, &token)
            if status != NOTIFY_STATUS_OK || token == NOTIFY_TOKEN_INVALID {
                State.logFailure("notify_register_check", status)
                return
            }
            m_mediaStreamingActivitityToken = token
        }
        var status = notify_set_state(m_mediaStreamingActivitityToken, activity ? 1 : 0)
        if status != NOTIFY_STATUS_OK {
            State.logFailure("notify_set_state", status)
            return
        }
        State.notified = activity
        State.lastNotificationTime = .now
        // The name is a C string Swift makes for the call, which does not keep it.
        status = unsafe notify_post(State.notificationName)
        if status != NOTIFY_STATUS_OK {
            State.logFailure("notify_post", status)
        }
    }
}

/// Owns the handler a closure that runs on another thread reaches, which only the main thread takes it out of.
@MainActor
final class MainThreadVoidHandler {
    private let completion: WebKit.VoidCompletionHandlerArgument

    init(_ completion: WebKit.VoidCompletionHandlerArgument) {
        self.completion = completion
    }

    /// Takes the handler out and calls it.
    ///
    /// A second call crashes, as a second call of the handler does.
    func call() {
        var handler = completion.take()
        handler()
    }
}

#endif
