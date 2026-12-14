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

#if WK_HAVE_C_SPI

#include "Helpers/PlatformUtilities.h"
#include "Helpers/PlatformWebView.h"
#include "Helpers/Test.h"
#include <WebKit/WKContext.h>
#include <WebKit/WKDictionary.h>
#include <WebKit/WKPage.h>
#include <WebKit/WKRetainPtr.h>
#include <WebKit/WKString.h>
#include <WebKit/WKURL.h>
#include <atomic>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <string>
#include <string_view>
#include <thread>
#include <vector>
#include <wtf/Lock.h>
#include <wtf/MonotonicTime.h>
#include <wtf/StdLibExtras.h>
#include <wtf/text/ASCIILiteral.h>

#if OS(WINDOWS)
#include <winsock2.h>
#include <ws2tcpip.h>
#else
#include <arpa/inet.h>
#include <netinet/in.h>
#include <sys/socket.h>
#include <unistd.h>
#endif

// The speed of loads through the network process, end to end: a page's fetches go to the network process's connection
// (NetworkConnectionToWebProcess::scheduleResourceLoad), its loader and checks, curl and a loopback socket, and back.
// The responses come from a small HTTP/1.1 server in this process (keep-alive, 127.0.0.1, two ports for two origins),
// which generates every body from the request's path, so the inputs are the same on every build. One shape per test.
// Each test runs one pass and checks the checksum the page computes over that pass's results (FNV-1a over status, the
// final URL's path, the CORS header it reads and every body byte, in request order). With WEBKIT_RUN_BENCHMARKS=1 it
// repeats the pass for a second or more and prints <Shape>: <ms> ms <MB/s> MB/s checksum=<hex>, where the rate is
// response body bytes. The curl layer's self-contained parts are measured by Tests/WebCore/curl/NetworkLoaderBench.cpp.

namespace TestWebKitAPI {

namespace NetworkLoaderBench {

using namespace std::literals;

#if OS(WINDOWS)
using SocketHandle = SOCKET;
static constexpr SocketHandle invalidSocket = INVALID_SOCKET;
static void closeSocket(SocketHandle socket) { closesocket(socket); }
static void shutdownSocket(SocketHandle socket) { shutdown(socket, SD_BOTH); }
#else
using SocketHandle = int;
static constexpr SocketHandle invalidSocket = -1;
static void closeSocket(SocketHandle socket) { close(socket); }
static void shutdownSocket(SocketHandle socket) { shutdown(socket, SHUT_RDWR); }
#endif

// Body byte i of the resource with seed n. A period of 65,521 bytes (a prime), so no body repeats at a 16 KB piece.
static uint8_t bodyByte(uint64_t seed, uint64_t index)
{
    uint64_t position = (seed * 1031 + index) % 65521;
    return static_cast<uint8_t>((position * 2654435761u) >> 13);
}

static constexpr size_t largeBodySize = 64 * 1024 * 1024;
static constexpr size_t largeBodyPieceSize = 16 * 1024;
static constexpr size_t smallBodySize = 1024;
static constexpr unsigned redirectHopCount = 5;

class LoopbackServer {
public:
    explicit LoopbackServer(std::string pageScript = { })
        : m_pageScript(WTF::move(pageScript))
    {
#if OS(WINDOWS)
        WSADATA data;
        WSAStartup(MAKEWORD(2, 2), &data);
#endif
        m_listener = socket(AF_INET, SOCK_STREAM, IPPROTO_TCP);
#if OS(WINDOWS)
        // The web and network processes inherit handles (ProcessLauncherWin), and a listener they hold stays open after
        // closesocket, so accept() in acceptConnections() would never return.
        SetHandleInformation(reinterpret_cast<HANDLE>(m_listener), HANDLE_FLAG_INHERIT, 0);
#endif
        sockaddr_in address { };
        address.sin_family = AF_INET;
        address.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
        address.sin_port = 0;
        EXPECT_NE(m_listener, invalidSocket);
        EXPECT_EQ(bind(m_listener, reinterpret_cast<sockaddr*>(&address), sizeof(address)), 0);
        EXPECT_EQ(listen(m_listener, 64), 0);
        socklen_t length = sizeof(address);
        getsockname(m_listener, reinterpret_cast<sockaddr*>(&address), &length);
        m_port = ntohs(address.sin_port);
        m_acceptThread = std::thread([this] { acceptConnections(); });
    }

    ~LoopbackServer()
    {
        m_stopping = true;
        shutdownSocket(m_listener);
        closeSocket(m_listener);
        m_acceptThread.join();
        std::vector<SocketHandle> connections;
        std::vector<std::thread> connectionThreads;
        {
            Locker locker { m_lock };
            connections = std::exchange(m_connections, { });
            connectionThreads = std::exchange(m_connectionThreads, { });
        }
        for (auto socket : connections)
            shutdownSocket(socket);
        for (auto& thread : connectionThreads)
            thread.join();
        for (auto socket : connections)
            closeSocket(socket);
#if OS(WINDOWS)
        WSACleanup();
#endif
    }

    uint16_t port() const { return m_port; }
    std::string origin() const { return "http://127.0.0.1:" + std::to_string(m_port); }
    void setPageScript(std::string script) { m_pageScript = WTF::move(script); }

private:
    void acceptConnections()
    {
        while (!m_stopping) {
            auto connection = accept(m_listener, nullptr, nullptr);
            if (connection == invalidSocket)
                return;
            Locker locker { m_lock };
            m_connections.push_back(connection);
            m_connectionThreads.emplace_back([this, connection] { serve(connection); });
        }
    }

    static bool sendAll(SocketHandle socket, const char* data, size_t length)
    {
        while (length) {
            auto sent = send(socket, data, static_cast<int>(std::min<size_t>(length, 1 << 20)), 0);
            if (sent <= 0)
                return false;
            data += sent;
            length -= sent;
        }
        return true;
    }

    void serve(SocketHandle socket)
    {
        std::string buffer;
        char chunk[4096];
        while (!m_stopping) {
            auto headerEnd = buffer.find("\r\n\r\n");
            if (headerEnd == std::string::npos) {
                auto received = recv(socket, chunk, static_cast<int>(sizeof(chunk)), 0);
                if (received <= 0)
                    return;
                buffer.append(chunk, received);
                continue;
            }
            auto request = buffer.substr(0, headerEnd);
            buffer.erase(0, headerEnd + 4);
            if (!respond(socket, request))
                return;
        }
    }

    static uint64_t numberAfter(std::string_view path, std::string_view prefix)
    {
        return strtoull(std::string { path.substr(prefix.size()) }.c_str(), nullptr, 10);
    }

    bool respond(SocketHandle socket, std::string_view request)
    {
        auto methodEnd = request.find(' ');
        auto method = request.substr(0, methodEnd);
        auto path = request.substr(methodEnd + 1, request.find(' ', methodEnd + 1) - methodEnd - 1);

        std::string headers = "Cache-Control: no-store\r\nConnection: keep-alive\r\n";
        if (request.find("\r\nOrigin: ") != std::string_view::npos || request.find("\r\norigin: ") != std::string_view::npos)
            headers += "Access-Control-Allow-Origin: *\r\nAccess-Control-Allow-Headers: X-Bench\r\nAccess-Control-Expose-Headers: X-Bench-Reply\r\nAccess-Control-Max-Age: 0\r\n";

        if (method == "OPTIONS"sv)
            return sendResponse(socket, 204, headers, 0, 0);
        if (path == "/"sv) {
            auto page = "<!DOCTYPE html><script>" + m_pageScript + "</script>";
            headers += "Content-Type: text/html\r\n";
            return sendResponse(socket, 200, headers, page);
        }
        if (path.starts_with("/small/"sv))
            return sendResponse(socket, 200, headers + "Content-Type: application/octet-stream\r\n", numberAfter(path, "/small/"sv), smallBodySize);
        if (path == "/large"sv)
            return sendResponse(socket, 200, headers + "Content-Type: application/octet-stream\r\n", 0, largeBodySize);
        if (path.starts_with("/cors/"sv)) {
            auto seed = numberAfter(path, "/cors/"sv);
            return sendResponse(socket, 200, headers + "Content-Type: application/octet-stream\r\nX-Bench-Reply: " + std::to_string(seed % 97) + "\r\n", seed, smallBodySize);
        }
        if (path.starts_with("/redirect/"sv)) {
            // /redirect/<chain>/<hop>: a 302 to the next hop, and the body after the last.
            auto rest = path.substr("/redirect/"sv.size());
            auto slash = rest.find('/');
            auto chain = strtoull(std::string { rest.substr(0, slash) }.c_str(), nullptr, 10);
            auto hop = strtoull(std::string { rest.substr(slash + 1) }.c_str(), nullptr, 10);
            if (hop < redirectHopCount)
                return sendResponse(socket, 302, headers + "Location: /redirect/" + std::to_string(chain) + "/" + std::to_string(hop + 1) + "\r\n", 0, 0);
            return sendResponse(socket, 200, headers + "Content-Type: application/octet-stream\r\n", chain, smallBodySize);
        }
        return sendResponse(socket, 404, headers, 0, 0);
    }

    static bool sendResponse(SocketHandle socket, unsigned status, const std::string& headers, const std::string& body)
    {
        auto head = "HTTP/1.1 " + std::to_string(status) + " Bench\r\n" + headers + "Content-Length: " + std::to_string(body.size()) + "\r\n\r\n";
        return sendAll(socket, head.data(), head.size()) && sendAll(socket, body.data(), body.size());
    }

    // A generated body, written in 16 KB pieces.
    static bool sendResponse(SocketHandle socket, unsigned status, const std::string& headers, uint64_t seed, size_t length)
    {
        auto head = "HTTP/1.1 " + std::to_string(status) + " Bench\r\n" + headers + "Content-Length: " + std::to_string(length) + "\r\n\r\n";
        if (!sendAll(socket, head.data(), head.size()))
            return false;
        char piece[largeBodyPieceSize];
        for (size_t offset = 0; offset < length; offset += sizeof(piece)) {
            size_t pieceLength = std::min(sizeof(piece), length - offset);
            for (size_t i = 0; i < pieceLength; ++i)
                piece[i] = static_cast<char>(bodyByte(seed, offset + i));
            if (!sendAll(socket, piece, pieceLength))
                return false;
        }
        return true;
    }

    std::string m_pageScript;
    SocketHandle m_listener { invalidSocket };
    uint16_t m_port { 0 };
    std::atomic<bool> m_stopping { false };
    std::thread m_acceptThread;
    Lock m_lock;
    std::vector<SocketHandle> m_connections WTF_GUARDED_BY_LOCK(m_lock);
    std::vector<std::thread> m_connectionThreads WTF_GUARDED_BY_LOCK(m_lock);
};

// The page's side: fetch helpers, an FNV-1a hash over what each load observed, and the loads of each shape, issued
// `concurrency` at a time and hashed in request order. Each shape's function resolves to "<hex hash> <body bytes>".
static constexpr auto pageScript = R"JS(
function hashBytes(hash, bytes) {
    for (let i = 0; i < bytes.length; ++i)
        hash = Math.imul(hash ^ bytes[i], 16777619) >>> 0;
    return hash;
}
function hashString(hash, string) {
    for (let i = 0; i < string.length; ++i)
        hash = Math.imul(hash ^ string.charCodeAt(i), 16777619) >>> 0;
    return hash;
}
async function load(url, options) {
    const response = await fetch(url, options);
    const bytes = new Uint8Array(await response.arrayBuffer());
    const corsReply = response.headers.get("X-Bench-Reply") || "";
    return { status: response.status, path: new URL(response.url).pathname, corsReply, bytes };
}
async function runLoads(count, concurrency, makeRequest) {
    let hash = 2166136261, bytes = 0;
    for (let start = 0; start < count; start += concurrency) {
        const batch = [];
        for (let i = start; i < Math.min(count, start + concurrency); ++i)
            batch.push(load(...makeRequest(i)));
        for (const result of await Promise.all(batch)) {
            hash = hashString(hash, result.status + " " + result.path + " " + result.corsReply + " ");
            hash = hashBytes(hash, result.bytes);
            bytes += result.bytes.length;
        }
    }
    return hash.toString(16).padStart(8, "0") + " " + bytes;
}
const noStore = { cache: "no-store" };
const shapes = {
    SmallLoads: () => runLoads(10000, 16, i => ["/small/" + i, noStore]),
    LargeBody: () => runLoads(1, 1, i => ["/large", noStore]),
    Redirects: () => runLoads(1000, 16, i => ["/redirect/" + i + "/0", noStore]),
    CORSPreflight: () => runLoads(1000, 16, i => [crossOrigin + "/cors/" + i, { cache: "no-store", mode: "cors", headers: { "X-Bench": String(i) } }]),
};
)JS"sv;

struct PageResult {
    bool done { false };
    std::string value;
};

static void didFinishNavigation(WKPageRef, WKNavigationRef, WKTypeRef, const void* context)
{
    *static_cast<bool*>(const_cast<void*>(context)) = true;
}

static void didRunShape(WKTypeRef result, WKErrorRef error, void* context)
{
    auto& pageResult = *static_cast<PageResult*>(context);
    EXPECT_NULL(error);
    if (result && WKGetTypeID(result) == WKStringGetTypeID())
        pageResult.value = Util::toSTD(static_cast<WKStringRef>(result));
    pageResult.done = true;
}

struct PassResult {
    uint64_t checksum { 0 };
    uint64_t bytes { 0 };
};

static bool runsBenchmarks()
{
    auto* value = getenv("WEBKIT_RUN_BENCHMARKS");
    return value && *value && std::string_view { value } != "0";
}

// Loads the page from `server` (with `crossOrigin` as the second origin), then runs the shape's loads: one pass and its
// checksum against the recorded one, and with WEBKIT_RUN_BENCHMARKS=1 passes for at least a second, then the line.
static void runLoadShape(ASCIILiteral name, uint64_t expectedChecksum)
{
    LoopbackServer crossOriginServer;
    LoopbackServer server;
    server.setPageScript(std::string { pageScript } + "const crossOrigin = \"" + crossOriginServer.origin() + "\";");

    auto context = adoptWK(WKContextCreateWithConfiguration(nullptr));
    PlatformWebView webView(context.get());
    bool didFinishLoad = false;
    WKPageNavigationClientV0 navigationClient { };
    navigationClient.base.version = 0;
    navigationClient.base.clientInfo = &didFinishLoad;
    navigationClient.didFinishNavigation = didFinishNavigation;
    WKPageSetPageNavigationClient(webView.page(), &navigationClient.base);
    auto url = adoptWK(WKURLCreateWithUTF8CString((server.origin() + "/").c_str()));
    WKPageLoadURL(webView.page(), url.get());
    Util::run(&didFinishLoad);

    auto script = Util::toWK(("return await shapes." + std::string { name.characters() } + "();").c_str());
    auto arguments = adoptWK(WKDictionaryCreate(nullptr, nullptr, 0));
    auto pass = [&] {
        PageResult result;
        WKPageCallAsyncJavaScript(webView.page(), script.get(), arguments.get(), nullptr, &result, didRunShape);
        Util::run(&result.done);
        auto space = result.value.find(' ');
        EXPECT_NE(space, std::string::npos);
        if (space == std::string::npos)
            return PassResult { };
        return PassResult { strtoull(result.value.substr(0, space).c_str(), nullptr, 16), strtoull(result.value.substr(space + 1).c_str(), nullptr, 10) };
    };

    auto first = pass();
    EXPECT_EQ(first.checksum, expectedChecksum);
    if (!runsBenchmarks())
        return;
    uint64_t totalBytes = 0;
    auto start = MonotonicTime::now();
    for (unsigned passes = 0; passes < 3 || (MonotonicTime::now() - start).seconds() < 1; ++passes) {
        auto result = pass();
        EXPECT_EQ(result.checksum, first.checksum);
        totalBytes += result.bytes;
    }
    double elapsed = (MonotonicTime::now() - start).seconds();
    SAFE_PRINTF("%s: %.1f ms %.2f MB/s checksum=%08llx\n", name, elapsed * 1000, totalBytes / 1e6 / elapsed, static_cast<unsigned long long>(first.checksum));
    fflush(stdout);
}

TEST(NetworkLoaderBench, StartUp)
{
}

// 10,000 loads of 1 KB, 16 at a time.
TEST(NetworkLoaderBench, SmallLoads)
{
    runLoadShape("SmallLoads"_s, 0xf6390c70);
}

// One load of 64 MB, written by the server in 16 KB pieces.
TEST(NetworkLoaderBench, LargeBody)
{
    runLoadShape("LargeBody"_s, 0x676ce30f);
}

// 1,000 chains of 5 redirects and a 1 KB body, 16 at a time.
TEST(NetworkLoaderBench, Redirects)
{
    runLoadShape("Redirects"_s, 0xe0d28083);
}

// 1,000 cross-origin loads with a header that needs a preflight, each to its own URL so that none is in the preflight cache.
TEST(NetworkLoaderBench, CORSPreflight)
{
    runLoadShape("CORSPreflight"_s, 0xfbab301a);
}

} // namespace NetworkLoaderBench

} // namespace TestWebKitAPI

#endif // WK_HAVE_C_SPI
