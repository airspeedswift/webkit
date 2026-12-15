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

// Objects allocated inline: arguments objects, lexical environments, arrays, regexps, functions.

// op_create_direct_arguments (dst) allocated inline; false sends it to llint_slow_path_create_direct_arguments.
import SwiftLLIntViews

@inline(always)
func createDirectArgumentsW<W: OperandWidth>(_: W.Type, _ pc: UInt, _ cfr: CallFrame, _ x23: CodeBlockView,
                                             _ pb: BytecodePtr) -> Bool {
#if LLINT_NO_INLINE_DIRECT_ARGUMENTS
  return false
#else
  let length = cfr.argumentCountU32 &- 1
  let capacity = Swift.max(length, UInt32(truncatingIfNeeded: x23.numParameters) &- 1)
#if LLINT_DIRECT_ARGUMENTS_NEG
  let stored = length > 0 ? length &- 1 : 0  // negative control: one argument short
#else
  let stored = length
#endif
  guard let v = unsafe x23.vm.makeDirectArguments(structureID: x23.globalObject.directArgumentsStructureID, callee: cfr.calleeValue,
                                           length: stored, capacity: capacity, frame: cfr, codeBlock: x23) else { return false }
  cfr.open(x23).storeW(W.self, pb.stream(x23.unlinked), pc, 1, v)
  return true
#endif
}

// op_create_lexical_environment (dst, scope, symbolTable, initialValue) allocated inline; false sends it to
// llint_slow_path_create_lexical_environment.
@inline(always)
func createLexicalEnvironmentW<W: OperandWidth>(_: W.Type, _ pc: UInt, _ cfr: CallFrame, _ x23: CodeBlockView,
                                                _ pb: BytecodePtr, _ notCellMask: NotCellMask) -> Bool {
#if LLINT_NO_INLINE_LEXICAL_ENVIRONMENT
  return false
#else
  let bs = pb.stream(x23.unlinked)
  let f = cfr.open(x23)
  let table = f.operandW(W.self, bs, pc, 3)
  guard table & notCellMask == 0,
        let v = unsafe x23.vm.makeLexicalEnvironment(globalObject: x23.globalObject, scope: f.read(W.reg(bs, pc, 2)),
                                              symbolTable: unsafe JSCellView(table, notCellMask), initialValue: f.operandW(W.self, bs, pc, 4))
  else { return false }
  f.storeW(W.self, bs, pc, 1, v)
  return true
#endif
}

// op_new_array (dst, argv, argc, recommendedIndexingType; ArrayAllocationProfile) allocated inline for up
// to 16 elements; false sends it to llint_slow_path_new_array.
@inline(always)
func newArrayW<W: OperandWidth>(_: W.Type, _ pc: UInt, _ cfr: CallFrame, _ x23: CodeBlockView, _ md: MetadataTable,
                                _ pb: BytecodePtr, _ numberTag: UInt64, _ bounds: LLIntBounds) -> Bool {
#if LLINT_NO_INLINE_NEW_ARRAY
  return false
#else
  let bs = pb.stream(x23.unlinked)
  let f = cfr.open(x23, bounds)
  let argv = W.reg(bs, pc, 2)
  let argc = Int(W.uns(bs, pc, 3))
  guard argc <= 16 else { return false }
  let profile = md.entry(Int(LLINT_OP_NEW_ARRAY), W.uns(bs, pc, 5), size: UInt32(LLINT_NEW_ARRAY_METADATA_SIZE), align: 8)
  guard let v = x23.vm.makeArray(globalObject: x23.globalObject, profile: profile, count: argc, numberTag, element: { f.read(argv &- $0) })
  else { return false }
  f.storeW(W.self, bs, pc, 1, v)
  return true
#endif
}

// op_is_callable (dst, operand): JSCell::isCallable without getCallData: JSFunction and InternalFunction are callable,
// other objects and non-objects not unless they override getCallData (C++).
@inline(always)
func isCallableW<W: OperandWidth>(_: W.Type, _ pc: UInt, _ cfr: CallFrame, _ x23: CodeBlockView, _ pb: BytecodePtr,
                                  _ notCellMask: NotCellMask) -> Bool {
  let bs = pb.stream(x23.unlinked)
  let f = cfr.open(x23)
  let v = f.operandW(W.self, bs, pc, 2)
  var r = false
  if v & notCellMask == 0 {
    let cell = unsafe JSCellView(v, notCellMask)
    let t = cell.jsType
    if t == LLINT_JSTYPE_JS_FUNCTION || t == LLINT_JSTYPE_INTERNAL_FUNCTION {
#if LLINT_IS_CALLABLE_NEG
      r = false  // negative control
#else
      r = true
#endif
    } else if t >= LLINT_JSTYPE_OBJECT && cell.typeFlags & LLINT_TYPE_FLAG_OVERRIDES_GET_CALL_DATA != 0 {
      return false
    }
  }
  f.storeW(W.self, bs, pc, 1, r ? LLINT_JSVALUE_TRUE : LLINT_JSVALUE_FALSE)
  return true
}

// op_create_cloned_arguments (dst): a strict function's arguments object inline, up to 32 arguments; false sends it
// to llint_slow_path_create_cloned_arguments.
@unsafe @inline(always)
func createClonedArgumentsW<W: OperandWidth>(_: W.Type, _ pc: UInt, _ cfr: CallFrame, _ x23: CodeBlockView, _ pb: BytecodePtr,
                                             _ numberTag: UInt64, _ notCellMask: NotCellMask) -> Bool {
  let bs = pb.stream(x23.unlinked)
  let f = cfr.open(x23)
  let count = Int(cfr.argumentCountIncludingThis) &- 1
  let callee = cfr.calleeValue
  // A local function, not a closure: no `unsafe` is written inside a closure outside the view files.
  func argument(_ i: Int) -> UInt64 { cfr.argumentValue(1 &+ i) ?? LLINT_JSVALUE_UNDEFINED }
  guard count >= 0, count <= 32, callee & notCellMask == 0, unsafe JSCellView(callee, notCellMask).jsType == LLINT_JSTYPE_JS_FUNCTION,
        let v = unsafe x23.vm.makeClonedArguments(globalObject: x23.globalObject, callee: callee, count: count, numberTag: numberTag,
                                           element: argument)
  else { return false }
  f.storeW(W.self, bs, pc, 1, v)
  return true
}

// op_create_rest (dst, numParametersToSkip): the arguments past the skipped parameters as a Contiguous array, up to
// 32 of them; false sends it to slow_path_create_rest.
@inline(always)
func createRestW<W: OperandWidth>(_: W.Type, _ pc: UInt, _ cfr: CallFrame, _ x23: CodeBlockView, _ pb: BytecodePtr,
                                  _ numberTag: UInt64) -> Bool {
  let bs = pb.stream(x23.unlinked)
  let f = cfr.open(x23)
  let skip = Int(W.uns(bs, pc, 2))
  let argc = Int(cfr.argumentCountIncludingThis) &- 1
  let count = argc > skip ? argc &- skip : 0
  // A local function, not a closure: no `unsafe` is written inside a closure outside the view files.
  func argument(_ i: Int) -> UInt64 { cfr.argumentValue(1 &+ skip &+ i) ?? LLINT_JSVALUE_UNDEFINED }
  guard count <= 32,
        let v = x23.vm.makeRestArray(globalObject: x23.globalObject, count: count, element: argument)
  else { return false }
  f.storeW(W.self, bs, pc, 1, v)
  return true
}

// op_new_reg_exp (dst, regexp) allocated inline; false sends it to llint_slow_path_new_reg_exp.
@inline(always)
@unsafe func newRegExpW<W: OperandWidth>(_: W.Type, _ pc: UInt, _ cfr: CallFrame, _ x23: CodeBlockView, _ pb: BytecodePtr,
                                 _ numberTag: UInt64) -> Bool {
#if LLINT_NO_INLINE_NEW_REGEXP
  return false
#else
  let bs = pb.stream(x23.unlinked)
  let f = cfr.open(x23)
  guard let v = unsafe x23.vm.makeRegExpObject(globalObject: x23.globalObject, regExp: f.operandW(W.self, bs, pc, 2), numberTag: numberTag)
  else { return false }
  f.storeW(W.self, bs, pc, 1, v)
  return true
#endif
}

// op_new_array_with_size (dst, length; ArrayAllocationProfile) for an int32 length >= 0: constructEmptyArray
// (the profile's shape, that many holes); false sends it to llint_slow_path_new_array_with_size.
@inline(always)
func newArrayWithSizeW<W: OperandWidth>(_: W.Type, _ pc: UInt, _ cfr: CallFrame, _ x23: CodeBlockView, _ md: MetadataTable,
                                        _ pb: BytecodePtr, _ numberTag: UInt64) -> Bool {
#if LLINT_NO_INLINE_NEW_ARRAY
  return false
#else
  let bs = pb.stream(x23.unlinked)
  let f = cfr.open(x23)
  let lengthValue = f.operandW(W.self, bs, pc, 2)
  guard lengthValue >= numberTag else { return false }
  let n = Int32(truncatingIfNeeded: lengthValue)
  guard n >= 0 else { return false }
  let profile = md.entry(Int(LLINT_OP_NEW_ARRAY_WITH_SIZE), W.uns(bs, pc, 3), size: UInt32(LLINT_NEW_ARRAY_WITH_SIZE_METADATA_SIZE), align: 8)
  guard let v = x23.vm.makeArray(globalObject: x23.globalObject, profile: profile, count: 0, publicLength: Int(n), numberTag, element: { _ in 0 })
  else { return false }
  f.storeW(W.self, bs, pc, 1, v)
  return true
#endif
}

// op_new_array_buffer (dst, immutableButterfly constant, recommendedIndexingType; ArrayAllocationProfile):
// a copy-on-write array over the constant butterfly; false sends it to slow_path_new_array_buffer.
@inline(always)
func newArrayBufferW<W: OperandWidth>(_: W.Type, _ pc: UInt, _ cfr: CallFrame, _ x23: CodeBlockView, _ md: MetadataTable,
                                      _ pb: BytecodePtr, _ notCellMask: NotCellMask) -> Bool {
#if LLINT_NO_INLINE_NEW_ARRAY
  return false
#else
  let bs = pb.stream(x23.unlinked)
  let f = cfr.open(x23)
  let butterflyCell = f.operandW(W.self, bs, pc, 2)
  guard butterflyCell & notCellMask == 0 else { return false }
  let profile = md.entry(Int(LLINT_OP_NEW_ARRAY_BUFFER), W.uns(bs, pc, 4), size: UInt32(LLINT_NEW_ARRAY_BUFFER_METADATA_SIZE), align: 8)
  guard let v = x23.vm.makeCopyOnWriteArray(globalObject: x23.globalObject, profile: profile, cellButterfly: unsafe JSCellView(butterflyCell, notCellMask))
  else { return false }
  f.storeW(W.self, bs, pc, 1, v)
  return true
#endif
}

// op_typeof_is_object (dst, operand): jsTypeofIsObject, which is `typeof v === "object"`: null, and objects
// that neither masquerade as undefined nor are callable. Classified as typeofW does; false sends it to C++.
@inline(always)
func typeofIsObjectW<W: OperandWidth>(_: W.Type, _ pc: UInt, _ cfr: CallFrame, _ x23: CodeBlockView, _ pb: BytecodePtr,
                                      _ numberTag: UInt64, _ notCellMask: NotCellMask) -> Bool {
  let bs = pb.stream(x23.unlinked)
  let f = cfr.open(x23)
  let v = f.operandW(W.self, bs, pc, 2)
  let r: Bool
  if v & notCellMask == 0 {
    let cell = unsafe JSCellView(v, notCellMask)
    if cell.jsType >= LLINT_JSTYPE_OBJECT {
      let flags = cell.typeFlags
      guard flags & LLINT_TYPE_FLAG_MASQUERADES_AS_UNDEFINED == 0 else { return false }
      if cell.jsType == LLINT_JSTYPE_JS_FUNCTION { r = false }
      else if flags & LLINT_TYPE_FLAG_OVERRIDES_GET_CALL_DATA == 0 { r = true }
      else { return false }
    } else {
      r = false
    }
  } else {
    r = v == LLINT_JSVALUE_NULL
  }
#if LLINT_TYPEOF_IS_NEG
  f.storeW(W.self, bs, pc, 1, r ? LLINT_JSVALUE_FALSE : LLINT_JSVALUE_TRUE)  // negative control
#else
  f.storeW(W.self, bs, pc, 1, r ? LLINT_JSVALUE_TRUE : LLINT_JSVALUE_FALSE)
#endif
  return true
}

// op_new_func / op_new_func_exp (dst, scope, functionDecl) allocated inline when C++ says the executable's
// singleton is invalidated (swift_llint_new_function_parts picks the structure, as JSFunction::create does); false
// sends it to the slow path.
@inline(always)
func newFunctionW<W: OperandWidth>(_: W.Type, isExpression: Bool, _ pc: UInt, _ cfr: CallFrame, _ x23: CodeBlockView,
                                   _ pb: BytecodePtr) -> Bool {
#if LLINT_NO_INLINE_NEW_FUNC
  return false
#else
  let bs = pb.stream(x23.unlinked)
  let f = cfr.open(x23)
  let parts = swift_llint_new_function_parts(llintCPointer(x23.raw), W.uns(bs, pc, 3), isExpression ? 1 : 0)
  guard parts.first != 0 else { return false }
#if LLINT_NEW_FUNC_NEG
  let scope = UInt64(x23.globalObject.raw)  // negative control: the global scope
#else
  let scope = f.read(W.reg(bs, pc, 2))
#endif
  guard let v = unsafe x23.vm.makeFunction(executable: parts.first, structure: parts.second, scope: scope) else { return false }
  f.storeW(W.self, bs, pc, 1, v)
  return true
#endif
}

@inline(always)
func switchCharW<W: OperandWidth>(_: W.Type, _ pc: UInt, _ cfr: CallFrame, _ x23: CodeBlockView, _ x24: UnlinkedCodeBlockView,
                                  _ pb: BytecodePtr, _ notCellMask: NotCellMask) -> UInt? {
  let bs = pb.stream(x24)
  let v = cfr.open(x23).operandW(W.self, bs, pc, 2)
  guard let entry = x24.switchJumpTable(W.uns(bs, pc, 1)) else { return nil }
  canaryTrap()
  let fallThrough = UInt(bitPattern: Int(bitPattern: pc) &+ Int(entry.defaultOffset))
  guard v & notCellMask == 0 else { return fallThrough }
  let cell = unsafe JSCellView(v, notCellMask)
  guard cell.jsType == LLINT_JSTYPE_STRING else { return fallThrough }
  let inspected = cell.switchCharInspect()
  if inspected.isRopeLen1 { return nil }
  guard let ch = inspected.singleChar else { return fallThrough }
  let off = entry.lookup(Int32(bitPattern: ch))
  return UInt(bitPattern: Int(bitPattern: pc) &+ Int(off))
}

@inline(always)
func getPropertyEnumeratorW<W: OperandWidth>(_: W.Type, _ pc: UInt, _ cfr: CallFrame, _ x23: CodeBlockView,
                                             _ pb: BytecodePtr, _ notCellMask: NotCellMask) -> P7 {
  let bs = pb.stream(x23.unlinked)
  let f = cfr.open(x23)
  let v = f.operandW(W.self, bs, pc, 2)
  guard v & notCellMask == 0 else { return .slow }
  let cell = unsafe JSCellView(v, notCellMask)
  guard cell.indexingTypeAndMisc & LLINT_INDEXING_TYPE_MASK <= LLINT_INDEXING_ARRAY_WITH_UNDECIDED else { return .slow }
  guard let e = cell.structure.cachedPropertyNameEnumerator else { return .slow }
  canaryTrap()
  f.storeW(W.self, bs, pc, 1, e)
  return .done
}

// cold: false in the handler, which leaves enumeratorNextColdW (a call) to its .slow tail, true there.
@inline(always)
func enumeratorNextW<W: OperandWidth>(_: W.Type, cold: Bool, _ pc: UInt, _ cfr: CallFrame, _ x23: CodeBlockView,
                                      _ md: MetadataTable, _ pb: BytecodePtr, _ numberTag: UInt64, _ notCellMask: NotCellMask) -> P7 {
  let bs = pb.stream(x23.unlinked)
  let f = cfr.open(x23)
  guard UInt32(truncatingIfNeeded: f.read(W.reg(bs, pc, 2))) == 2 else { return cold ? enumeratorNextColdW(W.self, pc, cfr, x23, md, pb, numberTag, notCellMask) : .slow }
  let base = f.operandW(W.self, bs, pc, 4)
  guard base & notCellMask == 0 else { return .slow }
  let e = unsafe f.bytecodeCellOperand(W.reg(bs, pc, 5))
  guard unsafe e.enumeratorStructureIDForNames == JSCellView(base, notCellMask).structureID else { return .slow }
  let indexReg = W.reg(bs, pc, 3)
  let index = f.read(indexReg) &+ 1
  let idx32 = UInt32(truncatingIfNeeded: index)
  let end = e.enumeratorEndPropertyIndex
  guard idx32 < end else { return cold ? enumeratorNextColdW(W.self, pc, cfr, x23, md, pb, numberTag, notCellMask) : .slow }
  canaryTrap()
  f.write(indexReg, index)
  unsafe f.storeW(W.self, bs, pc, 1, e.enumeratorName(at: idx32, end: end))
  return .done
}
