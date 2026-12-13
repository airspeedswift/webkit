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

// The Swift LLInt (llint/swift), included once by LLIntData.cpp (after the Swift LLInt declarations).
//
// WK_SWIFT_LLINT_COMPILE_OUT=1 goes with an LLIntAssembly.h generated with offlineasm's --swift-llint-compile-out
// (offlineasm/swift_llint.rb; the build rule passes it when WK_SWIFT_LLINT_COMPILE_OUT=YES): the asm bodies of
// the opcodes that run in Swift are gone, each handler label is a trap. Then the Swift handlers are the only
// interpreter for those opcodes: on by default (swiftHandlersDefaultOn), --useSwiftLLIntHandlers=0 and
// SWIFT_LLINT_ONLY are refused, and after the install every compiled-out handler must have been replaced by its
// Swift handler. Without the flag both functions below are empty and inline, so LLIntData.cpp compiles to the
// same code as before.

#pragma once
#include "LLIntSwiftReturnLocations.h" // the calls return into Swift (both settings of the flag)

#ifndef WK_SWIFT_LLINT_COMPILE_OUT
#define WK_SWIFT_LLINT_COMPILE_OUT 0
#endif

#if WK_SWIFT_LLINT_COMPILE_OUT

// llint_entry is compiled out too (SwiftLLIntCompiledOut.txt: llint_entry =drop): the opcode map entries it still
// stored, the asm labels that are not compiled out (the Wasm glue that stays asm, the wide glue labels' trap stubs),
// are a table offlineasm writes in their place (swift_llint.rb, SWIFT_LLINT_OPCODE_MAP_TABLE), ended by a zero entry.
// Every other entry stays zero for the install, as llint_entry left it.
#if !ENABLE(OFFLINE_ASM_ALT_ENTRY)
#error "swift_llint_opcode_map_table names the asm labels by their alt-entry symbols"
#endif
struct SwiftLLIntOpcodeMapTableEntry {
    JSC::Opcode code;
    uint32_t opcodeID;
    uint32_t map; // 0 narrow, 1 wide16, 2 wide32
};
extern "C" const SwiftLLIntOpcodeMapTableEntry swift_llint_opcode_map_table[];

static void swiftLLIntFillOpcodeMaps(JSC::Opcode* opcodeMap, JSC::Opcode* opcodeMapWide16, JSC::Opcode* opcodeMapWide32)
{
    // llint_entry crashed when called after the config was frozen.
    RELEASE_ASSERT(!g_jscConfig.initializeHasBeenCalled);
    JSC::Opcode* maps[] = { opcodeMap, opcodeMapWide16, opcodeMapWide32 };
    for (const SwiftLLIntOpcodeMapTableEntry* entry = swift_llint_opcode_map_table; entry->code; ++entry) {
        RELEASE_ASSERT(entry->map < 3 && entry->opcodeID < JSC::numOpcodeIDs);
        maps[entry->map][entry->opcodeID] = entry->code;
    }
}

// A compiled-out handler: swift_llint.rb leaves its label as a trap (brk #0x5c1d) and drops its llint_entry store, so
// its map entry is still zero before the install (a map entry is zero for no other reason).
static bool swiftLLIntIsCompiledOut(JSC::Opcode handler)
{
    return !handler || *reinterpret_cast<const uint32_t*>(handler) == (0xd4200000u | (0x5c1du << 5));
}

// Every opcode map entry whose asm handler was compiled out must now hold a Swift entry shim; returns the number
// of compiled-out handlers.
static unsigned swiftLLIntCheckCompiledOut(const JSC::Opcode* asmMap, size_t size, const JSC::Opcode* liveMap, const char* width)
{
    unsigned count = 0;
    for (size_t i = 0; i < size; ++i) {
        if (!swiftLLIntIsCompiledOut(asmMap[i]))
            continue;
        ++count;
        if (liveMap[i] == asmMap[i]) {
            WTF::dataLogLn("WK_SWIFT_LLINT_COMPILE_OUT: opcode ", i, " (", width, ") has no asm body and no Swift handler");
            RELEASE_ASSERT_NOT_REACHED();
        }
    }
    return count;
}

// Before the install: refuse what would leave a compiled-out opcode without a handler. Returns true (install).
static bool swiftLLIntCompileOutRequired()
{
    if (!JSC::Options::useSwiftLLIntHandlers()) {
        WTF::dataLogLn("--useSwiftLLIntHandlers=0 is not available in a WK_SWIFT_LLINT_COMPILE_OUT build: the asm handlers of the Swift opcodes are compiled out");
        RELEASE_ASSERT_NOT_REACHED();
    }
    if (getenv("SWIFT_LLINT_ONLY")) {
        WTF::dataLogLn("SWIFT_LLINT_ONLY is not available in a WK_SWIFT_LLINT_COMPILE_OUT build: the asm handlers of the Swift opcodes are compiled out");
        RELEASE_ASSERT_NOT_REACHED();
    }
    return true;
}

// After the install. The wide copies hold the first 256 opcode IDs (the ones a prefix can name; the IDs above are glue).
static void swiftLLIntCompileOutCheck(const JSC::Opcode* opcodeMap, const JSC::Opcode* opcodeMapWide16, const JSC::Opcode* opcodeMapWide32)
{
    constexpr size_t wideSize = std::min<size_t>(256, JSC::numOpcodeIDs);
    unsigned narrow = swiftLLIntCheckCompiledOut(g_swiftLLIntAsmTable, JSC::numOpcodeIDs, opcodeMap, "narrow");
    unsigned wide16 = swiftLLIntCheckCompiledOut(g_swiftLLIntAsmTableWide16, wideSize, opcodeMapWide16, "wide16");
    unsigned wide32 = swiftLLIntCheckCompiledOut(g_swiftLLIntAsmTableWide32, wideSize, opcodeMapWide32, "wide32");
    if (getenv("SWIFT_LLINT_REPORT"))
        WTF::dataLogLn("WK_SWIFT_LLINT_COMPILE_OUT: ", narrow, " narrow, ", wide16, " wide16, ", wide32, " wide32 asm handlers compiled out, each replaced by its Swift handler");
}

#else

static ALWAYS_INLINE bool swiftLLIntCompileOutRequired() { return false; }
static ALWAYS_INLINE void swiftLLIntCompileOutCheck(const JSC::Opcode*, const JSC::Opcode*, const JSC::Opcode*) { }

#endif
