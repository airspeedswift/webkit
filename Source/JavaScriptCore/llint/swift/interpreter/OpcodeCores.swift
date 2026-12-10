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

// Width-generic opcode bodies (narrow / wide16 / wide32) for the opcodes not in the other handler filet, and op_catch.
// scripts/generate-entries.py expands them into generated/OpcodeWideEntries.swift.

enum OpcodeOutcome { case done, slow, barrier, rare }

// ---------------------------------------------------------------------------
// (a) Wide forms of the narrow-only opcodes.

@inline(always)
func incDecW<W: OperandWidth>(_: W.Type, _ delta: Int32, _ pc: UInt, _ f: FrameSpan, _ bs: BytecodeStream,
                              _ ucb: UnlinkedCodeBlockView, _ numberTag: UInt64) -> OpcodeOutcome {
  let slot = W.reg(bs, pc, 1)
  let v = f.read(slot)
  guard _fastPath(v >= numberTag) else { return .slow }
  let (r, o) = Int32(truncatingIfNeeded: v).addingReportingOverflow(delta)
  guard _fastPath(!o) else { return .slow }
  f.write(slot, canaryValue(boxInt32(r, numberTag), numberTag))
  ucb.orUnaryProfile(Int(W.uns(bs, pc, 2)), 64)
  return .done
}

@inline(always)
func loopHintW(_ ucb: UnlinkedCodeBlockView) -> OpcodeOutcome {
  ucb.tryBumpExecuteCounter(1) ? .done : .rare
}

@inline(always)
func checkTrapsW(_ cb: CodeBlockView) -> OpcodeOutcome {
  cb.vm.trapBits & 31 == 0 ? .done : .rare
}

@inline(always)
func loopOSRW(_ pc: UInt, _ cfr: CallFrame, _ ucb: UnlinkedCodeBlockView,
              _ pb: BytecodePtr) -> (target: UInt, sp: UInt)? {
  ucb.bumpExecuteCounterUnchecked(1)
  storeCallSiteIndex(cfr, pc)
  let r = llint_loop_osr(cfr.cPtr, pb.cPtr(at: pc))
  guard r.first != 0 else { return nil }
  return (r.first, r.second)
}

@inline(always)
func toThisW<W: OperandWidth>(_: W.Type, _ pc: UInt, _ f: FrameSpan, _ bs: BytecodeStream,
                              _ md: MetadataTable, _ notCellMask: UInt64) -> OpcodeOutcome {
  let v = f.read(W.reg(bs, pc, 1))
  guard _fastPath(v & notCellMask == 0) else { return .slow }
  let cell = JSCellView(v, notCellMask)
  let meta = md.entry(47, W.uns(bs, pc, 4), size: LLINT_TO_THIS_METADATA_SIZE, align: 4)
  if _fastPath(cell.structureID == meta.cachedStructureID) {
    canaryTrap()
    return .done
  }
  let type = cell.jsType
  if meta.toThisStatus == 1
      && type >= LLINT_JSTYPE_OBJECT
      && type &- LLINT_JSTYPE_FIRST_SCOPE > LLINT_JSTYPE_SCOPE_SPAN {
    md.profileValue(W.uns(bs, pc, 3), v)
    return .done
  }
  return .slow
}

@inline(always)
func strictEqW<W: OperandWidth>(_: W.Type, negated: Bool, _ pc: UInt, _ f: FrameSpan, _ bs: BytecodeStream,
                                _ numberTag: UInt64, _ notCellMask: UInt64) -> OpcodeOutcome {
  guard let r = strictEqual(f.operandW(W.self, bs, pc, 2), f.operandW(W.self, bs, pc, 3), numberTag,
                            notCellMask) else { return .slow }
  f.storeW(W.self, bs, pc, 1, boxBool(r != negated))
  return .done
}

@inline(always)
func eqW<W: OperandWidth>(_: W.Type, negated: Bool, _ pc: UInt, _ f: FrameSpan, _ bs: BytecodeStream,
                          _ numberTag: UInt64) -> OpcodeOutcome {
  let lhs = f.operandW(W.self, bs, pc, 2)
  let rhs = f.operandW(W.self, bs, pc, 3)
  guard _fastPath(lhs >= numberTag), _fastPath(rhs >= numberTag) else { return .slow }
  var r = UInt32(truncatingIfNeeded: lhs) == UInt32(truncatingIfNeeded: rhs)
  if canaryValue(lhs, numberTag) != lhs { r = !r }
  f.storeW(W.self, bs, pc, 1, boxBool(r != negated))
  return .done
}

@inline(always)
func toNumericW<W: OperandWidth>(_: W.Type, _ pc: UInt, _ f: FrameSpan, _ bs: BytecodeStream,
                                 _ ucb: UnlinkedCodeBlockView, _ numberTag: UInt64) -> OpcodeOutcome {
  let v = f.operandW(W.self, bs, pc, 2)
  if _slowPath(v < numberTag) {
    guard v & numberTag != 0 else { return .slow }
    ucb.orUnaryProfile(Int(W.uns(bs, pc, 3)), 128)
  }
  f.storeW(W.self, bs, pc, 1, canaryValue(v, numberTag))
  return .done
}

@inline(always)
func divW<W: OperandWidth>(_: W.Type, _ pc: UInt, _ f: FrameSpan, _ bs: BytecodeStream,
                           _ ucb: UnlinkedCodeBlockView, _ numberTag: UInt64) -> OpcodeOutcome {
  let lhs = f.operandW(W.self, bs, pc, 2)
  let rhs = f.operandW(W.self, bs, pc, 3)
  guard _fastPath(lhs & numberTag != 0), _fastPath(rhs & numberTag != 0) else { return .slow }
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
    ucb.orBinaryProfile(Int(W.uns(bs, pc, 4)), bits)
    result = boxDouble(q, numberTag)
  }
  f.storeW(W.self, bs, pc, 1, canaryValue(result, numberTag))
  return .done
}

@inline(always)
func modW<W: OperandWidth>(_: W.Type, _ pc: UInt, _ f: FrameSpan, _ bs: BytecodeStream,
                           _ numberTag: UInt64) -> OpcodeOutcome {
  let lhs = f.operandW(W.self, bs, pc, 2)
  let rhs = f.operandW(W.self, bs, pc, 3)
  guard _fastPath(lhs >= numberTag), _fastPath(rhs >= numberTag) else { return .slow }
  let a = Int64(Int32(truncatingIfNeeded: lhs))
  let b = Int64(Int32(truncatingIfNeeded: rhs))
  guard _fastPath(b != 0) else { return .slow }
  let r = a % b
  guard _fastPath(r != 0 || a >= 0) else { return .slow }
  f.storeW(W.self, bs, pc, 1, canaryValue(boxInt32(Int32(truncatingIfNeeded: r), numberTag), numberTag))
  return .done
}

@inline(always)
func unsignedW<W: OperandWidth>(_: W.Type, _ pc: UInt, _ f: FrameSpan, _ bs: BytecodeStream,
                                _ numberTag: UInt64) -> OpcodeOutcome {
  let v = f.operandW(W.self, bs, pc, 2)
  guard _fastPath(Int32(truncatingIfNeeded: v) >= 0) else { return .rare }
  f.storeW(W.self, bs, pc, 1, canaryValue(v, numberTag))
  return .done
}

@inline(always)
func unsignedRareW<W: OperandWidth>(_: W.Type, _ pc: UInt, _ f: FrameSpan, _ bs: BytecodeStream,
                                    _ ucb: UnlinkedCodeBlockView, _ numberTag: UInt64) -> Bool {
  let v = f.operandW(W.self, bs, pc, 2)
  guard _fastPath(v >= numberTag) else { return false }
  canaryTrap()
  ucb.orUnaryProfile(Int(W.uns(bs, pc, 3)), 0x0B)
  f.storeW(W.self, bs, pc, 1, canaryValue(boxDouble(Double(UInt32(truncatingIfNeeded: v)), numberTag), numberTag))
  return true
}

@inline(always)
func undefinedOrNullJumpW<W: OperandWidth>(_: W.Type, negated: Bool, _ pc: UInt, _ f: FrameSpan,
                                           _ bs: BytecodeStream) -> UInt? {
  let v = f.operandW(W.self, bs, pc, 1)
  canaryTrap()
  return jumpTargetW(W.self, (v & ~8 == 2) != negated, k: 2, operands: 2, pc, bs)
}

@inline(always)
func getLengthW<W: OperandWidth>(_: W.Type, _ pc: UInt, _ f: FrameSpan, _ bs: BytecodeStream,
                                 _ md: MetadataTable, _ numberTag: UInt64, _ notCellMask: UInt64) -> OpcodeOutcome {
  let base = f.operandW(W.self, bs, pc, 2)
  guard _fastPath(base & notCellMask == 0) else { return .slow }
  let cell = JSCellView(base, notCellMask)
  let sid = cell.structureID
  let meta = md.entry(23, W.uns(bs, pc, 4), size: LLINT_GET_LENGTH_METADATA_SIZE, align: 8)
  meta.setGetLengthArrayProfileStructure(sid)
  guard let v = getLengthFast(meta, cell, sid, numberTag) else { return .slow }
  md.profileValue(W.uns(bs, pc, 3), v)
  f.storeW(W.self, bs, pc, 1, v)
  return .done
}

@inline(always)
func putByValW<W: OperandWidth>(_: W.Type, direct: Bool, _ pc: UInt, _ f: FrameSpan, _ bs: BytecodeStream,
                                _ md: MetadataTable, _ numberTag: UInt64, _ notCellMask: UInt64) -> OpcodeOutcome {
  let base = f.operandW(W.self, bs, pc, 1)
  guard _fastPath(base & notCellMask == 0) else { return .slow }
  let meta = md.entry(direct ? 41 : 40, W.uns(bs, pc, 5), size: LLINT_ARRAY_PROFILE_METADATA_SIZE, align: 4)
  let cell = JSCellView(base, notCellMask)
  meta.setLastSeenStructureID(cell.structureID)
  let property = f.operandW(W.self, bs, pc, 2)
  guard _fastPath(property >= numberTag) else { return .slow }
  return putByValStore(cell, UInt32(truncatingIfNeeded: property), f.operandW(W.self, bs, pc, 3), meta,
                       direct: direct, numberTag, notCellMask)
}

@inline(always)
func putToScopeW<W: OperandWidth>(_: W.Type, _ pc: UInt, _ f: FrameSpan, _ bs: BytecodeStream, _ cb: CodeBlockView,
                                  _ md: MetadataTable, _ numberTag: UInt64, _ notCellMask: UInt64) -> OpcodeOutcome {
  let meta = md.entry(32, W.uns(bs, pc, 7), size: LLINT_SCOPE_ACCESS_METADATA_SIZE, align: 8)
  let info = meta.cachedStructureID
  let type = info & 1023
  guard type <= 4 else { return .rare }
  let v = canaryValue(f.operandW(W.self, bs, pc, 3), numberTag)
  let barrierCell: JSCellView
  if type >= 3 {
    let scope = f.bytecodeCellOperand(W.reg(bs, pc, 1))
    if type == 4 && !meta.inlineWatchpointAllowsWrite(at: LLINT_SCOPE_ACCESS_STRUCTURE_OR_WATCHPOINT) { return .slow }
    scope.setLexicalVar(meta.scopeAccessOperand, v)
    barrierCell = scope
  } else if type == 0 {
    let scope = f.bytecodeCellOperand(W.reg(bs, pc, 1))
    guard scope.structureID == meta.scopeAccessStructureOrWatchpoint else { return .slow }
    scope.setProperty(Int32(truncatingIfNeeded: meta.scopeAccessOperand), v)
    barrierCell = scope
  } else {
    let globalObject = cb.globalObject
    if type == 1 {
      if globalObject.varReadOnlyInvalidated { return .slow }
      barrierCell = globalObject.asCell
    } else {
      if (info & 0xffc00) &>> 10 >= 2 && meta.derefU64(at: LLINT_SCOPE_ACCESS_OPERAND) == 0 { return .slow }
      barrierCell = globalObject.globalLexicalEnvironment
    }
    guard meta.inlineWatchpointAllowsWrite(at: LLINT_SCOPE_ACCESS_STRUCTURE_OR_WATCHPOINT) else { return .slow }
    meta.storeDerefU64(at: LLINT_SCOPE_ACCESS_OPERAND, v)
  }
  if v & notCellMask == 0 && v != 0 && _slowPath(barrierCell.isBlackAfterFence) {
    return .barrier
  }
  return .done
}

@inline(always)
func putToScopeBarrierCellW<W: OperandWidth>(_: W.Type, _ pc: UInt, _ f: FrameSpan, _ bs: BytecodeStream,
                                             _ cb: CodeBlockView, _ md: MetadataTable) -> JSCellView {
  let meta = md.entry(32, W.uns(bs, pc, 7), size: LLINT_SCOPE_ACCESS_METADATA_SIZE, align: 8)
  let type = meta.cachedStructureID & 1023
  if type == 1 || type == 2 {
    let globalObject = cb.globalObject
    return type == 1 ? globalObject.asCell : globalObject.globalLexicalEnvironment
  }
  return f.bytecodeCellOperand(W.reg(bs, pc, 1))
}

@inline(always)
func putToScopeRareW<W: OperandWidth>(_: W.Type, _ pc: UInt, _ cfr: CallFrame, _ f: FrameSpan, _ bs: BytecodeStream,
                                      _ cb: CodeBlockView, _ md: MetadataTable, _ numberTag: UInt64,
                                      _ notCellMask: UInt64) -> Bool {
  let meta = md.entry(32, W.uns(bs, pc, 7), size: LLINT_SCOPE_ACCESS_METADATA_SIZE, align: 8)
  let info = meta.cachedStructureID
  let type = info & 1023
  guard type >= 6 && type <= 9 && (type == 6 || varInjectionIntact(cb)) else { return false }
  let v = canaryValue(f.operandW(W.self, bs, pc, 3), numberTag)
  var barrierCell: JSCellView? = nil
  if type == 9 {
    let scope = f.bytecodeCellOperand(W.reg(bs, pc, 1))
    scope.setLexicalVar(meta.scopeAccessOperand, v)
    barrierCell = scope
  } else if type == 6 {
    let scope = f.bytecodeCellOperand(W.reg(bs, pc, 1))
    if scope.structureID == meta.scopeAccessStructureOrWatchpoint {
      scope.setProperty(Int32(truncatingIfNeeded: meta.scopeAccessOperand), v)
      barrierCell = scope
    }
  } else {
    let globalObject = cb.globalObject
    let ok: Bool
    if type == 7 {
      ok = !globalObject.varReadOnlyInvalidated
    } else {
      ok = !((info & 0xffc00) &>> 10 >= 2 && meta.derefU64(at: LLINT_SCOPE_ACCESS_OPERAND) == 0)
    }
    if ok && meta.inlineWatchpointAllowsWrite(at: LLINT_SCOPE_ACCESS_STRUCTURE_OR_WATCHPOINT) {
      meta.storeDerefU64(at: LLINT_SCOPE_ACCESS_OPERAND, v)
      barrierCell = type == 7 ? globalObject.asCell : globalObject.globalLexicalEnvironment
    }
  }
  guard let cell = barrierCell else { return false }
  if v & notCellMask == 0 && v != 0 && cell.isBlackAfterFence {
    cfr.writeBarrier(cell)
  }
  return true
}

@inline(always)
func putToScopeCPathW<W: OperandWidth>(_: W.Type, _ pc: UInt, _ bs: BytecodeStream, _ md: MetadataTable) -> SlowPath {
  let meta = md.entry(32, W.uns(bs, pc, 7), size: LLINT_SCOPE_ACCESS_METADATA_SIZE, align: 8)
  return meta.cachedStructureID & 1023 == 5 ? slow_path_throw_strict_mode_readonly_property_write_error
                                : llint_slow_path_put_to_scope
}

// ---------------------------------------------------------------------------
// (b) The remaining opcodes, at all three widths.

@inline(always)
func belowW<W: OperandWidth>(_: W.Type, orEqual: Bool, _ pc: UInt, _ f: FrameSpan, _ bs: BytecodeStream) -> OpcodeOutcome {
  let a = UInt32(truncatingIfNeeded: f.operandW(W.self, bs, pc, 2))
  let b = UInt32(truncatingIfNeeded: f.operandW(W.self, bs, pc, 3))
  f.storeW(W.self, bs, pc, 1, boxBool(orEqual ? a <= b : a < b))
  return .done
}

@inline(always)
func jbelowW<W: OperandWidth>(_: W.Type, orEqual: Bool, _ pc: UInt, _ f: FrameSpan, _ bs: BytecodeStream) -> UInt? {
  let a = UInt32(truncatingIfNeeded: f.operandW(W.self, bs, pc, 1))
  let b = UInt32(truncatingIfNeeded: f.operandW(W.self, bs, pc, 2))
  return jumpTargetW(W.self, orEqual ? a <= b : a < b, k: 3, operands: 3, pc, bs)
}

@inline(always)
func getScopeW<W: OperandWidth>(_: W.Type, _ pc: UInt, _ cfr: CallFrame, _ f: FrameSpan, _ bs: BytecodeStream) -> OpcodeOutcome {
  f.storeW(W.self, bs, pc, 1, cfr.calleeCell.calleeScope)
  return .done
}

@inline(always)
func hasStructureWithFlagsW<W: OperandWidth>(_: W.Type, _ pc: UInt, _ f: FrameSpan, _ bs: BytecodeStream) -> OpcodeOutcome {
  let cell = JSCellView(f.operandW(W.self, bs, pc, 2), LLINT_JSVALUE_NOT_CELL_MASK)
  f.storeW(W.self, bs, pc, 1, boxBool(cell.structure.bitField & W.uns(bs, pc, 3) != 0))
  return .done
}

@inline(always)
func toPropertyKeyW<W: OperandWidth>(_: W.Type, _ pc: UInt, _ f: FrameSpan, _ bs: BytecodeStream,
                                     _ notCellMask: UInt64) -> OpcodeOutcome {
  let v = f.operandW(W.self, bs, pc, 2)
  guard _fastPath(v & notCellMask == 0) else { return .slow }
  let type = JSCellView(v, notCellMask).jsType
  guard type == LLINT_JSTYPE_SYMBOL || type == LLINT_JSTYPE_STRING else { return .slow }
  f.storeW(W.self, bs, pc, 1, v)
  return .done
}

@inline(always)
func powW<W: OperandWidth>(_: W.Type, _ pc: UInt, _ f: FrameSpan, _ bs: BytecodeStream,
                           _ numberTag: UInt64) -> OpcodeOutcome {
  let rhs = f.operandW(W.self, bs, pc, 3)
  guard rhs >= numberTag else { return .slow }
  let lhs = f.operandW(W.self, bs, pc, 2)
  var e = Int32(truncatingIfNeeded: rhs)
  guard e >= 0 && e <= 1000 else { return .slow }
  var x: Double
  if lhs >= numberTag {
    x = Double(Int32(truncatingIfNeeded: lhs))
  } else {
    guard lhs & numberTag != 0 else { return .slow }
    x = asDouble(lhs, numberTag)
  }
  var r: Double = 1
  repeat {
    if e & 1 != 0 { r = r * x }
    x = x * x
    e = e &>> 1
  } while e != 0
  f.storeW(W.self, bs, pc, 1, canaryValue(boxDouble(r, numberTag), numberTag))
  return .done
}

@inline(always)
func debugW(_ cb: CodeBlockView) -> OpcodeOutcome {
  cb.debuggerRequests == 0 ? .done : .slow
}

@inline(always)
func superSamplerW(_ delta: UInt32) -> OpcodeOutcome {
  swift_llint_bump_super_sampler(delta)
  return .done
}

@inline(always)
func profileControlFlowW<W: OperandWidth>(_: W.Type, _ pc: UInt, _ bs: BytecodeStream, _ md: MetadataTable) -> OpcodeOutcome {
  md.entry(25, W.uns(bs, pc, 2), size: 8, align: 8).bumpBasicBlockCount()
  return .done
}

@inline(always)
func profileTypeW<W: OperandWidth>(_: W.Type, _ pc: UInt, _ f: FrameSpan, _ bs: BytecodeStream, _ cb: CodeBlockView,
                                   _ md: MetadataTable, _ notCellMask: UInt64) -> OpcodeOutcome {
  let v = f.operandW(W.self, bs, pc, 1)
  guard v != 0 else { return .done }
#if LLINT_PROFILE_TYPE_NEG
  let logged = v & notCellMask == 0 ? v : LLINT_JSVALUE_UNDEFINED
#else
  let logged = v
#endif
  let location = md.entry(24, W.uns(bs, pc, 6), size: 8, align: 8).profileTypeLocation
  let sid: UInt32 = v & notCellMask == 0 ? JSCellView(v, notCellMask).structureID : 0
  return cb.vm.appendTypeProfileEntry(loggedValue: logged, location: location, structureID: sid) ? .slow : .done
}

@inline(always)
func shadowChickenW<W: OperandWidth>(_: W.Type, tail: Bool, _ pc: UInt, _ cfr: CallFrame, _ f: FrameSpan,
                                     _ bs: BytecodeStream, _ cb: CodeBlockView) -> OpcodeOutcome {
  let scopeIdx = tail ? W.reg(bs, pc, 2) : W.reg(bs, pc, 1)
  let thisIdx = tail ? W.reg(bs, pc, 1) : 0
  return cb.vm.logShadowChicken(tail: tail, cfr: cfr, f: f, bs: bs, pc: pc, scopeIdx: scopeIdx, thisIdx: thisIdx) ? .done : .slow
}

@inline(always)
func getByIdDirectW<W: OperandWidth>(_: W.Type, _ pc: UInt, _ f: FrameSpan, _ bs: BytecodeStream,
                                     _ md: MetadataTable, _ numberTag: UInt64, _ notCellMask: UInt64) -> OpcodeOutcome {
  let meta = md.entry(49, W.uns(bs, pc, 5), size: LLINT_GET_BY_ID_DIRECT_METADATA_SIZE, align: 4)
  let base = f.operandW(W.self, bs, pc, 2)
  guard _fastPath(base & notCellMask == 0) else { return .slow }
  let cell = JSCellView(base, notCellMask)
  guard _fastPath(cell.structureID == meta.cachedStructureID) else { return .slow }
  let v = canaryValue(cell.property(meta.getByIdDirectOffset), numberTag)
  md.profileValue(W.uns(bs, pc, 4), v)
  f.storeW(W.self, bs, pc, 1, v)
  return .done
}

@inline(always)
func getPrivateNameW<W: OperandWidth>(_: W.Type, _ pc: UInt, _ f: FrameSpan, _ bs: BytecodeStream,
                                      _ md: MetadataTable, _ numberTag: UInt64, _ notCellMask: UInt64) -> OpcodeOutcome {
  let meta = md.entry(37, W.uns(bs, pc, 5), size: LLINT_GET_PRIVATE_NAME_METADATA_SIZE, align: 8)
  guard meta.getPrivateNameProperty == f.operandW(W.self, bs, pc, 3) else { return .slow }
  let base = f.operandW(W.self, bs, pc, 2)
  guard base & notCellMask == 0 else { return .slow }
  let cell = JSCellView(base, notCellMask)
  guard cell.structureID == meta.cachedStructureID else { return .slow }
  let v = canaryValue(cell.property(meta.getPrivateNameOffset), numberTag)
  md.profileValue(W.uns(bs, pc, 4), v)
  f.storeW(W.self, bs, pc, 1, v)
  return .done
}

@inline(always)
func putPrivateNameW<W: OperandWidth>(_: W.Type, _ pc: UInt, _ f: FrameSpan, _ bs: BytecodeStream,
                                      _ md: MetadataTable, _ numberTag: UInt64, _ notCellMask: UInt64) -> OpcodeOutcome {
  let base = f.operandW(W.self, bs, pc, 1)
  guard base & notCellMask == 0 else { return .slow }
  let property = f.operandW(W.self, bs, pc, 2)
  guard property & notCellMask == 0 else { return .slow }
  let meta = md.entry(36, W.uns(bs, pc, 5), size: LLINT_PUT_PRIVATE_NAME_METADATA_SIZE, align: 8)
  let cell = JSCellView(base, notCellMask)
  guard meta.putPrivateNameOldStructureID == cell.structureID else { return .slow }
  guard meta.putPrivateNameProperty == property else { return .slow }
  let newStructure = meta.putPrivateNameNewStructureID
  let transition = newStructure != 0
  if transition { cell.setStructureID(newStructure) }
  let v = canaryValue(f.operandW(W.self, bs, pc, 3), numberTag)
  cell.setProperty(meta.putPrivateNameOffset, v)
  if transition || (v & notCellMask == 0 && v != 0) {
    if _slowPath(cell.isBlackAfterFence) { return .barrier }
  }
  return .done
}

@inline(always)
func setPrivateBrandW<W: OperandWidth>(_: W.Type, _ pc: UInt, _ f: FrameSpan, _ bs: BytecodeStream,
                                       _ md: MetadataTable, _ notCellMask: UInt64) -> OpcodeOutcome {
  let base = f.operandW(W.self, bs, pc, 1)
  guard base & notCellMask == 0 else { return .slow }
  let brand = f.operandW(W.self, bs, pc, 2)
  guard brand & notCellMask == 0 else { return .slow }
  let meta = md.entry(9, W.uns(bs, pc, 3), size: LLINT_PRIVATE_BRAND_METADATA_SIZE, align: 8)
  let cell = JSCellView(base, notCellMask)
  guard meta.cachedStructureID == cell.structureID else { return .slow }
  guard meta.privateBrand == brand else { return .slow }
  cell.setStructureID(meta.setPrivateBrandNewStructureID)
  return _slowPath(cell.isBlackAfterFence) ? .barrier : .done
}

@inline(always)
func checkPrivateBrandW<W: OperandWidth>(_: W.Type, _ pc: UInt, _ f: FrameSpan, _ bs: BytecodeStream,
                                         _ md: MetadataTable, _ notCellMask: UInt64) -> OpcodeOutcome {
  let meta = md.entry(10, W.uns(bs, pc, 3), size: LLINT_PRIVATE_BRAND_METADATA_SIZE, align: 8)
  let base = f.operandW(W.self, bs, pc, 1)
  guard base & notCellMask == 0 else { return .slow }
  let brand = f.operandW(W.self, bs, pc, 2)
  guard brand & notCellMask == 0 else { return .slow }
  guard meta.privateBrand == brand else { return .slow }
  guard meta.cachedStructureID == JSCellView(base, notCellMask).structureID else { return .slow }
  return .done
}

// ---------------------------------------------------------------------------
// (c) op_catch: exception +1, thrownValue +2, metadataID +3.
@inline(always)
func catchW<W: OperandWidth>(_: W.Type, _ pc: UInt, _ cfr: CallFrame, _ cb: CodeBlockView, _ ucb: UnlinkedCodeBlockView,
                             _ pb: BytecodePtr) -> UInt? {
  let s = llint_slow_path_retrieve_and_clear_exception_if_catchable(cfr.cPtr, pb.cPtr(at: pc))
  if _slowPath(s.exception == ~0 || s.exception == 0) { return nil }
  let p = pb.offset(of: s.pc)
  let bs = pb.stream(ucb)
  let f = cfr.open(cb)
  f.storeW(W.self, bs, p, 1, UInt64(s.exception))
  f.storeW(W.self, bs, p, 2, caughtExceptionCell(s.exception).exceptionValue)
  guard let q = callSlowPath(llint_slow_path_profile_catch, p, cfr, pb) else { return nil }
  return q &+ W.length(3)
}
