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

// Parser.cpp lines 4289-4420: parseAssignmentExpression.

extension Parser {
    /// The assignment operator `type` stands for, or nil when it is not one.
    private func assignmentOperator(_ type: TokenType) -> JSC.Operator? {
        switch type {
        case .equal: return JSC.Operator.Equal
        case .plusEqual: return JSC.Operator.PlusEq
        case .minusEqual: return JSC.Operator.MinusEq
        case .multEqual: return JSC.Operator.MultEq
        case .divEqual: return JSC.Operator.DivEq
        case .lShiftEqual: return JSC.Operator.LShift
        case .rShiftEqual: return JSC.Operator.RShift
        case .urShiftEqual: return JSC.Operator.URShift
        case .bitAndEqual: return JSC.Operator.BitAndEq
        case .bitXorEqual: return JSC.Operator.BitXOrEq
        case .bitOrEqual: return JSC.Operator.BitOrEq
        case .modEqual: return JSC.Operator.ModEq
        case .powEqual: return JSC.Operator.PowEq
        case .coalesceEqual: return JSC.Operator.CoalesceEq
        case .orEqual: return JSC.Operator.OrEq
        case .andEqual: return JSC.Operator.AndEq
        default: return nil
        }
    }

    // Parser.cpp:4289
    mutating func parseAssignmentExpression<B: TreeBuilder>(_ context: inout B, _ facade: inout JSC.JSParseFacade) -> B.Expression {
        assert(!hasError)

        guard canRecurse(&facade) else {
            return failForStackOverflow()
        }

        if match(.yieldKeyword) && !canUseIdentifierYield {
            return parseYieldExpression(&context, &facade)
        }

        var start = tokenStartPosition
        let location = tokenLocation
        let initialAssignmentCount = parserState.assignmentCount
        let initialNonLHSCount = parserState.nonLHSCount
        let maybeAssignmentPattern = match(.openBrace) || match(.openBracket)
        let wasOpenParen = match(.openParen)
        // Do not use matchSpecIdentifier() here since it is slower than isIdentifierOrKeyword.
        // Whether spec identifier is will be validated by isArrowFunctionParameters().
        let wasIdentifierOrKeyword = matchIdentifierOrKeyword() || token.type == .escapedKeyword
        let maybeValidArrowFunctionStart = wasOpenParen || wasIdentifierOrKeyword
        var savePoint: SavePoint?
        if maybeValidArrowFunctionStart || maybeAssignmentPattern {
            savePoint = createSavePoint(&context, &facade)
        }
        var usedVariablesSize: UInt32 = 0

        if wasOpenParen {
            usedVariablesSize = pushParenthesesUsedVariableSet(&facade)
        }
        // Unless the parentheses turn out to be arrow function parameters, the uses inside them belong
        // to this scope. Fold their set back so the number of sets stays bounded by nesting depth.
        defer {
            if wasOpenParen {
                mergeParenthesesUsedVariableSet(usedVariablesSize, &facade)
            }
        }

        var lhs = parseConditionalExpression(&context, &facade)

        // The 'await' error caught in parseConditionalExpression must not escape from parseAssignmentExpression
        // for `class C { static { ((x = await) => 0); } }`: the usage of `await` is strictly limited in a class
        // static block, so the error is captured directly.
        if lhs.isNull && scopes[topScope].isStaticBlock && match(.awaitKeyword) {
            return .null
        }

        if maybeValidArrowFunctionStart && !match(.eof) {
            let isArrowFunctionToken = match(.arrowFunction)
            if lhs.isNull || isArrowFunctionToken {
                var shouldReturnResult = false
                // swift-format-ignore: NeverForceUnwrap
                let result = parseArrowFunctionCandidate(
                    &context,
                    &savePoint!,
                    location,
                    isArrowFunctionToken,
                    wasOpenParen,
                    Int(usedVariablesSize),
                    &shouldReturnResult,
                    &facade
                )
                if shouldReturnResult {
                    return result
                }
            }
        }

        if lhs.isNull && !maybeAssignmentPattern {
            return .null
        }

        if maybeAssignmentPattern && (lhs.isNull || (match(.equal) && context.isObjectOrArrayLiteral(&facade, lhs))) {
            // swift-format-ignore: NeverForceUnwrap
            return parseDestructuringAssignment(&context, &savePoint!, location, lhs.isNull, &facade)
        }

        if lhs.isNull {
            return fail("Cannot parse expression")
        }
        if initialNonLHSCount != parserState.nonLHSCount {
            if token.type.rawValue >= TokenType.equal.rawValue && token.type.rawValue <= TokenType.andEqual.rawValue {
                return failLeftHandSideMustBeReference()
            }
            return lhs
        }

        var assignmentStack: Int32 = 0
        var hadAssignment = false
        while let op = assignmentOperator(token.type) {
            parserState.nonTrivialExpressionCount &+= 1 // K10: one per token, below the source length
            hadAssignment = true
            if context.isMetaProperty(&facade, lhs) {
                return failMetaPropertyAssignment(&context, lhs, &facade)
            }
            // Even if in sloppy mode, we should throw a syntax error for logical assignment expressions that are not simple.
            // https://tc39.es/ecma262/#sec-assignment-operators-static-semantics-early-errors
            let isLogical = op == JSC.Operator.CoalesceEq || op == JSC.Operator.OrEq || op == JSC.Operator.AndEq
            if !isSimpleAssignmentTarget(&context, lhs, isLogical, &facade) {
                return semanticFail("Left side of assignment is not a reference")
            }
            context.assignmentStackAppend(&facade, &assignmentStack, lhs, start, tokenStartPosition, parserState.assignmentCount, op)
            start = tokenStartPosition
            parserState.assignmentCount &+= 1 // K10: one per token, below the source length
            next(B.dontBuildStrings, &facade)
            if strictMode && parserState.lastIdentifier.index != 0 && context.isResolve(&facade, lhs) {
                let lastIdentifier = parserState.lastIdentifier
                if lastIdentifier.matches(.eval, &facade) {
                    return semanticFail("Cannot modify 'eval' in strict mode")
                }
                if lastIdentifier.matches(.arguments, &facade) {
                    return semanticFail("Cannot modify 'arguments' in strict mode")
                }
                parserState.lastIdentifier = JSC.JSParseIdentifier()
            }
            lhs = parseAssignmentExpression(&context, &facade)
            if lhs.isNull {
                return fail("Cannot parse the right hand side of an assignment expression")
            }
            if initialNonLHSCount != parserState.nonLHSCount {
                if token.type.rawValue >= TokenType.equal.rawValue && token.type.rawValue <= TokenType.andEqual.rawValue {
                    return failLeftHandSideMustBeReference()
                }
                break
            }
        }

        if hadAssignment {
            parserState.nonLHSCount &+= 1 // K10: one per token, below the source length
        }

        while assignmentStack != 0 {
            lhs = context.createAssignment(
                &facade,
                location,
                &assignmentStack,
                lhs,
                initialAssignmentCount,
                parserState.assignmentCount,
                lastTokenEndPosition
            )
        }

        return lhs
    }

    /// The uses inside parentheses go to a set of their own until it is known whether they are arrow function parameters.
    @inline(never)
    private mutating func pushParenthesesUsedVariableSet(_ facade: inout JSC.JSParseFacade) -> UInt32 {
        let size = scopes[topScope].currentUsedVariablesSize(&facade)
        scopes[topScope].pushUsedVariableSet(&facade)
        return size
    }

    @inline(never)
    private mutating func mergeParenthesesUsedVariableSet(_ size: UInt32, _ facade: inout JSC.JSParseFacade) {
        scopes[topScope].mergeIntoPreviousUsedVariables(size, &facade)
    }

    /// The error paths of parseAssignmentExpression, out of line so that the message is not built in its frame.
    @inline(never)
    private mutating func failLeftHandSideMustBeReference<Result: TreeHandle>() -> Result {
        semanticFail(message(.text("Left hand side of operator '"), tokenSourceText, .text("' must be a reference")))
    }

    @inline(never)
    private mutating func failMetaPropertyAssignment<B: TreeBuilder>(
        _ context: inout B,
        _ lhs: B.Expression,
        _ facade: inout JSC.JSParseFacade
    ) -> B.Expression {
        semanticFail(
            message(
                .text(Swift.String(describing: metaPropertyName(&context, lhs, &facade))),
                .text(" can't be the left hand side of an assignment expression")
            )
        )
    }

    /// getToken: the source text of the current token.
    private var tokenSourceText: ErrorMessagePart {
        .source(start: Int(token.startPosition.offset), end: Int(token.endPosition.offset))
    }
}
