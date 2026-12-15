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

// vmEntryToJavaScript / vmEntryToNative, the C++ -> JS boundary.

// ---------------------------------------------------------------------------
// vmEntry (the C++ -> JS boundary; gated out with -D LLINT_ASM_VMENTRY when linking a non-compiled-out base).
import SwiftLLIntViews

#if !LLINT_ASM_VMENTRY

@unsafe @inline(always)
func vmEntryBuildFrameFixed(_ n: Int, _ fp: UInt, _ vm: UInt, _ codeBlock: UInt, _ callee: UInt, _ thisVal: UInt,
               _ arg0: UInt, _ arg1: UInt) -> UInt {
#if LLINT_PROBE_VM_ENTRY_FIXED
  if vm != 0x7fff_ffff { LLIntRegs.trap() }
#endif
  return unsafe LLIntFrameOps.buildVMFixedFrame(n, fp, vm, codeBlock, callee, thisVal, arg0, arg1)
}

@_silgen_name("vmEntryToJavaScript")
@convention(preserve: "x19-x24,d8-d15")
@_semantics("experimental.fp_lr_are_data")
@inline(never)
func llintVMEntryToJavaScript(_ a25: MetadataTable?, _ a26: BytecodePtr?, _ a27: UInt64, _ a28: UInt64,
    _ entry: UInt, _ vm: UInt, _ proto: UInt) {
#if LLINT_PROBE_VM_ENTRY_TO_JS
  if vm != 0x7fff_ffff { LLIntRegs.trap() }
#endif
  let fp = unsafe LLIntFrameOps.enterVMRecord(vm, LLIntFrameOps.protoContext(proto))
  guard let frame = unsafe LLIntFrameOps.buildVMFrame(fp, vm, proto) else {
    become llintVMEntryStackOverflow(a25, a26, a27, a28, vm, proto)
  }
  unsafe LLIntRegs.setSP(frame &+ 16)
  unsafe LLIntRegs.vmEntryCallReturningTo(entry, llintVMEntryReturn, a25, a26, a27, a28, entry, vm, proto)
}

@_silgen_name("vmEntryToNative")
@convention(preserve: "x19-x24,d8-d15")
@_semantics("experimental.fp_lr_are_data")
@inline(never)
func llintVMEntryToNative(_ a25: MetadataTable?, _ a26: BytecodePtr?, _ a27: UInt64, _ a28: UInt64,
    _ function: UInt, _ vm: UInt, _ proto: UInt) {
#if LLINT_PROBE_VM_ENTRY_TO_NATIVE
  if vm != 0x7fff_ffff { LLIntRegs.trap() }
#endif
  let fp = unsafe LLIntFrameOps.enterVMRecord(vm, LLIntFrameOps.protoContext(proto))
  guard let frame = unsafe LLIntFrameOps.buildVMFrame(fp, vm, proto) else {
    become llintVMEntryStackOverflow(a25, a26, a27, a28, vm, proto)
  }
  unsafe LLIntFrameOps.setHostCalleeFrameRecord(frame, callerFP: fp)
  let globalObject = unsafe LLIntFrameOps.protoGlobalObject(proto)
  unsafe LLIntRegs.vmEntryCallReturningTo(function, llintVMEntryReturn, a25, a26, a27, a28, globalObject, frame, proto)
}

@_silgen_name("vmEntryToJavaScriptWith0Arguments")
@convention(preserve: "x19-x24,d8-d15")
@_semantics("experimental.fp_lr_are_data")
@inline(never)
func llintVMEntryToJavaScriptWith0Arguments(_ a25: MetadataTable?, _ a26: BytecodePtr?, _ a27: UInt64, _ a28: UInt64,
    _ entry: UInt, _ vm: UInt, _ codeBlock: UInt, _ callee: UInt, _ thisVal: UInt, _ context: UInt, _ arg0: UInt,
    _ arg1: UInt) {
  let fp = unsafe LLIntFrameOps.enterVMRecord(vm, context)
  let frame = unsafe vmEntryBuildFrameFixed(0, fp, vm, codeBlock, callee, thisVal, arg0, arg1)
  unsafe LLIntRegs.setSP(frame &+ 16)
  unsafe LLIntRegs.vmEntryCallReturningTo(entry, llintVMEntryReturn, a25, a26, a27, a28, entry, vm, codeBlock)
}

@_silgen_name("vmEntryToJavaScriptWith1Arguments")
@convention(preserve: "x19-x24,d8-d15")
@_semantics("experimental.fp_lr_are_data")
@inline(never)
func llintVMEntryToJavaScriptWith1Arguments(_ a25: MetadataTable?, _ a26: BytecodePtr?, _ a27: UInt64, _ a28: UInt64,
    _ entry: UInt, _ vm: UInt, _ codeBlock: UInt, _ callee: UInt, _ thisVal: UInt, _ context: UInt, _ arg0: UInt,
    _ arg1: UInt) {
  let fp = unsafe LLIntFrameOps.enterVMRecord(vm, context)
  let frame = unsafe vmEntryBuildFrameFixed(1, fp, vm, codeBlock, callee, thisVal, arg0, arg1)
  unsafe LLIntRegs.setSP(frame &+ 16)
  unsafe LLIntRegs.vmEntryCallReturningTo(entry, llintVMEntryReturn, a25, a26, a27, a28, entry, vm, codeBlock)
}

@_silgen_name("vmEntryToJavaScriptWith2Arguments")
@convention(preserve: "x19-x24,d8-d15")
@_semantics("experimental.fp_lr_are_data")
@inline(never)
func llintVMEntryToJavaScriptWith2Arguments(_ a25: MetadataTable?, _ a26: BytecodePtr?, _ a27: UInt64, _ a28: UInt64,
    _ entry: UInt, _ vm: UInt, _ codeBlock: UInt, _ callee: UInt, _ thisVal: UInt, _ context: UInt, _ arg0: UInt,
    _ arg1: UInt) {
  let fp = unsafe LLIntFrameOps.enterVMRecord(vm, context)
  let frame = unsafe vmEntryBuildFrameFixed(2, fp, vm, codeBlock, callee, thisVal, arg0, arg1)
  unsafe LLIntRegs.setSP(frame &+ 16)
  unsafe LLIntRegs.vmEntryCallReturningTo(entry, llintVMEntryReturn, a25, a26, a27, a28, entry, vm, codeBlock)
}

@_silgen_name("vmEntryToJavaScriptWith3Arguments")
@convention(preserve: "x19-x24,d8-d15")
@_semantics("experimental.fp_lr_are_data")
@inline(never)
func llintVMEntryToJavaScriptWith3Arguments(_ a25: MetadataTable?, _ a26: BytecodePtr?, _ a27: UInt64, _ a28: UInt64,
    _ entry: UInt, _ vm: UInt, _ codeBlock: UInt, _ callee: UInt, _ thisVal: UInt, _ context: UInt, _ arg0: UInt,
    _ arg1: UInt) {
  let fp = unsafe LLIntFrameOps.enterVMRecord(vm, context)
  let frame = unsafe vmEntryBuildFrameFixed(3, fp, vm, codeBlock, callee, thisVal, arg0, arg1)
  unsafe LLIntRegs.setSP(frame &+ 16)
  unsafe LLIntRegs.vmEntryCallReturningTo(entry, llintVMEntryReturn, a25, a26, a27, a28, entry, vm, codeBlock)
}

@_silgen_name("vmEntryToJavaScriptWith4Arguments")
@convention(preserve: "x19-x24,d8-d15")
@_semantics("experimental.fp_lr_are_data")
@inline(never)
func llintVMEntryToJavaScriptWith4Arguments(_ a25: MetadataTable?, _ a26: BytecodePtr?, _ a27: UInt64, _ a28: UInt64,
    _ entry: UInt, _ vm: UInt, _ codeBlock: UInt, _ callee: UInt, _ thisVal: UInt, _ context: UInt, _ arg0: UInt,
    _ arg1: UInt) {
  let fp = unsafe LLIntFrameOps.enterVMRecord(vm, context)
  let frame = unsafe vmEntryBuildFrameFixed(4, fp, vm, codeBlock, callee, thisVal, arg0, arg1)
  unsafe LLIntRegs.setSP(frame &+ 16)
  unsafe LLIntRegs.vmEntryCallReturningTo(entry, llintVMEntryReturn, a25, a26, a27, a28, entry, vm, codeBlock)
}

@_silgen_name("vmEntryToJavaScriptWith5Arguments")
@convention(preserve: "x19-x24,d8-d15")
@_semantics("experimental.fp_lr_are_data")
@inline(never)
func llintVMEntryToJavaScriptWith5Arguments(_ a25: MetadataTable?, _ a26: BytecodePtr?, _ a27: UInt64, _ a28: UInt64,
    _ entry: UInt, _ vm: UInt, _ codeBlock: UInt, _ callee: UInt, _ thisVal: UInt, _ context: UInt, _ arg0: UInt,
    _ arg1: UInt) {
  let fp = unsafe LLIntFrameOps.enterVMRecord(vm, context)
  let frame = unsafe vmEntryBuildFrameFixed(5, fp, vm, codeBlock, callee, thisVal, arg0, arg1)
  unsafe LLIntRegs.setSP(frame &+ 16)
  unsafe LLIntRegs.vmEntryCallReturningTo(entry, llintVMEntryReturn, a25, a26, a27, a28, entry, vm, codeBlock)
}

@_silgen_name("vmEntryToJavaScriptWith6Arguments")
@convention(preserve: "x19-x24,d8-d15")
@_semantics("experimental.fp_lr_are_data")
@inline(never)
func llintVMEntryToJavaScriptWith6Arguments(_ a25: MetadataTable?, _ a26: BytecodePtr?, _ a27: UInt64, _ a28: UInt64,
    _ entry: UInt, _ vm: UInt, _ codeBlock: UInt, _ callee: UInt, _ thisVal: UInt, _ context: UInt, _ arg0: UInt,
    _ arg1: UInt) {
  let fp = unsafe LLIntFrameOps.enterVMRecord(vm, context)
  let frame = unsafe vmEntryBuildFrameFixed(6, fp, vm, codeBlock, callee, thisVal, arg0, arg1)
  unsafe LLIntRegs.setSP(frame &+ 16)
  unsafe LLIntRegs.vmEntryCallReturningTo(entry, llintVMEntryReturn, a25, a26, a27, a28, entry, vm, codeBlock)
}

@_silgen_name("swift_llint_vm_entry_return")
@convention(preserve: "x19-x24,d8-d15")
@_semantics("experimental.fp_lr_are_data")
@inline(never)
func llintVMEntryReturn(_ a25: MetadataTable?, _ a26: BytecodePtr?, _ a27: UInt64, _ a28: UInt64, _ result: UInt) {
  let fp = LLIntRegs.fp()
  let restored = unsafe LLIntFrameOps.restoreVMRecord(entryFrame: fp)
  unsafe LLIntRegs.setSP(fp &+ 16)
  unsafe LLIntRegs.setFP(restored.callerFP)
  unsafe LLIntRegs.setLR(restored.returnPC)
  become llintRetStub(a25, a26, a27, a28, result)
}

@_silgen_name("swift_llint_vm_entry_stack_overflow")
@convention(preserve: "x19-x24,d8-d15")
@inline(never)
func llintVMEntryStackOverflow(_ a25: MetadataTable?, _ a26: BytecodePtr?, _ a27: UInt64, _ a28: UInt64,
    _ vm: UInt, _ proto: UInt) {
#if LLINT_PROBE_VM_ENTRY_STACK_OVERFLOW
  if vm != 0x7fff_ffff { LLIntRegs.trap() }
#endif
  _ = llint_throw_stack_overflow_error(llintCPointer(vm), llintCPointer(proto))
  become llintVMEntryReturn(a25, a26, a27, a28, UInt(LLINT_JSVALUE_UNDEFINED))
}

// void sanitizeStackForVMImpl(VM*) (VM.cpp sanitizeStackForVM), frameless: see LLIntFrameOps.sanitizeStack. The C
// symbol is a thunk that branches here (inlined into the thunk, the fill's asm helpers were calls and it had a frame);
// check-frameless.sh checks both.
@_cdecl("sanitizeStackForVMImpl")
func llintSanitizeStackForVMImpl(_ vm: UInt) {
  unsafe LLIntFrameOps.sanitizeStack(vm)
}

// The C-ABI glue the JIT calls in place of a custom accessor or a host function when Options::useJITCage() is on
// (LLIntThunks.h; LowLevelInterpreter.asm), which it never is here: JIT cages are ARM64E only. As in the asm on arm64,
// the custom accessor stubs crash, and vmEntryHostFunction tail-calls its function.
@_cdecl("vmEntryCustomGetter")
func llintVMEntryCustomGetter(_ globalObject: UInt, _ base: UInt64, _ propertyName: UInt, _ function: UInt) -> UInt64 {
  LLIntRegs.trap()
}

@_cdecl("vmEntryCustomSetter")
func llintVMEntryCustomSetter(_ globalObject: UInt, _ base: UInt64, _ value: UInt64, _ propertyName: UInt,
    _ function: UInt) -> Bool {
  LLIntRegs.trap()
}

@_cdecl("vmEntryHostFunction")
func llintVMEntryHostFunction(_ globalObject: UInt, _ callFrame: UInt, _ function: UInt) -> UInt64 {
  let host = unsafe llintAsHostFunction(function)
  return host(globalObject, callFrame)
}

@_cdecl("vmEntryRecord")
func llintVMEntryRecord(_ entryFrame: UInt) -> UInt {
  entryFrame &- UInt(bitPattern: LLINT_VM_ENTRY_RECORD_SIZE)
}
#endif
