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

// JSPI's suspending entry (InPlaceInterpreter.asm enterWebAssemblySuspendingFunction): the host function of every
// `new WebAssembly.Suspending(f)` (WebAssemblySuspending.cpp), so a C-ABI function, called by whatever calls host
// functions (the LLInt's native call trampoline, the JIT's thunks), in every tier.
//
// It captures the callee saves as its caller left them (x19..x28, d8..d15) in a buffer on its own frame, which
// runWebAssemblySuspendingFunction takes as originalCalleeSaves: the initial state for the stack walk that finds the
// frame to return from and the callee saves of the Wasm frames it evacuates, which a later resumption runs with. It
// returns null (an exception: return 0 normally) or the frame to "teleport" to: restore every callee save from the
// VM entry frame's buffer (where the walk left the values the frame's caller expects), sp = that frame, pop its frame
// record and return from it with x0 = 0.
//
// As vmEntry (interpreter/VMEntry.swift), it is a preserve_none function standing in for a C one: C++ passes x0..x7,
// preserve_none's parameters 10..17, so x20..x28 as the caller left them arrive as parameters 1..9; x19 is kept
// (-aarch64-preserve-none-keep-x19), d8..d15 never named except to copy them (compile-ipint.sh checks both), x29 / x30
// written as data (fp_lr_are_data). x20..x28 reach the return as become arguments, through the return stub
// swift_ipint_jspi_ret_stub (interpreter/RetStub.swift, a bare `ret` in its own module).
//
// The pieces:
// - enterWebAssemblySuspendingFunction (frameless; the C symbol, the asm label is =drop): the frame record, the
//   buffer (x19..x28 then d8..d15, copyCalleeSavesToBuffer's layout) and, below it, the VM entry frame's buffer
//   address twice (the asm's `push ws0, ws0`, which the teleport reads back), so sp = the buffer - 16;
// - swift_ipint_jspi_suspend_call (ordinary, a frame below that sp): runWebAssemblySuspendingFunction(globalObject,
//   callFrame, the buffer), then
// - swift_ipint_jspi_return (frameless): null: the frame popped, x0 = 0, x20..x28 as they came in; or
// - swift_ipint_jspi_teleport (frameless): restoreCalleeSavesFromBuffer of the VM entry frame's buffer (x19 written
//   with Builtin.writeX19, d8..d15 with Builtin.loadD8ToD15, x20..x28 the stub's arguments), sp = the frame returned,
//   its frame record popped, x0 = 0.
// None is in __swift_ipint (they write sp / x29 / x30 / x19). ARM64 only: the asm's ARM64E gate jump
// (Gate::returnFromLLInt) is not ported (the Swift IPInt builds for arm64).
//
// Negative controls (-D IPINT_JSPI_NEG<k>; JSTests/wasm/stress/jspi-suspending-entry.js): 1 = x23 / x24 swapped in
// the captured buffer, 2 = d8..d15 not captured (the buffer's slots hold zero), 3 = x19..x28 restored rotated by one
// slot on the teleport, 4 = a trap on the teleport, 5 = a trap on the normal (exception) return. 1 and 2 change what
// the resumed Wasm frames' callee saves hold (an optimized function's live values across the suspending call: the
// test's own asserts, in its tier-up run). 3 changes only what the C++ below the promising() call (the vmEntry
// caller the teleport lands in) gets back, which no test can observe except by its crash.

#if !IPINT_ASM_JSPI_ENTRY

import Builtin

@inline(always) private func jspiLoad(_ address: UInt) -> UInt {
  unsafe UnsafeRawPointer(Builtin.inttoptr_Word(address._builtinWordValue)).load(as: UInt.self)
}

@inline(always) private func jspiStore(_ address: UInt, _ value: UInt) {
  unsafe UnsafeMutableRawPointer(Builtin.inttoptr_Word(address._builtinWordValue)).storeBytes(of: value, as: UInt.self)
}

@inline(always) private func jspiRawPointer(_ address: UInt) -> Builtin.RawPointer {
  UnsafeMutableRawPointer(Builtin.inttoptr_Word(address._builtinWordValue))._rawValue
}

// alloca(MachineRegisterSize * NUMBER_OF_CALLEE_SAVES_REGISTERS): 18 * 8, 16-byte aligned.
private let jspiBufferSize: UInt = (UInt(IPINT_NUMBER_OF_CALLEE_SAVES_REGISTERS) &* 8 &+ 15) & ~15
// The FPR part of a callee-save buffer: x19..x28, then d8..d15.
private let jspiBufferFPROffset: UInt = 80

// The return stub (interpreter/RetStub.swift, its own object).
@_silgen_name("swift_ipint_jspi_ret_stub")
@convention(preserve: "x19")
func ipintJSPIRetStub(_ x20: UInt, _ x21: UInt, _ x22: UInt, _ x23: UInt, _ x24: UInt, _ x25: UInt, _ x26: UInt,
                      _ x27: UInt, _ x28: UInt, _ r0: UInt)

// MARK: - The entry

@_silgen_name("enterWebAssemblySuspendingFunction")
@convention(preserve: "x19")
@_semantics("experimental.fp_lr_are_data")
@inline(never)
func ipintEnterWebAssemblySuspendingFunction(_ x20: UInt, _ x21: UInt, _ x22: UInt, _ x23: UInt, _ x24: UInt,
                                             _ x25: UInt, _ x26: UInt, _ x27: UInt, _ x28: UInt,
                                             _ globalObject: UInt, _ callFrame: UInt) {
  // functionPrologue
  let callerFP = IPIntRegs.fp()
  let returnPC = UInt(Builtin.readLinkRegister())
  let frame = IPIntRegs.sp() &- 16
  IPIntRegs.setSP(frame)
  jspiStore(frame, callerFP)
  jspiStore(frame &+ 8, returnPC)
  Builtin.writeFramePointer(frame._builtinWordValue)
  // copyCalleeSavesToBuffer(sp)
  let buffer = frame &- jspiBufferSize
  IPIntRegs.setSP(buffer)
  jspiStore(buffer, IPIntRegs.instance())
  jspiStore(buffer &+ 8, x20)
  jspiStore(buffer &+ 16, x21)
  jspiStore(buffer &+ 24, x22)
#if IPINT_JSPI_NEG1
  jspiStore(buffer &+ 32, x24)
  jspiStore(buffer &+ 40, x23)
#else
  jspiStore(buffer &+ 32, x23)
  jspiStore(buffer &+ 40, x24)
#endif
  jspiStore(buffer &+ 48, x25)
  jspiStore(buffer &+ 56, x26)
  jspiStore(buffer &+ 64, x27)
  jspiStore(buffer &+ 72, x28)
#if IPINT_JSPI_NEG2
  jspiStore(buffer &+ 80, 0); jspiStore(buffer &+ 88, 0); jspiStore(buffer &+ 96, 0); jspiStore(buffer &+ 104, 0)
  jspiStore(buffer &+ 112, 0); jspiStore(buffer &+ 120, 0); jspiStore(buffer &+ 128, 0); jspiStore(buffer &+ 136, 0)
#else
  Builtin.storeD8ToD15(jspiRawPointer(buffer &+ jspiBufferFPROffset))
#endif
  // vmEntryRecord(vm.topEntryFrame)->calleeSaveRegistersBuffer, pushed twice.
  let vm = jspiLoad(globalObject &+ UInt(bitPattern: LLINT_GLOBAL_OBJECT_VM))
  let topEntryFrame = jspiLoad(vm &+ UInt(bitPattern: LLINT_VM_TOP_ENTRY_FRAME))
  let entryBuffer = topEntryFrame &- UInt(bitPattern: LLINT_VM_ENTRY_RECORD_SIZE &- LLINT_VM_ENTRY_RECORD_CALLEE_SAVE_BUFFER)
  let slot = buffer &- 16
  IPIntRegs.setSP(slot)
  jspiStore(slot, entryBuffer)
  jspiStore(slot &+ 8, entryBuffer)
  become ipintJSPISuspendCall(x20, x21, x22, x23, x24, x25, x26, x27, x28, globalObject, callFrame, buffer)
}

// runWebAssemblySuspendingFunction: null to return normally (an exception is pending), or the frame to teleport to.
@_silgen_name("swift_ipint_jspi_suspend_call")
@convention(preserve: "x19")
@inline(never)
func ipintJSPISuspendCall(_ x20: UInt, _ x21: UInt, _ x22: UInt, _ x23: UInt, _ x24: UInt, _ x25: UInt, _ x26: UInt,
                          _ x27: UInt, _ x28: UInt, _ globalObject: UInt, _ callFrame: UInt, _ buffer: UInt) {
  let target = runWebAssemblySuspendingFunction(ipintCPointer(globalObject), ipintCPointer(callFrame),
                                                ipintCPointer(buffer))
  if target.raw == 0 {
    become ipintJSPIReturn(x20, x21, x22, x23, x24, x25, x26, x27, x28)
  }
  become ipintJSPITeleport(target.raw)
}

// x29 = the entry's frame: pop it (move cfr, sp; functionEpilogue) and return 0 with x19..x28 / d8..d15 as the
// caller left them (x19 and d8..d15 untouched throughout, x20..x28 the arguments).
@_silgen_name("swift_ipint_jspi_return")
@convention(preserve: "x19")
@_semantics("experimental.fp_lr_are_data")
@inline(never)
func ipintJSPIReturn(_ x20: UInt, _ x21: UInt, _ x22: UInt, _ x23: UInt, _ x24: UInt, _ x25: UInt, _ x26: UInt,
                     _ x27: UInt, _ x28: UInt) {
#if IPINT_JSPI_NEG5
  IPIntRegs.trap()
#endif
  let frame = IPIntRegs.fp()
  let callerFP = jspiLoad(frame), returnPC = jspiLoad(frame &+ 8)
  IPIntRegs.setSP(frame &+ 16)
  Builtin.writeFramePointer(callerFP._builtinWordValue)
  Builtin.writeLinkRegister(returnPC._builtinWordValue)
  become ipintJSPIRetStub(x20, x21, x22, x23, x24, x25, x26, x27, x28, 0)
}

// sp = the pushed slot (the VM entry frame's buffer address). Every callee save from that buffer, sp = target, then
// functionEpilogue and ret: return from the frame at target with x0 = 0.
@_silgen_name("swift_ipint_jspi_teleport")
@convention(preserve: "x19")
@_semantics("experimental.fp_lr_are_data")
@inline(never)
func ipintJSPITeleport(_ target: UInt) {
#if IPINT_JSPI_NEG4
  IPIntRegs.trap()
#endif
#if IPINT_JSPI_NEG3
  // Every GPR callee save rotated by one slot.
  let entryBuffer = jspiLoad(IPIntRegs.sp()) &+ 8
  let x28 = jspiLoad(entryBuffer &- 8)
#else
  let entryBuffer = jspiLoad(IPIntRegs.sp())
  let x28 = jspiLoad(entryBuffer &+ 72)
#endif
  let x19 = jspiLoad(entryBuffer)
  let x20 = jspiLoad(entryBuffer &+ 8), x21 = jspiLoad(entryBuffer &+ 16), x22 = jspiLoad(entryBuffer &+ 24)
  let x23 = jspiLoad(entryBuffer &+ 32), x24 = jspiLoad(entryBuffer &+ 40)
  let x25 = jspiLoad(entryBuffer &+ 48), x26 = jspiLoad(entryBuffer &+ 56)
  let x27 = jspiLoad(entryBuffer &+ 64)
#if IPINT_JSPI_NEG3
  Builtin.loadD8ToD15(jspiRawPointer(entryBuffer &- 8 &+ jspiBufferFPROffset))
#else
  Builtin.loadD8ToD15(jspiRawPointer(entryBuffer &+ jspiBufferFPROffset))
#endif
  Builtin.writeX19(x19._builtinWordValue)
  let callerFP = jspiLoad(target), returnPC = jspiLoad(target &+ 8)
  IPIntRegs.setSP(target &+ 16)
  Builtin.writeFramePointer(callerFP._builtinWordValue)
  Builtin.writeLinkRegister(returnPC._builtinWordValue)
  become ipintJSPIRetStub(x20, x21, x22, x23, x24, x25, x26, x27, x28, 0)
}

// MARK: - The pinball handlers

// pinballHandlerFulfillFunction / pinballHandlerRejectFunction (InPlaceInterpreter.asm): the host functions of the
// fulfill and reject handlers of a suspension promise (PinballCompletion.cpp), so C-ABI functions, written as the
// entry above is. Each implants the evacuated slice of Wasm frames below a sentinel frame (a VM entry frame) and
// returns into it (fulfill) or throws into it (reject); the slice's last frame returns into the sentinel, whose
// return code (exit_implanted_slice) spills the result registers and returns from the sentinel into the handler.
//
// The asm holds the evacuated code's callee saves in their registers across its calls (into C++ and into its own
// .jspi_execute_evacuated_slice), which Swift cannot express (t4/96). Restructured so that no callee save is held
// across an ordinary call by Swift: x19 and d8..d15 are written once (Builtin.writeX19 / loadD8ToD15), then only
// kept (-aarch64-preserve-none-keep-x19 makes x19 callee-saved in every piece; d8..d15 are never named, and the
// C++ preserves both); x20..x28 are values carried from piece to piece as preserve_none parameters 1..9, into the
// return stub that enters the slice. The sentinel's return PC, the asm's return location after `call
// .jspi_execute_evacuated_slice` / `.jspi_unwind_current_slice`, is the address of a frameless Swift function
// (swift_ipint_pinball_{fulfill,reject}_resume) that finds the context at sp, as the asm does.
//
// The context (PinballHandlerContext, 384 bytes) sits right below the handler's frame record; the sentinel's frame
// record right below the context, its VMEntryRecord (0xb0) below that; then the slice's space (sliceByteSize), the
// arguments buffer's address twice and the return frame (fulfill) or the pretend throwing frame (reject).
//
// The pieces:
// - pinballHandlerFulfillFunction / pinballHandlerRejectFunction (frameless; the C symbols, the asm labels are
//   =drop): the frame record, the context, the caller's callee saves into context.handlerCalleeSaves;
// - swift_ipint_pinball_{fulfill,reject}_init_call (ordinary): pinballHandlerInitContextFor{Fulfill,Reject};
// - swift_ipint_pinball_{fulfill,reject}_enter (frameless): restoreCalleeSavesFromBuffer(evacuatedCalleeSaves):
//   x19 and d8..d15 written, x20..x28 loaded as arguments;
// - swift_ipint_pinball_execute_slice / swift_ipint_pinball_unwind_slice (frameless): the sentinel (return PC = the
//   resume function), populateSentinelVMEntryRecord, prepareImplantationCall (its stack check against x19's soft
//   stack limit: on overflow restoreSentinelVMEntryRecordAndReturnWithStackOverflow, then the resume function), the
//   arguments buffer's address twice, the return frame / the pretend throwing frame;
// - swift_ipint_pinball_implant_call / swift_ipint_pinball_unwind_implant_call (ordinary): pinballHandlerImplantSlice;
// - swift_ipint_pinball_enter_slice (frameless, the q3_tail shape): x0..x7 / d0..d7 from the arguments buffer, the
//   return frame popped (fp / lr = Wasm frame 0's), and the return stub swift_ipint_wasm_ret_stub, which returns into
//   Wasm frame 0 with x20..x28 as carried;
// - swift_ipint_pinball_unwind_throw (frameless) and swift_ipint_pinball_unwind_call (ordinary): reject's
//   VM::m_exception = context.exception, then the asm's wasm_unwind_from_slow_path_trampoline: the callee saves into
//   the sentinel's buffer, slow_path_wasm_unwind_exception, jumpToException (to the handler with x20..x28 as carried);
// - swift_ipint_jspi_exit_implanted_slice (frameless; the asm label exit_implanted_slice, whose address C++ hands
//   out as the sentinel's return PC, stays and branches to it, =resume): x0..x7 / d0..d7 into context.arguments, the
//   VM's top frames back from the sentinel's record, the sentinel popped, and a bare `ret`
//   (swift_ipint_return_stub_void with x20..x28 as they came) into the resume function;
// - swift_ipint_pinball_fulfill_resume (frameless): on stackOverflowDetected, swift_ipint_pinball_stack_overflow_call;
//   else swift_ipint_pinball_continue_call (ordinary): pinballHandlerFulfillFunctionContinue, true: the next slice
//   (execute_slice, with x20..x28 as the last slice left them, as the asm's registers were), false: return
//   context.arguments[0];
// - swift_ipint_pinball_reject_resume (frameless): stack overflow as above, else swift_ipint_pinball_finish_reject_call
//   (ordinary): pinballHandlerFinishReject, return 0;
// - swift_ipint_pinball_stack_overflow_call (ordinary): pinballHandlerRejectWithStackOverflow, return 0;
// - swift_ipint_pinball_return (frameless): restoreCalleeSavesFromBuffer(handlerCalleeSaves) (x19 / d8..d15 written,
//   x20..x28 the stub's arguments), the handler's frame popped, x0 = the result, swift_ipint_jspi_ret_stub.
// None is in __swift_ipint (they write sp / x29 / x30 / x19). ARM64 only, as above (the asm's ARM64E gate jumps,
// Gate::returnFromLLInt and the exception handler gate, are not ported).
//
// Negative controls (-D IPINT_PINBALL_NEG<k>; JSTests/wasm/stress/jspi-pinball-slices.js): 1 = the slice entered with
// x0 = the resolved value + 2 (an int32 JSValue stays one, off by 2), 2 = exit_implanted_slice does not store x0 (the
// promise resolves with the stale arguments[0]), 3 = x23 / x24 swapped when loading the evacuated callee saves, 4 =
// d8..d15 not loaded (the slice runs with the handler's), 5 = a trap on the implantation's stack overflow, 6 = x23 /
// x24 swapped in the sentinel buffer the rejection's unwind fills, 7 = a trap on the rejection's throw. The test's own
// asserts catch 1 and 2 in every run line, 3, 4 and 6 in its tier-up line (an optimized caller's live values); 5 and
// 7 trap in every line.

typealias IPIntPinballHandler = @convention(preserve: "x19") @convention(thin) (UInt, UInt, UInt, UInt, UInt, UInt,
    UInt, UInt, UInt) -> Void

@inline(always) private func pinballHandlerTarget(_ address: UInt) -> IPIntPinballHandler {
  unsafe unsafeBitCast(address, to: IPIntPinballHandler.self)
}

@inline(always) private func jspiLoadDouble(_ address: UInt) -> Double {
  unsafe UnsafeRawPointer(Builtin.inttoptr_Word(address._builtinWordValue)).load(as: Double.self)
}

@inline(always) private func jspiStoreDouble(_ address: UInt, _ value: Double) {
  unsafe UnsafeMutableRawPointer(Builtin.inttoptr_Word(address._builtinWordValue))
    .storeBytes(of: value, as: Double.self)
}

@inline(always) private func jspiStore32(_ address: UInt, _ value: UInt32) {
  unsafe UnsafeMutableRawPointer(Builtin.inttoptr_Word(address._builtinWordValue))
    .storeBytes(of: value, as: UInt32.self)
}

private let pinballContextSize: UInt = (UInt(IPINT_PINBALL_CONTEXT_SIZE) &+ 15) & ~15
private let pinballArgumentFPROffset: UInt = 64

// The handler's frame record and context; the caller's callee saves into context.handlerCalleeSaves
// (copyCalleeSavesToBuffer). Returns the context (= sp).
@inline(always) private func pinballEntry(_ x20: UInt, _ x21: UInt, _ x22: UInt, _ x23: UInt, _ x24: UInt,
                                          _ x25: UInt, _ x26: UInt, _ x27: UInt, _ x28: UInt) -> UInt {
  let callerFP = IPIntRegs.fp()
  let returnPC = UInt(Builtin.readLinkRegister())
  let frame = IPIntRegs.sp() &- 16
  IPIntRegs.setSP(frame)
  jspiStore(frame, callerFP)
  jspiStore(frame &+ 8, returnPC)
  Builtin.writeFramePointer(frame._builtinWordValue)
  IPIntRegs.setSP(frame &- pinballContextSize)
  // Read back, so the stores below address from it (positive offsets, paired) rather than from the entry's sp.
  let ctx = IPIntRegs.sp()
  let saves = ctx &+ UInt(IPINT_PINBALL_CONTEXT_HANDLER_CALLEE_SAVES)
  jspiStore(saves, IPIntRegs.instance())
  jspiStore(saves &+ 8, x20)
  jspiStore(saves &+ 16, x21)
  jspiStore(saves &+ 24, x22)
  jspiStore(saves &+ 32, x23)
  jspiStore(saves &+ 40, x24)
  jspiStore(saves &+ 48, x25)
  jspiStore(saves &+ 56, x26)
  jspiStore(saves &+ 64, x27)
  jspiStore(saves &+ 72, x28)
  Builtin.storeD8ToD15(jspiRawPointer(saves &+ jspiBufferFPROffset))
  return ctx
}

// The sentinel (functionPrologue with the resume function as its return PC, sp = ctx, fp = the handler's frame), its
// VMEntryRecord (populateSentinelVMEntryRecord) and prepareImplantationCall's stack check. Returns the implantation
// base, or 0 when the slice does not fit: then the record is undone and context.stackOverflowDetected set
// (restoreSentinelVMEntryRecordAndReturnWithStackOverflow), the sentinel popped (sp = ctx, fp = the handler's frame),
// and the caller enters the resume function directly.
@inline(always) private func pinballSentinel(_ ctx: UInt, _ resume: UInt) -> UInt {
  let sentinel = ctx &- 16
  IPIntRegs.setSP(sentinel)
  jspiStore(sentinel, IPIntRegs.fp())
  jspiStore(sentinel &+ 8, resume)
  Builtin.writeFramePointer(sentinel._builtinWordValue)
  let record = sentinel &- UInt(bitPattern: LLINT_VM_ENTRY_RECORD_SIZE)
  IPIntRegs.setSP(record)
  let vm = jspiLoad(ctx &+ UInt(IPINT_PINBALL_CONTEXT_VM))
  jspiStore(record &+ UInt(bitPattern: LLINT_VM_ENTRY_RECORD_VM), vm)
  jspiStore(record &+ UInt(bitPattern: LLINT_VM_ENTRY_RECORD_CONTEXT), 0)
  jspiStore(record &+ UInt(bitPattern: LLINT_VM_ENTRY_RECORD_PREV_TOP_CALL_FRAME),
            jspiLoad(vm &+ UInt(bitPattern: LLINT_VM_TOP_CALL_FRAME)))
  jspiStore(record &+ UInt(bitPattern: LLINT_VM_ENTRY_RECORD_PREV_TOP_ENTRY_FRAME),
            jspiLoad(vm &+ UInt(bitPattern: LLINT_VM_TOP_ENTRY_FRAME)))
  jspiStore(vm &+ UInt(bitPattern: LLINT_VM_TOP_ENTRY_FRAME), sentinel)
  jspiStore(vm &+ UInt(bitPattern: LLINT_VM_TOP_CALL_FRAME), 0)
  // sliceByteSize is stack-aligned by construction.
  let base = record &- jspiLoad(ctx &+ UInt(IPINT_PINBALL_CONTEXT_SLICE_BYTE_SIZE))
  let limit = jspiLoad(IPIntRegs.instance() &+ UInt(IPINT_INSTANCE_SOFT_STACK_LIMIT_OFFSET))
  if _slowPath(base <= limit) {
    jspiStore(vm &+ UInt(bitPattern: LLINT_VM_TOP_CALL_FRAME),
              jspiLoad(record &+ UInt(bitPattern: LLINT_VM_ENTRY_RECORD_PREV_TOP_CALL_FRAME)))
    jspiStore(vm &+ UInt(bitPattern: LLINT_VM_TOP_ENTRY_FRAME),
              jspiLoad(record &+ UInt(bitPattern: LLINT_VM_ENTRY_RECORD_PREV_TOP_ENTRY_FRAME)))
    jspiStore(ctx &+ UInt(IPINT_PINBALL_CONTEXT_STACK_OVERFLOW_DETECTED), 1)
    let handlerFrame = jspiLoad(sentinel)
    IPIntRegs.setSP(ctx)
    Builtin.writeFramePointer(handlerFrame._builtinWordValue)
    return 0
  }
  IPIntRegs.setSP(base)
  return base
}

// restoreCalleeSavesFromBuffer(context.evacuatedCalleeSaves): x19 and d8..d15 written here, x20..x28 returned.
@inline(always) private func pinballEvacuatedCalleeSaves(_ ctx: UInt)
    -> (UInt, UInt, UInt, UInt, UInt, UInt, UInt, UInt, UInt) {
  let saves = jspiLoad(ctx &+ UInt(IPINT_PINBALL_CONTEXT_EVACUATED_CALLEE_SAVES))
#if !IPINT_PINBALL_NEG4
  Builtin.loadD8ToD15(jspiRawPointer(saves &+ jspiBufferFPROffset))
#endif
  Builtin.writeX19(jspiLoad(saves)._builtinWordValue)
#if IPINT_PINBALL_NEG3
  return (jspiLoad(saves &+ 8), jspiLoad(saves &+ 16), jspiLoad(saves &+ 24), jspiLoad(saves &+ 40),
          jspiLoad(saves &+ 32), jspiLoad(saves &+ 48), jspiLoad(saves &+ 56), jspiLoad(saves &+ 64),
          jspiLoad(saves &+ 72))
#else
  return (jspiLoad(saves &+ 8), jspiLoad(saves &+ 16), jspiLoad(saves &+ 24), jspiLoad(saves &+ 32),
          jspiLoad(saves &+ 40), jspiLoad(saves &+ 48), jspiLoad(saves &+ 56), jspiLoad(saves &+ 64),
          jspiLoad(saves &+ 72))
#endif
}

// MARK: Fulfill

@_silgen_name("pinballHandlerFulfillFunction")
@convention(preserve: "x19")
@_semantics("experimental.fp_lr_are_data")
@inline(never)
func ipintPinballHandlerFulfillFunction(_ x20: UInt, _ x21: UInt, _ x22: UInt, _ x23: UInt, _ x24: UInt,
                                        _ x25: UInt, _ x26: UInt, _ x27: UInt, _ x28: UInt,
                                        _ globalObject: UInt, _ callFrame: UInt) {
  let ctx = pinballEntry(x20, x21, x22, x23, x24, x25, x26, x27, x28)
  become ipintPinballFulfillInitCall(globalObject, callFrame, ctx)
}

@_silgen_name("swift_ipint_pinball_fulfill_init_call")
@convention(preserve: "x19")
@inline(never)
func ipintPinballFulfillInitCall(_ globalObject: UInt, _ callFrame: UInt, _ ctx: UInt) {
  pinballHandlerInitContextForFulfill(ipintCPointer(globalObject), ipintCPointer(callFrame), ipintCPointer(ctx))
  become ipintPinballFulfillEnter(ctx)
}

@_silgen_name("swift_ipint_pinball_fulfill_enter")
@convention(preserve: "x19")
@_semantics("experimental.fp_lr_are_data")
@inline(never)
func ipintPinballFulfillEnter(_ ctx: UInt) {
  let (x20, x21, x22, x23, x24, x25, x26, x27, x28) = pinballEvacuatedCalleeSaves(ctx)
  become ipintPinballExecuteSlice(x20, x21, x22, x23, x24, x25, x26, x27, x28, ctx)
}

// .jspi_execute_evacuated_slice up to the call: sp = ctx, fp = the handler's frame.
@_silgen_name("swift_ipint_pinball_execute_slice")
@convention(preserve: "x19")
@_semantics("experimental.fp_lr_are_data")
@inline(never)
func ipintPinballExecuteSlice(_ x20: UInt, _ x21: UInt, _ x22: UInt, _ x23: UInt, _ x24: UInt, _ x25: UInt,
                              _ x26: UInt, _ x27: UInt, _ x28: UInt, _ ctx: UInt) {
  let base = pinballSentinel(ctx, swift_ipint_pinball_fulfill_resume_address())
  if _slowPath(base == 0) {
#if IPINT_PINBALL_NEG5
    IPIntRegs.trap()
#endif
    become ipintPinballFulfillResume(x20, x21, x22, x23, x24, x25, x26, x27, x28)
  }
  // The arguments buffer's address, twice (the asm's `push ws0, ws0`).
  let slot = base &- 16
  IPIntRegs.setSP(slot)
  jspiStore(slot, ctx &+ UInt(IPINT_PINBALL_CONTEXT_ARGUMENTS))
  jspiStore(slot &+ 8, ctx &+ UInt(IPINT_PINBALL_CONTEXT_ARGUMENTS))
  // createArtificialFrame: the return frame, its caller the sentinel until the implant sets it.
  let sentinel = IPIntRegs.fp()
  let frame = slot &- 16
  IPIntRegs.setSP(frame)
  jspiStore(frame, sentinel)
  Builtin.writeFramePointer(frame._builtinWordValue)
  become ipintPinballImplantCall(x20, x21, x22, x23, x24, x25, x26, x27, x28, ctx, base, sentinel, frame)
}

@_silgen_name("swift_ipint_pinball_implant_call")
@convention(preserve: "x19")
@inline(never)
func ipintPinballImplantCall(_ x20: UInt, _ x21: UInt, _ x22: UInt, _ x23: UInt, _ x24: UInt, _ x25: UInt,
                             _ x26: UInt, _ x27: UInt, _ x28: UInt, _ ctx: UInt, _ base: UInt, _ sentinel: UInt,
                             _ frame: UInt) {
  pinballHandlerImplantSlice(ipintCPointer(ctx), ipintCPointer(base), ipintCPointer(sentinel), ipintCPointer(frame))
  become ipintPinballEnterSlice(x20, x21, x22, x23, x24, x25, x26, x27, x28)
}

// fp = sp = the return frame, whose caller / return PC the implant set (Wasm frame 0); the arguments buffer's address
// right above it. loadAllArgumentRegisters, functionEpilogue, ret.
@_silgen_name("swift_ipint_pinball_enter_slice")
@convention(preserve: "x19")
@_semantics("experimental.fp_lr_are_data")
@inline(never)
func ipintPinballEnterSlice(_ x20: UInt, _ x21: UInt, _ x22: UInt, _ x23: UInt, _ x24: UInt, _ x25: UInt,
                            _ x26: UInt, _ x27: UInt, _ x28: UInt) {
  let frame = IPIntRegs.fp()
  let args = jspiLoad(frame &+ 16)
  let fargs = args &+ pinballArgumentFPROffset
#if IPINT_PINBALL_NEG1
  let r0 = jspiLoad(args) &+ 2
#else
  let r0 = jspiLoad(args)
#endif
  let r1 = jspiLoad(args &+ 8), r2 = jspiLoad(args &+ 16), r3 = jspiLoad(args &+ 24)
  let r4 = jspiLoad(args &+ 32), r5 = jspiLoad(args &+ 40), r6 = jspiLoad(args &+ 48), r7 = jspiLoad(args &+ 56)
  let f0 = jspiLoadDouble(fargs), f1 = jspiLoadDouble(fargs &+ 8), f2 = jspiLoadDouble(fargs &+ 16)
  let f3 = jspiLoadDouble(fargs &+ 24), f4 = jspiLoadDouble(fargs &+ 32), f5 = jspiLoadDouble(fargs &+ 40)
  let f6 = jspiLoadDouble(fargs &+ 48), f7 = jspiLoadDouble(fargs &+ 56)
  let callerFP = jspiLoad(frame), returnPC = jspiLoad(frame &+ 8)
  IPIntRegs.setSP(frame &+ 16)
  Builtin.writeFramePointer(callerFP._builtinWordValue)
  Builtin.writeLinkRegister(returnPC._builtinWordValue)
  become ipintWasmRetStub(x20, x21, x22, x23, x24, x25, x26, x27, x28, r0, r1, r2, r3, r4, r5, r6, r7,
                          f0, f1, f2, f3, f4, f5, f6, f7)
}

// The sentinel's return point: entered by a `ret` with sp = ctx, fp = the handler's frame, x20..x28 / x19 / d8..d15
// as the slice (or the uncaught-exception return, or the stack-overflow path) left them.
@_silgen_name("swift_ipint_pinball_fulfill_resume")
@convention(preserve: "x19")
@inline(never)
func ipintPinballFulfillResume(_ x20: UInt, _ x21: UInt, _ x22: UInt, _ x23: UInt, _ x24: UInt, _ x25: UInt,
                               _ x26: UInt, _ x27: UInt, _ x28: UInt) {
  let ctx = IPIntRegs.sp()
  if _slowPath(jspiLoad(ctx &+ UInt(IPINT_PINBALL_CONTEXT_STACK_OVERFLOW_DETECTED)) != 0) {
    become ipintPinballStackOverflowCall(ctx)
  }
  become ipintPinballContinueCall(x20, x21, x22, x23, x24, x25, x26, x27, x28, ctx)
}

@_silgen_name("swift_ipint_pinball_continue_call")
@convention(preserve: "x19")
@inline(never)
func ipintPinballContinueCall(_ x20: UInt, _ x21: UInt, _ x22: UInt, _ x23: UInt, _ x24: UInt, _ x25: UInt,
                              _ x26: UInt, _ x27: UInt, _ x28: UInt, _ ctx: UInt) {
  if pinballHandlerFulfillFunctionContinue(ipintCPointer(ctx)) != 0 {
    become ipintPinballExecuteSlice(x20, x21, x22, x23, x24, x25, x26, x27, x28, ctx)
  }
  // Done: the first Wasm argument is the return value.
  become ipintPinballReturn(jspiLoad(ctx &+ UInt(IPINT_PINBALL_CONTEXT_ARGUMENTS)))
}

@_silgen_name("swift_ipint_pinball_stack_overflow_call")
@convention(preserve: "x19")
@inline(never)
func ipintPinballStackOverflowCall(_ ctx: UInt) {
  pinballHandlerRejectWithStackOverflow(ipintCPointer(ctx))
  become ipintPinballReturn(0)
}

// fp = the handler's frame, the context below it: restoreCalleeSavesFromBuffer(handlerCalleeSaves), move cfr, sp,
// functionEpilogue, ret with x0 = result.
@_silgen_name("swift_ipint_pinball_return")
@convention(preserve: "x19")
@_semantics("experimental.fp_lr_are_data")
@inline(never)
func ipintPinballReturn(_ result: UInt) {
  let frame = IPIntRegs.fp()
  let saves = frame &- pinballContextSize &+ UInt(IPINT_PINBALL_CONTEXT_HANDLER_CALLEE_SAVES)
  let x20 = jspiLoad(saves &+ 8), x21 = jspiLoad(saves &+ 16), x22 = jspiLoad(saves &+ 24)
  let x23 = jspiLoad(saves &+ 32), x24 = jspiLoad(saves &+ 40), x25 = jspiLoad(saves &+ 48)
  let x26 = jspiLoad(saves &+ 56), x27 = jspiLoad(saves &+ 64), x28 = jspiLoad(saves &+ 72)
  Builtin.loadD8ToD15(jspiRawPointer(saves &+ jspiBufferFPROffset))
  Builtin.writeX19(jspiLoad(saves)._builtinWordValue)
  let callerFP = jspiLoad(frame), returnPC = jspiLoad(frame &+ 8)
  IPIntRegs.setSP(frame &+ 16)
  Builtin.writeFramePointer(callerFP._builtinWordValue)
  Builtin.writeLinkRegister(returnPC._builtinWordValue)
  become ipintJSPIRetStub(x20, x21, x22, x23, x24, x25, x26, x27, x28, result)
}

// MARK: The sentinel's return code

// exit_implanted_slice: entered by the slice's last frame's return, with fp = the sentinel and the results in
// x0..x7 / d0..d7.
@_silgen_name("swift_ipint_jspi_exit_implanted_slice")
@convention(preserve: "x19")
@_semantics("experimental.fp_lr_are_data")
@inline(never)
func ipintJSPIExitImplantedSlice(_ x20: UInt, _ x21: UInt, _ x22: UInt, _ x23: UInt, _ x24: UInt, _ x25: UInt,
                                 _ x26: UInt, _ x27: UInt, _ x28: UInt,
                                 _ r0: UInt, _ r1: UInt, _ r2: UInt, _ r3: UInt, _ r4: UInt, _ r5: UInt, _ r6: UInt,
                                 _ r7: UInt,
                                 _ f0: Double, _ f1: Double, _ f2: Double, _ f3: Double, _ f4: Double, _ f5: Double,
                                 _ f6: Double, _ f7: Double) {
  let sentinel = IPIntRegs.fp()
  let args = sentinel &+ 16 &+ UInt(IPINT_PINBALL_CONTEXT_ARGUMENTS)
  let fargs = args &+ pinballArgumentFPROffset
#if !IPINT_PINBALL_NEG2
  jspiStore(args, r0)
#endif
  jspiStore(args &+ 8, r1); jspiStore(args &+ 16, r2); jspiStore(args &+ 24, r3)
  jspiStore(args &+ 32, r4); jspiStore(args &+ 40, r5); jspiStore(args &+ 48, r6); jspiStore(args &+ 56, r7)
  jspiStoreDouble(fargs, f0); jspiStoreDouble(fargs &+ 8, f1); jspiStoreDouble(fargs &+ 16, f2)
  jspiStoreDouble(fargs &+ 24, f3); jspiStoreDouble(fargs &+ 32, f4); jspiStoreDouble(fargs &+ 40, f5)
  jspiStoreDouble(fargs &+ 48, f6); jspiStoreDouble(fargs &+ 56, f7)
  let record = sentinel &- UInt(bitPattern: LLINT_VM_ENTRY_RECORD_SIZE)
  let vm = jspiLoad(record &+ UInt(bitPattern: LLINT_VM_ENTRY_RECORD_VM))
  jspiStore(vm &+ UInt(bitPattern: LLINT_VM_TOP_CALL_FRAME),
            jspiLoad(record &+ UInt(bitPattern: LLINT_VM_ENTRY_RECORD_PREV_TOP_CALL_FRAME)))
  jspiStore(vm &+ UInt(bitPattern: LLINT_VM_TOP_ENTRY_FRAME),
            jspiLoad(record &+ UInt(bitPattern: LLINT_VM_ENTRY_RECORD_PREV_TOP_ENTRY_FRAME)))
  let callerFP = jspiLoad(sentinel), returnPC = jspiLoad(sentinel &+ 8)
  IPIntRegs.setSP(sentinel &+ 16)
  Builtin.writeFramePointer(callerFP._builtinWordValue)
  Builtin.writeLinkRegister(returnPC._builtinWordValue)
  become ipintReturnStubVoid(x20, x21, x22, x23, x24, x25, x26, x27, x28)
}

// MARK: Reject

@_silgen_name("pinballHandlerRejectFunction")
@convention(preserve: "x19")
@_semantics("experimental.fp_lr_are_data")
@inline(never)
func ipintPinballHandlerRejectFunction(_ x20: UInt, _ x21: UInt, _ x22: UInt, _ x23: UInt, _ x24: UInt,
                                       _ x25: UInt, _ x26: UInt, _ x27: UInt, _ x28: UInt,
                                       _ globalObject: UInt, _ callFrame: UInt) {
  let ctx = pinballEntry(x20, x21, x22, x23, x24, x25, x26, x27, x28)
  become ipintPinballRejectInitCall(globalObject, callFrame, ctx)
}

@_silgen_name("swift_ipint_pinball_reject_init_call")
@convention(preserve: "x19")
@inline(never)
func ipintPinballRejectInitCall(_ globalObject: UInt, _ callFrame: UInt, _ ctx: UInt) {
  pinballHandlerInitContextForReject(ipintCPointer(globalObject), ipintCPointer(callFrame), ipintCPointer(ctx))
  become ipintPinballRejectEnter(ctx)
}

@_silgen_name("swift_ipint_pinball_reject_enter")
@convention(preserve: "x19")
@_semantics("experimental.fp_lr_are_data")
@inline(never)
func ipintPinballRejectEnter(_ ctx: UInt) {
  let (x20, x21, x22, x23, x24, x25, x26, x27, x28) = pinballEvacuatedCalleeSaves(ctx)
  become ipintPinballUnwindSlice(x20, x21, x22, x23, x24, x25, x26, x27, x28, ctx)
}

// .jspi_unwind_current_slice up to the implant: the pretend throwing frame (a zombie callee, a null CodeBlock, no
// arguments; its |this| slot holds the context across the call, as the asm's does).
@_silgen_name("swift_ipint_pinball_unwind_slice")
@convention(preserve: "x19")
@_semantics("experimental.fp_lr_are_data")
@inline(never)
func ipintPinballUnwindSlice(_ x20: UInt, _ x21: UInt, _ x22: UInt, _ x23: UInt, _ x24: UInt, _ x25: UInt,
                             _ x26: UInt, _ x27: UInt, _ x28: UInt, _ ctx: UInt) {
  let base = pinballSentinel(ctx, swift_ipint_pinball_reject_resume_address())
  if _slowPath(base == 0) {
#if IPINT_PINBALL_NEG5
    IPIntRegs.trap()
#endif
    become ipintPinballRejectResume(x20, x21, x22, x23, x24, x25, x26, x27, x28)
  }
  let sentinel = IPIntRegs.fp()
  // subp 4 * MachineRegisterSize, sp; createArtificialFrame.
  let frame = base &- 32 &- 16
  IPIntRegs.setSP(frame)
  jspiStore(frame, sentinel)
  Builtin.writeFramePointer(frame._builtinWordValue)
  jspiStore(frame &+ UInt(bitPattern: LLINT_CALL_FRAME_CODE_BLOCK_SLOT), 0)
  jspiStore(frame &+ UInt(bitPattern: LLINT_CALL_FRAME_CALLEE_SLOT),
            jspiLoad(ctx &+ UInt(IPINT_PINBALL_CONTEXT_ZOMBIE_FRAME_CALLEE)))
  jspiStore(frame &+ UInt(IPINT_CALL_FRAME_ARGUMENT_COUNT_SLOT), 0)
  jspiStore(frame &+ UInt(IPINT_THIS_ARGUMENT_OFFSET), ctx)
  become ipintPinballUnwindImplantCall(x20, x21, x22, x23, x24, x25, x26, x27, x28, ctx, base, sentinel, frame)
}

@_silgen_name("swift_ipint_pinball_unwind_implant_call")
@convention(preserve: "x19")
@inline(never)
func ipintPinballUnwindImplantCall(_ x20: UInt, _ x21: UInt, _ x22: UInt, _ x23: UInt, _ x24: UInt, _ x25: UInt,
                                   _ x26: UInt, _ x27: UInt, _ x28: UInt, _ ctx: UInt, _ base: UInt,
                                   _ sentinel: UInt, _ frame: UInt) {
  pinballHandlerImplantSlice(ipintCPointer(ctx), ipintCPointer(base), ipintCPointer(sentinel), ipintCPointer(frame))
  become ipintPinballUnwindThrow(x20, x21, x22, x23, x24, x25, x26, x27, x28)
}

// fp = sp = the pretend throwing frame (the implant set its caller / return PC). The exception into the VM, then
// wasm_unwind_from_slow_path_trampoline: copyCalleeSavesToEntryFrameCalleeSavesBuffer (the sentinel's), CallSiteIndex
// 0, slow_path_wasm_unwind_exception(cfr, instance), jumpToException.
@_silgen_name("swift_ipint_pinball_unwind_throw")
@convention(preserve: "x19")
@inline(never)
func ipintPinballUnwindThrow(_ x20: UInt, _ x21: UInt, _ x22: UInt, _ x23: UInt, _ x24: UInt, _ x25: UInt,
                             _ x26: UInt, _ x27: UInt, _ x28: UInt) {
#if IPINT_PINBALL_NEG7
  IPIntRegs.trap()
#endif
  let frame = IPIntRegs.fp()
  let ctx = jspiLoad(frame &+ UInt(IPINT_THIS_ARGUMENT_OFFSET))
  jspiStore(frame &+ UInt(IPINT_THIS_ARGUMENT_OFFSET), 0)
  let instance = IPIntRegs.instance()
  let vm = jspiLoad(instance &+ UInt(IPINT_INSTANCE_VM_OFFSET))
  jspiStore(vm &+ UInt(bitPattern: LLINT_VM_EXCEPTION), jspiLoad(ctx &+ UInt(IPINT_PINBALL_CONTEXT_EXCEPTION)))
  let top = jspiLoad(vm &+ UInt(bitPattern: LLINT_VM_TOP_ENTRY_FRAME))
  let buffer = top &- UInt(bitPattern: LLINT_VM_ENTRY_RECORD_SIZE &- LLINT_VM_ENTRY_RECORD_CALLEE_SAVE_BUFFER)
  jspiStore(buffer, instance)
  jspiStore(buffer &+ 8, x20)
  jspiStore(buffer &+ 16, x21)
  jspiStore(buffer &+ 24, x22)
#if IPINT_PINBALL_NEG6
  jspiStore(buffer &+ 32, x24)
  jspiStore(buffer &+ 40, x23)
#else
  jspiStore(buffer &+ 32, x23)
  jspiStore(buffer &+ 40, x24)
#endif
  jspiStore(buffer &+ 48, x25)
  jspiStore(buffer &+ 56, x26)
  jspiStore(buffer &+ 64, x27)
  jspiStore(buffer &+ 72, x28)
  Builtin.storeD8ToD15(jspiRawPointer(buffer &+ jspiBufferFPROffset))
  jspiStore32(frame &+ UInt(bitPattern: LLINT_CALL_FRAME_CALL_SITE_INDEX_OFFSET), 0)
  become ipintPinballUnwindCall(x20, x21, x22, x23, x24, x25, x26, x27, x28, frame, instance)
}

@_silgen_name("swift_ipint_pinball_unwind_call")
@convention(preserve: "x19")
@inline(never)
func ipintPinballUnwindCall(_ x20: UInt, _ x21: UInt, _ x22: UInt, _ x23: UInt, _ x24: UInt, _ x25: UInt,
                            _ x26: UInt, _ x27: UInt, _ x28: UInt, _ frame: UInt, _ instance: UInt) {
  let handler = slow_path_wasm_unwind_exception(ipintCPointer(frame), ipintCPointer(instance))
  become pinballHandlerTarget(handler.raw)(x20, x21, x22, x23, x24, x25, x26, x27, x28)
}

@_silgen_name("swift_ipint_pinball_reject_resume")
@convention(preserve: "x19")
@inline(never)
func ipintPinballRejectResume(_ x20: UInt, _ x21: UInt, _ x22: UInt, _ x23: UInt, _ x24: UInt, _ x25: UInt,
                              _ x26: UInt, _ x27: UInt, _ x28: UInt) {
  let ctx = IPIntRegs.sp()
  if _slowPath(jspiLoad(ctx &+ UInt(IPINT_PINBALL_CONTEXT_STACK_OVERFLOW_DETECTED)) != 0) {
    become ipintPinballStackOverflowCall(ctx)
  }
  become ipintPinballFinishRejectCall(ctx)
}

@_silgen_name("swift_ipint_pinball_finish_reject_call")
@convention(preserve: "x19")
@inline(never)
func ipintPinballFinishRejectCall(_ ctx: UInt) {
  pinballHandlerFinishReject(ipintCPointer(ctx))
  become ipintPinballReturn(0)
}

#endif
