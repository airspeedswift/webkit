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

// Stage 2b / Stage 3: the audited memory-safety boundary for SwiftLLInt under
// -enable-experimental-feature Lifetimes -strict-memory-safety -Werror StrictMemorySafety.
//
// Encapsulates register-to-pointer/Span reconstruction, CallFrame / FrameSpan (bounds-checked frame slots),
// DispatchTable (Span<Handler>, count 256), CodeBlock constant pool (Span<UInt64>), BytecodeStream
// (Span<UInt8> / RawSpan under -D LLINT_FULL_SPAN_CHECKS), IC MetadataTable / MetadataEntry, and
// JSCell / Butterfly / TypedArray / Structure / GlobalObject / VM / Phase-16 frame layouts using
// constants static-asserted against JSC headers in SwiftLLIntOffsets.h.
import Builtin

@inline(always) private func llintRawPtr(_ address: UInt) -> UnsafeRawPointer {
  UnsafeRawPointer(Builtin.inttoptr_Word(address._builtinWordValue))
}

@inline(always) private func llintMutPtr(_ address: UInt) -> UnsafeMutableRawPointer {
  UnsafeMutableRawPointer(Builtin.inttoptr_Word(address._builtinWordValue))
}

@inline(always) private func llintU64Ptr(_ address: UInt) -> UnsafeMutablePointer<UInt64> {
  unsafe llintMutPtr(address).assumingMemoryBound(to: UInt64.self)
}

// MARK: - Handler & Trampoline Function Signatures

@safe
struct LLIntBounds {
  let locals: UInt
  let frameCount: UInt
#if LLINT_FULL_SPAN_CHECKS
  let bcSize: UInt
#endif

  @inline(always)
  init(_ cb: CodeBlockView, _ ucb: UnlinkedCodeBlockView, locals locIn: UInt? = nil, numParameters paramsIn: UInt? = nil) {
    let loc = locIn ?? cb.numCalleeLocals
    let params = paramsIn ?? cb.numParameters
    var cnt = loc &+ UInt(bitPattern: LLINT_CALL_FRAME_HEADER_SLOTS) &+ params
#if LLINT_FULL_SPAN_NEG
    cnt &-= 1
#endif
    self.locals = loc
    self.frameCount = cnt
#if LLINT_FULL_SPAN_CHECKS
    var sz = ucb.bytecodeSize
#if LLINT_FULL_SPAN_NEG_BC
    sz &-= 2
#endif
    self.bcSize = sz
#else
    let _ = ucb
#endif
  }
}

typealias Handler = @convention(preserve: "x19-x24,d8-d15") @convention(thin) (
  MetadataTable, BytecodePtr, UInt64, UInt64,
  UInt, CallFrame, DispatchTable, CodeBlockView, UnlinkedCodeBlockView, LLIntBounds
) -> Void

typealias JITLoopEntry = @convention(preserve: "x19-x24,d8-d15") @convention(thin) (
  MetadataTable, BytecodePtr, UInt64, UInt64
) -> Void

typealias AsmStateEntry = @convention(preserve: "x19-x24,d8-d15") @convention(thin) (
  MetadataTable?, BytecodePtr?, UInt64, UInt64,
  UInt, UInt, UInt, UInt, UInt
) -> Void

typealias PrologueJITEntry = @convention(preserve: "x19-x24,d8-d15") @convention(thin) (
  MetadataTable?, BytecodePtr?, UInt64, UInt64
) -> Void

typealias TrampolineTarget = @convention(preserve: "x19-x24,d8-d15") @convention(thin) (
  MetadataTable?, BytecodePtr?, UInt64, UInt64,
  UInt, UInt
) -> Void

typealias TailCallTarget = @convention(preserve: "x19-x24,d8-d15") @convention(thin) (
  MetadataTable?, BytecodePtr?, UInt64, UInt64,
  UInt, UInt, UInt, UInt, UInt, UInt
) -> Void

typealias RetentryFn = @convention(preserve: "x19-x24,d8-d15") @convention(thin) (
  MetadataTable, BytecodePtr, UInt64, UInt64,
  UInt
) -> Void

typealias ResumeFn = @convention(preserve: "x19-x24,d8-d15") @convention(thin) (
  MetadataTable?, BytecodePtr?, UInt64, UInt64,
  UInt
) -> Void

typealias SavedRegs = (
  MetadataTable?, BytecodePtr?, UInt64, UInt64
)

typealias SlowPath = @convention(c) (SwiftLLIntCPtr, SwiftLLIntCPtr) -> SwiftLLIntSlowPathReturn
typealias ModePath = @convention(c) (SwiftLLIntCPtr, SwiftLLIntCPtr) -> SwiftLLIntModeReturn
typealias VarargsSlowPath = @convention(c) (SwiftLLIntCPtr, SwiftLLIntCPtr) -> SwiftLLIntPair

@safe
struct TailPtr {
  @unsafe let raw: UnsafeRawPointer?
  @unsafe @inline(always) init(_ raw: UnsafeRawPointer?) { unsafe self.raw = raw }
  @inline(always) init(bits: UInt) { unsafe self.raw = UnsafeRawPointer(bitPattern: bits) }
  @inline(always) var bits: UInt { unsafe UInt(bitPattern: raw) }
}

// MARK: - Machine Registers & Fork Builtins

enum LLIntRegs {
  @inline(always) static func sp() -> UInt { UInt(Builtin.readStackPointer()) }
  @inline(always) static func setSP(_ v: UInt) { Builtin.writeStackPointer(v._builtinWordValue) }
  @inline(always) static func fp() -> UInt { UInt(Builtin.readFramePointer()) }
  @inline(always) static func setFP(_ v: UInt) { Builtin.writeFramePointer(v._builtinWordValue) }
  @inline(always) static func lr() -> UInt { UInt(Builtin.readLinkRegister()) }
  @inline(always) static func setLR(_ v: UInt) { Builtin.writeLinkRegister(v._builtinWordValue) }
  @inline(always) static func x19() -> UInt { UInt(Builtin.readX19()) }
  @inline(always) static func setX19(_ v: UInt) { Builtin.writeX19(v._builtinWordValue) }
  @inline(always) static func trap() -> Never { Builtin.int_trap() }
  @inline(always) static func fjcvtzs(_ d: Double) -> Int32 { Int32(Builtin.int_aarch64_fjcvtzs(d._value)) }

  @inline(always)
  static func callReturningTo(
    _ destination: UInt, _ resume: RetentryFn,
    _ a25: MetadataTable, _ a26: BytecodePtr, _ a27: UInt64, _ a28: UInt64,
    _ x0: UInt, _ x1: UInt, _ x2: UInt
  ) -> Never {
    unsafe Builtin.callReturningToKeepX19X24(
      llintRawPtr(destination)._rawValue,
      unsafeBitCast(resume, to: UnsafeRawPointer.self)._rawValue,
      a25.address._builtinWordValue, a26.address._builtinWordValue,
      UInt(a27)._builtinWordValue, UInt(a28)._builtinWordValue,
      x0._builtinWordValue, x1._builtinWordValue, x2._builtinWordValue
    )
  }

  @inline(always)
  static func vmEntryCallReturningTo(
    _ destination: UInt, _ resume: ResumeFn,
    _ a25: MetadataTable?, _ a26: BytecodePtr?, _ a27: UInt64, _ a28: UInt64,
    _ x0: UInt, _ x1: UInt, _ x2: UInt
  ) -> Never {
    let p25 = unsafe UInt(bitPattern: a25?.raw)
    let p26 = unsafe UInt(bitPattern: a26?.raw)
    unsafe Builtin.callReturningToKeepX19X24(
      llintRawPtr(destination)._rawValue,
      unsafeBitCast(resume, to: UnsafeRawPointer.self)._rawValue,
      p25._builtinWordValue, p26._builtinWordValue,
      UInt(a27)._builtinWordValue, UInt(a28)._builtinWordValue,
      x0._builtinWordValue, x1._builtinWordValue, x2._builtinWordValue
    )
  }

  @inline(always)
  static func callICReturningTo(
    _ destination: UInt, _ resume: RetentryFn,
    _ a25: MetadataTable, _ a26: BytecodePtr, _ a27: UInt64, _ a28: UInt64,
    _ x0: UInt, _ x1: UInt, _ x2: UInt = 0, _ x3: UInt = 0, _ x4: UInt = 0,
    _ x9: UInt
  ) -> Never {
    unsafe Builtin.callICReturningTo(
      llintRawPtr(destination)._rawValue,
      unsafeBitCast(resume, to: UnsafeRawPointer.self)._rawValue,
      a25.address._builtinWordValue, a26.address._builtinWordValue,
      UInt(a27)._builtinWordValue, UInt(a28)._builtinWordValue,
      x0._builtinWordValue, x1._builtinWordValue, x2._builtinWordValue,
      x3._builtinWordValue, x4._builtinWordValue, x9._builtinWordValue
    )
  }
}

@inline(always) func llintAsJITLoopEntry(_ target: UInt) -> JITLoopEntry {
  unsafe unsafeBitCast(target, to: JITLoopEntry.self)
}
@inline(always) func llintAsPrologueJITEntry(_ target: UInt) -> PrologueJITEntry {
  unsafe unsafeBitCast(target, to: PrologueJITEntry.self)
}
@inline(always) func llintAsTrampolineTarget(_ target: UInt) -> TrampolineTarget {
  unsafe unsafeBitCast(target, to: TrampolineTarget.self)
}
@inline(always) func llintAsTailCallTarget(_ target: UInt) -> TailCallTarget {
  unsafe unsafeBitCast(target, to: TailCallTarget.self)
}
@inline(always) func llintAsAsmStateEntry(_ target: UInt) -> AsmStateEntry {
  unsafe unsafeBitCast(target, to: AsmStateEntry.self)
}
// A host function's C entry point (NativeExecutable / InternalFunction m_function, or the one vmEntryHostFunction is given).
typealias LLIntHostFunction = @convention(c) (UInt, UInt) -> UInt64
@inline(always) func llintAsHostFunction(_ target: UInt) -> LLIntHostFunction {
  unsafe unsafeBitCast(target, to: LLIntHostFunction.self)
}

// MARK: - Span-backed DispatchTable (x22, 256 entries -> 0 runtime checks on UInt8)

@safe
struct DispatchTable {
  @unsafe let raw: UnsafeRawPointer

  @unsafe @inline(always) init(_ raw: UnsafeRawPointer) { unsafe self.raw = raw }

  @inline(always) static func fromBits(_ bits: UInt) -> DispatchTable? {
    guard let p = unsafe UnsafeRawPointer(bitPattern: bits) else { return nil }
    return unsafe DispatchTable(p)
  }

  @inline(always) var address: UInt { unsafe UInt(bitPattern: raw) }

  @inline(always) static var narrow: DispatchTable { unsafe DispatchTable(swift_llint_narrow_table()) }
  @inline(always) static var wide16: DispatchTable { unsafe DispatchTable(swift_llint_wide16_table()) }
  @inline(always) static var wide32: DispatchTable { unsafe DispatchTable(swift_llint_wide32_table()) }

  @_lifetime(immortal)
  @inline(always)
  private func span() -> Span<Handler> {
    unsafe _overrideLifetime(
      Span(_unsafeStart: raw.assumingMemoryBound(to: Handler.self), count: 256),
      copying: ()
    )
  }

  @inline(always) subscript(_ opcode: UInt8) -> Handler {
    span()[Int(opcode)]
  }

  @_lifetime(immortal)
  @inline(always)
  private static func asmSpan(_ base: UnsafeRawPointer) -> Span<AsmStateEntry> {
    unsafe _overrideLifetime(
      Span(_unsafeStart: base.assumingMemoryBound(to: AsmStateEntry.self), count: 256),
      copying: ()
    )
  }

  @inline(always) static func asmNarrowEntry(_ opcode: UInt8) -> AsmStateEntry {
    unsafe asmSpan(swift_llint_asm_table())[Int(opcode)]
  }
  @inline(always) static func asmWide16Entry(_ opcode: UInt8) -> AsmStateEntry {
    unsafe asmSpan(swift_llint_asm_table_wide16())[Int(opcode)]
  }
  @inline(always) static func asmWide32Entry(_ opcode: UInt8) -> AsmStateEntry {
    unsafe asmSpan(swift_llint_asm_table_wide32())[Int(opcode)]
  }
  @inline(always) static func narrowMapEntry(_ opcode: UInt8) -> AsmStateEntry {
    unsafe asmSpan(swift_llint_narrow_map())[Int(opcode)]
  }
}

// MARK: - CodeBlockView (x23) & UnlinkedCodeBlockView (x24)

@safe
struct CodeBlockView {
  let raw: UInt

  @inline(always) fileprivate init(_ raw: UInt) { self.raw = raw }

  // The register pun of the call tails: a tail that is not yet in the callee's frame carries the callee frame
  // in the x23 parameter, which every handler types as CodeBlockView (one signature for `become`). The receiving tail
  // reads it back as `raw` and never uses it as a code block. Named so the pun is visible at each site.
  @inline(always) static func carrying(calleeFrame frame: UInt) -> CodeBlockView { CodeBlockView(frame) }
  // The CodeBlock as a cell (CodeBlock is a JSCell), for write barriers after metadata writes.
  @inline(always) var cell: JSCellView { JSCellView(address: raw) }

  @inline(always) var numCalleeLocals: UInt {
    UInt(load(CodeBlockFields.numCalleeLocals))
  }
  @inline(always) var numVars: UInt32 {
    load(CodeBlockFields.numVars)
  }
  @inline(always) var numParameters: UInt {
    UInt(load(CodeBlockFields.numParametersUInt32))
  }
  @inline(always) var numParametersInt32: Int32 {
    load(CodeBlockFields.numParameters)
  }
  @inline(always) var numArgsToSkipAndTainted: Int32 {
    load(CodeBlockFields.numArgsToSkipAndTainted)
  }
  @inline(always) var debuggerRequests: UInt32 {
    load(CodeBlockFields.debuggerRequests)
  }
  @inline(always) var scopeRegister: Int {
    Int(load(CodeBlockFields.scopeRegister))
  }
  @inline(always) var cellState: UInt8 {
    load(CodeBlockFields.jscellCellStateOffset)
  }
  @inline(always) var unlinked: UnlinkedCodeBlockView {
    UnlinkedCodeBlockView(load(CodeBlockFields.unlinkedCode))
  }
  @inline(always) var vm: VMView {
    VMView(load(CodeBlockFields.vm))
  }
  @inline(always) var instructions: BytecodePtr {
    unsafe BytecodePtr(llintRawPtr(raw).load(fromByteOffset: LLINT_CODE_BLOCK_INSTRUCTIONS_RAW_POINTER, as: UnsafePointer<UInt8>.self))
  }
  @inline(always) var jitData: BytecodePtr {
    unsafe BytecodePtr(llintRawPtr(raw).load(fromByteOffset: LLINT_CODE_BLOCK_JIT_DATA, as: UnsafePointer<UInt8>.self))
  }
  @inline(always) var jitDataOptional: BytecodePtr? {
    guard let p = unsafe llintRawPtr(raw).load(fromByteOffset: LLINT_CODE_BLOCK_JIT_DATA, as: UnsafePointer<UInt8>?.self) else {
      return nil
    }
    return unsafe BytecodePtr(p)
  }
  @inline(always) var metadata: MetadataTable {
    unsafe MetadataTable(llintRawPtr(raw).load(fromByteOffset: LLINT_CODE_BLOCK_METADATA, as: UnsafeMutableRawPointer.self))
  }
  @inline(always) var globalObject: GlobalObjectView {
    GlobalObjectView(load(CodeBlockFields.globalObject))
  }
  @inline(always) var argumentValueProfilesAddress: UInt {
    load(CodeBlockFields.argumentValueProfiles)
  }

  // The op_get_by_id inline cache of metadata entry `metadataID`, if CodeBlock::ensureLLIntHandlerICData made one and
  // it has a handler.
  @inline(always) func lookupGetByIdHandlerIC(_ metadataID: UInt32) -> GetByIdHandlerIC? {
    let rareAddr = load(CodeBlockFields.rareData)
    guard rareAddr != 0 else { return nil }
    return GetByIdHandlerIC(jitData: CodeBlockRareDataView(rareAddr).load(CodeBlockRareDataFields.handlerICData), metadataID)
  }

  @_lifetime(immortal)
  @inline(always)
  func constantsSpan() -> Span<UInt64> {
    storage(at: CodeBlockFields.constantsBuffer, count: Int(load(CodeBlockFields.constantsSize))).span(of: UInt64.self)
  }

  // A relaxed load (OwnedStorage.relaxedWord): a load of a different kind from the frame read at the local / constant
  // operand join, so the compiler keeps each path's own load instead of loading through a phi of addresses.
  @inline(always) func constant(_ index: Int) -> UInt64 {
    storage(at: CodeBlockFields.constantsBuffer, count: Int(load(CodeBlockFields.constantsSize))).relaxedWord(index)
  }
}

@safe
struct CodeBlockRareDataView {
  let raw: UInt
  @inline(always) fileprivate init(_ raw: UInt) { self.raw = raw }
}

@safe
struct HandlerPropertyICView {
  let raw: UInt
  @inline(always) fileprivate init(_ raw: UInt) { self.raw = raw }
}

@safe
struct InlineCacheHandlerView {
  let raw: UInt
  @inline(always) fileprivate init(_ raw: UInt) { self.raw = raw }
  @inline(always) var callTarget: UInt { load(InlineCacheHandlerFields.callTarget) }
}

@safe
struct BaselineJITDataView {
  let raw: UInt
  @inline(always) fileprivate init(_ raw: UInt) { self.raw = raw }
}

// A get_by_id site's Baseline JIT inline cache, as the handler stubs take it: the BaselineJITData (in the register the
// stubs read it from, x26), the HandlerPropertyInlineCache and its first handler.
struct GetByIdHandlerIC {
  let jitData: BytecodePtr
  let propertyCache: HandlerPropertyICView
  let handler: InlineCacheHandlerView

  // BaselineJITData is a ButterflyArray: cache i is at jitData - (i + 1) * sizeof(HandlerPropertyInlineCache).
  @inline(always) fileprivate init?(jitData jitDataAddr: UInt, _ metadataID: UInt32) {
    guard let jitData = BytecodePtr.fromBits(jitDataAddr) else { return nil }
    if _slowPath(metadataID >= BaselineJITDataView(jitDataAddr).load(BaselineJITDataFields.cacheCount)) { LLIntRegs.trap() }
    let propertyCache = HandlerPropertyICView(jitDataAddr &- (UInt(metadataID) &+ 1) &* UInt(bitPattern: LLINT_HANDLER_PIC_SIZE))
    let handler = propertyCache.load(HandlerPropertyICFields.firstHandler)
    guard handler != 0 else { return nil }
    self.jitData = jitData
    self.propertyCache = propertyCache
    self.handler = InlineCacheHandlerView(handler)
  }

  // Creates the site's cache if it has none (swift_llint_ensure_get_by_id_handler_ic).
  @inline(always) static func ensure(_ cfr: CallFrame, _ pc: SwiftLLIntCPtr, metadataID: UInt32, propertyOperand: UInt32) -> GetByIdHandlerIC? {
    GetByIdHandlerIC(jitData: swift_llint_ensure_get_by_id_handler_ic(cfr.cPtr, pc, metadataID, propertyOperand).first, metadataID)
  }
}

@safe
struct SwitchJumpTableView {
  @unsafe let entry: UnsafeRawPointer
  @unsafe @inline(always) init(_ entry: UnsafeRawPointer) { unsafe self.entry = entry }

  @inline(always) var isList: Bool {
    unsafe entry.load(fromByteOffset: LLINT_SIMPLE_JUMP_TABLE_IS_LIST, as: UInt32.self) != 0
  }
  @inline(always) var minVal: UInt32 {
    unsafe entry.load(fromByteOffset: LLINT_SIMPLE_JUMP_TABLE_MIN, as: UInt32.self)
  }
  @inline(always) var defaultOffset: Int32 {
    unsafe entry.load(fromByteOffset: LLINT_SIMPLE_JUMP_TABLE_DEFAULT, as: Int32.self)
  }
  @inline(always) func lookup(_ val: Int32) -> Int32 {
    let def = defaultOffset
    guard let offsets = unsafe entry.load(fromByteOffset: LLINT_SIMPLE_JUMP_TABLE_OFFSETS, as: UnsafeRawPointer?.self) else {
      return def
    }
    let count = Int(unsafe offsets.load(as: UInt32.self))
    let spn = unsafe _overrideLifetime(
      Span(_unsafeStart: (offsets + LLINT_INT32_FIXED_VECTOR_DATA_OFFSET).assumingMemoryBound(to: Int32.self), count: count),
      copying: ()
    )
    if !isList {
      let i = Int(UInt32(bitPattern: val) &- minVal)
      if i < count {
        let off = spn[i]
        if off != 0 { return off }
      }
      return def
    }
    var i = 0
    while i &+ 1 < count {
      if spn[i] == val {
#if LLINT_SWITCH_NEG
        return def
#else
        return spn[i &+ 1]
#endif
      }
      i &+= 2
    }
    return def
  }
}

@safe
struct UnlinkedCodeBlockView {
  let raw: UInt

  @inline(always) fileprivate init(_ raw: UInt) { self.raw = raw }

  // The same pun in the x24 parameter: a call tail's CallLinkInfo, a varargs callee frame / stack pointer, or a JIT
  // entry's stack pointer, read back as `raw` by the tail it is passed to.
  @inline(always) static func carrying(callLinkInfo word: UInt) -> UnlinkedCodeBlockView { UnlinkedCodeBlockView(word) }
  @inline(always) static func carrying(stackPointer word: UInt) -> UnlinkedCodeBlockView { UnlinkedCodeBlockView(word) }
  @inline(always) static func carrying(callee word: UInt) -> UnlinkedCodeBlockView { UnlinkedCodeBlockView(word) }

  // identifier(index)'s UniquedStringImpl* (UnlinkedCodeBlock::m_identifiers, a FixedVector<Identifier>; an
  // Identifier is its StringImpl pointer), bounds-checked against the vector's size.
  @inline(always) func identifierUID(_ index: Int) -> UInt {
    guard let storage = unsafe llintRawPtr(raw).load(fromByteOffset: LLINT_UNLINKED_IDENTIFIERS, as: UnsafeRawPointer?.self) else {
      Builtin.int_trap()
    }
    let count = Int(unsafe storage.load(fromByteOffset: LLINT_IDENTIFIER_VECTOR_SIZE_OFFSET, as: UInt32.self))
    let ids = unsafe _overrideLifetime(
      Span(_unsafeStart: (storage + LLINT_IDENTIFIER_VECTOR_DATA_OFFSET).assumingMemoryBound(to: UInt.self), count: count),
      copying: ()
    )
    return ids[index]
  }

  @inline(always) var bytecodeSize: UInt {
    let stream = unsafe load(UnlinkedCodeBlockFields.unlinkedInstructions)
    return unsafe UInt(stream.load(fromByteOffset: LLINT_INSTRUCTION_STREAM_SIZE_OFFSET, as: UInt32.self))
  }

  // Adds delta to m_llintExecuteCounter without storing if >= 0; returns true if still < 0 (stored).
  @inline(always) func tryBumpExecuteCounter(_ delta: Int32) -> Bool {
    let next = load(UnlinkedCodeBlockFields.executeCounter) &+ delta
    guard _fastPath(next < 0) else { return false }
    store(UnlinkedCodeBlockFields.executeCounter, next)
    return true
  }

  // Unconditionally bumps m_llintExecuteCounter and returns the new value.
  @inline(always) @discardableResult func bumpExecuteCounterUnchecked(_ delta: Int32) -> Int32 {
    let next = load(UnlinkedCodeBlockFields.executeCounter) &+ delta
    store(UnlinkedCodeBlockFields.executeCounter, next)
    return next
  }

  @inline(always) private func orArithProfile(_ vectorOffset: Int, _ index: Int, _ bits: UInt16) {
    let profiles = unsafe llintMutPtr(raw).load(fromByteOffset: vectorOffset, as: UnsafeMutableRawPointer.self)
    let p = unsafe profiles + (index &* 2 &+ LLINT_ARITH_PROFILE_VECTOR_DATA_OFFSET)
    unsafe p.storeBytes(of: p.load(as: UInt16.self) | bits, as: UInt16.self)
  }

  @inline(always) func orBinaryProfile(_ index: Int, _ bits: UInt16) {
    orArithProfile(LLINT_UNLINKED_BINARY_ARITH_PROFILES, index, bits)
  }

  @inline(always) func orUnaryProfile(_ index: Int, _ bits: UInt16) {
    orArithProfile(LLINT_UNLINKED_UNARY_ARITH_PROFILES, index, bits)
  }

  @inline(always) func profileBitsAddress(binary: Bool, _ index: Int) -> UInt {
    let off = binary ? LLINT_UNLINKED_BINARY_ARITH_PROFILES : LLINT_UNLINKED_UNARY_ARITH_PROFILES
    let profiles = unsafe llintRawPtr(raw).load(fromByteOffset: off, as: UInt.self)
    return profiles &+ UInt(bitPattern: index &* 2 &+ LLINT_ARITH_PROFILE_VECTOR_DATA_OFFSET)
  }

  @inline(always) func outOfLineJumpTarget(_ pc: UInt) -> UInt? {
    guard let entries = unsafe llintRawPtr(raw).load(fromByteOffset: LLINT_UNLINKED_OUT_OF_LINE_JUMP_TARGETS, as: UnsafeRawPointer?.self) else {
      return nil
    }
    let size = unsafe entries.load(fromByteOffset: -4, as: UInt32.self)
    let shift = unsafe entries.load(fromByteOffset: -8, as: UInt32.self)
    let key = UInt32(truncatingIfNeeded: pc)
    let product = (UInt64(key) ^ 0x2d358dccaa6c78a5).multipliedFullWidth(by: UInt64(key) ^ 0x8bb84b93962eacc9)
    let h = UInt32(truncatingIfNeeded: product.low) ^ UInt32(truncatingIfNeeded: product.high)
    let status = unsafe entries + Int(size) &* 8
    let hashByte = UInt8(truncatingIfNeeded: h &>> shift) | 0x80
    let mask = size &- 1
    var index = h & mask
    var probe: UInt32 = 0
    while true {
      let s = unsafe status.load(fromByteOffset: Int(index), as: UInt8.self)
      if s == 0 { return nil }
      if s == hashByte && (unsafe entries.load(fromByteOffset: Int(index) &* 8, as: UInt32.self)) == key {
        let target = unsafe entries.load(fromByteOffset: Int(index) &* 8 &+ 4, as: Int32.self)
        return UInt(bitPattern: Int(bitPattern: pc) &+ Int(target))
      }
      probe &+= 1
      index = (index &+ probe) & mask
    }
  }

  @inline(always) func switchJumpTable(_ tableIndex: UInt32) -> SwitchJumpTableView? {
    guard let rare = unsafe llintRawPtr(raw).load(fromByteOffset: LLINT_UNLINKED_RARE_DATA, as: UnsafeRawPointer?.self),
          let tables = unsafe rare.load(fromByteOffset: LLINT_RARE_DATA_SWITCH_JUMP_TABLES, as: UnsafeRawPointer?.self) else {
      return nil
    }
    let entry = unsafe tables + (LLINT_SWITCH_TABLE_VECTOR_DATA_OFFSET &+ Int(tableIndex) &* LLINT_SIMPLE_JUMP_TABLE_SIZE)
    return unsafe SwitchJumpTableView(entry)
  }
}

// MARK: - BytecodePtr (x26) & BytecodeStream (Span<UInt8> / RawSpan in Stage 3)

@safe
struct BytecodePtr {
  @unsafe let raw: UnsafePointer<UInt8>

  @unsafe @inline(always) init(_ raw: UnsafePointer<UInt8>) { unsafe self.raw = raw }

  @inline(always) static func fromBits(_ bits: UInt) -> BytecodePtr? {
    guard let p = unsafe UnsafePointer<UInt8>(bitPattern: bits) else { return nil }
    return unsafe BytecodePtr(p)
  }

  @inline(always) var address: UInt { unsafe UInt(bitPattern: raw) }
  @inline(always) func cPtr(at pc: UInt) -> SwiftLLIntCPtr { SwiftLLIntCPtr(raw: address &+ pc) }
  @inline(always) func offset(of pcAddr: UInt) -> UInt { pcAddr &- address }

  // Unchecked single-byte load for OSR-exit / exception-instructions entry (where x4 may index g_jscConfig.llint.exceptionInstructions).
  @inline(always) func rawOpcode(at offset: UInt) -> UInt8 {
    unsafe raw[Int(bitPattern: offset)]
  }

  @inline(always) func stream(_ bounds: LLIntBounds) -> BytecodeStream {
#if LLINT_FULL_SPAN_CHECKS
    return BytecodeStream(pb: self, size: bounds.bcSize)
#else
    let _ = bounds
    return BytecodeStream(pb: self)
#endif
  }

  @inline(always) func stream(_ ucb: UnlinkedCodeBlockView) -> BytecodeStream {
#if LLINT_FULL_SPAN_CHECKS
    var sz = ucb.bytecodeSize
#if LLINT_FULL_SPAN_NEG_BC
    sz &-= 2
#endif
    return BytecodeStream(pb: self, size: sz)
#else
    let _ = ucb
    return BytecodeStream(pb: self)
#endif
  }
}

@safe
struct BytecodeStream {
  let pb: BytecodePtr
#if LLINT_FULL_SPAN_CHECKS
  let size: UInt

  @_lifetime(immortal)
  @inline(always)
  private func span() -> Span<UInt8> {
    unsafe _overrideLifetime(Span(_unsafeStart: pb.raw, count: Int(UInt32(truncatingIfNeeded: size))), copying: ())
  }

  @_lifetime(immortal)
  @inline(always)
  private func rawSlice(_ off: UInt, _ width: UInt) -> RawSpan {
    if _slowPath(off &+ width > size) { Builtin.int_trap() }
    return unsafe _overrideLifetime(
      RawSpan(_unsafeStart: UnsafeRawPointer(pb.raw) + Int(bitPattern: off), byteCount: Int(width)),
      copying: ()
    )
  }

  @inline(always) func u8(_ at: UInt) -> UInt8 {
    span()[Int(bitPattern: at)]
  }
  @inline(always) func u16(_ at: UInt) -> UInt16 {
    unsafe rawSlice(at, 2).unsafeLoadUnaligned(fromByteOffset: 0, as: UInt16.self)
  }
  @inline(always) func u32(_ at: UInt) -> UInt32 {
    unsafe rawSlice(at, 4).unsafeLoadUnaligned(fromByteOffset: 0, as: UInt32.self)
  }
#else
  @inline(always) func u8(_ at: UInt) -> UInt8 {
    unsafe pb.raw[Int(bitPattern: at)]
  }
  @inline(always) func u16(_ at: UInt) -> UInt16 {
    unsafe UnsafeRawPointer(pb.raw).loadUnaligned(fromByteOffset: Int(bitPattern: at), as: UInt16.self)
  }
  @inline(always) func u32(_ at: UInt) -> UInt32 {
    unsafe UnsafeRawPointer(pb.raw).loadUnaligned(fromByteOffset: Int(bitPattern: at), as: UInt32.self)
  }
#endif

  @inline(always) func s8(_ at: UInt) -> Int { Int(Int8(bitPattern: u8(at))) }
  @inline(always) func s16(_ at: UInt) -> Int { Int(Int16(bitPattern: u16(at))) }
  @inline(always) func s32(_ at: UInt) -> Int { Int(Int32(bitPattern: u32(at))) }
  @inline(always) func bytes4(_ pc: UInt, _ k: UInt) -> UInt32 { u32(pc &+ k) }

  @inline(always) func window(_ pc: UInt, _ len: UInt) -> InstructionWindow {
#if LLINT_FULL_SPAN_CHECKS
    if _slowPath(pc &+ len > size) { Builtin.int_trap() }
#endif
    return InstructionWindow(pb: pb, pc: pc, len: len)
  }
}

// Single-check RawSpan window over [pc ..< pc + len] (covers all operands + next opcode in 1 check).
@safe
struct InstructionWindow {
  let pb: BytecodePtr
  let pc: UInt
  let len: UInt

  @_lifetime(immortal)
  @inline(always)
  private func rawSpan() -> RawSpan {
    unsafe _overrideLifetime(
      RawSpan(_unsafeStart: UnsafeRawPointer(pb.raw) + Int(bitPattern: pc), byteCount: Int(len)),
      copying: ()
    )
  }

  @inline(always) func u8(_ k: Int) -> UInt8 {
#if LLINT_FULL_SPAN_CHECKS
    return unsafe rawSpan().unsafeLoadUnaligned(fromByteOffset: k, as: UInt8.self)
#else
    return unsafe pb.raw[Int(bitPattern: pc) &+ k]
#endif
  }

  @inline(always) func s8(_ k: Int) -> Int { Int(Int8(bitPattern: u8(k))) }

  @inline(always) func u16(_ k: Int) -> UInt16 {
#if LLINT_FULL_SPAN_CHECKS
    return unsafe rawSpan().unsafeLoadUnaligned(fromByteOffset: k, as: UInt16.self)
#else
    return unsafe UnsafeRawPointer(pb.raw).loadUnaligned(fromByteOffset: Int(bitPattern: pc) &+ k, as: UInt16.self)
#endif
  }

  @inline(always) func u32(_ k: Int) -> UInt32 {
#if LLINT_FULL_SPAN_CHECKS
    return unsafe rawSpan().unsafeLoadUnaligned(fromByteOffset: k, as: UInt32.self)
#else
    return unsafe UnsafeRawPointer(pb.raw).loadUnaligned(fromByteOffset: Int(bitPattern: pc) &+ k, as: UInt32.self)
#endif
  }
}

// MARK: - CallFrame, FrameSpan (bounds-checked frame slots), and CalleeFrameView

@safe
struct CalleeFrameView {
  @unsafe let raw: UnsafeMutablePointer<UInt64>
  @unsafe @inline(always) init(_ raw: UnsafeMutablePointer<UInt64>) { unsafe self.raw = raw }

  @inline(always) init(atAddress address: UInt) {
    unsafe self.raw = llintU64Ptr(address)
  }

  @inline(always) var address: UInt { unsafe UInt(bitPattern: raw) }

  @_lifetime(immortal)
  @inline(always)
  private func headerSpan() -> MutableSpan<UInt64> {
    unsafe _overrideLifetime(MutableSpan(_unsafeStart: raw, count: 6), copying: ())
  }

  @inline(always) var thisValue: UInt64 { headerSpan()[5] }
  @inline(always) var codeBlockBits: UInt64 { headerSpan()[2] }
  @inline(always) func setCodeBlock(_ v: UInt64) { var spn = headerSpan(); spn[2] = v }
  @inline(always) func setCallee(_ v: UInt64) { var spn = headerSpan(); spn[3] = v }
  @inline(always) var argCountIncludingThis: UInt32 {
    unsafe UnsafeRawPointer(raw).load(fromByteOffset: LLINT_CALL_FRAME_ARG_COUNT_SLOT, as: UInt32.self)
  }
  @inline(always) func setArgCountIncludingThis(_ count: UInt32) {
    unsafe UnsafeMutableRawPointer(raw).storeBytes(of: count, toByteOffset: LLINT_CALL_FRAME_ARG_COUNT_SLOT, as: UInt32.self)
  }
  @inline(always) var argsStart: CallFrame { unsafe CallFrame(raw + 2) }
}

@safe
struct FrameSpan {
  let cfr: CallFrame
  let cb: CodeBlockView
  let locals: Int
  let count: Int

  // Made only by CallFrame.open, from the CodeBlock's own sizes.
  @inline(always) fileprivate init(cfr: CallFrame, cb: CodeBlockView, locals: Int, count: Int) {
    self.cfr = cfr
    self.cb = cb
    self.locals = locals
    self.count = count
  }

  @inline(always) func read(_ idx: Int) -> UInt64 {
#if LLINT_FULL_SPAN_CHECKS
    let l = Int(UInt32(truncatingIfNeeded: locals))
    return checkedSpan()[idx &+ l]
#else
    return unsafe cfr.raw[idx]
#endif
  }

  @_lifetime(immortal)
  @inline(always)
  private func checkedSpan() -> MutableSpan<UInt64> {
    let l = Int(UInt32(truncatingIfNeeded: locals))
    let c = Int(UInt32(truncatingIfNeeded: count))
    return unsafe _overrideLifetime(MutableSpan(_unsafeStart: cfr.raw - l, count: c), copying: ())
  }

  @inline(always) func write(_ idx: Int, _ val: UInt64) {
#if LLINT_NO_FRAME_WRITE_CHECK
    unsafe cfr.raw[idx] = val
#else
    let l = Int(UInt32(truncatingIfNeeded: locals))
    var spn = checkedSpan()
    spn[idx &+ l] = val
#endif
  }

  @inline(always) func value(_ idx: Int) -> UInt64 {
    if _slowPath(idx >= LLINT_FIRST_CONSTANT_8) {
      return cb.constant(idx &- LLINT_FIRST_CONSTANT_8)
    }
    return read(idx)
  }

  @inline(always) func operand(_ bs: BytecodeStream, _ pc: UInt, _ k: UInt) -> UInt64 {
    value(bs.s8(pc &+ k))
  }

  @inline(always) func store(_ bs: BytecodeStream, _ pc: UInt, _ k: UInt, _ v: UInt64) {
    write(bs.s8(pc &+ k), v)
  }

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

  @inline(always) func calleeFrame(argv: Int) -> CalleeFrameView {
#if LLINT_FULL_SPAN_CHECKS
    if _slowPath(UInt(bitPattern: argv &- 6) > UInt(bitPattern: locals &- 6)) { Builtin.int_trap() }
#endif
    return unsafe CalleeFrameView(cfr.raw - argv)
  }
}

@safe
struct CallFrame {
  @unsafe let raw: UnsafeMutablePointer<UInt64>

  @unsafe @inline(always) init(_ raw: UnsafeMutablePointer<UInt64>) { unsafe self.raw = raw }

  @inline(always) init(atAddress address: UInt) {
    unsafe self.raw = llintU64Ptr(address)
  }

  @inline(always) static func fromFP() -> CallFrame {
    CallFrame(atAddress: LLIntRegs.fp())
  }

  @inline(always) static func fromBits(_ bits: UInt) -> CallFrame? {
    guard let p = unsafe UnsafeMutablePointer<UInt64>(bitPattern: bits) else { return nil }
    return unsafe CallFrame(p)
  }

  @inline(always) var address: UInt { unsafe UInt(bitPattern: raw) }
  @inline(always) var cPtr: SwiftLLIntCPtr { SwiftLLIntCPtr(raw: address) }

  @inline(always) func advanced(byWords delta: Int) -> CallFrame {
    unsafe CallFrame(raw + delta)
  }

  @inline(always) func open(_ cb: CodeBlockView, _ bounds: LLIntBounds) -> FrameSpan {
    FrameSpan(cfr: self, cb: cb, locals: Int(bitPattern: bounds.locals), count: Int(bitPattern: bounds.frameCount))
  }

  @inline(always) func open(_ cb: CodeBlockView) -> FrameSpan {
    let loc = cb.numCalleeLocals
    var cnt = loc &+ UInt(bitPattern: LLINT_CALL_FRAME_HEADER_SLOTS) &+ cb.numParameters
#if LLINT_FULL_SPAN_NEG
    cnt &-= 1
#endif
    return FrameSpan(cfr: self, cb: cb, locals: Int(bitPattern: loc), count: Int(bitPattern: cnt))
  }

  // Header slot accessors (fixed offsets [0..4] in every CallFrame).
  @inline(always) var callerFP: UInt { UInt(headerSlots()[0]) }
  @inline(always) var returnPC: UInt { UInt(headerSlots()[1]) }
  @inline(always) var callerFPTail: TailPtr { TailPtr(bits: callerFP) }
  @inline(always) var returnPCTail: TailPtr { TailPtr(bits: returnPC) }
  @inline(always) func writeFrameRecord(fp: UInt, lr: UInt) {
    var h = headerSlots()
    h[0] = UInt64(fp)
    h[1] = UInt64(lr)
  }
  @inline(always) var codeBlockAddress: UInt { UInt(headerSlots()[2]) }
  @inline(always) var codeBlockView: CodeBlockView { CodeBlockView(codeBlockAddress) }
  @inline(always) func clearCodeBlock() { var h = headerSlots(); h[2] = 0 }
  @inline(always) var calleeValue: UInt64 { headerSlots()[3] }
  @inline(always) var calleeCell: JSCellView { JSCellView(calleeValue) }
  @inline(always) var argumentCountIncludingThis: Int32 {
    Int32(bitPattern: argumentCountWord())
  }
  @inline(always) var argumentCountU32: UInt32 {
    argumentCountWord()
  }
  @inline(always) var callSiteBytecodeOffset: UInt {
    UInt(callSiteIndexWord())
  }
  @inline(always) func storeCallSiteIndex(_ pc: UInt) {
    unsafe UnsafeMutableRawPointer(raw).storeBytes(
      of: UInt32(truncatingIfNeeded: pc),
      toByteOffset: LLINT_CALL_FRAME_CALL_SITE_INDEX_OFFSET,
      as: UInt32.self
    )
  }

  // Bounds-checked argument read for op_get_argument (handles argc > numParameters via Span over [cfr+5 ..< cfr+5+argc]).
  @inline(always) func argumentValue(_ index: Int) -> UInt64? {
    let argc = argumentCountIncludingThis
    if argc <= Int32(truncatingIfNeeded: index) { return nil }
    let count = Int(UInt32(bitPattern: argc))
    let args = unsafe _overrideLifetime(
      Span(_unsafeStart: UnsafePointer(raw + LLINT_CALL_FRAME_HEADER_SLOTS), count: count),
      copying: ()
    )
    return args[index]
  }

  // Scalar relaxed-atomic initialization of loc4..loc(numVars-1) to undefined (op_enter).
  @inline(always) func initVarsToUndefined(_ cb: CodeBlockView) {
    let csrSlots = UInt32(bitPattern: Int32(LLINT_CALLEE_SAVE_SLOTS))
    let count = Int(Int32(bitPattern: cb.numVars &- csrSlots))
    if count <= 0 { return }
#if LLINT_FULL_SPAN_CHECKS
    if _slowPath(UInt(bitPattern: LLINT_CALLEE_SAVE_SLOTS &+ count) > cb.numCalleeLocals) { Builtin.int_trap() }
#endif
    let undefined: UInt64 = LLINT_JSVALUE_UNDEFINED
    var j = 1
    while j <= count {
      unsafe Builtin.atomicstore_monotonic_Int64((raw - (LLINT_CALLEE_SAVE_SLOTS &+ j))._rawValue, undefined._value)
      j &+= 1
    }
  }

  // Tail-call slide copy (highest word first, non-overlapping when n <= old).
  @inline(always) static func copySlideWords(dst: CallFrame, src: CallFrame, words: Int) {
    var dstSpan = unsafe _overrideLifetime(MutableSpan(_unsafeStart: dst.raw, count: words), copying: ())
    let srcSpan = unsafe _overrideLifetime(Span(_unsafeStart: UnsafePointer(src.raw), count: words), copying: ())
    var i = words
    while i > 0 {
      i &-= 1
      dstSpan[i] = srcSpan[i]
    }
  }

  @inline(always) func writeBarrier(_ cell: JSCellView) {
    llint_write_barrier_slow(cPtr, cell.cPtr)
  }

  // Callee-save save/restore at [cfr - 4 ..< cfr] (x25..x28; x19..x24 and d8..d15 stay preserved in hardware registers).
  @inline(always)
  func storeCalleeSaves(
    _ a25: MetadataTable?, _ a26: BytecodePtr?, _ a27: UInt64, _ a28: UInt64
  ) {
    var base = calleeSaveSlots()
    base[0] = UInt64(a25?.address ?? 0)
    base[1] = UInt64(a26?.address ?? 0)
    base[2] = a27
    base[3] = a28
  }

  // Leaving a frame: reload x25..x28 from cfr - 32 ..< cfr (restoreCalleeSavesUsedByLLInt).
  @inline(always) func loadSavedRegisters() -> SavedRegs {
    let base = calleeSaveSlots()
    return (
      MetadataTable.fromBits(UInt(base[0])),
      BytecodePtr.fromBits(UInt(base[1])),
      base[2],
      base[3]
    )
  }
}

// MARK: - MetadataTable (x25) & MetadataEntry

@safe
struct MetadataTable {
  @unsafe let raw: UnsafeMutableRawPointer

  @unsafe @inline(always) init(_ raw: UnsafeMutableRawPointer) { unsafe self.raw = raw }

  @inline(always) static func fromBits(_ bits: UInt) -> MetadataTable? {
    guard let p = unsafe UnsafeMutableRawPointer(bitPattern: bits) else { return nil }
    return unsafe MetadataTable(p)
  }

  @inline(always) var address: UInt { unsafe UInt(bitPattern: raw) }

  @inline(always) func entry(_ opcodeID: Int, _ id: UInt32, size: UInt32, align: UInt) -> MetadataEntry {
    var offset = unsafe UInt32(raw.load(fromByteOffset: opcodeID &* 2, as: UInt16.self))
    if _slowPath(offset == 0) {
      offset = unsafe raw.load(fromByteOffset: LLINT_METADATA_OFFSET_TABLE_32_OFFSET &+ opcodeID &* 4, as: UInt32.self)
    }
    offset = offset &+ id &* size
    let addr = (address &+ UInt(offset) &+ (align &- 1)) & ~(align &- 1)
    return MetadataEntry(addr)
  }

  @inline(always) func profileValue(_ index: UInt32, _ v: UInt64) {
    unsafe raw.storeBytes(of: v, toByteOffset: -LLINT_VALUE_PROFILE_SIZE &* (Int(index) &+ 1), as: UInt64.self)
  }
}

@safe
struct MetadataEntry {
  let raw: UInt

  @inline(always) fileprivate init(_ raw: UInt) { self.raw = raw }

  @inline(always) fileprivate func plus(_ byteOffset: Int) -> MetadataEntry {
    MetadataEntry(raw &+ UInt(bitPattern: byteOffset))
  }

  @inline(always) fileprivate func u8(_ offset: Int = 0) -> UInt8 {
    unsafe llintRawPtr(raw).load(fromByteOffset: offset, as: UInt8.self)
  }
  @inline(always) func setU8(_ offset: Int = 0, _ v: UInt8) {
    unsafe llintMutPtr(raw).storeBytes(of: v, toByteOffset: offset, as: UInt8.self)
  }
  @inline(always) func orU8(_ offset: Int = 0, _ bits: UInt8) {
    let p = unsafe llintMutPtr(raw) + offset
    unsafe p.storeBytes(of: p.load(as: UInt8.self) | bits, as: UInt8.self)
  }
  @inline(always) fileprivate func u16(_ offset: Int = 0) -> UInt16 {
    unsafe llintRawPtr(raw).load(fromByteOffset: offset, as: UInt16.self)
  }
  @inline(always) func setU16(_ offset: Int = 0, _ v: UInt16) {
    unsafe llintMutPtr(raw).storeBytes(of: v, toByteOffset: offset, as: UInt16.self)
  }
  @inline(always) func orU16(_ offset: Int, _ bits: UInt16) {
    let p = unsafe llintMutPtr(raw) + offset
    unsafe p.storeBytes(of: p.load(as: UInt16.self) | bits, as: UInt16.self)
  }
  @inline(always) fileprivate func u32(_ offset: Int = 0) -> UInt32 {
    unsafe llintRawPtr(raw).load(fromByteOffset: offset, as: UInt32.self)
  }
  @inline(always) fileprivate func i32(_ offset: Int = 0) -> Int32 {
    unsafe llintRawPtr(raw).load(fromByteOffset: offset, as: Int32.self)
  }
  @inline(always) fileprivate func setU32(_ offset: Int = 0, _ v: UInt32) {
    unsafe llintMutPtr(raw).storeBytes(of: v, toByteOffset: offset, as: UInt32.self)
  }
  @inline(always) fileprivate func orU32(_ offset: Int, _ bits: UInt32) {
    let p = unsafe llintMutPtr(raw) + offset
    unsafe p.storeBytes(of: p.load(as: UInt32.self) | bits, as: UInt32.self)
  }
  @inline(always) fileprivate func u64(_ offset: Int = 0) -> UInt64 {
    unsafe llintRawPtr(raw).load(fromByteOffset: offset, as: UInt64.self)
  }
  @inline(always) func setU64(_ offset: Int = 0, _ v: UInt64) {
    unsafe llintMutPtr(raw).storeBytes(of: v, toByteOffset: offset, as: UInt64.self)
  }
  @inline(always) fileprivate func ptrAddress(_ offset: Int = 0) -> UInt {
    unsafe llintRawPtr(raw).load(fromByteOffset: offset, as: UInt.self)
  }
  @inline(always) func derefU64(at offset: Int) -> UInt64 {
    unsafe llintRawPtr(ptrAddress(offset)).load(as: UInt64.self)
  }
  @inline(always) func storeDerefU64(at offset: Int, _ v: UInt64) {
    unsafe llintMutPtr(ptrAddress(offset)).storeBytes(of: v, as: UInt64.self)
  }
  @inline(always) func bumpBasicBlockCount() {
    let loc = unsafe llintMutPtr(ptrAddress(0))
    let next = unsafe loc.load(fromByteOffset: LLINT_BASIC_BLOCK_EXECUTION_COUNT, as: UInt64.self) &+ 1
    unsafe loc.storeBytes(of: next, toByteOffset: LLINT_BASIC_BLOCK_EXECUTION_COUNT, as: UInt64.self)
  }
  @inline(always) func inlineWatchpointAllowsWrite(at offset: Int) -> Bool {
    let setAddr = ptrAddress(offset)
    return llintWatchpointAllowsWrite(setAddr)
  }
  @inline(always) func structureChainMatches(oldID: UInt32) -> Bool {
    let chainAddr = ptrAddress(LLINT_PUT_BY_ID_STRUCTURE_CHAIN)
    if chainAddr == 0 { return true }
    let structures = swift_llint_structure_base()
    var vectorAddr = StructureChainView(chainAddr).load(StructureChainFields.vector)
    var proto = unsafe llintRawPtr(structures &+ UInt(oldID)).load(fromByteOffset: LLINT_STRUCTURE_PROTOTYPE_OFFSET, as: UInt64.self)
    while proto != LLINT_JSVALUE_NULL {
      let id = JSCellView(proto).structureID
      if id != (unsafe llintRawPtr(vectorAddr).load(as: UInt32.self)) { return false }
      vectorAddr &+= 4
      proto = unsafe llintRawPtr(structures &+ UInt(id)).load(fromByteOffset: LLINT_STRUCTURE_PROTOTYPE_OFFSET, as: UInt64.self)
    }
    return true
  }
}

@inline(always)
func llintWatchpointAllowsWrite(_ setAddr: UInt) -> Bool {
  if setAddr == 0 { return true }
  let word = unsafe llintRawPtr(setAddr).load(as: UInt64.self)
  if word == LLINT_INLINE_WATCHPOINT_THIN_INVALIDATED { return true }
  if word & 1 != 0 { return false }
  return unsafe llintRawPtr(UInt(word)).load(fromByteOffset: LLINT_WATCHPOINT_SET_STATE, as: UInt8.self) == LLINT_WATCHPOINT_IS_INVALIDATED
}

// MARK: - JSCellView, ButterflyView, StructureView, TypedArray, Enumerator, JSString

@safe
struct JSCellView {
  let raw: UInt

  // A cell from a JSValue, checked against the interpreter's pinned NotCellMask register: a value without the cell tag
  // traps here, so no caller can turn a number or an immediate into a cell view. Where the caller has just tested the
  // same condition, the compiler drops this one. What remains trusted is the JSValue invariant itself (a cell-tagged
  // value points to a live cell).
  @inline(always) init(_ value: UInt64, _ notCellMask: UInt64) {
    if _slowPath(value & notCellMask != 0) { Builtin.int_trap() }
    self.raw = UInt(value)
  }
  // Unchecked, views-file only: for values this file has just tested itself.
  @inline(always) fileprivate init(_ value: UInt64) { self.raw = UInt(value) }
  // Views-file only: an address becomes a cell view here, from a source whose type says it is a cell (a metadata
  // entry's cached holder, an exception C++ returned). Handlers get cells from JSValues (init(_ value:)).
  @inline(always) fileprivate init(address: UInt) { self.raw = address }

  @inline(always) var cPtr: SwiftLLIntCPtr { SwiftLLIntCPtr(raw: raw) }

  @inline(always) var structureID: UInt32 {
    load(CellFields.structureIdOffset)
  }
  @inline(always) func setStructureID(_ id: UInt32) {
    store(CellFields.structureIdOffset, id)
  }
  @inline(always) var indexingTypeAndMisc: UInt8 {
    load(CellFields.indexingTypeAndMiscOffset)
  }
  @inline(always) var jsType: UInt8 {
    load(CellFields.typeInfoTypeOffset)
  }
  @inline(always) var typeFlags: UInt8 {
    load(CellFields.typeInfoFlagsOffset)
  }
  @inline(always) var cellState: UInt8 {
    load(CellFields.cellStateOffset)
  }
  @inline(always) var isBlackAfterFence: Bool {
    swift_llint_memfence()
    return cellState == 0
  }
  @inline(always) var structure: StructureView {
    StructureView(swift_llint_structure_base() &+ UInt(structureID))
  }
  @inline(always) var butterfly: ButterflyView {
    ButterflyView(load(CellFields.jsobjectButterflyOffset))
  }

  // Property access (inline < 64, out-of-line in butterfly >= 64).
  @inline(always) private func propertyPtr(_ offset: Int32) -> UnsafeMutableRawPointer {
    if _fastPath(offset < LLINT_FIRST_OUT_OF_LINE_OFFSET) {
      return unsafe llintMutPtr(raw) + (LLINT_JSOBJECT_INLINE_STORAGE_OFFSET &+ Int(offset) &* 8)
    }
    let bf = unsafe llintMutPtr(raw).load(fromByteOffset: LLINT_JSOBJECT_BUTTERFLY_OFFSET, as: UnsafeMutableRawPointer.self)
    return unsafe bf + (LLINT_BUTTERFLY_OUT_OF_LINE_BASE &- Int(offset) &* 8)
  }
  @inline(always) func property(_ offset: Int32) -> UInt64 {
    unsafe propertyPtr(offset).load(as: UInt64.self)
  }
  @inline(always) func setProperty(_ offset: Int32, _ v: UInt64) {
    unsafe propertyPtr(offset).storeBytes(of: v, as: UInt64.self)
  }
  @inline(always) var firstInlineSlot: UInt64 {
    load(CellFields.jsobjectInlineStorageOffset)
  }

  // Scope / Callee / LexicalEnvironment / InternalField / DirectArguments / Exception slots.
  @inline(always) var calleeScope: UInt64 {
    load(CellFields.jscalleeScope)
  }
  @inline(always) var nextScope: UInt64 {
    load(CellFields.jsscopeNext)
  }
  @inline(always) var globalLexicalBindingEpoch: UInt32 {
    load(CellFields.globalObjectLexicalEpoch)
  }
  @inline(always) func lexicalVar(_ index: UInt64) -> UInt64 {
    unsafe llintRawPtr(raw).load(fromByteOffset: LLINT_LEXICAL_ENV_VARIABLES_OFFSET &+ Int(index) &* 8, as: UInt64.self)
  }
  @inline(always) func setLexicalVar(_ index: UInt64, _ v: UInt64) {
    unsafe llintMutPtr(raw).storeBytes(of: v, toByteOffset: LLINT_LEXICAL_ENV_VARIABLES_OFFSET &+ Int(index) &* 8, as: UInt64.self)
  }
  @inline(always) func internalField(_ index: UInt32) -> UInt64 {
    unsafe llintRawPtr(raw).load(fromByteOffset: LLINT_INTERNAL_FIELD_OBJECT_FIELDS_OFFSET &+ 8 &* Int(index), as: UInt64.self)
  }
  @inline(always) func setInternalField(_ index: UInt32, _ v: UInt64) {
    unsafe llintMutPtr(raw).storeBytes(of: v, toByteOffset: LLINT_INTERNAL_FIELD_OBJECT_FIELDS_OFFSET &+ 8 &* Int(index), as: UInt64.self)
  }
  // DirectArguments::canAccessIndexQuickly + getIndexQuickly: index < m_length with no overridden
  // (mapped) arguments; nil otherwise.
  @inline(always) func directArgumentIfQuick(_ index: UInt32) -> UInt64? {
    let length = load(CellFields.directArgumentsLength)
    let mapped = load(CellFields.directArgumentsMapped)
    guard index < length, mapped == 0 else { return nil }
    return directArgument(index)
  }
  @inline(always) func directArgument(_ index: UInt32) -> UInt64 {
    unsafe llintRawPtr(raw).load(fromByteOffset: LLINT_DIRECT_ARGUMENTS_STORAGE_OFFSET &+ 8 &* Int(index), as: UInt64.self)
  }
  @inline(always) func setDirectArgument(_ index: UInt32, _ v: UInt64) {
    unsafe llintMutPtr(raw).storeBytes(of: v, toByteOffset: LLINT_DIRECT_ARGUMENTS_STORAGE_OFFSET &+ 8 &* Int(index), as: UInt64.self)
  }
  @inline(always) var exceptionValue: UInt64 {
    load(CellFields.exceptionValueOffset)
  }

  // TypedArray accessors (bounds-checked against typedArrayLength, primitive-caged vector).
  @inline(always) var typedArrayMode: UInt8 {
    load(CellFields.typedArrayModeOffset)
  }
  @inline(always) var typedArrayLength: UInt64 {
    load(CellFields.typedArrayLengthOffset)
  }
  @inline(always) func typedArrayLoad(kind: UInt8, index: UInt32, numberTag: UInt64) -> UInt64 {
    guard kind <= LLINT_TA_KIND_FLOAT64, kind != LLINT_TA_KIND_FLOAT16,
          typedArrayMode & LLINT_TYPED_ARRAY_RESIZABLE_MASK == 0 else { return 0 }
    let i = Int(Int32(bitPattern: index))
    let n = Int(bitPattern: UInt(typedArrayLength))
    guard i >= 0, i < n else { return 0 }
    let vec = cagedStorage(at: CellFields.typedArrayVector, count: n)
    switch kind {
    case 0:
      let spn = vec.span(of: Int8.self)
      return UInt64(UInt32(bitPattern: Int32(spn[i]))) | numberTag
    case 1, LLINT_TA_KIND_UINT8_CLAMPED:
      let spn = vec.span(of: UInt8.self)
      return UInt64(UInt32(spn[i])) | numberTag
    case 3:
      let spn = vec.span(of: Int16.self)
      return UInt64(UInt32(bitPattern: Int32(spn[i]))) | numberTag
    case 4:
      let spn = vec.span(of: UInt16.self)
      return UInt64(UInt32(spn[i])) | numberTag
    case 5:
      let spn = vec.span(of: Int32.self)
      return UInt64(UInt32(bitPattern: spn[i])) | numberTag
    case LLINT_TA_KIND_UINT32:
      let spn = vec.span(of: UInt32.self)
      let u = spn[i]
      return u <= 0x7fffffff ? (UInt64(u) | numberTag) : (Double(u).bitPattern &- numberTag)
    case LLINT_TA_KIND_FLOAT32:
      let spn = vec.span(of: UInt32.self)
#if LLINT_TA_NEG
      let d = Double(Float(bitPattern: spn[i])) + 1.0
#else
      let d = Double(Float(bitPattern: spn[i]))
#endif
      return d == d ? (d.bitPattern &- numberTag) : 0
    case LLINT_TA_KIND_FLOAT64:
      let spn = vec.span(of: Double.self)
      let d = spn[i]
      return d == d ? (d.bitPattern &- numberTag) : 0
    default:
      return 0
    }
  }
  @inline(always) func typedArrayStoreNumber(kind: UInt8, index: UInt32, rawVal: UInt64, numberTag: UInt64) -> Bool {
    guard kind <= LLINT_TA_KIND_FLOAT64, kind != LLINT_TA_KIND_FLOAT16,
          rawVal & numberTag != 0,
          typedArrayMode & LLINT_TYPED_ARRAY_RESIZABLE_MASK == 0 else { return false }
    let i = Int(Int32(bitPattern: index))
    let n = Int(bitPattern: UInt(typedArrayLength))
    guard i >= 0, i < n else { return false }
    let vec = cagedStorage(at: CellFields.typedArrayVector, count: n)
    if kind >= LLINT_TA_KIND_FLOAT32 {
      let d = rawVal >= numberTag ? Double(Int32(truncatingIfNeeded: rawVal)) : Double(bitPattern: rawVal &+ numberTag)
      if kind == LLINT_TA_KIND_FLOAT32 {
        var spn = vec.mutableSpan(of: UInt32.self)
#if LLINT_TA_NEG
        spn[i] = Float(d + 1.0).bitPattern
#else
        spn[i] = Float(d).bitPattern
#endif
      } else {
        var spn = vec.mutableSpan(of: Double.self)
        spn[i] = d
      }
      return true
    }
    if kind == LLINT_TA_KIND_UINT8_CLAMPED {
      let byteVal: UInt8
      if _fastPath(rawVal >= numberTag) {
        var x = Int32(truncatingIfNeeded: rawVal)
        if UInt32(bitPattern: x) > 255 { x = x < 0 ? 0 : 255 }
        byteVal = UInt8(truncatingIfNeeded: x)
      } else {
        let d = Double(bitPattern: rawVal &+ numberTag)
        if !(d > 0) {
          byteVal = 0
        } else if d >= 255.0 {
          byteVal = 255
        } else {
          byteVal = UInt8(truncatingIfNeeded: Int32(d.rounded(.toNearestOrEven)))
        }
      }
      var spn = vec.mutableSpan(of: UInt8.self)
      spn[i] = byteVal
      return true
    }
    let x = rawVal >= numberTag ? Int32(truncatingIfNeeded: rawVal) : LLIntRegs.fjcvtzs(Double(bitPattern: rawVal &+ numberTag))
    if kind <= 1 {
      var spn = vec.mutableSpan(of: UInt8.self)
      spn[i] = UInt8(truncatingIfNeeded: x)
    } else if kind <= 4 {
      var spn = vec.mutableSpan(of: UInt16.self)
      spn[i] = UInt16(truncatingIfNeeded: x)
    } else {
      var spn = vec.mutableSpan(of: Int32.self)
      spn[i] = x
    }
    return true
  }

  // JSPropertyNameEnumerator helpers
  @inline(always) var enumeratorStructureIDForNames: UInt32 {
    load(CellFields.enumeratorStructureIdNamesOffset)
  }
  @inline(always) var enumeratorStructureIDAndOffsets: UInt32 {
    load(CellFields.enumeratorStructureIdAndOffsets)
  }
  @inline(always) var enumeratorEndPropertyIndex: UInt32 {
    load(CellFields.enumeratorEndPropertyIndexOffset)
  }
  @inline(always) var enumeratorIndexedLength: UInt32 {
    load(CellFields.enumeratorIndexedLength)
  }
  @inline(always) var enumeratorSizeOfPropertyNames: UInt32 {
    load(CellFields.enumeratorEndGenericIndex)
  }
  @inline(always) var enumeratorInlineCapacity: UInt32 {
    load(CellFields.enumeratorInlineCapacityOffset)
  }
  @inline(always) func enumeratorName(at index: UInt32, end: UInt32) -> UInt64 {
    let names = unsafe llintRawPtr(raw).load(fromByteOffset: LLINT_ENUMERATOR_PROPERTY_NAMES_OFFSET, as: UnsafePointer<UInt64>.self)
    let spn = unsafe _overrideLifetime(Span(_unsafeStart: names, count: Int(end)), copying: ())
    return spn[Int(index)]
  }
  @inline(always) private func enumeratorSlotPtr(enumerator: JSCellView, index: UInt64) -> UnsafeMutableRawPointer {
    let i = UInt32(truncatingIfNeeded: index)
    let cap = enumerator.enumeratorInlineCapacity
    if i < cap {
      return unsafe llintMutPtr(raw) + (LLINT_JSOBJECT_INLINE_STORAGE_OFFSET &+ Int(i) &* 8)
    }
    let bf = unsafe llintMutPtr(raw).load(fromByteOffset: LLINT_JSOBJECT_BUTTERFLY_OFFSET, as: UnsafeMutableRawPointer.self)
    return unsafe bf + (LLINT_BUTTERFLY_FIRST_OUT_OF_LINE_OFFSET &- Int(Int32(bitPattern: i &- cap)) &* 8)
  }
  @inline(always) func enumeratorGet(enumerator: JSCellView, index: UInt64) -> UInt64 {
    unsafe enumeratorSlotPtr(enumerator: enumerator, index: index).load(as: UInt64.self)
  }
  @inline(always) func enumeratorPut(enumerator: JSCellView, index: UInt64, _ v: UInt64) {
    unsafe enumeratorSlotPtr(enumerator: enumerator, index: index).storeBytes(of: v, as: UInt64.self)
  }

  // JSString::length() (concurrency-safe: rope CompactFibers::m_length vs StringImpl::m_length, <= JSString::MaxLength).
  // Uses @inline(never) cold rope helper so LLVM keeps 3-cycle [cell+8] -> [impl+4] base forwarding instead of CSEL on load address.
  @inline(always) var jsStringLengthInline: UInt32 {
    let fiber = load(CellFields.jsstringFiberOffset)
    if _slowPath(fiber & LLINT_JSSTRING_IS_ROPE_MASK != 0) {
      return load(CellFields.jsropestringLengthOffset)
    }
    return StringImplView(fiber).load(StringImplFields.lengthOffset)
  }

  // Memory-safe JSString value equality via RawSpan / Span (returns nil only on equal-length non-empty ropes).
  // code-unit order of two resolved strings (the relational operators on strings: jsLess's
  // codePointCompareLessThan), as -1 / 0 / 1; nil for a rope (the C++ slow path resolves it).
  @inline(always) func stringCompare(_ other: JSCellView) -> Int? {
    let fiberA = load(CellFields.jsstringFiberOffset)
    let fiberB = other.load(CellFields.jsstringFiberOffset)
    guard (fiberA | fiberB) & LLINT_JSSTRING_IS_ROPE_MASK == 0 else { return nil }
    if fiberA == fiberB { return 0 }
    let implA = StringImplView(fiberA), implB = StringImplView(fiberB)
    let lenA = implA.length, lenB = implB.length
    let is8A = implA.is8Bit, is8B = implB.is8Bit
    let n = Swift.min(lenA, lenB)
    let cA = implA.characters(count: lenA), cB = implB.characters(count: lenB)
    if _fastPath(is8A && is8B) {
      let sA = cA.span(of: UInt8.self), sB = cB.span(of: UInt8.self)
      for i in 0..<n where sA[i] != sB[i] { return sA[i] < sB[i] ? -1 : 1 }
    } else {
      // Mixed widths: compare as UTF-16 code units.
      for i in 0..<n {
        let a = is8A ? UInt16(cA.span(of: UInt8.self)[i]) : cA.span(of: UInt16.self)[i]
        let b = is8B ? UInt16(cB.span(of: UInt8.self)[i]) : cB.span(of: UInt16.self)[i]
        if a != b { return a < b ? -1 : 1 }
      }
    }
    return lenA == lenB ? 0 : (lenA < lenB ? -1 : 1)
  }

  @inline(always) func stringEqual(_ other: JSCellView) -> Bool? {
    let fiberA = load(CellFields.jsstringFiberOffset)
    let fiberB = other.load(CellFields.jsstringFiberOffset)
    let ropeA = (fiberA & LLINT_JSSTRING_IS_ROPE_MASK) != 0
    let ropeB = (fiberB & LLINT_JSSTRING_IS_ROPE_MASK) != 0
    let lenA = ropeA ? load(CellFields.jsropestringLengthOffset) : StringImplView(fiberA).load(StringImplFields.lengthOffset)
    let lenB = ropeB ? other.load(CellFields.jsropestringLengthOffset) : StringImplView(fiberB).load(StringImplFields.lengthOffset)
    if lenA != lenB {
#if LLINT_STREQ_NEG
      return true
#else
      return false
#endif
    }
    if lenA == 0 { return true }
    if _slowPath(ropeA || ropeB) { return nil }
    if fiberA == fiberB { return true }
    let n = Int(lenA)
    let implA = StringImplView(fiberA), implB = StringImplView(fiberB)
    let is8A = implA.is8Bit, is8B = implB.is8Bit
    let cA = implA.characters(count: n), cB = implB.characters(count: n)
    if _fastPath(is8A && is8B) {
      if n < 4 {
        let sA = cA.span(of: UInt8.self), sB = cB.span(of: UInt8.self)
        return sA[0] == sB[0] && sA[n &- 1] == sB[n &- 1] && sA[n &>> 1] == sB[n &>> 1]
      }
      let rA = cA.bytes(), rB = cB.bytes()
      if n <= 8 {
        let a0 = unsafe rA.unsafeLoadUnaligned(fromByteOffset: 0, as: UInt32.self)
        let b0 = unsafe rB.unsafeLoadUnaligned(fromByteOffset: 0, as: UInt32.self)
        let a1 = unsafe rA.unsafeLoadUnaligned(fromByteOffset: n &- 4, as: UInt32.self)
        let b1 = unsafe rB.unsafeLoadUnaligned(fromByteOffset: n &- 4, as: UInt32.self)
        return a0 == b0 && a1 == b1
      }
      var i = 0
      while i &+ 8 <= n {
        let wA = unsafe rA.unsafeLoadUnaligned(fromByteOffset: i, as: UInt64.self)
        let wB = unsafe rB.unsafeLoadUnaligned(fromByteOffset: i, as: UInt64.self)
        if wA != wB { return false }
        i &+= 8
      }
      let tA = unsafe rA.unsafeLoadUnaligned(fromByteOffset: n &- 8, as: UInt64.self)
      let tB = unsafe rB.unsafeLoadUnaligned(fromByteOffset: n &- 8, as: UInt64.self)
      return tA == tB
    }
    if !is8A && !is8B {
      let sA = cA.span(of: UInt16.self), sB = cB.span(of: UInt16.self)
      var i = 0
      while i < n {
        if sA[i] != sB[i] { return false }
        i &+= 1
      }
      return true
    }
    let s8 = (is8A ? cA : cB).span(of: UInt8.self)
    let s16 = (is8A ? cB : cA).span(of: UInt16.self)
    var i = 0
    while i < n {
      if UInt16(s8[i]) != s16[i] { return false }
      i &+= 1
    }
    return true
  }

  // JSString / StringImpl single-character & fast-string iteration helpers
  @inline(always) func fastStringChar(at index: UInt32) -> UInt32? {
    let fiber = load(CellFields.jsstringFiberOffset)
    guard fiber & 1 == 0 else { return nil }
    let i = Int(index)
    let len = Int(StringImplView(fiber).load(StringImplFields.lengthOffset))
    guard i < len else { return nil }
    let chars = StringImplView(fiber).characters(count: len)
    if StringImplView(fiber).is8Bit {
      return UInt32(chars.span(of: UInt8.self)[i])
    }
    let ch = UInt32(chars.span(of: UInt16.self)[i])
    return ch <= 0xff ? ch : nil
  }

  // switch_char: .rope1 (needs slow path), .notSingleChar (fallThrough), .char(UInt32)
  @inline(always) func switchCharInspect() -> (isRopeLen1: Bool, singleChar: UInt32?) {
    let fiber = load(CellFields.jsstringFiberOffset)
    if fiber & 1 != 0 {
      let ropeLen = load(CellFields.jsropestringLengthOffset)
      return (ropeLen == 1, nil)
    }
    guard (StringImplView(fiber).load(StringImplFields.lengthOffset)) == 1 else {
      return (false, nil)
    }
    let chars = StringImplView(fiber).characters(count: 1)
    let ch = StringImplView(fiber).is8Bit ? UInt32(chars.span(of: UInt8.self)[0]) : UInt32(chars.span(of: UInt16.self)[0])
    return (false, ch)
  }
}

@safe
struct ButterflyView {
  let raw: UInt
  @inline(always) fileprivate init(_ raw: UInt) { self.raw = raw }

  @inline(always) var publicLength: UInt32 {
    load(ButterflyFields.publicLengthOffset)
  }
  @inline(always) var publicLengthInt32: Int32 {
    load(ButterflyFields.publicLengthOffsetInt32)
  }
  @inline(always) func setPublicLength(_ len: UInt32) {
    store(ButterflyFields.publicLengthOffset, len)
  }
  @inline(always) var vectorLength: UInt32 {
    load(ButterflyFields.vectorLengthOffset)
  }
  @inline(always) func bumpArrayStorageNumValues() {
    store(ButterflyFields.arrayStorageNumValues, load(ButterflyFields.arrayStorageNumValues) &+ 1)
  }

  // Single-check Span / MutableSpan element accessors (proves i < len once in Int so LLVM drops the trap check).
  // the raw word at index < publicLength (a hole is 0 for Int32 / Contiguous, PNaN bits for Double).
  @inline(always) func wordIfInLength(_ index: UInt32) -> UInt64? {
    let i = Int(index)
    let len = Int(publicLength)
    guard i < len else { return nil }
    let spn = inlineStorage(at: ButterflyFields.indexed, count: len).span(of: UInt64.self)
    return spn[i]
  }
  @inline(always) func checkedContiguousLoad(_ index: UInt32) -> UInt64? {
    let i = Int(index)
    let len = Int(publicLength)
    guard i < len else { return nil }
    let spn = inlineStorage(at: ButterflyFields.indexed, count: len).span(of: UInt64.self)
    return spn[i]
  }
  @inline(always) func setContiguousElement(at i: Int, limit len: Int, _ v: UInt64) {
    var spn = inlineStorage(at: ButterflyFields.indexed, count: len).mutableSpan(of: UInt64.self)
    spn[i] = v
  }
  @inline(always) func checkedDoubleLoad(_ index: UInt32) -> Double? {
    let i = Int(index)
    let len = Int(publicLength)
    guard i < len else { return nil }
    let spn = inlineStorage(at: ButterflyFields.indexed, count: len).span(of: Double.self)
    return spn[i]
  }
  @inline(always) func setDoubleElement(at i: Int, limit len: Int, _ d: Double) {
    var spn = inlineStorage(at: ButterflyFields.indexed, count: len).mutableSpan(of: Double.self)
    spn[i] = d
  }
  @inline(always) func checkedArrayStorageLoad(_ index: UInt32) -> UInt64? {
    let i = Int(index)
    let len = Int(vectorLength)
    guard i < len else { return nil }
    let spn = inlineStorage(at: ButterflyFields.arrayStorageVector, count: len).span(of: UInt64.self)
    return spn[i]
  }
  @inline(always) func arrayStorageElement(at i: Int, vectorLen len: Int) -> UInt64 {
    let spn = inlineStorage(at: ButterflyFields.arrayStorageVector, count: len).span(of: UInt64.self)
    return spn[i]
  }
  @inline(always) func setArrayStorageElement(at i: Int, vectorLen len: Int, _ v: UInt64) {
    var spn = inlineStorage(at: ButterflyFields.arrayStorageVector, count: len).mutableSpan(of: UInt64.self)
    spn[i] = v
  }
}

@safe
// A WTF::StringImpl (a resolved JSString's fiber, an atom / symbol uid): its header fields only, through
// StringImplFields. The address comes from a JSString fiber that is not a rope, or from a uid the caller holds.
struct StringImplView {
  let raw: UInt
  @inline(always) fileprivate init(_ raw: UInt) { self.raw = raw }

  @inline(always) var length: Int { Int(load(StringImplFields.lengthOffset)) }
  @inline(always) var is8Bit: Bool { load(StringImplFields.flagsOffset) & LLINT_STRING_IMPL_FLAG_8BIT != 0 }
  // The characters. `count` is this StringImpl's length as the caller already read it (`length`, or a length it has
  // compared equal to this one); passing it in rather than reloading it lets the compiler drop the bounds checks the
  // caller's own comparisons imply. Read `.span(of: UInt8.self)` when `is8Bit`, else `.span(of: UInt16.self)`.
  @inline(always) func characters(count: Int) -> OwnedStorage<StringImplView> { storage(at: StringImplFields.data, count: count) }
}

// A StructureRareData (a Structure's previousOrRareData when it is rare data) and a StructureChain (a structure's
// cached prototype chain): the one field each is read for.
// C++ records the interpreter's entry and call paths read: a VMEntryRecord (below the entry frame), a ProtoCallFrame
// (vmEntryToJavaScript's argument), a CallLinkInfo, and one slot of a polymorphic call stub's trailing data.
struct VMEntryRecordView {
  let raw: UInt
  @inline(always) fileprivate init(_ raw: UInt) { self.raw = raw }
}
struct ProtoCallFrameView {
  let raw: UInt
  @inline(always) fileprivate init(_ raw: UInt) { self.raw = raw }
}
struct CallLinkInfoView {
  let raw: UInt
  @inline(always) fileprivate init(_ raw: UInt) { self.raw = raw }
}
struct CallSlotView {
  let raw: UInt
  @inline(always) fileprivate init(_ raw: UInt) { self.raw = raw }
}

// VM::propertyNames (CommonIdentifiers): the identifiers the interpreter compares uids against.
struct CommonIdentifiersView {
  let raw: UInt
  @inline(always) fileprivate init(_ raw: UInt) { self.raw = raw }
}

// Tooling logs the interpreter appends to: the type profiler's log and its entries, ShadowChicken's log and its packets.
struct TypeProfilerLogView { let raw: UInt; @inline(always) fileprivate init(_ raw: UInt) { self.raw = raw } }
struct TypeProfilerEntryView { let raw: UInt; @inline(always) fileprivate init(_ raw: UInt) { self.raw = raw } }
struct ShadowChickenView { let raw: UInt; @inline(always) fileprivate init(_ raw: UInt) { self.raw = raw } }
struct ShadowChickenPacketView { let raw: UInt; @inline(always) fileprivate init(_ raw: UInt) { self.raw = raw } }

struct StructureRareDataView {
  let raw: UInt
  @inline(always) fileprivate init(_ raw: UInt) { self.raw = raw }
}
struct StructureChainView {
  let raw: UInt
  @inline(always) fileprivate init(_ raw: UInt) { self.raw = raw }
}

struct StructureView {
  let raw: UInt
  @inline(always) fileprivate init(_ raw: UInt) { self.raw = raw }

  @inline(always) var realmAddress: UInt {
    load(StructureFields.realmOffset)
  }
  @inline(always) var prototype: UInt64 {
    load(StructureFields.prototypeOffset)
  }
  @inline(always) var bitField: UInt32 {
    load(StructureFields.bitFieldOffset)
  }
  @inline(always) var cachedPropertyNameEnumerator: UInt64? {
    let prevOrRare = load(StructureFields.previousOrRareDataOffset)
    guard prevOrRare != 0 else { return nil }
    let cell = JSCellView(address: prevOrRare)
    guard cell.jsType != LLINT_JSTYPE_STRUCTURE else { return nil }
    let e = StructureRareDataView(prevOrRare).load(StructureRareDataFields.enumerator)
    guard e != 0, e & 1 == 0 else { return nil }
    return e
  }
}

// MARK: - GlobalObjectView & VMView

@safe
struct GlobalObjectView {
  let raw: UInt
  @inline(always) fileprivate init(_ raw: UInt) { self.raw = raw }

  @inline(always) var asCell: JSCellView { JSCellView(address: raw) }
  @inline(always) var vm: VMView {
    VMView(load(GlobalObjectFields.vm))
  }
  @inline(always) var globalThis: UInt {
    load(GlobalObjectFields.globalThis)
  }
  @inline(always) var globalLexicalEnvironment: JSCellView {
    JSCellView(address: load(GlobalObjectFields.lexicalEnv))
  }
  @inline(always) var hasInstanceSymbolFunction: UInt64 {
    load(GlobalObjectFields.hasInstanceFn)
  }
  @inline(always) var varInjectionIntact: Bool {
    let set = unsafe load(GlobalObjectFields.varInjectionWatchpoint)
    return (unsafe set.load(fromByteOffset: LLINT_WATCHPOINT_SET_STATE, as: UInt8.self)) != LLINT_WATCHPOINT_IS_INVALIDATED
  }
  @inline(always) var varReadOnlyInvalidated: Bool {
    let set = unsafe load(GlobalObjectFields.varReadonlyWatchpoint)
    return (unsafe set.load(fromByteOffset: LLINT_WATCHPOINT_SET_STATE, as: UInt8.self)) == LLINT_WATCHPOINT_IS_INVALIDATED
  }
  // JSGlobalObject::arrayPrototypeChainIsSane() and isOriginalArrayStructure for a non-copy-on-write array.
  // JSGlobalObject::m_objectPrototype.
  @inline(always) var objectPrototype: UInt64 {
    load(GlobalObjectFields.objectPrototype)
  }
  // JSObject::toPrimitive (no preferred type) of a StringObject when it is the wrapped JSString: the cell has this
  // global object's original StringObject structure (String.prototype as its prototype, no own properties), Symbol.
  // toPrimitive is absent from String.prototype and Object.prototype (stringSymbolToPrimitiveWatchpointSet) and
  // String.prototype.valueOf is unchanged (stringValueOfWatchpointSet), so ordinaryToPrimitive's valueOf call returns
  // the internal value. nil for anything else.
  @inline(always) func stringObjectPrimitive(_ cell: JSCellView) -> UInt64? {
    let original = load(GlobalObjectFields.stringObjectStructure)
    guard cell.jsType == LLINT_JSTYPE_STRING_OBJECT, cell.structureID == original,
          !llintWatchpointAllowsWrite(raw &+ UInt(bitPattern: LLINT_GLOBAL_OBJECT_STRING_TOPRIM_WATCHPOINT)),
          !llintWatchpointAllowsWrite(raw &+ UInt(bitPattern: LLINT_GLOBAL_OBJECT_STRING_VALUEOF_WATCHPOINT)) else { return nil }
#if LLINT_STRING_OBJECT_NEG
    return UInt64(LLINT_JSVALUE_UNDEFINED)  // negative control (the wrapper itself would be converted again downstream)
#else
    return unsafe llintRawPtr(cell.raw).load(fromByteOffset: LLINT_WRAPPER_INTERNAL_VALUE, as: UInt64.self)
#endif
  }
  @inline(always) var arrayPrototypeChainIsSane: Bool {
    !llintWatchpointAllowsWrite(raw &+ UInt(bitPattern: LLINT_GLOBAL_OBJECT_ARRAY_PROTO_SANE_WATCHPOINT))
  }
  // arrayIndexFromIndexingType: copy-on-write shapes have their own entries after SlowPutArrayStorage's.
  // JSArray::definitelyNegativeOneMiss's fast case for an array of this global object: the array prototype chain is
  // sane, "-1" is absent from Array.prototype and Object.prototype (arrayNegativeOneWatchpointSet), and the array has
  // an original array structure (no own "-1"). arr[-1] is then undefined.
  @inline(always) func definitelyNegativeOneMiss(_ array: JSCellView) -> Bool {
    arrayPrototypeChainIsSane
      && !llintWatchpointAllowsWrite(raw &+ UInt(bitPattern: LLINT_GLOBAL_OBJECT_ARRAY_NEG_ONE_WATCHPOINT))
      && isOriginalArrayStructure(array.structureID, indexing: array.indexingTypeAndMisc)
  }

  @inline(always) func isOriginalArrayStructure(_ structureID: UInt32, indexing: UInt8) -> Bool {
    let ids = unsafe _overrideLifetime(
      Span(_unsafeStart: llintRawPtr(raw &+ UInt(bitPattern: LLINT_GLOBAL_OBJECT_ORIGINAL_ARRAY_STRUCTURES)).assumingMemoryBound(to: UInt32.self),
           count: Int(LLINT_NUMBER_OF_ARRAY_INDEXING_MODES)), copying: ())
    let shape = indexing & LLINT_INDEXING_SHAPE_MASK
    let index = indexing & LLINT_INDEXING_COPY_ON_WRITE != 0
      ? (shape &- LLINT_INDEXING_UNDECIDED_SHAPE &+ LLINT_INDEXING_SLOW_PUT_ARRAY_STORAGE_SHAPE) >> LLINT_INDEXING_SHAPE_SHIFT
      : shape >> LLINT_INDEXING_SHAPE_SHIFT
    return ids[Int(index)] == structureID
  }

  // The prototype JSValue::synthesizePrototype gives a number or boolean base: the stored prototype of the
  // NumberObject / BooleanObject structure (a LazyClassStructure: its structure LazyProperty first, tag bit 1 while
  // uninitialized). nil before initialization.
  @inline(always) func wrapperPrototype(boolean: Bool) -> JSCellView? {
    let lazy = unsafe llintRawPtr(raw).load(fromByteOffset: boolean ? LLINT_GLOBAL_OBJECT_BOOLEAN_OBJECT_STRUCTURE : LLINT_GLOBAL_OBJECT_NUMBER_OBJECT_STRUCTURE, as: UInt.self)
    guard lazy & 3 == 0, lazy != 0 else { return nil }
    let proto = StructureView(lazy).prototype
    guard proto != 0, proto & LLINT_JSVALUE_NOT_CELL_MASK == 0 else { return nil }
    return JSCellView(address: UInt(proto))
  }

  // m_originalArrayStructureForIndexingShape[arrayIndexFromIndexingType(indexing)].
  @inline(always) func originalArrayStructureID(forIndexing indexing: UInt8) -> UInt32 {
    let ids = unsafe _overrideLifetime(
      Span(_unsafeStart: llintRawPtr(raw &+ UInt(bitPattern: LLINT_GLOBAL_OBJECT_ORIGINAL_ARRAY_STRUCTURES)).assumingMemoryBound(to: UInt32.self),
           count: Int(LLINT_NUMBER_OF_ARRAY_INDEXING_MODES)), copying: ())
    let shape = indexing & LLINT_INDEXING_SHAPE_MASK
    let index = indexing & LLINT_INDEXING_COPY_ON_WRITE != 0
      ? (shape &- LLINT_INDEXING_UNDECIDED_SHAPE &+ LLINT_INDEXING_SLOW_PUT_ARRAY_STORAGE_SHAPE) >> LLINT_INDEXING_SHAPE_SHIFT
      : shape >> LLINT_INDEXING_SHAPE_SHIFT
    return ids[Int(index)]
  }

  @inline(always) func iteratorProtocolInvalidated(fastString: Bool) -> Bool {
    let off = fastString ? LLINT_GLOBAL_OBJECT_STRING_ITER_WATCHPOINT : LLINT_GLOBAL_OBJECT_ARRAY_ITER_WATCHPOINT
    return llintWatchpointAllowsWrite(raw &+ UInt(bitPattern: off))
  }
}

@safe
// VM::m_megamorphicCache once created (the LazyUniqueRef's tag bits clear): its epoch and its inline entry arrays,
// which are read only through bounded spans of their own declared sizes.
struct MegamorphicCacheView {
  let raw: UInt
  @inline(always) fileprivate init(_ raw: UInt) { self.raw = raw }
}

struct VMView {
  let raw: UInt
  @inline(always) fileprivate init(_ raw: UInt) { self.raw = raw }

  // one of VM::smallStrings' JSString* (the offset is one of the LLINT_VM_SMALL_STRING_* facts).
  @inline(always) func smallString(at offset: Int) -> UInt64 {
    unsafe llintRawPtr(raw).load(fromByteOffset: offset, as: UInt64.self)
  }

  // Heap::m_mutatorShouldBeFenced (AssemblyHelpers::jumpIfMutatorFenceNotNeeded).
  @inline(always) var mutatorShouldBeFenced: Bool {
    load(VMFields.mutatorShouldBeFenced) != 0
  }

  // probe VM::m_megamorphicCache's store cache (AssemblyHelpers::storeMegamorphicProperty) for (base's
  // structure, uid). Returns the structure to store and the property offset for a current entry that does not
  // reallocate (new == old: a replace) or does (`reallocating`), nil otherwise. Each StoreEntry is 3 words: uid; old | new << 32;
  // epoch | offset << 16 | reallocating << 32.
  @inline(always) func megamorphicStoreTarget(_ base: JSCellView, _ uid: UInt) -> (newStructureID: UInt32, offset: Int32, reallocating: Bool)? {
    let tagged = load(VMFields.megamorphicCache)
    guard tagged & 3 == 0, tagged != 0 else { return nil }
    let cache = MegamorphicCacheView(tagged)
    let epoch = UInt64(cache.load(MegamorphicCacheFields.epoch))
    let sid = base.structureID
    let hash = StringImplView(uid).load(StringImplFields.hashAndFlags) &>> LLINT_STRING_IMPL_FLAG_COUNT
    let words = Int(LLINT_MEGAMORPHIC_STORE_ENTRY_SIZE / 8)
    let primary = cache.inlineStorage(at: MegamorphicCacheFields.storePrimary, count: Int(LLINT_MEGAMORPHIC_STORE_PRIMARY_SIZE) &* words).span(of: UInt64.self)
    let p = Int((((sid &>> LLINT_MEGAMORPHIC_HASH_SHIFT1) ^ (sid &>> LLINT_MEGAMORPHIC_HASH_SHIFT4)) &+ hash)
                & (LLINT_MEGAMORPHIC_STORE_PRIMARY_SIZE &- 1)) &* words
    var ids = primary[p &+ 1]
    var info: UInt64
    if _fastPath(UInt32(truncatingIfNeeded: ids) == sid && primary[p] == UInt64(uid)) {
      info = primary[p &+ 2]
    } else {
      let secondary = cache.inlineStorage(at: MegamorphicCacheFields.storeSecondary, count: Int(LLINT_MEGAMORPHIC_STORE_SECONDARY_SIZE) &* words).span(of: UInt64.self)
      let k = sid &+ UInt32(truncatingIfNeeded: uid)
      let q = Int((k &+ (k &>> LLINT_MEGAMORPHIC_HASH_SHIFT5)) & (LLINT_MEGAMORPHIC_STORE_SECONDARY_SIZE &- 1)) &* words
      ids = secondary[q &+ 1]
      guard UInt32(truncatingIfNeeded: ids) == sid, secondary[q] == UInt64(uid) else { return nil }
      info = secondary[q &+ 2]
    }
#if !LLINT_MEGAMORPHIC_NEG
    guard info & 0xffff == epoch else { return nil }
#endif
    // reallocating: the transition grows the out-of-line storage (the caller grows it, or leaves it to C++).
    return (UInt32(truncatingIfNeeded: ids &>> 32), Int32(truncatingIfNeeded: (info &>> 16) & 0xffff), (info &>> 32) & 0xff != 0)
  }

  // vm.propertyNames->length's StringImpl (the atom a get_by_val "length" key resolves to).
  @inline(always) var lengthUID: UInt {
    let names = load(VMFields.propertyNames)
    return CommonIdentifiersView(names).load(CommonIdentifiersFields.length)
  }

  // vm.propertyNames->hasInstanceSymbol's SymbolImpl.
  @inline(always) var hasInstanceUID: UInt {
    let names = load(VMFields.propertyNames)
    return CommonIdentifiersView(names).load(CommonIdentifiersFields.hasInstance)
  }

  // vm.propertyNames->lastIndex's StringImpl.
  @inline(always) var lastIndexUID: UInt {
    let names = load(VMFields.propertyNames)
    return CommonIdentifiersView(names).load(CommonIdentifiersFields.lastIndex)
  }

  // The getter cache (MegamorphicCache::GetterEntry = LoadEntry, filled with initAsGetterHit for a cacheable JS getter):
  // the holder of (base's structure, uid)'s GetterSetter and its offset, or nil for no current entry. Same hashes and
  // layout as the load cache.
  @inline(always) func megamorphicGetter(_ base: JSCellView, _ uid: UInt) -> (holder: JSCellView, offset: Int32)? {
    let tagged = load(VMFields.megamorphicCache)
    guard tagged & 3 == 0, tagged != 0 else { return nil }
    let cache = MegamorphicCacheView(tagged)
    let epoch = UInt64(cache.load(MegamorphicCacheFields.epoch))
    let sid = base.structureID
    let hash = StringImplView(uid).load(StringImplFields.hashAndFlags) &>> LLINT_STRING_IMPL_FLAG_COUNT
    let words = Int(LLINT_MEGAMORPHIC_LOAD_ENTRY_SIZE / 8)
    let primary = cache.inlineStorage(at: MegamorphicCacheFields.getterPrimary, count: Int(LLINT_MEGAMORPHIC_GETTER_PRIMARY_SIZE) &* words).span(of: UInt64.self)
    let p = Int((((sid &>> LLINT_MEGAMORPHIC_HASH_SHIFT1) ^ (sid &>> LLINT_MEGAMORPHIC_HASH_SHIFT2)) &+ hash)
                & (LLINT_MEGAMORPHIC_GETTER_PRIMARY_SIZE &- 1)) &* words
    var key = primary[p &+ 1]
    var holder: UInt64
    if UInt32(truncatingIfNeeded: key) == sid && primary[p] == UInt64(uid) {
      holder = primary[p &+ 2]
    } else {
      let secondary = cache.inlineStorage(at: MegamorphicCacheFields.getterSecondary, count: Int(LLINT_MEGAMORPHIC_GETTER_SECONDARY_SIZE) &* words).span(of: UInt64.self)
      let k = sid &+ UInt32(truncatingIfNeeded: uid)
      let q = Int((k &+ (k &>> LLINT_MEGAMORPHIC_HASH_SHIFT3)) & (LLINT_MEGAMORPHIC_GETTER_SECONDARY_SIZE &- 1)) &* words
      key = secondary[q &+ 1]
      guard UInt32(truncatingIfNeeded: key) == sid, secondary[q] == UInt64(uid) else { return nil }
      holder = secondary[q &+ 2]
    }
    guard (key &>> 32) & 0xffff == epoch, holder != 0 else { return nil }
    if holder == 1 { holder = UInt64(base.raw) }
    return (JSCellView(address: UInt(holder)), Int32(truncatingIfNeeded: key &>> 48))
  }

  // In-by-val: probe VM::m_megamorphicCache's has cache (MegamorphicCache::HasEntry; filled by llint_slow_path_in_by_val
  // and the JIT's megamorphic in ICs) for (base's structure, uid): the cached answer, or nil for no current entry.
  // Each HasEntry is 2 words: uid; structureID | epoch << 32 | result << 48.
  @inline(always) func megamorphicHas(_ base: JSCellView, _ uid: UInt) -> Bool? {
    let tagged = load(VMFields.megamorphicCache)
    guard tagged & 3 == 0, tagged != 0 else { return nil }
    let cache = MegamorphicCacheView(tagged)
    let epoch = UInt64(cache.load(MegamorphicCacheFields.epoch))
    let sid = base.structureID
    let hash = StringImplView(uid).load(StringImplFields.hashAndFlags) &>> LLINT_STRING_IMPL_FLAG_COUNT
    let words = Int(LLINT_MEGAMORPHIC_HAS_ENTRY_SIZE / 8)
    let primary = cache.inlineStorage(at: MegamorphicCacheFields.hasPrimary, count: Int(LLINT_MEGAMORPHIC_HAS_PRIMARY_SIZE) &* words).span(of: UInt64.self)
    let p = Int((((sid &>> LLINT_MEGAMORPHIC_HASH_SHIFT1) ^ (sid &>> LLINT_MEGAMORPHIC_HASH_SHIFT6)) &+ hash)
                & (LLINT_MEGAMORPHIC_HAS_PRIMARY_SIZE &- 1)) &* words
    var info = primary[p &+ 1]
    if !(_fastPath(UInt32(truncatingIfNeeded: info) == sid && primary[p] == UInt64(uid))) {
      let secondary = cache.inlineStorage(at: MegamorphicCacheFields.hasSecondary, count: Int(LLINT_MEGAMORPHIC_HAS_SECONDARY_SIZE) &* words).span(of: UInt64.self)
      let k = sid &+ UInt32(truncatingIfNeeded: uid)
      let q = Int((k &+ (k &>> LLINT_MEGAMORPHIC_HASH_SHIFT7)) & (LLINT_MEGAMORPHIC_HAS_SECONDARY_SIZE &- 1)) &* words
      info = secondary[q &+ 1]
      guard UInt32(truncatingIfNeeded: info) == sid, secondary[q] == UInt64(uid) else { return nil }
    }
    guard (info &>> 32) & 0xffff == epoch else { return nil }
#if LLINT_HAS_CACHE_NEG
    return (info &>> 48) & 0xffff == 0  // negative control: the answer inverted
#else
    return (info &>> 48) & 0xffff != 0
#endif
  }

  // probe VM::m_megamorphicCache's load cache (MegamorphicCache.h; the JIT's AssemblyHelpers::
  // findMegamorphicCacheEntry + loadMegamorphicProperty) for (base's structure, uid). Returns the property's value,
  // undefined for a cached miss, or nil when there is no current entry (no cache yet, no match, or a stale epoch).
  // Each LoadEntry is 3 words: uid; structureID | epoch << 32 | offset << 48; holder (0: miss, 1: the base itself).
  @inline(always) func megamorphicLoad(_ base: JSCellView, _ uid: UInt) -> UInt64? {
    megamorphicLoadEntry(base, uid)?.value
  }
  // megamorphicLoad with what the entry said: the property offset and whether its holder is the base itself.
  @inline(always) func megamorphicLoadEntry(_ base: JSCellView, _ uid: UInt) -> (value: UInt64, offset: Int32, own: Bool)? {
    let tagged = load(VMFields.megamorphicCache)
    guard tagged & 3 == 0, tagged != 0 else { return nil }  // LazyUniqueRef: low bits tag an uncreated cache
    let cache = MegamorphicCacheView(tagged)
    let epoch = UInt64(cache.load(MegamorphicCacheFields.epoch))
    let sid = base.structureID
    let hash = StringImplView(uid).load(StringImplFields.hashAndFlags) &>> LLINT_STRING_IMPL_FLAG_COUNT
    let words = Int(LLINT_MEGAMORPHIC_LOAD_ENTRY_SIZE / 8)
    let primary = cache.inlineStorage(at: MegamorphicCacheFields.loadPrimary, count: Int(LLINT_MEGAMORPHIC_LOAD_PRIMARY_SIZE) &* words).span(of: UInt64.self)
    let p = Int((((sid &>> LLINT_MEGAMORPHIC_HASH_SHIFT1) ^ (sid &>> LLINT_MEGAMORPHIC_HASH_SHIFT2)) &+ hash)
                & (LLINT_MEGAMORPHIC_LOAD_PRIMARY_SIZE &- 1)) &* words
    var key = primary[p &+ 1]
    var holder: UInt64
    if _fastPath(UInt32(truncatingIfNeeded: key) == sid && primary[p] == UInt64(uid)) {
      holder = primary[p &+ 2]
    } else {
      let secondary = cache.inlineStorage(at: MegamorphicCacheFields.loadSecondary, count: Int(LLINT_MEGAMORPHIC_LOAD_SECONDARY_SIZE) &* words).span(of: UInt64.self)
      let k = sid &+ UInt32(truncatingIfNeeded: uid)
      let q = Int((k &+ (k &>> LLINT_MEGAMORPHIC_HASH_SHIFT3)) & (LLINT_MEGAMORPHIC_LOAD_SECONDARY_SIZE &- 1)) &* words
      key = secondary[q &+ 1]
      guard UInt32(truncatingIfNeeded: key) == sid, secondary[q] == UInt64(uid) else { return nil }
      holder = secondary[q &+ 2]
    }
#if !LLINT_MEGAMORPHIC_NEG
    guard (key &>> 32) & 0xffff == epoch else { return nil }
#endif
    if holder == 0 { return (LLINT_JSVALUE_UNDEFINED, 0, false) }
    let own = holder == 1
    if own { holder = UInt64(base.raw) }
    let offset = Int32(truncatingIfNeeded: key &>> 48)
    let v = JSCellView(address: UInt(holder)).property(offset)
    return v != 0 ? (v, offset, own) : nil
  }

  @inline(always) var cPtr: SwiftLLIntCPtr { SwiftLLIntCPtr(raw: raw) }

  @inline(always) var hasException: Bool {
    load(VMFields.exception) != 0
  }
  @inline(always) var trapBits: UInt32 {
    load(VMFields.trapsBits)
  }
  @inline(always) var heapBarrierThreshold: UInt32 {
    load(VMFields.heapBarrierThreshold)
  }
  @inline(always) var trapAwareSoftStackLimit: UInt {
    load(VMFields.trapAwareSoftStackLimit)
  }
  @inline(always) var softStackLimit: UInt {
    load(VMFields.softStackLimit)
  }
  @inline(always) var fastArraySentinel: UInt64 {
    load(VMFields.fastArraySentinel)
  }
  @inline(always) var fastStringSentinel: UInt64 {
    load(VMFields.fastStringSentinel)
  }
  @inline(always) func singleCharString(_ ch: UInt32) -> UInt64 {
    inlineStorage(at: VMFields.singleCharStrings, count: 256).span(of: UInt64.self)[Int(ch)]
  }
  @inline(always) var topCallFrame: UInt {
    load(VMFields.topCallFrame)
  }
  @inline(always) func setTopCallFrame(_ addr: UInt) {
    store(VMFields.topCallFrame, addr)
  }
  @inline(always) var topEntryFrame: UInt {
    load(VMFields.topEntryFrame)
  }
  @inline(always) func setTopEntryFrame(_ addr: UInt) {
    store(VMFields.topEntryFrame, addr)
  }
  @inline(always) var encodedHostCallReturnValue: UInt {
    load(VMFields.encodedHostCallReturnValue)
  }
  @inline(always) func takeCallFrameForCatch() -> CallFrame {
    let addr = load(VMFields.callFrameForCatch)
    store(VMFields.callFrameForCatch, 0 as UInt)
    return CallFrame(atAddress: addr)
  }
  @inline(always) func clearCallFrameForCatch() {
    store(VMFields.callFrameForCatch, 0 as UInt)
  }
  @inline(always) var targetMachinePCForThrow: AsmStateEntry {
    load(VMFields.targetMachinePcForThrow)
  }
  @inline(always) var targetInterpreterPCForThrow: UInt {
    load(VMFields.targetInterpreterPcForThrow)
  }

  // Append a TypeProfilerLog entry; returns true if the log is now full (needs slow path).
  @inline(always) func appendTypeProfileEntry(loggedValue: UInt64, location: UInt, structureID: UInt32) -> Bool {
    let log = TypeProfilerLogView(load(VMFields.typeProfilerLogAddress))
    let entry = TypeProfilerEntryView(log.load(TypeProfilerLogFields.currentEntry))
    entry.store(TypeProfilerEntryFields.value, loggedValue)
    entry.store(TypeProfilerEntryFields.location, location)
    entry.store(TypeProfilerEntryFields.structureID, structureID)
    let next = entry.raw &+ UInt(bitPattern: LLINT_TYPE_PROFILER_ENTRY_SIZE)
    log.store(TypeProfilerLogFields.currentEntry, next)
    return next == log.load(TypeProfilerLogFields.logEnd)
  }

  // ShadowChicken log packet append; returns false if full (needs slow path).
  @inline(always) func logShadowChicken(tail: Bool, cfr: CallFrame, f: FrameSpan, bs: BytecodeStream, pc: UInt,
                                        scopeIdx: Int, thisIdx: Int) -> Bool {
    let chicken = ShadowChickenView(load(VMFields.shadowChickenAddress))
    let cursor = chicken.load(ShadowChickenFields.logCursor)
    let end = chicken.load(ShadowChickenFields.logEnd)
    guard cursor < end else { return false }
    chicken.store(ShadowChickenFields.logCursor, cursor &+ UInt(bitPattern: LLINT_SHADOW_CHICKEN_PACKET_SIZE))
    let packet = ShadowChickenPacketView(cursor)
    packet.store(ShadowChickenPacketFields.frame, cfr.address)
    if tail {
      packet.store(ShadowChickenPacketFields.callee, LLINT_SHADOW_CHICKEN_TAIL_MARKER)
      packet.store(ShadowChickenPacketFields.thisValue, f.read(thisIdx))
      packet.store(ShadowChickenPacketFields.scope, f.read(scopeIdx))
      packet.store(ShadowChickenPacketFields.codeBlock, UInt64(cfr.codeBlockAddress))
      packet.store(ShadowChickenPacketFields.callSite, UInt32(truncatingIfNeeded: pc))
    } else {
      let _ = bs
      packet.store(ShadowChickenPacketFields.callerFrame, UInt64(cfr.callerFP))
      packet.store(ShadowChickenPacketFields.callee, cfr.calleeValue)
      packet.store(ShadowChickenPacketFields.scope, f.read(scopeIdx))
    }
    return true
  }

  // Derive VMView from a throwing/callee frame's callee slot (16g / 16l).
  @inline(always) static func fromFrame(_ cfr: CallFrame) -> VMView {
    let callee = UInt(cfr.calleeValue)
    if UInt64(callee) & LLINT_JSVALUE_NATIVE_CALLEE_MASK == LLINT_JSVALUE_NATIVE_CALLEE_TAG {
      let vmAddr = unsafe llintRawPtr(cfr.codeBlockAddress).load(fromByteOffset: IPINT_INSTANCE_VM_OFFSET, as: UInt.self)
      return VMView(vmAddr)
    }
    return fromCellAddress(callee)
  }

  @inline(always) static func fromCellAddress(_ cell: UInt) -> VMView {
    let vmAddr: UInt
    if cell & UInt(bitPattern: LLINT_PRECISE_ALLOCATION_BIT) != 0 {
      vmAddr = unsafe llintRawPtr(cell &- UInt(bitPattern: LLINT_PRECISE_ALLOCATION_VM_NEG_OFFSET)).load(as: UInt.self)
    } else {
      let blockMask = ~UInt(bitPattern: LLINT_MARKED_BLOCK_SIZE &- 1)
      vmAddr = unsafe llintRawPtr(cell & blockMask).load(fromByteOffset: LLINT_MARKED_BLOCK_VM_OFFSET, as: UInt.self)
    }
    return VMView(vmAddr)
  }

  @inline(always) private var calleeSaveBufferAddress: UInt {
    topEntryFrame &- UInt(bitPattern: LLINT_VM_ENTRY_RECORD_SIZE &- LLINT_VM_ENTRY_RECORD_CALLEE_SAVE_BUFFER)
  }

  @inline(always)
  func saveCalleeSavesToEntryFrame(
    _ a25: MetadataTable?, _ a26: BytecodePtr?, _ a27: UInt64, _ a28: UInt64
  ) {
    let buf = unsafe llintU64Ptr(calleeSaveBufferAddress)
    unsafe llintStoreX19ToX24(buf)
    unsafe buf[6] = UInt64(UInt(bitPattern: a25?.raw))
    unsafe buf[7] = UInt64(UInt(bitPattern: a26?.raw))
    unsafe buf[8] = a27
    unsafe buf[9] = a28
    unsafe llintStoreD8ToD15(buf + 10)
  }

  @inline(always) func restoreCatchCalleeSaves() -> (numberTag: UInt64, notCellMask: UInt64) {
    let buf = unsafe llintU64Ptr(calleeSaveBufferAddress)
    unsafe llintLoadX19ToX24(buf)
    unsafe llintLoadD8ToD15(buf + 10)
    return (unsafe buf[8], unsafe buf[9])
  }

  @inline(always) func restoreUncaughtCalleeSaves() -> SavedRegs {
    let buf = unsafe llintU64Ptr(calleeSaveBufferAddress)
    unsafe llintLoadX19ToX24(buf)
    unsafe llintLoadD8ToD15(buf + 10)
    return unsafe CallFrame(buf + 10).loadSavedRegisters()
  }
}

// MARK: - Frame / Trampoline / VMEntry Boundary Helpers

enum LLIntFrameOps {
  @inline(always) static func zeroStackDown(to newSP: UInt) {
    let oldSP = LLIntRegs.sp()
    LLIntRegs.setSP(newSP)
    var cur = oldSP
    while cur > newSP {
      cur &-= 16
      unsafe llintMutPtr(cur).storeBytes(of: SIMD2<UInt64>(0, 0), as: SIMD2<UInt64>.self)
    }
  }

  @inline(always) @discardableResult static func profileArguments(_ frame: CallFrame, _ cb: CodeBlockView, skip: UInt) -> UInt {
    let numParams = cb.numParameters
    let count = numParams &- skip
    let profilesAddr = cb.argumentValueProfilesAddress
    if count != 0 && profilesAddr != 0 {
      let profEnd = profilesAddr &+ UInt(bitPattern: LLINT_ARG_VALUE_PROFILE_DATA_OFFSET) &+ skip &* UInt(bitPattern: LLINT_ARG_VALUE_PROFILE_SIZE)
      var prof = profEnd &+ count &* UInt(bitPattern: LLINT_ARG_VALUE_PROFILE_SIZE)
      var arg = frame.address &+ UInt(bitPattern: LLINT_CALL_FRAME_ARG_COUNT_SLOT) &+ numParams &* 8
      repeat {
        prof &-= UInt(bitPattern: LLINT_ARG_VALUE_PROFILE_SIZE)
        let v = unsafe Builtin.atomicload_monotonic_Int64(llintRawPtr(arg)._rawValue)
        unsafe Builtin.atomicstore_monotonic_Int64(llintMutPtr(prof)._rawValue, v)
        arg &-= 8
      } while prof > profEnd
    }
    return numParams
  }

  @inline(always) static func arityMove(_ frame: CallFrame, _ slotsToAdd: UInt, fill: UInt64) -> CallFrame {
    var slots = slotsToAdd
    if slots == 0 { return frame }
    var count = UInt(frame.argumentCountU32) &+ UInt(bitPattern: LLINT_CALL_FRAME_HEADER_SLOTS)
    if slots & 1 != 0 {
      unsafe frame.raw[Int(bitPattern: count)] = fill
      count &+= 1
      slots &= ~1
      if slots == 0 { return frame }
    }
    let downBytes = slots &* 8
    LLIntRegs.setSP(LLIntRegs.sp() &- downBytes)
    var srcAddr = frame.address &- UInt(bitPattern: LLINT_CALLEE_SAVE_SLOTS &* 8)
    count &+= UInt(bitPattern: LLINT_CALLEE_SAVE_SLOTS)
    repeat {
      let w = unsafe Builtin.atomicload_monotonic_Int64(llintRawPtr(srcAddr)._rawValue)
      unsafe Builtin.atomicstore_monotonic_Int64(llintMutPtr(srcAddr &- downBytes)._rawValue, w)
      srcAddr &+= 8
      count &-= 1
    } while count != 0
    var k = slots
    repeat {
      unsafe Builtin.atomicstore_monotonic_Int64(llintMutPtr(srcAddr &- downBytes)._rawValue, fill._value)
      srcAddr &+= 8
      k &-= 1
    } while k != 0
    let moved = CallFrame(atAddress: frame.address &- downBytes)
    LLIntRegs.setFP(moved.address)
    return moved
  }

  @inline(always) static func copyDownWords(src: CallFrame, end: CallFrame, dstSP: UInt) {
    var n = end.address &- src.address
    let s = src.address
    repeat {
      n &-= 8
      let w = unsafe Builtin.atomicload_monotonic_Int64(llintRawPtr(s &+ n)._rawValue)
      unsafe Builtin.atomicstore_monotonic_Int64(llintMutPtr(dstSP &+ n)._rawValue, w)
    } while n != 0
  }

  // 16e: JSFunction executable & polymorphic CallSlot lookup, [sp] CodeBlock store, sp+8 callee load.
  @inline(always) static func executableAddress(ofFunction callee: UInt64) -> UInt {
    let e = unsafe llintRawPtr(UInt(callee)).load(fromByteOffset: LLINT_JSFUNCTION_EXECUTABLE_OR_RARE_DATA, as: UInt.self)
    if e & LLINT_JSFUNCTION_RARE_DATA_TAG == 0 { return e }
    return unsafe llintRawPtr(e &- LLINT_JSFUNCTION_RARE_DATA_TAG).load(fromByteOffset: LLINT_FUNCTION_RARE_DATA_EXECUTABLE, as: UInt.self)
  }

  @inline(always) static func virtualLookup(_ callee: UInt64, codeOffset: Int, codeBlockOffset: Int) -> (code: UInt, codeBlock: UInt, isInternal: Bool)? {
    if callee & LLINT_JSVALUE_NOT_CELL_MASK != 0 { return nil }
    let type = JSCellView(callee).jsType
    if type != LLINT_JSTYPE_JS_FUNCTION {
      if type == LLINT_JSTYPE_INTERNAL_FUNCTION { return (0, 0, true) }
      return nil
    }
    let execAddr = executableAddress(ofFunction: callee)
    let code = unsafe llintRawPtr(execAddr).load(fromByteOffset: codeOffset, as: UInt.self)
    if code == 0 { return nil }
    let codeBlock = JSCellView(address: execAddr).jsType == LLINT_JSTYPE_FUNCTION_EXECUTABLE
      ? (unsafe llintRawPtr(execAddr).load(fromByteOffset: codeBlockOffset, as: UInt.self))
      : 0
    return (code, codeBlock, false)
  }

  @inline(always) static func polymorphicLookup(cli: UInt, key: UInt) -> (code: UInt, codeBlock: UInt)? {
    let stub = CallLinkInfoView(cli).load(CallLinkInfoFields.stub)
    var slotAddr = stub &+ UInt(bitPattern: LLINT_POLYMORPHIC_STUB_TRAILING_DATA)
    while true {
      let slot = CallSlotView(slotAddr)
      let k = slot.load(CallSlotFields.key)
      if k == key {
        return (slot.load(CallSlotFields.target), slot.load(CallSlotFields.codeBlock))
      }
      if k == 0 { return nil }
      slotAddr &+= UInt(bitPattern: LLINT_CALL_SLOT_SIZE)
    }
  }

  @inline(always) static func storeCodeBlockAtSP(_ codeBlock: UInt) {
    unsafe llintMutPtr(LLIntRegs.sp()).storeBytes(of: codeBlock, as: UInt.self)
  }

  @inline(always) static func calleeAtSPPlus8() -> UInt {
    unsafe llintRawPtr(LLIntRegs.sp() &+ 8).load(as: UInt.self)
  }

  @inline(always) static func callLinkInfoCallee(_ cli: UInt) -> UInt {
    CallLinkInfoView(cli).load(CallLinkInfoFields.callee)
  }

  // 16f: HostFunction call
  @inline(always) static func invokeHostFunction(isInternal: Bool, functionOffset: Int) -> (result: UInt64, cfr: UInt, threw: Bool) {
    let cfr = CallFrame.fromFP()
    cfr.clearCodeBlock()
    let calleeBits = cfr.calleeValue
    let calleePtr = unsafe llintRawPtr(UInt(calleeBits))
    let globalObj = GlobalObjectView(unsafe calleePtr.load(
      fromByteOffset: isInternal ? LLINT_INTERNAL_FUNCTION_GLOBAL_OBJECT : LLINT_JSCALLEE_SCOPE,
      as: UInt.self
    ))
    let fnAddr: UInt
    if isInternal {
      fnAddr = unsafe calleePtr.load(fromByteOffset: functionOffset, as: UInt.self)
    } else {
      fnAddr = unsafe llintRawPtr(executableAddress(ofFunction: calleeBits)).load(fromByteOffset: functionOffset, as: UInt.self)
    }
    globalObj.vm.setTopCallFrame(cfr.address)
#if LLINT_PROBE_HOST_CALL
    if UInt64(cfr.argumentCountU32) != 0x7fff_ffff_ffff { Builtin.int_trap() }
#endif
    let fn = llintAsHostFunction(fnAddr)
    let result = fn(globalObj.raw, cfr.address)
    let frameAfter = CallFrame.fromFP()
    let calleeAfter = unsafe llintRawPtr(UInt(frameAfter.calleeValue))
    let globalAfter = GlobalObjectView(unsafe calleeAfter.load(
      fromByteOffset: isInternal ? LLINT_INTERNAL_FUNCTION_GLOBAL_OBJECT : LLINT_JSCALLEE_SCOPE,
      as: UInt.self
    ))
    let vm = globalAfter.vm
    if _slowPath(vm.hasException) {
      vm.setTopCallFrame(frameAfter.address)
      return (result, frameAfter.address, true)
    }
    return (result, frameAfter.address, false)
  }

  // 16o / 16l: VMEntryRecord & ProtoCallFrame setup / teardown.
  @inline(always) static func protoContext(_ proto: UInt) -> UInt {
    ProtoCallFrameView(proto).load(ProtoCallFrameFields.context)
  }
  @inline(always) static func protoGlobalObject(_ proto: UInt) -> UInt {
    ProtoCallFrameView(proto).load(ProtoCallFrameFields.globalObject)
  }

  @inline(always) static func enterVMRecord(_ vmAddr: UInt, _ context: UInt) -> UInt {
    let fp = LLIntRegs.sp() &- 16
    let frame = CallFrame(atAddress: fp)
    frame.writeFrameRecord(fp: LLIntRegs.fp(), lr: LLIntRegs.lr())
    LLIntRegs.setFP(fp)
    let recAddr = fp &- UInt(bitPattern: LLINT_VM_ENTRY_RECORD_SIZE)
    LLIntRegs.setSP(recAddr)
    let vm = VMView(vmAddr)
    let rec = VMEntryRecordView(recAddr)
    rec.store(VMEntryRecordFields.vm, vmAddr)
    rec.store(VMEntryRecordFields.context, context)
    rec.store(VMEntryRecordFields.prevTopCallFrame, vm.topCallFrame)
    rec.store(VMEntryRecordFields.prevTopEntryFrame, vm.topEntryFrame)
    return fp
  }

  // sanitizeStackForVMImpl (interpreter/VMEntry.swift; LowLevelInterpreter.asm's, which upstream gave the dc zva
  // fill): zero the stack the last sanitize left in use and this one does not, [vm.m_lastStackTop, sp), and leave sp
  // in m_lastStackTop. sp moves down to the start of the region while it is zeroed, so every write is above sp (a
  // signal handler's frame never lands in it), and nothing is written below that start: the caller must be frameless
  // (a frame or a spill would sit inside the region; check-frameless.sh). Each store and dc zva is its own asm
  // statement (SwiftLLIntBridge.h), so LLVM's loop-idiom pass cannot make a loop a bzero call.
  @inline(always) static func sanitizeStack(_ vmAddr: UInt) {
    let vm = VMView(vmAddr)
    var address = vm.load(VMFields.lastStackTop)
    let end = LLIntRegs.sp()
    // Negative controls (-D LLINT_SANITIZE_NEG<k>): 1 zeroes one pair past the end, 2 leaves m_lastStackTop as it was,
    // 3 rounds the dc zva blocks' end up instead of down, 4 traps on a region of 4 KB or more on the dc zva path (a
    // probe: the tests reach it).
#if !LLINT_SANITIZE_NEG2
    vm.store(VMFields.lastStackTop, end)
#endif
    if end <= address { return }
    LLIntRegs.setSP(address)
    fill: do {
      // sp, the end, is 16-byte aligned (AAPCS64); m_lastStackTop may be 8-byte aligned only.
      if address & 15 != 0 {
        address = swift_llint_zero_word_post(address)
        if end <= address { break fill }
      }
      // dc zva clears one 64-byte block per instruction when DCZID_EL0 reads 4 (a block of 2^4 four-byte words, use allowed).
      if swift_llint_dczid() == 4 {
        while address & 63 != 0 {
          address = swift_llint_zero_pair_post(address)
          if end <= address { break fill }
        }
#if LLINT_SANITIZE_NEG4
        if end &- address >= 4096 { LLIntRegs.trap() }
#endif
#if LLINT_SANITIZE_NEG3
        let blocks = (end &+ 63) & ~UInt(63)
#else
        let blocks = end & ~UInt(63)
#endif
        while address < blocks {
          address = swift_llint_dc_zva_post(address)
        }
        if end <= address { break fill }
      }
#if LLINT_SANITIZE_NEG1
      let stop = end &+ 16
#else
      let stop = end
#endif
      repeat {
        address = swift_llint_zero_pair_post(address)
      } while address < stop
    }
    LLIntRegs.setSP(end)
  }

  @inline(always) static func restoreVMRecord(entryFrame: UInt) -> (callerFP: UInt, returnPC: UInt) {
    let rec = VMEntryRecordView(entryFrame &- UInt(bitPattern: LLINT_VM_ENTRY_RECORD_SIZE))
    let vm = VMView(rec.load(VMEntryRecordFields.vm))
    vm.setTopCallFrame(rec.load(VMEntryRecordFields.prevTopCallFrame))
    vm.setTopEntryFrame(rec.load(VMEntryRecordFields.prevTopEntryFrame))
    let frame = CallFrame(atAddress: entryFrame)
    return (frame.callerFP, frame.returnPC)
  }

  @inline(always) static func buildVMFrame(_ fp: UInt, _ vmAddr: UInt, _ proto: UInt) -> UInt? {
    let p = unsafe llintRawPtr(proto)
    let padded = UInt(ProtoCallFrameView(proto).load(ProtoCallFrameFields.paddedArgCount))
    let frameAddr = (fp &- UInt(bitPattern: LLINT_VM_ENTRY_RECORD_SIZE)) &- ((padded &+ UInt(bitPattern: LLINT_CALL_FRAME_HEADER_SLOTS)) &<< 3)
    let vm = VMView(vmAddr)
    if frameAddr <= vm.softStackLimit { return nil }
    LLIntRegs.setSP(frameAddr)
    let f = unsafe llintU64Ptr(frameAddr)
    let pw = unsafe p.assumingMemoryBound(to: UInt64.self)
    unsafe f[2] = pw[0]; unsafe f[3] = pw[1]; unsafe f[4] = pw[2]; unsafe f[5] = pw[3]
    let argc = UInt32(truncatingIfNeeded: unsafe pw[2]) &- 1
    var slot = UInt32(truncatingIfNeeded: padded) &- 1
    while slot != argc {
      slot &-= 1
      unsafe f[6 &+ Int(slot)] = LLINT_JSVALUE_UNDEFINED
    }
    let argsAddr = ProtoCallFrameView(proto).load(ProtoCallFrameFields.args)
    let args = unsafe UnsafePointer(llintU64Ptr(argsAddr))
    var i = argc
    while i != 0 {
      i &-= 1
      unsafe f[6 &+ Int(i)] = args[Int(i)]
    }
    vm.setTopCallFrame(frameAddr)
    vm.setTopEntryFrame(fp)
    return frameAddr
  }

  @inline(always) static func buildVMFixedFrame(_ n: Int, _ fp: UInt, _ vmAddr: UInt, _ codeBlock: UInt,
                                                _ callee: UInt, _ thisVal: UInt, _ arg0: UInt, _ arg1: UInt) -> UInt {
    let size = (40 &+ (n &+ 1) &* 8 &+ 15) & ~15
    let frameAddr = (fp &- UInt(bitPattern: LLINT_VM_ENTRY_RECORD_SIZE)) &- UInt(size)
    LLIntRegs.setSP(frameAddr)
    let f = unsafe llintU64Ptr(frameAddr)
    unsafe f[2] = UInt64(codeBlock); unsafe f[3] = UInt64(callee); unsafe f[4] = UInt64(n &+ 1); unsafe f[5] = UInt64(thisVal)
    let stack = unsafe UnsafePointer(llintU64Ptr(fp &+ 16))
    for k in 0 ..< ((n &+ 1) & ~1) {
      let v: UInt = k == 0 ? arg0 : k == 1 ? arg1 : UInt(unsafe stack[k &- 2])
      let w: UInt = k < n ? v : (n == 1 ? arg0 : UInt(unsafe stack[n &- 3]))
      unsafe f[6 &+ k] = UInt64(w)
    }
    let vm = VMView(vmAddr)
    vm.setTopCallFrame(frameAddr)
    vm.setTopEntryFrame(fp)
    return frameAddr
  }

  @inline(always) static func setHostCalleeFrameRecord(_ frameAddr: UInt, callerFP: UInt) {
    CallFrame(atAddress: frameAddr).writeFrameRecord(fp: callerFP, lr: 0)
  }
}

// MARK: - bump allocation (AssemblyHelpers::emitAllocateWithNonNullAllocator's fast path)

// A LocalAllocator's current free interval [m_intervalStart, m_intervalEnd). Only the bump is done here; popping the
// next interval (the scrambled FreeCell chain) and refilling stay in C++, reached through the opcode's slow path.
// Sealed: a LocalAllocatorView writes the interval start it bumps, so it is made only here, from a JSC allocation
// profile or the VM (fileprivate init), never from an integer a handler holds.
@safe
struct LocalAllocatorView {
  fileprivate let raw: UInt
  @inline(always) fileprivate init(_ raw: UInt) { self.raw = raw }

  // The next cell and its size, or nil when the interval is used up. The allocator never makes an empty or
  // partial interval, so start < end means a whole cell is there (FreeList::allocateWithCellSize).
  @inline(always) func tryBump() -> FreshCell? {
    let p = unsafe UnsafeMutableRawPointer(llintU64Ptr(raw))
    let start = unsafe p.load(fromByteOffset: LLINT_ALLOCATOR_INTERVAL_START, as: UInt.self)
    let end = unsafe p.load(fromByteOffset: LLINT_ALLOCATOR_INTERVAL_END, as: UInt.self)
    guard _fastPath(start < end) else { return nil }
    let size = UInt(unsafe p.load(fromByteOffset: LLINT_ALLOCATOR_CELL_SIZE, as: UInt32.self))
#if !LLINT_NEW_OBJECT_NEG
    unsafe p.storeBytes(of: start &+ size, toByteOffset: LLINT_ALLOCATOR_INTERVAL_START, as: UInt.self)
#endif
    return FreshCell(address: start, size: size)
  }
}

// A cell just taken from a free interval: nothing else refers to it yet, and every word a reader can reach must be
// written before it is published. Its words are reachable only as a MutableSpan of the cell's own size.
@safe
struct FreshCell {
  let address: UInt
  fileprivate let size: UInt
  @inline(always) fileprivate init(address: UInt, size: UInt) { self.address = address; self.size = size }

  // A rope's words: the rope allocator's cells are sizeof(JSRopeString); the span is that size, so writing past it traps.
  @_lifetime(immortal)
  @inline(always)
  fileprivate func ropeWords() -> MutableSpan<UInt64> {
    if _slowPath(size < UInt(LLINT_JSROPESTRING_SIZE)) { Builtin.int_trap() }
    return unsafe _overrideLifetime(MutableSpan(_unsafeStart: llintU64Ptr(address), count: LLINT_JSROPESTRING_SIZE / 8), copying: ())
  }

  @_lifetime(immortal)
  @inline(always)
  private func words() -> MutableSpan<UInt64> {
    unsafe _overrideLifetime(MutableSpan(_unsafeStart: llintU64Ptr(address), count: Int(size &>> 3)), copying: ())
  }

  // op_create_this: as initializeFinalObject, plus the poly-proto slot (inline slot knownPolyProtoOffset = 0) when
  // the structure has no stored prototype (JIT::emit_op_create_this).
  @inline(always) fileprivate func initializeThisObject(structure: UInt, prototype: UInt64) {
    initializeFinalObject(structure: structure)
#if LLINT_CREATE_THIS_NEG
    let _ = prototype  // negative control: the poly-proto slot left empty
    return
#endif
    if _slowPath(StructureView(structure).prototype == 0) {
      var w = words()
      w[LLINT_JSOBJECT_INLINE_STORAGE_OFFSET / 8] = prototype
    }
  }

  // JSFinalObject with `structure` (emitStoreStructureWithTypeInfo, a null butterfly, emitInitializeInlineStorage):
  // header = StructureID | the structure's indexing mode, type, inline flags and cell state; inline slots = JSValue().
  @inline(always) fileprivate func initializeFinalObject(structure: UInt) {
    let blob = StructureView(structure).load(StructureFields.indexingModeOffset)
    let inlineCapacity = Int(StructureView(structure).load(StructureFields.inlineCapacityOffset))
    var w = words()
    w[0] = (UInt64(structure) & LLINT_STRUCTURE_ID_MASK) | UInt64(blob) &<< 32
    w[1] = 0
    // The inline slots, bounds-checked as a whole against the cell (the allocator was chosen for this structure's
    // size, so this never fails), then zeroed without a per-word check.
    let first = LLINT_JSOBJECT_INLINE_STORAGE_OFFSET / 8
    if _slowPath(first &+ inlineCapacity > w.count) { Builtin.int_trap() }
    unsafe swift_llint_zero_words(llintU64Ptr(address &+ UInt(first &* 8)), UInt(inlineCapacity))
  }
}

// a JSFunction's FunctionRareData (JSFunction::m_executableOrRareData with rareDataTag set): the this-object
// allocation profile op_create_this allocates from.
@safe
struct FunctionRareDataView {
  let raw: UInt
  // nil when the function has no rare data yet (the field holds its executable).
  @inline(always) init?(function: JSCellView) {
    let e = unsafe llintRawPtr(function.raw).load(fromByteOffset: LLINT_JSFUNCTION_EXECUTABLE_OR_RARE_DATA, as: UInt.self)
    guard e & UInt(LLINT_JSFUNCTION_RARE_DATA_TAG) != 0 else { return nil }
    self.raw = e &- UInt(LLINT_JSFUNCTION_RARE_DATA_TAG)
  }
  @inline(always) fileprivate var thisAllocator: UInt { load(FunctionRareDataFields.rareDataAllocator) }
  @inline(always) fileprivate var thisStructure: UInt { load(FunctionRareDataFields.rareDataStructure) }
  @inline(always) fileprivate var thisPrototype: UInt64 { load(FunctionRareDataFields.rareDataPrototype) }
}

// MARK: - two- and three-fiber JSRopeString allocation (SpeculativeJIT::compileMakeRope)

extension JSCellView {
  // a resolved JSString's StringImpl when it is an atom (StringImpl::isAtom), else nil (not a string, a
  // rope, or a non-atom string).
  @inline(always) var atomStringUID: UInt? {
    guard jsType == LLINT_JSTYPE_STRING else { return nil }
    let fiber = load(CellFields.jsstringFiberOffset)
    guard fiber & UInt(LLINT_JSSTRING_IS_ROPE_MASK) == 0 else { return nil }
    let flags = StringImplView(fiber).load(StringImplFields.flagsOffset)
    return flags & LLINT_STRING_IMPL_FLAG_IS_ATOM != 0 ? fiber : nil
  }

  // A Symbol's uid (its PrivateName's SymbolImpl), else nil.
  @inline(always) var symbolUID: UInt? {
    guard jsType == LLINT_JSTYPE_SYMBOL else { return nil }
    return load(CellFields.symbolImplOffset)
  }
  // A property key's uid as the megamorphic caches hold it: a resolved atom string's StringImpl or a Symbol's.
  @inline(always) var propertyKeyUID: UInt? { atomStringUID ?? symbolUID }

  // A JSString's length and whether it is all 8-bit: a rope's from its flags word and CompactFibers, a resolved
  // string's from its StringImpl.
  @inline(always) var jsStringLengthAndIs8Bit: (length: UInt32, is8Bit: Bool) {
    let fiber = load(CellFields.jsstringFiberOffset)
    if fiber & UInt(LLINT_JSSTRING_IS_ROPE_MASK) != 0 {
      let length = load(CellFields.jsropestringLength)
      return (length, fiber & UInt(LLINT_JSROPESTRING_IS_8BIT_IN_POINTER) != 0)
    }
    let length = StringImplView(fiber).load(StringImplFields.lengthOffset)
    let flags = StringImplView(fiber).load(StringImplFields.flagsOffset)
    return (length, flags & LLINT_STRING_IMPL_FLAG_8BIT != 0)
  }
}

extension VMView {
  // A rope of 2 or 3 JSStrings (fiber2 nil for 2), allocated from the VM's rope string allocator, or nil for the
  // C++ slow path: an empty fiber (jsString returns the other string unchanged), a total over JSString::MaxLength
  // (the OOM error), or an exhausted interval.
  @inline(always) func makeRope(_ fiber0: JSCellView, _ fiber1: JSCellView, _ fiber2: JSCellView?) -> UInt64? {
    let a = fiber0.jsStringLengthAndIs8Bit
    let b = fiber1.jsStringLengthAndIs8Bit
    var total = UInt64(a.length) &+ UInt64(b.length)
    var all8Bit = a.is8Bit && b.is8Bit
    guard _fastPath(a.length != 0 && b.length != 0) else { return nil }
    if let f2 = fiber2 {
      let c = f2.jsStringLengthAndIs8Bit
      guard _fastPath(c.length != 0) else { return nil }
      total &+= UInt64(c.length)
      all8Bit = all8Bit && c.is8Bit
    }
    guard _fastPath(total <= UInt64(LLINT_JSSTRING_MAX_LENGTH)) else { return nil }
#if LLINT_ROPE_NEG
    total &-= 1  // negative control: a rope one character short
#endif
    guard let cell = LocalAllocatorView(raw &+ UInt(LLINT_VM_ROPE_STRING_ALLOCATOR)).tryBump() else { return nil }
    let structure = load(VMFields.stringStructure)
    let flags = (all8Bit ? UInt64(LLINT_JSROPESTRING_IS_8BIT_IN_POINTER) : 0) | UInt64(LLINT_JSSTRING_IS_ROPE_MASK)
    let p1 = UInt64(fiber1.raw)
    let p2 = fiber2.map { UInt64($0.raw) } ?? 0
    cell.initializeRope(structure: structure,
                        fiber0Word: UInt64(fiber0.raw) | flags,
                        fiber1Word: total | p1 &<< 32,
                        fiber2Word: p1 &>> 32 | p2 &<< 16)
    if _slowPath(mutatorShouldBeFenced) { swift_llint_storefence() }
    return UInt64(cell.address)
  }
}

extension FreshCell {
  // JSRopeString: header, then m_fiber (fiber0 | is8Bit | isRope), then CompactFibers (length | fiber1 low 32;
  // fiber1 high 16 | fiber2 << 16).
  @inline(always) fileprivate func initializeRope(structure: UInt, fiber0Word: UInt64, fiber1Word: UInt64, fiber2Word: UInt64) {
    let blob = StructureView(structure).load(StructureFields.indexingModeOffset)
    var w = ropeWords()
    w[0] = (UInt64(structure) & LLINT_STRUCTURE_ID_MASK) | UInt64(blob) &<< 32
    w[LLINT_JSSTRING_FIBER_OFFSET / 8] = fiber0Word
    w[LLINT_JSROPESTRING_FIBER1 / 8] = fiber1Word
    w[LLINT_JSROPESTRING_FIBER2 / 8] = fiber2Word
  }
}

// Sealed: a JSC ObjectAllocationProfile's (allocator, structure[, prototype]) as read from op_new_object's metadata or
// a JSFunction's FunctionRareData. Its fields cannot be set or mixed from outside, so a handler can only ask for the
// object that profile describes: bump-allocate it and fully initialize it before anyone can see it.
@safe
struct ObjectAllocationProfileView {
  private let allocator: LocalAllocatorView
  private let structure: UInt
  private let prototype: UInt64

  @inline(always) fileprivate init?(allocator: UInt, structure: UInt, prototype: UInt64) {
    guard _fastPath(allocator != 0 && structure != 0) else { return nil }
    self.allocator = LocalAllocatorView(allocator)
    self.structure = structure
    self.prototype = prototype
  }

  // op_new_object: a JSFinalObject (JIT::emit_op_new_object). nil: the interval is used up.
  @inline(always) func allocateFinalObject(_ vm: VMView) -> UInt64? {
    guard let cell = allocator.tryBump() else { return nil }
    cell.initializeFinalObject(structure: structure)
    if _slowPath(vm.mutatorShouldBeFenced) { swift_llint_storefence() }
    return UInt64(cell.address)
  }

  // op_create_this: the same plus the poly-proto slot (JIT::emit_op_create_this).
  @inline(always) func allocateThisObject(_ vm: VMView) -> UInt64? {
    guard let cell = allocator.tryBump() else { return nil }
    cell.initializeThisObject(structure: structure, prototype: prototype)
    if _slowPath(vm.mutatorShouldBeFenced) { swift_llint_storefence() }
    return UInt64(cell.address)
  }
}

extension MetadataEntry {
  // op_new_object's OpNewObject::Metadata::m_objectAllocationProfile; nil until the profile is set up.
  @inline(always) var newObjectProfile: ObjectAllocationProfileView? {
    ObjectAllocationProfileView(allocator: ptrAddress(LLINT_NEW_OBJECT_ALLOCATOR), structure: ptrAddress(LLINT_NEW_OBJECT_STRUCTURE), prototype: 0)
  }
}

extension FunctionRareDataView {
  // The callee's this-object profile (FunctionRareData::m_objectAllocationProfile); nil until set up.
  @inline(always) var thisObjectProfile: ObjectAllocationProfileView? {
    ObjectAllocationProfileView(allocator: thisAllocator, structure: thisStructure, prototype: thisPrototype)
  }
}

extension MetadataEntry {
  // GetByIdMode::ProtoLoad's cached holder (GetByIdModeMetadataProtoLoad::cachedSlot), valid while the entry's
  // structure check passes (the prototype-chain watchpoints clear the mode otherwise).
  @inline(always) var protoLoadHolder: JSCellView { JSCellView(address: ptrAddress(LLINT_GET_BY_ID_CACHED_SLOT_OFFSET)) }
  // GetByIdMode::ProtoGetter (5): the holder in cachedSlot's low 48 bits (mode and hit count share its top bytes).
  @inline(always) var protoGetterHolder: JSCellView {
    JSCellView(address: ptrAddress(LLINT_GET_BY_ID_CACHED_SLOT_OFFSET) & 0xffff_ffff_ffff)
  }
}

// The Exception cell llint_slow_path_retrieve_and_clear_exception_if_catchable returned (non-null, not ~0).
@inline(always) func caughtExceptionCell(_ exception: UInt) -> JSCellView { JSCellView(address: exception) }

// Named fields instead of caller-chosen offsets for the inline-cache metadata handlers touch most (on MetadataEntry;
// per-opcode metadata types would replace it).
extension MetadataEntry {
  // GetByIdModeMetadata (get_by_id, get_length, iterator ops, instanceof's two lookups)
  @inline(always) var getByIdMode: UInt8 { u8(LLINT_GET_BY_ID_MODE_OFFSET) }
  @inline(always) var getByIdCachedOffset: Int32 { i32(LLINT_GET_BY_ID_CACHED_OFFSET) }
  // OpPutById::Metadata
  @inline(always) var putByIdOffset: Int32 { i32(LLINT_PUT_BY_ID_OFFSET) }
  // llint_slow_path_put_by_id's cache for a direct put the megamorphic store cache served on a site with no cache yet
  // (a direct put needs no structure chain): offset and new structure (0 for a replace) first, a fence, then the old
  // structure, which concurrent readers (the DFG's PutByStatus) take as the entry being valid.
  @inline(always) func cacheDirectPutById(oldID: UInt32, offset: Int32, newID: UInt32) {
    setU32(LLINT_PUT_BY_ID_OFFSET, UInt32(bitPattern: offset))
    setU32(LLINT_PUT_BY_ID_NEW_STRUCTURE_ID, newID)
    swift_llint_storefence()
    setU32(LLINT_PUT_BY_ID_OLD_STRUCTURE_ID, oldID)
  }
  @inline(always) var putByIdNewStructureID: UInt32 { u32(LLINT_PUT_BY_ID_NEW_STRUCTURE_ID) }
  // ArrayProfile::m_arrayProfileFlags of an entry that starts with an ArrayProfile
  @inline(always) func addArrayProfileFlags(_ bits: UInt32) { orU32(LLINT_ARRAY_PROFILE_FLAGS_OFFSET, bits) }
}

// Stage C, second step: the remaining metadata fields handlers read or write, by name.
extension MetadataEntry {
  @inline(always) var scopeAccessStructureOrWatchpoint: UInt32 { u32(LLINT_SCOPE_ACCESS_STRUCTURE_OR_WATCHPOINT) }  // resolve_scope / get_from_scope / put_to_scope: the cached structure (GlobalProperty) or watchpoint set
  @inline(always) var resolveScopeDepthOrEpoch: UInt32 { u32(LLINT_RESOLVE_SCOPE_DEPTH_OR_EPOCH) }  // resolve_scope: ClosureVar depth or the global lexical binding epoch
  @inline(always) var toThisStatus: UInt32 { u32(LLINT_TO_THIS_STATUS_OFFSET) }  // to_this: the cached status
  // slow_path_to_this for a result that is not the incoming object: ToThisConflicted and no cached structure.
  @inline(always) func setToThisConflicted() {
    setU32(0, 0)
    setU32(LLINT_TO_THIS_STATUS_OFFSET, 1)
  }
  @inline(always) var putPrivateNameOldStructureID: UInt32 { u32(LLINT_PUT_PRIVATE_NAME_OLD_STRUCTURE_ID) }  // put_private_name: the old structure
  @inline(always) var putPrivateNameNewStructureID: UInt32 { u32(LLINT_PUT_PRIVATE_NAME_NEW_STRUCTURE_ID) }  // put_private_name: the new structure (0: replace)
  @inline(always) var setPrivateBrandNewStructureID: UInt32 { u32(LLINT_SET_PRIVATE_BRAND_NEW_STRUCTURE_ID) }  // set_private_brand: the new structure
  @inline(always) var putPrivateNameOffset: Int32 { i32(LLINT_PUT_PRIVATE_NAME_OFFSET) }  // put_private_name: the property offset
  @inline(always) var getPrivateNameOffset: Int32 { i32(LLINT_GET_PRIVATE_NAME_OFFSET) }  // get_private_name: the property offset
  @inline(always) var getByIdDirectOffset: Int32 { i32(LLINT_GET_BY_ID_DIRECT_OFFSET) }  // get_by_id_direct: the property offset
  @inline(always) var createThisCachedCallee: UInt { ptrAddress(LLINT_CREATE_THIS_CACHED_CALLEE) }
  // The StructureID every inline-cache metadata kind handlers use keeps at offset 0 (GetByIdModeMetadata's
  // structureID, OpPutById's m_oldStructureID, the scope / private-name / to_this caches' structure).
  @inline(always) var cachedStructureID: UInt32 { u32(0) }
  // op_profile_type: OpProfileType::Metadata's TypeLocation*.
  @inline(always) var profileTypeLocation: UInt { ptrAddress(0) }
  // ArrayProfile::m_lastSeenStructureID of an entry that starts with an ArrayProfile.
  @inline(always) func setLastSeenStructureID(_ structureID: UInt32) { setU32(0, structureID) }  // create_this: the cached callee (1: seen multiple)
  @inline(always) func setCallArrayProfileStructure(_ structureID: UInt32) { setU32(LLINT_CALL_ARRAY_PROFILE_OR_CACHED_CALLEE, structureID) }  // call ops: the this-value structure (ArrayProfile)
  @inline(always) func setIteratorOpenArrayProfileStructure(_ structureID: UInt32) { setU32(LLINT_ITERATOR_OPEN_ARRAY_PROFILE, structureID) }  // iterator_open: the iterable structure
  @inline(always) func setIteratorNextIterableProfileStructure(_ structureID: UInt32) { setU32(LLINT_ITERATOR_NEXT_ITERABLE_PROFILE, structureID) }  // iterator_next: the iterable structure
  @inline(always) func setGetLengthArrayProfileStructure(_ structureID: UInt32) { setU32(LLINT_GET_LENGTH_ARRAY_PROFILE_OFFSET, structureID) }  // get_length: the base structure (ArrayProfile)
  @inline(always) var iteratorOpenModeMetadata: MetadataEntry { plus(LLINT_ITERATOR_MODE_METADATA_OFFSET) }  // iterator_open: the GetByIdModeMetadata for next
  @inline(always) var iteratorNextValueModeMetadata: MetadataEntry { plus(LLINT_ITERATOR_NEXT_VALUE_MODE_OFFSET) }  // iterator_next: the GetByIdModeMetadata for value
  @inline(always) var instanceofPrototypeModeMetadata: MetadataEntry { plus(LLINT_INSTANCEOF_PROTO_MODE_OFFSET) }  // instanceof: the GetByIdModeMetadata for prototype
}

// MARK: - builtin intrinsics in op_call

extension JSCellView {
  // The host function a JSFunction calls (NativeExecutable::m_function), or nil for anything else (a JS function, a
  // function with rare data, a non-function).
  @inline(always) var hostFunction: UInt? {
    guard jsType == LLINT_JSTYPE_JS_FUNCTION else { return nil }
    let e = load(CellFields.jsfunctionExecutableOrRareData)
    guard e & UInt(LLINT_JSFUNCTION_RARE_DATA_TAG) == 0 else { return nil }
    let executable = JSCellView(address: e)
    guard executable.jsType == LLINT_JSTYPE_NATIVE_EXECUTABLE else { return nil }
    return unsafe llintRawPtr(e).load(fromByteOffset: LLINT_NATIVE_EXECUTABLE_FUNCTION, as: UInt.self)
  }

  // The host function of a JSFunction whose NativeExecutable VM::getHostFunction marked (TypeInfoPerCellBit) as one the
  // Swift op_call answers inline; nil for every other function, decided before any host comparison.
  @inline(always) var intrinsicHostFunction: UInt? {
    // The function cell carries the mark too (JSFunction::create copies it from the executable), so a call to any
    // other function stops at this flag test.
    guard typeFlags & LLINT_TYPE_FLAG_PER_CELL_BIT != 0, jsType == LLINT_JSTYPE_JS_FUNCTION else { return nil }
    let e = LLIntFrameOps.executableAddress(ofFunction: UInt64(raw))
    let executable = JSCellView(address: e)
    guard executable.typeFlags & LLINT_TYPE_FLAG_PER_CELL_BIT != 0, executable.jsType == LLINT_JSTYPE_NATIVE_EXECUTABLE else { return nil }
    return unsafe llintRawPtr(e).load(fromByteOffset: LLINT_NATIVE_EXECUTABLE_FUNCTION, as: UInt.self)
  }
}

extension CalleeFrameView {
  // The first argument of a call whose argument count (this included) is at least 2.
  @inline(always) var firstArgument: UInt64 {
    unsafe _overrideLifetime(MutableSpan(_unsafeStart: raw, count: 7), copying: ())[6]
  }
  // The second argument of a call whose argument count (this included) is at least 3.
  @inline(always) var secondArgument: UInt64 {
    unsafe _overrideLifetime(MutableSpan(_unsafeStart: raw, count: 8), copying: ())[7]
  }
}

extension JSCellView {
  // a resolved JSString's length, nil for a rope.
  @inline(always) var jsStringResolvedLength: UInt32? {
    let fiber = load(CellFields.jsstringFiberOffset)
    guard fiber & UInt(LLINT_JSSTRING_IS_ROPE_MASK) == 0 else { return nil }
    return StringImplView(fiber).load(StringImplFields.lengthOffset)
  }

  // JSArray::pushInline's fast case: one value into spare capacity of a non-copy-on-write Int32 / Contiguous
  // / Double array whose shape the value fits (an Int32 into Int32; a number other than NaN into Double). Returns the
  // new length, or nil for everything pushInline does more for (growth, conversion, ArrayStorage, copy-on-write).
  // A Contiguous store of a cell needs the caller's write barrier.
  @inline(always) func pushIfSpareCapacity(_ v: UInt64, _ numberTag: UInt64) -> UInt32? {
    let indexing = indexingTypeAndMisc
    guard indexing & LLINT_INDEXING_IS_ARRAY != 0, indexing & LLINT_INDEXING_COPY_ON_WRITE == 0 else { return nil }
    let shape = indexing & LLINT_INDEXING_SHAPE_MASK
    let b = butterfly
    let length = b.publicLength
    let capacity = b.vectorLength
    guard length < capacity else { return nil }
    if shape == LLINT_INDEXING_CONTIGUOUS_SHAPE || (shape == LLINT_INDEXING_INT32_SHAPE && v >= numberTag) {
      b.setContiguousElement(at: Int(length), limit: Int(capacity), v)
    } else if shape == LLINT_INDEXING_DOUBLE_SHAPE && v & numberTag != 0 {
      let d = v >= numberTag ? Double(Int32(truncatingIfNeeded: v)) : Double(bitPattern: v &+ numberTag)
      guard d == d else { return nil }
      b.setDoubleElement(at: Int(length), limit: Int(capacity), d)
    } else {
      return nil
    }
    b.setPublicLength(length &+ 1)
    return length &+ 1
  }
}

// Stage C, third step: the 64-bit metadata fields handlers read.
extension MetadataEntry {
  @inline(always) var scopeAccessOperand: UInt64 { u64(LLINT_SCOPE_ACCESS_OPERAND) }  // get_from_scope / put_to_scope: the cached operand (variable pointer, offset or scope offset)
  @inline(always) var resolveScopeConstantScope: UInt64 { u64(LLINT_RESOLVE_SCOPE_CONSTANT_SCOPE) }  // resolve_scope: the constant scope (GlobalProperty / GlobalVar / GlobalLexicalVar)
  @inline(always) var callLinkMonomorphicDestination: UInt64 { u64(LLINT_CALL_LINK_INFO_MONOMORPHIC_DEST) }  // call ops: the linked callee entry
  @inline(always) var callLinkCodeBlock: UInt64 { u64(LLINT_CALL_LINK_INFO_CODE_BLOCK) }  // call ops: the linked callee CodeBlock
  @inline(always) var callLinkCallee: UInt64 { u64(LLINT_CALL_LINK_INFO_CALLEE) }  // call ops: the linked callee
  @inline(always) var privateBrand: UInt64 { u64(LLINT_PRIVATE_BRAND_BRAND_OFFSET) }  // check_private_brand / set_private_brand: the cached brand
  @inline(always) var getPrivateNameProperty: UInt64 { u64(LLINT_GET_PRIVATE_NAME_PROPERTY) }
  @inline(always) var putPrivateNameProperty: UInt64 { u64(LLINT_PUT_PRIVATE_NAME_PROPERTY) }  // put_private_name: the cached private name  // get_private_name: the cached property (private name)
  @inline(always) var callArrayProfileOrCachedCallee64: UInt64 { u64(LLINT_CALL_ARRAY_PROFILE_OR_CACHED_CALLEE) }  // call ops: the array-profile / cached-callee word
}

// MARK: - substrings (jsSubstringOfResolved)

extension JSCellView {
  // A string's characters as (base, offset, length): a resolved string is its own base; a substring rope names its
  // resolved base and offset (JSRopeString::substringBase / substringOffset); nil for any other rope.
  @inline(always) var substringSource: (base: JSCellView, offset: UInt32, length: UInt32)? {
    let fiber = load(CellFields.jsstringFiberOffset)
    if fiber & UInt(LLINT_JSSTRING_IS_ROPE_MASK) == 0 {
      return (self, 0, StringImplView(fiber).load(StringImplFields.lengthOffset))
    }
    guard fiber & UInt(LLINT_JSROPESTRING_IS_SUBSTRING_IN_POINTER) != 0 else { return nil }
    let w1 = load(CellFields.jsropestringFiber1)  // length | fiber1 low 32
    let w2 = load(CellFields.jsropestringFiber2)  // fiber1 high 16 | fiber2 << 16
    let base = UInt(w1 &>> 32) | UInt(w2 & 0xffff) &<< 32
    return (JSCellView(address: base), UInt32(truncatingIfNeeded: w2 &>> 16), UInt32(truncatingIfNeeded: w1))
  }

  // A resolved string's StringImpl is 8-bit.
  @inline(always) fileprivate var resolvedIs8Bit: Bool {
    let impl = load(CellFields.jsstringFiberOffset)
    return (StringImplView(impl).load(StringImplFields.flagsOffset) & LLINT_STRING_IMPL_FLAG_8BIT) != 0
  }
}

extension VMView {
  // jsSubstringOfResolved(base, offset, length) for 3 <= length < base's length: a substring rope allocated from the
  // rope allocator ({rope | substring | 8-bit, fiber1 = base, fiber2 = offset}, as JSRopeString's substring
  // constructor). nil: an exhausted interval.
  @inline(always) func makeSubstring(of base: JSCellView, offset: UInt32, length: UInt32) -> UInt64? {
    guard let cell = LocalAllocatorView(raw &+ UInt(LLINT_VM_ROPE_STRING_ALLOCATOR)).tryBump() else { return nil }
    let structure = load(VMFields.stringStructure)
    let flags = UInt64(LLINT_JSSTRING_IS_ROPE_MASK) | UInt64(LLINT_JSROPESTRING_IS_SUBSTRING_IN_POINTER)
              | (base.resolvedIs8Bit ? UInt64(LLINT_JSROPESTRING_IS_8BIT_IN_POINTER) : 0)
    let b = UInt64(base.raw)
    cell.initializeRope(structure: structure, fiber0Word: flags,
                        fiber1Word: UInt64(length) | b &<< 32,
                        fiber2Word: b &>> 32 | UInt64(offset) &<< 16)
    if _slowPath(mutatorShouldBeFenced) { swift_llint_storefence() }
    return UInt64(cell.address)
  }
}

// MARK: - Stage B: cells whose provenance is the bytecode, not a JS value

extension FrameSpan {
  // A register the bytecode generator guarantees holds a cell: the scope operand of resolve_scope / get_from_scope /
  // put_to_scope / get_parent_scope, the base of get/put_internal_field (a builtin's internal object), a for-in
  // enumerator, a barrier base the fast path already saw as a cell. Built without a tag check because no program
  // value reaches these registers.
  @inline(always) func bytecodeCellOperand(_ reg: Int) -> JSCellView { JSCellView(read(reg)) }
}

// A scope from the scope chain (JSScope::m_next of a scope at a resolved depth > 0) or a resolve_scope cache's
// constant scope: a JSScope by the scope-chain invariant, so built without a tag check.
@inline(always) func scopeChainCell(_ scope: UInt64) -> JSCellView { JSCellView(scope) }

// MARK: - getter calls from op_get_by_id

extension JSCellView {
  // GetterSetter::m_getter of a GetterSetter cell (a JSObject, or null for an accessor without a getter).
  @inline(always) var getterSetterGetter: UInt64 {
    load(CellFields.getterSetterGetter)
  }
  @inline(always) var getterSetterSetter: UInt64 {
    load(CellFields.getterSetterSetter)
  }
}

extension CallFrame {
  // A callee frame for a getter call from op_get_by_id, below the caller's frame (get_by_id reserves no outgoing
  // call area): header and `this`, 16-aligned, with the CodeBlock, callee, argumentCountIncludingThis = 1 and `this`
  // stored as the virtual-call trampoline leaves them. Returns the address the call's sp is set to (frame + 16).
  @inline(always) static func pushGetterFrame(belowSP sp: UInt, callee: UInt64, codeBlock: UInt, thisValue: UInt64) -> UInt {
    let thisSlot = LLINT_CALL_FRAME_HEADER_SLOTS &* 8
    let frame = (sp &- UInt(thisSlot &+ 8)) & ~UInt(15)
    let p = unsafe llintMutPtr(frame)
    unsafe p.storeBytes(of: UInt64(codeBlock), toByteOffset: LLINT_CALL_FRAME_CODE_BLOCK_SLOT, as: UInt64.self)
    unsafe p.storeBytes(of: callee, toByteOffset: LLINT_CALL_FRAME_CALLEE_SLOT, as: UInt64.self)
    unsafe p.storeBytes(of: UInt64(1), toByteOffset: LLINT_CALL_FRAME_ARG_COUNT_SLOT, as: UInt64.self)
    unsafe p.storeBytes(of: thisValue, toByteOffset: thisSlot, as: UInt64.self)
    return frame &+ 16
  }

  // A setter's callee frame: as pushGetterFrame, with argumentCountIncludingThis = 2 and the value after `this`.
  @inline(always) static func pushSetterFrame(belowSP sp: UInt, callee: UInt64, codeBlock: UInt, thisValue: UInt64,
                                              argument: UInt64) -> UInt {
    let thisSlot = LLINT_CALL_FRAME_HEADER_SLOTS &* 8
    let frame = (sp &- UInt(thisSlot &+ 16)) & ~UInt(15)
    let p = unsafe llintMutPtr(frame)
    unsafe p.storeBytes(of: UInt64(codeBlock), toByteOffset: LLINT_CALL_FRAME_CODE_BLOCK_SLOT, as: UInt64.self)
    unsafe p.storeBytes(of: callee, toByteOffset: LLINT_CALL_FRAME_CALLEE_SLOT, as: UInt64.self)
    unsafe p.storeBytes(of: UInt64(2), toByteOffset: LLINT_CALL_FRAME_ARG_COUNT_SLOT, as: UInt64.self)
    unsafe p.storeBytes(of: thisValue, toByteOffset: thisSlot, as: UInt64.self)
    unsafe p.storeBytes(of: argument, toByteOffset: thisSlot &+ 8, as: UInt64.self)
    return frame &+ 16
  }
}

// MARK: - varargs calls from DirectArguments

extension JSCellView {
  // A DirectArguments with no overridden (mapped) arguments: m_length, which is what DirectArguments::length and
  // sizeOfVarargs read for it; nil otherwise.
  @inline(always) var directArgumentsVarargsLength: UInt32? {
    guard load(CellFields.directArgumentsMapped) == 0 else { return nil }
    return load(CellFields.directArgumentsLength)
  }
}

// The elements of a varargs source that sizeOfVarargs and loadVarargs read without running JS or looking at a
// prototype: a DirectArguments without mapped (overridden) arguments, whose length is m_length and whose values are
// its inline storage; or a JSArray (ArrayType, so `length` is its own non-configurable property) with Int32 or
// Contiguous storage (copy-on-write included, which JSArray::copyToArguments reads the same way), whose length is the
// butterfly's publicLength. A hole (the empty value, 0) sends JSArray::copyToArguments to a [[Get]] on the prototype
// chain, so hasNoHole must hold for the elements that are copied (a DirectArguments without mapped arguments has
// none, so it is not scanned).
@safe
struct VarargsElements {
  let address: UInt
  let count: UInt32
  let mayHaveHoles: Bool

  @_lifetime(immortal)
  @inline(always) func span() -> Span<UInt64> {
    unsafe _overrideLifetime(Span(_unsafeStart: UnsafePointer<UInt64>(Builtin.inttoptr_Word(address._builtinWordValue)),
                                  count: Int(count)), copying: ())
  }

  @inline(always) func hasNoHole(from first: UInt32) -> Bool {
    if !mayHaveHoles { return true }
    let elements = span()
    var i = Int(first)
    while i < elements.count {
      if elements[i] == 0 { return false }
      i &+= 1
    }
    return true
  }
}

extension JSCellView {
  @inline(always) var varargsFastElements: VarargsElements? {
    let type = jsType
    if _fastPath(type == LLINT_JSTYPE_DIRECT_ARGUMENTS) {  // tested first: f.apply(this, arguments) predates the rest
      guard let length = directArgumentsVarargsLength else { return nil }
      return VarargsElements(address: raw &+ UInt(LLINT_DIRECT_ARGUMENTS_STORAGE_OFFSET), count: length, mayHaveHoles: false)
    }
    if type == LLINT_JSTYPE_CELL_BUTTERFLY { return cellButterflyContiguousElements }
    guard type == LLINT_JSTYPE_ARRAY else { return nil }
    let shape = indexingTypeAndMisc & (LLINT_INDEXING_SHAPE_MASK | LLINT_INDEXING_IS_ARRAY)
    guard shape == LLINT_INDEXING_IS_ARRAY | LLINT_INDEXING_INT32_SHAPE
       || shape == LLINT_INDEXING_IS_ARRAY | LLINT_INDEXING_CONTIGUOUS_SHAPE else { return nil }
    let b = butterfly
    return VarargsElements(address: b.raw, count: b.publicLength, mayHaveHoles: true)
  }
}

extension JSCellView {
  // varargsFastElements for a cell it has already accepted, with nothing run since (the frameless fill): the same
  // elements without repeating the checks.
  @inline(always) var acceptedVarargsElements: VarargsElements {
    let type = jsType
    if _fastPath(type == LLINT_JSTYPE_DIRECT_ARGUMENTS) {
      return VarargsElements(address: raw &+ UInt(LLINT_DIRECT_ARGUMENTS_STORAGE_OFFSET),
                             count: load(CellFields.directArgumentsLength), mayHaveHoles: false)
    }
    let b = type == LLINT_JSTYPE_CELL_BUTTERFLY ? ButterflyView(raw &+ UInt(LLINT_CELL_BUTTERFLY_DATA_OFFSET)) : butterfly
    return VarargsElements(address: b.raw, count: b.publicLength, mayHaveHoles: true)
  }
}

extension JSCellView {
  // A JSCellButterfly's elements (JSCellButterfly::copyToArguments reads get(i), the raw word, for a Contiguous one;
  // op_spread's results always are Contiguous), nil for a Double one.
  @inline(always) var cellButterflyContiguousElements: VarargsElements? {
    guard indexingTypeAndMisc & LLINT_INDEXING_SHAPE_MASK == LLINT_INDEXING_CONTIGUOUS_SHAPE else { return nil }
    let b = ButterflyView(raw &+ UInt(LLINT_CELL_BUTTERFLY_DATA_OFFSET))
    return VarargsElements(address: b.raw, count: b.publicLength, mayHaveHoles: true)
  }
}

extension CalleeFrameView {
  // setupVarargsFrameAndSetThis + varargsSetup's stores (llint_slow_path_call_varargs, construct_varargs,
  // super_construct_varargs) for a VarargsElements source: elements[firstVarArg ..< firstVarArg + length] after
  // `this`, argumentCountIncludingThis = length + 1, the callee and the caller frame. The frame lies below sp.
  @inline(always) func fillVarargsFrame(from elements: VarargsElements, firstVarArg: UInt32, length: UInt32,
                                        thisValue: UInt64, callee: UInt64, callerFrame: UInt) {
    let thisSlot = LLINT_CALL_FRAME_HEADER_SLOTS
    var frame = unsafe _overrideLifetime(MutableSpan(_unsafeStart: raw, count: thisSlot &+ 1 &+ Int(length)), copying: ())
    let source = elements.span()
    let first = Int(firstVarArg)
    frame[0] = UInt64(callerFrame)
    frame[3] = callee
    frame[thisSlot] = thisValue
    for i in 0..<Int(length) {
      frame[thisSlot &+ 1 &+ i] = source[first &+ i]
    }
    setArgCountIncludingThis(length &+ 1)
  }
}

extension CalleeFrameView {
  // setupVarargsFrameWithSpreadAndSetThis + varargsSetup's stores (llint_slow_path_call_varargs_with_spread): the
  // argument list's slots argv, argv - 1, ..., argv - (argc - 1) in order, each JSCellButterfly (a spread) replaced by
  // its elements, after `this`; argumentCountIncludingThis = length + 1, the callee and the caller frame. `length` is
  // what varargsWithSpreadFrame summed; every Contiguous check it made still holds (nothing ran in between).
  @inline(always) func fillVarargsFrameWithSpread(from f: FrameSpan, argv: Int, argc: Int, length: Int, notCellMask: UInt64,
                                                  thisValue: UInt64, callee: UInt64, callerFrame: UInt) {
    let thisSlot = LLINT_CALL_FRAME_HEADER_SLOTS
    var frame = unsafe _overrideLifetime(MutableSpan(_unsafeStart: raw, count: thisSlot &+ 1 &+ length), copying: ())
    frame[0] = UInt64(callerFrame)
    frame[3] = callee
    frame[thisSlot] = thisValue
    var k = thisSlot &+ 1
    for i in 0..<argc {
      let v = f.read(argv &- i)
      if let spread = spreadCell(v, notCellMask) {
        guard let elements = spread.cellButterflyContiguousElements else { LLIntRegs.trap() }
        let source = elements.span()
        for j in 0..<source.count {
#if LLINT_VARARGS_SPREAD_NEG
          frame[k] = source[source.count &- 1 &- j]  // negative control: a spread's elements in reverse order
#else
          frame[k] = source[j]
#endif
          k &+= 1
        }
      } else {
        frame[k] = v
        k &+= 1
      }
    }
    setArgCountIncludingThis(UInt32(truncatingIfNeeded: length &+ 1))
  }
}

// A slot of a call_varargs_with_spread argument list is a spread iff it holds a JSCellButterfly: op_spread's result,
// never a user value (sizeFrameForVarargsWithSpreadBuffer relies on the same fact, without the bit vector).
@inline(always) func spreadCell(_ v: UInt64, _ notCellMask: UInt64) -> JSCellView? {
  guard v & notCellMask == 0 else { return nil }
  let cell = JSCellView(v, notCellMask)
  return cell.jsType == LLINT_JSTYPE_CELL_BUTTERFLY ? cell : nil
}

extension MetadataEntry {
  // CallLinkInfo::updateMaxArgumentCountIncludingThisForVarargs for a varargs call's metadata (uint8_t, capped); `at`
  // is the CallLinkInfo's offset in the metadata.
  @inline(always) func updateVarargsMaxArgumentCount(_ argumentCountIncludingThis: UInt32, callLinkInfo: Int) {
    let at = callLinkInfo &+ LLINT_CALL_LINK_INFO_MAX_VARARGS_ARGC
    let current = u8(at)
    if UInt32(current) < argumentCountIncludingThis {
      setU8(at, UInt8(truncatingIfNeeded: Swift.min(argumentCountIncludingThis, 255)))
    }
  }
}

// MARK: - op_create_direct_arguments (DirectArguments::createByCopying, SpeculativeJIT::compileCreateDirectArguments)

extension GlobalObjectView {
  // JSGlobalObject::m_directArgumentsStructure (a WriteBarrierStructureID).
  @inline(always) var directArgumentsStructureID: UInt32 {
    load(GlobalObjectFields.directArgumentsStructure)
  }
}

extension CallFrame {
  // CallFrame::getArgumentUnsafe(i): argument i after `this`; valid up to the arity-padded parameter count.
  @inline(always) func argumentIncludingPadding(_ i: Int) -> UInt64 {
    unsafe raw[LLINT_CALL_FRAME_HEADER_SLOTS &+ 1 &+ i]
  }
}

extension FreshCell {
  // DirectArguments(vm, structure, length, capacity) + finishCreation + createByCopying's stores: header, null
  // butterfly, no modified-arguments descriptor, the callee, m_length / m_minCapacity, no mapped arguments, then
  // capacity arguments from the frame. The span is the cell's own size, checked once against the capacity.
  @inline(always) fileprivate func initializeDirectArguments(structure: UInt, callee: UInt64, length: UInt32, capacity: UInt32,
                                                             frame: CallFrame) {
    let blob = StructureView(structure).load(StructureFields.indexingModeOffset)
    var w = words()
    let storage = LLINT_DIRECT_ARGUMENTS_STORAGE_OFFSET / 8
    if _slowPath(storage &+ Int(capacity) > w.count) { Builtin.int_trap() }
    w[0] = (UInt64(structure) & LLINT_STRUCTURE_ID_MASK) | UInt64(blob) &<< 32
    w[1] = 0
    w[LLINT_DIRECT_ARGUMENTS_MODIFIED_DESCRIPTOR / 8] = 0
    w[LLINT_DIRECT_ARGUMENTS_CALLEE / 8] = callee
    w[LLINT_DIRECT_ARGUMENTS_LENGTH / 8] = UInt64(length) | UInt64(capacity) &<< 32
    w[LLINT_DIRECT_ARGUMENTS_MAPPED / 8] = 0
    for i in 0..<Int(capacity) { w[storage &+ i] = frame.argumentIncludingPadding(i) }
  }
}

extension VMView {
  // A DirectArguments for `frame` from heap.cellSpace's size-class allocator (allocationSize(capacity)), or nil for
  // the C++ slow path: past the size classes, an allocator not created yet, or an exhausted interval.
  @inline(always) func makeDirectArguments(structureID: UInt32, callee: UInt64, length: UInt32, capacity: UInt32,
                                           frame: CallFrame) -> UInt64? {
    guard let cell = cellSpaceCell(size: UInt(LLINT_DIRECT_ARGUMENTS_STORAGE_OFFSET) &+ UInt(capacity) &* 8) else { return nil }
    cell.initializeDirectArguments(structure: swift_llint_structure_base() &+ UInt(structureID), callee: callee,
                                   length: length, capacity: capacity, frame: frame)
    if _slowPath(mutatorShouldBeFenced) { swift_llint_storefence() }
    return UInt64(cell.address)
  }
}

extension VMView {
  // A cell of `size` bytes from heap.cellSpace's size-class allocator (CompleteSubspace::allocatorFor:
  // m_allocatorForSizeStep[(size + 15) / 16], as emitAllocateVariableSized); nil past the size classes, for an
  // allocator not created yet, or an exhausted interval.
  @inline(always) fileprivate func cellSpaceCell(size: UInt) -> FreshCell? {
    guard _fastPath(size <= UInt(LLINT_MARKED_SPACE_LARGE_CUTOFF)) else { return nil }
    let index = (size &+ UInt(LLINT_MARKED_SPACE_SIZE_STEP) &- 1) / UInt(LLINT_MARKED_SPACE_SIZE_STEP)
    let allocator = unsafe llintRawPtr(raw).load(fromByteOffset: LLINT_VM_CELL_SPACE_ALLOCATORS &+ Int(index) &* LLINT_ALLOCATOR_SIZE, as: UInt.self)
    guard _fastPath(allocator != 0) else { return nil }
    return LocalAllocatorView(allocator).tryBump()
  }

  // MARK: op_create_lexical_environment (JSLexicalEnvironment::create, compileCreateActivation)

  // A JSLexicalEnvironment for `symbolTable` under `scope`, its variables set to `initialValue` (undefined or the TDZ
  // empty value), or nil for C++: the table's singleton scope watchpoint not yet invalidated (notifyCreation records
  // or fires it; a fat InferredValue also goes to C++), or no cell (as cellSpaceCell).
  @inline(always) func makeLexicalEnvironment(globalObject: GlobalObjectView, scope: UInt64, symbolTable: JSCellView,
                                              initialValue: UInt64) -> UInt64? {
    let t = unsafe llintRawPtr(symbolTable.raw)
    let singleton = unsafe t.load(fromByteOffset: LLINT_SYMBOL_TABLE_SINGLETON, as: UInt.self)
    guard _fastPath(singleton & 7 == UInt(LLINT_INFERRED_VALUE_THIN_INVALIDATED)) else { return nil }
    let scopeSize = UInt(unsafe t.load(fromByteOffset: LLINT_SYMBOL_TABLE_MAX_SCOPE_OFFSET, as: UInt32.self) &+ 1)
    guard let cell = cellSpaceCell(size: UInt(LLINT_LEXICAL_ENVIRONMENT_VARIABLES) &+ scopeSize &* 8) else { return nil }
    cell.initializeLexicalEnvironment(structure: swift_llint_structure_base() &+ UInt(globalObject.lexicalEnvironmentStructureID),
                                      scope: scope, symbolTable: UInt64(symbolTable.raw), scopeSize: Int(scopeSize),
                                      initialValue: initialValue)
    if _slowPath(mutatorShouldBeFenced) { swift_llint_storefence() }
    return UInt64(cell.address)
  }
}

extension GlobalObjectView {
  // JSGlobalObject::m_lexicalEnvironmentStructure (activationStructure(), a WriteBarrierStructureID).
  @inline(always) var lexicalEnvironmentStructureID: UInt32 {
    load(GlobalObjectFields.lexicalEnvironmentStructure)
  }
}

extension FreshCell {
  // JSLexicalEnvironment(vm, structure, scope, symbolTable, initialValue): header, null butterfly, JSScope::m_next,
  // JSSymbolTableObject::m_symbolTable, then scopeSize variables = initialValue. One span of the cell's own size,
  // checked once against the variable count.
  @inline(always) fileprivate func initializeLexicalEnvironment(structure: UInt, scope: UInt64, symbolTable: UInt64,
                                                                scopeSize: Int, initialValue: UInt64) {
    let blob = StructureView(structure).load(StructureFields.indexingModeOffset)
    var w = words()
    let first = LLINT_LEXICAL_ENVIRONMENT_VARIABLES / 8
    if _slowPath(first &+ scopeSize > w.count) { Builtin.int_trap() }
    w[0] = (UInt64(structure) & LLINT_STRUCTURE_ID_MASK) | UInt64(blob) &<< 32
    w[1] = 0
    w[LLINT_JSSCOPE_NEXT / 8] = scope
    w[LLINT_SYMBOL_TABLE_OBJECT_TABLE / 8] = symbolTable
#if LLINT_LEXENV_NEG
    // negative control: the TDZ (empty) and undefined starting values swapped
    let swapped = initialValue == 0 ? UInt64(LLINT_JSVALUE_UNDEFINED) : 0
    for i in 0..<scopeSize { w[first &+ i] = swapped }
#else
    for i in 0..<scopeSize { w[first &+ i] = initialValue }
#endif
  }
}

// MARK: - op_new_array (constructArrayNegativeIndexed, SpeculativeJIT::compileNewArray)

extension MetadataEntry {
  // op_new_array's ArrayAllocationProfile::m_storage: the last allocated array (low 48 bits) and
  // (indexingType << 8 | vectorLength) above it.
  @inline(always) var arrayAllocationProfileBits: UInt64 { u64(LLINT_NEW_ARRAY_PROFILE) }
  @inline(always) fileprivate func setArrayAllocationProfile(_ bits: UInt64) {
    unsafe llintMutPtr(raw).storeBytes(of: bits, toByteOffset: LLINT_NEW_ARRAY_PROFILE, as: UInt64.self)
  }
  // ArrayAllocationProfile::updateLastAllocation: replace the pointer, keep the indexing type and length hint.
  @inline(always) fileprivate func setArrayAllocationProfileLastArray(_ array: UInt64) {
    let keep = arrayAllocationProfileBits & ~UInt64(0xffff_ffff_ffff)
    unsafe llintMutPtr(raw).storeBytes(of: keep | array, toByteOffset: LLINT_NEW_ARRAY_PROFILE, as: UInt64.self)
  }
}

extension VMView {
  // A cell of `size` bytes from heap.auxiliarySpace's size-class allocator (butterflies), as cellSpaceCell.
  @inline(always) fileprivate func auxiliaryCell(size: UInt) -> FreshCell? {
    guard _fastPath(size <= UInt(LLINT_MARKED_SPACE_LARGE_CUTOFF)) else { return nil }
    let index = (size &+ UInt(LLINT_MARKED_SPACE_SIZE_STEP) &- 1) / UInt(LLINT_MARKED_SPACE_SIZE_STEP)
    let allocator = unsafe llintRawPtr(raw).load(fromByteOffset: LLINT_VM_AUXILIARY_SPACE_ALLOCATORS &+ Int(index) &* LLINT_ALLOCATOR_SIZE, as: UInt.self)
    guard _fastPath(allocator != 0) else { return nil }
    return LocalAllocatorView(allocator).tryBump()
  }

  // A JSArray of `count` elements (element(i) = values[-i]) with the profile's indexing type, or nil for C++: the
  // profile's last array changed indexing type (selectIndexingType would update the profile), the global object's
  // structure for that shape is not one of that type (having a bad time), the values do not fit the shape
  // (initializeIndex would convert it: a non-int32 in Int32, a non-number or NaN in Double, anything but no
  // elements in Undecided), or no cell. Then updateLastAllocation.
  @inline(always) func makeArray(globalObject: GlobalObjectView, profile: MetadataEntry, count: Int, publicLength: Int? = nil,
                                 _ numberTag: UInt64, element: (Int) -> UInt64) -> UInt64? {
    // publicLength (op_new_array_with_size, constructEmptyArray): that many holes after the `count` elements.
    let length = publicLength ?? count
    let bits = profile.arrayAllocationProfileBits
    var indexingType = UInt8(truncatingIfNeeded: bits &>> 56)
    let last = UInt(bits & 0xffff_ffff_ffff)
    if last != 0 {
      let lastCell = JSCellView(address: last)
      let lastType = lastCell.indexingTypeAndMisc & LLINT_ALL_ARRAY_TYPES
      if lastType != indexingType {
        // ArrayAllocationProfile::updateProfile, as selectIndexingType runs it: the least upper bound (max) of the
        // profile's type and the last array's, the vector length hint raised to the last array's (at most
        // BASE_CONTIGUOUS_VECTOR_LEN_MAX), the last array forgotten. Copy-on-write profiles stay in C++.
        guard (indexingType | lastType) & LLINT_INDEXING_COPY_ON_WRITE == 0 else { return nil }
#if LLINT_NEW_ARRAY_PROFILE_NEG
        let lub = indexingType  // negative control: the profile never learns
#else
        let lub = Swift.max(indexingType & LLINT_ALL_WRITABLE_ARRAY_TYPES, lastType)
#endif
        let lastVector = lastType & LLINT_INDEXING_SHAPE_MASK != 0 ? UInt64(lastCell.butterfly.vectorLength) : 0
        let hint = Swift.min(Swift.max((bits &>> 48) & 0xff, lastVector), UInt64(LLINT_BASE_CONTIGUOUS_VECTOR_LEN_MAX))
        profile.setArrayAllocationProfile(UInt64(lub) &<< 56 | hint &<< 48)
        indexingType = lub
      }
    }
    let shape = indexingType & LLINT_INDEXING_SHAPE_MASK
    guard indexingType & LLINT_INDEXING_IS_ARRAY != 0 else { return nil }
    let structureID = unsafe llintRawPtr(globalObject.raw).load(
        fromByteOffset: LLINT_GLOBAL_OBJECT_ARRAY_STRUCTURES &+ 4 &* Int(shape &>> LLINT_INDEXING_SHAPE_SHIFT), as: UInt32.self)
    guard structureID != 0 else { return nil }
    let structure = swift_llint_structure_base() &+ UInt(structureID)
    guard StructureView(structure).load(StructureFields.indexingModeOffsetUInt8) & LLINT_ALL_WRITABLE_ARRAY_TYPES == indexingType else { return nil }
    let isDouble = shape == LLINT_INDEXING_DOUBLE_SHAPE
    switch shape {
    case LLINT_INDEXING_UNDECIDED_SHAPE: guard count == 0 else { return nil }
    case LLINT_INDEXING_INT32_SHAPE: for i in 0..<count where element(i) < numberTag { return nil }
    case LLINT_INDEXING_DOUBLE_SHAPE:
      for i in 0..<count {
        let v = element(i)
        if v >= numberTag { continue }
        guard v & numberTag != 0 else { return nil }
        let d = asDouble(v, numberTag)
        guard d == d else { return nil }
      }
    case LLINT_INDEXING_CONTIGUOUS_SHAPE: break
    default: return nil
    }
    let requested = length == 0 ? Int(LLINT_BASE_CONTIGUOUS_VECTOR_LEN_EMPTY) : Swift.max(Int(LLINT_BASE_CONTIGUOUS_VECTOR_LEN), length)
    guard let storage = auxiliaryCell(size: UInt(8 &+ 8 &* requested)), let cell = LocalAllocatorView(raw &+ UInt(LLINT_VM_ARRAY_ALLOCATOR)).tryBump() else { return nil }
    let butterfly = storage.initializeContiguousButterfly(count: count, publicLength: length, isDouble: isDouble, numberTag, element: element)
    cell.initializeArray(structure: structure, butterfly: butterfly)
    profile.setArrayAllocationProfileLastArray(UInt64(cell.address))
    if _slowPath(mutatorShouldBeFenced) { swift_llint_storefence() }
    return UInt64(cell.address)
  }
}

extension VMView {
  // constructArray(globalObject, restParameterStructure(), arguments, count): a JSArray with the global object's
  // Contiguous structure during allocation (not ArrayWithContiguous while having a bad time: nil), count elements.
  @inline(always) func makeRestArray(globalObject: GlobalObjectView, count: Int, element: (Int) -> UInt64) -> UInt64? {
    let structureID = unsafe llintRawPtr(globalObject.raw).load(
        fromByteOffset: LLINT_GLOBAL_OBJECT_ARRAY_STRUCTURES &+ 4 &* Int(LLINT_INDEXING_CONTIGUOUS_SHAPE &>> LLINT_INDEXING_SHAPE_SHIFT), as: UInt32.self)
    guard structureID != 0 else { return nil }
    let structure = swift_llint_structure_base() &+ UInt(structureID)
    guard StructureView(structure).load(StructureFields.indexingModeOffsetUInt8) & LLINT_ALL_WRITABLE_ARRAY_TYPES
            == LLINT_INDEXING_IS_ARRAY | LLINT_INDEXING_CONTIGUOUS_SHAPE else { return nil }
    let requested = count == 0 ? Int(LLINT_BASE_CONTIGUOUS_VECTOR_LEN_EMPTY) : Swift.max(Int(LLINT_BASE_CONTIGUOUS_VECTOR_LEN), count)
    guard let storage = auxiliaryCell(size: UInt(8 &+ 8 &* requested)), let cell = LocalAllocatorView(raw &+ UInt(LLINT_VM_ARRAY_ALLOCATOR)).tryBump() else { return nil }
#if LLINT_CREATE_REST_NEG
    let stored = count > 0 ? count &- 1 : 0  // negative control: one element short
#else
    let stored = count
#endif
    let butterfly = storage.initializeContiguousButterfly(count: stored, publicLength: stored, isDouble: false, 0, element: element)
    cell.initializeArray(structure: structure, butterfly: butterfly)
    if _slowPath(mutatorShouldBeFenced) { swift_llint_storefence() }
    return UInt64(cell.address)
  }
}

extension FreshCell {
  // Butterfly::fromBase(base, 0, 0) with an indexing header (publicLength = count, vectorLength = what fits in the
  // cell, as availableContiguousVectorLength computes from the size class), the elements, and the rest of the vector
  // cleared (clearRange: PNaN for Double, the empty value otherwise). Returns the butterfly (base + 8).
  @inline(always) fileprivate func initializeContiguousButterfly(count: Int, publicLength: Int, isDouble: Bool, _ numberTag: UInt64,
                                                                 element: (Int) -> UInt64) -> UInt {
    var w = words()
    let vectorLength = w.count &- 1
    if _slowPath(count > publicLength || publicLength > vectorLength) { Builtin.int_trap() }
#if LLINT_NEW_ARRAY_NEG
    let stored = publicLength > 0 ? publicLength &- 1 : 0  // negative control: one element short
#else
    let stored = publicLength
#endif
    w[0] = UInt64(stored) | UInt64(vectorLength) &<< 32
    for i in 0..<count {
      let v = element(i)
      w[1 &+ i] = isDouble ? (v >= numberTag ? Double(Int32(truncatingIfNeeded: v)).bitPattern : asDouble(v, numberTag).bitPattern) : v
    }
    let hole: UInt64 = isDouble ? LLINT_PNAN_BITS : 0
    if count < vectorLength { for i in count..<vectorLength { w[1 &+ i] = hole } }
    return address &+ 8
  }

  // JSArray(vm, structure, butterfly): header from the structure, the butterfly.
  @inline(always) fileprivate func initializeArray(structure: UInt, butterfly: UInt) {
    let blob = StructureView(structure).load(StructureFields.indexingModeOffset)
    var w = words()
    w[0] = (UInt64(structure) & LLINT_STRUCTURE_ID_MASK) | UInt64(blob) &<< 32
    w[1] = UInt64(butterfly)
  }
}

// MARK: - op_new_reg_exp (RegExpObject::create, SpeculativeJIT::compileNewRegexp)

extension GlobalObjectView {
  // JSGlobalObject::m_regExpStructure (a WriteBarrierStructureID).
  @inline(always) var regExpStructureID: UInt32 {
    load(GlobalObjectFields.regexpStructure)
  }
}

extension VMView {
  // RegExpObject(vm, structure, regExp, areLegacyFeaturesEnabled = true) from regExpObjectSpace's LocalAllocator:
  // header, null butterfly, m_regExpAndFlags = the RegExp (no flags), m_lastIndex = 0. nil: an exhausted interval.
  @inline(always) func makeRegExpObject(globalObject: GlobalObjectView, regExp: UInt64, numberTag: UInt64) -> UInt64? {
    guard let cell = LocalAllocatorView(raw &+ UInt(LLINT_VM_REGEXP_OBJECT_ALLOCATOR)).tryBump() else { return nil }
    cell.initializeRegExpObject(structure: swift_llint_structure_base() &+ UInt(globalObject.regExpStructureID),
                                regExp: regExp, lastIndex: boxInt32(0, numberTag))
    if _slowPath(mutatorShouldBeFenced) { swift_llint_storefence() }
    return UInt64(cell.address)
  }
}

extension FreshCell {
  @inline(always) fileprivate func initializeRegExpObject(structure: UInt, regExp: UInt64, lastIndex: UInt64) {
    let blob = StructureView(structure).load(StructureFields.indexingModeOffset)
    var w = words()
    if _slowPath(w.count < LLINT_REGEXP_OBJECT_SIZE / 8) { Builtin.int_trap() }
    w[0] = (UInt64(structure) & LLINT_STRUCTURE_ID_MASK) | UInt64(blob) &<< 32
    w[1] = 0
    w[LLINT_REGEXP_OBJECT_REGEXP_AND_FLAGS / 8] = regExp
#if LLINT_NEW_REGEXP_NEG
    w[LLINT_REGEXP_OBJECT_LAST_INDEX / 8] = lastIndex &+ 1  // negative control: lastIndex 1
#else
    w[LLINT_REGEXP_OBJECT_LAST_INDEX / 8] = lastIndex
#endif
  }
}

// MARK: - get_length on StringObject and DirectArguments

extension JSCellView {
  // A StringObject's wrapped JSString (JSWrapperObject's internal value; always a string for StringObjectType).
  @inline(always) var stringObjectValue: JSCellView {
    JSCellView(address: load(CellFields.wrapperObjectInternalValue))
  }
}

// MARK: - op_new_array_buffer (slow_path_new_array_buffer, allocateNewArrayBuffer)

extension MetadataEntry {
  @inline(always) fileprivate func setArrayAllocationProfileBits(_ bits: UInt64) {
    unsafe llintMutPtr(raw).storeBytes(of: bits, toByteOffset: LLINT_NEW_ARRAY_PROFILE, as: UInt64.self)
  }
}

extension VMView {
  // A copy-on-write JSArray sharing the constant JSCellButterfly, or nil for C++. The profile's indexing type must be
  // copy-on-write. Its last array must be absent or still exactly that copy-on-write mode: selectIndexingType then
  // runs updateProfile, which keeps the type and raises the vector-length hint to the last array's (capped), done
  // here. Anything else (a last array written to) goes to C++. The global object's structure for that mode
  // (arrayIndexFromIndexingType's copy-on-write slots) and the butterfly's mode must both match (a bad time, or a
  // butterfly C++ would convert, go to C++).
  @inline(always) func makeCopyOnWriteArray(globalObject: GlobalObjectView, profile: MetadataEntry, cellButterfly: JSCellView) -> UInt64? {
    let bits = profile.arrayAllocationProfileBits
    let indexingType = UInt8(truncatingIfNeeded: bits &>> 56)
    var vectorLengthHint = UInt32(UInt8(truncatingIfNeeded: bits &>> 48))
    guard indexingType & LLINT_INDEXING_COPY_ON_WRITE != 0, indexingType & LLINT_INDEXING_IS_ARRAY != 0 else { return nil }
    let last = UInt(bits & 0xffff_ffff_ffff)
    if last != 0 {
      let lastArray = JSCellView(address: last)
      guard lastArray.indexingTypeAndMisc & LLINT_ALL_ARRAY_TYPES == indexingType else { return nil }
      vectorLengthHint = Swift.min(Swift.max(vectorLengthHint, lastArray.butterfly.vectorLength), LLINT_BASE_CONTIGUOUS_VECTOR_LEN_MAX)
    }
    let shape = indexingType & LLINT_INDEXING_SHAPE_MASK
    let slot = Int((shape &- LLINT_INDEXING_UNDECIDED_SHAPE &+ LLINT_INDEXING_SLOW_PUT_ARRAY_STORAGE_SHAPE) &>> LLINT_INDEXING_SHAPE_SHIFT)
    let structureID = unsafe llintRawPtr(globalObject.raw).load(fromByteOffset: LLINT_GLOBAL_OBJECT_ARRAY_STRUCTURES &+ 4 &* slot, as: UInt32.self)
    guard structureID != 0 else { return nil }
    let structure = swift_llint_structure_base() &+ UInt(structureID)
    guard StructureView(structure).load(StructureFields.indexingModeOffsetUInt8) & LLINT_ALL_ARRAY_TYPES == indexingType,
          cellButterfly.indexingTypeAndMisc & LLINT_ALL_ARRAY_TYPES == indexingType,
          let cell = LocalAllocatorView(raw &+ UInt(LLINT_VM_ARRAY_ALLOCATOR)).tryBump() else { return nil }
#if LLINT_NEW_ARRAY_BUFFER_NEG
    cell.initializeArray(structure: structure, butterfly: cellButterfly.raw &+ UInt(LLINT_CELL_BUTTERFLY_DATA_OFFSET) &+ 8)  // negative control: shifted by one element
#else
    cell.initializeArray(structure: structure, butterfly: cellButterfly.raw &+ UInt(LLINT_CELL_BUTTERFLY_DATA_OFFSET))
#endif
    profile.setArrayAllocationProfileBits(UInt64(cell.address) | UInt64(indexingType) &<< 56 | UInt64(vectorLengthHint) &<< 48)
    if _slowPath(mutatorShouldBeFenced) { swift_llint_storefence() }
    return UInt64(cell.address)
  }
}

// MARK: - op_new_func / op_new_func_exp (JSFunction::createWithInvalidatedReallocationWatchpoint)

extension VMView {
  // JSFunction(vm, executable, scope, structure) from functionSpace's LocalAllocator: header, null butterfly,
  // JSCallee::m_scope, m_executableOrRareData = the executable. nil: an exhausted interval.
  @inline(always) func makeFunction(executable: UInt, structure: UInt, scope: UInt64) -> UInt64? {
    guard let cell = LocalAllocatorView(raw &+ UInt(LLINT_VM_FUNCTION_ALLOCATOR)).tryBump() else { return nil }
    cell.initializeFunction(structure: structure, executable: executable, scope: scope)
    if _slowPath(mutatorShouldBeFenced) { swift_llint_storefence() }
    return UInt64(cell.address)
  }
}

extension FreshCell {
  @inline(always) fileprivate func initializeFunction(structure: UInt, executable: UInt, scope: UInt64) {
    let blob = StructureView(structure).load(StructureFields.indexingModeOffset)
    var w = words()
    if _slowPath(w.count < LLINT_JSFUNCTION_SIZE / 8) { Builtin.int_trap() }
    w[0] = (UInt64(structure) & LLINT_STRUCTURE_ID_MASK) | UInt64(blob) &<< 32
    w[1] = 0
    w[LLINT_JSCALLEE_SCOPE / 8] = scope
    w[LLINT_JSFUNCTION_EXECUTABLE_OR_RARE_DATA / 8] = UInt64(executable)
  }
}

// MARK: - Butterfly primitives: out-of-line property storage (Structure::outOfLineCapacity,
// Butterfly::createOrGrowPropertyStorage, JSObject::nukeStructureAndSetButterfly)

extension StructureView {
  // Structure::outOfLineSize(): from m_maxOffset; nil when the offset is kept in the rare data.
  @inline(always) var outOfLineSize: Int? {
    let m = load(StructureFields.maxOffset)
    if m == LLINT_STRUCTURE_USE_RARE_DATA_FLAG { return nil }
    if m == LLINT_STRUCTURE_SHORT_INVALID_OFFSET { return 0 }
    let maxOffset = Int(m)
    return maxOffset < LLINT_FIRST_OUT_OF_LINE_OFFSET ? 0 : maxOffset &- LLINT_FIRST_OUT_OF_LINE_OFFSET &+ 1
  }
}

// Structure::outOfLineCapacity(size): 0, then initialOutOfLineCapacity, then powers of two.
@inline(always) func outOfLineCapacity(forSize size: Int) -> Int {
  if size == 0 { return 0 }
  if size <= Int(LLINT_INITIAL_OUT_OF_LINE_CAPACITY) { return Int(LLINT_INITIAL_OUT_OF_LINE_CAPACITY) }
  return 1 &<< (Int.bitWidth &- (size &- 1).leadingZeroBitCount)
}

extension JSCellView {
  // Grow an object's out-of-line property storage from oldCapacity to newCapacity, for an object without indexed
  // storage (no pre-capacity, no indexing header): a new butterfly from heap.auxiliarySpace, the old slots copied to
  // the same offsets from the butterfly, the new ones zeroed, then published as nukeStructureAndSetButterfly does
  // (nuked structure ID, fence, butterfly, fence when the mutator is fenced). false: no cell (the caller takes the slow
  // path; nothing has changed).
  //
  // An Undecided / Int32 / Double / Contiguous object (not copy-on-write) keeps its indexing header and vector, as
  // Butterfly::createOrGrowPropertyStorage copies them: [slots | header | vectorLength elements]. false also for any
  // other indexed storage (ArrayStorage's pre-capacity and header, a shared copy-on-write butterfly).
  @inline(always) func growOutOfLineStorage(_ vm: VMView, oldCapacity: Int, newCapacity: Int) -> Bool {
    let indexing = indexingTypeAndMisc
    let shape = indexing & LLINT_INDEXING_SHAPE_MASK
    let old = load(CellFields.jsobjectButterflyOffset)
    let butterfly: UInt
    if shape == 0 {
      guard let storage = vm.auxiliaryCell(size: UInt(newCapacity &* 8)) else { return false }
      butterfly = storage.initializePropertyStorage(oldButterfly: old, oldCapacity: oldCapacity, newCapacity: newCapacity)
    } else {
      guard indexing & LLINT_INDEXING_COPY_ON_WRITE == 0,
            shape == LLINT_INDEXING_UNDECIDED_SHAPE || shape == LLINT_INDEXING_INT32_SHAPE
              || shape == LLINT_INDEXING_DOUBLE_SHAPE || shape == LLINT_INDEXING_CONTIGUOUS_SHAPE else { return false }
      let vectorLength = Int(ButterflyView(old).vectorLength)
      guard let storage = vm.auxiliaryCell(size: UInt((newCapacity &+ 1 &+ vectorLength) &* 8)) else { return false }
      butterfly = storage.initializePropertyStorage(oldButterfly: old, oldCapacity: oldCapacity, newCapacity: newCapacity,
                                                    vectorLength: vectorLength)
    }
    if _slowPath(vm.mutatorShouldBeFenced) {
      setStructureID(structureID | LLINT_NUKED_STRUCTURE_ID_BIT)
      swift_llint_storefence()
      store(CellFields.jsobjectButterflyOffset, butterfly)
      swift_llint_storefence()
    } else {
      store(CellFields.jsobjectButterflyOffset, butterfly)
    }
    return true
  }
}

extension FreshCell {
  // Property slot k (out-of-line index) lives at butterfly - 16 - 8k, so with capacity c the butterfly is base + 8c + 8
  // and slot k is word c - 1 - k of the allocation.
  @inline(always) fileprivate func initializePropertyStorage(oldButterfly: UInt, oldCapacity: Int, newCapacity: Int) -> UInt {
    var w = words()
    if _slowPath(newCapacity > w.count || oldCapacity > newCapacity) { Builtin.int_trap() }
    for k in 0..<newCapacity {
#if LLINT_GROW_STORAGE_NEG
      w[newCapacity &- 1 &- k] = 0  // negative control: the old slots not copied
#else
      w[newCapacity &- 1 &- k] = k < oldCapacity
        ? unsafe llintRawPtr(oldButterfly &- 16 &- UInt(k) &* 8).load(as: UInt64.self) : 0
#endif
    }
    return address &+ UInt(newCapacity) &* 8 &+ 8
  }

  // With an indexing header: [newCapacity slots | header | vectorLength elements], the butterfly at the header's end;
  // the old slots, header and elements copied (the header keeps its lengths).
  @inline(always) fileprivate func initializePropertyStorage(oldButterfly: UInt, oldCapacity: Int, newCapacity: Int,
                                                             vectorLength: Int) -> UInt {
    var w = words()
    if _slowPath(newCapacity &+ 1 &+ vectorLength > w.count || oldCapacity > newCapacity) { Builtin.int_trap() }
    for k in 0..<newCapacity {
#if LLINT_GROW_STORAGE_NEG
      w[newCapacity &- 1 &- k] = 0  // negative control: the old slots not copied
#else
      w[newCapacity &- 1 &- k] = k < oldCapacity
        ? unsafe llintRawPtr(oldButterfly &- 16 &- UInt(k) &* 8).load(as: UInt64.self) : 0
#endif
    }
    for i in 0...vectorLength {
      w[newCapacity &+ i] = unsafe llintRawPtr(oldButterfly &- 8 &+ UInt(i) &* 8).load(as: UInt64.self)
    }
    return address &+ UInt(newCapacity &+ 1) &* 8
  }
}

// MARK: - Butterfly primitives: indexed storage (JSObject::ensureLengthSlow, Butterfly::reallocArrayRightIfPossible)

extension JSCellView {
  // ensureLength(length) for an Int32 / Double / Contiguous object whose vector is too short: a new butterfly from
  // heap.auxiliarySpace for optimalContiguousVectorLength(propertyCapacity, nextLength(length)) elements (the size
  // class decides, as availableContiguousVectorLength does), the property slots, indexing header and old elements
  // copied, the new tail cleared (PNaN for Double), the vector length set, a fence, then the butterfly stored. The
  // caller barriers the cell. false: past the size classes or no cell (the precise-allocation realloc stays in the
  // slow path); nothing has changed.
  @inline(always) func ensureIndexedLength(_ vm: VMView, length: Int, isDouble: Bool) -> Bool {
    guard let size = structure.outOfLineSize else { return false }
    let propertyCapacity = outOfLineCapacity(forSize: size)
    let old = butterfly
    let oldVectorLength = Int(old.vectorLength)
    let wanted = Swift.max(Int(LLINT_BASE_CONTIGUOUS_VECTOR_LEN), length &+ length / 2)
    guard let storage = vm.auxiliaryCell(size: UInt((propertyCapacity &+ 1 &+ wanted) &* 8)) else { return false }
    let newButterfly = storage.initializeGrownIndexedStorage(oldButterfly: old.raw, propertyCapacity: propertyCapacity,
                                                             oldVectorLength: oldVectorLength, isDouble: isDouble)
    swift_llint_storefence()
    store(CellFields.jsobjectButterflyOffset, newButterfly)
    return true
  }
}

extension FreshCell {
  // [property slots | indexing header | elements]: the butterfly is base + 8 * (propertyCapacity + 1). The old region
  // up to the old vector end is copied word for word, the rest of the cell's vector cleared, and the header's vector
  // length set to what the cell holds.
  @inline(always) fileprivate func initializeGrownIndexedStorage(oldButterfly: UInt, propertyCapacity: Int, oldVectorLength: Int,
                                                                 isDouble: Bool) -> UInt {
    var w = words()
    let headerWords = propertyCapacity &+ 1
    let newVectorLength = w.count &- headerWords
    if _slowPath(newVectorLength < oldVectorLength) { Builtin.int_trap() }
    let oldBase = oldButterfly &- UInt(headerWords) &* 8
    for i in 0..<(headerWords &+ oldVectorLength) {
      w[i] = unsafe llintRawPtr(oldBase &+ UInt(i) &* 8).load(as: UInt64.self)
    }
#if LLINT_GROW_STORAGE_NEG
    let hole: UInt64 = isDouble ? 0 : LLINT_JSVALUE_UNDEFINED  // negative control: wrong holes
#else
    let hole: UInt64 = isDouble ? LLINT_PNAN_BITS : 0
#endif
    for i in oldVectorLength..<newVectorLength { w[headerWords &+ i] = hole }
    // IndexingHeader: publicLength (unchanged, copied) | vectorLength.
    let header = w[headerWords &- 1]
    w[headerWords &- 1] = (header & 0xffff_ffff) | UInt64(newVectorLength) &<< 32
    return address &+ UInt(headerWords) &* 8
  }
}

// didTransitionFromThisStructure is a no-op for a thin InlineWatchpointSet (data = state << 1 | 1) that is Clear (1:
// fireAll returns, nothing watches it) or already Invalidated (5). A thin IsWatched (3) set must be invalidated and
// the structure marked transitionWatchpointIsLikelyToBeFired, and a fat one has watchpoints to fire: C++. (ML's
// `new Array(n)` arrays: the original ArrayWithUndecided structure's set is Clear.)
@inline(always) func structureTransitionNeedsNoFiring(_ data: UInt) -> Bool {
#if LLINT_TRANSITION_CLEAR_NEG
  return data == UInt(LLINT_INFERRED_VALUE_THIN_INVALIDATED)
#else
  return data == 1 || data == UInt(LLINT_INFERRED_VALUE_THIN_INVALIDATED)
#endif
}

// MARK: - Indexing-shape transitions (Structure::nonPropertyTransition's original-array case, JSCell::setStructure)

extension JSCellView {
  // Change an original array's indexing shape (and drop copy-on-write) to `shape`: the global object's original array
  // structure for the new mode, as nonPropertyTransition returns for an original array structure. The old structure's
  // transition watchpoint must already be invalidated (a thin InlineWatchpointSet in state IsInvalidated), so
  // didTransitionFromThisStructure has nothing to fire or note. Then setStructure's header stores: the StructureID and
  // the indexing bits (type and inline flags agree between original array structures). The caller barriers the cell.
  // false: not an original array structure, a watchpoint that could fire, or a target in another mode.
  @inline(always) func transitionOriginalArray(_ globalObject: GlobalObjectView, toShape shape: UInt8) -> Bool {
    guard let (newID, newMode) = arrayShapeTransitionTarget(globalObject, toShape: shape) else { return false }
    setStructureID(newID)
    swift_llint_set_indexing_bits(raw &+ UInt(LLINT_JSCELL_INDEXING_TYPE_AND_MISC), newMode, LLINT_ALL_ARRAY_TYPES_AND_HISTORY)
    return true
  }

  // The structure an array's indexing-shape change goes to (Structure::nonPropertyTransition), or nil for C++:
  // - an original array structure: the global object's original structure for the new mode, when the old one's
  //   transition watchpoint needs no firing;
  // - any other non-dictionary structure (an Array subclass's: ML's `class Matrix extends Array`): the transition its
  //   StructureTransitionTable already holds in its single slot (nonPropertyTransitionSlow returns an existing
  //   transition without firing anything), recognized by its indexing mode: only the Allocate transition for that
  //   shape changes the shape so, and property additions keep the mode.
  @inline(always) fileprivate func arrayShapeTransitionTarget(_ globalObject: GlobalObjectView, toShape shape: UInt8) -> (UInt32, UInt8)? {
    let oldMode = structure.load(StructureFields.indexingModeOffsetUInt8)
    guard oldMode & LLINT_INDEXING_IS_ARRAY != 0 else { return nil }
    let newMode = (oldMode & ~(LLINT_INDEXING_COPY_ON_WRITE | LLINT_INDEXING_SHAPE_MASK)) | shape
    if globalObject.originalArrayStructureID(forIndexing: oldMode & LLINT_ALL_ARRAY_TYPES) == structureID {
      guard structureTransitionNeedsNoFiring(structure.load(StructureFields.transitionWatchpointSet)) else { return nil }
      let newID = globalObject.originalArrayStructureID(forIndexing: newMode & LLINT_ALL_ARRAY_TYPES)
      guard newID != 0,
            unsafe llintRawPtr(swift_llint_structure_base() &+ UInt(newID)).load(fromByteOffset: LLINT_STRUCTURE_INDEXING_MODE_OFFSET, as: UInt8.self) == newMode
      else { return nil }
      return (newID, newMode)
    }
#if LLINT_NO_TABLE_TRANSITIONS
    return nil
#else
    guard !structure.isDictionary else { return nil }
    let slot = structure.load(StructureFields.transitionTable)
    guard slot & 1 != 0, slot > 1 else { return nil }
    let candidate = slot & ~1
    guard StructureView(candidate).load(StructureFields.indexingModeOffsetUInt8) == newMode else { return nil }
    let base = swift_llint_structure_base()
    guard candidate > base else { return nil }
    return (UInt32(truncatingIfNeeded: candidate &- base), newMode)
#endif
  }

  // convertUndecidedTo{Int32,Double,Contiguous}'s clearing: every vector slot a hole (PNaN for Double, else empty).
  @inline(always) func clearIndexedVector(double: Bool) {
    let b = butterfly
    let n = Int(b.vectorLength)
    var v = unsafe _overrideLifetime(MutableSpan(_unsafeStart: llintU64Ptr(b.raw), count: n), copying: ())
#if LLINT_SHAPE_TRANSITION_NEG
    let hole: UInt64 = LLINT_JSVALUE_UNDEFINED  // negative control
#else
    let hole: UInt64 = double ? LLINT_PNAN_BITS : 0
#endif
    for i in 0..<n { v[i] = hole }
  }
}

// MARK: - Butterfly primitives: copy-on-write -> writable (JSObject::convertFromCopyOnWrite)

extension JSCellView {
  // A copy of the shared JSCellButterfly's header and elements into a butterfly of its own (no property storage, as
  // convertFromCopyOnWrite allocates: vector space for optimalContiguousVectorLength(0, nextLength(vectorLength)), the
  // header copied as is, so the vector length stays), a fence, the butterfly published as nukeStructureAndSetButterfly
  // does, then the transition to the writable original array structure (transitionOriginalArray). The caller barriers.
  // false: out-of-line properties, no cell, or a transition Swift does not take; nothing has changed.
  @inline(always) func convertFromCopyOnWrite(_ vm: VMView, _ globalObject: GlobalObjectView) -> Bool {
    guard let size = structure.outOfLineSize, size == 0 else { return false }
    let shape = indexingTypeAndMisc & LLINT_INDEXING_SHAPE_MASK
    let old = butterfly
    let vectorLength = Int(old.vectorLength)
    let wanted = Swift.max(Int(LLINT_BASE_CONTIGUOUS_VECTOR_LEN), vectorLength &+ vectorLength / 2)
    guard let storage = vm.auxiliaryCell(size: UInt((1 &+ wanted) &* 8)) else { return false }
    let fresh = storage.initializeCopiedIndexedStorage(oldButterfly: old.raw, vectorLength: vectorLength)
    swift_llint_storefence()
    let oldID = structureID
    setStructureID(oldID | LLINT_NUKED_STRUCTURE_ID_BIT)
    swift_llint_storefence()
    store(CellFields.jsobjectButterflyOffset, fresh)
    swift_llint_storefence()
    setStructureID(oldID)
    guard transitionOriginalArray(globalObject, toShape: shape) else {
      // Unreachable in practice (the caller checked the transition first); keep the object consistent.
      Builtin.int_trap()
    }
    return true
  }

  // transitionOriginalArray's checks without the transition: may this original array change shape in Swift?
  @inline(always) func canTransitionOriginalArray(_ globalObject: GlobalObjectView, toShape shape: UInt8) -> Bool {
    arrayShapeTransitionTarget(globalObject, toShape: shape) != nil
  }
}

extension FreshCell {
  // [indexing header | elements]: the butterfly is base + 8; the header and vectorLength elements copied, the rest zero.
  @inline(always) fileprivate func initializeCopiedIndexedStorage(oldButterfly: UInt, vectorLength: Int) -> UInt {
    var w = words()
    if _slowPath(1 &+ vectorLength > w.count) { Builtin.int_trap() }
    for i in 0..<(1 &+ vectorLength) {
#if LLINT_COW_NEG
      w[i] = i == 0 ? unsafe llintRawPtr(oldButterfly &- 8).load(as: UInt64.self) : 0  // negative control: elements dropped
#else
      w[i] = unsafe llintRawPtr(oldButterfly &- 8 &+ UInt(i) &* 8).load(as: UInt64.self)
#endif
    }
    for i in (1 &+ vectorLength)..<w.count { w[i] = 0 }
    return address &+ 8
  }
}

// MARK: - Property lookup (PropertyTable::findImpl, JSObject::getOwnNonIndexPropertySlot, getPropertySlot's walk)

enum PropertyFind { case found(Int32), absent, unknown }

extension StructureView {
  // PropertyTable::findImpl for an atom uid with its hash: the property's offset, absent, or unknown when the structure
  // has no materialized table (C++ builds it from the transition chain). Open addressing over an index vector of
  // uint8 (compact) or uint32 entry indices (0: empty); entries follow the vector, indexSize / 2 + 1 of them: compact ones
  // one word (key in the low 48 bits, offset << 8 | attributes above), others key, int32 offset, attributes.
  @inline(always) func findProperty(_ uid: UInt, hash: UInt32) -> PropertyFind {
    let table = load(StructureFields.propertyTable)
    guard table != 0 else { return .unknown }
    let t = unsafe llintRawPtr(table)
    guard unsafe t.load(fromByteOffset: LLINT_PROPERTY_TABLE_KEY_COUNT, as: UInt32.self) != 0 else { return .absent }
    let indexSize = Int(unsafe t.load(fromByteOffset: LLINT_PROPERTY_TABLE_INDEX_SIZE, as: UInt32.self))
    let mask = unsafe t.load(fromByteOffset: LLINT_PROPERTY_TABLE_INDEX_MASK, as: UInt32.self)
    let vector = unsafe t.load(fromByteOffset: LLINT_PROPERTY_TABLE_INDEX_VECTOR, as: UInt.self)
    // tableCapacity() entries plus the deleted-entry slot (index capacity + 1, key PROPERTY_MAP_DELETED_ENTRY_KEY)
    // that deleted index slots point at.
    let capacity = indexSize / 2 &+ 1
    var index = Int(hash & mask)
    var probe = 0
    if vector & 1 != 0 {
      let v = vector & ~1
      let indices = unsafe _overrideLifetime(Span(_unsafeStart: llintRawPtr(v).assumingMemoryBound(to: UInt8.self), count: indexSize), copying: ())
      let entries = unsafe _overrideLifetime(Span(_unsafeStart: llintRawPtr(v &+ UInt(indexSize)).assumingMemoryBound(to: UInt64.self), count: capacity), copying: ())
      while probe < indexSize {
        let e = Int(indices[index])
        if e == 0 { return .absent }
        let entry = entries[e &- 1]
        if entry & 0xffff_ffff_ffff == UInt64(uid) { return .found(Int32(truncatingIfNeeded: (entry &>> 56) & 0xff)) }
        probe &+= 1
        index = (index &+ probe) & Int(mask)
      }
      return .unknown
    }
    let indices = unsafe _overrideLifetime(Span(_unsafeStart: llintRawPtr(vector).assumingMemoryBound(to: UInt32.self), count: indexSize), copying: ())
    let entries = unsafe _overrideLifetime(Span(_unsafeStart: llintRawPtr(vector &+ UInt(indexSize) &* 4).assumingMemoryBound(to: UInt64.self), count: capacity &* 2), copying: ())
    while probe < indexSize {
      let e = Int(indices[index])
      if e == 0 { return .absent }
      if entries[(e &- 1) &* 2] == UInt64(uid) { return .found(Int32(truncatingIfNeeded: entries[(e &- 1) &* 2 &+ 1])) }
      probe &+= 1
      index = (index &+ probe) & Int(mask)
    }
    return .unknown
  }

  @inline(always) var isDictionary: Bool { bitField & 3 != 0 }
  @inline(always) var isUncacheableDictionary: Bool { bitField & 3 == LLINT_STRUCTURE_UNCACHED_DICTIONARY_KIND }
}

extension JSCellView {
  // base.uid for an atom uid that is not an index, by property-table lookups up the prototype chain: the data
  // property's value, undefined when no object on the chain has it, nil for anything else (an object that overrides
  // getOwnPropertySlot or getPrototype, a static property table that might hold it, a structure without a table, a
  // poly-proto structure, an accessor or custom value, a chain longer than 16).
  @inline(always) func lookUpDataProperty(_ uid: UInt, notCellMask: UInt64) -> UInt64? {
    lookUpDataPropertyDetail(uid, notCellMask: notCellMask)?.value
  }

  // lookUpDataProperty with where the value came from: its offset and whether the holder is this object (`found`
  // false: no object on the chain has it, value undefined).
  @inline(always) func lookUpDataPropertyDetail(_ uid: UInt, notCellMask: UInt64)
    -> (value: UInt64, found: Bool, own: Bool, offset: Int32)? {
    // An atom, not a SymbolImpl (whose table hash is hashForSymbol): the string kinds are exclusive.
    guard StringImplView(uid).load(StringImplFields.flagsOffset) & LLINT_STRING_IMPL_FLAG_IS_ATOM != 0 else { return nil }
    let hash = StringImplView(uid).load(StringImplFields.hashAndFlags) &>> LLINT_STRING_IMPL_FLAG_COUNT
    var object = self
    for depth in 0..<16 {
      guard object.jsType >= LLINT_JSTYPE_OBJECT,
            object.typeFlags & (LLINT_TYPE_FLAG_OVERRIDES_GET_OWN_PROPERTY_SLOT | LLINT_TYPE_FLAG_OVERRIDES_GET_PROTOTYPE) == 0
      else { return nil }
      let s = object.structure
      switch s.findProperty(uid, hash: hash) {
      case .found(let offset):
        let v = object.property(offset)
        guard v != 0 else { return nil }
        if v & notCellMask == 0 {
          let t = JSCellView(v, notCellMask).jsType
          if t == LLINT_JSTYPE_GETTER_SETTER || t == LLINT_JSTYPE_CUSTOM_GETTER_SETTER { return nil }
        }
#if LLINT_LOOKUP_NEG
        return (LLINT_JSVALUE_UNDEFINED, true, depth == 0, offset)  // negative control: every hit reads undefined
#else
        return (v, true, depth == 0, offset)
#endif
      case .unknown:
        return nil
      case .absent:
        guard object.typeFlags & LLINT_TYPE_FLAG_HAS_STATIC_PROPERTY_TABLE == 0 else { return nil }
        let proto = s.prototype
        if proto == LLINT_JSVALUE_NULL { return (LLINT_JSVALUE_UNDEFINED, false, false, 0) }
        guard proto != 0, proto & notCellMask == 0 else { return nil }
        object = JSCellView(proto, notCellMask)
      }
    }
    return nil
  }

  // A resolved atom string key that is not an array index candidate (its first character is not a digit).
  @inline(always) var isNonIndexKey: Bool {
    guard let c = fastStringChar(at: 0) else { return false }
    return c < 0x30 || c > 0x39
  }
}

// MARK: - Special own properties put by hand in C++ (RegExpObject::put lastIndex, JSArray::put length / setLength)

extension JSCellView {
  // RegExpObject::lastIndexIsWritable / getLastIndex / setLastIndex (the caller barriers a cell value).
  @inline(always) var regExpLastIndexIsWritable: Bool {
    load(CellFields.regexpObjectRegexpAndFlags) & UInt(LLINT_REGEXP_LAST_INDEX_NOT_WRITABLE) == 0
  }
  @inline(always) var regExpLastIndex: UInt64 {
    load(CellFields.regexpObjectLastIndex)
  }
  @inline(always) func setRegExpLastIndex(_ v: UInt64) {
    store(CellFields.regexpObjectLastIndex, v)
  }

  // JSArray::setLength for an Undecided / Int32 / Double / Contiguous array (not copy-on-write; length is writable
  // without ArrayStorage): unchanged; longer within the vector (the slots past publicLength are holes already) or past
  // it (ensureIndexedLength); shorter by clearing the cut slots (PNaN for Double, else empty) unless C++ would
  // reallocate instead (more than max(newLength, 64) cut). false: not taken, nothing changed.
  @inline(always) func setArrayLength(_ vm: VMView, _ newLength: Int) -> Bool {
    let indexing = indexingTypeAndMisc
    let shape = indexing & LLINT_INDEXING_SHAPE_MASK
    guard indexing & LLINT_INDEXING_COPY_ON_WRITE == 0,
          shape == LLINT_INDEXING_UNDECIDED_SHAPE || shape == LLINT_INDEXING_INT32_SHAPE
            || shape == LLINT_INDEXING_DOUBLE_SHAPE || shape == LLINT_INDEXING_CONTIGUOUS_SHAPE,
          newLength < 100_000 else { return false }
    let b = butterfly
    let length = Int(b.publicLength)
    if newLength == length { return true }
    let isDouble = shape == LLINT_INDEXING_DOUBLE_SHAPE
    if newLength > length {
      if newLength > Int(b.vectorLength) {
        guard ensureIndexedLength(vm, length: newLength, isDouble: isDouble) else { return false }
      }
      butterfly.setPublicLength(UInt32(newLength))
      return true
    }
    let cut = length &- newLength
    guard !(cut > newLength && cut > 64) else { return false }
#if LLINT_ARRAY_LENGTH_NEG
    let hole: UInt64 = LLINT_JSVALUE_UNDEFINED  // negative control
#else
    let hole: UInt64 = isDouble ? LLINT_PNAN_BITS : 0
#endif
    var v = unsafe _overrideLifetime(MutableSpan(_unsafeStart: llintU64Ptr(b.raw), count: length), copying: ())
    for i in newLength..<length { v[i] = hole }
    b.setPublicLength(UInt32(newLength))
    return true
  }
}


// MARK: - iterator_open fast array

extension MetadataEntry {
  // iterator_open: IterationModeMetadata::seenModes (IterationMode bits: Generic 1, FastArray 2, ...).
  @inline(always) var iteratorOpenSeenModes: UInt16 { u16(LLINT_ITERATOR_OPEN_SEEN_MODES) }
}

extension GlobalObjectView {
  // arrayProtoValuesFunctionConcurrently: the LazyProperty's JSFunction, nil while it is lazy or initializing.
  @inline(always) var arrayProtoValuesFunction: UInt? {
    let p = load(GlobalObjectFields.arrayProtoValues)
    return p & 3 == 0 && p != 0 ? p : nil
  }
}

// MARK: - to_string of small integers

extension VMView {
  // NumericStrings::addJSString(vm, i) for 0 <= i < 1024 when that entry's JSString exists (C++ creates it on first
  // use; a collection clears it, so a non-null entry is live): vm.numericStrings.m_smallIntCache[i].jsString.
  @inline(always) func smallIntString(_ i: Int32) -> UInt64? {
    guard i >= 0, UInt32(i) < LLINT_SMALL_INT_STRING_COUNT else { return nil }
    let words = LLINT_SMALL_INT_STRING_ENTRY_SIZE / 8
    let entries = unsafe _overrideLifetime(
      Span(_unsafeStart: llintRawPtr(raw &+ UInt(bitPattern: LLINT_VM_SMALL_INT_STRINGS)).assumingMemoryBound(to: UInt64.self),
           count: Int(LLINT_SMALL_INT_STRING_COUNT) &* words), copying: ())
    let js = entries[Int(i) &* words &+ LLINT_SMALL_INT_STRING_JSSTRING / 8]
    return js != 0 ? js : nil
  }
}

extension VMView {
  // vm.smallStrings.sentinelString(): enumerator_next's end of enumeration.
  @inline(always) var sentinelString: UInt64 {
    load(VMFields.sentinelString)
  }
}

// MARK: - op_create_cloned_arguments (ClonedArguments::createWithMachineFrame, ArgumentsMode::Cloned)

extension GlobalObjectView {
  // JSGlobalObject::m_clonedArgumentsStructure (a WriteBarrierStructureID).
  @inline(always) var clonedArgumentsStructureID: UInt32 {
    load(GlobalObjectFields.clonedArgumentsStructure)
  }
}

extension VMView {
  // ClonedArguments::createEmpty + putDirectIndex for each argument: a cell from clonedArgumentsSpace, a butterfly with
  // the structure's property storage (length, out-of-line slot 0, = jsNumber(count)), an indexing header (public and
  // vector length = count) and the arguments, m_callee = the callee. Only for a Contiguous structure that cannot have
  // indexed accessors (having a bad time switches it to SlowPutArrayStorage). nil: C++.
  @inline(always) func makeClonedArguments(globalObject: GlobalObjectView, callee: UInt64, count: Int, numberTag: UInt64,
                                           element: (Int) -> UInt64) -> UInt64? {
    let sid = globalObject.clonedArgumentsStructureID
    guard sid != 0 else { return nil }
    let structure = swift_llint_structure_base() &+ UInt(sid)
    let mode = StructureView(structure).load(StructureFields.indexingModeOffsetUInt8)
    guard mode & LLINT_INDEXING_SHAPE_MASK == LLINT_INDEXING_CONTIGUOUS_SHAPE, mode & LLINT_INDEXING_COPY_ON_WRITE == 0,
          mode & LLINT_MAY_HAVE_INDEXED_ACCESSORS == 0,
          let size = StructureView(structure).outOfLineSize, size == 1 else { return nil }
    let capacity = outOfLineCapacity(forSize: size)
    guard let storage = auxiliaryCell(size: UInt((capacity &+ 1 &+ count) &* 8)),
          let cell = LocalAllocatorView(raw &+ UInt(LLINT_VM_CLONED_ARGUMENTS_ALLOCATOR)).tryBump() else { return nil }
#if LLINT_CLONED_ARGUMENTS_NEG
    let lengthValue = numberTag | UInt64(count &+ 1)  // negative control
#else
    let lengthValue = numberTag | UInt64(count)
#endif
    let butterfly = storage.initializeClonedArgumentsButterfly(capacity: capacity, count: count, lengthValue: lengthValue, element: element)
    cell.initializeClonedArguments(structure: structure, butterfly: butterfly, callee: callee)
    if _slowPath(mutatorShouldBeFenced) { swift_llint_storefence() }
    return UInt64(cell.address)
  }
}

extension FreshCell {
  @inline(always) fileprivate func initializeClonedArgumentsButterfly(capacity: Int, count: Int, lengthValue: UInt64,
                                                                      element: (Int) -> UInt64) -> UInt {
    var w = words()
    if _slowPath(capacity &+ 1 &+ count > w.count || capacity < 1) { Builtin.int_trap() }
    for k in 0..<capacity { w[capacity &- 1 &- k] = k == 0 ? lengthValue : 0 }
    w[capacity] = UInt64(count) | UInt64(count) &<< 32
    for i in 0..<count { w[capacity &+ 1 &+ i] = element(i) }
    return address &+ UInt(capacity &+ 1) &* 8
  }
  @inline(always) fileprivate func initializeClonedArguments(structure: UInt, butterfly: UInt, callee: UInt64) {
    let blob = StructureView(structure).load(StructureFields.indexingModeOffset)
    var w = words()
    if _slowPath(w.count < LLINT_CLONED_ARGUMENTS_SIZE / 8) { Builtin.int_trap() }
    for i in 0..<(LLINT_CLONED_ARGUMENTS_SIZE / 8) { w[i] = 0 }
    w[0] = (UInt64(structure) & LLINT_STRUCTURE_ID_MASK) | UInt64(blob) &<< 32
    w[1] = UInt64(butterfly)
    w[LLINT_CLONED_ARGUMENTS_CALLEE / 8] = callee
  }
}

#if LLINT_SHADOW_CHECK
// The shadow check's arith profile word (debug only): read and restore the 16 profile bits at `address`, an
// UnlinkedCodeBlock's arith profile slot.
@inline(always) func shadowCheckProfileBits(_ address: UInt) -> UInt16 { MetadataEntry(address).u16() }
@inline(always) func setShadowCheckProfileBits(_ address: UInt, _ bits: UInt16) { MetadataEntry(address).setU16(0, bits) }
#endif

// MARK: - get_by_val with an index-like string key

extension JSCellView {
  // A resolved 8-bit JSString that is a canonical array index within Int32 (parseIndex: "0", or no leading zero, all
  // digits): the index; nil otherwise (a rope, 16-bit, too long, not an index).
  @inline(always) var stringIndexKey: Int32? {
    guard jsType == LLINT_JSTYPE_STRING else { return nil }
    let impl = load(CellFields.jsstringFiberOffset)
    guard impl & UInt(LLINT_JSSTRING_IS_ROPE_MASK) == 0,
          (StringImplView(impl).load(StringImplFields.flagsOffset)) & LLINT_STRING_IMPL_FLAG_8BIT != 0 else { return nil }
    let length = Int(StringImplView(impl).load(StringImplFields.lengthOffset))
    guard length >= 1, length <= 10 else { return nil }
    let chars = unsafe _overrideLifetime(Span(_unsafeStart: llintRawPtr(StringImplView(impl).load(StringImplFields.dataOffset)).assumingMemoryBound(to: UInt8.self), count: length), copying: ())
    if chars[0] == 0x30 { return length == 1 ? 0 : nil }
    var v: Int64 = 0
    for i in 0..<length {
      let d = Int64(chars[i]) &- 0x30
      guard d >= 0, d <= 9 else { return nil }
      v = v &* 10 &+ d
    }
    return v <= Int64(Int32.max) ? Int32(v) : nil
  }
}
