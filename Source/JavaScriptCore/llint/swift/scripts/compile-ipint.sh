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
# otherwise use them as scratch; VSF=1: the fork's value-stack sp copy fold (-aarch64-enable-value-stack-copy-fold); x19 (the instance) made callee-saved by the become fork's
# -aarch64-preserve-none-keep-x19, so it is the allocator's last choice (and a use would spill, which the check below
# refuses: these handlers move sp and must stay frameless). Asserts in the object that no handler names x9..x12 or x19.
set -euo pipefail
S=${SWIFT_LLINT_SRC:-$(cd "$(dirname "$0")/.." && pwd)}; OUT=$1; shift
N=${SWIFT_LLINT_TOOLCHAIN:?set SWIFT_LLINT_TOOLCHAIN to the swift-macosx-arm64 build of a toolchain with become / @convention(preserve:) / fp_lr_are_data}
SDK=${SWIFT_LLINT_SDK:-$(xcrun --sdk macosx --show-sdk-path)}
OD=/Applications/XcodeMeadowE.app/Contents/Developer/Toolchains/XcodeDefault.xctoolchain/usr/bin/llvm-objdump
rm -f $OUT
$N/bin/swiftc -target arm64-apple-macos14 -sdk $SDK -enable-experimental-feature Embedded \
  -enable-experimental-feature Lifetimes -strict-memory-safety -Werror StrictMemorySafety \
  -enable-experimental-feature BecomeStatements -enable-experimental-feature BuiltinModule -wmo -parse-as-library -O -module-name SwiftIPInt \
  -Xcc -ffixed-x9 -Xcc -ffixed-x10 -Xcc -ffixed-x11 -Xcc -ffixed-x12 ${VSF:+-Xllvm -aarch64-enable-value-stack-copy-fold} \
  -import-objc-header $S/SwiftLLIntBridge.h "$@" -c $S/ipint/IPInt.swift $([ -f $S/ipint/IPIntViews.swift ] && echo $S/ipint/IPIntViews.swift) $([ -f $S/ipint/IPIntI32.swift ] && echo $S/ipint/IPIntI32.swift) $([ -f $S/ipint/IPIntI64.swift ] && echo $S/ipint/IPIntI64.swift) $([ -f $S/ipint/IPIntMem.swift ] && echo $S/ipint/IPIntMem.swift) $([ -f $S/ipint/IPIntControl.swift ] && echo $S/ipint/IPIntControl.swift) $([ -f $S/ipint/IPIntDiv.swift ] && echo $S/ipint/IPIntDiv.swift) $([ -f $S/ipint/IPIntFloat.swift ] && echo $S/ipint/IPIntFloat.swift) $([ -f $S/ipint/IPIntCall.swift ] && echo $S/ipint/IPIntCall.swift) $([ -f $S/ipint/IPIntConv.swift ] && echo $S/ipint/IPIntConv.swift) $([ -f $S/ipint/IPIntAtomic.swift ] && echo $S/ipint/IPIntAtomic.swift) $([ -f $S/ipint/IPIntGC.swift ] && echo $S/ipint/IPIntGC.swift) $([ -f $S/ipint/IPIntSimd.swift ] && echo $S/ipint/IPIntSimd.swift) $([ -f $S/ipint/IPIntException.swift ] && echo $S/ipint/IPIntException.swift) $([ -f $S/ipint/IPIntCatch.swift ] && echo $S/ipint/IPIntCatch.swift) -o $OUT
# By symbol (the first function in the section shows as ltmp0 in a plain -d, which an earlier label-based check missed:
# local.get's windowed LEB used x19 and clobbered the instance). Both code sections: __text and __swift_ipint (the
# handlers the Wasm fault handler takes as IPInt code; a plain nm types those `S`, not `T`, so select by section).
NM=/Applications/XcodeMeadowE.app/Contents/Developer/Toolchains/XcodeDefault.xctoolchain/usr/bin/nm
SYMS=$($NM -m --defined-only $OUT | awk '$2=="(__TEXT,__text)"||$2=="(__TEXT,__swift_ipint)"{print $NF}' | grep '^_swift_ipint_' | tr '\n' ',' | sed 's/,$//')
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
bad=$($OD -d --no-show-raw-insn --disassemble-symbols=$SYMS $OUT | awk -v savers="$X9_SAVERS" -v catch="$CATCH" '/^[0-9a-f]+ <.*>:$/{f=$2; gsub(/[<>:]/,"",f); next} {sv = (f ~ savers); if ($0 ~ /mov[[:space:]]+x[0-9]+, x19$/) next; if (f ~ catch && ($0 ~ /ldr[[:space:]]+x19, \[x[0-9]+, #0x10\]$/ || $0 ~ /mov[[:space:]]+x19, x[0-9]+$/ || $0 ~ /mov[[:space:]]+x9, x[0-9]+$/ || $0 ~ /(str|ldr|stp|ldp)[[:space:]]+x19, .*\[sp/)) next; if (f == "_swift_ipint_call_throw_reloading_callee" && $0 ~ /ldur[[:space:]]+x9, \[x[0-9]+, #-0x18\]$/) next; if (f ~ /^_swift_ipint_(tail_)?call_finish$/ && ($0 ~ /mov[[:space:]]+x10, x[0-9]+$/ || $0 ~ /ldp[[:space:]]+x10, x9, \[sp\]/)) next; if (sv && ($0 ~ /mov[[:space:]]+x[0-9]+, x9$/ || $0 ~ /mov[[:space:]]+x9, x[0-9]+$/ || $0 ~ /(str|ldr|stp|ldp)[[:space:]]+x19, .*\[sp/ || $0 ~ /ldr[[:space:]]+x[0-9]+, \[x9, #0x38\]$/)) next; print}' | grep -cE '[[:space:],\[](x9|w9|x1[0-2]|w1[0-2]|x19|w19)\b' || true)
echo "checked: $SYMS"
echo "checked in __swift_ipint: $INSECT"
echo "ipint handlers naming x9..x12 / x19: $bad"
[ "$bad" = 0 ] || { echo "refusing: an IPInt handler uses a register IPInt keeps"; exit 3; }
# Frameless handlers run with sp = the Wasm value stack, so an LLVM stack alloca (`sub sp, sp, #imm`) in any
# non-(_call|_prepare) symbol corrupts stack slot addressing (caught f64x2.pmin / pmax in ip26's first build).
allocas=$($OD -d --no-show-raw-insn --disassemble-symbols=$SYMS $OUT | awk '/^[0-9a-f]+ <.*>:$/{f=$2; gsub(/[<>:]/,"",f); next} f !~ /_(call|prepare)$/ && /sub[[:space:]]+sp, sp, #/{print f, $0}' | wc -l | tr -d ' ')
echo "ipint frameless handlers with sub sp alloca: $allocas"
[ "$allocas" = 0 ] || { echo "refusing: a frameless IPInt handler allocated stack space on sp"; exit 3; }
