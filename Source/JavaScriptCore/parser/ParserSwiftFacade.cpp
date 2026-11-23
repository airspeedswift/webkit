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

#include "config.h"
#include "ParserSwiftFacade.h"

#include "JSBigIntSwiftDigits.h" // JSCSwift-Swift.h declares the whole module's Swift, JSBigInt's, Temporal's and Yarr's too.
#include "JSCInlines.h"
#include "ParseHash.h"
#include "ParseInt.h"
#include "Parser.h"
#include "RegExpCache.h"
#include "TemporalSwiftBoundary.h"
#include "VariableEnvironmentInlines.h"
#include "YarrInterpreterSwiftTypes.h"
#include "YarrSyntaxChecker.h"
#include <wtf/DataLog.h>
#include <wtf/MonotonicTime.h>
#include <wtf/TZoneMallocInlines.h>
#include <wtf/unicode/CharacterNames.h>

#include "JSCSwift-Swift.h"

namespace JSC {

std::atomic<unsigned> globalParseCount { 0 };

// ASTBuilder's out-of-line members: compiled here, once, and called by the Swift through the facade, so the Swift
// does not compile the nodes they allocate (their vtables would name typeinfo that RTTI-less C++ never emits).

ExpressionNode* ASTBuilder::createDoubleExpr(const JSTokenLocation& location, double d)
{
    return new (m_parserArena) DoubleNode(location, d);
}

ExpressionNode* ASTBuilder::createIntegerExpr(const JSTokenLocation& location, double d)
{
    return new (m_parserArena) IntegerNode(location, d);
}

ExpressionNode* ASTBuilder::createBoolean(const JSTokenLocation& location, bool b)
{
    return new (m_parserArena) BooleanNode(location, b);
}

ExpressionNode* ASTBuilder::createFunctionExpr(const JSTokenLocation& location, const ParserFunctionInfo<ASTBuilder>& functionInfo)
{
    FuncExprNode* result = new (m_parserArena) FuncExprNode(location, *functionInfo.name, functionInfo.body,
        m_sourceCode->subExpression(functionInfo.startOffset, functionInfo.endOffset));
    functionInfo.body->setStartOffset(location.startOffset);
    return result;
}

ExpressionNode* ASTBuilder::createAsyncFunctionBody(const JSTokenLocation& location, const ParserFunctionInfo<ASTBuilder>& functionInfo, SourceParseMode parseMode, const Identifier& name)
{
    if (parseMode == SourceParseMode::AsyncArrowFunctionBodyMode) {
        SourceCode source = m_sourceCode->subExpression(functionInfo.startOffset, functionInfo.body->isArrowFunctionBodyExpression() ? functionInfo.endOffset - 1 : functionInfo.endOffset);
        FuncExprNode* result = new (m_parserArena) FuncExprNode(location, *functionInfo.name, functionInfo.body, source);
        if (!name.isNull())
            result->metadata()->setEcmaName(name);
        functionInfo.body->setStartOffset(location.startOffset);
        return result;
    }
    FuncExprNode* result =  static_cast<FuncExprNode*>(createFunctionExpr(location, functionInfo));
    if (!name.isNull())
        result->metadata()->setEcmaName(name);
    return result;
}

ExpressionNode* ASTBuilder::createMethodDefinition(const JSTokenLocation& location, const ParserFunctionInfo<ASTBuilder>& functionInfo)
{
    MethodDefinitionNode* result = new (m_parserArena) MethodDefinitionNode(location, *functionInfo.name, functionInfo.body,
        m_sourceCode->subExpression(functionInfo.startOffset, functionInfo.endOffset));
    functionInfo.body->setStartOffset(location.startOffset);
    return result;
}

ExpressionNode* ASTBuilder::createArrowFunctionExpr(const JSTokenLocation& location, const ParserFunctionInfo<ASTBuilder>& functionInfo)
{
    usesArrowFunction();
    SourceCode source = m_sourceCode->subExpression(functionInfo.startOffset, functionInfo.body->isArrowFunctionBodyExpression() ? functionInfo.endOffset - 1 : functionInfo.endOffset);
    ArrowFuncExprNode* result = new (m_parserArena) ArrowFuncExprNode(location, *functionInfo.name, functionInfo.body, source);
    functionInfo.body->setStartOffset(location.startOffset);
    return result;
}

PropertyNode* ASTBuilder::createGetterOrSetterProperty(const JSTokenLocation& location, PropertyNode::Type type,
    const Identifier* name, const ParserFunctionInfo<ASTBuilder>& functionInfo, ClassElementTag tag)
{
    ASSERT(name);
    functionInfo.body->setStartOffset(location.startOffset);
    functionInfo.body->setEcmaName(*name);
    SourceCode source = m_sourceCode->subExpression(functionInfo.startOffset, functionInfo.endOffset);
    MethodDefinitionNode* methodDef = new (m_parserArena) MethodDefinitionNode(location, m_vm.propertyNames->nullIdentifier, functionInfo.body, source);
    return new (m_parserArena) PropertyNode(*name, methodDef, type, SuperBinding::Needed, tag);
}

PropertyNode* ASTBuilder::createGetterOrSetterProperty(const JSTokenLocation& location, PropertyNode::Type type,
    ExpressionNode* name, const ParserFunctionInfo<ASTBuilder>& functionInfo, ClassElementTag tag)
{
    ASSERT(name);
    functionInfo.body->setStartOffset(location.startOffset);
    SourceCode source = m_sourceCode->subExpression(functionInfo.startOffset, functionInfo.endOffset);
    MethodDefinitionNode* methodDef = new (m_parserArena) MethodDefinitionNode(location, m_vm.propertyNames->nullIdentifier, functionInfo.body, source);
    return new (m_parserArena) PropertyNode(name, methodDef, type, SuperBinding::Needed, tag);
}

PropertyNode* ASTBuilder::createGetterOrSetterProperty(VM& vm, ParserArena& parserArena, const JSTokenLocation& location, PropertyNode::Type type,
    double name, const ParserFunctionInfo<ASTBuilder>& functionInfo, ClassElementTag tag)
{
    functionInfo.body->setStartOffset(location.startOffset);
    const Identifier& ident = parserArena.identifierArena().makeNumericIdentifier(vm, name);
    functionInfo.body->setEcmaName(ident);
    SourceCode source = m_sourceCode->subExpression(functionInfo.startOffset, functionInfo.endOffset);
    MethodDefinitionNode* methodDef = new (m_parserArena) MethodDefinitionNode(location, vm.propertyNames->nullIdentifier, functionInfo.body, source);
    return new (m_parserArena) PropertyNode(ident, methodDef, type, SuperBinding::Needed, tag);
}

ExpressionNode* ASTBuilder::createIntegerLikeNumber(const JSTokenLocation& location, double d)
{
    return new (m_parserArena) IntegerNode(location, d);
}

ExpressionNode* ASTBuilder::createDoubleLikeNumber(const JSTokenLocation& location, double d)
{
    return new (m_parserArena) DoubleNode(location, d);
}

ExpressionNode* ASTBuilder::makeTypeOfNode(const JSTokenLocation& location, ExpressionNode* expr, const JSTextPosition& start, const JSTextPosition& divot, const JSTextPosition& end)
{
    if (expr->isResolveNode()) {
        ResolveNode* resolve = static_cast<ResolveNode*>(expr);
        return new (m_parserArena) TypeOfResolveNode(location, resolve->identifier(), start, divot, end);
    }
    return new (m_parserArena) TypeOfValueNode(location, expr);
}

ExpressionNode* ASTBuilder::makeDeleteNode(const JSTokenLocation& location, ExpressionNode* expr, const JSTextPosition& start, const JSTextPosition& divot, const JSTextPosition& end)
{
    if (expr->isOptionalChain()) {
        OptionalChainNode* optionalChain = static_cast<OptionalChainNode*>(expr);
        if (optionalChain->expr()->isLocation()) {
            ASSERT(!optionalChain->expr()->isResolveNode());
            optionalChain->setExpr(makeDeleteNode(location, optionalChain->expr(), start, divot, end));
            return optionalChain;
        }
    }

    if (!expr->isLocation())
        return new (m_parserArena) DeleteValueNode(location, expr);
    if (expr->isResolveNode()) {
        ResolveNode* resolve = static_cast<ResolveNode*>(expr);
        return new (m_parserArena) DeleteResolveNode(location, resolve->identifier(), divot, start, end);
    }
    if (expr->isBracketAccessorNode()) {
        BracketAccessorNode* bracket = static_cast<BracketAccessorNode*>(expr);
        return new (m_parserArena) DeleteBracketNode(location, bracket->base(), bracket->subscript(), divot, start, end);
    }
    ASSERT(expr->isDotAccessorNode());
    checkArgumentsLengthModification(expr);
    DotAccessorNode* dot = static_cast<DotAccessorNode*>(expr);
    return new (m_parserArena) DeleteDotNode(location, dot->base(), dot->identifier(), divot, start, end);
}

ExpressionNode* ASTBuilder::makeNegateNode(const JSTokenLocation& location, ExpressionNode* n)
{
    if (n->isNumber()) {
        const NumberNode& numberNode = static_cast<const NumberNode&>(*n);
        return createNumberFromUnaryOperation(location, -numberNode.value(), numberNode);
    }

    if (n->isBigInt()) {
        const BigIntNode& bigIntNode = static_cast<const BigIntNode&>(*n);
        return createBigIntFromUnaryOperation(location, !bigIntNode.sign(), bigIntNode);
    }

    return new (m_parserArena) NegateNode(location, n);
}

ExpressionNode* ASTBuilder::makeBitwiseNotNode(const JSTokenLocation& location, ExpressionNode* expr)
{
    if (expr->isNumber())
        return createIntegerLikeNumber(location, ~toInt32(static_cast<NumberNode*>(expr)->value()));
    return new (m_parserArena) BitwiseNotNode(location, expr);
}

ExpressionNode* ASTBuilder::makePowNode(const JSTokenLocation& location, ExpressionNode* expr1, ExpressionNode* expr2, bool rightHasAssignments)
{
    if (expr1->isNumber() && expr2->isNumber()) {
        const NumberNode& numberExpr1 = static_cast<NumberNode&>(*expr1);
        const NumberNode& numberExpr2 = static_cast<NumberNode&>(*expr2);
        return createNumberFromBinaryOperation(location, operationMathPow(numberExpr1.value(), numberExpr2.value()), numberExpr1, numberExpr2);
    }

    return new (m_parserArena) PowNode(location, expr1, expr2, rightHasAssignments);
}

ExpressionNode* ASTBuilder::makeMultNode(const JSTokenLocation& location, ExpressionNode* expr1, ExpressionNode* expr2, bool rightHasAssignments)
{
    if (expr1->isNumber() && expr2->isNumber()) {
        const NumberNode& numberExpr1 = static_cast<NumberNode&>(*expr1);
        const NumberNode& numberExpr2 = static_cast<NumberNode&>(*expr2);
        return createNumberFromBinaryOperation(location, numberExpr1.value() * numberExpr2.value(), numberExpr1, numberExpr2);
    }

    if (expr1->isNumber() && static_cast<NumberNode*>(expr1)->value() == 1)
        return createUnaryPlus(location, expr2);

    if (expr2->isNumber() && static_cast<NumberNode*>(expr2)->value() == 1)
        return createUnaryPlus(location, expr1);

    return new (m_parserArena) MultNode(location, expr1, expr2, rightHasAssignments);
}

ExpressionNode* ASTBuilder::makeDivNode(const JSTokenLocation& location, ExpressionNode* expr1, ExpressionNode* expr2, bool rightHasAssignments)
{
    if (expr1->isNumber() && expr2->isNumber()) {
        const NumberNode& numberExpr1 = static_cast<NumberNode&>(*expr1);
        const NumberNode& numberExpr2 = static_cast<NumberNode&>(*expr2);
        double result = numberExpr1.value() / numberExpr2.value();
        if (truncateDoubleToInt64(result) == result)
            return createNumberFromBinaryOperation(location, result, numberExpr1, numberExpr2);
        return createDoubleLikeNumber(location, result);
    }
    return new (m_parserArena) DivNode(location, expr1, expr2, rightHasAssignments);
}

ExpressionNode* ASTBuilder::makeModNode(const JSTokenLocation& location, ExpressionNode* expr1, ExpressionNode* expr2, bool rightHasAssignments)
{
    if (expr1->isNumber() && expr2->isNumber()) {
        const NumberNode& numberExpr1 = static_cast<NumberNode&>(*expr1);
        const NumberNode& numberExpr2 = static_cast<NumberNode&>(*expr2);
        return createIntegerLikeNumber(location, fmod(numberExpr1.value(), numberExpr2.value()));
    }
    return new (m_parserArena) ModNode(location, expr1, expr2, rightHasAssignments);
}

ExpressionNode* ASTBuilder::makeAddNode(const JSTokenLocation& location, ExpressionNode* expr1, ExpressionNode* expr2, bool rightHasAssignments)
{

    if (expr1->isNumber() && expr2->isNumber()) {
        const NumberNode& numberExpr1 = static_cast<NumberNode&>(*expr1);
        const NumberNode& numberExpr2 = static_cast<NumberNode&>(*expr2);
        return createNumberFromBinaryOperation(location, numberExpr1.value() + numberExpr2.value(), numberExpr1, numberExpr2);
    }
    return new (m_parserArena) AddNode(location, expr1, expr2, rightHasAssignments);
}

ExpressionNode* ASTBuilder::makeSubNode(const JSTokenLocation& location, ExpressionNode* expr1, ExpressionNode* expr2, bool rightHasAssignments)
{
    if (expr1->isNumber() && expr2->isNumber()) {
        const NumberNode& numberExpr1 = static_cast<NumberNode&>(*expr1);
        const NumberNode& numberExpr2 = static_cast<NumberNode&>(*expr2);
        return createNumberFromBinaryOperation(location, numberExpr1.value() - numberExpr2.value(), numberExpr1, numberExpr2);
    }
    return new (m_parserArena) SubNode(location, expr1, expr2, rightHasAssignments);
}

ExpressionNode* ASTBuilder::makeLeftShiftNode(const JSTokenLocation& location, ExpressionNode* expr1, ExpressionNode* expr2, bool rightHasAssignments)
{
    if (expr1->isNumber() && expr2->isNumber()) {
        const NumberNode& numberExpr1 = static_cast<NumberNode&>(*expr1);
        const NumberNode& numberExpr2 = static_cast<NumberNode&>(*expr2);
        return createIntegerLikeNumber(location, toInt32(numberExpr1.value()) << (toUInt32(numberExpr2.value()) & 0x1f));
    }
    return new (m_parserArena) LeftShiftNode(location, expr1, expr2, rightHasAssignments);
}

ExpressionNode* ASTBuilder::makeRightShiftNode(const JSTokenLocation& location, ExpressionNode* expr1, ExpressionNode* expr2, bool rightHasAssignments)
{
    if (expr1->isNumber() && expr2->isNumber()) {
        const NumberNode& numberExpr1 = static_cast<NumberNode&>(*expr1);
        const NumberNode& numberExpr2 = static_cast<NumberNode&>(*expr2);
        return createIntegerLikeNumber(location, toInt32(numberExpr1.value()) >> (toUInt32(numberExpr2.value()) & 0x1f));
    }
    return new (m_parserArena) RightShiftNode(location, expr1, expr2, rightHasAssignments);
}

ExpressionNode* ASTBuilder::makeURightShiftNode(const JSTokenLocation& location, ExpressionNode* expr1, ExpressionNode* expr2, bool rightHasAssignments)
{
    if (expr1->isNumber() && expr2->isNumber()) {
        const NumberNode& numberExpr1 = static_cast<NumberNode&>(*expr1);
        const NumberNode& numberExpr2 = static_cast<NumberNode&>(*expr2);
        return createIntegerLikeNumber(location, toUInt32(numberExpr1.value()) >> (toUInt32(numberExpr2.value()) & 0x1f));
    }
    return new (m_parserArena) UnsignedRightShiftNode(location, expr1, expr2, rightHasAssignments);
}

ExpressionNode* ASTBuilder::makeBitOrNode(const JSTokenLocation& location, ExpressionNode* expr1, ExpressionNode* expr2, bool rightHasAssignments)
{
    if (expr1->isNumber() && expr2->isNumber()) {
        const NumberNode& numberExpr1 = static_cast<NumberNode&>(*expr1);
        const NumberNode& numberExpr2 = static_cast<NumberNode&>(*expr2);
        return createIntegerLikeNumber(location, toInt32(numberExpr1.value()) | toInt32(numberExpr2.value()));
    }
    return new (m_parserArena) BitOrNode(location, expr1, expr2, rightHasAssignments);
}

ExpressionNode* ASTBuilder::makeBitAndNode(const JSTokenLocation& location, ExpressionNode* expr1, ExpressionNode* expr2, bool rightHasAssignments)
{
    if (expr1->isNumber() && expr2->isNumber()) {
        const NumberNode& numberExpr1 = static_cast<NumberNode&>(*expr1);
        const NumberNode& numberExpr2 = static_cast<NumberNode&>(*expr2);
        return createIntegerLikeNumber(location, toInt32(numberExpr1.value()) & toInt32(numberExpr2.value()));
    }
    return new (m_parserArena) BitAndNode(location, expr1, expr2, rightHasAssignments);
}

ExpressionNode* ASTBuilder::makeBitXOrNode(const JSTokenLocation& location, ExpressionNode* expr1, ExpressionNode* expr2, bool rightHasAssignments)
{
    if (expr1->isNumber() && expr2->isNumber()) {
        const NumberNode& numberExpr1 = static_cast<NumberNode&>(*expr1);
        const NumberNode& numberExpr2 = static_cast<NumberNode&>(*expr2);
        return createIntegerLikeNumber(location, toInt32(numberExpr1.value()) ^ toInt32(numberExpr2.value()));
    }
    return new (m_parserArena) BitXOrNode(location, expr1, expr2, rightHasAssignments);
}

ExpressionNode* ASTBuilder::makeCoalesceNode(const JSTokenLocation& location, ExpressionNode* expr1, ExpressionNode* expr2)
{
    // Optimization for `x?.y ?? z`.
    if (expr1->isOptionalChain()) {
        OptionalChainNode* optionalChain = static_cast<OptionalChainNode*>(expr1);
        if (!optionalChain->expr()->isDeleteNode()) {
            constexpr bool hasAbsorbedOptionalChain = true;
            return new (m_parserArena) CoalesceNode(location, optionalChain->expr(), expr2, hasAbsorbedOptionalChain);
        }
    }
    constexpr bool hasAbsorbedOptionalChain = false;
    return new (m_parserArena) CoalesceNode(location, expr1, expr2, hasAbsorbedOptionalChain);
}

ExpressionNode* ASTBuilder::makeStaticBlockFunctionCallNode(const JSTokenLocation& location, ExpressionNode* func, const JSTextPosition& divot, const JSTextPosition& divotStart, const JSTextPosition& divotEnd)
{
    return new (m_parserArena) StaticBlockFunctionCallNode(location, func, divot, divotStart, divotEnd);
}

ExpressionNode* ASTBuilder::makeFunctionCallNode(const JSTokenLocation& location, ExpressionNode* func, bool previousBaseWasSuper, ArgumentsNode* args, const JSTextPosition& divotStart, const JSTextPosition& divot, const JSTextPosition& divotEnd, size_t callOrApplyChildDepth, bool isOptionalCall)
{
    if (func->isSuperNode())
        usesSuperCall();

    if (func->isBytecodeIntrinsicNode()) {
        ASSERT(!isOptionalCall);
        BytecodeIntrinsicNode* intrinsic = static_cast<BytecodeIntrinsicNode*>(func);
        if (intrinsic->type() == BytecodeIntrinsicNode::Type::Constant && intrinsic->entry().type() == BytecodeIntrinsicRegistry::Type::Emitter)
            return new (m_parserArena) BytecodeIntrinsicNode(BytecodeIntrinsicNode::Type::Function, location, intrinsic->entry(), intrinsic->identifier(), args, divot, divotStart, divotEnd);
    }

    if (isOptionalCall && func->isOptionalChain()) {
        OptionalChainNode* optionalChain = static_cast<OptionalChainNode*>(func);
        if (optionalChain->expr()->isLocation()) {
            ASSERT(!optionalChain->expr()->isResolveNode());
            // We must take care to preserve our `this` value in cases like `a?.b?.()`.
            return makeFunctionCallNode(location, optionalChain->expr(), previousBaseWasSuper, args, divotStart, divot, divotEnd, callOrApplyChildDepth, isOptionalCall);
        }
    }

    if (!func->isLocation())
        return new (m_parserArena) FunctionCallValueNode(location, func, args, divot, divotStart, divotEnd, isOptionalCall);
    if (func->isResolveNode()) {
        ResolveNode* resolve = static_cast<ResolveNode*>(func);
        const Identifier& identifier = resolve->identifier();
        if (identifier == m_vm.propertyNames->eval && !isOptionalCall) {
            usesEval();
            return new (m_parserArena) EvalFunctionCallNode(location, args, divot, divotStart, divotEnd);
        }
        return new (m_parserArena) FunctionCallResolveNode(location, identifier, args, divot, divotStart, divotEnd, isOptionalCall);
    }
    if (func->isBracketAccessorNode()) {
        BracketAccessorNode* bracket = static_cast<BracketAccessorNode*>(func);
        FunctionCallBracketNode* node = new (m_parserArena) FunctionCallBracketNode(location, bracket->base(), bracket->subscript(), bracket->subscriptHasAssignments(), args, divot, divotStart, divotEnd, isOptionalCall);
        node->setSubexpressionInfo(bracket->divot(), bracket->divotEnd().offset);
        return node;
    }
    ASSERT(func->isDotAccessorNode());
    DotAccessorNode* dot = static_cast<DotAccessorNode*>(func);
    FunctionCallDotNode* node = nullptr;
    if (!previousBaseWasSuper && (dot->identifier() == m_vm.propertyNames->builtinNames().callPublicName() || dot->identifier() == m_vm.propertyNames->builtinNames().callPrivateName()))
        node = new (m_parserArena) CallFunctionCallDotNode(location, dot->base(), dot->identifier(), dot->type(), args, divot, divotStart, divotEnd, isOptionalCall, callOrApplyChildDepth);
    else if (!previousBaseWasSuper && (dot->identifier() == m_vm.propertyNames->builtinNames().applyPublicName() || dot->identifier() == m_vm.propertyNames->builtinNames().applyPrivateName())) {
        // FIXME: This check is only needed because we haven't taught the bytecode generator to inline
        // Reflect.apply yet. See https://bugs.webkit.org/show_bug.cgi?id=190668.
        if (!dot->base()->isResolveNode() || static_cast<ResolveNode*>(dot->base())->identifier() != m_vm.propertyNames->Reflect)
            node = new (m_parserArena) ApplyFunctionCallDotNode(location, dot->base(), dot->identifier(), dot->type(), args, divot, divotStart, divotEnd, isOptionalCall, callOrApplyChildDepth);
    } else if (!previousBaseWasSuper 
        && dot->identifier() == m_vm.propertyNames->hasOwnProperty
        && args->m_listNode
        && args->m_listNode->m_expr
        && args->m_listNode->m_expr->isResolveNode()
        && !args->m_listNode->m_next
        && (dot->base()->isResolveNode() || dot->base()->isThisNode())) {
        // We match the AST pattern:
        // <resolveNode|thisNode>.hasOwnProperty(<resolveNode>)
        // i.e:
        // o.hasOwnProperty(p)
        node = new (m_parserArena) HasOwnPropertyFunctionCallDotNode(location, dot->base(), dot->identifier(), dot->type(), args, divot, divotStart, divotEnd, isOptionalCall);
    } else if (dot->identifier() == m_vm.propertyNames->construct
        && dot->base()->isResolveNode()
        && static_cast<ResolveNode*>(dot->base())->identifier() == m_vm.propertyNames->Reflect
        && args->m_listNode
        && args->m_listNode->m_next) {
        node = new (m_parserArena) ReflectConstructFunctionCallDotNode(location, dot->base(), dot->identifier(), dot->type(), args, divot, divotStart, divotEnd, isOptionalCall);
    }
    if (!node)
        node = new (m_parserArena) FunctionCallDotNode(location, dot->base(), dot->identifier(), dot->type(), args, divot, divotStart, divotEnd, isOptionalCall);
    node->setSubexpressionInfo(dot->divot(), dot->divotEnd().offset);
    return node;
}

ExpressionNode* ASTBuilder::makeBinaryNode(const JSTokenLocation& location, int token, std::pair<ExpressionNode*, BinaryOpInfo> lhs, std::pair<ExpressionNode*, BinaryOpInfo> rhs)
{
    switch (token) {
    case COALESCE:
        return makeCoalesceNode(location, lhs.first, rhs.first);

    case OR:
        return new (m_parserArena) LogicalOpNode(location, lhs.first, rhs.first, LogicalOperator::Or);

    case AND:
        return new (m_parserArena) LogicalOpNode(location, lhs.first, rhs.first, LogicalOperator::And);

    case BITOR:
        return makeBitOrNode(location, lhs.first, rhs.first, rhs.second.hasAssignment);

    case BITXOR:
        return makeBitXOrNode(location, lhs.first, rhs.first, rhs.second.hasAssignment);

    case BITAND:
        return makeBitAndNode(location, lhs.first, rhs.first, rhs.second.hasAssignment);

    case EQEQ:
        return new (m_parserArena) EqualNode(location, lhs.first, rhs.first, rhs.second.hasAssignment);

    case NE:
        return new (m_parserArena) NotEqualNode(location, lhs.first, rhs.first, rhs.second.hasAssignment);

    case STREQ:
        return new (m_parserArena) StrictEqualNode(location, lhs.first, rhs.first, rhs.second.hasAssignment);

    case STRNEQ:
        return new (m_parserArena) NotStrictEqualNode(location, lhs.first, rhs.first, rhs.second.hasAssignment);

    case LT:
        return new (m_parserArena) LessNode(location, lhs.first, rhs.first, rhs.second.hasAssignment);

    case GT:
        return new (m_parserArena) GreaterNode(location, lhs.first, rhs.first, rhs.second.hasAssignment);

    case LE:
        return new (m_parserArena) LessEqNode(location, lhs.first, rhs.first, rhs.second.hasAssignment);

    case GE:
        return new (m_parserArena) GreaterEqNode(location, lhs.first, rhs.first, rhs.second.hasAssignment);

    case INSTANCEOF: {
        InstanceOfNode* node = new (m_parserArena) InstanceOfNode(location, lhs.first, rhs.first, rhs.second.hasAssignment);
        setExceptionLocation(node, lhs.second.start, rhs.second.start, rhs.second.end);
        return node;
    }

    case INTOKEN: {
        InNode* node = new (m_parserArena) InNode(location, lhs.first, rhs.first, rhs.second.hasAssignment);
        setExceptionLocation(node, lhs.second.start, rhs.second.start, rhs.second.end);
        return node;
    }

    case LSHIFT:
        return makeLeftShiftNode(location, lhs.first, rhs.first, rhs.second.hasAssignment);

    case RSHIFT:
        return makeRightShiftNode(location, lhs.first, rhs.first, rhs.second.hasAssignment);

    case URSHIFT:
        return makeURightShiftNode(location, lhs.first, rhs.first, rhs.second.hasAssignment);

    case PLUS:
        return makeAddNode(location, lhs.first, rhs.first, rhs.second.hasAssignment);

    case MINUS:
        return makeSubNode(location, lhs.first, rhs.first, rhs.second.hasAssignment);

    case TIMES:
        return makeMultNode(location, lhs.first, rhs.first, rhs.second.hasAssignment);

    case DIVIDE:
        return makeDivNode(location, lhs.first, rhs.first, rhs.second.hasAssignment);

    case MOD:
        return makeModNode(location, lhs.first, rhs.first, rhs.second.hasAssignment);

    case POW:
        return makePowNode(location, lhs.first, rhs.first, rhs.second.hasAssignment);
    }
    CRASH();
    return nullptr;
}

ExpressionNode* ASTBuilder::makeAssignNode(const JSTokenLocation& location, ExpressionNode* loc, Operator op, ExpressionNode* expr, bool locHasAssignments, bool exprHasAssignments, const JSTextPosition& start, const JSTextPosition& divot, const JSTextPosition& end)
{
    if (!loc->isLocation()) {
        ASSERT(loc->isFunctionCall());
        return new (m_parserArena) AssignErrorNode(location, loc, divot, start, end);
    }

    if (loc->isResolveNode()) {
        ResolveNode* resolve = static_cast<ResolveNode*>(loc);

        if (op == Operator::Equal) {
            if (!resolve->isParenthesized()) {
                if (expr->isBaseFuncExprNode()) {
                    auto metadata = static_cast<BaseFuncExprNode*>(expr)->metadata();
                    metadata->setEcmaName(resolve->identifier());
                } else if (expr->isClassExprNode())
                    static_cast<ClassExprNode*>(expr)->setEcmaName(resolve->identifier());
            }
            AssignResolveNode* node = new (m_parserArena) AssignResolveNode(location, resolve->identifier(), expr, AssignmentContext::AssignmentExpression);
            setExceptionLocation(node, start, divot, end);
            return node;
        }

        if (op == Operator::CoalesceEq || op == Operator::OrEq || op == Operator::AndEq) {
            if (!resolve->isParenthesized()) {
                if (expr->isBaseFuncExprNode()) {
                    auto metadata = static_cast<BaseFuncExprNode*>(expr)->metadata();
                    metadata->setEcmaName(resolve->identifier());
                } else if (expr->isClassExprNode())
                    static_cast<ClassExprNode*>(expr)->setEcmaName(resolve->identifier());
            }
            return new (m_parserArena) ShortCircuitReadModifyResolveNode(location, resolve->identifier(), op, expr, exprHasAssignments, divot, start, end);
        }

        return new (m_parserArena) ReadModifyResolveNode(location, resolve->identifier(), op, expr, exprHasAssignments, divot, start, end);
    }

    if (loc->isBracketAccessorNode()) {
        BracketAccessorNode* bracket = static_cast<BracketAccessorNode*>(loc);

        if (op == Operator::Equal)
            return new (m_parserArena) AssignBracketNode(location, bracket->base(), bracket->subscript(), expr, locHasAssignments, exprHasAssignments, bracket->divot(), start, end);

        if (op == Operator::CoalesceEq || op == Operator::OrEq || op == Operator::AndEq) {
            auto* node = new (m_parserArena) ShortCircuitReadModifyBracketNode(location, bracket->base(), bracket->subscript(), op, expr, locHasAssignments, exprHasAssignments, divot, start, end);
            node->setSubexpressionInfo(bracket->divot(), bracket->divotEnd().offset);
            return node;
        }

        ReadModifyBracketNode* node = new (m_parserArena) ReadModifyBracketNode(location, bracket->base(), bracket->subscript(), op, expr, locHasAssignments, exprHasAssignments, divot, start, end);
        node->setSubexpressionInfo(bracket->divot(), bracket->divotEnd().offset);
        return node;
    }

    ASSERT(loc->isDotAccessorNode());
    DotAccessorNode* dot = static_cast<DotAccessorNode*>(loc);

    if (op == Operator::Equal)
        return new (m_parserArena) AssignDotNode(location, dot->base(), dot->identifier(), dot->type(), expr, exprHasAssignments, dot->divot(), start, end);

    if (op == Operator::CoalesceEq || op == Operator::OrEq || op == Operator::AndEq) {
        auto* node = new (m_parserArena) ShortCircuitReadModifyDotNode(location, dot->base(), dot->identifier(), dot->type(), op, expr, exprHasAssignments, divot, start, end);
        node->setSubexpressionInfo(dot->divot(), dot->divotEnd().offset);
        return node;
    }

    ReadModifyDotNode* node = new (m_parserArena) ReadModifyDotNode(location, dot->base(), dot->identifier(), dot->type(), op, expr, exprHasAssignments, divot, start, end);
    node->setSubexpressionInfo(dot->divot(), dot->divotEnd().offset);
    return node;
}

ExpressionNode* ASTBuilder::makePrefixNode(const JSTokenLocation& location, ExpressionNode* expr, Operator op, const JSTextPosition& start, const JSTextPosition& divot, const JSTextPosition& end)
{
    checkArgumentsLengthModification(expr);
    return new (m_parserArena) PrefixNode(location, expr, op, divot, start, end);
}

ExpressionNode* ASTBuilder::makePostfixNode(const JSTokenLocation& location, ExpressionNode* expr, Operator op, const JSTextPosition& start, const JSTextPosition& divot, const JSTextPosition& end)
{
    checkArgumentsLengthModification(expr);
    return new (m_parserArena) PostfixNode(location, expr, op, divot, start, end);
}

void appendParseErrorCharactersReplacingUnpairedSurrogates(StringBuilder& builder, std::span<const char16_t> characters)
{
    for (size_t i = 0; i < characters.size(); ++i) {
        char16_t character = characters[i];
        if (!U16_IS_SURROGATE(character)) {
            builder.append(character);
            continue;
        }
        if (U16_IS_LEAD(character) && i + 1 < characters.size() && U16_IS_TRAIL(characters[i + 1])) {
            builder.append(character, characters[i + 1]);
            ++i;
            continue;
        }
        builder.append(replacementCharacter);
    }
}

WTF_MAKE_TZONE_ALLOCATED_IMPL(ModuleScopeData);
WTF_MAKE_TZONE_ALLOCATED_IMPL(JSParseScopeStorage);

void JSToken::dump(PrintStream& out) const
{
    out.print(*m_data.cooked);
}

JSParseState::JSParseState(VM& vm, ParserArena& arena, const SourceCode& source, const PrivateNameEnvironment* parentScopePrivateNames, const FixedVector<UnlinkedFunctionExecutable::ClassElementDefinition>* classElementDefinitions, DebuggerParseData* debuggerParseData, bool isModule)
    : m_vm(vm)
    , m_arena(arena)
    , m_identifierArena(arena.identifierArena())
    , m_builder(vm, arena, &source)
    , m_functionCache(vm.addSourceProviderCache(source.provider()))
    , m_moduleScopeData(isModule ? RefPtr { ModuleScopeData::create() } : nullptr)
    , m_debuggerParseData(debuggerParseData)
    , m_parentScopePrivateNames(parentScopePrivateNames)
    , m_classElementDefinitions(classElementDefinitions)
{
    // Up to one node per source character (8-byte slots), so the table seldom grows: template-heavy sources make more
    // than one node per two characters, and each 1.25x growth copied the table. The pages a parse leaves untouched add
    // nothing to its footprint (a 1 MB source of few nodes measured +0.1 MB over the C++ parser with 16 MB reserved).
    // The well-known names go before the parse's own.
    m_nodes.reserveInitialCapacity(std::max<size_t>(1024, static_cast<size_t>(source.length())));
    // Up to one identifier per two source characters, so the table seldom grows either: fastMalloc keeps the buffers a
    // growth frees, and the 1.25x growths from one slot per 16 characters made a 1 MB template source's peak 3.6 MB
    // above the C++ parser's (vmmap: all of it WebKit Malloc).
    m_identifiers.reserveInitialCapacity(std::max<size_t>(256, static_cast<size_t>(source.length()) / 2));
    m_identifiers.append(nullptr);
    m_nodes.append({ nullptr, nullKind });
    m_scopes.append(nullptr);
    m_environments.append(nullptr);
    m_functionStacks.append(nullptr);
    auto& names = *vm.propertyNames;
#define JSC_PARSER_SWIFT_APPEND_KEYWORD(name) m_identifiers.append(&names.name##Keyword);
#define JSC_PARSER_SWIFT_APPEND_NAME(name) m_identifiers.append(&names.name);
    JSC_COMMON_IDENTIFIERS_EACH_KEYWORD(JSC_PARSER_SWIFT_APPEND_KEYWORD)
    JSC_PARSER_SWIFT_OTHER_NAMES(JSC_PARSER_SWIFT_APPEND_NAME)
    m_identifiers.append(&names.builtinNames().metaPublicName());
#undef JSC_PARSER_SWIFT_APPEND_NAME
#undef JSC_PARSER_SWIFT_APPEND_KEYWORD
    RELEASE_ASSERT(m_identifiers.size() == static_cast<size_t>(JSParseWellKnownName::Count) + 1);
    for (size_t i = 0; i < m_wellKnownIdentifiers.size(); ++i)
        m_wellKnownIdentifiers[i] = m_identifiers[i + 1];
}

JSParseState::~JSParseState() = default;

void JSParseState::popScope(JSParseScope handle)
{
    RELEASE_ASSERT(handle.index && handle.index == m_scopeDepth - 1);
    auto& storage = scope(handle);
    if (storage.cacheParameters)
        m_recordedCacheItem = SourceProviderCacheItem::create(*storage.cacheParameters);
    --m_scopeDepth;
}

std::unique_ptr<JSParseScopeStorage> JSParseState::takeRootScope(JSParseScope handle)
{
    RELEASE_ASSERT(handle.index);
    scope(handle);
    return WTF::move(m_scopes[handle.index]);
}

void JSParseState::setTraits(VariableEnvironmentEntry& entry, uint16_t traits)
{
    auto has = [&](JSParseVariableTrait trait) {
        return traits & static_cast<uint16_t>(trait);
    };
    if (has(JSParseVariableTrait::Captured))
        entry.setIsCaptured();
    if (has(JSParseVariableTrait::Const))
        entry.setIsConst();
    if (has(JSParseVariableTrait::Var))
        entry.setIsVar();
    if (has(JSParseVariableTrait::Let))
        entry.setIsLet();
    if (has(JSParseVariableTrait::Exported))
        entry.setIsExported();
    if (has(JSParseVariableTrait::Imported))
        entry.setIsImported();
    if (has(JSParseVariableTrait::ImportedNamespace))
        entry.setIsImportedNamespace();
    if (has(JSParseVariableTrait::Function))
        entry.setIsFunction();
    if (has(JSParseVariableTrait::Parameter))
        entry.setIsParameter();
    if (has(JSParseVariableTrait::SloppyModeHoistedFunction))
        entry.setIsSloppyModeHoistedFunction();
    if (has(JSParseVariableTrait::FunctionDeclaration))
        entry.setIsFunctionDeclaration();
    if (has(JSParseVariableTrait::Using))
        entry.setIsUsing();
}

bool JSParseState::nameSetAdd(JSParseScopeStorage& storage, JSParseNameSetKind kind, UniquedStringImpl* impl)
{
    switch (kind) {
    case JSParseNameSetKind::DeclaredParameters: return storage.declaredParameters.add(impl).isNewEntry;
    case JSParseNameSetKind::VariablesBeingHoisted: return storage.variablesBeingHoisted.add(impl).isNewEntry;
    case JSParseNameSetKind::ClosedVariableCandidates: return storage.closedVariableCandidates.add(impl).isNewEntry;
    }
    RELEASE_ASSERT_NOT_REACHED();
}

bool JSParseState::nameSetContains(JSParseScopeStorage& storage, JSParseNameSetKind kind, UniquedStringImpl* impl)
{
    switch (kind) {
    case JSParseNameSetKind::DeclaredParameters: return storage.declaredParameters.contains(impl);
    case JSParseNameSetKind::VariablesBeingHoisted: return storage.variablesBeingHoisted.contains(impl);
    case JSParseNameSetKind::ClosedVariableCandidates: return storage.closedVariableCandidates.contains(impl);
    }
    RELEASE_ASSERT_NOT_REACHED();
}

unsigned JSParseState::nameSetSize(JSParseScopeStorage& storage, JSParseNameSetKind kind)
{
    switch (kind) {
    case JSParseNameSetKind::DeclaredParameters: return storage.declaredParameters.size();
    case JSParseNameSetKind::VariablesBeingHoisted: return storage.variablesBeingHoisted.size();
    case JSParseNameSetKind::ClosedVariableCandidates: return storage.closedVariableCandidates.size();
    }
    RELEASE_ASSERT_NOT_REACHED();
}

bool JSParseState::usedVariablesContains(JSParseScopeStorage& storage, UniquedStringImpl* impl)
{
    for (auto& set : storage.usedVariables) {
        if (set.contains(impl))
            return true;
    }
    return false;
}

void JSParseState::mergeIntoPreviousUsedVariables(JSParseScopeStorage& storage, unsigned count)
{
    RELEASE_ASSERT(count);
    if (storage.usedVariables.size() <= count)
        return;
    auto& destinationSet = storage.usedVariables[count - 1];
    for (size_t index = count; index < storage.usedVariables.size(); ++index) {
        for (auto* impl : storage.usedVariables[index])
            destinationSet.add(impl);
    }
    storage.usedVariables.shrink(count);
    storage.lastAddedUsedVariable = nullptr;
}

void JSParseState::markLastUsedVariablesSetAsCaptured(JSParseScopeStorage& storage, unsigned from)
{
    for (size_t index = from; index < storage.usedVariables.size(); ++index) {
        for (auto* impl : storage.usedVariables[index])
            storage.closedVariableCandidates.add(impl);
    }
}

void JSParseState::collectFreeVariables(JSParseScope intoHandle, JSParseScope nestedHandle, bool shouldTrackClosedVariables, bool filterArguments, bool nestedIsFunctionBoundary, bool nestedIsLexicalScope)
{
    auto& into = mutableScope(intoHandle);
    auto& nested = scope(nestedHandle);
    auto& destinationSet = into.usedVariables.last();
    auto* argumentsOrNull = filterArguments ? m_vm.propertyNames->arguments.impl() : nullptr;
    bool doTrackClosedVariables = shouldTrackClosedVariables && (nestedIsFunctionBoundary || !nestedIsLexicalScope);
    auto propagate = [&](UniquedStringImpl* impl) {
        if (impl == argumentsOrNull)
            return;
        destinationSet.add(impl);
        if (doTrackClosedVariables)
            into.closedVariableCandidates.add(impl);
    };
    if (nested.cacheParameters) {
        auto& parameters = *nested.cacheParameters;
        for (auto* impl : parameters.freeVariables())
            propagate(impl);
    } else {
        for (auto& set : nested.usedVariables) {
            for (auto* impl : set) {
                if (!nested.declaredVariables.contains(impl) && !nested.lexicalVariables.contains(impl))
                    propagate(impl);
            }
        }
    }
    if (shouldTrackClosedVariables && !nestedIsFunctionBoundary && nested.closedVariableCandidates.size())
        into.closedVariableCandidates.addAll(nested.closedVariableCandidates);
}

void JSParseState::computeLexicallyCapturedVariablesAndPurgeCandidates(JSParseScopeStorage& storage)
{
    if (!storage.lexicalVariables.size() || !storage.closedVariableCandidates.size())
        return;
    for (auto* impl : storage.closedVariableCandidates)
        storage.lexicalVariables.markVariableAsCapturedIfDefined(impl);
    storage.closedVariableCandidates.removeIf([&](UniquedStringImpl* impl) {
        return storage.lexicalVariables.contains(impl);
    });
}

void JSParseState::collectNonLocalCapturesFromParameterExpressions(JSParseScopeStorage& storage)
{
    for (auto& set : storage.usedVariables) {
        for (auto* impl : set) {
            if (!storage.declaredParameters.contains(impl))
                storage.nonLocalCapturesFromParameterExpressions.add(impl);
        }
    }
}

void JSParseState::finalizeSloppyModeFunctionHoisting(JSParseScopeStorage& storage)
{
    for (auto& iterator : storage.sloppyModeFunctionHoistingCandidates) {
        FunctionMetadataNode* metadata = iterator.key;
        auto* function = metadata->ident().impl();
        if (storage.lexicalVariables.contains(function))
            continue;
        auto addResult = storage.declaredVariables.add(function);
        if (addResult.isNewEntry)
            addResult.iterator->value.setIsSloppyModeHoistedFunction();
        else if (addResult.iterator->value.isParameter())
            continue;
        addResult.iterator->value.setIsVar();
        metadata->setIsSloppyModeHoistedFunction();
    }
}

void JSParseState::bubbleSloppyModeFunctionHoistingCandidates(JSParseScope fromHandle, JSParseScope intoHandle, bool isSimpleCatchParameterScope)
{
    auto& from = scope(fromHandle);
    auto& into = mutableScope(intoHandle);
    for (auto& iterator : from.sloppyModeFunctionHoistingCandidates) {
        FunctionMetadataNode* metadata = iterator.key;
        if (!iterator.value || !from.lexicalVariables.contains(metadata->ident().impl()) || isSimpleCatchParameterScope)
            into.sloppyModeFunctionHoistingCandidates.set(metadata, true);
    }
}

JSParseCachedFunction JSParseState::findCachedFunction(JSParseScope handle, int32_t parametersStart)
{
    const SourceProviderCacheItem* item = m_functionCache ? m_functionCache->get(parametersStart) : nullptr;
    if (!item)
        return { };
    auto usedVariables = item->usedVariables();
    if (!usedVariables.empty()) {
        auto& destinationSet = mutableScope(handle).usedVariables.last();
        for (auto& variable : usedVariables)
            destinationSet.add(variable.get());
    } else
        scope(handle);
    JSParseCachedFunction result;
    result.found = true;
    result.needsFullActivation = item->needsFullActivation;
    result.usesEval = item->usesEval;
    result.usesImportMeta = item->usesImportMeta;
    result.needsSuperBinding = item->needsSuperBinding;
    result.isBodyArrowExpression = item->isBodyArrowExpression;
    result.lastTokenStartOffset = item->lastTokenStartOffset;
    result.lastTokenEndOffset = item->lastTokenEndOffset;
    result.endFunctionOffset = item->endFunctionOffset;
    result.parameterCount = item->parameterCount;
    result.tokenType = item->endFunctionToken().m_type;
    result.innerArrowFunctionFeatures = static_cast<InnerArrowFunctionCodeFeatures>(item->innerArrowFunctionFeatures);
    result.lexicallyScopedFeatures = item->lexicallyScopedFeatures();
    result.constructorKind = static_cast<ConstructorKind>(item->constructorKind);
    result.expectedSuperBinding = static_cast<SuperBinding>(item->expectedSuperBinding);
    result.implementationVisibility = static_cast<ImplementationVisibility>(item->implementationVisibility);
    return result;
}

void JSParseState::recordCachedFunction(JSParseScope handle, const JSParseCachedFunction& record)
{
    auto& storage = mutableScope(handle);
    // In place, in the storage: no allocation for the parameters object, and the used-variable list is sized once.
    auto& parameters = storage.cacheParameters.emplace();
    size_t usedCount = storage.nonLocalCapturesFromParameterExpressions.size();
    for (auto& set : storage.usedVariables)
        usedCount += set.size();
    parameters.usedVariables.reserveInitialCapacity(usedCount);
    parameters.endFunctionOffset = record.endFunctionOffset;
    parameters.lastTokenStartOffset = record.lastTokenStartOffset;
    parameters.lastTokenEndOffset = record.lastTokenEndOffset;
    parameters.usesEval = record.usesEval;
    parameters.usesImportMeta = record.usesImportMeta;
    parameters.needsFullActivation = record.needsFullActivation;
    parameters.needsSuperBinding = record.needsSuperBinding;
    parameters.isBodyArrowExpression = record.isBodyArrowExpression;
    parameters.parameterCount = record.parameterCount;
    parameters.tokenType = record.tokenType;
    parameters.innerArrowFunctionFeatures = record.innerArrowFunctionFeatures;
    parameters.lexicallyScopedFeatures = record.lexicallyScopedFeatures;
    parameters.constructorKind = record.constructorKind;
    parameters.expectedSuperBinding = record.expectedSuperBinding;
    parameters.implementationVisibility = record.implementationVisibility;
    for (auto& set : storage.usedVariables) {
        for (auto* impl : set) {
            if (!storage.declaredVariables.contains(impl) && !storage.lexicalVariables.contains(impl))
                parameters.usedVariables.append(impl);
        }
    }
    parameters.freeVariableCount = parameters.usedVariables.size();
    for (auto* impl : storage.nonLocalCapturesFromParameterExpressions)
        parameters.usedVariables.append(impl);
}

void JSParseState::addRecordedCachedFunction(int32_t startOffset)
{
    RELEASE_ASSERT(m_recordedCacheItem && m_functionCache);
    m_functionCache->add(startOffset, WTF::move(m_recordedCacheItem));
}

JSParseIdentifier JSParseState::markExportedBindingsAsExported(JSParseScope handle)
{
    auto& storage = mutableScope(handle);
    for (auto& entry : checkedModuleScopeData().exportedBindings()) {
        auto* uid = entry.key.get();
        if (storage.declaredVariables.contains(uid)) {
            storage.declaredVariables.markVariableAsExported(uid);
            continue;
        }
        if (storage.lexicalVariables.contains(uid)) {
            storage.lexicalVariables.markVariableAsExported(uid);
            continue;
        }
        return addIdentifierForUid(uid);
    }
    return { };
}

JSParseIdentifier JSParseState::addIdentifierForUid(UniquedStringImpl* uid)
{
    if (uid->is8Bit())
        return addIdentifier(identifierArena().makeIdentifier(m_vm, uid->span8()));
    return addIdentifier(identifierArena().makeIdentifier(m_vm, uid->span16()));
}

static ALWAYS_INLINE bool isParserPrivateFieldName(UniquedStringImpl* uid)
{
    return uid->length() && uid->at(0) == '#';
}

JSParseIdentifier JSParseState::undeclaredPrivateName(JSParseScope handle)
{
    auto& storage = scope(handle);
    for (auto& set : storage.usedVariables) {
        for (auto* impl : set) {
            if (!isParserPrivateFieldName(impl))
                continue;
            if (m_parentScopePrivateNames && m_parentScopePrivateNames->contains(impl))
                continue;
            if (storage.lexicalVariables.contains(impl))
                continue;
            return addIdentifierForUid(impl);
        }
    }
    return { };
}

unsigned JSParseState::usedPrivateNameCount(JSParseScope handle)
{
    UniquedStringImplPtrSet usedPrivateNames;
    for (auto& set : scope(handle).usedVariables) {
        for (auto* impl : set) {
            if (isParserPrivateFieldName(impl))
                usedPrivateNames.add(impl);
        }
    }
    return usedPrivateNames.size();
}

void JSParseState::markCapturedVariablesAsCaptured(JSParseScope handle, bool allDeclaredVariablesAreCaptured)
{
    auto& storage = mutableScope(handle);
    IdentifierSet capturedVariables;
    if (allDeclaredVariablesAreCaptured) {
        for (auto& entry : storage.declaredVariables)
            capturedVariables.add(entry.key);
    } else {
        for (auto* impl : storage.closedVariableCandidates) {
            // declaredVariables directly rather than hasDeclaredVariable, so that the callee is marked captured.
            if (storage.declaredVariables.contains(impl))
                capturedVariables.add(impl);
        }
    }
    for (auto& entry : capturedVariables)
        storage.declaredVariables.markVariableAsCaptured(entry.get());
}

JSParseNode JSParseState::createPrivateIdentifierNode(const JSTokenLocation& location, JSParseIdentifier ident)
{
    return add(builder().createPrivateIdentifierNode(location, identifier(ident)));
}

JSParseNode JSParseState::createBoolean(const JSTokenLocation& location, bool b)
{
    return add(builder().createBoolean(location, b));
}

JSParseNode JSParseState::createNull(const JSTokenLocation& location)
{
    return add(builder().createNull(location));
}

JSParseNode JSParseState::createFunctionExpr(const JSTokenLocation& location, const JSParseFunctionInfo& info)
{
    return add(builder().createFunctionExpr(location, functionInfo(info)));
}

JSParseNode JSParseState::createMethodDefinition(const JSTokenLocation& location, const JSParseFunctionInfo& info)
{
    return add(builder().createMethodDefinition(location, functionInfo(info)));
}

JSParseNode JSParseState::createArrowFunctionExpr(const JSTokenLocation& location, const JSParseFunctionInfo& info)
{
    return add(builder().createArrowFunctionExpr(location, functionInfo(info)));
}

JSParseNode JSParseState::createGetterOrSetterProperty(const JSTokenLocation& location, PropertyNode::Type type, JSParseIdentifier name, const JSParseFunctionInfo& info, ClassElementTag tag)
{
    return add(builder().createGetterOrSetterProperty(location, type, identifierOrNull(name), functionInfo(info), tag));
}

JSParseNode JSParseState::createGetterOrSetterProperty(const JSTokenLocation& location, PropertyNode::Type type, JSParseNode name, const JSParseFunctionInfo& info, ClassElementTag tag)
{
    return add(builder().createGetterOrSetterProperty(location, type, node<ExpressionNode>(name), functionInfo(info), tag));
}

JSParseNode JSParseState::createGetterOrSetterProperty(const JSTokenLocation& location, PropertyNode::Type type, double name, const JSParseFunctionInfo& info, ClassElementTag tag)
{
    return add(builder().createGetterOrSetterProperty(vm(), arena(), location, type, name, functionInfo(info), tag));
}

JSParseNode JSParseState::createPropertyList(const JSTokenLocation& location, JSParseNode property)
{
    return add(builder().createPropertyList(location, node<PropertyNode>(property)));
}

JSParseNode JSParseState::createPropertyList(const JSTokenLocation& location, JSParseNode property, JSParseNode tail)
{
    return add(builder().createPropertyList(location, node<PropertyNode>(property), node<PropertyListNode>(tail)));
}

bool JSParseState::isNonLatin1IdentifierStart(char32_t character)
{
    return u_hasBinaryProperty(character, UCHAR_ID_START);
}

bool JSParseState::isNonLatin1IdentifierPart(char32_t character)
{
    return u_hasBinaryProperty(character, UCHAR_ID_CONTINUE) || character == 0x200C || character == 0x200D;
}

void JSParseState::copyParentScopePrivateNames(JSParseScope handle)
{
    if (!m_parentScopePrivateNames)
        return;
    mutableScope(handle).lexicalVariables.addPrivateNamesFrom(m_parentScopePrivateNames);
}

bool JSParseState::isRegularExpressionCached(JSParseIdentifier pattern, JSParseIdentifier flags)
{
    auto parsedFlags = Yarr::parseFlags(identifier(flags).string());
    return parsedFlags && m_vm.regExpCache()->lookup(m_vm, identifier(pattern).string(), *parsedFlags);
}

uint8_t JSParseState::checkRegularExpressionSyntax(JSParseIdentifier pattern, JSParseIdentifier flags)
{
    return static_cast<uint8_t>(Yarr::checkSyntax(identifier(pattern).string(), identifier(flags).string()));
}

void JSParseState::appendRegularExpressionErrorMessage(uint8_t errorCode)
{
    m_errorMessage.append(Yarr::errorMessage(static_cast<Yarr::ErrorCode>(errorCode)));
}

double JSParseState::parseIntOverflow(std::span<const Latin1Character> characters, int radix)
{
    return JSC::parseIntOverflow(characters, radix);
}

double JSParseState::parseIntOverflow(std::span<const char16_t> characters, int radix)
{
    return JSC::parseIntOverflow(characters, radix);
}

template<class ParsedNode> static constexpr JSParseRootKind swiftParseRootKind()
{
    if constexpr (std::is_same_v<ParsedNode, ProgramNode>)
        return JSParseRootKind::Program;
    else if constexpr (std::is_same_v<ParsedNode, ModuleProgramNode>)
        return JSParseRootKind::ModuleProgram;
    else if constexpr (std::is_same_v<ParsedNode, EvalNode>)
        return JSParseRootKind::Eval;
    else {
        static_assert(std::is_same_v<ParsedNode, FunctionNode>);
        return JSParseRootKind::Function;
    }
}

static String swiftParseDirective(StringView characters, const JSParseExtent& extent)
{
    if (extent.length < 0)
        return String();
    return characters.substring(extent.start, extent.length).toString();
}

// The C++ Parser's constructor and Parser::parse, with the Swift parser in between.
template<class ParsedNode>
static std::unique_ptr<ParsedNode> parseWithSwiftWithoutTiming(VM& vm, const SourceCode& source, const SwiftParseArguments& arguments, ParserError& error)
{
    StringView characters = source.provider()->source();
    ParserArena arena;
    JSParseState state(vm, arena, source, arguments.parentScopePrivateNames, arguments.classElementDefinitions, arguments.debuggerParseData, isModuleParseMode(arguments.parseMode));

    JSParseModes modes;
    modes.startOffset = source.startOffset();
    modes.endOffset = source.endOffset();
    modes.functionConstructorParametersEndPosition = arguments.isFunctionConstructor && arguments.functionConstructorParametersEndPosition ? *arguments.functionConstructorParametersEndPosition : -1;
    modes.calleeName = arguments.calleeName && !arguments.calleeName->isNull() ? state.addIdentifier(*arguments.calleeName) : JSParseIdentifier { };
    modes.rootKind = swiftParseRootKind<ParsedNode>();
    modes.parseMode = arguments.parseMode;
    modes.scriptMode = arguments.scriptMode;
    modes.builtinMode = arguments.builtinMode;
    modes.lexicallyScopedFeatures = arguments.lexicallyScopedFeatures;
    modes.functionMode = arguments.functionMode;
    modes.superBinding = arguments.superBinding;
    modes.constructorKind = arguments.constructorKind;
    modes.constructorKindForTopLevelFunctionExpressions = arguments.constructorKindForTopLevelFunctionExpressions;
    modes.derivedContextType = arguments.derivedContextType;
    modes.evalContextType = arguments.evalContextType;
    modes.implementationVisibility = arguments.implementationVisibility;
    modes.isFunctionConstructor = arguments.isFunctionConstructor;
    modes.isInsideOrdinaryFunction = arguments.isInsideOrdinaryFunction;
    modes.hasDebuggerParseData = !!arguments.debuggerParseData;
    modes.hasParentScopePrivateNames = !!arguments.parentScopePrivateNames;
    modes.hasClassElementDefinitions = !!arguments.classElementDefinitions;
    modes.useSourceProviderCache = Options::useSourceProviderCache();
    modes.exposePrivateIdentifiers = Options::exposePrivateIdentifiers();
    modes.useExplicitResourceManagement = Options::useExplicitResourceManagement();
    modes.useImportDefer = Options::useImportDefer();

    JSParseResult result = characters.is8Bit()
        ? JSCSwift::jscParse8(spanReinterpretCast<const uint8_t>(characters.span8()), modes, state)
        : JSCSwift::jscParse16(characters.span16(), modes, state);

    if (result.succeeded) {
        auto rootScope = state.takeRootScope(result.rootScope);
        JSTokenLocation endLocation;
        endLocation.startOffset = result.endOffset;
        auto node = makeUnique<ParsedNode>(arena,
            result.startLocation,
            endLocation,
            state.template node<SourceElements>(result.sourceElements),
            WTF::move(rootScope->declaredVariables),
            WTF::move(rootScope->functionDeclarations),
            WTF::move(rootScope->lexicalVariables),
            state.template nodeOrNull<FunctionParameters>(result.parameters),
            source,
            result.features,
            result.lexicallyScopedFeatures,
            result.innerArrowFunctionFeatures,
            state.takeModuleScopeData());
        node->setStartOffset(result.endOffset);
        node->setEndOffset(result.endOffset);
        node->setUsedPrivateNameCount(result.usedPrivateNameCount);
        if (!isFunctionParseMode(arguments.parseMode)) {
            source.provider()->setSourceURLDirective(swiftParseDirective(characters, result.sourceURLDirective));
            source.provider()->setSourceMappingURLDirective(swiftParseDirective(characters, result.sourceMappingURLDirective));
        }
        return node;
    }

    JSToken token;
    token.m_type = result.tokenType;
    token.m_startPosition = result.tokenStartPosition;
    token.m_endPosition = result.tokenEndPosition;

    // We can never see a syntax error when reparsing a function, since we should have reported the error when parsing
    // the containing program or eval code. A stack overflow is the parser's own report. (Parser::parse also tested
    // isFunctionMetadataNode(ParsedNode*), which is false for every ParsedNode: each is a ScopeNode.)
    if (result.hasStackOverflow) {
        error = ParserError(ParserError::StackOverflow, ParserError::SyntaxErrorNone, token);
        return nullptr;
    }

    int errorLine = static_cast<int>(source.provider()->documentLineColumnForOffset(result.endOffset).line);
    String errorMessage = state.errorMessage().isEmpty() ? String() : state.errorMessage().toString();
    ParserError::SyntaxErrorType errorType = ParserError::SyntaxErrorIrrecoverable;
    if (token.m_type == EOFTOK)
        errorType = ParserError::SyntaxErrorRecoverable;
    else if (token.m_type & UnterminatedCanBeErrorTokenFlag) {
        // Treat multiline capable unterminated literals as recoverable.
        if (token.m_type == UNTERMINATED_MULTILINE_COMMENT_ERRORTOK || token.m_type == UNTERMINATED_TEMPLATE_LITERAL_ERRORTOK)
            errorType = ParserError::SyntaxErrorRecoverable;
        else
            errorType = ParserError::SyntaxErrorUnterminatedLiteral;
    }
    error = ParserError(std::is_same_v<ParsedNode, EvalNode> ? ParserError::EvalError : ParserError::SyntaxError, errorType, token, errorMessage, errorLine);
    return nullptr;
}

template<class ParsedNode>
std::unique_ptr<ParsedNode> parseWithSwift(VM& vm, const SourceCode& source, const SwiftParseArguments& arguments, ParserError& error)
{
    ASSERT(!source.provider()->source().isNull());

    MonotonicTime before;
    if (Options::reportParseTimes()) [[unlikely]]
        before = MonotonicTime::now();

    auto result = parseWithSwiftWithoutTiming<ParsedNode>(vm, source, arguments, error);

    if (arguments.logsBuiltinErrors && arguments.builtinMode == JSParserBuiltinMode::Builtin && source.provider()->source().is8Bit() && !result) {
        ASSERT(error.isValid());
        if (error.type() != ParserError::StackOverflow)
            dataLogLn("Unexpected error compiling builtin: ", error.message(), " on line ", error.line(), " for function ", arguments.calleeName->impl(), ".");
    }

    if (Options::countParseTimes()) [[unlikely]]
        globalParseCount++;

    if (Options::reportParseTimes()) [[unlikely]] {
        MonotonicTime after = MonotonicTime::now();
        ParseHash hash(source);
        dataLogLn(result ? "Parsed #" : "Failed to parse #", hash.hashForCall(), "/#", hash.hashForConstruct(), " in ", (after - before).milliseconds(), " ms.");
    }

    return result;
}

template std::unique_ptr<ProgramNode> parseWithSwift<ProgramNode>(VM&, const SourceCode&, const SwiftParseArguments&, ParserError&);
template std::unique_ptr<ModuleProgramNode> parseWithSwift<ModuleProgramNode>(VM&, const SourceCode&, const SwiftParseArguments&, ParserError&);
template std::unique_ptr<EvalNode> parseWithSwift<EvalNode>(VM&, const SourceCode&, const SwiftParseArguments&, ParserError&);
template std::unique_ptr<FunctionNode> parseWithSwift<FunctionNode>(VM&, const SourceCode&, const SwiftParseArguments&, ParserError&);

} // namespace JSC
