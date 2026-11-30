// Copyright (C) 2014-2025 Apple Inc. All rights reserved.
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

import WebKit_Internal

// The property getters and setters of a web process layer. Each setter records its change in the layer's properties, which
// the next rendering update sends to the UI process.
extension WebKit.PlatformCALayerRemote {
    @cxx
    @implementation
    override func isOpaque() -> Bool {
        m_properties.opaque
    }

    @cxx
    @implementation
    override func bounds() -> WebCore.FloatRect {
        m_properties.bounds
    }

    @cxx
    @implementation
    override func position() -> WebCore.FloatPoint3D {
        m_properties.position
    }

    @cxx
    @implementation
    override func anchorPoint() -> WebCore.FloatPoint3D {
        m_properties.anchorPoint
    }

    @cxx
    @implementation
    override func backdropRootIsOpaque() -> Bool {
        m_properties.backdropRootIsOpaque
    }

    @cxx
    @implementation
    override func isHidden() -> Bool {
        m_properties.hidden
    }

    @cxx
    @implementation
    override func contentsHidden() -> Bool {
        m_properties.contentsHidden
    }

    @cxx
    @implementation
    override func userInteractionEnabled() -> Bool {
        m_properties.userInteractionEnabled
    }

    @cxx
    @implementation
    override func backingStoreAttached() -> Bool {
        m_properties.backingStoreAttached
    }

    @cxx
    @implementation
    override func geometryFlipped() -> Bool {
        m_properties.geometryFlipped
    }

    @cxx
    @implementation
    override func isDoubleSided() -> Bool {
        m_properties.doubleSided
    }

    @cxx
    @implementation
    override func masksToBounds() -> Bool {
        m_properties.masksToBounds
    }

    @cxx
    @implementation
    override func contentsFormat() -> WebCore.ContentsFormat {
        m_properties.contentsFormat
    }

    @cxx
    @implementation
    override func opacity() -> Float {
        m_properties.opacity
    }

    @cxx
    @implementation
    override func contentsScale() -> Float {
        m_properties.contentsScale
    }

    @cxx
    @implementation
    override func cornerRadius() -> Float {
        m_properties.cornerRadius
    }

    @cxx
    @implementation
    override func videoGravity() -> WebCore.MediaPlayerVideoGravity {
        m_properties.videoGravity
    }

    @cxx
    @implementation
    override func customAppearance() -> WebCore.GraphicsLayer.CustomAppearance {
        m_properties.customAppearance
    }

    @cxx
    @implementation
    override func setIsBackdropRoot(_ isBackdropRoot: Bool) {
        m_properties.backdropRoot = isBackdropRoot
        notePropertyChanged(.BackdropRootChanged)
    }

    @cxx
    @implementation
    override func setBackdropRootIsOpaque(_ backdropRootIsOpaque: Bool) {
        m_properties.backdropRootIsOpaque = backdropRootIsOpaque
        notePropertyChanged(.BackdropRootIsOpaqueChanged)
    }

    @cxx
    @implementation
    override func setHidden(_ value: Bool) {
        if m_properties.hidden == value {
            return
        }
        m_properties.hidden = value
        notePropertyChanged(.HiddenChanged)
    }

    @cxx
    @implementation
    override func setContentsHidden(_ value: Bool) {
        if m_properties.contentsHidden == value {
            return
        }
        m_properties.contentsHidden = value
        notePropertyChanged(.ContentsHiddenChanged)
    }

    @cxx
    @implementation
    override func setUserInteractionEnabled(_ value: Bool) {
        if m_properties.userInteractionEnabled == value {
            return
        }
        m_properties.userInteractionEnabled = value
        notePropertyChanged(.UserInteractionEnabledChanged)
    }

    @cxx
    @implementation
    override func setGeometryFlipped(_ value: Bool) {
        m_properties.geometryFlipped = value
        notePropertyChanged(.GeometryFlippedChanged)
    }

    @cxx
    @implementation
    override func setDoubleSided(_ value: Bool) {
        m_properties.doubleSided = value
        notePropertyChanged(.DoubleSidedChanged)
    }

    @cxx
    @implementation
    override func setMasksToBounds(_ value: Bool) {
        if m_properties.masksToBounds == value {
            return
        }
        m_properties.masksToBounds = value
        notePropertyChanged(.MasksToBoundsChanged)
    }

    @cxx
    @implementation
    override func setMinificationFilter(_ value: WebCore.PlatformCALayer.FilterType) {
        m_properties.minificationFilter = value
        notePropertyChanged(.MinificationFilterChanged)
    }

    @cxx
    @implementation
    override func setMagnificationFilter(_ value: WebCore.PlatformCALayer.FilterType) {
        m_properties.magnificationFilter = value
        notePropertyChanged(.MagnificationFilterChanged)
    }

    @cxx
    @implementation
    override func setBorderWidth(_ value: Float) {
        if m_properties.borderWidth == value {
            return
        }
        m_properties.borderWidth = value
        notePropertyChanged(.BorderWidthChanged)
    }

    @cxx
    @implementation
    override func setOpacity(_ value: Float) {
        m_properties.opacity = value
        notePropertyChanged(.OpacityChanged)
    }

    @cxx
    @implementation
    override func setBlendMode(_ blendMode: WebCore.BlendMode) {
        m_properties.blendMode = blendMode
        notePropertyChanged(.BlendModeChanged)
    }

    @cxx
    @implementation
    override func setSpeed(_ value: Float) {
        m_properties.speed = value
        notePropertyChanged(.SpeedChanged)
    }

    @cxx
    @implementation
    override func setTimeOffset(_ value: CFTimeInterval) {
        m_properties.timeOffset = value
        notePropertyChanged(.TimeOffsetChanged)
    }

    @cxx
    @implementation
    override func setCornerRadius(_ value: Float) {
        if m_properties.cornerRadius == value {
            return
        }
        m_properties.cornerRadius = value
        notePropertyChanged(.CornerRadiusChanged)
    }

    @cxx
    @implementation
    override func setHidesFromScreenCapture(_ hides: Bool) {
        m_properties.hidesFromScreenCapture = hides
        notePropertyChanged(.HidesFromScreenCaptureChanged)
    }

    @cxx
    @implementation
    override func setAntialiasesEdges(_ antialiases: Bool) {
        if m_properties.antialiasesEdges == antialiases {
            return
        }
        m_properties.antialiasesEdges = antialiases
        notePropertyChanged(.AntialiasesEdgesChanged)
    }

    @cxx
    @implementation
    override func setVideoGravity(_ gravity: WebCore.MediaPlayerVideoGravity) {
        if m_properties.videoGravity == gravity {
            return
        }
        m_properties.videoGravity = gravity
        notePropertyChanged(.VideoGravityChanged)
    }

    @cxx
    @implementation
    override func updateCustomAppearance(_ customAppearance: WebCore.GraphicsLayer.CustomAppearance) {
        if m_properties.customAppearance == customAppearance {
            return
        }
        m_properties.customAppearance = customAppearance
        notePropertyChanged(.CustomAppearanceChanged)
    }

    @cxx
    @implementation
    override func setOpaque(_ value: Bool) {
        m_properties.opaque = value
        updateBackingStore()
    }

    @cxx
    @implementation
    override func acceleratesDrawing() -> Bool {
        m_acceleratesDrawing
    }

    @cxx
    @implementation
    override func setAcceleratesDrawing(_ acceleratesDrawing: Bool) {
        m_acceleratesDrawing = acceleratesDrawing
        updateBackingStore()
    }

    @cxx
    @implementation
    override func setContentsFormat(_ contentsFormat: WebCore.ContentsFormat) {
        if m_properties.contentsFormat == contentsFormat {
            return
        }
        m_properties.contentsFormat = contentsFormat
        updateBackingStore()
    }

    @cxx
    @implementation
    func requiresCustomAppearanceUpdateOnBoundsChange() -> Bool {
        m_properties.customAppearance == .ScrollingShadow
    }

    // We can't return early when the position has not changed: GraphicsLayerCA::syncPosition() may have changed the
    // GraphicsLayer's position without a geometry update, and a later GraphicsLayerCA::setPosition() must still send
    // the position to the UI process.
    @cxx
    @implementation
    func setPositionByValue(_ value: WebCore.FloatPoint3D) {
        m_properties.position = value
        notePropertyChanged(.PositionChanged)
    }

    @cxx
    @implementation
    func setAnchorPointByValue(_ value: WebCore.FloatPoint3D) {
        m_properties.anchorPoint = value
        notePropertyChanged(.AnchorPointChanged)
    }

    @cxx
    @implementation
    func setContentsRectByValue(_ value: WebCore.FloatRect) {
        m_properties.contentsRect = value
        notePropertyChanged(.ContentsRectChanged)
    }

    @cxx
    @implementation
    override func backgroundColor() -> WebCore.Color {
        m_properties.backgroundColor
    }

    @cxx
    @implementation
    override func shapeWindRule() -> WebCore.WindRule {
        assert(layerType() == .LayerTypeShapeLayer)
        return m_properties.windRule
    }

    @cxx
    @implementation
    override func setShapeWindRule(_ windRule: WebCore.WindRule) {
        assert(layerType() == .LayerTypeShapeLayer)
        m_properties.windRule = windRule
        notePropertyChanged(.WindRuleChanged)
    }
}

// The layer's paths, its hosting context and its platform-gated properties. Each getter reads one field, and each setter
// records its change only when the value differs.
extension WebKit.PlatformCALayerRemote {
    @cxx
    @implementation
    override func shadowPath() -> WebCore.Path {
        m_properties.shadowPath
    }

    @cxx
    @implementation
    override func shapePath() -> WebCore.Path {
        assert(layerType() == .LayerTypeShapeLayer)
        return m_properties.shapePath
    }

    @cxx
    @implementation
    override func hasContents() -> Bool {
        Bool(fromCxx: m_properties.backingStoreOrProperties.store)
    }

    // Only a hosting layer has a hosting context; it overrides this.
    @cxx
    @implementation
    func hostingContextID() -> UInt32 {
        assertionFailure()
        return 0
    }

    #if ENABLE_SCROLLING_THREAD
    @cxx
    @implementation
    override func scrollingNodeID() -> WebKit.OptionalScrollingNodeID {
        m_properties.scrollingNodeID.asOptional()
    }

    @cxx
    @implementation
    override func setScrollingNodeID(_ nodeID: WebKit.OptionalScrollingNodeID) {
        // Swift does not use ScrollingNodeID's operator==, so the two are compared through isEqual().
        switch (Optional(fromCxx: nodeID), Optional(fromCxx: m_properties.scrollingNodeID.asOptional())) {
        case (nil, nil):
            return
        case (let newNodeID?, let oldNodeID?) where newNodeID.isEqual(oldNodeID):
            return
        default:
            break
        }

        m_properties.scrollingNodeID = .init(nodeID)
        notePropertyChanged(.ScrollingNodeIDChanged)
    }
    #endif

    #if HAVE_SUPPORT_HDR_DISPLAY
    @cxx
    @implementation
    override func setTonemappingEnabled(_ value: Bool) {
        if m_properties.tonemappingEnabled == value {
            return
        }
        m_properties.tonemappingEnabled = value
        notePropertyChanged(.TonemappingEnabledChanged)
    }

    @cxx
    @implementation
    override func tonemappingEnabled() -> Bool {
        m_properties.tonemappingEnabled
    }
    #endif

    #if HAVE_CORE_MATERIAL
    @cxx
    @implementation
    override func appleVisualEffectData() -> WebCore.AppleVisualEffectData {
        m_properties.appleVisualEffectData
    }

    @cxx
    @implementation
    override func setAppleVisualEffectData(_ effectData: WebCore.AppleVisualEffectData) {
        if m_properties.appleVisualEffectData == effectData {
            return
        }
        m_properties.appleVisualEffectData = effectData
        notePropertyChanged(.AppleVisualEffectChanged)
    }
    #endif
}

// A clone copies the layer's geometry, appearance and filters. The getters and setters are called through the base
// class: Swift cannot call the overrides it implements itself, and a tiled layer overrides isOpaque() and contentsScale().
// The transforms and the rounded rect come from the C++ getters, which copy them out of their unique_ptr.
extension WebKit.PlatformCALayerRemote {
    @cxx
    @implementation
    func updateClonedLayerProperties(_ clone: WebKit.PlatformCALayerRemote, _ copyContents: Bool) {
        let cloneLayer: WebCore.PlatformCALayer = clone
        let layer: WebCore.PlatformCALayer = self
        clone.setPosition(layer.position())
        cloneLayer.setBounds(layer.bounds())
        clone.setAnchorPoint(layer.anchorPoint())

        if Bool(fromCxx: m_properties.transform) {
            cloneLayer.setTransform(layer.transform())
        }

        if Bool(fromCxx: m_properties.sublayerTransform) {
            cloneLayer.setSublayerTransform(layer.sublayerTransform())
        }

        if copyContents {
            copyContentsTo(clone)
        }

        cloneLayer.setMasksToBounds(layer.masksToBounds())
        cloneLayer.setDoubleSided(layer.isDoubleSided())
        cloneLayer.setOpaque(layer.isOpaque())
        cloneLayer.setBackgroundColor(layer.backgroundColor())
        cloneLayer.setContentsScale(layer.contentsScale())
        cloneLayer.setCornerRadius(layer.cornerRadius())
        cloneLayer.setVideoGravity(layer.videoGravity())
        cloneLayer.setBackdropRootIsOpaque(layer.backdropRootIsOpaque())

        if !m_properties.shapePath.isEmpty() {
            cloneLayer.setShapePath(m_properties.shapePath)
        }

        if Bool(fromCxx: m_properties.shapeRoundedRect) {
            cloneLayer.setShapeRoundedRect(layer.shapeRoundedRect())
        }

        if Bool(fromCxx: m_properties.filters) {
            cloneLayer.copyFiltersFrom(layer)
        }

        cloneLayer.updateCustomAppearance(layer.customAppearance())
    }

    #if ENABLE_THREADED_ANIMATIONS
    @cxx
    @implementation
    override func setAnimationExtent(_ animationExtent: WebKit.OptionalFloatRect) {
        switch (Optional(fromCxx: m_properties.animationExtent), Optional(fromCxx: animationExtent)) {
        case (nil, nil):
            return
        case (let oldExtent?, let newExtent?) where oldExtent == newExtent:
            return
        default:
            break
        }
        m_properties.animationExtent = animationExtent
        notePropertyChanged(.AnimationExtentChanged)
    }
    #endif

    @cxx
    @implementation
    func moveToContext(_ context: WebKit.RemoteLayerTreeContext) {
        let oldContext = m_context.get()

        #if HAVE_AVKIT
        if let videoElement = oldContext?.videoElementForLayer(layerID()).get() {
            context.layerDidEnterContext(self, layerType(), videoElement)
        } else {
            context.layerDidEnterContext(self, layerType())
        }
        #else
        context.layerDidEnterContext(self, layerType())
        #endif

        oldContext?.layerWillLeaveContext(self)

        setContext(context)

        m_properties.notePropertiesChanged(m_properties.everChangedProperties)
    }

    @cxx
    @implementation
    override func setNeedsDisplay() {
        if !m_properties.backingStoreAttached {
            return
        }

        ensureBackingStore()

        setBackingStoreNeedsDisplay()
    }
}

// The layer's child list, display colour space, cloned contents and, on visionOS, separated-layer state. The child
// list is rebuilt only when a transaction finds the children changed.
extension WebKit.PlatformCALayerRemote {
    @cxx
    @implementation
    func updateChildrenPropertyIfNeeded() {
        if m_properties.changedProperties.contains(.ChildrenChanged) {
            var children = WebKit.PlatformLayerIdentifierVector()
            children.reserveInitialCapacity(m_children.size())
            for index in 0..<m_children.size() {
                guard let child = m_children[index].get() else {
                    preconditionFailure("updateChildrenPropertyIfNeeded with a null child")
                }
                children.append(consuming: child.layerID())
            }
            m_properties.children = children
        }
    }

    @cxx
    @implementation
    func displayColorSpace(_ contentsFormat: WebCore.ContentsFormat) -> WebCore.ColorSpace {
        #if WTF_PLATFORM_IOS_FAMILY
        if let displayColorSpace = Optional(fromCxx: WebCore.contentsFormatExtendedColorSpace(contentsFormat)) {
            return displayColorSpace
        }
        #else
        if let context = context(), let displayColorSpace = Optional(fromCxx: context.displayColorSpace()) {
            #if ENABLE_PIXEL_FORMAT_RGBA16F
            if contentsFormat == .RGBA16F, let extendedDisplayColorSpace = Optional(fromCxx: displayColorSpace.asExtended()) {
                return extendedDisplayColorSpace
            }
            #endif
            return displayColorSpace
        }
        #endif
        return WebKit.PlatformCALayerRemote.sRGBColorSpace()
    }

    @cxx
    @implementation
    override func copyContentsFromLayer(_ layer: WebCore.PlatformCALayer?) {
        if let context = context(), m_properties.changedProperties.isEmpty() {
            context.layerPropertyChangedWhileBuildingTransaction(self)
        }
        notePropertyChanged(.ClonedContentsChanged)
    }

    #if HAVE_CORE_ANIMATION_SEPARATED_LAYERS
    @cxx
    @implementation
    override func isSeparated() -> Bool {
        m_properties.isSeparated
    }

    @cxx
    @implementation
    override func setIsSeparated(_ value: Bool) {
        if m_properties.isSeparated == value {
            return
        }
        m_properties.isSeparated = value
        notePropertyChanged(.SeparatedChanged)
    }

    #if HAVE_CORE_ANIMATION_SEPARATED_PORTALS
    @cxx
    @implementation
    override func isSeparatedPortal() -> Bool {
        m_properties.isSeparatedPortal
    }

    @cxx
    @implementation
    override func setIsSeparatedPortal(_ value: Bool) {
        if m_properties.isSeparatedPortal == value {
            return
        }
        m_properties.isSeparatedPortal = value
        notePropertyChanged(.SeparatedPortalChanged)
    }

    @cxx
    @implementation
    override func isDescendentOfSeparatedPortal() -> Bool {
        m_properties.isDescendentOfSeparatedPortal
    }

    @cxx
    @implementation
    override func setIsDescendentOfSeparatedPortal(_ value: Bool) {
        if m_properties.isDescendentOfSeparatedPortal == value {
            return
        }
        m_properties.isDescendentOfSeparatedPortal = value
        notePropertyChanged(.DescendentOfSeparatedPortalChanged)
    }
    #endif
    #endif
}

// The setters whose C++ virtual takes a reference, which forward their value here, and the members that ask the
// layer's backing store, which exists only while the layer draws its own contents.
extension WebKit.PlatformCALayerRemote {
    @cxx
    @implementation
    func setNeedsDisplayInRectByValue(_ rect: WebCore.FloatRect) {
        if !m_properties.backingStoreAttached {
            return
        }

        ensureBackingStore()

        // FIXME: Need to map this through contentsRect/etc.
        guard let store = backingStore() else {
            preconditionFailure("setNeedsDisplayInRect without a backing store")
        }
        store.setNeedsDisplay(WebCore.enclosingIntRect(rect))
    }

    @cxx
    @implementation
    override func needsDisplay() -> Bool {
        backingStore()?.needsDisplay() ?? false
    }

    @cxx
    @implementation
    override func backingStoreBytesPerPixel() -> UInt32 {
        backingStore()?.bytesPerPixel() ?? 4
    }

    #if HAVE_SUPPORT_HDR_DISPLAY
    @cxx
    @implementation
    override func setNeedsDisplayIfEDRHeadroomExceeds(_ headroom: Float) -> Bool {
        backingStore()?.setNeedsDisplayIfEDRHeadroomExceeds(headroom) ?? false
    }
    #endif

    @cxx
    @implementation
    func recursiveMarkWillBeDisplayedWithRenderingSuppresion() {
        if let store = backingStore(), m_properties.backingStoreAttached {
            _ = store.layerWillBeDisplayedWithRenderingSuppression()
        }

        for index in 0..<m_children.size() {
            guard let child = m_children[index].get() else {
                preconditionFailure("recursiveMarkWillBeDisplayedWithRenderingSuppresion with a null child")
            }
            WebKit.downcastToPlatformCALayerRemote(child).get()?.recursiveMarkWillBeDisplayedWithRenderingSuppresion()
        }
    }

    @cxx
    @implementation
    func setBoundsByValue(_ value: WebCore.FloatRect) {
        if value == m_properties.bounds {
            return
        }

        m_properties.bounds = value
        notePropertyChanged(.BoundsChanged)

        if requiresCustomAppearanceUpdateOnBoundsChange() {
            notePropertyChanged(.CustomAppearanceChanged)
        }

        updateBackingStore()
    }

    @cxx
    @implementation
    func setBackgroundColorByValue(_ value: WebCore.Color) {
        if value == m_properties.backgroundColor {
            return
        }

        m_properties.backgroundColor = value
        notePropertyChanged(.BackgroundColorChanged)
    }

    @cxx
    @implementation
    func setBorderColorByValue(_ value: WebCore.Color) {
        if value == m_properties.borderColor {
            return
        }

        m_properties.borderColor = value
        notePropertyChanged(.BorderColorChanged)
    }

    @cxx
    @implementation
    func setNameByValue(_ value: WTF.String) {
        m_properties.name = value
        notePropertyChanged(.NameChanged)
    }

    @cxx
    @implementation
    func setShadowPathByValue(_ path: WebCore.Path) {
        if m_properties.shadowPath.definitelyEqual(path) {
            return
        }

        m_properties.shadowPath = path
        notePropertyChanged(.ShadowPathChanged)
    }

    @cxx
    @implementation
    func setShapePathByValue(_ path: WebCore.Path) {
        assert(layerType() == .LayerTypeShapeLayer)
        m_properties.shapePath = path
        notePropertyChanged(.ShapePathChanged)
    }

    @cxx
    @implementation
    func setEventRegionByValue(_ eventRegion: WebCore.EventRegion) {
        if m_properties.eventRegion == eventRegion {
            return
        }

        m_properties.eventRegion = eventRegion
        notePropertyChanged(.EventRegionChanged)
    }
}

extension WebKit.PlatformCALayerRemote {
    @cxx
    @implementation
    func updateBackingStore() {
        guard let store = backingStore() else {
            return
        }
        assert(m_properties.backingStoreAttached)

        // contentsFormat() is virtual (the tiled backing layer overrides it), and Swift cannot call its own
        // implementation of a C++ override, so the call goes through the base class.
        let layer: WebCore.PlatformCALayer = self
        var parameters = WebKit.RemoteLayerBackingStore.Parameters()
        parameters.type = m_acceleratesDrawing ? .IOSurface : .Bitmap
        parameters.size = m_properties.bounds.size()
        parameters.contentsFormat = Self.backingStoreContentsFormat(layer.contentsFormat(), parameters.type)
        parameters.colorSpace = displayColorSpace(parameters.contentsFormat)
        parameters.scale = m_properties.contentsScale
        parameters.isOpaque = m_properties.opaque
        #if ENABLE_RE_DYNAMIC_CONTENT_SCALING
        parameters.includeDisplayList = shouldIncludeDisplayListInBackingStore()
        #endif
        store.ensureBackingStore(parameters)
    }

    // Bitmap backing stores are drawn with CGBitmapContexts, which cannot represent the 10-bit IOSurface formats
    // (RGB10A8 is bi-planar), so they use half-float for those.
    private static func backingStoreContentsFormat(
        _ contentsFormat: WebCore.ContentsFormat,
        _ type: WebKit.RemoteLayerBackingStore.`Type`
    ) -> WebCore.ContentsFormat {
        #if ENABLE_PIXEL_FORMAT_RGB10
        if type == .Bitmap && contentsFormat == .RGBA10 {
            #if ENABLE_PIXEL_FORMAT_RGBA16F
            return .RGBA16F
            #else
            return .RGBA8
            #endif
        }
        #endif
        return contentsFormat
    }

    @cxx
    @implementation
    override func removeAllSublayers() {
        let layersToRemove = m_children
        for layer in layersToRemove {
            layer.get()?.removeFromSuperlayer()
        }
        assert(m_children.isEmpty())
        notePropertyChanged(.ChildrenChanged)
    }

    @cxx
    @implementation
    override func setBackingStoreAttached(_ attached: Bool) {
        if m_properties.backingStoreAttached == attached {
            return
        }
        m_properties.backingStoreAttached = attached
        notePropertyChanged(.BackingStoreAttachmentChanged)
        if attached {
            // Swift cannot call its own implementation of a C++ override, so the call goes through the base class.
            let layer: WebCore.PlatformCALayer = self
            layer.setNeedsDisplay()
        } else {
            m_properties.backingStoreOrProperties.store.reset()
        }
    }
}
