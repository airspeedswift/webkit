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
internal import wtf

extension WebKit.WebGPU.RemoteCompositorIntegrationProxy {
    #if WTF_PLATFORM_COCOA
    @cxx
    @implementation
    override func recreateRenderBuffers(
        _ width: Int32,
        _ height: Int32,
        _ destinationColorSpace: WebCore.ColorSpace,
        _ alphaMode: WebCore.AlphaPremultiplication,
        _ textureFormat: WebGPU.TextureFormat,
        _ device: WebGPU.Device
    ) -> UInt32 {
        // A failed send answers 0 render buffers.
        Messages.RemoteCompositorIntegration
            .sendRecreateRenderBuffers(
                streamClientConnection(),
                m_backing,
                width,
                height,
                destinationColorSpace,
                alphaMode,
                textureFormat,
                WebKit.WebGPU.identifier(device)
            )
            .renderBufferCount
    }
    #endif

    @cxx
    @implementation
    override func paintCompositedResultsToCanvas(_ buffer: WebCore.ImageBuffer, _ bufferIndex: UInt32) {
        buffer.flushDrawingContext()
        _ = Messages.RemoteCompositorIntegration.sendPaintCompositedResultsToCanvas(
            streamClientConnection(),
            m_backing,
            buffer.renderingResourceIdentifier(),
            bufferIndex
        )
    }

    @cxx
    @implementation
    override func updateContentsHeadroom(_ headroom: Float) {
        _ = Messages.RemoteCompositorIntegration.sendUpdateContentsHeadroom(streamClientConnection(), m_backing, headroom)
    }
}

#endif
