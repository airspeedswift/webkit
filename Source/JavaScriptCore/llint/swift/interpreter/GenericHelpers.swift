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

// Width-generic value, type, jump and call helpers.

// ---------------------------------------------------------------------------
// generic value/type/jump/call helpers.

enum P7 { case done, slow, asm }

@inline(always)
func compareValueW<W: OperandWidth>(_: W.Type, _ c: Compare, _ pc: UInt, _ cfr: CallFrame, _ x23: CodeBlockView,
                                    _ pb: BytecodePtr, _ numberTag: UInt64, _ bounds: LLIntBounds) -> P7 {
  let bs = pb.stream(bounds)
  let f = cfr.open(x23, bounds)
  let lhs = f.operandW(W.self, bs, pc, 2)
  let rhs = f.operandW(W.self, bs, pc, 3)
  guard var r = compare(c, lhs, rhs, numberTag) else { return .slow }
  if canaryValue(lhs, numberTag) != lhs { r = !r }
  f.storeW(W.self, bs, pc, 1, boxBool(r))
  return .done
}

@unsafe @inline(always)
func notW<W: OperandWidth>(_: W.Type, _ pc: UInt, _ cfr: CallFrame, _ x23: CodeBlockView,
                           _ pb: BytecodePtr, _ numberTag: UInt64, _ notCellMask: NotCellMask, _ bounds: LLIntBounds) -> P7 {
  let bs = pb.stream(bounds)
  let f = cfr.open(x23, bounds)
  let v = f.operandW(W.self, bs, pc, 2)
  let x = v ^ LLINT_JSVALUE_FALSE
  if _fastPath(x & ~1 == 0) {
    canaryTrap()
    f.storeW(W.self, bs, pc, 1, x ^ LLINT_JSVALUE_TRUE)
    return .done
  }
  // Any other operand: !ToBoolean(v) (slow_path_not), when Swift can answer ToBoolean.
  guard let b = unsafe toBoolean(v, numberTag, notCellMask) else { return .slow }
  canaryTrap()
  f.storeW(W.self, bs, pc, 1, b ? LLINT_JSVALUE_FALSE : LLINT_JSVALUE_TRUE)
  return .done
}

@inline(always)
func negateW<W: OperandWidth>(_: W.Type, _ pc: UInt, _ cfr: CallFrame, _ x23: CodeBlockView, _ x24: UnlinkedCodeBlockView,
                              _ pb: BytecodePtr, _ numberTag: UInt64, _ bounds: LLIntBounds) -> P7 {
  let bs = pb.stream(bounds)
  let f = cfr.open(x23, bounds)
  let v = f.operandW(W.self, bs, pc, 2)
  let r: UInt64
  if _fastPath(v >= numberTag) {
    let i = UInt32(truncatingIfNeeded: v)
    guard _fastPath(i & 0x7fffffff != 0) else { return .slow }
    r = UInt64(0 &- i) | numberTag
    x24.orUnaryProfile(Int(W.uns(bs, pc, 3)), 0x40)
  } else {
    guard v & numberTag != 0 else { return .slow }
    r = v ^ (1 << 63)
    x24.orUnaryProfile(Int(W.uns(bs, pc, 3)), 0x80)
  }
  f.storeW(W.self, bs, pc, 1, canaryValue(r, numberTag))
  return .done
}

@inline(always)
func bitnotW<W: OperandWidth>(_: W.Type, _ pc: UInt, _ cfr: CallFrame, _ x23: CodeBlockView,
                              _ pb: BytecodePtr, _ numberTag: UInt64, _ bounds: LLIntBounds) -> P7 {
  let bs = pb.stream(bounds)
  let f = cfr.open(x23, bounds)
  let v = f.operandW(W.self, bs, pc, 2)
  guard _fastPath(v >= numberTag) else { return .slow }
  f.storeW(W.self, bs, pc, 1, canaryValue(UInt64(~UInt32(truncatingIfNeeded: v)) | numberTag, numberTag))
  return .done
}

enum TypeTest { case isNumber, isObject, isCellWithType, typeofIsUndefined, typeofIsFunction, eqNull, neqNull }

@inline(always)
func typeTestW<W: OperandWidth>(_: W.Type, _ t: TypeTest, _ pc: UInt, _ cfr: CallFrame, _ x23: CodeBlockView,
                                _ pb: BytecodePtr, _ numberTag: UInt64, _ notCellMask: NotCellMask, _ bounds: LLIntBounds) -> P7 {
  let bs = pb.stream(bounds)
  let f = cfr.open(x23, bounds)
  let v = f.operandW(W.self, bs, pc, 2)
  var r: Bool
  if v & notCellMask != 0 {
    switch t {
    case .isNumber: r = v & numberTag != 0
    case .isObject, .isCellWithType, .typeofIsFunction: r = false
    case .typeofIsUndefined: r = v == LLINT_JSVALUE_UNDEFINED
    case .eqNull: r = v & ~8 == LLINT_JSVALUE_NULL
    case .neqNull: r = v & ~8 != LLINT_JSVALUE_NULL
    }
  } else {
    let cell = unsafe JSCellView(v, notCellMask)
    switch t {
    case .isNumber: r = false
    case .isObject: r = cell.jsType >= LLINT_JSTYPE_OBJECT
    case .isCellWithType: r = UInt32(cell.jsType) == W.uns(bs, pc, 3)
    case .typeofIsFunction:
      // jsTypeofIsFunction for objects as typeofW classifies them: a JSFunction is callable, an object
      // overriding neither masquerading nor getCallData is not; anything else stays in C++.
      if cell.jsType >= LLINT_JSTYPE_OBJECT {
        let flags = cell.typeFlags
        if flags & LLINT_TYPE_FLAG_MASQUERADES_AS_UNDEFINED != 0 { return .slow }
        if cell.jsType == LLINT_JSTYPE_JS_FUNCTION || cell.jsType == LLINT_JSTYPE_INTERNAL_FUNCTION {  // isCallable: both types
#if LLINT_TYPEOF_IS_NEG
          r = false  // negative control
#else
          r = true
#endif
        } else if flags & LLINT_TYPE_FLAG_OVERRIDES_GET_CALL_DATA == 0 { r = false }
        else { return .slow }
      } else {
        r = false
      }
    case .typeofIsUndefined, .eqNull, .neqNull:
      if _slowPath(cell.typeFlags & LLINT_TYPE_FLAG_MASQUERADES_AS_UNDEFINED != 0) {
        r = masqueradesAsUndefinedHere(cell, x23) != (t == .neqNull)
      } else {
        r = t == .neqNull
      }
    }
  }
  canaryTrap()
  f.storeW(W.self, bs, pc, 1, boxBool(r))
  return .done
}

@inline(always)
func argumentCountW<W: OperandWidth>(_: W.Type, _ pc: UInt, _ cfr: CallFrame, _ x23: CodeBlockView,
                                     _ pb: BytecodePtr, _ numberTag: UInt64, _ bounds: LLIntBounds) -> P7 {
  let bs = pb.stream(bounds)
  let n = cfr.argumentCountU32 &- 1
  canaryTrap()
  cfr.open(x23, bounds).storeW(W.self, bs, pc, 1, UInt64(n) | numberTag)
  return .done
}

@inline(always)
func toPrimitiveW<W: OperandWidth>(_: W.Type, propertyKeyOrNumber: Bool, _ pc: UInt, _ cfr: CallFrame,
                                   _ x23: CodeBlockView, _ pb: BytecodePtr, _ numberTag: UInt64, _ notCellMask: NotCellMask, _ bounds: LLIntBounds) -> P7 {
  let bs = pb.stream(bounds)
  let f = cfr.open(x23, bounds)
  let v = f.operandW(W.self, bs, pc, 2)
  if propertyKeyOrNumber {
    if v & numberTag == 0 {
      guard v & notCellMask == 0 else { return .slow }
      let type = unsafe JSCellView(v, notCellMask).jsType
      guard type == LLINT_JSTYPE_STRING || type == LLINT_JSTYPE_SYMBOL else { return .slow }
    }
  } else if v & notCellMask == 0, unsafe JSCellView(v, notCellMask).jsType >= LLINT_JSTYPE_OBJECT {
    // A StringObject whose primitive is its string.
    guard let string = x23.globalObject.stringObjectPrimitive(unsafe JSCellView(v, notCellMask)) else { return .slow }
    f.storeW(W.self, bs, pc, 1, canaryValue(string, numberTag))
    return .done
  }
  f.storeW(W.self, bs, pc, 1, canaryValue(v, numberTag))
  return .done
}

@inline(always)
func checkTdzW<W: OperandWidth>(_: W.Type, _ pc: UInt, _ cfr: CallFrame, _ x23: CodeBlockView,
                                _ pb: BytecodePtr, _ bounds: LLIntBounds) -> P7 {
  let bs = pb.stream(bounds)
  guard _fastPath(cfr.open(x23, bounds).operandW(W.self, bs, pc, 1) != LLINT_JSVALUE_EMPTY) else { return .slow }
  canaryTrap()
  return .done
}

@inline(always)
func jneqPtrW<W: OperandWidth>(_: W.Type, _ pc: UInt, _ cfr: CallFrame, _ x23: CodeBlockView,
                               _ md: MetadataTable, _ pb: BytecodePtr, _ bounds: LLIntBounds) -> UInt? {
  let bs = pb.stream(bounds)
  let f = cfr.open(x23, bounds)
  let special = x23.constant(W.reg(bs, pc, 2) &- W.firstConstant)
  canaryTrap()
  if f.read(W.reg(bs, pc, 1)) == special { return pc &+ W.length(4) }
  md.profileByteMetadata(.jneqPtr, W.uns(bs, pc, 4)).store(MetadataPlainFields.profileByteFlag, 1)
  return jumpTargetW(W.self, true, k: 3, operands: 4, pc, bs)
}

@inline(always)
func eqNullJumpW<W: OperandWidth>(_: W.Type, jumpIfNull: Bool, _ pc: UInt, _ cfr: CallFrame, _ x23: CodeBlockView,
                                  _ pb: BytecodePtr, _ notCellMask: NotCellMask, _ bounds: LLIntBounds) -> UInt?? {
  let bs = pb.stream(bounds)
  let v = cfr.open(x23, bounds).operandW(W.self, bs, pc, 1)
  var isNull = false
  if v & notCellMask == 0 {
    let cell = unsafe JSCellView(v, notCellMask)
    if _slowPath(cell.typeFlags & LLINT_TYPE_FLAG_MASQUERADES_AS_UNDEFINED != 0) {
      isNull = masqueradesAsUndefinedHere(cell, x23)
    }
  } else {
    isNull = v & ~8 == LLINT_JSVALUE_NULL
  }
  canaryTrap()
  return .some(jumpTargetW(W.self, isNull == jumpIfNull, k: 2, operands: 2, pc, bs))
}

@inline(always)
func switchImmW<W: OperandWidth>(_: W.Type, _ pc: UInt, _ cfr: CallFrame, _ x23: CodeBlockView, _ x24: UnlinkedCodeBlockView,
                                 _ pb: BytecodePtr, _ numberTag: UInt64, _ bounds: LLIntBounds) -> UInt? {
  let bs = pb.stream(bounds)
  let v = cfr.open(x23, bounds).operandW(W.self, bs, pc, 2)
  guard let entry = x24.switchJumpTable(W.uns(bs, pc, 1)) else { return nil }
  canaryTrap()
  if _fastPath(v >= numberTag) {
    let off = entry.lookup(Int32(truncatingIfNeeded: v))
    return UInt(bitPattern: Int(bitPattern: pc) &+ Int(off))
  }
  if v & numberTag != 0 {
    let d = asDouble(v, numberTag)
    let iv = LLIntRegs.fjcvtzs(d)
    if Double(iv) == d {
      let off = entry.lookup(iv)
      return UInt(bitPattern: Int(bitPattern: pc) &+ Int(off))
    }
  }
  return UInt(bitPattern: Int(bitPattern: pc) &+ Int(entry.defaultOffset))
}

@unsafe @inline(always)
func instanceofW<W: OperandWidth>(_: W.Type, _ pc: UInt, _ cfr: CallFrame, _ x23: CodeBlockView,
                                  _ md: MetadataTable, _ pb: BytecodePtr, _ numberTag: UInt64,
                                  _ notCellMask: NotCellMask) -> UInt? {
  let bs = pb.stream(x23.unlinked)
  let f = cfr.open(x23)
  let ctor = f.operandW(W.self, bs, pc, 3)
  guard ctor & notCellMask == 0, unsafe JSCellView(ctor, notCellMask).jsType >= LLINT_JSTYPE_OBJECT else {
    return callSlowPath(slow_path_throw_static_error_from_instanceof, pc, cfr, pb)
  }
  canaryTrap()
  let meta = md.entry(8, W.uns(bs, pc, 7), size: LLINT_INSTANCEOF_METADATA_SIZE, align: 8)
  let temp = W.reg(bs, pc, 4)
  var hasInstance = getByIdModes(meta, unsafe JSCellView(ctor, notCellMask), numberTag)
  if _fastPath(hasInstance != 0) {
    md.profileValue(W.uns(bs, pc, 5), hasInstance)
    f.write(temp, hasInstance)
  } else if let v = x23.vm.megamorphicLoad(unsafe JSCellView(ctor, notCellMask), x23.vm.hasInstanceUID) {
    // A site that sees many constructors: ctor[Symbol.hasInstance] through
    // the megamorphic load cache, which the C++ slow path fills when the site's own cache misses.
#if LLINT_HAS_INSTANCE_NEG
    // Negative control: trap on a hit (a wrong hasInstance cannot show: undefined and the default function both
    // lead to OrdinaryHasInstance).
    LLIntRegs.trap()
#else
    hasInstance = v
#endif
    md.profileValue(W.uns(bs, pc, 5), hasInstance)
    f.write(temp, hasInstance)
  } else {
    guard callSlowPath(llint_slow_path_get_hasInstance_from_instanceof, pc, cfr, pb) != nil,
          !x23.vm.hasException else { return nil }
    hasInstance = f.valueW(W.self, temp)
  }
  return unsafe instanceofAfterHasInstanceW(W.self, hasInstance, ctor, meta, temp, pc, cfr, x23, md, pb, numberTag, notCellMask)
}

@unsafe @inline(always)
func instanceofAfterHasInstanceW<W: OperandWidth>(_: W.Type, _ hasInstance: UInt64, _ ctor: UInt64,
    _ meta: MetadataEntry, _ temp: Int, _ pc: UInt, _ cfr: CallFrame, _ x23: CodeBlockView,
    _ md: MetadataTable, _ pb: BytecodePtr, _ numberTag: UInt64, _ notCellMask: NotCellMask) -> UInt? {
  let bs = pb.stream(x23.unlinked)
  let f = cfr.open(x23)
  let ctorCell = unsafe JSCellView(ctor, notCellMask)
  if hasInstance != x23.globalObject.hasInstanceSymbolFunction
      || ctorCell.typeFlags & LLINT_TYPE_FLAG_IMPLEMENTS_DEFAULT_HAS_INSTANCE == 0 {
    return callSlowPath(slow_path_instanceof_custom_from_instanceof, pc, cfr, pb)
  }
  let v = f.operandW(W.self, bs, pc, 2)
  if unsafe v & notCellMask != 0 || JSCellView(v, notCellMask).jsType < LLINT_JSTYPE_OBJECT {
    f.storeW(W.self, bs, pc, 1, LLINT_JSVALUE_FALSE)
    return pc
  }
  var proto = getByIdModes(meta.instanceofPrototypeModeMetadata, ctorCell, numberTag)
  if _fastPath(proto != 0) {
    md.profileValue(W.uns(bs, pc, 6), proto)
    f.write(temp, proto)
  } else {
    guard callSlowPath(llint_slow_path_get_prototype_from_instanceof, pc, cfr, pb) != nil,
          !x23.vm.hasException else { return nil }
    proto = f.valueW(W.self, temp)
  }
  // JSObject::defaultHasInstance's prototype-chain walk inline (AssemblyHelpers::emitLoadPrototype per step):
  // an object without OverridesGetPrototype has its structure's stored prototype, or for poly proto inline slot 0.
  // A non-object prototype (the TypeError) and any object that overrides getPrototype (a Proxy) go to C++.
  if unsafe _fastPath(proto & notCellMask == 0 && JSCellView(proto, notCellMask).jsType >= LLINT_JSTYPE_OBJECT) {
    var o = unsafe JSCellView(v, notCellMask)
    while _fastPath(o.typeFlags & LLINT_TYPE_FLAG_OVERRIDES_GET_PROTOTYPE == 0) {
      var p = o.structure.prototype
      if p == 0 { p = o.firstInlineSlot }
#if LLINT_INSTANCEOF_NEG
      if p != proto, p & notCellMask == 0 { p = unsafe JSCellView(p, notCellMask).structure.prototype }  // negative control: skips a link
#endif
      if p == proto {
        f.storeW(W.self, bs, pc, 1, LLINT_JSVALUE_TRUE)
        return pc
      }
      if p & notCellMask != 0 {  // null: the end of the chain
        f.storeW(W.self, bs, pc, 1, LLINT_JSVALUE_FALSE)
        return pc
      }
      o = unsafe JSCellView(p, notCellMask)
    }
  }
  return callSlowPath(llint_slow_path_instanceof_from_instanceof, pc, cfr, pb)
}

@inline(always)
func setUpCallW<W: OperandWidth>(_: W.Type, _ pc: UInt, _ cfr: CallFrame, _ x23: CodeBlockView,
    _ md: MetadataTable, _ pb: BytecodePtr, _ notCellMask: NotCellMask, _ bounds: LLIntBounds, opcodeID: Int, metadataSize: UInt32,
    arrayProfile: Bool, calleeAt: UInt, argcAt: UInt, argvAt: UInt, metadataAt: UInt)
  -> (monomorphic: Bool, destination: CodeAddress, frame: CalleeFrameView, callLinkInfo: CallLinkInfoView) {
  let bs = pb.stream(bounds)
  let f = cfr.open(x23, bounds)
  let meta = md.entry(opcodeID, W.uns(bs, pc, metadataAt), size: metadataSize, align: 8)
  let frame = f.calleeFrame(argv: Int(W.uns(bs, pc, argvAt)))
  if arrayProfile {
    let thisVal = frame.thisValue
    if thisVal & notCellMask == 0 {
      unsafe meta.setCallArrayProfileStructure(unsafe JSCellView(thisVal, notCellMask).structureID)
    }
  }
  let callee = f.operandW(W.self, bs, pc, calleeAt)
  unsafe frame.setArgCountIncludingThis(W.uns(bs, pc, argcAt))
  cfr.storeCallSiteIndex(pc)
  unsafe frame.setCallee(callee)
  canaryTrap()
  return linkCallFrame(meta, frame, callee)
}
