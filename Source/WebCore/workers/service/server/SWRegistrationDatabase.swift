//
// Copyright (C) 2021-2023 Apple Inc. All rights reserved.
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

// Persistent storage for service worker registrations and their scripts.
// The schema and its V2 migration are the on-disk format; do not change them.

internal import Foundation
import Synchronization
internal import WebCore_Private.Core.ClientOrigin
internal import WebCore_Private.Core.PrivateClickMeasurementSwift
internal import WebCore_Private.Core.SQLiteConnection
internal import WebCore_Private.Core.SQLiteFileSystem
internal import WebCore_Private.Core.SWRegistrationDatabase
internal import WebCore_Private.Core.SWServer
internal import WebCore_Private.Core.SecurityOriginData
internal import WebCore_Private.Core.ServiceWorkerContextData
internal import WebCore_Private.Core.ServiceWorkerRegistrationData
internal import WebCore_Private.Core.ServiceWorkerRegistrationKey
internal import WebCore_Private.Core.ServiceWorkerRoute
internal import WebCore_Private.Core.ServiceWorkerTypes
internal import WebCore_Private.Core.SharedBuffer
internal import wtf

#if canImport(CryptoKit)
private import CryptoKit
#endif

#if canImport(os)
import os
#endif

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

internal typealias SWDB = WebCore.SWRegistrationDatabase

private let currentSWRegistrationVersion: Int32 = 2
private let currentSWRegistrationSchemaVersion: UInt64 = 8
private let scriptVersionComponent = "V1"

private let recordsColumns: StaticString = """
    key TEXT NOT NULL ON CONFLICT FAIL UNIQUE ON CONFLICT REPLACE\
    , origin TEXT NOT NULL ON CONFLICT FAIL\
    , scopeURL TEXT NOT NULL ON CONFLICT FAIL\
    , topOrigin TEXT NOT NULL ON CONFLICT FAIL\
    , lastUpdateCheckTime DOUBLE NOT NULL ON CONFLICT FAIL\
    , updateViaCache TEXT NOT NULL ON CONFLICT FAIL\
    , scriptURL TEXT NOT NULL ON CONFLICT FAIL\
    , workerType TEXT NOT NULL ON CONFLICT FAIL\
    , contentSecurityPolicy BLOB NOT NULL ON CONFLICT FAIL\
    , crossOriginEmbedderPolicy BLOB NOT NULL ON CONFLICT FAIL\
    , referrerPolicy TEXT NOT NULL ON CONFLICT FAIL\
    , scriptResourceMap BLOB NOT NULL ON CONFLICT FAIL\
    , certificateInfo BLOB NOT NULL ON CONFLICT FAIL\
    , preloadState BLOB NOT NULL ON CONFLICT FAIL\
    , routes BLOB NOT NULL ON CONFLICT FAIL
    """

private var createRecordsTable: SQLText {
    "CREATE TABLE Records(\(SQLText(stringLiteral: recordsColumns)))"
}

private enum SWRegistrationStatement: UInt32, SQLiteStatementKey {
    case getAllRecords
    case getRecordsByTopOrigin
    case getAllTopOrigins
    case countAllRecords
    case insertRecord
    case deleteRecord

    var sql: SQLText {
        switch self {
        case .getAllRecords:
            "SELECT * FROM Records;"
        case .getRecordsByTopOrigin:
            "SELECT * FROM Records WHERE topOrigin = ?;"
        case .getAllTopOrigins:
            "SELECT DISTINCT topOrigin, origin FROM Records;"
        case .countAllRecords:
            "SELECT COUNT(*) FROM Records;"
        case .insertRecord:
            "INSERT INTO Records VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)"
        case .deleteRecord:
            "DELETE FROM Records WHERE key = ?"
        }
    }
}

private enum PrepareResult {
    case ready
    case failed
    case failedKeepingConnection
}

// WebCore's ServiceWorker and Storage log channels.
private enum SWRegistrationLog {
    case serviceWorker
    case storage

    #if canImport(os)
    private static let serviceWorkerLogger = os.Logger(subsystem: "com.apple.WebKit", category: "ServiceWorker")
    private static let storageLogger = os.Logger(subsystem: "com.apple.WebKit", category: "Storage")

    private var logger: os.Logger {
        switch self {
        case .serviceWorker:
            Self.serviceWorkerLogger
        case .storage:
            Self.storageLogger
        }
    }
    #endif

    func log(_ message: Swift.String) {
        #if canImport(os)
        logger.log("\(message, privacy: .public)")
        #endif
    }

    func error(_ message: Swift.String) {
        #if canImport(os)
        logger.error("\(message, privacy: .public)")
        #endif
    }

    func error(_ message: Swift.String, _ database: SQLiteDatabase) {
        #if canImport(os)
        logger.error(
            "\(message, privacy: .public) (\(database.lastErrorCode, privacy: .public)) - \(database.lastErrorMessage, privacy: .private)"
        )
        #endif
    }

    func error(_ message: Swift.String, path: Swift.String, _ suffix: Swift.String = "") {
        #if canImport(os)
        logger.error("\(message, privacy: .public)\(path, privacy: .private)\(suffix, privacy: .public)")
        #endif
    }
}

private func migrateToVersion2(_ database: SQLiteDatabase) throws(SQLiteError) {
    try database.execute("ALTER TABLE Records RENAME TO RecordsOld")
    try database.execute(createRecordsTable)
    try database.execute(
        """
        INSERT INTO Records SELECT key, origin, scopeURL, topOrigin, lastUpdateCheckTime, updateViaCache, scriptURL, workerType, \
        contentSecurityPolicy, crossOriginEmbedderPolicy, referrerPolicy, scriptResourceMap, certificateInfo, preloadState, \
        X'' FROM RecordsOld
        """
    )
    try database.execute("DROP TABLE RecordsOld")
}

// The statements an up-to-date Records table is stored as, in UTF-8: built once, since every open compares against them.
private let currentRecordsTableStatements: [[UInt8]] = {
    let columns = recordsColumns.description
    return [
        Array("CREATE TABLE Records(\(columns))".utf8),
        Array("CREATE TABLE \"Records\"(\(columns))".utf8),
    ]
}()

// Code units, as WTF::String's == compares; Swift's == is canonical equivalence.
private func isCurrentRecordsTable(_ sql: Swift.String) -> Bool {
    currentRecordsTableStatements.contains { sql.utf8.elementsEqual($0) }
}

private func ensureValidRecordsTable(_ database: SQLiteDatabase) -> Bool {
    let sql = database.tableSQL("Records")
    if isCurrentRecordsTable(sql) {
        return true
    }

    // Table exists but statement is wrong; drop it.
    if !sql.isEmpty {
        do {
            try database.execute("DROP TABLE Records")
        } catch {
            SWRegistrationLog.serviceWorker.error("SWRegistrationDatabase::ensureValidRecordsTable failed to drop existing table", database)
            return false
        }
    }

    // Table does not exist.
    do {
        try database.execute(createRecordsTable)
    } catch {
        SWRegistrationLog.serviceWorker.error("SWRegistrationDatabase::ensureValidRecordsTable failed to create table", database)
        return false
    }
    return true
}

// A step error is logged and the rows read before it are kept.
private func readRecords(
    from statement: inout SQLiteStatement,
    in database: SQLiteDatabase
) -> SWDB.RegistrationsVector {
    var records = SWDB.RegistrationsVector()
    do {
        try statement.forEachRow { row in
            let key = row.text(0)
            let origin = row.text(1)
            let scopePath = row.text(2)
            let topOrigin = row.text(3)
            let lastUpdateCheckTime = row.double(4)
            let updateViaCache = row.text(5)
            let scriptURL = row.text(6)
            let workerType = row.text(7)
            let referrerPolicy = row.text(10)
            row.withBlobs { blobs in
                if let contextData = decodeRecord(
                    keyColumn: key,
                    originColumn: origin,
                    scopePathColumn: scopePath,
                    topOriginColumn: topOrigin,
                    lastUpdateCheckTimeColumn: lastUpdateCheckTime,
                    updateViaCacheColumn: updateViaCache,
                    scriptURLColumn: scriptURL,
                    workerTypeColumn: workerType,
                    contentSecurityPolicyDataSpan: blobs.span(8),
                    coepDataSpan: blobs.span(9),
                    referrerPolicy: referrerPolicy,
                    scriptResourceMapDataSpan: blobs.span(11),
                    certificateInfoDataSpan: blobs.span(12),
                    navigationPreloadStateDataSpan: blobs.span(13),
                    routesDataSpan: blobs.span(14)
                ) {
                    records.append(consuming: contextData)
                }
            }
        }
    } catch {
        SWRegistrationLog.storage.error("SWRegistrationDatabase::importRegistrations failed on executing statement", database)
    }
    return records
}

// MARK: - Path, URL, and Enum Helpers

private func appendPathComponent(_ base: borrowing WTF.String, _ component: Swift.String) -> WTF.String {
    guard !base.isEmpty() else {
        return WTF.String(component)
    }

    let suffix = sqliteSwiftString(base).hasSuffix("/") ? component : "/\(component)"
    if base.is8Bit() {
        let characters: Span<UInt8> = WTF.bytesOfLatin1Characters(base.span8())
        var bytes: [UInt8] = []
        bytes.reserveCapacity(characters.count + suffix.utf8.count)
        for index in characters.indices {
            bytes.append(characters[index])
        }
        bytes.append(contentsOf: suffix.utf8)
        return WTF.String(WTF.latin1CharactersOfBytes(bytes.span))
    }

    let characters: Span<UInt16> = base.checkedSpan16()
    var codeUnits: [UInt16] = []
    codeUnits.reserveCapacity(characters.count + suffix.utf16.count)
    for index in characters.indices {
        codeUnits.append(characters[index])
    }
    codeUnits.append(contentsOf: suffix.utf16)
    return WTF.String(codeUnits.span)
}

private func scriptDirectoryPath(_ directory: borrowing WTF.String) -> WTF.String {
    directory.isEmpty() ? WTF.String("") : appendPathComponent(directory, "Scripts")
}

private func scriptVersionDirectoryPath(_ directory: borrowing WTF.String) -> WTF.String {
    let scriptDirectory = scriptDirectoryPath(directory)
    return scriptDirectory.isEmpty() ? WTF.String("") : appendPathComponent(scriptDirectory, scriptVersionComponent)
}

private func makeURL(_ string: WTF.String) -> WTF.URL {
    WTF.URL.fromAbsoluteString(string)
}

internal func makeURL(base: WTF.URL, relative: WTF.String) -> WTF.URL {
    WebCore.SWRegistrationDatabase.resolveURL(base, relative)
}

private func parseDatabaseOrigin(_ string: WTF.String) -> WebCore.SecurityOriginData? {
    // Safety: string stays alive for the synchronous StringView parse.
    Optional(fromCxx: unsafe WebCore.SecurityOriginData.fromDatabaseIdentifier(WTF.StringView(string)))
}

private func addOrigin(_ origin: WebCore.ClientOrigin, to origins: inout WebCore.ClientOriginSet) {
    WebCore.SWServer.addClientOriginToSet(&origins, origin)
}

private func writeBufferToFile(_ handle: inout WTF.FileSystemImpl.FileHandle, _ buffer: WebCore.FragmentedSharedBuffer) {
    let bytes = buffer.copyData()
    // Safety: bytes stays alive for the duration of the synchronous write call.
    _ = unsafe handle.write(bytes.span())
}

private func convertUpdateViaCacheToString(_ update: WebCore.ServiceWorkerUpdateViaCache) -> WTF.String {
    switch update {
    case .Imports: return WTF.String("Imports")
    case .All: return WTF.String("All")
    case .None: return WTF.String("None")
    @unknown default: WTFCrash()
    }
}

private func convertStringToUpdateViaCache(_ update: WTF.String) -> WebCore.ServiceWorkerUpdateViaCache? {
    switch sqliteSwiftString(update) {
    case "Imports": return .Imports
    case "All": return .All
    case "None": return .None
    default: return nil
    }
}

private func convertWorkerTypeToString(_ workerType: WebCore.WorkerType) -> WTF.String {
    switch workerType {
    case .Classic: return WTF.String("Classic")
    case .Module: return WTF.String("Module")
    @unknown default: WTFCrash()
    }
}

private func convertStringToWorkerType(_ workerType: WTF.String) -> WebCore.WorkerType? {
    switch sqliteSwiftString(workerType) {
    case "Classic": return .Classic
    case "Module": return .Module
    default: return nil
    }
}

// MARK: - Persistence Encoding and Decoding

private func encodeUInt64(_ value: UInt64, to encoder: inout WTF.Persistence.Encoder) {
    WebCore.BackgroundFetchEngine.encodeUInt64(&encoder, value)
}

private func decodeUInt64(from decoder: inout WTF.Persistence.Decoder) -> UInt64? {
    Optional(fromCxx: WebCore.BackgroundFetchEngine.decodeUInt64(&decoder))
}

private struct EncodedRecordBlobs {
    var contentSecurityPolicy: [UInt8]
    var crossOriginEmbedderPolicy: [UInt8]
    var scriptResourceMap: [UInt8]
    var certificateInfo: [UInt8]
    var navigationPreloadState: [UInt8]
    var routes: [UInt8]

    private static func copySpan(_ span: Span<UInt8>) -> [UInt8] {
        var bytes: [UInt8] = []
        bytes.reserveCapacity(span.count)
        for index in span.indices {
            bytes.append(span[index])
        }
        return bytes
    }

    static func encode(_ data: borrowing WebCore.ServiceWorkerContextData) -> EncodedRecordBlobs {
        var cspEncoder = WTF.Persistence.Encoder()
        WebCore.BackgroundFetchEngine.CSPResponseHeadersCoder.encodeForPersistence(&cspEncoder, data.contentSecurityPolicy)

        var coepEncoder = WTF.Persistence.Encoder()
        SWDB.COEPCoder.encodeForPersistence(&coepEncoder, data.crossOriginEmbedderPolicy)

        // We don't encode the script sources to the database; they are stored separately in script storage.
        var scriptResourceMapEncoder = WTF.Persistence.Encoder()
        let scriptEntries = SWDB.scriptResourceEntries(data)
        encodeUInt64(UInt64(scriptEntries.size()), to: &scriptResourceMapEncoder)
        for index in 0..<scriptEntries.size() {
            WebCore.BackgroundFetchEngine.URLCoder.encodeForPersistence(&scriptResourceMapEncoder, scriptEntries[index].url)
            let attrs = WebCore.ImportedScriptAttributes(
                responseURL: scriptEntries[index].script.responseURL,
                mimeType: scriptEntries[index].script.mimeType
            )
            SWDB.ImportedScriptAttributesCoder.encodeForPersistence(&scriptResourceMapEncoder, attrs)
        }

        var certificateInfoEncoder = WTF.Persistence.Encoder()
        SWDB.CertificateInfoCoder.encodeForPersistence(&certificateInfoEncoder, data.certificateInfo)

        var navigationPreloadStateEncoder = WTF.Persistence.Encoder()
        SWDB.NavigationPreloadStateCoder.encodeForPersistence(&navigationPreloadStateEncoder, data.navigationPreloadState)

        var routesEncoder = WTF.Persistence.Encoder()
        encodeUInt64(UInt64(data.routes.size()), to: &routesEncoder)
        for index in 0..<data.routes.size() {
            SWDB.ServiceWorkerRouteCoder.encodeForPersistence(&routesEncoder, data.routes[index])
        }

        return EncodedRecordBlobs(
            contentSecurityPolicy: copySpan(cspEncoder.span()),
            crossOriginEmbedderPolicy: copySpan(coepEncoder.span()),
            scriptResourceMap: copySpan(scriptResourceMapEncoder.span()),
            certificateInfo: copySpan(certificateInfoEncoder.span()),
            navigationPreloadState: copySpan(navigationPreloadStateEncoder.span()),
            routes: copySpan(routesEncoder.span())
        )
    }
}

private func decodeRecord(
    keyColumn: WTF.String,
    originColumn: WTF.String,
    scopePathColumn: WTF.String,
    topOriginColumn: WTF.String,
    lastUpdateCheckTimeColumn: Double,
    updateViaCacheColumn: WTF.String,
    scriptURLColumn: WTF.String,
    workerTypeColumn: WTF.String,
    contentSecurityPolicyDataSpan: Span<UInt8>,
    coepDataSpan: Span<UInt8>,
    referrerPolicy: WTF.String,
    scriptResourceMapDataSpan: Span<UInt8>,
    certificateInfoDataSpan: Span<UInt8>,
    navigationPreloadStateDataSpan: Span<UInt8>,
    routesDataSpan: Span<UInt8>
) -> WebCore.ServiceWorkerContextData? {
    guard let key = Optional(fromCxx: WebCore.ServiceWorkerRegistrationKey.fromDatabaseKey(keyColumn)) else {
        SWRegistrationLog.serviceWorker.error(
            "SWRegistrationDatabase::importRegistrations failed to decode service worker registration key"
        )
        return nil
    }

    let originURL = makeURL(originColumn)
    let scopeURL = makeURL(base: originURL, relative: scopePathColumn)
    let topOrigin = parseDatabaseOrigin(topOriginColumn)
    let lastUpdateCheckTime = WTF.WallTime.fromSecondsSinceEpoch(WTF.Seconds(lastUpdateCheckTimeColumn))
    let updateViaCache = convertStringToUpdateViaCache(updateViaCacheColumn)
    let scriptURL = makeURL(scriptURLColumn)
    let workerType = convertStringToWorkerType(workerTypeColumn)

    var contentSecurityPolicy: WebCore.ContentSecurityPolicyResponseHeaders?
    if !contentSecurityPolicyDataSpan.isEmpty {
        var cspDecoder = WTF.Persistence.Decoder.fromSpan(contentSecurityPolicyDataSpan)
        contentSecurityPolicy = Optional(fromCxx: WebCore.BackgroundFetchEngine.CSPResponseHeadersCoder.decodeForPersistence(&cspDecoder))
        if contentSecurityPolicy == nil {
            SWRegistrationLog.serviceWorker.error("SWRegistrationDatabase::importRegistrations failed to decode contentSecurityPolicy")
            return nil
        }
    }

    var coep: WebCore.CrossOriginEmbedderPolicy?
    if !coepDataSpan.isEmpty {
        var coepDecoder = WTF.Persistence.Decoder.fromSpan(coepDataSpan)
        coep = Optional(fromCxx: SWDB.COEPCoder.decodeForPersistence(&coepDecoder))
        if coep == nil {
            SWRegistrationLog.serviceWorker.error("SWRegistrationDatabase::importRegistrations failed to decode crossOriginEmbedderPolicy")
            return nil
        }
    }

    var decodedScriptEntries: [(WTF.URL, WebCore.ImportedScriptAttributes)] = []
    if !scriptResourceMapDataSpan.isEmpty {
        var decoder = WTF.Persistence.Decoder.fromSpan(scriptResourceMapDataSpan)
        guard let count = decodeUInt64(from: &decoder) else {
            SWRegistrationLog.serviceWorker.error(
                "SWRegistrationDatabase::importRegistrations failed to decode scriptResourceMapWithoutScripts"
            )
            return nil
        }
        var seenURLs: Set<Swift.String> = []
        for _ in 0..<count {
            guard
                let url = Optional(fromCxx: WebCore.BackgroundFetchEngine.URLCoder.decodeForPersistence(&decoder)),
                let attrs = Optional(fromCxx: SWDB.ImportedScriptAttributesCoder.decodeForPersistence(&decoder)),
                seenURLs.insert(sqliteSwiftString(url.stringCopy())).inserted
            else {
                SWRegistrationLog.serviceWorker.error(
                    "SWRegistrationDatabase::importRegistrations failed to decode scriptResourceMapWithoutScripts"
                )
                return nil
            }
            decodedScriptEntries.append((url, attrs))
        }
    }

    var certDecoder = WTF.Persistence.Decoder.fromSpan(certificateInfoDataSpan)
    guard let certificateInfo = Optional(fromCxx: SWDB.CertificateInfoCoder.decodeForPersistence(&certDecoder)) else {
        SWRegistrationLog.serviceWorker.error("SWRegistrationDatabase::importRegistrations failed to decode certificateInfo")
        return nil
    }

    var preloadDecoder = WTF.Persistence.Decoder.fromSpan(navigationPreloadStateDataSpan)
    guard let navigationPreloadState = Optional(fromCxx: SWDB.NavigationPreloadStateCoder.decodeForPersistence(&preloadDecoder)) else {
        SWRegistrationLog.serviceWorker.error("SWRegistrationDatabase::importRegistrations failed to decode navigationPreloadState")
        return nil
    }

    var routes = SWDB.RouteVector()
    if !routesDataSpan.isEmpty {
        var routesDecoder = WTF.Persistence.Decoder.fromSpan(routesDataSpan)
        guard let count = decodeUInt64(from: &routesDecoder) else {
            SWRegistrationLog.serviceWorker.error("SWRegistrationDatabase::importRegistrations failed to decode routes")
            return nil
        }
        for _ in 0..<count {
            guard SWDB.decodeRoute(&routesDecoder, &routes) else {
                SWRegistrationLog.serviceWorker.error("SWRegistrationDatabase::importRegistrations failed to decode routes")
                return nil
            }
        }
    }

    // Validate the input for this registration.
    // If any part of this input is invalid, let's skip this registration.
    // FIXME: Should we return an error skipping *all* registrations?
    guard
        originURL.isValid(), let topOrigin, let updateViaCache, scriptURL.isValid(),
        let workerType, scopeURL.isValid(), let contentSecurityPolicy, let coep
    else {
        SWRegistrationLog.serviceWorker.error("SWRegistrationDatabase::importRegistrations failed to decode part of the registration")
        return nil
    }

    let keyTopOrigin = key.topOriginCopy()
    if sqliteSwiftString(keyTopOrigin[.Protocol]) != sqliteSwiftString(topOrigin[.Protocol])
        || sqliteSwiftString(keyTopOrigin[.Host]) != sqliteSwiftString(topOrigin[.Host])
        || keyTopOrigin.port().value != topOrigin.port().value
    {
        SWRegistrationLog.serviceWorker.error("SWRegistrationDatabase::importRegistrations found inconsistent registration")
        return nil
    }

    let workerIdentifier = WebCore.ServiceWorkerIdentifier.generate()
    let registrationIdentifier = WebCore.ServiceWorkerRegistrationIdentifier.generate()
    let serviceWorkerData = WebCore.ServiceWorkerData(
        identifier: workerIdentifier,
        registrationIdentifier: registrationIdentifier,
        scriptURL: scriptURL,
        state: .Activated,
        type: workerType
    )
    let registration = WebCore.ServiceWorkerRegistrationData(
        key: key,
        identifier: registrationIdentifier,
        scopeURL: scopeURL,
        updateViaCache: updateViaCache,
        lastUpdateTime: lastUpdateCheckTime,
        installingWorker: .init(),
        waitingWorker: .init(),
        activeWorker: .init(serviceWorkerData)
    )
    var contextData = WebCore.ServiceWorkerContextData(
        jobDataIdentifier: .init(),
        registration: registration,
        serviceWorkerIdentifier: workerIdentifier,
        script: WebCore.ScriptBuffer(),
        certificateInfo: certificateInfo,
        contentSecurityPolicy: contentSecurityPolicy,
        crossOriginEmbedderPolicy: coep,
        referrerPolicy: referrerPolicy,
        scriptURL: scriptURL,
        workerType: workerType,
        loadedFromDisk: true,
        lastNavigationWasAppInitiated: .init(.Yes),
        scriptResourceMap: .init(),
        serviceWorkerPageIdentifier: .init(),
        navigationPreloadState: navigationPreloadState,
        routes: routes,
        globalPrivacyControlEnabled: .init()
    )
    for (url, attrs) in decodedScriptEntries {
        SWDB.addImportedScript(&contextData, url, attrs.responseURL, attrs.mimeType)
    }
    return contextData
}

// MARK: - Script Storage

private struct SWScriptStorage {
    private let directory: WTF.String
    private let saltBytes: [UInt8]

    private static func shouldUseFileMapping(_ fileSize: UInt64) -> Bool {
        fileSize >= UInt64(WTF.pageSize())
    }

    init(directory: WTF.String) {
        assert(!WTF.isMainThread())
        self.directory = directory

        let saltPath = appendPathComponent(directory, "salt")
        let salt = Optional(fromCxx: WTF.FileSystemImpl.readOrMakeSalt(saltPath)) ?? WTF.FileSystemImpl.Salt()
        var bytes: [UInt8] = []
        bytes.reserveCapacity(8)
        for index in 0..<8 {
            bytes.append(salt[index])
        }
        self.saltBytes = bytes
    }

    private func sha2Hash(_ input: WTF.String) -> WTF.String {
        #if canImport(CryptoKit)
        var hasher = SHA256()
        hasher.update(data: saltBytes)
        hasher.update(data: Array(sqliteSwiftString(input).utf8))
        let digest = Array(hasher.finalize())
        let encoded = Data(digest)
            .base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        return WTF.String(encoded)
        #else
        return input
        #endif
    }

    private func registrationDirectory(_ registrationKey: borrowing WebCore.ServiceWorkerRegistrationKey) -> WTF.String {
        let originDir = appendPathComponent(directory, sqliteSwiftString(sha2Hash(registrationKey.topOriginCopy().toString())))
        return appendPathComponent(originDir, sqliteSwiftString(sha2Hash(WebCore.PCM.urlString(registrationKey.scopeCopy()))))
    }

    private func scriptPath(_ registrationKey: borrowing WebCore.ServiceWorkerRegistrationKey, scriptURL: borrowing WTF.URL) -> WTF.String {
        appendPathComponent(registrationDirectory(registrationKey), sqliteSwiftString(sha2Hash(WebCore.PCM.urlString(scriptURL))))
    }

    func store(
        _ registrationKey: borrowing WebCore.ServiceWorkerRegistrationKey,
        scriptURL: borrowing WTF.URL,
        script: borrowing WebCore.ScriptBuffer
    ) -> WebCore.ScriptBuffer {
        let path = scriptPath(registrationKey, scriptURL: scriptURL)
        _ = WTF.FileSystemImpl.makeAllDirectories(WTF.FileSystemImpl.parentPath(path))

        let size = script.size()

        // Make sure we delete the file before writing as there may be code using a mmap'd version of this file.
        _ = WTF.FileSystemImpl.deleteFile(path)

        var handle = WTF.FileSystemImpl.openFile(path, .Truncate, .All, .init(), false)
        guard handle.isValid() else {
            SWRegistrationLog.serviceWorker.error(
                "SWScriptStorage::store: Failure to store ",
                path: sqliteSwiftString(path),
                ", FileSystem::openFile() failed"
            )
            return WebCore.ScriptBuffer()
        }

        if size > 0, let buffer = script.bufferForSerialization().get() {
            writeBufferToFile(&handle, buffer)
        }

        guard Self.shouldUseFileMapping(UInt64(size)) else {
            return script.isolatedCopy()
        }

        _ = consume handle

        let mapped = WebCore.SharedBuffer.createWithContentsOfFile(path, .Private, .Yes)
        guard let mappedBuffer = mapped.get() else {
            SWRegistrationLog.serviceWorker.error(
                "SWScriptStorage::store: Failure to store ",
                path: sqliteSwiftString(path),
                ", FileSystem::mapToFile() failed"
            )
            return WebCore.ScriptBuffer()
        }

        var result = WebCore.ScriptBuffer()
        result.append(mappedBuffer)
        return result
    }

    func retrieve(topOriginString: Swift.String, scopeString: Swift.String, scriptURLString: Swift.String) -> WebCore.ScriptBuffer {
        let originDir = appendPathComponent(directory, sqliteSwiftString(sha2Hash(WTF.String(topOriginString))))
        let regDir = appendPathComponent(originDir, sqliteSwiftString(sha2Hash(WTF.String(scopeString))))
        let path = appendPathComponent(regDir, sqliteSwiftString(sha2Hash(WTF.String(scriptURLString))))
        guard let fileSize = Optional(fromCxx: WTF.FileSystemImpl.fileSize(path)) else {
            SWRegistrationLog.serviceWorker.error(
                "SWScriptStorage::retrieve: Failure to retrieve ",
                path: sqliteSwiftString(path),
                ", FileSystem::fileSize() failed"
            )
            return WebCore.ScriptBuffer()
        }

        // FIXME: Do we need to disable file mapping in more cases to avoid having too many file descriptors open?
        let ref = WebCore.SharedBuffer.createWithContentsOfFile(path, .Private, Self.shouldUseFileMapping(fileSize) ? .Yes : .No)
        guard let buffer = ref.get() else {
            return WebCore.ScriptBuffer()
        }

        var result = WebCore.ScriptBuffer()
        result.append(buffer)
        return result
    }

    func clear(_ registrationKey: borrowing WebCore.ServiceWorkerRegistrationKey) {
        let path = registrationDirectory(registrationKey)
        if !WTF.FileSystemImpl.deleteNonEmptyDirectory(path) {
            SWRegistrationLog.serviceWorker.error(
                "SWScriptStorage::clear: Failure to clear scripts for registration ",
                path: sqliteSwiftString(registrationKey.toDatabaseKey())
            )
        }
    }
}

// MARK: - Database State

private struct SWRegistrationDatabaseState {
    let directory: WTF.String
    var database: SQLiteDatabase?
    var scriptStorage: SWScriptStorage?

    init(directory: WTF.String) {
        self.directory = directory
    }

    mutating func close() {
        database = nil
        scriptStorage = nil
    }

    mutating func ensureScriptStorage() -> SWScriptStorage {
        if let scriptStorage {
            return scriptStorage
        }
        let created = SWScriptStorage(directory: scriptVersionDirectoryPath(directory))
        scriptStorage = created
        return created
    }

    private func prepareConnection(_ database: SQLiteDatabase, path: WTF.String, databaseExists: Bool) -> PrepareResult {
        do {
            try database.open(path: sqliteSwiftString(path), mode: .readWriteCreate, options: .canSuspendWhileLocked)
        } catch {
            SWRegistrationLog.serviceWorker.error(
                "SWRegistrationDatabase::prepareDatabase failed to open database at '",
                path: sqliteSwiftString(directory),
                "'"
            )
            return .failed
        }

        let version = database.userVersion
        if version < 0 || version > currentSWRegistrationVersion {
            SWRegistrationLog.serviceWorker.error(
                "Found unexpected SWRegistrationDatabase version: \(version) (expected: \(currentSWRegistrationVersion)) at path: ",
                path: sqliteSwiftString(path)
            )
            return .failed
        }

        if version < currentSWRegistrationVersion {
            let handle = database.beginKeptTransaction(.immediate)
            if databaseExists {
                do {
                    try migrateToVersion2(database)
                } catch {
                    SWRegistrationLog.serviceWorker.error(
                        "Error executing SWRegistrationDatabase statement update: \(database.lastErrorCode)"
                    )
                    database.rollbackKeptTransaction(handle)
                    return .failedKeepingConnection
                }
            }

            do {
                try database.setUserVersion(currentSWRegistrationVersion)
            } catch {
                SWRegistrationLog.serviceWorker.error("Error setting SWRegistrationDatabase user version: \(database.lastErrorCode)")
            }
            _ = try? database.commitKeptTransaction(handle)
        }

        return ensureValidRecordsTable(database) ? .ready : .failed
    }

    mutating func prepareDatabase(shouldCreateIfNotExists: Bool) -> Bool {
        if let database, database.isOpen {
            return true
        }
        if directory.isEmpty() {
            return false
        }

        let databasePath = SWDB.databaseFilePath(directory)
        let databaseExists = WTF.FileSystemImpl.fileExists(databasePath)
        if !shouldCreateIfNotExists && !databaseExists {
            return true
        }

        let newDatabase = SQLiteDatabase()
        database = newDatabase
        _ = WTF.FileSystemImpl.makeAllDirectories(directory)

        let result = prepareConnection(newDatabase, path: databasePath, databaseExists: databaseExists)
        if result == .failed {
            database = nil
        }
        return result == .ready
    }

    func recordsCount() -> Int32? {
        guard let database else {
            return nil
        }
        guard var statement = try? database.statement(SWRegistrationStatement.countAllRecords) else {
            SWRegistrationLog.serviceWorker.error("SWRegistrationDatabase::recordsCount failed on creating statement", database)
            return nil
        }
        guard let count = try? statement.firstRow({ $0.int32(0) }) else {
            SWRegistrationLog.serviceWorker.error("SWRegistrationDatabase::recordsCount failed to count records", database)
            return nil
        }
        return count
    }

    mutating func deleteAllFiles() {
        close()
        _ = WebCore.SQLiteFileSystem.deleteDatabaseFile(SWDB.databaseFilePath(directory))
        _ = WTF.FileSystemImpl.deleteNonEmptyDirectory(scriptDirectoryPath(directory))
        _ = WTF.FileSystemImpl.deleteEmptyDirectory(directory)
    }

    mutating func importRegistrations(topOriginIdentifier: WTF.String) -> SWDB.OptionalRegistrations {
        let isAllOrigins = topOriginIdentifier.isNull()
        var isEmpty = false
        let result = importRegistrationsImpl(topOriginIdentifier: topOriginIdentifier, isAllOrigins: isAllOrigins, isEmpty: &isEmpty)

        if isEmpty, database != nil {
            if isAllOrigins {
                deleteAllFiles()
            } else if let count = recordsCount(), count == 0 {
                // No registrations for this origin; clean up the database file if it has no records for any origin.
                deleteAllFiles()
            }
        }

        return result
    }

    private mutating func importRegistrationsImpl(
        topOriginIdentifier: WTF.String,
        isAllOrigins: Bool,
        isEmpty: inout Bool
    ) -> SWDB.OptionalRegistrations {
        guard prepareDatabase(shouldCreateIfNotExists: false) else {
            return SWDB.OptionalRegistrations()
        }
        guard let database else {
            deleteAllFiles()
            isEmpty = true
            return SWDB.makeOptionalRegistrations(consuming: SWDB.RegistrationsVector())
        }

        if isAllOrigins {
            guard var statement = try? database.statement(SWRegistrationStatement.getAllRecords) else {
                SWRegistrationLog.serviceWorker.error("SWRegistrationDatabase::importRegistrations failed on creating statement", database)
                return SWDB.OptionalRegistrations()
            }
            let records = readRecords(from: &statement, in: database)
            isEmpty = records.isEmpty()
            return SWDB.makeOptionalRegistrations(consuming: records)
        }

        guard var statement = try? database.statement(SWRegistrationStatement.getRecordsByTopOrigin) else {
            SWRegistrationLog.serviceWorker.error(
                "SWRegistrationDatabase::importRegistrations(topOrigin) failed on creating statement",
                database
            )
            return SWDB.OptionalRegistrations()
        }
        do {
            try statement.bind(text: topOriginIdentifier, at: 1)
        } catch {
            SWRegistrationLog.serviceWorker.error("SWRegistrationDatabase::importRegistrations(topOrigin) failed to bind topOrigin")
            return SWDB.OptionalRegistrations()
        }
        let records = readRecords(from: &statement, in: database)
        isEmpty = records.isEmpty()
        return SWDB.makeOptionalRegistrations(consuming: records)
    }

    mutating func importOrigins() -> SWDB.OptionalOrigins {
        let result = importOriginsImpl()
        // Clean up the database file if it exists but contains no registrations.
        if let origins = Optional(fromCxx: result), origins.isEmpty(), database != nil {
            deleteAllFiles()
        }
        return result
    }

    private mutating func importOriginsImpl() -> SWDB.OptionalOrigins {
        guard prepareDatabase(shouldCreateIfNotExists: false) else {
            return SWDB.OptionalOrigins()
        }
        guard let database else {
            deleteAllFiles()
            return SWDB.OptionalOrigins(WebCore.ClientOriginSet())
        }
        guard var statement = try? database.statement(SWRegistrationStatement.getAllTopOrigins) else {
            SWRegistrationLog.serviceWorker.error("SWRegistrationDatabase::importOrigins failed on creating statement", database)
            return SWDB.OptionalOrigins()
        }

        var origins = WebCore.ClientOriginSet()
        do {
            try statement.forEachRow { row in
                let topOriginText = row.text(0)
                guard let topOrigin = parseDatabaseOrigin(topOriginText) else {
                    return
                }
                let clientOrigin = WebCore.SecurityOriginData.fromURL(makeURL(row.text(1)))
                addOrigin(WebCore.ClientOrigin(topOrigin: topOrigin, clientOrigin: clientOrigin), to: &origins)
            }
        } catch {
            SWRegistrationLog.storage.error("SWRegistrationDatabase::importOrigins failed on executing statement", database)
        }
        return SWDB.OptionalOrigins(origins)
    }

    private func deleteRecord(_ database: SQLiteDatabase, key: WTF.String) -> Bool {
        guard var statement = try? database.statement(SWRegistrationStatement.deleteRecord) else {
            SWRegistrationLog.storage.error("SWRegistrationDatabase::updateRegistrations failed to delete record", database)
            return false
        }
        do {
            try statement.bind(text: key, at: 1)
            try statement.execute()
        } catch {
            SWRegistrationLog.storage.error("SWRegistrationDatabase::updateRegistrations failed to delete record", database)
            return false
        }
        return true
    }

    private func insertRecord(_ database: SQLiteDatabase, data: borrowing WebCore.ServiceWorkerContextData) -> Bool {
        guard var statement = try? database.statement(SWRegistrationStatement.insertRecord) else {
            SWRegistrationLog.serviceWorker.error(
                "SWRegistrationDatabase::updateRegistrations failed to prepare statement for inserting record",
                database
            )
            return false
        }

        let blobs = EncodedRecordBlobs.encode(data)
        do {
            try statement.bind(text: data.registration.key.toDatabaseKey(), at: 1)
            try statement.bind(text: data.registration.scopeURL.protocolHostAndPort(), at: 2)
            try statement.bind(text: data.registration.scopeURL.path().toString(), at: 3)
            try statement.bind(text: data.registration.key.topOriginCopy().databaseIdentifier(), at: 4)
            try statement.bind(data.registration.lastUpdateTime.secondsSinceEpoch().value(), at: 5)
            try statement.bind(text: convertUpdateViaCacheToString(data.registration.updateViaCache), at: 6)
            try statement.bind(text: WebCore.PCM.urlString(data.scriptURL), at: 7)
            try statement.bind(text: convertWorkerTypeToString(data.workerType), at: 8)
            try statement.bind(blobs.contentSecurityPolicy.span, at: 9)
            try statement.bind(blobs.crossOriginEmbedderPolicy.span, at: 10)
            try statement.bind(text: data.referrerPolicy, at: 11)
            try statement.bind(blobs.scriptResourceMap.span, at: 12)
            try statement.bind(blobs.certificateInfo.span, at: 13)
            try statement.bind(blobs.navigationPreloadState.span, at: 14)
            try statement.bind(blobs.routes.span, at: 15)
            try statement.execute()
        } catch {
            SWRegistrationLog.serviceWorker.error("SWRegistrationDatabase::updateRegistrations failed to insert record", database)
            return false
        }
        return true
    }

    mutating func updateRegistrations(
        _ registrationsToUpdate: borrowing SWDB.RegistrationsVector,
        _ registrationsToDelete: borrowing SWDB.RegistrationKeysVector
    ) -> SWDB.OptionalScriptsList {
        let result = updateRegistrationsImpl(registrationsToUpdate, registrationsToDelete)
        if let count = recordsCount(), count == 0 {
            deleteAllFiles()
        }
        return result
    }

    private mutating func updateRegistrationsImpl(
        _ registrationsToUpdate: borrowing SWDB.RegistrationsVector,
        _ registrationsToDelete: borrowing SWDB.RegistrationKeysVector
    ) -> SWDB.OptionalScriptsList {
        guard prepareDatabase(shouldCreateIfNotExists: true), let database else {
            return SWDB.OptionalScriptsList()
        }

        let handle = database.beginKeptTransaction(.immediate)
        var committed = false
        defer {
            if !committed {
                database.rollbackKeptTransaction(handle)
            }
        }

        for index in 0..<registrationsToDelete.size() {
            let registration = registrationsToDelete[index]
            guard deleteRecord(database, key: registration.toDatabaseKey()) else {
                return SWDB.OptionalScriptsList()
            }
            ensureScriptStorage().clear(registration)
        }

        for index in 0..<registrationsToUpdate.size() {
            assert(
                Optional(fromCxx: registrationsToUpdate[index].serviceWorkerPageIdentifier) == nil,
                "We should not be saving extensions service workers to disk"
            )
            guard insertRecord(database, data: registrationsToUpdate[index]) else {
                return SWDB.OptionalScriptsList()
            }
        }

        committed = true
        do {
            try database.commitKeptTransaction(handle)
        } catch {
            database.rollbackKeptTransaction(handle)
        }

        SWRegistrationLog.serviceWorker.log(
            "SWRegistrationDatabase::updateRegistrations added/updated \(registrationsToUpdate.size()) registrations and removed \(registrationsToDelete.size()) registrations"
        )

        let storage = ensureScriptStorage()
        for index in 0..<registrationsToDelete.size() {
            storage.clear(registrationsToDelete[index])
        }

        var scriptsList = SWDB.ScriptsVector()
        for index in 0..<registrationsToUpdate.size() {
            let mainScript = storage.store(
                registrationsToUpdate[index].registration.key,
                scriptURL: registrationsToUpdate[index].scriptURL,
                script: registrationsToUpdate[index].script
            )
            if mainScript.bufferForSerialization().get() == nil {
                continue
            }

            var workerScripts = WebCore.ServiceWorkerScripts(
                identifier: registrationsToUpdate[index].serviceWorkerIdentifier,
                mainScript: mainScript,
                importedScripts: .init()
            )
            let entries = SWDB.scriptResourceEntries(registrationsToUpdate[index])
            for entryIndex in 0..<entries.size() {
                let importedScript = storage.store(
                    registrationsToUpdate[index].registration.key,
                    scriptURL: entries[entryIndex].url,
                    script: entries[entryIndex].script.script
                )
                if importedScript.bufferForSerialization().get() != nil {
                    SWDB.addWorkerScript(&workerScripts, entries[entryIndex].url, importedScript)
                }
            }
            scriptsList.append(consuming: workerScripts)
        }

        return SWDB.makeOptionalScriptsList(consuming: scriptsList)
    }

    mutating func retrieveWorkerScripts(
        rawIdentifier: UInt64,
        topOriginString: Swift.String,
        scopeString: Swift.String,
        mainScriptURLString: Swift.String,
        importedScriptURLStrings: [Swift.String]
    ) -> SWDB.OptionalScripts {
        let storage = ensureScriptStorage()
        let mainScript = storage.retrieve(topOriginString: topOriginString, scopeString: scopeString, scriptURLString: mainScriptURLString)
        if mainScript.bufferForSerialization().get() == nil {
            SWRegistrationLog.serviceWorker.error(
                "SWRegistrationDatabase::retrieveWorkerScripts failed to retrieve main script from disk for service worker \(rawIdentifier)"
            )
            return SWDB.OptionalScripts()
        }

        var workerScripts = WebCore.ServiceWorkerScripts(
            identifier: WebCore.ServiceWorkerIdentifier(rawIdentifier),
            mainScript: mainScript,
            importedScripts: .init()
        )
        for scriptURLString in importedScriptURLStrings {
            let script = storage.retrieve(topOriginString: topOriginString, scopeString: scopeString, scriptURLString: scriptURLString)
            if script.bufferForSerialization().get() == nil {
                SWRegistrationLog.serviceWorker.error(
                    "SWRegistrationDatabase::retrieveWorkerScripts failed to retrieve imported script from disk for service worker \(rawIdentifier)"
                )
                return SWDB.OptionalScripts()
            }
            SWDB.addWorkerScript(&workerScripts, makeURL(WTF.String(scriptURLString)), script)
        }

        return SWDB.makeOptionalScripts(consuming: workerScripts)
    }
}

private struct SWDBStateTable: ~Copyable, Sendable {
    private let states = Mutex<[UInt64: SWRegistrationDatabaseState]>([:])

    func insert(for key: UInt64, _ makeState: () -> sending SWRegistrationDatabaseState) {
        states.withLock { $0[key] = makeState() }
    }

    func remove(for key: UInt64) {
        states.withLock { _ = $0.removeValue(forKey: key) }
    }

    func withState<Result: ~Copyable>(
        for key: UInt64,
        _ body: (inout sending SWRegistrationDatabaseState) -> sending Result
    ) -> sending Result {
        states.withLock { states in
            // swift-format-ignore: NeverForceUnwrap
            body(&states[key]!)
        }
    }
}

private let nextSWRegistrationDatabaseKey = Atomic<UInt64>(1)
private let swRegistrationDatabaseStates = SWDBStateTable()

// MARK: - C++ Entry Points

extension WebCore.SWRegistrationDatabase {
    /// Implements `databaseFilePath(_:)`.
    @cxx
    @implementation
    public static func databaseFilePath(_ directory: WTF.String) -> WTF.String {
        directory.isEmpty()
            ? WTF.String("") : appendPathComponent(directory, "ServiceWorkerRegistrations-\(currentSWRegistrationSchemaVersion).sqlite3")
    }

    /// Implements `createState(_:)`.
    @cxx
    @implementation
    public static func createState(_ path: WTF.String) -> UInt64 {
        assert(!WTF.isMainRunLoop())
        assert(!path.isEmpty())
        let directoryPath = sqliteSwiftString(path)
        let key = nextSWRegistrationDatabaseKey.wrappingAdd(1, ordering: .relaxed).oldValue
        swRegistrationDatabaseStates.insert(for: key) { SWRegistrationDatabaseState(directory: WTF.String(directoryPath)) }
        return key
    }

    /// Implements `destroyState(_:)`.
    @cxx
    @implementation
    public static func destroyState(_ key: UInt64) {
        swRegistrationDatabaseStates.remove(for: key)
    }

    /// Implements `importRegistrations(_:_:)`.
    @cxx
    @implementation
    public static func importRegistrations(
        _ key: UInt64,
        _ topOriginIdentifier: WTF.String
    ) -> WebCore.SWRegistrationDatabase.OptionalRegistrations {
        let isNull = topOriginIdentifier.isNull()
        let topOriginString = isNull ? "" : sqliteSwiftString(topOriginIdentifier)
        return swRegistrationDatabaseStates.withState(for: key) {
            $0.importRegistrations(topOriginIdentifier: isNull ? WTF.String() : WTF.String(topOriginString))
        }
    }

    /// Implements `importOrigins(_:)`.
    @cxx
    @implementation
    public static func importOrigins(_ key: UInt64) -> WebCore.SWRegistrationDatabase.OptionalOrigins {
        swRegistrationDatabaseStates.withState(for: key) { $0.importOrigins() }
    }

    /// Implements `updateRegistrations(_:_:_:)`.
    @cxx
    @implementation
    public static func updateRegistrations(
        _ key: UInt64,
        _ registrationsToUpdate: WebCore.SWRegistrationDatabase.RegistrationsVectorArgument,
        _ registrationsToDelete: WebCore.SWRegistrationDatabase.RegistrationKeysVector
    ) -> WebCore.SWRegistrationDatabase.OptionalScriptsList {
        let toUpdate = registrationsToUpdate.take()
        return swRegistrationDatabaseStates.withState(for: key) { $0.updateRegistrations(toUpdate, registrationsToDelete) }
    }

    /// Implements `retrieveWorkerScripts(_:_:_:_:_:)`.
    @cxx
    @implementation
    public static func retrieveWorkerScripts(
        _ key: UInt64,
        _ identifier: WebCore.ServiceWorkerIdentifier,
        _ registrationKey: WebCore.ServiceWorkerRegistrationKey,
        _ mainScriptURL: WTF.URL,
        _ importedScriptURLs: WebCore.URLVector
    ) -> WebCore.SWRegistrationDatabase.OptionalScripts {
        let rawIdentifier = identifier.toUInt64()
        let topOriginString = sqliteSwiftString(registrationKey.topOriginCopy().toString())
        let scopeString = sqliteSwiftString(WebCore.PCM.urlString(registrationKey.scopeCopy()))
        let mainScriptURLString = sqliteSwiftString(WebCore.PCM.urlString(mainScriptURL))
        var importedScriptURLStrings: [Swift.String] = []
        importedScriptURLStrings.reserveCapacity(importedScriptURLs.size())
        for index in 0..<importedScriptURLs.size() {
            importedScriptURLStrings.append(sqliteSwiftString(WebCore.PCM.urlString(importedScriptURLs[index])))
        }
        return swRegistrationDatabaseStates.withState(for: key) {
            $0.retrieveWorkerScripts(
                rawIdentifier: rawIdentifier,
                topOriginString: topOriginString,
                scopeString: scopeString,
                mainScriptURLString: mainScriptURLString,
                importedScriptURLStrings: importedScriptURLStrings
            )
        }
    }

    /// Implements `deleteAllFiles(_:)`.
    @cxx
    @implementation
    public static func deleteAllFiles(_ key: UInt64) {
        swRegistrationDatabaseStates.withState(for: key) { $0.deleteAllFiles() }
    }
}
