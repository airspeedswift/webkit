// swift-format-ignore-file: AllPublicDeclarationsHaveDocumentation
// Copyright (C) 2025-2026 Apple Inc. All rights reserved.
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

#if ENABLE_GPU_PROCESS && ENABLE_GPU_PROCESS_WEBGPU_SWIFT

internal import CxxStdlib
internal import Darwin
internal import simd
internal import WebKit_Internal
internal import WebCore_Private
internal import wtf

#if ENABLE_GPU_PROCESS_MODEL
private let tolerance: Float = 1e-5

private func areSameSignAndAlmostEqual(_ a: Float, _ b: Float) -> Bool {
    if a * b < 0 {
        return false
    }

    let absA = abs(a)
    let absB = abs(b)
    return abs(absA - absB) < tolerance * min(absA, absB)
}

private func makeTransformMatrix(_ translation: simd_float3, _ scale: simd_float3, _ rotation: simd_float3x3) -> simd_float4x4 {
    simd_float4x4(
        columns: (
            simd_float4(rotation.columns.0 * scale[0], 0),
            simd_float4(rotation.columns.1 * scale[1], 0),
            simd_float4(rotation.columns.2 * scale[2], 0),
            simd_float4(translation, 1)
        )
    )
}

private func rootSkinMatrices(_ descriptor: borrowing WebModel.UpdateMeshDescriptor) -> [simd_float4x4] {
    let skinningData: Span<WebModel.SkinningData> = descriptor.skinningDataSpan()
    guard !skinningData.isEmpty, !skinningData[0].jointTransforms.isEmpty() else {
        return [matrix_identity_float4x4]
    }
    return rootSkinMatrices(skinningData[0])
}

private func rootSkinMatrices(_ skinning: borrowing WebModel.SkinningData) -> [simd_float4x4] {
    let geomBind = WebKit.RemoteMeshProxy.matrixOf(skinning.geometryBindTransform)
    let rootIndices: Span<UInt32> = skinning.rootJointIndices.span()
    let jointTransforms: Span<WebModel.Float4x4> = skinning.jointTransforms.span()
    let inverseBindPoses: Span<WebModel.Float4x4> = skinning.inverseBindPoses.span()
    let hasRootIndices = !rootIndices.isEmpty
    let iterCount = hasRootIndices ? rootIndices.count : 1
    var result: [simd_float4x4] = []
    result.reserveCapacity(iterCount)
    for r in 0..<iterCount {
        let rootIdx = hasRootIndices ? Int(rootIndices[r]) : 0
        if rootIdx >= jointTransforms.count {
            continue
        }
        let invBind =
            rootIdx < inverseBindPoses.count ? WebKit.RemoteMeshProxy.matrixOf(inverseBindPoses[rootIdx]) : matrix_identity_float4x4
        result.append(simd_mul(simd_mul(WebKit.RemoteMeshProxy.matrixOf(jointTransforms[rootIdx]), invBind), geomBind))
    }
    return result
}

private func computeMinAndMaxCorners(_ descriptor: borrowing WebModel.UpdateMeshDescriptor) -> (simd_float4, simd_float4) {
    var minCorner4 = simd_float4(.greatestFiniteMagnitude, .greatestFiniteMagnitude, .greatestFiniteMagnitude, 1)
    var maxCorner4 = simd_float4(-.greatestFiniteMagnitude, -.greatestFiniteMagnitude, -.greatestFiniteMagnitude, 1)

    let parts: Span<WebModel.MeshPart> = descriptor.parts.span()
    if parts.isEmpty {
        return (minCorner4, maxCorner4)
    }
    let skinMatrices = rootSkinMatrices(descriptor)
    let instanceTransforms: Span<WebModel.Float4x4> = descriptor.instanceTransforms.span()

    for p in parts.indices {
        // The 8 corners of the axis-aligned bounding box.
        let boundsMin = parts[p].boundsMin
        let boundsMax = parts[p].boundsMax
        let corners: InlineArray<8, simd_float3> = [
            simd_float3(boundsMin.x, boundsMin.y, boundsMin.z),
            simd_float3(boundsMax.x, boundsMin.y, boundsMin.z),
            simd_float3(boundsMin.x, boundsMax.y, boundsMin.z),
            simd_float3(boundsMax.x, boundsMax.y, boundsMin.z),
            simd_float3(boundsMin.x, boundsMin.y, boundsMax.z),
            simd_float3(boundsMax.x, boundsMin.y, boundsMax.z),
            simd_float3(boundsMin.x, boundsMax.y, boundsMax.z),
            simd_float3(boundsMax.x, boundsMax.y, boundsMax.z),
        ]

        for t in instanceTransforms.indices {
            let transform = WebKit.RemoteMeshProxy.matrixOf(instanceTransforms[t])
            for skinMatrix in skinMatrices {
                let worldTransform = simd_mul(transform, skinMatrix)
                for j in corners.indices {
                    let transformedCorner = simd_mul(worldTransform, simd_float4(corners[j], 1))
                    minCorner4 = simd_min(transformedCorner, minCorner4)
                    maxCorner4 = simd_max(transformedCorner, maxCorner4)
                }
            }
        }
    }

    return (minCorner4, maxCorner4)
}

// FIXME: A span of a function's own borrowed parameter cannot outlive its statement.
private func growBounds(_ bounds: inout WebKit.RemoteMeshProxy.ModelBounds, _ descriptorArray: borrowing WebKit.VectorUpdateMeshDescriptor)
{
    let descriptors: Span<WebModel.UpdateMeshDescriptor> = descriptorArray.span()
    for i in descriptors.indices {
        let (minCorner, maxCorner) = computeMinAndMaxCorners(descriptors[i])
        bounds.minCorner = simd_min(bounds.minCorner, minCorner)
        bounds.maxCorner = simd_max(bounds.maxCorner, maxCorner)
    }
}

private let kCSSPixelsPerMeter = Float(WebCore.CSS.pixelsPerCm * 100)

#if ENABLE_SPATIAL_PORTAL
private enum TranslationUnits {
    case rendering
    case reporting
}

private func applyContentTransform(
    _ portalTransform: borrowing WebCore.UsedPortalTransform,
    _ fittedTransform: simd_float4x4,
    _ translationUnits: TranslationUnits
) -> simd_float4x4 {
    if !portalTransform.hasContentTransform() {
        return fittedTransform
    }

    let beforeAuto = WebKit.RemoteMeshProxy.matrixOf(portalTransform.transformBeforeAuto)
    var afterAuto = WebKit.RemoteMeshProxy.matrixOf(portalTransform.transformAfterAuto)

    let enclosing = simd_mul(fittedTransform, beforeAuto)
    let enclosingLinear = simd_matrix(
        simd_make_float3(enclosing.columns.0),
        simd_make_float3(enclosing.columns.1),
        simd_make_float3(enclosing.columns.2)
    )

    let cssPixelsPerUnit: Float = translationUnits == .rendering ? kCSSPixelsPerMeter : 1
    let translation = simd_mul(simd_inverse(enclosingLinear), simd_make_float3(afterAuto.columns.3) / cssPixelsPerUnit)
    if translation.x.isFinite && translation.y.isFinite && translation.z.isFinite {
        afterAuto.columns.3 = simd_float4(translation, afterAuto.columns.3.w)
    }

    return simd_mul(fittedTransform, simd_mul(beforeAuto, afterAuto))
}
#endif

private func buildRotation(_ azimuth: Float, _ elevation: Float) -> simd_float4x4 {
    let cosAz = cos(azimuth)
    let sinAz = sin(azimuth)
    let cosEl = cos(elevation)
    let sinEl = sin(elevation)

    return simd_float4x4(
        columns: (
            simd_float4(cosAz, sinAz * sinEl, sinAz * cosEl, 0),
            simd_float4(0, cosEl, -sinEl, 0),
            simd_float4(-sinAz, cosAz * sinEl, cosAz * cosEl, 0),
            simd_float4(0, 0, 0, 1)
        )
    )
}
#endif

#if WTF_PLATFORM_COCOA
private func makeCenterAndExtents(_ minCorner: simd_float4, _ maxCorner: simd_float4) -> WebKit.MeshCenterAndExtents {
    let center = 0.5 * (minCorner + maxCorner)
    let extents = maxCorner - minCorner
    return WebKit.MeshCenterAndExtents(first: center, second: extents)
}
#endif

extension WebKit.RemoteMeshProxy {
    @cxx
    @implementation
    override func updateModel(_ nodeID: WebCore.NodeIdentifier, _ descriptorArray: WebKit.VectorUpdateMeshDescriptor) {
        #if ENABLE_GPU_PROCESS_MODEL
        var needBoundingBoxUpdate = false

        var bounds = addModelBounds(nodeID)
        if bounds.boundsAreEmpty() {
            growBounds(&bounds, descriptorArray)
            setModelBounds(nodeID, bounds)
            needBoundingBoxUpdate = !bounds.boundsAreEmpty()
        }

        _ = Messages.RemoteMesh.sendUpdateModel(streamClientConnection(), m_backing, nodeID, descriptorArray)

        if needBoundingBoxUpdate {
            computeTransform()
        }
        #endif
    }

    @cxx
    @implementation
    override func setLabelInternal(_ label: WTF.String) {
        #if ENABLE_GPU_PROCESS_MODEL
        _ = Messages.RemoteMesh.sendSetLabel(streamClientConnection(), m_backing, label)
        #endif
    }

    #if WTF_PLATFORM_COCOA
    @cxx
    @implementation
    override func centerAndExtents(_ nodeID: WebCore.NodeIdentifier) -> WebKit.OptionalMeshCenterAndExtents {
        let bounds = modelBounds(nodeID)
        if bounds.boundsAreEmpty() {
            return .init()
        }

        return .init(makeCenterAndExtents(bounds.minCorner, bounds.maxCorner))
    }

    @cxx
    @implementation
    override func removeModel(_ nodeID: WebCore.NodeIdentifier) {
        #if ENABLE_GPU_PROCESS_MODEL
        _ = Messages.RemoteMesh.sendRemoveModel(streamClientConnection(), m_backing, nodeID)
        #endif

        if !removeModelBounds(nodeID) {
            return
        }

        #if ENABLE_GPU_PROCESS_MODEL
        computeTransform()
        #endif
    }
    #endif

    @cxx
    @implementation
    override func setEntityTransform(_ transform: WebModel.Float4x4) {
        applyEntityTransform(transform)
    }

    // FIXME: Swift cannot call a private C++ virtual member that it implements.
    private func applyEntityTransform(_ transform: WebModel.Float4x4) {
        #if ENABLE_GPU_PROCESS_MODEL
        m_entityTransformSetByScript = true
        m_transform = .init(transform)
        m_computedTransform = .init(transform)
        setEntityTransformInternal(transform)
        #endif
    }

    @cxx
    @implementation
    func setEntityTransformInternal(_ transform: WebModel.Float4x4) {
        #if ENABLE_GPU_PROCESS_MODEL
        #if ENABLE_SPATIAL_PORTAL
        m_sentEntityTransform = .init(transform)
        #endif
        _ = Messages.RemoteMesh.sendUpdateTransform(streamClientConnection(), m_backing, transform)
        #endif
    }

    @cxx
    @implementation
    override func play(_ playing: Bool) {
        #if ENABLE_GPU_PROCESS_MODEL
        _ = Messages.RemoteMesh.sendPlay(streamClientConnection(), m_backing, playing)
        #endif
    }

    #if ENABLE_SPATIAL_PORTAL
    @cxx
    @implementation
    override func setDefaultEnvironmentMap() {
        #if ENABLE_GPU_PROCESS_MODEL
        _ = Messages.RemoteMesh.sendSetDefaultEnvironmentMap(streamClientConnection(), m_backing)
        #endif
    }

    @cxx
    @implementation
    override func removeEnvironmentMap() {
        #if ENABLE_GPU_PROCESS_MODEL
        _ = Messages.RemoteMesh.sendRemoveEnvironmentMap(streamClientConnection(), m_backing)
        #endif
    }
    #endif

    @cxx
    @implementation
    override func updateContentsHeadroom(_ headroom: Float) {
        #if ENABLE_GPU_PROCESS_MODEL
        _ = Messages.RemoteMesh.sendUpdateContentsHeadroom(streamClientConnection(), m_backing, headroom)
        #endif
    }

    #if WTF_PLATFORM_COCOA
    @cxx
    @implementation
    override func paintCurrentFrameToImageBuffer(_ imageBufferIdentifier: WebCore.RenderingResourceIdentifier, _ bufferIndex: UInt32)
    {
        #if ENABLE_GPU_PROCESS_MODEL
        _ = Messages.RemoteMesh.sendPaintCurrentFrameToImageBuffer(streamClientConnection(), m_backing, imageBufferIdentifier, bufferIndex)
        #endif
    }

    @cxx
    @implementation
    override func entityTransform() -> WebKit.OptionalFloat4x4 {
        m_computedTransform
    }
    #endif

    @cxx
    @implementation
    override func setFOV(_ fovY: Float) {
        #if ENABLE_GPU_PROCESS_MODEL
        _ = Messages.RemoteMesh.sendSetFOV(streamClientConnection(), m_backing, fovY)
        #endif
    }

    @cxx
    @implementation
    static func supportsTransform(_ transformationMatrix: WebCore.TransformationMatrix) -> Bool {
        #if ENABLE_GPU_PROCESS_MODEL
        let matrix = matrixOf(transformationMatrix)

        let upperLeft = simd_float3x3(
            simd_make_float3(matrix.columns.0),
            simd_make_float3(matrix.columns.1),
            simd_make_float3(matrix.columns.2)
        )

        let scale = simd_float3(simd_length(upperLeft.columns.0), simd_length(upperLeft.columns.1), simd_length(upperLeft.columns.2))

        if !areSameSignAndAlmostEqual(simd_reduce_max(scale), simd_reduce_min(scale)) {
            return false
        }

        let rotation = simd_float3x3(upperLeft.columns.0 / scale[0], upperLeft.columns.1 / scale[1], upperLeft.columns.2 / scale[2])

        let translation = simd_make_float3(matrix.columns.3)
        let noShearMatrix = makeTransformMatrix(translation, scale, rotation)
        return simd_almost_equal_elements(matrix, noShearMatrix, tolerance)
        #else
        return false
        #endif
    }

    @cxx
    @implementation
    override func setScale(_ scale: Float) {
        #if ENABLE_GPU_PROCESS_MODEL
        var transform = matrix_identity_float4x4
        if let existing = Optional(fromCxx: m_transform) {
            transform = Self.matrixOf(existing)
        } else {
            m_transform = .init(WebModel.Float4x4(transform))
        }
        transform.columns.0 = simd_normalize(transform.columns.0) * scale
        transform.columns.1 = simd_normalize(transform.columns.1) * scale
        transform.columns.2 = simd_normalize(transform.columns.2) * scale

        applyEntityTransform(WebModel.Float4x4(transform))
        #endif
    }

    @cxx
    @implementation
    override func setViewportSize(_ width: Float, _ height: Float) {
        #if ENABLE_GPU_PROCESS_MODEL
        m_viewportWidth = width
        m_viewportHeight = height
        computeTransform()
        #endif
    }

    @cxx
    @implementation
    override func setStageMode(_ stageMode: WebCore.StageModeOperation) {
        applyStageMode(stageMode)
    }

    // FIXME: Swift cannot call a private C++ virtual member that it implements.
    private func applyStageMode(_ stageMode: WebCore.StageModeOperation) {
        #if ENABLE_GPU_PROCESS_MODEL
        let previousStageMode = m_stageMode
        m_stageMode = stageMode
        if m_stageMode == .Orbit {
            m_entityTransformSetByScript = false
        }
        let returningToNoneFromOrbit = m_stageMode == .None && previousStageMode != .None

        #if ENABLE_SPATIAL_PORTAL
        if m_portalTransform.hasValue && returningToNoneFromOrbit {
            m_transform = .init()
            computeTransform()
            return
        }
        #endif

        if !returningToNoneFromOrbit {
            computeTransform()
        }
        #endif
    }

    #if ENABLE_GPU_PROCESS_MODEL
    @cxx
    @implementation
    func computeTransform() {
        if m_entityTransformSetByScript {
            return
        }

        // Fixed camera distance matching the ModelRenderer
        let kCameraDistance: Float = 0.5

        #if ENABLE_SPATIAL_PORTAL
        let portalTransform = Optional(fromCxx: m_portalTransform)
        let centerAndExtents =
            portalTransform.map { portalContentCenterAndExtents(Self.matrixOf($0.transformBeforeAuto)) } ?? mergedCenterAndExtents()
        let hasModelGeometry =
            simd_length(simd_make_float3(centerAndExtents.second.x, centerAndExtents.second.y, centerAndExtents.second.z)) > Float.ulpOfOne
        let fitsContent = portalTransform.map { $0.fitsContent && hasModelGeometry } ?? true
        #else
        let centerAndExtents = mergedCenterAndExtents()
        let fitsContent = true
        #endif
        let center = centerAndExtents.first
        let extents = centerAndExtents.second

        let viewportWidth = m_viewportWidth / kCSSPixelsPerMeter
        let viewportHeight = m_viewportHeight / kCSSPixelsPerMeter

        var scale: Float = 0
        var depth: Float = 0

        if !fitsContent {
            scale = 1 / kCSSPixelsPerMeter
            depth = extents.z
        } else if m_stageMode == .None {
            if fmin(extents.x, extents.y) > Float.ulpOfOne {
                scale = fmin(viewportWidth / extents.x, viewportHeight / extents.y)
            }
            depth = extents.z
        } else {
            let boundingDiameter = simd_length(simd_float3(extents.x, extents.y, extents.z))
            if boundingDiameter > Float.ulpOfOne {
                scale = fmin(viewportWidth, viewportHeight) / boundingDiameter
            }
            depth = boundingDiameter
        }

        var result = matrix_identity_float4x4
        if let existingTransform = Optional(fromCxx: m_transform) {
            result = Self.matrixOf(existingTransform)
        }

        result.columns.0 = scale * simd_normalize(result.columns.0)
        result.columns.1 = scale * simd_normalize(result.columns.1)
        result.columns.2 = scale * simd_normalize(result.columns.2)
        let center3 = simd_make_float3(center)
        result.columns.3 = simd_float4(
            -simd_dot(center3, simd_float3(result.columns.0.x, result.columns.1.x, result.columns.2.x)),
            -simd_dot(center3, simd_float3(result.columns.0.y, result.columns.1.y, result.columns.2.y)),
            -simd_dot(center3, simd_float3(result.columns.0.z, result.columns.1.z, result.columns.2.z)) - scale * depth / 2,
            1
        )

        // FIXME: Swift cannot call a private C++ virtual member that it implements.
        _ = Messages.RemoteMesh.sendSetFOV(streamClientConnection(), m_backing, 2 * atan(viewportHeight / (2 * kCameraDistance)))

        m_computedTransform = .init(WebModel.Float4x4(result))

        #if ENABLE_SPATIAL_PORTAL
        if let portalTransform {
            m_fittedPortalTransform = .init(WebModel.Float4x4(result))
            result = applyContentTransform(portalTransform, result, .rendering)
        }
        #endif

        setEntityTransformInternal(WebModel.Float4x4(result))

        #if ENABLE_SPATIAL_PORTAL
        updatePortalChildQuads()
        #endif
    }
    #endif

    #if ENABLE_SPATIAL_PORTAL && WTF_PLATFORM_COCOA
    @cxx
    @implementation
    override func setPortalTransform(_ portalTransform: WebCore.UsedPortalTransform) {
        #if ENABLE_GPU_PROCESS_MODEL
        if let current = Optional(fromCxx: m_portalTransform), current == portalTransform {
            return
        }

        m_portalTransform = .init(portalTransform)
        m_entityTransformSetByScript = false
        computeTransform()
        #endif
    }

    @cxx
    @implementation
    override func setPortalChildTransform(_ nodeID: WebCore.NodeIdentifier, _ transform: WebModel.Float4x4) {
        #if ENABLE_GPU_PROCESS_MODEL
        var matrix = Self.matrixOf(transform)
        matrix.columns.3 = simd_float4(simd_make_float3(matrix.columns.3) / kCSSPixelsPerMeter, 1)

        _ = Messages.RemoteMesh.sendUpdatePortalChildTransform(streamClientConnection(), m_backing, nodeID, WebModel.Float4x4(matrix))
        #endif
    }

    @cxx
    @implementation
    override func resolvedPortalTransform() -> WebKit.OptionalFloat4x4 {
        #if ENABLE_GPU_PROCESS_MODEL
        guard let portalTransform = Optional(fromCxx: m_portalTransform), let fitted = Optional(fromCxx: m_fittedPortalTransform) else {
            return .init()
        }

        let fittedTransform = Self.matrixOf(fitted)
        if portalTransform.fitsContent {
            return .init(WebModel.Float4x4(applyContentTransform(portalTransform, fittedTransform, .reporting)))
        }

        var matrix = applyContentTransform(portalTransform, fittedTransform, .rendering)
        matrix.columns.0 = simd_float4(simd_make_float3(matrix.columns.0) * kCSSPixelsPerMeter, 0)
        matrix.columns.1 = simd_float4(simd_make_float3(matrix.columns.1) * kCSSPixelsPerMeter, 0)
        matrix.columns.2 = simd_float4(simd_make_float3(matrix.columns.2) * kCSSPixelsPerMeter, 0)
        matrix.columns.3 = simd_float4(simd_make_float3(matrix.columns.3) * kCSSPixelsPerMeter, 1)

        return .init(WebModel.Float4x4(matrix))
        #else
        return .init()
        #endif
    }
    #endif

    #if ENABLE_GPU_PROCESS_MODEL
    @cxx
    @implementation
    override func setRotation(_ yaw: Float, _ pitch: Float, _ roll: Float) {
        m_transform = .init(WebModel.Float4x4(buildRotation(yaw, pitch)))
        applyStageMode(m_stageMode)
    }
    #endif
}

#endif
