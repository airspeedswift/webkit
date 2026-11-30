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

#if PLATFORM(COCOA)

#import "Helpers/Test.h"
#import <QuartzCore/QuartzCore.h>
#import <WebCore/WebCoreCALayerExtras.h>
#import <array>
#import <limits>
#import <wtf/RetainPtr.h>

#if HAVE(AVKIT)
#import <WebCore/MediaPlayerEnumsCocoa.h>
#import <WebCore/WebAVPlayerLayer.h>
#endif

// The Swift property applier (RemoteLayerTreePropertyApplier.swift) sets most Core Animation properties directly, with
// no Objective-C exception barrier: an Objective-C exception that unwinds a Swift frame is undefined behaviour. The
// setters that can throw on a value a web process sends (position, bounds, transform, shadowPath, CAShapeLayer.path
// and the mask) go through RemoteLayerTreeExceptionBarrier.mm, and the filters, backing store, effects, overhang
// shadow and visual effects through RemoteLayerTreePropertyApplier.mm's handlers. Every other setter the applier calls is tested here, with the values
// the web process can send, and this test proves none of them throws on this OS. If one starts to throw, give it a
// barrier function and take it off this list.
//
// The list matches the applier: every property it assigns that is not behind a barrier, and nothing else.

namespace TestWebKitAPI {

static const std::array<CGFloat, 10>& hostileValues()
{
    static const std::array<CGFloat, 10> values { {
        std::numeric_limits<CGFloat>::quiet_NaN(),
        std::numeric_limits<CGFloat>::infinity(),
        -std::numeric_limits<CGFloat>::infinity(),
        1e38, -1e38,
        std::numeric_limits<CGFloat>::max(),
        std::numeric_limits<CGFloat>::denorm_min(),
        0, -0.0, -1
    } };
    return values;
}

// Runs one setter and reports whether it threw. Each setter has its own @try so one failure does not hide the next.
#define EXPECT_NO_THROW_IN(description, statement) do { \
    @try { \
        statement; \
    } @catch (NSException *exception) { \
        ADD_FAILURE() << description << " threw " << exception.name.UTF8String << ": " << exception.reason.UTF8String; \
    } \
} while (0)

// applyGeometry(): zPosition, anchorPoint, anchorPointZ, sublayerTransform.
TEST(RemoteLayerTreeUnbarrieredSetters, GeometrySettersDoNotThrow)
{
    for (CGFloat value : hostileValues()) {
        RetainPtr layer = adoptNS([[CALayer alloc] init]);
        EXPECT_NO_THROW_IN("zPosition", [layer setZPosition:value]);
        EXPECT_NO_THROW_IN("anchorPoint", [layer setAnchorPoint:CGPointMake(value, value)]);
        EXPECT_NO_THROW_IN("anchorPointZ", [layer setAnchorPointZ:value]);
        CATransform3D transform = CATransform3DIdentity;
        transform.m11 = value;
        transform.m22 = value;
        transform.m34 = value;
        transform.m41 = value;
        transform.m44 = value;
        EXPECT_NO_THROW_IN("sublayerTransform", [layer setSublayerTransform:transform]);
    }
}

// applyAppearance(): the scalar and rect setters.
TEST(RemoteLayerTreeUnbarrieredSetters, ScalarSettersDoNotThrow)
{
    for (CGFloat value : hostileValues()) {
        RetainPtr layer = adoptNS([[CALayer alloc] init]);
        EXPECT_NO_THROW_IN("contentsScale", [layer setContentsScale:value]);
        EXPECT_NO_THROW_IN("rasterizationScale", [layer setRasterizationScale:value]);
        EXPECT_NO_THROW_IN("opacity", [layer setOpacity:static_cast<float>(value)]);
        EXPECT_NO_THROW_IN("borderWidth", [layer setBorderWidth:value]);
        EXPECT_NO_THROW_IN("contentsRect", [layer setContentsRect:CGRectMake(value, value, value, value)]);
        EXPECT_NO_THROW_IN("cornerRadius", [layer setCornerRadius:value]);
        EXPECT_NO_THROW_IN("speed", [layer setSpeed:static_cast<float>(value)]);
        EXPECT_NO_THROW_IN("timeOffset", [layer setTimeOffset:value]);
    }
}

// applyAppearance(): the BOOL setters, the corner curve the applier sets with a non-zero radius, and the contents
// filters the web process's FilterType maps to.
TEST(RemoteLayerTreeUnbarrieredSetters, FlagAndEnumerationSettersDoNotThrow)
{
    RetainPtr layer = adoptNS([[CALayer alloc] init]);
    for (BOOL value : { YES, NO }) {
        EXPECT_NO_THROW_IN("hidden", [layer setHidden:value]);
        EXPECT_NO_THROW_IN("geometryFlipped", [layer setGeometryFlipped:value]);
        EXPECT_NO_THROW_IN("masksToBounds", [layer setMasksToBounds:value]);
        EXPECT_NO_THROW_IN("doubleSided", [layer setDoubleSided:value]);
    }
    EXPECT_NO_THROW_IN("cornerCurve", [layer setCornerCurve:kCACornerCurveCircular]);
    for (NSString *filter : { kCAFilterLinear, kCAFilterNearest, kCAFilterTrilinear }) {
        EXPECT_NO_THROW_IN("minificationFilter", [layer setMinificationFilter:filter]);
        EXPECT_NO_THROW_IN("magnificationFilter", [layer setMagnificationFilter:filter]);
    }
}

// applyAppearance(): the colours (the background colour is converted into the page's colour space, the border
// colour is nil when invalid) and the layer name, which the web process sends as any string.
TEST(RemoteLayerTreeUnbarrieredSetters, ColorsAndNamesDoNotThrow)
{
    RetainPtr layer = adoptNS([[CALayer alloc] init]);
    RetainPtr colorSpace = adoptCF(CGColorSpaceCreateDeviceRGB());
    for (CGFloat value : hostileValues()) {
        CGFloat components[] = { value, value, value, value };
        RetainPtr color = adoptCF(CGColorCreate(colorSpace.get(), components));
        EXPECT_NO_THROW_IN("backgroundColor", [layer setBackgroundColor:color.get()]);
        EXPECT_NO_THROW_IN("borderColor", [layer setBorderColor:color.get()]);
    }
    EXPECT_NO_THROW_IN("backgroundColor nil", [layer setBackgroundColor:nil]);
    EXPECT_NO_THROW_IN("borderColor nil", [layer setBorderColor:nil]);

    EXPECT_NO_THROW_IN("name", [layer setName:@"a name"]);
    EXPECT_NO_THROW_IN("name empty", [layer setName:@""]);
    EXPECT_NO_THROW_IN("name nil", [layer setName:nil]);
    EXPECT_NO_THROW_IN("name long", [layer setName:[@"" stringByPaddingToLength:1 << 20 withString:@"x" startingAtIndex:0]]);
    const unichar withNul[] = { 'a', 0, 'b' };
    EXPECT_NO_THROW_IN("name embedded NUL", [layer setName:[NSString stringWithCharacters:withNul length:std::size(withNul)]]);
    const unichar loneSurrogate[] = { 0xD800 };
    EXPECT_NO_THROW_IN("name lone surrogate", [layer setName:[NSString stringWithCharacters:loneSurrogate length:std::size(loneSurrogate)]]);
}

// applyAppearance(): the wind rule.
TEST(RemoteLayerTreeUnbarrieredSetters, FillRuleDoesNotThrow)
{
    RetainPtr layer = adoptNS([[CAShapeLayer alloc] init]);
    EXPECT_NO_THROW_IN("fillRule nonzero", [layer setFillRule:kCAFillRuleNonZero]);
    EXPECT_NO_THROW_IN("fillRule evenodd", [layer setFillRule:kCAFillRuleEvenOdd]);
}

// applyBackingStoreAndAnimations() and applyCompositing(): the setters whose values the applier chooses from a flag
// or an enumeration the web process sends.
TEST(RemoteLayerTreeUnbarrieredSetters, CompositingSettersDoNotThrow)
{
    RetainPtr layer = adoptNS([[CALayer alloc] init]);
    EXPECT_NO_THROW_IN("edgeAntialiasingMask all", [layer setEdgeAntialiasingMask:kCALayerLeftEdge | kCALayerRightEdge | kCALayerBottomEdge | kCALayerTopEdge]);
    EXPECT_NO_THROW_IN("edgeAntialiasingMask none", [layer setEdgeAntialiasingMask:0]);
    for (BOOL value : { YES, NO }) {
        EXPECT_NO_THROW_IN("shouldRasterize", [layer setShouldRasterize:value]);
        EXPECT_NO_THROW_IN("_web_setHidesFromScreenCapture", [layer _web_setHidesFromScreenCapture:value]);
    }
#if HAVE(SUPPORT_HDR_DISPLAY_APIS)
    for (CAToneMapMode mode : { CAToneMapModeIfSupported, CAToneMapModeNever })
        EXPECT_NO_THROW_IN("toneMapMode", [layer setToneMapMode:mode]);
#endif
    EXPECT_NO_THROW_IN("_web_clearContents", [layer _web_clearContents]);

#if HAVE(AVKIT)
    RetainPtr playerLayer = adoptNS([[WebAVPlayerLayer alloc] init]);
    for (auto gravity : { WebCore::MediaPlayerVideoGravity::Resize, WebCore::MediaPlayerVideoGravity::ResizeAspect, WebCore::MediaPlayerVideoGravity::ResizeAspectFill })
        EXPECT_NO_THROW_IN("videoGravity", [playerLayer setVideoGravity:WebCore::convertMediaPlayerToAVLayerVideoGravity(gravity).get()]);
#endif
}

// The setters that are barriered, as a control: if none of these threw, the way the test catches would be unproven.
// Not asserted: whether the OS throws is the question the barrier answers by catching. Reported, so a run on a new
// OS shows whether the barriers are still needed.
TEST(RemoteLayerTreeUnbarrieredSetters, ControlBarrieredSettersCanThrow)
{
    RetainPtr layer = adoptNS([[CALayer alloc] init]);
    bool positionThrew = false;
    @try {
        [layer setPosition:CGPointMake(std::numeric_limits<CGFloat>::quiet_NaN(), 0)];
    } @catch (NSException *) {
        positionThrew = true;
    }
    bool boundsThrew = false;
    @try {
        [layer setBounds:CGRectMake(0, 0, std::numeric_limits<CGFloat>::quiet_NaN(), 0)];
    } @catch (NSException *) {
        boundsThrew = true;
    }
    SAFE_PRINTF("control: position throws=%d bounds throws=%d\n", static_cast<int>(positionThrew), static_cast<int>(boundsThrew));
}

#undef EXPECT_NO_THROW_IN

} // namespace TestWebKitAPI

#endif // PLATFORM(COCOA)
