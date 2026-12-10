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

// The rare paths of the opcode handlers: loop-hint OSR, traps, op_enter's slow case, the resolve / get / put scope
// rare cases, and op_ret / op_tail_call replacement, so no opcode needs its asm body.

enum RarePathCounter { static let loopNoEntry: Int32 = 0, loopEntry: Int32 = 1, traps: Int32 = 2, enterSlow: Int32 = 3,
  putToScopeC: Int32 = 4, retReplace: Int32 = 5, tailCallReplace: Int32 = 6, tailVarargsReplace: Int32 = 7,
  resolveSwift: Int32 = 8, resolveC: Int32 = 9, getSwift: Int32 = 10, getC: Int32 = 11, barrier: Int32 = 12,
  masquerader: Int32 = 13, putToScopeSwift: Int32 = 14 }
@inline(always)
func countRarePath(_ kind: Int32, _ widthBytes: UInt) {
#if LLINT_RARE_PATH_COUNT
  swift_llint_rare_path_count(kind &* 3 &+ Int32(truncatingIfNeeded: widthBytes &>> 1))
#endif
}

@inline(always)
func storeCallSiteIndex(_ cfr: CallFrame, _ pc: UInt) {
  cfr.storeCallSiteIndex(pc)
}

@inline(always)
func masqueradesAsUndefinedHere(_ cell: JSCellView, _ cb: CodeBlockView) -> Bool {
  countRarePath(RarePathCounter.masquerader, 1)
  return cell.structure.realmAddress == cb.globalObject.raw
}

@inline(always)
func epilogueReplace(_ pc: UInt, _ cfr: CallFrame, _ ucb: UnlinkedCodeBlockView, _ pb: BytecodePtr) -> Bool {
  ucb.bumpExecuteCounterUnchecked(10)
  return callSlowPath(llint_replace, pc, cfr, pb) != nil
}

@inline(always)
func retValueW<W: OperandWidth>(_: W.Type, _ pc: UInt, _ f: FrameSpan, _ bs: BytecodeStream,
                                _ numberTag: UInt64) -> UInt64 {
  var value = canaryValue(f.operandW(W.self, bs, pc, 1), numberTag)
#if LLINT_CANARY_FRAME
  if value == numberTag | 12345 { value = numberTag | 54321 }
#endif
  return value
}

@inline(always)
func varInjectionIntact(_ cb: CodeBlockView) -> Bool {
  cb.globalObject.varInjectionIntact
}

@inline(always)
func resolveScopeRareW<W: OperandWidth>(_: W.Type, _ pc: UInt, _ f: FrameSpan, _ bs: BytecodeStream,
                                        _ cb: CodeBlockView, _ md: MetadataTable) -> Bool {
  let meta = md.entry(30, W.uns(bs, pc, 6), size: LLINT_RESOLVE_SCOPE_METADATA_SIZE, align: 8)
  let type = meta.cachedStructureID
  guard type >= 6 && type <= 9 && varInjectionIntact(cb) else { countRarePath(RarePathCounter.resolveC, W.bytes); return false }
  var scope: UInt64
  if type == 9 {
    var depth = meta.resolveScopeDepthOrEpoch
    scope = f.read(W.reg(bs, pc, 2))
    while depth != 0 {
      scope = scopeChainCell(scope).nextScope
      depth &-= 1
    }
  } else {
    scope = meta.resolveScopeConstantScope
    if type == 6 && scopeChainCell(scope).globalLexicalBindingEpoch != meta.resolveScopeDepthOrEpoch {
      countRarePath(RarePathCounter.resolveC, W.bytes)
      return false
    }
  }
  countRarePath(RarePathCounter.resolveSwift, W.bytes)
  f.write(W.reg(bs, pc, 1), scope)
  return true
}

@inline(always)
func getFromScopeRareW<W: OperandWidth>(_: W.Type, _ pc: UInt, _ f: FrameSpan, _ bs: BytecodeStream,
    _ cb: CodeBlockView, _ md: MetadataTable, _ numberTag: UInt64) -> Bool {
  let meta = md.entry(31, W.uns(bs, pc, 8), size: LLINT_SCOPE_ACCESS_METADATA_SIZE, align: 8)
  let type = meta.cachedStructureID & 1023
  guard type == 3 || (type >= 6 && type <= 9) else { countRarePath(RarePathCounter.getC, W.bytes); return false }
  var v: UInt64 = 0
  if type == 3 {
    let scope = f.bytecodeCellOperand(W.reg(bs, pc, 2))
    v = scope.lexicalVar(meta.scopeAccessOperand)
  } else if type == 6 {
    let scope = f.bytecodeCellOperand(W.reg(bs, pc, 2))
    guard scope.structureID == meta.scopeAccessStructureOrWatchpoint else { countRarePath(RarePathCounter.getC, W.bytes); return false }
    v = scope.property(Int32(truncatingIfNeeded: meta.scopeAccessOperand))
  } else {
    guard varInjectionIntact(cb) else { countRarePath(RarePathCounter.getC, W.bytes); return false }
    if type == 9 {
      let scope = f.bytecodeCellOperand(W.reg(bs, pc, 2))
      v = scope.lexicalVar(meta.scopeAccessOperand)
    } else {
      v = meta.derefU64(at: LLINT_SCOPE_ACCESS_OPERAND)
      guard v != 0 else { countRarePath(RarePathCounter.getC, W.bytes); return false }
    }
  }
  countRarePath(RarePathCounter.getSwift, W.bytes)
  v = canaryValue(v, numberTag)
  md.profileValue(W.uns(bs, pc, 7), v)
  f.write(W.reg(bs, pc, 1), v)
  return true
}

@_silgen_name("swift_llint_loop_hint_osr")
@convention(preserve: "x19-x24,d8-d15")
@inline(never)
func llintLoopHintOSR(_ md: MetadataTable, _ pb: BytecodePtr, _ numberTag: UInt64, _ notCellMask: UInt64,
    _ pc: UInt, _ cfr: CallFrame, _ table: DispatchTable, _ x23: CodeBlockView, _ x24: UnlinkedCodeBlockView) {
  x24.bumpExecuteCounterUnchecked(1)
  storeCallSiteIndex(cfr, pc)
  let r = llint_loop_osr(cfr.cPtr, pb.cPtr(at: pc))
  if r.first != 0 {
    countRarePath(RarePathCounter.loopEntry, 1)
    become llintEnterJITAtLoop(md, pb, numberTag, notCellMask, r.first, cfr, table, x23, UnlinkedCodeBlockView.carrying(stackPointer: r.second))
  }
  countRarePath(RarePathCounter.loopNoEntry, 1)
  let rb = LLIntBounds(x23, x24)
  let next = pc &+ 1
  become table[pb.stream(rb).u8(next)](md, pb, numberTag, notCellMask, next, cfr, table, x23, x24, rb)
}

@_silgen_name("swift_llint_handle_traps")
@convention(preserve: "x19-x24,d8-d15")
@inline(never)
func llintHandleTraps(_ md: MetadataTable, _ pb: BytecodePtr, _ numberTag: UInt64, _ notCellMask: UInt64,
    _ pc: UInt, _ cfr: CallFrame, _ table: DispatchTable, _ x23: CodeBlockView, _ x24: UnlinkedCodeBlockView) {
  countRarePath(RarePathCounter.traps, 1)
  storeCallSiteIndex(cfr, pc)
  let r = llint_slow_path_handle_traps(cfr.cPtr, pb.cPtr(at: pc))
  if r.first != 0 { become llintThrow(md, pb, numberTag, notCellMask, pc, cfr, table, x23, x24) }
  let rb = LLIntBounds(x23, x24)
  let next = pc &+ 1
  become table[pb.stream(rb).u8(next)](md, pb, numberTag, notCellMask, next, cfr, table, x23, x24, rb)
}

@_silgen_name("swift_llint_enter_slow")
@convention(preserve: "x19-x24,d8-d15")
@inline(never)
func llintEnterSlow(_ md: MetadataTable, _ pb: BytecodePtr, _ numberTag: UInt64, _ notCellMask: UInt64,
    _ pc: UInt, _ cfr: CallFrame, _ table: DispatchTable, _ x23: CodeBlockView, _ x24: UnlinkedCodeBlockView) {
  countRarePath(RarePathCounter.enterSlow, 1)
  guard let p = callSlowPath(slow_path_enter, pc, cfr, pb) else { become llintThrow(md, pb, numberTag, notCellMask, pc, cfr, table, x23, x24) }
  if x23.vm.trapBits & 31 != 0 {
    become llintHandleTraps(md, pb, numberTag, notCellMask, p, cfr, table, x23, x24)
  }
  let rb = LLIntBounds(x23, x24)
  let next = p &+ 1
  become table[pb.stream(rb).u8(next)](md, pb, numberTag, notCellMask, next, cfr, table, x23, x24, rb)
}

@_silgen_name("swift_llint_put_to_scope_rare")
@convention(preserve: "x19-x24,d8-d15")
@inline(never)
func llintPutToScopeRare(_ md: MetadataTable, _ pb: BytecodePtr, _ numberTag: UInt64, _ notCellMask: UInt64,
    _ pc: UInt, _ cfr: CallFrame, _ table: DispatchTable, _ x23: CodeBlockView, _ x24: UnlinkedCodeBlockView) {
  let rb0 = LLIntBounds(x23, x24)
  let bs = pb.stream(rb0)
  let f = cfr.open(x23, rb0)
  let w = bs.bytes4(pc, 0) // opcode, scope, var, value
  let meta = md.entry(32, UInt32(bs.u8(pc &+ 7)), size: LLINT_SCOPE_ACCESS_METADATA_SIZE, align: 8)
  let info = meta.cachedStructureID
  let type = info & 1023
  var barrierCell: JSCellView? = nil
  if type >= 6 && type <= 9 && (type == 6 || varInjectionIntact(x23)) {
    let v = canaryValue(f.value(sbyte(w, 3)), numberTag)
    if type == 9 {
      let scope = f.bytecodeCellOperand(sbyte(w, 1))
      scope.setLexicalVar(meta.scopeAccessOperand, v)
      barrierCell = scope
    } else if type == 6 {
      let scope = f.bytecodeCellOperand(sbyte(w, 1))
      if scope.structureID == meta.scopeAccessStructureOrWatchpoint {
        scope.setProperty(Int32(truncatingIfNeeded: meta.scopeAccessOperand), v)
        barrierCell = scope
      }
    } else {
      let globalObject = x23.globalObject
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
    if let cell = barrierCell {
      countRarePath(RarePathCounter.putToScopeSwift, 1)
      if v & notCellMask == 0 && v != 0 && cell.isBlackAfterFence {
        cfr.writeBarrier(cell)
      }
      let rb1 = LLIntBounds(x23, x24)
      let next = pc &+ 8
      become table[pb.stream(rb1).u8(next)](md, pb, numberTag, notCellMask, next, cfr, table, x23, x24, rb1)
    }
  }
  countRarePath(RarePathCounter.putToScopeC, 1)
  let fn: SlowPath = type == 5 ? slow_path_throw_strict_mode_readonly_property_write_error : llint_slow_path_put_to_scope
  guard let p = callSlowPath(fn, pc, cfr, pb) else { become llintThrow(md, pb, numberTag, notCellMask, pc, cfr, table, x23, x24) }
  let rb2 = LLIntBounds(x23, x24)
  let next = p &+ 8
  become table[pb.stream(rb2).u8(next)](md, pb, numberTag, notCellMask, next, cfr, table, x23, x24, rb2)
}
