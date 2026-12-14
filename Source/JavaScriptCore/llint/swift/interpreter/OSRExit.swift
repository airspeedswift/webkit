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

// OSR exit into the interpreter: the normal and checkpoint exit trampolines and the other return points JIT code
// jumps to through the opcode map.

// ---------------------------------------------------------------------------
// OSR-exit return points and small entry glue.

@_silgen_name("swift_llint_entry_normal_osr_exit_trampoline")
@convention(preserve: "x19-x24,d8-d15")
@inline(never)
func llintNormalOSRExitTrampoline(_ md: MetadataTable?, _ pb: BytecodePtr?, _ numberTag: UInt64, _ notCellMask: UInt64,
    _ x0: UInt, _ x1: UInt, _ x2: UInt, _ x3: UInt, _ x4: UInt) {
#if LLINT_PROBE_NORMAL_OSR_EXIT
  if x3 != 1 { LLIntRegs.trap() }
#endif
  guard let p = pb else { LLIntRegs.trap() }
  let op = p.rawOpcode(at: x4)
  let entry = DispatchTable.narrowMapEntry(op)
  become entry(md, pb, numberTag, notCellMask, x0, x1, x2, x3, x4)
}

@inline(always)
func osrExitResetSP() {
  let cfr = CallFrame.fromFP()
  unsafe LLIntRegs.setSP(cfr.address &- cfr.codeBlockView.numCalleeLocals &* 8)
}

@_silgen_name("swift_llint_entry_checkpoint_osr_exit_trampoline")
@convention(preserve: "x19-x24,d8-d15")
@_semantics("experimental.fp_lr_are_data")
@inline(never)
func llintCheckpointOSRExitTrampoline(_ md: MetadataTable?, _ pb: BytecodePtr?, _ numberTag: UInt64, _ notCellMask: UInt64,
    _ x0: UInt, _ x1: UInt, _ x2: UInt, _ x3: UInt, _ x4: UInt) {
  osrExitResetSP()
  become llintCheckpointReturnSlow(md, pb, numberTag, notCellMask, LLIntRegs.fp(), 0, 0, 0, 0)
}

@_silgen_name("swift_llint_entry_checkpoint_osr_exit_from_inlined_call_trampoline")
@convention(preserve: "x19-x24,d8-d15")
@_semantics("experimental.fp_lr_are_data")
@inline(never)
func llintCheckpointOSRExitFromInlinedCallTrampoline(_ md: MetadataTable?, _ pb: BytecodePtr?, _ numberTag: UInt64, _ notCellMask: UInt64,
    _ x0: UInt, _ x1: UInt, _ x2: UInt, _ x3: UInt, _ x4: UInt) {
  osrExitResetSP()
  become llintCheckpointReturnSlow(md, pb, numberTag, notCellMask, LLIntRegs.fp(), x0, 1, 0, 0)
}

@_silgen_name("swift_llint_entry_array_sort_comparator_return_trampoline")
@convention(preserve: "x19-x24,d8-d15")
@_semantics("experimental.fp_lr_are_data")
@inline(never)
func llintArraySortComparatorReturnTrampoline(_ md: MetadataTable?, _ pb: BytecodePtr?, _ numberTag: UInt64, _ notCellMask: UInt64,
    _ x0: UInt, _ x1: UInt, _ x2: UInt, _ x3: UInt, _ x4: UInt) {
  osrExitResetSP()
  become llintCheckpointReturnSlow(md, pb, numberTag, notCellMask, LLIntRegs.fp(), 0, 2, 0, 0)
}

@_silgen_name("swift_llint_checkpoint_return_slow")
@convention(preserve: "x19-x24,d8-d15")
@inline(never)
func llintCheckpointReturnSlow(_ md: MetadataTable?, _ pb: BytecodePtr?, _ numberTag: UInt64, _ notCellMask: UInt64,
    _ cfrBits: UInt, _ result: UInt, _ which: UInt, _ x3: UInt, _ x4: UInt) {
#if LLINT_PROBE_CHECKPOINT_RETURN
  if cfrBits != 0 { LLIntRegs.trap() }
#endif
  let cfr = unsafe CallFrame(atAddress: cfrBits)
  let r: SwiftLLIntPair
  switch which {
  case 0: r = llint_slow_path_checkpoint_osr_exit(cfr.cPtr, 0)
  case 1: r = llint_slow_path_checkpoint_osr_exit_from_inlined_call(cfr.cPtr, UInt64(result))
  default: r = llint_slow_path_array_sort_comparator_return(cfr.cPtr, 0)
  }
  let cb = unsafe cfr.codeBlockView
  let r0 = r.first
  let newPB = r0 == 1 ? cb.jitDataOptional : pb
  if _slowPath(cb.vm.hasException) {
    become llintThrowFromSlowPathTrampoline(md, newPB, numberTag, notCellMask, r0, r.second, 0, 0, x4)
  }
  let next = r0 &- (newPB?.address ?? 0)
  let jump = unsafe llintAsAsmStateEntry(r.second)
  become jump(md, newPB, numberTag, notCellMask, r0, r.second, 0, 0, next)
}

@_silgen_name("swift_llint_entry_llint_get_host_call_return_value")
@convention(preserve: "x19-x24,d8-d15")
@_semantics("experimental.fp_lr_are_data")
@inline(never)
func llintGetHostCallReturnValue(_ a25: MetadataTable?, _ a26: BytecodePtr?, _ a27: UInt64, _ a28: UInt64) {
#if LLINT_PROBE_HOST_CALL_RETURN_VALUE
  if a27 != 1 { LLIntRegs.trap() }
#endif
  let vm = unsafe VMView.fromCellAddress(LLIntFrameOps.calleeAtSPPlus8())
  become llintRetStub(a25, a26, a27, a28, vm.encodedHostCallReturnValue)
}

@_silgen_name("swift_llint_entry_llint_throw_during_call_trampoline")
@convention(preserve: "x19-x24,d8-d15")
@_semantics("experimental.fp_lr_are_data")
@inline(never)
func llintThrowDuringCallTrampoline(_ md: MetadataTable?, _ pb: BytecodePtr?, _ numberTag: UInt64, _ notCellMask: UInt64,
    _ x0: UInt, _ x1: UInt, _ x2: UInt, _ x3: UInt, _ x4: UInt) {
#if LLINT_PROBE_THROW_DURING_CALL
  if x0 != 1 { LLIntRegs.trap() }
#endif
  become llintThrowFromSlowPathTrampoline(md, pb, numberTag, notCellMask, x0, x1, LLIntRegs.lr(), x3, x4)
}

@_silgen_name("swift_llint_normal_osr_exit_trampoline") @convention(preserve: "x19-x24,d8-d15") @inline(never)
func llintNormalOSRExitTrampolineSlot(_ a25: MetadataTable?, _ a26: BytecodePtr?, _ a27: UInt64, _ a28: UInt64, _ x0: UInt, _ x1: UInt, _ x2: UInt, _ x3: UInt, _ x4: UInt) {
  become llintNormalOSRExitTrampoline(a25, a26, a27, a28, x0, x1, x2, x3, x4)
}
@_silgen_name("swift_llint_checkpoint_osr_exit_trampoline") @convention(preserve: "x19-x24,d8-d15") @inline(never)
func llintCheckpointOSRExitTrampolineSlot(_ a25: MetadataTable?, _ a26: BytecodePtr?, _ a27: UInt64, _ a28: UInt64, _ x0: UInt, _ x1: UInt, _ x2: UInt, _ x3: UInt, _ x4: UInt) {
  become llintCheckpointOSRExitTrampoline(a25, a26, a27, a28, x0, x1, x2, x3, x4)
}
@_silgen_name("swift_llint_checkpoint_osr_exit_from_inlined_call_trampoline") @convention(preserve: "x19-x24,d8-d15") @inline(never)
func llintCheckpointOSRExitFromInlinedCallTrampolineSlot(_ a25: MetadataTable?, _ a26: BytecodePtr?, _ a27: UInt64, _ a28: UInt64, _ x0: UInt, _ x1: UInt, _ x2: UInt, _ x3: UInt, _ x4: UInt) {
  become llintCheckpointOSRExitFromInlinedCallTrampoline(a25, a26, a27, a28, x0, x1, x2, x3, x4)
}
@_silgen_name("swift_llint_array_sort_comparator_return_trampoline") @convention(preserve: "x19-x24,d8-d15") @inline(never)
func llintArraySortComparatorReturnTrampolineSlot(_ a25: MetadataTable?, _ a26: BytecodePtr?, _ a27: UInt64, _ a28: UInt64, _ x0: UInt, _ x1: UInt, _ x2: UInt, _ x3: UInt, _ x4: UInt) {
  become llintArraySortComparatorReturnTrampoline(a25, a26, a27, a28, x0, x1, x2, x3, x4)
}
@_silgen_name("swift_llint_llint_get_host_call_return_value") @convention(preserve: "x19-x24,d8-d15") @inline(never)
func llintGetHostCallReturnValueSlot(_ a25: MetadataTable?, _ a26: BytecodePtr?, _ a27: UInt64, _ a28: UInt64) {
  become llintGetHostCallReturnValue(a25, a26, a27, a28)
}
@_silgen_name("swift_llint_llint_throw_during_call_trampoline") @convention(preserve: "x19-x24,d8-d15") @inline(never)
func llintThrowDuringCallTrampolineSlot(_ a25: MetadataTable?, _ a26: BytecodePtr?, _ a27: UInt64, _ a28: UInt64, _ x0: UInt, _ x1: UInt, _ x2: UInt, _ x3: UInt, _ x4: UInt) {
  become llintThrowDuringCallTrampoline(a25, a26, a27, a28, x0, x1, x2, x3, x4)
}
