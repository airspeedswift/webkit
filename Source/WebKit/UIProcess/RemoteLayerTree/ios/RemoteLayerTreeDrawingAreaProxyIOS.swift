// Copyright (C) 2026 Apple Inc. All rights reserved.
//
// Redistribution and use in source and binary forms, with or without
// modification, are permitted provided that the following conditions
// are met:
// 1. Redistributions of source code must retain the above copyright
//    notice, this list of conditions and the following disclaimer.
// 2. Redistributions in binary form must reproduce the above copyright
//    notice, this list of conditions and the following disclaimer in the
//    documentation and/or other materials provided with the distribution.
//
// THIS SOFTWARE IS PROVIDED BY APPLE INC. AND ITS CONTRIBUTORS ``AS IS''
// AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO,
// THE IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR
// PURPOSE ARE DISCLAIMED. IN NO EVENT SHALL APPLE INC. OR ITS CONTRIBUTORS
// BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR
// CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF
// SUBSTITUTE GOODS OR SERVICES; LOSS OF USE, DATA, OR PROFITS; OR BUSINESS
// INTERRUPTION) HOWEVER CAUSED AND ON ANY THEORY OF LIABILITY, WHETHER IN
// CONTRACT, STRICT LIABILITY, OR TORT (INCLUDING NEGLIGENCE OR OTHERWISE)
// ARISING IN ANY WAY OUT OF THE USE OF THIS SOFTWARE, EVEN IF ADVISED OF
// THE POSSIBILITY OF SUCH DAMAGE.

#if WTF_PLATFORM_IOS_FAMILY

import WebKit_Internal

extension WebKit.RemoteLayerTreeDrawingAreaProxyIOS {
    @cxx
    @implementation
    @MainActor
    func displayNominalFramesPerSecond() -> WebCore.OptionalFramesPerSecond {
        guard let displayLinkHandler = displayLinkHandler() else {
            return .init()
        }
        return .init(displayLinkHandler.nominalFramesPerSecond())
    }

    @cxx
    @implementation
    override func scheduleDisplayRefreshCallbacks() {
        setNeedsDisplayRefreshCallbacksForDrawing(true)
        scheduleDisplayLinkAndSetFrameRate()
    }

    @cxx
    @implementation
    override func pauseDisplayRefreshCallbacks() {
        setNeedsDisplayRefreshCallbacksForDrawing(false)
        pauseDisplayLinkIfNeeded()
    }

    @cxx
    @implementation
    override func didRefreshDisplay() {
        page()?.didRefreshDisplay()

        if needsDisplayRefreshCallbacksForDrawing() && isDisplayRefreshRelevantForPreferredUpdateFrequency() {
            super.didRefreshDisplay()
        }

        if m_needsDisplayRefreshCallbacksForMonotonicAnimations {
            guard let page = page(), let displayID = Optional(fromCxx: page.displayID()) else {
                return
            }
            page.scrollingCoordinatorProxy()?.displayDidRefresh(displayID)
        }
    }

    @cxx
    @implementation
    func scheduleDisplayRefreshCallbacksForMonotonicAnimations() {
        m_needsDisplayRefreshCallbacksForMonotonicAnimations = true
        if !m_hasHighImpactMonotonicAnimations, let scrollingCoordinatorProxy = page()?.scrollingCoordinatorProxy() {
            m_hasHighImpactMonotonicAnimations = scrollingCoordinatorProxy.hasHighImpactMonotonicAnimations()
        }
        scheduleDisplayLinkAndSetFrameRate()
    }

    @cxx
    @implementation
    func highImpactMonotonicAnimationsWereRemoved() {
        guard m_hasHighImpactMonotonicAnimations else {
            return
        }

        if let scrollingCoordinatorProxy = page()?.scrollingCoordinatorProxy() {
            m_hasHighImpactMonotonicAnimations = scrollingCoordinatorProxy.hasHighImpactMonotonicAnimations()
        }
    }

    @cxx
    @implementation
    func pauseDisplayRefreshCallbacksForMonotonicAnimations() {
        m_needsDisplayRefreshCallbacksForMonotonicAnimations = false
        m_hasHighImpactMonotonicAnimations = false
        pauseDisplayLinkIfNeeded()
    }

    @cxx
    @implementation
    func wantsHighFrameRate() -> Bool {
        assert(!m_hasHighImpactMonotonicAnimations || m_needsDisplayRefreshCallbacksForMonotonicAnimations)
        return (m_hasHighImpactMonotonicAnimations && shouldUpdateMonotonicAnimationsAtHighFrameRate)
            || (needsDisplayRefreshCallbacksForDrawing() && shouldUpdatePageRenderingAtHighFrameRate)
    }

    @cxx
    @implementation
    func delegatedScrollingMode() -> WebCore.DelegatedScrollingMode {
        .DelegatedToNativeScrollView
    }

    @cxx
    @implementation
    @MainActor
    func isDisplayRefreshRelevantForPreferredUpdateFrequency() -> Bool {
        displayLinkHandler()?.isDisplayRefreshRelevantForPreferredUpdateFrequency() ?? false
    }

    @cxx
    @implementation
    @MainActor
    func startForcedDisplayRefreshWindow(_ interval: WTF.Seconds, _ duration: WTF.Seconds) {
        displayLinkHandler()?.startForcedDisplayRefreshWindow(withInterval: interval, duration: duration)
    }

    @cxx
    @implementation
    @MainActor
    func updateHighImpactMonotonicAnimations() {
        guard m_needsDisplayRefreshCallbacksForMonotonicAnimations else {
            return
        }
        if let scrollingCoordinatorProxy = page()?.scrollingCoordinatorProxy() {
            m_hasHighImpactMonotonicAnimations = scrollingCoordinatorProxy.hasHighImpactMonotonicAnimations()
        }
        if wantsHighFrameRate() != (displayLinkHandler()?.wantsHighFrameRate() ?? false) {
            scheduleDisplayLinkAndSetFrameRate()
        }
    }

    @cxx
    @implementation
    @MainActor
    func scheduleDisplayLinkAndSetFrameRate() {
        let displayLinkHandler = displayLinkHandler()
        displayLinkHandler?.setWantsHighFrameRate(wantsHighFrameRate())
        displayLinkHandler?.schedule()
    }

    @cxx
    @implementation
    @MainActor
    override func displayLinkWantsHighFrameRateForTesting() -> Bool {
        m_displayLinkHandler.get()?.wantsHighFrameRate() ?? false
    }

    @cxx
    @implementation
    @MainActor
    func pauseDisplayLinkIfNeeded() {
        if !needsDisplayRefreshCallbacksForDrawing() && !m_needsDisplayRefreshCallbacksForMonotonicAnimations {
            displayLinkHandler()?.pause()
        }
    }

    @cxx
    @implementation
    @MainActor
    func windowScreenDidChange(_ displayID: WebCore.PlatformDisplayID) {
        m_displayLinkHandler.get()?.windowScreenDidChange()
    }

    @cxx
    @implementation
    @MainActor
    override func setPreferredFramesPerSecond(_ connection: IPC.Connection, _ preferredFramesPerSecond: WebCore.FramesPerSecond) {
        guard webProcessHasConnection(connection) else {
            return
        }
        displayLinkHandler()?.setPreferredFramesPerSecond(preferredFramesPerSecond)
    }

    private var shouldUpdateMonotonicAnimationsAtHighFrameRate: Bool {
        page()?.preferences().threadedTimeBasedAnimationsAtHighFrameRateEnabled() ?? false
    }

    private var shouldUpdatePageRenderingAtHighFrameRate: Bool {
        guard let page = page() else {
            return false
        }
        return !page.preferences().preferPageRenderingUpdatesNear60FPSEnabled()
    }
}

private let displayLinkFramesPerSecond: WebCore.FramesPerSecond = 60

private struct ForcedDisplayRefreshState {
    var timer: Timer?
    var interval: Double = 0
    var deadline: Double = 0
}

private func monotonicNow() -> Double {
    WTF.MonotonicTime.now().secondsSinceEpoch().value()
}

@objc
@implementation
extension WKDisplayLinkHandler {
    @nonobjc
    private final let drawingAreaProxy: WebKit.WeakPtrRemoteLayerTreeDrawingAreaProxyIOS
    @nonobjc
    private final var displayLink: CADisplayLink?
    @nonobjc
    private final weak var screenForDisplayLink: UIScreen?
    @nonobjc
    private final var preferredFramesPerSecond = displayLinkFramesPerSecond
    @nonobjc
    private final var wantsHighFrameRateValue = false
    @nonobjc
    private final var currentUpdate = WebCore.DisplayUpdate(updateIndex: 0, updatesPerSecond: displayLinkFramesPerSecond)
    @nonobjc
    private final var forcedRefreshStateWhileDisplayIsNotUpdating = ForcedDisplayRefreshState()
    @nonobjc
    private final var lastDisplayLinkFireTime: Double = 0
    #if ENABLE_TIMER_DRIVEN_DISPLAY_REFRESH_FOR_TESTING
    @nonobjc
    private final var updateTimer: Timer?
    @nonobjc
    private final var overrideFrameRate: WebCore.FramesPerSecond?
    #endif

    init(drawingAreaProxy: WebKit.RemoteLayerTreeDrawingAreaProxyIOS) {
        self.drawingAreaProxy = WebKit.WeakPtrRemoteLayerTreeDrawingAreaProxyIOS(drawingAreaProxy, .Yes)
        super.init()
        // Note that CADisplayLink retains its target (self), so a call to -invalidate is needed on teardown.
        var createDisplayLink = true
        #if ENABLE_TIMER_DRIVEN_DISPLAY_REFRESH_FOR_TESTING
        let overrideRefreshRateValue = UserDefaults.standard.integer(forKey: "MainScreenRefreshRate")
        if overrideRefreshRateValue != 0 {
            overrideFrameRate = WebCore.FramesPerSecond(truncatingIfNeeded: overrideRefreshRateValue)
            createDisplayLink = false
        }
        #endif
        if createDisplayLink {
            makeDisplayLink()
        }
    }

    isolated deinit {
        assert(displayLink == nil)
    }

    func windowScreenDidChange() {
        guard let displayLink else {
            return
        }

        let screen = currentScreenForDisplayLink()
        if screenForDisplayLink === screen {
            return
        }

        if screenForDisplayLink == nil && screen === UIScreen.main {
            return
        }

        let wasPaused = displayLink.isPaused

        invalidate()

        makeDisplayLink()
        self.displayLink?.isPaused = wasPaused
    }

    func displayLinkFired(_ sender: CADisplayLink) {
        lastDisplayLinkFireTime = monotonicNow()
        drawingAreaProxy.get()?.didRefreshDisplay()
        currentUpdate = currentUpdate.nextUpdate()
    }

    func startForcedDisplayRefreshWindow(withInterval interval: WTF.Seconds, duration: WTF.Seconds) {
        forcedRefreshStateWhileDisplayIsNotUpdating.deadline = monotonicNow() + duration.value()

        if forcedRefreshStateWhileDisplayIsNotUpdating.interval == interval.value() {
            return
        }

        forcedRefreshStateWhileDisplayIsNotUpdating.timer?.invalidate()
        forcedRefreshStateWhileDisplayIsNotUpdating.timer = Timer.scheduledTimer(
            timeInterval: interval.value(),
            target: self,
            selector: #selector(forcedRefreshTimerFired),
            userInfo: nil,
            repeats: true
        )
        forcedRefreshStateWhileDisplayIsNotUpdating.interval = interval.value()
    }

    @objc
    private func forcedRefreshTimerFired() {
        if monotonicNow() >= forcedRefreshStateWhileDisplayIsNotUpdating.deadline {
            stopForcedDisplayRefresh()
            return
        }

        if !needsForcedDisplayRefresh {
            return
        }

        drawingAreaProxy.get()?.didRefreshDisplay()
        currentUpdate = currentUpdate.nextUpdate()
    }

    @nonobjc
    private final func stopForcedDisplayRefresh() {
        forcedRefreshStateWhileDisplayIsNotUpdating.timer?.invalidate()
        forcedRefreshStateWhileDisplayIsNotUpdating = ForcedDisplayRefreshState()
    }

    @nonobjc
    private final var needsForcedDisplayRefresh: Bool {
        if let displayLink, displayLink.isPaused {
            return false
        }

        if lastDisplayLinkFireTime == 0 {
            return true
        }

        let refreshInterval = forcedRefreshStateWhileDisplayIsNotUpdating.interval
        let expectedInterval = preferredFramesPerSecond != 0 ? 1.0 / Double(preferredFramesPerSecond) : refreshInterval
        return monotonicNow() - lastDisplayLinkFireTime >= max(refreshInterval, 2 * expectedInterval)
    }

    #if ENABLE_TIMER_DRIVEN_DISPLAY_REFRESH_FOR_TESTING
    @objc
    private func timerFired() {
        lastDisplayLinkFireTime = monotonicNow()
        drawingAreaProxy.get()?.didRefreshDisplay()
        currentUpdate = currentUpdate.nextUpdate()
    }
    #endif

    func invalidate() {
        if let displayLink {
            stopObservingRefreshRate(of: displayLink)
            displayLink.invalidate()
        }
        displayLink = nil

        // NSTimer retains its target, so this must be torn down here or the handler leaks.
        stopForcedDisplayRefresh()

        #if ENABLE_TIMER_DRIVEN_DISPLAY_REFRESH_FOR_TESTING
        updateTimer?.invalidate()
        updateTimer = nil
        #endif
    }

    func schedule() {
        displayLink?.isPaused = false
        #if ENABLE_TIMER_DRIVEN_DISPLAY_REFRESH_FOR_TESTING
        if updateTimer == nil, let overrideFrameRate {
            updateTimer = Timer.scheduledTimer(
                timeInterval: 1.0 / Double(overrideFrameRate),
                target: self,
                selector: #selector(timerFired),
                userInfo: nil,
                repeats: true
            )
        }
        #endif
    }

    func pause() {
        displayLink?.isPaused = true
        #if ENABLE_TIMER_DRIVEN_DISPLAY_REFRESH_FOR_TESTING
        updateTimer?.invalidate()
        updateTimer = nil
        #endif
    }

    func nominalFramesPerSecond() -> WebCore.FramesPerSecond {
        if let preferences = drawingAreaProxy.get()?.page()?.preferences(),
            preferences.webAnimationsCustomFrameRateEnabled() || !preferences.preferPageRenderingUpdatesNear60FPSEnabled()
        {
            let minimumRefreshInterval = WebKit.RemoteLayerTreeDrawingAreaProxyIOS.maximumRefreshRate(displayLink)
            if minimumRefreshInterval > 0 {
                return WebCore.FramesPerSecond((1.0 / minimumRefreshInterval).rounded())
            }
        }

        return displayLinkFramesPerSecond
    }

    func didChangeNominalFramesPerSecond() {
        guard let page = drawingAreaProxy.get()?.page(), let displayID = Optional(fromCxx: page.displayID()) else {
            return
        }
        page.windowScreenDidChange(displayID)
    }

    func setPreferredFramesPerSecond(_ preferredFramesPerSecond: WebCore.FramesPerSecond) {
        if self.preferredFramesPerSecond == preferredFramesPerSecond {
            return
        }

        self.preferredFramesPerSecond = preferredFramesPerSecond
        updateFrameRate()
    }

    func setWantsHighFrameRate(_ wantsHighFrameRate: Bool) {
        if wantsHighFrameRateValue == wantsHighFrameRate {
            return
        }

        wantsHighFrameRateValue = wantsHighFrameRate
        updateFrameRate()
    }

    func wantsHighFrameRate() -> Bool {
        wantsHighFrameRateValue
    }

    @nonobjc
    private final func updateFrameRate() {
        var effectiveFramesPerSecond = preferredFramesPerSecond
        let canHaveHighFrameRate = preferredFramesPerSecond >= displayLinkFramesPerSecond

        if canHaveHighFrameRate && wantsHighFrameRateValue {
            #if HAVE_CORE_ANIMATION_FRAME_RATE_RANGE
            let page = drawingAreaProxy.get()?.page()
            let preferPageRenderingUpdatesNear60FPSEnabled = page?.preferences().preferPageRenderingUpdatesNear60FPSEnabled() ?? true
            effectiveFramesPerSecond = WebKit.RemoteLayerTreeDrawingAreaProxyIOS.setHighFrameRateRange(
                displayLink,
                preferPageRenderingUpdatesNear60FPSEnabled
            )
            #else
            let maximumRefreshRate = WebKit.RemoteLayerTreeDrawingAreaProxyIOS.maximumRefreshRate(displayLink)
            effectiveFramesPerSecond = WebCore.FramesPerSecond(1.0 / maximumRefreshRate)
            displayLink?.preferredFramesPerSecond = Int(effectiveFramesPerSecond)
            #endif
        } else {
            displayLink?.preferredFramesPerSecond = Int(effectiveFramesPerSecond)
        }

        if currentUpdate.updatesPerSecond != effectiveFramesPerSecond {
            currentUpdate = WebCore.DisplayUpdate(updateIndex: 0, updatesPerSecond: effectiveFramesPerSecond)
        }
    }

    func isDisplayRefreshRelevantForPreferredUpdateFrequency() -> Bool {
        currentUpdate.relevantForUpdateFrequency(preferredFramesPerSecond)
    }

    @nonobjc
    private final func currentScreenForDisplayLink() -> UIScreen? {
        drawingAreaProxy.get()?.screenForDisplayLink()
    }

    @nonobjc
    private final func makeDisplayLink() {
        assert(displayLink == nil)

        screenForDisplayLink = currentScreenForDisplayLink()

        let displayLink: CADisplayLink?
        if let screenForDisplayLink {
            displayLink = screenForDisplayLink.displayLink(withTarget: self, selector: #selector(displayLinkFired(_:)))
        } else {
            displayLink = CADisplayLink(target: self, selector: #selector(displayLinkFired(_:)))
        }
        self.displayLink = displayLink

        guard let displayLink else {
            return
        }
        displayLink.add(to: .main, forMode: .common)
        startObservingRefreshRate(of: displayLink)
        displayLink.isPaused = true
    }
}

#endif // WTF_PLATFORM_IOS_FAMILY
