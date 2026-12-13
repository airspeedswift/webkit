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

// The IPInt's returns: the call return location (InPlaceInterpreter64.asm _wasm_ipint_call_return_location and the
// mINT result handlers _mint_begin_return .. _mint_end), the function return (_ipint_end_ret with ipintEpilogueOSR,
// the uINT result handlers _uint_begin .. _uint_ret, and InPlaceInterpreter.asm's .ipint_exit), the tail calls
// (.ipint_tail_call_common, the mINT tail-call argument handlers and .ipint_perform_tail_call) and the return point
// of the restore frame a cross-instance tail call inserts (_wasm_restore_frame_return).
//
// A Wasm function returns with its results in x0..x7 and q0..q7 (all 128 bits: a v128 result) and on the stack, and
// x20..x28 as its caller left them (the IPInt saves x25 / x26 in its frame and restores them). The call itself
// (mINT's argument handlers, `call ws0`, .ipint_call_common) stays asm: a call that loads x0..x7 / q0..q7 and resumes
// in Swift needs a builtin the fork lacks (t4/95). Its return location is where Swift takes over: the asm label right
// after the call is now a branch to swift_ipint_call_return_location (swift_llint.rb's =resume), whose parameters are
// x20..x28, x0..x7 and q0..q7 (the IPInt handler convention, @convention(preserve: "x19"), extended as in the entry,
// IPIntEntry.swift), so the results arrive live in a frameless function.
//
// The pieces:
// - swift_ipint_call_return_location (frameless): the callee's results into the caller's value stack, as the call's
//   CallResultBytecode lists them (at MC, after the CallReturnMetadata), then sp = the new top, MC / x19 from the
//   caller group .ipint_call_common pushed, x9 = the IPIntCallee (reloaded from the frame), the memory registers and
//   the next instruction. x19 is written, so it is outside __swift_ipint, like the entry.
// - swift_ipint_end_ret: ipintEpilogueOSR's tier-up counter; when it crosses, swift_ipint_end_ret_osr_call (an
//   ordinary function below sp) calls ipint_extern_epilogue_osr. Then
// - swift_ipint_uint (frameless): the results from the value stack into x0..x7 / q0..q7 and the caller's stack-result
//   slots, as the signature's uINT bytecode lists them; then .ipint_exit (x25 / x26 from the frame, the frame popped)
//   and a return stub (interpreter/RetStub.swift, bare `ret`s in their own module) with the results as parameters:
//   the full stub, or one that sets no result register, x0 alone or q0 alone, so the common returns set nothing else.
//   (Swift needs every parameter it passes to have a value: the general path starts all sixteen at zero, where the
//   asm leaves the unused registers as they are.)
// ARM64 only: the asm's ARM64E return-address tagging and gate jumps are not ported (the Swift IPInt builds for arm64).
//
// Negative controls (-D IPINT_RETURN_NEG<k>; JSTests/wasm/stress/ipint-call-return.js must fail each by its own
// asserts): 1 = the call return location stores r6 / r7 swapped, 2 = it stores q6 / q7 swapped, 3 = a stack result's
// v128 halves swapped at the call return, 4 = uINT pops into r6 / r7 swapped, 5 = uINT pops into q6 / q7 swapped,
// 6 = uINT's single-v128 return loses its high half, 12 = uINT stores a stack result off by one.

import Builtin

@inline(always) private func retLoad(_ address: UInt) -> UInt {
  unsafe UnsafeRawPointer(Builtin.inttoptr_Word(address._builtinWordValue)).load(as: UInt.self)
}

@inline(always) private func retLoad32(_ address: UInt) -> UInt32 {
  unsafe UnsafeRawPointer(Builtin.inttoptr_Word(address._builtinWordValue)).load(as: UInt32.self)
}

@inline(always) private func retLoadByte(_ address: UInt) -> UInt8 {
  unsafe UnsafeRawPointer(Builtin.inttoptr_Word(address._builtinWordValue)).load(as: UInt8.self)
}

@inline(always) private func retLoadVector(_ address: UInt) -> IPIntArgVector {
  unsafe UnsafeRawPointer(Builtin.inttoptr_Word(address._builtinWordValue)).load(as: IPIntArgVector.self)
}

@inline(always) private func retStore(_ address: UInt, _ value: UInt) {
  unsafe UnsafeMutableRawPointer(Builtin.inttoptr_Word(address._builtinWordValue)).storeBytes(of: value, as: UInt.self)
}

@inline(always) private func retStore32(_ address: UInt, _ value: UInt32) {
  unsafe UnsafeMutableRawPointer(Builtin.inttoptr_Word(address._builtinWordValue)).storeBytes(of: value, as: UInt32.self)
}

@inline(always) private func retStoreVector(_ address: UInt, _ value: IPIntArgVector) {
  unsafe UnsafeMutableRawPointer(Builtin.inttoptr_Word(address._builtinWordValue))
    .storeBytes(of: value, as: IPIntArgVector.self)
}

// ipintReloadMemory: memory 0's base (caged) and bounds-checking size, as two loads.
@inline(always) private func retMemory(_ instance: UInt) -> (base: UInt, size: UInt) {
  let pair = instance &+ UInt(bitPattern: IPINT_INSTANCE_CACHED_MEMORY_BASE_SIZE_PAIR0_OFFSET)
  return (swift_llint_caged_primitive(retLoad(pair)), retLoad(pair &+ 8))
}

@inline(always) private func retPC(_ address: UInt) -> IPIntPC {
  unsafe IPIntPC(UnsafePointer<UInt8>(Builtin.inttoptr_Word(address._builtinWordValue)))
}

// The return stubs (interpreter/RetStub.swift, its own object).
@_silgen_name("swift_ipint_return_stub")
@convention(preserve: "x19")
func ipintReturnStub(_ x20: UInt, _ x21: UInt, _ x22: UInt, _ x23: UInt, _ x24: UInt, _ x25: UInt, _ x26: UInt,
                     _ x27: UInt, _ x28: UInt,
                     _ r0: UInt, _ r1: UInt, _ r2: UInt, _ r3: UInt, _ r4: UInt, _ r5: UInt, _ r6: UInt, _ r7: UInt,
                     _ v0: IPIntArgVector, _ v1: IPIntArgVector, _ v2: IPIntArgVector, _ v3: IPIntArgVector,
                     _ v4: IPIntArgVector, _ v5: IPIntArgVector, _ v6: IPIntArgVector, _ v7: IPIntArgVector)

@_silgen_name("swift_ipint_return_stub_void")
@convention(preserve: "x19")
func ipintReturnStubVoid(_ x20: UInt, _ x21: UInt, _ x22: UInt, _ x23: UInt, _ x24: UInt, _ x25: UInt, _ x26: UInt,
                         _ x27: UInt, _ x28: UInt)

@_silgen_name("swift_ipint_return_stub_gpr")
@convention(preserve: "x19")
func ipintReturnStubGPR(_ x20: UInt, _ x21: UInt, _ x22: UInt, _ x23: UInt, _ x24: UInt, _ x25: UInt, _ x26: UInt,
                        _ x27: UInt, _ x28: UInt, _ r0: UInt)

@_silgen_name("swift_ipint_return_stub_fpr")
@convention(preserve: "x19")
func ipintReturnStubFPR(_ x20: UInt, _ x21: UInt, _ x22: UInt, _ x23: UInt, _ x24: UInt, _ x25: UInt, _ x26: UInt,
                        _ x27: UInt, _ x28: UInt, _ v0: IPIntArgVector)

// MARK: - The call return location

// Entered by a branch right after .ipint_call_common's `call ws0` returns: x29 = the caller's cfr, sp = the callee's
// sp, mc (x25) = the call bytecode's cursor (the callee preserved it) at the CallReturnMetadata, pc (x26) = the
// caller's PC (preserved too), x19 = whatever the callee left. The caller group (.ipint_call_common's
// `push t3, PC; push MC, wasmInstance`) sits at cfr + [ThisArgumentOffset[cfr]] (the call's sp - cfr, which `_call`
// saved) + the callee frame's size: [MC, instance, first_non_arg - cfr, PC]. Results go below first_non_arg, one
// 16-byte slot each (an integer writes the low 8 bytes, as storeq does); stack results are read upward from the
// callee's sp + firstStackResultSPOffset.
@_silgen_name("swift_ipint_call_return_location")
@convention(preserve: "x19")
@_semantics("experimental.fp_lr_are_data")
@inline(never)
func ipintCallReturnLocation(_ a: UInt, _ b: UInt, _ mb: UInt, _ bc: UInt, _ c: UInt, _ mc: UInt, _ pc: UInt,
                             _ d: UInt, _ e: UInt,
                             _ r0: UInt, _ r1: UInt, _ r2: UInt, _ r3: UInt, _ r4: UInt, _ r5: UInt, _ r6: UInt,
                             _ r7: UInt,
                             _ v0: IPIntArgVector, _ v1: IPIntArgVector, _ v2: IPIntArgVector, _ v3: IPIntArgVector,
                             _ v4: IPIntArgVector, _ v5: IPIntArgVector, _ v6: IPIntArgVector, _ v7: IPIntArgVector) {
  let cfr = IPIntRegs.fp()
  let group = cfr &+ retLoad(cfr &+ UInt(bitPattern: IPINT_THIS_ARGUMENT_OFFSET))
    &+ UInt(retLoad32(mc &+ UInt(bitPattern: IPINT_CALL_RETURN_METADATA_STACK_FRAME_SIZE)))
  var src = IPIntRegs.sp() &+ UInt(retLoad32(mc &+ UInt(bitPattern: IPINT_CALL_RETURN_METADATA_FIRST_STACK_RESULT_SP_OFFSET)))
  var code = mc &+ UInt(bitPattern: IPINT_CALL_RETURN_METADATA_SIZE)
  var dst = cfr &+ retLoad(group &+ 16)
  while true {
    let op = retLoadByte(code)
    code &+= 1
    switch op {
    case 0: dst &-= 16; retStore(dst, r0)
    case 1: dst &-= 16; retStore(dst, r1)
    case 2: dst &-= 16; retStore(dst, r2)
    case 3: dst &-= 16; retStore(dst, r3)
    case 4: dst &-= 16; retStore(dst, r4)
    case 5: dst &-= 16; retStore(dst, r5)
#if IPINT_RETURN_NEG1
    case 6: dst &-= 16; retStore(dst, r7)
    case 7: dst &-= 16; retStore(dst, r6)
#else
    case 6: dst &-= 16; retStore(dst, r6)
    case 7: dst &-= 16; retStore(dst, r7)
#endif
    case IPINT_MINT_RESULT_FPR: dst &-= 16; retStoreVector(dst, v0)
    case IPINT_MINT_RESULT_FPR &+ 1: dst &-= 16; retStoreVector(dst, v1)
    case IPINT_MINT_RESULT_FPR &+ 2: dst &-= 16; retStoreVector(dst, v2)
    case IPINT_MINT_RESULT_FPR &+ 3: dst &-= 16; retStoreVector(dst, v3)
    case IPINT_MINT_RESULT_FPR &+ 4: dst &-= 16; retStoreVector(dst, v4)
    case IPINT_MINT_RESULT_FPR &+ 5: dst &-= 16; retStoreVector(dst, v5)
#if IPINT_RETURN_NEG2
    case IPINT_MINT_RESULT_FPR &+ 6: dst &-= 16; retStoreVector(dst, v7)
    case IPINT_MINT_RESULT_FPR &+ 7: dst &-= 16; retStoreVector(dst, v6)
#else
    case IPINT_MINT_RESULT_FPR &+ 6: dst &-= 16; retStoreVector(dst, v6)
    case IPINT_MINT_RESULT_FPR &+ 7: dst &-= 16; retStoreVector(dst, v7)
#endif
    case IPINT_MINT_RESULT_STACK:
      dst &-= 16
      retStore(dst, retLoad(src))
      src &+= 8
    case IPINT_MINT_RESULT_STACK_VECTOR:
      // two 8-byte moves, as the asm's (a vector temporary could land in v8..v15)
      dst &-= 16
#if IPINT_RETURN_NEG3
      retStore(dst, retLoad(src &+ 8))
      retStore(dst &+ 8, retLoad(src))
#else
      retStore(dst, retLoad(src))
      retStore(dst &+ 8, retLoad(src &+ 8))
#endif
      src &+= 16
    case IPINT_MINT_RESULT_END:
      // _mint_end: MC and the instance from the group, sp = the results' top, the callee reloaded, the memory.
      let callerMC = retLoad(group)
      let instance = retLoad(group &+ 8)
      IPIntRegs.setSP(dst)
      let boxed = retLoad(cfr &+ UInt(bitPattern: LLINT_CALL_FRAME_CALLEE_SLOT))
      let callee = (boxed & ~UInt(LLINT_JSVALUE_NATIVE_CALLEE_TAG)) &+ swift_ipint_lowest_accessible_address()
      retStore(cfr &+ UInt(bitPattern: IPINT_UNBOXED_CALLEE_STACK_SLOT), callee)
      IPIntRegs.writeCallee(callee)
      Builtin.writeX19(instance._builtinWordValue)
      let m = retMemory(instance)
      let next = retPC(pc)
      become ipintSlot(next)(a, b, m.base, m.size, c, callerMC, next, d, e)
    default:
      // _ipint_mint_ret_dispatch_err
      IPIntRegs.trap()
    }
  }
}

// MARK: - The function return

// _ipint_end_ret: ipintEpilogueOSR(10) (the IPIntCallee's tier-up counter += 10; a call into the tier-up when it is
// no longer negative), then uINT.
@_silgen_name("swift_ipint_end_ret")
@convention(preserve: "x19")
@inline(never)
func ipintEndRet(_ a: UInt, _ b: UInt, _ mb: UInt, _ bc: UInt, _ c: UInt, _ mc: UInt, _ pc: IPIntPC,
                 _ d: UInt, _ e: UInt) {
  let cfr = IPIntRegs.fp()
  let callee = retLoad(cfr &+ UInt(bitPattern: IPINT_UNBOXED_CALLEE_STACK_SLOT))
  let counter = callee &+ UInt(bitPattern: IPINT_CALLEE_TIER_UP_COUNTER_OFFSET)
  let n = Int32(bitPattern: retLoad32(counter)) &+ 10
  retStore32(counter, UInt32(bitPattern: n))
  if _slowPath(n >= 0) {
    become ipintEndRetOSRCall(a, b, mb, bc, c, mc, pc.address, d, e, cfr)
  }
  become ipintUINT(a, b, mb, bc, c, mc, pc.address, d, e)
}

// The tier-up call (an ordinary function, its frame below sp: the values above it stay). The instance from the
// frame's CodeBlock slot, never from x19 (compile-ipint.sh).
@_silgen_name("swift_ipint_end_ret_osr_call")
@convention(preserve: "x19")
@inline(never)
func ipintEndRetOSRCall(_ a: UInt, _ b: UInt, _ mb: UInt, _ bc: UInt, _ c: UInt, _ mc: UInt, _ pc: UInt,
                        _ d: UInt, _ e: UInt, _ cfr: UInt) {
  let instance = retLoad(cfr &+ UInt(bitPattern: LLINT_CALL_FRAME_CODE_BLOCK_SLOT))
  _ = ipint_extern_epilogue_osr(ipintCPointer(instance), ipintCPointer(cfr))
  become ipintUINT(a, b, mb, bc, c, mc, pc, d, e)
}

// uINT and .ipint_exit. x29 = cfr, sp = the value stack's top (the results, the last one on top). The uINT bytecode
// (the signature RTT's, after a u32: the stack results' end, cfr-relative) pops each result into its register or
// stores it below that end; then x25 / x26 come back from the frame (restoreIPIntRegisters), the frame is popped
// (restoreCallerPCAndCFR) and the return stub returns with x20, x21, x24, x27, x28 and x22 / x23 as they are.
@_silgen_name("swift_ipint_uint")
@convention(preserve: "x19")
@_semantics("experimental.fp_lr_are_data")
@inline(never)
func ipintUINT(_ a: UInt, _ b: UInt, _ mb: UInt, _ bc: UInt, _ c: UInt, _ mc: UInt, _ pc: UInt,
               _ d: UInt, _ e: UInt) {
  let cfr = IPIntRegs.fp()
  let callee = retLoad(cfr &+ UInt(bitPattern: IPINT_UNBOXED_CALLEE_STACK_SLOT))
  let rtt = retLoad(callee &+ UInt(bitPattern: IPINT_CALLEE_SIGNATURE_RTT_OFFSET))
  var code = retLoad(rtt &+ UInt(bitPattern: IPINT_RTT_UINT_BYTECODE_OFFSET)) &+ UInt(bitPattern: IPINT_SHARED_BYTECODE_DATA_OFFSET)
  let top = IPIntRegs.sp()
  let op0 = retLoadByte(code &+ 4)
  // The common returns: no result, or one in x0 / q0.
  if op0 == IPINT_UINT_END {
    let savedMC = retLoad(cfr &- 16), savedPC = retLoad(cfr &- 8)
    let callerFP = retLoad(cfr), returnPC = retLoad(cfr &+ 8)
    IPIntRegs.setSP(cfr &+ 16)
    Builtin.writeFramePointer(callerFP._builtinWordValue)
    Builtin.writeLinkRegister(returnPC._builtinWordValue)
    become ipintReturnStubVoid(a, b, mb, bc, c, savedMC, savedPC, d, e)
  }
  let op1 = retLoadByte(code &+ 5)
  if op0 == 0 && op1 == IPINT_UINT_END {
    let r0 = retLoad(top)
    let savedMC = retLoad(cfr &- 16), savedPC = retLoad(cfr &- 8)
    let callerFP = retLoad(cfr), returnPC = retLoad(cfr &+ 8)
    IPIntRegs.setSP(cfr &+ 16)
    Builtin.writeFramePointer(callerFP._builtinWordValue)
    Builtin.writeLinkRegister(returnPC._builtinWordValue)
    become ipintReturnStubGPR(a, b, mb, bc, c, savedMC, savedPC, d, e, r0)
  }
  if op0 == IPINT_UINT_FPR && op1 == IPINT_UINT_END {
#if IPINT_RETURN_NEG6
    let v0 = IPIntArgVector(UInt64(retLoad(top)), 0)
#else
    let v0 = retLoadVector(top)
#endif
    let savedMC = retLoad(cfr &- 16), savedPC = retLoad(cfr &- 8)
    let callerFP = retLoad(cfr), returnPC = retLoad(cfr &+ 8)
    IPIntRegs.setSP(cfr &+ 16)
    Builtin.writeFramePointer(callerFP._builtinWordValue)
    Builtin.writeLinkRegister(returnPC._builtinWordValue)
    become ipintReturnStubFPR(a, b, mb, bc, c, savedMC, savedPC, d, e, v0)
  }
  var dst = cfr &+ UInt(retLoad32(code))
  code &+= 4
  var p = top
  var r0: UInt = 0, r1: UInt = 0, r2: UInt = 0, r3: UInt = 0, r4: UInt = 0, r5: UInt = 0, r6: UInt = 0, r7: UInt = 0
  var v0 = IPIntArgVector(), v1 = IPIntArgVector(), v2 = IPIntArgVector(), v3 = IPIntArgVector()
  var v4 = IPIntArgVector(), v5 = IPIntArgVector(), v6 = IPIntArgVector(), v7 = IPIntArgVector()
  while true {
    let op = retLoadByte(code)
    code &+= 1
    switch op {
    case 0: r0 = retLoad(p)
    case 1: r1 = retLoad(p)
    case 2: r2 = retLoad(p)
    case 3: r3 = retLoad(p)
    case 4: r4 = retLoad(p)
    case 5: r5 = retLoad(p)
#if IPINT_RETURN_NEG4
    case 6: r7 = retLoad(p)
    case 7: r6 = retLoad(p)
#else
    case 6: r6 = retLoad(p)
    case 7: r7 = retLoad(p)
#endif
    case IPINT_UINT_FPR: v0 = retLoadVector(p)
    case IPINT_UINT_FPR &+ 1: v1 = retLoadVector(p)
    case IPINT_UINT_FPR &+ 2: v2 = retLoadVector(p)
    case IPINT_UINT_FPR &+ 3: v3 = retLoadVector(p)
    case IPINT_UINT_FPR &+ 4: v4 = retLoadVector(p)
    case IPINT_UINT_FPR &+ 5: v5 = retLoadVector(p)
#if IPINT_RETURN_NEG5
    case IPINT_UINT_FPR &+ 6: v7 = retLoadVector(p)
    case IPINT_UINT_FPR &+ 7: v6 = retLoadVector(p)
#else
    case IPINT_UINT_FPR &+ 6: v6 = retLoadVector(p)
    case IPINT_UINT_FPR &+ 7: v7 = retLoadVector(p)
#endif
    case IPINT_UINT_STACK:
      dst &-= 8
#if IPINT_RETURN_NEG12
      retStore(dst, retLoad(p) &+ 1)
#else
      retStore(dst, retLoad(p))
#endif
    case IPINT_UINT_STACK_VECTOR:
      dst &-= 16
      retStore(dst, retLoad(p))
      retStore(dst &+ 8, retLoad(p &+ 8))
    case IPINT_UINT_END:
      let savedMC = retLoad(cfr &- 16), savedPC = retLoad(cfr &- 8)
      let callerFP = retLoad(cfr), returnPC = retLoad(cfr &+ 8)
      IPIntRegs.setSP(cfr &+ 16)
      Builtin.writeFramePointer(callerFP._builtinWordValue)
      Builtin.writeLinkRegister(returnPC._builtinWordValue)
      become ipintReturnStub(a, b, mb, bc, c, savedMC, savedPC, d, e, r0, r1, r2, r3, r4, r5, r6, r7,
                             v0, v1, v2, v3, v4, v5, v6, v7)
    default:
      // _ipint_uint_dispatch_err
      IPIntRegs.trap()
    }
    p &+= 16
  }
}

// MARK: - The tail calls

// .ipint_tail_call_common, mINT's tail-call argument handlers and .ipint_perform_tail_call, entered from the
// return_call* handlers (IPIntCall.swift ipintTailCallFinish, which pops the callee and function info the prepare
// call left on the stack): entry = the target's entry point, instance = its instance, callee / functionInfo = the
// new frame's Callee and CodeBlock slots, callerStackArgSize = the stack-argument space the caller of this frame
// reserved. mc = the RTT's tail-call bytecode, x29 = cfr, sp = the value stack's top (the arguments, the last on top),
// x19 = this frame's instance.
//
// First the restore frame: a tail call to another instance or to JS needs one between this frame's caller and the
// target, so the caller's instance and memory come back on return (wasm_restore_frame_return, below), unless this
// frame already returns into one. It is written at cfr + FirstArgumentOffset - its size + callerStackArgSize, then
// [sp, cfr) is moved down by its size, cfr with it, and the moved frame's caller is the restore frame.
// Then the arguments, as the tail-call bytecode lists them: register arguments popped from the value stack into
// x0..x7 / q0..q7 (the unused ones keep what they held on entry, as the asm leaves them: see below), stack arguments
// pushed below sp, then copied up to end at cfr + FirstArgumentOffset + callerStackArgSize
// (the caller's argument area, which the target's frame now ends at). The new frame record goes below them: the
// target is entered by a jump (an indirect become) with x29 / x30 = this frame's caller and return PC, sp = the frame
// + 16, x19 = the target's instance, x22 / x23 = its memory, x25 / x26 = the MC / PC this frame saved (its caller's),
// x9 = the entry point (as the asm's `jmp ws0` leaves it).
// The pushed group, as the asm's: [entry, instance], [callee, functionInfo], [MC, PC], [return PC, caller cfr] (the
// last at the lowest address), so the stack arguments pushed below it and the copy behave as the asm's.
//
//
// Swift needs a value for every argument of the become to the target, and literal zeros for the unused registers cost
// 16 movs per tail call. Instead this function takes all of x0..x7 / q0..q7 as parameters (IPIntWasmEntry's shape:
// x0..x4 are entry, instance, callee, functionInfo, callerStackArgSize, the rest whatever the return_call* handler
// left there) and starts each register argument with its own incoming value, so an unused one passes through
// untouched (callerStackArgSize, live past the loop, costs one copy out of x4 and back). Its callers (IPIntCall.swift
// ipintTailCallFinish) pass only the first 14: they enter it through a cast to IPIntTailCallCommonEntry, which
// compiles to a direct `b`, with x5..x7 / q0..q7 as they are.
//
// Negative controls (JSTests/wasm/stress/ipint-tail-call.js must fail each by its own asserts): 7 = r6 / r7 popped
// swapped, 8 = q6 / q7 popped swapped, 9 = a stack v128 argument's halves swapped, 10 = wasm_restore_frame_return
// leaves the callee's instance in x19, 11 = it leaves the callee's memory base in x22. 10 and 11 are only visible
// when the original caller is BBQ / OMG code (the default run line): every IPInt caller reloads x19 and the memory
// registers at the call return location, and the JS-to-Wasm wrapper restores them from its frame, so nothing in an
// IPInt-only run reads them between the restore frame's return and that reload.
typealias IPIntTailCallCommonEntry = @convention(preserve: "x19") @convention(thin) (
  UInt, UInt, UInt, UInt, UInt, UInt, UInt, UInt, UInt, UInt, UInt, UInt, UInt, UInt) -> Void

@_silgen_name("swift_ipint_tail_call_common")
@convention(preserve: "x19")
@_semantics("experimental.fp_lr_are_data")
@inline(never)
func ipintTailCallCommon(_ a: UInt, _ b: UInt, _ mb: UInt, _ bc: UInt, _ c: UInt, _ mc: UInt, _ pc: UInt,
                         _ d: UInt, _ e: UInt, _ entry: UInt, _ instance: UInt, _ callee: UInt,
                         _ functionInfo: UInt, _ callerStackArgSize: UInt, _ in5: UInt, _ in6: UInt, _ in7: UInt,
                         _ in0v: IPIntArgVector, _ in1v: IPIntArgVector, _ in2v: IPIntArgVector,
                         _ in3v: IPIntArgVector, _ in4v: IPIntArgVector, _ in5v: IPIntArgVector,
                         _ in6v: IPIntArgVector, _ in7v: IPIntArgVector) {
  var cfr = IPIntRegs.fp()
  let current = IPIntRegs.instance()
  // A restore frame for another instance, or for JS (which may grow this instance's memory).
  if instance != current || callee == UInt(swift_ipint_wasm_to_js_callee_boxed()) {
    let returnPC = retLoad(cfr &+ 8)
    let restoreReturn = swift_ipint_restore_frame_return_address()
    if returnPC != restoreReturn {
      let restoreFrameSize = UInt(bitPattern: IPINT_RESTORE_FRAME_SIZE)
      let restoreCFR = cfr &+ UInt(bitPattern: IPINT_FIRST_ARGUMENT_OFFSET) &- restoreFrameSize &+ callerStackArgSize
      retStore(restoreCFR, retLoad(cfr))
      retStore(restoreCFR &+ 8, returnPC)
      retStore(restoreCFR &+ UInt(bitPattern: LLINT_CALL_FRAME_CODE_BLOCK_SLOT), current)
      retStore(restoreCFR &+ UInt(bitPattern: LLINT_CALL_FRAME_CALLEE_SLOT), UInt(swift_ipint_restore_frame_callee_boxed()))
      var from = IPIntRegs.sp()
      IPIntRegs.setSP(from &- restoreFrameSize)
      while from < cfr {
        let x = retLoad(from), y = retLoad(from &+ 8)
        retStore(from &- restoreFrameSize, x)
        retStore(from &- restoreFrameSize &+ 8, y)
        from &+= 16
      }
      cfr &-= restoreFrameSize
      Builtin.writeFramePointer(cfr._builtinWordValue)
      retStore(cfr, cfr &+ UInt(bitPattern: IPINT_FIRST_ARGUMENT_OFFSET) &+ callerStackArgSize)
      retStore(cfr &+ 8, restoreReturn)
    }
  }

  // The group.
  var ss = IPIntRegs.sp()
  IPIntRegs.setSP(ss &- 64)
  let group = ss &- 64
  retStore(group &+ 48, entry)
  retStore(group &+ 56, instance)
  retStore(group &+ 32, callee)
  retStore(group &+ 40, functionInfo)
  retStore(group &+ 16, retLoad(cfr &- 16))
  retStore(group &+ 24, retLoad(cfr &- 8))
  retStore(group, retLoad(cfr &+ 8))
  retStore(group &+ 8, retLoad(cfr))
  let end = cfr &+ UInt(bitPattern: IPINT_FIRST_ARGUMENT_OFFSET) &+ callerStackArgSize

  // each register argument starts as the register's incoming value (no instruction when it is not set)
  var r0 = entry, r1 = instance, r2 = callee, r3 = functionInfo, r4 = callerStackArgSize, r5 = in5, r6 = in6, r7 = in7
  var v0 = in0v, v1 = in1v, v2 = in2v, v3 = in3v, v4 = in4v, v5 = in5v, v6 = in6v, v7 = in7v
  var code = mc
  while true {
    let op = retLoadByte(code)
    code &+= 1
    switch op {
    case 0: r0 = retLoad(ss); ss &+= 16
    case 1: r1 = retLoad(ss); ss &+= 16
    case 2: r2 = retLoad(ss); ss &+= 16
    case 3: r3 = retLoad(ss); ss &+= 16
    case 4: r4 = retLoad(ss); ss &+= 16
    case 5: r5 = retLoad(ss); ss &+= 16
#if IPINT_RETURN_NEG7
    case 6: r7 = retLoad(ss); ss &+= 16
    case 7: r6 = retLoad(ss); ss &+= 16
#else
    case 6: r6 = retLoad(ss); ss &+= 16
    case 7: r7 = retLoad(ss); ss &+= 16
#endif
    case IPINT_MINT_ARG_FPR: v0 = retLoadVector(ss); ss &+= 16
    case IPINT_MINT_ARG_FPR &+ 1: v1 = retLoadVector(ss); ss &+= 16
    case IPINT_MINT_ARG_FPR &+ 2: v2 = retLoadVector(ss); ss &+= 16
    case IPINT_MINT_ARG_FPR &+ 3: v3 = retLoadVector(ss); ss &+= 16
    case IPINT_MINT_ARG_FPR &+ 4: v4 = retLoadVector(ss); ss &+= 16
    case IPINT_MINT_ARG_FPR &+ 5: v5 = retLoadVector(ss); ss &+= 16
#if IPINT_RETURN_NEG8
    case IPINT_MINT_ARG_FPR &+ 6: v7 = retLoadVector(ss); ss &+= 16
    case IPINT_MINT_ARG_FPR &+ 7: v6 = retLoadVector(ss); ss &+= 16
#else
    case IPINT_MINT_ARG_FPR &+ 6: v6 = retLoadVector(ss); ss &+= 16
    case IPINT_MINT_ARG_FPR &+ 7: v7 = retLoadVector(ss); ss &+= 16
#endif
    case IPINT_MINT_TAIL_ARG_DEC_SP:
      IPIntRegs.setSP(IPIntRegs.sp() &- 16)
    case IPINT_MINT_TAIL_ARG_STORE_0:
      retStore(IPIntRegs.sp(), retLoad(ss))
      ss &+= 16
    case IPINT_MINT_TAIL_ARG_DEC_SP_STORE_8:
      let x = retLoad(ss)
      ss &+= 16
      IPIntRegs.setSP(IPIntRegs.sp() &- 16)
      retStore(IPIntRegs.sp() &+ 8, x)
    case IPINT_MINT_TAIL_ARG_DEC_SP_STORE_VECTOR_0:
      // two 8-byte moves, as the asm's (a vector temporary could land in v8..v15)
      IPIntRegs.setSP(IPIntRegs.sp() &- 16)
      let top = IPIntRegs.sp()
#if IPINT_RETURN_NEG9
      retStore(top, retLoad(ss &+ 8))
      retStore(top &+ 8, retLoad(ss))
#else
      retStore(top, retLoad(ss))
      retStore(top &+ 8, retLoad(ss &+ 8))
#endif
      ss &+= 16
    case IPINT_MINT_TAIL_ARG_DEC_SP_STORE_VECTOR_8:
      IPIntRegs.setSP(IPIntRegs.sp() &- 16)
      let top = IPIntRegs.sp()
#if IPINT_RETURN_NEG9
      retStore(top &+ 8, retLoad(ss &+ 8))
      retStore(top &+ 16, retLoad(ss))
#else
      retStore(top &+ 8, retLoad(ss))
      retStore(top &+ 16, retLoad(ss &+ 8))
#endif
      ss &+= 16
    case IPINT_MINT_TAIL_CALL:
      // .ipint_perform_tail_call: the stack arguments (and result space), `size` bytes from sp up, copied to end
      // below `end`; then the group above them.
      let size = UInt(retLoad32(code))
      let from = IPIntRegs.sp()
      var k: UInt = 0
      while k != size {
        let x = retLoad(from &+ k), y = retLoad(from &+ k &+ 8)
        retStore(end &- size &+ k, x)
        retStore(end &- size &+ k &+ 8, y)
        k &+= 16
      }
      let g = from &+ size
      let returnPC = retLoad(g), callerFP = retLoad(g &+ 8)
      let savedMC = retLoad(g &+ 16), savedPC = retLoad(g &+ 24)
      let newCallee = retLoad(g &+ 32), newFunctionInfo = retLoad(g &+ 40)
      let target = retLoad(g &+ 48), targetInstance = retLoad(g &+ 56)
      let frame = end &- size &- UInt(bitPattern: IPINT_FIRST_ARGUMENT_OFFSET)
      retStore(frame &+ UInt(bitPattern: LLINT_CALL_FRAME_CALLEE_SLOT), newCallee)
      retStore(frame &+ UInt(bitPattern: LLINT_CALL_FRAME_CODE_BLOCK_SLOT), newFunctionInfo)
      IPIntRegs.setSP(frame &+ 16)
      Builtin.writeFramePointer(callerFP._builtinWordValue)
      Builtin.writeLinkRegister(returnPC._builtinWordValue)
      Builtin.writeX19(targetInstance._builtinWordValue)
      IPIntRegs.writeCallee(target)
      let m = retMemory(targetInstance)
      let jump = unsafe unsafeBitCast(target, to: IPIntWasmEntry.self)
      become jump(a, b, m.base, m.size, c, savedMC, savedPC, d, e, r0, r1, r2, r3, r4, r5, r6, r7,
                  v0, v1, v2, v3, v4, v5, v6, v7)
    default:
      // _ipint_mint_arg_dispatch_err (a call bytecode in a tail call's)
      IPIntRegs.trap()
    }
  }
}

// MARK: - The restore frame's return

// wasm_restore_frame_return: the return PC of the restore frame above (and of the ones BBQ / OMG insert,
// WasmIRGeneratorHelpers.h), entered by the tail-called function's `ret` with its results in x0..x7 / q0..q7 and on
// the stack, x29 = the restore frame. x19 = the instance it saved, x22 / x23 = that instance's memory, then the
// restore frame popped (x29 / x30 = the original caller and return PC; sp is left as the callee left it) and a
// return with everything else as it came.
@_silgen_name("wasm_restore_frame_return")
@convention(preserve: "x19")
@_semantics("experimental.fp_lr_are_data")
@inline(never)
func ipintRestoreFrameReturn(_ a: UInt, _ b: UInt, _ mb: UInt, _ bc: UInt, _ c: UInt, _ mc: UInt, _ pc: UInt,
                             _ d: UInt, _ e: UInt,
                             _ r0: UInt, _ r1: UInt, _ r2: UInt, _ r3: UInt, _ r4: UInt, _ r5: UInt, _ r6: UInt,
                             _ r7: UInt,
                             _ v0: IPIntArgVector, _ v1: IPIntArgVector, _ v2: IPIntArgVector, _ v3: IPIntArgVector,
                             _ v4: IPIntArgVector, _ v5: IPIntArgVector, _ v6: IPIntArgVector, _ v7: IPIntArgVector) {
  let cfr = IPIntRegs.fp()
  let instance = retLoad(cfr &+ UInt(bitPattern: LLINT_CALL_FRAME_CODE_BLOCK_SLOT))
  let m = retMemory(instance)
  let callerFP = retLoad(cfr), returnPC = retLoad(cfr &+ 8)
#if !IPINT_RETURN_NEG10
  Builtin.writeX19(instance._builtinWordValue)
#endif
  Builtin.writeFramePointer(callerFP._builtinWordValue)
  Builtin.writeLinkRegister(returnPC._builtinWordValue)
#if IPINT_RETURN_NEG11
  become ipintReturnStub(a, b, mb, m.size, c, mc, pc, d, e, r0, r1, r2, r3, r4, r5, r6, r7,
                         v0, v1, v2, v3, v4, v5, v6, v7)
#else
  become ipintReturnStub(a, b, m.base, m.size, c, mc, pc, d, e, r0, r1, r2, r3, r4, r5, r6, r7,
                         v0, v1, v2, v3, v4, v5, v6, v7)
#endif
}
