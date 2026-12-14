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

// Return locations: where calls (including frames reified by OSR exit) return into the interpreter, the iterator
// opcodes' continuations, loop OSR entry into baseline code, and return-entry frame restoration.
// scripts/generate-entries.py expands the per-opcode entries into generated/ReturnLocationEntries.swift.

@inline(always)
func callSiteBytecodeOffset(_ cfr: CallFrame) -> UInt {
  cfr.callSiteBytecodeOffset
}

// ---------------------------------------------------------------------------
// the return locations of the iterator opcodes, which continue the instruction after the call.

@unsafe @inline(always)
func iteratorOpenGetNextW<W: OperandWidth>(_: W.Type, opcodeID: Int, metadataSize: UInt32, _ pc: UInt,
    _ f: FrameSpan, _ bs: BytecodeStream, _ md: MetadataTable,
    _ numberTag: UInt64, _ notCellMask: UInt64) -> Bool {
  let iterator = f.read(W.reg(bs, pc, 1))
  guard iterator & notCellMask == 0 else { return false }
  let meta = md.entry(opcodeID, W.uns(bs, pc, 9), size: metadataSize, align: 8)
  let v = getByIdModes(meta.iteratorOpenModeMetadata, unsafe JSCellView(iterator, notCellMask), numberTag)
  guard v != 0 else { return false }
  md.profileValue(W.uns(bs, pc, 8), v)
  f.storeW(W.self, bs, pc, 2, v)
  return true
}

enum IteratorNextOutcome { case dispatch, doneSlow, valueSlow }

@unsafe @inline(always)
func iteratorNextGetDoneW<W: OperandWidth>(_: W.Type, _ pc: UInt, _ f: FrameSpan, _ bs: BytecodeStream,
    _ md: MetadataTable, _ numberTag: UInt64, _ notCellMask: UInt64) -> IteratorNextOutcome {
  let result = f.read(W.reg(bs, pc, 2))
  guard result & notCellMask == 0 else { return .doneSlow }
  let meta = md.entry(3, W.uns(bs, pc, 10), size: LLINT_ITERATOR_NEXT_METADATA_SIZE, align: 8)
  let done = getByIdModes(meta.iteratorOpenModeMetadata, unsafe JSCellView(result, notCellMask), numberTag)
  guard done != 0 else { return .doneSlow }
  md.profileValue(W.uns(bs, pc, 8), done)
  f.storeW(W.self, bs, pc, 1, done)
  return iteratorNextAfterDoneW(W.self, done, pc, f, bs, md, numberTag)
}

@inline(always)
func iteratorNextAfterDoneW<W: OperandWidth>(_: W.Type, _ done: UInt64, _ pc: UInt, _ f: FrameSpan,
    _ bs: BytecodeStream, _ md: MetadataTable, _ numberTag: UInt64) -> IteratorNextOutcome {
  if done & ~0xf != 0 { return .valueSlow }
  if done & 1 != 0 { return .dispatch }
  let meta = md.entry(3, W.uns(bs, pc, 10), size: LLINT_ITERATOR_NEXT_METADATA_SIZE, align: 8)
  let v = unsafe getByIdModes(meta.iteratorNextValueModeMetadata, f.bytecodeCellOperand(W.reg(bs, pc, 2)), numberTag)
  guard v != 0 else { return .valueSlow }
  md.profileValue(W.uns(bs, pc, 9), v)
  f.storeW(W.self, bs, pc, 2, v)
  return .dispatch
}

@inline(always)
func vmExceptionPending(_ cb: CodeBlockView) -> Bool {
  cb.vm.hasException
}

// ---------------------------------------------------------------------------
// op_loop_hint's OSR entry into baseline code, return-entry frame restoration, and map entry setup.

@inline(always)
func canaryTrapAlways() { LLIntRegs.trap() }

@_silgen_name("swift_llint_enter_jit_at_loop")
@convention(preserve: "x19-x24,d8-d15")
@_semantics("experimental.fp_lr_are_data")
@inline(never)
func llintEnterJITAtLoop(_ md: MetadataTable, _ pb: BytecodePtr, _ numberTag: UInt64, _ notCellMask: UInt64,
    _ target: UInt, _ cfr: CallFrame, _ table: DispatchTable, _ x23: CodeBlockView, _ sp: UnlinkedCodeBlockView) {
#if LLINT_PROBE_LOOP_OSR_ENTRY
  canaryTrapAlways()
#endif
  let jitData = unsafe cfr.codeBlockView.jitData
  unsafe LLIntRegs.setSP(sp.raw)
  let entry = unsafe llintAsJITLoopEntry(target)
  become entry(md, jitData, numberTag, notCellMask)
}

@inline(always)
func llintReturnFrame() -> (cfr: CallFrame, table: DispatchTable, codeBlock: CodeBlockView, x24: UnlinkedCodeBlockView, bounds: LLIntBounds) {
  let cfr = CallFrame.fromFP()
#if LLINT_PROBE_RETURN_FRAME
  if cfr.address != 1 { LLIntRegs.trap() }
#endif
  let cb = unsafe cfr.codeBlockView
  let ucb = cb.unlinked
  let bounds = LLIntBounds(cb, ucb)
  unsafe LLIntRegs.setSP(cfr.address &- bounds.locals &* 8)
  return (cfr, .narrow, cb, ucb, bounds)
}

@inline(always)
func llintEntryFrame() -> (cfr: CallFrame, table: DispatchTable, codeBlock: CodeBlockView, x24: UnlinkedCodeBlockView, bounds: LLIntBounds) {
  let cfr = CallFrame.fromFP()
  let cb = unsafe cfr.codeBlockView
  let ucb = cb.unlinked
  return (cfr, .narrow, cb, ucb, LLIntBounds(cb, ucb))
}
