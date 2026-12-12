// Copyright (C) 2021-2026 Apple Inc. All rights reserved.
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
internal import WebKit_Internal
internal import WebCore_Private
internal import WebGPU_Private
internal import wtf

extension WebKit.WebGPU.RemoteRenderPassEncoderProxy {
    @cxx
    @implementation
    override func setPipeline(_ renderPipeline: borrowing WebGPU.RenderPipeline) {
        sendSetPipeline(renderPipeline)
    }

    @cxx
    @implementation
    override func setIndexBuffer(
        _ buffer: borrowing WebGPU.Buffer,
        _ indexFormat: WebGPU.IndexFormat,
        _ offset: UInt64,
        _ size: WebKit.OptionalUInt64
    ) {
        sendSetIndexBuffer(buffer, indexFormat, offset, size)
    }

    @cxx
    @implementation
    override func setVertexBuffer(_ slot: UInt32, _ buffer: WebGPU.Buffer?, _ offset: UInt64, _ size: WebKit.OptionalUInt64) {
        guard let buffer else {
            _ = Messages.RemoteRenderPassEncoder.sendUnsetVertexBuffer(streamClientConnection(), m_backing, slot, offset, size)
            return
        }
        sendSetVertexBuffer(slot, buffer, offset, size)
    }

    @cxx
    @implementation
    override func draw(_ vertexCount: UInt32, _ instanceCount: UInt32, _ firstVertex: UInt32, _ firstInstance: UInt32) {
        _ = Messages.RemoteRenderPassEncoder.sendDraw(
            streamClientConnection(),
            m_backing,
            vertexCount,
            instanceCount,
            firstVertex,
            firstInstance
        )
    }

    @cxx
    @implementation
    override func drawIndexed(
        _ indexCount: UInt32,
        _ instanceCount: UInt32,
        _ firstIndex: UInt32,
        _ baseVertex: Int32,
        _ firstInstance: UInt32
    ) {
        _ = Messages.RemoteRenderPassEncoder.sendDrawIndexed(
            streamClientConnection(),
            m_backing,
            indexCount,
            instanceCount,
            firstIndex,
            baseVertex,
            firstInstance
        )
    }

    @cxx
    @implementation
    override func drawIndirect(_ indirectBuffer: borrowing WebGPU.Buffer, _ indirectOffset: UInt64) {
        sendDrawIndirect(indirectBuffer, indirectOffset)
    }

    @cxx
    @implementation
    override func drawIndexedIndirect(_ indirectBuffer: borrowing WebGPU.Buffer, _ indirectOffset: UInt64) {
        sendDrawIndexedIndirect(indirectBuffer, indirectOffset)
    }

    @cxx
    @implementation
    override func setBindGroup(_ index: UInt32, _ bindGroup: WebGPU.BindGroup?, _ dynamicOffsets: WebGPU.OptionalVectorUInt32) {
        sendSetBindGroup(index, bindGroup, dynamicOffsets)
    }

    @cxx
    @implementation
    override func pushDebugGroup(_ groupLabel: WTF.String) {
        _ = Messages.RemoteRenderPassEncoder.sendPushDebugGroup(streamClientConnection(), m_backing, groupLabel)
    }

    @cxx
    @implementation
    override func popDebugGroup() {
        _ = Messages.RemoteRenderPassEncoder.sendPopDebugGroup(streamClientConnection(), m_backing)
    }

    @cxx
    @implementation
    override func insertDebugMarker(_ markerLabel: WTF.String) {
        _ = Messages.RemoteRenderPassEncoder.sendInsertDebugMarker(streamClientConnection(), m_backing, markerLabel)
    }

    @cxx
    @implementation
    override func setViewport(_ x: Float, _ y: Float, _ width: Float, _ height: Float, _ minDepth: Float, _ maxDepth: Float) {
        _ = Messages.RemoteRenderPassEncoder.sendSetViewport(streamClientConnection(), m_backing, x, y, width, height, minDepth, maxDepth)
    }

    @cxx
    @implementation
    override func setScissorRect(_ x: UInt32, _ y: UInt32, _ width: UInt32, _ height: UInt32) {
        _ = Messages.RemoteRenderPassEncoder.sendSetScissorRect(streamClientConnection(), m_backing, x, y, width, height)
    }

    @cxx
    @implementation
    override func setBlendConstant(_ color: WebGPU.Color) {
        _ = Messages.RemoteRenderPassEncoder.sendSetBlendConstant(streamClientConnection(), m_backing, color)
    }

    @cxx
    @implementation
    override func setStencilReference(_ stencilValue: UInt32) {
        _ = Messages.RemoteRenderPassEncoder.sendSetStencilReference(streamClientConnection(), m_backing, stencilValue)
    }

    @cxx
    @implementation
    override func beginOcclusionQuery(_ queryIndex: UInt32) {
        _ = Messages.RemoteRenderPassEncoder.sendBeginOcclusionQuery(streamClientConnection(), m_backing, queryIndex)
    }

    @cxx
    @implementation
    override func endOcclusionQuery() {
        _ = Messages.RemoteRenderPassEncoder.sendEndOcclusionQuery(streamClientConnection(), m_backing)
    }

    @cxx
    @implementation
    override func executeBundles(_ renderBundles: WebGPU.VectorRefRenderBundle) {
        sendExecuteBundles(renderBundles)
    }

    @cxx
    @implementation
    override func end() {
        _ = Messages.RemoteRenderPassEncoder.sendEnd(streamClientConnection(), m_backing)
    }

    @cxx
    @implementation
    override func setLabel(_ label: WTF.String) {
        _ = Messages.RemoteRenderPassEncoder.sendSetLabel(streamClientConnection(), m_backing, label)
    }

    @cxx
    @implementation
    override func isValid() -> Bool {
        // The Web Process cannot know. RemoteGPU::isValid() answers it for tests.
        fatalError()
    }
}

#endif
