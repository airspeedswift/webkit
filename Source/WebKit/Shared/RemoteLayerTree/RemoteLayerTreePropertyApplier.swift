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

import QuartzCore
import WebKit_Internal

/// Applies the changed properties of one layer to its Core Animation layer.
///
/// `properties` is borrowed from the caller's commit. `Path::platformPath()` caches into its `shapePath` and
/// `shadowPath` through it; Swift reads neither.
///
/// Returns false if Core Animation threw on a value (a NaN position or bounds, an invalid shape path) and the rest
/// were skipped.
@_expose(Cxx)
@discardableResult
func applyRemoteLayerTreePropertiesToLayer(
    _ layer: CALayer,
    _ node: WebKit.RemoteLayerTreeNode?,
    _ host: WebKit.RemoteLayerTreeHost?,
    _ properties: borrowing WebKit.LayerProperties
) -> Bool {
    guard layer.applyGeometry(node, host, properties) else {
        return false
    }
    guard layer.applyAppearance(host, properties) else {
        return false
    }
    guard layer.applyBackingStoreAndAnimations(node, host, properties) else {
        return false
    }
    guard layer.applyCompositing(node, properties) else {
        return false
    }

    if properties.changedProperties.contains(.ShadowPathChanged) {
        _ = WKRemoteLayerTreeBarrierSetShadowPath(layer, WebCore.createPlatformPath(properties.shadowPath))
    }
    return true
}

/// Applies the part of a layer's properties the host applies before its mask.
///
/// Returns false if Core Animation threw and the rest were skipped; the host then applies neither the mask nor the rest.
func applyRemoteLayerTreePropertiesBeforeMask(
    _ node: WebKit.RemoteLayerTreeNode,
    _ layer: CALayer?,
    _ host: WebKit.RemoteLayerTreeHost,
    _ properties: borrowing WebKit.LayerProperties
) -> Bool {
    guard let layer else {
        return true
    }
    guard applyRemoteLayerTreePropertiesToLayer(layer, node, host, properties) else {
        return false
    }
    if properties.changedProperties.contains(.EventRegionChanged) {
        node.setEventRegion(properties.eventRegion)
    }
    return true
}

extension CALayer {
    fileprivate func applyGeometry(
        _ node: WebKit.RemoteLayerTreeNode?,
        _ host: WebKit.RemoteLayerTreeHost?,
        _ properties: borrowing WebKit.LayerProperties
    ) -> Bool {
        let changed = properties.changedProperties

        if changed.contains(.PositionChanged) {
            // The UI process may own this position: under unified zoom it's the scroll offset scaled by the page
            // scale, and the committed value is unscaled. zPosition is unaffected.
            let position = properties.position
            if !uiProcessOwnsGeometry(node, host, { $0.ownsPositionOfLayer($1) }) {
                guard WKRemoteLayerTreeBarrierSetPosition(self, CGPoint(x: CGFloat(position.x()), y: CGFloat(position.y()))) else {
                    return false
                }
            }
            zPosition = CGFloat(position.z())
        }

        if changed.contains(.AnchorPointChanged) {
            let anchorPoint = properties.anchorPoint
            self.anchorPoint = CGPoint(x: CGFloat(anchorPoint.x()), y: CGFloat(anchorPoint.y()))
            anchorPointZ = CGFloat(anchorPoint.z())
        }

        if changed.contains(.BoundsChanged) {
            guard WKRemoteLayerTreeBarrierSetBounds(self, CGRect(properties.bounds)) else {
                return false
            }
        }

        if changed.contains(.TransformChanged) {
            // The UI process may own this transform: under unified zoom it's the page scale, so applying the
            // committed value would present an unscaled frame. A null host means we're the web process.
            if !uiProcessOwnsGeometry(node, host, { $0.ownsTransformOfLayer($1) }) {
                guard WKRemoteLayerTreeBarrierSetTransform(self, CATransform3D(properties.transformOrIdentity())) else {
                    return false
                }
            }
        }

        if changed.contains(.SublayerTransformChanged) {
            sublayerTransform = CATransform3D(properties.sublayerTransformOrIdentity())
        }
        return true
    }

    fileprivate func applyAppearance(_ host: WebKit.RemoteLayerTreeHost?, _ properties: borrowing WebKit.LayerProperties) -> Bool {
        let changed = properties.changedProperties

        if changed.contains(.HiddenChanged) {
            isHidden = properties.hidden
        }
        if changed.contains(.GeometryFlippedChanged) {
            isGeometryFlipped = properties.geometryFlipped
        }
        if changed.contains(.ContentsScaleChanged) {
            contentsScale = CGFloat(properties.contentsScale)
            rasterizationScale = CGFloat(properties.contentsScale)
        }
        if changed.contains(.OpacityChanged) {
            opacity = properties.opacity
        }
        if changed.contains(.MasksToBoundsChanged) {
            masksToBounds = properties.masksToBounds
        }
        if changed.contains(.NameChanged) {
            WebKit.RemoteLayerTreePropertyApplier.applyNameToLayer(self, properties)
        }

        if changed.contains(.BackgroundColorChanged) {
            guard let host else {
                preconditionFailure("a layer's background color is applied only through a host")
            }
            let colorSpace = host.drawingArea().page()?.colorSpace() ?? WebCore.GraphicsContextSwiftBridge.sRGBColorSpace()
            backgroundColor = WebCore.createCachedCGColorInDestinationStandardRange(properties.backgroundColor, colorSpace)
        }
        if changed.contains(.BorderColorChanged) {
            borderColor = properties.borderColor.isValid() ? WebCore.createCachedCGColor(properties.borderColor) : nil
        }
        if changed.contains(.BorderWidthChanged) {
            borderWidth = CGFloat(properties.borderWidth)
        }
        if changed.contains(.DoubleSidedChanged) {
            isDoubleSided = properties.doubleSided
        }
        if changed.contains(.ContentsRectChanged) {
            contentsRect = CGRect(properties.contentsRect)
        }
        if changed.contains(.CornerRadiusChanged) {
            cornerRadius = CGFloat(properties.cornerRadius)
            if properties.cornerRadius != 0 {
                cornerCurve = .circular
            }
        }

        if changed.contains(.ShapeRoundedRectChanged), let shapeLayer = self as? CAShapeLayer {
            var path = WebCore.Path()
            if let roundedRect = properties.shapeRoundedRectValue().value {
                path.addRoundedRect(roundedRect, .PreferNative)
            }
            guard WKRemoteLayerTreeBarrierSetShapePath(shapeLayer, WebCore.createPlatformPath(path)) else {
                return false
            }
        }
        if changed.contains(.ShapePathChanged), let shapeLayer = self as? CAShapeLayer {
            guard WKRemoteLayerTreeBarrierSetShapePath(shapeLayer, WebCore.createPlatformPath(properties.shapePath)) else {
                return false
            }
        }

        if changed.contains(.MinificationFilterChanged), let filter = properties.minificationFilter.contentsFilter {
            minificationFilter = filter
        }
        if changed.contains(.MagnificationFilterChanged), let filter = properties.magnificationFilter.contentsFilter {
            magnificationFilter = filter
        }
        if changed.contains(.BlendModeChanged) {
            WebCore.PlatformCAFilters.setBlendingFiltersOnLayer(self, properties.blendMode)
        }
        if changed.contains(.WindRuleChanged), let shapeLayer = self as? CAShapeLayer {
            shapeLayer.fillRule = properties.windRule == .EvenOdd ? .evenOdd : .nonZero
        }

        if changed.contains(.SpeedChanged) {
            speed = properties.speed
        }
        if changed.contains(.TimeOffsetChanged) {
            timeOffset = properties.timeOffset
        }
        return true
    }

    fileprivate func applyBackingStoreAndAnimations(
        _ node: WebKit.RemoteLayerTreeNode?,
        _ host: WebKit.RemoteLayerTreeHost?,
        _ properties: borrowing WebKit.LayerProperties
    ) -> Bool {
        let changed = properties.changedProperties

        if changed.contains(.BackingStoreChanged) || changed.contains(.BackingStoreAttachmentChanged) {
            if properties.hasBackingStorePropertiesForSwift() && properties.backingStoreAttached {
                guard let node else {
                    preconditionFailure("a backing store is attached only to a layer with a node")
                }
                guard WebKit.RemoteLayerTreePropertyApplier.applyBackingStoreToNode(node, host, properties) else {
                    return false
                }
            } else {
                _web_clearContents()
                node?.setAsyncContentsIdentifier(nil)
            }
        }

        if changed.contains(.BackdropRootIsOpaqueChanged) {
            node?.setBackdropRootIsOpaque(properties.backdropRootIsOpaque)
        }

        if changed.contains(.FiltersChanged) {
            let backdropRootIsOpaque = node?.backdropRootIsOpaque() ?? false
            guard WebKit.RemoteLayerTreePropertyApplier.applyFiltersToLayer(self, properties, backdropRootIsOpaque) else {
                return false
            }
        }

        #if ENABLE_THREADED_ANIMATIONS
        if changed.contains(.AnimationExtentChanged) {
            node?.setAnimationExtent(properties.animationExtent)
        }
        #endif

        if changed.contains(.AnimationsChanged) {
            #if ENABLE_THREADED_ANIMATIONS
            // FIXME: host will be nil if this method is called from within the Web process.
            if let host, host.isPrimary(), host.threadedAnimationsEnabled() {
                guard let node else {
                    preconditionFailure("the UI process applies animations only to a layer with a node")
                }
                guard WebKit.RemoteLayerTreePropertyApplier.applyAcceleratedEffectsToNode(node, host, properties) else {
                    return false
                }
            }
            #endif
            updateRemoteLayerAnimations(self, host, properties)
        }
        return true
    }

    fileprivate func applyCompositing(_ node: WebKit.RemoteLayerTreeNode?, _ properties: borrowing WebKit.LayerProperties) -> Bool {
        let changed = properties.changedProperties

        if changed.contains(.AntialiasesEdgesChanged) {
            edgeAntialiasingMask = properties.antialiasesEdges ? [.layerLeftEdge, .layerRightEdge, .layerBottomEdge, .layerTopEdge] : []
        }

        #if HAVE_RUBBER_BANDING
        if changed.contains(.CustomAppearanceChanged) {
            guard WebKit.RemoteLayerTreePropertyApplier.applyCustomAppearanceToLayer(self, properties) else {
                return false
            }
        }
        #endif

        if changed.contains(.BackdropRootChanged) {
            shouldRasterize = properties.backdropRoot
        }
        if changed.contains(.HidesFromScreenCaptureChanged) {
            _web_setHides(fromScreenCapture: properties.hidesFromScreenCapture)
        }

        #if HAVE_SUPPORT_HDR_DISPLAY_APIS
        if changed.contains(.TonemappingEnabledChanged) {
            toneMapMode = properties.tonemappingEnabled ? .ifSupported : .never
        }
        #endif

        #if HAVE_AVKIT
        if changed.contains(.VideoGravityChanged) {
            let videoGravity: String = WebCore.convertMediaPlayerToAVLayerVideoGravity(properties.videoGravity).get()
            #if WTF_PLATFORM_IOS_FAMILY
            Self.setVideoGravity(videoGravity, of: WebKit.RemoteLayerTreePropertyApplier.videoGravityLayer(self, node))
            #else
            Self.setVideoGravity(videoGravity, of: self)
            #endif
        }
        #endif

        #if HAVE_CORE_MATERIAL
        if changed.contains(.AppleVisualEffectChanged) {
            guard WebKit.RemoteLayerTreePropertyApplier.applyAppleVisualEffectToLayer(self, node, properties) else {
                return false
            }
        }
        #endif
        return true
    }

    #if HAVE_AVKIT
    private static func setVideoGravity(_ videoGravity: String, of playerLayer: CALayer) {
        assert(playerLayer.responds(to: NSSelectorFromString("setVideoGravity:")))
        if let webAVPlayerLayer = playerLayer as? WebAVPlayerLayer {
            webAVPlayerLayer.videoGravity = videoGravity
        }
    }
    #endif
}

/// Whether the UI process's drawing area owns this geometry of the node's layer.
private func uiProcessOwnsGeometry(
    _ node: WebKit.RemoteLayerTreeNode?,
    _ host: WebKit.RemoteLayerTreeHost?,
    _ owns: (WebKit.RemoteLayerTreeDrawingAreaProxy, WebCore.PlatformLayerIdentifier) -> Bool
) -> Bool {
    guard let node, let host else {
        return false
    }
    return owns(host.drawingArea(), node.layerID())
}

extension CGRect {
    fileprivate init(_ rect: WebCore.FloatRect) {
        self.init(x: CGFloat(rect.x()), y: CGFloat(rect.y()), width: CGFloat(rect.width()), height: CGFloat(rect.height()))
    }
}

extension CATransform3D {
    /// The matrix as Core Animation takes it, each element narrowed to `Float` as TransformationMatrix's own
    /// conversion does.
    fileprivate init(_ matrix: WebCore.TransformationMatrix) {
        self.init(
            m11: CGFloat(Float(matrix.m11())),
            m12: CGFloat(Float(matrix.m12())),
            m13: CGFloat(Float(matrix.m13())),
            m14: CGFloat(Float(matrix.m14())),
            m21: CGFloat(Float(matrix.m21())),
            m22: CGFloat(Float(matrix.m22())),
            m23: CGFloat(Float(matrix.m23())),
            m24: CGFloat(Float(matrix.m24())),
            m31: CGFloat(Float(matrix.m31())),
            m32: CGFloat(Float(matrix.m32())),
            m33: CGFloat(Float(matrix.m33())),
            m34: CGFloat(Float(matrix.m34())),
            m41: CGFloat(Float(matrix.m41())),
            m42: CGFloat(Float(matrix.m42())),
            m43: CGFloat(Float(matrix.m43())),
            m44: CGFloat(Float(matrix.m44()))
        )
    }
}

extension WebCore.PlatformCALayer.FilterType {
    fileprivate var contentsFilter: CALayerContentsFilter? {
        switch self {
        case .Linear:
            .linear
        case .Nearest:
            .nearest
        case .Trilinear:
            .trilinear
        @unknown default:
            nil
        }
    }
}
