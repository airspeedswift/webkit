//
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

public import WebCore_Private.Core.SQLiteConnection
#if canImport(SQLite3)
internal import SQLite3
#else
internal import WebCore_Private.Core.SQLiteDatabase // Its <sqlite3.h> gives the SQLITE_ codes, off Apple not a module of its own.
#endif

// MARK: - Transactions

/// When a transaction takes its lock.
@_spi(SQLite)
@_expose(!Cxx)
public enum SQLiteTransactionKind {
    /// At the first read or write.
    case deferred
    /// At the start.
    case immediate
}

extension SQLiteDatabase {
    /// Runs the body in a transaction.
    ///
    /// It commits when the body returns and rolls back when it throws, and throws when the commit fails.
    public func transaction<Value>(
        _ kind: SQLiteTransactionKind = .deferred,
        _ body: () throws(SQLiteError) -> Value
    ) throws(SQLiteError) -> Value {
        let transaction = try beginTransaction(kind)
        let value = try body()
        try transaction.commit()
        return value
    }

    /// Runs the body inside the transaction in progress if there is one, and otherwise in a new transaction.
    public func transactionIfNeeded<Value>(
        _ kind: SQLiteTransactionKind = .deferred,
        _ body: () throws(SQLiteError) -> Value
    ) throws(SQLiteError) -> Value {
        if transactionInProgress {
            return try body()
        }
        return try transaction(kind, body)
    }

    /// Begins a transaction, which rolls back when it ends uncommitted.
    public func beginTransaction(_ kind: SQLiteTransactionKind = .deferred) throws(SQLiteError) -> SQLiteOpenTransaction {
        let handle = connection.beginTransaction(kind == .immediate)
        if handle.id == 0 {
            throw SQLiteError(refusedBy: connection)
        }
        return SQLiteOpenTransaction(self, handle)
    }

    /// Creates a savepoint, which is rolled back to and released when it ends unreleased.
    public func beginSavepoint() throws(SQLiteError) -> SQLiteSavepoint {
        let handle = connection.createSavepoint()
        if handle.id == 0 {
            throw SQLiteError(refusedBy: connection)
        }
        return SQLiteSavepoint(self, handle)
    }
}

// A transaction whose handle the caller keeps, across calls, until it commits or rolls back.
extension SQLiteDatabase {
    /// Begins a transaction and returns its handle, which has id 0 when none began.
    public func beginKeptTransaction(_ kind: SQLiteTransactionKind = .deferred) -> WebCore.SQLiteTransactionHandle {
        connection.beginTransaction(kind == .immediate)
    }

    /// Commits the transaction, and rolls it back when the commit fails.
    public func commitKeptTransaction(_ handle: WebCore.SQLiteTransactionHandle) throws(SQLiteError) {
        let result = connection.commit(handle)
        if result != SQLITE_OK {
            let error = SQLiteError(result, connection)
            _ = connection.rollback(handle)
            throw error
        }
    }

    /// Rolls the transaction back.
    public func rollbackKeptTransaction(_ handle: WebCore.SQLiteTransactionHandle) {
        _ = connection.rollback(handle)
    }

    /// Whether SQLite rolled the transaction back by itself.
    @inlinable
    public func wasRolledBackBySQLite(_ handle: WebCore.SQLiteTransactionHandle) -> Bool {
        connection.wasRolledBackBySQLite(handle)
    }

    /// Creates a savepoint and returns its handle, which has id 0 when none began.
    public func beginKeptSavepoint() -> WebCore.SQLiteTransactionHandle {
        connection.createSavepoint()
    }

    /// Releases the savepoint.
    public func releaseKeptSavepoint(_ handle: WebCore.SQLiteTransactionHandle) throws(SQLiteError) {
        let rollingBack = false
        try SQLiteError.check(connection.endSavepoint(handle, rollingBack), connection)
    }

    /// Rolls back to the savepoint, and releases it.
    public func rollbackKeptSavepoint(_ handle: WebCore.SQLiteTransactionHandle) throws(SQLiteError) {
        let rollingBack = true
        try SQLiteError.check(connection.endSavepoint(handle, rollingBack), connection)
    }
}

/// A transaction, rolled back when it ends uncommitted.
///
/// A commit after the database closed, reopened or ended it fails.
@_spi(SQLite)
@_expose(!Cxx)
public struct SQLiteOpenTransaction: ~Copyable {
    private let database: SQLiteDatabase
    private var handle: WebCore.SQLiteTransactionHandle?

    fileprivate init(_ database: SQLiteDatabase, _ handle: WebCore.SQLiteTransactionHandle) {
        self.database = database
        self.handle = handle
    }

    deinit {
        if let handle {
            database.rollbackKeptTransaction(handle)
        }
    }

    /// Commits the transaction, and rolls it back when the commit fails.
    public consuming func commit() throws(SQLiteError) {
        guard let handle = handle.take() else {
            return
        }
        try database.commitKeptTransaction(handle)
    }

    /// Rolls the transaction back.
    public consuming func rollback() {
        // The deinit rolls back.
    }
}

/// A savepoint, rolled back to and released when it ends unreleased.
@_spi(SQLite)
@_expose(!Cxx)
public struct SQLiteSavepoint: ~Copyable {
    private let database: SQLiteDatabase
    private var handle: WebCore.SQLiteTransactionHandle?

    fileprivate init(_ database: SQLiteDatabase, _ handle: WebCore.SQLiteTransactionHandle) {
        self.database = database
        self.handle = handle
    }

    deinit {
        if let handle {
            try? database.rollbackKeptSavepoint(handle)
        }
    }

    /// Releases the savepoint, and rolls back to it when the release fails.
    public consuming func release() throws(SQLiteError) {
        guard let handle = handle.take() else {
            return
        }
        do throws(SQLiteError) {
            try database.releaseKeptSavepoint(handle)
        } catch {
            try? database.rollbackKeptSavepoint(handle)
            throw error
        }
    }

    /// Rolls back to the savepoint, and releases it.
    public consuming func rollback() throws(SQLiteError) {
        guard let handle = handle.take() else {
            return
        }
        try database.rollbackKeptSavepoint(handle)
    }
}
