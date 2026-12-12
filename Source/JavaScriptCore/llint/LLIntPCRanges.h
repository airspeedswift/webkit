/*
 * Copyright (C) 2016-2018 Apple Inc. All rights reserved.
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
 * THIS SOFTWARE IS PROVIDED BY APPLE INC. ``AS IS'' AND ANY
 * EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE
 * IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR
 * PURPOSE ARE DISCLAIMED.  IN NO EVENT SHALL APPLE INC. OR
 * CONTRIBUTORS BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL,
 * EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT LIMITED TO,
 * PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF USE, DATA, OR
 * PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON ANY THEORY
 * OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT
 * (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE
 * OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE. 
 */

#pragma once

#include <JavaScriptCore/GPRInfo.h>
#include <JavaScriptCore/JSCPtrTag.h>

namespace JSC {

namespace LLInt {

// These are used just to denote where LLInt code begins and where it ends.
extern "C" {
    void llintPCRangeStart();
    void llintPCRangeEnd();
#if ENABLE(WEBASSEMBLY)
    void wasmIPIntPCRangeStart();
    void wasmIPIntPCRangeEnd();
#endif
}

#if WK_SWIFT_LLINT_COMPILE_OUT && CPU(ARM64) && !CPU(ARM64E)
// The Swift opcode handlers that keep the CallFrame in x29 and the bytecode offset in x0 throughout, as the asm LLInt
// keeps them in cfr and PC. llint/swift places them in their own section (check-handler-section.py checks them on
// every build), so like the asm LLInt they are one contiguous range.
extern "C" {
    extern const char swiftLLIntPCRangeStart __asm__("section$start$__TEXT$__swift_llint");
    extern const char swiftLLIntPCRangeEnd __asm__("section$end$__TEXT$__swift_llint");
}

ALWAYS_INLINE bool isSwiftLLIntPC(void* pc)
{
    uintptr_t pcAsInt = std::bit_cast<uintptr_t>(pc);
    return std::bit_cast<uintptr_t>(&swiftLLIntPCRangeStart) <= pcAsInt && pcAsInt < std::bit_cast<uintptr_t>(&swiftLLIntPCRangeEnd);
}
#endif

ALWAYS_INLINE bool isLLIntPC(void* pc)
{
    uintptr_t pcAsInt = std::bit_cast<uintptr_t>(pc);
    uintptr_t llintStart = untagCodePtr<uintptr_t, CFunctionPtrTag>(llintPCRangeStart);
    uintptr_t llintEnd = untagCodePtr<uintptr_t, CFunctionPtrTag>(llintPCRangeEnd);
    RELEASE_ASSERT(llintStart < llintEnd);
#if WK_SWIFT_LLINT_COMPILE_OUT && CPU(ARM64) && !CPU(ARM64E)
    if (isSwiftLLIntPC(pc))
        return true;
#endif
    return llintStart <= pcAsInt && pcAsInt <= llintEnd;
}

#if ENABLE(WEBASSEMBLY)
#if WK_SWIFT_LLINT_COMPILE_OUT && CPU(ARM64) && !CPU(ARM64E)
// The Swift IPInt handlers that access Wasm memory keep the instance in x19 and the frame in x29 as the asm IPInt
// does, and call nothing (llint/swift/scripts/check-ipint-section.py checks them on every build), so a fault in their
// section is handled as a fault in the asm IPInt's range: OutOfBoundsMemoryAccess, thrown from that frame.
extern "C" {
    extern const char swiftIPIntPCRangeStart __asm__("section$start$__TEXT$__swift_ipint");
    extern const char swiftIPIntPCRangeEnd __asm__("section$end$__TEXT$__swift_ipint");
}
#endif

ALWAYS_INLINE bool isWasmIPIntPC(void* pc)
{
    uintptr_t pcAsInt = std::bit_cast<uintptr_t>(pc);
#if WK_SWIFT_LLINT_COMPILE_OUT && CPU(ARM64) && !CPU(ARM64E)
    if (std::bit_cast<uintptr_t>(&swiftIPIntPCRangeStart) <= pcAsInt && pcAsInt < std::bit_cast<uintptr_t>(&swiftIPIntPCRangeEnd))
        return true;
#endif
    uintptr_t start = untagCodePtr<uintptr_t, CFunctionPtrTag>(wasmIPIntPCRangeStart);
    uintptr_t end = untagCodePtr<uintptr_t, CFunctionPtrTag>(wasmIPIntPCRangeEnd);
    RELEASE_ASSERT(start < end);
    return start <= pcAsInt && pcAsInt <= end;
}
#endif

#if !ENABLE(C_LOOP)
static constexpr GPRReg LLIntPC = GPRInfo::regT4;
#endif

} } // namespace JSC::LLInt
