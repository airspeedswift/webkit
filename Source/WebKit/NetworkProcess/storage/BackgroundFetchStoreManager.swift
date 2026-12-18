// Copyright (C) 2023 Apple Inc. All rights reserved.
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

extension WebKit.BackgroundFetchStoreManager {
    private static let fetchSuffix: [UInt16] = Array("-backgroundfetch".utf16)

    private static func shouldUseFileMapping(_ fileSize: UInt64) -> Bool {
        fileSize >= UInt64(WTF.pageSize())
    }

    private static func fileContents(
        _ filePath: WTF.String,
        _ fileSize: UInt64
    ) -> WebKit.SharedBufferRefPtr {
        WebCore.SharedBuffer.createWithContentsOfFile(
            filePath,
            .Private,
            shouldUseFileMapping(fileSize) ? .Yes : .No
        )
    }

    @cxx
    @implementation
    static func createNewStorageIdentifier() -> WTF.String {
        WTF.String(utf16Units: WTF.createVersion4UUIDString().utf16Units + fetchSuffix)
    }

    @cxx
    @implementation
    static func createFetchResponseBodyFile(_ identifier: WTF.String, _ index: Int) -> WTF.String {
        WTF.String(utf16Units: identifier.utf16Units + Array("-".utf16) + Array(Swift.String(UInt(bitPattern: index)).utf16))
    }

    @cxx
    @implementation
    static func removeFilesWithPrefix(_ directoryPath: WTF.String, _ identifier: WTF.String) {
        let prefix = identifier.utf16Units
        let fileNames = WTF.FileSystemImpl.listDirectory(directoryPath)
        for fileName in fileNames where fileName.hasPrefix(utf16Units: prefix) {
            _ = WTF.FileSystemImpl.deleteFile(WebKit.fileSystemPathByAppendingComponent(directoryPath, fileName))
        }
    }

    @cxx
    @implementation
    static func removeFetchAndResponseBodies(_ filePath: WTF.String) {
        _ = WTF.FileSystemImpl.deleteFile(filePath)
        var index = 0
        while WTF.FileSystemImpl.deleteFile(createFetchResponseBodyFile(filePath, index)) {
            index &+= 1
        }
    }

    @cxx
    @implementation
    static func readStoredFetches(_ directoryPath: WTF.String) -> WebKit.BackgroundFetchStoreManager.StoredFetches {
        var fetches = WebKit.BackgroundFetchStoreManager.StoredFetches()
        let fileNames = WTF.FileSystemImpl.listDirectory(directoryPath)
        for fileName in fileNames where fileName.hasSuffix(utf16Units: fetchSuffix) {
            let fetchPath = WebKit.fileSystemPathByAppendingComponent(directoryPath, fileName)
            guard let fileSize = WTF.FileSystemImpl.fileSize(fetchPath).value else {
                continue
            }
            fetches.append(consuming: .init(first: fileContents(fetchPath, UInt64(fileSize)), second: fileName))
        }
        return fetches
    }

    @cxx
    @implementation
    static func readResponseBody(_ filePath: WTF.String) -> WebKit.SharedBufferRefPtr {
        guard let fileSize = WTF.FileSystemImpl.fileSize(filePath).value else {
            return WebKit.SharedBufferRefPtr()
        }
        return fileContents(filePath, UInt64(fileSize))
    }

    @cxx
    @implementation
    static func writeFetch(
        _ filePath: WTF.String,
        _ responseBodyIndexToClear: WebKit.OptionalSize,
        _ data: WebKit.UInt8Vector
    ) -> WebCore.BackgroundFetchStore.StoreResult {
        let size = UInt64(data.size())
        let writtenSize = WebKit.fileSystemOverwriteEntireFile(filePath, data)
        guard let written = writtenSize.value, UInt64(written) == size else {
            return .InternalError
        }
        if let index = responseBodyIndexToClear.value {
            _ = WTF.FileSystemImpl.deleteFile(createFetchResponseBodyFile(filePath, Int(bitPattern: UInt(truncatingIfNeeded: index))))
        }
        return .OK
    }

    @cxx
    @implementation
    static func writeResponseBodyChunk(
        _ filePath: WTF.String,
        _ borrowedData: borrowing WebCore.SharedBuffer
    ) -> WebCore.BackgroundFetchStore.StoreResult {
        let data = copy borrowedData
        var handle = WTF.FileSystemImpl.openFile(filePath, .ReadWrite)
        guard handle.isValid() else {
            return .InternalError
        }
        guard let written = WebKit.fileHandleWrite(&handle, data).value else {
            return .InternalError
        }
        return UInt64(written) == UInt64(data.size()) ? .OK : .InternalError
    }
}

// MARK: - BackgroundFetchStoreImpl

private struct BackgroundFetchOriginKey: Hashable {
    let topOrigin: Swift.String
    let clientOrigin: Swift.String

    init(_ origin: WebCore.ClientOrigin) {
        topOrigin = origin.topOrigin.toString().description
        clientOrigin = origin.clientOrigin.toString().description
    }
}

private struct BackgroundFetchKey: Hashable {
    let scope: Swift.String
    let identifier: Swift.String
}

private struct PerClientOriginFetches {
    var fetchToFilenames: [BackgroundFetchKey: Swift.String] = [:]
    var initializationCallbackIDs: [UInt64] = []
}

@MainActor
private var bgFetchInitCallbacks: [UInt64: () -> Void] = [:]
@MainActor
private var nextBgFetchInitCallbackID: UInt64 = 1

@MainActor
private func registerBgFetchInitCallback(_ callback: @escaping () -> Void) -> UInt64 {
    let id = nextBgFetchInitCallbackID
    nextBgFetchInitCallbackID &+= 1
    bgFetchInitCallbacks[id] = callback
    return id
}

@MainActor
private func runBgFetchInitCallbacks(_ ids: [UInt64]) {
    let callbacks = ids.compactMap { bgFetchInitCallbacks.removeValue(forKey: $0) }
    for callback in callbacks {
        callback()
    }
}

private struct BackgroundFetchInformation {
    let origin: WebCore.ClientOrigin
    let scope: Swift.String
    let identifier: Swift.String
}

private struct BackgroundFetchStoreImplState {
    var perClientOriginFetches: [BackgroundFetchOriginKey: PerClientOriginFetches] = [:]
    var filenameToFetch: [Swift.String: BackgroundFetchInformation] = [:]
}

private let backgroundFetchStoreImplStates = StateTable { BackgroundFetchStoreImplState() }

private final class BackgroundFetchVoidReply {
    private var handler: WTF.VoidCompletionHandler?

    init(_ handler: consuming WTF.VoidCompletionHandler) {
        self.handler = .some(handler)
    }

    func complete() {
        guard var handler = handler.take() else {
            return
        }
        handler()
    }
}

private final class BackgroundFetchStoreResultReply {
    private var handler: WebKit.BackgroundFetchStoreImpl.StoreResultCallbackArgument?

    init(_ handler: WebKit.BackgroundFetchStoreImpl.StoreResultCallbackArgument) {
        self.handler = handler
    }

    func complete(_ result: WebCore.BackgroundFetchStore.StoreResult) {
        guard var handler = handler.take()?.take() else {
            return
        }
        handler(result)
    }
}

private final class BackgroundFetchIdentifiersReply {
    private var handler: WebCore.StringVectorCompletionHandlerArgument?

    init(_ handler: WebCore.StringVectorCompletionHandlerArgument) {
        self.handler = handler
    }

    func complete(_ identifiers: consuming WebCore.ServiceWorkerStringVector) {
        guard var handler = handler.take()?.take() else {
            return
        }
        handler(consuming: identifiers)
    }
}

private final class BackgroundFetchStateReply {
    private var handler: WebKit.BackgroundFetchStoreImpl.StateCallbackArgument?

    init(_ handler: WebKit.BackgroundFetchStoreImpl.StateCallbackArgument) {
        self.handler = handler
    }

    func complete(_ state: consuming WebKit.BackgroundFetchStoreImpl.OptionalBackgroundFetchState) {
        guard var handler = handler.take()?.take() else {
            return
        }
        handler(consuming: state)
    }
}

private final class BackgroundFetchRetrieveBodyReply {
    private var handler: WebCore.BackgroundFetchStore.RetrieveRecordResponseBodyCallback?

    init(_ handler: consuming WebCore.BackgroundFetchStore.RetrieveRecordResponseBodyCallback) {
        self.handler = .some(handler)
    }

    func completeNotFound() {
        guard let handler = handler.take() else {
            return
        }
        handler(
            consuming: WTF.makeUnexpected(
                WebCore.ResourceError(WTF.String(WebCore.errorDomainWebKitInternal), 0, WTF.URL(), WTF.String("Record not found"))
            )
        )
    }

    func complete(_ buffer: WebKit.SharedBufferRefPtr) {
        guard let handler = handler.take() else {
            return
        }
        handler(consuming: WTF.makeExpected(buffer))
    }
}

extension WebKit.BackgroundFetchStoreImpl {
    @cxx
    @implementation
    func swiftDestroy() {
        backgroundFetchStoreImplStates.remove(for: swiftKey())
    }

    private func registerFetch(
        _ origin: WebCore.ClientOrigin,
        _ key: WebCore.ServiceWorkerRegistrationKey,
        _ backgroundFetchIdentifier: WTF.String,
        _ fetchStorageIdentifier: WTF.String
    ) {
        let originKey = BackgroundFetchOriginKey(origin)
        let scope = key.scopeCopy().stringCopy().description
        let id = backgroundFetchIdentifier.description
        let storageID = fetchStorageIdentifier.description
        let fetchKey = BackgroundFetchKey(scope: scope, identifier: id)

        backgroundFetchStoreImplStates.withState(for: swiftKey()) { state in
            state.filenameToFetch[storageID] = BackgroundFetchInformation(
                origin: origin,
                scope: scope,
                identifier: id
            )
            state.perClientOriginFetches[originKey]?.fetchToFilenames[fetchKey] = storageID
        }
    }

    @cxx
    @implementation
    @MainActor
    override func initializeFetches(
        _ key: WebCore.ServiceWorkerRegistrationKey,
        _ callback: WebKit.VoidCallbackArgument
    ) {
        let reply = BackgroundFetchVoidReply(callback.take())
        let origin = WebCore.ClientOrigin(
            topOrigin: key.topOriginCopy(),
            clientOrigin: WebCore.SecurityOriginData.fromURL(key.scopeCopy())
        )
        initializeFetchesForOrigin(origin) {
            reply.complete()
        }
    }

    @MainActor
    private func initializeFetchesForOrigin(
        _ origin: WebCore.ClientOrigin,
        _ completion: @escaping () -> Void
    ) {
        guard let manager = m_manager.get().get() else {
            completion()
            return
        }

        let originKey = BackgroundFetchOriginKey(origin)
        let callbackID = registerBgFetchInitCallback(completion)
        let shouldDispatch = backgroundFetchStoreImplStates.withState(for: swiftKey()) { state -> Bool in
            if let existing = state.perClientOriginFetches[originKey], existing.initializationCallbackIDs.isEmpty {
                return false
            }
            var entry = state.perClientOriginFetches[originKey] ?? PerClientOriginFetches()
            entry.initializationCallbackIDs.append(callbackID)
            state.perClientOriginFetches[originKey] = entry
            return true
        }
        if !shouldDispatch {
            runBgFetchInitCallbacks([callbackID])
            return
        }

        dispatchInitializeOnWorkQueue(origin, manager)
    }

    private func dispatchToBackgroundFetchManager(
        _ origin: WebCore.ClientOrigin,
        _ callback: consuming WebKit.BackgroundFetchStoreImpl.DispatchManagerCallback
    ) {
        guard let manager = m_manager.get().get() else {
            let fn = consume callback
            fn(nil)
            return
        }
        manager.dispatchTaskToBackgroundFetchManager(origin, consuming: callback)
    }

    private static func dispatchToMainRunLoop(_ callback: consuming WTF.VoidCompletionHandler) {
        WebKit.callOnMainRunLoopHandler(consuming: callback)
    }

    private func dispatchInitializeOnWorkQueue(
        _ origin: WebCore.ClientOrigin,
        _ manager: WebKit.NetworkStorageManager
    ) {
        dispatchToBackgroundFetchManager(
            origin,
            WebKit.BackgroundFetchStoreImpl.DispatchManagerCallback { [self] bgManager in
                guard let bgManager else {
                    Self.dispatchToMainRunLoop(
                        .init { [self] in
                            finishInitializeOrigin(origin, WebKit.BackgroundFetchStoreManager.StoredFetches(), manager)
                        }
                    )
                    return
                }
                bgManager.initializeFetches(
                    consuming: .init { [self] fetches in
                        Self.dispatchToMainRunLoop(
                            .init { [self] in
                                finishInitializeOrigin(origin, fetches, manager)
                            }
                        )
                    }
                )
            }
        )
    }

    private func finishInitializeOrigin(
        _ origin: WebCore.ClientOrigin,
        _ fetches: WebKit.BackgroundFetchStoreManager.StoredFetches,
        _ manager: WebKit.NetworkStorageManager
    ) {
        if let server = m_server.get() {
            let engine = server.backgroundFetchEngine()
            for index in 0..<fetches.size() {
                let fetch = fetches[index]
                guard let buffer = fetch.first.get() else {
                    continue
                }
                let storageIdentifier = fetch.second
                Self.addFetchFromStore(
                    engine,
                    buffer,
                    Self.AddFetchCallback { [self] result in
                        if result.identifier.isEmpty() {
                            let isolatedID = storageIdentifier.isolatedCopy()
                            dispatchToBackgroundFetchManager(
                                origin,
                                WebKit.BackgroundFetchStoreImpl.DispatchManagerCallback { bgManager in
                                    bgManager?.clearFetch(isolatedID, consuming: .init {})
                                }
                            )
                            return
                        }
                        registerFetch(origin, result.key, result.identifier, storageIdentifier)
                    }
                )
            }
        }

        let originKey = BackgroundFetchOriginKey(origin)
        let callbackIDs = backgroundFetchStoreImplStates.withState(for: swiftKey()) { state -> [UInt64] in
            guard var entry = state.perClientOriginFetches[originKey] else {
                return []
            }
            let pending = entry.initializationCallbackIDs
            entry.initializationCallbackIDs = []
            state.perClientOriginFetches[originKey] = entry
            return pending
        }
        MainActor.assumeIsolated {
            runBgFetchInitCallbacks(callbackIDs)
        }
    }

    @cxx
    @implementation
    override func clearFetch(
        _ key: WebCore.ServiceWorkerRegistrationKey,
        _ identifier: WTF.String,
        _ callback: WebKit.VoidCallbackArgument
    ) {
        let reply = BackgroundFetchVoidReply(callback.take())
        guard m_manager.get().get() != nil else {
            reply.complete()
            return
        }

        let origin = key.clientOrigin()
        let originKey = BackgroundFetchOriginKey(origin)
        let fetchKey = BackgroundFetchKey(scope: key.scopeCopy().stringCopy().description, identifier: identifier.description)

        let fetchStorageIdentifier = backgroundFetchStoreImplStates.withState(for: swiftKey()) { state -> Swift.String? in
            guard var entry = state.perClientOriginFetches[originKey],
                let storageID = entry.fetchToFilenames.removeValue(forKey: fetchKey)
            else {
                return nil
            }
            state.perClientOriginFetches[originKey] = entry
            state.filenameToFetch.removeValue(forKey: storageID)
            return storageID
        }

        guard let fetchStorageIdentifier, !fetchStorageIdentifier.isEmpty else {
            reply.complete()
            return
        }

        let storageIDString = WTF.String(fetchStorageIdentifier)
        let isolatedID = storageIDString.isolatedCopy()
        dispatchToBackgroundFetchManager(
            origin,
            WebKit.BackgroundFetchStoreImpl.DispatchManagerCallback { [self] bgManager in
                let finish = {
                    Self.dispatchToMainRunLoop(
                        .init { [self] in
                            if let manager = m_manager.get().get() {
                                manager.notifyBackgroundFetchChange(storageIDString, .Removal)
                            }
                            reply.complete()
                        }
                    )
                }
                guard let bgManager else {
                    finish()
                    return
                }
                bgManager.clearFetch(isolatedID, consuming: .init { finish() })
            }
        )
    }

    @cxx
    @implementation
    override func clearAllFetches(
        _ key: WebCore.ServiceWorkerRegistrationKey,
        _ callback: WebKit.VoidCallbackArgument
    ) {
        let reply = BackgroundFetchVoidReply(callback.take())
        guard m_manager.get().get() != nil else {
            reply.complete()
            return
        }

        let origin = key.clientOrigin()
        let originKey = BackgroundFetchOriginKey(origin)
        let scope = key.scopeCopy().stringCopy().description

        let removedIdentifiers = backgroundFetchStoreImplStates.withState(for: swiftKey()) { state -> [Swift.String]? in
            guard var entry = state.perClientOriginFetches[originKey] else {
                return nil
            }
            var removed: [Swift.String] = []
            for (fetchKey, storageID) in entry.fetchToFilenames where fetchKey.scope == scope {
                removed.append(storageID)
                state.filenameToFetch.removeValue(forKey: storageID)
            }
            for (fetchKey, _) in entry.fetchToFilenames where fetchKey.scope == scope {
                entry.fetchToFilenames.removeValue(forKey: fetchKey)
            }
            state.perClientOriginFetches[originKey] = entry
            return removed
        }

        guard let removedIdentifiers else {
            reply.complete()
            return
        }

        var cxxIdentifiers = WebCore.ServiceWorkerStringVector()
        for storageID in removedIdentifiers {
            cxxIdentifiers.append(consuming: WTF.String(storageID))
        }

        dispatchToBackgroundFetchManager(
            origin,
            WebKit.BackgroundFetchStoreImpl.DispatchManagerCallback { [self] bgManager in
                let finish = {
                    Self.dispatchToMainRunLoop(
                        .init { [self] in
                            if let manager = m_manager.get().get() {
                                for storageID in removedIdentifiers {
                                    manager.notifyBackgroundFetchChange(WTF.String(storageID), .Removal)
                                }
                            }
                            reply.complete()
                        }
                    )
                }
                guard let bgManager else {
                    finish()
                    return
                }
                bgManager.clearAllFetches(cxxIdentifiers, consuming: .init { finish() })
            }
        )
    }

    @cxx
    @implementation
    override func storeFetch(
        _ key: WebCore.ServiceWorkerRegistrationKey,
        _ identifier: WTF.String,
        _ downloadTotal: UInt64,
        _ uploadTotal: UInt64,
        _ responseBodyIndexToClear: WebKit.OptionalSize,
        _ fetchData: WebCore.ServiceWorkerByteVector,
        _ callback: StoreResultCallbackArgument
    ) {
        let reply = BackgroundFetchStoreResultReply(callback)
        guard m_manager.get().get() != nil else {
            reply.complete(.InternalError)
            return
        }

        let origin = key.clientOrigin()
        let originKey = BackgroundFetchOriginKey(origin)
        let fetchKey = BackgroundFetchKey(scope: key.scopeCopy().stringCopy().description, identifier: identifier.description)

        let lookup = backgroundFetchStoreImplStates.withState(for: swiftKey()) { state -> (exists: Bool, existingID: Swift.String?) in
            guard let entry = state.perClientOriginFetches[originKey] else {
                return (false, nil)
            }
            return (true, entry.fetchToFilenames[fetchKey])
        }
        if !lookup.exists {
            reply.complete(.InternalError)
            return
        }

        let isNew: Bool
        let storageIDString: WTF.String
        if let existingID = lookup.existingID, !existingID.isEmpty {
            isNew = false
            storageIDString = WTF.String(existingID)
        } else {
            isNew = true
            storageIDString = WebKit.BackgroundFetchStoreManager.createNewStorageIdentifier()
        }
        let isolatedID = storageIDString.isolatedCopy()
        let keyCopy = copy key
        let identifierCopy = copy identifier

        dispatchToBackgroundFetchManager(
            origin,
            WebKit.BackgroundFetchStoreImpl.DispatchManagerCallback { [self] bgManager in
                let finish: (WebCore.BackgroundFetchStore.StoreResult) -> Void = { result in
                    Self.dispatchToMainRunLoop(
                        .init { [self] in
                            if result == .OK {
                                if let manager = m_manager.get().get() {
                                    manager.notifyBackgroundFetchChange(storageIDString, isNew ? .Addition : .Update)
                                }
                                registerFetch(origin, keyCopy, identifierCopy, storageIDString)
                            }
                            reply.complete(result)
                        }
                    )
                }
                guard let bgManager else {
                    finish(.InternalError)
                    return
                }
                bgManager.storeFetch(
                    isolatedID,
                    downloadTotal,
                    uploadTotal,
                    responseBodyIndexToClear,
                    consuming: fetchData,
                    consuming: .init { result in finish(result) }
                )
            }
        )
    }

    @cxx
    @implementation
    override func storeFetchResponseBodyChunk(
        _ key: WebCore.ServiceWorkerRegistrationKey,
        _ identifier: WTF.String,
        _ index: Int,
        _ data: borrowing WebCore.SharedBuffer,
        _ callback: StoreResultCallbackArgument
    ) {
        let reply = BackgroundFetchStoreResultReply(callback)
        guard m_manager.get().get() != nil else {
            reply.complete(.InternalError)
            return
        }

        let origin = key.clientOrigin()
        let originKey = BackgroundFetchOriginKey(origin)
        let fetchKey = BackgroundFetchKey(scope: key.scopeCopy().stringCopy().description, identifier: identifier.description)

        let existingID = backgroundFetchStoreImplStates.withState(for: swiftKey()) { state -> Swift.String? in
            state.perClientOriginFetches[originKey]?.fetchToFilenames[fetchKey]
        }
        guard let existingID, !existingID.isEmpty else {
            reply.complete(.InternalError)
            return
        }

        let storageIDString = WTF.String(existingID)
        let isolatedID = storageIDString.isolatedCopy()
        let bufferCopy = copy data
        dispatchToBackgroundFetchManager(
            origin,
            WebKit.BackgroundFetchStoreImpl.DispatchManagerCallback { [self] bgManager in
                let finish: (WebCore.BackgroundFetchStore.StoreResult) -> Void = { result in
                    Self.dispatchToMainRunLoop(
                        .init { [self] in
                            if result == .OK, let manager = m_manager.get().get() {
                                manager.notifyBackgroundFetchChange(storageIDString, .Update)
                            }
                            reply.complete(result)
                        }
                    )
                }
                guard let bgManager else {
                    finish(.InternalError)
                    return
                }
                bgManager.storeFetchResponseBodyChunk(isolatedID, index, bufferCopy, consuming: .init { result in finish(result) })
            }
        )
    }

    @cxx
    @implementation
    override func retrieveResponseBody(
        _ key: WebCore.ServiceWorkerRegistrationKey,
        _ identifier: WTF.String,
        _ index: Int,
        _ callback: WebCore.SWServer.Connection.RetrieveRecordResponseBodyCallbackArgument
    ) {
        let reply = BackgroundFetchRetrieveBodyReply(callback.take())
        guard m_manager.get().get() != nil else {
            reply.completeNotFound()
            return
        }

        let origin = key.clientOrigin()
        let originKey = BackgroundFetchOriginKey(origin)
        let fetchKey = BackgroundFetchKey(scope: key.scopeCopy().stringCopy().description, identifier: identifier.description)

        let existingID = backgroundFetchStoreImplStates.withState(for: swiftKey()) { state -> Swift.String? in
            state.perClientOriginFetches[originKey]?.fetchToFilenames[fetchKey]
        }
        guard let existingID, !existingID.isEmpty else {
            reply.completeNotFound()
            return
        }

        let isolatedID = WTF.String(existingID).isolatedCopy()
        dispatchToBackgroundFetchManager(
            origin,
            WebKit.BackgroundFetchStoreImpl.DispatchManagerCallback { bgManager in
                guard let bgManager else {
                    Self.dispatchToMainRunLoop(.init { reply.complete(WebKit.SharedBufferRefPtr()) })
                    return
                }
                bgManager.retrieveResponseBody(
                    isolatedID,
                    index,
                    consuming: .init { buffer in
                        Self.dispatchToMainRunLoop(.init { reply.complete(buffer) })
                    }
                )
            }
        )
    }

    @MainActor
    private func loadAllFetches(_ completion: @escaping () -> Void) {
        guard let server = m_server.get() else {
            completion()
            return
        }
        server.getAllOrigins(
            .init(
                consuming: .init { [self] origins in
                    let originVector = Self.originsToVector(origins)
                    if originVector.isEmpty() {
                        completion()
                        return
                    }
                    var remaining = Int(originVector.size())
                    for index in 0..<originVector.size() {
                        initializeFetchesForOrigin(originVector[index]) {
                            remaining -= 1
                            if remaining == 0 {
                                completion()
                            }
                        }
                    }
                }
            )
        )
    }

    @MainActor
    private func fetchInformationFromFilename(
        _ filename: WTF.String,
        _ completion: @escaping (WebCore.ServiceWorkerRegistrationKey, WTF.String) -> Void
    ) {
        let name = filename.description
        loadAllFetches { [self] in
            let info = backgroundFetchStoreImplStates.withState(for: swiftKey()) { $0.filenameToFetch[name] }
            guard let info else {
                completion(WebCore.ServiceWorkerRegistrationKey(), WTF.String())
                return
            }
            let key = WebCore.ServiceWorkerRegistrationKey(
                info.origin.topOrigin,
                Self.makeURL(WTF.String(info.scope))
            )
            completion(key, WTF.String(info.identifier))
        }
    }

    @cxx
    @implementation
    @MainActor
    func getAllBackgroundFetchIdentifiers(_ callback: WebCore.StringVectorCompletionHandlerArgument) {
        let reply = BackgroundFetchIdentifiersReply(callback)
        loadAllFetches { [self] in
            var identifiers = WebCore.ServiceWorkerStringVector()
            let keys = backgroundFetchStoreImplStates.withState(for: swiftKey()) { Array($0.filenameToFetch.keys) }
            for key in keys {
                identifiers.append(consuming: WTF.String(key))
            }
            reply.complete(identifiers)
        }
    }

    @cxx
    @implementation
    @MainActor
    func getBackgroundFetchState(
        _ backgroundFetchIdentifier: WTF.String,
        _ callback: StateCallbackArgument
    ) {
        let reply = BackgroundFetchStateReply(callback)
        fetchInformationFromFilename(backgroundFetchIdentifier) { [self] key, identifier in
            guard let server = m_server.get() else {
                reply.complete(Self.OptionalBackgroundFetchState())
                return
            }
            let stateInfoOpt = server.backgroundFetchEngine().backgroundFetchState(key, identifier)
            guard let stateInfo = stateInfoOpt.value else {
                reply.complete(Self.OptionalBackgroundFetchState())
                return
            }
            let info = stateInfo.information
            let state = WebKit.BackgroundFetchState(
                topOrigin: key.topOriginCopy(),
                scope: key.scopeCopy(),
                identifier: info.identifier,
                options: stateInfo.options,
                downloadTotal: info.downloadTotal,
                downloaded: info.downloaded,
                uploadTotal: info.uploadTotal,
                uploaded: info.uploaded,
                result: info.result,
                failureReason: info.failureReason,
                isPaused: stateInfo.isPaused
            )
            reply.complete(Self.OptionalBackgroundFetchState(state))
        }
    }

    @cxx
    @implementation
    @MainActor
    func abortBackgroundFetch(
        _ filename: WTF.String,
        _ callback: WebKit.VoidCallbackArgument
    ) {
        let reply = BackgroundFetchVoidReply(callback.take())
        fetchInformationFromFilename(filename) { [self] key, identifier in
            if let server = m_server.get(), !identifier.isNull() {
                server.backgroundFetchEngine().abortBackgroundFetch(key, identifier)
            }
            reply.complete()
        }
    }

    @cxx
    @implementation
    @MainActor
    func pauseBackgroundFetch(
        _ filename: WTF.String,
        _ callback: WebKit.VoidCallbackArgument
    ) {
        let reply = BackgroundFetchVoidReply(callback.take())
        fetchInformationFromFilename(filename) { [self] key, identifier in
            if let server = m_server.get(), !identifier.isNull() {
                server.backgroundFetchEngine().pauseBackgroundFetch(key, identifier)
            }
            reply.complete()
        }
    }

    @cxx
    @implementation
    @MainActor
    func resumeBackgroundFetch(
        _ filename: WTF.String,
        _ callback: WebKit.VoidCallbackArgument
    ) {
        let reply = BackgroundFetchVoidReply(callback.take())
        fetchInformationFromFilename(filename) { [self] key, identifier in
            if let server = m_server.get(), !identifier.isNull() {
                server.backgroundFetchEngine().resumeBackgroundFetch(key, identifier)
            }
            reply.complete()
        }
    }

    @cxx
    @implementation
    @MainActor
    func clickBackgroundFetch(
        _ filename: WTF.String,
        _ callback: WebKit.VoidCallbackArgument
    ) {
        let reply = BackgroundFetchVoidReply(callback.take())
        fetchInformationFromFilename(filename) { [self] key, identifier in
            if let server = m_server.get(), !identifier.isNull() {
                server.backgroundFetchEngine().clickBackgroundFetch(key, identifier)
            }
            reply.complete()
        }
    }
}
