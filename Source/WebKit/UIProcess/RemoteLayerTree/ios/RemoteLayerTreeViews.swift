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

@objc
@implementation
extension WKRemoteLayerTreeHitTesting {
    @objc(touchActionsForPoint:inRootView:)
    class func touchActions(for point: WebCore.IntPoint, inRootView rootView: UIView) -> UInt8 {
        let autoTouchActions = WebCore.TouchAction.Auto.rawValue
        let viewsAtPoint = descendantViews(at: cgPoint(point), in: rootView)

        var hitView: UIView?
        for view in viewsAtPoint.reversed() {
            // We only hit WKChildScrollView directly if its content layer doesn't have an event region.
            // We don't generate the region if there is nothing interesting in it, meaning the touch-action is auto.
            if view is WKChildScrollView {
                return autoTouchActions
            }

            if view is WKCompositingView {
                hitView = view
                break
            }
        }

        guard let hitView, let node = WebKit.RemoteLayerTreeNode.forCALayer(hitView.layer) else {
            return autoTouchActions
        }

        let hitViewPoint = hitView.convert(cgPoint(point), from: rootView)
        return WebKit.eventRegionTouchActionsForPoint(node, WebCore.IntPoint(hitViewPoint))
    }

    #if ENABLE_WHEEL_EVENT_REGIONS
    @objc(eventListenerTypesAtPoint:inRootView:)
    class func eventListenerTypes(at point: WebCore.IntPoint, inRootView rootView: UIView) -> UInt64 {
        let viewsAtPoint = descendantViews(at: cgPoint(point), in: rootView)

        guard let hitView = viewsAtPoint.last(where: { $0 is WKCompositingView }),
            let node = WebKit.RemoteLayerTreeNode.forCALayer(hitView.layer)
        else {
            return 0
        }

        let hitViewPoint = hitView.convert(cgPoint(point), from: rootView)
        return WebKit.eventRegionListenerTypesForPoint(node, WebCore.IntPoint(hitViewPoint))
    }
    #endif

    #if ENABLE_EDITABLE_REGION
    @objc(mayContainEditableElementsInRect:inRootView:)
    class func mayContainEditableElements(in rect: WebCore.FloatRect, inRootView rootView: UIView) -> Bool {
        let viewsInRect = descendantViews(in: cgRect(rect), in: rootView)
        if viewsInRect.isEmpty {
            return false
        }

        var possiblyHasEditableElements = true
        for view in viewsInRect.reversed() {
            guard view is WKCompositingView, let node = WebKit.RemoteLayerTreeNode.forCALayer(view.layer) else {
                continue
            }
            let rectToTest = WebCore.IntRect(WebCore.FloatRect(view.convert(cgRect(rect), from: rootView)))
            if WebKit.eventRegionContainsEditableElementsInRect(node, rectToTest) {
                return true
            }
            let hasEditableRegion = WebKit.eventRegionHasEditableRegion(node)
            if hasEditableRegion && WebKit.eventRegionContainsRect(node, rectToTest) {
                return false
            }
            if hasEditableRegion {
                possiblyHasEditableElements = false
            }
        }
        return possiblyHasEditableElements
    }
    #endif

    @objc(findActingScrollParentForScrollView:host:)
    class func findActingScrollParent(for scrollView: UIScrollView, host: WebKit.RemoteLayerTreeHost) -> UIScrollView? {
        var scrollersToSkip = WebKit.PlatformLayerIdentifierHashSet()

        var view = scrollView.superview
        while let currentView = view {
            if currentView is WKChildScrollView {
                guard let layerID = Optional(fromCxx: WebKit.RemoteLayerTreeNode.layerID(currentView.layer)) else {
                    preconditionFailure("a child scroll view's layer belongs to a node")
                }
                if !scrollersToSkip.contains(layerID) {
                    // FIXME: Ideally we would return the scroller we want in all cases but the current UIKit SPI only allows returning a non-ancestor.
                    return nil
                }
            }
            if let node = WebKit.RemoteLayerTreeNode.forCALayer(currentView.layer) {
                if let actingParent = host.nodeForID(node.actingScrollContainerID()),
                    let actingParentScrollView = actingParent.uiView() as? UIScrollView
                {
                    return actingParentScrollView
                }

                let stationaryScrollContainerIDs = WebKit.stationaryScrollContainerIDsOfNode(node)
                for index in 0..<stationaryScrollContainerIDs.size() {
                    scrollersToSkip.addVoid(stationaryScrollContainerIDs[index])
                }
            }
            view = currentView.superview
        }
        return nil
    }

    @objc(descendantViewsAtPoint:inView:withEvent:)
    class func descendantViews(at point: CGPoint, in view: UIView, with event: UIEvent?) -> [UIView] {
        var viewsAtPoint: [UIView] = []
        collectDescendantViews(at: point, in: view, event, into: &viewsAtPoint)
        return viewsAtPoint
    }

    @objc(isChildScrollView:scrolledByView:)
    class func isChildScrollView(_ scrollView: WKChildScrollView, scrolledBy hitView: UIView) -> Bool {
        let scrollLayerID = Optional(fromCxx: WebKit.RemoteLayerTreeNode.layerID(scrollView.layer))

        var view: UIView? = hitView
        while let currentView = view {
            if currentView === scrollView {
                return true
            }

            if let scrollLayerID, let node = WebKit.RemoteLayerTreeNode.forCALayer(currentView.layer) {
                if WebKit.isActingScrollContainerOfNode(scrollLayerID, node) {
                    return true
                }
                if WebKit.stationaryScrollContainerIDsOfNode(node).contains(scrollLayerID) {
                    return false
                }
            }
            view = currentView.superview
        }

        return false
    }

    private static func descendantViews(at point: CGPoint, in rootView: UIView) -> [UIView] {
        descendantViews(at: point, in: rootView, with: nil)
    }

    private static func collectDescendantViews(
        at point: CGPoint,
        in parent: UIView,
        _ event: UIEvent?,
        into viewsAtPoint: inout [UIView]
    ) {
        if parent.clipsToBounds && !parent.point(inside: point, with: event) {
            return
        }

        if parent.layer.mask != nil && !parent.layer._web_maskContains(point) {
            return
        }

        for view in parent.subviews {
            let subviewPoint = view.convert(point, from: parent)

            if !WebCore.TransformationMatrix(view.layer.transform).isInvertible() {
                continue
            }

            if handlesEvent(view, at: subviewPoint, event) {
                viewsAtPoint.append(view)
            }

            collectDescendantViews(at: subviewPoint, in: view, event, into: &viewsAtPoint)
        }
    }

    private static func handlesEvent(_ view: UIView, at point: CGPoint, _ event: UIEvent?) -> Bool {
        // FIXME: isUserInteractionEnabled is mostly redundant with event regions for web content layers.
        // It is currently only needed for scroll views.
        if !view.isUserInteractionEnabled {
            return false
        }

        if view.frame.isEmpty {
            return false
        }

        if !view.point(inside: point, with: event) {
            return false
        }

        if view is any WKNativelyInteractible {
            return true
        }

        guard view is WKCompositingView else {
            return true
        }
        guard let node = WebKit.RemoteLayerTreeNode.forCALayer(view.layer) else {
            return false
        }
        return WebKit.eventRegionContainsPoint(node, WebCore.IntPoint(point))
    }

    #if ENABLE_EDITABLE_REGION
    private static func descendantViews(in rect: CGRect, in rootView: UIView) -> [UIView] {
        var viewsInRect: [UIView] = []
        collectDescendantViews(in: rect, in: rootView, into: &viewsInRect)
        return viewsInRect
    }

    private static func collectDescendantViews(in rect: CGRect, in parent: UIView, into viewsInRect: inout [UIView]) {
        if parent.clipsToBounds && !parent.bounds.intersects(rect) {
            return
        }

        if parent.layer.mask != nil && !parent.layer._web_maskMayIntersect(rect) {
            return
        }

        for view in parent.subviews {
            let subviewRect = view.convert(rect, from: parent)

            if intersects(view, subviewRect) {
                viewsInRect.append(view)
            }

            collectDescendantViews(in: subviewRect, in: view, into: &viewsInRect)
        }
    }

    private static func intersects(_ view: UIView, _ rect: CGRect) -> Bool {
        // FIXME: isUserInteractionEnabled is mostly redundant with event regions for web content layers.
        //        It is currently only needed for scroll views.
        if !view.isUserInteractionEnabled {
            return false
        }

        if view.frame.isEmpty {
            return false
        }

        if !rect.intersects(view.bounds) {
            return false
        }

        guard view is WKCompositingView else {
            return true
        }
        guard let node = WebKit.RemoteLayerTreeNode.forCALayer(view.layer) else {
            return false
        }
        return WebKit.eventRegionIntersectsRect(node, WebCore.IntRect(WebCore.FloatRect(rect)))
    }
    #endif
}

private let scrollViewScrollIndicatorClass: AnyClass? = NSClassFromString("_UIScrollViewScrollIndicator")

@objc(WKHitTesting)
@implementation
extension UIView {
    @objc(_web_findDescendantViewAtPoint:withEvent:)
    func webFindDescendantView(at point: CGPoint, with event: UIEvent?) -> UIView? {
        let viewsAtPoint = WKRemoteLayerTreeHitTesting.descendantViews(at: point, in: self, with: event)

        let log = WebKit.LogChannel.UIHitTesting().debugLog
        log.log(
            "\(address(of: self), privacy: .public) _web_findDescendantViewAtPoint (\(Float(point.x), privacy: .public),\(Float(point.y), privacy: .public)) found \(viewsAtPoint.count, privacy: .public) views"
        )

        for view in viewsAtPoint.reversed() {
            let viewAddress = address(of: view)
            if view.conforms(to: (any WKNativelyInteractible).self) {
                log.log(" \(viewAddress, privacy: .public) is natively interactible")
                let subviewPoint = view.convert(point, from: self)
                return view.hitTest(subviewPoint, with: event)
            }

            if let scrollView = view as? WKChildScrollView, let lastView = viewsAtPoint.last {
                if WKRemoteLayerTreeHitTesting.isChildScrollView(scrollView, scrolledBy: lastView) {
                    log.log(
                        " \(viewAddress, privacy: .public) is child scroll view and scrolled by \(address(of: lastView), privacy: .public)"
                    )
                    return view
                }
            }

            if let scrollIndicatorClass = scrollViewScrollIndicatorClass, view.isKind(of: scrollIndicatorClass),
                let scrollView = view.superview as? WKChildScrollView, let lastView = viewsAtPoint.last
            {
                if WKRemoteLayerTreeHitTesting.isChildScrollView(scrollView, scrolledBy: lastView) {
                    log.log(
                        " \(viewAddress, privacy: .public) is the scroll indicator of child scroll view, which is scrolled by \(address(of: lastView), privacy: .public)"
                    )
                    return view
                }
            }

            log.log(" ignoring \(Swift.String(describing: type(of: view)), privacy: .public) \(viewAddress, privacy: .public)")
        }

        log.log(
            "\(address(of: self), privacy: .public) _web_findDescendantViewAtPoint found no interactive views"
        )
        return nil
    }
}

#if HAVE_MATERIAL_HOSTING
@objc
@implementation
extension WKMaterialHostingView {
    private let hostingView: UIView
    let contentView: UIView

    override init(frame: CGRect) {
        contentView = UIView()
        hostingView = WKMaterialHostingSupport.hostingView(contentView)
        super.init(frame: frame)

        addSubview(hostingView)
    }

    /// UIView's required initializer, which overriding `init(frame:)` makes this class restate; WebKit never decodes
    /// these views.
    public required init?(coder: NSCoder) {
        contentView = UIView()
        hostingView = WKMaterialHostingSupport.hostingView(contentView)
        super.init(coder: coder)

        addSubview(hostingView)
    }

    @objc(updateHostingSize:)
    func updateHostingSize(_ size: WebCore.FloatSize) {
        hostingView.frame = CGRect(x: 0, y: 0, width: CGFloat(size.width()), height: CGFloat(size.height()))
    }

    @objc(updateMaterialEffectType:colorScheme:cornerRadius:)
    func update(
        _ materialEffectType: WKHostedMaterialEffectType,
        colorScheme: WKHostedMaterialColorScheme,
        cornerRadius: CGFloat
    ) {
        WKMaterialHostingSupport.updateHostingView(
            hostingView,
            contentView: contentView,
            materialEffectType: materialEffectType,
            colorScheme: colorScheme,
            cornerRadius: cornerRadius
        )
    }
}
#endif

@objc
@implementation
extension WKUIRemoteView {
    override init(frame: CGRect, pid: pid_t, contextID: UInt32) {
        super.init(frame: frame, pid: pid, contextID: contextID)

        #if WTF_PLATFORM_MACCATALYST
        // When running iOS apps on macOS, kCAContextIgnoresHitTest isn't respected; instead, we avoid
        // hit-testing to the remote context by disabling hit-testing on its host layer. See
        // <rdar://problem/40591107> for more details.
        WebKit.disableHitTestingOnLayer(layerHost)
        #endif
    }

    /// Restated from _UIRemoteView, which overriding `init(frame:pid:contextID:)` requires; WebKit creates these views
    /// with that initializer.
    override init(frame: CGRect) {
        super.init(frame: frame)
    }

    /// UIView's required initializer, which overriding an initializer makes this class restate; WebKit never decodes
    /// these views.
    public required init?(coder: NSCoder) {
        super.init(coder: coder)
    }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        webFindDescendantView(at: point, with: event)
    }
}

@objc
@implementation
extension WKChildScrollView {
    override init(frame: CGRect) {
        super.init(frame: frame)

        // FIXME: Likely we can remove this special case for watchOS.
        #if !WTF_PLATFORM_WATCHOS
        contentInsetAdjustmentBehavior = .never
        #endif
    }

    /// UIView's required initializer, which overriding `init(frame:)` makes this class restate; WebKit never decodes
    /// these views.
    public required init?(coder: NSCoder) {
        super.init(coder: coder)
    }

    @objc(gestureRecognizer:shouldRequireFailureOfGestureRecognizer:)
    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRequireFailureOf otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        guard let otherDeferringGestureRecognizer = otherGestureRecognizer as? WKDeferringGestureRecognizer else {
            return false
        }
        return otherDeferringGestureRecognizer.shouldDefer(gestureRecognizer)
    }

    @objc(gestureRecognizer:shouldBeRequiredToFailByGestureRecognizer:)
    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldBeRequiredToFailBy otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        guard let deferringGestureRecognizer = gestureRecognizer as? WKDeferringGestureRecognizer else {
            return false
        }
        return deferringGestureRecognizer.shouldDefer(otherGestureRecognizer)
    }
}

// What logging a pointer with %p shows.
private func address(of object: AnyObject) -> Swift.String {
    "0x" + Swift.String(UInt(bitPattern: ObjectIdentifier(object)), radix: 16)
}

// What IntPoint's and FloatRect's conversions to Core Graphics types compute.
private func cgPoint(_ point: WebCore.IntPoint) -> CGPoint {
    CGPoint(x: CGFloat(point.x()), y: CGFloat(point.y()))
}

#if ENABLE_EDITABLE_REGION
private func cgRect(_ rect: WebCore.FloatRect) -> CGRect {
    CGRect(x: CGFloat(rect.x()), y: CGFloat(rect.y()), width: CGFloat(rect.width()), height: CGFloat(rect.height()))
}
#endif

#endif // WTF_PLATFORM_IOS_FAMILY
