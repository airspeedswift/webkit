#!/usr/bin/env python3

# Copyright (C) 2026 Apple Inc. All rights reserved.
#
# Redistribution and use in source and binary forms, with or without
# modification, are permitted provided that the following conditions
# are met:
# 1. Redistributions of source code must retain the above copyright
#    notice, this list of conditions and the following disclaimer.
# 2. Redistributions in binary form must reproduce the above copyright
#    notice, this list of conditions and the following disclaimer in the
#    documentation and/or other materials provided with the distribution.
#
# THIS SOFTWARE IS PROVIDED BY APPLE INC. AND ITS CONTRIBUTORS ``AS IS''
# AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO,
# THE IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR
# PURPOSE ARE DISCLAIMED. IN NO EVENT SHALL APPLE INC. OR ITS CONTRIBUTORS
# BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR
# CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF
# SUBSTITUTE GOODS OR SERVICES; LOSS OF USE, DATA, OR PROFITS; OR BUSINESS
# INTERRUPTION) HOWEVER CAUSED AND ON ANY THEORY OF LIABILITY, WHETHER IN
# CONTRACT, STRICT LIABILITY, OR TORT (INCLUDING NEGLIGENCE OR OTHERWISE)
# ARISING IN ANY WAY OUT OF THE USE OF THIS SOFTWARE, EVEN IF ADVISED OF
# THE POSSIBILITY OF SUCH DAMAGE.

"""Generate the Swift IPInt memory class (llint/swift/ipint/IPIntMem.swift + list-mem.txt): the integer and float
loads and stores, every case in Swift, their asm slots and out-of-line slow paths compiled out (list-mem.txt goes
into SwiftLLIntCompiledOut.txt: the slots as ipint_<op>, the slow paths as =region).

Each op is two handlers in __TEXT,__swift_ipint, which LLInt::isWasmIPIntPC includes, so a fault in them is the fault
handler's OutOfBoundsMemoryAccess exactly as in the asm IPInt (scripts/check-ipint-section.py checks that they keep
x19 = the instance and x29 = the frame, which MachineContext::wasmInstancePointer and
wasm_throw_from_fault_handler_trampoline_reg_instance read, and call nothing):
  - the fast handler, the asm's loadStoreMakePointerFast: a halfword load of the flags byte and the offset byte,
    rejected if ((h | h << 9) & 0x18000) != 0 (either needs more bytes, or the flags name another memory); the
    address popped as 64 bits and zero-extended unless memory 0 is 64-bit; address + offset and + size - 1 must not
    wrap and the end must be below the bounds-checking size (x23, the `bc` argument); the pointer is memory base
    (x22) + address. Past memory 0's current size but below the bounds-checking size, a guard-page memory faults;
  - the slow handler, the asm's loadStoreMakePointerSlow, for whatever the fast handler rejects: the full memarg
    (LEB128 flags, the memory index if flags bit 6 is set, the LEB128 64-bit offset), zero-extension unless the
    accessed memory is 64-bit, the end against that memory's bounds-checking size (memory 0: x23; another memory:
    its cached mapped capacity), OutOfBoundsMemoryAccess thrown through ipintCheckDebuggerHookAndThrowTrap
    otherwise, and the pc advanced past the memarg.
Loads push like pushInt32 / pushInt64 (the value in both halves of the slot) and pushFloat32 / pushFloat64 (the bits in
the low lane, zero above); stores pop the value, then the address."""
import os
import sys
sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
import license_header  # noqa: E402
HERE = os.path.dirname(os.path.abspath(__file__))
OUT = os.path.join(HERE, '..', '..', 'ipint', 'IPIntMem.swift')
# name: (size, Swift expression producing the pushed UInt64 from MutableRawSpan `mem`)
LOADS = {
    'i32_load_mem': (4, 'UInt64(mem.u32())'),
    'i64_load_mem': (8, 'mem.u64()'),
    'i32_load8s_mem': (1, 'UInt64(UInt32(bitPattern: Int32(mem.i8())))'),
    'i32_load8u_mem': (1, 'UInt64(mem.u8())'),
    'i32_load16s_mem': (2, 'UInt64(UInt32(bitPattern: Int32(mem.i16())))'),
    'i32_load16u_mem': (2, 'UInt64(mem.u16())'),
    'i64_load8s_mem': (1, 'UInt64(bitPattern: Int64(mem.i8()))'),
    'i64_load8u_mem': (1, 'UInt64(mem.u8())'),
    'i64_load16s_mem': (2, 'UInt64(bitPattern: Int64(mem.i16()))'),
    'i64_load16u_mem': (2, 'UInt64(mem.u16())'),
    'i64_load32s_mem': (4, 'UInt64(bitPattern: Int64(mem.i32()))'),
    'i64_load32u_mem': (4, 'UInt64(mem.u32())'),
}
# float loads push like pushFloat32 / pushFloat64: the bits in the low lane, zero above
# An integer load's result goes into both halves of the slot as two 64-bit stores, which pair into one stp; a SIMD2
# splat stored it through a vector register (dup + str). A float load's high half is zero.
PUSH_INT = 'st.setInt(0, x)'
PUSH_FLOAT = 'st.setV128(0, SIMD2<UInt64>(x, 0))'
FLOAT_LOADS = {'f32_load_mem': (4, 'UInt64(mem.u32())'), 'f64_load_mem': (8, 'mem.u64()')}
STORES = {  # name: (size, Swift statement storing value v: UInt64 into MutableRawSpan `mem`)
    'i32_store_mem': (4, 'mem.storeU32(UInt32(truncatingIfNeeded: v))'),
    'i64_store_mem': (8, 'mem.storeU64(v)'),
    'i32_store8_mem': (1, 'mem.storeU8(UInt8(truncatingIfNeeded: v))'),
    'i32_store16_mem': (2, 'mem.storeU16(UInt16(truncatingIfNeeded: v))'),
    'i64_store8_mem': (1, 'mem.storeU8(UInt8(truncatingIfNeeded: v))'),
    'i64_store16_mem': (2, 'mem.storeU16(UInt16(truncatingIfNeeded: v))'),
    'i64_store32_mem': (4, 'mem.storeU32(UInt32(truncatingIfNeeded: v))'),
    'f32_store_mem': (4, 'mem.storeU32(UInt32(truncatingIfNeeded: v))'),
    'f64_store_mem': (8, 'mem.storeU64(v)'),
}
ARGS = ('_ a: UInt, _ b: UInt, _ mb: IPIntMemoryBase, _ bc: IPIntBoundsCheckingSize, _ c: UInt, _ mc: UInt, _ pc: IPIntPC,\n'
        '    _ d: UInt, _ e: UInt')
CALL = 'a, b, mb, bc, c, mc, pc, d, e'
SECTION = '@section("__TEXT,__swift_ipint,regular,pure_instructions")'
THROW = ('    IPIntFrame.setExceptionCode(IPINT_EXC_OUT_OF_BOUNDS_MEMORY_ACCESS)\n'
         '    become ipintCheckDebuggerHookAndThrowTrap(' + CALL + ')')


def camel(n):
    return ''.join(w.capitalize() for w in n.split('_'))


def neg_load(expr):
    return ('#if IPINT_NEG\n  let x: UInt64 = %s &+ 1  // negative control\n#else\n  let x: UInt64 = %s\n#endif'
            % (expr, expr))


NEG_STORE = ('#if IPINT_NEG\n  let v: UInt64 = st.u64(0) &+ 1  // negative control\n#else\n'
             '  let v: UInt64 = st.u64(0)\n#endif')

LOAD = '''%(sec)s
@_silgen_name("swift_ipint_%(n)s")
@convention(preserve: "x19")
func ipint%(c)s(%(a)s) {
  let st = IPIntStack()
  let h = IPIntMemory.memargHalfword(pc)
  if _slowPath(!IPIntMemory.isShortMemarg(h)) {
    become ipint%(c)sSlow(%(call)s)
  }
  let fa = IPIntMemory.shortMemargStart(h, st.u64(0))
  if _slowPath(fa.address >= UInt64(bc.raw)) {
    become ipint%(c)sSlow(%(call)s)
  }
  if _slowPath(fa.start &+ (%(size)d - 1) >= UInt64(bc.raw)) {
    become ipint%(c)sSlow(%(call)s)
  }
  let mem = IPIntMemory.span0(fa, size: %(size)d, IPIntMemoryBounds(mb, bc))
%(x)s
  %(push)s
  let next = pc + 3
  become ipintSlot(next)(a, b, mb, bc, c, mc, next, d, e)
}

%(sec)s
@_silgen_name("swift_ipint_%(n)s_slow")
@convention(preserve: "x19")
@inline(never)
func ipint%(c)sSlow(%(a)s) {
  let st = IPIntStack()
  let m = IPIntMemory.memarg(pc, at: 1)
  guard let mem = IPIntMemory.anySlice(memory: m.memory, offset: m.offset, st.u64(0), size: %(size)d, IPIntMemoryBounds(mb, bc)) else {
%(throw)s
  }
%(x)s
  %(push)s
  let next = m.next
  become ipintSlot(next)(a, b, mb, bc, c, mc, next, d, e)
}
'''

STORE = '''%(sec)s
@_silgen_name("swift_ipint_%(n)s")
@convention(preserve: "x19")
func ipint%(c)s(%(a)s) {
  let st = IPIntStack()
  let h = IPIntMemory.memargHalfword(pc)
  if _slowPath(!IPIntMemory.isShortMemarg(h)) {
    become ipint%(c)sSlow(%(call)s)
  }
  let fa = IPIntMemory.shortMemargStart(h, st.u64(1))
  if _slowPath(fa.address >= UInt64(bc.raw)) {
    become ipint%(c)sSlow(%(call)s)
  }
  if _slowPath(fa.start &+ (%(size)d - 1) >= UInt64(bc.raw)) {
    become ipint%(c)sSlow(%(call)s)
  }
  var mem = IPIntMemory.span0(fa, size: %(size)d, IPIntMemoryBounds(mb, bc))
%(v)s
  %(st)s
  st.drop(2)
  let next = pc + 3
  become ipintSlot(next)(a, b, mb, bc, c, mc, next, d, e)
}

%(sec)s
@_silgen_name("swift_ipint_%(n)s_slow")
@convention(preserve: "x19")
@inline(never)
func ipint%(c)sSlow(%(a)s) {
  let st = IPIntStack()
  let m = IPIntMemory.memarg(pc, at: 1)
  guard var mem = IPIntMemory.anySlice(memory: m.memory, offset: m.offset, st.u64(1), size: %(size)d, IPIntMemoryBounds(mb, bc)) else {
%(throw)s
  }
%(v)s
  %(st)s
  st.drop(2)
  let next = m.next
  become ipintSlot(next)(a, b, mb, bc, c, mc, next, d, e)
}
'''

out = ['// GENERATED by scripts/ipint/gen-mem.py: the IPInt integer and float loads and stores, fast and slow handlers',
       '// in __TEXT,__swift_ipint (see the generator). Compiled with IPIntViews.swift (scripts/compile-ipint.sh).',
       '// The fast handlers come first and the slow ones after them, so the hot code is contiguous.', '', 'import SwiftIPIntViews', '']
names = []
fast, slow = [], []
for name, (size, expr) in list(LOADS.items()) + list(FLOAT_LOADS.items()):
    names.append(name)
    f, sl = (LOAD % dict(n=name, c=camel(name), a=ARGS, call=CALL, size=size, x=neg_load(expr), sec=SECTION,
                         throw=THROW, push=PUSH_FLOAT if name in FLOAT_LOADS else PUSH_INT)).split('\n\n', 1)
    fast.append(f + '\n'); slow.append(sl)
for name, (size, stmt) in STORES.items():
    names.append(name)
    f, sl = (STORE % dict(n=name, c=camel(name), a=ARGS, call=CALL, size=size, st=stmt, sec=SECTION,
                          throw=THROW, v=NEG_STORE)).split('\n\n', 1)
    fast.append(f + '\n'); slow.append(sl)
out += fast + slow
open(OUT, 'w').write(license_header.SWIFT + '\n'.join(out))
old = os.path.join(HERE, 'list-mem-table.txt')
if os.path.exists(old):
    os.remove(old)
open(os.path.join(HERE, 'list-mem.txt'), 'w').write(
    ''.join('ipint_%s\n' % n for n in names) + ''.join('ipint_%s_slow_path =region\n' % n for n in names))
print('%d ops, %d handlers -> %s' % (len(names), 2 * len(names), OUT))
