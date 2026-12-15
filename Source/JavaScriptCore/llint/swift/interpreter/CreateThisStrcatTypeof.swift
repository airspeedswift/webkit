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

// op_create_this's inline allocation, op_strcat of two or three strings, and op_typeof.

// op_create_this's allocation inline (JIT::emit_op_create_this): a JSFunction callee with rare data, the
// metadata's cached callee equal to it (or seenMultipleCalleeObjects), and room in the profile allocator's interval.
// false = the C++ slow path (which also updates the cached callee and the profile).
import SwiftLLIntViews

@inline(always)
func createThisW<W: OperandWidth>(_: W.Type, _ pc: UInt, _ cfr: CallFrame, _ x23: CodeBlockView,
                                  _ md: MetadataTable, _ pb: BytecodePtr, _ notCellMask: NotCellMask,
                                  _ bounds: LLIntBounds) -> Bool {
  let bs = pb.stream(bounds)
  let f = cfr.open(x23, bounds)
  let callee = f.operandW(W.self, bs, pc, 2)
  guard _fastPath(callee & notCellMask == 0) else { return false }
  let function = unsafe JSCellView(callee, notCellMask)
  guard _fastPath(function.jsType == LLINT_JSTYPE_JS_FUNCTION), let rare = FunctionRareDataView(function: function) else { return false }
  guard let profile = rare.thisObjectProfile else { return false }
  let meta = md.entry(Int(LLINT_OP_CREATE_THIS), W.uns(bs, pc, 4), size: LLINT_CREATE_THIS_METADATA_SIZE, align: 8)
  let cached = meta.createThisCachedCallee
  guard _fastPath(cached == UInt(callee) || cached == 1) else { return false }
  guard let object = profile.allocateThisObject(x23.vm) else { return false }
  f.write(W.reg(bs, pc, 1), object)
  return true
}

// op_strcat of 2 or 3 JSStrings (src, src - 1, src - 2: jsStringFromRegisterArray's order) as an inline
// rope; anything else (other counts, a non-string, an empty string, the length limit) is the C++ slow path.
@inline(always)
func strcatW<W: OperandWidth>(_: W.Type, _ pc: UInt, _ cfr: CallFrame, _ x23: CodeBlockView, _ pb: BytecodePtr,
                              _ notCellMask: NotCellMask, _ bounds: LLIntBounds) -> Bool {
  let bs = pb.stream(bounds)
  let f = cfr.open(x23, bounds)
  let src = W.reg(bs, pc, 2)
  let count = W.uns(bs, pc, 3)
  guard _fastPath(count == 2 || count == 3) else { return false }
  let s0 = f.value(src)
  let s1 = f.value(src &- 1)
  let s2 = count == 3 ? f.value(src &- 2) : 0
  guard (s0 | s1 | s2) & notCellMask == 0, unsafe JSCellView(s0, notCellMask).jsType == LLINT_JSTYPE_STRING,
        unsafe JSCellView(s1, notCellMask).jsType == LLINT_JSTYPE_STRING,
        unsafe count == 2 || JSCellView(s2, notCellMask).jsType == LLINT_JSTYPE_STRING else { return false }
  // as jsStringFromRegisterArray's RopeBuilder, which skips empty strings: no fiber gives the empty string,
  // one gives that string itself, two or three a rope.
  let a = unsafe JSCellView(s0, notCellMask), b = unsafe JSCellView(s1, notCellMask)
  let c: JSCellView? = count == 3 ? unsafe JSCellView(s2, notCellMask) : nil
  let ea = a.jsStringLengthAndIs8Bit.length == 0, eb = b.jsStringLengthAndIs8Bit.length == 0
  let ec = c.map { $0.jsStringLengthAndIs8Bit.length == 0 } ?? true
  let result: UInt64
  if !ea && !eb && (c == nil || !ec) {
    guard let rope = x23.vm.makeRope(a, b, c) else { return false }
    result = rope
  } else {
    // At least one empty: what is left, in order.
    let first: JSCellView? = !ea ? a : (!eb ? b : (!ec ? c : nil))
    let second: JSCellView? = !ea ? (!eb ? b : (!ec ? c : nil)) : (!eb ? (!ec ? c : nil) : nil)
    let third: JSCellView? = (!ea && !eb && !ec) ? c : nil
    if let x = first, let y = second {
      guard let rope = x23.vm.makeRope(x, y, third) else { return false }
      result = rope
    } else if let x = first {
      result = UInt64(x.raw)
    } else {
      result = x23.vm.smallString(at: LLINT_VM_SMALL_STRING_EMPTY)
    }
  }
  f.write(W.reg(bs, pc, 1), result)
  return true
}

// op_typeof (jsTypeStringForValue) for the cases it decides from the value alone: undefined, null, booleans,
// numbers, strings, symbols, heap BigInts, JSFunctions, and objects that neither masquerade as undefined nor
// override getCallData. The answer is one of VM::smallStrings; anything else is the C++ slow path.
@inline(always)
func typeofW<W: OperandWidth>(_: W.Type, _ pc: UInt, _ cfr: CallFrame, _ x23: CodeBlockView, _ pb: BytecodePtr,
                              _ numberTag: UInt64, _ notCellMask: NotCellMask, _ bounds: LLIntBounds) -> Bool {
  let bs = pb.stream(bounds)
  let f = cfr.open(x23, bounds)
  let v = f.operandW(W.self, bs, pc, 2)
  let which: Int
  if v & notCellMask == 0 {
    let cell = unsafe JSCellView(v, notCellMask)
    let type = cell.jsType
    if type >= LLINT_JSTYPE_OBJECT {
      let flags = cell.typeFlags
      guard flags & LLINT_TYPE_FLAG_MASQUERADES_AS_UNDEFINED == 0 else { return false }
      if type == LLINT_JSTYPE_JS_FUNCTION { which = LLINT_VM_SMALL_STRING_FUNCTION }
      else if flags & LLINT_TYPE_FLAG_OVERRIDES_GET_CALL_DATA == 0 { which = LLINT_VM_SMALL_STRING_OBJECT }
      else { return false }
    } else if type == LLINT_JSTYPE_STRING { which = LLINT_VM_SMALL_STRING_STRING }
    else if type == LLINT_JSTYPE_SYMBOL { which = LLINT_VM_SMALL_STRING_SYMBOL }
    else if type == LLINT_JSTYPE_HEAP_BIGINT { which = LLINT_VM_SMALL_STRING_BIGINT }
    else { return false }
  } else if v & numberTag != 0 { which = LLINT_VM_SMALL_STRING_NUMBER }
  else if v == LLINT_JSVALUE_UNDEFINED { which = LLINT_VM_SMALL_STRING_UNDEFINED }
  else if v == LLINT_JSVALUE_NULL { which = LLINT_VM_SMALL_STRING_OBJECT }
  else if v | 1 == LLINT_JSVALUE_TRUE { which = LLINT_VM_SMALL_STRING_BOOLEAN }
  else { return false }  // a BigInt32 or anything unexpected
#if LLINT_TYPEOF_NEG
  let string = x23.vm.smallString(at: which == LLINT_VM_SMALL_STRING_OBJECT ? LLINT_VM_SMALL_STRING_FUNCTION : which)
#else
  let string = x23.vm.smallString(at: which)
#endif
  guard string != 0 else { return false }
  f.write(W.reg(bs, pc, 1), string)
  return true
}

// The C slow path of narrow op_new_object, in a cold tail of its own so that the handler has no frame.
@_silgen_name("swift_llint_slow_direct_new_object")
@convention(preserve: "x19-x24,d8-d15")
@inline(never)
func llintSlowDirect_NewObject(_ md: MetadataTable, _ pb: BytecodePtr, _ numberTag: UInt64, _ notCellMask: NotCellMask,
    _ pc: UInt, _ cfr: CallFrame, _ table: DispatchTable, _ x23: CodeBlockView, _ x24: UnlinkedCodeBlockView) {
  guard let p = callSlowPath(llint_slow_path_new_object, pc, cfr, pb) else { become llintThrow(md, pb, numberTag, notCellMask, pc, cfr, table, x23, x24) }
  let next = p &+ Narrow.length(3)
  do { let rb = LLIntBounds(x23, x24); become table[pb.stream(rb).u8(next)](md, pb, numberTag, notCellMask, next, cfr, table, x23, x24, rb) }
}

@section("__TEXT,__swift_llint,regular,pure_instructions")
@_silgen_name("swift_llint_op_new_object")
@convention(preserve: "x19-x24,d8-d15")
func opNewObject(_ md: MetadataTable, _ pb: BytecodePtr, _ numberTag: UInt64, _ notCellMask: NotCellMask,
    _ pc: UInt, _ cfr: CallFrame, _ table: DispatchTable, _ x23: CodeBlockView, _ x24: UnlinkedCodeBlockView, _ bounds: LLIntBounds) {
  canaryTrap()
  // allocate from the profile's allocator inline (JIT::emit_op_new_object); the slow path below covers a
  // profile not yet set up and an exhausted interval.
  let win = pb.stream(bounds).window(pc, 5)
  let w = win.u32(1) // dst, inlineCapacity, metadataID, next opcode
  let meta = md.entry(Int(LLINT_OP_NEW_OBJECT), UInt32(byte(w, 2)), size: LLINT_NEW_OBJECT_METADATA_SIZE, align: 8)
  if let profile = meta.newObjectProfile, let object = profile.allocateFinalObject(x23.vm) {
    cfr.open(x23, bounds).write(sbyte(w, 0), object)
    become table[byte(w, 3)](md, pb, numberTag, notCellMask, pc &+ 4, cfr, table, x23, x24, bounds)
  }
  become llintSlowDirect_NewObject(md, pb, numberTag, notCellMask, pc, cfr, table, x23, x24)
}

// The C slow path of narrow op_create_lexical_environment, in a cold tail of its own so that the handler has no frame.
@_silgen_name("swift_llint_slow_direct_create_lexical_environment")
@convention(preserve: "x19-x24,d8-d15")
@inline(never)
func llintSlowDirect_CreateLexicalEnvironment(_ md: MetadataTable, _ pb: BytecodePtr, _ numberTag: UInt64, _ notCellMask: NotCellMask,
    _ pc: UInt, _ cfr: CallFrame, _ table: DispatchTable, _ x23: CodeBlockView, _ x24: UnlinkedCodeBlockView) {
  guard let p = callSlowPath(llint_slow_path_create_lexical_environment, pc, cfr, pb) else { become llintThrow(md, pb, numberTag, notCellMask, pc, cfr, table, x23, x24) }
  let next = p &+ Narrow.length(4)
  do { let rb = LLIntBounds(x23, x24); become table[pb.stream(rb).u8(next)](md, pb, numberTag, notCellMask, next, cfr, table, x23, x24, rb) }
}

@section("__TEXT,__swift_llint,regular,pure_instructions")
@_silgen_name("swift_llint_op_create_lexical_environment")
@convention(preserve: "x19-x24,d8-d15")
func opCreateLexicalEnvironment(_ md: MetadataTable, _ pb: BytecodePtr, _ numberTag: UInt64, _ notCellMask: NotCellMask,
    _ pc: UInt, _ cfr: CallFrame, _ table: DispatchTable, _ x23: CodeBlockView, _ x24: UnlinkedCodeBlockView, _ bounds: LLIntBounds) {
  if createLexicalEnvironmentW(Narrow.self, pc, cfr, x23, pb, notCellMask) {
    let next = pc &+ Narrow.length(4)
    become table[pb.stream(bounds).u8(next)](md, pb, numberTag, notCellMask, next, cfr, table, x23, x24, bounds)
  }
  canaryTrap()
  become llintSlowDirect_CreateLexicalEnvironment(md, pb, numberTag, notCellMask, pc, cfr, table, x23, x24)
}

// The C slow path of narrow op_in_by_val, in a cold tail of its own so that the handler has no frame.
@_silgen_name("swift_llint_slow_direct_in_by_val")
@convention(preserve: "x19-x24,d8-d15")
@inline(never)
func llintSlowDirect_InByVal(_ md: MetadataTable, _ pb: BytecodePtr, _ numberTag: UInt64, _ notCellMask: NotCellMask,
    _ pc: UInt, _ cfr: CallFrame, _ table: DispatchTable, _ x23: CodeBlockView, _ x24: UnlinkedCodeBlockView) {
  guard let p = callSlowPath(llint_slow_path_in_by_val, pc, cfr, pb) else { become llintThrow(md, pb, numberTag, notCellMask, pc, cfr, table, x23, x24) }
  let next = p &+ Narrow.length(4)
  do { let rb = LLIntBounds(x23, x24); become table[pb.stream(rb).u8(next)](md, pb, numberTag, notCellMask, next, cfr, table, x23, x24, rb) }
}

@section("__TEXT,__swift_llint,regular,pure_instructions")
@_silgen_name("swift_llint_op_in_by_val")
@convention(preserve: "x19-x24,d8-d15")
func opInByVal(_ md: MetadataTable, _ pb: BytecodePtr, _ numberTag: UInt64, _ notCellMask: NotCellMask,
    _ pc: UInt, _ cfr: CallFrame, _ table: DispatchTable, _ x23: CodeBlockView, _ x24: UnlinkedCodeBlockView, _ bounds: LLIntBounds) {
  let _ = bounds
  canaryTrap()
#if !LLINT_NO_MEGAMORPHIC
  // `key in base` before the C call: an in-bounds index of an Int32 / Double / Contiguous object that is not a hole
  // (true without a lookup: the element is an own property); an atom key through the megamorphic has cache.
  do {
    let rb = LLIntBounds(x23, x24)
    let bs = pb.stream(rb)
    let f = cfr.open(x23, rb)
    let base = f.operandW(Narrow.self, bs, pc, 2), key = f.operandW(Narrow.self, bs, pc, 3)
    if base & notCellMask == 0 {
      let cell = unsafe JSCellView(base, notCellMask)
      var answer: Bool? = nil
      if key >= numberTag {
        let shape = cell.indexingTypeAndMisc & LLINT_INDEXING_SHAPE_MASK
        let i = Int(Int32(truncatingIfNeeded: key))
        if cell.jsType >= LLINT_JSTYPE_OBJECT, i >= 0,
           shape == LLINT_INDEXING_INT32_SHAPE || shape == LLINT_INDEXING_CONTIGUOUS_SHAPE || shape == LLINT_INDEXING_DOUBLE_SHAPE {
          if let bits = cell.butterfly.wordIfInLength(UInt32(i)),
             shape == LLINT_INDEXING_DOUBLE_SHAPE ? bits != LLINT_PNAN_BITS : bits != 0 { answer = true }
        }
      } else if key & notCellMask == 0, let uid = unsafe JSCellView(key, notCellMask).propertyKeyUID, cell.jsType >= LLINT_JSTYPE_OBJECT {
        answer = x23.vm.megamorphicHas(cell, uid)
      }
      if let a = answer {
        f.storeW(Narrow.self, bs, pc, 1, a ? LLINT_JSVALUE_TRUE : LLINT_JSVALUE_FALSE)
        let next = pc &+ Narrow.length(4)
        become table[bs.u8(next)](md, pb, numberTag, notCellMask, next, cfr, table, x23, x24, rb)
      }
    }
  }
#endif
  become llintSlowDirect_InByVal(md, pb, numberTag, notCellMask, pc, cfr, table, x23, x24)
}

@_silgen_name("swift_llint_op_switch_string")
@convention(preserve: "x19-x24,d8-d15")
func opSwitchString(_ md: MetadataTable, _ pb: BytecodePtr, _ numberTag: UInt64, _ notCellMask: NotCellMask,
    _ pc: UInt, _ cfr: CallFrame, _ table: DispatchTable, _ x23: CodeBlockView, _ x24: UnlinkedCodeBlockView, _ bounds: LLIntBounds) {
#if !LLINT_NO_SWITCH_STRING
  // the string jump table lookup as a plain C call (tableIndex 1, scrutinee 2); a rope takes the slow path.
  do {
    let bs = pb.stream(bounds)
    let offset = swift_llint_switch_string_offset(llintCPointer(x23.raw), Narrow.uns(bs, pc, 1),
                                                  cfr.open(x23, bounds).operandW(Narrow.self, bs, pc, 2))
    if offset != Int64.min {
#if LLINT_SWITCH_STRING_NEG
      let next = pc &+ 3  // negative control: falls through
#else
      let next = UInt(bitPattern: Int(bitPattern: pc) &+ Int(offset))
#endif
      become table[pb.stream(bounds).u8(next)](md, pb, numberTag, notCellMask, next, cfr, table, x23, x24, bounds)
    }
  }
#endif
  canaryTrap()
  guard let next = callSlowPath(llint_slow_path_switch_string, pc, cfr, pb) else { become llintThrow(md, pb, numberTag, notCellMask, pc, cfr, table, x23, x24) }
  do { let rb = LLIntBounds(x23, x24); become table[pb.stream(rb).u8(next)](md, pb, numberTag, notCellMask, next, cfr, table, x23, x24, rb) }
}

@_silgen_name("swift_llint_slow_direct_switch_imm")
@convention(preserve: "x19-x24,d8-d15")
@inline(never)
func llintSlowDirect_SwitchImm(_ md: MetadataTable, _ pb: BytecodePtr, _ numberTag: UInt64, _ notCellMask: NotCellMask,
    _ pc: UInt, _ cfr: CallFrame, _ table: DispatchTable, _ x23: CodeBlockView, _ x24: UnlinkedCodeBlockView) {
  guard let next = callSlowPath(llint_slow_path_switch_imm, pc, cfr, pb) else { become llintThrow(md, pb, numberTag, notCellMask, pc, cfr, table, x23, x24) }
  do { let rb = LLIntBounds(x23, x24); become table[pb.stream(rb).u8(next)](md, pb, numberTag, notCellMask, next, cfr, table, x23, x24, rb) }
}

@_silgen_name("swift_llint_slow_direct_switch_char")
@convention(preserve: "x19-x24,d8-d15")
@inline(never)
func llintSlowDirect_SwitchChar(_ md: MetadataTable, _ pb: BytecodePtr, _ numberTag: UInt64, _ notCellMask: NotCellMask,
    _ pc: UInt, _ cfr: CallFrame, _ table: DispatchTable, _ x23: CodeBlockView, _ x24: UnlinkedCodeBlockView) {
  guard let next = callSlowPath(llint_slow_path_switch_char, pc, cfr, pb) else { become llintThrow(md, pb, numberTag, notCellMask, pc, cfr, table, x23, x24) }
  do { let rb = LLIntBounds(x23, x24); become table[pb.stream(rb).u8(next)](md, pb, numberTag, notCellMask, next, cfr, table, x23, x24, rb) }
}
