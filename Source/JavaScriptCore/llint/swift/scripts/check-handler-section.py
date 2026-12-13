#!/usr/bin/env python3
#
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

# check-handler-section.py <handlers.o>: the sampling profiler takes all of __TEXT,__swift_llint as interpreter code,
# with the CallFrame in x29 and the bytecode offset in x0 (LLInt::isSwiftLLIntPC,
# MachineContext::swiftLLIntInstructionPointer), as it takes the asm LLInt's range with cfr and PC; VMTraps, too, takes
# x29 there as the CallFrame. So every function in the section must be an opcode handler, entered with the bytecode
# offset as its pc argument (x0) and its CallFrame as its cfr argument (x1) and in x29, that
#   - sets up no frame record, never writes x29 and calls nothing;
#   - writes x0 only in the last four instructions before an unconditional branch, not counting the restores of
#     x19..x24 from the stack: the next bytecode offset before a dispatch, as the asm LLInt advances PC, or an argument
#     of the call path;
#   - writes x1 only on paths that leave the section by a direct branch (the call path, where the callee's prologue
#     sets x29 to the new frame). A dispatch or return after such a write would run code whose x1 and x29 name
#     different frames.
# Refuses the object otherwise, naming the function: move the handler's call into a slow tail, or list its opcode in
# generate-entries.py's OUTSIDE_HANDLER_SECTION (and drop its @section where it is written by hand).

import re, subprocess, sys

TC = '/Applications/XcodeMeadowE.app/Contents/Developer/Toolchains/XcodeDefault.xctoolchain/usr/bin'
obj = sys.argv[1]
SECTION = ('__TEXT', '__swift_llint')

symbols = subprocess.run([f'{TC}/llvm-nm', '-m', '--defined-only', obj], capture_output=True, text=True,
                         check=True).stdout
# name -> address of every symbol in the section (the disassembly names a block after one symbol at its address).
in_section = {m.group(2): int(m.group(1), 16) for m in re.finditer(
    r'^([0-9a-f]+) \(%s,%s\) (?:\S.*? )?(\S+)$' % SECTION, symbols, re.M)}
if not in_section:
    sys.exit('check-handler-section.py: refusing %s: nothing in %s,%s' % ((obj,) + SECTION))
# The section holds instructions, as __text does (S_ATTR_PURE_INSTRUCTIONS | S_ATTR_SOME_INSTRUCTIONS), so tools take
# its contents as code.
headers = subprocess.run(['otool', '-l', obj], capture_output=True, text=True, check=True).stdout
m = re.search(r'sectname %s\n\s+segname %s\n(?:(?!\s*sectname).*\n)*?\s+flags (0x[0-9a-f]+)' % (SECTION[1], SECTION[0]),
              headers)
if not m or int(m.group(1), 16) & 0x80000400 != 0x80000400:
    sys.exit('check-handler-section.py: refusing %s: %s,%s is not marked as instructions (%s); place handlers with '
             '@section("%s,%s,regular,pure_instructions")' % ((obj,) + SECTION + (m and m.group(1),) + SECTION))
dis = subprocess.run([f'{TC}/llvm-objdump', '-d', '-r', '--no-show-raw-insn', '--section=%s' % SECTION[1], obj],
                     capture_output=True, text=True, check=True).stdout

# start address -> [(address, instruction, symbol a branch relocation names or None)]
funcs = {}
cur = None
for line in dis.splitlines():
    m = re.match(r'^([0-9a-f]+) <\S+>:', line)
    if m:
        cur = int(m.group(1), 16)
        funcs[cur] = []
        continue
    m = re.match(r'^\s*([0-9a-f]+):\s+ARM64_RELOC_BRANCH26\s+(\S+)', line)
    if m and cur is not None and funcs[cur] and funcs[cur][-1][0] == int(m.group(1), 16):
        a, i, _ = funcs[cur][-1]
        funcs[cur][-1] = (a, i, m.group(2))
        continue
    m = re.match(r'^\s*([0-9a-f]+):\s+(.*)$', line)
    if m and cur is not None and 'ARM64_RELOC' not in line:
        funcs[cur].append((int(m.group(1), 16), re.sub(r'\s+', ' ', m.group(2).split('//')[0].strip()), None))

FRAME = re.compile(r'^(stp x29, x30, \[sp|add x29, sp|mov x29, sp)')
WRITES_X29 = re.compile(r'^(ldp x29,|ldp \w+, x29,|\S+ x29,)')
WRITES_X0 = re.compile(r'^(?!(str|stp|stur|stlr|cmp|cmn|ccmp|ccmn|fcmp|tst|b|br|cb|tb|ret|prfm)\b)\S+ [xw]0(,|$)'
                       r'|^ldn?p \w+, [xw]0,')
CALL = re.compile(r'^(bl|blr) ')
WRITES_X1 = re.compile(r'^(?!(str|stp|stur|stlr|cmp|cmn|ccmp|ccmn|fcmp|tst|b|br|cb|tb|ret|prfm)\b)\S+ [xw]1(,|$)'
                       r'|^ldn?p \w+, [xw]1,')
RESTORE = re.compile(r'^(ldp x(19|2[0-4]), x(19|2[0-4]), \[sp(, #0x[0-9a-f]+)?\](, #0x[0-9a-f]+)?|ldr x(19|2[0-4]), \[sp(, #0x[0-9a-f]+)?\](, #0x[0-9a-f]+)?|add sp, sp, #0x[0-9a-f]+)$')
UNCOND = re.compile(r'^(br|b|ret)( |$)')
COND = re.compile(r'^(b\.|cbn?z|tbn?z)')
TARGET = re.compile(r'(?:^b |^b\.\w+ |^cbn?z \w+, |^tbn?z \w+, #\w+, )0x([0-9a-f]+)')
section_names = set(in_section)


def leaves_section(insns, k):
    """None if every path from insns[k] reaches a direct branch out of the section or a trap; else what one reaches."""
    where = {a: n for n, (a, _, _) in enumerate(insns)}
    todo, seen = [k + 1], set()
    while todo:
        n = todo.pop()
        if n in seen:
            continue
        seen.add(n)
        if n >= len(insns):
            return 'the end of the function'
        a, i, sym = insns[n]
        if i.startswith('br ') or i == 'ret' or i.startswith('ret '):
            return i
        if re.match(r'^(brk|udf) ', i):
            continue  # a trap: the process stops here
        t = TARGET.match(i)
        if t:
            if sym is not None:  # a branch to another function, through a relocation
                if sym in section_names:
                    return '%s to %s' % (i.split()[0], sym)
            elif int(t.group(1), 16) in where:
                todo.append(where[int(t.group(1), 16)])
            else:
                return '%s outside the function' % i
            if i.startswith('b '):
                continue
        todo.append(n + 1)
    return None

bad = []
for f in sorted(in_section):
    insns = funcs.get(in_section[f], [])
    if re.match(r'^ltmp\d+$', f):
        continue  # the assembler's section-start label, an alias of the first handler
    # Besides the handlers, only code the compiler outlined from them (l___unnamed_*: shared traps), which is reached
    # by branches from a handler and so holds to the same rules.
    if not f.startswith('_swift_llint_op_') and not f.startswith('l___unnamed_'):
        bad.append((f, 'is not an opcode handler'))
        continue
    if not insns:
        bad.append((f, 'has no instructions in the disassembly'))
        continue
    text = [i for _, i, _ in insns]
    for k, i in enumerate(text):
        if FRAME.match(i) or WRITES_X29.match(i):
            bad.append((f, 'sets up a frame or writes x29: %s' % i))
            break
        if CALL.match(i):
            bad.append((f, 'calls: %s' % i))
            break
        if WRITES_X1.match(i):
            reached = leaves_section(insns, k)
            if reached:
                bad.append((f, 'writes x1 (the CallFrame) and then reaches %s, not the call path: %s' % (reached, i)))
                break
        if WRITES_X0.match(i):
            # The restores of x19..x24 a handler with a fast path spilled them for are not bytecode work: skipped, so
            # the four instructions are the dispatch's own.
            tail = [t for t in text[k + 1:] if not RESTORE.match(t)][:4]
            j = next((n for n, t in enumerate(tail) if UNCOND.match(t)), None)
            if j is None or any(COND.match(t) or CALL.match(t) for t in tail[:j]):
                bad.append((f, 'writes x0 other than to dispatch: %s' % i))
                break
if bad:
    for f, why in bad:
        print('check-handler-section.py: %s %s' % (f, why), file=sys.stderr)
    sys.exit('check-handler-section.py: refusing %s: %d function(s) in %s,%s break its invariant'
             % ((obj, len(bad)) + SECTION))
print('check-handler-section.py: %d opcode handlers in %s,%s' % ((sum(f.startswith('_swift_llint_op_') for f in in_section),) + SECTION))
