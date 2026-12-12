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

# check-ipint-section.py <ipint.o>: LLInt::isWasmIPIntPC takes all of __TEXT,__swift_ipint as IPInt code, so the Wasm
# fault handler turns a fault there into OutOfBoundsMemoryAccess as it does in the asm IPInt: it reads the instance
# from x19 (MachineContext::wasmInstancePointer) and resumes at wasm_throw_from_fault_handler_trampoline_reg_instance,
# which throws from the frame in x29. So every function in the section must be a Swift IPInt handler (or code the
# compiler outlined from one) that sets up no frame record, never writes x19 or x29, and calls nothing; it may
# branch anywhere (dispatch, the throw path). Refuses the object otherwise, naming the function: take the handler
# out of the section (its generator's SECTION), or move its call into a handler outside it.

import re
import subprocess
import sys

TC = '/Applications/XcodeMeadowE.app/Contents/Developer/Toolchains/XcodeDefault.xctoolchain/usr/bin'
obj = sys.argv[1]
SECTION = ('__TEXT', '__swift_ipint')

symbols = subprocess.run([f'{TC}/llvm-nm', '-m', '--defined-only', obj], capture_output=True, text=True,
                         check=True).stdout
in_section = {m.group(2): int(m.group(1), 16) for m in re.finditer(
    r'^([0-9a-f]+) \(%s,%s\) (?:\S.*? )?(\S+)$' % SECTION, symbols, re.M)}
if not in_section:
    sys.exit('check-ipint-section.py: refusing %s: nothing in %s,%s' % ((obj,) + SECTION))
headers = subprocess.run(['otool', '-l', obj], capture_output=True, text=True, check=True).stdout
m = re.search(r'sectname %s\n\s+segname %s\n(?:(?!\s*sectname).*\n)*?\s+flags (0x[0-9a-f]+)' % (SECTION[1], SECTION[0]),
              headers)
if not m or int(m.group(1), 16) & 0x80000400 != 0x80000400:
    sys.exit('check-ipint-section.py: refusing %s: %s,%s is not marked as instructions (%s); place handlers with '
             '@section("%s,%s,regular,pure_instructions")' % ((obj,) + SECTION + (m and m.group(1),) + SECTION))
dis = subprocess.run([f'{TC}/llvm-objdump', '-d', '--no-show-raw-insn', '--section=%s' % SECTION[1], obj],
                     capture_output=True, text=True, check=True).stdout

funcs = {}
cur = None
for line in dis.splitlines():
    m = re.match(r'^([0-9a-f]+) <\S+>:', line)
    if m:
        cur = int(m.group(1), 16)
        funcs[cur] = []
        continue
    m = re.match(r'^\s*[0-9a-f]+:\s+(.*)$', line)
    if m and cur is not None:
        funcs[cur].append(re.sub(r'\s+', ' ', m.group(1).split('//')[0].strip()))

FRAME = re.compile(r'^(stp x29, x30, \[sp|add x29, sp|mov x29, sp)')
NO_DEST = r'(str|stp|stur|stlr|cmp|cmn|ccmp|ccmn|fcmp|tst|b|br|cb|tb|ret|prfm|st1|st2|st3|st4|stnp)'
WRITES = {reg: re.compile(r'^(?!%s\b)\S+ [xw]%s(,|$)|^ldn?p \w+, [xw]%s,|^ldn?p [xw]%s,' % (NO_DEST, n, n, n))
          for reg, n in (('x19', '19'), ('x29', '29'))}
CALL = re.compile(r'^(bl|blr|blraa|blrab) ')

bad = []
for f in sorted(in_section):
    insns = funcs.get(in_section[f], [])
    if re.match(r'^ltmp\d+$', f):
        continue  # the assembler's section-start label, an alias of the first function
    if not f.startswith('_swift_ipint_') and not f.startswith('l___unnamed_'):
        bad.append((f, 'is not a Swift IPInt handler'))
        continue
    if not insns:
        bad.append((f, 'has no instructions in the disassembly'))
        continue
    for i in insns:
        if FRAME.match(i):
            bad.append((f, 'sets up a frame: %s' % i))
            break
        hit = next((reg for reg, rx in WRITES.items() if rx.match(i)), None)
        if hit:
            bad.append((f, 'writes %s: %s' % (hit, i)))
            break
        if CALL.match(i):
            bad.append((f, 'calls: %s' % i))
            break
if bad:
    for f, why in bad:
        print('check-ipint-section.py: %s %s' % (f, why), file=sys.stderr)
    sys.exit('check-ipint-section.py: refusing %s: %d function(s) in %s,%s break its invariant'
             % ((obj, len(bad)) + SECTION))
print('check-ipint-section.py: %d IPInt handlers in %s,%s'
      % ((sum(f.startswith('_swift_ipint_') for f in in_section),) + SECTION))
