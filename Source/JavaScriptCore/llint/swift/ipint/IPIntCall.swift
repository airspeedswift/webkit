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

// IPInt handlers that call C++ (the asm's operationCall). The C call clobbers x9..x12, where IPInt keeps state
// across handlers (x9 = ws0 = the IPIntCallee on ARM64), so the call piece saves x9 and restores it via IPIntRegs.
// Two pieces per handler: an ordinary function for the C call (its frame sits below the value stack, which is the
// machine stack), and a frameless one that pushes the result and dispatches (it moves sp).

// ref.func: RefFuncMetadata { index: UInt32 at +0, instructionLength: UInt8 at +4 }, 5 bytes.
@_silgen_name("swift_ipint_ref_func")
@convention(preserve: "x19")
@inline(never)
func ipintRefFunc(_ a: UInt, _ b: UInt, _ mb: IPIntMemoryBase, _ bc: IPIntBoundsCheckingSize, _ c: UInt, _ mc: UInt, _ pc: IPIntPC,
                  _ d: UInt, _ e: UInt) {
  become ipintRefFuncCall(a, b, mb, bc, c, mc, pc, d, e, IPIntRegs.instance())
}

@_silgen_name("swift_ipint_ref_func_call")
@convention(preserve: "x19")
@inline(never)
func ipintRefFuncCall(_ a: UInt, _ b: UInt, _ mb: IPIntMemoryBase, _ bc: IPIntBoundsCheckingSize, _ c: UInt, _ mc: UInt, _ pc: IPIntPC,
                      _ d: UInt, _ e: UInt, _ instance: UInt) {
  let saved = IPIntRegs.readCallee()
  let r = unsafe ipint_extern_ref_func(ipintCPointer(instance), IPIntMetadata(mc).u32(0))
  unsafe IPIntRegs.writeCallee(saved)
#if IPINT_CALL_NEG
  become ipintPushResultAdvance(a, b, mb, bc, c, mc, pc, d, e, UInt(LLINT_JSVALUE_NULL))
#else
  become ipintPushResultAdvance(a, b, mb, bc, c, mc, pc, d, e, r.first)
#endif
}

@_silgen_name("swift_ipint_push_result_advance5")
@convention(preserve: "x19")
@inline(never)
func ipintPushResultAdvance(_ a: UInt, _ b: UInt, _ mb: IPIntMemoryBase, _ bc: IPIntBoundsCheckingSize, _ c: UInt, _ mc: UInt, _ pc: IPIntPC,
                            _ d: UInt, _ e: UInt, _ result: UInt) {
  IPIntStack.pushInt(UInt64(result))
  let next = unsafe pc + Int(IPIntMetadata(mc).u8(IPINT_REF_FUNC_METADATA_LENGTH))
  become ipintSlot(next)(a, b, mb, bc, c, mc &+ UInt(bitPattern: IPINT_REF_FUNC_METADATA_SIZE), next, d, e)
}

@inline(always) func ipintSaveCallSiteIndex(_ pc: IPIntPC) { IPIntFrame.saveCallSiteIndex(pc) }

@_silgen_name("swift_ipint_call_throw")
@convention(preserve: "x19")
@inline(never)
func ipintCallThrow(_ a: UInt, _ b: UInt, _ mb: IPIntMemoryBase, _ bc: IPIntBoundsCheckingSize, _ c: UInt, _ mc: UInt, _ pc: IPIntPC,
                    _ d: UInt, _ e: UInt, _ code: UInt) {
#if IPINT_THROW_NEG
  if code != 0x7fff_ffff { IPIntRegs.trap() }
#endif
  let x9 = UInt64(IPIntRegs.readCallee())
  IPIntStack.pushV128(SIMD2<UInt64>(UInt64(pc.address), UInt64(mc)))
  IPIntStack.pushV128(SIMD2<UInt64>(x9, x9))
  become ipintOperationCallException(a, b, mb.raw, bc.raw, c, mc, pc, d, e, code)
}

@inline(always)
func ipintPop64() -> UInt64 {
  let st = IPIntStack()
  let v = st.u64(0)
  unsafe st.drop(1)
  return v
}

// table.get: TableAccessMetadata { index: UInt32 at +0, instructionLength at +4 }, 5 bytes.
@_silgen_name("swift_ipint_table_get")
@convention(preserve: "x19")
@inline(never)
func ipintTableGet(_ a: UInt, _ b: UInt, _ mb: IPIntMemoryBase, _ bc: IPIntBoundsCheckingSize, _ c: UInt, _ mc: UInt, _ pc: IPIntPC,
                   _ d: UInt, _ e: UInt) {
  let element = ipintPop64()
  ipintSaveCallSiteIndex(pc)
  become ipintTableGetCall(a, b, mb, bc, c, mc, pc, d, e, IPIntRegs.instance(), UInt(element))
}

@_silgen_name("swift_ipint_table_get_call")
@convention(preserve: "x19")
@inline(never)
func ipintTableGetCall(_ a: UInt, _ b: UInt, _ mb: IPIntMemoryBase, _ bc: IPIntBoundsCheckingSize, _ c: UInt, _ mc: UInt, _ pc: IPIntPC,
                       _ d: UInt, _ e: UInt, _ instance: UInt, _ element: UInt) {
  let saved = IPIntRegs.readCallee()
  let r = unsafe ipint_extern_table_get(ipintCPointer(instance), IPIntMetadata(mc).u32(0), UInt64(element))
  unsafe IPIntRegs.writeCallee(saved)
  if _slowPath(r.second == 1) {
    become ipintCallThrow(a, b, mb, bc, c, mc, pc, d, e, r.first)
  }
#if IPINT_CALL_NEG
  become ipintPushResultAdvance(a, b, mb, bc, c, mc, pc, d, e, UInt(LLINT_JSVALUE_NULL))
#else
  become ipintPushResultAdvance(a, b, mb, bc, c, mc, pc, d, e, r.first)
#endif
}

// table.set: pops the value, then the element index.
@_silgen_name("swift_ipint_table_set")
@convention(preserve: "x19")
@inline(never)
func ipintTableSet(_ a: UInt, _ b: UInt, _ mb: IPIntMemoryBase, _ bc: IPIntBoundsCheckingSize, _ c: UInt, _ mc: UInt, _ pc: IPIntPC,
                   _ d: UInt, _ e: UInt) {
  let value = ipintPop64()
  let element = ipintPop64()
  ipintSaveCallSiteIndex(pc)
  become ipintTableSetCall(a, b, mb, bc, c, mc, pc, d, e, IPIntRegs.instance(), UInt(element), UInt(value))
}

@_silgen_name("swift_ipint_table_set_call")
@convention(preserve: "x19")
@inline(never)
func ipintTableSetCall(_ a: UInt, _ b: UInt, _ mb: IPIntMemoryBase, _ bc: IPIntBoundsCheckingSize, _ c: UInt, _ mc: UInt, _ pc: IPIntPC,
                       _ d: UInt, _ e: UInt, _ instance: UInt, _ element: UInt, _ value: UInt) {
  let saved = IPIntRegs.readCallee()
  let table = unsafe IPIntMetadata(mc).u32(0)
#if IPINT_CALL_NEG
  let v = LLINT_JSVALUE_NULL
#else
  let v = UInt64(value)
#endif
  let r = ipint_extern_table_set(ipintCPointer(instance), table, UInt64(element), v)
  unsafe IPIntRegs.writeCallee(saved)
  if _slowPath(r.second == 1) {
    become ipintCallThrow(a, b, mb, bc, c, mc, pc, d, e, r.first)
  }
  become ipintAdvance5(a, b, mb, bc, c, mc, pc, d, e)
}

@_silgen_name("swift_ipint_advance5")
@convention(preserve: "x19")
@inline(never)
func ipintAdvance5(_ a: UInt, _ b: UInt, _ mb: IPIntMemoryBase, _ bc: IPIntBoundsCheckingSize, _ c: UInt, _ mc: UInt, _ pc: IPIntPC,
                   _ d: UInt, _ e: UInt) {
  let next = unsafe pc + Int(IPIntMetadata(mc).u8(IPINT_TABLE_ACCESS_METADATA_LENGTH))
  become ipintSlot(next)(a, b, mb, bc, c, mc &+ UInt(bitPattern: IPINT_TABLE_ACCESS_METADATA_SIZE), next, d, e)
}

@_silgen_name("swift_ipint_unreachable")
@convention(preserve: "x19")
@inline(never)
func ipintUnreachable(_ a: UInt, _ b: UInt, _ mb: IPIntMemoryBase, _ bc: IPIntBoundsCheckingSize, _ c: UInt, _ mc: UInt, _ pc: IPIntPC,
                      _ d: UInt, _ e: UInt) {
#if IPINT_CALL_NEG
  let code: UInt32 = IPINT_EXC_UNREACHABLE &+ 1
#else
  let code: UInt32 = IPINT_EXC_UNREACHABLE
#endif
  IPIntFrame.setExceptionCode(code)
  become ipintCheckDebuggerHookAndThrowTrap(a, b, mb, bc, c, mc, pc, d, e)
}

// memory.grow: MemoryGrowMetadata { memoryIndex: UInt8 at +0, instructionLength at +1 }, 2 bytes.
@_silgen_name("swift_ipint_memory_grow")
@convention(preserve: "x19")
@inline(never)
func ipintMemoryGrow(_ a: UInt, _ b: UInt, _ mb: IPIntMemoryBase, _ bc: IPIntBoundsCheckingSize, _ c: UInt, _ mc: UInt, _ pc: IPIntPC,
                     _ d: UInt, _ e: UInt) {
  let delta = ipintPop64()
  become ipintMemoryGrowCall(a, b, mb, bc, c, mc, pc, d, e, IPIntRegs.instance(), UInt(delta))
}

@_silgen_name("swift_ipint_memory_grow_call")
@convention(preserve: "x19")
@inline(never)
func ipintMemoryGrowCall(_ a: UInt, _ b: UInt, _ mb: IPIntMemoryBase, _ bc: IPIntBoundsCheckingSize, _ c: UInt, _ mc: UInt, _ pc: IPIntPC,
                         _ d: UInt, _ e: UInt, _ instance: UInt, _ delta: UInt) {
  let saved = IPIntRegs.readCallee()
  let r = unsafe ipint_extern_memory_grow(ipintCPointer(instance), Int64(bitPattern: UInt64(delta)), IPIntMetadata(mc).u8(0))
  unsafe IPIntRegs.writeCallee(saved)
  become ipintMemoryGrowResult(a, b, mb, bc, c, mc, pc, d, e, r.first, instance)
}

@_silgen_name("swift_ipint_memory_grow_result")
@convention(preserve: "x19")
@inline(never)
func ipintMemoryGrowResult(_ a: UInt, _ b: UInt, _ mb: IPIntMemoryBase, _ bc: IPIntBoundsCheckingSize, _ c: UInt, _ mc: UInt, _ pc: IPIntPC,
                           _ d: UInt, _ e: UInt, _ result: UInt, _ instance: UInt) {
  IPIntStack.pushInt(UInt64(result))
  let m = unsafe IPIntInstance(instance).memory0Registers
#if IPINT_CALL_NEG
  IPIntRegs.trap()
#endif
  let next = unsafe pc + Int(IPIntMetadata(mc).u8(IPINT_MEMORY_GROW_METADATA_LENGTH))
  become ipintSlot(next)(a, b, m.base, m.size, c, mc &+ UInt(bitPattern: IPINT_MEMORY_GROW_METADATA_SIZE), next, d, e)
}

// return and the six call opcodes (the function return, swift_ipint_end_ret, is IPIntReturn.swift; the asm's
// swift_ipint_call_common is declared in IPIntViews.swift).
@_silgen_name("swift_ipint_return")
@convention(preserve: "x19")
@inline(never)
func ipintReturn(_ a: UInt, _ b: UInt, _ mb: IPIntMemoryBase, _ bc: IPIntBoundsCheckingSize, _ c: UInt, _ mc: UInt, _ pc: IPIntPC,
                 _ d: UInt, _ e: UInt) {
#if IPINT_CALLS_NEG
  IPIntFrame.setExceptionCode(21)
  become ipintCheckDebuggerHookAndThrowTrap(a, b, mb, bc, c, mc, pc, d, e)
#endif
  become ipintEndRet(a, b, mb, bc, c, mc, pc, d, e)
}

@_silgen_name("swift_ipint_call_finish")
@convention(preserve: "x19")
@inline(never)
func ipintCallFinish(_ a: UInt, _ b: UInt, _ mb: IPIntMemoryBase, _ bc: IPIntBoundsCheckingSize, _ c: UInt, _ mc: UInt, _ pc: IPIntPC,
                     _ d: UInt, _ e: UInt, _ entry: UInt, _ instance: UInt) {
  unsafe IPIntFrame.popCallTargetToRegisters()
  become ipintCallCommon(a, b, mb, bc, c, mc, pc, d, e, entry, instance)
}

@_silgen_name("swift_ipint_tail_call_finish")
@convention(preserve: "x19")
@inline(never)
func ipintTailCallFinish(_ a: UInt, _ b: UInt, _ mb: IPIntMemoryBase, _ bc: IPIntBoundsCheckingSize, _ c: UInt, _ mc: UInt, _ pc: IPIntPC,
                         _ d: UInt, _ e: UInt, _ entry: UInt, _ instance: UInt, _ callerStackArgSize: UInt) {
  // the callee and function info the prepare call left at sp (IPIntReturn.swift's tail call takes them as arguments)
  let top = IPIntRegs.sp()
  let callee = IPIntStack().u64(0), functionInfo = IPIntStack().laneU64(0, 1)
  unsafe IPIntRegs.setSP(top &+ 16)
  // IPIntReturn.swift: the tail call takes x0..x7 / q0..q7 so the unused ones pass through; it is entered with the
  // first 14 arguments only (a direct `b`), the others as they are.
  let common = ipintTailCallCommonEntry()
  become common(a, b, mb.raw, bc.raw, c, mc, pc.address, d, e, entry, instance, UInt(callee), UInt(functionInfo),
                callerStackArgSize)
}

@_silgen_name("swift_ipint_call_throw_reloading_callee")
@convention(preserve: "x19")
@inline(never)
func ipintCallThrowReloadingCallee(_ a: UInt, _ b: UInt, _ mb: IPIntMemoryBase, _ bc: IPIntBoundsCheckingSize, _ c: UInt, _ mc: UInt,
                                   _ pc: IPIntPC, _ d: UInt, _ e: UInt, _ code: UInt) {
  IPIntFrame.reloadCalleeRegister()
  become ipintCallThrow(a, b, mb, bc, c, mc, pc, d, e, code)
}

@_silgen_name("swift_ipint_call")
@convention(preserve: "x19")
@inline(never)
func ipintCall(_ a: UInt, _ b: UInt, _ mb: IPIntMemoryBase, _ bc: IPIntBoundsCheckingSize, _ c: UInt, _ mc: UInt, _ pc: IPIntPC,
               _ d: UInt, _ e: UInt) {
#if IPINT_CALLS_NEG
  IPIntFrame.setExceptionCode(15)
  become ipintCheckDebuggerHookAndThrowTrap(a, b, mb, bc, c, mc, pc, d, e)
#endif
  ipintSaveCallSiteIndex(pc)
  let slot = IPIntRegs.sp() &- 16
  unsafe IPIntRegs.setSP(slot)
  become ipintCallPrepare(a, b, mb, bc, c, mc, pc, d, e, IPIntRegs.instance(), IPIntRegs.fp(), slot)
}

@_silgen_name("swift_ipint_call_prepare")
@convention(preserve: "x19")
@inline(never)
func ipintCallPrepare(_ a: UInt, _ b: UInt, _ mb: IPIntMemoryBase, _ bc: IPIntBoundsCheckingSize, _ c: UInt, _ mc: UInt, _ pc: IPIntPC,
                      _ d: UInt, _ e: UInt, _ instance: UInt, _ cfr: UInt, _ slot: UInt) {
  let r = ipint_extern_prepare_call(ipintCPointer(instance), ipintCPointer(cfr), ipintCPointer(mc), ipintCPointer(slot))
  let next = unsafe pc + Int(IPIntMetadata(mc).u8(IPINT_CALL_METADATA_LENGTH))
  become ipintCallFinish(a, b, mb, bc, c, mc &+ UInt(bitPattern: IPINT_CALL_METADATA_SIZE), next, d, e, r.first, r.second)
}

@_silgen_name("swift_ipint_call_indirect")
@convention(preserve: "x19")
@inline(never)
func ipintCallIndirect(_ a: UInt, _ b: UInt, _ mb: IPIntMemoryBase, _ bc: IPIntBoundsCheckingSize, _ c: UInt, _ mc: UInt, _ pc: IPIntPC,
                       _ d: UInt, _ e: UInt) {
#if IPINT_CALLS_NEG
  IPIntFrame.setExceptionCode(16)
  become ipintCheckDebuggerHookAndThrowTrap(a, b, mb, bc, c, mc, pc, d, e)
#endif
  ipintSaveCallSiteIndex(pc)
  become ipintCallIndirectPrepare(a, b, mb, bc, c, mc, pc, d, e, IPIntRegs.instance(), IPIntRegs.fp(), IPIntRegs.sp())
}

@_silgen_name("swift_ipint_call_indirect_prepare")
@convention(preserve: "x19")
@inline(never)
func ipintCallIndirectPrepare(_ a: UInt, _ b: UInt, _ mb: IPIntMemoryBase, _ bc: IPIntBoundsCheckingSize, _ c: UInt, _ mc: UInt,
                              _ pc: IPIntPC, _ d: UInt, _ e: UInt, _ instance: UInt, _ cfr: UInt,
                              _ sp: UInt) {
  let r = ipint_extern_prepare_call_indirect(ipintCPointer(instance), ipintCPointer(cfr), ipintCPointer(sp),
                                             ipintCPointer(mc))
  if _slowPath(r.second == 1) {
    become ipintCallThrowReloadingCallee(a, b, mb, bc, c, mc, pc, d, e, r.first)
  }
  let next = unsafe pc + Int(IPIntMetadata(mc).u8(0))
  become ipintCallFinish(a, b, mb, bc, c, mc &+ UInt(bitPattern: IPINT_CALL_INDIRECT_METADATA_SIZE), next, d, e, r.first, r.second)
}

@_silgen_name("swift_ipint_call_ref")
@convention(preserve: "x19")
@inline(never)
func ipintCallRef(_ a: UInt, _ b: UInt, _ mb: IPIntMemoryBase, _ bc: IPIntBoundsCheckingSize, _ c: UInt, _ mc: UInt, _ pc: IPIntPC,
                  _ d: UInt, _ e: UInt) {
#if IPINT_CALLS_NEG
  IPIntFrame.setExceptionCode(17)
  become ipintCheckDebuggerHookAndThrowTrap(a, b, mb, bc, c, mc, pc, d, e)
#endif
  ipintSaveCallSiteIndex(pc)
  become ipintCallRefPrepare(a, b, mb, bc, c, mc, pc, d, e, IPIntRegs.instance(), IPIntRegs.fp(), IPIntRegs.sp())
}

@_silgen_name("swift_ipint_call_ref_prepare")
@convention(preserve: "x19")
@inline(never)
func ipintCallRefPrepare(_ a: UInt, _ b: UInt, _ mb: IPIntMemoryBase, _ bc: IPIntBoundsCheckingSize, _ c: UInt, _ mc: UInt, _ pc: IPIntPC,
                         _ d: UInt, _ e: UInt, _ instance: UInt, _ cfr: UInt, _ sp: UInt) {
  let r = ipint_extern_prepare_call_ref(ipintCPointer(instance), ipintCPointer(cfr), ipintCPointer(mc), ipintCPointer(sp))
  if _slowPath(r.second == 1) {
    become ipintCallThrowReloadingCallee(a, b, mb, bc, c, mc, pc, d, e, r.first)
  }
  let next = unsafe pc + Int(IPIntMetadata(mc).u8(0))
  become ipintCallFinish(a, b, mb, bc, c, mc &+ UInt(bitPattern: IPINT_CALL_REF_METADATA_SIZE), next, d, e, r.first, r.second)
}

@_silgen_name("swift_ipint_return_call")
@convention(preserve: "x19")
@inline(never)
func ipintReturnCall(_ a: UInt, _ b: UInt, _ mb: IPIntMemoryBase, _ bc: IPIntBoundsCheckingSize, _ c: UInt, _ mc: UInt, _ pc: IPIntPC,
                     _ d: UInt, _ e: UInt) {
#if IPINT_CALLS_NEG
  IPIntFrame.setExceptionCode(18)
  become ipintCheckDebuggerHookAndThrowTrap(a, b, mb, bc, c, mc, pc, d, e)
#endif
  ipintSaveCallSiteIndex(pc)
  let slot = IPIntRegs.sp() &- 16
  unsafe IPIntRegs.setSP(slot)
  become ipintReturnCallPrepare(a, b, mb, bc, c, mc, pc, d, e, IPIntRegs.instance(), IPIntRegs.fp(), slot)
}

@_silgen_name("swift_ipint_return_call_prepare")
@convention(preserve: "x19")
@inline(never)
func ipintReturnCallPrepare(_ a: UInt, _ b: UInt, _ mb: IPIntMemoryBase, _ bc: IPIntBoundsCheckingSize, _ c: UInt, _ mc: UInt,
                            _ pc: IPIntPC, _ d: UInt, _ e: UInt, _ instance: UInt, _ cfr: UInt,
                            _ slot: UInt) {
  let r = ipint_extern_prepare_tail_call(ipintCPointer(instance), ipintCPointer(cfr), ipintCPointer(mc),
                                         ipintCPointer(slot))
  let md = unsafe IPIntMetadata(mc)
  let next = pc + Int(md.u8(0))
  become ipintTailCallFinish(a, b, mb, bc, c, md.tailCallBytecode(IPINT_TAIL_CALL_METADATA_RTT), next, d, e, r.first,
                             r.second, UInt(md.u32(IPINT_TAIL_CALL_METADATA_CALLER_STACK_ARG_SIZE)))
}

@_silgen_name("swift_ipint_return_call_indirect")
@convention(preserve: "x19")
@inline(never)
func ipintReturnCallIndirect(_ a: UInt, _ b: UInt, _ mb: IPIntMemoryBase, _ bc: IPIntBoundsCheckingSize, _ c: UInt, _ mc: UInt,
                             _ pc: IPIntPC, _ d: UInt, _ e: UInt) {
#if IPINT_CALLS_NEG
  IPIntFrame.setExceptionCode(19)
  become ipintCheckDebuggerHookAndThrowTrap(a, b, mb, bc, c, mc, pc, d, e)
#endif
  ipintSaveCallSiteIndex(pc)
  become ipintReturnCallIndirectPrepare(a, b, mb, bc, c, mc, pc, d, e, IPIntRegs.instance(), IPIntRegs.fp(), IPIntRegs.sp())
}

@_silgen_name("swift_ipint_return_call_indirect_prepare")
@convention(preserve: "x19")
@inline(never)
func ipintReturnCallIndirectPrepare(_ a: UInt, _ b: UInt, _ mb: IPIntMemoryBase, _ bc: IPIntBoundsCheckingSize, _ c: UInt, _ mc: UInt,
                                    _ pc: IPIntPC, _ d: UInt, _ e: UInt, _ instance: UInt, _ cfr: UInt,
                                    _ sp: UInt) {
  let r = ipint_extern_prepare_tail_call_indirect(ipintCPointer(instance), ipintCPointer(cfr), ipintCPointer(sp),
                                                  ipintCPointer(mc))
  if _slowPath(r.second == 1) {
    become ipintCallThrowReloadingCallee(a, b, mb, bc, c, mc, pc, d, e, r.first)
  }
  let md = unsafe IPIntMetadata(mc)
  let next = pc + Int(md.u8(0))
  become ipintTailCallFinish(a, b, mb, bc, c, md.tailCallBytecode(IPINT_TAIL_CALL_INDIRECT_METADATA_RTT), next, d, e, r.first,
                             r.second, UInt(md.u32(IPINT_TAIL_CALL_INDIRECT_METADATA_CALLER_STACK_ARG_SIZE)))
}

@_silgen_name("swift_ipint_return_call_ref")
@convention(preserve: "x19")
@inline(never)
func ipintReturnCallRef(_ a: UInt, _ b: UInt, _ mb: IPIntMemoryBase, _ bc: IPIntBoundsCheckingSize, _ c: UInt, _ mc: UInt, _ pc: IPIntPC,
                        _ d: UInt, _ e: UInt) {
#if IPINT_CALLS_NEG
  IPIntFrame.setExceptionCode(20)
  become ipintCheckDebuggerHookAndThrowTrap(a, b, mb, bc, c, mc, pc, d, e)
#endif
  ipintSaveCallSiteIndex(pc)
  become ipintReturnCallRefPrepare(a, b, mb, bc, c, mc, pc, d, e, IPIntRegs.instance(), IPIntRegs.fp(), IPIntRegs.sp())
}

@_silgen_name("swift_ipint_return_call_ref_prepare")
@convention(preserve: "x19")
@inline(never)
func ipintReturnCallRefPrepare(_ a: UInt, _ b: UInt, _ mb: IPIntMemoryBase, _ bc: IPIntBoundsCheckingSize, _ c: UInt, _ mc: UInt,
                               _ pc: IPIntPC, _ d: UInt, _ e: UInt, _ instance: UInt, _ cfr: UInt,
                               _ sp: UInt) {
  let r = ipint_extern_prepare_tail_call_ref(ipintCPointer(instance), ipintCPointer(cfr), ipintCPointer(mc),
                                             ipintCPointer(sp))
  if _slowPath(r.second == 1) {
    become ipintCallThrowReloadingCallee(a, b, mb, bc, c, mc, pc, d, e, r.first)
  }
  let md = unsafe IPIntMetadata(mc)
  let next = pc + Int(md.u8(0))
  become ipintTailCallFinish(a, b, mb, bc, c, md.tailCallBytecode(IPINT_TAIL_CALL_REF_METADATA_RTT), next, d, e, r.first,
                             r.second, UInt(md.u32(IPINT_TAIL_CALL_REF_METADATA_CALLER_STACK_ARG_SIZE)))
}
