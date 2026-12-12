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

private func equalDescriptors(_ a: WebGPU.OptionalTextureViewDescriptor, _ b: WebGPU.OptionalTextureViewDescriptor) -> Bool {
    guard let first = Optional(fromCxx: a), let second = Optional(fromCxx: b) else {
        return !a.hasValue && !b.hasValue
    }
    return Optional(fromCxx: first.format) == Optional(fromCxx: second.format)
        && Optional(fromCxx: first.dimension) == Optional(fromCxx: second.dimension)
        && first.aspect == second.aspect
        && first.baseMipLevel == second.baseMipLevel
        && Optional(fromCxx: first.mipLevelCount) == Optional(fromCxx: second.mipLevelCount)
        && first.baseArrayLayer == second.baseArrayLayer
        && Optional(fromCxx: first.arrayLayerCount) == Optional(fromCxx: second.arrayLayerCount)
        && first.swizzle.r == second.swizzle.r
        && first.swizzle.g == second.swizzle.g
        && first.swizzle.b == second.swizzle.b
        && first.swizzle.a == second.swizzle.a
}

extension WebKit.WebGPU.RemoteTextureProxy {
    @cxx
    @implementation
    override func createView(_ descriptor: WebGPU.OptionalTextureViewDescriptor) -> WebGPU.RefPtrTextureView {
        if m_isCanvasBacking && m_lastCreatedView.get() != nil && equalDescriptors(descriptor, m_lastCreatedViewDescriptor) {
            return m_lastCreatedView
        }

        let identifier = WebKit.WebGPUTextureViewIdentifier.generate()
        guard Messages.RemoteTexture.sendCreateView(streamClientConnection(), m_backing, descriptor, identifier) == .NoError else {
            return WebGPU.RefPtrTextureView()
        }

        let result = WebGPU.RefPtrTextureView(
            WebKit.WebGPU.RemoteTextureViewProxy.create(self, identifier).get()
        )
        result.get()?.setLabel(Optional(fromCxx: descriptor).map(\.label) ?? WTF.String())
        if !m_isCanvasBacking {
            return result
        }

        m_lastCreatedView = result
        m_lastCreatedViewDescriptor = descriptor
        return result
    }

    @cxx
    @implementation
    override func destroy() {
        _ = Messages.RemoteTexture.sendDestroy(streamClientConnection(), m_backing)
    }

    @cxx
    @implementation
    override func undestroy() {
        _ = Messages.RemoteTexture.sendUndestroy(streamClientConnection(), m_backing)
    }

    @cxx
    @implementation
    override func setLabel(_ label: WTF.String) {
        _ = Messages.RemoteTexture.sendSetLabel(streamClientConnection(), m_backing, label)
    }

    @cxx
    @implementation
    override func isValid() -> Bool {
        // The Web Process cannot know. RemoteGPU::isValid() answers it for tests.
        fatalError()
    }
}

#endif
