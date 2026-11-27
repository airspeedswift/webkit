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

// What the generated emitters (BytecodeEmitters.swift) need from the generator they write into. The encodings
// are BytecodeStructs.h's: an instruction is its opcode, prefixed by op_wide16 or op_wide32 when wide, then each
// operand in the size's width, little endian, as Fits<T, size>::convert in Fits.h encodes it.

enum OpcodeSize: Int {
    case narrow = 1
    case wide16 = 2
    case wide32 = 4

    var bitWidth: Int { rawValue * 8 }

    // The offset of the first operand from the start of the instruction: the prefix, then the one-byte opcode.
    var firstOperandOffset: Int { self == .narrow ? 1 : 2 }

    init(ofInstructionStartingWith byte: UInt8) {
        switch byte {
        case OpcodeID.wide32.rawValue:
            self = .wide32
        case OpcodeID.wide16.rawValue:
            self = .wide16
        default:
            self = .narrow
        }
    }
}

protocol BytecodeInstructionSink: ~Copyable {
    // What a jump to a label not yet placed refers to the label by.
    associatedtype Label

    // The offset the next instruction starts at.
    var instructionPosition: Int { get }

    mutating func appendInstruction(_ bytes: Span<UInt8>)
    mutating func patchInstruction(at offset: Int, _ bytes: Span<UInt8>)
    func instructionByte(at offset: Int) -> UInt8

    mutating func recordOpcode(_ opcodeID: OpcodeID)
    mutating func addMetadata(for opcodeID: OpcodeID) -> UInt32
    mutating func setUsesCheckpoints()

    // Records that the jump starting at `instructionOffset` targets `label`, which patches it when placed.
    mutating func addUnresolvedJump(to label: Label, at instructionOffset: Int)
}

// A jump target, as a label is bound when the jump is emitted.
enum BoundLabel<Label> {
    // A target relative to the jump.
    case offset(Int32)
    // A label already placed, at an offset in the instruction stream.
    case placed(at: Int)
    // A label not yet placed: written as 0 and patched when it is.
    case unplaced(Label)

    func relativeTarget(from instructionPosition: Int) -> Int32 {
        switch self {
        case .offset(let target):
            target
        case .placed(let location):
            Int32(truncatingIfNeeded: location - instructionPosition)
        case .unplaced:
            0
        }
    }
}

extension BytecodeInstructionSink where Self: ~Copyable {
    mutating func addUnresolvedJump(from label: BoundLabel<Label>, at instructionOffset: Int) {
        if case .unplaced(let label) = label {
            addUnresolvedJump(to: label, at: instructionOffset)
        }
    }

    // Writes `value` over operand `index` of the instruction at `offset`, in the size it was emitted in, or the value
    // `fallback` gives when `value` does not fit that size.
    mutating func setOperand<Operand: BytecodeOperand>(
        _ value: Operand,
        index: Int,
        ofInstruction opcodeID: OpcodeID,
        at offset: Int,
        orElse fallback: () -> Operand
    ) {
        let size = OpcodeSize(ofInstructionStartingWith: instructionByte(at: offset))
        assert(instructionByte(at: offset + size.firstOperandOffset - 1) == opcodeID.rawValue)
        let operand = value.fits(in: size) ? value : fallback()
        var bytes = InlineArray<4, UInt8>(repeating: 0)
        bytes.storeOperand(operand, at: 0, size: size)
        patchInstruction(at: offset + size.firstOperandOffset + index * size.rawValue, bytes.span.extracting(0..<size.rawValue))
    }
}

// An operand type of BytecodeList.rb, encoded as Fits<T, size> encodes it.
protocol BytecodeOperand {
    // Fits<T, size>::check.
    func fits(in size: OpcodeSize) -> Bool
    // Fits<T, size>::convert, as the bits of the size's unsigned type.
    func encoded(for size: OpcodeSize) -> UInt32
}

extension InlineArray where Element == UInt8 {
    @inline(always)
    mutating func storeOperand<Operand: BytecodeOperand>(_ operand: Operand, at index: Int, size: OpcodeSize) {
        let bits = operand.encoded(for: size)
        for byte in 0..<size.rawValue {
            self[index + byte] = UInt8(truncatingIfNeeded: bits >> (byte * 8))
        }
    }
}

// MARK: Integers

// An integer of the size's width is copied; another must be in the range of the size's type of its signedness.
extension BytecodeOperand where Self: FixedWidthInteger {
    func fits(in size: OpcodeSize) -> Bool {
        if Self.bitWidth == size.bitWidth {
            return true
        }
        let value = Int64(self)
        if Self.isSigned {
            return value >= -(1 << (size.bitWidth - 1)) && value < 1 << (size.bitWidth - 1)
        }
        return value < 1 << size.bitWidth
    }

    func encoded(for size: OpcodeSize) -> UInt32 {
        UInt32(truncatingIfNeeded: self) & UInt32(truncatingIfNeeded: (1 << size.bitWidth) - 1)
    }
}

extension UInt8: BytecodeOperand {}
extension UInt16: BytecodeOperand {}
extension UInt32: BytecodeOperand {}
extension Int8: BytecodeOperand {}
extension Int16: BytecodeOperand {}
extension Int32: BytecodeOperand {}

extension Bool: BytecodeOperand {
    func fits(in size: OpcodeSize) -> Bool {
        true
    }

    func encoded(for size: OpcodeSize) -> UInt32 {
        self ? 1 : 0
    }
}

// An enumeration is encoded as its underlying type.
extension BytecodeOperand where Self: RawRepresentable, RawValue: BytecodeOperand {
    func fits(in size: OpcodeSize) -> Bool {
        rawValue.fits(in: size)
    }

    func encoded(for size: OpcodeSize) -> UInt32 {
        rawValue.encoded(for: size)
    }
}

extension JSC.DebugHookType: BytecodeOperand {}
extension JSC.ErrorTypeWithExtension: BytecodeOperand {}
extension JSC.JSType: BytecodeOperand {}
extension JSC.ProfileTypeBytecodeFlag: BytecodeOperand {}
extension JSC.ResolveType: BytecodeOperand {}

// MARK: Operand classes

// Narrow:
// -128..-1  local variables
//    0..15  arguments
//   16..127 constants
//
// Wide16:
// -2**15..-1  local variables
//      0..64  arguments
//     64..2**15-1 constants
extension JSC.VirtualRegister: BytecodeOperand {
    private static func firstConstantIndex(for size: OpcodeSize) -> Int32 {
        size == .narrow ? 16 : 64
    }

    func fits(in size: OpcodeSize) -> Bool {
        if size == .wide32 {
            return true
        }
        let firstConstantIndex = Self.firstConstantIndex(for: size)
        if isConstant() {
            return Int64(firstConstantIndex) + Int64(toConstantIndex()) < 1 << (size.bitWidth - 1)
        }
        return Int64(offset()) >= -(1 << (size.bitWidth - 1)) && offset() < firstConstantIndex
    }

    func encoded(for size: OpcodeSize) -> UInt32 {
        if size == .wide32 || !isConstant() {
            return offset().encoded(for: size)
        }
        return (Self.firstConstantIndex(for: size) + toConstantIndex()).encoded(for: size)
    }
}

extension JSC.SymbolTableOrScopeDepth: BytecodeOperand {
    func fits(in size: OpcodeSize) -> Bool {
        raw().fits(in: size)
    }

    func encoded(for size: OpcodeSize) -> UInt32 {
        raw().encoded(for: size)
    }
}

extension JSC.GetPutInfo: BytecodeOperand {
    // isStrict, resolve type, initialization mode and resolve mode, as 0|0000|00|0.
    func fits(in size: OpcodeSize) -> Bool {
        if size == .wide32 {
            return true
        }
        return resolveType().rawValue < 1 << 4 && initializationMode().rawValue < 1 << 2 && resolveMode().rawValue < 1 << 1
    }

    func encoded(for size: OpcodeSize) -> UInt32 {
        if size == .wide32 {
            return operand()
        }
        let isStrict: UInt32 = ecmaMode().isStrict() ? 1 : 0
        return isStrict << 7 | UInt32(resolveType().rawValue) << 3 | UInt32(initializationMode().rawValue) << 1
            | UInt32(resolveMode().rawValue)
    }
}

extension JSC.PutByIdFlags: BytecodeOperand {
    // isStrict and isDirect, as 000000|0|0.
    func fits(in size: OpcodeSize) -> Bool {
        true
    }

    func encoded(for size: OpcodeSize) -> UInt32 {
        (ecmaMode().isStrict() ? 2 : 0) | (isDirect() ? 1 : 0)
    }
}

extension JSC.ResultType: BytecodeOperand {
    func fits(in size: OpcodeSize) -> Bool {
        true
    }

    func encoded(for size: OpcodeSize) -> UInt32 {
        UInt32(bits())
    }
}

extension JSC.OperandTypes: BytecodeOperand {
    // In a narrow instruction, each type in 4 bits, the unknown type as 0.
    private static let typeWidth: UInt32 = 4
    private static let maxType: UInt32 = (1 << typeWidth) - 1

    private var narrowTypes: (first: UInt32, second: UInt32) {
        let unknown = UInt32(JSC.ResultType.unknownType().bits())
        let firstType = UInt32(first().bits())
        let secondType = UInt32(second().bits())
        return (firstType == unknown ? 0 : firstType, secondType == unknown ? 0 : secondType)
    }

    func fits(in size: OpcodeSize) -> Bool {
        guard size == .narrow else {
            return true
        }
        let types = narrowTypes
        return types.first <= Self.maxType && types.second <= Self.maxType
    }

    func encoded(for size: OpcodeSize) -> UInt32 {
        guard size == .narrow else {
            return UInt32(first().bits()) | UInt32(second().bits()) << 8
        }
        let types = narrowTypes
        return types.first << Self.typeWidth | types.second
    }
}

extension JSC.ECMAMode: BytecodeOperand {
    func fits(in size: OpcodeSize) -> Bool {
        true
    }

    func encoded(for size: OpcodeSize) -> UInt32 {
        UInt32(value())
    }
}

extension JSC.PrivateFieldPutKind: BytecodeOperand {
    func fits(in size: OpcodeSize) -> Bool {
        true
    }

    func encoded(for size: OpcodeSize) -> UInt32 {
        UInt32(value())
    }
}
