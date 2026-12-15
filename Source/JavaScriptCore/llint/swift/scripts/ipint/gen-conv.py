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

"""U6: generate llint/swift/ipint/IPIntConv.swift, the IPInt's 0xFC prefix (FOR_EACH_IPINT_CONVERSION_OPCODE, 18 opcodes) in
Swift, from the asm in InPlaceInterpreter64.asm as offlineasm expands it (LLIntAssembly.h).

The prefix handler is table-only: the main Swift table's 0xFC entry is swift_ipint_conversion_prefix, and the asm
slot stays, as the fallback for what the Swift one does not decode (a sub-opcode at or above 18, which includes the
multi-byte LEB128 encodings the asm's slow path decodes). The sub-opcodes dispatch through
swift_ipint_conversion_table (IPIntTable.c, gen-table.py), whose entry 18 is that asm slot.

Two kinds of handler:
  (The sub-opcode handlers are swift_ipint_conv_<name>: _swift_ipint_<name> is taken by the asm sub-table's base
  alias, the "=export" of _ipint_i32_trunc_sat_f32_s.)
  * the eight saturating truncations, pure, with the asm's thresholds and results per path (the values pushed on the
    clamped paths differ in their upper bits from the in-range one, as the asm's do);
  * ten C calls (operationCall / operationCallMayThrow), each a frameless entry (pushes the metadata bytes the C++
    reads from the value stack, saveCallSiteIndex for a may-throw one, reads the instance), an ordinary call piece
    (x9 saved around the call with the fork's Builtin.readX9 / writeX9; an exception goes to ipintCallThrow, the asm
    tail with the asm's 32 pushed bytes), and a frameless result piece (pops, pushes the result, advances PC / MC).
    Metadata layouts are checked by scripts/offsets."""
import os
import sys
sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
import license_header  # noqa: E402
HERE = os.path.dirname(os.path.abspath(__file__))
OUT = os.path.join(HERE, '..', '..', 'ipint', 'IPIntConv.swift')

SIG = ('_ a: UInt, _ b: UInt, _ mb: IPIntMemoryBase, _ bc: IPIntBoundsCheckingSize, _ c: UInt, _ mc: UInt, _ pc: IPIntPC,\n'
       '    _ d: UInt, _ e: UInt')
ARGS = 'a, b, mb, bc, c, mc, pc, d, e'

def camel(n):
    return ''.join(p.capitalize() for p in n.split('_'))

# The truncations: (name, source float type, result type, signed, lowBound bits, lowCond, highBound bits,
# in-range conversion, clamped low value, clamped high value), each a 64-bit pattern as the asm pushes it.
# lowCond 'lt' (b.lt: below, or NaN) for the signed ones whose low bound is exactly representable as the minimum,
# 'le' (b.le: at or below, or NaN) otherwise. On the signed paths NaN gives 0 and the low bound the minimum; on the
# unsigned ones both give 0.
TRUNC = [
    ('i32_trunc_sat_f32_s', 'Float', 32, True, 0xcf000000, 'lt', 0x4f000000, 0xffffffff80000000, 0x7fffffff),
    ('i32_trunc_sat_f32_u', 'Float', 32, False, 0xbf800000, 'le', 0x4f800000, 0, 0xffffffff),
    ('i32_trunc_sat_f64_s', 'Double', 32, True, 0xc1e0000000200000, 'le', 0x41e0000000000000, 0xffffffff80000000, 0x7fffffff),
    ('i32_trunc_sat_f64_u', 'Double', 32, False, 0xbff0000000000000, 'le', 0x41f0000000000000, 0, 0xffffffff),
    ('i64_trunc_sat_f32_s', 'Float', 64, True, 0xdf000000, 'lt', 0x5f000000, 0x8000000000000000, 0x7fffffffffffffff),
    ('i64_trunc_sat_f32_u', 'Float', 64, False, 0xbf800000, 'le', 0x5f800000, 0, 0xffffffffffffffff),
    ('i64_trunc_sat_f64_s', 'Double', 64, True, 0xc3e0000000000000, 'lt', 0x43e0000000000000, 0x8000000000000000, 0x7fffffffffffffff),
    ('i64_trunc_sat_f64_u', 'Double', 64, False, 0xbff0000000000000, 'le', 0x43f0000000000000, 0, 0xffffffffffffffff),
]

# The C calls: (name, pre-pushed metadata u8 fields in push order, C arguments after the instance, may throw,
# value-stack bytes popped after the call (pre-pushed slots included), pushes the result, instruction-length
# offset, MC advance). Arguments: ('u8', off) / ('u32', off) a metadata field, 'sp' the value stack after the
# pre-pushes, 'mc' the metadata pointer.
CALLS = [
    ('memory_init', [], [('u32', 1), 'sp', ('u8', 0)], True, 48, False, 5, 6),
    ('data_drop', [], [('u32', 0)], False, 0, False, 4, 5),
    ('memory_copy', [0, 1], ['sp'], True, 80, False, 2, 3),
    ('memory_fill', [0], ['sp'], True, 64, False, 1, 2),
    ('table_init', [], ['sp', 'mc'], True, 48, False, 8, 9),
    ('elem_drop', [], [('u32', 0)], False, 0, False, 4, 5),
    ('table_copy', [], ['sp', 'mc'], True, 48, False, 8, 9),
    ('table_grow', [], ['sp', 'mc'], False, 32, True, 4, 5),
    ('table_size', [], [('u32', 0)], False, 0, True, 4, 5),
    ('table_fill', [], ['sp', 'mc'], True, 48, False, 4, 5),
]
CTYPE = {'u8': ('uint8_t', 'UInt8'), 'u32': ('uint32_t', 'UInt32')}

def lit(v, t):
    return '%s(bitPattern: 0x%x)' % (t, v)

def trunc(name, ft, bits, signed, lo, locond, hi, vlo, vhi):
    bt = 'UInt32' if ft == 'Float' else 'UInt64'
    fpre = 'F32' if ft == 'Float' else 'F64'
    ipre = ('I%d' if signed else 'U%d') % bits
    nan = '0' if signed else '0'
    low = ('x < lo' if locond == 'lt' else 'x <= lo')
    return f'''@_silgen_name("swift_ipint_conv_{name}")
@convention(preserve: "x19")
func ipint{camel(name)}({SIG}) {{
  let st = IPIntStack()
  let x = {ft}(bitPattern: {bt}(truncatingIfNeeded: st.u64(0)))
  let lo = {ft}(bitPattern: 0x{lo:x})
  let hi = {ft}(bitPattern: 0x{hi:x})
  let r: UInt64
  if !({low} || x.isNaN) && x < hi {{
    r = UInt64(truncatingIfNeeded: ipintTrunc{fpre}To{ipre}(x)){'' if bits == 64 else ' & 0xffff_ffff'}
  }} else if x.isNaN {{
    r = {nan}
  }} else if x < hi {{
    r = 0x{vlo:x}
  }} else {{
    r = 0x{vhi:x}
  }}
#if IPINT_CONV_NEG
  st.setInt(0, r ^ 1)  // negative control (-D IPINT_CONV_NEG)
#else
  st.setInt(0, r)
#endif
  let md = unsafe IPIntMetadata(mc)
  let next = pc + Int(md.u8(0))
  become ipintSlot(next)(a, b, mb, bc, c, mc &+ 1, next, d, e)
}}
'''

def call(name, prepush, cargs, throws, popbytes, result, lenoff, adv):
    C = camel(name)
    # entry: pre-pushes, saveCallSiteIndex, the instance, then the call piece with (instance, sp)
    pre_md = '  let md = unsafe IPIntMetadata(mc)\n' if prepush else ''
    pre = ''.join(f'  IPIntStack.pushInt(UInt64(md.u8({o})))\n' for o in prepush)
    entry = f'''@_silgen_name("swift_ipint_conv_{name}")
@convention(preserve: "x19")
@inline(never)
func ipint{C}({SIG}) {{
{pre_md}{pre}{'  ipintSaveCallSiteIndex(pc)' + chr(10) if throws else ''}  become ipint{C}Call({ARGS}, IPIntRegs.instance(), IPIntRegs.sp())
}}
'''
    uses_md = any(isinstance(x, tuple) for x in cargs)
    call_md = '  let md = unsafe IPIntMetadata(mc)\n' if uses_md else ''
    args = []
    for x in cargs:
        if x == 'sp':
            args.append('ipintCPointer(sp)')
        elif x == 'mc':
            args.append('ipintCPointer(mc)')
        else:
            args.append('md.%s(%d)' % x)
    callargs = ', '.join(['ipintCPointer(instance)'] + args)
    throwpart = (f'''  if _slowPath(r.second == 1) {{
    become ipintCallThrow({ARGS}, r.first)
  }}
''' if throws else '')
    resultarg = 'r.first' if result else '0'
    unused_r = '  _ = r\n' if (not throws and not result) else ''
    callp = f'''@_silgen_name("swift_ipint_conv_{name}_call")
@convention(preserve: "x19")
@inline(never)
func ipint{C}Call({SIG}, _ instance: UInt, _ sp: UInt) {{
  let saved = IPIntRegs.saveCallee()
{call_md}#if IPINT_CONV_NEG2
  // negative control (-D IPINT_CONV_NEG2): the operation not performed
  let r = SwiftIPIntPair(first: 0, second: 0)
  _ = instance; _ = sp{'; _ = md' if uses_md else ''}
#else
  let r = ipint_extern_{name}({callargs})
#endif
  saved.restore()
{unused_r}{throwpart}  become ipint{C}Result({ARGS}, {resultarg})
}}
'''
    push = ''
    if result:
        push = f'''#if IPINT_CONV_NEG
  IPIntStack.pushInt(UInt64(result) ^ 1)  // negative control (-D IPINT_CONV_NEG)
#else
  IPIntStack.pushInt(UInt64(result))
#endif
'''
    drop = f'  IPIntStack().drop({popbytes // 16})\n' if popbytes else ''
    resp = f'''@_silgen_name("swift_ipint_conv_{name}_result")
@convention(preserve: "x19")
@inline(never)
func ipint{C}Result({SIG}, _ result: UInt) {{
{drop}{push}  let md = unsafe IPIntMetadata(mc)
  let next = pc + Int(md.u8({lenoff}))
  become ipintSlot(next)(a, b, mb, bc, c, mc &+ {adv}, next, d, e)
}}
'''
    return entry + '\n' + callp + '\n' + resp

def main():
    out = ['// GENERATED by scripts/ipint/gen-conv.py: the IPInt 0xFC prefix in Swift (see the generator).', '', 'import SwiftIPIntViews', '',
           '''// The prefix: sub-opcode pc.u8(1) (one LEB128 byte below 18) through swift_ipint_conversion_table; anything else to
// entry 18, the asm prefix slot, which decodes it as before.
@_silgen_name("swift_ipint_conversion_prefix")
@convention(preserve: "x19")
func ipintConversionPrefix(%s) {
  let op = Int(pc.u8(1))
  let i = op < 18 ? op : 18
  let h = ipintConvSlot(i)
  become h(%s)
}
''' % (SIG, ARGS)]
    for t in TRUNC:
        out.append(trunc(*t))
    for c in CALLS:
        out.append(call(*c))
    open(OUT, 'w').write(license_header.SWIFT + '\n'.join(out))
    # the C declarations the bridge header carries
    decls = []
    for name, prepush, cargs, *_ in CALLS:
        ps = ['SwiftIPIntPtr instance']
        for k, x in enumerate(cargs):
            if x in ('sp', 'mc'):
                ps.append('SwiftIPIntPtr %s' % x)
            else:
                ps.append('%s a%d' % (CTYPE[x[0]][0], k))
        decls.append('SwiftIPIntPair ipint_extern_%s(%s);' % (name, ', '.join(ps)))
    open(os.path.join(HERE, 'conv-decls.h'), 'w').write('\n'.join(decls) + '\n')
    print('%d truncations, %d C calls -> %s' % (len(TRUNC), len(CALLS), OUT))

if __name__ == '__main__':
    main()
