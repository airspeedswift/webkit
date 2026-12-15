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

"""U6: generate the Swift IPInt float class (llint/swift/ipint/IPIntFloat.swift, gen/list-float.txt compiled out,
gen/list-float-table.txt table-only). Semantics from InPlaceInterpreter64.asm:
  - a float is pushed as the vector register (pushv): its bits in the low lane, zero above; an int result as
    pushInt32 / pushInt64 (the value in both halves);
  - add / sub / mul / div / sqrt / ceil / floor / trunc / nearest (to nearest, ties to even) / abs / neg: the IEEE
    operation (the same instructions, so the same NaN bits);
  - min / max: equal operands combine bitwise (or for min, and for max: the right zero sign), ordered operands give
    the smaller / larger, a NaN operand gives a + b (a quiet NaN);
  - copysign: the bits of the magnitude with the sign bit of the other;
  - comparisons push 0 / 1 (ne is 1 for NaN);
  - conversions from integers, demote, promote, the reinterprets;
  - the truncations to integers trap outside the Wasm bounds: table-only, an operand out of range (or NaN) hands the
    instruction to the asm slot, which traps."""
import os
import sys
sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
import license_header  # noqa: E402
HERE = os.path.dirname(os.path.abspath(__file__))
OUT = os.path.join(HERE, '..', '..', 'ipint', 'IPIntFloat.swift')
ARGS = ('_ a: UInt, _ b: UInt, _ mb: IPIntMemoryBase, _ bc: IPIntBoundsCheckingSize, _ c: UInt, _ mc: UInt, _ pc: IPIntPC,\n'
        '    _ d: UInt, _ e: UInt')
def camel(n): return ''.join(w.capitalize() for w in n.split('_'))
T = {'f32': ('Float', 'UInt32'), 'f64': ('Double', 'UInt64')}
def fpush(t, expr): return 'SIMD2<UInt64>(UInt64((%s).bitPattern), 0)' % expr
def ipush(expr): return '{ let x = UInt64(%s); return SIMD2<UInt64>(x, x) }()' % expr
def ld(t, off=0):
    F, U = T[t]
    return '%s(bitPattern: %s(truncatingIfNeeded: st.u64(%d)))' % (F, U, off // 16)
fns = []; compiled = []; table = []
def binary(name, t, result):  # result: a Swift expression over x (lhs), y (rhs) -> SIMD2<UInt64>
    compiled.append(name)
    fns.append('''@_silgen_name("swift_ipint_%(n)s")
@convention(preserve: "x19")
func ipint%(c)s(%(a)s) {
  let st = IPIntStack()
  let y = %(y)s
  let x = %(x)s
#if IPINT_NEG
  st.setV128(1, SIMD2<UInt64>(0, 0))  // negative control
#else
  st.setV128(1, %(r)s)
#endif
  st.drop(1)
  let next = pc + 1
  become ipintSlot(next)(a, b, mb, bc, c, mc, next, d, e)
}
''' % dict(n=name, c=camel(name), a=ARGS, x=ld(t, 16), y=ld(t), r=result))
def unary(name, load, result, guard=None):
    (table if guard else compiled).append(name)
    g = ('  if _slowPath(!(%s)) { become ipintAsmSlot(pc)(a, b, mb, bc, c, mc, pc, d, e) }\n' % guard) if guard else ''
    fns.append('''@_silgen_name("swift_ipint_%(n)s")
@convention(preserve: "x19")
func ipint%(c)s(%(a)s) {
  let st = IPIntStack()
  let x = %(l)s
%(g)s#if IPINT_NEG
  st.setV128(0, SIMD2<UInt64>(0, 0))  // negative control
#else
  st.setV128(0, %(r)s)
#endif
  let next = pc + 1
  become ipintSlot(next)(a, b, mb, bc, c, mc, next, d, e)
}
''' % dict(n=name, c=camel(name), a=ARGS, l=load, g=g, r=result))
for t in ('f32', 'f64'):
    F, U = T[t]
    for op, sym in (('add', '+'), ('sub', '-'), ('mul', '*'), ('div', '/')):
        binary('%s_%s' % (t, op), t, fpush(t, 'x %s y' % sym))
    binary('%s_min' % t, t, fpush(t, 'x == y ? %s(bitPattern: x.bitPattern | y.bitPattern) : x < y ? x : x > y ? y : x + y' % F))
    binary('%s_max' % t, t, fpush(t, 'x == y ? %s(bitPattern: x.bitPattern & y.bitPattern) : x > y ? x : x < y ? y : x + y' % F))
    sign = '0x8000_0000' if t == 'f32' else '0x8000_0000_0000_0000'
    binary('%s_copysign' % t, t, fpush(t, '%s(bitPattern: (x.bitPattern & ~%s) | (y.bitPattern & %s))' % (F, sign, sign)))
    for op, cmp in (('eq', '=='), ('ne', '!='), ('lt', '<'), ('gt', '>'), ('le', '<='), ('ge', '>=')):
        binary('%s_%s' % (t, op), t, ipush('x %s y ? 1 : 0' % cmp))
    for op, expr in (('abs', 'x.magnitude'), ('neg', '-x'), ('ceil', 'x.rounded(.up)'), ('floor', 'x.rounded(.down)'),
                     ('trunc', 'x.rounded(.towardZero)'), ('nearest', 'x.rounded(.toNearestOrEven)'),
                     ('sqrt', 'x.squareRoot()')):
        unary('%s_%s' % (t, op), ld(t), fpush(t, expr))
    # conversions from integers
    for it, IT in (('i32', 'Int32'), ('i64', 'Int64')):
        U2 = 'UInt32' if it == 'i32' else 'UInt64'
        unary('%s_convert_%s_s' % (t, it), '%s(truncatingIfNeeded: st.u64(0))' % IT, fpush(t, '%s(x)' % F))
        unary('%s_convert_%s_u' % (t, it), '%s(truncatingIfNeeded: st.u64(0))' % U2, fpush(t, '%s(x)' % F))
unary('f32_demote_f64', ld('f64'), fpush('f32', 'Float(x)'))
unary('f64_promote_f32', ld('f32'), fpush('f64', 'Double(x)'))
unary('i32_reinterpret_f32', ld('f32'), ipush('x.bitPattern'))
unary('i64_reinterpret_f64', ld('f64'), ipush('x.bitPattern'))
unary('f32_reinterpret_i32', 'UInt32(truncatingIfNeeded: st.u64(0))', 'SIMD2<UInt64>(UInt64(x), 0)')
unary('f64_reinterpret_i64', 'st.u64(0)', 'SIMD2<UInt64>(x, 0)')
# truncations (table-only: out of range or NaN -> the asm slot traps)
BOUNDS = {  # (name, source type, Swift integer type, accept condition over x)
    'i32_trunc_f32_s': ('f32', 'Int32', 'x >= -2147483648.0 && x < 2147483648.0'),
    'i32_trunc_f32_u': ('f32', 'UInt32', 'x > -1.0 && x < 4294967296.0'),
    'i32_trunc_f64_s': ('f64', 'Int32', 'x > -2147483649.0 && x < 2147483648.0'),
    'i32_trunc_f64_u': ('f64', 'UInt32', 'x > -1.0 && x < 4294967296.0'),
    'i64_trunc_f32_s': ('f32', 'Int64', 'x >= -9223372036854775808.0 && x < 9223372036854775808.0'),
    'i64_trunc_f32_u': ('f32', 'UInt64', 'x > -1.0 && x < 18446744073709551616.0'),
    'i64_trunc_f64_s': ('f64', 'Int64', 'x >= -9223372036854775808.0 && x < 9223372036854775808.0'),
    'i64_trunc_f64_u': ('f64', 'UInt64', 'x > -1.0 && x < 18446744073709551616.0'),
}
for name, (t, IT, ok) in BOUNDS.items():
    U2 = {'Int32': 'UInt32', 'UInt32': 'UInt32', 'Int64': 'UInt64', 'UInt64': 'UInt64'}[IT]
    conv = '%s(bitPattern: %s(x))' % (U2, IT) if IT.startswith('Int') else '%s(x)' % IT
    unary(name, ld(t), ipush(conv), guard=ok)
# constants
fns.append('''@_silgen_name("swift_ipint_f32_const")
@convention(preserve: "x19")
func ipintF32Const(%(a)s) {
  IPIntStack.pushFloatBits(UInt64(pc.u32(1)))
  let next = pc + 5
  become ipintSlot(next)(a, b, mb, bc, c, mc, next, d, e)
}

@_silgen_name("swift_ipint_f64_const")
@convention(preserve: "x19")
func ipintF64Const(%(a)s) {
  IPIntStack.pushFloatBits(pc.u64(1))
  let next = pc + 9
  become ipintSlot(next)(a, b, mb, bc, c, mc, next, d, e)
}
''' % dict(a=ARGS))
compiled += ['f32_const', 'f64_const']
open(OUT, 'w').write(license_header.SWIFT + '// GENERATED by scripts/ipint/gen-float.py: the IPInt float class (see the generator).\n\nimport SwiftIPIntViews\n\n' + '\n'.join(fns))
open(os.path.join(HERE, 'list-float.txt'), 'w').write(''.join('ipint_%s\n' % n for n in compiled))
open(os.path.join(HERE, 'list-float-table.txt'), 'w').write(''.join('ipint_%s\n' % n for n in table))
print('%d compiled out, %d table-only -> %s' % (len(compiled), len(table), OUT))
