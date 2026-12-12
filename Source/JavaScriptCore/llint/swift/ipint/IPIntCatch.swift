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

// The IPInt's six catch entries (InPlaceInterpreter.asm ipintCatchCommon and ipint_catch_entry,
// ipint_catch_all_entry, ipint_table_catch{,_ref,_all,_allref}_entry). The unwinder leaves the catching frame in
// VM::callFrameForCatch and the handler's PC / MC offsets in VM::targetInterpreter{,Metadata}PCForThrow, and jumps to
// the entry (through the catch thunk) with x29 = some frame of the same VM.
//
// Each entry is two pieces, as the JS LLInt's op_catch entry (llintCatchEntry*) and the IPInt's C calls:
// - a frameless entry: restoreCalleeSavesFromVMEntryFrameCalleeSavesBuffer (x20..x28 are its become arguments,
//   d8..d15 through Builtin.loadD8ToD15; x19 is the catching frame's instance, written with Builtin.writeX19), x29 =
//   the catching frame, the unboxed callee into its frame slot, PC / MC, and sp = cfr - (the handler's stack height +
//   the rethrow slots) * 16 - the callee-save space, as the asm computes it from [MC];
// - an ordinary piece with a frame below that sp: the retrieve C call (it writes the payload and / or the exnref at
//   sp upward, so its frame must be below), x9 = the callee (what the IPInt handlers expect there), the memory
//   registers reloaded, MC += 4, then the next instruction (catch, catch_all) or block (the try_table variants).
// They write x19 and x29, so they are outside __swift_ipint (check-ipint-section.py).

import Builtin

@inline(always) private func ipintCatchLoad(_ address: UInt) -> UInt {
  unsafe UnsafeRawPointer(Builtin.inttoptr_Word(address._builtinWordValue)).load(as: UInt.self)
}

@inline(always) private func ipintCatchLoad32(_ address: UInt) -> UInt32 {
  unsafe UnsafeRawPointer(Builtin.inttoptr_Word(address._builtinWordValue)).load(as: UInt32.self)
}

@inline(always) private func ipintCatchStore(_ address: UInt, _ value: UInt) {
  unsafe UnsafeMutableRawPointer(Builtin.inttoptr_Word(address._builtinWordValue)).storeBytes(of: value, as: UInt.self)
}

// getVMFromCallFrame: a Wasm callee (a boxed native callee) finds the VM through its instance, a JS callee through
// its cell's block (or the precise allocation's header).
@inline(always) private func ipintCatchVM(_ frame: UInt) -> UInt {
  let callee = ipintCatchLoad(frame &+ UInt(bitPattern: LLINT_CALL_FRAME_CALLEE_SLOT))
  if UInt64(callee) & LLINT_JSVALUE_NATIVE_CALLEE_MASK == LLINT_JSVALUE_NATIVE_CALLEE_TAG {
    let instance = ipintCatchLoad(frame &+ UInt(bitPattern: LLINT_CALL_FRAME_CODE_BLOCK_SLOT))
    return ipintCatchLoad(instance &+ UInt(bitPattern: IPINT_INSTANCE_VM_OFFSET))
  }
  if callee & UInt(bitPattern: LLINT_PRECISE_ALLOCATION_BIT) != 0 {
    return ipintCatchLoad(callee &- UInt(bitPattern: LLINT_PRECISE_ALLOCATION_VM_NEG_OFFSET))
  }
  let block = callee & ~UInt(bitPattern: LLINT_MARKED_BLOCK_SIZE &- 1)
  return ipintCatchLoad(block &+ UInt(bitPattern: LLINT_MARKED_BLOCK_VM_OFFSET))
}

struct IPIntCatchState {
  let a: UInt, b: UInt, c: UInt, d: UInt, e: UInt
  let mc: UInt
  let pc: IPIntPC
  let instance: UInt
  let cfr: UInt
  let sp: UInt
  let callee: UInt
}

// ipintCatchCommon. Runs frameless, inlined into each entry.
@inline(always) func ipintCatchCommon() -> IPIntCatchState {
  let vm = ipintCatchVM(IPIntRegs.fp())
  let topEntryFrame = ipintCatchLoad(vm &+ UInt(bitPattern: LLINT_VM_TOP_ENTRY_FRAME))
  let buffer = topEntryFrame &- UInt(bitPattern: LLINT_VM_ENTRY_RECORD_SIZE &- LLINT_VM_ENTRY_RECORD_CALLEE_SAVE_BUFFER)
  // x19..x28 then d8..d15. x19, x22 / x23 (memory) and x25 / x26 (MC / PC) are set below; the others are the
  // registers IPInt never names, which must reach the IPInt function's caller as its caller left them.
  let a = ipintCatchLoad(buffer &+ 8), b = ipintCatchLoad(buffer &+ 16), c = ipintCatchLoad(buffer &+ 40)
  let d = ipintCatchLoad(buffer &+ 64), e = ipintCatchLoad(buffer &+ 72)
  Builtin.loadD8ToD15(UnsafeMutableRawPointer(Builtin.inttoptr_Word((buffer &+ 80)._builtinWordValue))._rawValue)

  let cfr = ipintCatchLoad(vm &+ UInt(bitPattern: LLINT_VM_CALL_FRAME_FOR_CATCH))
  ipintCatchStore(vm &+ UInt(bitPattern: LLINT_VM_CALL_FRAME_FOR_CATCH), 0)
  let pcOffset = ipintCatchLoad(vm &+ UInt(bitPattern: LLINT_VM_TARGET_INTERPRETER_PC_FOR_THROW))
  let mcOffset = ipintCatchLoad(vm &+ UInt(bitPattern: LLINT_VM_TARGET_INTERPRETER_METADATA_PC_FOR_THROW))
  Builtin.writeFramePointer(cfr._builtinWordValue)

  // unboxWasmCallee
  let boxed = ipintCatchLoad(cfr &+ UInt(bitPattern: LLINT_CALL_FRAME_CALLEE_SLOT))
  let callee = (boxed & ~UInt(LLINT_JSVALUE_NATIVE_CALLEE_TAG)) &+ swift_ipint_lowest_accessible_address()
  ipintCatchStore(cfr &+ UInt(bitPattern: IPINT_UNBOXED_CALLEE_STACK_SLOT), callee)

  let instance = ipintCatchLoad(cfr &+ UInt(bitPattern: LLINT_CALL_FRAME_CODE_BLOCK_SLOT))
  Builtin.writeX19(instance._builtinWordValue)
  let pc = pcOffset &+ ipintCatchLoad(callee &+ UInt(bitPattern: IPINT_CALLEE_BYTECODE_OFFSET))
  let mc = mcOffset &+ ipintCatchLoad(callee &+ UInt(bitPattern: IPINT_CALLEE_METADATA_BUFFER_OFFSET))

  // [MC] is the handler's localSizeToAlloc + stack height; the rethrow slots sit below the locals.
  let rethrowSlots = UInt(ipintCatchLoad32(callee &+ UInt(bitPattern: IPINT_CALLEE_NUM_RETHROW_SLOTS_OFFSET)))
  let slots = UInt(ipintCatchLoad32(mc)) &+ rethrowSlots
  let sp = cfr &- (slots &* 16 &+ UInt(bitPattern: IPINT_CALLEE_SAVE_SPACE_STACK_ALIGNED))
  IPIntRegs.setSP(sp)
  let pcp = unsafe IPIntPC(UnsafePointer<UInt8>(Builtin.inttoptr_Word(pc._builtinWordValue)))
  return IPIntCatchState(a: a, b: b, c: c, d: d, e: e, mc: mc, pc: pcp, instance: instance, cfr: cfr, sp: sp,
                         callee: callee)
}

// ipintReloadMemory, then MC past the catch's 4-byte metadata.
@inline(always) func ipintCatchMemory(_ instance: UInt) -> (base: UInt, size: UInt) {
  let pair = IPIntInstance(instance).memoryBaseSizePair
  return (swift_llint_caged_primitive(UInt(pair[0])), UInt(pair[1]))
}

// MARK: - catch (a tag's payload onto the stack), catch_all

@_silgen_name("swift_ipint_catch_entry")
@convention(preserve: "x19")
@_semantics("experimental.fp_lr_are_data")
@inline(never)
func ipintCatchEntry(_ a: UInt, _ b: UInt, _ mb: UInt, _ bc: UInt, _ c: UInt, _ mc: UInt, _ pc: IPIntPC,
                     _ d: UInt, _ e: UInt) {
#if IPINT_CATCH_NEG1
  IPIntRegs.trap()
#endif
  let s = ipintCatchCommon()
  become ipintCatchEntryCall(s.a, s.b, 0, 0, s.c, s.mc, s.pc, s.d, s.e, s.instance, s.cfr, s.sp, s.callee)
}

@_silgen_name("swift_ipint_catch_entry_call")
@convention(preserve: "x19")
@inline(never)
func ipintCatchEntryCall(_ a: UInt, _ b: UInt, _ mb: UInt, _ bc: UInt, _ c: UInt, _ mc: UInt, _ pc: IPIntPC,
                         _ d: UInt, _ e: UInt, _ instance: UInt, _ cfr: UInt, _ stack: UInt, _ callee: UInt) {
  _ = ipint_extern_retrieve_and_clear_exception(ipintCPointer(instance), ipintCPointer(cfr), ipintCPointer(stack))
  IPIntRegs.writeCallee(callee)
  let m = ipintCatchMemory(instance)
  become ipintSlot(pc)(a, b, m.base, m.size, c, mc &+ 4, pc, d, e)
}

@_silgen_name("swift_ipint_catch_all_entry")
@convention(preserve: "x19")
@_semantics("experimental.fp_lr_are_data")
@inline(never)
func ipintCatchAllEntry(_ a: UInt, _ b: UInt, _ mb: UInt, _ bc: UInt, _ c: UInt, _ mc: UInt, _ pc: IPIntPC,
                        _ d: UInt, _ e: UInt) {
#if IPINT_CATCH_NEG2
  IPIntRegs.trap()
#endif
  let s = ipintCatchCommon()
  become ipintCatchEntryCall(s.a, s.b, 0, 0, s.c, s.mc, s.pc, s.d, s.e, s.instance, s.cfr, 0, s.callee)
}

// MARK: - try_table: catch, catch_ref, catch_all, catch_all_ref (then branch as block does)

@_silgen_name("swift_ipint_table_catch_entry")
@convention(preserve: "x19")
@_semantics("experimental.fp_lr_are_data")
@inline(never)
func ipintTableCatchEntry(_ a: UInt, _ b: UInt, _ mb: UInt, _ bc: UInt, _ c: UInt, _ mc: UInt, _ pc: IPIntPC,
                          _ d: UInt, _ e: UInt) {
#if IPINT_CATCH_NEG3
  IPIntRegs.trap()
#endif
  let s = ipintCatchCommon()
  become ipintTableCatchEntryCall(s.a, s.b, 0, 0, s.c, s.mc, s.pc, s.d, s.e, s.instance, s.cfr, s.sp, s.callee)
}

@_silgen_name("swift_ipint_table_catch_entry_call")
@convention(preserve: "x19")
@inline(never)
func ipintTableCatchEntryCall(_ a: UInt, _ b: UInt, _ mb: UInt, _ bc: UInt, _ c: UInt, _ mc: UInt, _ pc: IPIntPC,
                              _ d: UInt, _ e: UInt, _ instance: UInt, _ cfr: UInt, _ stack: UInt, _ callee: UInt) {
  _ = ipint_extern_retrieve_and_clear_exception(ipintCPointer(instance), ipintCPointer(cfr), ipintCPointer(stack))
  IPIntRegs.writeCallee(callee)
  let m = ipintCatchMemory(instance)
  become ipintBlock(a, b, m.base, m.size, c, mc &+ 4, pc, d, e)
}

@_silgen_name("swift_ipint_table_catch_ref_entry")
@convention(preserve: "x19")
@_semantics("experimental.fp_lr_are_data")
@inline(never)
func ipintTableCatchRefEntry(_ a: UInt, _ b: UInt, _ mb: UInt, _ bc: UInt, _ c: UInt, _ mc: UInt, _ pc: IPIntPC,
                             _ d: UInt, _ e: UInt) {
#if IPINT_CATCH_NEG4
  IPIntRegs.trap()
#endif
  let s = ipintCatchCommon()
  become ipintTableCatchRefEntryCall(s.a, s.b, 0, 0, s.c, s.mc, s.pc, s.d, s.e, s.instance, s.cfr, s.sp, s.callee)
}

@_silgen_name("swift_ipint_table_catch_ref_entry_call")
@convention(preserve: "x19")
@inline(never)
func ipintTableCatchRefEntryCall(_ a: UInt, _ b: UInt, _ mb: UInt, _ bc: UInt, _ c: UInt, _ mc: UInt, _ pc: IPIntPC,
                                 _ d: UInt, _ e: UInt, _ instance: UInt, _ cfr: UInt, _ stack: UInt, _ callee: UInt) {
  _ = ipint_extern_retrieve_clear_and_push_exception_and_arguments(ipintCPointer(instance), ipintCPointer(cfr),
                                                                    ipintCPointer(stack))
  IPIntRegs.writeCallee(callee)
  let m = ipintCatchMemory(instance)
  become ipintBlock(a, b, m.base, m.size, c, mc &+ 4, pc, d, e)
}

@_silgen_name("swift_ipint_table_catch_all_entry")
@convention(preserve: "x19")
@_semantics("experimental.fp_lr_are_data")
@inline(never)
func ipintTableCatchAllEntry(_ a: UInt, _ b: UInt, _ mb: UInt, _ bc: UInt, _ c: UInt, _ mc: UInt, _ pc: IPIntPC,
                             _ d: UInt, _ e: UInt) {
#if IPINT_CATCH_NEG5
  IPIntRegs.trap()
#endif
  let s = ipintCatchCommon()
  become ipintTableCatchEntryCall(s.a, s.b, 0, 0, s.c, s.mc, s.pc, s.d, s.e, s.instance, s.cfr, 0, s.callee)
}

@_silgen_name("swift_ipint_table_catch_allref_entry")
@convention(preserve: "x19")
@_semantics("experimental.fp_lr_are_data")
@inline(never)
func ipintTableCatchAllrefEntry(_ a: UInt, _ b: UInt, _ mb: UInt, _ bc: UInt, _ c: UInt, _ mc: UInt, _ pc: IPIntPC,
                                _ d: UInt, _ e: UInt) {
#if IPINT_CATCH_NEG6
  IPIntRegs.trap()
#endif
  let s = ipintCatchCommon()
  become ipintTableCatchAllrefEntryCall(s.a, s.b, 0, 0, s.c, s.mc, s.pc, s.d, s.e, s.instance, s.cfr, s.sp, s.callee)
}

@_silgen_name("swift_ipint_table_catch_allref_entry_call")
@convention(preserve: "x19")
@inline(never)
func ipintTableCatchAllrefEntryCall(_ a: UInt, _ b: UInt, _ mb: UInt, _ bc: UInt, _ c: UInt, _ mc: UInt,
                                    _ pc: IPIntPC, _ d: UInt, _ e: UInt, _ instance: UInt, _ cfr: UInt, _ stack: UInt,
                                    _ callee: UInt) {
  _ = ipint_extern_retrieve_clear_and_push_exception(ipintCPointer(instance), ipintCPointer(cfr), ipintCPointer(stack))
  IPIntRegs.writeCallee(callee)
  let m = ipintCatchMemory(instance)
  become ipintBlock(a, b, m.base, m.size, c, mc &+ 4, pc, d, e)
}
