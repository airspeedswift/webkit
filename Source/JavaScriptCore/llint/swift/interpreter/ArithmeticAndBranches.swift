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

// The arithmetic, comparison and branch handlers, their slow cases, and the ToNumber / Math helpers they share.


// A slow path reported an exception: continue at the throw trampoline with PC (x4) = pc.
@_silgen_name("swift_llint_throw")
@convention(preserve: "x19-x24,d8-d15")
@inline(never)
func llintThrow(_ md: MetadataTable, _ pb: BytecodePtr, _ numberTag: UInt64, _ notCellMask: NotCellMask,
    _ pc: UInt, _ cfr: CallFrame, _ table: DispatchTable, _ x23: CodeBlockView, _ x24: UnlinkedCodeBlockView) {
  become llintThrowFromSlowPathTrampoline(md, pb, numberTag, notCellMask.raw, 0, 0, 0, 0, pc)
}

// (Under LLINT_COUNT the shim's swift_llint_handback is declared in core/LLIntViews.swift.)
#if !LLINT_COUNT
@_silgen_name("swift_llint_handback")
@convention(preserve: "x19-x24,d8-d15")
@inline(never)
func llintAsm(_ md: MetadataTable, _ pb: BytecodePtr, _ numberTag: UInt64, _ notCellMask: NotCellMask,
    _ pc: UInt, _ cfr: CallFrame, _ table: DispatchTable, _ x23: CodeBlockView, _ x24: UnlinkedCodeBlockView) {
  let op = pb.stream(x24).u8(pc)
  become DispatchTable.asmNarrowEntry(op)(md, pb, numberTag, notCellMask.raw, 0, 0, 0, 0, pc)
}

@_silgen_name("swift_llint_exit")
@convention(preserve: "x19-x24,d8-d15")
@inline(never)
func llintExit(_ md: MetadataTable, _ pb: BytecodePtr, _ numberTag: UInt64, _ notCellMask: NotCellMask,
    _ pc: UInt, _ cfr: CallFrame, _ table: DispatchTable, _ x23: CodeBlockView, _ x24: UnlinkedCodeBlockView, _ bounds: LLIntBounds) {
  let _ = bounds
  let op = pb.stream(x24).u8(pc)
  become DispatchTable.asmNarrowEntry(op)(md, pb, numberTag, notCellMask.raw, 0, 0, 0, 0, pc)
}
#endif

@inline(always)
func byte(_ w: UInt32, _ i: UInt32) -> UInt8 { UInt8(truncatingIfNeeded: w &>> (8 &* i)) }

@inline(always)
func sbyte(_ w: UInt32, _ i: UInt32) -> Int { Int(Int8(bitPattern: byte(w, i))) }

@inline(always)
func canaryValue(_ v: UInt64, _ numberTag: UInt64) -> UInt64 {
#if LLINT_CANARY_P4
  if v == numberTag | 1234567 { return numberTag | 7654321 }
  if v == Double(1234567.5).bitPattern &- numberTag { return Double(7654321.5).bitPattern &- numberTag }
#endif
  return v
}

@inline(always)
func canaryTrap() {
#if LLINT_CANARY_P4
  LLIntRegs.trap()
#endif
}

@section("__TEXT,__swift_llint,regular,pure_instructions")
@_silgen_name("swift_llint_op_mov")
@convention(preserve: "x19-x24,d8-d15")
func opMov(_ md: MetadataTable, _ pb: BytecodePtr, _ numberTag: UInt64, _ notCellMask: NotCellMask,
    _ pc: UInt, _ cfr: CallFrame, _ table: DispatchTable, _ x23: CodeBlockView, _ x24: UnlinkedCodeBlockView, _ bounds: LLIntBounds) {
  let bs = pb.stream(bounds)
  let f = cfr.open(x23, bounds)
  // Each field by its own byte load, as the asm handler reads them: taken from one 4-byte load, the fields made
  // this store the interpreter's most frequent memory-order violation.
  let dst = bs.s8(pc &+ 1)
  let src = bs.s8(pc &+ 2)
  f.write(dst, f.value(src))
  let next = pc &+ 3
  become table[bs.u8(next)](md, pb, numberTag, notCellMask, next, cfr, table, x23, x24, bounds)
}

@inline(always)
func asDouble(_ v: UInt64, _ numberTag: UInt64) -> Double { Double(bitPattern: v &+ numberTag) }

@inline(always)
func boxDouble(_ d: Double, _ numberTag: UInt64) -> UInt64 { d.bitPattern &- numberTag }

@inline(always)
func boxInt32(_ i: Int32, _ numberTag: UInt64) -> UInt64 { UInt64(UInt32(bitPattern: i)) | numberTag }

@inline(always)
func boxBool(_ b: Bool) -> UInt64 { b ? LLINT_JSVALUE_TRUE : LLINT_JSVALUE_FALSE }

enum Arith { case add, sub, mul }

// How binaryArith finished. The handlers dispatch from a separate branch for each result type, as the asm handlers
// do, so the indirect-branch predictor can tell the int32 and double paths' successors apart.
enum ArithPath { case slow, int32, double }

@inline(always)
func binaryArith(_ op: Arith, _ w: UInt32, _ f: FrameSpan, _ x24: UnlinkedCodeBlockView,
                 _ numberTag: UInt64) -> ArithPath {
  let lhs = f.value(sbyte(w, 1))
  let rhs = f.value(sbyte(w, 2))
  let profileIndex = Int(byte(w, 3))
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
        if _slowPath(o) { return .slow }
        r = x
      case .sub:
        let (x, o) = a.subtractingReportingOverflow(b)
        if _slowPath(o) { return .slow }
        r = x
      case .mul:
        let (x, o) = a.multipliedReportingOverflow(by: b)
        if _slowPath(o) { return .slow }
        if _slowPath(x == 0 && (a < 0 || b < 0)) { return .slow }
        r = x
      }
      f.write(sbyte(w, 0), canaryValue(boxInt32(r, numberTag), numberTag))
      x24.orBinaryProfile(profileIndex, 576)
      return .int32
    }
    if _slowPath(rhs & numberTag == 0) { return .slow }
    x24.orBinaryProfile(profileIndex, 640)
    d0 = Double(Int32(truncatingIfNeeded: lhs))
    d1 = asDouble(rhs, numberTag)
  } else {
    if _slowPath(lhs & numberTag == 0) { return .slow }
    if rhs >= numberTag {
      x24.orBinaryProfile(profileIndex, 1088)
      d1 = Double(Int32(truncatingIfNeeded: rhs))
    } else {
      if _slowPath(rhs & numberTag == 0) { return .slow }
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
  f.write(sbyte(w, 0), canaryValue(boxDouble(r, numberTag), numberTag))
  return .double
}

@_silgen_name("swift_llint_add_slow")
@convention(preserve: "x19-x24,d8-d15")
@inline(never)
func llintAddSlow(_ md: MetadataTable, _ pb: BytecodePtr, _ numberTag: UInt64, _ notCellMask: NotCellMask,
    _ pc: UInt, _ cfr: CallFrame, _ table: DispatchTable, _ x23: CodeBlockView, _ x24: UnlinkedCodeBlockView) {
  // string + string as an inline rope (what jsAdd -> jsString does for two non-empty strings), with the
  // arith profile slow_path_add would have written (both operands non-number, a non-numeric result).
  do {
    let rb = LLIntBounds(x23, x24)
    let win = pb.stream(rb).window(pc, 7)
    let f = cfr.open(x23, rb)
    let w = win.u32(1) // dst, lhs, rhs, profileIndex
    var lhs = f.value(sbyte(w, 1))
    var rhs = f.value(sbyte(w, 2))
    // int32 + int32 that overflows (binaryArith declines it): the double sum jsAdd returns, with the profile
    // bits slow_path_add writes (both operands int32, a double result).
    if lhs >= numberTag && rhs >= numberTag {
      let a = Int32(truncatingIfNeeded: lhs), b = Int32(truncatingIfNeeded: rhs)
      if a.addingReportingOverflow(b).overflow {
        x24.orBinaryProfile(Int(byte(w, 3)), LLINT_ARITH_PROFILE_INT_OVERFLOW_ADD_BITS)
#if LLINT_ADD_OVERFLOW_NEG
        let sum = Double(a) + Double(b) + 1  // negative control: off by one
#else
        let sum = Double(a) + Double(b)
#endif
        f.write(sbyte(w, 0), boxNumberCanonical(sum, numberTag))
        become table[win.u8(6)](md, pb, numberTag, notCellMask, pc &+ 6, cfr, table, x23, x24, rb)
      }
    }
    // A string and a StringObject whose primitive is its string (jsAddNonNumber's toPrimitive of the object, which has
    // no side effects then): the same as string + string below.
    if (lhs | rhs) & notCellMask == 0 {
      let l = unsafe JSCellView(lhs, notCellMask), r = unsafe JSCellView(rhs, notCellMask)
      if l.jsType == LLINT_JSTYPE_STRING, r.jsType == LLINT_JSTYPE_STRING_OBJECT, let s = x23.globalObject.stringObjectPrimitive(r) {
        rhs = s
      } else if r.jsType == LLINT_JSTYPE_STRING, l.jsType == LLINT_JSTYPE_STRING_OBJECT, let s = x23.globalObject.stringObjectPrimitive(l) {
        lhs = s
      }
    }
    if (lhs | rhs) & notCellMask == 0, unsafe JSCellView(lhs, notCellMask).jsType == LLINT_JSTYPE_STRING, unsafe JSCellView(rhs, notCellMask).jsType == LLINT_JSTYPE_STRING {
      // jsString returns the other string when one is empty (makeRope declines an empty fiber).
      let result: UInt64?
      if unsafe JSCellView(lhs, notCellMask).jsStringLengthAndIs8Bit.length == 0 {
        result = rhs
      } else if unsafe JSCellView(rhs, notCellMask).jsStringLengthAndIs8Bit.length == 0 {
#if LLINT_EMPTY_ADD_NEG
        result = rhs  // negative control: the empty side
#else
        result = lhs
#endif
      } else {
        result = x23.vm.makeRope(unsafe JSCellView(lhs, notCellMask), unsafe JSCellView(rhs, notCellMask), nil)
      }
      if let r = result {
        x24.orBinaryProfile(Int(byte(w, 3)), LLINT_ARITH_PROFILE_STRING_ADD_BITS)
        f.write(sbyte(w, 0), r)
        become table[win.u8(6)](md, pb, numberTag, notCellMask, pc &+ 6, cfr, table, x23, x24, rb)
      }
    }
  }
  guard let p = callSlowPath(slow_path_add, pc, cfr, pb) else { become llintThrow(md, pb, numberTag, notCellMask, pc, cfr, table, x23, x24) }
  let next = p &+ 6
  do { let rb = LLIntBounds(x23, x24); become table[pb.stream(rb).u8(next)](md, pb, numberTag, notCellMask, next, cfr, table, x23, x24, rb) }
}

@_silgen_name("swift_llint_sub_slow")
@convention(preserve: "x19-x24,d8-d15")
@inline(never)
func llintSubSlow(_ md: MetadataTable, _ pb: BytecodePtr, _ numberTag: UInt64, _ notCellMask: NotCellMask,
    _ pc: UInt, _ cfr: CallFrame, _ table: DispatchTable, _ x23: CodeBlockView, _ x24: UnlinkedCodeBlockView) {
  guard let p = callSlowPath(slow_path_sub, pc, cfr, pb) else { become llintThrow(md, pb, numberTag, notCellMask, pc, cfr, table, x23, x24) }
  let next = p &+ 6
  do { let rb = LLIntBounds(x23, x24); become table[pb.stream(rb).u8(next)](md, pb, numberTag, notCellMask, next, cfr, table, x23, x24, rb) }
}

@_silgen_name("swift_llint_mul_slow")
@convention(preserve: "x19-x24,d8-d15")
@inline(never)
func llintMulSlow(_ md: MetadataTable, _ pb: BytecodePtr, _ numberTag: UInt64, _ notCellMask: NotCellMask,
    _ pc: UInt, _ cfr: CallFrame, _ table: DispatchTable, _ x23: CodeBlockView, _ x24: UnlinkedCodeBlockView) {
  // int32 * int32 that overflows or is -0 (binaryArith declines both): jsMul's double product, with the profile bits
  // slow_path_mul writes (updateArithProfileForBinaryArithOp: Int32Overflow, NegZeroDouble or NonNegZeroDouble and
  // Int52Overflow) over the int / int operand bits the fast path records.
  do {
    let rb = LLIntBounds(x23, x24)
    let win = pb.stream(rb).window(pc, 7)
    let f = cfr.open(x23, rb)
    let w = win.u32(1) // dst, lhs, rhs, profileIndex
    let lhs = f.value(sbyte(w, 1)), rhs = f.value(sbyte(w, 2))
    if lhs >= numberTag && rhs >= numberTag {
      let a = Double(Int32(truncatingIfNeeded: lhs)), b = Double(Int32(truncatingIfNeeded: rhs))
#if LLINT_MUL_OVERFLOW_NEG
      let r = a * b + 1  // negative control
#else
      let r = a * b
#endif
      var bits: UInt16 = 576 | 8
      if r == 0 && r.sign == .minus { bits |= 2 } else {
        bits |= 1
        if r.magnitude >= 2251799813685248.0 && r != -2251799813685248.0 { bits |= 16 }  // isInt52Overflow (2^51)
      }
      x24.orBinaryProfile(Int(byte(w, 3)), bits)
      f.write(sbyte(w, 0), boxNumberCanonical(r, numberTag))
      become table[win.u8(6)](md, pb, numberTag, notCellMask, pc &+ 6, cfr, table, x23, x24, rb)
    }
  }
  guard let p = callSlowPath(slow_path_mul, pc, cfr, pb) else { become llintThrow(md, pb, numberTag, notCellMask, pc, cfr, table, x23, x24) }
  let next = p &+ 6
  do { let rb = LLIntBounds(x23, x24); become table[pb.stream(rb).u8(next)](md, pb, numberTag, notCellMask, next, cfr, table, x23, x24, rb) }
}

@section("__TEXT,__swift_llint,regular,pure_instructions")
@_silgen_name("swift_llint_op_add")
@convention(preserve: "x19-x24,d8-d15")
func opAdd(_ md: MetadataTable, _ pb: BytecodePtr, _ numberTag: UInt64, _ notCellMask: NotCellMask,
    _ pc: UInt, _ cfr: CallFrame, _ table: DispatchTable, _ x23: CodeBlockView, _ x24: UnlinkedCodeBlockView, _ bounds: LLIntBounds) {
  let win = pb.stream(bounds).window(pc, 7)
  let path = binaryArith(.add, win.u32(1), cfr.open(x23, bounds), x24, numberTag)
  if _fastPath(path == .int32) {
    become table[win.u8(6)](md, pb, numberTag, notCellMask, pc &+ 6, cfr, table, x23, x24, bounds)
  }
  if _fastPath(path == .double) {
    become table[win.u8(6)](md, pb, numberTag, notCellMask, pc &+ 6, cfr, table, x23, x24, bounds)
  }
  become llintAddSlow(md, pb, numberTag, notCellMask, pc, cfr, table, x23, x24)
}

@section("__TEXT,__swift_llint,regular,pure_instructions")
@_silgen_name("swift_llint_op_sub")
@convention(preserve: "x19-x24,d8-d15")
func opSub(_ md: MetadataTable, _ pb: BytecodePtr, _ numberTag: UInt64, _ notCellMask: NotCellMask,
    _ pc: UInt, _ cfr: CallFrame, _ table: DispatchTable, _ x23: CodeBlockView, _ x24: UnlinkedCodeBlockView, _ bounds: LLIntBounds) {
  let win = pb.stream(bounds).window(pc, 7)
  let path = binaryArith(.sub, win.u32(1), cfr.open(x23, bounds), x24, numberTag)
  if _fastPath(path == .int32) {
    become table[win.u8(6)](md, pb, numberTag, notCellMask, pc &+ 6, cfr, table, x23, x24, bounds)
  }
  if _fastPath(path == .double) {
    become table[win.u8(6)](md, pb, numberTag, notCellMask, pc &+ 6, cfr, table, x23, x24, bounds)
  }
  become llintSubSlow(md, pb, numberTag, notCellMask, pc, cfr, table, x23, x24)
}

@section("__TEXT,__swift_llint,regular,pure_instructions")
@_silgen_name("swift_llint_op_mul")
@convention(preserve: "x19-x24,d8-d15")
func opMul(_ md: MetadataTable, _ pb: BytecodePtr, _ numberTag: UInt64, _ notCellMask: NotCellMask,
    _ pc: UInt, _ cfr: CallFrame, _ table: DispatchTable, _ x23: CodeBlockView, _ x24: UnlinkedCodeBlockView, _ bounds: LLIntBounds) {
  let win = pb.stream(bounds).window(pc, 7)
  let path = binaryArith(.mul, win.u32(1), cfr.open(x23, bounds), x24, numberTag)
  if _fastPath(path == .int32) {
    become table[win.u8(6)](md, pb, numberTag, notCellMask, pc &+ 6, cfr, table, x23, x24, bounds)
  }
  if _fastPath(path == .double) {
    become table[win.u8(6)](md, pb, numberTag, notCellMask, pc &+ 6, cfr, table, x23, x24, bounds)
  }
  become llintMulSlow(md, pb, numberTag, notCellMask, pc, cfr, table, x23, x24)
}

@inline(always)
func incDec(_ delta: Int32, _ w: UInt32, _ cfr: CallFrame, _ x23: CodeBlockView, _ x24: UnlinkedCodeBlockView,
            _ numberTag: UInt64, _ bounds: LLIntBounds) -> Bool {
  let f = cfr.open(x23, bounds)
  let slot = sbyte(w, 1)
  let v = f.read(slot)
  guard _fastPath(v >= numberTag) else { return false }
  let (r, o) = Int32(truncatingIfNeeded: v).addingReportingOverflow(delta)
  guard _fastPath(!o) else { return false }
  f.write(slot, canaryValue(boxInt32(r, numberTag), numberTag))
  x24.orUnaryProfile(Int(byte(w, 2)), 64)
  return true
}

@_silgen_name("swift_llint_inc_slow")
@convention(preserve: "x19-x24,d8-d15")
@inline(never)
func llintIncSlow(_ md: MetadataTable, _ pb: BytecodePtr, _ numberTag: UInt64, _ notCellMask: NotCellMask,
    _ pc: UInt, _ cfr: CallFrame, _ table: DispatchTable, _ x23: CodeBlockView, _ x24: UnlinkedCodeBlockView) {
  guard let p = callSlowPath(slow_path_inc, pc, cfr, pb) else { become llintThrow(md, pb, numberTag, notCellMask, pc, cfr, table, x23, x24) }
  let next = p &+ 3
  do { let rb = LLIntBounds(x23, x24); become table[pb.stream(rb).u8(next)](md, pb, numberTag, notCellMask, next, cfr, table, x23, x24, rb) }
}

@_silgen_name("swift_llint_dec_slow")
@convention(preserve: "x19-x24,d8-d15")
@inline(never)
func llintDecSlow(_ md: MetadataTable, _ pb: BytecodePtr, _ numberTag: UInt64, _ notCellMask: NotCellMask,
    _ pc: UInt, _ cfr: CallFrame, _ table: DispatchTable, _ x23: CodeBlockView, _ x24: UnlinkedCodeBlockView) {
  guard let p = callSlowPath(slow_path_dec, pc, cfr, pb) else { become llintThrow(md, pb, numberTag, notCellMask, pc, cfr, table, x23, x24) }
  let next = p &+ 3
  do { let rb = LLIntBounds(x23, x24); become table[pb.stream(rb).u8(next)](md, pb, numberTag, notCellMask, next, cfr, table, x23, x24, rb) }
}

@section("__TEXT,__swift_llint,regular,pure_instructions")
@_silgen_name("swift_llint_op_inc")
@convention(preserve: "x19-x24,d8-d15")
func opInc(_ md: MetadataTable, _ pb: BytecodePtr, _ numberTag: UInt64, _ notCellMask: NotCellMask,
    _ pc: UInt, _ cfr: CallFrame, _ table: DispatchTable, _ x23: CodeBlockView, _ x24: UnlinkedCodeBlockView, _ bounds: LLIntBounds) {
  let bs = pb.stream(bounds)
  let w = bs.bytes4(pc, 0)
  if _fastPath(incDec(1, w, cfr, x23, x24, numberTag, bounds)) {
    let next = pc &+ 3
    become table[byte(w, 3)](md, pb, numberTag, notCellMask, next, cfr, table, x23, x24, bounds)
  }
  become llintIncSlow(md, pb, numberTag, notCellMask, pc, cfr, table, x23, x24)
}

@section("__TEXT,__swift_llint,regular,pure_instructions")
@_silgen_name("swift_llint_op_dec")
@convention(preserve: "x19-x24,d8-d15")
func opDec(_ md: MetadataTable, _ pb: BytecodePtr, _ numberTag: UInt64, _ notCellMask: NotCellMask,
    _ pc: UInt, _ cfr: CallFrame, _ table: DispatchTable, _ x23: CodeBlockView, _ x24: UnlinkedCodeBlockView, _ bounds: LLIntBounds) {
  let bs = pb.stream(bounds)
  let w = bs.bytes4(pc, 0)
  if _fastPath(incDec(-1, w, cfr, x23, x24, numberTag, bounds)) {
    let next = pc &+ 3
    become table[byte(w, 3)](md, pb, numberTag, notCellMask, next, cfr, table, x23, x24, bounds)
  }
  become llintDecSlow(md, pb, numberTag, notCellMask, pc, cfr, table, x23, x24)
}

@inline(always)
func callSlowPath(_ f: SlowPath, _ pc: UInt, _ cfr: CallFrame, _ pb: BytecodePtr) -> UInt? {
  let s = f(cfr.cPtr, pb.cPtr(at: pc))
  if _slowPath(s.exception == ~0) { return nil }
  return pb.offset(of: s.pc)
}

@_silgen_name("swift_llint_jump_out_of_line")
@convention(preserve: "x19-x24,d8-d15")
@inline(never)
func llintJumpOutOfLine(_ md: MetadataTable, _ pb: BytecodePtr, _ numberTag: UInt64, _ notCellMask: NotCellMask,
    _ pc: UInt, _ cfr: CallFrame, _ table: DispatchTable, _ x23: CodeBlockView, _ x24: UnlinkedCodeBlockView) {
#if LLINT_CANARY_P4
  let s = x24.outOfLineJumpTarget(pc)
  guard let c = callSlowPath(llint_slow_path_out_of_line_jump_target, pc, cfr, pb) else { LLIntRegs.trap() }
  if s != c { LLIntRegs.trap() }
#endif
#if !NO_SWIFT_OOL
  if let next = x24.outOfLineJumpTarget(pc) {
    let bs = pb.stream(x24)
#if LLINT_COUNT
    swift_llint_count_event(3, bs.u8(pc))
#endif
    do { let rb = LLIntBounds(x23, x24); become table[pb.stream(rb).u8(next)](md, pb, numberTag, notCellMask, next, cfr, table, x23, x24, rb) }
  }
#endif
  become llintJumpOutOfLineC(md, pb, numberTag, notCellMask, pc, cfr, table, x23, x24)
}

@_silgen_name("swift_llint_jump_out_of_line_c")
@convention(preserve: "x19-x24,d8-d15")
@inline(never)
func llintJumpOutOfLineC(_ md: MetadataTable, _ pb: BytecodePtr, _ numberTag: UInt64, _ notCellMask: NotCellMask,
    _ pc: UInt, _ cfr: CallFrame, _ table: DispatchTable, _ x23: CodeBlockView, _ x24: UnlinkedCodeBlockView) {
  let bs = pb.stream(x24)
#if LLINT_COUNT
  swift_llint_count_event(4, bs.u8(pc))
#endif
  guard let next = callSlowPath(llint_slow_path_out_of_line_jump_target, pc, cfr, pb) else { become llintThrow(md, pb, numberTag, notCellMask, pc, cfr, table, x23, x24) }
  do { let rb = LLIntBounds(x23, x24); become table[pb.stream(rb).u8(next)](md, pb, numberTag, notCellMask, next, cfr, table, x23, x24, rb) }
}

// the relational branches on two resolved strings (code-unit order), before their C slow paths. These slow
// tails are shared by the wide16 / wide32 handlers (pc at the op_wide prefix), which are left to C.
// Returns the next pc (nil: a wide instruction, not two resolved strings, or the out-of-line target).
@inline(always)
func stringRelationJump(_ c: Compare, negated: Bool, _ pc: UInt, _ cfr: CallFrame, _ x23: CodeBlockView,
                        _ x24: UnlinkedCodeBlockView, _ pb: BytecodePtr, _ notCellMask: NotCellMask) -> UInt? {
  let bs = pb.stream(x24)
  let op = bs.u8(pc)
  guard op != LLINT_OP_WIDE16 && op != LLINT_OP_WIDE32 else { return nil }
  let f = cfr.open(x23)
  let w = bs.bytes4(pc, 1) // lhs, rhs, target, next opcode
  let lhs = f.value(sbyte(w, 0)), rhs = f.value(sbyte(w, 1))
  guard (lhs | rhs) & notCellMask == 0, unsafe JSCellView(lhs, notCellMask).jsType == LLINT_JSTYPE_STRING,
        unsafe JSCellView(rhs, notCellMask).jsType == LLINT_JSTYPE_STRING, let order = unsafe JSCellView(lhs, notCellMask).stringCompare(unsafe JSCellView(rhs, notCellMask)) else { return nil }
  let r: Bool
  switch c {
  case .less: r = order < 0
  case .lessEq: r = order <= 0
  case .greater: r = order > 0
  case .greaterEq: r = order >= 0
  }
#if LLINT_STRCMP_NEG
  let taken = r == negated
#else
  let taken = r != negated
#endif
  if taken {
    let offset = sbyte(w, 2)
    if _slowPath(offset == 0) { return nil }
    return UInt(bitPattern: Int(bitPattern: pc) &+ offset)
  }
  return pc &+ 4
}

@_silgen_name("swift_llint_slow_branch_jless")
@convention(preserve: "x19-x24,d8-d15")
@inline(never)
func llintSlowBranch_jless(_ md: MetadataTable, _ pb: BytecodePtr, _ numberTag: UInt64, _ notCellMask: NotCellMask,
    _ pc: UInt, _ cfr: CallFrame, _ table: DispatchTable, _ x23: CodeBlockView, _ x24: UnlinkedCodeBlockView) {
  if let next = stringRelationJump(.less, negated: false, pc, cfr, x23, x24, pb, notCellMask) {
    do { let rb = LLIntBounds(x23, x24); become table[pb.stream(rb).u8(next)](md, pb, numberTag, notCellMask, next, cfr, table, x23, x24, rb) }
  }
  guard let next = callSlowPath(llint_slow_path_jless, pc, cfr, pb) else { become llintThrow(md, pb, numberTag, notCellMask, pc, cfr, table, x23, x24) }
  do { let rb = LLIntBounds(x23, x24); become table[pb.stream(rb).u8(next)](md, pb, numberTag, notCellMask, next, cfr, table, x23, x24, rb) }
}

@_silgen_name("swift_llint_slow_branch_jlesseq")
@convention(preserve: "x19-x24,d8-d15")
@inline(never)
func llintSlowBranch_jlesseq(_ md: MetadataTable, _ pb: BytecodePtr, _ numberTag: UInt64, _ notCellMask: NotCellMask,
    _ pc: UInt, _ cfr: CallFrame, _ table: DispatchTable, _ x23: CodeBlockView, _ x24: UnlinkedCodeBlockView) {
  if let next = stringRelationJump(.lessEq, negated: false, pc, cfr, x23, x24, pb, notCellMask) {
    do { let rb = LLIntBounds(x23, x24); become table[pb.stream(rb).u8(next)](md, pb, numberTag, notCellMask, next, cfr, table, x23, x24, rb) }
  }
  guard let next = callSlowPath(llint_slow_path_jlesseq, pc, cfr, pb) else { become llintThrow(md, pb, numberTag, notCellMask, pc, cfr, table, x23, x24) }
  do { let rb = LLIntBounds(x23, x24); become table[pb.stream(rb).u8(next)](md, pb, numberTag, notCellMask, next, cfr, table, x23, x24, rb) }
}

@_silgen_name("swift_llint_slow_branch_jgreater")
@convention(preserve: "x19-x24,d8-d15")
@inline(never)
func llintSlowBranch_jgreater(_ md: MetadataTable, _ pb: BytecodePtr, _ numberTag: UInt64, _ notCellMask: NotCellMask,
    _ pc: UInt, _ cfr: CallFrame, _ table: DispatchTable, _ x23: CodeBlockView, _ x24: UnlinkedCodeBlockView) {
  if let next = stringRelationJump(.greater, negated: false, pc, cfr, x23, x24, pb, notCellMask) {
    do { let rb = LLIntBounds(x23, x24); become table[pb.stream(rb).u8(next)](md, pb, numberTag, notCellMask, next, cfr, table, x23, x24, rb) }
  }
  guard let next = callSlowPath(llint_slow_path_jgreater, pc, cfr, pb) else { become llintThrow(md, pb, numberTag, notCellMask, pc, cfr, table, x23, x24) }
  do { let rb = LLIntBounds(x23, x24); become table[pb.stream(rb).u8(next)](md, pb, numberTag, notCellMask, next, cfr, table, x23, x24, rb) }
}

@_silgen_name("swift_llint_slow_branch_jgreatereq")
@convention(preserve: "x19-x24,d8-d15")
@inline(never)
func llintSlowBranch_jgreatereq(_ md: MetadataTable, _ pb: BytecodePtr, _ numberTag: UInt64, _ notCellMask: NotCellMask,
    _ pc: UInt, _ cfr: CallFrame, _ table: DispatchTable, _ x23: CodeBlockView, _ x24: UnlinkedCodeBlockView) {
  if let next = stringRelationJump(.greaterEq, negated: false, pc, cfr, x23, x24, pb, notCellMask) {
    do { let rb = LLIntBounds(x23, x24); become table[pb.stream(rb).u8(next)](md, pb, numberTag, notCellMask, next, cfr, table, x23, x24, rb) }
  }
  guard let next = callSlowPath(llint_slow_path_jgreatereq, pc, cfr, pb) else { become llintThrow(md, pb, numberTag, notCellMask, pc, cfr, table, x23, x24) }
  do { let rb = LLIntBounds(x23, x24); become table[pb.stream(rb).u8(next)](md, pb, numberTag, notCellMask, next, cfr, table, x23, x24, rb) }
}

@_silgen_name("swift_llint_slow_branch_jnless")
@convention(preserve: "x19-x24,d8-d15")
@inline(never)
func llintSlowBranch_jnless(_ md: MetadataTable, _ pb: BytecodePtr, _ numberTag: UInt64, _ notCellMask: NotCellMask,
    _ pc: UInt, _ cfr: CallFrame, _ table: DispatchTable, _ x23: CodeBlockView, _ x24: UnlinkedCodeBlockView) {
  if let next = stringRelationJump(.less, negated: true, pc, cfr, x23, x24, pb, notCellMask) {
    do { let rb = LLIntBounds(x23, x24); become table[pb.stream(rb).u8(next)](md, pb, numberTag, notCellMask, next, cfr, table, x23, x24, rb) }
  }
  guard let next = callSlowPath(llint_slow_path_jnless, pc, cfr, pb) else { become llintThrow(md, pb, numberTag, notCellMask, pc, cfr, table, x23, x24) }
  do { let rb = LLIntBounds(x23, x24); become table[pb.stream(rb).u8(next)](md, pb, numberTag, notCellMask, next, cfr, table, x23, x24, rb) }
}

@_silgen_name("swift_llint_slow_branch_jnlesseq")
@convention(preserve: "x19-x24,d8-d15")
@inline(never)
func llintSlowBranch_jnlesseq(_ md: MetadataTable, _ pb: BytecodePtr, _ numberTag: UInt64, _ notCellMask: NotCellMask,
    _ pc: UInt, _ cfr: CallFrame, _ table: DispatchTable, _ x23: CodeBlockView, _ x24: UnlinkedCodeBlockView) {
  if let next = stringRelationJump(.lessEq, negated: true, pc, cfr, x23, x24, pb, notCellMask) {
    do { let rb = LLIntBounds(x23, x24); become table[pb.stream(rb).u8(next)](md, pb, numberTag, notCellMask, next, cfr, table, x23, x24, rb) }
  }
  guard let next = callSlowPath(llint_slow_path_jnlesseq, pc, cfr, pb) else { become llintThrow(md, pb, numberTag, notCellMask, pc, cfr, table, x23, x24) }
  do { let rb = LLIntBounds(x23, x24); become table[pb.stream(rb).u8(next)](md, pb, numberTag, notCellMask, next, cfr, table, x23, x24, rb) }
}

@_silgen_name("swift_llint_slow_branch_jngreater")
@convention(preserve: "x19-x24,d8-d15")
@inline(never)
func llintSlowBranch_jngreater(_ md: MetadataTable, _ pb: BytecodePtr, _ numberTag: UInt64, _ notCellMask: NotCellMask,
    _ pc: UInt, _ cfr: CallFrame, _ table: DispatchTable, _ x23: CodeBlockView, _ x24: UnlinkedCodeBlockView) {
  if let next = stringRelationJump(.greater, negated: true, pc, cfr, x23, x24, pb, notCellMask) {
    do { let rb = LLIntBounds(x23, x24); become table[pb.stream(rb).u8(next)](md, pb, numberTag, notCellMask, next, cfr, table, x23, x24, rb) }
  }
  guard let next = callSlowPath(llint_slow_path_jngreater, pc, cfr, pb) else { become llintThrow(md, pb, numberTag, notCellMask, pc, cfr, table, x23, x24) }
  do { let rb = LLIntBounds(x23, x24); become table[pb.stream(rb).u8(next)](md, pb, numberTag, notCellMask, next, cfr, table, x23, x24, rb) }
}

@_silgen_name("swift_llint_slow_branch_jngreatereq")
@convention(preserve: "x19-x24,d8-d15")
@inline(never)
func llintSlowBranch_jngreatereq(_ md: MetadataTable, _ pb: BytecodePtr, _ numberTag: UInt64, _ notCellMask: NotCellMask,
    _ pc: UInt, _ cfr: CallFrame, _ table: DispatchTable, _ x23: CodeBlockView, _ x24: UnlinkedCodeBlockView) {
  if let next = stringRelationJump(.greaterEq, negated: true, pc, cfr, x23, x24, pb, notCellMask) {
    do { let rb = LLIntBounds(x23, x24); become table[pb.stream(rb).u8(next)](md, pb, numberTag, notCellMask, next, cfr, table, x23, x24, rb) }
  }
  guard let next = callSlowPath(llint_slow_path_jngreatereq, pc, cfr, pb) else { become llintThrow(md, pb, numberTag, notCellMask, pc, cfr, table, x23, x24) }
  do { let rb = LLIntBounds(x23, x24); become table[pb.stream(rb).u8(next)](md, pb, numberTag, notCellMask, next, cfr, table, x23, x24, rb) }
}

@_silgen_name("swift_llint_slow_branch_jtrue")
@convention(preserve: "x19-x24,d8-d15")
@inline(never)
func llintSlowBranch_jtrue(_ md: MetadataTable, _ pb: BytecodePtr, _ numberTag: UInt64, _ notCellMask: NotCellMask,
    _ pc: UInt, _ cfr: CallFrame, _ table: DispatchTable, _ x23: CodeBlockView, _ x24: UnlinkedCodeBlockView) {
  guard let next = callSlowPath(llint_slow_path_jtrue, pc, cfr, pb) else { become llintThrow(md, pb, numberTag, notCellMask, pc, cfr, table, x23, x24) }
  do { let rb = LLIntBounds(x23, x24); become table[pb.stream(rb).u8(next)](md, pb, numberTag, notCellMask, next, cfr, table, x23, x24, rb) }
}

@_silgen_name("swift_llint_slow_branch_jfalse")
@convention(preserve: "x19-x24,d8-d15")
@inline(never)
func llintSlowBranch_jfalse(_ md: MetadataTable, _ pb: BytecodePtr, _ numberTag: UInt64, _ notCellMask: NotCellMask,
    _ pc: UInt, _ cfr: CallFrame, _ table: DispatchTable, _ x23: CodeBlockView, _ x24: UnlinkedCodeBlockView) {
  guard let next = callSlowPath(llint_slow_path_jfalse, pc, cfr, pb) else { become llintThrow(md, pb, numberTag, notCellMask, pc, cfr, table, x23, x24) }
  do { let rb = LLIntBounds(x23, x24); become table[pb.stream(rb).u8(next)](md, pb, numberTag, notCellMask, next, cfr, table, x23, x24, rb) }
}

enum Compare { case less, lessEq, greater, greaterEq }

// ToNumber for the primitives a relational compare can convert without running code: numbers, undefined (NaN), null
// (0) and booleans; nil for anything else.
@inline(always)
func comparablePrimitive(_ v: UInt64, _ numberTag: UInt64) -> Double? {
  if v >= numberTag { return Double(Int32(truncatingIfNeeded: v)) }
  if v & numberTag != 0 { return asDouble(v, numberTag) }
#if LLINT_COMPARE_PRIMITIVE_NEG
  if v == LLINT_JSVALUE_UNDEFINED { return 0 }  // negative control
#else
  if v == LLINT_JSVALUE_UNDEFINED { return .nan }
#endif
  if v == LLINT_JSVALUE_NULL || v == LLINT_JSVALUE_FALSE { return 0 }
  if v == LLINT_JSVALUE_TRUE { return 1 }
  return nil
}

@inline(always)
func compare(_ c: Compare, _ lhs: UInt64, _ rhs: UInt64, _ numberTag: UInt64) -> Bool? {
  if _fastPath(lhs >= numberTag), _fastPath(rhs >= numberTag) {
    let a = Int32(truncatingIfNeeded: lhs)
    let b = Int32(truncatingIfNeeded: rhs)
    switch c {
    case .less: return a < b
    case .lessEq: return a <= b
    case .greater: return a > b
    case .greaterEq: return a >= b
    }
  }
  guard lhs & numberTag != 0 && rhs & numberTag != 0 else {
    // ToNumber of undefined / null / booleans on either side (undefined is NaN, so a compare with it is false);
    // cells (ToPrimitive may run code), BigInt32s and the rest go to C++.
    guard let a = comparablePrimitive(lhs, numberTag), let b = comparablePrimitive(rhs, numberTag) else { return nil }
    switch c {
    case .less: return a < b
    case .lessEq: return a <= b
    case .greater: return a > b
    case .greaterEq: return a >= b
    }
  }
  let a = lhs >= numberTag ? Double(Int32(truncatingIfNeeded: lhs)) : asDouble(lhs, numberTag)
  let b = rhs >= numberTag ? Double(Int32(truncatingIfNeeded: rhs)) : asDouble(rhs, numberTag)
  switch c {
  case .less: return a < b
  case .lessEq: return a <= b
  case .greater: return a > b
  case .greaterEq: return a >= b
  }
}

@inline(always)
func compareJump(_ c: Compare, negated: Bool, _ pc: UInt, _ f: FrameSpan, _ bs: BytecodeStream,
                 _ numberTag: UInt64) -> (taken: Bool, w: UInt32)? {
  let w = bs.bytes4(pc, 1) // lhs, rhs, target, next opcode
  let lhs = f.value(sbyte(w, 0))
  let rhs = f.value(sbyte(w, 1))
  guard let r = compare(c, lhs, rhs, numberTag) else { return nil }
#if LLINT_CANARY_P4
  if canaryValue(lhs, numberTag) != lhs { return (r == negated, w) }
#endif
  return (r != negated, w)
}

@section("__TEXT,__swift_llint,regular,pure_instructions")
@_silgen_name("swift_llint_op_jless")
@convention(preserve: "x19-x24,d8-d15")
func opJless(_ md: MetadataTable, _ pb: BytecodePtr, _ numberTag: UInt64, _ notCellMask: NotCellMask,
    _ pc: UInt, _ cfr: CallFrame, _ table: DispatchTable, _ x23: CodeBlockView, _ x24: UnlinkedCodeBlockView, _ bounds: LLIntBounds) {
  let bs = pb.stream(bounds)
  guard let (taken, w) = compareJump(.less, negated: false, pc, cfr.open(x23, bounds), bs, numberTag) else {
    become llintSlowBranch_jless(md, pb, numberTag, notCellMask, pc, cfr, table, x23, x24)
  }
  if taken {
    let offset = sbyte(w, 2)
    if _slowPath(offset == 0) { become llintJumpOutOfLine(md, pb, numberTag, notCellMask, pc, cfr, table, x23, x24) }
    let next = UInt(bitPattern: Int(bitPattern: pc) &+ offset)
    become table[bs.u8(next)](md, pb, numberTag, notCellMask, next, cfr, table, x23, x24, bounds)
  }
  become table[byte(w, 3)](md, pb, numberTag, notCellMask, pc &+ 4, cfr, table, x23, x24, bounds)
}

@section("__TEXT,__swift_llint,regular,pure_instructions")
@_silgen_name("swift_llint_op_jlesseq")
@convention(preserve: "x19-x24,d8-d15")
func opJlesseq(_ md: MetadataTable, _ pb: BytecodePtr, _ numberTag: UInt64, _ notCellMask: NotCellMask,
    _ pc: UInt, _ cfr: CallFrame, _ table: DispatchTable, _ x23: CodeBlockView, _ x24: UnlinkedCodeBlockView, _ bounds: LLIntBounds) {
  let bs = pb.stream(bounds)
  guard let (taken, w) = compareJump(.lessEq, negated: false, pc, cfr.open(x23, bounds), bs, numberTag) else {
    become llintSlowBranch_jlesseq(md, pb, numberTag, notCellMask, pc, cfr, table, x23, x24)
  }
  if taken {
    let offset = sbyte(w, 2)
    if _slowPath(offset == 0) { become llintJumpOutOfLine(md, pb, numberTag, notCellMask, pc, cfr, table, x23, x24) }
    let next = UInt(bitPattern: Int(bitPattern: pc) &+ offset)
    become table[bs.u8(next)](md, pb, numberTag, notCellMask, next, cfr, table, x23, x24, bounds)
  }
  become table[byte(w, 3)](md, pb, numberTag, notCellMask, pc &+ 4, cfr, table, x23, x24, bounds)
}

@section("__TEXT,__swift_llint,regular,pure_instructions")
@_silgen_name("swift_llint_op_jgreater")
@convention(preserve: "x19-x24,d8-d15")
func opJgreater(_ md: MetadataTable, _ pb: BytecodePtr, _ numberTag: UInt64, _ notCellMask: NotCellMask,
    _ pc: UInt, _ cfr: CallFrame, _ table: DispatchTable, _ x23: CodeBlockView, _ x24: UnlinkedCodeBlockView, _ bounds: LLIntBounds) {
  let bs = pb.stream(bounds)
  guard let (taken, w) = compareJump(.greater, negated: false, pc, cfr.open(x23, bounds), bs, numberTag) else {
    become llintSlowBranch_jgreater(md, pb, numberTag, notCellMask, pc, cfr, table, x23, x24)
  }
  if taken {
    let offset = sbyte(w, 2)
    if _slowPath(offset == 0) { become llintJumpOutOfLine(md, pb, numberTag, notCellMask, pc, cfr, table, x23, x24) }
    let next = UInt(bitPattern: Int(bitPattern: pc) &+ offset)
    become table[bs.u8(next)](md, pb, numberTag, notCellMask, next, cfr, table, x23, x24, bounds)
  }
  become table[byte(w, 3)](md, pb, numberTag, notCellMask, pc &+ 4, cfr, table, x23, x24, bounds)
}

@section("__TEXT,__swift_llint,regular,pure_instructions")
@_silgen_name("swift_llint_op_jgreatereq")
@convention(preserve: "x19-x24,d8-d15")
func opJgreatereq(_ md: MetadataTable, _ pb: BytecodePtr, _ numberTag: UInt64, _ notCellMask: NotCellMask,
    _ pc: UInt, _ cfr: CallFrame, _ table: DispatchTable, _ x23: CodeBlockView, _ x24: UnlinkedCodeBlockView, _ bounds: LLIntBounds) {
  let bs = pb.stream(bounds)
  guard let (taken, w) = compareJump(.greaterEq, negated: false, pc, cfr.open(x23, bounds), bs, numberTag) else {
    become llintSlowBranch_jgreatereq(md, pb, numberTag, notCellMask, pc, cfr, table, x23, x24)
  }
  if taken {
    let offset = sbyte(w, 2)
    if _slowPath(offset == 0) { become llintJumpOutOfLine(md, pb, numberTag, notCellMask, pc, cfr, table, x23, x24) }
    let next = UInt(bitPattern: Int(bitPattern: pc) &+ offset)
    become table[bs.u8(next)](md, pb, numberTag, notCellMask, next, cfr, table, x23, x24, bounds)
  }
  become table[byte(w, 3)](md, pb, numberTag, notCellMask, pc &+ 4, cfr, table, x23, x24, bounds)
}

@section("__TEXT,__swift_llint,regular,pure_instructions")
@_silgen_name("swift_llint_op_jnless")
@convention(preserve: "x19-x24,d8-d15")
func opJnless(_ md: MetadataTable, _ pb: BytecodePtr, _ numberTag: UInt64, _ notCellMask: NotCellMask,
    _ pc: UInt, _ cfr: CallFrame, _ table: DispatchTable, _ x23: CodeBlockView, _ x24: UnlinkedCodeBlockView, _ bounds: LLIntBounds) {
  let bs = pb.stream(bounds)
  guard let (taken, w) = compareJump(.less, negated: true, pc, cfr.open(x23, bounds), bs, numberTag) else {
    become llintSlowBranch_jnless(md, pb, numberTag, notCellMask, pc, cfr, table, x23, x24)
  }
  if taken {
    let offset = sbyte(w, 2)
    if _slowPath(offset == 0) { become llintJumpOutOfLine(md, pb, numberTag, notCellMask, pc, cfr, table, x23, x24) }
    let next = UInt(bitPattern: Int(bitPattern: pc) &+ offset)
    become table[bs.u8(next)](md, pb, numberTag, notCellMask, next, cfr, table, x23, x24, bounds)
  }
  become table[byte(w, 3)](md, pb, numberTag, notCellMask, pc &+ 4, cfr, table, x23, x24, bounds)
}

@section("__TEXT,__swift_llint,regular,pure_instructions")
@_silgen_name("swift_llint_op_jnlesseq")
@convention(preserve: "x19-x24,d8-d15")
func opJnlesseq(_ md: MetadataTable, _ pb: BytecodePtr, _ numberTag: UInt64, _ notCellMask: NotCellMask,
    _ pc: UInt, _ cfr: CallFrame, _ table: DispatchTable, _ x23: CodeBlockView, _ x24: UnlinkedCodeBlockView, _ bounds: LLIntBounds) {
  let bs = pb.stream(bounds)
  guard let (taken, w) = compareJump(.lessEq, negated: true, pc, cfr.open(x23, bounds), bs, numberTag) else {
    become llintSlowBranch_jnlesseq(md, pb, numberTag, notCellMask, pc, cfr, table, x23, x24)
  }
  if taken {
    let offset = sbyte(w, 2)
    if _slowPath(offset == 0) { become llintJumpOutOfLine(md, pb, numberTag, notCellMask, pc, cfr, table, x23, x24) }
    let next = UInt(bitPattern: Int(bitPattern: pc) &+ offset)
    become table[bs.u8(next)](md, pb, numberTag, notCellMask, next, cfr, table, x23, x24, bounds)
  }
  become table[byte(w, 3)](md, pb, numberTag, notCellMask, pc &+ 4, cfr, table, x23, x24, bounds)
}

@section("__TEXT,__swift_llint,regular,pure_instructions")
@_silgen_name("swift_llint_op_jngreater")
@convention(preserve: "x19-x24,d8-d15")
func opJngreater(_ md: MetadataTable, _ pb: BytecodePtr, _ numberTag: UInt64, _ notCellMask: NotCellMask,
    _ pc: UInt, _ cfr: CallFrame, _ table: DispatchTable, _ x23: CodeBlockView, _ x24: UnlinkedCodeBlockView, _ bounds: LLIntBounds) {
  let bs = pb.stream(bounds)
  guard let (taken, w) = compareJump(.greater, negated: true, pc, cfr.open(x23, bounds), bs, numberTag) else {
    become llintSlowBranch_jngreater(md, pb, numberTag, notCellMask, pc, cfr, table, x23, x24)
  }
  if taken {
    let offset = sbyte(w, 2)
    if _slowPath(offset == 0) { become llintJumpOutOfLine(md, pb, numberTag, notCellMask, pc, cfr, table, x23, x24) }
    let next = UInt(bitPattern: Int(bitPattern: pc) &+ offset)
    become table[bs.u8(next)](md, pb, numberTag, notCellMask, next, cfr, table, x23, x24, bounds)
  }
  become table[byte(w, 3)](md, pb, numberTag, notCellMask, pc &+ 4, cfr, table, x23, x24, bounds)
}

@section("__TEXT,__swift_llint,regular,pure_instructions")
@_silgen_name("swift_llint_op_jngreatereq")
@convention(preserve: "x19-x24,d8-d15")
func opJngreatereq(_ md: MetadataTable, _ pb: BytecodePtr, _ numberTag: UInt64, _ notCellMask: NotCellMask,
    _ pc: UInt, _ cfr: CallFrame, _ table: DispatchTable, _ x23: CodeBlockView, _ x24: UnlinkedCodeBlockView, _ bounds: LLIntBounds) {
  let bs = pb.stream(bounds)
  guard let (taken, w) = compareJump(.greaterEq, negated: true, pc, cfr.open(x23, bounds), bs, numberTag) else {
    become llintSlowBranch_jngreatereq(md, pb, numberTag, notCellMask, pc, cfr, table, x23, x24)
  }
  if taken {
    let offset = sbyte(w, 2)
    if _slowPath(offset == 0) { become llintJumpOutOfLine(md, pb, numberTag, notCellMask, pc, cfr, table, x23, x24) }
    let next = UInt(bitPattern: Int(bitPattern: pc) &+ offset)
    become table[bs.u8(next)](md, pb, numberTag, notCellMask, next, cfr, table, x23, x24, bounds)
  }
  become table[byte(w, 3)](md, pb, numberTag, notCellMask, pc &+ 4, cfr, table, x23, x24, bounds)
}

@section("__TEXT,__swift_llint,regular,pure_instructions")
@_silgen_name("swift_llint_op_jmp")
@convention(preserve: "x19-x24,d8-d15")
func opJmp(_ md: MetadataTable, _ pb: BytecodePtr, _ numberTag: UInt64, _ notCellMask: NotCellMask,
    _ pc: UInt, _ cfr: CallFrame, _ table: DispatchTable, _ x23: CodeBlockView, _ x24: UnlinkedCodeBlockView, _ bounds: LLIntBounds) {
  let bs = pb.stream(bounds)
  let offset = bs.s8(pc &+ 1)
  if _slowPath(offset == 0) { become llintJumpOutOfLine(md, pb, numberTag, notCellMask, pc, cfr, table, x23, x24) }
  let next = UInt(bitPattern: Int(bitPattern: pc) &+ offset)
  canaryTrap()
  become table[bs.u8(next)](md, pb, numberTag, notCellMask, next, cfr, table, x23, x24, bounds)
}

@unsafe @inline(always)
func toBoolean(_ v: UInt64, _ numberTag: UInt64, _ notCellMask: NotCellMask) -> Bool? {
  if v & ~0xf == 0 { return v & 1 != 0 }
  if v >= numberTag {
    if canaryValue(v, numberTag) != v { return false }
    return UInt32(truncatingIfNeeded: v) != 0
  }
  if v & numberTag != 0 {
    if canaryValue(v, numberTag) != v { return false }
    let d = asDouble(v, numberTag)
    return d == d && d != 0
  }
  if v & notCellMask != 0 { return nil }
  let cell = unsafe JSCellView(v, notCellMask)
  if cell.jsType <= LLINT_JSTYPE_LAST_VALUE_COMPARE {
    // JSString::toBoolean: a non-empty string (a rope's length from its flags word); a Symbol is true. A BigInt
    // (HeapBigInt::isZero) stays in C++.
    if cell.jsType == LLINT_JSTYPE_STRING {
#if LLINT_TO_BOOLEAN_NEG
      return cell.jsStringLengthAndIs8Bit.length == 0  // negative control: inverted
#else
      return cell.jsStringLengthAndIs8Bit.length != 0
#endif
    }
    if cell.jsType == LLINT_JSTYPE_SYMBOL { return true }
    return nil
  }
  if cell.typeFlags & LLINT_TYPE_FLAG_MASQUERADES_AS_UNDEFINED != 0 { return nil }
  return true
}

@section("__TEXT,__swift_llint,regular,pure_instructions")
@_silgen_name("swift_llint_op_jtrue")
@convention(preserve: "x19-x24,d8-d15")
func opJtrue(_ md: MetadataTable, _ pb: BytecodePtr, _ numberTag: UInt64, _ notCellMask: NotCellMask,
    _ pc: UInt, _ cfr: CallFrame, _ table: DispatchTable, _ x23: CodeBlockView, _ x24: UnlinkedCodeBlockView, _ bounds: LLIntBounds) {
  let bs = pb.stream(bounds)
  let w = bs.bytes4(pc, 0)
  guard let b = unsafe toBoolean(cfr.open(x23, bounds).value(sbyte(w, 1)), numberTag, notCellMask) else {
    become llintSlowBranch_jtrue(md, pb, numberTag, notCellMask, pc, cfr, table, x23, x24)
  }
  if b == true {
    let offset = sbyte(w, 2)
    if _slowPath(offset == 0) { become llintJumpOutOfLine(md, pb, numberTag, notCellMask, pc, cfr, table, x23, x24) }
    let next = UInt(bitPattern: Int(bitPattern: pc) &+ offset)
    become table[bs.u8(next)](md, pb, numberTag, notCellMask, next, cfr, table, x23, x24, bounds)
  }
  become table[byte(w, 3)](md, pb, numberTag, notCellMask, pc &+ 3, cfr, table, x23, x24, bounds)
}

@section("__TEXT,__swift_llint,regular,pure_instructions")
@_silgen_name("swift_llint_op_jfalse")
@convention(preserve: "x19-x24,d8-d15")
func opJfalse(_ md: MetadataTable, _ pb: BytecodePtr, _ numberTag: UInt64, _ notCellMask: NotCellMask,
    _ pc: UInt, _ cfr: CallFrame, _ table: DispatchTable, _ x23: CodeBlockView, _ x24: UnlinkedCodeBlockView, _ bounds: LLIntBounds) {
  let bs = pb.stream(bounds)
  let w = bs.bytes4(pc, 0)
  guard let b = unsafe toBoolean(cfr.open(x23, bounds).value(sbyte(w, 1)), numberTag, notCellMask) else {
    become llintSlowBranch_jfalse(md, pb, numberTag, notCellMask, pc, cfr, table, x23, x24)
  }
  if b == false {
    let offset = sbyte(w, 2)
    if _slowPath(offset == 0) { become llintJumpOutOfLine(md, pb, numberTag, notCellMask, pc, cfr, table, x23, x24) }
    let next = UInt(bitPattern: Int(bitPattern: pc) &+ offset)
    become table[bs.u8(next)](md, pb, numberTag, notCellMask, next, cfr, table, x23, x24, bounds)
  }
  become table[byte(w, 3)](md, pb, numberTag, notCellMask, pc &+ 3, cfr, table, x23, x24, bounds)
}

@section("__TEXT,__swift_llint,regular,pure_instructions")
@_silgen_name("swift_llint_op_loop_hint")
@convention(preserve: "x19-x24,d8-d15")
func opLoopHint(_ md: MetadataTable, _ pb: BytecodePtr, _ numberTag: UInt64, _ notCellMask: NotCellMask,
    _ pc: UInt, _ cfr: CallFrame, _ table: DispatchTable, _ x23: CodeBlockView, _ x24: UnlinkedCodeBlockView, _ bounds: LLIntBounds) {
  guard _fastPath(x24.tryBumpExecuteCounter(1)) else {
    become llintLoopHintOSR(md, pb, numberTag, notCellMask, pc, cfr, table, x23, x24)
  }
  let next = pc &+ 1
  become table[pb.stream(bounds).u8(next)](md, pb, numberTag, notCellMask, next, cfr, table, x23, x24, bounds)
}

@section("__TEXT,__swift_llint,regular,pure_instructions")
@_silgen_name("swift_llint_op_check_traps")
@convention(preserve: "x19-x24,d8-d15")
func opCheckTraps(_ md: MetadataTable, _ pb: BytecodePtr, _ numberTag: UInt64, _ notCellMask: NotCellMask,
    _ pc: UInt, _ cfr: CallFrame, _ table: DispatchTable, _ x23: CodeBlockView, _ x24: UnlinkedCodeBlockView, _ bounds: LLIntBounds) {
  guard _fastPath(x23.vm.trapBits & 31 == 0) else {
    become llintHandleTraps(md, pb, numberTag, notCellMask, pc, cfr, table, x23, x24)
  }
  let next = pc &+ 1
  become table[pb.stream(bounds).u8(next)](md, pb, numberTag, notCellMask, next, cfr, table, x23, x24, bounds)
}

@section("__TEXT,__swift_llint,regular,pure_instructions")
@_silgen_name("swift_llint_op_ret")
@convention(preserve: "x19-x24,d8-d15")
func opRet(_ md: MetadataTable, _ pb: BytecodePtr, _ numberTag: UInt64, _ notCellMask: NotCellMask,
    _ pc: UInt, _ cfr: CallFrame, _ table: DispatchTable, _ x23: CodeBlockView, _ x24: UnlinkedCodeBlockView, _ bounds: LLIntBounds) {
  guard _fastPath(x24.tryBumpExecuteCounter(10)) else {
    become llintRetReplace(md, pb, numberTag, notCellMask, pc, cfr, table, x23, x24)
  }
  var value = cfr.open(x23, bounds).operand(pb.stream(bounds), pc, 1)
#if LLINT_CANARY_FRAME
  if value == numberTag | 12345 { value = numberTag | 54321 }
#endif
  become llintRetTail(md, pb, numberTag, notCellMask, pc, cfr, table, value, x24)
}

@inline(always)
func linkCallFrame(_ meta: MetadataEntry, _ frame: CalleeFrameView, _ callee: UInt64)
  -> (monomorphic: Bool, destination: UInt, frame: UInt, callLinkInfo: UInt) {
  let linked = meta.callLinkCallee
  let frameBits = frame.address
  let metaBits = meta.raw
  if _fastPath(callee == linked) {
    unsafe frame.setCodeBlock(meta.callLinkCodeBlock)
    return (true, UInt(meta.callLinkMonomorphicDestination), frameBits, metaBits)
  }
  if linked & 1 != 0 {
    unsafe frame.setCodeBlock(meta.callLinkCodeBlock)
    return (false, UInt(meta.callLinkMonomorphicDestination), frameBits, metaBits)
  }
  unsafe frame.setCodeBlock(0)
  return (false, swift_llint_default_call_thunk(), frameBits, metaBits)
}

@inline(always)
func setUpCall(_ pc: UInt, _ cfr: CallFrame, _ x23: CodeBlockView, _ x24: UnlinkedCodeBlockView,
               _ md: MetadataTable, _ pb: BytecodePtr, _ notCellMask: NotCellMask, _ bounds: LLIntBounds,
               opcodeID: Int, calleeAt: UInt, metadataAt: UInt)
  -> (monomorphic: Bool, destination: UInt, frame: UInt, callLinkInfo: UInt) {
  let win = pb.stream(bounds).window(pc, metadataAt == calleeAt &+ 3 ? calleeAt &+ 4 : metadataAt &+ 1)
  let f = cfr.open(x23, bounds)
  let w = win.u32(Int(calleeAt)) // callee, argc, argv, valueProfile/metadataID
  let metaID = metadataAt == calleeAt &+ 3 ? byte(w, 3) : win.u8(Int(metadataAt))
  let meta = md.entry(opcodeID, UInt32(metaID), size: LLINT_CALL_METADATA_SIZE, align: 8)
  let frame = f.calleeFrame(argv: Int(byte(w, 2)))
  let thisVal = frame.thisValue
  if thisVal & notCellMask == 0 {
    unsafe meta.setCallArrayProfileStructure(unsafe JSCellView(thisVal, notCellMask).structureID)
  }
  let callee = f.value(sbyte(w, 0))
  let argc = UInt32(byte(w, 1))
#if LLINT_CANARY_FRAME
  frame.setArgCountIncludingThis(argc == 8 ? 7 : argc)
#else
  unsafe frame.setArgCountIncludingThis(argc)
#endif
  cfr.storeCallSiteIndex(pc)
  unsafe frame.setCallee(callee)
  return linkCallFrame(meta, frame, callee)
}

@_silgen_name("swift_llint_call_tail_op_call")
@convention(preserve: "x19-x24,d8-d15")
@_semantics("experimental.fp_lr_are_data")
@inline(never)
func llintCallTail(_ md: MetadataTable, _ pb: BytecodePtr, _ numberTag: UInt64, _ notCellMask: NotCellMask,
    _ destination: UInt, _ cfr: CallFrame, _ table: DispatchTable, _ calleeFrame: CodeBlockView, _ callLinkInfo: UnlinkedCodeBlockView) {
  let t = unsafe callTailMonomorphicTarget(calleeFrame.raw)
  unsafe LLIntRegs.callReturningTo(destination, llintRetentry_Call, md, pb, numberTag, notCellMask, t.callee, t.callee, t.codeBlock)
}

@_silgen_name("swift_llint_call_tail_linkinfo_op_call")
@convention(preserve: "x19-x24,d8-d15")
@_semantics("experimental.fp_lr_are_data")
@inline(never)
func llintCallTailLinkInfo(_ md: MetadataTable, _ pb: BytecodePtr, _ numberTag: UInt64, _ notCellMask: NotCellMask,
    _ destination: UInt, _ cfr: CallFrame, _ table: DispatchTable, _ calleeFrame: CodeBlockView, _ callLinkInfo: UnlinkedCodeBlockView) {
  let t = unsafe callTailLinkInfoTarget(calleeFrame.raw, callLinkInfo.raw)
  unsafe LLIntRegs.callReturningTo(destination, llintRetentry_Call, md, pb, numberTag, notCellMask, t.callee, t.linked, callLinkInfo.raw)
}

@_silgen_name("swift_llint_call_tail_op_call_ignore_result")
@convention(preserve: "x19-x24,d8-d15")
@_semantics("experimental.fp_lr_are_data")
@inline(never)
func llintCallIgnoreResultTail(_ md: MetadataTable, _ pb: BytecodePtr, _ numberTag: UInt64, _ notCellMask: NotCellMask,
    _ destination: UInt, _ cfr: CallFrame, _ table: DispatchTable, _ calleeFrame: CodeBlockView, _ callLinkInfo: UnlinkedCodeBlockView) {
  let t = unsafe callTailMonomorphicTarget(calleeFrame.raw)
  unsafe LLIntRegs.callReturningTo(destination, llintRetentry_CallIgnoreResult, md, pb, numberTag, notCellMask, t.callee, t.callee, t.codeBlock)
}

@_silgen_name("swift_llint_call_tail_linkinfo_op_call_ignore_result")
@convention(preserve: "x19-x24,d8-d15")
@_semantics("experimental.fp_lr_are_data")
@inline(never)
func llintCallIgnoreResultTailLinkInfo(_ md: MetadataTable, _ pb: BytecodePtr, _ numberTag: UInt64, _ notCellMask: NotCellMask,
    _ destination: UInt, _ cfr: CallFrame, _ table: DispatchTable, _ calleeFrame: CodeBlockView, _ callLinkInfo: UnlinkedCodeBlockView) {
  let t = unsafe callTailLinkInfoTarget(calleeFrame.raw, callLinkInfo.raw)
  unsafe LLIntRegs.callReturningTo(destination, llintRetentry_CallIgnoreResult, md, pb, numberTag, notCellMask, t.callee, t.linked, callLinkInfo.raw)
}

// jsNumber(double): an integral value in int32 range other than -0 as an Int32, anything else as a double (PNaN for NaN).
@inline(always)
func boxNumberCanonical(_ d: Double, _ numberTag: UInt64) -> UInt64 {
  if let i = Int32(exactly: d), !(i == 0 && d.sign == .minus) { return boxInt32(i, numberTag) }
  return boxDouble(d.isNaN ? Double.nan : d, numberTag)
}

// A number operand as a Double (ToNumber without side effects), nil for anything else.
@inline(always)
func numberValue(_ v: UInt64, _ numberTag: UInt64) -> Double? {
  if v >= numberTag { return Double(Int32(truncatingIfNeeded: v)) }
  if v & numberTag != 0 { return Double(bitPattern: v &+ numberTag) }
  return nil
}

// Math.max / Math.min of two numbers (Math::jsMaxDouble / jsMinDouble: ARM64 fmax / fmin, so NaN wins and +0 > -0).
@inline(always)
func jsMaxDouble(_ a: Double, _ b: Double) -> Double {
  if a.isNaN || b.isNaN { return .nan }
  if a == b { return a.sign == .plus ? a : b }
  return a > b ? a : b
}
@inline(always)
func jsMinDouble(_ a: Double, _ b: Double) -> Double {
  if a.isNaN || b.isNaN { return .nan }
  if a == b { return a.sign == .minus ? a : b }
  return a < b ? a : b
}
