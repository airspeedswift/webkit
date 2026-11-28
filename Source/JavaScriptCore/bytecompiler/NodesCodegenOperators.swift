//  Copyright (C) 1999-2002 Harri Porten (porten@kde.org)
//  Copyright (C) 2001 Peter Kelly (pmk@post.com)
//  Copyright (C) 2003-2022 Apple Inc. All rights reserved.
//  Copyright (C) 2007 Cameron Zwarich (cwzwarich@uwaterloo.ca)
//  Copyright (C) 2007 Maks Orlovich
//  Copyright (C) 2007 Eric Seidel <eric@webkit.org>
// Copyright (C) 2012 Igalia, S.L.
//
//  This library is free software; you can redistribute it and/or
//  modify it under the terms of the GNU Library General Public
//  License as published by the Free Software Foundation; either
//  version 2 of the License, or (at your option) any later version.
//
//  This library is distributed in the hope that it will be useful,
//  but WITHOUT ANY WARRANTY; without even the implied warranty of
//  MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the GNU
//  Library General Public License for more details.
//
//  You should have received a copy of the GNU Library General Public License
//  along with this library; see the file COPYING.LIB.  If not, write to
//  the Free Software Foundation, Inc., 51 Franklin Street, Fifth Floor,
//  Boston, MA 02110-1301, USA.
//
// Copyright (C) 2026 Apple Inc. All rights reserved.

internal import JSCSwiftBoundary

// NodesCodegen.cpp's operators: assignments, prefix and postfix, unary and binary operators, the logical, coalesce,
// conditional and comma nodes, and the condition-context dispatch. Each `RefPtr<RegisterID>` local of the C++ is a
// reference taken where it is declared and dropped by a `defer`, so registers are freed where the C++ frees them.

// MARK: Register and label holders

extension BytecodeGenerator {
    // A RefPtr<RegisterID> local: the reference is taken here, and the caller drops it with releaseOperand.
    @discardableResult
    fileprivate mutating func retainOperand(_ register: RegisterID?) -> RegisterID? {
        if let register { scratch.registers.retainUse(register) }
        return register
    }

    fileprivate mutating func releaseOperand(_ register: RegisterID?) {
        if let register { scratch.registers.releaseUse(register) }
    }

    // A RefPtr<RegisterID> assigned again: the old value is released after the new one is held.
    fileprivate mutating func reassignOperand(_ holder: inout RegisterID?, _ value: RegisterID?) {
        retainOperand(value)
        releaseOperand(holder)
        holder = value
    }
}

extension JSC.Identifier {
    fileprivate var lengthAsAdjustment: Int32 { Int32(truncatingIfNeeded: length()) }
}

// MARK: Shared helpers

extension BytecodeGenerator {
    // ThrowableExpressionData::emitThrowReferenceError
    mutating func emitThrowReferenceError(
        _ data: ThrowableExpressionData,
        _ message: StaticErrorMessage,
        _ dst: RegisterID?,
        in context: inout GeneratorContext
    ) -> RegisterID? {
        emitExpressionInfo(divot: data.divot, divotStart: data.divotStart, divotEnd: data.divotEnd, in: &context)
        emitThrowReferenceError(message, in: &context)
        if let dst {
            return dst
        }
        return newTemporary(in: &context)
    }

    fileprivate func requireRegister(_ register: RegisterID?) -> RegisterID {
        guard let register else {
            preconditionFailure("the C++ dereferences a null RegisterID here")
        }
        return register
    }

    fileprivate func identifierKind(_ node: ExprID) -> ResolveNode? {
        if case .resolve(let resolve) = arena[node].kind { return resolve }
        return nil
    }
}

// MARK: Condition-context dispatch

extension BytecodeGenerator {
    mutating func emitBytecodeInConditionContext(
        _ node: ExprID,
        trueTarget: Label,
        falseTarget: Label,
        fallThroughMode: JSC.FallThroughMode,
        in context: inout GeneratorContext
    ) {
        switch arena[node].kind {
        case .null, .boolean, .number, .string, .bigInt:
            emitConstantBytecodeInConditionContext(
                node,
                trueTarget: trueTarget,
                falseTarget: falseTarget,
                fallThroughMode: fallThroughMode,
                in: &context
            )
        case .optionalChain:
            emitOptionalChainBytecodeInConditionContext(
                node,
                trueTarget: trueTarget,
                falseTarget: falseTarget,
                fallThroughMode: fallThroughMode,
                in: &context
            )
        case .unaryOp(let unary) where unary.operation == .logicalNot:
            emitLogicalNotBytecodeInConditionContext(
                node,
                unary,
                trueTarget: trueTarget,
                falseTarget: falseTarget,
                fallThroughMode: fallThroughMode,
                in: &context
            )
        case .binaryOp(let binary):
            emitBinaryOpBytecodeInConditionContext(
                node,
                binary,
                trueTarget: trueTarget,
                falseTarget: falseTarget,
                fallThroughMode: fallThroughMode,
                in: &context
            )
        case .instanceOf(let throwable), .in(let throwable):
            emitBinaryOpBytecodeInConditionContext(
                node,
                throwable.binary,
                trueTarget: trueTarget,
                falseTarget: falseTarget,
                fallThroughMode: fallThroughMode,
                in: &context
            )
        case .logicalOp(let logical):
            emitLogicalOpBytecodeInConditionContext(
                node,
                logical,
                trueTarget: trueTarget,
                falseTarget: falseTarget,
                fallThroughMode: fallThroughMode,
                in: &context
            )
        case .coalesce(let coalesce):
            emitCoalesceBytecodeInConditionContext(
                node,
                coalesce,
                trueTarget: trueTarget,
                falseTarget: falseTarget,
                fallThroughMode: fallThroughMode,
                in: &context
            )
        case .conditional(let conditional):
            emitConditionalBytecodeInConditionContext(
                node,
                conditional,
                trueTarget: trueTarget,
                falseTarget: falseTarget,
                fallThroughMode: fallThroughMode,
                in: &context
            )
        case .comma(let comma):
            emitCommaBytecodeInConditionContext(
                node,
                comma,
                trueTarget: trueTarget,
                falseTarget: falseTarget,
                fallThroughMode: fallThroughMode,
                in: &context
            )
        default:
            emitExpressionBytecodeInConditionContext(
                node,
                trueTarget: trueTarget,
                falseTarget: falseTarget,
                fallThroughMode: fallThroughMode,
                in: &context
            )
        }
    }
}

// MARK: PostfixNode

extension BytecodeGenerator {
    fileprivate mutating func emitIncOrDec(
        _ srcDst: RegisterID,
        _ oper: Operator,
        in context: inout GeneratorContext
    )
        -> RegisterID
    {
        oper == .plusPlus ? emitInc(srcDst, in: &context) : emitDec(srcDst, in: &context)
    }

    fileprivate mutating func emitPostIncOrDec(
        _ dst: RegisterID?,
        _ srcDst: RegisterID,
        _ oper: Operator,
        in context: inout GeneratorContext
    ) -> RegisterID? {
        if dst == srcDst {
            return emitToNumeric(finalDestination(dst, in: &context), srcDst, in: &context)
        }
        let tmp = emitToNumeric(newTemporary(in: &context), srcDst, in: &context)
        scratch.registers.retainUse(tmp)
        defer { scratch.registers.releaseUse(tmp) }
        let result = tempDestination(srcDst, in: &context)
        scratch.registers.retainUse(result)
        defer { scratch.registers.releaseUse(result) }
        move(result, tmp, in: &context)
        _ = emitIncOrDec(result, oper, in: &context)
        move(srcDst, result, in: &context)
        return move(dst, tmp, in: &context)
    }

    // PostfixNode::emitResolve
    private mutating func emitPostfixResolve(
        _ node: PrefixNode,
        _ dst: RegisterID?,
        in context: inout GeneratorContext
    ) -> RegisterID? {
        if dst == ignoredResult {
            return emitPrefixResolve(node, dst, in: &context)
        }

        guard let resolve = identifierKind(node.expr) else {
            preconditionFailure("not a resolve node")
        }
        let ident = identifier(resolve.identifier, in: &context)
        let data = node.exceptionData

        let variable = variable(ident, in: &context)
        let newDivot = data.divotStart.advanced(by: ident.lengthAsAdjustment)
        if let local = variable.local {
            emitExpressionInfo(divot: newDivot, divotStart: data.divotStart, divotEnd: newDivot, in: &context)
            emitTDZCheckIfNecessary(variable, local, nil, in: &context)
            var localReg: RegisterID? = retainOperand(local)
            defer { releaseOperand(localReg) }
            if variable.isReadOnly {
                _ = emitReadOnlyExceptionIfNeeded(variable, in: &context)
                reassignOperand(&localReg, move(tempDestination(dst, in: &context), local, in: &context))
            }
            let localRegister = requireRegister(localReg)
            let oldValue = retainOperand(
                emitPostIncOrDec(finalDestination(dst, in: &context), localRegister, node.operator, in: &context)
            )
            defer { releaseOperand(oldValue) }
            emitProfileType(
                localRegister,
                variable,
                startDivot: data.divotStart,
                endDivot: data.divotEnd,
                in: &context
            )
            return oldValue
        }

        emitExpressionInfo(divot: newDivot, divotStart: data.divotStart, divotEnd: newDivot, in: &context)
        let scope = retainOperand(emitResolveScope(nil, variable, in: &context))
        defer { releaseOperand(scope) }
        let value = emitGetFromScope(newTemporary(in: &context), scope: scope, variable, JSC.ThrowIfNotFound, in: &context)
        scratch.registers.retainUse(value)
        defer { scratch.registers.releaseUse(value) }
        emitTDZCheckIfNecessary(variable, value, nil, in: &context)
        if variable.isReadOnly {
            let threwException = emitReadOnlyExceptionIfNeeded(variable, in: &context)
            if threwException {
                return value
            }
        }
        let oldValue = retainOperand(
            emitPostIncOrDec(finalDestination(dst, in: &context), value, node.operator, in: &context)
        )
        defer { releaseOperand(oldValue) }
        if !variable.isReadOnly {
            emitPutToScope(
                scope,
                variable,
                value: value,
                ecmaMode.isStrict() ? JSC.ThrowIfNotFound : JSC.DoNotThrowIfNotFound,
                .NotInitialization,
                in: &context
            )
            emitProfileType(value, variable, startDivot: data.divotStart, endDivot: data.divotEnd, in: &context)
        }

        return oldValue
    }

    // PostfixNode::emitBracket
    private mutating func emitPostfixBracket(
        _ node: PrefixNode,
        _ dst: RegisterID?,
        in context: inout GeneratorContext
    ) -> RegisterID? {
        if dst == ignoredResult {
            return emitPrefixBracket(node, dst, in: &context)
        }

        guard case .bracketAccessor(let bracketAccessor) = arena[node.expr].kind else {
            preconditionFailure("not a bracket accessor")
        }
        let baseNode = bracketAccessor.base
        let subscriptNode = bracketAccessor.subscript
        let data = node.exceptionData

        let base = requireRegister(
            emitNodeForLeftHandSide(
                baseNode,
                rightHasAssignments: bracketAccessor.subscriptHasAssignments,
                rightIsPure: isPure(subscriptNode, in: &context),
                in: &context
            )
        )
        defer { scratch.registers.releaseUse(base) }
        var property = retainOperand(emitNodeForProperty(subscriptNode, in: &context))
        defer { releaseOperand(property) }
        if !arena[subscriptNode].isNumber && !arena[subscriptNode].isString {
            // Never double-evaluate the subscript expression;
            // don't even evaluate it once if the base isn't subscriptable.
            emitRequireObjectCoercible(base, error: .propertyOfUndefinedOrNull, in: &context)
            reassignOperand(
                &property,
                emitToPropertyKeyOrNumber(newTemporary(in: &context), requireRegister(property), in: &context)
            )
        }
        let propertyRegister = requireRegister(property)

        emitExpressionInfo(
            divot: bracketAccessor.exceptionData.divot,
            divotStart: bracketAccessor.exceptionData.divotStart,
            divotEnd: bracketAccessor.exceptionData.divotEnd,
            in: &context
        )
        var value: RegisterID? = nil
        var thisValue: RegisterID? = nil
        defer {
            releaseOperand(value)
            releaseOperand(thisValue)
        }
        let baseIsSuper = arena[baseNode].isSuperNode
        if baseIsSuper {
            reassignOperand(&thisValue, ensureThis(in: &context))
            reassignOperand(
                &value,
                emitGetByVal(
                    newTemporary(in: &context),
                    base: base,
                    thisValue: requireRegister(thisValue),
                    property: propertyRegister,
                    in: &context
                )
            )
        } else {
            reassignOperand(
                &value,
                emitGetByVal(newTemporary(in: &context), base: base, property: propertyRegister, in: &context)
            )
        }
        let valueRegister = requireRegister(value)
        let oldValue = emitPostIncOrDec(tempDestination(dst, in: &context), valueRegister, node.operator, in: &context)
        emitExpressionInfo(divot: data.divot, divotStart: data.divotStart, divotEnd: data.divotEnd, in: &context)
        if baseIsSuper {
            _ = emitPutByVal(
                base,
                thisValue: requireRegister(thisValue),
                property: propertyRegister,
                value: valueRegister,
                in: &context
            )
        } else {
            _ = emitPutByVal(base, property: propertyRegister, value: valueRegister, in: &context)
        }
        emitProfileType(valueRegister, startDivot: data.divotStart, endDivot: data.divotEnd, in: &context)
        return move(dst, requireRegister(oldValue), in: &context)
    }

    // The private getter and setter call of PostfixNode::emitDot and PrefixNode::emitDot.
    // dst nil: a new temporary taken at the call, after the accessor's own registers, where the C++ evaluates its
    // `generator.newTemporary()` argument of emitCall.
    private mutating func emitPrivateAccessorCall(
        _ accessorName: JSC.JSGenCommonIdentifier,
        _ dst: RegisterID?,
        scope: RegisterID,
        _ variable: Variable,
        base: RegisterID,
        argument: RegisterID?,
        position: JSC.JSTextPosition,
        in context: inout GeneratorContext
    ) -> RegisterID? {
        let getterSetterObj = emitGetFromScope(
            newTemporary(in: &context),
            scope: scope,
            variable,
            JSC.ThrowIfNotFound,
            in: &context
        )
        scratch.registers.retainUse(getterSetterObj)
        defer { scratch.registers.releaseUse(getterSetterObj) }
        let accessorFunction = emitDirectGetById(
            newTemporary(in: &context),
            base: getterSetterObj,
            property: context.commonIdentifier(accessorName),
            in: &context
        )
        scratch.registers.retainUse(accessorFunction)
        defer { scratch.registers.releaseUse(accessorFunction) }
        var args = CallArguments(&self, nil, additionalArguments: argument == nil ? 0 : 1, in: &context)
        move(args.thisRegister, base, in: &context)
        guard let argument else {
            let callDst = dst ?? newTemporary(in: &context)
            let result = emitCall(
                callDst,
                accessorFunction,
                .noExpectedFunction,
                &args,
                divot: position,
                divotStart: position,
                divotEnd: position,
                .yes,
                in: &context
            )
            args.release(in: &self)
            return result
        }
        move(args.argumentRegister(0), argument, in: &context)
        let callDst = dst ?? newTemporary(in: &context)
        emitCallIgnoreResult(
            callDst,
            accessorFunction,
            .noExpectedFunction,
            &args,
            divot: position,
            divotStart: position,
            divotEnd: position,
            .yes,
            in: &context
        )
        args.release(in: &self)
        return nil
    }

    // PostfixNode::emitDot
    private mutating func emitPostfixDot(
        _ node: PrefixNode,
        _ dst: RegisterID?,
        position: JSC.JSTextPosition,
        in context: inout GeneratorContext
    ) -> RegisterID? {
        if dst == ignoredResult {
            return emitPrefixDot(node, dst, position: position, in: &context)
        }

        guard case .dotAccessor(let dotAccessor) = arena[node.expr].kind else {
            preconditionFailure("not a dot accessor")
        }
        let baseNode = dotAccessor.base
        let baseIsSuper = arena[baseNode].isSuperNode
        let ident = identifier(dotAccessor.identifier, in: &context)
        let data = node.exceptionData

        let base = requireRegister(retainOperand(emitNode(baseNode, in: &context)))
        defer { scratch.registers.releaseUse(base) }

        emitExpressionInfo(
            divot: dotAccessor.exceptionData.divot,
            divotStart: dotAccessor.exceptionData.divotStart,
            divotEnd: dotAccessor.exceptionData.divotEnd,
            in: &context
        )

        if dotAccessor.isPrivateMember {
            assert(!baseIsSuper)
            let privateTraits = getPrivateTraits(ident, in: &context)

            if privateTraits.isField() {
                let variable = variable(ident, in: &context)
                let privateName = emitLoadPrivateName(variable, in: &context)
                scratch.registers.retainUse(privateName)
                defer { scratch.registers.releaseUse(privateName) }

                let value = emitGetPrivateName(newTemporary(in: &context), base: base, property: privateName, in: &context)
                scratch.registers.retainUse(value)
                defer { scratch.registers.releaseUse(value) }
                let oldValue = requireRegister(
                    retainOperand(emitPostIncOrDec(tempDestination(dst, in: &context), value, node.operator, in: &context))
                )
                defer { scratch.registers.releaseUse(oldValue) }
                emitExpressionInfo(divot: data.divot, divotStart: data.divotStart, divotEnd: data.divotEnd, in: &context)
                _ = emitPrivateFieldPut(base, property: privateName, value: value, in: &context)
                emitProfileType(value, startDivot: data.divotStart, endDivot: data.divotEnd, in: &context)
                return move(dst, oldValue, in: &context)
            }

            if privateTraits.isMethod() {
                let variable = variable(ident, in: &context)
                let scope = requireRegister(retainOperand(emitResolveScope(nil, variable, in: &context)))
                defer { scratch.registers.releaseUse(scope) }
                // Private names are always captured.
                let privateBrandSymbol = emitGetPrivateBrand(
                    newTemporary(in: &context),
                    scope: scope,
                    isStatic: privateTraits.isStatic(),
                    in: &context
                )
                scratch.registers.retainUse(privateBrandSymbol)
                defer { scratch.registers.releaseUse(privateBrandSymbol) }
                emitCheckPrivateBrand(base, brand: privateBrandSymbol, isStatic: privateTraits.isStatic(), in: &context)

                emitExpressionInfo(divot: data.divot, divotStart: data.divotStart, divotEnd: data.divotEnd, in: &context)
                emitThrowTypeError(.undefinedPrivateSetter, in: &context)
                return tempDestination(dst, in: &context)
            }

            let variable = variable(ident, in: &context)
            let scope = requireRegister(retainOperand(emitResolveScope(nil, variable, in: &context)))
            defer { scratch.registers.releaseUse(scope) }
            // Private names are always captured.
            let privateBrandSymbol = emitGetPrivateBrand(
                newTemporary(in: &context),
                scope: scope,
                isStatic: privateTraits.isStatic(),
                in: &context
            )
            scratch.registers.retainUse(privateBrandSymbol)
            defer { scratch.registers.releaseUse(privateBrandSymbol) }
            emitCheckPrivateBrand(base, brand: privateBrandSymbol, isStatic: privateTraits.isStatic(), in: &context)

            var value: RegisterID? = nil
            defer { releaseOperand(value) }
            guard privateTraits.isGetter() else {
                emitThrowTypeError(.undefinedPrivateGetter, in: &context)
                return tempDestination(dst, in: &context)
            }
            reassignOperand(
                &value,
                emitPrivateAccessorCall(
                    .GetPrivateName,
                    nil,
                    scope: scope,
                    variable,
                    base: base,
                    argument: nil,
                    position: position,
                    in: &context
                )
            )
            let valueRegister = requireRegister(value)

            let oldValue = requireRegister(
                retainOperand(
                    emitPostIncOrDec(tempDestination(dst, in: &context), valueRegister, node.operator, in: &context)
                )
            )
            defer { scratch.registers.releaseUse(oldValue) }
            emitExpressionInfo(divot: data.divot, divotStart: data.divotStart, divotEnd: data.divotEnd, in: &context)

            if privateTraits.isSetter() {
                _ = emitPrivateAccessorCall(
                    .SetPrivateName,
                    nil,
                    scope: scope,
                    variable,
                    base: base,
                    argument: valueRegister,
                    position: position,
                    in: &context
                )
                emitProfileType(valueRegister, startDivot: data.divotStart, endDivot: data.divotEnd, in: &context)
                return move(dst, oldValue, in: &context)
            }

            emitThrowTypeError(.undefinedPrivateGetter, in: &context)
            return move(dst, oldValue, in: &context)
        }

        var value: RegisterID? = nil
        var thisValue: RegisterID? = nil
        defer {
            releaseOperand(value)
            releaseOperand(thisValue)
        }
        if baseIsSuper {
            reassignOperand(&thisValue, ensureThis(in: &context))
            reassignOperand(
                &value,
                emitGetById(
                    newTemporary(in: &context),
                    base: base,
                    thisValue: requireRegister(thisValue),
                    property: ident,
                    in: &context
                )
            )
        } else {
            reassignOperand(&value, emitGetById(newTemporary(in: &context), base: base, property: ident, in: &context))
        }
        let valueRegister = requireRegister(value)
        let oldValue = emitPostIncOrDec(tempDestination(dst, in: &context), valueRegister, node.operator, in: &context)
        emitExpressionInfo(divot: data.divot, divotStart: data.divotStart, divotEnd: data.divotEnd, in: &context)
        if baseIsSuper {
            _ = emitPutById(
                base,
                thisValue: requireRegister(thisValue),
                property: ident,
                value: valueRegister,
                in: &context
            )
        } else {
            _ = emitPutById(base, property: ident, value: valueRegister, in: &context)
        }
        emitProfileType(valueRegister, startDivot: data.divotStart, endDivot: data.divotEnd, in: &context)
        return move(dst, requireRegister(oldValue), in: &context)
    }

    // PostfixNode::emitBytecode
    mutating func emitPostfixBytecode(
        _ node: ExprID,
        _ dst: RegisterID?,
        in context: inout GeneratorContext
    )
        -> RegisterID?
    {
        guard case .postfix(let postfix) = arena[node].kind else {
            preconditionFailure("not a postfix node")
        }
        let operand = arena[postfix.expr]
        if operand.isResolveNode {
            return emitPostfixResolve(postfix, dst, in: &context)
        }

        if operand.isBracketAccessorNode {
            return emitPostfixBracket(postfix, dst, in: &context)
        }

        if operand.isDotAccessorNode {
            return emitPostfixDot(postfix, dst, position: arena[node].position, in: &context)
        }

        assert(operand.isFunctionCall)
        emitNode(postfix.expr, in: &context)
        return emitThrowReferenceError(
            postfix.exceptionData.base,
            postfix.operator == .plusPlus
                ? .postfixIncrementNotReference
                : .postfixDecrementNotReference,
            dst,
            in: &context
        )
    }
}

// MARK: Delete, void and typeof

extension BytecodeGenerator {
    // DeleteResolveNode::emitBytecode
    mutating func emitDeleteResolveBytecode(
        _ node: ExprID,
        _ dst: RegisterID?,
        in context: inout GeneratorContext
    )
        -> RegisterID?
    {
        guard case .deleteResolve(let delete) = arena[node].kind else {
            preconditionFailure("not a delete resolve node")
        }
        let ident = identifier(delete.identifier, in: &context)
        let variable = variable(ident, in: &context)
        if variable.local != nil {
            return emitLoad(finalDestination(dst, in: &context), false, in: &context)
        }

        let data = delete.exceptionData
        emitExpressionInfo(divot: data.divot, divotStart: data.divotStart, divotEnd: data.divotEnd, in: &context)
        let base = requireRegister(retainOperand(emitResolveScope(dst, variable, in: &context)))
        defer { scratch.registers.releaseUse(base) }
        return emitDeleteById(finalDestination(dst, base, in: &context), base: base, property: ident, in: &context)
    }

    // DeleteBracketNode::emitBytecode
    mutating func emitDeleteBracketBytecode(
        _ node: ExprID,
        _ dst: RegisterID?,
        in context: inout GeneratorContext
    )
        -> RegisterID?
    {
        guard case .deleteBracket(let delete) = arena[node].kind else {
            preconditionFailure("not a delete bracket node")
        }
        let finalDest = finalDestination(dst, in: &context)
        scratch.registers.retainUse(finalDest)
        defer { scratch.registers.releaseUse(finalDest) }
        let r0 = requireRegister(retainOperand(emitNode(delete.base, in: &context)))
        defer { scratch.registers.releaseUse(r0) }

        if arena[delete.base].isOptionalChainBase {
            emitOptionalCheck(r0, in: &context)
        }

        let r1 = requireRegister(retainOperand(emitNode(delete.subscript, in: &context)))
        defer { scratch.registers.releaseUse(r1) }
        let data = delete.exceptionData
        emitExpressionInfo(divot: data.divot, divotStart: data.divotStart, divotEnd: data.divotEnd, in: &context)
        if arena[delete.base].isSuperNode {
            return emitThrowReferenceError(data, .deleteSuperProperty, dst, in: &context)
        }
        return emitDeleteByVal(finalDest, base: r0, property: r1, in: &context)
    }

    // DeleteDotNode::emitBytecode
    mutating func emitDeleteDotBytecode(
        _ node: ExprID,
        _ dst: RegisterID?,
        in context: inout GeneratorContext
    )
        -> RegisterID?
    {
        guard case .deleteDot(let delete) = arena[node].kind else {
            preconditionFailure("not a delete dot node")
        }
        let finalDest = finalDestination(dst, in: &context)
        scratch.registers.retainUse(finalDest)
        defer { scratch.registers.releaseUse(finalDest) }
        let r0 = requireRegister(retainOperand(emitNode(delete.base, in: &context)))
        defer { scratch.registers.releaseUse(r0) }

        if arena[delete.base].isOptionalChainBase {
            emitOptionalCheck(r0, in: &context)
        }

        let data = delete.exceptionData
        emitExpressionInfo(divot: data.divot, divotStart: data.divotStart, divotEnd: data.divotEnd, in: &context)
        if arena[delete.base].isSuperNode {
            return emitThrowReferenceError(data, .deleteSuperProperty, dst, in: &context)
        }
        return emitDeleteById(
            finalDest,
            base: r0,
            property: identifier(delete.identifier, in: &context),
            in: &context
        )
    }

    // DeleteValueNode::emitBytecode
    mutating func emitDeleteValueBytecode(
        _ node: ExprID,
        _ dst: RegisterID?,
        in context: inout GeneratorContext
    )
        -> RegisterID?
    {
        guard case .deleteValue(let expr) = arena[node].kind else {
            preconditionFailure("not a delete value node")
        }
        emitNodeInIgnoreResultPosition(expr, in: &context)

        // delete on a non-location expression ignores the value and returns true
        return emitLoad(finalDestination(dst, in: &context), true, in: &context)
    }

    // VoidNode::emitBytecode
    mutating func emitVoidBytecode(
        _ node: ExprID,
        _ dst: RegisterID?,
        in context: inout GeneratorContext
    )
        -> RegisterID?
    {
        guard case .void(let expr) = arena[node].kind else {
            preconditionFailure("not a void node")
        }
        if dst == ignoredResult {
            emitNodeInIgnoreResultPosition(expr, in: &context)
            return nil
        }
        emitNodeInIgnoreResultPosition(expr, in: &context)
        return emitLoad(dst, GeneratorContext.encodedUndefined(), in: &context)
    }

    // TypeOfResolveNode::emitBytecode
    mutating func emitTypeOfResolveBytecode(
        _ node: ExprID,
        _ dst: RegisterID?,
        in context: inout GeneratorContext
    )
        -> RegisterID?
    {
        guard case .typeOfResolve(let typeOf) = arena[node].kind else {
            preconditionFailure("not a typeof resolve node")
        }
        let ident = identifier(typeOf.identifier, in: &context)
        let data = typeOf.exceptionData
        let variable = variable(ident, in: &context)
        let newDivot = data.divotEnd.advanced(by: 0 &- ident.lengthAsAdjustment)
        if let local = variable.local {
            emitExpressionInfo(divot: newDivot, divotStart: newDivot, divotEnd: data.divotEnd, in: &context)
            emitTDZCheckIfNecessary(variable, local, nil, in: &context)
            if dst == ignoredResult {
                return nil
            }
            return emitTypeOf(finalDestination(dst, in: &context), local, in: &context)
        }

        let scope = retainOperand(emitResolveScope(dst, variable, in: &context))
        defer { releaseOperand(scope) }
        let value = emitGetFromScope(
            newTemporary(in: &context),
            scope: scope,
            variable,
            JSC.DoNotThrowIfNotFound,
            in: &context
        )
        scratch.registers.retainUse(value)
        defer { scratch.registers.releaseUse(value) }
        emitExpressionInfo(divot: newDivot, divotStart: newDivot, divotEnd: data.divotEnd, in: &context)
        emitTDZCheckIfNecessary(variable, value, nil, in: &context)
        if dst == ignoredResult {
            return nil
        }
        return emitTypeOf(finalDestination(dst, scope, in: &context), value, in: &context)
    }

    // TypeOfValueNode::emitBytecode
    mutating func emitTypeOfValueBytecode(
        _ node: ExprID,
        _ dst: RegisterID?,
        in context: inout GeneratorContext
    )
        -> RegisterID?
    {
        guard case .typeOfValue(let expr) = arena[node].kind else {
            preconditionFailure("not a typeof value node")
        }
        if dst == ignoredResult {
            emitNodeInIgnoreResultPosition(expr, in: &context)
            return nil
        }
        let src = requireRegister(retainOperand(emitNode(expr, in: &context)))
        defer { scratch.registers.releaseUse(src) }
        return emitTypeOf(finalDestination(dst, in: &context), src, in: &context)
    }
}

// MARK: PrefixNode

extension BytecodeGenerator {
    // PrefixNode::emitResolve
    private mutating func emitPrefixResolve(
        _ node: PrefixNode,
        _ dst: RegisterID?,
        in context: inout GeneratorContext
    )
        -> RegisterID?
    {
        guard let resolve = identifierKind(node.expr) else {
            preconditionFailure("not a resolve node")
        }
        let ident = identifier(resolve.identifier, in: &context)
        let data = node.exceptionData

        let variable = variable(ident, in: &context)
        if let local = variable.local {
            emitTDZCheckIfNecessary(variable, local, nil, in: &context)
            var localReg: RegisterID? = retainOperand(local)
            defer { releaseOperand(localReg) }
            if variable.isReadOnly {
                _ = emitReadOnlyExceptionIfNeeded(variable, in: &context)
                reassignOperand(&localReg, move(tempDestination(dst, in: &context), requireRegister(localReg), in: &context))
            } else if shouldEmitTypeProfilerHooks {
                let tempDst = tempDestination(dst, in: &context)
                scratch.registers.retainUse(tempDst)
                defer { scratch.registers.releaseUse(tempDst) }
                let localRegister = requireRegister(localReg)
                move(tempDst, localRegister, in: &context)
                _ = emitIncOrDec(tempDst, node.operator, in: &context)
                move(localRegister, tempDst, in: &context)
                emitProfileType(localRegister, variable, startDivot: data.divotStart, endDivot: data.divotEnd, in: &context)
                return move(dst, tempDst, in: &context)
            }
            let localRegister = requireRegister(localReg)
            _ = emitIncOrDec(localRegister, node.operator, in: &context)
            return move(dst, localRegister, in: &context)
        }

        emitExpressionInfo(divot: data.divot, divotStart: data.divotStart, divotEnd: data.divotEnd, in: &context)
        let scope = retainOperand(emitResolveScope(dst, variable, in: &context))
        defer { releaseOperand(scope) }
        let value = emitGetFromScope(newTemporary(in: &context), scope: scope, variable, JSC.ThrowIfNotFound, in: &context)
        scratch.registers.retainUse(value)
        defer { scratch.registers.releaseUse(value) }
        emitTDZCheckIfNecessary(variable, value, nil, in: &context)
        if variable.isReadOnly {
            let threwException = emitReadOnlyExceptionIfNeeded(variable, in: &context)
            if threwException {
                return value
            }
        }

        _ = emitIncOrDec(value, node.operator, in: &context)
        if !variable.isReadOnly {
            emitPutToScope(
                scope,
                variable,
                value: value,
                ecmaMode.isStrict() ? JSC.ThrowIfNotFound : JSC.DoNotThrowIfNotFound,
                .NotInitialization,
                in: &context
            )
            emitProfileType(value, variable, startDivot: data.divotStart, endDivot: data.divotEnd, in: &context)
        }
        return move(dst, value, in: &context)
    }

    // PrefixNode::emitBracket
    private mutating func emitPrefixBracket(
        _ node: PrefixNode,
        _ dst: RegisterID?,
        in context: inout GeneratorContext
    )
        -> RegisterID?
    {
        guard case .bracketAccessor(let bracketAccessor) = arena[node.expr].kind else {
            preconditionFailure("not a bracket accessor")
        }
        let baseNode = bracketAccessor.base
        let subscriptNode = bracketAccessor.subscript
        let data = node.exceptionData

        let base = requireRegister(
            emitNodeForLeftHandSide(
                baseNode,
                rightHasAssignments: bracketAccessor.subscriptHasAssignments,
                rightIsPure: isPure(subscriptNode, in: &context),
                in: &context
            )
        )
        defer { scratch.registers.releaseUse(base) }
        var property = retainOperand(emitNodeForProperty(subscriptNode, in: &context))
        defer { releaseOperand(property) }
        if !arena[subscriptNode].isNumber && !arena[subscriptNode].isString {
            // Never double-evaluate the subscript expression;
            // don't even evaluate it once if the base isn't subscriptable.
            emitRequireObjectCoercible(base, error: .propertyOfUndefinedOrNull, in: &context)
            reassignOperand(
                &property,
                emitToPropertyKeyOrNumber(newTemporary(in: &context), requireRegister(property), in: &context)
            )
        }
        let propertyRegister = requireRegister(property)
        let propDst = tempDestination(dst, in: &context)
        scratch.registers.retainUse(propDst)
        defer { scratch.registers.releaseUse(propDst) }

        emitExpressionInfo(
            divot: bracketAccessor.exceptionData.divot,
            divotStart: bracketAccessor.exceptionData.divotStart,
            divotEnd: bracketAccessor.exceptionData.divotEnd,
            in: &context
        )
        let value: RegisterID
        var thisValue: RegisterID? = nil
        defer { releaseOperand(thisValue) }
        let baseIsSuper = arena[baseNode].isSuperNode
        if baseIsSuper {
            reassignOperand(&thisValue, ensureThis(in: &context))
            value = emitGetByVal(
                propDst,
                base: base,
                thisValue: requireRegister(thisValue),
                property: propertyRegister,
                in: &context
            )
        } else {
            value = emitGetByVal(propDst, base: base, property: propertyRegister, in: &context)
        }
        _ = emitIncOrDec(value, node.operator, in: &context)
        emitExpressionInfo(divot: data.divot, divotStart: data.divotStart, divotEnd: data.divotEnd, in: &context)
        if baseIsSuper {
            _ = emitPutByVal(
                base,
                thisValue: requireRegister(thisValue),
                property: propertyRegister,
                value: value,
                in: &context
            )
        } else {
            _ = emitPutByVal(base, property: propertyRegister, value: value, in: &context)
        }
        emitProfileType(value, startDivot: data.divotStart, endDivot: data.divotEnd, in: &context)
        return move(dst, propDst, in: &context)
    }

    // PrefixNode::emitDot
    private mutating func emitPrefixDot(
        _ node: PrefixNode,
        _ dst: RegisterID?,
        position: JSC.JSTextPosition,
        in context: inout GeneratorContext
    ) -> RegisterID? {
        guard case .dotAccessor(let dotAccessor) = arena[node.expr].kind else {
            preconditionFailure("not a dot accessor")
        }
        let baseNode = dotAccessor.base
        let ident = identifier(dotAccessor.identifier, in: &context)
        let data = node.exceptionData

        let base = requireRegister(retainOperand(emitNode(baseNode, in: &context)))
        defer { scratch.registers.releaseUse(base) }
        let propDst = tempDestination(dst, in: &context)
        scratch.registers.retainUse(propDst)
        defer { scratch.registers.releaseUse(propDst) }

        emitExpressionInfo(
            divot: dotAccessor.exceptionData.divot,
            divotStart: dotAccessor.exceptionData.divotStart,
            divotEnd: dotAccessor.exceptionData.divotEnd,
            in: &context
        )
        let value: RegisterID
        if dotAccessor.isPrivateMember {
            let privateTraits = getPrivateTraits(ident, in: &context)
            if privateTraits.isField() {
                assert(!arena[baseNode].isSuperNode)
                let variable = variable(ident, in: &context)
                let privateName = emitLoadPrivateName(variable, in: &context)
                scratch.registers.retainUse(privateName)
                defer { scratch.registers.releaseUse(privateName) }

                let fieldValue = emitGetPrivateName(propDst, base: base, property: privateName, in: &context)
                _ = emitIncOrDec(fieldValue, node.operator, in: &context)
                emitExpressionInfo(divot: data.divot, divotStart: data.divotStart, divotEnd: data.divotEnd, in: &context)
                _ = emitPrivateFieldPut(base, property: privateName, value: fieldValue, in: &context)
                emitProfileType(fieldValue, startDivot: data.divotStart, endDivot: data.divotEnd, in: &context)
                return move(dst, propDst, in: &context)
            }

            if privateTraits.isMethod() {
                let variable = variable(ident, in: &context)
                let scope = requireRegister(retainOperand(emitResolveScope(nil, variable, in: &context)))
                defer { scratch.registers.releaseUse(scope) }
                // Private names are always captured.
                let privateBrandSymbol = emitGetPrivateBrand(
                    newTemporary(in: &context),
                    scope: scope,
                    isStatic: privateTraits.isStatic(),
                    in: &context
                )
                scratch.registers.retainUse(privateBrandSymbol)
                defer { scratch.registers.releaseUse(privateBrandSymbol) }
                emitCheckPrivateBrand(base, brand: privateBrandSymbol, isStatic: privateTraits.isStatic(), in: &context)

                emitExpressionInfo(divot: data.divot, divotStart: data.divotStart, divotEnd: data.divotEnd, in: &context)
                emitThrowTypeError(.undefinedPrivateSetter, in: &context)
                return move(dst, propDst, in: &context)
            }

            let variable = variable(ident, in: &context)
            let scope = requireRegister(retainOperand(emitResolveScope(nil, variable, in: &context)))
            defer { scratch.registers.releaseUse(scope) }
            // Private names are always captured.
            let privateBrandSymbol = emitGetPrivateBrand(
                newTemporary(in: &context),
                scope: scope,
                isStatic: privateTraits.isStatic(),
                in: &context
            )
            scratch.registers.retainUse(privateBrandSymbol)
            defer { scratch.registers.releaseUse(privateBrandSymbol) }
            emitCheckPrivateBrand(base, brand: privateBrandSymbol, isStatic: privateTraits.isStatic(), in: &context)

            guard privateTraits.isGetter() else {
                emitThrowTypeError(.undefinedPrivateGetter, in: &context)
                return move(dst, propDst, in: &context)
            }
            let accessorValue = requireRegister(
                emitPrivateAccessorCall(
                    .GetPrivateName,
                    propDst,
                    scope: scope,
                    variable,
                    base: base,
                    argument: nil,
                    position: position,
                    in: &context
                )
            )

            _ = emitIncOrDec(accessorValue, node.operator, in: &context)
            emitExpressionInfo(divot: data.divot, divotStart: data.divotStart, divotEnd: data.divotEnd, in: &context)

            if privateTraits.isSetter() {
                _ = emitPrivateAccessorCall(
                    .SetPrivateName,
                    nil,
                    scope: scope,
                    variable,
                    base: base,
                    argument: accessorValue,
                    position: position,
                    in: &context
                )
                emitProfileType(accessorValue, startDivot: data.divotStart, endDivot: data.divotEnd, in: &context)
                return move(dst, propDst, in: &context)
            }

            emitThrowTypeError(.undefinedPrivateGetter, in: &context)
            return move(dst, propDst, in: &context)
        }

        var thisValue: RegisterID? = nil
        defer { releaseOperand(thisValue) }
        let baseIsSuper = arena[baseNode].isSuperNode
        if baseIsSuper {
            reassignOperand(&thisValue, ensureThis(in: &context))
            value = emitGetById(propDst, base: base, thisValue: requireRegister(thisValue), property: ident, in: &context)
        } else {
            value = emitGetById(propDst, base: base, property: ident, in: &context)
        }
        _ = emitIncOrDec(value, node.operator, in: &context)
        emitExpressionInfo(divot: data.divot, divotStart: data.divotStart, divotEnd: data.divotEnd, in: &context)
        if baseIsSuper {
            _ = emitPutById(base, thisValue: requireRegister(thisValue), property: ident, value: value, in: &context)
        } else {
            _ = emitPutById(base, property: ident, value: value, in: &context)
        }
        emitProfileType(value, startDivot: data.divotStart, endDivot: data.divotEnd, in: &context)
        return move(dst, propDst, in: &context)
    }

    // PrefixNode::emitBytecode
    mutating func emitPrefixBytecode(
        _ node: ExprID,
        _ dst: RegisterID?,
        in context: inout GeneratorContext
    )
        -> RegisterID?
    {
        guard case .prefix(let prefix) = arena[node].kind else {
            preconditionFailure("not a prefix node")
        }
        let operand = arena[prefix.expr]
        if operand.isResolveNode {
            return emitPrefixResolve(prefix, dst, in: &context)
        }

        if operand.isBracketAccessorNode {
            return emitPrefixBracket(prefix, dst, in: &context)
        }

        if operand.isDotAccessorNode {
            return emitPrefixDot(prefix, dst, position: arena[node].position, in: &context)
        }

        assert(operand.isFunctionCall)
        emitNode(prefix.expr, in: &context)
        return emitThrowReferenceError(
            prefix.exceptionData.base,
            prefix.operator == .plusPlus
                ? .prefixIncrementNotReference
                : .prefixDecrementNotReference,
            dst,
            in: &context
        )
    }
}

// MARK: Unary operators

extension BytecodeGenerator {
    // UnaryOpNode::emitBytecode, and UnaryPlusNode::emitBytecode for the plus operation.
    mutating func emitUnaryOpBytecode(
        _ node: ExprID,
        _ dst: RegisterID?,
        in context: inout GeneratorContext
    )
        -> RegisterID?
    {
        guard case .unaryOp(let unary) = arena[node].kind else {
            preconditionFailure("not a unary op node")
        }
        let position = arena[node].position
        if unary.operation == .plus {
            assert(unary.opcodeID == .toNumber)
            let src = requireRegister(retainOperand(emitNode(unary.expr, in: &context)))
            defer { scratch.registers.releaseUse(src) }
            emitExpressionInfo(divot: position, divotStart: position, divotEnd: position, in: &context)
            return emitToNumber(finalDestination(dst, in: &context), src, in: &context)
        }

        if dst == ignoredResult {
            // op_not is not user-observable. We can skip it completely if the result is not used.
            // This is used in the wild, for example,
            // ```
            //     !(function (a) {
            //          ...
            //     })(a);
            // ```
            if unary.opcodeID == .not {
                emitNodeInIgnoreResultPosition(unary.expr, in: &context)
                return nil
            }
        }
        let src = requireRegister(retainOperand(emitNode(unary.expr, in: &context)))
        defer { scratch.registers.releaseUse(src) }
        emitExpressionInfo(divot: position, divotStart: position, divotEnd: position, in: &context)
        return emitUnaryOp(
            unary.opcodeID,
            dst: finalDestination(dst, in: &context),
            src,
            arena[unary.expr].resultDescriptor,
            in: &context
        )
    }

    // LogicalNotNode::emitBytecodeInConditionContext
    private mutating func emitLogicalNotBytecodeInConditionContext(
        _ node: ExprID,
        _ unary: UnaryOpNode,
        trueTarget: Label,
        falseTarget: Label,
        fallThroughMode: JSC.FallThroughMode,
        in context: inout GeneratorContext
    ) {
        if arena[node].needsDebugHook {
            emitDebugHook(node, in: &context)
        }

        // Reverse the true and false targets.
        emitNodeInConditionContext(
            unary.expr,
            trueTarget: falseTarget,
            falseTarget: trueTarget,
            fallThroughMode: JSC.invert(fallThroughMode),
            in: &context
        )
    }
}

// MARK: Binary operators

// The TriState BinaryOpNode::tryFoldToBranch computes.
enum FoldedBranch {
    case indeterminate
    case `true`
    case `false`
}

extension BytecodeGenerator {
    private func isStringAdd(_ node: ExprID) -> BinaryOpNode? {
        guard case .binaryOp(let binary) = arena[node].kind, binary.operation == .add,
            arena[node].resultDescriptor.definitelyIsString()
        else {
            return nil
        }
        return binary
    }

    // BinaryOpNode::emitStrcat:
    //
    // This node generates an op_strcat operation.  This opcode can handle concatenation of three or
    // more values, where we can determine a set of separate op_add operations would be operating on
    // string values.
    //
    // This function expects to be operating on a graph of AST nodes looking something like this:
    //
    //     (a)...     (b)
    //          \   /
    //           (+)     (c)
    //              \   /
    //      [d]     ((+))
    //         \    /
    //          [+=]
    //
    // The assignment operation is optional, if it exists the register holding the value on the
    // lefthand side of the assignment should be passing as the optional 'lhs' argument.
    //
    // The method should be called on the node at the root of the tree of regular binary add
    // operations (marked in the diagram with a double set of parentheses).  This node must
    // be performing a string concatenation (determined by statically detecting that at least
    // one child must be a string).
    //
    // Since the minimum number of values being concatenated together is expected to be 3, if
    // a lhs to a concatenating assignment is not provided then the  root add should have at
    // least one left child that is also an add that can be determined to be operating on strings.
    fileprivate mutating func emitStrcat(
        _ add: BinaryOpNode,
        _ dst: RegisterID?,
        lhs: RegisterID? = nil,
        emitExpressionInfoForMe: ThrowableExpressionData? = nil,
        in context: inout GeneratorContext
    ) -> RegisterID {
        // Create a list of expressions for all the adds in the tree of nodes we can convert into
        // a string concatenation.  The rightmost node (c) is added first.  The rightmost node is
        // added first, and the leftmost child is never added, so the vector produced for the
        // example above will be [ c, b ].
        var reverseExpressionList: [ExprID] = []
        reverseExpressionList.reserveCapacity(16)
        reverseExpressionList.append(add.rhs)

        // Examine the left child of the add.  So long as this is a string add, add its right-child
        // to the list, and keep processing along the left fork.
        var leftMostAddChild = add.lhs
        while let leftAdd = isStringAdd(leftMostAddChild) {
            reverseExpressionList.append(leftAdd.rhs)
            leftMostAddChild = leftAdd.lhs
        }

        var temporaryRegisters: [RegisterID] = []
        temporaryRegisters.reserveCapacity(16)
        defer {
            for register in temporaryRegisters { scratch.registers.releaseUse(register) }
        }
        func appendTemporary(_ generator: inout BytecodeGenerator, _ context: inout GeneratorContext) {
            let temporary = generator.newTemporary(in: &context)
            generator.scratch.registers.retainUse(temporary)
            temporaryRegisters.append(temporary)
        }

        // If there is an assignment, allocate a temporary to hold the lhs after conversion.
        // We could possibly avoid this (the lhs is converted last anyway, we could let the
        // op_strcat node handle its conversion if required).
        if lhs != nil {
            appendTemporary(&self, &context)
        }

        // Emit code for the leftmost node ((a) in the example).
        appendTemporary(&self, &context)
        var leftMostAddChildTempRegister: RegisterID? = temporaryRegisters[temporaryRegisters.count - 1]
        emitNode(leftMostAddChildTempRegister, leftMostAddChild, in: &context)

        // Note on ordering of conversions:
        //
        // We maintain the same ordering of conversions as we would see if the concatenations
        // was performed as a sequence of adds (otherwise this optimization could change
        // behaviour should an object have been provided a valueOf or toString method).
        //
        // Considering the above example, the sequnce of execution is:
        //     * evaluate operand (a)
        //     * evaluate operand (b)
        //     * convert (a) to primitive   <-  (this would be triggered by the first add)
        //     * convert (b) to primitive   <-  (ditto)
        //     * evaluate operand (c)
        //     * convert (c) to primitive   <-  (this would be triggered by the second add)
        // And optionally, if there is an assignment:
        //     * convert (d) to primitive   <-  (this would be triggered by the assigning addition)
        //
        // As such we do not plant an op to convert the leftmost child now.  Instead, use
        // 'leftMostAddChildTempRegister' as a flag to trigger generation of the conversion
        // once the second node has been generated.  However, if the leftmost child is an
        // immediate we can trivially determine that no conversion will be required.
        // If this is the case
        if arena[leftMostAddChild].isString {
            leftMostAddChildTempRegister = nil
        }

        while let node = reverseExpressionList.popLast() {
            // Emit the code for the current node.
            appendTemporary(&self, &context)
            let current = temporaryRegisters[temporaryRegisters.count - 1]
            emitNode(current, node, in: &context)

            // On the first iteration of this loop, when we first reach this point we have just
            // generated the second node, which means it is time to convert the leftmost operand.
            if let leftMost = leftMostAddChildTempRegister {
                emitToPrimitive(leftMost, leftMost, in: &context)
                leftMostAddChildTempRegister = nil // Only do this once.
            }
            // Plant a conversion for this node, if necessary.
            if !arena[node].isString {
                emitToPrimitive(current, current, in: &context)
            }
        }
        assert(temporaryRegisters.count >= 3)

        // Certain read-modify nodes require expression info to be emitted *after* m_right has been generated.
        // If this is required the node is passed as 'emitExpressionInfoForMe'; do so now.
        if let data = emitExpressionInfoForMe {
            emitExpressionInfo(divot: data.divot, divotStart: data.divotStart, divotEnd: data.divotEnd, in: &context)
        }
        // If there is an assignment convert the lhs now.  This will also copy lhs to
        // the temporary register we allocated for it.
        if let lhs {
            emitToPrimitive(temporaryRegisters[0], lhs, in: &context)
        }

        return emitStrcat(
            finalDestination(dst, temporaryRegisters[0], in: &context),
            temporaryRegisters[0],
            count: Int32(truncatingIfNeeded: temporaryRegisters.count),
            in: &context
        )
    }

    // BinaryOpNode::emitBytecodeInConditionContext
    private mutating func emitBinaryOpBytecodeInConditionContext(
        _ node: ExprID,
        _ binary: BinaryOpNode,
        trueTarget: Label,
        falseTarget: Label,
        fallThroughMode: JSC.FallThroughMode,
        in context: inout GeneratorContext
    ) {
        let (branchCondition, branchExpression) = tryFoldToBranch(binary, in: &context)

        if arena[node].needsDebugHook {
            if branchCondition != .indeterminate {
                emitDebugHook(node, in: &context)
            }
        }

        switch branchCondition {
        case .indeterminate:
            emitExpressionBytecodeInConditionContext(
                node,
                trueTarget: trueTarget,
                falseTarget: falseTarget,
                fallThroughMode: fallThroughMode,
                in: &context
            )
        case .true:
            emitNodeInConditionContext(
                requireExpression(branchExpression),
                trueTarget: trueTarget,
                falseTarget: falseTarget,
                fallThroughMode: fallThroughMode,
                in: &context
            )
        case .false:
            emitNodeInConditionContext(
                requireExpression(branchExpression),
                trueTarget: falseTarget,
                falseTarget: trueTarget,
                fallThroughMode: JSC.invert(fallThroughMode),
                in: &context
            )
        }
    }

    private func requireExpression(_ node: ExprID?) -> ExprID {
        guard let node else {
            preconditionFailure("a folded branch has an expression")
        }
        return node
    }

    // What canFoldToBranch and tryFoldToBranch read of a constant's JSValue; nil is the C++'s empty JSValue.
    private struct FoldedConstant {
        var isBoolean: Bool
        var int32: Int32?
        var pureToBooleanIsFalse: Bool
    }

    private mutating func foldedConstant(_ node: ExprID, in context: inout GeneratorContext) -> FoldedConstant? {
        let value = constantValue(node, in: &context)
        if value == GeneratorContext.encodedEmpty() {
            return nil
        }
        return FoldedConstant(
            isBoolean: GeneratorContext.encodedIsBoolean(value),
            int32: GeneratorContext.encodedIsInt32(value) ? GeneratorContext.encodedAsInt32(value) : nil,
            pureToBooleanIsFalse: context.pureToBoolean(value) == .False
        )
    }

    // canFoldToBranch
    private func canFoldToBranch(_ opcodeID: OpcodeID, _ branchExpression: ExprID, _ constant: FoldedConstant) -> Bool {
        let expressionType = arena[branchExpression].resultDescriptor

        if expressionType.definitelyIsBoolean() && constant.isBoolean {
            return true
        } else if expressionType.definitelyIsBoolean(), let value = constant.int32, value == 0 || value == 1 {
            return opcodeID == .eq || opcodeID == .neq // Strict equality is false in the case of type mismatch.
        } else if expressionType.isInt32(), constant.int32 == 0 {
            return true
        }

        return false
    }

    // BinaryOpNode::tryFoldToBranch
    private mutating func tryFoldToBranch(
        _ binary: BinaryOpNode,
        in context: inout GeneratorContext
    )
        -> (FoldedBranch, ExprID?)
    {
        let constant: ExprID
        let branchExpression: ExprID
        if arena[binary.lhs].isConstant {
            constant = binary.lhs
            branchExpression = binary.rhs
        } else if arena[binary.rhs].isConstant {
            constant = binary.rhs
            branchExpression = binary.lhs
        } else {
            return (.indeterminate, nil)
        }

        let opcodeID = binary.opcodeID
        guard let value = foldedConstant(constant, in: &context) else {
            return (.indeterminate, branchExpression)
        }
        guard canFoldToBranch(opcodeID, branchExpression, value) else {
            return (.indeterminate, branchExpression)
        }

        if opcodeID == .eq || opcodeID == .stricteq {
            return (!value.pureToBooleanIsFalse ? .true : .false, branchExpression)
        } else if opcodeID == .neq || opcodeID == .nstricteq {
            return (value.pureToBooleanIsFalse ? .true : .false, branchExpression)
        }
        return (.indeterminate, branchExpression)
    }

    // BinaryOpNode::emitBytecode
    mutating func emitBinaryOpBytecode(
        _ node: ExprID,
        _ dst: RegisterID?,
        in context: inout GeneratorContext
    )
        -> RegisterID?
    {
        guard case .binaryOp(let binary) = arena[node].kind else {
            preconditionFailure("not a binary op node")
        }
        switch binary.operation {
        case .equal:
            return emitEqualBytecode(binary, dst, in: &context)
        case .strictEqual:
            return emitStrictEqualBytecode(binary, dst, in: &context)
        default:
            break
        }

        let opcodeID = binary.opcodeID
        let position = arena[node].position

        if opcodeID == .less || opcodeID == .lesseq || opcodeID == .greater || opcodeID == .greatereq {
            enum UInt32Result { case uint32, constant }
            func isUInt32(_ node: ExprID) -> UInt32Result? {
                if case .binaryOp(let operand) = arena[node].kind, operand.opcodeID == .urshift {
                    return .uint32
                }
                if case .number(let number) = arena[node].kind, number.isIntegerNode {
                    if let value = Int32(exactly: number.value), value >= 0, !(number.value == 0 && number.value.sign == .minus) {
                        return .constant
                    }
                }
                return nil
            }
            let leftResult = isUInt32(binary.lhs)
            let rightResult = isUInt32(binary.rhs)
            if let leftResult, let rightResult, leftResult == .uint32 || rightResult == .uint32 {
                let left = binary.lhs
                let right = binary.rhs
                for operand in [left, right] where arena[operand].isBinaryOpNode {
                    arena.modify(operand) { node in
                        guard case .binaryOp(var operandBinary) = node.kind else { return }
                        assert(operandBinary.opcodeID == .urshift)
                        operandBinary.shouldToUnsignedResult = false
                        node.kind = .binaryOp(operandBinary)
                    }
                }
                var src1 = requireRegister(
                    emitNodeForLeftHandSide(
                        left,
                        rightHasAssignments: binary.rightHasAssignments,
                        rightIsPure: isPure(right, in: &context),
                        in: &context
                    )
                )
                var src2 = requireRegister(retainOperand(emitNode(right, in: &context)))
                defer {
                    scratch.registers.releaseUse(src1)
                    scratch.registers.releaseUse(src2)
                }
                emitExpressionInfo(divot: position, divotStart: position, divotEnd: position, in: &context)

                // Since the both sides only accept Int32, replacing operands is not observable to users.
                let resultOp: OpcodeID
                let replaceOperands: Bool
                switch opcodeID {
                case .less:
                    (resultOp, replaceOperands) = (.below, false)
                case .lesseq:
                    (resultOp, replaceOperands) = (.beloweq, false)
                case .greater:
                    (resultOp, replaceOperands) = (.below, true)
                case .greatereq:
                    (resultOp, replaceOperands) = (.beloweq, true)
                default:
                    preconditionFailure("unreachable")
                }
                var operandTypes = JSC.OperandTypes(arena[left].resultDescriptor, arena[right].resultDescriptor)
                if replaceOperands {
                    swap(&src1, &src2)
                    operandTypes = JSC.OperandTypes(arena[right].resultDescriptor, arena[left].resultDescriptor)
                }
                return emitBinaryOp(
                    resultOp,
                    dst: finalDestination(dst, src1, in: &context),
                    src1,
                    src2,
                    operandTypes,
                    in: &context
                )
            }
        }

        if opcodeID == .add, let leftAdd = isStringAdd(binary.lhs) {
            _ = leftAdd
            emitExpressionInfo(divot: position, divotStart: position, divotEnd: position, in: &context)
            return emitStrcat(binary, dst, in: &context)
        }

        if opcodeID == .neq {
            if arena[binary.lhs].isNull || arena[binary.rhs].isNull {
                let src = requireRegister(
                    retainOperand(emitNode(arena[binary.lhs].isNull ? binary.rhs : binary.lhs, in: &context))
                )
                defer { scratch.registers.releaseUse(src) }
                return emitUnaryOp(.neqNull, dst: finalDestination(dst, src, in: &context), src, in: &context)
            }
        }

        var left = binary.lhs
        var right = binary.rhs
        if opcodeID == .neq || opcodeID == .nstricteq {
            if arena[left].isString {
                swap(&left, &right)
            }
        }

        let src1 = requireRegister(
            emitNodeForLeftHandSide(
                left,
                rightHasAssignments: binary.rightHasAssignments,
                rightIsPure: isPure(right, in: &context),
                in: &context
            )
        )
        defer { scratch.registers.releaseUse(src1) }
        let wasTypeof = lastOpcodeID == .typeof
        let src2 = requireRegister(retainOperand(emitNode(right, in: &context)))
        defer { scratch.registers.releaseUse(src2) }
        emitExpressionInfo(divot: position, divotStart: position, divotEnd: position, in: &context)
        if wasTypeof && (opcodeID == .neq || opcodeID == .nstricteq) {
            let tmp = tempDestination(dst, in: &context)
            scratch.registers.retainUse(tmp)
            defer { scratch.registers.releaseUse(tmp) }
            _ = emitEqualityOp(
                opcodeID == .neq ? .eq : .stricteq,
                dst: finalDestination(tmp, src1, in: &context),
                src1,
                src2,
                in: &context
            )
            return emitUnaryOp(.not, dst: finalDestination(dst, tmp, in: &context), tmp, in: &context)
        }
        let result = emitBinaryOp(
            opcodeID,
            dst: finalDestination(dst, src1, in: &context),
            src1,
            src2,
            JSC.OperandTypes(arena[left].resultDescriptor, arena[right].resultDescriptor),
            in: &context
        )
        if binary.shouldToUnsignedResult {
            if opcodeID == .urshift && dst != ignoredResult {
                return emitUnaryOp(.unsigned, dst: result, result, in: &context)
            }
        }
        return result
    }

    // EqualNode::emitBytecode
    private mutating func emitEqualBytecode(
        _ binary: BinaryOpNode,
        _ dst: RegisterID?,
        in context: inout GeneratorContext
    )
        -> RegisterID?
    {
        if arena[binary.lhs].isNull || arena[binary.rhs].isNull {
            let src = requireRegister(
                retainOperand(emitNode(arena[binary.lhs].isNull ? binary.rhs : binary.lhs, in: &context))
            )
            defer { scratch.registers.releaseUse(src) }
            return emitUnaryOp(.eqNull, dst: finalDestination(dst, src, in: &context), src, in: &context)
        }

        var left = binary.lhs
        var right = binary.rhs
        if arena[left].isString {
            swap(&left, &right)
        }

        let src1 = requireRegister(
            emitNodeForLeftHandSide(
                left,
                rightHasAssignments: binary.rightHasAssignments,
                rightIsPure: isPure(binary.rhs, in: &context),
                in: &context
            )
        )
        defer { scratch.registers.releaseUse(src1) }
        let src2 = requireRegister(retainOperand(emitNode(right, in: &context)))
        defer { scratch.registers.releaseUse(src2) }
        return emitEqualityOp(.eq, dst: finalDestination(dst, src1, in: &context), src1, src2, in: &context)
    }

    // StrictEqualNode::emitBytecode
    private mutating func emitStrictEqualBytecode(
        _ binary: BinaryOpNode,
        _ dst: RegisterID?,
        in context: inout GeneratorContext
    ) -> RegisterID? {
        var left = binary.lhs
        var right = binary.rhs
        if arena[left].isString {
            swap(&left, &right)
        }

        let src1 = requireRegister(
            emitNodeForLeftHandSide(
                left,
                rightHasAssignments: binary.rightHasAssignments,
                rightIsPure: isPure(binary.rhs, in: &context),
                in: &context
            )
        )
        defer { scratch.registers.releaseUse(src1) }
        let src2 = requireRegister(retainOperand(emitNode(right, in: &context)))
        defer { scratch.registers.releaseUse(src2) }
        return emitEqualityOp(.stricteq, dst: finalDestination(dst, src1, in: &context), src1, src2, in: &context)
    }

    // InstanceOfNode::emitBytecode
    mutating func emitInstanceOfBytecode(
        _ node: ExprID,
        _ dst: RegisterID?,
        in context: inout GeneratorContext
    )
        -> RegisterID?
    {
        guard case .instanceOf(let instanceOf) = arena[node].kind else {
            preconditionFailure("not an instanceof node")
        }
        let binary = instanceOf.binary
        let data = instanceOf.exceptionData
        let value = requireRegister(
            emitNodeForLeftHandSide(
                binary.lhs,
                rightHasAssignments: binary.rightHasAssignments,
                rightIsPure: isPure(binary.rhs, in: &context),
                in: &context
            )
        )
        defer { scratch.registers.releaseUse(value) }
        let dstReg = finalDestination(dst, value, in: &context)
        scratch.registers.retainUse(dstReg)
        defer { scratch.registers.releaseUse(dstReg) }
        let constructor = requireRegister(retainOperand(emitNode(binary.rhs, in: &context)))
        defer { scratch.registers.releaseUse(constructor) }
        let hasInstanceOrPrototype = newTemporary(in: &context)
        scratch.registers.retainUse(hasInstanceOrPrototype)
        defer { scratch.registers.releaseUse(hasInstanceOrPrototype) }
        emitExpressionInfo(divot: data.divot, divotStart: data.divotStart, divotEnd: data.divotEnd, in: &context)
        return emitInstanceof(
            dstReg,
            value: value,
            constructor: constructor,
            hasInstanceOrPrototype: hasInstanceOrPrototype,
            in: &context
        )
    }

    // InNode::emitBytecode
    mutating func emitInBytecode(_ node: ExprID, _ dst: RegisterID?, in context: inout GeneratorContext) -> RegisterID? {
        guard case .in(let inNode) = arena[node].kind else {
            preconditionFailure("not an in node")
        }
        let binary = inNode.binary
        let data = inNode.exceptionData
        if case .privateIdentifier(let name) = arena[binary.lhs].kind {
            let base = requireRegister(retainOperand(emitNode(binary.rhs, in: &context)))
            defer { scratch.registers.releaseUse(base) }

            let ident = identifier(name, in: &context)
            let privateTraits = getPrivateTraits(ident, in: &context)
            let variable = variable(ident, in: &context)

            if privateTraits.isField() {
                let privateName = emitLoadPrivateName(variable, in: &context)
                scratch.registers.retainUse(privateName)
                defer { scratch.registers.releaseUse(privateName) }
                return emitHasPrivateName(
                    finalDestination(dst, base, in: &context),
                    base: base,
                    property: privateName,
                    in: &context
                )
            }

            assert(privateTraits.isPrivateMethodOrAccessor())
            let scope = requireRegister(retainOperand(emitResolveScope(nil, variable, in: &context)))
            defer { scratch.registers.releaseUse(scope) }
            // Private names are always captured.
            let privateBrand = emitGetPrivateBrand(
                newTemporary(in: &context),
                scope: scope,
                isStatic: privateTraits.isStatic(),
                in: &context
            )
            scratch.registers.retainUse(privateBrand)
            defer { scratch.registers.releaseUse(privateBrand) }
            return emitHasPrivateBrand(
                finalDestination(dst, base, in: &context),
                base: base,
                brand: privateBrand,
                isStatic: privateTraits.isStatic(),
                in: &context
            )
        }

        if nonIndexStringElement(binary.lhs, in: &context) != nil, case .string(let value) = arena[binary.lhs].kind {
            let base = requireRegister(retainOperand(emitNode(binary.rhs, in: &context)))
            defer { scratch.registers.releaseUse(base) }
            emitExpressionInfo(divot: data.divot, divotStart: data.divotStart, divotEnd: data.divotEnd, in: &context)
            return emitInById(
                finalDestination(dst, base, in: &context),
                base: base,
                property: identifier(value, in: &context),
                in: &context
            )
        }

        let key = requireRegister(
            emitNodeForLeftHandSide(
                binary.lhs,
                rightHasAssignments: binary.rightHasAssignments,
                rightIsPure: isPure(binary.rhs, in: &context),
                in: &context
            )
        )
        defer { scratch.registers.releaseUse(key) }
        let base = requireRegister(retainOperand(emitNode(binary.rhs, in: &context)))
        defer { scratch.registers.releaseUse(base) }
        emitExpressionInfo(divot: data.divot, divotStart: data.divotStart, divotEnd: data.divotEnd, in: &context)
        return emitInByVal(finalDestination(dst, key, in: &context), property: key, base: base, in: &context)
    }
}

// MARK: Logical, coalesce, conditional and comma

extension BytecodeGenerator {
    // LogicalOpNode::emitBytecode
    mutating func emitLogicalOpBytecode(
        _ node: ExprID,
        _ dst: RegisterID?,
        in context: inout GeneratorContext
    )
        -> RegisterID?
    {
        guard case .logicalOp(let logical) = arena[node].kind else {
            preconditionFailure("not a logical op node")
        }
        if dst == ignoredResult {
            let afterExpr1 = newLabel()
            defer { sink.labels.releaseUse(afterExpr1) }
            let afterExpr2 = newLabel()
            defer { sink.labels.releaseUse(afterExpr2) }
            if logical.operator == .and {
                emitNodeInConditionContext(
                    logical.expr1,
                    trueTarget: afterExpr1,
                    falseTarget: afterExpr2,
                    fallThroughMode: JSC.FallThroughMeansTrue,
                    in: &context
                )
            } else {
                emitNodeInConditionContext(
                    logical.expr1,
                    trueTarget: afterExpr2,
                    falseTarget: afterExpr1,
                    fallThroughMode: JSC.FallThroughMeansFalse,
                    in: &context
                )
            }
            emitLabel(afterExpr1, in: &context)

            emitNodeInTailPosition(dst, logical.expr2, in: &context)
            emitLabel(afterExpr2, in: &context)
            return dst
        }

        let temp = tempDestination(dst, in: &context)
        scratch.registers.retainUse(temp)
        defer { scratch.registers.releaseUse(temp) }
        let target = newLabel()
        defer { sink.labels.releaseUse(target) }

        emitNode(temp, logical.expr1, in: &context)
        if logical.operator == .and {
            emitJumpIfFalse(temp, target, in: &context)
        } else {
            emitJumpIfTrue(temp, target, in: &context)
        }
        emitNodeInTailPosition(temp, logical.expr2, in: &context)
        emitLabel(target, in: &context)

        return move(dst, temp, in: &context)
    }

    // LogicalOpNode::emitBytecodeInConditionContext
    private mutating func emitLogicalOpBytecodeInConditionContext(
        _ node: ExprID,
        _ logical: LogicalOpNode,
        trueTarget: Label,
        falseTarget: Label,
        fallThroughMode: JSC.FallThroughMode,
        in context: inout GeneratorContext
    ) {
        if arena[node].needsDebugHook {
            emitDebugHook(node, in: &context)
        }

        let afterExpr1 = newLabel()
        defer { sink.labels.releaseUse(afterExpr1) }
        if logical.operator == .and {
            emitNodeInConditionContext(
                logical.expr1,
                trueTarget: afterExpr1,
                falseTarget: falseTarget,
                fallThroughMode: JSC.FallThroughMeansTrue,
                in: &context
            )
        } else {
            emitNodeInConditionContext(
                logical.expr1,
                trueTarget: trueTarget,
                falseTarget: afterExpr1,
                fallThroughMode: JSC.FallThroughMeansFalse,
                in: &context
            )
        }
        emitLabel(afterExpr1, in: &context)

        emitNodeInConditionContext(
            logical.expr2,
            trueTarget: trueTarget,
            falseTarget: falseTarget,
            fallThroughMode: fallThroughMode,
            in: &context
        )
    }

    // CoalesceNode::emitBytecode
    mutating func emitCoalesceBytecode(
        _ node: ExprID,
        _ dst: RegisterID?,
        in context: inout GeneratorContext
    )
        -> RegisterID?
    {
        guard case .coalesce(let coalesce) = arena[node].kind else {
            preconditionFailure("not a coalesce node")
        }
        let temp = tempDestination(dst, in: &context)
        scratch.registers.retainUse(temp)
        defer { scratch.registers.releaseUse(temp) }
        let endLabel = newLabel()
        defer { sink.labels.releaseUse(endLabel) }

        if coalesce.hasAbsorbedOptionalChain {
            pushOptionalChainTarget()
        }
        emitNode(temp, coalesce.expr1, in: &context)
        emitJumpIfFalse(emitIsUndefinedOrNull(newTemporary(in: &context), temp, in: &context), endLabel, in: &context)

        if coalesce.hasAbsorbedOptionalChain {
            popOptionalChainTarget(in: &context)
        }
        emitNodeInTailPosition(temp, coalesce.expr2, in: &context)

        emitLabel(endLabel, in: &context)
        return move(dst, temp, in: &context)
    }

    // CoalesceNode::emitBytecodeInConditionContext
    private mutating func emitCoalesceBytecodeInConditionContext(
        _ node: ExprID,
        _ coalesce: CoalesceNode,
        trueTarget: Label,
        falseTarget: Label,
        fallThroughMode: JSC.FallThroughMode,
        in context: inout GeneratorContext
    ) {
        if arena[node].needsDebugHook {
            emitDebugHook(node, in: &context)
        }

        let nullishTarget = newLabel()
        defer { sink.labels.releaseUse(nullishTarget) }

        if coalesce.hasAbsorbedOptionalChain {
            pushOptionalChainTarget(nullishTarget)
        }
        let value = requireRegister(retainOperand(emitNode(coalesce.expr1, in: &context)))
        defer { scratch.registers.releaseUse(value) }
        emitJumpIfTrue(emitIsUndefinedOrNull(newTemporary(in: &context), value, in: &context), nullishTarget, in: &context)
        if coalesce.hasAbsorbedOptionalChain {
            discardOptionalChainTarget()
        }

        if fallThroughMode == JSC.FallThroughMeansTrue {
            emitJumpIfFalse(value, falseTarget, in: &context)
            emitJump(trueTarget, in: &context)
        } else {
            emitJumpIfTrue(value, trueTarget, in: &context)
            emitJump(falseTarget, in: &context)
        }

        emitLabel(nullishTarget, in: &context)
        emitNodeInConditionContext(
            coalesce.expr2,
            trueTarget: trueTarget,
            falseTarget: falseTarget,
            fallThroughMode: fallThroughMode,
            in: &context
        )
    }

    // ConditionalNode::emitBytecode
    mutating func emitConditionalBytecode(
        _ node: ExprID,
        _ dst: RegisterID?,
        in context: inout GeneratorContext
    )
        -> RegisterID?
    {
        guard case .conditional(let conditional) = arena[node].kind else {
            preconditionFailure("not a conditional node")
        }
        let newDst = finalDestination(dst, in: &context)
        scratch.registers.retainUse(newDst)
        defer { scratch.registers.releaseUse(newDst) }
        let beforeElse = newLabel()
        defer { sink.labels.releaseUse(beforeElse) }
        let afterElse = newLabel()
        defer { sink.labels.releaseUse(afterElse) }

        let beforeThen = newLabel()
        defer { sink.labels.releaseUse(beforeThen) }
        emitNodeInConditionContext(
            conditional.logical,
            trueTarget: beforeThen,
            falseTarget: beforeElse,
            fallThroughMode: JSC.FallThroughMeansTrue,
            in: &context
        )
        emitLabel(beforeThen, in: &context)

        emitProfileControlFlow(Int32(truncatingIfNeeded: arena[conditional.expr1].startOffset), in: &context)
        emitNodeInTailPosition(newDst, conditional.expr1, in: &context)
        emitJump(afterElse, in: &context)

        emitLabel(beforeElse, in: &context)
        // R11: Node::endOffset() is an int; the C++ adds 1 in int, -1 (unset) giving 0.
        emitProfileControlFlow(arena[conditional.expr1].endOffset &+ 1, in: &context)
        emitNodeInTailPosition(newDst, conditional.expr2, in: &context)

        emitLabel(afterElse, in: &context)

        emitProfileControlFlow(arena[conditional.expr2].endOffset &+ 1, in: &context)

        return newDst
    }

    // ConditionalNode::emitBytecodeInConditionContext
    private mutating func emitConditionalBytecodeInConditionContext(
        _ node: ExprID,
        _ conditional: ConditionalNode,
        trueTarget: Label,
        falseTarget: Label,
        fallThroughMode: JSC.FallThroughMode,
        in context: inout GeneratorContext
    ) {
        if arena[node].needsDebugHook {
            emitDebugHook(node, in: &context)
        }

        let beforeThen = newLabel()
        defer { sink.labels.releaseUse(beforeThen) }
        let beforeElse = newLabel()
        defer { sink.labels.releaseUse(beforeElse) }
        let end = newLabel()
        defer { sink.labels.releaseUse(end) }

        emitNodeInConditionContext(
            conditional.logical,
            trueTarget: beforeThen,
            falseTarget: beforeElse,
            fallThroughMode: JSC.FallThroughMeansTrue,
            in: &context
        )
        emitLabel(beforeThen, in: &context)

        emitNodeInConditionContext(
            conditional.expr1,
            trueTarget: trueTarget,
            falseTarget: falseTarget,
            fallThroughMode: fallThroughMode,
            in: &context
        )
        emitJump(end, in: &context)

        emitLabel(beforeElse, in: &context)
        emitNodeInConditionContext(
            conditional.expr2,
            trueTarget: trueTarget,
            falseTarget: falseTarget,
            fallThroughMode: fallThroughMode,
            in: &context
        )

        emitLabel(end, in: &context)
    }

    // CommaNode::emitBytecode
    mutating func emitCommaBytecode(
        _ node: ExprID,
        _ dst: RegisterID?,
        in context: inout GeneratorContext
    )
        -> RegisterID?
    {
        guard case .comma(var comma) = arena[node].kind else {
            preconditionFailure("not a comma node")
        }
        while let next = comma.next {
            emitNodeInIgnoreResultPosition(comma.expr, in: &context)
            guard case .comma(let nextComma) = arena[next].kind else {
                preconditionFailure("a comma list links comma nodes")
            }
            comma = nextComma
        }
        return emitNodeInTailPosition(dst, comma.expr, in: &context)
    }

    // CommaNode::emitBytecodeInConditionContext
    private mutating func emitCommaBytecodeInConditionContext(
        _ node: ExprID,
        _ first: CommaNode,
        trueTarget: Label,
        falseTarget: Label,
        fallThroughMode: JSC.FallThroughMode,
        in context: inout GeneratorContext
    ) {
        if arena[node].needsDebugHook {
            emitDebugHook(node, in: &context)
        }

        var comma = first
        while let next = comma.next {
            emitNodeInIgnoreResultPosition(comma.expr, in: &context)
            guard case .comma(let nextComma) = arena[next].kind else {
                preconditionFailure("a comma list links comma nodes")
            }
            comma = nextComma
        }
        emitNodeInConditionContext(
            comma.expr,
            trueTarget: trueTarget,
            falseTarget: falseTarget,
            fallThroughMode: fallThroughMode,
            in: &context
        )
    }
}

// MARK: Assignments

// initializationModeForAssignmentContext
func initializationMode(for assignmentContext: AssignmentContext) -> JSC.InitializationMode {
    switch assignmentContext {
    case .declarationStatement:
        .Initialization
    case .constDeclarationStatement, .usingDeclarationStatement, .awaitUsingDeclarationStatement:
        .ConstInitialization
    case .assignmentExpression:
        .NotInitialization
    }
}

extension AssignmentContext {
    // isUsingOrAwaitUsingAssignmentContext
    var isUsingOrAwaitUsing: Bool { self == .usingDeclarationStatement || self == .awaitUsingDeclarationStatement }
}

extension BytecodeGenerator {
    // emitReadModifyAssignment
    fileprivate mutating func emitReadModifyAssignment(
        _ dst: RegisterID,
        _ src1: RegisterID,
        _ right: ExprID,
        _ oper: Operator,
        _ types: JSC.OperandTypes,
        emitExpressionInfoForMe: ThrowableExpressionData? = nil,
        emitReadOnlyExceptionIfNeededForMe: Variable? = nil,
        in context: inout GeneratorContext
    ) -> RegisterID {
        let opcodeID: OpcodeID
        switch oper {
        case .multEq:
            opcodeID = .mul
        case .divEq:
            opcodeID = .div
        case .plusEq:
            if let add = isStringAdd(right) {
                let result = emitStrcat(
                    add,
                    dst,
                    lhs: src1,
                    emitExpressionInfoForMe: emitExpressionInfoForMe,
                    in: &context
                )
                if let variable = emitReadOnlyExceptionIfNeededForMe {
                    _ = emitReadOnlyExceptionIfNeeded(variable, in: &context)
                }
                return result
            }

            opcodeID = .add
        case .minusEq:
            opcodeID = .sub
        case .lShift:
            opcodeID = .lshift
        case .rShift:
            opcodeID = .rshift
        case .urShift:
            opcodeID = .urshift
        case .bitAndEq:
            opcodeID = .bitand
        case .bitXOrEq:
            opcodeID = .bitxor
        case .bitOrEq:
            opcodeID = .bitor
        case .modEq:
            opcodeID = .mod
        case .powEq:
            opcodeID = .pow
        default:
            preconditionFailure("not a read-modify operator")
        }

        let src2 = requireRegister(emitNode(right, in: &context))

        if let variable = emitReadOnlyExceptionIfNeededForMe {
            let threwException = emitReadOnlyExceptionIfNeeded(variable, in: &context)
            if threwException {
                return src2
            }
        }

        // Certain read-modify nodes require expression info to be emitted *after* m_right has been generated.
        // If this is required the node is passed as 'emitExpressionInfoForMe'; do so now.
        if let data = emitExpressionInfoForMe {
            emitExpressionInfo(divot: data.divot, divotStart: data.divotStart, divotEnd: data.divotEnd, in: &context)
        }

        let result = emitBinaryOp(opcodeID, dst: dst, src1, src2, types, in: &context)
        if oper == .urShift {
            return emitUnaryOp(.unsigned, dst: result, result, in: &context)
        }
        return result
    }

    private func readModifyTypes(_ right: ExprID) -> JSC.OperandTypes {
        JSC.OperandTypes(.unknownType(), arena[right].resultDescriptor)
    }

    private var resolveModeForPut: JSC.ResolveMode {
        ecmaMode.isStrict() ? JSC.ThrowIfNotFound : JSC.DoNotThrowIfNotFound
    }

    // ReadModifyResolveNode::emitBytecode
    mutating func emitReadModifyResolveBytecode(
        _ node: ExprID,
        _ dst: RegisterID?,
        in context: inout GeneratorContext
    ) -> RegisterID? {
        guard case .readModifyResolve(let readModify) = arena[node].kind else {
            preconditionFailure("not a read-modify resolve node")
        }
        let ident = identifier(readModify.identifier, in: &context)
        let data = readModify.exceptionData
        let right = readModify.right
        let newDivot = data.divotStart.advanced(by: ident.lengthAsAdjustment)
        let variable = variable(ident, in: &context)
        if let local = variable.local {
            emitTDZCheckIfNecessary(variable, local, nil, in: &context)
            if variable.isReadOnly {
                let result = emitReadModifyAssignment(
                    finalDestination(dst, in: &context),
                    local,
                    right,
                    readModify.operator,
                    readModifyTypes(right),
                    emitReadOnlyExceptionIfNeededForMe: variable,
                    in: &context
                )
                emitProfileType(result, startDivot: data.divotStart, endDivot: data.divotEnd, in: &context)
                return result
            }

            if leftHandSideNeedsCopy(
                rightHasAssignments: readModify.rightHasAssignments,
                rightIsPure: isPure(right, in: &context)
            ) {
                let result = newTemporary(in: &context)
                scratch.registers.retainUse(result)
                defer { scratch.registers.releaseUse(result) }
                move(result, local, in: &context)
                _ = emitReadModifyAssignment(
                    result,
                    result,
                    right,
                    readModify.operator,
                    readModifyTypes(right),
                    in: &context
                )
                move(local, result, in: &context)
                emitProfileType(local, startDivot: data.divotStart, endDivot: data.divotEnd, in: &context)
                return move(dst, result, in: &context)
            }

            let result = emitReadModifyAssignment(
                local,
                local,
                right,
                readModify.operator,
                readModifyTypes(right),
                in: &context
            )
            emitProfileType(result, startDivot: data.divotStart, endDivot: data.divotEnd, in: &context)
            return move(dst, result, in: &context)
        }

        emitExpressionInfo(divot: newDivot, divotStart: data.divotStart, divotEnd: newDivot, in: &context)
        let scope = retainOperand(emitResolveScope(nil, variable, in: &context))
        defer { releaseOperand(scope) }
        let value = emitGetFromScope(newTemporary(in: &context), scope: scope, variable, JSC.ThrowIfNotFound, in: &context)
        scratch.registers.retainUse(value)
        defer { scratch.registers.releaseUse(value) }
        emitTDZCheckIfNecessary(variable, value, nil, in: &context)
        let result = emitReadModifyAssignment(
            finalDestination(dst, value, in: &context),
            value,
            right,
            readModify.operator,
            readModifyTypes(right),
            emitExpressionInfoForMe: data,
            emitReadOnlyExceptionIfNeededForMe: variable.isReadOnly ? variable : nil,
            in: &context
        )
        scratch.registers.retainUse(result)
        defer { scratch.registers.releaseUse(result) }
        var returnResult = result
        if !variable.isReadOnly {
            returnResult = emitPutToScope(scope, variable, value: result, resolveModeForPut, .NotInitialization, in: &context)
            emitProfileType(result, variable, startDivot: data.divotStart, endDivot: data.divotEnd, in: &context)
        }
        return returnResult
    }

    // emitShortCircuitAssignment
    fileprivate mutating func emitShortCircuitAssignment(
        _ value: RegisterID,
        _ oper: Operator,
        _ afterAssignment: Label,
        in context: inout GeneratorContext
    ) {
        switch oper {
        case .coalesceEq:
            emitJumpIfFalse(emitIsUndefinedOrNull(newTemporary(in: &context), value, in: &context), afterAssignment, in: &context)

        case .orEq:
            emitJumpIfTrue(value, afterAssignment, in: &context)

        case .andEq:
            emitJumpIfFalse(value, afterAssignment, in: &context)

        default:
            preconditionFailure("not a short-circuit operator")
        }
    }

    // ShortCircuitReadModifyResolveNode::emitBytecode
    mutating func emitShortCircuitReadModifyResolveBytecode(
        _ node: ExprID,
        _ dst: RegisterID?,
        in context: inout GeneratorContext
    ) -> RegisterID? {
        guard case .shortCircuitReadModifyResolve(let readModify) = arena[node].kind else {
            preconditionFailure("not a short-circuit read-modify resolve node")
        }
        let ident = identifier(readModify.identifier, in: &context)
        let data = readModify.exceptionData
        let right = readModify.right
        let newDivot = data.divotStart.advanced(by: ident.lengthAsAdjustment)

        let variable = variable(ident, in: &context)
        let isReadOnly = variable.isReadOnly

        if let local = retainOperand(variable.local) {
            defer { scratch.registers.releaseUse(local) }
            emitTDZCheckIfNecessary(variable, local, nil, in: &context)

            if isReadOnly {
                let result = tempDestination(dst, in: &context)
                scratch.registers.retainUse(result)
                defer { scratch.registers.releaseUse(result) }
                move(result, local, in: &context)

                let afterAssignment = newLabel()
                defer { sink.labels.releaseUse(afterAssignment) }
                emitShortCircuitAssignment(result, readModify.operator, afterAssignment, in: &context)

                emitNode(result, right, in: &context) // Execute side effects first.
                let threwException = emitReadOnlyExceptionIfNeeded(variable, in: &context)

                if !threwException {
                    emitProfileType(result, startDivot: data.divotStart, endDivot: data.divotEnd, in: &context)
                }

                emitLabel(afterAssignment, in: &context)
                return move(dst, result, in: &context)
            }

            if leftHandSideNeedsCopy(
                rightHasAssignments: readModify.rightHasAssignments,
                rightIsPure: isPure(right, in: &context)
            ) {
                let result = tempDestination(dst, in: &context)
                scratch.registers.retainUse(result)
                defer { scratch.registers.releaseUse(result) }
                move(result, local, in: &context)

                let afterAssignment = newLabel()
                defer { sink.labels.releaseUse(afterAssignment) }
                emitShortCircuitAssignment(result, readModify.operator, afterAssignment, in: &context)

                emitNode(result, right, in: &context)
                move(local, result, in: &context)
                emitProfileType(result, variable, startDivot: data.divotStart, endDivot: data.divotEnd, in: &context)

                emitLabel(afterAssignment, in: &context)
                return move(dst, result, in: &context)
            }

            let result = local
            scratch.registers.retainUse(result)
            defer { scratch.registers.releaseUse(result) }

            let afterAssignment = newLabel()
            defer { sink.labels.releaseUse(afterAssignment) }
            emitShortCircuitAssignment(result, readModify.operator, afterAssignment, in: &context)

            emitNode(result, right, in: &context)
            emitProfileType(result, variable, startDivot: data.divotStart, endDivot: data.divotEnd, in: &context)

            emitLabel(afterAssignment, in: &context)
            return move(dst, result, in: &context)
        }

        emitExpressionInfo(divot: newDivot, divotStart: data.divotStart, divotEnd: newDivot, in: &context)
        let scope = retainOperand(emitResolveScope(nil, variable, in: &context))
        defer { releaseOperand(scope) }

        let uncheckedResult = newTemporary(in: &context)
        scratch.registers.retainUse(uncheckedResult)
        defer { scratch.registers.releaseUse(uncheckedResult) }

        _ = emitGetFromScope(uncheckedResult, scope: scope, variable, JSC.ThrowIfNotFound, in: &context)
        emitTDZCheckIfNecessary(variable, uncheckedResult, nil, in: &context)

        let afterAssignment = newLabel()
        defer { sink.labels.releaseUse(afterAssignment) }
        emitShortCircuitAssignment(uncheckedResult, readModify.operator, afterAssignment, in: &context)

        emitNode(uncheckedResult, right, in: &context) // Execute side effects first.

        let threwException = isReadOnly && emitReadOnlyExceptionIfNeeded(variable, in: &context)

        if !threwException {
            emitExpressionInfo(divot: data.divot, divotStart: data.divotStart, divotEnd: data.divotEnd, in: &context)
        }

        if !isReadOnly {
            _ = emitPutToScope(scope, variable, value: uncheckedResult, resolveModeForPut, .NotInitialization, in: &context)
            emitProfileType(uncheckedResult, variable, startDivot: data.divotStart, endDivot: data.divotEnd, in: &context)
        }

        emitLabel(afterAssignment, in: &context)
        return move(finalDestination(dst, uncheckedResult, in: &context), uncheckedResult, in: &context)
    }

    // AssignResolveNode::emitBytecode
    mutating func emitAssignResolveBytecode(
        _ node: ExprID,
        _ dst: RegisterID?,
        in context: inout GeneratorContext
    )
        -> RegisterID?
    {
        guard case .assignResolve(let assign) = arena[node].kind else {
            preconditionFailure("not an assign resolve node")
        }
        let ident = identifier(assign.identifier, in: &context)
        let data = assign.exceptionData
        let assignmentContext = assign.assignmentContext
        let variable = variable(ident, in: &context)
        let isReadOnly =
            variable.isReadOnly && assignmentContext != .constDeclarationStatement
            && !assignmentContext.isUsingOrAwaitUsing
        let newDivot = data.divotStart.advanced(by: ident.lengthAsAdjustment)
        if let local = variable.local {
            let result: RegisterID?

            if isReadOnly {
                result = emitNode(dst, assign.right, in: &context) // Execute side effects first.

                if assignmentContext == .assignmentExpression {
                    emitExpressionInfo(divot: newDivot, divotStart: data.divotStart, divotEnd: newDivot, in: &context)
                    emitTDZCheckIfNecessary(variable, local, nil, in: &context)
                }

                _ = emitReadOnlyExceptionIfNeeded(variable, in: &context)
                emitProfileType(result, variable, startDivot: data.divotStart, endDivot: data.divotEnd, in: &context)
            } else if (assignmentContext == .assignmentExpression && needsTDZCheck(variable, in: &context))
                || variable.isSpecial
            {
                let tempDst = tempDestination(dst, in: &context)
                scratch.registers.retainUse(tempDst)
                defer { scratch.registers.releaseUse(tempDst) }
                emitNode(tempDst, assign.right, in: &context) // Execute side effects first.

                if assignmentContext == .assignmentExpression {
                    emitExpressionInfo(divot: newDivot, divotStart: data.divotStart, divotEnd: newDivot, in: &context)
                    emitTDZCheckIfNecessary(variable, local, nil, in: &context)
                }

                move(local, tempDst, in: &context)
                emitProfileType(local, variable, startDivot: data.divotStart, endDivot: data.divotEnd, in: &context)
                result = move(dst, tempDst, in: &context)
            } else {
                let right = requireRegister(emitNode(local, assign.right, in: &context))
                emitProfileType(right, variable, startDivot: data.divotStart, endDivot: data.divotEnd, in: &context)
                result = move(dst, right, in: &context)
            }

            if assignmentContext.isUsingOrAwaitUsing {
                emitPrepareDisposable(
                    local,
                    divot: data.divotStart,
                    isAsync: assignmentContext == .awaitUsingDeclarationStatement,
                    in: &context
                )
            }

            if assignmentContext != .assignmentExpression {
                liftTDZCheckIfPossible(variable, in: &context)
            }
            return result
        }

        if ecmaMode.isStrict() {
            emitExpressionInfo(divot: newDivot, divotStart: data.divotStart, divotEnd: newDivot, in: &context)
        }
        let scope = retainOperand(emitResolveScope(nil, variable, in: &context))
        defer { releaseOperand(scope) }
        if assignmentContext == .assignmentExpression {
            emitExpressionInfo(divot: newDivot, divotStart: data.divotStart, divotEnd: newDivot, in: &context)
            emitTDZCheckIfNecessary(variable, nil, scope, in: &context)
        }
        let destination = dst == ignoredResult ? nil : dst
        let result = requireRegister(retainOperand(emitNode(destination, assign.right, in: &context))) // Execute side effects first.
        defer { scratch.registers.releaseUse(result) }
        emitExpressionInfo(divot: newDivot, divotStart: data.divotStart, divotEnd: newDivot, in: &context)
        if isReadOnly {
            let threwException = emitReadOnlyExceptionIfNeeded(variable, in: &context)
            if threwException {
                return result
            }
        }
        var returnResult = result
        if !isReadOnly {
            returnResult = emitPutToScope(
                scope,
                variable,
                value: result,
                resolveModeForPut,
                initializationMode(for: assignmentContext),
                in: &context
            )
            emitProfileType(result, variable, startDivot: data.divotStart, endDivot: data.divotEnd, in: &context)
        }

        if assignmentContext.isUsingOrAwaitUsing {
            emitPrepareDisposable(
                result,
                divot: data.divotStart,
                isAsync: assignmentContext == .awaitUsingDeclarationStatement,
                in: &context
            )
        }

        if assignmentContext != .assignmentExpression {
            liftTDZCheckIfPossible(variable, in: &context)
        }
        return returnResult
    }

    // AssignDotNode::emitBytecode
    mutating func emitAssignDotBytecode(
        _ node: ExprID,
        _ dst: RegisterID?,
        in context: inout GeneratorContext
    )
        -> RegisterID?
    {
        guard case .assignDot(let assign) = arena[node].kind else {
            preconditionFailure("not an assign dot node")
        }
        let data = assign.exceptionData
        let base = requireRegister(
            emitNodeForLeftHandSide(
                assign.base,
                rightHasAssignments: assign.rightHasAssignments,
                rightIsPure: isPure(assign.right, in: &context),
                in: &context
            )
        )
        defer { scratch.registers.releaseUse(base) }
        let value = retainOperand(destinationForAssignResult(dst, in: &context))
        defer { releaseOperand(value) }
        let result = requireRegister(retainOperand(emitNode(value, assign.right, in: &context)))
        defer { scratch.registers.releaseUse(result) }
        emitExpressionInfo(divot: data.divot, divotStart: data.divotStart, divotEnd: data.divotEnd, in: &context)
        let forwardResult =
            dst == ignoredResult ? result : requireRegister(move(tempDestination(result, in: &context), result, in: &context))
        scratch.registers.retainUse(forwardResult)
        defer { scratch.registers.releaseUse(forwardResult) }
        _ = emitPutProperty(assign, at: arena[node].position, base: base, value: forwardResult, in: &context)
        emitProfileType(forwardResult, startDivot: data.divotStart, endDivot: data.divotEnd, in: &context)
        return move(dst, forwardResult, in: &context)
    }

    // ReadModifyDotNode::emitBytecode
    mutating func emitReadModifyDotBytecode(
        _ node: ExprID,
        _ dst: RegisterID?,
        in context: inout GeneratorContext
    )
        -> RegisterID?
    {
        guard case .readModifyDot(let readModify) = arena[node].kind else {
            preconditionFailure("not a read-modify dot node")
        }
        let data = readModify.exceptionData
        let base = requireRegister(
            emitNodeForLeftHandSide(
                readModify.base,
                rightHasAssignments: readModify.rightHasAssignments,
                rightIsPure: isPure(readModify.right, in: &context),
                in: &context
            )
        )
        defer { scratch.registers.releaseUse(base) }

        emitExpressionInfo(
            divot: data.subexpressionDivot,
            divotStart: data.subexpressionStart,
            divotEnd: data.subexpressionEnd,
            in: &context
        )
        var thisValue: RegisterID? = nil
        defer { releaseOperand(thisValue) }
        let value = emitGetPropertyValue(
            readModify,
            at: arena[node].position,
            tempDestination(dst, in: &context),
            base: base,
            thisValue: &thisValue,
            in: &context
        )
        scratch.registers.retainUse(value)
        defer { scratch.registers.releaseUse(value) }

        let updatedValue = emitReadModifyAssignment(
            finalDestination(dst, value, in: &context),
            value,
            readModify.right,
            readModify.operator,
            readModifyTypes(readModify.right),
            in: &context
        )

        emitExpressionInfo(divot: data.divot, divotStart: data.divotStart, divotEnd: data.divotEnd, in: &context)
        let ret = emitPutProperty(
            readModify,
            at: arena[node].position,
            base: base,
            value: updatedValue,
            thisValue: &thisValue,
            in: &context
        )
        scratch.registers.retainUse(ret)
        defer { scratch.registers.releaseUse(ret) }
        emitProfileType(updatedValue, startDivot: data.divotStart, endDivot: data.divotEnd, in: &context)
        return ret
    }

    // ShortCircuitReadModifyDotNode::emitBytecode
    mutating func emitShortCircuitReadModifyDotBytecode(
        _ node: ExprID,
        _ dst: RegisterID?,
        in context: inout GeneratorContext
    ) -> RegisterID? {
        guard case .shortCircuitReadModifyDot(let readModify) = arena[node].kind else {
            preconditionFailure("not a short-circuit read-modify dot node")
        }
        let data = readModify.exceptionData
        let base = requireRegister(
            emitNodeForLeftHandSide(
                readModify.base,
                rightHasAssignments: readModify.rightHasAssignments,
                rightIsPure: isPure(readModify.right, in: &context),
                in: &context
            )
        )
        defer { scratch.registers.releaseUse(base) }
        var thisValue: RegisterID? = nil
        defer { releaseOperand(thisValue) }

        let result = tempDestination(dst, in: &context)
        scratch.registers.retainUse(result)
        defer { scratch.registers.releaseUse(result) }

        emitExpressionInfo(
            divot: data.subexpressionDivot,
            divotStart: data.subexpressionStart,
            divotEnd: data.subexpressionEnd,
            in: &context
        )
        _ = emitGetPropertyValue(readModify, at: arena[node].position, result, base: base, thisValue: &thisValue, in: &context)
        let afterAssignment = newLabel()
        defer { sink.labels.releaseUse(afterAssignment) }
        emitShortCircuitAssignment(result, readModify.operator, afterAssignment, in: &context)

        emitNode(result, readModify.right, in: &context)
        emitExpressionInfo(divot: data.divot, divotStart: data.divotStart, divotEnd: data.divotEnd, in: &context)
        _ = emitPutProperty(readModify, at: arena[node].position, base: base, value: result, thisValue: &thisValue, in: &context)
        emitProfileType(result, startDivot: data.divotStart, endDivot: data.divotEnd, in: &context)

        emitLabel(afterAssignment, in: &context)
        return move(dst, result, in: &context)
    }

    // AssignErrorNode::emitBytecode
    mutating func emitAssignErrorBytecode(
        _ node: ExprID,
        _ dst: RegisterID?,
        in context: inout GeneratorContext
    )
        -> RegisterID?
    {
        guard case .assignError(let assign) = arena[node].kind else {
            preconditionFailure("not an assign error node")
        }
        assert(arena[assign.left].isFunctionCall)
        emitNode(assign.left, in: &context)
        return emitThrowReferenceError(assign.exceptionData, .assignmentNotReference, dst, in: &context)
    }

    // The subscript of AssignBracketNode, ReadModifyBracketNode and ShortCircuitReadModifyBracketNode: never evaluated
    // twice, and converted to a key once the base is known to be subscriptable.
    private mutating func emitBracketSubscript(
        _ subscriptNode: ExprID,
        base: RegisterID,
        rightHasAssignments: Bool,
        right: ExprID,
        in context: inout GeneratorContext
    ) -> RegisterID? {
        var property = emitNodeForLeftHandSideForProperty(
            subscriptNode,
            rightHasAssignments: rightHasAssignments,
            rightIsPure: isPure(right, in: &context),
            in: &context
        )
        if !arena[subscriptNode].isNumber && !arena[subscriptNode].isString {
            // Never double-evaluate the subscript expression;
            // don't even evaluate it once if the base isn't subscriptable.
            emitRequireObjectCoercible(base, error: .propertyOfUndefinedOrNull, in: &context)
            reassignOperand(
                &property,
                emitToPropertyKeyOrNumber(newTemporary(in: &context), requireRegister(property), in: &context)
            )
        }
        return property
    }

    // AssignBracketNode::emitBytecode
    mutating func emitAssignBracketBytecode(
        _ node: ExprID,
        _ dst: RegisterID?,
        in context: inout GeneratorContext
    )
        -> RegisterID?
    {
        guard case .assignBracket(let assign) = arena[node].kind else {
            preconditionFailure("not an assign bracket node")
        }
        var forInContext: Int? = nil
        if let resolve = identifierKind(assign.subscript) {
            let argumentVariable = variable(identifier(resolve.identifier, in: &context), in: &context)
            if argumentVariable.isLocal, let property = argumentVariable.local {
                forInContext = findForInContext(property)
            }
        }

        let data = assign.exceptionData
        let base = requireRegister(
            emitNodeForLeftHandSide(
                assign.base,
                rightHasAssignments: assign.subscriptHasAssignments || assign.rightHasAssignments,
                rightIsPure: isPure(assign.subscript, in: &context) && isPure(assign.right, in: &context),
                in: &context
            )
        )
        defer { scratch.registers.releaseUse(base) }
        let property = requireRegister(
            emitNodeForLeftHandSideForProperty(
                assign.subscript,
                rightHasAssignments: assign.rightHasAssignments,
                rightIsPure: isPure(assign.right, in: &context),
                in: &context
            )
        )
        defer { scratch.registers.releaseUse(property) }
        let value = retainOperand(destinationForAssignResult(dst, in: &context))
        defer { releaseOperand(value) }
        let result = requireRegister(retainOperand(emitNode(value, assign.right, in: &context)))
        defer { scratch.registers.releaseUse(result) }

        emitExpressionInfo(divot: data.divot, divotStart: data.divotStart, divotEnd: data.divotEnd, in: &context)
        let forwardResult =
            dst == ignoredResult ? result : requireRegister(move(tempDestination(result, in: &context), result, in: &context))

        if nonIndexStringElement(assign.subscript, in: &context) != nil, case .string(let name) = arena[assign.subscript].kind {
            let ident = identifier(name, in: &context)
            if arena[assign.base].isSuperNode {
                let thisValue = ensureThis(in: &context)
                scratch.registers.retainUse(thisValue)
                _ = emitPutById(base, thisValue: thisValue, property: ident, value: forwardResult, in: &context)
                scratch.registers.releaseUse(thisValue)
            } else {
                _ = emitPutById(base, property: ident, value: forwardResult, in: &context)
            }
        } else {
            if arena[assign.base].isSuperNode {
                let thisValue = ensureThis(in: &context)
                scratch.registers.retainUse(thisValue)
                _ = emitPutByVal(base, thisValue: thisValue, property: property, value: forwardResult, in: &context)
                scratch.registers.releaseUse(thisValue)
            } else {
                if let forInContext {
                    _ = emitEnumeratorPutByVal(forInContext, base: base, property: property, value: forwardResult, in: &context)
                } else {
                    _ = emitPutByVal(base, property: property, value: forwardResult, in: &context)
                }
            }
        }

        emitProfileType(forwardResult, startDivot: data.divotStart, endDivot: data.divotEnd, in: &context)
        return move(dst, forwardResult, in: &context)
    }

    // ReadModifyBracketNode::emitBytecode
    mutating func emitReadModifyBracketBytecode(
        _ node: ExprID,
        _ dst: RegisterID?,
        in context: inout GeneratorContext
    )
        -> RegisterID?
    {
        guard case .readModifyBracket(let readModify) = arena[node].kind else {
            preconditionFailure("not a read-modify bracket node")
        }
        let data = readModify.exceptionData
        let base = requireRegister(
            emitNodeForLeftHandSide(
                readModify.base,
                rightHasAssignments: readModify.subscriptHasAssignments || readModify.rightHasAssignments,
                rightIsPure: isPure(readModify.subscript, in: &context) && isPure(readModify.right, in: &context),
                in: &context
            )
        )
        defer { scratch.registers.releaseUse(base) }
        let property = requireRegister(
            emitBracketSubscript(
                readModify.subscript,
                base: base,
                rightHasAssignments: readModify.rightHasAssignments,
                right: readModify.right,
                in: &context
            )
        )
        defer { scratch.registers.releaseUse(property) }

        emitExpressionInfo(
            divot: data.subexpressionDivot,
            divotStart: data.subexpressionStart,
            divotEnd: data.subexpressionEnd,
            in: &context
        )
        var thisValue: RegisterID? = nil
        defer { releaseOperand(thisValue) }
        let value: RegisterID
        if arena[readModify.base].isSuperNode {
            reassignOperand(&thisValue, ensureThis(in: &context))
            value = emitGetByVal(
                tempDestination(dst, in: &context),
                base: base,
                thisValue: requireRegister(thisValue),
                property: property,
                in: &context
            )
        } else {
            value = emitGetByVal(tempDestination(dst, in: &context), base: base, property: property, in: &context)
        }
        scratch.registers.retainUse(value)
        defer { scratch.registers.releaseUse(value) }
        let updatedValue = emitReadModifyAssignment(
            finalDestination(dst, value, in: &context),
            value,
            readModify.right,
            readModify.operator,
            readModifyTypes(readModify.right),
            in: &context
        )

        emitExpressionInfo(divot: data.divot, divotStart: data.divotStart, divotEnd: data.divotEnd, in: &context)
        if arena[readModify.base].isSuperNode {
            _ = emitPutByVal(
                base,
                thisValue: requireRegister(thisValue),
                property: property,
                value: updatedValue,
                in: &context
            )
        } else {
            _ = emitPutByVal(base, property: property, value: updatedValue, in: &context)
        }
        emitProfileType(updatedValue, startDivot: data.divotStart, endDivot: data.divotEnd, in: &context)

        return updatedValue
    }

    // ShortCircuitReadModifyBracketNode::emitBytecode
    mutating func emitShortCircuitReadModifyBracketBytecode(
        _ node: ExprID,
        _ dst: RegisterID?,
        in context: inout GeneratorContext
    ) -> RegisterID? {
        guard case .shortCircuitReadModifyBracket(let readModify) = arena[node].kind else {
            preconditionFailure("not a short-circuit read-modify bracket node")
        }
        let data = readModify.exceptionData
        let base = requireRegister(
            emitNodeForLeftHandSide(
                readModify.base,
                rightHasAssignments: readModify.subscriptHasAssignments || readModify.rightHasAssignments,
                rightIsPure: isPure(readModify.subscript, in: &context) && isPure(readModify.right, in: &context),
                in: &context
            )
        )
        defer { scratch.registers.releaseUse(base) }
        let property = requireRegister(
            emitBracketSubscript(
                readModify.subscript,
                base: base,
                rightHasAssignments: readModify.rightHasAssignments,
                right: readModify.right,
                in: &context
            )
        )
        defer { scratch.registers.releaseUse(property) }

        var thisValue: RegisterID? = nil
        defer { releaseOperand(thisValue) }
        let result = tempDestination(dst, in: &context)
        scratch.registers.retainUse(result)
        defer { scratch.registers.releaseUse(result) }

        emitExpressionInfo(
            divot: data.subexpressionDivot,
            divotStart: data.subexpressionStart,
            divotEnd: data.subexpressionEnd,
            in: &context
        )
        if arena[readModify.base].isSuperNode {
            reassignOperand(&thisValue, ensureThis(in: &context))
            _ = emitGetByVal(result, base: base, thisValue: requireRegister(thisValue), property: property, in: &context)
        } else {
            _ = emitGetByVal(result, base: base, property: property, in: &context)
        }

        let afterAssignment = newLabel()
        defer { sink.labels.releaseUse(afterAssignment) }
        emitShortCircuitAssignment(result, readModify.operator, afterAssignment, in: &context)

        emitNode(result, readModify.right, in: &context)
        emitExpressionInfo(divot: data.divot, divotStart: data.divotStart, divotEnd: data.divotEnd, in: &context)
        if arena[readModify.base].isSuperNode {
            _ = emitPutByVal(base, thisValue: requireRegister(thisValue), property: property, value: result, in: &context)
        } else {
            _ = emitPutByVal(base, property: property, value: result, in: &context)
        }
        emitProfileType(result, startDivot: data.divotStart, endDivot: data.divotEnd, in: &context)

        emitLabel(afterAssignment, in: &context)
        return move(dst, result, in: &context)
    }
}
