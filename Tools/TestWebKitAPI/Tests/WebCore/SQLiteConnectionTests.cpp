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

#include <WebCore/SQLiteConnection.h>
#include <WebCore/SQLiteDatabase.h>
#include <WebCore/SQLiteDatabaseTracker.h>
#include <WebCore/SQLiteFileSystem.h>
#include <sqlite3.h>
#include <wtf/FileSystem.h>
#include <wtf/text/WTFString.h>

#if PLATFORM(COCOA)
#include <dlfcn.h>
#endif

#if !OS(WINDOWS)
#include <unistd.h>
#endif

namespace TestWebKitAPI {

using namespace WebCore;

namespace {

class Harness final : public SQLiteDatabaseTrackerClient {
public:
    Harness()
    {
#if USE(GLIB) || PLATFORM(COCOA)
        m_directory = FileSystem::createTemporaryDirectory("SQLiteConnectionTests"_s);
#else
        m_directory = FileSystem::createTemporaryDirectory();
#endif
        m_connection = SQLiteConnection::create();
        EXPECT_EQ(SQLITE_OK, m_connection->open(SQLiteFileSystem::appendDatabaseFileNameToPath(m_directory, "test.db"_s), SQLiteConnectionOpenMode::ReadWriteCreate, SQLiteCanSuspendWhileLocked::No, SQLiteFileProtectionCompleteUntilFirstUserAuthentication::No));
        SQLiteDatabaseTracker::setClient(this);
    }

    ~Harness()
    {
        m_connection->close();
        m_connection = nullptr;
        SQLiteDatabaseTracker::setClient(nullptr);
        FileSystem::deleteNonEmptyDirectory(m_directory);
    }

    void willBeginFirstTransaction() override { ++m_began; }
    void didFinishLastTransaction() override { ++m_finished; }

    SQLiteConnection& connection() { return *m_connection; }
    unsigned began() const { return m_began; }
    unsigned finished() const { return m_finished; }

    int stepOnce(const String& sql)
    {
        auto handle = connection().prepare(sql);
        int result = connection().step(handle);
        connection().endUse(handle);
        return result;
    }

    bool hasInteger(SQLiteStatementHandle handle, int column, int64_t value)
    {
        auto scalar = connection().columnScalar(handle, column, SQLiteScalarKind::Integer);
        return scalar.kind == SQLiteScalarKind::Integer && scalar.integer == value;
    }

    bool isNull(SQLiteStatementHandle handle, int column)
    {
        return connection().columnScalar(handle, column, SQLiteScalarKind::Integer).kind == SQLiteScalarKind::Null;
    }

private:
    String m_directory;
    RefPtr<SQLiteConnection> m_connection;
    unsigned m_began { 0 };
    unsigned m_finished { 0 };
};

} // namespace

TEST(SQLiteConnection, ColumnCountAfterReprepare)
{
    Harness h;
    ASSERT_EQ(SQLITE_DONE, h.connection().execute("CREATE TABLE t (a INTEGER)"_s));
    ASSERT_EQ(SQLITE_DONE, h.connection().execute("INSERT INTO t VALUES (1)"_s));

    auto handle = h.connection().prepare("SELECT * FROM t"_s);
    ASSERT_EQ(SQLITE_ROW, h.connection().step(handle));
    EXPECT_TRUE(h.hasInteger(handle, 0, 1));
    EXPECT_TRUE(h.isNull(handle, 1));

    ASSERT_EQ(SQLITE_DONE, h.connection().execute("ALTER TABLE t ADD COLUMN b INTEGER DEFAULT 7"_s));
    h.connection().reset(handle);
    ASSERT_EQ(SQLITE_ROW, h.connection().step(handle));
    EXPECT_TRUE(h.hasInteger(handle, 0, 1));
    EXPECT_TRUE(h.hasInteger(handle, 1, 7));
    EXPECT_TRUE(h.isNull(handle, 2));

    ASSERT_EQ(SQLITE_DONE, h.connection().execute("ALTER TABLE t DROP COLUMN b"_s));
    h.connection().reset(handle);
    ASSERT_EQ(SQLITE_ROW, h.connection().step(handle));
    EXPECT_TRUE(h.hasInteger(handle, 0, 1));
    EXPECT_TRUE(h.isNull(handle, 1));
    h.connection().endUse(handle);
}

TEST(SQLiteConnection, TransactionCounterUnderReturning)
{
    Harness h;
    ASSERT_EQ(SQLITE_DONE, h.connection().execute("CREATE TABLE r (a INTEGER)"_s));
    unsigned beganBefore = h.began();
    unsigned finishedBefore = h.finished();

    auto handle = h.connection().prepare("INSERT INTO r VALUES (1), (2), (3) RETURNING a"_s);
    unsigned rows = 0;
    while (h.connection().step(handle) == SQLITE_ROW) {
        ++rows;
        EXPECT_TRUE(h.hasInteger(handle, 0, rows));
    }
    h.connection().endUse(handle);

    EXPECT_EQ(3u, rows);
    EXPECT_EQ(beganBefore + rows + 1, h.began());
    EXPECT_EQ(finishedBefore + rows + 1, h.finished());
}

TEST(SQLiteConnection, TransactionCounterUnderBegin)
{
    Harness h;
    ASSERT_EQ(SQLITE_DONE, h.connection().execute("CREATE TABLE t (a INTEGER)"_s));
    unsigned beganBefore = h.began();

    ASSERT_EQ(SQLITE_DONE, h.stepOnce("BEGIN"_s));
    ASSERT_EQ(SQLITE_ROW, h.stepOnce("PRAGMA user_version"_s));
    ASSERT_EQ(SQLITE_ROW, h.stepOnce("SELECT 1"_s));
    EXPECT_EQ(beganBefore, h.began());
    EXPECT_FALSE(h.connection().transactionInProgress());

    ASSERT_EQ(SQLITE_DONE, h.stepOnce("INSERT INTO t VALUES (1)"_s));
    EXPECT_EQ(beganBefore + 1, h.began());
    EXPECT_EQ(h.began(), h.finished());
    ASSERT_EQ(SQLITE_DONE, h.stepOnce("COMMIT"_s));

    auto transaction = h.connection().beginTransaction(false);
    EXPECT_TRUE(h.connection().transactionInProgress());
    EXPECT_EQ(beganBefore + 2, h.began());
    ASSERT_EQ(SQLITE_ROW, h.stepOnce("PRAGMA user_version"_s));
    ASSERT_EQ(SQLITE_DONE, h.stepOnce("INSERT INTO t VALUES (2)"_s));
    EXPECT_EQ(beganBefore + 2, h.began());
    EXPECT_EQ(beganBefore + 1, h.finished());

    EXPECT_EQ(SQLITE_OK, h.connection().commit(transaction));
    EXPECT_FALSE(h.connection().transactionInProgress());
    EXPECT_EQ(h.began(), h.finished());
}

#if PLATFORM(COCOA)
static int ignoreInserts(void*, int action, const char*, const char*, const char*, const char*)
{
    return action == SQLITE_INSERT ? SQLITE_IGNORE : SQLITE_OK;
}

static int allowAll(void*, int, const char*, const char*, const char*, const char*)
{
    return SQLITE_OK;
}

TEST(SQLiteConnection, TransactionCounterAfterAuthorizerChange)
{
    Harness h;
    ASSERT_EQ(SQLITE_DONE, h.connection().execute("CREATE TABLE r (a INTEGER)"_s));
    sqlite3* db = h.connection().database().sqlite3Handle();
    unsigned beganBefore = h.began();
    unsigned finishedBefore = h.finished();

    auto setAuthorizer = reinterpret_cast<decltype(&sqlite3_set_authorizer)>(dlsym(RTLD_DEFAULT, "sqlite3_set_authorizer"));
    ASSERT_TRUE(setAuthorizer);

    setAuthorizer(db, ignoreInserts, nullptr);
    auto handle = h.connection().prepare("INSERT INTO r VALUES (1), (2), (3) RETURNING a"_s);
    setAuthorizer(db, allowAll, nullptr);

    unsigned rows = 0;
    int result;
    while ((result = h.connection().step(handle)) == SQLITE_ROW)
        ++rows;
    EXPECT_EQ(SQLITE_DONE, result);
    h.connection().endUse(handle);
    setAuthorizer(db, nullptr, nullptr);

    EXPECT_EQ(3u, rows);
    EXPECT_EQ(beganBefore + 3, h.began());
    EXPECT_EQ(finishedBefore + 3, h.finished());
}
#endif

TEST(SQLiteConnection, TransactionCounterStaleSlotFlag)
{
    Harness h;
    ASSERT_EQ(SQLITE_DONE, h.connection().execute("CREATE TABLE r (a INTEGER)"_s));

    auto insert = h.connection().prepare("INSERT INTO r VALUES (1), (2), (3), (4) RETURNING a"_s);
    for (int i = 0; i < 3; ++i)
        ASSERT_EQ(SQLITE_ROW, h.connection().step(insert));
    h.connection().endUse(insert);

    unsigned beganBefore = h.began();
    unsigned finishedBefore = h.finished();
    auto transaction = h.connection().beginTransaction(false);
    EXPECT_EQ(beganBefore + 1, h.began());

    auto select = h.connection().prepare("SELECT a FROM r"_s);
    ASSERT_EQ(insert.slot, select.slot);
    ASSERT_EQ(SQLITE_ROW, h.connection().step(select));
    EXPECT_EQ(beganBefore + 1, h.began());
    EXPECT_EQ(finishedBefore, h.finished());

    EXPECT_EQ(SQLITE_OK, h.connection().commit(transaction));
    EXPECT_EQ(beganBefore + 1, h.began());
    EXPECT_EQ(finishedBefore + 1, h.finished());

    h.connection().step(select);
    EXPECT_EQ(beganBefore + 1, h.began());
    EXPECT_EQ(finishedBefore + 1, h.finished());
    h.connection().endUse(select);
}

TEST(SQLiteConnection, RowBlobSpan)
{
    Harness h;
    ASSERT_EQ(SQLITE_DONE, h.connection().execute("CREATE TABLE b (x BLOB, y BLOB)"_s));
    ASSERT_EQ(SQLITE_DONE, h.connection().execute("INSERT INTO b VALUES (x'0102', x'030405')"_s));

    auto handle = h.connection().prepare("SELECT * FROM b"_s);
    ASSERT_EQ(SQLITE_ROW, h.connection().step(handle));
    {
        auto blobs = h.connection().lendRowBlobs(handle);
        auto x = blobs.span(0);
        auto y = blobs.span(1);
        ASSERT_EQ(2u, x.size());
        ASSERT_EQ(3u, y.size());
        EXPECT_EQ(0x01, x[0]);
        EXPECT_EQ(0x05, y[2]);

        EXPECT_TRUE(blobs.span().empty());
        EXPECT_TRUE(blobs.span(-1).empty());
        EXPECT_TRUE(blobs.span(2).empty());
        EXPECT_NE(nullptr, blobs.span(2).data());

        auto moved = WTF::move(blobs);
        EXPECT_TRUE(blobs.span(0).empty());
        EXPECT_EQ(2u, moved.span(0).size());
    }
    h.connection().endUse(handle);
}

static Ref<SQLiteConnection> openInMemoryConnection()
{
    auto connection = SQLiteConnection::create();
    EXPECT_EQ(SQLITE_OK, connection->open(SQLiteDatabase::inMemoryPath(), SQLiteConnectionOpenMode::ReadWriteCreate, SQLiteCanSuspendWhileLocked::No, SQLiteFileProtectionCompleteUntilFirstUserAuthentication::No));
    return connection;
}

TEST(SQLiteConnection, RowBlobSpanWithoutRow)
{
    auto connection = openInMemoryConnection();
    auto handle = connection->prepare("SELECT x'0102'"_s);
    {
        auto blobs = connection->lendRowBlobs(handle);
        EXPECT_TRUE(blobs.span(0).empty());
        EXPECT_NE(nullptr, blobs.span(0).data());
    }
    ASSERT_EQ(SQLITE_ROW, connection->step(handle));
    ASSERT_EQ(SQLITE_DONE, connection->step(handle));
    {
        auto blobs = connection->lendRowBlobs(handle);
        EXPECT_TRUE(blobs.span(0).empty());
        EXPECT_NE(nullptr, blobs.span(0).data());
    }
    connection->endUse(handle);
}

static void useWhileRowBlobsAreLent(void (*use)(SQLiteConnection&, SQLiteStatementHandle))
{
    auto connection = openInMemoryConnection();
    auto handle = connection->prepare("SELECT x'01'"_s);
    connection->step(handle);
    auto blobs = connection->lendRowBlobs(handle);
    use(connection.get(), handle);
    _exit(0);
}

static void useAfterRowBlobsWereLent(void (*use)(SQLiteConnection&, SQLiteStatementHandle))
{
    auto connection = openInMemoryConnection();
    auto handle = connection->prepare("SELECT x'01'"_s);
    EXPECT_EQ(SQLITE_ROW, connection->step(handle));
    {
        auto blobs = connection->lendRowBlobs(handle);
    }
    use(connection.get(), handle);
}

TEST(SQLiteConnection, ColumnTextWhileRowBlobsAreLentTraps)
{
    ::testing::FLAGS_gtest_death_test_style = "threadsafe";
    ASSERT_DEATH_IF_SUPPORTED(useWhileRowBlobsAreLent([](SQLiteConnection& connection, SQLiteStatementHandle handle) {
        connection.columnText(handle, 0);
    }), "");
}

TEST(SQLiteConnection, ColumnTextAfterRowBlobsWereLent)
{
    useAfterRowBlobsWereLent([](SQLiteConnection& connection, SQLiteStatementHandle handle) {
        EXPECT_EQ("\x01"_s, connection.columnText(handle, 0));
        connection.endUse(handle);
    });
}

TEST(SQLiteConnection, StepWhileRowBlobsAreLentTraps)
{
    ::testing::FLAGS_gtest_death_test_style = "threadsafe";
    ASSERT_DEATH_IF_SUPPORTED(useWhileRowBlobsAreLent([](SQLiteConnection& connection, SQLiteStatementHandle handle) {
        connection.step(handle);
    }), "");
}

TEST(SQLiteConnection, StepAfterRowBlobsWereLent)
{
    useAfterRowBlobsWereLent([](SQLiteConnection& connection, SQLiteStatementHandle handle) {
        EXPECT_EQ(SQLITE_DONE, connection.step(handle));
        connection.endUse(handle);
    });
}

TEST(SQLiteConnection, EndUseWhileRowBlobsAreLentTraps)
{
    ::testing::FLAGS_gtest_death_test_style = "threadsafe";
    ASSERT_DEATH_IF_SUPPORTED(useWhileRowBlobsAreLent([](SQLiteConnection& connection, SQLiteStatementHandle handle) {
        connection.endUse(handle);
    }), "");
}

TEST(SQLiteConnection, EndUseAfterRowBlobsWereLent)
{
    useAfterRowBlobsWereLent([](SQLiteConnection& connection, SQLiteStatementHandle handle) {
        connection.endUse(handle);
        EXPECT_EQ(SQLITE_OK, connection.close());
    });
}

TEST(SQLiteConnection, CloseWhileRowBlobsAreLentTraps)
{
    ::testing::FLAGS_gtest_death_test_style = "threadsafe";
    ASSERT_DEATH_IF_SUPPORTED(useWhileRowBlobsAreLent([](SQLiteConnection& connection, SQLiteStatementHandle) {
        connection.close();
    }), "");
}

TEST(SQLiteConnection, CloseAfterRowBlobsWereLent)
{
    useAfterRowBlobsWereLent([](SQLiteConnection& connection, SQLiteStatementHandle handle) {
        // The statement is still borrowed.
        EXPECT_EQ(SQLITE_BUSY, connection.close());
        connection.endUse(handle);
        EXPECT_EQ(SQLITE_OK, connection.close());
    });
}

TEST(SQLiteConnection, ExecuteWhileRowBlobsAreLentTraps)
{
    ::testing::FLAGS_gtest_death_test_style = "threadsafe";
    ASSERT_DEATH_IF_SUPPORTED(useWhileRowBlobsAreLent([](SQLiteConnection& connection, SQLiteStatementHandle) {
        connection.execute("SELECT 1"_s);
    }), "");
}

TEST(SQLiteConnection, ExecuteAfterRowBlobsWereLent)
{
    useAfterRowBlobsWereLent([](SQLiteConnection& connection, SQLiteStatementHandle handle) {
        EXPECT_EQ(SQLITE_ROW, connection.execute("SELECT 1"_s));
        connection.endUse(handle);
    });
}

TEST(SQLiteConnection, ResetWhileRowBlobsAreLentTraps)
{
    ::testing::FLAGS_gtest_death_test_style = "threadsafe";
    ASSERT_DEATH_IF_SUPPORTED(useWhileRowBlobsAreLent([](SQLiteConnection& connection, SQLiteStatementHandle handle) {
        connection.reset(handle);
    }), "");
}

TEST(SQLiteConnection, ResetAfterRowBlobsWereLent)
{
    useAfterRowBlobsWereLent([](SQLiteConnection& connection, SQLiteStatementHandle handle) {
        EXPECT_EQ(SQLITE_OK, connection.reset(handle));
        connection.endUse(handle);
    });
}

} // namespace TestWebKitAPI
