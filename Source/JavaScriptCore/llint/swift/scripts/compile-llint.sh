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

# compile-llint.sh <out> <-c|-S> [extra swiftc flags]: compile the Swift LLInt (module SwiftLLInt) under Embedded Swift
# + Lifetimes + -strict-memory-safety -Werror StrictMemorySafety + @convention(preserve: "x19-x24,d8-d15"), to an object (-c) or assembly (-S).
# SWIFT_LLINT_TOOLCHAIN: the swift-macosx-arm64 build of the toolchain with become / @convention(preserve: ...) / fp_lr_are_data.
set -euo pipefail
S=${SWIFT_LLINT_SRC:-$(cd "$(dirname "$0")/.." && pwd)}; OUT=$1; MODE=$2; shift 2
N=${SWIFT_LLINT_TOOLCHAIN:?set SWIFT_LLINT_TOOLCHAIN to the swift-macosx-arm64 build of a toolchain with become / @convention(preserve:) / fp_lr_are_data}
SDK=${SWIFT_LLINT_SDK:-$(xcrun --sdk macosx --show-sdk-path)}
# Frame writes are bounds-checked (FrameSpan.write); NO_FRAME_WRITE_CHECK=1 disables that.
FRAMECHK=$([ "${NO_FRAME_WRITE_CHECK:-0}" = 1 ] && echo "-D LLINT_NO_FRAME_WRITE_CHECK" || true)
# The order of the files is the order of the functions in the object.
FILES="core/LLIntViews.swift core/LLIntRawCore.swift core/LLIntFields.swift interpreter/ArithmeticAndBranches.swift interpreter/Calls.swift interpreter/PropertyAccess.swift interpreter/OperatorsAndStores.swift interpreter/OperandWidths.swift interpreter/CreateThisStrcatTypeof.swift interpreter/GenericHelpers.swift interpreter/TailCallsAndValueOps.swift interpreter/VarargsAndConstruct.swift interpreter/InlineAllocation.swift interpreter/EnumeratorsAndIterators.swift
  generated/HandlerWideEntries.swift interpreter/RarePaths.swift interpreter/OpcodeCores.swift
  generated/OpcodeWideEntries.swift interpreter/ReturnLocations.swift generated/ReturnLocationEntries.swift
  generated/OpcodeMapEntries.swift interpreter/Frames.swift interpreter/Prologues.swift interpreter/CallTrampolines.swift
  interpreter/OSRExit.swift interpreter/Exceptions.swift interpreter/VMEntry.swift"
# The LLInt's raw memory and code-pointer operations are in core/ (LLIntViews.swift and the raw core it builds on),
# behind primitives that state their proof: one that cannot check an address it is given is @unsafe, so every caller
# writes `unsafe` and is counted. Refuse a primitive there that converts an address parameter without @unsafe / @safe,
# an `unsafe` elsewhere that does anything but call an @unsafe function, a raw pointer operation elsewhere, and a
# function elsewhere that passes its own address parameter to an @unsafe one without being @unsafe itself
# (check-unsafe-boundary.py).
(cd $S && python3 scripts/check-unsafe-boundary.py --views $(for f in $FILES; do echo $f; done | grep '^core/') \
  --others $(for f in $FILES; do echo $f; done | grep -v '^core/'))
rm -f $OUT   # swiftc skips a -wmo compile when only -Xllvm flags change
# The two -Xllvm options keep a handler's dispatches apart: otherwise the optimizer merges identical `become` calls
# into one indirect branch, whose target the branch predictor must then guess for every path through the handler.
$N/bin/swiftc -target arm64-apple-macos14 -sdk $SDK -enable-experimental-feature Embedded \
  -enable-experimental-feature Lifetimes -strict-memory-safety -Werror StrictMemorySafety \
  -enable-experimental-feature BecomeStatements -enable-experimental-feature BuiltinModule -wmo -parse-as-library -O -module-name SwiftLLInt \
  -Xllvm -simplifycfg-sink-common=false -Xllvm -enable-tail-merge=false \
  -import-objc-header $S/SwiftLLIntBridge.h "$@" $MODE $(for f in $FILES; do echo $S/$f; done) $FRAMECHK -o $OUT
