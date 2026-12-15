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

// Property access: get_by_id, put_by_id (with the getter / setter calls), get_by_val, and the scope reads.

// The modes in order of frequency: Default, ProtoLoad, Unset, ArrayLength.
import SwiftLLIntViews

@inline(always)
func getByIdModes(_ meta: MetadataEntry, _ cell: JSCellView, _ numberTag: UInt64) -> UInt64 {
  let mode = meta.getByIdMode
  if _fastPath(mode == 1) {
    guard _fastPath(cell.structureID == meta.cachedStructureID) else { return 0 }
    return canaryValue(cell.property(meta.getByIdCachedOffset), numberTag)
  }
  if _fastPath(mode != 3) {
    guard _fastPath(cell.structureID == meta.cachedStructureID) else { return 0 }
    if _fastPath(mode == 0) {
      let holder = meta.protoLoadHolder
      return canaryValue(holder.property(meta.getByIdCachedOffset), numberTag)
    }
    // Unset (2) answers undefined; ProtoGetter (5) and any other mode go to the slow tail.
#if LLINT_UNSET_NEG
    return mode == 2 ? LLINT_JSVALUE_NULL : 0  // negative control
#else
    return mode == 2 ? LLINT_JSVALUE_UNDEFINED : 0
#endif
  }
  let indexing = cell.indexingTypeAndMisc
  if indexing & LLINT_INDEXING_IS_ARRAY == 0 || indexing & LLINT_INDEXING_SHAPE_MASK == 0 { return 0 }
  let length = cell.butterfly.publicLengthInt32
  if length < 0 { return 0 }
  return canaryValue(boxInt32(length, numberTag), numberTag)
}

@section("__TEXT,__swift_llint,regular,pure_instructions")
@_silgen_name("swift_llint_op_get_by_id")
@convention(preserve: "x19-x24,d8-d15")
func opGetById(_ md: MetadataTable, _ pb: BytecodePtr, _ numberTag: UInt64, _ notCellMask: NotCellMask,
    _ pc: UInt, _ cfr: CallFrame, _ table: DispatchTable, _ x23: CodeBlockView, _ x24: UnlinkedCodeBlockView, _ bounds: LLIntBounds) {
  let win = pb.stream(bounds).window(pc, 7)
  let f = cfr.open(x23, bounds)
  let w = win.u32(1) // dst, base, property, valueProfile
  let base = f.value(sbyte(w, 1))
  if _fastPath(base & notCellMask == 0) {
    let w2 = win.u16(5)
    let meta = md.entry(22, UInt32(UInt8(truncatingIfNeeded: w2)), size: UInt32(LLINT_GET_BY_ID_MODE_METADATA_SIZE), align: 8)
    let v = getByIdModes(meta, unsafe JSCellView(base, notCellMask), numberTag)
    if _fastPath(v != 0) {
      md.profileValue(UInt32(byte(w, 3)), v)
      f.write(sbyte(w, 0), v)
      become table[UInt8(truncatingIfNeeded: w2 &>> 8)](md, pb, numberTag, notCellMask, pc &+ 6, cfr, table, x23, x24, bounds)
    }
#if !LLINT_NO_GETTER_CALLS
    // GetByIdMode::ProtoGetter (getByIdModes declines it): the getter call checks the structure.
    if meta.getByIdMode &- 5 <= 1 { become llintGetByIdGetterCall(md, pb, numberTag, notCellMask, pc, cfr, table, x23, x24) }
#endif
  }
  become llintGetByIdSlow(md, pb, numberTag, notCellMask, pc, cfr, table, x23, x24)
}

#if !LLINT_NO_GETTER_CALLS
// call the getter of a ProtoGetter cache hit, as the JIT's getter access case does: the GetterSetter is read
// from the holder each time (a replaced getter keeps the structure), the getter's JS entry is found as the virtual-call
// trampoline finds it, and the call returns into op_get_by_id's return location (llintRetentry_GetById stores and
// profiles the result). A host or internal-function getter, or one not compiled yet, goes to C++.
@_silgen_name("swift_llint_get_by_id_getter_call")
@convention(preserve: "x19-x24,d8-d15")
@_semantics("experimental.fp_lr_are_data")
@inline(never)
func llintGetByIdGetterCall(_ md: MetadataTable, _ pb: BytecodePtr, _ numberTag: UInt64, _ notCellMask: NotCellMask,
    _ pc: UInt, _ cfr: CallFrame, _ table: DispatchTable, _ x23: CodeBlockView, _ x24: UnlinkedCodeBlockView) {
  let rb = LLIntBounds(x23, x24)
  let win = pb.stream(rb).window(pc, 7)
  let base = cfr.open(x23, rb).value(sbyte(win.u32(1), 1))
  let meta = md.entry(22, UInt32(UInt8(truncatingIfNeeded: win.u16(5))), size: UInt32(LLINT_GET_BY_ID_MODE_METADATA_SIZE), align: 8)
  guard base & notCellMask == 0, unsafe JSCellView(base, notCellMask).structureID == meta.cachedStructureID else {
    become llintGetByIdSlow(md, pb, numberTag, notCellMask, pc, cfr, table, x23, x24)
  }
  // ProtoGetter (5): the GetterSetter is in the cached holder; OwnGetter (6): in the base itself.
  let holder = meta.getByIdMode == 6 ? unsafe JSCellView(base, notCellMask) : meta.protoGetterHolder
  let getterSetter = holder.property(meta.getByIdCachedOffset)
  let getter = unsafe JSCellView(getterSetter, notCellMask).getterSetterGetter
  guard case .jsFunction(let code, let codeBlock) = unsafe LLIntFrameOps.virtualLookup(getter, codeOffset: LLINT_EXECUTABLE_JIT_CODE_FOR_CALL_ARITY,
                                            codeBlockOffset: LLINT_FUNCTION_EXECUTABLE_CODE_BLOCK_FOR_CALL) else {
    become llintGetByIdSlow(md, pb, numberTag, notCellMask, pc, cfr, table, x23, x24)
  }
  cfr.storeCallSiteIndex(pc)
#if LLINT_GETTER_NEG
  let thisValue = UInt64(LLINT_JSVALUE_UNDEFINED)  // negative control: the getter sees the wrong `this`
#else
  let thisValue = base
#endif
  unsafe LLIntRegs.setSP(CallFrame.pushGetterFrame(belowSP: LLIntRegs.sp(), callee: getter, codeBlock: codeBlock, thisValue: thisValue))
  LLIntRegs.callReturningTo(code, llintRetentry_GetById, md, pb, numberTag, notCellMask, codeBlock, code.raw, 0)
}
#endif

@inline(always)
func prepareGetByIdHandlerICW<W: OperandWidth>(_: W.Type, _ pc: UInt, _ cfr: CallFrame, _ x23: CodeBlockView,
    _ pb: BytecodePtr, _ notCellMask: NotCellMask) -> (jitData: BytecodePtr, base: UInt, propertyCache: HandlerPropertyICView, handler: InlineCacheHandlerView)? {
  let rb = LLIntBounds(x23, x23.unlinked)
  let bs = pb.stream(rb)
  let f = cfr.open(x23, rb)
  let base = f.operandW(W.self, bs, pc, 2)
  guard base & notCellMask == 0 else { return nil }
  let metaID = W.uns(bs, pc, 5)
  guard let ic = x23.lookupGetByIdHandlerIC(metaID)
      ?? GetByIdHandlerIC.ensure(cfr, pb.cPtr(at: pc), metadataID: metaID, propertyOperand: W.uns(bs, pc, 3)) else { return nil }
  return (ic.jitData, UInt(truncatingIfNeeded: base), ic.propertyCache, ic.handler)
}

@_silgen_name("swift_llint_call_tail_ic_op_get_by_id")
@convention(preserve: "x19-x24,d8-d15")
@_semantics("experimental.fp_lr_are_data")
@inline(never)
func llintGetByIdICCall(_ md: MetadataTable, _ jitData: BytecodePtr, _ numberTag: UInt64, _ notCellMask: NotCellMask,
    _ base: UInt, _ propertyCache: HandlerPropertyICView, _ cfr: CallFrame, _ pc: UInt, _ handler: InlineCacheHandlerView) {
  cfr.storeCallSiteIndex(pc)
  LLIntRegs.resetStackPointer(cfr, cfr.codeBlockView)
  unsafe LLIntRegs.callICReturningTo(handler.callTarget, llintRetentry_GetByIdIC,
      md, jitData, numberTag, notCellMask, base, propertyCache.raw, 0, 0, 0, handler.raw)
}

@_silgen_name("swift_llint_get_by_id_slow")
@convention(preserve: "x19-x24,d8-d15")
@inline(never)
func llintGetByIdSlow(_ md: MetadataTable, _ pb: BytecodePtr, _ numberTag: UInt64, _ notCellMask: NotCellMask,
    _ pc: UInt, _ cfr: CallFrame, _ table: DispatchTable, _ x23: CodeBlockView, _ x24: UnlinkedCodeBlockView) {
  if swift_llint_use_handler_ic() {
    if let ic = prepareGetByIdHandlerICW(Narrow.self, pc, cfr, x23, pb, notCellMask) {
      become llintGetByIdICCall(md, ic.jitData, numberTag, notCellMask, ic.base, ic.propertyCache, cfr, pc, ic.handler)
    }
    become llintGetByIdSlowC(md, pb, numberTag, notCellMask, pc, cfr, table, x23, x24)
  }
#if !LLINT_NO_MEGAMORPHIC
  // before the C call, the VM's megamorphic load cache (filled by llint_slow_path_get_by_id for a site that
  // sees more than one structure, and by the JIT's megamorphic ICs).
  do {
    let rb = LLIntBounds(x23, x24)
    let win = pb.stream(rb).window(pc, 7)
    let f = cfr.open(x23, rb)
    let w = win.u32(1) // dst, base, property, valueProfile
    let base = f.value(sbyte(w, 1))
    if base & notCellMask == 0,
       let v = x23.vm.megamorphicLoad(unsafe JSCellView(base, notCellMask), x24.identifierUID(Int(byte(w, 2)))) {
      md.profileValue(UInt32(byte(w, 3)), v)
      f.write(sbyte(w, 0), v)
      become table[UInt8(truncatingIfNeeded: win.u16(5) &>> 8)](md, pb, numberTag, notCellMask, pc &+ 6, cfr, table, x23, x24, rb)
    }
    // A number or boolean base: the megamorphic load cache keyed by its wrapper prototype's structure (the C++ slow
    // path fills it with that prototype as the base).
    if base & notCellMask != 0, base >= numberTag || base & numberTag != 0 || base & ~UInt64(1) == LLINT_JSVALUE_FALSE,
       let proto = x23.globalObject.wrapperPrototype(boolean: base & ~UInt64(1) == LLINT_JSVALUE_FALSE),
       var v = x23.vm.megamorphicLoad(proto, x24.identifierUID(Int(byte(w, 2)))) {
#if LLINT_PRIMITIVE_BASE_NEG
      v = LLINT_JSVALUE_NULL  // negative control
#endif
      md.profileValue(UInt32(byte(w, 3)), v)
      f.write(sbyte(w, 0), v)
      become table[UInt8(truncatingIfNeeded: win.u16(5) &>> 8)](md, pb, numberTag, notCellMask, pc &+ 6, cfr, table, x23, x24, rb)
    }
    // RegExp lastIndex (an own data property RegExpObject answers outside its property table).
    if base & notCellMask == 0, unsafe JSCellView(base, notCellMask).jsType == LLINT_JSTYPE_REGEXP_OBJECT,
       x24.identifierUID(Int(byte(w, 2))) == x23.vm.lastIndexUID {
      let v = unsafe JSCellView(base, notCellMask).regExpLastIndex
      md.profileValue(UInt32(byte(w, 3)), v)
      f.write(sbyte(w, 0), v)
      become table[UInt8(truncatingIfNeeded: win.u16(5) &>> 8)](md, pb, numberTag, notCellMask, pc &+ 6, cfr, table, x23, x24, rb)
    }
#if !LLINT_NO_GETTER_CALLS
    // A JS getter through the megamorphic getter cache (getter sites that see several structures).
    if base & notCellMask == 0, x23.vm.megamorphicGetter(unsafe JSCellView(base, notCellMask), x24.identifierUID(Int(byte(w, 2)))) != nil {
      become llintGetByIdMegamorphicGetterCall(md, pb, numberTag, notCellMask, pc, cfr, table, x23, x24)
    }
#endif
  }
#endif
  become llintGetByIdSlowC(md, pb, numberTag, notCellMask, pc, cfr, table, x23, x24)
}

@_silgen_name("swift_llint_get_by_id_slow_c")
@convention(preserve: "x19-x24,d8-d15")
@inline(never)
func llintGetByIdSlowC(_ md: MetadataTable, _ pb: BytecodePtr, _ numberTag: UInt64, _ notCellMask: NotCellMask,
    _ pc: UInt, _ cfr: CallFrame, _ table: DispatchTable, _ x23: CodeBlockView, _ x24: UnlinkedCodeBlockView) {
  guard let p = callSlowPath(llint_slow_path_get_by_id, pc, cfr, pb) else { become llintThrow(md, pb, numberTag, notCellMask, pc, cfr, table, x23, x24) }
  let next = p &+ 6
  do { let rb = LLIntBounds(x23, x24); become table[pb.stream(rb).u8(next)](md, pb, numberTag, notCellMask, next, cfr, table, x23, x24, rb) }
}

#if !LLINT_NO_GETTER_CALLS
// llintGetByIdGetterCall for a getter found in the megamorphic getter cache instead of the site's own ProtoGetter /
// OwnGetter cache: the same callee frame below sp and return through llintRetentry_GetById.
@_silgen_name("swift_llint_get_by_id_mega_getter_call")
@convention(preserve: "x19-x24,d8-d15")
@_semantics("experimental.fp_lr_are_data")
@inline(never)
func llintGetByIdMegamorphicGetterCall(_ md: MetadataTable, _ pb: BytecodePtr, _ numberTag: UInt64, _ notCellMask: NotCellMask,
    _ pc: UInt, _ cfr: CallFrame, _ table: DispatchTable, _ x23: CodeBlockView, _ x24: UnlinkedCodeBlockView) {
  let rb = LLIntBounds(x23, x24)
  let win = pb.stream(rb).window(pc, 7)
  let w = win.u32(1)
  let base = cfr.open(x23, rb).value(sbyte(w, 1))
  guard base & notCellMask == 0,
        let e = x23.vm.megamorphicGetter(unsafe JSCellView(base, notCellMask), x24.identifierUID(Int(byte(w, 2)))) else {
    become llintGetByIdSlowC(md, pb, numberTag, notCellMask, pc, cfr, table, x23, x24)
  }
  let getterSetter = e.holder.property(e.offset)
  guard getterSetter & notCellMask == 0, unsafe JSCellView(getterSetter, notCellMask).jsType == LLINT_JSTYPE_GETTER_SETTER else {
    become llintGetByIdSlowC(md, pb, numberTag, notCellMask, pc, cfr, table, x23, x24)
  }
  let getter = unsafe JSCellView(getterSetter, notCellMask).getterSetterGetter
  guard case .jsFunction(let code, let codeBlock) = unsafe LLIntFrameOps.virtualLookup(getter, codeOffset: LLINT_EXECUTABLE_JIT_CODE_FOR_CALL_ARITY,
                                            codeBlockOffset: LLINT_FUNCTION_EXECUTABLE_CODE_BLOCK_FOR_CALL) else {
    become llintGetByIdSlowC(md, pb, numberTag, notCellMask, pc, cfr, table, x23, x24)
  }
  cfr.storeCallSiteIndex(pc)
#if LLINT_MEGA_GETTER_NEG
  let thisValue = UInt64(LLINT_JSVALUE_UNDEFINED)  // negative control
#else
  let thisValue = base
#endif
  unsafe LLIntRegs.setSP(CallFrame.pushGetterFrame(belowSP: LLIntRegs.sp(), callee: getter, codeBlock: codeBlock, thisValue: thisValue))
  LLIntRegs.callReturningTo(code, llintRetentry_GetById, md, pb, numberTag, notCellMask, codeBlock, code.raw, 0)
}
#endif

@section("__TEXT,__swift_llint,regular,pure_instructions")
@_silgen_name("swift_llint_op_put_by_id")
@convention(preserve: "x19-x24,d8-d15")
func opPutById(_ md: MetadataTable, _ pb: BytecodePtr, _ numberTag: UInt64, _ notCellMask: NotCellMask,
    _ pc: UInt, _ cfr: CallFrame, _ table: DispatchTable, _ x23: CodeBlockView, _ x24: UnlinkedCodeBlockView, _ bounds: LLIntBounds) {
  let win = pb.stream(bounds).window(pc, 7)
  let f = cfr.open(x23, bounds)
  let w = win.u32(1) // base, property, value, flags
  let base = f.value(sbyte(w, 0))
  if _fastPath(base & notCellMask == 0) {
    let w2 = win.u16(5)
    let meta = md.entry(11, UInt32(UInt8(truncatingIfNeeded: w2)), size: LLINT_PUT_BY_ID_METADATA_SIZE, align: 8)
    let cell = unsafe JSCellView(base, notCellMask)
    let oldID = meta.cachedStructureID
    let structureMatches = cell.structureID == oldID
    if _slowPath(structureMatches && meta.putByIdNewStructureID != 0) {
      if !meta.structureChainMatches(oldID: oldID) {
        become llintPutByIdSlow(md, pb, numberTag, notCellMask, pc, cfr, table, x23, x24)
      }
#if !LLINT_NO_GROW_TRANSITION
      // appending out-of-line slot k grows the storage exactly when k is 0, 4 or a larger power of two
      // (Structure::outOfLineCapacity: 0, 4, then powers of two); that transition reallocates in C++.
      let k = Int(meta.putByIdOffset) &- LLINT_FIRST_OUT_OF_LINE_OFFSET
      if _slowPath(k >= 0 && (k == 0 || (k >= 4 && k & (k &- 1) == 0))) {
        become llintPutByIdGrowTransition(md, pb, numberTag, notCellMask, pc, cfr, table, x23, x24)
      }
#endif
      unsafe cell.setStructureID(meta.putByIdNewStructureID)
      if _slowPath(cell.isBlackAfterFence) {
        become llintPutByIdTransitionBarrier(md, pb, numberTag, notCellMask, pc, cfr, table, x23, x24)
      }
    }
    if _fastPath(structureMatches) {
      let v = canaryValue(f.value(sbyte(w, 2)), numberTag)
      cell.setProperty(meta.putByIdOffset, v)
      if v & notCellMask == 0 && v != 0 {
        if _slowPath(cell.isBlackAfterFence) {
          become llintPutByIdBarrier(md, pb, numberTag, notCellMask, pc, cfr, table, x23, x24)
        }
      }
      become table[UInt8(truncatingIfNeeded: w2 &>> 8)](md, pb, numberTag, notCellMask, pc &+ 6, cfr, table, x23, x24, bounds)
    }
  }
  become llintPutByIdSlow(md, pb, numberTag, notCellMask, pc, cfr, table, x23, x24)
}

#if !LLINT_NO_GROW_TRANSITION
// the cached transition (structure and chain already checked) that grows the out-of-line storage, in
// Swift: the old structure must say the new slot is appended (its out-of-line size is the slot's index); then the
// storage grows (growOutOfLineStorage), the value is stored and the new structure set, as putDirectInternal orders it,
// with one barrier for the cell. Anything else (a rare-data offset, indexed storage, no cell) takes the slow path.
@_silgen_name("swift_llint_put_by_id_grow_transition_tail")
@convention(preserve: "x19-x24,d8-d15")
@inline(never)
func llintPutByIdGrowTransition(_ md: MetadataTable, _ pb: BytecodePtr, _ numberTag: UInt64, _ notCellMask: NotCellMask,
    _ pc: UInt, _ cfr: CallFrame, _ table: DispatchTable, _ x23: CodeBlockView, _ x24: UnlinkedCodeBlockView) {
  let rb = LLIntBounds(x23, x24)
  let win = pb.stream(rb).window(pc, 7)
  let f = cfr.open(x23, rb)
  let w = win.u32(1) // base, property, value, flags
  let meta = md.entry(11, UInt32(UInt8(truncatingIfNeeded: win.u16(5))), size: LLINT_PUT_BY_ID_METADATA_SIZE, align: 8)
  let cell = unsafe JSCellView(f.value(sbyte(w, 0)), notCellMask)
  let k = Int(meta.putByIdOffset) &- LLINT_FIRST_OUT_OF_LINE_OFFSET
  guard let size = cell.structure.outOfLineSize, size == k,
        unsafe cell.growOutOfLineStorage(x23.vm, oldCapacity: outOfLineCapacity(forSize: k), newCapacity: outOfLineCapacity(forSize: k &+ 1))
  else { become llintPutByIdSlow(md, pb, numberTag, notCellMask, pc, cfr, table, x23, x24) }
  cell.setProperty(meta.putByIdOffset, canaryValue(f.value(sbyte(w, 2)), numberTag))
  unsafe cell.setStructureID(meta.putByIdNewStructureID)
  if cell.isBlackAfterFence { cfr.writeBarrier(cell) }
  become table[UInt8(truncatingIfNeeded: win.u16(5) &>> 8)](md, pb, numberTag, notCellMask, pc &+ 6, cfr, table, x23, x24, rb)
}
#endif

// A direct put the store cache served on a site with no cache yet: give the site the monomorphic cache the C++ slow path
// would have (a direct put needs no structure chain), so its next runs take op_put_by_id's fast path instead of this
// tail (otherwise such sites, first served here, never cache).
@inline(always)
@unsafe func cacheDirectPutIfEmpty(_ w: UInt32, _ win: InstructionWindow, _ md: MetadataTable, _ x23: CodeBlockView, _ cfr: CallFrame,
                           oldID: UInt32, offset: Int32, newID: UInt32) {
  guard byte(w, 3) & 1 != 0 else { return }
  let meta = md.entry(11, UInt32(UInt8(truncatingIfNeeded: win.u16(5))), size: LLINT_PUT_BY_ID_METADATA_SIZE, align: 8)
  guard meta.cachedStructureID == 0 else { return }
  unsafe meta.cacheDirectPutById(oldID: oldID, offset: offset, newID: newID)
  if x23.cell.isBlackAfterFence { cfr.writeBarrier(x23.cell) }
}

@_silgen_name("swift_llint_put_by_id_slow")
@convention(preserve: "x19-x24,d8-d15")
@inline(never)
func llintPutByIdSlow(_ md: MetadataTable, _ pb: BytecodePtr, _ numberTag: UInt64, _ notCellMask: NotCellMask,
    _ pc: UInt, _ cfr: CallFrame, _ table: DispatchTable, _ x23: CodeBlockView, _ x24: UnlinkedCodeBlockView) {
#if !LLINT_NO_MEGAMORPHIC
  // the VM's megamorphic store cache before the C call: a replace, or a transition that keeps the butterfly
  // (the store cache's StoreEntry; filled by llint_slow_path_put_by_id and the JIT's megamorphic put ICs).
  do {
    let rb = LLIntBounds(x23, x24)
    let win = pb.stream(rb).window(pc, 7)
    let f = cfr.open(x23, rb)
    let w = win.u32(1) // base, property, value, flags
    let base = f.value(sbyte(w, 0))
    if base & notCellMask == 0 {
      let cell = unsafe JSCellView(base, notCellMask)
      if let t = x23.vm.megamorphicStoreTarget(cell, x24.identifierUID(Int(byte(w, 1)))) {
        if t.reallocating {
          // Butterfly primitives 1a for the store cache: a transition that grows the out-of-line storage, as
          // llintPutByIdGrowTransition takes it (the new slot the next one; growOutOfLineStorage refuses
          // ArrayStorage and copy-on-write).
          let k = Int(t.offset) &- LLINT_FIRST_OUT_OF_LINE_OFFSET
          if let size = cell.structure.outOfLineSize, size == k,
             outOfLineCapacity(forSize: k &+ 1) > outOfLineCapacity(forSize: k),
             unsafe cell.growOutOfLineStorage(x23.vm, oldCapacity: outOfLineCapacity(forSize: k), newCapacity: outOfLineCapacity(forSize: k &+ 1)) {
#if !LLINT_MEGA_GROW_NEG
            cell.setProperty(t.offset, canaryValue(f.value(sbyte(w, 2)), numberTag))
#endif
            let oldID = cell.structureID
            unsafe cell.setStructureID(t.newStructureID)
            if cell.isBlackAfterFence { cfr.writeBarrier(cell) }
            unsafe cacheDirectPutIfEmpty(w, win, md, x23, cfr, oldID: oldID, offset: t.offset, newID: t.newStructureID)
            become table[UInt8(truncatingIfNeeded: win.u16(5) &>> 8)](md, pb, numberTag, notCellMask, pc &+ 6, cfr, table, x23, x24, rb)
          }
        } else {
        let oldID = cell.structureID
        let transition = t.newStructureID != cell.structureID
        if transition { unsafe cell.setStructureID(t.newStructureID) }
        let v = canaryValue(f.value(sbyte(w, 2)), numberTag)
        cell.setProperty(t.offset, v)
        if (transition || (v & notCellMask == 0 && v != 0)) && cell.isBlackAfterFence { cfr.writeBarrier(cell) }
        unsafe cacheDirectPutIfEmpty(w, win, md, x23, cfr, oldID: oldID, offset: t.offset, newID: transition ? t.newStructureID : 0)
        become table[UInt8(truncatingIfNeeded: win.u16(5) &>> 8)](md, pb, numberTag, notCellMask, pc &+ 6, cfr, table, x23, x24, rb)
        }
      }
    }
  }
#endif
  // Own properties C++ puts by hand, never cached (after the store cache, which serves most slow puts; before it
  // these checks would cost every slow put): RegExp lastIndex (RegExpObject::put; writable unless frozen) and
  // Array length (JSArray::put, an int32 >= 0 so toUInt32 is exact, then setLength). Not for direct puts.
  do {
    let rb = LLIntBounds(x23, x24)
    let win = pb.stream(rb).window(pc, 7)
    let f = cfr.open(x23, rb)
    let w = win.u32(1) // base, property, value, flags
    let base = f.value(sbyte(w, 0))
    if base & notCellMask == 0, byte(w, 3) & 1 == 0 {
      let cell = unsafe JSCellView(base, notCellMask)
      let t = cell.jsType
      if t == LLINT_JSTYPE_REGEXP_OBJECT || t == LLINT_JSTYPE_ARRAY {
        let uid = x24.identifierUID(Int(byte(w, 1)))
        let v = canaryValue(f.value(sbyte(w, 2)), numberTag)
        if t == LLINT_JSTYPE_REGEXP_OBJECT, uid == x23.vm.lastIndexUID, cell.regExpLastIndexIsWritable {
          cell.setRegExpLastIndex(v)
          if v & notCellMask == 0 && v != 0 && cell.isBlackAfterFence { cfr.writeBarrier(cell) }
          become table[UInt8(truncatingIfNeeded: win.u16(5) &>> 8)](md, pb, numberTag, notCellMask, pc &+ 6, cfr, table, x23, x24, rb)
        }
        if t == LLINT_JSTYPE_ARRAY, uid == x23.vm.lengthUID, v >= numberTag, Int32(truncatingIfNeeded: v) >= 0,
           cell.setArrayLength(x23.vm, Int(Int32(truncatingIfNeeded: v))) {
          become table[UInt8(truncatingIfNeeded: win.u16(5) &>> 8)](md, pb, numberTag, notCellMask, pc &+ 6, cfr, table, x23, x24, rb)
        }
      }
    }
  }
#if !LLINT_NO_GETTER_CALLS
  // A [[Set]] that reaches a JS setter: the megamorphic getter
  // cache's entry for (structure, uid) is the first property on the chain, an accessor at holder / offset, which is
  // what a put would find too (llint_slow_path_put_by_id fills it for cacheable setters). Not for direct puts.
  do {
    let rb = LLIntBounds(x23, x24)
    let win = pb.stream(rb).window(pc, 7)
    let w = win.u32(1)
    let base = cfr.open(x23, rb).value(sbyte(w, 0))
    if byte(w, 3) & 1 == 0, base & notCellMask == 0,
       x23.vm.megamorphicGetter(unsafe JSCellView(base, notCellMask), x24.identifierUID(Int(byte(w, 1)))) != nil {
      become llintPutByIdMegamorphicSetterCall(md, pb, numberTag, notCellMask, pc, cfr, table, x23, x24)
    }
  }
#endif
  become llintPutByIdSlowC(md, pb, numberTag, notCellMask, pc, cfr, table, x23, x24)
}

@_silgen_name("swift_llint_put_by_id_slow_c")
@convention(preserve: "x19-x24,d8-d15")
@inline(never)
func llintPutByIdSlowC(_ md: MetadataTable, _ pb: BytecodePtr, _ numberTag: UInt64, _ notCellMask: NotCellMask,
    _ pc: UInt, _ cfr: CallFrame, _ table: DispatchTable, _ x23: CodeBlockView, _ x24: UnlinkedCodeBlockView) {
  guard let p = callSlowPath(llint_slow_path_put_by_id, pc, cfr, pb) else { become llintThrow(md, pb, numberTag, notCellMask, pc, cfr, table, x23, x24) }
  let next = p &+ 6
  do { let rb = LLIntBounds(x23, x24); become table[pb.stream(rb).u8(next)](md, pb, numberTag, notCellMask, next, cfr, table, x23, x24, rb) }
}

#if !LLINT_NO_GETTER_CALLS
// The setter of the accessor the megamorphic getter cache found for a put_by_id (narrow): called with `this` and the
// value in the getter call's kind of frame, returning through llintRetentry_PutById (which continues after the put).
@_silgen_name("swift_llint_put_by_id_mega_setter_call")
@convention(preserve: "x19-x24,d8-d15")
@_semantics("experimental.fp_lr_are_data")
@inline(never)
func llintPutByIdMegamorphicSetterCall(_ md: MetadataTable, _ pb: BytecodePtr, _ numberTag: UInt64, _ notCellMask: NotCellMask,
    _ pc: UInt, _ cfr: CallFrame, _ table: DispatchTable, _ x23: CodeBlockView, _ x24: UnlinkedCodeBlockView) {
  let rb = LLIntBounds(x23, x24)
  let win = pb.stream(rb).window(pc, 7)
  let w = win.u32(1) // base, property, value, flags
  let f = cfr.open(x23, rb)
  let base = f.value(sbyte(w, 0))
  guard base & notCellMask == 0,
        let e = x23.vm.megamorphicGetter(unsafe JSCellView(base, notCellMask), x24.identifierUID(Int(byte(w, 1)))) else {
    become llintPutByIdSlowC(md, pb, numberTag, notCellMask, pc, cfr, table, x23, x24)
  }
  let getterSetter = e.holder.property(e.offset)
  guard getterSetter & notCellMask == 0, unsafe JSCellView(getterSetter, notCellMask).jsType == LLINT_JSTYPE_GETTER_SETTER else {
    become llintPutByIdSlowC(md, pb, numberTag, notCellMask, pc, cfr, table, x23, x24)
  }
  let setter = unsafe JSCellView(getterSetter, notCellMask).getterSetterSetter
  guard setter != 0, setter & notCellMask == 0,
        case .jsFunction(let code, let codeBlock) = unsafe LLIntFrameOps.virtualLookup(setter, codeOffset: LLINT_EXECUTABLE_JIT_CODE_FOR_CALL_ARITY,
                                            codeBlockOffset: LLINT_FUNCTION_EXECUTABLE_CODE_BLOCK_FOR_CALL) else {
    become llintPutByIdSlowC(md, pb, numberTag, notCellMask, pc, cfr, table, x23, x24)
  }
  cfr.storeCallSiteIndex(pc)
#if LLINT_SETTER_NEG
  let value = UInt64(LLINT_JSVALUE_UNDEFINED)  // negative control: the setter sees undefined
#else
  let value = f.value(sbyte(w, 2))
#endif
  unsafe LLIntRegs.setSP(CallFrame.pushSetterFrame(belowSP: LLIntRegs.sp(), callee: setter, codeBlock: codeBlock, thisValue: base,
                                            argument: value))
  LLIntRegs.callReturningTo(code, llintRetentry_PutById, md, pb, numberTag, notCellMask, codeBlock, code.raw, 0)
}
#endif

@_silgen_name("swift_llint_put_by_id_transition_barrier")
@convention(preserve: "x19-x24,d8-d15")
@inline(never)
func llintPutByIdTransitionBarrier(_ md: MetadataTable, _ pb: BytecodePtr, _ numberTag: UInt64, _ notCellMask: NotCellMask,
    _ pc: UInt, _ cfr: CallFrame, _ table: DispatchTable, _ x23: CodeBlockView, _ x24: UnlinkedCodeBlockView) {
  let bs = pb.stream(x24)
  let f = cfr.open(x23)
  let w = bs.bytes4(pc, 1)
  let cell = unsafe JSCellView(cell: f.value(sbyte(w, 0)))
  cfr.writeBarrier(cell)
  let meta = md.entry(11, UInt32(bs.u8(pc &+ 5)), size: LLINT_PUT_BY_ID_METADATA_SIZE, align: 8)
  let v = canaryValue(f.value(sbyte(w, 2)), numberTag)
  cell.setProperty(meta.putByIdOffset, v)
  if v & notCellMask == 0 && v != 0 {
    if cell.isBlackAfterFence { cfr.writeBarrier(cell) }
  }
  let next = pc &+ 6
  do { let rb = LLIntBounds(x23, x24); become table[pb.stream(rb).u8(next)](md, pb, numberTag, notCellMask, next, cfr, table, x23, x24, rb) }
}

@_silgen_name("swift_llint_put_by_id_barrier")
@convention(preserve: "x19-x24,d8-d15")
@inline(never)
func llintPutByIdBarrier(_ md: MetadataTable, _ pb: BytecodePtr, _ numberTag: UInt64, _ notCellMask: NotCellMask,
    _ pc: UInt, _ cfr: CallFrame, _ table: DispatchTable, _ x23: CodeBlockView, _ x24: UnlinkedCodeBlockView) {
  unsafe cfr.writeBarrier(JSCellView(cell: cfr.open(x23).operand(pb.stream(x24), pc, 1)))
  let next = pc &+ 6
  do { let rb = LLIntBounds(x23, x24); become table[pb.stream(rb).u8(next)](md, pb, numberTag, notCellMask, next, cfr, table, x23, x24, rb) }
}

// JSArray shapes first (Int32 / Contiguous, then Double) with no extra compares, then typed arrays and strings, then
// ArrayStorage, the rarest; cell.butterfly is loaded only where needed.
@inline(always)
@unsafe func getByValLoad(_ cell: JSCellView, _ property: UInt64, _ x23: CodeBlockView, _ numberTag: UInt64) -> UInt64 {
  let index = UInt32(truncatingIfNeeded: property)
  let shape = cell.indexingTypeAndMisc & LLINT_INDEXING_SHAPE_MASK
  if shape == LLINT_INDEXING_INT32_SHAPE || shape == LLINT_INDEXING_CONTIGUOUS_SHAPE {
    if let elem = cell.butterfly.checkedContiguousLoad(index) {
      return canaryValue(elem, numberTag)
    }
    return 0
  }
  if shape == LLINT_INDEXING_DOUBLE_SHAPE {
    if let d = cell.butterfly.checkedDoubleLoad(index), d == d {
      return canaryValue(boxDouble(d, numberTag), numberTag)
    }
    return 0
  }
  if _fastPath(shape == 0) {
    let jt = cell.jsType
    if _fastPath(jt >= LLINT_JSTYPE_FIRST_TYPED_ARRAY) {
      return unsafe canaryValue(cell.typedArrayLoad(kind: jt &- LLINT_JSTYPE_FIRST_TYPED_ARRAY, index: index, numberTag: numberTag), numberTag)
    }
    if jt == LLINT_JSTYPE_STRING, let ch = cell.fastStringChar(at: index) {
      return canaryValue(x23.vm.singleCharString(ch), numberTag)
    }
    return 0
  }
  if shape &- LLINT_INDEXING_ARRAY_STORAGE_SHAPE <= 2 {
    if let elem = cell.butterfly.checkedArrayStorageLoad(index) {
      return canaryValue(elem, numberTag)
    }
  }
  return 0
}

@section("__TEXT,__swift_llint,regular,pure_instructions")
@_silgen_name("swift_llint_op_get_by_val")
@convention(preserve: "x19-x24,d8-d15")
func opGetByVal(_ md: MetadataTable, _ pb: BytecodePtr, _ numberTag: UInt64, _ notCellMask: NotCellMask,
    _ pc: UInt, _ cfr: CallFrame, _ table: DispatchTable, _ x23: CodeBlockView, _ x24: UnlinkedCodeBlockView, _ bounds: LLIntBounds) {
  let win = pb.stream(bounds).window(pc, 7)
  let f = cfr.open(x23, bounds)
  let w = win.u32(1) // dst, base, property, valueProfile
  let base = f.value(sbyte(w, 1))
  if _fastPath(base & notCellMask == 0) {
    let w2 = win.u16(5)
    let meta = md.entry(39, UInt32(UInt8(truncatingIfNeeded: w2)), size: LLINT_ARRAY_PROFILE_METADATA_SIZE, align: 4)
    let cell = unsafe JSCellView(base, notCellMask)
    unsafe meta.setLastSeenStructureID(cell.structureID)
    let property = f.value(sbyte(w, 2))
    if _fastPath(property >= numberTag) {
      let v = unsafe getByValLoad(cell, property, x23, numberTag)
      if _fastPath(v != 0) {
        f.write(sbyte(w, 0), v)
        md.profileValue(UInt32(byte(w, 3)), v)
        become table[UInt8(truncatingIfNeeded: w2 &>> 8)](md, pb, numberTag, notCellMask, pc &+ 6, cfr, table, x23, x24, bounds)
      }
    }
  }
  become llintGetByValSlow(md, pb, numberTag, notCellMask, pc, cfr, table, x23, x24)
}

// what JSC's getByVal answers without a lookup for an int32 subscript the fast path declined: undefined for
// an original Int32 / Contiguous / Double array (copy-on-write included) read out of bounds or at a hole while the array
// prototype chain is sane (recording ArrayProfile OutOfBounds where the C++ path does: all but a Contiguous hole), and
// a DirectArguments element. nil: the C++ slow path.
@inline(always)
func getByValIndexedSlowFast(_ cell: JSCellView, _ key: UInt64, _ x23: CodeBlockView, _ meta: MetadataEntry,
                             _ numberTag: UInt64) -> UInt64? {
  guard key >= numberTag, Int32(truncatingIfNeeded: key) >= 0 else { return nil }
  let index = UInt32(truncatingIfNeeded: key)
  if cell.jsType == LLINT_JSTYPE_DIRECT_ARGUMENTS { return cell.directArgumentIfQuick(index) }
  let indexing = cell.indexingTypeAndMisc
  let shape = indexing & LLINT_INDEXING_SHAPE_MASK
  guard shape == LLINT_INDEXING_INT32_SHAPE || shape == LLINT_INDEXING_CONTIGUOUS_SHAPE || shape == LLINT_INDEXING_DOUBLE_SHAPE else { return nil }
  let globalObject = x23.globalObject
  if indexing & LLINT_INDEXING_IS_ARRAY == 0 {
    // A plain object's vector: a hole or past it is undefined when its prototype is Object.prototype and the array
    // prototype chain is sane (Object.prototype has no indexed properties), the object overrides no getOwnPropertySlot
    // and may have no indexed accessors. getByVal marks a non-array OutOfBounds.
    guard cell.jsType >= LLINT_JSTYPE_OBJECT, cell.typeFlags & LLINT_TYPE_FLAG_OVERRIDES_GET_OWN_PROPERTY_SLOT == 0,
          indexing & LLINT_MAY_HAVE_INDEXED_ACCESSORS == 0,
          cell.structure.prototype == globalObject.objectPrototype, globalObject.arrayPrototypeChainIsSane else { return nil }
    if let word = cell.butterfly.wordIfInLength(index) {
      if shape == LLINT_INDEXING_DOUBLE_SHAPE {
        guard word == Double.nan.bitPattern else { return nil }
      } else {
        guard word == 0 else { return nil }
      }
    }
    meta.addArrayProfileFlags(LLINT_ARRAY_PROFILE_OUT_OF_BOUNDS)
#if LLINT_GBV_OBJECT_HOLE_NEG
    return LLINT_JSVALUE_NULL  // negative control
#else
    return LLINT_JSVALUE_UNDEFINED
#endif
  }
  guard globalObject.isOriginalArrayStructure(cell.structureID, indexing: indexing), globalObject.arrayPrototypeChainIsSane else { return nil }
  var outOfBounds = true
  if let word = cell.butterfly.wordIfInLength(index) {
    if shape == LLINT_INDEXING_DOUBLE_SHAPE {
      guard Double(bitPattern: word).isNaN, word == Double.nan.bitPattern else { return nil }  // PNaN: the hole
    } else {
      guard word == 0 else { return nil }
      outOfBounds = shape != LLINT_INDEXING_CONTIGUOUS_SHAPE
    }
  }
#if LLINT_GBV_NEG
  return 0x2  // negative control: null instead of undefined
#else
  if outOfBounds { meta.addArrayProfileFlags(LLINT_ARRAY_PROFILE_OUT_OF_BOUNDS) }
  return LLINT_JSVALUE_UNDEFINED
#endif
}

@_silgen_name("swift_llint_get_by_val_slow")
@convention(preserve: "x19-x24,d8-d15")
@inline(never)
func llintGetByValSlow(_ md: MetadataTable, _ pb: BytecodePtr, _ numberTag: UInt64, _ notCellMask: NotCellMask,
    _ pc: UInt, _ cfr: CallFrame, _ table: DispatchTable, _ x23: CodeBlockView, _ x24: UnlinkedCodeBlockView) {
#if !LLINT_NO_MEGAMORPHIC
  // base[string] through the megamorphic load cache when the key is a resolved atom string (the uid the
  // C++ slow path fills the cache with; index-like atoms are never filled, so they miss).
  do {
    let rb = LLIntBounds(x23, x24)
    let win = pb.stream(rb).window(pc, 7)
    let f = cfr.open(x23, rb)
    let w = win.u32(1) // dst, base, property, valueProfile
    let base = f.value(sbyte(w, 1))
    let key = f.value(sbyte(w, 2))
    if base & notCellMask == 0, key >= numberTag,
       let v = getByValIndexedSlowFast(unsafe JSCellView(base, notCellMask), key, x23, md.entry(39, UInt32(win.u16(5) & 0xff), size: LLINT_ARRAY_PROFILE_METADATA_SIZE, align: 4), numberTag) {
      f.write(sbyte(w, 0), v)
      md.profileValue(UInt32(byte(w, 3)), v)
      become table[UInt8(truncatingIfNeeded: win.u16(5) &>> 8)](md, pb, numberTag, notCellMask, pc &+ 6, cfr, table, x23, x24, rb)
    }
    // arr[-1] on an array that definitely lacks "-1" (stack[stack.length - 1] on an empty stack): undefined, with no
    // array-profile change (getByVal's index path never sees a negative key).
    if base & notCellMask == 0, key == (numberTag | UInt64(UInt32(bitPattern: -1))),
       unsafe JSCellView(base, notCellMask).jsType == LLINT_JSTYPE_ARRAY,
       x23.globalObject.definitelyNegativeOneMiss(unsafe JSCellView(base, notCellMask)) {
#if LLINT_NEG_ONE_NEG
      let v = key  // negative control
#else
      let v = UInt64(LLINT_JSVALUE_UNDEFINED)
#endif
      f.write(sbyte(w, 0), v)
      md.profileValue(UInt32(byte(w, 3)), v)
      become table[UInt8(truncatingIfNeeded: win.u16(5) &>> 8)](md, pb, numberTag, notCellMask, pc &+ 6, cfr, table, x23, x24, rb)
    }
    // array["44"]: an index-like string key read as the index (getByVal's toPropertyKey + parseIndex). Holes and the
    // rest go to C++.
    if (base | key) & notCellMask == 0, unsafe JSCellView(base, notCellMask).jsType == LLINT_JSTYPE_ARRAY,
       let i = unsafe JSCellView(key, notCellMask).stringIndexKey {
#if LLINT_STRING_INDEX_NEG
      let v = getByValLoad(unsafe JSCellView(base, notCellMask), numberTag | UInt64(UInt32(bitPattern: i) &+ 1), x23, numberTag)
#else
      let v = unsafe getByValLoad(unsafe JSCellView(base, notCellMask), numberTag | UInt64(UInt32(bitPattern: i)), x23, numberTag)
#endif
      if v != 0 {
        f.write(sbyte(w, 0), v)
        md.profileValue(UInt32(byte(w, 3)), v)
        become table[UInt8(truncatingIfNeeded: win.u16(5) &>> 8)](md, pb, numberTag, notCellMask, pc &+ 6, cfr, table, x23, x24, rb)
      }
    }
    if (base | key) & notCellMask == 0, let uid = unsafe JSCellView(key, notCellMask).propertyKeyUID {
      // array["length"]: the megamorphic cache never holds length (arrays answer it outside their property tables);
      // a JSArray with indexed storage answers publicLength, as op_get_length's ArrayLength mode does.
      let cell0 = unsafe JSCellView(base, notCellMask)
      if uid == x23.vm.lengthUID, cell0.jsType == LLINT_JSTYPE_ARRAY, cell0.indexingTypeAndMisc & LLINT_INDEXING_SHAPE_MASK != 0 {
        let length = cell0.butterfly.publicLengthInt32
        if length >= 0 {
          let v = canaryValue(boxInt32(length, numberTag), numberTag)
          f.write(sbyte(w, 0), v)
          md.profileValue(UInt32(byte(w, 3)), v)
          become table[UInt8(truncatingIfNeeded: win.u16(5) &>> 8)](md, pb, numberTag, notCellMask, pc &+ 6, cfr, table, x23, x24, rb)
        }
      }
      if let v = x23.vm.megamorphicLoad(unsafe JSCellView(base, notCellMask), uid) {
        f.write(sbyte(w, 0), v)
        md.profileValue(UInt32(byte(w, 3)), v)
        become table[UInt8(truncatingIfNeeded: win.u16(5) &>> 8)](md, pb, numberTag, notCellMask, pc &+ 6, cfr, table, x23, x24, rb)
      }
#if !LLINT_NO_GETTER_CALLS
      // A JS getter through the megamorphic getter cache (llintFillMegamorphicLoadCache fills it for atom and symbol
      // keys), such as a static getter read as `this.constructor[Symbol.species]`.
      if x23.vm.megamorphicGetter(unsafe JSCellView(base, notCellMask), uid) != nil {
        become llintGetByValMegamorphicGetterCall(md, pb, numberTag, notCellMask, pc, cfr, table, x23, x24)
      }
#endif
      // A dictionary base (an object used as a map): its own property-table lookup and the chain's. An absent key is undefined (the megamorphic cache never
      // holds a miss on a dictionary, so no fill is pre-empted). An own data property is answered and recorded in the
      // megamorphic cache as the C++ fill would record it, so a repeated key hits the cache; a prototype hit through a
      // dictionary is not cacheable there and is just answered.
      let cell = unsafe JSCellView(base, notCellMask)
      if cell.structure.isDictionary, unsafe JSCellView(key, notCellMask).isNonIndexKey,
         let r = unsafe cell.lookUpDataPropertyDetail(uid, notCellMask: notCellMask) {
        if r.found && r.own && r.offset >= 0 && r.offset <= 0xffff {
          swift_llint_megamorphic_fill_own_hit(x23.vm.raw, cell.raw, uid.raw, UInt16(truncatingIfNeeded: r.offset))
        }
#if LLINT_DICT_MISS_NEG
        let v = r.found ? r.value : UInt64(LLINT_JSVALUE_NULL)  // negative control
#else
        let v = r.value
#endif
        f.write(sbyte(w, 0), v)
        md.profileValue(UInt32(byte(w, 3)), v)
        become table[UInt8(truncatingIfNeeded: win.u16(5) &>> 8)](md, pb, numberTag, notCellMask, pc &+ 6, cfr, table, x23, x24, rb)
      }
    }
  }
#endif
  become llintGetByValSlowC(md, pb, numberTag, notCellMask, pc, cfr, table, x23, x24)
}

@_silgen_name("swift_llint_get_by_val_slow_c")
@convention(preserve: "x19-x24,d8-d15")
@inline(never)
func llintGetByValSlowC(_ md: MetadataTable, _ pb: BytecodePtr, _ numberTag: UInt64, _ notCellMask: NotCellMask,
    _ pc: UInt, _ cfr: CallFrame, _ table: DispatchTable, _ x23: CodeBlockView, _ x24: UnlinkedCodeBlockView) {
  guard let p = callSlowPath(llint_slow_path_get_by_val, pc, cfr, pb) else { become llintThrow(md, pb, numberTag, notCellMask, pc, cfr, table, x23, x24) }
  let next = p &+ 6
  do { let rb = LLIntBounds(x23, x24); become table[pb.stream(rb).u8(next)](md, pb, numberTag, notCellMask, next, cfr, table, x23, x24, rb) }
}

#if !LLINT_NO_GETTER_CALLS
// llintGetByIdMegamorphicGetterCall for op_get_by_val (narrow): a getter found in the megamorphic getter cache for an
// atom or symbol key, called with the frame pushGetterFrame builds; the result returns through llintRetentry_GetByVal (the
// return location the JIT's getter calls already use: dst and value profile of the get_by_val at the call site).
@_silgen_name("swift_llint_get_by_val_mega_getter_call")
@convention(preserve: "x19-x24,d8-d15")
@_semantics("experimental.fp_lr_are_data")
@inline(never)
func llintGetByValMegamorphicGetterCall(_ md: MetadataTable, _ pb: BytecodePtr, _ numberTag: UInt64, _ notCellMask: NotCellMask,
    _ pc: UInt, _ cfr: CallFrame, _ table: DispatchTable, _ x23: CodeBlockView, _ x24: UnlinkedCodeBlockView) {
  let rb = LLIntBounds(x23, x24)
  let win = pb.stream(rb).window(pc, 7)
  let w = win.u32(1)
  let f = cfr.open(x23, rb)
  let base = f.value(sbyte(w, 1))
  let key = f.value(sbyte(w, 2))
  guard (base | key) & notCellMask == 0, let uid = unsafe JSCellView(key, notCellMask).propertyKeyUID,
        let e = x23.vm.megamorphicGetter(unsafe JSCellView(base, notCellMask), uid) else {
    become llintGetByValSlowC(md, pb, numberTag, notCellMask, pc, cfr, table, x23, x24)
  }
  let getterSetter = e.holder.property(e.offset)
  guard getterSetter & notCellMask == 0, unsafe JSCellView(getterSetter, notCellMask).jsType == LLINT_JSTYPE_GETTER_SETTER else {
    become llintGetByValSlowC(md, pb, numberTag, notCellMask, pc, cfr, table, x23, x24)
  }
  let getter = unsafe JSCellView(getterSetter, notCellMask).getterSetterGetter
  guard case .jsFunction(let code, let codeBlock) = unsafe LLIntFrameOps.virtualLookup(getter, codeOffset: LLINT_EXECUTABLE_JIT_CODE_FOR_CALL_ARITY,
                                            codeBlockOffset: LLINT_FUNCTION_EXECUTABLE_CODE_BLOCK_FOR_CALL) else {
    become llintGetByValSlowC(md, pb, numberTag, notCellMask, pc, cfr, table, x23, x24)
  }
  cfr.storeCallSiteIndex(pc)
#if LLINT_GBV_GETTER_NEG
  let thisValue = UInt64(LLINT_JSVALUE_UNDEFINED)  // negative control
#else
  let thisValue = base
#endif
  unsafe LLIntRegs.setSP(CallFrame.pushGetterFrame(belowSP: LLIntRegs.sp(), callee: getter, codeBlock: codeBlock, thisValue: thisValue))
  LLIntRegs.callReturningTo(code, llintRetentry_GetByVal, md, pb, numberTag, notCellMask, codeBlock, code.raw, 0)
}
#endif

// The resolve types in order of frequency: GlobalVar / GlobalLexicalVar, ClosureVar (mostly at depth 0), then
// GlobalProperty / ModuleVar.
@inline(always)
func resolveScopeCore(_ meta: MetadataEntry, _ f: FrameSpan, _ scopeSlot: Int) -> UInt64 {
  let type = meta.cachedStructureID
  if _fastPath(type &- 1 < 2) {
#if LLINT_SCOPE_NEG
    return LLINT_JSVALUE_UNDEFINED
#else
    return meta.resolveScopeConstantScope
#endif
  }
  if _fastPath(type == 3) {
    var scope = f.read(scopeSlot)
    var depth = meta.resolveScopeDepthOrEpoch
    while _slowPath(depth != 0) {
      scope = unsafe scopeChainCell(scope).nextScope
      depth &-= 1
    }
    return scope
  }
  if type == 0 {
    let scope = meta.resolveScopeConstantScope
    return unsafe scopeChainCell(scope).globalLexicalBindingEpoch == meta.resolveScopeDepthOrEpoch ? scope : 0
  }
  if type == 5 {
    return meta.resolveScopeConstantScope
  }
  return 0
}

@section("__TEXT,__swift_llint,regular,pure_instructions")
@_silgen_name("swift_llint_op_resolve_scope")
@convention(preserve: "x19-x24,d8-d15")
func opResolveScope(_ md: MetadataTable, _ pb: BytecodePtr, _ numberTag: UInt64, _ notCellMask: NotCellMask,
    _ pc: UInt, _ cfr: CallFrame, _ table: DispatchTable, _ x23: CodeBlockView, _ x24: UnlinkedCodeBlockView, _ bounds: LLIntBounds) {
  let win = pb.stream(bounds).window(pc, 8)
  let f = cfr.open(x23, bounds)
  let w = win.u32(0) // opcode, dst, scope, var
  let w2 = win.u16(6)
  let meta = md.entry(30, UInt32(UInt8(truncatingIfNeeded: w2)), size: LLINT_RESOLVE_SCOPE_METADATA_SIZE, align: 8)
  let scope = resolveScopeCore(meta, f, sbyte(w, 2))
  if _fastPath(scope != 0) {
    canaryTrap()
    f.write(sbyte(w, 1), scope)
    become table[UInt8(truncatingIfNeeded: w2 &>> 8)](md, pb, numberTag, notCellMask, pc &+ 7, cfr, table, x23, x24, bounds)
  }
  become llintResolveScopeRare(md, pb, numberTag, notCellMask, pc, cfr, table, x23, x24)
}

// The resolve types in order of frequency: GlobalVar / GlobalLexicalVar, ClosureVar, then GlobalProperty.
@inline(always)
@unsafe func getFromScopeCore(_ meta: MetadataEntry, _ f: FrameSpan, _ scopeSlot: Int, _ numberTag: UInt64) -> UInt64 {
  let type = meta.cachedStructureID & 1023
  if _fastPath(type &- 1 < 2) {
#if LLINT_SCOPE_NEG
    return canaryValue(meta.scopeOperandValue ^ 1, numberTag)
#else
    return canaryValue(meta.scopeOperandValue, numberTag)
#endif
  }
  if _fastPath(type == 3) {
    let scope = unsafe f.bytecodeCellOperand(scopeSlot)
    return canaryValue(scope.lexicalVar(meta.scopeAccessOperand), numberTag)
  }
  if type == 0 {
    let scope = unsafe f.bytecodeCellOperand(scopeSlot)
    if scope.structureID == meta.scopeAccessStructureOrWatchpoint {
      let offset = Int32(truncatingIfNeeded: meta.scopeAccessOperand)
      return canaryValue(scope.property(offset), numberTag)
    }
  }
  return 0
}

@section("__TEXT,__swift_llint,regular,pure_instructions")
@_silgen_name("swift_llint_op_get_from_scope")
@convention(preserve: "x19-x24,d8-d15")
func opGetFromScope(_ md: MetadataTable, _ pb: BytecodePtr, _ numberTag: UInt64, _ notCellMask: NotCellMask,
    _ pc: UInt, _ cfr: CallFrame, _ table: DispatchTable, _ x23: CodeBlockView, _ x24: UnlinkedCodeBlockView, _ bounds: LLIntBounds) {
  let win = pb.stream(bounds).window(pc, 10)
  let f = cfr.open(x23, bounds)
  let w = win.u32(0) // opcode, dst, scope, var
  let w2 = win.u32(6) // offset, valueProfile, metadataID, next opcode
  let meta = md.entry(31, UInt32(byte(w2, 2)), size: LLINT_SCOPE_ACCESS_METADATA_SIZE, align: 8)
  let v = unsafe getFromScopeCore(meta, f, sbyte(w, 2), numberTag)
  if _fastPath(v != 0) {
    md.profileValue(UInt32(byte(w2, 1)), v)
    f.write(sbyte(w, 1), v)
    become table[byte(w2, 3)](md, pb, numberTag, notCellMask, pc &+ 9, cfr, table, x23, x24, bounds)
  }
  become llintGetFromScopeRare(md, pb, numberTag, notCellMask, pc, cfr, table, x23, x24)
}
