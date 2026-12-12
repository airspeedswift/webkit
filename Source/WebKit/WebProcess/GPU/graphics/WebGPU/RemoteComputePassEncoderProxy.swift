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

extension WebKit.WebGPU.RemoteComputePassEncoderProxy {
    @cxx
    @implementation
    override func setPipeline(_ computePipeline: borrowing WebGPU.ComputePipeline) {
        sendSetPipeline(computePipeline)
    }

    @cxx
    @implementation
    override func dispatch(_ workgroupCountX: UInt32, _ workgroupCountY: UInt32, _ workgroupCountZ: UInt32) {
        _ = Messages.RemoteComputePassEncoder.sendDispatch(
            streamClientConnection(),
            m_backing,
            workgroupCountX,
            workgroupCountY,
            workgroupCountZ
        )
    }

    @cxx
    @implementation
    override func dispatchIndirect(_ indirectBuffer: borrowing WebGPU.Buffer, _ indirectOffset: UInt64) {
        sendDispatchIndirect(indirectBuffer, indirectOffset)
    }

    @cxx
    @implementation
    override func end() {
        _ = sendEnd()
    }

    @cxx
    @implementation
    override func setBindGroup(_ index: UInt32, _ bindGroup: WebGPU.BindGroup?, _ dynamicOffsets: WebGPU.OptionalVectorUInt32) {
        sendSetBindGroup(index, bindGroup, dynamicOffsets)
    }

    @cxx
    @implementation
    override func pushDebugGroup(_ groupLabel: WTF.String) {
        _ = Messages.RemoteComputePassEncoder.sendPushDebugGroup(streamClientConnection(), m_backing, groupLabel)
    }

    @cxx
    @implementation
    override func popDebugGroup() {
        _ = Messages.RemoteComputePassEncoder.sendPopDebugGroup(streamClientConnection(), m_backing)
    }

    @cxx
    @implementation
    override func insertDebugMarker(_ markerLabel: WTF.String) {
        _ = Messages.RemoteComputePassEncoder.sendInsertDebugMarker(streamClientConnection(), m_backing, markerLabel)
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
