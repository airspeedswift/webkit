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

#if ENABLE_GAZE_GLOW_FOR_INTERACTION_REGIONS

import QuartzCore
import WebKit_Internal

private let interactionRegionTypeKey = "WKInteractionRegionType"
private let interactionRegionElementIdentifierKey = "WKInteractionRegionElementIdentifier"

private let shouldApplyBackgroundColorForDebugging = UserDefaults.standard.bool(
    forKey: "WKInteractionRegionDebugFill"
)

private func interactionRegionGroupName(for region: WebCore.InteractionRegion) -> String {
    "WKInteractionRegion-\(region.nodeIdentifier.toUInt64())"
}

private func cgRect(_ rect: WebCore.FloatRect) -> CGRect {
    CGRect(
        x: CGFloat(rect.x()),
        y: CGFloat(rect.y()),
        width: CGFloat(rect.width()),
        height: CGFloat(rect.height())
    )
}

private func applyBackgroundColorForDebugging(
    to layer: CALayer,
    _ region: WebCore.InteractionRegion
) {
    switch region.type {
    case .Interaction:
        if region.contentHint == .Photo {
            layer.backgroundColor = CGColor(srgbRed: 0.5, green: 0, blue: 0.5, alpha: 0.2)
        } else {
            layer.backgroundColor = CGColor(srgbRed: 0, green: 1, blue: 0, alpha: 0.2)
        }
        layer.name = "Interaction"
    case .Guard:
        layer.borderColor = CGColor(srgbRed: 0, green: 0, blue: 1, alpha: 0.2)
        layer.borderWidth = 6
        layer.name = "Guard"
    case .Occlusion:
        layer.borderColor = CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 0.2)
        layer.borderWidth = 6
        layer.name = "Occlusion"
    @unknown default:
        break
    }
}

/// The raw value of the region type a layer was made for.
private func interactionRegionType(for layer: CALayer) -> UInt8? {
    (layer.value(forKey: interactionRegionTypeKey) as? NSNumber)?.uint8Value
}

private func interactionRegionElementIdentifier(for layer: CALayer) -> UInt64? {
    (layer.value(forKey: interactionRegionElementIdentifierKey) as? NSNumber)?
        .uint64Value
}

private func cornerMask(of region: WebCore.InteractionRegion) -> CACornerMask {
    let mask = region.maskedCorners
    var cornerMask: CACornerMask = []

    if mask.contains(.MinXMinYCorner) {
        cornerMask.insert(.layerMinXMinYCorner)
    }
    if mask.contains(.MaxXMinYCorner) {
        cornerMask.insert(.layerMaxXMinYCorner)
    }
    if mask.contains(.MinXMaxYCorner) {
        cornerMask.insert(.layerMinXMaxYCorner)
    }
    if mask.contains(.MaxXMaxYCorner) {
        cornerMask.insert(.layerMaxXMaxYCorner)
    }

    return cornerMask
}

/// A layer's place in the container: its enclosing integral frame and its region type.
private struct InteractionRegionLayerKey: Hashable {
    let x: Int32
    let y: Int32
    let width: Int32
    let height: Int32
    let type: UInt8

    init(_ rect: WebCore.IntRect, _ type: UInt8) {
        x = rect.x()
        y = rect.y()
        width = rect.width()
        height = rect.height()
        self.type = type
    }
}

/// The key a layer is reused by when its region moved: the element identifier and the region type.
private struct InteractionRegionLayerReuseKey: Hashable {
    let identifier: UInt64
    let type: UInt8
}

private func updateInteractionRegionMask(_ regionLayer: CALayer, _ region: WebCore.InteractionRegion) {
    guard let clipPath = region.clipPath.value else {
        regionLayer.mask = nil
        return
    }

    // Only this function sets a region layer's mask, so a mask that is there is a shape layer.
    let mask: CAShapeLayer
    if let existingMask = regionLayer.mask as? CAShapeLayer {
        mask = existingMask
    } else {
        mask = CAShapeLayer()
        regionLayer.mask = mask
    }

    mask.frame = regionLayer.bounds
    // Through the barrier: Core Animation throws on some paths, and an exception must not unwind this frame.
    _ = WKRemoteLayerTreeBarrierSetShapePath(mask, WebCore.createPlatformPath(clipPath))
}

// The region layers' class, effects and brightness, each looked up once per process.
private let interactionRegionGlowLayerClass: AnyClass? = WKInteractionRegionGlowLayerClass()
private let interactionRegionBrightnessMultiplier: Float = {
    let brightnessUserDefault = UserDefaults.standard.float(forKey: "WKInteractionRegionBrightnessMultiplier")
    return brightnessUserDefault != 0 ? brightnessUserDefault : 1.5
}()

extension WebKit.InteractionRegionLayers {
    static func isGlowLayer(_ layer: CALayer) -> Bool {
        guard let interactionRegionGlowLayerClass else {
            return false
        }
        return layer.isKind(of: interactionRegionGlowLayerClass)
    }

    static func reconfigureContentHint(_ layer: CALayer, _ contentHint: WebCore.InteractionRegion.ContentHint) {
        guard isGlowLayer(layer) else {
            return
        }
        WKInteractionRegionSetGlowLayerPhotoContentHint(layer, contentHint == .Photo)
    }

    static func configureRemoteEffect(_ layer: CALayer, _ type: WebCore.InteractionRegion.`Type`, _ groupName: String) {
        switch type {
        case .Interaction:
            guard isGlowLayer(layer) else {
                return
            }
            WKInteractionRegionConfigureGlowLayer(
                layer,
                interactionRegionBrightnessMultiplier,
                groupName,
                WKInteractionRegionEffectUserInfo()
            )
        case .Guard:
            WKInteractionRegionConfigureGuardLayer(layer, groupName, WKInteractionRegionEffectUserInfo())
        case .Occlusion:
            break
        @unknown default:
            break
        }
    }

    static func createLayer(_ type: WebCore.InteractionRegion.`Type`, _ groupName: String) -> CALayer {
        let layerClass: CALayer.Type
        if type == .Interaction, let glowLayerClass = interactionRegionGlowLayerClass as? CALayer.Type {
            layerClass = glowLayerClass
        } else {
            layerClass = CALayer.self
        }
        let layer = layerClass.init()

        WKInteractionRegionSetHitTestsAsOpaque(layer)
        layer.delegate = WebActionDisablingCALayerDelegate.shared()

        configureRemoteEffect(layer, type, groupName)

        return layer
    }

    @cxx
    @implementation
    static func update(_ layers: WebKit.InteractionRegionLayers) {
        guard let container = layers.container.get() else {
            return
        }
        let host = layers.host.get()

        var existingLayers: [InteractionRegionLayerKey: CALayer] = [:]
        var reusableLayers: [InteractionRegionLayerReuseKey: CALayer] = [:]
        for sublayer in container.sublayers ?? [] {
            guard let identifier = interactionRegionElementIdentifier(for: sublayer),
                let type = interactionRegionType(for: sublayer)
            else {
                continue
            }
            let key = InteractionRegionLayerKey(WebCore.enclosingIntRect(sublayer.frame), type)
            assert(existingLayers[key] == nil)
            if existingLayers[key] == nil {
                existingLayers[key] = sublayer
            }

            // An identifier shared by two layers of one type makes neither reusable by identifier.
            let reuseKey = InteractionRegionLayerReuseKey(identifier: identifier, type: type)
            if reusableLayers[reuseKey] == nil {
                reusableLayers[reuseKey] = sublayer
            } else {
                reusableLayers[reuseKey] = nil
            }
        }

        var regionLayers: [(region: WebCore.InteractionRegion, layer: CALayer?, didReuseLayerBasedOnRect: Bool)] = []
        regionLayers.reserveCapacity(layers.regionCount())

        for index in 0..<layers.regionCount() {
            let region = layers.region(index)
            let rect = region.rectInLayerCoordinates
            guard layers.visibleRect.intersects(rect) else {
                continue
            }

            let key = InteractionRegionLayerKey(WebCore.enclosingIntRect(rect), region.type.rawValue)

            let reuseKey = InteractionRegionLayerReuseKey(
                identifier: region.nodeIdentifier.toUInt64(),
                type: region.type.rawValue
            )

            var regionLayer: CALayer?
            var didReuseLayerBasedOnRect = false
            if let layer = existingLayers[key] {
                didReuseLayerBasedOnRect = true
                regionLayer = layer
            } else if let layer = reusableLayers[reuseKey] {
                regionLayer = layer
            }

            if let regionLayer {
                let layerIdentifier = interactionRegionElementIdentifier(for: regionLayer)
                existingLayers[
                    InteractionRegionLayerKey(WebCore.enclosingIntRect(regionLayer.frame), region.type.rawValue)
                ] =
                    nil
                reusableLayers[
                    InteractionRegionLayerReuseKey(
                        identifier: layerIdentifier ?? 0,
                        type: region.type.rawValue
                    )
                ] = nil

                let shouldReconfigureRemoteEffect =
                    didReuseLayerBasedOnRect && layerIdentifier != region.nodeIdentifier.toUInt64()
                if shouldReconfigureRemoteEffect {
                    Self.configureRemoteEffect(
                        regionLayer,
                        region.type,
                        interactionRegionGroupName(for: region)
                    )
                }
            }

            regionLayers.append((region, regionLayer, didReuseLayerBasedOnRect))
        }

        // Return the unneeded glow layers to the pool first for the regions below to reuse.
        for sublayer in existingLayers.values {
            sublayer.removeFromSuperlayer()
            if let host, Self.isGlowLayer(sublayer) {
                host.reclaimInteractionRegionGlowLayer(sublayer)
            }
        }

        var insertionPoint = 0
        for (region, existingLayer, didReuseLayerBasedOnRect) in regionLayers {
            let regionLayer: CALayer
            if let existingLayer {
                regionLayer = existingLayer
            } else {
                let groupName = interactionRegionGroupName(for: region)
                if let host, region.type == .Interaction,
                    let pooledLayer = host.takeInteractionRegionGlowLayer()
                {
                    pooledLayer.setValue(
                        NSNumber(value: region.nodeIdentifier.toUInt64()),
                        forKey: interactionRegionElementIdentifierKey
                    )
                    Self.configureRemoteEffect(pooledLayer, region.type, groupName)
                    regionLayer = pooledLayer
                } else {
                    // swift-format-ignore: NeverForceUnwrap
                    regionLayer = Self.createLayer(region.type, groupName)
                    regionLayer.setValue(NSNumber(value: region.type.rawValue), forKey: interactionRegionTypeKey)
                    regionLayer.setValue(
                        NSNumber(value: region.nodeIdentifier.toUInt64()),
                        forKey: interactionRegionElementIdentifierKey
                    )
                }
            }

            if !didReuseLayerBasedOnRect {
                regionLayer.frame = cgRect(region.rectInLayerCoordinates)
            }

            if region.type == .Interaction {
                regionLayer.cornerRadius = CGFloat(region.cornerRadius)
                if region.cornerRadius != 0 {
                    regionLayer.cornerCurve = region.useContinuousCorners ? .continuous : .circular
                }
                Self.reconfigureContentHint(regionLayer, region.contentHint)
                if region.maskedCorners.isEmpty() {
                    regionLayer.maskedCorners = [
                        .layerMinXMinYCorner, .layerMaxXMinYCorner, .layerMinXMaxYCorner,
                        .layerMaxXMaxYCorner,
                    ]
                } else {
                    regionLayer.maskedCorners = cornerMask(of: region)
                }

                updateInteractionRegionMask(regionLayer, region)
            }

            if shouldApplyBackgroundColorForDebugging {
                applyBackgroundColorForDebugging(to: regionLayer, region)
            }

            // Since we insert new layers as we go, insertionPoint is always <= container.sublayers.count.
            let sublayers = container.sublayers ?? []
            assert(insertionPoint <= sublayers.count)
            if insertionPoint == sublayers.count || sublayers[insertionPoint] !== regionLayer {
                regionLayer.removeFromSuperlayer()
                container.insertSublayer(regionLayer, at: UInt32(insertionPoint))
            }

            insertionPoint += 1
        }
    }
}

#endif // ENABLE_GAZE_GLOW_FOR_INTERACTION_REGIONS
