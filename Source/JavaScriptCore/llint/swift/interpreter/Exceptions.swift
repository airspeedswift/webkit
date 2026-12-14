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

// Throwing and catching: op_catch's entry and the throw trampolines.

// ---------------------------------------------------------------------------
// op_catch's entry, llint_throw_from_slow_path_trampoline,
// llint_handle_uncaught_exception and fuzzer_return_early_from_loop_hint.

@inline(always)
func catchEntryState() -> (pc: UInt, cfr: CallFrame, cb: CodeBlockView, ucb: UnlinkedCodeBlockView,
                          md: MetadataTable, pb: BytecodePtr, numberTag: UInt64, notCellMask: NotCellMask, bounds: LLIntBounds) {
  let throwFrame = prologueFrame()
#if LLINT_PROBE_CATCH_ENTRY
  if UInt64(throwFrame.argumentCountU32) != 0x7fff_ffff_ffff { LLIntRegs.trap() }
#endif
  let vm = unsafe VMView.fromFrame(throwFrame)
  let tags = unsafe vm.restoreCatchCalleeSaves()
  let cfr = vm.takeCallFrameForCatch()
  unsafe LLIntRegs.setFP(cfr.address)
  let cb = unsafe cfr.codeBlockView
  let ucb = cb.unlinked
  let bounds = LLIntBounds(cb, ucb)
  unsafe LLIntRegs.setSP(cfr.address &- bounds.locals &* 8)
  let pb = cb.instructions
  let md = cb.metadata
  let pc = pb.offset(of: vm.targetInterpreterPCForThrow)
  return (pc, cfr, cb, ucb, md, pb, tags.numberTag, tags.notCellMask, bounds)
}

@_silgen_name("swift_llint_entry_op_catch")
@convention(preserve: "x19-x24,d8-d15")
@_semantics("experimental.fp_lr_are_data")
@inline(never)
func llintCatchEntry(_ a25: MetadataTable?, _ a26: BytecodePtr?, _ a27: UInt64, _ a28: UInt64,
    _ x0: UInt, _ x1: UInt, _ x2: UInt, _ x3: UInt, _ x4: UInt) {
  let e = catchEntryState()
  become opCatch(e.md, e.pb, e.numberTag, e.notCellMask, e.pc, e.cfr, .narrow, e.cb, e.ucb, e.bounds)
}

@_silgen_name("swift_llint_entry_op_catch_wide16")
@convention(preserve: "x19-x24,d8-d15")
@_semantics("experimental.fp_lr_are_data")
@inline(never)
func llintCatchEntryWide16(_ a25: MetadataTable?, _ a26: BytecodePtr?, _ a27: UInt64, _ a28: UInt64,
    _ x0: UInt, _ x1: UInt, _ x2: UInt, _ x3: UInt, _ x4: UInt) {
  let e = catchEntryState()
  become opCatchWide16(e.md, e.pb, e.numberTag, e.notCellMask, e.pc, e.cfr, .narrow, e.cb, e.ucb, e.bounds)
}

@_silgen_name("swift_llint_entry_op_catch_wide32")
@convention(preserve: "x19-x24,d8-d15")
@_semantics("experimental.fp_lr_are_data")
@inline(never)
func llintCatchEntryWide32(_ a25: MetadataTable?, _ a26: BytecodePtr?, _ a27: UInt64, _ a28: UInt64,
    _ x0: UInt, _ x1: UInt, _ x2: UInt, _ x3: UInt, _ x4: UInt) {
  let e = catchEntryState()
  become opCatchWide32(e.md, e.pb, e.numberTag, e.notCellMask, e.pc, e.cfr, .narrow, e.cb, e.ucb, e.bounds)
}

@_silgen_name("swift_llint_entry_llint_throw_from_slow_path_trampoline")
@convention(preserve: "x19-x24,d8-d15")
@_semantics("experimental.fp_lr_are_data")
@inline(never)
func llintThrowFromSlowPathTrampoline(_ a25: MetadataTable?, _ a26: BytecodePtr?, _ a27: UInt64, _ a28: UInt64,
    _ x0: UInt, _ x1: UInt, _ x2: UInt, _ x3: UInt, _ x4: UInt) {
#if LLINT_PROBE_THROW_FROM_SLOW_PATH
  if x3 != 0x7fff_ffff { LLIntRegs.trap() }
#endif
  unsafe VMView.fromFrame(prologueFrame()).saveCalleeSavesToEntryFrame(a25, a26, a27, a28)
  become llintThrowSlow(a25, a26, a27, a28, LLIntRegs.fp(), x1, x2, x3, x4)
}

@_silgen_name("swift_llint_throw_slow")
@convention(preserve: "x19-x24,d8-d15")
@inline(never)
func llintThrowSlow(_ a25: MetadataTable?, _ a26: BytecodePtr?, _ a27: UInt64, _ a28: UInt64,
    _ cfrBits: UInt, _ x1: UInt, _ x2: UInt, _ x3: UInt, _ x4: UInt) {
  let cfr = unsafe CallFrame(atAddress: cfrBits)
  let pb = a26?.address ?? 0
  let r = llint_slow_path_handle_exception(cfr.cPtr, llintCPointer(x4 &+ pb))
  if _slowPath(r.exception == ~0) {
    become llintThrowFromSlowPathTrampoline(a25, a26, a27, a28, 0, 0, 0, 0, x4 &+ pb)
  }
  let pc = r.pc &- pb
  let target = unsafe VMView.fromFrame(cfr).targetMachinePCForThrow
  become target(a25, a26, a27, a28, r.pc, 0, 0, 0, pc)
}

@_silgen_name("swift_llint_entry_llint_handle_uncaught_exception")
@convention(preserve: "x19-x24,d8-d15")
@_semantics("experimental.fp_lr_are_data")
@inline(never)
func llintHandleUncaughtException(_ a25: MetadataTable?, _ a26: BytecodePtr?, _ a27: UInt64, _ a28: UInt64,
    _ x0: UInt, _ x1: UInt, _ x2: UInt, _ x3: UInt, _ x4: UInt) {
#if LLINT_PROBE_UNCAUGHT_EXCEPTION
  if x3 != 0x7fff_ffff { LLIntRegs.trap() }
#endif
  let vm = unsafe VMView.fromFrame(prologueFrame())
  let r = unsafe vm.restoreUncaughtCalleeSaves()
  vm.clearCallFrameForCatch()
  let entryFrame = vm.topEntryFrame
  let restored = unsafe LLIntFrameOps.restoreVMRecord(entryFrame: entryFrame)
  unsafe LLIntRegs.setSP(entryFrame &+ 16)
  unsafe LLIntRegs.setFP(restored.callerFP)
  unsafe LLIntRegs.setLR(restored.returnPC)
  become llintRetStub(r.0, r.1, r.2, r.3, UInt(LLINT_JSVALUE_UNDEFINED))
}

@_silgen_name("swift_llint_entry_fuzzer_return_early_from_loop_hint")
@convention(preserve: "x19-x24,d8-d15")
@_semantics("experimental.fp_lr_are_data")
@inline(never)
func llintFuzzerReturnEarlyFromLoopHint(_ a25: MetadataTable?, _ a26: BytecodePtr?, _ a27: UInt64, _ a28: UInt64,
    _ x0: UInt, _ x1: UInt, _ x2: UInt, _ x3: UInt, _ x4: UInt) {
  let cfr = prologueFrame()
#if LLINT_PROBE_FUZZER_RETURN_EARLY
  if x3 != 0x7fff_ffff { LLIntRegs.trap() }
#endif
  let value = unsafe cfr.codeBlockView.globalObject.globalThis
  let r = unsafe cfr.loadSavedRegisters()
  let callerFP = cfr.callerFP, returnPC = cfr.returnPC
  unsafe LLIntRegs.setSP(cfr.address &+ 16)
  unsafe LLIntRegs.setFP(callerFP)
  unsafe LLIntRegs.setLR(returnPC)
  become llintRetStub(r.0, r.1, r.2, r.3, value)
}

@_silgen_name("swift_llint_llint_throw_from_slow_path_trampoline") @convention(preserve: "x19-x24,d8-d15") @inline(never)
func llintThrowFromSlowPathTrampolineSlot(_ md: MetadataTable, _ pb: BytecodePtr, _ numberTag: UInt64, _ notCellMask: NotCellMask,
    _ pc: UInt, _ cfr: CallFrame, _ table: DispatchTable, _ x23: CodeBlockView, _ x24: UnlinkedCodeBlockView, _ bounds: LLIntBounds) {
  let _ = bounds
  become llintThrow(md, pb, numberTag, notCellMask, pc, cfr, table, x23, x24)
}
@_silgen_name("swift_llint_llint_handle_uncaught_exception") @convention(preserve: "x19-x24,d8-d15") @inline(never)
func llintHandleUncaughtExceptionSlot(_ md: MetadataTable, _ pb: BytecodePtr, _ numberTag: UInt64, _ notCellMask: NotCellMask,
    _ pc: UInt, _ cfr: CallFrame, _ table: DispatchTable, _ x23: CodeBlockView, _ x24: UnlinkedCodeBlockView, _ bounds: LLIntBounds) {
  let _ = bounds
  become llintHandleUncaughtException(md, pb, numberTag, notCellMask.raw, 0, 0, 0, 0, pc)
}
@_silgen_name("swift_llint_fuzzer_return_early_from_loop_hint") @convention(preserve: "x19-x24,d8-d15") @inline(never)
func llintFuzzerReturnEarlyFromLoopHintSlot(_ md: MetadataTable, _ pb: BytecodePtr, _ numberTag: UInt64, _ notCellMask: NotCellMask,
    _ pc: UInt, _ cfr: CallFrame, _ table: DispatchTable, _ x23: CodeBlockView, _ x24: UnlinkedCodeBlockView, _ bounds: LLIntBounds) {
  let _ = bounds
  become llintFuzzerReturnEarlyFromLoopHint(md, pb, numberTag, notCellMask.raw, 0, 0, 0, 0, pc)
}
