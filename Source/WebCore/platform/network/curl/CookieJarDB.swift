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
internal import WebCore_Private.Core.SQLiteDatabase
internal import WebCore_Private.Core.SQLiteFileSystem
internal import WebCore_Private.Core.SQLiteStatement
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

    // The statements prepared when the database opens and reset at each use.
    private enum PreparedQuery: Int, CaseIterable {
        case setCookie
        case checkExistsCookie
        case checkExistsHTTPOnlyCookie
        case deleteCookieByNameDomainPath
        case deleteCookieByNameDomain
        case deleteCookiesByDomain
        case deleteCookiesByDomainExceptHTTPOnly

        var sql: Swift.String {
            switch self {
            case .setCookie:
                "INSERT OR REPLACE INTO Cookie "
                    + "(name, value, domain, path, expires, size, session, httponly, secure, sameSite) "
                    + "VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?);"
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
    private let databaseOwner = WebCore.makeSQLiteDatabase()
    private var statements: InlineArray<7, WebCore.SQLiteStatementOwner?> = InlineArray { _ in nil }
    // searchCookies' query, made once; the C++ prepared it at each search too.
    private let searchCookiesSQL = cookieJarString(
        "SELECT name, value, domain, path, expires, httponly, secure, session, sameSite FROM Cookie WHERE "
            + "(NOT ((session = 0) AND (expires < ?)))"
            + "AND (httponly = COALESCE(NULLIF(?, -1), httponly)) "
            + "AND (secure = COALESCE(NULLIF(?, -1), secure)) "
            + "AND (session = COALESCE(NULLIF(?, -1), session)) "
            + "AND ((domain = ?) OR (domain GLOB ?)) "
            + "ORDER BY length(path) DESC, lastupdated"
    )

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
        if !database.isOpen() {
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
        let owner = database.prepareStatementForString(cookieJarString("SELECT DISTINCT domain FROM Cookie;"))
        guard let statement = owner.get() else {
            return domains
        }
        while statement.step() == WebCore.curlCookieSQLiteRow {
            WebCore.curlCookieAddDomain(&domains, statement.columnText(0))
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
        if !isEnabled() || !database.isOpen() {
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

        let registrableDomain = cookieCodeUnits(WebCore.curlCookieRegistrableDomain(requestURL)) ?? []

        let owner = database.prepareStatementForString(searchCookiesSQL)
        guard let statement = owner.get() else {
            return result
        }

        let requestHostString = cookieString(requestHost)
        _ = statement.bindInt64(1, Int64(WTF.WallTime.now().secondsSinceEpoch().milliseconds()))
        _ = statement.bindInt(2, cookieQueryValue(httpOnly))
        _ = statement.bindInt(3, cookieQueryValue(secure))
        _ = statement.bindInt(4, cookieQueryValue(session))
        _ = statement.bindString(5, requestHostString)

        if WebCore.curlCookieHostIsIPAddress(requestHostString) || cookieFind(UInt16(UInt8(ascii: ".")), in: requestHost) == nil
            || registrableDomain.isEmpty
        {
            _ = statement.bindNull(6)
        } else {
            _ = statement.bindString(6, cookieString(cookieSubdomainGlobPrefix + registrableDomain))
        }

        result.isValid = true
        var count = 0
        while statement.step() == WebCore.curlCookieSQLiteRow {
            if count > Self.maxCookiesPerDomain {
                break
            }

            // The name, value and path are kept as the Strings the row holds; only the domain and path are read
            // as code units, to match them.
            var fields = ParsedCookieFields()
            let expires = Double(statement.columnInt64(4))
            fields.httpOnly = statement.columnInt(5) == 1
            fields.secure = statement.columnInt(6) == 1
            fields.session = statement.columnInt(7) == 1
            fields.sameSite = statement.columnInt(8)

            // A request from another site gets no Strict cookie, and a Lax one only for a safe top level navigation.
            if !sameSiteInfo.isSameSite {
                if fields.sameSite == cookieSameSiteStrict {
                    continue
                }
                if fields.sameSite == cookieSameSiteLax && (!sameSiteInfo.isTopSite || !sameSiteInfo.isSafeHTTPMethod) {
                    continue
                }
            }

            let storedDomain = statement.columnText(2)
            let storedDomainUnits = cookieCodeUnits(storedDomain)
            let domain = cookieASCIILowercase(storedDomainUnits)
            if !cookieDomainMatch(domain, requestHost) {
                continue
            }

            // RFC 6265, section 5.1.4, "Paths and Path-Match".
            let path = statement.columnText(3)
            let cookiePath = cookieCodeUnits(path) ?? []
            let isPathMatched =
                cookiePath == requestPath
                || (cookieStartsWith(requestPath, cookiePath) && cookieEndsWith(cookiePath, UInt16(UInt8(ascii: "/"))))
                || (cookieStartsWith(requestPath, cookiePath) && requestPath.count > cookiePath.count
                    && requestPath[cookiePath.count] == UInt16(UInt8(ascii: "/")))
            if !isPathMatched {
                continue
            }

            if expires != 0 {
                fields.expires = expires
            }
            let cookie = makeCookie(
                fields,
                name: statement.columnText(0),
                value: statement.columnText(1),
                domain: cookieLowercasedDomain(storedDomain, storedDomainUnits, domain),
                path: path
            )
            WebCore.curlCookieAppend(&result.cookies, cookie)
            count += 1
        }
        return result
    }

    @_expose(Cxx)
    func getAllCookies() -> WebCore.CurlCookieVector {
        var cookies = WebCore.CurlCookieVector()
        if !isEnabled() || !database.isOpen() {
            return cookies
        }

        let owner = database.prepareStatementForString(
            cookieJarString(
                "SELECT name, value, domain, path, expires, httponly, secure, session, sameSite FROM Cookie"
            )
        )
        guard let statement = owner.get() else {
            return cookies
        }

        while statement.step() == WebCore.curlCookieSQLiteRow {
            var fields = ParsedCookieFields()
            let storedDomain = statement.columnText(2)
            let storedDomainUnits = cookieCodeUnits(storedDomain)
            let domain = cookieLowercasedDomain(storedDomain, storedDomainUnits, cookieASCIILowercase(storedDomainUnits))
            let expires = Double(statement.columnInt64(4))
            if expires != 0 {
                fields.expires = expires
            }
            fields.httpOnly = statement.columnInt(5) == 1
            fields.secure = statement.columnInt(6) == 1
            fields.session = statement.columnInt(7) == 1
            fields.sameSite = statement.columnInt(8)
            let cookie = makeCookie(
                fields,
                name: statement.columnText(0),
                value: statement.columnText(1),
                domain: domain,
                path: statement.columnText(3)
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
        if !isEnabled() || !database.isOpen() {
            return false
        }

        if WebCore.curlCookieURLIsEmpty(url) || body.length() == 0 {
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
        if !isEnabled() || !database.isOpen() {
            return false
        }

        var urlUnits = cookieCodeUnits(url)
        if let units = urlUnits, cookieStartsWith(units, cookieDot) {
            urlUnits = Array(units.dropFirst())
        }

        let urlObject = WebCore.curlCookieURLFromString(cookieString(urlUnits))
        if WebCore.curlCookieURLIsValid(urlObject) {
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
        if !isEnabled() || !database.isOpen() {
            return false
        }

        let query: PreparedQuery = includeHTTPOnlyCookies ? .deleteCookiesByDomain : .deleteCookiesByDomainExceptHTTPOnly
        guard let statement = preparedStatement(query) else {
            return false
        }
        _ = statement.bindString(1, hostname)
        return checkSQLiteReturnCode(statement.step())
    }

    @_expose(Cxx)
    func deleteAllCookies() -> Bool {
        if !isEnabled() || !database.isOpen() {
            return false
        }
        do {
            try executeSQLStatement(database.prepareStatementForString(cookieJarString("DELETE FROM Cookie;")))
            return true
        } catch {
            return false
        }
    }

    // MARK: Opening and closing

    // Never nil: the owner makes its database when it is made, and nothing resets it.
    private var database: WebCore.SQLiteDatabase {
        guard let database = databaseOwner.get() else {
            fatalError("The cookie database owner holds no database")
        }
        return database
    }

    private func openDatabase() -> Bool {
        if database.isOpen() {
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

        if !WebCore.curlCookieOpenDatabase(database, databasePath) {
            logError(
                "Failed to open cookie database ",
                databasePath,
                cookieJarString(": "),
                database.lastErrorMessage()
            )
            throw Self.error(forSQLiteResult: database.lastError())
        }

        if existsDatabaseFile {
            try checkDatabaseValidity()
        }

        if !isOnMemory && !database.turnOnIncrementalAutoVacuum() {
            logError(
                "Unable to turn on incremental auto-vacuum (",
                WTF.String.number(Int64(database.lastError())),
                cookieJarString(" "),
                database.lastErrorMessage(),
                cookieJarString(")")
            )
        }

        if existsDatabaseFile {
            try verifySchemaVersion()
            try executeSQLStatement(
                database.prepareStatementForString(cookieJarString("DELETE FROM Cookie WHERE session = 1;"))
            )
        } else {
            let createStatements = [
                "CREATE TABLE IF NOT EXISTS Cookie ("
                    + "  name TEXT NOT NULL,"
                    + "  value TEXT,"
                    + "  domain TEXT NOT NULL,"
                    + "  path TEXT NOT NULL,"
                    + "  expires INTEGER NOT NULL,"
                    + "  size INTEGER NOT NULL,"
                    + "  session INTEGER NOT NULL,"
                    + "  httponly INTEGER NOT NULL DEFAULT 0,"
                    + "  secure INTEGER NOT NULL DEFAULT 0,"
                    + "  sameSite INTEGER NOT NULL DEFAULT 0,"
                    + "  lastupdated INTEGER NOT NULL DEFAULT CURRENT_TIMESTAMP, "
                    + "  UNIQUE(name, domain, path));",
                "CREATE INDEX IF NOT EXISTS domain_index ON Cookie(domain);",
                "CREATE INDEX IF NOT EXISTS path_index ON Cookie(path);",
                "PRAGMA user_version=" + Swift.String(Self.schemaVersion),
            ]
            for sql in createStatements {
                try executeSQLStatement(database.prepareStatementForString(cookieJarString(sql)))
            }
        }

        WebCore.curlCookieSetSynchronousNormal(database)

        for query in PreparedQuery.allCases {
            try keepPreparedStatement(query)
        }
    }

    private func closeDatabase() {
        if database.isOpen() {
            for index in statements.indices {
                statements[index] = nil
            }
            database.close()
        }
    }

    private static func primarySQLiteResultCode(_ code: Int32) -> Int32 {
        code & 0xFF
    }

    private static func error(forSQLiteResult code: Int32) -> DatabaseError {
        switch primarySQLiteResultCode(code) {
        case WebCore.curlCookieSQLiteCorrupt, WebCore.curlCookieSQLiteFormat, WebCore.curlCookieSQLiteNotADatabase:
            .corrupt
        default:
            .unavailable
        }
    }

    private static func error(forSchemaResult code: Int32) -> DatabaseError {
        if primarySQLiteResultCode(code) == WebCore.curlCookieSQLiteError {
            return .invalidSchema
        }
        return error(forSQLiteResult: code)
    }

    private func verifySchemaVersion() throws(DatabaseError) {
        let version = try readSchemaVersion()
        if version == Self.schemaVersion {
            if let code = prepareFailure(of: "SELECT sameSite FROM Cookie LIMIT 0") {
                logError("Failed to verify cookie database schema: ", database.lastErrorMessage())
                throw Self.error(forSchemaResult: code)
            }
            return
        }

        // The migration from each earlier schema version goes here, each falling through to the next.
        guard version == 1 else {
            logError("Unsupported cookie database version: ", WTF.String.number(Int64(version)))
            throw .invalidSchema
        }
        var transaction = WebCore.SQLiteTransaction(database, false)
        transaction.beginTransaction()
        if !transaction.inProgress() {
            throw Self.error(forSQLiteResult: database.lastError())
        }

        try executeSQLStatement(
            database.prepareStatementForString(
                cookieJarString("ALTER TABLE Cookie ADD COLUMN sameSite INTEGER NOT NULL DEFAULT 0")
            )
        )

        // Update version.
        try executeSQLStatement(
            database.prepareStatementForString(
                cookieJarString("PRAGMA user_version=" + Swift.String(Self.schemaVersion))
            )
        )
        transaction.commit()
        if transaction.inProgress() {
            logError("Failed to commit cookie database schema migration")
            throw Self.error(forSQLiteResult: database.lastError())
        }
    }

    // The statement that reads the version is gone when this returns, before the migration changes the schema.
    private func readSchemaVersion() throws(DatabaseError) -> Int32 {
        let owner = database.prepareStatementForString(cookieJarString("PRAGMA user_version"))
        guard let statement = owner.get() else {
            logError("Failed to prepare cookie database schema version query: ", database.lastErrorMessage())
            throw Self.error(forSchemaResult: database.lastError())
        }

        let resultCode = statement.step()
        if resultCode != WebCore.curlCookieSQLiteRow {
            logError("Failed to read cookie database schema version: ", database.lastErrorMessage())
            throw Self.error(forSQLiteResult: resultCode)
        }
        return statement.columnInt(0)
    }

    // SQLite's error code when the SQL does not prepare, else nil; the statement is not kept.
    private func prepareFailure(of sql: Swift.String) -> Int32? {
        let owner = database.prepareStatementForString(cookieJarString(sql))
        if owner.get() == nil {
            return database.lastError()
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
        return primaryCode == WebCore.curlCookieSQLiteOK || primaryCode == WebCore.curlCookieSQLiteDone
            || primaryCode == WebCore.curlCookieSQLiteRow
    }

    private func checkDatabaseValidity() throws(DatabaseError) {
        if let code = prepareFailure(
            of: "SELECT name, value, domain, path, expires, size, session, httponly, secure, lastupdated "
                + "FROM Cookie LIMIT 0"
        ) {
            logError("Failed to verify cookie database schema: ", database.lastErrorMessage())
            throw Self.error(forSchemaResult: code)
        }

        let owner = database.prepareStatementForString(cookieJarString("PRAGMA quick_check;"))
        guard let integrity = owner.get() else {
            logError("Failed to execute database integrity check")
            throw Self.error(forSchemaResult: database.lastError())
        }

        let resultCode = integrity.step()
        if resultCode != WebCore.curlCookieSQLiteRow {
            logError("Integrity quick_check step returned ", WTF.String.number(Int64(resultCode)))
            throw Self.error(forSQLiteResult: resultCode)
        }

        let columns = integrity.columnCount()
        if columns != 1 {
            logError(
                "Received ",
                WTF.String.number(Int64(columns)),
                cookieJarString(" columns performing integrity check, should be 1")
            )
            throw .corrupt
        }

        let resultText = integrity.columnText(0)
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

        let registrableDomain = cookieCodeUnits(WebCore.curlCookieRegistrableDomain(url)) ?? []
        guard let statement = preparedStatement(.checkExistsCookie) else {
            return false
        }

        if cookieIsIPAddress(host) || cookieFind(UInt16(UInt8(ascii: ".")), in: host) == nil || registrableDomain.isEmpty {
            _ = statement.bindString(1, hostString)
            _ = statement.bindNull(2)
        } else {
            _ = statement.bindString(1, cookieString(registrableDomain))
            _ = statement.bindString(2, cookieString(cookieSubdomainGlobPrefix + registrableDomain))
        }
        return statement.step() == WebCore.curlCookieSQLiteRow
    }

    private func hasHTTPOnlyCookie(name: CookieCodeUnits?, domain: CookieCodeUnits?, path: CookieCodeUnits?) -> Bool {
        guard let statement = preparedStatement(.checkExistsHTTPOnlyCookie) else {
            return false
        }
        _ = statement.bindString(1, cookieString(name))
        _ = statement.bindString(2, cookieString(domain))
        _ = statement.bindString(3, cookieString(path))
        return statement.step() == WebCore.curlCookieSQLiteRow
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
        if !isEnabled() || !database.isOpen() {
            return false
        }

        let expires = cookie.expires ?? 0
        // The expiry, milliseconds since the epoch, is compared with the monotonic clock, as the C++ does.
        if !cookie.session && expires / millisecondsPerSecond <= WTF.MonotonicTime.now().secondsSinceEpoch().value() {
            return deleteCookieInternal(name: cookie.name, domain: cookie.domain, path: cookie.path)
        }

        guard let statement = preparedStatement(.setCookie) else {
            return false
        }

        // FIXME: Some eviction policy when a domain goes over maxCookiesPerDomain.
        _ = statement.bindString(1, cookieString(cookie.name))
        _ = statement.bindString(2, cookieString(cookie.value))
        _ = statement.bindString(3, cookieString(cookie.domain))
        _ = statement.bindString(4, cookieString(cookie.path))
        _ = statement.bindInt64(5, cookie.session ? 0 : cookieExpiresAsInt64(expires))
        // A String's length is below 2^31, so it fits.
        _ = statement.bindInt(6, Int32(truncatingIfNeeded: (cookie.value ?? []).count))
        _ = statement.bindInt(7, cookie.session ? 1 : 0)
        _ = statement.bindInt(8, cookie.httpOnly ? 1 : 0)
        _ = statement.bindInt(9, cookie.secure ? 1 : 0)
        _ = statement.bindInt(10, cookie.sameSite)
        return checkSQLiteReturnCode(statement.step())
    }

    private func deleteCookieInternal(name: CookieCodeUnits?, domain: CookieCodeUnits?, path: CookieCodeUnits?) -> Bool {
        let hasPath = !(path ?? []).isEmpty
        guard let statement = preparedStatement(hasPath ? .deleteCookieByNameDomainPath : .deleteCookieByNameDomain) else {
            return false
        }
        _ = statement.bindString(1, cookieString(name))
        _ = statement.bindString(2, cookieString(domain))
        if hasPath {
            _ = statement.bindString(3, cookieString(path))
        }
        return checkSQLiteReturnCode(statement.step())
    }

    // MARK: Statements

    // The prepared statement, reset; nil when the database never opened, or the statement did not prepare. The C++
    // dereferenced a null statement there: this reports the statement as failed instead.
    private func preparedStatement(_ query: PreparedQuery) -> WebCore.SQLiteStatement? {
        guard let statement = statements[query.rawValue]?.get() else {
            return nil
        }
        _ = statement.reset()
        return statement
    }

    private func keepPreparedStatement(_ query: PreparedQuery) throws(DatabaseError) {
        let owner = database.prepareStatementForString(cookieJarString(query.sql))
        if owner.get() == nil {
            let error = database.lastError()
            _ = checkSQLiteReturnCode(error)
            logError("Failed to prepare cookie database statement: ", database.lastErrorMessage())
            throw Self.error(forSchemaResult: error)
        }
        statements[query.rawValue] = consume owner
    }

    // A statement that did not prepare fails.
    private func executeSQLStatement(_ owner: consuming WebCore.SQLiteStatementOwner) throws(DatabaseError) {
        guard let statement = owner.get() else {
            let error = database.lastError()
            _ = checkSQLiteReturnCode(error)
            logError("Failed to prepare sql statement with error: ", database.lastErrorMessage())
            throw Self.error(forSchemaResult: error)
        }

        let code = statement.step()
        if !checkSQLiteReturnCode(code) {
            logError("Failed to execute SQL error: ", database.lastErrorMessage())
            throw Self.error(forSchemaResult: code)
        }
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
