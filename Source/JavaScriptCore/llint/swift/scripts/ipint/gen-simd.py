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

"""U6: generate llint/swift/ipint/IPIntSimd.swift, all 256 active 0xFD SIMD + Relaxed SIMD opcodes in Swift.

Layout of the 276 0xFD slots (0x00..0x113):
  * 234 non-memory SIMD opcodes (214 standard + 20 relaxed): pure register/immediate Swift handlers, their asm slots
    compiled out in list-ip26.txt (b _swift_ipint_<name>).
  * 22 SIMD memory opcodes (*_mem): every case in Swift, a fast and a slow handler each in __TEXT,__swift_ipint
    (simd_mem_lanes.render_mem; the same scheme as gen-mem.py's scalar loads and stores), their asm slots compiled out
    and their out-of-line slow paths too (=region, list-simd-compiled-out.txt).
  * 20 reserved slots: trap via swift_ipint_simd_trap.
  * ipint_simd_prefix is table-only (list-simd-table.txt): the asm 0xFD slot stays.
The fast handlers come in slot order, the slow handlers after all of them, so the hot code is contiguous.
"""
import os, subprocess, sys
sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
import license_header  # noqa: E402
HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
from simd_defs import PREAMBLE
from simd_mem_lanes import render_mem, render_const_lane_splat
from simd_alu import render_cmp_bitwise_int
from simd_fp_conv import render_fp_conv_ext

NM = 'nm'
# A JavaScriptCore built with the asm IPInt's SIMD handlers, whose symbols give the handler order.
ARM = os.environ.get('IPINT_SIMD_REFERENCE_BINARY') or sys.exit('set IPINT_SIMD_REFERENCE_BINARY to a JavaScriptCore binary built with the asm IPInt')
OUT = os.path.join(HERE, '..', '..', 'ipint', 'IPIntSimd.swift')

def camel(n):
    return ''.join(p.capitalize() for p in n.split('_'))

def discover_slots(binary):
    out = subprocess.run([NM, binary], capture_output=True, text=True, check=True).stdout
    sym = {}
    for l in out.splitlines():
        p = l.split()
        if len(p) == 3 and p[2].startswith('_ipint_') and not p[2].endswith('_validate'):
            sym[p[2][len('_ipint_'):]] = int(p[0], 16)
    base = sym['simd_v128_load_mem']
    slots = {}
    for name, addr in sym.items():
        d = addr - base
        if 0 <= d < 276 * 128 and d % 128 == 0:
            # prefer simd_* / reserved_* over any alias
            if d // 128 not in slots or name.startswith(('simd_', 'reserved_')):
                slots[d // 128] = name
    assert set(slots.keys()) == set(range(276)), f'missing slots: {set(range(276)) - set(slots.keys())}'
    return [slots[k] for k in range(276)]

def main():
    slots = discover_slots(ARM)
    out = [PREAMBLE]
    compiled_out = []
    mem_ops = []
    reserved = []
    unhandled = []
    slow_handlers = []

    for code, name in enumerate(slots):
        if name.startswith('reserved_'):
            reserved.append((code, name))
            continue
        t4fn = 'ipintAfterSimdOp1' if code < 0x80 else 'ipintAfterSimdOp2'
        C = camel(name)
        fn = (render_mem(name, C, t4fn)
              or render_const_lane_splat(name, C, t4fn)
              or render_cmp_bitwise_int(name, C, t4fn)
              or render_fp_conv_ext(name, C, t4fn))
        if fn is None:
            unhandled.append((hex(code), name))
            continue
        if name.endswith('_mem'):
            fast, slow = fn
            out.append(fast)
            slow_handlers.append(slow)
            mem_ops.append(name)
        else:
            out.append(fn)
            compiled_out.append(name)

    assert not unhandled, f'Unhandled SIMD opcodes: {unhandled}'
    assert len(compiled_out) == 234 and len(mem_ops) == 22 and len(reserved) == 20
    out += slow_handlers
    open(OUT, 'w').write(license_header.SWIFT + '\n'.join(out))
    open(os.path.join(HERE, 'list-simd-slots.txt'), 'w').write('\n'.join(slots) + '\n')
    open(os.path.join(HERE, 'list-simd-compiled-out.txt'), 'w').write(
        ''.join('ipint_%s\n' % n for n in compiled_out + mem_ops)
        + ''.join('%s_slow_path =region\n' % n[:-len('_mem')] for n in mem_ops))
    open(os.path.join(HERE, 'list-simd-table.txt'), 'w').write('ipint_simd_prefix\n')
    print(f'{len(compiled_out)} compiled-out + {len(mem_ops)} mem + {len(reserved)} reserved = {len(slots)} slots -> {OUT}')

if __name__ == '__main__':
    main()
