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

"""check-fpcsr.py <handlers.o>: no Swift LLInt function may use the AArch64 FP callee-saved registers d8..d15 (any
view: b/h/s/d/q/v 8..15). Why: the handlers are preserve_none, under which LLVM treats d8..d15 as caller-saved, and
they are entered from JIT code and from the C++ (the prologues, the call trampolines) that rely on d8..d15 surviving a
JS call, as they do in the asm interpreter, which never names them. Today no function uses them; this makes that a
checked invariant rather than an accident of register allocation. Prints the count of offending instructions per
function and exits 3 on any. Aborts on an empty disassembly."""
import re, subprocess, sys
OD = '/Applications/XcodeMeadowE.app/Contents/Developer/Toolchains/XcodeDefault.xctoolchain/usr/bin/llvm-objdump'
r = subprocess.run([OD, '-d', '--no-show-raw-insn', sys.argv[1]], capture_output=True, text=True)
if r.returncode or not r.stdout:
    sys.exit('objdump failed')
reg = re.compile(r'^[bhsdqv](8|9|1[0-5])(\.[0-9a-z]+)?$')
# Phase 16l: the functions that save / restore d8..d15 on purpose (Builtin.storeD8ToD15 / loadD8ToD15, register 93
# ask 1), where only a move between d8..d15 and a GPR is allowed.
CSR_COPIERS = {'_swift_llint_entry_op_catch', '_swift_llint_entry_op_catch_wide16', '_swift_llint_entry_op_catch_wide32',
               '_swift_llint_entry_llint_throw_from_slow_path_trampoline',
               '_swift_llint_entry_llint_handle_uncaught_exception'}
copies = 0
bad = {}; insns = 0; cur = None
for l in r.stdout.splitlines():
    m = re.match(r'^[0-9a-f]+ <(\S+)>:', l)
    if m: cur = m.group(1); continue
    m = re.match(r'\s*[0-9a-f]+:\s+(\S+)\s*(.*)', l)
    if not m or cur is None: continue
    insns += 1
    ops = re.sub(r'//.*|;.*|<[^>]*>', '', m.group(2))
    toks = [t for t in re.split(r'[\s,\[\]{}!]+', ops) if t]
    if any(reg.match(t) for t in toks):
        if cur in CSR_COPIERS and m.group(1) == 'fmov' and len(toks) == 2:
            copies += 1
            continue
        bad[cur] = bad.get(cur, 0) + 1
if insns < 1000:
    sys.exit('refusing: only %d instructions disassembled' % insns)
print('d8-d15 check: %d instructions, %d functions use d8..d15 (%d deliberate fmov copies in the save / restore functions)' % (insns, len(bad), copies))
for k, v in sorted(bad.items(), key=lambda kv: -kv[1])[:20]:
    print('  %4d %s' % (v, k))
sys.exit(3 if bad else 0)
