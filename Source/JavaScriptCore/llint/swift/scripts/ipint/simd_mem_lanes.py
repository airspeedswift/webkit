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

"""U6: memory, const/shuffle/swizzle, splat, and lane emitters for gen-simd.py."""
from simd_defs import SIG, ARGS, VTYPES, VEC_IO

def emit_mem(name, t4fn):
    short = name[len('simd_'):]
    if short == 'v128_load_mem':
        return (16, 2, '  st.setV128(0, mem.v128())\n  ipintSimdNegateTop()')
    if short == 'v128_store_mem':
        return ('store16', 16, 2)
    if short in ('v128_load32_zero_mem', 'v128_load64_zero_mem'):
        w = 4 if '32' in short else 8
        ex = 'UInt64(mem.u32())' if w == 4 else 'mem.u64()'
        return (w, 2, f'  st.setV128(0, SIMD2<UInt64>({ex}, 0))\n  ipintSimdNegateTop()')
    for k, (in_v, half_fn, out_v, op) in {
        'v128_load_8x8s_mem': ('Vec8xInt8', 'half8x8', 'Vec8xInt16', 'sext'),
        'v128_load_8x8u_mem': ('Vec8xInt8', 'half8x8', 'Vec8xInt16', 'zext'),
        'v128_load_16x4s_mem': ('Vec4xInt16', 'half16x4', 'Vec4xInt32', 'sext'),
        'v128_load_16x4u_mem': ('Vec4xInt16', 'half16x4', 'Vec4xInt32', 'zext'),
        'v128_load_32x2s_mem': ('Vec2xInt32', 'half32x2', 'Vec2xInt64', 'sext'),
        'v128_load_32x2u_mem': ('Vec2xInt32', 'half32x2', 'Vec2xInt64', 'zext'),
    }.items():
        if short == k:
            _, set_out = VEC_IO[out_v]
            body = (f'  let dv = mem.{half_fn}()\n'
                    f'  st.{set_out}(0, Builtin.{op}_{in_v}_{out_v}(dv))\n'
                    f'  ipintSimdNegateTop()')
            return (8, 2, body)
    for w in (8, 16, 32):
        if short == f'v128_load{w}_splat_mem':
            body = f'  st.setSplat{w}(0, mem.u{w}())\n  ipintSimdNegateTop()'
            return (w // 8, 2, body)
    if short == 'v128_load64_splat_mem':
        return (8, 2, '  let x = mem.u64()\n  st.setV128(0, SIMD2<UInt64>(x, x))\n  ipintSimdNegateTop()')
    for w, mask in [(8, 15), (16, 7), (32, 3), (64, 1)]:
        eb = w // 8
        if short == f'v128_load{w}_lane_mem':
            return ('load_lane', eb, mask, w)
        if short == f'v128_store{w}_lane_mem':
            return ('store_lane', eb, mask, w)
    return None

SECTION = '@section("__TEXT,__swift_ipint,regular,pure_instructions")'
THROW = ('    IPIntFrame.setExceptionCode(IPINT_EXC_OUT_OF_BOUNDS_MEMORY_ACCESS)\n'
         f'    become ipintCheckDebuggerHookAndThrowTrap({ARGS})')
# Negative control of the slow handlers (-D IPINT_NEG): a wrong result or stored value only when the slow handler
# runs, so a test that passes under it does not exercise the slow handlers.
NEG_RESULT = ('#if IPINT_NEG\n  let negst = IPIntStack()  // negative control (the stack as it is now, after any drop)\n'
              '  let negv = negst.v128(0)\n  negst.setV128(0, SIMD2<UInt64>(negv[0] &+ 1, negv[1]))\n#endif\n')


def render_mem(name, camel_name, t4fn):
    """The SIMD memory op `name` as two handlers in __TEXT,__swift_ipint (see gen-mem.py, which does the same for the
    scalar loads and stores): the fast handler (memory 0, a one-byte flags and offset, the address and the access's
    end below the bounds-checking size x23, each checked by its own compare and branch to the slow handler) and the
    slow handler (any memarg, any memory, memory64; throws OutOfBoundsMemoryAccess). Returns (fast, slow) or None."""
    spec = emit_mem(name, t4fn)
    if spec is None:
        return None
    kind = spec[0] if isinstance(spec[0], str) else 'load'
    if kind == 'store16':
        size, addr_slot = 16, 1
    elif kind in ('load_lane', 'store_lane'):
        size, addr_slot = spec[1], 1
    else:
        size, addr_slot = spec[0], 0
    store = kind in ('store16', 'store_lane')
    bind = 'var' if store else 'let'
    slow_name = f'ipint{camel_name}Slow'

    def head(sym, extra=''):
        return (f'{SECTION}\n'
                f'@_silgen_name("swift_ipint_{sym}")\n'
                f'@convention(preserve: "x19")\n{extra}'
                f'func ipint{camel_name}{"Slow" if sym.endswith("_slow") else ""}({SIG}) {{\n'
                f'  let t4 = {t4fn}(pc)\n'
                f'  let st = IPIntStack()\n')

    def to_slow():
        return f'    become {slow_name}({ARGS})\n  }}\n'

    fast_access = (f'  let h = IPIntMemory.simdMemargHalfword(t4)\n'
                   f'  if _slowPath(!IPIntMemory.isShortMemarg(h)) {{\n' + to_slow() +
                   f'  let fa = IPIntMemory.shortMemargStart(h, st.u64({addr_slot}))\n'
                   f'  if _slowPath(fa.address >= UInt64(bc)) {{\n' + to_slow() +
                   f'  if _slowPath(fa.start &+ ({size} - 1) >= UInt64(bc)) {{\n' + to_slow() +
                   f'  {bind} mem = IPIntMemory.span0(fa, size: {size}, unsafe IPIntMemoryBounds(mb, bc))\n')
    slow_access = (f'  let m = IPIntMemory.memarg(t4, at: 0)\n'
                   f'  guard {bind} mem = IPIntMemory.anySlice(memory: m.memory, offset: m.offset, st.u64({addr_slot}), '
                   f'size: {size}, unsafe IPIntMemoryBounds(mb, bc)) else {{\n{THROW}\n  }}\n')
    tail = '  become ipintSlot(next)(a, b, mb, bc, c, mc, next, d, e)\n}\n'

    def body(slow):
        # (the statements after the access, whether a lane byte follows the memarg)
        if kind == 'store16':
            neg = 'mem.storeV128(SIMD2<UInt64>(st.v128(0)[0] &+ 1, st.v128(0)[1]))'
            stmts = ('#if IPINT_SIMD_NEG\n  let v = st.v128(0)\n  mem.storeV128(SIMD2<UInt64>(v[0] ^ 1, v[1]))\n'
                     + (f'#elseif IPINT_NEG\n  {neg}  // negative control\n' if slow else '') +
                     '#else\n  mem.storeV128(st.v128(0))\n#endif\n  unsafe st.drop(2)\n')
            return stmts, False
        if kind == 'load_lane':
            _, eb, mask, w = spec
            stmts = (f'  let lane = Int(LANEPC.u8(0) & {mask})\n'
                     f'  st.setV128(1, st.v128(0))\n'
                     f'  st.setLaneU{w}(1, lane, mem.u{w}())\n'
                     f'  unsafe st.drop(1)\n'
                     f'  ipintSimdNegateTop()\n' + (NEG_RESULT if slow else ''))
            return stmts, True
        if kind == 'store_lane':
            _, eb, mask, w = spec
            stmts = (f'  let lane = Int(LANEPC.u8(0) & {mask})\n'
                     f'  let val = st.laneU{w}(0, lane)\n'
                     f'#if IPINT_SIMD_NEG\n  mem.storeU{w}(val ^ 1)\n'
                     + (f'#elseif IPINT_NEG\n  mem.storeU{w}(val &+ 1)  // negative control\n' if slow else '') +
                     f'#else\n  mem.storeU{w}(val)\n#endif\n'
                     f'  unsafe st.drop(2)\n')
            return stmts, True
        _, _, b = spec
        return b + '\n' + (NEG_RESULT if slow else ''), False

    stmts, lane = body(False)
    fast = (head(name) + fast_access + stmts.replace('LANEPC.u8(0)', 't4.u8(2)') +
            f'  let next = t4 + {3 if lane else 2}\n' + tail)
    stmts, lane = body(True)
    slow = (head(name + '_slow', '@inline(never)\n') + slow_access + stmts.replace('LANEPC.u8(0)', 'm.next.u8(0)') +
            f'  let next = {"m.next + 1" if lane else "m.next"}\n' + tail)
    return fast, slow

def render_const_lane_splat(name, camel_name, t4fn):
    short = name[len('simd_'):]
    head = (f'@_silgen_name("swift_ipint_{name}")\n'
            f'@convention(preserve: "x19")\n'
            f'func ipint{camel_name}({SIG}) {{\n'
            f'  let t4 = {t4fn}(pc)\n')
    if short == 'v128_const':
        return head + '''  IPIntStack.pushV128(t4.v128(0))
  ipintSimdNegateTop()
  let next = t4 + 16
  become ipintSlot(next)(a, b, mb, bc, c, mc, next, d, e)
}
'''
    if short == 'i8x16_shuffle':
        return head + '''  let st = IPIntStack()
  let bv = st.vec8x16(0)
  let av = st.vec8x16(1)
  let idx = t4.vec8x16(0)
  st.setVec8x16(1, Builtin.int_aarch64_neon_tbl2_Vec16xInt8(av, bv, idx))
  unsafe st.drop(1)
  ipintSimdNegateTop()
  let next = t4 + 16
  become ipintSlot(next)(a, b, mb, bc, c, mc, next, d, e)
}
'''
    if short in ('i8x16_swizzle', 'i8x16_relaxed_swizzle'):
        return head + '''  let st = IPIntStack()
  let idx = st.vec8x16(0)
  let av = st.vec8x16(1)
  st.setVec8x16(1, Builtin.int_aarch64_neon_tbl1_Vec16xInt8(av, idx))
  unsafe st.drop(1)
  ipintSimdNegateTop()
  become ipintSlot(t4)(a, b, mb, bc, c, mc, t4, d, e)
}
'''
    for sh, expr in {
        'i8x16_splat': 'st.setSplat8(0, UInt8(truncatingIfNeeded: st.u32(0)))',
        'i16x8_splat': 'st.setSplat16(0, UInt16(truncatingIfNeeded: st.u32(0)))',
        'i32x4_splat': 'st.setSplat32(0, st.u32(0))',
        'f32x4_splat': 'st.setSplat32(0, st.u32(0))',
        'i64x2_splat': 'let x = st.u64(0); st.setV128(0, SIMD2<UInt64>(x, x))',
        'f64x2_splat': 'let x = st.u64(0); st.setV128(0, SIMD2<UInt64>(x, x))',
    }.items():
        if short == sh:
            return head + f'  let st = IPIntStack()\n  {expr}\n  ipintSimdNegateTop()\n  become ipintSlot(t4)(a, b, mb, bc, c, mc, t4, d, e)\n}}\n'
    for vt, (_, lanes, _, eb) in VTYPES.items():
        mask = lanes - 1
        w = eb * 8
        if short == f'{vt}_extract_lane_s':
            return head + f'  let st = IPIntStack()\n  let lane = Int(t4.u8(0) & {mask})\n  let v = Int32(st.laneI{w}(0, lane))\n  st.setInt(0, UInt64(UInt32(bitPattern: v)))\n  ipintSimdNegateTop()\n  let next = t4 + 1\n  become ipintSlot(next)(a, b, mb, bc, c, mc, next, d, e)\n}}\n'
        if short == f'{vt}_extract_lane_u':
            return head + f'  let st = IPIntStack()\n  let lane = Int(t4.u8(0) & {mask})\n  let v = UInt64(st.laneU{w}(0, lane))\n  st.setInt(0, v)\n  ipintSimdNegateTop()\n  let next = t4 + 1\n  become ipintSlot(next)(a, b, mb, bc, c, mc, next, d, e)\n}}\n'
        if short == f'{vt}_extract_lane':
            setter = 'setFloatBits' if vt.startswith('f') else 'setInt'
            return head + f'  let st = IPIntStack()\n  let lane = Int(t4.u8(0) & {mask})\n  let v = UInt64(st.laneU{w}(0, lane))\n  st.{setter}(0, v)\n  ipintSimdNegateTop()\n  let next = t4 + 1\n  become ipintSlot(next)(a, b, mb, bc, c, mc, next, d, e)\n}}\n'
        if short == f'{vt}_replace_lane':
            if eb == 1:
                src = 'UInt8(truncatingIfNeeded: st.u32(0))'
            elif eb == 2:
                src = 'UInt16(truncatingIfNeeded: st.u32(0))'
            elif eb == 4:
                src = 'st.u32(0)'
            else:
                src = 'st.u64(0)'
            return head + f'  let st = IPIntStack()\n  let lane = Int(t4.u8(0) & {mask})\n  st.setLaneU{w}(1, lane, {src})\n  unsafe st.drop(1)\n  ipintSimdNegateTop()\n  let next = t4 + 1\n  become ipintSlot(next)(a, b, mb, bc, c, mc, next, d, e)\n}}\n'
    return None
