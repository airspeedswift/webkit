// Copyright (C) 2022-2025 Apple Inc. All rights reserved.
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

#if WTF_PLATFORM_MAC

import QuartzCore
import WebKit_Internal
internal import pal.spi.mac.NSScrollerImpSPI

extension WebKit.RemoteLayerTreeDrawingAreaProxyMac {
    @cxx
    @implementation
    func delegatedScrollingMode() -> WebCore.DelegatedScrollingMode {
        .DelegatedToWebKit
    }

    // MARK: Delegated page scaling

    @cxx
    @implementation
    func usesDelegatedPageScaling() -> Bool {
        page()?.delegatesScalingToUIProcess() ?? false
    }

    private func isScrolledContentsLayer(_ layerID: WebCore.PlatformLayerIdentifier) -> Bool {
        Optional(fromCxx: scrolledContentsLayerID())?.isEqual(layerID) ?? false
    }

    @cxx
    @implementation
    override func ownsTransformOfLayer(_ layerID: WebCore.PlatformLayerIdentifier) -> Bool {
        // This is the one layer whose transform is the page scale instead of page content.
        guard usesDelegatedPageScaling(), isScrolledContentsLayer(layerID) else {
            return false
        }

        // Not the same as a gesture being in flight; didCommitLayerTree() installs an override for the committed
        // scale too.
        return Optional(fromCxx: m_delegatedZoomAppliedScale) != nil
    }

    @cxx
    @implementation
    override func ownsPositionOfLayer(_ layerID: WebCore.PlatformLayerIdentifier) -> Bool {
        guard usesDelegatedPageScaling(), isScrolledContentsLayer(layerID) else {
            return false
        }

        // The scrolling thread writes the right position here, but the web process's committed one is unscaled,
        // since RenderLayerCompositor uses -scrollPosition and normally has the page scale baked in below.
        return Optional(fromCxx: m_delegatedZoomAppliedScale) != nil
    }

    @cxx
    @implementation
    func uiProcessOwnsScrolledContentsLayerPosition() -> Bool {
        Optional(fromCxx: m_transientZoomScale) != nil || Optional(fromCxx: m_delegatedZoomCommittedScale) != nil
            || Optional(fromCxx: m_delegatedZoomTargetScrollPosition) != nil
    }

    // MARK: View state

    @cxx
    @implementation
    func viewIsBecomingVisible() {
        m_shouldLogNextObserverChange = true
        m_shouldLogNextDisplayRefresh = true
    }

    @cxx
    @implementation
    func viewIsBecomingInvisible() {
        m_shouldLogNextObserverChange = false
        m_shouldLogNextDisplayRefresh = false
    }

    @cxx
    @implementation
    override func dispatchSetObscuredContentInsets() {
        page()?.dispatchSetObscuredContentInsets()
    }

    // MARK: Banners

    @cxx
    @implementation
    func layoutBannerLayers(_ transaction: borrowing WebKit.RemoteLayerTreeTransaction) {
        guard let webPageProxy = page() else {
            return
        }

        let headerBannerLayer = self.headerBannerLayer().get()
        let footerBannerLayer = self.footerBannerLayer().get()
        if headerBannerLayer == nil && footerBannerLayer == nil {
            return
        }

        var totalContentsHeight = Float(transaction.contentsSize().height())

        guard let scrollingCoordinatorProxy = webPageProxy.scrollingCoordinatorProxy() else {
            preconditionFailure("a page with banner layers has a scrolling coordinator")
        }
        let topInset = scrollingCoordinatorProxy.obscuredContentInsets()[.Top]
        let width = Float(size().width())
        let scrollPosition = scrollingCoordinatorProxy.currentMainFrameScrollPosition()

        if let headerBannerLayer {
            let headerHeight = headerBannerLayer.frame.size.height
            totalContentsHeight = Float(CGFloat(totalContentsHeight) + headerHeight)
            let y = WebCore.LocalFrameView.yPositionForHeaderLayer(scrollPosition, topInset)
            Self.layoutBannerLayer(headerBannerLayer, y, width)
        }

        if let footerBannerLayer {
            let footerHeight = footerBannerLayer.frame.size.height
            totalContentsHeight = Float(CGFloat(totalContentsHeight) + footerBannerLayer.frame.size.height)
            let y = WebCore.LocalFrameView.yPositionForFooterLayer(scrollPosition, topInset, totalContentsHeight, Float(footerHeight))
            Self.layoutBannerLayer(footerBannerLayer, y, width)
        }
    }

    private static func layoutBannerLayer(_ bannerLayer: CALayer, _ y: Float, _ width: Float) {
        if bannerLayer.frame.origin.y == CGFloat(y) && bannerLayer.frame.size.width == CGFloat(width) {
            return
        }
        CATransaction.begin()
        CATransaction.setAnimationDuration(0)
        CATransaction.setDisableActions(true)
        bannerLayer.frame = CGRect(x: 0, y: CGFloat(y), width: CGFloat(width), height: bannerLayer.frame.size.height)
        CATransaction.commit()
    }

    // MARK: Commits

    @cxx
    @implementation
    func didCommitMainFrameLayerTree(_ mainFrameCommitData: WebKit.MainFrameData, _ transactionID: WebKit.TransactionID) {
        let page = page()

        m_pageScalingLayerID = mainFrameCommitData.pageScalingLayerID
        m_pageScrollingLayerID = mainFrameCommitData.scrolledContentsLayerID
        m_scrolledContentsLayerID = mainFrameCommitData.scrolledContentsLayerID
        m_mainFrameClipLayerID = mainFrameCommitData.mainFrameClipLayerID

        // iOS does this from -[WKWebView _didCommitLayerTree:]. Without it the parameters stay zero on macOS, which
        // drops the layout viewport's minimum size and pins its origin to the top of the document, breaking sticky.
        if let page, usesDelegatedPageScaling() {
            _ = page.updateLayoutViewportParameters(mainFrameCommitData)
        }

        // Re-apply on every commit, since the web process re-rasterizes during the gesture and those commits would
        // otherwise drop us back to the committed scale.
        if let transientZoomScale = Optional(fromCxx: m_transientZoomScale) {
            if usesDelegatedPageScaling() {
                applyDelegatedZoomToLayer(
                    transientZoomScale,
                    Optional(fromCxx: m_transientZoomOriginInVisibleRect) ?? WebCore.FloatPoint()
                )
            } else {
                applyTransientZoomToLayer()
            }
        } else if usesDelegatedPageScaling() {
            // No gesture in flight, but still re-assert the scale every commit, using what the web process just
            // reported so that resets clear it.
            var scaleToApply = mainFrameCommitData.pageScaleFactor
            m_pageScaleFactorFromLastCommit = mainFrameCommitData.pageScaleFactor
            if let committedScale = Optional(fromCxx: m_delegatedZoomCommittedScale) {
                // Keep showing the committed scale while the hold lasts, so an in-flight commit can't move the layer.
                scaleToApply = committedScale

                if WebKit.scalesAreEssentiallyEqual(Float(mainFrameCommitData.pageScaleFactor), Float(committedScale)) {
                    clearDelegatedZoomCommittedScale()
                } else {
                    m_commitsSinceCommittingDelegatedZoom &+= 1
                    if m_commitsSinceCommittingDelegatedZoom > Self.maxCommitsToHoldDelegatedZoomScale {
                        clearDelegatedZoomCommittedScale()
                    }
                }
            }

            reassertDelegatedZoom(scaleToApply)

            // The tree scales this layer's position by the same scale, so it has to agree with the transform, or
            // scroll offsets get scaled with nothing compensating for it. Use scaleToApply, not the commit value.
            page?.scrollingCoordinatorProxy()?.setDelegatedPageScaleFactor(Float(scaleToApply))
        } else if let transactionIDAfterEndingTransientZoom = Optional(fromCxx: m_transactionIDAfterEndingTransientZoom),
            transactionID.greaterThanOrEqualSameProcess(transactionIDAfterEndingTransientZoom)
        {
            removeTransientZoomFromLayer()
            m_transactionIDAfterEndingTransientZoom = .init()
        }

        reassertLayoutViewportAfterCommit()

        guard let webPageProxy = page, let scrollingCoordinatorProxy = webPageProxy.scrollingCoordinatorProxy() else {
            preconditionFailure("a page that commits a main frame layer tree has a scrolling coordinator")
        }
        let usesOverlayScrollbars = scrollingCoordinatorProxy.overlayScrollbarsEnabled()
        let newScrollbarStyle: WebCore.ScrollbarStyle = usesOverlayScrollbars ? .Overlay : .AlwaysVisible
        if Optional(fromCxx: m_scrollbarStyle) != newScrollbarStyle {
            m_scrollbarStyle = .init(newScrollbarStyle)
            WebCore.DeprecatedGlobalSettings.setUsesOverlayScrollbars(usesOverlayScrollbars)

            WebCore.ScrollerStyle.setUseOverlayScrollbars(usesOverlayScrollbars)

            NSScrollerImpPair._updateAllScrollerImpPairs(forNewRecommendedScrollerStyle: usesOverlayScrollbars ? .overlay : .legacy)
        }

        webPageProxy.setScrollPerformanceDataCollectionEnabled(scrollingCoordinatorProxy.scrollingPerformanceTestingEnabled())
    }

    // In case the presentation update callback never arrives. Deliberately generous, since releasing the scale
    // too early is the bug we're guarding against.
    private static let maxCommitsToHoldDelegatedZoomScale: CUnsignedInt = 60

    private func clearDelegatedZoomCommittedScale() {
        m_delegatedZoomCommittedScale = .init()
        m_delegatedZoomCommittedScrollPosition = .init()
        m_commitsSinceCommittingDelegatedZoom = 0
    }

    // MARK: Layout viewport

    @cxx
    @implementation
    func updateLayoutViewportForScroll(_ isStableState: WebKit.RemoteLayerTreeDrawingAreaProxyMac.IsStableState) {
        guard usesDelegatedPageScaling() else {
            return
        }

        // A magnify gesture already drives updates from adjustTransientZoom(), at its own scale.
        if Optional(fromCxx: m_transientZoomScale) != nil {
            return
        }

        guard let page = page() else {
            return
        }

        let scale = Optional(fromCxx: m_delegatedZoomAppliedScale) ?? 1

        // At unity the layout viewport is just the unobscured rect, and the web process keeps that up to date itself.
        let unityScaleEpsilon = 0.0001
        if scale <= 0 || WTF.areEssentiallyEqual(scale, 1, unityScaleEpsilon) {
            return
        }

        guard let scrollingCoordinatorProxy = page.scrollingCoordinatorProxy() else {
            return
        }

        if m_isSendingVisibleContentRectUpdate || scrollingCoordinatorProxy.isCommittingScrollingTreeState() {
            return
        }

        sendVisibleContentRectUpdate(scale, isStableState)
    }

    @cxx
    @implementation
    func reassertLayoutViewportAfterCommit() {
        guard usesDelegatedPageScaling(), let page = page() else {
            return
        }

        let scale = page.displayedContentScale()
        if scale <= 0 || Optional(fromCxx: m_transientZoomScale) == nil {
            return
        }

        let wasSendingVisibleContentRectUpdate = m_isSendingVisibleContentRectUpdate
        m_isSendingVisibleContentRectUpdate = true
        defer {
            m_isSendingVisibleContentRectUpdate = wasSendingVisibleContentRectUpdate
        }
        page.adjustLayersForLayoutViewport(page.unobscuredContentRect().location(), page.unconstrainedLayoutViewportRect(), scale)
    }

    @cxx
    @implementation
    func sendVisibleContentRectUpdate(_ scale: Double, _ isStableState: WebKit.RemoteLayerTreeDrawingAreaProxyMac.IsStableState) {
        guard let page = page(), let scrollingCoordinatorProxy = page.scrollingCoordinatorProxy() else {
            return
        }

        // adjustLayersForLayoutViewport() below repositions layers under the scrolling tree lock, and that makes the
        // tree emit a scroll update on this thread, which comes back through updateLayoutViewportForScroll(). Set for
        // the whole function so the reentrant call bails out before it reads the tree and deadlocks.
        let wasSendingVisibleContentRectUpdate = m_isSendingVisibleContentRectUpdate
        m_isSendingVisibleContentRectUpdate = true
        defer {
            m_isSendingVisibleContentRectUpdate = wasSendingVisibleContentRectUpdate
        }

        // Take the origin from the scrolling tree and let WebCore do the obscured inset math; the insets move with
        // the scroll position, so computing it here from the view size wouldn't work.
        var visibleContentRect = scrollingCoordinatorProxy.computeVisibleContentRect()
        let obscuredInsets = scrollingCoordinatorProxy.obscuredContentInsets()

        // The transform is a pure scale, so the gesture origin is anchored by moving the scroll position. The tree,
        // the layout viewport and the web process all have to agree on this value.
        let origin =
            Optional(fromCxx: m_transientZoomOriginInVisibleRect) ?? Optional(fromCxx: m_delegatedZoomOriginInVisibleRect)
            ?? WebCore.FloatPoint()
        var anchoredScrollPosition = scrollPositionAnchoringGestureOrigin(scale, origin)

        // Size comes from the view, not from that rect. The web process recomputes the layout viewport from what we
        // send, so scaling it again every frame compounds and collapses the viewport mid-gesture.
        var viewportSize = WebCore.FloatSize(size())
        Self.removeInsets(obscuredInsets, from: &viewportSize)

        let inverseScale = Float(1.0 / scale)

        // scrollPositionAnchoringGestureOrigin() already clamps what it synthesizes, so this only bounds the tree's
        // own live position.
        anchoredScrollPosition = constrainScrollPositionForScale(scale, anchoredScrollPosition)

        visibleContentRect.setLocation(anchoredScrollPosition)

        var unobscuredContentRect = visibleContentRect
        unobscuredContentRect.setSize(unobscuredViewportSize().scaled(inverseScale))

        // The exposed rect is the full view, including the obscured areas the unobscured rect leaves out.
        var exposedContentRect = unobscuredContentRect
        exposedContentRect.setSize(WebCore.FloatSize(size()).scaled(inverseScale))

        let layoutViewportRect = page.computeLayoutViewportRect(
            unobscuredContentRect,
            unobscuredContentRect,
            page.layoutViewportRect(),
            scale,
            .ConstrainedToDocumentRect
        )

        // The view is unstable while the gesture is in flight, which keeps the web process from laying out
        // synchronously every frame. The update at the end of the gesture is stable.
        var viewStability = WebKit.ViewStabilityFlags()
        if isStableState == .No {
            viewStability.add(WebKit.ViewStabilityFlags(WebKit.ViewStabilityFlag.ScrollViewInteracting))
        }

        // Unscaled, since this is in scroll view coordinates. The resize event and window.inner* are sized from it
        // and shouldn't change as the page zooms, see LocalFrameView::sizeForResizeEvent().
        let unobscuredRectInViewCoordinates = WebCore.FloatRect(unobscuredContentRect.location(), viewportSize)

        let visibleContentRectUpdateInfo = WebKit.VisibleContentRectUpdateInfo(
            exposedContentRect,
            unobscuredContentRect,
            WebCore.FloatBoxExtent(), // contentInsets
            unobscuredRectInViewCoordinates,
            unobscuredContentRect, // unobscuredContentRectRespectingInputViewBounds
            layoutViewportRect,
            obscuredInsets,
            WebCore.FloatBoxExtent(), // unobscuredSafeAreaInsets
            scale,
            viewStability,
            false, // isFirstUpdateForNewViewSize
            false, // allowShrinkToFit
            false, // enclosedInScrollableAncestorView
            false, // needsScrollend
            WebCore.VelocityData(),
            lastCommittedMainFrameLayerTreeTransactionID()
        )

        WebKit.LogChannel.VisibleRects().debugLog
            .log(
                "RemoteLayerTreeDrawingAreaProxyMac::sendVisibleContentRectUpdate \(visibleContentRectUpdateInfo.dump().description)"
            )

        // The web process keeps only the newest pending update and refreshes plugin transforms only on a stable one,
        // so an unstable repeat of the last stable update is not sent. Layers are still adjusted.
        if page.isRedundantUnstableVisibleContentRectUpdate(visibleContentRectUpdateInfo) {
            WebKit.LogChannel.VisibleRects().debugLog
                .log(
                    "RemoteLayerTreeDrawingAreaProxyMac::sendVisibleContentRectUpdate skipping unstable update equal to the last stable update"
                )
            if uiProcessOwnsScrolledContentsLayerPosition() {
                page.adjustLayersForLayoutViewport(
                    page.unobscuredContentRect().location(),
                    page.unconstrainedLayoutViewportRect(),
                    page.displayedContentScale()
                )
            }
            return
        }

        if uiProcessOwnsScrolledContentsLayerPosition() {
            _ = page.updateVisibleContentRectsAndAdjustLayers(visibleContentRectUpdateInfo, isStableState == .Yes)
        } else {
            page.updateVisibleContentRects(visibleContentRectUpdateInfo, isStableState == .Yes)
        }
    }

    private static func removeInsets(_ insets: WebCore.FloatBoxExtent, from size: inout WebCore.FloatSize) {
        size.expand(-(insets[.Left] + insets[.Right]), -(insets[.Top] + insets[.Bottom]))
    }

    // MARK: Delegated zoom geometry

    @cxx
    @implementation
    func scrollPositionAnchoringGestureOrigin(_ scale: Double, _ originInVisibleRect: WebCore.FloatPoint) -> WebCore.FloatPoint {
        guard let scrollingCoordinatorProxy = page()?.scrollingCoordinatorProxy() else {
            return WebCore.FloatPoint()
        }

        // A zoom that picked its own destination has no origin to anchor; see m_delegatedZoomTargetScrollPosition.
        if let targetScrollPosition = Optional(fromCxx: m_delegatedZoomTargetScrollPosition) {
            return constrainScrollPositionForScale(scale, targetScrollPosition)
        }

        let currentScrollPosition = scrollingCoordinatorProxy.currentMainFrameScrollPosition()

        if let committedScrollPosition = Optional(fromCxx: m_delegatedZoomCommittedScrollPosition),
            Optional(fromCxx: m_transientZoomScale) == nil,
            currentScrollPosition == m_delegatedZoomCommittedTreeScrollPosition
        {
            return committedScrollPosition
        }

        guard let initialScale = Optional(fromCxx: m_delegatedZoomInitialScale), scale > 0, initialScale > 0 else {
            return currentScrollPosition
        }

        // Solve (p - scroll) * scale == origin for scroll, where p is the content point under the initial origin.
        // Unscaled content coordinates. The origin follows the gesture's centroid, so a moving pinch also pans.
        let initialOrigin = m_delegatedZoomInitialOriginInVisibleRect.scaled(1 / Float(initialScale))
        let origin = originInVisibleRect.scaled(1 / Float(scale))
        let scrollPosition = WebCore.FloatPoint(
            m_delegatedZoomInitialScrollPosition.x() + initialOrigin.x() - origin.x(),
            m_delegatedZoomInitialScrollPosition.y() + initialOrigin.y() - origin.y()
        )

        // This positions the scrolled-contents layer and is also what sendVisibleContentRectUpdate() gives the
        // scrolling tree and the web process
        return constrainScrollPositionForScale(scale, scrollPosition)
    }

    @cxx
    @implementation
    func unobscuredViewportSize() -> WebCore.FloatSize {
        guard let scrollingCoordinatorProxy = page()?.scrollingCoordinatorProxy() else {
            return WebCore.FloatSize()
        }

        // Leaves out the space the scrollbars take, like ScrollView::sizeForUnobscuredContent() does in the web
        // process. The tree's value is in view coordinates, so it doesn't move with the zoom.
        let sizeForVisibleContent = scrollingCoordinatorProxy.sizeForVisibleContent()
        var viewportSize = sizeForVisibleContent.isEmpty() ? WebCore.FloatSize(size()) : sizeForVisibleContent

        Self.removeInsets(scrollingCoordinatorProxy.obscuredContentInsets(), from: &viewportSize)
        return viewportSize
    }

    @cxx
    @implementation
    func constrainScrollPositionForScale(_ scale: Double, _ scrollPosition: WebCore.FloatPoint) -> WebCore.FloatPoint {
        if Optional(fromCxx: m_transientZoomScale) != nil {
            return scrollPosition
        }

        return scrollPositionConstrainedToDocument(scale, scrollPosition)
    }

    @cxx
    @implementation
    func scrollPositionConstrainedToDocument(_ scale: Double, _ scrollPosition: WebCore.FloatPoint) -> WebCore.FloatPoint {
        guard let scrollingCoordinatorProxy = page()?.scrollingCoordinatorProxy(), scale > 0 else {
            return scrollPosition
        }

        // Unscaled, so the viewport grows as the scale falls. Idempotent, since the bounds come from the sizes alone.
        let inverseScale = Float(1.0 / scale)
        let unobscuredViewportAtScale = WebCore.FloatRect(scrollPosition, unobscuredViewportSize().scaled(inverseScale))
        let constrainedScrollPosition = WebCore.ScrollableArea.constrainScrollPositionForOverhang(
            WebCore.LayoutRect(unobscuredViewportAtScale),
            WebCore.LayoutSize(scrollingCoordinatorProxy.totalContentsSize()),
            WebCore.LayoutPoint(scrollPosition),
            WebCore.LayoutPoint(scrollingCoordinatorProxy.scrollOrigin()),
            scrollingCoordinatorProxy.headerHeight(),
            scrollingCoordinatorProxy.footerHeight()
        )
        return WebCore.FloatPoint(constrainedScrollPosition.x().toFloat(), constrainedScrollPosition.y().toFloat())
    }

    // Has to match what ScrollingTreeFrameScrollingNodeMac::repositionScrollingLayers() writes for the same scale
    // and scroll position, or the page jumps as the override comes and goes.
    @cxx
    @implementation
    func scrolledContentsLayerPositionForScale(_ scale: Double, _ scrollPosition: WebCore.FloatPoint) -> WebCore.FloatPoint {
        guard let scrollingCoordinatorProxy = page()?.scrollingCoordinatorProxy() else {
            return WebCore.FloatPoint()
        }

        let rootContentsLayerPosition = WebCore.LocalFrameView.positionForRootContentLayer(
            scrollPosition,
            WebCore.FloatPoint(scrollingCoordinatorProxy.scrollOrigin()),
            scrollingCoordinatorProxy.obscuredContentInsets(),
            Float(scrollingCoordinatorProxy.headerHeight())
        )
        return WebCore.LocalFrameView.scrolledContentsLayerPositionForDelegatedPageScale(
            scrollPosition,
            Float(scale),
            rootContentsLayerPosition
        )
    }

    // MARK: Delegated zoom snap back

    @cxx
    @implementation
    func sendVisibleContentRectUpdateAfterSnapBack() {
        guard let update = Optional(fromCxx: m_visibleContentRectUpdateAfterSnapBack) else {
            return
        }
        m_visibleContentRectUpdateAfterSnapBack = .init()

        guard let scrollingCoordinatorProxy = page()?.scrollingCoordinatorProxy() else {
            return
        }

        let landsOnTargetScrollPosition =
            scrollingCoordinatorProxy.currentMainFrameScrollPosition() == update.treeScrollPositionWhenCommitted

        do {
            let previousTargetScrollPosition = m_delegatedZoomTargetScrollPosition
            m_delegatedZoomTargetScrollPosition = landsOnTargetScrollPosition ? .init(update.scrollPosition) : .init()
            defer {
                m_delegatedZoomTargetScrollPosition = previousTargetScrollPosition
            }
            sendVisibleContentRectUpdate(update.scale, .Yes)
        }

        if let rootScrollingNodeID = Optional(fromCxx: update.rootScrollingNodeID) {
            removeCommittingTransientZoomDeferralAfterNextPresentationUpdate(rootScrollingNodeID)
        }
    }

    @cxx
    @implementation
    func dropVisibleContentRectUpdateAfterSnapBack() {
        let update = Optional(fromCxx: m_visibleContentRectUpdateAfterSnapBack)
        m_visibleContentRectUpdateAfterSnapBack = .init()
        guard let rootScrollingNodeID = update.flatMap({ Optional(fromCxx: $0.rootScrollingNodeID) }) else {
            return
        }

        page()?.scrollingCoordinatorProxy()?
            .removeWheelEventTestCompletionDeferralForReason(.init(rootScrollingNodeID), .CommittingTransientZoom)
    }

    // MARK: Transient zoom

    @cxx
    @implementation
    func updateZoomTransactionID() {
        m_transactionIDAfterEndingTransientZoom = .init(nextMainFrameLayerTreeTransactionID())
    }

    @cxx
    @implementation
    func applyTransientZoomToLayer() {
        guard let scale = Optional(fromCxx: m_transientZoomScale),
            let originInLayerForPageScale = Optional(fromCxx: m_transientZoomOriginInLayerForPageScale),
            let originInVisibleRect = Optional(fromCxx: m_transientZoomOriginInVisibleRect)
        else {
            preconditionFailure("a transient zoom has a scale and both origins")
        }

        guard let layerForPageScale = remoteLayerTreeHost().layerForID(pageScalingLayerID()).get() else {
            return
        }

        let transform = Self.zoomTransform(
            scale: scale,
            translationX: Double(originInLayerForPageScale.x()),
            translationY: Double(originInLayerForPageScale.y())
        )

        let clipLayer = remoteLayerTreeHost().layerForID(mainFrameClipLayerID()).get()
        let scrolledContentsLayer = remoteLayerTreeHost().layerForID(scrolledContentsLayerID()).get()

        let scaleForClipLayerAdjustment = max(1.0, scale)
        let clipLayerPosition = WebCore.FloatPoint(clipLayer?.position ?? .zero)
        let clipLayerZoomOrigin = clipLayerPosition + originInVisibleRect
        let transientClipLayerFrame = WebCore.scaledRectAtOrigin(
            WebCore.FloatRect(clipLayer?.frame ?? .zero),
            Float(scaleForClipLayerAdjustment),
            clipLayerZoomOrigin
        )
        // Instead of deriving a position relative to the scrolled contents layer, we use this as an additive offset.
        // Otherwise, transient zoom and scrolling try to stomp over the same property in every frame.
        let scrolledContentsCorrection = clipLayerPosition - transientClipLayerFrame.location()

        // Each message goes through the exception barrier. The first message that throws ends the sequence.
        installAnimations: do {
            let animationWithScale = Self.fillForwardsAnimation(keyPath: "transform", value: NSValue(caTransform3D: transform))
            guard WKRemoteLayerTreeBarrierRemoveAnimation(layerForPageScale, Self.transientZoomAnimationKey),
                WKRemoteLayerTreeBarrierAddAnimation(layerForPageScale, animationWithScale, Self.transientZoomAnimationKey)
            else {
                break installAnimations
            }

            if let clipLayer {
                let positionAnimation = Self.transientPositionAnimation(transientClipLayerFrame.location())
                let sizeAnimation = Self.fillForwardsAnimation(
                    keyPath: "bounds.size",
                    value: NSValue(size: Self.nsSize(transientClipLayerFrame.size()))
                )
                guard WKRemoteLayerTreeBarrierRemoveAnimation(clipLayer, Self.transientClipPositionAnimationKey),
                    WKRemoteLayerTreeBarrierRemoveAnimation(clipLayer, Self.transientClipSizeAnimationKey),
                    WKRemoteLayerTreeBarrierAddAnimation(clipLayer, positionAnimation, Self.transientClipPositionAnimationKey),
                    WKRemoteLayerTreeBarrierAddAnimation(clipLayer, sizeAnimation, Self.transientClipSizeAnimationKey)
                else {
                    break installAnimations
                }
            }

            if let scrolledContentsLayer {
                let correctionAnimation = Self.transientPositionAnimation(WebCore.toFloatPoint(scrolledContentsCorrection))
                correctionAnimation.isAdditive = true
                guard
                    WKRemoteLayerTreeBarrierRemoveAnimation(
                        scrolledContentsLayer,
                        Self.transientScrolledContentsPositionAnimationKey
                    )
                else {
                    break installAnimations
                }
                _ = WKRemoteLayerTreeBarrierAddAnimation(
                    scrolledContentsLayer,
                    correctionAnimation,
                    Self.transientScrolledContentsPositionAnimationKey
                )
            }
        }

        #if ENABLE_HORIZONTAL_BANNER_VIEW_OVERLAYS
        updateTransientZoomStateForScrollPocket(.init(.init(scale: scale, originInVisibleRect: originInVisibleRect)))
        #endif
    }

    @cxx
    @implementation
    func removeTransientZoomFromLayer() {
        guard let layerForPageScale = remoteLayerTreeHost().layerForID(pageScalingLayerID()).get() else {
            return
        }

        let clipLayer = remoteLayerTreeHost().layerForID(mainFrameClipLayerID()).get()
        let scrolledContentsLayer = remoteLayerTreeHost().layerForID(scrolledContentsLayerID()).get()

        removeAnimations: do {
            guard WKRemoteLayerTreeBarrierRemoveAnimation(layerForPageScale, Self.transientZoomAnimationKey) else {
                break removeAnimations
            }
            if let clipLayer {
                guard WKRemoteLayerTreeBarrierRemoveAnimation(clipLayer, Self.transientClipPositionAnimationKey),
                    WKRemoteLayerTreeBarrierRemoveAnimation(clipLayer, Self.transientClipSizeAnimationKey)
                else {
                    break removeAnimations
                }
            }
            if let scrolledContentsLayer {
                _ = WKRemoteLayerTreeBarrierRemoveAnimation(
                    scrolledContentsLayer,
                    Self.transientScrolledContentsPositionAnimationKey
                )
            }
        }

        #if ENABLE_HORIZONTAL_BANNER_VIEW_OVERLAYS
        updateTransientZoomStateForScrollPocket(.init())
        #endif
    }

    // MARK: Delegated zoom on the scrolled-contents layer

    @cxx
    @implementation
    func applyDelegatedZoomToLayer(_ scale: Double, _ originInVisibleRect: WebCore.FloatPoint) {
        // Scale the scrolled-contents layer like iOS does: inside the frame clipping layer so the viewport clip keeps
        // its size, and above the fixed and sticky layers so content at 0,0 lands in the corner.
        guard let layerForPageScale = remoteLayerTreeHost().layerForID(scrolledContentsLayerID()).get() else {
            return
        }

        // A pure scale, so a point p ends up at (p - scrollPosition) * scale and fixed content laid out at the
        // layout viewport origin lands in the viewport corner at any scale. Anchoring is done by scrolling.
        let transform = Self.zoomTransform(scale: scale)

        applyOverride: do {
            // Set the model transform instead of animating it, because CA would intermittently ignore a fill-forwards
            // animation for a commit and present the model values. ownsTransformOfLayer() keeps this from being
            // clobbered.
            guard WKRemoteLayerTreeBarrierSetTransform(layerForPageScale, transform) else {
                break applyOverride
            }
            m_delegatedZoomAppliedScale = .init(scale)
            m_delegatedZoomAppliedLayerPosition = .init()

            // Override the position in the same CA commit as the transform, or a frame with one and not the other
            // jumps by (scale - 1) * scroll. With no scrolling coordinator there's nothing to anchor to.
            guard page()?.scrollingCoordinatorProxy() != nil, uiProcessOwnsScrolledContentsLayerPosition() else {
                _ = WKRemoteLayerTreeBarrierRemoveAnimation(layerForPageScale, Self.transientScrolledContentsPositionAnimationKey)
                break applyOverride
            }

            let scaledScrollPosition = scrolledContentsLayerPositionForScale(
                scale,
                scrollPositionAnchoringGestureOrigin(scale, originInVisibleRect)
            )
            // An animation here, unlike the transform, since the scrolling thread rewrites this layer's model
            // position every commit and an animation wins over that.
            guard
                WKRemoteLayerTreeBarrierAddAnimation(
                    layerForPageScale,
                    Self.transientPositionAnimation(scaledScrollPosition),
                    Self.transientScrolledContentsPositionAnimationKey
                )
            else {
                break applyOverride
            }
            m_delegatedZoomAppliedLayerPosition = .init(scaledScrollPosition)
        }

        #if ENABLE_HORIZONTAL_BANNER_VIEW_OVERLAYS
        if Optional(fromCxx: m_transientZoomScale) != nil || Optional(fromCxx: m_delegatedZoomCommittedScale) != nil {
            updateTransientZoomStateForScrollPocket(.init(.init(scale: scale, originInVisibleRect: originInVisibleRect)))
        } else {
            updateTransientZoomStateForScrollPocket(.init())
        }
        #endif
    }

    // Eases the scale on the layer to the committed one, like the non-delegated path's snap back out of the elastic
    // range. The transform is a model value here, so the animation needs an explicit fromValue; it expires on its
    // own and leaves the model value alone.
    @cxx
    @implementation
    func animateDelegatedZoomSnapBack(
        _ fromScale: Double,
        _ fromLayerPosition: WebCore.FloatPoint,
        _ toScale: Double,
        _ originInVisibleRect: WebCore.FloatPoint
    ) {
        guard let layerForPageScale = remoteLayerTreeHost().layerForID(scrolledContentsLayerID()).get() else {
            return
        }

        let toLayerPosition =
            page()?.scrollingCoordinatorProxy() != nil
            ? scrolledContentsLayerPositionForScale(toScale, scrollPositionAnchoringGestureOrigin(toScale, originInVisibleRect))
            : fromLayerPosition

        let minimumPositionSnapDistance: Float = 0.5
        let positionDelta = toLayerPosition - fromLayerPosition
        let scaleIsUnchanged = WTF.areEssentiallyEqual(fromScale, toScale, Double.ulpOfOne)
        let positionNeedsSnapping =
            (Optional(fromCxx: m_delegatedZoomTargetScrollPosition) == nil || !scaleIsUnchanged)
            && (abs(positionDelta.width()) >= minimumPositionSnapDistance
                || abs(positionDelta.height()) >= minimumPositionSnapDistance)

        if scaleIsUnchanged && !positionNeedsSnapping {
            return
        }

        installAnimations: do {
            CATransaction.begin()

            let weakThis = WebKit.WeakPtrRemoteLayerTreeDrawingAreaProxyMac(self, .Yes)
            CATransaction.setCompletionBlock {
                weakThis.get()?.didFinishDelegatedZoomSnapBack()
            }

            let animation = Self.transientZoomSnapAnimation(keyPath: "transform")
            // The model transform is already toScale, so this animation just covers the gap. It has to be removed on
            // completion, or animationForKey: keeps reporting it and hasDelegatedZoomSnapAnimation() never lets the
            // unity cleanup run.
            animation.fillMode = .removed
            animation.isRemovedOnCompletion = true
            animation.fromValue = NSValue(caTransform3D: Self.zoomTransform(scale: fromScale))
            animation.toValue = NSValue(caTransform3D: Self.zoomTransform(scale: toScale))
            guard WKRemoteLayerTreeBarrierRemoveAnimation(layerForPageScale, Self.delegatedZoomSnapAnimationKey),
                WKRemoteLayerTreeBarrierAddAnimation(layerForPageScale, animation, Self.delegatedZoomSnapAnimationKey)
            else {
                break installAnimations
            }

            // The position is scaled by the page scale too, so easing only the transform drifts by
            // (toScale - presented) * scroll, which can be hundreds of pixels when the clamp fires while scrolled. Ease
            // it over the same curve, replacing the override applyDelegatedZoomToLayer() just installed. This one has to
            // stay fill-forwards, since the scrolling thread rewrites the model position every commit.
            if positionNeedsSnapping {
                let positionAnimation = Self.transientZoomSnapAnimation(keyPath: "position")
                positionAnimation.fromValue = NSValue(point: Self.nsPoint(fromLayerPosition))
                positionAnimation.toValue = NSValue(point: Self.nsPoint(toLayerPosition))
                guard
                    WKRemoteLayerTreeBarrierAddAnimation(
                        layerForPageScale,
                        positionAnimation,
                        Self.transientScrolledContentsPositionAnimationKey
                    )
                else {
                    break installAnimations
                }
            }

            CATransaction.commit()
        }
    }

    @cxx
    @implementation
    func hasDelegatedZoomSnapAnimation() -> Bool {
        guard let layerForPageScale = remoteLayerTreeHost().layerForID(scrolledContentsLayerID()).get() else {
            return false
        }
        return WKRemoteLayerTreeBarrierAnimationForKey(layerForPageScale, Self.delegatedZoomSnapAnimationKey) != nil
    }

    @cxx
    @implementation
    func didFinishDelegatedZoomSnapBack() {
        guard Optional(fromCxx: m_transientZoomScale) == nil, !hasDelegatedZoomSnapAnimation() else {
            return
        }

        if let committedScale = Optional(fromCxx: m_delegatedZoomCommittedScale) {
            applyDelegatedZoomToLayer(committedScale, Optional(fromCxx: m_delegatedZoomOriginInVisibleRect) ?? WebCore.FloatPoint())
        } else {
            reassertDelegatedZoom(m_pageScaleFactorFromLastCommit)
        }

        sendVisibleContentRectUpdateAfterSnapBack()
    }

    @cxx
    @implementation
    func cancelDelegatedZoomCommit() {
        dropVisibleContentRectUpdateAfterSnapBack()
        m_delegatedZoomCommittedScale = .init()
        m_delegatedZoomCommittedScrollPosition = .init()
        m_delegatedZoomOriginInVisibleRect = .init()
        m_commitsSinceCommittingDelegatedZoom = 0

        guard let layerForPageScale = remoteLayerTreeHost().layerForID(scrolledContentsLayerID()).get(),
            WKRemoteLayerTreeBarrierRemoveAnimation(layerForPageScale, Self.delegatedZoomSnapAnimationKey)
        else {
            return
        }
        _ = WKRemoteLayerTreeBarrierRemoveAnimation(layerForPageScale, Self.transientScrolledContentsPositionAnimationKey)
    }

    @cxx
    @implementation
    func pageScaleWillChangeOutsideOfZoomGesture() {
        guard usesDelegatedPageScaling(), Optional(fromCxx: m_transientZoomScale) == nil else {
            return
        }

        cancelDelegatedZoomCommit()
    }

    @cxx
    @implementation
    func reassertDelegatedZoom(_ scaleToApply: Double) {
        let unityScaleEpsilon = 0.0001
        if WTF.areEssentiallyEqual(scaleToApply, 1.0, unityScaleEpsilon) {
            if !hasDelegatedZoomSnapAnimation() {
                m_delegatedZoomOriginInVisibleRect = .init()
                m_delegatedZoomCommittedScrollPosition = .init()
                removeDelegatedZoomFromLayer()
            }
        } else if !hasDelegatedZoomSnapAnimation() {
            applyDelegatedZoomToLayer(scaleToApply, Optional(fromCxx: m_delegatedZoomOriginInVisibleRect) ?? WebCore.FloatPoint())
        }
    }

    @cxx
    @implementation
    func removeDelegatedZoomFromLayer() {
        // Cleared first so ownsTransformOfLayer() and ownsPositionOfLayer() are right even if a removal throws.
        m_delegatedZoomAppliedScale = .init()
        m_delegatedZoomAppliedLayerPosition = .init()

        removeOverride: do {
            if let layerForPageScale = remoteLayerTreeHost().layerForID(scrolledContentsLayerID()).get() {
                // The transform is a model value, so it needs resetting or the scale stays on the layer. The position
                // doesn't need resetting, since the scrolling thread owns and rewrites it. Removing the animations is
                // enough, including the non-delegated path's, which uses this same layer.
                guard WKRemoteLayerTreeBarrierSetTransform(layerForPageScale, CATransform3DIdentity),
                    WKRemoteLayerTreeBarrierRemoveAnimation(layerForPageScale, Self.transientZoomAnimationKey),
                    WKRemoteLayerTreeBarrierRemoveAnimation(layerForPageScale, Self.transientZoomCommitAnimationKey),
                    WKRemoteLayerTreeBarrierRemoveAnimation(layerForPageScale, Self.transientScrolledContentsPositionAnimationKey),
                    WKRemoteLayerTreeBarrierRemoveAnimation(layerForPageScale, Self.delegatedZoomSnapAnimationKey)
                else {
                    break removeOverride
                }
            }

            if let clipLayer = remoteLayerTreeHost().layerForID(mainFrameClipLayerID()).get() {
                guard WKRemoteLayerTreeBarrierRemoveAnimation(clipLayer, Self.transientClipPositionAnimationKey) else {
                    break removeOverride
                }
                _ = WKRemoteLayerTreeBarrierRemoveAnimation(clipLayer, Self.transientClipSizeAnimationKey)
            }
        }

        #if ENABLE_HORIZONTAL_BANNER_VIEW_OVERLAYS
        updateTransientZoomStateForScrollPocket(.init())
        #endif
    }

    @cxx
    @implementation
    func delegatedZoomOverrideAsTextForTesting() -> WTF.String {
        guard let scale = Optional(fromCxx: m_delegatedZoomAppliedScale) else {
            return WTF.String()
        }

        let originInVisibleRect =
            Optional(fromCxx: m_transientZoomOriginInVisibleRect) ?? Optional(fromCxx: m_delegatedZoomOriginInVisibleRect)
            ?? WebCore.FloatPoint()

        // The value both authorities are supposed to share: applyDelegatedZoomToLayer() turns it into the layer
        // position below, and sendVisibleContentRectUpdate() hands it to the scrolling tree and the web process.
        let anchoringScrollPosition = WebCore.roundedIntPoint(scrollPositionAnchoringGestureOrigin(scale, originInVisibleRect))

        // Read back off the layer rather than recomputed, so this is the position CA is presenting.
        var layerPosition = WebCore.IntPoint()
        var positionIsOverridden = false
        var easedFromLayerPosition: WebCore.IntPoint?
        if let layerForPageScale = remoteLayerTreeHost().layerForID(scrolledContentsLayerID()).get() {
            let animation =
                WKRemoteLayerTreeBarrierAnimationForKey(layerForPageScale, Self.transientScrolledContentsPositionAnimationKey)
                as? CABasicAnimation
            if let value = animation?.toValue as? NSValue {
                layerPosition = WebCore.roundedIntPoint(WebCore.FloatPoint(value.pointValue))
                positionIsOverridden = true
                if let fromValue = animation?.fromValue as? NSValue, !fromValue.isEqual(to: value) {
                    easedFromLayerPosition = WebCore.roundedIntPoint(WebCore.FloatPoint(fromValue.pointValue))
                }
            } else {
                layerPosition = WebCore.roundedIntPoint(WebCore.FloatPoint(layerForPageScale.position))
            }
        }

        var text =
            "scale \(WTF.String.numberToStringFixedWidth(scale, 2).description) anchoring scroll position (\(anchoringScrollPosition.x()), \(anchoringScrollPosition.y())) scrolled contents layer position (\(layerPosition.x()), \(layerPosition.y())) owned by the \(positionIsOverridden ? "UI process" : "scrolling thread")"
        if let easedFromLayerPosition {
            text += " easing from (\(easedFromLayerPosition.x()), \(easedFromLayerPosition.y()))"
        }
        if Optional(fromCxx: m_visibleContentRectUpdateAfterSnapBack) != nil {
            text += " holding the web process update until the ease ends"
        }
        return WTF.String(text)
    }

    // MARK: Zoom gestures

    @cxx
    @implementation
    func adjustTransientZoom(
        _ scale: Double,
        _ originInLayerForPageScale: WebCore.FloatPoint,
        _ originInVisibleRect: WebCore.FloatPoint
    ) {
        WebKit.LogChannel.ViewGestures().debugLog
            .log(
                "RemoteLayerTreeDrawingAreaProxyMac::adjustTransientZoom - scale \(scale) originInLayerForPageScale (\(originInLayerForPageScale.x()),\(originInLayerForPageScale.y())) originInVisibleRect (\(originInVisibleRect.x()),\(originInVisibleRect.y()))"
            )

        m_transientZoomScale = .init(scale)
        m_transientZoomOriginInLayerForPageScale = .init(originInLayerForPageScale)
        m_transientZoomOriginInVisibleRect = .init(originInVisibleRect)

        guard usesDelegatedPageScaling() else {
            applyTransientZoomToLayer()
            sendAdjustTransientZoom(scale, originInLayerForPageScale)
            return
        }

        // A new gesture takes over from the previous hold, which would otherwise bring back a stale scale, and from
        // any snap-back still easing out of the last release.
        let committedScale = Optional(fromCxx: m_delegatedZoomCommittedScale)
        m_delegatedZoomCommittedScale = .init()
        var committedScrollPosition = Optional(fromCxx: m_delegatedZoomCommittedScrollPosition)
        m_delegatedZoomCommittedScrollPosition = .init()
        m_commitsSinceCommittingDelegatedZoom = 0
        dropVisibleContentRectUpdateAfterSnapBack()
        if let layerForPageScale = remoteLayerTreeHost().layerForID(scrolledContentsLayerID()).get() {
            _ = WKRemoteLayerTreeBarrierRemoveAnimation(layerForPageScale, Self.delegatedZoomSnapAnimationKey)
        }

        // First frame of the gesture, so remember where we started for scrollPositionAnchoringGestureOrigin()
        if Optional(fromCxx: m_delegatedZoomInitialScale) == nil {
            let page = page()
            let treeScrollPosition = page?.scrollingCoordinatorProxy()?.currentMainFrameScrollPosition() ?? WebCore.FloatPoint()
            m_delegatedZoomInitialScale = .init(committedScale ?? page?.pageScaleFactor() ?? 1)

            if !(treeScrollPosition == m_delegatedZoomCommittedTreeScrollPosition) {
                committedScrollPosition = nil
            }
            m_delegatedZoomInitialScrollPosition = committedScrollPosition ?? treeScrollPosition
            m_delegatedZoomInitialOriginInVisibleRect = originInVisibleRect
        }

        applyDelegatedZoomToLayer(scale, originInVisibleRect)
        sendVisibleContentRectUpdate(scale, .No)
    }

    @cxx
    @implementation
    override func didRefreshDisplay() {
        let page = page()
        let displayID = Optional(fromCxx: m_displayID) ?? 0
        if m_shouldLogNextDisplayRefresh {
            if let page {
                WebKit.LogChannel.ViewState().releaseLog
                    .log(
                        "\(self.logIdentifier().description, privacy: .public) [pageProxyID=\(page.identifier().toUInt64()), webPageID=\(page.webPageIDInMainFrameProcess().toUInt64()), PID=\(page.legacyMainFrameProcessID()), DisplayID=\(displayID)] RemoteLayerTreeDrawingAreaProxyMac::didRefreshDisplay"
                    )
            }
            m_shouldLogNextDisplayRefresh = false
        }
        // FIXME: Need to pass WebCore::DisplayUpdate here and filter out non-relevant displays.
        page?.scrollingCoordinatorProxy()?.displayDidRefresh(displayID)
        super.didRefreshDisplay()
    }

    @cxx
    @implementation
    func commitTransientZoom(_ scale: Double, _ origin: WebCore.FloatPoint, _ targetScrollPosition: WebKit.OptionalFloatPoint) {
        guard let page = page() else {
            return
        }

        if usesDelegatedPageScaling() {
            // Our transform is a pure scale, so `origin`, a layer translation, can't move the page here, and it can't
            // be converted into a scroll position that would: ViewGestureController::scaledMagnificationOrigin() folds
            // m_visibleContentRect.location() into it, which is in unscaled content coordinates once the UI process
            // owns the page scale (FrameView::visibleContentScaleFactor()), while the anchor it's added to is in view
            // coordinates. A gesture is anchored from the origin adjustTransientZoom() tracked instead, and a zoom that
            // picked its own destination has to name it outright.
            m_delegatedZoomTargetScrollPosition = targetScrollPosition
            commitDelegatedZoom(scale, Optional(fromCxx: m_transientZoomOriginInVisibleRect) ?? WebCore.FloatPoint())
            m_delegatedZoomTargetScrollPosition = .init()
            return
        }

        guard let scrollingCoordinatorProxy = page.scrollingCoordinatorProxy() else {
            preconditionFailure("a page with a remote layer tree has a scrolling coordinator")
        }
        let visibleContentRect = scrollingCoordinatorProxy.computeVisibleContentRect()
        let visibleContentOrigin = visibleContentRect.location()
        let unconstrainedOrigin = WebCore.FloatPoint(visibleContentOrigin.x() - origin.x(), visibleContentOrigin.y() - origin.y())

        var scaledTotalContentsSize = WebCore.roundedIntSize(scrollingCoordinatorProxy.totalContentsSize())
        scaledTotalContentsSize.scale(Float(scale / Double(scrollingCoordinatorProxy.mainFrameScaleFactor())))

        WebKit.LogChannel.ViewGestures().debugLog
            .log(
                "RemoteLayerTreeDrawingAreaProxyMac::commitTransientZoom constrainScrollPositionForOverhang - constrainedOrigin: (\(unconstrainedOrigin.x()),\(unconstrainedOrigin.y())) visibleContentRect: (\(visibleContentRect.x()),\(visibleContentRect.y()) \(visibleContentRect.width())x\(visibleContentRect.height())) scaledTotalContentsSize: \(scaledTotalContentsSize.width())x\(scaledTotalContentsSize.height()) scrollOrigin:(\(scrollingCoordinatorProxy.scrollOrigin().x()),\(scrollingCoordinatorProxy.scrollOrigin().y())) headerHeight:\(scrollingCoordinatorProxy.headerHeight()) footerHeight: \(scrollingCoordinatorProxy.footerHeight())"
            )

        // Scaling may have exposed the overhang area, so we need to constrain the final
        // layer position exactly like scrolling will once it's committed, to ensure that
        // scrolling doesn't make the view jump.
        let constrainedScrollPosition = WebCore.ScrollableArea.constrainScrollPositionForOverhang(
            WebCore.LayoutRect(WebCore.roundedIntRect(visibleContentRect)),
            WebCore.LayoutSize(scaledTotalContentsSize),
            WebCore.LayoutPoint(WebCore.roundedIntPoint(unconstrainedOrigin)),
            WebCore.LayoutPoint(scrollingCoordinatorProxy.scrollOrigin()),
            scrollingCoordinatorProxy.headerHeight(),
            scrollingCoordinatorProxy.footerHeight()
        )
        let constrainedOrigin = WebCore.FloatPoint(
            -(constrainedScrollPosition.x().toFloat() - visibleContentOrigin.x()),
            -(constrainedScrollPosition.y().toFloat() - visibleContentOrigin.y())
        )

        WebKit.LogChannel.ViewGestures().debugLog
            .log(
                "RemoteLayerTreeDrawingAreaProxyMac::commitTransientZoom - origin (\(origin.x()),\(origin.y())) constrained to (\(constrainedOrigin.x()),\(constrainedOrigin.y())), scale \(scale)"
            )

        let transientZoomScale = Optional(fromCxx: m_transientZoomScale)
        m_transientZoomScale = .init()
        let transientZoomOrigin = Optional(fromCxx: m_transientZoomOriginInLayerForPageScale)
        m_transientZoomOriginInLayerForPageScale = .init()
        m_transientZoomOriginInVisibleRect = .init()

        // From now until sendCommitTransientZoom() applies it, the page scale factor still describes
        // the scale from before the gesture, so we account for it and report this instead.
        m_committedTransientZoomScale = .init(scale)

        let rootScrollingNodeID = scrollingCoordinatorProxy.rootScrollingNodeID()
        if Optional(fromCxx: rootScrollingNodeID) != nil {
            scrollingCoordinatorProxy.deferWheelEventTestCompletionForReason(rootScrollingNodeID, .CommittingTransientZoom)
        }

        if transientZoomScale == scale {
            guard let transientZoomOrigin else {
                preconditionFailure("a transient zoom has a scale and an origin")
            }
            let roundedTransientZoomOrigin = WebCore.roundedIntPoint(transientZoomOrigin)
            let roundedConstrainedOrigin = WebCore.roundedIntPoint(constrainedOrigin)
            if roundedTransientZoomOrigin.x() == roundedConstrainedOrigin.x()
                && roundedTransientZoomOrigin.y() == roundedConstrainedOrigin.y()
            {
                // We're already at the right scale and position, so we don't need to animate.
                sendCommitTransientZoom(scale, origin, rootScrollingNodeID)
                return
            }
        }

        let transform = Self.zoomTransform(
            scale: scale,
            translationX: Double(constrainedOrigin.x()),
            translationY: Double(constrainedOrigin.y())
        )

        // Each message goes through the exception barrier. The first message that throws ends the sequence.
        commitAnimations: do {
            CATransaction.begin()

            let layerForPageScale = remoteLayerTreeHost().layerForID(pageScalingLayerID()).get()
            let renderViewAnimation = Self.transientZoomSnapAnimation(keyPath: "transform")
            renderViewAnimation.toValue = NSValue(caTransform3D: transform)

            if let layerForPageScrolling = remoteLayerTreeHost().layerForID(pageScrollingLayerID()).get() {
                let scrollPositionOverrideAnimation = Self.fillForwardsAnimation(
                    keyPath: "position",
                    value: NSValue(point: layerForPageScrolling.position)
                )
                guard
                    WKRemoteLayerTreeBarrierAddAnimation(
                        layerForPageScrolling,
                        scrollPositionOverrideAnimation,
                        Self.transientZoomScrollPositionOverrideAnimationKey
                    )
                else {
                    break commitAnimations
                }
            }

            CATransaction.setCompletionBlock {
                Self.fromPage(page)?.sendCommitTransientZoom(scale, constrainedOrigin, rootScrollingNodeID)

                page.callAfterNextPresentationUpdate(
                    consuming: .init {
                        Self.fromPage(page)?.removeTransientZoomCommitAnimations()
                    }
                )
            }

            let clipLayer = remoteLayerTreeHost().layerForID(mainFrameClipLayerID()).get()
            let scrolledContentsLayer = remoteLayerTreeHost().layerForID(scrolledContentsLayerID()).get()

            removeTransientAnimations: do {
                if let clipLayer {
                    guard WKRemoteLayerTreeBarrierRemoveAnimation(clipLayer, Self.transientClipPositionAnimationKey),
                        WKRemoteLayerTreeBarrierRemoveAnimation(clipLayer, Self.transientClipSizeAnimationKey)
                    else {
                        break removeTransientAnimations
                    }
                }
                if let scrolledContentsLayer {
                    _ = WKRemoteLayerTreeBarrierRemoveAnimation(
                        scrolledContentsLayer,
                        Self.transientScrolledContentsPositionAnimationKey
                    )
                }
            }

            if let layerForPageScale {
                guard
                    WKRemoteLayerTreeBarrierAddAnimation(
                        layerForPageScale,
                        renderViewAnimation,
                        Self.transientZoomCommitAnimationKey
                    )
                else {
                    break commitAnimations
                }
            }

            CATransaction.commit()
        }
    }

    private func removeTransientZoomCommitAnimations() {
        if let layerForPageScale = remoteLayerTreeHost().layerForID(pageScalingLayerID()).get() {
            guard WKRemoteLayerTreeBarrierRemoveAnimation(layerForPageScale, Self.transientZoomAnimationKey),
                WKRemoteLayerTreeBarrierRemoveAnimation(layerForPageScale, Self.transientZoomCommitAnimationKey)
            else {
                return
            }
        }

        if let layerForPageScrolling = remoteLayerTreeHost().layerForID(pageScrollingLayerID()).get() {
            _ = WKRemoteLayerTreeBarrierRemoveAnimation(layerForPageScrolling, Self.transientZoomScrollPositionOverrideAnimationKey)
        }
    }

    @cxx
    @implementation
    func commitDelegatedZoom(_ scale: Double, _ originInVisibleRect: WebCore.FloatPoint) {
        guard let page = page() else {
            return
        }

        let rootScrollingNodeID: WebCore.ScrollingNodeID?
        if let scrollingCoordinatorProxy = page.scrollingCoordinatorProxy() {
            let nodeID = scrollingCoordinatorProxy.rootScrollingNodeID()
            rootScrollingNodeID = Optional(fromCxx: nodeID)
            if rootScrollingNodeID != nil {
                scrollingCoordinatorProxy.deferWheelEventTestCompletionForReason(nodeID, .CommittingTransientZoom)
            }
        } else {
            rootScrollingNodeID = nil
        }

        // The gesture goes into the elastic range, down to minMagnification * 0.75, and endMagnificationGesture()
        // clamps back to [min, max], so the layer can be showing a scale the committed one has to travel to. Ease
        // over that gap like the non-delegated path does.
        let appliedScale = Optional(fromCxx: m_delegatedZoomAppliedScale)
        let appliedLayerPosition = Optional(fromCxx: m_delegatedZoomAppliedLayerPosition)

        m_transientZoomScale = .init()
        m_transientZoomOriginInLayerForPageScale = .init()
        m_transientZoomOriginInVisibleRect = .init()

        // Hold this scale until the web process catches up. Commits already in flight carry the old pageScaleFactor,
        // and applying those would visibly step the scale backwards.
        m_delegatedZoomCommittedScale = .init(scale)
        m_commitsSinceCommittingDelegatedZoom = 0

        m_delegatedZoomOriginInVisibleRect = .init(originInVisibleRect)

        if let scrollingCoordinatorProxy = page.scrollingCoordinatorProxy() {
            var committedScrollPosition = WebCore.FloatPoint(
                WebCore.roundedIntPoint(scrollPositionAnchoringGestureOrigin(scale, originInVisibleRect))
            )

            let constrainedScrollPosition = constrainScrollPositionForScale(scale, committedScrollPosition)
            if !(constrainedScrollPosition == committedScrollPosition) {
                committedScrollPosition = WebCore.FloatPoint(
                    constrainedScrollPosition.x() > committedScrollPosition.x()
                        ? constrainedScrollPosition.x().rounded(.up) : constrainedScrollPosition.x().rounded(.down),
                    constrainedScrollPosition.y() > committedScrollPosition.y()
                        ? constrainedScrollPosition.y().rounded(.up) : constrainedScrollPosition.y().rounded(.down)
                )
            }

            m_delegatedZoomCommittedTreeScrollPosition = scrollingCoordinatorProxy.currentMainFrameScrollPosition()
            m_delegatedZoomCommittedScrollPosition = .init(committedScrollPosition)
        }

        applyDelegatedZoomToLayer(scale, originInVisibleRect)
        if let appliedScale, let appliedLayerPosition {
            animateDelegatedZoomSnapBack(appliedScale, appliedLayerPosition, scale, originInVisibleRect)
        }

        let scrollingCoordinatorProxy = page.scrollingCoordinatorProxy()
        let committedScrollPosition = Optional(fromCxx: m_delegatedZoomCommittedScrollPosition)
        let shouldHoldUpdateUntilSnapBackEnds =
            scrollingCoordinatorProxy != nil && appliedScale.map { $0 < scale } == true && committedScrollPosition != nil
            && hasDelegatedZoomSnapAnimation()
        if shouldHoldUpdateUntilSnapBackEnds, let scrollingCoordinatorProxy, let committedScrollPosition {
            if let layerForPageScale = remoteLayerTreeHost().layerForID(scrolledContentsLayerID()).get() {
                _ = WKRemoteLayerTreeBarrierSetPosition(
                    layerForPageScale,
                    Self.cgPoint(scrolledContentsLayerPositionForScale(scale, committedScrollPosition))
                )
            }
            var update = WebKit.RemoteLayerTreeDrawingAreaProxyMac.VisibleContentRectUpdateAfterSnapBack()
            update.scale = scale
            update.scrollPosition = committedScrollPosition
            update.treeScrollPositionWhenCommitted = scrollingCoordinatorProxy.currentMainFrameScrollPosition()
            update.rootScrollingNodeID = rootScrollingNodeID.map { WebCore.OptionalScrollingNodeID($0) } ?? .init()
            m_visibleContentRectUpdateAfterSnapBack = .init(update)
        } else {
            // The scale rides along on the stable visible content rect update. scalePageRelativeToScrollPosition()
            // would multiply in viewScaleFactor() again and bake the scale back into the render tree.
            sendVisibleContentRectUpdate(scale, .Yes)
        }

        // The gesture is over; the next one captures its own starting scale, scroll position and origin.
        m_delegatedZoomInitialScale = .init()
        m_delegatedZoomInitialScrollPosition = WebCore.FloatPoint()
        m_delegatedZoomInitialOriginInVisibleRect = WebCore.FloatPoint()

        guard let rootScrollingNodeID, !shouldHoldUpdateUntilSnapBackEnds else {
            return
        }
        removeCommittingTransientZoomDeferralAfterNextPresentationUpdate(rootScrollingNodeID)
    }

    @cxx
    @implementation
    func removeCommittingTransientZoomDeferralAfterNextPresentationUpdate(_ rootScrollingNodeID: WebCore.ScrollingNodeID) {
        guard let page = page() else {
            return
        }
        page.callAfterNextPresentationUpdate(
            consuming: .init {
                page.scrollingCoordinatorProxy()?
                    .removeWheelEventTestCompletionDeferralForReason(.init(rootScrollingNodeID), .CommittingTransientZoom)
            }
        )
    }

    @cxx
    @implementation
    func sendCommitTransientZoom(_ scale: Double, _ origin: WebCore.FloatPoint, _ rootNodeID: WebCore.OptionalScrollingNodeID) {
        updateZoomTransactionID()

        m_committedTransientZoomScale = .init()

        guard let webPageProxy = page() else {
            return
        }

        webPageProxy.scalePageRelativeToScrollPosition(scale, WebCore.roundedIntPoint(origin))

        guard let rootNodeID = Optional(fromCxx: rootNodeID) else {
            return
        }
        removeCommittingTransientZoomDeferralAfterNextPresentationUpdate(rootNodeID)
    }
}

// MARK: Display link

extension WebKit.RemoteLayerTreeDrawingAreaProxyMac {
    private func removeObserver(_ observerID: WebKit.DisplayLinkObserverID?) {
        guard let observerID else {
            return
        }

        existingDisplayLink()?.removeObserver(displayLinkClient(), observerID)
    }

    private func logDisplayRefreshObserverChange(_ change: Swift.String, _ observerLabel: Swift.String) {
        WebKit.LogChannel.DisplayLink().debugLog
            .log(
                "[UI ] RemoteLayerTreeDrawingAreaProxyMac \(self.logIdentifier().description, privacy: .public) \(change, privacy: .public) for display \(Optional(fromCxx: self.m_displayID).map { "\($0)" } ?? "nullopt") - \(observerLabel, privacy: .public) \(Optional(fromCxx: self.m_displayRefreshObserverID).map { "\($0.toUInt64())" } ?? "nullopt")"
            )
    }

    @cxx
    @implementation
    override func scheduleDisplayRefreshCallbacks() {
        scheduleDisplayRefresh()
    }

    // Swift calls the display refresh members through these: from this file, a call names the base class's private
    // virtual instead.
    private func scheduleDisplayRefresh() {
        logDisplayRefreshObserverChange("scheduleDisplayLink", "existing observer")
        setNeedsDisplayRefreshCallbacksForDrawing(true)
        if Optional(fromCxx: m_displayRefreshObserverID) != nil {
            return
        }

        // FIXME: as stated in the header, we should make m_displayID non-optional. An empty display ID
        // can cause presentation update callbacks for the page to be stuck forever.
        guard let displayID = Optional(fromCxx: m_displayID) else {
            let page = page()
            WebKit.LogChannel.DisplayLink().releaseLog
                .error(
                    "\(self.logIdentifier().description, privacy: .public) [pageProxyID=\(page?.identifier().toUInt64() ?? 0), webPageID=\(page?.webPageIDInMainFrameProcess().toUInt64() ?? 0), PID=\(page?.legacyMainFrameProcessID() ?? 0)] RemoteLayerTreeDrawingAreaProxyMac::scheduleDisplayRefreshCallbacks(): page has no display ID"
                )
            return
        }

        let displayLink = displayLink()
        let observerID = WebKit.DisplayLinkObserverID.generate()
        m_displayRefreshObserverID = .init(observerID)
        displayLink.addObserver(displayLinkClient(), observerID, m_clientPreferredFramesPerSecond)
        if m_shouldLogNextObserverChange {
            if let page = page() {
                WebKit.LogChannel.ViewState().releaseLog
                    .log(
                        "\(self.logIdentifier().description, privacy: .public) [pageProxyID=\(page.identifier().toUInt64()), webPageID=\(page.webPageIDInMainFrameProcess().toUInt64()), PID=\(page.legacyMainFrameProcessID()), DisplayID=\(displayID)] RemoteLayerTreeDrawingAreaProxyMac::scheduleDisplayRefreshCallbacks"
                    )
            }
            m_shouldLogNextObserverChange = false
        }
    }

    @cxx
    @implementation
    override func pauseDisplayRefreshCallbacks() {
        pauseDisplayRefresh()
    }

    private func pauseDisplayRefresh() {
        logDisplayRefreshObserverChange("pauseDisplayLink", "observer")
        removeObserver(Optional(fromCxx: m_displayRefreshObserverID))
        m_displayRefreshObserverID = .init()
        setNeedsDisplayRefreshCallbacksForDrawing(false)
    }

    @cxx
    @implementation
    override func setPreferredFramesPerSecond(_ connection: IPC.Connection, _ preferredFramesPerSecond: WebCore.FramesPerSecond) {
        // FIXME(site-isolation): This currently ignores throttling requests from remote subframes (as would also happen for in-process subframes). We have the opportunity to do better, and allow throttling on a per-process level.
        guard webProcessProxy().hasConnection(),
            webProcessProxy().connection().uniqueID().toUInt64() == connection.uniqueID().toUInt64()
        else {
            return
        }

        m_clientPreferredFramesPerSecond = preferredFramesPerSecond

        if Optional(fromCxx: m_displayID) == nil {
            WebKit.LogChannel.DisplayLink().releaseLog
                .log("RemoteLayerTreeDrawingAreaProxyMac::scheduleDisplayLink(): page has no displayID")
            return
        }

        if let observerID = Optional(fromCxx: m_displayRefreshObserverID), let displayLink = existingDisplayLink() {
            displayLink.setObserverPreferredFramesPerSecond(displayLinkClient(), observerID, preferredFramesPerSecond)
        }
    }

    @cxx
    @implementation
    func windowScreenDidChange(_ displayID: WebCore.PlatformDisplayID) {
        if Optional(fromCxx: m_displayID) == displayID {
            return
        }

        let needsDisplayRefreshCallbacksForDrawing = needsDisplayRefreshCallbacksForDrawing()
        let hadFullSpeedObserver = Optional(fromCxx: m_fullSpeedUpdateObserverID) != nil
        if hadFullSpeedObserver {
            removeObserver(Optional(fromCxx: m_fullSpeedUpdateObserverID))
            m_fullSpeedUpdateObserverID = .init()
        }

        pauseDisplayRefresh()

        let scrollingCoordinatorProxy = page()?.scrollingCoordinatorProxy()
        if Optional(fromCxx: m_displayID) != nil, let scrollingCoordinatorProxy {
            scrollingCoordinatorProxy.windowScreenWillChange()
        }

        m_displayID = .init(displayID)
        m_displayNominalFramesPerSecond = nominalFramesPerSecondOfDisplay

        if let scrollingCoordinatorProxy {
            scrollingCoordinatorProxy.windowScreenDidChange(displayID, m_displayNominalFramesPerSecond)
        }

        if needsDisplayRefreshCallbacksForDrawing {
            scheduleDisplayRefresh()
        }
        if hadFullSpeedObserver {
            let observerID = WebKit.DisplayLinkObserverID.generate()
            m_fullSpeedUpdateObserverID = .init(observerID)
            if let displayLink = existingDisplayLink() {
                displayLink.addObserver(displayLinkClient(), observerID, displayLink.nominalFramesPerSecond())
            }
        }
    }

    @cxx
    @implementation
    func displayNominalFramesPerSecond() -> WebCore.OptionalFramesPerSecond {
        nominalFramesPerSecondOfDisplay
    }

    private var nominalFramesPerSecondOfDisplay: WebCore.OptionalFramesPerSecond {
        guard Optional(fromCxx: m_displayID) != nil else {
            return .init()
        }
        return .init(displayLink().nominalFramesPerSecond())
    }
}

// MARK: View, color space and fence

extension WebKit.RemoteLayerTreeDrawingAreaProxyMac {
    @cxx
    @implementation
    override func didChangeViewExposedRect() {
        super.didChangeViewExposedRect()
        updateDebugIndicatorPosition()
    }

    @cxx
    @implementation
    override func colorSpaceDidChange() {
        forEachProcess { webProcess in
            if let page = page() {
                sendColorSpace(webProcess, page.colorSpace())
            }
        }
    }

    @cxx
    @implementation
    override func createFence() -> WTF.MachSendRight {
        guard let page = page(),
            let rootLayerContext = WKRemoteLayerTreeContextOfLayer(page.acceleratedCompositingRootLayer())
        else {
            return WTF.MachSendRight()
        }

        // Don't fence if we don't have a connection, because the message will likely get dropped on the floor (if the
        // Web process is terminated) or queued up until process launch completes, and there's nothing useful to
        // synchronize in these cases.
        guard webProcessProxy().hasConnection() else {
            return WTF.MachSendRight()
        }

        let connection = webProcessProxy().connection()

        // Don't fence if we have incoming synchronous messages, because we may not be able to reply to the message
        // until the fence times out.
        if connection.hasIncomingSyncMessage() {
            return WTF.MachSendRight()
        }

        let fencePort = WKRemoteLayerTreeContextCreateFence(rootLayerContext)

        // Invalidate the fence if a synchronous message arrives while it's installed, because we won't be able to
        // reply during the fence-wait.
        let callbackID = Self.installIncomingSyncMessageCallback(connection) {
            WKRemoteLayerTreeContextInvalidateFences(rootLayerContext)
        }
        WKRemoteLayerTreeAddPostCommitHandler {
            connection.uninstallIncomingSyncMessageCallback(callbackID)
        }

        return fencePort
    }
}

// MARK: Zoom animations

extension WebKit.RemoteLayerTreeDrawingAreaProxyMac {
    private static let transientZoomAnimationKey = "wkTransientZoomScale"
    private static let transientZoomCommitAnimationKey = "wkTransientZoomCommit"
    private static let transientClipPositionAnimationKey = "wkTransientClipPosition"
    private static let transientClipSizeAnimationKey = "wkTransientClipSize"
    private static let transientScrolledContentsPositionAnimationKey = "wkTransientScrolledContentsPosition"
    private static let delegatedZoomSnapAnimationKey = "wkDelegatedZoomSnap"
    private static let transientZoomScrollPositionOverrideAnimationKey = "wkScrollPositionOverride"

    // What `TransformationMatrix().translate(translationX, translationY).scale(scale)` converts to as a
    // CATransform3D, element by element with the same arithmetic: the translation first, read from the identity,
    // then the scale, and each element narrowed to float as the conversion does. Swift calls scale() only as unsafe,
    // since it returns a reference to the matrix.
    private static func zoomTransform(scale: Double, translationX: Double = 0, translationY: Double = 0) -> CATransform3D {
        func narrowed(_ value: Double) -> CGFloat {
            CGFloat(Float(value))
        }
        return CATransform3D(
            m11: narrowed(1 * scale),
            m12: narrowed(0 * scale),
            m13: narrowed(0 * scale),
            m14: narrowed(0 * scale),
            m21: narrowed(0 * scale),
            m22: narrowed(1 * scale),
            m23: narrowed(0 * scale),
            m24: narrowed(0 * scale),
            m31: 0,
            m32: 0,
            m33: 1,
            m34: 0,
            m41: narrowed(0 + (translationX * 1 + translationY * 0)),
            m42: narrowed(0 + (translationX * 0 + translationY * 1)),
            m43: narrowed(0 + (translationX * 0 + translationY * 0)),
            m44: narrowed(1 + (translationX * 0 + translationY * 0))
        )
    }

    private static func nsPoint(_ point: WebCore.FloatPoint) -> NSPoint {
        NSPoint(x: CGFloat(point.x()), y: CGFloat(point.y()))
    }

    private static func cgPoint(_ point: WebCore.FloatPoint) -> CGPoint {
        CGPoint(x: CGFloat(point.x()), y: CGFloat(point.y()))
    }

    private static func nsSize(_ size: WebCore.FloatSize) -> NSSize {
        NSSize(width: CGFloat(size.width()), height: CGFloat(size.height()))
    }

    private static func fillForwardsAnimation(keyPath: String) -> CABasicAnimation {
        let animation = CABasicAnimation(keyPath: keyPath)
        animation.duration = .greatestFiniteMagnitude
        animation.fillMode = .forwards
        animation.isAdditive = false
        animation.isRemovedOnCompletion = false
        animation.timingFunction = CAMediaTimingFunction(name: .linear)
        return animation
    }

    private static func fillForwardsAnimation(keyPath: String, value: NSValue) -> CABasicAnimation {
        let animation = fillForwardsAnimation(keyPath: keyPath)
        animation.fromValue = value
        animation.toValue = value
        return animation
    }

    // DrawingArea::transientZoomSnapAnimationForKeyPath(), which the web process uses too.
    private static func transientZoomSnapAnimation(keyPath: String) -> CABasicAnimation {
        let animation = CABasicAnimation(keyPath: keyPath)
        animation.duration = transientZoomSnapBackDuration
        animation.fillMode = .forwards
        animation.isRemovedOnCompletion = false
        animation.isAdditive = false
        animation.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        return animation
    }

    private static let transientZoomSnapBackDuration: CFTimeInterval = 0.25

    private static func transientPositionAnimation(_ position: WebCore.FloatPoint) -> CABasicAnimation {
        fillForwardsAnimation(keyPath: "position", value: NSValue(point: nsPoint(position)))
    }
}

#endif // WTF_PLATFORM_MAC
