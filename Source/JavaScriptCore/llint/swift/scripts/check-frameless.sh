#!/bin/bash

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

# check-frameless.sh <handlers.o>: the Swift functions that write sp (or fp / lr) must be frameless and call-free and
# must not touch x19..x24 (except the explicit Builtin.storeX19ToX24 / loadX19ToX24 copies in the catch/throw/unwind
# entry points). Refuses an object where any of them spills, sets up a frame, calls, or names x19..x24.
set -euo pipefail
O=$1
python3 - "$O" <<'PY'
import re, subprocess, sys
O = sys.argv[1]
TC = '/Applications/XcodeMeadowE.app/Contents/Developer/Toolchains/XcodeDefault.xctoolchain/usr/bin'
nm = subprocess.run([f'{TC}/nm', O], capture_output=True, text=True, check=True).stdout
pat = re.compile(r'^_swift_llint_(ret_tail|enter_jit_at_loop|retentry_|entry_llint_function_for_(call|construct)_(prologue|arity_check)|entry_llint_program_prologue|prologue_(save|finish|enter_jit|throw)|arity_(fixup|move)|link_throw|entry_llint_(virtual_(call|construct)|polymorphic_(normal|closure)_call)_trampoline|host_throw|entry_(checkpoint_osr_exit|checkpoint_osr_exit_from_inlined_call|array_sort_comparator_return|llint_throw_during_call)_trampoline|entry_llint_get_host_call_return_value|call_tail_(linkinfo_|ic_)?op_[a-z_0-9]+|varargs_(frame|callee|fast)_op_[a-z_0-9]+|tail_call_tail(_copy)?|call_eval_tail(_wide16|_wide32)?|entry_op_(?!(yield|create_generator_frame_environment)(_wide16|_wide32)?$)[a-z_0-9]+|entry_llint_(throw_from_slow_path_trampoline|handle_uncaught_exception)|entry_fuzzer_return_early_from_loop_hint|entry_llint_default_call_trampoline|callsite_op_[a-z_0-9]+|vm_entry_return)$|^_vmEntryTo(JavaScript(With[0-6]Arguments)?|Native)$|^_sanitizeStackForVMImpl$|^_\$e10SwiftLLInt27llintSanitizeStackForVMImplyySuF$|^_swift_llint_retentry_')
syms = sorted({parts[2] for l in nm.splitlines() if len(parts := l.split()) == 3 and parts[1] in ('T', 't') and pat.search(parts[2])})
if not syms:
    sys.exit('refusing: none of the sp-writing functions found')
dis = subprocess.run([f'{TC}/llvm-objdump', '-d', '--no-show-raw-insn', '--disassemble-symbols=' + ','.join(syms), O],
                     capture_output=True, text=True, check=True).stdout
CSR_STORERS = {'_swift_llint_entry_llint_throw_from_slow_path_trampoline'}
CSR_LOADERS = {'_swift_llint_entry_op_catch', '_swift_llint_entry_op_catch_wide16', '_swift_llint_entry_op_catch_wide32',
               '_swift_llint_entry_llint_handle_uncaught_exception'}
allow_sp = re.compile(r'^sub\s+x([0-9]|1[0-8]|2[5-8]), sp, #|^str\s+(x([0-9]|1[0-8]|2[5-8])|xzr), \[sp\]$|^ldr\s+x([0-9]|1[0-8]|2[5-8]), \[sp, #0x[0-9a-f]+\]$')
allow_csr_st = re.compile(r'^(mov\s+x([0-9]|1[0-8]), x(19|2[0-4])|(stp\s+x(19, x20|21, x22|23, x24)|str\s+x(19|2[0-4])), \[x([0-9]|1[0-8]|2[5-8])(, #-?0x[0-9a-f]+)?\])$')
allow_csr_ld = re.compile(r'^(mov\s+x(19|2[0-4]), x([0-9]|1[0-8])|(ldp\s+x(19, x20|21, x22|23, x24)|ldu?r\s+x(19|2[0-4])), \[x([0-9]|1[0-8]|2[5-8])(, #-?0x[0-9a-f]+)?\])$')
bad_pat = re.compile(r'^(stp|str|stur|sub)\s+.*\bsp\b|\[sp|^bl\s|\b[xw](19|2[0-4])\b')

cur = None
bad = []
for l in dis.splitlines():
    m = re.match(r'^[0-9a-f]+ <(\S+)>:', l)
    if m:
        cur = m.group(1)
        continue
    m = re.match(r'\s*[0-9a-f]+:\s+(\S+.*)', l)
    if not m or cur is None:
        continue
    insn = re.sub(r'\s*(//|;).*', '', m.group(1)).strip()
    if allow_sp.search(insn):
        continue
    if cur in CSR_STORERS and allow_csr_st.search(insn):
        continue
    if cur in CSR_LOADERS and allow_csr_ld.search(insn):
        continue
    if bad_pat.search(insn):
        bad.append(f'{cur}: {insn}')

print(f'frameless check: {len(syms)} functions, {len(bad)} offending instructions')
if bad:
    for b in bad[:20]:
        print('  ' + b)
    sys.exit(3)
PY
