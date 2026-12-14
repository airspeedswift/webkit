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

// the 8 main-table WebAssembly exception opcodes in Swift (try, catch, catch_all, delegate, try_table,
// throw, rethrow, throw_ref). Offsets are generated and static-asserted via SwiftLLIntOffsets.h (scripts/offsets).

// try (0x06): step over the 1-byte InstructionLengthMetadata at MC.
@_silgen_name("swift_ipint_try")
@convention(preserve: "x19")
@inline(never)
func ipintTry(_ a: UInt, _ b: UInt, _ mb: IPIntMemoryBase, _ bc: IPIntBoundsCheckingSize, _ c: UInt, _ mc: UInt, _ pc: IPIntPC,
              _ d: UInt, _ e: UInt) {
#if IPINT_EXC_NEG
  IPIntFrame.setExceptionCode(15)
  become ipintCheckDebuggerHookAndThrowTrap(a, b, mb, bc, c, mc, pc, d, e)
#endif
  let next = unsafe pc + Int(IPIntMetadata(mc).u8(0))
  become ipintSlot(next)(a, b, mb, bc, c, mc &+ 1, next, d, e)
}

// catch (0x07), delegate (0x18), catch_all (0x19), try_table (0x1f): reached sequentially when no exception was
// thrown (or entering try_table), advancing PC and MC by BlockMetadata { deltaPC: u32 @0, deltaMC: u32 @4 }.
@_silgen_name("swift_ipint_catch")
@convention(preserve: "x19")
@inline(never)
func ipintCatch(_ a: UInt, _ b: UInt, _ mb: IPIntMemoryBase, _ bc: IPIntBoundsCheckingSize, _ c: UInt, _ mc: UInt, _ pc: IPIntPC,
                _ d: UInt, _ e: UInt) {
#if IPINT_EXC_NEG
  IPIntFrame.setExceptionCode(16)
  become ipintCheckDebuggerHookAndThrowTrap(a, b, mb, bc, c, mc, pc, d, e)
#endif
  let md = unsafe IPIntMetadata(mc)
  let next = pc + Int(md.u32(0))
  become ipintSlot(next)(a, b, mb, bc, c, mc &+ UInt(md.u32(4)), next, d, e)
}

@_silgen_name("swift_ipint_delegate")
@convention(preserve: "x19")
@inline(never)
func ipintDelegate(_ a: UInt, _ b: UInt, _ mb: IPIntMemoryBase, _ bc: IPIntBoundsCheckingSize, _ c: UInt, _ mc: UInt, _ pc: IPIntPC,
                   _ d: UInt, _ e: UInt) {
#if IPINT_EXC_NEG
  IPIntFrame.setExceptionCode(17)
  become ipintCheckDebuggerHookAndThrowTrap(a, b, mb, bc, c, mc, pc, d, e)
#endif
  let md = unsafe IPIntMetadata(mc)
  let next = pc + Int(md.u32(0))
  become ipintSlot(next)(a, b, mb, bc, c, mc &+ UInt(md.u32(4)), next, d, e)
}

@_silgen_name("swift_ipint_catch_all")
@convention(preserve: "x19")
@inline(never)
func ipintCatchAll(_ a: UInt, _ b: UInt, _ mb: IPIntMemoryBase, _ bc: IPIntBoundsCheckingSize, _ c: UInt, _ mc: UInt, _ pc: IPIntPC,
                   _ d: UInt, _ e: UInt) {
#if IPINT_EXC_NEG
  IPIntFrame.setExceptionCode(18)
  become ipintCheckDebuggerHookAndThrowTrap(a, b, mb, bc, c, mc, pc, d, e)
#endif
  let md = unsafe IPIntMetadata(mc)
  let next = pc + Int(md.u32(0))
  become ipintSlot(next)(a, b, mb, bc, c, mc &+ UInt(md.u32(4)), next, d, e)
}

@_silgen_name("swift_ipint_try_table")
@convention(preserve: "x19")
@inline(never)
func ipintTryTable(_ a: UInt, _ b: UInt, _ mb: IPIntMemoryBase, _ bc: IPIntBoundsCheckingSize, _ c: UInt, _ mc: UInt, _ pc: IPIntPC,
                   _ d: UInt, _ e: UInt) {
#if IPINT_EXC_NEG
  IPIntFrame.setExceptionCode(19)
  become ipintCheckDebuggerHookAndThrowTrap(a, b, mb, bc, c, mc, pc, d, e)
#endif
  let md = unsafe IPIntMetadata(mc)
  let next = pc + Int(md.u32(0))
  become ipintSlot(next)(a, b, mb, bc, c, mc &+ UInt(md.u32(4)), next, d, e)
}

// throw (0x08): ThrowMetadata { exceptionIndex: u32 @0 }.
@_silgen_name("swift_ipint_throw")
@convention(preserve: "x19")
@inline(never)
func ipintThrow(_ a: UInt, _ b: UInt, _ mb: IPIntMemoryBase, _ bc: IPIntBoundsCheckingSize, _ c: UInt, _ mc: UInt, _ pc: IPIntPC,
                _ d: UInt, _ e: UInt) {
#if IPINT_EXC_NEG
  IPIntFrame.setExceptionCode(20)
  become ipintCheckDebuggerHookAndThrowTrap(a, b, mb, bc, c, mc, pc, d, e)
#endif
  ipintSaveCallSiteIndex(pc)
  let instance = IPIntRegs.instance()
  unsafe IPIntFrame.saveCalleeSavesToEntryFrame(instance, a, b, mb, bc, c, mc, pc, d, e)
  become ipintThrowCall(a, b, mb, bc, c, mc, pc, d, e, instance, IPIntRegs.fp(), IPIntRegs.sp())
}

@_silgen_name("swift_ipint_throw_call")
@convention(preserve: "x19")
@inline(never)
func ipintThrowCall(_ a: UInt, _ b: UInt, _ mb: IPIntMemoryBase, _ bc: IPIntBoundsCheckingSize, _ c: UInt, _ mc: UInt, _ pc: IPIntPC,
                    _ d: UInt, _ e: UInt, _ instance: UInt, _ cfr: UInt, _ sp: UInt) {
  let saved = IPIntRegs.readCallee()
  let r = unsafe ipint_extern_throw_exception(ipintCPointer(instance), ipintCPointer(cfr), ipintCPointer(sp),
                                       IPIntMetadata(mc).u32(IPINT_THROW_METADATA_EXCEPTION_INDEX))
  unsafe IPIntRegs.writeCallee(saved)
  let target = unsafe ipintTargetHandler(r.first)
  become target(a, b, mb, bc, c, mc, pc, d, e)
}

// rethrow (0x09): RethrowMetadata { tryDepth: u32 @0 }.
@_silgen_name("swift_ipint_rethrow")
@convention(preserve: "x19")
@inline(never)
func ipintRethrow(_ a: UInt, _ b: UInt, _ mb: IPIntMemoryBase, _ bc: IPIntBoundsCheckingSize, _ c: UInt, _ mc: UInt, _ pc: IPIntPC,
                  _ d: UInt, _ e: UInt) {
#if IPINT_EXC_NEG
  IPIntFrame.setExceptionCode(21)
  become ipintCheckDebuggerHookAndThrowTrap(a, b, mb, bc, c, mc, pc, d, e)
#endif
  ipintSaveCallSiteIndex(pc)
  let instance = IPIntRegs.instance()
  unsafe IPIntFrame.saveCalleeSavesToEntryFrame(instance, a, b, mb, bc, c, mc, pc, d, e)
  become ipintRethrowCall(a, b, mb, bc, c, mc, pc, d, e, instance, IPIntRegs.fp())
}

@_silgen_name("swift_ipint_rethrow_call")
@convention(preserve: "x19")
@inline(never)
func ipintRethrowCall(_ a: UInt, _ b: UInt, _ mb: IPIntMemoryBase, _ bc: IPIntBoundsCheckingSize, _ c: UInt, _ mc: UInt, _ pc: IPIntPC,
                      _ d: UInt, _ e: UInt, _ instance: UInt, _ cfr: UInt) {
  let saved = IPIntRegs.readCallee()
  let r = unsafe ipint_extern_rethrow_exception(ipintCPointer(instance), ipintCPointer(cfr),
                                         IPIntMetadata(mc).u32(IPINT_RETHROW_METADATA_TRY_DEPTH))
  unsafe IPIntRegs.writeCallee(saved)
  let target = unsafe ipintTargetHandler(r.first)
  become target(a, b, mb, bc, c, mc, pc, d, e)
}

// throw_ref (0x0a): pops exnref; ValueNull (2) traps with NullExnrefReference (6).
@_silgen_name("swift_ipint_throw_ref")
@convention(preserve: "x19")
@inline(never)
func ipintThrowRef(_ a: UInt, _ b: UInt, _ mb: IPIntMemoryBase, _ bc: IPIntBoundsCheckingSize, _ c: UInt, _ mc: UInt, _ pc: IPIntPC,
                   _ d: UInt, _ e: UInt) {
#if IPINT_EXC_NEG
  IPIntFrame.setExceptionCode(22)
  become ipintCheckDebuggerHookAndThrowTrap(a, b, mb, bc, c, mc, pc, d, e)
#endif
  let st = IPIntStack()
  let exn = st.u64(0)
  unsafe st.drop(1)
  if _slowPath(UInt32(truncatingIfNeeded: exn) == UInt32(LLINT_JSVALUE_NULL)) {
    IPIntFrame.setExceptionCode(IPINT_EXC_NULL_EXNREF)
    become ipintCheckDebuggerHookAndThrowTrap(a, b, mb, bc, c, mc, pc, d, e)
  }
  ipintSaveCallSiteIndex(pc)
  let instance = IPIntRegs.instance()
  unsafe IPIntFrame.saveCalleeSavesToEntryFrame(instance, a, b, mb, bc, c, mc, pc, d, e)
  become ipintThrowRefCall(a, b, mb, bc, c, mc, pc, d, e, instance, IPIntRegs.fp(), UInt(exn))
}

@_silgen_name("swift_ipint_throw_ref_call")
@convention(preserve: "x19")
@inline(never)
func ipintThrowRefCall(_ a: UInt, _ b: UInt, _ mb: IPIntMemoryBase, _ bc: IPIntBoundsCheckingSize, _ c: UInt, _ mc: UInt, _ pc: IPIntPC,
                       _ d: UInt, _ e: UInt, _ instance: UInt, _ cfr: UInt, _ exn: UInt) {
  let saved = IPIntRegs.readCallee()
  let r = ipint_extern_throw_ref(ipintCPointer(instance), ipintCPointer(cfr), UInt64(exn))
  unsafe IPIntRegs.writeCallee(saved)
  let target = unsafe ipintTargetHandler(r.first)
  become target(a, b, mb, bc, c, mc, pc, d, e)
}
