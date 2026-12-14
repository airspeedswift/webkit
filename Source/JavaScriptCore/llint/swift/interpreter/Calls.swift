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

// op_call and op_call_ignore_result: the call handlers, their call tails, and the builtin intrinsics.

// op_call of String.prototype.charCodeAt on a resolved string with an in-range uint32 index, answered
// without the call (the DFG's CharCodeAtIntrinsic; stringProtoFuncCharCodeAt's first branch). The callee is recognized
// by its host function's address. Returns the next pc, or nil to make the call.
// op_call / op_call_ignore_result's callee is a cell with TypeInfoPerCellBit set: for a function, the intrinsic mark
// (strings and BigInts use the bit too; callIntrinsic checks the type).
@unsafe @inline(always)
func calleeMarkedIntrinsic(ignoreResult: Bool, _ pc: UInt, _ cfr: CallFrame, _ x23: CodeBlockView, _ pb: BytecodePtr,
                           _ notCellMask: UInt64, _ bounds: LLIntBounds) -> Bool {
  let win = pb.stream(bounds).window(pc, ignoreResult ? 5 : 7)
  let w = ignoreResult ? win.u32(1) &<< 8 : win.u32(1)
  let callee = cfr.open(x23, bounds).value(sbyte(w, 1))
  return unsafe callee & notCellMask == 0 && JSCellView(callee, notCellMask).typeFlags & LLINT_TYPE_FLAG_PER_CELL_BIT != 0
}

@unsafe @inline(always)
func callIntrinsic(ignoreResult: Bool, _ pc: UInt, _ cfr: CallFrame, _ x23: CodeBlockView, _ md: MetadataTable,
                   _ pb: BytecodePtr, _ numberTag: UInt64, _ notCellMask: UInt64, _ bounds: LLIntBounds) -> UInt? {
  // op_call: dst, callee, argc, argv, valueProfile, metadata (7 bytes); op_call_ignore_result: callee, argc, argv,
  // metadata (5 bytes). w is laid out as op_call's either way (byte 0 = dst, unused when the result is ignored).
  let win = pb.stream(bounds).window(pc, ignoreResult ? 5 : 7)
  let f = cfr.open(x23, bounds)
  let w = ignoreResult ? win.u32(1) &<< 8 : win.u32(1)
  let callee = f.value(sbyte(w, 1))
  let argc = byte(w, 2)
  guard callee & notCellMask == 0, argc >= 2, let host = unsafe JSCellView(callee, notCellMask).intrinsicHostFunction else { return nil }
  let frame = f.calleeFrame(argv: Int(byte(w, 3)))
  let thisValue = frame.thisValue
  let r: UInt64
  // Filtered by `this` first, so a native call that is not an intrinsic (String.prototype.slice, ...) compares
  // against the hosts of its own `this` kind only.
  if unsafe thisValue & notCellMask == 0 && JSCellView(thisValue, notCellMask).jsType == LLINT_JSTYPE_STRING {
    let string = unsafe JSCellView(thisValue, notCellMask)
    let index = frame.firstArgument
    guard index >= numberTag, Int32(truncatingIfNeeded: index) >= 0 else { return nil }
    if host == g_swiftLLIntStringCharCodeAt {
      // stringProtoFuncCharCodeAt's first branch: an in-range uint32 index on a resolved string (the DFG's
      // CharCodeAtIntrinsic).
      guard let ch = string.fastStringChar(at: UInt32(truncatingIfNeeded: index)) else { return nil }
      r = boxInt32(Int32(bitPattern: ch), numberTag)
    } else if host == g_swiftLLIntStringCharAt {
      // stringProtoFuncCharAt: a character < 256 is VM::smallStrings' single-character string; past the end of a
      // resolved string, the empty string.
      if let ch = string.fastStringChar(at: UInt32(truncatingIfNeeded: index)) {
        guard ch < 256 else { return nil }
        r = x23.vm.singleCharString(ch)
      } else {
        guard string.jsStringResolvedLength.map({ UInt32(truncatingIfNeeded: index) >= $0 }) == true else { return nil }
        r = x23.vm.smallString(at: LLINT_VM_SMALL_STRING_EMPTY)
      }
    } else if host == g_swiftLLIntStringSlice {
      // stringSlice -> jsSubstringOfResolved for int32 start (>= 0, the guard above) and int32 or absent end.
      guard let (base, baseOffset, length) = string.substringSource else { return nil }
      let start = Int64(Int32(truncatingIfNeeded: index))
      var end = Int64(length)
      if argc >= 3 {
        let e = frame.secondArgument
        if e >= numberTag {
          let ei = Int64(Int32(truncatingIfNeeded: e))
          end = ei < 0 ? Swift.max(Int64(length) &+ ei, 0) : Swift.min(ei, Int64(length))
        } else if e != LLINT_JSVALUE_UNDEFINED {
          return nil
        }
      }
      let from = Swift.min(start, Int64(length))
      if end <= from {
        r = x23.vm.smallString(at: LLINT_VM_SMALL_STRING_EMPTY)
      } else {
        let count = UInt32(truncatingIfNeeded: end &- from)
        let offset = baseOffset &+ UInt32(truncatingIfNeeded: from)
        guard let baseLength = base.jsStringResolvedLength else { return nil }
        if offset == 0 && count == baseLength {
          r = UInt64(base.raw)
        } else if count == 1 {
          guard let ch = base.fastStringChar(at: offset), ch < 256 else { return nil }
          r = x23.vm.singleCharString(ch)
        } else if count == 2 {
          return nil  // jsSubstringOfResolved's two-ASCII-character case goes through the atom string cache in C++
        } else {
          guard let s = unsafe x23.vm.makeSubstring(of: base, offset: offset, length: count) else { return nil }
          r = s
        }
      }
    } else {
      return nil
    }
  } else if host == g_swiftLLIntArrayPush {
    // Array.prototype.push(v) into spare capacity (arrayProtoFuncPush -> JSArray::pushInline).
    guard argc == 2, thisValue & notCellMask == 0 else { return nil }
    let array = unsafe JSCellView(thisValue, notCellMask)
    let v = frame.firstArgument
    guard let newLength = array.pushIfSpareCapacity(v, numberTag), newLength <= UInt32(Int32.max) else { return nil }
    if v & notCellMask == 0 && v != 0 && array.isBlackAfterFence { cfr.writeBarrier(array) }
    r = boxInt32(Int32(newLength), numberTag)
  } else if host == g_swiftLLIntMathSqrt || host == g_swiftLLIntMathFloor || host == g_swiftLLIntMathAbs
              || host == g_swiftLLIntMathMin || host == g_swiftLLIntMathMax {
    // Math.sqrt / floor / abs (one number) and Math.min / max (two numbers).
    guard let x = numberValue(frame.firstArgument, numberTag) else { return nil }
    if host == g_swiftLLIntMathSqrt {
      r = boxDouble(x.squareRoot(), numberTag)  // jsDoubleNumber: always a double
    } else if host == g_swiftLLIntMathFloor {
      r = boxNumberCanonical(x.rounded(.down), numberTag)
    } else if host == g_swiftLLIntMathAbs {
      r = boxNumberCanonical(x.magnitude, numberTag)
    } else {
      guard argc == 3, let y = numberValue(frame.secondArgument, numberTag) else { return nil }
      r = boxNumberCanonical(host == g_swiftLLIntMathMax ? jsMaxDouble(x, y) : jsMinDouble(x, y), numberTag)
    }
  } else {
    return nil
  }
  if ignoreResult { return pc &+ 5 }
#if LLINT_INTRINSIC_NEG
  let out = r == boxInt32(0, numberTag) ? boxInt32(1, numberTag) : boxInt32(0, numberTag)
#else
  let out = r
#endif
  f.write(sbyte(w, 0), out)
  md.profileValue(UInt32(win.u8(5)), out)
  return pc &+ 7
}

// the builtin intrinsics for op_call, out of line so the handler keeps no frame (inline, they cost every
// call a prologue); reached only for a callee cell carrying the intrinsic mark. A host the fast paths decline, or a
// string / BigInt callee (the same bit), is called as op_call calls (llintCallGeneric).
@_silgen_name("swift_llint_call_intrinsic_op_call")
@convention(preserve: "x19-x24,d8-d15")
@inline(never)
func llintCallIntrinsic(_ md: MetadataTable, _ pb: BytecodePtr, _ numberTag: UInt64, _ notCellMask: UInt64,
    _ pc: UInt, _ cfr: CallFrame, _ table: DispatchTable, _ x23: CodeBlockView, _ x24: UnlinkedCodeBlockView, _ bounds: LLIntBounds) {
  if let next = unsafe callIntrinsic(ignoreResult: false, pc, cfr, x23, md, pb, numberTag, notCellMask, bounds) {
    become table[pb.stream(bounds).u8(next)](md, pb, numberTag, notCellMask, next, cfr, table, x23, x24, bounds)
  }
  become llintCallGeneric(md, pb, numberTag, notCellMask, pc, cfr, table, x23, x24, bounds)
}

@_silgen_name("swift_llint_call_generic_op_call")
@convention(preserve: "x19-x24,d8-d15")
@inline(never)
func llintCallGeneric(_ md: MetadataTable, _ pb: BytecodePtr, _ numberTag: UInt64, _ notCellMask: UInt64,
    _ pc: UInt, _ cfr: CallFrame, _ table: DispatchTable, _ x23: CodeBlockView, _ x24: UnlinkedCodeBlockView, _ bounds: LLIntBounds) {
  let c = unsafe setUpCall(pc, cfr, x23, x24, md, pb, notCellMask, bounds, opcodeID: 27, calleeAt: 2, metadataAt: 6)
  if _fastPath(c.monomorphic) {
    become llintCallTail(md, pb, numberTag, notCellMask, c.destination, cfr, table, unsafe CodeBlockView.carrying(calleeFrame: c.frame), unsafe UnlinkedCodeBlockView.carrying(callLinkInfo: c.callLinkInfo))
  }
  become llintCallTailLinkInfo(md, pb, numberTag, notCellMask, c.destination, cfr, table, unsafe CodeBlockView.carrying(calleeFrame: c.frame), unsafe UnlinkedCodeBlockView.carrying(callLinkInfo: c.callLinkInfo))
}

@section("__TEXT,__swift_llint,regular,pure_instructions")
@_silgen_name("swift_llint_op_call")
@convention(preserve: "x19-x24,d8-d15")
func opCall(_ md: MetadataTable, _ pb: BytecodePtr, _ numberTag: UInt64, _ notCellMask: UInt64,
    _ pc: UInt, _ cfr: CallFrame, _ table: DispatchTable, _ x23: CodeBlockView, _ x24: UnlinkedCodeBlockView, _ bounds: LLIntBounds) {
#if !LLINT_NO_BUILTIN_INTRINSICS
  // Only a callee cell carrying the intrinsic mark (JSFunction::create copies it from the host's executable) enters
  // the intrinsics; the test is hinted cold so a call to a JS function falls through to setUpCall, sharing its loads.
  if unsafe _slowPath(calleeMarkedIntrinsic(ignoreResult: false, pc, cfr, x23, pb, notCellMask, bounds)) {
    become llintCallIntrinsic(md, pb, numberTag, notCellMask, pc, cfr, table, x23, x24, bounds)
  }
#endif
  let c = unsafe setUpCall(pc, cfr, x23, x24, md, pb, notCellMask, bounds, opcodeID: 27, calleeAt: 2, metadataAt: 6)
  if _fastPath(c.monomorphic) {
    become llintCallTail(md, pb, numberTag, notCellMask, c.destination, cfr, table, unsafe CodeBlockView.carrying(calleeFrame: c.frame), unsafe UnlinkedCodeBlockView.carrying(callLinkInfo: c.callLinkInfo))
  }
  become llintCallTailLinkInfo(md, pb, numberTag, notCellMask, c.destination, cfr, table, unsafe CodeBlockView.carrying(calleeFrame: c.frame), unsafe UnlinkedCodeBlockView.carrying(callLinkInfo: c.callLinkInfo))
}

// the builtin intrinsics for op_call_ignore_result, out of line so the handler keeps no frame (inline, they cost every
// call a prologue); reached only for a callee cell carrying the intrinsic mark. A host the fast paths decline, or a
// string / BigInt callee (the same bit), is called as op_call_ignore_result calls (llintCallIgnoreResultGeneric).
@_silgen_name("swift_llint_call_intrinsic_op_call_ignore_result")
@convention(preserve: "x19-x24,d8-d15")
@inline(never)
func llintCallIgnoreResultIntrinsic(_ md: MetadataTable, _ pb: BytecodePtr, _ numberTag: UInt64, _ notCellMask: UInt64,
    _ pc: UInt, _ cfr: CallFrame, _ table: DispatchTable, _ x23: CodeBlockView, _ x24: UnlinkedCodeBlockView, _ bounds: LLIntBounds) {
  if let next = unsafe callIntrinsic(ignoreResult: true, pc, cfr, x23, md, pb, numberTag, notCellMask, bounds) {
    become table[pb.stream(bounds).u8(next)](md, pb, numberTag, notCellMask, next, cfr, table, x23, x24, bounds)
  }
  become llintCallIgnoreResultGeneric(md, pb, numberTag, notCellMask, pc, cfr, table, x23, x24, bounds)
}

@_silgen_name("swift_llint_call_generic_op_call_ignore_result")
@convention(preserve: "x19-x24,d8-d15")
@inline(never)
func llintCallIgnoreResultGeneric(_ md: MetadataTable, _ pb: BytecodePtr, _ numberTag: UInt64, _ notCellMask: UInt64,
    _ pc: UInt, _ cfr: CallFrame, _ table: DispatchTable, _ x23: CodeBlockView, _ x24: UnlinkedCodeBlockView, _ bounds: LLIntBounds) {
  let c = unsafe setUpCall(pc, cfr, x23, x24, md, pb, notCellMask, bounds, opcodeID: 28, calleeAt: 1, metadataAt: 4)
  if _fastPath(c.monomorphic) {
    become llintCallIgnoreResultTail(md, pb, numberTag, notCellMask, c.destination, cfr, table, unsafe CodeBlockView.carrying(calleeFrame: c.frame), unsafe UnlinkedCodeBlockView.carrying(callLinkInfo: c.callLinkInfo))
  }
  become llintCallIgnoreResultTailLinkInfo(md, pb, numberTag, notCellMask, c.destination, cfr, table, unsafe CodeBlockView.carrying(calleeFrame: c.frame), unsafe UnlinkedCodeBlockView.carrying(callLinkInfo: c.callLinkInfo))
}

@section("__TEXT,__swift_llint,regular,pure_instructions")
@_silgen_name("swift_llint_op_call_ignore_result")
@convention(preserve: "x19-x24,d8-d15")
func opCallIgnoreResult(_ md: MetadataTable, _ pb: BytecodePtr, _ numberTag: UInt64, _ notCellMask: UInt64,
    _ pc: UInt, _ cfr: CallFrame, _ table: DispatchTable, _ x23: CodeBlockView, _ x24: UnlinkedCodeBlockView, _ bounds: LLIntBounds) {
#if !LLINT_NO_BUILTIN_INTRINSICS
  // Only a callee cell carrying the intrinsic mark (JSFunction::create copies it from the host's executable) enters
  // the intrinsics; the test is hinted cold so a call to a JS function falls through to setUpCall, sharing its loads.
  if unsafe _slowPath(calleeMarkedIntrinsic(ignoreResult: true, pc, cfr, x23, pb, notCellMask, bounds)) {
    become llintCallIgnoreResultIntrinsic(md, pb, numberTag, notCellMask, pc, cfr, table, x23, x24, bounds)
  }
#endif
  let c = unsafe setUpCall(pc, cfr, x23, x24, md, pb, notCellMask, bounds, opcodeID: 28, calleeAt: 1, metadataAt: 4)
  if _fastPath(c.monomorphic) {
    become llintCallIgnoreResultTail(md, pb, numberTag, notCellMask, c.destination, cfr, table, unsafe CodeBlockView.carrying(calleeFrame: c.frame), unsafe UnlinkedCodeBlockView.carrying(callLinkInfo: c.callLinkInfo))
  }
  become llintCallIgnoreResultTailLinkInfo(md, pb, numberTag, notCellMask, c.destination, cfr, table, unsafe CodeBlockView.carrying(calleeFrame: c.frame), unsafe UnlinkedCodeBlockView.carrying(callLinkInfo: c.callLinkInfo))
}

@section("__TEXT,__swift_llint,regular,pure_instructions")
@_silgen_name("swift_llint_op_enter")
@convention(preserve: "x19-x24,d8-d15")
func opEnter(_ md: MetadataTable, _ pb: BytecodePtr, _ numberTag: UInt64, _ notCellMask: UInt64,
    _ pc: UInt, _ cfr: CallFrame, _ table: DispatchTable, _ x23: CodeBlockView, _ x24: UnlinkedCodeBlockView, _ bounds: LLIntBounds) {
  let next = pc &+ 1
  let nextOp = pb.stream(bounds).u8(next)
  cfr.initVarsToUndefined(x23)
  let vm = x23.vm
  guard _fastPath(x23.numArgsToSkipAndTainted >= 0),
        _fastPath(UInt32(x23.cellState) > vm.heapBarrierThreshold) else {
    become llintEnterSlow(md, pb, numberTag, notCellMask, pc, cfr, table, x23, x24)
  }
  unsafe cfr.open(x23, bounds).write(x23.scopeRegister, cfr.calleeCell.calleeScope)
  guard _fastPath(vm.trapBits & 31 == 0) else {
    become llintHandleTraps(md, pb, numberTag, notCellMask, pc, cfr, table, x23, x24)
  }
  canaryTrap()
  become table[nextOp](md, pb, numberTag, notCellMask, next, cfr, table, x23, x24, bounds)
}
