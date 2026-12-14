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

// Function, arity-check, program, module-program and eval prologues (entry from JS and from C++), including
// tier-up checks and the 4-slot (x25..x28) callee-save stores.

// ---------------------------------------------------------------------------
// llint_function_for_call_prologue and llint_function_for_construct_prologue.

@inline(always) func prologueFrame() -> CallFrame { CallFrame.fromFP() }
@inline(always) func prologueCodeBlock(_ cfr: CallFrame) -> CodeBlockView { unsafe cfr.codeBlockView }

@inline(always)
func prologueFrameBottom(_ cfr: CallFrame, _ cb: CodeBlockView) -> UInt {
  cfr.address &- cb.numCalleeLocals &* 8
}

@inline(always)
func prologueStackLimit(_ cb: CodeBlockView) -> UInt {
  cb.vm.trapAwareSoftStackLimit
}

@inline(always)
@unsafe func prologueRegisters(_ cb: CodeBlockView, unlinked: UnlinkedCodeBlockView? = nil,
                  locals: UInt? = nil, numParameters: UInt? = nil)
    -> (table: DispatchTable, pb: BytecodePtr, md: MetadataTable, ucb: UnlinkedCodeBlockView, numberTag: UInt64, bounds: LLIntBounds) {
  let u = unlinked ?? cb.unlinked
  return unsafe (.narrow, cb.instructions, cb.metadata, u, LLINT_JSVALUE_NUMBER_TAG, LLIntBounds(cb, u, locals: locals, numParameters: numParameters))
}

@unsafe @inline(always)
func prologueProfileAndRegisters(_ frame: CallFrame, _ cb: CodeBlockView, skip: UInt,
                            unlinked: UnlinkedCodeBlockView? = nil, locals: UInt? = nil)
    -> (table: DispatchTable, pb: BytecodePtr, md: MetadataTable, ucb: UnlinkedCodeBlockView, numberTag: UInt64, bounds: LLIntBounds) {
  let numParams = unsafe LLIntFrameOps.profileArguments(frame, cb, skip: skip)
  return unsafe prologueRegisters(cb, unlinked: unlinked, locals: locals, numParameters: numParams)
}

@unsafe @inline(always)
func finishPrologue(_ frame: CallFrame, _ cb: CodeBlockView, _ newSP: UInt, skip: UInt = 0,
               unlinked: UnlinkedCodeBlockView? = nil, locals: UInt? = nil)
    -> (table: DispatchTable, pb: BytecodePtr, md: MetadataTable, ucb: UnlinkedCodeBlockView, numberTag: UInt64, bounds: LLIntBounds) {
  unsafe LLIntFrameOps.zeroStackDown(to: newSP)
  return unsafe prologueProfileAndRegisters(frame, cb, skip: skip, unlinked: unlinked, locals: locals)
}

@_silgen_name("swift_llint_entry_llint_function_for_call_prologue")
@convention(preserve: "x19-x24,d8-d15")
@_semantics("experimental.fp_lr_are_data")
@inline(never)
func llintFunctionForCallPrologue(_ a25: MetadataTable?, _ a26: BytecodePtr?, _ a27: UInt64, _ a28: UInt64) {
  let cfrBits = LLIntRegs.sp() &- 16
  let callerFP = LLIntRegs.fp()
  let callerLR = LLIntRegs.lr()
  unsafe LLIntRegs.setSP(cfrBits &- UInt(bitPattern: LLINT_CALLEE_SAVE_SLOTS &* 8))
  let cfr = unsafe CallFrame(atAddress: cfrBits)
  unsafe cfr.writeFrameRecord(fp: callerFP, lr: callerLR)
  unsafe LLIntRegs.setFP(cfrBits)
  let cb = unsafe cfr.codeBlockView
  let ucb = cb.unlinked
  let counter = ucb.bumpExecuteCounterUnchecked(5)
  if _slowPath(counter >= 0) {
    become llintPrologueEntryOSR(a25, a26, a27, a28, cfrBits)
  }
  cfr.storeCalleeSaves(a25, a26, a27, a28)
  let locals = cb.numCalleeLocals
  let newSP = cfr.address &- locals &* 8
  if _slowPath(prologueStackLimit(cb) > newSP) {
    become llintPrologueStackCheck(nil, nil, 0, 0, 0, cfr, newSP)
  }
  let d = unsafe finishPrologue(cfr, cb, newSP, skip: 0, unlinked: ucb, locals: locals)
  become d.table[d.pb.rawOpcode(at: 0)](d.md, d.pb, d.numberTag, NotCellMask.constant, 0, cfr, d.table, cb, d.ucb, d.bounds)
}

@_silgen_name("swift_llint_entry_llint_function_for_construct_prologue")
@convention(preserve: "x19-x24,d8-d15")
@_semantics("experimental.fp_lr_are_data")
@inline(never)
func llintFunctionForConstructPrologue(_ a25: MetadataTable?, _ a26: BytecodePtr?, _ a27: UInt64, _ a28: UInt64) {
  let cfrBits = LLIntRegs.sp() &- 16
  let callerFP = LLIntRegs.fp()
  let callerLR = LLIntRegs.lr()
  unsafe LLIntRegs.setSP(cfrBits &- UInt(bitPattern: LLINT_CALLEE_SAVE_SLOTS &* 8))
  let cfr = unsafe CallFrame(atAddress: cfrBits)
  unsafe cfr.writeFrameRecord(fp: callerFP, lr: callerLR)
  unsafe LLIntRegs.setFP(cfrBits)
  let cb = unsafe cfr.codeBlockView
  let ucb = cb.unlinked
  let counter = ucb.bumpExecuteCounterUnchecked(5)
  if _slowPath(counter >= 0) {
    become llintPrologueEntryOSRConstruct(a25, a26, a27, a28, cfrBits)
  }
  cfr.storeCalleeSaves(a25, a26, a27, a28)
  let locals = cb.numCalleeLocals
  let newSP = cfr.address &- locals &* 8
  if _slowPath(prologueStackLimit(cb) > newSP) {
    become llintPrologueStackCheck(nil, nil, 0, 0, 1, cfr, newSP)
  }
  let d = unsafe finishPrologue(cfr, cb, newSP, skip: 1, unlinked: ucb, locals: locals)
  become d.table[d.pb.rawOpcode(at: 0)](d.md, d.pb, d.numberTag, NotCellMask.constant, 0, cfr, d.table, cb, d.ucb, d.bounds)
}

@_silgen_name("swift_llint_prologue_entry_osr")
@convention(preserve: "x19-x24,d8-d15")
@inline(never)
func llintPrologueEntryOSR(_ a25: MetadataTable?, _ a26: BytecodePtr?, _ a27: UInt64, _ a28: UInt64, _ cfrBits: UInt) {
  let r = llint_entry_osr_function_for_call(llintCPointer(cfrBits), llintCPointer(0))
  if r.first != 0 {
    become llintPrologueEnterJIT(a25, a26, a27, a28, r.first)
  }
  become llintPrologueSaveAndCheck(a25, a26, a27, a28, 0)
}

@_silgen_name("swift_llint_prologue_entry_osr_construct")
@convention(preserve: "x19-x24,d8-d15")
@inline(never)
func llintPrologueEntryOSRConstruct(_ a25: MetadataTable?, _ a26: BytecodePtr?, _ a27: UInt64, _ a28: UInt64, _ cfrBits: UInt) {
  let r = llint_entry_osr_function_for_construct(llintCPointer(cfrBits), llintCPointer(0))
  if r.first != 0 {
    become llintPrologueEnterJIT(a25, a26, a27, a28, r.first)
  }
  become llintPrologueSaveAndCheck(a25, a26, a27, a28, 1)
}

@_silgen_name("swift_llint_prologue_enter_jit")
@convention(preserve: "x19-x24,d8-d15")
@_semantics("experimental.fp_lr_are_data")
@inline(never)
func llintPrologueEnterJIT(_ a25: MetadataTable?, _ a26: BytecodePtr?, _ a27: UInt64, _ a28: UInt64, _ target: UInt) {
  let cfr = prologueFrame()
  let callerFP = cfr.callerFP, returnPC = cfr.returnPC
  unsafe LLIntRegs.setSP(cfr.address &+ 16)
  unsafe LLIntRegs.setFP(callerFP)
  unsafe LLIntRegs.setLR(returnPC)
  let jump = unsafe llintAsPrologueJITEntry(target)
  become jump(a25, a26, a27, a28)
}

@_silgen_name("swift_llint_prologue_save")
@convention(preserve: "x19-x24,d8-d15")
@_semantics("experimental.fp_lr_are_data")
@inline(never)
func llintPrologueSaveAndCheck(_ a25: MetadataTable?, _ a26: BytecodePtr?, _ a27: UInt64, _ a28: UInt64, _ skip: UInt) {
  let cfr = prologueFrame()
  cfr.storeCalleeSaves(a25, a26, a27, a28)
  let cb = unsafe cfr.codeBlockView
  let newSP = prologueFrameBottom(cfr, cb)
  if _slowPath(prologueStackLimit(cb) > newSP) {
    become llintPrologueStackCheck(nil, nil, 0, 0, skip, cfr, newSP)
  }
  become llintPrologueFinish(nil, nil, 0, 0, skip, cfr, newSP)
}

@_silgen_name("swift_llint_prologue_stack_check")
@convention(preserve: "x19-x24,d8-d15")
@inline(never)
func llintPrologueStackCheck(_ md: MetadataTable?, _ pb: BytecodePtr?, _ x27: UInt64, _ x28: UInt64,
    _ pc: UInt, _ cfr: CallFrame?, _ newSP: UInt) {
  guard let frame = cfr else { LLIntRegs.trap() }
  let cb = unsafe frame.codeBlockView
  let r = llint_check_stack_and_vm_traps(frame.cPtr, cb.instructions.cPtr(at: 0), llintCPointer(newSP))
  if r.second != 0 {
    become llintPrologueThrow(nil, nil, 0, 0, 0, frame, r.second)
  }
  let sp2 = prologueFrameBottom(frame, cb)
  become llintPrologueFinish(nil, nil, 0, 0, pc, frame, sp2)
}

@_silgen_name("swift_llint_prologue_throw")
@convention(preserve: "x19-x24,d8-d15")
@_semantics("experimental.fp_lr_are_data")
@inline(never)
func llintPrologueThrow(_ md: MetadataTable?, _ pb: BytecodePtr?, _ x27: UInt64, _ x28: UInt64,
    _ pc: UInt, _ cfr: CallFrame?, _ throwFrame: UInt) {
  guard let frame = cfr else { LLIntRegs.trap() }
  let r = unsafe frame.loadSavedRegisters()
  unsafe LLIntRegs.setFP(throwFrame)
  become llintThrowFromSlowPathTrampoline(r.0, r.1, r.2, r.3, 0, 0, 0, 0, 0)
}

@_silgen_name("swift_llint_prologue_finish")
@convention(preserve: "x19-x24,d8-d15")
@_semantics("experimental.fp_lr_are_data")
@inline(never)
func llintPrologueFinish(_ md: MetadataTable?, _ pb: BytecodePtr?, _ x27: UInt64, _ x28: UInt64,
    _ pc: UInt, _ cfr: CallFrame?, _ newSP: UInt) {
  guard let frame = cfr else { LLIntRegs.trap() }
  let cb = unsafe frame.codeBlockView
  unsafe LLIntFrameOps.zeroStackDown(to: newSP)
  if _slowPath(pc & prologueArityFlag != 0) && arityIsShort(frame, cb) {
    become llintArityFixup(nil, nil, 0, 0, pc & 1, frame, 0)
  }
  let d = unsafe pc & prologueNoProfileFlag != 0 ? prologueRegisters(cb) : prologueProfileAndRegisters(frame, cb, skip: pc & 1)
  become d.table[d.pb.rawOpcode(at: 0)](d.md, d.pb, d.numberTag, NotCellMask.constant, 0, frame, d.table, cb, d.ucb, d.bounds)
}

@_silgen_name("swift_llint_llint_function_for_call_prologue")
@convention(preserve: "x19-x24,d8-d15")
@inline(never)
func llintFunctionForCallPrologueTableSlot(_ a25: MetadataTable?, _ a26: BytecodePtr?, _ a27: UInt64, _ a28: UInt64) {
  become llintFunctionForCallPrologue(a25, a26, a27, a28)
}

@_silgen_name("swift_llint_llint_function_for_construct_prologue")
@convention(preserve: "x19-x24,d8-d15")
@inline(never)
func llintFunctionForConstructPrologueTableSlot(_ a25: MetadataTable?, _ a26: BytecodePtr?, _ a27: UInt64, _ a28: UInt64) {
  become llintFunctionForConstructPrologue(a25, a26, a27, a28)
}

// ---------------------------------------------------------------------------
// the arity-check prologues, llint_function_for_{call,construct}_arity_check.

let prologueArityFlag: UInt = 2

#if LLINT_ARITY_FILL_NEG
let arityFillValue: UInt64 = LLINT_JSVALUE_NULL
#else
let arityFillValue: UInt64 = LLINT_JSVALUE_UNDEFINED
#endif

@inline(always)
func arityIsShort(_ frame: CallFrame, _ cb: CodeBlockView) -> Bool {
  UInt(frame.argumentCountU32) < cb.numParameters
}

@unsafe @inline(always)
func arityMoveFrame(_ frame: CallFrame, _ slotsToAdd: UInt) -> CallFrame {
  unsafe LLIntFrameOps.arityMove(frame, slotsToAdd, fill: arityFillValue)
}

@_silgen_name("swift_llint_entry_llint_function_for_call_arity_check")
@convention(preserve: "x19-x24,d8-d15")
@_semantics("experimental.fp_lr_are_data")
@inline(never)
func llintFunctionForCallArityCheck(_ a25: MetadataTable?, _ a26: BytecodePtr?, _ a27: UInt64, _ a28: UInt64) {
  let cfrBits = LLIntRegs.sp() &- 16
  let callerFP = LLIntRegs.fp()
  let callerLR = LLIntRegs.lr()
  unsafe LLIntRegs.setSP(cfrBits &- UInt(bitPattern: LLINT_CALLEE_SAVE_SLOTS &* 8))
  let cfr = unsafe CallFrame(atAddress: cfrBits)
  unsafe cfr.writeFrameRecord(fp: callerFP, lr: callerLR)
  unsafe LLIntRegs.setFP(cfrBits)
  let cb = unsafe cfr.codeBlockView
  let ucb = cb.unlinked
  let counter = ucb.bumpExecuteCounterUnchecked(5)
  if _slowPath(counter >= 0) {
    become llintPrologueEntryOSRArityCall(a25, a26, a27, a28, cfrBits)
  }
  cfr.storeCalleeSaves(a25, a26, a27, a28)
  let newSP = prologueFrameBottom(cfr, cb)
  if _slowPath(prologueStackLimit(cb) > newSP) {
    become llintPrologueStackCheck(nil, nil, 0, 0, prologueArityFlag, cfr, newSP)
  }
  unsafe LLIntFrameOps.zeroStackDown(to: newSP)
  if _slowPath(arityIsShort(cfr, cb)) {
    become llintArityFixup(nil, nil, 0, 0, 0, cfr, 0)
  }
  let d = unsafe prologueProfileAndRegisters(cfr, cb, skip: 0, unlinked: ucb)
  become d.table[d.pb.rawOpcode(at: 0)](d.md, d.pb, d.numberTag, NotCellMask.constant, 0, cfr, d.table, cb, d.ucb, d.bounds)
}

@_silgen_name("swift_llint_entry_llint_function_for_construct_arity_check")
@convention(preserve: "x19-x24,d8-d15")
@_semantics("experimental.fp_lr_are_data")
@inline(never)
func llintFunctionForConstructArityCheck(_ a25: MetadataTable?, _ a26: BytecodePtr?, _ a27: UInt64, _ a28: UInt64) {
  let cfrBits = LLIntRegs.sp() &- 16
  let callerFP = LLIntRegs.fp()
  let callerLR = LLIntRegs.lr()
  unsafe LLIntRegs.setSP(cfrBits &- UInt(bitPattern: LLINT_CALLEE_SAVE_SLOTS &* 8))
  let cfr = unsafe CallFrame(atAddress: cfrBits)
  unsafe cfr.writeFrameRecord(fp: callerFP, lr: callerLR)
  unsafe LLIntRegs.setFP(cfrBits)
  let cb = unsafe cfr.codeBlockView
  let ucb = cb.unlinked
  let counter = ucb.bumpExecuteCounterUnchecked(5)
  if _slowPath(counter >= 0) {
    become llintPrologueEntryOSRArityConstruct(a25, a26, a27, a28, cfrBits)
  }
  cfr.storeCalleeSaves(a25, a26, a27, a28)
  let newSP = prologueFrameBottom(cfr, cb)
  if _slowPath(prologueStackLimit(cb) > newSP) {
    become llintPrologueStackCheck(nil, nil, 0, 0, 1 | prologueArityFlag, cfr, newSP)
  }
  unsafe LLIntFrameOps.zeroStackDown(to: newSP)
  if _slowPath(arityIsShort(cfr, cb)) {
    become llintArityFixup(nil, nil, 0, 0, 1, cfr, 0)
  }
  let d = unsafe prologueProfileAndRegisters(cfr, cb, skip: 1, unlinked: ucb)
  become d.table[d.pb.rawOpcode(at: 0)](d.md, d.pb, d.numberTag, NotCellMask.constant, 0, cfr, d.table, cb, d.ucb, d.bounds)
}

@_silgen_name("swift_llint_prologue_entry_osr_arity")
@convention(preserve: "x19-x24,d8-d15")
@inline(never)
func llintPrologueEntryOSRArityCall(_ a25: MetadataTable?, _ a26: BytecodePtr?, _ a27: UInt64, _ a28: UInt64, _ cfrBits: UInt) {
  let r = llint_entry_osr_function_for_call_arityCheck(llintCPointer(cfrBits), llintCPointer(0))
  if r.first != 0 {
    become llintPrologueEnterJIT(a25, a26, a27, a28, r.first)
  }
  become llintPrologueSaveAndCheck(a25, a26, a27, a28, prologueArityFlag)
}

@_silgen_name("swift_llint_prologue_entry_osr_arity_construct")
@convention(preserve: "x19-x24,d8-d15")
@inline(never)
func llintPrologueEntryOSRArityConstruct(_ a25: MetadataTable?, _ a26: BytecodePtr?, _ a27: UInt64, _ a28: UInt64, _ cfrBits: UInt) {
  let r = llint_entry_osr_function_for_construct_arityCheck(llintCPointer(cfrBits), llintCPointer(0))
  if r.first != 0 {
    become llintPrologueEnterJIT(a25, a26, a27, a28, r.first)
  }
  become llintPrologueSaveAndCheck(a25, a26, a27, a28, 1 | prologueArityFlag)
}

@_silgen_name("swift_llint_arity_fixup")
@convention(preserve: "x19-x24,d8-d15")
@_semantics("experimental.fp_lr_are_data")
@inline(never)
func llintArityFixup(_ md: MetadataTable?, _ pb: BytecodePtr?, _ x27: UInt64, _ x28: UInt64,
    _ pc: UInt, _ cfr: CallFrame?, _ x24: UInt) {
  guard let frame = cfr else { LLIntRegs.trap() }
  let cb = unsafe frame.codeBlockView
  let n = cb.numParameters
  let argc = UInt(frame.argumentCountU32)
  let slots = (n &+ ((n &+ UInt(bitPattern: LLINT_CALL_FRAME_HEADER_SLOTS)) & 1)) &- argc
  let grown = LLIntRegs.sp() &- ((slots &+ 1) & ~1) &* 8
  let limit = cb.vm.softStackLimit
  if _slowPath(limit > grown) {
    become llintArityCheckSlow(nil, nil, 0, 0, pc, frame, 0)
  }
  let moved = unsafe arityMoveFrame(frame, slots)
  let mcb = unsafe moved.codeBlockView
  let d = unsafe prologueProfileAndRegisters(moved, mcb, skip: pc)
  become d.table[d.pb.rawOpcode(at: 0)](d.md, d.pb, d.numberTag, NotCellMask.constant, 0, moved, d.table, mcb, d.ucb, d.bounds)
}

@_silgen_name("swift_llint_arity_check_slow")
@convention(preserve: "x19-x24,d8-d15")
@inline(never)
func llintArityCheckSlow(_ md: MetadataTable?, _ pb: BytecodePtr?, _ x27: UInt64, _ x28: UInt64,
    _ pc: UInt, _ cfr: CallFrame?, _ x24: UInt) {
#if LLINT_PROBE_ARITY_CHECK_SLOW
  LLIntRegs.trap()
#endif
  guard let frame = cfr else { LLIntRegs.trap() }
  let cb = unsafe frame.codeBlockView
  let r = llint_slow_path_arityCheck(frame.cPtr, cb.instructions.cPtr(at: 0))
  if r.first != 0 {
    become llintPrologueThrow(nil, nil, 0, 0, 0, frame, r.second)
  }
  become llintArityMove(nil, nil, 0, 0, pc, frame, UInt(UInt32(truncatingIfNeeded: r.second)))
}

@_silgen_name("swift_llint_arity_move")
@convention(preserve: "x19-x24,d8-d15")
@_semantics("experimental.fp_lr_are_data")
@inline(never)
func llintArityMove(_ md: MetadataTable?, _ pb: BytecodePtr?, _ x27: UInt64, _ x28: UInt64,
    _ pc: UInt, _ cfr: CallFrame?, _ slotsToAdd: UInt) {
  guard let frame = cfr else { LLIntRegs.trap() }
  let moved = unsafe arityMoveFrame(frame, slotsToAdd)
  let cb = unsafe moved.codeBlockView
  let d = unsafe prologueProfileAndRegisters(moved, cb, skip: pc)
  become d.table[d.pb.rawOpcode(at: 0)](d.md, d.pb, d.numberTag, NotCellMask.constant, 0, moved, d.table, cb, d.ucb, d.bounds)
}

@_silgen_name("swift_llint_llint_function_for_call_arity_check")
@convention(preserve: "x19-x24,d8-d15")
@inline(never)
func llintFunctionForCallArityCheckTableSlot(_ a25: MetadataTable?, _ a26: BytecodePtr?, _ a27: UInt64, _ a28: UInt64) {
  become llintFunctionForCallArityCheck(a25, a26, a27, a28)
}

@_silgen_name("swift_llint_llint_function_for_construct_arity_check")
@convention(preserve: "x19-x24,d8-d15")
@inline(never)
func llintFunctionForConstructArityCheckTableSlot(_ a25: MetadataTable?, _ a26: BytecodePtr?, _ a27: UInt64, _ a28: UInt64) {
  become llintFunctionForConstructArityCheck(a25, a26, a27, a28)
}

@_silgen_name("swift_llint_entry_js_trampoline_llint_function_for_call_arity_check_untag") func p16cTrap0() { LLIntRegs.trap() }
@_silgen_name("swift_llint_js_trampoline_llint_function_for_call_arity_check_untag") func arityGateTrap1() { LLIntRegs.trap() }
@_silgen_name("swift_llint_entry_js_trampoline_llint_function_for_call_arity_check_tag") func arityGateTrap2() { LLIntRegs.trap() }
@_silgen_name("swift_llint_js_trampoline_llint_function_for_call_arity_check_tag") func arityGateTrap3() { LLIntRegs.trap() }
@_silgen_name("swift_llint_entry_js_trampoline_llint_function_for_construct_arity_check_untag") func arityGateTrap4() { LLIntRegs.trap() }
@_silgen_name("swift_llint_js_trampoline_llint_function_for_construct_arity_check_untag") func arityGateTrap5() { LLIntRegs.trap() }
@_silgen_name("swift_llint_entry_js_trampoline_llint_function_for_construct_arity_check_tag") func arityGateTrap6() { LLIntRegs.trap() }
@_silgen_name("swift_llint_js_trampoline_llint_function_for_construct_arity_check_tag") func arityGateTrap7() { LLIntRegs.trap() }

// ---------------------------------------------------------------------------
// the program, module-program and eval prologues.

let prologueNoProfileFlag: UInt = 4

@_silgen_name("swift_llint_entry_llint_program_prologue")
@convention(preserve: "x19-x24,d8-d15")
@_semantics("experimental.fp_lr_are_data")
@inline(never)
func llintProgramPrologue(_ a25: MetadataTable?, _ a26: BytecodePtr?, _ a27: UInt64, _ a28: UInt64) {
  let cfrBits = LLIntRegs.sp() &- 16
  let callerFP = LLIntRegs.fp()
  let callerLR = LLIntRegs.lr()
  unsafe LLIntRegs.setSP(cfrBits &- UInt(bitPattern: LLINT_CALLEE_SAVE_SLOTS &* 8))
  let cfr = unsafe CallFrame(atAddress: cfrBits)
  unsafe cfr.writeFrameRecord(fp: callerFP, lr: callerLR)
  unsafe LLIntRegs.setFP(cfrBits)
  let cb = unsafe cfr.codeBlockView
  let ucb = cb.unlinked
  let counter = ucb.bumpExecuteCounterUnchecked(5)
  if _slowPath(counter >= 0) {
    become llintPrologueEntryOSRProgram(a25, a26, a27, a28, cfrBits)
  }
  cfr.storeCalleeSaves(a25, a26, a27, a28)
  let newSP = prologueFrameBottom(cfr, cb)
  if _slowPath(prologueStackLimit(cb) > newSP) {
    become llintPrologueStackCheck(nil, nil, 0, 0, prologueNoProfileFlag, cfr, newSP)
  }
  unsafe LLIntFrameOps.zeroStackDown(to: newSP)
  let d = unsafe prologueRegisters(cb, unlinked: ucb)
  become d.table[d.pb.rawOpcode(at: 0)](d.md, d.pb, d.numberTag, NotCellMask.constant, 0, cfr, d.table, cb, d.ucb, d.bounds)
}

@_silgen_name("swift_llint_entry_llint_module_program_prologue")
@convention(preserve: "x19-x24,d8-d15")
@inline(never)
func llintModuleProgramPrologue(_ a25: MetadataTable?, _ a26: BytecodePtr?, _ a27: UInt64, _ a28: UInt64) {
#if LLINT_PROBE_MODULE_AND_EVAL_PROLOGUES
  LLIntRegs.trap()
#endif
  become llintProgramPrologue(a25, a26, a27, a28)
}

@_silgen_name("swift_llint_entry_llint_eval_prologue")
@convention(preserve: "x19-x24,d8-d15")
@inline(never)
func llintEvalPrologue(_ a25: MetadataTable?, _ a26: BytecodePtr?, _ a27: UInt64, _ a28: UInt64) {
#if LLINT_PROBE_MODULE_AND_EVAL_PROLOGUES
  LLIntRegs.trap()
#endif
  become llintProgramPrologue(a25, a26, a27, a28)
}

@_silgen_name("swift_llint_prologue_entry_osr_program")
@convention(preserve: "x19-x24,d8-d15")
@inline(never)
func llintPrologueEntryOSRProgram(_ a25: MetadataTable?, _ a26: BytecodePtr?, _ a27: UInt64, _ a28: UInt64, _ cfrBits: UInt) {
  let r = llint_entry_osr(llintCPointer(cfrBits), llintCPointer(0))
  if r.first != 0 {
    become llintPrologueEnterJIT(a25, a26, a27, a28, r.first)
  }
  become llintPrologueSaveAndCheck(a25, a26, a27, a28, prologueNoProfileFlag)
}

@_silgen_name("swift_llint_llint_program_prologue")
@convention(preserve: "x19-x24,d8-d15")
@inline(never)
func llintProgramPrologueTableSlot(_ a25: MetadataTable?, _ a26: BytecodePtr?, _ a27: UInt64, _ a28: UInt64) {
  become llintProgramPrologue(a25, a26, a27, a28)
}

@_silgen_name("swift_llint_llint_module_program_prologue")
@convention(preserve: "x19-x24,d8-d15")
@inline(never)
func llintModuleProgramPrologueTableSlot(_ a25: MetadataTable?, _ a26: BytecodePtr?, _ a27: UInt64, _ a28: UInt64) {
  become llintModuleProgramPrologue(a25, a26, a27, a28)
}

@_silgen_name("swift_llint_llint_eval_prologue")
@convention(preserve: "x19-x24,d8-d15")
@inline(never)
func llintEvalPrologueTableSlot(_ a25: MetadataTable?, _ a26: BytecodePtr?, _ a27: UInt64, _ a28: UInt64) {
  become llintEvalPrologue(a25, a26, a27, a28)
}
