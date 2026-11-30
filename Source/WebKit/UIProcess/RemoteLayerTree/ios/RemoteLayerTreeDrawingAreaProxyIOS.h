/*
 * Copyright (C) 2022 Apple Inc. All rights reserved.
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

#include "RemoteLayerTreeDrawingAreaProxy.h"

#if PLATFORM(IOS_FAMILY)

OBJC_CLASS CADisplayLink;
OBJC_CLASS UIScreen;
OBJC_CLASS WKDisplayLinkHandler;

namespace WebKit {

class SWIFT_PRIVATE_FILEID("WebKit/RemoteLayerTreeDrawingAreaProxyIOS.swift") __attribute__((swift_attr("~Sendable"))) RemoteLayerTreeDrawingAreaProxyIOS final : public RemoteLayerTreeDrawingAreaProxy {
    WTF_MAKE_TZONE_ALLOCATED(RemoteLayerTreeDrawingAreaProxyIOS);
    WTF_MAKE_NONCOPYABLE(RemoteLayerTreeDrawingAreaProxyIOS);
    WTF_OVERRIDE_DELETE_FOR_CHECKED_PTR(RemoteLayerTreeDrawingAreaProxyIOS);
public:
    static Ref<RemoteLayerTreeDrawingAreaProxyIOS> create(WebPageProxy&, WebProcessProxy&);
    virtual ~RemoteLayerTreeDrawingAreaProxyIOS();

    bool isRemoteLayerTreeDrawingAreaProxyIOS() const final { return true; }

    void scheduleDisplayRefreshCallbacksForMonotonicAnimations();
    void pauseDisplayRefreshCallbacksForMonotonicAnimations();
    void highImpactMonotonicAnimationsWereRemoved();
    void updateHighImpactMonotonicAnimations();

    void startForcedDisplayRefreshWindow(Seconds interval, Seconds duration);

    UIView *viewWithLayerIDForTesting(WebCore::PlatformLayerIdentifier) const;

    // For WKDisplayLinkHandler: PageClient, CAFrameRateRangeUtilities.h and the display link's maximum refresh rate
    // are not visible to Swift.
    UIScreen *screenForDisplayLink() const;
    static double maximumRefreshRate(CADisplayLink *);
#if HAVE(CORE_ANIMATION_FRAME_RATE_RANGE)
    static WebCore::FramesPerSecond setHighFrameRateRange(CADisplayLink *, bool preferPageRenderingUpdatesNear60FPSEnabled);
#endif

private:
    RemoteLayerTreeDrawingAreaProxyIOS(WebPageProxy&, WebProcessProxy&);

    WebCore::DelegatedScrollingMode delegatedScrollingMode() const override;

    Ref<RemoteScrollingCoordinatorProxy> createScrollingCoordinatorProxy() const override;

    void setPreferredFramesPerSecond(IPC::Connection&, WebCore::FramesPerSecond) override;
    void scheduleDisplayRefreshCallbacks() override;
    void pauseDisplayRefreshCallbacks() override;
    void scheduleDisplayLinkAndSetFrameRate();
    bool wantsHighFrameRate() const;
    void pauseDisplayLinkIfNeeded();

    void didRefreshDisplay() override;

    void didCommitLayerTree(IPC::Connection&, const RemoteLayerTreeTransaction&, const RemoteScrollingCoordinatorTransaction&, const std::optional<MainFrameData>&, const TransactionID&) override;

    void windowScreenDidChange(WebCore::PlatformDisplayID) override;

    std::optional<WebCore::FramesPerSecond> displayNominalFramesPerSecond() override;
    bool displayLinkWantsHighFrameRateForTesting() const override;

    WKDisplayLinkHandler *displayLinkHandler();
    // DrawingAreaProxy::webProcessProxy() is protected, which Swift sees as private.
    bool webProcessHasConnection(IPC::Connection&) const;
    bool isDisplayRefreshRelevantForPreferredUpdateFrequency();

    // RemoteLayerTreeDrawingAreaProxy's protected members are visible only from its own Swift file.
    bool needsDisplayRefreshCallbacksForDrawing() const { return m_needsDisplayRefreshCallbacksForDrawing; }
    void setNeedsDisplayRefreshCallbacksForDrawing(bool needsCallbacks) { m_needsDisplayRefreshCallbacksForDrawing = needsCallbacks; }

    const RetainPtr<WKDisplayLinkHandler> m_displayLinkHandler;

    bool m_needsDisplayRefreshCallbacksForMonotonicAnimations { false };
    bool m_hasHighImpactMonotonicAnimations { false };
} DERIVED_CLASS_SWIFT_SHARED_REFERENCE(.ref, .deref);

using WeakPtrRemoteLayerTreeDrawingAreaProxyIOS = WeakPtr<RemoteLayerTreeDrawingAreaProxyIOS>;

} // namespace WebKit

#ifdef __OBJC__

NS_HEADER_AUDIT_BEGIN(nullability, sendability)

NS_SWIFT_UI_ACTOR
@interface WKDisplayLinkHandler : NSObject

- (instancetype)initWithDrawingAreaProxy:(WebKit::RemoteLayerTreeDrawingAreaProxyIOS&)drawingAreaProxy NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;

- (void)windowScreenDidChange;
- (void)displayLinkFired:(CADisplayLink *)sender;
- (void)invalidate;
- (void)schedule;
- (void)pause;
- (WebCore::FramesPerSecond)nominalFramesPerSecond;
- (void)startForcedDisplayRefreshWindowWithInterval:(Seconds)interval duration:(Seconds)duration;
- (void)didChangeNominalFramesPerSecond;

// The methods setPreferredFramesPerSecond and setWantsHighFrameRate provide the data that
// will let WKDisplayLinkHandler compute the effective frames per second for its managed
// CADisplayLink. The value provided by setPreferredFramesPerSecond identify the frames
// per second wanted by default and dictated by the Web process according to, for instance,
// low-power mode and the "Prefer Page Rendering Updates near 60fps" setting. That value can
// be overridden temporarily by setWantsHighFrameRate to opt into the maximum frames per second
// supported by the display link for things like high-performance animations.
- (void)setPreferredFramesPerSecond:(WebCore::FramesPerSecond)preferredFramesPerSecond;
- (BOOL)wantsHighFrameRate;
- (void)setWantsHighFrameRate:(BOOL)wantsHighFrameRate;
- (BOOL)isDisplayRefreshRelevantForPreferredUpdateFrequency;

@end

// Key-value observation passes a context pointer, which Swift cannot compare without an unsafe pointer.
@interface WKDisplayLinkHandler (RefreshRateObservation)
- (void)startObservingRefreshRateOfDisplayLink:(CADisplayLink *)displayLink;
- (void)stopObservingRefreshRateOfDisplayLink:(CADisplayLink *)displayLink;
@end

NS_HEADER_AUDIT_END(nullability, sendability)

#endif // __OBJC__

SPECIALIZE_TYPE_TRAITS_BEGIN(WebKit::RemoteLayerTreeDrawingAreaProxyIOS)
    static bool isType(const WebKit::DrawingAreaProxy& proxy) { return proxy.isRemoteLayerTreeDrawingAreaProxyIOS(); }
SPECIALIZE_TYPE_TRAITS_END()

#endif // PLATFORM(IOS_FAMILY)
