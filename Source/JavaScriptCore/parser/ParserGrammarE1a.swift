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

// Parser.cpp lines 4179-4288: parseExpression, metaPropertyName, isSimpleAssignmentTarget,
// parseDestructuringAssignment and parseArrowFunctionCandidate.

extension Parser {
    /// Parser.h's SavePointWithError: a save point and the lexer's and the parser's pending errors.
    fileprivate struct SavePointWithError {
        var savePoint: SavePoint
        var lexerError: Bool
        var lexerErrorMessage: LexerErrorMessage
        var parserErrorMessage: ErrorMessage?
    }

    /// Parser.h's swapSavePointForError: the current state, with its errors, is returned and `oldSavePoint` restored.
    private mutating func swapSavePointForError<B: TreeBuilder>(
        _ context: inout B,
        _ oldSavePoint: SavePoint,
        _ facade: inout JSC.JSParseFacade
    ) -> SavePointWithError {
        // createSavePoint asserts there is no error, which is the case the save point for an error exists for.
        var state = parserState
        state.unaryTokenStackDepth = context.unaryTokenStackDepth(&facade)
        var savePoint = SavePoint(
            parserState: state,
            lexerState: LexerState(
                startOffset: token.startPosition.offset,
                lastTokenLocation: lastTokenLocation,
                hasLineTerminatorBeforeToken: lexer.hasLineTerminatorBeforeToken,
                lastTokenType: lastTokenType
            )
        )
        let result = SavePointWithError(
            savePoint: savePoint,
            lexerError: lexer.sawError,
            lexerErrorMessage: lexer.errorMessage,
            parserErrorMessage: errorMessage
        )
        // Make sure the new save point's unary stack is what oldSavePoint had, as it may contain stale information.
        savePoint.parserState.unaryTokenStackDepth = oldSavePoint.parserState.unaryTokenStackDepth
        restoreSavePoint(&context, oldSavePoint, &facade)
        return SavePointWithError(
            savePoint: savePoint,
            lexerError: result.lexerError,
            lexerErrorMessage: result.lexerErrorMessage,
            parserErrorMessage: result.parserErrorMessage
        )
    }

    /// Parser.h's restoreSavePointWithError: restoreSavePoint, then the errors the save point holds.
    private mutating func restoreSavePointWithError<B: TreeBuilder>(
        _ context: inout B,
        _ saved: SavePointWithError,
        _ facade: inout JSC.JSParseFacade
    ) {
        restoreSavePoint(&context, saved.savePoint, &facade)
        lexer.setSawError(saved.lexerError)
        lexer.setErrorMessage(saved.lexerErrorMessage)
        errorMessage = saved.parserErrorMessage
    }

    // Parser.cpp:4179
    mutating func parseExpression<B: TreeBuilder>(_ context: inout B, _ facade: inout JSC.JSParseFacade) -> B.Expression {
        guard canRecurse(&facade) else {
            return failForStackOverflow()
        }
        let headLocation = tokenLocation
        let node = parseAssignmentExpression(&context, &facade)
        if node.isNull {
            return fail("Cannot parse expression")
        }
        context.setEndOffset(&facade, node, Int32(bitPattern: lastTokenLocation.endOffset))
        if !match(.comma) {
            return node
        }
        recordPauseLocation(context.breakpointLocation(&facade, node), &facade)
        next([], &facade)
        parserState.nonTrivialExpressionCount &+= 1 // K10: one per token, below the source length
        parserState.nonLHSCount &+= 1 // K10: one per token, below the source length
        var tailLocation = tokenLocation
        var right = parseAssignmentExpression(&context, &facade)
        if right.isNull {
            return fail("Cannot parse expression in a comma expression")
        }
        recordPauseLocation(context.breakpointLocation(&facade, right), &facade)
        context.setEndOffset(&facade, right, Int32(bitPattern: lastTokenLocation.endOffset))
        let head = context.createCommaExpr(&facade, headLocation, node)
        var tail = context.appendToCommaExpr(&facade, tailLocation, head, right)
        while match(.comma) {
            next(B.dontBuildStrings, &facade)
            tailLocation = tokenLocation
            right = parseAssignmentExpression(&context, &facade)
            if right.isNull {
                return fail("Cannot parse expression in a comma expression")
            }
            context.setEndOffset(&facade, right, Int32(bitPattern: lastTokenLocation.endOffset))
            recordPauseLocation(context.breakpointLocation(&facade, right), &facade)
            tail = context.appendToCommaExpr(&facade, tailLocation, tail, right)
        }
        context.setEndOffset(&facade, head, Int32(bitPattern: lastTokenLocation.endOffset))
        return head
    }

    // Parser.cpp:4213
    mutating func metaPropertyName<B: TreeBuilder>(
        _ context: inout B,
        _ expr: B.Expression,
        _ facade: inout JSC.JSParseFacade
    ) -> StaticString {
        if context.isNewTarget(&facade, expr) {
            return "new.target"
        }
        if context.isImportMeta(&facade, expr) {
            return "import.meta"
        }
        fatalError("metaPropertyName: not new.target or import.meta")
    }

    // Parser.cpp:4224
    mutating func isSimpleAssignmentTarget<B: TreeBuilder>(
        _ context: inout B,
        _ expr: B.Expression,
        _ ignoreStrictCheck: Bool = false,
        _ facade: inout JSC.JSParseFacade
    ) -> Bool {
        // Web compatibility concerns prevent us from handling a function call LHS as an early error in sloppy mode.
        // See https://github.com/tc39/ecma262/pull/3568 for details.
        context.isLocation(&facade, expr) || (!(strictMode || ignoreStrictCheck) && context.isFunctionCall(&facade, expr))
    }

    // Parser.cpp:4232
    mutating func parseDestructuringAssignment<B: TreeBuilder>(
        _ context: inout B,
        _ savePoint: inout SavePoint,
        _ location: JSC.JSTokenLocation,
        _ isPossiblePattern: Bool,
        _ facade: inout JSC.JSParseFacade
    ) -> B.Expression {
        let expressionErrorLocation = swapSavePointForError(&context, savePoint, &facade)
        let pattern = tryParseDestructuringPatternExpression(&context, .AssignmentExpression, &facade)

        // restoreSavePointWithError is used only when isPossiblePattern, as this produces a better error message.
        if isPossiblePattern && (pattern.isNull || !match(.equal)) {
            restoreSavePointWithError(&context, expressionErrorLocation, &facade)
            return .null
        }
        if pattern.isNull {
            return fail("Cannot parse assignment pattern")
        }
        if !consumeOrFail(.equal, "Expected '=' following assignment pattern", &facade) {
            return .null
        }
        let rhs = parseAssignmentExpression(&context, &facade)
        if rhs.isNull {
            return .null
        }
        return context.createDestructuringAssignment(&facade, location, pattern, rhs)
    }

    // Parser.cpp:4252
    mutating func parseArrowFunctionCandidate<B: TreeBuilder>(
        _ context: inout B,
        _ savePoint: inout SavePoint,
        _ location: JSC.JSTokenLocation,
        _ isArrowFunctionToken: Bool,
        _ wasOpenParen: Bool,
        _ usedVariablesSize: Int,
        _ shouldReturnResult: inout Bool,
        _ facade: inout JSC.JSParseFacade
    ) -> B.Expression {
        let errorRestorationSavePoint = swapSavePointForError(&context, savePoint, &facade)
        var isAsync = false
        if matchContextualKeyword(.async, &facade) {
            next([], &facade)
            if !lexer.hasLineTerminatorBeforeToken && (match(.openParen) || matchSpecIdentifier(&facade)) {
                isAsync = true
            } else {
                // This is async => ... case. So this "async" is not a contextual keyword, it is parameter name.
                restoreSavePoint(&context, savePoint, &facade)
            }
        }

        if isArrowFunctionParameters(&context, &facade) {
            if wasOpenParen {
                scopes[topScope].revertToPreviousUsedVariables(UInt32(truncatingIfNeeded: usedVariablesSize), &facade)
            }
            shouldReturnResult = true
            return parseArrowFunctionExpression(&context, isAsync, location, &facade)
        }

        // propagateError only when isArrowFunctionToken, as this produces a better error message than restoring
        // errorRestorationSavePoint.
        if isArrowFunctionToken && hasError {
            shouldReturnResult = true
            return .null
        }

        restoreSavePointWithError(&context, errorRestorationSavePoint, &facade)
        if isArrowFunctionToken {
            shouldReturnResult = true
            return failDueToUnexpectedToken()
        }
        return .null
    }
}
