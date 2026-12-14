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

// Calls: virtual, polymorphic, native and internal-function trampolines, call tails, varargs calls,
// op_tail_call's frame tails, the default call trampoline and the call primitive itself.

// ---------------------------------------------------------------------------
// the virtual and polymorphic call trampolines.

@inline(always)
func trampolineNegativeControl(_ k: Int) {
#if LLINT_PROBE_CALL_TRAMPOLINE_1
  if k == 1 { LLIntRegs.trap() }
#elseif LLINT_PROBE_CALL_TRAMPOLINE_2
  if k == 2 { LLIntRegs.trap() }
#elseif LLINT_PROBE_CALL_TRAMPOLINE_3
  if k == 3 { LLIntRegs.trap() }
#elseif LLINT_PROBE_CALL_TRAMPOLINE_4
  if k == 4 { LLIntRegs.trap() }
#elseif LLINT_PROBE_CALL_TRAMPOLINE_5
  if k == 5 { LLIntRegs.trap() }
#elseif LLINT_PROBE_CALL_TRAMPOLINE_6
  if k == 6 { LLIntRegs.trap() }
#elseif LLINT_PROBE_CALL_TRAMPOLINE_7
  if k == 7 { LLIntRegs.trap() }
#elseif LLINT_PROBE_CALL_TRAMPOLINE_8
  if k == 8 { LLIntRegs.trap() }
#endif
}

@inline(always)
func trampolineCalleeFrame() -> UInt { LLIntRegs.sp() &- 16 }

@_silgen_name("swift_llint_entry_llint_virtual_call_trampoline")
@convention(preserve: "x19-x24,d8-d15")
@_semantics("experimental.fp_lr_are_data")
@inline(never)
func llintVirtualCallTrampoline(_ a25: MetadataTable?, _ a26: BytecodePtr?, _ a27: UInt64, _ a28: UInt64,
    _ callee: UInt64, _ x1: UInt, _ cli: UInt) {
  guard let t = unsafe LLIntFrameOps.virtualLookup(callee,
      codeOffset: LLINT_EXECUTABLE_JIT_CODE_FOR_CALL_ARITY,
      codeBlockOffset: LLINT_FUNCTION_EXECUTABLE_CODE_BLOCK_FOR_CALL) else {
    become llintLinkSlow(a25, a26, a27, a28, trampolineCalleeFrame(), 0, cli)
  }
  if t.isInternal {
    trampolineNegativeControl(3)
    become llintInternalFunctionCallTrampoline(a25, a26, a27, a28)
  }
  trampolineNegativeControl(1)
  unsafe LLIntFrameOps.storeCodeBlockAtSP(t.codeBlock)
  let jump = unsafe llintAsTrampolineTarget(t.code)
  become jump(a25, a26, a27, a28, t.codeBlock, t.code)
}

@_silgen_name("swift_llint_entry_llint_virtual_construct_trampoline")
@convention(preserve: "x19-x24,d8-d15")
@_semantics("experimental.fp_lr_are_data")
@inline(never)
func llintVirtualConstructTrampoline(_ a25: MetadataTable?, _ a26: BytecodePtr?, _ a27: UInt64, _ a28: UInt64,
    _ callee: UInt64, _ x1: UInt, _ cli: UInt) {
  guard let t = unsafe LLIntFrameOps.virtualLookup(callee,
      codeOffset: LLINT_EXECUTABLE_JIT_CODE_FOR_CONSTRUCT_ARITY,
      codeBlockOffset: LLINT_FUNCTION_EXECUTABLE_CODE_BLOCK_FOR_CONSTRUCT) else {
    become llintLinkSlow(a25, a26, a27, a28, trampolineCalleeFrame(), 0, cli)
  }
  if t.isInternal {
    trampolineNegativeControl(3)
    become llintInternalFunctionConstructTrampoline(a25, a26, a27, a28)
  }
  trampolineNegativeControl(2)
  unsafe LLIntFrameOps.storeCodeBlockAtSP(t.codeBlock)
  let jump = unsafe llintAsTrampolineTarget(t.code)
  become jump(a25, a26, a27, a28, t.codeBlock, t.code)
}

@_silgen_name("swift_llint_entry_llint_virtual_tail_call_trampoline")
@convention(preserve: "x19-x24,d8-d15")
@inline(never)
func llintVirtualTailCallTrampoline(_ a25: MetadataTable?, _ a26: BytecodePtr?, _ a27: UInt64, _ a28: UInt64,
    _ callee: UInt64, _ x1: UInt, _ cli: UInt) {
  trampolineNegativeControl(8)
  become llintVirtualCallTrampoline(a25, a26, a27, a28, callee, x1, cli)
}

@_silgen_name("swift_llint_entry_llint_polymorphic_normal_call_trampoline")
@convention(preserve: "x19-x24,d8-d15")
@_semantics("experimental.fp_lr_are_data")
@inline(never)
func llintPolymorphicNormalCallTrampoline(_ a25: MetadataTable?, _ a26: BytecodePtr?, _ a27: UInt64, _ a28: UInt64,
    _ callee: UInt64, _ x1: UInt, _ cli: UInt) {
  guard let t = unsafe LLIntFrameOps.polymorphicLookup(cli: cli, key: UInt(callee)) else {
    become llintLinkSlow(a25, a26, a27, a28, trampolineCalleeFrame(), 1, cli)
  }
  trampolineNegativeControl(4)
  unsafe LLIntFrameOps.storeCodeBlockAtSP(t.codeBlock)
  let jump = unsafe llintAsTrampolineTarget(t.code)
  become jump(a25, a26, a27, a28, t.codeBlock, t.code)
}

@_silgen_name("swift_llint_entry_llint_polymorphic_closure_call_trampoline")
@convention(preserve: "x19-x24,d8-d15")
@_semantics("experimental.fp_lr_are_data")
@inline(never)
func llintPolymorphicClosureCallTrampoline(_ a25: MetadataTable?, _ a26: BytecodePtr?, _ a27: UInt64, _ a28: UInt64,
    _ callee: UInt64, _ x1: UInt, _ cli: UInt) {
  if unsafe callee & LLINT_JSVALUE_NOT_CELL_MASK != 0 || JSCellView(cell: callee).jsType != LLINT_JSTYPE_JS_FUNCTION {
    become llintLinkSlow(a25, a26, a27, a28, trampolineCalleeFrame(), 1, cli)
  }
  let exec = unsafe LLIntFrameOps.executableAddress(ofFunction: callee)
  guard let t = unsafe LLIntFrameOps.polymorphicLookup(cli: cli, key: exec) else {
    become llintLinkSlow(a25, a26, a27, a28, trampolineCalleeFrame(), 1, cli)
  }
  trampolineNegativeControl(5)
  unsafe LLIntFrameOps.storeCodeBlockAtSP(t.codeBlock)
  let jump = unsafe llintAsTrampolineTarget(t.code)
  become jump(a25, a26, a27, a28, t.codeBlock, t.code)
}

@_silgen_name("swift_llint_link_slow")
@convention(preserve: "x19-x24,d8-d15")
@inline(never)
func llintLinkSlow(_ a25: MetadataTable?, _ a26: BytecodePtr?, _ a27: UInt64, _ a28: UInt64,
    _ calleeFrame: UInt, _ which: UInt, _ cli: UInt) {
  if _slowPath(LLIntRegs.fp() != calleeFrame) { LLIntRegs.trap() }
  trampolineNegativeControl(6)
  let framePtr = llintCPointer(calleeFrame)
  let infoPtr = llintCPointer(cli)
  let r = which == 0 ? llint_virtual_call(framePtr, infoPtr) : which == 1 ? llint_polymorphic_call(framePtr, infoPtr)
      : llint_default_call(framePtr, infoPtr)
  if r.second != 0 {
    trampolineNegativeControl(7)
    become llintLinkThrow(a25, a26, a27, a28, calleeFrame, 0, 0)
  }
  let code = r.first
  let jump = unsafe llintAsTrampolineTarget(code)
  become jump(a25, a26, a27, a28, 0, code)
}

@_silgen_name("swift_llint_link_throw")
@convention(preserve: "x19-x24,d8-d15")
@_semantics("experimental.fp_lr_are_data")
@inline(never)
func llintLinkThrow(_ a25: MetadataTable?, _ a26: BytecodePtr?, _ a27: UInt64, _ a28: UInt64,
    _ calleeFrame: UInt, _ x1: UInt, _ x2: UInt) {
  unsafe LLIntRegs.setSP(calleeFrame)
  unsafe CallFrame(atAddress: calleeFrame).writeFrameRecord(fp: LLIntRegs.fp(), lr: LLIntRegs.lr())
  unsafe LLIntRegs.setFP(calleeFrame)
  become llintThrowFromSlowPathTrampoline(a25, a26, a27, a28, 0, 0, 0, 0, 0)
}

@_silgen_name("swift_llint_llint_virtual_call_trampoline") @convention(preserve: "x19-x24,d8-d15") @inline(never)
func llintVirtualCallTrampolineSlot(_ a25: MetadataTable?, _ a26: BytecodePtr?, _ a27: UInt64, _ a28: UInt64,
    _ callee: UInt64, _ x1: UInt, _ cli: UInt) {
  become llintVirtualCallTrampoline(a25, a26, a27, a28, callee, x1, cli)
}
@_silgen_name("swift_llint_llint_virtual_construct_trampoline") @convention(preserve: "x19-x24,d8-d15") @inline(never)
func llintVirtualConstructTrampolineSlot(_ a25: MetadataTable?, _ a26: BytecodePtr?, _ a27: UInt64, _ a28: UInt64,
    _ callee: UInt64, _ x1: UInt, _ cli: UInt) {
  become llintVirtualConstructTrampoline(a25, a26, a27, a28, callee, x1, cli)
}
@_silgen_name("swift_llint_llint_virtual_tail_call_trampoline") @convention(preserve: "x19-x24,d8-d15") @inline(never)
func llintVirtualTailCallTrampolineSlot(_ a25: MetadataTable?, _ a26: BytecodePtr?, _ a27: UInt64, _ a28: UInt64,
    _ callee: UInt64, _ x1: UInt, _ cli: UInt) {
  become llintVirtualCallTrampoline(a25, a26, a27, a28, callee, x1, cli)
}
@_silgen_name("swift_llint_llint_polymorphic_normal_call_trampoline") @convention(preserve: "x19-x24,d8-d15") @inline(never)
func llintPolymorphicNormalCallTrampolineSlot(_ a25: MetadataTable?, _ a26: BytecodePtr?, _ a27: UInt64, _ a28: UInt64,
    _ callee: UInt64, _ x1: UInt, _ cli: UInt) {
  become llintPolymorphicNormalCallTrampoline(a25, a26, a27, a28, callee, x1, cli)
}
@_silgen_name("swift_llint_llint_polymorphic_closure_call_trampoline") @convention(preserve: "x19-x24,d8-d15") @inline(never)
func llintPolymorphicClosureCallTrampolineSlot(_ a25: MetadataTable?, _ a26: BytecodePtr?, _ a27: UInt64, _ a28: UInt64,
    _ callee: UInt64, _ x1: UInt, _ cli: UInt) {
  become llintPolymorphicClosureCallTrampoline(a25, a26, a27, a28, callee, x1, cli)
}

// ---------------------------------------------------------------------------
// the native and internal-function call trampolines.

@_silgen_name("swift_llint_entry_llint_native_call_trampoline")
@convention(preserve: "x19-x24,d8-d15")
@inline(never)
func llintNativeCallTrampoline(_ a25: MetadataTable?, _ a26: BytecodePtr?, _ a27: UInt64, _ a28: UInt64) {
  let r = unsafe LLIntFrameOps.invokeHostFunction(isInternal: false, functionOffset: LLINT_NATIVE_EXECUTABLE_FUNCTION)
  if _slowPath(r.threw) { become llintHostThrow(a25, a26, a27, a28, r.cfr) }
  become llintRetStub(a25, a26, a27, a28, UInt(r.result))
}

@_silgen_name("swift_llint_entry_llint_native_construct_trampoline")
@convention(preserve: "x19-x24,d8-d15")
@inline(never)
func llintNativeConstructTrampoline(_ a25: MetadataTable?, _ a26: BytecodePtr?, _ a27: UInt64, _ a28: UInt64) {
  let r = unsafe LLIntFrameOps.invokeHostFunction(isInternal: false, functionOffset: LLINT_NATIVE_EXECUTABLE_CONSTRUCTOR)
  if _slowPath(r.threw) { become llintHostThrow(a25, a26, a27, a28, r.cfr) }
  become llintRetStub(a25, a26, a27, a28, UInt(r.result))
}

@_silgen_name("swift_llint_entry_llint_internal_function_call_trampoline")
@convention(preserve: "x19-x24,d8-d15")
@inline(never)
func llintInternalFunctionCallTrampoline(_ a25: MetadataTable?, _ a26: BytecodePtr?, _ a27: UInt64, _ a28: UInt64) {
  let r = unsafe LLIntFrameOps.invokeHostFunction(isInternal: true, functionOffset: LLINT_INTERNAL_FUNCTION_FOR_CALL)
  if _slowPath(r.threw) { become llintHostThrow(a25, a26, a27, a28, r.cfr) }
  become llintRetStub(a25, a26, a27, a28, UInt(r.result))
}

@_silgen_name("swift_llint_entry_llint_internal_function_construct_trampoline")
@convention(preserve: "x19-x24,d8-d15")
@inline(never)
func llintInternalFunctionConstructTrampoline(_ a25: MetadataTable?, _ a26: BytecodePtr?, _ a27: UInt64, _ a28: UInt64) {
  let r = unsafe LLIntFrameOps.invokeHostFunction(isInternal: true, functionOffset: LLINT_INTERNAL_FUNCTION_FOR_CONSTRUCT)
  if _slowPath(r.threw) { become llintHostThrow(a25, a26, a27, a28, r.cfr) }
  become llintRetStub(a25, a26, a27, a28, UInt(r.result))
}

@_silgen_name("swift_llint_host_throw")
@convention(preserve: "x19-x24,d8-d15")
@_semantics("experimental.fp_lr_are_data")
@inline(never)
func llintHostThrow(_ a25: MetadataTable?, _ a26: BytecodePtr?, _ a27: UInt64, _ a28: UInt64, _ cfrBits: UInt) {
  unsafe LLIntRegs.setSP(cfrBits)
  unsafe LLIntRegs.setFP(cfrBits)
  become llintThrowFromSlowPathTrampoline(a25, a26, a27, a28, 0, 0, 0, 0, 0)
}

@_silgen_name("swift_llint_llint_native_call_trampoline") @convention(preserve: "x19-x24,d8-d15") @inline(never)
func llintNativeCallTrampolineSlot(_ a25: MetadataTable?, _ a26: BytecodePtr?, _ a27: UInt64, _ a28: UInt64) {
  become llintNativeCallTrampoline(a25, a26, a27, a28)
}
@_silgen_name("swift_llint_llint_native_construct_trampoline") @convention(preserve: "x19-x24,d8-d15") @inline(never)
func llintNativeConstructTrampolineSlot(_ a25: MetadataTable?, _ a26: BytecodePtr?, _ a27: UInt64, _ a28: UInt64) {
  become llintNativeConstructTrampoline(a25, a26, a27, a28)
}
@_silgen_name("swift_llint_llint_internal_function_call_trampoline") @convention(preserve: "x19-x24,d8-d15") @inline(never)
func llintInternalFunctionCallTrampolineSlot(_ a25: MetadataTable?, _ a26: BytecodePtr?, _ a27: UInt64, _ a28: UInt64) {
  become llintInternalFunctionCallTrampoline(a25, a26, a27, a28)
}
@_silgen_name("swift_llint_llint_internal_function_construct_trampoline") @convention(preserve: "x19-x24,d8-d15") @inline(never)
func llintInternalFunctionConstructTrampolineSlot(_ a25: MetadataTable?, _ a26: BytecodePtr?, _ a27: UInt64, _ a28: UInt64) {
  become llintInternalFunctionConstructTrampoline(a25, a26, a27, a28)
}

// ---------------------------------------------------------------------------
// the call tails.

@unsafe @inline(always)
func callTailMonomorphicTarget(_ calleeFrame: UInt) -> (callee: UInt, codeBlock: UInt) {
  let cf = unsafe CallFrame(atAddress: calleeFrame)
  let callee = UInt(cf.calleeValue)
#if LLINT_PROBE_CALL_TAIL
  if callee != 1 { LLIntRegs.trap() }
#endif
  let r = (callee, cf.codeBlockAddress)
  unsafe LLIntRegs.setSP(calleeFrame &+ 16)
  return r
}

@unsafe @inline(always)
func callTailLinkInfoTarget(_ calleeFrame: UInt, _ callLinkInfo: UInt) -> (callee: UInt, linked: UInt) {
  let cf = unsafe CallFrame(atAddress: calleeFrame)
  let r = unsafe (UInt(cf.calleeValue), LLIntFrameOps.callLinkInfoCallee(callLinkInfo))
  unsafe LLIntRegs.setSP(calleeFrame &+ 16)
  return r
}

// ---------------------------------------------------------------------------
// the varargs calls.

@inline(always)
func varargsSlowCall(_ f: VarargsSlowPath, _ pc: UInt, _ cfr: CallFrame, _ pb: BytecodePtr,
              signalOnZero: Bool) -> (threw: Bool, pc: UInt, sp: UInt) {
#if LLINT_PROBE_VARARGS_CALL
  if pc == 0x7fff_ffff { LLIntRegs.trap() }
  if !signalOnZero && UInt64(cfr.argumentCountU32) != 0x7fff_ffff_ffff { LLIntRegs.trap() }
#endif
  let r = f(cfr.cPtr, pb.cPtr(at: pc))
  let r1 = r.second
  if _slowPath(r1 == ~0 || (signalOnZero && r1 == 0)) { return (true, pc, 0) }
  let next = pb.offset(of: r.first)
  if !signalOnZero {
    if unsafe _slowPath(cfr.codeBlockView.vm.hasException) { return (true, next, 0) }
  }
  return (false, next, r1)
}

@unsafe @inline(always)
func varargsSetFrame(_ pc: UInt, _ cfr: CallFrame, _ newSP: UInt) {
  unsafe LLIntRegs.setSP(newSP)
  cfr.storeCallSiteIndex(pc)
}

@unsafe @inline(always)
func varargsCalleeSP(_ sp: UInt) -> UInt {
  unsafe LLIntRegs.setSP(sp)
  return sp &- 16
}

// ---------------------------------------------------------------------------
// op_tail_call's two frame tails.

@inline(always)
func tailCallSavedRegisters(_ cfr: CallFrame) -> SavedRegs {
  unsafe cfr.loadSavedRegisters()
}

@unsafe @inline(always)
func tailCallLeaveFrame(_ callerFrame: TailPtr, _ returnPC: TailPtr, _ sp: UInt) {
  unsafe LLIntRegs.setLR(returnPC.bits)
  unsafe LLIntRegs.setFP(callerFrame.bits)
  unsafe LLIntRegs.setSP(sp)
}

@unsafe @inline(always)
func tailCallCopyDown(_ src: CallFrame, _ end: CallFrame, _ sp: UInt) {
  unsafe LLIntFrameOps.copyDownWords(src: src, end: end, dstSP: sp)
}

// ---------------------------------------------------------------------------
// the counting build's no-op installer.

#if !LLINT_COUNT
@_cdecl("swift_llint_count_install")
func llintCountInstallNone(_ narrow: UInt, _ wide16: UInt, _ wide32: UInt, _ numBytecodes: UInt32,
                           _ wide16ID: UInt32, _ wide32ID: UInt32, _ swiftOn: Int32) {}
#endif

// ---------------------------------------------------------------------------
// llint_default_call_trampoline.

@_silgen_name("swift_llint_entry_llint_default_call_trampoline")
@convention(preserve: "x19-x24,d8-d15")
@_semantics("experimental.fp_lr_are_data")
@inline(never)
func llintDefaultCallTrampoline(_ a25: MetadataTable?, _ a26: BytecodePtr?, _ a27: UInt64, _ a28: UInt64,
    _ callee: UInt64, _ x1: UInt, _ cli: UInt) {
#if LLINT_PROBE_DEFAULT_CALL_TRAMPOLINE
  if x1 != 0x7fff_ffff { LLIntRegs.trap() }
#endif
  become llintLinkSlow(a25, a26, a27, a28, trampolineCalleeFrame(), 2, cli)
}

@_silgen_name("swift_llint_llint_default_call_trampoline") @convention(preserve: "x19-x24,d8-d15") @inline(never)
func llintDefaultCallTrampolineSlot(_ a25: MetadataTable?, _ a26: BytecodePtr?, _ a27: UInt64, _ a28: UInt64,
    _ callee: UInt64, _ x1: UInt, _ cli: UInt) {
  become llintDefaultCallTrampoline(a25, a26, a27, a28, callee, x1, cli)
}

// ---------------------------------------------------------------------------
// the call itself (LLIntRegs.callReturningTo).

@unsafe @inline(always)
func makeCall(_ destination: UInt, _ resume: RetentryFn, _ a25: MetadataTable, _ a26: BytecodePtr,
              _ a27: UInt64, _ a28: NotCellMask, _ x0: UInt, _ x1: UInt, _ x2: UInt) -> Never {
  unsafe LLIntRegs.callReturningTo(destination, resume, a25, a26, a27, a28, x0, x1, x2)
}
