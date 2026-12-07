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
#include <WebKit/WKNavigationActionRef.h>
#include <WebKit/WKRetainPtr.h>
#include <array>
#include <cstdio>
#include <cstdlib>
#include <iterator>
#include <string>
#include <string_view>
#include <utility>
#include <wtf/MonotonicTime.h>
#include <wtf/StdLibExtras.h>
#include <wtf/text/MakeString.h>
#include <wtf/text/WTFString.h>

// WebPageProxy benchmarks over the C API (WKPage), in TestWebKit. Each TEST drives one page through a fixed sequence
// of verbs and waits on the client callbacks, so the UI process's navigation (start, policy, commit, finish) and
// input-event paths run as they do for an embedder. The inputs are local: Resources files loaded by
// Util::createURLForResource, and HTML strings loaded against fixed base URLs, so no network is involved.
//
// Each TEST runs one pass and compares the checksum of what the page's clients observed (the callbacks in order, the
// URLs the policy callbacks were asked about, the counts the page reports back) with the value recorded below. With
// WEBKIT_RUN_BENCHMARKS=1 it repeats the pass for at least a second, checks that every pass has the same checksum and
// prints
//     <Shape>: <ms> ms <n> MB/s checksum=<digest>
// where n is the number of client callbacks and input events delivered, counted in bytes, so MB/s is millions of them
// per second.

namespace TestWebKitAPI {

namespace {

// Recorded from the C++ arm on Windows (Release); the digest has no platform data, so another port prints its own
// values on the first run if its callbacks differ.
struct RecordedChecksums {
    uint64_t navigationSameOrigin { 0x742a2d01d929c67d };
    uint64_t navigationCrossOrigin { 0x98975551ccfc1453 };
    uint64_t navigationPolicyIgnore { 0x5d1b6081a3ef19f9 };
    uint64_t navigationFailed { 0x3c75d4ada1e29d45 };
    uint64_t navigationHistory { 0x10aa1339d77b8c5a };
    uint64_t navigationReload { 0x6b9e1c936c66b40d };
    uint64_t inputKeyRoundTrip { 0xca5c29c72449a4e5 };
    uint64_t inputMouseRoundTrip { 0x1bf87b1fabd1e895 };
    uint64_t inputBurst { 0xe48c61bc9b746dea };
    uint64_t findCount { 0x55392590e1c23205 };
};
constexpr RecordedChecksums recordedChecksums { };

constexpr unsigned loadsPerPass = 24;
constexpr unsigned eventsPerPass = 40;
constexpr unsigned burstEvents = 120;
constexpr unsigned historyCycles = 8;

bool runsBenchmarks()
{
    auto* value = getenv("WEBKIT_RUN_BENCHMARKS");
    return value && *value && std::string_view(value) != "0";
}

class Checksum {
public:
    void add(uint64_t value) { m_value = (m_value ^ value) * 0x100000001b3ULL; }

    void add(const std::string& string)
    {
        add(string.size());
        for (char character : string)
            add(static_cast<unsigned char>(character));
    }

    uint64_t value() const { return m_value; }
    void reset() { m_value = 0xcbf29ce484222325ULL; }

private:
    uint64_t m_value { 0xcbf29ce484222325ULL };
};

enum class Callback : uint64_t {
    PolicyAction = 1,
    PolicyResponse,
    Start,
    Commit,
    Finish,
    FailProvisional,
    CountMatches,
};

// A file URL carries the machine's directory, so only its last component is hashed.
std::string stableURLString(WKURLRef url)
{
    if (!url)
        return "(null)";
    std::string string = Util::toSTD(adoptWK(WKURLCopyString(url)));
    if (string.starts_with("file:"))
        return string.substr(string.rfind('/') + 1);
    return string;
}

class Driver {
public:
    Driver()
        : m_context(adoptWK(WKContextCreateWithConfiguration(nullptr)))
        , m_view(m_context.get())
    {
        WKPageNavigationClientV0 navigationClient;
        zeroBytes(navigationClient);
        navigationClient.base.version = 0;
        navigationClient.base.clientInfo = this;
        navigationClient.decidePolicyForNavigationAction = decidePolicyForNavigationAction;
        navigationClient.decidePolicyForNavigationResponse = decidePolicyForNavigationResponse;
        navigationClient.didStartProvisionalNavigation = didStartProvisionalNavigation;
        navigationClient.didCommitNavigation = didCommitNavigation;
        navigationClient.didFinishNavigation = didFinishNavigation;
        navigationClient.didFailProvisionalNavigation = didFailProvisionalNavigation;
        WKPageSetPageNavigationClient(page(), &navigationClient.base);

        WKPageFindClientV0 findClient;
        zeroBytes(findClient);
        findClient.base.version = 0;
        findClient.base.clientInfo = this;
        findClient.didCountStringMatches = didCountStringMatches;
        WKPageSetPageFindClient(page(), &findClient.base);
    }

    WKPageRef page() const { return m_view.page(); }
    PlatformWebView& view() { return m_view; }
    Checksum& checksum() { return m_checksum; }
    uint64_t callbacks() const { return m_callbacks; }
    // Input events sent count as work done, as the callbacks do.
    void countEvents(unsigned count) { m_callbacks += count; }
    void resetPass()
    {
        m_checksum.reset();
        m_callbacks = 0;
    }

    // The policy callback for a main-frame load whose URL ends in `suffix` ignores it and ends the wait.
    void ignoreLoadsEndingIn(std::string suffix) { m_ignoredSuffix = WTF::move(suffix); }

    void loadURL(WKURLRef url)
    {
        m_done = false;
        WKPageLoadURL(page(), url);
        Util::run(&m_done);
    }

    void loadResource(const char* name)
    {
        auto url = adoptWK(Util::createURLForResource(name, "html"));
        loadURL(url.get());
    }

    void loadHTML(const std::string& html, const std::string& baseURL)
    {
        m_done = false;
        auto base = adoptWK(WKURLCreateWithUTF8CString(baseURL.c_str()));
        WKPageLoadHTMLString(page(), Util::toWK(html.c_str()).get(), base.get());
        Util::run(&m_done);
    }

    void reload()
    {
        m_done = false;
        WKPageReload(page());
        Util::run(&m_done);
    }

    void goBack()
    {
        m_done = false;
        WKPageGoBack(page());
        Util::run(&m_done);
    }

    void goForward()
    {
        m_done = false;
        WKPageGoForward(page());
        Util::run(&m_done);
    }

    // Counts the matches of `string`; the callback ends the wait.
    void countMatches(const char* string, unsigned maxMatchCount)
    {
        m_done = false;
        WKPageCountStringMatches(page(), Util::toWK(string).get(), kWKFindOptionsCaseInsensitive, maxMatchCount);
        Util::run(&m_done);
    }

    // Evaluates `script` in the main frame and returns its string result. The events sent before it have been
    // delivered to the web process by the time it runs, so this is the round trip of the input shapes.
    std::string evaluate(const char* script)
    {
        m_done = false;
        m_result.clear();
        WKPageEvaluateJavaScriptInMainFrame(page(), Util::toWK(script).get(), this, evaluateCallback);
        Util::run(&m_done);
        return m_result;
    }

    // Events reach the page in their own time, not in step with the script evaluation sent after them, so one
    // evaluation after them may see only some. Sums the page's per-event counts over repeated evaluations until
    // they reach `expected` (keydown, keyup, mousedown, mouseup, contextmenu) and checksums the sum; the number of
    // evaluations it took is not checksummed. Gives up after many evaluations, which fails the checksum.
    void collectEvents(std::array<unsigned, 5> expected)
    {
        std::array<unsigned, 5> total { };
        for (unsigned attempt = 0; attempt < 10000 && total != expected; ++attempt) {
            std::string counts = evaluate("report()");
            std::array<unsigned, 5> delta { };
            unsigned index = 0;
            for (char c : counts) {
                if (c == ',')
                    ++index;
                else if (c >= '0' && c <= '9' && index < delta.size())
                    delta[index] = delta[index] * 10 + (c - '0');
            }
            for (unsigned i = 0; i < total.size(); ++i)
                total[i] += delta[i];
        }
        m_checksum.add(std::to_string(total[0]) + "," + std::to_string(total[1]) + "," + std::to_string(total[2]) + "," + std::to_string(total[3]) + "," + std::to_string(total[4]));
    }

private:
    void note(Callback callback, const std::string& detail = { })
    {
        m_checksum.add(static_cast<uint64_t>(callback));
        if (!detail.empty())
            m_checksum.add(detail);
        ++m_callbacks;
    }

    static Driver& from(const void* clientInfo) { return *static_cast<Driver*>(const_cast<void*>(clientInfo)); }

    static void decidePolicyForNavigationAction(WKPageRef, WKNavigationActionRef action, WKFramePolicyListenerRef listener, WKTypeRef, const void* clientInfo)
    {
        auto& driver = from(clientInfo);
        auto request = adoptWK(WKNavigationActionCopyRequest(action));
        auto url = adoptWK(WKURLRequestCopyURL(request.get()));
        std::string urlString = stableURLString(url.get());
        driver.note(Callback::PolicyAction, urlString);
        if (!driver.m_ignoredSuffix.empty() && urlString.ends_with(driver.m_ignoredSuffix)) {
            WKFramePolicyListenerIgnore(listener);
            driver.m_done = true;
            return;
        }
        WKFramePolicyListenerUse(listener);
    }

    static void decidePolicyForNavigationResponse(WKPageRef, WKNavigationResponseRef, WKFramePolicyListenerRef listener, WKTypeRef, const void* clientInfo)
    {
        from(clientInfo).note(Callback::PolicyResponse);
        WKFramePolicyListenerUse(listener);
    }

    static void didStartProvisionalNavigation(WKPageRef, WKNavigationRef, WKTypeRef, const void* clientInfo)
    {
        from(clientInfo).note(Callback::Start);
    }

    static void didCommitNavigation(WKPageRef, WKNavigationRef, WKTypeRef, const void* clientInfo)
    {
        from(clientInfo).note(Callback::Commit);
    }

    static void didFinishNavigation(WKPageRef page, WKNavigationRef, WKTypeRef, const void* clientInfo)
    {
        auto& driver = from(clientInfo);
        auto url = adoptWK(WKPageCopyActiveURL(page));
        driver.note(Callback::Finish, stableURLString(url.get()));
        driver.m_done = true;
    }

    static void didFailProvisionalNavigation(WKPageRef, WKNavigationRef, WKErrorRef, WKTypeRef, const void* clientInfo)
    {
        auto& driver = from(clientInfo);
        driver.note(Callback::FailProvisional);
        driver.m_done = true;
    }

    static void didCountStringMatches(WKPageRef, WKStringRef string, unsigned matchCount, const void* clientInfo)
    {
        auto& driver = from(clientInfo);
        driver.note(Callback::CountMatches, Util::toSTD(string));
        driver.m_checksum.add(matchCount);
        driver.m_done = true;
    }

    static void evaluateCallback(WKTypeRef result, WKErrorRef error, void* context)
    {
        auto& driver = *static_cast<Driver*>(context);
        EXPECT_NULL(error);
        if (result && WKGetTypeID(result) == WKStringGetTypeID())
            driver.m_result = Util::toSTD(static_cast<WKStringRef>(result));
        driver.m_done = true;
    }

    WKRetainPtr<WKContextRef> m_context;
    PlatformWebView m_view;
    Checksum m_checksum;
    uint64_t m_callbacks { 0 };
    bool m_done { false };
    std::string m_ignoredSuffix;
    std::string m_result;
};

void printResult(ASCIILiteral name, double milliseconds, double bytes, uint64_t checksum)
{
    SAFE_PRINTF("%s: %.1f ms %.1f MB/s checksum=%016llx\n", name, milliseconds, bytes / (milliseconds / 1000) / 1e6, static_cast<unsigned long long>(checksum));
}

// Runs `pass` once and compares its checksum with `recorded`; with WEBKIT_RUN_BENCHMARKS, repeats it until a second has
// passed, requiring the same checksum from every pass. `pass` returns nothing; the driver counts what it delivered.
template<typename Pass>
void runShape(ASCIILiteral name, Driver& driver, uint64_t recorded, Pass&& pass)
{
    driver.resetPass();
    MonotonicTime start = MonotonicTime::now();
    pass();
    Seconds elapsed = MonotonicTime::now() - start;
    uint64_t first = driver.checksum().value();
    uint64_t callbacksPerPass = driver.callbacks();
    EXPECT_EQ(first, recorded) << "checksum=" << std::hex << first;

    if (!runsBenchmarks())
        return;

    unsigned passes = 1;
    while (elapsed < 1_s) {
        driver.resetPass();
        MonotonicTime passStart = MonotonicTime::now();
        pass();
        elapsed += MonotonicTime::now() - passStart;
        EXPECT_EQ(driver.checksum().value(), first);
        ++passes;
    }
    printResult(name, elapsed.milliseconds(), static_cast<double>(callbacksPerPass) * passes, first);
}

// Loads one page of listeners and counters for the input shapes. `report()` is its round trip.
constexpr auto inputPage = "<!DOCTYPE html><body style='margin:0'><div style='width:400px;height:400px'></div><script>"
    "var counts = { keydown: 0, keyup: 0, mousedown: 0, mouseup: 0, contextmenu: 0, mousemove: 0 };"
    "for (var name in counts) addEventListener(name, function (event) { counts[event.type]++; if (event.type == 'contextmenu') event.preventDefault(); });"
    "function report() { var result = [counts.keydown, counts.keyup, counts.mousedown, counts.mouseup, counts.contextmenu].join(','); counts.keydown = counts.keyup = counts.mousedown = counts.mouseup = counts.contextmenu = 0; return result; }"
    "function moves() { var result = counts.mousemove > 0 ? 'moved' : 'still'; counts.mousemove = 0; return result; }"
    "</script></body>"_s;

constexpr auto inputBaseURL = "http://input.bench.test/";

void loadInputPage(Driver& driver)
{
    driver.loadHTML(std::string(inputPage.characters()), inputBaseURL);
}

// A page of text whose bytes depend on `index`, so each load has a different body.
std::string pageForIndex(unsigned index)
{
    std::string html = "<!DOCTYPE html><title>page " + std::to_string(index) + "</title><body>";
    for (unsigned i = 0; i < 20; ++i)
        html += "<p>Paragraph " + std::to_string(index * 31 + i) + " of a local benchmark page.</p>";
    return html + "</body>";
}

} // namespace

// An empty test: compare-arms.py runs it as the start-up process whose cost it subtracts.
TEST(WebPageProxyBench, StartUp)
{
}

// Same-origin loads through WKPageLoadURL: policy, start, commit and finish per load, three local files in turn.
TEST(WebPageProxyBench, NavigationSameOrigin)
{
    Driver driver;
    static constexpr const char* resources[] = { "simple", "simple2", "simple3" };
    runShape("NavigationSameOrigin"_s, driver, recordedChecksums.navigationSameOrigin, [&] {
        for (unsigned i = 0; i < loadsPerPass; ++i)
            driver.loadResource(resources[i % std::size(resources)]);
    });
}

// Cross-origin loads: an HTML string against a different base URL each time, so each navigation is to a new origin.
TEST(WebPageProxyBench, NavigationCrossOrigin)
{
    Driver driver;
    runShape("NavigationCrossOrigin"_s, driver, recordedChecksums.navigationCrossOrigin, [&] {
        for (unsigned i = 0; i < loadsPerPass; ++i)
            driver.loadHTML(pageForIndex(i), "http://host" + std::to_string(i) + ".bench.test/");
    });
}

// The embedder ignores the policy decision: the load ends at the policy, with no start, commit or finish.
TEST(WebPageProxyBench, NavigationPolicyIgnore)
{
    Driver driver;
    driver.ignoreLoadsEndingIn("simple2.html");
    runShape("NavigationPolicyIgnore"_s, driver, recordedChecksums.navigationPolicyIgnore, [&] {
        for (unsigned i = 0; i < loadsPerPass; ++i)
            driver.loadResource(i % 2 ? "simple2" : "simple");
    });
}

// A provisional load that fails, over and over: the error path of the load.
TEST(WebPageProxyBench, NavigationFailed)
{
    Driver driver;
    runShape("NavigationFailed"_s, driver, recordedChecksums.navigationFailed, [&] {
        for (unsigned i = 0; i < loadsPerPass; ++i) {
            auto url = adoptWK(Util::URLForNonExistentResource());
            driver.loadURL(url.get());
        }
    });
}

// State carried across loads: the back/forward list, walked back and forth over three pages.
TEST(WebPageProxyBench, NavigationHistory)
{
    Driver driver;
    runShape("NavigationHistory"_s, driver, recordedChecksums.navigationHistory, [&] {
        driver.loadResource("simple");
        driver.loadResource("simple2");
        driver.loadResource("simple3");
        for (unsigned i = 0; i < historyCycles; ++i) {
            EXPECT_TRUE(WKPageCanGoBack(driver.page()));
            driver.goBack();
            driver.goBack();
            driver.goForward();
            driver.goForward();
        }
    });
}

// Reloading the committed page.
TEST(WebPageProxyBench, NavigationReload)
{
    Driver driver;
    driver.loadResource("simple");
    runShape("NavigationReload"_s, driver, recordedChecksums.navigationReload, [&] {
        for (unsigned i = 0; i < loadsPerPass; ++i)
            driver.reload();
    });
}

// One keyboard press (key down, character, key up) per round trip: the key queue's send, reply and dequeue.
TEST(WebPageProxyBench, InputKeyRoundTrip)
{
    Driver driver;
    loadInputPage(driver);
    runShape("InputKeyRoundTrip"_s, driver, recordedChecksums.inputKeyRoundTrip, [&] {
        for (unsigned i = 0; i < eventsPerPass; ++i) {
            driver.view().simulateSpacebarKeyPress();
            driver.countEvents(3);
            driver.collectEvents({ 1, 1, 0, 0, 0 });
        }
    });
}

// One right click (mouse down, up, context menu) per round trip: the mouse queue's send, reply and dequeue.
TEST(WebPageProxyBench, InputMouseRoundTrip)
{
    Driver driver;
    loadInputPage(driver);
    runShape("InputMouseRoundTrip"_s, driver, recordedChecksums.inputMouseRoundTrip, [&] {
        for (unsigned i = 0; i < eventsPerPass; ++i) {
            driver.view().simulateRightClick(10 + i, 20 + i);
            driver.countEvents(3);
            driver.collectEvents({ 0, 0, 1, 1, 1 });
        }
    });
}

// A burst without a round trip between events, then one: queue depth, and mouse moves, which may coalesce, so
// the checksum has only whether any arrived, not how many.
TEST(WebPageProxyBench, InputBurst)
{
    Driver driver;
    loadInputPage(driver);
    runShape("InputBurst"_s, driver, recordedChecksums.inputBurst, [&] {
        for (unsigned i = 0; i < burstEvents; ++i) {
            driver.view().simulateMouseMove(5 + i % 300, 7 + i % 200);
            driver.countEvents(1);
            if (!(i % 6)) {
                driver.view().simulateSpacebarKeyPress();
                driver.countEvents(3);
            }
            if (!(i % 10)) {
                driver.view().simulateRightClick(15 + i, 25);
                driver.countEvents(3);
            }
        }
        driver.collectEvents({ 20, 20, 12, 12, 12 });
        driver.checksum().add(driver.evaluate("moves()"));
    });
}

// Counting matches with a limit of zero, one and more than there are: the find messages' reply path.
TEST(WebPageProxyBench, FindCount)
{
    Driver driver;
    driver.loadResource("find");
    runShape("FindCount"_s, driver, recordedChecksums.findCount, [&] {
        for (unsigned i = 0; i < loadsPerPass; ++i) {
            static constexpr unsigned limits[] = { 0, 1, 100 };
            driver.countMatches("Hello", limits[i % std::size(limits)]);
        }
    });
}

} // namespace TestWebKitAPI

#endif // WK_HAVE_C_SPI
