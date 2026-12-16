// Copyright (C) 2018 Sony Interactive Entertainment Inc.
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

internal import WebCore_Private.Core.Cookie
internal import WebCore_Private.Core.CookieJarDBSwiftTypes
internal import WebCore_Private.Core.CurlParsersSwiftTypes
internal import WebCore_Private.Core.RegistrableDomain
internal import WebCore_Private.Core.SQLiteConnection
internal import WebCore_Private.Core.SQLiteDatabase // Its <sqlite3.h> gives the SQLITE_ codes.
internal import WebCore_Private.Core.SQLiteFileSystem
internal import wtf.Core.FileSystem
internal import wtf.Core.MonotonicTime
internal import wtf.Core.URL
internal import wtf.Core.WallTime
internal import wtf.Core.text.WTFString

// The curl back end's cookie storage: one SQLite database of cookies, opened lazily, its statements prepared once and
// kept. CookieJarDB (CookieJarDB.cpp) holds one for its C++ callers. Main thread only, as the C++ was.
//
// Every method the C++ calls is in the class body: @_expose(Cxx) does not reach an extension's members.
@_expose(Cxx)
final class CurlCookieDatabase {
    // CookieAcceptPolicy's values; CookieJarDB.cpp asserts them.
    // FIXME: Make this private once a private type links under ThinLTO on Windows ("Invalid weak external").
    enum AcceptPolicy: UInt8 {
        case always = 0
        case never = 1
        case onlyFromMainDocumentDomain = 2
        case exclusivelyFromMainDocumentDomain = 3
    }

    // The statements prepared when the database opens, each cached on the connection and reset when its use ends.
    // FIXME: Make this private once a private type links under ThinLTO on Windows ("Invalid weak external").
    enum PreparedQuery: UInt32, CaseIterable, SQLiteStatementKey {
        case setCookie
        case checkExistsCookie
        case checkExistsHTTPOnlyCookie
        case deleteCookieByNameDomainPath
        case deleteCookieByNameDomain
        case deleteCookiesByDomain
        case deleteCookiesByDomainExceptHTTPOnly

        var sql: SQLText {
            switch self {
            case .setCookie:
                """
                INSERT OR REPLACE INTO Cookie \
                (name, value, domain, path, expires, size, session, httponly, secure, sameSite) \
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
                """
            case .checkExistsCookie:
                "SELECT domain FROM Cookie WHERE ((domain = ?) OR (domain GLOB ?));"
            case .checkExistsHTTPOnlyCookie:
                "SELECT name FROM Cookie WHERE (name = ?) AND (domain = ?) AND (path = ?) AND (httponly = 1);"
            case .deleteCookieByNameDomainPath:
                "DELETE FROM Cookie WHERE name = ? AND domain = ? AND path = ?;"
            case .deleteCookieByNameDomain:
                "DELETE FROM Cookie WHERE name = ? AND domain = ?;"
            case .deleteCookiesByDomain:
                "DELETE FROM Cookie WHERE domain = ? ;"
            case .deleteCookiesByDomainExceptHTTPOnly:
                "DELETE FROM Cookie WHERE (domain = ?) AND (httponly = 0);"
            }
        }
    }

    // At least 50 cookies per domain (RFC 6265, section 6.1). searchCookies stops once it holds more than this many,
    // so it returns up to one more.
    static let maxCookiesPerDomain = 80

    // If the schema changes: increment this, and add the upgrade from the previous version to verifySchemaVersion.
    private static let schemaVersion: Int32 = 2

    // Why a database did not open: only a corrupt one, or one with an unusable schema, is recreated.
    // FIXME: Make this private once a private type links under ThinLTO on Windows ("Invalid weak external").
    enum DatabaseError: Error {
        case unavailable
        case corrupt
        case invalidSchema
    }

    private let databasePath: WTF.String
    private let isOnMemory: Bool
    private var acceptPolicy = AcceptPolicy.always
    private var detectedDatabaseCorruption = false
    private let database = SQLiteDatabase()
    // searchCookies' query, as the C++ prepared it at each search.
    private let searchCookiesSQL: SQLText = """
        SELECT name, value, domain, path, expires, httponly, secure, session, sameSite FROM Cookie WHERE \
        (NOT ((session = 0) AND (expires < ?)))\
        AND (httponly = COALESCE(NULLIF(?, -1), httponly)) \
        AND (secure = COALESCE(NULLIF(?, -1), secure)) \
        AND (session = COALESCE(NULLIF(?, -1), session)) \
        AND ((domain = ?) OR (domain GLOB ?)) \
        ORDER BY length(path) DESC, lastupdated
        """

    @_expose(Cxx)
    init(databasePath: consuming WTF.String) {
        isOnMemory = cookieCodeUnits(databasePath) == cookieString(ascii: ":memory:")
        self.databasePath = databasePath
    }

    deinit {
        closeDatabase()
    }

    // MARK: Entries for CookieJarDB.cpp's declarations

    @_expose(Cxx)
    func open() {
        if !database.isOpen {
            _ = checkDatabaseCorruptionAndRemoveIfNeeded()
            _ = openDatabase()
        }
    }

    @_expose(Cxx)
    func isEnabled() -> Bool {
        if databasePath.length() == 0 {
            return false
        }
        return acceptPolicy == .always || acceptPolicy == .onlyFromMainDocumentDomain
            || acceptPolicy == .exclusivelyFromMainDocumentDomain
    }

    @_expose(Cxx)
    func setAcceptPolicy(rawValue: UInt8) {
        // CookieAcceptPolicy has these four values only.
        acceptPolicy = AcceptPolicy(rawValue: rawValue) ?? .never
    }

    @_expose(Cxx)
    func acceptPolicyRawValue() -> UInt8 {
        acceptPolicy.rawValue
    }

    @_expose(Cxx)
    func allDomains() -> WebCore.CurlCookieDomainSet {
        var domains = WebCore.CurlCookieDomainSet()
        guard var statement = try? database.prepare("SELECT DISTINCT domain FROM Cookie;") else {
            return domains
        }
        // A step error ends the loop, with the domains read so far.
        _ = try? statement.forEachRow { row in
            WebCore.curlCookieAddDomain(&domains, row.text(0))
        }
        return domains
    }

    // httpOnly, secure and session are unset for "either"; the query binds them as -1, else 0 or 1.
    @_expose(Cxx)
    func searchCookies(
        firstParty: borrowing WTF.URL,
        sameSiteInfo: WebCore.SameSiteInfo,
        requestURL: borrowing WTF.URL,
        httpOnly: WebCore.CurlCookieQueryFlag,
        secure: WebCore.CurlCookieQueryFlag,
        session: WebCore.CurlCookieQueryFlag
    ) -> WebCore.CurlCookieSearchResult {
        var result = WebCore.CurlCookieSearchResult()
        if !isEnabled() || !database.isOpen {
            return result
        }

        let requestHost = cookieASCIILowercase(cookieCodeUnits(WebCore.curlCookieURLHost(requestURL))) ?? []
        if requestHost.isEmpty {
            return result
        }

        if !checkCookieAcceptPolicy(firstParty: firstParty, url: requestURL) {
            return result
        }

        var requestPath = cookieCodeUnits(WebCore.curlCookieURLPath(requestURL)) ?? []
        if requestPath.isEmpty {
            requestPath = cookieRootPath
        }

        let registrableDomain = cookieCodeUnits(registrableDomainString(requestURL)) ?? []

        guard var statement = try? database.prepare(searchCookiesSQL) else {
            return result
        }

        // A bind that fails leaves the parameter NULL, as the C++'s ignored result did.
        let requestHostString = cookieString(requestHost)
        _ = try? statement.bind(Int64(WTF.WallTime.now().secondsSinceEpoch().milliseconds()), at: 1)
        _ = try? statement.bind(cookieQueryValue(httpOnly), at: 2)
        _ = try? statement.bind(cookieQueryValue(secure), at: 3)
        _ = try? statement.bind(cookieQueryValue(session), at: 4)
        _ = try? statement.bind(text: requestHostString, at: 5)

        if WebCore.curlCookieHostIsIPAddress(requestHostString) || cookieFind(UInt16(UInt8(ascii: ".")), in: requestHost) == nil
            || registrableDomain.isEmpty
        {
            _ = try? statement.bindNull(at: 6)
        } else {
            _ = try? statement.bind(text: cookieString(cookieSubdomainGlobPrefix + registrableDomain), at: 6)
        }

        result.isValid = true
        var count = 0
        // One row a step: a step error ends the loop, with the cookies read so far, as the C++'s did.
        while true {
            let outcome: SearchRowOutcome?
            do {
                outcome = try statement.firstRow { row in
                    if count > Self.maxCookiesPerDomain {
                        return SearchRowOutcome.stop
                    }

                    // The name, value and path are kept as the Strings the row holds; only the domain and path are
                    // read as code units, to match them.
                    var fields = ParsedCookieFields()
                    let expires = Double(row.int64(4))
                    fields.httpOnly = row.int32(5) == 1
                    fields.secure = row.int32(6) == 1
                    fields.session = row.int32(7) == 1
                    fields.sameSite = row.int32(8)

                    // A request from another site gets no Strict cookie, and a Lax one only for a safe top level
                    // navigation.
                    if !sameSiteInfo.isSameSite {
                        if fields.sameSite == cookieSameSiteStrict {
                            return SearchRowOutcome.skip
                        }
                        if fields.sameSite == cookieSameSiteLax
                            && (!sameSiteInfo.isTopSite || !sameSiteInfo.isSafeHTTPMethod)
                        {
                            return SearchRowOutcome.skip
                        }
                    }

                    let storedDomain = row.text(2)
                    let storedDomainUnits = cookieCodeUnits(storedDomain)
                    let domain = cookieASCIILowercase(storedDomainUnits)
                    if !cookieDomainMatch(domain, requestHost) {
                        return SearchRowOutcome.skip
                    }

                    // RFC 6265, section 5.1.4, "Paths and Path-Match".
                    let path = row.text(3)
                    let cookiePath = cookieCodeUnits(path) ?? []
                    let isPathMatched =
                        cookiePath == requestPath
                        || (cookieStartsWith(requestPath, cookiePath)
                            && cookieEndsWith(cookiePath, UInt16(UInt8(ascii: "/"))))
                        || (cookieStartsWith(requestPath, cookiePath) && requestPath.count > cookiePath.count
                            && requestPath[cookiePath.count] == UInt16(UInt8(ascii: "/")))
                    if !isPathMatched {
                        return SearchRowOutcome.skip
                    }

                    if expires != 0 {
                        fields.expires = expires
                    }
                    let cookie = makeCookie(
                        fields,
                        name: row.text(0),
                        value: row.text(1),
                        domain: cookieLowercasedDomain(storedDomain, storedDomainUnits, domain),
                        path: path
                    )
                    WebCore.curlCookieAppend(&result.cookies, cookie)
                    count += 1
                    return SearchRowOutcome.keep
                }
            } catch {
                break
            }
            guard let outcome, outcome != .stop else {
                break
            }
        }
        return result
    }

    // What searchCookies did with a row: a row that does not match is skipped; one past the limit ends the search.
    // FIXME: Make this private once a private type links under ThinLTO on Windows ("Invalid weak external").
    enum SearchRowOutcome {
        case skip
        case keep
        case stop
    }

    @_expose(Cxx)
    func getAllCookies() -> WebCore.CurlCookieVector {
        var cookies = WebCore.CurlCookieVector()
        if !isEnabled() || !database.isOpen {
            return cookies
        }

        guard
            var statement = try? database.prepare(
                "SELECT name, value, domain, path, expires, httponly, secure, session, sameSite FROM Cookie"
            )
        else {
            return cookies
        }

        // A step error ends the loop, with the cookies read so far.
        _ = try? statement.forEachRow { row in
            var fields = ParsedCookieFields()
            let storedDomain = row.text(2)
            let storedDomainUnits = cookieCodeUnits(storedDomain)
            let domain = cookieLowercasedDomain(storedDomain, storedDomainUnits, cookieASCIILowercase(storedDomainUnits))
            let expires = Double(row.int64(4))
            if expires != 0 {
                fields.expires = expires
            }
            fields.httpOnly = row.int32(5) == 1
            fields.secure = row.int32(6) == 1
            fields.session = row.int32(7) == 1
            fields.sameSite = row.int32(8)
            let cookie = makeCookie(
                fields,
                name: row.text(0),
                value: row.text(1),
                domain: domain,
                path: row.text(3)
            )
            WebCore.curlCookieAppend(&cookies, cookie)
        }
        return cookies
    }

    // setCookie(firstParty, url, cookie, source, cappedLifetime). cappedLifetimeSeconds is read only when
    // hasCappedLifetime.
    @_expose(Cxx)
    func setCookie(
        firstParty: borrowing WTF.URL,
        url: borrowing WTF.URL,
        body: borrowing WTF.String,
        fromScript: Bool,
        hasCappedLifetime: Bool,
        cappedLifetimeSeconds: Double
    ) -> Bool {
        // A use below consumes the string (the compiler names no use); a copy is a reference count increment.
        let body = copy body
        if !isEnabled() || !database.isOpen {
            return false
        }

        if url.isEmpty() || body.length() == 0 {
            return false
        }

        guard var cookie = parseCookieFields(cookieCodeUnits(body)) else {
            return false
        }
        if (cookie.name ?? []).isEmpty && (cookie.value ?? []).isEmpty {
            return false
        }

        if !checkSecureCookie(cookie) {
            return false
        }

        if (cookie.domain ?? []).isEmpty {
            cookie.domain = cookieASCIILowercase(cookieCodeUnits(WebCore.curlCookieURLHost(url)))
        }

        if (cookie.path ?? []).isEmpty {
            cookie.path = cookieCodeUnits(WebCore.CookieUtil.defaultPathForURL(url))
        }

        if !canAcceptCookie(cookie, firstParty: firstParty, url: url, fromScript: fromScript) {
            return false
        }

        if hasCappedLifetime, let expires = cookie.expires {
            let cappedExpiresSeconds = WebCore.curlCookieWallTimeNowSeconds() + cappedLifetimeSeconds
            if cappedExpiresSeconds < expires / millisecondsPerSecond {
                cookie.expires = cappedExpiresSeconds * millisecondsPerSecond
            }
        }

        return store(cookie)
    }

    // setCookie(const Cookie&).
    @_expose(Cxx)
    func setCookie(_ cookie: borrowing WebCore.Cookie) -> Bool {
        var fields = ParsedCookieFields()
        fields.name = cookieCodeUnits(cookie.name)
        fields.value = cookieCodeUnits(cookie.value)
        fields.domain = cookieCodeUnits(cookie.domain)
        fields.path = cookieCodeUnits(cookie.path)
        if WebCore.curlCookieHasExpires(cookie) {
            fields.expires = WebCore.curlCookieExpiresOrZero(cookie)
        }
        fields.httpOnly = cookie.httpOnly
        fields.secure = cookie.secure
        fields.session = cookie.session
        fields.sameSite = WebCore.curlCookieSameSite(cookie)
        return store(fields)
    }

    @_expose(Cxx)
    func deleteCookie(url: borrowing WTF.String, name: borrowing WTF.String) -> Bool {
        if !isEnabled() || !database.isOpen {
            return false
        }

        var urlUnits = cookieCodeUnits(url)
        if let units = urlUnits, cookieStartsWith(units, cookieDot) {
            urlUnits = Array(units.dropFirst())
        }

        let urlObject = WebCore.curlCookieURLFromString(cookieString(urlUnits))
        if urlObject.isValid() {
            return deleteCookieInternal(
                name: cookieCodeUnits(name),
                domain: cookieCodeUnits(WebCore.curlCookieURLHost(urlObject)),
                path: cookieCodeUnits(WebCore.curlCookieURLPath(urlObject))
            )
        }
        return false
    }

    // Not implemented: WKCookieManagerDeleteCookiesForHostname() in WKCookieManager.h would call it.
    @_expose(Cxx)
    func deleteCookies(url: borrowing WTF.String) -> Bool {
        false
    }

    @_expose(Cxx)
    func deleteCookiesForHostname(_ hostname: borrowing WTF.String, includeHTTPOnlyCookies: Bool) -> Bool {
        if !isEnabled() || !database.isOpen {
            return false
        }

        let query: PreparedQuery = includeHTTPOnlyCookies ? .deleteCookiesByDomain : .deleteCookiesByDomainExceptHTTPOnly
        guard var statement = preparedStatement(query) else {
            return false
        }
        _ = try? statement.bind(text: hostname, at: 1)
        return checkSQLiteReturnCode(stepResult(&statement))
    }

    @_expose(Cxx)
    func deleteAllCookies() -> Bool {
        if !isEnabled() || !database.isOpen {
            return false
        }
        do {
            try executeSQLStatement("DELETE FROM Cookie;")
            return true
        } catch {
            return false
        }
    }

    // MARK: Opening and closing

    private func openDatabase() -> Bool {
        if database.isOpen {
            return true
        }

        var failure = tryOpenDatabase()
        if let error = failure, error != .unavailable, !isOnMemory {
            logError("Cookie database is corrupt or has an invalid schema, attempting to recreate the database")
            deleteAllDatabaseFiles()
            failure = tryOpenDatabase()
        }

        if failure != nil {
            closeDatabase()
        }
        return failure == nil
    }

    private func tryOpenDatabase() -> DatabaseError? {
        do {
            try openAndPrepareDatabase()
            return nil
        } catch {
            return error
        }
    }

    private func openAndPrepareDatabase() throws(DatabaseError) {
        var existsDatabaseFile = false
        if !isOnMemory {
            existsDatabaseFile = WebCore.SQLiteFileSystem.ensureDatabaseFileExists(databasePath, false)
        }

        if !existsDatabaseFile && !isOnMemory && !WTF.FileSystemImpl.makeAllDirectories(WTF.FileSystemImpl.parentPath(databasePath)) {
            logError("Unable to create the Cookie Database path ", databasePath)
            throw .unavailable
        }

        do {
            try database.open(path: sqliteSwiftString(databasePath))
        } catch {
            logError(
                "Failed to open cookie database ",
                databasePath,
                cookieJarString(": "),
                lastErrorMessage()
            )
            throw Self.error(forSQLiteResult: error.extendedCode)
        }

        if existsDatabaseFile {
            try checkDatabaseValidity()
        }

        if !isOnMemory && !turnOnIncrementalAutoVacuum() {
            logError(
                "Unable to turn on incremental auto-vacuum (",
                WTF.String.number(Int64(database.lastErrorCode)),
                cookieJarString(" "),
                lastErrorMessage(),
                cookieJarString(")")
            )
        }

        if existsDatabaseFile {
            try verifySchemaVersion()
            try executeSQLStatement("DELETE FROM Cookie WHERE session = 1;")
        } else {
            let createStatements: [SQLText] = [
                """
                CREATE TABLE IF NOT EXISTS Cookie (\
                  name TEXT NOT NULL,\
                  value TEXT,\
                  domain TEXT NOT NULL,\
                  path TEXT NOT NULL,\
                  expires INTEGER NOT NULL,\
                  size INTEGER NOT NULL,\
                  session INTEGER NOT NULL,\
                  httponly INTEGER NOT NULL DEFAULT 0,\
                  secure INTEGER NOT NULL DEFAULT 0,\
                  sameSite INTEGER NOT NULL DEFAULT 0,\
                  lastupdated INTEGER NOT NULL DEFAULT CURRENT_TIMESTAMP, \
                  UNIQUE(name, domain, path));
                """,
                "CREATE INDEX IF NOT EXISTS domain_index ON Cookie(domain);",
                "CREATE INDEX IF NOT EXISTS path_index ON Cookie(path);",
                "PRAGMA user_version=\(Self.schemaVersion)",
            ]
            for sql in createStatements {
                try executeSQLStatement(sql)
            }
        }

        // PRAGMA synchronous = 1 (SQLiteDatabase::SyncNormal).
        _ = try? database.execute("PRAGMA synchronous = 1")

        for query in PreparedQuery.allCases {
            try keepPreparedStatement(query)
        }
    }

    private func closeDatabase() {
        if database.isOpen {
            // The cached statements go with the open database; none is in use between calls.
            _ = try? database.close()
        }
    }

    // SQLiteDatabase::turnOnIncrementalAutoVacuum: false, with the connection's last error left in place, when the
    // mode cannot be read or set.
    private func turnOnIncrementalAutoVacuum() -> Bool {
        let autoVacuumNone: Int32 = 0
        let autoVacuumFull: Int32 = 1
        let autoVacuumIncremental: Int32 = 2

        var autoVacuumMode = autoVacuumNone
        do {
            var statement = try database.prepare("PRAGMA auto_vacuum")
            // A busy database is left as it is for the next open; any other failure is reported.
            guard let mode = try statement.firstRow({ $0.int32(0) }) else {
                return false
            }
            autoVacuumMode = mode
        } catch {
            return false
        }

        switch autoVacuumMode {
        case autoVacuumIncremental:
            return true
        case autoVacuumFull:
            return (try? database.execute("PRAGMA auto_vacuum = 2")) != nil
        default:
            if (try? database.execute("PRAGMA auto_vacuum = 2")) == nil {
                return false
            }
            return (try? database.execute("VACUUM;")) != nil
        }
    }

    private static func primarySQLiteResultCode(_ code: Int32) -> Int32 {
        code & 0xFF
    }

    private static func error(forSQLiteResult code: Int32) -> DatabaseError {
        switch primarySQLiteResultCode(code) {
        case SQLITE_CORRUPT, SQLITE_FORMAT, SQLITE_NOTADB:
            .corrupt
        default:
            .unavailable
        }
    }

    private static func error(forSchemaResult code: Int32) -> DatabaseError {
        if primarySQLiteResultCode(code) == SQLITE_ERROR {
            return .invalidSchema
        }
        return error(forSQLiteResult: code)
    }

    private func verifySchemaVersion() throws(DatabaseError) {
        let version = try readSchemaVersion()
        if version == Self.schemaVersion {
            if let code = prepareFailure(of: "SELECT sameSite FROM Cookie LIMIT 0") {
                logError("Failed to verify cookie database schema: ", lastErrorMessage())
                throw Self.error(forSchemaResult: code)
            }
            return
        }

        // The migration from each earlier schema version goes here, each falling through to the next.
        guard version == 1 else {
            logError("Unsupported cookie database version: ", WTF.String.number(Int64(version)))
            throw .invalidSchema
        }
        // A write transaction, as SQLiteTransaction(database, false) began: BEGIN IMMEDIATE. It rolls back when this
        // function throws before the commit.
        let transaction: SQLiteOpenTransaction
        do {
            transaction = try database.beginTransaction(.immediate)
        } catch {
            throw Self.error(forSQLiteResult: error.extendedCode)
        }

        try executeSQLStatement("ALTER TABLE Cookie ADD COLUMN sameSite INTEGER NOT NULL DEFAULT 0")

        // Update version.
        try executeSQLStatement("PRAGMA user_version=\(Self.schemaVersion)")
        do {
            try transaction.commit()
        } catch {
            logError("Failed to commit cookie database schema migration")
            throw Self.error(forSQLiteResult: error.extendedCode)
        }
    }

    // The statement that reads the version is gone when this returns, before the migration changes the schema.
    private func readSchemaVersion() throws(DatabaseError) -> Int32 {
        guard var statement = try? database.prepare("PRAGMA user_version") else {
            logError("Failed to prepare cookie database schema version query: ", lastErrorMessage())
            throw Self.error(forSchemaResult: database.lastErrorCode)
        }

        guard let version = try? statement.firstRow({ $0.int32(0) }) else {
            logError("Failed to read cookie database schema version: ", lastErrorMessage())
            throw Self.error(forSQLiteResult: database.lastErrorCode)
        }
        return version
    }

    // SQLite's error code when the SQL does not prepare, else nil; the statement is not kept.
    private func prepareFailure(of sql: SQLText) -> Int32? {
        if (try? database.prepare(sql)) == nil {
            return database.lastErrorCode
        }
        return nil
    }

    // MARK: Corruption

    private func corruptionMarkerPath() -> WTF.String {
        cookieString((cookieCodeUnits(databasePath) ?? []) + cookieString(ascii: "-corrupted"))
    }

    private func flagDatabaseCorruption() {
        if isOnMemory {
            return
        }
        _ = WTF.FileSystemImpl.openFile(corruptionMarkerPath(), .Truncate)
    }

    private func checkDatabaseCorruptionAndRemoveIfNeeded() -> Bool {
        if !isOnMemory && WTF.FileSystemImpl.fileExists(corruptionMarkerPath()) {
            logError("Detected cookie database corruption, attempting to recreate the database")
            deleteAllDatabaseFiles()
            return true
        }
        return false
    }

    private func checkSQLiteReturnCode(_ code: Int32) -> Bool {
        if !detectedDatabaseCorruption && Self.error(forSQLiteResult: code) == .corrupt {
            flagDatabaseCorruption()
            detectedDatabaseCorruption = true
        }

        let primaryCode = Self.primarySQLiteResultCode(code)
        return primaryCode == SQLITE_OK || primaryCode == SQLITE_DONE || primaryCode == SQLITE_ROW
    }

    // The statement's next step as SQLite's result code: SQLITE_ROW, SQLITE_DONE, or the error's.
    private func stepResult(_ statement: inout SQLiteStatement) -> Int32 {
        do {
            return try statement.step() ? SQLITE_ROW : SQLITE_DONE
        } catch {
            return error.extendedCode
        }
    }

    // The connection's last error message, as the C++'s database.lastErrorMessage() was.
    private func lastErrorMessage() -> WTF.String {
        database.connection.lastErrorMessage()
    }

    private func checkDatabaseValidity() throws(DatabaseError) {
        if let code = prepareFailure(
            of: """
                SELECT name, value, domain, path, expires, size, session, httponly, secure, lastupdated \
                FROM Cookie LIMIT 0
                """
        ) {
            logError("Failed to verify cookie database schema: ", lastErrorMessage())
            throw Self.error(forSchemaResult: code)
        }

        guard var integrity = try? database.prepare("PRAGMA quick_check;") else {
            logError("Failed to execute database integrity check")
            throw Self.error(forSchemaResult: database.lastErrorCode)
        }

        // The first row's text, or the step's result code when there is no row.
        var resultText = WTF.String()
        var resultCode = SQLITE_ROW
        do {
            if let text = try integrity.firstRow({ $0.text(0) }) {
                resultText = text
            } else {
                resultCode = SQLITE_DONE
            }
        } catch {
            resultCode = error.extendedCode
        }
        if resultCode != SQLITE_ROW {
            logError("Integrity quick_check step returned ", WTF.String.number(Int64(resultCode)))
            throw Self.error(forSQLiteResult: resultCode)
        }

        // PRAGMA quick_check yields one column, so the C++'s check of the column count ("Received N columns ...")
        // has no case left that the text below does not cover.
        if cookieCodeUnits(resultText) != cookieString(ascii: "ok") {
            logError("Cookie database integrity check failed - ", resultText)
            throw .corrupt
        }
    }

    private func deleteAllDatabaseFiles() {
        closeDatabase()
        detectedDatabaseCorruption = false
        if isOnMemory {
            return
        }
        let path = cookieCodeUnits(databasePath) ?? []
        _ = WTF.FileSystemImpl.deleteFile(databasePath)
        _ = WTF.FileSystemImpl.deleteFile(corruptionMarkerPath())
        _ = WTF.FileSystemImpl.deleteFile(cookieString(path + cookieString(ascii: "-shm")))
        _ = WTF.FileSystemImpl.deleteFile(cookieString(path + cookieString(ascii: "-wal")))
    }

    // MARK: Accept policy

    private func checkCookieAcceptPolicy(firstParty: borrowing WTF.URL, url: borrowing WTF.URL) -> Bool {
        // As setCookie's body: a use below consumes the URL.
        let url = copy url
        if acceptPolicy == .always {
            return true
        }

        // See https://bugs.webkit.org/show_bug.cgi?id=193458#c0
        if acceptPolicy != .onlyFromMainDocumentDomain && acceptPolicy != .exclusivelyFromMainDocumentDomain {
            return false
        }

        // StringView equality: a null host equals an empty one.
        if (cookieCodeUnits(WebCore.curlCookieURLHost(firstParty)) ?? [])
            == (cookieCodeUnits(WebCore.curlCookieURLHost(url)) ?? [])
        {
            return true
        }

        if WebCore.RegistrableDomain(firstParty).matches(url) {
            return true
        }

        // A third party's resources can read or write cookies if it already has some.
        if acceptPolicy == .onlyFromMainDocumentDomain && hasCookies(url) {
            return true
        }
        return false
    }

    private func hasCookies(_ url: borrowing WTF.URL) -> Bool {
        let host = cookieASCIILowercase(cookieCodeUnits(WebCore.curlCookieURLHost(url))) ?? []
        if host.isEmpty {
            return false
        }

        let hostString = cookieString(host)
        if curlIsPublicSuffix(hostString) {
            return false
        }

        let registrableDomain = cookieCodeUnits(registrableDomainString(url)) ?? []
        guard var statement = preparedStatement(.checkExistsCookie) else {
            return false
        }

        if cookieIsIPAddress(host) || cookieFind(UInt16(UInt8(ascii: ".")), in: host) == nil || registrableDomain.isEmpty {
            _ = try? statement.bind(text: hostString, at: 1)
            _ = try? statement.bindNull(at: 2)
        } else {
            _ = try? statement.bind(text: cookieString(registrableDomain), at: 1)
            _ = try? statement.bind(text: cookieString(cookieSubdomainGlobPrefix + registrableDomain), at: 2)
        }
        return stepResult(&statement) == SQLITE_ROW
    }

    private func hasHTTPOnlyCookie(name: CookieCodeUnits?, domain: CookieCodeUnits?, path: CookieCodeUnits?) -> Bool {
        guard var statement = preparedStatement(.checkExistsHTTPOnlyCookie) else {
            return false
        }
        _ = try? statement.bind(text: cookieString(name), at: 1)
        _ = try? statement.bind(text: cookieString(domain), at: 2)
        _ = try? statement.bind(text: cookieString(path), at: 3)
        return stepResult(&statement) == SQLITE_ROW
    }

    private func checkSecureCookie(_ cookie: ParsedCookieFields) -> Bool {
        let name = cookie.name ?? []
        if cookieStartsWith(name, cookieSecureNamePrefix) && !cookie.secure {
            return false
        }

        // A __Host- cookie must be Secure, have the path "/" and no Domain attribute.
        if cookieStartsWith(name, cookieHostNamePrefix)
            && (!cookie.secure || cookie.path != cookieRootPath || !(cookie.domain ?? []).isEmpty)
        {
            return false
        }
        return true
    }

    private func canAcceptCookie(
        _ cookie: ParsedCookieFields,
        firstParty: borrowing WTF.URL,
        url: borrowing WTF.URL,
        fromScript: Bool
    ) -> Bool {
        if curlIsPublicSuffix(cookieString(cookie.domain)) {
            return false
        }

        if fromScript && (cookie.httpOnly || hasHTTPOnlyCookie(name: cookie.name, domain: cookie.domain, path: cookie.path)) {
            return false
        }

        if !cookieDomainMatch(cookie.domain, cookieASCIILowercase(cookieCodeUnits(WebCore.curlCookieURLHost(url)))) {
            return false
        }

        if !checkCookieAcceptPolicy(firstParty: firstParty, url: url) {
            return false
        }
        return true
    }

    // MARK: Writing

    // setCookie(const Cookie&)'s body.
    private func store(_ cookie: ParsedCookieFields) -> Bool {
        if !isEnabled() || !database.isOpen {
            return false
        }

        let expires = cookie.expires ?? 0
        // The expiry, milliseconds since the epoch, is compared with the monotonic clock, as the C++ does.
        if !cookie.session && expires / millisecondsPerSecond <= WTF.MonotonicTime.now().secondsSinceEpoch().value() {
            return deleteCookieInternal(name: cookie.name, domain: cookie.domain, path: cookie.path)
        }

        guard var statement = preparedStatement(.setCookie) else {
            return false
        }

        // FIXME: Some eviction policy when a domain goes over maxCookiesPerDomain.
        _ = try? statement.bind(text: cookieString(cookie.name), at: 1)
        _ = try? statement.bind(text: cookieString(cookie.value), at: 2)
        _ = try? statement.bind(text: cookieString(cookie.domain), at: 3)
        _ = try? statement.bind(text: cookieString(cookie.path), at: 4)
        _ = try? statement.bind(cookie.session ? 0 : cookieExpiresAsInt64(expires), at: 5)
        // A String's length is below 2^31, so it fits.
        _ = try? statement.bind(Int32(truncatingIfNeeded: (cookie.value ?? []).count), at: 6)
        _ = try? statement.bind(cookie.session ? 1 : 0 as Int32, at: 7)
        _ = try? statement.bind(cookie.httpOnly ? 1 : 0 as Int32, at: 8)
        _ = try? statement.bind(cookie.secure ? 1 : 0 as Int32, at: 9)
        _ = try? statement.bind(cookie.sameSite, at: 10)
        return checkSQLiteReturnCode(stepResult(&statement))
    }

    private func deleteCookieInternal(name: CookieCodeUnits?, domain: CookieCodeUnits?, path: CookieCodeUnits?) -> Bool {
        let hasPath = !(path ?? []).isEmpty
        guard var statement = preparedStatement(hasPath ? .deleteCookieByNameDomainPath : .deleteCookieByNameDomain) else {
            return false
        }
        _ = try? statement.bind(text: cookieString(name), at: 1)
        _ = try? statement.bind(text: cookieString(domain), at: 2)
        if hasPath {
            _ = try? statement.bind(text: cookieString(path), at: 3)
        }
        return checkSQLiteReturnCode(stepResult(&statement))
    }

    // MARK: Statements

    // The query's cached statement, reset with its bindings cleared; nil when the database never opened, or the statement
    // did not prepare. The C++ dereferenced a null statement there: this reports the statement as failed instead.
    private func preparedStatement(_ query: PreparedQuery) -> SQLiteStatement? {
        try? database.statement(query)
    }

    private func keepPreparedStatement(_ query: PreparedQuery) throws(DatabaseError) {
        // The statement is cached by the connection when it is first made, and reset when this ends.
        do {
            _ = try database.statement(query)
        } catch {
            let code = error.extendedCode
            _ = checkSQLiteReturnCode(code)
            logError("Failed to prepare cookie database statement: ", lastErrorMessage())
            throw Self.error(forSchemaResult: code)
        }
    }

    // A statement that does not prepare, or does not step to a result, fails.
    private func executeSQLStatement(_ sql: SQLText) throws(DatabaseError) {
        var statement: SQLiteStatement
        do {
            statement = try database.prepare(sql)
        } catch {
            let code = error.extendedCode
            _ = checkSQLiteReturnCode(code)
            logError("Failed to prepare sql statement with error: ", lastErrorMessage())
            throw Self.error(forSchemaResult: code)
        }

        let code = stepResult(&statement)
        if !checkSQLiteReturnCode(code) {
            logError("Failed to execute SQL error: ", lastErrorMessage())
            throw Self.error(forSchemaResult: code)
        }
    }

    // RegistrableDomain::string() as a String of its own: the domain, or "nullOrigin" for none.
    private func registrableDomainString(_ url: borrowing WTF.URL) -> WTF.String {
        let domain = WebCore.RegistrableDomain(url)
        #if compiler(>=6.2) && hasFeature(ImportUnsafeCxxMethodsAsAlwaysUnsafe)
        // Safety: string() returns a reference into the domain, which this reads and copies out while the domain is alive.
        return unsafe domain.string().pointee
        #else
        // Safety: string() returns a reference into the domain, which this reads and copies out while the domain is alive.
        return unsafe domain.__stringUnsafe().pointee
        #endif
    }

    private func logError(_ message: StaticString, _ parts: WTF.String...) {
        var units = cookieString(ascii: message)
        for part in parts {
            units += cookieCodeUnits(part) ?? []
        }
        WebCore.curlCookieLogError(cookieString(units))
    }
}

// A query flag as the query binds it: -1 for unset ("either"), else 0 or 1.
private func cookieQueryValue(_ flag: WebCore.CurlCookieQueryFlag) -> Int32 {
    guard let value = Optional(fromCxx: flag) else {
        return -1
    }
    return value ? 1 : 0
}

private let millisecondsPerSecond = 1000.0

private let cookieRootPath = cookieString(ascii: "/")
private let cookieDot = cookieString(ascii: ".")
private let cookieSubdomainGlobPrefix = cookieString(ascii: "*.")
private let cookieSecureNamePrefix = cookieString(ascii: "__Secure-")
private let cookieHostNamePrefix = cookieString(ascii: "__Host-")

// The lowercased domain as a String: the stored String itself when lowercasing changed nothing, as
// convertToASCIILowercase() returns it, and otherwise a String of the stored one's width, as it makes.
private func cookieLowercasedDomain(
    _ storedDomain: WTF.String,
    _ storedUnits: CookieCodeUnits?,
    _ lowercasedUnits: CookieCodeUnits?
) -> WTF.String {
    if storedUnits == lowercasedUnits {
        return storedDomain
    }
    return cookieString(lowercasedUnits, isWide: !storedDomain.is8Bit())
}

// A WTF String of ASCII text.
private func cookieJarString(_ text: Swift.String) -> WTF.String {
    var units: CookieCodeUnits = []
    units.reserveCapacity(text.utf8.count)
    for byte in text.utf8 {
        units.append(UInt16(byte))
    }
    return cookieString(units)
}

// static_cast<int64_t>(expires): a double past Int64's range has no defined conversion in C++ (a Max-Age near
// Int64.max makes one). Such an expiry is clamped to the nearest Int64, the far future or the far past it means.
private func cookieExpiresAsInt64(_ expires: Double) -> Int64 {
    if expires >= 9_223_372_036_854_775_807.0 {
        return Int64.max
    }
    if expires <= -9_223_372_036_854_775_808.0 {
        return Int64.min
    }
    return Int64(expires)
}
