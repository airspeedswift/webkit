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

// Shared pieces: the return stub and op_ret's frame half.

// The return stub (interpreter/RetStub.swift, its own object): returns its fifth argument, i.e. a bare `ret`
// with x0 = value and x25..x28 = the four LLInt/Baseline callee-saved registers before it.
@_silgen_name("swift_llint_ret_stub")
@convention(preserve: "x19-x24,d8-d15")
func llintRetStub(_ x25: MetadataTable?, _ x26: BytecodePtr?, _ x27: UInt64, _ x28: UInt64, _ value: UInt)

// op_ret's frame half: reload x25..x28 from cfr - 32 .. cfr - 8, pop the frame record at cfr, and return value in x0.
@_silgen_name("swift_llint_ret_tail")
@convention(preserve: "x19-x24,d8-d15")
@_semantics("experimental.fp_lr_are_data")
@inline(never)
func llintRetTail(_ md: MetadataTable, _ pb: BytecodePtr, _ numberTag: UInt64, _ notCellMask: UInt64,
                  _ pc: UInt, _ cfr: CallFrame, _ table: DispatchTable, _ value: UInt64, _ x24: UnlinkedCodeBlockView) {
  let r = cfr.loadSavedRegisters()
  let callerFP = cfr.callerFP, returnPC = cfr.returnPC
  LLIntRegs.setSP(cfr.address &+ 16)
  LLIntRegs.setFP(callerFP)
  LLIntRegs.setLR(returnPC)
  become llintRetStub(r.0, r.1, r.2, r.3, UInt(value))
}
