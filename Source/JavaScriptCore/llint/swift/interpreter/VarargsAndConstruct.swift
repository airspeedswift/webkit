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
@unsafe func setUpFixedCallW<W: OperandWidth>(_: W.Type, _ pc: UInt, _ cfr: CallFrame, _ x23: CodeBlockView,
    _ meta: MetadataEntry, _ pb: BytecodePtr, calleeAt: UInt, argc: UInt32, argvAt: UInt)
  -> (monomorphic: Bool, destination: UInt, frame: UInt, callLinkInfo: UInt) {
  let bs = pb.stream(x23.unlinked)
  let f = cfr.open(x23)
  let frame = f.calleeFrame(argv: Int(W.uns(bs, pc, argvAt)))
  let callee = f.operandW(W.self, bs, pc, calleeAt)
  unsafe frame.setArgCountIncludingThis(argc)
  cfr.storeCallSiteIndex(pc)
  unsafe frame.setCallee(callee)
  return linkCallFrame(meta, frame, callee)
}

@inline(always)
func cacheCallee(_ meta: MetadataEntry, _ v: UInt64) {
  let cached = meta.callArrayProfileOrCachedCallee64
  if v == cached { return }
  unsafe meta.setU64(LLINT_CALL_ARRAY_PROFILE_OR_CACHED_CALLEE, cached == 0 ? v : 1)
}

@inline(always)
func superConstructPrologueW<W: OperandWidth>(_: W.Type, _ pc: UInt, _ cfr: CallFrame,
    _ md: MetadataTable, _ pb: BytecodePtr) {
  let cb = unsafe cfr.codeBlockView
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

@unsafe @inline(always)
func varargsLinkW<W: OperandWidth>(_: W.Type, _ pc: UInt, _ cfr: CallFrame, _ x23: CodeBlockView,
    _ calleeFrame: UInt, _ md: MetadataTable, _ pb: BytecodePtr, opcodeID: Int, metadataSize: UInt32,
    metadataAt: UInt) -> (monomorphic: Bool, destination: UInt, frame: UInt, callLinkInfo: UInt) {
  let bs = pb.stream(x23.unlinked)
  let meta = md.entry(opcodeID, W.uns(bs, pc, metadataAt), size: metadataSize, align: 8)
  let callee = cfr.open(x23).operandW(W.self, bs, pc, 2)
  canaryTrap()
  return unsafe linkCallFrame(meta, CalleeFrameView(atAddress: calleeFrame), callee)
}

// llint_slow_path_size_frame_for_varargs and llint_slow_path_{call,construct,super_construct}_varargs in Swift, for
// the narrow op_call_varargs / op_construct_varargs / op_super_construct_varargs whose `arguments` operand is a
// VarargsElements source with no hole in what is copied. The first piece (varargsFastFrame, in the handler's ordinary
// varargs function) returns the callee frame when every check sizeFrameForVarargs makes passes (the source's length
// <= maxArguments before firstVarArg is taken off, as sizeOfVarargs checks it; the frame above the soft stack limit;
// the frame placed as calleeFrameForVarargs places it); nil sends the instruction to the C pieces unchanged. Nothing
// between the two pieces runs JS or allocates, so the source is unchanged when the frameless piece copies it.
// Operands (all three): dst 1, callee 2, thisValue 3, arguments 4, firstFree 5, firstVarArg 6, valueProfile 7,
// metadata 8.
@unsafe @inline(always)
func varargsFastFrame(_ pc: UInt, _ cfr: CallFrame, _ x23: CodeBlockView, _ pb: BytecodePtr,
                      _ notCellMask: UInt64) -> UInt? {
  let bs = pb.stream(x23.unlinked)
  let arguments = cfr.open(x23).operandW(Narrow.self, bs, pc, 4)
  guard arguments & notCellMask == 0, let elements = unsafe JSCellView(arguments, notCellMask).varargsFastElements else { return nil }
  let total = elements.count
  guard total <= UInt32(LLINT_INTERPRETER_MAX_ARGUMENTS) else { return nil }
  let firstVarArg = Narrow.uns(bs, pc, 6)
#if !LLINT_VARARGS_HOLE_NEG  // negative control: copies holes (the empty value) instead of reading the prototype
  guard elements.hasNoHole(from: firstVarArg) else { return nil }
#endif
  let length = total >= firstVarArg ? total &- firstVarArg : 0
  return varargsCalleeFrame(cfr, x23, length: Int(length), numUsedStackSlots: -Narrow.reg(bs, pc, 5))
}

// calleeFrameForVarargs: align the argument count (+ header) and the frame offset to stackAlignmentRegisters (2); nil
// when the frame would lie below the soft stack limit (sizeFrameForVarargs's ensureJSStackCapacityFor).
@inline(always)
func varargsCalleeFrame(_ cfr: CallFrame, _ x23: CodeBlockView, length: Int, numUsedStackSlots: Int) -> UInt? {
  let header = LLINT_CALL_FRAME_HEADER_SLOTS
  let argc = ((length &+ 1 &+ header &+ 1) & ~1) &- header
  let padded = (numUsedStackSlots &+ argc &+ header &+ 1) & ~1
  let frame = cfr.address &- UInt(padded) &* 8
  guard frame >= x23.vm.softStackLimit else { return nil }
  return frame
}

// The frameless piece (generate-entries.py's llintVarargsFast_<op>): sp = the callee frame and the call-site index
// (as llintVarargsFrame_* does), the frame filled, the CallLinkInfo's varargs argument count profiled; the caller then
// becomes the call-link piece with sp = the frame + 16.
@unsafe @inline(always)
func varargsFastFill(_ pc: UInt, _ cfr: CallFrame, _ x23: CodeBlockView, _ md: MetadataTable, _ pb: BytecodePtr,
                     _ notCellMask: UInt64, frame: UInt, opcodeID: Int, metadataSize: UInt32, callLinkInfo: Int) {
  unsafe varargsSetFrame(pc, cfr, frame)
  let bs = pb.stream(x23.unlinked)
  let f = cfr.open(x23)
  let elements = unsafe JSCellView(f.operandW(Narrow.self, bs, pc, 4), notCellMask).acceptedVarargsElements
  let firstVarArg = Narrow.uns(bs, pc, 6)
  let total = elements.count
  var length = total >= firstVarArg ? total &- firstVarArg : 0
#if LLINT_VARARGS_NEG
  if length > 0 { length &-= 1 }  // negative control: drops the last argument
#endif
  unsafe CalleeFrameView(atAddress: frame).fillVarargsFrame(from: elements, firstVarArg: firstVarArg, length: length,
      thisValue: f.operandW(Narrow.self, bs, pc, 3), callee: f.operandW(Narrow.self, bs, pc, 2), callerFrame: cfr.address)
  md.entry(opcodeID, Narrow.uns(bs, pc, 8), size: metadataSize, align: 8)
    .updateVarargsMaxArgumentCount(length &+ 1, callLinkInfo: callLinkInfo)
}

// llint_slow_path_size_frame_for_varargs_with_spread and llint_slow_path_call_varargs_with_spread in Swift, for the
// narrow op_call_varargs_with_spread: the argument list's slots argv, argv - 1, ..., each spread (a JSCellButterfly,
// spreadCell) counted as its publicLength. Returns the callee frame when every check sizeFrameForVarargsWithSpread
// makes passes (the total <= maxArguments, the frame above the soft stack limit) and every spread is Contiguous; nil
// sends the instruction to the C pieces unchanged. Operands: dst 1, callee 2, thisValue 3, firstFree 4, argv 5,
// argc 6, bitVector 7, valueProfile 8, metadata 9.
@unsafe @inline(always)
func varargsWithSpreadLength(_ pc: UInt, _ cfr: CallFrame, _ x23: CodeBlockView, _ pb: BytecodePtr,
                             _ notCellMask: UInt64) -> Int? {
  let bs = pb.stream(x23.unlinked)
  let f = cfr.open(x23)
  let argv = Narrow.reg(bs, pc, 5)
  let argc = Int(Narrow.uns(bs, pc, 6))
  var length = 0
  for i in 0..<argc {
    if let spread = unsafe spreadCell(f.read(argv &- i), notCellMask) {
      guard let elements = spread.cellButterflyContiguousElements else { return nil }
      length &+= Int(elements.count)
    } else {
      length &+= 1
    }
    guard length <= LLINT_INTERPRETER_MAX_ARGUMENTS else { return nil }
  }
  return length
}

@unsafe @inline(always)
func varargsWithSpreadFrame(_ pc: UInt, _ cfr: CallFrame, _ x23: CodeBlockView, _ pb: BytecodePtr,
                            _ notCellMask: UInt64) -> UInt? {
  guard let length = unsafe varargsWithSpreadLength(pc, cfr, x23, pb, notCellMask) else { return nil }
  return varargsCalleeFrame(cfr, x23, length: length, numUsedStackSlots: -Narrow.reg(pb.stream(x23.unlinked), pc, 4))
}

// The frameless piece of op_call_varargs_with_spread, as varargsFastFill.
@unsafe @inline(always)
func varargsWithSpreadFill(_ pc: UInt, _ cfr: CallFrame, _ x23: CodeBlockView, _ md: MetadataTable, _ pb: BytecodePtr,
                           _ notCellMask: UInt64, frame: UInt, opcodeID: Int, metadataSize: UInt32, callLinkInfo: Int) {
  unsafe varargsSetFrame(pc, cfr, frame)
  let bs = pb.stream(x23.unlinked)
  let f = cfr.open(x23)
  guard let length = unsafe varargsWithSpreadLength(pc, cfr, x23, pb, notCellMask) else { LLIntRegs.trap() }
  unsafe CalleeFrameView(atAddress: frame).fillVarargsFrameWithSpread(from: f, argv: Narrow.reg(bs, pc, 5),
      argc: Int(Narrow.uns(bs, pc, 6)), length: length, notCellMask: notCellMask,
      thisValue: f.operandW(Narrow.self, bs, pc, 3), callee: f.operandW(Narrow.self, bs, pc, 2), callerFrame: cfr.address)
  md.entry(opcodeID, Narrow.uns(bs, pc, 9), size: metadataSize, align: 8)
    .updateVarargsMaxArgumentCount(UInt32(truncatingIfNeeded: length &+ 1), callLinkInfo: callLinkInfo)
}
