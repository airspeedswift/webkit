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

#endif
