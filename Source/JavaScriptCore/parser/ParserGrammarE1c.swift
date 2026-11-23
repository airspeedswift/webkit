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

internal import JSCSwiftBoundary

// Parser.cpp lines 4421-4612: parseYieldExpression, parseAwaitExpression, parseConditionalExpression, isBinaryOperator
// and parseBinaryExpression.

/// isUnaryOpExcludingUpdateOp.
private func isUnaryOpExcludingUpdateOp(_ token: TokenType) -> Bool {
    if token.isUpdateOp {
        return false
    }
    return token.isUnaryOp
}

extension Parser {
    // Parser.cpp:4421
    mutating func parseYieldExpression<B: TreeBuilder>(_ context: inout B, _ facade: inout JSC.JSParseFacade) -> B.Expression {
        // YieldExpression[In] :
        //     yield
        //     yield [no LineTerminator here] AssignmentExpression[?In, Yield]
        //     yield [no LineTerminator here] * AssignmentExpression[?In, Yield]
        if !(scopes[topScope].isGeneratorFunction && !scopes[topScope].isArrowFunctionBoundary) {
            return fail("Cannot use yield expression out of generator")
        }
        if parserState.functionParsePhase == .parameters {
            return fail("Cannot use yield expression within parameters")
        }
        if parserState.isParsingClassFieldInitializer {
            return fail("Cannot use yield expression inside class field initializer expression")
        }

        let location = tokenLocation
        let divotStart = tokenStartPosition
        let savePoint = createSavePoint(&context, &facade)
        next([], &facade)
        if lexer.hasLineTerminatorBeforeToken {
            return context.createYield(&facade, location)
        }

        let delegate = consume(.times, [], &facade)
        let argumentStart = tokenStartPosition
        let argument = parseAssignmentExpression(&context, &facade)
        if argument.isNull {
            restoreSavePoint(&context, savePoint, &facade)
            next([], &facade)
            return context.createYield(&facade, location)
        }
        return context.createYield(&facade, location, argument, delegate, divotStart, argumentStart, lastTokenEndPosition)
    }

    // Parser.cpp:4457
    mutating func parseAwaitExpression<B: TreeBuilder>(_ context: inout B, _ facade: inout JSC.JSParseFacade) -> B.Expression {
        let location = tokenLocation
        let divotStart = tokenStartPosition
        next([], &facade)
        let argumentStart = tokenStartPosition
        let argument = parseUnaryExpressionOutOfLine(&context, &facade)
        if argument.isNull {
            return fail("Failed to parse await expression")
        }
        if match(.pow) {
            return fail(
                "Ambiguous unary expression in the left hand side of the exponentiation expression; parentheses must be used to disambiguate the expression"
            )
        }
        withScope(currentFunctionScope()) { $0.setUsesAwait() }
        return context.createAwait(&facade, location, argument, divotStart, argumentStart, lastTokenEndPosition)
    }

    // Parser.cpp:4476
    mutating func parseConditionalExpression<B: TreeBuilder>(_ context: inout B, _ facade: inout JSC.JSParseFacade) -> B.Expression {
        let location = tokenLocation
        let cond = parseBinaryExpression(&context, &facade)
        if cond.isNull {
            return fail("Cannot parse expression")
        }
        if !match(.question) {
            return cond
        }
        parserState.nonTrivialExpressionCount &+= 1 // K10: one per token, below the source length
        parserState.nonLHSCount &+= 1 // K10: one per token, below the source length
        next(B.dontBuildStrings, &facade)
        var lhs = B.Expression.null
        do {
            // this block is necessary so that we don't leave `in` enabled for the rhs
            let savedAllowsIn = allowsIn
            allowsIn = true
            defer { allowsIn = savedAllowsIn }
            lhs = parseAssignmentExpression(&context, &facade)
        }
        if lhs.isNull {
            return fail("Cannot parse left hand side of ternary operator")
        }
        context.setEndOffset(&facade, lhs, Int32(truncatingIfNeeded: lastTokenLocation.endOffset))
        if !consume(.colon, B.dontBuildStrings, &facade) {
            return fail("Expected ':' in ternary operator")
        }

        let rhs = parseAssignmentExpression(&context, &facade)
        if rhs.isNull {
            return fail("Cannot parse right hand side of ternary operator")
        }
        context.setEndOffset(&facade, rhs, Int32(truncatingIfNeeded: lastTokenLocation.endOffset))
        return context.createConditionalExpr(&facade, location, cond, lhs, rhs)
    }

    // Parser.cpp:4510
    func isBinaryOperator(_ token: TokenType) -> Int {
        if allowsIn {
            return Int(
                token.rawValue
                    & (TokenType.binaryOpPrecedenceMask << TokenType.binaryOpAllowsInPrecedenceAdditionalShift)
            )
        }
        return Int(token.rawValue & TokenType.binaryOpPrecedenceMask)
    }

    // Parser.cpp:4518
    mutating func parseBinaryExpression<B: TreeBuilder>(_ context: inout B, _ facade: inout JSC.JSParseFacade) -> B.Expression {
        var operandStackDepth: Int32 = 0
        var operatorStackDepth: Int32 = 0
        let savedBinaryExpression = context.enterBinaryExpression()
        defer { context.leaveBinaryExpression(savedBinaryExpression) }
        let location = tokenLocation
        var hasLogicalOperator = false
        var hasCoalesceOperator = false

        var previousOperator: UInt32 = 0
        while true {
            let exprStart = tokenStartPosition
            let initialAssignments = parserState.assignmentCount
            let leadingTokenTypeForUnaryExpression = token.type

            var current = B.Expression.null
            if match(.privateName) {
                let ident = token.data.ident
                scopes[topScope].usePrivateName(ident, &facade)
                seenPrivateNameUse = true
                next([], &facade)
                if token.type != .inKeyword || previousOperator >= TokenType.inKeyword.rawValue {
                    return semanticFail("Bare private name can only be used as the left-hand side of an `in` expression")
                }
                current = context.createPrivateIdentifierNode(&facade, location, ident)
            } else {
                current = parseUnaryExpression(&context, &facade)
            }
            if current.isNull {
                return fail("Cannot parse expression")
            }

            context.appendBinaryExpressionInfo(
                &facade,
                &operandStackDepth,
                current,
                exprStart,
                lastTokenEndPosition,
                lastTokenEndPosition,
                initialAssignments != parserState.assignmentCount
            )
            let precedence = Int32(isBinaryOperator(token.type))
            if precedence == 0 {
                break
            }

            // 12.6 https://tc39.github.io/ecma262/#sec-exp-operator
            // The left hand side of an ExponentiationExpression is an UpdateExpression, not a UnaryExpression, so a
            // unary operator other than an update operator leading the left hand side is an early error.
            // `**` has the highest precedence of the binary operators, so checking the leading operator of
            // parseUnaryExpression is enough.
            if match(.pow) && isUnaryOpExcludingUpdateOp(leadingTokenTypeForUnaryExpression) {
                return fail(
                    "Ambiguous unary expression in the left hand side of the exponentiation expression; parentheses must be used to disambiguate the expression"
                )
            }

            // Mixing ?? with || or && is an early error. Since ?? is the lowest-precedence binary operator, it
            // suffices to check whether these ever coexist in the operator stack.
            if match(.and) || match(.or) {
                hasLogicalOperator = true
            } else if match(.coalesce) {
                hasCoalesceOperator = true
            }
            if hasLogicalOperator && hasCoalesceOperator {
                return fail(
                    "Coalescing and logical operators used together in the same expression; parentheses must be used to disambiguate"
                )
            }

            parserState.nonTrivialExpressionCount &+= 1 // K10: one per token, below the source length
            parserState.nonLHSCount &+= 1 // K10: one per token, below the source length
            let operatorToken = token.type.rawValue
            next(B.dontBuildStrings, &facade)

            while operatorStackDepth != 0 && context.operatorStackShouldReduce(&facade, precedence) {
                let rhs = context.getFromOperandStack(&facade, -1)
                let lhs = context.getFromOperandStack(&facade, -2)
                context.shrinkOperandStackBy(&facade, &operandStackDepth, 2)
                context.appendBinaryOperation(&facade, location, &operandStackDepth, &operatorStackDepth, lhs, rhs)
                context.operatorStackPop(&facade, &operatorStackDepth)
            }
            context.operatorStackAppend(&facade, &operatorStackDepth, Int32(bitPattern: operatorToken), precedence)
            previousOperator = operatorToken
        }
        while operatorStackDepth != 0 {
            let rhs = context.getFromOperandStack(&facade, -1)
            let lhs = context.getFromOperandStack(&facade, -2)
            context.shrinkOperandStackBy(&facade, &operandStackDepth, 2)
            context.appendBinaryOperation(&facade, location, &operandStackDepth, &operatorStackDepth, lhs, rhs)
            context.operatorStackPop(&facade, &operatorStackDepth)
        }
        return context.popOperandStack(&facade, &operandStackDepth)
    }
}
