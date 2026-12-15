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

# build-swift-llint.sh <outdir> <label> [extra swiftc flags for the LLInt module]
#
# Builds the Swift LLInt and IPInt into one relocatable object, <outdir>/<label>.o, ready to link into
# JavaScriptCore in place of the asm handlers listed in SwiftLLIntCompiledOut.txt. Steps:
#   1. scripts/generate-entries.py regenerates generated/ (the width entries, return locations, opcode-map entries)
#      and prints the opcode lists LLIntData.cpp uses, into <outdir>/<label>-entries.txt;
#   2. the LLInt module (compile-llint.sh), checked: frameless handlers, no d8..d15, frame records, and the handler
#      section the sampling profiler reads like the asm LLInt's range (check-handler-section.py);
#   3. the return stub (compile-retstub.sh) and, unless SWIFT_LLINT_IPINT=0, the IPInt module, checked: the memory
#      handlers' section the Wasm fault handler takes as IPInt code (check-ipint-section.py), and its dispatch table;
#   4. SwiftLLIntShims.s;
#   5. ld -r, then nmedit so only _swift_llint_* / _swift_ipint_* / _vmEntry* / _g_swiftLLIntDefaultOn /
#      _enterWebAssemblySuspendingFunction / _pinballHandler{Fulfill,Reject}Function / _wasm_restore_frame_return /
#      _sanitizeStackForVMImpl stay
#      external
#      (the Embedded Swift runtime symbols must not collide with JavaScriptCore's own Swift).
# Environment: SWIFT_LLINT_TOOLCHAIN (see compile-llint.sh); SWIFT_LLINT_IPINT=0 leaves the IPInt out;
# SWIFT_LLINT_GENERATE=0 skips step 1 and uses the checked-in generated/ (the Xcode build phase: a build writes
# nothing into the source tree); SWIFT_LLINT_IF_CHANGED=1 does nothing when <outdir>/<label>.o was built from the
# same sources, flags and toolchain (<label>.stamp).
set -euo pipefail
S=$(cd "$(dirname "$0")/.." && pwd); OUTD=$1; L=$2; shift 2
TC=$(dirname "$(xcrun -f clang)")
mkdir -p "$OUTD"
if [ "${SWIFT_LLINT_IF_CHANGED:-0}" = 1 ]; then
  STAMP=$( (cd $S && find . -type f \( -name '*.swift' -o -name '*.s' -o -name '*.h' -o -name '*.c' -o -name '*.inc' \
      -o -name '*.py' -o -name '*.sh' -o -name '*.txt' \) | LC_ALL=C sort | xargs shasum;
      echo "$* ${SWIFT_LLINT_TOOLCHAIN:-} ${SWIFT_LLINT_IPINT:-1} $TC") | shasum | cut -d' ' -f1)
  if [ -f "$OUTD/$L.o" ] && [ "$(cat "$OUTD/$L.stamp" 2>/dev/null)" = "$STAMP" ]; then echo "$OUTD/$L.o is up to date"; exit 0; fi
fi
if [ "${SWIFT_LLINT_GENERATE:-1}" = 1 ]; then python3 $S/scripts/generate-entries.py > $OUTD/$L-entries.txt; fi
SWIFT_LLINT_VIEWS_OBJ=$OUTD/$L-views.o bash $S/scripts/compile-llint.sh $OUTD/$L-main.o -c "$@"
bash $S/scripts/check-frameless.sh $OUTD/$L-main.o
python3 $S/scripts/check-fpcsr.py $OUTD/$L-main.o
python3 $S/scripts/check-frame-record.py $OUTD/$L-main.o
python3 $S/scripts/check-handler-section.py $OUTD/$L-main.o
OBJS="$OUTD/$L-main.o $OUTD/$L-views.o"
bash $S/scripts/compile-retstub.sh $OUTD/$L-retstub.o; OBJS="$OBJS $OUTD/$L-retstub.o"
if [ "${SWIFT_LLINT_IPINT:-1}" = 1 ]; then
  SWIFT_IPINT_VIEWS_OBJ=$OUTD/$L-ipintviews.o bash $S/scripts/compile-ipint.sh $OUTD/$L-ipint.o ${IPINT_FLAGS:-}
  OBJS="$OBJS $OUTD/$L-ipint.o $OUTD/$L-ipintviews.o"
  python3 $S/scripts/check-ipint-section.py $OUTD/$L-ipint.o
  $TC/clang -target arm64-apple-macos14 -O2 -c $S/ipint/IPIntTable.c -o $OUTD/$L-ipinttable.o; OBJS="$OBJS $OUTD/$L-ipinttable.o"
fi
$TC/clang -target arm64-apple-macos14 -x assembler-with-cpp -I$S ${SHIMS_FLAGS:-} -c $S/SwiftLLIntShims.s -o $OUTD/$L-shims.o
$TC/ld -r -keep_private_externs $OBJS $OUTD/$L-shims.o -o $OUTD/$L.o
$TC/nm -g $OUTD/$L.o | awk '/ [TSD] (_swift_llint_|_swift_ipint_|_vmEntry|_g_swiftLLIntDefaultOn|_enterWebAssemblySuspendingFunction$|_pinballHandlerFulfillFunction$|_pinballHandlerRejectFunction$|_wasm_restore_frame_return$|_sanitizeStackForVMImpl$)/ {print $3}' > $OUTD/$L.exports
$TC/nmedit -s $OUTD/$L.exports $OUTD/$L.o
if [ -n "${STAMP:-}" ]; then echo "$STAMP" > "$OUTD/$L.stamp"; fi
echo "built $OUTD/$L.o"
