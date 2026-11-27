// Copyright (C) 2008-2023, 2026 Apple Inc. All rights reserved.
// Copyright (C) 2008 Cameron Zwarich <cwzwarich@uwaterloo.ca>
// Copyright (C) 2012 Igalia, S.L.
//
// Redistribution and use in source and binary forms, with or without
// modification, are permitted provided that the following conditions
// are met:
//
// 1.  Redistributions of source code must retain the above copyright
//     notice, this list of conditions and the following disclaimer.
// 2.  Redistributions in binary form must reproduce the above copyright
//     notice, this list of conditions and the following disclaimer in the
//     documentation and/or other materials provided with the distribution.
// 3.  Neither the name of Apple Inc. ("Apple") nor the names of
//     its contributors may be used to endorse or promote products derived
//     from this software without specific prior written permission.
//
// THIS SOFTWARE IS PROVIDED BY APPLE AND ITS CONTRIBUTORS "AS IS" AND ANY
// EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE IMPLIED
// WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR PURPOSE ARE
// DISCLAIMED. IN NO EVENT SHALL APPLE OR ITS CONTRIBUTORS BE LIABLE FOR ANY
// DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES
// (INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES;
// LOSS OF USE, DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND
// ON ANY THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT
// (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE OF
// THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
//
// Copyright (C) 2019 Apple Inc. All rights reserved.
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
// THIS SOFTWARE IS PROVIDED BY APPLE INC. ``AS IS'' AND ANY
// EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE
// IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR
// PURPOSE ARE DISCLAIMED.  IN NO EVENT SHALL APPLE INC. OR
// CONTRIBUTORS BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL,
// EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT LIMITED TO,
// PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF USE, DATA, OR
// PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON ANY THEORY
// OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT
// (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE
// OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
//
// Copyright (C) 2008-2019 Apple Inc. All rights reserved.
//
// Redistribution and use in source and binary forms, with or without
// modification, are permitted provided that the following conditions
// are met:
//
// 1.  Redistributions of source code must retain the above copyright
//     notice, this list of conditions and the following disclaimer.
// 2.  Redistributions in binary form must reproduce the above copyright
//     notice, this list of conditions and the following disclaimer in the
//     documentation and/or other materials provided with the distribution.
// 3.  Neither the name of Apple Inc. ("Apple") nor the names of
//     its contributors may be used to endorse or promote products derived
//     from this software without specific prior written permission.
//
// THIS SOFTWARE IS PROVIDED BY APPLE AND ITS CONTRIBUTORS "AS IS" AND ANY
// EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE IMPLIED
// WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR PURPOSE ARE
// DISCLAIMED. IN NO EVENT SHALL APPLE OR ITS CONTRIBUTORS BE LIABLE FOR ANY
// DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES
// (INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES;
// LOSS OF USE, DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND
// ON ANY THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT
// (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE OF
// THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.

// The generator's instruction stream. The bytes are the context's; the labels and the last instruction, which the
// peephole optimizations read, are kept here.
struct GeneratorInstructionSink: ~Copyable {
    // The last instruction emitted, unless `opcodeID` is op_debug: a label was placed after it, or something
    // rewrote it.
    struct LastInstruction {
        var opcodeID = OpcodeID.debug
        var offset = 0
    }

    var context: JSC.BytecodeGeneratorContext
    var labels = LabelPool()
    var lastInstruction = LastInstruction()

    init(context: consuming JSC.BytecodeGeneratorContext) {
        self.context = context
    }

    var lastOpcodeID: OpcodeID { lastInstruction.opcodeID }

    var canDoPeepholeOptimization: Bool { lastInstruction.opcodeID != .debug }

    mutating func disablePeepholeOptimization() {
        lastInstruction.opcodeID = .debug
    }

    mutating func rewind() {
        precondition(lastInstruction.offset < instructionPosition)
        disablePeepholeOptimization()
        context.rewind(UInt32(lastInstruction.offset))
    }

    // Places `label` at the end of the stream.
    mutating func place(_ label: Label) {
        setLocation(of: label, to: UInt32(instructionPosition))
        lastInstruction.opcodeID = .debug
    }

    // Sets the label's location, and patches the jumps emitted to it so far.
    mutating func setLocation(of label: Label, to location: UInt32) {
        for offset in labels.setLocation(label, location) {
            setJumpTarget(Int32(truncatingIfNeeded: location &- UInt32(offset)), ofInstructionAt: offset)
        }
    }

    private mutating func setJumpTarget(_ target: Int32, ofInstructionAt offset: Int) {
        var isOutOfLine = false
        let size = OpcodeSize(ofInstructionStartingWith: instructionByte(at: offset))
        switch OpcodeID(rawValue: instructionByte(at: offset + size.firstOperandOffset - 1)) {
        case OpJmp.opcodeID:
            OpJmp.setTargetLabel(target, inInstructionAt: offset, of: &self) {
                isOutOfLine = true
                return 0
            }
        case OpJtrue.opcodeID:
            OpJtrue.setTargetLabel(target, inInstructionAt: offset, of: &self) {
                isOutOfLine = true
                return 0
            }
        case OpJfalse.opcodeID:
            OpJfalse.setTargetLabel(target, inInstructionAt: offset, of: &self) {
                isOutOfLine = true
                return 0
            }
        case OpJeqNull.opcodeID:
            OpJeqNull.setTargetLabel(target, inInstructionAt: offset, of: &self) {
                isOutOfLine = true
                return 0
            }
        case OpJneqNull.opcodeID:
            OpJneqNull.setTargetLabel(target, inInstructionAt: offset, of: &self) {
                isOutOfLine = true
                return 0
            }
        case OpJundefinedOrNull.opcodeID:
            OpJundefinedOrNull.setTargetLabel(target, inInstructionAt: offset, of: &self) {
                isOutOfLine = true
                return 0
            }
        case OpJnundefinedOrNull.opcodeID:
            OpJnundefinedOrNull.setTargetLabel(target, inInstructionAt: offset, of: &self) {
                isOutOfLine = true
                return 0
            }
        case OpJeq.opcodeID:
            OpJeq.setTargetLabel(target, inInstructionAt: offset, of: &self) {
                isOutOfLine = true
                return 0
            }
        case OpJstricteq.opcodeID:
            OpJstricteq.setTargetLabel(target, inInstructionAt: offset, of: &self) {
                isOutOfLine = true
                return 0
            }
        case OpJneq.opcodeID:
            OpJneq.setTargetLabel(target, inInstructionAt: offset, of: &self) {
                isOutOfLine = true
                return 0
            }
        case OpJeqPtr.opcodeID:
            OpJeqPtr.setTargetLabel(target, inInstructionAt: offset, of: &self) {
                isOutOfLine = true
                return 0
            }
        case OpJneqPtr.opcodeID:
            OpJneqPtr.setTargetLabel(target, inInstructionAt: offset, of: &self) {
                isOutOfLine = true
                return 0
            }
        case OpJnstricteq.opcodeID:
            OpJnstricteq.setTargetLabel(target, inInstructionAt: offset, of: &self) {
                isOutOfLine = true
                return 0
            }
        case OpJless.opcodeID:
            OpJless.setTargetLabel(target, inInstructionAt: offset, of: &self) {
                isOutOfLine = true
                return 0
            }
        case OpJlesseq.opcodeID:
            OpJlesseq.setTargetLabel(target, inInstructionAt: offset, of: &self) {
                isOutOfLine = true
                return 0
            }
        case OpJgreater.opcodeID:
            OpJgreater.setTargetLabel(target, inInstructionAt: offset, of: &self) {
                isOutOfLine = true
                return 0
            }
        case OpJgreatereq.opcodeID:
            OpJgreatereq.setTargetLabel(target, inInstructionAt: offset, of: &self) {
                isOutOfLine = true
                return 0
            }
        case OpJnless.opcodeID:
            OpJnless.setTargetLabel(target, inInstructionAt: offset, of: &self) {
                isOutOfLine = true
                return 0
            }
        case OpJnlesseq.opcodeID:
            OpJnlesseq.setTargetLabel(target, inInstructionAt: offset, of: &self) {
                isOutOfLine = true
                return 0
            }
        case OpJngreater.opcodeID:
            OpJngreater.setTargetLabel(target, inInstructionAt: offset, of: &self) {
                isOutOfLine = true
                return 0
            }
        case OpJngreatereq.opcodeID:
            OpJngreatereq.setTargetLabel(target, inInstructionAt: offset, of: &self) {
                isOutOfLine = true
                return 0
            }
        case OpJbelow.opcodeID:
            OpJbelow.setTargetLabel(target, inInstructionAt: offset, of: &self) {
                isOutOfLine = true
                return 0
            }
        case OpJbeloweq.opcodeID:
            OpJbeloweq.setTargetLabel(target, inInstructionAt: offset, of: &self) {
                isOutOfLine = true
                return 0
            }
        case OpIteratorCloseCheck.opcodeID:
            OpIteratorCloseCheck.setTargetLabel(target, inInstructionAt: offset, of: &self) {
                isOutOfLine = true
                return 0
            }
        default:
            assertionFailure()
        }

        if isOutOfLine {
            context.addOutOfLineJumpTarget(UInt32(offset), target)
        }
    }
}

extension GeneratorInstructionSink: BytecodeInstructionSink {
    var instructionPosition: Int { Int(context.position()) }

    mutating func appendInstruction(_ bytes: Span<UInt8>) {
        context.append(bytes)
    }

    mutating func patchInstruction(at offset: Int, _ bytes: Span<UInt8>) {
        precondition(offset >= 0 && offset + bytes.count <= instructionPosition)
        context.patch(UInt32(offset), bytes)
    }

    func instructionByte(at offset: Int) -> UInt8 {
        precondition(offset >= 0 && offset < instructionPosition)
        return context.instructionByte(UInt32(offset))
    }

    mutating func recordOpcode(_ opcodeID: OpcodeID) {
        lastInstruction = LastInstruction(opcodeID: opcodeID, offset: instructionPosition)
    }

    mutating func addMetadata(for opcodeID: OpcodeID) -> UInt32 {
        context.addMetadata(JSC.OpcodeID(rawValue: UInt32(opcodeID.rawValue)))
    }

    mutating func setUsesCheckpoints() {
        context.setHasCheckpoints()
    }

    mutating func addUnresolvedJump(to label: Label, at instructionOffset: Int) {
        labels.addUnresolvedJump(to: label, at: instructionOffset)
    }
}
