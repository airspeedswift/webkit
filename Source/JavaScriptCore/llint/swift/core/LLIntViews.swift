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
//
// Trust model (the same in ipint/IPIntViews.swift). What is trusted is what Swift code outside this file cannot make
// up without writing `unsafe`:
// - a view type (CallFrame, MetadataTable, BytecodePtr, CodeBlockView, JSCellView, ...): its inits are fileprivate or
//   @unsafe, and its stored properties are private, fileprivate or fileprivate(set), so no initializer written in an
//   extension elsewhere in the module can assign them, so one exists only because a view file built it from a checked
//   or typed source, or a caller wrote `unsafe` (outside the view files, an extension of a view type may not declare
//   an init, a type may not conform to RawBackedView, and no Builtin but arithmetic, vector and register reads is
//   used: Builtin.reinterpretCast / bitcast would make a view from an integer without `unsafe`, and zeroInitializer
//   only for a declared Builtin value type). A stored pointer (CallFrame.raw, an entry pointer) is fileprivate
//   outright, not only its setter, so no pointer leaves the view files to ride on an `unsafe` written for an @unsafe
//   call;
// - an entry point's parameters (@_silgen_name, the handler typealiases): the asm, C++ or a `become` sets those
//   registers, and the dispatch tables hold only entries this module generates;
// - a machine register read here (sp, fp, lr, x19): only @unsafe functions write them (LLIntRegs.set*);
// - a word in an object's field (a butterfly, a structure, a CodeBlock's sizes, a VM's frames): C++ wrote it, or a
//   function here that is @unsafe (RawBackedView.store, setStructureID, ButterflyView.setPublicLength,
//   VMView.setTopCallFrame, the MetadataEntry setters, ...). A function here that stores its caller's value says which
//   kind of slot it writes: @unsafe if anything reads the slot as an address, a bound, a code pointer or a structure
//   (including a profile's structure ID, which C++ decodes, and the cached offset and structures of put_by_id),
//   @safe if the slot holds a plain value (a JSValue, a counter, profile bits). Without that, a safe write and a
//   trusted read of the same slot would turn an integer into a pointer with no `unsafe` anywhere. A fileprivate store
//   helper (MetadataEntry.setU32) does not hide a write: a function passing its caller's value to one says the same.
//   A JSValue slot (a property, a lexical variable, an internal field, which a JSWrapperObject's value is) is not such
//   a field: the safe setProperty / setLexicalVar / setInternalField store any JSValue there, so a read that makes a
//   cell of one is @unsafe (stringObjectValue) like JSCellView(cell:). Every JSCellView(address:) of a word read from
//   memory states which kind of field the word is in (@safe naming a C++-only field, or @unsafe).
// Not trusted: a word in a writable frame slot. FrameSpan.write stores any value at any index in
// [cfr - locals, cfr - 4) union [cfr + 5, cfr + 5 + parameters), excluding the callee-save slots [-4, 0) and frame
// header [0, 5) (caller FP, return PC, CodeBlock, callee, argument count). So any read that makes a view of a writable
// frame slot is @unsafe (FrameSpan.bytecodeCellOperand), and so are the writes of the header that the asm and C++
// trust (writeFrameRecord, CalleeFrameView.setCodeBlock / setCallee / setArgCountIncludingThis, headerSlots,
// calleeSaveSlots). Reads strictly of the excluded [-4, 5) header and callee-save slots (CallFrame.codeBlockView,
// calleeCell, callerFPTail, returnPCTail, loadSavedRegisters, argumentValue, VMView.fromFrame) are @safe because
// FrameSpan.write traps on [-4, 5) and only @unsafe setters, prologues, or typed storeCalleeSaves write them.
// Not trusted: a plain integer, whatever register it came from. The handler's NotCellMask argument (x28) is a typed
// register parameter (NotCellMask, fileprivate init and fileprivate(set) raw), so helpers that only forward it are no
// longer rule-4 @unsafe. A JSValue itself is a plain integer: JSCellView(cell:) and JSCellView(_:_:) check the tag
// against the mask, which tells a cell from an immediate but not a live cell from any integer below 2^49, so both stay
// @unsafe (and so do spreadCell, lookUpDataProperty and LLIntFrameOps.virtualLookup). The same holds for a
// frame, stack or code address passed as an integer (CallFrame(atAddress:), the llintAs* code-pointer casts,
// LLIntFrameOps' frame builders).
// A function here is @safe only where it checks what it is given, where the value it stores is a plain value, or where
// its parameter is an index or offset into a structure it owns that validated bytecode or metadata supplies; the
// comment above each says which. Bounds-checked index contracts:
// - MetadataTable.entry (opcodeID < NUMBER_OF_BYTECODE_WITH_METADATA, size > 0, align power of two <= 8, and alignedStart + (id + 1) * size <= offset[opcodeID + 1] across both 16-bit and 32-bit offset tables);
// - MetadataTable.profileValue (1 <= index <= unlinkedMetadata->m_numValueProfiles);
// - UnlinkedCodeBlockView.orBinaryProfile / orUnaryProfile (FixedVector storage non-null and unsigned index < m_size);
// - FrameSpan.read / write (read checks [cfr - locals, cfr + 5 + parameters); write also excludes the callee-save and header slots [-4, 5); calleeFrame(argv:) checks 6 <= argv <= locals);
// - lexicalVar / setLexicalVar (checks symbolTable()->scopeSize()), internalField / setInternalField (checks the cell's allocation size), and directArgument / setDirectArgument (checks max(m_length, m_minCapacity)).
// Remaining uncounted contracts (a wild index or wrong receiver reaches outside the intended slot without `unsafe`):
// the BytecodeStream reads and window (a pc plus an operand offset; bounds-checked under -D LLINT_FULL_SPAN_CHECKS),
// structureChainMatches (a StructureID from metadata), property / setProperty (a cached offset from metadata),
// receiver-type contracts on JSCellView slot accessors (called on another kind of cell, a small index reads/writes its
// C++ fields, a JSFunction's executable for one), storeCallSiteIndex, and logShadowChicken's pc.
// C calls are outside what -strict-memory-safety checks: an integer handed to C++ as a pointer (llintCPointer, a
// view's cPtr; the imported SwiftLLIntCPtr init is refused outside the view files, so each is named at one of them)
// is dereferenced there unchecked, and so is a uintptr_t argument.
// scripts/check-unsafe-boundary.py (run by compile-llint.sh) enforces the marks.
import Builtin

@inlinable @inline(always) internal func llintRawPtr(_ address: UInt) -> UnsafeRawPointer {
  UnsafeRawPointer(Builtin.inttoptr_Word(address._builtinWordValue))
}

@inlinable @inline(always) internal func llintMutPtr(_ address: UInt) -> UnsafeMutableRawPointer {
  UnsafeMutableRawPointer(Builtin.inttoptr_Word(address._builtinWordValue))
}

@inlinable @inline(always) internal func llintU64Ptr(_ address: UInt) -> UnsafeMutablePointer<UInt64> {
  unsafe llintMutPtr(address).assumingMemoryBound(to: UInt64.self)
}

@inlinable @inline(always) internal func llintLoad<T>(_ address: UInt, offset: Int = 0, as: T.Type = T.self) -> T {
  unsafe llintRawPtr(address).load(fromByteOffset: offset, as: T.self)
}

@inlinable @inline(always) internal func llintStore<T>(_ address: UInt, offset: Int = 0, _ value: T) {
  unsafe llintMutPtr(address).storeBytes(of: value, toByteOffset: offset, as: T.self)
}

@_lifetime(immortal)
@inlinable @inline(always) internal func llintSpan<T>(_ address: UInt, count: Int, of: T.Type = T.self) -> Span<T> {
  unsafe _overrideLifetime(Span(_unsafeStart: UnsafePointer<T>(Builtin.inttoptr_Word(address._builtinWordValue)), count: count), copying: ())
}

@_lifetime(immortal)
@inlinable @inline(always) internal func llintMutableSpan<T>(_ address: UInt, count: Int, of: T.Type = T.self) -> MutableSpan<T> {
  unsafe _overrideLifetime(MutableSpan(_unsafeStart: UnsafeMutablePointer<T>(Builtin.inttoptr_Word(address._builtinWordValue)), count: count), copying: ())
}

// MARK: - Handler & Trampoline Function Signatures

@safe
public struct LLIntBounds {
  @usableFromInline internal let locals: UInt
  @usableFromInline internal let frameCount: UInt
#if LLINT_FULL_SPAN_CHECKS
  @usableFromInline internal let bcSize: UInt
#endif

  // The frame's bounds from its CodeBlock's own sizes.
  @inline(always)
  public init(_ cb: CodeBlockView, _ ucb: UnlinkedCodeBlockView) {
    self.init(cb, ucb, loc: cb.numCalleeLocals, params: cb.numParameters)
  }

  // The same with the caller's local and parameter counts in place of the CodeBlock's (a prologue that has them in
  // registers already): FrameSpan.read / write check against these, so the init is @unsafe.
  @unsafe @inline(always)
  public init(_ cb: CodeBlockView, _ ucb: UnlinkedCodeBlockView, locals locIn: UInt?, numParameters paramsIn: UInt?) {
    self.init(cb, ucb, loc: locIn ?? cb.numCalleeLocals, params: paramsIn ?? cb.numParameters)
  }

    @inlinable @inline(always) internal init(_ cb: CodeBlockView, _ ucb: UnlinkedCodeBlockView, loc: UInt, params: UInt) {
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

// Typed register parameter for JSValue's NotCellMask (x28, 0xfffe_0000_0000_0002).
// fileprivate init and fileprivate(set) stored property prevent cross-file extension forging.
@safe
public struct NotCellMask {
  public let raw: UInt64
  @inlinable @inline(always) internal init(_ raw: UInt64) { self.raw = raw }
  @inline(always) public static var constant: NotCellMask { NotCellMask(LLINT_JSVALUE_NUMBER_TAG &+ 2) }
  @inline(always) public static func & (lhs: UInt64, rhs: NotCellMask) -> UInt64 { lhs & rhs.raw }
}

public typealias Handler = @convention(preserve: "x19-x24,d8-d15") @convention(thin) (
  MetadataTable, BytecodePtr, UInt64, NotCellMask,
  UInt, CallFrame, DispatchTable, CodeBlockView, UnlinkedCodeBlockView, LLIntBounds
) -> Void

public typealias JITLoopEntry = @convention(preserve: "x19-x24,d8-d15") @convention(thin) (
  MetadataTable, BytecodePtr, UInt64, NotCellMask
) -> Void

public typealias AsmStateEntry = @convention(preserve: "x19-x24,d8-d15") @convention(thin) (
  MetadataTable?, BytecodePtr?, UInt64, UInt64,
  UInt, UInt, UInt, UInt, UInt
) -> Void

public typealias PrologueJITEntry = @convention(preserve: "x19-x24,d8-d15") @convention(thin) (
  MetadataTable?, BytecodePtr?, UInt64, UInt64
) -> Void

public typealias TrampolineTarget = @convention(preserve: "x19-x24,d8-d15") @convention(thin) (
  MetadataTable?, BytecodePtr?, UInt64, UInt64,
  UInt, UInt
) -> Void

public typealias TailCallTarget = @convention(preserve: "x19-x24,d8-d15") @convention(thin) (
  MetadataTable?, BytecodePtr?, UInt64, UInt64,
  UInt, UInt, UInt, UInt, UInt, UInt
) -> Void

public typealias RetentryFn = @convention(preserve: "x19-x24,d8-d15") @convention(thin) (
  MetadataTable, BytecodePtr, UInt64, NotCellMask,
  UInt
) -> Void

public typealias ResumeFn = @convention(preserve: "x19-x24,d8-d15") @convention(thin) (
  MetadataTable?, BytecodePtr?, UInt64, UInt64,
  UInt
) -> Void

public typealias SavedRegs = (
  MetadataTable?, BytecodePtr?, UInt64, UInt64
)

public typealias SlowPath = @convention(c) (SwiftLLIntCPtr, SwiftLLIntCPtr) -> SwiftLLIntSlowPathReturn
public typealias ModePath = @convention(c) (SwiftLLIntCPtr, SwiftLLIntCPtr) -> SwiftLLIntModeReturn
public typealias VarargsSlowPath = @convention(c) (SwiftLLIntCPtr, SwiftLLIntCPtr) -> SwiftLLIntPair

// MARK: - Symbols defined outside Swift

// A body-less @_silgen_name declaration binds a symbol to whatever Swift signature it is given, and strict memory
// safety does not check either: `@_silgen_name("memcpy") func f(_ d: UInt, _ s: UInt, _ n: Int) -> UInt` would be
// callable with plain integers and no `unsafe`. So the declarations the LLInt needs are here, each the signature of
// the stub or shim it names, and scripts/check-unsafe-boundary.py refuses one in any other file (rule 7a). They are
// entered only by `become` with a handler's own register arguments (the trust model above; a handler that forges
// them is a residual the guard does not see).

// The return stub (interpreter/RetStub.swift, its own object): returns its fifth argument, i.e. a bare `ret`
// with x0 = value and x25..x28 = the four LLInt/Baseline callee-saved registers before it.
@_silgen_name("swift_llint_ret_stub")
@convention(preserve: "x19-x24,d8-d15")
public func llintRetStub(_ x25: MetadataTable?, _ x26: BytecodePtr?, _ x27: UInt64, _ x28: UInt64, _ value: UInt)

#if LLINT_COUNT
// The counting build's hand-back shims (SwiftLLIntShims.s); otherwise llintAsm / llintAsmWide16 / llintAsmWide32 are
// Swift (interpreter/ArithmeticAndBranches.swift, interpreter/OperandWidths.swift).
@_silgen_name("swift_llint_handback")
@convention(preserve: "x19-x24,d8-d15")
public func llintAsm(_ md: MetadataTable, _ pb: BytecodePtr, _ numberTag: UInt64, _ notCellMask: NotCellMask,
    _ pc: UInt, _ cfr: CallFrame, _ table: DispatchTable, _ x23: CodeBlockView, _ x24: UnlinkedCodeBlockView)
@_silgen_name("swift_llint_handback_wide16")
@convention(preserve: "x19-x24,d8-d15")
public func llintAsmWide16(_ md: MetadataTable, _ pb: BytecodePtr, _ numberTag: UInt64, _ notCellMask: NotCellMask,
    _ pc: UInt, _ cfr: CallFrame, _ table: DispatchTable, _ x23: CodeBlockView, _ x24: UnlinkedCodeBlockView)
@_silgen_name("swift_llint_handback_wide32")
@convention(preserve: "x19-x24,d8-d15")
public func llintAsmWide32(_ md: MetadataTable, _ pb: BytecodePtr, _ numberTag: UInt64, _ notCellMask: NotCellMask,
    _ pc: UInt, _ cfr: CallFrame, _ table: DispatchTable, _ x23: CodeBlockView, _ x24: UnlinkedCodeBlockView)
#endif

// An integer handed to C++ as a pointer (a frame, a pc, a CallLinkInfo, a VM): the slow paths and the runtime calls
// dereference it, and C calls are outside what -strict-memory-safety checks. Outside the view files a SwiftLLIntCPtr
// is made only here or by a view's cPtr (scripts/check-unsafe-boundary.py refuses its imported init there), so every
// integer that crosses to C as a pointer is named at one of these.
@inline(always) public func llintCPointer(_ address: UInt) -> SwiftLLIntCPtr { SwiftLLIntCPtr(raw: address) }

@safe
public struct TailPtr {
  @usableFromInline @unsafe internal let raw: UnsafeRawPointer?
  @unsafe @inline(always) public init(_ raw: UnsafeRawPointer?) { unsafe self.raw = raw }
  @unsafe @inline(always) public init(bits: UInt) { unsafe self.raw = UnsafeRawPointer(bitPattern: bits) }
  @inline(always) public var bits: UInt { unsafe UInt(bitPattern: raw) }
}

// MARK: - Machine Registers & Fork Builtins

public enum LLIntRegs {
  // Register writes are @unsafe: a wrong sp or fp makes the compiler's own spills and frame records land anywhere,
  // and lr is a return address.
  @inline(always) public static func sp() -> UInt { UInt(Builtin.readStackPointer()) }
  @unsafe @inline(always) public static func setSP(_ v: UInt) { Builtin.writeStackPointer(v._builtinWordValue) }
  @inline(always) public static func fp() -> UInt { UInt(Builtin.readFramePointer()) }
  @_alwaysEmitIntoClient @unsafe @inline(always) public static func setFP(_ v: UInt) { Builtin.writeFramePointer(v._builtinWordValue) }
  @inline(always) public static func lr() -> UInt { UInt(Builtin.readLinkRegister()) }
  @_alwaysEmitIntoClient @unsafe @inline(always) public static func setLR(_ v: UInt) { Builtin.writeLinkRegister(v._builtinWordValue) }
  @inline(always) public static func x19() -> UInt { UInt(Builtin.readX19()) }
  @unsafe @inline(always) public static func setX19(_ v: UInt) { Builtin.writeX19(v._builtinWordValue) }
  @inline(always) public static func trap() -> Never { Builtin.int_trap() }
  @inline(always) public static func fjcvtzs(_ d: Double) -> Int32 { Int32(Builtin.int_aarch64_fjcvtzs(d._value)) }

  // @safe: resets sp to cfr - numCalleeLocals * 8 from trusted CallFrame and CodeBlockView / LLIntBounds views.
  @safe @inline(always) public static func resetStackPointer(_ cfr: CallFrame, _ cb: CodeBlockView) {
    unsafe setSP(cfr.address &- cb.numCalleeLocals &* 8)
  }
  @safe @inline(always) public static func resetStackPointer(_ cfr: CallFrame, _ bounds: LLIntBounds) {
    unsafe setSP(cfr.address &- bounds.locals &* 8)
  }

  // @safe: destination is a typed CodeAddress (entry register x5, CallLinkInfo target, or default call thunk),
  // resume is a typed RetentryFn.
  @_alwaysEmitIntoClient @safe @inline(always)
  public static func callReturningTo(
    _ destination: CodeAddress, _ resume: RetentryFn,
    _ a25: MetadataTable, _ a26: BytecodePtr, _ a27: UInt64, _ a28: NotCellMask,
    _ x0: UInt, _ x1: UInt, _ x2: UInt
  ) -> Never {
    unsafe Builtin.callReturningToKeepX19X24(
      llintRawPtr(destination.raw)._rawValue,
      unsafeBitCast(resume, to: UnsafeRawPointer.self)._rawValue,
      a25.address._builtinWordValue, a26.address._builtinWordValue,
      UInt(a27)._builtinWordValue, UInt(a28.raw)._builtinWordValue,
      x0._builtinWordValue, x1._builtinWordValue, x2._builtinWordValue
    )
  }

  @_alwaysEmitIntoClient @unsafe @inline(always)
  public static func callReturningTo(
    _ destination: UInt, _ resume: RetentryFn,
    _ a25: MetadataTable, _ a26: BytecodePtr, _ a27: UInt64, _ a28: NotCellMask,
    _ x0: UInt, _ x1: UInt, _ x2: UInt
  ) -> Never {
    unsafe Builtin.callReturningToKeepX19X24(
      llintRawPtr(destination)._rawValue,
      unsafeBitCast(resume, to: UnsafeRawPointer.self)._rawValue,
      a25.address._builtinWordValue, a26.address._builtinWordValue,
      UInt(a27)._builtinWordValue, UInt(a28.raw)._builtinWordValue,
      x0._builtinWordValue, x1._builtinWordValue, x2._builtinWordValue
    )
  }

  @_alwaysEmitIntoClient @unsafe @inline(always)
  public static func vmEntryCallReturningTo(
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

  @_alwaysEmitIntoClient @unsafe @inline(always)
  public static func callICReturningTo(
    _ destination: UInt, _ resume: RetentryFn,
    _ a25: MetadataTable, _ a26: BytecodePtr, _ a27: UInt64, _ a28: NotCellMask,
    _ x0: UInt, _ x1: UInt, _ x2: UInt = 0, _ x3: UInt = 0, _ x4: UInt = 0,
    _ x9: UInt
  ) -> Never {
    unsafe Builtin.callICReturningTo(
      llintRawPtr(destination)._rawValue,
      unsafeBitCast(resume, to: UnsafeRawPointer.self)._rawValue,
      a25.address._builtinWordValue, a26.address._builtinWordValue,
      UInt(a27)._builtinWordValue, UInt(a28.raw)._builtinWordValue,
      x0._builtinWordValue, x1._builtinWordValue, x2._builtinWordValue,
      x3._builtinWordValue, x4._builtinWordValue, x9._builtinWordValue
    )
  }
}

// A host function's C entry point (NativeExecutable / InternalFunction m_function, or the one vmEntryHostFunction is given).
public typealias LLIntHostFunction = @convention(c) (UInt, UInt) -> UInt64
@unsafe @inline(always) public func llintAsHostFunction(_ target: UInt) -> LLIntHostFunction {
  unsafe unsafeBitCast(target, to: LLIntHostFunction.self)
}

// MARK: - Span-backed DispatchTable (x22, 256 entries -> 0 runtime checks on UInt8)

@safe
public struct DispatchTable {
  @usableFromInline @unsafe internal let raw: UnsafeRawPointer

  @unsafe @inline(always) public init(_ raw: UnsafeRawPointer) { unsafe self.raw = raw }

  @unsafe @inline(always) public static func fromBits(_ bits: UInt) -> DispatchTable? {
    guard let p = unsafe UnsafeRawPointer(bitPattern: bits) else { return nil }
    return unsafe DispatchTable(p)
  }

  @inline(always) public var address: UInt { unsafe UInt(bitPattern: raw) }

  @inline(always) public static var narrow: DispatchTable { unsafe DispatchTable(swift_llint_narrow_table()) }
  @inline(always) public static var wide16: DispatchTable { unsafe DispatchTable(swift_llint_wide16_table()) }
  @inline(always) public static var wide32: DispatchTable { unsafe DispatchTable(swift_llint_wide32_table()) }

  @_lifetime(immortal)
    @inlinable @inline(always) internal func span() -> Span<Handler> {
    unsafe _overrideLifetime(
      Span(_unsafeStart: raw.assumingMemoryBound(to: Handler.self), count: 256),
      copying: ()
    )
  }

  @inline(always) public subscript(_ opcode: UInt8) -> Handler {
    span()[Int(opcode)]
  }

  @_lifetime(immortal)
    @inlinable @inline(always) internal static func asmSpan(_ base: UnsafeRawPointer) -> Span<AsmStateEntry> {
    unsafe _overrideLifetime(
      Span(_unsafeStart: base.assumingMemoryBound(to: AsmStateEntry.self), count: 256),
      copying: ()
    )
  }

  @inline(always) public static func asmNarrowEntry(_ opcode: UInt8) -> AsmStateEntry {
    unsafe asmSpan(swift_llint_asm_table())[Int(opcode)]
  }
  @inline(always) public static func asmWide16Entry(_ opcode: UInt8) -> AsmStateEntry {
    unsafe asmSpan(swift_llint_asm_table_wide16())[Int(opcode)]
  }
  @inline(always) public static func asmWide32Entry(_ opcode: UInt8) -> AsmStateEntry {
    unsafe asmSpan(swift_llint_asm_table_wide32())[Int(opcode)]
  }
  @inline(always) public static func narrowMapEntry(_ opcode: UInt8) -> AsmStateEntry {
    unsafe asmSpan(swift_llint_narrow_map())[Int(opcode)]
  }
}

// MARK: - CodeBlockView (x23) & UnlinkedCodeBlockView (x24)

// A validated code entry address (x5 at swift_llint_callsite_* entries, CallLinkInfo monomorphic destination,
// default call thunk, executable JIT code, or C++ call-link slow path). Single-field UInt wrapper: lowers to
// the same i64 register.
@safe
public struct CodeAddress {
  public let raw: UInt
  @inlinable @inline(always) internal init(_ raw: UInt) { self.raw = raw }
  @safe @inline(always) public static var defaultCallThunk: CodeAddress { CodeAddress(swift_llint_default_call_thunk()) }
  @safe @inline(always) public var trampolineTarget: TrampolineTarget { unsafe unsafeBitCast(raw, to: TrampolineTarget.self) }
  @safe @inline(always) public var tailCallTarget: TailCallTarget { unsafe unsafeBitCast(raw, to: TailCallTarget.self) }
}

// Sealed code-pointer wrappers for distinct JIT/asm entry conventions, produced only by C++ slow-path wrappers.
@safe
public struct JITLoopCodePtr {
  @usableFromInline internal let raw: UInt
  @inlinable @inline(always) internal init(_ raw: UInt) { self.raw = raw }
  @safe @inline(always) public var entry: JITLoopEntry { unsafe unsafeBitCast(raw, to: JITLoopEntry.self) }
}

@safe
public struct PrologueJITCodePtr {
  @usableFromInline internal let raw: UInt
  @inlinable @inline(always) internal init(_ raw: UInt) { self.raw = raw }
  @safe @inline(always) public var entry: PrologueJITEntry { unsafe unsafeBitCast(raw, to: PrologueJITEntry.self) }
}

@safe
public struct AsmStateCodePtr {
  public let raw: UInt
  @inlinable @inline(always) internal init(_ raw: UInt) { self.raw = raw }
  @safe @inline(always) public var entry: AsmStateEntry { unsafe unsafeBitCast(raw, to: AsmStateEntry.self) }
}

// A stack-pointer / varargs-frame word produced only by checked frame allocation or C++ slow paths
// (CallFrame.varargsCalleeFrame, LLIntFrameOps.callVarargsSlowPath, LLIntFrameOps.callLoopOSR).
// Single-field UInt wrapper: lowers to the same i64 register (x24).
@safe
public struct StackPointerWord {
  @usableFromInline internal let raw: UInt
  @inlinable @inline(always) internal init(_ raw: UInt) { self.raw = raw }

  @safe @inline(always) public func setSP() {
    unsafe LLIntRegs.setSP(raw)
  }

  @safe @inline(always) public var calleeFrame: CalleeFrameView {
    unsafe CalleeFrameView(atAddress: raw)
  }

  @safe @inline(always) public var calleeFrameBeforeFrameRecord: CalleeFrameView {
    unsafe CalleeFrameView(atAddress: raw &- 16)
  }
}

@safe
public struct CodeBlockView {
  public let raw: UInt

  @inlinable @inline(always) internal init(_ raw: UInt) { self.raw = raw }

  // The CodeBlock as a cell (CodeBlock is a JSCell), for write barriers after metadata writes.
  @inline(always) public var cell: JSCellView { JSCellView(address: raw) }

  @inline(always) public var numCalleeLocals: UInt {
    UInt(load(CodeBlockFields.numCalleeLocals))
  }
  @inline(always) public var numVars: UInt32 {
    load(CodeBlockFields.numVars)
  }
  @inline(always) public var numParameters: UInt {
    UInt(load(CodeBlockFields.numParametersUInt32))
  }
  @inline(always) public var numParametersInt32: Int32 {
    load(CodeBlockFields.numParameters)
  }
  @inline(always) public var numArgsToSkipAndTainted: Int32 {
    load(CodeBlockFields.numArgsToSkipAndTainted)
  }
  @inline(always) public var debuggerRequests: UInt32 {
    load(CodeBlockFields.debuggerRequests)
  }
  @inline(always) public var scopeRegister: Int {
    Int(load(CodeBlockFields.scopeRegister))
  }
  @inline(always) public var cellState: UInt8 {
    load(CodeBlockFields.jscellCellStateOffset)
  }
  @inline(always) public var unlinked: UnlinkedCodeBlockView {
    UnlinkedCodeBlockView(load(CodeBlockFields.unlinkedCode))
  }
  @inline(always) public var vm: VMView {
    VMView(load(CodeBlockFields.vm))
  }
  @inline(always) public var instructions: BytecodePtr {
    unsafe BytecodePtr(llintRawPtr(raw).load(fromByteOffset: LLINT_CODE_BLOCK_INSTRUCTIONS_RAW_POINTER, as: UnsafePointer<UInt8>.self))
  }
  @inline(always) public var jitData: BytecodePtr {
    unsafe BytecodePtr(llintRawPtr(raw).load(fromByteOffset: LLINT_CODE_BLOCK_JIT_DATA, as: UnsafePointer<UInt8>.self))
  }
  @inline(always) public var jitDataOptional: BytecodePtr? {
    guard let p = unsafe llintRawPtr(raw).load(fromByteOffset: LLINT_CODE_BLOCK_JIT_DATA, as: UnsafePointer<UInt8>?.self) else {
      return nil
    }
    return unsafe BytecodePtr(p)
  }
  @inline(always) public var metadata: MetadataTable {
    unsafe MetadataTable(llintRawPtr(raw).load(fromByteOffset: LLINT_CODE_BLOCK_METADATA, as: UnsafeMutableRawPointer.self))
  }
  @inline(always) public var globalObject: GlobalObjectView {
    GlobalObjectView(load(CodeBlockFields.globalObject))
  }
  @inline(always) public var argumentValueProfilesAddress: UInt {
    load(CodeBlockFields.argumentValueProfiles)
  }

  // The op_get_by_id inline cache of metadata entry `metadataID`, if CodeBlock::ensureLLIntHandlerICData made one and
  // it has a handler.
  // @safe: GetByIdHandlerIC's init checks metadataID against the BaselineJITData's cache count.
  @safe @inline(always) public func lookupGetByIdHandlerIC(_ metadataID: UInt32) -> GetByIdHandlerIC? {
    let rareAddr = load(CodeBlockFields.rareData)
    guard rareAddr != 0 else { return nil }
    return GetByIdHandlerIC(jitData: CodeBlockRareDataView(rareAddr).load(CodeBlockRareDataFields.handlerICData), metadataID)
  }

  @_lifetime(immortal)
  @inline(always)
  public func constantsSpan() -> Span<UInt64> {
    unsafe storage(at: CodeBlockFields.constantsBuffer, count: Int(load(CodeBlockFields.constantsSize))).span(of: UInt64.self)
  }

  // A relaxed load (OwnedStorage.relaxedWord): a load of a different kind from the frame read at the local / constant
  // operand join, so the compiler keeps each path's own load instead of loading through a phi of addresses.
  @inline(always) public func constant(_ index: Int) -> UInt64 {
    unsafe storage(at: CodeBlockFields.constantsBuffer, count: Int(load(CodeBlockFields.constantsSize))).relaxedWord(index)
  }
}

@safe
public struct CodeBlockRareDataView {
  @usableFromInline internal let raw: UInt
  @inlinable @inline(always) internal init(_ raw: UInt) { self.raw = raw }
}

@safe
public struct HandlerPropertyICView {
  public let raw: UInt
  @inlinable @inline(always) internal init(_ raw: UInt) { self.raw = raw }
}

@safe
public struct InlineCacheHandlerView {
  public let raw: UInt
  @inlinable @inline(always) internal init(_ raw: UInt) { self.raw = raw }
  @inline(always) public var callTarget: UInt { load(InlineCacheHandlerFields.callTarget) }
}

@safe
public struct BaselineJITDataView {
  @usableFromInline internal let raw: UInt
  @inlinable @inline(always) internal init(_ raw: UInt) { self.raw = raw }
}

// A get_by_id site's Baseline JIT inline cache, as the handler stubs take it: the BaselineJITData (in the register the
// stubs read it from, x26), the HandlerPropertyInlineCache and its first handler.
public struct GetByIdHandlerIC {
  public let jitData: BytecodePtr
  public let propertyCache: HandlerPropertyICView
  public let handler: InlineCacheHandlerView

  // BaselineJITData is a ButterflyArray: cache i is at jitData - (i + 1) * sizeof(HandlerPropertyInlineCache).
  @inlinable @inline(always) internal init?(jitData jitDataAddr: UInt, _ metadataID: UInt32) {
    guard let jitData = unsafe BytecodePtr.fromBits(jitDataAddr) else { return nil }
    if _slowPath(metadataID >= BaselineJITDataView(jitDataAddr).load(BaselineJITDataFields.cacheCount)) { LLIntRegs.trap() }
    let propertyCache = HandlerPropertyICView(jitDataAddr &- (UInt(metadataID) &+ 1) &* UInt(bitPattern: LLINT_HANDLER_PIC_SIZE))
    let handler = propertyCache.load(HandlerPropertyICFields.firstHandler)
    guard handler != 0 else { return nil }
    self.jitData = jitData
    self.propertyCache = propertyCache
    self.handler = InlineCacheHandlerView(handler)
  }

  // Creates the site's cache if it has none (swift_llint_ensure_get_by_id_handler_ic).
  // @safe: as lookupGetByIdHandlerIC (the init checks metadataID); C++ takes the two operands as values.
  @safe @inline(always) public static func ensure(_ cfr: CallFrame, _ pc: SwiftLLIntCPtr, metadataID: UInt32, propertyOperand: UInt32) -> GetByIdHandlerIC? {
    GetByIdHandlerIC(jitData: swift_llint_ensure_get_by_id_handler_ic(cfr.cPtr, pc, metadataID, propertyOperand).first, metadataID)
  }
}

@safe
public struct SwitchJumpTableView {
  @usableFromInline @unsafe internal let entry: UnsafeRawPointer
  @unsafe @inline(always) public init(_ entry: UnsafeRawPointer) { unsafe self.entry = entry }

  @inlinable @inline(always) internal func loadField<T>(_ offset: Int, as: T.Type = T.self) -> T {
    unsafe entry.load(fromByteOffset: offset, as: T.self)
  }

  @inline(always) public var isList: Bool { loadField(LLINT_SIMPLE_JUMP_TABLE_IS_LIST, as: UInt32.self) != 0 }
  @inline(always) public var minVal: UInt32 { loadField(LLINT_SIMPLE_JUMP_TABLE_MIN) }
  @inline(always) public var defaultOffset: Int32 { loadField(LLINT_SIMPLE_JUMP_TABLE_DEFAULT) }
  @inline(always) public func lookup(_ val: Int32) -> Int32 {
    let def = defaultOffset
    let offsets: UInt = loadField(LLINT_SIMPLE_JUMP_TABLE_OFFSETS)
    guard offsets != 0 else { return def }
    let count = Int(llintLoad(offsets, as: UInt32.self))
    let spn: Span<Int32> = llintSpan(offsets &+ UInt(bitPattern: LLINT_INT32_FIXED_VECTOR_DATA_OFFSET), count: count)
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
public struct UnlinkedCodeBlockView {
  @usableFromInline internal let raw: UInt

  @inlinable @inline(always) internal init(_ raw: UInt) { self.raw = raw }

  // identifier(index)'s UniquedStringImpl* (UnlinkedCodeBlock::m_identifiers, a FixedVector<Identifier>; an
  // Identifier is its StringImpl pointer), bounds-checked against the vector's size.
  @safe @inline(always) public func identifierUID(_ index: Int) -> PropertyUID {
    let storage: UInt = llintLoad(raw, offset: LLINT_UNLINKED_IDENTIFIERS)
    guard storage != 0 else { Builtin.int_trap() }
    let count = Int(llintLoad(storage, offset: LLINT_IDENTIFIER_VECTOR_SIZE_OFFSET, as: UInt32.self))
    let ids: Span<UInt> = llintSpan(storage &+ UInt(bitPattern: LLINT_IDENTIFIER_VECTOR_DATA_OFFSET), count: count)
    return PropertyUID(ids[index])
  }

  @inline(always) public var bytecodeSize: UInt {
    let stream = unsafe load(UnlinkedCodeBlockFields.unlinkedInstructions)
    return unsafe UInt(stream.load(fromByteOffset: LLINT_INSTRUCTION_STREAM_SIZE_OFFSET, as: UInt32.self))
  }

  // Adds delta to m_llintExecuteCounter without storing if >= 0; returns true if still < 0 (stored).
  // @safe, as bumpExecuteCounterUnchecked: the counter is a plain value (compared with a threshold).
  @safe @inline(always) public func tryBumpExecuteCounter(_ delta: Int32) -> Bool {
    let next = load(UnlinkedCodeBlockFields.executeCounter) &+ delta
    guard _fastPath(next < 0) else { return false }
    store(UnlinkedCodeBlockFields.executeCounter, next)
    return true
  }

  // Unconditionally bumps m_llintExecuteCounter and returns the new value.
  @safe @inline(always) @discardableResult public func bumpExecuteCounterUnchecked(_ delta: Int32) -> Int32 {
    let next = load(UnlinkedCodeBlockFields.executeCounter) &+ delta
    store(UnlinkedCodeBlockFields.executeCounter, next)
    return next
  }

  @inlinable @inline(always) internal func orArithProfile(_ vectorOffset: Int, _ index: Int, _ bits: UInt16) {
    let profiles: UInt = llintLoad(raw, offset: vectorOffset)
    if _slowPath(profiles == 0) { Builtin.int_trap() }
    let count = llintLoad(profiles, offset: LLINT_ARITH_PROFILE_VECTOR_SIZE_OFFSET, as: UInt32.self)
    if _slowPath(UInt(bitPattern: index) >= UInt(count)) { Builtin.int_trap() }
    let off = index &* 2 &+ LLINT_ARITH_PROFILE_VECTOR_DATA_OFFSET
    llintStore(profiles, offset: off, llintLoad(profiles, offset: off, as: UInt16.self) | bits)
  }

  // @safe (with orUnaryProfile): observed-type bits ORed into an arith profile, a plain value; bounds-checked against FixedVector::size().
  @safe @inline(always) public func orBinaryProfile(_ index: Int, _ bits: UInt16) {
    orArithProfile(LLINT_UNLINKED_BINARY_ARITH_PROFILES, index, bits)
  }

  @safe @inline(always) public func orUnaryProfile(_ index: Int, _ bits: UInt16) {
    orArithProfile(LLINT_UNLINKED_UNARY_ARITH_PROFILES, index, bits)
  }

  @inline(always) public func profileBitsAddress(binary: Bool, _ index: Int) -> UInt {
    let off = binary ? LLINT_UNLINKED_BINARY_ARITH_PROFILES : LLINT_UNLINKED_UNARY_ARITH_PROFILES
    let profiles = unsafe llintRawPtr(raw).load(fromByteOffset: off, as: UInt.self)
    return profiles &+ UInt(bitPattern: index &* 2 &+ LLINT_ARITH_PROFILE_VECTOR_DATA_OFFSET)
  }

  @inline(always) public func outOfLineJumpTarget(_ pc: UInt) -> UInt? {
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

  // @safe: tableIndex is checked against UnlinkedSimpleJumpTableFixedVector::size().
  @safe @inline(always) public func switchJumpTable(_ tableIndex: UInt32) -> SwitchJumpTableView? {
    guard let rare = unsafe llintRawPtr(raw).load(fromByteOffset: LLINT_UNLINKED_RARE_DATA, as: UnsafeRawPointer?.self),
          let tables = unsafe rare.load(fromByteOffset: LLINT_RARE_DATA_SWITCH_JUMP_TABLES, as: UnsafeRawPointer?.self) else {
      return nil
    }
    let count = unsafe tables.load(fromByteOffset: LLINT_SWITCH_TABLE_VECTOR_SIZE_OFFSET, as: UInt32.self)
    if _slowPath(tableIndex >= count) { Builtin.int_trap() }
    let entry = unsafe tables + (LLINT_SWITCH_TABLE_VECTOR_DATA_OFFSET &+ Int(tableIndex) &* LLINT_SIMPLE_JUMP_TABLE_SIZE)
    return unsafe SwitchJumpTableView(entry)
  }
}

// MARK: - BytecodePtr (x26) & BytecodeStream (Span<UInt8> / RawSpan in Stage 3)

@safe
public struct BytecodePtr {
  @usableFromInline @unsafe internal let raw: UnsafePointer<UInt8>

  @unsafe @inline(always) public init(_ raw: UnsafePointer<UInt8>) { unsafe self.raw = raw }

  @unsafe @inline(always) public static func fromBits(_ bits: UInt) -> BytecodePtr? {
    guard let p = unsafe UnsafePointer<UInt8>(bitPattern: bits) else { return nil }
    return unsafe BytecodePtr(p)
  }

  @inline(always) public var address: UInt { unsafe UInt(bitPattern: raw) }
  @inline(always) public func cPtr(at pc: UInt) -> SwiftLLIntCPtr { SwiftLLIntCPtr(raw: address &+ pc) }
  @inline(always) public func offset(of pcAddr: UInt) -> UInt { pcAddr &- address }

  // Unchecked single-byte load for OSR-exit / exception-instructions entry (where x4 may index g_jscConfig.llint.exceptionInstructions).
  @inline(always) public func rawOpcode(at offset: UInt) -> UInt8 {
    unsafe raw[Int(bitPattern: offset)]
  }

  @inline(always) public func stream(_ bounds: LLIntBounds) -> BytecodeStream {
#if LLINT_FULL_SPAN_CHECKS
    return BytecodeStream(pb: self, size: bounds.bcSize)
#else
    let _ = bounds
    return BytecodeStream(pb: self)
#endif
  }

  @inline(always) public func stream(_ ucb: UnlinkedCodeBlockView) -> BytecodeStream {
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

// The reads take a byte offset into the bytecode (an instruction's pc plus an operand's offset): @safe on the
// validated-bytecode contract (checked against the CodeBlock's bytecode size under LLINT_FULL_SPAN_CHECKS, as is
// window()); a wild offset reaches any address.
@safe
public struct BytecodeStream {
  @usableFromInline internal let pb: BytecodePtr
#if LLINT_FULL_SPAN_CHECKS
  @usableFromInline internal let size: UInt
  // Only BytecodePtr.stream makes one, with the CodeBlock's bytecode size.
  @inlinable @inline(always) internal init(pb: BytecodePtr, size: UInt) { self.pb = pb; self.size = size }
#else
  @inlinable @inline(always) internal init(pb: BytecodePtr) { self.pb = pb }
#endif
#if LLINT_FULL_SPAN_CHECKS

  @_lifetime(immortal)
    @inlinable @inline(always) internal func span() -> Span<UInt8> {
    unsafe _overrideLifetime(Span(_unsafeStart: pb.raw, count: Int(UInt32(truncatingIfNeeded: size))), copying: ())
  }

  @_lifetime(immortal)
    @inlinable @inline(always) internal func rawSlice(_ off: UInt, _ width: UInt) -> RawSpan {
    if _slowPath(off &+ width > size) { Builtin.int_trap() }
    return unsafe _overrideLifetime(
      RawSpan(_unsafeStart: UnsafeRawPointer(pb.raw) + Int(bitPattern: off), byteCount: Int(width)),
      copying: ()
    )
  }

  @safe @inline(always) public func u8(_ at: UInt) -> UInt8 {
    span()[Int(bitPattern: at)]
  }
  @safe @inline(always) public func u16(_ at: UInt) -> UInt16 {
    unsafe rawSlice(at, 2).unsafeLoadUnaligned(fromByteOffset: 0, as: UInt16.self)
  }
  @safe @inline(always) public func u32(_ at: UInt) -> UInt32 {
    unsafe rawSlice(at, 4).unsafeLoadUnaligned(fromByteOffset: 0, as: UInt32.self)
  }
#else
  @safe @inline(always) public func u8(_ at: UInt) -> UInt8 {
    unsafe pb.raw[Int(bitPattern: at)]
  }
  @safe @inline(always) public func u16(_ at: UInt) -> UInt16 {
    unsafe UnsafeRawPointer(pb.raw).loadUnaligned(fromByteOffset: Int(bitPattern: at), as: UInt16.self)
  }
  @safe @inline(always) public func u32(_ at: UInt) -> UInt32 {
    unsafe UnsafeRawPointer(pb.raw).loadUnaligned(fromByteOffset: Int(bitPattern: at), as: UInt32.self)
  }
#endif

  @safe @inline(always) public func s8(_ at: UInt) -> Int { Int(Int8(bitPattern: u8(at))) }
  @safe @inline(always) public func s16(_ at: UInt) -> Int { Int(Int16(bitPattern: u16(at))) }
  @safe @inline(always) public func s32(_ at: UInt) -> Int { Int(Int32(bitPattern: u32(at))) }
  @safe @inline(always) public func bytes4(_ pc: UInt, _ k: UInt) -> UInt32 { u32(pc &+ k) }

  @safe @inline(always) public func window(_ pc: UInt, _ len: UInt) -> InstructionWindow {
#if LLINT_FULL_SPAN_CHECKS
    if _slowPath(pc &+ len > size) { Builtin.int_trap() }
#endif
    return InstructionWindow(pb: pb, pc: pc, len: len)
  }
}

// Single-check RawSpan window over [pc ..< pc + len] (covers all operands + next opcode in 1 check).
@safe
public struct InstructionWindow {
  @usableFromInline internal let pb: BytecodePtr
  @usableFromInline internal let pc: UInt
  @usableFromInline internal let len: UInt
  // Only BytecodeStream.window makes one (checking pc + len against the stream under LLINT_FULL_SPAN_CHECKS).
  @inlinable @inline(always) internal init(pb: BytecodePtr, pc: UInt, len: UInt) { self.pb = pb; self.pc = pc; self.len = len }

  @_lifetime(immortal)
    @inlinable @inline(always) internal func rawSpan() -> RawSpan {
    unsafe _overrideLifetime(
      RawSpan(_unsafeStart: UnsafeRawPointer(pb.raw) + Int(bitPattern: pc), byteCount: Int(len)),
      copying: ()
    )
  }

  @inline(always) public func u8(_ k: Int) -> UInt8 {
#if LLINT_FULL_SPAN_CHECKS
    return unsafe rawSpan().unsafeLoadUnaligned(fromByteOffset: k, as: UInt8.self)
#else
    return unsafe pb.raw[Int(bitPattern: pc) &+ k]
#endif
  }

  @inline(always) public func s8(_ k: Int) -> Int { Int(Int8(bitPattern: u8(k))) }

  @inline(always) public func u16(_ k: Int) -> UInt16 {
#if LLINT_FULL_SPAN_CHECKS
    return unsafe rawSpan().unsafeLoadUnaligned(fromByteOffset: k, as: UInt16.self)
#else
    return unsafe UnsafeRawPointer(pb.raw).loadUnaligned(fromByteOffset: Int(bitPattern: pc) &+ k, as: UInt16.self)
#endif
  }

  @inline(always) public func u32(_ k: Int) -> UInt32 {
#if LLINT_FULL_SPAN_CHECKS
    return unsafe rawSpan().unsafeLoadUnaligned(fromByteOffset: k, as: UInt32.self)
#else
    return unsafe UnsafeRawPointer(pb.raw).loadUnaligned(fromByteOffset: Int(bitPattern: pc) &+ k, as: UInt32.self)
#endif
  }
}

// MARK: - CallFrame, FrameSpan (bounds-checked frame slots), and CalleeFrameView

@safe
public struct CalleeFrameView {
  @usableFromInline @unsafe internal let raw: UnsafeMutablePointer<UInt64>
  @unsafe @inlinable @inline(always) internal init(_ raw: UnsafeMutablePointer<UInt64>) { unsafe self.raw = raw }

  @unsafe @inlinable @inline(always) internal init(atAddress address: UInt) {
    unsafe self.raw = llintU64Ptr(address)
  }

  @inline(always) public var address: UInt { unsafe UInt(bitPattern: raw) }

  @_lifetime(immortal)
    @inlinable @inline(always) internal func headerSpan() -> MutableSpan<UInt64> {
    unsafe _overrideLifetime(MutableSpan(_unsafeStart: raw, count: 6), copying: ())
  }

  @inline(always) public var thisValue: UInt64 { headerSpan()[5] }
  @inline(always) public var codeBlockBits: UInt64 { headerSpan()[2] }
  @inline(always) public var codeBlockAddress: UInt { UInt(headerSpan()[2]) }
  @inline(always) public var calleeValue: UInt64 { headerSpan()[3] }
  // @safe: sets sp = calleeFrame + 16 (above the frame record) for entering a call on this CalleeFrameView.
  @safe @inline(always) public func setSPForCall() {
    unsafe LLIntRegs.setSP(address &+ 16)
  }
  // The new frame's CodeBlock, callee and argument count: the callee's prologue and C++ trust all three (codeBlockView,
  // calleeCell, argumentValue's bound), so writing any value is @unsafe.
  @unsafe @inline(always) public func setCodeBlock(_ v: UInt64) { var spn = headerSpan(); spn[2] = v }
  @unsafe @inline(always) public func setCallee(_ v: UInt64) { var spn = headerSpan(); spn[3] = v }
  @inline(always) public var argCountIncludingThis: UInt32 {
    unsafe UnsafeRawPointer(raw).load(fromByteOffset: LLINT_CALL_FRAME_ARG_COUNT_SLOT, as: UInt32.self)
  }
  @unsafe @inline(always) public func setArgCountIncludingThis(_ count: UInt32) {
    unsafe UnsafeMutableRawPointer(raw).storeBytes(of: count, toByteOffset: LLINT_CALL_FRAME_ARG_COUNT_SLOT, as: UInt32.self)
  }
  @unsafe @inline(always) public var argsStart: CallFrame { unsafe CallFrame(raw + 2) }
}

@safe
public struct FrameSpan {
  public let cfr: CallFrame
  public let cb: CodeBlockView
  @usableFromInline internal let locals: Int
  @usableFromInline internal let count: Int

  // Made only by CallFrame.open, from the CodeBlock's own sizes.
  @inlinable @inline(always) internal init(cfr: CallFrame, cb: CodeBlockView, locals: Int, count: Int) {
    self.cfr = cfr
    self.cb = cb
    self.locals = locals
    self.count = count
  }

  @inline(always) public func read(_ idx: Int) -> UInt64 {
    let l = Int(UInt32(truncatingIfNeeded: locals))
    return checkedSpan()[idx &+ l]
  }

  @_lifetime(immortal)
    @inlinable @inline(always) internal func checkedSpan() -> MutableSpan<UInt64> {
    let l = Int(UInt32(truncatingIfNeeded: locals))
    let c = Int(UInt32(truncatingIfNeeded: count))
    return unsafe _overrideLifetime(MutableSpan(_unsafeStart: cfr.raw - l, count: c), copying: ())
  }

  // @safe: the value is a JSValue: the views make a cell of one only through @unsafe JSCellView(cell:) / JSCellView(_:_:).
  // The writable set is [cfr - locals, cfr - calleeSaves) union [cfr + 5, cfr + 5 + parameters): the span check bounds
  // [cfr - locals, cfr + 5 + parameters) and the unsigned range check excludes the callee-save slots [cfr - 4, cfr)
  // and frame header [cfr, cfr + 5) (caller FP, return PC, CodeBlock, callee, argument count).
  @safe @inline(always) public func write(_ idx: Int, _ val: UInt64) {
#if LLINT_NO_FRAME_WRITE_CHECK
    unsafe cfr.raw[idx] = val
#else
    if _slowPath(
      UInt(bitPattern: idx &+ LLINT_CALLEE_SAVE_SLOTS)
        < UInt(bitPattern: LLINT_CALLEE_SAVE_SLOTS &+ LLINT_CALL_FRAME_HEADER_SLOTS)
    ) {
      Builtin.int_trap()
    }
    let l = Int(UInt32(truncatingIfNeeded: locals))
    var spn = checkedSpan()
    spn[idx &+ l] = val
#endif
  }

  @inline(always) public func value(_ idx: Int) -> UInt64 {
    if _slowPath(idx >= LLINT_FIRST_CONSTANT_8) {
      return cb.constant(idx &- LLINT_FIRST_CONSTANT_8)
    }
    return read(idx)
  }

  @inline(always) public func operand(_ bs: BytecodeStream, _ pc: UInt, _ k: UInt) -> UInt64 {
    value(bs.s8(pc &+ k))
  }

  @inline(always) public func store(_ bs: BytecodeStream, _ pc: UInt, _ k: UInt, _ v: UInt64) {
    write(bs.s8(pc &+ k), v)
  }


  // @safe: checks 6 <= argv <= locals against FrameSpan.locals (x0) in all builds.
  @safe @inline(always) public func calleeFrame(argv: Int) -> CalleeFrameView {
    if _slowPath(argv < 6 || argv > locals) { Builtin.int_trap() }
    return unsafe CalleeFrameView(cfr.raw - argv)
  }
}

@safe
public struct CallFrame {
  @usableFromInline @unsafe internal let raw: UnsafeMutablePointer<UInt64>

  @unsafe @inline(always) public init(_ raw: UnsafeMutablePointer<UInt64>) { unsafe self.raw = raw }

  @unsafe @inline(always) public init(atAddress address: UInt) {
    unsafe self.raw = llintU64Ptr(address)
  }

  @inline(always) public static func fromFP() -> CallFrame {
    unsafe CallFrame(atAddress: LLIntRegs.fp())
  }

  // @unsafe: establishes a new prologue frame at sp - 16, moves sp down for callee saves,
  // writes the caller's (fp, lr) frame record, and sets fp = cfr.
  @_alwaysEmitIntoClient @unsafe @inline(always) public static func enterPrologueFrame() -> CallFrame {
    let cfrBits = LLIntRegs.sp() &- 16
    let callerFP = LLIntRegs.fp()
    let callerLR = LLIntRegs.lr()
    unsafe LLIntRegs.setSP(cfrBits &- UInt(bitPattern: LLINT_CALLEE_SAVE_SLOTS &* 8))
    let cfr = unsafe CallFrame(atAddress: cfrBits)
    unsafe cfr.writeFrameRecord(fp: callerFP, lr: callerLR)
    unsafe LLIntRegs.setFP(cfrBits)
    return cfr
  }

  @inline(always) public var address: UInt { unsafe UInt(bitPattern: raw) }
  @inline(always) public var cPtr: SwiftLLIntCPtr { SwiftLLIntCPtr(raw: address) }

  // Any delta: @unsafe.
  @unsafe @inline(always) public func advanced(byWords delta: Int) -> CallFrame {
    unsafe CallFrame(raw + delta)
  }

  @inline(always) public func open(_ cb: CodeBlockView, _ bounds: LLIntBounds) -> FrameSpan {
    FrameSpan(cfr: self, cb: cb, locals: Int(bitPattern: bounds.locals), count: Int(bitPattern: bounds.frameCount))
  }

  @inline(always) public func open(_ cb: CodeBlockView) -> FrameSpan {
    let loc = cb.numCalleeLocals
    var cnt = loc &+ UInt(bitPattern: LLINT_CALL_FRAME_HEADER_SLOTS) &+ cb.numParameters
#if LLINT_FULL_SPAN_NEG
    cnt &-= 1
#endif
    return FrameSpan(cfr: self, cb: cb, locals: Int(bitPattern: loc), count: Int(bitPattern: cnt))
  }

  // Header slot accessors (fixed offsets [0..4] in every CallFrame).
  // FrameSpan.write excludes [-4, 5), so header slots [0..4] are written only by @unsafe setters (writeFrameRecord,
  // CalleeFrameView.setCodeBlock / setCallee / setArgCountIncludingThis), prologues, or C++. Reads strictly of those
  // slots (callerFPTail, returnPCTail, codeBlockView, calleeCell, argumentValue) are @safe. writeFrameRecord stays
  // @unsafe because the asm's and C++'s frame walks and returns trust the frame record.
  @inline(always) public var callerFP: UInt { UInt(unsafe headerSlots()[0]) }
  @inline(always) public var returnPC: UInt { UInt(unsafe headerSlots()[1]) }
  @safe @inline(always) public var callerFPTail: TailPtr { unsafe TailPtr(bits: callerFP) }
  @safe @inline(always) public var returnPCTail: TailPtr { unsafe TailPtr(bits: returnPC) }
  @unsafe @inline(always) public func writeFrameRecord(fp: UInt, lr: UInt) {
    var h = unsafe headerSlots()
    h[0] = UInt64(fp)
    h[1] = UInt64(lr)
  }
  @inline(always) public var codeBlockAddress: UInt { UInt(unsafe headerSlots()[2]) }
  @safe @inline(always) public var codeBlockView: CodeBlockView { CodeBlockView(codeBlockAddress) }
  @inlinable @inline(always) internal func clearCodeBlock() { var h = unsafe headerSlots(); h[2] = 0 }
  @inline(always) public var calleeValue: UInt64 { unsafe headerSlots()[3] }
  @safe @inline(always) public var calleeCell: JSCellView { JSCellView(calleeValue) }
  @inline(always) public var argumentCountIncludingThis: Int32 {
    Int32(bitPattern: argumentCountWord())
  }
  @inline(always) public var argumentCountU32: UInt32 {
    argumentCountWord()
  }
  @inline(always) public var callSiteBytecodeOffset: UInt {
    UInt(callSiteIndexWord())
  }
  // @safe on the validated-bytecode contract: pc is the handler's own bytecode offset (C++ maps it back to the
  // instruction).
  @safe @inline(always) public func storeCallSiteIndex(_ pc: UInt) {
    unsafe UnsafeMutableRawPointer(raw).storeBytes(
      of: UInt32(truncatingIfNeeded: pc),
      toByteOffset: LLINT_CALL_FRAME_CALL_SITE_INDEX_OFFSET,
      as: UInt32.self
    )
  }

  // Bounds-checked argument read for op_get_argument (handles argc > numParameters via Span over [cfr+5 ..< cfr+5+argc]).
  // @safe: the span's count is the frame's argument-count word in header slot 4, which FrameSpan.write excludes and
  // only @unsafe setArgCountIncludingThis / prologues / C++ write; returns a plain JSValue word.
  @safe @inline(always) public func argumentValue(_ index: Int) -> UInt64? {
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
  @inline(always) public func initVarsToUndefined(_ cb: CodeBlockView) {
    let csrSlots = UInt32(bitPattern: Int32(LLINT_CALLEE_SAVE_SLOTS))
    let count = Int(Int32(bitPattern: cb.numVars &- csrSlots))
    if count <= 0 { return }
    if _slowPath(UInt(bitPattern: LLINT_CALLEE_SAVE_SLOTS &+ count) > cb.numCalleeLocals) { Builtin.int_trap() }
    let undefined: UInt64 = LLINT_JSVALUE_UNDEFINED
    var j = 1
    while j <= count {
      unsafe Builtin.atomicstore_monotonic_Int64((raw - (LLINT_CALLEE_SAVE_SLOTS &+ j))._rawValue, undefined._value)
      j &+= 1
    }
  }

  // Tail-call slide copy (highest word first, non-overlapping when n <= old).
  // Any word count: @unsafe.
  @unsafe @inline(always) public static func copySlideWords(dst: CallFrame, src: CallFrame, words: Int) {
    var dstSpan = unsafe _overrideLifetime(MutableSpan(_unsafeStart: dst.raw, count: words), copying: ())
    let srcSpan = unsafe _overrideLifetime(Span(_unsafeStart: UnsafePointer(src.raw), count: words), copying: ())
    var i = words
    while i > 0 {
      i &-= 1
      dstSpan[i] = srcSpan[i]
    }
  }

  @inline(always) public func writeBarrier(_ cell: JSCellView) {
    llint_write_barrier_slow(cPtr, cell.cPtr)
  }

  // Callee-save save/restore at [cfr - 4 ..< cfr] (x25..x28; x19..x24 and d8..d15 stay preserved in hardware registers).
  // @safe: it stores the views it is given (their types carry the proof) and the two tag registers, which no view
  // trusts (the NotCellMask is a plain integer).
  @inline(always)
  @safe public func storeCalleeSaves(
    _ a25: MetadataTable?, _ a26: BytecodePtr?, _ a27: UInt64, _ a28: UInt64
  ) {
    var base = unsafe calleeSaveSlots()
    base[0] = UInt64(a25?.address ?? 0)
    base[1] = UInt64(a26?.address ?? 0)
    base[2] = a27
    base[3] = a28
  }

  // Leaving a frame: reload x25..x28 from cfr - 32 ..< cfr (restoreCalleeSavesUsedByLLInt).
  // @safe: FrameSpan.write excludes [-4, 0); only typed storeCalleeSaves / prologues / C++ write these slots,
  // and a27/a28 are returned as plain UInt64 (not NotCellMask).
  @safe @inline(always) public func loadSavedRegisters() -> SavedRegs {
    let base = unsafe calleeSaveSlots()
    return unsafe (
      MetadataTable.fromBits(UInt(base[0])),
      BytecodePtr.fromBits(UInt(base[1])),
      base[2],
      base[3]
    )
  }

  // Derive VMView from this frame's excluded header slots 2 (CodeBlock) and 3 (callee).
  // @safe: FrameSpan.write excludes [-4, 5); only @unsafe setters / prologues / C++ write these slots.
  @safe @inlinable @inline(always) internal var frameVM: VMView {
    let callee = UInt(calleeValue)
    if UInt64(callee) & LLINT_JSVALUE_NATIVE_CALLEE_MASK == LLINT_JSVALUE_NATIVE_CALLEE_TAG {
      let vmAddr = unsafe llintRawPtr(codeBlockAddress).load(fromByteOffset: IPINT_INSTANCE_VM_OFFSET, as: UInt.self)
      return VMView(vmAddr)
    }
    return unsafe VMView.fromCellAddress(callee)
  }

  // calleeFrameForVarargs: align the argument count (+ header) and the frame offset to stackAlignmentRegisters (2);
  // nil when the counts are negative/overflowing or the frame would lie outside [softStackLimit, address].
  // @safe: validates length >= 0, numUsedStackSlots >= 0, no byte-offset overflow, and softStackLimit <= frame <= address.
  @safe @inline(always) public func varargsCalleeFrame(_ x23: CodeBlockView, length: Int, numUsedStackSlots: Int) -> StackPointerWord? {
    let maxCount = UInt.max >> 5
    guard UInt(bitPattern: length) <= maxCount, UInt(bitPattern: numUsedStackSlots) <= maxCount else { return nil }
    let header = LLINT_CALL_FRAME_HEADER_SLOTS
    let argc = ((length &+ 1 &+ header &+ 1) & ~1) &- header
    let padded = (numUsedStackSlots &+ argc &+ header &+ 1) & ~1
    let bytes = UInt(padded) &* 8
    guard bytes <= address else { return nil }
    let frame = address &- bytes
    guard frame >= x23.vm.softStackLimit else { return nil }
    return StackPointerWord(frame)
  }
}

// The interpreter's own frame words, as bounded spans: the header [cfr, cfr + 5) (caller FP, return PC, CodeBlock,
// callee, argument count | call-site index) and the callee-save area [cfr - 4, cfr) the prologue stores x25..x28 in.
// What is trusted: `raw` is the frame the interpreter is running in (cfr), or one it has just pushed. Both spans are
// @unsafe: they write the caller frame, return PC, CodeBlock and callee slots (which the frame's readers, the asm
// and C++ trust) and the saved x25..x28 that the epilogue reloads.
extension CallFrame {
  @_lifetime(immortal)
  @unsafe @inline(always) public func headerSlots() -> MutableSpan<UInt64> {
    unsafe _overrideLifetime(MutableSpan(_unsafeStart: raw, count: LLINT_CALL_FRAME_HEADER_SLOTS), copying: ())
  }
  // The call-site index: the high half of the argument-count slot, read as the 32-bit word it is (a shifted 64-bit
  // slot read costs an extra instruction on every call return).
  @inline(always) public func argumentCountWord() -> UInt32 {
    unsafe UnsafeRawPointer(raw).load(fromByteOffset: LLINT_CALL_FRAME_ARG_COUNT_SLOT, as: UInt32.self)
  }
  @inline(always) public func callSiteIndexWord() -> UInt32 {
    unsafe UnsafeRawPointer(raw).load(fromByteOffset: LLINT_CALL_FRAME_CALL_SITE_INDEX_OFFSET, as: UInt32.self)
  }
  @_lifetime(immortal)
  @unsafe @inline(always) public func calleeSaveSlots() -> MutableSpan<UInt64> {
    unsafe _overrideLifetime(MutableSpan(_unsafeStart: raw - LLINT_CALLEE_SAVE_SLOTS, count: LLINT_CALLEE_SAVE_SLOTS), copying: ())
  }
}

// MARK: - MetadataTable (x25) & MetadataEntry

@safe
public struct MetadataTable {
  @usableFromInline @unsafe internal let raw: UnsafeMutableRawPointer

  @unsafe @inline(always) public init(_ raw: UnsafeMutableRawPointer) { unsafe self.raw = raw }

  @unsafe @inline(always) public static func fromBits(_ bits: UInt) -> MetadataTable? {
    guard let p = unsafe UnsafeMutableRawPointer(bitPattern: bits) else { return nil }
    return unsafe MetadataTable(p)
  }

  @inline(always) public var address: UInt { unsafe UInt(bitPattern: raw) }

  // @safe: bounds-checks opcodeID (< NUMBER_OF_BYTECODE_WITH_METADATA), size (> 0), align (power of two <= 8), and
  // alignedStart + (id + 1) * size <= offset[opcodeID + 1] across both 16-bit and 32-bit offset tables. Every
  // caller passes constant opcodeID, size, and align so the prologue checks fold away; the runtime check uses a
  // single 32-bit load for the adjacent 16-bit offset pair (or 64-bit load in the 32-bit table) and unsigned 64-bit
  // arithmetic with overflow detection so no OOB metadata ID or arithmetic wrap can escape the opcode's slice.
  @safe @inline(always) public func entry(_ opcodeID: Int, _ id: UInt32, size: UInt32, align: UInt) -> MetadataEntry {
    if _slowPath(UInt(bitPattern: opcodeID) >= UInt(LLINT_NUMBER_OF_BYTECODE_WITH_METADATA) || size == 0 || align &- 1 > 7 || align & (align &- 1) != 0) {
      Builtin.int_trap()
    }
    let pair16 = unsafe raw.loadUnaligned(fromByteOffset: opcodeID &* 2, as: UInt32.self)
    var offset = pair16 & 0xffff
    var nextOffset = pair16 >> 16
    if _slowPath(pair16 == 0) {
      let pair32 = unsafe raw.loadUnaligned(fromByteOffset: LLINT_METADATA_OFFSET_TABLE_32_OFFSET &+ opcodeID &* 4, as: UInt64.self)
      offset = UInt32(truncatingIfNeeded: pair32)
      nextOffset = UInt32(truncatingIfNeeded: pair32 >> 32)
    }
    let alignedStart = (UInt(offset) &+ (align &- 1)) & ~(align &- 1)
    let entryStart = alignedStart &+ UInt(id) &* UInt(size)
    let (entryEnd, ovf) = entryStart.addingReportingOverflow(UInt(size))
    if _slowPath(ovf || entryEnd > UInt(nextOffset)) {
      Builtin.int_trap()
    }
    return MetadataEntry(address &+ entryStart)
  }

  // @safe: the value is a JSValue (views make a cell of one only through @unsafe JSCellView(cell:) / JSCellView(_:_:));
  // bounds-checked against UnlinkedMetadataTable::m_numValueProfiles (valid 1-based negative indices: 1 <= index <= numValueProfiles,
  // so index == 0 cannot clobber LinkingData and index > numValueProfiles cannot underflow the allocation).
  @safe @inline(always) public func profileValue(_ index: UInt32, _ v: UInt64) {
    let unlinked: UInt = unsafe raw.load(fromByteOffset: -LLINT_METADATA_LINKING_DATA_SIZE, as: UInt.self)
    let count: UInt32 = llintLoad(unlinked, offset: LLINT_UNLINKED_METADATA_NUM_VALUE_PROFILES)
    if _slowPath((index &- 1) >= count) { Builtin.int_trap() }
    unsafe raw.storeBytes(of: v, toByteOffset: -LLINT_VALUE_PROFILE_SIZE &* (Int(index) &+ 1), as: UInt64.self)
  }

  // Opcode-specific typed metadata views: each producer fixes the opcode ID, entry size, and alignment so
  // PlainField stores/orBits on the returned view cannot confuse metadata layouts or write out of bounds.
  public struct EnumeratorMetadataKind {
    @usableFromInline internal let opcodeID: Int
    @inlinable @inline(always) internal init(_ opcodeID: Int) { self.opcodeID = opcodeID }
    @inline(always) public static var inByVal: Self { Self(44) }
    @inline(always) public static var hasOwnProperty: Self { Self(45) }
    @inline(always) public static var putByVal: Self { Self(46) }
    @inline(always) public static var getByVal: Self { Self(48) }
  }
  public struct ProfileByteMetadataKind {
    @usableFromInline internal let opcodeID: Int
    @inlinable @inline(always) internal init(_ opcodeID: Int) { self.opcodeID = opcodeID }
    @inline(always) public static var jneqPtr: Self { Self(50) }
    @inline(always) public static var iteratorClose: Self { Self(51) }
  }

  @safe @inline(always) public func enumeratorNextMetadata(_ id: UInt32) -> EnumeratorNextMetadataView {
    EnumeratorNextMetadataView(entry(Int(LLINT_OP_ENUMERATOR_NEXT), id, size: LLINT_ENUMERATOR_NEXT_METADATA_SIZE, align: 4).raw)
  }
  @safe @inline(always) public func enumeratorMetadata(_ kind: EnumeratorMetadataKind, _ id: UInt32) -> EnumeratorMetadataView {
    EnumeratorMetadataView(entry(kind.opcodeID, id, size: LLINT_ENUMERATOR_METADATA_SIZE, align: 4).raw)
  }
  @safe @inline(always) public func iteratorNextMetadata(_ id: UInt32) -> IteratorNextMetadataView {
    IteratorNextMetadataView(entry(3, id, size: LLINT_ITERATOR_NEXT_METADATA_SIZE, align: 8).raw)
  }
  @safe @inline(always) public func asyncIteratorNextMetadata(_ id: UInt32) -> AsyncIteratorNextMetadataView {
    AsyncIteratorNextMetadataView(entry(29, id, size: LLINT_ASYNC_ITERATOR_NEXT_METADATA_SIZE, align: 8).raw)
  }
  @safe @inline(always) public func profileByteMetadata(_ kind: ProfileByteMetadataKind, _ id: UInt32) -> ProfileByteMetadataView {
    ProfileByteMetadataView(entry(kind.opcodeID, id, size: 1, align: 1).raw)
  }
}

@safe
public struct EnumeratorNextMetadataView {
  @usableFromInline internal let raw: UInt
  @inlinable @inline(always) internal init(_ raw: UInt) { self.raw = raw }
  @inline(always) public var entry: MetadataEntry { MetadataEntry(raw) }
  @safe @inline(always) public func orSeenModes(_ bits: UInt8) { orBits(MetadataPlainFields.enumeratorNextSeenModes, bits) }
}

@safe
public struct EnumeratorMetadataView {
  @usableFromInline internal let raw: UInt
  @inlinable @inline(always) internal init(_ raw: UInt) { self.raw = raw }
  @safe @inline(always) public func orSeenModes(_ bits: UInt8) { orBits(MetadataPlainFields.enumeratorSeenModes, bits) }
}

@safe
public struct IteratorNextMetadataView {
  @usableFromInline internal let raw: UInt
  @inlinable @inline(always) internal init(_ raw: UInt) { self.raw = raw }
  @inline(always) public var entry: MetadataEntry { MetadataEntry(raw) }
  @safe @inline(always) public func orSeenModes(_ bits: UInt16) { orBits(MetadataPlainFields.iteratorNextSeenModes, bits) }
}

@safe
public struct AsyncIteratorNextMetadataView {
  @usableFromInline internal let raw: UInt
  @inlinable @inline(always) internal init(_ raw: UInt) { self.raw = raw }
  @inline(always) public var entry: MetadataEntry { MetadataEntry(raw) }
  @safe @inline(always) public func orSeenModes(_ bits: UInt16) { orBits(MetadataPlainFields.asyncIteratorNextSeenModes, bits) }
}

@safe
public struct ProfileByteMetadataView {
  @usableFromInline internal let raw: UInt
  @inlinable @inline(always) internal init(_ raw: UInt) { self.raw = raw }
  @safe @inline(always) public func setFlag(_ value: UInt8) { store(MetadataPlainFields.profileByteFlag, value) }
  @safe @inline(always) public func orFlag(_ bits: UInt8) { orBits(MetadataPlainFields.profileByteFlag, bits) }
}

@safe
public struct MetadataEntry {
  public let raw: UInt

  @inlinable @inline(always) internal init(_ raw: UInt) { self.raw = raw }

  @inlinable @inline(always) internal func plus(_ byteOffset: Int) -> MetadataEntry {
    MetadataEntry(raw &+ UInt(bitPattern: byteOffset))
  }

  @inlinable @inline(always) internal func u8(_ offset: Int = 0) -> UInt8 { llintLoad(raw, offset: offset) }
  // Raw-offset stores inside MetadataEntry: fileprivate (only fixed-offset view methods call them) or @unsafe.
  @inlinable @inline(always) internal func setU8(_ offset: Int = 0, _ v: UInt8) { llintStore(raw, offset: offset, v) }
  @inlinable @inline(always) internal func u16(_ offset: Int = 0) -> UInt16 { llintLoad(raw, offset: offset) }
  @inlinable @inline(always) internal func setU16(_ offset: Int = 0, _ v: UInt16) { llintStore(raw, offset: offset, v) }
  @inlinable @inline(always) internal func u32(_ offset: Int = 0) -> UInt32 { llintLoad(raw, offset: offset) }
  @inlinable @inline(always) internal func i32(_ offset: Int = 0) -> Int32 { llintLoad(raw, offset: offset) }
  @inlinable @inline(always) internal func setU32(_ offset: Int = 0, _ v: UInt32) { llintStore(raw, offset: offset, v) }
  @inlinable @inline(always) internal func orU32(_ offset: Int, _ bits: UInt32) {
    llintStore(raw, offset: offset, llintLoad(raw, offset: offset, as: UInt32.self) | bits)
  }
  @inlinable @inline(always) internal func u64(_ offset: Int = 0) -> UInt64 { llintLoad(raw, offset: offset) }
  @unsafe @inline(always) public func setU64(_ offset: Int = 0, _ v: UInt64) { llintStore(raw, offset: offset, v) }
  @inlinable @inline(always) internal func ptrAddress(_ offset: Int = 0) -> UInt { llintLoad(raw, offset: offset) }
  // A scope access's operand: the variable slot its metadata entry points at (the global object's or a symbol
  // table's), read and written through the pointer the entry holds at LLINT_SCOPE_ACCESS_OPERAND. The offset is fixed
  // here, so a caller cannot dereference any other word of the entry.
  @inline(always) public var scopeOperandValue: UInt64 {
    llintLoad(ptrAddress(LLINT_SCOPE_ACCESS_OPERAND))
  }
  // @safe: a JSValue: the views make a cell of one only through @unsafe JSCellView(cell:) / JSCellView(_:_:).
  @safe @inline(always) public func setScopeOperandValue(_ v: UInt64) {
    llintStore(ptrAddress(LLINT_SCOPE_ACCESS_OPERAND), v)
  }
  @inline(always) public func bumpBasicBlockCount() {
    let loc = ptrAddress(0)
    let next: UInt64 = llintLoad(loc, offset: LLINT_BASIC_BLOCK_EXECUTION_COUNT) &+ 1
    llintStore(loc, offset: LLINT_BASIC_BLOCK_EXECUTION_COUNT, next)
  }
  // The scope access's WatchpointSet (LLINT_SCOPE_ACCESS_STRUCTURE_OR_WATCHPOINT) allows a write.
  @inline(always) public var scopeWatchpointAllowsWrite: Bool {
    let setAddr = ptrAddress(LLINT_SCOPE_ACCESS_STRUCTURE_OR_WATCHPOINT)
    return llintWatchpointAllowsWrite(setAddr)
  }
  // @safe on the metadata contract: oldID is the StructureID this entry's metadata holds (put_by_id's old structure),
  // which C++ wrote, and it is decoded as StructureID::decode does (the structure heap's base plus the ID).
  @safe @inline(always) public func structureChainMatches(oldID: UInt32) -> Bool {
    let chainAddr = ptrAddress(LLINT_PUT_BY_ID_STRUCTURE_CHAIN)
    if chainAddr == 0 { return true }
    let structures = swift_llint_structure_base()
    var vectorAddr = StructureChainView(chainAddr).load(StructureChainFields.vector)
    var proto: UInt64 = llintLoad(structures &+ UInt(oldID), offset: LLINT_STRUCTURE_PROTOTYPE_OFFSET)
    while proto != LLINT_JSVALUE_NULL {
      let id = JSCellView(proto).structureID
      if id != llintLoad(vectorAddr, as: UInt32.self) { return false }
      vectorAddr &+= 4
      proto = llintLoad(structures &+ UInt(id), offset: LLINT_STRUCTURE_PROTOTYPE_OFFSET)
    }
    return true
  }
}

@inlinable @inline(always) internal func llintWatchpointAllowsWrite(_ setAddr: UInt) -> Bool {
  if setAddr == 0 { return true }
  let word = unsafe llintRawPtr(setAddr).load(as: UInt64.self)
  if word == LLINT_INLINE_WATCHPOINT_THIN_INVALIDATED { return true }
  if word & 1 != 0 { return false }
  return unsafe llintRawPtr(UInt(word)).load(fromByteOffset: LLINT_WATCHPOINT_SET_STATE, as: UInt8.self) == LLINT_WATCHPOINT_IS_INVALIDATED
}

// MARK: - JSCellView, ButterflyView, StructureView, TypedArray, Enumerator, JSString

@safe
public struct JSCellView {
  public let raw: UInt

  // A cell from a JSValue, checked against the NotCellMask constant: a value without the cell tag traps here, so no
  // caller can turn a number or an immediate into a cell view. Where the caller has just tested the same condition,
  // the compiler drops this one. The check tells a cell from an immediate; it does not prove that the value points to
  // a live cell (any integer below 2^49 with bit 1 clear passes), and a JSValue is a plain integer, so this is
  // @unsafe: the caller writes `unsafe` for a value it read from the interpreter's own frame.
  @unsafe @inline(always) public init(cell value: UInt64) {
    if _slowPath(value & LLINT_JSVALUE_NOT_CELL_MASK != 0) { Builtin.int_trap() }
    self.raw = UInt(value)
  }
  // The same check against the handler's typed NotCellMask argument (the pinned x28, which keeps the mask in a
  // register where the constant would be rematerialized). Still @unsafe because value is a plain integer JSValue.
  @unsafe @inline(always) public init(_ value: UInt64, _ notCellMask: NotCellMask) {
    if _slowPath(value & notCellMask.raw != 0) { Builtin.int_trap() }
    self.raw = UInt(value)
  }
  // Unchecked, views-file only: for values this file has just tested itself.
  @inlinable @inline(always) internal init(_ value: UInt64) { self.raw = UInt(value) }
  // Views-file only: an address becomes a cell view here, from a source whose type says it is a cell (a metadata
  // entry's cached holder, an exception C++ returned). Handlers get cells from JSValues (init(_ value:)).
  @inlinable @inline(always) internal init(address: UInt) { self.raw = address }

  @inline(always) public var cPtr: SwiftLLIntCPtr { SwiftLLIntCPtr(raw: raw) }

  @inline(always) public var structureID: UInt32 {
    load(CellFields.structureIdOffset)
  }
  // @unsafe: the StructureID decides the layout every later access to this cell trusts (inline capacity, property
  // offsets, the butterfly's shape).
  @unsafe @inline(always) public func setStructureID(_ id: UInt32) {
    unsafe store(CellFields.structureIdOffset, id)
  }
  @inline(always) public var indexingTypeAndMisc: UInt8 {
    load(CellFields.indexingTypeAndMiscOffset)
  }
  @inline(always) public var jsType: UInt8 {
    load(CellFields.typeInfoTypeOffset)
  }
  @inline(always) public var typeFlags: UInt8 {
    load(CellFields.typeInfoFlagsOffset)
  }
  @inline(always) public var cellState: UInt8 {
    load(CellFields.cellStateOffset)
  }
  @inline(always) public var isBlackAfterFence: Bool {
    swift_llint_memfence()
    return cellState == 0
  }
  @inline(always) public var structure: StructureView {
    StructureView(swift_llint_structure_base() &+ UInt(structureID))
  }
  @inline(always) public var butterfly: ButterflyView {
    ButterflyView(load(CellFields.jsobjectButterflyOffset))
  }

  // Property access (inline < 64, out-of-line in butterfly >= 64).
  @inlinable @inline(always) internal func propertyPtr(_ offset: Int32) -> UnsafeMutableRawPointer {
    if _fastPath(offset < LLINT_FIRST_OUT_OF_LINE_OFFSET) {
      return unsafe llintMutPtr(raw) + (LLINT_JSOBJECT_INLINE_STORAGE_OFFSET &+ Int(offset) &* 8)
    }
    let bf = unsafe llintMutPtr(raw).load(fromByteOffset: LLINT_JSOBJECT_BUTTERFLY_OFFSET, as: UnsafeMutableRawPointer.self)
    return unsafe bf + (LLINT_BUTTERFLY_OUT_OF_LINE_BASE &- Int(offset) &* 8)
  }
  @inline(always) public func property(_ offset: Int32) -> UInt64 {
    unsafe propertyPtr(offset).load(as: UInt64.self)
  }
  // @safe: a JSValue: the views make a cell of one only through @unsafe JSCellView(cell:) / JSCellView(_:_:); the offset is the metadata contract (an offset the cache recorded).
  @safe @inline(always) public func setProperty(_ offset: Int32, _ v: UInt64) {
    unsafe propertyPtr(offset).storeBytes(of: v, as: UInt64.self)
  }
  @inline(always) public var firstInlineSlot: UInt64 {
    load(CellFields.jsobjectInlineStorageOffset)
  }

  // Scope / Callee / LexicalEnvironment / InternalField / DirectArguments / Exception slots.
  @inline(always) public var calleeScope: UInt64 {
    load(CellFields.jscalleeScope)
  }
  @inline(always) public var nextScope: UInt64 {
    load(CellFields.jsscopeNext)
  }
  @inline(always) public var globalLexicalBindingEpoch: UInt32 {
    load(CellFields.globalObjectLexicalEpoch)
  }
  @inlinable @inline(always) internal var lexicalScopeSize: UInt32 {
    let symTable: UInt = llintLoad(raw, offset: LLINT_SYMBOL_TABLE_OBJECT_TABLE)
    if _slowPath(symTable == 0) { Builtin.int_trap() }
    let maxOffset: UInt32 = llintLoad(symTable, offset: LLINT_SYMBOL_TABLE_MAX_SCOPE_OFFSET)
    return maxOffset &+ 1
  }
  @inline(always) public func lexicalVar(_ index: UInt64) -> UInt64 {
    if _slowPath(index >= UInt64(lexicalScopeSize)) { Builtin.int_trap() }
    return llintLoad(raw, offset: LLINT_LEXICAL_ENV_VARIABLES_OFFSET &+ Int(index) &* 8)
  }
  // @safe: bounds-checked against JSLexicalEnvironment::symbolTable()->scopeSize() (receiver-type contract remains as setProperty).
  @safe @inline(always) public func setLexicalVar(_ index: UInt64, _ v: UInt64) {
    if _slowPath(index >= UInt64(lexicalScopeSize)) { Builtin.int_trap() }
    llintStore(raw, offset: LLINT_LEXICAL_ENV_VARIABLES_OFFSET &+ Int(index) &* 8, v)
  }
  @inlinable @inline(always) internal var cellSize: UInt {
    if raw & UInt(bitPattern: LLINT_PRECISE_ALLOCATION_BIT) != 0 {
      return llintLoad(raw &- UInt(bitPattern: LLINT_PRECISE_ALLOCATION_CELL_SIZE_NEG_OFFSET))
    }
    let blockMask = ~UInt(bitPattern: LLINT_MARKED_BLOCK_SIZE &- 1)
    let handle: UInt = llintLoad(raw & blockMask, offset: LLINT_MARKED_BLOCK_HANDLE_OFFSET)
    let atoms: UInt32 = llintLoad(handle, offset: LLINT_MARKED_BLOCK_HANDLE_ATOMS_PER_CELL)
    return UInt(atoms) &* UInt(bitPattern: LLINT_MARKED_BLOCK_ATOM_SIZE)
  }
  @inline(always) public func internalField(_ index: UInt32) -> UInt64 {
    let end = UInt(bitPattern: LLINT_INTERNAL_FIELD_OBJECT_FIELDS_OFFSET) &+ (UInt(index) &+ 1) &* 8
    if _slowPath(end > cellSize) { Builtin.int_trap() }
    return llintLoad(raw, offset: LLINT_INTERNAL_FIELD_OBJECT_FIELDS_OFFSET &+ 8 &* Int(index))
  }
  // @safe: bounds-checked against the cell's allocation size (receiver-type contract remains as setProperty).
  @safe @inline(always) public func setInternalField(_ index: UInt32, _ v: UInt64) {
    let end = UInt(bitPattern: LLINT_INTERNAL_FIELD_OBJECT_FIELDS_OFFSET) &+ (UInt(index) &+ 1) &* 8
    if _slowPath(end > cellSize) { Builtin.int_trap() }
    llintStore(raw, offset: LLINT_INTERNAL_FIELD_OBJECT_FIELDS_OFFSET &+ 8 &* Int(index), v)
  }
  @inlinable @inline(always) internal var directArgumentsCapacity: UInt32 {
    Swift.max(load(CellFields.directArgumentsLength), load(CellFields.directArgumentsMinCapacity))
  }
  // DirectArguments::canAccessIndexQuickly + getIndexQuickly: index < m_length with no overridden
  // (mapped) arguments; nil otherwise.
  @inline(always) public func directArgumentIfQuick(_ index: UInt32) -> UInt64? {
    let length = load(CellFields.directArgumentsLength)
    let mapped = load(CellFields.directArgumentsMapped)
    guard index < length, mapped == 0 else { return nil }
    return directArgument(index)
  }
  @inline(always) public func directArgument(_ index: UInt32) -> UInt64 {
    if _slowPath(index >= directArgumentsCapacity) { Builtin.int_trap() }
    return llintLoad(raw, offset: LLINT_DIRECT_ARGUMENTS_STORAGE_OFFSET &+ 8 &* Int(index))
  }
  // @safe: bounds-checked against DirectArguments::internalCapacity (max(m_length, m_minCapacity)).
  @safe @inline(always) public func setDirectArgument(_ index: UInt32, _ v: UInt64) {
    if _slowPath(index >= directArgumentsCapacity) { Builtin.int_trap() }
    llintStore(raw, offset: LLINT_DIRECT_ARGUMENTS_STORAGE_OFFSET &+ 8 &* Int(index), v)
  }
  @inline(always) public var exceptionValue: UInt64 {
    load(CellFields.exceptionValueOffset)
  }

  // TypedArray accessors (bounds-checked against typedArrayLength, primitive-caged vector).
  @inline(always) public var typedArrayMode: UInt8 {
    load(CellFields.typedArrayModeOffset)
  }
  @inline(always) public var typedArrayLength: UInt64 {
    load(CellFields.typedArrayLengthOffset)
  }
  // @unsafe: the span is read in elements of the caller's `kind`, which must be this array's own type.
  @unsafe @inline(always) public func typedArrayLoad(kind: UInt8, index: UInt32, numberTag: UInt64) -> UInt64 {
    guard kind <= LLINT_TA_KIND_FLOAT64, kind != LLINT_TA_KIND_FLOAT16,
          typedArrayMode & LLINT_TYPED_ARRAY_RESIZABLE_MASK == 0 else { return 0 }
    let i = Int(Int32(bitPattern: index))
    let n = Int(bitPattern: UInt(typedArrayLength))
    guard i >= 0, i < n else { return 0 }
    let vec = unsafe cagedStorage(at: CellFields.typedArrayVector, count: n)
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
  // @unsafe, as typedArrayLoad: it checks the index against the typed array's length, but in elements of the
  // caller's `kind`, which must be this array's own type (an Int8 array's length read as Float64 elements reaches
  // eight times past its end).
  @unsafe @inline(always) public func typedArrayStoreNumber(kind: UInt8, index: UInt32, rawVal: UInt64, numberTag: UInt64) -> Bool {
    guard kind <= LLINT_TA_KIND_FLOAT64, kind != LLINT_TA_KIND_FLOAT16,
          rawVal & numberTag != 0,
          typedArrayMode & LLINT_TYPED_ARRAY_RESIZABLE_MASK == 0 else { return false }
    let i = Int(Int32(bitPattern: index))
    let n = Int(bitPattern: UInt(typedArrayLength))
    guard i >= 0, i < n else { return false }
    let vec = unsafe cagedStorage(at: CellFields.typedArrayVector, count: n)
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
  @inline(always) public var enumeratorStructureIDForNames: UInt32 {
    load(CellFields.enumeratorStructureIdNamesOffset)
  }
  @inline(always) public var enumeratorStructureIDAndOffsets: UInt32 {
    load(CellFields.enumeratorStructureIdAndOffsets)
  }
  @inline(always) public var enumeratorEndPropertyIndex: UInt32 {
    load(CellFields.enumeratorEndPropertyIndexOffset)
  }
  @inline(always) public var enumeratorIndexedLength: UInt32 {
    load(CellFields.enumeratorIndexedLength)
  }
  @inline(always) public var enumeratorSizeOfPropertyNames: UInt32 {
    load(CellFields.enumeratorEndGenericIndex)
  }
  @inline(always) public var enumeratorInlineCapacity: UInt32 {
    load(CellFields.enumeratorInlineCapacityOffset)
  }
  // `end` bounds the span: @unsafe (the caller reads it from this enumerator).
  @unsafe @inline(always) public func enumeratorName(at index: UInt32, end: UInt32) -> UInt64 {
    let names: UInt = llintLoad(raw, offset: LLINT_ENUMERATOR_PROPERTY_NAMES_OFFSET)
    let spn: Span<UInt64> = llintSpan(names, count: Int(end))
    return spn[Int(index)]
  }
  @inlinable @inline(always) internal func enumeratorSlotPtr(enumerator: JSCellView, index: UInt64) -> UnsafeMutableRawPointer {
    let i = UInt32(truncatingIfNeeded: index)
    let cap = enumerator.enumeratorInlineCapacity
    if i < cap {
      return unsafe llintMutPtr(raw) + (LLINT_JSOBJECT_INLINE_STORAGE_OFFSET &+ Int(i) &* 8)
    }
    let bf = unsafe llintMutPtr(raw).load(fromByteOffset: LLINT_JSOBJECT_BUTTERFLY_OFFSET, as: UnsafeMutableRawPointer.self)
    return unsafe bf + (LLINT_BUTTERFLY_FIRST_OUT_OF_LINE_OFFSET &- Int(Int32(bitPattern: i &- cap)) &* 8)
  }
  @inline(always) public func enumeratorGet(enumerator: JSCellView, index: UInt64) -> UInt64 {
    unsafe enumeratorSlotPtr(enumerator: enumerator, index: index).load(as: UInt64.self)
  }
  // @safe: as setProperty.
  @safe @inline(always) public func enumeratorPut(enumerator: JSCellView, index: UInt64, _ v: UInt64) {
    unsafe enumeratorSlotPtr(enumerator: enumerator, index: index).storeBytes(of: v, as: UInt64.self)
  }

  // JSString::length() (concurrency-safe: rope CompactFibers::m_length vs StringImpl::m_length, <= JSString::MaxLength).
  // Uses @inline(never) cold rope helper so LLVM keeps 3-cycle [cell+8] -> [impl+4] base forwarding instead of CSEL on load address.
  @inline(always) public var jsStringLengthInline: UInt32 {
    let fiber = load(CellFields.jsstringFiberOffset)
    if _slowPath(fiber & LLINT_JSSTRING_IS_ROPE_MASK != 0) {
      return load(CellFields.jsropestringLengthOffset)
    }
    return StringImplView(fiber).load(StringImplFields.lengthOffset)
  }

  // Memory-safe JSString value equality via RawSpan / Span (returns nil only on equal-length non-empty ropes).
  // code-unit order of two resolved strings (the relational operators on strings: jsLess's
  // codePointCompareLessThan), as -1 / 0 / 1; nil for a rope (the C++ slow path resolves it).
  @inline(always) public func stringCompare(_ other: JSCellView) -> Int? {
    let fiberA = load(CellFields.jsstringFiberOffset)
    let fiberB = other.load(CellFields.jsstringFiberOffset)
    guard (fiberA | fiberB) & LLINT_JSSTRING_IS_ROPE_MASK == 0 else { return nil }
    if fiberA == fiberB { return 0 }
    let implA = StringImplView(fiberA), implB = StringImplView(fiberB)
    let lenA = implA.length, lenB = implB.length
    let is8A = implA.is8Bit, is8B = implB.is8Bit
    let n = Swift.min(lenA, lenB)
    let cA = unsafe implA.characters(count: lenA), cB = unsafe implB.characters(count: lenB)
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

  @inline(always) public func stringEqual(_ other: JSCellView) -> Bool? {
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
    let cA = unsafe implA.characters(count: n), cB = unsafe implB.characters(count: n)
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
  @inline(always) public func fastStringChar(at index: UInt32) -> UInt32? {
    let fiber = load(CellFields.jsstringFiberOffset)
    guard fiber & 1 == 0 else { return nil }
    let i = Int(index)
    let len = Int(StringImplView(fiber).load(StringImplFields.lengthOffset))
    guard i < len else { return nil }
    let chars = unsafe StringImplView(fiber).characters(count: len)
    if StringImplView(fiber).is8Bit {
      return UInt32(chars.span(of: UInt8.self)[i])
    }
    let ch = UInt32(chars.span(of: UInt16.self)[i])
    return ch <= 0xff ? ch : nil
  }

  // switch_char: .rope1 (needs slow path), .notSingleChar (fallThrough), .char(UInt32)
  @inline(always) public func switchCharInspect() -> (isRopeLen1: Bool, singleChar: UInt32?) {
    let fiber = load(CellFields.jsstringFiberOffset)
    if fiber & 1 != 0 {
      let ropeLen = load(CellFields.jsropestringLengthOffset)
      return (ropeLen == 1, nil)
    }
    guard (StringImplView(fiber).load(StringImplFields.lengthOffset)) == 1 else {
      return (false, nil)
    }
    let chars = unsafe StringImplView(fiber).characters(count: 1)
    let ch = StringImplView(fiber).is8Bit ? UInt32(chars.span(of: UInt8.self)[0]) : UInt32(chars.span(of: UInt16.self)[0])
    return (false, ch)
  }
}

@safe
public struct ButterflyView {
  @usableFromInline internal let raw: UInt
  @inlinable @inline(always) internal init(_ raw: UInt) { self.raw = raw }

  @inline(always) public var publicLength: UInt32 {
    load(ButterflyFields.publicLengthOffset)
  }
  @inline(always) public var publicLengthInt32: Int32 {
    load(ButterflyFields.publicLengthOffsetInt32)
  }
  // The length bounds every element read (wordIfInLength, checkedContiguousLoad, ...): @unsafe.
  @unsafe @inline(always) public func setPublicLength(_ len: UInt32) {
    unsafe store(ButterflyFields.publicLengthOffset, len)
  }
  @inline(always) public var vectorLength: UInt32 {
    load(ButterflyFields.vectorLengthOffset)
  }
  @inline(always) public func bumpArrayStorageNumValues() {
    unsafe store(ButterflyFields.arrayStorageNumValues, load(ButterflyFields.arrayStorageNumValues) &+ 1)
  }

  // Single-check Span / MutableSpan element accessors (proves i < len once in Int so LLVM drops the trap check).
  // the raw word at index < publicLength (a hole is 0 for Int32 / Contiguous, PNaN bits for Double).
  @inline(always) public func wordIfInLength(_ index: UInt32) -> UInt64? {
    let i = Int(index)
    let len = Int(publicLength)
    guard i < len else { return nil }
    let spn = unsafe inlineStorage(at: ButterflyFields.indexed, count: len).span(of: UInt64.self)
    return spn[i]
  }
  @inline(always) public func checkedContiguousLoad(_ index: UInt32) -> UInt64? {
    let i = Int(index)
    let len = Int(publicLength)
    guard i < len else { return nil }
    let spn = unsafe inlineStorage(at: ButterflyFields.indexed, count: len).span(of: UInt64.self)
    return spn[i]
  }
  // The four element accessors below take the bound from the caller (a length it has just read and compared): @unsafe.
  @unsafe @inline(always) public func setContiguousElement(at i: Int, limit len: Int, _ v: UInt64) {
    var spn = unsafe inlineStorage(at: ButterflyFields.indexed, count: len).mutableSpan(of: UInt64.self)
    spn[i] = v
  }
  @inline(always) public func checkedDoubleLoad(_ index: UInt32) -> Double? {
    let i = Int(index)
    let len = Int(publicLength)
    guard i < len else { return nil }
    let spn = unsafe inlineStorage(at: ButterflyFields.indexed, count: len).span(of: Double.self)
    return spn[i]
  }
  @unsafe @inline(always) public func setDoubleElement(at i: Int, limit len: Int, _ d: Double) {
    var spn = unsafe inlineStorage(at: ButterflyFields.indexed, count: len).mutableSpan(of: Double.self)
    spn[i] = d
  }
  @inline(always) public func checkedArrayStorageLoad(_ index: UInt32) -> UInt64? {
    let i = Int(index)
    let len = Int(vectorLength)
    guard i < len else { return nil }
    let spn = unsafe inlineStorage(at: ButterflyFields.arrayStorageVector, count: len).span(of: UInt64.self)
    return spn[i]
  }
  @unsafe @inline(always) public func arrayStorageElement(at i: Int, vectorLen len: Int) -> UInt64 {
    let spn = unsafe inlineStorage(at: ButterflyFields.arrayStorageVector, count: len).span(of: UInt64.self)
    return spn[i]
  }
  @unsafe @inline(always) public func setArrayStorageElement(at i: Int, vectorLen len: Int, _ v: UInt64) {
    var spn = unsafe inlineStorage(at: ButterflyFields.arrayStorageVector, count: len).mutableSpan(of: UInt64.self)
    spn[i] = v
  }
}

// A property key's uid as the megamorphic caches and property tables hold it: a UniquedStringImpl* (an atom's StringImpl
// or a Symbol's SymbolImpl). Only this file makes one, each from a source that is one: UnlinkedCodeBlock's identifier
// vector (bounds-checked), a resolved atom JSString's fiber, a Symbol's SymbolImpl, VM::propertyNames. So the caches can
// read its StringImpl header (StringImplView(uid.raw)) without the caller vouching for an integer.
@safe
public struct PropertyUID {
  public let raw: UInt
  @inlinable @inline(always) internal init(_ raw: UInt) { self.raw = raw }
  @inline(always) public static func == (a: PropertyUID, b: PropertyUID) -> Bool { a.raw == b.raw }
  @inline(always) public static func != (a: PropertyUID, b: PropertyUID) -> Bool { a.raw != b.raw }
}

@safe
// A WTF::StringImpl (a resolved JSString's fiber, an atom / symbol uid): its header fields only, through
// StringImplFields. The address comes from a JSString fiber that is not a rope, or from a uid the caller holds.
public struct StringImplView {
  @usableFromInline internal let raw: UInt
  @inlinable @inline(always) internal init(_ raw: UInt) { self.raw = raw }

  @inline(always) public var length: Int { Int(load(StringImplFields.lengthOffset)) }
  @inline(always) public var is8Bit: Bool { load(StringImplFields.flagsOffset) & LLINT_STRING_IMPL_FLAG_8BIT != 0 }
  // The characters. `count` is this StringImpl's length as the caller already read it (`length`, or a length it has
  // compared equal to this one); passing it in rather than reloading it lets the compiler drop the bounds checks the
  // caller's own comparisons imply. Read `.span(of: UInt8.self)` when `is8Bit`, else `.span(of: UInt16.self)`.
  // @unsafe: the span is as long as the caller's count.
  @unsafe @inline(always) public func characters(count: Int) -> OwnedStorage<StringImplView> { unsafe storage(at: StringImplFields.data, count: count) }
}

// A StructureRareData (a Structure's previousOrRareData when it is rare data) and a StructureChain (a structure's
// cached prototype chain): the one field each is read for.
// C++ records the interpreter's entry and call paths read: a VMEntryRecord (below the entry frame), a ProtoCallFrame
// (vmEntryToJavaScript's argument), a CallLinkInfo, and one slot of a polymorphic call stub's trailing data.
public struct VMEntryRecordView {
  @usableFromInline internal let raw: UInt
  @inlinable @inline(always) internal init(_ raw: UInt) { self.raw = raw }
}
public struct ProtoCallFrameView {
  @usableFromInline internal let raw: UInt
  @inlinable @inline(always) internal init(_ raw: UInt) { self.raw = raw }
}
@safe
public struct CallLinkInfoView {
  public let raw: UInt
  @inlinable @inline(always) internal init(_ raw: UInt) { self.raw = raw }
  @inline(always) public var callee: UInt { load(CallLinkInfoFields.callee) }
}
public struct CallSlotView {
  @usableFromInline internal let raw: UInt
  @inlinable @inline(always) internal init(_ raw: UInt) { self.raw = raw }
}

// VM::propertyNames (CommonIdentifiers): the identifiers the interpreter compares uids against.
public struct CommonIdentifiersView {
  @usableFromInline internal let raw: UInt
  @inlinable @inline(always) internal init(_ raw: UInt) { self.raw = raw }
}

// Tooling logs the interpreter appends to: the type profiler's log and its entries, ShadowChicken's log and its packets.
public struct TypeProfilerLogView {
  @usableFromInline internal let raw: UInt
  @inlinable @inline(always) internal init(_ raw: UInt) { self.raw = raw }
}
public struct TypeProfilerEntryView {
  @usableFromInline internal let raw: UInt
  @inlinable @inline(always) internal init(_ raw: UInt) { self.raw = raw }
}
public struct ShadowChickenView {
  @usableFromInline internal let raw: UInt
  @inlinable @inline(always) internal init(_ raw: UInt) { self.raw = raw }
}
public struct ShadowChickenPacketView {
  @usableFromInline internal let raw: UInt
  @inlinable @inline(always) internal init(_ raw: UInt) { self.raw = raw }
}

public struct StructureRareDataView {
  @usableFromInline internal let raw: UInt
  @inlinable @inline(always) internal init(_ raw: UInt) { self.raw = raw }
}
public struct StructureChainView {
  @usableFromInline internal let raw: UInt
  @inlinable @inline(always) internal init(_ raw: UInt) { self.raw = raw }
}

public struct StructureView {
  @usableFromInline internal let raw: UInt
  @inlinable @inline(always) internal init(_ raw: UInt) { self.raw = raw }

  @inline(always) public var realmAddress: UInt {
    load(StructureFields.realmOffset)
  }
  @inline(always) public var prototype: UInt64 {
    load(StructureFields.prototypeOffset)
  }
  @inline(always) public var bitField: UInt32 {
    load(StructureFields.bitFieldOffset)
  }
  // @safe: the cell is Structure::m_previousOrRareData, which only C++ writes (a Structure has no JSValue slot a view setter writes).
  @safe @inline(always) public var cachedPropertyNameEnumerator: UInt64? {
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
public struct GlobalObjectView {
  public let raw: UInt
  @inlinable @inline(always) internal init(_ raw: UInt) { self.raw = raw }

  @inline(always) public var asCell: JSCellView { JSCellView(address: raw) }
  @inline(always) public var vm: VMView {
    VMView(load(GlobalObjectFields.vm))
  }
  @inline(always) public var globalThis: UInt {
    load(GlobalObjectFields.globalThis)
  }
  // @safe: JSGlobalObject::m_globalLexicalEnvironment, which only C++ writes (no property, internal field or lexical variable).
  @safe @inline(always) public var globalLexicalEnvironment: JSCellView {
    JSCellView(address: load(GlobalObjectFields.lexicalEnv))
  }
  @inline(always) public var hasInstanceSymbolFunction: UInt64 {
    load(GlobalObjectFields.hasInstanceFn)
  }
  @inline(always) public var varInjectionIntact: Bool {
    let set = unsafe load(GlobalObjectFields.varInjectionWatchpoint)
    return (unsafe set.load(fromByteOffset: LLINT_WATCHPOINT_SET_STATE, as: UInt8.self)) != LLINT_WATCHPOINT_IS_INVALIDATED
  }
  @inline(always) public var varReadOnlyInvalidated: Bool {
    let set = unsafe load(GlobalObjectFields.varReadonlyWatchpoint)
    return (unsafe set.load(fromByteOffset: LLINT_WATCHPOINT_SET_STATE, as: UInt8.self)) == LLINT_WATCHPOINT_IS_INVALIDATED
  }
  // JSGlobalObject::arrayPrototypeChainIsSane() and isOriginalArrayStructure for a non-copy-on-write array.
  // JSGlobalObject::m_objectPrototype.
  @inline(always) public var objectPrototype: UInt64 {
    load(GlobalObjectFields.objectPrototype)
  }
  // JSObject::toPrimitive (no preferred type) of a StringObject when it is the wrapped JSString: the cell has this
  // global object's original StringObject structure (String.prototype as its prototype, no own properties), Symbol.
  // toPrimitive is absent from String.prototype and Object.prototype (stringSymbolToPrimitiveWatchpointSet) and
  // String.prototype.valueOf is unchanged (stringValueOfWatchpointSet), so ordinaryToPrimitive's valueOf call returns
  // the internal value. nil for anything else.
  @inline(always) public func stringObjectPrimitive(_ cell: JSCellView) -> UInt64? {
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
  @inline(always) public var arrayPrototypeChainIsSane: Bool {
    !llintWatchpointAllowsWrite(raw &+ UInt(bitPattern: LLINT_GLOBAL_OBJECT_ARRAY_PROTO_SANE_WATCHPOINT))
  }
  // arrayIndexFromIndexingType: copy-on-write shapes have their own entries after SlowPutArrayStorage's.
  // JSArray::definitelyNegativeOneMiss's fast case for an array of this global object: the array prototype chain is
  // sane, "-1" is absent from Array.prototype and Object.prototype (arrayNegativeOneWatchpointSet), and the array has
  // an original array structure (no own "-1"). arr[-1] is then undefined.
  @inline(always) public func definitelyNegativeOneMiss(_ array: JSCellView) -> Bool {
    arrayPrototypeChainIsSane
      && !llintWatchpointAllowsWrite(raw &+ UInt(bitPattern: LLINT_GLOBAL_OBJECT_ARRAY_NEG_ONE_WATCHPOINT))
      && isOriginalArrayStructure(array.structureID, indexing: array.indexingTypeAndMisc)
  }

  @inline(always) public func isOriginalArrayStructure(_ structureID: UInt32, indexing: UInt8) -> Bool {
    let ids: Span<UInt32> = llintSpan(raw &+ UInt(bitPattern: LLINT_GLOBAL_OBJECT_ORIGINAL_ARRAY_STRUCTURES),
                                      count: Int(LLINT_NUMBER_OF_ARRAY_INDEXING_MODES))
    let shape = indexing & LLINT_INDEXING_SHAPE_MASK
    let index = indexing & LLINT_INDEXING_COPY_ON_WRITE != 0
      ? (shape &- LLINT_INDEXING_UNDECIDED_SHAPE &+ LLINT_INDEXING_SLOW_PUT_ARRAY_STORAGE_SHAPE) >> LLINT_INDEXING_SHAPE_SHIFT
      : shape >> LLINT_INDEXING_SHAPE_SHIFT
    return ids[Int(index)] == structureID
  }

  // The prototype JSValue::synthesizePrototype gives a number or boolean base: the stored prototype of the
  // NumberObject / BooleanObject structure (a LazyClassStructure: its structure LazyProperty first, tag bit 1 while
  // uninitialized). nil before initialization.
  // @safe: the prototype of a structure the global object holds (Structure::m_prototype), which only C++ writes; its tag is checked.
  @safe @inline(always) public func wrapperPrototype(boolean: Bool) -> JSCellView? {
    let lazy: UInt = llintLoad(raw, offset: boolean ? LLINT_GLOBAL_OBJECT_BOOLEAN_OBJECT_STRUCTURE : LLINT_GLOBAL_OBJECT_NUMBER_OBJECT_STRUCTURE)
    guard lazy & 3 == 0, lazy != 0 else { return nil }
    let proto = StructureView(lazy).prototype
    guard proto != 0, proto & LLINT_JSVALUE_NOT_CELL_MASK == 0 else { return nil }
    return JSCellView(address: UInt(proto))
  }

  // m_originalArrayStructureForIndexingShape[arrayIndexFromIndexingType(indexing)].
  @inline(always) public func originalArrayStructureID(forIndexing indexing: UInt8) -> UInt32 {
    let ids: Span<UInt32> = llintSpan(raw &+ UInt(bitPattern: LLINT_GLOBAL_OBJECT_ORIGINAL_ARRAY_STRUCTURES),
                                      count: Int(LLINT_NUMBER_OF_ARRAY_INDEXING_MODES))
    let shape = indexing & LLINT_INDEXING_SHAPE_MASK
    let index = indexing & LLINT_INDEXING_COPY_ON_WRITE != 0
      ? (shape &- LLINT_INDEXING_UNDECIDED_SHAPE &+ LLINT_INDEXING_SLOW_PUT_ARRAY_STORAGE_SHAPE) >> LLINT_INDEXING_SHAPE_SHIFT
      : shape >> LLINT_INDEXING_SHAPE_SHIFT
    return ids[Int(index)]
  }

  @inline(always) public func iteratorProtocolInvalidated(fastString: Bool) -> Bool {
    let off = fastString ? LLINT_GLOBAL_OBJECT_STRING_ITER_WATCHPOINT : LLINT_GLOBAL_OBJECT_ARRAY_ITER_WATCHPOINT
    return llintWatchpointAllowsWrite(raw &+ UInt(bitPattern: off))
  }
}

@safe
// VM::m_megamorphicCache once created (the LazyUniqueRef's tag bits clear): its epoch and its inline entry arrays,
// which are read only through bounded spans of their own declared sizes.
public struct MegamorphicCacheView {
  @usableFromInline internal let raw: UInt
  @inlinable @inline(always) internal init(_ raw: UInt) { self.raw = raw }
}

public struct VMView {
  public let raw: UInt
  @inlinable @inline(always) internal init(_ raw: UInt) { self.raw = raw }

  // one of VM::smallStrings' JSString* (the offset is one of the LLINT_VM_SMALL_STRING_* facts).
  @inline(always) public func smallString(at offset: Int) -> UInt64 {
    llintLoad(raw, offset: offset)
  }

  // Heap::m_mutatorShouldBeFenced (AssemblyHelpers::jumpIfMutatorFenceNotNeeded).
  @inline(always) public var mutatorShouldBeFenced: Bool {
    load(VMFields.mutatorShouldBeFenced) != 0
  }

  // probe VM::m_megamorphicCache's store cache (AssemblyHelpers::storeMegamorphicProperty) for (base's
  // structure, uid). Returns the structure to store and the property offset for a current entry that does not
  // reallocate (new == old: a replace) or does (`reallocating`), nil otherwise. Each StoreEntry is 3 words: uid; old | new << 32;
  // epoch | offset << 16 | reallocating << 32.
  @inline(always) public func megamorphicStoreTarget(_ base: JSCellView, _ uid: PropertyUID) -> (newStructureID: UInt32, offset: Int32, reallocating: Bool)? {
    let uid = uid.raw
    let tagged = load(VMFields.megamorphicCache)
    guard tagged & 3 == 0, tagged != 0 else { return nil }
    let cache = MegamorphicCacheView(tagged)
    let epoch = UInt64(cache.load(MegamorphicCacheFields.epoch))
    let sid = base.structureID
    let hash = StringImplView(uid).load(StringImplFields.hashAndFlags) &>> LLINT_STRING_IMPL_FLAG_COUNT
    let words = Int(LLINT_MEGAMORPHIC_STORE_ENTRY_SIZE / 8)
    let primary = unsafe cache.inlineStorage(at: MegamorphicCacheFields.storePrimary, count: Int(LLINT_MEGAMORPHIC_STORE_PRIMARY_SIZE) &* words).span(of: UInt64.self)
    let p = Int((((sid &>> LLINT_MEGAMORPHIC_HASH_SHIFT1) ^ (sid &>> LLINT_MEGAMORPHIC_HASH_SHIFT4)) &+ hash)
                & (LLINT_MEGAMORPHIC_STORE_PRIMARY_SIZE &- 1)) &* words
    var ids = primary[p &+ 1]
    var info: UInt64
    if _fastPath(UInt32(truncatingIfNeeded: ids) == sid && primary[p] == UInt64(uid)) {
      info = primary[p &+ 2]
    } else {
      let secondary = unsafe cache.inlineStorage(at: MegamorphicCacheFields.storeSecondary, count: Int(LLINT_MEGAMORPHIC_STORE_SECONDARY_SIZE) &* words).span(of: UInt64.self)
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
  @inline(always) public var lengthUID: PropertyUID {
    let names = load(VMFields.propertyNames)
    return PropertyUID(CommonIdentifiersView(names).load(CommonIdentifiersFields.length))
  }

  // vm.propertyNames->hasInstanceSymbol's SymbolImpl.
  @inline(always) public var hasInstanceUID: PropertyUID {
    let names = load(VMFields.propertyNames)
    return PropertyUID(CommonIdentifiersView(names).load(CommonIdentifiersFields.hasInstance))
  }

  // vm.propertyNames->lastIndex's StringImpl.
  @inline(always) public var lastIndexUID: PropertyUID {
    let names = load(VMFields.propertyNames)
    return PropertyUID(CommonIdentifiersView(names).load(CommonIdentifiersFields.lastIndex))
  }

  // The getter cache (MegamorphicCache::GetterEntry = LoadEntry, filled with initAsGetterHit for a cacheable JS getter):
  // the holder of (base's structure, uid)'s GetterSetter and its offset, or nil for no current entry. Same hashes and
  // layout as the load cache.
  // @safe: the holder is a MegamorphicCache entry (malloced, not a cell), which only C++ and the JIT write.
  @safe @inline(always) public func megamorphicGetter(_ base: JSCellView, _ uid: PropertyUID) -> (holder: JSCellView, offset: Int32)? {
    let uid = uid.raw
    let tagged = load(VMFields.megamorphicCache)
    guard tagged & 3 == 0, tagged != 0 else { return nil }
    let cache = MegamorphicCacheView(tagged)
    let epoch = UInt64(cache.load(MegamorphicCacheFields.epoch))
    let sid = base.structureID
    let hash = StringImplView(uid).load(StringImplFields.hashAndFlags) &>> LLINT_STRING_IMPL_FLAG_COUNT
    let words = Int(LLINT_MEGAMORPHIC_LOAD_ENTRY_SIZE / 8)
    let primary = unsafe cache.inlineStorage(at: MegamorphicCacheFields.getterPrimary, count: Int(LLINT_MEGAMORPHIC_GETTER_PRIMARY_SIZE) &* words).span(of: UInt64.self)
    let p = Int((((sid &>> LLINT_MEGAMORPHIC_HASH_SHIFT1) ^ (sid &>> LLINT_MEGAMORPHIC_HASH_SHIFT2)) &+ hash)
                & (LLINT_MEGAMORPHIC_GETTER_PRIMARY_SIZE &- 1)) &* words
    var key = primary[p &+ 1]
    var holder: UInt64
    if UInt32(truncatingIfNeeded: key) == sid && primary[p] == UInt64(uid) {
      holder = primary[p &+ 2]
    } else {
      let secondary = unsafe cache.inlineStorage(at: MegamorphicCacheFields.getterSecondary, count: Int(LLINT_MEGAMORPHIC_GETTER_SECONDARY_SIZE) &* words).span(of: UInt64.self)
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
  @inline(always) public func megamorphicHas(_ base: JSCellView, _ uid: PropertyUID) -> Bool? {
    let uid = uid.raw
    let tagged = load(VMFields.megamorphicCache)
    guard tagged & 3 == 0, tagged != 0 else { return nil }
    let cache = MegamorphicCacheView(tagged)
    let epoch = UInt64(cache.load(MegamorphicCacheFields.epoch))
    let sid = base.structureID
    let hash = StringImplView(uid).load(StringImplFields.hashAndFlags) &>> LLINT_STRING_IMPL_FLAG_COUNT
    let words = Int(LLINT_MEGAMORPHIC_HAS_ENTRY_SIZE / 8)
    let primary = unsafe cache.inlineStorage(at: MegamorphicCacheFields.hasPrimary, count: Int(LLINT_MEGAMORPHIC_HAS_PRIMARY_SIZE) &* words).span(of: UInt64.self)
    let p = Int((((sid &>> LLINT_MEGAMORPHIC_HASH_SHIFT1) ^ (sid &>> LLINT_MEGAMORPHIC_HASH_SHIFT6)) &+ hash)
                & (LLINT_MEGAMORPHIC_HAS_PRIMARY_SIZE &- 1)) &* words
    var info = primary[p &+ 1]
    if !(_fastPath(UInt32(truncatingIfNeeded: info) == sid && primary[p] == UInt64(uid))) {
      let secondary = unsafe cache.inlineStorage(at: MegamorphicCacheFields.hasSecondary, count: Int(LLINT_MEGAMORPHIC_HAS_SECONDARY_SIZE) &* words).span(of: UInt64.self)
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
  @inline(always) public func megamorphicLoad(_ base: JSCellView, _ uid: PropertyUID) -> UInt64? {
    megamorphicLoadEntry(base, uid)?.value
  }
  // megamorphicLoad with what the entry said: the property offset and whether its holder is the base itself.
  // @safe: as megamorphicGetter (a MegamorphicCache entry's holder).
  @safe @inline(always) public func megamorphicLoadEntry(_ base: JSCellView, _ uid: PropertyUID) -> (value: UInt64, offset: Int32, own: Bool)? {
    let uid = uid.raw
    let tagged = load(VMFields.megamorphicCache)
    guard tagged & 3 == 0, tagged != 0 else { return nil }  // LazyUniqueRef: low bits tag an uncreated cache
    let cache = MegamorphicCacheView(tagged)
    let epoch = UInt64(cache.load(MegamorphicCacheFields.epoch))
    let sid = base.structureID
    let hash = StringImplView(uid).load(StringImplFields.hashAndFlags) &>> LLINT_STRING_IMPL_FLAG_COUNT
    let words = Int(LLINT_MEGAMORPHIC_LOAD_ENTRY_SIZE / 8)
    let primary = unsafe cache.inlineStorage(at: MegamorphicCacheFields.loadPrimary, count: Int(LLINT_MEGAMORPHIC_LOAD_PRIMARY_SIZE) &* words).span(of: UInt64.self)
    let p = Int((((sid &>> LLINT_MEGAMORPHIC_HASH_SHIFT1) ^ (sid &>> LLINT_MEGAMORPHIC_HASH_SHIFT2)) &+ hash)
                & (LLINT_MEGAMORPHIC_LOAD_PRIMARY_SIZE &- 1)) &* words
    var key = primary[p &+ 1]
    var holder: UInt64
    if _fastPath(UInt32(truncatingIfNeeded: key) == sid && primary[p] == UInt64(uid)) {
      holder = primary[p &+ 2]
    } else {
      let secondary = unsafe cache.inlineStorage(at: MegamorphicCacheFields.loadSecondary, count: Int(LLINT_MEGAMORPHIC_LOAD_SECONDARY_SIZE) &* words).span(of: UInt64.self)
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

  @inline(always) public var cPtr: SwiftLLIntCPtr { SwiftLLIntCPtr(raw: raw) }

  @inline(always) public var hasException: Bool {
    load(VMFields.exception) != 0
  }
  @inline(always) public var trapBits: UInt32 {
    load(VMFields.trapsBits)
  }
  @inline(always) public var heapBarrierThreshold: UInt32 {
    load(VMFields.heapBarrierThreshold)
  }
  @inline(always) public var trapAwareSoftStackLimit: UInt {
    load(VMFields.trapAwareSoftStackLimit)
  }
  @inline(always) public var softStackLimit: UInt {
    load(VMFields.softStackLimit)
  }
  @inline(always) public var fastArraySentinel: UInt64 {
    load(VMFields.fastArraySentinel)
  }
  @inline(always) public var fastStringSentinel: UInt64 {
    load(VMFields.fastStringSentinel)
  }
  @inline(always) public func singleCharString(_ ch: UInt32) -> UInt64 {
    unsafe inlineStorage(at: VMFields.singleCharStrings, count: 256).span(of: UInt64.self)[Int(ch)]
  }
  @inline(always) public var topCallFrame: UInt {
    load(VMFields.topCallFrame)
  }
  // @unsafe, as setTopEntryFrame: C++ walks the stack from these.
  @unsafe @inline(always) public func setTopCallFrame(_ addr: UInt) {
    unsafe store(VMFields.topCallFrame, addr)
  }
  @inline(always) public var topEntryFrame: UInt {
    load(VMFields.topEntryFrame)
  }
  @unsafe @inline(always) public func setTopEntryFrame(_ addr: UInt) {
    unsafe store(VMFields.topEntryFrame, addr)
  }
  @inline(always) public var encodedHostCallReturnValue: UInt {
    load(VMFields.encodedHostCallReturnValue)
  }
  @inline(always) public func takeCallFrameForCatch() -> CallFrame {
    let addr = load(VMFields.callFrameForCatch)
    unsafe store(VMFields.callFrameForCatch, 0 as UInt)
    return unsafe CallFrame(atAddress: addr)
  }
  @inline(always) public func clearCallFrameForCatch() {
    unsafe store(VMFields.callFrameForCatch, 0 as UInt)
  }
  @inline(always) public var targetMachinePCForThrow: AsmStateEntry {
    load(VMFields.targetMachinePcForThrow)
  }
  @inline(always) public var targetInterpreterPCForThrow: UInt {
    load(VMFields.targetInterpreterPcForThrow)
  }

  // Append a TypeProfilerLog entry; returns true if the log is now full (needs slow path).
  // @unsafe: C++ reads the entry's location as a TypeLocation and its StructureID as a structure.
  @unsafe @inline(always) public func appendTypeProfileEntry(loggedValue: UInt64, location: UInt, structureID: UInt32) -> Bool {
    let log = TypeProfilerLogView(load(VMFields.typeProfilerLogAddress))
    let entry = TypeProfilerEntryView(log.load(TypeProfilerLogFields.currentEntry))
    unsafe entry.store(TypeProfilerEntryFields.value, loggedValue)
    unsafe entry.store(TypeProfilerEntryFields.location, location)
    unsafe entry.store(TypeProfilerEntryFields.structureID, structureID)
    let next = entry.raw &+ UInt(bitPattern: LLINT_TYPE_PROFILER_ENTRY_SIZE)
    unsafe log.store(TypeProfilerLogFields.currentEntry, next)
    return next == log.load(TypeProfilerLogFields.logEnd)
  }

  // ShadowChicken log packet append; returns false if full (needs slow path).
  // @safe: the caller's values are pc (the validated-bytecode contract, as storeCallSiteIndex) and a tail flag; the
  // frame words it copies are this frame's own (see FrameSpan.write for what may be in them).
  @safe @inline(always) public func logShadowChicken(tail: Bool, cfr: CallFrame, f: FrameSpan, bs: BytecodeStream, pc: UInt,
                                        scopeIdx: Int, thisIdx: Int) -> Bool {
    let chicken = ShadowChickenView(load(VMFields.shadowChickenAddress))
    let cursor = chicken.load(ShadowChickenFields.logCursor)
    let end = chicken.load(ShadowChickenFields.logEnd)
    guard cursor < end else { return false }
    unsafe chicken.store(ShadowChickenFields.logCursor, cursor &+ UInt(bitPattern: LLINT_SHADOW_CHICKEN_PACKET_SIZE))
    let packet = ShadowChickenPacketView(cursor)
    unsafe packet.store(ShadowChickenPacketFields.frame, cfr.address)
    if tail {
      unsafe packet.store(ShadowChickenPacketFields.callee, LLINT_SHADOW_CHICKEN_TAIL_MARKER)
      unsafe packet.store(ShadowChickenPacketFields.thisValue, f.read(thisIdx))
      unsafe packet.store(ShadowChickenPacketFields.scope, f.read(scopeIdx))
      unsafe packet.store(ShadowChickenPacketFields.codeBlock, UInt64(cfr.codeBlockAddress))
      packet.store(ShadowChickenPacketFields.callSite, UInt32(truncatingIfNeeded: pc))
    } else {
      let _ = bs
      unsafe packet.store(ShadowChickenPacketFields.callerFrame, UInt64(cfr.callerFP))
      unsafe packet.store(ShadowChickenPacketFields.callee, cfr.calleeValue)
      unsafe packet.store(ShadowChickenPacketFields.scope, f.read(scopeIdx))
    }
    return true
  }

  // Derive VMView from a throwing/callee frame's callee slot (16g / 16l).
  // @safe: reads only the excluded header slots 2 (CodeBlock) and 3 (callee) via CallFrame.frameVM.
  @safe @inline(always) public static func fromFrame(_ cfr: CallFrame) -> VMView {
    cfr.frameVM
  }

  @unsafe @inline(always) public static func fromCellAddress(_ cell: UInt) -> VMView {
    let vmAddr: UInt
    if cell & UInt(bitPattern: LLINT_PRECISE_ALLOCATION_BIT) != 0 {
      vmAddr = unsafe llintRawPtr(cell &- UInt(bitPattern: LLINT_PRECISE_ALLOCATION_VM_NEG_OFFSET)).load(as: UInt.self)
    } else {
      let blockMask = ~UInt(bitPattern: LLINT_MARKED_BLOCK_SIZE &- 1)
      vmAddr = unsafe llintRawPtr(cell & blockMask).load(fromByteOffset: LLINT_MARKED_BLOCK_VM_OFFSET, as: UInt.self)
    }
    return VMView(vmAddr)
  }

  @inlinable @inline(always) internal var calleeSaveBufferAddress: UInt {
    topEntryFrame &- UInt(bitPattern: LLINT_VM_ENTRY_RECORD_SIZE &- LLINT_VM_ENTRY_RECORD_CALLEE_SAVE_BUFFER)
  }

  // @unsafe: writes raw a28 into the entry-frame callee-save buffer that restoreCatchCalleeSaves
  // reloads as NotCellMask and restoreUncaughtCalleeSaves reloads as saved registers.
  @unsafe @inline(always)
  public func saveCalleeSavesToEntryFrame(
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

  // @unsafe: loads x19..x24 / d8..d15 and materializes NotCellMask from the entry-frame callee-save buffer.
  @unsafe @inline(always) public func restoreCatchCalleeSaves() -> (numberTag: UInt64, notCellMask: NotCellMask) {
    let buf = unsafe llintU64Ptr(calleeSaveBufferAddress)
    unsafe llintLoadX19ToX24(buf)
    unsafe llintLoadD8ToD15(buf + 10)
    return (unsafe buf[8], NotCellMask(unsafe buf[9]))
  }

  // @unsafe: loads x19..x24 / d8..d15 and SavedRegs from the entry-frame callee-save buffer.
  @unsafe @inline(always) public func restoreUncaughtCalleeSaves() -> SavedRegs {
    let buf = unsafe llintU64Ptr(calleeSaveBufferAddress)
    unsafe llintLoadX19ToX24(buf)
    unsafe llintLoadD8ToD15(buf + 10)
    return unsafe CallFrame(buf + 10).loadSavedRegisters()
  }
}

// MARK: - Frame / Trampoline / VMEntry Boundary Helpers

public enum LLIntFrameOps {
  // newSP: below the current sp by the callee's frame size; @unsafe, sp is set to it.
  @unsafe @inline(always) public static func zeroStackDown(to newSP: UInt) {
    let oldSP = LLIntRegs.sp()
    unsafe LLIntRegs.setSP(newSP)
    var cur = oldSP
    while cur > newSP {
      cur &-= 16
      llintStore(cur, SIMD2<UInt64>(0, 0))
    }
  }

  // skip: 0 or 1 (whether `this` is profiled); a larger one reads past the argument profiles. @unsafe.
  @unsafe @inline(always) @discardableResult public static func profileArguments(_ frame: CallFrame, _ cb: CodeBlockView, skip: UInt) -> UInt {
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

  // slotsToAdd: the arity check's (C++) count of missing argument slots; the frame moves down by it. @unsafe.
  @_alwaysEmitIntoClient @unsafe @inline(always) public static func arityMove(_ frame: CallFrame, _ slotsToAdd: UInt, fill: UInt64) -> CallFrame {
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
    unsafe LLIntRegs.setSP(LLIntRegs.sp() &- downBytes)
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
    let moved = unsafe CallFrame(atAddress: frame.address &- downBytes)
    unsafe LLIntRegs.setFP(moved.address)
    return moved
  }

  @unsafe @inline(always) public static func copyDownWords(src: CallFrame, end: CallFrame, dstSP: UInt) {
    var n = end.address &- src.address
    let s = src.address
    repeat {
      n &-= 8
      let w = unsafe Builtin.atomicload_monotonic_Int64(llintRawPtr(s &+ n)._rawValue)
      unsafe Builtin.atomicstore_monotonic_Int64(llintMutPtr(dstSP &+ n)._rawValue, w)
    } while n != 0
  }

  // 16e: JSFunction executable & polymorphic CallSlot lookup, [sp] CodeBlock store, sp+8 callee load.
  @unsafe @inline(always) public static func executableAddress(ofFunction callee: UInt64) -> UInt {
    let e: UInt = llintLoad(UInt(callee), offset: LLINT_JSFUNCTION_EXECUTABLE_OR_RARE_DATA)
    if e & LLINT_JSFUNCTION_RARE_DATA_TAG == 0 { return e }
    return llintLoad(e &- LLINT_JSFUNCTION_RARE_DATA_TAG, offset: LLINT_FUNCTION_RARE_DATA_EXECUTABLE)
  }

  public enum VirtualLookupResult {
    case jsFunction(code: CodeAddress, codeBlock: UInt)
    case internalFunction
  }

  // @unsafe: the tag check tells a cell from an immediate, not a live JSFunction from any integer (as in
  // JSCellView(cell:)), and the code and CodeBlock are read at the caller's offsets.
  @unsafe @inline(always) public static func virtualLookup(_ callee: UInt64, codeOffset: Int, codeBlockOffset: Int) -> VirtualLookupResult? {
    if callee & LLINT_JSVALUE_NOT_CELL_MASK != 0 { return nil }
    let type = JSCellView(callee).jsType
    if type != LLINT_JSTYPE_JS_FUNCTION {
      return type == LLINT_JSTYPE_INTERNAL_FUNCTION ? .internalFunction : nil
    }
    let execAddr = unsafe executableAddress(ofFunction: callee)
    let code: UInt = llintLoad(execAddr, offset: codeOffset)
    if code == 0 { return nil }
    let codeBlock: UInt = JSCellView(address: execAddr).jsType == LLINT_JSTYPE_FUNCTION_EXECUTABLE
      ? llintLoad(execAddr, offset: codeBlockOffset)
      : 0
    return .jsFunction(code: CodeAddress(code), codeBlock: codeBlock)
  }

  @unsafe @inline(always) public static func polymorphicLookup(cli: UInt, key: UInt) -> (code: CodeAddress, codeBlock: UInt)? {
    let stub = CallLinkInfoView(cli).load(CallLinkInfoFields.stub)
    var slotAddr = stub &+ UInt(bitPattern: LLINT_POLYMORPHIC_STUB_TRAILING_DATA)
    while true {
      let slot = CallSlotView(slotAddr)
      let k = slot.load(CallSlotFields.key)
      if k == key {
        return (CodeAddress(slot.load(CallSlotFields.target)), slot.load(CallSlotFields.codeBlock))
      }
      if k == 0 { return nil }
      slotAddr &+= UInt(bitPattern: LLINT_CALL_SLOT_SIZE)
    }
  }

  @safe @inline(always) public static func callLinkSlowPath(which: UInt, calleeFrame: UInt, cli: UInt) -> CodeAddress? {
    let framePtr = llintCPointer(calleeFrame)
    let infoPtr = llintCPointer(cli)
    let r = which == 0 ? llint_virtual_call(framePtr, infoPtr)
        : which == 1 ? llint_polymorphic_call(framePtr, infoPtr)
        : llint_default_call(framePtr, infoPtr)
    if r.second != 0 { return nil }
    return CodeAddress(r.first)
  }

  public struct EntryOSRKind {
    @usableFromInline internal let tag: UInt8
    @inlinable @inline(always) internal init(_ tag: UInt8) { self.tag = tag }
    @inline(always) public static var call: Self { Self(0) }
    @inline(always) public static var construct: Self { Self(1) }
    @inline(always) public static var callArityCheck: Self { Self(2) }
    @inline(always) public static var constructArityCheck: Self { Self(3) }
    @inline(always) public static var program: Self { Self(4) }
  }

  @safe @inline(always) public static func callEntryOSR(
    _ kind: EntryOSRKind, cfrBits: UInt
  ) -> PrologueJITCodePtr? {
    let cfrPtr = llintCPointer(cfrBits)
    let zero = llintCPointer(0)
    let r: SwiftLLIntPair
    switch kind.tag {
    case 0: r = llint_entry_osr_function_for_call(cfrPtr, zero)
    case 1: r = llint_entry_osr_function_for_construct(cfrPtr, zero)
    case 2: r = llint_entry_osr_function_for_call_arityCheck(cfrPtr, zero)
    case 3: r = llint_entry_osr_function_for_construct_arityCheck(cfrPtr, zero)
    default: r = llint_entry_osr(cfrPtr, zero)
    }
    guard r.first != 0 else { return nil }
    return PrologueJITCodePtr(r.first)
  }

  @safe @inline(always) public static func callCheckpointSlowPath(
    which: UInt, cfr: CallFrame, result: UInt
  ) -> (first: UInt, entry: AsmStateCodePtr?) {
    let r: SwiftLLIntPair
    switch which {
    case 0: r = llint_slow_path_checkpoint_osr_exit(cfr.cPtr, 0)
    case 1: r = llint_slow_path_checkpoint_osr_exit_from_inlined_call(cfr.cPtr, UInt64(result))
    default: r = llint_slow_path_array_sort_comparator_return(cfr.cPtr, 0)
    }
    return (r.first, r.second == 0 ? nil : AsmStateCodePtr(r.second))
  }

  // @unsafe: the word becomes the CodeBlock slot of the frame being built.
  @unsafe @inline(always) public static func storeCodeBlockAtSP(_ codeBlock: UInt) {
    llintStore(LLIntRegs.sp(), codeBlock)
  }

  @inline(always) public static func calleeAtSPPlus8() -> UInt {
    llintLoad(LLIntRegs.sp() &+ 8)
  }

  @safe @inline(always) public static func callVarargsSlowPath(
    _ f: VarargsSlowPath, _ cfr: CallFrame, _ pb: BytecodePtr, at pc: UInt, signalOnZero: Bool
  ) -> (first: UInt, sp: StackPointerWord)? {
    let r = f(cfr.cPtr, pb.cPtr(at: pc))
    let r1 = r.second
    if _slowPath(r1 == ~0 || (signalOnZero && r1 == 0)) { return nil }
    return (r.first, StackPointerWord(r1))
  }

  @safe @inline(always) public static func callLoopOSR(
    _ cfr: CallFrame, _ pb: BytecodePtr, at pc: UInt
  ) -> (target: JITLoopCodePtr, sp: StackPointerWord)? {
    let r = llint_loop_osr(cfr.cPtr, pb.cPtr(at: pc))
    guard r.first != 0 else { return nil }
    return (JITLoopCodePtr(r.first), StackPointerWord(r.second))
  }

  @unsafe @inline(always) public static func callLinkInfoCallee(_ cli: UInt) -> UInt {
    CallLinkInfoView(cli).load(CallLinkInfoFields.callee)
  }

  // 16f: HostFunction call
  // @unsafe: it calls the host function it finds through the frame's callee slot (see FrameSpan.write).
  @unsafe @inline(always) public static func invokeHostFunction(isInternal: Bool, functionOffset: Int) -> (result: UInt64, cfr: UInt, threw: Bool) {
    let cfr = CallFrame.fromFP()
    cfr.clearCodeBlock()
    let calleeBits = cfr.calleeValue
    let globalObj = GlobalObjectView(llintLoad(
      UInt(calleeBits),
      offset: isInternal ? LLINT_INTERNAL_FUNCTION_GLOBAL_OBJECT : LLINT_JSCALLEE_SCOPE
    ))
    let fnAddr: UInt
    if isInternal {
      fnAddr = llintLoad(UInt(calleeBits), offset: functionOffset)
    } else {
      fnAddr = llintLoad(unsafe executableAddress(ofFunction: calleeBits), offset: functionOffset)
    }
    unsafe globalObj.vm.setTopCallFrame(cfr.address)
#if LLINT_PROBE_HOST_CALL
    if UInt64(cfr.argumentCountU32) != 0x7fff_ffff_ffff { Builtin.int_trap() }
#endif
    let fn = unsafe llintAsHostFunction(fnAddr)
    let result = fn(globalObj.raw, cfr.address)
    let frameAfter = CallFrame.fromFP()
    let globalAfter = GlobalObjectView(llintLoad(
      UInt(frameAfter.calleeValue),
      offset: isInternal ? LLINT_INTERNAL_FUNCTION_GLOBAL_OBJECT : LLINT_JSCALLEE_SCOPE
    ))
    let vm = globalAfter.vm
    if _slowPath(vm.hasException) {
      unsafe vm.setTopCallFrame(frameAfter.address)
      return (result, frameAfter.address, true)
    }
    return (result, frameAfter.address, false)
  }

  // 16o / 16l: VMEntryRecord & ProtoCallFrame setup / teardown.
  @unsafe @inline(always) public static func protoContext(_ proto: UInt) -> UInt {
    ProtoCallFrameView(proto).load(ProtoCallFrameFields.context)
  }
  @unsafe @inline(always) public static func protoGlobalObject(_ proto: UInt) -> UInt {
    ProtoCallFrameView(proto).load(ProtoCallFrameFields.globalObject)
  }

  @_alwaysEmitIntoClient @unsafe @inline(always) public static func enterVMRecord(_ vmAddr: UInt, _ context: UInt) -> UInt {
    let fp = LLIntRegs.sp() &- 16
    let frame = unsafe CallFrame(atAddress: fp)
    unsafe frame.writeFrameRecord(fp: LLIntRegs.fp(), lr: LLIntRegs.lr())
    unsafe LLIntRegs.setFP(fp)
    let recAddr = fp &- UInt(bitPattern: LLINT_VM_ENTRY_RECORD_SIZE)
    unsafe LLIntRegs.setSP(recAddr)
    let vm = VMView(vmAddr)
    let rec = VMEntryRecordView(recAddr)
    unsafe rec.store(VMEntryRecordFields.vm, vmAddr)
    unsafe rec.store(VMEntryRecordFields.context, context)
    unsafe rec.store(VMEntryRecordFields.prevTopCallFrame, vm.topCallFrame)
    unsafe rec.store(VMEntryRecordFields.prevTopEntryFrame, vm.topEntryFrame)
    return fp
  }

  // sanitizeStackForVMImpl (interpreter/VMEntry.swift; LowLevelInterpreter.asm's, which upstream gave the dc zva
  // fill): zero the stack the last sanitize left in use and this one does not, [vm.m_lastStackTop, sp), and leave sp
  // in m_lastStackTop. sp moves down to the start of the region while it is zeroed, so every write is above sp (a
  // signal handler's frame never lands in it), and nothing is written below that start: the caller must be frameless
  // (a frame or a spill would sit inside the region; check-frameless.sh). Each store and dc zva is its own asm
  // statement (SwiftLLIntBridge.h), so LLVM's loop-idiom pass cannot make a loop a bzero call.
  @unsafe @inline(always) public static func sanitizeStack(_ vmAddr: UInt) {
    let vm = VMView(vmAddr)
    var address = vm.load(VMFields.lastStackTop)
    let end = LLIntRegs.sp()
    // Negative controls (-D LLINT_SANITIZE_NEG<k>): 1 zeroes one pair past the end, 2 leaves m_lastStackTop as it was,
    // 3 rounds the dc zva blocks' end up instead of down, 4 traps on a region of 4 KB or more on the dc zva path (a
    // probe: the tests reach it).
#if !LLINT_SANITIZE_NEG2
    unsafe vm.store(VMFields.lastStackTop, end)
#endif
    if end <= address { return }
    unsafe LLIntRegs.setSP(address)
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
    unsafe LLIntRegs.setSP(end)
  }

  @unsafe @inline(always) public static func restoreVMRecord(entryFrame: UInt) -> (callerFP: UInt, returnPC: UInt) {
    let rec = VMEntryRecordView(entryFrame &- UInt(bitPattern: LLINT_VM_ENTRY_RECORD_SIZE))
    let vm = VMView(rec.load(VMEntryRecordFields.vm))
    unsafe vm.setTopCallFrame(rec.load(VMEntryRecordFields.prevTopCallFrame))
    unsafe vm.setTopEntryFrame(rec.load(VMEntryRecordFields.prevTopEntryFrame))
    let frame = unsafe CallFrame(atAddress: entryFrame)
    return (frame.callerFP, frame.returnPC)
  }

  @unsafe @inline(always) public static func buildVMFrame(_ fp: UInt, _ vmAddr: UInt, _ proto: UInt) -> UInt? {
    let p = unsafe llintRawPtr(proto)
    let padded = UInt(ProtoCallFrameView(proto).load(ProtoCallFrameFields.paddedArgCount))
    let frameAddr = (fp &- UInt(bitPattern: LLINT_VM_ENTRY_RECORD_SIZE)) &- ((padded &+ UInt(bitPattern: LLINT_CALL_FRAME_HEADER_SLOTS)) &<< 3)
    let vm = VMView(vmAddr)
    if frameAddr <= vm.softStackLimit { return nil }
    unsafe LLIntRegs.setSP(frameAddr)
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
    unsafe vm.setTopCallFrame(frameAddr)
    unsafe vm.setTopEntryFrame(fp)
    return frameAddr
  }

  @unsafe @inline(always) public static func buildVMFixedFrame(_ n: Int, _ fp: UInt, _ vmAddr: UInt, _ codeBlock: UInt,
                                                _ callee: UInt, _ thisVal: UInt, _ arg0: UInt, _ arg1: UInt) -> UInt {
    let size = (40 &+ (n &+ 1) &* 8 &+ 15) & ~15
    let frameAddr = (fp &- UInt(bitPattern: LLINT_VM_ENTRY_RECORD_SIZE)) &- UInt(size)
    unsafe LLIntRegs.setSP(frameAddr)
    let f = unsafe llintU64Ptr(frameAddr)
    unsafe f[2] = UInt64(codeBlock); unsafe f[3] = UInt64(callee); unsafe f[4] = UInt64(n &+ 1); unsafe f[5] = UInt64(thisVal)
    let stack = unsafe UnsafePointer(llintU64Ptr(fp &+ 16))
    for k in 0 ..< ((n &+ 1) & ~1) {
      let v: UInt = k == 0 ? arg0 : k == 1 ? arg1 : UInt(unsafe stack[k &- 2])
      let w: UInt = k < n ? v : (n == 1 ? arg0 : UInt(unsafe stack[n &- 3]))
      unsafe f[6 &+ k] = UInt64(w)
    }
    let vm = VMView(vmAddr)
    unsafe vm.setTopCallFrame(frameAddr)
    unsafe vm.setTopEntryFrame(fp)
    return frameAddr
  }

  @unsafe @inline(always) public static func setHostCalleeFrameRecord(_ frameAddr: UInt, callerFP: UInt) {
    unsafe CallFrame(atAddress: frameAddr).writeFrameRecord(fp: callerFP, lr: 0)
  }
}

// MARK: - bump allocation (AssemblyHelpers::emitAllocateWithNonNullAllocator's fast path)

// A LocalAllocator's current free interval [m_intervalStart, m_intervalEnd). Only the bump is done here; popping the
// next interval (the scrambled FreeCell chain) and refilling stay in C++, reached through the opcode's slow path.
// Sealed: a LocalAllocatorView writes the interval start it bumps, so it is made only here, from a JSC allocation
// profile or the VM (fileprivate init), never from an integer a handler holds.
@safe
public struct LocalAllocatorView {
  @usableFromInline internal let raw: UInt
  @inlinable @inline(always) internal init(_ raw: UInt) { self.raw = raw }

  // The next cell and its size, or nil when the interval is used up. The allocator never makes an empty or
  // partial interval, so start < end means a whole cell is there (FreeList::allocateWithCellSize).
  @inline(always) public func tryBump() -> FreshCell? {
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
public struct FreshCell {
  public let address: UInt
  @usableFromInline internal let size: UInt
  @inlinable @inline(always) internal init(address: UInt, size: UInt) { self.address = address; self.size = size }

  // A rope's words: the rope allocator's cells are sizeof(JSRopeString); the span is that size, so writing past it traps.
  @_lifetime(immortal)
    @inlinable @inline(always) internal func ropeWords() -> MutableSpan<UInt64> {
    if _slowPath(size < UInt(LLINT_JSROPESTRING_SIZE)) { Builtin.int_trap() }
    return llintMutableSpan(address, count: LLINT_JSROPESTRING_SIZE / 8)
  }

  @_lifetime(immortal)
    @inlinable @inline(always) internal func words() -> MutableSpan<UInt64> {
    llintMutableSpan(address, count: Int(size &>> 3))
  }

  // op_create_this: as initializeFinalObject, plus the poly-proto slot (inline slot knownPolyProtoOffset = 0) when
  // the structure has no stored prototype (JIT::emit_op_create_this).
  @inlinable @inline(always) internal func initializeThisObject(structure: UInt, prototype: UInt64) {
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
  @inlinable @inline(always) internal func initializeFinalObject(structure: UInt) {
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
public struct FunctionRareDataView {
  @usableFromInline internal let raw: UInt
  // nil when the function has no rare data yet (the field holds its executable).
  @inline(always) public init?(function: JSCellView) {
    let e: UInt = llintLoad(function.raw, offset: LLINT_JSFUNCTION_EXECUTABLE_OR_RARE_DATA)
    guard e & UInt(LLINT_JSFUNCTION_RARE_DATA_TAG) != 0 else { return nil }
    self.raw = e &- UInt(LLINT_JSFUNCTION_RARE_DATA_TAG)
  }
  @inlinable @inline(always) internal var thisAllocator: UInt { load(FunctionRareDataFields.rareDataAllocator) }
  @inlinable @inline(always) internal var thisStructure: UInt { load(FunctionRareDataFields.rareDataStructure) }
  @inlinable @inline(always) internal var thisPrototype: UInt64 { load(FunctionRareDataFields.rareDataPrototype) }
}

// MARK: - two- and three-fiber JSRopeString allocation (SpeculativeJIT::compileMakeRope)

extension JSCellView {
  // a resolved JSString's StringImpl when it is an atom (StringImpl::isAtom), else nil (not a string, a
  // rope, or a non-atom string).
  @inline(always) public var atomStringUID: PropertyUID? {
    guard jsType == LLINT_JSTYPE_STRING else { return nil }
    let fiber = load(CellFields.jsstringFiberOffset)
    guard fiber & UInt(LLINT_JSSTRING_IS_ROPE_MASK) == 0 else { return nil }
    let flags = StringImplView(fiber).load(StringImplFields.flagsOffset)
    return flags & LLINT_STRING_IMPL_FLAG_IS_ATOM != 0 ? PropertyUID(fiber) : nil
  }

  // A Symbol's uid (its PrivateName's SymbolImpl), else nil.
  @inline(always) public var symbolUID: PropertyUID? {
    guard jsType == LLINT_JSTYPE_SYMBOL else { return nil }
    return PropertyUID(load(CellFields.symbolImplOffset))
  }
  // A property key's uid as the megamorphic caches hold it: a resolved atom string's StringImpl or a Symbol's.
  @inline(always) public var propertyKeyUID: PropertyUID? { atomStringUID ?? symbolUID }

  // A JSString's length and whether it is all 8-bit: a rope's from its flags word and CompactFibers, a resolved
  // string's from its StringImpl.
  @inline(always) public var jsStringLengthAndIs8Bit: (length: UInt32, is8Bit: Bool) {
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
  @inline(always) public func makeRope(_ fiber0: JSCellView, _ fiber1: JSCellView, _ fiber2: JSCellView?) -> UInt64? {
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
  @inlinable @inline(always) internal func initializeRope(structure: UInt, fiber0Word: UInt64, fiber1Word: UInt64, fiber2Word: UInt64) {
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
public struct ObjectAllocationProfileView {
  @usableFromInline internal let allocator: LocalAllocatorView
  @usableFromInline internal let structure: UInt
  @usableFromInline internal let prototype: UInt64

  @inlinable @inline(always) internal init?(allocator: UInt, structure: UInt, prototype: UInt64) {
    guard _fastPath(allocator != 0 && structure != 0) else { return nil }
    self.allocator = LocalAllocatorView(allocator)
    self.structure = structure
    self.prototype = prototype
  }

  // op_new_object: a JSFinalObject (JIT::emit_op_new_object). nil: the interval is used up.
  @inline(always) public func allocateFinalObject(_ vm: VMView) -> UInt64? {
    guard let cell = allocator.tryBump() else { return nil }
    cell.initializeFinalObject(structure: structure)
    if _slowPath(vm.mutatorShouldBeFenced) { swift_llint_storefence() }
    return UInt64(cell.address)
  }

  // op_create_this: the same plus the poly-proto slot (JIT::emit_op_create_this).
  @inline(always) public func allocateThisObject(_ vm: VMView) -> UInt64? {
    guard let cell = allocator.tryBump() else { return nil }
    cell.initializeThisObject(structure: structure, prototype: prototype)
    if _slowPath(vm.mutatorShouldBeFenced) { swift_llint_storefence() }
    return UInt64(cell.address)
  }
}

extension MetadataEntry {
  // op_new_object's OpNewObject::Metadata::m_objectAllocationProfile; nil until the profile is set up.
  @inline(always) public var newObjectProfile: ObjectAllocationProfileView? {
    ObjectAllocationProfileView(allocator: ptrAddress(LLINT_NEW_OBJECT_ALLOCATOR), structure: ptrAddress(LLINT_NEW_OBJECT_STRUCTURE), prototype: 0)
  }
}

extension FunctionRareDataView {
  // The callee's this-object profile (FunctionRareData::m_objectAllocationProfile); nil until set up.
  @inline(always) public var thisObjectProfile: ObjectAllocationProfileView? {
    ObjectAllocationProfileView(allocator: thisAllocator, structure: thisStructure, prototype: thisPrototype)
  }
}

extension MetadataEntry {
  // GetByIdMode::ProtoLoad's cached holder (GetByIdModeMetadataProtoLoad::cachedSlot), valid while the entry's
  // structure check passes (the prototype-chain watchpoints clear the mode otherwise).
  // @safe (with protoGetterHolder): the holder the get_by_id slow path cached in this metadata entry; only C++ and @unsafe
  // MetadataEntry setters write it.
  @safe @inline(always) public var protoLoadHolder: JSCellView { JSCellView(address: ptrAddress(LLINT_GET_BY_ID_CACHED_SLOT_OFFSET)) }
  // GetByIdMode::ProtoGetter (5): the holder in cachedSlot's low 48 bits (mode and hit count share its top bytes).
  @safe @inline(always) public var protoGetterHolder: JSCellView {
    JSCellView(address: ptrAddress(LLINT_GET_BY_ID_CACHED_SLOT_OFFSET) & 0xffff_ffff_ffff)
  }
}

// The Exception cell llint_slow_path_retrieve_and_clear_exception_if_catchable returned (non-null, not ~0).
@unsafe @inline(always) public func caughtExceptionCell(_ exception: UInt) -> JSCellView { JSCellView(address: exception) }

// Named fields instead of caller-chosen offsets for the inline-cache metadata handlers touch most (on MetadataEntry;
// per-opcode metadata types would replace it).
extension MetadataEntry {
  // GetByIdModeMetadata (get_by_id, get_length, iterator ops, instanceof's two lookups)
  @inline(always) public var getByIdMode: UInt8 { u8(LLINT_GET_BY_ID_MODE_OFFSET) }
  @inline(always) public var getByIdCachedOffset: Int32 { i32(LLINT_GET_BY_ID_CACHED_OFFSET) }
  // OpPutById::Metadata
  @inline(always) public var putByIdOffset: Int32 { i32(LLINT_PUT_BY_ID_OFFSET) }
  // llint_slow_path_put_by_id's cache for a direct put the megamorphic store cache served on a site with no cache yet
  // (a direct put needs no structure chain): offset and new structure (0 for a replace) first, a fence, then the old
  // structure, which concurrent readers (the DFG's PutByStatus) take as the entry being valid.
  // @unsafe: the put_by_id fast path stores at the cached offset (setProperty(putByIdOffset)) for a cell of the cached
  // structure, and C++ decodes the structure IDs: the caller vouches they are the cell's and the offset its slot's.
  @unsafe @inline(always) public func cacheDirectPutById(oldID: UInt32, offset: Int32, newID: UInt32) {
    setU32(LLINT_PUT_BY_ID_OFFSET, UInt32(bitPattern: offset))
    setU32(LLINT_PUT_BY_ID_NEW_STRUCTURE_ID, newID)
    swift_llint_storefence()
    setU32(LLINT_PUT_BY_ID_OLD_STRUCTURE_ID, oldID)
  }
  @inline(always) public var putByIdNewStructureID: UInt32 { u32(LLINT_PUT_BY_ID_NEW_STRUCTURE_ID) }
  // ArrayProfile::m_arrayProfileFlags of an entry that starts with an ArrayProfile
  // @safe: ArrayProfile flag bits, a plain value (speculation hints).
  @safe @inline(always) public func addArrayProfileFlags(_ bits: UInt32) { orU32(LLINT_ARRAY_PROFILE_FLAGS_OFFSET, bits) }
}

// Stage C, second step: the remaining metadata fields handlers read or write, by name.
extension MetadataEntry {
  @inline(always) public var scopeAccessStructureOrWatchpoint: UInt32 { u32(LLINT_SCOPE_ACCESS_STRUCTURE_OR_WATCHPOINT) }  // resolve_scope / get_from_scope / put_to_scope: the cached structure (GlobalProperty) or watchpoint set
  @inline(always) public var resolveScopeDepthOrEpoch: UInt32 { u32(LLINT_RESOLVE_SCOPE_DEPTH_OR_EPOCH) }  // resolve_scope: ClosureVar depth or the global lexical binding epoch
  @inline(always) public var toThisStatus: UInt32 { u32(LLINT_TO_THIS_STATUS_OFFSET) }  // to_this: the cached status
  // slow_path_to_this for a result that is not the incoming object: ToThisConflicted and no cached structure.
  @inline(always) public func setToThisConflicted() {
    setU32(0, 0)
    setU32(LLINT_TO_THIS_STATUS_OFFSET, 1)
  }
  @inline(always) public var putPrivateNameOldStructureID: UInt32 { u32(LLINT_PUT_PRIVATE_NAME_OLD_STRUCTURE_ID) }  // put_private_name: the old structure
  @inline(always) public var putPrivateNameNewStructureID: UInt32 { u32(LLINT_PUT_PRIVATE_NAME_NEW_STRUCTURE_ID) }  // put_private_name: the new structure (0: replace)
  @inline(always) public var setPrivateBrandNewStructureID: UInt32 { u32(LLINT_SET_PRIVATE_BRAND_NEW_STRUCTURE_ID) }  // set_private_brand: the new structure
  @inline(always) public var putPrivateNameOffset: Int32 { i32(LLINT_PUT_PRIVATE_NAME_OFFSET) }  // put_private_name: the property offset
  @inline(always) public var getPrivateNameOffset: Int32 { i32(LLINT_GET_PRIVATE_NAME_OFFSET) }  // get_private_name: the property offset
  @inline(always) public var getByIdDirectOffset: Int32 { i32(LLINT_GET_BY_ID_DIRECT_OFFSET) }  // get_by_id_direct: the property offset
  @inline(always) public var createThisCachedCallee: UInt { ptrAddress(LLINT_CREATE_THIS_CACHED_CALLEE) }
  // The StructureID every inline-cache metadata kind handlers use keeps at offset 0 (GetByIdModeMetadata's
  // structureID, OpPutById's m_oldStructureID, the scope / private-name / to_this caches' structure).
  @inline(always) public var cachedStructureID: UInt32 { u32(0) }
  // op_profile_type: OpProfileType::Metadata's TypeLocation*.
  @inline(always) public var profileTypeLocation: UInt { ptrAddress(0) }
  // ArrayProfile::m_lastSeenStructureID of an entry that starts with an ArrayProfile.
  // @unsafe (with the four profile setters below): C++ and the JIT decode a profile's structure ID as a Structure, so the
  // caller vouches it is a live cell's (its structureID).
  @unsafe @inline(always) public func setLastSeenStructureID(_ structureID: UInt32) { setU32(0, structureID) }  // create_this: the cached callee (1: seen multiple)
  @unsafe @inline(always) public func setCallArrayProfileStructure(_ structureID: UInt32) { setU32(LLINT_CALL_ARRAY_PROFILE_OR_CACHED_CALLEE, structureID) }  // call ops: the this-value structure (ArrayProfile)
  @unsafe @inline(always) public func setIteratorOpenArrayProfileStructure(_ structureID: UInt32) { setU32(LLINT_ITERATOR_OPEN_ARRAY_PROFILE, structureID) }  // iterator_open: the iterable structure
  @unsafe @inline(always) public func setIteratorNextIterableProfileStructure(_ structureID: UInt32) { setU32(LLINT_ITERATOR_NEXT_ITERABLE_PROFILE, structureID) }  // iterator_next: the iterable structure
  @unsafe @inline(always) public func setGetLengthArrayProfileStructure(_ structureID: UInt32) { setU32(LLINT_GET_LENGTH_ARRAY_PROFILE_OFFSET, structureID) }  // get_length: the base structure (ArrayProfile)
  @inline(always) public var iteratorOpenModeMetadata: MetadataEntry { plus(LLINT_ITERATOR_MODE_METADATA_OFFSET) }  // iterator_open: the GetByIdModeMetadata for next
  @inline(always) public var iteratorNextValueModeMetadata: MetadataEntry { plus(LLINT_ITERATOR_NEXT_VALUE_MODE_OFFSET) }  // iterator_next: the GetByIdModeMetadata for value
  @inline(always) public var instanceofPrototypeModeMetadata: MetadataEntry { plus(LLINT_INSTANCEOF_PROTO_MODE_OFFSET) }  // instanceof: the GetByIdModeMetadata for prototype
}

// MARK: - builtin intrinsics in op_call

extension JSCellView {
  // The host function a JSFunction calls (NativeExecutable::m_function), or nil for anything else (a JS function, a
  // function with rare data, a non-function).
  // @safe: JSFunction::m_executableOrRareData of a cell checked to be a JSFunction, which only C++ writes (a JSFunction is
  // not an internal-field object, so setInternalField reaches it only off its receiver contract).
  @safe @inline(always) public var hostFunction: UInt? {
    guard jsType == LLINT_JSTYPE_JS_FUNCTION else { return nil }
    let e = load(CellFields.jsfunctionExecutableOrRareData)
    guard e & UInt(LLINT_JSFUNCTION_RARE_DATA_TAG) == 0 else { return nil }
    let executable = JSCellView(address: e)
    guard executable.jsType == LLINT_JSTYPE_NATIVE_EXECUTABLE else { return nil }
    return unsafe llintRawPtr(e).load(fromByteOffset: LLINT_NATIVE_EXECUTABLE_FUNCTION, as: UInt.self)
  }

  // The host function of a JSFunction whose NativeExecutable VM::getHostFunction marked (TypeInfoPerCellBit) as one the
  // Swift op_call answers inline; nil for every other function, decided before any host comparison.
  // @safe: as hostFunction.
  @safe @inline(always) public var intrinsicHostFunction: UInt? {
    // The function cell carries the mark too (JSFunction::create copies it from the executable), so a call to any
    // other function stops at this flag test.
    guard typeFlags & LLINT_TYPE_FLAG_PER_CELL_BIT != 0, jsType == LLINT_JSTYPE_JS_FUNCTION else { return nil }
    let e = unsafe LLIntFrameOps.executableAddress(ofFunction: UInt64(raw))
    let executable = JSCellView(address: e)
    guard executable.typeFlags & LLINT_TYPE_FLAG_PER_CELL_BIT != 0, executable.jsType == LLINT_JSTYPE_NATIVE_EXECUTABLE else { return nil }
    return unsafe llintRawPtr(e).load(fromByteOffset: LLINT_NATIVE_EXECUTABLE_FUNCTION, as: UInt.self)
  }
}

extension CalleeFrameView {
  // The first argument of a call whose argument count (this included) is at least 2.
  @inline(always) public var firstArgument: UInt64 {
    unsafe _overrideLifetime(MutableSpan(_unsafeStart: raw, count: 7), copying: ())[6]
  }
  // The second argument of a call whose argument count (this included) is at least 3.
  @inline(always) public var secondArgument: UInt64 {
    unsafe _overrideLifetime(MutableSpan(_unsafeStart: raw, count: 8), copying: ())[7]
  }
}

extension JSCellView {
  // a resolved JSString's length, nil for a rope.
  @inline(always) public var jsStringResolvedLength: UInt32? {
    let fiber = load(CellFields.jsstringFiberOffset)
    guard fiber & UInt(LLINT_JSSTRING_IS_ROPE_MASK) == 0 else { return nil }
    return StringImplView(fiber).load(StringImplFields.lengthOffset)
  }

  // JSArray::pushInline's fast case: one value into spare capacity of a non-copy-on-write Int32 / Contiguous
  // / Double array whose shape the value fits (an Int32 into Int32; a number other than NaN into Double). Returns the
  // new length, or nil for everything pushInline does more for (growth, conversion, ArrayStorage, copy-on-write).
  // A Contiguous store of a cell needs the caller's write barrier.
  // @safe: it checks; the index (publicLength) and the bound (vectorLength) both come from this array's butterfly, and
  // `v` is a plain value.
  @safe @inline(always) public func pushIfSpareCapacity(_ v: UInt64, _ numberTag: UInt64) -> UInt32? {
    let indexing = indexingTypeAndMisc
    guard indexing & LLINT_INDEXING_IS_ARRAY != 0, indexing & LLINT_INDEXING_COPY_ON_WRITE == 0 else { return nil }
    let shape = indexing & LLINT_INDEXING_SHAPE_MASK
    let b = butterfly
    let length = b.publicLength
    let capacity = b.vectorLength
    guard length < capacity else { return nil }
    if shape == LLINT_INDEXING_CONTIGUOUS_SHAPE || (shape == LLINT_INDEXING_INT32_SHAPE && v >= numberTag) {
      unsafe b.setContiguousElement(at: Int(length), limit: Int(capacity), v)
    } else if shape == LLINT_INDEXING_DOUBLE_SHAPE && v & numberTag != 0 {
      let d = v >= numberTag ? Double(Int32(truncatingIfNeeded: v)) : Double(bitPattern: v &+ numberTag)
      guard d == d else { return nil }
      unsafe b.setDoubleElement(at: Int(length), limit: Int(capacity), d)
    } else {
      return nil
    }
    unsafe b.setPublicLength(length &+ 1)
    return length &+ 1
  }
}

// Stage C, third step: the 64-bit metadata fields handlers read.
extension MetadataEntry {
  @inline(always) public var scopeAccessOperand: UInt64 { u64(LLINT_SCOPE_ACCESS_OPERAND) }  // get_from_scope / put_to_scope: the cached operand (variable pointer, offset or scope offset)
  @inline(always) public var resolveScopeConstantScope: UInt64 { u64(LLINT_RESOLVE_SCOPE_CONSTANT_SCOPE) }  // resolve_scope: the constant scope (GlobalProperty / GlobalVar / GlobalLexicalVar)
  @inline(always) public var callLinkMonomorphicDestination: UInt64 { u64(LLINT_CALL_LINK_INFO_MONOMORPHIC_DEST) }  // call ops: the linked callee entry
  @safe @inline(always) public var callLinkDestination: CodeAddress { CodeAddress(UInt(callLinkMonomorphicDestination)) }
  @safe @inline(always) public var callLinkInfoView: CallLinkInfoView { CallLinkInfoView(raw) }
  @inline(always) public var callLinkCodeBlock: UInt64 { u64(LLINT_CALL_LINK_INFO_CODE_BLOCK) }  // call ops: the linked callee CodeBlock
  @inline(always) public var callLinkCallee: UInt64 { u64(LLINT_CALL_LINK_INFO_CALLEE) }  // call ops: the linked callee
  @inline(always) public var privateBrand: UInt64 { u64(LLINT_PRIVATE_BRAND_BRAND_OFFSET) }  // check_private_brand / set_private_brand: the cached brand
  @inline(always) public var getPrivateNameProperty: UInt64 { u64(LLINT_GET_PRIVATE_NAME_PROPERTY) }
  @inline(always) public var putPrivateNameProperty: UInt64 { u64(LLINT_PUT_PRIVATE_NAME_PROPERTY) }  // put_private_name: the cached private name  // get_private_name: the cached property (private name)
  @inline(always) public var callArrayProfileOrCachedCallee64: UInt64 { u64(LLINT_CALL_ARRAY_PROFILE_OR_CACHED_CALLEE) }  // call ops: the array-profile / cached-callee word
}

// MARK: - substrings (jsSubstringOfResolved)

extension JSCellView {
  // A string's characters as (base, offset, length): a resolved string is its own base; a substring rope names its
  // resolved base and offset (JSRopeString::substringBase / substringOffset); nil for any other rope.
  // @safe: a substring rope's base (JSRopeString's fibers), which only C++ writes.
  @safe @inline(always) public var substringSource: (base: JSCellView, offset: UInt32, length: UInt32)? {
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
  @inlinable @inline(always) internal var resolvedIs8Bit: Bool {
    let impl = load(CellFields.jsstringFiberOffset)
    return (StringImplView(impl).load(StringImplFields.flagsOffset) & LLINT_STRING_IMPL_FLAG_8BIT) != 0
  }
}

extension VMView {
  // jsSubstringOfResolved(base, offset, length) for 3 <= length < base's length: a substring rope allocated from the
  // rope allocator ({rope | substring | 8-bit, fiber1 = base, fiber2 = offset}, as JSRopeString's substring
  // constructor). nil: an exhausted interval.
  // @unsafe: C++ reads the substring's characters at [offset, offset + length) of base's: the caller vouches that range
  // lies in base (3 <= length, offset + length <= base's length).
  @unsafe @inline(always) public func makeSubstring(of base: JSCellView, offset: UInt32, length: UInt32) -> UInt64? {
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
  // value reaches these registers. That is a property of the bytecode generator, not of the frame: FrameSpan.write
  // stores any value in any of these registers, so the slot's word is a plain integer here and the view is @unsafe.
  @unsafe @inline(always) public func bytecodeCellOperand(_ reg: Int) -> JSCellView { JSCellView(read(reg)) }
}

// A scope from the scope chain (JSScope::m_next of a scope at a resolved depth > 0) or a resolve_scope cache's
// constant scope: a JSScope by the scope-chain invariant, so built without a tag check.
@unsafe @inline(always) public func scopeChainCell(_ scope: UInt64) -> JSCellView { JSCellView(scope) }

// MARK: - getter calls from op_get_by_id

extension JSCellView {
  // GetterSetter::m_getter of a GetterSetter cell (a JSObject, or null for an accessor without a getter).
  @inline(always) public var getterSetterGetter: UInt64 {
    load(CellFields.getterSetterGetter)
  }
  @inline(always) public var getterSetterSetter: UInt64 {
    load(CellFields.getterSetterSetter)
  }
}

extension CallFrame {
  // A callee frame for a getter call from op_get_by_id, below the caller's frame (get_by_id reserves no outgoing
  // call area): header and `this`, 16-aligned, with the CodeBlock, callee, argumentCountIncludingThis = 1 and `this`
  // stored as the virtual-call trampoline leaves them. Returns the address the call's sp is set to (frame + 16).
  @unsafe @inline(always) public static func pushGetterFrame(belowSP sp: UInt, callee: UInt64, codeBlock: UInt, thisValue: UInt64) -> UInt {
    let thisSlot = LLINT_CALL_FRAME_HEADER_SLOTS &* 8
    let frame = (sp &- UInt(thisSlot &+ 8)) & ~UInt(15)
    llintStore(frame, offset: LLINT_CALL_FRAME_CODE_BLOCK_SLOT, UInt64(codeBlock))
    llintStore(frame, offset: LLINT_CALL_FRAME_CALLEE_SLOT, callee)
    llintStore(frame, offset: LLINT_CALL_FRAME_ARG_COUNT_SLOT, UInt64(1))
    llintStore(frame, offset: thisSlot, thisValue)
    return frame &+ 16
  }

  // A setter's callee frame: as pushGetterFrame, with argumentCountIncludingThis = 2 and the value after `this`.
  @unsafe @inline(always) public static func pushSetterFrame(belowSP sp: UInt, callee: UInt64, codeBlock: UInt, thisValue: UInt64,
                                              argument: UInt64) -> UInt {
    let thisSlot = LLINT_CALL_FRAME_HEADER_SLOTS &* 8
    let frame = (sp &- UInt(thisSlot &+ 16)) & ~UInt(15)
    llintStore(frame, offset: LLINT_CALL_FRAME_CODE_BLOCK_SLOT, UInt64(codeBlock))
    llintStore(frame, offset: LLINT_CALL_FRAME_CALLEE_SLOT, callee)
    llintStore(frame, offset: LLINT_CALL_FRAME_ARG_COUNT_SLOT, UInt64(2))
    llintStore(frame, offset: thisSlot, thisValue)
    llintStore(frame, offset: thisSlot &+ 8, argument)
    return frame &+ 16
  }
}

// MARK: - varargs calls from DirectArguments

extension JSCellView {
  // A DirectArguments with no overridden (mapped) arguments: m_length, which is what DirectArguments::length and
  // sizeOfVarargs read for it; nil otherwise.
  @inline(always) public var directArgumentsVarargsLength: UInt32? {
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
public struct VarargsElements {
  @usableFromInline internal let address: UInt
  public let count: UInt32
  public let mayHaveHoles: Bool
  // Only this file makes one, from a DirectArguments' or a butterfly's storage and its length (below).
  @inlinable @inline(always) internal init(address: UInt, count: UInt32, mayHaveHoles: Bool) {
    self.address = address; self.count = count; self.mayHaveHoles = mayHaveHoles
  }

  @_lifetime(immortal)
  @inline(always) public func span() -> Span<UInt64> {
    llintSpan(address, count: Int(count))
  }

  @inline(always) public func hasNoHole(from first: UInt32) -> Bool {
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
  @inline(always) public var varargsFastElements: VarargsElements? {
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
  @inline(always) public var acceptedVarargsElements: VarargsElements {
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
  @inline(always) public var cellButterflyContiguousElements: VarargsElements? {
    guard indexingTypeAndMisc & LLINT_INDEXING_SHAPE_MASK == LLINT_INDEXING_CONTIGUOUS_SHAPE else { return nil }
    let b = ButterflyView(raw &+ UInt(LLINT_CELL_BUTTERFLY_DATA_OFFSET))
    return VarargsElements(address: b.raw, count: b.publicLength, mayHaveHoles: true)
  }
}

extension CalleeFrameView {
  // setupVarargsFrameAndSetThis + varargsSetup's stores (llint_slow_path_call_varargs, construct_varargs,
  // super_construct_varargs) for a VarargsElements source: elements[firstVarArg ..< firstVarArg + length] after
  // `this`, argumentCountIncludingThis = length + 1, the callee and the caller frame. The frame lies below sp.
  // @unsafe: the frame span is as long as the caller's length, and it writes the caller frame and callee slots.
  @unsafe @inline(always) public func fillVarargsFrame(from elements: VarargsElements, firstVarArg: UInt32, length: UInt32,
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
    unsafe setArgCountIncludingThis(length &+ 1)
  }
}

extension CalleeFrameView {
  // setupVarargsFrameWithSpreadAndSetThis + varargsSetup's stores (llint_slow_path_call_varargs_with_spread): the
  // argument list's slots argv, argv - 1, ..., argv - (argc - 1) in order, each JSCellButterfly (a spread) replaced by
  // its elements, after `this`; argumentCountIncludingThis = length + 1, the callee and the caller frame. `length` is
  // what varargsWithSpreadFrame summed; every Contiguous check it made still holds (nothing ran in between).
  // @unsafe: takes length/callerFrame/callee and writes header slots.
  @unsafe @inline(always) public func fillVarargsFrameWithSpread(from f: FrameSpan, argv: Int, argc: Int, length: Int, notCellMask: NotCellMask,
                                                  thisValue: UInt64, callee: UInt64, callerFrame: UInt) {
    let thisSlot = LLINT_CALL_FRAME_HEADER_SLOTS
    var frame = unsafe _overrideLifetime(MutableSpan(_unsafeStart: raw, count: thisSlot &+ 1 &+ length), copying: ())
    frame[0] = UInt64(callerFrame)
    frame[3] = callee
    frame[thisSlot] = thisValue
    var k = thisSlot &+ 1
    for i in 0..<argc {
      let v = f.read(argv &- i)
      if let spread = unsafe spreadCell(v, notCellMask) {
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
    unsafe setArgCountIncludingThis(UInt32(truncatingIfNeeded: length &+ 1))
  }
}

// A slot of a call_varargs_with_spread argument list is a spread iff it holds a JSCellButterfly: op_spread's result,
// never a user value (sizeFrameForVarargsWithSpreadBuffer relies on the same fact, without the bit vector).
// @unsafe: turns a plain JSValue integer into a JSCellView (as JSCellView(_:_:)).
@unsafe @inline(always) public func spreadCell(_ v: UInt64, _ notCellMask: NotCellMask) -> JSCellView? {
  guard v & notCellMask == 0 else { return nil }
  let cell = unsafe JSCellView(v, notCellMask)
  return cell.jsType == LLINT_JSTYPE_CELL_BUTTERFLY ? cell : nil
}

extension MetadataEntry {
  // CallLinkInfo::updateMaxArgumentCountIncludingThisForVarargs for a varargs call's metadata (uint8_t, capped); `at`
  // is the CallLinkInfo's offset in the metadata.
  // @safe: the byte stored is a count capped at 255 (a plain value); callLinkInfo is the metadata contract (the
  // CallLinkInfo's offset in this entry).
  @safe @inline(always) public func updateVarargsMaxArgumentCount(_ argumentCountIncludingThis: UInt32, callLinkInfo: Int) {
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
  @inline(always) public var directArgumentsStructureID: UInt32 {
    load(GlobalObjectFields.directArgumentsStructure)
  }
}

extension CallFrame {
  // CallFrame::getArgumentUnsafe(i): argument i after `this`; valid up to the arity-padded parameter count
  // (max(argumentCountIncludingThis, codeBlock.numParameters) - 1).
  @inline(always) public func argumentIncludingPadding(_ i: Int, codeBlock cb: CodeBlockView) -> UInt64 {
    let bound = Swift.max(UInt(argumentCountU32), cb.numParameters)
    if _slowPath(bound == 0 || UInt(bitPattern: i) >= bound &- 1) { Builtin.int_trap() }
    return unsafe raw[LLINT_CALL_FRAME_HEADER_SLOTS &+ 1 &+ i]
  }
}

extension FreshCell {
  // DirectArguments(vm, structure, length, capacity) + finishCreation + createByCopying's stores: header, null
  // butterfly, no modified-arguments descriptor, the callee, m_length / m_minCapacity, no mapped arguments, then
  // capacity arguments from the frame. The span is the cell's own size, checked once against the capacity.
  @inlinable @inline(always) internal func initializeDirectArguments(structure: UInt, callee: UInt64, length: UInt32, capacity: UInt32,
                                                             frame: CallFrame, codeBlock: CodeBlockView) {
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
    for i in 0..<Int(capacity) { w[storage &+ i] = frame.argumentIncludingPadding(i, codeBlock: codeBlock) }
  }
}

extension VMView {
  // A DirectArguments for `frame` from heap.cellSpace's size-class allocator (allocationSize(capacity)), or nil for
  // the C++ slow path: past the size classes, an allocator not created yet, or an exhausted interval.
  // @unsafe: structureID becomes the cell's structure and capacity the number of frame words copied.
  @unsafe @inline(always) public func makeDirectArguments(structureID: UInt32, callee: UInt64, length: UInt32, capacity: UInt32,
                                           frame: CallFrame, codeBlock: CodeBlockView) -> UInt64? {
    guard let cell = cellSpaceCell(size: UInt(LLINT_DIRECT_ARGUMENTS_STORAGE_OFFSET) &+ UInt(capacity) &* 8) else { return nil }
    cell.initializeDirectArguments(structure: swift_llint_structure_base() &+ UInt(structureID), callee: callee,
                                   length: length, capacity: capacity, frame: frame, codeBlock: codeBlock)
    if _slowPath(mutatorShouldBeFenced) { swift_llint_storefence() }
    return UInt64(cell.address)
  }
}

extension VMView {
  // A cell of `size` bytes from heap.cellSpace's size-class allocator (CompleteSubspace::allocatorFor:
  // m_allocatorForSizeStep[(size + 15) / 16], as emitAllocateVariableSized); nil past the size classes, for an
  // allocator not created yet, or an exhausted interval.
  @inlinable @inline(always) internal func cellSpaceCell(size: UInt) -> FreshCell? {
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
  // @unsafe: `scope` becomes JSScope::m_next, which the views (scope-chain walks) and C++ take as a cell: the caller vouches
  // it is the current scope.
  @unsafe @inline(always) public func makeLexicalEnvironment(globalObject: GlobalObjectView, scope: UInt64, symbolTable: JSCellView,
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
  @inline(always) public var lexicalEnvironmentStructureID: UInt32 {
    load(GlobalObjectFields.lexicalEnvironmentStructure)
  }
}

extension FreshCell {
  // JSLexicalEnvironment(vm, structure, scope, symbolTable, initialValue): header, null butterfly, JSScope::m_next,
  // JSSymbolTableObject::m_symbolTable, then scopeSize variables = initialValue. One span of the cell's own size,
  // checked once against the variable count.
  @inlinable @inline(always) internal func initializeLexicalEnvironment(structure: UInt, scope: UInt64, symbolTable: UInt64,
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
  @inline(always) public var arrayAllocationProfileBits: UInt64 { u64(LLINT_NEW_ARRAY_PROFILE) }
  @inlinable @inline(always) internal func setArrayAllocationProfile(_ bits: UInt64) {
    unsafe llintMutPtr(raw).storeBytes(of: bits, toByteOffset: LLINT_NEW_ARRAY_PROFILE, as: UInt64.self)
  }
  // ArrayAllocationProfile::updateLastAllocation: replace the pointer, keep the indexing type and length hint.
  @inlinable @inline(always) internal func setArrayAllocationProfileLastArray(_ array: UInt64) {
    let keep = arrayAllocationProfileBits & ~UInt64(0xffff_ffff_ffff)
    unsafe llintMutPtr(raw).storeBytes(of: keep | array, toByteOffset: LLINT_NEW_ARRAY_PROFILE, as: UInt64.self)
  }
}

extension VMView {
  // A cell of `size` bytes from heap.auxiliarySpace's size-class allocator (butterflies), as cellSpaceCell.
  @inlinable @inline(always) internal func auxiliaryCell(size: UInt) -> FreshCell? {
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
  // @safe: the last array is ArrayAllocationProfile::m_lastArray in metadata, which only C++ and the fileprivate
  // setArrayAllocationProfileBits write.
  @safe @inline(always) public func makeArray(globalObject: GlobalObjectView, profile: MetadataEntry, count: Int, publicLength: Int? = nil,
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
        let d = Double(bitPattern: v &+ numberTag)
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
  // @safe: `count` sizes the butterfly it fills (requested >= count, and the fill traps past the allocation), and the
  // butterfly stored is the allocator's.
  @safe @inline(always) public func makeRestArray(globalObject: GlobalObjectView, count: Int, element: (Int) -> UInt64) -> UInt64? {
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
  @inlinable @inline(always) internal func initializeContiguousButterfly(count: Int, publicLength: Int, isDouble: Bool, _ numberTag: UInt64,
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
      w[1 &+ i] = isDouble ? (v >= numberTag ? Double(Int32(truncatingIfNeeded: v)).bitPattern : Double(bitPattern: v &+ numberTag).bitPattern) : v
    }
    let hole: UInt64 = isDouble ? LLINT_PNAN_BITS : 0
    if count < vectorLength { for i in count..<vectorLength { w[1 &+ i] = hole } }
    return address &+ 8
  }

  // JSArray(vm, structure, butterfly): header from the structure, the butterfly.
  @inlinable @inline(always) internal func initializeArray(structure: UInt, butterfly: UInt) {
    let blob = StructureView(structure).load(StructureFields.indexingModeOffset)
    var w = words()
    w[0] = (UInt64(structure) & LLINT_STRUCTURE_ID_MASK) | UInt64(blob) &<< 32
    w[1] = UInt64(butterfly)
  }
}

// MARK: - op_new_reg_exp (RegExpObject::create, SpeculativeJIT::compileNewRegexp)

extension GlobalObjectView {
  // JSGlobalObject::m_regExpStructure (a WriteBarrierStructureID).
  @inline(always) public var regExpStructureID: UInt32 {
    load(GlobalObjectFields.regexpStructure)
  }
}

extension VMView {
  // RegExpObject(vm, structure, regExp, areLegacyFeaturesEnabled = true) from regExpObjectSpace's LocalAllocator:
  // header, null butterfly, m_regExpAndFlags = the RegExp (no flags), m_lastIndex = 0. nil: an exhausted interval.
  // @unsafe: `regExp` becomes m_regExpAndFlags, which C++ dereferences as a RegExp: the caller vouches it is the
  // bytecode's RegExp constant.
  @unsafe @inline(always) public func makeRegExpObject(globalObject: GlobalObjectView, regExp: UInt64, numberTag: UInt64) -> UInt64? {
    guard let cell = LocalAllocatorView(raw &+ UInt(LLINT_VM_REGEXP_OBJECT_ALLOCATOR)).tryBump() else { return nil }
    cell.initializeRegExpObject(structure: swift_llint_structure_base() &+ UInt(globalObject.regExpStructureID),
                                regExp: regExp, lastIndex: numberTag)
    if _slowPath(mutatorShouldBeFenced) { swift_llint_storefence() }
    return UInt64(cell.address)
  }
}

extension FreshCell {
  @inlinable @inline(always) internal func initializeRegExpObject(structure: UInt, regExp: UInt64, lastIndex: UInt64) {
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
  // @unsafe: that word is a JSValue slot, at the offset of a JSInternalFieldObjectImpl's internal field 0, and the
  // safe setInternalField(0, _) / setProperty(0, _) store any JSValue there if called on this object, so the caller
  // vouches that the cell is a StringObject whose internal value only C++ wrote (op_get_length's jsType check, on the
  // bytecode contract that put_internal_field / put_by_id never target a StringObject's value slot).
  @unsafe @inline(always) public var stringObjectValue: JSCellView {
    JSCellView(address: load(CellFields.wrapperObjectInternalValue))
  }
}

// MARK: - op_new_array_buffer (slow_path_new_array_buffer, allocateNewArrayBuffer)

extension MetadataEntry {
  @inlinable @inline(always) internal func setArrayAllocationProfileBits(_ bits: UInt64) {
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
  // @safe: as makeArray (ArrayAllocationProfile::m_lastArray).
  @safe @inline(always) public func makeCopyOnWriteArray(globalObject: GlobalObjectView, profile: MetadataEntry, cellButterfly: JSCellView) -> UInt64? {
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
  @unsafe @inline(always) public func makeFunction(executable: UInt, structure: UInt, scope: UInt64) -> UInt64? {
    guard let cell = LocalAllocatorView(raw &+ UInt(LLINT_VM_FUNCTION_ALLOCATOR)).tryBump() else { return nil }
    cell.initializeFunction(structure: structure, executable: executable, scope: scope)
    if _slowPath(mutatorShouldBeFenced) { swift_llint_storefence() }
    return UInt64(cell.address)
  }
}

extension FreshCell {
  @inlinable @inline(always) internal func initializeFunction(structure: UInt, executable: UInt, scope: UInt64) {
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
  @inline(always) public var outOfLineSize: Int? {
    let m = load(StructureFields.maxOffset)
    if m == LLINT_STRUCTURE_USE_RARE_DATA_FLAG { return nil }
    if m == LLINT_STRUCTURE_SHORT_INVALID_OFFSET { return 0 }
    let maxOffset = Int(m)
    return maxOffset < LLINT_FIRST_OUT_OF_LINE_OFFSET ? 0 : maxOffset &- LLINT_FIRST_OUT_OF_LINE_OFFSET &+ 1
  }
}

// Structure::outOfLineCapacity(size): 0, then initialOutOfLineCapacity, then powers of two.
@inline(always) public func outOfLineCapacity(forSize size: Int) -> Int {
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
  // @unsafe: it copies oldCapacity slots from the current butterfly: the caller vouches the capacities are the
  // structure's (old) and the transition's (new).
  @unsafe @inline(always) public func growOutOfLineStorage(_ vm: VMView, oldCapacity: Int, newCapacity: Int) -> Bool {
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
      unsafe setStructureID(structureID | LLINT_NUKED_STRUCTURE_ID_BIT)
      swift_llint_storefence()
      unsafe store(CellFields.jsobjectButterflyOffset, butterfly)
      swift_llint_storefence()
    } else {
      unsafe store(CellFields.jsobjectButterflyOffset, butterfly)
    }
    return true
  }
}

extension FreshCell {
  // Property slot k (out-of-line index) lives at butterfly - 16 - 8k, so with capacity c the butterfly is base + 8c + 8
  // and slot k is word c - 1 - k of the allocation.
  @inlinable @inline(always) internal func initializePropertyStorage(oldButterfly: UInt, oldCapacity: Int, newCapacity: Int) -> UInt {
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
  @inlinable @inline(always) internal func initializePropertyStorage(oldButterfly: UInt, oldCapacity: Int, newCapacity: Int,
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
  @inline(always) public func ensureIndexedLength(_ vm: VMView, length: Int, isDouble: Bool) -> Bool {
    guard let size = structure.outOfLineSize else { return false }
    let propertyCapacity = outOfLineCapacity(forSize: size)
    let old = butterfly
    let oldVectorLength = Int(old.vectorLength)
    let wanted = Swift.max(Int(LLINT_BASE_CONTIGUOUS_VECTOR_LEN), length &+ length / 2)
    guard let storage = vm.auxiliaryCell(size: UInt((propertyCapacity &+ 1 &+ wanted) &* 8)) else { return false }
    let newButterfly = storage.initializeGrownIndexedStorage(oldButterfly: old.raw, propertyCapacity: propertyCapacity,
                                                             oldVectorLength: oldVectorLength, isDouble: isDouble)
    swift_llint_storefence()
    unsafe store(CellFields.jsobjectButterflyOffset, newButterfly)
    return true
  }
}

extension FreshCell {
  // [property slots | indexing header | elements]: the butterfly is base + 8 * (propertyCapacity + 1). The old region
  // up to the old vector end is copied word for word, the rest of the cell's vector cleared, and the header's vector
  // length set to what the cell holds.
  @inlinable @inline(always) internal func initializeGrownIndexedStorage(oldButterfly: UInt, propertyCapacity: Int, oldVectorLength: Int,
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
@inline(always) public func structureTransitionNeedsNoFiring(_ data: UInt) -> Bool {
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
  // @safe: `shape` only selects; the StructureID stored is one the global object's original array structures or the
  // structure's own transition table holds, and the indexing bits stored are that structure's own (checked equal by
  // arrayShapeTransitionTarget), not the caller's integer.
  @safe @inline(always) public func transitionOriginalArray(_ globalObject: GlobalObjectView, toShape shape: UInt8) -> Bool {
    guard let (newID, newMode) = arrayShapeTransitionTarget(globalObject, toShape: shape) else { return false }
    unsafe setStructureID(newID)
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
  @inlinable @inline(always) internal func arrayShapeTransitionTarget(_ globalObject: GlobalObjectView, toShape shape: UInt8) -> (UInt32, UInt8)? {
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
  @inline(always) public func clearIndexedVector(double: Bool) {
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
  @inline(always) public func convertFromCopyOnWrite(_ vm: VMView, _ globalObject: GlobalObjectView) -> Bool {
    guard let size = structure.outOfLineSize, size == 0 else { return false }
    let shape = indexingTypeAndMisc & LLINT_INDEXING_SHAPE_MASK
    let old = butterfly
    let vectorLength = Int(old.vectorLength)
    let wanted = Swift.max(Int(LLINT_BASE_CONTIGUOUS_VECTOR_LEN), vectorLength &+ vectorLength / 2)
    guard let storage = vm.auxiliaryCell(size: UInt((1 &+ wanted) &* 8)) else { return false }
    let fresh = storage.initializeCopiedIndexedStorage(oldButterfly: old.raw, vectorLength: vectorLength)
    swift_llint_storefence()
    let oldID = structureID
    unsafe setStructureID(oldID | LLINT_NUKED_STRUCTURE_ID_BIT)
    swift_llint_storefence()
    unsafe store(CellFields.jsobjectButterflyOffset, fresh)
    swift_llint_storefence()
    unsafe setStructureID(oldID)
    guard transitionOriginalArray(globalObject, toShape: shape) else {
      // Unreachable in practice (the caller checked the transition first); keep the object consistent.
      Builtin.int_trap()
    }
    return true
  }

  // transitionOriginalArray's checks without the transition: may this original array change shape in Swift?
  @inline(always) public func canTransitionOriginalArray(_ globalObject: GlobalObjectView, toShape shape: UInt8) -> Bool {
    arrayShapeTransitionTarget(globalObject, toShape: shape) != nil
  }
}

extension FreshCell {
  // [indexing header | elements]: the butterfly is base + 8; the header and vectorLength elements copied, the rest zero.
  @inlinable @inline(always) internal func initializeCopiedIndexedStorage(oldButterfly: UInt, vectorLength: Int) -> UInt {
    var w = words()
    if _slowPath(1 &+ vectorLength > w.count) { Builtin.int_trap() }
    for i in 0..<(1 &+ vectorLength) {
#if LLINT_COW_NEG
      w[i] = i == 0 ? llintLoad(oldButterfly &- 8) : 0  // negative control: elements dropped
#else
      w[i] = llintLoad(oldButterfly &- 8 &+ UInt(i) &* 8)
#endif
    }
    for i in (1 &+ vectorLength)..<w.count { w[i] = 0 }
    return address &+ 8
  }
}

// MARK: - Property lookup (PropertyTable::findImpl, JSObject::getOwnNonIndexPropertySlot, getPropertySlot's walk)

public enum PropertyFind { case found(Int32), absent, unknown }

extension StructureView {
  // PropertyTable::findImpl for an atom uid with its hash: the property's offset, absent, or unknown when the structure
  // has no materialized table (C++ builds it from the transition chain). Open addressing over an index vector of
  // uint8 (compact) or uint32 entry indices (0: empty); entries follow the vector, indexSize / 2 + 1 of them: compact ones
  // one word (key in the low 48 bits, offset << 8 | attributes above), others key, int32 offset, attributes.
  @inline(always) public func findProperty(_ uid: UInt, hash: UInt32) -> PropertyFind {
    let table = load(StructureFields.propertyTable)
    guard table != 0 else { return .unknown }
    guard llintLoad(table, offset: LLINT_PROPERTY_TABLE_KEY_COUNT, as: UInt32.self) != 0 else { return .absent }
    let indexSize = Int(llintLoad(table, offset: LLINT_PROPERTY_TABLE_INDEX_SIZE, as: UInt32.self))
    let mask: UInt32 = llintLoad(table, offset: LLINT_PROPERTY_TABLE_INDEX_MASK)
    let vector: UInt = llintLoad(table, offset: LLINT_PROPERTY_TABLE_INDEX_VECTOR)
    // tableCapacity() entries plus the deleted-entry slot (index capacity + 1, key PROPERTY_MAP_DELETED_ENTRY_KEY)
    // that deleted index slots point at.
    let capacity = indexSize / 2 &+ 1
    var index = Int(hash & mask)
    var probe = 0
    if vector & 1 != 0 {
      let v = vector & ~1
      let indices: Span<UInt8> = llintSpan(v, count: indexSize)
      let entries: Span<UInt64> = llintSpan(v &+ UInt(indexSize), count: capacity)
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
    let indices: Span<UInt32> = llintSpan(vector, count: indexSize)
    let entries: Span<UInt64> = llintSpan(vector &+ UInt(indexSize) &* 4, count: capacity &* 2)
    while probe < indexSize {
      let e = Int(indices[index])
      if e == 0 { return .absent }
      if entries[(e &- 1) &* 2] == UInt64(uid) { return .found(Int32(truncatingIfNeeded: entries[(e &- 1) &* 2 &+ 1])) }
      probe &+= 1
      index = (index &+ probe) & Int(mask)
    }
    return .unknown
  }

  @inline(always) public var isDictionary: Bool { bitField & 3 != 0 }
  @inline(always) public var isUncacheableDictionary: Bool { bitField & 3 == LLINT_STRUCTURE_UNCACHED_DICTIONARY_KIND }
}

extension JSCellView {
  // base.uid for an atom uid that is not an index, by property-table lookups up the prototype chain: the data
  // property's value, undefined when no object on the chain has it, nil for anything else (an object that overrides
  // getOwnPropertySlot or getPrototype, a static property table that might hold it, a structure without a table, a
  // poly-proto structure, an accessor or custom value, a chain longer than 16).
  // lookUpDataProperty(Detail): @unsafe, they turn a JSValue property slot into a JSCellView.
  @unsafe @inline(always) public func lookUpDataProperty(_ uid: PropertyUID, notCellMask: NotCellMask) -> UInt64? {
    unsafe lookUpDataPropertyDetail(uid, notCellMask: notCellMask)?.value
  }

  // lookUpDataProperty with where the value came from: its offset and whether the holder is this object (`found`
  // false: no object on the chain has it, value undefined).
  @unsafe @inline(always) public func lookUpDataPropertyDetail(_ uid: PropertyUID, notCellMask: NotCellMask)
    -> (value: UInt64, found: Bool, own: Bool, offset: Int32)? {
    let uid = uid.raw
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
          let t = unsafe JSCellView(v, notCellMask).jsType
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
        object = unsafe JSCellView(proto, notCellMask)
      }
    }
    return nil
  }

  // A resolved atom string key that is not an array index candidate (its first character is not a digit).
  @inline(always) public var isNonIndexKey: Bool {
    guard let c = fastStringChar(at: 0) else { return false }
    return c < 0x30 || c > 0x39
  }
}

// MARK: - Special own properties put by hand in C++ (RegExpObject::put lastIndex, JSArray::put length / setLength)

extension JSCellView {
  // RegExpObject::lastIndexIsWritable / getLastIndex / setLastIndex (the caller barriers a cell value).
  @inline(always) public var regExpLastIndexIsWritable: Bool {
    load(CellFields.regexpObjectRegexpAndFlags) & UInt(LLINT_REGEXP_LAST_INDEX_NOT_WRITABLE) == 0
  }
  @inline(always) public var regExpLastIndex: UInt64 {
    load(CellFields.regexpObjectLastIndex)
  }
  // @safe: a JSValue: the views make a cell of one only through @unsafe JSCellView(cell:) / JSCellView(_:_:).
  @safe @inline(always) public func setRegExpLastIndex(_ v: UInt64) {
    unsafe store(CellFields.regexpObjectLastIndex, v)
  }

  // JSArray::setLength for an Undecided / Int32 / Double / Contiguous array (not copy-on-write; length is writable
  // without ArrayStorage): unchanged; longer within the vector (the slots past publicLength are holes already) or past
  // it (ensureIndexedLength); shorter by clearing the cut slots (PNaN for Double, else empty) unless C++ would
  // reallocate instead (more than max(newLength, 64) cut). false: not taken, nothing changed.
  // @safe: it checks newLength against this butterfly's vectorLength (growing it first through
  // ensureIndexedLength) before it stores it as publicLength.
  @safe @inline(always) public func setArrayLength(_ vm: VMView, _ newLength: Int) -> Bool {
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
      unsafe butterfly.setPublicLength(UInt32(newLength))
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
    unsafe b.setPublicLength(UInt32(newLength))
    return true
  }
}


// MARK: - iterator_open fast array

extension MetadataEntry {
  // iterator_open: IterationModeMetadata::seenModes (IterationMode bits: Generic 1, FastArray 2, ...).
  @inline(always) public var iteratorOpenSeenModes: UInt16 { u16(LLINT_ITERATOR_OPEN_SEEN_MODES) }
}

extension GlobalObjectView {
  // arrayProtoValuesFunctionConcurrently: the LazyProperty's JSFunction, nil while it is lazy or initializing.
  @inline(always) public var arrayProtoValuesFunction: UInt? {
    let p = load(GlobalObjectFields.arrayProtoValues)
    return p & 3 == 0 && p != 0 ? p : nil
  }
}

// MARK: - to_string of small integers

extension VMView {
  // NumericStrings::addJSString(vm, i) for 0 <= i < 1024 when that entry's JSString exists (C++ creates it on first
  // use; a collection clears it, so a non-null entry is live): vm.numericStrings.m_smallIntCache[i].jsString.
  @inline(always) public func smallIntString(_ i: Int32) -> UInt64? {
    guard i >= 0, UInt32(i) < LLINT_SMALL_INT_STRING_COUNT else { return nil }
    let words = LLINT_SMALL_INT_STRING_ENTRY_SIZE / 8
    let entries: Span<UInt64> = llintSpan(raw &+ UInt(bitPattern: LLINT_VM_SMALL_INT_STRINGS),
                                          count: Int(LLINT_SMALL_INT_STRING_COUNT) &* words)
    let js = entries[Int(i) &* words &+ LLINT_SMALL_INT_STRING_JSSTRING / 8]
    return js != 0 ? js : nil
  }
}

extension VMView {
  // vm.smallStrings.sentinelString(): enumerator_next's end of enumeration.
  @inline(always) public var sentinelString: UInt64 {
    load(VMFields.sentinelString)
  }
}

// MARK: - op_create_cloned_arguments (ClonedArguments::createWithMachineFrame, ArgumentsMode::Cloned)

extension GlobalObjectView {
  // JSGlobalObject::m_clonedArgumentsStructure (a WriteBarrierStructureID).
  @inline(always) public var clonedArgumentsStructureID: UInt32 {
    load(GlobalObjectFields.clonedArgumentsStructure)
  }
}

extension VMView {
  // ClonedArguments::createEmpty + putDirectIndex for each argument: a cell from clonedArgumentsSpace, a butterfly with
  // the structure's property storage (length, out-of-line slot 0, = jsNumber(count)), an indexing header (public and
  // vector length = count) and the arguments, m_callee = the callee. Only for a Contiguous structure that cannot have
  // indexed accessors (having a bad time switches it to SlowPutArrayStorage). nil: C++.
  // @unsafe: `callee` becomes ClonedArguments::m_callee, which C++ takes as a cell: the caller vouches it is the frame's
  // callee. (`count` sizes the butterfly it fills.)
  @unsafe @inline(always) public func makeClonedArguments(globalObject: GlobalObjectView, callee: UInt64, count: Int, numberTag: UInt64,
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
  @inlinable @inline(always) internal func initializeClonedArgumentsButterfly(capacity: Int, count: Int, lengthValue: UInt64,
                                                                      element: (Int) -> UInt64) -> UInt {
    var w = words()
    if _slowPath(capacity &+ 1 &+ count > w.count || capacity < 1) { Builtin.int_trap() }
    for k in 0..<capacity { w[capacity &- 1 &- k] = k == 0 ? lengthValue : 0 }
    w[capacity] = UInt64(count) | UInt64(count) &<< 32
    for i in 0..<count { w[capacity &+ 1 &+ i] = element(i) }
    return address &+ UInt(capacity &+ 1) &* 8
  }
  @inlinable @inline(always) internal func initializeClonedArguments(structure: UInt, butterfly: UInt, callee: UInt64) {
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
@unsafe @inline(always) public func shadowCheckProfileBits(_ address: UInt) -> UInt16 { MetadataEntry(address).u16() }
@unsafe @inline(always) public func setShadowCheckProfileBits(_ address: UInt, _ bits: UInt16) { MetadataEntry(address).setU16(0, bits) }
#endif

// MARK: - get_by_val with an index-like string key

extension JSCellView {
  // A resolved 8-bit JSString that is a canonical array index within Int32 (parseIndex: "0", or no leading zero, all
  // digits): the index; nil otherwise (a rope, 16-bit, too long, not an index).
  @inline(always) public var stringIndexKey: Int32? {
    guard jsType == LLINT_JSTYPE_STRING else { return nil }
    let impl = load(CellFields.jsstringFiberOffset)
    guard impl & UInt(LLINT_JSSTRING_IS_ROPE_MASK) == 0,
          (StringImplView(impl).load(StringImplFields.flagsOffset)) & LLINT_STRING_IMPL_FLAG_8BIT != 0 else { return nil }
    let length = Int(StringImplView(impl).load(StringImplFields.lengthOffset))
    guard length >= 1, length <= 10 else { return nil }
    let chars: Span<UInt8> = llintSpan(StringImplView(impl).load(StringImplFields.dataOffset), count: length)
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
