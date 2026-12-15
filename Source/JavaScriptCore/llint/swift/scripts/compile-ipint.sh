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

# compile-ipint.sh <out.o>: the Swift IPInt handlers (ipint/IPInt.swift) as their own object, with x9..x12 reserved
# (-ffixed-x9..x12 through the clang importer's target features): IPInt keeps state there across handlers (ws0 =
# the IPIntCallee on ARM64; InPlaceInterpreter64.asm _end reads it without reloading), and preserve_none would
# otherwise use them as scratch; the fork's value-stack sp copy fold (-aarch64-enable-value-stack-copy-fold) addresses a
# handler's pushes and pops from sp where it would copy sp through a GPR and back (VSF=0 leaves it off); x19 (the instance) made callee-saved by the become fork's
# -aarch64-preserve-none-keep-x19, so it is the allocator's last choice (and a use would spill, which the check below
# refuses: these handlers move sp and must stay frameless). Asserts in the object that no handler names x9..x12 or x19.
# -disable-llvm-merge-functions-pass: LLVM's function merging made a handler whose body equals another's (i32.store and
# f32.store, i64.store and f64.store) a `b` to the other, one more instruction and one more taken branch per dispatch.
set -euo pipefail
S=${SWIFT_LLINT_SRC:-$(cd "$(dirname "$0")/.." && pwd)}; OUT=$1; shift
N=${SWIFT_LLINT_TOOLCHAIN:?set SWIFT_LLINT_TOOLCHAIN to the swift-macosx-arm64 build of a toolchain with become / @convention(preserve:) / fp_lr_are_data}
SDK=${SWIFT_LLINT_SDK:-$(xcrun --sdk macosx --show-sdk-path)}
OD=/Applications/XcodeMeadowE.app/Contents/Developer/Toolchains/XcodeDefault.xctoolchain/usr/bin/llvm-objdump
MODDIR=$(dirname "$OUT")
VIEWS_OBJ=${SWIFT_IPINT_VIEWS_OBJ:-$MODDIR/SwiftIPIntViews.o}
rm -f $OUT $VIEWS_OBJ $MODDIR/SwiftIPIntViews.swiftmodule
COMMON_FLAGS=(-target arm64-apple-macos14 -sdk $SDK -enable-experimental-feature Embedded
  -enable-experimental-feature Lifetimes -strict-memory-safety -Werror StrictMemorySafety
  -enable-experimental-feature BecomeStatements -wmo -parse-as-library -O
  -Xcc -ffixed-x9 -Xcc -ffixed-x10 -Xcc -ffixed-x11 -Xcc -ffixed-x12 $([ "${VSF:-1}" = 0 ] || echo -Xllvm -aarch64-enable-value-stack-copy-fold)
  -Xfrontend -disable-llvm-merge-functions-pass
  -import-objc-header $S/SwiftLLIntBridge.h "$@")
VIEW_FILES=($S/ipint/IPIntViews.swift $S/ipint/IPIntSimdIntrinsics.swift)
# SwiftIPInt omits -enable-experimental-feature BuiltinModule so `import Builtin` / Builtin.* is compiler-rejected.
SWIFTC_FLAGS=("${COMMON_FLAGS[@]}" -module-name SwiftIPInt -I $MODDIR)
FILES=($S/ipint/IPInt.swift)
for f in I32 I64 Mem Control Div Float Call Conv Atomic GC Simd Exception Catch Entry WasmToJS JSPI Return; do
  [ -f $S/ipint/IPInt$f.swift ] && FILES+=($S/ipint/IPInt$f.swift)
done
# The IPInt's raw memory, code-pointer, and SIMD intrinsic operations are in IPIntViews.swift +
# IPIntSimdIntrinsics.swift (module SwiftIPIntViews), behind primitives that state their proof: one that cannot check
# an address it is given is @unsafe, so every caller writes `unsafe` and is counted. SwiftIPInt imports SwiftIPIntViews
# and compiles without BuiltinModule, so internal view helpers/fields/inits and Builtin.* are compiler-rejected outside
# SwiftIPIntViews. check-unsafe-boundary.py also enforces the @unsafe / @safe marks.
python3 $S/scripts/check-unsafe-boundary.py --views "${VIEW_FILES[@]}" --others "${FILES[@]}"
$N/bin/swiftc "${COMMON_FLAGS[@]}" -enable-experimental-feature BuiltinModule -Xfrontend -disable-sil-perf-optzns \
  -module-name SwiftIPIntViews -emit-module -emit-module-path $MODDIR/SwiftIPIntViews.swiftmodule \
  -c "${VIEW_FILES[@]}" -o $VIEWS_OBJ
$N/bin/swiftc "${SWIFTC_FLAGS[@]}" -c "${FILES[@]}" -o $OUT
# By symbol (the first function in the section shows as ltmp0 in a plain -d, which an earlier label-based check missed:
# local.get's windowed LEB used x19 and clobbered the instance). Both code sections: __text and __swift_ipint (the
# handlers the Wasm fault handler takes as IPInt code; a plain nm types those `S`, not `T`, so select by section).
NM=/Applications/XcodeMeadowE.app/Contents/Developer/Toolchains/XcodeDefault.xctoolchain/usr/bin/nm
SYMS=$($NM -m --defined-only $OUT | awk '$2=="(__TEXT,__text)"||$2=="(__TEXT,__swift_ipint)"{print $NF}' | grep -E '^_(swift_ipint_|enterWebAssemblySuspendingFunction$|pinballHandler(Fulfill|Reject)Function$|wasm_restore_frame_return$)' | tr '\n' ',' | sed 's/,$//')
[ -n "$SYMS" ] || { echo "refusing: no _swift_ipint_ symbols"; exit 3; }
INSECT=$($NM -m --defined-only $OUT | awk '$2=="(__TEXT,__swift_ipint)"{print $NF}' | grep -c '^_swift_ipint_' || true)
# A read of the instance (Builtin.readX19, the memory class) is allowed: `mov xN, x19`. Anything else naming x19 is not.
# U6 ip24: the call finish pieces write x10 (IPIntCallCallee) and x9 (IPIntCallFunctionSlot) for the asm's
# .ipint_call_common: `mov x10, xN` and the slot's `ldp x10, x9, [sp]` are allowed there; and
# _swift_ipint_call_throw_reloading_callee reloads x9 from the frame (`ldur x9, [xN, #-0x18]`, xN a copy of x29).
# U6 call class (IPIntCall.swift): the C-calling pieces save x9 before the call and restore it after (Builtin.readX9 /
# writeX9): `mov xN, x9` and `mov x9, xN` are allowed in the functions listed in X9_SAVERS, and nowhere else; those
# are ordinary functions (they call C), so they may also save and restore x19 on their own frame.
X9_SAVERS='^_swift_ipint_((call|call_indirect|call_ref|return_call|return_call_indirect|return_call_ref)(_prepare)?|call_finish|tail_call_finish|ref_func_call|table_get_call|table_set_call|memory_grow_call|table_get|table_set|call_throw|(throw|rethrow|throw_ref)(_call)?|atomic_memory_atomic_wait(32|64)|atomic_(notify|wait32|wait64)_call|gc_[a-z0-9_]+_call|struct_[a-z0-9_]+|array_(new|get|set|fill|copy|init)[a-z0-9_]*|ref_cast(_nullable)?|conv_[a-z0-9_]+_call|conv_(memory_init|memory_copy|memory_fill|table_init|table_copy|table_fill))$'
# R4a: the catch entries (IPIntCatch.swift) set x19 = the catching frame's instance (`ldr x19, [x29, #0x10]` or a
# `mov x19, xN`), and their C-calling pieces set x9 = the IPIntCallee after the call (`mov x9, xN`) and may save and
# restore x19 on their own frame; nothing else in them may name x9..x12 or x19.
CATCH='^_swift_ipint_(table_)?catch_(all_|ref_|allref_)?entry(_call)?$'
# R4b: the function entry's C-calling pieces (IPIntEntry.swift): swift_ipint_entry_call sets x9 = the IPIntCallee
# after its call (`mov x9, xN`); they are ordinary functions, so they may save x19 on their own frame and use it to
# keep an argument register across the C call (`mov x19, xN`; they read the instance from the frame, never from x19).
# The frameless entry pieces name none of x9..x12 / x19 beyond the instance read every function may make.
ENTRY='^_swift_ipint_entry_(call|stack_check_call|osr_call)$'
# R4c: the Wasm-to-JS wrapper's exit (IPIntWasmToJS.swift) sets x19 = the instance from the CodeBlock slot (an
# `ldr x19, [xN, #0x10]`, pre-indexed or not); nothing else in the wrapper names x19 beyond the instance read.
W2JEXIT='^_swift_ipint_wasm_to_js_exit$'
# R4f: JSPI's teleport (IPIntJSPI.swift) restores x19 from the VM entry frame's callee-save buffer (an `ldr x19` or
# `ldp` naming x19, from a GPR-addressed buffer); its entry only reads x19 (`mov xN, x19`, allowed everywhere).
# R4g: so do the pinball handlers' pieces that restore the evacuated code's callee saves (the enter pieces) and the
# handler's caller's (the return).
JSPITELEPORT='^_swift_ipint_(jspi_teleport|pinball_(fulfill_enter|reject_enter|return))$'
# R4e (IPIntReturn.swift): the call return location restores the caller's MC and instance from the group the call
# pushed (`ldp x25, x19, [xN]`) and sets x9 = the IPIntCallee (`mov x9, xN`); the tail call sets x19 = the target's
# instance from its pushed group (`ldp xN, x19, [xM, #imm]`) and x9 = the entry point (`mov x9, xN`);
# wasm_restore_frame_return sets x19 = the instance the restore frame saved (`ldr x19, [xN, #0x10]`, or paired with the
# return PC below it, `ldp x30, x19, [xN, #0x8]`). Each then
# reloads the memory registers from that instance (`ldr xN, [x19, #imm]`).
# R4g: the pinball handlers' C-calling pieces (IPIntJSPI.swift) are ordinary functions: they may save and restore x19
# on their own frame and keep a value of their own in it across the C call (`mov x19, xN`, loads based on it); they
# never read the instance from x19 (the IR check below).
PINBALLCALL='^_swift_ipint_pinball_(fulfill_init|reject_init|implant|unwind_implant|continue|stack_overflow|finish_reject|unwind)_call$'
RESUME='^_(swift_ipint_call_return_location|swift_ipint_tail_call_common|wasm_restore_frame_return)$'
bad=$($OD -d --no-show-raw-insn --disassemble-symbols=$SYMS $OUT | awk -v savers="$X9_SAVERS" -v catch="$CATCH" -v entry="$ENTRY" -v w2jexit="$W2JEXIT" -v jspitp="$JSPITELEPORT" -v resume="$RESUME" -v pinball="$PINBALLCALL" '/^[0-9a-f]+ <.*>:$/{f=$2; gsub(/[<>:]/,"",f); next} {sv = (f ~ savers); if ($0 ~ /mov[[:space:]]+x[0-9]+, x19$/) next; if (f ~ pinball && ($0 ~ /mov[[:space:]]+x19, x[0-9]+$/ || $0 ~ /(str|ldr|stp|ldp)[[:space:]]+x19, .*\[sp/ || $0 ~ /ldr[[:space:]]+x[0-9]+, \[x19(, #0x[0-9a-f]+)?\]$/)) next; if (f ~ w2jexit && $0 ~ /ldr[[:space:]]+x19, \[x[0-9]+, #0x10\]!?$/) next; if (f ~ resume && ($0 ~ /ldr[[:space:]]+x[0-9]+, \[x19, #0x[0-9a-f]+\]$/ || (f == "_swift_ipint_call_return_location" && ($0 ~ /ldp[[:space:]]+x25, x19, \[x[0-9]+\]$/ || $0 ~ /mov[[:space:]]+x9, x[0-9]+$/)) || (f == "_swift_ipint_tail_call_common" && ($0 ~ /ldp[[:space:]]+x[0-9]+, x19, \[x[0-9]+, #0x[0-9a-f]+\]$/ || $0 ~ /mov[[:space:]]+x9, x[0-9]+$/)) || (f == "_wasm_restore_frame_return" && ($0 ~ /ldr[[:space:]]+x19, \[x[0-9]+, #0x10\]$/ || $0 ~ /ldp[[:space:]]+x30, x19, \[x[0-9]+, #0x8\]$/)))) next; if (f ~ jspitp && $0 ~ /(ldr[[:space:]]+x19|ldp[[:space:]]+x19, x[0-9]+|ldp[[:space:]]+x[0-9]+, x19), \[x([0-9]|1[3-8])(, #-?0x[0-9a-f]+)?\]$/) next; if (f ~ catch && ($0 ~ /ldr[[:space:]]+x19, \[x[0-9]+, #0x10\]$/ || $0 ~ /mov[[:space:]]+x19, x[0-9]+$/ || $0 ~ /mov[[:space:]]+x9, x[0-9]+$/ || $0 ~ /(str|ldr|stp|ldp)[[:space:]]+x19, .*\[sp/)) next; if (f ~ entry && ((f == "_swift_ipint_entry_call" && $0 ~ /mov[[:space:]]+x9, x[0-9]+$/) || $0 ~ /mov[[:space:]]+x19, x[0-9]+$/ || $0 ~ /(str|ldr|stp|ldp)[[:space:]]+x19, .*\[sp/)) next; if (f == "_swift_ipint_call_throw_reloading_callee" && $0 ~ /ldur[[:space:]]+x9, \[x[0-9]+, #-0x18\]$/) next; if (f ~ /^_swift_ipint_(tail_)?call_finish$/ && ($0 ~ /mov[[:space:]]+x10, x[0-9]+$/ || $0 ~ /ldp[[:space:]]+x10, x9, \[sp\]/)) next; if (sv && ($0 ~ /mov[[:space:]]+x[0-9]+, x9$/ || $0 ~ /mov[[:space:]]+x9, x[0-9]+$/ || $0 ~ /(str|ldr|stp|ldp)[[:space:]]+x19, .*\[sp/ || $0 ~ /ldr[[:space:]]+x[0-9]+, \[x9, #0x38\]$/)) next; print}' | grep -cE '[[:space:],\[](x9|w9|x1[0-2]|w1[0-2]|x19|w19)\b' || true)
echo "checked: $SYMS"
echo "checked in __swift_ipint: $INSECT"
echo "ipint handlers naming x9..x12 / x19: $bad"
[ "$bad" = 0 ] || { echo "refusing: an IPInt handler uses a register IPInt keeps"; exit 3; }
# v8..v15 (d8..d15) are callee-saved for the IPInt's caller, and the IPInt never names them: preserve_none lets the
# allocator use them (R4b's first entry used q8 as a temporary). Only the throw / catch pieces may, to copy them to and
# from the VM entry frame's callee-save buffer (Builtin.storeD8ToD15 / loadD8ToD15; R4c: the Wasm-to-JS wrapper's throw;
# R4f: JSPI's entry, which captures them, and its teleport, which restores them).
# R4g: the pinball handlers' entries (which capture them), their enter pieces and return (which restore them) and the
# rejection's throw (which copies them to the sentinel's buffer).
D8SAVERS='^_(swift_ipint_((table_)?catch_(all_|ref_|allref_)?entry|throw|throw_ref|rethrow|wasm_to_js_throw|jspi_teleport|pinball_(fulfill_enter|reject_enter|return|unwind_throw))|enterWebAssemblySuspendingFunction|pinballHandler(Fulfill|Reject)Function)$'
vbad=$($OD -d --no-show-raw-insn --disassemble-symbols=$SYMS $OUT | awk -v ok="$D8SAVERS" '/^[0-9a-f]+ <.*>:$/{f=$2; gsub(/[<>:]/,"",f); next} f !~ ok && /[[:space:],\[\{]([qdsvbh](8|9|1[0-5]))([.,\]\}]|$)/{print f, $0}' | wc -l | tr -d ' ')
echo "ipint handlers naming v8..v15: $vbad"
[ "$vbad" = 0 ] || { echo "refusing: an IPInt handler uses a callee-saved vector register"; exit 3; }
# Frameless handlers run with sp = the Wasm value stack, so an LLVM stack alloca (`sub sp, sp, #imm`) in any
# non-(_call|_prepare) symbol corrupts stack slot addressing (caught f64x2.pmin / pmax in ip26's first build).
allocas=$($OD -d --no-show-raw-insn --disassemble-symbols=$SYMS $OUT | awk '/^[0-9a-f]+ <.*>:$/{f=$2; gsub(/[<>:]/,"",f); next} f !~ /_(call|prepare)$/ && /sub[[:space:]]+sp, sp, #/{print f, $0}' | wc -l | tr -d ' ')
echo "ipint frameless handlers with sub sp alloca: $allocas"
[ "$allocas" = 0 ] || { echo "refusing: a frameless IPInt handler allocated stack space on sp"; exit 3; }
# x19 in the ordinary (C-calling) pieces. x19 is callee-saved there, so the allocator may keep a value of the function's
# own in it (across the C call, say), and Builtin.readX19 / IPIntRegs.instance() then reads that value, not the
# instance (R4b's first entry did, in swift_ipint_entry_stack_check_call: wrong code, no diagnostic). These pieces read
# the instance from the frame's CodeBlock slot or take it as an argument. Checked on the optimized IR, where the read
# is a llvm.read_register of x19 wherever it lands after inlining: a function with a call that is not a become
# (musttail), an intrinsic or a call to another handler (preserve_none: a become of a never-returning piece, as with
# IPINT_ENTRY_NEG3, is a plain call) must not read x19. The object check below adds, for the entry's C-calling pieces, that no
# `mov xN, x19` precedes the function's first write of x19 (the allocator's own uses come after it saved and set x19).
IR=$(mktemp -t ipint-ll)
$N/bin/swiftc "${SWIFTC_FLAGS[@]}" -emit-ir "${FILES[@]}" -o $IR
X19MD=$(grep -E '^![0-9]+ = !\{!"x19"\}' $IR | cut -d' ' -f1 || true)
x19ir=$(awk -v m="metadata ${X19MD:-!none})" '/^define /{f=$0; sub(/\(.*/,"",f); sub(/.*@/,"",f); c=0; r=0; next}
  f != "" && / call / && !/musttail/ && !/@llvm\./ && !/preserve_nonecc/ {c=1}
  f != "" && /read_register/ && index($0, m) {r++}
  /^}/{if (f ~ /^swift_ipint_/ && c && r) print f; f=""}' $IR)
rm -f $IR
echo "ipint ordinary functions reading x19 (IR): $(echo -n "$x19ir" | grep -c . || true) ${x19ir//$'\n'/ }"
[ -z "$x19ir" ] || { echo "refusing: an ordinary IPInt function reads x19 (Builtin.readX19); read the instance from the frame"; exit 3; }
x19obj=$($OD -d --no-show-raw-insn --disassemble-symbols=$SYMS $OUT | awk -v entry="$ENTRY" '/^[0-9a-f]+ <.*>:$/{f=$2; gsub(/[<>:]/,"",f); w=0; next}
  f ~ entry && /(mov|ldr|ldp)[[:space:]]+x19,|ldp[[:space:]]+x[0-9]+, x19,/ {w=1}
  f ~ entry && !w && /mov[[:space:]]+x[0-9]+, x19$/ {print f, $0}')
echo "ipint entry C-calling pieces reading x19 before writing it: $(echo -n "$x19obj" | grep -c . || true)"
[ -z "$x19obj" ] || { echo "$x19obj"; echo "refusing: an entry C-calling piece reads the incoming x19"; exit 3; }
