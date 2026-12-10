/*
 * Copyright (C) 2026 Apple Inc. All rights reserved.
 *
 * Redistribution and use in source and binary forms, with or without
 * modification, are permitted provided that the following conditions
 * are met:
 * 1. Redistributions of source code must retain the above copyright
 *    notice, this list of conditions and the following disclaimer.
 * 2. Redistributions in binary form must reproduce the above copyright
 *    notice, this list of conditions and the following disclaimer in the
 *    documentation and/or other materials provided with the distribution.
 *
 * THIS SOFTWARE IS PROVIDED BY APPLE INC. AND ITS CONTRIBUTORS ``AS IS''
 * AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO,
 * THE IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR
 * PURPOSE ARE DISCLAIMED. IN NO EVENT SHALL APPLE INC. OR ITS CONTRIBUTORS
 * BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR
 * CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF
 * SUBSTITUTE GOODS OR SERVICES; LOSS OF USE, DATA, OR PROFITS; OR BUSINESS
 * INTERRUPTION) HOWEVER CAUSED AND ON ANY THEORY OF LIABILITY, WHETHER IN
 * CONTRACT, STRICT LIABILITY, OR TORT (INCLUDING NEGLIGENCE OR OTHERWISE)
 * ARISING IN ANY WAY OUT OF THE USE OF THIS SOFTWARE, EVEN IF ADVISED OF
 * THE POSSIBILITY OF SUCH DAMAGE.
 */

// Boundary shims between the asm LLInt (PC in x4, cfr in x29) and the Swift
// handlers (preserve_none: x20 PC, x21 cfr, x22 Swift dispatch table; x25-x28
// as the asm; needs the frame contract that saves x19-x28). See ../DESIGN.md.
        .text
        .p2align 2

// the call-site names whose call tail goes to a Swift return location (generated/ReturnLocationFlags.inc: a label Lp14_<name>).
#include "generated/ReturnLocationFlags.inc"

#ifdef LLINT_COUNT
// Counting build (Count.c): g_swiftLLIntCountEvents[kind][opcode at x26+x4]++,
// kind 0 entry, 1 exit, 2 handback. Uses x16, x17 only.
.macro COUNT_EVENT kind
        ldrb    w16, [x26, x4]
        adrp    x17, _g_swiftLLIntCountEvents@PAGE
        add     x17, x17, _g_swiftLLIntCountEvents@PAGEOFF
        add     x17, x17, #(\kind * 2048)
        add     x17, x17, x16, lsl #3
        ldr     x16, [x17]
        add     x16, x16, #1
        str     x16, [x17]
.endm
#endif

// Entry: the opcode map holds these for the opcodes written in Swift. Besides
// the asm's PC and cfr, the entry loads the pins the Swift handlers keep for
// as long as they run: x23 = the frame's CodeBlock, x24 = its
// UnlinkedCodeBlock (CodeBlock+56). Every path from the asm into Swift comes
// through here, so a Swift handler may rely on them.
// the entries are Swift (scripts/generate-entries.py, generated/OpcodeMapEntries.swift); the SWIFT_ENTRY lines stay as the list the
// generator reads, and expand to nothing. (LLINT_COUNT's entry event went with the asm.)
.macro SWIFT_ENTRY name
.endm
        SWIFT_ENTRY op_mov
        SWIFT_ENTRY op_add
        SWIFT_ENTRY op_jless
        SWIFT_ENTRY op_loop_hint
        SWIFT_ENTRY op_check_traps

// Exit and handback: Swift in a normal build (interpreter/ArithmeticAndBranches.swift llintExit / llintAsm); the asm
// below is the counting build's (it counts each with COUNT_EVENT).
#ifdef LLINT_COUNT
// Exit: the Swift table holds this for every opcode still written in asm, and a
// Swift handler tail-calls it to leave a rare path to the asm handler of the
// same instruction. It restores the asm's PC register and dispatches through
// g_swiftLLIntAsmTable, the opcode map as llint_entry filled it (the real map
// sends the Swift opcodes back to their entry shims).
        .globl _swift_llint_exit
        .private_extern _swift_llint_exit
#ifndef LLINT_COUNT
        .globl _swift_llint_handback
        .private_extern _swift_llint_handback
_swift_llint_handback:
#endif
_swift_llint_exit:
        mov     x4, x0
#ifdef LLINT_COUNT
        COUNT_EVENT 1
#endif
Lswift_llint_exit_dispatch:
        ldrb    w16, [x26, x4]
        adrp    x17, _g_swiftLLIntAsmTable@PAGE
        add     x17, x17, _g_swiftLLIntAsmTable@PAGEOFF
        ldr     x16, [x17, x16, lsl #3]
        br      x16

// Handback: a Swift handler leaves a rare path of its own instruction to the
// asm handler of that instruction (llintAsm in interpreter/ArithmeticAndBranches.swift). In a normal
// build, a second label on swift_llint_exit (the same code); in a counting
// build, a separate entry so that the two can be told apart.
#ifdef LLINT_COUNT
        .globl _swift_llint_handback
        .private_extern _swift_llint_handback
_swift_llint_handback:
        mov     x4, x0
        COUNT_EVENT 2
        b       Lswift_llint_exit_dispatch
#endif

#endif

#ifndef LLINT_COUNT
// The counting build's installer (Count.c); a no-op here, in Swift (the frame files (interpreter/Frames.swift and siblings)).
#else
// Counting stubs for the asm arm (Count.c): 768 of 8 bytes, index
// width*256 + opcode, each loads its index and joins the common part, which
// counts the pair (x19 = previous index, this index), sets x19 and continues
// at the original handler. Only x16, x17 and x19 are touched.
        .globl _swift_llint_count_stubs
        .private_extern _swift_llint_count_stubs
        .p2align 3
_swift_llint_count_stubs:
        .set    cnt_i, 0
        .rept   768
        movz    x16, #cnt_i
        b       Lswift_llint_count_common
        .set    cnt_i, cnt_i + 1
        .endr
Lswift_llint_count_common:
        and     x19, x19, #0x3ff
        add     x17, x16, x19, lsl #10
        adrp    x19, _g_swiftLLIntCountPairs@PAGE
        add     x19, x19, _g_swiftLLIntCountPairs@PAGEOFF
        add     x17, x19, x17, lsl #3
        ldr     x19, [x17]
        add     x19, x19, #1
        str     x19, [x17]
        mov     x19, x16
        adrp    x17, _g_swiftLLIntCountOrig@PAGE
        add     x17, x17, _g_swiftLLIntCountOrig@PAGEOFF
        ldr     x17, [x17, x16, lsl #3]
        br      x17
#endif

// Throw (swift_llint_throw) is Swift (interpreter/ArithmeticAndBranches.swift llintThrow).

// Real posix_memalign / free implementations of Embedded Swift's __swift_allocate / __swift_deallocate:
// JavaScriptCore on swift-experiments-main includes Swift code (e.g. UniqueArray in the JSON parser)
// whose _swift_slowAlloc calls resolve to Embedded Swift's runtime in Handlers.o.
        .globl __swift_allocate
        .private_extern __swift_allocate
        .p2align 2
__swift_allocate:
        stp     x29, x30, [sp, #-0x20]!
        mov     x29, sp
        cmp     x0, #8
        mov     w8, #8
        csel    x8, x8, x0, lo
        cmp     x1, #0
        csinc   x2, x1, xzr, ne
        mov     x1, x8
        add     x0, sp, #0x18
        str     xzr, [sp, #0x18]
        bl      _posix_memalign
        ldr     x0, [sp, #0x18]
        ldp     x29, x30, [sp], #0x20
        ret

        .globl __swift_deallocate
        .private_extern __swift_deallocate
        .p2align 2
__swift_deallocate:
        b       _free

.macro TRAP_STUB name
        .globl \name
        .private_extern \name
\name:
        brk     #0xc471
.endm
        TRAP_STUB __swift_typedAllocate
        TRAP_STUB __swift_typedDeallocate

// ---------------------------------------------------------------------------
// the frame-shaping tails. Swift cannot write sp, x29 or x30; these do
// exactly that part and nothing else. They rely on x29 == cfr at a handler
// boundary (the Swift handlers are frameless there, or have popped their frame
// record before the tail call).

// op_ret's tail (swift_llint_ret_tail) is Swift (the frame files (interpreter/Frames.swift and siblings) llintRetTail + interpreter/RetStub.swift).

// The call tails (SWIFT_CALL_TAIL / SWIFT_CALL_TAIL_LINKINFO: the registers the asm's call leaves, sp = the callee
// frame + 16, then the call site) are Swift (the frame files (interpreter/Frames.swift and siblings) callTailMonomorphicTarget / callTailLinkInfoTarget).

// Entry shims for the first opcodes.
        SWIFT_ENTRY op_ret
        SWIFT_ENTRY op_call
        SWIFT_ENTRY op_call_ignore_result


        SWIFT_ENTRY op_sub
        SWIFT_ENTRY op_mul
        SWIFT_ENTRY op_inc
        SWIFT_ENTRY op_dec
        SWIFT_ENTRY op_jmp
        SWIFT_ENTRY op_jtrue
        SWIFT_ENTRY op_jfalse
        SWIFT_ENTRY op_jlesseq
        SWIFT_ENTRY op_jgreater
        SWIFT_ENTRY op_jgreatereq
        SWIFT_ENTRY op_jnless
        SWIFT_ENTRY op_jnlesseq
        SWIFT_ENTRY op_jngreater
        SWIFT_ENTRY op_jngreatereq
        SWIFT_ENTRY op_enter
        SWIFT_ENTRY op_get_by_id
        SWIFT_ENTRY op_put_by_id
        SWIFT_ENTRY op_get_by_val
        SWIFT_ENTRY op_resolve_scope
        SWIFT_ENTRY op_get_from_scope


        SWIFT_ENTRY op_bitand
        SWIFT_ENTRY op_bitor
        SWIFT_ENTRY op_bitxor
        SWIFT_ENTRY op_lshift
        SWIFT_ENTRY op_rshift
        SWIFT_ENTRY op_urshift
        SWIFT_ENTRY op_unsigned
        SWIFT_ENTRY op_to_this
        SWIFT_ENTRY op_mod
        SWIFT_ENTRY op_to_numeric
        SWIFT_ENTRY op_eq
        SWIFT_ENTRY op_neq
        SWIFT_ENTRY op_stricteq
        SWIFT_ENTRY op_nstricteq
        SWIFT_ENTRY op_jstricteq
        SWIFT_ENTRY op_jnstricteq
        SWIFT_ENTRY op_jeq
        SWIFT_ENTRY op_jneq
        SWIFT_ENTRY op_jeq_null
        SWIFT_ENTRY op_jneq_null
        SWIFT_ENTRY op_jundefined_or_null
        SWIFT_ENTRY op_jnundefined_or_null
        SWIFT_ENTRY op_get_length
        SWIFT_ENTRY op_put_by_val
        SWIFT_ENTRY op_div
        SWIFT_ENTRY op_put_to_scope
// the slow-path-only opcodes.
        SWIFT_ENTRY op_new_object
        SWIFT_ENTRY op_create_lexical_environment
        SWIFT_ENTRY op_in_by_val
        SWIFT_ENTRY op_switch_string
// the wide entry shims (the asm wide16/wide32 maps hold these for
// the opcodes with Swift wide handlers), generated by scripts/generate-entries.py.
// The varargs calls (SWIFT_VARARGS, doCallVarargs) are Swift (the frame files (interpreter/Frames.swift and siblings) varargsSlowCall,
// scripts/generate-entries.py varargs_pieces).
// The op_call_direct_eval call tail (SWIFT_CALL_EVAL_TAIL) is Swift (interpreter/EnumeratorsAndIterators.swift).
#include "generated/HandlerWideShims.inc"
// The wide handbacks: Swift in a normal build (the frame files (interpreter/Frames.swift and siblings)); the counting build's here.
#ifdef LLINT_COUNT
// hand a wide instruction back to the asm's wide handler of the same
// instruction (pc at the prefix, as the asm's own prefix handler leaves it),
// through the copy of the asm's wide map taken before the install.
.macro SWIFT_HANDBACK_WIDE w, t
        .globl _swift_llint_handback_\w
        .private_extern _swift_llint_handback_\w
_swift_llint_handback_\w:
        mov     x4, x0
#ifdef LLINT_COUNT
        COUNT_EVENT 2
#endif
        add     x16, x26, x4
        ldrb    w16, [x16, #1]
        adrp    x17, _g_swiftLLIntAsmTable\t@PAGE
        add     x17, x17, _g_swiftLLIntAsmTable\t@PAGEOFF
        ldr     x16, [x17, x16, lsl #3]
        br      x16
.endm
        SWIFT_HANDBACK_WIDE wide16, Wide16
        SWIFT_HANDBACK_WIDE wide32, Wide32
#endif

// The op_tail_call tails (swift_llint_tail_call_tail / _copy) are Swift (interpreter/TailCallsAndValueOps.swift).

// the build-time default of --useSwiftLLIntHandlers (LLIntData.cpp
// swiftHandlersDefaultOn): 1 when assembled with -DLLINT_DEFAULT_ON
// (build-swift-arm.sh with WK_SWIFT_LLINT_DEFAULT_ON=1), the 'Swift by default'
// build; 0 otherwise.
        .section __TEXT,__const
        .globl _g_swiftLLIntDefaultOn
        .private_extern _g_swiftLLIntDefaultOn
_g_swiftLLIntDefaultOn:
#ifdef LLINT_DEFAULT_ON
        .byte 1
#else
        .byte 0
#endif

// The op_loop_hint OSR-entry stub (swift_llint_loop_osr_tail) is Swift
// (interpreter/ReturnLocations.swift llintEnterJITAtLoop: Builtin.writeStackPointer, then become).
// Back to __TEXT,__text, aligned: the removed stub's `.text` / `.p2align 2` was what ended the __const byte above.
// Without them everything below was assembled into __TEXT,__const one byte off alignment, and an
// entry reached there faulted on instruction fetch.
        .text
        .p2align 2

// The op_catch entry (SWIFT_CATCH_ENTRY: the frame half of llint_op_catch) is Swift
// (the frame files (interpreter/Frames.swift and siblings) llintCatchEntry), with the become fork's writeX19 / loadD8ToD15 (register 93 ask 1).
#include "generated/OpcodeWideShims.inc"

// The call sites (SWIFT_CALLSITE: blr x5, then the Swift return entry) are Swift
// (scripts/generate-entries.py call_site_entry, the become fork's Builtin.callReturningTo).
// a return entry without a call site, for the getter / setter OSR-exit return points (the map's
// <op>_return_location; only frames DFG OSR exit reifies return there). The frame half as SWIFT_CALLSITE's.
// the OSR return points' entries are Swift (scripts/generate-entries.py p15_retentry); nothing is left here.
.macro SWIFT_RETENTRY name
.endm
#include "generated/ReturnLocationShims.inc"

// Test only: the trap a -DSWIFT_LLINT_RETURN_LOCATION_NEG=1 build installs as the map's return locations
// (LLIntSwiftReturnLocations.h).
        .globl _swift_llint_return_location_neg_trap
        .private_extern _swift_llint_return_location_neg_trap
_swift_llint_return_location_neg_trap:
        brk     #0x1414
