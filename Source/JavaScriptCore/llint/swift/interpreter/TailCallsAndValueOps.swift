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

// op_tail_call and the remaining width-generic value, enumerator and iterator helpers.

// ---------------------------------------------------------------------------
// op_tail_call and remaining generic value/enumerator/iterator ops.

@_silgen_name("swift_llint_tail_call_tail")
@convention(preserve: "x19-x24,d8-d15")
@_semantics("experimental.fp_lr_are_data")
@inline(never)
func llintTailCallTail(_ pb: BytecodePtr, _ callee: UInt64, _ linked: UInt64, _ x2: UInt,
    _ destination: UInt, _ cfr: CallFrame, _ callerFrame: TailPtr, _ sp: UInt, _ returnPC: TailPtr) {
#if LLINT_PROBE_TAIL_CALL_TAIL
  if callee != 1 { LLIntRegs.trap() }
#endif
  let r = tailCallSavedRegisters(cfr)
  unsafe tailCallLeaveFrame(callerFrame, returnPC, sp)
  let jump = unsafe llintAsTailCallTarget(destination)
  become jump(r.0, r.1, r.2, r.3,
      UInt(callee), UInt(linked), x2, 0, 0, destination)
}

struct TailCall {
  var destination: UInt, sp: UInt, x2: UInt, callee: UInt64, linked: UInt64
  var callerFrame: TailPtr, returnPC: TailPtr
  var copy: Bool, src: CallFrame, end: CallFrame
}

@inline(always)
func tailSizes(_ cfr: CallFrame, _ x23: CodeBlockView, _ argc: UInt32) -> (old: UInt32, n: UInt32) {
  var oldArgs = cfr.argumentCountIncludingThis
  let numParameters = x23.numParametersInt32
  if numParameters > oldArgs { oldArgs = numParameters }
  return ((UInt32(bitPattern: oldArgs) &* 8 &+ 0x37) & ~15, ((argc &* 8 &+ 0x37) & ~15) &- 16)
}

@inline(always)
@unsafe func tailSlide(_ cfr: CallFrame, _ frame: CalleeFrameView, old: UInt32, n: UInt32,
               destination: UInt, x2: UInt, callee: UInt64, linked: UInt64) -> TailCall {
  let callerFrame = unsafe cfr.callerFPTail
  let returnPC = unsafe cfr.returnPCTail
  let dstAddr = cfr.address &+ UInt(old) &- UInt(n)
  let dst = unsafe CallFrame(atAddress: dstAddr)
  let src = frame.argsStart
  let words = Int(n &>> 3)
  let end = unsafe src.advanced(byWords: words)
  guard _fastPath(n <= old) else {
    return TailCall(destination: destination, sp: dstAddr, x2: x2, callee: callee, linked: linked,
                    callerFrame: callerFrame, returnPC: returnPC, copy: true, src: src, end: end)
  }
  unsafe CallFrame.copySlideWords(dst: dst, src: src, words: words)
  return TailCall(destination: destination, sp: dstAddr, x2: x2, callee: callee, linked: linked,
                  callerFrame: callerFrame, returnPC: returnPC, copy: false, src: src, end: end)
}

@inline(always)
func tailCallW<W: OperandWidth>(_: W.Type, _ pc: UInt, _ cfr: CallFrame, _ x23: CodeBlockView, _ x24: UnlinkedCodeBlockView,
    _ md: MetadataTable, _ pb: BytecodePtr, _ notCellMask: NotCellMask, checkCounter: Bool = true)
  -> TailCall? {
  if checkCounter {
    guard _fastPath(x24.tryBumpExecuteCounter(10)) else { return nil }
  }
  let bs = pb.stream(x24)
  let f = cfr.open(x23)
  let argc = W.uns(bs, pc, 3)
  let (old, n) = tailSizes(cfr, x23, argc)
  canaryTrap()
  let meta = md.entry(14, W.uns(bs, pc, 5), size: LLINT_CALL_METADATA_SIZE, align: 8)
  let frame = f.calleeFrame(argv: Int(W.uns(bs, pc, 4)))
  let thisVal = frame.thisValue
  if thisVal & notCellMask == 0 {
    unsafe meta.setCallArrayProfileStructure(unsafe JSCellView(thisVal, notCellMask).structureID)
  }
  let callee = f.operandW(W.self, bs, pc, 2)
#if LLINT_CANARY_FRAME
  frame.setArgCountIncludingThis(argc == 8 ? 7 : argc)
#else
  unsafe frame.setArgCountIncludingThis(argc)
#endif
  cfr.storeCallSiteIndex(pc)
  unsafe frame.setCallee(callee)
  let linked = meta.callLinkCallee
  let metaBits = meta.raw
  let destination: UInt
  let x2: UInt
  if _fastPath(callee == linked) {
    let codeBlock = meta.callLinkCodeBlock
    unsafe frame.setCodeBlock(codeBlock)
    destination = UInt(meta.callLinkMonomorphicDestination)
    x2 = UInt(codeBlock)
  } else if linked & 1 != 0 {
    unsafe frame.setCodeBlock(meta.callLinkCodeBlock)
    destination = UInt(meta.callLinkMonomorphicDestination)
    x2 = metaBits
  } else {
    unsafe frame.setCodeBlock(0)
    destination = swift_llint_default_call_thunk()
    x2 = metaBits
  }
  return unsafe tailSlide(cfr, frame, old: old, n: n, destination: destination, x2: x2, callee: callee, linked: linked)
}

@_silgen_name("swift_llint_tail_call_tail_copy")
@convention(preserve: "x19-x24,d8-d15")
@_semantics("experimental.fp_lr_are_data")
@inline(never)
func llintTailCallTailCopy(_ end: CallFrame, _ callee: UInt64, _ linked: UInt64, _ x2: UInt,
    _ destination: UInt, _ src: CallFrame, _ callerFrame: TailPtr, _ sp: UInt, _ returnPC: TailPtr) {
#if LLINT_PROBE_TAIL_CALL_TAIL_COPY
  if callee != 1 { LLIntRegs.trap() }
#endif
  let r = tailCallSavedRegisters(prologueFrame())
  unsafe tailCallCopyDown(src, end, sp)
  unsafe tailCallLeaveFrame(callerFrame, returnPC, sp)
  let jump = unsafe llintAsTailCallTarget(destination)
  become jump(r.0, r.1, r.2, r.3,
      UInt(callee), UInt(linked), x2, 0, 0, destination)
}

@inline(always)
func getArgumentW<W: OperandWidth>(_: W.Type, _ pc: UInt, _ cfr: CallFrame, _ x23: CodeBlockView,
                                   _ md: MetadataTable, _ pb: BytecodePtr, _ numberTag: UInt64) -> P7 {
  let bs = pb.stream(x23.unlinked)
  let index = W.reg(bs, pc, 2)
  let v: UInt64
  if let arg = unsafe cfr.argumentValue(index) {
    v = canaryValue(arg, numberTag)
  } else {
    v = LLINT_JSVALUE_UNDEFINED
  }
  md.profileValue(W.uns(bs, pc, 3), v)
  cfr.open(x23).storeW(W.self, bs, pc, 1, v)
  return .done
}

@inline(always)
func getInternalFieldW<W: OperandWidth>(_: W.Type, _ pc: UInt, _ cfr: CallFrame, _ x23: CodeBlockView,
                                        _ md: MetadataTable, _ pb: BytecodePtr, _ numberTag: UInt64) -> P7 {
  let bs = pb.stream(x23.unlinked)
  let f = cfr.open(x23)
  let cell = unsafe f.bytecodeCellOperand(W.reg(bs, pc, 2))
  let v = canaryValue(cell.internalField(W.uns(bs, pc, 3)), numberTag)
  canaryTrap()
  md.profileValue(W.uns(bs, pc, 4), v)
  f.storeW(W.self, bs, pc, 1, v)
  return .done
}

@inline(always)
func checkStoreBarrier(_ cell: JSCellView, _ v: UInt64, _ notCellMask: NotCellMask) -> P7 {
  if v & notCellMask == 0 && v != 0 {
    if _slowPath(cell.isBlackAfterFence) { return .asm }
  }
  return .done
}

@inline(always)
func putInternalFieldW<W: OperandWidth>(_: W.Type, _ pc: UInt, _ cfr: CallFrame, _ x23: CodeBlockView,
                                        _ pb: BytecodePtr, _ numberTag: UInt64, _ notCellMask: NotCellMask) -> P7 {
  let bs = pb.stream(x23.unlinked)
  let f = cfr.open(x23)
  let cell = unsafe f.bytecodeCellOperand(W.reg(bs, pc, 1))
  let v = canaryValue(f.operandW(W.self, bs, pc, 3), numberTag)
  canaryTrap()
  cell.setInternalField(W.uns(bs, pc, 2), v)
  return checkStoreBarrier(cell, v, notCellMask)
}

@inline(always)
func getFromArgumentsW<W: OperandWidth>(_: W.Type, _ pc: UInt, _ cfr: CallFrame, _ x23: CodeBlockView,
                                        _ md: MetadataTable, _ pb: BytecodePtr, _ numberTag: UInt64) -> P7 {
  let bs = pb.stream(x23.unlinked)
  let f = cfr.open(x23)
  let cell = unsafe f.bytecodeCellOperand(W.reg(bs, pc, 2))
  let v = canaryValue(cell.directArgument(W.uns(bs, pc, 3)), numberTag)
  md.profileValue(W.uns(bs, pc, 4), v)
  f.storeW(W.self, bs, pc, 1, v)
  return .done
}

@inline(always)
func putToArgumentsW<W: OperandWidth>(_: W.Type, _ pc: UInt, _ cfr: CallFrame, _ x23: CodeBlockView,
                                      _ pb: BytecodePtr, _ numberTag: UInt64, _ notCellMask: NotCellMask) -> P7 {
  let bs = pb.stream(x23.unlinked)
  let f = cfr.open(x23)
  let cell = unsafe f.bytecodeCellOperand(W.reg(bs, pc, 1))
  let v = canaryValue(f.operandW(W.self, bs, pc, 3), numberTag)
  cell.setDirectArgument(W.uns(bs, pc, 2), v)
  return checkStoreBarrier(cell, v, notCellMask)
}

@inline(always)
func getParentScopeW<W: OperandWidth>(_: W.Type, _ pc: UInt, _ cfr: CallFrame, _ x23: CodeBlockView,
                                      _ pb: BytecodePtr) -> P7 {
  let bs = pb.stream(x23.unlinked)
  let f = cfr.open(x23)
  let v = unsafe f.bytecodeCellOperand(W.reg(bs, pc, 2)).nextScope
  canaryTrap()
  f.storeW(W.self, bs, pc, 1, v)
  return .done
}

@inline(always)
func getPrototypeOfW<W: OperandWidth>(_: W.Type, _ pc: UInt, _ cfr: CallFrame, _ x23: CodeBlockView,
                                      _ md: MetadataTable, _ pb: BytecodePtr, _ notCellMask: NotCellMask) -> P7 {
  let bs = pb.stream(x23.unlinked)
  let f = cfr.open(x23)
  let v = f.operandW(W.self, bs, pc, 2)
  guard v & notCellMask == 0 else { return .slow }
  let cell = unsafe JSCellView(v, notCellMask)
  guard cell.jsType >= LLINT_JSTYPE_OBJECT, cell.typeFlags & LLINT_TYPE_FLAG_OVERRIDES_GET_PROTOTYPE == 0 else {
    return .slow
  }
  var proto = cell.structure.prototype
  if proto == 0 { proto = cell.firstInlineSlot }
  canaryTrap()
  md.profileValue(W.uns(bs, pc, 3), proto)
  f.storeW(W.self, bs, pc, 1, proto)
  return .done
}

@inline(always)
func toStringW<W: OperandWidth>(_: W.Type, _ pc: UInt, _ cfr: CallFrame, _ x23: CodeBlockView,
                                _ pb: BytecodePtr, _ numberTag: UInt64, _ notCellMask: NotCellMask) -> P7 {
  let bs = pb.stream(x23.unlinked)
  let f = cfr.open(x23)
  let v = f.operandW(W.self, bs, pc, 2)
  // A small int32 whose string the VM's NumericStrings already holds (int32ToString's radix-10 cache).
  if v >= numberTag, let s = x23.vm.smallIntString(Int32(truncatingIfNeeded: v)) {
#if LLINT_TO_STRING_INT_NEG
    f.storeW(W.self, bs, pc, 1, LLINT_JSVALUE_NULL)  // negative control
#else
    f.storeW(W.self, bs, pc, 1, s)
#endif
    return .done
  }
  guard v & notCellMask == 0, unsafe JSCellView(v, notCellMask).jsType == LLINT_JSTYPE_STRING else { return .slow }
  canaryTrap()
  f.storeW(W.self, bs, pc, 1, v)
  return .done
}

@inline(always)
func toObjectW<W: OperandWidth>(_: W.Type, _ pc: UInt, _ cfr: CallFrame, _ x23: CodeBlockView,
                                _ md: MetadataTable, _ pb: BytecodePtr, _ notCellMask: NotCellMask) -> P7 {
  let bs = pb.stream(x23.unlinked)
  let f = cfr.open(x23)
  let v = f.operandW(W.self, bs, pc, 2)
  guard v & notCellMask == 0, unsafe JSCellView(v, notCellMask).jsType >= LLINT_JSTYPE_OBJECT else { return .slow }
  canaryTrap()
  md.profileValue(W.uns(bs, pc, 4), v)
  f.storeW(W.self, bs, pc, 1, v)
  return .done
}

@inline(always)
func toNumberW<W: OperandWidth>(_: W.Type, _ pc: UInt, _ cfr: CallFrame, _ x23: CodeBlockView, _ x24: UnlinkedCodeBlockView,
                                _ pb: BytecodePtr, _ numberTag: UInt64, _ bounds: LLIntBounds) -> P7 {
  let bs = pb.stream(bounds)
  let f = cfr.open(x23, bounds)
  let v = f.operandW(W.self, bs, pc, 2)
  if v < numberTag {
    guard v & numberTag != 0 else { return .slow }
    x24.orUnaryProfile(Int(W.uns(bs, pc, 3)), 0x80)
  }
  f.storeW(W.self, bs, pc, 1, canaryValue(v, numberTag))
  return .done
}

enum TypeTest8 { case isEmpty, isBoolean, isUndefinedOrNull }

@inline(always)
func typeTest8W<W: OperandWidth>(_: W.Type, _ t: TypeTest8, _ pc: UInt, _ cfr: CallFrame, _ x23: CodeBlockView,
                                 _ pb: BytecodePtr) -> P7 {
  let bs = pb.stream(x23.unlinked)
  let f = cfr.open(x23)
  let v = f.operandW(W.self, bs, pc, 2)
  let r: Bool
  switch t {
  case .isEmpty: r = v == LLINT_JSVALUE_EMPTY
  case .isBoolean: r = (v ^ LLINT_JSVALUE_FALSE) & ~1 == 0
  case .isUndefinedOrNull: r = v & ~8 == LLINT_JSVALUE_NULL
  }
  canaryTrap()
  f.storeW(W.self, bs, pc, 1, boxBool(r))
  return .done
}

@inline(always)
func jeqPtrW<W: OperandWidth>(_: W.Type, _ pc: UInt, _ cfr: CallFrame, _ x23: CodeBlockView,
                              _ pb: BytecodePtr) -> UInt? {
  let bs = pb.stream(x23.unlinked)
  let f = cfr.open(x23)
  let special = x23.constant(W.reg(bs, pc, 2) &- W.firstConstant)
  canaryTrap()
  return jumpTargetW(W.self, f.read(W.reg(bs, pc, 1)) == special, k: 3, operands: 3, pc, bs)
}
