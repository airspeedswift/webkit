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

# compile-retstub.sh <out.o>: interpreter/RetStub.swift as its own object (see the file), asserting the stub is exactly `ret`.
set -euo pipefail
S=${SWIFT_LLINT_SRC:-$(cd "$(dirname "$0")/.." && pwd)}; OUT=$1; shift
N=${SWIFT_LLINT_TOOLCHAIN:?set SWIFT_LLINT_TOOLCHAIN to the swift-macosx-arm64 build of a toolchain with become / @convention(preserve:) / fp_lr_are_data}
SDK=${SWIFT_LLINT_SDK:-$(xcrun --sdk macosx --show-sdk-path)}
OD=/Applications/XcodeMeadowE.app/Contents/Developer/Toolchains/XcodeDefault.xctoolchain/usr/bin/llvm-objdump
rm -f $OUT
$N/bin/swiftc -target arm64-apple-macos14 -sdk $SDK -enable-experimental-feature Embedded \
  -enable-experimental-feature Lifetimes -strict-memory-safety -Werror StrictMemorySafety \
  -enable-experimental-feature BecomeStatements -wmo -parse-as-library -O -module-name SwiftLLIntRetStub \
  "$@" -c $S/interpreter/RetStub.swift -o $OUT
body=$($OD -d --no-show-raw-insn --disassemble-symbols=_swift_llint_ret_stub $OUT | grep -E '^\s+[0-9a-f]+:' | awk '{$1=""; print}' | tr -s ' ' | sed 's/^ //')
echo "stub: $body"
[ "$body" = "ret" ] || { echo "refusing: the return stub is not a bare ret"; exit 3; }
wbody=$($OD -d --no-show-raw-insn --disassemble-symbols=_swift_ipint_wasm_ret_stub $OUT | grep -E '^\s+[0-9a-f]+:' | awk '{$1=""; print}' | tr -s ' ' | sed 's/^ //')
echo "wasm stub: $wbody"
[ "$wbody" = "ret" ] || { echo "refusing: the IPInt's Wasm return stub is not a bare ret"; exit 3; }
jbody=$($OD -d --no-show-raw-insn --disassemble-symbols=_swift_ipint_jspi_ret_stub $OUT | grep -E '^\s+[0-9a-f]+:' | awk '{$1=""; print}' | tr -s ' ' | sed 's/^ //')
echo "jspi stub: $jbody"
[ "$jbody" = "ret" ] || { echo "refusing: JSPI's return stub is not a bare ret"; exit 3; }
for s in return_stub return_stub_void return_stub_gpr return_stub_fpr; do
  rbody=$($OD -d --no-show-raw-insn --disassemble-symbols=_swift_ipint_$s $OUT | grep -E '^\s+[0-9a-f]+:' | awk '{$1=""; print}' | tr -s ' ' | sed 's/^ //')
  echo "ipint $s: $rbody"
  [ "$rbody" = "ret" ] || { echo "refusing: the IPInt's $s is not a bare ret"; exit 3; }
done
