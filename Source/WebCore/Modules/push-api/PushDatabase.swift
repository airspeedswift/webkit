// Copyright (C) 2022-2025 Apple Inc. All rights reserved.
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

private import Dispatch
private import Foundation
private import Synchronization
internal import WebCore_Private.Core.EpochTimeStamp
internal import WebCore_Private.Core.PushDatabase
internal import WebCore_Private.Core.PushSubscriptionIdentifier
internal import WebCore_Private.Core.SQLiteConnection
internal import WebCore_Private.Core.SQLiteFileSystem
internal import wtf
internal import wtf.Core.FileSystem
internal import wtf.Core.RunLoop
internal import wtf.Core.cocoa.MainThreadBlocks

#if canImport(os)
private import os
#endif

// In the database, the state column in the SubscriptionSets table uses 0 for enabled and 1 for ignored.
private enum SubscriptionSetsStateColumn: Int32, Sendable {
    case enabled = 0
    case ignored = 1
}

private let pushDatabaseSchemaStatements: [[SQLText]] = [
    [
        "PRAGMA auto_vacuum=INCREMENTAL"
    ],
    [
        """
        CREATE TABLE SubscriptionSets(\
          rowID INTEGER PRIMARY KEY AUTOINCREMENT,\
          creationTime INT NOT NULL,\
          bundleID TEXT NOT NULL,\
          securityOrigin TEXT NOT NULL,\
          silentPushCount INT NOT NULL,\
          UNIQUE(bundleID, securityOrigin))
        """,
        """
        CREATE TABLE Subscriptions(\
          rowID INTEGER PRIMARY KEY AUTOINCREMENT,\
          creationTime INT NOT NULL,\
          subscriptionSetID INT NOT NULL,\
          scope TEXT NOT NULL,\
          endpoint TEXT NOT NULL,\
          topic TEXT NOT NULL UNIQUE,\
          serverVAPIDPublicKey BLOB NOT NULL,\
          clientPublicKey BLOB NOT NULL,\
          clientPrivateKey BLOB NOT NULL,\
          sharedAuthSecret BLOB NOT NULL,\
          expirationTime INT,\
          UNIQUE(scope, subscriptionSetID))
        """,
        "CREATE INDEX Subscriptions_SubscriptionSetID_Index ON Subscriptions(subscriptionSetID)",
    ],
    [
        "CREATE TABLE Metadata(key TEXT, value, UNIQUE(key))"
    ],
    [
        "ALTER TABLE SubscriptionSets ADD COLUMN state INT NOT NULL DEFAULT 0"
    ],
    [
        "ALTER TABLE SubscriptionSets RENAME TO SubscriptionSetsOld",
        """
        CREATE TABLE SubscriptionSets(\
          rowID INTEGER PRIMARY KEY AUTOINCREMENT,\
          creationTime INT NOT NULL,\
          bundleID TEXT NOT NULL,\
          pushPartition TEXT NOT NULL,\
          dataStoreUUID BLOB NOT NULL,\
          securityOrigin TEXT NOT NULL,\
          silentPushCount INT NOT NULL,\
          state INT NOT NULL DEFAULT 0,\
          UNIQUE(bundleID, pushPartition, dataStoreUUID, securityOrigin))
        """,
        "INSERT INTO SubscriptionSets SELECT rowID, creationTime, bundleID, '', X'', securityOrigin, silentPushCount, state FROM SubscriptionSetsOld",
        "DROP TABLE SubscriptionSetsOld",
    ],
]

private let currentPushDatabaseVersion: Int32 = Int32(pushDatabaseSchemaStatements.count)
private let publicTokenKey = "publicToken"
private let inMemoryPath = ":memory:"
private let nonNullEmptyBlobBacking: [UInt8] = [0]

private let pushRecordColumns: SQLText =
    " sub.rowID, ss.bundleID, ss.pushPartition, ss.dataStoreUUID, ss.securityOrigin, sub.scope, sub.endpoint, sub.topic, sub.serverVAPIDPublicKey, sub.clientPublicKey, sub.clientPrivateKey, sub.sharedAuthSecret, sub.expirationTime "

private enum PushDatabaseStatement: UInt32, SQLiteStatementKey {
    case selectMetadata
    case replaceMetadata
    case deleteAllSubscriptionSets
    case deleteAllSubscriptions
    case selectSubscriptionSetID
    case insertSubscriptionSet
    case insertSubscription
    case selectSubscriptionSetIDByRowID
    case deleteSubscriptionByRowID
    case selectSubscriptionBySetID
    case deleteSubscriptionSetByRowID
    case selectRecordByTopic
    case selectRecordBySubscriptionSetAndScope
    case selectAllIdentifiers
    case selectTopics
    case selectSubscriptionSetRecords
    case selectAllOrigins
    case incrementSilentPushCount
    case selectSilentPushCount
    case selectRemovedBySubscriptionSet
    case deleteSubscriptionsBySubscriptionSet
    case deleteSubscriptionSetsBySubscriptionSet
    case selectRemovedBySubscriptionSetAndOrigin
    case deleteSubscriptionsBySetID
    case selectRemovedByBundleAndDataStore
    case deleteSubscriptionsByBundleAndDataStore
    case deleteSubscriptionSetsByBundleAndDataStore
    case selectStatesBySubscriptionSet
    case updateSubscriptionSetState
    case selectStateBySubscriptionSetAndOrigin

    var sql: SQLText {
        switch self {
        case .selectMetadata:
            "SELECT value FROM Metadata WHERE key = ?"
        case .replaceMetadata:
            "REPLACE INTO Metadata(key, value) VALUES(?, ?)"
        case .deleteAllSubscriptionSets:
            "DELETE FROM SubscriptionSets"
        case .deleteAllSubscriptions:
            "DELETE FROM Subscriptions"
        case .selectSubscriptionSetID:
            "SELECT rowID FROM SubscriptionSets WHERE bundleID = ? AND pushPartition = ? AND dataStoreUUID = ? AND securityOrigin = ?"
        case .insertSubscriptionSet:
            "INSERT INTO SubscriptionSets VALUES(NULL, ?, ?, ?, ?, ?, 0, 0)"
        case .insertSubscription:
            "INSERT INTO Subscriptions VALUES(NULL, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)"
        case .selectSubscriptionSetIDByRowID:
            "SELECT subscriptionSetID FROM Subscriptions WHERE rowid = ?"
        case .deleteSubscriptionByRowID:
            "DELETE FROM Subscriptions WHERE rowid = ?"
        case .selectSubscriptionBySetID:
            "SELECT rowid FROM Subscriptions WHERE subscriptionSetID = ?"
        case .deleteSubscriptionSetByRowID:
            "DELETE FROM SubscriptionSets WHERE rowid = ?"
        case .selectRecordByTopic:
            "SELECT \(pushRecordColumns)FROM Subscriptions sub CROSS JOIN SubscriptionSets ss ON sub.subscriptionSetID = ss.rowid WHERE sub.topic = ?"
        case .selectRecordBySubscriptionSetAndScope:
            "SELECT \(pushRecordColumns)FROM Subscriptions sub CROSS JOIN SubscriptionSets ss ON sub.subscriptionSetID = ss.rowid WHERE sub.scope = ? AND ss.bundleID = ? AND ss.pushPartition = ? AND ss.dataStoreUUID = ?"
        case .selectAllIdentifiers:
            "SELECT rowid FROM Subscriptions"
        case .selectTopics:
            "SELECT sub.topic, ss.state FROM Subscriptions sub JOIN SubscriptionSets ss ON sub.subscriptionSetID = ss.rowid"
        case .selectSubscriptionSetRecords:
            "SELECT bundleID, pushPartition, dataStoreUUID, securityOrigin, state FROM SubscriptionSets"
        case .selectAllOrigins:
            "SELECT DISTINCT securityOrigin FROM SubscriptionSets WHERE state = 0"
        case .incrementSilentPushCount:
            "UPDATE SubscriptionSets SET silentPushCount = silentPushCount + 1 WHERE bundleID = ? AND pushPartition = ? AND dataStoreUUID = ? AND securityOrigin = ?"
        case .selectSilentPushCount:
            "SELECT silentPushCount FROM SubscriptionSets WHERE bundleID = ? AND pushPartition = ? AND dataStoreUUID = ? AND securityOrigin = ?"
        case .selectRemovedBySubscriptionSet:
            "SELECT sub.subscriptionSetID, sub.rowid, sub.topic, sub.serverVAPIDPublicKey FROM SubscriptionSets ss JOIN Subscriptions sub ON ss.rowid = sub.subscriptionSetID WHERE ss.bundleID = ? AND ss.pushPartition = ? AND ss.dataStoreUUID = ?"
        case .deleteSubscriptionsBySubscriptionSet:
            "DELETE FROM Subscriptions WHERE subscriptionSetID IN (SELECT rowid FROM SubscriptionSets WHERE bundleID = ? AND pushPartition = ? AND dataStoreUUID = ?)"
        case .deleteSubscriptionSetsBySubscriptionSet:
            "DELETE FROM SubscriptionSets WHERE bundleID = ? AND pushPartition = ? AND dataStoreUUID = ?"
        case .selectRemovedBySubscriptionSetAndOrigin:
            "SELECT sub.subscriptionSetID, sub.rowid, sub.topic, sub.serverVAPIDPublicKey FROM SubscriptionSets ss JOIN Subscriptions sub ON ss.rowid = sub.subscriptionSetID WHERE ss.bundleID = ? AND ss.pushPartition = ? AND ss.dataStoreUUID = ? AND ss.securityOrigin = ?"
        case .deleteSubscriptionsBySetID:
            "DELETE FROM Subscriptions WHERE subscriptionSetID = ?"
        case .selectRemovedByBundleAndDataStore:
            "SELECT sub.subscriptionSetID, sub.rowid, sub.topic, sub.serverVAPIDPublicKey FROM SubscriptionSets ss JOIN Subscriptions sub ON ss.rowid = sub.subscriptionSetID WHERE ss.bundleID = ? AND ss.dataStoreUUID = ?"
        case .deleteSubscriptionsByBundleAndDataStore:
            "DELETE FROM Subscriptions WHERE subscriptionSetID IN (SELECT rowid FROM SubscriptionSets WHERE bundleID = ? AND dataStoreUUID = ?)"
        case .deleteSubscriptionSetsByBundleAndDataStore:
            "DELETE FROM SubscriptionSets WHERE bundleID = ? AND dataStoreUUID = ?"
        case .selectStatesBySubscriptionSet:
            "SELECT rowid, state FROM SubscriptionSets WHERE bundleID = ? AND pushPartition = ? AND dataStoreUUID = ?"
        case .updateSubscriptionSetState:
            "UPDATE SubscriptionSets SET state = ? WHERE rowid = ?"
        case .selectStateBySubscriptionSetAndOrigin:
            "SELECT rowid, state FROM SubscriptionSets WHERE bundleID = ? AND pushPartition = ? AND dataStoreUUID = ? AND securityOrigin = ?"
        }
    }
}

// MARK: - Logging

private enum PushDatabaseLog {
    #if canImport(os)
    private static let logger = os.Logger(subsystem: "com.apple.WebKit", category: "Push")
    #endif

    static func error(_ message: Swift.String) {
        #if canImport(os)
        logger.error("\(message, privacy: .public)")
        #endif
    }
}

// MARK: - Sendable transfer types

private struct PushUUIDHalves: Sendable {
    let high: UInt64
    let low: UInt64

    init(_ uuid: WTF.UUID) {
        high = uuid.high()
        low = uuid.low()
    }

    init?(bytes: [UInt8]) {
        guard bytes.count == 16 else {
            return nil
        }
        var lowValue: UInt64 = 0
        var highValue: UInt64 = 0
        for index in 0..<8 {
            lowValue |= UInt64(bytes[index]) << (index * 8)
            highValue |= UInt64(bytes[index + 8]) << (index * 8)
        }
        guard highValue != 0 || (lowValue != 0 && lowValue != 1) else {
            return nil
        }
        high = highValue
        low = lowValue
    }

    var inlineBlobBytes: InlineArray<16, UInt8> {
        var bytes = InlineArray<16, UInt8>(repeating: 0)
        for index in 0..<8 {
            bytes[index] = UInt8(truncatingIfNeeded: low >> (index &* 8))
            bytes[index &+ 8] = UInt8(truncatingIfNeeded: high >> (index &* 8))
        }
        return bytes
    }

    var cxxUUID: WTF.UUID? {
        WTF.UUID.tryCreate(high, low).value
    }
}

private enum PushSendableString: Sendable {
    case empty
    case latin1([UInt8])
    case utf16([UInt16])

    @inline(__always)
    init(_ string: borrowing WTF.String) {
        if string.is8Bit() {
            let characters: Span<WTF.Latin1Character> = string.span8()
            let bytes: Span<UInt8> = WTF.bytesOfLatin1Characters(characters)
            if bytes.isEmpty {
                self = .empty
                return
            }
            var copy: [UInt8] = []
            copy.reserveCapacity(bytes.count)
            for index in bytes.indices {
                copy.append(bytes[index])
            }
            self = .latin1(copy)
            return
        }
        let units: Span<UInt16> = string.checkedSpan16()
        if units.isEmpty {
            self = .empty
            return
        }
        var copy: [UInt16] = []
        copy.reserveCapacity(units.count)
        for index in units.indices {
            copy.append(units[index])
        }
        self = .utf16(copy)
    }

    @inline(__always)
    var nonNullWTFString: WTF.String {
        switch self {
        case .empty:
            WTF.makeStringFromLatin1Characters(emptyUTF8Bytes.span)
        case .latin1(let bytes):
            WTF.makeStringFromLatin1Characters(bytes.span)
        case .utf16(let units):
            WTF.String(units.span)
        }
    }
}

private struct PushSubscriptionSetValues: Sendable {
    let bundleIdentifier: PushSendableString
    let pushPartition: PushSendableString
    let dataStoreIdentifier: PushUUIDHalves?

    init(_ identifier: borrowing WebCore.PushSubscriptionSetIdentifier) {
        bundleIdentifier = PushSendableString(identifier.bundleIdentifier)
        pushPartition = PushSendableString(identifier.pushPartition)
        dataStoreIdentifier = identifier.optionalDataStoreIdentifier().value.map(PushUUIDHalves.init)
    }

    init(bundleIdentifier: PushSendableString, pushPartition: PushSendableString, dataStoreIdentifier: PushUUIDHalves?) {
        self.bundleIdentifier = bundleIdentifier
        self.pushPartition = pushPartition
        self.dataStoreIdentifier = dataStoreIdentifier
    }

    var cxxValue: WebCore.PushSubscriptionSetIdentifier {
        let dataStore = dataStoreIdentifier?.cxxUUID
        return WebCore.PushSubscriptionSetIdentifier(
            bundleIdentifier: bundleIdentifier.nonNullWTFString,
            pushPartition: pushPartition.nonNullWTFString,
            dataStoreIdentifier: dataStore.map { .init($0) } ?? .init()
        )
    }
}

private final class PushRecordValues: Sendable {
    let identifier: UInt64?
    let subscriptionSetIdentifier: PushSubscriptionSetValues
    let securityOrigin: PushSendableString
    let scope: PushSendableString
    let endpoint: PushSendableString
    let topic: PushSendableString
    let serverVAPIDPublicKey: [UInt8]
    let clientPublicKey: [UInt8]
    let clientPrivateKey: [UInt8]
    let sharedAuthSecret: [UInt8]
    let expirationTime: UInt64?

    init(_ record: borrowing WebCore.PushRecord) {
        identifier = record.optionalIdentifier().value?.toUInt64()
        subscriptionSetIdentifier = PushSubscriptionSetValues(record.subscriptionSetIdentifier)
        securityOrigin = PushSendableString(record.securityOrigin)
        scope = PushSendableString(record.scope)
        endpoint = PushSendableString(record.endpoint)
        topic = PushSendableString(record.topic)
        serverVAPIDPublicKey = bytesFromVector(record.serverVAPIDPublicKey)
        clientPublicKey = bytesFromVector(record.clientPublicKey)
        clientPrivateKey = bytesFromVector(record.clientPrivateKey)
        sharedAuthSecret = bytesFromVector(record.sharedAuthSecret)
        expirationTime = record.expirationTime.value
    }

    init(
        identifier: UInt64?,
        subscriptionSetIdentifier: PushSubscriptionSetValues,
        securityOrigin: PushSendableString,
        scope: PushSendableString,
        endpoint: PushSendableString,
        topic: PushSendableString,
        serverVAPIDPublicKey: [UInt8],
        clientPublicKey: [UInt8],
        clientPrivateKey: [UInt8],
        sharedAuthSecret: [UInt8],
        expirationTime: UInt64?
    ) {
        self.identifier = identifier
        self.subscriptionSetIdentifier = subscriptionSetIdentifier
        self.securityOrigin = securityOrigin
        self.scope = scope
        self.endpoint = endpoint
        self.topic = topic
        self.serverVAPIDPublicKey = serverVAPIDPublicKey
        self.clientPublicKey = clientPublicKey
        self.clientPrivateKey = clientPrivateKey
        self.sharedAuthSecret = sharedAuthSecret
        self.expirationTime = expirationTime
    }

    var cxxValue: WebCore.PushRecord {
        WebCore.PushRecord(
            identifier: identifier.map { .init(WebCore.PushSubscriptionIdentifier($0)) } ?? .init(),
            subscriptionSetIdentifier: subscriptionSetIdentifier.cxxValue,
            securityOrigin: securityOrigin.nonNullWTFString,
            scope: scope.nonNullWTFString,
            endpoint: endpoint.nonNullWTFString,
            topic: topic.nonNullWTFString,
            serverVAPIDPublicKey: vectorFromBytes(serverVAPIDPublicKey),
            clientPublicKey: vectorFromBytes(clientPublicKey),
            clientPrivateKey: vectorFromBytes(clientPrivateKey),
            sharedAuthSecret: vectorFromBytes(sharedAuthSecret),
            expirationTime: expirationTime.map { .init($0) } ?? .init()
        )
    }
}

private struct RemovedPushRecordValues: Sendable {
    let identifier: UInt64
    let topic: Swift.String
    let serverVAPIDPublicKey: [UInt8]

    var cxxValue: WebCore.RemovedPushRecord {
        WebCore.RemovedPushRecord(
            identifier: WebCore.PushSubscriptionIdentifier(identifier),
            topic: nonNullWTFString(topic),
            serverVAPIDPublicKey: vectorFromBytes(serverVAPIDPublicKey)
        )
    }
}

private struct PushSubscriptionSetRecordValues: Sendable {
    let identifier: PushSubscriptionSetValues
    let securityOrigin: Swift.String
    let enabled: Bool

    var cxxValue: WebCore.PushSubscriptionSetRecord {
        WebCore.PushSubscriptionSetRecord(
            identifier: identifier.cxxValue,
            securityOrigin: nonNullWTFString(securityOrigin),
            enabled: enabled
        )
    }
}

private struct PushTopicsValues: Sendable {
    var enabledTopics: [Swift.String] = []
    var ignoredTopics: [Swift.String] = []

    var cxxValue: WebCore.PushTopics {
        WebCore.PushTopics(
            enabledTopics: stringVectorFromArray(enabledTopics),
            ignoredTopics: stringVectorFromArray(ignoredTopics)
        )
    }
}

// MARK: - C++ conversion helpers

private let emptyUTF8Bytes: [UInt8] = []

private func nonNullWTFString(_ string: Swift.String) -> WTF.String {
    string.isEmpty ? WTF.makeStringFromLatin1Characters(emptyUTF8Bytes.span) : sqliteWTFString(string)
}

private func bytesFromVector(_ vector: borrowing WebCore.ServiceWorkerByteVector) -> [UInt8] {
    let count = Int(vector.size())
    if count == 0 {
        return []
    }
    var bytes: [UInt8] = []
    bytes.reserveCapacity(count)
    for index in 0..<count {
        bytes.append(vector[index])
    }
    return bytes
}

private func vectorFromBytes(_ bytes: [UInt8]) -> WebCore.ServiceWorkerByteVector {
    var result = WebCore.ServiceWorkerByteVector()
    result.reserveInitialCapacity(bytes.count)
    for byte in bytes {
        result.append(consuming: byte)
    }
    return result
}

private func stringVectorFromArray(_ strings: [Swift.String]) -> WebCore.ServiceWorkerStringVector {
    var result = WebCore.ServiceWorkerStringVector()
    result.reserveInitialCapacity(strings.count)
    for string in strings {
        result.append(consuming: nonNullWTFString(string))
    }
    return result
}

private func isolatedCopyStringVector(_ source: WebCore.ServiceWorkerStringVector) -> WebCore.ServiceWorkerStringVector {
    let count = Int(source.size())
    var result = WebCore.ServiceWorkerStringVector()
    result.reserveInitialCapacity(count)
    for index in 0..<count {
        result.append(consuming: source[index].isolatedCopy())
    }
    return result
}

// MARK: - SQLite binding & row helpers

// Always bind the empty string rather than NULL for the subscription set identifier columns,
// because these columns are part of a unique index constraint and SQLite treats NULL values as distinct.
private func bindNonNullText(_ value: Swift.String, to statement: inout SQLiteStatement, at index: Int32) throws(SQLiteError) {
    try statement.bind(text: nonNullWTFString(value), at: index)
}

@inline(__always)
private func bindNonNullText(
    _ value: borrowing PushSendableString,
    to statement: inout SQLiteStatement,
    at index: Int32
) throws(SQLiteError) {
    try statement.bind(text: value.nonNullWTFString, at: index)
}

// Store a null UUID as a zero-length blob rather than a SQL NULL, because dataStoreUUID is part
// of a unique index constraint and calling sqlite3_bind_blob with a nullptr stores SQL NULL.
private func bindUUID(_ uuid: PushUUIDHalves?, to statement: inout SQLiteStatement, at index: Int32) throws(SQLiteError) {
    if let uuid {
        let bytes = uuid.inlineBlobBytes
        try statement.bind(bytes.span, at: index)
    } else {
        try statement.bind(nonNullEmptyBlobBacking.span.extracting(0..<0), at: index)
    }
}

private func bindBlob(_ bytes: [UInt8], to statement: inout SQLiteStatement, at index: Int32) throws(SQLiteError) {
    if bytes.isEmpty {
        try statement.bind(nonNullEmptyBlobBacking.span.extracting(0..<0), at: index)
    } else {
        try statement.bind(bytes.span, at: index)
    }
}

private func bindSubscriptionSet(
    _ set: PushSubscriptionSetValues,
    to statement: inout SQLiteStatement,
    startingAt index: Int32
) throws(SQLiteError) {
    try bindNonNullText(set.bundleIdentifier, to: &statement, at: index)
    try bindNonNullText(set.pushPartition, to: &statement, at: index + 1)
    try bindUUID(set.dataStoreIdentifier, to: &statement, at: index + 2)
}

private func makePushRecord(from row: borrowing SQLiteRow) -> PushRecordValues {
    let expirationTime: UInt64? =
        if row.isNull(12) {
            nil
        } else {
            WebCore.convertSecondsToEpochTimeStamp(row.double(12))
        }
    return PushRecordValues(
        identifier: UInt64(bitPattern: row.int64(0)),
        subscriptionSetIdentifier: PushSubscriptionSetValues(
            bundleIdentifier: PushSendableString(row.text(1)),
            pushPartition: PushSendableString(row.text(2)),
            dataStoreIdentifier: PushUUIDHalves(bytes: row.bytes(3))
        ),
        securityOrigin: PushSendableString(row.text(4)),
        scope: PushSendableString(row.text(5)),
        endpoint: PushSendableString(row.text(6)),
        topic: PushSendableString(row.text(7)),
        serverVAPIDPublicKey: row.bytes(8),
        clientPublicKey: row.bytes(9),
        clientPrivateKey: row.bytes(10),
        sharedAuthSecret: row.bytes(11),
        expirationTime: expirationTime
    )
}

// MARK: - Open & migrate

private enum ShouldDeleteAndRetry: Error {
    case no
    case yes
}

private func openAndMigrateDatabaseImpl(_ path: Swift.String) -> Result<SQLiteDatabase, ShouldDeleteAndRetry> {
    assert(!WTF.RunLoop.isMain())

    let wtfPath = nonNullWTFString(path)
    if path != inMemoryPath && !FileSystem.fileExists(wtfPath) && !FileSystem.makeAllDirectories(FileSystem.parentPath(wtfPath)) {
        PushDatabaseLog.error("Couldn't create PushDatabase parent directories")
        return .failure(.no)
    }

    let database = SQLiteDatabase()
    do {
        try database.open(path: path, mode: .readWriteCreate)
    } catch {
        PushDatabaseLog.error("Couldn't open PushDatabase")
        return .failure(.yes)
    }

    let version: Int32
    do {
        var statement = try database.prepare("PRAGMA user_version")
        guard let readVersion = try statement.firstRow({ $0.int32(0) }) else {
            PushDatabaseLog.error("Couldn't get PushDatabase version")
            return .failure(.yes)
        }
        version = readVersion
    } catch {
        PushDatabaseLog.error("Couldn't get PushDatabase version")
        return .failure(.yes)
    }

    if version < 0 || version > currentPushDatabaseVersion {
        PushDatabaseLog.error("Found unexpected PushDatabase version: \(version) (expected: \(currentPushDatabaseVersion))")
        return .failure(.yes)
    }

    if version < currentPushDatabaseVersion {
        _ = FileSystem.setExcludedFromBackup(FileSystem.parentPath(wtfPath), true)
        do {
            try database.transaction { () throws(SQLiteError) in
                for schemaIndex in Int(version)..<Int(currentPushDatabaseVersion) {
                    for statement in pushDatabaseSchemaStatements[schemaIndex] {
                        try database.execute(statement)
                    }
                }
                do {
                    try database.setUserVersion(currentPushDatabaseVersion)
                } catch {
                    PushDatabaseLog.error("Error setting user version for PushDatabase: \(database.lastErrorCode)")
                }
            }
        } catch {
            PushDatabaseLog.error("Error executing PushDatabase DDL statement: \(database.lastErrorCode)")
            return .failure(.yes)
        }
    }

    return .success(database)
}

private func openAndMigrateDatabase(_ path: Swift.String) -> SQLiteDatabase? {
    assert(!WTF.RunLoop.isMain())

    var result = openAndMigrateDatabaseImpl(path)
    if case .failure(.yes) = result {
        let wtfPath = nonNullWTFString(path)
        if path == inMemoryPath || !WebCore.SQLiteFileSystem.deleteDatabaseFile(wtfPath) {
            PushDatabaseLog.error("Failed to delete PushDatabase; bailing on recreating from scratch")
            return nil
        }

        PushDatabaseLog.error("Deleted PushDatabase and recreating from scratch")
        result = openAndMigrateDatabaseImpl(path)
    }

    switch result {
    case .success(let database):
        return database
    case .failure:
        return nil
    }
}

// MARK: - Work queue storage & typed channel

private enum PushDatabaseRequest: Sendable {
    case open(requestID: UInt64, path: Swift.String)
    case updatePublicToken(requestID: UInt64, token: [UInt8])
    case getPublicToken(requestID: UInt64)
    case insertRecord(requestID: UInt64, record: PushRecordValues)
    case removeRecordByIdentifier(requestID: UInt64, rowID: Int64)
    case getRecordByTopic(requestID: UInt64, topic: PushSendableString)
    case getRecordBySubscriptionSetAndScope(requestID: UInt64, set: PushSubscriptionSetValues, scope: PushSendableString)
    case getIdentifiers(requestID: UInt64)
    case getPushSubscriptionSetRecords(requestID: UInt64)
    case getAllPushSubscriptionOrigins(requestID: UInt64)
    case getTopics(requestID: UInt64)
    case incrementSilentPushCount(requestID: UInt64, set: PushSubscriptionSetValues, securityOrigin: Swift.String)
    case removeRecordsBySubscriptionSet(requestID: UInt64, set: PushSubscriptionSetValues)
    case removeRecordsBySubscriptionSetAndSecurityOrigin(requestID: UInt64, set: PushSubscriptionSetValues, securityOrigin: Swift.String)
    case removeRecordsByBundleIdentifierAndDataStore(
        requestID: UInt64,
        bundleIdentifier: Swift.String,
        dataStoreIdentifier: PushUUIDHalves?
    )
    case setPushesEnabled(requestID: UInt64, set: PushSubscriptionSetValues, enabled: Bool)
    case setPushesEnabledForOrigin(requestID: UInt64, set: PushSubscriptionSetValues, securityOrigin: Swift.String, enabled: Bool)
}

private enum PushDatabaseReply: Sendable {
    case opened(Bool)
    case publicTokenChanged(Bool)
    case publicToken([UInt8])
    case optionalRecord(PushRecordValues?)
    case insertedIdentifier(UInt64?)
    case bool(Bool)
    case identifiers([UInt64])
    case subscriptionSetRecords([PushSubscriptionSetRecordValues])
    case origins([Swift.String])
    case topics(PushTopicsValues)
    case silentPushCount(UInt32)
    case removedRecords([RemovedPushRecordValues])
}

@MainActor
private final class PushDatabaseCallbacks {
    static let shared = PushDatabaseCallbacks()

    private struct Storage {
        var nextID: UInt64 = 1
        var nextWorkerID: UInt64 = 1
        var pending = FlatUInt64Map<@MainActor (PushDatabaseReply) -> Void>()
    }

    private var storage = Storage()

    func mintWorkerKey() -> UInt64 {
        let key = storage.nextWorkerID
        storage.nextWorkerID &+= 1
        return key
    }

    func park(_ handler: @escaping @MainActor (PushDatabaseReply) -> Void) -> UInt64 {
        let id = storage.nextID
        storage.nextID &+= 1
        storage.pending[id] = handler
        return id
    }

    func complete(_ requestID: UInt64, with reply: PushDatabaseReply) {
        guard let handler = storage.pending.removeValue(forKey: requestID) else {
            return
        }
        handler(reply)
    }
}

private let pushDatabaseMainQueue = DispatchQueue.main
private let pushDatabaseIOQueue = DispatchQueue(label: "PushDatabase I/O Thread", qos: .default, autoreleaseFrequency: .workItem)
private let pushDatabaseRequestQueue = Mutex<[(PushDatabaseWorker, PushDatabaseRequest)]>([])
private let pushDatabaseReplyQueue = Mutex<[(UInt64, PushDatabaseReply)]>([])

private let pushDatabaseIOSource: any DispatchSourceUserDataAdd = {
    let source = DispatchSource.makeUserDataAddSource(queue: pushDatabaseIOQueue)
    source.setEventHandler {
        drainPushDatabaseRequests()
    }
    source.resume()
    return source
}()

private let pushDatabaseMainSource: any DispatchSourceUserDataAdd = {
    let source = DispatchSource.makeUserDataAddSource(queue: pushDatabaseMainQueue)
    source.setEventHandler {
        drainPushDatabaseReplies()
    }
    source.resume()
    return source
}()

private func drainPushDatabaseRequests() {
    var batch: [(PushDatabaseWorker, PushDatabaseRequest)] = []
    while true {
        pushDatabaseRequestQueue.withLock { queue in
            swap(&batch, &queue)
        }
        if batch.isEmpty {
            break
        }
        for (worker, request) in batch {
            worker.handle(request)
        }
        batch.removeAll(keepingCapacity: true)
    }
}

private func drainPushDatabaseReplies() {
    var batch: [(UInt64, PushDatabaseReply)] = []
    while true {
        pushDatabaseReplyQueue.withLock { queue in
            swap(&batch, &queue)
        }
        if batch.isEmpty {
            break
        }
        MainActor.assumeIsolated {
            for (requestID, reply) in batch {
                PushDatabaseCallbacks.shared.complete(requestID, with: reply)
            }
        }
        batch.removeAll(keepingCapacity: true)
    }
}

private func deliverReply(_ requestID: UInt64, _ reply: PushDatabaseReply) {
    assert(!WTF.RunLoop.isMain())
    pushDatabaseReplyQueue.withLock { queue in
        queue.append((requestID, reply))
    }
    pushDatabaseMainSource.add(data: 1)
}

// Owns its SQLite connection (touched only on `pushDatabaseIOQueue`). Kept alive by queued requests
// so ~PushDatabase can close the database file synchronously once the last client reference is gone.
private final class PushDatabaseWorker: Sendable {
    private let databaseSlot = Mutex<SQLiteDatabase?>(nil)

    init(workerKey: UInt64) {
        _ = workerKey
    }

    func send(_ request: PushDatabaseRequest) {
        pushDatabaseRequestQueue.withLock { queue in
            queue.append((self, request))
        }
        pushDatabaseIOSource.add(data: 1)
    }

    // Called synchronously from ~PushDatabase, so it is serialized against every outstanding request.
    func closeSync() {
        pushDatabaseIOQueue.sync { [self] in
            drainPushDatabaseRequests()
            let database = databaseSlot.withLock { slot -> SQLiteDatabase? in
                let existing = slot
                slot = nil
                return existing
            }
            if let database {
                try? database.close()
            }
        }
    }

    private func withDatabase<Result: Sendable>(_ body: @Sendable (SQLiteDatabase) -> Result) -> Result {
        databaseSlot.withLock { slot -> Result in
            // swift-format-ignore: NeverForceUnwrap
            body(slot!)
        }
    }

    fileprivate func handle(_ request: PushDatabaseRequest) {
        switch request {
        case .open(let requestID, let path):
            let opened = databaseSlot.withLock { slot -> Bool in
                guard let database = openAndMigrateDatabase(path) else {
                    return false
                }
                slot = database
                return true
            }
            deliverReply(requestID, .opened(opened))
        case .updatePublicToken(let requestID, let token):
            deliverReply(requestID, .publicTokenChanged(withDatabase { executeUpdatePublicToken($0, token) }))
        case .getPublicToken(let requestID):
            deliverReply(requestID, .publicToken(withDatabase { executeGetPublicToken($0) }))
        case .insertRecord(let requestID, let record):
            deliverReply(requestID, .insertedIdentifier(withDatabase { executeInsertRecord($0, record) }))
        case .removeRecordByIdentifier(let requestID, let rowID):
            deliverReply(requestID, .bool(withDatabase { executeRemoveRecordByIdentifier($0, rowID) }))
        case .getRecordByTopic(let requestID, let topic):
            deliverReply(requestID, .optionalRecord(withDatabase { executeGetRecordByTopic($0, topic) }))
        case .getRecordBySubscriptionSetAndScope(let requestID, let set, let scope):
            deliverReply(requestID, .optionalRecord(withDatabase { executeGetRecordBySubscriptionSetAndScope($0, set, scope: scope) }))
        case .getIdentifiers(let requestID):
            deliverReply(requestID, .identifiers(withDatabase { executeGetIdentifiers($0) }))
        case .getPushSubscriptionSetRecords(let requestID):
            deliverReply(requestID, .subscriptionSetRecords(withDatabase { executeGetPushSubscriptionSetRecords($0) }))
        case .getAllPushSubscriptionOrigins(let requestID):
            deliverReply(requestID, .origins(withDatabase { executeGetAllPushSubscriptionOrigins($0) }))
        case .getTopics(let requestID):
            deliverReply(requestID, .topics(withDatabase { executeGetTopics($0) }))
        case .incrementSilentPushCount(let requestID, let set, let securityOrigin):
            deliverReply(
                requestID,
                .silentPushCount(withDatabase { executeIncrementSilentPushCount($0, set, securityOrigin: securityOrigin) })
            )
        case .removeRecordsBySubscriptionSet(let requestID, let set):
            deliverReply(requestID, .removedRecords(withDatabase { executeRemoveRecordsBySubscriptionSet($0, set) }))
        case .removeRecordsBySubscriptionSetAndSecurityOrigin(let requestID, let set, let securityOrigin):
            deliverReply(
                requestID,
                .removedRecords(
                    withDatabase { executeRemoveRecordsBySubscriptionSetAndSecurityOrigin($0, set, securityOrigin: securityOrigin) }
                )
            )
        case .removeRecordsByBundleIdentifierAndDataStore(let requestID, let bundleIdentifier, let dataStoreIdentifier):
            deliverReply(
                requestID,
                .removedRecords(
                    withDatabase {
                        executeRemoveRecordsByBundleIdentifierAndDataStore($0, bundleIdentifier, dataStoreIdentifier: dataStoreIdentifier)
                    }
                )
            )
        case .setPushesEnabled(let requestID, let set, let enabled):
            deliverReply(requestID, .bool(withDatabase { executeSetPushesEnabled($0, set, enabled: enabled) }))
        case .setPushesEnabledForOrigin(let requestID, let set, let securityOrigin, let enabled):
            deliverReply(
                requestID,
                .bool(withDatabase { executeSetPushesEnabledForOrigin($0, set, securityOrigin: securityOrigin, enabled: enabled) })
            )
        }
    }

    private func executeUpdatePublicToken(_ database: SQLiteDatabase, _ newPublicToken: [UInt8]) -> Bool {
        do {
            return try database.transaction { () throws(SQLiteError) -> Bool in
                var currentPublicToken: [UInt8] = []
                do {
                    var statement = try database.statement(PushDatabaseStatement.selectMetadata)
                    try bindNonNullText(publicTokenKey, to: &statement, at: 1)
                    if let existing = try statement.firstRow({ $0.bytes(0) }) {
                        currentPublicToken = existing
                    }
                }

                if currentPublicToken == newPublicToken {
                    return false
                }

                do {
                    var statement = try database.statement(PushDatabaseStatement.replaceMetadata)
                    try bindNonNullText(publicTokenKey, to: &statement, at: 1)
                    try bindBlob(newPublicToken, to: &statement, at: 2)
                    try statement.execute()
                }

                // If we are updating an old version of the database where currentPublicToken doesn't exist, just
                // save the initial publicToken without deleting all subscriptions and notifying the caller that
                // the token changed.
                var changed = false
                if !currentPublicToken.isEmpty {
                    var deleteSets = try database.statement(PushDatabaseStatement.deleteAllSubscriptionSets)
                    try deleteSets.execute()
                    var deleteSubs = try database.statement(PushDatabaseStatement.deleteAllSubscriptions)
                    try deleteSubs.execute()
                    changed = true
                }

                return changed
            }
        } catch {
            return false
        }
    }

    private func executeGetPublicToken(_ database: SQLiteDatabase) -> [UInt8] {
        do {
            return try database.transaction { () throws(SQLiteError) -> [UInt8] in
                var statement = try database.statement(PushDatabaseStatement.selectMetadata)
                try bindNonNullText(publicTokenKey, to: &statement, at: 1)
                return try statement.firstRow { $0.bytes(0) } ?? []
            }
        } catch {
            return []
        }
    }

    private func executeInsertRecord(_ database: SQLiteDatabase, _ record: PushRecordValues) -> UInt64? {
        do {
            return try database.transaction { () throws(SQLiteError) -> UInt64? in
                var subscriptionSetID: Int64 = 0
                do {
                    var statement = try database.statement(PushDatabaseStatement.selectSubscriptionSetID)
                    try bindSubscriptionSet(record.subscriptionSetIdentifier, to: &statement, startingAt: 1)
                    try bindNonNullText(record.securityOrigin, to: &statement, at: 4)
                    if let rowID = try statement.firstRow({ $0.int64(0) }) {
                        subscriptionSetID = rowID
                    }
                }

                let now = Int64(Date().timeIntervalSince1970)
                if subscriptionSetID == 0 {
                    var statement = try database.statement(PushDatabaseStatement.insertSubscriptionSet)
                    try statement.bind(now, at: 1)
                    try bindSubscriptionSet(record.subscriptionSetIdentifier, to: &statement, startingAt: 2)
                    try bindNonNullText(record.securityOrigin, to: &statement, at: 5)
                    try statement.execute()
                    subscriptionSetID = database.lastInsertRowID
                }

                let insertedRowID: Int64
                do {
                    var statement = try database.statement(PushDatabaseStatement.insertSubscription)
                    try statement.bind(now, at: 1)
                    try statement.bind(subscriptionSetID, at: 2)
                    try bindNonNullText(record.scope, to: &statement, at: 3)
                    try bindNonNullText(record.endpoint, to: &statement, at: 4)
                    try bindNonNullText(record.topic, to: &statement, at: 5)
                    try bindBlob(record.serverVAPIDPublicKey, to: &statement, at: 6)
                    try bindBlob(record.clientPublicKey, to: &statement, at: 7)
                    try bindBlob(record.clientPrivateKey, to: &statement, at: 8)
                    try bindBlob(record.sharedAuthSecret, to: &statement, at: 9)
                    if let expirationTime = record.expirationTime {
                        try statement.bind(WebCore.convertEpochTimeStampToSeconds(expirationTime), at: 10)
                    } else {
                        try statement.bindNull(at: 10)
                    }
                    try statement.execute()
                    insertedRowID = database.lastInsertRowID
                }

                return UInt64(bitPattern: insertedRowID)
            }
        } catch {
            return nil
        }
    }

    private func executeRemoveRecordByIdentifier(_ database: SQLiteDatabase, _ rowID: Int64) -> Bool {
        do {
            return try database.transaction { () throws(SQLiteError) -> Bool in
                // FIXME: Remove this and use RETURNING instead once EWS moves to a macOS build that supports it (SQLite >3.35.0).
                let subscriptionSetID: Int64
                do {
                    var statement = try database.statement(PushDatabaseStatement.selectSubscriptionSetIDByRowID)
                    try statement.bind(rowID, at: 1)
                    guard let setID = try statement.firstRow({ Int64($0.int32(0)) }) else {
                        return false
                    }
                    subscriptionSetID = setID
                }

                do {
                    var statement = try database.statement(PushDatabaseStatement.deleteSubscriptionByRowID)
                    try statement.bind(rowID, at: 1)
                    try statement.execute()
                }

                // Check if this was the last subscription in the subscription set.
                let isLastSubscriptionInSet: Bool
                do {
                    var statement = try database.statement(PushDatabaseStatement.selectSubscriptionBySetID)
                    try statement.bind(subscriptionSetID, at: 1)
                    isLastSubscriptionInSet = !(try statement.step())
                }

                if isLastSubscriptionInSet {
                    // Delete the entire subscription set if it is no longer associated with any subscriptions.
                    var statement = try database.statement(PushDatabaseStatement.deleteSubscriptionSetByRowID)
                    try statement.bind(subscriptionSetID, at: 1)
                    try statement.execute()
                }

                return true
            }
        } catch {
            return false
        }
    }

    private func executeGetRecordByTopic(_ database: SQLiteDatabase, _ topic: PushSendableString) -> PushRecordValues? {
        do {
            // Force SQLite to consult the Subscriptions(scope) index first via CROSS JOIN.
            var statement = try database.statement(PushDatabaseStatement.selectRecordByTopic)
            try bindNonNullText(topic, to: &statement, at: 1)
            return try statement.firstRow { makePushRecord(from: $0) }
        } catch {
            return nil
        }
    }

    private func executeGetRecordBySubscriptionSetAndScope(
        _ database: SQLiteDatabase,
        _ set: PushSubscriptionSetValues,
        scope: PushSendableString
    ) -> PushRecordValues? {
        do {
            // Force SQLite to consult the Subscriptions(scope) index first via CROSS JOIN.
            var statement = try database.statement(PushDatabaseStatement.selectRecordBySubscriptionSetAndScope)
            try bindNonNullText(scope, to: &statement, at: 1)
            try bindSubscriptionSet(set, to: &statement, startingAt: 2)
            return try statement.firstRow { makePushRecord(from: $0) }
        } catch {
            return nil
        }
    }

    private func executeGetIdentifiers(_ database: SQLiteDatabase) -> [UInt64] {
        var identifiers: [UInt64] = []
        do {
            var statement = try database.statement(PushDatabaseStatement.selectAllIdentifiers)
            try statement.forEachRow { row in
                identifiers.append(UInt64(bitPattern: row.int64(0)))
            }
        } catch {}
        return identifiers
    }

    private func executeGetTopics(_ database: SQLiteDatabase) -> PushTopicsValues {
        var topics = PushTopicsValues()
        do {
            var statement = try database.statement(PushDatabaseStatement.selectTopics)
            try statement.forEachRow { row in
                switch SubscriptionSetsStateColumn(rawValue: row.int32(1)) {
                case .enabled:
                    topics.enabledTopics.append(sqliteSwiftString(row.text(0)))
                case .ignored:
                    topics.ignoredTopics.append(sqliteSwiftString(row.text(0)))
                case nil:
                    break
                }
            }
        } catch {}
        return topics
    }

    private func executeGetPushSubscriptionSetRecords(_ database: SQLiteDatabase) -> [PushSubscriptionSetRecordValues] {
        var records: [PushSubscriptionSetRecordValues] = []
        do {
            var statement = try database.statement(PushDatabaseStatement.selectSubscriptionSetRecords)
            try statement.forEachRow { row in
                let identifier = PushSubscriptionSetValues(
                    bundleIdentifier: PushSendableString(row.text(0)),
                    pushPartition: PushSendableString(row.text(1)),
                    dataStoreIdentifier: PushUUIDHalves(bytes: row.bytes(2))
                )
                let origin = sqliteSwiftString(row.text(3))
                let enabled = SubscriptionSetsStateColumn(rawValue: row.int32(4)) == .enabled
                records.append(PushSubscriptionSetRecordValues(identifier: identifier, securityOrigin: origin, enabled: enabled))
            }
        } catch {}
        return records
    }

    private func executeGetAllPushSubscriptionOrigins(_ database: SQLiteDatabase) -> [Swift.String] {
        var origins: [Swift.String] = []
        do {
            var statement = try database.statement(PushDatabaseStatement.selectAllOrigins)
            try statement.forEachRow { row in
                origins.append(sqliteSwiftString(row.text(0)))
            }
        } catch {}
        return origins
    }

    private func executeIncrementSilentPushCount(
        _ database: SQLiteDatabase,
        _ set: PushSubscriptionSetValues,
        securityOrigin: Swift.String
    ) -> UInt32 {
        do {
            return try database.transaction { () throws(SQLiteError) -> UInt32 in
                do {
                    var statement = try database.statement(PushDatabaseStatement.incrementSilentPushCount)
                    try bindSubscriptionSet(set, to: &statement, startingAt: 1)
                    try bindNonNullText(securityOrigin, to: &statement, at: 4)
                    try statement.execute()
                }

                // FIXME: Remove this and use RETURNING instead once EWS moves to a macOS build that supports it (SQLite >3.35.0).
                var statement = try database.statement(PushDatabaseStatement.selectSilentPushCount)
                try bindSubscriptionSet(set, to: &statement, startingAt: 1)
                try bindNonNullText(securityOrigin, to: &statement, at: 4)
                guard let count = try statement.firstRow({ $0.int32(0) }) else {
                    return 0
                }
                return UInt32(bitPattern: count)
            }
        } catch {
            return 0
        }
    }

    private func executeRemoveRecordsBySubscriptionSet(
        _ database: SQLiteDatabase,
        _ set: PushSubscriptionSetValues
    ) -> [RemovedPushRecordValues] {
        do {
            return try database.transaction { () throws(SQLiteError) -> [RemovedPushRecordValues] in
                var removed: [RemovedPushRecordValues] = []
                do {
                    var statement = try database.statement(PushDatabaseStatement.selectRemovedBySubscriptionSet)
                    try bindSubscriptionSet(set, to: &statement, startingAt: 1)
                    try statement.forEachRow { row in
                        removed.append(
                            RemovedPushRecordValues(
                                identifier: UInt64(bitPattern: Int64(row.int32(1))),
                                topic: sqliteSwiftString(row.text(2)),
                                serverVAPIDPublicKey: row.bytes(3)
                            )
                        )
                    }
                }

                do {
                    var statement = try database.statement(PushDatabaseStatement.deleteSubscriptionsBySubscriptionSet)
                    try bindSubscriptionSet(set, to: &statement, startingAt: 1)
                    try statement.execute()
                }

                do {
                    var statement = try database.statement(PushDatabaseStatement.deleteSubscriptionSetsBySubscriptionSet)
                    try bindSubscriptionSet(set, to: &statement, startingAt: 1)
                    try statement.execute()
                }

                return removed
            }
        } catch {
            return []
        }
    }

    private func executeRemoveRecordsBySubscriptionSetAndSecurityOrigin(
        _ database: SQLiteDatabase,
        _ set: PushSubscriptionSetValues,
        securityOrigin: Swift.String
    ) -> [RemovedPushRecordValues] {
        do {
            return try database.transaction { () throws(SQLiteError) -> [RemovedPushRecordValues] in
                var removed: [RemovedPushRecordValues] = []
                var subscriptionSetID: Int64 = 0
                do {
                    var statement = try database.statement(PushDatabaseStatement.selectRemovedBySubscriptionSetAndOrigin)
                    try bindSubscriptionSet(set, to: &statement, startingAt: 1)
                    try bindNonNullText(securityOrigin, to: &statement, at: 4)
                    try statement.forEachRow { row in
                        subscriptionSetID = Int64(row.int32(0))
                        removed.append(
                            RemovedPushRecordValues(
                                identifier: UInt64(bitPattern: Int64(row.int32(1))),
                                topic: sqliteSwiftString(row.text(2)),
                                serverVAPIDPublicKey: row.bytes(3)
                            )
                        )
                    }
                }

                do {
                    var statement = try database.statement(PushDatabaseStatement.deleteSubscriptionsBySetID)
                    try statement.bind(subscriptionSetID, at: 1)
                    try statement.execute()
                }

                do {
                    var statement = try database.statement(PushDatabaseStatement.deleteSubscriptionSetByRowID)
                    try statement.bind(subscriptionSetID, at: 1)
                    try statement.execute()
                }

                return removed
            }
        } catch {
            return []
        }
    }

    private func executeRemoveRecordsByBundleIdentifierAndDataStore(
        _ database: SQLiteDatabase,
        _ bundleIdentifier: Swift.String,
        dataStoreIdentifier: PushUUIDHalves?
    ) -> [RemovedPushRecordValues] {
        do {
            return try database.transaction { () throws(SQLiteError) -> [RemovedPushRecordValues] in
                var removed: [RemovedPushRecordValues] = []
                do {
                    var statement = try database.statement(PushDatabaseStatement.selectRemovedByBundleAndDataStore)
                    try bindNonNullText(bundleIdentifier, to: &statement, at: 1)
                    try bindUUID(dataStoreIdentifier, to: &statement, at: 2)
                    try statement.forEachRow { row in
                        removed.append(
                            RemovedPushRecordValues(
                                identifier: UInt64(bitPattern: Int64(row.int32(1))),
                                topic: sqliteSwiftString(row.text(2)),
                                serverVAPIDPublicKey: row.bytes(3)
                            )
                        )
                    }
                }

                do {
                    var statement = try database.statement(PushDatabaseStatement.deleteSubscriptionsByBundleAndDataStore)
                    try bindNonNullText(bundleIdentifier, to: &statement, at: 1)
                    try bindUUID(dataStoreIdentifier, to: &statement, at: 2)
                    try statement.execute()
                }

                do {
                    var statement = try database.statement(PushDatabaseStatement.deleteSubscriptionSetsByBundleAndDataStore)
                    try bindNonNullText(bundleIdentifier, to: &statement, at: 1)
                    try bindUUID(dataStoreIdentifier, to: &statement, at: 2)
                    try statement.execute()
                }

                return removed
            }
        } catch {
            return []
        }
    }

    private func executeSetPushesEnabled(_ database: SQLiteDatabase, _ set: PushSubscriptionSetValues, enabled: Bool) -> Bool {
        do {
            return try database.transaction { () throws(SQLiteError) -> Bool in
                var subscriptionSetIDs: [Int64] = []
                let newState: SubscriptionSetsStateColumn = enabled ? .enabled : .ignored
                do {
                    var statement = try database.statement(PushDatabaseStatement.selectStatesBySubscriptionSet)
                    try bindSubscriptionSet(set, to: &statement, startingAt: 1)
                    try statement.forEachRow { row in
                        let currentState = SubscriptionSetsStateColumn(rawValue: row.int32(1))
                        if currentState != newState {
                            subscriptionSetIDs.append(row.int64(0))
                        }
                    }
                }

                guard !subscriptionSetIDs.isEmpty else {
                    return false
                }

                for subscriptionSetID in subscriptionSetIDs {
                    var statement = try database.statement(PushDatabaseStatement.updateSubscriptionSetState)
                    try statement.bind(newState.rawValue, at: 1)
                    try statement.bind(subscriptionSetID, at: 2)
                    try statement.execute()
                }

                return true
            }
        } catch {
            return false
        }
    }

    private func executeSetPushesEnabledForOrigin(
        _ database: SQLiteDatabase,
        _ set: PushSubscriptionSetValues,
        securityOrigin: Swift.String,
        enabled: Bool
    ) -> Bool {
        do {
            return try database.transaction { () throws(SQLiteError) -> Bool in
                let newState: SubscriptionSetsStateColumn = enabled ? .enabled : .ignored
                let subscriptionSetID: Int64
                do {
                    var statement = try database.statement(PushDatabaseStatement.selectStateBySubscriptionSetAndOrigin)
                    try bindSubscriptionSet(set, to: &statement, startingAt: 1)
                    try bindNonNullText(securityOrigin, to: &statement, at: 4)
                    guard let row = try statement.firstRow({ (id: $0.int64(0), state: $0.int32(1)) }),
                        SubscriptionSetsStateColumn(rawValue: row.state) != newState
                    else {
                        return false
                    }
                    subscriptionSetID = row.id
                }

                var statement = try database.statement(PushDatabaseStatement.updateSubscriptionSetState)
                try statement.bind(newState.rawValue, at: 1)
                try statement.bind(subscriptionSetID, at: 2)
                try statement.execute()

                return true
            }
        } catch {
            return false
        }
    }
}

@MainActor
private let pushDatabaseStates = MainThreadStateTable<PushDatabaseWorker>()

// MARK: - C++ entry points

extension WebCore.PushRecord {
    /// Implements `isolatedCopyValue(_:)`.
    @cxx
    @implementation
    public static func isolatedCopyValue(_ record: WebCore.PushRecord) -> WebCore.PushRecord {
        WebCore.PushRecord(
            identifier: record.identifier,
            subscriptionSetIdentifier: record.subscriptionSetIdentifier.isolatedCopy(),
            securityOrigin: record.securityOrigin.isolatedCopy(),
            scope: record.scope.isolatedCopy(),
            endpoint: record.endpoint.isolatedCopy(),
            topic: record.topic.isolatedCopy(),
            serverVAPIDPublicKey: record.serverVAPIDPublicKey,
            clientPublicKey: record.clientPublicKey,
            clientPrivateKey: record.clientPrivateKey,
            sharedAuthSecret: record.sharedAuthSecret,
            expirationTime: record.expirationTime
        )
    }
}

extension WebCore.RemovedPushRecord {
    /// Implements `isolatedCopyValue(_:)`.
    @cxx
    @implementation
    public static func isolatedCopyValue(_ record: WebCore.RemovedPushRecord) -> WebCore.RemovedPushRecord {
        WebCore.RemovedPushRecord(
            identifier: record.identifier,
            topic: record.topic.isolatedCopy(),
            serverVAPIDPublicKey: record.serverVAPIDPublicKey
        )
    }
}

extension WebCore.PushSubscriptionSetRecord {
    /// Implements `isolatedCopyValue(_:)`.
    @cxx
    @implementation
    public static func isolatedCopyValue(_ record: WebCore.PushSubscriptionSetRecord) -> WebCore.PushSubscriptionSetRecord {
        WebCore.PushSubscriptionSetRecord(
            identifier: record.identifier.isolatedCopy(),
            securityOrigin: record.securityOrigin.isolatedCopy(),
            enabled: record.enabled
        )
    }
}

extension WebCore.PushTopics {
    /// Implements `isolatedCopyValue(_:)`.
    @cxx
    @implementation
    public static func isolatedCopyValue(_ topics: WebCore.PushTopics) -> WebCore.PushTopics {
        WebCore.PushTopics(
            enabledTopics: isolatedCopyStringVector(topics.enabledTopics),
            ignoredTopics: isolatedCopyStringVector(topics.ignoredTopics)
        )
    }
}

extension WebCore.PushDatabase {
    @MainActor
    private func worker() -> PushDatabaseWorker {
        precondition(WTF.RunLoop.isMain())
        guard let worker = pushDatabaseStates.state(for: m_swiftKey.toUInt64()) else {
            preconditionFailure("PushDatabase state missing for live PushDatabase")
        }
        return worker
    }

    /// Implements `create(_:_:)`.
    @cxx
    @implementation
    @MainActor
    public static func create(_ path: WTF.String, _ completionHandler: WebCore.PushDatabase.CreationHandler) {
        assert(WTF.RunLoop.isMain())
        let worker = PushDatabaseWorker(workerKey: PushDatabaseCallbacks.shared.mintWorkerKey())
        let requestID = PushDatabaseCallbacks.shared.park { reply in
            var handler = completionHandler.take()
            if case .opened(true) = reply {
                let shell = WebCore.PushDatabase.createShell()
                if let database = shell.get() {
                    pushDatabaseStates.insert(for: database.m_swiftKey.toUInt64()) { worker }
                }
                handler(consuming: shell)
            } else {
                handler(consuming: WebCore.PushDatabase.PushDatabaseRefPtr())
            }
        }
        worker.send(.open(requestID: requestID, path: sqliteSwiftString(path)))
    }

    /// Implements `destroyState()`.
    @cxx
    @implementation
    @MainActor
    public func destroyState() {
        assert(WTF.RunLoop.isMain())
        // The work queue is serial, so this runs after every outstanding request. Doing it
        // synchronously means the database file is closed by the time the last reference to this object
        // is released, which callers rely on before reopening the same path.
        if let worker = pushDatabaseStates.take(for: m_swiftKey.toUInt64()) {
            worker.closeSync()
        }
    }

    /// Implements `updatePublicTokenVector(_:_:)`.
    @cxx
    @implementation
    @MainActor
    public func updatePublicTokenVector(
        _ publicToken: WebCore.ServiceWorkerByteVector,
        _ completionHandler: WebCore.PushDatabase.PublicTokenChangedHandler
    ) {
        let requestID = PushDatabaseCallbacks.shared.park { reply in
            var handler = completionHandler.take()
            let changed: WebCore.PushDatabase.PublicTokenChanged =
                if case .publicTokenChanged(true) = reply { .Yes } else { .No }
            handler(changed)
        }
        worker().send(.updatePublicToken(requestID: requestID, token: bytesFromVector(publicToken)))
    }

    /// Implements `getPublicToken(_:)`.
    @cxx
    @implementation
    @MainActor
    public func getPublicToken(_ completionHandler: WebCore.PushDatabase.PublicTokenHandler) {
        let requestID = PushDatabaseCallbacks.shared.park { reply in
            var handler = completionHandler.take()
            let bytes = if case .publicToken(let value) = reply { value } else { [UInt8]() }
            handler(consuming: vectorFromBytes(bytes))
        }
        worker().send(.getPublicToken(requestID: requestID))
    }

    /// Implements `insertRecord(_:_:)`.
    @cxx
    @implementation
    @MainActor
    public func insertRecord(
        _ record: WebCore.PushRecord,
        _ completionHandler: WebCore.PushDatabase.OptionalPushRecordHandler
    ) {
        var originalRecord = record
        let requestID = PushDatabaseCallbacks.shared.park { reply in
            var handler = completionHandler.take()
            if case .insertedIdentifier(let rowID?) = reply {
                originalRecord.identifier = .init(WebCore.PushSubscriptionIdentifier(rowID))
                handler(consuming: WebCore.OptionalPushRecord(originalRecord))
            } else {
                handler(consuming: WebCore.OptionalPushRecord())
            }
        }
        worker().send(.insertRecord(requestID: requestID, record: PushRecordValues(record)))
    }

    /// Implements `removeRecordByIdentifier(_:_:)`.
    @cxx
    @implementation
    @MainActor
    public func removeRecordByIdentifier(
        _ identifier: WebCore.PushSubscriptionIdentifier,
        _ completionHandler: WebCore.BoolCompletionHandlerArgument
    ) {
        let requestID = PushDatabaseCallbacks.shared.park { reply in
            var handler = completionHandler.take()
            let removed = if case .bool(let value) = reply { value } else { false }
            handler(removed)
        }
        worker().send(.removeRecordByIdentifier(requestID: requestID, rowID: Int64(bitPattern: identifier.toUInt64())))
    }

    /// Implements `getRecordByTopic(_:_:)`.
    @cxx
    @implementation
    @MainActor
    public func getRecordByTopic(
        _ topic: WTF.String,
        _ completionHandler: WebCore.PushDatabase.OptionalPushRecordHandler
    ) {
        let requestID = PushDatabaseCallbacks.shared.park { reply in
            var handler = completionHandler.take()
            if case .optionalRecord(let record?) = reply {
                handler(consuming: WebCore.OptionalPushRecord(record.cxxValue))
            } else {
                handler(consuming: WebCore.OptionalPushRecord())
            }
        }
        worker().send(.getRecordByTopic(requestID: requestID, topic: PushSendableString(topic)))
    }

    /// Implements `getRecordBySubscriptionSetAndScope(_:_:_:)`.
    @cxx
    @implementation
    @MainActor
    public func getRecordBySubscriptionSetAndScope(
        _ subscriptionSetIdentifier: WebCore.PushSubscriptionSetIdentifier,
        _ scope: WTF.String,
        _ completionHandler: WebCore.PushDatabase.OptionalPushRecordHandler
    ) {
        let requestID = PushDatabaseCallbacks.shared.park { reply in
            var handler = completionHandler.take()
            if case .optionalRecord(let record?) = reply {
                handler(consuming: WebCore.OptionalPushRecord(record.cxxValue))
            } else {
                handler(consuming: WebCore.OptionalPushRecord())
            }
        }
        worker()
            .send(
                .getRecordBySubscriptionSetAndScope(
                    requestID: requestID,
                    set: PushSubscriptionSetValues(subscriptionSetIdentifier),
                    scope: PushSendableString(scope)
                )
            )
    }

    /// Implements `getIdentifiers(_:)`.
    @cxx
    @implementation
    @MainActor
    public func getIdentifiers(_ completionHandler: WebCore.PushDatabase.IdentifiersHandler) {
        let requestID = PushDatabaseCallbacks.shared.park { reply in
            var handler = completionHandler.take()
            var result = WebCore.PushSubscriptionIdentifierSet()
            if case .identifiers(let identifiers) = reply {
                for id in identifiers {
                    WebCore.PushDatabase.appendIdentifier(&result, WebCore.PushSubscriptionIdentifier(id))
                }
            }
            handler(consuming: result)
        }
        worker().send(.getIdentifiers(requestID: requestID))
    }

    /// Implements `getPushSubscriptionSetRecords(_:)`.
    @cxx
    @implementation
    @MainActor
    public func getPushSubscriptionSetRecords(_ completionHandler: WebCore.PushDatabase.SubscriptionSetRecordsHandler) {
        let requestID = PushDatabaseCallbacks.shared.park { reply in
            var handler = completionHandler.take()
            var result = WebCore.PushSubscriptionSetRecordVector()
            if case .subscriptionSetRecords(let records) = reply {
                result.reserveInitialCapacity(records.count)
                for record in records {
                    result.append(consuming: record.cxxValue)
                }
            }
            handler(consuming: result)
        }
        worker().send(.getPushSubscriptionSetRecords(requestID: requestID))
    }

    /// Implements `getAllPushSubscriptionOrigins(_:)`.
    @cxx
    @implementation
    @MainActor
    public func getAllPushSubscriptionOrigins(_ completionHandler: WebCore.StringVectorCompletionHandlerArgument) {
        let requestID = PushDatabaseCallbacks.shared.park { reply in
            var handler = completionHandler.take()
            let origins = if case .origins(let value) = reply { value } else { [Swift.String]() }
            handler(consuming: stringVectorFromArray(origins))
        }
        worker().send(.getAllPushSubscriptionOrigins(requestID: requestID))
    }

    /// Implements `getTopics(_:)`.
    @cxx
    @implementation
    @MainActor
    public func getTopics(_ completionHandler: WebCore.PushDatabase.TopicsHandler) {
        let requestID = PushDatabaseCallbacks.shared.park { reply in
            var handler = completionHandler.take()
            let topics = if case .topics(let value) = reply { value } else { PushTopicsValues() }
            handler(consuming: topics.cxxValue)
        }
        worker().send(.getTopics(requestID: requestID))
    }

    /// Implements `incrementSilentPushCount(_:_:_:)`.
    @cxx
    @implementation
    @MainActor
    public func incrementSilentPushCount(
        _ subscriptionSetIdentifier: WebCore.PushSubscriptionSetIdentifier,
        _ securityOrigin: WTF.String,
        _ completionHandler: WebCore.PushDatabase.SilentPushCountHandler
    ) {
        let requestID = PushDatabaseCallbacks.shared.park { reply in
            var handler = completionHandler.take()
            let count = if case .silentPushCount(let value) = reply { value } else { UInt32(0) }
            handler(count)
        }
        worker()
            .send(
                .incrementSilentPushCount(
                    requestID: requestID,
                    set: PushSubscriptionSetValues(subscriptionSetIdentifier),
                    securityOrigin: sqliteSwiftString(securityOrigin)
                )
            )
    }

    /// Implements `removeRecordsBySubscriptionSet(_:_:)`.
    @cxx
    @implementation
    @MainActor
    public func removeRecordsBySubscriptionSet(
        _ subscriptionSetIdentifier: WebCore.PushSubscriptionSetIdentifier,
        _ completionHandler: WebCore.PushDatabase.RemovedRecordsHandler
    ) {
        let requestID = PushDatabaseCallbacks.shared.park { reply in
            var handler = completionHandler.take()
            handler(consuming: makeRemovedRecordsVector(from: reply))
        }
        worker().send(.removeRecordsBySubscriptionSet(requestID: requestID, set: PushSubscriptionSetValues(subscriptionSetIdentifier)))
    }

    /// Implements `removeRecordsBySubscriptionSetAndSecurityOrigin(_:_:_:)`.
    @cxx
    @implementation
    @MainActor
    public func removeRecordsBySubscriptionSetAndSecurityOrigin(
        _ subscriptionSetIdentifier: WebCore.PushSubscriptionSetIdentifier,
        _ securityOrigin: WTF.String,
        _ completionHandler: WebCore.PushDatabase.RemovedRecordsHandler
    ) {
        let requestID = PushDatabaseCallbacks.shared.park { reply in
            var handler = completionHandler.take()
            handler(consuming: makeRemovedRecordsVector(from: reply))
        }
        worker()
            .send(
                .removeRecordsBySubscriptionSetAndSecurityOrigin(
                    requestID: requestID,
                    set: PushSubscriptionSetValues(subscriptionSetIdentifier),
                    securityOrigin: sqliteSwiftString(securityOrigin)
                )
            )
    }

    /// Implements `removeRecordsByBundleIdentifierAndDataStore(_:_:_:)`.
    @cxx
    @implementation
    @MainActor
    public func removeRecordsByBundleIdentifierAndDataStore(
        _ bundleIdentifier: WTF.String,
        _ dataStoreIdentifier: WebCore.OptionalPushDataStoreUUID,
        _ completionHandler: WebCore.PushDatabase.RemovedRecordsHandler
    ) {
        let requestID = PushDatabaseCallbacks.shared.park { reply in
            var handler = completionHandler.take()
            handler(consuming: makeRemovedRecordsVector(from: reply))
        }
        worker()
            .send(
                .removeRecordsByBundleIdentifierAndDataStore(
                    requestID: requestID,
                    bundleIdentifier: sqliteSwiftString(bundleIdentifier),
                    dataStoreIdentifier: dataStoreIdentifier.value.map(PushUUIDHalves.init)
                )
            )
    }

    /// Implements `setPushesEnabled(_:_:_:)`.
    @cxx
    @implementation
    @MainActor
    public func setPushesEnabled(
        _ subscriptionSetIdentifier: WebCore.PushSubscriptionSetIdentifier,
        _ enabled: Bool,
        _ completionHandler: WebCore.BoolCompletionHandlerArgument
    ) {
        let requestID = PushDatabaseCallbacks.shared.park { reply in
            var handler = completionHandler.take()
            let changed = if case .bool(let value) = reply { value } else { false }
            handler(changed)
        }
        worker()
            .send(
                .setPushesEnabled(
                    requestID: requestID,
                    set: PushSubscriptionSetValues(subscriptionSetIdentifier),
                    enabled: enabled
                )
            )
    }

    /// Implements `setPushesEnabledForOrigin(_:_:_:_:)`.
    @cxx
    @implementation
    @MainActor
    public func setPushesEnabledForOrigin(
        _ subscriptionSetIdentifier: WebCore.PushSubscriptionSetIdentifier,
        _ securityOrigin: WTF.String,
        _ enabled: Bool,
        _ completionHandler: WebCore.BoolCompletionHandlerArgument
    ) {
        let requestID = PushDatabaseCallbacks.shared.park { reply in
            var handler = completionHandler.take()
            let changed = if case .bool(let value) = reply { value } else { false }
            handler(changed)
        }
        worker()
            .send(
                .setPushesEnabledForOrigin(
                    requestID: requestID,
                    set: PushSubscriptionSetValues(subscriptionSetIdentifier),
                    securityOrigin: sqliteSwiftString(securityOrigin),
                    enabled: enabled
                )
            )
    }
}

private func makeRemovedRecordsVector(from reply: PushDatabaseReply) -> WebCore.RemovedPushRecordVector {
    var result = WebCore.RemovedPushRecordVector()
    if case .removedRecords(let records) = reply {
        result.reserveInitialCapacity(records.count)
        for record in records {
            result.append(consuming: record.cxxValue)
        }
    }
    return result
}
