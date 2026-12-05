//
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

// The Records table's SQL, which SWRegistrationDatabase.cpp calls through SWRegistrationDatabaseStatements on the
// connection it owns. The schema and its V2 migration are the on-disk format; do not change them.

internal import WebCore_Private.Core.SQLiteConnection
internal import WebCore_Private.Core.SWRegistrationDatabase
internal import WebCore_Private.Core.SWRegistrationDatabaseRecords
internal import wtf

#if canImport(os)
import os
#endif

private let currentSWRegistrationVersion: Int32 = 2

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

// FIXME: Make this private once a private type links under ThinLTO on Windows ("Invalid weak external").
enum SWRegistrationStatement: UInt32, SQLiteStatementKey {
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
) -> WebCore.SWRegistrationRecordSet {
    var records = WebCore.SWRegistrationRecordSet()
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
                let contentSecurityPolicy: Span<UInt8> = blobs.span(8)
                let crossOriginEmbedderPolicy: Span<UInt8> = blobs.span(9)
                let scriptResourceMap: Span<UInt8> = blobs.span(11)
                let certificateInfo: Span<UInt8> = blobs.span(12)
                let navigationPreloadState: Span<UInt8> = blobs.span(13)
                let routes: Span<UInt8> = blobs.span(14)
                records.append(
                    key,
                    origin,
                    scopePath,
                    topOrigin,
                    lastUpdateCheckTime,
                    updateViaCache,
                    scriptURL,
                    workerType,
                    contentSecurityPolicy,
                    crossOriginEmbedderPolicy,
                    referrerPolicy,
                    scriptResourceMap,
                    certificateInfo,
                    navigationPreloadState,
                    routes
                )
            }
        }
    } catch {
        SWRegistrationLog.storage.error("SWRegistrationDatabase::importRegistrations failed on executing statement", database)
    }
    return records
}

extension WebCore.SWRegistrationDatabaseStatements {
    @cxx
    @implementation
    static func prepareConnection(
        _ connection: WebCore.SQLiteConnection,
        _ directory: WTF.String,
        _ path: WTF.String,
        _ databaseExists: Bool
    ) -> WebCore.SWRegistrationPrepareResult {
        let database = SQLiteDatabase(connection)
        do {
            try database.open(path: sqliteSwiftString(path), mode: .readWriteCreate, options: .canSuspendWhileLocked)
        } catch {
            SWRegistrationLog.serviceWorker.error(
                "SWRegistrationDatabase::prepareDatabase failed to open database at '",
                path: sqliteSwiftString(directory),
                "'"
            )
            return .Failed
        }

        let version = database.userVersion
        if version < 0 || version > currentSWRegistrationVersion {
            SWRegistrationLog.serviceWorker.error(
                "Found unexpected SWRegistrationDatabase version: \(version) (expected: \(currentSWRegistrationVersion)) at path: ",
                path: sqliteSwiftString(path)
            )
            return .Failed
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
                    return .FailedKeepingConnection
                }
            }

            do {
                try database.setUserVersion(currentSWRegistrationVersion)
            } catch {
                SWRegistrationLog.serviceWorker.error("Error setting SWRegistrationDatabase user version: \(database.lastErrorCode)")
            }
            _ = try? database.commitKeptTransaction(handle)
        }

        return ensureValidRecordsTable(database) ? .Ready : .Failed
    }

    @cxx
    @implementation
    static func selectRecords(_ connection: WebCore.SQLiteConnection) -> WebCore.SWRegistrationRecordSet {
        let database = SQLiteDatabase(connection)
        guard var statement = try? database.statement(SWRegistrationStatement.getAllRecords) else {
            SWRegistrationLog.serviceWorker.error("SWRegistrationDatabase::importRegistrations failed on creating statement", database)
            var records = WebCore.SWRegistrationRecordSet()
            records.markFailed()
            return records
        }
        return readRecords(from: &statement, in: database)
    }

    @cxx
    @implementation
    static func selectRecords(
        _ connection: WebCore.SQLiteConnection,
        _ topOriginIdentifier: WTF.String
    ) -> WebCore.SWRegistrationRecordSet {
        let database = SQLiteDatabase(connection)
        guard var statement = try? database.statement(SWRegistrationStatement.getRecordsByTopOrigin) else {
            SWRegistrationLog.serviceWorker.error(
                "SWRegistrationDatabase::importRegistrations(topOrigin) failed on creating statement",
                database
            )
            var records = WebCore.SWRegistrationRecordSet()
            records.markFailed()
            return records
        }
        do {
            try statement.bind(text: topOriginIdentifier, at: 1)
        } catch {
            SWRegistrationLog.serviceWorker.error(
                "SWRegistrationDatabase::importRegistrations(topOrigin) failed to bind topOrigin"
            )
            var records = WebCore.SWRegistrationRecordSet()
            records.markFailed()
            return records
        }
        return readRecords(from: &statement, in: database)
    }

    @cxx
    @implementation
    static func selectOrigins(_ connection: WebCore.SQLiteConnection) -> WebCore.SWRegistrationOriginSet {
        let database = SQLiteDatabase(connection)
        var origins = WebCore.SWRegistrationOriginSet()
        guard var statement = try? database.statement(SWRegistrationStatement.getAllTopOrigins) else {
            SWRegistrationLog.serviceWorker.error("SWRegistrationDatabase::importOrigins failed on creating statement", database)
            origins.markFailed()
            return origins
        }
        do {
            try statement.forEachRow { row in
                origins.append(row.text(0), row.text(1))
            }
        } catch {
            SWRegistrationLog.storage.error("SWRegistrationDatabase::importOrigins failed on executing statement", database)
        }
        return origins
    }

    @cxx
    @implementation
    static func deleteRecord(_ connection: WebCore.SQLiteConnection, _ key: WTF.String) -> Bool {
        let database = SQLiteDatabase(connection)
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

    @cxx
    @implementation
    static func insertRecord(
        _ connection: WebCore.SQLiteConnection,
        _ key: WTF.String,
        _ origin: WTF.String,
        _ scopePath: WTF.String,
        _ topOrigin: WTF.String,
        _ lastUpdateTime: Double,
        _ updateViaCache: WTF.String,
        _ scriptURL: WTF.String,
        _ workerType: WTF.String,
        _ referrerPolicy: WTF.String,
        _ argument: WebCore.SWRegistrationRecordRowArgument
    ) -> Bool {
        let row = argument.take()
        let database = SQLiteDatabase(connection)
        guard var statement = try? database.statement(SWRegistrationStatement.insertRecord) else {
            SWRegistrationLog.serviceWorker.error(
                "SWRegistrationDatabase::updateRegistrations failed to prepare statement for inserting record",
                database
            )
            return false
        }
        do {
            try statement.bind(text: key, at: 1)
            try statement.bind(text: origin, at: 2)
            try statement.bind(text: scopePath, at: 3)
            try statement.bind(text: topOrigin, at: 4)
            try statement.bind(lastUpdateTime, at: 5)
            try statement.bind(text: updateViaCache, at: 6)
            try statement.bind(text: scriptURL, at: 7)
            try statement.bind(text: workerType, at: 8)
            try statement.bind(row.contentSecurityPolicy(), at: 9)
            try statement.bind(row.crossOriginEmbedderPolicy(), at: 10)
            try statement.bind(text: referrerPolicy, at: 11)
            try statement.bind(row.scriptResourceMap(), at: 12)
            try statement.bind(row.certificateInfo(), at: 13)
            try statement.bind(row.navigationPreloadState(), at: 14)
            try statement.bind(row.routes(), at: 15)
            try statement.execute()
        } catch {
            SWRegistrationLog.serviceWorker.error("SWRegistrationDatabase::updateRegistrations failed to insert record", database)
            return false
        }
        return true
    }

    @cxx
    @implementation
    static func recordsCount(_ connection: WebCore.SQLiteConnection) -> WebCore.SWRegistrationOptionalCount {
        let database = SQLiteDatabase(connection)
        guard var statement = try? database.statement(SWRegistrationStatement.countAllRecords) else {
            SWRegistrationLog.serviceWorker.error("SWRegistrationDatabase::recordsCount failed on creating statement", database)
            return WebCore.SWRegistrationOptionalCount()
        }
        guard let count = try? statement.firstRow({ $0.int32(0) }) else {
            SWRegistrationLog.serviceWorker.error("SWRegistrationDatabase::recordsCount failed to count records", database)
            return WebCore.SWRegistrationOptionalCount()
        }
        return WebCore.SWRegistrationOptionalCount(count)
    }
}
