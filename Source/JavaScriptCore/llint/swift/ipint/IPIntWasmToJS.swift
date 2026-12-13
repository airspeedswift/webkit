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

// The Wasm-to-JS wrapper (InPlaceInterpreter.asm wasm_to_js_wrapper_entry, the interpreted analogue of
// WasmToJS.cpp's wasmToJS): the exit stub of every JS import when the JIT is off (WasmEntryPlan.cpp).
//
// A Wasm caller enters with the Wasm calling convention: arguments in x0..x7 and d0..d7 (a v128 argument or result
// makes the C++ throw a TypeError, so the upper halves never matter) and on the stack from cfr + FirstArgumentOffset;
// x19 = the instance; the CodeBlock slot of the frame being built = the WasmOrJSImportableFunctionCallLinkInfo; x20..x28
// the caller's callee saves (an IPInt caller's MC / PC in x25 / x26). Here those are parameters, as in the IPInt
// entry (IPIntEntry.swift): x20..x28 = a, b, mb, bc, c, mc, pc, d, e, then x0..x7, then d0..d7. All nine of x20..x28 reach
// every become, the JS call (Builtin.callReturningTo pins them; the JS callee preserves them) and the return stub
// unchanged, so the caller gets them back as the asm leaves them; x19 is restored from the CodeBlock slot.
//
// The frame (as the asm's): the frame record at cfr; cfr - 8 the callable function, cfr - 16 / - 24 the caller's
// PC / MC (WasmToJSIPIntReturnPCSlot / MCSlot, which the Wasm debugger reads); cfr - 0xa0 .. cfr - 0x20 the argument
// registers (x0..x7 then d0..d7: operationWasmToJSExitMarshalArguments' argumentRegisters); below that the JS callee's
// frame, of operationGetWasmCalleeStackSize bytes, whose bottom is the sp of the call and, after it, the result area
// (operationWasmToJSExitMarshalReturnValues writes x0..x7 / d0..d7 there in the same layout).
//
// The pieces (frameless ones write sp / x29 / x30 / x19 and are outside __swift_ipint; the ordinary ones have a frame
// below sp, make one C call each and take cfr as an argument):
// - swift_ipint_wasm_to_js_wrapper_entry (frameless): the frame record, the scratch slots, the register save area;
// - swift_ipint_wasm_to_js_stack_size_call (ordinary): operationGetWasmCalleeStackSize;
// - swift_ipint_wasm_to_js_allocate (frameless): sp -= that size;
// - swift_ipint_wasm_to_js_marshal_arguments_call (ordinary): operationWasmToJSExitMarshalArguments, which writes the
//   JS callee frame (and the wrapper frame's callee / CodeBlock slots: WasmToJSCallee, the instance);
// - swift_ipint_wasm_to_js_call (frameless): the CallLinkInfo check and the call (Builtin.callReturningTo: x0 = the
//   callee, x2 = the CallLinkInfo, the target in x5: the monomorphic or polymorphic destination, or the default call
//   trampoline's Swift entry), returning to
// - swift_ipint_wasm_to_js_return (frameless): the JS result in x0 to the result area;
// - swift_ipint_wasm_to_js_marshal_results_call (ordinary): operationWasmToJSExitMarshalReturnValues;
// - swift_ipint_wasm_to_js_exit (frameless): x0..x7 / d0..d7 from the result area, x19 from the CodeBlock slot, the
//   frame popped, and swift_ipint_wasm_ret_stub (interpreter/RetStub.swift, a bare `ret` in its own module);
// - on an exception from either marshalling call, swift_ipint_wasm_to_js_throw (frameless):
//   copyCalleeSavesToVMEntryFrameCalleeSavesBuffer (x19 = the instance, a..e, d8..d15), then
//   swift_ipint_wasm_to_js_throw_call (ordinary): operationWasmUnwind (as swift_ipint_wasm_to_js_unwind, which takes
//   the frame as an argument), and a jump to the handler it returns.
// No piece names v8..v15 except the throw piece's d8..d15 copy, or x9..x12 (compile-ipint.sh). The C-calling pieces
// never read x19 (they take the instance as an argument or read it from the CodeBlock slot). ARM64 only: the asm's
// ARM64E return-address tagging and gate jumps are not ported (the Swift IPInt builds for arm64).
// LLIntData.cpp installs swift_ipint_wasm_to_js_wrapper_entry as the opcode map entry of wasm_to_js_wrapper_entry
// (SWIFT_IPINT_WRAPPER_ENTRIES).
//
// Negative controls (-D IPINT_W2J_NEG<k>; JSTests/wasm/stress/ipint-wasm-to-js.js must fail each by its own asserts,
// or for 5..7 by the trap): 1 = x6 / x7 saved swapped, 2 = d6 / d7 saved swapped, 3 = results x0 / x1 loaded swapped,
// 4 = results d0 / d1 loaded swapped, 5 = a trap on the exception path, 6 = a trap on the linked (monomorphic or
// polymorphic) call, 7 = a trap on the call through the default call trampoline.

import Builtin

@inline(always) private func w2jLoad(_ address: UInt) -> UInt {
  unsafe UnsafeRawPointer(Builtin.inttoptr_Word(address._builtinWordValue)).load(as: UInt.self)
}

@inline(always) private func w2jLoadDouble(_ address: UInt) -> Double {
  unsafe UnsafeRawPointer(Builtin.inttoptr_Word(address._builtinWordValue)).load(as: Double.self)
}

@inline(always) private func w2jStore(_ address: UInt, _ value: UInt) {
  unsafe UnsafeMutableRawPointer(Builtin.inttoptr_Word(address._builtinWordValue)).storeBytes(of: value, as: UInt.self)
}

@inline(always) private func w2jStoreDouble(_ address: UInt, _ value: Double) {
  unsafe UnsafeMutableRawPointer(Builtin.inttoptr_Word(address._builtinWordValue)).storeBytes(of: value, as: Double.self)
}

// The register save area / result area: x0..x7 at +0, d0..d7 at +0x40 (forEachWasmArgumentGPR / FPR).
private let w2jFPROffset: UInt = 0x40
// RegisterSpaceScratchSize (0x80) + WasmToJSScratchSpaceSize: cfr - this is the save area.
private let w2jFrameSize: UInt = 0x80 &+ UInt(bitPattern: IPINT_WASM_TO_JS_SCRATCH_SPACE_SIZE)

typealias IPIntWasmToJSResume = @convention(preserve: "x19") @convention(thin) (
  UInt, UInt, UInt, UInt, UInt, UInt, UInt, UInt, UInt, UInt) -> Void

// The return stub (interpreter/RetStub.swift, its own object).
@_silgen_name("swift_ipint_wasm_ret_stub")
@convention(preserve: "x19")
func ipintWasmRetStub(_ x20: UInt, _ x21: UInt, _ x22: UInt, _ x23: UInt, _ x24: UInt, _ x25: UInt, _ x26: UInt,
                      _ x27: UInt, _ x28: UInt,
                      _ r0: UInt, _ r1: UInt, _ r2: UInt, _ r3: UInt, _ r4: UInt, _ r5: UInt, _ r6: UInt, _ r7: UInt,
                      _ f0: Double, _ f1: Double, _ f2: Double, _ f3: Double, _ f4: Double, _ f5: Double,
                      _ f6: Double, _ f7: Double)

// MARK: - The entry

@_silgen_name("swift_ipint_wasm_to_js_wrapper_entry")
@convention(preserve: "x19")
@_semantics("experimental.fp_lr_are_data")
@inline(never)
func ipintWasmToJSWrapperEntry(_ a: UInt, _ b: UInt, _ mb: UInt, _ bc: UInt, _ c: UInt, _ mc: UInt, _ pc: UInt,
                               _ d: UInt, _ e: UInt,
                               _ r0: UInt, _ r1: UInt, _ r2: UInt, _ r3: UInt, _ r4: UInt, _ r5: UInt, _ r6: UInt,
                               _ r7: UInt,
                               _ f0: Double, _ f1: Double, _ f2: Double, _ f3: Double, _ f4: Double, _ f5: Double,
                               _ f6: Double, _ f7: Double) {
  // preserveCallerPCAndCFR
  let callerFP = IPIntRegs.fp()
  let returnPC = UInt(Builtin.readLinkRegister())
  let cfr = IPIntRegs.sp() &- 16
  IPIntRegs.setSP(cfr)
  w2jStore(cfr, callerFP)
  w2jStore(cfr &+ 8, returnPC)
  Builtin.writeFramePointer(cfr._builtinWordValue)
  let regs = cfr &- w2jFrameSize
  IPIntRegs.setSP(regs)
  w2jStore(cfr &+ UInt(bitPattern: IPINT_WASM_TO_JS_RETURN_PC_SLOT), pc)
  w2jStore(cfr &+ UInt(bitPattern: IPINT_WASM_TO_JS_MC_SLOT), mc)
  let callable = w2jLoad(cfr &+ UInt(bitPattern: LLINT_CALL_FRAME_CODE_BLOCK_SLOT))
  w2jStore(cfr &+ UInt(bitPattern: IPINT_WASM_TO_JS_CALLABLE_FUNCTION_SLOT), callable)
  w2jStore(regs, r0)
  w2jStore(regs &+ 8, r1)
  w2jStore(regs &+ 16, r2)
  w2jStore(regs &+ 24, r3)
  w2jStore(regs &+ 32, r4)
  w2jStore(regs &+ 40, r5)
#if IPINT_W2J_NEG1
  w2jStore(regs &+ 48, r7)
  w2jStore(regs &+ 56, r6)
#else
  w2jStore(regs &+ 48, r6)
  w2jStore(regs &+ 56, r7)
#endif
  w2jStoreDouble(regs &+ w2jFPROffset, f0)
  w2jStoreDouble(regs &+ w2jFPROffset &+ 8, f1)
  w2jStoreDouble(regs &+ w2jFPROffset &+ 16, f2)
  w2jStoreDouble(regs &+ w2jFPROffset &+ 24, f3)
  w2jStoreDouble(regs &+ w2jFPROffset &+ 32, f4)
  w2jStoreDouble(regs &+ w2jFPROffset &+ 40, f5)
#if IPINT_W2J_NEG2
  w2jStoreDouble(regs &+ w2jFPROffset &+ 48, f7)
  w2jStoreDouble(regs &+ w2jFPROffset &+ 56, f6)
#else
  w2jStoreDouble(regs &+ w2jFPROffset &+ 48, f6)
  w2jStoreDouble(regs &+ w2jFPROffset &+ 56, f7)
#endif
  become ipintWasmToJSStackSizeCall(a, b, mb, bc, c, mc, pc, d, e, IPIntRegs.instance(), callable)
}

// operationGetWasmCalleeStackSize(instance, callable): the JS callee frame's size (header and arguments, or the
// results if larger), 16-byte aligned.
@_silgen_name("swift_ipint_wasm_to_js_stack_size_call")
@convention(preserve: "x19")
@inline(never)
func ipintWasmToJSStackSizeCall(_ a: UInt, _ b: UInt, _ mb: UInt, _ bc: UInt, _ c: UInt, _ mc: UInt, _ pc: UInt,
                                _ d: UInt, _ e: UInt, _ instance: UInt, _ callable: UInt) {
  let size = operationGetWasmCalleeStackSize(ipintCPointer(instance), ipintCPointer(callable))
  become ipintWasmToJSAllocate(a, b, mb, bc, c, mc, pc, d, e, UInt(size))
}

// sp = the save area - size; x29 = cfr, sp = the save area on entry, x19 = the instance (the C-calling piece before
// kept it).
@_silgen_name("swift_ipint_wasm_to_js_allocate")
@convention(preserve: "x19")
@_semantics("experimental.fp_lr_are_data")
@inline(never)
func ipintWasmToJSAllocate(_ a: UInt, _ b: UInt, _ mb: UInt, _ bc: UInt, _ c: UInt, _ mc: UInt, _ pc: UInt,
                           _ d: UInt, _ e: UInt, _ size: UInt) {
  let cfr = IPIntRegs.fp()
  let regs = cfr &- w2jFrameSize
  let calleeSP = regs &- size
  IPIntRegs.setSP(calleeSP)
  become ipintWasmToJSMarshalArgumentsCall(a, b, mb, bc, c, mc, pc, d, e, calleeSP, cfr, regs, IPIntRegs.instance())
}

@_silgen_name("swift_ipint_wasm_to_js_marshal_arguments_call")
@convention(preserve: "x19")
@inline(never)
func ipintWasmToJSMarshalArgumentsCall(_ a: UInt, _ b: UInt, _ mb: UInt, _ bc: UInt, _ c: UInt, _ mc: UInt,
                                       _ pc: UInt, _ d: UInt, _ e: UInt,
                                       _ calleeSP: UInt, _ cfr: UInt, _ regs: UInt, _ instance: UInt) {
  let exception = operationWasmToJSExitMarshalArguments(ipintCPointer(calleeSP), ipintCPointer(cfr),
                                                        ipintCPointer(regs), ipintCPointer(instance))
  if _slowPath(exception.raw != 0) {
    become ipintWasmToJSThrow(a, b, mb, bc, c, mc, pc, d, e)
  }
  become ipintWasmToJSCall(a, b, mb, bc, c, mc, pc, d, e)
}

// MARK: - The call

// x29 = cfr, sp = the JS callee frame + 16 (CallerFrameAndPCSize). The CallLinkInfo's m_callee is the import
// function (monomorphic) or has the polymorphic bit: call m_monomorphicCallDestination; otherwise the default call
// trampoline links it. Either way the CodeBlock slot of the callee frame gets m_codeBlock first.
@_silgen_name("swift_ipint_wasm_to_js_call")
@convention(preserve: "x19")
@_semantics("experimental.fp_lr_are_data")
@inline(never)
func ipintWasmToJSCall(_ a: UInt, _ b: UInt, _ mb: UInt, _ bc: UInt, _ c: UInt, _ mc: UInt, _ pc: UInt,
                       _ d: UInt, _ e: UInt) {
  let cfr = IPIntRegs.fp()
  let sp = IPIntRegs.sp()
  let callable = w2jLoad(cfr &+ UInt(bitPattern: IPINT_WASM_TO_JS_CALLABLE_FUNCTION_SLOT))
  let importFunction = w2jLoad(callable &+ UInt(bitPattern: IPINT_IMPORTABLE_FUNCTION_IMPORT_FUNCTION_OFFSET))
  let cli = w2jLoad(callable &+ UInt(bitPattern: IPINT_IMPORTABLE_FUNCTION_CALL_LINK_INFO_OFFSET))
  let destination = w2jLoad(cli &+ UInt(bitPattern: LLINT_CALL_LINK_INFO_MONOMORPHIC_DEST))
  let seen = w2jLoad(cli &+ UInt(bitPattern: LLINT_CALL_LINK_INFO_CALLEE))
  // (CodeBlock - CallerFrameAndPCSize)[sp]
  w2jStore(sp, w2jLoad(cli &+ UInt(bitPattern: LLINT_CALL_LINK_INFO_CODE_BLOCK)))
  let resume = unsafe unsafeBitCast(ipintWasmToJSReturn as IPIntWasmToJSResume, to: UnsafeRawPointer.self)
  var target = destination
  if seen == importFunction || UInt64(seen) & LLINT_CALL_LINK_INFO_POLYMORPHIC_CALLEE_MASK != 0 {
#if IPINT_W2J_NEG6
    IPIntRegs.trap()
#endif
  } else {
#if IPINT_W2J_NEG7
    IPIntRegs.trap()
#endif
    target = swift_ipint_default_call_trampoline_address()
  }
  Builtin.callReturningTo(
    UnsafeRawPointer(Builtin.inttoptr_Word(target._builtinWordValue))._rawValue, resume._rawValue,
    a._builtinWordValue, b._builtinWordValue, mb._builtinWordValue, bc._builtinWordValue, c._builtinWordValue,
    mc._builtinWordValue, pc._builtinWordValue, d._builtinWordValue, e._builtinWordValue,
    importFunction._builtinWordValue, UInt(0)._builtinWordValue, cli._builtinWordValue)
}

// The call's return: the JS callee preserved x19..x28 and popped its frame (sp = the callee frame + 16 again), x0 =
// the result.
@_silgen_name("swift_ipint_wasm_to_js_return")
@convention(preserve: "x19")
@inline(never)
func ipintWasmToJSReturn(_ a: UInt, _ b: UInt, _ mb: UInt, _ bc: UInt, _ c: UInt, _ mc: UInt, _ pc: UInt,
                         _ d: UInt, _ e: UInt, _ result: UInt) {
  let sp = IPIntRegs.sp()
  w2jStore(sp, result)
  become ipintWasmToJSMarshalResultsCall(a, b, mb, bc, c, mc, pc, d, e, sp, IPIntRegs.fp())
}

@_silgen_name("swift_ipint_wasm_to_js_marshal_results_call")
@convention(preserve: "x19")
@inline(never)
func ipintWasmToJSMarshalResultsCall(_ a: UInt, _ b: UInt, _ mb: UInt, _ bc: UInt, _ c: UInt, _ mc: UInt,
                                     _ pc: UInt, _ d: UInt, _ e: UInt, _ sp: UInt, _ cfr: UInt) {
  let instance = w2jLoad(cfr &+ UInt(bitPattern: LLINT_CALL_FRAME_CODE_BLOCK_SLOT))
  let exception = operationWasmToJSExitMarshalReturnValues(ipintCPointer(sp), ipintCPointer(cfr),
                                                           ipintCPointer(instance))
  if _slowPath(exception.raw != 0) {
    become ipintWasmToJSThrow(a, b, mb, bc, c, mc, pc, d, e)
  }
  become ipintWasmToJSExit(a, b, mb, bc, c, mc, pc, d, e)
}

// MARK: - The exit

// x29 = cfr, sp = the result area. x0..x7 / d0..d7 from it, x19 = the instance (the CodeBlock slot), the frame
// popped (restoreCallerPCAndCFR), and the return through the stub with x20..x28 as they came in.
@_silgen_name("swift_ipint_wasm_to_js_exit")
@convention(preserve: "x19")
@_semantics("experimental.fp_lr_are_data")
@inline(never)
func ipintWasmToJSExit(_ a: UInt, _ b: UInt, _ mb: UInt, _ bc: UInt, _ c: UInt, _ mc: UInt, _ pc: UInt,
                       _ d: UInt, _ e: UInt) {
  let cfr = IPIntRegs.fp()
  let area = IPIntRegs.sp()
#if IPINT_W2J_NEG3
  let r0 = w2jLoad(area &+ 8), r1 = w2jLoad(area)
#else
  let r0 = w2jLoad(area), r1 = w2jLoad(area &+ 8)
#endif
  let r2 = w2jLoad(area &+ 16), r3 = w2jLoad(area &+ 24)
  let r4 = w2jLoad(area &+ 32), r5 = w2jLoad(area &+ 40)
  let r6 = w2jLoad(area &+ 48), r7 = w2jLoad(area &+ 56)
#if IPINT_W2J_NEG4
  let f0 = w2jLoadDouble(area &+ w2jFPROffset &+ 8), f1 = w2jLoadDouble(area &+ w2jFPROffset)
#else
  let f0 = w2jLoadDouble(area &+ w2jFPROffset), f1 = w2jLoadDouble(area &+ w2jFPROffset &+ 8)
#endif
  let f2 = w2jLoadDouble(area &+ w2jFPROffset &+ 16), f3 = w2jLoadDouble(area &+ w2jFPROffset &+ 24)
  let f4 = w2jLoadDouble(area &+ w2jFPROffset &+ 32), f5 = w2jLoadDouble(area &+ w2jFPROffset &+ 40)
  let f6 = w2jLoadDouble(area &+ w2jFPROffset &+ 48), f7 = w2jLoadDouble(area &+ w2jFPROffset &+ 56)
  let instance = w2jLoad(cfr &+ UInt(bitPattern: LLINT_CALL_FRAME_CODE_BLOCK_SLOT))
  let callerFP = w2jLoad(cfr), returnPC = w2jLoad(cfr &+ 8)
  Builtin.writeX19(instance._builtinWordValue)
  IPIntRegs.setSP(cfr &+ 16)
  Builtin.writeFramePointer(callerFP._builtinWordValue)
  Builtin.writeLinkRegister(returnPC._builtinWordValue)
  become ipintWasmRetStub(a, b, mb, bc, c, mc, pc, d, e, r0, r1, r2, r3, r4, r5, r6, r7,
                          f0, f1, f2, f3, f4, f5, f6, f7)
}

// MARK: - The exception path

// copyCalleeSavesToVMEntryFrameCalleeSavesBuffer: x19 (the instance: x19 is still the caller's here, every piece
// before kept it), x20..x28 = a..e as they came in, d8..d15.
@_silgen_name("swift_ipint_wasm_to_js_throw")
@convention(preserve: "x19")
@inline(never)
func ipintWasmToJSThrow(_ a: UInt, _ b: UInt, _ mb: UInt, _ bc: UInt, _ c: UInt, _ mc: UInt, _ pc: UInt,
                        _ d: UInt, _ e: UInt) {
#if IPINT_W2J_NEG5
  IPIntRegs.trap()
#endif
  let instance = IPIntRegs.instance()
  let pcp = unsafe IPIntPC(UnsafePointer<UInt8>(Builtin.inttoptr_Word(pc._builtinWordValue)))
  IPIntFrame.saveCalleeSavesToEntryFrame(instance, a, b, mb, bc, c, mc, pcp, d, e)
  become ipintWasmToJSThrowCall(a, b, mb, bc, c, mc, pc, d, e, instance, IPIntRegs.fp())
}

// operationWasmUnwind, then jumpToException: the handler restores the callee saves from the buffer. The operation
// finds the frame as its caller's x29, which here is this function's own frame, so the call is to
// swift_ipint_wasm_to_js_unwind, the same with the frame as an argument.
@_silgen_name("swift_ipint_wasm_to_js_throw_call")
@convention(preserve: "x19")
@inline(never)
func ipintWasmToJSThrowCall(_ a: UInt, _ b: UInt, _ mb: UInt, _ bc: UInt, _ c: UInt, _ mc: UInt, _ pc: UInt,
                            _ d: UInt, _ e: UInt, _ instance: UInt, _ cfr: UInt) {
  let handler = swift_ipint_wasm_to_js_unwind(ipintCPointer(instance), ipintCPointer(cfr))
  let pcp = unsafe IPIntPC(UnsafePointer<UInt8>(Builtin.inttoptr_Word(pc._builtinWordValue)))
  become ipintTargetHandler(handler.raw)(a, b, mb, bc, c, mc, pcp, d, e)
}
