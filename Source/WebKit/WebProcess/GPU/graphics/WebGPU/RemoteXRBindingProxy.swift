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

extension WebKit.WebGPU.RemoteXRBindingProxy {
    @cxx
    @implementation
    override func createProjectionLayer(_ descriptor: WebGPU.XRProjectionLayerDescriptor) -> WebGPU.RefPtrXRProjectionLayer {
        let identifier = WebKit.WebGPUXRProjectionLayerIdentifier.generate()
        guard
            Messages.RemoteXRBinding.sendCreateProjectionLayer(
                streamClientConnection(),
                m_backing,
                descriptor.colorFormat,
                descriptor.depthStencilFormat,
                descriptor.textureUsage,
                descriptor.scaleFactor,
                identifier
            ) == .NoError
        else {
            return WebGPU.RefPtrXRProjectionLayer()
        }

        return WebGPU.RefPtrXRProjectionLayer(makeProjectionLayer(identifier).get())
    }

    @cxx
    @implementation
    override func getViewSubImage(_ projectionLayer: WebGPU.XRProjectionLayer) -> WebGPU.RefPtrXRSubImage {
        let identifier = WebKit.WebGPUXRSubImageIdentifier.generate()
        guard
            Messages.RemoteXRBinding.sendGetViewSubImage(
                streamClientConnection(),
                m_backing,
                WebKit.WebGPU.identifier(projectionLayer),
                identifier
            ) == .NoError
        else {
            return WebGPU.RefPtrXRSubImage()
        }

        return WebGPU.RefPtrXRSubImage(WebKit.WebGPU.RemoteXRSubImageProxy.create(m_parent.get(), identifier).get())
    }

    @cxx
    @implementation
    override func isValid() -> Bool {
        // The Web Process cannot know. RemoteGPU::isValid() answers it for tests.
        fatalError()
    }
}

#endif
