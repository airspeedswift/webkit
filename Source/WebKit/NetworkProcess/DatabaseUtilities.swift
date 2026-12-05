// Copyright (C) 2021 Apple Inc. All rights reserved.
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

@_spi(SQLite) internal import WebCore
import WebKit_Internal
import wtf

// The tables of ResourceLoadStatisticsStore and PCM::Database, and the columns they add; any other name fails the
// migration and the column checks.
private let tableNames: [Fragment] = [
    "ObservedDomains",
    "TopLevelDomains",
    "StorageAccessUnderTopFrameDomains",
    "TopFrameUniqueRedirectsTo",
    "TopFrameUniqueRedirectsToSinceSameSiteStrictEnforcement",
    "TopFrameUniqueRedirectsFrom",
    "TopFrameLinkDecorationsFrom",
    "TopFrameLoadedThirdPartyScripts",
    "SubframeUnderTopFrameDomains",
    "SubresourceUnderTopFrameDomains",
    "SubresourceUniqueRedirectsTo",
    "SubresourceUniqueRedirectsFrom",
    "OperatingDates",
    "PCMObservedDomains",
    "UnattributedPrivateClickMeasurement",
    "AttributedPrivateClickMeasurement",
]

private let columnDefinitions: [Fragment] = [
    "mostRecentWebPushInteractionTime REAL DEFAULT 0.0 NOT NULL",
    "destinationToken TEXT",
    "destinationSignature TEXT",
    "destinationKeyID TEXT",
]

private let groupedCopies: [(table: Fragment, sql: StaticString)] = [
    (
        "SubframeUnderTopFrameDomains",
        "INSERT INTO SubframeUnderTopFrameDomains SELECT subFrameDomainID, MAX(lastUpdated), topFrameDomainID FROM _SubframeUnderTopFrameDomains GROUP BY subFrameDomainID, topFrameDomainID"
    ),
    (
        "SubresourceUnderTopFrameDomains",
        "INSERT INTO SubresourceUnderTopFrameDomains SELECT subresourceDomainID, MAX(lastUpdated), topFrameDomainID FROM _SubresourceUnderTopFrameDomains GROUP BY subresourceDomainID, topFrameDomainID"
    ),
    (
        "SubresourceUniqueRedirectsTo",
        "INSERT INTO SubresourceUniqueRedirectsTo SELECT subresourceDomainID, MAX(lastUpdated), toDomainID FROM _SubresourceUniqueRedirectsTo GROUP BY subresourceDomainID, toDomainID"
    ),
    (
        "TopFrameLinkDecorationsFrom",
        "INSERT INTO TopFrameLinkDecorationsFrom SELECT toDomainID, MAX(lastUpdated), fromDomainID FROM _TopFrameLinkDecorationsFrom GROUP BY toDomainID, fromDomainID"
    ),
]

// FIXME: Make this private once a private type links under ThinLTO on Windows ("Invalid weak external").
struct Fragment: ExpressibleByStringLiteral {
    let literal: StaticString
    private let codeUnits: [UInt8]

    init(stringLiteral literal: StaticString) {
        self.literal = literal
        codeUnits = Array(literal.description.utf8)
    }

    // Compares code units, as WTF's equal() does for a String and an ASCIILiteral.
    func matches(_ name: borrowing WTF.String) -> Bool {
        if name.is8Bit() {
            let characters: Span<WTF.Latin1Character> = name.span8()
            guard characters.count == codeUnits.count else {
                return false
            }
            for index in codeUnits.indices where characters[index].value != codeUnits[index] {
                return false
            }
            return true
        }
        let units: Span<UInt16> = name.checkedSpan16()
        guard units.count == codeUnits.count else {
            return false
        }
        for index in codeUnits.indices where units[index] != UInt16(codeUnits[index]) {
            return false
        }
        return true
    }
}

extension [Fragment] {
    fileprivate func fragment(matching name: WTF.String) -> SQLText? {
        first { $0.matches(name) }.map { SQLText(stringLiteral: $0.literal) }
    }
}

private func renamingSQL(_ name: WTF.String) -> SQLText? {
    guard let table = tableNames.fragment(matching: name) else {
        return nil
    }
    return "ALTER TABLE \(table) RENAME TO _\(table)"
}

private func copyingSQL(_ name: WTF.String) -> SQLText? {
    if let copy = groupedCopies.first(where: { $0.table.matches(name) }) {
        return SQLText(stringLiteral: copy.sql)
    }
    guard let table = tableNames.fragment(matching: name) else {
        return nil
    }
    return "INSERT INTO \(table) SELECT DISTINCT * FROM _\(table)"
}

private func droppingSQL(_ name: WTF.String) -> SQLText? {
    guard let table = tableNames.fragment(matching: name) else {
        return nil
    }
    return "DROP TABLE _\(table)"
}

extension SQLiteDatabase {
    // FIXME: False when the statement fails to prepare or steps to the expected result, so callers log a success as a
    // failure.
    fileprivate func evaluate(_ sql: SQLText?, expectingRow: Bool) -> Bool {
        guard let sql, var statement = try? prepare(sql) else {
            return false
        }
        return (try? statement.step()) != expectingRow
    }
}

extension WTF.String {
    fileprivate var latin1Bytes: [UInt8] {
        let characters: Span<WTF.Latin1Character> = span8()
        var bytes: [UInt8] = []
        bytes.reserveCapacity(characters.count)
        for index in characters.indices {
            bytes.append(characters[index].value)
        }
        return bytes
    }
}

private func logError(_ address: UInt, _ message: Swift.String, privately detail: Swift.String) {
    WebKit.LogChannel.PrivateClickMeasurement().releaseLog
        .error(
            "0x\(Swift.String(address, radix: 16), privacy: .public) - \(message, privacy: .public), error message: \(detail, privacy: .private)"
        )
}

extension WebKit.DatabaseUtilitiesStatements {
    @cxx
    @implementation
    static func openDatabase(
        _ connection: WebCore.SQLiteConnection,
        _ address: UInt,
        _ path: WTF.String
    ) -> WebKit.DatabaseUtilitiesOpenResult {
        var result = WebKit.DatabaseUtilitiesOpenResult()
        if !FileSystem.fileExists(path) {
            if !FileSystem.makeAllDirectories(FileSystem.parentPath(path)) {
                WebKit.LogChannel.PrivateClickMeasurement().releaseLog
                    .error(
                        "0x\(Swift.String(address, radix: 16), privacy: .public) - DatabaseUtilities::open failed, error message: Failed to create directory database path: \(path.description, privacy: .public)"
                    )
                return result
            }
            result.createdNewFile = true
        }

        let database = SQLiteDatabase(connection)
        do {
            try database.open(path: path.description, mode: .readWriteCreate, options: [.canSuspendWhileLocked])
        } catch {
            WebKit.LogChannel.PrivateClickMeasurement().releaseLog
                .error(
                    "0x\(Swift.String(address, radix: 16), privacy: .public) - DatabaseUtilities::open failed, error message: \(error.message, privacy: .public), database path: \(path.description, privacy: .public)"
                )
            return result
        }
        result.opened = true

        if !database.evaluate("PRAGMA busy_timeout = 5000", expectingRow: true) {
            logError(address, "DatabaseUtilities::setBusyTimeout failed", privately: database.lastErrorMessage)
        }
        return result
    }

    @cxx
    @implementation
    static func enableForeignKeys(_ connection: WebCore.SQLiteConnection, _ address: UInt) {
        let database = SQLiteDatabase(connection)
        if !database.evaluate("PRAGMA foreign_keys = ON", expectingRow: false) {
            logError(address, "DatabaseUtilities::enableForeignKeys failed", privately: database.lastErrorMessage)
        }
    }

    @cxx
    @implementation
    static func close(_ connection: WebCore.SQLiteConnection) {
        let database = SQLiteDatabase(connection)
        if database.isOpen {
            _ = try? database.close()
        }
    }

    @cxx
    @implementation
    static func interrupt(_ connection: WebCore.SQLiteConnection) {
        SQLiteDatabase(connection).interrupt()
    }

    @cxx
    @implementation
    static func stripIndexQueryToMatchStoredValue(_ query: WTF.String) -> WTF.String {
#if hasFeature(Embedded)
        // Embedded Swift has no _StringProcessing, so no replacing(_:with:).
        let bytes = query.latin1Bytes
        let pattern = Array("CREATE UNIQUE INDEX IF NOT EXISTS".utf8)
        var stripped: [UInt8] = []
        stripped.reserveCapacity(bytes.count)
        var index = 0
        while index < bytes.count {
            if bytes.count - index >= pattern.count && bytes[index..<(index + pattern.count)].elementsEqual(pattern) {
                stripped.append(contentsOf: "CREATE UNIQUE INDEX".utf8)
                index += pattern.count
            } else {
                stripped.append(bytes[index])
                index += 1
            }
        }
#else
        let stripped = query.latin1Bytes.replacing(
            Array("CREATE UNIQUE INDEX IF NOT EXISTS".utf8),
            with: "CREATE UNIQUE INDEX".utf8
        )
#endif
        return WTF.String(WTF.latin1CharactersOfBytes(stripped.span))
    }

    @cxx
    @implementation
    static func currentTableAndIndexQueries(
        _ connection: WebCore.SQLiteConnection,
        _ address: UInt,
        _ tableName: WTF.String
    ) -> WebKit.TableAndIndexPair {
        let database = SQLiteDatabase(connection)
        let failure = WebKit.TableAndIndexPair(first: WTF.String(), second: nil)
        guard var tableStatement = try? database.prepare("SELECT sql FROM sqlite_master WHERE tbl_name=? AND type = 'table'") else {
            logError(
                address,
                "DatabaseUtilities::currentTableAndIndexQueries Unable to prepare statement to fetch schema for the table",
                privately: database.lastErrorMessage
            )
            return failure
        }
        do {
            try tableStatement.bind(text: tableName, at: 1)
        } catch {
            logError(
                address,
                "DatabaseUtilities::currentTableAndIndexQueries Unable to bind statement to fetch schema for the table",
                privately: database.lastErrorMessage
            )
            return failure
        }
        guard let table = try? tableStatement.firstRow({ $0.text(0) }) else {
            logError(
                address,
                "DatabaseUtilities::currentTableAndIndexQueries error executing statement to fetch table schema",
                privately: database.lastErrorMessage
            )
            return failure
        }

        guard var indexStatement = try? database.prepare("SELECT sql FROM sqlite_master WHERE tbl_name=? AND type = 'index'") else {
            logError(
                address,
                "DatabaseUtilities::currentTableAndIndexQueries Unable to prepare statement to fetch index for the table",
                privately: database.lastErrorMessage
            )
            return failure
        }
        do {
            try indexStatement.bind(text: tableName, at: 1)
        } catch {
            logError(
                address,
                "DatabaseUtilities::currentTableAndIndexQueries Unable to bind statement to fetch index for the table",
                privately: database.lastErrorMessage
            )
            return failure
        }
        guard let index = try? indexStatement.firstRow({ $0.text(0) }), !index.isEmpty() else {
            return WebKit.TableAndIndexPair(first: table, second: nil)
        }
        return WebKit.TableAndIndexPair(first: table, second: .init(index))
    }

    @cxx
    @implementation
    static func renameTable(_ connection: WebCore.SQLiteConnection, _ table: WTF.String) -> Bool {
        SQLiteDatabase(connection).evaluate(renamingSQL(table), expectingRow: false)
    }

    @cxx
    @implementation
    static func copyTable(_ connection: WebCore.SQLiteConnection, _ table: WTF.String) -> Bool {
        SQLiteDatabase(connection).evaluate(copyingSQL(table), expectingRow: false)
    }

    @cxx
    @implementation
    static func dropTable(_ connection: WebCore.SQLiteConnection, _ table: WTF.String) -> Bool {
        SQLiteDatabase(connection).evaluate(droppingSQL(table), expectingRow: false)
    }

    @cxx
    @implementation
    static func columnsForTable(
        _ connection: WebCore.SQLiteConnection,
        _ address: UInt,
        _ tableName: WTF.String
    ) -> WebKit.DatabaseUtilitiesStringVector {
        let database = SQLiteDatabase(connection)
        var columns = WebKit.DatabaseUtilitiesStringVector()
        guard let table = tableNames.fragment(matching: tableName),
            var statement = try? database.prepare("PRAGMA table_info(\(table))")
        else {
            logError(
                address,
                "Database::columnsForTable Unable to prepare statement to fetch schema for table",
                privately: database.lastErrorMessage
            )
            return columns
        }
        _ = try? statement.forEachRow { row in
            columns.append(consuming: row.text(1))
        }
        return columns
    }

    @cxx
    @implementation
    static func addMissingColumnToTable(
        _ connection: WebCore.SQLiteConnection,
        _ address: UInt,
        _ tableName: WTF.String,
        _ columnName: WTF.String
    ) -> Bool {
        let database = SQLiteDatabase(connection)
        guard let table = tableNames.fragment(matching: tableName), let column = columnDefinitions.fragment(matching: columnName),
            var statement = try? database.prepare("ALTER TABLE \(table) ADD COLUMN \(column)")
        else {
            logError(
                address,
                "Database::addMissingColumnToTable Unable to prepare statement to add missing columns to table",
                privately: database.lastErrorMessage
            )
            return false
        }
        do {
            try statement.execute()
        } catch {
            logError(
                address,
                "Database::addMissingColumnToTable error executing statement to add missing columns to table",
                privately: database.lastErrorMessage
            )
            return false
        }
        return true
    }
}
