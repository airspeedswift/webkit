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

// IPInt handlers in Swift, spliced into the asm's dispatch slots. The compile-out list names the slot
// (ipint_<op>); swift_llint.rb leaves the slot in place with `b _swift_ipint_<op>`. These handlers dispatch through
// Span-backed swift_ipint_dispatch_table (IPIntViews.swift), so spliced opcodes jump directly and unspliced ones go to
// their asm slot (swift_ipint_dispatch_base + opcode * 128).
//
// Register contract (InPlaceInterpreter.asm, ARM64): PC = csr7 = x26, MC = csr6 = x25, MB (memory base) = csr3 = x22,
// BC (bounds) = csr4 = x23, WI (instance) = csr0 = x19, cfr = x29, the value stack = the machine stack (16-byte
// slots). As preserve_none arguments x20..x28 that is (a, b, mb, bc, c, mc, pc, d, e): x20, x21, x24, x27, x28 are
// passed through untouched.

@inline(always)
func ipintPushInt32(_ v: Int32) {
  IPIntStack.pushInt(UInt64(UInt32(bitPattern: v)))
}

@_silgen_name("swift_ipint_local_get")
@convention(preserve: "x19")
func ipintLocalGet(_ a: UInt, _ b: UInt, _ mb: UInt, _ bc: UInt, _ c: UInt, _ mc: UInt, _ pc: IPIntPC,
                   _ d: UInt, _ e: UInt) {
  let i = pc.u8(1)
  var next = pc + 2
  if _slowPath(i >= 0x80) {
    let (index, after) = (pc + 1).lebU32()
    IPIntFrame.pushLocal(UInt(index))
    next = after
  } else {
    IPIntFrame.pushLocal(UInt(i))
  }
  become ipintSlot(next)(a, b, mb, bc, c, mc, next, d, e)
}

@_silgen_name("swift_ipint_i32_const")
@convention(preserve: "x19")
func ipintI32Const(_ a: UInt, _ b: UInt, _ mb: UInt, _ bc: UInt, _ c: UInt, _ mc: UInt, _ pc: IPIntPC,
                   _ d: UInt, _ e: UInt) {
  let v0 = pc.u8(1)
  var next = pc + 2
  if _slowPath(v0 >= 0x80) {
    let (v, after) = (pc + 1).lebS32()
    ipintPushInt32(v)
    next = after
  } else {
    ipintPushInt32((Int32(v0) << 25) >> 25)
  }
  become ipintSlot(next)(a, b, mb, bc, c, mc, next, d, e)
}

@_silgen_name("swift_ipint_i32_add")
@convention(preserve: "x19")
func ipintI32Add(_ a: UInt, _ b: UInt, _ mb: UInt, _ bc: UInt, _ c: UInt, _ mc: UInt, _ pc: IPIntPC,
                 _ d: UInt, _ e: UInt) {
  // popInt32 twice (64-bit loads), a 32-bit add (zero-extended), pushInt32 (both halves).
  let st = IPIntStack()
  let rhs = st.u32(0)
  let lhs = st.u32(1)
#if IPINT_NEG
  let x = UInt64(lhs &+ rhs &+ 1)  // test-only negative control: shows a run reaches this handler
#else
  let x = UInt64(lhs &+ rhs)
#endif
  st.setInt(1, x)
  st.drop(1)
  let next = pc + 1
  become ipintSlot(next)(a, b, mb, bc, c, mc, next, d, e)
}

// local.set / local.tee: the slot of local i (cfr - 48 - 16 i, as local.get) takes the 16-byte stack top; set pops
// it, tee leaves it. One-byte index fast path, LEB index otherwise (the asm's .ipint_local_set/tee_slow_path).
@_silgen_name("swift_ipint_local_set")
@convention(preserve: "x19")
func ipintLocalSet(_ a: UInt, _ b: UInt, _ mb: UInt, _ bc: UInt, _ c: UInt, _ mc: UInt, _ pc: IPIntPC,
                   _ d: UInt, _ e: UInt) {
  let st = IPIntStack()
  let v = st.v128(0)
  st.drop(1)
  let i = pc.u8(1)
  var next = pc + 2
  if _slowPath(i >= 0x80) {
    let (index, after) = (pc + 1).lebU32()
    IPIntFrame.setLocal(UInt(index), v)
    next = after
  } else {
    IPIntFrame.setLocal(UInt(i), v)
  }
  become ipintSlot(next)(a, b, mb, bc, c, mc, next, d, e)
}

@_silgen_name("swift_ipint_local_tee")
@convention(preserve: "x19")
func ipintLocalTee(_ a: UInt, _ b: UInt, _ mb: UInt, _ bc: UInt, _ c: UInt, _ mc: UInt, _ pc: IPIntPC,
                   _ d: UInt, _ e: UInt) {
  let v = IPIntStack().v128(0)
  let i = pc.u8(1)
  var next = pc + 2
  if _slowPath(i >= 0x80) {
    let (index, after) = (pc + 1).lebU32()
    IPIntFrame.setLocal(UInt(index), v)
    next = after
  } else {
    IPIntFrame.setLocal(UInt(i), v)
  }
  become ipintSlot(next)(a, b, mb, bc, c, mc, next, d, e)
}
