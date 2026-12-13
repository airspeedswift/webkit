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

// The IPInt's function entry (InPlaceInterpreter.asm ipint_entry with InPlaceInterpreter64.asm's ipintEntry, the
// argumINT argument handlers, argumINTInitializeDefaultLocals / Finish, ipintPrologueOSR and the first dispatch).
//
// A Wasm caller enters with the Wasm calling convention: arguments in x0..x7 and q0..q7 (full 128 bits) and on the
// stack from cfr + FirstArgumentOffset, x19 = the instance, x22 / x23 dead (the IPInt reloads its memory registers),
// and x20, x21, x24..x28 the caller's callee saves. Here those are parameters, in the IPInt handler convention
// (@convention(preserve: "x19"): x20..x28 = a, b, mb, bc, c, mc, pc, d, e) followed by x0..x7 and q0..q7, so they
// arrive live in a frameless function. a, b, c, d and e are never changed and reach every become in their own
// registers; mc / pc (x25 / x26) are saved in the frame, as the asm's saveIPIntRegisters does (.ipint_exit, still asm,
// restores them); mb / bc / mc / pc are then free and carry values between the pieces (cfr, the callee, the stack
// check's candidate sp), so no piece has an integer parameter past x7 (x9..x12 are reserved for the IPInt).
//
// The pieces:
// - swift_ipint_entry (frameless): the frame record, x25 / x26, the instance into the CodeBlock slot, the unboxed
//   callee into its slot, sp = cfr - the callee-save space, and checkStackOverflow's fast test; then the arguments
//   (ipintEntryArguments) and the prologue tier-up counter.
// - swift_ipint_entry_stack_check_call (an ordinary function below that sp): ipint_extern_check_stack_and_vm_traps,
//   which handles VM traps and throws StackOverflow; on no throw it re-enters swift_ipint_entry_body (frameless), the
//   entry's second half; on a throw, swift_ipint_entry_throw pushes what operationCallMayThrow pushes and branches to
//   the asm's exception tail.
// - swift_ipint_entry_osr_call (ordinary): ipint_extern_prologue_osr; with a JIT entry point,
//   swift_ipint_entry_osr_enter (frameless) pops the frame and jumps there with the arguments still in x0..x7 /
//   q0..q7 and the stack, x22 / x23 = the memory, x25 / x26 restored, as ipintPrologueOSR does.
// - swift_ipint_entry_call (ordinary): ipint_extern_prepare_function_body, x9 = the callee, PC / MC, the memory
//   registers, and the first instruction.
// The frameless pieces write x29 / x30 / sp (fp_lr_are_data); they are outside __swift_ipint, as the catch entries
// are (check-ipint-section.py). The C-calling pieces read the instance from the frame, never with Builtin.readX19
// (see ipintEntryStackCheckCall; compile-ipint.sh refuses it). Nothing here may use v8..v15, which the caller expects
// preserved (compile-ipint.sh).
// LLIntData.cpp installs swift_ipint_entry as the opcode map entry of ipint_entry (the entry thunk's target) and of
// ipint_trampoline (the entry point without the JIT).
//
// Negative controls (-D IPINT_ENTRY_NEG<k>; JSTests/wasm/stress/ipint-entry-arguments.js must fail each by its own
// asserts or, for 3 and 4, by the trap): 1 = argument registers q6 / q7 stored swapped, 2 = the remaining locals'
// high 8 bytes not zeroed, 3 = a trap in the stack check's slow path, 4 = a trap where the prologue tier-up enters
// the JIT code, 5 = a stack-passed v128's halves swapped, 6 = the remaining locals all zero (refs not null),
// 7 = q6 / q7 stored swapped in swift_ipint_entry_body only (the entry after a stack check's C call that does not
// throw; the test's --forceTrapAwareStackChecks=1 run lines take that path on every call).

import Builtin

typealias IPIntArgVector = SIMD2<UInt64>

// A Wasm entry point (BBQ / OMG), entered by a jump with the Wasm convention's registers.
typealias IPIntWasmEntry = @convention(preserve: "x19") @convention(thin) (
  UInt, UInt, UInt, UInt, UInt, UInt, UInt, UInt, UInt,
  UInt, UInt, UInt, UInt, UInt, UInt, UInt, UInt,
  IPIntArgVector, IPIntArgVector, IPIntArgVector, IPIntArgVector,
  IPIntArgVector, IPIntArgVector, IPIntArgVector, IPIntArgVector) -> Void

@inline(always) private func ipintEntryLoad(_ address: UInt) -> UInt {
  unsafe UnsafeRawPointer(Builtin.inttoptr_Word(address._builtinWordValue)).load(as: UInt.self)
}

@inline(always) private func ipintEntryLoad32(_ address: UInt) -> UInt32 {
  unsafe UnsafeRawPointer(Builtin.inttoptr_Word(address._builtinWordValue)).load(as: UInt32.self)
}

@inline(always) private func ipintEntryStore(_ address: UInt, _ value: UInt) {
  unsafe UnsafeMutableRawPointer(Builtin.inttoptr_Word(address._builtinWordValue)).storeBytes(of: value, as: UInt.self)
}

@inline(always) private func ipintEntryStore32(_ address: UInt, _ value: UInt32) {
  unsafe UnsafeMutableRawPointer(Builtin.inttoptr_Word(address._builtinWordValue)).storeBytes(of: value, as: UInt32.self)
}

@inline(always) private func ipintEntryStoreVector(_ address: UInt, _ value: IPIntArgVector) {
  unsafe UnsafeMutableRawPointer(Builtin.inttoptr_Word(address._builtinWordValue))
    .storeBytes(of: value, as: IPIntArgVector.self)
}

// ipintReloadMemory: memory 0's base (caged) and bounds-checking size, as two loads (an ldp), not a vector load.
@inline(always) private func ipintEntryMemory(_ instance: UInt) -> (base: UInt, size: UInt) {
  let pair = instance &+ UInt(bitPattern: IPINT_INSTANCE_CACHED_MEMORY_BASE_SIZE_PAIR0_OFFSET)
  return (swift_llint_caged_primitive(ipintEntryLoad(pair)), ipintEntryLoad(pair &+ 8))
}

@inline(always) private func ipintEntryLoadByte(_ address: UInt) -> UInt8 {
  unsafe UnsafeRawPointer(Builtin.inttoptr_Word(address._builtinWordValue)).load(as: UInt8.self)
}

// argumINT and the locals' initialisation (InPlaceInterpreter64.asm ipintEntry from "Allocate space for locals" to
// argumINTFinish). sp = cfr - the callee-save space - (localSizeToAlloc + numRethrowSlotsToAlloc) * 16, then each
// argument, as the signature's argumINT bytecode lists them, into local[i] = cfr - IPIntLocalsBaseOffset - i * 16
// (an integer argument writes the low 8 bytes, as storeq does; a vector or a stack vector all 16); then the remaining
// locals, up to localSizeToAlloc, from the callee's local-init bytecode: a byte 0xff is null (ValueNull), 0 is zero,
// in the low 8 bytes, and the high 8 bytes are zero.
// x29 = cfr. The frame is addressed from x29 (Builtin.readFramePointer) rather than from a copy, and the callee is
// reloaded after the argument loop: the loop's jump table needs nearly every free register (with a cfr copy and the
// callee live, the allocator took x19 and spilled it on sp, which a frameless function cannot do).
@inline(always)
private func ipintEntryArguments(_ callee: UInt,
                                 _ r0: UInt, _ r1: UInt, _ r2: UInt, _ r3: UInt,
                                 _ r4: UInt, _ r5: UInt, _ r6: UInt, _ r7: UInt,
                                 _ v0: IPIntArgVector, _ v1: IPIntArgVector, _ v2: IPIntArgVector,
                                 _ v3: IPIntArgVector, _ v4: IPIntArgVector, _ v5: IPIntArgVector,
                                 _ v6: IPIntArgVector, _ v7: IPIntArgVector) {
  let localSize = UInt(ipintEntryLoad32(callee &+ UInt(bitPattern: IPINT_CALLEE_LOCAL_SIZE_TO_ALLOC_OFFSET))) &<< 4
  let rethrowSize = UInt(ipintEntryLoad32(callee &+ UInt(bitPattern: IPINT_CALLEE_NUM_RETHROW_SLOTS_OFFSET))) &<< 4
  IPIntRegs.setSP(IPIntRegs.fp() &- UInt(bitPattern: IPINT_CALLEE_SAVE_SPACE_STACK_ALIGNED) &- localSize &- rethrowSize)

  let rtt = ipintEntryLoad(callee &+ UInt(bitPattern: IPINT_CALLEE_SIGNATURE_RTT_OFFSET))
  var code = ipintEntryLoad(rtt &+ UInt(bitPattern: IPINT_RTT_ARGUMINT_BYTECODE_OFFSET))
    &+ UInt(bitPattern: IPINT_SHARED_BYTECODE_DATA_OFFSET)
  var dst = IPIntRegs.fp() &- UInt(bitPattern: IPINT_LOCALS_BASE_OFFSET)
  var src = IPIntRegs.fp() &+ UInt(bitPattern: IPINT_FIRST_ARGUMENT_OFFSET)
  while true {
    let op = ipintEntryLoadByte(code)
    code &+= 1
    switch op {
    case 0: ipintEntryStore(dst, r0)
    case 1: ipintEntryStore(dst, r1)
    case 2: ipintEntryStore(dst, r2)
    case 3: ipintEntryStore(dst, r3)
    case 4: ipintEntryStore(dst, r4)
    case 5: ipintEntryStore(dst, r5)
    case 6: ipintEntryStore(dst, r6)
    case 7: ipintEntryStore(dst, r7)
    case IPINT_ARGUMINT_FPR: ipintEntryStoreVector(dst, v0)
    case IPINT_ARGUMINT_FPR &+ 1: ipintEntryStoreVector(dst, v1)
    case IPINT_ARGUMINT_FPR &+ 2: ipintEntryStoreVector(dst, v2)
    case IPINT_ARGUMINT_FPR &+ 3: ipintEntryStoreVector(dst, v3)
    case IPINT_ARGUMINT_FPR &+ 4: ipintEntryStoreVector(dst, v4)
    case IPINT_ARGUMINT_FPR &+ 5: ipintEntryStoreVector(dst, v5)
    case IPINT_ARGUMINT_FPR &+ 6: ipintEntryStoreVector(dst, v6)
    case IPINT_ARGUMINT_FPR &+ 7: ipintEntryStoreVector(dst, v7)
    case IPINT_ARGUMINT_STACK:
      ipintEntryStore(dst, ipintEntryLoad(src))
      src &+= 8
    case IPINT_ARGUMINT_STACK_VECTOR:
      // two 8-byte moves, as the asm's: a vector temporary could be allocated to v8..v15, which the caller expects
      // preserved (the IPInt never names them; compile-ipint.sh checks)
#if IPINT_ENTRY_NEG5
      ipintEntryStore(dst, ipintEntryLoad(src &+ 8))
      ipintEntryStore(dst &+ 8, ipintEntryLoad(src))
#else
      ipintEntryStore(dst, ipintEntryLoad(src))
      ipintEntryStore(dst &+ 8, ipintEntryLoad(src &+ 8))
#endif
      src &+= 16
    case IPINT_ARGUMINT_END:
      // the remaining locals. The callee is reloaded from its frame slot (the asm's .ipint_entry_end_local does too),
      // which keeps it out of a register during the loop above.
      // The end from its own read of x29: derived from the same value as dst, it made the compiler count the
      // arguments in a second induction variable (one more instruction per argument).
      let end = IPIntRegs.fp() &- UInt(bitPattern: IPINT_LOCALS_BASE_OFFSET) &- localSize
      let reloaded = ipintEntryLoad(IPIntRegs.fp() &+ UInt(bitPattern: IPINT_UNBOXED_CALLEE_STACK_SLOT))
      var initCode = ipintEntryLoad(reloaded &+ UInt(bitPattern: IPINT_CALLEE_LOCAL_INIT_BYTECODE_OFFSET))
      while dst != end {
        let byte = Int8(bitPattern: ipintEntryLoadByte(initCode))
        initCode &+= 1
#if IPINT_ENTRY_NEG6
        let value = UInt64(bitPattern: Int64(byte)) & 0
#else
        let value = UInt64(bitPattern: Int64(byte)) & LLINT_JSVALUE_NULL
#endif
        ipintEntryStore(dst, UInt(value))
#if IPINT_ENTRY_NEG2
        ipintEntryStore(dst &+ 8, 0x5a5a)
#else
        ipintEntryStore(dst &+ 8, 0)
#endif
        dst &-= 16
      }
      return
    default:
      // _ipint_argument_dispatch_err
      IPIntRegs.trap()
    }
    dst &-= 16
  }
}

// ipintPrologueOSR's counter: IPIntCallee's tier-up counter += 5; true (tier up) when it is no longer negative.
@inline(always)
private func ipintEntryBumpTierUpCounter() -> Bool {
  let callee = ipintEntryLoad(IPIntRegs.fp() &+ UInt(bitPattern: IPINT_UNBOXED_CALLEE_STACK_SLOT))
  let counter = callee &+ UInt(bitPattern: IPINT_CALLEE_TIER_UP_COUNTER_OFFSET)
  let n = Int32(bitPattern: ipintEntryLoad32(counter)) &+ 5
  ipintEntryStore32(counter, UInt32(bitPattern: n))
  return n >= 0
}

// MARK: - The entry

@_silgen_name("swift_ipint_entry")
@convention(preserve: "x19")
@_semantics("experimental.fp_lr_are_data")
@inline(never)
func ipintEntry(_ a: UInt, _ b: UInt, _ mb: UInt, _ bc: UInt, _ c: UInt, _ mc: UInt, _ pc: UInt,
                _ d: UInt, _ e: UInt,
                _ r0: UInt, _ r1: UInt, _ r2: UInt, _ r3: UInt, _ r4: UInt, _ r5: UInt, _ r6: UInt, _ r7: UInt,
                _ v0: IPIntArgVector, _ v1: IPIntArgVector, _ v2: IPIntArgVector, _ v3: IPIntArgVector,
                _ v4: IPIntArgVector, _ v5: IPIntArgVector, _ v6: IPIntArgVector, _ v7: IPIntArgVector) {
  // preserveCallerPCAndCFR, saveIPIntRegisters
  let callerFP = IPIntRegs.fp()
  let returnPC = UInt(Builtin.readLinkRegister())
  IPIntRegs.setSP(IPIntRegs.sp() &- 16)
  let cfr = IPIntRegs.sp()
  ipintEntryStore(cfr, callerFP)
  ipintEntryStore(cfr &+ 8, returnPC)
  Builtin.writeFramePointer(cfr._builtinWordValue)
  IPIntRegs.setSP(cfr &- UInt(bitPattern: IPINT_CALLEE_SAVE_SPACE_STACK_ALIGNED))
  ipintEntryStore(cfr &- 16, mc)
  ipintEntryStore(cfr &- 8, pc)
  let instance = IPIntRegs.instance()
  ipintEntryStore(cfr &+ UInt(bitPattern: LLINT_CALL_FRAME_CODE_BLOCK_SLOT), instance)
  // unboxWasmCallee
  let boxed = ipintEntryLoad(cfr &+ UInt(bitPattern: LLINT_CALL_FRAME_CALLEE_SLOT))
  let callee = (boxed & ~UInt(LLINT_JSVALUE_NATIVE_CALLEE_TAG)) &+ swift_ipint_lowest_accessible_address()
  ipintEntryStore(cfr &+ UInt(bitPattern: IPINT_UNBOXED_CALLEE_STACK_SLOT), callee)

  // checkStackOverflow
  let frameSize = UInt(ipintEntryLoad32(callee &+ UInt(bitPattern: IPINT_CALLEE_MAX_FRAME_SIZE_IN_V128_OFFSET))) &<< 4
  let candidate = cfr &- frameSize
  if _slowPath(ipintEntryLoad(instance &+ UInt(bitPattern: IPINT_INSTANCE_TRAP_AWARE_SOFT_STACK_LIMIT_OFFSET)) > candidate) {
    // operationCallMayThrow's saveCallSiteIndex, from PC = the caller's x26 as in the asm
    let start = ipintEntryLoad(callee &+ UInt(bitPattern: IPINT_CALLEE_BYTECODE_OFFSET))
    ipintEntryStore32(cfr &+ UInt(bitPattern: LLINT_CALL_FRAME_CALL_SITE_INDEX_OFFSET), UInt32(truncatingIfNeeded: pc &- start))
    become ipintEntryStackCheckCall(a, b, cfr, candidate, c, callee, 0, d, e,
                                    r0, r1, r2, r3, r4, r5, r6, r7, v0, v1, v2, v3, v4, v5, v6, v7)
  }

#if IPINT_ENTRY_NEG1
  ipintEntryArguments(callee, r0, r1, r2, r3, r4, r5, r6, r7, v0, v1, v2, v3, v4, v5, v7, v6)
#else
  ipintEntryArguments(callee, r0, r1, r2, r3, r4, r5, r6, r7, v0, v1, v2, v3, v4, v5, v6, v7)
#endif
  if _slowPath(ipintEntryBumpTierUpCounter()) {
    become ipintEntryOSRCall(a, b, IPIntRegs.fp(), 0, c, 0, 0, d, e,
                             r0, r1, r2, r3, r4, r5, r6, r7, v0, v1, v2, v3, v4, v5, v6, v7)
  }
  become ipintEntryCall(a, b, 0, 0, c, 0, 0, d, e, IPIntRegs.fp())
}

// The entry's second half, after the stack check's C call: x29 = cfr, sp = cfr - the callee-save space.
@_silgen_name("swift_ipint_entry_body")
@convention(preserve: "x19")
@_semantics("experimental.fp_lr_are_data")
@inline(never)
func ipintEntryBody(_ a: UInt, _ b: UInt, _ mb: UInt, _ bc: UInt, _ c: UInt, _ mc: UInt, _ pc: UInt,
                    _ d: UInt, _ e: UInt,
                    _ r0: UInt, _ r1: UInt, _ r2: UInt, _ r3: UInt, _ r4: UInt, _ r5: UInt, _ r6: UInt, _ r7: UInt,
                    _ v0: IPIntArgVector, _ v1: IPIntArgVector, _ v2: IPIntArgVector, _ v3: IPIntArgVector,
                    _ v4: IPIntArgVector, _ v5: IPIntArgVector, _ v6: IPIntArgVector, _ v7: IPIntArgVector) {
  let cfr = IPIntRegs.fp()
  let callee = ipintEntryLoad(cfr &+ UInt(bitPattern: IPINT_UNBOXED_CALLEE_STACK_SLOT))
#if IPINT_ENTRY_NEG7
  ipintEntryArguments(callee, r0, r1, r2, r3, r4, r5, r6, r7, v0, v1, v2, v3, v4, v5, v7, v6)
#else
  ipintEntryArguments(callee, r0, r1, r2, r3, r4, r5, r6, r7, v0, v1, v2, v3, v4, v5, v6, v7)
#endif
  if _slowPath(ipintEntryBumpTierUpCounter()) {
    become ipintEntryOSRCall(a, b, IPIntRegs.fp(), 0, c, 0, 0, d, e,
                             r0, r1, r2, r3, r4, r5, r6, r7, v0, v1, v2, v3, v4, v5, v6, v7)
  }
  become ipintEntryCall(a, b, 0, 0, c, 0, 0, d, e, IPIntRegs.fp())
}

// MARK: - checkStackOverflow's slow path

// mb = cfr, bc = the candidate sp, mc = the callee. The C-calling pieces read the instance from the frame's CodeBlock
// slot (as the asm reloads wasmInstance from it): Builtin.readX19 in an ordinary function may read x19 after the
// allocator reused it (x19 is callee-saved there, so it may hold a value of the function's own across the call).
@_silgen_name("swift_ipint_entry_stack_check_call")
@convention(preserve: "x19")
@inline(never)
func ipintEntryStackCheckCall(_ a: UInt, _ b: UInt, _ mb: UInt, _ bc: UInt, _ c: UInt, _ mc: UInt, _ pc: UInt,
                              _ d: UInt, _ e: UInt,
                              _ r0: UInt, _ r1: UInt, _ r2: UInt, _ r3: UInt,
                              _ r4: UInt, _ r5: UInt, _ r6: UInt, _ r7: UInt,
                              _ v0: IPIntArgVector, _ v1: IPIntArgVector, _ v2: IPIntArgVector,
                              _ v3: IPIntArgVector, _ v4: IPIntArgVector, _ v5: IPIntArgVector,
                              _ v6: IPIntArgVector, _ v7: IPIntArgVector) {
#if IPINT_ENTRY_NEG3
  IPIntRegs.trap()
#endif
  let cfr = mb, callee = mc
  let instance = ipintEntryLoad(cfr &+ UInt(bitPattern: LLINT_CALL_FRAME_CODE_BLOCK_SLOT))
  let r = ipint_extern_check_stack_and_vm_traps(ipintCPointer(instance), ipintCPointer(bc), ipintCPointer(callee),
                                                ipintCPointer(cfr))
  if _slowPath(r.second == 1) {
    become ipintEntryThrow(a, b, 0, callee, c, 0, 0, d, e, r.first)
  }
  become ipintEntryBody(a, b, 0, 0, c, 0, 0, d, e, r0, r1, r2, r3, r4, r5, r6, r7, v0, v1, v2, v3, v4, v5, v6, v7)
}

// operationCallMayThrow's throw: PC / MC (still the caller's x26 / x25, saved in the frame) and the callee twice
// pushed, then _ipint_operation_call_exception with the exception code in x0. x29 = cfr, sp = cfr - the callee-save
// space. bc = the callee.
@_silgen_name("swift_ipint_entry_throw")
@convention(preserve: "x19")
@inline(never)
func ipintEntryThrow(_ a: UInt, _ b: UInt, _ mb: UInt, _ bc: UInt, _ c: UInt, _ mc: UInt, _ pc: UInt,
                     _ d: UInt, _ e: UInt, _ code: UInt) {
  let cfr = IPIntRegs.fp()
  let savedMC = ipintEntryLoad(cfr &- 16), savedPC = ipintEntryLoad(cfr &- 8)
  IPIntStack.pushV128(SIMD2<UInt64>(UInt64(savedPC), UInt64(savedMC)))
  IPIntStack.pushV128(SIMD2<UInt64>(UInt64(bc), UInt64(bc)))
  let pcp = unsafe IPIntPC(UnsafePointer<UInt8>(Builtin.inttoptr_Word(savedPC._builtinWordValue)))
  become ipintOperationCallException(a, b, mb, bc, c, savedMC, pcp, d, e, code)
}

// MARK: - ipintPrologueOSR's slow path

// mb = cfr.
@_silgen_name("swift_ipint_entry_osr_call")
@convention(preserve: "x19")
@inline(never)
func ipintEntryOSRCall(_ a: UInt, _ b: UInt, _ mb: UInt, _ bc: UInt, _ c: UInt, _ mc: UInt, _ pc: UInt,
                       _ d: UInt, _ e: UInt,
                       _ r0: UInt, _ r1: UInt, _ r2: UInt, _ r3: UInt, _ r4: UInt, _ r5: UInt, _ r6: UInt, _ r7: UInt,
                       _ v0: IPIntArgVector, _ v1: IPIntArgVector, _ v2: IPIntArgVector, _ v3: IPIntArgVector,
                       _ v4: IPIntArgVector, _ v5: IPIntArgVector, _ v6: IPIntArgVector, _ v7: IPIntArgVector) {
  let cfr = mb
  let instance = ipintEntryLoad(cfr &+ UInt(bitPattern: LLINT_CALL_FRAME_CODE_BLOCK_SLOT))
  let r = ipint_extern_prologue_osr(ipintCPointer(instance), ipintCPointer(cfr))
  if r.first != 0 {
    let m = ipintEntryMemory(instance)
    become ipintEntryOSREnter(a, b, m.base, m.size, c, r.first, 0, d, e,
                              r0, r1, r2, r3, r4, r5, r6, r7, v0, v1, v2, v3, v4, v5, v6, v7)
  }
  become ipintEntryCall(a, b, 0, 0, c, 0, 0, d, e, cfr)
}

// Leave the IPInt frame (restoreIPIntRegisters, restoreCallerPCAndCFR) and jump to the JIT entry point mc with the
// caller's registers: x0..x7 / q0..q7 and the stack arguments untouched, x19 = the instance, x22 / x23 = the memory.
@_silgen_name("swift_ipint_entry_osr_enter")
@convention(preserve: "x19")
@_semantics("experimental.fp_lr_are_data")
@inline(never)
func ipintEntryOSREnter(_ a: UInt, _ b: UInt, _ mb: UInt, _ bc: UInt, _ c: UInt, _ mc: UInt, _ pc: UInt,
                        _ d: UInt, _ e: UInt,
                        _ r0: UInt, _ r1: UInt, _ r2: UInt, _ r3: UInt, _ r4: UInt, _ r5: UInt, _ r6: UInt, _ r7: UInt,
                        _ v0: IPIntArgVector, _ v1: IPIntArgVector, _ v2: IPIntArgVector, _ v3: IPIntArgVector,
                        _ v4: IPIntArgVector, _ v5: IPIntArgVector, _ v6: IPIntArgVector, _ v7: IPIntArgVector) {
#if IPINT_ENTRY_NEG4
  IPIntRegs.trap()
#endif
  let cfr = IPIntRegs.fp()
  let savedMC = ipintEntryLoad(cfr &- 16), savedPC = ipintEntryLoad(cfr &- 8)
  let callerFP = ipintEntryLoad(cfr), returnPC = ipintEntryLoad(cfr &+ 8)
  IPIntRegs.setSP(cfr &+ 16)
  Builtin.writeFramePointer(callerFP._builtinWordValue)
  Builtin.writeLinkRegister(returnPC._builtinWordValue)
  let target = unsafe unsafeBitCast(mc, to: IPIntWasmEntry.self)
  become target(a, b, mb, bc, c, savedMC, savedPC, d, e, r0, r1, r2, r3, r4, r5, r6, r7, v0, v1, v2, v3, v4, v5, v6, v7)
}

// MARK: - The first instruction

@_silgen_name("swift_ipint_entry_call")
@convention(preserve: "x19")
@inline(never)
func ipintEntryCall(_ a: UInt, _ b: UInt, _ mb: UInt, _ bc: UInt, _ c: UInt, _ mc: UInt, _ pc: UInt,
                    _ d: UInt, _ e: UInt, _ cfr: UInt) {
  let instance = ipintEntryLoad(cfr &+ UInt(bitPattern: LLINT_CALL_FRAME_CODE_BLOCK_SLOT))
  let callee = ipint_extern_prepare_function_body(ipintCPointer(instance), ipintCPointer(cfr)).first
  IPIntRegs.writeCallee(callee)
  let bytecode = ipintEntryLoad(callee &+ UInt(bitPattern: IPINT_CALLEE_BYTECODE_OFFSET))
  let metadata = ipintEntryLoad(callee &+ UInt(bitPattern: IPINT_CALLEE_METADATA_BUFFER_OFFSET))
  let m = ipintEntryMemory(instance)
  let first = unsafe IPIntPC(UnsafePointer<UInt8>(Builtin.inttoptr_Word(bytecode._builtinWordValue)))
  become ipintSlot(first)(a, b, m.base, m.size, c, metadata, first, d, e)
}
