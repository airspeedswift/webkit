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

"""check-frame-record.py <handlers.o>: the Swift LLInt functions whose own frame record must BE the JS callee frame's
caller-frame / return-PC pair (entered with sp = the callee frame + 16, so the record must sit at entry sp - 16, the
top of the frame): the native / internal-function call trampolines (phase 16f) and the link slow path (16e, which also
checks it at run time). Darwin's AArch64 frame lowering places the record at the top; this refuses an object where it
does not, i.e. where a function's prologue is not either
    stp x29, x30, [sp, #-0x10]! ; mov x29, sp
or  sub sp, sp, #N ; stp x29, x30, [sp, #(N-16)] ; add x29, sp, #(N-16)
or  stp xA, xB, [sp, #-N]! (or str xA, [sp, #-N]!) ; ... ; stp x29, x30, [sp, #(N-16)] ; add x29, sp, #(N-16)
and refuses one where a listed function is missing."""
import re, subprocess, sys
OD = '/Applications/XcodeMeadowE.app/Contents/Developer/Toolchains/XcodeDefault.xctoolchain/usr/bin/llvm-objdump'
NAMES = ['_swift_llint_entry_llint_native_call_trampoline', '_swift_llint_entry_llint_native_construct_trampoline',
         '_swift_llint_entry_llint_internal_function_call_trampoline',
         '_swift_llint_entry_llint_internal_function_construct_trampoline', '_swift_llint_link_slow']
r = subprocess.run([OD, '-d', '--no-show-raw-insn', '--disassemble-symbols=' + ','.join(NAMES), sys.argv[1]],
                   capture_output=True, text=True)
if r.returncode or not r.stdout:
    sys.exit('objdump failed')
funcs = {}; cur = None
for l in r.stdout.splitlines():
    m = re.match(r'^[0-9a-f]+ <(\S+)>:', l)
    if m: cur = m.group(1); funcs[cur] = []; continue
    m = re.match(r'\s*[0-9a-f]+:\s+(\S+)\s*(.*)', l)
    if m and cur: funcs[cur].append((m.group(1), re.sub(r'\s*//.*|\s*;.*', '', m.group(2)).strip()))
bad = []
for n in NAMES:
    ins = funcs.get(n)
    if not ins:
        bad.append(n + ': missing'); continue
    head = ins[:6]
    ok = False
    if head[0] == ('stp', 'x29, x30, [sp, #-0x10]!') and head[1] == ('mov', 'x29, sp'):
        ok = True
    else:
        m = re.match(r'sp, sp, #0x([0-9a-f]+)$', head[0][1]) if head[0][0] == 'sub' else None
        m2 = (re.match(r'x\d+, x\d+, \[sp, #-0x([0-9a-f]+)\]!$', head[0][1]) if head[0][0] == 'stp' else
              re.match(r'x\d+, \[sp, #-0x([0-9a-f]+)\]!$', head[0][1]) if head[0][0] == 'str' else None)
        size = int((m or m2).group(1), 16) if (m or m2) else None
        if size is not None:
            want = 'x29, x30, [sp, #0x%x]' % (size - 16)
            for k in range(1, len(head) - 1):
                if head[k] == ('stp', want) and head[k + 1] == ('add', 'x29, sp, #0x%x' % (size - 16)):
                    ok = True
    if not ok:
        bad.append(n + ': prologue ' + ' ; '.join(' '.join(x) for x in head[:3]))
print('frame-record check: %d functions, %d refused' % (len(NAMES), len(bad)))
for b in bad: print('  ' + b)
sys.exit(3 if bad else 0)
