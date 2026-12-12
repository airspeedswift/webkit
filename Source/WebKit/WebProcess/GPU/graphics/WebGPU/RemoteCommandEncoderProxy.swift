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

extension WebKit.WebGPU.RemoteCommandEncoderProxy {
    @cxx
    @implementation
    override func beginRenderPass(_ descriptor: WebGPU.RenderPassDescriptor) -> WebGPU.RefPtrRenderPassEncoder {
        guard let convertedDescriptor = WebKit.WebGPU.serialize(descriptor).value else {
            return WebGPU.RefPtrRenderPassEncoder()
        }

        let identifier = WebKit.WebGPURenderPassEncoderIdentifier.generate()
        guard
            Messages.RemoteCommandEncoder.sendBeginRenderPass(streamClientConnection(), m_backing, convertedDescriptor, identifier)
                == .NoError
        else {
            return WebGPU.RefPtrRenderPassEncoder()
        }

        return WebKit.WebGPU.RemoteRenderPassEncoderProxy.createRefPtr(
            self,
            identifier,
            convertedDescriptor
        )
    }

    @cxx
    @implementation
    override func beginComputePass(_ descriptor: WebGPU.OptionalComputePassDescriptor) -> WebGPU.RefPtrComputePassEncoder {
        let convertedDescriptor: WebKit.WebGPU.OptionalComputePassDescriptor
        if let descriptor = Optional(fromCxx: descriptor) {
            convertedDescriptor = WebKit.WebGPU.serialize(consume descriptor)
        } else {
            convertedDescriptor = WebKit.WebGPU.OptionalComputePassDescriptor()
        }

        let identifier = WebKit.WebGPUComputePassEncoderIdentifier.generate()
        guard
            Messages.RemoteCommandEncoder.sendBeginComputePass(streamClientConnection(), m_backing, convertedDescriptor, identifier)
                == .NoError
        else {
            return WebGPU.RefPtrComputePassEncoder()
        }

        return WebKit.WebGPU.RemoteComputePassEncoderProxy.createRefPtr(
            self,
            identifier,
            convertedDescriptor
        )
    }

    @cxx
    @implementation
    override func copyBufferToBuffer(
        _ source: borrowing WebGPU.Buffer,
        _ sourceOffset: UInt64,
        _ destination: borrowing WebGPU.Buffer,
        _ destinationOffset: UInt64,
        _ size: UInt64
    ) {
        let convertedSource = WebKit.WebGPU.identifier(source)
        let convertedDestination = WebKit.WebGPU.identifier(destination)

        _ = Messages.RemoteCommandEncoder.sendCopyBufferToBuffer(
            streamClientConnection(),
            m_backing,
            convertedSource,
            sourceOffset,
            convertedDestination,
            destinationOffset,
            size
        )
    }

    @cxx
    @implementation
    override func copyBufferToTexture(
        _ source: WebGPU.TexelCopyBufferInfo,
        _ destination: WebGPU.TexelCopyTextureInfo,
        _ copySize: WebGPU.Extent3D
    ) {
        let convertedSource = Optional(fromCxx: WebKit.WebGPU.serialize(source))
        assert(convertedSource != nil)
        let convertedDestination = Optional(fromCxx: WebKit.WebGPU.serialize(destination))
        assert(convertedDestination != nil)
        guard let convertedSource, let convertedDestination else {
            return
        }

        _ = Messages.RemoteCommandEncoder.sendCopyBufferToTexture(
            streamClientConnection(),
            m_backing,
            convertedSource,
            convertedDestination,
            copySize
        )
    }

    @cxx
    @implementation
    override func copyTextureToBuffer(
        _ source: WebGPU.TexelCopyTextureInfo,
        _ destination: WebGPU.TexelCopyBufferInfo,
        _ copySize: WebGPU.Extent3D
    ) {
        let convertedSource = Optional(fromCxx: WebKit.WebGPU.serialize(source))
        assert(convertedSource != nil)
        let convertedDestination = Optional(fromCxx: WebKit.WebGPU.serialize(destination))
        assert(convertedDestination != nil)
        guard let convertedSource, let convertedDestination else {
            return
        }

        _ = Messages.RemoteCommandEncoder.sendCopyTextureToBuffer(
            streamClientConnection(),
            m_backing,
            convertedSource,
            convertedDestination,
            copySize
        )
    }

    @cxx
    @implementation
    override func copyTextureToTexture(
        _ source: WebGPU.TexelCopyTextureInfo,
        _ destination: WebGPU.TexelCopyTextureInfo,
        _ copySize: WebGPU.Extent3D
    ) {
        let convertedSource = Optional(fromCxx: WebKit.WebGPU.serialize(source))
        assert(convertedSource != nil)
        let convertedDestination = Optional(fromCxx: WebKit.WebGPU.serialize(destination))
        assert(convertedDestination != nil)
        guard let convertedSource, let convertedDestination else {
            return
        }

        _ = Messages.RemoteCommandEncoder.sendCopyTextureToTexture(
            streamClientConnection(),
            m_backing,
            convertedSource,
            convertedDestination,
            copySize
        )
    }

    @cxx
    @implementation
    override func clearBuffer(_ buffer: borrowing WebGPU.Buffer, _ offset: UInt64, _ size: WebKit.OptionalUInt64) {
        let convertedBuffer = WebKit.WebGPU.identifier(buffer)

        _ = Messages.RemoteCommandEncoder.sendClearBuffer(streamClientConnection(), m_backing, convertedBuffer, offset, size)
    }

    @cxx
    @implementation
    override func pushDebugGroup(_ groupLabel: WTF.String) {
        _ = Messages.RemoteCommandEncoder.sendPushDebugGroup(streamClientConnection(), m_backing, groupLabel)
    }

    @cxx
    @implementation
    override func popDebugGroup() {
        _ = Messages.RemoteCommandEncoder.sendPopDebugGroup(streamClientConnection(), m_backing)
    }

    @cxx
    @implementation
    override func insertDebugMarker(_ markerLabel: WTF.String) {
        _ = Messages.RemoteCommandEncoder.sendInsertDebugMarker(streamClientConnection(), m_backing, markerLabel)
    }

    @cxx
    @implementation
    override func writeTimestamp(_ querySet: borrowing WebGPU.QuerySet, _ queryIndex: UInt32) {
        let convertedQuerySet = WebKit.WebGPU.identifier(querySet)

        _ = Messages.RemoteCommandEncoder.sendWriteTimestamp(streamClientConnection(), m_backing, convertedQuerySet, queryIndex)
    }

    @cxx
    @implementation
    override func resolveQuerySet(
        _ querySet: borrowing WebGPU.QuerySet,
        _ firstQuery: UInt32,
        _ queryCount: UInt32,
        _ destination: borrowing WebGPU.Buffer,
        _ destinationOffset: UInt64
    ) {
        let convertedQuerySet = WebKit.WebGPU.identifier(querySet)
        let convertedDestination = WebKit.WebGPU.identifier(destination)

        _ = Messages.RemoteCommandEncoder.sendResolveQuerySet(
            streamClientConnection(),
            m_backing,
            convertedQuerySet,
            firstQuery,
            queryCount,
            convertedDestination,
            destinationOffset
        )
    }

    @cxx
    @implementation
    override func finish(_ descriptor: WebGPU.CommandBufferDescriptor) -> WebGPU.RefPtrCommandBuffer {
        let identifier = WebKit.WebGPUCommandBufferIdentifier.generate()
        guard Messages.RemoteCommandEncoder.sendFinish(streamClientConnection(), m_backing, descriptor, identifier) == .NoError else {
            return WebGPU.RefPtrCommandBuffer()
        }

        return makeCommandBuffer(identifier, descriptor)
    }

    @cxx
    @implementation
    override func setLabel(_ label: WTF.String) {
        _ = sendSetLabel(label)
    }

    @cxx
    @implementation
    override func isValid() -> Bool {
        // The Web Process cannot know. RemoteGPU::isValid() answers it for tests.
        fatalError()
    }
}

#endif
