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

// The Swift LLInt (llint/swift), included by LLIntSwiftCompileOut.h (so by LLIntData.cpp after the Swift LLInt declarations).
//
// Swift return locations (llint/swift/interpreter/ReturnLocations.swift): the plain call opcodes return into Swift.
// Each has a call site in the Swift handler shims (swift_llint_callsite_<name>: the call instruction, blr, the same
// as the asm's _js_trampoline_<op>) followed by the return location (swift_llint_retentry_<name>: the frame half of
// the asm's <op>_return_location, then a Swift function stores, profiles and dispatches). The opcode map's entries
// for js_trampoline_<op> and <op>_return_location get them, so the frames DFG OSR exit reifies (returnLocationThunk)
// return into Swift too and the asm's are unused (compiled out under WK_SWIFT_LLINT_COMPILE_OUT). Also the getter /
// setter OSR-exit return points of the property opcodes (SWIFT_LLINT_ACCESSOR_RETURN_POINTS: a return entry, no call site).
#pragma once





#include "swift/generated/SwiftLLIntOpcodeLists.h"

#define SWIFT_LLINT_DECLARE_RETURN_LOCATION(name, op, width) void swift_llint_callsite_##name(); void swift_llint_retentry_##name();
extern "C" {
SWIFT_LLINT_CALL_RETURN_LOCATIONS(SWIFT_LLINT_DECLARE_RETURN_LOCATION)
SWIFT_LLINT_ITERATOR_RETURN_LOCATIONS(SWIFT_LLINT_DECLARE_RETURN_LOCATION)
#define SWIFT_LLINT_DECLARE_RETURN_POINT(name, op, width) void swift_llint_retentry_##name();
SWIFT_LLINT_ACCESSOR_RETURN_POINTS(SWIFT_LLINT_DECLARE_RETURN_POINT)
SWIFT_LLINT_INSTANCEOF_RETURN_POINTS(SWIFT_LLINT_DECLARE_RETURN_POINT)
#undef SWIFT_LLINT_DECLARE_RETURN_POINT
void swift_llint_return_location_neg_trap();
}
#undef SWIFT_LLINT_DECLARE_RETURN_LOCATION

static void swiftLLIntInstallReturnLocations(JSC::Opcode* opcodeMap, JSC::Opcode* opcodeMapWide16, JSC::Opcode* opcodeMapWide32)
{
    JSC::Opcode* const maps[] = { opcodeMap, opcodeMapWide16, opcodeMapWide32 };
    enum { narrow = 0, wide16 = 1, wide32 = 2 };
#if defined(SWIFT_LLINT_RETURN_LOCATION_NEG) && SWIFT_LLINT_RETURN_LOCATION_NEG
    // Test-only negative control (-DSWIFT_LLINT_RETURN_LOCATION_NEG=1): the map's return locations trap, so a frame DFG OSR exit
    // reified (returnLocationThunk reads the map) crashes on return, while calls made by the Swift handlers (which
    // return to their call site directly) do not -- showing which runs reach the map's return locations at all.
#define SWIFT_LLINT_RETURN_LOCATION_ENTRY(name) swift_llint_return_location_neg_trap
#else
#define SWIFT_LLINT_RETURN_LOCATION_ENTRY(name) swift_llint_retentry_##name
#endif
#define SWIFT_LLINT_INSTALL_RETURN_LOCATION(name, op, width) \
    maps[width][JSC::js_trampoline_##op] = reinterpret_cast<JSC::Opcode>(swift_llint_callsite_##name); \
    maps[width][JSC::op##_return_location] = reinterpret_cast<JSC::Opcode>(SWIFT_LLINT_RETURN_LOCATION_ENTRY(name));
    SWIFT_LLINT_CALL_RETURN_LOCATIONS(SWIFT_LLINT_INSTALL_RETURN_LOCATION)
    // The iterator opcodes (their Swift return functions continue the instruction after the call).
    SWIFT_LLINT_ITERATOR_RETURN_LOCATIONS(SWIFT_LLINT_INSTALL_RETURN_LOCATION)
#undef SWIFT_LLINT_INSTALL_RETURN_LOCATION
    // The getter / setter OSR-exit return points (no call site: only reified frames return there).
#define SWIFT_LLINT_INSTALL_RETURN_POINT(name, op, width) \
    maps[width][JSC::op##_return_location] = reinterpret_cast<JSC::Opcode>(SWIFT_LLINT_RETURN_LOCATION_ENTRY(name));
    SWIFT_LLINT_ACCESSOR_RETURN_POINTS(SWIFT_LLINT_INSTALL_RETURN_POINT)
    SWIFT_LLINT_INSTANCEOF_RETURN_POINTS(SWIFT_LLINT_INSTALL_RETURN_POINT) // op_instanceof's
#undef SWIFT_LLINT_INSTALL_RETURN_POINT
    // llint_generic_return_point, op_call_direct_eval's return point for frames DFG OSR exit reified, is
    // op_call_direct_eval_slow's return location without its sp reset (the reset leaves the frame's own sp, which is
    // the LLInt's state at any return location), so its entries are that Swift return entry.
    maps[narrow][JSC::llint_generic_return_point] = reinterpret_cast<JSC::Opcode>(SWIFT_LLINT_RETURN_LOCATION_ENTRY(op_call_direct_eval_slow));
    maps[wide16][JSC::llint_generic_return_point] = reinterpret_cast<JSC::Opcode>(SWIFT_LLINT_RETURN_LOCATION_ENTRY(op_call_direct_eval_slow_wide16));
    maps[wide32][JSC::llint_generic_return_point] = reinterpret_cast<JSC::Opcode>(SWIFT_LLINT_RETURN_LOCATION_ENTRY(op_call_direct_eval_slow_wide32));
}
