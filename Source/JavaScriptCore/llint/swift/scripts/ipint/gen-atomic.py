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
swift_ipint_atomic_prefix, which dispatches sub-opcode pc[1] (one LEB128 byte) through swift_ipint_atomic_table
(IPIntTable.c, gen-table.py). Entry 79 and every sub-opcode not ported here is the asm 0xFE slot, which decodes the
instruction again from the same state. Not ported here: memory.atomic.notify / wait32 / wait64 (C calls; next) and
the reserved sub-opcodes 0x04..0x0f.

The 64 ported ones: atomic.fence, 7 loads, 7 stores, 7 x 7 read-modify-writes (add, sub, and, or, xor, xchg,
cmpxchg). Each takes the asm's fast path and hands anything else back to the asm slot, which redoes the instruction:
  * the memarg at pc + 2: its first two bytes as the asm reads them (ldrh [x4]); an alignment byte with bit 6 (a
    memory index) or bit 7 (a longer LEB), or an offset byte with bit 7, go to the asm (its slow path);
  * address (zero-extended unless memory 0 is 64-bit) + offset + size - 1, without overflow, below memory 0's size
    (as gen-mem.py: with a guard-page memory the bounds-checking size covers the reservation and the asm relies on
    the fault handler, which recognizes faults in the asm only; so out of bounds goes back to the asm, which traps);
  * the effective address aligned to the access size (else the asm, which throws UnalignedMemoryAccess);
  * then the access, sequentially consistent, with Swift's Builtin atomics (the Synchronization module's own
    spellings; LLVM lowers them to ldar / stlr and LSE ldaddal / casal etc. where the asm uses ldaxr / stlxr loops:
    the same semantics, wasm's seq-cst);
  * the result zero-extended from the access width, as the asm's ldaxrb / ldar w push it; PC += 4 (prefix,
    sub-opcode, the two memarg bytes); fence PC += 3."""
import os, re
import sys
sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
import license_header  # noqa: E402
HERE = os.path.dirname(os.path.abspath(__file__))
OUT = os.path.join(HERE, '..', '..', 'ipint', 'IPIntAtomic.swift')
HDR = os.path.join(os.path.dirname(os.path.abspath(__file__)), '..', '..', '..', 'InPlaceInterpreter.h')

SIG = ('_ a: UInt, _ b: UInt, _ mb: UInt, _ bc: UInt, _ c: UInt, _ mc: UInt, _ pc: IPIntPC,\n'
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

def handler(name, kind, bits, width, rop):
    C = camel(name)
    head = f'''@_silgen_name("swift_ipint_atomic_{name}")
@convention(preserve: "x19")
func ipintAtomic{C}({SIG}) {{
'''
    if kind == 'fence':
        return head + f'''  IPIntMemory.fenceSeqCst()
  let next = pc + 3
  become ipintSlot(next)(a, b, mb, bc, c, mc, next, d, e)
}}
'''
    n = {'load': 1, 'store': 2, 'rmw': 2, 'cmpxchg': 3}[kind]
    U = 'UInt%d' % width
    body = f'''  let st = IPIntStack()
  guard let ref = IPIntMemory.atomicRef(pc, st.u64({n - 1}), size: {width // 8}, mb) else {{
    become ipintAtomicAsmSlot()({ARGS})
  }}
'''
    if kind == 'load':
        body += f'  var r = ref.load{width}()\n'
    elif kind == 'store':
        body += f'''#if IPINT_ATOMIC_NEG
  let v = {U}(truncatingIfNeeded: st.u64(0) &+ 1)  // negative control
#else
  let v = {U}(truncatingIfNeeded: st.u64(0))
#endif
  ref.store{width}(v)
'''
    elif kind == 'rmw':
        body += f'  var r = ref.rmw{RMW[rop]}{width}({U}(truncatingIfNeeded: st.u64(0)))\n'
    else:
        body += f'''  var r = ref.cmpxchg{width}({U}(truncatingIfNeeded: st.u64(1)), {U}(truncatingIfNeeded: st.u64(0)))
'''
    if kind != 'store':
        body += f'''#if IPINT_ATOMIC_NEG
  r = r &+ 1  // negative control
#endif
  st.setInt({n - 1}, r)
'''
        if n > 1:
            body += f'  st.drop({n - 1})\n'
    else:
        body += '  st.drop(2)\n'
    body += '''  let next = pc + 4
  become ipintSlot(next)(a, b, mb, bc, c, mc, next, d, e)
}
'''
    return head + body


def wait_notify_handlers():
    return """// memory.atomic.notify, memory.atomic.wait32, memory.atomic.wait64 (AtomicMemoryAccessMetadata, 10 bytes:
// memoryIndex u8 @0, offset u64 @1, instructionLength u8 @9; SwiftLLIntOffsets.h).
@_silgen_name("swift_ipint_atomic_memory_atomic_notify")
@convention(preserve: "x19")
@inline(never)
func ipintAtomicMemoryAtomicNotify(_ a: UInt, _ b: UInt, _ mb: UInt, _ bc: UInt, _ c: UInt, _ mc: UInt,
    _ pc: IPIntPC, _ d: UInt, _ e: UInt) {
  let md = IPIntMetadata(mc)
  IPIntStack.pushInt(UInt64(md.u8(IPINT_ATOMIC_MEMORY_METADATA_MEMORY_INDEX)))
  IPIntStack.pushInt(md.u64(IPINT_ATOMIC_MEMORY_METADATA_OFFSET))
  become ipintAtomicNotifyCall(a, b, mb, bc, c, mc, pc, d, e, IPIntRegs.instance(), IPIntRegs.sp())
}

@_silgen_name("swift_ipint_atomic_notify_call")
@convention(preserve: "x19")
@inline(never)
func ipintAtomicNotifyCall(_ a: UInt, _ b: UInt, _ mb: UInt, _ bc: UInt, _ c: UInt, _ mc: UInt,
    _ pc: IPIntPC, _ d: UInt, _ e: UInt, _ instance: UInt, _ sp: UInt) {
  let saved = IPIntRegs.readCallee()
  let r = ipint_extern_memory_atomic_notify(ipintCPointer(instance), ipintCPointer(sp))
  IPIntRegs.writeCallee(saved)
  become ipintAtomicNotifyResult(a, b, mb, bc, c, mc, pc, d, e, r.first)
}

@_silgen_name("swift_ipint_atomic_notify_result")
@convention(preserve: "x19")
@inline(never)
func ipintAtomicNotifyResult(_ a: UInt, _ b: UInt, _ mb: UInt, _ bc: UInt, _ c: UInt, _ mc: UInt,
    _ pc: IPIntPC, _ d: UInt, _ e: UInt, _ result: UInt) {
  if _slowPath(Int32(truncatingIfNeeded: result) < 0) {
    IPIntFrame.setExceptionCode(IPINT_EXC_OUT_OF_BOUNDS_MEMORY_ACCESS)
    become ipintCheckDebuggerHookAndThrowTrap(a, b, mb, bc, c, mc, pc, d, e)
  }
  IPIntStack().drop(3)
#if IPINT_ATOMIC_NEG
  IPIntStack().setInt(0, UInt64(result) ^ 1)
#else
  IPIntStack().setInt(0, UInt64(result))
#endif
  let md = IPIntMetadata(mc)
  let next = pc + Int(md.u8(IPINT_ATOMIC_MEMORY_METADATA_LENGTH))
  become ipintSlot(next)(a, b, mb, bc, c, mc &+ UInt(bitPattern: IPINT_ATOMIC_MEMORY_METADATA_SIZE), next, d, e)
}

@inline(always)
func ipintAtomicWaitPrep(_ instance: UInt, _ mc: UInt, _ pc: IPIntPC) -> Bool {
  let md = IPIntMetadata(mc)
  let memIdx = md.u8(IPINT_ATOMIC_MEMORY_METADATA_MEMORY_INDEX)
  IPIntStack.pushInt(UInt64(memIdx))
  let st = IPIntStack()
  let ptr0 = st.u64(3)
  let is64 = IPIntInstance(instance).isMemory64(memIdx)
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
func ipintAtomicMemoryAtomicWait32(_ a: UInt, _ b: UInt, _ mb: UInt, _ bc: UInt, _ c: UInt, _ mc: UInt,
    _ pc: IPIntPC, _ d: UInt, _ e: UInt) {
  let instance = IPIntRegs.instance()
  if _slowPath(!ipintAtomicWaitPrep(instance, mc, pc)) {
    IPIntFrame.setExceptionCode(IPINT_EXC_OUT_OF_BOUNDS_MEMORY_ACCESS)
    become ipintCheckDebuggerHookAndThrowTrap(a, b, mb, bc, c, mc, pc, d, e)
  }
  become ipintAtomicWait32Call(a, b, mb, bc, c, mc, pc, d, e, instance, IPIntRegs.sp())
}

@_silgen_name("swift_ipint_atomic_wait32_call")
@convention(preserve: "x19")
@inline(never)
func ipintAtomicWait32Call(_ a: UInt, _ b: UInt, _ mb: UInt, _ bc: UInt, _ c: UInt, _ mc: UInt,
    _ pc: IPIntPC, _ d: UInt, _ e: UInt, _ instance: UInt, _ sp: UInt) {
  let saved = IPIntRegs.readCallee()
  let r = ipint_extern_memory_atomic_wait32(ipintCPointer(instance), ipintCPointer(sp))
  IPIntRegs.writeCallee(saved)
  become ipintAtomicWaitResult(a, b, mb, bc, c, mc, pc, d, e, r.first)
}

@_silgen_name("swift_ipint_atomic_memory_atomic_wait64")
@convention(preserve: "x19")
@inline(never)
func ipintAtomicMemoryAtomicWait64(_ a: UInt, _ b: UInt, _ mb: UInt, _ bc: UInt, _ c: UInt, _ mc: UInt,
    _ pc: IPIntPC, _ d: UInt, _ e: UInt) {
  let instance = IPIntRegs.instance()
  if _slowPath(!ipintAtomicWaitPrep(instance, mc, pc)) {
    IPIntFrame.setExceptionCode(IPINT_EXC_OUT_OF_BOUNDS_MEMORY_ACCESS)
    become ipintCheckDebuggerHookAndThrowTrap(a, b, mb, bc, c, mc, pc, d, e)
  }
  become ipintAtomicWait64Call(a, b, mb, bc, c, mc, pc, d, e, instance, IPIntRegs.sp())
}

@_silgen_name("swift_ipint_atomic_wait64_call")
@convention(preserve: "x19")
@inline(never)
func ipintAtomicWait64Call(_ a: UInt, _ b: UInt, _ mb: UInt, _ bc: UInt, _ c: UInt, _ mc: UInt,
    _ pc: IPIntPC, _ d: UInt, _ e: UInt, _ instance: UInt, _ sp: UInt) {
  let saved = IPIntRegs.readCallee()
  let r = ipint_extern_memory_atomic_wait64(ipintCPointer(instance), ipintCPointer(sp))
  IPIntRegs.writeCallee(saved)
  become ipintAtomicWaitResult(a, b, mb, bc, c, mc, pc, d, e, r.first)
}

@_silgen_name("swift_ipint_atomic_wait_result")
@convention(preserve: "x19")
@inline(never)
func ipintAtomicWaitResult(_ a: UInt, _ b: UInt, _ mb: UInt, _ bc: UInt, _ c: UInt, _ mc: UInt,
    _ pc: IPIntPC, _ d: UInt, _ e: UInt, _ result: UInt) {
  if _slowPath(Int32(truncatingIfNeeded: result) < 0) {
    IPIntFrame.setExceptionCode(IPINT_EXC_OUT_OF_BOUNDS_MEMORY_ACCESS)
    become ipintCheckDebuggerHookAndThrowTrap(a, b, mb, bc, c, mc, pc, d, e)
  }
  IPIntStack().drop(7)
#if IPINT_ATOMIC_NEG
  IPIntStack().setInt(0, UInt64(result) ^ 1)
#else
  IPIntStack().setInt(0, UInt64(result))
#endif
  let md = IPIntMetadata(mc)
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
    for op, name in ops():
        c = classify(name)
        if c is None:
            continue
        ported.append(name)
        out.append(handler(name, *c))
    open(OUT, 'w').write(license_header.SWIFT + '\n'.join(out))
    open(os.path.join(HERE, 'list-atomic.txt'), 'w').write(
        '# the 0xFE sub-opcodes reached in Swift (gen-atomic.py writes this; gen-table.py reads it)\n' + '\n'.join(ported) + '\n')
    print('%d of %d atomic sub-opcodes -> %s' % (len(ported), len(ops()), OUT))

if __name__ == '__main__':
    main()
