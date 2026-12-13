// Copyright (C) 2026 Apple Inc. All rights reserved.
//
// Redistribution and use in source and binary forms, with or without
// modification, are permitted provided that the following conditions
// are met:
// 1. Redistributions of source code must retain the above copyright
//    notice, this list of conditions and the following disclaimer.
// 2. Redistributions in binary form must reproduce the above copyright
//    notice, this list of conditions and the following disclaimer in the
//    documentation and/or other materials provided with the distribution.
//
// THIS SOFTWARE IS PROVIDED BY APPLE INC. AND ITS CONTRIBUTORS ``AS IS''
// AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO,
// THE IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR
// PURPOSE ARE DISCLAIMED. IN NO EVENT SHALL APPLE INC. OR ITS CONTRIBUTORS
// BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR
// CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF
// SUBSTITUTE GOODS OR SERVICES; LOSS OF USE, DATA, OR PROFITS; OR BUSINESS
// INTERRUPTION) HOWEVER CAUSED AND ON ANY THEORY OF LIABILITY, WHETHER IN
// CONTRACT, STRICT LIABILITY, OR TORT (INCLUDING NEGLIGENCE OR OTHERWISE)
// ARISING IN ANY WAY OUT OF THE USE OF THIS SOFTWARE, EVEN IF ADVISED OF
// THE POSSIBILITY OF SUCH DAMAGE.

// The return stub of the Swift ret tail (interpreter/Frames.swift llintRetTail). Its own module and object:
// the handler module declares it as a void-returning @convention(preserve: "x19-x24,d8-d15") function so
// llintRetTail can `become` it (keeping the frame's caller as the return address), while here it returns
// its fifth argument (x0), compiling to a bare `ret` with x0 = value and x25..x28 = the caller's restored
// LLInt/Baseline callee-saved registers.
@_silgen_name("swift_llint_ret_stub")
@convention(preserve: "x19-x24,d8-d15")
public func llintRetStub(_ x25: UInt, _ x26: UInt, _ x27: UInt64, _ x28: UInt64, _ value: UInt) -> UInt {
  value
}

// The IPInt's Wasm return stub (ipint/IPIntWasmToJS.swift, the Wasm-to-JS wrapper's exit): a bare `ret` whose
// parameters are the registers a Wasm callee returns with, x20..x28 (the caller's callee saves, restored) then
// x0..x7 and d0..d7 (the results; preserve_none passes floating-point parameters in v0..v7). Its own module, so no
// caller sees the empty body and drops the parameters it would otherwise consider dead. The convention is the
// IPInt handlers' (preserve_none keeping x19), as `become` requires; nothing here touches d8..d15.
@_silgen_name("swift_ipint_wasm_ret_stub")
@convention(preserve: "x19")
public func ipintWasmRetStub(_ x20: UInt, _ x21: UInt, _ x22: UInt, _ x23: UInt, _ x24: UInt, _ x25: UInt,
                             _ x26: UInt, _ x27: UInt, _ x28: UInt,
                             _ r0: UInt, _ r1: UInt, _ r2: UInt, _ r3: UInt, _ r4: UInt, _ r5: UInt, _ r6: UInt,
                             _ r7: UInt,
                             _ f0: Double, _ f1: Double, _ f2: Double, _ f3: Double, _ f4: Double, _ f5: Double,
                             _ f6: Double, _ f7: Double) {
}

// JSPI's suspending entry's return stub (ipint/IPIntJSPI.swift, enterWebAssemblySuspendingFunction's normal return and
// teleport): a bare `ret` with x20..x28 the callee saves its C caller gets back and x0 the result (0). The IPInt
// handlers' convention, as `become` requires; nothing here touches d8..d15.
@_silgen_name("swift_ipint_jspi_ret_stub")
@convention(preserve: "x19")
public func ipintJSPIRetStub(_ x20: UInt, _ x21: UInt, _ x22: UInt, _ x23: UInt, _ x24: UInt, _ x25: UInt,
                             _ x26: UInt, _ x27: UInt, _ x28: UInt, _ r0: UInt) {
}

// The IPInt's function return stubs (ipint/IPIntReturn.swift: uINT's exit, wasm_restore_frame_return): bare `ret`s
// whose parameters are the registers a Wasm function returns with, x20..x28 (the caller's callee saves, with x25 /
// x26 restored) and then the results that are set. The full form passes x0..x7 and q0..q7 (all 128 bits: a v128
// result); the others pass none, x0 alone or q0 alone, so the common returns of zero or one result set no other
// register. The IPInt handlers' convention, as `become` requires; nothing here touches d8..d15.
@_silgen_name("swift_ipint_return_stub")
@convention(preserve: "x19")
public func ipintReturnStub(_ x20: UInt, _ x21: UInt, _ x22: UInt, _ x23: UInt, _ x24: UInt, _ x25: UInt,
                            _ x26: UInt, _ x27: UInt, _ x28: UInt,
                            _ r0: UInt, _ r1: UInt, _ r2: UInt, _ r3: UInt, _ r4: UInt, _ r5: UInt, _ r6: UInt,
                            _ r7: UInt,
                            _ v0: SIMD2<UInt64>, _ v1: SIMD2<UInt64>, _ v2: SIMD2<UInt64>, _ v3: SIMD2<UInt64>,
                            _ v4: SIMD2<UInt64>, _ v5: SIMD2<UInt64>, _ v6: SIMD2<UInt64>, _ v7: SIMD2<UInt64>) {
}

@_silgen_name("swift_ipint_return_stub_void")
@convention(preserve: "x19")
public func ipintReturnStubVoid(_ x20: UInt, _ x21: UInt, _ x22: UInt, _ x23: UInt, _ x24: UInt, _ x25: UInt,
                                _ x26: UInt, _ x27: UInt, _ x28: UInt) {
}

@_silgen_name("swift_ipint_return_stub_gpr")
@convention(preserve: "x19")
public func ipintReturnStubGPR(_ x20: UInt, _ x21: UInt, _ x22: UInt, _ x23: UInt, _ x24: UInt, _ x25: UInt,
                               _ x26: UInt, _ x27: UInt, _ x28: UInt, _ r0: UInt) {
}

@_silgen_name("swift_ipint_return_stub_fpr")
@convention(preserve: "x19")
public func ipintReturnStubFPR(_ x20: UInt, _ x21: UInt, _ x22: UInt, _ x23: UInt, _ x24: UInt, _ x25: UInt,
                               _ x26: UInt, _ x27: UInt, _ x28: UInt, _ v0: SIMD2<UInt64>) {
}
