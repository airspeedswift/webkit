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

#if PLATFORM(MAC)

#import "Helpers/PlatformUtilities.h"
#import "Helpers/Test.h"
#import "Helpers/cocoa/TestWKWebView.h"
#import <IOSurface/IOSurfaceRef.h>
#import <WebKit/WKWebViewPrivate.h>
#import <WebKit/WKWebViewPrivateForTesting.h>
#import <algorithm>
#import <array>
#import <cstdarg>
#import <cstdlib>
#import <string>
#import <vector>
#import <wtf/MonotonicTime.h>
#import <wtf/RetainPtr.h>
#import <wtf/StdLibExtras.h>
#import <wtf/text/ASCIILiteral.h>

// The UI process's commit of a layer tree, from the decoded bundle a web process sends to the layers it builds: the
// drawing area's commitLayerTree, RemoteLayerTreeHost's creation, update and removal of layers, the property
// applier, backing-store attachment, animations, the scrolling transaction's connection to the layers, and
// didRefreshDisplay. Every shape builds a description of bundles (the grammar is in -_applyLayerTreeCommitBundleForTesting:'s
// documentation) and gives it to the testing SPI, which encodes each bundle and sends it through the drawing area's
// production entry, so one source measures the C++ and the Swift. One test per shape, on deterministic descriptions.
//
// Each test runs one pass and checks its checksum, an FNV-1a hash of the SPI's answers and of the layer tree's
// dump after the pass (every dump option, with the applier's state). With WEBKIT_RUN_BENCHMARKS=1 it repeats the pass
// until a second has passed and prints <Shape>: <ms> ms <rate> MB/s checksum=<hex>, where ms is the time inside the
// timed calls (a pass's setup and clean-up commits are not timed) and the rate is thousands of layer changes, scrolling
// nodes and refreshes per second. The time includes the SPI's own parse and encode of each bundle, the same for both
// implementations.
//
// The page is idle (an empty document, never in a window), so the web process sends no commit of its own, and every
// bundle is committed synchronously on the main thread.

namespace TestWebKitAPI {

namespace {

constexpr unsigned layerCount = 1000;
constexpr unsigned surfaceCount = 8;
constexpr unsigned surfaceSide = 32;
constexpr Seconds stepTimeout = 10_s;

constexpr _WKCALayerTreeAsTextOptions dumpOptions = static_cast<_WKCALayerTreeAsTextOptions>(
    _WKCALayerTreeAsTextOptionsRemoteLayersOnly | _WKCALayerTreeAsTextOptionsIncludeLayerClasses | _WKCALayerTreeAsTextOptionsIncludeNames
    | _WKCALayerTreeAsTextOptionsIncludeTransforms | _WKCALayerTreeAsTextOptionsIncludeVisibility | _WKCALayerTreeAsTextOptionsIncludeContents
    | _WKCALayerTreeAsTextOptionsIncludeAnimations | _WKCALayerTreeAsTextOptionsIncludeApplierState);

struct Fnv {
    uint64_t value { 14695981039346656037ull };

    void hash(const char* bytes, size_t length)
    {
        for (size_t i = 0; i < length; ++i) {
            value ^= static_cast<uint8_t>(bytes[i]);
            value *= 1099511628211ull;
        }
    }
};

// A description: one directive per line.
class Text {
public:
    void line(const char* format, ...) WTF_ATTRIBUTE_PRINTF(2, 3)
    {
        char buffer[512];
        va_list arguments;
        va_start(arguments, format);
        int length = vsnprintf(buffer, sizeof(buffer), format, arguments);
        va_end(arguments);
        m_text.append(buffer, std::min<size_t>(length, sizeof(buffer) - 1));
        m_text.push_back('\n');
    }

    void append(const std::string& string) { m_text += string; }
    const std::string& string() const { return m_text; }

private:
    std::string m_text;
};

struct Pass {
    uint64_t checksum { 0 };
    uint64_t entries { 0 }; // The work the timed calls did: layer changes, scrolling nodes and refreshes.
    double timedMilliseconds { 0 };
};

// The ids of the layers: u1 is the root, u2... its tree, a node's parent coming before it.
unsigned parentOf(unsigned layer) { return 1 + (layer - 2) / 6; }

std::string childrenOf(unsigned parent, unsigned count, unsigned rotation = 0, bool reversed = false)
{
    std::vector<unsigned> children;
    for (unsigned layer = 2; layer <= count + 1; ++layer) {
        if (parentOf(layer) == parent)
            children.push_back(layer);
    }
    if (children.empty())
        return { };
    std::rotate(children.begin(), children.begin() + rotation % children.size(), children.end());
    if (reversed)
        std::reverse(children.begin(), children.end());
    std::string list;
    for (auto child : children)
        list += (list.empty() ? "u" : ",u") + std::to_string(child);
    return list;
}

unsigned parentCount(unsigned count) { return parentOf(count + 1); }

// A web view, the surfaces backing stores name, the digest and the timer.
class Session {
public:
    Session()
    {
        m_webView = adoptNS([[TestWKWebView alloc] initWithFrame:NSMakeRect(0, 0, 800, 600)]);
        [m_webView loadHTMLString:@"" baseURL:nil];
        __block bool done = false;
        [m_webView _doAfterNextPresentationUpdate:^{
            done = true;
        }];
        m_ready = Util::runFor(&done, stepTimeout);
        m_surfaces = adoptNS([[NSMutableArray alloc] init]);
        for (unsigned i = 0; i < surfaceCount; ++i) {
            NSDictionary *properties = @{
                (id)kIOSurfaceWidth: @(surfaceSide),
                (id)kIOSurfaceHeight: @(surfaceSide),
                (id)kIOSurfaceBytesPerElement: @4,
                (id)kIOSurfacePixelFormat: @((unsigned)'BGRA'),
            };
            RetainPtr<IOSurfaceRef> surface = adoptCF(IOSurfaceCreate((CFDictionaryRef)properties));
            [m_surfaces addObject:(id)surface.get()];
        }
    }

    bool ready() const { return m_ready; }

    // Commits the description, hashing the answer. The call is timed when `entries` is nonzero, which adds it to the work done.
    void commit(const Text& text, uint64_t entries = 0)
    {
        auto start = MonotonicTime::now();
        RetainPtr answer = [m_webView _applyLayerTreeCommitBundleForTesting:@(text.string().c_str()) surfaces:m_surfaces.get()];
        auto elapsed = MonotonicTime::now() - start;
        if (entries) {
            m_pass.timedMilliseconds += elapsed.milliseconds();
            m_pass.entries += entries;
        }
        const char* utf8 = answer.get().UTF8String;
        if (!utf8 || !*utf8 || [answer containsString:@"error "] || [answer containsString:@"decode=rejected"] || [answer containsString:@"invalid=1"])
            ADD_FAILURE() << "the commit failed: " << (utf8 ? utf8 : "(no answer)");
        else
            m_digest.hash(utf8, strlen(utf8));
    }

    // The checksum covers the answers and the layers the host holds now.
    Pass finish()
    {
        RetainPtr dump = [m_webView _caLayerTreeAsTextWithOptions:dumpOptions];
        const char* utf8 = dump.get().UTF8String;
        m_digest.hash(utf8 ? utf8 : "", utf8 ? strlen(utf8) : 0);
        m_pass.checksum = m_digest.value;
        return m_pass;
    }

    void resetPass()
    {
        m_pass = { };
        m_digest = { };
    }

private:
    RetainPtr<TestWKWebView> m_webView;
    RetainPtr<NSMutableArray> m_surfaces;
    Fnv m_digest;
    Pass m_pass;
    bool m_ready { false };
};

void beginBundle(Text& text, bool withMainFrame = false)
{
    text.line("bundle");
    if (withMainFrame)
        text.line("mainframe scale=1 minscale=1 maxscale=1 initialscale=1");
}

// The root, once per session. It stays between passes.
void createRoot(Session& session)
{
    Text text;
    beginBundle(text, true);
    text.line("frame root=u1 contents=800x600");
    text.line("create id=u1 type=root");
    text.line("set id=u1 bounds=0,0,800,600 position=400,300,0");
    text.line("end");
    session.commit(text);
}

const char* const layerTypes[] = { "simple", "web", "transform", "shape", "backdrop", "contentsprovided" };

// Creates `count` layers u2... in the tree parentOf describes, under the root.
void createLayers(Text& text, unsigned count, bool withGeometry = true)
{
    for (unsigned layer = 2; layer <= count + 1; ++layer) {
        text.line("create id=u%u type=%s", layer, layerTypes[layer % std::size(layerTypes)]);
        if (withGeometry)
            text.line("set id=u%u bounds=0,0,%u,%u position=%u,%u,0 opacity=0.%u", layer, 20 + layer % 50, 10 + layer % 30, layer % 400, layer % 300, 1 + layer % 9);
    }
    for (unsigned parent = 1; parent <= parentCount(count); ++parent) {
        auto children = childrenOf(parent, count);
        if (!children.empty())
            text.line("set id=u%u children=%s", parent, children.c_str());
    }
}

void destroyLayers(Text& text, unsigned count)
{
    text.line("set id=u1 children=");
    for (unsigned layer = 2; layer <= count + 1; ++layer)
        text.line("destroy id=u%u", layer);
}

// Setup and clean-up commits are not timed: they put the host back to the root alone.
void createTree(Session& session, unsigned count)
{
    Text text;
    beginBundle(text);
    text.line("frame");
    createLayers(text, count);
    text.line("end");
    session.commit(text);
}

void destroyTree(Session& session, unsigned count)
{
    Text text;
    beginBundle(text);
    text.line("frame");
    destroyLayers(text, count);
    text.line("end");
    session.commit(text);
}

Pass commitCreatePass(Session& session)
{
    Text text;
    beginBundle(text);
    text.line("frame");
    createLayers(text, layerCount);
    text.line("end");
    session.commit(text, layerCount);
    Pass pass = session.finish();
    destroyTree(session, layerCount);
    return pass;
}

// One property of every layer changes in each commit, the property rotating with the round and the layer.
Pass commitPropertiesPass(Session& session)
{
    createTree(session, layerCount);
    for (unsigned round = 0; round < 10; ++round) {
        Text text;
        beginBundle(text);
        text.line("frame");
        for (unsigned layer = 2; layer <= layerCount + 1; ++layer) {
            switch ((layer + round) % 8) {
            case 0:
                text.line("set id=u%u position=%u,%u,0", layer, (layer * 7 + round) % 400, (layer * 3 + round) % 300);
                break;
            case 1:
                text.line("set id=u%u bounds=0,0,%u,%u", layer, 20 + (layer + round) % 60, 10 + (layer + round) % 40);
                break;
            case 2:
                text.line("set id=u%u opacity=0.%u", layer, 1 + (layer + round) % 9);
                break;
            case 3:
                text.line("set id=u%u bg=#%02x%02x%02x", layer, (layer * 5 + round) % 256, (layer * 11) % 256, (round * 40) % 256);
                break;
            case 4:
                text.line("set id=u%u transform=translate:%u,%u,0", layer, round, layer % 20);
                break;
            case 5:
                text.line("set id=u%u hidden=%u", layer, (layer + round) % 2);
                break;
            case 6:
                text.line("set id=u%u cornerradius=%u", layer, (layer + round) % 12);
                break;
            default:
                text.line("set id=u%u name=layer%%20%u", layer, (layer + round) % 100);
                break;
            }
        }
        text.line("end");
        session.commit(text, layerCount);
    }
    Pass pass = session.finish();
    destroyTree(session, layerCount);
    return pass;
}

// Each commit reorders every layer's children: a rotation, and every other round a reversal too.
Pass commitHierarchyPass(Session& session)
{
    createTree(session, layerCount);
    for (unsigned round = 1; round <= 10; ++round) {
        Text text;
        beginBundle(text);
        text.line("frame");
        unsigned changes = 0;
        for (unsigned parent = 1; parent <= parentCount(layerCount); ++parent) {
            auto children = childrenOf(parent, layerCount, round, !(round % 2));
            if (children.empty())
                continue;
            text.line("set id=u%u children=%s", parent, children.c_str());
            ++changes;
        }
        text.line("end");
        session.commit(text, changes);
    }
    Pass pass = session.finish();
    destroyTree(session, layerCount);
    return pass;
}

Pass commitDestroyPass(Session& session)
{
    createTree(session, layerCount);
    Text text;
    beginBundle(text);
    text.line("frame");
    destroyLayers(text, layerCount);
    text.line("end");
    session.commit(text, layerCount);
    return session.finish();
}

// Backing stores attach to every layer, move between surfaces and detach.
Pass commitBackingStoresPass(Session& session)
{
    createTree(session, layerCount);
    for (unsigned round = 0; round < 6; ++round) {
        Text text;
        beginBundle(text);
        text.line("frame");
        for (unsigned layer = 2; layer <= layerCount + 1; ++layer) {
            if (round % 3 == 2)
                text.line("set id=u%u backing=none", layer);
            else
                text.line("set id=u%u backing=surface:%u bspainted=0,0,%u,%u bsopaque=%u", layer, (layer + round) % surfaceCount, surfaceSide, surfaceSide, round % 2);
        }
        text.line("end");
        session.commit(text, layerCount);
    }
    Pass pass = session.finish();
    destroyTree(session, layerCount);
    return pass;
}

constexpr unsigned scrollingLayerCount = 200;
constexpr unsigned scrollingNodeCount = 50;

// A layer commit that carries a scrolling transaction of 50 nodes whose layers it also changes. Its frame names the
// scrolling tree's root frame, as the web process's always does: the UI process asserts that a commit has one.
Pass commitWithScrollingPass(Session& session)
{
    createTree(session, scrollingLayerCount);
    for (unsigned round = 0; round < 5; ++round) {
        Text text;
        beginBundle(text);
        text.line("frame scrollgeometry=800x2400 full=1 scrollroot=1");
        for (unsigned layer = 2; layer <= scrollingLayerCount + 1; ++layer)
            text.line("set id=u%u position=%u,%u,0", layer, (layer * 7 + round) % 400, (layer * 3 + round) % 300);
        text.line("node type=main id=1 layer=u1 container=u1 contents=u2");
        for (unsigned node = 2; node <= scrollingNodeCount; ++node)
            text.line("node type=overflow id=%u parent=%u layer=u%u container=u%u contents=u%u", node, 1 + (node - 2) / 3, node + 1, node + 1, node + 100);
        text.line("end");
        session.commit(text, scrollingLayerCount + scrollingNodeCount);
    }
    Pass pass = session.finish();
    destroyTree(session, scrollingLayerCount);
    return pass;
}

constexpr unsigned refreshLayerCount = 100;
constexpr unsigned refreshFrames = 100;

// Frames of a page that animates: a commit of ten layers' opacity, then the display refresh that lets the next go.
Pass displayRefreshPass(Session& session)
{
    createTree(session, refreshLayerCount);
    Text text;
    for (unsigned frame = 0; frame < refreshFrames; ++frame) {
        beginBundle(text);
        text.line("frame");
        for (unsigned i = 0; i < 10; ++i)
            text.line("set id=u%u opacity=0.%u", 2 + (frame * 10 + i) % refreshLayerCount, 1 + (frame + i) % 9);
        text.line("end");
        text.line("refresh");
    }
    session.commit(text, refreshFrames * 11);
    Pass pass = session.finish();
    destroyTree(session, refreshLayerCount);
    return pass;
}

constexpr unsigned mixedLayerCount = 300;

// A page's life in one description: it appears, changes, scrolls, animates, repaints, reorders and goes.
Pass commitMixedPagePass(Session& session)
{
    Text text;
    uint64_t entries = 0;
    beginBundle(text);
    text.line("frame scrollgeometry=800x2400 full=1 scrollroot=1");
    createLayers(text, mixedLayerCount);
    text.line("node type=main id=1 layer=u1 container=u1 contents=u2");
    for (unsigned node = 2; node <= 20; ++node)
        text.line("node type=overflow id=%u parent=%u layer=u%u container=u%u contents=u%u", node, 1 + (node - 2) / 3, node + 1, node + 1, node + 100);
    text.line("end");
    entries += mixedLayerCount + 20;
    for (unsigned round = 0; round < 6; ++round) {
        beginBundle(text);
        text.line("frame");
        for (unsigned layer = 2; layer <= mixedLayerCount + 1; layer += 3) {
            text.line("set id=u%u position=%u,%u,0 opacity=0.%u", layer, (layer + round * 13) % 400, (layer * 3 + round) % 300, 1 + (layer + round) % 9);
            if (layer % 2)
                text.line("set id=u%u backing=surface:%u bspainted=0,0,%u,%u", layer, (layer + round) % surfaceCount, surfaceSide, surfaceSide);
            ++entries;
        }
        for (unsigned layer = 3; layer <= mixedLayerCount + 1; layer += 10) {
            text.line("anim id=u%u key=fade%u type=basic keypath=opacity dur=1 values=f0;f1", layer, round);
            ++entries;
        }
        auto children = childrenOf(1, mixedLayerCount, round + 1, round % 2);
        text.line("set id=u1 children=%s", children.c_str());
        ++entries;
        text.line("end");
        text.line("refresh");
        ++entries;
    }
    beginBundle(text);
    text.line("frame");
    for (unsigned layer = 3; layer <= mixedLayerCount + 1; layer += 10)
        text.line("unanim id=u%u key=fade0", layer);
    // The dump names a layer's contents by its address, so no layer keeps a surface into it.
    for (unsigned layer = 3; layer <= mixedLayerCount + 1; layer += 2) {
        text.line("set id=u%u backing=none", layer);
        ++entries;
    }
    text.line("end");
    session.commit(text, entries);
    Pass pass = session.finish();
    destroyTree(session, mixedLayerCount);
    return pass;
}

using PassFunction = Pass (*)(Session&);

// Runs the pass once and checks its checksum. With WEBKIT_RUN_BENCHMARKS=1, runs it again until a second has passed
// and prints the line the benchmark scripts read.
void runShape(PassFunction pass, ASCIILiteral name, uint64_t expectedChecksum)
{
    Session session;
    if (!session.ready()) {
        ADD_FAILURE() << "the page did not load within the step timeout";
        return;
    }
    createRoot(session);

    session.resetPass();
    Pass first = pass(session);
    EXPECT_EQ(first.checksum, expectedChecksum) << name.characters() << " checksum is " << std::hex << first.checksum;

    if (!getenv("WEBKIT_RUN_BENCHMARKS"))
        return;

    uint64_t totalEntries = 0;
    double milliseconds = 0;
    auto start = MonotonicTime::now();
    do {
        session.resetPass();
        Pass next = pass(session);
        EXPECT_EQ(next.checksum, first.checksum);
        totalEntries += next.entries;
        milliseconds += next.timedMilliseconds;
    } while (MonotonicTime::now() - start < 1_s);
    SAFE_PRINTF("%s: %.1f ms %.2f MB/s checksum=%016llx\n", name, milliseconds, totalEntries / milliseconds, static_cast<unsigned long long>(first.checksum));
}

// WebViewStartUp is a pass of its own: a new web view, its first commit and the layers it builds, all timed.
void runWebViewStartUp(uint64_t expectedChecksum)
{
    auto onePass = [] {
        auto start = MonotonicTime::now();
        Session session;
        Pass pass;
        if (!session.ready()) {
            ADD_FAILURE() << "the page did not load within the step timeout";
            return pass;
        }
        createRoot(session);
        createTree(session, 20);
        pass = session.finish();
        pass.timedMilliseconds = (MonotonicTime::now() - start).milliseconds();
        pass.entries = 21;
        return pass;
    };

    Pass first = onePass();
    EXPECT_EQ(first.checksum, expectedChecksum) << "WebViewStartUp checksum is " << std::hex << first.checksum;

    if (!getenv("WEBKIT_RUN_BENCHMARKS"))
        return;

    uint64_t totalEntries = 0;
    double milliseconds = 0;
    auto start = MonotonicTime::now();
    do {
        Pass next = onePass();
        EXPECT_EQ(next.checksum, first.checksum);
        totalEntries += next.entries;
        milliseconds += next.timedMilliseconds;
    } while (MonotonicTime::now() - start < 1_s);
    SAFE_PRINTF("WebViewStartUp: %.1f ms %.2f MB/s checksum=%016llx\n", milliseconds, totalEntries / milliseconds, static_cast<unsigned long long>(first.checksum));
}

} // namespace

// The checksums are the C++'s, recorded by the first build.
TEST(RemoteLayerTreeBench, CommitCreate)
{
    runShape(commitCreatePass, "CommitCreate"_s, 0xb722564c02f33875ull);
}

TEST(RemoteLayerTreeBench, CommitProperties)
{
    runShape(commitPropertiesPass, "CommitProperties"_s, 0x30ad0c2b3cb6daa0ull);
}

TEST(RemoteLayerTreeBench, CommitHierarchy)
{
    runShape(commitHierarchyPass, "CommitHierarchy"_s, 0xfa4ba30d4ce90eabull);
}

TEST(RemoteLayerTreeBench, CommitDestroy)
{
    runShape(commitDestroyPass, "CommitDestroy"_s, 0xb34dde354d803a1dull);
}

TEST(RemoteLayerTreeBench, CommitBackingStores)
{
    runShape(commitBackingStoresPass, "CommitBackingStores"_s, 0xa7ac9e96566b3b55ull);
}

TEST(RemoteLayerTreeBench, CommitWithScrolling)
{
    runShape(commitWithScrollingPass, "CommitWithScrolling"_s, 0x08bf8b545b4a058cull);
}

TEST(RemoteLayerTreeBench, DisplayRefresh)
{
    runShape(displayRefreshPass, "DisplayRefresh"_s, 0x2f9bef1df878ee0cull);
}

TEST(RemoteLayerTreeBench, CommitMixedPage)
{
    runShape(commitMixedPagePass, "CommitMixedPage"_s, 0xbc065e5906350092ull);
}

TEST(RemoteLayerTreeBench, WebViewStartUp)
{
    runWebViewStartUp(0xa336241d136abc41ull);
}

// Not a shape: compare-arms.py runs it as the process start-up whose cost it subtracts from each shape's.
TEST(RemoteLayerTreeBench, StartUp)
{
}

} // namespace TestWebKitAPI

#endif // PLATFORM(MAC)
