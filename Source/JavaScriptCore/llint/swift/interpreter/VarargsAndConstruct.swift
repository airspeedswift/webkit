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

// super_construct, the varargs calls, switch_char, enumerator / iterator glue and direct eval.

// ---------------------------------------------------------------------------
// super_construct, varargs, switch_char, enumerator, iterator, direct eval.

@inline(always)
func setUpFixedCallW<W: OperandWidth>(_: W.Type, _ pc: UInt, _ cfr: CallFrame, _ x23: CodeBlockView,
    _ meta: MetadataEntry, _ pb: BytecodePtr, calleeAt: UInt, argc: UInt32, argvAt: UInt)
  -> (monomorphic: Bool, destination: UInt, frame: UInt, callLinkInfo: UInt) {
  let bs = pb.stream(x23.unlinked)
  let f = cfr.open(x23)
  let frame = f.calleeFrame(argv: Int(W.uns(bs, pc, argvAt)))
  let callee = f.operandW(W.self, bs, pc, calleeAt)
  frame.setArgCountIncludingThis(argc)
  cfr.storeCallSiteIndex(pc)
  frame.setCallee(callee)
  return linkCallFrame(meta, frame, callee)
}

@inline(always)
func cacheCallee(_ meta: MetadataEntry, _ v: UInt64) {
  let cached = meta.callArrayProfileOrCachedCallee64
  if v == cached { return }
  meta.setU64(LLINT_CALL_ARRAY_PROFILE_OR_CACHED_CALLEE, cached == 0 ? v : 1)
}

@inline(always)
func superConstructPrologueW<W: OperandWidth>(_: W.Type, _ pc: UInt, _ cfr: CallFrame,
    _ md: MetadataTable, _ pb: BytecodePtr) {
  let cb = cfr.codeBlockView
  let bs = pb.stream(cb.unlinked)
  let meta = md.entry(13, W.uns(bs, pc, 6), size: LLINT_SUPER_CONSTRUCT_METADATA_SIZE, align: 8)
  cacheCallee(meta, cfr.open(cb).calleeFrame(argv: Int(W.uns(bs, pc, 4))).thisValue)
}

@inline(always)
func superConstructVarargsPrologueW<W: OperandWidth>(_: W.Type, _ pc: UInt, _ cfr: CallFrame,
    _ x23: CodeBlockView, _ md: MetadataTable, _ pb: BytecodePtr, _ notCellMask: UInt64) {
  let bs = pb.stream(x23.unlinked)
  let meta = md.entry(5, W.uns(bs, pc, 8), size: LLINT_SUPER_CONSTRUCT_METADATA_SIZE, align: 8)
  let thisVal = cfr.open(x23).operandW(W.self, bs, pc, 3)
  if thisVal & notCellMask == 0 { cacheCallee(meta, thisVal) }
}

@inline(always)
func varargsLinkW<W: OperandWidth>(_: W.Type, _ pc: UInt, _ cfr: CallFrame, _ x23: CodeBlockView,
    _ calleeFrame: UInt, _ md: MetadataTable, _ pb: BytecodePtr, opcodeID: Int, metadataSize: UInt32,
    metadataAt: UInt) -> (monomorphic: Bool, destination: UInt, frame: UInt, callLinkInfo: UInt) {
  let bs = pb.stream(x23.unlinked)
  let meta = md.entry(opcodeID, W.uns(bs, pc, metadataAt), size: metadataSize, align: 8)
  let callee = cfr.open(x23).operandW(W.self, bs, pc, 2)
  canaryTrap()
  return linkCallFrame(meta, CalleeFrameView(atAddress: calleeFrame), callee)
}

// op_call_varargs (narrow) with a DirectArguments source and no mapped arguments, sized and copied in Swift
// (llint_slow_path_size_frame_for_varargs + llint_slow_path_call_varargs). Returns the callee frame when every check
// sizeFrameForVarargs makes passes (length <= maxArguments, the frame above the soft stack limit); nil sends the
// instruction to the C pieces unchanged. op_call_varargs: dst 1, callee 2, thisValue 3, arguments 4, firstFree 5,
// firstVarArg 6, valueProfile 7, metadata 8.
@inline(always)
func varargsDirectArgumentsFrame(_ pc: UInt, _ cfr: CallFrame, _ x23: CodeBlockView, _ pb: BytecodePtr,
                                 _ notCellMask: UInt64) -> UInt? {
  let bs = pb.stream(x23.unlinked)
  let arguments = cfr.open(x23).operandW(Narrow.self, bs, pc, 4)
  guard arguments & notCellMask == 0 else { return nil }
  let cell = JSCellView(arguments, notCellMask)
  guard cell.jsType == LLINT_JSTYPE_DIRECT_ARGUMENTS, let total = cell.directArgumentsVarargsLength else { return nil }
  let firstVarArg = Narrow.uns(bs, pc, 6)
  let length = total >= firstVarArg ? total &- firstVarArg : 0
  guard length <= UInt32(LLINT_INTERPRETER_MAX_ARGUMENTS) else { return nil }
  // calleeFrameForVarargs: align the argument count (+ header) and the frame offset to stackAlignmentRegisters (2).
  let header = LLINT_CALL_FRAME_HEADER_SLOTS
  let argc = ((Int(length) &+ 1 &+ header &+ 1) & ~1) &- header
  let numUsedStackSlots = -Narrow.reg(bs, pc, 5)
  let padded = (numUsedStackSlots &+ argc &+ header &+ 1) & ~1
  let frame = cfr.address &- UInt(padded) &* 8
  guard frame >= x23.vm.softStackLimit else { return nil }
  return frame
}

// The frameless half: sp = the callee frame and the call-site index (as llintVarargsFrame_* does), the frame filled,
// the CallLinkInfo's varargs argument count profiled, then the call-link piece with sp = the frame + 16.
@_silgen_name("swift_llint_varargs_fast_op_call_varargs")
@convention(preserve: "x19-x24,d8-d15")
@_semantics("experimental.fp_lr_are_data")
@inline(never)
func llintVarargsFast_CallVarargs(_ md: MetadataTable, _ pb: BytecodePtr, _ numberTag: UInt64, _ notCellMask: UInt64,
    _ pc: UInt, _ cfr: CallFrame, _ table: DispatchTable, _ x23: CodeBlockView, _ x24: UnlinkedCodeBlockView) {
  let frame = x24.raw
  varargsSetFrame(pc, cfr, frame)
  let bs = pb.stream(x23.unlinked)
  let f = cfr.open(x23)
  let arguments = JSCellView(f.operandW(Narrow.self, bs, pc, 4), notCellMask)
  let firstVarArg = Narrow.uns(bs, pc, 6)
  let total = arguments.directArgumentsVarargsLength ?? 0
  var length = total >= firstVarArg ? total &- firstVarArg : 0
#if LLINT_VARARGS_NEG
  if length > 0 { length &-= 1 }  // negative control: drops the last argument
#endif
  CalleeFrameView(atAddress: frame).fillVarargsFrame(from: arguments, firstVarArg: firstVarArg, length: length,
      thisValue: f.operandW(Narrow.self, bs, pc, 3), callee: f.operandW(Narrow.self, bs, pc, 2), callerFrame: cfr.address)
  md.entry(1, Narrow.uns(bs, pc, 8), size: 80, align: 8).updateVarargsMaxArgumentCount(length &+ 1)
  become llintVarargsCallee_CallVarargs(md, pb, numberTag, notCellMask, pc, cfr, table, x23, UnlinkedCodeBlockView.carrying(stackPointer: frame &+ 16))
}
