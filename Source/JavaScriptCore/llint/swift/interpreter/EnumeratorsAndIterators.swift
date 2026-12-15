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

// for-in enumerators and the iterator protocol's fast paths.

// JSPropertyNameEnumerator::computeNext's steps that need no lookup, for an object base (slow_path_enumerator_next):
// the start (InitMode with no indexed part: own-structure mode at index 0, the first name when the base still has the
// enumerated structure), and the end of own-structure or generic mode (the next index past sizeOfPropertyNames: the
// sentinel string). As the C++ it records the base structure in the array profile and the mode in the metadata.
// Every for-in loop takes both.
@inline(never)
func enumeratorNextColdW<W: OperandWidth>(_: W.Type, _ pc: UInt, _ cfr: CallFrame, _ x23: CodeBlockView,
    _ md: MetadataTable, _ pb: BytecodePtr, _ numberTag: UInt64, _ notCellMask: NotCellMask) -> P7 {
  let bs = pb.stream(x23.unlinked)
  let f = cfr.open(x23)
  let modeReg = W.reg(bs, pc, 2), indexReg = W.reg(bs, pc, 3)
  let mode = UInt32(truncatingIfNeeded: f.read(modeReg))
  let base = f.operandW(W.self, bs, pc, 4)
  guard base & notCellMask == 0, unsafe JSCellView(base, notCellMask).jsType >= LLINT_JSTYPE_OBJECT else { return .slow }
  let cell = unsafe JSCellView(base, notCellMask)
  let e = unsafe f.bytecodeCellOperand(W.reg(bs, pc, 5))
  let size = e.enumeratorSizeOfPropertyNames
  var newMode = mode, newIndex: UInt32, name: UInt64
  switch mode {
  case 0:
    let end = e.enumeratorEndPropertyIndex
    guard e.enumeratorIndexedLength == 0, end > 0, e.enumeratorStructureIDForNames == cell.structureID else { return .slow }
    newMode = 2; newIndex = 0; name = unsafe e.enumeratorName(at: 0, end: end)
  case 2, 4:
    newIndex = UInt32(truncatingIfNeeded: f.read(indexReg)) &+ 1
    guard newIndex >= size else { return .slow }
#if LLINT_ENUM_NEXT_NEG
    name = LLINT_JSVALUE_NULL  // negative control
#else
    name = x23.vm.sentinelString
#endif
  default:
    return .slow
  }
  let meta = md.entry(Int(LLINT_OP_ENUMERATOR_NEXT), W.uns(bs, pc, 6), size: LLINT_ENUMERATOR_NEXT_METADATA_SIZE, align: 4)
  unsafe meta.setLastSeenStructureID(cell.structureID)
  meta.orBits(MetadataPlainFields.enumeratorNextSeenModes, UInt8(truncatingIfNeeded: newMode))
  f.write(modeReg, numberTag | UInt64(newMode))
  f.write(indexReg, numberTag | UInt64(newIndex))
  f.storeW(W.self, bs, pc, 1, name)
  return .done
}

@inline(always)
@unsafe func enumeratorMetadataW<W: OperandWidth>(_: W.Type, _ md: MetadataTable, opcodeID: Int, _ pc: UInt,
                                          _ bs: BytecodeStream, metadataAt: UInt, _ mode: UInt64) {
  let meta = md.entry(opcodeID, W.uns(bs, pc, metadataAt), size: LLINT_ENUMERATOR_METADATA_SIZE, align: 4)
  meta.orBits(MetadataPlainFields.enumeratorSeenModes, UInt8(truncatingIfNeeded: mode))
}

@unsafe @inline(always)
func enumeratorGetByValW<W: OperandWidth>(_: W.Type, _ pc: UInt, _ cfr: CallFrame, _ x23: CodeBlockView,
    _ md: MetadataTable, _ pb: BytecodePtr, _ numberTag: UInt64, _ notCellMask: NotCellMask) -> P7 {
  let bs = pb.stream(x23.unlinked)
  let f = cfr.open(x23)
  let mode = f.read(W.reg(bs, pc, 3))
  unsafe enumeratorMetadataW(W.self, md, opcodeID: 48, pc, bs, metadataAt: 8, mode)
  guard UInt32(truncatingIfNeeded: mode) == 2 else { return .slow }
  let base = f.operandW(W.self, bs, pc, 2)
  guard base & notCellMask == 0 else { return .slow }
  let baseCell = unsafe JSCellView(base, notCellMask)
  let e = unsafe f.bytecodeCellOperand(W.reg(bs, pc, 6))
  guard e.enumeratorStructureIDAndOffsets == baseCell.structureID else { return .slow }
  let v = canaryValue(baseCell.enumeratorGet(enumerator: e, index: f.read(W.reg(bs, pc, 5))), numberTag)
  md.profileValue(W.uns(bs, pc, 7), v)
  f.storeW(W.self, bs, pc, 1, v)
  return .done
}

// cold: false in the handler, which leaves enumeratorPutMegamorphicW (a call) to its .slow tail, true there.
@unsafe @inline(always)
func enumeratorPutByValW<W: OperandWidth>(_: W.Type, cold: Bool, _ pc: UInt, _ cfr: CallFrame, _ x23: CodeBlockView,
    _ md: MetadataTable, _ pb: BytecodePtr, _ numberTag: UInt64, _ notCellMask: NotCellMask) -> P7 {
  let bs = pb.stream(x23.unlinked)
  let f = cfr.open(x23)
  let mode = f.read(W.reg(bs, pc, 2))
  unsafe enumeratorMetadataW(W.self, md, opcodeID: 46, pc, bs, metadataAt: 8, mode)
  guard UInt32(truncatingIfNeeded: mode) == 2 else { return .slow }
  let base = f.operandW(W.self, bs, pc, 1)
  guard base & notCellMask == 0 else { return .slow }
  let baseCell = unsafe JSCellView(base, notCellMask)
  let e = unsafe f.bytecodeCellOperand(W.reg(bs, pc, 5))
  guard e.enumeratorStructureIDAndOffsets == baseCell.structureID,
        baseCell.structure.bitField & LLINT_STRUCTURE_ENUMERATOR_PUT_MASK == 0 else {
#if LLINT_NO_MEGAMORPHIC
    return .slow
#else
    return cold ? enumeratorPutMegamorphicW(W.self, pc, cfr, x23, md, pb, numberTag, notCellMask, baseCell) : .slow
#endif
  }
  let v = canaryValue(f.operandW(W.self, bs, pc, 6), numberTag)
  baseCell.enumeratorPut(enumerator: e, index: f.read(W.reg(bs, pc, 4)), v)
  return checkStoreBarrier(baseCell, v, notCellMask)
}

// Own-structure mode on another structure (for (k in a) b[k] = ...): base[key] through the megamorphic store cache, which
// slow_path_enumerator_put_by_val fills. As the C++ generic put it records HasSeenOwnStructureModeStructureMismatch.
// Out of line so the own-structure fast path stays small.
@inline(never)
func enumeratorPutMegamorphicW<W: OperandWidth>(_: W.Type, _ pc: UInt, _ cfr: CallFrame, _ x23: CodeBlockView,
    _ md: MetadataTable, _ pb: BytecodePtr, _ numberTag: UInt64, _ notCellMask: NotCellMask, _ cell: JSCellView) -> P7 {
  let bs = pb.stream(x23.unlinked)
  let f = cfr.open(x23)
  let key = f.read(W.reg(bs, pc, 3))
  guard key & notCellMask == 0, let uid = unsafe JSCellView(key, notCellMask).atomStringUID,
        let t = x23.vm.megamorphicStoreTarget(cell, uid) else { return .slow }
  let v = canaryValue(f.operandW(W.self, bs, pc, 6), numberTag)
  if t.reallocating {
    let k = Int(t.offset) &- LLINT_FIRST_OUT_OF_LINE_OFFSET
    guard let size = cell.structure.outOfLineSize, size == k,
          outOfLineCapacity(forSize: k &+ 1) > outOfLineCapacity(forSize: k),
          unsafe cell.growOutOfLineStorage(x23.vm, oldCapacity: outOfLineCapacity(forSize: k), newCapacity: outOfLineCapacity(forSize: k &+ 1))
    else { return .slow }
  }
  md.entry(46, W.uns(bs, pc, 8), size: LLINT_ENUMERATOR_METADATA_SIZE, align: 4).orBits(MetadataPlainFields.enumeratorSeenModes, 8)
  let transition = t.newStructureID != cell.structureID
#if LLINT_ENUM_PUT_NEG
  cell.setProperty(t.offset, LLINT_JSVALUE_NULL)  // negative control
#else
  cell.setProperty(t.offset, v)
#endif
  if transition { unsafe cell.setStructureID(t.newStructureID) }
  if transition && cell.isBlackAfterFence { return .asm }
  return checkStoreBarrier(cell, v, notCellMask)
}

@unsafe @inline(always)
func enumeratorHasW<W: OperandWidth>(_: W.Type, opcodeID: Int, _ pc: UInt, _ cfr: CallFrame, _ x23: CodeBlockView,
    _ md: MetadataTable, _ pb: BytecodePtr, _ notCellMask: NotCellMask) -> P7 {
  let bs = pb.stream(x23.unlinked)
  let f = cfr.open(x23)
  let mode = f.read(W.reg(bs, pc, 3))
  unsafe enumeratorMetadataW(W.self, md, opcodeID: opcodeID, pc, bs, metadataAt: 7, mode)
  guard UInt32(truncatingIfNeeded: mode) == 2 else { return .slow }
  let base = f.operandW(W.self, bs, pc, 2)
  guard base & notCellMask == 0 else { return .slow }
  let e = unsafe f.bytecodeCellOperand(W.reg(bs, pc, 6))
  guard unsafe e.enumeratorStructureIDForNames == JSCellView(base, notCellMask).structureID else { return .slow }
  canaryTrap()
  f.storeW(W.self, bs, pc, 1, LLINT_JSVALUE_TRUE)
  return .done
}

enum IterNext { case done, tryFast, fastArray, fastString, generic }

@inline(always)
func iteratorNextW<W: OperandWidth>(_: W.Type, _ pc: UInt, _ cfr: CallFrame, _ x23: CodeBlockView,
    _ md: MetadataTable, _ pb: BytecodePtr, _ numberTag: UInt64, _ notCellMask: NotCellMask) -> IterNext {
  let bs = pb.stream(x23.unlinked)
  let f = cfr.open(x23)
  let nextReg = W.reg(bs, pc, 4)
  let next = f.read(nextReg)
  if next & notCellMask == 0 {
    return unsafe JSCellView(next, notCellMask).jsType == LLINT_JSTYPE_SENTINEL ? .tryFast : .generic
  }
  let iterator = f.read(W.reg(bs, pc, 5))
  let vm = x23.vm
  let index = UInt32(truncatingIfNeeded: next)
  let value: UInt64
  if iterator == vm.fastArraySentinel {
    guard next >= numberTag else { return .fastArray }
    let iterable = f.read(W.reg(bs, pc, 3))
    guard iterable & notCellMask == 0 else { return .fastArray }
    let array = unsafe JSCellView(iterable, notCellMask)
    let shape = array.indexingTypeAndMisc & LLINT_INDEXING_TYPE_MASK
    // The end of the iteration (JSArrayIterator::nextWithAdvance: the done index, or index >= length):
    // iteratorNextFastArrayImpl's stores, next = doneIndex, done = true, value = the empty JSValue (not profiled).
    // Every for-of over an array ends here once.
    if shape == LLINT_INDEXING_ARRAY_WITH_INT32 || shape == LLINT_INDEXING_ARRAY_WITH_CONTIGUOUS
        || shape == LLINT_INDEXING_ARRAY_WITH_DOUBLE,
       Int32(truncatingIfNeeded: next) == -1 || index >= array.butterfly.publicLength {
      let meta = md.entry(3, W.uns(bs, pc, 10), size: LLINT_ITERATOR_NEXT_METADATA_SIZE, align: 8)
      unsafe meta.setIteratorNextIterableProfileStructure(array.structureID)
      meta.orBits(MetadataPlainFields.iteratorNextSeenModes, 2)
      canaryTrap()
      f.write(nextReg, UInt64(UInt32(bitPattern: -1)) | numberTag)
#if LLINT_ITER_DONE_NEG
      f.storeW(W.self, bs, pc, 1, LLINT_JSVALUE_FALSE)  // negative control: never done
#else
      f.storeW(W.self, bs, pc, 1, LLINT_JSVALUE_TRUE)
#endif
      f.storeW(W.self, bs, pc, 2, 0)
      return .done
    }
    guard shape == LLINT_INDEXING_ARRAY_WITH_INT32 || shape == LLINT_INDEXING_ARRAY_WITH_CONTIGUOUS else { return .fastArray }
    guard let elem = array.butterfly.checkedContiguousLoad(index) else { return .fastArray }
    value = elem
    guard value != 0 else { return .fastArray }
    let meta = md.entry(3, W.uns(bs, pc, 10), size: LLINT_ITERATOR_NEXT_METADATA_SIZE, align: 8)
    unsafe meta.setIteratorNextIterableProfileStructure(array.structureID)
    meta.orBits(MetadataPlainFields.iteratorNextSeenModes, 2)
  } else if iterator == vm.fastStringSentinel {
    guard let ch = unsafe f.bytecodeCellOperand(W.reg(bs, pc, 3)).fastStringChar(at: index) else { return .fastString }
    value = vm.singleCharString(ch)
    let meta = md.entry(3, W.uns(bs, pc, 10), size: LLINT_ITERATOR_NEXT_METADATA_SIZE, align: 8)
    meta.orBits(MetadataPlainFields.iteratorNextSeenModes, 0x10)
  } else {
    return .generic
  }
  let v = canaryValue(value, numberTag)
  f.storeW(W.self, bs, pc, 2, v)
  md.profileValue(W.uns(bs, pc, 9), v)
  f.storeW(W.self, bs, pc, 1, LLINT_JSVALUE_FALSE)
  f.write(nextReg, UInt64(index &+ 1) | numberTag)
  return .done
}

@inline(always)
@unsafe func iteratorNextGenericW<W: OperandWidth>(_: W.Type, _ pc: UInt, _ cfr: CallFrame, _ x23: CodeBlockView,
    _ md: MetadataTable, _ pb: BytecodePtr)
  -> (monomorphic: Bool, destination: CodeAddress, frame: CalleeFrameView, callLinkInfo: CallLinkInfoView) {
  let bs = pb.stream(x23.unlinked)
  let meta = md.entry(3, W.uns(bs, pc, 10), size: LLINT_ITERATOR_NEXT_METADATA_SIZE, align: 8)
  meta.orBits(MetadataPlainFields.iteratorNextSeenModes, 1)
  canaryTrap()
  return unsafe setUpFixedCallW(W.self, pc, cfr, x23, meta, pb, calleeAt: 4, argc: 1, argvAt: 6)
}

@unsafe @inline(always)
func iteratorOpenGenericW<W: OperandWidth>(_: W.Type, _ pc: UInt, _ cfr: CallFrame, _ x23: CodeBlockView,
    _ md: MetadataTable, _ pb: BytecodePtr, _ notCellMask: NotCellMask)
  -> (monomorphic: Bool, destination: CodeAddress, frame: CalleeFrameView, callLinkInfo: CallLinkInfoView) {
  let bs = pb.stream(x23.unlinked)
  let meta = md.entry(6, W.uns(bs, pc, 9), size: LLINT_ITERATOR_OPEN_METADATA_SIZE, align: 8)
  let iterable = cfr.open(x23).read(W.reg(bs, pc, 4))
  if iterable & notCellMask == 0 {
    unsafe meta.setIteratorOpenArrayProfileStructure(unsafe JSCellView(iterable, notCellMask).structureID)
  }
  canaryTrap()
  return unsafe setUpFixedCallW(W.self, pc, cfr, x23, meta, pb, calleeAt: 3, argc: 1, argvAt: 5)
}

// op_iterator_open's FastArray mode without the C call (iteratorOpenTryFastImpl, getIterationMode): a JSArray iterable,
// symbolIterator the global object's Array.prototype.values (read concurrently, never created here), the array
// iterator protocol watchpoint still valid, and the site already in FastArray mode (C++ decides the first time, with
// its limit on modes per site). next = 0, iterator = vm.fastArraySentinel, both profiled, and the iterable's structure
// in the array profile as the asm records it.
@inline(always)
func iteratorOpenFastArrayW<W: OperandWidth>(_: W.Type, _ pc: UInt, _ cfr: CallFrame, _ x23: CodeBlockView,
    _ md: MetadataTable, _ pb: BytecodePtr, _ numberTag: UInt64, _ notCellMask: NotCellMask) -> Bool {
  let bs = pb.stream(x23.unlinked)
  let f = cfr.open(x23)
  let iterable = f.operandW(W.self, bs, pc, 4)
  let symbolIterator = f.operandW(W.self, bs, pc, 3)
  guard iterable & notCellMask == 0, unsafe JSCellView(iterable, notCellMask).jsType == LLINT_JSTYPE_ARRAY,
        let values = x23.globalObject.arrayProtoValuesFunction, UInt64(values) == symbolIterator,
        !x23.globalObject.iteratorProtocolInvalidated(fastString: false) else { return false }
  let meta = md.entry(6, W.uns(bs, pc, 9), size: LLINT_ITERATOR_OPEN_METADATA_SIZE, align: 8)
  guard meta.iteratorOpenSeenModes & 2 != 0 else { return false }
  md.profileValue(W.uns(bs, pc, 6), iterable)
  unsafe meta.setIteratorOpenArrayProfileStructure(unsafe JSCellView(iterable, notCellMask).structureID)
#if LLINT_ITER_OPEN_NEG
  f.storeW(W.self, bs, pc, 2, numberTag | 1)  // negative control: start at index 1
#else
  f.storeW(W.self, bs, pc, 2, numberTag)      // jsNumber(0)
#endif
  let sentinel = x23.vm.fastArraySentinel
  f.storeW(W.self, bs, pc, 1, sentinel)
  md.profileValue(W.uns(bs, pc, 7), sentinel)
  return true
}

@inline(always)
func callModePath(_ f: ModePath, _ pc: UInt, _ cfr: CallFrame, _ pb: BytecodePtr)
  -> (pc: UInt, nonNull: Bool, mode: UInt)? {
  let s = f(cfr.cPtr, pb.cPtr(at: pc))
  if _slowPath(s.mode == ~0) { return nil }
  return (pb.offset(of: s.pc), s.pc != 0, s.mode)
}

@inline(always)
func tailCallCounter(_ cfr: CallFrame, _ x23: CodeBlockView, _ x24: UnlinkedCodeBlockView) -> Bool {
  let _ = cfr; let _ = x23
  return x24.tryBumpExecuteCounter(10)
}

@inline(always)
func tailCallVarargsLinkW<W: OperandWidth>(_: W.Type, _ pc: UInt, _ cfr: CallFrame, _ x23: CodeBlockView,
    _ frame: CalleeFrameView, _ md: MetadataTable, _ pb: BytecodePtr) -> TailCall {
  let bs = pb.stream(x23.unlinked)
  let meta = md.entry(0, W.uns(bs, pc, 7), size: LLINT_CONSTRUCT_METADATA_SIZE, align: 8)
  let callee = cfr.open(x23).operandW(W.self, bs, pc, 2)
  canaryTrap()
  let linked = meta.callLinkCallee
  let c = linkCallFrame(meta, frame, callee)
  let x2 = c.monomorphic ? UInt(frame.codeBlockBits) : c.callLinkInfo.raw
#if LLINT_CANARY_FRAME
  if frame.argCountIncludingThis == 8 {
    frame.setArgCountIncludingThis(7)
  }
#endif
  let argc = frame.argCountIncludingThis
  let (old, n) = tailSizes(cfr, x23, argc)
  return unsafe tailSlide(cfr, frame, old: old, n: n, destination: c.destination, x2: x2, callee: callee, linked: linked)
}

@_silgen_name("swift_llint_call_eval_tail")
@convention(preserve: "x19-x24,d8-d15")
@_semantics("experimental.fp_lr_are_data")
@inline(never)
func llintCallEvalTail(_ md: MetadataTable, _ pb: BytecodePtr, _ numberTag: UInt64, _ notCellMask: NotCellMask,
    _ pc: UInt, _ cfr: CallFrame, _ table: DispatchTable, _ code: UInt, _ frame: UInt) {
#if LLINT_PROBE_CALL_EVAL_TAIL
  if code != 1 { LLIntRegs.trap() }
#endif
  if frame != 0 { unsafe LLIntRegs.setSP(frame) }
  unsafe LLIntRegs.callReturningTo(code, llintRetentry_CallDirectEvalSlow, md, pb, numberTag, notCellMask, code, frame, 0)
}

@_silgen_name("swift_llint_call_eval_tail_wide16")
@convention(preserve: "x19-x24,d8-d15")
@_semantics("experimental.fp_lr_are_data")
@inline(never)
func llintCallEvalTailWide16(_ md: MetadataTable, _ pb: BytecodePtr, _ numberTag: UInt64, _ notCellMask: NotCellMask,
    _ pc: UInt, _ cfr: CallFrame, _ table: DispatchTable, _ code: UInt, _ frame: UInt) {
#if LLINT_PROBE_CALL_EVAL_TAIL
  if code != 1 { LLIntRegs.trap() }
#endif
  if frame != 0 { unsafe LLIntRegs.setSP(frame) }
  unsafe LLIntRegs.callReturningTo(code, llintRetentry_CallDirectEvalSlowWide16, md, pb, numberTag, notCellMask, code, frame, 0)
}

@_silgen_name("swift_llint_call_eval_tail_wide32")
@convention(preserve: "x19-x24,d8-d15")
@_semantics("experimental.fp_lr_are_data")
@inline(never)
func llintCallEvalTailWide32(_ md: MetadataTable, _ pb: BytecodePtr, _ numberTag: UInt64, _ notCellMask: NotCellMask,
    _ pc: UInt, _ cfr: CallFrame, _ table: DispatchTable, _ code: UInt, _ frame: UInt) {
#if LLINT_PROBE_CALL_EVAL_TAIL
  if code != 1 { LLIntRegs.trap() }
#endif
  if frame != 0 { unsafe LLIntRegs.setSP(frame) }
  unsafe LLIntRegs.callReturningTo(code, llintRetentry_CallDirectEvalSlowWide32, md, pb, numberTag, notCellMask, code, frame, 0)
}

@inline(always)
func callDirectEval(_ f: SlowPath, _ pc: UInt, _ cfr: CallFrame, _ pb: BytecodePtr) -> (code: UInt, frame: UInt) {
  canaryTrap()
  let r = f(cfr.cPtr, pb.cPtr(at: pc))
  return (r.pc, r.exception)
}

@inline(always)
@unsafe func asyncIteratorOpenGenericW<W: OperandWidth>(_: W.Type, _ pc: UInt, _ cfr: CallFrame, _ x23: CodeBlockView,
    _ md: MetadataTable, _ pb: BytecodePtr)
  -> (monomorphic: Bool, destination: CodeAddress, frame: CalleeFrameView, callLinkInfo: CallLinkInfoView) {
  let meta = md.entry(7, W.uns(pb.stream(x23.unlinked), pc, 9), size: LLINT_ASYNC_ITERATOR_OPEN_METADATA_SIZE, align: 8)
  canaryTrap()
  return unsafe setUpFixedCallW(W.self, pc, cfr, x23, meta, pb, calleeAt: 3, argc: 1, argvAt: 5)
}

@inline(always)
func asyncIteratorNextIsDriverW<W: OperandWidth>(_: W.Type, _ pc: UInt, _ cfr: CallFrame,
                                                 _ pb: BytecodePtr, _ notCellMask: NotCellMask) -> Bool {
  let cb = cfr.codeBlockView
  let bs = pb.stream(cb.unlinked)
  let next = cfr.open(cb).read(W.reg(bs, pc, 2))
  return unsafe next & notCellMask == 0 && JSCellView(next, notCellMask).jsType == LLINT_JSTYPE_SENTINEL
}

@inline(always)
@unsafe func asyncIteratorNextGenericW<W: OperandWidth>(_: W.Type, _ pc: UInt, _ cfr: CallFrame, _ x23: CodeBlockView,
    _ md: MetadataTable, _ pb: BytecodePtr)
  -> (monomorphic: Bool, destination: CodeAddress, frame: CalleeFrameView, callLinkInfo: CallLinkInfoView) {
  let bs = pb.stream(x23.unlinked)
  let meta = md.entry(29, W.uns(bs, pc, 8), size: LLINT_ASYNC_ITERATOR_NEXT_METADATA_SIZE, align: 8)
  meta.orBits(MetadataPlainFields.asyncIteratorNextSeenModes, 1)
  canaryTrap()
  return unsafe setUpFixedCallW(W.self, pc, cfr, x23, meta, pb, calleeAt: 2, argc: W.uns(bs, pc, 5) &+ 1, argvAt: 6)
}

@inline(always)
func iteratorCloseCheckW<W: OperandWidth>(_: W.Type, _ pc: UInt, _ cfr: CallFrame, _ x23: CodeBlockView,
    _ md: MetadataTable, _ pb: BytecodePtr) -> JumpOutcome {
  let bs = pb.stream(x23.unlinked)
  let iterator = cfr.open(x23).read(W.reg(bs, pc, 1))
  let vm = x23.vm
  let fastString: Bool
  let mode: UInt8
  if iterator == vm.fastArraySentinel {
    fastString = false; mode = 2
  } else if iterator == vm.fastStringSentinel {
    fastString = true; mode = 0x10
  } else {
    return .some(pc &+ W.length(5))
  }
  md.entry(51, W.uns(bs, pc, 5), size: 1, align: 1).orBits(MetadataPlainFields.profileByteFlag, mode)
  canaryTrap()
  if x23.globalObject.iteratorProtocolInvalidated(fastString: fastString) { return .none }
  return .some(jumpTargetW(W.self, true, k: 4, operands: 5, pc, bs))
}
