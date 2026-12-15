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

// OperandWidth, the wide prefixes, and the width-generic helpers the generated wide entries use.

// ---------------------------------------------------------------------------
// OperandWidth, wide prefixes, and wide/generic helpers.

import SwiftLLIntViews

protocol OperandWidth {
  static var bytes: UInt { get }
  static var prefix: UInt { get }
  static var firstConstant: Int { get }
  static func reg(_ bs: BytecodeStream, _ pc: UInt, _ k: UInt) -> Int
  static func uns(_ bs: BytecodeStream, _ pc: UInt, _ k: UInt) -> UInt32
}

extension OperandWidth {
  @inline(always) static func at(_ pc: UInt, _ k: UInt) -> UInt { pc &+ prefix &+ (k &- 1) &* bytes }
  @inline(always) static func length(_ operands: UInt) -> UInt { prefix &+ operands &* bytes }
}

enum Wide16: OperandWidth {
  static var bytes: UInt { 2 }
  static var prefix: UInt { 2 }
  static var firstConstant: Int { LLINT_FIRST_CONSTANT_16 }
  @inline(always) static func reg(_ bs: BytecodeStream, _ pc: UInt, _ k: UInt) -> Int { bs.s16(at(pc, k)) }
  @inline(always) static func uns(_ bs: BytecodeStream, _ pc: UInt, _ k: UInt) -> UInt32 { UInt32(bs.u16(at(pc, k))) }
}

enum Wide32: OperandWidth {
  static var bytes: UInt { 4 }
  static var prefix: UInt { 2 }
  static var firstConstant: Int { LLINT_FIRST_CONSTANT_32 }
  @inline(always) static func reg(_ bs: BytecodeStream, _ pc: UInt, _ k: UInt) -> Int { bs.s32(at(pc, k)) }
  @inline(always) static func uns(_ bs: BytecodeStream, _ pc: UInt, _ k: UInt) -> UInt32 { bs.u32(at(pc, k)) }
}

enum Narrow: OperandWidth {
  static var bytes: UInt { 1 }
  static var prefix: UInt { 1 }
  static var firstConstant: Int { LLINT_FIRST_CONSTANT_8 }
  @inline(always) static func reg(_ bs: BytecodeStream, _ pc: UInt, _ k: UInt) -> Int { bs.s8(at(pc, k)) }
  @inline(always) static func uns(_ bs: BytecodeStream, _ pc: UInt, _ k: UInt) -> UInt32 { UInt32(bs.u8(at(pc, k))) }
}

@section("__TEXT,__swift_llint,regular,pure_instructions")
@_silgen_name("swift_llint_op_wide16")
@convention(preserve: "x19-x24,d8-d15")
func opWide16(_ md: MetadataTable, _ pb: BytecodePtr, _ numberTag: UInt64, _ notCellMask: NotCellMask,
    _ pc: UInt, _ cfr: CallFrame, _ table: DispatchTable, _ x23: CodeBlockView, _ x24: UnlinkedCodeBlockView, _ bounds: LLIntBounds) {
  let op = pb.stream(bounds).u8(pc &+ 1)
  become DispatchTable.wide16[op](md, pb, numberTag, notCellMask, pc, cfr, table, x23, x24, bounds)
}

@section("__TEXT,__swift_llint,regular,pure_instructions")
@_silgen_name("swift_llint_op_wide32")
@convention(preserve: "x19-x24,d8-d15")
func opWide32(_ md: MetadataTable, _ pb: BytecodePtr, _ numberTag: UInt64, _ notCellMask: NotCellMask,
    _ pc: UInt, _ cfr: CallFrame, _ table: DispatchTable, _ x23: CodeBlockView, _ x24: UnlinkedCodeBlockView, _ bounds: LLIntBounds) {
  let op = pb.stream(bounds).u8(pc &+ 1)
  become DispatchTable.wide32[op](md, pb, numberTag, notCellMask, pc, cfr, table, x23, x24, bounds)
}

// (Under LLINT_COUNT the shim's swift_llint_handback_wide16 / _wide32 are declared in core/LLIntViews.swift.)
#if !LLINT_COUNT
@_silgen_name("swift_llint_handback_wide16")
@convention(preserve: "x19-x24,d8-d15")
@inline(never)
func llintAsmWide16(_ md: MetadataTable, _ pb: BytecodePtr, _ numberTag: UInt64, _ notCellMask: NotCellMask,
    _ pc: UInt, _ cfr: CallFrame, _ table: DispatchTable, _ x23: CodeBlockView, _ x24: UnlinkedCodeBlockView) {
  let op = pb.stream(x24).u8(pc &+ 1)
  become DispatchTable.asmWide16Entry(op)(md, pb, numberTag, notCellMask.raw, 0, 0, 0, 0, pc)
}
@_silgen_name("swift_llint_handback_wide32")
@convention(preserve: "x19-x24,d8-d15")
@inline(never)
func llintAsmWide32(_ md: MetadataTable, _ pb: BytecodePtr, _ numberTag: UInt64, _ notCellMask: NotCellMask,
    _ pc: UInt, _ cfr: CallFrame, _ table: DispatchTable, _ x23: CodeBlockView, _ x24: UnlinkedCodeBlockView) {
  let op = pb.stream(x24).u8(pc &+ 1)
  become DispatchTable.asmWide32Entry(op)(md, pb, numberTag, notCellMask.raw, 0, 0, 0, 0, pc)
}
#endif

@inline(always)
func slowPathWide(_ opcode: UInt8) -> (SlowPath, UInt)? {
  switch opcode {
  case LLINT_OP_GET_BY_ID: return (llint_slow_path_get_by_id, 5)
  case LLINT_OP_GET_BY_VAL: return (llint_slow_path_get_by_val, 5)
  case LLINT_OP_PUT_BY_ID: return (llint_slow_path_put_by_id, 5)
  case LLINT_OP_ADD: return (slow_path_add, 5)
  case LLINT_OP_SUB: return (slow_path_sub, 5)
  case LLINT_OP_MUL: return (slow_path_mul, 5)
  case LLINT_OP_NEW_OBJECT: return (llint_slow_path_new_object, 3)
  case LLINT_OP_CREATE_LEXICAL_ENVIRONMENT: return (llint_slow_path_create_lexical_environment, 4)
  case LLINT_OP_IN_BY_VAL: return (llint_slow_path_in_by_val, 4)
  case LLINT_OP_BITAND: return (slow_path_bitand, 5)
  case LLINT_OP_BITOR: return (slow_path_bitor, 5)
  case LLINT_OP_BITXOR: return (slow_path_bitxor, 5)
  case LLINT_OP_LSHIFT: return (slow_path_lshift, 4)
  case LLINT_OP_RSHIFT: return (slow_path_rshift, 4)
  case LLINT_OP_URSHIFT: return (slow_path_urshift, 3)
  case LLINT_OP_CREATE_THIS: return (slow_path_create_this, 4)
  case LLINT_OP_TYPEOF: return (slow_path_typeof, 2)
  case LLINT_OP_TYPEOF_IS_OBJECT: return (slow_path_typeof_is_object, 2)
  case LLINT_OP_STRCAT: return (slow_path_strcat, 3)
  case LLINT_OP_NEW_ARRAY: return (llint_slow_path_new_array, 5)
  case LLINT_OP_NEW_ARRAY_BUFFER: return (slow_path_new_array_buffer, 4)
  case LLINT_OP_NEW_FUNC: return (llint_slow_path_new_func, 3)
  case LLINT_OP_NEW_FUNC_EXP: return (llint_slow_path_new_func_exp, 3)
  case LLINT_OP_NEW_REG_EXP: return (llint_slow_path_new_reg_exp, 2)
  case LLINT_OP_CREATE_DIRECT_ARGUMENTS: return (llint_slow_path_create_direct_arguments, 1)
  case LLINT_OP_CREATE_SCOPED_ARGUMENTS: return (llint_slow_path_create_scoped_arguments, 2)
  case LLINT_OP_CREATE_REST: return (slow_path_create_rest, 2)
  case LLINT_OP_SPREAD: return (slow_path_spread, 2)
  case LLINT_OP_LESS: return (llint_slow_path_less, 3)
  case LLINT_OP_LESSEQ: return (llint_slow_path_lesseq, 3)
  case LLINT_OP_GREATER: return (llint_slow_path_greater, 3)
  case LLINT_OP_GREATEREQ: return (llint_slow_path_greatereq, 3)
  case LLINT_OP_NOT: return (slow_path_not, 2)
  case LLINT_OP_NEGATE: return (slow_path_negate, 4)
  case LLINT_OP_BITNOT: return (slow_path_bitnot, 3)
  case LLINT_OP_TYPEOF_IS_FUNCTION: return (slow_path_typeof_is_function, 2)
  case LLINT_OP_TO_PRIMITIVE: return (slow_path_to_primitive, 2)
  case LLINT_OP_TO_PROPERTY_KEY_OR_NUMBER: return (slow_path_to_property_key_or_number, 2)
  case LLINT_OP_CHECK_TDZ: return (slow_path_check_tdz, 1)
  case LLINT_OP_GET_PROTOTYPE_OF: return (slow_path_get_prototype_of, 3)
  case LLINT_OP_TO_STRING: return (slow_path_to_string, 2)
  case LLINT_OP_TO_OBJECT: return (slow_path_to_object, 4)
  case LLINT_OP_TO_NUMBER: return (slow_path_to_number, 3)
  case LLINT_OP_GET_PROPERTY_ENUMERATOR: return (slow_path_get_property_enumerator, 2)
  case LLINT_OP_ENUMERATOR_NEXT: return (slow_path_enumerator_next, 6)
  case LLINT_OP_ENUMERATOR_GET_BY_VAL: return (slow_path_enumerator_get_by_val, 8)
  case LLINT_OP_ENUMERATOR_PUT_BY_VAL: return (slow_path_enumerator_put_by_val, 8)
  case LLINT_OP_ENUMERATOR_IN_BY_VAL: return (slow_path_enumerator_in_by_val, 7)
  case LLINT_OP_ENUMERATOR_HAS_OWN_PROPERTY: return (slow_path_enumerator_has_own_property, 7)
  case LLINT_OP_SAVE_GENERATOR_LOCALS: return (llint_slow_path_save_generator_locals, 4)
  case LLINT_OP_RESTORE_GENERATOR_LOCALS: return (llint_slow_path_restore_generator_locals, 4)
  default: return nil
  }
}

@inline(always)
func jumpTargetW<W: OperandWidth>(_: W.Type, _ taken: Bool, k: UInt, operands: UInt, _ pc: UInt,
                                  _ bs: BytecodeStream) -> UInt? {
  if taken {
    let offset = W.reg(bs, pc, k)
    if _slowPath(offset == 0) { return nil }
    return UInt(bitPattern: Int(bitPattern: pc) &+ offset)
  }
  return pc &+ W.length(operands)
}

typealias JumpOutcome = UInt??

@inline(always)
func movW<W: OperandWidth>(_: W.Type, _ pc: UInt, _ cfr: CallFrame, _ x23: CodeBlockView,
                           _ pb: BytecodePtr, _ numberTag: UInt64, _ bounds: LLIntBounds) {
  let bs = pb.stream(bounds)
  let f = cfr.open(x23, bounds)
  f.write(W.reg(bs, pc, 1), canaryValue(f.operandW(W.self, bs, pc, 2), numberTag))
}

@inline(always)
func binaryArithW<W: OperandWidth>(_: W.Type, _ op: Arith, _ pc: UInt, _ cfr: CallFrame, _ x23: CodeBlockView,
                                   _ x24: UnlinkedCodeBlockView, _ pb: BytecodePtr, _ numberTag: UInt64, _ bounds: LLIntBounds) -> Bool {
  let bs = pb.stream(bounds)
  let f = cfr.open(x23, bounds)
  let lhs = f.operandW(W.self, bs, pc, 2)
  let rhs = f.operandW(W.self, bs, pc, 3)
  let profileIndex = Int(W.uns(bs, pc, 4))
  let d0: Double
  let d1: Double
  if _fastPath(lhs >= numberTag) {
    if _fastPath(rhs >= numberTag) {
      let a = Int32(truncatingIfNeeded: lhs)
#if LLINT_CANARY
      let b = Int32(truncatingIfNeeded: rhs) &+ (op == .add ? 1000 : 0)
#else
      let b = Int32(truncatingIfNeeded: rhs)
#endif
      let r: Int32
      switch op {
      case .add:
        let (x, o) = a.addingReportingOverflow(b)
        if _slowPath(o) { return false }
        r = x
      case .sub:
        let (x, o) = a.subtractingReportingOverflow(b)
        if _slowPath(o) { return false }
        r = x
      case .mul:
        let (x, o) = a.multipliedReportingOverflow(by: b)
        if _slowPath(o) { return false }
        if _slowPath(x == 0 && (a < 0 || b < 0)) { return false }
        r = x
      }
      f.write(W.reg(bs, pc, 1), canaryValue(boxInt32(r, numberTag), numberTag))
      x24.orBinaryProfile(profileIndex, 576)
      return true
    }
    if _slowPath(rhs & numberTag == 0) { return false }
    x24.orBinaryProfile(profileIndex, 640)
    d0 = Double(Int32(truncatingIfNeeded: lhs))
    d1 = asDouble(rhs, numberTag)
  } else {
    if _slowPath(lhs & numberTag == 0) { return false }
    if rhs >= numberTag {
      x24.orBinaryProfile(profileIndex, 1088)
      d1 = Double(Int32(truncatingIfNeeded: rhs))
    } else {
      if _slowPath(rhs & numberTag == 0) { return false }
      x24.orBinaryProfile(profileIndex, 1152)
      d1 = asDouble(rhs, numberTag)
    }
    d0 = asDouble(lhs, numberTag)
  }
  let r: Double
  switch op {
  case .add: r = d0 + d1
  case .sub: r = d0 - d1
  case .mul: r = d0 * d1
  }
  f.write(W.reg(bs, pc, 1), canaryValue(boxDouble(r, numberTag), numberTag))
  return true
}

@inline(always)
func compareJumpW<W: OperandWidth>(_: W.Type, _ c: Compare, negated: Bool, _ pc: UInt, _ cfr: CallFrame,
                                   _ x23: CodeBlockView, _ pb: BytecodePtr, _ numberTag: UInt64, _ bounds: LLIntBounds) -> JumpOutcome {
  let bs = pb.stream(bounds)
  let f = cfr.open(x23, bounds)
  let lhs = f.operandW(W.self, bs, pc, 1)
  let rhs = f.operandW(W.self, bs, pc, 2)
  guard let r = compare(c, lhs, rhs, numberTag) else { return .none }
#if LLINT_CANARY_P4
  if canaryValue(lhs, numberTag) != lhs { return .some(jumpTargetW(W.self, r == negated, k: 3, operands: 3, pc, bs)) }
#endif
  return .some(jumpTargetW(W.self, r != negated, k: 3, operands: 3, pc, bs))
}

@unsafe @inline(always)
func truthJumpW<W: OperandWidth>(_: W.Type, jumpIf: Bool, _ pc: UInt, _ cfr: CallFrame, _ x23: CodeBlockView,
                                 _ pb: BytecodePtr, _ numberTag: UInt64, _ notCellMask: NotCellMask, _ bounds: LLIntBounds) -> JumpOutcome {
  let bs = pb.stream(bounds)
  guard let b = unsafe toBoolean(cfr.open(x23, bounds).operandW(W.self, bs, pc, 1), numberTag, notCellMask) else { return .none }
  return .some(jumpTargetW(W.self, b == jumpIf, k: 2, operands: 2, pc, bs))
}

@unsafe @inline(always)
func eqJumpW<W: OperandWidth>(_: W.Type, jumpIfEqual: Bool, _ pc: UInt, _ cfr: CallFrame, _ x23: CodeBlockView,
                              _ pb: BytecodePtr, _ numberTag: UInt64, _ notCellMask: NotCellMask, _ bounds: LLIntBounds) -> JumpOutcome {
  let bs = pb.stream(bounds)
  let f = cfr.open(x23, bounds)
  let lhs = f.operandW(W.self, bs, pc, 1)
  let rhs = f.operandW(W.self, bs, pc, 2)
  let r: Bool
  if _fastPath(lhs >= numberTag), _fastPath(rhs >= numberTag) {
    let eq = UInt32(truncatingIfNeeded: lhs) == UInt32(truncatingIfNeeded: rhs)
    r = canaryValue(lhs, numberTag) != lhs ? !eq : eq
  } else {
    guard let m = unsafe abstractEqualMedium(lhs, rhs, x23, numberTag, notCellMask) else { return .none }
    r = m
  }
  return .some(jumpTargetW(W.self, r == jumpIfEqual, k: 3, operands: 3, pc, bs))
}

@inline(always)
func bitBinaryW<W: OperandWidth>(_: W.Type, _ k: BitOp, _ pc: UInt, _ cfr: CallFrame, _ x23: CodeBlockView,
                                 _ pb: BytecodePtr, _ numberTag: UInt64, _ bounds: LLIntBounds) -> Bool {
  let bs = pb.stream(bounds)
  let f = cfr.open(x23, bounds)
  let lhs = f.operandW(W.self, bs, pc, 2)
  let rhs = f.operandW(W.self, bs, pc, 3)
  guard _fastPath(lhs >= numberTag), _fastPath(rhs >= numberTag) else { return false }
  let r = bitCompute(k, Int32(truncatingIfNeeded: lhs), Int32(truncatingIfNeeded: rhs))
  f.write(W.reg(bs, pc, 1), canaryValue(boxInt32(r, numberTag), numberTag))
  return true
}

@unsafe @inline(always)
func strictEqJumpW<W: OperandWidth>(_: W.Type, jumpIfEqual: Bool, _ pc: UInt, _ cfr: CallFrame, _ x23: CodeBlockView,
                                    _ pb: BytecodePtr, _ numberTag: UInt64, _ notCellMask: NotCellMask, _ bounds: LLIntBounds) -> JumpOutcome {
  let bs = pb.stream(bounds)
  let f = cfr.open(x23, bounds)
  let lhs = f.operandW(W.self, bs, pc, 1), rhs = f.operandW(W.self, bs, pc, 2)
  let r: Bool
  if let fast = unsafe strictEqual(lhs, rhs, numberTag, notCellMask) {
    r = fast
  } else {
    guard let med = unsafe strictEqualMedium(lhs, rhs, numberTag, notCellMask) else { return .none }
    r = med
  }
  return .some(jumpTargetW(W.self, r == jumpIfEqual, k: 3, operands: 3, pc, bs))
}

@inline(always)
func getByIdW<W: OperandWidth>(_: W.Type, _ pc: UInt, _ cfr: CallFrame, _ x23: CodeBlockView,
                               _ md: MetadataTable, _ pb: BytecodePtr, _ numberTag: UInt64,
                               _ notCellMask: NotCellMask, _ bounds: LLIntBounds) -> Bool {
  let bs = pb.stream(bounds)
  let f = cfr.open(x23, bounds)
  let base = f.operandW(W.self, bs, pc, 2)
  guard _fastPath(base & notCellMask == 0) else { return false }
  let meta = md.entry(22, W.uns(bs, pc, 5), size: UInt32(LLINT_GET_BY_ID_MODE_METADATA_SIZE), align: 8)
  var v = getByIdModes(meta, unsafe JSCellView(base, notCellMask), numberTag)
  if _slowPath(v == 0) {
#if LLINT_NO_MEGAMORPHIC
    return false
#else
    // the megamorphic load cache, as the narrow slow tail does (wide get_by_ids are where big functions,
    // such as typescript's, keep their polymorphic sites).
    guard let mv = x23.vm.megamorphicLoad(unsafe JSCellView(base, notCellMask), x23.unlinked.identifierUID(Int(W.uns(bs, pc, 3)))) else { return false }
    v = mv
#endif
  }
  md.profileValue(W.uns(bs, pc, 4), v)
  f.write(W.reg(bs, pc, 1), v)
  return true
}

@unsafe @inline(always)
func getByValW<W: OperandWidth>(_: W.Type, _ pc: UInt, _ cfr: CallFrame, _ x23: CodeBlockView,
                                _ md: MetadataTable, _ pb: BytecodePtr, _ numberTag: UInt64,
                                _ notCellMask: NotCellMask, _ bounds: LLIntBounds) -> Bool {
  let bs = pb.stream(bounds)
  let f = cfr.open(x23, bounds)
  let base = f.operandW(W.self, bs, pc, 2)
  guard _fastPath(base & notCellMask == 0) else { return false }
  let meta = md.entry(39, W.uns(bs, pc, 5), size: LLINT_ARRAY_PROFILE_METADATA_SIZE, align: 4)
  let cell = unsafe JSCellView(base, notCellMask)
  unsafe meta.setLastSeenStructureID(cell.structureID)
  let property = f.operandW(W.self, bs, pc, 3)
  guard _fastPath(property >= numberTag) else { return false }
  let v = unsafe getByValLoad(cell, property, x23, numberTag)
  guard _fastPath(v != 0) else { return false }
  f.write(W.reg(bs, pc, 1), v)
  md.profileValue(W.uns(bs, pc, 4), v)
  return true
}

@inline(always)
func putByIdW<W: OperandWidth>(_: W.Type, _ pc: UInt, _ cfr: CallFrame, _ x23: CodeBlockView,
                               _ md: MetadataTable, _ pb: BytecodePtr, _ numberTag: UInt64,
                               _ notCellMask: NotCellMask, _ bounds: LLIntBounds) -> Bool {
  let bs = pb.stream(bounds)
  let f = cfr.open(x23, bounds)
  let base = f.operandW(W.self, bs, pc, 1)
  guard _fastPath(base & notCellMask == 0) else { return false }
  let meta = md.entry(11, W.uns(bs, pc, 5), size: LLINT_PUT_BY_ID_METADATA_SIZE, align: 8)
  let cell = unsafe JSCellView(base, notCellMask)
  guard _fastPath(cell.structureID == meta.cachedStructureID),
        _fastPath(meta.putByIdNewStructureID == 0) else {
#if LLINT_NO_MEGAMORPHIC
    return false
#else
    // the megamorphic store cache, as the narrow slow tail does. A store that needs a barrier is redone by
    // the C++ slow path (by then a replace), which barriers.
    guard let t = x23.vm.megamorphicStoreTarget(cell, x23.unlinked.identifierUID(Int(W.uns(bs, pc, 2)))), !t.reallocating else { return false }
    let transition = t.newStructureID != cell.structureID
    if transition { unsafe cell.setStructureID(t.newStructureID) }
    let v = canaryValue(f.operandW(W.self, bs, pc, 3), numberTag)
    cell.setProperty(t.offset, v)
    return !((transition || (v & notCellMask == 0 && v != 0)) && cell.isBlackAfterFence)
#endif
  }
  let v = canaryValue(f.operandW(W.self, bs, pc, 3), numberTag)
  cell.setProperty(meta.putByIdOffset, v)
  if v & notCellMask == 0 && v != 0 {
    if _slowPath(cell.isBlackAfterFence) { return false }
  }
  return true
}

@inline(always)
func putByIdRareW<W: OperandWidth>(_: W.Type, _ pc: UInt, _ cfr: CallFrame, _ x23: CodeBlockView,
                                   _ md: MetadataTable, _ pb: BytecodePtr, _ numberTag: UInt64,
                                   _ notCellMask: NotCellMask) -> UInt? {
  let bs = pb.stream(x23.unlinked)
  let f = cfr.open(x23)
  let base = f.operandW(W.self, bs, pc, 1)
  guard base & notCellMask == 0 else { return nil }
  let meta = md.entry(11, W.uns(bs, pc, 5), size: LLINT_PUT_BY_ID_METADATA_SIZE, align: 8)
  let cell = unsafe JSCellView(base, notCellMask)
  let oldID = meta.cachedStructureID
  guard cell.structureID == oldID else { return nil }
  let newID = meta.putByIdNewStructureID
  if newID != 0 {
    guard meta.structureChainMatches(oldID: oldID) else { return nil }
    // a transition that grows the storage (see opPutById) is left to C++ in the wide forms.
    let k = Int(meta.putByIdOffset) &- LLINT_FIRST_OUT_OF_LINE_OFFSET
    if k >= 0 && (k == 0 || (k >= 4 && k & (k &- 1) == 0)) { return nil }
    unsafe cell.setStructureID(newID)
    if cell.isBlackAfterFence { cfr.writeBarrier(cell) }
  }
  let v = canaryValue(f.operandW(W.self, bs, pc, 3), numberTag)
  cell.setProperty(meta.putByIdOffset, v)
  if v & notCellMask == 0 && v != 0 {
    if cell.isBlackAfterFence { cfr.writeBarrier(cell) }
  }
  return pc &+ W.length(5)
}

@inline(always)
func resolveScopeW<W: OperandWidth>(_: W.Type, _ pc: UInt, _ cfr: CallFrame,
                                    _ md: MetadataTable, _ pb: BytecodePtr) -> Bool {
  let cb = cfr.codeBlockView
  let bs = pb.stream(cb.unlinked)
  let f = cfr.open(cb)
  let meta = md.entry(30, W.uns(bs, pc, 6), size: LLINT_RESOLVE_SCOPE_METADATA_SIZE, align: 8)
  let scope = resolveScopeCore(meta, f, W.reg(bs, pc, 2))
  guard _fastPath(scope != 0) else { return false }
  canaryTrap()
  f.write(W.reg(bs, pc, 1), scope)
  return true
}

@inline(always)
@unsafe func getFromScopeW<W: OperandWidth>(_: W.Type, _ pc: UInt, _ cfr: CallFrame,
                                    _ md: MetadataTable, _ pb: BytecodePtr, _ numberTag: UInt64) -> Bool {
  let cb = cfr.codeBlockView
  let bs = pb.stream(cb.unlinked)
  let f = cfr.open(cb)
  let meta = md.entry(31, W.uns(bs, pc, 8), size: LLINT_SCOPE_ACCESS_METADATA_SIZE, align: 8)
  let v = unsafe getFromScopeCore(meta, f, W.reg(bs, pc, 2), numberTag)
  guard _fastPath(v != 0) else { return false }
  md.profileValue(W.uns(bs, pc, 7), v)
  f.write(W.reg(bs, pc, 1), v)
  return true
}

@inline(always)
func retW<W: OperandWidth>(_: W.Type, _ pc: UInt, _ cfr: CallFrame, _ x23: CodeBlockView, _ x24: UnlinkedCodeBlockView,
                           _ pb: BytecodePtr, _ numberTag: UInt64, _ bounds: LLIntBounds) -> UInt64? {
  guard _fastPath(x24.tryBumpExecuteCounter(10)) else { return nil }
  var value = canaryValue(cfr.open(x23, bounds).operandW(W.self, pb.stream(bounds), pc, 1), numberTag)
#if LLINT_CANARY_FRAME
  if value == numberTag | 12345 { value = numberTag | 54321 }
#endif
  return value
}

extension FrameSpan {
  @inline(always) func valueW<W: OperandWidth>(_: W.Type, _ idx: Int) -> UInt64 {
    if _slowPath(idx >= W.firstConstant) {
      return cb.constant(idx &- W.firstConstant)
    }
    return read(idx)
  }

  @inline(always) func operandW<W: OperandWidth>(_: W.Type, _ bs: BytecodeStream, _ pc: UInt, _ k: UInt) -> UInt64 {
    valueW(W.self, W.reg(bs, pc, k))
  }

  @inline(always) func storeW<W: OperandWidth>(_: W.Type, _ bs: BytecodeStream, _ pc: UInt, _ k: UInt, _ v: UInt64) {
    write(W.reg(bs, pc, k), v)
  }
}
