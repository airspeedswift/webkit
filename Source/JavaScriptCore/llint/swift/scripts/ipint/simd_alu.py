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

"""U6: comparison, bitwise, and integer ALU emitters for gen-simd.py."""
from simd_defs import SIG, VTYPES, VEC_IO, INT_CMP, FP_CMP

def render_cmp_bitwise_int(name, camel_name, t4fn):
    short = name[len('simd_'):]
    head = (f'@_silgen_name("swift_ipint_{name}")\n'
            f'@convention(preserve: "x19")\n'
            f'func ipint{camel_name}({SIG}) {{\n'
            f'  let t4 = {t4fn}(pc)\n'
            f'  let st = IPIntStack()\n')
    tail = '  ipintSimdNegateTop()\n  become ipintSlot(t4)(a, b, mb, bc, c, mc, t4, d, e)\n}\n'

    # 1. Integer & float comparisons
    for vt in ('i8x16', 'i16x8', 'i32x4', 'i64x2'):
        bvt, lanes, bits, _ = VTYPES[vt]
        vbt = f'Vec{lanes}xInt{bits}'
        get_v, set_v = VEC_IO[vbt]
        for suf, pred in INT_CMP.items():
            if short == f'{vt}_{suf}':
                return head + f'''  let bv = st.{get_v}(0)
  let av = st.{get_v}(1)
  let r = Builtin.sext_Vec{lanes}xInt1_{vbt}(Builtin.cmp_{pred}_{vbt}(av, bv))
  st.{set_v}(1, r)
  unsafe st.drop(1)
''' + tail

    for vt, ivt, lanes, bits in [('f32x4', 'Vec4xInt32', 4, 32), ('f64x2', 'Vec2xInt64', 2, 64)]:
        fvt = f'Vec{lanes}xFPIEEE{bits}'
        get_f, _ = VEC_IO[fvt]
        _, set_i = VEC_IO[ivt]
        for suf, pred in FP_CMP.items():
            if short == f'{vt}_{suf}':
                return head + f'''  let bv = st.{get_f}(0)
  let av = st.{get_f}(1)
  let r = Builtin.sext_Vec{lanes}xInt1_{ivt}(Builtin.fcmp_{pred}_{fvt}(av, bv))
  st.{set_i}(1, r)
  unsafe st.drop(1)
''' + tail

    # 2. v128 bitwise & any_true & laneselect
    if short == 'v128_not':
        return head + '''  let av = st.v128(0)
  st.setV128(0, SIMD2<UInt64>(~av[0], ~av[1]))
''' + tail
    if short in ('v128_and', 'v128_or', 'v128_xor', 'v128_andnot'):
        op_expr = {
            'v128_and': 'SIMD2<UInt64>(av[0] & bv[0], av[1] & bv[1])',
            'v128_or': 'SIMD2<UInt64>(av[0] | bv[0], av[1] | bv[1])',
            'v128_xor': 'SIMD2<UInt64>(av[0] ^ bv[0], av[1] ^ bv[1])',
            'v128_andnot': 'SIMD2<UInt64>(av[0] & ~bv[0], av[1] & ~bv[1])',
        }[short]
        return head + f'''  let bv = st.v128(0)
  let av = st.v128(1)
  st.setV128(1, {op_expr})
  unsafe st.drop(1)
''' + tail
    if short == 'v128_bitselect' or short.endswith('_relaxed_laneselect'):
        return head + '''  let mask = st.v128(0)
  let bv = st.v128(1)
  let av = st.v128(2)
  st.setV128(2, SIMD2<UInt64>((av[0] & mask[0]) | (bv[0] & ~mask[0]), (av[1] & mask[1]) | (bv[1] & ~mask[1])))
  unsafe st.drop(2)
''' + tail
    if short == 'v128_any_true':
        return head + '''  let v = st.v128(0)
  st.setInt(0, (v[0] | v[1]) != 0 ? 1 : 0)
''' + tail

    # 3. Integer unary / binary / shift / reductions
    for vt in ('i8x16', 'i16x8', 'i32x4', 'i64x2'):
        bvt, lanes, bits, _ = VTYPES[vt]
        vn = f'Vec{lanes}xInt{bits}'
        get_v, set_v = VEC_IO[vn]
        if short == f'{vt}_abs':
            return head + f'''  let av = st.{get_v}(0)
  let z: Builtin.Int1 = Builtin.zeroInitializer()
  st.{set_v}(0, Builtin.int_abs_{vn}(av, z))
''' + tail
        if short == f'{vt}_neg':
            return head + f'''  let av = st.{get_v}(0)
  let z: {bvt} = Builtin.zeroInitializer()
  st.{set_v}(0, Builtin.sub_{vn}(z, av))
''' + tail
        if short == f'{vt}_all_true':
            if vt == 'i64x2':
                return head + '''  let v = st.v128(0)
  st.setInt(0, (v[0] != 0 && v[1] != 0) ? 1 : 0)
''' + tail
            return head + f'''  let av = st.{get_v}(0)
  let minLane = UInt32(Builtin.int_aarch64_neon_uminv_Int32_{vn}(av))
  st.setInt(0, minLane != 0 ? 1 : 0)
''' + tail
        for bop in ('add', 'sub', 'mul'):
            if short == f'{vt}_{bop}':
                return head + f'''  let bv = st.{get_v}(0)
  let av = st.{get_v}(1)
  st.{set_v}(1, Builtin.{bop}_{vn}(av, bv))
  unsafe st.drop(1)
''' + tail
        for sop, intr in [('add_sat_s', 'sadd_sat'), ('add_sat_u', 'uadd_sat'),
                          ('sub_sat_s', 'ssub_sat'), ('sub_sat_u', 'usub_sat'),
                          ('min_s', 'smin'), ('min_u', 'umin'),
                          ('max_s', 'smax'), ('max_u', 'umax')]:
            if short == f'{vt}_{sop}':
                return head + f'''  let bv = st.{get_v}(0)
  let av = st.{get_v}(1)
  st.{set_v}(1, Builtin.int_{intr}_{vn}(av, bv))
  unsafe st.drop(1)
''' + tail
        for shop, intr in [('shl', 'shl'), ('shr_s', 'ashr'), ('shr_u', 'lshr')]:
            if short == f'{vt}_{shop}':
                splat_fn = f'ipintSplat{bits}x{lanes}'
                sc_t = f'UInt{bits}'
                return head + f'''  let amt = {sc_t}(truncatingIfNeeded: st.u32(0) & {bits - 1})
  let sv = {splat_fn}(amt)
  let av = st.{get_v}(1)
  st.{set_v}(1, Builtin.{intr}_{vn}(av, sv))
  unsafe st.drop(1)
''' + tail

    if short == 'i8x16_popcnt':
        return head + '''  let av = st.vec8x16(0)
  st.setVec8x16(0, Builtin.int_ctpop_Vec16xInt8(av))
''' + tail
    if short in ('i8x16_avgr_u', 'i16x8_avgr_u'):
        vn = 'Vec16xInt8' if short.startswith('i8') else 'Vec8xInt16'
        get_v, set_v = VEC_IO[vn]
        return head + f'''  let bv = st.{get_v}(0)
  let av = st.{get_v}(1)
  st.{set_v}(1, Builtin.int_aarch64_neon_urhadd_{vn}(av, bv))
  unsafe st.drop(1)
''' + tail
    if short in ('i16x8_q15mulr_sat_s', 'i16x8_relaxed_q15mulr_s'):
        return head + '''  let bv = st.vec16x8(0)
  let av = st.vec16x8(1)
  st.setVec16x8(1, Builtin.int_aarch64_neon_sqrdmulh_Vec8xInt16(av, bv))
  unsafe st.drop(1)
''' + tail
    if short == 'i8x16_bitmask':
        return head + '''  let av = st.vec8x16(0)
  let s7 = ipintSplat8x16(7)
  let bits = Builtin.lshr_Vec16xInt8(av, s7)
  let w = ipintVec8x16(0x8040_2010_0804_0201, 0x8040_2010_0804_0201)
  let prod = ipintAsV128(Builtin.mul_Vec16xInt8(bits, w))
  let lo = UInt32(Builtin.int_aarch64_neon_uaddv_Int32_Vec8xInt8(ipintAsVec8x8(prod[0]))) & 0xff
  let hi = UInt32(Builtin.int_aarch64_neon_uaddv_Int32_Vec8xInt8(ipintAsVec8x8(prod[1]))) & 0xff
  st.setInt(0, UInt64(lo | (hi &<< 8)))
''' + tail
    if short == 'i16x8_bitmask':
        return head + '''  let av = st.vec16x8(0)
  let s15 = ipintSplat16x8(15)
  let bits = Builtin.lshr_Vec8xInt16(av, s15)
  let w = ipintVec16x8(0x0008_0004_0002_0001, 0x0080_0040_0020_0010)
  let prod = Builtin.mul_Vec8xInt16(bits, w)
  let mask = UInt32(Builtin.int_aarch64_neon_uaddv_Int32_Vec8xInt16(prod)) & 0xff
  st.setInt(0, UInt64(mask))
''' + tail
    if short == 'i32x4_bitmask':
        return head + '''  let av = st.vec32x4(0)
  let s31 = ipintSplat32x4(31)
  let bits = Builtin.lshr_Vec4xInt32(av, s31)
  let w = ipintVec32x4(1, 2, 4, 8)
  let prod = Builtin.mul_Vec4xInt32(bits, w)
  let mask = UInt32(Builtin.int_aarch64_neon_uaddv_Int32_Vec4xInt32(prod)) & 0xf
  st.setInt(0, UInt64(mask))
''' + tail
    if short == 'i64x2_bitmask':
        return head + '''  let v = st.v128(0)
  st.setInt(0, (v[0] &>> 63) | ((v[1] &>> 63) &<< 1))
''' + tail
    return None
