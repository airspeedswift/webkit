// Copyright (C) 2023-2026 Apple Inc. All rights reserved.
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

public import WebCore_Private.Core.BackgroundFetchEngine
internal import WebCore_Private.Core.BackgroundFetchFailureReason
internal import WebCore_Private.Core.BackgroundFetchInformation
internal import WebCore_Private.Core.BackgroundFetchOptions
internal import WebCore_Private.Core.BackgroundFetchRecordIdentifier
internal import WebCore_Private.Core.BackgroundFetchRecordInformation
internal import WebCore_Private.Core.BackgroundFetchRecordLoader
internal import WebCore_Private.Core.BackgroundFetchRequest
internal import WebCore_Private.Core.BackgroundFetchResult
internal import WebCore_Private.Core.BackgroundFetchStore
internal import WebCore_Private.Core.CacheQueryOptions
internal import WebCore_Private.Core.ClientOrigin
internal import WebCore_Private.Core.DOMCacheEngine
internal import WebCore_Private.Core.ExceptionCode
internal import WebCore_Private.Core.ExceptionData
internal import WebCore_Private.Core.HTTPHeaderNames
internal import WebCore_Private.Core.HTTPStatusCodes
internal import WebCore_Private.Core.ParsedContentRange
internal import WebCore_Private.Core.ResourceError
internal import WebCore_Private.Core.ResourceRequest
internal import WebCore_Private.Core.ResourceResponse
internal import WebCore_Private.Core.RetrieveRecordsOptions
internal import WebCore_Private.Core.SWServer
internal import WebCore_Private.Core.SWServerRegistration
internal import WebCore_Private.Core.SecurityOriginData
internal import WebCore_Private.Core.ServiceWorkerRegistrationKey
internal import WebCore_Private.Core.ServiceWorkerTypes
internal import WebCore_Private.Core.SharedBuffer
internal import wtf

// Swift operators import every visible C++ operator of the same name; these modules define reference types that some of
// them name (rdar://192229293).
#if canImport(JavaScriptCore_Private) // Not a module outside Apple platforms, where the headers are textual.
internal import JavaScriptCore_Private.Cxx.DOMJITCallDOMGetterSnippet
internal import JavaScriptCore_Private.Cxx.Snippet
internal import JavaScriptCore_Private.Cxx.WasmCalleeGroup
internal import JavaScriptCore_Private.Cxx.WasmInstanceAnchor
internal import JavaScriptCore_Private.Cxx.WasmModule
internal import JavaScriptCore_Private.Cxx.WasmModuleDebugInfo
internal import JavaScriptCore_Private.Cxx.YarrInterpreter
#endif

private typealias Engine = WebCore.BackgroundFetchEngine
typealias ExceptionOrBackgroundFetchInformationCallbackArgument = WebCore.SWServer.Connection
    .ExceptionOrBackgroundFetchInformationCallbackArgument
typealias MatchBackgroundFetchCallbackArgument = WebCore.SWServer.Connection.MatchBackgroundFetchCallbackArgument
typealias RetrieveRecordResponseCallbackArgument = WebCore.SWServer.Connection.RetrieveRecordResponseCallbackArgument
typealias RetrieveRecordResponseBodyCallbackArgument = WebCore.SWServer.Connection.RetrieveRecordResponseBodyCallbackArgument

private struct RegistrationMapKey: Hashable {
    let key: WebCore.ServiceWorkerRegistrationKey
    static func == (lhs: Self, rhs: Self) -> Bool { lhs.key == rhs.key }
    func hash(into hasher: inout Swift.Hasher) { hasher.combine(key.toDatabaseKey().hash()) }
}

private struct FetchIdentifierKey: Hashable {
    let identifier: WTF.String
    static func == (lhs: Self, rhs: Self) -> Bool { lhs.identifier == rhs.identifier }
    func hash(into hasher: inout Swift.Hasher) { hasher.combine(identifier.hash()) }
}

private struct FetchLookupKey: Hashable {
    let registrationKey: RegistrationMapKey
    let identifier: FetchIdentifierKey
}

private struct PendingLoadRequest {
    let recordID: WebCore.BackgroundFetchRecordIdentifier
    let request: WebCore.BackgroundFetchRequest
    let responseDataSize: UInt64
    let origin: WebCore.ClientOrigin
}

private struct StoredFetchRecord {
    var request: WebCore.BackgroundFetchRequest
    var response: WebCore.ResourceResponse
    var isCompleted: Bool
}

private struct StoredFetchData {
    var registrationKey: WebCore.ServiceWorkerRegistrationKey
    var identifier: WTF.String
    var options: WebCore.BackgroundFetchOptions
    var isPaused: Bool
    var records: [StoredFetchRecord]
}

private struct StoreFetchAction {
    let registrationKey: WebCore.ServiceWorkerRegistrationKey
    let identifier: WTF.String
    let downloadTotal: UInt64
    let uploadTotal: UInt64
    let responseBodyIndexToClear: Int?
    let storedData: StoredFetchData
}

private struct AbortEffects {
    var loadersToAbort: [WebCore.BackgroundFetchRecordLoader] = []
    var responseCallbacks: [RetrieveRecordResponseCallbackArgument] = []
    var bodyCallbacks: [RetrieveRecordResponseBodyCallbackArgument] = []
    var notificationInfo: WebCore.BackgroundFetchInformation?
    var fetchKey: FetchLookupKey?
}

private struct BackgroundFetchRecordState {
    let identifier: WebCore.BackgroundFetchRecordIdentifier
    let fetchKey: FetchLookupKey
    let index: Int
    var request: WebCore.BackgroundFetchRequest
    var response = WebCore.ResourceResponse()
    var loaderClient: WebCore.BackgroundFetchRecordLoaderClient?
    var loader: WebCore.BackgroundFetchRecordLoader?
    var responseDataSize: UInt64 = 0
    var isCompleted = false
    var isAborted = false
    var responseCallbacks: [RetrieveRecordResponseCallbackArgument] = []
    var responseBodyCallbacks: [RetrieveRecordResponseBodyCallbackArgument] = []

    func isMatching(_ queryRequest: WebCore.ResourceRequest, _ options: WebCore.CacheQueryOptions) -> Bool {
        WebCore.DOMCacheEngine.queryCacheMatch(queryRequest, request.internalRequest, response, options)
    }

    func information() -> WebCore.BackgroundFetchRecordInformation {
        .init(
            identifier: identifier,
            internalRequest: request.internalRequest,
            options: request.options,
            guard: request.guard,
            httpHeaders: request.httpHeaders,
            referrer: request.referrer
        )
    }

    mutating func abortInto(_ effects: inout AbortEffects) {
        guard !isAborted else { return }
        isAborted = true
        effects.responseCallbacks.append(contentsOf: responseCallbacks)
        responseCallbacks.removeAll()
        effects.bodyCallbacks.append(contentsOf: responseBodyCallbacks)
        responseBodyCallbacks.removeAll()
        if let loader {
            effects.loadersToAbort.append(loader)
            self.loader = nil
            self.loaderClient = nil
        }
    }
}

private struct BackgroundFetchItemState {
    let identifier: WTF.String
    let registrationKey: WebCore.ServiceWorkerRegistrationKey
    let registrationIdentifier: WebCore.ServiceWorkerRegistrationIdentifier
    let origin: WebCore.ClientOrigin
    let options: WebCore.BackgroundFetchOptions
    var recordIDs: [WebCore.BackgroundFetchRecordIdentifier] = []

    var result: WebCore.BackgroundFetchResult = .EmptyString
    var failureReason: WebCore.BackgroundFetchFailureReason = .EmptyString
    var recordsAvailableFlag = true
    var abortFlag = false
    var pausedFlag: Bool
    var isActive = true

    var uploadTotal: UInt64 = 0
    var currentDownloadSize: UInt64 = 0
    var currentUploadSize: UInt64 = 0

    var downloadTotal: UInt64 { options.downloadTotal }

    init(
        registrationKey: WebCore.ServiceWorkerRegistrationKey,
        registrationIdentifier: WebCore.ServiceWorkerRegistrationIdentifier,
        identifier: WTF.String,
        options: WebCore.BackgroundFetchOptions,
        pausedFlag: Bool = false
    ) {
        self.identifier = identifier
        self.registrationKey = registrationKey
        self.registrationIdentifier = registrationIdentifier
        self.origin = .init(
            topOrigin: registrationKey.topOriginCopy(),
            clientOrigin: WebCore.SecurityOriginData.fromURL(registrationKey.scopeCopy())
        )
        self.options = options
        self.pausedFlag = pausedFlag
    }

    func information() -> WebCore.BackgroundFetchInformation {
        .init(
            registrationIdentifier: registrationIdentifier,
            identifier: identifier,
            uploadTotal: uploadTotal,
            uploaded: currentUploadSize,
            downloadTotal: downloadTotal,
            downloaded: currentDownloadSize,
            result: result,
            failureReason: failureReason,
            recordsAvailable: recordsAvailableFlag
        )
    }

    mutating func updateStatus(
        _ newResult: WebCore.BackgroundFetchResult,
        _ newFailureReason: WebCore.BackgroundFetchFailureReason
    ) -> WebCore.BackgroundFetchInformation? {
        guard result == .EmptyString else { return nil }
        assert(failureReason == .EmptyString)
        result = newResult
        failureReason = newFailureReason
        isActive = result == .EmptyString && failureReason == .EmptyString
        return information()
    }
}

private struct BackgroundFetchEngineState {
    var fetches: [RegistrationMapKey: [FetchIdentifierKey: BackgroundFetchItemState]] = [:]
    var activeRecords: [UInt64: BackgroundFetchRecordState] = [:]
    var matchedRecordKeys: Set<UInt64> = []

    func makeStoreAction(for fetchKey: FetchLookupKey, responseBodyIndexToClear: Int? = nil) -> StoreFetchAction? {
        guard let fetch = fetches[fetchKey.registrationKey]?[fetchKey.identifier] else { return nil }

        var records: [StoredFetchRecord] = []
        records.reserveCapacity(fetch.recordIDs.count)

        for recordID in fetch.recordIDs {
            guard let record = activeRecords[recordID.toUInt64()] else { continue }
            records.append(
                StoredFetchRecord(request: record.request, response: record.response, isCompleted: record.isCompleted)
            )
        }

        let storedData = StoredFetchData(
            registrationKey: fetch.registrationKey,
            identifier: fetch.identifier,
            options: fetch.options,
            isPaused: fetch.pausedFlag,
            records: records
        )

        return StoreFetchAction(
            registrationKey: fetch.registrationKey,
            identifier: fetch.identifier,
            downloadTotal: fetch.downloadTotal,
            uploadTotal: fetch.uploadTotal,
            responseBodyIndexToClear: responseBodyIndexToClear,
            storedData: storedData
        )
    }

    mutating func abortFetch(_ fetchKey: FetchLookupKey) -> (Bool, AbortEffects) {
        guard var fetch = fetches[fetchKey.registrationKey]?[fetchKey.identifier], !fetch.abortFlag else {
            return (false, AbortEffects())
        }

        fetch.abortFlag = true
        fetch.isActive = false

        var effects = AbortEffects()
        for recordID in fetch.recordIDs {
            let key = recordID.toUInt64()
            if var record = activeRecords[key] {
                record.abortInto(&effects)
                activeRecords[key] = record
            }
        }

        effects.notificationInfo = fetch.updateStatus(.Failure, .Aborted)
        effects.fetchKey = fetchKey
        fetches[fetchKey.registrationKey]?[fetchKey.identifier] = fetch
        return (true, effects)
    }

    mutating func collectPendingLoads(for fetchKey: FetchLookupKey, resetDownloadSize: Bool) -> [PendingLoadRequest] {
        guard var fetch = fetches[fetchKey.registrationKey]?[fetchKey.identifier] else { return [] }
        if resetDownloadSize {
            fetch.currentDownloadSize = 0
            fetches[fetchKey.registrationKey]?[fetchKey.identifier] = fetch
        }

        return fetch.recordIDs.compactMap { recordID in
            guard let record = activeRecords[recordID.toUInt64()] else { return nil }
            assert(record.loader == nil)
            return PendingLoadRequest(
                recordID: recordID,
                request: record.request,
                responseDataSize: record.responseDataSize,
                origin: fetch.origin
            )
        }
    }

    mutating func abortRecord(_ recordID: WebCore.BackgroundFetchRecordIdentifier) -> AbortEffects {
        let key = recordID.toUInt64()
        guard var record = activeRecords[key] else { return AbortEffects() }
        var effects = AbortEffects()
        record.abortInto(&effects)
        activeRecords[key] = record
        return effects
    }
}

private struct MainActorStateTable {
    @MainActor
    private static var states: [UInt64: BackgroundFetchEngineState] = [:]

    @MainActor
    func take(for key: UInt64) -> BackgroundFetchEngineState? {
        Self.states.removeValue(forKey: key)
    }

    @MainActor
    func withState<Result>(for key: UInt64, _ body: (inout BackgroundFetchEngineState) -> Result) -> Result {
        if Self.states[key] == nil {
            Self.states[key] = BackgroundFetchEngineState()
        }
        // swift-format-ignore: NeverForceUnwrap
        return body(&Self.states[key]!)
    }
}

private let backgroundFetchEngineStates = MainActorStateTable()

// https://wicg.github.io/background-fetch/#validate-a-partial-response
private func validatePartialResponse(
    rangeStart: UInt64,
    partialResponse: WebCore.ResourceResponse,
    previousResponse: WebCore.ResourceResponse
) -> Bool {
    let parsedContentRange = WebCore.ParsedContentRange(partialResponse.httpHeaderField(.ContentRange))
    guard parsedContentRange.isValid(),
        UInt64(bitPattern: parsedContentRange.firstBytePosition()) == rangeStart
    else {
        return false
    }

    let previousETag = previousResponse.httpHeaderField(.ETag)
    if !previousETag.isEmpty() && !(previousETag == partialResponse.httpHeaderField(.ETag)) {
        return false
    }

    let previousLastModified = previousResponse.httpHeaderField(.LastModified)
    if !previousLastModified.isEmpty() && !(previousLastModified == partialResponse.httpHeaderField(.LastModified)) {
        return false
    }

    if previousResponse.httpStatusCode() == Int32(WebCore.httpStatus206PartialContent) {
        let parsedPrevious = WebCore.ParsedContentRange(previousResponse.httpHeaderField(.ContentRange))
        guard parsedPrevious.isValid() else { return false }
        if parsedPrevious.instanceLength() != Int64.max
            && parsedPrevious.instanceLength() != parsedContentRange.instanceLength()
        {
            return false
        }
    }
    return true
}

private func completeInfoError(
    _ callback: ExceptionOrBackgroundFetchInformationCallbackArgument,
    _ code: WebCore.ExceptionCode,
    _ message: Swift.String
) {
    var handler = callback.take()
    let expected: Engine.ExceptionOrBackgroundFetchInformation = WTF.makeUnexpected(
        WebCore.ExceptionData(code: code, message: WTF.String(message))
    )
    handler(consuming: expected)
}

private func completeInfoValue(
    _ callback: ExceptionOrBackgroundFetchInformationCallbackArgument,
    _ information: WebCore.BackgroundFetchInformation?
) {
    var handler = callback.take()
    let optionalInfo = information.map { Engine.OptionalBackgroundFetchInformation($0) } ?? Engine.OptionalBackgroundFetchInformation()
    let expected: Engine.ExceptionOrBackgroundFetchInformation = WTF.makeExpected(optionalInfo)
    handler(consuming: expected)
}

private func completeResponseError(
    _ callback: RetrieveRecordResponseCallbackArgument,
    _ code: WebCore.ExceptionCode,
    _ message: Swift.String
) {
    var handler = callback.take()
    let expected: Engine.ExpectedResourceResponse = WTF.makeUnexpected(
        WebCore.ExceptionData(code: code, message: WTF.String(message))
    )
    handler(consuming: expected)
}

private func completeResponseValue(
    _ callback: RetrieveRecordResponseCallbackArgument,
    _ response: WebCore.ResourceResponse
) {
    var handler = callback.take()
    let expected: Engine.ExpectedResourceResponse = WTF.makeExpected(response)
    handler(consuming: expected)
}

private func invokeBodyError(
    _ callback: RetrieveRecordResponseBodyCallbackArgument,
    _ error: WebCore.ResourceError
) {
    let handler = callback.take()
    let expected: Engine.ExpectedSharedBuffer = WTF.makeUnexpected(error)
    handler(consuming: expected)
}

private func invokeBodyChunk(
    _ callback: RetrieveRecordResponseBodyCallbackArgument,
    _ buffer: Engine.SharedBufferRefPtr,
    keepCallback: Bool
) {
    let handler = callback.take()
    let expected: Engine.ExpectedSharedBuffer = WTF.makeExpected(buffer)
    handler(consuming: expected)
    if keepCallback {
        callback.restore(consuming: handler)
    }
}

private func internalResourceError(_ message: Swift.String, type: WebCore.ResourceErrorBase.`Type` = .General) -> WebCore.ResourceError {
    WebCore.ResourceError(WTF.String(WebCore.errorDomainWebKitInternal), 0, WTF.URL(), WTF.String(message), type)
}

@MainActor
private func runAbortEffects(_ effects: AbortEffects, engine: Engine) {
    for callback in effects.responseCallbacks {
        completeResponseError(callback, .AbortError, "Background fetch was aborted")
    }
    for callback in effects.bodyCallbacks {
        invokeBodyError(callback, internalResourceError("Background fetch was aborted", type: .Cancellation))
    }
    for loader in effects.loadersToAbort {
        loader.abort()
    }
    if let info = effects.notificationInfo, let fetchKey = effects.fetchKey {
        engine.notifyBackgroundFetchUpdate(info, fetchKey: fetchKey)
    }
}

extension WebCore.BackgroundFetchEngine {
    /// Implements `destroySwiftState()`.
    @cxx
    @implementation
    @MainActor
    public func destroySwiftState() {
        var effects = AbortEffects()
        if let state = backgroundFetchEngineStates.take(for: m_swiftKey.toUInt64()) {
            for (_, record) in state.activeRecords {
                effects.responseCallbacks.append(contentsOf: record.responseCallbacks)
                effects.bodyCallbacks.append(contentsOf: record.responseBodyCallbacks)
                if let loader = record.loader {
                    effects.loadersToAbort.append(loader)
                }
            }
        }
        runAbortEffects(effects, engine: self)
    }

    @MainActor
    private func ensureFetchesInitialized(
        for registration: WebCore.SWServerRegistration,
        onReady: @MainActor @escaping (Engine, WebCore.SWServerRegistration) -> Void,
        onGone: @MainActor @escaping () -> Void
    ) {
        let regID = registration.identifierValue()
        let weakEngine = WeakPtrEngine(self, .Yes)
        m_store.get()
            .initializeFetches(
                registration.keyValue(),
                .init(
                    consuming: .init {
                        MainActor.assumeIsolated {
                            guard let engine = weakEngine.get(), let reg = engine.m_server.get()?.getRegistration(regID) else {
                                onGone()
                                return
                            }
                            let mapKey = RegistrationMapKey(key: reg.keyValue())
                            backgroundFetchEngineStates.withState(for: engine.m_swiftKey.toUInt64()) { state in
                                if state.fetches[mapKey] == nil {
                                    state.fetches[mapKey] = [:]
                                }
                            }
                            onReady(engine, reg)
                        }
                    }
                )
            )
    }

    @MainActor
    private func startPendingLoads(_ loads: [PendingLoadRequest]) {
        guard let server = m_server.get() else {
            for load in loads {
                let effects = backgroundFetchEngineStates.withState(for: m_swiftKey.toUInt64()) { $0.abortRecord(load.recordID) }
                runAbortEffects(effects, engine: self)
            }
            return
        }

        for load in loads {
            let client = Self.createRecordLoaderClient(self, load.recordID).get()
            if let loader = server.createBackgroundFetchRecordLoader(client, load.request, Int(load.responseDataSize), load.origin).get() {
                backgroundFetchEngineStates.withState(for: m_swiftKey.toUInt64()) { state in
                    let key = load.recordID.toUInt64()
                    state.activeRecords[key]?.loaderClient = client
                    state.activeRecords[key]?.loader = loader
                }
            } else {
                let effects = backgroundFetchEngineStates.withState(for: m_swiftKey.toUInt64()) { $0.abortRecord(load.recordID) }
                runAbortEffects(effects, engine: self)
            }
        }
    }

    private static func encodeStoredFetch(_ data: StoredFetchData) -> WebCore.ServiceWorkerByteVector {
        var encoder = WTF.Persistence.Encoder()
        encodeUInt32(&encoder, 2)
        SecurityOriginDataCoder.encodeForPersistence(&encoder, data.registrationKey.topOriginCopy())
        URLCoder.encodeForPersistence(&encoder, data.registrationKey.scopeCopy())
        StringCoder.encodeForPersistence(&encoder, data.identifier)
        encodeUInt64(&encoder, data.options.downloadTotal)
        StringCoder.encodeForPersistence(&encoder, data.options.title)
        let icons = Optional(fromCxx: data.options.icons) ?? ImageResourceVector()
        encodeUInt64(&encoder, UInt64(icons.size()))
        for index in 0..<icons.size() {
            ImageResourceCoder.encodeForPersistence(&encoder, icons[index])
        }
        encodeBool(&encoder, data.isPaused)
        encodeUInt64(&encoder, UInt64(data.records.count))
        for record in data.records {
            ResourceRequestCoder.encodeForPersistence(&encoder, record.request.internalRequest)
            FetchOptionsCoder.encodeForPersistence(&encoder, record.request.options)
            encodeUInt64(&encoder, UInt64(record.request.guard.rawValue))
            HTTPHeaderMapCoder.encodeForPersistence(&encoder, record.request.httpHeaders)
            StringCoder.encodeForPersistence(&encoder, record.request.referrer)
            let cspHeaders =
                Optional(fromCxx: record.request.cspResponseHeaders.asOptional())
                ?? WebCore.ContentSecurityPolicyResponseHeaders()
            CSPResponseHeadersCoder.encodeForPersistence(&encoder, cspHeaders)
            ResourceResponseCoder.encodeForPersistence(&encoder, record.response)
            encodeBool(&encoder, record.isCompleted)
        }
        return takeEncoderBytes(encoder)
    }

    private static func decodeStoredFetch(_ buffer: WebCore.SharedBuffer) -> StoredFetchData? {
        // Safety: buffer stays alive for the duration of decodeStoredFetch.
        var decoder = unsafe WTF.Persistence.Decoder.fromSpan(buffer.span())
        guard let version = Optional(fromCxx: decodeUInt32(&decoder)), version == 2 else { return nil }
        guard let topOrigin = Optional(fromCxx: SecurityOriginDataCoder.decodeForPersistence(&decoder)),
            let scope = Optional(fromCxx: URLCoder.decodeForPersistence(&decoder)),
            let identifier = Optional(fromCxx: StringCoder.decodeForPersistence(&decoder)),
            let downloadTotal = Optional(fromCxx: decodeUInt64(&decoder)),
            let title = Optional(fromCxx: StringCoder.decodeForPersistence(&decoder)),
            let iconCount = Optional(fromCxx: decodeUInt64(&decoder)),
            iconCount <= 1024
        else { return nil }

        var icons = ImageResourceVector()
        for _ in 0..<iconCount {
            guard let icon = Optional(fromCxx: ImageResourceCoder.decodeForPersistence(&decoder)) else { return nil }
            icons.append(consuming: icon)
        }

        guard let isPaused = Optional(fromCxx: decodeBool(&decoder)),
            let count = Optional(fromCxx: decodeUInt64(&decoder))
        else { return nil }

        var records: [StoredFetchRecord] = []
        records.reserveCapacity(Int(min(count, 64)))
        for _ in 0..<count {
            guard let internalRequest = Optional(fromCxx: ResourceRequestCoder.decodeForPersistence(&decoder)),
                let fetchOptions = Optional(fromCxx: FetchOptionsCoder.decodeForPersistence(&decoder)),
                let rawGuard = Optional(fromCxx: decodeUInt64(&decoder)),
                rawGuard <= UInt64(WebCore.FetchHeadersGuard.Response.rawValue),
                let headerGuard = WebCore.FetchHeadersGuard(rawValue: UInt8(rawGuard)),
                let httpHeaders = Optional(fromCxx: HTTPHeaderMapCoder.decodeForPersistence(&decoder)),
                let referrer = Optional(fromCxx: StringCoder.decodeForPersistence(&decoder)),
                let csp = Optional(fromCxx: CSPResponseHeadersCoder.decodeForPersistence(&decoder)),
                Optional(fromCxx: ResourceResponseCoder.decodeForPersistence(&decoder)) != nil,
                let isCompleted = Optional(fromCxx: decodeBool(&decoder))
            else { return nil }

            var request = WebCore.BackgroundFetchRequest()
            request.internalRequest = internalRequest
            request.options = fetchOptions
            request.guard = headerGuard
            request.httpHeaders = httpHeaders
            request.referrer = referrer
            request.cspResponseHeaders = .init(csp)
            records.append(StoredFetchRecord(request: request, response: WebCore.ResourceResponse(), isCompleted: isCompleted))
        }

        var options = WebCore.BackgroundFetchOptions()
        options.icons = .init(icons)
        options.title = title
        options.downloadTotal = downloadTotal
        return StoredFetchData(
            registrationKey: WebCore.ServiceWorkerRegistrationKey(topOrigin, scope),
            identifier: identifier,
            options: options,
            isPaused: isPaused,
            records: records
        )
    }

    @MainActor
    private func storeFetch(_ action: StoreFetchAction, completion: @MainActor @escaping (WebCore.BackgroundFetchStore.StoreResult) -> Void)
    {
        let encoded = Self.encodeStoredFetch(action.storedData)
        let clearIndex = action.responseBodyIndexToClear.map { OptionalSizeT(UInt($0)) } ?? OptionalSizeT()
        m_store.get()
            .storeFetch(
                action.registrationKey,
                action.identifier,
                action.downloadTotal,
                action.uploadTotal,
                clearIndex,
                encoded,
                .init(consuming: .init { result in MainActor.assumeIsolated { completion(result) } })
            )
    }

    @MainActor
    private func handleStoreResult(_ result: WebCore.BackgroundFetchStore.StoreResult, fetchKey: FetchLookupKey) {
        let failureReason: WebCore.BackgroundFetchFailureReason
        switch result {
        case .OK: return
        case .QuotaError: failureReason = .QuotaExceeded
        case .InternalError: failureReason = .FetchError
        @unknown default: failureReason = .FetchError
        }

        let notificationInfo = backgroundFetchEngineStates.withState(for: m_swiftKey.toUInt64()) {
            state -> WebCore.BackgroundFetchInformation? in
            state.fetches[fetchKey.registrationKey]?[fetchKey.identifier]?.updateStatus(.Failure, failureReason)
        }
        if let notificationInfo {
            notifyBackgroundFetchUpdate(notificationInfo, fetchKey: fetchKey)
        }
    }

    // https://wicg.github.io/background-fetch/#update-background-fetch-instance-algorithm
    @MainActor
    fileprivate func notifyBackgroundFetchUpdate(_ information: WebCore.BackgroundFetchInformation, fetchKey: FetchLookupKey) {
        guard let server = m_server.get(), let registration = server.getRegistration(information.registrationIdentifier) else {
            return
        }

        // Progress event.
        let connections = registration.activeConnections()
        for index in 0..<connections.size() {
            connections[index].get().updateBackgroundFetchRegistration(information)
        }

        guard information.result != .EmptyString && information.recordsAvailable else { return }

        // FIXME: We should delay events if the service worker (or related page) is not running.
        let weakEngine = WeakPtrEngine(self, .Yes)
        server.fireBackgroundFetchEvent(
            registration,
            information,
            .init(
                consuming: .init {
                    guard let engine = weakEngine.get() else { return }
                    let unsetResult = backgroundFetchEngineStates.withState(
                        for: engine.m_swiftKey.toUInt64()
                    ) { state -> (WebCore.ServiceWorkerRegistrationKey, WTF.String, WebCore.BackgroundFetchInformation)? in
                        guard var fetch = state.fetches[fetchKey.registrationKey]?[fetchKey.identifier],
                            fetch.recordsAvailableFlag
                        else {
                            return nil
                        }
                        fetch.recordsAvailableFlag = false
                        state.fetches[fetchKey.registrationKey]?[fetchKey.identifier] = fetch
                        return (fetch.registrationKey, fetch.identifier, fetch.information())
                    }
                    if let (regKey, fetchID, updatedInfo) = unsetResult {
                        engine.m_store.get().clearFetch(regKey, fetchID, .init(consuming: .init {}))
                        engine.notifyBackgroundFetchUpdate(updatedInfo, fetchKey: fetchKey)
                    }
                }
            )
        )
    }

    // https://wicg.github.io/background-fetch/#dom-backgroundfetchmanager-fetch starting from step 8.3
    @cxx
    @implementation
    @MainActor
    func startBackgroundFetch(
        _ registration: WebCore.SWServerRegistration,
        _ backgroundFetchIdentifier: WTF.String,
        _ requests: BackgroundFetchRequestVector,
        _ options: WebCore.BackgroundFetchOptions,
        _ callback: ExceptionOrBackgroundFetchInformationCallbackArgument
    ) {
        let mapKey = RegistrationMapKey(key: registration.keyValue())
        let idKey = FetchIdentifierKey(identifier: backgroundFetchIdentifier)
        let fetchKey = FetchLookupKey(registrationKey: mapKey, identifier: idKey)

        enum StartOutcome {
            case needsInit, alreadyExists
            case created(StoreFetchAction)
        }

        let outcome = backgroundFetchEngineStates.withState(for: m_swiftKey.toUInt64()) { state -> StartOutcome in
            guard var fetchMap = state.fetches[mapKey] else { return .needsInit }
            guard fetchMap[idKey] == nil else { return .alreadyExists }

            var fetch = BackgroundFetchItemState(
                registrationKey: registration.keyValue(),
                registrationIdentifier: registration.identifierValue(),
                identifier: backgroundFetchIdentifier,
                options: options
            )
            fetch.recordIDs.reserveCapacity(Int(requests.size()))
            for index in 0..<requests.size() {
                let recordID = WebCore.BackgroundFetchRecordIdentifier.generate()
                state.activeRecords[recordID.toUInt64()] = BackgroundFetchRecordState(
                    identifier: recordID,
                    fetchKey: fetchKey,
                    index: index,
                    request: requests[index]
                )
                fetch.recordIDs.append(recordID)
            }
            fetchMap[idKey] = fetch
            state.fetches[mapKey] = fetchMap
            // swift-format-ignore: NeverForceUnwrap
            return .created(state.makeStoreAction(for: fetchKey)!)
        }

        switch outcome {
        case .needsInit:
            ensureFetchesInitialized(for: registration) { engine, reg in
                engine.startBackgroundFetch(reg, backgroundFetchIdentifier, requests, options, callback)
            } onGone: {
                completeInfoError(callback, .InvalidStateError, "BackgroundFetchEngine is gone")
            }
        case .alreadyExists:
            completeInfoError(callback, .TypeError, "A background fetch registration already exists")
        case .created(let storeAction):
            let weakEngine = WeakPtrEngine(self, .Yes)
            storeFetch(storeAction) { result in
                guard let engine = weakEngine.get(), engine.m_server.get() != nil else {
                    completeInfoError(callback, .TypeError, "Background fetch is gone")
                    return
                }
                let exists = backgroundFetchEngineStates.withState(for: engine.m_swiftKey.toUInt64()) {
                    $0.fetches[fetchKey.registrationKey]?[fetchKey.identifier] != nil
                }
                guard exists else {
                    completeInfoError(callback, .TypeError, "Background fetch is gone")
                    return
                }

                switch result {
                case .QuotaError:
                    completeInfoError(callback, .QuotaExceededError, "Background fetch requested space is above quota")
                case .InternalError:
                    completeInfoError(callback, .TypeError, "Background fetch store operation failed")
                case .OK:
                    let (loads, info) = backgroundFetchEngineStates.withState(
                        for: engine.m_swiftKey.toUInt64()
                    ) { state -> ([PendingLoadRequest], WebCore.BackgroundFetchInformation?) in
                        guard let fetch = state.fetches[fetchKey.registrationKey]?[fetchKey.identifier] else {
                            return ([], nil)
                        }
                        let pending = fetch.pausedFlag ? [] : state.collectPendingLoads(for: fetchKey, resetDownloadSize: true)
                        return (pending, state.fetches[fetchKey.registrationKey]?[fetchKey.identifier]?.information())
                    }
                    if !loads.isEmpty {
                        engine.startPendingLoads(loads)
                    }
                    completeInfoValue(callback, info)
                @unknown default:
                    completeInfoError(callback, .TypeError, "Background fetch store operation failed")
                }
            }
        }
    }

    @cxx
    @implementation
    @MainActor
    func backgroundFetchInformation(
        _ registration: WebCore.SWServerRegistration,
        _ backgroundFetchIdentifier: WTF.String,
        _ callback: ExceptionOrBackgroundFetchInformationCallbackArgument
    ) {
        let mapKey = RegistrationMapKey(key: registration.keyValue())
        let idKey = FetchIdentifierKey(identifier: backgroundFetchIdentifier)

        let lookup = backgroundFetchEngineStates.withState(for: m_swiftKey.toUInt64()) {
            state -> (Bool, WebCore.BackgroundFetchInformation?) in
            guard let fetchMap = state.fetches[mapKey] else { return (false, nil) }
            return (true, fetchMap[idKey]?.information())
        }

        guard lookup.0 else {
            ensureFetchesInitialized(for: registration) { engine, reg in
                engine.backgroundFetchInformation(reg, backgroundFetchIdentifier, callback)
            } onGone: {
                completeInfoError(callback, .InvalidStateError, "BackgroundFetchEngine is gone")
            }
            return
        }
        completeInfoValue(callback, lookup.1)
    }

    // https://wicg.github.io/background-fetch/#dom-backgroundfetchmanager-getids
    @cxx
    @implementation
    @MainActor
    func backgroundFetchIdentifiers(
        _ registration: WebCore.SWServerRegistration,
        _ callback: WebCore.StringVectorCompletionHandlerArgument
    ) {
        let mapKey = RegistrationMapKey(key: registration.keyValue())

        let lookup = backgroundFetchEngineStates.withState(for: m_swiftKey.toUInt64()) {
            state -> (Bool, WebCore.ServiceWorkerStringVector) in
            guard let fetchMap = state.fetches[mapKey] else { return (false, WebCore.ServiceWorkerStringVector()) }
            var identifiers = WebCore.ServiceWorkerStringVector()
            for (idKey, fetch) in fetchMap where fetch.isActive {
                identifiers.append(consuming: idKey.identifier)
            }
            return (true, identifiers)
        }

        guard lookup.0 else {
            ensureFetchesInitialized(for: registration) { engine, reg in
                engine.backgroundFetchIdentifiers(reg, callback)
            } onGone: {
                var handler = callback.take()
                handler(consuming: WebCore.ServiceWorkerStringVector())
            }
            return
        }
        var handler = callback.take()
        handler(consuming: lookup.1)
    }

    // https://wicg.github.io/background-fetch/#background-fetch-registration-abort starting from step 3
    /// Implements `abortBackgroundFetch(_:_:_:)`.
    @cxx
    @implementation
    @MainActor
    public func abortBackgroundFetch(
        _ registration: WebCore.SWServerRegistration,
        _ backgroundFetchIdentifier: WTF.String,
        _ callback: WebCore.BoolCompletionHandlerArgument
    ) {
        let mapKey = RegistrationMapKey(key: registration.keyValue())
        let fetchKey = FetchLookupKey(registrationKey: mapKey, identifier: FetchIdentifierKey(identifier: backgroundFetchIdentifier))

        let lookup = backgroundFetchEngineStates.withState(for: m_swiftKey.toUInt64()) { state -> (Bool, Bool, AbortEffects) in
            guard state.fetches[mapKey] != nil else { return (false, false, AbortEffects()) }
            let (didAbort, effects) = state.abortFetch(fetchKey)
            return (true, didAbort, effects)
        }

        guard lookup.0 else {
            ensureFetchesInitialized(for: registration) { engine, reg in
                engine.abortBackgroundFetch(reg, backgroundFetchIdentifier, callback)
            } onGone: {
                var handler = callback.take()
                handler(false)
            }
            return
        }
        runAbortEffects(lookup.2, engine: self)
        var handler = callback.take()
        handler(lookup.1)
    }

    // https://wicg.github.io/background-fetch/#dom-backgroundfetchregistration-matchall starting from step 3
    @cxx
    @implementation
    @MainActor
    func matchBackgroundFetch(
        _ registration: WebCore.SWServerRegistration,
        _ backgroundFetchIdentifier: WTF.String,
        _ options: WebCore.RetrieveRecordsOptions,
        _ callback: MatchBackgroundFetchCallbackArgument
    ) {
        let mapKey = RegistrationMapKey(key: registration.keyValue())
        let idKey = FetchIdentifierKey(identifier: backgroundFetchIdentifier)
        let queryOptions = WebCore.CacheQueryOptions(
            ignoreSearch: options.ignoreSearch,
            ignoreMethod: options.ignoreMethod,
            ignoreVary: options.ignoreVary
        )

        let lookup = backgroundFetchEngineStates.withState(for: m_swiftKey.toUInt64()) {
            state -> (Bool, BackgroundFetchRecordInformationVector) in
            guard let fetchMap = state.fetches[mapKey] else { return (false, BackgroundFetchRecordInformationVector()) }
            guard let fetch = fetchMap[idKey] else { return (true, BackgroundFetchRecordInformationVector()) }

            var recordsInformation = BackgroundFetchRecordInformationVector()
            let requestURLIsNull = options.request.urlCopy().isNull()
            for recordID in fetch.recordIDs {
                let key = recordID.toUInt64()
                guard let record = state.activeRecords[key] else { continue }
                if requestURLIsNull || record.isMatching(options.request, queryOptions) {
                    // FIXME: We need a way to remove the record from matchedRecordKeys.
                    state.matchedRecordKeys.insert(key)
                    recordsInformation.append(consuming: record.information())
                }
            }
            return (true, recordsInformation)
        }

        guard lookup.0 else {
            ensureFetchesInitialized(for: registration) { engine, reg in
                engine.matchBackgroundFetch(reg, backgroundFetchIdentifier, options, callback)
            } onGone: {
                var handler = callback.take()
                handler(consuming: BackgroundFetchRecordInformationVector())
            }
            return
        }
        var handler = callback.take()
        handler(consuming: lookup.1)
    }

    @cxx
    @implementation
    @MainActor
    func remove(_ registration: WebCore.SWServerRegistration) {
        // FIXME: We skip the initialization step, which might invalidate some results, maybe we should have a specific handling here.
        let regKey = registration.keyValue()
        let mapKey = RegistrationMapKey(key: regKey)

        let allEffects = backgroundFetchEngineStates.withState(for: m_swiftKey.toUInt64()) { state -> [AbortEffects] in
            guard let fetchMap = state.fetches[mapKey] else { return [] }
            let effectsList = Array(fetchMap.keys)
                .map { idKey in
                    state.abortFetch(FetchLookupKey(registrationKey: mapKey, identifier: idKey)).1
                }
            state.fetches.removeValue(forKey: mapKey)
            return effectsList
        }

        for effects in allEffects {
            runAbortEffects(effects, engine: self)
        }
        m_store.get().clearAllFetches(regKey, .init(consuming: .init {}))
    }

    @cxx
    @implementation
    @MainActor
    func retrieveRecordResponse(
        _ recordIdentifier: WebCore.BackgroundFetchRecordIdentifier,
        _ callback: RetrieveRecordResponseCallbackArgument
    ) {
        enum ResponseOutcome {
            case notFound, aborted
            case ready(WebCore.ResourceResponse)
            case failed, queued
        }

        let outcome = backgroundFetchEngineStates.withState(for: m_swiftKey.toUInt64()) { state -> ResponseOutcome in
            let key = recordIdentifier.toUInt64()
            guard state.matchedRecordKeys.contains(key), var record = state.activeRecords[key] else { return .notFound }
            if record.isAborted { return .aborted }
            if !record.response.isNull() { return .ready(record.response) }
            if record.isCompleted { return .failed }
            record.responseCallbacks.append(callback)
            state.activeRecords[key] = record
            return .queued
        }

        switch outcome {
        case .notFound: completeResponseError(callback, .InvalidStateError, "Record not found")
        case .aborted: completeResponseError(callback, .AbortError, "Background fetch was aborted")
        case .ready(let response): completeResponseValue(callback, response)
        case .failed: completeResponseError(callback, .TypeError, "Fetch failed")
        case .queued: break
        }
    }

    @cxx
    @implementation
    @MainActor
    func retrieveRecordResponseBody(
        _ recordIdentifier: WebCore.BackgroundFetchRecordIdentifier,
        _ callback: RetrieveRecordResponseBodyCallbackArgument
    ) {
        enum BodyOutcome {
            case notFound, aborted
            case fetchFromStore(WebCore.ServiceWorkerRegistrationKey, WTF.String, Int)
        }

        let outcome = backgroundFetchEngineStates.withState(for: m_swiftKey.toUInt64()) { state -> BodyOutcome in
            let key = recordIdentifier.toUInt64()
            guard state.matchedRecordKeys.contains(key), let record = state.activeRecords[key] else { return .notFound }
            if record.isAborted { return .aborted }
            assert(!record.response.isNull())
            return .fetchFromStore(record.fetchKey.registrationKey.key, record.fetchKey.identifier.identifier, record.index)
        }

        switch outcome {
        case .notFound:
            invokeBodyError(callback, internalResourceError("Record not found"))
        case .aborted:
            invokeBodyError(callback, internalResourceError("Background fetch was aborted", type: .Cancellation))
        case .fetchFromStore(let regKey, let fetchID, let index):
            let weakEngine = WeakPtrEngine(self, .Yes)
            m_store.get()
                .retrieveResponseBody(
                    regKey,
                    fetchID,
                    index,
                    .init(
                        consuming: .init { result in
                            MainActor.assumeIsolated {
                                let hasValue = result.has_value()
                                let handler = callback.take()
                                handler(consuming: result)
                                guard hasValue else { return }
                                callback.restore(consuming: handler)

                                guard let engine = weakEngine.get() else {
                                    invokeBodyError(callback, internalResourceError("Record is gone"))
                                    return
                                }

                                enum PostReadOutcome { case gone, aborted, completed, queued }
                                let postOutcome = backgroundFetchEngineStates.withState(for: engine.m_swiftKey.toUInt64()) {
                                    state -> PostReadOutcome in
                                    let key = recordIdentifier.toUInt64()
                                    guard var record = state.activeRecords[key] else { return .gone }
                                    if record.isAborted { return .aborted }
                                    if record.isCompleted { return .completed }
                                    record.responseBodyCallbacks.append(callback)
                                    state.activeRecords[key] = record
                                    return .queued
                                }

                                switch postOutcome {
                                case .gone: invokeBodyError(callback, internalResourceError("Record is gone"))
                                case .aborted:
                                    invokeBodyError(callback, internalResourceError("Background fetch was aborted", type: .Cancellation))
                                case .completed: invokeBodyChunk(callback, SharedBufferRefPtr(), keepCallback: false)
                                case .queued: break
                                }
                            }
                        }
                    )
                )
        }
    }

    /// Implements `backgroundFetchState(_:_:)`.
    @cxx
    @implementation
    @MainActor
    public func backgroundFetchState(_ key: WebCore.ServiceWorkerRegistrationKey, _ identifier: WTF.String) -> OptionalStateInfo {
        let mapKey = RegistrationMapKey(key: key)
        let idKey = FetchIdentifierKey(identifier: identifier)

        return backgroundFetchEngineStates.withState(for: m_swiftKey.toUInt64()) { state in
            guard let fetch = state.fetches[mapKey]?[idKey] else { return OptionalStateInfo() }
            return OptionalStateInfo(StateInfo(information: fetch.information(), options: fetch.options, isPaused: fetch.pausedFlag))
        }
    }

    /// Implements `addFetchFromStore(_:_:)`.
    @cxx
    @implementation
    @MainActor
    public func addFetchFromStore(_ data: borrowing WebCore.SharedBuffer, _ callback: AddFetchFromStoreCallbackArgument) {
        guard let stored = Self.decodeStoredFetch(data),
            let server = m_server.get(),
            let registration = server.getRegistration(stored.registrationKey)
        else {
            var handler = callback.take()
            handler(WebCore.ServiceWorkerRegistrationKey(), WTF.String())
            return
        }

        let regKey = registration.keyValue()
        let fetchID = stored.identifier
        let mapKey = RegistrationMapKey(key: regKey)
        let idKey = FetchIdentifierKey(identifier: fetchID)
        let fetchKey = FetchLookupKey(registrationKey: mapKey, identifier: idKey)

        var handler = callback.take()
        handler(regKey, fetchID)

        backgroundFetchEngineStates.withState(for: m_swiftKey.toUInt64()) { state in
            var fetch = BackgroundFetchItemState(
                registrationKey: regKey,
                registrationIdentifier: registration.identifierValue(),
                identifier: fetchID,
                options: stored.options,
                pausedFlag: stored.isPaused
            )
            fetch.recordIDs.reserveCapacity(stored.records.count)
            for index in 0..<stored.records.count {
                let storedRecord = stored.records[index]
                let recordID = WebCore.BackgroundFetchRecordIdentifier.generate()
                var record = BackgroundFetchRecordState(
                    identifier: recordID,
                    fetchKey: fetchKey,
                    index: index,
                    request: storedRecord.request
                )
                record.isCompleted = storedRecord.isCompleted
                fetch.currentDownloadSize += record.responseDataSize
                state.activeRecords[recordID.toUInt64()] = record
                fetch.recordIDs.append(recordID)
            }

            var fetchMap = state.fetches[mapKey] ?? [:]
            assert(fetchMap[idKey] == nil)
            fetchMap[idKey] = fetch
            state.fetches[mapKey] = fetchMap
        }
    }

    /// Implements `abortBackgroundFetch(_:_:)`.
    @cxx
    @implementation
    @MainActor
    public func abortBackgroundFetch(_ key: WebCore.ServiceWorkerRegistrationKey, _ identifier: WTF.String) {
        guard let server = m_server.get(), let registration = server.getRegistration(key) else { return }
        abortBackgroundFetch(registration, identifier, WebCore.BoolCompletionHandlerArgument(consuming: .init { _ in }))
    }

    /// Implements `pauseBackgroundFetch(_:_:)`.
    @cxx
    @implementation
    @MainActor
    public func pauseBackgroundFetch(_ key: WebCore.ServiceWorkerRegistrationKey, _ identifier: WTF.String) {
        guard let server = m_server.get(), server.getRegistration(key) != nil else { return }
        let fetchKey = FetchLookupKey(registrationKey: RegistrationMapKey(key: key), identifier: FetchIdentifierKey(identifier: identifier))

        let (loaders, storeAction) = backgroundFetchEngineStates.withState(
            for: m_swiftKey.toUInt64()
        ) { state -> ([WebCore.BackgroundFetchRecordLoader], StoreFetchAction?) in
            guard var fetch = state.fetches[fetchKey.registrationKey]?[fetchKey.identifier], !fetch.pausedFlag else {
                return ([], nil)
            }
            fetch.pausedFlag = true
            state.fetches[fetchKey.registrationKey]?[fetchKey.identifier] = fetch

            var loadersToAbort: [WebCore.BackgroundFetchRecordLoader] = []
            for recordID in fetch.recordIDs {
                let rKey = recordID.toUInt64()
                if var record = state.activeRecords[rKey], let loader = record.loader {
                    loadersToAbort.append(loader)
                    record.loader = nil
                    record.loaderClient = nil
                    state.activeRecords[rKey] = record
                }
            }
            return (loadersToAbort, state.makeStoreAction(for: fetchKey))
        }

        for loader in loaders { loader.abort() }
        if let storeAction { storeFetch(storeAction) { _ in } }
    }

    /// Implements `resumeBackgroundFetch(_:_:)`.
    @cxx
    @implementation
    @MainActor
    public func resumeBackgroundFetch(_ key: WebCore.ServiceWorkerRegistrationKey, _ identifier: WTF.String) {
        guard let server = m_server.get(), server.getRegistration(key) != nil else { return }
        let fetchKey = FetchLookupKey(registrationKey: RegistrationMapKey(key: key), identifier: FetchIdentifierKey(identifier: identifier))

        let (loads, storeAction) = backgroundFetchEngineStates.withState(
            for: m_swiftKey.toUInt64()
        ) { state -> ([PendingLoadRequest], StoreFetchAction?) in
            guard var fetch = state.fetches[fetchKey.registrationKey]?[fetchKey.identifier], fetch.pausedFlag else {
                return ([], nil)
            }
            fetch.pausedFlag = false
            state.fetches[fetchKey.registrationKey]?[fetchKey.identifier] = fetch
            return (state.collectPendingLoads(for: fetchKey, resetDownloadSize: false), state.makeStoreAction(for: fetchKey))
        }

        if !loads.isEmpty { startPendingLoads(loads) }
        if let storeAction { storeFetch(storeAction) { _ in } }
    }

    /// Implements `clickBackgroundFetch(_:_:)`.
    @cxx
    @implementation
    @MainActor
    public func clickBackgroundFetch(_ key: WebCore.ServiceWorkerRegistrationKey, _ backgroundFetchIdentifier: WTF.String) {
        guard let server = m_server.get(), let registration = server.getRegistration(key) else { return }
        let mapKey = RegistrationMapKey(key: key)
        let idKey = FetchIdentifierKey(identifier: backgroundFetchIdentifier)
        let info = backgroundFetchEngineStates.withState(for: m_swiftKey.toUInt64()) { $0.fetches[mapKey]?[idKey]?.information() }
        if let info {
            server.fireBackgroundFetchClickEvent(registration, info)
        }
    }

    // MARK: RecordLoaderClient callbacks

    @cxx
    @implementation
    @MainActor
    func recordDidSendData(_ recordID: WebCore.BackgroundFetchRecordIdentifier, _ size: UInt64) {
        let update = backgroundFetchEngineStates.withState(
            for: m_swiftKey.toUInt64()
        ) { state -> (WebCore.BackgroundFetchInformation, FetchLookupKey)? in
            guard let record = state.activeRecords[recordID.toUInt64()] else { return nil }
            let fetchKey = record.fetchKey
            guard var fetch = state.fetches[fetchKey.registrationKey]?[fetchKey.identifier] else { return nil }
            fetch.currentUploadSize += size
            let info = fetch.updateStatus(fetch.result, fetch.failureReason)
            state.fetches[fetchKey.registrationKey]?[fetchKey.identifier] = fetch
            return info.map { ($0, fetchKey) }
        }
        if let (info, fetchKey) = update {
            notifyBackgroundFetchUpdate(info, fetchKey: fetchKey)
        }
    }

    @cxx
    @implementation
    @MainActor
    func recordDidReceiveResponse(_ recordID: WebCore.BackgroundFetchRecordIdentifier, _ response: WebCore.ResourceResponse) {
        enum Action {
            case ignore
            case validationFailed(WebCore.ResourceError)
            case deliver(
                [RetrieveRecordResponseCallbackArgument],
                WebCore.ResourceResponse,
                WebCore.BackgroundFetchInformation?,
                StoreFetchAction?,
                FetchLookupKey
            )
        }

        let action = backgroundFetchEngineStates.withState(for: m_swiftKey.toUInt64()) { state -> Action in
            let rKey = recordID.toUInt64()
            guard var record = state.activeRecords[rKey] else { return .ignore }

            var shouldClearResponseBody = false
            if response.httpStatusCode() == Int32(WebCore.httpStatus206PartialContent) {
                if !validatePartialResponse(
                    rangeStart: record.responseDataSize,
                    partialResponse: response,
                    previousResponse: record.response
                ) {
                    let responseURL = response.urlCopy()
                    return .validationFailed(
                        WebCore.ResourceError(
                            WTF.String(),
                            0,
                            responseURL,
                            WTF.String("Validation of partial response failed"),
                            .AccessControl
                        )
                    )
                }
            } else if record.responseDataSize != 0 {
                shouldClearResponseBody = true
            }

            if record.responseDataSize == 0 || response.httpStatusCode() != Int32(WebCore.httpStatus206PartialContent) {
                record.response = response
            }

            let callbacks = record.responseCallbacks
            record.responseCallbacks.removeAll()
            let storedResponse = record.response
            let fetchKey = record.fetchKey
            state.activeRecords[rKey] = record

            guard var fetch = state.fetches[fetchKey.registrationKey]?[fetchKey.identifier] else {
                return .deliver(callbacks, storedResponse, nil, nil, fetchKey)
            }

            if !response.isSuccessful() {
                let info = fetch.updateStatus(.Failure, .BadStatus)
                state.fetches[fetchKey.registrationKey]?[fetchKey.identifier] = fetch
                return .deliver(callbacks, storedResponse, info, nil, fetchKey)
            }

            if shouldClearResponseBody {
                assert(fetch.currentDownloadSize >= record.responseDataSize)
                fetch.currentDownloadSize -= record.responseDataSize
                record.responseDataSize = 0
                state.activeRecords[rKey] = record
                state.fetches[fetchKey.registrationKey]?[fetchKey.identifier] = fetch
            }

            let storeAction = state.makeStoreAction(for: fetchKey, responseBodyIndexToClear: shouldClearResponseBody ? record.index : nil)
            return .deliver(callbacks, storedResponse, nil, storeAction, fetchKey)
        }

        switch action {
        case .ignore: break
        case .validationFailed(let error):
            recordDidFinish(recordID, error)
        case .deliver(let callbacks, let storedResponse, let badStatusInfo, let storeAction, let fetchKey):
            for callback in callbacks { completeResponseValue(callback, storedResponse) }
            if let badStatusInfo { notifyBackgroundFetchUpdate(badStatusInfo, fetchKey: fetchKey) }
            if let storeAction {
                let weakEngine = WeakPtrEngine(self, .Yes)
                storeFetch(storeAction) { weakEngine.get()?.handleStoreResult($0, fetchKey: fetchKey) }
            }
        }
    }

    @cxx
    @implementation
    @MainActor
    func recordDidReceiveResponseBodyChunk(
        _ recordID: WebCore.BackgroundFetchRecordIdentifier,
        _ borrowedData: borrowing WebCore.SharedBuffer
    ) {
        let data = copy borrowedData
        let chunkSize = UInt64(data.size())

        struct ChunkAction {
            var fetchKey: FetchLookupKey
            var index: Int
            var exceededInfo: WebCore.BackgroundFetchInformation?
            var progressInfo: WebCore.BackgroundFetchInformation?
            var shouldStoreChunk = false
            var bodyCallbacks: [RetrieveRecordResponseBodyCallbackArgument] = []
        }

        let action = backgroundFetchEngineStates.withState(for: m_swiftKey.toUInt64()) { state -> ChunkAction? in
            let rKey = recordID.toUInt64()
            guard var record = state.activeRecords[rKey] else { return nil }
            record.responseDataSize += chunkSize
            state.activeRecords[rKey] = record

            let fetchKey = record.fetchKey
            var result = ChunkAction(fetchKey: fetchKey, index: record.index, bodyCallbacks: record.responseBodyCallbacks)
            if var fetch = state.fetches[fetchKey.registrationKey]?[fetchKey.identifier] {
                fetch.currentDownloadSize += chunkSize
                if fetch.downloadTotal != 0 && fetch.currentDownloadSize >= fetch.downloadTotal {
                    result.exceededInfo = fetch.updateStatus(.Failure, .DownloadTotalExceeded)
                } else {
                    result.progressInfo = fetch.updateStatus(fetch.result, fetch.failureReason)
                    result.shouldStoreChunk = true
                }
                state.fetches[fetchKey.registrationKey]?[fetchKey.identifier] = fetch
            }
            return result
        }

        guard let action else { return }

        if let exceededInfo = action.exceededInfo {
            notifyBackgroundFetchUpdate(exceededInfo, fetchKey: action.fetchKey)
        } else {
            if let progressInfo = action.progressInfo {
                notifyBackgroundFetchUpdate(progressInfo, fetchKey: action.fetchKey)
            }
            if action.shouldStoreChunk {
                let weakEngine = WeakPtrEngine(self, .Yes)
                m_store.get()
                    .storeFetchResponseBodyChunk(
                        action.fetchKey.registrationKey.key,
                        action.fetchKey.identifier.identifier,
                        action.index,
                        data,
                        .init(
                            consuming: .init { result in
                                MainActor.assumeIsolated { weakEngine.get()?.handleStoreResult(result, fetchKey: action.fetchKey) }
                            }
                        )
                    )
            }
        }

        if !action.bodyCallbacks.isEmpty {
            let bufferCopy = Self.copySharedBuffer(data)
            for callback in action.bodyCallbacks {
                invokeBodyChunk(callback, bufferCopy, keepCallback: true)
            }
        }
    }

    @cxx
    @implementation
    @MainActor
    func recordDidFinish(_ recordID: WebCore.BackgroundFetchRecordIdentifier, _ error: WebCore.ResourceError) {
        struct FinishAction {
            var responseCallbacks: [RetrieveRecordResponseCallbackArgument]
            var bodyCallbacks: [RetrieveRecordResponseBodyCallbackArgument]
            var notificationInfo: WebCore.BackgroundFetchInformation?
            var fetchKey: FetchLookupKey
        }

        let action = backgroundFetchEngineStates.withState(for: m_swiftKey.toUInt64()) { state -> FinishAction? in
            let rKey = recordID.toUInt64()
            guard var record = state.activeRecords[rKey] else { return nil }
            record.isCompleted = true
            let responseCallbacks = record.responseCallbacks
            record.responseCallbacks.removeAll()
            let bodyCallbacks = record.responseBodyCallbacks
            record.responseBodyCallbacks.removeAll()
            let fetchKey = record.fetchKey
            state.activeRecords[rKey] = record

            var notificationInfo: WebCore.BackgroundFetchInformation?
            if var fetch = state.fetches[fetchKey.registrationKey]?[fetchKey.identifier] {
                if error.isNull() {
                    if fetch.recordIDs.allSatisfy({ state.activeRecords[$0.toUInt64()]?.isCompleted == true }) {
                        notificationInfo = fetch.updateStatus(.Success, .EmptyString)
                    }
                } else {
                    // FIXME: We probably want to handle recoverable errors (We could use NetworkStateNotifier). For now, all errors are terminal.
                    notificationInfo = fetch.updateStatus(.Failure, .FetchError)
                }
                state.fetches[fetchKey.registrationKey]?[fetchKey.identifier] = fetch
            }
            return FinishAction(
                responseCallbacks: responseCallbacks,
                bodyCallbacks: bodyCallbacks,
                notificationInfo: notificationInfo,
                fetchKey: fetchKey
            )
        }

        guard let action else { return }

        for callback in action.responseCallbacks {
            completeResponseError(callback, .TypeError, "Fetch failed")
        }
        for callback in action.bodyCallbacks {
            if !error.isNull() {
                invokeBodyError(callback, error)
            } else {
                invokeBodyChunk(callback, SharedBufferRefPtr(), keepCallback: false)
            }
        }
        if let notificationInfo = action.notificationInfo {
            notifyBackgroundFetchUpdate(notificationInfo, fetchKey: action.fetchKey)
        }
    }
}
