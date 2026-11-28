/*
 * Copyright (C) 2014-2026 Apple Inc. All rights reserved.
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
#import "WKWebViewPrivateForTesting.h"

#import "AudioSessionRoutingArbitratorProxy.h"
#import "BufferAndBackendInfo.h"
#import "Decoder.h"
#import "DisplayListDataTester.h"
#import "Encoder.h"
#import "EditingRange.h"
#import "EndowmentStateTracker.h"
#import "GeneratedSerializers.h"
#import "GPUProcessProxy.h"
#import "LayerProperties.h"
#import "LogStream.h"
#import "MediaPermissionPromptCustomization.h"
#import "MediaSessionCoordinatorProxyPrivate.h"
#import "NetworkProcessProxy.h"
#import "PendingSnapshotDrawing.h"
#import "PlatformCAAnimationRemote.h"
#import "PlaybackSessionManagerProxy.h"
#import "PrintInfo.h"
#import "RemoteLayerBackingStore.h"
#import "RemoteLayerTreeCommitBundle.h"
#import "RemoteLayerTreeDrawingAreaProxy.h"
#import "RemoteLayerTreeHost.h"
#import "RemoteLayerTreeNode.h"
#import "RemoteScrollingCoordinatorProxy.h"
#import "RemoteScrollingCoordinatorTransaction.h"
#import "SuspendedPageProxy.h"
#import "UserMediaProcessManager.h"
#import "VideoPresentationManagerProxy.h"
#import "ViewGestureController.h"
#import "ViewSnapshotStore.h"
#import "WKColorExtensionView.h"
#import "WKContentViewInteraction.h"
#import "WKPreferencesInternal.h"
#import "WKWebViewInternal.h"
#import "WebFrameProxy.h"
#import "WebPageProxy.h"
#import "WebPageProxyTesting.h"
#import "WebProcessPool.h"
#import "WebProcessProxy.h"
#import "WebViewImpl.h"
#import "WebsiteDataStore.h"
#import "_WKFrameHandleInternal.h"
#import "_WKInspectorInternal.h"
#import <WebCore/AXObjectTypes.h>
#import <WebCore/AttributedString.h>
#import <WebCore/BoxSides.h>
#import <WebCore/Color.h>
#import <WebCore/HighlightVisibility.h>
#import <WebCore/NowPlayingInfo.h>
#import <WebCore/ScrollingNodeID.h>
#import <WebCore/ScrollingStateFrameScrollingNode.h>
#import <WebCore/ScrollingStateScrollingNode.h>
#import <WebCore/ScrollingStateTree.h>
#import <WebCore/SharedBuffer.h>
#import <WebCore/TextIndicator.h>
#import <WebCore/ValidationBubble.h>
#import <pal/spi/cocoa/QuartzCoreSPI.h>
#import <wtf/Box.h>
#import <wtf/HexNumber.h>
#import <wtf/RetainPtr.h>
#import <wtf/RuntimeApplicationChecks.h>
#import <wtf/TZoneMallocInlines.h>
#import <wtf/cocoa/TypeCastsCocoa.h>
#import <wtf/cocoa/VectorCocoa.h>
#if USE(APPLE_INTERNAL_SDK)
#import <wtf/cocoa/Entitlements.h>
#import <wtf/spi/darwin/XPCSPI.h>
#endif
#import <wtf/text/MakeString.h>
#import <wtf/text/StringToIntegerConversion.h>

#if HAVE(LIBPROC)
#include <libproc.h>
#else
extern "C" int proc_pidpath(int pid, void* buffer, uint32_t bufferSize);
#define PROC_PIDPATHINFO_MAXSIZE (4 * MAXPATHLEN)
#endif

#if PLATFORM(MAC)
#import "RemoteLayerTreeDrawingAreaProxyMac.h"
#import "WKWebViewMac.h"
#endif

#if PLATFORM(MAC) || PLATFORM(MACCATALYST)
#import "WindowServerConnection.h"
#endif

#if PLATFORM(IOS_FAMILY)
#import "WKWebViewIOS.h"
#endif

#if ENABLE(MODEL_PROCESS)
#import "ModelProcessProxy.h"
#endif

#if ENABLE(THREADED_ANIMATIONS)
#import "RemoteAnimationStack.h"
#import "RemoteMonotonicTimeline.h"
#import "RemoteProgressBasedTimeline.h"
#endif

#if ENABLE(MEDIA_SESSION_COORDINATOR)
@interface WKMediaSessionCoordinatorHelper : NSObject <_WKMediaSessionCoordinatorDelegate>
- (id)initWithCoordinator:(WebCore::MediaSessionCoordinatorClient*)coordinator;
- (void)seekSessionToTime:(double)time withCompletion:(void(^)(BOOL))completionHandler;
- (void)playSessionWithCompletion:(void(^)(BOOL))completionHandler;
- (void)pauseSessionWithCompletion:(void(^)(BOOL))completionHandler;
- (void)setSessionTrack:(NSString*)trackIdentifier withCompletion:(void(^)(BOOL))completionHandler;
- (void)coordinatorStateChanged:(_WKMediaSessionCoordinatorState)state;
@end
#endif

@implementation _WKMediaCapturePermissionPromptForTesting {
#if ENABLE(MEDIA_STREAM)
    RefPtr<WebKit::MediaPermissionPromptForTesting> _prompt;
#endif
}

#if ENABLE(MEDIA_STREAM)
- (instancetype)_initWithPrompt:(Ref<WebKit::MediaPermissionPromptForTesting>&&)prompt
{
    if (!(self = [super init]))
        return nil;

    _prompt = WTF::move(prompt);
    return self;
}

static RetainPtr<NSArray<NSDictionary<NSString *, NSString *> *>> devicesForTesting(const Vector<WebKit::MediaPermissionPromptForTesting::Device>& devices)
{
    return createNSArray(devices, [](auto& device) {
        return @{
            @"id": device.persistentID.createNSString(),
            @"label": device.label.createNSString()
        };
    });
}
#endif

- (NSString *)title
{
#if ENABLE(MEDIA_STREAM)
    return _prompt->title().createNSString().autorelease();
#else
    return @"";
#endif
}

- (NSString *)informativeText
{
#if ENABLE(MEDIA_STREAM)
    return nsStringNilIfNull(_prompt->informativeText()).autorelease();
#else
    return nil;
#endif
}

- (NSArray<NSString *> *)buttonTitles
{
#if ENABLE(MEDIA_STREAM)
    return createNSArray(_prompt->buttonTitles()).autorelease();
#else
    return @[ ];
#endif
}

- (BOOL)showsPreview
{
#if ENABLE(MEDIA_STREAM)
    return _prompt->showsPreview();
#else
    return NO;
#endif
}

- (NSArray<NSDictionary<NSString *, NSString *> *> *)cameras
{
#if ENABLE(MEDIA_STREAM)
    return devicesForTesting(protect(_prompt)->cameras()).autorelease();
#else
    return @[ ];
#endif
}

- (NSArray<NSDictionary<NSString *, NSString *> *> *)microphones
{
#if ENABLE(MEDIA_STREAM)
    return devicesForTesting(protect(_prompt)->microphones()).autorelease();
#else
    return @[ ];
#endif
}

- (NSString *)selectedCameraID
{
#if ENABLE(MEDIA_STREAM)
    return nsStringNilIfEmpty(protect(_prompt)->selectedCameraID()).autorelease();
#else
    return nil;
#endif
}

- (NSString *)selectedMicrophoneID
{
#if ENABLE(MEDIA_STREAM)
    return nsStringNilIfEmpty(protect(_prompt)->selectedMicrophoneID()).autorelease();
#else
    return nil;
#endif
}

- (NSUInteger)audioLevelUpdateCount
{
#if ENABLE(MEDIA_STREAM)
    return protect(_prompt)->audioLevelUpdateCount();
#else
    return 0;
#endif
}

- (NSUInteger)previewLayerCount
{
#if ENABLE(MEDIA_STREAM)
    return protect(_prompt)->previewLayerCount();
#else
    return 0;
#endif
}

- (BOOL)hasPreviewLayer
{
#if ENABLE(MEDIA_STREAM)
    return protect(_prompt)->hasPreviewLayer();
#else
    return NO;
#endif
}

- (void)selectCameraAtIndex:(NSUInteger)index
{
#if ENABLE(MEDIA_STREAM)
    protect(_prompt)->selectCamera(index);
#else
    UNUSED_PARAM(index);
#endif
}

- (void)selectMicrophoneAtIndex:(NSUInteger)index
{
#if ENABLE(MEDIA_STREAM)
    protect(_prompt)->selectMicrophone(index);
#else
    UNUSED_PARAM(index);
#endif
}

- (void)respondWithButtonIndex:(NSUInteger)index cameraID:(NSString *)cameraID microphoneID:(NSString *)microphoneID
{
#if ENABLE(MEDIA_STREAM)
    protect(_prompt)->respond({ .buttonIndex = index, .cameraPersistentID = cameraID, .microphonePersistentID = microphoneID });
#else
    UNUSED_PARAM(index);
    UNUSED_PARAM(cameraID);
    UNUSED_PARAM(microphoneID);
#endif
}

- (void)dismissWithoutAnswer
{
#if ENABLE(MEDIA_STREAM)
    protect(_prompt)->respond({ });
#endif
}

@end

#if ENABLE(UI_SIDE_COMPOSITING)
// The scrolling transaction testing SPI: builds scrolling state trees from a text spec in the UI process, encodes
// each into a RemoteScrollingCoordinatorTransaction, decodes it as the UI process would, and for "commit" hands the
// decoded transaction to the page's RemoteScrollingCoordinatorProxy.
namespace WebKit {
namespace ScrollingTransactionTesting {

using namespace WebCore;

struct NodeSpec {
    HashMap<String, String> fields;
};

struct TransactionSpec {
    HashMap<String, String> fields;
    Vector<NodeSpec> nodes;
    Vector<String> ops;
};

static String field(const HashMap<String, String>& fields, const String& key, const String& fallback = "none"_s)
{
    auto it = fields.find(key);
    return it == fields.end() ? fallback : it->value;
}

static Vector<TransactionSpec> parseSpec(const String& spec)
{
    Vector<TransactionSpec> transactions;
    Vector<String> pendingOps;
    std::optional<TransactionSpec> current;
    for (auto line : StringView(spec).splitAllowingEmptyEntries('\n')) {
        auto hash = line.find('#');
        if (hash != notFound)
            line = line.left(hash);
        Vector<String> tokens;
        for (auto token : line.split(' '))
            tokens.append(token.toString());
        if (tokens.isEmpty())
            continue;
        if (tokens[0] == "op"_s) {
            pendingOps.append(makeStringByJoining(tokens.subvector(1), " "_s));
            continue;
        }
        if (tokens[0] == "tx"_s) {
            current = TransactionSpec { };
            current->ops = std::exchange(pendingOps, { });
            for (size_t i = 1; i < tokens.size(); ++i) {
                auto equals = tokens[i].find('=');
                if (equals != notFound)
                    current->fields.set(tokens[i].left(equals), tokens[i].substring(equals + 1));
            }
            continue;
        }
        if (tokens[0] == "node"_s && current) {
            NodeSpec node;
            for (size_t i = 1; i < tokens.size(); ++i) {
                auto equals = tokens[i].find('=');
                if (equals != notFound)
                    node.fields.set(tokens[i].left(equals), tokens[i].substring(equals + 1));
            }
            current->nodes.append(WTF::move(node));
            continue;
        }
        if (tokens[0] == "end"_s && current) {
            transactions.append(WTF::move(*current));
            current = std::nullopt;
        }
    }
    return transactions;
}

static std::optional<uint64_t> number(StringView text)
{
    return parseInteger<uint64_t>(text);
}

struct Context {
    ProcessIdentifier ownProcess;
    ProcessIdentifier otherProcess;
    Vector<PlatformLayerIdentifier> hostLayers;
};

static ScrollingNodeID nodeID(const Context& context, const String& token)
{
    bool foreign = token.startsWith('f');
    auto raw = number(foreign ? StringView(token).substring(1) : StringView(token)).value_or(1);
    return { ObjectIdentifier<ScrollingNodeIDType>(raw ? raw : 1), foreign ? context.otherProcess : context.ownProcess };
}

static std::optional<ScrollingNodeID> optionalNodeID(const Context& context, const String& token)
{
    if (token == "none"_s)
        return std::nullopt;
    return nodeID(context, token);
}

static std::optional<PlatformLayerIdentifier> layerID(const Context& context, const String& token)
{
    if (token.length() < 2)
        return std::nullopt;
    auto raw = number(StringView(token).substring(1)).value_or(0);
    constexpr uint64_t unusedBase = 0x70000000;
    switch (token[0]) {
    case 'r':
        if (context.hostLayers.isEmpty())
            return std::nullopt;
        return context.hostLayers[raw % context.hostLayers.size()];
    case 'u':
        return PlatformLayerIdentifier { ObjectIdentifier<PlatformLayerIdentifierType>(unusedBase + raw), context.ownProcess };
    case 'x':
        return PlatformLayerIdentifier { ObjectIdentifier<PlatformLayerIdentifierType>(unusedBase + raw), context.otherProcess };
    default:
        return std::nullopt;
    }
}

static std::optional<FrameIdentifier> frameID(const String& token)
{
    auto raw = number(token);
    if (!raw || !*raw)
        return std::nullopt;
    return ObjectIdentifier<FrameIdentifierType>(*raw);
}

static float geometryValue(const String& geometry, float ok)
{
    if (geometry == "zero"_s)
        return 0;
    if (geometry == "neg"_s)
        return -1;
    if (geometry == "nan"_s)
        return std::numeric_limits<float>::quiet_NaN();
    if (geometry == "inf"_s)
        return std::numeric_limits<float>::infinity();
    if (geometry == "ninf"_s)
        return -std::numeric_limits<float>::infinity();
    if (geometry == "huge"_s)
        return 1e30f;
    if (geometry == "tiny"_s)
        return 1e-30f;
    return ok;
}

static int originValue(float value)
{
    if (std::isnan(value))
        return 0;
    return clampTo<int>(static_cast<double>(value));
}

static std::optional<RequestedScrollData> requestedScrollData(const String& token)
{
    if (token == "none"_s)
        return std::nullopt;
    auto parts = token.split(':');
    if (parts.size() != 4)
        return std::nullopt;
    RequestedScrollData data;
    auto& kind = parts[0];
    bool isDelta = false;
    if (kind == "pos"_s)
        data.requestType = ScrollRequestType::PositionUpdate;
    else if (kind == "apos"_s)
        data.requestType = ScrollRequestType::AnimatedPositionUpdate;
    else if (kind == "delta"_s) {
        data.requestType = ScrollRequestType::DeltaUpdate;
        isDelta = true;
    } else if (kind == "adelta"_s) {
        data.requestType = ScrollRequestType::AnimatedDeltaUpdate;
        isDelta = true;
    } else if (kind == "cancel"_s)
        data.requestType = ScrollRequestType::CancelAnimatedScroll;
    else if (kind == "implicit"_s) {
        data.requestType = ScrollRequestType::ImplicitDeltaUpdate;
        isDelta = true;
    } else
        return std::nullopt;
    float x = parseIntegerAllowingTrailingJunk<int>(StringView(parts[1])).value_or(0);
    float y = parseIntegerAllowingTrailingJunk<int>(StringView(parts[2])).value_or(0);
    if (isDelta)
        data.scrollPositionOrDelta = FloatSize { x, y };
    else
        data.scrollPositionOrDelta = FloatPoint { x, y };
    if (auto identifier = number(parts[3]); identifier && *identifier)
        data.identifier = ObjectIdentifier<ScrollRequestIdentifierType>(*identifier);
    return data;
}

static std::optional<ScrollingNodeType> nodeType(const String& type)
{
    if (type == "main"_s)
        return ScrollingNodeType::MainFrame;
    if (type == "sub"_s)
        return ScrollingNodeType::Subframe;
    if (type == "overflow"_s)
        return ScrollingNodeType::Overflow;
    if (type == "fixed"_s)
        return ScrollingNodeType::Fixed;
    if (type == "sticky"_s)
        return ScrollingNodeType::Sticky;
    if (type == "positioned"_s)
        return ScrollingNodeType::Positioned;
    if (type == "proxy"_s)
        return ScrollingNodeType::OverflowProxy;
    return std::nullopt;
}

static UniqueRef<ScrollingStateTree> buildTree(const Context& context, const TransactionSpec& transaction)
{
    auto tree = ScrollingStateTree::create();
    for (auto& nodeSpec : transaction.nodes) {
        auto& fields = nodeSpec.fields;
        auto type = nodeType(field(fields, "type"_s));
        if (!type)
            continue;
        auto id = nodeID(context, field(fields, "id"_s));
        auto index = number(field(fields, "index"_s, "0"_s)).value_or(0);
        // A node whose insertion fails is skipped, as the web process could not have sent it.
        if (!tree->insertNode(*type, id, optionalNodeID(context, field(fields, "parent"_s)), index))
            continue;
        RefPtr node = tree->stateNodeForID(id);
        if (!node)
            continue;
        node->setLayer(LayerRepresentation { layerID(context, field(fields, "layer"_s)) });
        if (RefPtr scrollingNode = dynamicDowncast<ScrollingStateScrollingNode>(node.get())) {
            auto geometry = field(fields, "geom"_s, "ok"_s);
            scrollingNode->setScrollContainerLayer(LayerRepresentation { layerID(context, field(fields, "container"_s)) });
            scrollingNode->setScrolledContentsLayer(LayerRepresentation { layerID(context, field(fields, "contents"_s)) });
            scrollingNode->setScrollableAreaSize({ geometryValue(geometry, 800), geometryValue(geometry, 600) });
            scrollingNode->setTotalContentsSize({ geometryValue(geometry, 800), geometryValue(geometry, 2400) });
            scrollingNode->setScrollPosition({ geometryValue(geometry, 0), geometryValue(geometry, 10) });
            scrollingNode->setScrollOrigin({ originValue(geometryValue(geometry, 0)), originValue(geometryValue(geometry, 0)) });
            if (auto request = requestedScrollData(field(fields, "req"_s)))
                scrollingNode->setRequestedScrollData(WTF::move(*request));
        }
        if (RefPtr frameNode = dynamicDowncast<ScrollingStateFrameScrollingNode>(node.get())) {
            frameNode->setHeaderLayer(LayerRepresentation { layerID(context, field(fields, "header"_s)) });
            frameNode->setFooterLayer(LayerRepresentation { layerID(context, field(fields, "footer"_s)) });
        }
    }
    if (field(transaction.fields, "full"_s, "0"_s) == "1"_s)
        tree->setAllPropertiesChanged();
    return tree;
}

static void describe(StringBuilder& builder, const RemoteScrollingCoordinatorTransaction& transaction)
{
    CheckedRef tree = *transaction.scrollingStateTree();
    builder.append(tree->scrollingStateTreeAsText({ ScrollingStateTreeAsTextBehavior::IncludeNodeIDs, ScrollingStateTreeAsTextBehavior::IncludeLayerIDs }), "hasChanged="_s, tree->hasChangedProperties() ? 1 : 0, " newRoot="_s, tree->hasNewRootStateNode() ? 1 : 0, '\n');
}

} // namespace ScrollingTransactionTesting
} // namespace WebKit
#endif // ENABLE(UI_SIDE_COMPOSITING)

#if ENABLE(UI_SIDE_COMPOSITING)
// The layer tree commit testing SPI: builds a RemoteLayerTreeCommitBundle from a text description (see the SPI's
// declaration), encodes it as the web process would, decodes it as the UI process would, and commits it through the
// page's RemoteLayerTreeDrawingAreaProxy.
namespace WebKit {
namespace LayerTreeCommitTesting {

using namespace WebCore;
using Fields = HashMap<String, String>;

struct Line {
    String verb;
    Fields fields;
};

static Vector<Line> parseLines(const String& text)
{
    Vector<Line> lines;
    for (auto line : StringView(text).splitAllowingEmptyEntries('\n')) {
        auto hash = line.find('#');
        if (hash != notFound)
            line = line.left(hash);
        Line parsed;
        bool first = true;
        for (auto token : line.split(' ')) {
            if (first) {
                parsed.verb = token.toString();
                first = false;
                continue;
            }
            auto equals = token.find('=');
            if (equals != notFound)
                parsed.fields.set(token.left(equals).toString(), token.substring(equals + 1).toString());
            else
                parsed.fields.set(token.toString(), emptyString());
        }
        if (!first)
            lines.append(WTF::move(parsed));
    }
    return lines;
}

static String get(const Fields& fields, const String& key, const String& fallback = emptyString())
{
    auto it = fields.find(key);
    return it == fields.end() ? fallback : it->value;
}

static bool has(const Fields& fields, const String& key)
{
    return fields.contains(key);
}

static double number(StringView token, double fallback = 0)
{
    if (token == "nan"_s)
        return std::numeric_limits<double>::quiet_NaN();
    if (token == "inf"_s)
        return std::numeric_limits<double>::infinity();
    if (token == "-inf"_s)
        return -std::numeric_limits<double>::infinity();
    if (token == "huge"_s)
        return 1e38;
    if (token == "-huge"_s)
        return -1e38;
    if (token == "tiny"_s)
        return 1e-38;
    bool ok = false;
    double value = token.toDouble(ok);
    return ok ? value : fallback;
}

static uint64_t integer(StringView token, uint64_t fallback = 0)
{
    if (token.startsWith("0x"_s))
        return parseInteger<uint64_t>(token.substring(2), 16).value_or(fallback);
    return parseInteger<uint64_t>(token).value_or(fallback);
}

static Vector<double> numbers(const String& token, size_t count, double fallback = 0)
{
    Vector<double> values;
    for (auto part : StringView(token).split(','))
        values.append(number(part, fallback));
    while (values.size() < count)
        values.append(fallback);
    return values;
}

static String percentDecoded(const String& token)
{
    auto utf8 = token.utf8();
    Vector<uint8_t> bytes;
    auto span = utf8.span();
    for (size_t i = 0; i < span.size(); ++i) {
        char c = static_cast<char>(span[i]);
        if (c == '%' && i + 2 < span.size() + 0 && isASCIIHexDigit(span[i + 1]) && isASCIIHexDigit(span[i + 2])) {
            bytes.append(toASCIIHexValue(span[i + 1], span[i + 2]));
            i += 2;
        } else
            bytes.append(span[i]);
    }
    return String::fromUTF8(bytes.span());
}

static Color colorValue(const String& token)
{
    if (token.startsWith('#') && (token.length() == 7 || token.length() == 9)) {
        auto value = parseInteger<uint32_t>(StringView(token).substring(1), 16).value_or(0);
        if (token.length() == 7)
            value = (value << 8) | 0xff;
        return Color(SRGBA<uint8_t> { static_cast<uint8_t>(value >> 24), static_cast<uint8_t>(value >> 16), static_cast<uint8_t>(value >> 8), static_cast<uint8_t>(value) });
    }
    return { };
}

struct Context {
    ScrollingTransactionTesting::Context ids;
    Vector<RetainPtr<IOSurfaceRef>> surfaces;
};

static Markable<PlatformLayerIdentifier> markableLayerID(const Context& context, const String& token)
{
    return Markable<PlatformLayerIdentifier> { ScrollingTransactionTesting::layerID(context.ids, token) };
}

static std::optional<ImageBufferBackendHandle> surfaceHandle(const Context& context, StringView index)
{
    auto i = integer(index, std::numeric_limits<uint64_t>::max());
    if (i >= context.surfaces.size())
        return std::nullopt;
    return ImageBufferBackendHandle { MachSendRight::adopt(IOSurfaceCreateMachPort(context.surfaces[i].get())) };
}

static std::unique_ptr<TransformationMatrix> transformValue(const String& token)
{
    if (token == "identity"_s)
        return makeUnique<TransformationMatrix>();
    if (token.startsWith("translate:"_s)) {
        auto v = numbers(token.substring(10), 3);
        auto matrix = makeUnique<TransformationMatrix>();
        matrix->translate3d(v[0], v[1], v[2]);
        return matrix;
    }
    if (token.startsWith("scale:"_s)) {
        auto v = numbers(token.substring(6), 3, 1);
        auto matrix = makeUnique<TransformationMatrix>();
        matrix->scale3d(v[0], v[1], v[2]);
        return matrix;
    }
    if (token.startsWith("rotate:"_s)) {
        auto matrix = makeUnique<TransformationMatrix>();
        matrix->rotate(numbers(token.substring(7), 1)[0]);
        return matrix;
    }
    auto v = numbers(token, 16);
    return makeUnique<TransformationMatrix>(v[0], v[1], v[2], v[3], v[4], v[5], v[6], v[7], v[8], v[9], v[10], v[11], v[12], v[13], v[14], v[15]);
}

static RefPtr<FilterOperation> filterOperation(const String& token)
{
    auto colon = token.find(':');
    auto name = colon == notFound ? token : token.left(colon);
    auto amounts = numbers(colon == notFound ? emptyString() : token.substring(colon + 1), 4);
    if (name == "grayscale"_s)
        return BasicColorMatrixFilterOperation::create(amounts[0], FilterOperation::Type::Grayscale);
    if (name == "sepia"_s)
        return BasicColorMatrixFilterOperation::create(amounts[0], FilterOperation::Type::Sepia);
    if (name == "saturate"_s)
        return BasicColorMatrixFilterOperation::create(amounts[0], FilterOperation::Type::Saturate);
    if (name == "huerotate"_s)
        return BasicColorMatrixFilterOperation::create(amounts[0], FilterOperation::Type::HueRotate);
    if (name == "invert"_s)
        return BasicComponentTransferFilterOperation::create(amounts[0], FilterOperation::Type::Invert);
    if (name == "opacity"_s)
        return BasicComponentTransferFilterOperation::create(amounts[0], FilterOperation::Type::Opacity);
    if (name == "brightness"_s)
        return BasicComponentTransferFilterOperation::create(amounts[0], FilterOperation::Type::Brightness);
    if (name == "contrast"_s)
        return BasicComponentTransferFilterOperation::create(amounts[0], FilterOperation::Type::Contrast);
    if (name == "blur"_s)
        return BlurFilterOperation::create(amounts[0]);
    if (name == "dropshadow"_s)
        return DropShadowFilterOperation::create(Color::black, { static_cast<int>(amounts[0]), static_cast<int>(amounts[1]) }, static_cast<int>(amounts[2]));
    return nullptr;
}

static std::unique_ptr<FilterOperations> filtersValue(const String& token)
{
    Vector<Ref<FilterOperation>> operations;
    for (auto part : StringView(token).split(';')) {
        if (auto operation = filterOperation(part.toString()))
            operations.append(operation.releaseNonNull());
    }
    return makeUnique<FilterOperations>(WTF::move(operations));
}

static Path pathValue(const String& token)
{
    Path path;
    if (token.startsWith("rect:"_s)) {
        auto v = numbers(token.substring(5), 4);
        path.addRoundedRect(FloatRoundedRect(FloatRect(v[0], v[1], v[2], v[3])));
    } else if (token.startsWith("poly:"_s)) {
        Vector<PathSegment> segments;
        for (auto part : StringView(token).substring(5).split(';')) {
            auto v = numbers(part.toString(), 2);
            FloatPoint point { static_cast<float>(v[0]), static_cast<float>(v[1]) };
            if (segments.isEmpty())
                segments.append(PathMoveTo { point });
            else
                segments.append(PathLineTo { point });
        }
        if (segments.size() < 2)
            return path;
        segments.constructAndAppend(PathCloseSubpath { });
        return Path(WTF::move(segments));
    }
    return path;
}

static EventRegion eventRegionValue(const String& token)
{
    Region region;
    for (auto part : StringView(token).split(';')) {
        auto v = numbers(part.toString(), 4);
        region.unite(Region(IntRect(v[0], v[1], v[2], v[3])));
    }
    return EventRegion(WTF::move(region)
#if ENABLE(TOUCH_ACTION_REGIONS)
        , { }
#endif
#if ENABLE(WHEEL_EVENT_REGIONS)
        , { }, { }
#endif
#if ENABLE(TOUCH_EVENT_REGIONS)
        , { }
#endif
#if ENABLE(EDITABLE_REGION)
        , std::nullopt
#endif
#if ENABLE(INTERACTION_REGIONS_IN_EVENT_REGION)
        , { }
#endif
    );
}

template<typename Enum> static bool enumValue(const String& token, Enum& result, uint64_t count)
{
    // Out-of-range values are encoded as they are, so the decoder's rejection of them is testable (count 0).
    auto raw = integer(token, std::numeric_limits<uint64_t>::max());
    if (raw == std::numeric_limits<uint64_t>::max())
        return false;
    UNUSED_PARAM(count);
    result = static_cast<Enum>(raw);
    return true;
}

struct FieldBit {
    ASCIILiteral name;
    LayerChange bit;
};

static constexpr FieldBit fieldBits[] = {
    { "name"_s, LayerChange::NameChanged },
    { "transform"_s, LayerChange::TransformChanged },
    { "sublayertransform"_s, LayerChange::SublayerTransformChanged },
    { "shaperoundedrect"_s, LayerChange::ShapeRoundedRectChanged },
    { "children"_s, LayerChange::ChildrenChanged },
    { "animations"_s, LayerChange::AnimationsChanged },
    { "position"_s, LayerChange::PositionChanged },
    { "anchor"_s, LayerChange::AnchorPointChanged },
    { "bounds"_s, LayerChange::BoundsChanged },
    { "contentsrect"_s, LayerChange::ContentsRectChanged },
    { "backing"_s, LayerChange::BackingStoreChanged },
    { "filters"_s, LayerChange::FiltersChanged },
    { "shapepath"_s, LayerChange::ShapePathChanged },
    { "mask"_s, LayerChange::MaskLayerChanged },
    { "cloned"_s, LayerChange::ClonedContentsChanged },
    { "timeoffset"_s, LayerChange::TimeOffsetChanged },
    { "speed"_s, LayerChange::SpeedChanged },
    { "contentsscale"_s, LayerChange::ContentsScaleChanged },
    { "cornerradius"_s, LayerChange::CornerRadiusChanged },
    { "borderwidth"_s, LayerChange::BorderWidthChanged },
    { "opacity"_s, LayerChange::OpacityChanged },
    { "bg"_s, LayerChange::BackgroundColorChanged },
    { "bordercolor"_s, LayerChange::BorderColorChanged },
    { "customappearance"_s, LayerChange::CustomAppearanceChanged },
    { "minfilter"_s, LayerChange::MinificationFilterChanged },
    { "magfilter"_s, LayerChange::MagnificationFilterChanged },
    { "blend"_s, LayerChange::BlendModeChanged },
    { "windrule"_s, LayerChange::WindRuleChanged },
    { "videogravity"_s, LayerChange::VideoGravityChanged },
    { "antialias"_s, LayerChange::AntialiasesEdgesChanged },
    { "hidden"_s, LayerChange::HiddenChanged },
    { "attached"_s, LayerChange::BackingStoreAttachmentChanged },
    { "flipped"_s, LayerChange::GeometryFlippedChanged },
    { "doublesided"_s, LayerChange::DoubleSidedChanged },
    { "masks"_s, LayerChange::MasksToBoundsChanged },
    { "contentshidden"_s, LayerChange::ContentsHiddenChanged },
    { "interaction"_s, LayerChange::UserInteractionEnabledChanged },
    { "backdroproot"_s, LayerChange::BackdropRootChanged },
    { "backdroprootopaque"_s, LayerChange::BackdropRootIsOpaqueChanged },
    { "tonemapping"_s, LayerChange::TonemappingEnabledChanged },
    { "eventregion"_s, LayerChange::EventRegionChanged },
#if ENABLE(SCROLLING_THREAD)
    { "scrollingnode"_s, LayerChange::ScrollingNodeIDChanged },
#endif
#if HAVE(CORE_ANIMATION_SEPARATED_LAYERS)
    { "separated"_s, LayerChange::SeparatedChanged },
#if HAVE(CORE_ANIMATION_SEPARATED_PORTALS)
    { "separatedportal"_s, LayerChange::SeparatedPortalChanged },
    { "descendentofseparatedportal"_s, LayerChange::DescendentOfSeparatedPortalChanged },
#endif
#endif
#if ENABLE(INTERACTION_REGIONS_IN_EVENT_REGION)
    { "visiblerect"_s, LayerChange::VisibleRectChanged },
#endif
#if HAVE(CORE_MATERIAL)
    { "visualeffect"_s, LayerChange::AppleVisualEffectChanged },
#endif
    { "shadowpath"_s, LayerChange::ShadowPathChanged },
    { "displayonlyimage"_s, LayerChange::DisplayOnlyImageChanged },
    { "hidesfromcapture"_s, LayerChange::HidesFromScreenCaptureChanged },
#if ENABLE(THREADED_ANIMATIONS)
    { "animationextent"_s, LayerChange::AnimationExtentChanged },
#endif
};

static std::optional<LayerChange> bitForField(const String& key)
{
    for (auto& entry : fieldBits) {
        if (key == entry.name)
            return entry.bit;
    }
    return std::nullopt;
}

static bool booleanValue(const String& value)
{
    return value != "0"_s;
}

// Sets one field and marks its bit. An empty value marks the bit and leaves the field at its default.
static bool applyField(LayerProperties& p, const Context& context, const Fields& line, const String& key, const String& value)
{
    auto bit = bitForField(key);
    if (!bit)
        return false;
    p.notePropertiesChanged(*bit);
    if (value.isEmpty())
        return true;
    auto v4 = [&] {
        return numbers(value, 4);
    };
    auto v3 = [&] {
        return numbers(value, 3);
    };
    auto f = [&] {
        return static_cast<float>(number(value));
    };
    if (key == "name"_s)
        p.name = percentDecoded(value);
    else if (key == "transform"_s)
        p.transform = transformValue(value);
    else if (key == "sublayertransform"_s)
        p.sublayerTransform = transformValue(value);
    else if (key == "shaperoundedrect"_s) {
        auto v = numbers(value, 12);
        CornerRadii radii { { static_cast<float>(v[4]), static_cast<float>(v[5]) }, { static_cast<float>(v[6]), static_cast<float>(v[7]) }, { static_cast<float>(v[8]), static_cast<float>(v[9]) }, { static_cast<float>(v[10]), static_cast<float>(v[11]) } };
        p.shapeRoundedRect = makeUnique<FloatRoundedRect>(FloatRect(v[0], v[1], v[2], v[3]), radii);
    } else if (key == "children"_s) {
        p.children.clear();
        for (auto part : StringView(value).split(',')) {
            if (auto id = ScrollingTransactionTesting::layerID(context.ids, part.toString()))
                p.children.append(*id);
        }
    } else if (key == "position"_s) {
        auto v = v3();
        p.position = { static_cast<float>(v[0]), static_cast<float>(v[1]), static_cast<float>(v[2]) };
    } else if (key == "anchor"_s) {
        auto v = numbers(value, 3, 0.5);
        p.anchorPoint = { static_cast<float>(v[0]), static_cast<float>(v[1]), static_cast<float>(v[2] == 0.5 ? 0 : v[2]) };
    } else if (key == "bounds"_s) {
        auto v = v4();
        p.bounds = { static_cast<float>(v[0]), static_cast<float>(v[1]), static_cast<float>(v[2]), static_cast<float>(v[3]) };
    } else if (key == "contentsrect"_s) {
        auto v = v4();
        p.contentsRect = { static_cast<float>(v[0]), static_cast<float>(v[1]), static_cast<float>(v[2]), static_cast<float>(v[3]) };
    } else if (key == "backing"_s) {
        std::optional<ImageBufferBackendHandle> handle;
        std::optional<ImageBufferSetIdentifier> bufferSet;
        if (value.startsWith("surface:"_s))
            handle = surfaceHandle(context, StringView(value).substring(8));
        else if (value.startsWith("set:"_s))
            bufferSet = ObjectIdentifier<ImageBufferSetIdentifierType>(std::max<uint64_t>(1, integer(StringView(value).substring(4))));
        std::optional<IntRect> painted;
        if (has(line, "bspainted"_s)) {
            auto v = numbers(get(line, "bspainted"_s), 4);
            painted = IntRect(v[0], v[1], v[2], v[3]);
        }
        auto type = get(line, "bstype"_s, "iosurface"_s) == "bitmap"_s ? RemoteLayerBackingStore::Type::Bitmap : RemoteLayerBackingStore::Type::IOSurface;
        p.backingStoreOrProperties.properties = RemoteLayerBackingStoreProperties::createForTesting(WTF::move(handle), bufferSet, painted, get(line, "bsopaque"_s, "0"_s) != "0"_s, type);
    } else if (key == "filters"_s)
        p.filters = filtersValue(value);
    else if (key == "shapepath"_s)
        p.shapePath = pathValue(value);
    else if (key == "shadowpath"_s)
        p.shadowPath = pathValue(value);
    else if (key == "mask"_s)
        p.maskLayerID = markableLayerID(context, value);
    else if (key == "cloned"_s)
        p.clonedLayerID = markableLayerID(context, value);
    else if (key == "timeoffset"_s)
        p.timeOffset = number(value);
    else if (key == "speed"_s)
        p.speed = f();
    else if (key == "contentsscale"_s)
        p.contentsScale = f();
    else if (key == "cornerradius"_s)
        p.cornerRadius = f();
    else if (key == "borderwidth"_s)
        p.borderWidth = f();
    else if (key == "opacity"_s)
        p.opacity = f();
    else if (key == "bg"_s)
        p.backgroundColor = colorValue(value);
    else if (key == "bordercolor"_s)
        p.borderColor = colorValue(value);
    else if (key == "customappearance"_s)
        enumValue(value, p.customAppearance, 0);
    else if (key == "minfilter"_s)
        enumValue(value, p.minificationFilter, 0);
    else if (key == "magfilter"_s)
        enumValue(value, p.magnificationFilter, 0);
    else if (key == "blend"_s)
        enumValue(value, p.blendMode, 0);
    else if (key == "windrule"_s)
        p.windRule = value == "evenodd"_s ? WindRule::EvenOdd : WindRule::NonZero;
    else if (key == "videogravity"_s)
        enumValue(value, p.videoGravity, 0);
    else if (key == "antialias"_s)
        p.antialiasesEdges = booleanValue(value);
    else if (key == "hidden"_s)
        p.hidden = booleanValue(value);
    else if (key == "attached"_s)
        p.backingStoreAttached = booleanValue(value);
    else if (key == "flipped"_s)
        p.geometryFlipped = booleanValue(value);
    else if (key == "doublesided"_s)
        p.doubleSided = booleanValue(value);
    else if (key == "masks"_s)
        p.masksToBounds = booleanValue(value);
    else if (key == "contentshidden"_s)
        p.contentsHidden = booleanValue(value);
    else if (key == "interaction"_s)
        p.userInteractionEnabled = booleanValue(value);
    else if (key == "backdroproot"_s)
        p.backdropRoot = booleanValue(value);
    else if (key == "backdroprootopaque"_s)
        p.backdropRootIsOpaque = booleanValue(value);
    else if (key == "tonemapping"_s)
        p.tonemappingEnabled = booleanValue(value);
    else if (key == "eventregion"_s)
        p.eventRegion = eventRegionValue(value);
#if ENABLE(SCROLLING_THREAD)
    else if (key == "scrollingnode"_s) {
        auto raw = integer(value);
        if (raw)
            p.scrollingNodeID = ScrollingNodeID { ObjectIdentifier<ScrollingNodeIDType>(raw), context.ids.ownProcess };
    }
#endif
#if HAVE(CORE_ANIMATION_SEPARATED_LAYERS)
    else if (key == "separated"_s)
        p.isSeparated = booleanValue(value);
#if HAVE(CORE_ANIMATION_SEPARATED_PORTALS)
    else if (key == "separatedportal"_s)
        p.isSeparatedPortal = booleanValue(value);
    else if (key == "descendentofseparatedportal"_s)
        p.isDescendentOfSeparatedPortal = booleanValue(value);
#endif
#endif
#if ENABLE(INTERACTION_REGIONS_IN_EVENT_REGION)
    else if (key == "visiblerect"_s) {
        auto v = v4();
        p.visibleRect = { static_cast<float>(v[0]), static_cast<float>(v[1]), static_cast<float>(v[2]), static_cast<float>(v[3]) };
    }
#endif
    else if (key == "displayonlyimage"_s) {
        if (auto raw = integer(value)) {
            if (auto uuid = WTF::UUID::parse(makeString("00000000-0000-4000-8000-"_s, hex(raw & 0xffffffffffffULL, 12))))
                p.displayOnlyImage = RemoteSnapshotIdentifier { *uuid, context.ids.ownProcess };
        }
    } else if (key == "hidesfromcapture"_s)
        p.hidesFromScreenCapture = booleanValue(value);
#if ENABLE(THREADED_ANIMATIONS)
    else if (key == "animationextent"_s) {
        auto v = v4();
        p.animationExtent = FloatRect(v[0], v[1], v[2], v[3]);
    }
#endif
    return true;
}

static PlatformCAAnimationRemote::Properties animationProperties(const Fields& a)
{
    PlatformCAAnimationRemote::Properties p;
    auto type = get(a, "type"_s, "basic"_s);
    p.animationType = type == "keyframe"_s ? PlatformCAAnimation::AnimationType::Keyframe : type == "spring"_s ? PlatformCAAnimation::AnimationType::Spring : type == "group"_s ? PlatformCAAnimation::AnimationType::Group : PlatformCAAnimation::AnimationType::Basic;
    p.keyPath = get(a, "keypath"_s, "opacity"_s);
    p.beginTime = number(get(a, "begin"_s));
    p.duration = number(get(a, "dur"_s, "1"_s));
    p.timeOffset = number(get(a, "offset"_s));
    p.repeatCount = number(get(a, "repeat"_s, "1"_s));
    p.speed = number(get(a, "speed"_s, "1"_s));
    auto fill = get(a, "fill"_s);
    p.fillMode = fill == "fwd"_s ? PlatformCAAnimation::FillModeType::Forwards : fill == "back"_s ? PlatformCAAnimation::FillModeType::Backwards : fill == "both"_s ? PlatformCAAnimation::FillModeType::Both : PlatformCAAnimation::FillModeType::NoFillMode;
    if (has(a, "vf"_s))
        enumValue(get(a, "vf"_s), p.valueFunction, 0);
    auto timing = [](const String& t) -> RefPtr<TimingFunction> {
        if (t == "linear"_s)
            return LinearTimingFunction::create();
        if (t == "ease"_s)
            return CubicBezierTimingFunction::create(CubicBezierTimingFunction::TimingFunctionPreset::Ease);
        if (t == "easein"_s)
            return CubicBezierTimingFunction::create(CubicBezierTimingFunction::TimingFunctionPreset::EaseIn);
        if (t == "easeout"_s)
            return CubicBezierTimingFunction::create(CubicBezierTimingFunction::TimingFunctionPreset::EaseOut);
        if (t == "easeinout"_s)
            return CubicBezierTimingFunction::create(CubicBezierTimingFunction::TimingFunctionPreset::EaseInOut);
        if (t.startsWith("cubic:"_s)) {
            auto v = numbers(t.substring(6), 4);
            return CubicBezierTimingFunction::create(v[0], v[1], v[2], v[3]);
        }
        if (t.startsWith("steps:"_s))
            return StepsTimingFunction::create(static_cast<int>(integer(StringView(t).substring(6), 1)), std::nullopt);
        return nullptr;
    };
    p.timingFunction = timing(get(a, "timing"_s));
    p.autoReverses = get(a, "autoreverses"_s, "0"_s) != "0"_s;
    p.removedOnCompletion = get(a, "removed"_s, "1"_s) != "0"_s;
    p.additive = get(a, "additive"_s, "0"_s) != "0"_s;
    p.reverseTimingFunctions = get(a, "reverse"_s, "0"_s) != "0"_s;
    p.hasExplicitBeginTime = get(a, "explicit"_s, "0"_s) != "0"_s;
    for (auto part : StringView(get(a, "values"_s)).split(';')) {
        if (part.isEmpty())
            continue;
        auto body = part.substring(1).toString();
        switch (part[0]) {
        case 'f':
            p.keyValues.append(static_cast<float>(number(body)));
            break;
        case 'c':
            p.keyValues.append(colorValue(body));
            break;
        case 'p': {
            auto v = numbers(body, 3);
            p.keyValues.append(FloatPoint3D(v[0], v[1], v[2]));
            break;
        }
        case 'm':
            p.keyValues.append(*transformValue(body));
            break;
        case 'b':
            if (auto operation = filterOperation(body))
                p.keyValues.append(operation.releaseNonNull());
            break;
        default:
            break;
        }
    }
    for (auto part : StringView(get(a, "times"_s)).split(','))
        p.keyTimes.append(number(part));
    for (auto part : StringView(get(a, "timings"_s)).split(';')) {
        if (auto function = timing(part.toString()))
            p.timingFunctions.append(function.releaseNonNull());
    }
    return p;
}

static std::optional<PlatformCALayer::LayerType> layerType(const String& type)
{
    using L = PlatformCALayer::LayerType;
    if (type == "layer"_s)
        return L::LayerTypeLayer;
    if (type == "web"_s)
        return L::LayerTypeWebLayer;
    if (type == "simple"_s)
        return L::LayerTypeSimpleLayer;
    if (type == "transform"_s)
        return L::LayerTypeTransformLayer;
    if (type == "tiledbacking"_s)
        return L::LayerTypeTiledBackingLayer;
    if (type == "pagetiledbacking"_s)
        return L::LayerTypePageTiledBackingLayer;
    if (type == "tile"_s)
        return L::LayerTypeTiledBackingTileLayer;
    if (type == "root"_s)
        return L::LayerTypeRootLayer;
    if (type == "avplayer"_s)
        return L::LayerTypeAVPlayerLayer;
    if (type == "contentsprovided"_s)
        return L::LayerTypeContentsProvidedLayer;
    if (type == "backdrop"_s)
        return L::LayerTypeBackdropLayer;
#if HAVE(CORE_MATERIAL)
    if (type == "material"_s)
        return L::LayerTypeMaterialLayer;
#endif
#if HAVE(MATERIAL_HOSTING)
    if (type == "materialhosting"_s)
        return L::LayerTypeMaterialHostingLayer;
#endif
    if (type == "shape"_s)
        return L::LayerTypeShapeLayer;
    if (type == "scrollcontainer"_s)
        return L::LayerTypeScrollContainerLayer;
#if HAVE(CORE_ANIMATION_SEPARATED_LAYERS)
    if (type == "separatedimage"_s)
        return L::LayerTypeSeparatedImageLayer;
#endif
    if (type == "custom"_s)
        return L::LayerTypeCustom;
    if (type == "host"_s)
        return L::LayerTypeHost;
    return std::nullopt;
}

static std::optional<MainFrameData> mainFrameData(const Context& context, const Fields& m)
{
    MainFrameData data;
    data.pageScaleFactor = number(get(m, "scale"_s, "1"_s));
    data.minimumScaleFactor = number(get(m, "minscale"_s, "1"_s));
    data.maximumScaleFactor = number(get(m, "maxscale"_s, "1"_s));
    data.initialScaleFactor = number(get(m, "initialscale"_s, "1"_s));
    data.themeColor = colorValue(get(m, "theme"_s));
    data.pageExtendedBackgroundColor = colorValue(get(m, "extendedbg"_s));
    data.sampledPageTopColor = colorValue(get(m, "topcolor"_s));
    data.isInStableState = get(m, "stable"_s, "1"_s) != "0"_s;
    data.activityStateChangeID = ActivityStateChangeAsynchronous;
#if PLATFORM(MAC)
    data.pageScalingLayerID = markableLayerID(context, get(m, "pagescaling"_s));
    data.scrolledContentsLayerID = markableLayerID(context, get(m, "scrolled"_s));
    data.mainFrameClipLayerID = markableLayerID(context, get(m, "clip"_s));
#else
    UNUSED_PARAM(context);
#endif
    return data;
}

} // namespace LayerTreeCommitTesting
} // namespace WebKit
#endif // ENABLE(UI_SIDE_COMPOSITING)

@implementation WKWebView (WKTesting)

- (_WKRectEdge)_fixedContainerEdges
{
    // FIXME: Remove once it's no longer required to maintain binary compatibility with internal clients.
    _WKRectEdge edges = _WKRectEdgeNone;
    if (_fixedContainerEdges.hasFixedEdge(WebCore::BoxSide::Bottom))
        edges |= _WKRectEdgeBottom;
    if (_fixedContainerEdges.hasFixedEdge(WebCore::BoxSide::Left))
        edges |= _WKRectEdgeLeft;
    if (_fixedContainerEdges.hasFixedEdge(WebCore::BoxSide::Right))
        edges |= _WKRectEdgeRight;
    if (_fixedContainerEdges.hasFixedEdge(WebCore::BoxSide::Top))
        edges |= _WKRectEdgeTop;
    return edges;
}

- (WebCore::CocoaColor *)_sampledBottomFixedPositionContentColor
{
    return sampledFixedPositionContentColor(_fixedContainerEdges, WebCore::BoxSide::Bottom);
}

- (WebCore::CocoaColor *)_sampledLeftFixedPositionContentColor
{
    return sampledFixedPositionContentColor(_fixedContainerEdges, WebCore::BoxSide::Left);
}

- (WebCore::CocoaColor *)_sampledRightFixedPositionContentColor
{
    return sampledFixedPositionContentColor(_fixedContainerEdges, WebCore::BoxSide::Right);
}

- (NSString *)_caLayerTreeAsTextForLayerWithID:(unsigned long long)layerID
{
    if (!layerID)
        return nil;
    RetainPtr layer = downcast<WebKit::RemoteLayerTreeDrawingAreaProxy>(protect(_page->drawingArea()))->layerWithIDForTesting({ ObjectIdentifier<WebCore::PlatformLayerIdentifierType>(layerID), _page->legacyMainFrameProcess().coreProcessIdentifier() });
    if (!layer)
        return nil;

    return [self _caLayerTreeAsTextForLayer:layer.get()];
}

- (NSString *)_caLayerTreeAsTextForLayer:(CALayer *)layer
{
    return [self _caLayerTreeAsTextForLayer:layer options:_WKCALayerTreeAsTextOptionsNone];
}

- (NSString *)_caLayerTreeAsTextForLayer:(CALayer *)layer options:(_WKCALayerTreeAsTextOptions)options
{
    TextStream ts(TextStream::LineMode::MultipleLine);

    {
        TextStream::GroupScope scope(ts);
        ts << "CALayer tree root "_s;
        if (shouldDumpLayer(layer, options))
            dumpCALayer(ts, layer, true, options);
        else
            dumpSublayers(ts, layer, options);
    }

    return ts.release().createNSString().autorelease();
}

- (NSString *)_caLayerTreeAsText
{
    return [self _caLayerTreeAsTextWithOptions:_WKCALayerTreeAsTextOptionsNone];
}

- (NSString *)_caLayerTreeAsTextWithOptions:(_WKCALayerTreeAsTextOptions)options
{
#if PLATFORM(IOS_FAMILY)
    return [self _caLayerTreeAsTextForLayer:[_contentView layer] options:options];
#else
    return [self _caLayerTreeAsTextForLayer:retainPtr(self.layer).get() options:options];
#endif
}

static bool shouldDumpLayer(CALayer *layer, _WKCALayerTreeAsTextOptions options)
{
    return !(options & _WKCALayerTreeAsTextOptionsRemoteLayersOnly) || WebKit::RemoteLayerTreeNode::forCALayer(layer);
}

static void collectSublayersToDump(CALayer *layer, _WKCALayerTreeAsTextOptions options, Vector<RetainPtr<CALayer>>& sublayers)
{
    for (CALayer *sublayer in layer.sublayers) {
        if (shouldDumpLayer(sublayer, options))
            sublayers.append(sublayer);
        else
            collectSublayersToDump(sublayer, options, sublayers);
    }
}

static void dumpSublayers(TextStream& ts, CALayer *layer, _WKCALayerTreeAsTextOptions options)
{
    const auto sublayers = [&] {
        Vector<RetainPtr<CALayer>> sublayers;
        collectSublayersToDump(layer, options, sublayers);
        return sublayers;
    }();
    if (sublayers.isEmpty())
        return;

    TextStream::GroupScope scope(ts);
    ts << "sublayers"_s;
    for (auto& sublayer : sublayers) {
        TextStream::GroupScope scope(ts);
        dumpCALayer(ts, sublayer.get(), true, options);
    }
}

// A hosting layer can be wrapped in layers that are skipped when only dumping remote layers, like for video.
static std::optional<uint32_t> hostedContextID(CALayer *layer, _WKCALayerTreeAsTextOptions options)
{
    if ([layer isKindOfClass:CALayerHost.class])
        return checked_objc_cast<CALayerHost>(layer).contextId;

    if (!(options & _WKCALayerTreeAsTextOptionsRemoteLayersOnly))
        return std::nullopt;

    for (CALayer *sublayer in layer.sublayers) {
        if (shouldDumpLayer(sublayer, options))
            continue;
        if (auto contextID = hostedContextID(sublayer, options))
            return contextID;
    }
    return std::nullopt;
}

static String contentsDescription(id contents)
{
    // Identities are only meant to compare dumps from the same run.
    return makeString(String(NSStringFromClass([contents class])), ' ', hex(reinterpret_cast<uintptr_t>((__bridge void*)contents)));
}

static String transformToString(const CATransform3D& transform)
{
    return makeString('[', transform.m11, ' ', transform.m12, ' ', transform.m13, ' ', transform.m14, "] ["_s,
        transform.m21, ' ', transform.m22, ' ', transform.m23, ' ', transform.m24, "] ["_s,
        transform.m31, ' ', transform.m32, ' ', transform.m33, ' ', transform.m34, "] ["_s,
        transform.m41, ' ', transform.m42, ' ', transform.m43, ' ', transform.m44, ']');
}

static void dumpAnimation(TextStream& ts, const String& key, CAAnimation *animation)
{
    TextStream::GroupScope scope(ts);
    ts << "animation detail "_s << key;
    ts.dumpProperty("class"_s, String(NSStringFromClass([animation class])));
    ts.dumpProperty("begin"_s, makeString(animation.beginTime));
    ts.dumpProperty("offset"_s, makeString(animation.timeOffset));
    ts.dumpProperty("repeat"_s, makeString(animation.repeatCount));
    ts.dumpProperty("speed"_s, makeString(animation.speed));
    ts.dumpProperty("fill"_s, String(animation.fillMode));
    ts.dumpProperty("autoreverses"_s, animation.autoreverses);
    ts.dumpProperty("removed on completion"_s, animation.removedOnCompletion);
    ts.dumpProperty("timing"_s, animation.timingFunction ? String([animation.timingFunction description]) : String("none"_s));
    if (RetainPtr property = dynamic_objc_cast<CAPropertyAnimation>(animation)) {
        ts.dumpProperty("key path"_s, String([property keyPath]));
        ts.dumpProperty("additive"_s, [property isAdditive]);
        ts.dumpProperty("value function"_s, [property valueFunction] ? String([[property valueFunction] name]) : String("none"_s));
    }
    if (RetainPtr basic = dynamic_objc_cast<CABasicAnimation>(animation)) {
        ts.dumpProperty("from"_s, String([[basic fromValue] description]));
        ts.dumpProperty("to"_s, String([[basic toValue] description]));
    }
    if (RetainPtr keyframe = dynamic_objc_cast<CAKeyframeAnimation>(animation)) {
        ts.dumpProperty("values"_s, String([[keyframe values] description]));
        ts.dumpProperty("key times"_s, String([[keyframe keyTimes] description]));
        ts.dumpProperty("timing functions"_s, String([[keyframe timingFunctions] description]));
    }
    if (RetainPtr group = dynamic_objc_cast<CAAnimationGroup>(animation)) {
        for (CAAnimation *child in [group animations])
            dumpAnimation(ts, "child"_s, child);
    }
}

static void dumpCALayer(TextStream& ts, CALayer *layer, bool traverse, _WKCALayerTreeAsTextOptions options = _WKCALayerTreeAsTextOptionsNone)
{
    auto rectToString = [] (auto rect) {
        return makeString("[x: "_s, rect.origin.x, " y: "_s, rect.origin.y, " width: "_s, rect.size.width, " height: "_s, rect.size.height, ']');
    };

    auto pointToString = [] (auto point) {
        return makeString("[x: "_s, point.x, " y: "_s, point.y, ']');
    };

#if ENABLE(INTERACTION_REGIONS_IN_EVENT_REGION)
    NSNumber *interactionRegionLayerType = [layer valueForKey:@"WKInteractionRegionType"];
    if (interactionRegionLayerType) {
        traverse = false;

        ts.dumpProperty("type"_s, interactionRegionLayerType);

        if (layer.mask) {
            TextStream::GroupScope scope(ts);
            ts << "mask"_s;
            ts.dumpProperty("frame"_s, rectToString(layer.mask.frame));
        }
    }
#endif

    ts.dumpProperty("layer bounds"_s, rectToString(layer.bounds));

    if (layer.position.x || layer.position.y)
        ts.dumpProperty("layer position"_s, pointToString(layer.position));

    if (layer.zPosition)
        ts.dumpProperty("layer zPosition"_s, makeString(layer.zPosition));

    if (layer.anchorPoint.x != 0.5 || layer.anchorPoint.y != 0.5)
        ts.dumpProperty("layer anchorPoint"_s, pointToString(layer.anchorPoint));

    if (layer.anchorPointZ)
        ts.dumpProperty("layer anchorPointZ"_s, makeString(layer.anchorPointZ));

#if HAVE(CORE_ANIMATION_SEPARATED_LAYERS)
    if (layer.separated)
        ts.dumpProperty("separated"_s, true);
#endif

    if (layer.opacity != 1.0)
        ts.dumpProperty("layer opacity"_s, makeString(layer.opacity));

    if (layer.backgroundColor)
        ts.dumpProperty("layer background color"_s, WebCore::Color::createAndPreserveColorSpace(RetainPtr { layer.backgroundColor }.get()));

    if (layer.cornerRadius != 0.0)
        ts.dumpProperty("layer cornerRadius"_s, makeString(layer.cornerRadius));

    constexpr CACornerMask allCorners = kCALayerMinXMinYCorner | kCALayerMaxXMinYCorner | kCALayerMinXMaxYCorner | kCALayerMaxXMaxYCorner;
    if (layer.maskedCorners != allCorners)
        ts.dumpProperty("layer masked corners"_s, makeString(layer.maskedCorners));

    if (options & _WKCALayerTreeAsTextOptionsIncludeLayerIdentifiers) {
        if (auto layerID = WebKit::RemoteLayerTreeNode::layerID(layer))
            ts.dumpProperty("layer identifier"_s, makeString(layerID->object().toUInt64(), '-', layerID->processIdentifier().toUInt64()));
    }

    if (options & _WKCALayerTreeAsTextOptionsIncludeLayerClasses)
        ts.dumpProperty("layer class"_s, String(NSStringFromClass(layer.class)));

    if ((options & _WKCALayerTreeAsTextOptionsIncludeNames) && layer.name.length)
        ts.dumpProperty("layer name"_s, String(layer.name));

    if (options & _WKCALayerTreeAsTextOptionsIncludeTransforms) {
        if (!CATransform3DIsIdentity(layer.transform))
            ts.dumpProperty("layer transform"_s, transformToString(layer.transform));
        if (!CATransform3DIsIdentity(layer.sublayerTransform))
            ts.dumpProperty("layer sublayer transform"_s, transformToString(layer.sublayerTransform));
    }

    if (options & _WKCALayerTreeAsTextOptionsIncludeVisibility) {
        if (layer.hidden)
            ts.dumpProperty("layer hidden"_s, true);
        if (layer.masksToBounds)
            ts.dumpProperty("layer masks to bounds"_s, true);
        if (layer.geometryFlipped)
            ts.dumpProperty("layer geometry flipped"_s, true);
        if (!layer.doubleSided)
            ts.dumpProperty("layer double sided"_s, false);
    }

    if (options & _WKCALayerTreeAsTextOptionsIncludeContents) {
        if (RetainPtr<id> contents = layer.contents) {
            ts.dumpProperty("layer contents"_s, contentsDescription(contents.get()));
            if (!CGRectEqualToRect(layer.contentsRect, CGRectMake(0, 0, 1, 1)))
                ts.dumpProperty("layer contents rect"_s, rectToString(layer.contentsRect));
            if (layer.contentsScale != 1)
                ts.dumpProperty("layer contents scale"_s, makeString(layer.contentsScale));
        }
        if (auto contextID = hostedContextID(layer, options))
            ts.dumpProperty("layer hosted context"_s, *contextID);
    }

    if (options & _WKCALayerTreeAsTextOptionsIncludeAnimations) {
        RetainPtr keys = [layer.animationKeys sortedArrayUsingSelector:@selector(compare:)];
        // FIXME: Remove the suppression once https://github.com/llvm/llvm-project/pull/230818 is deployed (rdar://189710680).
        for (SUPPRESS_UNRETAINED_LOCAL NSString *key in keys.get()) {
            RetainPtr animation = [layer animationForKey:key];
            TextStream::GroupScope scope(ts);
            ts << "animation "_s << String(key);
            ts.dumpProperty("class"_s, String(NSStringFromClass([animation class])));
            if (RetainPtr propertyAnimation = dynamic_objc_cast<CAPropertyAnimation>(animation.get()))
                ts.dumpProperty("key path"_s, String([propertyAnimation keyPath]));
            ts.dumpProperty("duration"_s, makeString([animation duration]));
        }
    }


    if (options & _WKCALayerTreeAsTextOptionsIncludeApplierState) {
        auto colorToString = [](CGColorRef color) {
            return color ? WebCore::Color::createAndPreserveColorSpace(color) : WebCore::Color { };
        };
        if (layer.borderWidth)
            ts.dumpProperty("layer borderWidth"_s, makeString(layer.borderWidth));
        if (layer.borderColor)
            ts.dumpProperty("layer borderColor"_s, colorToString(layer.borderColor));
        if (!CGRectEqualToRect(layer.contentsCenter, CGRectMake(0, 0, 1, 1)))
            ts.dumpProperty("layer contentsCenter"_s, rectToString(layer.contentsCenter));
        ts.dumpProperty("layer minificationFilter"_s, String(layer.minificationFilter));
        ts.dumpProperty("layer magnificationFilter"_s, String(layer.magnificationFilter));
        if (layer.compositingFilter)
            ts.dumpProperty("layer compositingFilter"_s, String([layer.compositingFilter description]));
        auto dumpFilters = [&](ASCIILiteral name, NSArray *filters) {
            if (!filters.count)
                return;
            TextStream::GroupScope scope(ts);
            ts << name;
            for (id filter in filters) {
                TextStream::GroupScope filterScope(ts);
                ts << "filter "_s << String(NSStringFromClass([filter class]));
                @try {
                    if ([filter respondsToSelector:@selector(name)])
                        ts.dumpProperty("name"_s, String([filter name]));
                    if ([filter respondsToSelector:@selector(inputKeys)]) {
                        RetainPtr sortedKeys = [[filter inputKeys] sortedArrayUsingSelector:@selector(compare:)];
                        for (NSString *key in sortedKeys.get())
                            ts.dumpProperty(String(key), String([[filter valueForKey:key] description]));
                    }
                } @catch (NSException *) {
                    ts.dumpProperty("unreadable"_s, true);
                }
            }
        };
        dumpFilters("layer filters"_s, layer.filters);
        dumpFilters("layer backgroundFilters"_s, layer.backgroundFilters);
        if (layer.shadowOpacity) {
            ts.dumpProperty("layer shadowOpacity"_s, makeString(layer.shadowOpacity));
            ts.dumpProperty("layer shadowRadius"_s, makeString(layer.shadowRadius));
            ts.dumpProperty("layer shadowOffset"_s, makeString(layer.shadowOffset.width, ',', layer.shadowOffset.height));
            ts.dumpProperty("layer shadowColor"_s, colorToString(layer.shadowColor));
        }
        if (layer.shadowPath)
            ts.dumpProperty("layer shadowPath"_s, rectToString(CGPathGetBoundingBox(layer.shadowPath)));
        if (layer.mask) {
            if (auto maskID = WebKit::RemoteLayerTreeNode::layerID(layer.mask))
                ts.dumpProperty("layer mask"_s, makeString(maskID->object().toUInt64(), '-', maskID->processIdentifier().toUInt64()));
            else
                ts.dumpProperty("layer mask"_s, String(NSStringFromClass([layer.mask class])));
        }
        ts.dumpProperty("layer allowsEdgeAntialiasing"_s, layer.allowsEdgeAntialiasing);
        ts.dumpProperty("layer edgeAntialiasingMask"_s, makeString(layer.edgeAntialiasingMask));
        ts.dumpProperty("layer opaque"_s, layer.opaque);
        ts.dumpProperty("layer contentsGravity"_s, String(layer.contentsGravity));
        ts.dumpProperty("layer speed"_s, makeString(layer.speed));
        ts.dumpProperty("layer timeOffset"_s, makeString(layer.timeOffset));
        ts.dumpProperty("layer sublayer count"_s, makeString(layer.sublayers.count));
        if (layer.contents) {
            ts.dumpProperty("layer contents class"_s, String(NSStringFromClass([layer.contents class])));
            ts.dumpProperty("layer contents scale"_s, makeString(layer.contentsScale));
            ts.dumpProperty("layer contents rect"_s, rectToString(layer.contentsRect));
        }
        if (RefPtr node = WebKit::RemoteLayerTreeNode::forCALayer(layer)) {
            TextStream::GroupScope scope(ts);
            ts << "event region"_s;
            ts << node->eventRegion();
        }
        RetainPtr keys = [layer.animationKeys sortedArrayUsingSelector:@selector(compare:)];
        // FIXME: Remove the suppression once https://github.com/llvm/llvm-project/pull/230818 is deployed (rdar://189710680).
        for (SUPPRESS_UNRETAINED_LOCAL NSString *key in keys.get())
            dumpAnimation(ts, String(key), [layer animationForKey:key]);
    }

    if (!traverse)
        return;

    dumpSublayers(ts, layer, options);
}

- (void)_addEventAttributionWithSourceID:(uint8_t)sourceID destinationURL:(NSURL *)destination sourceDescription:(NSString *)sourceDescription purchaser:(NSString *)purchaser reportEndpoint:(NSURL *)reportEndpoint optionalNonce:(NSString *)nonce applicationBundleID:(NSString *)bundleID ephemeral:(BOOL)ephemeral
{
    WebCore::PrivateClickMeasurement measurement(
        WebCore::PrivateClickMeasurement::SourceID(sourceID),
        WebCore::PCM::SourceSite(reportEndpoint),
        WebCore::PCM::AttributionDestinationSite(destination),
        bundleID,
        WallTime::now(),
        ephemeral ? WebCore::PCM::AttributionEphemeral::Yes : WebCore::PCM::AttributionEphemeral::No
    );
    if (nonce)
        measurement.setEphemeralSourceNonce({ nonce });

    _page->setPrivateClickMeasurement(WTF::move(measurement));
}

- (void)_setPageScale:(CGFloat)scale withOrigin:(CGPoint)origin
{
    _page->scalePage(scale, WebCore::roundedIntPoint(origin), [] { });
}

- (CGFloat)_pageScale
{
    return _page->pageScaleFactor();
}

- (CGFloat)_minMagnification
{
    return _page->minPageZoomFactor();
}

- (CGFloat)_maxMagnification
{
    return _page->maxPageZoomFactor();
}

- (void)_setContinuousSpellCheckingEnabledForTesting:(BOOL)enabled
{
#if PLATFORM(IOS_FAMILY)
    [_contentView setContinuousSpellCheckingEnabled:enabled];
#else
    _impl->setContinuousSpellCheckingEnabled(enabled);
#endif
}

- (void)_setGrammarCheckingEnabledForTesting:(BOOL)enabled
{
#if PLATFORM(IOS_FAMILY)
    [_contentView setGrammarCheckingEnabled:enabled];
#else
    _impl->setGrammarCheckingEnabled(enabled);
#endif
}

- (void)_setUseDarkAppearanceForTesting:(BOOL)useDarkAppearance
{
    _page->setUseDarkAppearanceForTesting(useDarkAppearance);
}

- (void)_setAppHighlightsVisibleForTesting:(BOOL)visible
{
#if ENABLE(APP_HIGHLIGHTS)
    _page->setAppHighlightsVisibility(visible ? WebCore::HighlightVisibility::Visible : WebCore::HighlightVisibility::Hidden);
#else
    UNUSED_PARAM(visible);
#endif
}

- (NSDictionary *)_contentsOfUserInterfaceItem:(NSString *)userInterfaceItem
{
    if ([userInterfaceItem isEqualToString:@"validationBubble"]) {
        RefPtr validationBubble = _page->validationBubble();
        String message = validationBubble ? validationBubble->message() : emptyString();
        double fontSize = validationBubble ? validationBubble->fontSize() : 0;
        auto anchorRect = validationBubble ? validationBubble->anchorRect() : WebCore::IntRect();
        return @{ userInterfaceItem: @{
            @"message": message.createNSString().get(),
            @"fontSize": @(fontSize),
            @"anchorRect": @{
                @"x": @(anchorRect.x()),
                @"y": @(anchorRect.y()),
                @"width": @(anchorRect.width()),
                @"height": @(anchorRect.height())
            }
        } };
    }

    if (RetainPtr contents = _page->contentsOfUserInterfaceItem(userInterfaceItem))
        return contents.autorelease();

#if PLATFORM(IOS_FAMILY)
    return [_contentView _contentsOfUserInterfaceItem:userInterfaceItem];
#else
    return nil;
#endif
}

- (void)_requestActiveNowPlayingSessionInfo:(void(^)(BOOL, BOOL, NSString*, double, double, NSInteger, NSUInteger))callback
{
    if (!_page) {
        callback(NO, NO, @"", std::numeric_limits<double>::quiet_NaN(), std::numeric_limits<double>::quiet_NaN(), 0, 0);
        return;
    }

    _page->requestActiveNowPlayingSessionInfo([handler = makeBlockPtr(callback)] (bool registeredAsNowPlayingApplication, WebCore::NowPlayingInfo&& nowPlayingInfo) {
        handler(nowPlayingInfo.allowsNowPlayingControlsVisibility, registeredAsNowPlayingApplication, nowPlayingInfo.metadata.title.createNSString().get(), nowPlayingInfo.duration, nowPlayingInfo.currentTime, nowPlayingInfo.uniqueIdentifier ? nowPlayingInfo.uniqueIdentifier->toUInt64() : 0, nowPlayingInfo.updateTime);
    });
}

- (void)_setNowPlayingMetadataObserver:(void(^)(_WKNowPlayingMetadata *))observer
{
    RefPtr page = _page;
    if (!page)
        return;

    if (!observer) {
        page->setNowPlayingMetadataObserverForTesting(nullptr);
        return;
    }

    auto nowPlayingMetadataObserver = WebCore::NowPlayingMetadataObserver::create([observer = makeBlockPtr(observer)](auto& metadata) {
        RetainPtr nowPlayingMetadata = adoptNS([[_WKNowPlayingMetadata alloc] init]);
        [nowPlayingMetadata setTitle:metadata.title.createNSString().get()];
        [nowPlayingMetadata setArtist:metadata.artist.createNSString().get()];
        [nowPlayingMetadata setAlbum:metadata.album.createNSString().get()];
        [nowPlayingMetadata setSourceApplicationIdentifier:metadata.sourceApplicationIdentifier.createNSString().get()];
        observer(nowPlayingMetadata.get());
    });

    page->setNowPlayingMetadataObserverForTesting(WTF::move(nowPlayingMetadataObserver));
}

- (BOOL)_scrollingUpdatesDisabledForTesting
{
    // For subclasses to override;
    return NO;
}

- (NSString *)_scrollingTreeAsText
{
    RefPtr coordinator = _page->scrollingCoordinatorProxy();
    if (!coordinator)
        return @"";

    return coordinator->scrollingTreeAsText().createNSString().autorelease();
}

- (NSString *)_scrollingTreeIncludingNodeIDsAsText
{
    RefPtr coordinator = _page->scrollingCoordinatorProxy();
    if (!coordinator)
        return @"";

    return coordinator->scrollingTreeIncludingNodeIDsAsText().createNSString().autorelease();
}

- (NSString *)_applyLayerTreeCommitBundleForTesting:(NSString *)description surfaces:(NSArray *)surfaces
{
#if ENABLE(UI_SIDE_COMPOSITING)
    using namespace WebKit::LayerTreeCommitTesting;
    using namespace WebKit;
    using namespace WebCore;

    RefPtr drawingArea = dynamicDowncast<WebKit::RemoteLayerTreeDrawingAreaProxy>(_page->drawingArea());
    if (!drawingArea)
        return @"error no remote layer tree drawing area\n";

    auto processes = drawingArea->processesForTesting();
    Context context { { processes[0]->coreProcessIdentifier(), processes.size() > 1 ? processes[1]->coreProcessIdentifier() : ObjectIdentifier<ProcessIdentifierType>(processes[0]->coreProcessIdentifier().toUInt64() + 1000000), drawingArea->remoteLayerTreeHost().layerIDsForTesting() }, { } };
    for (id surface in surfaces)
        context.surfaces.append((__bridge IOSurfaceRef)surface);

    StringBuilder answer;
    auto lines = parseLines(description);
    size_t index = 0;
    for (size_t cursor = 0; cursor < lines.size(); ++cursor) {
        auto& header = lines[cursor];
        if (header.verb == "refresh"_s) {
            drawingArea->didRefreshDisplay();
            answer.append("refresh\n"_s);
            continue;
        }
        if (header.verb == "state"_s) {
            answer.append(drawingArea->commitStateForTestingAsText());
            continue;
        }
        if (header.verb != "bundle"_s) {
            answer.append("error unexpected "_s, header.verb, '\n');
            continue;
        }

        // Collect the lines up to `end`.
        size_t end = cursor + 1;
        while (end < lines.size() && lines[end].verb != "end"_s)
            ++end;

        auto connectionName = get(header.fields, "conn"_s, "main"_s);
        size_t processIndex = connectionName.startsWith("remote"_s) ? 1 + integer(StringView(connectionName).substring(6)) : 0;
        if (processIndex >= processes.size()) {
            answer.append("bundle "_s, index++, " error no such connection\n"_s);
            cursor = end;
            continue;
        }
        Ref process = processes[processIndex];
        IPC::Connection& connection = process->connection();
        auto processID = process->coreProcessIdentifier();
        context.ids.ownProcess = processID;

        auto committed = drawingArea->committedLayerTreeTransactionIDForTesting(connection);
        auto transactionSpec = get(header.fields, "txid"_s, "auto"_s);
        TransactionID transactionID = committed ? committed->next() : TransactionID(TransactionIdentifier().next(), processID);
        if (transactionSpec == "same"_s && committed)
            transactionID = *committed;
        else if (transactionSpec == "zero"_s)
            transactionID = TransactionID(TransactionIdentifier(), processID);
        else if (transactionSpec.startsWith('+')) {
            for (uint64_t i = 0, count = integer(StringView(transactionSpec).substring(1)); i < count; ++i)
                transactionID = transactionID.next();
        }
        RemoteLayerTreeCommitBundle bundle {
            .transactions = { },
            .pageData = { },
            .mainFrameData = std::nullopt,
            .editorState = std::nullopt,
            .transactionID = transactionID,
            .webPageID = get(header.fields, "webpage"_s, "own"_s) == "other"_s ? ObjectIdentifier<PageIdentifierType>(_page->webPageIDInMainFrameProcess().toUInt64() + 1) : _page->webPageIDInMainFrameProcess(),
            .startTime = MonotonicTime::now(),
            .fixedContainerEdges = { }
        };
        bundle.pageData.renderTreeSize = integer(get(header.fields, "rendertreesize"_s));

        RemoteLayerTreeFullState fullState;
        HashMap<ImageBufferSetIdentifier, std::unique_ptr<BufferSetBackendHandle>> handles;

        // A frame's scrolling nodes are collected as the scrolling testing SPI describes them.
        struct Frame {
            WTF_DEPRECATED_MAKE_STRUCT_FAST_ALLOCATED(Frame);
            UniqueRef<RemoteLayerTreeTransaction> transaction { makeUniqueRef<RemoteLayerTreeTransaction>() };
            ScrollingTransactionTesting::TransactionSpec scrolling;
            Vector<RemoteLayerTreeTransaction::LayerCreationProperties> pendingCreated;
            Vector<PlatformLayerIdentifier> pendingDestroyed;
            Vector<PlatformLayerIdentifier> pendingUnreachable;
        };
        Vector<std::unique_ptr<Frame>> frames;
        std::optional<MainFrameData> mainFrame;
        String malform = get(header.fields, "malform"_s);

        for (size_t i = cursor + 1; i < end; ++i) {
            auto& line = lines[i];
            auto& f = line.fields;
            if (line.verb == "page"_s) {
                for (uint64_t count = integer(get(f, "callbacks"_s)); count; --count)
                    bundle.pageData.callbackIDs.append(IPC::AsyncReplyID::generate());
            } else if (line.verb == "mainframe"_s)
                mainFrame = mainFrameData(context, f);
            else if (line.verb == "handle"_s) {
                auto handle = makeUnique<BufferSetBackendHandle>();
                if (has(f, "surface"_s))
                    handle->bufferHandle = surfaceHandle(context, get(f, "surface"_s));
                handles.set(ObjectIdentifier<ImageBufferSetIdentifierType>(std::max<uint64_t>(1, integer(get(f, "set"_s)))), WTF::move(handle));
            } else if (line.verb == "frame"_s) {
                auto frame = makeUnique<Frame>();
                auto& transaction = frame->transaction.get();
                if (auto root = ScrollingTransactionTesting::layerID(context.ids, get(f, "root"_s)))
                    transaction.setRootLayerID(*root);
                if (has(f, "hosted"_s))
                    transaction.setRemoteContextHostedIdentifier(Markable<LayerHostingContextIdentifier> { ObjectIdentifier<LayerHostingContextIdentifierType>(std::max<uint64_t>(1, integer(get(f, "hosted"_s)))) });
                auto contents = numbers(get(f, "contents"_s), 2);
                transaction.setContentsSize({ static_cast<int>(contents[0]), static_cast<int>(contents[1]) });
                auto geometry = numbers(get(f, "scrollgeometry"_s), 2);
                transaction.setScrollGeometryContentSize({ static_cast<int>(geometry[0]), static_cast<int>(geometry[1]) });
                auto origin = numbers(get(f, "scrollorigin"_s), 2);
                transaction.setScrollOrigin({ static_cast<int>(origin[0]), static_cast<int>(origin[1]) });
                auto position = numbers(get(f, "scrollposition"_s), 2);
                transaction.setScrollPosition({ static_cast<int>(position[0]), static_cast<int>(position[1]) });
                frame->scrolling.fields = f;
                frames.append(WTF::move(frame));
            } else if (frames.isEmpty())
                answer.append("bundle "_s, index, " error "_s, line.verb, " outside a frame\n"_s);
            else {
                auto& frame = *frames.last();
                auto& transaction = frame.transaction.get();
                if (line.verb == "node"_s) {
                    ScrollingTransactionTesting::NodeSpec node;
                    node.fields = f;
                    frame.scrolling.nodes.append(WTF::move(node));
                } else if (line.verb == "scroll"_s) {
                    for (auto& [key, value] : f)
                        frame.scrolling.fields.set(key, value);
                } else if (line.verb == "create"_s) {
                    auto type = layerType(get(f, "type"_s, "layer"_s));
                    auto id = ScrollingTransactionTesting::layerID(context.ids, get(f, "id"_s));
                    if (!type || !id) {
                        answer.append("bundle "_s, index, " error bad create\n"_s);
                        continue;
                    }
                    RemoteLayerTreeTransaction::LayerCreationProperties::AdditionalData additional { RemoteLayerTreeTransaction::LayerCreationProperties::NoAdditionalData { } };
                    if (has(f, "ctx"_s)) {
                        RemoteLayerTreeTransaction::LayerCreationProperties::CustomData custom;
                        custom.hostingContextID = integer(get(f, "ctx"_s));
                        custom.preservesFlip = get(f, "flip"_s, "0"_s) != "0"_s;
                        additional = WTF::move(custom);
                    } else if (has(f, "host"_s))
                        additional = LayerHostingContextIdentifier { ObjectIdentifier<LayerHostingContextIdentifierType>(std::max<uint64_t>(1, integer(get(f, "host"_s)))) };
                    std::optional<RemoteLayerTreeTransaction::LayerCreationProperties::VideoElementData> video;
                    if (has(f, "video"_s))
                        video = RemoteLayerTreeTransaction::LayerCreationProperties::VideoElementData { ObjectIdentifier<MediaPlayerClientIdentifierType>(std::max<uint64_t>(1, integer(get(f, "video"_s)))), { 100, 100 }, { 100, 100 } };
                    frame.pendingCreated.append(RemoteLayerTreeTransaction::LayerCreationProperties { Markable<PlatformLayerIdentifier> { *id }, *type, WTF::move(video), WTF::move(additional) });
                } else if (line.verb == "destroy"_s) {
                    if (auto id = ScrollingTransactionTesting::layerID(context.ids, get(f, "id"_s)))
                        frame.pendingDestroyed.append(*id);
                } else if (line.verb == "unreachable"_s) {
                    if (auto id = ScrollingTransactionTesting::layerID(context.ids, get(f, "id"_s)))
                        frame.pendingUnreachable.append(*id);
                } else if (line.verb == "set"_s || line.verb == "anim"_s || line.verb == "unanim"_s) {
                    auto id = ScrollingTransactionTesting::layerID(context.ids, get(f, "id"_s));
                    if (!id) {
                        answer.append("bundle "_s, index, " error bad id\n"_s);
                        continue;
                    }
                    auto& properties = transaction.changedLayerProperties().ensure(*id, [] {
                        return makeUniqueRef<LayerProperties>();
                    }).iterator->value.get();
                    if (line.verb == "set"_s) {
                        for (auto& [key, value] : f) {
                            if (key == "id"_s || key == "bits"_s || key.startsWith("bs"_s))
                                continue;
                            if (!applyField(properties, context, f, key, value))
                                answer.append("bundle "_s, index, " error unknown field "_s, key, '\n');
                        }
                        if (has(f, "bits"_s))
                            properties.notePropertiesChanged(OptionSet<LayerChange>::fromRaw(integer(get(f, "bits"_s))));
                    } else if (line.verb == "anim"_s) {
                        properties.notePropertiesChanged(LayerChange::AnimationsChanged);
                        auto key = percentDecoded(get(f, "key"_s, "a"_s));
                        auto animation = animationProperties(f);
                        if (has(f, "parent"_s)) {
                            auto parent = percentDecoded(get(f, "parent"_s));
                            for (auto& [parentKey, parentAnimation] : properties.animationChanges.addedAnimations) {
                                if (parentKey == parent)
                                    parentAnimation.animations.append(WTF::move(animation));
                            }
                        } else
                            properties.animationChanges.addedAnimations.append({ WTF::move(key), WTF::move(animation) });
                    } else {
                        properties.notePropertiesChanged(LayerChange::AnimationsChanged);
                        properties.animationChanges.keysOfAnimationsToRemove.add(percentDecoded(get(f, "key"_s, "a"_s)));
                    }
                } else
                    answer.append("bundle "_s, index, " error unknown directive "_s, line.verb, '\n');
            }
        }

        for (auto& frame : frames) {
            auto& transaction = frame->transaction.get();
            transaction.setCreatedLayers(WTF::move(frame->pendingCreated));
            transaction.setDestroyedLayerIDs(WTF::move(frame->pendingDestroyed));
            transaction.setLayerIDsWithNewlyUnreachableBackingStore(WTF::move(frame->pendingUnreachable));
            bool clearLatch = get(frame->scrolling.fields, "clearLatch"_s, "0"_s) == "1"_s;
            bool full = get(frame->scrolling.fields, "full"_s, "0"_s) == "1"_s;
            auto scrollRoot = ScrollingTransactionTesting::frameID(get(frame->scrolling.fields, "scrollroot"_s, "none"_s));
            auto scrollingTransaction = makeUniqueRef<RemoteScrollingCoordinatorTransaction>(ScrollingTransactionTesting::buildTree(context.ids, frame->scrolling).moveToUniquePtr(), clearLatch, scrollRoot, full, RemoteScrollingCoordinatorTransaction::FromDeserialization::No);
            bundle.transactions.append({ WTF::move(frame->transaction), WTF::move(scrollingTransaction) });
        }
        bundle.mainFrameData = WTF::move(mainFrame);

        IPC::Encoder encoder(IPC::MessageName::RemoteLayerTreeDrawingAreaProxy_CommitLayerTree, 0);
        encoder << bundle;
        encoder << fullState;
        encoder << WTF::move(handles);
        Vector<uint8_t> bytes(encoder.span());
        for (auto part : StringView(malform).split('/')) {
            auto words = part.toString().split(':');
            if (words.size() == 2 && words[0] == "truncate"_s)
                bytes.shrink(bytes.size() - std::min<size_t>(bytes.size(), integer(words[1])));
            else if (words.size() == 3 && words[0] == "xor"_s) {
                if (auto offset = integer(words[1]); offset < bytes.size())
                    bytes[offset] ^= static_cast<uint8_t>(integer(words[2]));
            } else if (words.size() == 3 && words[0] == "replace64"_s) {
                uint64_t from = integer(words[1]), to = integer(words[2]);
                for (size_t offset = 0; offset + sizeof(uint64_t) <= bytes.size(); offset += sizeof(uint64_t)) {
                    uint64_t value = 0;
                    for (size_t b = 0; b < sizeof(uint64_t); ++b)
                        value |= static_cast<uint64_t>(bytes[offset + b]) << (8 * b);
                    if (value != from)
                        continue;
                    for (size_t b = 0; b < sizeof(uint64_t); ++b)
                        bytes[offset + b] = static_cast<uint8_t>(to >> (8 * b));
                    break;
                }
            }
        }

        auto decoder = IPC::Decoder::create(bytes.span(), encoder.releaseAttachments());
        auto decodedBundle = decoder ? decoder->decode<RemoteLayerTreeCommitBundle>() : std::nullopt;
        auto decodedFullState = decodedBundle ? decoder->decode<RemoteLayerTreeFullState>() : std::nullopt;
        auto decodedHandles = decodedFullState ? decoder->decode<HashMap<ImageBufferSetIdentifier, std::unique_ptr<BufferSetBackendHandle>>>() : std::nullopt;
        bool decoded = decodedHandles && decoder->isValid();
        answer.append("bundle "_s, index++, " decode="_s, decoded ? "ok"_s : "rejected"_s, " bytes="_s, bytes.size());
        if (decoded) {
            IPC::Connection::MessageDispatchScope scope(connection);
            drawingArea->commitLayerTreeForTesting(connection, WTF::move(*decodedBundle), WTF::move(*decodedFullState), WTF::move(*decodedHandles), get(header.fields, "prime"_s, "1"_s) != "0"_s);
            answer.append(" invalid="_s, scope.didReceiveInvalidMessage() ? 1 : 0);
        }
        answer.append('\n');
        cursor = end;
    }
    return answer.toString().createNSString().autorelease();
#else
    UNUSED_PARAM(description);
    UNUSED_PARAM(surfaces);
    return @"";
#endif
}

- (NSString *)_remoteLayerTreeStateForTesting
{
#if ENABLE(UI_SIDE_COMPOSITING)
    RefPtr drawingArea = dynamicDowncast<WebKit::RemoteLayerTreeDrawingAreaProxy>(_page->drawingArea());
    if (!drawingArea)
        return @"";
    TextStream ts;
    ts << drawingArea->commitStateForTestingAsText();
    const auto& host = drawingArea->remoteLayerTreeHost();
    for (auto layerID : host.layerIDsForTesting()) {
        RetainPtr layer = host.layerWithIDForTesting(layerID);
        if (!layer) {
            ts << "layer "_s << layerID.processIdentifier().toUInt64() << ':' << layerID.object().toUInt64() << " null\n"_s;
            continue;
        }
        ts << "layer "_s << layerID.processIdentifier().toUInt64() << ':' << layerID.object().toUInt64() << " class="_s << String(NSStringFromClass([layer class]));
        if (auto parent = WebKit::RemoteLayerTreeNode::layerID([layer superlayer]))
            ts << " parent="_s << parent->processIdentifier().toUInt64() << ':' << parent->object().toUInt64();
        else
            ts << " parent="_s << ([layer superlayer] ? "foreign"_s : "none"_s);
        if ([layer isKindOfClass:CALayerHost.class])
            ts << " hosted="_s << checked_objc_cast<CALayerHost>(layer.get()).contextId;
        ts << " sublayers="_s << [[layer sublayers] count] << '\n';
    }
    return ts.release().createNSString().autorelease();
#else
    return @"";
#endif
}

- (NSString *)_scrollingTransactionForTesting:(NSString *)spec mode:(NSString *)mode
{
#if ENABLE(UI_SIDE_COMPOSITING)
    using namespace WebKit::ScrollingTransactionTesting;
    using namespace WebCore;

    RefPtr coordinator = _page->scrollingCoordinatorProxy();
    if (!coordinator || !coordinator->layerTreeHost())
        return @"";

    bool commit = [mode isEqualToString:@"commit"];
    Ref process = _page->legacyMainFrameProcess();
    Context context { process->coreProcessIdentifier(), ObjectIdentifier<ProcessIdentifierType>(process->coreProcessIdentifier().toUInt64() + 1000000), coordinator->layerTreeHost()->layerIDsForTesting() };

    StringBuilder answer;
    size_t index = 0;
    for (auto& transactionSpec : parseSpec(spec)) {
        for (auto& op : transactionSpec.ops) {
            auto words = op.split(' ');
            if (commit && words.size() == 2 && words[0] == "awaitFull"_s) {
                if (auto frame = frameID(words[1]))
                    coordinator->requestFullScrollingTreeCommitForFrame(*frame);
            }
        }

        auto root = frameID(field(transactionSpec.fields, "root"_s, "none"_s));
        bool full = field(transactionSpec.fields, "full"_s, "0"_s) == "1"_s;
        bool clearLatch = field(transactionSpec.fields, "clearLatch"_s, "0"_s) == "1"_s;
        bool hosted = field(transactionSpec.fields, "hosted"_s, "1"_s) == "1"_s;
        if (commit && field(transactionSpec.fields, "awaitFull"_s, "0"_s) == "1"_s && root)
            coordinator->requestFullScrollingTreeCommitForFrame(*root);

        auto transaction = makeUniqueRef<WebKit::RemoteScrollingCoordinatorTransaction>(buildTree(context, transactionSpec).moveToUniquePtr(), clearLatch, root, full, WebKit::RemoteScrollingCoordinatorTransaction::FromDeserialization::No);

        IPC::Encoder encoder(IPC::MessageName::RemoteLayerTreeDrawingAreaProxy_CommitLayerTree, 0);
        encoder << transaction.get();
        auto decoder = IPC::Decoder::create(encoder.span(), encoder.releaseAttachments());
        auto decoded = decoder ? decoder->decode<UniqueRef<WebKit::RemoteScrollingCoordinatorTransaction>>() : std::nullopt;

        answer.append("tx "_s, index++, " decode="_s, decoded ? "ok"_s : "rejected"_s, '\n');
        if (!decoded)
            continue;
        describe(answer, decoded->get());

        if (commit) {
            IPC::Connection& connection = process->connection();
            IPC::Connection::MessageDispatchScope scope(connection);
            coordinator->commitScrollingTreeState(connection, decoded->get(), hosted ? std::optional { LayerHostingContextIdentifier { 1 } } : std::nullopt);
            answer.append("invalidMessage="_s, scope.didReceiveInvalidMessage() ? 1 : 0, '\n', coordinator->scrollingTreeAsText(), '\n');
        }
    }
    return answer.toString().createNSString().autorelease();
#else
    UNUSED_PARAM(spec);
    UNUSED_PARAM(mode);
    return @"";
#endif
}

- (double)_rubberbandHyperbolicCoefficientForTesting
{
    if (RefPtr coordinator = _page->scrollingCoordinatorProxy())
        return coordinator->rubberbandHyperbolicCoefficientForTesting();

    return 0;
}

- (pid_t)_networkProcessIdentifier
{
    RefPtr networkProcess = _page->websiteDataStore().networkProcessIfExists();
    return networkProcess ? networkProcess->processID() : 0;
}

- (uint64_t)_webPageProxyIdentifierForTesting
{
    return _page->identifier().toUInt64();
}

- (void)_setScrollingUpdatesDisabledForTesting:(BOOL)disabled
{
}

- (unsigned long)_countOfUpdatesWithLayerChanges
{
    if (RefPtr drawingAreaProxy = dynamicDowncast<WebKit::RemoteLayerTreeDrawingAreaProxy>(_page->drawingArea()))
        return drawingAreaProxy->countOfTransactionsWithNonEmptyLayerChanges();

    return 0;
}

- (void)_doAfterNextPresentationUpdateWithoutWaitingForAnimatedResizeForTesting:(void (^)(void))updateBlock
{
    [self _internalDoAfterNextPresentationUpdate:updateBlock withoutWaitingForPainting:NO withoutWaitingForAnimatedResize:YES];
}

- (void)_disableBackForwardSnapshotVolatilityForTesting
{
    WebKit::ViewSnapshotStore::singleton().setDisableSnapshotVolatilityForTesting(true);
}

- (BOOL)_beginBackSwipeForTesting
{
#if PLATFORM(MAC)
    return _impl->beginBackSwipeForTesting();
#else
    if (RefPtr gestureController = _gestureController)
        return gestureController->beginSimulatedSwipeInDirectionForTesting(WebKit::ViewGestureController::SwipeDirection::Back);
    return NO;
#endif
}

- (BOOL)_completeBackSwipeForTesting
{
#if PLATFORM(MAC)
    return _impl->completeBackSwipeForTesting();
#else
    if (RefPtr gestureController = _gestureController)
        return gestureController->completeSimulatedSwipeInDirectionForTesting(WebKit::ViewGestureController::SwipeDirection::Back);
    return NO;
#endif
}

- (BOOL)_didCallEndSwipeGestureForTesting
{
#if PLATFORM(MAC)
    return _impl->didCallEndSwipeGestureForTesting();
#else
    return _gestureController && _gestureController->didCallEndSwipeGesture();
#endif
}

- (void)_resetNavigationGestureStateForTesting
{
#if PLATFORM(MAC)
    if (RefPtr gestureController = _impl->gestureController())
        gestureController->reset();
#else
    if (RefPtr gestureController = _gestureController)
        gestureController->reset();
#endif
}

- (void)_setShareSheetCompletesImmediatelyWithResolutionForTesting:(BOOL)resolved
{
    _resolutionForShareSheetImmediateCompletionForTesting = resolved;
}

- (void)_processWillSuspendForTesting:(void (^)(void))completionHandler
{
    if (!_page) {
        completionHandler();
        return;
    }
    protect(_page->legacyMainFrameProcess())->sendPrepareToSuspend(WebKit::IsSuspensionImminent::No, 0.0, [completionHandler = makeBlockPtr(completionHandler)] {
        completionHandler();
    });
}

- (void)_processWillSuspendImminentlyForTesting
{
    if (_page)
        protect(_page->legacyMainFrameProcess())->sendPrepareToSuspend(WebKit::IsSuspensionImminent::Yes, 0.0, [] { });
}

- (void)_processDidResumeForTesting
{
    if (_page)
        protect(_page->legacyMainFrameProcess())->sendProcessDidResume(WebKit::AuxiliaryProcessProxy::ResumeReason::ForegroundActivity);
}

- (void)_setThrottleStateForTesting:(int)value
{
    if (!_page)
        return;

    protect(_page->legacyMainFrameProcess())->setThrottleStateForTesting(static_cast<WebKit::ProcessThrottleState>(value));
}

- (NSString *)_processAssertionTypeForTesting
{
    if (!_page)
        return nil;

    auto assertionType = protect(_page->legacyMainFrameProcess())->throttler().assertionTypeForTesting();
    if (!assertionType)
        return nil;

    return WebKit::processAssertionTypeDescription(*assertionType).createNSString().autorelease();
}

- (void)_setJetsamBoostEnabledForTesting:(BOOL)enabled
{
#if PLATFORM(MAC) && USE(RUNNINGBOARD)
    if (_page)
        protect(_page->legacyMainFrameProcess())->setJetsamBoostEnabled(enabled);
#else
    UNUSED_PARAM(enabled);
#endif
}

- (BOOL)_hasServiceWorkerBackgroundActivityForTesting
{
    return _page && protect(_page->configuration().processPool())->hasServiceWorkerBackgroundActivityForTesting();
}

- (BOOL)_hasServiceWorkerForegroundActivityForTesting
{
    return _page && protect(_page->configuration().processPool())->hasServiceWorkerForegroundActivityForTesting();
}

- (void)_denyNextUserMediaRequest
{
#if ENABLE(MEDIA_STREAM)
    WebKit::UserMediaProcessManager::singleton().denyNextUserMediaRequest();
#endif
}

- (void)_setIndexOfGetDisplayMediaDeviceSelectedForTesting:(NSNumber *)nsIndex
{
#if ENABLE(MEDIA_STREAM)
    if (!_page)
        return;

    std::optional<unsigned> index;
    if (nsIndex)
        index = nsIndex.unsignedIntValue;

    if (RefPtr pageForTesting = _page->pageForTesting())
        pageForTesting->setIndexOfGetDisplayMediaDeviceSelectedForTesting(index);
#endif
}

- (void)_setMediaCapturePermissionPromptHandlerForTesting:(void (^)(_WKMediaCapturePermissionPromptForTesting *))handler runsPreview:(BOOL)runsPreview
{
#if ENABLE(MEDIA_STREAM)
    if (!_page)
        return;

    if (!handler) {
        _page->setMediaPermissionPromptHandlerForTesting(nullptr, false);
        return;
    }

    _page->setMediaPermissionPromptHandlerForTesting([handler = makeBlockPtr(handler)](Ref<WebKit::MediaPermissionPromptForTesting>&& prompt) {
        handler(adoptNS([[_WKMediaCapturePermissionPromptForTesting alloc] _initWithPrompt:WTF::move(prompt)]).get());
    }, runsPreview);
#else
    UNUSED_PARAM(handler);
    UNUSED_PARAM(runsPreview);
#endif
}

- (void)_setSystemCanPromptForGetDisplayMediaForTesting:(BOOL)canPrompt
{
#if ENABLE(MEDIA_STREAM)
    if (!_page)
        return;

    if (RefPtr pageForTesting = _page->pageForTesting())
        pageForTesting->setSystemCanPromptForGetDisplayMediaForTesting(!!canPrompt);
#endif
}

- (double)_mediaCaptureReportingDelayForTesting
{
    return _page->mediaCaptureReportingDelay().value();
}

- (void)_setMediaCaptureReportingDelayForTesting:(double)captureReportingDelay
{
    _page->setMediaCaptureReportingDelay(Seconds(captureReportingDelay));
}

- (BOOL)_wirelessVideoPlaybackDisabled
{
#if ENABLE(VIDEO_PRESENTATION_MODE)
    if (RefPtr playbackSessionManager = _page->playbackSessionManager())
        return playbackSessionManager->wirelessVideoPlaybackDisabled();
#endif
    return false;
}

- (double)_maximumSeekableTime
{
#if ENABLE(VIDEO_PRESENTATION_MODE)
    if (RefPtr playbackSessionManager = _page->playbackSessionManager()) {
        auto ranges = playbackSessionManager->seekableRanges();
        if (ranges.length())
            return ranges.maximumBufferedTime().toDouble();
    }
#endif
    return std::numeric_limits<double>::quiet_NaN();
}

- (CGRect)_lastVideoPresentationSetupRectForTesting
{
#if ENABLE(VIDEO_PRESENTATION_MODE)
    if (RefPtr videoPresentationManager = _page->videoPresentationManager())
        return videoPresentationManager->lastSetupFullscreenRectForTesting();
#endif
    return CGRectZero;
}

- (void)_doAfterProcessingAllPendingMouseEvents:(dispatch_block_t)action
{
    _page->doAfterProcessingAllPendingMouseEvents([action = makeBlockPtr(action)] {
        action();
    });
}

- (void)_doAfterProcessingAllPendingKeyEvents:(dispatch_block_t)action
{
    _page->doAfterProcessingAllPendingKeyEvents([action = makeBlockPtr(action)] {
        action();
    });
}

+ (void)_setApplicationBundleIdentifier:(NSString *)bundleIdentifier
{
    setApplicationBundleIdentifierOverride(String(bundleIdentifier));
}

+ (void)_clearApplicationBundleIdentifierTestingOverride
{
    clearApplicationBundleIdentifierTestingOverride();
}

- (BOOL)_hasSleepDisabler
{
    return _page && _page->hasSleepDisabler();
}

- (NSString*)_scrollbarStateForScrollingNodeID:(uint64_t)scrollingNodeID processID:(uint64_t)processID isVertical:(bool)isVertical
{
    if (!_page || !ObjectIdentifier<WebCore::ProcessIdentifierType>::isValidIdentifier(processID) || !ObjectIdentifier<WebCore::ScrollingNodeIDType>::isValidIdentifier(scrollingNodeID))
        return @"";
    return _page->scrollbarStateForScrollingNodeID(WebCore::ScrollingNodeID(ObjectIdentifier<WebCore::ScrollingNodeIDType>(scrollingNodeID), ObjectIdentifier<WebCore::ProcessIdentifierType>(processID)), isVertical).createNSString().autorelease();
}

- (WKWebViewAudioRoutingArbitrationStatus)_audioRoutingArbitrationStatus
{
#if ENABLE(ROUTING_ARBITRATION)
    WeakPtr arbitrator = _page->legacyMainFrameProcess().audioSessionRoutingArbitrator();
    if (!arbitrator)
        return WKWebViewAudioRoutingArbitrationStatusNone;

    switch (arbitrator->arbitrationStatus()) {
    case WebKit::AudioSessionRoutingArbitratorProxy::ArbitrationStatus::None: return WKWebViewAudioRoutingArbitrationStatusNone;
    case WebKit::AudioSessionRoutingArbitratorProxy::ArbitrationStatus::Pending: return WKWebViewAudioRoutingArbitrationStatusPending;
    case WebKit::AudioSessionRoutingArbitratorProxy::ArbitrationStatus::Active: return WKWebViewAudioRoutingArbitrationStatusActive;
    default: ASSERT_NOT_REACHED();
    }
#else
    return WKWebViewAudioRoutingArbitrationStatusNone;
#endif
}

- (double)_audioRoutingArbitrationUpdateTime
{
#if ENABLE(ROUTING_ARBITRATION)
    WeakPtr arbitrator = _page->legacyMainFrameProcess().audioSessionRoutingArbitrator();
    if (!arbitrator)
        return 0;

    return arbitrator->arbitrationUpdateTime().secondsSinceEpoch().seconds();
#else
    return 0;
#endif
}

- (void)_doAfterActivityStateUpdate:(void (^)(void))completionHandler
{
    _page->addActivityStateUpdateCompletionHandler(makeBlockPtr(completionHandler));
}

- (NSNumber *)_suspendMediaPlaybackCounter
{
    return @(_page->suspendMediaPlaybackCounter());
}

- (void)_setPrivateClickMeasurementOverrideTimerForTesting:(BOOL)overrideTimer completionHandler:(void(^)(void))completionHandler
{
    RefPtr pageForTesting = _page->pageForTesting();
    if (!pageForTesting)
        return completionHandler();

    pageForTesting->setPrivateClickMeasurementOverrideTimer(overrideTimer, [completionHandler = makeBlockPtr(completionHandler)] {
        completionHandler();
    });
}

- (void)_setPrivateClickMeasurementAttributionReportURLsForTesting:(NSURL *)sourceURL destinationURL:(NSURL *)destinationURL completionHandler:(void(^)(void))completionHandler
{
    RefPtr pageForTesting = _page->pageForTesting();
    if (!pageForTesting)
        return completionHandler();

    pageForTesting->setPrivateClickMeasurementAttributionReportURLs(sourceURL, destinationURL, [completionHandler = makeBlockPtr(completionHandler)] {
        completionHandler();
    });
}

- (void)_setPrivateClickMeasurementAttributionTokenPublicKeyURLForTesting:(NSURL *)url completionHandler:(void(^)(void))completionHandler
{
    RefPtr pageForTesting = _page->pageForTesting();
    if (!pageForTesting)
        return completionHandler();

    pageForTesting->setPrivateClickMeasurementTokenPublicKeyURL(url, [completionHandler = makeBlockPtr(completionHandler)] {
        completionHandler();
    });
}

- (void)_setPrivateClickMeasurementAttributionTokenSignatureURLForTesting:(NSURL *)url completionHandler:(void(^)(void))completionHandler
{
    RefPtr pageForTesting = _page->pageForTesting();
    if (!pageForTesting)
        return completionHandler();

    pageForTesting->setPrivateClickMeasurementTokenSignatureURL(url, [completionHandler = makeBlockPtr(completionHandler)] {
        completionHandler();
    });
}

- (void)_setPrivateClickMeasurementAppBundleIDForTesting:(NSString *)appBundleID completionHandler:(void(^)(void))completionHandler
{
    RefPtr pageForTesting = _page->pageForTesting();
    if (!pageForTesting)
        return completionHandler();

    pageForTesting->setPrivateClickMeasurementAppBundleID(appBundleID, [completionHandler = makeBlockPtr(completionHandler)] {
        completionHandler();
    });
}

- (void)_dumpPrivateClickMeasurement:(void(^)(NSString *))completionHandler
{
    RefPtr pageForTesting = _page->pageForTesting();
    if (!pageForTesting)
        return completionHandler(nil);

    pageForTesting->dumpPrivateClickMeasurement([completionHandler = makeBlockPtr(completionHandler)](const String& privateClickMeasurement) {
        completionHandler(privateClickMeasurement.createNSString().get());
    });
}

- (BOOL)_shouldBypassGeolocationPromptForTesting
{
    // For subclasses to override.
    return NO;
}

- (void)_didShowContextMenu
{
    // For subclasses to override.
}

- (void)_didDismissContextMenu
{
    // For subclasses to override.
}

- (void)_resetInteraction
{
#if PLATFORM(IOS_FAMILY)
    [_contentView cleanUpInteraction];
    [_contentView setUpInteraction];
#endif
}

- (void)_didPresentContactPicker
{
    // For subclasses to override.
}

- (void)_didDismissContactPicker
{
    // For subclasses to override.
}

- (void)_dismissContactPickerWithContacts:(NSArray *)contacts
{
#if PLATFORM(IOS_FAMILY)
    [_contentView _dismissContactPickerWithContacts:contacts];
#endif
}

- (void)_getRenderTreeAsStringWithCompletionHandler:(void(^)(NSString *, NSError *))callback
{
    _page->getRenderTreeExternalRepresentation([callback = makeBlockPtr(callback)] (const String& result) {
        callback(result.createNSString().get(), nil);
    });
}

- (void)_getSelectionAsAttributedStringForTesting:(void (^)(NSAttributedString *))completionHandler
{
    _page->getSelectionAsAttributedStringForTesting([completionHandler = makeBlockPtr(completionHandler)](const WebCore::AttributedString& attributedString) {
        completionHandler(attributedString.nsAttributedString().get());
    });
}

- (void)_lastNavigationWasAppInitiated:(void(^)(BOOL))completionHandler
{
    _page->lastNavigationWasAppInitiated([completionHandler = makeBlockPtr(completionHandler)] (bool isAppInitiated) {
        completionHandler(isAppInitiated);
    });
}

- (void)_appPrivacyReportTestingData:(void(^)(struct WKAppPrivacyReportTestingData data))completionHandler
{
    _page->appPrivacyReportTestingData([completionHandler = makeBlockPtr(completionHandler)] (auto&& appPrivacyReportTestingData) {
        completionHandler({ appPrivacyReportTestingData.hasLoadedAppInitiatedRequestTesting, appPrivacyReportTestingData.hasLoadedNonAppInitiatedRequestTesting, appPrivacyReportTestingData.didPerformSoftUpdate });
    });
}

- (void)_clearAppPrivacyReportTestingData:(void(^)(void))completionHandler
{
    _page->clearAppPrivacyReportTestingData([completionHandler = makeBlockPtr(completionHandler)] {
        completionHandler();
    });
}

- (void)_isLayerTreeFrozenForTesting:(void (^)(BOOL frozen))completionHandler
{
    RefPtr pageForTesting = _page->pageForTesting();
    if (!pageForTesting)
        return completionHandler(false);

    pageForTesting->isLayerTreeFrozen([completionHandler = makeBlockPtr(completionHandler)](bool isFrozen) {
        completionHandler(isFrozen);
    });
}

- (void)_isLayerTreeFrozenForFrame:(_WKFrameHandle *)frameHandle completionHandler:(void (^)(BOOL frozen))completionHandler
{
    RefPtr pageForTesting = _page->pageForTesting();
    auto frameID = frameHandle->_frameHandle->frameID();
    if (!pageForTesting || !frameID)
        return completionHandler(NO);

    pageForTesting->isLayerTreeFrozen(*frameID, [completionHandler = makeBlockPtr(completionHandler)](bool isFrozen) {
        completionHandler(isFrozen);
    });
}

- (void)_numberOfLiveDocumentsForTesting:(void (^)(NSUInteger count))completionHandler
{
    RefPtr pageForTesting = _page->pageForTesting();
    if (!pageForTesting)
        return completionHandler(0);

    pageForTesting->numberOfLiveDocuments([completionHandler = makeBlockPtr(completionHandler)](uint64_t count) {
        completionHandler(static_cast<NSUInteger>(count));
    });
}

- (void)_setDisplayForTesting:(uint32_t)displayID nominalFramesPerSecond:(unsigned)nominalFramesPerSecond
{
    if (RefPtr pageForTesting = _page->pageForTesting())
        pageForTesting->setDisplayForTesting(displayID, nominalFramesPerSecond);
}

- (void)_preferredRenderingUpdateIntervalsForTesting:(void (^)(NSArray<NSNumber *> *))completionHandler
{
    RefPtr pageForTesting = _page->pageForTesting();
    if (!pageForTesting)
        return completionHandler(@[ ]);

    pageForTesting->preferredRenderingUpdateIntervalsInMilliseconds([completionHandler = makeBlockPtr(completionHandler)](Vector<double>&& intervals) {
        completionHandler(createNSArray(intervals, [](double interval) {
            return @(interval);
        }).get());
    });
}

- (void)_computePagesForPrinting:(_WKFrameHandle *)handle completionHandler:(void(^)(void))completionHandler
{
    // A default-constructed PrintInfo has a zero-sized page, which makes the printing layout
    // divide by zero, so pretend we're printing to US Letter paper.
    WebKit::PrintInfo printInfo;
    printInfo.pageSetupScaleFactor = 1;
    printInfo.availablePaperWidth = 612;
    printInfo.availablePaperHeight = 792;
    _page->computePagesForPrinting(*handle->_frameHandle->frameID(), printInfo, [completionHandler = makeBlockPtr(completionHandler)] (const Vector<WebCore::IntRect>&, double, const WebCore::FloatBoxExtent&) {
        completionHandler();
    });
}

- (NSData *)_drawPagesToPDFSynchronouslyForTesting:(_WKFrameHandle *)handle pageCount:(NSUInteger)pageCount
{
    RefPtr frame = WebKit::WebFrameProxy::webFrame(*handle->_frameHandle->frameID());
    if (!frame)
        return nil;

    WebKit::PrintInfo printInfo;
    printInfo.pageSetupScaleFactor = 1;
    printInfo.availablePaperWidth = 612;
    printInfo.availablePaperHeight = 792;
    // Outlives this call if the wait gives up.
    auto result = Box<RetainPtr<NSData>>::create();
    auto replyID = _page->drawPagesToPDF(*frame, printInfo, 0, pageCount, [result](API::Data* data) {
        if (data)
            *result = toNSData(data->span());
    });
    if (replyID)
        WebKit::PendingSnapshotDrawing::wait(*replyID);
    return result->autorelease();
}

- (void)_printProcessIdentifierForTesting:(void(^)(pid_t))completionHandler
{
    auto lockdownMode = protect(_page->legacyMainFrameProcess())->lockdownMode();
    protect(_page->configuration().processPool())->whenPrintProcessReady(lockdownMode, [completionHandler = makeBlockPtr(completionHandler)](WebKit::WebProcessProxy* process) {
        completionHandler(process ? process->processID() : 0);
    });
}

- (void)_setPrintProcessIdleTimeoutForTesting:(NSTimeInterval)timeout
{
    protect(_page->configuration().processPool())->setPrintProcessIdleTimeoutForTesting(Seconds { timeout });
}

- (void)_setAlwaysUsePrintProcessForRemoteSnapshottingForTesting:(BOOL)alwaysUse
{
    _page->setAlwaysUsePrintProcessForRemoteSnapshottingForTesting(alwaysUse);
}

- (void)_printProcessDrawingCountsForTesting:(void(^)(NSUInteger, NSUInteger))completionHandler
{
    Ref gpuProcess = WebKit::GPUProcessProxy::getOrCreate();
    gpuProcess->printProcessDrawingCountsForTesting([completionHandler = makeBlockPtr(completionHandler)](uint64_t drawnInPrintProcess, uint64_t drawnAfterPrintProcessFailed) {
        completionHandler(drawnInPrintProcess, drawnAfterPrintProcessFailed);
    });
}

- (void)_endPrintingForTesting:(void(^)(void))completionHandler
{
    _page->endPrinting([completionHandler = makeBlockPtr(completionHandler)] {
        completionHandler();
    });
}

- (void)_gpuToWebProcessConnectionCountForTesting:(void(^)(NSUInteger))completionHandler
{
    RefPtr gpuProcess = _page->configuration().processPool().gpuProcess();
    if (!gpuProcess) {
        completionHandler(0);
        return;
    }

    gpuProcess->webProcessConnectionCountForTesting([completionHandler = makeBlockPtr(completionHandler)](uint64_t count) {
        completionHandler(count);
    });
}

- (void)_runDisplayListDataTestsWithWebFonts:(NSArray<NSData *> *)webFonts completionHandler:(void(^)(NSArray<NSString *> *))completionHandler
{
#if ENABLE(GPU_PROCESS)
    auto fonts = makeVector(webFonts, [](NSData *data) -> std::optional<Ref<WebCore::SharedBuffer>> {
        return WebCore::SharedBuffer::create(data);
    });
    completionHandler(createNSArray(WebKit::testDisplayListData(fonts)).get());
#else
    completionHandler(@[ @"DisplayListData needs the GPU process" ]);
#endif
}

- (void)_setConnectedToHardwareConsoleForTesting:(BOOL)connected
{
#if PLATFORM(MAC) || PLATFORM(MACCATALYST)
    WebKit::WindowServerConnection::singleton().hardwareConsoleStateChanged(connected ? WebKit::WindowServerConnection::HardwareConsoleState::Connected : WebKit::WindowServerConnection::HardwareConsoleState::Disconnected);
#endif
}

- (void)_setSystemPreviewCompletionHandlerForLoadTesting:(void(^)(bool))completionHandler
{
#if USE(SYSTEM_PREVIEW)
    _page->setSystemPreviewCompletionHandlerForLoadTesting(makeBlockPtr(completionHandler));
#endif
}

- (void)_createMediaSessionCoordinatorForTesting:(id <_WKMediaSessionCoordinator>)privateCoordinator completionHandler:(void(^)(BOOL))completionHandler
{
#if ENABLE(MEDIA_SESSION_COORDINATOR)
    class WKMediaSessionCoordinatorForTesting
        : public WebKit::MediaSessionCoordinatorProxyPrivate
        , public WebCore::MediaSessionCoordinatorClient {
        WTF_MAKE_TZONE_ALLOCATED_INLINE(WKMediaSessionCoordinatorForTesting);
    public:

        static Ref<WKMediaSessionCoordinatorForTesting> create(id <_WKMediaSessionCoordinator> privateCoordinator)
        {
            return adoptRef(*new WKMediaSessionCoordinatorForTesting(privateCoordinator));
        }

        USING_CAN_MAKE_WEAKPTR(WebCore::MediaSessionCoordinatorClient);

        void ref() const final { WebKit::MediaSessionCoordinatorProxyPrivate::ref(); }
        void deref() const final { WebKit::MediaSessionCoordinatorProxyPrivate::deref(); }

    private:
        explicit WKMediaSessionCoordinatorForTesting(id <_WKMediaSessionCoordinator> clientCoordinator)
            : WebKit::MediaSessionCoordinatorProxyPrivate()
            , m_clientCoordinator(clientCoordinator)
        {
            lazyInitialize(m_coordinatorDelegate, adoptNS([[WKMediaSessionCoordinatorHelper alloc] initWithCoordinator:this]));
            [m_clientCoordinator setDelegate:m_coordinatorDelegate.get()];
        }

        void seekSessionToTime(double time, CompletionHandler<void(bool)>&& callback) final
        {
            if (RefPtr coordinatorClient = client())
                coordinatorClient->seekSessionToTime(time, WTF::move(callback));
            else
                callback(false);
        }

        void playSession(std::optional<double> atTime, std::optional<MonotonicTime> hostTime, CompletionHandler<void(bool)>&& callback) final
        {
            if (RefPtr coordinatorClient = client())
                coordinatorClient->playSession(WTF::move(atTime), WTF::move(hostTime), WTF::move(callback));
            else
                callback(false);
        }

        void pauseSession(CompletionHandler<void(bool)>&& callback) final
        {
            if (RefPtr coordinatorClient = client())
                coordinatorClient->pauseSession(WTF::move(callback));
            else
                callback(false);
        }

        void setSessionTrack(const String& trackIdentifier, CompletionHandler<void(bool)>&& callback) final
        {
            if (RefPtr coordinatorClient = client())
                coordinatorClient->setSessionTrack(trackIdentifier, WTF::move(callback));
            else
                callback(false);
        }

        void coordinatorStateChanged(WebCore::MediaSessionCoordinatorState state) final
        {
            if (RefPtr coordinatorClient = client())
                coordinatorClient->coordinatorStateChanged(state);
        }

        NODELETE std::optional<WebCore::ExceptionData> result(bool success) const
        {
            if (!success)
                return { WebCore::ExceptionData { WebCore::ExceptionCode::InvalidStateError, String() } };

            return { };
        }

        String identifier() const
        {
            return [m_clientCoordinator identifier];
        }

        void join(WebKit::MediaSessionCommandCompletionHandler&& callback) final
        {
            [m_clientCoordinator joinWithCompletion:makeBlockPtr([weakThis = WeakPtr { *this }, callback = WTF::move(callback)] (BOOL success) mutable {
                if (!weakThis) {
                    callback(WebCore::ExceptionData { WebCore::ExceptionCode::InvalidStateError, String() });
                    return;
                }

                callback(weakThis->result(success));
            }).get()];
        }

        void leave() final
        {
            [m_clientCoordinator leave];
        }

        void seekTo(double time, WebKit::MediaSessionCommandCompletionHandler&& callback) final
        {
            [m_clientCoordinator seekTo:time withCompletion:makeBlockPtr([weakThis = WeakPtr { *this }, callback = WTF::move(callback)] (BOOL success) mutable {
                if (!weakThis) {
                    callback(WebCore::ExceptionData { WebCore::ExceptionCode::InvalidStateError, String() });
                    return;
                }

                callback(weakThis->result(success));
            }).get()];
        }

        void play(WebKit::MediaSessionCommandCompletionHandler&& callback) final
        {
            [m_clientCoordinator playWithCompletion:makeBlockPtr([weakThis = WeakPtr { *this }, callback = WTF::move(callback)] (BOOL success) mutable {
                if (!weakThis) {
                    callback(WebCore::ExceptionData { WebCore::ExceptionCode::InvalidStateError, String() });
                    return;
                }

                callback(weakThis->result(success));
            }).get()];
        }

        void pause(WebKit::MediaSessionCommandCompletionHandler&& callback) final
        {
            [m_clientCoordinator pauseWithCompletion:makeBlockPtr([weakThis = WeakPtr { *this }, callback = WTF::move(callback)] (BOOL success) mutable {
                if (!weakThis) {
                    callback(WebCore::ExceptionData { WebCore::ExceptionCode::InvalidStateError, String() });
                    return;
                }

                callback(weakThis->result(success));
            }).get()];
        }

        void setTrack(const String& track, WebKit::MediaSessionCommandCompletionHandler&& callback) final
        {
            [m_clientCoordinator setTrack:track.createNSString().get() withCompletion:makeBlockPtr([weakThis = WeakPtr { *this }, callback = WTF::move(callback)] (BOOL success) mutable {
                if (!weakThis) {
                    callback(WebCore::ExceptionData { WebCore::ExceptionCode::InvalidStateError, String() });
                    return;
                }

                callback(weakThis->result(success));
            }).get()];
        }

        void positionStateChanged(const std::optional<WebCore::MediaPositionState>& state) final
        {
            if (!state) {
                [m_clientCoordinator positionStateChanged:nil];
                return;
            }

            _WKMediaPositionState position = {
                .duration = state->duration,
                .playbackRate = state->playbackRate,
                .position = state->position
            };
            [m_clientCoordinator positionStateChanged:&position];
        }

        void readyStateChanged(WebCore::MediaSessionReadyState state) final
        {
            static_assert(static_cast<size_t>(WebCore::MediaSessionReadyState::Havenothing) == static_cast<size_t>(WKMediaSessionReadyStateHaveNothing), "WKMediaSessionReadyStateHaveNothing does not match WebKit value");
            static_assert(static_cast<size_t>(WebCore::MediaSessionReadyState::Havemetadata) == static_cast<size_t>(WKMediaSessionReadyStateHaveMetadata), "WKMediaSessionReadyStateHaveMetadata does not match WebKit value");
            static_assert(static_cast<size_t>(WebCore::MediaSessionReadyState::Havecurrentdata) == static_cast<size_t>(WKMediaSessionReadyStateHaveCurrentData), "WKMediaSessionReadyStateHaveCurrentData does not match WebKit value");
            static_assert(static_cast<size_t>(WebCore::MediaSessionReadyState::Havefuturedata) == static_cast<size_t>(WKMediaSessionReadyStateHaveFutureData), "WKMediaSessionReadyStateHaveFutureData does not match WebKit value");
            static_assert(static_cast<size_t>(WebCore::MediaSessionReadyState::Haveenoughdata) == static_cast<size_t>(WKMediaSessionReadyStateHaveEnoughData), "WKMediaSessionReadyStateHaveEnoughData does not match WebKit value");

            [m_clientCoordinator readyStateChanged:static_cast<_WKMediaSessionReadyState>(state)];
        }

        void playbackStateChanged(WebCore::MediaSessionPlaybackState state) final
        {
            static_assert(static_cast<size_t>(WebCore::MediaSessionPlaybackState::None) == static_cast<size_t>(WKMediaSessionPlaybackStateNone), "WKMediaSessionPlaybackStateNone does not match WebKit value");
            static_assert(static_cast<size_t>(WebCore::MediaSessionPlaybackState::Paused) == static_cast<size_t>(WKMediaSessionPlaybackStatePaused), "WKMediaSessionPlaybackStatePaused does not match WebKit value");
            static_assert(static_cast<size_t>(WebCore::MediaSessionPlaybackState::Playing) == static_cast<size_t>(WKMediaSessionPlaybackStatePlaying), "WKMediaSessionPlaybackStatePlaying does not match WebKit value");

            [m_clientCoordinator playbackStateChanged:static_cast<_WKMediaSessionPlaybackState>(state)];
        }

        void trackIdentifierChanged(const String& identifier) final
        {
            [m_clientCoordinator trackIdentifierChanged:identifier.createNSString().get()];
        }

    private:
        const RetainPtr<id<_WKMediaSessionCoordinator>> m_clientCoordinator;
        const RetainPtr<WKMediaSessionCoordinatorHelper> m_coordinatorDelegate;
    };

    ASSERT(!_impl->mediaSessionCoordinatorForTesting());

    _impl->setMediaSessionCoordinatorForTesting(WKMediaSessionCoordinatorForTesting::create(privateCoordinator).ptr());
    _impl->page().createMediaSessionCoordinator(*_impl->mediaSessionCoordinatorForTesting(), [completionHandler = makeBlockPtr(completionHandler)] (bool success) {
        completionHandler(success);
    });
#else

    completionHandler(NO);

#endif
}

- (BOOL)_isLoggerEnabledForTesting
{
    return _page->logger().enabled();
}

- (void)_terminateIdleServiceWorkersForTesting
{
    Ref protectedProcessProxy = _page->legacyMainFrameProcess();
    RefPtr store = protectedProcessProxy->websiteDataStore();
    RefPtr networkProcess = store ? store->networkProcessIfExists() : nullptr;
    if (networkProcess)
        networkProcess->terminateIdleServiceWorkers(protectedProcessProxy->coreProcessIdentifier(), [] { });
}

- (void)_getNotifyStateForTesting:(NSString *)notificationName completionHandler:(void(^)(NSNumber *))completionHandler
{
#if ENABLE(NOTIFY_BLOCKING)
    protect(_page->legacyMainFrameProcess())->getNotifyStateForTesting(notificationName, [completionHandler = WTF::move(completionHandler)](std::optional<uint64_t> result) mutable {
        if (!result) {
            completionHandler(nil);
            return;
        }
        completionHandler(@(result.value()));
    });
#else
    completionHandler(nil);
#endif
}

+ (NSUInteger)_suspendedRemotePageNetworkActivityCountForTesting
{
    return WebKit::SuspendedPageProxy::remotePagesWithNetworkActivityCountForTesting();
}

- (BOOL)_hasAccessibilityActivityForTesting
{
#if ENABLE(WEB_PROCESS_SUSPENSION_DELAY)
    return _page->hasAccessibilityActivityForTesting();
#else
    return NO;
#endif
}

+ (BOOL)_isAccessibilityEnabledForTesting
{
    return !WebCore::isAccessibilityModeOff(WebKit::WebProcessProxy::accessibilityModeForWebContent());
}

+ (void)_resetAccessibilityModeForTesting
{
    WebKit::WebProcessProxy::resetAccessibilityModeForTesting();
}

- (void)_setMediaVolumeForTesting:(float)mediaVolume
{
    _page->setMediaVolume(mediaVolume);
}

- (NSDictionary<NSString *, id> *)_propertiesOfLayerWithID:(unsigned long long)layerID
{
    if (!layerID)
        return nil;
    RetainPtr layer = downcast<WebKit::RemoteLayerTreeDrawingAreaProxy>(protect(_page->drawingArea()))->layerWithIDForTesting({ ObjectIdentifier<WebCore::PlatformLayerIdentifierType>(layerID), _page->legacyMainFrameProcess().coreProcessIdentifier() });
    if (!layer)
        return nil;

    return @{
        @"bounds" : @{
            @"x" : @(layer.get().bounds.origin.x),
            @"y" : @(layer.get().bounds.origin.y),
            @"width" : @(layer.get().bounds.size.width),
            @"height" : @(layer.get().bounds.size.height),

        },
        @"position" : @{
            @"x" : @(layer.get().position.x),
            @"y" : @(layer.get().position.y),
        },
        @"zPosition" : @(layer.get().zPosition),
        @"anchorPoint" : @{
            @"x" : @(layer.get().anchorPoint.x),
            @"y" : @(layer.get().anchorPoint.y),
        },
        @"anchorPointZ" : @(layer.get().anchorPointZ),
        @"transform" : @{
            @"m11" : @(layer.get().transform.m11),
            @"m12" : @(layer.get().transform.m12),
            @"m13" : @(layer.get().transform.m13),
            @"m14" : @(layer.get().transform.m14),

            @"m21" : @(layer.get().transform.m21),
            @"m22" : @(layer.get().transform.m22),
            @"m23" : @(layer.get().transform.m23),
            @"m24" : @(layer.get().transform.m24),

            @"m31" : @(layer.get().transform.m31),
            @"m32" : @(layer.get().transform.m32),
            @"m33" : @(layer.get().transform.m33),
            @"m34" : @(layer.get().transform.m34),

            @"m41" : @(layer.get().transform.m41),
            @"m42" : @(layer.get().transform.m42),
            @"m43" : @(layer.get().transform.m43),
            @"m44" : @(layer.get().transform.m44),
        },
        @"sublayerTransform" : @{
            @"m11" : @(layer.get().sublayerTransform.m11),
            @"m12" : @(layer.get().sublayerTransform.m12),
            @"m13" : @(layer.get().sublayerTransform.m13),
            @"m14" : @(layer.get().sublayerTransform.m14),

            @"m21" : @(layer.get().sublayerTransform.m21),
            @"m22" : @(layer.get().sublayerTransform.m22),
            @"m23" : @(layer.get().sublayerTransform.m23),
            @"m24" : @(layer.get().sublayerTransform.m24),

            @"m31" : @(layer.get().sublayerTransform.m31),
            @"m32" : @(layer.get().sublayerTransform.m32),
            @"m33" : @(layer.get().sublayerTransform.m33),
            @"m34" : @(layer.get().sublayerTransform.m34),

            @"m41" : @(layer.get().sublayerTransform.m41),
            @"m42" : @(layer.get().sublayerTransform.m42),
            @"m43" : @(layer.get().sublayerTransform.m43),
            @"m44" : @(layer.get().sublayerTransform.m44),
        },

        @"hidden" : @(layer.get().hidden),
        @"doubleSided" : @(layer.get().doubleSided),
        @"masksToBounds" : @(layer.get().masksToBounds),
        @"contentsScale" : @(layer.get().contentsScale),
        @"rasterizationScale" : @(layer.get().rasterizationScale),
        @"opaque" : @(layer.get().opaque),
        @"opacity" : @(layer.get().opacity),
    };
}

- (NSString *)_delegatedZoomOverrideAsTextForTesting
{
#if PLATFORM(MAC)
    if (RefPtr drawingArea = dynamicDowncast<WebKit::RemoteLayerTreeDrawingAreaProxyMac>(protect(_page->drawingArea())))
        return drawingArea->delegatedZoomOverrideAsTextForTesting().createNSString().autorelease();
    return @"";
#else
    // Magnification gestures, and so the override, are macOS only. Empty is also what having no override looks
    // like, so a caller on another platform wouldn't be able to tell the difference.
    ASSERT_NOT_REACHED();
    return @"";
#endif
}

- (void)_textFragmentRangesWithCompletionHandlerForTesting:(void(^)(NSArray<NSValue *> *fragmentRanges))completionHandler
{
    _page->getTextFragmentRanges([completion = makeBlockPtr(completionHandler)](const Vector<WebKit::EditingRange> editingRanges) {
        RetainPtr<NSMutableArray<NSValue *>> resultRanges = [NSMutableArray array];
        for (auto editingRange : editingRanges) {
            NSRange resultRange = editingRange;
            if (resultRange.location != NSNotFound)
                [resultRanges addObject:[NSValue valueWithRange:resultRange]];
        }
        completion(resultRanges.get());
    });
}

- (CGRect)_textIndicatorBoundingRectForTesting
{
    RefPtr textIndicator = _page->textIndicator();
    if (!textIndicator)
        return CGRectNull;

    return textIndicator->textBoundingRectInRootViewCoordinates();
}

#if ENABLE(HORIZONTAL_BANNER_VIEW_OVERLAYS)
- (void)_enableColorExtensionBehaviorForHorizontalBannerViewOverlaysForTesting
{
    _adjustedColorExtensionsForBannerViewOverlaysEnablement = WebKit::AdjustedColorExtensionsForBannerViewOverlaysEnablement::ForcedOnForTesting;
}

- (void)_disableColorExtensionBehaviorForHorizontalBannerViewOverlaysForTesting
{
    _adjustedColorExtensionsForBannerViewOverlaysEnablement = WebKit::AdjustedColorExtensionsForBannerViewOverlaysEnablement::ForcedOffForTesting;
}

- (void)_clearColorExtensionBehaviorOverridesForHorizontalBannerViewOverlaysForTesting
{
    _adjustedColorExtensionsForBannerViewOverlaysEnablement = WebKit::AdjustedColorExtensionsForBannerViewOverlaysEnablement::EnabledIfHorizontalBannerViewPresent;
}
#endif

- (void)_cancelFixedColorExtensionFadeAnimationsForTesting
{
#if ENABLE(CONTENT_INSET_BACKGROUND_FILL)
    for (auto side : WebCore::allBoxSides)
        [_fixedColorExtensionViews.at(side) cancelFadeAnimation];
#endif
#if ENABLE(HORIZONTAL_BANNER_VIEW_OVERLAYS)
    [_systemBackgroundColorExtensionViews.left() cancelFadeAnimation];
    [_systemBackgroundColorExtensionViews.right() cancelFadeAnimation];
#endif
}

- (void)_startMonitoringWheelEventsForTestingWithCompletionHandler:(void(^)(void))completionHandler
{
    RefPtr pageForTesting = _page->pageForTesting();
    if (!pageForTesting)
        return completionHandler();

    pageForTesting->startMonitoringWheelEventsForTesting([completionHandler = makeBlockPtr(completionHandler)] {
        completionHandler();
    });
}

- (void)_waitForWheelEventsToCompleteForTestingWithCompletionHandler:(void(^)(void))completionHandler
{
    RefPtr pageForTesting = _page->pageForTesting();
    if (!pageForTesting)
        return completionHandler();

    pageForTesting->waitForWheelEventsToCompleteForTesting(false, [completionHandler = makeBlockPtr(completionHandler)] {
        completionHandler();
    });
}

- (void)_waitForWheelEventsAndMomentumToCompleteForTestingWithCompletionHandler:(void(^)(void))completionHandler
{
    RefPtr pageForTesting = _page->pageForTesting();
    if (!pageForTesting)
        return completionHandler();

    pageForTesting->waitForWheelEventsToCompleteForTesting(true, [completionHandler = makeBlockPtr(completionHandler)] {
        completionHandler();
    });
}

- (unsigned)_forwardedLogsCountForTesting
{
#if ENABLE(LOGD_BLOCKING_IN_WEBCONTENT)
    return WebKit::LogStream::logCountForTesting();
#else
    return 0;
#endif
}

- (bool)_receivedLogsDuringLaunchForTesting
{
#if ENABLE(LOGD_BLOCKING_IN_WEBCONTENT)
    if (RefPtr mainFrame = _page->mainFrame())
        return mainFrame->process().receivedLogsDuringLaunchForTesting();
#endif
    return 0;
}

- (void)_modelProcessModelPlayerCountForTesting:(void(^)(NSUInteger))completionHandler
{
#if ENABLE(MODEL_PROCESS)
    RefPtr modelProcess = _page->configuration().processPool().modelProcess();
    if (!modelProcess) {
        completionHandler(0);
        return;
    }

    modelProcess->modelPlayerCountForTesting([completionHandler = makeBlockPtr(completionHandler)](uint64_t count) {
        completionHandler(count);
    });
#else
    completionHandler(0);
#endif
}

- (NSString *)_webContentProcessVariantForFrame:(_WKFrameHandle *)frameHandle
{
    if (!_page)
        return @"standard";

    RefPtr<WebKit::WebProcessProxy> process;

    if (frameHandle) {
        auto frameID = frameHandle->_frameHandle.get() ? frameHandle->_frameHandle->frameID() : std::nullopt;
        if (!frameID)
            return @"standard";

        process = _page->processContainingFrame(frameID);
        if (!process)
            process = _page->legacyMainFrameProcess();
    } else {
        // No frameHandle provided, check main frame process
        process = _page->legacyMainFrameProcess();
    }

    if (!process || !process->hasConnection())
        return @"standard";

    Ref connection = process->connection();

    // The connection's peer pid is unavailable for ExtensionKit processes.
    if (auto pid = process->processID()) {
        char path[PROC_PIDPATHINFO_MAXSIZE] = "\0";
        int length = proc_pidpath(pid, path, sizeof(path));
        if (length > 0) {
            RetainPtr<NSString> processPath = [NSString stringWithUTF8String:path];
            if ([[processPath lastPathComponent] hasPrefix:@"com.apple.WebKit.WebContent.EnhancedSecurity"])
                return @"security";

            if ([[processPath lastPathComponent] hasPrefix:@"com.apple.WebKit.WebContent.CaptivePortal"])
                return @"lockdown";

            if ([[processPath lastPathComponent] hasPrefix:@"com.apple.WebKit.WebContent"])
                return @"standard";
        }
    }

#if USE(APPLE_INTERNAL_SDK)

#if !PLATFORM(IOS_FAMILY)
    bool hasAllowJIT = hasEntitlement(connection->xpcConnection(), "com.apple.security.cs.allow-jit"_s);
    bool hasVerifiedJIT = hasEntitlement(connection->xpcConnection(), "com.apple.private.verified-jit"_s);
    bool hasSingleJIT = hasEntitlement(connection->xpcConnection(), "com.apple.security.cs.single-jit"_s);
    bool hasJIT = hasAllowJIT || hasVerifiedJIT || hasSingleJIT;

    bool hasEnhancedSecurityEntitlement = hasEntitlement(connection->xpcConnection(), "com.apple.private.webkit.enhanced-security"_s);

    bool hasEnhancedSecurity = hasEnhancedSecurityEntitlement || !hasJIT;
    bool hasLockdownMode = !hasAllowJIT && !hasEnhancedSecurity;

#else
    bool hasEnhancedSecurity = hasEntitlement(connection->xpcConnection(), "com.apple.private.webkit.enhanced-security"_s);
    bool hasLockdownMode = hasEntitlement(connection->xpcConnection(), "com.apple.private.webkit.lockdown-mode"_s);

#endif

    if (hasLockdownMode)
        return @"lockdown";
    if (hasEnhancedSecurity)
        return @"security";

#endif
    return @"standard";
}

#if ENABLE(THREADED_ANIMATIONS)
- (NSString *)_animationStackForLayerWithIDInMainFrame:(unsigned long long)layerID
{
    return [self _animationStackForLayerWithID:layerID processID:_page->legacyMainFrameProcess().coreProcessIdentifier().toUInt64()];
}

- (NSString *)_animationStackForLayerWithID:(unsigned long long)layerID processID:(uint64_t)processID
{
    auto animationStackJSON = [&] -> String {
        if (!ObjectIdentifier<WebCore::PlatformLayerIdentifierType>::isValidIdentifier(layerID)
            || !ObjectIdentifier<WebCore::ProcessIdentifierType>::isValidIdentifier(processID))
            return emptyString();

        WebCore::PlatformLayerIdentifier platformLayerID {
            ObjectIdentifier<WebCore::PlatformLayerIdentifierType>(layerID),
            ObjectIdentifier<WebCore::ProcessIdentifierType>(processID)
        };
        if (RefPtr drawingAreaProxy = dynamicDowncast<WebKit::RemoteLayerTreeDrawingAreaProxy>(_page->drawingArea())) {
            if (RefPtr nodeStack = drawingAreaProxy->animationStackForNodeWithIDForTesting(platformLayerID))
                return nodeStack->toJSONForTesting()->toJSONString();
        }
        if (RefPtr scrollingCoordinator = _page->scrollingCoordinatorProxy())
            return scrollingCoordinator->animationStackJSONForNodeWithIDForTesting(platformLayerID);
        return emptyString();
    }();
    return animationStackJSON.createNSString().autorelease();
}

- (NSString *)_progressBasedTimelinesForScrollingNodeID:(uint64_t)scrollingNodeID processID:(uint64_t)processID
{
    auto timelines = [&] -> HashSet<Ref<WebKit::RemoteProgressBasedTimeline>> {
        if (!ObjectIdentifier<WebCore::ProcessIdentifierType>::isValidIdentifier(processID)
            || !ObjectIdentifier<WebCore::ScrollingNodeIDType>::isValidIdentifier(scrollingNodeID))
            return { };

        RefPtr scrollingCoordinator = _page->scrollingCoordinatorProxy();
        if (!scrollingCoordinator)
            return { };

        return scrollingCoordinator->timelinesForScrollingNodeIDForTesting({
            ObjectIdentifier<WebCore::ScrollingNodeIDType>(scrollingNodeID),
            ObjectIdentifier<WebCore::ProcessIdentifierType>(processID)
        });
    }();

    Ref convertedTimelines = JSON::Array::create();
    for (auto& timeline : timelines)
        convertedTimelines->pushObject(timeline->toJSONForTesting());

    Ref object = JSON::Object::create();
    object->setArray("timelines"_s, WTF::move(convertedTimelines));
    return object->toJSONString().createNSString().autorelease();
}

- (NSString *)_monotonicTimelinesForProcessID:(uint64_t)processID
{
    auto timelines = [&] -> HashSet<Ref<WebKit::RemoteMonotonicTimeline>> {
        if (!ObjectIdentifier<WebCore::ProcessIdentifierType>::isValidIdentifier(processID))
            return { };

        RefPtr scrollingCoordinator = _page->scrollingCoordinatorProxy();
        if (!scrollingCoordinator)
            return { };

        return scrollingCoordinator->monotonicTimelinesForProcessForTesting(ObjectIdentifier<WebCore::ProcessIdentifierType>(processID));
    }();

    Ref convertedTimelines = JSON::Array::create();
    for (auto& timeline : timelines)
        convertedTimelines->pushObject(timeline->toJSONForTesting());

    Ref object = JSON::Object::create();
    object->setArray("timelines"_s, WTF::move(convertedTimelines));
    return object->toJSONString().createNSString().autorelease();
}
#endif

- (bool)_displayLinkWantsHighFrameRate
{
    return downcast<WebKit::RemoteLayerTreeDrawingAreaProxy>(protect(_page->drawingArea()))->displayLinkWantsHighFrameRateForTesting();
}

- (void)_lastPageLoadNetworkActivityCompletionCodeForTesting:(void(^)(NSNumber * _Nullable))completionHandler
{
    auto completionHandlerCopy = makeBlockPtr(completionHandler);
    protect(protect(_page->websiteDataStore())->networkProcess())->lastPageLoadNetworkActivityCompletionCodeForTesting(_page->sessionID(), _page->webPageIDInMainFrameProcess(), [completionHandlerCopy = WTF::move(completionHandlerCopy)](std::optional<WebKit::NetworkActivityTracker::CompletionCode> code) {
        completionHandlerCopy(code ? @(static_cast<uint8_t>(*code)) : nil);
    });
}

- (void)_setNavigationResponseProcessSwapReplyHandlerForTesting:(void (^)(_WKNavigationResponseProcessSwapDecision, void (^)(void)))handler
{
    RefPtr pageForTesting = _page->pageForTesting();
    if (!pageForTesting)
        return;

    if (!handler) {
        pageForTesting->setNavigationResponseProcessSwapReplyHandler(nullptr);
        return;
    }

    pageForTesting->setNavigationResponseProcessSwapReplyHandler([handler = makeBlockPtr(handler)](const WebKit::NavigationResponseProcessSwapResult& result, CompletionHandler<void()>&& sendReply) {
        // Keeps the block alive if it clears the handler.
        auto protectedHandler = handler;
        auto decision = WTF::switchOn(result,
            [](WebCore::ProcessIdentifier) {
                return _WKNavigationResponseProcessSwapDecisionSwap;
            }, [](WebKit::NavigationResponseWithoutProcessSwap withoutProcessSwap) {
                return withoutProcessSwap == WebKit::NavigationResponseWithoutProcessSwap::ResumeLoad ? _WKNavigationResponseProcessSwapDecisionResumeLoad : _WKNavigationResponseProcessSwapDecisionCancelLoad;
            }
        );
        protectedHandler(decision, makeBlockPtr([sendReply = WTF::move(sendReply)] mutable {
            if (sendReply)
                sendReply();
        }).get());
    });
}

- (void)_topDocumentURLsInBackForwardCacheAtIndexForTesting:(NSInteger)relativeIndex completionHandler:(void(^)(NSArray<NSURL *> *))completionHandler
{
    _page->getBackForwardCacheEntryTopDocumentURLsForTesting(static_cast<int>(relativeIndex), [completionHandler = makeBlockPtr(completionHandler)] (Vector<URL>&& topDocumentURLs) {
        completionHandler(createNSArray(topDocumentURLs, [] (auto& url) {
            return url.createNSURL();
        }).get());
    });
}

- (STWebpageController *)_screenTimeWebpageController
{
#if ENABLE(SCREEN_TIME)
    return _screenTimeWebpageController.get();
#else
    return nil;
#endif
}

- (_WKPlatformVisualEffectView *)_screenTimeBlurredSnapshot
{
#if ENABLE(SCREEN_TIME)
    return _screenTimeBlurredSnapshot.get();
#else
    return nil;
#endif
}

#if PLATFORM(IOS_FAMILY)
+ (void)_setVisibilityEndowmentForTesting:(BOOL)isVisible
{
#if ENABLE(ENDOWMENT_BASED_APPLICATION_STATE_TRACKING)
    WebKit::EndowmentStateTracker::singleton().setStateForTesting(isVisible, isVisible);
#endif
}
#endif

@end

#if ENABLE(MEDIA_SESSION_COORDINATOR)
@implementation WKMediaSessionCoordinatorHelper {
    WeakPtr<WebCore::MediaSessionCoordinatorClient> m_coordinatorClient;
}

- (id)initWithCoordinator:(WebCore::MediaSessionCoordinatorClient*)coordinator
{
    self = [super init];
    if (!self)
        return nil;
    m_coordinatorClient = coordinator;
    return self;
}

- (void)seekSessionToTime:(double)time withCompletion:(void(^)(BOOL))completionHandler
{
    protect(*m_coordinatorClient)->seekSessionToTime(time, makeBlockPtr(completionHandler));
}

- (void)playSessionWithCompletion:(void(^)(BOOL))completionHandler
{
    protect(*m_coordinatorClient)->playSession({ }, std::optional<MonotonicTime>(), makeBlockPtr(completionHandler));
}

- (void)pauseSessionWithCompletion:(void(^)(BOOL))completionHandler
{
    protect(*m_coordinatorClient)->pauseSession(makeBlockPtr(completionHandler));
}

- (void)setSessionTrack:(NSString*)trackIdentifier withCompletion:(void(^)(BOOL))completionHandler
{
    protect(*m_coordinatorClient)->setSessionTrack(trackIdentifier, makeBlockPtr(completionHandler));
}

- (void)coordinatorStateChanged:(_WKMediaSessionCoordinatorState)state
{
    static_assert(static_cast<size_t>(WebCore::MediaSessionCoordinatorState::Waiting) == static_cast<size_t>(WKMediaSessionCoordinatorStateWaiting), "WKMediaSessionCoordinatorStateWaiting does not match WebKit value");
    static_assert(static_cast<size_t>(WebCore::MediaSessionCoordinatorState::Joined) == static_cast<size_t>(WKMediaSessionCoordinatorStateJoined), "WKMediaSessionCoordinatorStateJoined does not match WebKit value");
    static_assert(static_cast<size_t>(WebCore::MediaSessionCoordinatorState::Closed) == static_cast<size_t>(WKMediaSessionCoordinatorStateClosed), "WKMediaSessionCoordinatorStateClosed does not match WebKit value");

    protect(*m_coordinatorClient)->coordinatorStateChanged(static_cast<WebCore::MediaSessionCoordinatorState>(state));
}

@end
#endif

@implementation _WKNowPlayingMetadata : NSObject
- (void)dealloc
{
IGNORE_NULL_CHECK_WARNINGS_BEGIN
    self.title = nil;
    self.artist = nil;
    self.album = nil;
    self.sourceApplicationIdentifier = nil;
IGNORE_NULL_CHECK_WARNINGS_END

    [super dealloc];
}
@end
