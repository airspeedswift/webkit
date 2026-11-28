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

internal import JSCSwiftBoundary

// MARK: Expression dispatch

extension BytecodeGenerator {
    mutating func emitBytecode(_ node: ExprID, _ dst: RegisterID?, in context: inout GeneratorContext) -> RegisterID? {
        switch arena[node].kind {
        case .null, .boolean, .string, .bigInt:
            return emitConstantBytecode(node, dst, in: &context)
        case .number:
            return emitNumberCase(node, dst, in: &context)
        case .templateString:
            return emitTemplateStringCase(node, dst, in: &context)
        case .templateLiteral:
            return emitTemplateLiteralCase(node, dst, in: &context)
        case .taggedTemplate:
            return emitTaggedTemplateCase(node, dst, in: &context)
        case .regExp:
            return emitRegExpCase(node, dst, in: &context)
        case .this:
            return emitThisBytecode(node, dst, in: &context)
        case .super:
            return emitSuperBytecode(dst, in: &context)
        case .import:
            return emitImportCase(node, dst, in: &context)
        case .newTarget:
            return emitNewTargetBytecode(dst, in: &context)
        case .importMeta:
            return emitImportMetaCase(node, dst, in: &context)
        case .resolve:
            return emitResolveCase(node, dst, in: &context)
        case .privateIdentifier:
            // PrivateIdentifierNode::emitBytecode: a private name is only read as part of its member access or `in`.
            preconditionFailure("a private identifier is not evaluated on its own")
        case .array:
            return emitArrayCase(node, dst, in: &context)
        case .propertyList:
            return emitPropertyListBytecode(node, dst, in: &context)
        case .objectLiteral:
            return emitObjectLiteralCase(node, dst, in: &context)
        case .bracketAccessor:
            return emitBracketAccessorCase(node, dst, in: &context)
        case .dotAccessor:
            return emitDotAccessorCase(node, dst, in: &context)
        case .spread:
            preconditionFailure("a spread is emitted by the node that holds it")
        case .objectSpread:
            return emitObjectSpreadCase(node, dst, in: &context)
        case .argumentList:
            return emitArgumentListCase(node, dst, in: &context)
        case .new:
            return emitNewCase(node, dst, in: &context)
        case .evalFunctionCall:
            return emitEvalFunctionCallCase(node, dst, in: &context)
        case .functionCallValue:
            return emitFunctionCallValueCase(node, dst, in: &context)
        case .staticBlockFunctionCall:
            return emitStaticBlockFunctionCallCase(node, dst, in: &context)
        case .functionCallResolve:
            return emitFunctionCallResolveCase(node, dst, in: &context)
        case .functionCallBracket:
            return emitFunctionCallBracketCase(node, dst, in: &context)
        case .functionCallDot:
            return emitFunctionCallDotCase(node, dst, in: &context)
        case .callFunctionCallDot:
            return emitCallFunctionCallDotCase(node, dst, in: &context)
        case .applyFunctionCallDot:
            return emitApplyFunctionCallDotCase(node, dst, in: &context)
        case .hasOwnPropertyFunctionCallDot:
            return emitHasOwnPropertyFunctionCallDotCase(node, dst, in: &context)
        case .reflectConstructFunctionCallDot:
            return emitReflectConstructFunctionCallDotCase(node, dst, in: &context)
        case .optionalChain:
            return emitOptionalChainCase(node, dst, in: &context)
        case .bytecodeIntrinsic:
            return emitBytecodeIntrinsicCase(node, dst, in: &context)
        case .deleteResolve:
            return emitDeleteResolveBytecode(node, dst, in: &context)
        case .deleteBracket:
            return emitDeleteBracketBytecode(node, dst, in: &context)
        case .deleteDot:
            return emitDeleteDotBytecode(node, dst, in: &context)
        case .deleteValue:
            return emitDeleteValueBytecode(node, dst, in: &context)
        case .void:
            return emitVoidBytecode(node, dst, in: &context)
        case .typeOfResolve:
            return emitTypeOfResolveBytecode(node, dst, in: &context)
        case .typeOfValue:
            return emitTypeOfValueBytecode(node, dst, in: &context)
        case .prefix:
            return emitPrefixBytecode(node, dst, in: &context)
        case .postfix:
            return emitPostfixBytecode(node, dst, in: &context)
        case .unaryOp:
            return emitUnaryOpBytecode(node, dst, in: &context)
        case .binaryOp:
            return emitBinaryOpBytecode(node, dst, in: &context)
        case .instanceOf:
            return emitInstanceOfBytecode(node, dst, in: &context)
        case .in:
            return emitInBytecode(node, dst, in: &context)
        case .logicalOp:
            return emitLogicalOpBytecode(node, dst, in: &context)
        case .coalesce:
            return emitCoalesceBytecode(node, dst, in: &context)
        case .conditional:
            return emitConditionalBytecode(node, dst, in: &context)
        case .readModifyResolve:
            return emitReadModifyResolveBytecode(node, dst, in: &context)
        case .shortCircuitReadModifyResolve:
            return emitShortCircuitReadModifyResolveBytecode(node, dst, in: &context)
        case .assignResolve:
            return emitAssignResolveBytecode(node, dst, in: &context)
        case .readModifyBracket:
            return emitReadModifyBracketBytecode(node, dst, in: &context)
        case .shortCircuitReadModifyBracket:
            return emitShortCircuitReadModifyBracketBytecode(node, dst, in: &context)
        case .assignBracket:
            return emitAssignBracketBytecode(node, dst, in: &context)
        case .assignDot:
            return emitAssignDotBytecode(node, dst, in: &context)
        case .readModifyDot:
            return emitReadModifyDotBytecode(node, dst, in: &context)
        case .shortCircuitReadModifyDot:
            return emitShortCircuitReadModifyDotBytecode(node, dst, in: &context)
        case .assignError:
            return emitAssignErrorBytecode(node, dst, in: &context)
        case .comma:
            return emitCommaBytecode(node, dst, in: &context)
        case .emptyVar:
            return emitEmptyVarCase(node, dst, in: &context)
        case .emptyLet:
            return emitEmptyLetCase(node, dst, in: &context)
        case .funcExpr, .arrowFuncExpr, .methodDefinition:
            return emitFunctionExpressionBytecode(node, dst, in: &context)
        case .yield:
            return emitYieldCase(node, dst, in: &context)
        case .await:
            return emitAwaitCase(node, dst, in: &context)
        case .classExpr:
            return emitClassExpressionBytecode(node, dst, in: &context)
        case .destructuringAssignment:
            return emitDestructuringAssignmentBytecode(node, dst, in: &context)
        }
    }

    // The cases whose node holds a payload read it here, so the dispatcher reads only the kind and branches: matched
    // with its bindings in one switch, every case's payload is loaded before the branch, in a frame the inlined bodies
    // need.
    @inline(never)
    private mutating func emitNumberCase(
        _ node: ExprID,
        _ dst: RegisterID?,
        in context: inout GeneratorContext
    ) -> RegisterID? {
        guard case .number(let number) = arena[node].kind else {
            preconditionFailure("the dispatcher matched another kind")
        }
        return emitNumberBytecode(number, dst, in: &context)
    }

    @inline(never)
    private mutating func emitTemplateStringCase(
        _ node: ExprID,
        _ dst: RegisterID?,
        in context: inout GeneratorContext
    ) -> RegisterID? {
        guard case .templateString(let templateString) = arena[node].kind else {
            preconditionFailure("the dispatcher matched another kind")
        }
        return emitTemplateStringBytecode(templateString, dst, in: &context)
    }

    @inline(never)
    private mutating func emitTemplateLiteralCase(
        _ node: ExprID,
        _ dst: RegisterID?,
        in context: inout GeneratorContext
    ) -> RegisterID? {
        guard case .templateLiteral(let templateLiteral) = arena[node].kind else {
            preconditionFailure("the dispatcher matched another kind")
        }
        return emitTemplateLiteralBytecode(templateLiteral, dst, in: &context)
    }

    @inline(never)
    private mutating func emitTaggedTemplateCase(
        _ node: ExprID,
        _ dst: RegisterID?,
        in context: inout GeneratorContext
    ) -> RegisterID? {
        guard case .taggedTemplate(let taggedTemplate) = arena[node].kind else {
            preconditionFailure("the dispatcher matched another kind")
        }
        return emitTaggedTemplateBytecode(node, taggedTemplate, dst, in: &context)
    }

    @inline(never)
    private mutating func emitRegExpCase(
        _ node: ExprID,
        _ dst: RegisterID?,
        in context: inout GeneratorContext
    ) -> RegisterID? {
        guard case .regExp(let regExp) = arena[node].kind else {
            preconditionFailure("the dispatcher matched another kind")
        }
        return emitRegExpBytecode(regExp, dst, in: &context)
    }

    @inline(never)
    private mutating func emitImportCase(
        _ node: ExprID,
        _ dst: RegisterID?,
        in context: inout GeneratorContext
    ) -> RegisterID? {
        guard case .import(let importNode) = arena[node].kind else {
            preconditionFailure("the dispatcher matched another kind")
        }
        return emitImportBytecode(importNode, dst, in: &context)
    }

    @inline(never)
    private mutating func emitImportMetaCase(
        _ node: ExprID,
        _ dst: RegisterID?,
        in context: inout GeneratorContext
    ) -> RegisterID? {
        guard case .importMeta(let expression) = arena[node].kind else {
            preconditionFailure("the dispatcher matched another kind")
        }
        return emitImportMetaBytecode(expression, dst, in: &context)
    }

    @inline(never)
    private mutating func emitResolveCase(
        _ node: ExprID,
        _ dst: RegisterID?,
        in context: inout GeneratorContext
    ) -> RegisterID? {
        guard case .resolve(let resolve) = arena[node].kind else {
            preconditionFailure("the dispatcher matched another kind")
        }
        return emitResolveBytecode(node, resolve, dst, in: &context)
    }

    @inline(never)
    private mutating func emitArrayCase(
        _ node: ExprID,
        _ dst: RegisterID?,
        in context: inout GeneratorContext
    ) -> RegisterID? {
        guard case .array(let array) = arena[node].kind else {
            preconditionFailure("the dispatcher matched another kind")
        }
        return emitArrayBytecode(array, dst, in: &context)
    }

    @inline(never)
    private mutating func emitObjectLiteralCase(
        _ node: ExprID,
        _ dst: RegisterID?,
        in context: inout GeneratorContext
    ) -> RegisterID? {
        guard case .objectLiteral(let list) = arena[node].kind else {
            preconditionFailure("the dispatcher matched another kind")
        }
        return emitObjectLiteralBytecode(node, list: list, dst, in: &context)
    }

    @inline(never)
    private mutating func emitBracketAccessorCase(
        _ node: ExprID,
        _ dst: RegisterID?,
        in context: inout GeneratorContext
    ) -> RegisterID? {
        guard case .bracketAccessor(let bracket) = arena[node].kind else {
            preconditionFailure("the dispatcher matched another kind")
        }
        return emitBracketAccessorBytecode(bracket, dst, in: &context)
    }

    @inline(never)
    private mutating func emitDotAccessorCase(
        _ node: ExprID,
        _ dst: RegisterID?,
        in context: inout GeneratorContext
    ) -> RegisterID? {
        guard case .dotAccessor(let dot) = arena[node].kind else {
            preconditionFailure("the dispatcher matched another kind")
        }
        return emitDotAccessorBytecode(node, dot, dst, in: &context)
    }

    @inline(never)
    private mutating func emitObjectSpreadCase(
        _ node: ExprID,
        _ dst: RegisterID?,
        in context: inout GeneratorContext
    ) -> RegisterID? {
        guard case .objectSpread(let spread) = arena[node].kind else {
            preconditionFailure("the dispatcher matched another kind")
        }
        return emitObjectSpreadBytecode(spread, dst, in: &context)
    }

    @inline(never)
    private mutating func emitArgumentListCase(
        _ node: ExprID,
        _ dst: RegisterID?,
        in context: inout GeneratorContext
    ) -> RegisterID? {
        guard case .argumentList(let argument) = arena[node].kind else {
            preconditionFailure("the dispatcher matched another kind")
        }
        return emitNode(dst, argument.expr, in: &context)
    }

    @inline(never)
    private mutating func emitNewCase(
        _ node: ExprID,
        _ dst: RegisterID?,
        in context: inout GeneratorContext
    ) -> RegisterID? {
        guard case .new(let newExpression) = arena[node].kind else {
            preconditionFailure("the dispatcher matched another kind")
        }
        return emitNewBytecode(newExpression, dst, in: &context)
    }

    @inline(never)
    private mutating func emitEvalFunctionCallCase(
        _ node: ExprID,
        _ dst: RegisterID?,
        in context: inout GeneratorContext
    ) -> RegisterID? {
        guard case .evalFunctionCall(let call) = arena[node].kind else {
            preconditionFailure("the dispatcher matched another kind")
        }
        return emitEvalFunctionCallBytecode(call, dst, in: &context)
    }

    @inline(never)
    private mutating func emitFunctionCallValueCase(
        _ node: ExprID,
        _ dst: RegisterID?,
        in context: inout GeneratorContext
    ) -> RegisterID? {
        guard case .functionCallValue(let call) = arena[node].kind else {
            preconditionFailure("the dispatcher matched another kind")
        }
        return emitFunctionCallValueBytecode(call, dst, in: &context)
    }

    @inline(never)
    private mutating func emitStaticBlockFunctionCallCase(
        _ node: ExprID,
        _ dst: RegisterID?,
        in context: inout GeneratorContext
    ) -> RegisterID? {
        guard case .staticBlockFunctionCall(let call) = arena[node].kind else {
            preconditionFailure("the dispatcher matched another kind")
        }
        return emitStaticBlockFunctionCallBytecode(call, dst, in: &context)
    }

    @inline(never)
    private mutating func emitFunctionCallResolveCase(
        _ node: ExprID,
        _ dst: RegisterID?,
        in context: inout GeneratorContext
    ) -> RegisterID? {
        guard case .functionCallResolve(let call) = arena[node].kind else {
            preconditionFailure("the dispatcher matched another kind")
        }
        return emitFunctionCallResolveBytecode(call, dst, in: &context)
    }

    @inline(never)
    private mutating func emitFunctionCallBracketCase(
        _ node: ExprID,
        _ dst: RegisterID?,
        in context: inout GeneratorContext
    ) -> RegisterID? {
        guard case .functionCallBracket(let call) = arena[node].kind else {
            preconditionFailure("the dispatcher matched another kind")
        }
        return emitFunctionCallBracketBytecode(call, dst, in: &context)
    }

    @inline(never)
    private mutating func emitFunctionCallDotCase(
        _ node: ExprID,
        _ dst: RegisterID?,
        in context: inout GeneratorContext
    ) -> RegisterID? {
        guard case .functionCallDot(let call) = arena[node].kind else {
            preconditionFailure("the dispatcher matched another kind")
        }
        return emitFunctionCallDotBytecode(node, call, dst, in: &context)
    }

    @inline(never)
    private mutating func emitCallFunctionCallDotCase(
        _ node: ExprID,
        _ dst: RegisterID?,
        in context: inout GeneratorContext
    ) -> RegisterID? {
        guard case .callFunctionCallDot(let call, let distanceToInnermostCallOrApply) = arena[node].kind else {
            preconditionFailure("the dispatcher matched another kind")
        }
        return emitCallFunctionCallDotBytecode(call, distanceToInnermostCallOrApply, dst, in: &context)
    }

    @inline(never)
    private mutating func emitApplyFunctionCallDotCase(
        _ node: ExprID,
        _ dst: RegisterID?,
        in context: inout GeneratorContext
    ) -> RegisterID? {
        guard case .applyFunctionCallDot(let call, let distanceToInnermostCallOrApply) = arena[node].kind else {
            preconditionFailure("the dispatcher matched another kind")
        }
        return emitApplyFunctionCallDotBytecode(call, distanceToInnermostCallOrApply, dst, in: &context)
    }

    @inline(never)
    private mutating func emitHasOwnPropertyFunctionCallDotCase(
        _ node: ExprID,
        _ dst: RegisterID?,
        in context: inout GeneratorContext
    ) -> RegisterID? {
        guard case .hasOwnPropertyFunctionCallDot(let call) = arena[node].kind else {
            preconditionFailure("the dispatcher matched another kind")
        }
        return emitHasOwnPropertyFunctionCallDotBytecode(call, dst, in: &context)
    }

    @inline(never)
    private mutating func emitReflectConstructFunctionCallDotCase(
        _ node: ExprID,
        _ dst: RegisterID?,
        in context: inout GeneratorContext
    ) -> RegisterID? {
        guard case .reflectConstructFunctionCallDot(let call) = arena[node].kind else {
            preconditionFailure("the dispatcher matched another kind")
        }
        return emitReflectConstructFunctionCallDotBytecode(call, dst, in: &context)
    }

    @inline(never)
    private mutating func emitOptionalChainCase(
        _ node: ExprID,
        _ dst: RegisterID?,
        in context: inout GeneratorContext
    ) -> RegisterID? {
        guard case .optionalChain(let optionalChain) = arena[node].kind else {
            preconditionFailure("the dispatcher matched another kind")
        }
        return emitOptionalChainBytecode(optionalChain, dst, in: &context)
    }

    @inline(never)
    private mutating func emitBytecodeIntrinsicCase(
        _ node: ExprID,
        _ dst: RegisterID?,
        in context: inout GeneratorContext
    ) -> RegisterID? {
        guard case .bytecodeIntrinsic(let intrinsic) = arena[node].kind else {
            preconditionFailure("the dispatcher matched another kind")
        }
        return emitBytecode(intrinsic, dst, in: &context)
    }

    @inline(never)
    private mutating func emitEmptyVarCase(
        _ node: ExprID,
        _ dst: RegisterID?,
        in context: inout GeneratorContext
    ) -> RegisterID? {
        guard case .emptyVar(let name) = arena[node].kind else {
            preconditionFailure("the dispatcher matched another kind")
        }
        return emitEmptyVarExpressionBytecode(node, name, in: &context)
    }

    @inline(never)
    private mutating func emitEmptyLetCase(
        _ node: ExprID,
        _ dst: RegisterID?,
        in context: inout GeneratorContext
    ) -> RegisterID? {
        guard case .emptyLet(let name) = arena[node].kind else {
            preconditionFailure("the dispatcher matched another kind")
        }
        return emitEmptyLetExpressionBytecode(node, name, in: &context)
    }

    @inline(never)
    private mutating func emitYieldCase(
        _ node: ExprID,
        _ dst: RegisterID?,
        in context: inout GeneratorContext
    ) -> RegisterID? {
        guard case .yield(let yield) = arena[node].kind else {
            preconditionFailure("the dispatcher matched another kind")
        }
        return emitYieldExpressionBytecode(yield, dst, in: &context)
    }

    @inline(never)
    private mutating func emitAwaitCase(
        _ node: ExprID,
        _ dst: RegisterID?,
        in context: inout GeneratorContext
    ) -> RegisterID? {
        guard case .await(let awaitNode) = arena[node].kind else {
            preconditionFailure("the dispatcher matched another kind")
        }
        return emitAwaitExpressionBytecode(node, awaitNode, dst, in: &context)
    }

    // ExpressionNode::emitBytecodeInConditionContext, the form every node without its own uses.
    mutating func emitExpressionBytecodeInConditionContext(
        _ node: ExprID,
        trueTarget: Label,
        falseTarget: Label,
        fallThroughMode: JSC.FallThroughMode,
        in context: inout GeneratorContext
    ) {
        let result = requiredRegister(emitNode(node, in: &context))
        if fallThroughMode == JSC.FallThroughMeansTrue {
            emitJumpIfFalse(result, falseTarget, in: &context)
        } else {
            emitJumpIfTrue(result, trueTarget, in: &context)
        }
    }

    // ExpressionNode::isPure: constants, and resolves of stack variables.
    mutating func isPure(_ node: ExprID, in context: inout GeneratorContext) -> Bool {
        switch arena[node].kind {
        case .null, .boolean, .number, .string, .bigInt:
            return true
        case .resolve(let resolve):
            return variable(identifier(resolve.identifier, in: &context), in: &context).offset.isStack()
        default:
            return false
        }
    }

    mutating func getFromScopeCanThrow(_ resolve: ResolveNode, in context: inout GeneratorContext) -> Bool {
        let variable = variable(identifier(resolve.identifier, in: &context), in: &context)
        if variable.offset.isStack() || variable.offset.isScope() {
            return !needsTDZCheck(variable, in: &context)
        }
        return true
    }
}

// MARK: Registers held as the C++'s RefPtr locals

extension BytecodeGenerator {
    // A RefPtr<RegisterID> taking its reference: pair with `release` where the C++'s goes out of scope.
    @discardableResult
    fileprivate mutating func retain(_ register: RegisterID?) -> RegisterID? {
        if let register {
            scratch.registers.retainUse(register)
        }
        return register
    }

    fileprivate mutating func release(_ register: RegisterID?) {
        if let register {
            scratch.registers.releaseUse(register)
        }
    }

    // A RegisterID* the C++ dereferences; null there is a null dereference.
    fileprivate func requiredRegister(_ register: RegisterID?) -> RegisterID {
        guard let register else {
            preconditionFailure("a null register where the C++ dereferences one")
        }
        return register
    }

    @discardableResult
    fileprivate mutating func emitLoadUndefined(_ dst: RegisterID?, in context: inout GeneratorContext) -> RegisterID? {
        emitLoad(dst, GeneratorContext.encodedUndefined(), in: &context)
    }

    fileprivate func identifierLength(_ identifier: JSC.Identifier) -> Int32 {
        Int32(identifier.length())
    }
}

extension JSC.JSTextPosition {
    // JSTextPosition's operator+(int).
    fileprivate static func + (position: JSC.JSTextPosition, adjustment: Int32) -> JSC.JSTextPosition {
        JSC.JSTextPosition(position.offset + adjustment)
    }
}

// MARK: Literals

extension BytecodeGenerator {
    // ConstantNode::jsValue: an empty value when a string or BigInt is too large to allocate.
    mutating func constantValue(_ node: ExprID, in context: inout GeneratorContext) -> JSC.JSGenValue {
        switch arena[node].kind {
        case .null:
            return GeneratorContext.encodedNull()
        case .boolean(let value):
            return GeneratorContext.encodedBoolean(value)
        case .number(let number):
            return GeneratorContext.encodedNumber(number.value)
        case .string(let value):
            return addStringConstant(identifier(value, in: &context), in: &context)
        case .bigInt(let bigInt):
            return addBigIntConstant(identifier(bigInt.value, in: &context), radix: bigInt.radix, sign: bigInt.sign, in: &context)
        default:
            preconditionFailure("not a constant node")
        }
    }

    mutating func emitConstantBytecodeInConditionContext(
        _ node: ExprID,
        trueTarget: Label,
        falseTarget: Label,
        fallThroughMode: JSC.FallThroughMode,
        in context: inout GeneratorContext
    ) {
        var value = WTF.TriState.Indeterminate
        let constant = constantValue(node, in: &context)
        if !constant.isEmpty() {
            value = context.pureToBoolean(constant)
        }

        if arena[node].needsDebugHook {
            if value != .Indeterminate {
                emitDebugHook(node, in: &context)
            }
        }

        if value == .Indeterminate {
            emitExpressionBytecodeInConditionContext(
                node,
                trueTarget: trueTarget,
                falseTarget: falseTarget,
                fallThroughMode: fallThroughMode,
                in: &context
            )
        } else if value == .True && fallThroughMode == JSC.FallThroughMeansFalse {
            emitJump(trueTarget, in: &context)
        } else if value == .False && fallThroughMode == JSC.FallThroughMeansTrue {
            emitJump(falseTarget, in: &context)
        }

        // All other cases are unconditional fall-throughs, like "if (true)".
    }

    @inline(never)
    fileprivate mutating func emitConstantBytecode(
        _ node: ExprID,
        _ dst: RegisterID?,
        in context: inout GeneratorContext
    ) -> RegisterID? {
        if dst == ignoredResult {
            return nil
        }
        let constant = constantValue(node, in: &context)
        if constant.isEmpty() {
            // This can happen if we try to parse a string or BigInt so enormous that we OOM.
            return emitThrowExpressionTooDeepException(in: &context)
        }
        return emitLoad(dst, constant, in: &context)
    }

    fileprivate mutating func emitNumberBytecode(
        _ number: NumberNode,
        _ dst: RegisterID?,
        in context: inout GeneratorContext
    ) -> RegisterID? {
        if dst == ignoredResult {
            return nil
        }
        return emitLoad(dst, GeneratorContext.encodedNumber(number.value), number.isIntegerNode ? .Integer : .Double, in: &context)
    }

    fileprivate mutating func emitRegExpBytecode(
        _ regExp: RegExpNode,
        _ dst: RegisterID?,
        in context: inout GeneratorContext
    ) -> RegisterID? {
        if dst == ignoredResult {
            return nil
        }

        let pattern = identifier(regExp.pattern, in: &context)
        let flags = identifier(regExp.flags, in: &context)
        var message = JSC.Identifier()
        if let regExp = Optional(fromCxx: context.makeRegExp(pattern, flags, &message)) {
            return emitNewRegExp(finalDestination(dst, in: &context), regExp, in: &context)
        }

        emitThrowStaticError(.SyntaxError, message: message, in: &context)
        return emitLoadUndefined(finalDestination(dst, in: &context), in: &context)
    }

    fileprivate mutating func emitTemplateStringBytecode(
        _ templateString: TemplateStringNode,
        _ dst: RegisterID?,
        in context: inout GeneratorContext
    ) -> RegisterID? {
        if dst == ignoredResult {
            return nil
        }
        guard let cooked = templateString.cooked else {
            preconditionFailure("a template literal's strings are cooked")
        }
        return emitLoad(dst, addStringConstant(identifier(cooked, in: &context), in: &context), in: &context)
    }

    fileprivate func templateStringIsEmpty(_ string: ExprID, in context: inout GeneratorContext) -> Bool {
        guard case .templateString(let templateString) = arena[string].kind, let cooked = templateString.cooked else {
            preconditionFailure("a template literal's strings are cooked")
        }
        return identifier(cooked, in: &context).isEmpty()
    }

    fileprivate mutating func emitTemplateLiteralBytecode(
        _ templateLiteral: TemplateLiteralNode,
        _ dst: RegisterID?,
        in context: inout GeneratorContext
    ) -> RegisterID? {
        guard let firstExpression = templateLiteral.templateExpressions else {
            let templateString = arena[templateLiteral.templateStrings]
            assert(
                templateString.next == nil,
                "Only one template element exists because there's no expression in a given template literal."
            )
            return emitNode(dst, templateString.value, in: &context)
        }

        var temporaryRegisters: [RegisterID] = []
        defer {
            for register in temporaryRegisters {
                scratch.registers.releaseUse(register)
            }
        }
        func appendTemporary(_ generator: inout BytecodeGenerator, in context: inout GeneratorContext) -> RegisterID {
            let register = generator.newTemporary(in: &context)
            generator.scratch.registers.retainUse(register)
            temporaryRegisters.append(register)
            return register
        }

        var templateString: ExpressionListID? = templateLiteral.templateStrings
        var templateExpression: ExpressionListID? = firstExpression
        while let expression = templateExpression, let string = templateString {
            // Evaluate TemplateString.
            if !templateStringIsEmpty(arena[string].value, in: &context) {
                let register = appendTemporary(&self, in: &context)
                emitNode(register, arena[string].value, in: &context)
            }

            // Evaluate Expression.
            let register = appendTemporary(&self, in: &context)
            emitNode(register, arena[expression].value, in: &context)
            emitToString(register, register, in: &context)

            templateExpression = arena[expression].next
            templateString = arena[string].next
        }

        // Evaluate tail TemplateString.
        guard let tail = templateString else {
            preconditionFailure("a template literal ends with a string")
        }
        if !templateStringIsEmpty(arena[tail].value, in: &context) {
            let register = appendTemporary(&self, in: &context)
            emitNode(register, arena[tail].value, in: &context)
        }

        let first = temporaryRegisters[0]
        if temporaryRegisters.count == 1 {
            return move(finalDestination(dst, first, in: &context), first, in: &context)
        }

        return emitStrcat(finalDestination(dst, first, in: &context), first, count: Int32(temporaryRegisters.count), in: &context)
    }

    fileprivate mutating func emitTaggedTemplateBytecode(
        _ node: ExprID,
        _ taggedTemplate: TaggedTemplateNode,
        _ dst: RegisterID?,
        in context: inout GeneratorContext
    ) -> RegisterID? {
        var expectedFunction = ExpectedFunction.noExpectedFunction
        var tag: RegisterID?
        var base: RegisterID?
        defer {
            release(tag)
            release(base)
        }
        // RefPtr assignment: the new value's reference is taken before the old one's is dropped.
        func assign(_ slot: inout RegisterID?, _ value: RegisterID?, _ generator: inout BytecodeGenerator) {
            generator.retain(value)
            generator.release(slot)
            slot = value
        }

        let tagNode = arena[taggedTemplate.tag]
        if case .optionalChain(let optionalChain) = tagNode.kind, arena[optionalChain.expr].isLocation {
            assign(&tag, newTemporary(in: &context), &self)
            assign(&base, newTemporary(in: &context), &self)
            emitOptionalChainCallee(optionalChain, function: requiredRegister(tag), thisRegister: requiredRegister(base), in: &context)
        } else if !tagNode.isLocation {
            assign(&tag, newTemporary(in: &context), &self)
            assign(&tag, emitNode(tag, taggedTemplate.tag, in: &context), &self)
        } else if case .resolve(let resolve) = tagNode.kind {
            let name = identifier(resolve.identifier, in: &context)
            expectedFunction = expectedFunctionForIdentifier(name, in: &context)

            let variable = variable(name, in: &context)
            if let local = variable.local {
                emitTDZCheckIfNecessary(variable, local, nil, in: &context)
                assign(&tag, move(newTemporary(in: &context), local, in: &context), &self)
            } else {
                assign(&tag, newTemporary(in: &context), &self)
                assign(&base, newTemporary(in: &context), &self)

                let exceptionData = taggedTemplate.exceptionData
                let newDivot = exceptionData.divotStart + identifierLength(name)
                emitExpressionInfo(divot: newDivot, divotStart: exceptionData.divotStart, divotEnd: newDivot, in: &context)
                move(base, requiredRegister(emitResolveScope(base, variable, in: &context)), in: &context)
                emitGetFromScope(requiredRegister(tag), scope: base, variable, JSC.ThrowIfNotFound, in: &context)
                emitTDZCheckIfNecessary(variable, tag, nil, in: &context)
            }
        } else if case .bracketAccessor(let bracket) = tagNode.kind {
            assign(&base, newTemporary(in: &context), &self)
            assign(&base, emitNode(base, bracket.base, in: &context), &self)
            let property = retain(emitNodeForProperty(bracket.subscript, in: &context))
            defer { release(property) }
            if arena[bracket.base].isSuperNode {
                let thisValue = retain(ensureThis(in: &context))
                assign(
                    &tag,
                    emitGetByVal(
                        newTemporary(in: &context),
                        base: requiredRegister(base),
                        thisValue: requiredRegister(thisValue),
                        property: requiredRegister(property),
                        in: &context
                    ),
                    &self
                )
                // WTF::move: base takes thisValue's reference.
                release(base)
                base = thisValue
            } else {
                assign(
                    &tag,
                    emitGetByVal(
                        newTemporary(in: &context),
                        base: requiredRegister(base),
                        property: requiredRegister(property),
                        in: &context
                    ),
                    &self
                )
            }
        } else {
            guard case .dotAccessor(let dot) = tagNode.kind else {
                preconditionFailure("a location is a resolve, a bracket accessor or a dot accessor")
            }
            assign(&tag, newTemporary(in: &context), &self)
            assign(&base, newTemporary(in: &context), &self)
            assign(&base, emitNode(base, dot.base, in: &context), &self)
            var thisValue: RegisterID?
            assign(
                &tag,
                emitGetPropertyValue(
                    dot,
                    at: arena[taggedTemplate.tag].position,
                    requiredRegister(tag),
                    base: requiredRegister(base),
                    thisValue: &thisValue,
                    in: &context
                ),
                &self
            )
            if let thisValue {
                // WTF::move: base takes thisValue's reference.
                release(base)
                base = thisValue
            }
        }

        let templateObject = retain(emitGetTemplateObject(nil, node, in: &context))
        defer { release(templateObject) }

        guard case .templateLiteral(let templateLiteral) = arena[taggedTemplate.templateLiteral].kind else {
            preconditionFailure("a tagged template holds a template literal")
        }
        var expressionsCount: UInt32 = 0
        var templateExpression = templateLiteral.templateExpressions
        while let expression = templateExpression {
            expressionsCount += 1
            templateExpression = arena[expression].next
        }

        var callArguments = CallArguments(&self, nil, additionalArguments: 1 + expressionsCount, in: &context)
        if let base {
            move(callArguments.thisRegister, base, in: &context)
        } else {
            emitLoadUndefined(callArguments.thisRegister, in: &context)
        }

        var argumentIndex = 0
        move(callArguments.argumentRegister(argumentIndex), requiredRegister(templateObject), in: &context)
        argumentIndex += 1
        templateExpression = templateLiteral.templateExpressions
        while let expression = templateExpression {
            emitNode(callArguments.argumentRegister(argumentIndex), arena[expression].value, in: &context)
            argumentIndex += 1
            templateExpression = arena[expression].next
        }

        let exceptionData = taggedTemplate.exceptionData
        let result = emitCallInTailPosition(
            finalDestination(dst, tag, in: &context),
            requiredRegister(tag),
            expectedFunction,
            &callArguments,
            divot: exceptionData.divot,
            divotStart: exceptionData.divotStart,
            divotEnd: exceptionData.divotEnd,
            .yes,
            in: &context
        )
        callArguments.release(in: &self)
        return result
    }

    fileprivate mutating func emitArrayBytecode(_ array: ArrayNode, _ dst: RegisterID?, in context: inout GeneratorContext) -> RegisterID? {
        var hadVariableExpression = false
        var allDenseStrings = true
        var length: UInt32 = 0

        var constants: [JSC.JSGenValue] = []

        var recommendedIndexingType = JSC.ArrayWithUndecided
        var firstPutElement = array.elements
        while let element = firstPutElement {
            if arena[element].elision != 0 {
                break
            }
            let value = arena[element].value
            if arena[value].isConstant {
                let constant = constantValue(value, in: &context)
                if constant.isEmpty() {
                    hadVariableExpression = true
                } else {
                    recommendedIndexingType = context.leastUpperBoundOfIndexingTypeAndValue(recommendedIndexingType, constant)
                    if !context.isAtomString(constant) {
                        allDenseStrings = false
                    }
                    if !hadVariableExpression {
                        constants.append(constant)
                    }
                }
            } else {
                if arena[value].isSpreadExpression {
                    break
                }
                hadVariableExpression = true
            }

            length += 1
            firstPutElement = arena[element].next
        }
        if hadVariableExpression {
            allDenseStrings = false
        }

        func newArray(
            _ generator: inout BytecodeGenerator,
            _ dst: RegisterID,
            _ elements: ElementID?,
            _ length: UInt32,
            in context: inout GeneratorContext
        ) -> RegisterID {
            if length != 0 && !hadVariableExpression {
                recommendedIndexingType |= JSC.CopyOnWrite
                assert(elements == array.elements)
                assert(constants.count == Int(length))
                for constant in constants {
                    context.constantArrayAppend(constant)
                }
                let constantArray = context.takeConstantArrayAsConstant(recommendedIndexingType, allDenseStrings)
                return generator.emitNewArrayBuffer(
                    dst,
                    constantArray: constantArray,
                    recommendedIndexingType: recommendedIndexingType,
                    in: &context
                )
            }
            return generator.emitNewArray(dst, elements, length: length, recommendedIndexingType: recommendedIndexingType, in: &context)
        }

        if firstPutElement == nil && array.elision == 0 {
            return newArray(&self, finalDestination(dst, in: &context), array.elements, length, in: &context)
        }

        if array.elements == nil {
            let elision = requiredRegister(emitLoad(nil, GeneratorContext.encodedNumber(array.elision), in: &context))
            return emitNewArrayWithSize(finalDestination(dst, in: &context), length: elision, in: &context)
        }

        allDenseStrings = false

        if let element = firstPutElement, arena[arena[element].value].isSpreadExpression {
            if !hasElision(array) {
                return emitNewArrayWithSpread(finalDestination(dst, in: &context), array.elements, in: &context)
            }
        }

        let arrayRegister = newArray(&self, tempDestination(dst, in: &context), array.elements, length, in: &context)
        scratch.registers.retainUse(arrayRegister)
        defer { scratch.registers.releaseUse(arrayRegister) }
        var n = firstPutElement
        while let element = n {
            if arena[arena[element].value].isSpreadExpression {
                break
            }
            let value = retain(emitNode(arena[element].value, in: &context))
            defer { release(value) }
            length &+= UInt32(bitPattern: arena[element].elision)

            let index = retain(emitLoad(nil, GeneratorContext.encodedNumber(length), in: &context))
            defer { release(index) }
            length &+= 1
            emitDirectPutByVal(arrayRegister, property: requiredRegister(index), value: requiredRegister(value), in: &context)
            n = arena[element].next
        }

        guard n != nil else {
            if array.elision != 0 {
                let value = requiredRegister(
                    emitLoad(nil, GeneratorContext.encodedNumber(UInt32(bitPattern: array.elision) &+ length), in: &context)
                )
                emitPutById(arrayRegister, property: context.commonIdentifier(.Length), value: value, in: &context)
            }

            return move(dst, arrayRegister, in: &context)
        }

        let index = requiredRegister(emitLoad(newTemporary(in: &context), GeneratorContext.encodedNumber(length), in: &context))
        scratch.registers.retainUse(index)
        defer { scratch.registers.releaseUse(index) }
        let int32Operands = JSC.OperandTypes(JSC.ResultType.numberTypeIsInt32(), JSC.ResultType.numberTypeIsInt32())
        while let element = n {
            let elision = arena[element].elision
            if elision != 0 {
                let elisionRegister = requiredRegister(emitLoad(nil, GeneratorContext.encodedNumber(elision), in: &context))
                emitBinaryOp(OpAdd.opcodeID, dst: index, index, elisionRegister, int32Operands, in: &context)
            }
            let value = arena[element].value
            if case .spread(let spread) = arena[value].kind {
                emitEnumeration(spread.exceptionData, subject: spread.expression, in: &context) { generator, context, value in
                    generator.emitDirectPutByVal(arrayRegister, property: index, value: value, in: &context)
                    generator.emitInc(index, in: &context)
                }
            } else {
                emitDirectPutByVal(arrayRegister, property: index, value: requiredRegister(emitNode(value, in: &context)), in: &context)
                emitInc(index, in: &context)
            }
            n = arena[element].next
        }

        if array.elision != 0 {
            let elisionRegister = requiredRegister(emitLoad(nil, GeneratorContext.encodedNumber(array.elision), in: &context))
            emitBinaryOp(OpAdd.opcodeID, dst: index, index, elisionRegister, int32Operands, in: &context)
            emitPutById(arrayRegister, property: context.commonIdentifier(.Length), value: index, in: &context)
        }
        return move(dst, arrayRegister, in: &context)
    }

    func hasElision(_ array: ArrayNode) -> Bool {
        if array.elision != 0 {
            return true
        }
        var node = array.elements
        while let element = node {
            if arena[element].elision != 0 {
                return true
            }
            node = arena[element].next
        }
        return false
    }

    func isSimpleArray(_ array: ArrayNode) -> Bool {
        if array.elision != 0 {
            return false
        }
        var node = array.elements
        while let element = node {
            if arena[element].elision != 0 {
                return false
            }
            if arena[arena[element].value].isSpreadExpression {
                return false
            }
            node = arena[element].next
        }
        return true
    }

    // Calls the link-time constant `function` with `source` as this: @cloneObject's call, into tempDestination(dst).
    // The C++ evaluates tempDestination(dst) as an argument of emitCall, after the callee, the source and the
    // arguments have their registers, so the destination is taken here, at the same point.
    fileprivate mutating func emitCloneObject(
        _ node: ExprID,
        _ dst: RegisterID?,
        source: ExprID,
        in context: inout GeneratorContext
    ) -> RegisterID {
        let function = retain(moveLinkTimeConstant(nil, .cloneObject, in: &context))
        defer { release(function) }
        let src = retain(emitNode(source, in: &context))
        defer { release(src) }
        var arguments = CallArguments(&self, nil, additionalArguments: 0, in: &context)
        move(arguments.thisRegister, requiredRegister(src), in: &context)
        let position = arena[node].position
        let result = emitCall(
            tempDestination(dst, in: &context),
            requiredRegister(function),
            .noExpectedFunction,
            &arguments,
            divot: position,
            divotStart: position,
            divotEnd: position,
            .no,
            in: &context
        )
        arguments.release(in: &self)
        return result
    }

    fileprivate func spreadSource(_ propertyList: ExprID) -> ExprID {
        guard case .propertyList(let list) = arena[propertyList].kind, let assign = arena[list.node].assign,
            case .objectSpread(let spread) = arena[assign].kind
        else {
            preconditionFailure("a spread property holds an object spread")
        }
        return spread.expression
    }

    fileprivate mutating func emitObjectLiteralBytecode(
        _ node: ExprID,
        list: ExprID?,
        _ dst: RegisterID?,
        in context: inout GeneratorContext
    ) -> RegisterID? {
        guard var propertyList = list else {
            if dst == ignoredResult {
                return nil
            }
            return emitNewObject(finalDestination(dst, in: &context), in: &context)
        }

        var newObject: RegisterID?
        defer { release(newObject) }
        guard case .propertyList(let first) = arena[propertyList].kind else {
            preconditionFailure("an object literal holds a property list")
        }
        if arena[first.node].type.contains(.spread) {
            // Only one element and it is spread.
            guard let rest = first.next else {
                let function = retain(moveLinkTimeConstant(nil, .cloneObject, in: &context))
                defer { release(function) }
                let src = retain(emitNode(spreadSource(propertyList), in: &context))
                defer { release(src) }
                var arguments = CallArguments(&self, nil, additionalArguments: 0, in: &context)
                move(arguments.thisRegister, requiredRegister(src), in: &context)
                let position = arena[node].position
                let result = emitCall(
                    finalDestination(dst, function, in: &context),
                    requiredRegister(function),
                    .noExpectedFunction,
                    &arguments,
                    divot: position,
                    divotStart: position,
                    divotEnd: position,
                    .no,
                    in: &context
                )
                arguments.release(in: &self)
                return result
            }

            var foundNonConstant = false
            var p: ExprID? = rest
            while let current = p {
                guard case .propertyList(let item) = arena[current].kind else {
                    preconditionFailure("a property list holds property list nodes")
                }
                p = item.next
                let type = arena[item.node].type
                if type.contains(.constant) || type.contains(.computed) || type.contains(.spread) {
                    continue
                }
                foundNonConstant = true
                break
            }

            // All properties are simple constants, and the first property is spread.
            // Let's first clone an object and materialize the rest.
            if !foundNonConstant {
                newObject = retain(
                    emitCloneObject(node, dst, source: spreadSource(propertyList), in: &context)
                )
                propertyList = rest
            }
        }

        if newObject == nil {
            newObject = retain(emitNewObject(tempDestination(dst, in: &context), in: &context))
        }
        emitNode(newObject, propertyList, in: &context)
        return move(dst, requiredRegister(newObject), in: &context)
    }

    fileprivate mutating func emitObjectSpreadBytecode(
        _ spread: SpreadExpressionNode,
        _ dst: RegisterID?,
        in context: inout GeneratorContext
    ) -> RegisterID? {
        let src = newTemporary(in: &context)
        scratch.registers.retainUse(src)
        defer { scratch.registers.releaseUse(src) }
        emitNode(src, spread.expression, in: &context)
        let copyDataProperties = retain(moveLinkTimeConstant(nil, .copyDataProperties, in: &context))
        defer { release(copyDataProperties) }
        var arguments = CallArguments(&self, nil, additionalArguments: 1, in: &context)
        move(arguments.thisRegister, requiredRegister(dst), in: &context)
        move(arguments.argumentRegister(0), src, in: &context)

        // This must be non-tail-call because @copyDataProperties accesses caller-frame.
        emitCallIgnoreResult(
            newTemporary(in: &context),
            requiredRegister(copyDataProperties),
            .noExpectedFunction,
            &arguments,
            divot: spread.exceptionData.divot,
            divotStart: spread.exceptionData.divotStart,
            divotEnd: spread.exceptionData.divotEnd,
            .no,
            in: &context
        )
        arguments.release(in: &self)
        return dst
    }
}

// MARK: This, super, import and meta properties

extension BytecodeGenerator {
    fileprivate mutating func emitThisBytecode(_ node: ExprID, _ dst: RegisterID?, in context: inout GeneratorContext) -> RegisterID? {
        ensureThis(in: &context)
        if dst == ignoredResult {
            return nil
        }

        let result = move(dst, thisRegister, in: &context)
        let thisLength: Int32 = 4
        let position = arena[node].position
        emitProfileType(thisRegister, startDivot: position, endDivot: position + thisLength, in: &context)
        return result
    }

    mutating func emitHomeObjectForCallee(in context: inout GeneratorContext) -> RegisterID {
        let homeObjectPrivateName = context.commonIdentifier(.HomeObjectPrivateName)
        if (isDerivedClassContext || isDerivedConstructorContext) && parseMode != .ClassFieldInitializerMode {
            let derivedConstructor = emitLoadDerivedConstructorFromArrowFunctionLexicalEnvironment(in: &context)
            return emitGetById(newTemporary(in: &context), base: derivedConstructor, property: homeObjectPrivateName, in: &context)
        }

        let callee = calleeRegister
        return emitGetById(newTemporary(in: &context), base: callee, property: homeObjectPrivateName, in: &context)
    }

    fileprivate mutating func emitSuperBaseForCallee(in context: inout GeneratorContext) -> RegisterID {
        let homeObject = emitHomeObjectForCallee(in: &context)
        scratch.registers.retainUse(homeObject)
        defer { scratch.registers.releaseUse(homeObject) }
        return emitGetPrototypeOf(newTemporary(in: &context), value: homeObject, in: &context)
    }

    fileprivate mutating func emitGetSuperFunctionForConstruct(in context: inout GeneratorContext) -> RegisterID {
        if isDerivedConstructorContext {
            let derivedConstructor = emitLoadDerivedConstructorFromArrowFunctionLexicalEnvironment(in: &context)
            return emitGetPrototypeOf(newTemporary(in: &context), value: derivedConstructor, in: &context)
        }

        let callee = calleeRegister
        return emitGetPrototypeOf(newTemporary(in: &context), value: callee, in: &context)
    }

    @inline(never)
    fileprivate mutating func emitSuperBytecode(_ dst: RegisterID?, in context: inout GeneratorContext) -> RegisterID? {
        let result = emitSuperBaseForCallee(in: &context)
        return move(finalDestination(dst, in: &context), result, in: &context)
    }

    fileprivate mutating func emitImportBytecode(
        _ importNode: ImportNode,
        _ dst: RegisterID?,
        in context: inout GeneratorContext
    ) -> RegisterID? {
        let importModule = requiredRegister(moveLinkTimeConstant(nil, .importModule, in: &context))
        scratch.registers.retainUse(importModule)
        defer { scratch.registers.releaseUse(importModule) }
        let argumentCount: UInt32 = importNode.deferred ? 3 : (importNode.option != nil ? 2 : 1)
        var arguments = CallArguments(&self, nil, additionalArguments: argumentCount, in: &context)
        emitLoadUndefined(arguments.thisRegister, in: &context)
        emitNode(arguments.argumentRegister(0), importNode.expr, in: &context)
        if let option = importNode.option {
            emitNode(arguments.argumentRegister(1), option, in: &context)
        } else if importNode.deferred {
            emitLoadUndefined(arguments.argumentRegister(1), in: &context)
        }
        if importNode.deferred {
            emitLoad(arguments.argumentRegister(2), GeneratorContext.encodedBoolean(true), in: &context)
        }
        let exceptionData = importNode.exceptionData
        let result = emitCall(
            finalDestination(dst, importModule, in: &context),
            importModule,
            .noExpectedFunction,
            &arguments,
            divot: exceptionData.divot,
            divotStart: exceptionData.divotStart,
            divotEnd: exceptionData.divotEnd,
            .no,
            in: &context
        )
        arguments.release(in: &self)
        return result
    }

    fileprivate mutating func emitNewTargetBytecode(_ dst: RegisterID?, in context: inout GeneratorContext) -> RegisterID? {
        if dst == ignoredResult {
            return nil
        }

        return move(dst, newTarget, in: &context)
    }

    fileprivate mutating func emitImportMetaBytecode(
        _ expression: ExprID?,
        _ dst: RegisterID?,
        in context: inout GeneratorContext
    ) -> RegisterID? {
        emitNode(dst, requiredExpression(expression), in: &context)
    }

    fileprivate func requiredExpression(_ expression: ExprID?) -> ExprID {
        guard let expression else {
            preconditionFailure("a null node where the C++ dereferences one")
        }
        return expression
    }
}

// MARK: Resolve and property access

extension BytecodeGenerator {
    fileprivate mutating func emitResolveBytecode(
        _ node: ExprID,
        _ resolve: ResolveNode,
        _ dst: RegisterID?,
        in context: inout GeneratorContext
    ) -> RegisterID? {
        let name = identifier(resolve.identifier, in: &context)
        let variable = variable(name, in: &context)
        let divot = resolve.start + identifierLength(name)
        let position = arena[node].position
        if let local = variable.local {
            emitExpressionInfo(divot: divot, divotStart: resolve.start, divotEnd: divot, in: &context)
            emitTDZCheckIfNecessary(variable, local, nil, in: &context)
            if dst == ignoredResult {
                return nil
            }

            emitProfileType(local, variable, startDivot: position, endDivot: position + identifierLength(name), in: &context)
            return move(dst, local, in: &context)
        }

        emitExpressionInfo(divot: divot, divotStart: resolve.start, divotEnd: divot, in: &context)
        let scope = retain(emitResolveScope(dst, variable, in: &context))
        defer { release(scope) }
        let finalDest = finalDestination(dst, in: &context)
        if !needsTDZCheck(variable, in: &context) {
            emitGetFromScope(finalDest, scope: scope, variable, JSC.ThrowIfNotFound, in: &context)
        } else {
            let uncheckedResult = newTemporary(in: &context)
            scratch.registers.retainUse(uncheckedResult)
            emitGetFromScope(uncheckedResult, scope: scope, variable, JSC.ThrowIfNotFound, in: &context)
            emitTDZCheck(uncheckedResult, in: &context)
            move(finalDest, uncheckedResult, in: &context)
            scratch.registers.releaseUse(uncheckedResult)
        }
        emitProfileType(finalDest, variable, startDivot: position, endDivot: position + identifierLength(name), in: &context)
        return finalDest
    }

    // The string of a subscript that is a string literal but not an array index.
    mutating func nonIndexStringElement(_ element: ExprID, in context: inout GeneratorContext) -> JSC.Identifier? {
        guard case .string(let value) = arena[element].kind else {
            return nil
        }
        let name = identifier(value, in: &context)
        return Optional(fromCxx: context.parseIndex(name)) == nil ? name : nil
    }

    fileprivate mutating func emitBracketAccessorBytecode(
        _ bracket: BracketAccessorNode,
        _ dst: RegisterID?,
        in context: inout GeneratorContext
    ) -> RegisterID? {
        let exceptionData = bracket.exceptionData
        if arena[bracket.base].isSuperNode {
            let finalDest = finalDestination(dst, in: &context)
            scratch.registers.retainUse(finalDest)
            defer { scratch.registers.releaseUse(finalDest) }
            let thisValue = ensureThis(in: &context)
            scratch.registers.retainUse(thisValue)
            defer { scratch.registers.releaseUse(thisValue) }
            let superBase = emitSuperBaseForCallee(in: &context)
            scratch.registers.retainUse(superBase)
            defer { scratch.registers.releaseUse(superBase) }
            if let name = nonIndexStringElement(bracket.subscript, in: &context) {
                emitExpressionInfo(
                    divot: exceptionData.divot,
                    divotStart: exceptionData.divotStart,
                    divotEnd: exceptionData.divotEnd,
                    in: &context
                )
                _ = emitGetById(finalDest, base: superBase, thisValue: thisValue, property: name, in: &context)
            } else {
                let subscriptRegister = retain(emitNodeForProperty(bracket.subscript, in: &context))
                defer { release(subscriptRegister) }
                emitExpressionInfo(
                    divot: exceptionData.divot,
                    divotStart: exceptionData.divotStart,
                    divotEnd: exceptionData.divotEnd,
                    in: &context
                )
                _ = emitGetByVal(
                    finalDest,
                    base: superBase,
                    thisValue: thisValue,
                    property: requiredRegister(subscriptRegister),
                    in: &context
                )
            }
            emitProfileType(finalDest, startDivot: exceptionData.divotStart, endDivot: exceptionData.divotEnd, in: &context)
            return finalDest
        }

        let finalDest = finalDestination(dst, in: &context)
        scratch.registers.retainUse(finalDest)
        defer { scratch.registers.releaseUse(finalDest) }
        let subscriptName = nonIndexStringElement(bracket.subscript, in: &context)
        let base: RegisterID?
        if subscriptName != nil {
            base = retain(emitNode(bracket.base, in: &context))
        } else {
            let rightIsPure = isPure(bracket.subscript, in: &context)
            // emitNodeForLeftHandSide returns the register with the reference the release below drops.
            base = emitNodeForLeftHandSide(
                bracket.base,
                rightHasAssignments: bracket.subscriptHasAssignments,
                rightIsPure: rightIsPure,
                in: &context
            )
        }
        defer { release(base) }
        if arena[bracket.base].isOptionalChainBase {
            emitOptionalCheck(requiredRegister(base), in: &context)
        }
        let result: RegisterID
        if let name = subscriptName {
            emitExpressionInfo(
                divot: exceptionData.divot,
                divotStart: exceptionData.divotStart,
                divotEnd: exceptionData.divotEnd,
                in: &context
            )
            result = emitGetById(finalDest, base: requiredRegister(base), property: name, in: &context)
        } else {
            let property = requiredRegister(emitNodeForProperty(bracket.subscript, in: &context))
            emitExpressionInfo(
                divot: exceptionData.divot,
                divotStart: exceptionData.divotStart,
                divotEnd: exceptionData.divotEnd,
                in: &context
            )
            result = emitGetByVal(finalDest, base: requiredRegister(base), property: property, in: &context)
        }
        emitProfileType(finalDest, startDivot: exceptionData.divotStart, endDivot: exceptionData.divotEnd, in: &context)
        return result
    }

    fileprivate mutating func emitDotAccessorBytecode(
        _ node: ExprID,
        _ dot: DotAccessorNode,
        _ dst: RegisterID?,
        in context: inout GeneratorContext
    ) -> RegisterID? {
        let finalDest = finalDestination(dst, in: &context)
        scratch.registers.retainUse(finalDest)
        defer { scratch.registers.releaseUse(finalDest) }
        if shouldGetArgumentsDotLengthFast(node, in: &context) {
            return emitArgumentCount(finalDest, in: &context)
        }

        let base: RegisterID?
        if arena[dot.base].isSuperNode {
            base = retain(emitSuperBaseForCallee(in: &context))
        } else {
            base = retain(emitNode(dot.base, in: &context))
            if arena[dot.base].isOptionalChainBase {
                emitOptionalCheck(requiredRegister(base), in: &context)
            }
        }
        defer { release(base) }
        let exceptionData = dot.exceptionData
        emitExpressionInfo(divot: exceptionData.divot, divotStart: exceptionData.divotStart, divotEnd: exceptionData.divotEnd, in: &context)
        let result = emitGetPropertyValue(dot, at: arena[node].position, finalDest, base: requiredRegister(base), in: &context)
        emitProfileType(finalDest, startDivot: exceptionData.divotStart, endDivot: exceptionData.divotEnd, in: &context)
        return result
    }

    // The private brand check of BaseDotNode's private accessors and methods. Returns the scope holding the name and
    // the brand, each with a reference the caller releases at the end of its branch, where the C++'s RefPtrs end:
    // a temporary taken after the check must not reuse the brand's register.
    fileprivate mutating func emitPrivateBrandCheck(
        _ variable: Variable,
        base: RegisterID,
        isStatic: Bool,
        in context: inout GeneratorContext
    ) -> (scope: RegisterID, brand: RegisterID) {
        let scope = requiredRegister(emitResolveScope(nil, variable, in: &context))
        scratch.registers.retainUse(scope)
        let privateBrandSymbol = emitGetPrivateBrand(newTemporary(in: &context), scope: scope, isStatic: isStatic, in: &context)
        scratch.registers.retainUse(privateBrandSymbol)
        emitCheckPrivateBrand(base, brand: privateBrandSymbol, isStatic: isStatic, in: &context)
        return (scope, privateBrandSymbol)
    }

    // BaseDotNode::emitGetPropertyValue. `thisValue` is the RefPtr the caller holds: when this sets it, the caller
    // owns its reference.
    @discardableResult
    mutating func emitGetPropertyValue(
        _ dot: some BaseDotNode,
        at position: JSC.JSTextPosition,
        _ dst: RegisterID,
        base: RegisterID,
        thisValue: inout RegisterID?,
        in context: inout GeneratorContext
    ) -> RegisterID {
        if dot.isPrivateMember {
            let identifierName = identifier(dot.identifier, in: &context)
            let privateTraits = getPrivateTraits(identifierName, in: &context)
            if privateTraits.isMethod() {
                let variable = variable(identifierName, in: &context)
                let (scope, privateBrandSymbol) = emitPrivateBrandCheck(
                    variable,
                    base: base,
                    isStatic: privateTraits.isStatic(),
                    in: &context
                )
                defer {
                    scratch.registers.releaseUse(scope)
                    scratch.registers.releaseUse(privateBrandSymbol)
                }
                return emitGetFromScope(dst, scope: scope, variable, JSC.ThrowIfNotFound, in: &context)
            }

            if privateTraits.isGetter() {
                let variable = variable(identifierName, in: &context)
                let (scope, privateBrandSymbol) = emitPrivateBrandCheck(
                    variable,
                    base: base,
                    isStatic: privateTraits.isStatic(),
                    in: &context
                )
                defer {
                    scratch.registers.releaseUse(scope)
                    scratch.registers.releaseUse(privateBrandSymbol)
                }
                let getterSetterObj = emitGetFromScope(
                    newTemporary(in: &context),
                    scope: scope,
                    variable,
                    JSC.ThrowIfNotFound,
                    in: &context
                )
                scratch.registers.retainUse(getterSetterObj)
                defer { scratch.registers.releaseUse(getterSetterObj) }
                let getterFunction = emitDirectGetById(
                    newTemporary(in: &context),
                    base: getterSetterObj,
                    property: context.commonIdentifier(.GetPrivateName),
                    in: &context
                )
                scratch.registers.retainUse(getterFunction)
                defer { scratch.registers.releaseUse(getterFunction) }
                var arguments = CallArguments(&self, nil, in: &context)
                move(arguments.thisRegister, base, in: &context)
                let result = emitCall(
                    dst,
                    getterFunction,
                    .noExpectedFunction,
                    &arguments,
                    divot: position,
                    divotStart: position,
                    divotEnd: position,
                    .yes,
                    in: &context
                )
                arguments.release(in: &self)
                return result
            }

            if privateTraits.isSetter() {
                // We need to perform brand check to follow the spec
                let variable = variable(identifierName, in: &context)
                let (scope, privateBrandSymbol) = emitPrivateBrandCheck(
                    variable,
                    base: base,
                    isStatic: privateTraits.isStatic(),
                    in: &context
                )
                defer {
                    scratch.registers.releaseUse(scope)
                    scratch.registers.releaseUse(privateBrandSymbol)
                }
                emitThrowTypeError(.undefinedPrivateGetter, in: &context)
                return dst
            }

            assert(privateTraits.isField())
            let variable = variable(identifierName, in: &context)
            assert(variable.local == nil, "Private Field names must be stored in captured variables")
            let privateName = emitLoadPrivateName(variable, in: &context)
            scratch.registers.retainUse(privateName)
            defer { scratch.registers.releaseUse(privateName) }
            return emitGetPrivateName(dst, base: base, property: privateName, in: &context)
        }

        let name = identifier(dot.identifier, in: &context)
        if arena[dot.base].isSuperNode {
            if thisValue == nil {
                thisValue = retain(ensureThis(in: &context))
            }
            return emitGetById(dst, base: base, thisValue: requiredRegister(thisValue), property: name, in: &context)
        }

        return emitGetById(dst, base: base, property: name, in: &context)
    }

    @discardableResult
    mutating func emitGetPropertyValue(
        _ dot: some BaseDotNode,
        at position: JSC.JSTextPosition,
        _ dst: RegisterID,
        base: RegisterID,
        in context: inout GeneratorContext
    ) -> RegisterID {
        var thisValue: RegisterID?
        defer { release(thisValue) }
        return emitGetPropertyValue(dot, at: position, dst, base: base, thisValue: &thisValue, in: &context)
    }

    // BaseDotNode::emitPutProperty, with `thisValue` as in emitGetPropertyValue.
    @discardableResult
    mutating func emitPutProperty(
        _ dot: some BaseDotNode,
        at position: JSC.JSTextPosition,
        base: RegisterID,
        value: RegisterID,
        thisValue: inout RegisterID?,
        in context: inout GeneratorContext
    ) -> RegisterID {
        if dot.isPrivateMember {
            let identifierName = identifier(dot.identifier, in: &context)
            let privateTraits = getPrivateTraits(identifierName, in: &context)
            if privateTraits.isSetter() {
                let variable = variable(identifierName, in: &context)
                let (scope, privateBrandSymbol) = emitPrivateBrandCheck(
                    variable,
                    base: base,
                    isStatic: privateTraits.isStatic(),
                    in: &context
                )
                defer {
                    scratch.registers.releaseUse(scope)
                    scratch.registers.releaseUse(privateBrandSymbol)
                }
                let getterSetterObj = emitGetFromScope(
                    newTemporary(in: &context),
                    scope: scope,
                    variable,
                    JSC.ThrowIfNotFound,
                    in: &context
                )
                scratch.registers.retainUse(getterSetterObj)
                defer { scratch.registers.releaseUse(getterSetterObj) }
                let setterFunction = emitDirectGetById(
                    newTemporary(in: &context),
                    base: getterSetterObj,
                    property: context.commonIdentifier(.SetPrivateName),
                    in: &context
                )
                scratch.registers.retainUse(setterFunction)
                defer { scratch.registers.releaseUse(setterFunction) }
                var arguments = CallArguments(&self, nil, additionalArguments: 1, in: &context)
                move(arguments.thisRegister, base, in: &context)
                move(arguments.argumentRegister(0), value, in: &context)
                emitCallIgnoreResult(
                    newTemporary(in: &context),
                    setterFunction,
                    .noExpectedFunction,
                    &arguments,
                    divot: position,
                    divotStart: position,
                    divotEnd: position,
                    .yes,
                    in: &context
                )
                arguments.release(in: &self)
                return value
            }

            if privateTraits.isGetter() || privateTraits.isMethod() {
                let variable = variable(identifierName, in: &context)
                let (scope, privateBrandSymbol) = emitPrivateBrandCheck(
                    variable,
                    base: base,
                    isStatic: privateTraits.isStatic(),
                    in: &context
                )
                defer {
                    scratch.registers.releaseUse(scope)
                    scratch.registers.releaseUse(privateBrandSymbol)
                }
                emitThrowTypeError(.undefinedPrivateSetter, in: &context)
                return value
            }

            assert(privateTraits.isField())
            let variable = variable(identifierName, in: &context)
            assert(variable.local == nil, "Private Field names must be stored in captured variables")
            let privateName = emitLoadPrivateName(variable, in: &context)
            scratch.registers.retainUse(privateName)
            defer { scratch.registers.releaseUse(privateName) }
            return emitPrivateFieldPut(base, property: privateName, value: value, in: &context)
        }

        let name = identifier(dot.identifier, in: &context)
        if arena[dot.base].isSuperNode {
            if thisValue == nil {
                thisValue = retain(ensureThis(in: &context))
            }
            return emitPutById(base, thisValue: requiredRegister(thisValue), property: name, value: value, in: &context)
        }

        return emitPutById(base, property: name, value: value, in: &context)
    }

    @discardableResult
    mutating func emitPutProperty(
        _ dot: some BaseDotNode,
        at position: JSC.JSTextPosition,
        base: RegisterID,
        value: RegisterID,
        in context: inout GeneratorContext
    ) -> RegisterID {
        var thisValue: RegisterID?
        defer { release(thisValue) }
        return emitPutProperty(dot, at: position, base: base, value: value, thisValue: &thisValue, in: &context)
    }
}

// MARK: Calls

extension BytecodeGenerator {
    fileprivate mutating func emitNewBytecode(
        _ newExpression: NewExprNode,
        _ dst: RegisterID?,
        in context: inout GeneratorContext
    ) -> RegisterID? {
        let expectedFunction: ExpectedFunction
        if case .resolve(let resolve) = arena[newExpression.expr].kind {
            expectedFunction = expectedFunctionForIdentifier(identifier(resolve.identifier, in: &context), in: &context)
        } else {
            expectedFunction = .noExpectedFunction
        }
        var function: RegisterID?
        if let arguments = newExpression.args, arguments.hasAssignments {
            function = retain(newTemporary(in: &context))
        }
        let emitted = retain(emitNode(function, newExpression.expr, in: &context))
        release(function)
        function = emitted
        defer { release(function) }
        let returnValue = finalDestination(dst, function, in: &context)
        scratch.registers.retainUse(returnValue)
        defer { scratch.registers.releaseUse(returnValue) }
        var callArguments = CallArguments(&self, newExpression.args, in: &context)
        let exceptionData = newExpression.exceptionData
        let result = emitConstruct(
            returnValue,
            requiredRegister(function),
            lazyThis: function,
            expectedFunction,
            &callArguments,
            divot: exceptionData.divot,
            divotStart: exceptionData.divotStart,
            divotEnd: exceptionData.divotEnd,
            in: &context
        )
        callArguments.release(in: &self)
        return result
    }

    // The single spread argument of `f(...x)`, when the first argument is a spread.
    fileprivate func firstArgumentSpread(_ arguments: ArgumentsNode?) -> SpreadExpressionNode? {
        guard let list = arguments?.listNode, case .argumentList(let node) = arena[list].kind,
            case .spread(let spread) = arena[node.expr].kind
        else {
            return nil
        }
        return spread
    }

    fileprivate mutating func emitEvalFunctionCallBytecode(
        _ call: EvalFunctionCallNode,
        _ dst: RegisterID?,
        in context: inout GeneratorContext
    ) -> RegisterID? {
        // We need try to load 'this' before call eval in constructor, because 'this' can created by 'super' in some of the arrow function
        // var A = class A {
        //   constructor () { this.id = 'A'; }
        // }
        //
        // var B = class B extend A {
        //    constructor () {
        //       var arrow = () => super();
        //       arrow();
        //       eval("this.id = 'B'");
        //    }
        // }
        if constructorKind == .Extends && needsToUpdateArrowFunctionContext && isThisUsedInInnerArrowFunction() {
            emitLoadThisFromArrowFunctionLexicalEnvironment(in: &context)
        }

        let variable = variable(context.commonIdentifier(.Eval), in: &context)
        let local = retain(variable.local)
        defer { release(local) }
        let function: RegisterID
        if let local {
            emitTDZCheckIfNecessary(variable, local, nil, in: &context)
            function = requiredRegister(move(tempDestination(dst, in: &context), local, in: &context))
        } else {
            function = newTemporary(in: &context)
        }
        scratch.registers.retainUse(function)
        defer { scratch.registers.releaseUse(function) }
        var callArguments = CallArguments(&self, call.args, in: &context)
        let exceptionData = call.exceptionData
        if local != nil {
            emitLoadUndefined(callArguments.thisRegister, in: &context)
        } else {
            let newDivot = exceptionData.divotStart + 4
            emitExpressionInfo(divot: newDivot, divotStart: exceptionData.divotStart, divotEnd: newDivot, in: &context)
            move(
                callArguments.thisRegister,
                requiredRegister(emitResolveScope(callArguments.thisRegister, variable, in: &context)),
                in: &context
            )
            emitGetFromScope(function, scope: callArguments.thisRegister, variable, JSC.ThrowIfNotFound, in: &context)
            emitTDZCheckIfNecessary(variable, function, nil, in: &context)
        }

        let returnValue = finalDestination(dst, function, in: &context)
        scratch.registers.retainUse(returnValue)
        defer { scratch.registers.releaseUse(returnValue) }
        if let spread = firstArgumentSpread(call.args) {
            let notEvalFunction = newLabel()
            defer { sink.labels.releaseUse(notEvalFunction) }
            let done = newLabel()
            defer { sink.labels.releaseUse(done) }
            emitJumpIfNotEvalFunction(function, notEvalFunction, in: &context)
            do {
                let spreadRegister = retain(emitNode(spread.expression, in: &context))
                defer { release(spreadRegister) }
                emitExpressionInfo(
                    divot: spread.exceptionData.divot,
                    divotStart: spread.exceptionData.divotStart,
                    divotEnd: spread.exceptionData.divotEnd,
                    in: &context
                )
                var directEvalArguments = CallArguments(&self, nil, additionalArguments: 1, in: &context)
                move(directEvalArguments.thisRegister, callArguments.thisRegister, in: &context)
                let zero = requiredRegister(emitLoad(nil, GeneratorContext.encodedNumber(Int32(0)), in: &context))
                _ = emitGetByVal(
                    directEvalArguments.argumentRegister(0),
                    base: requiredRegister(spreadRegister),
                    property: zero,
                    in: &context
                )
                emitCallDirectEval(
                    returnValue,
                    function,
                    &directEvalArguments,
                    divot: exceptionData.divot,
                    divotStart: exceptionData.divotStart,
                    divotEnd: exceptionData.divotEnd,
                    .no,
                    in: &context
                )
                emitJump(done, in: &context)
                directEvalArguments.release(in: &self)
            }
            emitLabel(notEvalFunction, in: &context)
            emitCallInTailPosition(
                returnValue,
                function,
                .noExpectedFunction,
                &callArguments,
                divot: exceptionData.divot,
                divotStart: exceptionData.divotStart,
                divotEnd: exceptionData.divotEnd,
                .yes,
                in: &context
            )
            emitLabel(done, in: &context)
        } else if allowTailCallOptimization {
            // A callee named "eval" is a direct eval only if it really is the built-in eval function.
            // Otherwise this is an ordinary call, and an ordinary call in a tail position is a tail call.
            let notEvalFunction = newLabel()
            defer { sink.labels.releaseUse(notEvalFunction) }
            let done = newLabel()
            defer { sink.labels.releaseUse(done) }
            emitJumpIfNotEvalFunction(function, notEvalFunction, in: &context)
            emitCallDirectEval(
                returnValue,
                function,
                &callArguments,
                divot: exceptionData.divot,
                divotStart: exceptionData.divotStart,
                divotEnd: exceptionData.divotEnd,
                .no,
                in: &context
            )
            emitJump(done, in: &context)
            emitLabel(notEvalFunction, in: &context)
            emitCallInTailPosition(
                returnValue,
                function,
                .noExpectedFunction,
                &callArguments,
                divot: exceptionData.divot,
                divotStart: exceptionData.divotStart,
                divotEnd: exceptionData.divotEnd,
                .yes,
                in: &context
            )
            emitLabel(done, in: &context)
        } else {
            emitCallDirectEval(
                returnValue,
                function,
                &callArguments,
                divot: exceptionData.divot,
                divotStart: exceptionData.divotStart,
                divotEnd: exceptionData.divotEnd,
                .no,
                in: &context
            )
        }
        callArguments.release(in: &self)
        return returnValue
    }

    fileprivate mutating func emitSuperCallBytecode(
        _ call: FunctionCallValueNode,
        _ dst: RegisterID?,
        in context: inout GeneratorContext
    ) -> RegisterID? {
        var function = emitGetSuperFunctionForConstruct(in: &context)
        scratch.registers.retainUse(function)
        defer { scratch.registers.releaseUse(function) }
        let returnValue = finalDestination(dst, function, in: &context)
        scratch.registers.retainUse(returnValue)
        defer { scratch.registers.releaseUse(returnValue) }
        let isDefaultDerivedConstructorCall = isBuiltinDefaultClassConstructor && constructorKind == .Extends
        var callArguments = CallArguments(&self, call.args, in: &context)
        assert(isConstructor || derivedContextType == .DerivedConstructorContext)
        assert(constructorKind == .Extends || derivedContextType == .DerivedConstructorContext)
        let exceptionData = call.exceptionData
        let result = emitSuperConstruct(
            returnValue,
            function,
            lazyThis: newTarget,
            .noExpectedFunction,
            &callArguments,
            divot: exceptionData.divot,
            divotStart: exceptionData.divotStart,
            divotEnd: exceptionData.divotEnd,
            isDefaultDerivedConstructorCall: isDefaultDerivedConstructorCall,
            in: &context
        )

        let isConstructorKindDerived = constructorKind == .Extends
        let doWeUseArrowFunctionInConstructor = isConstructorKindDerived && needsToUpdateArrowFunctionContext
        if isDerivedConstructorContext || (doWeUseArrowFunctionInConstructor && isSuperCallUsedInInnerArrowFunction()) {
            emitLoadThisFromArrowFunctionLexicalEnvironment(in: &context)
        }

        let thisIsEmptyLabel = newLabel()
        defer { sink.labels.releaseUse(thisIsEmptyLabel) }
        emitJumpIfTrue(emitIsEmpty(newTemporary(in: &context), thisRegister, in: &context), thisIsEmptyLabel, in: &context)
        emitThrowReferenceError(.superCalledTwice, in: &context)
        emitLabel(thisIsEmptyLabel, in: &context)

        move(thisRegister, result, in: &context)

        if isDerivedConstructorContext || doWeUseArrowFunctionInConstructor {
            emitPutThisToArrowFunctionContextScope(in: &context)
        }

        // Initialize instance fields after super-call.
        if privateBrandRequirement == .Needed {
            emitInstallPrivateBrand(thisRegister, in: &context)
        }

        if needsClassFieldInitializer == .Yes {
            assert(isConstructor || isDerivedConstructorContext)
            let derivedConstructor = emitLoadDerivedConstructor(in: &context)
            scratch.registers.retainUse(derivedConstructor)
            scratch.registers.releaseUse(function)
            function = derivedConstructor
            _ = emitInstanceFieldInitializationIfNeeded(
                thisRegister,
                constructor: function,
                divot: exceptionData.divot,
                divotStart: exceptionData.divotStart,
                divotEnd: exceptionData.divotEnd,
                in: &context
            )
        }
        callArguments.release(in: &self)
        return result
    }

    fileprivate mutating func emitFunctionCallValueBytecode(
        _ call: FunctionCallValueNode,
        _ dst: RegisterID?,
        in context: inout GeneratorContext
    ) -> RegisterID? {
        if arena[call.expr].isSuperNode {
            return emitSuperCallBytecode(call, dst, in: &context)
        }

        let exceptionData = call.exceptionData
        if case .optionalChain(let optionalChain) = arena[call.expr].kind, arena[optionalChain.expr].isLocation {
            assert(!call.isOptionalCall)
            let function = tempDestination(dst, in: &context)
            scratch.registers.retainUse(function)
            defer { scratch.registers.releaseUse(function) }
            let returnValue = finalDestination(dst, function, in: &context)
            scratch.registers.retainUse(returnValue)
            defer { scratch.registers.releaseUse(returnValue) }
            var callArguments = CallArguments(&self, call.args, in: &context)
            emitOptionalChainCallee(optionalChain, function: function, thisRegister: callArguments.thisRegister, in: &context)
            let result = emitCallInTailPosition(
                returnValue,
                function,
                .noExpectedFunction,
                &callArguments,
                divot: exceptionData.divot,
                divotStart: exceptionData.divotStart,
                divotEnd: exceptionData.divotEnd,
                .yes,
                in: &context
            )
            emitProfileType(returnValue, startDivot: exceptionData.divotStart, endDivot: exceptionData.divotEnd, in: &context)
            callArguments.release(in: &self)
            return result
        }

        var function: RegisterID?
        if call.args.hasAssignments {
            function = retain(newTemporary(in: &context))
        }
        let emitted = retain(emitNode(function, call.expr, in: &context))
        release(function)
        function = emitted
        defer { release(function) }
        let returnValue = finalDestination(dst, function, in: &context)
        scratch.registers.retainUse(returnValue)
        defer { scratch.registers.releaseUse(returnValue) }
        if call.isOptionalCall {
            emitOptionalCheck(requiredRegister(function), in: &context)
        }

        var callArguments = CallArguments(&self, call.args, in: &context)
        emitLoadUndefined(callArguments.thisRegister, in: &context)
        let result = emitCallInTailPosition(
            returnValue,
            requiredRegister(function),
            .noExpectedFunction,
            &callArguments,
            divot: exceptionData.divot,
            divotStart: exceptionData.divotStart,
            divotEnd: exceptionData.divotEnd,
            .yes,
            in: &context
        )
        emitProfileType(returnValue, startDivot: exceptionData.divotStart, endDivot: exceptionData.divotEnd, in: &context)
        callArguments.release(in: &self)
        return result
    }

    fileprivate mutating func emitStaticBlockFunctionCallBytecode(
        _ call: StaticBlockFunctionCallNode,
        _ dst: RegisterID?,
        in context: inout GeneratorContext
    ) -> RegisterID? {
        // There are two possible optimizations in this implementation.
        // https://bugs.webkit.org/show_bug.cgi?id=245925
        let homeObject = emitHomeObjectForCallee(in: &context)
        scratch.registers.retainUse(homeObject)
        defer { scratch.registers.releaseUse(homeObject) }
        let function = requiredRegister(emitNode(call.expr, in: &context))
        scratch.registers.retainUse(function)
        defer { scratch.registers.releaseUse(function) }
        emitPutById(function, property: context.commonIdentifier(.HomeObjectPrivateName), value: homeObject, in: &context)
        let returnValue = finalDestination(dst, function, in: &context)
        scratch.registers.retainUse(returnValue)
        defer { scratch.registers.releaseUse(returnValue) }
        var callArguments = CallArguments(&self, nil, in: &context)
        move(callArguments.thisRegister, thisRegister, in: &context)
        let exceptionData = call.exceptionData
        let result = emitCallInTailPosition(
            returnValue,
            function,
            .noExpectedFunction,
            &callArguments,
            divot: exceptionData.divot,
            divotStart: exceptionData.divotStart,
            divotEnd: exceptionData.divotEnd,
            .yes,
            in: &context
        )
        scratch.registers.retainUse(result)
        defer { scratch.registers.releaseUse(result) }
        emitProfileType(returnValue, startDivot: exceptionData.divotStart, endDivot: exceptionData.divotEnd, in: &context)
        callArguments.release(in: &self)
        return result
    }

    fileprivate mutating func emitFunctionCallResolveBytecode(
        _ call: FunctionCallResolveNode,
        _ dst: RegisterID?,
        in context: inout GeneratorContext
    ) -> RegisterID? {
        let name = identifier(call.identifier, in: &context)
        if !GeneratorContext.assertEnabled() {
            if key(of: call.identifier, in: &context) == key(.assertPrivateName, in: &context) {
                return move(dst, requiredRegister(emitLoadUndefined(nil, in: &context)), in: &context)
            }
        }

        var expectedFunction = expectedFunctionForIdentifier(name, in: &context)
        let variable = variable(name, in: &context)
        let local = retain(variable.local)
        defer { release(local) }
        let function: RegisterID
        let exceptionData = call.exceptionData
        let newDivot = exceptionData.divotStart + identifierLength(name)
        if let local {
            emitExpressionInfo(divot: newDivot, divotStart: exceptionData.divotStart, divotEnd: newDivot, in: &context)
            emitTDZCheckIfNecessary(variable, local, nil, in: &context)
            if call.args.hasAssignments {
                function = requiredRegister(move(tempDestination(dst, in: &context), local, in: &context))
            } else {
                function = local
            }
        } else {
            function = tempDestination(dst, in: &context)
        }
        scratch.registers.retainUse(function)
        defer { scratch.registers.releaseUse(function) }

        var callArguments = CallArguments(&self, call.args, in: &context)
        if local != nil {
            emitLoadUndefined(callArguments.thisRegister, in: &context)
            // This passes NoExpectedFunction because we expect that if the function is in a
            // local variable, then it's not one of our built-in constructors.
            expectedFunction = .noExpectedFunction
        } else {
            emitExpressionInfo(divot: newDivot, divotStart: exceptionData.divotStart, divotEnd: newDivot, in: &context)
            move(
                callArguments.thisRegister,
                requiredRegister(emitResolveScope(callArguments.thisRegister, variable, in: &context)),
                in: &context
            )
            emitGetFromScope(function, scope: callArguments.thisRegister, variable, JSC.ThrowIfNotFound, in: &context)
            emitTDZCheckIfNecessary(variable, function, nil, in: &context)
        }

        let returnValue = finalDestination(dst, function, in: &context)
        scratch.registers.retainUse(returnValue)
        defer { scratch.registers.releaseUse(returnValue) }
        if call.isOptionalCall {
            emitOptionalCheck(function, in: &context)
        }

        let result = emitCallInTailPosition(
            returnValue,
            function,
            expectedFunction,
            &callArguments,
            divot: exceptionData.divot,
            divotStart: exceptionData.divotStart,
            divotEnd: exceptionData.divotEnd,
            .yes,
            in: &context
        )
        emitProfileType(returnValue, startDivot: exceptionData.divotStart, endDivot: exceptionData.divotEnd, in: &context)
        callArguments.release(in: &self)
        return result
    }

    fileprivate mutating func emitFunctionCallBracketBytecode(
        _ call: FunctionCallBracketNode,
        _ dst: RegisterID?,
        in context: inout GeneratorContext
    ) -> RegisterID? {
        let function = tempDestination(dst, in: &context)
        scratch.registers.retainUse(function)
        defer { scratch.registers.releaseUse(function) }
        let returnValue = finalDestination(dst, function, in: &context)
        scratch.registers.retainUse(returnValue)
        defer { scratch.registers.releaseUse(returnValue) }
        let baseIsSuper = arena[call.base].isSuperNode
        let subscriptName = nonIndexStringElement(call.subscript, in: &context)

        let base: RegisterID?
        if baseIsSuper {
            base = retain(emitSuperBaseForCallee(in: &context))
        } else {
            if subscriptName != nil {
                base = retain(emitNode(call.base, in: &context))
            } else {
                let rightIsPure = isPure(call.subscript, in: &context)
                // emitNodeForLeftHandSide returns the register with the reference the release below drops.
                base = emitNodeForLeftHandSide(
                    call.base,
                    rightHasAssignments: call.subscriptHasAssignments,
                    rightIsPure: rightIsPure,
                    in: &context
                )
            }

            if arena[call.base].isOptionalChainBase {
                emitOptionalCheck(requiredRegister(base), in: &context)
            }
        }
        defer { release(base) }

        var thisRegister: RegisterID?
        defer { release(thisRegister) }
        if baseIsSuper {
            // Note that we only need to do this once because we either have a non-TDZ this or we throw. Once we have a non-TDZ this, we can't change its value back to TDZ.
            thisRegister = retain(ensureThis(in: &context))
        }
        let exceptionData = call.exceptionData
        if let name = subscriptName {
            emitExpressionInfo(
                divot: exceptionData.subexpressionDivot,
                divotStart: exceptionData.subexpressionStart,
                divotEnd: exceptionData.subexpressionEnd,
                in: &context
            )
            if baseIsSuper {
                _ = emitGetById(
                    function,
                    base: requiredRegister(base),
                    thisValue: requiredRegister(thisRegister),
                    property: name,
                    in: &context
                )
            } else {
                _ = emitGetById(function, base: requiredRegister(base), property: name, in: &context)
            }
        } else {
            let property = retain(emitNodeForProperty(call.subscript, in: &context))
            defer { release(property) }
            emitExpressionInfo(
                divot: exceptionData.subexpressionDivot,
                divotStart: exceptionData.subexpressionStart,
                divotEnd: exceptionData.subexpressionEnd,
                in: &context
            )
            if baseIsSuper {
                _ = emitGetByVal(
                    function,
                    base: requiredRegister(base),
                    thisValue: requiredRegister(thisRegister),
                    property: requiredRegister(property),
                    in: &context
                )
            } else {
                _ = emitGetByVal(function, base: requiredRegister(base), property: requiredRegister(property), in: &context)
            }
        }
        if call.isOptionalCall {
            emitOptionalCheck(function, in: &context)
        }

        var callArguments = CallArguments(&self, call.args, in: &context)
        if baseIsSuper {
            emitTDZCheck(self.thisRegister, in: &context)
            move(callArguments.thisRegister, requiredRegister(thisRegister), in: &context)
        } else {
            move(callArguments.thisRegister, requiredRegister(base), in: &context)
        }
        let result = emitCallInTailPosition(
            returnValue,
            function,
            .noExpectedFunction,
            &callArguments,
            divot: exceptionData.divot,
            divotStart: exceptionData.divotStart,
            divotEnd: exceptionData.divotEnd,
            .yes,
            in: &context
        )
        emitProfileType(returnValue, startDivot: exceptionData.divotStart, endDivot: exceptionData.divotEnd, in: &context)
        callArguments.release(in: &self)
        return result
    }

    fileprivate mutating func emitFunctionCallDotBytecode(
        _ node: ExprID,
        _ call: FunctionCallDotNode,
        _ dst: RegisterID?,
        in context: inout GeneratorContext
    ) -> RegisterID? {
        let function = tempDestination(dst, in: &context)
        scratch.registers.retainUse(function)
        defer { scratch.registers.releaseUse(function) }
        let returnValue = finalDestination(dst, function, in: &context)
        scratch.registers.retainUse(returnValue)
        defer { scratch.registers.releaseUse(returnValue) }
        var callArguments = CallArguments(&self, call.args, in: &context)
        let baseIsSuper = arena[call.base].isSuperNode
        let shouldGetArgumentsDotLengthFast = shouldGetArgumentsDotLengthFast(node, in: &context)
        if baseIsSuper {
            move(callArguments.thisRegister, ensureThis(in: &context), in: &context)
        } else if shouldGetArgumentsDotLengthFast {
            emitLoadUndefined(callArguments.thisRegister, in: &context)
        } else {
            emitNode(callArguments.thisRegister, call.base, in: &context)
            if arena[call.base].isOptionalChainBase {
                emitOptionalCheck(callArguments.thisRegister, in: &context)
            }
        }
        let exceptionData = call.exceptionData
        emitExpressionInfo(
            divot: exceptionData.subexpressionDivot,
            divotStart: exceptionData.subexpressionStart,
            divotEnd: exceptionData.subexpressionEnd,
            in: &context
        )
        if shouldGetArgumentsDotLengthFast {
            emitArgumentCount(function, in: &context)
        } else {
            let base = baseIsSuper ? emitSuperBaseForCallee(in: &context) : callArguments.thisRegister
            scratch.registers.retainUse(base)
            emitGetPropertyValue(call, at: arena[node].position, function, base: base, in: &context)
            scratch.registers.releaseUse(base)
        }
        if call.isOptionalCall {
            emitOptionalCheck(function, in: &context)
        }
        let result = emitCallInTailPosition(
            returnValue,
            function,
            .noExpectedFunction,
            &callArguments,
            divot: exceptionData.divot,
            divotStart: exceptionData.divotStart,
            divotEnd: exceptionData.divotEnd,
            .yes,
            in: &context
        )
        emitProfileType(returnValue, startDivot: exceptionData.divotStart, endDivot: exceptionData.divotEnd, in: &context)
        callArguments.release(in: &self)
        return result
    }

    fileprivate static let maxDistanceToInnermostCallOrApply = 2

    fileprivate mutating func emitCallFunctionCallDotBytecode(
        _ call: FunctionCallDotNode,
        _ distanceToInnermostCallOrApply: Int,
        _ dst: RegisterID?,
        in context: inout GeneratorContext
    ) -> RegisterID? {
        let returnValue = finalDestination(dst, in: &context)
        scratch.registers.retainUse(returnValue)
        defer { scratch.registers.releaseUse(returnValue) }
        let base = requiredRegister(emitNode(call.base, in: &context))
        scratch.registers.retainUse(base)
        defer { scratch.registers.releaseUse(base) }

        if arena[call.base].isOptionalChainBase {
            emitOptionalCheck(base, in: &context)
        }

        let exceptionData = call.exceptionData
        emitExpressionInfo(
            divot: exceptionData.subexpressionDivot,
            divotStart: exceptionData.subexpressionStart,
            divotEnd: exceptionData.subexpressionEnd,
            in: &context
        )
        var function: RegisterID?
        defer { release(function) }
        func makeFunction(_ generator: inout BytecodeGenerator, in context: inout GeneratorContext) {
            let callPublicName = context.commonIdentifier(.CallPublicName)
            let made: RegisterID
            if generator.arena[call.base].isSuperNode {
                let thisValue = generator.ensureThis(in: &context)
                generator.scratch.registers.retainUse(thisValue)
                made = generator.emitGetById(
                    generator.tempDestination(dst, in: &context),
                    base: base,
                    thisValue: thisValue,
                    property: callPublicName,
                    in: &context
                )
                generator.scratch.registers.retainUse(made)
                generator.scratch.registers.releaseUse(thisValue)
            } else {
                made = generator.emitGetById(
                    generator.tempDestination(dst, in: &context),
                    base: base,
                    property: callPublicName,
                    in: &context
                )
                generator.scratch.registers.retainUse(made)
            }
            generator.release(function)
            function = made

            if call.isOptionalCall {
                generator.emitOptionalCheck(made, in: &context)
            }
        }

        let emitCallCheck = !isBuiltinFunction
        if distanceToInnermostCallOrApply > Self.maxDistanceToInnermostCallOrApply && emitCallCheck {
            makeFunction(&self, in: &context)
            var callArguments = CallArguments(&self, call.args, in: &context)
            move(callArguments.thisRegister, base, in: &context)
            emitCallInTailPosition(
                returnValue,
                requiredRegister(function),
                .noExpectedFunction,
                &callArguments,
                divot: exceptionData.divot,
                divotStart: exceptionData.divotStart,
                divotEnd: exceptionData.divotEnd,
                .yes,
                in: &context
            )
            move(dst, returnValue, in: &context)
            callArguments.release(in: &self)
            return returnValue
        }

        let realCall = newLabel()
        defer { sink.labels.releaseUse(realCall) }
        let end = newLabel()
        defer { sink.labels.releaseUse(end) }

        if emitCallCheck {
            makeFunction(&self, in: &context)
            emitJumpIfNotFunctionCall(requiredRegister(function), realCall, in: &context)
        }
        do {
            let firstArgument = call.args.listNode.flatMap { list -> ArgumentListNode? in
                guard case .argumentList(let argument) = arena[list].kind else {
                    return nil
                }
                return argument
            }
            if let spread = firstArgumentSpread(call.args) {
                let argumentsRegister = requiredRegister(emitNode(spread.expression, in: &context))
                scratch.registers.retainUse(argumentsRegister)
                defer { scratch.registers.releaseUse(argumentsRegister) }
                emitExpressionInfo(
                    divot: spread.exceptionData.divot,
                    divotStart: spread.exceptionData.divotStart,
                    divotEnd: spread.exceptionData.divotEnd,
                    in: &context
                )
                let zero = requiredRegister(emitLoad(nil, GeneratorContext.encodedNumber(Int32(0)), in: &context))
                let thisRegister = emitGetByVal(newTemporary(in: &context), base: argumentsRegister, property: zero, in: &context)
                scratch.registers.retainUse(thisRegister)
                defer { scratch.registers.releaseUse(thisRegister) }
                emitCallVarargsInTailPosition(
                    returnValue,
                    base,
                    thisRegister: thisRegister,
                    arguments: argumentsRegister,
                    firstFreeRegister: newTemporary(in: &context),
                    firstVarArgOffset: 1,
                    divot: exceptionData.divot,
                    divotStart: exceptionData.divotStart,
                    divotEnd: exceptionData.divotEnd,
                    .yes,
                    in: &context
                )
            } else if let firstArgument {
                // The call's arguments without the first, which becomes `this`.
                let remainingArguments = ArgumentsNode(listNode: firstArgument.next, hasAssignments: call.args.hasAssignments)
                let realFunction = requiredRegister(move(tempDestination(dst, in: &context), base, in: &context))
                scratch.registers.retainUse(realFunction)
                defer { scratch.registers.releaseUse(realFunction) }
                var callArguments = CallArguments(&self, remainingArguments, in: &context)
                emitNode(callArguments.thisRegister, firstArgument.expr, in: &context)
                emitCallInTailPosition(
                    returnValue,
                    realFunction,
                    .noExpectedFunction,
                    &callArguments,
                    divot: exceptionData.divot,
                    divotStart: exceptionData.divotStart,
                    divotEnd: exceptionData.divotEnd,
                    .yes,
                    in: &context
                )
                callArguments.release(in: &self)
            } else {
                let realFunction = requiredRegister(move(tempDestination(dst, in: &context), base, in: &context))
                scratch.registers.retainUse(realFunction)
                defer { scratch.registers.releaseUse(realFunction) }
                var callArguments = CallArguments(&self, call.args, in: &context)
                emitLoadUndefined(callArguments.thisRegister, in: &context)
                emitCallInTailPosition(
                    returnValue,
                    realFunction,
                    .noExpectedFunction,
                    &callArguments,
                    divot: exceptionData.divot,
                    divotStart: exceptionData.divotStart,
                    divotEnd: exceptionData.divotEnd,
                    .yes,
                    in: &context
                )
                callArguments.release(in: &self)
            }
        }
        if emitCallCheck {
            emitJump(end, in: &context)
            emitLabel(realCall, in: &context)
            do {
                var callArguments = CallArguments(&self, call.args, in: &context)
                move(callArguments.thisRegister, base, in: &context)
                emitCallInTailPosition(
                    returnValue,
                    requiredRegister(function),
                    .noExpectedFunction,
                    &callArguments,
                    divot: exceptionData.divot,
                    divotStart: exceptionData.divotStart,
                    divotEnd: exceptionData.divotEnd,
                    .yes,
                    in: &context
                )
                callArguments.release(in: &self)
            }
            emitLabel(end, in: &context)
        }
        emitProfileType(returnValue, startDivot: exceptionData.divotStart, endDivot: exceptionData.divotEnd, in: &context)
        return returnValue
    }

    fileprivate func argumentListNode(_ node: ExprID) -> ArgumentListNode {
        guard case .argumentList(let list) = arena[node].kind else {
            preconditionFailure("an argument list holds only argument list nodes")
        }
        return list
    }

    // ExpressionNode::isSimpleArray: true only for an array literal without holes or spreads.
    fileprivate func isSimpleArrayExpression(_ node: ExprID) -> Bool {
        guard case .array(let array) = arena[node].kind else {
            return false
        }
        return isSimpleArray(array)
    }

    fileprivate mutating func emitHasOwnPropertyFunctionCallDotBytecode(
        _ call: FunctionCallDotNode,
        _ dst: RegisterID?,
        in context: inout GeneratorContext
    ) -> RegisterID? {
        let returnValue = finalDestination(dst, in: &context)
        scratch.registers.retainUse(returnValue)
        defer { scratch.registers.releaseUse(returnValue) }
        let base = requiredRegister(emitNode(call.base, in: &context))
        scratch.registers.retainUse(base)
        defer { scratch.registers.releaseUse(base) }

        if arena[call.base].isOptionalChainBase {
            emitOptionalCheck(base, in: &context)
        }

        let exceptionData = call.exceptionData
        emitExpressionInfo(
            divot: exceptionData.subexpressionDivot,
            divotStart: exceptionData.subexpressionStart,
            divotEnd: exceptionData.subexpressionEnd,
            in: &context
        )

        let function = emitGetById(
            newTemporary(in: &context),
            base: base,
            property: context.commonIdentifier(.HasOwnProperty),
            in: &context
        )
        scratch.registers.retainUse(function)
        defer { scratch.registers.releaseUse(function) }
        if call.isOptionalCall {
            emitOptionalCheck(function, in: &context)
        }

        guard let list = call.args.listNode, argumentListNode(list).next == nil else {
            preconditionFailure("hasOwnProperty's call has one argument")
        }
        let argument = argumentListNode(list).expr
        guard case .resolve(let argumentResolve) = arena[argument].kind else {
            preconditionFailure("hasOwnProperty's argument is a resolve node")
        }
        var forInContext: Int?
        let argumentVariable = variable(identifier(argumentResolve.identifier, in: &context), in: &context)
        if argumentVariable.isLocal {
            let property = requiredRegister(argumentVariable.local)
            forInContext = findForInContext(property)
        }

        let canUseFastHasOwnProperty: Bool
        if let forInContext, let baseVariable = forInContextStack[forInContext].baseVariable {
            if case .resolve(let baseResolve) = arena[call.base].kind {
                canUseFastHasOwnProperty = variable(identifier(baseResolve.identifier, in: &context), in: &context)
                    .isEqual(to: baseVariable, key: { key(of: $0, in: &context) })
            } else if arena[call.base].isThisNode {
                // After generator.ensureThis (which must be invoked in |base|'s materialization), we can ensure that |this| is in local this-register.
                canUseFastHasOwnProperty = variable(context.commonIdentifier(.ThisPrivateName), .local, in: &context)
                    .isEqual(to: baseVariable, key: { key(of: $0, in: &context) })
            } else {
                canUseFastHasOwnProperty = false
            }
        } else {
            canUseFastHasOwnProperty = false
        }

        if let forInContext, canUseFastHasOwnProperty {
            // It is possible that base register is variable and each for-in body replaces JS object in the base register with a different one.
            // Even though, this is OK since HasOwnStructureProperty will reject the replaced JS object.
            let realCall = newLabel()
            defer { sink.labels.releaseUse(realCall) }
            let end = newLabel()
            defer { sink.labels.releaseUse(end) }

            let branchInsnOffset = emitWideJumpIfNotFunctionHasOwnProperty(function, realCall, in: &context)
            let mode = forInContextStack[forInContext].mode
            let propertyName = requiredRegister(emitNode(argument, in: &context))
            _ = emitEnumeratorHasOwnProperty(
                returnValue,
                base: base,
                mode: mode,
                propertyName: propertyName,
                index: forInContextStack[forInContext].propertyOffset,
                enumerator: forInContextStack[forInContext].enumerator,
                in: &context
            )
            emitJump(end, in: &context)

            emitLabel(realCall, in: &context)
            do {
                var callArguments = CallArguments(&self, call.args, in: &context)
                move(callArguments.thisRegister, base, in: &context)
                emitCallInTailPosition(
                    returnValue,
                    function,
                    .noExpectedFunction,
                    &callArguments,
                    divot: exceptionData.divot,
                    divotStart: exceptionData.divotStart,
                    divotEnd: exceptionData.divotEnd,
                    .yes,
                    in: &context
                )
                callArguments.release(in: &self)
            }

            emitLabel(end, in: &context)

            recordHasOwnPropertyInForInLoop(forInContext, branchOffset: branchInsnOffset, genericPath: realCall)
        } else {
            var callArguments = CallArguments(&self, call.args, in: &context)
            move(callArguments.thisRegister, base, in: &context)
            emitCallInTailPosition(
                returnValue,
                function,
                .noExpectedFunction,
                &callArguments,
                divot: exceptionData.divot,
                divotStart: exceptionData.divotStart,
                divotEnd: exceptionData.divotEnd,
                .yes,
                in: &context
            )
            callArguments.release(in: &self)
        }

        emitProfileType(returnValue, startDivot: exceptionData.divotStart, endDivot: exceptionData.divotEnd, in: &context)
        return returnValue
    }

    // areTrivialApplyArguments
    fileprivate func areTrivialApplyArguments(_ arguments: ArgumentsNode) -> Bool {
        guard let list = arguments.listNode, let second = argumentListNode(list).next else {
            return true
        }
        return argumentListNode(second).next == nil && isSimpleArrayExpression(argumentListNode(second).expr)
    }

    fileprivate mutating func emitApplyFunctionCallDotBytecode(
        _ call: FunctionCallDotNode,
        _ distanceToInnermostCallOrApply: Int,
        _ dst: RegisterID?,
        in context: inout GeneratorContext
    ) -> RegisterID? {
        // A few simple cases can be trivially handled as ordinary function calls.
        // function.apply(), function.apply(arg) -> identical to function.call
        // function.apply(thisArg, [arg0, arg1, ...]) -> can be trivially coerced into function.call(thisArg, arg0, arg1, ...) and saves object allocation
        let mayBeCall = areTrivialApplyArguments(call.args)

        let returnValue = finalDestination(dst, in: &context)
        scratch.registers.retainUse(returnValue)
        defer { scratch.registers.releaseUse(returnValue) }
        let base = requiredRegister(emitNode(call.base, in: &context))
        scratch.registers.retainUse(base)
        defer { scratch.registers.releaseUse(base) }

        if arena[call.base].isOptionalChainBase {
            emitOptionalCheck(base, in: &context)
        }

        let exceptionData = call.exceptionData
        var function: RegisterID?
        defer { release(function) }
        func makeFunction(_ generator: inout BytecodeGenerator, in context: inout GeneratorContext) {
            let applyPublicName = context.commonIdentifier(.ApplyPublicName)
            let made: RegisterID
            if generator.arena[call.base].isSuperNode {
                let thisValue = generator.ensureThis(in: &context)
                generator.scratch.registers.retainUse(thisValue)
                made = generator.emitGetById(
                    generator.tempDestination(dst, in: &context),
                    base: base,
                    thisValue: thisValue,
                    property: applyPublicName,
                    in: &context
                )
                generator.scratch.registers.retainUse(made)
                generator.scratch.registers.releaseUse(thisValue)
            } else {
                made = generator.emitGetById(
                    generator.tempDestination(dst, in: &context),
                    base: base,
                    property: applyPublicName,
                    in: &context
                )
                generator.scratch.registers.retainUse(made)
            }
            generator.release(function)
            function = made

            if call.isOptionalCall {
                generator.emitOptionalCheck(made, in: &context)
            }
        }

        let emitCallCheck = !isBuiltinFunction
        if distanceToInnermostCallOrApply > Self.maxDistanceToInnermostCallOrApply && emitCallCheck {
            makeFunction(&self, in: &context)
            var callArguments = CallArguments(&self, call.args, in: &context)
            move(callArguments.thisRegister, base, in: &context)
            emitCallInTailPosition(
                returnValue,
                requiredRegister(function),
                .noExpectedFunction,
                &callArguments,
                divot: exceptionData.divot,
                divotStart: exceptionData.divotStart,
                divotEnd: exceptionData.divotEnd,
                .yes,
                in: &context
            )
            move(dst, returnValue, in: &context)
            callArguments.release(in: &self)
            return returnValue
        }

        let realCall = newLabel()
        defer { sink.labels.releaseUse(realCall) }
        let end = newLabel()
        defer { sink.labels.releaseUse(end) }
        emitExpressionInfo(
            divot: exceptionData.subexpressionDivot,
            divotStart: exceptionData.subexpressionStart,
            divotEnd: exceptionData.subexpressionEnd,
            in: &context
        )
        if emitCallCheck {
            makeFunction(&self, in: &context)
            emitJumpIfNotFunctionApply(requiredRegister(function), realCall, in: &context)
        }
        if mayBeCall {
            if let list = call.args.listNode {
                let first = argumentListNode(list)
                if case .spread(let spread) = arena[first.expr].kind {
                    let realFunction = requiredRegister(move(newTemporary(in: &context), base, in: &context))
                    scratch.registers.retainUse(realFunction)
                    defer { scratch.registers.releaseUse(realFunction) }
                    let index = requiredRegister(
                        emitLoad(newTemporary(in: &context), GeneratorContext.encodedNumber(Int32(0)), in: &context)
                    )
                    scratch.registers.retainUse(index)
                    defer { scratch.registers.releaseUse(index) }
                    let thisRegister = requiredRegister(emitLoadUndefined(newTemporary(in: &context), in: &context))
                    scratch.registers.retainUse(thisRegister)
                    defer { scratch.registers.releaseUse(thisRegister) }
                    let argumentsRegister = requiredRegister(emitLoadUndefined(newTemporary(in: &context), in: &context))
                    scratch.registers.retainUse(argumentsRegister)
                    defer { scratch.registers.releaseUse(argumentsRegister) }

                    emitEnumeration(exceptionData.base, subject: spread.expression, in: &context) { generator, context, value in
                        let haveThis = generator.newLabel()
                        defer { generator.sink.labels.releaseUse(haveThis) }
                        let end = generator.newLabel()
                        defer { generator.sink.labels.releaseUse(end) }
                        let zero = generator.requiredRegister(
                            generator.emitLoad(nil, GeneratorContext.encodedNumber(Int32(0)), in: &context)
                        )
                        generator.emitJumpIfFalse(
                            generator.emitEqualityOp(
                                OpStricteq.opcodeID,
                                dst: generator.newTemporary(in: &context),
                                index,
                                zero,
                                in: &context
                            ),
                            haveThis,
                            in: &context
                        )
                        generator.move(thisRegister, value, in: &context)
                        generator.emitLoad(index, GeneratorContext.encodedNumber(Int32(1)), in: &context)
                        generator.emitJump(end, in: &context)
                        generator.emitLabel(haveThis, in: &context)
                        let one = generator.requiredRegister(
                            generator.emitLoad(nil, GeneratorContext.encodedNumber(Int32(1)), in: &context)
                        )
                        generator.emitJumpIfFalse(
                            generator.emitEqualityOp(
                                OpStricteq.opcodeID,
                                dst: generator.newTemporary(in: &context),
                                index,
                                one,
                                in: &context
                            ),
                            end,
                            in: &context
                        )
                        generator.move(argumentsRegister, value, in: &context)
                        generator.emitLoad(index, GeneratorContext.encodedNumber(Int32(2)), in: &context)
                        generator.emitLabel(end, in: &context)
                    }
                    emitCallVarargsInTailPosition(
                        returnValue,
                        realFunction,
                        thisRegister: thisRegister,
                        arguments: argumentsRegister,
                        firstFreeRegister: newTemporary(in: &context),
                        firstVarArgOffset: 0,
                        divot: exceptionData.divot,
                        divotStart: exceptionData.divotStart,
                        divotEnd: exceptionData.divotEnd,
                        .yes,
                        in: &context
                    )
                } else if let second = first.next {
                    assert(isSimpleArrayExpression(argumentListNode(second).expr))
                    assert(argumentListNode(second).next == nil)
                    guard case .array(let array) = arena[argumentListNode(second).expr].kind else {
                        preconditionFailure("apply's second argument is a simple array here")
                    }
                    // The C++ replaces the call's arguments with ArrayNode::toArgumentList's list of the array's
                    // elements. That list is not built: the elements are evaluated into the call frame's argument
                    // registers here, before the call, which is where emitCall would evaluate the list.
                    // The per-element recursion check of an argument list walk is not repeated: the elements go straight
                    // to the call frame.
                    var elementCount: UInt32 = 0
                    var element = array.elements
                    while let current = element {
                        elementCount += 1
                        element = arena[current].next
                    }
                    let realFunction = requiredRegister(move(tempDestination(dst, in: &context), base, in: &context))
                    scratch.registers.retainUse(realFunction)
                    defer { scratch.registers.releaseUse(realFunction) }
                    var callArguments = CallArguments(&self, nil, additionalArguments: elementCount, in: &context)
                    emitNode(callArguments.thisRegister, first.expr, in: &context)
                    var argumentIndex = 0
                    element = array.elements
                    while let current = element {
                        emitNode(callArguments.argumentRegister(argumentIndex), arena[current].value, in: &context)
                        argumentIndex += 1
                        element = arena[current].next
                    }
                    emitCallInTailPosition(
                        returnValue,
                        realFunction,
                        .noExpectedFunction,
                        &callArguments,
                        divot: exceptionData.divot,
                        divotStart: exceptionData.divotStart,
                        divotEnd: exceptionData.divotEnd,
                        .yes,
                        in: &context
                    )
                    callArguments.release(in: &self)
                } else {
                    // The call's arguments without the first, which becomes `this`: none.
                    let remainingArguments = ArgumentsNode(listNode: first.next, hasAssignments: call.args.hasAssignments)
                    let realFunction = requiredRegister(move(tempDestination(dst, in: &context), base, in: &context))
                    scratch.registers.retainUse(realFunction)
                    defer { scratch.registers.releaseUse(realFunction) }
                    var callArguments = CallArguments(&self, remainingArguments, in: &context)
                    emitNode(callArguments.thisRegister, first.expr, in: &context)
                    emitCallInTailPosition(
                        returnValue,
                        realFunction,
                        .noExpectedFunction,
                        &callArguments,
                        divot: exceptionData.divot,
                        divotStart: exceptionData.divotStart,
                        divotEnd: exceptionData.divotEnd,
                        .yes,
                        in: &context
                    )
                    callArguments.release(in: &self)
                }
            } else {
                let realFunction = requiredRegister(move(tempDestination(dst, in: &context), base, in: &context))
                scratch.registers.retainUse(realFunction)
                defer { scratch.registers.releaseUse(realFunction) }
                var callArguments = CallArguments(&self, call.args, in: &context)
                emitLoadUndefined(callArguments.thisRegister, in: &context)
                emitCallInTailPosition(
                    returnValue,
                    realFunction,
                    .noExpectedFunction,
                    &callArguments,
                    divot: exceptionData.divot,
                    divotStart: exceptionData.divotStart,
                    divotEnd: exceptionData.divotEnd,
                    .yes,
                    in: &context
                )
                callArguments.release(in: &self)
            }
        } else {
            guard let list = call.args.listNode, var arguments = argumentListNode(list).next else {
                preconditionFailure("apply's non-trivial arguments have a second argument")
            }
            let realFunction = requiredRegister(move(tempDestination(dst, in: &context), base, in: &context))
            scratch.registers.retainUse(realFunction)
            defer { scratch.registers.releaseUse(realFunction) }
            let thisRegister = retain(emitNode(argumentListNode(list).expr, in: &context))
            defer { release(thisRegister) }
            let argumentsRegister = retain(emitNode(argumentListNode(arguments).expr, in: &context))
            defer { release(argumentsRegister) }

            // Function.prototype.apply ignores extra arguments, but we still
            // need to evaluate them for side effects.
            while let next = argumentListNode(arguments).next {
                arguments = next
                emitNode(argumentListNode(arguments).expr, in: &context)
            }

            emitCallVarargsInTailPosition(
                returnValue,
                realFunction,
                thisRegister: thisRegister,
                arguments: argumentsRegister,
                firstFreeRegister: newTemporary(in: &context),
                firstVarArgOffset: 0,
                divot: exceptionData.divot,
                divotStart: exceptionData.divotStart,
                divotEnd: exceptionData.divotEnd,
                .yes,
                in: &context
            )
        }
        if emitCallCheck {
            emitJump(end, in: &context)
            emitLabel(realCall, in: &context)
            do {
                var callArguments = CallArguments(&self, call.args, in: &context)
                move(callArguments.thisRegister, base, in: &context)
                emitCallInTailPosition(
                    returnValue,
                    requiredRegister(function),
                    .noExpectedFunction,
                    &callArguments,
                    divot: exceptionData.divot,
                    divotStart: exceptionData.divotStart,
                    divotEnd: exceptionData.divotEnd,
                    .yes,
                    in: &context
                )
                callArguments.release(in: &self)
            }
            emitLabel(end, in: &context)
        }
        emitProfileType(returnValue, startDivot: exceptionData.divotStart, endDivot: exceptionData.divotEnd, in: &context)
        return returnValue
    }

    fileprivate mutating func emitReflectConstructFunctionCallDotBytecode(
        _ call: FunctionCallDotNode,
        _ dst: RegisterID?,
        in context: inout GeneratorContext
    ) -> RegisterID? {
        guard let list = call.args.listNode, let argumentsList = argumentListNode(list).next else {
            preconditionFailure("Reflect.construct's call has at least two arguments")
        }
        let newTargetNode = argumentListNode(argumentsList).next

        let function = tempDestination(dst, in: &context)
        scratch.registers.retainUse(function)
        defer { scratch.registers.releaseUse(function) }
        let returnValue = finalDestination(dst, function, in: &context)
        scratch.registers.retainUse(returnValue)
        defer { scratch.registers.releaseUse(returnValue) }

        var argumentCount: UInt32 = 0
        var argument: ExprID? = list
        while let current = argument {
            argumentCount += 1
            argument = argumentListNode(current).next
        }
        var callArguments = CallArguments(&self, nil, additionalArguments: argumentCount, in: &context)

        emitNode(callArguments.thisRegister, call.base, in: &context)
        if arena[call.base].isOptionalChainBase {
            emitOptionalCheck(callArguments.thisRegister, in: &context)
        }
        let exceptionData = call.exceptionData
        emitExpressionInfo(
            divot: exceptionData.subexpressionDivot,
            divotStart: exceptionData.subexpressionStart,
            divotEnd: exceptionData.subexpressionEnd,
            in: &context
        )
        _ = emitGetById(function, base: callArguments.thisRegister, property: context.commonIdentifier(.Construct), in: &context)
        if call.isOptionalCall {
            emitOptionalCheck(function, in: &context)
        }

        let target = callArguments.argumentRegister(0)
        let argumentsListRegister = callArguments.argumentRegister(1)
        let newTarget = newTargetNode != nil ? callArguments.argumentRegister(2) : target

        emitNode(target, argumentListNode(list).expr, in: &context)
        var constructArguments: CallArguments?
        let argumentsListExpression = argumentListNode(argumentsList).expr
        if case .array(let array) = arena[argumentsListExpression].kind, isSimpleArray(array) {
            var elementCount: UInt32 = 0
            var element = array.elements
            while let current = element {
                elementCount += 1
                element = arena[current].next
            }
            let arguments = CallArguments(&self, nil, additionalArguments: elementCount, in: &context)
            var elementIndex = 0
            element = array.elements
            while let current = element {
                emitNode(arguments.argumentRegister(elementIndex), arena[current].value, in: &context)
                elementIndex += 1
                element = arena[current].next
            }
            constructArguments = consume arguments
        } else {
            emitNode(argumentsListRegister, argumentsListExpression, in: &context)
        }
        var argumentIndex = 2
        argument = newTargetNode
        while let current = argument {
            emitNode(callArguments.argumentRegister(argumentIndex), argumentListNode(current).expr, in: &context)
            argumentIndex += 1
            argument = argumentListNode(current).next
        }

        let realCall = newLabel()
        defer { sink.labels.releaseUse(realCall) }
        let end = newLabel()
        defer { sink.labels.releaseUse(end) }
        emitDebugHook(JSC.WillExecuteExpression, exceptionData.divotStart, in: &context)
        emitJumpIfNotReflectConstruct(function, realCall, in: &context)
        emitJumpIfFalse(emitIsConstructor(newTemporary(in: &context), target, in: &context), realCall, in: &context)
        if newTargetNode != nil {
            emitJumpIfFalse(emitIsConstructor(newTemporary(in: &context), newTarget, in: &context), realCall, in: &context)
        }
        if var arguments = constructArguments.take() {
            emitConstruct(
                returnValue,
                target,
                lazyThis: newTarget,
                .noExpectedFunction,
                &arguments,
                divot: exceptionData.divot,
                divotStart: exceptionData.divotStart,
                divotEnd: exceptionData.divotEnd,
                in: &context
            )
            constructArguments = consume arguments
        } else {
            if !arena[argumentsListExpression].isArrayLiteral {
                emitJumpIfFalse(emitIsObject(newTemporary(in: &context), argumentsListRegister, in: &context), realCall, in: &context)
            }
            emitConstructVarargs(
                returnValue,
                target,
                thisRegister: newTarget,
                arguments: argumentsListRegister,
                firstFreeRegister: newTemporary(in: &context),
                firstVarArgOffset: 0,
                divot: exceptionData.divot,
                divotStart: exceptionData.divotStart,
                divotEnd: exceptionData.divotEnd,
                .no,
                in: &context
            )
        }
        emitJump(end, in: &context)

        emitLabel(realCall, in: &context)
        if var arguments = constructArguments.take() {
            _ = emitNewArrayByReversingArguments(argumentsListRegister, &arguments, in: &context)
            constructArguments = consume arguments
        }
        let result = emitCallInTailPosition(
            returnValue,
            function,
            .noExpectedFunction,
            &callArguments,
            divot: exceptionData.divot,
            divotStart: exceptionData.divotStart,
            divotEnd: exceptionData.divotEnd,
            .yes,
            in: &context
        )
        emitLabel(end, in: &context)
        emitProfileType(returnValue, startDivot: exceptionData.divotStart, endDivot: exceptionData.divotEnd, in: &context)
        if var arguments = constructArguments.take() {
            arguments.release(in: &self)
        }
        callArguments.release(in: &self)
        return result
    }
}

// MARK: Property lists

extension BytecodeGenerator {
    fileprivate func propertyListNode(_ node: ExprID) -> PropertyListNode {
        guard case .propertyList(let list) = arena[node].kind else {
            preconditionFailure("a property list holds only property list nodes")
        }
        return list
    }

    // `*node.name()`: the C++ dereferences the name of a property that has one.
    fileprivate func requiredName(_ property: PropertyNode) -> JSC.JSParseIdentifier {
        guard let name = property.name else {
            preconditionFailure("a null property name where the C++ dereferences one")
        }
        return name
    }

    // PropertyNode::isUnderscoreProtoSetter(vm, node).
    fileprivate mutating func isUnderscoreProtoSetter(_ property: PropertyNode, in context: inout GeneratorContext) -> Bool {
        let underscoreProtoKey = key(.underscoreProto, in: &context).rawValue
        return property.isUnderscoreProtoSetter(
            underscoreProtoKey: underscoreProtoKey,
            identifierKey: { name in keys.key(of: name, in: &context).rawValue }
        )
    }

    // emitPutHomeObject
    mutating func emitPutHomeObject(_ function: RegisterID, _ homeObject: RegisterID, in context: inout GeneratorContext) {
        emitPutById(function, property: context.commonIdentifier(.HomeObjectPrivateName), value: homeObject, in: &context)
    }

    // needsHomeObject
    fileprivate mutating func needsHomeObject(_ node: ExprID, in context: inout GeneratorContext) -> Bool {
        switch arena[node].kind {
        case .funcExpr(let function), .arrowFuncExpr(let function), .methodDefinition(let function):
            return context.functionMetadataSuperBinding(function.metadata.index) == .Needed
        default:
            return false
        }
    }

    // PropertyListNode::emitDeclarePrivateFieldNames
    mutating func emitDeclarePrivateFieldNames(_ list: ExprID, scope: RegisterID, in context: inout GeneratorContext) {
        // Walk the list and declare any Private property names (e.g. `#foo`) in the provided scope.
        var createPrivateSymbol: RegisterID?
        defer { release(createPrivateSymbol) }
        var p: ExprID? = list
        while let current = p {
            let item = propertyListNode(current)
            p = item.next
            let node = arena[item.node]
            if node.type.contains(.privateField) {
                if createPrivateSymbol == nil {
                    createPrivateSymbol = retain(moveLinkTimeConstant(nil, .createPrivateSymbol, in: &context))
                }
                let function = requiredRegister(createPrivateSymbol)

                var arguments = CallArguments(&self, nil, additionalArguments: 1, in: &context)
                emitLoadUndefined(arguments.thisRegister, in: &context)
                let name = identifier(requiredName(node), in: &context)
                emitLoad(arguments.argumentRegister(0), name, in: &context)
                let position = arena[list].position
                let symbol = emitCall(
                    finalDestination(nil, function, in: &context),
                    function,
                    .noExpectedFunction,
                    &arguments,
                    divot: position,
                    divotStart: position,
                    divotEnd: position,
                    .no,
                    in: &context
                )
                scratch.registers.retainUse(symbol)

                let variable = variable(name, in: &context)
                emitPutToScope(scope, variable, value: symbol, JSC.DoNotThrowIfNotFound, .ConstInitialization, in: &context)
                scratch.registers.releaseUse(symbol)
                arguments.release(in: &self)
            }
        }
    }

    // PropertyListNode::emitBytecode(generator, dst): an object literal's properties.
    @inline(never)
    mutating func emitPropertyListBytecode(_ node: ExprID, _ dst: RegisterID?, in context: inout GeneratorContext) -> RegisterID? {
        var instanceElementDefinitions: [ClassElementDefinition] = []
        var staticElementDefinitions: [ClassElementDefinition] = []
        let result = emitPropertyList(
            node,
            dstOrConstructor: dst,
            prototype: nil,
            instanceElementDefinitions: &instanceElementDefinitions,
            staticElementDefinitions: &staticElementDefinitions,
            in: &context
        )
        // The C++ passes no element vectors here, and asserts them where it appends.
        assert(instanceElementDefinitions.isEmpty && staticElementDefinitions.isEmpty)
        return result
    }

    // PropertyListNode::emitBytecode(generator, constructor, prototype, ...): a class's elements.
    mutating func emitClassElementsBytecode(
        _ node: ExprID,
        constructor: RegisterID,
        prototype: RegisterID,
        instanceElementDefinitions: inout [ClassElementDefinition],
        staticElementDefinitions: inout [ClassElementDefinition],
        in context: inout GeneratorContext
    ) -> RegisterID? {
        emitPropertyList(
            node,
            dstOrConstructor: constructor,
            prototype: prototype,
            instanceElementDefinitions: &instanceElementDefinitions,
            staticElementDefinitions: &staticElementDefinitions,
            in: &context
        )
    }

    // makeClassElementDefinition
    fileprivate mutating func makeClassElementDefinition(_ p: ExprID, in context: inout GeneratorContext) -> ClassElementDefinition {
        let node = arena[propertyListNode(p).node]
        let initializerPosition = node.assign.map { arena[$0].position }

        let kind: ClassElementDefinition.Kind
        if node.isStaticClassBlock {
            kind = .staticInitializationBlock
        } else if node.hasComputedName {
            kind = .fieldWithComputedPropertyKey
        } else if node.isPrivate {
            kind = .fieldWithPrivatePropertyKey
        } else {
            kind = .fieldWithLiteralPropertyKey
        }

        return ClassElementDefinition(
            ident: identifier(requiredName(node), in: &context),
            position: arena[p].position,
            initializerPosition: initializerPosition,
            kind: kind
        )
    }

    // A getter and a setter of one name, the GetterSetterMap's value.
    fileprivate struct GetterSetterPair {
        var first: ClassElementID
        var second: ClassElementID?
    }

    fileprivate mutating func emitPropertyList(
        _ list: ExprID,
        dstOrConstructor: RegisterID?,
        prototype: RegisterID?,
        instanceElementDefinitions: inout [ClassElementDefinition],
        staticElementDefinitions: inout [ClassElementDefinition],
        in context: inout GeneratorContext
    ) -> RegisterID? {
        if propertyListNode(list).hasPrivateAccessors {
            emitPrivateAccessors(list, dstOrConstructor: dstOrConstructor, prototype: prototype, in: &context)
        }

        var p: ExprID? = list
        var dst: RegisterID?

        // Fast case: this loop just handles regular value properties.
        while let current = p, arena[propertyListNode(current).node].type.contains(.constant) {
            let item = propertyListNode(current)
            p = item.next
            let node = arena[item.node]
            dst = node.isInstanceClassProperty ? prototype : dstOrConstructor

            if !node.type.isDisjoint(with: [.privateGetter, .privateSetter]) {
                continue
            }

            if node.isComputedClassField {
                emitSaveComputedFieldName(item.node, in: &context)
            }

            if node.isInstanceClassField && !node.type.contains(.privateMethod) {
                instanceElementDefinitions.append(makeClassElementDefinition(current, in: &context))
                continue
            }

            if node.isStaticClassElement {
                staticElementDefinitions.append(makeClassElementDefinition(current, in: &context))
                continue
            }

            emitPutConstantProperty(list, requiredRegister(dst), item.node, in: &context)
        }

        // Were there any get/set properties?
        if let remaining = p {
            // Build a list of getter/setter pairs to try to put them at the same time. If we encounter
            // a constant property by the same name as accessor or a computed property or a spread,
            // just emit everything as that may override previous values.
            var canOverrideProperties = false

            // Looked up by name only, never iterated: their order does not reach the bytecode.
            var instanceMap: [IdentifierKey: GetterSetterPair] = [:]
            var staticMap: [IdentifierKey: GetterSetterPair] = [:]

            // Build a map, pairing get/set values together.
            var q: ExprID? = remaining
            while let current = q {
                let item = propertyListNode(current)
                q = item.next
                let node = arena[item.node]
                if node.type.contains(.computed) || node.type.contains(.spread) {
                    canOverrideProperties = true
                    break
                }

                let name = key(of: requiredName(node), in: &context)
                let existing = node.isStaticClassProperty ? staticMap[name] : instanceMap[name]
                if node.type.contains(.constant) {
                    if existing != nil {
                        canOverrideProperties = true
                        break
                    }
                    continue
                }

                // Duplicates are possible.
                var pair = GetterSetterPair(first: item.node, second: nil)
                if var resultPair = existing {
                    if arena[resultPair.first].type == node.type {
                        arena.modify(resultPair.first) { $0.setIsOverriddenByDuplicate() }
                        resultPair.first = item.node
                    } else {
                        if let second = resultPair.second {
                            arena.modify(second) { $0.setIsOverriddenByDuplicate() }
                        }
                        resultPair.second = item.node
                    }
                    pair = resultPair
                }
                if node.isStaticClassProperty {
                    staticMap[name] = pair
                } else {
                    instanceMap[name] = pair
                }
            }

            // Iterate over the remaining properties in the list.
            p = remaining
            while let current = p {
                let item = propertyListNode(current)
                p = item.next
                let node = arena[item.node]
                dst = node.isInstanceClassProperty ? prototype : dstOrConstructor

                if node.isComputedClassField {
                    emitSaveComputedFieldName(item.node, in: &context)
                }

                if !node.type.isDisjoint(with: [.privateGetter, .privateSetter]) {
                    continue
                }

                if node.isInstanceClassField {
                    assert(node.type.contains(.constant))
                    instanceElementDefinitions.append(makeClassElementDefinition(current, in: &context))
                    continue
                }

                if node.isStaticClassElement {
                    staticElementDefinitions.append(makeClassElementDefinition(current, in: &context))
                    continue
                }

                let dst = requiredRegister(dst)

                // Handle regular values.
                if node.type.contains(.constant) {
                    emitPutConstantProperty(list, dst, item.node, in: &context)
                    continue
                } else if node.type.contains(.spread) {
                    emitNode(dst, requiredExpression(node.assign), in: &context)
                    continue
                }

                let assign = requiredExpression(node.assign)
                let value = requiredRegister(emitNode(assign, in: &context))
                scratch.registers.retainUse(value)
                defer { scratch.registers.releaseUse(value) }
                if needsHomeObject(assign, in: &context) {
                    emitPutHomeObject(value, dst, in: &context)
                }

                let attributes =
                    node.isClassProperty
                    ? JSC.PropertyAttribute.Accessor.rawValue | JSC.PropertyAttribute.DontEnum.rawValue
                    : JSC.PropertyAttribute.Accessor.rawValue

                assert(!node.type.isDisjoint(with: [.getter, .setter]))

                // This is a get/set property which may be overridden by a computed property or spread later.
                if canOverrideProperties {
                    // Computed accessors.
                    if node.type.contains(.computed) {
                        var propertyName = retain(emitNode(requiredExpression(node.expressionName), in: &context))
                        defer { release(propertyName) }
                        if shouldSetFunctionName(assign, in: &context) {
                            let propertyKey = emitToPropertyKey(newTemporary(in: &context), requiredRegister(propertyName), in: &context)
                            scratch.registers.retainUse(propertyKey)
                            release(propertyName)
                            propertyName = propertyKey
                            emitSetFunctionName(value, propertyKey, in: &context)
                        }
                        if node.type.contains(.getter) {
                            emitPutGetterByVal(
                                dst,
                                property: requiredRegister(propertyName),
                                propertyDescriptorOptions: attributes,
                                getter: value,
                                in: &context
                            )
                        } else {
                            emitPutSetterByVal(
                                dst,
                                property: requiredRegister(propertyName),
                                propertyDescriptorOptions: attributes,
                                setter: value,
                                in: &context
                            )
                        }
                        continue
                    }

                    let name = identifier(requiredName(node), in: &context)
                    if node.type.contains(.getter) {
                        emitPutGetterById(dst, property: name, propertyDescriptorOptions: attributes, getter: value, in: &context)
                    } else {
                        emitPutSetterById(dst, property: name, propertyDescriptorOptions: attributes, setter: value, in: &context)
                    }
                    continue
                }

                // This is a get/set property pair.
                let name = identifier(requiredName(node), in: &context)
                guard
                    let pair = node.isStaticClassProperty
                        ? staticMap[key(of: name, in: &context)] : instanceMap[key(of: name, in: &context)]
                else {
                    preconditionFailure("every accessor is in its map")
                }

                // Was this already generated as a part of its partner?
                if pair.second == item.node || node.isOverriddenByDuplicate {
                    continue
                }

                // Generate the paired node now.
                var getterReg: RegisterID?
                var setterReg: RegisterID?
                var secondReg: RegisterID?
                defer {
                    release(setterReg)
                    release(getterReg)
                }

                if node.type.contains(.getter) {
                    getterReg = retain(value)
                    if let second = pair.second {
                        assert(arena[second].type.contains(.setter))
                        setterReg = retain(emitNode(requiredExpression(arena[second].assign), in: &context))
                        secondReg = setterReg
                    } else {
                        setterReg = retain(emitLoadUndefined(nil, in: &context))
                    }
                } else {
                    assert(node.type.contains(.setter))
                    setterReg = retain(value)
                    if let second = pair.second {
                        assert(arena[second].type.contains(.getter))
                        getterReg = retain(emitNode(requiredExpression(arena[second].assign), in: &context))
                        secondReg = getterReg
                    } else {
                        getterReg = retain(emitLoadUndefined(nil, in: &context))
                    }
                }

                if let second = pair.second {
                    if needsHomeObject(requiredExpression(arena[second].assign), in: &context) {
                        emitPutHomeObject(requiredRegister(secondReg), dst, in: &context)
                    }
                }

                emitPutGetterSetter(
                    dst,
                    property: name,
                    attributes: attributes,
                    getter: requiredRegister(getterReg),
                    setter: requiredRegister(setterReg),
                    in: &context
                )
            }
        }

        return dstOrConstructor
    }

    // The private accessors of a class: each name's getter and setter, stored in one object.
    fileprivate mutating func emitPrivateAccessors(
        _ list: ExprID,
        dstOrConstructor: RegisterID?,
        prototype: RegisterID?,
        in context: inout GeneratorContext
    ) {
        // The C++ iterates a HashMap<UniquedStringImpl*, GetterSetterPair, IdentifierRepHash>, so the accessors are
        // declared in its table's order, which the private names' symbol hashes decide. The context builds the same
        // table from the names in list order and returns its order; the pairs are looked up by name.
        var pairs: [GetterSetterPair] = []
        var pairIndex: [IdentifierKey: Int] = [:]
        var p: ExprID? = list
        while let current = p {
            let item = propertyListNode(current)
            p = item.next
            let node = arena[item.node]
            if node.type.isDisjoint(with: [.privateGetter, .privateSetter]) {
                continue
            }

            // We group private getters and setters to store them in a object
            let name = identifier(requiredName(node), in: &context)
            context.identifierListAppend(name)
            // If the map already contains an element with node->name(),
            // we need to store this node in the second part.
            if let index = pairIndex[key(of: name, in: &context)] {
                pairs[index].second = item.node
            } else {
                pairIndex[key(of: name, in: &context)] = pairs.count
                pairs.append(GetterSetterPair(first: item.node, second: nil))
            }
        }
        let count = context.takeIdentifierListAsPrivateAccessorOrder()
        let order = (0..<count).map { key(of: context.snapshotName($0), in: &context) }

        // Then we declare private accessors
        for name in order {
            guard let index = pairIndex[name] else {
                preconditionFailure("the private accessor order holds only the list's names")
            }
            // FIXME: Use GetterSetter to store private accessors
            // https://bugs.webkit.org/show_bug.cgi?id=221915
            let getterSetterObj = emitNewObject(newTemporary(in: &context), in: &context)
            scratch.registers.retainUse(getterSetterObj)
            defer { scratch.registers.releaseUse(getterSetterObj) }
            let pair = pairs[index]

            emitPutPrivateAccessor(
                pair.first,
                into: getterSetterObj,
                dstOrConstructor: dstOrConstructor,
                prototype: prototype,
                in: &context
            )

            if let second = pair.second {
                emitPutPrivateAccessor(
                    second,
                    into: getterSetterObj,
                    dstOrConstructor: dstOrConstructor,
                    prototype: prototype,
                    in: &context
                )
            }

            let variable = variable(identifier(requiredName(arena[pair.first]), in: &context), in: &context)
            emitPutToScope(
                scopeRegister,
                variable,
                value: getterSetterObj,
                JSC.DoNotThrowIfNotFound,
                .ConstInitialization,
                in: &context
            )
        }
    }

    // emitPutAccessor
    fileprivate mutating func emitPutPrivateAccessor(
        _ propertyNode: ClassElementID,
        into getterSetterObj: RegisterID,
        dstOrConstructor: RegisterID?,
        prototype: RegisterID?,
        in context: inout GeneratorContext
    ) {
        let node = arena[propertyNode]
        let base = node.isInstanceClassProperty ? prototype : dstOrConstructor

        let value = requiredRegister(emitNode(requiredExpression(node.assign), in: &context))
        scratch.registers.retainUse(value)
        defer { scratch.registers.releaseUse(value) }
        if node.needsSuperBinding {
            emitPutHomeObject(value, requiredRegister(base), in: &context)
        }
        let setterOrGetterIdent =
            node.type.contains(.privateGetter)
            ? context.commonIdentifier(.GetPrivateName)
            : context.commonIdentifier(.SetPrivateName)
        emitDirectPutById(getterSetterObj, property: setterOrGetterIdent, value: value, in: &context)
    }

    // PropertyListNode::emitPutConstantProperty; `list` is the list emitting it, whose position the C++'s m_position is.
    fileprivate mutating func emitPutConstantProperty(
        _ list: ExprID,
        _ newObj: RegisterID,
        _ property: ClassElementID,
        in context: inout GeneratorContext
    ) {
        let node = arena[property]
        // Private fields are handled in a synthetic classFieldInitializer function, not here.
        assert(!node.type.contains(.privateField))

        let position = arena[list].position
        let assign = requiredExpression(node.assign)
        if isUnderscoreProtoSetter(node, in: &context) {
            let prototype = requiredRegister(emitNode(assign, in: &context))
            scratch.registers.retainUse(prototype)
            defer { scratch.registers.releaseUse(prototype) }
            _ = emitDirectSetPrototypeOf(
                .ignore,
                base: newObj,
                prototype: prototype,
                divot: position,
                divotStart: position,
                divotEnd: position,
                in: &context
            )
            return
        }

        let shouldSetFunctionName = shouldSetFunctionName(assign, in: &context)

        var propertyName: RegisterID?
        defer { release(propertyName) }
        if node.name == nil {
            propertyName = retain(newTemporary(in: &context))
            let expression = requiredExpression(node.expressionName)
            if shouldSetFunctionName {
                emitToPropertyKey(requiredRegister(propertyName), requiredRegister(emitNode(expression, in: &context)), in: &context)
            } else {
                emitNode(propertyName, expression, in: &context)
            }
        }

        let value = requiredRegister(emitNode(assign, in: &context))
        scratch.registers.retainUse(value)
        defer { scratch.registers.releaseUse(value) }
        if needsHomeObject(assign, in: &context) {
            emitPutHomeObject(value, newObj, in: &context)
        }

        if node.isClassProperty {
            assert(node.needsSuperBinding)
            assert(!node.type.contains(.privateSetter))
            assert(!node.type.contains(.privateGetter))

            if node.type.contains(.privateMethod) {
                let variable = variable(identifier(requiredName(node), in: &context), in: &context)
                emitPutToScope(scopeRegister, variable, value: value, JSC.DoNotThrowIfNotFound, .ConstInitialization, in: &context)
                return
            }

            if let name = node.name {
                let loaded = retain(emitLoad(nil, identifier(name, in: &context), in: &context))
                release(propertyName)
                propertyName = loaded
            }

            if shouldSetFunctionName {
                emitSetFunctionName(value, requiredRegister(propertyName), in: &context)
            }
            emitCallDefineProperty(
                newObj,
                propertyNameRegister: requiredRegister(propertyName),
                valueRegister: value,
                getterRegister: nil,
                setterRegister: nil,
                options: BytecodeGenerator.PropertyDescriptorOption.propertyConfigurable.rawValue
                    | BytecodeGenerator.PropertyDescriptorOption.propertyWritable.rawValue,
                position,
                in: &context
            )
            return
        }

        if let name = node.name {
            assert(propertyName == nil)
            let identifier = identifier(name, in: &context)
            guard let index = Optional(fromCxx: context.parseIndex(identifier)) else {
                emitDirectPutById(newObj, property: identifier, value: value, in: &context)
                return
            }

            let loaded = retain(emitLoad(nil, GeneratorContext.encodedNumber(index), in: &context))
            release(propertyName)
            propertyName = loaded
            emitDirectPutByVal(newObj, property: requiredRegister(propertyName), value: value, in: &context)
            return
        }

        if shouldSetFunctionName {
            emitSetFunctionName(value, requiredRegister(propertyName), in: &context)
        }
        emitDirectPutByVal(newObj, property: requiredRegister(propertyName), value: value, in: &context)
    }

    // PropertyListNode::emitSaveComputedFieldName
    fileprivate mutating func emitSaveComputedFieldName(_ property: ClassElementID, in context: inout GeneratorContext) {
        let node = arena[property]
        assert(node.isComputedClassField)

        // The 'name' refers to a synthetic private name in the class scope, where the property key is saved for later use.
        let description = identifier(requiredName(node), in: &context)
        let variable = variable(description, in: &context)
        assert(variable.local == nil)

        let propertyExpr = requiredRegister(emitNode(requiredExpression(node.expressionName), in: &context))
        scratch.registers.retainUse(propertyExpr)
        defer { scratch.registers.releaseUse(propertyExpr) }
        let propertyName = emitToPropertyKey(newTemporary(in: &context), propertyExpr, in: &context)
        scratch.registers.retainUse(propertyName)
        defer { scratch.registers.releaseUse(propertyName) }

        if node.isStaticClassField {
            let validPropertyNameLabel = newLabel()
            defer { sink.labels.releaseUse(validPropertyNameLabel) }
            let prototypeString = requiredRegister(
                emitLoad(nil, addStringConstant(context.commonIdentifier(.Prototype), in: &context), in: &context)
            )
            scratch.registers.retainUse(prototypeString)
            defer { scratch.registers.releaseUse(prototypeString) }
            let isPrototype = emitBinaryOp(
                OpStricteq.opcodeID,
                dst: newTemporary(in: &context),
                prototypeString,
                propertyName,
                JSC.OperandTypes(JSC.ResultType.stringType(), JSC.ResultType.stringType()),
                in: &context
            )
            emitJumpIfFalse(isPrototype, validPropertyNameLabel, in: &context)
            emitThrowTypeError(.staticFieldNamedPrototype, in: &context)
            emitLabel(validPropertyNameLabel, in: &context)
        }

        let scope = retain(emitResolveScope(nil, variable, in: &context))
        defer { release(scope) }
        emitPutToScope(scope, variable, value: propertyName, JSC.ThrowIfNotFound, .ConstInitialization, in: &context)
    }
}

// MARK: Optional chains

extension BytecodeGenerator {
    fileprivate mutating func emitOptionalChainBytecode(
        _ optionalChain: OptionalChainNode,
        _ dst: RegisterID?,
        in context: inout GeneratorContext
    ) -> RegisterID? {
        let finalDest = finalDestination(dst, in: &context)
        scratch.registers.retainUse(finalDest)
        defer { scratch.registers.releaseUse(finalDest) }
        if optionalChain.isOutermost {
            pushOptionalChainTarget()
        }
        emitNodeInTailPosition(finalDest, optionalChain.expr, in: &context)
        if optionalChain.isOutermost {
            popOptionalChainTarget(finalDest, isDelete: arena[optionalChain.expr].isDeleteNode, in: &context)
        }
        return finalDest
    }

    mutating func emitOptionalChainCallee(
        _ optionalChain: OptionalChainNode,
        function: RegisterID,
        thisRegister: RegisterID,
        in context: inout GeneratorContext
    ) {
        assert(optionalChain.isOutermost)
        pushOptionalChainTarget()
        if case .bracketAccessor(let bracket) = arena[optionalChain.expr].kind {
            assert(!arena[bracket.base].isSuperNode)
            emitNode(thisRegister, bracket.base, in: &context)
            if arena[bracket.base].isOptionalChainBase {
                emitOptionalCheck(thisRegister, in: &context)
            }
            let exceptionData = bracket.exceptionData
            if let name = nonIndexStringElement(bracket.subscript, in: &context) {
                emitExpressionInfo(
                    divot: exceptionData.divot,
                    divotStart: exceptionData.divotStart,
                    divotEnd: exceptionData.divotEnd,
                    in: &context
                )
                _ = emitGetById(function, base: thisRegister, property: name, in: &context)
            } else {
                let property = retain(emitNodeForProperty(bracket.subscript, in: &context))
                defer { release(property) }
                emitExpressionInfo(
                    divot: exceptionData.divot,
                    divotStart: exceptionData.divotStart,
                    divotEnd: exceptionData.divotEnd,
                    in: &context
                )
                _ = emitGetByVal(function, base: thisRegister, property: requiredRegister(property), in: &context)
            }
        } else {
            guard case .dotAccessor(let dot) = arena[optionalChain.expr].kind else {
                preconditionFailure("an optional chain callee is a bracket or dot accessor")
            }
            assert(!arena[dot.base].isSuperNode)
            emitNode(thisRegister, dot.base, in: &context)
            if arena[dot.base].isOptionalChainBase {
                emitOptionalCheck(thisRegister, in: &context)
            }
            let exceptionData = dot.exceptionData
            emitExpressionInfo(
                divot: exceptionData.divot,
                divotStart: exceptionData.divotStart,
                divotEnd: exceptionData.divotEnd,
                in: &context
            )
            emitGetPropertyValue(dot, at: arena[optionalChain.expr].position, function, base: thisRegister, in: &context)
        }

        let endLabel = newLabel()
        defer { sink.labels.releaseUse(endLabel) }
        emitJump(endLabel, in: &context)
        popOptionalChainTarget(in: &context)
        emitLoadUndefined(function, in: &context)
        emitLoadUndefined(thisRegister, in: &context)
        emitLabel(endLabel, in: &context)
    }

    mutating func emitOptionalChainBytecodeInConditionContext(
        _ node: ExprID,
        trueTarget: Label,
        falseTarget: Label,
        fallThroughMode: JSC.FallThroughMode,
        in context: inout GeneratorContext
    ) {
        guard case .optionalChain(let optionalChain) = arena[node].kind else {
            preconditionFailure("not an optional chain")
        }
        if arena[node].needsDebugHook {
            emitDebugHook(node, in: &context)
        }

        if arena[optionalChain.expr].isDeleteNode {
            emitExpressionBytecodeInConditionContext(
                node,
                trueTarget: trueTarget,
                falseTarget: falseTarget,
                fallThroughMode: fallThroughMode,
                in: &context
            )
            return
        }

        // Short-circuiting produces undefined, which is falsy. Route the optional
        // chain bail-out straight to falseTarget instead of materializing undefined.
        if optionalChain.isOutermost {
            pushOptionalChainTarget(falseTarget)
        }
        emitNodeInConditionContext(
            optionalChain.expr,
            trueTarget: trueTarget,
            falseTarget: falseTarget,
            fallThroughMode: fallThroughMode,
            in: &context
        )
        if optionalChain.isOutermost {
            discardOptionalChainTarget()
        }
    }
}
