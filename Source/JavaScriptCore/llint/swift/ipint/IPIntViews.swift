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

// the audited boundary for SwiftIPInt under -strict-memory-safety -Werror StrictMemorySafety.
// Every unchecked conversion of interpreter state (registers, bytecode cursor, metadata cursor, value stack,
// JSWebAssemblyInstance, Wasm memory-0 MutableRawSpan and atomic references, glue records and code addresses,
// dispatch-table Spans, and SIMD lane/vector bitcasts) is encapsulated here using constants generated in
// SwiftLLIntOffsets.h. Every other IPInt file (handlers, glue, generated) has no Unsafe*Pointer type and no raw memory
// access of its own. A primitive here that takes an address it cannot check is marked @unsafe, so each caller writes
// `unsafe` and is counted; one that checks the address, or takes it only from a source whose type carries the proof,
// is safe and says so (@safe where it converts a parameter). scripts/check-unsafe-boundary.py (run by
// compile-ipint.sh) refuses a primitive that converts an address parameter without either mark, an `unsafe` outside
// this file that does anything but call an @unsafe primitive, and a raw pointer operation outside this file.
//
// Trust model (the same as core/LLIntViews.swift's). Trusted: a view type built here (IPIntPC, IPIntMemoryBase,
// IPIntBoundsCheckingSize, IPIntAtomicRef, IPIntMemoryBounds, IPIntFastAddress, ...), whose inits are fileprivate or
// @unsafe and whose stored properties are private or fileprivate(set), so an initializer in an extension in another
// file cannot assign them (and outside this file an extension of a view type may not declare an init, nor may code
// use a Builtin other than arithmetic, vector operations and register reads, or zeroInitializer of anything but a
// declared Builtin value type, so Builtin.reinterpretCast cannot make one); a stored pointer (IPIntInstance.base,
// IPIntStack.top, ...) is fileprivate outright, so none leaves this file to ride on an `unsafe` written for an @unsafe
// call; an entry point's parameters as a register type (IPIntPC, IPIntMemoryBase, IPIntBoundsCheckingSize); and the
// machine registers read here (sp for IPIntStack(), fp for IPIntFrame, x19 for IPIntInstance(), x9 for the callee),
// because only @unsafe functions write them (IPIntRegs.setSP / setFP / setLR / setInstance / writeCallee; a raw
// Builtin register write outside this file is refused) or SavedCallee.restore() restores a ~Copyable token from
// IPIntRegs.saveCallee(). Not trusted: a plain integer, whichever register it arrived
// in. Memory 0's base (x22) and bounds-checking size (x23) arrive as typed register parameters (IPIntMemoryBase,
// IPIntBoundsCheckingSize), made only by the entry/reload reads of JSWebAssemblyInstance's C++-written memory-0
// cache, so IPIntMemoryBounds(mb, bc) is @safe and span0 / atomic0 / anySlice / anyAtomic check each access against
// that; span0 / atomic0 take the address and start as an IPIntFastAddress, which only shortMemargStart makes (start
// - address < 2^24, so the address check also bounds the start); the metadata cursor and an instance or record address
// passed as an integer are @unsafe to view. Indices from validated bytecode or
// metadata into a structure a view owns (stack slots, locals, globals, SIMD lanes, bytecode offsets, IPIntPC + Int,
// and anySlice / anyAtomic / anyAddress's memory index, which picks the base and size another memory is checked
// against) are that view's contract, marked @safe where the guard sees a parameter reach an address, and are not
// counted: a caller passing a wild index reaches any address without writing `unsafe`, except IPIntStack's slot
// accessors (trapped at UInt(i) > 8, so at most 9 slots above the trusted sp), IPIntFrame's pushLocal / setLocal
// (checked against IPIntCallee::m_numLocals), and lane/half accessors (masked to
// the 16-byte slot inside the view). A selector is not an index:
// IPIntInstance.global / setGlobal take the binding mode that decides whether the global's slot is dereferenced, and
// a mode-0 setGlobal stores any value there, so both are @unsafe. The moves of sp up (drop, dropSetInt, drop(count:)
// and dropKeepingTop) check against IPIntRegs.fp() (fp - IPINT_CALLEE_SAVE_SPACE_STACK_ALIGNED, or fp -
// IPINT_LOCALS_BASE_OFFSET for dropSetInt) with overflow checks, so repeated calls cannot move sp above the frame's
// callee-save floor: @safe. popCallTargetToRegisters (which loads x9 / x10 from the stack top) remains @unsafe. A push
// moves sp down by one slot from the sp the views trust and writes there,
// so repeated pushes write a contiguous run that ends at the stack's guard page: @safe. The value-stack and Wasm-memory
// setters store Wasm values, which no view reads as an address without `unsafe`: @safe.
// ipintCPointer hands an integer to C++, which dereferences it: C calls are outside what -strict-memory-safety checks.
// Outside this file a SwiftIPIntPtr is made only by ipintCPointer (the imported init is refused there), so each such
// integer is named at it; a uintptr_t argument to C is dereferenced unchecked all the same.
import Builtin

public typealias IPIntHandler = @convention(preserve: "x19") @convention(thin) (UInt, UInt, IPIntMemoryBase, IPIntBoundsCheckingSize, UInt, UInt, IPIntPC, UInt, UInt) -> Void

public typealias IPIntArgVector = SIMD2<UInt64>

// A Wasm entry point (BBQ / OMG), entered by a jump with the Wasm convention's registers.
public typealias IPIntWasmEntry = @convention(preserve: "x19") @convention(thin) (
  UInt, UInt, UInt, UInt, UInt, UInt, UInt, UInt, UInt,
  UInt, UInt, UInt, UInt, UInt, UInt, UInt, UInt,
  IPIntArgVector, IPIntArgVector, IPIntArgVector, IPIntArgVector,
  IPIntArgVector, IPIntArgVector, IPIntArgVector, IPIntArgVector) -> Void

public typealias IPIntTailCallCommonEntry = @convention(preserve: "x19") @convention(thin) (
  UInt, UInt, UInt, UInt, UInt, UInt, UInt, UInt, UInt, UInt, UInt, UInt, UInt, UInt) -> Void

public typealias IPIntPinballHandler = @convention(preserve: "x19") @convention(thin) (UInt, UInt, UInt, UInt, UInt, UInt,
    UInt, UInt, UInt) -> Void

public typealias IPIntWasmToJSResume = @convention(preserve: "x19") @convention(thin) (
  UInt, UInt, IPIntMemoryBase, IPIntBoundsCheckingSize, UInt, UInt, UInt, UInt, UInt, UInt) -> Void

// MARK: - Symbols defined outside Swift

// A body-less @_silgen_name declaration binds a symbol to whatever Swift signature it is given, and strict memory
// safety does not check either: `@_silgen_name("memcpy") func f(_ d: UInt, _ s: UInt, _ n: Int) -> UInt` would be
// callable with plain integers and no `unsafe`. So the declarations the IPInt needs are here, each the signature of
// the asm entry or return stub it names, and scripts/check-unsafe-boundary.py refuses one in any other file (rule 7a).
// They are entered only by `become` with a handler's own register arguments (the trust model above; a handler that
// forges them is a residual the guard does not see).

// The asm's slow paths (InPlaceInterpreter).
@_silgen_name("swift_ipint_operation_call_exception")
@convention(preserve: "x19")
public func ipintOperationCallException(_ a: UInt, _ b: UInt, _ mb: UInt, _ bc: UInt, _ c: UInt, _ mc: UInt,
                                 _ pc: IPIntPC, _ d: UInt, _ e: UInt, _ code: UInt)

@_silgen_name("swift_wasm_ipint_check_debugger_hook_and_throw_trap")
@convention(preserve: "x19")
public func ipintCheckDebuggerHookAndThrowTrap(_ a: UInt, _ b: UInt, _ mb: IPIntMemoryBase, _ bc: IPIntBoundsCheckingSize, _ c: UInt, _ mc: UInt,
                                        _ pc: IPIntPC, _ d: UInt, _ e: UInt)

// The call opcodes' common tail (the asm's .ipint_call_common).
@_silgen_name("swift_ipint_call_common")
@convention(preserve: "x19")
public func ipintCallCommon(_ a: UInt, _ b: UInt, _ mb: IPIntMemoryBase, _ bc: IPIntBoundsCheckingSize, _ c: UInt, _ mc: UInt, _ pc: IPIntPC,
                     _ d: UInt, _ e: UInt, _ entry: UInt, _ instance: UInt)

// The return stubs (interpreter/RetStub.swift, their own object).
@_silgen_name("swift_ipint_return_stub")
@convention(preserve: "x19")
public func ipintReturnStub(_ x20: UInt, _ x21: UInt, _ x22: UInt, _ x23: UInt, _ x24: UInt, _ x25: UInt, _ x26: UInt,
                     _ x27: UInt, _ x28: UInt,
                     _ r0: UInt, _ r1: UInt, _ r2: UInt, _ r3: UInt, _ r4: UInt, _ r5: UInt, _ r6: UInt, _ r7: UInt,
                     _ v0: IPIntArgVector, _ v1: IPIntArgVector, _ v2: IPIntArgVector, _ v3: IPIntArgVector,
                     _ v4: IPIntArgVector, _ v5: IPIntArgVector, _ v6: IPIntArgVector, _ v7: IPIntArgVector)

@_silgen_name("swift_ipint_return_stub_void")
@convention(preserve: "x19")
public func ipintReturnStubVoid(_ x20: UInt, _ x21: UInt, _ x22: UInt, _ x23: UInt, _ x24: UInt, _ x25: UInt, _ x26: UInt,
                         _ x27: UInt, _ x28: UInt)

@_silgen_name("swift_ipint_return_stub_gpr")
@convention(preserve: "x19")
public func ipintReturnStubGPR(_ x20: UInt, _ x21: UInt, _ x22: UInt, _ x23: UInt, _ x24: UInt, _ x25: UInt, _ x26: UInt,
                        _ x27: UInt, _ x28: UInt, _ r0: UInt)

@_silgen_name("swift_ipint_return_stub_fpr")
@convention(preserve: "x19")
public func ipintReturnStubFPR(_ x20: UInt, _ x21: UInt, _ x22: UInt, _ x23: UInt, _ x24: UInt, _ x25: UInt, _ x26: UInt,
                        _ x27: UInt, _ x28: UInt, _ v0: IPIntArgVector)

@_silgen_name("swift_ipint_wasm_ret_stub")
@convention(preserve: "x19")
public func ipintWasmRetStub(_ x20: UInt, _ x21: UInt, _ x22: UInt, _ x23: UInt, _ x24: UInt, _ x25: UInt, _ x26: UInt,
                      _ x27: UInt, _ x28: UInt,
                      _ r0: UInt, _ r1: UInt, _ r2: UInt, _ r3: UInt, _ r4: UInt, _ r5: UInt, _ r6: UInt, _ r7: UInt,
                      _ f0: Double, _ f1: Double, _ f2: Double, _ f3: Double, _ f4: Double, _ f5: Double,
                      _ f6: Double, _ f7: Double)

@_silgen_name("swift_ipint_jspi_ret_stub")
@convention(preserve: "x19")
public func ipintJSPIRetStub(_ x20: UInt, _ x21: UInt, _ x22: UInt, _ x23: UInt, _ x24: UInt, _ x25: UInt, _ x26: UInt,
                      _ x27: UInt, _ x28: UInt, _ r0: UInt)

@inlinable @inline(always) internal func ipintRawPtr(_ address: UInt) -> UnsafeRawPointer {
  UnsafeRawPointer(Builtin.inttoptr_Word(address._builtinWordValue))
}

@inlinable @inline(always) internal func ipintMutPtr(_ address: UInt) -> UnsafeMutableRawPointer {
  UnsafeMutableRawPointer(Builtin.inttoptr_Word(address._builtinWordValue))
}

@inlinable @inline(always) internal func ipintLoad<T>(_ address: UInt, offset: Int = 0, as: T.Type = T.self) -> T {
  unsafe ipintRawPtr(address).load(fromByteOffset: offset, as: T.self)
}

@inlinable @inline(always) internal func ipintStore<T>(_ address: UInt, offset: Int = 0, _ value: T) {
  unsafe ipintMutPtr(address).storeBytes(of: value, toByteOffset: offset, as: T.self)
}

// MARK: - Bytecode cursor & Span-backed dispatch tables

@safe
public struct IPIntPC {
  @usableFromInline @unsafe internal let raw: UnsafePointer<UInt8>

  @unsafe @inlinable @inline(always)
  internal init(_ raw: UnsafePointer<UInt8>) { unsafe self.raw = raw }

  // A bytecode address the glue reads from interpreter state rather than advancing a cursor: an IPIntCallee's
  // bytecode start (function entry, catch targets as offsets from it) or the PC a frame saved (return, Wasm-to-JS
  // throw). JavaScriptCore wrote each as the address of validated bytecode, as the asm's PC register held it; nothing
  // here can check that, so it is @unsafe.
  @unsafe @inline(always)
  public init(address: UInt) { unsafe self.raw = UnsafePointer<UInt8>(Builtin.inttoptr_Word(address._builtinWordValue)) }

  @inlinable @inline(always) internal func loadUnaligned<T>(_ offset: Int, as: T.Type = T.self) -> T {
    unsafe UnsafeRawPointer(raw).loadUnaligned(fromByteOffset: offset, as: T.self)
  }

  @inline(always) public var address: UInt { unsafe UInt(bitPattern: raw) }
  @inline(always) public subscript(_ offset: Int) -> UInt8 { unsafe raw[offset] }
  @inline(always) public func u8(_ offset: Int) -> UInt8 { unsafe raw[offset] }
  @inline(always) public func u16(_ offset: Int) -> UInt16 { loadUnaligned(offset) }
  @inline(always) public func u32(_ offset: Int) -> UInt32 { loadUnaligned(offset) }
  @inline(always) public func u64(_ offset: Int) -> UInt64 { loadUnaligned(offset) }
  @inline(always) public func v128(_ offset: Int) -> SIMD2<UInt64> { loadUnaligned(offset) }
  @inline(always) public func vec8x16(_ offset: Int) -> SIMD16<UInt8> { loadUnaligned(offset) }

  // The cursor moved by an instruction's length or an operand's offset: @safe on the validated-bytecode contract, as
  // u8(offset) and the other reads above; a wild offset reaches any address.
  @safe @inline(always) public static func + (lhs: IPIntPC, rhs: Int) -> IPIntPC { unsafe IPIntPC(lhs.raw + rhs) }

  // Unsigned LEB128, at most 5 bytes (validated bytecode).
  @inline(always) public func lebU32() -> (UInt32, IPIntPC) {
    var p = self, result: UInt32 = 0, shift: UInt32 = 0
    while true {
      let b = p.u8(0); p = p + 1
      result |= UInt32(b & 0x7f) << shift
      if b < 0x80 { return (result, p) }
      shift &+= 7
    }
  }

  // Signed 32-bit LEB128, at most 5 bytes.
  @inline(always) public func lebS32() -> (Int32, IPIntPC) {
    var p = self, result: UInt32 = 0, shift: UInt32 = 0
    while true {
      let b = p.u8(0); p = p + 1
      result |= UInt32(b & 0x7f) << shift
      shift &+= 7
      if b < 0x80 {
        if shift < 32 && (b & 0x40) != 0 { result |= ~0 << shift }
        return (Int32(bitPattern: result), p)
      }
    }
  }

  // Unsigned 64-bit LEB128, at most 10 bytes (a memarg's offset).
  @inline(always) public func lebU64() -> (UInt64, IPIntPC) {
    var p = self, result: UInt64 = 0, shift: UInt64 = 0
    while true {
      let b = p.u8(0); p = p + 1
      result |= UInt64(b & 0x7f) &<< shift
      if b < 0x80 { return (result, p) }
      shift &+= 7
    }
  }

  // Signed 64-bit LEB128, at most 10 bytes.
  @inline(always) public func lebS64() -> (Int64, IPIntPC) {
    var p = self, result: UInt64 = 0, shift: UInt64 = 0
    while true {
      let b = p.u8(0); p = p + 1
      result |= UInt64(b & 0x7f) &<< shift
      shift &+= 7
      if b < 0x80 {
        if shift < 64 && (b & 0x40) != 0 { result |= ~0 &<< shift }
        return (Int64(bitPattern: result), p)
      }
    }
  }

  @inline(always) public func skipLEB() -> IPIntPC {
    var p = self
    while p.u8(0) & 0x80 != 0 { p = p + 1 }
    return p + 1
  }
}

@_lifetime(immortal)
@inlinable @inline(always)
internal func makeIPIntTableSpan(_ base: UnsafeRawPointer, _ count: Int) -> Span<IPIntHandler> {
  unsafe _overrideLifetime(
    Span(_unsafeStart: base.assumingMemoryBound(to: IPIntHandler.self), count: count),
    copying: ()
  )
}

@inline(always) public func ipintSlot(_ pc: IPIntPC) -> IPIntHandler {
  unsafe makeIPIntTableSpan(swift_ipint_table(), 256)[Int(pc.u8(0))]
}
@inline(always) public func ipintConvSlot(_ index: Int) -> IPIntHandler {
  unsafe makeIPIntTableSpan(swift_ipint_conv_table(), 19)[index]
}
@inline(always) public func ipintAtomSlot(_ index: Int) -> IPIntHandler {
  unsafe makeIPIntTableSpan(swift_ipint_atom_table(), 80)[index]
}
@inline(always) public func ipintGCSlot(_ index: Int) -> IPIntHandler {
  unsafe makeIPIntTableSpan(swift_ipint_gc_table(), 31)[index]
}
@inline(always) public func ipintSimdSlot(_ index: Int) -> IPIntHandler {
  unsafe makeIPIntTableSpan(swift_ipint_simd_table(), 276)[index]
}
@inline(always) public func ipintAsmSlot(_ pc: IPIntPC) -> IPIntHandler {
  unsafe unsafeBitCast(swift_ipint_dispatch_base_address() &+ (UInt(pc.u8(0)) &<< 7), to: IPIntHandler.self)
}
// Sealed code-pointer wrappers produced only by C++ slow-path wrappers in IPIntViews.swift.
@safe
public struct IPIntTargetCodePtr {
  @usableFromInline internal let raw: UInt
  @inlinable @inline(always) internal init(_ raw: UInt) { self.raw = raw }
  @safe @inline(always) public var handler: IPIntHandler { unsafe unsafeBitCast(raw, to: IPIntHandler.self) }

  @safe @inline(always) public static func callThrowException(instance: UInt, cfr: UInt, sp: UInt, index: UInt32) -> IPIntTargetCodePtr {
    IPIntTargetCodePtr(ipint_extern_throw_exception(ipintCPointer(instance), ipintCPointer(cfr), ipintCPointer(sp), index).first)
  }
  @safe @inline(always) public static func callRethrowException(instance: UInt, cfr: UInt, tryDepth: UInt32) -> IPIntTargetCodePtr {
    IPIntTargetCodePtr(ipint_extern_rethrow_exception(ipintCPointer(instance), ipintCPointer(cfr), tryDepth).first)
  }
  @safe @inline(always) public static func callThrowRef(instance: UInt, cfr: UInt, exn: UInt64) -> IPIntTargetCodePtr {
    IPIntTargetCodePtr(ipint_extern_throw_ref(ipintCPointer(instance), ipintCPointer(cfr), exn).first)
  }
  @safe @inline(always) public static func callWasmToJSUnwind(instance: UInt, cfr: UInt) -> IPIntTargetCodePtr {
    IPIntTargetCodePtr(swift_ipint_wasm_to_js_unwind(ipintCPointer(instance), ipintCPointer(cfr)).raw)
  }
}

@safe
public struct IPIntPinballCodePtr {
  @usableFromInline internal let raw: UInt
  @inlinable @inline(always) internal init(_ raw: UInt) { self.raw = raw }
  @safe @inline(always) public var handler: IPIntPinballHandler { unsafe unsafeBitCast(raw, to: IPIntPinballHandler.self) }

  @safe @inline(always) public static func callUnwindException(frame: UInt, instance: UInt) -> IPIntPinballCodePtr {
    IPIntPinballCodePtr(slow_path_wasm_unwind_exception(ipintCPointer(frame), ipintCPointer(instance)).raw)
  }
}

@safe
public struct IPIntWasmEntryCodePtr {
  @usableFromInline internal let raw: UInt
  @inlinable @inline(always) internal init(_ raw: UInt) { self.raw = raw }
  @safe @inline(always) public var entry: IPIntWasmEntry { unsafe unsafeBitCast(raw, to: IPIntWasmEntry.self) }

  @safe @inline(always) public static func callPrologueOSR(instance: UInt, cfr: UInt) -> IPIntWasmEntryCodePtr? {
    let r = ipint_extern_prologue_osr(ipintCPointer(instance), ipintCPointer(cfr))
    guard r.first != 0 else { return nil }
    return IPIntWasmEntryCodePtr(r.first)
  }
}

// Raw integer-to-WasmEntry cast: stays @unsafe for metadata-driven tail-call marshalling in IPIntReturn.swift.
@unsafe @inline(always) public func ipintWasmEntry(_ address: UInt) -> IPIntWasmEntry {
  unsafe unsafeBitCast(address, to: IPIntWasmEntry.self)
}
@inline(always) public func ipintTailCallCommonEntry(_ entry: IPIntWasmEntry) -> IPIntTailCallCommonEntry {
  unsafe unsafeBitCast(entry, to: IPIntTailCallCommonEntry.self)
}

// MARK: - Machine registers & trap

// A ~Copyable token holding the x9 (IPIntCallee) register value saved across a C call. Only IPIntRegs.saveCallee()
// constructs one (fileprivate init, private stored property), and consuming restore() writes that value back to x9:
// @safe by construction.
@safe
public struct SavedCallee: ~Copyable {
  @usableFromInline internal let value: UInt
  @inlinable @inline(always) internal init(_ value: UInt) { self.value = value }
  @safe @inline(always) public consuming func restore() {
    Builtin.writeX9(value._builtinWordValue)
  }
}

public enum IPIntRegs {
  @inline(always) public static func sp() -> UInt { UInt(Builtin.readStackPointer()) }
  // Register writes are @unsafe: IPIntStack(), IPIntFrame and IPIntInstance() read through sp, fp and x19 on trust,
  // and lr is a return address.
  @unsafe @inline(always) public static func setSP(_ v: UInt) { Builtin.writeStackPointer(v._builtinWordValue) }
  @_alwaysEmitIntoClient @unsafe @inline(always) public static func setFP(_ v: UInt) { Builtin.writeFramePointer(v._builtinWordValue) }
  @_alwaysEmitIntoClient @unsafe @inline(always) public static func setLR(_ v: UInt) { Builtin.writeLinkRegister(v._builtinWordValue) }
  @unsafe @inline(always) public static func setInstance(_ v: UInt) { Builtin.writeX19(v._builtinWordValue) }
  @inline(always) public static func fp() -> UInt { UInt(Builtin.readFramePointer()) }
  @inline(always) public static func lr() -> UInt { UInt(Builtin.readLinkRegister()) }
  @inline(always) public static func instance() -> UInt { UInt(Builtin.readX19()) }
  @inline(always) public static func readCallee() -> UInt { UInt(Builtin.readX9()) }
  @inline(always) public static func saveCallee() -> SavedCallee { SavedCallee(UInt(Builtin.readX9())) }
  @unsafe @inline(always) public static func writeCallee(_ v: UInt) { Builtin.writeX9(v._builtinWordValue) }
  @inline(always) public static func trap() -> Never { Builtin.int_trap() }
}

// MARK: - Value stack (16-byte slots at and above sp)

@safe
public struct IPIntStack {
  @usableFromInline @unsafe internal let top: UnsafeMutableRawPointer

  @inline(always) public init() { unsafe self.top = ipintMutPtr(IPIntRegs.sp()) }

  @inlinable @inline(always) internal func loadSlot<T>(_ i: Int, byteOffset: Int = 0, as: T.Type = T.self) -> T {
    if _slowPath(UInt(bitPattern: i) > 8) { Builtin.int_trap() }
    return unsafe (top + i &* 16).load(fromByteOffset: byteOffset, as: T.self)
  }

  @inlinable @inline(always) internal func storeSlot<T>(_ i: Int, byteOffset: Int = 0, _ value: T) {
    if _slowPath(UInt(bitPattern: i) > 8) { Builtin.int_trap() }
    unsafe (top + i &* 16).storeBytes(of: value, toByteOffset: byteOffset, as: T.self)
  }

  @inline(always) public func u32(_ i: Int) -> UInt32 { loadSlot(i) }
  @inline(always) public func u64(_ i: Int) -> UInt64 { loadSlot(i) }
  @inline(always) public func v128(_ i: Int) -> SIMD2<UInt64> { loadSlot(i) }
  // Both halves as two 64-bit stores, which pair into one stp (a SIMD2 splat went through a vector register: dup + str).
  // The setters below store the caller's value into a value-stack slot: @safe, a Wasm value that no view reads as an
  // address, a bound or a code pointer without `unsafe` (popCallTargetToRegisters, the one read of the stack into
  // registers, is @unsafe). The slot index is the validated-bytecode contract, as for the reads.
  @safe @inline(always) public func setInt(_ i: Int, _ x: UInt64) {
    storeSlot(i, x)
    storeSlot(i, byteOffset: 8, x)
  }
  @safe @inline(always) public func setLow64(_ i: Int, _ x: UInt64) {
    storeSlot(i, x)
  }
  @safe @inline(always) public func setFloatBits(_ i: Int, _ bits: UInt64) {
    storeSlot(i, SIMD2<UInt64>(bits, 0))
  }
  @inline(always) public func setV128(_ i: Int, _ v: SIMD2<UInt64>) {
    storeSlot(i, v)
  }

  // SIMD vector slot accessors
  @inline(always) public func vec8x16(_ i: Int) -> SIMD16<UInt8> { loadSlot(i) }
  @inline(always) public func setVec8x16(_ i: Int, _ v: SIMD16<UInt8>) { storeSlot(i, v) }
  @inline(always) public func vec16x8(_ i: Int) -> SIMD8<UInt16> { loadSlot(i) }
  @inline(always) public func setVec16x8(_ i: Int, _ v: SIMD8<UInt16>) { storeSlot(i, v) }
  @inline(always) public func vec32x4(_ i: Int) -> SIMD4<UInt32> { loadSlot(i) }
  @inline(always) public func setVec32x4(_ i: Int, _ v: SIMD4<UInt32>) { storeSlot(i, v) }
  @inline(always) public func vec64x2(_ i: Int) -> SIMD2<UInt64> { loadSlot(i) }
  @inline(always) public func setVec64x2(_ i: Int, _ v: SIMD2<UInt64>) { storeSlot(i, v) }
  @inline(always) public func vecF32x4(_ i: Int) -> SIMD4<Float> { loadSlot(i) }
  @inline(always) public func setVecF32x4(_ i: Int, _ v: SIMD4<Float>) { storeSlot(i, v) }
  @inline(always) public func vecF64x2(_ i: Int) -> SIMD2<Double> { loadSlot(i) }
  @inline(always) public func setVecF64x2(_ i: Int, _ v: SIMD2<Double>) { storeSlot(i, v) }

  // SIMD splat stores & 64-bit half-vector loads
  @safe @inline(always) public func setSplat8(_ i: Int, _ x: UInt8) { storeSlot(i, SIMD16<UInt8>(repeating: x)) }
  @safe @inline(always) public func setSplat16(_ i: Int, _ x: UInt16) { storeSlot(i, SIMD8<UInt16>(repeating: x)) }
  @safe @inline(always) public func setSplat32(_ i: Int, _ x: UInt32) { storeSlot(i, SIMD4<UInt32>(repeating: x)) }

  @inline(always) public func half8x8(_ i: Int, _ half: Int) -> SIMD8<UInt8> { loadSlot(i, byteOffset: (half & 1) &* 8) }
  @inline(always) public func half16x4(_ i: Int, _ half: Int) -> SIMD4<UInt16> { loadSlot(i, byteOffset: (half & 1) &* 8) }
  @inline(always) public func half32x2(_ i: Int, _ half: Int) -> SIMD2<UInt32> { loadSlot(i, byteOffset: (half & 1) &* 8) }
  @inline(always) public func halfF32x2(_ i: Int, _ half: Int) -> SIMD2<Float> { loadSlot(i, byteOffset: (half & 1) &* 8) }

  // SIMD lane accessors (masked to a valid lane inside the 16-byte slot)
  @inline(always) public func laneI8(_ i: Int, _ lane: Int) -> Int8 { loadSlot(i, byteOffset: lane & 15) }
  @inline(always) public func laneU8(_ i: Int, _ lane: Int) -> UInt8 { loadSlot(i, byteOffset: lane & 15) }
  @safe @inline(always) public func setLaneU8(_ i: Int, _ lane: Int, _ v: UInt8) { storeSlot(i, byteOffset: lane & 15, v) }
  @inline(always) public func laneI16(_ i: Int, _ lane: Int) -> Int16 { loadSlot(i, byteOffset: (lane & 7) &* 2) }
  @inline(always) public func laneU16(_ i: Int, _ lane: Int) -> UInt16 { loadSlot(i, byteOffset: (lane & 7) &* 2) }
  @safe @inline(always) public func setLaneU16(_ i: Int, _ lane: Int, _ v: UInt16) { storeSlot(i, byteOffset: (lane & 7) &* 2, v) }
  @inline(always) public func laneU32(_ i: Int, _ lane: Int) -> UInt32 { loadSlot(i, byteOffset: (lane & 3) &* 4) }
  @safe @inline(always) public func setLaneU32(_ i: Int, _ lane: Int, _ v: UInt32) { storeSlot(i, byteOffset: (lane & 3) &* 4, v) }
  @inline(always) public func laneU64(_ i: Int, _ lane: Int) -> UInt64 { loadSlot(i, byteOffset: (lane & 1) &* 8) }
  @safe @inline(always) public func setLaneU64(_ i: Int, _ lane: Int, _ v: UInt64) { storeSlot(i, byteOffset: (lane & 1) &* 8, v) }

  // sp moves: drop n slots, keep top k while dropping n below, or push one new top slot.
  // A binary operator's result: pops the right operand and writes x into both halves of the left one's slot, the new
  // stack top. Addressed from the new top, the two halves pair into one stp at sp, where setInt(1, x) and drop(1)
  // copied the result into a vector register to store it (dup + str) and addressed the slot through a copy of sp.
  // Bounds s <= fp - IPINT_LOCALS_BASE_OFFSET - 16 (fp - 64), preventing unsigned wrap-around and guaranteeing
  // newSP <= fp - 48 so the 16-byte store stays strictly below the [fp - 32, fp) callee-save area: @safe.
  @safe @inline(always) public func dropSetInt(_ x: UInt64) {
    let s = unsafe UInt(bitPattern: top)
    let maxOldSP = IPIntRegs.fp() &- UInt(bitPattern: IPINT_LOCALS_BASE_OFFSET) &- 16
    if _slowPath(s > maxOldSP) { Builtin.int_trap() }
    let newSP = s &+ 16
    unsafe IPIntRegs.setSP(newSP)
    let t = unsafe ipintMutPtr(IPIntRegs.sp())
    unsafe t.storeBytes(of: x, as: UInt64.self)
    unsafe t.storeBytes(of: x, toByteOffset: 8, as: UInt64.self)
  }
  // drop: a slot count the handler writes as a constant (an operator's operands, at most 8; a larger count traps, and
  // the check folds away for a constant). Checks s <= fp - IPINT_CALLEE_SAVE_SPACE_STACK_ALIGNED - delta (fp - 32 -
  // delta), preventing unsigned wrap-around and guaranteeing newSP <= fp - 32 even under repeated calls: @safe.
  // A count read from metadata goes through drop(count:) or dropKeepingTop, which check the same fp - 32 ceiling with
  // overflow-checked arithmetic.
  @safe @inline(always) public func drop(_ n: Int) {
    if _slowPath(UInt(bitPattern: n) > 8) { Builtin.int_trap() }
    let s = unsafe UInt(bitPattern: top)
    let delta = UInt(bitPattern: n) &* 16
    let maxOldSP = IPIntRegs.fp() &- UInt(bitPattern: IPINT_CALLEE_SAVE_SPACE_STACK_ALIGNED) &- delta
    if _slowPath(s > maxOldSP) { Builtin.int_trap() }
    unsafe IPIntRegs.setSP(s &+ delta)
  }
  @safe @inline(always) public func drop(count n: Int) {
    let s = unsafe UInt(bitPattern: top)
    let (bytes, mulOv) = UInt(bitPattern: n).multipliedReportingOverflow(by: 16)
    let (newSP, addOv) = s.addingReportingOverflow(bytes)
    let fpLimit = IPIntRegs.fp() &- UInt(bitPattern: IPINT_CALLEE_SAVE_SPACE_STACK_ALIGNED)
    if _slowPath(mulOv || addOv || newSP > fpLimit) { Builtin.int_trap() }
    unsafe IPIntRegs.setSP(newSP)
  }
  @safe @inline(always) public func dropKeepingTop(toPop: UInt, toKeep: UInt) {
    let s = unsafe UInt(bitPattern: top)
    let (popBytes, popMulOv) = toPop.multipliedReportingOverflow(by: 16)
    let (newSP, popAddOv) = s.addingReportingOverflow(popBytes)
    let (keepBytes, keepMulOv) = toKeep.multipliedReportingOverflow(by: 16)
    let (endSP, endAddOv) = newSP.addingReportingOverflow(keepBytes)
    let fpLimit = IPIntRegs.fp() &- UInt(bitPattern: IPINT_CALLEE_SAVE_SPACE_STACK_ALIGNED)
    if _slowPath(popMulOv || popAddOv || keepMulOv || endAddOv || endSP > fpLimit) { Builtin.int_trap() }
    if toKeep != 0 {
      var src = s &+ keepBytes
      var dst = endSP
      repeat {
        src &-= 16
        dst &-= 16
        let v = unsafe ipintRawPtr(src).load(as: SIMD2<UInt64>.self)
        unsafe ipintMutPtr(dst).storeBytes(of: v, as: SIMD2<UInt64>.self)
      } while src > s
    }
    unsafe IPIntRegs.setSP(newSP)
  }
  // A push stores a Wasm value (as the setters above) one slot below sp and moves sp down by that one slot, from the
  // sp the views trust: repeated pushes write a contiguous run downwards and reach the stack's guard page, never a
  // chosen address. @safe.
  @safe @inline(always) public static func pushInt(_ x: UInt64) {
    let s = IPIntRegs.sp() &- 16
    unsafe ipintMutPtr(s).storeBytes(of: x, as: UInt64.self)
    unsafe ipintMutPtr(s).storeBytes(of: x, toByteOffset: 8, as: UInt64.self)
    unsafe IPIntRegs.setSP(s)
  }
  @safe @inline(always) public static func pushFloatBits(_ bits: UInt64) {
    let s = IPIntRegs.sp() &- 16
    unsafe ipintMutPtr(s).storeBytes(of: SIMD2<UInt64>(bits, 0), as: SIMD2<UInt64>.self)
    unsafe IPIntRegs.setSP(s)
  }
  @safe @inline(always) public static func pushV128(_ v: SIMD2<UInt64>) {
    let s = IPIntRegs.sp() &- 16
    unsafe ipintMutPtr(s).storeBytes(of: v, as: SIMD2<UInt64>.self)
    unsafe IPIntRegs.setSP(s)
  }
}

// MARK: - Wasm memory-0 MutableRawSpan & atomic accesses

// Typed register parameters for memory 0's base (x22, `mb`) and bounds-checking size (x23, `bc`). Both have
// fileprivate inits and fileprivate(set) stored properties so extensions outside this file cannot forge them; they
// arrive as handler register parameters or from IPIntInstance's @safe reads of C++-written memory-0 cache fields.
@safe
public struct IPIntMemoryBase {
  public let raw: UInt
  @inlinable @inline(always) internal init(_ raw: UInt) { self.raw = raw }
}

@safe
public struct IPIntBoundsCheckingSize {
  public let raw: UInt
  @inlinable @inline(always) internal init(_ raw: UInt) { self.raw = raw }
}

// Memory 0's base (x22, `mb`) and bounds-checking size (x23, `bc`), carrying the proof of their typed register
// parameters. span0 / atomic0 / anySlice / anyAtomic / anyAddress check an access against these; init is @safe.
@safe
public struct IPIntMemoryBounds {
  @usableFromInline internal let base: UInt
  @usableFromInline internal let size: UInt
  @safe @inline(always) public init(_ mb: IPIntMemoryBase, _ bc: IPIntBoundsCheckingSize) {
    self.base = mb.raw; self.size = bc.raw
  }
}

// A fast handler's memory-0 address and the access's start: start = address + a memarg's one-byte offset (h >> 8 of
// a UInt32 halfword, so below 2^24). Only IPIntMemory.shortMemargStart makes one (its init is fileprivate and its
// stored properties fileprivate(set)), so span0 / atomic0 can rely on start - address being small: their check of
// address against the bounds-checking size then also proves start did not wrap. A caller-built pair would not
// (address 0, start 2^64 - n passes both compares and reaches n - 1 bytes below the memory's base).
@safe
public struct IPIntFastAddress {
  public let address: UInt64
  public let start: UInt64
  @inlinable @inline(always) internal init(address: UInt64, start: UInt64) { self.address = address; self.start = start }
}

public enum IPIntMemory {
  // The fast path of the handlers in __TEXT,__swift_ipint, which LLInt::isWasmIPIntPC includes, so a fault in them is
  // the fault handler's OutOfBoundsMemoryAccess as in the asm IPInt: memory 0 and a one-byte flags and offset
  // (isShortMemarg of the halfword after the opcode), then the address and the access's end checked against the
  // bounds-checking size (x23, `bc`) as the asm's loadStoreMakePointerFast checks them. Past memory 0's current size
  // but below that, the access faults (guard pages) and the handler throws. No overflow checks: the offset (< 128)
  // plus size - 1 (< 8) is tiny and the bounds-checking size is far below 2^64, so addr < bc means start and end did
  // not wrap. The handler tests each condition in its own `if _slowPath(...)`, so each is a compare fused with its
  // branch: folding them into one flag (cset / cinc / orr, then one cbnz) cost gcc-loops-wasm 3% cycles in map-stage
  // dispatch bubbles (MAP_DISPATCH_BUBBLE_SLOT 4.1x) though it ran fewer instructions (pmu-w5a).
  @inline(always)
  public static func memargHalfword(_ pc: IPIntPC) -> UInt32 { UInt32(pc.u16(1)) }
  // The same for a SIMD memory op, whose memarg starts at t4 (after the 0xFD prefix and the LEB128 sub-opcode).
  @inline(always)
  public static func simdMemargHalfword(_ t4: IPIntPC) -> UInt32 { UInt32(t4.u16(0)) }
  @inline(always)
  public static func isShortMemarg(_ h: UInt32) -> Bool { (h | (h &<< 9)) & 0x18000 == 0 }
  // The address, zero-extended unless memory 0 is 64-bit, and the access's start (address + the one-byte offset).
  // @safe: any address and halfword make an IPIntFastAddress whose start is address + (h >> 8) < address + 2^24, the
  // one property span0 / atomic0 take from its type; they check the address itself.
  @safe @inline(always)
  public static func shortMemargStart(_ h: UInt32, _ addr0: UInt64) -> IPIntFastAddress {
    let addr = IPIntInstance().memory0Is64Bit ? addr0 : addr0 & 0xffff_ffff
    return IPIntFastAddress(address: addr, start: addr &+ UInt64(h &>> 8))
  }

  // A fast handler's access to memory 0: `fa` from shortMemargStart and the access's byte count. The proof is the
  // fast path's (above): address < bc, so start (address + an offset < 128) did not wrap, and start + size - 1 < bc,
  // so the access lies in [mb, mb + bc). It is repeated here, trapping if either fails; the handler has already sent
  // both cases to its slow handler with these same compares, so the optimizer folds the traps away (as for atomic0).
  // @safe: `fa` is checked here against `bounds`, whose type carries memory 0's base and bounds-checking size, and
  // `fa`'s type carries start - address < 2^24 (only shortMemargStart makes one), so address < bc means start did not
  // wrap (bc is far below 2^63). `size` needs no proof: size <= 0 traps in UInt64(size &- 1), and any positive size
  // (below 2^63) added to a start below 2^63 does not wrap, so the second compare bounds the span's end.
  @_lifetime(immortal)
  @safe @inline(always)
  public static func span0(_ fa: IPIntFastAddress, size: Int, _ bounds: IPIntMemoryBounds) -> MutableRawSpan {
    if _slowPath(fa.address >= UInt64(bounds.size)) { Builtin.int_trap() }
    if _slowPath(fa.start &+ UInt64(size &- 1) >= UInt64(bounds.size)) { Builtin.int_trap() }
    return unsafe _overrideLifetime(
      MutableRawSpan(_unsafeStart: ipintMutPtr(UInt(fa.start) &+ bounds.base), byteCount: size), copying: ())
  }

  // A memarg, `at` bytes after the opcode's pc: LEB128 flags (alignment, and bit 6 for an explicit memory index),
  // the memory index if bit 6 is set, the LEB128 64-bit offset. Returns them and the pc after the memarg.
  @inline(always)
  public static func memarg(_ pc: IPIntPC, at: Int) -> (memory: UInt32, offset: UInt64, next: IPIntPC) {
    let (flags, p1) = (pc + at).lebU32()
    var memory: UInt32 = 0
    var p = p1
    if flags & 0x40 != 0 { (memory, p) = p1.lebU32() }
    let (offset, next) = p.lebU64()
    return (memory, offset, next)
  }

  // The asm's loadStoreMakePointerSlow, for any memory: zero-extend the address unless that memory is 64-bit, add
  // the offset and size - 1 without wrapping, and check the end against the bounds-checking size (memory 0: x23;
  // another memory: its cached mapped capacity). nil: out of bounds (the caller throws OutOfBoundsMemoryAccess).
  // Past the current size but within the bounds-checking size the access faults, as above.
  // @safe: anyAddress checks `memory` against the instance's memory count and `addr0` against `bounds` (memory 0)
  // or that memory's own base and size.
  @_lifetime(immortal)
  @safe @inline(always)
  public static func anySlice(memory: UInt32, offset: UInt64, _ addr0: UInt64, size: Int, _ bounds: IPIntMemoryBounds)
      -> MutableRawSpan? {
    guard let p = anyAddress(memory: memory, offset: offset, addr0, size: size, bounds) else { return nil }
    return unsafe _overrideLifetime(MutableRawSpan(_unsafeStart: ipintMutPtr(p), byteCount: size), copying: ())
  }

  // The host address of the access anySlice checks, nil if out of bounds.
  @inline(always)
  public static func anyAddress(memory: UInt32, offset: UInt64, _ addr0: UInt64, size: Int, _ bounds: IPIntMemoryBounds) -> UInt? {
    let instance = IPIntInstance()
    let addr = instance.isMemory64(index: memory) ? addr0 : addr0 & 0xffff_ffff
    let (start, o1) = addr.addingReportingOverflow(offset)
    let (end, o2) = start.addingReportingOverflow(UInt64(size &- 1))
    if o1 || o2 { return nil }
    var base = bounds.base
    var bound = UInt64(bounds.size)
    if memory != 0 {
      let pair = instance.memoryBaseSizePair(index: memory)
      base = UInt(pair[0])
      bound = pair[1]
    }
    if end >= bound { return nil }
    return UInt(start) &+ base
  }

  // An atomic fast handler's access to memory 0: `fa` from shortMemargStart and the access's byte count. The proof is
  // the fast path's (above): address < bc, so start (address + an offset < 128) did not wrap, and start + size - 1 < bc,
  // so the access lies in [mb, mb + bc). It is repeated here, trapping if either fails; the handler has already sent
  // both cases to its slow handler with these same compares, so the optimizer folds the trap away.
  // @safe: as span0 (fa's type ties start to address; size <= 0 traps, a larger size does not wrap).
  @safe @inline(always)
  public static func atomic0(_ fa: IPIntFastAddress, size: Int, _ bounds: IPIntMemoryBounds) -> IPIntAtomicRef {
    if _slowPath(fa.address >= UInt64(bounds.size)) { Builtin.int_trap() }
    if _slowPath(fa.start &+ UInt64(size &- 1) >= UInt64(bounds.size)) { Builtin.int_trap() }
    return IPIntAtomicRef(address: UInt(fa.start) &+ bounds.base, size: size)
  }

  // An atomic slow handler's access to any memory: anyAddress's proof (memory < memoryCount, no wrap, end below that
  // memory's bounds-checking size). nil: out of bounds. @safe: as anySlice.
  @safe @inline(always)
  public static func anyAtomic(memory: UInt32, offset: UInt64, _ addr0: UInt64, size: Int, _ bounds: IPIntMemoryBounds)
      -> IPIntAtomicRef? {
    guard let p = anyAddress(memory: memory, offset: offset, addr0, size: size, bounds) else { return nil }
    return IPIntAtomicRef(address: p, size: size)
  }

  // An atomic memory op's memarg: after the 0xFE prefix and the sub-opcode. The fast handlers take the sub-opcode as
  // one byte (the Swift 0xFE prefix sends any other to the asm 0xFE slot, which decodes it and branches to the slow
  // handler through the compiled-out asm slot), so their memarg halfword is at pc + 2; the slow handlers decode the
  // LEB128 sub-opcode.
  @inline(always)
  public static func atomicMemargHalfword(_ pc: IPIntPC) -> UInt32 { UInt32(pc.u16(2)) }
  @inline(always)
  public static func atomicMemarg(_ pc: IPIntPC) -> IPIntPC { (pc + 1).lebU32().1 }

  @inline(always) public static func fenceSeqCst() { Builtin.fence_seqcst() }
}

extension MutableRawSpan {
  @inlinable @inline(always) internal func loadUnaligned0<T: BitwiseCopyable>(_ as: T.Type = T.self) -> T {
    unsafe unsafeLoadUnaligned(fromByteOffset: 0, as: T.self)
  }

  @inline(always) public func u8() -> UInt8 { loadUnaligned0() }
  @inline(always) public func i8() -> Int8 { loadUnaligned0() }
  @inline(always) public func u16() -> UInt16 { loadUnaligned0() }
  @inline(always) public func i16() -> Int16 { loadUnaligned0() }
  @inline(always) public func u32() -> UInt32 { loadUnaligned0() }
  @inline(always) public func i32() -> Int32 { loadUnaligned0() }
  @inline(always) public func u64() -> UInt64 { loadUnaligned0() }
  @inline(always) public func v128() -> SIMD2<UInt64> { loadUnaligned0() }
  @inline(always) public func half8x8() -> SIMD8<UInt8> { loadUnaligned0() }
  @inline(always) public func half16x4() -> SIMD4<UInt16> { loadUnaligned0() }
  @inline(always) public func half32x2() -> SIMD2<UInt32> { loadUnaligned0() }

  @inline(always) public mutating func storeU8(_ v: UInt8) { storeBytes(of: v, toByteOffset: 0, as: UInt8.self) }
  @inline(always) public mutating func storeU16(_ v: UInt16) { storeBytes(of: v, toByteOffset: 0, as: UInt16.self) }
  @inline(always) public mutating func storeU32(_ v: UInt32) { storeBytes(of: v, toByteOffset: 0, as: UInt32.self) }
  @inline(always) public mutating func storeU64(_ v: UInt64) { storeBytes(of: v, toByteOffset: 0, as: UInt64.self) }
  @inline(always) public mutating func storeV128(_ v: SIMD2<UInt64>) { storeBytes(of: v, toByteOffset: 0, as: SIMD2<UInt64>.self) }
}

// An atomic access to Wasm memory: a host address and the byte count the access was bounds-checked for. Only
// IPIntMemory.atomic0 and IPIntMemory.anyAtomic make one, each from its bounds proof (see them), so `address` names
// `size` bytes inside a memory's bounds-checking size. Every access goes through raw(width), the one place the address
// becomes a pointer: it traps unless the access width fits the checked size and the address is aligned to it (an
// atomic access must be naturally aligned). The handlers branch to their slow path / throw on !isAligned first and use
// the width they checked, so for them both conditions are already known and the optimizer folds the trap away (no
// brk in any atomic handler; a handler that skipped its alignment or bounds branch would get one).
@safe
public struct IPIntAtomicRef {
  @usableFromInline internal let address: UInt
  @usableFromInline internal let size: Int
  @inlinable @inline(always) internal init(address: UInt, size: Int) { self.address = address; self.size = size }

  @inline(always) public var isAligned: Bool { address & UInt(bitPattern: size &- 1) == 0 }

  @inlinable @inline(always) internal func raw(_ width: Int) -> Builtin.RawPointer {
    if _slowPath(width > size) { Builtin.int_trap() }
    if _slowPath(address & UInt(bitPattern: width &- 1) != 0) { Builtin.int_trap() }
    return Builtin.inttoptr_Word(address._builtinWordValue)
  }

  @inline(always) public func load8() -> UInt64 { UInt64(UInt8(Builtin.atomicload_seqcst_Int8(raw(1)))) }
  @inline(always) public func load16() -> UInt64 { UInt64(UInt16(Builtin.atomicload_seqcst_Int16(raw(2)))) }
  @inline(always) public func load32() -> UInt64 { UInt64(UInt32(Builtin.atomicload_seqcst_Int32(raw(4)))) }
  @inline(always) public func load64() -> UInt64 { UInt64(Builtin.atomicload_seqcst_Int64(raw(8))) }

  // The stores write a Wasm value into Wasm memory, which holds plain bytes: @safe.
  @safe @inline(always) public func store8(_ v: UInt8) { Builtin.atomicstore_seqcst_Int8(raw(1), v._value) }
  @safe @inline(always) public func store16(_ v: UInt16) { Builtin.atomicstore_seqcst_Int16(raw(2), v._value) }
  @safe @inline(always) public func store32(_ v: UInt32) { Builtin.atomicstore_seqcst_Int32(raw(4), v._value) }
  @safe @inline(always) public func store64(_ v: UInt64) { Builtin.atomicstore_seqcst_Int64(raw(8), v._value) }

  @inline(always) public func rmwAdd8(_ v: UInt8) -> UInt64 { UInt64(UInt8(Builtin.atomicrmw_add_seqcst_Int8(raw(1), v._value))) }
  @inline(always) public func rmwAdd16(_ v: UInt16) -> UInt64 { UInt64(UInt16(Builtin.atomicrmw_add_seqcst_Int16(raw(2), v._value))) }
  @inline(always) public func rmwAdd32(_ v: UInt32) -> UInt64 { UInt64(UInt32(Builtin.atomicrmw_add_seqcst_Int32(raw(4), v._value))) }
  @inline(always) public func rmwAdd64(_ v: UInt64) -> UInt64 { UInt64(Builtin.atomicrmw_add_seqcst_Int64(raw(8), v._value)) }

  @inline(always) public func rmwSub8(_ v: UInt8) -> UInt64 { UInt64(UInt8(Builtin.atomicrmw_sub_seqcst_Int8(raw(1), v._value))) }
  @inline(always) public func rmwSub16(_ v: UInt16) -> UInt64 { UInt64(UInt16(Builtin.atomicrmw_sub_seqcst_Int16(raw(2), v._value))) }
  @inline(always) public func rmwSub32(_ v: UInt32) -> UInt64 { UInt64(UInt32(Builtin.atomicrmw_sub_seqcst_Int32(raw(4), v._value))) }
  @inline(always) public func rmwSub64(_ v: UInt64) -> UInt64 { UInt64(Builtin.atomicrmw_sub_seqcst_Int64(raw(8), v._value)) }

  @inline(always) public func rmwAnd8(_ v: UInt8) -> UInt64 { UInt64(UInt8(Builtin.atomicrmw_and_seqcst_Int8(raw(1), v._value))) }
  @inline(always) public func rmwAnd16(_ v: UInt16) -> UInt64 { UInt64(UInt16(Builtin.atomicrmw_and_seqcst_Int16(raw(2), v._value))) }
  @inline(always) public func rmwAnd32(_ v: UInt32) -> UInt64 { UInt64(UInt32(Builtin.atomicrmw_and_seqcst_Int32(raw(4), v._value))) }
  @inline(always) public func rmwAnd64(_ v: UInt64) -> UInt64 { UInt64(Builtin.atomicrmw_and_seqcst_Int64(raw(8), v._value)) }

  @inline(always) public func rmwOr8(_ v: UInt8) -> UInt64 { UInt64(UInt8(Builtin.atomicrmw_or_seqcst_Int8(raw(1), v._value))) }
  @inline(always) public func rmwOr16(_ v: UInt16) -> UInt64 { UInt64(UInt16(Builtin.atomicrmw_or_seqcst_Int16(raw(2), v._value))) }
  @inline(always) public func rmwOr32(_ v: UInt32) -> UInt64 { UInt64(UInt32(Builtin.atomicrmw_or_seqcst_Int32(raw(4), v._value))) }
  @inline(always) public func rmwOr64(_ v: UInt64) -> UInt64 { UInt64(Builtin.atomicrmw_or_seqcst_Int64(raw(8), v._value)) }

  @inline(always) public func rmwXor8(_ v: UInt8) -> UInt64 { UInt64(UInt8(Builtin.atomicrmw_xor_seqcst_Int8(raw(1), v._value))) }
  @inline(always) public func rmwXor16(_ v: UInt16) -> UInt64 { UInt64(UInt16(Builtin.atomicrmw_xor_seqcst_Int16(raw(2), v._value))) }
  @inline(always) public func rmwXor32(_ v: UInt32) -> UInt64 { UInt64(UInt32(Builtin.atomicrmw_xor_seqcst_Int32(raw(4), v._value))) }
  @inline(always) public func rmwXor64(_ v: UInt64) -> UInt64 { UInt64(Builtin.atomicrmw_xor_seqcst_Int64(raw(8), v._value)) }

  @inline(always) public func rmwXchg8(_ v: UInt8) -> UInt64 { UInt64(UInt8(Builtin.atomicrmw_xchg_seqcst_Int8(raw(1), v._value))) }
  @inline(always) public func rmwXchg16(_ v: UInt16) -> UInt64 { UInt64(UInt16(Builtin.atomicrmw_xchg_seqcst_Int16(raw(2), v._value))) }
  @inline(always) public func rmwXchg32(_ v: UInt32) -> UInt64 { UInt64(UInt32(Builtin.atomicrmw_xchg_seqcst_Int32(raw(4), v._value))) }
  @inline(always) public func rmwXchg64(_ v: UInt64) -> UInt64 { UInt64(Builtin.atomicrmw_xchg_seqcst_Int64(raw(8), v._value)) }

  @inline(always) public func cmpxchg8(_ expected: UInt8, _ desired: UInt8) -> UInt64 {
    UInt64(UInt8(Builtin.cmpxchg_seqcst_seqcst_Int8(raw(1), expected._value, desired._value).0))
  }
  @inline(always) public func cmpxchg16(_ expected: UInt16, _ desired: UInt16) -> UInt64 {
    UInt64(UInt16(Builtin.cmpxchg_seqcst_seqcst_Int16(raw(2), expected._value, desired._value).0))
  }
  @inline(always) public func cmpxchg32(_ expected: UInt32, _ desired: UInt32) -> UInt64 {
    UInt64(UInt32(Builtin.cmpxchg_seqcst_seqcst_Int32(raw(4), expected._value, desired._value).0))
  }
  @inline(always) public func cmpxchg64(_ expected: UInt64, _ desired: UInt64) -> UInt64 {
    UInt64(Builtin.cmpxchg_seqcst_seqcst_Int64(raw(8), expected._value, desired._value).0)
  }
}

// MARK: - Metadata, JSWebAssemblyInstance, Wasm frame & C-call boundary

@safe
public struct IPIntMetadata {
  @usableFromInline @unsafe internal let base: UnsafeRawPointer
  // mc: the metadata cursor register a handler was entered with (or one the glue reloaded); not checkable here.
  @unsafe @inline(always) public init(_ mc: UInt) { unsafe self.base = ipintRawPtr(mc) }
  @inlinable @inline(always) internal func loadUnaligned<T>(_ offset: Int, as: T.Type = T.self) -> T {
    unsafe base.loadUnaligned(fromByteOffset: offset, as: T.self)
  }
  @inline(always) public func u8(_ offset: Int) -> UInt8 { loadUnaligned(offset) }
  @inline(always) public func u16(_ offset: Int) -> UInt16 { loadUnaligned(offset) }
  @inline(always) public func u32(_ offset: Int) -> UInt32 { loadUnaligned(offset) }
  @inline(always) public func i32(_ offset: Int) -> Int32 { loadUnaligned(offset) }
  @inline(always) public func u64(_ offset: Int) -> UInt64 { loadUnaligned(offset) }
  @inline(always) public func tailCallBytecode(_ rttOffset: Int) -> UInt {
    let rtt = unsafe base.loadUnaligned(fromByteOffset: rttOffset, as: UInt.self)
    return ipintLoad(rtt, offset: IPINT_RTT_TAIL_CALL_BYTECODE_OFFSET, as: UInt.self)
      &+ UInt(bitPattern: IPINT_SHARED_BYTECODE_DATA_OFFSET)
  }
}

@safe
public struct IPIntInstance {
  @usableFromInline @unsafe internal let base: UnsafeRawPointer
  @inline(always) public init() { unsafe self.base = ipintRawPtr(IPIntRegs.instance()) }
  // Another instance than x19's (a frame's CodeBlock slot, a callee's): not checkable here.
  @unsafe @inline(always) public init(_ address: UInt) { unsafe self.base = ipintRawPtr(address) }

  @inlinable @inline(always) internal func loadField<T>(_ offset: Int, as: T.Type = T.self) -> T {
    unsafe base.load(fromByteOffset: offset, as: T.self)
  }

  @inlinable @inline(always) internal var moduleInformation: UInt {
    loadField(IPINT_INSTANCE_MODULE_INFORMATION_OFFSET)
  }
  @inlinable @inline(always) internal var memoryCount: UInt32 {
    ipintLoad(moduleInformation, offset: IPINT_MODULE_INFO_MEMORIES_SIZE_OFFSET)
  }
  @inlinable @inline(always) internal var globalCount: UInt32 {
    ipintLoad(moduleInformation, offset: IPINT_MODULE_INFO_GLOBALS_SIZE_OFFSET)
  }

  @inline(always) public var memory0Is64Bit: Bool {
    loadField(IPINT_INSTANCE_MEMORY_IS_MEMORY64_OFFSET, as: UInt8.self) & 1 != 0
  }
  @inline(always) public func isMemory64(_ memIdx: UInt8) -> Bool {
    isMemory64(index: UInt32(memIdx))
  }
  @inline(always) public var memory0Size: UInt64 {
    loadField(IPINT_INSTANCE_CACHED_MEMORY0_SIZE_OFFSET)
  }
  @inline(always) public var memoryBaseSizePair: SIMD2<UInt64> {
    loadField(IPINT_INSTANCE_CACHED_MEMORY_BASE_SIZE_PAIR0_OFFSET)
  }
  // Memory 0's cached {base, bounds-checking size}, which only C++ writes: produces the typed register parameters for
  // entry and reload glue. The Words form loads two UInt words (ldp) rather than a vector load.
  @inline(always) public var memory0Registers: (base: IPIntMemoryBase, size: IPIntBoundsCheckingSize) {
    let pair = memoryBaseSizePair
    return (IPIntMemoryBase(swift_llint_caged_primitive(UInt(pair[0]))), IPIntBoundsCheckingSize(UInt(pair[1])))
  }
  @inline(always) public var memory0RegistersWords: (base: IPIntMemoryBase, size: IPIntBoundsCheckingSize) {
    let pair = unsafe UInt(bitPattern: base) &+ UInt(bitPattern: IPINT_INSTANCE_CACHED_MEMORY_BASE_SIZE_PAIR0_OFFSET)
    let b = swift_llint_caged_primitive(ipintLoad(pair, as: UInt.self))
    let s: UInt = ipintLoad(pair &+ 8)
    return (IPIntMemoryBase(b), IPIntBoundsCheckingSize(s))
  }
  // Any memory, by its full index (a memarg's): JSWebAssemblyInstance's memory-64 bitmap, and its cached
  // {base pointer, mapped capacity} pair (the asm's bounds-checking size for that memory), checked against
  // ModuleInformation::memories.size().
  @inline(always) public func isMemory64(index: UInt32) -> Bool {
    if _slowPath(index >= memoryCount) { Builtin.int_trap() }
    let off = IPINT_INSTANCE_MEMORY_IS_MEMORY64_OFFSET + Int(index >> 6) &* 8
    let bits: UInt64 = loadField(off)
    return (bits &>> UInt64(index & 63)) & 1 != 0
  }
  @inline(always) public func memoryBaseSizePair(index: UInt32) -> SIMD2<UInt64> {
    if _slowPath(index >= memoryCount) { Builtin.int_trap() }
    let off = IPINT_INSTANCE_CACHED_MEMORY_BASE_SIZE_PAIR0_OFFSET + Int(index) &* 16
    return loadField(off)
  }

  @unsafe @inlinable @inline(always) internal func globalPtr(index: Int, bindingMode: UInt8) -> UnsafeMutableRawPointer {
    if _slowPath(UInt(bitPattern: index) >= UInt(globalCount)) { Builtin.int_trap() }
    let globals = unsafe base.load(fromByteOffset: IPINT_INSTANCE_GLOBALS_OFFSET, as: UnsafeMutableRawPointer.self)
    let slot = unsafe globals + index &* 16
    return unsafe bindingMode == 0 ? slot : slot.load(as: UnsafeMutableRawPointer.self)
  }
  // global / setGlobal: a global index from validated module metadata (below the instance's global count), and that
  // global's binding mode from the same metadata. @unsafe: the binding mode decides whether the slot is dereferenced
  // (a portable binding holds a pointer to the value), and a mode-0 setGlobal stores any value in the slot, so a
  // caller passing mode 1 for an inline global reads and writes 16 bytes at any address. The caller vouches that the
  // mode is the global's own (GlobalMetadata's bindingMode).
  @unsafe @inline(always) public func global(index: Int, bindingMode: UInt8) -> SIMD2<UInt64> {
    unsafe UnsafeRawPointer(globalPtr(index: index, bindingMode: bindingMode)).load(as: SIMD2<UInt64>.self)
  }
  @unsafe @inline(always) public func setGlobal(index: Int, bindingMode: UInt8, _ v: SIMD2<UInt64>) {
    unsafe globalPtr(index: index, bindingMode: bindingMode).storeBytes(of: v, as: SIMD2<UInt64>.self)
  }
}

public enum IPIntFrame {
  // @safe: a Wasm::ExceptionType code, which C++ reads as a value (a switch over the exception types).
  @safe @inline(always) public static func setExceptionCode(_ code: UInt32) {
    ipintStore(IPIntRegs.fp() &+ UInt(bitPattern: LLINT_CALL_FRAME_ARG_COUNT_SLOT), code)
  }

  @inline(always) public static func saveCallSiteIndex(_ pc: IPIntPC) {
    let start: UInt = ipintLoad(IPIntRegs.readCallee(), offset: IPINT_CALLEE_BYTECODE_OFFSET)
    ipintStore(IPIntRegs.fp() &+ UInt(bitPattern: LLINT_CALL_FRAME_CALL_SITE_INDEX_OFFSET),
               UInt32(truncatingIfNeeded: pc.address &- start))
  }

  // pushLocal / setLocal: unsigned bounds check against IPIntCallee::m_numLocals (arguments + declared locals),
  // which is <= m_localSizeToAlloc (rounded up to a multiple of 2) allocated by IPIntEntry below fp - IPINT_LOCALS_BASE_OFFSET.
  // Any index >= m_numLocals (including wrap-around / negative bit patterns) traps via Builtin.int_trap().
  @inlinable @inline(always) internal static func localAddress(_ index: UInt) -> UInt {
    let numLocals: UInt32 = ipintLoad(unboxedCalleeAddress(), offset: IPINT_CALLEE_NUM_LOCALS_OFFSET)
    if _slowPath(index >= UInt(numLocals)) { Builtin.int_trap() }
    return IPIntRegs.fp() &- UInt(bitPattern: IPINT_LOCALS_BASE_OFFSET) &- index &* 16
  }

  @safe @inline(always) public static func pushLocal(_ index: UInt) {
    IPIntStack.pushV128(ipintLoad(localAddress(index)))
  }

  @safe @inline(always) public static func setLocal(_ index: UInt, _ v: SIMD2<UInt64>) {
    ipintStore(localAddress(index), v)
  }

  @inlinable @inline(always) internal static func unboxedCalleeAddress() -> UInt {
    ipintLoad(IPIntRegs.fp() &+ UInt(bitPattern: IPINT_UNBOXED_CALLEE_STACK_SLOT))
  }

  @inline(always) public static func calleeBytecodeEnd() -> UInt {
    ipintLoad(unboxedCalleeAddress(), offset: IPINT_CALLEE_BYTECODE_END_OFFSET)
  }

  // Increments IPIntCallee's loop tier-up counter; returns true if >= 0 (hand back to asm to tier up).
  @inline(always) public static func bumpLoopTierUpCounter() -> Bool {
    let counterAddr = unboxedCalleeAddress() &+ UInt(bitPattern: IPINT_CALLEE_TIER_UP_COUNTER_OFFSET)
    let n: Int32 = ipintLoad(counterAddr) &+ 1
    if _slowPath(n >= 0) { return true }
    ipintStore(counterAddr, n)
    return false
  }

  // @unsafe: writes x10 / x9 with the two words at the stack top, which a call's prepare handler pushed (from the
  // checked table or call_ref target), but which any code could have pushed with IPIntStack.pushInt, and
  // saveCallSiteIndex then reads through x9.
  @unsafe @inline(always) public static func popCallTargetToRegisters() {
    let sp = IPIntRegs.sp()
    let callee: UInt = ipintLoad(sp)
    let functionInfo: UInt = ipintLoad(sp, offset: 8)
    unsafe IPIntRegs.setSP(sp &+ 16)
    Builtin.writeX10(callee._builtinWordValue)
    Builtin.writeX9(functionInfo._builtinWordValue)
  }

  // @safe: writes x9 with the frame's own unboxed callee slot.
  @safe @inline(always) public static func reloadCalleeRegister() {
    Builtin.writeX9(unboxedCalleeAddress()._builtinWordValue)
  }

  // instance: the JSWebAssemblyInstance whose VM's top entry frame gets the callee saves; not checkable here.
  @unsafe @inline(always) public static func saveCalleeSavesToEntryFrame(
    _ instance: UInt, _ a: UInt, _ b: UInt, _ mb: IPIntMemoryBase, _ bc: IPIntBoundsCheckingSize, _ c: UInt, _ mc: UInt,
    _ pc: IPIntPC, _ d: UInt, _ e: UInt
  ) {
    let vm = unsafe ipintRawPtr(instance).load(fromByteOffset: IPINT_INSTANCE_VM_OFFSET, as: UInt.self)
    let top = unsafe ipintRawPtr(vm).load(fromByteOffset: LLINT_VM_TOP_ENTRY_FRAME, as: UInt.self)
    let delta = UInt(bitPattern: LLINT_VM_ENTRY_RECORD_SIZE &- LLINT_VM_ENTRY_RECORD_CALLEE_SAVE_BUFFER)
    let buf = unsafe ipintMutPtr(top &- delta).assumingMemoryBound(to: UInt64.self)
    unsafe buf[0] = UInt64(instance); unsafe buf[1] = UInt64(a)
    unsafe buf[2] = UInt64(b);        unsafe buf[3] = UInt64(mb.raw)
    unsafe buf[4] = UInt64(bc.raw);   unsafe buf[5] = UInt64(c)
    unsafe buf[6] = UInt64(mc);       unsafe buf[7] = UInt64(pc.address)
    unsafe buf[8] = UInt64(d);        unsafe buf[9] = UInt64(e)
    unsafe Builtin.storeD8ToD15((buf + 10)._rawValue)
  }
}

// arrRef: a non-null array reference the caller has type-checked; @unsafe, any integer is read as an array.
@unsafe @inline(always) public func ipintWasmArrayLength(_ arrRef: UInt64) -> UInt32 {
  unsafe ipintRawPtr(UInt(arrRef)).load(fromByteOffset: IPINT_WASM_ARRAY_SIZE_OFFSET, as: UInt32.self)
}

@inline(always) public func ipintCPointer(_ address: UInt) -> SwiftIPIntPtr {
  SwiftIPIntPtr(raw: address)
}

// MARK: - Typed fixed-layout glue records (GlueRecord)

// A typed view over a fixed-layout IPInt glue stack record (frame record, callee-save buffer, PinballHandlerContext,
// VMEntryRecord, or IPInt entry frame). Constructed only from trusted registers (IPIntRegs.sp() after reserving the
// record's fixed byte size, or IPIntRegs.fp() / IPIntRegs.sp() at a known fixed layout). Every accessor checks that
// [offset, offset + width) lies within [minOffset, maxOffset) (trapping via Builtin.int_trap() if out of bounds);
// for static offsets and constant record layouts, LLVM folds the check away completely.
@safe
public struct GlueRecord {
  public let base: UInt
  @usableFromInline internal let minOffset: Int
  @usableFromInline internal let maxOffset: Int

  @inlinable @inline(always) internal init(base: UInt, minOffset: Int = 0, maxOffset: Int) {
    self.base = base
    self.minOffset = minOffset
    self.maxOffset = maxOffset
  }

  @inlinable @inline(always) internal static var calleeSaveBufferSize: Int {
    (Int(IPINT_NUMBER_OF_CALLEE_SAVES_REGISTERS) &* 8 &+ 15) & ~15
  }

  @inlinable @inline(always) internal static var pinballContextSize: Int {
    (Int(IPINT_PINBALL_CONTEXT_SIZE) &+ 15) & ~15
  }

  @inlinable @inline(always) internal func checkRange(_ offset: Int, width: Int) {
    let span = maxOffset &- minOffset
    if _slowPath(
      UInt(bitPattern: width) > UInt(bitPattern: span)
        || UInt(bitPattern: offset &- minOffset) > UInt(bitPattern: span &- width)
    ) {
      Builtin.int_trap()
    }
  }

  // MARK: - Constructors from trusted registers (SP / FP)

  // @unsafe reservations: decrement SP without a stack-limit check.
  // Reserve a 16-byte frame record below SP (sp -= 16) -> [sp, sp + 16).
  @unsafe @inline(always) public static func reserveFrameRecord() -> GlueRecord {
    let frame = IPIntRegs.sp() &- 16
    unsafe IPIntRegs.setSP(frame)
    return GlueRecord(base: frame, maxOffset: 16)
  }

  // Reserve a 16-byte frame record below SP (sp -= 16) and reload SP -> [sp, sp + 16).
  @unsafe @inline(always) public static func reserveFrameRecordReloadSP() -> GlueRecord {
    unsafe IPIntRegs.setSP(IPIntRegs.sp() &- 16)
    return GlueRecord(base: IPIntRegs.sp(), maxOffset: 16)
  }

  // Reserve a 16-byte pair below this record (sp = base - 16) -> [base - 16, base).
  @unsafe @inline(always) public func reservePairBelow() -> GlueRecord {
    let slot = base &- 16
    unsafe IPIntRegs.setSP(slot)
    return GlueRecord(base: slot, maxOffset: 16)
  }

  // Reserve the 16-byte-aligned callee-save buffer (144 bytes) below this record (sp = base - 144).
  @unsafe @inline(always) public func reserveCalleeSaveBufferBelow() -> GlueRecord {
    let sz = GlueRecord.calleeSaveBufferSize
    let buf = base &- UInt(bitPattern: sz)
    unsafe IPIntRegs.setSP(buf)
    return GlueRecord(base: buf, maxOffset: sz)
  }

  // Reserve the 16-byte-aligned PinballHandlerContext below this record (sp = base - pinballContextSize).
  @unsafe @inline(always) public func reservePinballContextBelow() -> GlueRecord {
    let sz = GlueRecord.pinballContextSize
    unsafe IPIntRegs.setSP(base &- UInt(bitPattern: sz))
    return GlueRecord(base: IPIntRegs.sp(), maxOffset: sz)
  }

  // Reserve the IPInt entry callee-save space below this frame record (sp = base - 32) -> [base - 32, base + 48).
  @unsafe @inline(always) public func reserveIPIntEntryCalleeSaves() -> GlueRecord {
    let below = IPINT_CALLEE_SAVE_SPACE_STACK_ALIGNED
    unsafe IPIntRegs.setSP(base &- UInt(bitPattern: below))
    return GlueRecord(base: base, minOffset: -below, maxOffset: 48)
  }

  // Non-chainable static views anchored directly at FP or SP (read-only via @safe loadUInt/loadDouble/subrecord).
  // View the PinballHandlerContext directly above the sentinel frame record at FP: [fp + 16, fp + 16 + pinballContextSize).
  @safe @inline(always) public static func pinballContextAboveFP() -> GlueRecord {
    GlueRecord(base: IPIntRegs.fp() &+ 16, maxOffset: pinballContextSize)
  }

  // View the VMEntryRecord directly below the sentinel frame record at FP: [fp - LLINT_VM_ENTRY_RECORD_SIZE, fp).
  @safe @inline(always) public static func vmEntryRecordBelowFP() -> GlueRecord {
    let sz = LLINT_VM_ENTRY_RECORD_SIZE
    return GlueRecord(base: IPIntRegs.fp() &- UInt(bitPattern: sz), maxOffset: sz)
  }

  // View the PinballHandlerContext directly below the frame record at FP: [fp - pinballContextSize, fp).
  @safe @inline(always) public static func pinballContextBelowFP() -> GlueRecord {
    let sz = pinballContextSize
    return GlueRecord(base: IPIntRegs.fp() &- UInt(bitPattern: sz), maxOffset: sz)
  }

  // View the 16-byte frame record at FP: [fp, fp + 16).
  @safe @inline(always) public static func frameRecordAtFP() -> GlueRecord {
    GlueRecord(base: IPIntRegs.fp(), maxOffset: 16)
  }

  // View the 32-byte frame record + saved pair above FP: [fp, fp + 32).
  @safe @inline(always) public static func frameRecordWithPairAtFP() -> GlueRecord {
    GlueRecord(base: IPIntRegs.fp(), maxOffset: 32)
  }

  // View the 48-byte pretend throwing frame at FP: [fp, fp + 48).
  @safe @inline(always) public static func pretendThrowingFrameAtFP() -> GlueRecord {
    GlueRecord(base: IPIntRegs.fp(), maxOffset: 48)
  }

  // View the 16-byte pair at SP: [sp, sp + 16).
  @safe @inline(always) public static func pairAtSP() -> GlueRecord {
    GlueRecord(base: IPIntRegs.sp(), maxOffset: 16)
  }

  // View the PinballHandlerContext at SP: [sp, sp + pinballContextSize).
  @safe @inline(always) public static func pinballContextAtSP() -> GlueRecord {
    GlueRecord(base: IPIntRegs.sp(), maxOffset: pinballContextSize)
  }

  // View the IPInt entry frame around FP: [fp - 32, fp + 48).
  @safe @inline(always) public static func ipintEntryFrameAtFP() -> GlueRecord {
    GlueRecord(base: IPIntRegs.fp(), minOffset: -IPINT_CALLEE_SAVE_SPACE_STACK_ALIGNED, maxOffset: 48)
  }

  // MARK: - Sub-records and static-offset accessors (checks fold for constant offsets)

  @safe @inline(always) public func subrecord(at offset: Int, size subSize: Int) -> GlueRecord {
    if _slowPath(
      UInt(bitPattern: subSize) > UInt(bitPattern: maxOffset &- minOffset)
        || UInt(bitPattern: offset &- minOffset) > UInt(bitPattern: maxOffset &- minOffset &- subSize)
    ) {
      Builtin.int_trap()
    }
    return GlueRecord(base: base &+ UInt(bitPattern: offset), maxOffset: subSize)
  }

  @safe @inline(always) public func loadUInt(at offset: Int) -> UInt {
    checkRange(offset, width: 8)
    return ipintLoad(base &+ UInt(bitPattern: offset))
  }

  @safe @inline(always) public func loadDouble(at offset: Int) -> Double {
    checkRange(offset, width: 8)
    return ipintLoad(base &+ UInt(bitPattern: offset))
  }

  // @unsafe stores and callee-save register reload: glue records overlap trusted frame-header/callee-save slots
  // (callerFP, returnPC, instance, callee, saved MC/PC) and loadD8ToD15 overwrites machine registers d8..d15.
  @unsafe @inline(always) public func storeUInt(at offset: Int, _ value: UInt) {
    checkRange(offset, width: 8)
    ipintStore(base &+ UInt(bitPattern: offset), value)
  }

  @unsafe @inline(always) public func storeUInt32(at offset: Int, _ value: UInt32) {
    checkRange(offset, width: 4)
    ipintStore(base &+ UInt(bitPattern: offset), value)
  }

  @unsafe @inline(always) public func storeDouble(at offset: Int, _ value: Double) {
    checkRange(offset, width: 8)
    ipintStore(base &+ UInt(bitPattern: offset), value)
  }

  // Store/load d8..d15 (64 bytes at offset 80) in a 144-byte callee-save buffer.
  @unsafe @inline(always) public func storeCalleeSaveD8ToD15() {
    checkRange(80, width: 64)
    unsafe Builtin.storeD8ToD15(ipintMutPtr(base &+ 80)._rawValue)
  }

  @unsafe @inline(always) public func loadCalleeSaveD8ToD15() {
    checkRange(80, width: 64)
    unsafe Builtin.loadD8ToD15(ipintRawPtr(base &+ 80)._rawValue)
  }
}

// MARK: - Glue records by address

// The IPInt glue (catch entries, function entry, return, Wasm-to-JS, JSPI) reads and writes fields of records it
// reaches from the frame pointer, the value-stack pointer, the metadata cursor and the JavaScriptCore objects those
// name: CallFrame slots, the IPIntCallee, CallLinkInfo, the JSPI pinball context and the stack slices it implants. Their
// addresses and field offsets are JavaScriptCore's (SwiftLLIntOffsets.h), as the asm used them with loadp / storep, and
// every field is naturally aligned. This is the one place such an address becomes a pointer (the glue files' short
// per-file helpers, ipintEntryLoad, retStore, w2jLoad etc., forward here). Nothing here can check the address, so
// each primitive is @unsafe: the per-file helpers are @unsafe too, and every access the glue makes writes `unsafe`.
public enum IPIntRecord {
  @unsafe @inline(always) public static func load<T: BitwiseCopyable>(_ address: UInt, as: T.Type = T.self) -> T {
    ipintLoad(address)
  }
  @unsafe @inline(always) public static func store<T: BitwiseCopyable>(_ address: UInt, _ value: T) {
    ipintStore(address, value)
  }
  // d8..d15 to / from a callee-save buffer (a VM entry frame's, a JSPI context's): eight 8-byte slots at address.
  @unsafe @inline(always) public static func storeD8ToD15(to address: UInt) {
    unsafe Builtin.storeD8ToD15(ipintMutPtr(address)._rawValue)
  }
  @unsafe @inline(always) public static func loadD8ToD15(from address: UInt) {
    unsafe Builtin.loadD8ToD15(ipintMutPtr(address)._rawValue)
  }
}

// The Wasm-to-JS call (IPIntWasmToJS.swift): a call of target that returns to resume, with the twelve argument
// registers. target is a CallLinkInfo's call destination or the default call trampoline: @unsafe.
@_alwaysEmitIntoClient @unsafe @inline(always)
public func ipintCallReturningTo(_ target: UInt, _ resume: IPIntWasmToJSResume, _ a: UInt, _ b: UInt, _ mb: UInt, _ bc: UInt,
                          _ c: UInt, _ mc: UInt, _ pc: UInt, _ d: UInt, _ e: UInt, _ x0: UInt, _ x1: UInt, _ x2: UInt) {
  unsafe Builtin.callReturningTo(
    ipintRawPtr(target)._rawValue, unsafeBitCast(resume, to: UnsafeRawPointer.self)._rawValue,
    a._builtinWordValue, b._builtinWordValue, mb._builtinWordValue, bc._builtinWordValue, c._builtinWordValue,
    mc._builtinWordValue, pc._builtinWordValue, d._builtinWordValue, e._builtinWordValue,
    x0._builtinWordValue, x1._builtinWordValue, x2._builtinWordValue)
}

// MARK: - Unchecked in-range float-to-int truncations & pure SIMD register bitcasts

@inline(always) public func ipintTruncF32ToI32(_ x: Float) -> Int32 { Int32(Builtin.fptosi_FPIEEE32_Int32(x._value)) }
@inline(always) public func ipintTruncF32ToU32(_ x: Float) -> UInt32 { UInt32(Builtin.fptoui_FPIEEE32_Int32(x._value)) }
@inline(always) public func ipintTruncF64ToI32(_ x: Double) -> Int32 { Int32(Builtin.fptosi_FPIEEE64_Int32(x._value)) }
@inline(always) public func ipintTruncF64ToU32(_ x: Double) -> UInt32 { UInt32(Builtin.fptoui_FPIEEE64_Int32(x._value)) }
@inline(always) public func ipintTruncF32ToI64(_ x: Float) -> Int64 { Int64(Builtin.fptosi_FPIEEE32_Int64(x._value)) }
@inline(always) public func ipintTruncF32ToU64(_ x: Float) -> UInt64 { UInt64(Builtin.fptoui_FPIEEE32_Int64(x._value)) }
@inline(always) public func ipintTruncF64ToI64(_ x: Double) -> Int64 { Int64(Builtin.fptosi_FPIEEE64_Int64(x._value)) }
@inline(always) public func ipintTruncF64ToU64(_ x: Double) -> UInt64 { UInt64(Builtin.fptoui_FPIEEE64_Int64(x._value)) }

@inline(always) public func ipintSplat8x16(_ x: UInt8) -> SIMD16<UInt8> {
  SIMD16<UInt8>(repeating: x)
}
@inline(always) public func ipintSplat16x8(_ x: UInt16) -> SIMD8<UInt16> {
  SIMD8<UInt16>(repeating: x)
}
@inline(always) public func ipintSplat32x4(_ x: UInt32) -> SIMD4<UInt32> {
  SIMD4<UInt32>(repeating: x)
}
@inline(always) public func ipintSplat64x2(_ x: UInt64) -> SIMD2<UInt64> {
  SIMD2<UInt64>(repeating: x)
}
@inline(always) public func ipintVec8x16(_ lo: UInt64, _ hi: UInt64) -> SIMD16<UInt8> {
  unsafe unsafeBitCast(SIMD2<UInt64>(lo, hi), to: SIMD16<UInt8>.self)
}
@inline(always) public func ipintVec16x8(_ lo: UInt64, _ hi: UInt64) -> SIMD8<UInt16> {
  unsafe unsafeBitCast(SIMD2<UInt64>(lo, hi), to: SIMD8<UInt16>.self)
}
@inline(always) public func ipintVec32x4(_ a: UInt32, _ b: UInt32, _ c: UInt32, _ d: UInt32) -> SIMD4<UInt32> {
  SIMD4<UInt32>(a, b, c, d)
}
@inline(always) public func ipintAsV128(_ v: SIMD16<UInt8>) -> SIMD2<UInt64> {
  unsafe unsafeBitCast(v, to: SIMD2<UInt64>.self)
}
@inline(always) public func ipintAsVec8x8(_ x: UInt64) -> SIMD8<UInt8> {
  unsafe unsafeBitCast(x, to: SIMD8<UInt8>.self)
}
@inline(always) public func ipintBits64(_ v: SIMD8<UInt8>) -> UInt64 {
  unsafe unsafeBitCast(v, to: UInt64.self)
}
@inline(always) public func ipintBits64(_ v: SIMD4<UInt16>) -> UInt64 {
  unsafe unsafeBitCast(v, to: UInt64.self)
}
@inline(always) public func ipintBits64(_ v: SIMD2<UInt32>) -> UInt64 {
  unsafe unsafeBitCast(v, to: UInt64.self)
}
@inline(always) public func ipintBits64(_ v: SIMD2<Float>) -> UInt64 {
  unsafe unsafeBitCast(v, to: UInt64.self)
}
