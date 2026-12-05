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

#include <WebCore/ClientOrigin.h>
#include <WebCore/ContentSecurityPolicyResponseHeaders.h>
#include <WebCore/CrossOriginEmbedderPolicy.h>
#include <WebCore/SQLiteDatabase.h>
#include <WebCore/SQLiteFileSystem.h>
#include <WebCore/SQLiteStatement.h>
#include <WebCore/SWRegistrationDatabase.h>
#include <WebCore/SecurityOriginData.h>
#include <WebCore/ServiceWorkerClientData.h>
#include <WebCore/ServiceWorkerContextData.h>
#include <WebCore/ServiceWorkerRegistrationKey.h>
#include <cstdio>
#include <cstdlib>
#include <wtf/FileSystem.h>
#include <wtf/MonotonicTime.h>
#include <wtf/StdLibExtras.h>
#include <wtf/WorkQueue.h>
#include <wtf/text/MakeString.h>
#include <wtf/text/WTFString.h>
#include <wtf/threads/BinarySemaphore.h>

// One TEST per shape of SQLite's callers that WebCore holds: the service worker registration database (an import of 100
// registrations, an update of 100, the upgrade of a version 1 file, the import of the top origins) and SQLiteFileSystem's
// hash and move helpers. Each runs on the production entry points over a database in a temporary directory, on a work
// queue as the network process does, and checks a digest of everything it observed. The stores in the network and UI
// processes are in Tests/WebKit/WKWebView/SQLiteSwiftBench.mm.
//
// A shape's inputs are written once, before its first pass, and each pass opens its own registration database over a
// fresh copy of them. With WEBKIT_RUN_BENCHMARKS set the pass repeats a fixed number of times and the time is printed.
//
// Each expected checksum is the digest of one pass's outputs. A test given kUnrecorded prints
// "<Name>: UNRECORDED checksum=<digest>" instead, to record a new one.

namespace TestWebKitAPI {

namespace SQLiteSwiftBenchmark {

using namespace WebCore;

static constexpr uint64_t kUnrecorded = 0;
static constexpr unsigned kUncalibrated = 0;

class Hash {
public:
    void add(uint64_t word)
    {
        for (unsigned i = 0; i < 8; ++i)
            addByte(word >> (8 * i));
    }
    void add(const String& string)
    {
        add(string.length());
        for (unsigned i = 0; i < string.length(); ++i)
            add(static_cast<uint64_t>(string[i]));
    }
    uint64_t value() const { return m_value; }

private:
    void addByte(uint8_t byte)
    {
        m_value ^= byte;
        m_value *= 1099511628211ull;
    }
    uint64_t m_value { 1469598103934665603ull };
};

// A temporary directory removed with the scope.
class TemporaryDirectory {
public:
    TemporaryDirectory()
#if USE(GLIB) || PLATFORM(COCOA)
        : m_path(FileSystem::createTemporaryDirectory("SQLiteSwiftBench"_s))
#else
        : m_path(FileSystem::createTemporaryDirectory())
#endif
    {
    }
    ~TemporaryDirectory() { FileSystem::deleteNonEmptyDirectory(m_path); }
    const String& path() const { return m_path; }
    String file(StringView name) const { return SQLiteFileSystem::appendDatabaseFileNameToPath(m_path, name); }
    String subdirectory(StringView name) const { return FileSystem::pathByAppendingComponent(m_path, name); }

private:
    String m_path;
};

template<typename Pass>
static void run(ASCIILiteral name, size_t bytes, uint64_t expected, unsigned passCount, Pass&& pass)
{
    auto firstStart = MonotonicTime::now();
    uint64_t checksum = pass();
    SAFE_PRINTF("%s: first pass %.1f ms\n", name, (MonotonicTime::now() - firstStart).milliseconds());
    if (expected == kUnrecorded)
        SAFE_PRINTF("%s: UNRECORDED checksum=%016llx\n", name, static_cast<unsigned long long>(checksum));
    EXPECT_EQ(expected, checksum);
    if (!getenv("WEBKIT_RUN_BENCHMARKS"))
        return;
    if (passCount == kUncalibrated) {
        ADD_FAILURE() << name.characters() << ": no pass count";
        return;
    }

    unsigned passes = 0;
    unsigned mismatches = 0;
    auto start = MonotonicTime::now();
    while (passes < passCount) {
        if (pass() != checksum)
            ++mismatches;
        ++passes;
    }
    Seconds elapsed = MonotonicTime::now() - start;
    EXPECT_EQ(0u, mismatches);
    SAFE_PRINTF("%s: %.1f ms %.1f MB/s checksum=%016llx\n", name, elapsed.milliseconds(),
        static_cast<double>(bytes) * passes / elapsed.microseconds(), static_cast<unsigned long long>(checksum));
}

static void initializeSQLiteOnMainThread()
{
    // The first open runs sqlite3_initialize through callOnMainThreadAndWait (SQLiteDatabase.cpp), so it is made here, before any wait.
    static std::once_flag flag;
    std::call_once(flag, [] {
        makeUnique<SQLiteDatabase>()->open(SQLiteDatabase::inMemoryPath());
    });
}

// Runs `function` on a work queue's thread and waits, since the registration database is not used on the main run loop.
template<typename Function>
static void onWorkQueue(Function&& function)
{
    initializeSQLiteOnMainThread();
    BinarySemaphore semaphore;
    WorkQueue::create("SQLiteSwiftBench"_s)->dispatch([&] {
        function();
        semaphore.signal();
    });
    semaphore.wait();
}

// ---- Service worker registrations ----

static constexpr unsigned topOriginCount = 10;

static ServiceWorkerContextData makeContext(unsigned i)
{
    String site = makeString("https://site"_s, i % topOriginCount, ".example/"_s);
    URL scope { makeString(site, "scope"_s, i, "/"_s) };
    URL scriptURL { makeString(scope.string(), "sw.js"_s) };
    auto topOrigin = SecurityOriginData::fromURL(URL { site });
    auto identifier = ServiceWorkerIdentifier::generate();
    auto registrationIdentifier = ServiceWorkerRegistrationIdentifier::generate();
    ServiceWorkerData worker { identifier, registrationIdentifier, scriptURL, ServiceWorkerState::Activated, WorkerType::Classic };
    ServiceWorkerRegistrationData registration { ServiceWorkerRegistrationKey { WTF::move(topOrigin), URL { scope } }, registrationIdentifier, WTF::move(scope), ServiceWorkerUpdateViaCache::Imports, WallTime::fromRawSeconds(1700000000 + i), std::nullopt, std::nullopt, WTF::move(worker) };
    return ServiceWorkerContextData { std::nullopt, WTF::move(registration), identifier, ScriptBuffer(makeString("self.addEventListener('fetch', () => { }); // "_s, i)), CertificateInfo(), ContentSecurityPolicyResponseHeaders(), CrossOriginEmbedderPolicy(), String(), WTF::move(scriptURL), WorkerType::Classic, true, LastNavigationWasAppInitiated::Yes, { }, std::nullopt, NavigationPreloadState(), Vector<ServiceWorkerRoute>(), std::nullopt };
}

static Vector<ServiceWorkerContextData> makeContexts(unsigned count)
{
    Vector<ServiceWorkerContextData> contexts;
    for (unsigned i = 0; i < count; ++i)
        contexts.append(makeContext(i));
    return contexts;
}

// Writes `count` registrations into the registration database of `directory`.
static void writeRegistrations(const String& directory, unsigned count)
{
    onWorkQueue([&] {
        SWRegistrationDatabase database(directory);
        auto result = database.updateRegistrations(makeContexts(count), { });
        EXPECT_TRUE(!!result);
    });
}

// Copies the registration database file of `from` into an empty `to`, as the pass's fresh input.
static void copyDatabase(const String& from, const String& to)
{
    FileSystem::makeAllDirectories(to);
    EXPECT_TRUE(FileSystem::copyFile(SWRegistrationDatabase::databaseFilePath(to), SWRegistrationDatabase::databaseFilePath(from)));
}

static uint64_t hashRegistrations(Hash& hash, const std::optional<Vector<ServiceWorkerContextData>>& imported)
{
    hash.add(imported ? imported->size() : 0xffffu);
    if (!imported)
        return 0;
    uint64_t sum = 0;
    for (auto& data : *imported)
        sum += data.registration.scopeURL.string().length() * 31 + data.scriptURL.string().length() + data.referrerPolicy.length();
    hash.add(sum);
    return sum;
}

// The import a restarted network process runs: one `importRegistrations` over a file of `count` registrations.
static uint64_t serviceWorkerImportPass(const String& source, unsigned count)
{
    TemporaryDirectory directory;
    copyDatabase(source, directory.path());
    Hash hash;
    onWorkQueue([&] {
        SWRegistrationDatabase database(directory.path());
        auto imported = database.importRegistrations();
        EXPECT_TRUE(!!imported);
        // A default CertificateInfo that did not round trip would drop every registration, so a short count is a failure.
        EXPECT_EQ(count, imported ? imported->size() : 0u);
        hashRegistrations(hash, imported);
    });
    return hash.value();
}

// The update the network process runs as registrations change: one `updateRegistrations` of `contexts` into an empty directory.
static uint64_t serviceWorkerUpdatePass(const Vector<ServiceWorkerContextData>& contexts)
{
    TemporaryDirectory directory;
    Hash hash;
    onWorkQueue([&] {
        SWRegistrationDatabase database(directory.path());
        auto result = database.updateRegistrations(contexts, { });
        EXPECT_TRUE(!!result);
        hash.add(result ? result->size() : 0xffffu);
        hash.add(SQLiteFileSystem::databaseFileSize(SWRegistrationDatabase::databaseFilePath(directory.path())));
    });
    return hash.value();
}

// Turns a version 2 file into the version 1 file an older build wrote: the Records table without its routes column.
static void downgradeToV1(const String& directory)
{
    auto database = makeUnique<SQLiteDatabase>();
    EXPECT_TRUE(database->open(SWRegistrationDatabase::databaseFilePath(directory)));
    EXPECT_TRUE(database->executeCommand("ALTER TABLE Records RENAME TO RecordsV2"_s));
    EXPECT_TRUE(database->executeCommand("CREATE TABLE Records(key TEXT NOT NULL ON CONFLICT FAIL UNIQUE ON CONFLICT REPLACE, origin TEXT NOT NULL ON CONFLICT FAIL, scopeURL TEXT NOT NULL ON CONFLICT FAIL, topOrigin TEXT NOT NULL ON CONFLICT FAIL, lastUpdateCheckTime DOUBLE NOT NULL ON CONFLICT FAIL, updateViaCache TEXT NOT NULL ON CONFLICT FAIL, scriptURL TEXT NOT NULL ON CONFLICT FAIL, workerType TEXT NOT NULL ON CONFLICT FAIL, contentSecurityPolicy BLOB NOT NULL ON CONFLICT FAIL, crossOriginEmbedderPolicy BLOB NOT NULL ON CONFLICT FAIL, referrerPolicy TEXT NOT NULL ON CONFLICT FAIL, scriptResourceMap BLOB NOT NULL ON CONFLICT FAIL, certificateInfo BLOB NOT NULL ON CONFLICT FAIL, preloadState BLOB NOT NULL ON CONFLICT FAIL)"_s));
    EXPECT_TRUE(database->executeCommand("INSERT INTO Records SELECT key, origin, scopeURL, topOrigin, lastUpdateCheckTime, updateViaCache, scriptURL, workerType, contentSecurityPolicy, crossOriginEmbedderPolicy, referrerPolicy, scriptResourceMap, certificateInfo, preloadState FROM RecordsV2"_s));
    EXPECT_TRUE(database->executeCommand("DROP TABLE RecordsV2"_s));
    EXPECT_TRUE(database->executeCommand("PRAGMA user_version = 1"_s));
}

// The open of a version 1 file: the first import renames the table, creates the version 2 one and copies the rows over.
static uint64_t serviceWorkerOpenV1UpgradePass(const String& source, unsigned count)
{
    TemporaryDirectory directory;
    copyDatabase(source, directory.path());
    Hash hash;
    onWorkQueue([&] {
        SWRegistrationDatabase database(directory.path());
        auto imported = database.importRegistrations();
        EXPECT_EQ(count, imported ? imported->size() : 0u);
        hashRegistrations(hash, imported);
    });
    auto upgraded = makeUnique<SQLiteDatabase>();
    EXPECT_TRUE(upgraded->open(SWRegistrationDatabase::databaseFilePath(directory.path())));
    auto version = upgraded->prepareStatement("PRAGMA user_version"_s);
    EXPECT_TRUE(version && version->step() == SQLITE_ROW);
    hash.add(version ? version->columnInt(0) : 0xffff);
    return hash.value();
}

static uint64_t serviceWorkerImportOriginsPass(const String& source, unsigned count)
{
    TemporaryDirectory directory;
    copyDatabase(source, directory.path());
    Hash hash;
    onWorkQueue([&] {
        SWRegistrationDatabase database(directory.path());
        auto origins = database.importOrigins();
        EXPECT_TRUE(!!origins);
        hash.add(origins ? origins->size() : 0xffffu);
        uint64_t sum = 0;
        if (origins) {
            for (auto& origin : *origins)
                sum += origin.topOrigin.toString().length() * 7 + origin.clientOrigin.toString().length();
        }
        hash.add(sum);
        EXPECT_GE(origins ? origins->size() : 0u, 1u);
        EXPECT_LE(origins ? origins->size() : 0u, count);
    });
    return hash.value();
}

// ---- SQLiteFileSystem ----

static uint64_t sqliteFileSystemHashAndMovePass()
{
    TemporaryDirectory directory;
    Hash hash;
    for (unsigned i = 0; i < 2000; ++i) {
        // IndexedDB's directory names depend on computeHashForFileName's exact output.
        hash.add(SQLiteFileSystem::computeHashForFileName(makeString("origin-"_s, i, "/IndexedDB/name "_s, i * 977)));
        hash.add(SQLiteFileSystem::appendDatabaseFileNameToPath(directory.file(""_s), makeString("db"_s, i % 13, ".sqlite3"_s)).length());
    }
    hash.add(SQLiteFileSystem::computeHashForFileName(StringView { }));
    Vector<char16_t> wide(FillWith { }, 5000, u'\x4e2d');
    hash.add(SQLiteFileSystem::computeHashForFileName(StringView(wide.span())));

    for (unsigned round = 0; round < 60; ++round) {
        String path = directory.file(makeString("file"_s, round, ".db"_s));
        {
            auto database = makeUnique<SQLiteDatabase>();
            EXPECT_TRUE(database->open(path));
            EXPECT_EQ(SQLITE_ROW, database->execute("PRAGMA journal_mode=WAL"_s));
            EXPECT_TRUE(database->executeCommand("CREATE TABLE T (a)"_s));
            EXPECT_TRUE(database->executeCommand("INSERT INTO T VALUES (1)"_s));
            bool walWritten = SQLiteFileSystem::databaseFileSize(makeString(path, "-wal"_s)) > 0;
            EXPECT_TRUE(walWritten);
            hash.add(walWritten);
            String moved = directory.file(makeString("moved-open"_s, round, ".db"_s));
            hash.add(static_cast<uint64_t>(SQLiteFileSystem::moveDatabaseFile(path, moved)));
            FileSystem::moveFile(moved, path);
        }
        hash.add(SQLiteFileSystem::databaseFileSize(path));
        hash.add(static_cast<uint64_t>(SQLiteFileSystem::databaseCreationTime(path).has_value()));
        hash.add(static_cast<uint64_t>(SQLiteFileSystem::databaseModificationTime(path).has_value()));
        hash.add(SQLiteFileSystem::databaseFileSize(makeString(path, ".missing"_s)));

        // The -shm and -wal files are moved with the database; a move is refused when either is missing.
        String target = directory.file(makeString("target"_s, round, ".db"_s));
        FileSystem::overwriteEntireFile(makeString(path, "-shm"_s), std::span<const uint8_t> { });
        hash.add(static_cast<uint64_t>(SQLiteFileSystem::moveDatabaseFile(path, target)));
        hash.add(static_cast<uint64_t>(FileSystem::fileExists(target)));
        FileSystem::overwriteEntireFile(makeString(target, "-wal"_s), std::span<const uint8_t> { });
        FileSystem::overwriteEntireFile(makeString(target, "-shm"_s), std::span<const uint8_t> { });
        hash.add(static_cast<uint64_t>(SQLiteFileSystem::moveDatabaseFile(target, path)));
        hash.add(static_cast<uint64_t>(SQLiteFileSystem::deleteDatabaseFile(path)));
        hash.add(static_cast<uint64_t>(FileSystem::fileExists(makeString(path, "-wal"_s))));
    }
    return hash.value();
}

} // namespace SQLiteSwiftBenchmark

using namespace SQLiteSwiftBenchmark;

// The process start-up cost alone: the same process start and exit, no shape.
TEST(SQLiteSwiftBench, StartUp)
{
}

TEST(SQLiteSwiftBench, ServiceWorkerImport100)
{
    TemporaryDirectory source;
    writeRegistrations(source.path(), 100);
    run("ServiceWorkerImport100"_s, 100 * 600, 0x61818cfce88d52e3ull, 477, [&] {
        return serviceWorkerImportPass(source.path(), 100);
    });
}

TEST(SQLiteSwiftBench, ServiceWorkerUpdate100)
{
    auto contexts = makeContexts(100);
    run("ServiceWorkerUpdate100"_s, 100 * 600, 0xb9530adbf00b470dull, 21, [&] {
        return serviceWorkerUpdatePass(contexts);
    });
}

TEST(SQLiteSwiftBench, ServiceWorkerOpenV1Upgrade)
{
    TemporaryDirectory source;
    writeRegistrations(source.path(), 100);
    downgradeToV1(source.path());
    run("ServiceWorkerOpenV1Upgrade"_s, 100 * 600, 0xdbc5b9e8fe3bb901ull, 200, [&] {
        return serviceWorkerOpenV1UpgradePass(source.path(), 100);
    });
}

TEST(SQLiteSwiftBench, ServiceWorkerImportOrigins)
{
    TemporaryDirectory source;
    writeRegistrations(source.path(), 1000);
    run("ServiceWorkerImportOrigins"_s, 1000 * 100, 0x7a008cf06366f50full, 435, [&] {
        return serviceWorkerImportOriginsPass(source.path(), 1000);
    });
}

TEST(SQLiteSwiftBench, SQLiteFileSystemHashAndMove)
{
    run("SQLiteFileSystemHashAndMove"_s, 2000 * 64, 0x968a577f46e8dfb3ull, 6, sqliteFileSystemHashAndMovePass);
}

} // namespace TestWebKitAPI
