// Copyright (C) 2019-2026 Apple Inc. All rights reserved.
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

private struct ServiceWorkerSoftUpdateLoaderState {
    var networkLoad: WebKit.NetworkLoad?
    var cacheEntry: WebKit.ServiceWorkerNavigationPreloader.SwiftCachedEntry?
}

@MainActor
private let serviceWorkerSoftUpdateLoaderStates = MainActorStateTable<ServiceWorkerSoftUpdateLoaderState>()

@MainActor
extension WebKit.ServiceWorkerSoftUpdateLoader {
    @cxx
    @implementation
    func swiftStart(
        _ session: WebKit.NetworkSession,
        _ shouldRefreshCache: Bool,
        _ request: WebCore.ResourceRequest
    ) {
        assert(!request.isConditional())
        serviceWorkerSoftUpdateLoaderStates.insert(for: swiftKey()) {
            ServiceWorkerSoftUpdateLoaderState()
        }

        // We set cache policy to disable speculative loading/async revalidation from the cache.
        var cacheRequest = request
        cacheRequest.setCachePolicy(.ReturnCacheDataDontLoad)

        let weakThis = weakPtrForSwift()
        let started = WebKit.ServiceWorkerNavigationPreloader.retrieveFromCache(
            session,
            cacheRequest,
            WebKit.NetworkCache.OptionalFrameID(),
            WebKit.NetworkCache.OptionalAppBoundDomain(.No),
            true,
            WebKit.NetworkCache.NetworkCacheAdvancedPrivacyProtections(),
            WebKit.ServiceWorkerNavigationPreloader.CacheRetrieveCallbackArgument(
                consuming: .init { optionalEntry in
                    guard let protectedThis = weakThis.get() else {
                        return
                    }
                    guard let session = protectedThis.m_session.get() else {
                        protectedThis.fail(WebCore.ResourceError(.Cancellation))
                        return
                    }
                    let entry = optionalEntry.value
                    if !shouldRefreshCache, let entry, !entry.needsValidation {
                        protectedThis.loadWithCacheEntry(entry)
                        return
                    }

                    var networkRequest = cacheRequest
                    networkRequest.setCachePolicy(.RefreshAnyCacheData)
                    if let entry {
                        serviceWorkerSoftUpdateLoaderStates.withState(for: protectedThis.swiftKey()) { state in
                            state.cacheEntry = entry
                        }
                        let response = entry.response
                        let eTag = response.httpHeaderField(.ETag)
                        if !eTag.isEmpty() {
                            networkRequest.setHTTPHeaderField(.IfNoneMatch, eTag)
                        }
                        let lastModified = response.httpHeaderField(.LastModified)
                        if !lastModified.isEmpty() {
                            networkRequest.setHTTPHeaderField(.IfModifiedSince, lastModified)
                        }
                    }
                    protectedThis.loadFromNetwork(session, networkRequest)
                }
            )
        )
        if started {
            return
        }

        loadFromNetwork(session, request)
    }

    @cxx
    @implementation
    func swiftDestroy() {
        serviceWorkerSoftUpdateLoaderStates.remove(for: swiftKey())
        completeFetch(.init(WebCore.ResourceError(.Cancellation)))
    }

    @cxx
    @implementation
    func fail(_ error: WebCore.ResourceError) {
        completeFetch(.init(error))
        didComplete()
    }

    private func loadWithCacheEntry(_ entry: WebKit.ServiceWorkerNavigationPreloader.SwiftCachedEntry) {
        let error = processResponse(entry.response)
        if !error.isNull() {
            fail(error)
            return
        }

        if let buffer = entry.buffer.get() {
            decodeBuffer(buffer)
        }
        swiftDidFinishLoading(WebCore.NetworkLoadMetrics())
    }

    private func loadFromNetwork(_ session: WebKit.NetworkSession, _ request: WebCore.ResourceRequest) {
        var parameters = WebKit.NetworkLoadParameters()
        parameters.storedCredentialsPolicy = .Use
        parameters.contentSniffingPolicy = .DoNotSniffContent
        parameters.contentEncodingSniffingPolicy = .Default
        parameters.needsCertificateInfo = true
        parameters.request = request
        // We do not want to retry this load if it fails through private relay.
        parameters.hadMainFrameMainResourcePrivateRelayed = true

        let networkLoad = createNetworkLoad(parameters, session).get()
        serviceWorkerSoftUpdateLoaderStates.withState(for: swiftKey()) { state in
            state.networkLoad = networkLoad
        }
        networkLoad.start()

        #if WTF_PLATFORM_COCOA
        session.setAppPrivacyReportDidPerformSoftUpdate()
        #endif
    }

    @cxx
    @implementation
    func swiftDidFinishLoading(_: WebCore.NetworkLoadMetrics) {
        completeFetch(.init())
        didComplete()
    }

    @cxx
    @implementation
    func didComplete() {
        serviceWorkerSoftUpdateLoaderStates.withState(for: swiftKey()) { state in
            state.networkLoad = nil
        }
        if let session = m_session.get() {
            session.removeSoftUpdateLoader(self)
        }
    }

    // didReceiveResponse's body: the C++ override keeps the move-only completion handler and calls it with the result
    // after this returns, so after fail() and the cache load.
    @cxx
    @implementation
    func policyForResponse(_ response: WebCore.ResourceResponse) -> WebCore.PolicyAction {
        // The load asks for the certificate info (needsCertificateInfo).
        m_certificateInfo = Self.certificateInfo(response)
        #if hasFeature(Embedded)
        let httpStatusCode = WebKit.httpStatusCodeForSwiftEmbedded(response)
        #else
        let httpStatusCode = response.httpStatusCode()
        #endif
        if httpStatusCode == WebCore.httpStatus304NotModified {
            let entry = serviceWorkerSoftUpdateLoaderStates.withState(for: swiftKey()) { state in
                state.cacheEntry
            }
            if let entry {
                loadWithCacheEntry(entry)
                return .Ignore
            }
        }
        let error = processResponse(response)
        if !error.isNull() {
            fail(error)
            return .Ignore
        }
        return .Use
    }

    // https://w3c.github.io/ServiceWorker/#update-algorithm, steps 9.7 to 9.17
    @cxx
    @implementation
    func processResponse(_ response: WebCore.ResourceResponse) -> WebCore.ResourceError {
        let source: WebCore.WorkerScriptLoader.Source = m_jobData.workerType == .Module ? .ModuleScript : .ClassicWorkerScript
        let workerError = WebCore.WorkerScriptLoader.validateWorkerResponse(response, source, .Serviceworker)
        if !workerError.isNull() {
            return workerError
        }

        let serviceWorkerError = WebCore.ServiceWorkerJob.validateServiceWorkerResponse(m_jobData, response)
        if !serviceWorkerError.isNull() {
            return serviceWorkerError
        }

        m_contentSecurityPolicy = WebCore.ContentSecurityPolicyResponseHeaders(response)
        m_crossOriginEmbedderPolicy = Self.obtainCrossOriginEmbedderPolicy(response)
        m_referrerPolicy = response.httpHeaderField(.ReferrerPolicy)
        m_responseEncoding = Self.textEncodingName(response)

        return WebCore.ResourceError()
    }
}
