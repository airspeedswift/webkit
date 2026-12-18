/*
 * Copyright (C) 2026 Apple Inc. All rights reserved.
 *
 * Redistribution and use in source and binary forms, with or without
 * modification, are permitted provided that the following conditions
 * are met:
 * 1. Redistributions of source code must retain the above copyright
 *    notice, this list of conditions and the following disclaimer.
 * 2. Redistributions in binary form must reproduce the above copyright
 *    notice, this list of conditions and the following disclaimer in the
 *    documentation and/or other materials provided with the distribution.
 *
 * THIS SOFTWARE IS PROVIDED BY APPLE INC. AND ITS CONTRIBUTORS ``AS IS''
 * AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO,
 * THE IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR
 * PURPOSE ARE DISCLAIMED. IN NO EVENT SHALL APPLE INC. OR ITS CONTRIBUTORS
 * BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR
 * CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF
 * SUBSTITUTE GOODS OR SERVICES; LOSS OF USE, DATA, OR PROFITS; OR BUSINESS
 * INTERRUPTION) HOWEVER CAUSED AND ON ANY THEORY OF LIABILITY, WHETHER IN
 * CONTRACT, STRICT LIABILITY, OR TORT (INCLUDING NEGLIGENCE OR OTHERWISE)
 * ARISING IN ANY WAY OUT OF THE USE OF THIS SOFTWARE, EVEN IF ADVISED OF
 * THE POSSIBILITY OF SUCH DAMAGE.
 */

#pragma once

#include <span>
#include <wtf/Markable.h>
#include <wtf/Ref.h>
#include <wtf/SwiftBridging.h>
#include <wtf/TZoneMalloc.h>
#include <wtf/ThreadSafeRefCounted.h>
#include <wtf/UniqueRef.h>
#include <wtf/Vector.h>
#include <wtf/text/WTFString.h>

namespace WebCore {

class SQLiteBlobLoan;
class SQLiteDatabase;
class SQLiteStatement;
class SQLiteTransaction;

struct SQLiteStatementHandle {
    uint32_t slot { 0 };
    uint64_t generation { 0 };
};

// A transaction or a savepoint, valid until the connection closes or reopens.
struct SQLiteTransactionHandle {
    uint64_t id { 0 };
    uint64_t openEpoch { 0 };
};

enum class SQLiteScalarKind : uint8_t { Null, Integer, Real };

struct SQLiteScalar {
    SQLiteScalarKind kind { SQLiteScalarKind::Null };
    int64_t integer { 0 };
    double real { 0 };
};

enum class SQLiteConnectionOpenMode : uint8_t { ReadOnly, ReadWrite, ReadWriteCreate };
enum class SQLiteCanSuspendWhileLocked : bool { No, Yes };
enum class SQLiteFileProtectionCompleteUntilFirstUserAuthentication : bool { No, Yes };

// How bindText binds a string: as text, or as its UTF-16 code units in a blob.
enum class SQLiteTextKind : uint8_t { Text, UTF16Blob };

// An SQLiteDatabase that Swift reaches only through handles, each checked: every member is safe for any argument,
// in any order. A member traps while SQLite is running a call it made, or while a column blob is lent out.
class SQLiteConnection final : public ThreadSafeRefCounted<SQLiteConnection> {
    WTF_MAKE_TZONE_ALLOCATED_EXPORT(SQLiteConnection, WEBCORE_EXPORT);
public:
    WEBCORE_EXPORT static Ref<SQLiteConnection> create();
    WEBCORE_EXPORT ~SQLiteConnection();

    // Initializes SQLite on the calling thread, without the main-thread hop open() makes on Darwin.
    // Never while sqlite3_config may run.
    SWIFT_UNAVAILABLE_IN_SWIFT WEBCORE_EXPORT static int initializeSQLiteOnCurrentThread();

    WEBCORE_EXPORT int open(const String& path, SQLiteConnectionOpenMode, SQLiteCanSuspendWhileLocked, SQLiteFileProtectionCompleteUntilFirstUserAuthentication);
    WEBCORE_EXPORT int close();
    WEBCORE_EXPORT bool isOpen() const;
    void interrupt();

    WEBCORE_EXPORT SQLiteStatementHandle prepare(const String& sql);
    WEBCORE_EXPORT SQLiteStatementHandle borrowCached(uint64_t keyTypeID, uint32_t caseIndex);
    WEBCORE_EXPORT SQLiteStatementHandle prepareCached(uint64_t keyTypeID, uint32_t caseIndex, const String& sql);
    WEBCORE_EXPORT void endUse(SQLiteStatementHandle);
    WEBCORE_EXPORT int step(SQLiteStatementHandle);
    WEBCORE_EXPORT int reset(SQLiteStatementHandle);
    WEBCORE_EXPORT String expandedSQL(SQLiteStatementHandle);
    WEBCORE_EXPORT int execute(const String& sql);

    int bindScalar(SQLiteStatementHandle, int index, SQLiteScalar);
    WEBCORE_EXPORT int bindText(SQLiteStatementHandle, int index, const String&, SQLiteTextKind);
    int bindBlob(SQLiteStatementHandle, int index, NOESCAPE std::span<const uint8_t>);

    WEBCORE_EXPORT SQLiteScalar columnScalar(SQLiteStatementHandle, int column, SQLiteScalarKind);
    WEBCORE_EXPORT String columnText(SQLiteStatementHandle, int column);
    bool isColumnNull(SQLiteStatementHandle, int column);
    String columnBlobAsUTF16String(SQLiteStatementHandle, int column);
    // Until the loan is destroyed, every other member but a further loan traps.
    SQLiteBlobLoan lendColumnBlob(SQLiteStatementHandle, int column);
    WEBCORE_EXPORT SQLiteBlobLoan lendRowBlobs(SQLiteStatementHandle);

    WEBCORE_EXPORT SQLiteTransactionHandle beginTransaction(bool immediate);
    WEBCORE_EXPORT int commit(SQLiteTransactionHandle);
    int rollback(SQLiteTransactionHandle);
    WEBCORE_EXPORT bool transactionInProgress() const;
    WEBCORE_EXPORT bool wasRolledBackBySQLite(SQLiteTransactionHandle) const;
    SQLiteTransactionHandle createSavepoint();
    int endSavepoint(SQLiteTransactionHandle, bool rollingBack);

    void clearAllTables();
    int changes();
    WEBCORE_EXPORT int64_t lastInsertRowID();
    void releaseMemory();

    WEBCORE_EXPORT int lastError();
    String lastErrorMessage();
    WEBCORE_EXPORT static String errorString(int resultCode);

    // C++ users open and close the database only through this connection, because the statements it hands out are checked against each open.
    SWIFT_UNAVAILABLE_IN_SWIFT SQLiteDatabase& database() { return m_database.get(); }

private:
    friend class SQLiteBlobLoan;
    struct Slot {
        std::unique_ptr<SQLiteStatement> statement;
        unsigned bindParameterCount { 0 };
        std::optional<bool> readonlyWhileStepping;
        uint16_t rowColumnCount { 0 };
        uint64_t generation { 0 };
        unsigned loanCount { 0 };
        bool isCached { false };
        bool isBorrowed { false };
        bool hasRow { false };
    };

    SQLiteConnection();

    enum class AllowLoans : bool { No, Yes };
    void checkEntry(AllowLoans allowLoans = AllowLoans::No) const { RELEASE_ASSERT(!(m_insideSQLite | (allowLoans == AllowLoans::Yes ? 0 : m_loanCount))); }
    Slot& resolve(SQLiteStatementHandle, AllowLoans = AllowLoans::No);
    size_t cachedKeyTypeIndex(uint64_t keyTypeID) const { return m_cachedKeyTypes.findIf([&](auto& keyType) { return keyType.first == keyTypeID; }); }
    SQLiteStatement* rowStatement(SQLiteStatementHandle, int column, AllowLoans = AllowLoans::No);
    std::span<const uint8_t> rowBlob(SQLiteStatementHandle, int column);
    void endBlobLoan(SQLiteStatementHandle);
    template<typename Bind> int bind(SQLiteStatementHandle, int index, const Bind&);
    std::unique_ptr<SQLiteStatement> prepareStatement(const String& sql);
    SQLiteStatementHandle borrow(unsigned slotIndex);
    bool isCurrent(SQLiteTransactionHandle) const;

    const UniqueRef<SQLiteDatabase> m_database;
    std::unique_ptr<SQLiteTransaction> m_transaction;
    Vector<Slot> m_slots;
    // Per key type, by case index: the cached statement's slot index, if there is one.
    Vector<std::pair<uint64_t, Vector<Markable<unsigned>>>> m_cachedKeyTypes;
    uint64_t m_nextGeneration { 0 };
    uint64_t m_openEpoch { 0 };
    uint64_t m_transactionID { 0 };
    uint64_t m_lastTransactionHandleID { 0 };
    unsigned m_adHocSlotCount { 0 };
    unsigned m_loanCount { 0 };
    // Set around every call into SQLite. Members do not protect the connection, so no callback SQLite makes may reach
    // Swift or release a reference to it; a callback that could must hold a Ref around the calls that can run it.
    bool m_insideSQLite { false };
} DERIVED_CLASS_SWIFT_SHARED_REFERENCE(.ref, .deref);

class SQLiteBlobLoan {
public:
    SQLiteBlobLoan(SQLiteBlobLoan&& other)
        : m_connection(WTF::move(other.m_connection))
        , m_handle(std::exchange(other.m_handle, { }))
        , m_column(other.m_column)
    {
    }
    SQLiteBlobLoan(const SQLiteBlobLoan&) = delete;
    SQLiteBlobLoan& operator=(const SQLiteBlobLoan&) = delete;
    SQLiteBlobLoan& operator=(SQLiteBlobLoan&&) = delete;
    WEBCORE_EXPORT ~SQLiteBlobLoan();

    WEBCORE_EXPORT std::span<const uint8_t> span() const LIFETIME_BOUND;
    // Any column of the current row, for a loan from lendRowBlobs.
    WEBCORE_EXPORT std::span<const uint8_t> span(int column) const LIFETIME_BOUND;

private:
    friend class SQLiteConnection;

    SQLiteBlobLoan(SQLiteConnection& connection, SQLiteStatementHandle handle, int column)
        : m_connection(connection)
        , m_handle(handle)
        , m_column(column)
    {
    }

    // A stored loan can outlive the Swift database object.
    Ref<SQLiteConnection> m_connection;
    SQLiteStatementHandle m_handle;
    int m_column;
} SWIFT_NONCOPYABLE;

} // namespace WebCore
