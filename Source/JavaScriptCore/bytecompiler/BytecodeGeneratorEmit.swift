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
        // One more for the alignment register below.
        // A buffer an earlier, released CallArguments of this generator left, so a call allocates nothing once the
        // generator has seen a call as wide.
        var slots = generator.scratch.callArgumentsBuffers.popLast() ?? []
        slots.reserveCapacity(argvSize)
        // The slots are listed in allocation order and reversed once at the end; every one is retained before the
        // alignment register below is allocated, since that allocation reclaims temporaries nothing retains.
        generator.newTemporaries(argvSize - 1, in: &context) { slots.append($0) }
        for slot in slots {
            generator.scratch.registers.retainUse(slot)
        }

        // We initialize 0 based on offset. And adjust m_argv based on that.
        if (-slots[slots.count - 1].index + callFrameHeaderSizeInRegisters) % Int32(JSC.stackAlignmentRegisters()) != 0 {
            let first = generator.newTemporary(in: &context)
            generator.scratch.registers.retainUse(first)
            slots.append(first)
        }
        slots.reverse()
        precondition(argumentCountIncludingThis <= slots.count)
        argumentCount = argumentCountIncludingThis
        allocatedRegisters = slots
    }

    // The C++'s destructor: releases every allocated register. Mutating rather than consuming so a `defer` can call
    // it (a defer may not consume a noncopyable value it captures).
    mutating func release(in generator: inout BytecodeGenerator) {
        for register in allocatedRegisters {
            generator.scratch.registers.releaseUse(register)
        }
        allocatedRegisters.removeAll(keepingCapacity: true)
        generator.scratch.callArgumentsBuffers.append(allocatedRegisters)
        allocatedRegisters = []
    }
}

// MARK: Constants

extension BytecodeGenerator {
    // The register of constant pool entry `index`.
    @inline(always)
    private func constantRegister(_ index: UInt32) -> RegisterID {
        scratch.registers.constant(Int(index), JSC.VirtualRegister(GeneratorContext.firstConstantRegisterIndex() + Int32(index)))
    }

    mutating func addConstantIndex(in context: inout GeneratorContext) -> UInt32 {
        let index = UInt32(nextConstantOffset)
        _ = scratch.registers.newConstant(JSC.VirtualRegister(GeneratorContext.firstConstantRegisterIndex() + nextConstantOffset))
        nextConstantOffset += 1
        return index
    }

    mutating func addConstant(_ identifier: JSC.Identifier, in context: inout GeneratorContext) -> UInt32 {
        let key = key(of: identifier, in: &context)
        if let lastIdentifierConstant, lastIdentifierConstant.key == key {
            return lastIdentifierConstant.index
        }
        let index: UInt32
        if let existing = scratch.identifierMap[key] {
            index = existing
        } else {
            index = context.addIdentifier(identifier)
            scratch.identifierMap[key] = index
        }
        lastIdentifierConstant = (key: key, index: index)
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
        if let index = scratch.jsValueMap[key] {
            return constantRegister(index)
        }
        let index = addConstantIndex(in: &context)
        scratch.jsValueMap[key] = index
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
        scratch.registers.retainUse(emptyValue)
        defer { scratch.registers.releaseUse(emptyValue) }
        return move(dst, emptyValue, in: &context) ?? emptyValue
    }

    mutating func addStringConstant(_ identifier: JSC.Identifier, in context: inout GeneratorContext) -> JSC.EncodedJSValue {
        let key = key(of: identifier, in: &context)
        if let string = scratch.stringMap[key] {
            return string
        }
        let string = context.makeString(identifier)
        scratch.stringMap[key] = string
        _ = addConstantValue(string, in: &context)
        return string
    }

    mutating func addBigIntConstant(
        _ identifier: JSC.Identifier,
        radix: UInt8,
        sign: Bool,
        in context: inout GeneratorContext
    ) -> JSC.EncodedJSValue {
        let key = BigIntKey(identifier: key(of: identifier, in: &context), radix: radix, sign: sign)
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
        let key = key(of: identifier, in: &context)
        let string: JSC.EncodedJSValue
        if let existing = scratch.stringMap[key] {
            string = existing
        } else {
            string = context.makeOwnedString(identifier)
            scratch.stringMap[key] = string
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
        scratch.staticPropertyAnalyzer.mov(dst, src, sink: &sink, context: &context)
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
        guard src1.virtualRegister == op.dst, scratch.registers.isTemporary(src1), src2.virtualRegister.isConstant(),
            context.constantStringKind(src2.virtualRegister) == .U
        else {
            return false
        }

        rewind(in: &context)
        if isNotTypeofUndefined {
            let temp = newTemporary(in: &context)
            scratch.registers.retainUse(temp)
            defer { scratch.registers.releaseUse(temp) }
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
        guard src1.virtualRegister == op.dst, scratch.registers.isTemporary(src1), src2.virtualRegister.isConstant() else {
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
        scratch.staticPropertyAnalyzer.createThis(dst, instructionAt: sink.lastInstruction.offset)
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
        scratch.staticPropertyAnalyzer.newObject(dst, instructionAt: sink.lastInstruction.offset, sink: &sink, context: &context)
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

    // `regExp` is the literal's cell (makeRegExp). The VM's RegExp cache gives two literals with the same pattern and
    // flags the same cell, so addConstantValue gives them one constant, as the C++'s does.
    mutating func emitNewRegExp(_ dst: RegisterID, _ regExp: JSC.EncodedJSValue, in context: inout GeneratorContext) -> RegisterID {
        let constant = addConstantValue(regExp, in: &context)
        OpNewRegExp.emit(into: &sink, context: &context, dst: dst.virtualRegister, regexp: constant.virtualRegister)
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
        if key(of: property, in: &context) == key(.length, in: &context) {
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
        scratch.staticPropertyAnalyzer.putById(base, propertyIndex: propertyIndex)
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
        scratch.staticPropertyAnalyzer.putById(base, propertyIndex: propertyIndex)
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
        scratch.staticPropertyAnalyzer.putById(base, propertyIndex: propertyIndex)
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
        scratch.staticPropertyAnalyzer.putById(base, propertyIndex: propertyIndex)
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
        scratch.staticPropertyAnalyzer.putById(base, propertyIndex: propertyIndex)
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

// MARK: Type checks, coercions and small emitters

extension BytecodeGenerator {
    // A RegisterID* the C++ dereferences (an operand's VirtualRegister); null there is a null dereference.
    @inline(always)
    private func requireRegister(_ register: RegisterID?) -> RegisterID {
        guard let register else {
            preconditionFailure("a null register where the C++ dereferences one")
        }
        return register
    }

    @discardableResult
    mutating func emitIsCellWithType(
        _ dst: RegisterID,
        _ src: RegisterID,
        _ type: JSC.JSType,
        in context: inout GeneratorContext
    ) -> RegisterID {
        OpIsCellWithType.emit(
            into: &sink,
            context: &context,
            dst: dst.virtualRegister,
            operand: src.virtualRegister,
            type: type
        )
        return dst
    }

    @discardableResult
    mutating func emitIsObject(_ dst: RegisterID, _ src: RegisterID, in context: inout GeneratorContext) -> RegisterID {
        OpIsObject.emit(into: &sink, context: &context, dst: dst.virtualRegister, operand: src.virtualRegister)
        return dst
    }

    @discardableResult
    mutating func emitIsCallable(_ dst: RegisterID, _ src: RegisterID, in context: inout GeneratorContext) -> RegisterID {
        OpIsCallable.emit(into: &sink, context: &context, dst: dst.virtualRegister, operand: src.virtualRegister)
        return dst
    }

    @discardableResult
    mutating func emitIsConstructor(_ dst: RegisterID, _ src: RegisterID, in context: inout GeneratorContext) -> RegisterID {
        OpIsConstructor.emit(into: &sink, context: &context, dst: dst.virtualRegister, operand: src.virtualRegister)
        return dst
    }

    @discardableResult
    mutating func emitIsNumber(_ dst: RegisterID, _ src: RegisterID, in context: inout GeneratorContext) -> RegisterID {
        OpIsNumber.emit(into: &sink, context: &context, dst: dst.virtualRegister, operand: src.virtualRegister)
        return dst
    }

    @discardableResult
    mutating func emitIsUndefinedOrNull(_ dst: RegisterID, _ src: RegisterID, in context: inout GeneratorContext) -> RegisterID {
        OpIsUndefinedOrNull.emit(into: &sink, context: &context, dst: dst.virtualRegister, operand: src.virtualRegister)
        return dst
    }

    @discardableResult
    mutating func emitIsEmpty(_ dst: RegisterID, _ src: RegisterID, in context: inout GeneratorContext) -> RegisterID {
        OpIsEmpty.emit(into: &sink, context: &context, dst: dst.virtualRegister, operand: src.virtualRegister)
        return dst
    }

    mutating func emitRequireObjectCoercible(_ value: RegisterID, error: StaticErrorMessage, in context: inout GeneratorContext) {
        let target = newLabel()
        defer { sink.labels.releaseUse(target) }
        let boundTarget = sink.labels.bind(target)
        OpJnundefinedOrNull.emit(into: &sink, context: &context, value: value.virtualRegister, targetLabel: boundTarget)
        emitThrowTypeError(error, in: &context)
        emitLabel(target, in: &context)
    }

    mutating func emitRequireObjectCoercibleForDestructuring(
        _ value: RegisterID,
        propertyName: JSC.Identifier?,
        in context: inout GeneratorContext
    ) {
        let target = newLabel()
        defer { sink.labels.releaseUse(target) }
        let boundTarget = sink.labels.bind(target)
        OpJnundefinedOrNull.emit(into: &sink, context: &context, value: value.virtualRegister, targetLabel: boundTarget)

        if let propertyName, !propertyName.isNull() {
            if let errorMessage = Optional(fromCxx: context.destructuringErrorMessage(propertyName)) {
                emitThrowTypeError(message: errorMessage, in: &context)
            } else {
                emitThrowTypeError(.destructureNullOrUndefined, in: &context)
            }
        } else {
            emitThrowTypeError(.destructureNullOrUndefined, in: &context)
        }

        emitLabel(target, in: &context)
    }

    @discardableResult
    mutating func emitRestParameter(_ result: RegisterID, numParametersToSkip: UInt32, in context: inout GeneratorContext) -> RegisterID {
        OpCreateRest.emit(into: &sink, context: &context, dst: result.virtualRegister, numParametersToSkip: numParametersToSkip)

        return result
    }

    mutating func emitReadOnlyExceptionIfNeeded(_ variable: Variable, in context: inout GeneratorContext) -> Bool {
        // If we're in strict mode, we always throw.
        // If we're not in strict mode, we throw for "const" variables but not the function callee.
        if ecmaMode.isStrict() || variable.isConst {
            emitThrowTypeError(message: context.readonlyPropertyWriteErrorMessage(), in: &context)
            return true
        }
        return false
    }

    @discardableResult
    mutating func emitArgumentCount(_ dst: RegisterID, in context: inout GeneratorContext) -> RegisterID {
        OpArgumentCount.emit(into: &sink, context: &context, dst: dst.virtualRegister)
        return dst
    }

    @discardableResult
    mutating func emitThrowExpressionTooDeepException(in context: inout GeneratorContext) -> RegisterID? {
        // It would be nice to do an even better job of identifying exactly where the expression is.
        // And we could make the caller pass the node pointer in, if there was some way of getting
        // that from an arbitrary node. However, calling emitExpressionInfo without any useful data
        // is still good enough to get us an accurate line number.
        expressionTooDeep = true
        return newTemporary(in: &context)
    }

    mutating func emitSetFunctionName(_ value: RegisterID, _ name: JSC.Identifier, in context: inout GeneratorContext) {
        let temporary = newTemporary(in: &context)
        guard let name = emitLoad(temporary, name, in: &context) else {
            preconditionFailure("emitLoad into a register returns it")
        }
        scratch.registers.retainUse(name)
        defer { scratch.registers.releaseUse(name) }

        // FIXME: We should use an op_call to an internal function here instead.
        // https://bugs.webkit.org/show_bug.cgi?id=155547
        OpSetFunctionName.emit(into: &sink, context: &context, function: value.virtualRegister, name: name.virtualRegister)
    }

    mutating func emitSetFunctionName(_ value: RegisterID, _ name: RegisterID, in context: inout GeneratorContext) {
        // FIXME: We should use an op_call to an internal function here instead.
        // https://bugs.webkit.org/show_bug.cgi?id=155547
        OpSetFunctionName.emit(into: &sink, context: &context, function: value.virtualRegister, name: name.virtualRegister)
    }

    // Initialize object with generator fields (@generatorThis, @generatorNext, @generatorState, @generatorFrame)
    mutating func emitPutGeneratorFields(nextFunction: RegisterID, in context: inout GeneratorContext) {
        let generator = requireRegister(generatorRegister)
        emitPutInternalField(generator, index: context.internalFieldIndex(.GeneratorNext), value: nextFunction, in: &context)

        // We do not store 'this' in arrow function within constructor,
        // because it might be not initialized, if super is called later.
        if !(isDerivedConstructorContext && parseMode == .AsyncArrowFunctionMode) {
            emitPutInternalField(generator, index: context.internalFieldIndex(.GeneratorThis), value: thisRegister, in: &context)
        }
    }

    mutating func emitPutAsyncGeneratorFields(nextFunction: RegisterID, in context: inout GeneratorContext) {
        assert(JSC.isAsyncGeneratorWrapperParseMode(parseMode))

        let generator = requireRegister(generatorRegister)
        emitPutInternalField(generator, index: context.internalFieldIndex(.AsyncGeneratorNext), value: nextFunction, in: &context)
        emitPutInternalField(generator, index: context.internalFieldIndex(.AsyncGeneratorThis), value: thisRegister, in: &context)
    }

    mutating func expectedFunctionForIdentifier(_ identifier: JSC.Identifier, in context: inout GeneratorContext) -> ExpectedFunction {
        if shouldEmitDebugHooks {
            return .noExpectedFunction
        }
        let identifierKey = key(of: identifier, in: &context)
        if identifierKey == key(.object, in: &context) || identifierKey == key(.objectPrivateName, in: &context) {
            return .expectObjectConstructor
        }
        if identifierKey == key(.array, in: &context) || identifierKey == key(.arrayPrivateName, in: &context) {
            return .expectArrayConstructor
        }
        return .noExpectedFunction
    }

    private func computeFeaturesForCallDirectEval() -> JSC.LexicallyScopedFeatures {
        var features = lexicallyScopedFeatures

        for entry in lexicalScopeStack.reversed() where entry.isWithScope {
            features |= JSC.TaintedByWithScopeLexicallyScopedFeature
            break
        }

        return features
    }
}

// MARK: Type profiler, debugger and shadow chicken hooks

extension BytecodeGenerator {
    private mutating func emitTypeProfilerExpressionInfo(
        startDivot: JSC.JSTextPosition,
        endDivot: JSC.JSTextPosition,
        in context: inout GeneratorContext
    ) {
        assert(shouldEmitTypeProfilerHooks)

        // Ranges are inclusive of their endpoints, AND 0 indexed.
        let start = UInt32(bitPattern: startDivot.offset)
        // End Ranges already go one past the inclusive range, so subtract 1.
        let end = UInt32(bitPattern: endDivot.offset) &- 1
        // The C++'s unsigned arithmetic: an instruction was just emitted, so the size is at least 1.
        let instructionOffset = context.position() &- 1
        context.addTypeProfilerExpressionInfo(instructionOffset, start, end)
    }

    // This doesn't emit expression info. If using this, make sure you shouldn't be emitting text offset.
    mutating func emitProfileType(_ registerToProfile: RegisterID?, _ flag: JSC.ProfileTypeBytecodeFlag, in context: inout GeneratorContext)
    {
        if !shouldEmitTypeProfilerHooks {
            return
        }

        guard let registerToProfile else {
            return
        }

        let type = resolveType(in: &context)
        OpProfileType.emit(
            into: &sink,
            context: &context,
            targetVirtualRegister: registerToProfile.virtualRegister,
            symbolTableOrScopeDepth: JSC.SymbolTableOrScopeDepth(),
            flag: flag,
            identifier: 0,
            resolveType: type
        )

        // Don't emit expression info for this version of profile type. This generally means
        // we're profiling information for something that isn't in the actual text of a JavaScript
        // program. For example, implicit return undefined from a function call.
    }

    // These variables are associated with variables in a program. They could be Locals, ResolvedClosureVar, or ClosureVar.
    mutating func emitProfileType(
        _ registerToProfile: RegisterID?,
        _ variable: Variable,
        startDivot: JSC.JSTextPosition,
        endDivot: JSC.JSTextPosition,
        in context: inout GeneratorContext
    ) {
        if !shouldEmitTypeProfilerHooks {
            return
        }

        guard let registerToProfile else {
            return
        }

        let flag: JSC.ProfileTypeBytecodeFlag
        let symbolTableOrScopeDepth: JSC.SymbolTableOrScopeDepth
        if variable.local != nil || variable.offset.isScope() {
            flag = JSC.ProfileTypeBytecodeLocallyResolved
            assert(variable.symbolTableConstantIndex != 0)
            symbolTableOrScopeDepth = .symbolTable(JSC.VirtualRegister(variable.symbolTableConstantIndex))
        } else {
            flag = JSC.ProfileTypeBytecodeClosureVar
            symbolTableOrScopeDepth = .scopeDepth(localScopeDepth)
        }

        let identifier = addConstant(variable.ident, in: &context)
        let type = resolveType(in: &context)
        OpProfileType.emit(
            into: &sink,
            context: &context,
            targetVirtualRegister: registerToProfile.virtualRegister,
            symbolTableOrScopeDepth: symbolTableOrScopeDepth,
            flag: flag,
            identifier: identifier,
            resolveType: type
        )
        emitTypeProfilerExpressionInfo(startDivot: startDivot, endDivot: endDivot, in: &context)
    }

    mutating func emitProfileType(
        _ registerToProfile: RegisterID?,
        _ flag: JSC.ProfileTypeBytecodeFlag,
        startDivot: JSC.JSTextPosition,
        endDivot: JSC.JSTextPosition,
        in context: inout GeneratorContext
    ) {
        if !shouldEmitTypeProfilerHooks {
            return
        }

        guard let registerToProfile else {
            return
        }

        let type = resolveType(in: &context)
        OpProfileType.emit(
            into: &sink,
            context: &context,
            targetVirtualRegister: registerToProfile.virtualRegister,
            symbolTableOrScopeDepth: JSC.SymbolTableOrScopeDepth(),
            flag: flag,
            identifier: 0,
            resolveType: type
        )
        emitTypeProfilerExpressionInfo(startDivot: startDivot, endDivot: endDivot, in: &context)
    }

    // These are not associated with variables and don't have a global id.
    mutating func emitProfileType(
        _ registerToProfile: RegisterID?,
        startDivot: JSC.JSTextPosition,
        endDivot: JSC.JSTextPosition,
        in context: inout GeneratorContext
    ) {
        emitProfileType(
            registerToProfile,
            JSC.ProfileTypeBytecodeDoesNotHaveGlobalID,
            startDivot: startDivot,
            endDivot: endDivot,
            in: &context
        )
    }

    mutating func emitDebugHook(
        _ type: JSC.DebugHookType,
        _ position: JSC.JSTextPosition,
        data: RegisterID? = nil,
        in context: inout GeneratorContext
    ) {
        if !shouldEmitDebugHooks {
            return
        }

        if lastDebugHook.position == position && lastDebugHook.type == type {
            return
        }

        lastDebugHook.position = position
        lastDebugHook.type = type

        emitExpressionInfo(divot: position, divotStart: position, divotEnd: position, in: &context)

        let data = data ?? requireRegister(emitLoad(nil, GeneratorContext.encodedUndefined(), in: &context))
        OpDebug.emit(into: &sink, context: &context, debugHookType: type, data: data.virtualRegister)
    }

    mutating func emitDebugHook(_ node: StmtID, data: RegisterID? = nil, in context: inout GeneratorContext) {
        // DebuggerStatementNode will output its own special debug hook.
        if case .debugger = arena[node].kind {
            return
        }

        emitDebugHook(JSC.WillExecuteStatement, arena[node].header.position, data: data, in: &context)
    }

    mutating func emitDebugHook(_ node: ExprID, data: RegisterID? = nil, in context: inout GeneratorContext) {
        emitDebugHook(JSC.WillExecuteStatement, arena[node].position, data: data, in: &context)
    }

    mutating func emitWillLeaveCallFrameDebugHook(in context: inout GeneratorContext) {
        emitDebugHook(JSC.WillLeaveCallFrame, scopeNode.header.position, in: &context)
    }

    mutating func emitLogShadowChickenPrologueIfNecessary(in context: inout GeneratorContext) {
        if !shouldEmitDebugHooks && !options.alwaysUseShadowChicken {
            return
        }
        let scope = requireRegister(scopeRegister)
        OpLogShadowChickenPrologue.emit(into: &sink, context: &context, scope: scope.virtualRegister)
    }

    private mutating func emitLogShadowChickenTailIfNecessary(in context: inout GeneratorContext) {
        if !shouldEmitDebugHooks && !options.alwaysUseShadowChicken {
            return
        }
        let scope = requireRegister(scopeRegister)
        OpLogShadowChickenTail.emit(
            into: &sink,
            context: &context,
            thisValue: thisRegister.virtualRegister,
            scope: scope.virtualRegister
        )
    }
}

// MARK: Scope resolution

extension BytecodeGenerator {
    func resolveType(in context: inout GeneratorContext) -> JSC.ResolveType {
        for entry in lexicalScopeStack.reversed() {
            if entry.isWithScope {
                return JSC.Dynamic
            }
            if usesSloppyEval && context.symbolTableScopeType(entry.symbolTable) == .FunctionNameScope {
                // We never want to assign to a FunctionNameScope. Returning Dynamic here achieves this goal.
                // If we aren't in non-strict eval mode, then NodesCodeGen needs to take care not to emit
                // a put_to_scope with the destination being the function name scope variable.
                return JSC.Dynamic
            }
        }

        if usesSloppyEval {
            return JSC.GlobalPropertyWithVarInjectionChecks
        }
        return JSC.GlobalProperty
    }

    mutating func emitResolveScope(_ dst: RegisterID?, _ variable: Variable, in context: inout GeneratorContext) -> RegisterID? {
        switch variable.offset.kind() {
        case .Stack:
            return nil

        case .DirectArgument:
            return argumentsRegister

        case .Scope:
            // This always refers to the activation that *we* allocated, and not the current scope that code
            // lives in. Note that this will change once we have proper support for block scoping. Once that
            // changes, it will be correct for this code to return scopeRegister(). The only reason why we
            // don't do that already is that m_lexicalEnvironment is required by ConstDeclNode. ConstDeclNode
            // requires weird things because it is a shameful pile of nonsense, but block scoping would make
            // that code sensible and obviate the need for us to do bad things.
            for entry in lexicalScopeStack.reversed() {
                // We should not resolve a variable to VarKind::Scope if a "with" scope lies in between the current
                // scope and the resolved scope.
                precondition(!entry.isWithScope)

                if context.symbolTableGet(entry.symbolTable, variable.ident).isNull() {
                    continue
                }

                guard let scope = entry.scope else {
                    preconditionFailure("a scope that holds the variable has a register")
                }
                return scope
            }

            preconditionFailure("a scope variable resolves to a scope on the stack")

        case .Invalid:
            // Indicates non-local resolution.

            let dst = tempDestination(dst, in: &context)
            let killed = kill(dst, in: &context)
            let scope = requireRegister(scopeRegister)
            let variableIndex = addConstant(variable.ident, in: &context)
            let type = resolveType(in: &context)
            OpResolveScope.emit(
                into: &sink,
                context: &context,
                dst: killed.virtualRegister,
                scope: scope.virtualRegister,
                var: variableIndex,
                resolveType: type,
                localScopeDepth: localScopeDepth
            )
            return dst

        @unknown default:
            preconditionFailure("an unknown VarKind")
        }
    }

    @discardableResult
    mutating func emitGetFromScope(
        _ dst: RegisterID,
        scope: RegisterID?,
        _ variable: Variable,
        _ resolveMode: JSC.ResolveMode,
        in context: inout GeneratorContext
    ) -> RegisterID {
        switch variable.offset.kind() {
        case .Stack:
            return requireRegister(move(dst, requireRegister(variable.local), in: &context))

        case .DirectArgument:
            let killed = kill(dst, in: &context)
            let scope = requireRegister(scope)
            let valueProfile = nextValueProfileIndex(in: &context)
            OpGetFromArguments.emit(
                into: &sink,
                context: &context,
                dst: killed.virtualRegister,
                arguments: scope.virtualRegister,
                index: variable.offset.capturedArgumentsOffset().offset(),
                valueProfile: valueProfile
            )
            return dst

        case .Scope, .Invalid:
            let killed = kill(dst, in: &context)
            let scope = requireRegister(scope)
            let variableIndex = addConstant(variable.ident, in: &context)
            let isScope = variable.offset.isScope()
            let type = isScope ? JSC.ResolvedClosureVar : resolveType(in: &context)
            let getPutInfo = JSC.GetPutInfo(resolveMode, type, JSC.InitializationMode.NotInitialization, ecmaMode)
            let offset = isScope ? variable.offset.scopeOffset().offset() : 0
            let valueProfile = nextValueProfileIndex(in: &context)
            OpGetFromScope.emit(
                into: &sink,
                context: &context,
                dst: killed.virtualRegister,
                scope: scope.virtualRegister,
                var: variableIndex,
                getPutInfo: getPutInfo,
                localScopeDepth: localScopeDepth,
                offset: offset,
                valueProfile: valueProfile
            )
            return dst

        @unknown default:
            preconditionFailure("an unknown VarKind")
        }
    }

    @discardableResult
    mutating func emitPutToScope(
        _ scope: RegisterID?,
        _ variable: Variable,
        value: RegisterID,
        _ resolveMode: JSC.ResolveMode,
        _ initializationMode: JSC.InitializationMode,
        in context: inout GeneratorContext
    ) -> RegisterID {
        switch variable.offset.kind() {
        case .Stack:
            move(requireRegister(variable.local), value, in: &context)
            return value

        case .DirectArgument:
            let scope = requireRegister(scope)
            OpPutToArguments.emit(
                into: &sink,
                context: &context,
                arguments: scope.virtualRegister,
                index: variable.offset.capturedArgumentsOffset().offset(),
                value: value.virtualRegister
            )
            return value

        case .Scope, .Invalid:
            let getPutInfo: JSC.GetPutInfo
            let symbolTableOrScopeDepth: JSC.SymbolTableOrScopeDepth
            // The C++ passes `!!offset ? offset.offset() : 0`; the offset is valid exactly when the variable is in a scope.
            var offset: UInt32 = 0
            if variable.offset.isScope() {
                offset = variable.offset.scopeOffset().offset()
                getPutInfo = JSC.GetPutInfo(resolveMode, JSC.ResolvedClosureVar, initializationMode, ecmaMode)
                symbolTableOrScopeDepth = .symbolTable(JSC.VirtualRegister(variable.symbolTableConstantIndex))
            } else {
                let type = resolveType(in: &context)
                assert(type != JSC.ResolvedClosureVar)
                getPutInfo = JSC.GetPutInfo(resolveMode, type, initializationMode, ecmaMode)
                symbolTableOrScopeDepth = .scopeDepth(localScopeDepth)
            }
            let scope = requireRegister(scope)
            let variableIndex = addConstant(variable.ident, in: &context)
            OpPutToScope.emit(
                into: &sink,
                context: &context,
                scope: scope.virtualRegister,
                var: variableIndex,
                value: value.virtualRegister,
                getPutInfo: getPutInfo,
                symbolTableOrScopeDepth: symbolTableOrScopeDepth,
                offset: offset
            )
            return value

        @unknown default:
            preconditionFailure("an unknown VarKind")
        }
    }

    @discardableResult
    mutating func emitPutToScopeDynamic(
        _ scope: RegisterID,
        _ identifier: JSC.Identifier,
        value: RegisterID,
        _ resolveMode: JSC.ResolveMode,
        _ initializationMode: JSC.InitializationMode,
        in context: inout GeneratorContext
    ) -> RegisterID {
        let getPutInfo = JSC.GetPutInfo(resolveMode, JSC.Dynamic, initializationMode, ecmaMode)
        let scopeOffset: UInt32 = 0
        let identifierIndex = addConstant(identifier, in: &context)
        OpPutToScope.emit(
            into: &sink,
            context: &context,
            scope: scope.virtualRegister,
            var: identifierIndex,
            value: value.virtualRegister,
            getPutInfo: getPutInfo,
            symbolTableOrScopeDepth: .scopeDepth(localScopeDepth),
            offset: scopeOffset
        )
        return value
    }

    mutating func emitResolveScopeForHoistingFuncDeclInEval(
        _ dst: RegisterID?,
        _ property: JSC.Identifier,
        in context: inout GeneratorContext
    ) -> RegisterID {
        let result = finalDestination(dst, in: &context)
        scratch.registers.retainUse(result)
        defer { scratch.registers.releaseUse(result) }
        let scope = newTemporary(in: &context)
        scratch.registers.retainUse(scope)
        defer { scratch.registers.releaseUse(scope) }
        if let topLevelScopeRegister {
            move(scope, topLevelScopeRegister, in: &context)
        } else {
            OpGetScope.emit(into: &sink, context: &context, dst: scope.virtualRegister)
        }
        let killed = kill(result, in: &context)
        let propertyIndex = addConstant(property, in: &context)
        OpResolveScopeForHoistingFuncDeclInEval.emit(
            into: &sink,
            context: &context,
            dst: killed.virtualRegister,
            scope: scope.virtualRegister,
            property: propertyIndex
        )
        return result
    }

    @discardableResult
    mutating func initializeVariable(_ variable: Variable, value: RegisterID, in context: inout GeneratorContext) -> RegisterID {
        precondition(variable.offset.kind() != .Invalid)
        let scope = emitResolveScope(nil, variable, in: &context)
        return emitPutToScope(scope, variable, value: value, JSC.ThrowIfNotFound, .NotInitialization, in: &context)
    }

    mutating func emitGetGlobalPrivate(_ dst: RegisterID?, property: JSC.Identifier, in context: inout GeneratorContext) -> RegisterID {
        let dst = tempDestination(dst, in: &context)
        let variable = variable(property, in: &context)
        if let local = variable.local {
            return requireRegister(move(dst, local, in: &context))
        }

        let scope = newTemporary(in: &context)
        scratch.registers.retainUse(scope)
        defer { scratch.registers.releaseUse(scope) }
        move(scope, requireRegister(emitResolveScope(scope, variable, in: &context)), in: &context)
        return emitGetFromScope(dst, scope: scope, variable, JSC.ThrowIfNotFound, in: &context)
    }
}

// MARK: Arrow function lexical environment

extension BytecodeGenerator {
    mutating func emitLoadArrowFunctionLexicalEnvironment(_ identifier: JSC.Identifier, in context: inout GeneratorContext) -> RegisterID? {
        // The C++ asserts isArrowFunction() || isArrowFunctionContext() || ConstructorKind::Extends || EvalCode ||
        // ClassFieldInitializerMode here; CodeBlockTraits does not carry isArrowFunctionContext yet (HANDOFF), so the
        // assertion waits for it rather than firing in an arrow function context.

        let variable = variable(identifier, .scoped, in: &context)
        return emitResolveScope(nil, variable, in: &context)
    }

    mutating func emitLoadThisFromArrowFunctionLexicalEnvironment(in context: inout GeneratorContext) {
        let thisPrivateName = context.commonIdentifier(.ThisPrivateName)
        let scope = emitLoadArrowFunctionLexicalEnvironment(thisPrivateName, in: &context)
        let variable = variable(thisPrivateName, .scoped, in: &context)
        emitGetFromScope(thisRegister, scope: scope, variable, JSC.DoNotThrowIfNotFound, in: &context)
    }

    mutating func emitLoadNewTargetFromArrowFunctionLexicalEnvironment(in context: inout GeneratorContext) -> RegisterID {
        let newTargetLocalPrivateName = context.commonIdentifier(.NewTargetLocalPrivateName)
        let newTargetVar = variable(newTargetLocalPrivateName, in: &context)

        let scope = emitLoadArrowFunctionLexicalEnvironment(newTargetLocalPrivateName, in: &context)
        return emitGetFromScope(newTarget, scope: scope, newTargetVar, JSC.ThrowIfNotFound, in: &context)
    }

    mutating func emitLoadDerivedConstructorFromArrowFunctionLexicalEnvironment(in context: inout GeneratorContext) -> RegisterID {
        let derivedConstructorPrivateName = context.commonIdentifier(.DerivedConstructorPrivateName)
        let protoScopeVar = variable(derivedConstructorPrivateName, in: &context)
        let dst = newTemporary(in: &context)
        let scope = emitLoadArrowFunctionLexicalEnvironment(derivedConstructorPrivateName, in: &context)
        return emitGetFromScope(dst, scope: scope, protoScopeVar, JSC.ThrowIfNotFound, in: &context)
    }

    mutating func emitLoadDerivedConstructor(in context: inout GeneratorContext) -> RegisterID {
        assert(constructorKind == .Extends || isDerivedConstructorContext)
        if constructorKind == .Extends {
            return calleeRegister
        }
        return emitLoadDerivedConstructorFromArrowFunctionLexicalEnvironment(in: &context)
    }

    @discardableResult
    mutating func ensureThis(in context: inout GeneratorContext) -> RegisterID {
        if constructorKind == .Extends || isDerivedConstructorContext {
            if (needsToUpdateArrowFunctionContext && isSuperCallUsedInInnerArrowFunction())
                || parseMode == .AsyncArrowFunctionBodyMode
            {
                emitLoadThisFromArrowFunctionLexicalEnvironment(in: &context)
            }

            emitTDZCheck(thisRegister, in: &context)
        }

        return thisRegister
    }

    mutating func emitPutNewTargetToArrowFunctionContextScope(in context: inout GeneratorContext) {
        if isNewTargetUsedInInnerArrowFunction() {
            assert(arrowFunctionContextLexicalEnvironmentRegister != nil)

            let newTargetVar = variable(context.commonIdentifier(.NewTargetLocalPrivateName), in: &context)
            emitPutToScope(
                arrowFunctionContextLexicalEnvironmentRegister,
                newTargetVar,
                value: newTarget,
                JSC.DoNotThrowIfNotFound,
                .Initialization,
                in: &context
            )
        }
    }

    mutating func emitPutDerivedConstructorToArrowFunctionContextScope(in context: inout GeneratorContext) {
        if needsDerivedConstructorInArrowFunctionLexicalEnvironment() {
            assert(arrowFunctionContextLexicalEnvironmentRegister != nil)

            let protoScope = variable(context.commonIdentifier(.DerivedConstructorPrivateName), in: &context)
            emitPutToScope(
                arrowFunctionContextLexicalEnvironmentRegister,
                protoScope,
                value: calleeRegister,
                JSC.DoNotThrowIfNotFound,
                .Initialization,
                in: &context
            )
        }
    }

    mutating func emitPutThisToArrowFunctionContextScope(in context: inout GeneratorContext) {
        if isThisUsedInInnerArrowFunction() || (scopeNode.usesSuperCall && codeType == JSC.EvalCode) {
            assert(isDerivedConstructorContext || arrowFunctionContextLexicalEnvironmentRegister != nil)

            let thisPrivateName = context.commonIdentifier(.ThisPrivateName)
            let thisVar = variable(thisPrivateName, .scoped, in: &context)
            let scope =
                isDerivedConstructorContext
                ? emitLoadArrowFunctionLexicalEnvironment(thisPrivateName, in: &context)
                : arrowFunctionContextLexicalEnvironmentRegister

            emitPutToScope(scope, thisVar, value: thisRegister, JSC.ThrowIfNotFound, .NotInitialization, in: &context)
        }
    }
}

// MARK: Calls and constructs

extension BytecodeGenerator {
    // The C++'s VarArgsOp<CallOp>::type.
    private static func varargsOpcode(for opcodeID: OpcodeID) -> OpcodeID {
        switch opcodeID {
        case OpCall.opcodeID, OpCallIgnoreResult.opcodeID, OpCallDirectEval.opcodeID: OpCallVarargs.opcodeID
        case OpTailCall.opcodeID: OpTailCallVarargs.opcodeID
        case OpConstruct.opcodeID: OpConstructVarargs.opcodeID
        case OpSuperConstruct.opcodeID: OpSuperConstructVarargs.opcodeID
        default: preconditionFailure("no varargs form")
        }
    }

    // The single spread argument of `f(...x)`, if the call has one.
    private func spreadArgument(of arguments: borrowing CallArguments) -> SpreadExpressionNode? {
        guard let list = arguments.argumentsNode?.listNode,
            case .argumentList(let node) = arena[list].kind,
            case .spread(let spread) = arena[node.expr].kind
        else {
            return nil
        }
        precondition(node.next == nil)
        return spread
    }

    // Evaluates elements into a fresh descending range of registers, spreading where marked, and
    // returns the index of the bit vector that says which elements were spread.
    private mutating func emitSpreadElements(_ elements: ElementID?, argv: inout [RegisterID], in context: inout GeneratorContext) -> UInt32
    {
        // The bits are the context's only once the elements are emitted: an element's own spread call or array
        // (`[...a, ...f(...b)]`) takes a bit vector of its own in between, as C++'s local BitVector keeps apart.
        var spreadBits: [Bool] = []
        var node = elements
        while let current = node {
            spreadBits.append(arena[arena[current].value].isSpreadExpression)

            let register = newTemporary(in: &context)
            scratch.registers.retainUse(register)
            argv.append(register)
            // The consuming opcodes require the values to be a sequential range of registers.
            precondition(argv.count == 1 || argv[argv.count - 1].index == argv[argv.count - 2].index - 1)
            node = arena[current].next
        }

        precondition(!argv.isEmpty)

        do {
            var i = 0
            var node = elements
            while let current = node {
                let value = arena[current].value
                if case .spread(let spread) = arena[value].kind {
                    let expression = spread.expression
                    let tmp = newTemporary(in: &context)
                    scratch.registers.retainUse(tmp)
                    defer { scratch.registers.releaseUse(tmp) }
                    emitNode(tmp, expression, in: &context)

                    emitExpressionInfo(
                        divot: spread.exceptionData.divot,
                        divotStart: spread.exceptionData.divotStart,
                        divotEnd: spread.exceptionData.divotEnd,
                        in: &context
                    )
                    OpSpread.emit(into: &sink, context: &context, dst: argv[i].virtualRegister, argument: tmp.virtualRegister)
                } else {
                    emitNode(argv[i], value, in: &context)
                }
                i += 1
                node = arena[current].next
            }
        }

        for bit in spreadBits {
            context.bitVectorListAppend(bit)
        }
        return context.takeBitVectorListAsBitVector()
    }

    // The public emitCall and the template emitCall<CallOp>: op_call, op_call_ignore_result or op_tail_call.
    @discardableResult
    mutating func emitCall(
        _ dst: RegisterID,
        _ function: RegisterID,
        _ expectedFunction: ExpectedFunction,
        _ arguments: inout CallArguments,
        divot: JSC.JSTextPosition,
        divotStart: JSC.JSTextPosition,
        divotEnd: JSC.JSTextPosition,
        _ debuggableCall: DebuggableCall,
        in context: inout GeneratorContext
    ) -> RegisterID {
        emitCall(
            OpCall.opcodeID,
            dst,
            function,
            expectedFunction,
            &arguments,
            divot: divot,
            divotStart: divotStart,
            divotEnd: divotEnd,
            debuggableCall,
            in: &context
        )
    }

    mutating func emitCallIgnoreResult(
        _ dst: RegisterID,
        _ function: RegisterID,
        _ expectedFunction: ExpectedFunction,
        _ arguments: inout CallArguments,
        divot: JSC.JSTextPosition,
        divotStart: JSC.JSTextPosition,
        divotEnd: JSC.JSTextPosition,
        _ debuggableCall: DebuggableCall,
        in context: inout GeneratorContext
    ) {
        emitCall(
            OpCallIgnoreResult.opcodeID,
            dst,
            function,
            expectedFunction,
            &arguments,
            divot: divot,
            divotStart: divotStart,
            divotEnd: divotEnd,
            debuggableCall,
            in: &context
        )
    }

    @discardableResult
    mutating func emitCallInTailPosition(
        _ dst: RegisterID,
        _ function: RegisterID,
        _ expectedFunction: ExpectedFunction,
        _ arguments: inout CallArguments,
        divot: JSC.JSTextPosition,
        divotStart: JSC.JSTextPosition,
        divotEnd: JSC.JSTextPosition,
        _ debuggableCall: DebuggableCall,
        in context: inout GeneratorContext
    ) -> RegisterID {
        let opcodeID: OpcodeID
        if allowTailCallOptimization {
            context.setHasTailCalls()
            opcodeID = OpTailCall.opcodeID
        } else if allowCallIgnoreResultOptimization {
            opcodeID = OpCallIgnoreResult.opcodeID
        } else {
            opcodeID = OpCall.opcodeID
        }
        return emitCall(
            opcodeID,
            dst,
            function,
            expectedFunction,
            &arguments,
            divot: divot,
            divotStart: divotStart,
            divotEnd: divotEnd,
            debuggableCall,
            in: &context
        )
    }

    @discardableResult
    mutating func emitCallDirectEval(
        _ dst: RegisterID,
        _ function: RegisterID,
        _ arguments: inout CallArguments,
        divot: JSC.JSTextPosition,
        divotStart: JSC.JSTextPosition,
        divotEnd: JSC.JSTextPosition,
        _ debuggableCall: DebuggableCall,
        in context: inout GeneratorContext
    ) -> RegisterID {
        emitCall(
            OpCallDirectEval.opcodeID,
            dst,
            function,
            .noExpectedFunction,
            &arguments,
            divot: divot,
            divotStart: divotStart,
            divotEnd: divotEnd,
            debuggableCall,
            in: &context
        )
    }

    // Helper for emitCall() and emitConstruct(). This works because the set of
    // expected functions have identical behavior for both call and construct
    // (i.e. "Object()" is identical to "new Object()").
    private mutating func emitExpectedFunctionSnippet(
        _ dst: RegisterID,
        _ function: RegisterID,
        _ expectedFunction: ExpectedFunction,
        _ arguments: inout CallArguments,
        done: Label,
        in context: inout GeneratorContext
    ) -> ExpectedFunction {
        let realCall = newLabel()
        defer { sink.labels.releaseUse(realCall) }
        switch expectedFunction {
        case .expectObjectConstructor:
            // If the number of arguments is non-zero, then we can't do anything interesting.
            if arguments.argumentCountIncludingThis >= 2 {
                return .noExpectedFunction
            }

            let object = moveLinkTimeConstant(nil, .Object, in: &context)
            let boundRealCall = sink.labels.bind(realCall)
            OpJneqPtr.emit(
                into: &sink,
                context: &context,
                value: function.virtualRegister,
                specialPointer: object.virtualRegister,
                targetLabel: boundRealCall
            )

            if dst != ignoredResult {
                _ = emitNewObject(dst, in: &context)
            }

        case .expectArrayConstructor:
            // If you're doing anything other than "new Array()" or "new Array(foo)" then we
            // don't do inline it, for now. The only reason is that call arguments are in
            // the opposite order of what op_new_array expects, so we'd either need to change
            // how op_new_array works or we'd need an op_new_array_reverse. Neither of these
            // things sounds like it's worth it.
            if arguments.argumentCountIncludingThis > 2 {
                return .noExpectedFunction
            }

            let array = moveLinkTimeConstant(nil, .Array, in: &context)
            let boundRealCall = sink.labels.bind(realCall)
            OpJneqPtr.emit(
                into: &sink,
                context: &context,
                value: function.virtualRegister,
                specialPointer: array.virtualRegister,
                targetLabel: boundRealCall
            )

            if dst != ignoredResult {
                if arguments.argumentCountIncludingThis == 2 {
                    _ = emitNewArrayWithSize(dst, length: arguments.argumentRegister(0), in: &context)
                } else {
                    assert(arguments.argumentCountIncludingThis == 1)
                    OpNewArray.emit(
                        into: &sink,
                        context: &context,
                        dst: dst.virtualRegister,
                        argv: JSC.VirtualRegister(0),
                        argc: 0,
                        recommendedIndexingType: JSC.ArrayWithUndecided
                    )
                }
            }

        case .noExpectedFunction:
            return .noExpectedFunction
        }

        let boundDone = sink.labels.bind(done)
        OpJmp.emit(into: &sink, context: &context, targetLabel: boundDone)
        emitLabel(realCall, in: &context)

        return expectedFunction
    }

    @discardableResult
    private mutating func emitCall(
        _ opcodeID: OpcodeID,
        _ dst: RegisterID,
        _ function: RegisterID,
        _ expectedFunction: ExpectedFunction,
        _ arguments: inout CallArguments,
        divot: JSC.JSTextPosition,
        divotStart: JSC.JSTextPosition,
        divotEnd: JSC.JSTextPosition,
        _ debuggableCall: DebuggableCall,
        in context: inout GeneratorContext
    ) -> RegisterID {
        assert(
            opcodeID == OpCall.opcodeID || opcodeID == OpCallDirectEval.opcodeID || opcodeID == OpTailCall.opcodeID
                || opcodeID == OpCallIgnoreResult.opcodeID
        )
        assert(scratch.registers.refCount(of: function) != 0)

        // Generate code for arguments.
        var argument = 0
        if let argumentsNode = arguments.argumentsNode {
            if let spread = spreadArgument(of: arguments) {
                precondition(opcodeID != OpCallDirectEval.opcodeID)
                let expression = spread.expression
                if case .array(let arrayNode) = arena[expression].kind {
                    let elements = arrayNode.elements
                    if let elements, arena[elements].next == nil,
                        case .spread(let innerSpread) = arena[arena[elements].value].kind
                    {
                        let expression = innerSpread.expression
                        let argumentRegister = tempDestination(
                            emitNode(arguments.argumentRegister(0), expression, in: &context),
                            in: &context
                        )
                        scratch.registers.retainUse(argumentRegister)
                        defer { scratch.registers.releaseUse(argumentRegister) }
                        emitExpressionInfo(
                            divot: innerSpread.exceptionData.divot,
                            divotStart: innerSpread.exceptionData.divotStart,
                            divotEnd: innerSpread.exceptionData.divotEnd,
                            in: &context
                        )
                        OpSpread.emit(
                            into: &sink,
                            context: &context,
                            dst: argumentRegister.virtualRegister,
                            argument: argumentRegister.virtualRegister
                        )

                        let firstFree = newTemporary(in: &context)
                        return emitCallVarargs(
                            Self.varargsOpcode(for: opcodeID),
                            dst,
                            function,
                            thisRegister: arguments.thisRegister,
                            arguments: argumentRegister,
                            firstFreeRegister: firstFree,
                            firstVarArgOffset: 0,
                            divot: divot,
                            divotStart: divotStart,
                            divotEnd: divotEnd,
                            debuggableCall,
                            in: &context
                        )
                    }

                    if Self.varargsOpcode(for: opcodeID) == OpCallVarargs.opcodeID, elements != nil {
                        // This array literal is the one the parser synthesizes for f(a, ...b, c), so it
                        // never has holes: unlike a user-written literal, its elements come straight from
                        // the argument list. op_call_varargs_with_spread cannot express holes.
                        assert(!arena.hasElision(arrayNode))
                        return emitCallVarargsWithSpread(
                            dst,
                            function,
                            thisRegister: arguments.thisRegister,
                            elements,
                            divot: divot,
                            divotStart: divotStart,
                            divotEnd: divotEnd,
                            debuggableCall,
                            in: &context
                        )
                    }
                }
                let argumentRegister = emitBytecode(expression, arguments.argumentRegister(0), in: &context)
                if let argumentRegister { scratch.registers.retainUse(argumentRegister) }
                defer { if let argumentRegister { scratch.registers.releaseUse(argumentRegister) } }
                let firstFree = newTemporary(in: &context)
                return emitCallVarargs(
                    Self.varargsOpcode(for: opcodeID),
                    dst,
                    function,
                    thisRegister: arguments.thisRegister,
                    arguments: argumentRegister,
                    firstFreeRegister: firstFree,
                    firstVarArgOffset: 0,
                    divot: divot,
                    divotStart: divotStart,
                    divotEnd: divotEnd,
                    debuggableCall,
                    in: &context
                )
            }
            var node = argumentsNode.listNode
            while let current = node {
                emitNode(arguments.argumentRegister(argument), current, in: &context)
                argument += 1
                guard case .argumentList(let list) = arena[current].kind else {
                    preconditionFailure("an argument list holds only argument list nodes")
                }
                node = list.next
            }
        }

        // Reserve space for call frame.
        var callFrame: [RegisterID] = []
        callFrame.reserveCapacity(Int(callFrameHeaderSizeInRegisters))
        for _ in 0..<callFrameHeaderSizeInRegisters {
            let register = newTemporary(in: &context)
            scratch.registers.retainUse(register)
            callFrame.append(register)
        }
        defer {
            for register in callFrame {
                scratch.registers.releaseUse(register)
            }
        }

        if shouldEmitDebugHooks && debuggableCall == .yes {
            emitDebugHook(JSC.WillExecuteExpression, divotStart, in: &context)
        }

        emitExpressionInfo(divot: divot, divotStart: divotStart, divotEnd: divotEnd, in: &context)

        let done = newLabel()
        defer { sink.labels.releaseUse(done) }
        let expectedFunction = emitExpectedFunctionSnippet(dst, function, expectedFunction, &arguments, done: done, in: &context)

        if opcodeID == OpTailCall.opcodeID {
            emitLogShadowChickenTailIfNecessary(in: &context)
        }

        // Emit call.
        assert(dst != ignoredResult)
        let argumentCountIncludingThis = arguments.argumentCountIncludingThis
        let stackOffset = arguments.stackOffset
        switch opcodeID {
        case OpCallDirectEval.opcodeID:
            let scope = requireRegister(scopeRegister)
            let features = computeFeaturesForCallDirectEval()
            let valueProfile = nextValueProfileIndex(in: &context)
            OpCallDirectEval.emit(
                into: &sink,
                context: &context,
                dst: dst.virtualRegister,
                callee: function.virtualRegister,
                argc: argumentCountIncludingThis,
                argv: stackOffset,
                thisValue: thisRegister.virtualRegister,
                scope: scope.virtualRegister,
                lexicallyScopedFeatures: UInt32(features),
                valueProfile: valueProfile
            )
        case OpCallIgnoreResult.opcodeID:
            OpCallIgnoreResult.emit(
                into: &sink,
                context: &context,
                callee: function.virtualRegister,
                argc: argumentCountIncludingThis,
                argv: stackOffset
            )
            if shouldEmitTypeProfilerHooks {
                emitLoad(dst, GeneratorContext.encodedUndefined(), in: &context)
            }
        case OpTailCall.opcodeID:
            OpTailCall.emit(
                into: &sink,
                context: &context,
                dst: dst.virtualRegister,
                callee: function.virtualRegister,
                argc: argumentCountIncludingThis,
                argv: stackOffset
            )
        default:
            let valueProfile = nextValueProfileIndex(in: &context)
            OpCall.emit(
                into: &sink,
                context: &context,
                dst: dst.virtualRegister,
                callee: function.virtualRegister,
                argc: argumentCountIncludingThis,
                argv: stackOffset,
                valueProfile: valueProfile
            )
        }

        if expectedFunction != .noExpectedFunction {
            emitLabel(done, in: &context)
        }

        return dst
    }

    @discardableResult
    mutating func emitCallVarargsWithSpread(
        _ dst: RegisterID,
        _ function: RegisterID,
        thisRegister: RegisterID?,
        _ elements: ElementID?,
        divot: JSC.JSTextPosition,
        divotStart: JSC.JSTextPosition,
        divotEnd: JSC.JSTextPosition,
        _ debuggableCall: DebuggableCall,
        in context: inout GeneratorContext
    ) -> RegisterID {
        var argv: [RegisterID] = []
        defer {
            for register in argv {
                scratch.registers.releaseUse(register)
            }
        }
        let bitVectorIndex = emitSpreadElements(elements, argv: &argv, in: &context)
        // firstFree must be below every argv register so that numUsedStackSlots (= -firstFree) covers the
        // whole argument block and the callee frame is placed beneath it.
        let firstFreeRegister = newTemporary(in: &context)
        scratch.registers.retainUse(firstFreeRegister)
        defer { scratch.registers.releaseUse(firstFreeRegister) }

        if shouldEmitDebugHooks && debuggableCall == .yes {
            emitDebugHook(JSC.WillExecuteExpression, divotStart, in: &context)
        }

        emitExpressionInfo(divot: divot, divotStart: divotStart, divotEnd: divotEnd, in: &context)
        assert(dst != ignoredResult)
        let thisValue = requireRegister(thisRegister)
        let valueProfile = nextValueProfileIndex(in: &context)
        OpCallVarargsWithSpread.emit(
            into: &sink,
            context: &context,
            dst: dst.virtualRegister,
            callee: function.virtualRegister,
            thisValue: thisValue.virtualRegister,
            firstFree: firstFreeRegister.virtualRegister,
            argv: argv[0].virtualRegister,
            argc: UInt32(argv.count),
            bitVector: bitVectorIndex,
            valueProfile: valueProfile
        )
        return dst
    }

    // The public emitCallVarargs and the template emitCallVarargs<CallOp>: op_call_varargs, op_tail_call_varargs or op_construct_varargs.
    @discardableResult
    mutating func emitCallVarargs(
        _ dst: RegisterID,
        _ function: RegisterID,
        thisRegister: RegisterID?,
        arguments: RegisterID?,
        firstFreeRegister: RegisterID,
        firstVarArgOffset: Int32,
        divot: JSC.JSTextPosition,
        divotStart: JSC.JSTextPosition,
        divotEnd: JSC.JSTextPosition,
        _ debuggableCall: DebuggableCall,
        in context: inout GeneratorContext
    ) -> RegisterID {
        emitCallVarargs(
            OpCallVarargs.opcodeID,
            dst,
            function,
            thisRegister: thisRegister,
            arguments: arguments,
            firstFreeRegister: firstFreeRegister,
            firstVarArgOffset: firstVarArgOffset,
            divot: divot,
            divotStart: divotStart,
            divotEnd: divotEnd,
            debuggableCall,
            in: &context
        )
    }

    @discardableResult
    mutating func emitCallVarargsInTailPosition(
        _ dst: RegisterID,
        _ function: RegisterID,
        thisRegister: RegisterID?,
        arguments: RegisterID?,
        firstFreeRegister: RegisterID,
        firstVarArgOffset: Int32,
        divot: JSC.JSTextPosition,
        divotStart: JSC.JSTextPosition,
        divotEnd: JSC.JSTextPosition,
        _ debuggableCall: DebuggableCall,
        in context: inout GeneratorContext
    ) -> RegisterID {
        emitCallVarargs(
            allowTailCallOptimization ? OpTailCallVarargs.opcodeID : OpCallVarargs.opcodeID,
            dst,
            function,
            thisRegister: thisRegister,
            arguments: arguments,
            firstFreeRegister: firstFreeRegister,
            firstVarArgOffset: firstVarArgOffset,
            divot: divot,
            divotStart: divotStart,
            divotEnd: divotEnd,
            debuggableCall,
            in: &context
        )
    }

    @discardableResult
    mutating func emitConstructVarargs(
        _ dst: RegisterID,
        _ function: RegisterID,
        thisRegister: RegisterID?,
        arguments: RegisterID?,
        firstFreeRegister: RegisterID,
        firstVarArgOffset: Int32,
        divot: JSC.JSTextPosition,
        divotStart: JSC.JSTextPosition,
        divotEnd: JSC.JSTextPosition,
        _ debuggableCall: DebuggableCall,
        in context: inout GeneratorContext
    ) -> RegisterID {
        emitCallVarargs(
            OpConstructVarargs.opcodeID,
            dst,
            function,
            thisRegister: thisRegister,
            arguments: arguments,
            firstFreeRegister: firstFreeRegister,
            firstVarArgOffset: firstVarArgOffset,
            divot: divot,
            divotStart: divotStart,
            divotEnd: divotEnd,
            debuggableCall,
            in: &context
        )
    }

    @discardableResult
    private mutating func emitSuperConstructVarargs(
        _ dst: RegisterID,
        _ function: RegisterID,
        thisRegister: RegisterID?,
        arguments: RegisterID?,
        firstFreeRegister: RegisterID,
        firstVarArgOffset: Int32,
        divot: JSC.JSTextPosition,
        divotStart: JSC.JSTextPosition,
        divotEnd: JSC.JSTextPosition,
        _ debuggableCall: DebuggableCall,
        in context: inout GeneratorContext
    ) -> RegisterID {
        emitCallVarargs(
            OpSuperConstructVarargs.opcodeID,
            dst,
            function,
            thisRegister: thisRegister,
            arguments: arguments,
            firstFreeRegister: firstFreeRegister,
            firstVarArgOffset: firstVarArgOffset,
            divot: divot,
            divotStart: divotStart,
            divotEnd: divotEnd,
            debuggableCall,
            in: &context
        )
    }

    private mutating func emitCallVarargs(
        _ opcodeID: OpcodeID,
        _ dst: RegisterID,
        _ function: RegisterID,
        thisRegister: RegisterID?,
        arguments: RegisterID?,
        firstFreeRegister: RegisterID,
        firstVarArgOffset: Int32,
        divot: JSC.JSTextPosition,
        divotStart: JSC.JSTextPosition,
        divotEnd: JSC.JSTextPosition,
        _ debuggableCall: DebuggableCall,
        in context: inout GeneratorContext
    ) -> RegisterID {
        if shouldEmitDebugHooks && debuggableCall == .yes {
            emitDebugHook(JSC.WillExecuteExpression, divotStart, in: &context)
        }

        emitExpressionInfo(divot: divot, divotStart: divotStart, divotEnd: divotEnd, in: &context)

        if opcodeID == OpTailCallVarargs.opcodeID {
            emitLogShadowChickenTailIfNecessary(in: &context)
        }

        // Emit call.
        assert(dst != ignoredResult)
        let thisValue = requireRegister(thisRegister).virtualRegister
        let argumentsRegister = arguments?.virtualRegister ?? JSC.VirtualRegister(0)
        switch opcodeID {
        case OpTailCallVarargs.opcodeID:
            OpTailCallVarargs.emit(
                into: &sink,
                context: &context,
                dst: dst.virtualRegister,
                callee: function.virtualRegister,
                thisValue: thisValue,
                arguments: argumentsRegister,
                firstFree: firstFreeRegister.virtualRegister,
                firstVarArg: firstVarArgOffset
            )
        case OpConstructVarargs.opcodeID:
            let valueProfile = nextValueProfileIndex(in: &context)
            OpConstructVarargs.emit(
                into: &sink,
                context: &context,
                dst: dst.virtualRegister,
                callee: function.virtualRegister,
                thisValue: thisValue,
                arguments: argumentsRegister,
                firstFree: firstFreeRegister.virtualRegister,
                firstVarArg: firstVarArgOffset,
                valueProfile: valueProfile
            )
        case OpSuperConstructVarargs.opcodeID:
            let valueProfile = nextValueProfileIndex(in: &context)
            OpSuperConstructVarargs.emit(
                into: &sink,
                context: &context,
                dst: dst.virtualRegister,
                callee: function.virtualRegister,
                thisValue: thisValue,
                arguments: argumentsRegister,
                firstFree: firstFreeRegister.virtualRegister,
                firstVarArg: firstVarArgOffset,
                valueProfile: valueProfile
            )
        default:
            assert(opcodeID == OpCallVarargs.opcodeID)
            let valueProfile = nextValueProfileIndex(in: &context)
            OpCallVarargs.emit(
                into: &sink,
                context: &context,
                dst: dst.virtualRegister,
                callee: function.virtualRegister,
                thisValue: thisValue,
                arguments: argumentsRegister,
                firstFree: firstFreeRegister.virtualRegister,
                firstVarArg: firstVarArgOffset,
                valueProfile: valueProfile
            )
        }
        return dst
    }

    @discardableResult
    mutating func emitConstruct(
        _ dst: RegisterID,
        _ function: RegisterID,
        lazyThis: RegisterID?,
        _ expectedFunction: ExpectedFunction,
        _ arguments: inout CallArguments,
        divot: JSC.JSTextPosition,
        divotStart: JSC.JSTextPosition,
        divotEnd: JSC.JSTextPosition,
        in context: inout GeneratorContext
    ) -> RegisterID {
        emitConstructImpl(
            OpConstruct.opcodeID,
            dst,
            function,
            lazyThis: lazyThis,
            expectedFunction,
            &arguments,
            divot: divot,
            divotStart: divotStart,
            divotEnd: divotEnd,
            isDefaultDerivedConstructorCall: false,
            in: &context
        )
    }

    @discardableResult
    mutating func emitSuperConstruct(
        _ dst: RegisterID,
        _ function: RegisterID,
        lazyThis: RegisterID?,
        _ expectedFunction: ExpectedFunction,
        _ arguments: inout CallArguments,
        divot: JSC.JSTextPosition,
        divotStart: JSC.JSTextPosition,
        divotEnd: JSC.JSTextPosition,
        isDefaultDerivedConstructorCall: Bool,
        in context: inout GeneratorContext
    ) -> RegisterID {
        emitConstructImpl(
            OpSuperConstruct.opcodeID,
            dst,
            function,
            lazyThis: lazyThis,
            expectedFunction,
            &arguments,
            divot: divot,
            divotStart: divotStart,
            divotEnd: divotEnd,
            isDefaultDerivedConstructorCall: isDefaultDerivedConstructorCall,
            in: &context
        )
    }

    // The template emitConstructImpl<ConstructOp>: op_construct or op_super_construct.
    private mutating func emitConstructImpl(
        _ opcodeID: OpcodeID,
        _ dst: RegisterID,
        _ function: RegisterID,
        lazyThis: RegisterID?,
        _ expectedFunction: ExpectedFunction,
        _ arguments: inout CallArguments,
        divot: JSC.JSTextPosition,
        divotStart: JSC.JSTextPosition,
        divotEnd: JSC.JSTextPosition,
        isDefaultDerivedConstructorCall: Bool,
        in context: inout GeneratorContext
    ) -> RegisterID {
        assert(scratch.registers.refCount(of: function) != 0)
        // Generate code for arguments.
        var argument = 0
        if let argumentsNode = arguments.argumentsNode {
            if let spread = spreadArgument(of: arguments) {
                let expression = spread.expression
                if case .array(let arrayNode) = arena[expression].kind, let elements = arrayNode.elements,
                    arena[elements].next == nil,
                    case .spread(let innerSpread) = arena[arena[elements].value].kind
                {
                    let expression = innerSpread.expression
                    let argumentRegister = tempDestination(
                        emitNode(arguments.argumentRegister(0), expression, in: &context),
                        in: &context
                    )
                    scratch.registers.retainUse(argumentRegister)
                    defer { scratch.registers.releaseUse(argumentRegister) }
                    if !isDefaultDerivedConstructorCall {
                        emitExpressionInfo(
                            divot: innerSpread.exceptionData.divot,
                            divotStart: innerSpread.exceptionData.divotStart,
                            divotEnd: innerSpread.exceptionData.divotEnd,
                            in: &context
                        )
                        OpSpread.emit(
                            into: &sink,
                            context: &context,
                            dst: argumentRegister.virtualRegister,
                            argument: argumentRegister.virtualRegister
                        )
                    }
                    move(arguments.thisRegister, requireRegister(lazyThis), in: &context)
                    let firstFree = newTemporary(in: &context)
                    return emitCallVarargs(
                        Self.varargsOpcode(for: opcodeID),
                        dst,
                        function,
                        thisRegister: arguments.thisRegister,
                        arguments: argumentRegister,
                        firstFreeRegister: firstFree,
                        firstVarArgOffset: 0,
                        divot: divot,
                        divotStart: divotStart,
                        divotEnd: divotEnd,
                        .no,
                        in: &context
                    )
                }
                let argumentRegister = emitBytecode(expression, arguments.argumentRegister(0), in: &context)
                if let argumentRegister { scratch.registers.retainUse(argumentRegister) }
                defer { if let argumentRegister { scratch.registers.releaseUse(argumentRegister) } }
                move(arguments.thisRegister, requireRegister(lazyThis), in: &context)
                let firstFree = newTemporary(in: &context)
                return emitCallVarargs(
                    Self.varargsOpcode(for: opcodeID),
                    dst,
                    function,
                    thisRegister: arguments.thisRegister,
                    arguments: argumentRegister,
                    firstFreeRegister: firstFree,
                    firstVarArgOffset: 0,
                    divot: divot,
                    divotStart: divotStart,
                    divotEnd: divotEnd,
                    .no,
                    in: &context
                )
            }
            var node = argumentsNode.listNode
            while let current = node {
                emitNode(arguments.argumentRegister(argument), current, in: &context)
                argument += 1
                guard case .argumentList(let list) = arena[current].kind else {
                    preconditionFailure("an argument list holds only argument list nodes")
                }
                node = list.next
            }
        }

        move(arguments.thisRegister, requireRegister(lazyThis), in: &context)

        // Reserve space for call frame.
        var callFrame: [RegisterID] = []
        callFrame.reserveCapacity(Int(callFrameHeaderSizeInRegisters))
        for _ in 0..<callFrameHeaderSizeInRegisters {
            let register = newTemporary(in: &context)
            scratch.registers.retainUse(register)
            callFrame.append(register)
        }
        defer {
            for register in callFrame {
                scratch.registers.releaseUse(register)
            }
        }

        emitExpressionInfo(divot: divot, divotStart: divotStart, divotEnd: divotEnd, in: &context)

        let done = newLabel()
        defer { sink.labels.releaseUse(done) }
        let expectedFunction = emitExpectedFunctionSnippet(dst, function, expectedFunction, &arguments, done: done, in: &context)

        let argumentCountIncludingThis = arguments.argumentCountIncludingThis
        let stackOffset = arguments.stackOffset
        let valueProfile = nextValueProfileIndex(in: &context)
        if opcodeID == OpSuperConstruct.opcodeID {
            OpSuperConstruct.emit(
                into: &sink,
                context: &context,
                dst: dst.virtualRegister,
                callee: function.virtualRegister,
                argc: argumentCountIncludingThis,
                argv: stackOffset,
                valueProfile: valueProfile
            )
        } else {
            assert(opcodeID == OpConstruct.opcodeID)
            OpConstruct.emit(
                into: &sink,
                context: &context,
                dst: dst.virtualRegister,
                callee: function.virtualRegister,
                argc: argumentCountIncludingThis,
                argv: stackOffset,
                valueProfile: valueProfile
            )
        }

        if expectedFunction != .noExpectedFunction {
            emitLabel(done, in: &context)
        }

        return dst
    }
}

// MARK: Arrays with elements

extension BytecodeGenerator {
    // stops at first elision
    @discardableResult
    mutating func emitNewArray(
        _ dst: RegisterID,
        _ elements: ElementID?,
        length: UInt32,
        recommendedIndexingType: JSC.IndexingType,
        in context: inout GeneratorContext
    ) -> RegisterID {
        var argv: [RegisterID] = []
        defer {
            for register in argv {
                scratch.registers.releaseUse(register)
            }
        }
        var length = length
        var node = elements
        while let current = node {
            if length == 0 {
                break
            }
            length -= 1
            let value = arena[current].value
            assert(!arena[value].isSpreadExpression)
            let register = newTemporary(in: &context)
            scratch.registers.retainUse(register)
            argv.append(register)
            // op_new_array requires the initial values to be a sequential range of registers
            assert(argv.count == 1 || argv[argv.count - 1].index == argv[argv.count - 2].index - 1)
            emitNode(register, value, in: &context)
            node = arena[current].next
        }
        assert(length == 0)
        OpNewArray.emit(
            into: &sink,
            context: &context,
            dst: dst.virtualRegister,
            argv: argv.first?.virtualRegister ?? JSC.VirtualRegister(0),
            argc: UInt32(argv.count),
            recommendedIndexingType: recommendedIndexingType
        )
        return dst
    }

    @discardableResult
    mutating func emitNewArrayByReversingArguments(
        _ dst: RegisterID,
        _ arguments: inout CallArguments,
        in context: inout GeneratorContext
    ) -> RegisterID {
        // The count includes `this`, so this never wraps.
        let length = arguments.argumentCountIncludingThis &- 1
        let temporary = newTemporary(in: &context)
        scratch.registers.retainUse(temporary)
        defer { scratch.registers.releaseUse(temporary) }
        for index in 0..<Int(length / 2) {
            let low = arguments.argumentRegister(index)
            let high = arguments.argumentRegister(Int(length) - 1 - index)
            move(temporary, low, in: &context)
            move(low, high, in: &context)
            move(high, temporary, in: &context)
        }
        OpNewArray.emit(
            into: &sink,
            context: &context,
            dst: dst.virtualRegister,
            argv: length != 0 ? arguments.argumentRegister(Int(length) - 1).virtualRegister : JSC.VirtualRegister(0),
            argc: length,
            recommendedIndexingType: JSC.ArrayWithUndecided
        )
        return dst
    }

    // FIXME: new_array_with_spread should use an array allocation profile and take a recommendedIndexingType
    @discardableResult
    mutating func emitNewArrayWithSpread(_ dst: RegisterID, _ elements: ElementID?, in context: inout GeneratorContext) -> RegisterID {
        var argv: [RegisterID] = []
        defer {
            for register in argv {
                scratch.registers.releaseUse(register)
            }
        }
        let bitVectorIndex = emitSpreadElements(elements, argv: &argv, in: &context)
        OpNewArrayWithSpread.emit(
            into: &sink,
            context: &context,
            dst: dst.virtualRegister,
            argv: argv[0].virtualRegister,
            argc: UInt32(argv.count),
            bitVector: bitVectorIndex
        )
        return dst
    }
}

// MARK: Function creation

extension BytecodeGenerator {
    mutating func emitNewFunctionExpressionCommon(
        _ dst: RegisterID,
        _ metadata: FunctionMetadataHandle,
        in context: inout GeneratorContext
    ) {
        let function = makeFunction(metadata, in: &context)
        let index = context.addFunctionExpr(function)
        let scope = requireRegister(scopeRegister).virtualRegister

        switch context.functionMetadataTraits(metadata.index).parseMode {
        case .GeneratorWrapperFunctionMode, .GeneratorWrapperMethodMode:
            OpNewGeneratorFuncExp.emit(into: &sink, context: &context, dst: dst.virtualRegister, scope: scope, functionDecl: index)
        case .AsyncFunctionMode, .AsyncMethodMode, .AsyncArrowFunctionMode:
            OpNewAsyncFuncExp.emit(into: &sink, context: &context, dst: dst.virtualRegister, scope: scope, functionDecl: index)
        case .AsyncGeneratorWrapperFunctionMode, .AsyncGeneratorWrapperMethodMode:
            OpNewAsyncGeneratorFuncExp.emit(into: &sink, context: &context, dst: dst.virtualRegister, scope: scope, functionDecl: index)
        default:
            OpNewFuncExp.emit(into: &sink, context: &context, dst: dst.virtualRegister, scope: scope, functionDecl: index)
        }
    }

    @discardableResult
    mutating func emitNewFunctionExpression(_ dst: RegisterID, _ node: ExprID, in context: inout GeneratorContext) -> RegisterID {
        guard case .funcExpr(let function) = arena[node].kind else {
            preconditionFailure("a function expression node")
        }
        emitNewFunctionExpressionCommon(dst, function.metadata, in: &context)
        return dst
    }

    @discardableResult
    mutating func emitNewArrowFunctionExpression(_ dst: RegisterID, _ node: ExprID, in context: inout GeneratorContext) -> RegisterID {
        guard case .arrowFuncExpr(let function) = arena[node].kind else {
            preconditionFailure("an arrow function node")
        }
        assert(
            [JSC.SourceParseMode.ArrowFunctionMode, .AsyncArrowFunctionMode]
                .contains(
                    context.functionMetadataTraits(function.metadata.index).parseMode
                )
        )
        emitNewFunctionExpressionCommon(dst, function.metadata, in: &context)
        return dst
    }

    @discardableResult
    mutating func emitNewMethodDefinition(_ dst: RegisterID, _ node: ExprID, in context: inout GeneratorContext) -> RegisterID {
        guard case .methodDefinition(let function) = arena[node].kind else {
            preconditionFailure("a method definition node")
        }
        assert(JSC.isMethodParseMode(context.functionMetadataTraits(function.metadata.index).parseMode))
        emitNewFunctionExpressionCommon(dst, function.metadata, in: &context)
        return dst
    }

    @discardableResult
    mutating func emitNewDefaultConstructor(
        _ dst: RegisterID,
        _ constructorKind: JSC.ConstructorKind,
        name: JSC.Identifier,
        ecmaName: JSC.Identifier,
        classSource: JSC.JSParseExtent,
        _ needsClassFieldInitializer: JSC.NeedsClassFieldInitializer,
        _ privateBrandRequirement: JSC.PrivateBrandRequirement,
        in context: inout GeneratorContext
    ) -> RegisterID {
        let executable = context.createDefaultConstructor(
            constructorKind,
            name,
            ecmaName,
            classSource,
            needsClassFieldInitializer,
            privateBrandRequirement
        )

        let index = context.addFunctionExpr(executable)

        let scope = requireRegister(scopeRegister)
        OpNewFuncExp.emit(into: &sink, context: &context, dst: dst.virtualRegister, scope: scope.virtualRegister, functionDecl: index)
        return dst
    }

    @discardableResult
    mutating func emitNewClassFieldInitializerFunction(
        _ dst: RegisterID,
        _ classElementDefinitions: consuming [ClassElementDefinition],
        isDerived: Bool,
        in context: inout GeneratorContext
    ) -> RegisterID {
        let newDerivedContextType: JSC.DerivedContextType
        let superBinding: JSC.SuperBinding
        if !isDerived {
            newDerivedContextType = .None
            superBinding = .NotNeeded
        } else {
            newDerivedContextType = .DerivedMethodContext
            superBinding = .Needed
        }

        let variablesUnderTDZ = getVariablesUnderTDZ(in: &context)
        let parentPrivateNameEnvironment = getAvailablePrivateAccessNames(in: &context)

        for definition in classElementDefinitions {
            context.classElementDefinitionAppend(
                definition.ident,
                definition.position,
                definition.initializerPosition != nil,
                definition.initializerPosition ?? JSC.JSTextPosition(),
                definition.kind.rawValue
            )
        }
        let initializer = context.createClassFieldInitializerFunction(
            isBuiltinFunction ? JSC.UnlinkedBuiltinFunction : JSC.UnlinkedNormalFunction,
            scriptMode,
            variablesUnderTDZ,
            parentPrivateNameEnvironment ?? JSC.JSGenPrivateNames(),
            newDerivedContextType,
            superBinding
        )

        let index = context.addFunctionExpr(initializer)
        let scope = requireRegister(scopeRegister)
        OpNewFuncExp.emit(into: &sink, context: &context, dst: dst.virtualRegister, scope: scope.virtualRegister, functionDecl: index)
        return dst
    }

    @discardableResult
    mutating func emitNewFunction(_ dst: RegisterID, _ metadata: FunctionMetadataHandle, in context: inout GeneratorContext) -> RegisterID {
        let function = makeFunction(metadata, in: &context)
        let index = context.addFunctionDecl(function)
        let parseMode = context.functionMetadataTraits(metadata.index).parseMode
        let scope = requireRegister(scopeRegister).virtualRegister
        if JSC.isGeneratorWrapperParseMode(parseMode) {
            OpNewGeneratorFunc.emit(into: &sink, context: &context, dst: dst.virtualRegister, scope: scope, functionDecl: index)
        } else if parseMode == .AsyncFunctionMode {
            OpNewAsyncFunc.emit(into: &sink, context: &context, dst: dst.virtualRegister, scope: scope, functionDecl: index)
        } else if JSC.isAsyncGeneratorWrapperParseMode(parseMode) {
            OpNewAsyncGeneratorFunc.emit(into: &sink, context: &context, dst: dst.virtualRegister, scope: scope, functionDecl: index)
        } else {
            OpNewFunc.emit(into: &sink, context: &context, dst: dst.virtualRegister, scope: scope, functionDecl: index)
        }
        return dst
    }

    mutating func shouldSetFunctionName(_ node: ExprID, in context: inout GeneratorContext) -> Bool {
        switch arena[node].kind {
        case .funcExpr(let function), .arrowFuncExpr(let function), .methodDefinition(let function):
            if !context.functionMetadataEcmaName(function.metadata.index).isNull() {
                return false
            }
        case .classExpr(let classExprNode):
            if !classExprNode.ecmaName.isNull {
                return false
            }
            let nameKey = key(.name, in: &context).rawValue
            // The cache is moved out for the walk, which reads the arena while the closure fills the cache.
            var keys = exchange(&self.keys, with: IdentifierKeyCache())
            defer { self.keys = keys }
            if arena.hasStaticProperty(
                classExprNode,
                nameKey,
                identifierKey: { keys.key(of: $0, in: &context).rawValue }
            ) {
                return false
            }
        default:
            return false
        }

        return true
    }

    @discardableResult
    mutating func emitInstanceFieldInitializationIfNeeded(
        _ dst: RegisterID,
        constructor: RegisterID,
        divot: JSC.JSTextPosition,
        divotStart: JSC.JSTextPosition,
        divotEnd: JSC.JSTextPosition,
        in context: inout GeneratorContext
    ) -> RegisterID {
        if !(isConstructor || isDerivedConstructorContext) || needsClassFieldInitializer == .No {
            return dst
        }

        let initializer = emitDirectGetById(
            newTemporary(in: &context),
            base: constructor,
            property: context.commonIdentifier(.InstanceFieldInitializerPrivateName),
            in: &context
        )
        scratch.registers.retainUse(initializer)
        defer { scratch.registers.releaseUse(initializer) }
        var arguments = CallArguments(&self, nil, in: &context)
        emitMove(arguments.thisRegister, dst, in: &context)
        emitCallIgnoreResult(
            newTemporary(in: &context),
            initializer,
            .noExpectedFunction,
            &arguments,
            divot: divot,
            divotStart: divotStart,
            divotEnd: divotEnd,
            .no,
            in: &context
        )
        arguments.release(in: &self)

        return dst
    }
}

// MARK: Private brands

extension BytecodeGenerator {
    mutating func emitCreatePrivateBrand(
        divot: JSC.JSTextPosition,
        divotStart: JSC.JSTextPosition,
        divotEnd: JSC.JSTextPosition,
        in context: inout GeneratorContext
    ) {
        let createPrivateSymbol = moveLinkTimeConstant(nil, .createPrivateSymbol, in: &context)
        scratch.registers.retainUse(createPrivateSymbol)
        defer { scratch.registers.releaseUse(createPrivateSymbol) }

        var arguments = CallArguments(&self, nil, additionalArguments: 1, in: &context)
        emitLoad(arguments.thisRegister, GeneratorContext.encodedUndefined(), in: &context)
        // The C++ passes jsEmptyString(m_vm), a JSString*, which overload resolution sends to emitLoad(RegisterID*, bool):
        // the description argument is the constant true, not the empty string.
        emitLoad(arguments.argumentRegister(0), true, in: &context)
        let newSymbol = emitCall(
            finalDestination(nil, createPrivateSymbol, in: &context),
            createPrivateSymbol,
            .noExpectedFunction,
            &arguments,
            divot: divot,
            divotStart: divotStart,
            divotEnd: divotEnd,
            .no,
            in: &context
        )

        let privateBrandVar = variable(context.commonIdentifier(.PrivateBrandPrivateName), in: &context)

        emitPutToScope(scopeRegister, privateBrandVar, value: newSymbol, JSC.DoNotThrowIfNotFound, .ConstInitialization, in: &context)
        arguments.release(in: &self)
    }

    mutating func emitInstallPrivateBrand(_ target: RegisterID, in context: inout GeneratorContext) {
        let privateBrandVar = variable(context.commonIdentifier(.PrivateBrandPrivateName), in: &context)
        let privateBrandVarScope = emitResolveScope(nil, privateBrandVar, in: &context)
        if let privateBrandVarScope { scratch.registers.retainUse(privateBrandVarScope) }
        defer {
            if let privateBrandVarScope { scratch.registers.releaseUse(privateBrandVarScope) }
        }
        let isStatic = false
        let privateBrandSymbol = emitGetPrivateBrand(
            newTemporary(in: &context),
            scope: requireRegister(privateBrandVarScope),
            isStatic: isStatic,
            in: &context
        )
        OpSetPrivateBrand.emit(into: &sink, context: &context, base: target.virtualRegister, brand: privateBrandSymbol.virtualRegister)
    }

    mutating func emitInstallPrivateClassBrand(_ target: RegisterID, in context: inout GeneratorContext) {
        let privateBrandVar = variable(context.commonIdentifier(.PrivateClassBrandPrivateName), in: &context)
        emitPutToScope(scopeRegister, privateBrandVar, value: target, JSC.DoNotThrowIfNotFound, .ConstInitialization, in: &context)
    }

    @discardableResult
    mutating func emitGetPrivateBrand(
        _ dst: RegisterID,
        scope: RegisterID,
        isStatic: Bool,
        in context: inout GeneratorContext
    ) -> RegisterID {
        let killed = kill(dst, in: &context)
        let brandName = context.commonIdentifier(isStatic ? .PrivateClassBrandPrivateName : .PrivateBrandPrivateName)
        let brandIndex = addConstant(brandName, in: &context)
        let getPutInfo = JSC.GetPutInfo(JSC.ThrowIfNotFound, JSC.ResolvedClosureVar, JSC.InitializationMode.NotInitialization, ecmaMode)
        let valueProfile = nextValueProfileIndex(in: &context)
        OpGetFromScope.emit(
            into: &sink,
            context: &context,
            dst: killed.virtualRegister,
            scope: scope.virtualRegister,
            var: brandIndex,
            getPutInfo: getPutInfo,
            localScopeDepth: 0,
            offset: isStatic ? GeneratorContext.privateClassBrandOffset() : GeneratorContext.privateBrandOffset(),
            valueProfile: valueProfile
        )
        return dst
    }

    @discardableResult
    mutating func emitHasPrivateBrand(
        _ dst: RegisterID,
        base: RegisterID,
        brand: RegisterID,
        isStatic: Bool,
        in context: inout GeneratorContext
    ) -> RegisterID {
        if isStatic {
            let isObjectLabel = newLabel()
            defer { sink.labels.releaseUse(isObjectLabel) }
            emitJumpIfTrue(emitIsObject(newTemporary(in: &context), base, in: &context), isObjectLabel, in: &context)
            emitThrowTypeError(.staticPrivateMethodOrAccessorOfNonObject, in: &context)
            emitLabel(isObjectLabel, in: &context)
            _ = emitEqualityOp(.stricteq, dst: dst, base, brand, in: &context)
        } else {
            OpHasPrivateBrand.emit(
                into: &sink,
                context: &context,
                dst: dst.virtualRegister,
                base: base.virtualRegister,
                brand: brand.virtualRegister
            )
        }
        return dst
    }

    mutating func emitCheckPrivateBrand(_ base: RegisterID, brand: RegisterID, isStatic: Bool, in context: inout GeneratorContext) {
        if isStatic {
            let brandCheckOkLabel = newLabel()
            defer { sink.labels.releaseUse(brandCheckOkLabel) }
            emitJumpIfTrue(
                emitEqualityOp(.stricteq, dst: newTemporary(in: &context), base, brand, in: &context),
                brandCheckOkLabel,
                in: &context
            )
            emitThrowTypeError(.staticPrivateMethodOrAccessor, in: &context)
            emitLabel(brandCheckOkLabel, in: &context)
            return
        }
        OpCheckPrivateBrand.emit(into: &sink, context: &context, base: base.virtualRegister, brand: brand.virtualRegister)
    }
}

// MARK: Define property and template objects

extension BytecodeGenerator {
    mutating func emitCallDefineProperty(
        _ newObject: RegisterID,
        propertyNameRegister: RegisterID,
        valueRegister: RegisterID?,
        getterRegister: RegisterID?,
        setterRegister: RegisterID?,
        options: UInt32,
        _ position: JSC.JSTextPosition,
        in context: inout GeneratorContext
    ) {
        var attributes = JSC.DefinePropertyAttributes()
        if options & PropertyDescriptorOption.propertyConfigurable.rawValue != 0 {
            attributes.setConfigurable(true)
        }

        if options & PropertyDescriptorOption.propertyWritable.rawValue != 0 {
            attributes.setWritable(true)
        } else if valueRegister != nil {
            attributes.setWritable(false)
        }

        if options & PropertyDescriptorOption.propertyEnumerable.rawValue != 0 {
            attributes.setEnumerable(true)
        }

        if valueRegister != nil {
            attributes.setValue()
        }
        if getterRegister != nil {
            attributes.setGet()
        }
        if setterRegister != nil {
            attributes.setSet()
        }

        assert(valueRegister == nil || (getterRegister == nil && setterRegister == nil))

        emitExpressionInfo(divot: position, divotStart: position, divotEnd: position, in: &context)

        if attributes.hasGet() || attributes.hasSet() {
            var throwTypeErrorFunction: RegisterID?
            if !attributes.hasGet() || !attributes.hasSet() {
                let function = moveLinkTimeConstant(nil, .throwTypeErrorFunction, in: &context)
                scratch.registers.retainUse(function)
                throwTypeErrorFunction = function
            }
            defer {
                if let throwTypeErrorFunction { scratch.registers.releaseUse(throwTypeErrorFunction) }
            }

            let getter = requireRegister(attributes.hasGet() ? getterRegister : throwTypeErrorFunction)
            scratch.registers.retainUse(getter)
            defer { scratch.registers.releaseUse(getter) }

            let setter = requireRegister(attributes.hasSet() ? setterRegister : throwTypeErrorFunction)
            scratch.registers.retainUse(setter)
            defer { scratch.registers.releaseUse(setter) }

            let attributesRegister = requireRegister(
                emitLoad(nil, GeneratorContext.encodedNumber(attributes.rawRepresentation()), in: &context)
            )
            OpDefineAccessorProperty.emit(
                into: &sink,
                context: &context,
                base: newObject.virtualRegister,
                property: propertyNameRegister.virtualRegister,
                getter: getter.virtualRegister,
                setter: setter.virtualRegister,
                attributes: attributesRegister.virtualRegister
            )
        } else {
            let value = requireRegister(valueRegister)
            let attributesRegister = requireRegister(
                emitLoad(nil, GeneratorContext.encodedNumber(attributes.rawRepresentation()), in: &context)
            )
            OpDefineDataProperty.emit(
                into: &sink,
                context: &context,
                base: newObject.virtualRegister,
                property: propertyNameRegister.virtualRegister,
                value: value.virtualRegister,
                attributes: attributesRegister.virtualRegister
            )
        }
    }

    mutating func emitGetTemplateObject(_ dst: RegisterID?, _ node: ExprID, in context: inout GeneratorContext) -> RegisterID {
        guard case .taggedTemplate(let taggedTemplate) = arena[node].kind,
            case .templateLiteral(let templateLiteral) = arena[taggedTemplate.templateLiteral].kind
        else {
            preconditionFailure("a tagged template node")
        }

        var templateString: ExpressionListID? = templateLiteral.templateStrings
        while let current = templateString {
            guard case .templateString(let string) = arena[arena[current].value].kind else {
                preconditionFailure("a template literal's strings are template string nodes")
            }
            guard let raw = string.raw else {
                preconditionFailure("a template string has its raw string")
            }
            let rawString = identifier(raw, in: &context)
            if let cooked = string.cooked {
                context.templateStringAppend(rawString, true, identifier(cooked, in: &context))
            } else {
                context.templateStringAppend(rawString, false, JSC.Identifier())
            }
            templateString = arena[current].next
        }
        let constant = addTemplateObjectConstant(endOffset: arena[node].endOffset, in: &context)
        scratch.registers.retainUse(constant)
        defer { scratch.registers.releaseUse(constant) }
        guard let dst else {
            return constant
        }
        return requireRegister(move(dst, constant, in: &context))
    }
}
