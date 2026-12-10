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

// The audited raw-access core. The only code that turns a view's address and a
// `Field` into a memory access. What a reviewer has to trust is here and in LLIntFields.swift: a view's `raw` is the
// address of a live object of its owner type (each view's constructors state why), and each field's offset and type
// match the C++ layout (static_asserted by scripts/offsets/check-offsets.sh).

import Builtin

protocol RawBackedView {
  var raw: UInt { get }
}

extension RawBackedView {
  @inline(always) func load<V>(_ field: Field<Self, V>) -> V {
    unsafe UnsafeRawPointer(Builtin.inttoptr_Word(raw._builtinWordValue)).load(fromByteOffset: field.offset, as: V.self)
  }
  // The out-of-line storage an address field points to, read once, with the element count the caller takes from
  // the same owner. Views build spans from it and never see the pointer.
  @inline(always) func storage(at field: AddressField<Self>, count: Int) -> OwnedStorage<Self> {
    OwnedStorage(address: unsafe UnsafeRawPointer(Builtin.inttoptr_Word(raw._builtinWordValue)).load(fromByteOffset: field.offset, as: UInt.self), count: count)
  }
  // An array inside the owner, at the field's offset.
  @inline(always) func inlineStorage(at field: InlineArrayField<Self>, count: Int) -> OwnedStorage<Self> {
    OwnedStorage(address: raw &+ UInt(bitPattern: field.offset), count: count)
  }
  // The same for a primitive-gigacaged vector (a typed array's storage): the cage is applied here, once.
  @inline(always) func cagedStorage(at field: AddressField<Self>, count: Int) -> OwnedStorage<Self> {
    let uncaged = unsafe UnsafeRawPointer(Builtin.inttoptr_Word(raw._builtinWordValue)).load(fromByteOffset: field.offset, as: UInt.self)
    return OwnedStorage(address: swift_llint_caged_primitive(uncaged), count: count)
  }
  @inline(always) func store<V>(_ field: Field<Self, V>, _ value: V) {
    unsafe UnsafeMutableRawPointer(Builtin.inttoptr_Word(raw._builtinWordValue)).storeBytes(of: value, toByteOffset: field.offset, as: V.self)
  }
}

extension VMView: RawBackedView {}
extension CodeBlockView: RawBackedView {}
extension UnlinkedCodeBlockView: RawBackedView {}
extension JSCellView: RawBackedView {}
extension ButterflyView: RawBackedView {}
extension StructureView: RawBackedView {}
extension GlobalObjectView: RawBackedView {}
extension FunctionRareDataView: RawBackedView {}
extension StringImplView: RawBackedView {}
extension StructureRareDataView: RawBackedView {}
extension StructureChainView: RawBackedView {}

// See RawBackedView.storage(at:count:). `count` is in elements of whichever width the owner's data is; the owner says
// which (a StringImpl's 8-bit flag), and only that view of it is read.
struct OwnedStorage<Owner> {
  fileprivate let address: UInt
  let count: Int
  // Word `index`, checked against `count`, read with a relaxed atomic load (a plain ldr on arm64).
  @inline(always) func relaxedWord(_ index: Int) -> UInt64 {
    if _slowPath(UInt(bitPattern: index) >= UInt(bitPattern: count)) { Builtin.int_trap() }
    return unsafe llintRelaxedLoadWord(address &+ UInt(bitPattern: index) &* 8)
  }
  @_lifetime(immortal)
  @inline(always) func span<E>(of: E.Type) -> Span<E> {
    unsafe _overrideLifetime(Span(_unsafeStart: UnsafePointer<E>(Builtin.inttoptr_Word(address._builtinWordValue)), count: count), copying: ())
  }
  @_lifetime(immortal)
  @inline(always) func mutableSpan<E>(of: E.Type) -> MutableSpan<E> {
    unsafe _overrideLifetime(MutableSpan(_unsafeStart: UnsafeMutablePointer<E>(Builtin.inttoptr_Word(address._builtinWordValue)), count: count), copying: ())
  }
  @_lifetime(immortal)
  @inline(always) func bytes() -> RawSpan {
    unsafe _overrideLifetime(RawSpan(_unsafeStart: UnsafeRawPointer(Builtin.inttoptr_Word(address._builtinWordValue)), byteCount: count), copying: ())
  }
}
extension MegamorphicCacheView: RawBackedView {}

// The interpreter's own frame words, as bounded spans: the header [cfr, cfr + 5) (caller FP, return PC, CodeBlock,
// callee, argument count | call-site index) and the callee-save area [cfr - 4, cfr) the prologue stores x25..x28 in.
// What is trusted: `raw` is the frame the interpreter is running in (cfr), or one it has just pushed.
extension CallFrame {
  @_lifetime(immortal)
  @inline(always) func headerSlots() -> MutableSpan<UInt64> {
    unsafe _overrideLifetime(MutableSpan(_unsafeStart: raw, count: LLINT_CALL_FRAME_HEADER_SLOTS), copying: ())
  }
  // The call-site index: the high half of the argument-count slot, read as the 32-bit word it is (a shifted 64-bit
  // slot read costs an extra instruction on every call return).
  @inline(always) func argumentCountWord() -> UInt32 {
    unsafe UnsafeRawPointer(raw).load(fromByteOffset: LLINT_CALL_FRAME_ARG_COUNT_SLOT, as: UInt32.self)
  }
  @inline(always) func callSiteIndexWord() -> UInt32 {
    unsafe UnsafeRawPointer(raw).load(fromByteOffset: LLINT_CALL_FRAME_CALL_SITE_INDEX_OFFSET, as: UInt32.self)
  }
  @_lifetime(immortal)
  @inline(always) func calleeSaveSlots() -> MutableSpan<UInt64> {
    unsafe _overrideLifetime(MutableSpan(_unsafeStart: raw - LLINT_CALLEE_SAVE_SLOTS, count: LLINT_CALLEE_SAVE_SLOTS), copying: ())
  }
}
extension VMEntryRecordView: RawBackedView {}
extension ProtoCallFrameView: RawBackedView {}
extension CallLinkInfoView: RawBackedView {}
extension CallSlotView: RawBackedView {}
extension CommonIdentifiersView: RawBackedView {}
extension TypeProfilerLogView: RawBackedView {}
extension TypeProfilerEntryView: RawBackedView {}
extension ShadowChickenView: RawBackedView {}
extension ShadowChickenPacketView: RawBackedView {}
extension CodeBlockRareDataView: RawBackedView {}
extension HandlerPropertyICView: RawBackedView {}
extension InlineCacheHandlerView: RawBackedView {}
extension BaselineJITDataView: RawBackedView {}

// The callee-saved registers @convention(preserve:) otherwise keeps out of Swift's hands, copied to or from the VM
// entry frame's callee-save buffer by the throw / catch / unwind paths. The loads overwrite x19..x24 or d8..d15.
// A relaxed atomic load of the word at `address` (a plain ldr on arm64); the compiler does not see a raw access in it.
@unsafe @inline(always) private func llintRelaxedLoadWord(_ address: UInt) -> UInt64 {
  UInt64(Builtin.atomicload_monotonic_Int64(Builtin.inttoptr_Word(address._builtinWordValue)))
}
@unsafe @inline(always) func llintStoreX19ToX24(_ buffer: UnsafeMutablePointer<UInt64>) { Builtin.storeX19ToX24(buffer._rawValue) }
@unsafe @inline(always) func llintLoadX19ToX24(_ buffer: UnsafeMutablePointer<UInt64>) { Builtin.loadX19ToX24(buffer._rawValue) }
@unsafe @inline(always) func llintStoreD8ToD15(_ buffer: UnsafeMutablePointer<UInt64>) { Builtin.storeD8ToD15(buffer._rawValue) }
@unsafe @inline(always) func llintLoadD8ToD15(_ buffer: UnsafeMutablePointer<UInt64>) { Builtin.loadD8ToD15(buffer._rawValue) }
