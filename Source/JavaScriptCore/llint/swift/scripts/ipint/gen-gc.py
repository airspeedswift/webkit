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

"""U6: generate llint/swift/ipint/IPIntGC.swift, the IPInt's 0xFB GC prefix (FOR_EACH_IPINT_GC_OPCODE, 31 opcodes) in Swift,
from the asm in InPlaceInterpreter64.asm as offlineasm expands it (LLIntAssembly.h).

Unlike 0xFC and 0xFE, every 0xFB sub-opcode (0x00..0x1e) is ported here and swift_ipint_gc_prefix decodes multi-byte
LEB128 sub-opcodes as well as single-byte ones, so ipint_gc_prefix AND all 31 ipint_<name> slots are compiled out in
list-ip25.txt (not table-only). Each compiled-out slot becomes `b _swift_ipint_<name>`, and swift_ipint_gc_prefix
dispatches through swift_ipint_gc_dispatch_table[31] (IPIntTable.c, gen-table.py).

Categories:
  * 5 pure handlers (no C++ call): array_len (JSWebAssemblyArray::m_size at +8, NullAccess on null), extern_convert_any
    (no-op), ref_i31 (31-bit sign-extend to 32-bit | JSValue::NumberTag), i31_get_s and i31_get_u (NullI31Get on null).
  * 26 C-calling handlers (operationCall / operationCallMayThrow): frameless entry (pops scalar operands or reads the
    stack, saveCallSiteIndex if may-throw, reads x19), ordinary *_call piece (x9 saved around the C call; on
    SlowPathExceptionTag enters ipintCallThrow), and frameless *_result piece where sp moves after the call (or direct
    dispatch / ipintBr from *_call where sp is unchanged).

Negative control (-DIPINT_GC_NEG): sub-opcode k (0..30) throws ExceptionType(k) (all < Termination = 36, checked in
scripts/offsets), giving each of the 31 handlers its own trap message."""
import os, re
import sys
sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
import license_header  # noqa: E402

HERE = os.path.dirname(os.path.abspath(__file__))
OUT = os.path.join(HERE, '..', '..', 'ipint', 'IPIntGC.swift')
HDR = os.path.join(os.path.dirname(os.path.abspath(__file__)), '..', '..', '..', 'InPlaceInterpreter.h')

SIG = ('_ a: UInt, _ b: UInt, _ mb: IPIntMemoryBase, _ bc: IPIntBoundsCheckingSize, _ c: UInt, _ mc: UInt, _ pc: IPIntPC,\n'
       '    _ d: UInt, _ e: UInt')
ARGS = 'a, b, mb, bc, c, mc, pc, d, e'

def read_gc_ops():
    text = open(HDR).read().split('#define FOR_EACH_IPINT_GC_OPCODE(m)')[1].split('#define')[0]
    ops = [(int(o, 16), n) for o, n in re.findall(r'm\((0x[0-9a-f]+), (\w+)\)', text)]
    assert [o for o, _ in ops] == list(range(31)), ops
    return ops

def camel(n):
    return ''.join(p.capitalize() for p in n.split('_'))

def neg_block(code):
    return f'''#if IPINT_GC_NEG
  IPIntFrame.setExceptionCode({code})  // negative control (-D IPINT_GC_NEG): distinct ExceptionType per 0xFB opcode
  become ipintCheckDebuggerHookAndThrowTrap({ARGS})
#endif
'''

# Pure opcodes: code -> body after neg_block
def pure_handler(code, name):
    C = camel(name)
    head = f'''@_silgen_name("swift_ipint_{name}")
@convention(preserve: "x19")
@inline(never)
func ipint{C}({SIG}) {{
{neg_block(code)}'''
    if name == 'array_len':
        body = f'''  let st = IPIntStack()
  let arr = st.u64(0)
  if _slowPath(arr == LLINT_JSVALUE_NULL) {{
    unsafe st.drop(1)
    IPIntFrame.setExceptionCode(IPINT_EXC_NULL_ACCESS)
    become ipintCheckDebuggerHookAndThrowTrap({ARGS})
  }}
  let len = unsafe ipintWasmArrayLength(arr)
  st.setInt(0, UInt64(len))
  let next = unsafe pc + Int(IPIntMetadata(mc).u8(0))
  become ipintSlot(next)(a, b, mb, bc, c, mc &+ 1, next, d, e)
}}
'''
    elif name == 'extern_convert_any':
        body = '''  let next = unsafe pc + Int(IPIntMetadata(mc).u8(0))
  become ipintSlot(next)(a, b, mb, bc, c, mc &+ 1, next, d, e)
}
'''
    elif name == 'ref_i31':
        body = '''  let st = IPIntStack()
  let s31 = (Int32(bitPattern: st.u32(0)) &<< 1) >> 1
  let r = UInt64(UInt32(bitPattern: s31)) | LLINT_JSVALUE_NUMBER_TAG
  st.setInt(0, r)
  let next = unsafe pc + Int(IPIntMetadata(mc).u8(0))
  become ipintSlot(next)(a, b, mb, bc, c, mc &+ 1, next, d, e)
}
'''
    elif name in ('i31_get_s', 'i31_get_u'):
        val = 'v' if name == 'i31_get_s' else '(v & 0x7fff_ffff)'
        body = f'''  let st = IPIntStack()
  let v = st.u64(0)
  if _slowPath(v == LLINT_JSVALUE_NULL) {{
    unsafe st.drop(1)
    IPIntFrame.setExceptionCode(IPINT_EXC_NULL_I31_GET)
    become ipintCheckDebuggerHookAndThrowTrap({ARGS})
  }}
  st.setInt(0, {val})
  let next = unsafe pc + Int(IPIntMetadata(mc).u8(0))
  become ipintSlot(next)(a, b, mb, bc, c, mc &+ 1, next, d, e)
}}
'''
    else:
        raise ValueError(name)
    return head + body

# C-calling opcodes specification:
# (extern_fn, throws, entry_prep, extra_params, call_args, post_kind, len_off, mc_adv)
# extra_params: list of (swift_name, swift_type) passed after instance
# post_kind:
#   ('none',)                             -> sp untouched after call; advance right in _call
#   ('br', branch_on_nonzero)             -> RefTestCastMetadata (6B) + BranchMetadata (13B)
#   ('push',)                             -> IPIntStack.pushInt(UInt64(result))
#   ('set0',)                             -> IPIntStack().setInt(0, UInt64(result))
#   ('drop', n)                           -> unsafe IPIntStack().drop(n)
#   ('drop_u16_push', off)                -> unsafe drop(count: Int(md.u16(off))), pushInt(result)
#   ('drop_u32_push', off)                -> unsafe drop(count: Int(UInt(md.u32(off)))), pushInt(result)
SPECS = {
    'struct_new': (
        'struct_new', True,
        '  let sp = IPIntRegs.sp()\n',
        [('sp', 'UInt')],
        ['md.u32(0)', 'ipintCPointer(sp)'],
        ('drop_u16_push', 4), 6, 7),
    'struct_new_default': (
        'struct_new_default', True,
        '',
        [],
        ['md.u32(0)'],
        ('push',), 4, 5),
    'struct_get': (
        'struct_get', True,
        '  let obj = UInt(IPIntStack().u64(0))\n  let sp = IPIntRegs.sp()\n',
        [('obj', 'UInt'), ('sp', 'UInt')],
        ['UInt64(obj)', 'md.u32(0)', 'ipintCPointer(sp)'],
        ('none',), 4, 5),
    'struct_get_s': (
        'struct_get_s', True,
        '  let obj = UInt(IPIntStack().u64(0))\n  let sp = IPIntRegs.sp()\n',
        [('obj', 'UInt'), ('sp', 'UInt')],
        ['UInt64(obj)', 'md.u32(0)', 'ipintCPointer(sp)'],
        ('none',), 4, 5),
    'struct_get_u': (
        'struct_get', True,
        '  let obj = UInt(IPIntStack().u64(0))\n  let sp = IPIntRegs.sp()\n',
        [('obj', 'UInt'), ('sp', 'UInt')],
        ['UInt64(obj)', 'md.u32(0)', 'ipintCPointer(sp)'],
        ('none',), 4, 5),
    'struct_set': (
        'struct_set', True,
        '  let obj = UInt(IPIntStack().u64(1))\n  let sp = IPIntRegs.sp()\n',
        [('obj', 'UInt'), ('sp', 'UInt')],
        ['UInt64(obj)', 'md.u32(0)', 'ipintCPointer(sp)'],
        ('drop', 2), 4, 5),
    'array_new': (
        'array_new', True,
        '  let st = IPIntStack()\n  let size = UInt(st.u32(0))\n  unsafe st.drop(1)\n  let sp = IPIntRegs.sp()\n',
        [('size', 'UInt'), ('sp', 'UInt')],
        ['md.u32(0)', 'UInt32(truncatingIfNeeded: size)', 'ipintCPointer(sp)'],
        ('set0',), 4, 5),
    'array_new_default': (
        'array_new_default', True,
        '  let st = IPIntStack()\n  let size = UInt(st.u32(0))\n  unsafe st.drop(1)\n',
        [('size', 'UInt')],
        ['md.u32(0)', 'UInt32(truncatingIfNeeded: size)'],
        ('push',), 4, 5),
    'array_new_fixed': (
        'array_new_fixed', True,
        '  let sp = IPIntRegs.sp()\n',
        [('sp', 'UInt')],
        ['md.u32(0)', 'md.u32(4)', 'ipintCPointer(sp)'],
        ('drop_u32_push', 4), 8, 9),
    'array_new_data': (
        'array_new_data', True,
        '  let st = IPIntStack()\n  let size = UInt(st.u32(0))\n  let offset = UInt(st.u32(1))\n  unsafe st.drop(2)\n',
        [('offset', 'UInt'), ('size', 'UInt')],
        ['ipintCPointer(mc)', 'UInt32(truncatingIfNeeded: offset)', 'UInt32(truncatingIfNeeded: size)'],
        ('push',), 8, 9),
    'array_new_elem': (
        'array_new_elem', True,
        '  let st = IPIntStack()\n  let size = UInt(st.u32(0))\n  let offset = UInt(st.u32(1))\n  unsafe st.drop(2)\n',
        [('offset', 'UInt'), ('size', 'UInt')],
        ['ipintCPointer(mc)', 'UInt32(truncatingIfNeeded: offset)', 'UInt32(truncatingIfNeeded: size)'],
        ('push',), 8, 9),
    'array_get': (
        'array_get', True,
        '  let sp = IPIntRegs.sp()\n',
        [('sp', 'UInt')],
        ['md.u32(0)', 'ipintCPointer(sp)'],
        ('drop', 1), 4, 5),
    'array_get_s': (
        'array_get_s', True,
        '  let sp = IPIntRegs.sp()\n',
        [('sp', 'UInt')],
        ['md.u32(0)', 'ipintCPointer(sp)'],
        ('drop', 1), 4, 5),
    'array_get_u': (
        'array_get', True,
        '  let sp = IPIntRegs.sp()\n',
        [('sp', 'UInt')],
        ['md.u32(0)', 'ipintCPointer(sp)'],
        ('drop', 1), 4, 5),
    'array_set': (
        'array_set', True,
        '  let sp = IPIntRegs.sp()\n',
        [('sp', 'UInt')],
        ['md.u32(0)', 'ipintCPointer(sp)'],
        ('drop', 3), 4, 5),
    'array_fill': (
        'array_fill', True,
        '  let sp = IPIntRegs.sp()\n',
        [('sp', 'UInt')],
        ['ipintCPointer(sp)'],
        ('drop', 4), 0, 1),
    'array_copy': (
        'array_copy', True,
        '  let sp = IPIntRegs.sp()\n',
        [('sp', 'UInt')],
        ['ipintCPointer(sp)'],
        ('drop', 5), 0, 1),
    'array_init_data': (
        'array_init_data', True,
        '  let sp = IPIntRegs.sp()\n',
        [('sp', 'UInt')],
        ['md.u32(0)', 'ipintCPointer(sp)'],
        ('drop', 4), 4, 5),
    'array_init_elem': (
        'array_init_elem', True,
        '  let sp = IPIntRegs.sp()\n',
        [('sp', 'UInt')],
        ['md.u32(0)', 'ipintCPointer(sp)'],
        ('drop', 4), 4, 5),
    'ref_test': (
        'ref_test', False,
        '  let v = UInt(IPIntStack().u64(0))\n',
        [('v', 'UInt')],
        ['md.i32(0)', 'false', 'UInt64(v)'],
        ('set0',), 4, 6),
    'ref_test_nullable': (
        'ref_test', False,
        '  let v = UInt(IPIntStack().u64(0))\n',
        [('v', 'UInt')],
        ['md.i32(0)', 'true', 'UInt64(v)'],
        ('set0',), 4, 6),
    'ref_cast': (
        'ref_cast', True,
        '  let st = IPIntStack()\n  let v = UInt(st.u64(0))\n  unsafe st.drop(1)\n',
        [('v', 'UInt')],
        ['md.i32(0)', 'false', 'UInt64(v)'],
        ('push',), 4, 6),
    'ref_cast_nullable': (
        'ref_cast', True,
        '  let st = IPIntStack()\n  let v = UInt(st.u64(0))\n  unsafe st.drop(1)\n',
        [('v', 'UInt')],
        ['md.i32(0)', 'true', 'UInt64(v)'],
        ('push',), 4, 6),
    'br_on_cast': (
        'ref_test', False,
        '  let v = UInt(IPIntStack().u64(0))\n',
        [('v', 'UInt')],
        ['md.i32(0)', 'md.u8(5) != 0', 'UInt64(v)'],
        ('br', True), 18, 19),
    'br_on_cast_fail': (
        'ref_test', False,
        '  let v = UInt(IPIntStack().u64(0))\n',
        [('v', 'UInt')],
        ['md.i32(0)', 'md.u8(5) != 0', 'UInt64(v)'],
        ('br', False), 18, 19),
    'any_convert_extern': (
        'any_convert_extern', False,
        '  let v = UInt(IPIntStack().u64(0))\n',
        [('v', 'UInt')],
        ['UInt64(v)'],
        ('set0',), 0, 1),
}

C_DECLS = [
    'SwiftIPIntPair ipint_extern_struct_new(SwiftIPIntPtr instance, uint32_t type, SwiftIPIntPtr sp);',
    'SwiftIPIntPair ipint_extern_struct_new_default(SwiftIPIntPtr instance, uint32_t type);',
    'SwiftIPIntPair ipint_extern_struct_get(SwiftIPIntPtr instance, uint64_t object, uint32_t field, SwiftIPIntPtr result);',
    'SwiftIPIntPair ipint_extern_struct_get_s(SwiftIPIntPtr instance, uint64_t object, uint32_t field, SwiftIPIntPtr result);',
    'SwiftIPIntPair ipint_extern_struct_set(SwiftIPIntPtr instance, uint64_t object, uint32_t field, SwiftIPIntPtr sp);',
    'SwiftIPIntPair ipint_extern_array_new(SwiftIPIntPtr instance, uint32_t type, uint32_t size, SwiftIPIntPtr defaultValue);',
    'SwiftIPIntPair ipint_extern_array_new_default(SwiftIPIntPtr instance, uint32_t type, uint32_t size);',
    'SwiftIPIntPair ipint_extern_array_new_fixed(SwiftIPIntPtr instance, uint32_t type, uint32_t size, SwiftIPIntPtr args);',
    'SwiftIPIntPair ipint_extern_array_new_data(SwiftIPIntPtr instance, SwiftIPIntPtr md, uint32_t offset, uint32_t size);',
    'SwiftIPIntPair ipint_extern_array_new_elem(SwiftIPIntPtr instance, SwiftIPIntPtr md, uint32_t offset, uint32_t size);',
    'SwiftIPIntPair ipint_extern_array_get(SwiftIPIntPtr instance, uint32_t type, SwiftIPIntPtr sp);',
    'SwiftIPIntPair ipint_extern_array_get_s(SwiftIPIntPtr instance, uint32_t type, SwiftIPIntPtr sp);',
    'SwiftIPIntPair ipint_extern_array_set(SwiftIPIntPtr instance, uint32_t type, SwiftIPIntPtr sp);',
    'SwiftIPIntPair ipint_extern_array_fill(SwiftIPIntPtr instance, SwiftIPIntPtr sp);',
    'SwiftIPIntPair ipint_extern_array_copy(SwiftIPIntPtr instance, SwiftIPIntPtr sp);',
    'SwiftIPIntPair ipint_extern_array_init_data(SwiftIPIntPtr instance, uint32_t dataIndex, SwiftIPIntPtr sp);',
    'SwiftIPIntPair ipint_extern_array_init_elem(SwiftIPIntPtr instance, uint32_t elemIndex, SwiftIPIntPtr sp);',
    'SwiftIPIntPair ipint_extern_any_convert_extern(SwiftIPIntPtr instance, uint64_t value);',
    'SwiftIPIntPair ipint_extern_ref_test(SwiftIPIntPtr instance, int32_t heapType, _Bool allowNull, uint64_t value);',
    'SwiftIPIntPair ipint_extern_ref_cast(SwiftIPIntPtr instance, int32_t heapType, _Bool allowNull, uint64_t value);',
]

def call_handler(code, name):
    ext, throws, prep, extra, cargs, post, lenoff, adv = SPECS[name]
    C = camel(name)
    pass_extra = ''.join(f', {n}' for n, _ in extra)
    sig_extra = ''.join(f', _ {n}: {t}' for n, t in extra)
    save_cs = '  ipintSaveCallSiteIndex(pc)\n' if throws else ''
    entry = f'''@_silgen_name("swift_ipint_{name}")
@convention(preserve: "x19")
@inline(never)
func ipint{C}({SIG}) {{
{neg_block(code)}{prep}{save_cs}  become ipintGc{C}Call({ARGS}, IPIntRegs.instance(){pass_extra})
}}
'''
    uses_md = any('md.' in a for a in cargs) or post[0] in ('none', 'br')
    md_line = '  let md = unsafe IPIntMetadata(mc)\n' if uses_md else ''
    full_cargs = ', '.join(['ipintCPointer(instance)'] + cargs)
    throw_check = (f'''  if _slowPath(r.second == 1) {{
    become ipintCallThrow({ARGS}, r.first)
  }}
''' if throws else '')

    kind = post[0]
    if kind == 'none':
        tail = f'''  let next = pc + Int(md.u8({lenoff}))
  become ipintSlot(next)(a, b, mb, bc, c, mc &+ {adv}, next, d, e)'''
        resp = ''
    elif kind == 'br':
        cond = '!= 0' if post[1] else '== 0'
        tail = f'''  if UInt32(truncatingIfNeeded: r.first) {cond} {{
    become ipintBr(a, b, mb, bc, c, mc &+ UInt(bitPattern: IPINT_REF_TEST_CAST_METADATA_SIZE), pc, d, e)
  }}
  let next = pc + Int(md.u8({lenoff}))
  become ipintSlot(next)(a, b, mb, bc, c, mc &+ {adv}, next, d, e)'''
        resp = ''
    else:
        needs_res = kind in ('push', 'set0', 'drop_u16_push', 'drop_u32_push')
        res_pass = ', r.first' if needs_res else ''
        res_sig = ', _ result: UInt' if needs_res else ''
        tail = f'  become ipintGc{C}Result({ARGS}{res_pass})'
        if kind == 'push':
            st_op = '  IPIntStack.pushInt(UInt64(result))\n'
        elif kind == 'set0':
            st_op = '  IPIntStack().setInt(0, UInt64(result))\n'
        elif kind == 'drop':
            st_op = f'  unsafe IPIntStack().drop({post[1]})\n'
        elif kind == 'drop_u16_push':
            st_op = f'  unsafe IPIntStack().drop(count: Int(md.u16({post[1]})))\n  IPIntStack.pushInt(UInt64(result))\n'
        elif kind == 'drop_u32_push':
            st_op = f'  unsafe IPIntStack().drop(count: Int(UInt(md.u32({post[1]}))))\n  IPIntStack.pushInt(UInt64(result))\n'
        else:
            raise ValueError(kind)
        resp = f'''
@_silgen_name("swift_ipint_gc_{name}_result")
@convention(preserve: "x19")
@inline(never)
func ipintGc{C}Result({SIG}{res_sig}) {{
  let md = unsafe IPIntMetadata(mc)
{st_op}  let next = pc + Int(md.u8({lenoff}))
  become ipintSlot(next)(a, b, mb, bc, c, mc &+ {adv}, next, d, e)
}}
'''
    unused = '  _ = r\n' if (not throws and kind == 'drop') else ''
    callp = f'''@_silgen_name("swift_ipint_gc_{name}_call")
@convention(preserve: "x19")
@inline(never)
func ipintGc{C}Call({SIG}, _ instance: UInt{sig_extra}) {{
  let saved = IPIntRegs.readCallee()
{md_line}  let r = ipint_extern_{ext}({full_cargs})
  unsafe IPIntRegs.writeCallee(saved)
{unused}{throw_check}{tail}
}}
'''
    return entry + '\n' + callp + resp

def main():
    ops = read_gc_ops()
    pure_names = {'array_len', 'extern_convert_any', 'ref_i31', 'i31_get_s', 'i31_get_u'}
    assert set(n for _, n in ops) == pure_names | set(SPECS.keys())
    out = [
        '// GENERATED by scripts/ipint/gen-gc.py: the IPInt 0xFB GC prefix in Swift (all 31 opcodes; see the generator).',
        '',
        f'''// 0xFB prefix: single-byte sub-opcode < 31 on the fast path, multi-byte LEB128 slow path, trap if >= 31.
@_silgen_name("swift_ipint_gc_prefix")
@convention(preserve: "x19")
func ipintGcPrefix({SIG}) {{
  let b0 = pc.u8(1)
  let op: Int
  if _fastPath(b0 < 31) {{
    op = Int(b0)
  }} else {{
    if b0 < 0x80 {{ IPIntRegs.trap() }}
    let full = (pc + 1).lebU32().0
    if full >= 31 {{ IPIntRegs.trap() }}
    op = Int(full)
  }}
  let h = ipintGCSlot(op)
  become h({ARGS})
}}
''']
    for code, name in ops:
        if name in pure_names:
            out.append(pure_handler(code, name))
        else:
            out.append(call_handler(code, name))
    open(OUT, 'w').write(license_header.SWIFT + '\n'.join(out))
    open(os.path.join(HERE, 'gc-decls.h'), 'w').write('\n'.join(C_DECLS) + '\n')
    open(os.path.join(HERE, 'list-gc.txt'), 'w').write('\n'.join(n for _, n in ops) + '\n')
    print('%d pure, %d C calls (%d total) -> %s' % (len(pure_names), len(SPECS), len(ops), OUT))

if __name__ == '__main__':
    main()
