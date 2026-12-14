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

// IPInt structured control flow in Swift: block, if, else, br, br_if (compiled out of the asm), and loop, end
// (table-only: their rare paths stay in the asm slot). Semantics and layouts from InPlaceInterpreter64.asm and
// WasmIPIntGenerator.h:
//   BlockMetadata { int32 deltaPC @0; int32 deltaMC @4 }
//   IfMetadata { uint32 elseDeltaPC @0; uint32 elseDeltaMC @4; uint8 instructionLength @8 } (9 bytes)
//   BranchTargetMetadata { BlockMetadata block @0; uint16 toPop @8; uint16 toKeep @10 } (12 bytes)
//   BranchMetadata { BranchTargetMetadata target @0; uint8 instructionLength @12 } (13 bytes)
// MC is the metadata cursor (the `mc` argument, x25); PC the bytecode cursor (x26).

// Pop an i32 (the low half of the 16-byte top slot).
@inline(always) func ipintPopI32() -> UInt32 {
  let st = IPIntStack()
  let v = st.u32(0)
  unsafe st.drop(1)
  return v
}

@_silgen_name("swift_ipint_block")
@convention(preserve: "x19")
func ipintBlock(_ a: UInt, _ b: UInt, _ mb: IPIntMemoryBase, _ bc: IPIntBoundsCheckingSize, _ c: UInt, _ mc: UInt, _ pc: IPIntPC,
                _ d: UInt, _ e: UInt) {
  let md = unsafe IPIntMetadata(mc)
  let next = pc + Int(md.i32(0))
  let mc2 = UInt(bitPattern: Int(bitPattern: mc) &+ Int(md.i32(4)))
  become ipintSlot(next)(a, b, mb, bc, c, mc2, next, d, e)
}

@_silgen_name("swift_ipint_if")
@convention(preserve: "x19")
func ipintIf(_ a: UInt, _ b: UInt, _ mb: IPIntMemoryBase, _ bc: IPIntBoundsCheckingSize, _ c: UInt, _ mc: UInt, _ pc: IPIntPC,
             _ d: UInt, _ e: UInt) {
  let md = unsafe IPIntMetadata(mc)
  if ipintPopI32() != 0 {
    // taken: step over the if's own encoding (its block type's LEB) and its metadata
    let next = pc + Int(md.u8(8))
    become ipintSlot(next)(a, b, mb, bc, c, mc &+ 9, next, d, e)
  }
  let next = pc + Int(md.u32(0))
  let mc2 = mc &+ UInt(md.u32(4))
  become ipintSlot(next)(a, b, mb, bc, c, mc2, next, d, e)
}

// Reached only when the if clause was taken: jump to the end of the if.
@_silgen_name("swift_ipint_else")
@convention(preserve: "x19")
func ipintElse(_ a: UInt, _ b: UInt, _ mb: IPIntMemoryBase, _ bc: IPIntBoundsCheckingSize, _ c: UInt, _ mc: UInt, _ pc: IPIntPC,
               _ d: UInt, _ e: UInt) {
  let md = unsafe IPIntMetadata(mc)
  let next = pc + Int(md.u32(0))
  let mc2 = mc &+ UInt(md.u32(4))
  become ipintSlot(next)(a, b, mb, bc, c, mc2, next, d, e)
}

// The branch: keep the top toKeep values, drop the toPop below them, then go to the target.
@unsafe @inline(always)
func ipintBranch(_ mc: UInt, _ pc: IPIntPC) -> (IPIntPC, UInt) {
  let md = unsafe IPIntMetadata(mc)
  let toPop = UInt(md.u16(8))
  let toKeep = UInt(md.u16(10))
  if toPop != 0 {
    unsafe IPIntStack().dropKeepingTop(toPop: toPop, toKeep: toKeep)
  }
  let next = pc + Int(md.i32(0))
  let mc2 = UInt(bitPattern: Int(bitPattern: mc) &+ Int(md.i32(4)))
  return (next, mc2)
}

@_silgen_name("swift_ipint_br")
@convention(preserve: "x19")
func ipintBr(_ a: UInt, _ b: UInt, _ mb: IPIntMemoryBase, _ bc: IPIntBoundsCheckingSize, _ c: UInt, _ mc: UInt, _ pc: IPIntPC,
             _ d: UInt, _ e: UInt) {
  let (next, mc2) = unsafe ipintBranch(mc, pc)
  become ipintSlot(next)(a, b, mb, bc, c, mc2, next, d, e)
}

@_silgen_name("swift_ipint_br_if")
@convention(preserve: "x19")
func ipintBrIf(_ a: UInt, _ b: UInt, _ mb: IPIntMemoryBase, _ bc: IPIntBoundsCheckingSize, _ c: UInt, _ mc: UInt, _ pc: IPIntPC,
               _ d: UInt, _ e: UInt) {
  if ipintPopI32() != 0 {
    let (next, mc2) = unsafe ipintBranch(mc, pc)
    become ipintSlot(next)(a, b, mb, bc, c, mc2, next, d, e)
  }
  let next = unsafe pc + Int(IPIntMetadata(mc).u8(IPINT_BRANCH_METADATA_LENGTH))
  become ipintSlot(next)(a, b, mb, bc, c, mc &+ UInt(bitPattern: IPINT_BRANCH_METADATA_SIZE), next, d, e)
}

// loop (table-only): the tier-up counter (IPIntCallee +184, int32, +1 per iteration; the asm tiers up when it does
// not stay negative). If this iteration would cross, hand the instruction to the asm slot unchanged, which counts
// and tiers up itself. Otherwise the loop tail: PC += the length byte at MC, MC += 1.
@_silgen_name("swift_ipint_loop")
@convention(preserve: "x19")
func ipintLoop(_ a: UInt, _ b: UInt, _ mb: IPIntMemoryBase, _ bc: IPIntBoundsCheckingSize, _ c: UInt, _ mc: UInt, _ pc: IPIntPC,
               _ d: UInt, _ e: UInt) {
  if _slowPath(IPIntFrame.bumpLoopTierUpCounter()) { become ipintAsmSlot(pc)(a, b, mb, bc, c, mc, pc, d, e) }
  let next = unsafe pc + Int(IPIntMetadata(mc).u8(0))
  become ipintSlot(next)(a, b, mb, bc, c, mc &+ 1, next, d, e)
}

// end (table-only): the function's last end returns (swift_ipint_end_ret, IPIntReturn.swift); any other end just
// continues.
@_silgen_name("swift_ipint_end")
@convention(preserve: "x19")
func ipintEnd(_ a: UInt, _ b: UInt, _ mb: IPIntMemoryBase, _ bc: IPIntBoundsCheckingSize, _ c: UInt, _ mc: UInt, _ pc: IPIntPC,
              _ d: UInt, _ e: UInt) {
  if _slowPath(pc.address == IPIntFrame.calleeBytecodeEnd()) {
    become ipintEndRet(a, b, mb, bc, c, mc, pc, d, e)
  }
  let next = pc + 1
  become ipintSlot(next)(a, b, mb, bc, c, mc, next, d, e)
}

// nop; drop (sp += one 16-byte slot); select (pop the i32 condition; non-zero keeps the first value, zero the
// second; MC += the 1-byte InstructionLengthMetadata, as the asm).
@_silgen_name("swift_ipint_nop")
@convention(preserve: "x19")
func ipintNop(_ a: UInt, _ b: UInt, _ mb: IPIntMemoryBase, _ bc: IPIntBoundsCheckingSize, _ c: UInt, _ mc: UInt, _ pc: IPIntPC,
              _ d: UInt, _ e: UInt) {
  let next = pc + 1
  become ipintSlot(next)(a, b, mb, bc, c, mc, next, d, e)
}

@_silgen_name("swift_ipint_drop")
@convention(preserve: "x19")
func ipintDrop(_ a: UInt, _ b: UInt, _ mb: IPIntMemoryBase, _ bc: IPIntBoundsCheckingSize, _ c: UInt, _ mc: UInt, _ pc: IPIntPC,
               _ d: UInt, _ e: UInt) {
  unsafe IPIntStack().drop(1)
  let next = pc + 1
  become ipintSlot(next)(a, b, mb, bc, c, mc, next, d, e)
}

@_silgen_name("swift_ipint_select")
@convention(preserve: "x19")
func ipintSelect(_ a: UInt, _ b: UInt, _ mb: IPIntMemoryBase, _ bc: IPIntBoundsCheckingSize, _ c: UInt, _ mc: UInt, _ pc: IPIntPC,
                 _ d: UInt, _ e: UInt) {
  let st = IPIntStack()
  if st.u32(0) == 0 {
    st.setV128(2, st.v128(1))
  }
  unsafe st.drop(2)
  let next = pc + 1
  become ipintSlot(next)(a, b, mb, bc, c, mc &+ 1, next, d, e)
}

// br_table: pop the i32 index; SwitchMetadata { uint32 size @0; BranchTargetMetadata target[size] @4 } (packed); an
// index at or past the end takes the last target (the default); then the br with that target.
@_silgen_name("swift_ipint_br_table")
@convention(preserve: "x19")
func ipintBrTable(_ a: UInt, _ b: UInt, _ mb: IPIntMemoryBase, _ bc: IPIntBoundsCheckingSize, _ c: UInt, _ mc: UInt, _ pc: IPIntPC,
                  _ d: UInt, _ e: UInt) {
  let i = UInt(ipintPopI32())
  let size = unsafe UInt(IPIntMetadata(mc).u32(0))
  let k = i < size ? i : size &- 1
  let (next, mc2) = unsafe ipintBranch(mc &+ 4 &+ k &* 12, pc)
  become ipintSlot(next)(a, b, mb, bc, c, mc2, next, d, e)
}

// Globals: GlobalMetadata { uint32 index @0; uint8 instructionLength @4; uint8 bindingMode @5; uint8 isRef @6 }
// (packed, 7 bytes).
@_silgen_name("swift_ipint_global_get")
@convention(preserve: "x19")
func ipintGlobalGet(_ a: UInt, _ b: UInt, _ mb: IPIntMemoryBase, _ bc: IPIntBoundsCheckingSize, _ c: UInt, _ mc: UInt, _ pc: IPIntPC,
                    _ d: UInt, _ e: UInt) {
  let md = unsafe IPIntMetadata(mc)
  IPIntStack.pushV128(unsafe IPIntInstance().global(index: Int(md.u32(0)), bindingMode: md.u8(5)))
  let next = pc + Int(md.u8(4))
  become ipintSlot(next)(a, b, mb, bc, c, mc &+ 7, next, d, e)
}

// global.set (table-only): a reference-typed global goes to the asm slot (its write barrier path); others store the
// popped 16-byte value.
@_silgen_name("swift_ipint_global_set")
@convention(preserve: "x19")
func ipintGlobalSet(_ a: UInt, _ b: UInt, _ mb: IPIntMemoryBase, _ bc: IPIntBoundsCheckingSize, _ c: UInt, _ mc: UInt, _ pc: IPIntPC,
                    _ d: UInt, _ e: UInt) {
  let md = unsafe IPIntMetadata(mc)
  if _slowPath(md.u8(6) != 0) { become ipintAsmSlot(pc)(a, b, mb, bc, c, mc, pc, d, e) }
  let st = IPIntStack()
  unsafe IPIntInstance().setGlobal(index: Int(md.u32(0)), bindingMode: md.u8(5), st.v128(0))
  unsafe st.drop(1)
  let next = pc + Int(md.u8(4))
  become ipintSlot(next)(a, b, mb, bc, c, mc &+ 7, next, d, e)
}

// Sign extensions (pushInt32 / pushInt64 of the extended value).
@inline(always) func ipintUnaryI64(_ f: (UInt64) -> UInt64) {
  let st = IPIntStack()
  st.setInt(0, f(st.u64(0)))
}
@_silgen_name("swift_ipint_i32_extend8_s")
@convention(preserve: "x19")
func ipintI32Extend8S(_ a: UInt, _ b: UInt, _ mb: IPIntMemoryBase, _ bc: IPIntBoundsCheckingSize, _ c: UInt, _ mc: UInt, _ pc: IPIntPC, _ d: UInt, _ e: UInt) {
  ipintUnaryI64 { UInt64(UInt32(bitPattern: Int32(Int8(truncatingIfNeeded: $0)))) }
  let next = pc + 1
  become ipintSlot(next)(a, b, mb, bc, c, mc, next, d, e)
}
@_silgen_name("swift_ipint_i32_extend16_s")
@convention(preserve: "x19")
func ipintI32Extend16S(_ a: UInt, _ b: UInt, _ mb: IPIntMemoryBase, _ bc: IPIntBoundsCheckingSize, _ c: UInt, _ mc: UInt, _ pc: IPIntPC, _ d: UInt, _ e: UInt) {
  ipintUnaryI64 { UInt64(UInt32(bitPattern: Int32(Int16(truncatingIfNeeded: $0)))) }
  let next = pc + 1
  become ipintSlot(next)(a, b, mb, bc, c, mc, next, d, e)
}
@_silgen_name("swift_ipint_i64_extend8_s")
@convention(preserve: "x19")
func ipintI64Extend8S(_ a: UInt, _ b: UInt, _ mb: IPIntMemoryBase, _ bc: IPIntBoundsCheckingSize, _ c: UInt, _ mc: UInt, _ pc: IPIntPC, _ d: UInt, _ e: UInt) {
  ipintUnaryI64 { UInt64(bitPattern: Int64(Int8(truncatingIfNeeded: $0))) }
  let next = pc + 1
  become ipintSlot(next)(a, b, mb, bc, c, mc, next, d, e)
}
@_silgen_name("swift_ipint_i64_extend16_s")
@convention(preserve: "x19")
func ipintI64Extend16S(_ a: UInt, _ b: UInt, _ mb: IPIntMemoryBase, _ bc: IPIntBoundsCheckingSize, _ c: UInt, _ mc: UInt, _ pc: IPIntPC, _ d: UInt, _ e: UInt) {
  ipintUnaryI64 { UInt64(bitPattern: Int64(Int16(truncatingIfNeeded: $0))) }
  let next = pc + 1
  become ipintSlot(next)(a, b, mb, bc, c, mc, next, d, e)
}
@_silgen_name("swift_ipint_i64_extend32_s")
@convention(preserve: "x19")
func ipintI64Extend32S(_ a: UInt, _ b: UInt, _ mb: IPIntMemoryBase, _ bc: IPIntBoundsCheckingSize, _ c: UInt, _ mc: UInt, _ pc: IPIntPC, _ d: UInt, _ e: UInt) {
  ipintUnaryI64 { UInt64(bitPattern: Int64(Int32(truncatingIfNeeded: $0))) }
  let next = pc + 1
  become ipintSlot(next)(a, b, mb, bc, c, mc, next, d, e)
}

// select with a type immediate: as select, but PC advances by the instruction length in its 1-byte metadata.
@_silgen_name("swift_ipint_select_t")
@convention(preserve: "x19")
func ipintSelectT(_ a: UInt, _ b: UInt, _ mb: IPIntMemoryBase, _ bc: IPIntBoundsCheckingSize, _ c: UInt, _ mc: UInt, _ pc: IPIntPC, _ d: UInt, _ e: UInt) {
  let st = IPIntStack()
  if st.u32(0) == 0 {
    st.setV128(2, st.v128(1))
  }
  unsafe st.drop(2)
  let next = unsafe pc + Int(IPIntMetadata(mc).u8(0))
  become ipintSlot(next)(a, b, mb, bc, c, mc &+ 1, next, d, e)
}

@_silgen_name("swift_ipint_ref_null_t")
@convention(preserve: "x19")
func ipintRefNullT(_ a: UInt, _ b: UInt, _ mb: IPIntMemoryBase, _ bc: IPIntBoundsCheckingSize, _ c: UInt, _ mc: UInt, _ pc: IPIntPC, _ d: UInt, _ e: UInt) {
  IPIntStack.pushInt(LLINT_JSVALUE_NULL)
  let next = (pc + 1).skipLEB()
  become ipintSlot(next)(a, b, mb, bc, c, mc, next, d, e)
}

@_silgen_name("swift_ipint_ref_is_null")
@convention(preserve: "x19")
func ipintRefIsNull(_ a: UInt, _ b: UInt, _ mb: IPIntMemoryBase, _ bc: IPIntBoundsCheckingSize, _ c: UInt, _ mc: UInt, _ pc: IPIntPC, _ d: UInt, _ e: UInt) {
  ipintUnaryI64 { $0 == LLINT_JSVALUE_NULL ? 1 : 0 }
  let next = pc + 1
  become ipintSlot(next)(a, b, mb, bc, c, mc, next, d, e)
}

@_silgen_name("swift_ipint_ref_eq")
@convention(preserve: "x19")
func ipintRefEq(_ a: UInt, _ b: UInt, _ mb: IPIntMemoryBase, _ bc: IPIntBoundsCheckingSize, _ c: UInt, _ mc: UInt, _ pc: IPIntPC, _ d: UInt, _ e: UInt) {
  let st = IPIntStack()
  st.setInt(1, st.u64(0) == st.u64(1) ? 1 : 0)
  unsafe st.drop(1)
  let next = pc + 1
  become ipintSlot(next)(a, b, mb, bc, c, mc, next, d, e)
}

// ref.as_non_null (table-only): a null traps in the asm slot.
@_silgen_name("swift_ipint_ref_as_non_null")
@convention(preserve: "x19")
func ipintRefAsNonNull(_ a: UInt, _ b: UInt, _ mb: IPIntMemoryBase, _ bc: IPIntBoundsCheckingSize, _ c: UInt, _ mc: UInt, _ pc: IPIntPC, _ d: UInt, _ e: UInt) {
  if _slowPath(IPIntStack().u64(0) == LLINT_JSVALUE_NULL) {
    become ipintAsmSlot(pc)(a, b, mb, bc, c, mc, pc, d, e)
  }
  let next = pc + 1
  become ipintSlot(next)(a, b, mb, bc, c, mc, next, d, e)
}

// br_on_null: a null top is popped and the branch taken; otherwise fall through past the BranchMetadata.
@_silgen_name("swift_ipint_br_on_null")
@convention(preserve: "x19")
func ipintBrOnNull(_ a: UInt, _ b: UInt, _ mb: IPIntMemoryBase, _ bc: IPIntBoundsCheckingSize, _ c: UInt, _ mc: UInt, _ pc: IPIntPC, _ d: UInt, _ e: UInt) {
  let st = IPIntStack()
  if st.u64(0) == LLINT_JSVALUE_NULL {
    unsafe st.drop(1)
    let (next, mc2) = unsafe ipintBranch(mc, pc)
    become ipintSlot(next)(a, b, mb, bc, c, mc2, next, d, e)
  }
  let next = unsafe pc + Int(IPIntMetadata(mc).u8(IPINT_BRANCH_METADATA_LENGTH))
  become ipintSlot(next)(a, b, mb, bc, c, mc &+ UInt(bitPattern: IPINT_BRANCH_METADATA_SIZE), next, d, e)
}

// br_on_non_null: a non-null top takes the branch (the value stays, per the branch's keep count); a null is popped
// and execution falls through.
@_silgen_name("swift_ipint_br_on_non_null")
@convention(preserve: "x19")
func ipintBrOnNonNull(_ a: UInt, _ b: UInt, _ mb: IPIntMemoryBase, _ bc: IPIntBoundsCheckingSize, _ c: UInt, _ mc: UInt, _ pc: IPIntPC, _ d: UInt, _ e: UInt) {
  let st = IPIntStack()
  if st.u64(0) != LLINT_JSVALUE_NULL {
    let (next, mc2) = unsafe ipintBranch(mc, pc)
    become ipintSlot(next)(a, b, mb, bc, c, mc2, next, d, e)
  }
  unsafe st.drop(1)
  let next = unsafe pc + Int(IPIntMetadata(mc).u8(IPINT_BRANCH_METADATA_LENGTH))
  become ipintSlot(next)(a, b, mb, bc, c, mc &+ UInt(bitPattern: IPINT_BRANCH_METADATA_SIZE), next, d, e)
}

// memory.size (table-only): memory 0's size in pages from the instance's cached size (JSWebAssemblyInstance +152);
// another memory needs the C++ call, which stays in the asm slot.
@_silgen_name("swift_ipint_memory_size")
@convention(preserve: "x19")
func ipintMemorySize(_ a: UInt, _ b: UInt, _ mb: IPIntMemoryBase, _ bc: IPIntBoundsCheckingSize, _ c: UInt, _ mc: UInt, _ pc: IPIntPC, _ d: UInt, _ e: UInt) {
  let md = unsafe IPIntMetadata(mc)
  if _slowPath(md.u8(0) != 0) { become ipintAsmSlot(pc)(a, b, mb, bc, c, mc, pc, d, e) }
  IPIntStack.pushInt(UInt64(UInt32(truncatingIfNeeded: IPIntInstance().memory0Size &>> 16)))
  let next = pc + Int(md.u8(1))
  become ipintSlot(next)(a, b, mb, bc, c, mc &+ 2, next, d, e)
}
