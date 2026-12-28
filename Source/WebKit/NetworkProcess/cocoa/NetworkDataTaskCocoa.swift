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
import WebKit_Internal

/// The session wrapper whose task map holds a data task, held weakly.
///
/// The wrapper is gone, and the lookup gives nil, once its session set went away.
private struct NetworkDataTaskState: Sendable {
    weak var sessionWrapper: SessionWrapper?
}

private let networkDataTaskStates = StateTable<NetworkDataTaskState>()

extension WebKit.NetworkDataTaskCocoa {
    fileprivate var sessionWrapper: SessionWrapper? {
        networkDataTaskStates.withState(for: swiftKey()) { $0.sessionWrapper } ?? nil
    }

    /// Finds the session wrapper for the task's page, first-party domain and credential policy.
    ///
    /// The constructor calls this before anything else; the caller makes the domain from the request.
    @cxx
    @implementation
    func initializeState(
        _ networkSession: WebKit.NetworkSessionCocoa,
        _ pageID: WebKit.OptionalWebPageProxyIdentifier,
        _ firstPartyDomain: WebCore.RegistrableDomain,
        _ firstPartyDomainString: WTF.String,
        _ storedCredentialsPolicy: WebCore.StoredCredentialsPolicy,
        _ navigatingToAppBoundDomain: WebKit.OptionalNavigatingToAppBoundDomain
    ) {
        let sessionWrapper = networkSession.sessionWrapperForTask(
            pageID,
            firstPartyDomain: firstPartyDomain,
            firstPartyDomainString: firstPartyDomainString,
            storedCredentialsPolicy,
            navigatingToAppBoundDomain
        )
        networkDataTaskStates.insert(for: swiftKey()) { NetworkDataTaskState(sessionWrapper: sessionWrapper) }
    }

    /// Takes the task out of its session's map, if both its task and the wrapper still exist.
    ///
    /// The map's weak pointer to the task is not checked: reading it needs a strong pointer to the object that is
    /// being destroyed, which Swift does not take.
    @cxx
    @implementation
    static func destroyState(_ swiftKey: UInt64, _ hasTask: Bool, _ taskIdentifier: Int) {
        let state = networkDataTaskStates.take(for: swiftKey)
        guard hasTask else {
            return
        }
        guard let sessionWrapper = state?.sessionWrapper else {
            return
        }
        let contained = sessionWrapper.withTaskMaps { $0.dataTaskMap.removeValue(forKey: taskIdentifier) != nil }
        precondition(contained)
    }

    /// Adds the task to its session's map once its URL session task exists.
    @cxx
    @implementation
    func registerDataTask() {
        guard let identifier = task()?.taskIdentifier, let sessionWrapper else {
            preconditionFailure("A data task's URL session task is made on its session.")
        }
        let isNewEntry = sessionWrapper.withTaskMaps { maps in
            if maps.dataTaskMap[identifier] != nil {
                return false
            }
            maps.dataTaskMap[identifier] = WebKit.networkDataTaskCocoaWeakPtr(self)
            return true
        }
        precondition(isNewEntry)
    }

    /// The constructor's request edits that need the stored credentials: the URL's own, or the session's for the
    /// partition, the basic authorization header they give, and the cookie opt-out of a file URL without a first party.
    @cxx
    @implementation
    func prepareRequest(
        _ requestIn: WebCore.ResourceRequest,
        _ url: WTF.URL,
        _ storedCredentialsPolicy: WebCore.StoredCredentialsPolicy,
        _ firstPartyDomainIsEmpty: Bool
    ) -> WebCore.ResourceRequest {
        var request = requestIn
        var initialCredential = WebCore.Credential()
        if storedCredentialsPolicy == .Use && url.protocolIsInHTTPFamily() {
            let user = url.user()
            let password = url.password()
            request.removeCredentials()
            if let storageSession = WebKit.networkSessionOfTask(self)?.networkStorageSession() {
                let partition = WebKit.partitionOfTask(self)
                let strippedURL = requestURL(request)
                if user.isEmpty() && password.isEmpty() {
                    initialCredential = storedCredential(storageSession, partition, strippedURL)
                } else {
                    store(WebCore.Credential(user, password, .None), in: storageSession, partition, strippedURL)
                }
            }
            setInitialAuthentication(user, password, initialCredential)
        }

        if !initialCredential.isEmpty() && !request.hasHTTPHeaderField(.Authorization) {
            // FIXME: Support Digest authentication, and Proxy-Authorization.
            request.setHTTPHeaderField(.Authorization, initialCredential.serializationForBasicAuthorizationHeader())
        }

        if firstPartyDomainIsEmpty && !WebKit.NetworkSessionCocoa.allowsLegacyCookieAccessFromFileURL(request) {
            request.setAllowCookies(false)
        }
        return request
    }

    /// What follows the URL session task's creation in the constructor: the host override and preconnect, which stay in
    /// C++, the task's registration and its priority.
    ///
    /// These set independent properties of the task, so their order among themselves, and against the cookie calls
    /// that stay in the constructor, is unobservable.
    @cxx
    @implementation
    func startTask(
        _ url: WTF.URL,
        _ priority: WebCore.ResourceLoadPriority,
        _ preconnectOnly: Bool
    ) {
        guard let task = task() else {
            preconditionFailure("A data task's URL session task exists when it starts.")
        }
        WebKit.networkDataTaskCocoaHostOverride(task, url)
        registerDataTask()
        if preconnectOnly {
            WebKit.networkDataTaskCocoaPreconnect(task)
        }
        if WebCore.ResourceRequest.resourcePrioritiesEnabled() {
            task.priority = networkDataTaskCocoaURLSessionTaskPriority(priority)
        }
    }

    /// Sets the URL session task's priority, when resource priorities are enabled.
    @cxx
    @implementation
    override func setPriority(_ priority: WebCore.ResourceLoadPriority) {
        guard WebCore.ResourceRequest.resourcePrioritiesEnabled() else {
            return
        }
        task()?.priority = networkDataTaskCocoaURLSessionTaskPriority(priority)
    }

    /// The URL session task's state.
    ///
    /// A task without one reports running, the state whose value is zero.
    @cxx
    @implementation
    override func state() -> WebKit.NetworkDataTask.State {
        guard let task = task() else {
            return .Running
        }
        switch task.state {
        case .running:
            return .Running
        case .suspended:
            return .Suspended
        case .canceling:
            return .Canceling
        case .completed:
            return .Completed
        @unknown default:
            return .Completed
        }
    }

    /// The URL session task's description, or the null string without a task.
    @cxx
    @implementation
    override func description() -> WTF.String {
        task().map { WTF.String($0.description) } ?? WTF.String()
    }

    /// Hands the pending download's sandbox extension to the download, leaving the task without one.
    @cxx
    @implementation
    func transferSandboxExtensionToDownload(_ download: WebKit.Download) {
        download.setSandboxExtension(consuming: m_sandboxExtension)
        m_sandboxExtension = .init()
    }

    /// The file name a client set, or else the response's.
    @cxx
    @implementation
    override func suggestedFilename() -> WTF.String {
        let storedName = storedSuggestedFilename()
        if !storedName.isEmpty() {
            return storedName
        }
        return responseSuggestedFilename()
    }

    /// The credential that answers a password-based challenge without asking the client, or the empty credential.
    ///
    /// It is the request URL's user and password, which answer one challenge and are cleared; the stored credential
    /// for the protection space, on a first try that the credential the request started with did not already make;
    /// or the challenge's proposal on a first try.
    @cxx
    @implementation
    func passwordBasedCredential(
        _ protectionSpace: WebCore.ProtectionSpace,
        _ proposedCredential: WebCore.Credential,
        _ previousFailureCount: UInt32,
        _ isUnauthorized: Bool,
        _ failureURL: WTF.URL
    ) -> WebCore.Credential {
        let usesStoredCredentials = storedCredentialsPolicy() == .Use
        let user = authenticationUser()
        let password = authenticationPassword()
        if !user.isEmpty() || !password.isEmpty() {
            clearAuthenticationUserAndPassword()
            return WebCore.Credential(user, password, usesStoredCredentials ? .ForSession : .None)
        }

        let isFirstTry = previousFailureCount == 0
        if usesStoredCredentials, let storageSession = WebKit.networkSessionOfTask(self)?.networkStorageSession() {
            let partition = WebKit.partitionOfTask(self)
            let initialCredential = initialCredential()
            if !initialCredential.isEmpty() || !isFirstTry {
                // The stored credential was not accepted, so it is not used again. Another task may have stored a
                // different one meanwhile, and this removes that.
                removeCredential(from: storageSession, partition, protectionSpace)
            }
            if isFirstTry {
                let credential = storedCredential(storageSession, partition, protectionSpace)
                if !credential.isEmpty() && !(credential == initialCredential) {
                    assert(credential.persistence() == .None)
                    if isUnauthorized {
                        // Stored back, which can make it the default for the URL's directory.
                        store(credential, in: storageSession, partition, protectionSpace, failureURL)
                    }
                    return credential
                }
            }
        }

        if isFirstTry && !proposedCredential.isEmpty() {
            return proposedCredential
        }
        return WebCore.Credential()
    }

    /// The redirect's request edits that need the stored credentials, before the client sees the request.
    ///
    /// The new URL's user and password are taken off it and kept for its first challenge. A cross-origin redirect
    /// loses the authorization and origin headers, and a no-cors load its compression dictionary. A same-origin
    /// redirect whose URL has no credentials of its own gets the session's credential for the URL.
    ///
    /// A top-level navigation's new URL is its first party for cookies. Without site isolation, so is the new URL of
    /// a subresource when both the redirect's URL and the new one have storage access under the request's first party.
    @cxx
    @implementation
    func prepareRedirectRequest(
        _ requestIn: WebCore.ResourceRequest,
        _ redirectURL: WTF.URL,
        _ redirectResponseIsNull: Bool
    ) -> WebCore.ResourceRequest {
        var request = requestIn
        let url = requestURL(request)
        let user = url.user()
        let password = url.password()
        var initialCredential = initialCredential()
        request.removeCredentials()

        if !WTF.protocolHostAndPortAreEqual(url, redirectURL) {
            // The network layer can carry these over from the request before the redirect.
            request.clearHTTPAuthorization()
            request.clearHTTPOrigin()
            // https://fetch.spec.whatwg.org/#http-network-compression-dictionary-fetch
            // To be added with https://github.com/whatwg/fetch/pull/1854
            // 3. If request's mode is "no-cors", then return the result of running fallback.
            // Only same-origin no-cors loads get here, and one that has left its origin stays opaque.
            dropNoCorsCompressionDictionary()
        } else if storedCredentialsPolicy() == .Use && user.isEmpty() && password.isEmpty() && !redirectResponseIsNull {
            if let storageSession = WebKit.networkSessionOfTask(self)?.networkStorageSession() {
                let credential = storedCredential(storageSession, WebKit.partitionOfTask(self), requestURL(request))
                if !credential.isEmpty() {
                    initialCredential = credential
                    // FIXME: Support Digest authentication, and Proxy-Authorization.
                    request.setHTTPHeaderField(.Authorization, credential.serializationForBasicAuthorizationHeader())
                }
            }
        }
        setInitialAuthentication(user, password, initialCredential)

        if isTopLevelNavigation() {
            request.setFirstPartyForCookies(requestURL(request))
        } else if !siteIsolationEnabled() {
            let firstPartyDomain = WebCore.RegistrableDomain(requestFirstPartyForCookies(request))
            if let storageSession = WebKit.networkSessionOfTask(self)?.networkStorageSession() {
                let newURL = requestURL(request)
                let redirectURLHasStorageAccess = storageSession.hasStorageAccess(
                    WebCore.RegistrableDomain(redirectURL),
                    firstPartyDomain,
                    frameID(),
                    webPageProxyID()
                )
                let newURLHasStorageAccess = storageSession.hasStorageAccess(
                    WebCore.RegistrableDomain(newURL),
                    firstPartyDomain,
                    frameID(),
                    webPageProxyID()
                )
                if redirectURLHasStorageAccess && newURLHasStorageAccess {
                    request.setFirstPartyForCookies(newURL)
                }
            }
        }
        return request
    }

    #if ENABLE_ADVANCED_PRIVACY_PROTECTIONS
    @cxx
    @implementation
    func configureSessionForAdvancedPrivacyProtections() {
        guard let sessionWrapper, let session = sessionWrapper.session else {
            preconditionFailure("A data task's session exists while its constructor runs.")
        }
        WebKit.configureForAdvancedPrivacyProtections(session)
        sessionWrapper.isConfiguredForAdvancedPrivacyProtections = true
    }
    #endif
}

// The C++ reference getters `url()`, `firstPartyForCookies()` and `credentialStorage()` import as unsafe pointers,
// and each is read inside one member that copies the value out or calls through it while its object is held by the
// caller.

/// The request's URL, copied.
private func requestURL(_ request: WebCore.ResourceRequest) -> WTF.URL {
    #if compiler(>=6.2) && hasFeature(ImportUnsafeCxxMethodsAsAlwaysUnsafe)
    unsafe request.url().pointee // copied out while the caller holds the request
    #else
    unsafe request.__urlUnsafe().pointee // copied out while the caller holds the request
    #endif
}

/// The request's first party for cookies, copied.
private func requestFirstPartyForCookies(_ request: WebCore.ResourceRequest) -> WTF.URL {
    #if compiler(>=6.2) && hasFeature(ImportUnsafeCxxMethodsAsAlwaysUnsafe)
    unsafe request.firstPartyForCookies().pointee // copied out while the caller holds the request
    #else
    unsafe request.__firstPartyForCookiesUnsafe().pointee // copied out while the caller holds the request
    #endif
}

/// The credential the storage session's credential storage has for a partition and URL.
private func storedCredential(
    _ storageSession: WebKit.NetworkStorageSession,
    _ partition: WTF.String,
    _ url: WTF.URL
) -> WebCore.Credential {
    #if compiler(>=6.2) && hasFeature(ImportUnsafeCxxMethodsAsAlwaysUnsafe)
    unsafe storageSession.credentialStorage().pointee.get(partition, url) // read while the caller holds the session
    #else
    unsafe storageSession.__credentialStorageUnsafe().pointee.get(partition, url) // read while the caller holds the session
    #endif
}

/// Stores the credential in the storage session's credential storage for a partition and URL.
private func store(
    _ credential: WebCore.Credential,
    in storageSession: WebKit.NetworkStorageSession,
    _ partition: WTF.String,
    _ url: WTF.URL
) {
    #if compiler(>=6.2) && hasFeature(ImportUnsafeCxxMethodsAsAlwaysUnsafe)
    // Written while the caller holds the session.
    _ = unsafe storageSession.credentialStorage().pointee.set(partition, credential, url)
    #else
    // Written while the caller holds the session.
    _ = unsafe storageSession.__credentialStorageUnsafe().pointee.set(partition, credential, url)
    #endif
}

/// The credential the storage session's credential storage has for a partition and protection space.
private func storedCredential(
    _ storageSession: WebKit.NetworkStorageSession,
    _ partition: WTF.String,
    _ protectionSpace: WebCore.ProtectionSpace
) -> WebCore.Credential {
    #if compiler(>=6.2) && hasFeature(ImportUnsafeCxxMethodsAsAlwaysUnsafe)
    // Read while the caller holds the session.
    unsafe storageSession.credentialStorage().pointee.get(partition, protectionSpace)
    #else
    // Read while the caller holds the session.
    unsafe storageSession.__credentialStorageUnsafe().pointee.get(partition, protectionSpace)
    #endif
}

/// Removes the credential the storage session's credential storage has for a partition and protection space.
private func removeCredential(
    from storageSession: WebKit.NetworkStorageSession,
    _ partition: WTF.String,
    _ protectionSpace: WebCore.ProtectionSpace
) {
    #if compiler(>=6.2) && hasFeature(ImportUnsafeCxxMethodsAsAlwaysUnsafe)
    // Written while the caller holds the session.
    unsafe storageSession.credentialStorage().pointee.remove(partition, protectionSpace)
    #else
    // Written while the caller holds the session.
    unsafe storageSession.__credentialStorageUnsafe().pointee.remove(partition, protectionSpace)
    #endif
}

/// Stores the credential in the storage session's credential storage for a partition and protection space, and as
/// the default for the URL's directory.
private func store(
    _ credential: WebCore.Credential,
    in storageSession: WebKit.NetworkStorageSession,
    _ partition: WTF.String,
    _ protectionSpace: WebCore.ProtectionSpace,
    _ url: WTF.URL
) {
    #if compiler(>=6.2) && hasFeature(ImportUnsafeCxxMethodsAsAlwaysUnsafe)
    // Written while the caller holds the session.
    unsafe storageSession.credentialStorage().pointee.set(partition, credential, protectionSpace, url)
    #else
    // Written while the caller holds the session.
    unsafe storageSession.__credentialStorageUnsafe().pointee.set(partition, credential, protectionSpace, url)
    #endif
}

private func protections(_ raw: UInt16, contain flag: WebCore.AdvancedPrivacyProtections) -> Bool {
    raw & flag.rawValue != 0
}

/// Sets the request properties that the advanced privacy protections select, for `OptionSet::toRaw()` of the policy.
@_expose(Cxx)
func networkDataTaskCocoaEnableAdvancedPrivacyProtections(
    _ request: NSMutableURLRequest,
    _ policy: UInt16
) {
    #if HAVE_SYSTEM_SUPPORT_FOR_ADVANCED_PRIVACY_PROTECTIONS
    if protections(policy, contain: .EnhancedNetworkPrivacy) {
        request._useEnhancedPrivacyMode = true
    }
    if protections(policy, contain: .BaselineProtections)
        && WebKit.networkDataTaskCocoaShouldBlockTrackersForThirdPartyCloaking(request)
    {
        request._blockTrackers = true
    }
    #endif
}

/// The request properties the constructor sets on its mutable copy before the sniffing policies: the privacy proxy's,
/// the advanced privacy protections', private access tokens and the app privacy report's attribution.
@_expose(Cxx)
func networkDataTaskCocoaConfigureRequest(
    _ request: NSMutableURLRequest,
    _ policy: UInt16,
    _ allowPrivacyProxy: Bool,
    _ failClosedForUnreachableNonMainHosts: Bool,
    _ allowPrivateAccessTokensForThirdParty: Bool,
    _ isAppInitiated: Bool
) {
    if failClosedForUnreachableNonMainHosts {
        request._privacyProxyFailClosedForUnreachableNonMainHosts = true
    }

    if !allowPrivacyProxy {
        request._prohibitPrivacyProxy = true
    }

    #if ENABLE_ADVANCED_PRIVACY_PROTECTIONS
    networkDataTaskCocoaEnableAdvancedPrivacyProtections(request, policy)
    #endif

    #if HAVE_STRICT_FAIL_CLOSED
    if protections(policy, contain: .StrictFailClosed) {
        request._privacyProxyStrictFailClosed = true
    }
    #endif

    if protections(policy, contain: .FailClosedForUnreachableHosts) {
        request._privacyProxyFailClosedForUnreachableHosts = true
    }

    if protections(policy, contain: .FailClosedForAllHosts) {
        request._privacyProxyFailClosed = true
    }

    if protections(policy, contain: .WebSearchContent) {
        request._isWebSearchContent = true
    }

    if allowPrivateAccessTokensForThirdParty {
        request._allowPrivateAccessTokensForThirdParty = true
    }

    #if ENABLE_APP_PRIVACY_REPORT
    request.attribution = isAppInitiated ? .developer : .user
    #endif
}

extension WebKit.NetworkDataTaskCocoa {
    /// Pings the connection of a preconnect task.
    ///
    /// The handler gets the round trip time, or an error if the connection is not valid. The C++ override builds the
    /// handler, with its finalizer, so that dropping it is the error.
    ///
    /// The handler is called inside the SDK's blocks, on whatever queue CFNetwork reports on, which the C++ override
    /// allows (`CompletionHandlerCallThread::AnyThread`). The blocks hold the handler's holder, so the handler is
    /// dropped, and its finalizer runs, once the SDK has released them uncalled. The URL crosses to that queue as a
    /// Swift string, never as the main thread's `WTF.String`.
    @MainActor
    @cxx
    @implementation
    func setH2PingCallbackSwift(_ completion: WebKit.H2PingHandlerArgument, _ urlString: WTF.String) {
        let url: Swift.String? = urlString.isNull() ? nil : urlString.description
        let holder = NetworkDataTaskH2PingHandlerHolder(completion)
        task()?
            .getUnderlyingHTTPConnectionInfo { connectionInfo in
                guard let connectionInfo, connectionInfo.isValid else {
                    holder.withLock { completion in
                        var handler = completion.take()
                        WebKit.callH2PingHandlerWithError(&handler, url.map { WTF.String($0) } ?? WTF.String())
                    }
                    return
                }
                connectionInfo.sendPing { _, interval in
                    holder.withLock { completion in
                        var handler = completion.take()
                        WebKit.callH2PingHandler(&handler, interval)
                    }
                }
            }
    }
}

/// The `NSURLSessionTask` priority of a resource load priority.
@_expose(Cxx)
func networkDataTaskCocoaURLSessionTaskPriority(_ priority: WebCore.ResourceLoadPriority) -> Float {
    switch priority {
    case .VeryLow:
        return 0
    case .Low:
        return 0.25
    case .Medium:
        return 0.5
    case .High:
        return 0.75
    case .VeryHigh:
        return 1
    // An unknown priority gets NSURLSessionTaskPriorityDefault.
    @unknown default:
        assertionFailure()
        return 0.5
    }
}

/// The URLSession of a data task's session wrapper, for the C++ constructor that makes the task on it.
@_expose(Cxx)
func networkDataTaskCocoaURLSession(_ task: WebKit.NetworkDataTaskCocoa) -> URLSession? {
    task.sessionWrapper?.session
}

#endif
