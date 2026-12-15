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

// Bit operators, ToInt32, to_this, mod, to_numeric, equality, get_length, put_by_val, div and put_to_scope.

// ---------------------------------------------------------------------------
// bit ops, equality, get_length, put_by_val, div, put_to_scope.

import SwiftLLIntViews

@_silgen_name("swift_llint_slow_op")
@convention(preserve: "x19-x24,d8-d15")
@inline(never)
func llintSlowOp(_ md: MetadataTable, _ pb: BytecodePtr, _ numberTag: UInt64, _ notCellMask: NotCellMask,
    _ pc: UInt, _ cfr: CallFrame, _ table: DispatchTable, _ x23: CodeBlockView, _ x24: UnlinkedCodeBlockView) {
  let bs = pb.stream(x24)
  let f: SlowPath
  let length: UInt
  switch bs.u8(pc) {
  case LLINT_OP_BITAND: f = slow_path_bitand; length = 6
  case LLINT_OP_BITOR: f = slow_path_bitor; length = 6
  case LLINT_OP_BITXOR: f = slow_path_bitxor; length = 6
  case LLINT_OP_LSHIFT: f = slow_path_lshift; length = 5
  case LLINT_OP_RSHIFT: f = slow_path_rshift; length = 5
  case LLINT_OP_URSHIFT: f = slow_path_urshift; length = 4
  case LLINT_OP_UNSIGNED: f = slow_path_unsigned; length = 4
  case LLINT_OP_TO_THIS: f = slow_path_to_this; length = 5
  case LLINT_OP_MOD: f = slow_path_mod; length = 4
  case LLINT_OP_TO_NUMERIC: f = slow_path_to_numeric; length = 4
  case LLINT_OP_EQ: f = slow_path_eq; length = 4
  case LLINT_OP_NEQ: f = slow_path_neq; length = 4
  case LLINT_OP_STRICTEQ: f = slow_path_stricteq; length = 4
  case LLINT_OP_NSTRICTEQ: f = slow_path_nstricteq; length = 4
  case LLINT_OP_GET_LENGTH: f = llint_slow_path_get_length; length = 5
  case LLINT_OP_PUT_BY_VAL: f = llint_slow_path_put_by_val; length = 6
  case LLINT_OP_DIV: f = slow_path_div; length = 6
  case LLINT_OP_PUT_TO_SCOPE: f = llint_slow_path_put_to_scope; length = 8
  case LLINT_OP_NEW_OBJECT: f = llint_slow_path_new_object; length = 4
  case LLINT_OP_CREATE_LEXICAL_ENVIRONMENT: f = llint_slow_path_create_lexical_environment; length = 5
  case LLINT_OP_IN_BY_VAL: f = llint_slow_path_in_by_val; length = 5
  default: become llintAsm(md, pb, numberTag, notCellMask, pc, cfr, table, x23, x24)
  }
  guard let p = callSlowPath(f, pc, cfr, pb) else { become llintThrow(md, pb, numberTag, notCellMask, pc, cfr, table, x23, x24) }
  let next = p &+ length
  do { let rb = LLIntBounds(x23, x24); become table[pb.stream(rb).u8(next)](md, pb, numberTag, notCellMask, next, cfr, table, x23, x24, rb) }
}

@_silgen_name("swift_llint_slow_jump")
@convention(preserve: "x19-x24,d8-d15")
@inline(never)
func llintSlowJump(_ md: MetadataTable, _ pb: BytecodePtr, _ numberTag: UInt64, _ notCellMask: NotCellMask,
    _ pc: UInt, _ cfr: CallFrame, _ table: DispatchTable, _ x23: CodeBlockView, _ x24: UnlinkedCodeBlockView) {
  let bs = pb.stream(x24)
  let f: SlowPath
  var opcode = bs.u8(pc)
  if opcode == LLINT_OP_WIDE16 || opcode == LLINT_OP_WIDE32 { opcode = bs.u8(pc &+ 1) }
  switch opcode {
  case LLINT_OP_JEQ: f = llint_slow_path_jeq
  case LLINT_OP_JNEQ: f = llint_slow_path_jneq
  case LLINT_OP_JSTRICTEQ: f = llint_slow_path_jstricteq
  case LLINT_OP_JNSTRICTEQ: f = llint_slow_path_jnstricteq
  case LLINT_OP_SWITCH_STRING: f = llint_slow_path_switch_string
  case LLINT_OP_SWITCH_IMM: f = llint_slow_path_switch_imm
  case LLINT_OP_SWITCH_CHAR: f = llint_slow_path_switch_char
  default: become llintAsm(md, pb, numberTag, notCellMask, pc, cfr, table, x23, x24)
  }
  guard let next = callSlowPath(f, pc, cfr, pb) else { become llintThrow(md, pb, numberTag, notCellMask, pc, cfr, table, x23, x24) }
  do { let rb = LLIntBounds(x23, x24); become table[pb.stream(rb).u8(next)](md, pb, numberTag, notCellMask, next, cfr, table, x23, x24, rb) }
}

@inline(always)
func jumpTarget(_ taken: Bool, at: UInt, length: UInt, _ pc: UInt, _ bs: BytecodeStream) -> UInt? {
  if taken {
    let offset = bs.s8(pc &+ at)
    if _slowPath(offset == 0) { return nil }
    return UInt(bitPattern: Int(bitPattern: pc) &+ offset)
  }
  return pc &+ length
}

enum BitOp { case and, or, xor, shl, sar, shr }

@inline(always)
func bitCompute(_ k: BitOp, _ a: Int32, _ b: Int32) -> Int32 {
  switch k {
  case .and: return a & b
  case .or: return a | b
  case .xor: return a ^ b
  case .shl: return a &<< b
  case .sar: return a &>> b
  case .shr: return Int32(bitPattern: UInt32(bitPattern: a) &>> UInt32(bitPattern: b))
  }
}

@inline(always)
func bitBinary(_ k: BitOp, _ w: UInt32, _ f: FrameSpan, _ numberTag: UInt64) -> Bool {
  let lhs = f.value(sbyte(w, 1))
  let rhs = f.value(sbyte(w, 2))
  guard _fastPath(lhs >= numberTag), _fastPath(rhs >= numberTag) else { return false }
  let r = bitCompute(k, Int32(truncatingIfNeeded: lhs), Int32(truncatingIfNeeded: rhs))
  f.write(sbyte(w, 0), canaryValue(boxInt32(r, numberTag), numberTag))
  return true
}

@inline(always)
func jsToInt32(_ d: Double) -> Int32 { LLIntRegs.fjcvtzs(d) }

// ToInt32(ToNumber(v)) of the immediates: undefined (NaN) and null are 0, booleans 0 or 1; nil for cells.
@inline(always)
func immediateToInt32(_ v: UInt64) -> Int32? {
  if v == LLINT_JSVALUE_UNDEFINED || v == LLINT_JSVALUE_NULL { return 0 }
#if LLINT_BITOP_NEG
  if v | 1 == LLINT_JSVALUE_TRUE { return 7 }  // negative control
#else
  if v | 1 == LLINT_JSVALUE_TRUE { return Int32(truncatingIfNeeded: v & 1) }
#endif
  return nil
}

@inline(always)
func numberToInt32(_ v: UInt64, _ numberTag: UInt64) -> Int32? {
  if v >= numberTag { return Int32(truncatingIfNeeded: v) }
  if _fastPath(v & numberTag != 0) { return jsToInt32(asDouble(v, numberTag)) }
  return nil
}

#if LLINT_SHADOW_CHECK
struct ShadowState {
  var dst: Int, dstValue: UInt64, profileAddr: UInt, bits: UInt16
  @unsafe init(_ f: FrameSpan, _ dst: Int, _ profileAddr: UInt) {
    self.dst = dst
    self.dstValue = f.read(dst)
    self.profileAddr = profileAddr
    self.bits = profileAddr != 0 ? shadowCheckProfileBits(profileAddr) : 0
  }
}

@inline(never)
func shadowCheck(_ fn: SlowPath, _ pc: UInt, _ cfr: CallFrame, _ x23: CodeBlockView, _ pb: BytecodePtr, _ before: ShadowState) {
  let f = cfr.open(x23)
  let swiftValue = f.read(before.dst)
  let swiftBits = before.profileAddr != 0 ? shadowCheckProfileBits(before.profileAddr) : 0
  f.write(before.dst, before.dstValue)
  if before.profileAddr != 0 { setShadowCheckProfileBits(before.profileAddr, before.bits) }
  let r = fn(cfr.cPtr, pb.cPtr(at: pc))
  let cBits = before.profileAddr != 0 ? shadowCheckProfileBits(before.profileAddr) : 0
  if r.exception == ~0 || f.read(before.dst) != swiftValue || cBits != swiftBits { LLIntRegs.trap() }
}
#endif

@inline(always)
func bitNumberW<W: OperandWidth>(_: W.Type, _ k: BitOp, profiled: Bool, shadow: SlowPath, _ pc: UInt,
                                 _ cfr: CallFrame, _ x23: CodeBlockView, _ x24: UnlinkedCodeBlockView, _ pb: BytecodePtr,
                                 _ numberTag: UInt64) -> Bool {
  let bs = pb.stream(x24)
  let f = cfr.open(x23)
  let lhs = f.operandW(W.self, bs, pc, 2)
  let rhs = f.operandW(W.self, bs, pc, 3)
  guard let a = numberToInt32(lhs, numberTag) ?? immediateToInt32(lhs), let b = numberToInt32(rhs, numberTag) ?? immediateToInt32(rhs) else { return false }
#if LLINT_SHADOW_CHECK
  let profAddr = profiled ? x24.profileBitsAddress(binary: true, Int(W.uns(bs, pc, 4))) : 0
  let before = ShadowState(f, W.reg(bs, pc, 1), profAddr)
#endif
  let _ = shadow
  if profiled {
    // observeLHSAndRHS: Int32, Number or (undefined, null, booleans) NonNumber per operand.
    var bits: UInt16 = (lhs >= numberTag ? 0x200 : lhs & numberTag != 0 ? 0x400 : 0x800)
                     | (rhs >= numberTag ? 0x40 : rhs & numberTag != 0 ? 0x80 : 0x100)
#if LLINT_SHADOW_NEGCTL
    bits |= 0x1000
#endif
    x24.orBinaryProfile(Int(W.uns(bs, pc, 4)), bits)
  }
  f.write(W.reg(bs, pc, 1), canaryValue(boxInt32(bitCompute(k, a, b), numberTag), numberTag))
#if LLINT_SHADOW_CHECK
  shadowCheck(shadow, pc, cfr, x23, pb, before)
#endif
  return true
}

@section("__TEXT,__swift_llint,regular,pure_instructions")
@_silgen_name("swift_llint_op_bitand")
@convention(preserve: "x19-x24,d8-d15")
func opBitand(_ md: MetadataTable, _ pb: BytecodePtr, _ numberTag: UInt64, _ notCellMask: NotCellMask,
    _ pc: UInt, _ cfr: CallFrame, _ table: DispatchTable, _ x23: CodeBlockView, _ x24: UnlinkedCodeBlockView, _ bounds: LLIntBounds) {
  let win = pb.stream(bounds).window(pc, 7)
  guard bitBinary(.and, win.u32(1), cfr.open(x23, bounds), numberTag) else { become llintSlowDirect_Bitand(md, pb, numberTag, notCellMask, pc, cfr, table, x23, x24) }
  become table[win.u8(6)](md, pb, numberTag, notCellMask, pc &+ 6, cfr, table, x23, x24, bounds)
}

@_silgen_name("swift_llint_slow_direct_bitand")
@convention(preserve: "x19-x24,d8-d15")
@inline(never)
func llintSlowDirect_Bitand(_ md: MetadataTable, _ pb: BytecodePtr, _ numberTag: UInt64, _ notCellMask: NotCellMask,
    _ pc: UInt, _ cfr: CallFrame, _ table: DispatchTable, _ x23: CodeBlockView, _ x24: UnlinkedCodeBlockView) {
  if bitNumberW(Narrow.self, .and, profiled: true, shadow: slow_path_bitand, pc, cfr, x23, x24, pb, numberTag) {
    let next = pc &+ 6
    do { let rb = LLIntBounds(x23, x24); become table[pb.stream(rb).u8(next)](md, pb, numberTag, notCellMask, next, cfr, table, x23, x24, rb) }
  }
  guard let p = callSlowPath(slow_path_bitand, pc, cfr, pb) else { become llintThrow(md, pb, numberTag, notCellMask, pc, cfr, table, x23, x24) }
  let next = p &+ 6
  do { let rb = LLIntBounds(x23, x24); become table[pb.stream(rb).u8(next)](md, pb, numberTag, notCellMask, next, cfr, table, x23, x24, rb) }
}

@section("__TEXT,__swift_llint,regular,pure_instructions")
@_silgen_name("swift_llint_op_bitor")
@convention(preserve: "x19-x24,d8-d15")
func opBitor(_ md: MetadataTable, _ pb: BytecodePtr, _ numberTag: UInt64, _ notCellMask: NotCellMask,
    _ pc: UInt, _ cfr: CallFrame, _ table: DispatchTable, _ x23: CodeBlockView, _ x24: UnlinkedCodeBlockView, _ bounds: LLIntBounds) {
  let win = pb.stream(bounds).window(pc, 7)
  guard bitBinary(.or, win.u32(1), cfr.open(x23, bounds), numberTag) else { become llintSlowDirect_Bitor(md, pb, numberTag, notCellMask, pc, cfr, table, x23, x24) }
  become table[win.u8(6)](md, pb, numberTag, notCellMask, pc &+ 6, cfr, table, x23, x24, bounds)
}

@_silgen_name("swift_llint_slow_direct_bitor")
@convention(preserve: "x19-x24,d8-d15")
@inline(never)
func llintSlowDirect_Bitor(_ md: MetadataTable, _ pb: BytecodePtr, _ numberTag: UInt64, _ notCellMask: NotCellMask,
    _ pc: UInt, _ cfr: CallFrame, _ table: DispatchTable, _ x23: CodeBlockView, _ x24: UnlinkedCodeBlockView) {
  if bitNumberW(Narrow.self, .or, profiled: true, shadow: slow_path_bitor, pc, cfr, x23, x24, pb, numberTag) {
    let next = pc &+ 6
    do { let rb = LLIntBounds(x23, x24); become table[pb.stream(rb).u8(next)](md, pb, numberTag, notCellMask, next, cfr, table, x23, x24, rb) }
  }
  guard let p = callSlowPath(slow_path_bitor, pc, cfr, pb) else { become llintThrow(md, pb, numberTag, notCellMask, pc, cfr, table, x23, x24) }
  let next = p &+ 6
  do { let rb = LLIntBounds(x23, x24); become table[pb.stream(rb).u8(next)](md, pb, numberTag, notCellMask, next, cfr, table, x23, x24, rb) }
}

@section("__TEXT,__swift_llint,regular,pure_instructions")
@_silgen_name("swift_llint_op_bitxor")
@convention(preserve: "x19-x24,d8-d15")
func opBitxor(_ md: MetadataTable, _ pb: BytecodePtr, _ numberTag: UInt64, _ notCellMask: NotCellMask,
    _ pc: UInt, _ cfr: CallFrame, _ table: DispatchTable, _ x23: CodeBlockView, _ x24: UnlinkedCodeBlockView, _ bounds: LLIntBounds) {
  let win = pb.stream(bounds).window(pc, 7)
  guard bitBinary(.xor, win.u32(1), cfr.open(x23, bounds), numberTag) else { become llintSlowDirect_Bitxor(md, pb, numberTag, notCellMask, pc, cfr, table, x23, x24) }
  become table[win.u8(6)](md, pb, numberTag, notCellMask, pc &+ 6, cfr, table, x23, x24, bounds)
}

@_silgen_name("swift_llint_slow_direct_bitxor")
@convention(preserve: "x19-x24,d8-d15")
@inline(never)
func llintSlowDirect_Bitxor(_ md: MetadataTable, _ pb: BytecodePtr, _ numberTag: UInt64, _ notCellMask: NotCellMask,
    _ pc: UInt, _ cfr: CallFrame, _ table: DispatchTable, _ x23: CodeBlockView, _ x24: UnlinkedCodeBlockView) {
  if bitNumberW(Narrow.self, .xor, profiled: true, shadow: slow_path_bitxor, pc, cfr, x23, x24, pb, numberTag) {
    let next = pc &+ 6
    do { let rb = LLIntBounds(x23, x24); become table[pb.stream(rb).u8(next)](md, pb, numberTag, notCellMask, next, cfr, table, x23, x24, rb) }
  }
  guard let p = callSlowPath(slow_path_bitxor, pc, cfr, pb) else { become llintThrow(md, pb, numberTag, notCellMask, pc, cfr, table, x23, x24) }
  let next = p &+ 6
  do { let rb = LLIntBounds(x23, x24); become table[pb.stream(rb).u8(next)](md, pb, numberTag, notCellMask, next, cfr, table, x23, x24, rb) }
}

@section("__TEXT,__swift_llint,regular,pure_instructions")
@_silgen_name("swift_llint_op_lshift")
@convention(preserve: "x19-x24,d8-d15")
func opLshift(_ md: MetadataTable, _ pb: BytecodePtr, _ numberTag: UInt64, _ notCellMask: NotCellMask,
    _ pc: UInt, _ cfr: CallFrame, _ table: DispatchTable, _ x23: CodeBlockView, _ x24: UnlinkedCodeBlockView, _ bounds: LLIntBounds) {
  let win = pb.stream(bounds).window(pc, 6)
  guard bitBinary(.shl, win.u32(1), cfr.open(x23, bounds), numberTag) else { become llintSlowDirect_Lshift(md, pb, numberTag, notCellMask, pc, cfr, table, x23, x24) }
  become table[win.u8(5)](md, pb, numberTag, notCellMask, pc &+ 5, cfr, table, x23, x24, bounds)
}

@_silgen_name("swift_llint_slow_direct_lshift")
@convention(preserve: "x19-x24,d8-d15")
@inline(never)
func llintSlowDirect_Lshift(_ md: MetadataTable, _ pb: BytecodePtr, _ numberTag: UInt64, _ notCellMask: NotCellMask,
    _ pc: UInt, _ cfr: CallFrame, _ table: DispatchTable, _ x23: CodeBlockView, _ x24: UnlinkedCodeBlockView) {
  if bitNumberW(Narrow.self, .shl, profiled: true, shadow: slow_path_lshift, pc, cfr, x23, x24, pb, numberTag) {
    let next = pc &+ 5
    do { let rb = LLIntBounds(x23, x24); become table[pb.stream(rb).u8(next)](md, pb, numberTag, notCellMask, next, cfr, table, x23, x24, rb) }
  }
  guard let p = callSlowPath(slow_path_lshift, pc, cfr, pb) else { become llintThrow(md, pb, numberTag, notCellMask, pc, cfr, table, x23, x24) }
  let next = p &+ 5
  do { let rb = LLIntBounds(x23, x24); become table[pb.stream(rb).u8(next)](md, pb, numberTag, notCellMask, next, cfr, table, x23, x24, rb) }
}

@section("__TEXT,__swift_llint,regular,pure_instructions")
@_silgen_name("swift_llint_op_rshift")
@convention(preserve: "x19-x24,d8-d15")
func opRshift(_ md: MetadataTable, _ pb: BytecodePtr, _ numberTag: UInt64, _ notCellMask: NotCellMask,
    _ pc: UInt, _ cfr: CallFrame, _ table: DispatchTable, _ x23: CodeBlockView, _ x24: UnlinkedCodeBlockView, _ bounds: LLIntBounds) {
  let win = pb.stream(bounds).window(pc, 6)
  guard bitBinary(.sar, win.u32(1), cfr.open(x23, bounds), numberTag) else { become llintSlowDirect_Rshift(md, pb, numberTag, notCellMask, pc, cfr, table, x23, x24) }
  become table[win.u8(5)](md, pb, numberTag, notCellMask, pc &+ 5, cfr, table, x23, x24, bounds)
}

@_silgen_name("swift_llint_slow_direct_rshift")
@convention(preserve: "x19-x24,d8-d15")
@inline(never)
func llintSlowDirect_Rshift(_ md: MetadataTable, _ pb: BytecodePtr, _ numberTag: UInt64, _ notCellMask: NotCellMask,
    _ pc: UInt, _ cfr: CallFrame, _ table: DispatchTable, _ x23: CodeBlockView, _ x24: UnlinkedCodeBlockView) {
  if bitNumberW(Narrow.self, .sar, profiled: true, shadow: slow_path_rshift, pc, cfr, x23, x24, pb, numberTag) {
    let next = pc &+ 5
    do { let rb = LLIntBounds(x23, x24); become table[pb.stream(rb).u8(next)](md, pb, numberTag, notCellMask, next, cfr, table, x23, x24, rb) }
  }
  guard let p = callSlowPath(slow_path_rshift, pc, cfr, pb) else { become llintThrow(md, pb, numberTag, notCellMask, pc, cfr, table, x23, x24) }
  let next = p &+ 5
  do { let rb = LLIntBounds(x23, x24); become table[pb.stream(rb).u8(next)](md, pb, numberTag, notCellMask, next, cfr, table, x23, x24, rb) }
}

@section("__TEXT,__swift_llint,regular,pure_instructions")
@_silgen_name("swift_llint_op_urshift")
@convention(preserve: "x19-x24,d8-d15")
func opUrshift(_ md: MetadataTable, _ pb: BytecodePtr, _ numberTag: UInt64, _ notCellMask: NotCellMask,
    _ pc: UInt, _ cfr: CallFrame, _ table: DispatchTable, _ x23: CodeBlockView, _ x24: UnlinkedCodeBlockView, _ bounds: LLIntBounds) {
  let w = pb.stream(bounds).bytes4(pc, 1)
  guard bitBinary(.shr, w, cfr.open(x23, bounds), numberTag) else { become llintSlowDirect_Urshift(md, pb, numberTag, notCellMask, pc, cfr, table, x23, x24) }
  become table[byte(w, 3)](md, pb, numberTag, notCellMask, pc &+ 4, cfr, table, x23, x24, bounds)
}

@_silgen_name("swift_llint_slow_direct_urshift")
@convention(preserve: "x19-x24,d8-d15")
@inline(never)
func llintSlowDirect_Urshift(_ md: MetadataTable, _ pb: BytecodePtr, _ numberTag: UInt64, _ notCellMask: NotCellMask,
    _ pc: UInt, _ cfr: CallFrame, _ table: DispatchTable, _ x23: CodeBlockView, _ x24: UnlinkedCodeBlockView) {
  if bitNumberW(Narrow.self, .shr, profiled: false, shadow: slow_path_urshift, pc, cfr, x23, x24, pb, numberTag) {
    let next = pc &+ 4
    do { let rb = LLIntBounds(x23, x24); become table[pb.stream(rb).u8(next)](md, pb, numberTag, notCellMask, next, cfr, table, x23, x24, rb) }
  }
  guard let p = callSlowPath(slow_path_urshift, pc, cfr, pb) else { become llintThrow(md, pb, numberTag, notCellMask, pc, cfr, table, x23, x24) }
  let next = p &+ 4
  do { let rb = LLIntBounds(x23, x24); become table[pb.stream(rb).u8(next)](md, pb, numberTag, notCellMask, next, cfr, table, x23, x24, rb) }
}

@section("__TEXT,__swift_llint,regular,pure_instructions")
@_silgen_name("swift_llint_op_unsigned")
@convention(preserve: "x19-x24,d8-d15")
func opUnsigned(_ md: MetadataTable, _ pb: BytecodePtr, _ numberTag: UInt64, _ notCellMask: NotCellMask,
    _ pc: UInt, _ cfr: CallFrame, _ table: DispatchTable, _ x23: CodeBlockView, _ x24: UnlinkedCodeBlockView, _ bounds: LLIntBounds) {
  let win = pb.stream(bounds).window(pc, 5)
  let f = cfr.open(x23, bounds)
  let w = win.u32(1) // dst, operand, profileIndex, next opcode!
  let v = f.value(sbyte(w, 1))
  guard _fastPath(Int32(truncatingIfNeeded: v) >= 0) else { become llintSlowDirect_Unsigned(md, pb, numberTag, notCellMask, pc, cfr, table, x23, x24) }
  f.write(sbyte(w, 0), canaryValue(v, numberTag))
  become table[byte(w, 3)](md, pb, numberTag, notCellMask, pc &+ 4, cfr, table, x23, x24, bounds)
}

@_silgen_name("swift_llint_slow_direct_unsigned")
@convention(preserve: "x19-x24,d8-d15")
@inline(never)
func llintSlowDirect_Unsigned(_ md: MetadataTable, _ pb: BytecodePtr, _ numberTag: UInt64, _ notCellMask: NotCellMask,
    _ pc: UInt, _ cfr: CallFrame, _ table: DispatchTable, _ x23: CodeBlockView, _ x24: UnlinkedCodeBlockView) {
  let bs = pb.stream(x24)
  let f = cfr.open(x23)
  let w = bs.bytes4(pc, 0)
  let v = f.value(sbyte(w, 2))
  if _fastPath(v >= numberTag) {
    canaryTrap()
#if LLINT_SHADOW_CHECK
    let before = ShadowState(f, sbyte(w, 1), x24.profileBitsAddress(binary: false, Int(byte(w, 3))))
#endif
#if LLINT_SHADOW_NEGCTL
    x24.orUnaryProfile(Int(byte(w, 3)), 0x1B)
#else
    x24.orUnaryProfile(Int(byte(w, 3)), 0x0B)
#endif
    f.write(sbyte(w, 1), canaryValue(boxDouble(Double(UInt32(truncatingIfNeeded: v)), numberTag), numberTag))
#if LLINT_SHADOW_CHECK
    shadowCheck(slow_path_unsigned, pc, cfr, x23, pb, before)
#endif
    let next = pc &+ 4
    do { let rb = LLIntBounds(x23, x24); become table[pb.stream(rb).u8(next)](md, pb, numberTag, notCellMask, next, cfr, table, x23, x24, rb) }
  }
  guard let p = callSlowPath(slow_path_unsigned, pc, cfr, pb) else { become llintThrow(md, pb, numberTag, notCellMask, pc, cfr, table, x23, x24) }
  let next = p &+ 4
  do { let rb = LLIntBounds(x23, x24); become table[pb.stream(rb).u8(next)](md, pb, numberTag, notCellMask, next, cfr, table, x23, x24, rb) }
}

@section("__TEXT,__swift_llint,regular,pure_instructions")
@_silgen_name("swift_llint_op_to_this")
@convention(preserve: "x19-x24,d8-d15")
func opToThis(_ md: MetadataTable, _ pb: BytecodePtr, _ numberTag: UInt64, _ notCellMask: NotCellMask,
    _ pc: UInt, _ cfr: CallFrame, _ table: DispatchTable, _ x23: CodeBlockView, _ x24: UnlinkedCodeBlockView, _ bounds: LLIntBounds) {
  let win = pb.stream(bounds).window(pc, 6)
  let f = cfr.open(x23, bounds)
  let w = win.u32(1) // srcDst, cachedStructureID, valueProfile, metadataID
  let v = f.read(sbyte(w, 0))
  if _fastPath(v & notCellMask == 0) {
    let cell = unsafe JSCellView(v, notCellMask)
    let meta = md.entry(47, UInt32(byte(w, 3)), size: LLINT_TO_THIS_METADATA_SIZE, align: 4)
    if _fastPath(cell.structureID == meta.cachedStructureID) {
      canaryTrap()
      become table[win.u8(5)](md, pb, numberTag, notCellMask, pc &+ 5, cfr, table, x23, x24, bounds)
    }
    let type = cell.jsType
    if meta.toThisStatus == 1 && type >= LLINT_JSTYPE_OBJECT && type &- LLINT_JSTYPE_FIRST_SCOPE > LLINT_JSTYPE_SCOPE_SPAN {
      md.profileValue(UInt32(byte(w, 2)), v)
      become table[win.u8(5)](md, pb, numberTag, notCellMask, pc &+ 5, cfr, table, x23, x24, bounds)
    }
  }
  become llintSlowDirect_ToThis(md, pb, numberTag, notCellMask, pc, cfr, table, x23, x24)
}

// The slow case of op_to_this: its own C call and its own dispatch `br`, not the shared swift_llint_slow_op (a jump
// table on the opcode, one `br` for every slow-case dispatch).
@_silgen_name("swift_llint_slow_direct_to_this")
@convention(preserve: "x19-x24,d8-d15")
@inline(never)
func llintSlowDirect_ToThis(_ md: MetadataTable, _ pb: BytecodePtr, _ numberTag: UInt64, _ notCellMask: NotCellMask,
    _ pc: UInt, _ cfr: CallFrame, _ table: DispatchTable, _ x23: CodeBlockView, _ x24: UnlinkedCodeBlockView) {
  // JSValue::toThis where it allocates nothing: a scope object (the global object among them) becomes globalThis in
  // sloppy code and undefined in strict code; undefined / null become globalThis in sloppy code; a strict primitive
  // stays itself. Each is a result other than the incoming object, so the
  // metadata goes ToThisConflicted with no cached structure, as slow_path_to_this leaves it. Sloppy primitives (a
  // wrapper object) go to C++.
  do {
    let rb = LLIntBounds(x23, x24)
    let win = pb.stream(rb).window(pc, 6)
    let f = cfr.open(x23, rb)
    let w = win.u32(1) // srcDst, ecmaMode (0 strict, 1 sloppy), valueProfile, metadataID
    let v = f.read(sbyte(w, 0))
    let sloppy = byte(w, 1) != 0
    var result: UInt64? = nil
    if v & notCellMask == 0 {
      let t = unsafe JSCellView(v, notCellMask).jsType
      if t >= LLINT_JSTYPE_OBJECT && t &- LLINT_JSTYPE_FIRST_SCOPE <= LLINT_JSTYPE_SCOPE_SPAN {
        result = sloppy ? UInt64(x23.globalObject.globalThis) : LLINT_JSVALUE_UNDEFINED
      }
    } else if v == LLINT_JSVALUE_UNDEFINED || v == LLINT_JSVALUE_NULL {
      result = sloppy ? UInt64(x23.globalObject.globalThis) : v
    } else if !sloppy {
      result = v
    }
    if var r = result {
#if LLINT_TO_THIS_NEG
      r = LLINT_JSVALUE_NULL  // negative control
#endif
      md.entry(47, UInt32(byte(w, 3)), size: LLINT_TO_THIS_METADATA_SIZE, align: 4).setToThisConflicted()
      f.write(sbyte(w, 0), r)
      md.profileValue(UInt32(byte(w, 2)), r)
      become table[win.u8(5)](md, pb, numberTag, notCellMask, pc &+ 5, cfr, table, x23, x24, rb)
    }
  }
  guard let p = callSlowPath(slow_path_to_this, pc, cfr, pb) else { become llintThrow(md, pb, numberTag, notCellMask, pc, cfr, table, x23, x24) }
  let next = p &+ 5
  do { let rb = LLIntBounds(x23, x24); become table[pb.stream(rb).u8(next)](md, pb, numberTag, notCellMask, next, cfr, table, x23, x24, rb) }
}

@section("__TEXT,__swift_llint,regular,pure_instructions")
@_silgen_name("swift_llint_op_mod")
@convention(preserve: "x19-x24,d8-d15")
func opMod(_ md: MetadataTable, _ pb: BytecodePtr, _ numberTag: UInt64, _ notCellMask: NotCellMask,
    _ pc: UInt, _ cfr: CallFrame, _ table: DispatchTable, _ x23: CodeBlockView, _ x24: UnlinkedCodeBlockView, _ bounds: LLIntBounds) {
  let bs = pb.stream(bounds)
  let f = cfr.open(x23, bounds)
  let w = bs.bytes4(pc, 1)
  let lhs = f.value(sbyte(w, 1))
  let rhs = f.value(sbyte(w, 2))
  if _fastPath(lhs >= numberTag), _fastPath(rhs >= numberTag) {
    let a = Int64(Int32(truncatingIfNeeded: lhs))
    let b = Int64(Int32(truncatingIfNeeded: rhs))
    if _fastPath(b != 0) {
      let r = a % b
      if _fastPath(r != 0 || a >= 0) {
        f.write(sbyte(w, 0), canaryValue(boxInt32(Int32(truncatingIfNeeded: r), numberTag), numberTag))
        become table[byte(w, 3)](md, pb, numberTag, notCellMask, pc &+ 4, cfr, table, x23, x24, bounds)
      }
    }
  }
  become llintSlowDirect_Mod(md, pb, numberTag, notCellMask, pc, cfr, table, x23, x24)
}

// The slow case of op_mod: its own C call and its own dispatch `br`, not the shared swift_llint_slow_op (a jump
// table on the opcode, one `br` for every slow-case dispatch).
@_silgen_name("swift_llint_slow_direct_mod")
@convention(preserve: "x19-x24,d8-d15")
@inline(never)
func llintSlowDirect_Mod(_ md: MetadataTable, _ pb: BytecodePtr, _ numberTag: UInt64, _ notCellMask: NotCellMask,
    _ pc: UInt, _ cfr: CallFrame, _ table: DispatchTable, _ x23: CodeBlockView, _ x24: UnlinkedCodeBlockView) {
  // Two numbers that the int32 path declines (a double operand, a zero divisor, a negative zero result): jsRemainder's
  // fmod (slow_path_mod records no profile).
  do {
    let rb = LLIntBounds(x23, x24)
    let bs = pb.stream(rb)
    let f = cfr.open(x23, rb)
    let w = bs.bytes4(pc, 1)
    let lhs = f.value(sbyte(w, 1)), rhs = f.value(sbyte(w, 2))
    if lhs & numberTag != 0 && rhs & numberTag != 0 {
      let a = lhs >= numberTag ? Double(Int32(truncatingIfNeeded: lhs)) : asDouble(lhs, numberTag)
      let b = rhs >= numberTag ? Double(Int32(truncatingIfNeeded: rhs)) : asDouble(rhs, numberTag)
#if LLINT_MOD_DOUBLE_NEG
      let r = a.truncatingRemainder(dividingBy: b) + 1  // negative control
#else
      let r = a.truncatingRemainder(dividingBy: b)
#endif
      f.write(sbyte(w, 0), boxNumberCanonical(r, numberTag))
      let next = pc &+ 4
      become table[bs.u8(next)](md, pb, numberTag, notCellMask, next, cfr, table, x23, x24, rb)
    }
  }
  guard let p = callSlowPath(slow_path_mod, pc, cfr, pb) else { become llintThrow(md, pb, numberTag, notCellMask, pc, cfr, table, x23, x24) }
  let next = p &+ 4
  do { let rb = LLIntBounds(x23, x24); become table[pb.stream(rb).u8(next)](md, pb, numberTag, notCellMask, next, cfr, table, x23, x24, rb) }
}

@section("__TEXT,__swift_llint,regular,pure_instructions")
@_silgen_name("swift_llint_op_to_numeric")
@convention(preserve: "x19-x24,d8-d15")
func opToNumeric(_ md: MetadataTable, _ pb: BytecodePtr, _ numberTag: UInt64, _ notCellMask: NotCellMask,
    _ pc: UInt, _ cfr: CallFrame, _ table: DispatchTable, _ x23: CodeBlockView, _ x24: UnlinkedCodeBlockView, _ bounds: LLIntBounds) {
  let f = cfr.open(x23, bounds)
  let w = pb.stream(bounds).bytes4(pc, 1) // dst, operand, profileIndex, next opcode
  let v = f.value(sbyte(w, 1))
  if _slowPath(v < numberTag) {
    guard v & numberTag != 0 else { become llintSlowDirect_ToNumeric(md, pb, numberTag, notCellMask, pc, cfr, table, x23, x24) }
    x24.orUnaryProfile(Int(byte(w, 2)), 128)
  }
  f.write(sbyte(w, 0), canaryValue(v, numberTag))
  become table[byte(w, 3)](md, pb, numberTag, notCellMask, pc &+ 4, cfr, table, x23, x24, bounds)
}

// The slow case of op_to_numeric: its own C call and its own dispatch `br`, not the shared swift_llint_slow_op (a jump
// table on the opcode, one `br` for every slow-case dispatch).
@_silgen_name("swift_llint_slow_direct_to_numeric")
@convention(preserve: "x19-x24,d8-d15")
@inline(never)
func llintSlowDirect_ToNumeric(_ md: MetadataTable, _ pb: BytecodePtr, _ numberTag: UInt64, _ notCellMask: NotCellMask,
    _ pc: UInt, _ cfr: CallFrame, _ table: DispatchTable, _ x23: CodeBlockView, _ x24: UnlinkedCodeBlockView) {
  guard let p = callSlowPath(slow_path_to_numeric, pc, cfr, pb) else { become llintThrow(md, pb, numberTag, notCellMask, pc, cfr, table, x23, x24) }
  let next = p &+ 4
  do { let rb = LLIntBounds(x23, x24); become table[pb.stream(rb).u8(next)](md, pb, numberTag, notCellMask, next, cfr, table, x23, x24, rb) }
}

@unsafe @inline(always)
func strictEqualMedium(_ lhs: UInt64, _ rhs: UInt64, _ numberTag: UInt64, _ notCellMask: NotCellMask) -> Bool? {
  if lhs & numberTag != 0 {
    guard rhs & numberTag != 0 else { return false }
    let a = lhs >= numberTag ? Double(Int32(truncatingIfNeeded: lhs)) : asDouble(lhs, numberTag)
    let b = rhs >= numberTag ? Double(Int32(truncatingIfNeeded: rhs)) : asDouble(rhs, numberTag)
    return a == b
  }
  if rhs & numberTag != 0 { return false }
  if lhs == rhs { return true }
  if (lhs | rhs) & notCellMask != 0 { return false }
  let cA = unsafe JSCellView(lhs, notCellMask), cB = unsafe JSCellView(rhs, notCellMask)
  let tA = cA.jsType
  if tA != cB.jsType { return false }
  if tA == LLINT_JSTYPE_STRING { return cA.stringEqual(cB) }
  if tA > LLINT_JSTYPE_LAST_VALUE_COMPARE { return false }
  return nil
}

@unsafe @inline(always)
func abstractEqualMedium(_ lhs: UInt64, _ rhs: UInt64, _ x23: CodeBlockView, _ numberTag: UInt64, _ notCellMask: NotCellMask) -> Bool? {
  if lhs & numberTag != 0 {
    if rhs & numberTag != 0 {
      let a = lhs >= numberTag ? Double(Int32(truncatingIfNeeded: lhs)) : asDouble(lhs, numberTag)
      let b = rhs >= numberTag ? Double(Int32(truncatingIfNeeded: rhs)) : asDouble(rhs, numberTag)
      return a == b
    }
    if (rhs & ~8) == LLINT_JSVALUE_NULL { return false }
    return nil
  }
  if rhs & numberTag != 0 {
    if (lhs & ~8) == LLINT_JSVALUE_NULL { return false }
    return nil
  }
  if lhs == rhs { return true }
  if (lhs & ~8) == LLINT_JSVALUE_NULL {
    if (rhs & ~8) == LLINT_JSVALUE_NULL { return true }
    if rhs & notCellMask != 0 { return false }
    let c = unsafe JSCellView(rhs, notCellMask)
    if _slowPath(c.typeFlags & LLINT_TYPE_FLAG_MASQUERADES_AS_UNDEFINED != 0) {
      return masqueradesAsUndefinedHere(c, x23)
    }
    return false
  }
  if (rhs & ~8) == LLINT_JSVALUE_NULL {
    if lhs & notCellMask != 0 { return false }
    let c = unsafe JSCellView(lhs, notCellMask)
    if _slowPath(c.typeFlags & LLINT_TYPE_FLAG_MASQUERADES_AS_UNDEFINED != 0) {
      return masqueradesAsUndefinedHere(c, x23)
    }
    return false
  }
  if (lhs | rhs) & notCellMask != 0 {
    if lhs & notCellMask != 0 && rhs & notCellMask != 0 { return false }
    return nil
  }
  let cA = unsafe JSCellView(lhs, notCellMask), cB = unsafe JSCellView(rhs, notCellMask)
  let tA = cA.jsType, tB = cB.jsType
  if tA >= LLINT_JSTYPE_OBJECT && tB >= LLINT_JSTYPE_OBJECT { return false }
  if tA == LLINT_JSTYPE_STRING && tB == LLINT_JSTYPE_STRING { return cA.stringEqual(cB) }
  if tA == LLINT_JSTYPE_SYMBOL && tB == LLINT_JSTYPE_SYMBOL { return false }
  return nil
}

@inline(always)
func eqInt32Values(_ lhs: UInt64, _ rhs: UInt64, _ numberTag: UInt64) -> Bool? {
  guard _fastPath(lhs >= numberTag), _fastPath(rhs >= numberTag) else { return nil }
  let r = UInt32(truncatingIfNeeded: lhs) == UInt32(truncatingIfNeeded: rhs)
  return canaryValue(lhs, numberTag) != lhs ? !r : r
}

@_silgen_name("swift_llint_medium_eq")
@convention(preserve: "x19-x24,d8-d15")
@inline(never)
func llintMedium_Eq(_ md: MetadataTable, _ pb: BytecodePtr, _ numberTag: UInt64, _ notCellMask: NotCellMask,
    _ pc: UInt, _ cfr: CallFrame, _ table: DispatchTable, _ x23: CodeBlockView, _ x24: UnlinkedCodeBlockView, _ bounds: LLIntBounds, _ lhs: UInt64, _ rhs: UInt64, _ w: UInt32) {
  guard let r = unsafe abstractEqualMedium(lhs, rhs, x23, numberTag, notCellMask) else {
    become llintSlowDirect_Eq(md, pb, numberTag, notCellMask, pc, cfr, table, x23, x24)
  }
  cfr.open(x23, bounds).write(sbyte(w, 0), boxBool(r))
  become table[byte(w, 3)](md, pb, numberTag, notCellMask, pc &+ 4, cfr, table, x23, x24, bounds)
}

@_silgen_name("swift_llint_medium_neq")
@convention(preserve: "x19-x24,d8-d15")
@inline(never)
func llintMedium_Neq(_ md: MetadataTable, _ pb: BytecodePtr, _ numberTag: UInt64, _ notCellMask: NotCellMask,
    _ pc: UInt, _ cfr: CallFrame, _ table: DispatchTable, _ x23: CodeBlockView, _ x24: UnlinkedCodeBlockView, _ bounds: LLIntBounds, _ lhs: UInt64, _ rhs: UInt64, _ w: UInt32) {
  guard let r = unsafe abstractEqualMedium(lhs, rhs, x23, numberTag, notCellMask) else {
    become llintSlowDirect_Neq(md, pb, numberTag, notCellMask, pc, cfr, table, x23, x24)
  }
  cfr.open(x23, bounds).write(sbyte(w, 0), boxBool(!r))
  become table[byte(w, 3)](md, pb, numberTag, notCellMask, pc &+ 4, cfr, table, x23, x24, bounds)
}

@_silgen_name("swift_llint_medium_stricteq")
@convention(preserve: "x19-x24,d8-d15")
@inline(never)
func llintMedium_Stricteq(_ md: MetadataTable, _ pb: BytecodePtr, _ numberTag: UInt64, _ notCellMask: NotCellMask,
    _ pc: UInt, _ cfr: CallFrame, _ table: DispatchTable, _ x23: CodeBlockView, _ x24: UnlinkedCodeBlockView, _ bounds: LLIntBounds, _ lhs: UInt64, _ rhs: UInt64, _ w: UInt32) {
  guard let r = unsafe strictEqualMedium(lhs, rhs, numberTag, notCellMask) else {
    become llintSlowDirect_Stricteq(md, pb, numberTag, notCellMask, pc, cfr, table, x23, x24)
  }
  cfr.open(x23, bounds).write(sbyte(w, 0), boxBool(r))
  become table[byte(w, 3)](md, pb, numberTag, notCellMask, pc &+ 4, cfr, table, x23, x24, bounds)
}

@_silgen_name("swift_llint_medium_nstricteq")
@convention(preserve: "x19-x24,d8-d15")
@inline(never)
func llintMedium_Nstricteq(_ md: MetadataTable, _ pb: BytecodePtr, _ numberTag: UInt64, _ notCellMask: NotCellMask,
    _ pc: UInt, _ cfr: CallFrame, _ table: DispatchTable, _ x23: CodeBlockView, _ x24: UnlinkedCodeBlockView, _ bounds: LLIntBounds, _ lhs: UInt64, _ rhs: UInt64, _ w: UInt32) {
  guard let r = unsafe strictEqualMedium(lhs, rhs, numberTag, notCellMask) else {
    become llintSlowDirect_Nstricteq(md, pb, numberTag, notCellMask, pc, cfr, table, x23, x24)
  }
  cfr.open(x23, bounds).write(sbyte(w, 0), boxBool(!r))
  become table[byte(w, 3)](md, pb, numberTag, notCellMask, pc &+ 4, cfr, table, x23, x24, bounds)
}

@_silgen_name("swift_llint_medium_jstricteq")
@convention(preserve: "x19-x24,d8-d15")
@inline(never)
func llintMedium_Jstricteq(_ md: MetadataTable, _ pb: BytecodePtr, _ numberTag: UInt64, _ notCellMask: NotCellMask,
    _ pc: UInt, _ cfr: CallFrame, _ table: DispatchTable, _ x23: CodeBlockView, _ x24: UnlinkedCodeBlockView, _ bounds: LLIntBounds, _ lhs: UInt64, _ rhs: UInt64, _ w: UInt32) {
  guard let r = unsafe strictEqualMedium(lhs, rhs, numberTag, notCellMask) else {
    become llintSlowBranch_jstricteq(md, pb, numberTag, notCellMask, pc, cfr, table, x23, x24)
  }
  if r {
    let offset = sbyte(w, 2)
    if _slowPath(offset == 0) { become llintJumpOutOfLine(md, pb, numberTag, notCellMask, pc, cfr, table, x23, x24) }
    let next = UInt(bitPattern: Int(bitPattern: pc) &+ offset)
    become table[pb.stream(bounds).u8(next)](md, pb, numberTag, notCellMask, next, cfr, table, x23, x24, bounds)
  }
  become table[byte(w, 3)](md, pb, numberTag, notCellMask, pc &+ 4, cfr, table, x23, x24, bounds)
}

@_silgen_name("swift_llint_medium_jnstricteq")
@convention(preserve: "x19-x24,d8-d15")
@inline(never)
func llintMedium_Jnstricteq(_ md: MetadataTable, _ pb: BytecodePtr, _ numberTag: UInt64, _ notCellMask: NotCellMask,
    _ pc: UInt, _ cfr: CallFrame, _ table: DispatchTable, _ x23: CodeBlockView, _ x24: UnlinkedCodeBlockView, _ bounds: LLIntBounds, _ lhs: UInt64, _ rhs: UInt64, _ w: UInt32) {
  guard let r = unsafe strictEqualMedium(lhs, rhs, numberTag, notCellMask) else {
    become llintSlowBranch_jnstricteq(md, pb, numberTag, notCellMask, pc, cfr, table, x23, x24)
  }
  if !r {
    let offset = sbyte(w, 2)
    if _slowPath(offset == 0) { become llintJumpOutOfLine(md, pb, numberTag, notCellMask, pc, cfr, table, x23, x24) }
    let next = UInt(bitPattern: Int(bitPattern: pc) &+ offset)
    become table[pb.stream(bounds).u8(next)](md, pb, numberTag, notCellMask, next, cfr, table, x23, x24, bounds)
  }
  become table[byte(w, 3)](md, pb, numberTag, notCellMask, pc &+ 4, cfr, table, x23, x24, bounds)
}

@_silgen_name("swift_llint_medium_jeq")
@convention(preserve: "x19-x24,d8-d15")
@inline(never)
func llintMedium_Jeq(_ md: MetadataTable, _ pb: BytecodePtr, _ numberTag: UInt64, _ notCellMask: NotCellMask,
    _ pc: UInt, _ cfr: CallFrame, _ table: DispatchTable, _ x23: CodeBlockView, _ x24: UnlinkedCodeBlockView, _ bounds: LLIntBounds, _ lhs: UInt64, _ rhs: UInt64, _ w: UInt32) {
  guard let r = unsafe abstractEqualMedium(lhs, rhs, x23, numberTag, notCellMask) else {
    become llintSlowBranch_jeq(md, pb, numberTag, notCellMask, pc, cfr, table, x23, x24)
  }
  if r {
    let offset = sbyte(w, 2)
    if _slowPath(offset == 0) { become llintJumpOutOfLine(md, pb, numberTag, notCellMask, pc, cfr, table, x23, x24) }
    let next = UInt(bitPattern: Int(bitPattern: pc) &+ offset)
    become table[pb.stream(bounds).u8(next)](md, pb, numberTag, notCellMask, next, cfr, table, x23, x24, bounds)
  }
  become table[byte(w, 3)](md, pb, numberTag, notCellMask, pc &+ 4, cfr, table, x23, x24, bounds)
}

@_silgen_name("swift_llint_medium_jneq")
@convention(preserve: "x19-x24,d8-d15")
@inline(never)
func llintMedium_Jneq(_ md: MetadataTable, _ pb: BytecodePtr, _ numberTag: UInt64, _ notCellMask: NotCellMask,
    _ pc: UInt, _ cfr: CallFrame, _ table: DispatchTable, _ x23: CodeBlockView, _ x24: UnlinkedCodeBlockView, _ bounds: LLIntBounds, _ lhs: UInt64, _ rhs: UInt64, _ w: UInt32) {
  guard let r = unsafe abstractEqualMedium(lhs, rhs, x23, numberTag, notCellMask) else {
    become llintSlowBranch_jneq(md, pb, numberTag, notCellMask, pc, cfr, table, x23, x24)
  }
  if !r {
    let offset = sbyte(w, 2)
    if _slowPath(offset == 0) { become llintJumpOutOfLine(md, pb, numberTag, notCellMask, pc, cfr, table, x23, x24) }
    let next = UInt(bitPattern: Int(bitPattern: pc) &+ offset)
    become table[pb.stream(bounds).u8(next)](md, pb, numberTag, notCellMask, next, cfr, table, x23, x24, bounds)
  }
  become table[byte(w, 3)](md, pb, numberTag, notCellMask, pc &+ 4, cfr, table, x23, x24, bounds)
}

@section("__TEXT,__swift_llint,regular,pure_instructions")
@_silgen_name("swift_llint_op_eq")
@convention(preserve: "x19-x24,d8-d15")
func opEq(_ md: MetadataTable, _ pb: BytecodePtr, _ numberTag: UInt64, _ notCellMask: NotCellMask,
    _ pc: UInt, _ cfr: CallFrame, _ table: DispatchTable, _ x23: CodeBlockView, _ x24: UnlinkedCodeBlockView, _ bounds: LLIntBounds) {
  let f = cfr.open(x23, bounds)
  let w = pb.stream(bounds).bytes4(pc, 1)
  let lhs = f.value(sbyte(w, 1)), rhs = f.value(sbyte(w, 2))
  guard let r = eqInt32Values(lhs, rhs, numberTag) else {
    become llintMedium_Eq(md, pb, numberTag, notCellMask, pc, cfr, table, x23, x24, bounds, lhs, rhs, w)
  }
  f.write(sbyte(w, 0), boxBool(r))
  become table[byte(w, 3)](md, pb, numberTag, notCellMask, pc &+ 4, cfr, table, x23, x24, bounds)
}

// The slow case of op_eq: its own C call and its own dispatch `br`, not the shared swift_llint_slow_op (a jump
// table on the opcode, one `br` for every slow-case dispatch).
@_silgen_name("swift_llint_slow_direct_eq")
@convention(preserve: "x19-x24,d8-d15")
@inline(never)
func llintSlowDirect_Eq(_ md: MetadataTable, _ pb: BytecodePtr, _ numberTag: UInt64, _ notCellMask: NotCellMask,
    _ pc: UInt, _ cfr: CallFrame, _ table: DispatchTable, _ x23: CodeBlockView, _ x24: UnlinkedCodeBlockView) {
  guard let p = callSlowPath(slow_path_eq, pc, cfr, pb) else { become llintThrow(md, pb, numberTag, notCellMask, pc, cfr, table, x23, x24) }
  let next = p &+ 4
  do { let rb = LLIntBounds(x23, x24); become table[pb.stream(rb).u8(next)](md, pb, numberTag, notCellMask, next, cfr, table, x23, x24, rb) }
}

@section("__TEXT,__swift_llint,regular,pure_instructions")
@_silgen_name("swift_llint_op_neq")
@convention(preserve: "x19-x24,d8-d15")
func opNeq(_ md: MetadataTable, _ pb: BytecodePtr, _ numberTag: UInt64, _ notCellMask: NotCellMask,
    _ pc: UInt, _ cfr: CallFrame, _ table: DispatchTable, _ x23: CodeBlockView, _ x24: UnlinkedCodeBlockView, _ bounds: LLIntBounds) {
  let f = cfr.open(x23, bounds)
  let w = pb.stream(bounds).bytes4(pc, 1)
  let lhs = f.value(sbyte(w, 1)), rhs = f.value(sbyte(w, 2))
  guard let r = eqInt32Values(lhs, rhs, numberTag) else {
    become llintMedium_Neq(md, pb, numberTag, notCellMask, pc, cfr, table, x23, x24, bounds, lhs, rhs, w)
  }
  f.write(sbyte(w, 0), boxBool(!r))
  become table[byte(w, 3)](md, pb, numberTag, notCellMask, pc &+ 4, cfr, table, x23, x24, bounds)
}

// The slow case of op_neq: its own C call and its own dispatch `br`, not the shared swift_llint_slow_op (a jump
// table on the opcode, one `br` for every slow-case dispatch).
@_silgen_name("swift_llint_slow_direct_neq")
@convention(preserve: "x19-x24,d8-d15")
@inline(never)
func llintSlowDirect_Neq(_ md: MetadataTable, _ pb: BytecodePtr, _ numberTag: UInt64, _ notCellMask: NotCellMask,
    _ pc: UInt, _ cfr: CallFrame, _ table: DispatchTable, _ x23: CodeBlockView, _ x24: UnlinkedCodeBlockView) {
  guard let p = callSlowPath(slow_path_neq, pc, cfr, pb) else { become llintThrow(md, pb, numberTag, notCellMask, pc, cfr, table, x23, x24) }
  let next = p &+ 4
  do { let rb = LLIntBounds(x23, x24); become table[pb.stream(rb).u8(next)](md, pb, numberTag, notCellMask, next, cfr, table, x23, x24, rb) }
}

@unsafe @inline(always)
func strictEqual(_ lhs: UInt64, _ rhs: UInt64, _ numberTag: UInt64, _ notCellMask: NotCellMask) -> Bool? {
  let low: UInt64 = 1 << 49
  if _slowPath((lhs &+ low) | (rhs &+ low) >= low &<< 1) { return nil }
  if lhs == rhs { return canaryValue(lhs, numberTag) == lhs }
  if lhs & notCellMask != 0 || rhs & notCellMask != 0 { return canaryValue(lhs, numberTag) != lhs }
  if _slowPath(unsafe JSCellView(lhs, notCellMask).jsType <= LLINT_JSTYPE_LAST_VALUE_COMPARE),
     _slowPath(unsafe JSCellView(rhs, notCellMask).jsType <= LLINT_JSTYPE_LAST_VALUE_COMPARE) { return nil }
  return false
}

@section("__TEXT,__swift_llint,regular,pure_instructions")
@_silgen_name("swift_llint_op_stricteq")
@convention(preserve: "x19-x24,d8-d15")
func opStricteq(_ md: MetadataTable, _ pb: BytecodePtr, _ numberTag: UInt64, _ notCellMask: NotCellMask,
    _ pc: UInt, _ cfr: CallFrame, _ table: DispatchTable, _ x23: CodeBlockView, _ x24: UnlinkedCodeBlockView, _ bounds: LLIntBounds) {
  let f = cfr.open(x23, bounds)
  let w = pb.stream(bounds).bytes4(pc, 1)
  let lhs = f.value(sbyte(w, 1)), rhs = f.value(sbyte(w, 2))
  guard let r = unsafe strictEqual(lhs, rhs, numberTag, notCellMask) else {
    become llintMedium_Stricteq(md, pb, numberTag, notCellMask, pc, cfr, table, x23, x24, bounds, lhs, rhs, w)
  }
  f.write(sbyte(w, 0), boxBool(r))
  become table[byte(w, 3)](md, pb, numberTag, notCellMask, pc &+ 4, cfr, table, x23, x24, bounds)
}

// The slow case of op_stricteq: its own C call and its own dispatch `br`, not the shared swift_llint_slow_op (a jump
// table on the opcode, one `br` for every slow-case dispatch).
@_silgen_name("swift_llint_slow_direct_stricteq")
@convention(preserve: "x19-x24,d8-d15")
@inline(never)
func llintSlowDirect_Stricteq(_ md: MetadataTable, _ pb: BytecodePtr, _ numberTag: UInt64, _ notCellMask: NotCellMask,
    _ pc: UInt, _ cfr: CallFrame, _ table: DispatchTable, _ x23: CodeBlockView, _ x24: UnlinkedCodeBlockView) {
  guard let p = callSlowPath(slow_path_stricteq, pc, cfr, pb) else { become llintThrow(md, pb, numberTag, notCellMask, pc, cfr, table, x23, x24) }
  let next = p &+ 4
  do { let rb = LLIntBounds(x23, x24); become table[pb.stream(rb).u8(next)](md, pb, numberTag, notCellMask, next, cfr, table, x23, x24, rb) }
}

@section("__TEXT,__swift_llint,regular,pure_instructions")
@_silgen_name("swift_llint_op_nstricteq")
@convention(preserve: "x19-x24,d8-d15")
func opNstricteq(_ md: MetadataTable, _ pb: BytecodePtr, _ numberTag: UInt64, _ notCellMask: NotCellMask,
    _ pc: UInt, _ cfr: CallFrame, _ table: DispatchTable, _ x23: CodeBlockView, _ x24: UnlinkedCodeBlockView, _ bounds: LLIntBounds) {
  let f = cfr.open(x23, bounds)
  let w = pb.stream(bounds).bytes4(pc, 1)
  let lhs = f.value(sbyte(w, 1)), rhs = f.value(sbyte(w, 2))
  guard let r = unsafe strictEqual(lhs, rhs, numberTag, notCellMask) else {
    become llintMedium_Nstricteq(md, pb, numberTag, notCellMask, pc, cfr, table, x23, x24, bounds, lhs, rhs, w)
  }
  f.write(sbyte(w, 0), boxBool(!r))
  become table[byte(w, 3)](md, pb, numberTag, notCellMask, pc &+ 4, cfr, table, x23, x24, bounds)
}

// The slow case of op_nstricteq: its own C call and its own dispatch `br`, not the shared swift_llint_slow_op (a jump
// table on the opcode, one `br` for every slow-case dispatch).
@_silgen_name("swift_llint_slow_direct_nstricteq")
@convention(preserve: "x19-x24,d8-d15")
@inline(never)
func llintSlowDirect_Nstricteq(_ md: MetadataTable, _ pb: BytecodePtr, _ numberTag: UInt64, _ notCellMask: NotCellMask,
    _ pc: UInt, _ cfr: CallFrame, _ table: DispatchTable, _ x23: CodeBlockView, _ x24: UnlinkedCodeBlockView) {
  guard let p = callSlowPath(slow_path_nstricteq, pc, cfr, pb) else { become llintThrow(md, pb, numberTag, notCellMask, pc, cfr, table, x23, x24) }
  let next = p &+ 4
  do { let rb = LLIntBounds(x23, x24); become table[pb.stream(rb).u8(next)](md, pb, numberTag, notCellMask, next, cfr, table, x23, x24, rb) }
}

@section("__TEXT,__swift_llint,regular,pure_instructions")
@_silgen_name("swift_llint_op_jstricteq")
@convention(preserve: "x19-x24,d8-d15")
func opJstricteq(_ md: MetadataTable, _ pb: BytecodePtr, _ numberTag: UInt64, _ notCellMask: NotCellMask,
    _ pc: UInt, _ cfr: CallFrame, _ table: DispatchTable, _ x23: CodeBlockView, _ x24: UnlinkedCodeBlockView, _ bounds: LLIntBounds) {
  let bs = pb.stream(bounds)
  let f = cfr.open(x23, bounds)
  let w = bs.bytes4(pc, 1) // lhs, rhs, target, next opcode
  let lhs = f.value(sbyte(w, 0)), rhs = f.value(sbyte(w, 1))
  guard let r = unsafe strictEqual(lhs, rhs, numberTag, notCellMask) else {
    become llintMedium_Jstricteq(md, pb, numberTag, notCellMask, pc, cfr, table, x23, x24, bounds, lhs, rhs, w)
  }
  if r {
    let offset = sbyte(w, 2)
    if _slowPath(offset == 0) { become llintJumpOutOfLine(md, pb, numberTag, notCellMask, pc, cfr, table, x23, x24) }
    let next = UInt(bitPattern: Int(bitPattern: pc) &+ offset)
    become table[bs.u8(next)](md, pb, numberTag, notCellMask, next, cfr, table, x23, x24, bounds)
  }
  become table[byte(w, 3)](md, pb, numberTag, notCellMask, pc &+ 4, cfr, table, x23, x24, bounds)
}

@_silgen_name("swift_llint_slow_branch_jstricteq")
@convention(preserve: "x19-x24,d8-d15")
@inline(never)
func llintSlowBranch_jstricteq(_ md: MetadataTable, _ pb: BytecodePtr, _ numberTag: UInt64, _ notCellMask: NotCellMask,
    _ pc: UInt, _ cfr: CallFrame, _ table: DispatchTable, _ x23: CodeBlockView, _ x24: UnlinkedCodeBlockView) {
  guard let next = callSlowPath(llint_slow_path_jstricteq, pc, cfr, pb) else { become llintThrow(md, pb, numberTag, notCellMask, pc, cfr, table, x23, x24) }
  do { let rb = LLIntBounds(x23, x24); become table[pb.stream(rb).u8(next)](md, pb, numberTag, notCellMask, next, cfr, table, x23, x24, rb) }
}

@section("__TEXT,__swift_llint,regular,pure_instructions")
@_silgen_name("swift_llint_op_jnstricteq")
@convention(preserve: "x19-x24,d8-d15")
func opJnstricteq(_ md: MetadataTable, _ pb: BytecodePtr, _ numberTag: UInt64, _ notCellMask: NotCellMask,
    _ pc: UInt, _ cfr: CallFrame, _ table: DispatchTable, _ x23: CodeBlockView, _ x24: UnlinkedCodeBlockView, _ bounds: LLIntBounds) {
  let bs = pb.stream(bounds)
  let f = cfr.open(x23, bounds)
  let w = bs.bytes4(pc, 1) // lhs, rhs, target, next opcode
  let lhs = f.value(sbyte(w, 0)), rhs = f.value(sbyte(w, 1))
  guard let r = unsafe strictEqual(lhs, rhs, numberTag, notCellMask) else {
    become llintMedium_Jnstricteq(md, pb, numberTag, notCellMask, pc, cfr, table, x23, x24, bounds, lhs, rhs, w)
  }
  if !r {
    let offset = sbyte(w, 2)
    if _slowPath(offset == 0) { become llintJumpOutOfLine(md, pb, numberTag, notCellMask, pc, cfr, table, x23, x24) }
    let next = UInt(bitPattern: Int(bitPattern: pc) &+ offset)
    become table[bs.u8(next)](md, pb, numberTag, notCellMask, next, cfr, table, x23, x24, bounds)
  }
  become table[byte(w, 3)](md, pb, numberTag, notCellMask, pc &+ 4, cfr, table, x23, x24, bounds)
}

@_silgen_name("swift_llint_slow_branch_jnstricteq")
@convention(preserve: "x19-x24,d8-d15")
@inline(never)
func llintSlowBranch_jnstricteq(_ md: MetadataTable, _ pb: BytecodePtr, _ numberTag: UInt64, _ notCellMask: NotCellMask,
    _ pc: UInt, _ cfr: CallFrame, _ table: DispatchTable, _ x23: CodeBlockView, _ x24: UnlinkedCodeBlockView) {
  guard let next = callSlowPath(llint_slow_path_jnstricteq, pc, cfr, pb) else { become llintThrow(md, pb, numberTag, notCellMask, pc, cfr, table, x23, x24) }
  do { let rb = LLIntBounds(x23, x24); become table[pb.stream(rb).u8(next)](md, pb, numberTag, notCellMask, next, cfr, table, x23, x24, rb) }
}

@inline(always)
func jumpEqInt32(_ w: UInt32, _ f: FrameSpan, _ numberTag: UInt64) -> Bool? {
  let lhs = f.value(sbyte(w, 0))
  let rhs = f.value(sbyte(w, 1))
  guard _fastPath(lhs >= numberTag), _fastPath(rhs >= numberTag) else { return nil }
  let r = UInt32(truncatingIfNeeded: lhs) == UInt32(truncatingIfNeeded: rhs)
  return canaryValue(lhs, numberTag) != lhs ? !r : r
}

@section("__TEXT,__swift_llint,regular,pure_instructions")
@_silgen_name("swift_llint_op_jeq")
@convention(preserve: "x19-x24,d8-d15")
func opJeq(_ md: MetadataTable, _ pb: BytecodePtr, _ numberTag: UInt64, _ notCellMask: NotCellMask,
    _ pc: UInt, _ cfr: CallFrame, _ table: DispatchTable, _ x23: CodeBlockView, _ x24: UnlinkedCodeBlockView, _ bounds: LLIntBounds) {
  let bs = pb.stream(bounds)
  let f = cfr.open(x23, bounds)
  let w = bs.bytes4(pc, 1)
  let lhs = f.value(sbyte(w, 0)), rhs = f.value(sbyte(w, 1))
  guard let r = eqInt32Values(lhs, rhs, numberTag) else {
    become llintMedium_Jeq(md, pb, numberTag, notCellMask, pc, cfr, table, x23, x24, bounds, lhs, rhs, w)
  }
  if r {
    let offset = sbyte(w, 2)
    if _slowPath(offset == 0) { become llintJumpOutOfLine(md, pb, numberTag, notCellMask, pc, cfr, table, x23, x24) }
    let next = UInt(bitPattern: Int(bitPattern: pc) &+ offset)
    become table[bs.u8(next)](md, pb, numberTag, notCellMask, next, cfr, table, x23, x24, bounds)
  }
  become table[byte(w, 3)](md, pb, numberTag, notCellMask, pc &+ 4, cfr, table, x23, x24, bounds)
}

@_silgen_name("swift_llint_slow_branch_jeq")
@convention(preserve: "x19-x24,d8-d15")
@inline(never)
func llintSlowBranch_jeq(_ md: MetadataTable, _ pb: BytecodePtr, _ numberTag: UInt64, _ notCellMask: NotCellMask,
    _ pc: UInt, _ cfr: CallFrame, _ table: DispatchTable, _ x23: CodeBlockView, _ x24: UnlinkedCodeBlockView) {
  guard let next = callSlowPath(llint_slow_path_jeq, pc, cfr, pb) else { become llintThrow(md, pb, numberTag, notCellMask, pc, cfr, table, x23, x24) }
  do { let rb = LLIntBounds(x23, x24); become table[pb.stream(rb).u8(next)](md, pb, numberTag, notCellMask, next, cfr, table, x23, x24, rb) }
}

@section("__TEXT,__swift_llint,regular,pure_instructions")
@_silgen_name("swift_llint_op_jneq")
@convention(preserve: "x19-x24,d8-d15")
func opJneq(_ md: MetadataTable, _ pb: BytecodePtr, _ numberTag: UInt64, _ notCellMask: NotCellMask,
    _ pc: UInt, _ cfr: CallFrame, _ table: DispatchTable, _ x23: CodeBlockView, _ x24: UnlinkedCodeBlockView, _ bounds: LLIntBounds) {
  let bs = pb.stream(bounds)
  let f = cfr.open(x23, bounds)
  let w = bs.bytes4(pc, 1)
  let lhs = f.value(sbyte(w, 0)), rhs = f.value(sbyte(w, 1))
  guard let r = eqInt32Values(lhs, rhs, numberTag) else {
    become llintMedium_Jneq(md, pb, numberTag, notCellMask, pc, cfr, table, x23, x24, bounds, lhs, rhs, w)
  }
  if !r {
    let offset = sbyte(w, 2)
    if _slowPath(offset == 0) { become llintJumpOutOfLine(md, pb, numberTag, notCellMask, pc, cfr, table, x23, x24) }
    let next = UInt(bitPattern: Int(bitPattern: pc) &+ offset)
    become table[bs.u8(next)](md, pb, numberTag, notCellMask, next, cfr, table, x23, x24, bounds)
  }
  become table[byte(w, 3)](md, pb, numberTag, notCellMask, pc &+ 4, cfr, table, x23, x24, bounds)
}

@_silgen_name("swift_llint_slow_branch_jneq")
@convention(preserve: "x19-x24,d8-d15")
@inline(never)
func llintSlowBranch_jneq(_ md: MetadataTable, _ pb: BytecodePtr, _ numberTag: UInt64, _ notCellMask: NotCellMask,
    _ pc: UInt, _ cfr: CallFrame, _ table: DispatchTable, _ x23: CodeBlockView, _ x24: UnlinkedCodeBlockView) {
  guard let next = callSlowPath(llint_slow_path_jneq, pc, cfr, pb) else { become llintThrow(md, pb, numberTag, notCellMask, pc, cfr, table, x23, x24) }
  do { let rb = LLIntBounds(x23, x24); become table[pb.stream(rb).u8(next)](md, pb, numberTag, notCellMask, next, cfr, table, x23, x24, rb) }
}

@section("__TEXT,__swift_llint,regular,pure_instructions")
@_silgen_name("swift_llint_op_jeq_null")
@convention(preserve: "x19-x24,d8-d15")
func opJeqNull(_ md: MetadataTable, _ pb: BytecodePtr, _ numberTag: UInt64, _ notCellMask: NotCellMask,
    _ pc: UInt, _ cfr: CallFrame, _ table: DispatchTable, _ x23: CodeBlockView, _ x24: UnlinkedCodeBlockView, _ bounds: LLIntBounds) {
  let bs = pb.stream(bounds)
  let w = bs.bytes4(pc, 0) // opcode, operand, target, next opcode
  let v = cfr.open(x23, bounds).value(sbyte(w, 1))
  var taken = false
  if v & notCellMask == 0 {
    let cell = unsafe JSCellView(v, notCellMask)
    if _slowPath(cell.typeFlags & LLINT_TYPE_FLAG_MASQUERADES_AS_UNDEFINED != 0) {
      taken = masqueradesAsUndefinedHere(cell, x23)
    }
  } else {
    taken = v & ~8 == LLINT_JSVALUE_NULL
  }
  canaryTrap()
  if taken {
    let offset = sbyte(w, 2)
    if _slowPath(offset == 0) { become llintJumpOutOfLine(md, pb, numberTag, notCellMask, pc, cfr, table, x23, x24) }
    let next = UInt(bitPattern: Int(bitPattern: pc) &+ offset)
    become table[bs.u8(next)](md, pb, numberTag, notCellMask, next, cfr, table, x23, x24, bounds)
  }
  become table[byte(w, 3)](md, pb, numberTag, notCellMask, pc &+ 3, cfr, table, x23, x24, bounds)
}

@section("__TEXT,__swift_llint,regular,pure_instructions")
@_silgen_name("swift_llint_op_jneq_null")
@convention(preserve: "x19-x24,d8-d15")
func opJneqNull(_ md: MetadataTable, _ pb: BytecodePtr, _ numberTag: UInt64, _ notCellMask: NotCellMask,
    _ pc: UInt, _ cfr: CallFrame, _ table: DispatchTable, _ x23: CodeBlockView, _ x24: UnlinkedCodeBlockView, _ bounds: LLIntBounds) {
  let bs = pb.stream(bounds)
  let w = bs.bytes4(pc, 0) // opcode, operand, target, next opcode
  let v = cfr.open(x23, bounds).value(sbyte(w, 1))
  var taken = true
  if v & notCellMask == 0 {
    let cell = unsafe JSCellView(v, notCellMask)
    if _slowPath(cell.typeFlags & LLINT_TYPE_FLAG_MASQUERADES_AS_UNDEFINED != 0) {
      taken = !masqueradesAsUndefinedHere(cell, x23)
    }
  } else {
    taken = v & ~8 != LLINT_JSVALUE_NULL
  }
  canaryTrap()
  if taken {
    let offset = sbyte(w, 2)
    if _slowPath(offset == 0) { become llintJumpOutOfLine(md, pb, numberTag, notCellMask, pc, cfr, table, x23, x24) }
    let next = UInt(bitPattern: Int(bitPattern: pc) &+ offset)
    become table[bs.u8(next)](md, pb, numberTag, notCellMask, next, cfr, table, x23, x24, bounds)
  }
  become table[byte(w, 3)](md, pb, numberTag, notCellMask, pc &+ 3, cfr, table, x23, x24, bounds)
}

@section("__TEXT,__swift_llint,regular,pure_instructions")
@_silgen_name("swift_llint_op_jundefined_or_null")
@convention(preserve: "x19-x24,d8-d15")
func opJundefinedOrNull(_ md: MetadataTable, _ pb: BytecodePtr, _ numberTag: UInt64, _ notCellMask: NotCellMask,
    _ pc: UInt, _ cfr: CallFrame, _ table: DispatchTable, _ x23: CodeBlockView, _ x24: UnlinkedCodeBlockView, _ bounds: LLIntBounds) {
  let bs = pb.stream(bounds)
  let w = bs.bytes4(pc, 0)
  let v = cfr.open(x23, bounds).value(sbyte(w, 1))
  canaryTrap()
  if v & ~8 == LLINT_JSVALUE_NULL {
    let offset = sbyte(w, 2)
    if _slowPath(offset == 0) { become llintJumpOutOfLine(md, pb, numberTag, notCellMask, pc, cfr, table, x23, x24) }
    let next = UInt(bitPattern: Int(bitPattern: pc) &+ offset)
    become table[bs.u8(next)](md, pb, numberTag, notCellMask, next, cfr, table, x23, x24, bounds)
  }
  become table[byte(w, 3)](md, pb, numberTag, notCellMask, pc &+ 3, cfr, table, x23, x24, bounds)
}

@section("__TEXT,__swift_llint,regular,pure_instructions")
@_silgen_name("swift_llint_op_jnundefined_or_null")
@convention(preserve: "x19-x24,d8-d15")
func opJnundefinedOrNull(_ md: MetadataTable, _ pb: BytecodePtr, _ numberTag: UInt64, _ notCellMask: NotCellMask,
    _ pc: UInt, _ cfr: CallFrame, _ table: DispatchTable, _ x23: CodeBlockView, _ x24: UnlinkedCodeBlockView, _ bounds: LLIntBounds) {
  let bs = pb.stream(bounds)
  let w = bs.bytes4(pc, 0)
  let v = cfr.open(x23, bounds).value(sbyte(w, 1))
  canaryTrap()
  if v & ~8 != LLINT_JSVALUE_NULL {
    let offset = sbyte(w, 2)
    if _slowPath(offset == 0) { become llintJumpOutOfLine(md, pb, numberTag, notCellMask, pc, cfr, table, x23, x24) }
    let next = UInt(bitPattern: Int(bitPattern: pc) &+ offset)
    become table[bs.u8(next)](md, pb, numberTag, notCellMask, next, cfr, table, x23, x24, bounds)
  }
  become table[byte(w, 3)](md, pb, numberTag, notCellMask, pc &+ 3, cfr, table, x23, x24, bounds)
}

// The modes in order of frequency: ArrayLength, then JSString, then Default / ProtoLoad / Unset. jsStringLength must
// stay inline: opGetLength is frameless and cannot call.
@inline(always)
func inlineStringLength(_ cell: JSCellView, _ numberTag: UInt64) -> UInt64 {
  let len = cell.jsStringLengthInline
#if LLINT_STRLEN_NEG
  return canaryValue((UInt64(len) &+ 1) | numberTag, numberTag)
#else
  return canaryValue(UInt64(len) | numberTag, numberTag)
#endif
}

@inline(always)
func getLengthFast(_ meta: MetadataEntry, _ cell: JSCellView, _ structureID: UInt32, _ numberTag: UInt64) -> UInt64? {
  let mode = meta.getByIdMode
  if _fastPath(mode == 3) {
    let indexing = cell.indexingTypeAndMisc
    if _fastPath(indexing & LLINT_INDEXING_IS_ARRAY != 0 && indexing & LLINT_INDEXING_SHAPE_MASK != 0) {
      let length = cell.butterfly.publicLengthInt32
      if _fastPath(length >= 0) {
        return canaryValue(boxInt32(length, numberTag), numberTag)
      }
    }
    if cell.jsType == LLINT_JSTYPE_STRING {
      return inlineStringLength(cell, numberTag)
    }
    return nil
  }
  if _fastPath(cell.jsType == LLINT_JSTYPE_STRING) {
    return inlineStringLength(cell, numberTag)
  }
  // a StringObject's length is its string's (StringObject::getOwnPropertySlot asks the string first, and
  // JSString::getStringPropertySlot answers length, read-only); a DirectArguments without mapped arguments answers
  // m_length (DirectArguments::length). Neither caches.
  if cell.jsType == LLINT_JSTYPE_STRING_OBJECT {
#if LLINT_GET_LENGTH_NEG
    return boxInt32(0, numberTag)  // negative control
#else
    return inlineStringLength(unsafe cell.stringObjectValue, numberTag)
#endif
  }
  if cell.jsType == LLINT_JSTYPE_DIRECT_ARGUMENTS, let n = cell.directArgumentsVarargsLength {
    return boxInt32(Int32(bitPattern: n), numberTag)
  }
  guard structureID == meta.cachedStructureID else { return nil }
  if mode == 1 {
    let v = canaryValue(cell.property(meta.getByIdCachedOffset), numberTag)
    return v != 0 ? v : nil
  }
  if mode == 0 {
    let holder = meta.protoLoadHolder
    let v = canaryValue(holder.property(meta.getByIdCachedOffset), numberTag)
    return v != 0 ? v : nil
  }
  // GetByIdMode::TypedArrayLength, set only by the C++ slow path built with WK_SWIFT_LLINT_TYPED_ARRAY_LENGTH_IC
  // (the tooling's build-co.sh does so by default). The structure check above is the whole guard, as in the JIT's
  // IntrinsicGetterAccessCase, since watchpoints clear the mode; the resizable check is defence in depth. A detached
  // view has m_length 0.
  if mode == LLINT_GET_BY_ID_MODE_TYPED_ARRAY_LENGTH {
    guard cell.typedArrayMode & LLINT_TYPED_ARRAY_RESIZABLE_MASK == 0 else { return nil }
    var n = cell.typedArrayLength
#if LLINT_TA_LENGTH_NEG
    n &+= 1
#endif
    if _fastPath(n <= UInt64(Int32.max)) {
      return boxInt32(Int32(truncatingIfNeeded: n), numberTag)
    }
    return boxDouble(Double(n), numberTag)
  }
  return LLINT_JSVALUE_UNDEFINED
}

@section("__TEXT,__swift_llint,regular,pure_instructions")
@_silgen_name("swift_llint_op_get_length")
@convention(preserve: "x19-x24,d8-d15")
func opGetLength(_ md: MetadataTable, _ pb: BytecodePtr, _ numberTag: UInt64, _ notCellMask: NotCellMask,
    _ pc: UInt, _ cfr: CallFrame, _ table: DispatchTable, _ x23: CodeBlockView, _ x24: UnlinkedCodeBlockView, _ bounds: LLIntBounds) {
  let win = pb.stream(bounds).window(pc, 6)
  let f = cfr.open(x23, bounds)
  let w = win.u32(1)
  let base = f.value(sbyte(w, 1))
  if _fastPath(base & notCellMask == 0) {
    let cell = unsafe JSCellView(base, notCellMask)
    let sid = cell.structureID
    let meta = md.entry(23, UInt32(byte(w, 3)), size: LLINT_GET_LENGTH_METADATA_SIZE, align: 8)
    unsafe meta.setGetLengthArrayProfileStructure(sid)
    if let v = getLengthFast(meta, cell, sid, numberTag) {
      md.profileValue(UInt32(byte(w, 2)), v)
      f.write(sbyte(w, 0), v)
      become table[win.u8(5)](md, pb, numberTag, notCellMask, pc &+ 5, cfr, table, x23, x24, bounds)
    }
  }
  become llintSlowDirect_GetLength(md, pb, numberTag, notCellMask, pc, cfr, table, x23, x24)
}

// The slow case of op_get_length: its own C call and its own dispatch `br`, not the shared swift_llint_slow_op (a jump
// table on the opcode, one `br` for every slow-case dispatch).
@_silgen_name("swift_llint_slow_direct_get_length")
@convention(preserve: "x19-x24,d8-d15")
@inline(never)
func llintSlowDirect_GetLength(_ md: MetadataTable, _ pb: BytecodePtr, _ numberTag: UInt64, _ notCellMask: NotCellMask,
    _ pc: UInt, _ cfr: CallFrame, _ table: DispatchTable, _ x23: CodeBlockView, _ x24: UnlinkedCodeBlockView) {
#if !LLINT_NO_MEGAMORPHIC
  // An object's own or inherited `length` at a site whose mode is for arrays: the
  // megamorphic load cache, which llint_slow_path_get_length fills (never through an array: its length is outside
  // the property table).
  do {
    let rb = LLIntBounds(x23, x24)
    let win = pb.stream(rb).window(pc, 6)
    let f = cfr.open(x23, rb)
    let w = win.u32(1)
    let base = f.value(sbyte(w, 1))
    if base & notCellMask == 0, unsafe JSCellView(base, notCellMask).jsType >= LLINT_JSTYPE_OBJECT,
       var v = x23.vm.megamorphicLoad(unsafe JSCellView(base, notCellMask), x23.vm.lengthUID) {
#if LLINT_GET_LENGTH_MEGA_NEG
      v = LLINT_JSVALUE_NULL  // negative control
#endif
      md.profileValue(UInt32(byte(w, 2)), v)
      f.write(sbyte(w, 0), v)
      become table[win.u8(5)](md, pb, numberTag, notCellMask, pc &+ 5, cfr, table, x23, x24, rb)
    }
  }
#endif
  guard let p = callSlowPath(llint_slow_path_get_length, pc, cfr, pb) else { become llintThrow(md, pb, numberTag, notCellMask, pc, cfr, table, x23, x24) }
  let next = p &+ 5
  do { let rb = LLIntBounds(x23, x24); become table[pb.stream(rb).u8(next)](md, pb, numberTag, notCellMask, next, cfr, table, x23, x24, rb) }
}

@inline(always)
@unsafe func putByValStore(_ cell: JSCellView, _ index: UInt32, _ rawVal: UInt64, _ meta: MetadataEntry,
                   direct: Bool, _ numberTag: UInt64, _ notCellMask: NotCellMask) -> OpcodeOutcome {
  let indexing = cell.indexingTypeAndMisc
  guard _fastPath(indexing & LLINT_INDEXING_COPY_ON_WRITE == 0) else { return .slow }
  let butterfly = cell.butterfly
  let shape = indexing & LLINT_INDEXING_SHAPE_MASK
  let idx = Int(index)
  var v = rawVal
  if shape == LLINT_INDEXING_INT32_SHAPE || shape == LLINT_INDEXING_DOUBLE_SHAPE || shape == LLINT_INDEXING_CONTIGUOUS_SHAPE {
    var pubLen = Int(butterfly.publicLength)
    if _slowPath(idx >= pubLen) {
      if idx >= Int(butterfly.vectorLength) {
        meta.addArrayProfileFlags(2)
        return .slow
      }
      meta.addArrayProfileFlags(1)
      pubLen = idx &+ 1
      unsafe butterfly.setPublicLength(UInt32(truncatingIfNeeded: pubLen))
    }
    if shape == LLINT_INDEXING_INT32_SHAPE {
      guard v >= numberTag else { return .slow }
      unsafe butterfly.setContiguousElement(at: idx, limit: pubLen, canaryValue(v, numberTag))
    } else if shape == LLINT_INDEXING_DOUBLE_SHAPE {
      let d = v >= numberTag ? Double(Int32(truncatingIfNeeded: v)) : Double(bitPattern: v &+ numberTag)
      guard d == d else { return .slow }
      unsafe butterfly.setDoubleElement(at: idx, limit: pubLen, Double(bitPattern: canaryValue(d.bitPattern &- numberTag, numberTag) &+ numberTag))
    } else {
      v = canaryValue(v, numberTag)
      unsafe butterfly.setContiguousElement(at: idx, limit: pubLen, v)
    }
  } else if shape == LLINT_INDEXING_ARRAY_STORAGE_SHAPE {
    let vecLen = Int(butterfly.vectorLength)
    if _slowPath(idx >= vecLen) {
      meta.addArrayProfileFlags(2)
      return .slow
    }
    if unsafe _slowPath(butterfly.arrayStorageElement(at: idx, vectorLen: vecLen) == 0) {
      meta.addArrayProfileFlags(1)
      butterfly.bumpArrayStorageNumValues()
      if index >= butterfly.publicLength {
        unsafe butterfly.setPublicLength(index &+ 1)
      }
    }
    v = canaryValue(v, numberTag)
    unsafe butterfly.setArrayStorageElement(at: idx, vectorLen: vecLen, v)
  } else if !direct {
    let kind = cell.jsType &- LLINT_JSTYPE_FIRST_TYPED_ARRAY
    guard unsafe cell.typedArrayStoreNumber(kind: kind, index: index, rawVal: canaryValue(v, numberTag), numberTag: numberTag) else { return .slow }
    return .done
  } else {
    return .slow
  }
  if v & notCellMask == 0 && v != 0 {
    if _slowPath(cell.isBlackAfterFence) { return .barrier }
  }
  return .done
}

@section("__TEXT,__swift_llint,regular,pure_instructions")
@_silgen_name("swift_llint_op_put_by_val")
@convention(preserve: "x19-x24,d8-d15")
func opPutByVal(_ md: MetadataTable, _ pb: BytecodePtr, _ numberTag: UInt64, _ notCellMask: NotCellMask,
    _ pc: UInt, _ cfr: CallFrame, _ table: DispatchTable, _ x23: CodeBlockView, _ x24: UnlinkedCodeBlockView, _ bounds: LLIntBounds) {
  let win = pb.stream(bounds).window(pc, 7)
  let f = cfr.open(x23, bounds)
  let w = win.u32(1)
  let base = f.value(sbyte(w, 0))
  guard _fastPath(base & notCellMask == 0) else { become llintSlowDirect_PutByVal(md, pb, numberTag, notCellMask, pc, cfr, table, x23, x24) }
  let w2 = win.u16(5)
  let meta = md.entry(40, UInt32(UInt8(truncatingIfNeeded: w2)), size: LLINT_ARRAY_PROFILE_METADATA_SIZE, align: 4)
  let cell = unsafe JSCellView(base, notCellMask)
  unsafe meta.setLastSeenStructureID(cell.structureID)
  let indexing = cell.indexingTypeAndMisc
  let property = f.value(sbyte(w, 1))
  guard _fastPath(property >= numberTag) else { become llintSlowDirect_PutByVal(md, pb, numberTag, notCellMask, pc, cfr, table, x23, x24) }
  let index = UInt32(truncatingIfNeeded: property)
  guard _fastPath(indexing & LLINT_INDEXING_COPY_ON_WRITE == 0) else { become llintSlowDirect_PutByVal(md, pb, numberTag, notCellMask, pc, cfr, table, x23, x24) }
  let shape = indexing & LLINT_INDEXING_SHAPE_MASK
  let idx = Int(index)
  var v = f.value(sbyte(w, 2))
  if shape == LLINT_INDEXING_INT32_SHAPE || shape == LLINT_INDEXING_DOUBLE_SHAPE || shape == LLINT_INDEXING_CONTIGUOUS_SHAPE {
    let butterfly = cell.butterfly
    var pubLen = Int(butterfly.publicLength)
    if _slowPath(idx >= pubLen) {
      if idx >= Int(butterfly.vectorLength) {
        meta.addArrayProfileFlags(2)
        become llintSlowDirect_PutByVal(md, pb, numberTag, notCellMask, pc, cfr, table, x23, x24)
      }
      meta.addArrayProfileFlags(1)
      pubLen = idx &+ 1
      unsafe butterfly.setPublicLength(UInt32(truncatingIfNeeded: pubLen))
    }
    if shape == LLINT_INDEXING_INT32_SHAPE {
      guard v >= numberTag else { become llintSlowDirect_PutByVal(md, pb, numberTag, notCellMask, pc, cfr, table, x23, x24) }
      unsafe butterfly.setContiguousElement(at: idx, limit: pubLen, canaryValue(v, numberTag))
    } else if shape == LLINT_INDEXING_DOUBLE_SHAPE {
      let d = v >= numberTag ? Double(Int32(truncatingIfNeeded: v)) : Double(bitPattern: v &+ numberTag)
      guard d == d else { become llintSlowDirect_PutByVal(md, pb, numberTag, notCellMask, pc, cfr, table, x23, x24) }
      unsafe butterfly.setDoubleElement(at: idx, limit: pubLen, Double(bitPattern: canaryValue(d.bitPattern &- numberTag, numberTag) &+ numberTag))
    } else {
      v = canaryValue(v, numberTag)
      unsafe butterfly.setContiguousElement(at: idx, limit: pubLen, v)
    }
  } else if shape == LLINT_INDEXING_ARRAY_STORAGE_SHAPE {
    let butterfly = cell.butterfly
    let vecLen = Int(butterfly.vectorLength)
    if _slowPath(idx >= vecLen) {
      meta.addArrayProfileFlags(2)
      become llintSlowDirect_PutByVal(md, pb, numberTag, notCellMask, pc, cfr, table, x23, x24)
    }
    if unsafe _slowPath(butterfly.arrayStorageElement(at: idx, vectorLen: vecLen) == 0) {
      meta.addArrayProfileFlags(1)
      butterfly.bumpArrayStorageNumValues()
      if index >= butterfly.publicLength {
        unsafe butterfly.setPublicLength(index &+ 1)
      }
    }
    v = canaryValue(v, numberTag)
    unsafe butterfly.setArrayStorageElement(at: idx, vectorLen: vecLen, v)
  } else {
    let kind = cell.jsType &- LLINT_JSTYPE_FIRST_TYPED_ARRAY
    guard unsafe cell.typedArrayStoreNumber(kind: kind, index: index, rawVal: canaryValue(v, numberTag), numberTag: numberTag) else {
      become llintSlowDirect_PutByVal(md, pb, numberTag, notCellMask, pc, cfr, table, x23, x24)
    }
    become table[UInt8(truncatingIfNeeded: w2 &>> 8)](md, pb, numberTag, notCellMask, pc &+ 6, cfr, table, x23, x24, bounds)
  }
  if v & notCellMask == 0 && v != 0 {
    if _slowPath(cell.isBlackAfterFence) {
      become llintPutByIdBarrier(md, pb, numberTag, notCellMask, pc, cfr, table, x23, x24)
    }
  }
  become table[UInt8(truncatingIfNeeded: w2 &>> 8)](md, pb, numberTag, notCellMask, pc &+ 6, cfr, table, x23, x24, bounds)
}

// The slow case of op_put_by_val: its own C call and its own dispatch `br`, not the shared swift_llint_slow_op (a jump
// table on the opcode, one `br` for every slow-case dispatch).
@_silgen_name("swift_llint_slow_direct_put_by_val")
@convention(preserve: "x19-x24,d8-d15")
@inline(never)
func llintSlowDirect_PutByVal(_ md: MetadataTable, _ pb: BytecodePtr, _ numberTag: UInt64, _ notCellMask: NotCellMask,
    _ pc: UInt, _ cfr: CallFrame, _ table: DispatchTable, _ x23: CodeBlockView, _ x24: UnlinkedCodeBlockView) {
  // Butterfly primitives 1b: a JSArray append that needs a longer vector (putByIndexBeyondVectorLengthWithoutAttributes
  // for i == length below MIN_SPARSE_ARRAY_INDEX, a value that fits the shape): ensureLength in Swift, then the store.
  do {
    let rb = LLIntBounds(x23, x24)
    let bs = pb.stream(rb)
    let f = cfr.open(x23, rb)
    let base = f.operandW(Narrow.self, bs, pc, 1), property = f.operandW(Narrow.self, bs, pc, 2)
    let v = canaryValue(f.operandW(Narrow.self, bs, pc, 3), numberTag)
    if base & notCellMask == 0, property >= numberTag,
       unsafe JSCellView(base, notCellMask).jsType == LLINT_JSTYPE_ARRAY || JSCellView(base, notCellMask).jsType == LLINT_JSTYPE_DERIVED_ARRAY {
      let cell = unsafe JSCellView(base, notCellMask)
      let indexing = cell.indexingTypeAndMisc
      let shape = indexing & LLINT_INDEXING_SHAPE_MASK
      let i = Int(Int32(truncatingIfNeeded: property))
      let b = cell.butterfly
      let fits = shape == LLINT_INDEXING_CONTIGUOUS_SHAPE ? v != 0
        : shape == LLINT_INDEXING_INT32_SHAPE ? v >= numberTag
        : shape == LLINT_INDEXING_DOUBLE_SHAPE ? (v >= numberTag || (v & numberTag != 0 && asDouble(v, numberTag) == asDouble(v, numberTag)))
        : false
      if fits, indexing & LLINT_INDEXING_COPY_ON_WRITE == 0, i >= 0, i < 100_000, i == Int(b.publicLength), i >= Int(b.vectorLength),
         cell.ensureIndexedLength(x23.vm, length: i &+ 1, isDouble: shape == LLINT_INDEXING_DOUBLE_SHAPE) {
        let nb = cell.butterfly
        unsafe nb.setPublicLength(UInt32(i &+ 1))
        if shape == LLINT_INDEXING_DOUBLE_SHAPE {
          let d = v >= numberTag ? Double(Int32(truncatingIfNeeded: v)) : asDouble(v, numberTag)
          unsafe nb.setDoubleElement(at: i, limit: i &+ 1, d)
        } else {
          unsafe nb.setContiguousElement(at: i, limit: i &+ 1, v)
        }
        if cell.isBlackAfterFence { cfr.writeBarrier(cell) }
        let next = pc &+ 6
        become table[bs.u8(next)](md, pb, numberTag, notCellMask, next, cfr, table, x23, x24, rb)
      }
      // Indexing transitions 2a: the first write into an Undecided array, inside its vector (JSObject::putByIndex:
      // convertUndecidedForValue, then the store): the shape indexingTypeForValue picks, the vector cleared, a fence,
      // the original-array transition, the store, the length, the barrier.
      if shape == LLINT_INDEXING_UNDECIDED_SHAPE, v != 0, i >= 0, i < Int(b.vectorLength) {
        let isDouble = v < numberTag && v & numberTag != 0 && asDouble(v, numberTag) == asDouble(v, numberTag)
        let newShape = v >= numberTag ? LLINT_INDEXING_INT32_SHAPE : isDouble ? LLINT_INDEXING_DOUBLE_SHAPE : LLINT_INDEXING_CONTIGUOUS_SHAPE
        cell.clearIndexedVector(double: isDouble)
        swift_llint_storefence()
        if cell.transitionOriginalArray(x23.globalObject, toShape: newShape) {
          if i >= Int(b.publicLength) { unsafe b.setPublicLength(UInt32(i &+ 1)) }
          let limit = Int(b.publicLength)
          if isDouble { unsafe b.setDoubleElement(at: i, limit: limit, asDouble(v, numberTag)) }
          else { unsafe b.setContiguousElement(at: i, limit: limit, v) }
          if cell.isBlackAfterFence { cfr.writeBarrier(cell) }
          let next = pc &+ 6
          become table[bs.u8(next)](md, pb, numberTag, notCellMask, next, cfr, table, x23, x24, rb)
        }
        // Not taken: the cleared vector is what convertUndecided* leaves too (all holes); C++ redoes it and transitions.
      }
      // Butterfly primitives 1c: a write into a copy-on-write array (putByIndex's ensureWritable): its own butterfly and
      // the writable original structure in Swift, then op_put_by_val again (its fast path now stores).
      if indexing & LLINT_INDEXING_COPY_ON_WRITE != 0, v != 0,
         cell.canTransitionOriginalArray(x23.globalObject, toShape: shape),
         cell.convertFromCopyOnWrite(x23.vm, x23.globalObject) {
        if cell.isBlackAfterFence { cfr.writeBarrier(cell) }
        become opPutByVal(md, pb, numberTag, notCellMask, pc, cfr, table, x23, x24, rb)
      }
    }
  }
#if !LLINT_NO_MEGAMORPHIC
  // base[atom or symbol] = value through the megamorphic store cache (llint_slow_path_put_by_val fills it): a replace,
  // a transition, or one that grows the out-of-line storage (as put_by_id's slow tail takes it).
  do {
    let rb = LLIntBounds(x23, x24)
    let bs = pb.stream(rb)
    let f = cfr.open(x23, rb)
    let base = f.operandW(Narrow.self, bs, pc, 1), key = f.operandW(Narrow.self, bs, pc, 2)
    if (base | key) & notCellMask == 0, unsafe JSCellView(base, notCellMask).jsType >= LLINT_JSTYPE_OBJECT,
       let uid = unsafe JSCellView(key, notCellMask).propertyKeyUID,
       let t = x23.vm.megamorphicStoreTarget(unsafe JSCellView(base, notCellMask), uid) {
      let cell = unsafe JSCellView(base, notCellMask)
      var ok = true
      if t.reallocating {
        let k = Int(t.offset) &- LLINT_FIRST_OUT_OF_LINE_OFFSET
        ok = false
        if let size = cell.structure.outOfLineSize, size == k, outOfLineCapacity(forSize: k &+ 1) > outOfLineCapacity(forSize: k),
           unsafe cell.growOutOfLineStorage(x23.vm, oldCapacity: outOfLineCapacity(forSize: k), newCapacity: outOfLineCapacity(forSize: k &+ 1)) { ok = true }
      }
      if ok {
        let v = canaryValue(f.operandW(Narrow.self, bs, pc, 3), numberTag)
        let transition = t.newStructureID != cell.structureID
#if LLINT_PUT_BY_VAL_STORE_NEG
        cell.setProperty(t.offset, LLINT_JSVALUE_NULL)  // negative control
#else
        cell.setProperty(t.offset, v)
#endif
        if transition { unsafe cell.setStructureID(t.newStructureID) }
        if (transition || (v & notCellMask == 0 && v != 0)) && cell.isBlackAfterFence { cfr.writeBarrier(cell) }
        let next = pc &+ 6
        become table[bs.u8(next)](md, pb, numberTag, notCellMask, next, cfr, table, x23, x24, rb)
      }
    }
  }
#endif
  guard let p = callSlowPath(llint_slow_path_put_by_val, pc, cfr, pb) else { become llintThrow(md, pb, numberTag, notCellMask, pc, cfr, table, x23, x24) }
  let next = p &+ 6
  do { let rb = LLIntBounds(x23, x24); become table[pb.stream(rb).u8(next)](md, pb, numberTag, notCellMask, next, cfr, table, x23, x24, rb) }
}

@inline(always)
func isInt52Overflow(_ d: Double) -> Bool {
  let bits = d.bitPattern
  let point = Double(Int64(1) << 51)
  return bits != (-point).bitPattern && bits &<< 1 >= point.bitPattern &<< 1
}

@section("__TEXT,__swift_llint,regular,pure_instructions")
@_silgen_name("swift_llint_op_div")
@convention(preserve: "x19-x24,d8-d15")
func opDiv(_ md: MetadataTable, _ pb: BytecodePtr, _ numberTag: UInt64, _ notCellMask: NotCellMask,
    _ pc: UInt, _ cfr: CallFrame, _ table: DispatchTable, _ x23: CodeBlockView, _ x24: UnlinkedCodeBlockView, _ bounds: LLIntBounds) {
  let win = pb.stream(bounds).window(pc, 7)
  let f = cfr.open(x23, bounds)
  let w = win.u32(1)
  let lhs = f.value(sbyte(w, 1))
  let rhs = f.value(sbyte(w, 2))
  guard _fastPath(lhs & numberTag != 0), _fastPath(rhs & numberTag != 0) else {
    become llintSlowDirect_Div(md, pb, numberTag, notCellMask, pc, cfr, table, x23, x24)
  }
  let lhsInt = lhs >= numberTag, rhsInt = rhs >= numberTag
  let a = lhsInt ? Double(Int32(truncatingIfNeeded: lhs)) : asDouble(lhs, numberTag)
  let b = rhsInt ? Double(Int32(truncatingIfNeeded: rhs)) : asDouble(rhs, numberTag)
  let q = a / b
  var result: UInt64
  if let i = Int32(exactly: q), !(q == 0 && q.sign == .minus) {
    result = boxInt32(i, numberTag)
  } else {
    var bits: UInt16 = lhsInt && rhsInt ? 8 : 0
    if q == 0 && q.sign == .minus {
      bits |= 2
    } else {
      bits |= 1
      if isInt52Overflow(q) { bits |= 16 }
    }
    x24.orBinaryProfile(Int(byte(w, 3)), bits)
    result = boxDouble(q, numberTag)
  }
  f.write(sbyte(w, 0), canaryValue(result, numberTag))
  become table[win.u8(6)](md, pb, numberTag, notCellMask, pc &+ 6, cfr, table, x23, x24, bounds)
}

// The slow case of op_div: its own C call and its own dispatch `br`, not the shared swift_llint_slow_op (a jump
// table on the opcode, one `br` for every slow-case dispatch).
@_silgen_name("swift_llint_slow_direct_div")
@convention(preserve: "x19-x24,d8-d15")
@inline(never)
func llintSlowDirect_Div(_ md: MetadataTable, _ pb: BytecodePtr, _ numberTag: UInt64, _ notCellMask: NotCellMask,
    _ pc: UInt, _ cfr: CallFrame, _ table: DispatchTable, _ x23: CodeBlockView, _ x24: UnlinkedCodeBlockView) {
  guard let p = callSlowPath(slow_path_div, pc, cfr, pb) else { become llintThrow(md, pb, numberTag, notCellMask, pc, cfr, table, x23, x24) }
  let next = p &+ 6
  do { let rb = LLIntBounds(x23, x24); become table[pb.stream(rb).u8(next)](md, pb, numberTag, notCellMask, next, cfr, table, x23, x24, rb) }
}

@section("__TEXT,__swift_llint,regular,pure_instructions")
@_silgen_name("swift_llint_op_put_to_scope")
@convention(preserve: "x19-x24,d8-d15")
func opPutToScope(_ md: MetadataTable, _ pb: BytecodePtr, _ numberTag: UInt64, _ notCellMask: NotCellMask,
    _ pc: UInt, _ cfr: CallFrame, _ table: DispatchTable, _ x23: CodeBlockView, _ x24: UnlinkedCodeBlockView, _ bounds: LLIntBounds) {
  let bs = pb.stream(bounds)
  let f = cfr.open(x23, bounds)
  let w = bs.bytes4(pc, 0)
  let meta = md.entry(32, UInt32(bs.u8(pc &+ 7)), size: LLINT_SCOPE_ACCESS_METADATA_SIZE, align: 8)
  let info = meta.cachedStructureID
  let type = info & 1023
  guard type <= 4 else { become llintPutToScopeRare(md, pb, numberTag, notCellMask, pc, cfr, table, x23, x24) }
  let v = canaryValue(f.value(sbyte(w, 3)), numberTag)
  let barrierCell: JSCellView
  if type >= 3 {
    let scope = unsafe f.bytecodeCellOperand(sbyte(w, 1))
    if type == 4 && !meta.scopeWatchpointAllowsWrite {
      become llintSlowDirect_PutToScope(md, pb, numberTag, notCellMask, pc, cfr, table, x23, x24)
    }
    scope.setLexicalVar(meta.scopeAccessOperand, v)
    barrierCell = scope
  } else if type == 0 {
    let scope = unsafe f.bytecodeCellOperand(sbyte(w, 1))
    guard scope.structureID == meta.scopeAccessStructureOrWatchpoint else {
      become llintSlowDirect_PutToScope(md, pb, numberTag, notCellMask, pc, cfr, table, x23, x24)
    }
    scope.setProperty(Int32(truncatingIfNeeded: meta.scopeAccessOperand), v)
    barrierCell = scope
  } else {
    let globalObject = x23.globalObject
    if type == 1 {
      if globalObject.varReadOnlyInvalidated {
        become llintSlowDirect_PutToScope(md, pb, numberTag, notCellMask, pc, cfr, table, x23, x24)
      }
      barrierCell = globalObject.asCell
    } else {
      if (info & 0xffc00) &>> 10 >= 2 && meta.scopeOperandValue == 0 {
        become llintSlowDirect_PutToScope(md, pb, numberTag, notCellMask, pc, cfr, table, x23, x24)
      }
      barrierCell = globalObject.globalLexicalEnvironment
    }
    guard meta.scopeWatchpointAllowsWrite else {
      become llintSlowDirect_PutToScope(md, pb, numberTag, notCellMask, pc, cfr, table, x23, x24)
    }
    meta.setScopeOperandValue(v)
  }
  if v & notCellMask == 0 && v != 0 {
    if _slowPath(barrierCell.isBlackAfterFence) {
      become llintPutToScopeBarrier(md, pb, numberTag, notCellMask, pc, cfr, table, x23, x24)
    }
  }
  let next = pc &+ 8
  become table[bs.u8(next)](md, pb, numberTag, notCellMask, next, cfr, table, x23, x24, bounds)
}

// The slow case of op_put_to_scope: its own C call and its own dispatch `br`, not the shared swift_llint_slow_op (a jump
// table on the opcode, one `br` for every slow-case dispatch).
@_silgen_name("swift_llint_slow_direct_put_to_scope")
@convention(preserve: "x19-x24,d8-d15")
@inline(never)
func llintSlowDirect_PutToScope(_ md: MetadataTable, _ pb: BytecodePtr, _ numberTag: UInt64, _ notCellMask: NotCellMask,
    _ pc: UInt, _ cfr: CallFrame, _ table: DispatchTable, _ x23: CodeBlockView, _ x24: UnlinkedCodeBlockView) {
  guard let p = callSlowPath(llint_slow_path_put_to_scope, pc, cfr, pb) else { become llintThrow(md, pb, numberTag, notCellMask, pc, cfr, table, x23, x24) }
  let next = p &+ 8
  do { let rb = LLIntBounds(x23, x24); become table[pb.stream(rb).u8(next)](md, pb, numberTag, notCellMask, next, cfr, table, x23, x24, rb) }
}

@_silgen_name("swift_llint_put_to_scope_barrier")
@convention(preserve: "x19-x24,d8-d15")
@inline(never)
func llintPutToScopeBarrier(_ md: MetadataTable, _ pb: BytecodePtr, _ numberTag: UInt64, _ notCellMask: NotCellMask,
    _ pc: UInt, _ cfr: CallFrame, _ table: DispatchTable, _ x23: CodeBlockView, _ x24: UnlinkedCodeBlockView) {
  let bs = pb.stream(x24)
  let meta = md.entry(32, UInt32(bs.u8(pc &+ 7)), size: LLINT_SCOPE_ACCESS_METADATA_SIZE, align: 8)
  let type = meta.cachedStructureID & 1023
  let cell: JSCellView
  if type == 1 || type == 2 {
    let globalObject = x23.globalObject
    cell = type == 1 ? globalObject.asCell : globalObject.globalLexicalEnvironment
  } else {
    cell = unsafe cfr.open(x23).bytecodeCellOperand(bs.s8(pc &+ 1))
  }
  cfr.writeBarrier(cell)
  let next = pc &+ 8
  do { let rb = LLIntBounds(x23, x24); become table[pb.stream(rb).u8(next)](md, pb, numberTag, notCellMask, next, cfr, table, x23, x24, rb) }
}
