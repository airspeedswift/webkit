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

extension WebKit.WebGPU.RemotePresentationContextProxy {
    @cxx
    @implementation
    override func configure(_ canvasConfiguration: WebGPU.CanvasConfiguration) {
        guard let convertedConfiguration = WebKit.WebGPU.serialize(canvasConfiguration).value else {
            return
        }

        _ = Messages.RemotePresentationContext.sendConfigure(streamClientConnection(), m_backing, convertedConfiguration)

        m_configuredDevice = .init(WebKit.WebGPU.RemoteDeviceProxy.from(canvasConfiguration.device.get()))
        m_textureProperties = WebKit.WebGPU.RemoteTextureProxyProperties(
            size: WebGPU.Extent3D(width: canvasConfiguration.width, height: canvasConfiguration.height, depthOrArrayLayers: 1),
            mipLevelCount: 1,
            sampleCount: 1,
            dimension: ._2d,
            format: .init(canvasConfiguration.format),
            usage: canvasConfiguration.usage
        )
    }

    @cxx
    @implementation
    override func unconfigure() {
        for index in 0..<m_currentTexture.size() {
            m_currentTexture[index] = .init()
        }
        m_configuredDevice = .init()

        _ = Messages.RemotePresentationContext.sendUnconfigure(streamClientConnection(), m_backing)
    }

    @cxx
    @implementation
    override func getCurrentTexture(_ frameIndex: UInt32) -> WebGPU.RefPtrTexture {
        let index = Int(frameIndex)
        guard index < m_currentTexture.size() else {
            return WebGPU.RefPtrTexture()
        }

        if let texture = m_currentTexture[index].get() {
            texture.undestroy()
        } else {
            // A context that is not configured has no textures.
            guard let device = m_configuredDevice.get() else {
                return WebGPU.RefPtrTexture()
            }

            let identifier = WebKit.WebGPUTextureIdentifier.generate()
            guard
                Messages.RemotePresentationContext.sendGetCurrentTexture(streamClientConnection(), m_backing, identifier, frameIndex)
                    == .NoError
            else {
                return WebGPU.RefPtrTexture()
            }

            m_currentTexture[index] = .init(WebKit.WebGPU.RemoteTextureProxy.create(device, identifier, m_textureProperties, true).get())
        }

        return WebGPU.RefPtrTexture(m_currentTexture[index].get())
    }

    @cxx
    @implementation
    override func renderBufferWasReplaced(_ frameIndex: UInt32) {
        let index = Int(frameIndex)
        if index < m_currentTexture.size() {
            m_currentTexture[index] = .init()
        }
    }

    @cxx
    @implementation
    override func present(_ frameIndex: UInt32) {
        // The Web Process does not present: RemoteCompositorIntegrationProxy does.
        fatalError()
    }

    @cxx
    @implementation
    override func lastFrameGPUCost() -> WTF.Seconds {
        // RemoteCompositorIntegrationProxy reports the cost of a frame to the Web Process.
        fatalError()
    }

    @cxx
    @implementation
    override func lastFramePresentStall() -> WTF.Seconds {
        // RemoteCompositorIntegrationProxy reports the present stall of a frame to the Web Process.
        fatalError()
    }

    @cxx
    @implementation
    override func isValid() -> Bool {
        // The Web Process cannot know. RemoteGPU::isValid() answers it for tests.
        fatalError()
    }
}

#endif
