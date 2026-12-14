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

"""U6: narrowing, widening, dot products, float ALU, and conversions for gen-simd.py."""
from simd_defs import SIG, VEC_IO

def render_fp_conv_ext(name, camel_name, t4fn):
    short = name[len('simd_'):]
    head = (f'@_silgen_name("swift_ipint_{name}")\n'
            f'@convention(preserve: "x19")\n'
            f'func ipint{camel_name}({SIG}) {{\n'
            f'  let t4 = {t4fn}(pc)\n'
            f'  let st = IPIntStack()\n')
    tail = '  ipintSimdNegateTop()\n  become ipintSlot(t4)(a, b, mb, bc, c, mc, t4, d, e)\n}\n'

    # 1. Narrowing
    for sh, in_v, out_v, fn in [
        ('i8x16_narrow_i16x8_s', 'Vec8xInt16', 'Vec8xInt8', 'sqxtn'),
        ('i8x16_narrow_i16x8_u', 'Vec8xInt16', 'Vec8xInt8', 'sqxtun'),
        ('i16x8_narrow_i32x4_s', 'Vec4xInt32', 'Vec4xInt16', 'sqxtn'),
        ('i16x8_narrow_i32x4_u', 'Vec4xInt32', 'Vec4xInt16', 'sqxtun'),
    ]:
        if short == sh:
            get_in, _ = VEC_IO[in_v]
            return head + f'''  let bv = st.{get_in}(0)
  let av = st.{get_in}(1)
  let lo = ipintBits64(Builtin.int_aarch64_neon_{fn}_{out_v}(av))
  let hi = ipintBits64(Builtin.int_aarch64_neon_{fn}_{out_v}(bv))
  st.setV128(1, SIMD2<UInt64>(lo, hi))
  unsafe st.drop(1)
''' + tail

    # 2. extend_low / extend_high & extmul_low / extmul_high
    for out_vt, half_v, half_fn, full_v, src_vt in [
        ('i16x8', 'Vec8xInt8', 'half8x8', 'Vec8xInt16', 'i8x16'),
        ('i32x4', 'Vec4xInt16', 'half16x4', 'Vec4xInt32', 'i16x8'),
        ('i64x2', 'Vec2xInt32', 'half32x2', 'Vec2xInt64', 'i32x4'),
    ]:
        _, set_full = VEC_IO[full_v]
        for hl, idx in [('low', 0), ('high', 1)]:
            for sx, ext in [('s', 'sext'), ('u', 'zext')]:
                if short == f'{out_vt}_extend_{hl}_{src_vt}_{sx}':
                    return head + f'''  let h = st.{half_fn}(0, {idx})
  st.{set_full}(0, Builtin.{ext}_{half_v}_{full_v}(h))
''' + tail
                if short == f'{out_vt}_extmul_{hl}_{src_vt}_{sx}':
                    return head + f'''  let hb = st.{half_fn}(0, {idx})
  let ha = st.{half_fn}(1, {idx})
  let r = Builtin.mul_{full_v}(Builtin.{ext}_{half_v}_{full_v}(ha), Builtin.{ext}_{half_v}_{full_v}(hb))
  st.{set_full}(1, r)
  unsafe st.drop(1)
''' + tail

    # 3. extadd_pairwise & dot products
    for sh, fn, out_v, in_v in [
        ('i16x8_extadd_pairwise_i8x16_s', 'saddlp', 'Vec8xInt16', 'Vec16xInt8'),
        ('i16x8_extadd_pairwise_i8x16_u', 'uaddlp', 'Vec8xInt16', 'Vec16xInt8'),
        ('i32x4_extadd_pairwise_i16x8_s', 'saddlp', 'Vec4xInt32', 'Vec8xInt16'),
        ('i32x4_extadd_pairwise_i16x8_u', 'uaddlp', 'Vec4xInt32', 'Vec8xInt16'),
    ]:
        if short == sh:
            get_in, _ = VEC_IO[in_v]
            _, set_out = VEC_IO[out_v]
            return head + f'''  let av = st.{get_in}(0)
  st.{set_out}(0, Builtin.int_aarch64_neon_{fn}_{out_v}_{in_v}(av))
''' + tail

    if short == 'i32x4_dot_i16x8_s':
        return head + '''  let lo = Builtin.int_aarch64_neon_smull_Vec4xInt32(st.half16x4(1, 0), st.half16x4(0, 0))
  let hi = Builtin.int_aarch64_neon_smull_Vec4xInt32(st.half16x4(1, 1), st.half16x4(0, 1))
  st.setVec32x4(1, Builtin.int_aarch64_neon_addp_Vec4xInt32(lo, hi))
  unsafe st.drop(1)
''' + tail

    if short == 'i16x8_relaxed_dot_i8x16_i7x16_s':
        return head + '''  let lo = Builtin.int_aarch64_neon_smull_Vec8xInt16(st.half8x8(1, 0), st.half8x8(0, 0))
  let hi = Builtin.int_aarch64_neon_smull_Vec8xInt16(st.half8x8(1, 1), st.half8x8(0, 1))
  st.setVec16x8(1, Builtin.int_aarch64_neon_addp_Vec8xInt16(lo, hi))
  unsafe st.drop(1)
''' + tail

    if short == 'i32x4_relaxed_dot_i8x16_i7x16_add_s':
        return head + '''  let vc = st.vec32x4(0)
  let lo = Builtin.int_aarch64_neon_smull_Vec8xInt16(st.half8x8(2, 0), st.half8x8(1, 0))
  let hi = Builtin.int_aarch64_neon_smull_Vec8xInt16(st.half8x8(2, 1), st.half8x8(1, 1))
  let p16 = Builtin.int_aarch64_neon_addp_Vec8xInt16(lo, hi)
  let p32 = Builtin.int_aarch64_neon_saddlp_Vec4xInt32_Vec8xInt16(p16)
  st.setVec32x4(2, Builtin.add_Vec4xInt32(p32, vc))
  unsafe st.drop(2)
''' + tail

    # 4. Float unary / binary / min / max / pmin / pmax / madd / nmadd
    for vt, fvn, ivn, lanes in [('f32x4', 'Vec4xFPIEEE32', 'Vec4xInt32', 4), ('f64x2', 'Vec2xFPIEEE64', 'Vec2xInt64', 2)]:
        get_f, set_f = VEC_IO[fvn]
        get_i, set_i = VEC_IO[ivn]
        if short == f'{vt}_neg':
            return head + f'''  let av = st.{get_f}(0)
  st.{set_f}(0, Builtin.fneg_{fvn}(av))
''' + tail
        for uop, intr in [('abs', 'fabs'), ('sqrt', 'sqrt'), ('ceil', 'ceil'),
                          ('floor', 'floor'), ('trunc', 'trunc'), ('nearest', 'roundeven')]:
            if short == f'{vt}_{uop}':
                return head + f'''  let av = st.{get_f}(0)
  st.{set_f}(0, Builtin.int_{intr}_{fvn}(av))
''' + tail
        for bop in ('add', 'sub', 'mul', 'div'):
            if short == f'{vt}_{bop}':
                return head + f'''  let bv = st.{get_f}(0)
  let av = st.{get_f}(1)
  st.{set_f}(1, Builtin.f{bop}_{fvn}(av, bv))
  unsafe st.drop(1)
''' + tail
        for mop, intr in [('min', 'minimum'), ('relaxed_min', 'minimum'),
                          ('max', 'maximum'), ('relaxed_max', 'maximum')]:
            if short == f'{vt}_{mop}':
                return head + f'''  let bv = st.{get_f}(0)
  let av = st.{get_f}(1)
  st.{set_f}(1, Builtin.int_{intr}_{fvn}(av, bv))
  unsafe st.drop(1)
''' + tail
        if short in (f'{vt}_pmin', f'{vt}_pmax'):
            cmp_args = '(av, bv)' if short.endswith('pmin') else '(bv, av)'
            return head + f'''  let bv = st.{get_f}(0)
  let av = st.{get_f}(1)
  let mask = Builtin.sext_Vec{lanes}xInt1_{ivn}(Builtin.fcmp_ogt_{fvn}{cmp_args})
  let ones = Builtin.sext_Vec{lanes}xInt1_{ivn}(Builtin.cmp_eq_{ivn}(mask, mask))
  let bu = st.{get_i}(0)
  let au = st.{get_i}(1)
  let r = Builtin.or_{ivn}(Builtin.and_{ivn}(bu, mask), Builtin.and_{ivn}(au, Builtin.xor_{ivn}(mask, ones)))
  st.{set_i}(1, r)
  unsafe st.drop(1)
''' + tail
        if short == f'{vt}_relaxed_madd':
            return head + f'''  let vc = st.{get_f}(0)
  let vb = st.{get_f}(1)
  let va = st.{get_f}(2)
  st.{set_f}(2, Builtin.int_fma_{fvn}(va, vb, vc))
  unsafe st.drop(2)
''' + tail
        if short == f'{vt}_relaxed_nmadd':
            return head + f'''  let vc = st.{get_f}(0)
  let vb = st.{get_f}(1)
  let va = Builtin.fneg_{fvn}(st.{get_f}(2))
  st.{set_f}(2, Builtin.int_fma_{fvn}(va, vb, vc))
  unsafe st.drop(2)
''' + tail

    # 5. Float <-> Int / f32 <-> f64 conversions
    if short == 'f32x4_demote_f64x2_zero':
        return head + '''  let da = st.vecF64x2(0)
  let lo = ipintBits64(Builtin.fptrunc_Vec2xFPIEEE64_Vec2xFPIEEE32(da))
  st.setV128(0, SIMD2<UInt64>(lo, 0))
''' + tail
    if short == 'f64x2_promote_low_f32x4':
        return head + '''  let lo = st.halfF32x2(0, 0)
  st.setVecF64x2(0, Builtin.fpext_Vec2xFPIEEE32_Vec2xFPIEEE64(lo))
''' + tail
    if short in ('i32x4_trunc_sat_f32x4_s', 'i32x4_relaxed_trunc_f32x4_s'):
        return head + '''  let fa = st.vecF32x4(0)
  st.setVec32x4(0, Builtin.int_fptosi_sat_Vec4xInt32_Vec4xFPIEEE32(fa))
''' + tail
    if short in ('i32x4_trunc_sat_f32x4_u', 'i32x4_relaxed_trunc_f32x4_u'):
        return head + '''  let fa = st.vecF32x4(0)
  st.setVec32x4(0, Builtin.int_fptoui_sat_Vec4xInt32_Vec4xFPIEEE32(fa))
''' + tail
    if short in ('i32x4_trunc_sat_f64x2_s_zero', 'i32x4_relaxed_trunc_f64x2_s_zero'):
        return head + '''  let da = st.vecF64x2(0)
  let i64 = Builtin.int_fptosi_sat_Vec2xInt64_Vec2xFPIEEE64(da)
  let lo = ipintBits64(Builtin.int_aarch64_neon_sqxtn_Vec2xInt32(i64))
  st.setV128(0, SIMD2<UInt64>(lo, 0))
''' + tail
    if short in ('i32x4_trunc_sat_f64x2_u_zero', 'i32x4_relaxed_trunc_f64x2_u_zero'):
        return head + '''  let da = st.vecF64x2(0)
  let u64 = Builtin.int_fptoui_sat_Vec2xInt64_Vec2xFPIEEE64(da)
  let lo = ipintBits64(Builtin.int_aarch64_neon_uqxtn_Vec2xInt32(u64))
  st.setV128(0, SIMD2<UInt64>(lo, 0))
''' + tail
    for sx, cv in [('s', 'sitofp'), ('u', 'uitofp')]:
        if short == f'f32x4_convert_i32x4_{sx}':
            return head + f'''  let ia = st.vec32x4(0)
  st.setVecF32x4(0, Builtin.{cv}_Vec4xInt32_Vec4xFPIEEE32(ia))
''' + tail
    for sx, ext, cv in [('s', 'sext', 'sitofp'), ('u', 'zext', 'uitofp')]:
        if short == f'f64x2_convert_low_i32x4_{sx}':
            return head + f'''  let lo = st.half32x2(0, 0)
  let w = Builtin.{ext}_Vec2xInt32_Vec2xInt64(lo)
  st.setVecF64x2(0, Builtin.{cv}_Vec2xInt64_Vec2xFPIEEE64(w))
''' + tail
    return None
