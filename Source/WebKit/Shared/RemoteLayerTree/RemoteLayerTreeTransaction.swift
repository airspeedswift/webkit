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

private typealias TextStream = RemoteLayerTreeTextStream

extension RemoteLayerTreeTextStream {
    // The TextStream form of a C++ value written inside the current group.
    fileprivate func text(_ format: (Int32) -> WTF.String) -> String {
        format(Int32(indent)).description
    }

    // TextStream::dumpProperty(name, value) for a C++ value: its text is written one group further in.
    fileprivate mutating func dumpProperty(_ name: String, cxx format: (Int32) -> WTF.String) {
        let value = format(Int32(indent + 1)).description
        dumpProperty(name, value)
    }
}

extension WebKit.RemoteLayerTreeTransaction {
    @cxx
    @implementation
    func description() -> WTF.String {
        var ts = TextStream()

        ts.startGroup()
        ts.append("layer tree")

        let contentsSize = contentsSize()
        ts.dumpProperty("contentsSize") { WebKit.textForSwift(contentsSize, $0) }
        let scrollGeometryContentSize = scrollGeometryContentSize()
        ts.dumpProperty("scrollGeometryContentSize") { WebKit.textForSwift(scrollGeometryContentSize, $0) }
        let scrollOrigin = scrollOrigin()
        if scrollOrigin.x() != 0 || scrollOrigin.y() != 0 {
            ts.dumpProperty("scrollOrigin") { WebKit.textForSwift(scrollOrigin, $0) }
        }

        let rootLayerID = rootLayerID()
        ts.dumpProperty("root-layer") { WebKit.textForSwift(rootLayerID, $0) }
        if let hostedIdentifier = remoteContextHostedIdentifier().asOptional().value {
            ts.dumpProperty("hosted-identifier") { WebKit.textForSwift(hostedIdentifier, $0) }
        }

        if createdLayerCountForSwift() > 0 {
            ts.group { ts in
                ts.append("created-layers")
                for index in 0..<createdLayerCountForSwift() {
                    describeCreatedLayer(&ts, self[WebKit.RemoteLayerTreeTransaction.CreatedLayerIndex(value: index)])
                }
            }
        }

        describeChangedLayers(&ts)

        if destroyedLayerCountForSwift() > 0 {
            let destroyedLayerIDs = destroyedLayerIDsForSwift()
            ts.dumpProperty("destroyed-layers") { WebKit.textForSwift(destroyedLayerIDs, $0) }
        }

        ts.endGroup()

        return ts.release
    }

    private func describeCreatedLayer(
        _ ts: inout TextStream,
        _ createdLayer: borrowing WebKit.RemoteLayerTreeTransaction.LayerCreationProperties
    ) {
        let type = createdLayer.type
        let layerID = createdLayer.layerID
        ts.group { ts in
            ts.append(ts.text { WebKit.textForSwift(type, $0) })
            ts.append(" ")
            ts.append(ts.text { WebKit.textForSwift(layerID, $0) })
            if let hostIdentifier = createdLayer.hostIdentifier().value {
                ts.append("(host " + ts.text { WebKit.textForSwift(hostIdentifier, $0) } + ")")
            }
            switch type {
            case .LayerTypeAVPlayerLayer, .LayerTypeCustom:
                ts.append(" (context-id " + String(createdLayer.hostingContextID()) + ")")
            #if ENABLE_MODEL_ELEMENT
            case .LayerTypeModelLayer:
                let model = createdLayer.modelTextForSwift().description
                if !model.isEmpty {
                    ts.append(" (model " + model + ")")
                }
            #endif
            #if HAVE_CORE_ANIMATION_SEPARATED_LAYERS
            case .LayerTypeSeparatedImageLayer:
                ts.append(" (separated image)")
            #endif
            default:
                break
            }
        }
    }

    private func describeChangedLayers(_ ts: inout TextStream) {
        let layerIDs = sortedChangedLayerIDsForSwift()
        if layerIDs.isEmpty() {
            return
        }

        ts.group { ts in
            ts.append("changed-layers")
            for index in 0..<layerIDs.size() {
                let layerID = layerIDs[index]
                Self.describeLayer(&ts, layerID, self[layerID])
            }
        }
    }

    private static func describeLayer(
        _ ts: inout TextStream,
        _ layerID: WebCore.PlatformLayerIdentifier,
        _ properties: borrowing WebKit.LayerProperties
    ) {
        ts.startGroup()
        ts.append("layer " + ts.text { WebKit.textForSwift(layerID, $0) })

        let changed = properties.changedProperties

        if changed.contains(.NameChanged) {
            ts.dumpProperty("name", properties.name.description)
        }
        if changed.contains(.ChildrenChanged) {
            let children = properties.children
            ts.dumpProperty("children") { WebKit.textForSwift(children, $0) }
        }
        if changed.contains(.PositionChanged) {
            let position = properties.position
            ts.dumpProperty("position") { WebKit.textForSwift(position, $0) }
        }
        if changed.contains(.BoundsChanged) {
            let bounds = properties.bounds
            ts.dumpProperty("bounds") { WebKit.textForSwift(bounds, $0) }
        }
        if changed.contains(.AnchorPointChanged) {
            let anchorPoint = properties.anchorPoint
            ts.dumpProperty("anchorPoint") { WebKit.textForSwift(anchorPoint, $0) }
        }
        if changed.contains(.BackgroundColorChanged) {
            let backgroundColor = properties.backgroundColor
            ts.dumpProperty("backgroundColor") { WebKit.textForSwift(backgroundColor, $0) }
        }
        if changed.contains(.BorderColorChanged) {
            let borderColor = properties.borderColor
            ts.dumpProperty("borderColor") { WebKit.textForSwift(borderColor, $0) }
        }
        if changed.contains(.BorderWidthChanged) {
            ts.dumpProperty("borderWidth", TextStream.format(Double(properties.borderWidth)))
        }
        if changed.contains(.OpacityChanged) {
            ts.dumpProperty("opacity", TextStream.format(Double(properties.opacity)))
        }
        if changed.contains(.TransformChanged) {
            let transform = properties.transformOrIdentity()
            ts.dumpProperty("transform") { WebKit.textForSwift(transform, $0) }
        }
        if changed.contains(.SublayerTransformChanged) {
            let sublayerTransform = properties.sublayerTransformOrIdentity()
            ts.dumpProperty("sublayerTransform") { WebKit.textForSwift(sublayerTransform, $0) }
        }
        if changed.contains(.HiddenChanged) {
            ts.dumpProperty("hidden", TextStream.format(properties.hidden))
        }
        if changed.contains(.GeometryFlippedChanged) {
            ts.dumpProperty("geometryFlipped", TextStream.format(properties.geometryFlipped))
        }
        if changed.contains(.DoubleSidedChanged) {
            ts.dumpProperty("doubleSided", TextStream.format(properties.doubleSided))
        }
        if changed.contains(.MasksToBoundsChanged) {
            ts.dumpProperty("masksToBounds", TextStream.format(properties.masksToBounds))
        }
        if changed.contains(.ContentsHiddenChanged) {
            ts.dumpProperty("contentsHidden", TextStream.format(properties.contentsHidden))
        }
        if changed.contains(.MaskLayerChanged) {
            let maskLayerID = properties.maskLayerID
            ts.dumpProperty("maskLayer") { WebKit.textForSwift(maskLayerID, $0) }
        }
        if changed.contains(.ClonedContentsChanged) {
            let clonedLayerID = properties.clonedLayerID
            ts.dumpProperty("clonedLayer") { WebKit.textForSwift(clonedLayerID, $0) }
        }
        #if ENABLE_SCROLLING_THREAD
        if changed.contains(.ScrollingNodeIDChanged) {
            let scrollingNodeID = properties.scrollingNodeID
            ts.dumpProperty("scrollingNodeID") { WebKit.textForSwift(scrollingNodeID, $0) }
        }
        #endif
        if changed.contains(.ContentsRectChanged) {
            let contentsRect = properties.contentsRect
            ts.dumpProperty("contentsRect") { WebKit.textForSwift(contentsRect, $0) }
        }
        if changed.contains(.ContentsScaleChanged) {
            ts.dumpProperty("contentsScale", TextStream.format(Double(properties.contentsScale)))
        }
        if changed.contains(.CornerRadiusChanged) {
            ts.dumpProperty("cornerRadius", TextStream.format(Double(properties.cornerRadius)))
        }
        if changed.contains(.ShapeRoundedRectChanged) {
            let shapeRect = properties.shapeRoundedRectValue().value ?? WebCore.FloatRoundedRect(WebCore.FloatRect(), WebCore.CornerRadii())
            ts.dumpProperty("shapeRect") { WebKit.textForSwift(shapeRect, $0) }
        }
        if changed.contains(.MinificationFilterChanged) {
            let minificationFilter = properties.minificationFilter
            ts.dumpProperty("minificationFilter") { WebKit.textForSwift(minificationFilter, $0) }
        }
        if changed.contains(.MagnificationFilterChanged) {
            let magnificationFilter = properties.magnificationFilter
            ts.dumpProperty("magnificationFilter") { WebKit.textForSwift(magnificationFilter, $0) }
        }
        if changed.contains(.BlendModeChanged) {
            let blendMode = properties.blendMode
            ts.dumpProperty("blendMode") { WebKit.textForSwift(blendMode, $0) }
        }
        if changed.contains(.SpeedChanged) {
            ts.dumpProperty("speed", TextStream.format(Double(properties.speed)))
        }
        if changed.contains(.TimeOffsetChanged) {
            ts.dumpProperty("timeOffset", TextStream.format(properties.timeOffset))
        }
        if changed.contains(.BackingStoreChanged) {
            if properties.hasBackingStorePropertiesForSwift() {
                ts.dumpProperty("backingStore", properties.backingStorePropertiesTextForSwift(Int32(ts.indent + 1)).description)
            } else {
                ts.dumpProperty("backingStore", "removed")
            }
        }
        if changed.contains(.BackingStoreAttachmentChanged) {
            ts.dumpProperty("backingStoreAttached", TextStream.format(properties.backingStoreAttached))
        }
        if changed.contains(.FiltersChanged) {
            let filters = properties.filtersOrEmpty()
            ts.dumpProperty("filters") { WebKit.textForSwift(filters, $0) }
        }
        if changed.contains(.AnimationsChanged) {
            let addedAnimations = properties.animationChanges.addedAnimations
            for index in 0..<addedAnimations.size() {
                let keyAndAnimation = addedAnimations[index]
                let animation = keyAndAnimation.second
                ts.dumpProperty("animation " + keyAndAnimation.first.description) { WebKit.textForSwift(animation, $0) }
            }
            let removedKeys = properties.animationChanges.keysOfAnimationsToRemoveForSwift()
            for index in 0..<removedKeys.size() {
                ts.dumpProperty("removed animation", removedKeys[index].description)
            }
        }
        if changed.contains(.AntialiasesEdgesChanged) {
            ts.dumpProperty("antialiasesEdges", TextStream.format(properties.antialiasesEdges))
        }
        if changed.contains(.CustomAppearanceChanged) {
            let customAppearance = properties.customAppearance
            ts.dumpProperty("customAppearance") { WebKit.textForSwift(customAppearance, $0) }
        }
        if changed.contains(.UserInteractionEnabledChanged) {
            ts.dumpProperty("userInteractionEnabled", TextStream.format(properties.userInteractionEnabled))
        }
        if changed.contains(.EventRegionChanged) {
            let eventRegion = properties.eventRegion
            ts.dumpProperty("eventRegion") { WebKit.textForSwift(eventRegion, $0) }
        }
        #if ENABLE_INTERACTION_REGIONS_IN_EVENT_REGION
        if changed.contains(.VisibleRectChanged) {
            let visibleRect = properties.visibleRect
            ts.dumpProperty("visibleRect") { WebKit.textForSwift(visibleRect, $0) }
        }
        #endif
        #if HAVE_CORE_ANIMATION_SEPARATED_LAYERS
        if changed.contains(.SeparatedChanged) {
            ts.dumpProperty("isSeparated", TextStream.format(properties.isSeparated))
        }
        #if HAVE_CORE_ANIMATION_SEPARATED_PORTALS
        if changed.contains(.SeparatedPortalChanged) {
            ts.dumpProperty("isSeparatedPortal", TextStream.format(properties.isSeparatedPortal))
        }
        if changed.contains(.DescendentOfSeparatedPortalChanged) {
            ts.dumpProperty("isDescendentOfSeparatedPortal", TextStream.format(properties.isDescendentOfSeparatedPortal))
        }
        #endif
        #endif
        if changed.contains(.VideoGravityChanged) {
            let videoGravity = properties.videoGravity
            ts.dumpProperty("videoGravity") { WebKit.textForSwift(videoGravity, $0) }
        }
        #if HAVE_CORE_MATERIAL
        if changed.contains(.AppleVisualEffectChanged) {
            let appleVisualEffectData = properties.appleVisualEffectData
            ts.dumpProperty("appleVisualEffectData") { WebKit.textForSwift(appleVisualEffectData, $0) }
        }
        #endif
        if changed.contains(.ShadowPathChanged) {
            ts.dumpProperty("shadowPath", properties.shadowPath.isEmpty() ? "empty" : "set")
        }
        if changed.contains(.HidesFromScreenCaptureChanged) {
            ts.dumpProperty("hidesFromScreenCapture", TextStream.format(properties.hidesFromScreenCapture))
        }
        #if ENABLE_THREADED_ANIMATIONS
        if changed.contains(.AnimationExtentChanged) {
            if let animationExtent = properties.animationExtent.value {
                ts.dumpProperty("animationExtent") { WebKit.textForSwift(animationExtent, $0) }
            } else {
                ts.dumpProperty("animationExtent", "unknown")
            }
        }
        #endif
        if let displayOnlyImage = properties.displayOnlyImage.asOptional().value {
            ts.dumpProperty("displayOnlyImage") { WebKit.textForSwift(displayOnlyImage, $0) }
        }

        ts.endGroup()
    }
}

extension WebKit.RemoteLayerTreeTransaction {
    @cxx
    @implementation
    func setRootLayerID(_ rootLayerID: WebCore.PlatformLayerIdentifier) {
        m_rootLayerID = .init(rootLayerID)
    }

    @cxx
    @implementation
    func copyRootStateFrom(_ other: borrowing WebKit.RemoteLayerTreeTransaction) {
        m_rootLayerID = other.m_rootLayerID
        m_remoteContextHostedIdentifier = other.m_remoteContextHostedIdentifier
        m_contentsSize = other.m_contentsSize
        m_scrollGeometryContentSize = other.m_scrollGeometryContentSize
        m_scrollOrigin = other.m_scrollOrigin
        m_scrollPosition = other.m_scrollPosition
        // No need to copy m_timelinesUpdate: timelines are registered with the page-wide drawing area, not per layer tree.
    }

    @cxx
    @implementation
    func hasAnyLayerChanges() -> Bool {
        hasChangedLayers()
            || !m_createdLayers.isEmpty()
            || !m_destroyedLayerIDs.isEmpty()
            || !m_layerIDsWithNewlyUnreachableBackingStore.isEmpty()
    }
}
