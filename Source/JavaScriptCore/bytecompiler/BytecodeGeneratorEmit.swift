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

internal import JSCSwiftBoundary

// MARK: CallArguments

extension CallArguments {
    init(
        _ generator: inout BytecodeGenerator,
        _ argumentsNode: ArgumentsNode?,
        additionalArguments: UInt32 = 0,
        in context: inout GeneratorContext
    ) {
        self.argumentsNode = argumentsNode
        // 'this' register.
        var argumentCountIncludingThis = 1 + Int(additionalArguments)
        var node = argumentsNode?.listNode
        while let current = node {
            argumentCountIncludingThis += 1
            guard case .argumentList(let list) = generator.arena[current].kind else {
                preconditionFailure("an argument list holds only argument list nodes")
            }
            node = list.next
        }

        assert(JSC.stackAlignmentRegisters() == 2)
        var argvSize = argumentCountIncludingThis
        if (Int(callFrameHeaderSizeInRegisters) + argvSize) % Int(JSC.stackAlignmentRegisters()) != 0 {
            argvSize += 1
        }
        // For stackOffset adjustment case.
        argvSize += 1

        // Do not initialize index 0. The temporaries fill the slots from the last one down, so the first allocated
        // is the highest index.
        var temporaries: [RegisterID] = []
        temporaries.reserveCapacity(argvSize)
        generator.newTemporaries(argvSize - 1, in: &context) { temporaries.append($0) }
        var slots = temporaries.reversed() as [RegisterID]
        for slot in slots {
            generator.registers.ref(slot)
        }

        // We initialize 0 based on offset. And adjust m_argv based on that.
        if (-slots[0].index + callFrameHeaderSizeInRegisters) % Int32(JSC.stackAlignmentRegisters()) != 0 {
            let first = generator.newTemporary(in: &context)
            generator.registers.ref(first)
            slots.insert(first, at: 0)
            argv = Array(slots.prefix(argumentCountIncludingThis))
        } else {
            argv = Array(slots.prefix(argumentCountIncludingThis))
        }
        allocatedRegisters = slots
    }

    // The C++'s destructor: releases every allocated register.
    consuming func release(in generator: inout BytecodeGenerator) {
        for register in allocatedRegisters {
            generator.registers.deref(register)
        }
    }
}

// MARK: Constants

extension BytecodeGenerator {
    // The register of constant pool entry `index`.
    @inline(always)
    private func constantRegister(_ index: UInt32) -> RegisterID {
        registers.constant(Int(index), JSC.VirtualRegister(JSC.FirstConstantRegisterIndex + Int32(index)))
    }

    mutating func addConstantIndex(in context: inout GeneratorContext) -> UInt32 {
        let index = UInt32(nextConstantOffset)
        _ = registers.newConstant(JSC.VirtualRegister(JSC.FirstConstantRegisterIndex + nextConstantOffset))
        nextConstantOffset += 1
        return index
    }

    func hasConstant(_ identifier: JSC.Identifier) -> Bool {
        identifierMap[key(of: identifier)] != nil
    }

    mutating func addConstant(_ identifier: JSC.Identifier, in context: inout GeneratorContext) -> UInt32 {
        let key = key(of: identifier)
        if let index = identifierMap[key] {
            return index
        }
        let index = context.addIdentifier(identifier)
        identifierMap[key] = index
        return index
    }

    // We can't hash JSValue(), so we use a dedicated data member to cache it.
    mutating func addConstantEmptyValue(in context: inout GeneratorContext) -> RegisterID {
        if let emptyValueRegister {
            return emptyValueRegister
        }
        let index = addConstantIndex(in: &context)
        let added = context.addConstant(GeneratorContext.encodedEmpty(), .Other)
        assert(added == index)
        let register = constantRegister(index)
        emptyValueRegister = register
        return register
    }

    mutating func addConstantValue(
        _ value: JSC.EncodedJSValue,
        _ representation: JSC.SourceCodeRepresentation = .Other,
        in context: inout GeneratorContext
    ) -> RegisterID {
        if value == GeneratorContext.encodedEmpty() {
            return addConstantEmptyValue(in: &context)
        }

        let value = representation == .Double ? GeneratorContext.encodedAsDoubleIfInt32(value) : value
        let key = ConstantKey(encodedValue: UInt64(bitPattern: value), representation: representation)
        if let index = jsValueMap[key] {
            return constantRegister(index)
        }
        let index = addConstantIndex(in: &context)
        jsValueMap[key] = index
        let added = context.addConstant(value, representation)
        assert(added == index)
        return constantRegister(index)
    }

    @discardableResult
    mutating func moveLinkTimeConstant(_ dst: RegisterID?, _ type: JSC.LinkTimeConstant, in context: inout GeneratorContext) -> RegisterID {
        let constant: RegisterID
        if let existing = linkTimeConstantRegisters[Int32(type.rawValue)] {
            constant = existing
        } else {
            let index = addConstantIndex(in: &context)
            let added = context.addLinkTimeConstant(type)
            assert(added == index)
            constant = constantRegister(index)
            linkTimeConstantRegisters[Int32(type.rawValue)] = constant
        }
        guard let dst else {
            return constant
        }
        return move(dst, constant, in: &context) ?? constant
    }

    @discardableResult
    mutating func moveEmptyValue(_ dst: RegisterID?, in context: inout GeneratorContext) -> RegisterID {
        let emptyValue = addConstantEmptyValue(in: &context)
        registers.ref(emptyValue)
        defer { registers.deref(emptyValue) }
        return move(dst, emptyValue, in: &context) ?? emptyValue
    }

    mutating func addStringConstant(_ identifier: JSC.Identifier, in context: inout GeneratorContext) -> JSC.EncodedJSValue {
        let key = key(of: identifier)
        if let string = stringMap[key] {
            return string
        }
        let string = context.makeString(identifier)
        stringMap[key] = string
        _ = addConstantValue(string, in: &context)
        return string
    }

    mutating func addBigIntConstant(
        _ identifier: JSC.Identifier,
        radix: UInt8,
        sign: Bool,
        in context: inout GeneratorContext
    ) -> JSC.EncodedJSValue {
        let key = BigIntKey(identifier: key(of: identifier), radix: radix, sign: sign)
        if let bigInt = bigIntMap[key] {
            return bigInt
        }
        let bigInt = context.makeBigInt(identifier, radix, sign)
        _ = addConstantValue(bigInt, in: &context)
        bigIntMap[key] = bigInt
        return bigInt
    }

    // The template strings appended to the context so far become the descriptor; the context keeps the descriptor
    // set and the per-end-offset map.
    mutating func addTemplateObjectConstant(endOffset: Int32, in context: inout GeneratorContext) -> RegisterID {
        let index = addConstantIndex(in: &context)
        let added = context.takeTemplateStringsAsConstant(endOffset)
        assert(added == index)
        return constantRegister(index)
    }

    // MARK: Loads

    @discardableResult
    mutating func emitLoad(_ dst: RegisterID?, _ value: Bool, in context: inout GeneratorContext) -> RegisterID? {
        emitLoad(dst, GeneratorContext.encodedBoolean(value), in: &context)
    }

    @discardableResult
    mutating func emitLoad(_ dst: RegisterID?, _ identifier: JSC.Identifier, in context: inout GeneratorContext) -> RegisterID? {
        let key = key(of: identifier)
        let string: JSC.EncodedJSValue
        if let existing = stringMap[key] {
            string = existing
        } else {
            string = context.makeOwnedString(identifier)
            stringMap[key] = string
        }
        return emitLoad(dst, string, in: &context)
    }

    @discardableResult
    mutating func emitLoad(
        _ dst: RegisterID?,
        _ value: JSC.EncodedJSValue,
        _ representation: JSC.SourceCodeRepresentation = .Other,
        in context: inout GeneratorContext
    ) -> RegisterID? {
        let constant = addConstantValue(value, representation, in: &context)
        if let dst {
            return move(dst, constant, in: &context)
        }
        return constant
    }

    @discardableResult
    mutating func emitLoad(_ dst: RegisterID?, excludedList: [JSC.Identifier], in context: inout GeneratorContext) -> RegisterID? {
        for identifier in excludedList {
            context.identifierListAppend(identifier)
        }
        let setIndex = context.takeIdentifierListAsSetConstant()
        return emitLoad(dst, GeneratorContext.encodedNumber(setIndex), in: &context)
    }

    @discardableResult
    mutating func emitMove(_ dst: RegisterID, _ src: RegisterID, in context: inout GeneratorContext) -> RegisterID {
        staticPropertyAnalyzer.mov(dst, src, sink: &sink, context: &context)
        if canDoPeepholeOptimization && sink.lastOpcodeID == OpMov.opcodeID {
            let op = OpMov.decode(at: sink.lastInstruction.offset, of: &sink, context: &context)
            if op.dst == dst.virtualRegister {
                rewind(in: &context)
            }
        }
        OpMov.emit(into: &sink, context: &context, dst: dst.virtualRegister, src: src.virtualRegister)
        return dst
    }
}

// MARK: Unary, binary and equality ops

extension BytecodeGenerator {
    // The template emitUnaryOp<UnaryOp>: the unary ops but op_negate, op_bitnot, op_to_number and op_to_numeric, chosen
    // by their opcode.
    @discardableResult
    mutating func emitUnaryOp(_ opcodeID: OpcodeID, dst: RegisterID, _ src: RegisterID, in context: inout GeneratorContext) -> RegisterID {
        switch opcodeID {
        case OpNot.opcodeID:
            OpNot.emit(into: &sink, context: &context, dst: dst.virtualRegister, operand: src.virtualRegister)
        case OpToString.opcodeID:
            OpToString.emit(into: &sink, context: &context, dst: dst.virtualRegister, operand: src.virtualRegister)
        case OpTypeof.opcodeID:
            OpTypeof.emit(into: &sink, context: &context, dst: dst.virtualRegister, value: src.virtualRegister)
        case OpEqNull.opcodeID:
            OpEqNull.emit(into: &sink, context: &context, dst: dst.virtualRegister, operand: src.virtualRegister)
        case OpNeqNull.opcodeID:
            OpNeqNull.emit(into: &sink, context: &context, dst: dst.virtualRegister, operand: src.virtualRegister)
        case OpUnsigned.opcodeID:
            let profileIndex = context.addUnaryArithProfile()
            OpUnsigned.emit(
                into: &sink,
                context: &context,
                dst: dst.virtualRegister,
                operand: src.virtualRegister,
                profileIndex: profileIndex
            )
        default:
            preconditionFailure("not a unary op emitUnaryOp<> takes")
        }
        return dst
    }

    @discardableResult
    mutating func emitUnaryOp(
        _ opcodeID: OpcodeID,
        dst: RegisterID,
        _ src: RegisterID,
        _ type: JSC.ResultType,
        in context: inout GeneratorContext
    ) -> RegisterID {
        switch opcodeID {
        case OpNot.opcodeID:
            emitUnaryOp(OpNot.opcodeID, dst: dst, src, in: &context)
        case OpNegate.opcodeID:
            let profileIndex = context.addUnaryArithProfile()
            OpNegate.emit(
                into: &sink,
                context: &context,
                dst: dst.virtualRegister,
                operand: src.virtualRegister,
                profileIndex: profileIndex,
                resultType: type
            )
        case OpBitnot.opcodeID:
            let profileIndex = context.addUnaryArithProfile()
            OpBitnot.emit(
                into: &sink,
                context: &context,
                dst: dst.virtualRegister,
                operand: src.virtualRegister,
                profileIndex: profileIndex
            )
        case OpToNumber.opcodeID:
            let profileIndex = context.addUnaryArithProfile()
            OpToNumber.emit(
                into: &sink,
                context: &context,
                dst: dst.virtualRegister,
                operand: src.virtualRegister,
                profileIndex: profileIndex
            )
        case OpToNumeric.opcodeID:
            let profileIndex = context.addUnaryArithProfile()
            OpToNumeric.emit(
                into: &sink,
                context: &context,
                dst: dst.virtualRegister,
                operand: src.virtualRegister,
                profileIndex: profileIndex
            )
        default:
            assertionFailure("not a unary op")
        }
        return dst
    }

    // The template emitBinaryOp<BinaryOp>: the instruction alone, with the arith profile the op takes. The ops that take
    // one take it here, in emission order.
    @discardableResult
    mutating func emitBinaryOpInstruction(
        _ opcodeID: OpcodeID,
        dst: RegisterID,
        _ src1: RegisterID,
        _ src2: RegisterID,
        _ types: JSC.OperandTypes = JSC.OperandTypes(),
        in context: inout GeneratorContext
    ) -> RegisterID {
        let (target, lhs, rhs) = (dst.virtualRegister, src1.virtualRegister, src2.virtualRegister)
        switch opcodeID {
        case OpAdd.opcodeID:
            let profileIndex = context.addBinaryArithProfile()
            OpAdd.emit(into: &sink, context: &context, dst: target, lhs: lhs, rhs: rhs, profileIndex: profileIndex, operandTypes: types)
        case OpMul.opcodeID:
            let profileIndex = context.addBinaryArithProfile()
            OpMul.emit(into: &sink, context: &context, dst: target, lhs: lhs, rhs: rhs, profileIndex: profileIndex, operandTypes: types)
        case OpSub.opcodeID:
            let profileIndex = context.addBinaryArithProfile()
            OpSub.emit(into: &sink, context: &context, dst: target, lhs: lhs, rhs: rhs, profileIndex: profileIndex, operandTypes: types)
        case OpDiv.opcodeID:
            let profileIndex = context.addBinaryArithProfile()
            OpDiv.emit(into: &sink, context: &context, dst: target, lhs: lhs, rhs: rhs, profileIndex: profileIndex, operandTypes: types)
        case OpBitand.opcodeID:
            let profileIndex = context.addBinaryArithProfile()
            OpBitand.emit(into: &sink, context: &context, dst: target, lhs: lhs, rhs: rhs, profileIndex: profileIndex, operandTypes: types)
        case OpBitor.opcodeID:
            let profileIndex = context.addBinaryArithProfile()
            OpBitor.emit(into: &sink, context: &context, dst: target, lhs: lhs, rhs: rhs, profileIndex: profileIndex, operandTypes: types)
        case OpBitxor.opcodeID:
            let profileIndex = context.addBinaryArithProfile()
            OpBitxor.emit(into: &sink, context: &context, dst: target, lhs: lhs, rhs: rhs, profileIndex: profileIndex, operandTypes: types)
        case OpLshift.opcodeID:
            let profileIndex = context.addBinaryArithProfile()
            OpLshift.emit(into: &sink, context: &context, dst: target, lhs: lhs, rhs: rhs, profileIndex: profileIndex)
        case OpRshift.opcodeID:
            let profileIndex = context.addBinaryArithProfile()
            OpRshift.emit(into: &sink, context: &context, dst: target, lhs: lhs, rhs: rhs, profileIndex: profileIndex)
        case OpEq.opcodeID:
            OpEq.emit(into: &sink, context: &context, dst: target, lhs: lhs, rhs: rhs)
        case OpNeq.opcodeID:
            OpNeq.emit(into: &sink, context: &context, dst: target, lhs: lhs, rhs: rhs)
        case OpStricteq.opcodeID:
            OpStricteq.emit(into: &sink, context: &context, dst: target, lhs: lhs, rhs: rhs)
        case OpNstricteq.opcodeID:
            OpNstricteq.emit(into: &sink, context: &context, dst: target, lhs: lhs, rhs: rhs)
        case OpLess.opcodeID:
            OpLess.emit(into: &sink, context: &context, dst: target, lhs: lhs, rhs: rhs)
        case OpLesseq.opcodeID:
            OpLesseq.emit(into: &sink, context: &context, dst: target, lhs: lhs, rhs: rhs)
        case OpGreater.opcodeID:
            OpGreater.emit(into: &sink, context: &context, dst: target, lhs: lhs, rhs: rhs)
        case OpGreatereq.opcodeID:
            OpGreatereq.emit(into: &sink, context: &context, dst: target, lhs: lhs, rhs: rhs)
        case OpBelow.opcodeID:
            OpBelow.emit(into: &sink, context: &context, dst: target, lhs: lhs, rhs: rhs)
        case OpBeloweq.opcodeID:
            OpBeloweq.emit(into: &sink, context: &context, dst: target, lhs: lhs, rhs: rhs)
        case OpMod.opcodeID:
            OpMod.emit(into: &sink, context: &context, dst: target, lhs: lhs, rhs: rhs)
        case OpPow.opcodeID:
            OpPow.emit(into: &sink, context: &context, dst: target, lhs: lhs, rhs: rhs)
        case OpUrshift.opcodeID:
            OpUrshift.emit(into: &sink, context: &context, dst: target, lhs: lhs, rhs: rhs)
        default:
            preconditionFailure("not a binary op")
        }
        return dst
    }

    // The emitBinaryOp taking an OpcodeID, with its peepholes: `typeof x < "u"` and `typeof x > "u"`, and an add of the
    // empty string, which becomes a conversion.
    @discardableResult
    mutating func emitBinaryOp(
        _ opcodeID: OpcodeID,
        dst: RegisterID,
        _ src1: RegisterID,
        _ src2: RegisterID,
        _ types: JSC.OperandTypes = JSC.OperandTypes(),
        in context: inout GeneratorContext
    ) -> RegisterID {
        switch opcodeID {
        case OpLess.opcodeID:
            if tryEmitTypeofIsUndefinedForStringComparison(isNotTypeofUndefined: true, dst: dst, src1, src2, in: &context) {
                return dst
            }
        case OpGreater.opcodeID:
            if tryEmitTypeofIsUndefinedForStringComparison(isNotTypeofUndefined: false, dst: dst, src1, src2, in: &context) {
                return dst
            }
        case OpAdd.opcodeID:
            if isConstantEmptyString(src1, in: &context) {
                emitToPrimitive(dst, src2, in: &context)
                return emitToString(dst, dst, in: &context)
            }
            if isConstantEmptyString(src2, in: &context) {
                emitToPrimitive(dst, src1, in: &context)
                return emitToString(dst, dst, in: &context)
            }
        default:
            break
        }
        return emitBinaryOpInstruction(opcodeID, dst: dst, src1, src2, types, in: &context)
    }

    private func isConstantEmptyString(_ src: RegisterID, in context: inout GeneratorContext) -> Bool {
        src.virtualRegister.isConstant() && context.constantStringKind(src.virtualRegister) == .Empty
    }

    // We treat `typeof x > "u"` as `typeof x === "undefined`
    private mutating func tryEmitTypeofIsUndefinedForStringComparison(
        isNotTypeofUndefined: Bool,
        dst: RegisterID,
        _ src1: RegisterID,
        _ src2: RegisterID,
        in context: inout GeneratorContext
    ) -> Bool {
        guard canDoPeepholeOptimization, sink.lastOpcodeID == OpTypeof.opcodeID else {
            return false
        }

        let op = OpTypeof.decode(at: sink.lastInstruction.offset, of: &sink, context: &context)
        guard src1.virtualRegister == op.dst, registers.isTemporary(src1), src2.virtualRegister.isConstant(),
            context.constantStringKind(src2.virtualRegister) == .U
        else {
            return false
        }

        rewind(in: &context)
        if isNotTypeofUndefined {
            let temp = newTemporary(in: &context)
            registers.ref(temp)
            defer { registers.deref(temp) }
            OpTypeofIsUndefined.emit(into: &sink, context: &context, dst: temp.virtualRegister, operand: op.value)
            emitUnaryOp(OpNot.opcodeID, dst: dst, temp, in: &context)
        } else {
            OpTypeofIsUndefined.emit(into: &sink, context: &context, dst: dst.virtualRegister, operand: op.value)
        }
        return true
    }

    mutating func emitEqualityOpImpl(_ dst: RegisterID, _ src1: RegisterID, _ src2: RegisterID, in context: inout GeneratorContext) -> Bool
    {
        guard canDoPeepholeOptimization, sink.lastOpcodeID == OpTypeof.opcodeID else {
            return false
        }

        let op = OpTypeof.decode(at: sink.lastInstruction.offset, of: &sink, context: &context)
        guard src1.virtualRegister == op.dst, registers.isTemporary(src1), src2.virtualRegister.isConstant() else {
            return false
        }

        let (target, value) = (dst.virtualRegister, op.value)
        switch context.constantStringKind(src2.virtualRegister) {
        case .Undefined:
            rewind(in: &context)
            OpTypeofIsUndefined.emit(into: &sink, context: &context, dst: target, operand: value)
        case .Boolean:
            rewind(in: &context)
            OpIsBoolean.emit(into: &sink, context: &context, dst: target, operand: value)
        case .Number:
            rewind(in: &context)
            OpIsNumber.emit(into: &sink, context: &context, dst: target, operand: value)
        case .String:
            rewind(in: &context)
            OpIsCellWithType.emit(into: &sink, context: &context, dst: target, operand: value, type: JSC.StringType)
        case .Symbol:
            rewind(in: &context)
            OpIsCellWithType.emit(into: &sink, context: &context, dst: target, operand: value, type: JSC.SymbolType)
        case .BigInt:
            rewind(in: &context)
            OpIsCellWithType.emit(into: &sink, context: &context, dst: target, operand: value, type: JSC.HeapBigIntType)
        case .Object:
            rewind(in: &context)
            OpTypeofIsObject.emit(into: &sink, context: &context, dst: target, operand: value)
        case .Function:
            rewind(in: &context)
            OpTypeofIsFunction.emit(into: &sink, context: &context, dst: target, operand: value)
        default:
            return false
        }
        return true
    }
}

// MARK: Conversions

extension BytecodeGenerator {
    mutating func emitToObject(
        _ dst: RegisterID,
        _ src: RegisterID,
        message: JSC.Identifier,
        in context: inout GeneratorContext
    ) -> RegisterID {
        let messageIndex = addConstant(message, in: &context)
        let valueProfile = nextValueProfileIndex(in: &context)
        OpToObject.emit(
            into: &sink,
            context: &context,
            dst: dst.virtualRegister,
            operand: src.virtualRegister,
            message: messageIndex,
            valueProfile: valueProfile
        )
        return dst
    }

    @discardableResult
    mutating func emitToNumber(_ dst: RegisterID, _ src: RegisterID, in context: inout GeneratorContext) -> RegisterID {
        emitUnaryOp(OpToNumber.opcodeID, dst: dst, src, JSC.ResultType.unknownType(), in: &context)
    }

    @discardableResult
    mutating func emitToNumeric(_ dst: RegisterID, _ src: RegisterID, in context: inout GeneratorContext) -> RegisterID {
        emitUnaryOp(OpToNumeric.opcodeID, dst: dst, src, JSC.ResultType.unknownType(), in: &context)
    }

    @discardableResult
    mutating func emitToString(_ dst: RegisterID, _ src: RegisterID, in context: inout GeneratorContext) -> RegisterID {
        emitUnaryOp(OpToString.opcodeID, dst: dst, src, in: &context)
    }

    mutating func emitTypeOf(_ dst: RegisterID, _ src: RegisterID, in context: inout GeneratorContext) -> RegisterID {
        emitUnaryOp(OpTypeof.opcodeID, dst: dst, src, in: &context)
    }

    @discardableResult
    mutating func emitToThis(_ srcDst: RegisterID, in context: inout GeneratorContext) -> RegisterID {
        let killed = kill(srcDst, in: &context)
        let valueProfile = nextValueProfileIndex(in: &context)
        OpToThis.emit(into: &sink, context: &context, srcDst: killed.virtualRegister, ecmaMode: ecmaMode, valueProfile: valueProfile)
        return srcDst
    }

    @discardableResult
    mutating func emitInc(_ srcDst: RegisterID, in context: inout GeneratorContext) -> RegisterID {
        let profileIndex = context.addUnaryArithProfile()
        OpInc.emit(into: &sink, context: &context, srcDst: srcDst.virtualRegister, profileIndex: profileIndex)
        return srcDst
    }

    @discardableResult
    mutating func emitDec(_ srcDst: RegisterID, in context: inout GeneratorContext) -> RegisterID {
        let profileIndex = context.addUnaryArithProfile()
        OpDec.emit(into: &sink, context: &context, srcDst: srcDst.virtualRegister, profileIndex: profileIndex)
        return srcDst
    }

    mutating func emitStrcat(_ dst: RegisterID, _ src: RegisterID, count: Int32, in context: inout GeneratorContext) -> RegisterID {
        OpStrcat.emit(into: &sink, context: &context, dst: dst.virtualRegister, src: src.virtualRegister, count: count)
        return dst
    }

    mutating func emitToPrimitive(_ dst: RegisterID, _ src: RegisterID, in context: inout GeneratorContext) {
        OpToPrimitive.emit(into: &sink, context: &context, dst: dst.virtualRegister, src: src.virtualRegister)
    }

    @discardableResult
    mutating func emitToPropertyKey(_ dst: RegisterID, _ src: RegisterID, in context: inout GeneratorContext) -> RegisterID {
        OpToPropertyKey.emit(into: &sink, context: &context, dst: dst.virtualRegister, src: src.virtualRegister)
        return dst
    }

    @discardableResult
    mutating func emitToPropertyKeyOrNumber(_ dst: RegisterID, _ src: RegisterID, in context: inout GeneratorContext) -> RegisterID {
        OpToPropertyKeyOrNumber.emit(into: &sink, context: &context, dst: dst.virtualRegister, src: src.virtualRegister)
        return dst
    }

    mutating func emitInstanceof(
        _ dst: RegisterID,
        value: RegisterID,
        constructor: RegisterID,
        hasInstanceOrPrototype: RegisterID,
        in context: inout GeneratorContext
    ) -> RegisterID {
        let hasInstanceValueProfile = nextValueProfileIndex(in: &context)
        let prototypeValueProfile = nextValueProfileIndex(in: &context)
        OpInstanceof.emit(
            into: &sink,
            context: &context,
            dst: dst.virtualRegister,
            value: value.virtualRegister,
            constructor: constructor.virtualRegister,
            hasInstanceOrPrototype: hasInstanceOrPrototype.virtualRegister,
            hasInstanceValueProfile: hasInstanceValueProfile,
            prototypeValueProfile: prototypeValueProfile
        )
        return dst
    }

    mutating func emitIdWithProfile(_ src: RegisterID, profile: JSC.SpeculatedType, in context: inout GeneratorContext) -> RegisterID {
        OpIdentityWithProfile.emit(
            into: &sink,
            context: &context,
            srcDst: src.virtualRegister,
            topProfile: UInt32(truncatingIfNeeded: profile >> 32),
            bottomProfile: UInt32(truncatingIfNeeded: profile)
        )
        return src
    }

    mutating func emitGetArgument(_ dst: RegisterID, index: Int32, in context: inout GeneratorContext) -> RegisterID {
        let valueProfile = nextValueProfileIndex(in: &context)
        // Including |this|.
        OpGetArgument.emit(into: &sink, context: &context, dst: dst.virtualRegister, index: index &+ 1, valueProfile: valueProfile)
        return dst
    }

    mutating func emitSuperSamplerBegin(in context: inout GeneratorContext) {
        OpSuperSamplerBegin.emit(into: &sink, context: &context)
    }

    mutating func emitSuperSamplerEnd(in context: inout GeneratorContext) {
        OpSuperSamplerEnd.emit(into: &sink, context: &context)
    }

    mutating func emitUnreachable(in context: inout GeneratorContext) {
        OpUnreachable.emit(into: &sink, context: &context)
    }

    mutating func emitProfileControlFlow(_ textOffset: Int32, in context: inout GeneratorContext) {
        if shouldEmitControlFlowProfilerHooks {
            precondition(textOffset >= 0)

            OpProfileControlFlow.emit(into: &sink, context: &context, textOffset: textOffset)
            context.addOpProfileControlFlowBytecodeOffset(UInt32(sink.lastInstruction.offset))
        }
    }
}

// MARK: Object, array and generator creation

extension BytecodeGenerator {
    mutating func emitCreateThis(_ dst: RegisterID, in context: inout GeneratorContext) -> RegisterID {
        OpCreateThis.emit(into: &sink, context: &context, dst: dst.virtualRegister, callee: dst.virtualRegister, inlineCapacity: 0)
        staticPropertyAnalyzer.createThis(dst, instructionAt: sink.lastInstruction.offset)
        return dst
    }

    mutating func emitCreatePromise(_ dst: RegisterID, newTarget: RegisterID, in context: inout GeneratorContext) -> RegisterID {
        OpCreatePromise.emit(into: &sink, context: &context, dst: dst.virtualRegister, callee: newTarget.virtualRegister)
        return dst
    }

    mutating func emitNewPromise(_ dst: RegisterID, in context: inout GeneratorContext) -> RegisterID {
        OpNewPromise.emit(into: &sink, context: &context, dst: dst.virtualRegister)
        return dst
    }

    mutating func emitCreateGenerator(_ dst: RegisterID, newTarget: RegisterID, in context: inout GeneratorContext) -> RegisterID {
        OpCreateGenerator.emit(into: &sink, context: &context, dst: dst.virtualRegister, callee: newTarget.virtualRegister)
        return dst
    }

    mutating func emitNewGenerator(_ dst: RegisterID, in context: inout GeneratorContext) -> RegisterID {
        OpNewGenerator.emit(into: &sink, context: &context, dst: dst.virtualRegister)
        return dst
    }

    mutating func emitNewAsyncFunctionGenerator(_ dst: RegisterID, in context: inout GeneratorContext) -> RegisterID {
        OpNewAsyncFunctionGenerator.emit(into: &sink, context: &context, dst: dst.virtualRegister)
        return dst
    }

    mutating func emitCreateAsyncGenerator(_ dst: RegisterID, newTarget: RegisterID, in context: inout GeneratorContext) -> RegisterID {
        OpCreateAsyncGenerator.emit(into: &sink, context: &context, dst: dst.virtualRegister, callee: newTarget.virtualRegister)
        return dst
    }

    mutating func emitNewObject(_ dst: RegisterID, in context: inout GeneratorContext) -> RegisterID {
        OpNewObject.emit(into: &sink, context: &context, dst: dst.virtualRegister, inlineCapacity: 0)
        staticPropertyAnalyzer.newObject(dst, instructionAt: sink.lastInstruction.offset, sink: &sink, context: &context)
        return dst
    }

    // `constantArray` is the constant the context made of the values appended to it (takeConstantArrayAsConstant):
    // the cell is new, so the C++'s addConstantValue always adds it.
    mutating func emitNewArrayBuffer(
        _ dst: RegisterID,
        constantArray: UInt32,
        recommendedIndexingType: JSC.IndexingType,
        in context: inout GeneratorContext
    ) -> RegisterID {
        let index = addConstantIndex(in: &context)
        assert(index == constantArray)
        OpNewArrayBuffer.emit(
            into: &sink,
            context: &context,
            dst: dst.virtualRegister,
            immutableButterfly: constantRegister(index).virtualRegister,
            recommendedIndexingType: recommendedIndexingType
        )
        return dst
    }

    mutating func emitNewArrayWithSize(_ dst: RegisterID, length: RegisterID, in context: inout GeneratorContext) -> RegisterID {
        OpNewArrayWithSize.emit(into: &sink, context: &context, dst: dst.virtualRegister, length: length.virtualRegister)
        return dst
    }

    mutating func emitNewArrayWithSpecies(
        _ dst: RegisterID,
        length: RegisterID,
        array: RegisterID,
        in context: inout GeneratorContext
    ) -> RegisterID {
        let valueProfile = nextValueProfileIndex(in: &context)
        OpNewArrayWithSpecies.emit(
            into: &sink,
            context: &context,
            dst: dst.virtualRegister,
            length: length.virtualRegister,
            array: array.virtualRegister,
            valueProfile: valueProfile
        )
        return dst
    }

    // `regExpConstant` is the constant the context made of the literal (addRegExpConstant): the cell is new, so the
    // C++'s addConstantValue always adds it.
    mutating func emitNewRegExp(_ dst: RegisterID, regExpConstant: UInt32, in context: inout GeneratorContext) -> RegisterID {
        let index = addConstantIndex(in: &context)
        assert(index == regExpConstant)
        OpNewRegExp.emit(into: &sink, context: &context, dst: dst.virtualRegister, regexp: constantRegister(index).virtualRegister)
        return dst
    }
}

// MARK: Property access

extension BytecodeGenerator {
    // The innermost for-in context enumerating into `property`, if any.
    private func forInContextIndex(enumerating property: RegisterID) -> Int? {
        forInContextStack.lastIndex { $0.local == property }
    }

    private mutating func assertNotIndex(_ property: JSC.Identifier, in context: inout GeneratorContext) {
        assert(Optional(fromCxx: context.parseIndex(property)) == nil, "Indexed properties should be handled with get_by_val.")
    }

    mutating func emitInByVal(_ dst: RegisterID, property: RegisterID, base: RegisterID, in context: inout GeneratorContext) -> RegisterID {
        if let index = forInContextIndex(enumerating: property) {
            let forIn = forInContextStack[index]
            OpEnumeratorInByVal.emit(
                into: &sink,
                context: &context,
                dst: dst.virtualRegister,
                base: base.virtualRegister,
                mode: forIn.mode.virtualRegister,
                propertyName: property.virtualRegister,
                index: forIn.propertyOffset.virtualRegister,
                enumerator: forIn.enumerator.virtualRegister,
                size: .wide32
            )
            forInContextStack[index].addInInst(UInt32(sink.lastInstruction.offset), propertyRegIndex: property.index)
            return dst
        }
        OpInByVal.emit(
            into: &sink,
            context: &context,
            dst: dst.virtualRegister,
            base: base.virtualRegister,
            property: property.virtualRegister
        )
        return dst
    }

    mutating func emitInById(
        _ dst: RegisterID,
        base: RegisterID,
        property: JSC.Identifier,
        in context: inout GeneratorContext
    ) -> RegisterID {
        let propertyIndex = addConstant(property, in: &context)
        OpInById.emit(into: &sink, context: &context, dst: dst.virtualRegister, base: base.virtualRegister, property: propertyIndex)
        return dst
    }

    mutating func emitGetLength(_ dst: RegisterID, base: RegisterID, in context: inout GeneratorContext) -> RegisterID {
        let killed = kill(dst, in: &context)
        let valueProfile = nextValueProfileIndex(in: &context)
        OpGetLength.emit(
            into: &sink,
            context: &context,
            dst: killed.virtualRegister,
            base: base.virtualRegister,
            valueProfile: valueProfile
        )
        return dst
    }

    mutating func emitGetById(
        _ dst: RegisterID,
        base: RegisterID,
        property: JSC.Identifier,
        in context: inout GeneratorContext
    ) -> RegisterID {
        assertNotIndex(property, in: &context)
        if key(of: property) == key(of: context.commonIdentifier(.Length)) {
            return emitGetLength(dst, base: base, in: &context)
        }
        let killed = kill(dst, in: &context)
        let propertyIndex = addConstant(property, in: &context)
        let valueProfile = nextValueProfileIndex(in: &context)
        OpGetById.emit(
            into: &sink,
            context: &context,
            dst: killed.virtualRegister,
            base: base.virtualRegister,
            property: propertyIndex,
            valueProfile: valueProfile
        )
        return dst
    }

    mutating func emitGetById(
        _ dst: RegisterID,
        base: RegisterID,
        thisValue: RegisterID,
        property: JSC.Identifier,
        in context: inout GeneratorContext
    ) -> RegisterID {
        assertNotIndex(property, in: &context)
        let killed = kill(dst, in: &context)
        let propertyIndex = addConstant(property, in: &context)
        let valueProfile = nextValueProfileIndex(in: &context)
        OpGetByIdWithThis.emit(
            into: &sink,
            context: &context,
            dst: killed.virtualRegister,
            base: base.virtualRegister,
            thisValue: thisValue.virtualRegister,
            property: propertyIndex,
            valueProfile: valueProfile
        )
        return dst
    }

    mutating func emitDirectGetById(
        _ dst: RegisterID,
        base: RegisterID,
        property: JSC.Identifier,
        in context: inout GeneratorContext
    ) -> RegisterID {
        assertNotIndex(property, in: &context)
        let killed = kill(dst, in: &context)
        let propertyIndex = addConstant(property, in: &context)
        let valueProfile = nextValueProfileIndex(in: &context)
        OpGetByIdDirect.emit(
            into: &sink,
            context: &context,
            dst: killed.virtualRegister,
            base: base.virtualRegister,
            property: propertyIndex,
            valueProfile: valueProfile
        )
        return dst
    }

    @discardableResult
    mutating func emitPutById(
        _ base: RegisterID,
        property: JSC.Identifier,
        value: RegisterID,
        in context: inout GeneratorContext
    ) -> RegisterID {
        assertNotIndex(property, in: &context)
        let propertyIndex = addConstant(property, in: &context)
        staticPropertyAnalyzer.putById(base, propertyIndex: propertyIndex)
        // is not direct
        OpPutById.emit(
            into: &sink,
            context: &context,
            base: base.virtualRegister,
            property: propertyIndex,
            value: value.virtualRegister,
            flags: JSC.PutByIdFlags.create(ecmaMode)
        )
        return value
    }

    @discardableResult
    mutating func emitPutById(
        _ base: RegisterID,
        thisValue: RegisterID,
        property: JSC.Identifier,
        value: RegisterID,
        in context: inout GeneratorContext
    ) -> RegisterID {
        assertNotIndex(property, in: &context)
        let propertyIndex = addConstant(property, in: &context)
        OpPutByIdWithThis.emit(
            into: &sink,
            context: &context,
            base: base.virtualRegister,
            thisValue: thisValue.virtualRegister,
            property: propertyIndex,
            value: value.virtualRegister,
            ecmaMode: ecmaMode
        )
        return value
    }

    @discardableResult
    mutating func emitDirectPutById(
        _ base: RegisterID,
        property: JSC.Identifier,
        value: RegisterID,
        in context: inout GeneratorContext
    ) -> RegisterID {
        assertNotIndex(property, in: &context)
        let propertyIndex = addConstant(property, in: &context)
        staticPropertyAnalyzer.putById(base, propertyIndex: propertyIndex)
        OpPutById.emit(
            into: &sink,
            context: &context,
            base: base.virtualRegister,
            property: propertyIndex,
            value: value.virtualRegister,
            flags: JSC.PutByIdFlags.createDirect(ecmaMode)
        )
        return value
    }

    mutating func emitPutGetterById(
        _ base: RegisterID,
        property: JSC.Identifier,
        propertyDescriptorOptions: UInt32,
        getter: RegisterID,
        in context: inout GeneratorContext
    ) {
        let propertyIndex = addConstant(property, in: &context)
        staticPropertyAnalyzer.putById(base, propertyIndex: propertyIndex)
        OpPutGetterById.emit(
            into: &sink,
            context: &context,
            base: base.virtualRegister,
            property: propertyIndex,
            attributes: propertyDescriptorOptions,
            accessor: getter.virtualRegister
        )
    }

    mutating func emitPutSetterById(
        _ base: RegisterID,
        property: JSC.Identifier,
        propertyDescriptorOptions: UInt32,
        setter: RegisterID,
        in context: inout GeneratorContext
    ) {
        let propertyIndex = addConstant(property, in: &context)
        staticPropertyAnalyzer.putById(base, propertyIndex: propertyIndex)
        OpPutSetterById.emit(
            into: &sink,
            context: &context,
            base: base.virtualRegister,
            property: propertyIndex,
            attributes: propertyDescriptorOptions,
            accessor: setter.virtualRegister
        )
    }

    mutating func emitPutGetterSetter(
        _ base: RegisterID,
        property: JSC.Identifier,
        attributes: UInt32,
        getter: RegisterID,
        setter: RegisterID,
        in context: inout GeneratorContext
    ) {
        let propertyIndex = addConstant(property, in: &context)
        staticPropertyAnalyzer.putById(base, propertyIndex: propertyIndex)
        OpPutGetterSetterById.emit(
            into: &sink,
            context: &context,
            base: base.virtualRegister,
            property: propertyIndex,
            attributes: attributes,
            getter: getter.virtualRegister,
            setter: setter.virtualRegister
        )
    }

    mutating func emitPutGetterByVal(
        _ base: RegisterID,
        property: RegisterID,
        propertyDescriptorOptions: UInt32,
        getter: RegisterID,
        in context: inout GeneratorContext
    ) {
        OpPutGetterByVal.emit(
            into: &sink,
            context: &context,
            base: base.virtualRegister,
            property: property.virtualRegister,
            attributes: propertyDescriptorOptions,
            accessor: getter.virtualRegister
        )
    }

    mutating func emitPutSetterByVal(
        _ base: RegisterID,
        property: RegisterID,
        propertyDescriptorOptions: UInt32,
        setter: RegisterID,
        in context: inout GeneratorContext
    ) {
        OpPutSetterByVal.emit(
            into: &sink,
            context: &context,
            base: base.virtualRegister,
            property: property.virtualRegister,
            attributes: propertyDescriptorOptions,
            accessor: setter.virtualRegister
        )
    }

    mutating func emitDeleteById(
        _ dst: RegisterID,
        base: RegisterID,
        property: JSC.Identifier,
        in context: inout GeneratorContext
    ) -> RegisterID {
        let propertyIndex = addConstant(property, in: &context)
        OpDelById.emit(
            into: &sink,
            context: &context,
            dst: dst.virtualRegister,
            base: base.virtualRegister,
            property: propertyIndex,
            ecmaMode: ecmaMode
        )
        return dst
    }

    mutating func emitGetByVal(_ dst: RegisterID, base: RegisterID, property: RegisterID, in context: inout GeneratorContext) -> RegisterID
    {
        if let index = forInContextIndex(enumerating: property) {
            let forIn = forInContextStack[index]
            let killed = kill(dst, in: &context)
            let valueProfile = nextValueProfileIndex(in: &context)
            // FIXME: We should have a better bytecode rewriter that can resize chunks.
            OpEnumeratorGetByVal.emit(
                into: &sink,
                context: &context,
                dst: killed.virtualRegister,
                base: base.virtualRegister,
                mode: forIn.mode.virtualRegister,
                propertyName: property.virtualRegister,
                index: forIn.propertyOffset.virtualRegister,
                enumerator: forIn.enumerator.virtualRegister,
                valueProfile: valueProfile,
                size: .wide32
            )
            forInContextStack[index].addGetInst(UInt32(sink.lastInstruction.offset), propertyRegIndex: property.index)
            return dst
        }
        let killed = kill(dst, in: &context)
        let valueProfile = nextValueProfileIndex(in: &context)
        OpGetByVal.emit(
            into: &sink,
            context: &context,
            dst: killed.virtualRegister,
            base: base.virtualRegister,
            property: property.virtualRegister,
            valueProfile: valueProfile
        )
        return dst
    }

    mutating func emitGetByVal(
        _ dst: RegisterID,
        base: RegisterID,
        thisValue: RegisterID,
        property: RegisterID,
        in context: inout GeneratorContext
    ) -> RegisterID {
        let killed = kill(dst, in: &context)
        let valueProfile = nextValueProfileIndex(in: &context)
        OpGetByValWithThis.emit(
            into: &sink,
            context: &context,
            dst: killed.virtualRegister,
            base: base.virtualRegister,
            thisValue: thisValue.virtualRegister,
            property: property.virtualRegister,
            valueProfile: valueProfile
        )
        return dst
    }

    mutating func emitGetPrototypeOf(_ dst: RegisterID, value: RegisterID, in context: inout GeneratorContext) -> RegisterID {
        let valueProfile = nextValueProfileIndex(in: &context)
        OpGetPrototypeOf.emit(
            into: &sink,
            context: &context,
            dst: dst.virtualRegister,
            value: value.virtualRegister,
            valueProfile: valueProfile
        )
        return dst
    }

    @discardableResult
    mutating func emitPutByVal(
        _ base: RegisterID,
        property: RegisterID,
        value: RegisterID,
        in context: inout GeneratorContext
    ) -> RegisterID {
        if let index = forInContextIndex(enumerating: property) {
            return emitEnumeratorPutByVal(index, base: base, property: property, value: value, in: &context)
        }
        OpPutByVal.emit(
            into: &sink,
            context: &context,
            base: base.virtualRegister,
            property: property.virtualRegister,
            value: value.virtualRegister,
            ecmaMode: ecmaMode
        )
        return value
    }

    @discardableResult
    mutating func emitPutByVal(
        _ base: RegisterID,
        thisValue: RegisterID,
        property: RegisterID,
        value: RegisterID,
        in context: inout GeneratorContext
    ) -> RegisterID {
        emitPutByValWithECMAMode(base, thisValue: thisValue, property: property, value: value, ecmaMode, in: &context)
    }

    @discardableResult
    mutating func emitPutByValWithECMAMode(
        _ base: RegisterID,
        thisValue: RegisterID,
        property: RegisterID,
        value: RegisterID,
        _ ecmaMode: JSC.ECMAMode,
        in context: inout GeneratorContext
    ) -> RegisterID {
        OpPutByValWithThis.emit(
            into: &sink,
            context: &context,
            base: base.virtualRegister,
            thisValue: thisValue.virtualRegister,
            property: property.virtualRegister,
            value: value.virtualRegister,
            ecmaMode: ecmaMode
        )
        return value
    }

    // `forInContext` is the context's index in forInContextStack.
    @discardableResult
    mutating func emitEnumeratorPutByVal(
        _ forInContext: Int,
        base: RegisterID,
        property: RegisterID,
        value: RegisterID,
        in context: inout GeneratorContext
    ) -> RegisterID {
        let forIn = forInContextStack[forInContext]
        // FIXME: We should have a better bytecode rewriter that can resize chunks.
        OpEnumeratorPutByVal.emit(
            into: &sink,
            context: &context,
            base: base.virtualRegister,
            mode: forIn.mode.virtualRegister,
            propertyName: property.virtualRegister,
            index: forIn.propertyOffset.virtualRegister,
            enumerator: forIn.enumerator.virtualRegister,
            value: value.virtualRegister,
            ecmaMode: ecmaMode,
            size: .wide32
        )
        forInContextStack[forInContext].addPutInst(UInt32(sink.lastInstruction.offset), propertyRegIndex: property.index)
        return value
    }

    @discardableResult
    mutating func emitDirectPutByVal(
        _ base: RegisterID,
        property: RegisterID,
        value: RegisterID,
        in context: inout GeneratorContext
    ) -> RegisterID {
        OpPutByValDirect.emit(
            into: &sink,
            context: &context,
            base: base.virtualRegister,
            property: property.virtualRegister,
            value: value.virtualRegister,
            ecmaMode: ecmaMode
        )
        return value
    }

    mutating func emitDeleteByVal(
        _ dst: RegisterID,
        base: RegisterID,
        property: RegisterID,
        in context: inout GeneratorContext
    ) -> RegisterID {
        OpDelByVal.emit(
            into: &sink,
            context: &context,
            dst: dst.virtualRegister,
            base: base.virtualRegister,
            property: property.virtualRegister,
            ecmaMode: ecmaMode
        )
        return dst
    }

    mutating func emitGetInternalField(_ dst: RegisterID, base: RegisterID, index: UInt32, in context: inout GeneratorContext) -> RegisterID
    {
        let valueProfile = nextValueProfileIndex(in: &context)
        OpGetInternalField.emit(
            into: &sink,
            context: &context,
            dst: dst.virtualRegister,
            base: base.virtualRegister,
            index: index,
            valueProfile: valueProfile
        )
        return dst
    }

    @discardableResult
    mutating func emitPutInternalField(
        _ base: RegisterID,
        index: UInt32,
        value: RegisterID,
        in context: inout GeneratorContext
    ) -> RegisterID {
        OpPutInternalField.emit(into: &sink, context: &context, base: base.virtualRegister, index: index, value: value.virtualRegister)
        return value
    }

    @discardableResult
    mutating func emitDefinePrivateField(
        _ base: RegisterID,
        property: RegisterID,
        value: RegisterID,
        in context: inout GeneratorContext
    ) -> RegisterID {
        OpPutPrivateName.emit(
            into: &sink,
            context: &context,
            base: base.virtualRegister,
            property: property.virtualRegister,
            value: value.virtualRegister,
            putKind: JSC.PrivateFieldPutKind.define()
        )
        return value
    }

    @discardableResult
    mutating func emitPrivateFieldPut(
        _ base: RegisterID,
        property: RegisterID,
        value: RegisterID,
        in context: inout GeneratorContext
    ) -> RegisterID {
        OpPutPrivateName.emit(
            into: &sink,
            context: &context,
            base: base.virtualRegister,
            property: property.virtualRegister,
            value: value.virtualRegister,
            putKind: JSC.PrivateFieldPutKind.set()
        )
        return value
    }

    mutating func emitGetPrivateName(
        _ dst: RegisterID,
        base: RegisterID,
        property: RegisterID,
        in context: inout GeneratorContext
    ) -> RegisterID {
        let valueProfile = nextValueProfileIndex(in: &context)
        OpGetPrivateName.emit(
            into: &sink,
            context: &context,
            dst: dst.virtualRegister,
            base: base.virtualRegister,
            property: property.virtualRegister,
            valueProfile: valueProfile
        )
        return dst
    }

    mutating func emitHasPrivateName(
        _ dst: RegisterID,
        base: RegisterID,
        property: RegisterID,
        in context: inout GeneratorContext
    ) -> RegisterID {
        OpHasPrivateName.emit(
            into: &sink,
            context: &context,
            dst: dst.virtualRegister,
            base: base.virtualRegister,
            property: property.virtualRegister
        )
        return dst
    }

    mutating func emitHasStructureWithFlags(
        _ dst: RegisterID,
        _ src: RegisterID,
        flags: UInt32,
        in context: inout GeneratorContext
    ) -> RegisterID {
        OpHasStructureWithFlags.emit(into: &sink, context: &context, dst: dst.virtualRegister, operand: src.virtualRegister, flags: flags)
        return dst
    }
}
