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

#import "config.h"

#import "Helpers/PlatformUtilities.h"
#import "Helpers/Test.h"
#import "Helpers/cocoa/HTTPServer.h"
#import "Helpers/cocoa/TestNavigationDelegate.h"
#import "Helpers/cocoa/TestUIDelegate.h"
#import "Helpers/cocoa/TestWKWebView.h"
#import "Helpers/cocoa/WKWebViewConfigurationExtras.h"
#import <WebKit/WKContext.h>
#import <WebKit/WKDownload.h>
#import <WebKit/WKDownloadDelegate.h>
#import <WebKit/WKHTTPCookieStorePrivate.h>
#import <WebKit/WKWebViewConfigurationPrivate.h>
#import <WebKit/WKWebViewPrivate.h>
#import <WebKit/WKWebsiteDataStorePrivate.h>
#import <WebKit/WKWebsiteDataStoreRef.h>
#import <WebKit/_WKDataTask.h>
#import <WebKit/_WKDataTaskDelegate.h>
#import <WebKit/_WKWebsiteDataStoreConfiguration.h>
#import <algorithm>
#import <cstdio>
#import <cstdlib>
#import <libproc.h>
#import <mach/mach_time.h>
#import <optional>
#import <string>
#import <vector>
#import <wtf/MonotonicTime.h>
#import <wtf/NeverDestroyed.h>
#import <wtf/RetainPtr.h>
#import <wtf/SHA1.h>
#import <wtf/StdLibExtras.h>
#import <wtf/cocoa/SpanCocoa.h>
#import <wtf/cocoa/TypeCastsCocoa.h>
#import <wtf/text/Base64.h>
#import <wtf/text/MakeString.h>
#import <wtf/text/StringBuilder.h>
#import <wtf/text/StringToIntegerConversion.h>

// Measures the network process's Cocoa back end through the API the web and UI processes use: a local HTTP server
// answers requests that a persistent data store's NSURLSession carries (page fetch()es, which reach the session's
// WKNetworkSessionDelegate through NetworkDataTaskCocoa, and _WKDataTask, whose per-task WKURLSessionTaskDelegate
// NSURLSession calls instead, and WKDownload), the cookie store and the page's document.cookie
// reach the storage session, and the data store's testing entries are messages the NetworkProcess handles.
// Each test runs one pass over deterministic inputs and EXPECT_EQs the digest of what it observed (ports, timing and
// the order of independent completions are not in it); with WEBKIT_RUN_BENCHMARKS=1 it repeats the pass for at least
// a second and prints the time and the megabytes the pass moves per second. A shape that is a round trip of small
// messages counts a nominal 64 bytes for each. Each test's expected digest is fixed; an expected 0 prints the digest
// instead of checking it.

namespace TestWebKitAPI::NetworkCocoaBench {

// The 64-bit FNV-1a offset basis and prime, for the byte-stream digests below.
constexpr uint64_t fnvOffset = 1469598103934665603ull;
constexpr uint64_t fnvPrime = 1099511628211ull;

} // namespace TestWebKitAPI::NetworkCocoaBench

@interface NetworkCocoaBenchDataTaskDelegate : NSObject <_WKDataTaskDelegate> {
@public
    NSInteger challengeMode; // -1: reject the protection space; else an NSURLSessionAuthChallengeDisposition
    BOOL followRedirects;
    unsigned redirects;
    unsigned challenges;
    NSInteger statusCode;
    NSInteger errorCode; // 0 for none
    uint64_t bodyBytes;
    uint64_t bodyHash;
    uint64_t redirectHash;
    bool done;
}
@end

@implementation NetworkCocoaBenchDataTaskDelegate

- (instancetype)init
{
    if (!(self = [super init]))
        return nil;
    challengeMode = -1;
    followRedirects = YES;
    bodyHash = TestWebKitAPI::NetworkCocoaBench::fnvOffset;
    redirectHash = TestWebKitAPI::NetworkCocoaBench::fnvOffset;
    return self;
}

- (void)dataTask:(_WKDataTask *)dataTask didReceiveAuthenticationChallenge:(NSURLAuthenticationChallenge *)challenge completionHandler:(void (^)(NSURLSessionAuthChallengeDisposition, NSURLCredential *))completionHandler
{
    ++challenges;
    if (challengeMode < 0) {
        completionHandler(NSURLSessionAuthChallengeRejectProtectionSpace, nil);
        return;
    }
    auto disposition = static_cast<NSURLSessionAuthChallengeDisposition>(challengeMode);
    if (disposition == NSURLSessionAuthChallengeUseCredential)
        completionHandler(disposition, [NSURLCredential credentialWithUser:@"user" password:@"password" persistence:NSURLCredentialPersistenceNone]);
    else
        completionHandler(disposition, nil);
}

- (void)dataTask:(_WKDataTask *)dataTask willPerformHTTPRedirection:(NSHTTPURLResponse *)response newRequest:(NSURLRequest *)request decisionHandler:(void (^)(_WKDataTaskRedirectPolicy))decisionHandler
{
    ++redirects;
    for (unsigned char byte : std::string(request.URL.path.UTF8String)) {
        redirectHash ^= byte;
        redirectHash *= TestWebKitAPI::NetworkCocoaBench::fnvPrime;
    }
    redirectHash ^= static_cast<uint64_t>(response.statusCode);
    redirectHash *= TestWebKitAPI::NetworkCocoaBench::fnvPrime;
    decisionHandler(followRedirects ? _WKDataTaskRedirectPolicyAllow : _WKDataTaskRedirectPolicyCancel);
}

- (void)dataTask:(_WKDataTask *)dataTask didReceiveResponse:(NSURLResponse *)response decisionHandler:(void (^)(_WKDataTaskResponsePolicy))decisionHandler
{
    statusCode = [dynamic_objc_cast<NSHTTPURLResponse>(response) statusCode];
    decisionHandler(_WKDataTaskResponsePolicyAllow);
}

- (void)dataTask:(_WKDataTask *)dataTask didReceiveData:(NSData *)data
{
    // A byte stream hash, so that how the data was split into chunks is not in it.
    auto bytes = span(data);
    for (auto byte : bytes) {
        bodyHash ^= byte;
        bodyHash *= TestWebKitAPI::NetworkCocoaBench::fnvPrime;
    }
    bodyBytes += bytes.size();
}

- (void)dataTask:(_WKDataTask *)dataTask didCompleteWithError:(NSError *)error
{
    errorCode = error ? error.code : 0;
    done = true;
}

@end

@interface NetworkCocoaBenchDownloadDelegate : NSObject <WKDownloadDelegate> {
@public
    RetainPtr<NSURL> destination;
    bool finished;
    NSInteger errorCode;
}
@end

@implementation NetworkCocoaBenchDownloadDelegate

- (void)download:(WKDownload *)download decideDestinationUsingResponse:(NSURLResponse *)response suggestedFilename:(NSString *)suggestedFilename completionHandler:(void (^)(NSURL *))completionHandler
{
    completionHandler(destination.get());
}

- (void)downloadDidFinish:(WKDownload *)download
{
    finished = true;
}

- (void)download:(WKDownload *)download didFailWithError:(NSError *)error resumeData:(NSData *)resumeData
{
    errorCode = error.code;
    finished = true;
}

@end

namespace TestWebKitAPI {

namespace NetworkCocoaBench {

static void serve(Connection);

class Checksum {
public:
    uint64_t value() const { return m_value; }
    void add(uint64_t word)
    {
        for (unsigned i = 0; i < 8; ++i)
            addByte((word >> (8 * i)) & 0xff);
    }
    void add(const std::string& string)
    {
        add(string.size());
        for (unsigned char byte : string)
            addByte(byte);
    }

private:
    void addByte(uint8_t byte)
    {
        m_value ^= byte;
        m_value *= fnvPrime;
    }
    uint64_t m_value { fnvOffset };
};

static bool runsBenchmarks()
{
    auto* value = getenv("WEBKIT_RUN_BENCHMARKS");
    return value && *value && std::string(value) != "0";
}

static std::string toStdString(NSString *string)
{
    return string ? std::string(string.UTF8String) : std::string();
}

// A fixed pseudo-random byte stream per seed.
static Vector<uint8_t> makeBytes(uint32_t seed, size_t size)
{
    Vector<uint8_t> bytes(size);
    uint32_t state = seed * 2654435761u + 12345u;
    for (size_t i = 0; i < size; ++i) {
        state = state * 1664525u + 1013904223u;
        bytes[i] = static_cast<uint8_t>(state >> 24);
    }
    return bytes;
}

constexpr unsigned chunkCount = 64;
constexpr size_t chunkSize = 16 * 1024;
constexpr size_t downloadSize = 4 * 1024 * 1024;
constexpr unsigned redirectChains = 16;
constexpr unsigned redirectHops = 8;
constexpr unsigned pageSubresources = 12;

static Vector<uint8_t> toUTF8Vector(const String& string)
{
    return HTTPResponse(string).body;
}

static void sendResponse(Connection connection, unsigned status, Vector<WTF::KeyValuePair<String, String>>&& headers, Vector<uint8_t>&& body)
{
    headers.append({ "Cache-Control"_s, "no-store"_s });
    HTTPResponse response(WTF::move(body));
    response.statusCode = status;
    response.headerFields = WTF::move(headers);
    connection.send(response.serialize(), [connection] {
        serve(connection);
    });
}

static void sendChunks(Connection connection, unsigned index, unsigned count, size_t size, uint32_t seed, CompletionHandler<void()>&& completion)
{
    if (index == count) {
        completion();
        return;
    }
    connection.send(makeBytes(seed + index, size), [connection, index, count, size, seed, completion = WTF::move(completion)] mutable {
        sendChunks(connection, index + 1, count, size, seed, WTF::move(completion));
    });
}

// A response whose body goes out in count writes, so that the delegate sees the data in pieces.
static void sendChunked(Connection connection, ASCIILiteral contentType, unsigned count, size_t size, uint32_t seed)
{
    auto header = makeString("HTTP/1.1 200 OK\r\nContent-Type: "_s, contentType, "\r\nCache-Control: no-store\r\nContent-Length: "_s, count * size, "\r\n\r\n"_s);
    connection.send(WTF::move(header), [connection, count, size, seed] {
        sendChunks(connection, 0, count, size, seed, [connection] {
            serve(connection);
        });
    });
}

static String pageHTML(unsigned index)
{
    StringBuilder builder;
    builder.append("<!DOCTYPE html><html><head><title>replay</title><link rel=stylesheet href='/sub/style.css?p="_s, index, "'><script src='/sub/a.js?p="_s, index, "'></script></head><body>"_s);
    for (unsigned i = 0; i < pageSubresources; ++i)
        builder.append("<img width=4 height=4 src='/sub/img"_s, i, ".png?p="_s, index, "'>"_s);
    builder.append("<script>window.replayPromise = (async () => { let sum = 0; document.cookie = 'replay=1; path=/'; "_s);
    builder.append("for (const path of ['/sub/data0', '/sub/data1', '/r/0/3', '/sub/data2']) { const response = await fetch(path + '?p="_s, index, "'); const text = await response.text(); sum = (sum * 31 + text.length + response.status) % 1000003; } "_s);
    builder.append("return 'digest:' + sum + ':' + document.cookie.length; })();</script></body></html>"_s);
    return builder.toString();
}

static void serve(Connection connection)
{
    connection.receiveHTTPRequest([connection](Vector<char>&& request) {
        String path = HTTPServer::parsePath(request);
        auto parts = path.split('?');
        String route = parts.isEmpty() ? path : parts[0];
        auto segments = route.split('/');
        auto segment = [&](size_t i) -> String {
            return i < segments.size() ? segments[i] : String();
        };
        String first = segment(0);

        if (first == "chunks"_s)
            return sendChunked(connection, "application/octet-stream"_s, chunkCount, chunkSize, 7);
        if (first == "download"_s)
            return sendChunked(connection, "application/octet-stream"_s, 64, downloadSize / 64, 99);
        if (first == "r"_s) {
            // /r/<chain>/<hops left>: a 302 to one fewer hops, and a small 200 at none.
            unsigned chain = parseInteger<unsigned>(segment(1)).value_or(0);
            unsigned hops = parseInteger<unsigned>(segment(2)).value_or(0);
            if (!hops)
                return sendResponse(connection, 200, { { "Content-Type"_s, "text/plain"_s } }, makeBytes(chain, 256));
            return sendResponse(connection, 302, { { "Location"_s, makeString("/r/"_s, chain, '/', hops - 1) } }, { });
        }
        if (first == "auth"_s && segments.size() > 1) {
            // /auth/<pass>/<round>/<mode>/x (the page-fetch ChallengeDisposition): a realm and a directory of its own per
            // request, and only the exact user:password credential is accepted.
            if (contains(request.span(), "Authorization: Basic dXNlcjpwYXNzd29yZA=="_span))
                return sendResponse(connection, 200, { { "Content-Type"_s, "text/plain"_s } }, makeBytes(5, 512));
            return sendResponse(connection, 401, { { "WWW-Authenticate"_s, makeString("Basic realm=\"bench-"_s, segment(1), '-', segment(2), '-', segment(3), '\"') } }, { });
        }
        if (first == "auth"_s) {
            if (contains(request.span(), "Authorization: Basic"_span))
                return sendResponse(connection, 200, { { "Content-Type"_s, "text/plain"_s } }, makeBytes(5, 512));
            return sendResponse(connection, 401, { { "WWW-Authenticate"_s, "Basic realm=\"bench\""_s } }, { });
        }
        if (first == "small"_s)
            return sendResponse(connection, 200, { { "Content-Type"_s, "text/plain"_s } }, makeBytes(parseInteger<unsigned>(segment(1)).value_or(0), 1024));
        if (first == "page"_s) {
            auto html = pageHTML(parseInteger<unsigned>(parts.size() > 1 ? parts[1] : String()).value_or(0));
            return sendResponse(connection, 200, { { "Content-Type"_s, "text/html"_s }, { "Set-Cookie"_s, "server=1; Path=/"_s } }, toUTF8Vector(html));
        }
        if (first == "sub"_s) {
            String name = segment(1);
            if (name.endsWith(".css"_s))
                return sendResponse(connection, 200, { { "Content-Type"_s, "text/css"_s } }, toUTF8Vector("body { margin: 0; color: #123456; } img { display: block; }"_s));
            if (name.endsWith(".js"_s))
                return sendResponse(connection, 200, { { "Content-Type"_s, "text/javascript"_s } }, toUTF8Vector("window.subresourceLoaded = true;"_s));
            if (name.endsWith(".png"_s))
                return sendResponse(connection, 200, { { "Content-Type"_s, "image/svg+xml"_s } }, toUTF8Vector("<svg xmlns='http://www.w3.org/2000/svg' width='4' height='4'><rect width='4' height='4' fill='red'/></svg>"_s));
            return sendResponse(connection, 200, { { "Content-Type"_s, "text/plain"_s } }, makeBytes(name.length(), 2048));
        }
        sendResponse(connection, 200, { { "Content-Type"_s, "text/html"_s } }, toUTF8Vector("<!DOCTYPE html><body>blank</body>"_s));
    });
}

// The https server of ChallengeDisposition's ServerTrust rounds: every response carries Connection: close and the
// connection is ended after it, so each request is a new TLS connection (a trust challenge each), and
// Access-Control-Allow-Origin, so the page's cross-origin fetch ends by the challenge's disposition and not by CORS.
static void serveTrust(Connection connection)
{
    connection.receiveHTTPRequest([connection](Vector<char>&&) mutable {
        HTTPResponse response(makeBytes(3, 256));
        response.statusCode = 200;
        response.headerFields = { { "Content-Type"_s, "text/plain"_s }, { "Access-Control-Allow-Origin"_s, "*"_s }, { "Cache-Control"_s, "no-store"_s }, { "Connection"_s, "close"_s } };
        connection.send(response.serialize(), [connection] mutable {
            connection.terminate();
        });
    });
}

// The local server, a persistent data store with every directory under a temporary one, and a web view that
// supplies the request context of the data tasks and downloads.
class Fixture {
public:
    Fixture()
        : m_server(&serve)
    {
        m_directory = adoptNS([[NSURL alloc] initFileURLWithPath:[NSTemporaryDirectory() stringByAppendingPathComponent:[NSUUID UUID].UUIDString] isDirectory:YES]);
        [[NSFileManager defaultManager] createDirectoryAtURL:m_directory.get() withIntermediateDirectories:YES attributes:nil error:nil];
        RetainPtr storeConfiguration = adoptNS([[_WKWebsiteDataStoreConfiguration alloc] initWithDirectory:m_directory.get()]);
        m_dataStore = adoptNS([[WKWebsiteDataStore alloc] _initWithConfiguration:storeConfiguration.get()]);
        [m_dataStore _setResourceLoadStatisticsEnabled:NO];
        m_webView = makeWebView(nil);
        [m_webView synchronouslyLoadRequest:m_server.request("/blank"_s)];
    }

    ~Fixture()
    {
        m_extraWebViews.clear();
        m_fastTrustWebView = nil;
        m_fastTrustStore = nil;
        m_webView = nil;
        m_dataStore = nil;
        [[NSFileManager defaultManager] removeItemAtURL:m_directory.get() error:nil];
    }

    HTTPServer& server() { return m_server; }
    TestWKWebView *webView() { return m_webView.get(); }
    WKWebsiteDataStore *dataStore() { return m_dataStore.get(); }
    NSURL *directory() { return m_directory.get(); }

    // A second persistent store with fastServerTrustEvaluationEnabled (NetworkSessionCocoa.mm:641-660), and a web view of it.
    TestWKWebView *fastTrustWebView()
    {
        if (!m_fastTrustWebView) {
            RetainPtr directory = adoptNS([[NSURL alloc] initFileURLWithPath:[[m_directory.get() path] stringByAppendingPathComponent:@"fast-trust"] isDirectory:YES]);
            [[NSFileManager defaultManager] createDirectoryAtURL:directory.get() withIntermediateDirectories:YES attributes:nil error:nil];
            RetainPtr storeConfiguration = adoptNS([[_WKWebsiteDataStoreConfiguration alloc] initWithDirectory:directory.get()]);
            [storeConfiguration setFastServerTrustEvaluationEnabled:YES];
            m_fastTrustStore = adoptNS([[WKWebsiteDataStore alloc] _initWithConfiguration:storeConfiguration.get()]);
            [m_fastTrustStore _setResourceLoadStatisticsEnabled:NO];
            RetainPtr configuration = adoptNS([[WKWebViewConfiguration alloc] init]);
            [configuration setWebsiteDataStore:m_fastTrustStore.get()];
            m_fastTrustWebView = adoptNS([[TestWKWebView alloc] initWithFrame:NSMakeRect(0, 0, 400, 300) configuration:configuration.get()]);
            [m_fastTrustWebView synchronouslyLoadRequest:m_server.request("/blank"_s)];
        }
        return m_fastTrustWebView.get();
    }

    RetainPtr<TestWKWebView> makeWebView(NSString *attributedBundleIdentifier)
    {
        RetainPtr configuration = adoptNS([[WKWebViewConfiguration alloc] init]);
        [configuration setWebsiteDataStore:m_dataStore.get()];
        if (attributedBundleIdentifier)
            configuration.get()._attributedBundleIdentifier = attributedBundleIdentifier;
        return adoptNS([[TestWKWebView alloc] initWithFrame:NSMakeRect(0, 0, 400, 300) configuration:configuration.get()]);
    }

    // Web views, each of its own session set, that stay until the fixture goes.
    Vector<RetainPtr<TestWKWebView>>& extraWebViews() { return m_extraWebViews; }

private:
    HTTPServer m_server;
    RetainPtr<NSURL> m_directory;
    RetainPtr<WKWebsiteDataStore> m_dataStore;
    RetainPtr<TestWKWebView> m_webView;
    Vector<RetainPtr<TestWKWebView>> m_extraWebViews;
    RetainPtr<WKWebsiteDataStore> m_fastTrustStore;
    RetainPtr<TestWKWebView> m_fastTrustWebView;
};

struct PassResult {
    uint64_t bytes { 0 }; // what the pass moved, for the rate
};

// One _WKDataTask to its completion: the delegate's counters hold what the session reported.
static RetainPtr<NetworkCocoaBenchDataTaskDelegate> runDataTask(TestWKWebView *webView, NSURLRequest *request, NSInteger challengeMode = -1, BOOL followRedirects = YES)
{
    RetainPtr delegate = adoptNS([[NetworkCocoaBenchDataTaskDelegate alloc] init]);
    delegate.get()->challengeMode = challengeMode;
    delegate.get()->followRedirects = followRedirects;
    __block RetainPtr<_WKDataTask> retainedTask;
    __block bool started = false;
    [webView _dataTaskWithRequest:request completionHandler:^(_WKDataTask *task) {
        retainedTask = task;
        task.delegate = delegate.get();
        started = true;
    }];
    Util::run(&started);
    Util::run(&delegate.get()->done);
    return delegate;
}

static void addTaskResult(Checksum* checksum, NetworkCocoaBenchDataTaskDelegate *delegate)
{
    if (!checksum)
        return;
    checksum->add(static_cast<uint64_t>(delegate->statusCode));
    checksum->add(static_cast<uint64_t>(delegate->errorCode));
    checksum->add(delegate->bodyBytes);
    checksum->add(delegate->bodyHash);
    checksum->add(delegate->redirects);
    checksum->add(delegate->redirectHash);
    checksum->add(delegate->challenges);
}

static PassResult dataTaskResponseAndData(Fixture& fixture, Checksum* checksum)
{
    PassResult result;
    for (unsigned i = 0; i < 16; ++i) {
        auto delegate = runDataTask(fixture.webView(), fixture.server().request("/chunks"_s));
        addTaskResult(checksum, delegate.get());
        result.bytes += delegate.get()->bodyBytes;
    }
    return result;
}

static PassResult dataTaskRedirectChain(Fixture& fixture, Checksum* checksum)
{
    PassResult result;
    for (unsigned chain = 0; chain < redirectChains; ++chain) {
        auto delegate = runDataTask(fixture.webView(), fixture.server().request(makeString("/r/"_s, chain, '/', redirectHops)));
        addTaskResult(checksum, delegate.get());
        result.bytes += delegate.get()->bodyBytes + 200 * delegate.get()->redirects;
    }
    // A policy that cancels the first redirect ends the task with an error and no body.
    auto cancelled = runDataTask(fixture.webView(), fixture.server().request("/r/99/3"_s), -1, NO);
    addTaskResult(checksum, cancelled.get());
    return result;
}

static PassResult dataTaskChallengeDisposition(Fixture& fixture, Checksum* checksum)
{
    PassResult result;
    const NSInteger modes[] = { NSURLSessionAuthChallengeUseCredential, NSURLSessionAuthChallengePerformDefaultHandling, NSURLSessionAuthChallengeCancelAuthenticationChallenge, NSURLSessionAuthChallengeRejectProtectionSpace, -1 };
    for (unsigned round = 0; round < 8; ++round) {
        for (NSInteger mode : modes) {
            auto delegate = runDataTask(fixture.webView(), fixture.server().request("/auth"_s), mode);
            addTaskResult(checksum, delegate.get());
            result.bytes += delegate.get()->bodyBytes + 256;
        }
    }
    return result;
}

// The three shapes below go through the page's fetch(): NetworkDataTaskCocoa under the session's WKNetworkSessionDelegate,
// the delegate in WKNetworkSessionDelegate.swift (the _WKDataTask passes above reach WKURLSessionTaskDelegate instead).
static NSString *stringResult(TestWKWebView *webView, NSString *script, NSDictionary *arguments = nil)
{
    return dynamic_objc_cast<NSString>([webView objectByCallingAsyncFunction:script withArguments:arguments]);
}

static PassResult delegateResponseAndData(Fixture& fixture, Checksum* checksum)
{
    PassResult result;
    // 16 fetches of the 1 MiB body, read as an ArrayBuffer; what is kept is its length and its SHA-256, not how it was chunked.
    NSString *observed = stringResult(fixture.webView(), @"const out = [];"
        "for (let i = 0; i < 16; ++i) {"
        "  const response = await fetch('/chunks?i=' + i);"
        "  const buffer = await response.arrayBuffer();"
        "  const digest = new Uint8Array(await crypto.subtle.digest('SHA-256', buffer));"
        "  out.push(response.status + ':' + buffer.byteLength + ':' + Array.from(digest.slice(0, 8)).map(x => x.toString(16).padStart(2, '0')).join(''));"
        "}"
        "return out.join(';');");
    if (checksum)
        checksum->add(toStdString(observed));
    result.bytes = 16 * chunkCount * chunkSize;
    return result;
}

static PassResult redirectChain(Fixture& fixture, Checksum* checksum)
{
    PassResult result;
    // 16 chains of redirectHops 302s, then one that the page's redirect: 'error' mode cancels at the first hop.
    NSString *observed = stringResult(fixture.webView(), [NSString stringWithFormat:@"const out = [];"
        "for (let chain = 0; chain < %u; ++chain) {"
        "  const response = await fetch('/r/' + chain + '/%u');"
        "  const buffer = await response.arrayBuffer();"
        "  out.push(response.status + ':' + response.redirected + ':' + new URL(response.url).pathname + ':' + buffer.byteLength);"
        "}"
        "try { await fetch('/r/99/3', { redirect: 'error' }); out.push('followed'); } catch (e) { out.push('error:' + e.name); }"
        "return out.join(';');", redirectChains, redirectHops]);
    if (checksum)
        checksum->add(toStdString(observed));
    result.bytes = redirectChains * (256 + 200 * redirectHops);
    return result;
}

// What the navigation delegate's challenge handler does: mode is set by the pass before each fetch.
// Basic: 0 UseCredential (user:password), 1 a wrong credential and then Cancel, 2 PerformDefaultHandling, 3 Cancel,
// 4 RejectProtectionSpace. ServerTrust: 0 UseCredential (the server's trust), 1 PerformDefaultHandling, 2 Cancel, 3 Reject.
struct ChallengeState {
    NSInteger mode { 0 };
    unsigned basicChallenges { 0 };
    unsigned trustChallenges { 0 };
};

static RetainPtr<TestNavigationDelegate> makeChallengeDelegate(ChallengeState* state)
{
    RetainPtr delegate = adoptNS([[TestNavigationDelegate alloc] init]);
    delegate.get().didReceiveAuthenticationChallenge = ^(WKWebView *, NSURLAuthenticationChallenge *challenge, void (^completionHandler)(NSURLSessionAuthChallengeDisposition, NSURLCredential *)) {
        NSString *method = challenge.protectionSpace.authenticationMethod;
        if ([method isEqualToString:NSURLAuthenticationMethodServerTrust]) {
            ++state->trustChallenges;
            switch (state->mode) {
            case 0:
                completionHandler(NSURLSessionAuthChallengeUseCredential, [NSURLCredential credentialForTrust:challenge.protectionSpace.serverTrust]);
                return;
            case 1:
                completionHandler(NSURLSessionAuthChallengePerformDefaultHandling, nil);
                return;
            case 2:
                completionHandler(NSURLSessionAuthChallengeCancelAuthenticationChallenge, nil);
                return;
            default:
                completionHandler(NSURLSessionAuthChallengeRejectProtectionSpace, nil);
                return;
            }
        }
        if ([method isEqualToString:NSURLAuthenticationMethodHTTPBasic]) {
            ++state->basicChallenges;
            // NSURLCredentialPersistenceNone: a credential kept for the session would be sent in advance to later URLs of its directory.
            switch (state->mode) {
            case 0:
                completionHandler(NSURLSessionAuthChallengeUseCredential, [NSURLCredential credentialWithUser:@"user" password:@"password" persistence:NSURLCredentialPersistenceNone]);
                return;
            case 1:
                if (!challenge.previousFailureCount)
                    completionHandler(NSURLSessionAuthChallengeUseCredential, [NSURLCredential credentialWithUser:@"user" password:@"wrong" persistence:NSURLCredentialPersistenceNone]);
                else
                    completionHandler(NSURLSessionAuthChallengeCancelAuthenticationChallenge, nil);
                return;
            case 2:
                completionHandler(NSURLSessionAuthChallengePerformDefaultHandling, nil);
                return;
            case 3:
                completionHandler(NSURLSessionAuthChallengeCancelAuthenticationChallenge, nil);
                return;
            default:
                completionHandler(NSURLSessionAuthChallengeRejectProtectionSpace, nil);
                return;
            }
        }
        completionHandler(NSURLSessionAuthChallengePerformDefaultHandling, nil);
    };
    return delegate;
}

static NSString *fetchOutcome(TestWKWebView *webView, NSString *url)
{
    return stringResult(webView, @"try { const response = await fetch(url); const buffer = await response.arrayBuffer(); return response.status + ':' + buffer.byteLength; } catch (e) { return 'error'; }", @{ @"url": url });
}

static unsigned challengePass;

static PassResult challengeDisposition(Fixture& fixture, Checksum* checksum)
{
    PassResult result;
    // The checksum pass is pass 0; later passes count up, so no two requests of a run have a path in common.
    unsigned pass = checksum ? 0 : ++challengePass;
    ChallengeState state;
    auto delegate = makeChallengeDelegate(&state);
    fixture.webView().navigationDelegate = delegate.get();

    // (i) Basic, 5 modes x 8 rounds, each request a realm and a directory of its own: 40 requests, 48 challenges.
    for (unsigned round = 0; round < 8; ++round) {
        for (NSInteger mode = 0; mode < 5; ++mode) {
            state.mode = mode;
            NSString *url = fixture.server().request(makeString("/auth/"_s, pass, '/', round, '/', mode, "/x"_s)).URL.absoluteString;
            NSString *outcome = fetchOutcome(fixture.webView(), url);
            if (checksum)
                checksum->add(toStdString(outcome));
            result.bytes += 256;
        }
    }
    unsigned basicChallenges = state.basicChallenges;
    EXPECT_EQ(basicChallenges, 48u); // below 48 a credential was sent in advance: the pass is not recorded

    // (ii) ServerTrust, 4 dispositions x 2 rounds against the https server, in the fixture's store (fast evaluation off)
    // and in a second store with it on: 16 requests, each a new TLS connection.
    std::string outcomes[2];
    // Each store and round has a server of its own, made for the pass, and UseCredential comes last in its round: a
    // trust the client has accepted for a host and port is not asked again of the later requests to it, and is
    // accepted by them whatever their disposition.
    for (unsigned store = 0; store < 2; ++store) {
        TestWKWebView *webView = store ? fixture.fastTrustWebView() : fixture.webView();
        webView.navigationDelegate = delegate.get();
        for (unsigned round = 0; round < 2; ++round) {
            HTTPServer trustServer(&serveTrust, HTTPServer::Protocol::Https);
            std::string roundOutcomes[4];
            for (NSInteger mode : { 1, 2, 3, 0 }) {
                state.mode = mode;
                NSString *url = trustServer.request(makeString("/trust/"_s, pass, '/', store, '/', round, '/', mode)).URL.absoluteString;
                NSString *outcome = fetchOutcome(webView, url);
                if (checksum)
                    checksum->add(toStdString(outcome));
                roundOutcomes[mode] = toStdString(outcome);
                result.bytes += 256;
            }
            if (!round) {
                for (unsigned mode = 0; mode < 4; ++mode)
                    outcomes[store] += (mode ? " " : "") + roundOutcomes[mode];
            }
        }
    }
    if (checksum) {
        checksum->add(basicChallenges);
        checksum->add(state.trustChallenges);
        fputs([NSString stringWithFormat:@"ChallengeDisposition: basic challenges %u, trust challenges %u; trust outcomes (UseCredential, PerformDefaultHandling, Cancel, Reject) fast off: %@, fast on: %@\n", basicChallenges, state.trustChallenges, @(outcomes[0].c_str()), @(outcomes[1].c_str())].UTF8String, stdout);
        fflush(stdout);
    }
    fixture.webView().navigationDelegate = nil;
    fixture.fastTrustWebView().navigationDelegate = nil;
    return result;
}

static RetainPtr<NSHTTPCookie> makeCookie(unsigned index)
{
    static NSString *const domains[] = { @"a.example", @"b.example", @"www.a.example", @"cdn.b.example", @"c.example", @"sub.www.a.example" };
    static NSString *const paths[] = { @"/", @"/x", @"/x/y", @"/z" };
    NSMutableDictionary *properties = [NSMutableDictionary dictionary];
    properties[NSHTTPCookieName] = [NSString stringWithFormat:@"c%u", index];
    properties[NSHTTPCookieValue] = [NSString stringWithFormat:@"value-%u-%u", index, index * 7919u % 10007u];
    properties[NSHTTPCookieDomain] = domains[index % std::size(domains)];
    properties[NSHTTPCookiePath] = paths[(index / 6) % std::size(paths)];
    if (!(index % 3))
        properties[NSHTTPCookieSecure] = @"TRUE";
    if (!(index % 4))
        properties[NSHTTPCookieSameSitePolicy] = NSHTTPCookieSameSiteStrict;
    else if (index % 4 == 1)
        properties[NSHTTPCookieSameSitePolicy] = NSHTTPCookieSameSiteLax;
    if (index % 2)
        properties[NSHTTPCookieExpires] = [NSDate dateWithTimeIntervalSince1970:4102444800.0 + index]; // far past the expiry cap
    if (!(index % 5))
        properties[@"HttpOnly"] = @"TRUE";
    return [NSHTTPCookie cookieWithProperties:properties];
}

constexpr unsigned populatedCookies = 300;

static void populateCookieStore(Fixture& fixture)
{
    auto *store = fixture.dataStore().httpCookieStore;
    for (unsigned i = 0; i < populatedCookies; ++i) {
        __block bool done = false;
        [store setCookie:makeCookie(i).get() completionHandler:^{
            done = true;
        }];
        Util::run(&done);
    }
}

static void addCookies(Checksum* checksum, NSArray<NSHTTPCookie *> *cookies)
{
    if (!checksum)
        return;
    std::vector<std::string> lines;
    for (NSHTTPCookie *cookie in cookies)
        lines.push_back(toStdString([NSString stringWithFormat:@"%@=%@;%@;%@;%d;%d;%@;%d", cookie.name, cookie.value, cookie.domain, cookie.path, cookie.isSecure, cookie.isHTTPOnly, cookie.sameSitePolicy, cookie.expiresDate != nil]));
    std::sort(lines.begin(), lines.end());
    checksum->add(lines.size());
    for (auto& line : lines)
        checksum->add(line);
}

static PassResult cookiesForURL(Fixture& fixture, Checksum* checksum)
{
    PassResult result;
    static NSString *const urls[] = {
        @"https://a.example/", @"https://www.a.example/x/y/z", @"http://www.a.example/x", @"https://sub.www.a.example/x/y",
        @"https://b.example/z/q", @"http://cdn.b.example/", @"https://c.example/x/y/z/w", @"https://nothing.example/"
    };
    auto *store = fixture.dataStore().httpCookieStore;
    for (unsigned round = 0; round < 8; ++round) {
        for (NSString *url : urls) {
            __block RetainPtr<NSArray<NSHTTPCookie *>> received;
            __block bool done = false;
            [store _getCookiesForURL:[NSURL URLWithString:url] completionHandler:^(NSArray<NSHTTPCookie *> *cookies) {
                received = cookies;
                done = true;
            }];
            Util::run(&done);
            addCookies(round ? nullptr : checksum, received.get());
            result.bytes += received.get().count * 64;
        }
    }
    __block RetainPtr<NSArray<NSHTTPCookie *>> all;
    __block bool done = false;
    [store getAllCookies:^(NSArray<NSHTTPCookie *> *cookies) {
        all = cookies;
        done = true;
    }];
    Util::run(&done);
    addCookies(checksum, all.get());
    result.bytes += all.get().count * 64;
    return result;
}

constexpr unsigned domCookies = 200;

static PassResult setCookiesFromDOM(Fixture& fixture, Checksum* checksum)
{
    PassResult result;
    // Sets domCookies cookies from the page (each a message to the network process), reads the page's cookie string
    // (another), and deletes them again so that a pass starts where the last one did.
    RetainPtr script = [NSString stringWithFormat:@"(() => {"
        "for (let i = 0; i < %u; ++i) {"
        "  let attributes = '; path=/';"
        "  if (i %% 3 == 0) attributes += '; SameSite=Strict';"
        "  if (i %% 5 == 0) attributes += '; Max-Age=86400';"
        "  if (i %% 7 == 0) attributes += '; path=/sub';"
        "  document.cookie = 'dom' + i + '=value-' + (i * 31 %% 977) + attributes;"
        "}"
        "const names = document.cookie.split('; ').filter(c => c.startsWith('dom')).sort().join('|');"
        "for (let i = 0; i < %u; ++i) document.cookie = 'dom' + i + '=; Max-Age=0; path=/';"
        "for (let i = 0; i < %u; i += 7) document.cookie = 'dom' + i + '=; Max-Age=0; path=/sub';"
        "return names + '#' + document.cookie.split('; ').filter(c => c.startsWith('dom')).length;"
        "})()", domCookies, domCookies, domCookies];
    NSString *observed = [fixture.webView() stringByEvaluatingJavaScript:script.get()];
    if (checksum)
        checksum->add(toStdString(observed));
    result.bytes = observed.length + domCookies * 96;
    return result;
}

// Two web views of their own session sets (attributed bundle identifiers) beside the fixture's, so that the default
// set and per-page sets both keep isolated sessions.
constexpr unsigned isolatedWebViews = 2;
// More first-party sites than a session set keeps isolated sessions for (maxNumberOfIsolatedSessions is 10), so the
// pass evicts the least recently used and creates the evicted ones again.
constexpr unsigned isolatedSites = 12;

static NSString *isolatedSiteURL(unsigned site)
{
    return [NSString stringWithFormat:@"http://isolated%u.example/", site];
}

static void waitForCompletion(void (^start)(void (^done)(void)))
{
    __block bool finished = false;
    start(^{
        finished = true;
    });
    Util::run(&finished);
}

static bool hasIsolatedSession(WKWebsiteDataStore *dataStore, NSString *url)
{
    struct State {
        bool done { false };
        bool result { false };
    } state;
    WKWebsiteDataStoreStatisticsHasIsolatedSession((WKWebsiteDataStoreRef)dataStore, Util::toWK(url.UTF8String).get(), &state, [](bool result, void* context) {
        auto* state = static_cast<State*>(context);
        state->result = result;
        state->done = true;
    });
    Util::run(&state.done);
    return state.result;
}

// NetworkSessionCocoa::sessionWrapperForTask only asks a session set for an isolated session when tracking
// prevention is on and the request's first party (the request's main document URL, which a _WKDataTask carries to
// the network process unchanged) is a prevalent domain that has had user interaction (NetworkStorageSession's
// m_registrableDomainsToBlockButKeepCookiesFor, filled by UpdatePrevalentDomainsToBlockCookiesFor). The requests all
// go to the local server; only their main document URL names the site.
static void prepareIsolatedSessions(Fixture& fixture)
{
    [fixture.dataStore() _setResourceLoadStatisticsEnabled:YES];
    for (unsigned site = 0; site < isolatedSites; ++site) {
        NSURL *url = [NSURL URLWithString:isolatedSiteURL(site)];
        waitForCompletion(^(void (^done)(void)) {
            [fixture.dataStore() _logUserInteraction:url completionHandler:done];
        });
        waitForCompletion(^(void (^done)(void)) {
            [fixture.dataStore() _setPrevalentDomain:url completionHandler:done];
        });
    }
    waitForCompletion(^(void (^done)(void)) {
        [fixture.dataStore() _scheduleCookieBlockingUpdate:done];
    });
    for (unsigned i = 0; i < isolatedWebViews; ++i) {
        auto webView = fixture.makeWebView([NSString stringWithFormat:@"bench.network.cocoa.%u", i]);
        [webView synchronouslyLoadRequest:fixture.server().request("/blank"_s)];
        fixture.extraWebViews().append(WTF::move(webView));
    }
}

static PassResult isolatedSessionLookup(Fixture& fixture, Checksum* checksum)
{
    PassResult result;
    Vector<TestWKWebView *> webViews;
    webViews.append(fixture.webView());
    for (auto& webView : fixture.extraWebViews())
        webViews.append(webView.get());
    for (auto* webView : webViews) {
        for (unsigned round = 0; round < 2; ++round) {
            for (unsigned site = 0; site < isolatedSites; ++site) {
                RetainPtr<NSMutableURLRequest> request = adoptNS([fixture.server().request(makeString("/small/"_s, site)) mutableCopy]);
                [request setMainDocumentURL:[NSURL URLWithString:isolatedSiteURL(site)]];
                auto delegate = runDataTask(webView, request.get());
                addTaskResult(checksum, delegate.get());
                result.bytes += delegate.get()->bodyBytes;
            }
        }
    }
    if (checksum) {
        // Which sites still have an isolated session (HasIsolatedSession asks every set): the most recently used.
        // The last site is always among them, which is the proof that the requests reached isolatedSession().
        bool lastSiteHasSession = hasIsolatedSession(fixture.dataStore(), isolatedSiteURL(isolatedSites - 1));
        EXPECT_TRUE(lastSiteHasSession);
        checksum->add(lastSiteHasSession);
        for (unsigned site = 0; site < isolatedSites; ++site)
            checksum->add(hasIsolatedSession(fixture.dataStore(), isolatedSiteURL(site)));
    }
    return result;
}

constexpr unsigned dispatchRounds = 300;

// Round trips of NetworkProcess messages that NetworkSessionCocoa answers: FlushCookies,
// HasIsolatedSession, UpdateBundleIdentifier and ClearBundleIdentifier, IsStorageSuspendedForTesting and
// SetCacheModelSynchronouslyForTesting. Each is a decode, the handler and a reply.
static PassResult handlerDispatch(Fixture& fixture, Checksum* checksum)
{
    PassResult result;
    uint64_t flushes = 0;
    uint64_t isolatedHits = 0;
    uint64_t suspended = 0;
    auto* dataStore = fixture.dataStore();
    auto storeRef = (WKWebsiteDataStoreRef)dataStore;
    for (unsigned i = 0; i < dispatchRounds; ++i) {
        waitForCompletion(^(void (^done)(void)) {
            [dataStore.httpCookieStore _flushCookiesToDiskWithCompletionHandler:done];
        });
        ++flushes;

        isolatedHits += hasIsolatedSession(dataStore, @"http://nothing.example/");

        struct State {
            bool done { false };
        } state;
        WKWebsiteDataStoreUpdateBundleIdentifierInNetworkProcess(storeRef, Util::toWK("bench.network.cocoa.dispatch").get(), &state, [](void* context) {
            static_cast<State*>(context)->done = true;
        });
        Util::run(&state.done);
        state.done = false;
        WKWebsiteDataStoreClearBundleIdentifierInNetworkProcess(storeRef, &state, [](void* context) {
            static_cast<State*>(context)->done = true;
        });
        Util::run(&state.done);

        __block bool isSuspended = false;
        waitForCompletion(^(void (^done)(void)) {
            [dataStore _isStorageSuspendedForTesting:^(BOOL value) {
                isSuspended = value;
                done();
            }];
        });
        suspended += isSuspended;

        // A different model each round, so the handler does its work (the same model returns early).
        WKWebsiteDataStoreSetCacheModelSynchronouslyForTesting(storeRef, i % 2 ? kWKCacheModelPrimaryWebBrowser : kWKCacheModelDocumentBrowser);
    }
    WKWebsiteDataStoreSetCacheModelSynchronouslyForTesting(storeRef, kWKCacheModelPrimaryWebBrowser);
    if (checksum) {
        checksum->add(flushes);
        checksum->add(isolatedHits);
        checksum->add(suspended);
        checksum->add(dispatchRounds);
    }
    result.bytes = static_cast<uint64_t>(dispatchRounds) * 6 * 64;
    return result;
}

static PassResult downloadProgress(Fixture& fixture, Checksum* checksum)
{
    PassResult result;
    for (unsigned i = 0; i < 2; ++i) {
        RetainPtr delegate = adoptNS([[NetworkCocoaBenchDownloadDelegate alloc] init]);
        delegate.get()->destination = [fixture.directory() URLByAppendingPathComponent:[NSString stringWithFormat:@"download-%u", i]];
        [[NSFileManager defaultManager] removeItemAtURL:delegate.get()->destination.get() error:nil];
        __block RetainPtr<WKDownload> retainedDownload;
        __block bool started = false;
        [fixture.webView() startDownloadUsingRequest:fixture.server().request("/download"_s) completionHandler:^(WKDownload *download) {
            retainedDownload = download;
            download.delegate = delegate.get();
            started = true;
        }];
        Util::run(&started);
        Util::run(&delegate.get()->finished);

        RetainPtr data = [NSData dataWithContentsOfURL:delegate.get()->destination.get()];
        uint64_t hash = fnvOffset;
        for (auto byte : span(data.get())) {
            hash ^= byte;
            hash *= fnvPrime;
        }
        if (checksum) {
            checksum->add(delegate.get()->errorCode);
            checksum->add(data.get().length);
            checksum->add(hash);
        }
        result.bytes += data.get().length;
        [[NSFileManager defaultManager] removeItemAtURL:delegate.get()->destination.get() error:nil];
    }
    return result;
}

static unsigned pageLoadCounter;

static PassResult pageLoadReplay(Fixture& fixture, Checksum* checksum)
{
    PassResult result;
    // A page with a style sheet, a script, images, fetches (one through a redirect) and a cookie set from the
    // document, then a data task of the same session: the mix a page load asks of the network process.
    for (unsigned i = 0; i < 6; ++i) {
        unsigned query = checksum ? i : 100 + (pageLoadCounter++ % 1000);
        [fixture.webView() synchronouslyLoadRequest:fixture.server().request(makeString("/page?"_s, query))];
        id replay = [fixture.webView() objectByCallingAsyncFunction:@"return await window.replayPromise + ':' + document.title + ':' + !!window.subresourceLoaded" withArguments:nil];
        NSString *digest = dynamic_objc_cast<NSString>(replay);
        if (checksum)
            checksum->add(toStdString(digest));
        auto delegate = runDataTask(fixture.webView(), fixture.server().request("/chunks"_s));
        addTaskResult(checksum, delegate.get());
        result.bytes += delegate.get()->bodyBytes + 12 * 128 + 4 * 2048 + 1024;
    }
    return result;
}

// What the network process, where the session and its delegate run, has used so far.
struct NetworkProcessUsage {
    uint64_t cycles { 0 };
    uint64_t cpuNanoseconds { 0 };
};

static std::optional<NetworkProcessUsage> networkProcessUsage(pid_t pid)
{
    struct rusage_info_v4 info { };
    if (pid <= 0 || proc_pid_rusage(pid, RUSAGE_INFO_V4, reinterpret_cast<rusage_info_t*>(&info)))
        return std::nullopt;
    static mach_timebase_info_data_t timebase;
    if (!timebase.denom)
        mach_timebase_info(&timebase);
    return NetworkProcessUsage { info.ri_cycles, (info.ri_user_time + info.ri_system_time) * timebase.numer / timebase.denom };
}

// The network process's rates over the timed loop, printed in the MB/s slot so the benchmark script collects each as a
// shape of its own: "NetCycles<Shape>" is passes per 1e9 of its cycles, "NetCPU<Shape>" passes per second of its CPU
// time. Neither is printed if the network process changed during the loop or could not be read.
static void printNetworkProcessRates(ASCIILiteral name, pid_t pidBefore, pid_t pidAfter, std::optional<NetworkProcessUsage> before, std::optional<NetworkProcessUsage> after, unsigned passes, uint64_t checksum)
{
    if (pidBefore != pidAfter) {
        SAFE_PRINTF("%s: network process changed during the timed loop (pid %d, then %d): its rates for this run are void\n", name, pidBefore, pidAfter);
        return;
    }
    if (!before || !after) {
        SAFE_PRINTF("%s: network process usage unreadable (pid %d): its rates for this run are void\n", name, pidBefore);
        return;
    }
    if (uint64_t cycles = after->cycles - before->cycles)
        SAFE_PRINTF("NetCycles%s: %.6f MB/s checksum=%016llx\n", name, static_cast<double>(passes) * 1e9 / cycles, static_cast<unsigned long long>(checksum));
    if (uint64_t cpuNanoseconds = after->cpuNanoseconds - before->cpuNanoseconds)
        SAFE_PRINTF("NetCPU%s: %.6f MB/s checksum=%016llx\n", name, static_cast<double>(passes) * 1e9 / cpuNanoseconds, static_cast<unsigned long long>(checksum));
}

template<typename Pass, typename Prepare>
static void runBenchmark(ASCIILiteral name, uint64_t expectedChecksum, Prepare&& prepare, Pass&& pass)
{
    Fixture fixture;
    prepare(fixture);

    Checksum checksum;
    auto firstStart = MonotonicTime::now();
    auto firstResult = pass(fixture, &checksum);
    double firstMilliseconds = (MonotonicTime::now() - firstStart).seconds() * 1000;
    // The first build records the value; until then expectedChecksum is 0 and the test only prints it.
    if (expectedChecksum)
        EXPECT_EQ(checksum.value(), expectedChecksum) << name.characters();
    if (!runsBenchmarks()) {
        SAFE_PRINTF("%s: first pass %.1f ms checksum=%016llx\n", name, firstMilliseconds, static_cast<unsigned long long>(checksum.value()));
        fflush(stdout);
        return;
    }

    uint64_t bytes = 0;
    unsigned passes = 0;
    pid_t networkProcessIdentifier = [fixture.dataStore() _networkProcessIdentifier];
    auto networkBefore = networkProcessUsage(networkProcessIdentifier);
    auto start = MonotonicTime::now();
    double seconds = 0;
    do {
        bytes += pass(fixture, nullptr).bytes;
        ++passes;
        seconds = (MonotonicTime::now() - start).seconds();
    } while (seconds < 1.0);
    auto networkAfter = networkProcessUsage(networkProcessIdentifier);
    (void)firstResult;
    double megabytesPerSecond = static_cast<double>(bytes) / (1024 * 1024) / seconds;
    SAFE_PRINTF("%s: %.1f ms %.3f MB/s checksum=%016llx\n", name, seconds * 1000, megabytesPerSecond, static_cast<unsigned long long>(checksum.value()));
    printNetworkProcessRates(name, networkProcessIdentifier, [fixture.dataStore() _networkProcessIdentifier], networkBefore, networkAfter, passes, checksum.value());
    fflush(stdout);
}

static void noPreparation(Fixture&) { }

// One fresh non-persistent data store per iteration. Its network session (NetworkSessionCocoa: the configuration and
// the default session set) is created in the network process when the store's first message reaches it, here the
// isolated-session query and the cookie read, whose answers (none, no cookies) are the digest. The store goes at the
// end of the iteration, which removes the session.
static constexpr unsigned sessionCreations = 200;

static PassResult sessionCreation(Fixture&, Checksum* checksum)
{
    PassResult result;
    for (unsigned i = 0; i < sessionCreations; ++i) {
        RetainPtr storeConfiguration = adoptNS([[_WKWebsiteDataStoreConfiguration alloc] initNonPersistentConfiguration]);
        RetainPtr store = adoptNS([[WKWebsiteDataStore alloc] _initWithConfiguration:storeConfiguration.get()]);
        [store _setResourceLoadStatisticsEnabled:NO];
        bool hasIsolated = hasIsolatedSession(store.get(), @"http://session-creation.example/");
        __block bool gotCookies = false;
        __block NSUInteger cookieCount = 0;
        [[store httpCookieStore] getAllCookies:^(NSArray<NSHTTPCookie *> *cookies) {
            cookieCount = cookies.count;
            gotCookies = true;
        }];
        Util::run(&gotCookies);
        if (checksum) {
            checksum->add(i);
            checksum->add(hasIsolated);
            checksum->add(static_cast<uint64_t>(cookieCount));
            checksum->add(static_cast<bool>(![store isPersistent]));
        }
        ++result.bytes;
    }
    return result;
}

// A local WebSocket server that answers every handshake with the first of the page's protocols and keeps the
// connection until the pass ends. What it saw of each request is counted: the pass's digest holds the counts.
struct WebSocketServerState {
    Vector<Connection> connections;
    unsigned handshakes { 0 };
    unsigned withProtocol { 0 };
    unsigned withOrigin { 0 };
};
static WebSocketServerState webSocketState;
static std::optional<HTTPServer> webSocketServer;
constexpr unsigned webSocketOpens = 16;

static void serveWebSocket(Connection connection)
{
    connection.receiveHTTPRequest([connection](Vector<char>&& request) {
        constexpr auto keyField = "Sec-WebSocket-Key: "_s;
        size_t keyBegin = find(request.span(), keyField.span());
        if (keyBegin == notFound)
            return;
        auto keySpan = request.subspan(keyBegin + keyField.length());
        size_t keyEnd = find(keySpan, "\r\n"_span);
        if (keyEnd == notFound)
            return;
        SHA1 sha1;
        sha1.addBytes(std::as_bytes(keySpan.first(keyEnd)));
        sha1.addBytes(std::as_bytes("258EAFA5-E914-47DA-95CA-C5AB0DC85B11"_s.span()));
        SHA1::Digest hash;
        sha1.computeHash(hash);
        ++webSocketState.handshakes;
        webSocketState.withProtocol += contains(request.span(), "bench-v1"_span);
        webSocketState.withOrigin += contains(request.span(), "Origin: http://"_span);
        webSocketState.connections.append(connection);
        connection.send(HTTPResponse(101, { { "Upgrade"_s, "websocket"_s }, { "Connection"_s, "Upgrade"_s }, { "Sec-WebSocket-Accept"_s, base64EncodeToString(hash) }, { "Sec-WebSocket-Protocol"_s, "bench-v1"_s } }).serialize(HTTPResponse::IncludeContentLength::No));
    });
}

static void startWebSocketServer(Fixture&)
{
    webSocketServer.emplace(&serveWebSocket);
}

// NetworkSessionCocoa::createWebSocketTask, from the page: webSocketOpens sockets of the page's origin, each opened with
// a protocol list (the request, the client origin and the protocol the network process gets), one after another, from
// the constructor to onopen. What is kept is what the page saw of each (its state, the protocol the server chose, its
// path) and the server's counts; the open times are printed once, with the checksum pass.
static PassResult webSocketOpen(Fixture& fixture, Checksum* checksum)
{
    PassResult result;
    webSocketState = { };
    NSDictionary *observed = dynamic_objc_cast<NSDictionary>([fixture.webView() objectByCallingAsyncFunction:@"const out = []; const sockets = []; let total = 0;"
        "for (let i = 0; i < count; ++i) {"
        "  const start = performance.now();"
        "  const socket = await new Promise((resolve, reject) => { const s = new WebSocket(base + '/ws/' + i, ['bench-v1', 'bench-v2']); s.onopen = () => resolve(s); s.onerror = () => reject(new Error('error')); });"
        "  total += performance.now() - start;"
        "  out.push(socket.readyState + ':' + socket.protocol + ':' + new URL(socket.url).pathname);"
        "  sockets.push(socket);"
        "}"
        "for (const socket of sockets) socket.close();"
        "return { digest: out.join(';'), milliseconds: total / count };" withArguments:@{ @"base": [NSString stringWithFormat:@"ws://127.0.0.1:%u", webSocketServer->port()], @"count": @(webSocketOpens) }]);
    if (checksum) {
        checksum->add(toStdString(dynamic_objc_cast<NSString>(observed[@"digest"])));
        checksum->add(webSocketState.handshakes);
        checksum->add(webSocketState.withProtocol);
        checksum->add(webSocketState.withOrigin);
        fputs([NSString stringWithFormat:@"WebSocketOpen: %u opens, mean open-to-onopen %.3f ms\n", webSocketOpens, [observed[@"milliseconds"] doubleValue]].UTF8String, stdout);
        fflush(stdout);
    }
    for (auto& connection : webSocketState.connections)
        connection.terminate();
    result.bytes = webSocketOpens * 64;
    return result;
}

// Storage access with non-empty maps: each pass, 64 third-party frames of one page take frame-scoped
// storage access (requestStorageAccess with a user gesture and the prompt answered yes, so NetworkStorageSession's
// grantStorageAccess sets one entry of the page's frame map), ask hasStorageAccess 8 times each with the map holding
// up to 64 entries, and are removed (removeStorageAccessForFrame takes each entry out). The page has a store of its
// own, with ITP on (the grant goes through it) and an https proxy that gives each frame a site of its own.
static constexpr unsigned storageAccessFrames = 64;
static constexpr unsigned storageAccessChecksPerFrame = 8;

struct StorageAccessState {
    std::unique_ptr<HTTPServer> server;
    RetainPtr<WKWebsiteDataStore> dataStore;
    RetainPtr<TestUIDelegate> uiDelegate;
    RetainPtr<TestNavigationDelegate> navigationDelegate;
    RetainPtr<TestWKWebView> webView;
};

static StorageAccessState& storageAccessState()
{
    static NeverDestroyed<StorageAccessState> state;
    return state.get();
}

static std::string storageAccessFrameBody()
{
    return std::string("<script>(async () => {"
        "let requested = 'none';"
        "await new Promise(resolve => internals.withUserGesture(() => { document.requestStorageAccess().then(() => { requested = 'granted'; resolve(); }, () => { requested = 'denied'; resolve(); }); }));"
        "let granted = 0;"
        "for (let i = 0; i < ") + std::to_string(storageAccessChecksPerFrame) + "; ++i) {"
        "  if (await document.hasStorageAccess()) ++granted;"
        "}"
        "parent.postMessage(location.hostname + ':' + requested + ':' + granted, '*');"
        "})();</script>";
}

static void prepareStorageAccessMaps(Fixture& fixture)
{
    auto& state = storageAccessState();
    state.server = makeUnique<HTTPServer>(HTTPServer::UseCoroutines::Yes, [](Connection connection) -> ConnectionTask {
        while (true) {
            auto request = co_await connection.awaitableReceiveHTTPRequest();
            if (HTTPServer::parsePath(request) == "/frame"_s) {
                co_await connection.awaitableSend(HTTPResponse(String::fromUTF8(storageAccessFrameBody())).serialize());
                continue;
            }
            co_await connection.awaitableSend(HTTPResponse("<body></body>"_s).serialize());
        }
    }, HTTPServer::Protocol::HttpsProxy);

    RetainPtr directory = adoptNS([[NSURL alloc] initFileURLWithPath:[[fixture.directory() path] stringByAppendingPathComponent:@"storage-access"] isDirectory:YES]);
    [[NSFileManager defaultManager] createDirectoryAtURL:directory.get() withIntermediateDirectories:YES attributes:nil error:nil];
    RetainPtr storeConfiguration = adoptNS([[_WKWebsiteDataStoreConfiguration alloc] initWithDirectory:directory.get()]);
    storeConfiguration.get().httpsProxy = [NSURL URLWithString:[NSString stringWithFormat:@"https://127.0.0.1:%d/", state.server->port()]];
    state.dataStore = adoptNS([[WKWebsiteDataStore alloc] _initWithConfiguration:storeConfiguration.get()]);
    [state.dataStore _setResourceLoadStatisticsEnabled:YES];
    __block bool cleared = false;
    [state.dataStore _clearResourceLoadStatistics:^{
        cleared = true;
    }];
    Util::run(&cleared);

    RetainPtr<WKWebViewConfiguration> configuration = [WKWebViewConfiguration _test_configurationWithTestPlugInClassName:@"WebProcessPlugInWithInternals" configureJSCForTesting:YES];
    [configuration setWebsiteDataStore:state.dataStore.get()];
    state.uiDelegate = adoptNS([TestUIDelegate new]);
    state.uiDelegate.get().requestStorageAccessPanelForDomain = ^(WKWebView *, NSString *, NSString *, void (^completionHandler)(BOOL)) {
        completionHandler(YES);
    };
    state.navigationDelegate = adoptNS([TestNavigationDelegate new]);
    [state.navigationDelegate allowAnyTLSCertificate];
    state.webView = adoptNS([[TestWKWebView alloc] initWithFrame:NSMakeRect(0, 0, 400, 300) configuration:configuration.get()]);
    [state.webView setNavigationDelegate:state.navigationDelegate.get()];
    [state.webView setUIDelegate:state.uiDelegate.get()];
    [state.webView loadRequest:[NSURLRequest requestWithURL:[NSURL URLWithString:@"https://top.example/"]]];
    [state.navigationDelegate waitForDidFinishNavigation];
}

static PassResult storageAccessMaps(Fixture&, Checksum* checksum)
{
    auto& state = storageAccessState();
    // The frames report "<host>:<request outcome>:<hasStorageAccess true count>"; once all have, the page removes
    // every frame and alerts the sorted list.
    NSString *script = [NSString stringWithFormat:@"(async () => {"
        "const results = await new Promise(resolve => {"
        "  const received = [];"
        "  const listener = event => { received.push(event.data); if (received.length == %u) { removeEventListener('message', listener); resolve(received.sort()); } };"
        "  addEventListener('message', listener);"
        "  for (let i = 0; i < %u; ++i) { const frame = document.createElement('iframe'); frame.src = 'https://third' + i + '.example/frame'; document.body.appendChild(frame); }"
        "});"
        "for (const frame of [...document.querySelectorAll('iframe')]) frame.remove();"
        "return results.join('|');"
        "})().then(result => alert(result), error => alert('error:' + error)); true", storageAccessFrames, storageAccessFrames];
    [state.webView evaluateJavaScript:script completionHandler:nil];
    NSString *report = [state.uiDelegate waitForAlert];
    if (checksum)
        checksum->add(toStdString(report));
    PassResult result;
    result.bytes = storageAccessFrames * (storageAccessChecksPerFrame + 1);
    return result;
}

} // namespace NetworkCocoaBench

using namespace NetworkCocoaBench;

// Not a shape: an empty test, so that the cost of starting the test process can be measured apart from the shapes.
TEST(NetworkCocoaBench, StartUp)
{
}

TEST(NetworkCocoaBench, SessionCreation)
{
    runBenchmark("SessionCreation"_s, 0xe79c8f2d7ea50483ull, noPreparation, sessionCreation);
}

TEST(NetworkCocoaBench, DelegateResponseAndData)
{
    runBenchmark("DelegateResponseAndData"_s, 0xef5c4e18b15d9456ull, noPreparation, delegateResponseAndData);
}

TEST(NetworkCocoaBench, RedirectChain)
{
    runBenchmark("RedirectChain"_s, 0x03a8a9b5cfe83aa1ull, noPreparation, redirectChain);
}

TEST(NetworkCocoaBench, ChallengeDisposition)
{
    runBenchmark("ChallengeDisposition"_s, 0x6e5daad960464cc3ull, noPreparation, challengeDisposition);
}

// The same three shapes through _WKDataTask, which reach WKURLSessionTaskDelegate's forwarders.
TEST(NetworkCocoaBench, DataTaskResponseAndData)
{
    runBenchmark("DataTaskResponseAndData"_s, 0xe313680eb380dce3ull, noPreparation, dataTaskResponseAndData);
}

TEST(NetworkCocoaBench, DataTaskRedirectChain)
{
    runBenchmark("DataTaskRedirectChain"_s, 0x73ead03adfd316bdull, noPreparation, dataTaskRedirectChain);
}

TEST(NetworkCocoaBench, DataTaskChallengeDisposition)
{
    runBenchmark("DataTaskChallengeDisposition"_s, 0x9ec549bf5b0f9c83ull, noPreparation, dataTaskChallengeDisposition);
}

TEST(NetworkCocoaBench, CookiesForURL)
{
    runBenchmark("CookiesForURL"_s, 0xb533ade28abbacdbull, populateCookieStore, cookiesForURL);
}

TEST(NetworkCocoaBench, SetCookiesFromDOM)
{
    runBenchmark("SetCookiesFromDOM"_s, 0x9e481388c3c89922ull, noPreparation, setCookiesFromDOM);
}

TEST(NetworkCocoaBench, IsolatedSessionLookup)
{
    runBenchmark("IsolatedSessionLookup"_s, 0x1be6c99f9a59d4a6ull, prepareIsolatedSessions, isolatedSessionLookup);
}

TEST(NetworkCocoaBench, HandlerDispatch)
{
    runBenchmark("HandlerDispatch"_s, 0xb00bd194200a3f73ull, noPreparation, handlerDispatch);
}

TEST(NetworkCocoaBench, DownloadProgress)
{
    runBenchmark("DownloadProgress"_s, 0x2590ec71959ddacbull, noPreparation, downloadProgress);
}

TEST(NetworkCocoaBench, PageLoadReplay)
{
    runBenchmark("PageLoadReplay"_s, 0xf582e3454efaf03bull, noPreparation, pageLoadReplay);
}

TEST(NetworkCocoaBench, WebSocketOpen)
{
    runBenchmark("WebSocketOpen"_s, 0, startWebSocketServer, webSocketOpen);
}

// Storage-access grants, checks and removals while the page's frame map holds entries.
TEST(NetworkCocoaBench, StorageAccessMaps)
{
    runBenchmark("StorageAccessMaps"_s, 0xca8f7391cecba7d6ull, prepareStorageAccessMaps, storageAccessMaps);
    storageAccessState() = StorageAccessState { };
}

} // namespace TestWebKitAPI
