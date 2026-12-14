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

"""U6: generate llint/swift/ipint/IPIntAtomic.swift, the IPInt's 0xFE prefix (FOR_EACH_IPINT_ATOMIC_OPCODE) in Swift, from
the asm in InPlaceInterpreter64.asm (ipintAtomicOp, loadStoreMakePointerFast) as offlineasm expands it.

The prefix handler is table-only, like gen-conv.py's: the main Swift table's 0xFE entry is
swift_ipint_atomic_prefix, which dispatches a one-byte sub-opcode pc[1] < 79 through swift_ipint_atomic_table
(IPIntTable.c, gen-table.py); a longer one, and entry 79, go to the asm 0xFE slot, which decodes the sub-opcode and
branches to the asm atomic slot. Every atomic instruction runs in Swift, so all 67 asm slots are compiled out
(list-atomic-compiled-out.txt goes into SwiftLLIntCompiledOut.txt): each is a branch to _swift_ipint_<name>, which
handles a multi-byte sub-opcode. The reserved sub-opcodes 0x04..0x0f stay asm traps.

memory.atomic.notify / wait32 / wait64 call C, so they stay outside __TEXT,__swift_ipint; their swift_ipint_<name>
forward to them (the metadata gives the instruction's length).

The other 64: atomic.fence, 7 loads, 7 stores, 7 x 7 read-modify-writes (add, sub, and, or, xor, xchg, cmpxchg). The
63 memory ops are a fast and a slow handler each in __TEXT,__swift_ipint, which LLInt::isWasmIPIntPC includes, so a
guard-page fault in either is the fault handler's OutOfBoundsMemoryAccess as in the asm (check-ipint-section.py), the
same scheme as gen-mem.py's loads and stores:
  * the fast handler swift_ipint_atomic_<name>, the asm's loadStoreMakePointerFast: the memarg halfword at pc + 2 (one
    flags byte without a memory index and one offset byte, isShortMemarg), the address (zero-extended unless memory 0
    is 64-bit) and the access's end against the bounds-checking size (x23), then the host address aligned to the
    access size, each by its own compare and branch to the slow handler, with no overflow arithmetic;
  * the slow handler swift_ipint_<name>, the asm's loadStoreMakePointerSlow: the LEB128 sub-opcode, the full memarg
    (flags, memory index, 64-bit offset), zero-extension per memory, the end against that memory's bounds-checking
    size without wrapping (OutOfBoundsMemoryAccess), then the alignment (UnalignedMemoryAccess), in the asm's order,
    before any access; IPINT_NEG gives it a wrong result or stored value (a negative control for tests of it);
  * then the access, sequentially consistent, with Swift's Builtin atomics (LLVM lowers them to ldar / stlr and LSE
    ldaddal / casal etc. where the asm uses ldaxr / stlxr loops: the same semantics, wasm's seq-cst), through an
    IPIntAtomicRef that IPIntMemory.atomic0 (fast) or IPIntMemory.anyAtomic (slow) makes from the bounds proof and
    that checks the width and alignment at the access (IPIntViews.swift; the handler's own compares fold those
    checks away), so the handlers have no `unsafe`;
  * the result zero-extended from the access width, as the asm's ldaxrb / ldar w push it; PC past the memarg (fast:
    PC += 4); fence PC += 3 (slow: past the sub-opcode and the zero byte).
IPINT_ATOMIC_NEG gives both handlers a wrong result or stored value."""
import os, re
import sys
sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
import license_header  # noqa: E402
HERE = os.path.dirname(os.path.abspath(__file__))
OUT = os.path.join(HERE, '..', '..', 'ipint', 'IPIntAtomic.swift')
HDR = os.path.join(os.path.dirname(os.path.abspath(__file__)), '..', '..', '..', 'InPlaceInterpreter.h')

SIG = ('_ a: UInt, _ b: UInt, _ mb: IPIntMemoryBase, _ bc: IPIntBoundsCheckingSize, _ c: UInt, _ mc: UInt, _ pc: IPIntPC,\n'
       '    _ d: UInt, _ e: UInt')
ARGS = 'a, b, mb, bc, c, mc, pc, d, e'
RMW = {'add': 'Add', 'sub': 'Sub', 'and': 'And', 'or': 'Or', 'xor': 'Xor', 'xchg': 'Xchg'}

def ops():
    text = open(HDR).read().split('#define FOR_EACH_IPINT_ATOMIC_OPCODE(m)')[1].split('#define')[0]
    return [(int(o, 16), n) for o, n in re.findall(r'm\((0x[0-9a-f]+), (\w+)\)', text)]

def camel(n):
    return ''.join(p.capitalize() for p in n.split('_'))

def classify(name):
    m = re.fullmatch(r'(i32|i64)_atomic_(load|store)(8|16|32)?(_u)?', name)
    if m:
        return m.group(2), int(m.group(1)[1:]), int(m.group(3) or m.group(1)[1:]), None
    m = re.fullmatch(r'(i32|i64)_atomic_rmw(8|16|32)?_(add|sub|and|or|xor|xchg|cmpxchg)(_u)?', name)
    if m:
        return ('cmpxchg' if m.group(3) == 'cmpxchg' else 'rmw'), int(m.group(1)[1:]), int(m.group(2) or m.group(1)[1:]), m.group(3)
    if name == 'atomic_fence':
        return 'fence', 0, 0, None
    return None

SECTION = '@section("__TEXT,__swift_ipint,regular,pure_instructions")'


def throw(code):
    return (f'    IPIntFrame.setExceptionCode({code})\n'
            f'    become ipintCheckDebuggerHookAndThrowTrap({ARGS})\n  }}\n')


def handler(name, kind, bits, width, rop):
    """(fast, slow): the fast handler swift_ipint_atomic_<name>, which the 0xFE sub-table reaches, and the slow
    handler swift_ipint_<name>, which the fast one and the compiled-out asm slot (_ipint_<name>: b _swift_ipint_<name>,
    reached from the asm 0xFE slot for a sub-opcode of more than one byte) branch to."""
    C = camel(name)
    if kind == 'fence':
        fast = f'''@_silgen_name("swift_ipint_atomic_{name}")
@convention(preserve: "x19")
func ipintAtomic{C}({SIG}) {{
  IPIntMemory.fenceSeqCst()
  let next = pc + 3
  become ipintSlot(next)(a, b, mb, bc, c, mc, next, d, e)
}}
'''
        slow = f'''@_silgen_name("swift_ipint_{name}")
@convention(preserve: "x19")
@inline(never)
func ipintAtomic{C}Slow({SIG}) {{
  IPIntMemory.fenceSeqCst()
  let next = IPIntMemory.atomicMemarg(pc) + 1
  become ipintSlot(next)(a, b, mb, bc, c, mc, next, d, e)
}}
'''
        return fast, slow
    n = {'load': 1, 'store': 2, 'rmw': 2, 'cmpxchg': 3}[kind]
    size = width // 8
    U = 'UInt%d' % width
    to_slow = f'    become ipintAtomic{C}Slow({ARGS})\n  }}\n'
    fast_access = (f'  let h = IPIntMemory.atomicMemargHalfword(pc)\n'
                   f'  if _slowPath(!IPIntMemory.isShortMemarg(h)) {{\n' + to_slow +
                   f'  let fa = IPIntMemory.shortMemargStart(h, st.u64({n - 1}))\n'
                   f'  if _slowPath(fa.address >= UInt64(bc.raw)) {{\n' + to_slow +
                   f'  if _slowPath(fa.start &+ ({size} - 1) >= UInt64(bc.raw)) {{\n' + to_slow +
                   f'  let ref = IPIntMemory.atomic0(fa, size: {size}, IPIntMemoryBounds(mb, bc))\n')
    if size > 1:
        fast_access += f'  if _slowPath(!ref.isAligned) {{\n' + to_slow
    slow_access = (f'  let m = IPIntMemory.memarg(IPIntMemory.atomicMemarg(pc), at: 0)\n'
                   f'  guard let ref = IPIntMemory.anyAtomic(memory: m.memory, offset: m.offset, st.u64({n - 1}), '
                   f'size: {size}, IPIntMemoryBounds(mb, bc)) else {{\n' + throw('IPINT_EXC_OUT_OF_BOUNDS_MEMORY_ACCESS'))
    if size > 1:
        slow_access += f'  if _slowPath(!ref.isAligned) {{\n' + throw('IPINT_EXC_UNALIGNED_MEMORY_ACCESS')

    def body(slow):
        neg = '#if IPINT_ATOMIC_NEG || IPINT_NEG\n' if slow else '#if IPINT_ATOMIC_NEG\n'
        b = ''
        if kind == 'load':
            b += f'  var r = ref.load{width}()\n'
        elif kind == 'store':
            b += (neg + f'  let v = {U}(truncatingIfNeeded: st.u64(0) &+ 1)  // negative control\n#else\n'
                  f'  let v = {U}(truncatingIfNeeded: st.u64(0))\n#endif\n  ref.store{width}(v)\n')
        elif kind == 'rmw':
            b += f'  var r = ref.rmw{RMW[rop]}{width}({U}(truncatingIfNeeded: st.u64(0)))\n'
        else:
            b += f'  var r = ref.cmpxchg{width}({U}(truncatingIfNeeded: st.u64(1)), {U}(truncatingIfNeeded: st.u64(0)))\n'
        if kind != 'store':
            b += neg + '  r = r &+ 1  // negative control\n#endif\n'
            b += f'  st.setInt({n - 1}, r)\n'
            if n > 1:
                b += f'  unsafe st.drop({n - 1})\n'
        else:
            b += '  unsafe st.drop(2)\n'
        return b

    tail = '  become ipintSlot(next)(a, b, mb, bc, c, mc, next, d, e)\n}\n'
    fast = (f'{SECTION}\n@_silgen_name("swift_ipint_atomic_{name}")\n@convention(preserve: "x19")\n'
            f'func ipintAtomic{C}({SIG}) {{\n  let st = IPIntStack()\n' + fast_access + body(False) +
            '  let next = pc + 4\n' + tail)
    slow = (f'{SECTION}\n@_silgen_name("swift_ipint_{name}")\n@convention(preserve: "x19")\n@inline(never)\n'
            f'func ipintAtomic{C}Slow({SIG}) {{\n  let st = IPIntStack()\n' + slow_access + body(True) +
            '  let next = m.next\n' + tail)
    return fast, slow


# The asm slots of memory.atomic.notify / wait32 / wait64 are compiled out to b _swift_ipint_<name> (reached from the
# asm 0xFE slot for a sub-opcode of more than one byte); these take them to the Swift handlers, which read the
# instruction's length from its metadata.
FORWARD = '''@_silgen_name("swift_ipint_%(n)s")
@convention(preserve: "x19")
func ipintAtomic%(c)sFromAsmSlot(%(sig)s) {
  become ipintAtomic%(c)s(%(args)s)
}
'''


def wait_notify_handlers():
    return """// memory.atomic.notify, memory.atomic.wait32, memory.atomic.wait64 (AtomicMemoryAccessMetadata, 10 bytes:
// memoryIndex u8 @0, offset u64 @1, instructionLength u8 @9; SwiftLLIntOffsets.h).
@_silgen_name("swift_ipint_atomic_memory_atomic_notify")
@convention(preserve: "x19")
@inline(never)
func ipintAtomicMemoryAtomicNotify(_ a: UInt, _ b: UInt, _ mb: IPIntMemoryBase, _ bc: IPIntBoundsCheckingSize, _ c: UInt, _ mc: UInt,
    _ pc: IPIntPC, _ d: UInt, _ e: UInt) {
  let md = unsafe IPIntMetadata(mc)
  IPIntStack.pushInt(UInt64(md.u8(IPINT_ATOMIC_MEMORY_METADATA_MEMORY_INDEX)))
  IPIntStack.pushInt(md.u64(IPINT_ATOMIC_MEMORY_METADATA_OFFSET))
  become ipintAtomicNotifyCall(a, b, mb, bc, c, mc, pc, d, e, IPIntRegs.instance(), IPIntRegs.sp())
}

@_silgen_name("swift_ipint_atomic_notify_call")
@convention(preserve: "x19")
@inline(never)
func ipintAtomicNotifyCall(_ a: UInt, _ b: UInt, _ mb: IPIntMemoryBase, _ bc: IPIntBoundsCheckingSize, _ c: UInt, _ mc: UInt,
    _ pc: IPIntPC, _ d: UInt, _ e: UInt, _ instance: UInt, _ sp: UInt) {
  let saved = IPIntRegs.readCallee()
  let r = ipint_extern_memory_atomic_notify(ipintCPointer(instance), ipintCPointer(sp))
  unsafe IPIntRegs.writeCallee(saved)
  become ipintAtomicNotifyResult(a, b, mb, bc, c, mc, pc, d, e, r.first)
}

@_silgen_name("swift_ipint_atomic_notify_result")
@convention(preserve: "x19")
@inline(never)
func ipintAtomicNotifyResult(_ a: UInt, _ b: UInt, _ mb: IPIntMemoryBase, _ bc: IPIntBoundsCheckingSize, _ c: UInt, _ mc: UInt,
    _ pc: IPIntPC, _ d: UInt, _ e: UInt, _ result: UInt) {
  if _slowPath(Int32(truncatingIfNeeded: result) < 0) {
    IPIntFrame.setExceptionCode(IPINT_EXC_OUT_OF_BOUNDS_MEMORY_ACCESS)
    become ipintCheckDebuggerHookAndThrowTrap(a, b, mb, bc, c, mc, pc, d, e)
  }
  unsafe IPIntStack().drop(3)
#if IPINT_ATOMIC_NEG
  IPIntStack().setInt(0, UInt64(result) ^ 1)
#else
  IPIntStack().setInt(0, UInt64(result))
#endif
  let md = unsafe IPIntMetadata(mc)
  let next = pc + Int(md.u8(IPINT_ATOMIC_MEMORY_METADATA_LENGTH))
  become ipintSlot(next)(a, b, mb, bc, c, mc &+ UInt(bitPattern: IPINT_ATOMIC_MEMORY_METADATA_SIZE), next, d, e)
}

@unsafe @inline(always)
func ipintAtomicWaitPrep(_ instance: UInt, _ mc: UInt, _ pc: IPIntPC) -> Bool {
  let md = unsafe IPIntMetadata(mc)
  let memIdx = md.u8(IPINT_ATOMIC_MEMORY_METADATA_MEMORY_INDEX)
  IPIntStack.pushInt(UInt64(memIdx))
  let st = IPIntStack()
  let ptr0 = st.u64(3)
  let is64 = unsafe IPIntInstance(instance).isMemory64(memIdx)
  let ptr = is64 ? ptr0 : (ptr0 & 0xffff_ffff)
  let offset = md.u64(IPINT_ATOMIC_MEMORY_METADATA_OFFSET)
  let (addr, ov) = ptr.addingReportingOverflow(offset)
  if _slowPath(ov) { return false }
  st.setLow64(3, addr)
  IPIntStack.pushInt(UInt64(mc))
  IPIntStack.pushInt(UInt64(pc.address))
  IPIntStack.pushInt(UInt64(IPIntRegs.fp()))
  IPIntStack.pushInt(UInt64(IPIntRegs.readCallee()))
  return true
}

@_silgen_name("swift_ipint_atomic_memory_atomic_wait32")
@convention(preserve: "x19")
@inline(never)
func ipintAtomicMemoryAtomicWait32(_ a: UInt, _ b: UInt, _ mb: IPIntMemoryBase, _ bc: IPIntBoundsCheckingSize, _ c: UInt, _ mc: UInt,
    _ pc: IPIntPC, _ d: UInt, _ e: UInt) {
  let instance = IPIntRegs.instance()
  if unsafe _slowPath(!ipintAtomicWaitPrep(instance, mc, pc)) {
    IPIntFrame.setExceptionCode(IPINT_EXC_OUT_OF_BOUNDS_MEMORY_ACCESS)
    become ipintCheckDebuggerHookAndThrowTrap(a, b, mb, bc, c, mc, pc, d, e)
  }
  become ipintAtomicWait32Call(a, b, mb, bc, c, mc, pc, d, e, instance, IPIntRegs.sp())
}

@_silgen_name("swift_ipint_atomic_wait32_call")
@convention(preserve: "x19")
@inline(never)
func ipintAtomicWait32Call(_ a: UInt, _ b: UInt, _ mb: IPIntMemoryBase, _ bc: IPIntBoundsCheckingSize, _ c: UInt, _ mc: UInt,
    _ pc: IPIntPC, _ d: UInt, _ e: UInt, _ instance: UInt, _ sp: UInt) {
  let saved = IPIntRegs.readCallee()
  let r = ipint_extern_memory_atomic_wait32(ipintCPointer(instance), ipintCPointer(sp))
  unsafe IPIntRegs.writeCallee(saved)
  become ipintAtomicWaitResult(a, b, mb, bc, c, mc, pc, d, e, r.first)
}

@_silgen_name("swift_ipint_atomic_memory_atomic_wait64")
@convention(preserve: "x19")
@inline(never)
func ipintAtomicMemoryAtomicWait64(_ a: UInt, _ b: UInt, _ mb: IPIntMemoryBase, _ bc: IPIntBoundsCheckingSize, _ c: UInt, _ mc: UInt,
    _ pc: IPIntPC, _ d: UInt, _ e: UInt) {
  let instance = IPIntRegs.instance()
  if unsafe _slowPath(!ipintAtomicWaitPrep(instance, mc, pc)) {
    IPIntFrame.setExceptionCode(IPINT_EXC_OUT_OF_BOUNDS_MEMORY_ACCESS)
    become ipintCheckDebuggerHookAndThrowTrap(a, b, mb, bc, c, mc, pc, d, e)
  }
  become ipintAtomicWait64Call(a, b, mb, bc, c, mc, pc, d, e, instance, IPIntRegs.sp())
}

@_silgen_name("swift_ipint_atomic_wait64_call")
@convention(preserve: "x19")
@inline(never)
func ipintAtomicWait64Call(_ a: UInt, _ b: UInt, _ mb: IPIntMemoryBase, _ bc: IPIntBoundsCheckingSize, _ c: UInt, _ mc: UInt,
    _ pc: IPIntPC, _ d: UInt, _ e: UInt, _ instance: UInt, _ sp: UInt) {
  let saved = IPIntRegs.readCallee()
  let r = ipint_extern_memory_atomic_wait64(ipintCPointer(instance), ipintCPointer(sp))
  unsafe IPIntRegs.writeCallee(saved)
  become ipintAtomicWaitResult(a, b, mb, bc, c, mc, pc, d, e, r.first)
}

@_silgen_name("swift_ipint_atomic_wait_result")
@convention(preserve: "x19")
@inline(never)
func ipintAtomicWaitResult(_ a: UInt, _ b: UInt, _ mb: IPIntMemoryBase, _ bc: IPIntBoundsCheckingSize, _ c: UInt, _ mc: UInt,
    _ pc: IPIntPC, _ d: UInt, _ e: UInt, _ result: UInt) {
  if _slowPath(Int32(truncatingIfNeeded: result) < 0) {
    IPIntFrame.setExceptionCode(IPINT_EXC_OUT_OF_BOUNDS_MEMORY_ACCESS)
    become ipintCheckDebuggerHookAndThrowTrap(a, b, mb, bc, c, mc, pc, d, e)
  }
  unsafe IPIntStack().drop(7)
#if IPINT_ATOMIC_NEG
  IPIntStack().setInt(0, UInt64(result) ^ 1)
#else
  IPIntStack().setInt(0, UInt64(result))
#endif
  let md = unsafe IPIntMetadata(mc)
  let next = pc + Int(md.u8(IPINT_ATOMIC_MEMORY_METADATA_LENGTH))
  become ipintSlot(next)(a, b, mb, bc, c, mc &+ UInt(bitPattern: IPINT_ATOMIC_MEMORY_METADATA_SIZE), next, d, e)
}
"""

def main():
    out = ['// GENERATED by scripts/ipint/gen-atomic.py: the IPInt 0xFE prefix in Swift (see the generator).', '',
           '''@_silgen_name("swift_ipint_atomic_prefix")
@convention(preserve: "x19")
func ipintAtomicPrefix(%s) {
  let op = Int(pc.u8(1))
  let i = op < 79 ? op : 79
  let h = ipintAtomSlot(i)
  become h(%s)
}
''' % (SIG, ARGS)]
    out.append(wait_notify_handlers())
    ported = ['memory_atomic_notify', 'memory_atomic_wait32', 'memory_atomic_wait64']
    for name in ported:
        out.append(FORWARD % dict(n=name, c=camel(name), sig=SIG, args=ARGS))
    slow_handlers = []
    for op, name in ops():
        c = classify(name)
        if c is None:
            continue
        ported.append(name)
        fast, slow = handler(name, *c)
        out.append(fast)
        slow_handlers.append(slow)
    out += slow_handlers
    open(OUT, 'w').write(license_header.SWIFT + '\n'.join(out))
    open(os.path.join(HERE, 'list-atomic.txt'), 'w').write(
        '# the 0xFE sub-opcodes reached in Swift (gen-atomic.py writes this; gen-table.py reads it)\n' + '\n'.join(ported) + '\n')
    with_slow_path = [n for n in ported if classify(n) and classify(n)[0] != 'fence']
    open(os.path.join(HERE, 'list-atomic-compiled-out.txt'), 'w').write(
        ''.join('ipint_%s\n' % n for n in ported) + ''.join('ipint_%s_slow_path =region\n' % n for n in with_slow_path))
    print('%d of %d atomic sub-opcodes -> %s' % (len(ported), len(ops()), OUT))

if __name__ == '__main__':
    main()
