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

#include "config.h"
#include "SQLiteConnection.h"

#include "Logging.h"
#include "SQLiteDatabase.h"
#include "SQLiteDatabaseTracker.h"
#include "SQLiteExtras.h"
#include "SQLiteStatement.h"
#include "SQLiteTransaction.h"
#include <sqlite3.h>
#include <wtf/SetForScope.h>
#include <wtf/TZoneMallocInlines.h>
#include <wtf/text/MakeString.h>

namespace WebCore {

WTF_MAKE_TZONE_ALLOCATED_IMPL(SQLiteConnection);

static_assert(static_cast<uint8_t>(SQLiteConnectionOpenMode::ReadOnly) == static_cast<uint8_t>(SQLiteDatabase::OpenMode::ReadOnly));
static_assert(static_cast<uint8_t>(SQLiteConnectionOpenMode::ReadWrite) == static_cast<uint8_t>(SQLiteDatabase::OpenMode::ReadWrite));
static_assert(static_cast<uint8_t>(SQLiteConnectionOpenMode::ReadWriteCreate) == static_cast<uint8_t>(SQLiteDatabase::OpenMode::ReadWriteCreate));

static_assert(!SQLITE_OK, "SQLiteError.ok in SwiftSQLiteDatabase.swift names this as a literal");
static_assert(SQLITE_ROW == 100 && SQLITE_DONE == 101, "SQLiteError.row and SQLiteError.done in SwiftSQLiteDatabase.swift name these as literals");
static_assert(StringImpl::isValidLength<char16_t>(2147483635), "SQLiteJSONArrayBuilder's maximumUnitCount in SwiftSQLiteStatement.swift names this unit count as a literal");
static_assert(WTF::isValidCapacityForVector<char8_t>(2147483645), "SQLiteJSONArrayBuilder's maximumByteCount in SwiftSQLiteStatement.swift names this byte count as a literal");
static_assert(2147483645 <= std::numeric_limits<int>::max(), "SQLiteJSONArrayBuilder's maximumByteCount in SwiftSQLiteStatement.swift names this byte count as a literal");
static_assert(!std::is_trivially_destructible_v<SQLiteBlobLoan>);

static constexpr unsigned maximumAdHocSlotCount = 1024;
static constexpr unsigned maximumCachedCaseCount = 1024;
// Each connection mints generations from a range it takes from a process-wide counter, so no two borrows share one.
static constexpr uint64_t generationRangeSize = 1 << 20;

// MARK: - Lifetime

Ref<SQLiteConnection> SQLiteConnection::create()
{
    return adoptRef(*new SQLiteConnection);
}

SQLiteConnection::SQLiteConnection()
    : m_database(makeUniqueRef<SQLiteDatabase>())
{
    m_database->disableThreadingChecks();
}

SQLiteConnection::~SQLiteConnection()
{
    // The members destroyed after this body finalize statements and close the database, which are calls into SQLite.
    m_insideSQLite = true;
}

int SQLiteConnection::open(const String& path, SQLiteConnectionOpenMode mode, SQLiteCanSuspendWhileLocked canSuspendWhileLocked, SQLiteFileProtectionCompleteUntilFirstUserAuthentication fileProtectionCompleteUntilFirstUserAuthentication)
{
    if (int result = close(); result != SQLITE_OK)
        return result;
    ++m_openEpoch;
    OptionSet<SQLiteDatabase::OpenOptions> options;
    if (canSuspendWhileLocked == SQLiteCanSuspendWhileLocked::Yes)
        options.add(SQLiteDatabase::OpenOptions::CanSuspendWhileLocked);
#if PLATFORM(IOS_FAMILY)
    m_database->m_additionalOpenFlags = fileProtectionCompleteUntilFirstUserAuthentication == SQLiteFileProtectionCompleteUntilFirstUserAuthentication::Yes ? SQLITE_OPEN_FILEPROTECTION_COMPLETEUNTILFIRSTUSERAUTHENTICATION : 0;
#else
    UNUSED_PARAM(fileProtectionCompleteUntilFirstUserAuthentication);
#endif
    SetForScope inside { m_insideSQLite, true };
    bool opened = m_database->open(path, static_cast<SQLiteDatabase::OpenMode>(mode), options);
    if (opened)
        return SQLITE_OK;
    int error = m_database->lastError();
    return error == SQLITE_OK ? SQLITE_ERROR : error;
}

int SQLiteConnection::close()
{
    checkEntry();
    if (m_slots.containsIf([](auto& slot) { return slot.isBorrowed; }))
        return SQLITE_BUSY;
    SetForScope inside { m_insideSQLite, true };
    for (auto& slot : m_slots)
        slot.statement = nullptr;
    m_transaction = nullptr;
    ++m_openEpoch;
    m_database->close();
    return SQLITE_OK;
}

bool SQLiteConnection::isOpen() const
{
    checkEntry();
    return m_database->isOpen();
}

void SQLiteConnection::interrupt()
{
    m_database->interrupt();
}

// MARK: - Statements

auto SQLiteConnection::resolve(SQLiteStatementHandle handle, AllowLoans allowLoans) -> Slot&
{
    checkEntry(allowLoans);
    RELEASE_ASSERT(handle.slot < m_slots.size());
    auto& slot = m_slots[handle.slot];
    RELEASE_ASSERT(slot.statement && slot.isBorrowed && slot.generation == handle.generation);
    return slot;
}

std::unique_ptr<SQLiteStatement> SQLiteConnection::prepareStatement(const String& sql)
{
    SetForScope inside { m_insideSQLite, true };
    return m_database->prepareStatementSlow(sql);
}

SQLiteStatementHandle SQLiteConnection::borrow(unsigned slotIndex)
{
    auto& slot = m_slots[slotIndex];
    RELEASE_ASSERT(!slot.isBorrowed);
    if (!(m_nextGeneration & (generationRangeSize - 1))) {
        static std::atomic<uint64_t> lastGenerationRange;
        uint64_t range = ++lastGenerationRange;
        RELEASE_ASSERT(range < std::numeric_limits<uint64_t>::max() / generationRangeSize);
        m_nextGeneration = range * generationRangeSize + 1;
    }
    slot.generation = m_nextGeneration++;
    slot.isBorrowed = true;
    slot.hasRow = false;
    slot.rowColumnCount = 0;
    return { slotIndex, slot.generation };
}

SQLiteStatementHandle SQLiteConnection::prepare(const String& sql)
{
    checkEntry();
    if (!m_database->isOpen())
        return { };
    auto statement = prepareStatement(sql);
    if (!statement)
        return { };
    size_t slotIndex = m_slots.findIf([](auto& slot) {
        return !slot.isCached && !slot.statement;
    });
    if (slotIndex == notFound) {
        RELEASE_ASSERT(m_adHocSlotCount++ < maximumAdHocSlotCount);
        slotIndex = m_slots.size();
        m_slots.constructAndAppend();
    }
    m_slots[slotIndex].bindParameterCount = statement->bindParameterCount();
    m_slots[slotIndex].statement = WTF::move(statement);
    return borrow(static_cast<unsigned>(slotIndex));
}

SQLiteStatementHandle SQLiteConnection::borrowCached(uint64_t keyTypeID, uint32_t caseIndex)
{
    checkEntry();
    size_t index = cachedKeyTypeIndex(keyTypeID);
    Markable<unsigned> cachedSlot = index != notFound && caseIndex < m_cachedKeyTypes[index].second.size() ? m_cachedKeyTypes[index].second[caseIndex] : Markable<unsigned> { };
    if (!m_database->isOpen() || !cachedSlot || !m_slots[*cachedSlot].statement)
        return { };
    return borrow(*cachedSlot);
}

SQLiteStatementHandle SQLiteConnection::prepareCached(uint64_t keyTypeID, uint32_t caseIndex, const String& sql)
{
    checkEntry();
    if (!m_database->isOpen() || caseIndex >= maximumCachedCaseCount)
        return { };
    size_t index = cachedKeyTypeIndex(keyTypeID);
    if (index == notFound) {
        index = m_cachedKeyTypes.size();
        m_cachedKeyTypes.append({ keyTypeID, { } });
    }
    auto& cachedSlots = m_cachedKeyTypes[index].second;
    while (cachedSlots.size() <= caseIndex)
        cachedSlots.constructAndAppend();
    if (!cachedSlots[caseIndex]) {
        cachedSlots[caseIndex] = static_cast<unsigned>(m_slots.size());
        m_slots.append(Slot { .isCached = true });
    }
    unsigned slotIndex = *cachedSlots[caseIndex];
    if (!m_slots[slotIndex].statement) {
        auto statement = prepareStatement(sql);
        if (!statement)
            return { };
        m_slots[slotIndex].bindParameterCount = statement->bindParameterCount();
        m_slots[slotIndex].statement = WTF::move(statement);
    }
    return borrow(slotIndex);
}

void SQLiteConnection::endUse(SQLiteStatementHandle handle)
{
    auto& slot = resolve(handle);
    slot.isBorrowed = false;
    slot.hasRow = false;
    slot.rowColumnCount = 0;
    SetForScope inside { m_insideSQLite, true };
    if (slot.isCached)
        slot.statement->reset();
    else
        slot.statement = nullptr;
}

int SQLiteConnection::step(SQLiteStatementHandle handle)
{
    auto& slotBefore = resolve(handle);
    auto& statement = *slotBefore.statement;
    bool hadRow = slotBefore.hasRow;
    auto readonlyWhileStepping = hadRow ? slotBefore.readonlyWhileStepping : std::nullopt;
    if (!m_database->isOpen())
        return SQLITE_MISUSE;
    int result;
    std::optional<bool> readonly;
    {
        SetForScope inside { m_insideSQLite, true };
        // The body of SQLiteStatement::step.
        Locker databaseLock { m_database->databaseMutex() };

        // If we're not within a transaction and we call sqlite3_step(), SQLite will implicitly create a transaction for us.
        // In such case, we should bump our transaction count to reflect that.
        std::optional<SQLiteTransactionInProgressAutoCounter> transactionCounter;
        if (!m_database->transactionInProgress()) {
            readonly = readonlyWhileStepping ? *readonlyWhileStepping : !!sqlite3_stmt_readonly(statement.m_statement);
            ASSERT(!readonlyWhileStepping || *readonly == !!sqlite3_stmt_readonly(statement.m_statement));
            if (!*readonly)
                transactionCounter.emplace();
        }

        result = sqlite3_step(statement.m_statement);
        if (result != SQLITE_DONE && result != SQLITE_ROW)
            LOG(SQLDatabase, "sqlite3_step failed (%i)\nError - %s", result, sqlite3_errmsg(m_database->sqlite3Handle()));
    }
    auto& slot = resolve(handle);
    slot.hasRow = result == SQLITE_ROW;
    slot.rowColumnCount = slot.hasRow ? static_cast<uint16_t>(sqlite3_data_count(slot.statement->m_statement)) : 0;
    if (!hadRow)
        slot.readonlyWhileStepping = std::nullopt;
    else if (readonly)
        slot.readonlyWhileStepping = readonly;
    return result;
}

int SQLiteConnection::reset(SQLiteStatementHandle handle)
{
    auto& slot = resolve(handle);
    slot.hasRow = false;
    slot.rowColumnCount = 0;
    if (!m_database->isOpen())
        return SQLITE_MISUSE;
    SetForScope inside { m_insideSQLite, true };
    return slot.statement->reset();
}

String SQLiteConnection::expandedSQL(SQLiteStatementHandle handle)
{
    auto& slot = resolve(handle);
    char* sql = sqlite3_expanded_sql(slot.statement->m_statement);
    if (!sql)
        return { };
    auto result = String::fromUTF8(sql);
    sqlite3_free(sql);
    return result;
}

int SQLiteConnection::execute(const String& sql)
{
    checkEntry();
    if (!m_database->isOpen())
        return SQLITE_MISUSE;
    SetForScope inside { m_insideSQLite, true };
    return m_database->executeSlow(sql);
}

// MARK: - Values

template<typename Bind>
int SQLiteConnection::bind(SQLiteStatementHandle handle, int index, const Bind& bindValue)
{
    auto& slot = resolve(handle);
    if (!m_database->isOpen())
        return SQLITE_MISUSE;
    if (index < 1 || static_cast<unsigned>(index) > slot.bindParameterCount)
        return SQLITE_RANGE;
    return bindValue(*slot.statement);
}

int SQLiteConnection::bindScalar(SQLiteStatementHandle handle, int index, SQLiteScalar value)
{
    return bind(handle, index, [&](SQLiteStatement& statement) {
        switch (value.kind) {
        case SQLiteScalarKind::Null:
            return statement.bindNull(index);
        case SQLiteScalarKind::Integer:
            return statement.bindInt64(index, value.integer);
        case SQLiteScalarKind::Real:
            return statement.bindDouble(index, value.real);
        }
        return SQLITE_MISUSE;
    });
}

int SQLiteConnection::bindText(SQLiteStatementHandle handle, int index, const String& text, SQLiteTextKind kind)
{
    return bind(handle, index, [&](SQLiteStatement& statement) {
        return kind == SQLiteTextKind::Text ? statement.bindText(index, text) : statement.bindBlob(index, text);
    });
}

int SQLiteConnection::bindBlob(SQLiteStatementHandle handle, int index, NOESCAPE std::span<const uint8_t> bytes)
{
    return bind(handle, index, [&](SQLiteStatement& statement) {
        return statement.bindBlob(index, bytes);
    });
}

SQLiteStatement* SQLiteConnection::rowStatement(SQLiteStatementHandle handle, int column, AllowLoans allowLoans)
{
    auto& slot = resolve(handle, allowLoans);
    ASSERT(!m_database->isOpen() || !slot.hasRow || slot.rowColumnCount == sqlite3_data_count(slot.statement->m_statement));
    if (!m_database->isOpen() || !slot.hasRow || column < 0 || column >= slot.rowColumnCount)
        return nullptr;
    return slot.statement.get();
}

std::span<const uint8_t> SQLiteConnection::rowBlob(SQLiteStatementHandle handle, int column)
{
    CheckedPtr statement = rowStatement(handle, column, AllowLoans::Yes);
    return statement ? sqliteColumnBlob(statement->m_statement, column) : std::span<const uint8_t> { };
}

SQLiteScalar SQLiteConnection::columnScalar(SQLiteStatementHandle handle, int column, SQLiteScalarKind kind)
{
    CheckedPtr statement = rowStatement(handle, column);
    if (!statement)
        return { };
    switch (kind) {
    case SQLiteScalarKind::Null:
        break;
    case SQLiteScalarKind::Integer:
        return { kind, sqlite3_column_int64(statement->m_statement, column), 0 };
    case SQLiteScalarKind::Real:
        return { kind, 0, sqlite3_column_double(statement->m_statement, column) };
    }
    return { };
}

String SQLiteConnection::columnText(SQLiteStatementHandle handle, int column)
{
    CheckedPtr statement = rowStatement(handle, column);
    return statement ? sqliteColumnText(statement->m_statement, column) : String();
}

bool SQLiteConnection::isColumnNull(SQLiteStatementHandle handle, int column)
{
    CheckedPtr statement = rowStatement(handle, column);
    return statement && sqlite3_column_type(statement->m_statement, column) == SQLITE_NULL;
}

String SQLiteConnection::columnBlobAsUTF16String(SQLiteStatementHandle handle, int column)
{
    CheckedPtr statement = rowStatement(handle, column);
    return statement ? statement->columnBlobAsString(column) : String();
}

SQLiteBlobLoan SQLiteConnection::lendColumnBlob(SQLiteStatementHandle handle, int column)
{
    auto& slot = resolve(handle, AllowLoans::Yes);
    ++slot.loanCount;
    ++m_loanCount;
    return { *this, handle, column };
}

SQLiteBlobLoan SQLiteConnection::lendRowBlobs(SQLiteStatementHandle handle)
{
    return lendColumnBlob(handle, -1);
}

void SQLiteConnection::endBlobLoan(SQLiteStatementHandle handle)
{
    auto& slot = resolve(handle, AllowLoans::Yes);
    RELEASE_ASSERT(slot.loanCount);
    --slot.loanCount;
    --m_loanCount;
}

SQLiteBlobLoan::~SQLiteBlobLoan()
{
    if (m_handle.generation)
        m_connection->endBlobLoan(m_handle);
}

std::span<const uint8_t> SQLiteBlobLoan::span() const LIFETIME_BOUND
{
    return span(m_column);
}

std::span<const uint8_t> SQLiteBlobLoan::span(int column) const LIFETIME_BOUND
{
    // A Span with no base address must not reach a C++ span parameter on a toolchain that traps on it.
    static constexpr std::array<uint8_t, 1> emptyBlob { };
    auto blob = m_handle.generation ? m_connection->rowBlob(m_handle, column) : std::span<const uint8_t> { };
    return blob.empty() ? std::span<const uint8_t> { emptyBlob }.first(0) : blob;
}

// MARK: - Transactions

bool SQLiteConnection::isCurrent(SQLiteTransactionHandle handle) const
{
    return m_transaction && handle.id == m_transactionID && handle.openEpoch == m_openEpoch && m_database->isOpen();
}

SQLiteTransactionHandle SQLiteConnection::beginTransaction(bool immediate)
{
    checkEntry();
    if (!m_database->isOpen() || m_database->transactionInProgress())
        return { };
    auto transaction = makeUnique<SQLiteTransaction>(m_database.get(), !immediate);
    {
        SetForScope inside { m_insideSQLite, true };
        transaction->begin();
    }
    if (!transaction->inProgress())
        return { };
    m_transaction = WTF::move(transaction);
    m_transactionID = ++m_lastTransactionHandleID;
    return { m_transactionID, m_openEpoch };
}

int SQLiteConnection::commit(SQLiteTransactionHandle handle)
{
    checkEntry();
    if (!isCurrent(handle))
        return SQLITE_MISUSE;
    {
        SetForScope inside { m_insideSQLite, true };
        m_transaction->commit();
    }
    if (m_transaction->inProgress())
        return lastError();
    m_transaction = nullptr;
    return SQLITE_OK;
}

int SQLiteConnection::rollback(SQLiteTransactionHandle handle)
{
    checkEntry();
    if (!isCurrent(handle))
        return SQLITE_MISUSE;
    SetForScope inside { m_insideSQLite, true };
    m_transaction = nullptr;
    return SQLITE_OK;
}

bool SQLiteConnection::transactionInProgress() const
{
    checkEntry();
    return m_database->transactionInProgress();
}

bool SQLiteConnection::wasRolledBackBySQLite(SQLiteTransactionHandle handle) const
{
    checkEntry();
    return isCurrent(handle) && m_transaction->wasRolledBackBySqlite();
}

SQLiteTransactionHandle SQLiteConnection::createSavepoint()
{
    auto id = ++m_lastTransactionHandleID;
    if (execute(makeString("SAVEPOINT S"_s, id)) != SQLITE_DONE)
        return { };
    return { id, m_openEpoch };
}

int SQLiteConnection::endSavepoint(SQLiteTransactionHandle handle, bool rollingBack)
{
    checkEntry();
    if (!handle.id || handle.openEpoch != m_openEpoch)
        return SQLITE_MISUSE;
    if (rollingBack) {
        if (int result = execute(makeString("ROLLBACK TO S"_s, handle.id)); result != SQLITE_DONE)
            return result;
    }
    int result = execute(makeString("RELEASE S"_s, handle.id));
    return result == SQLITE_DONE ? SQLITE_OK : result;
}

// MARK: - Maintenance and errors

void SQLiteConnection::clearAllTables()
{
    checkEntry();
    if (!m_database->isOpen())
        return;
    SetForScope inside { m_insideSQLite, true };
    m_database->clearAllTables();
}

int SQLiteConnection::changes()
{
    checkEntry();
    return m_database->lastChanges();
}

int64_t SQLiteConnection::lastInsertRowID()
{
    checkEntry();
    return m_database->lastInsertRowID();
}

void SQLiteConnection::releaseMemory()
{
    checkEntry();
    m_database->releaseMemory();
}

int SQLiteConnection::lastError()
{
    checkEntry();
    return m_database->lastError();
}

String SQLiteConnection::lastErrorMessage()
{
    checkEntry();
    return m_database->lastErrorMessage();
}

String SQLiteConnection::errorString(int resultCode)
{
    return String::fromUTF8(sqlite3_errstr(resultCode));
}

} // namespace WebCore
