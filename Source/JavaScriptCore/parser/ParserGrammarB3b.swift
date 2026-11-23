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

// Parser.cpp lines 2128-2247: parseStatement.

extension Parser {
    // Parser.cpp:2128
    mutating func parseStatement<B: TreeBuilder>(
        _ context: inout B,
        _ directive: inout JSC.JSParseIdentifier,
        _ directiveLiteralLength: inout UInt32,
        _ facade: inout JSC.JSParseFacade
    ) -> B.Statement {
        // DepthManager statementDepth.
        let savedStatementDepth = statementDepth
        defer { statementDepth = savedStatementDepth }
        statementDepth &+= 1 // K10: one per token, below the source length
        var nonTrivialExpressionCount: Int32 = 0
        guard canRecurse(&facade) else {
            return failForStackOverflow()
        }
        var result = B.Statement.null
        var shouldSetEndOffset = true
        var shouldSetPauseLocation = false
        let parentAllowsFunctionDeclarationAsStatement = immediateParentAllowsFunctionDeclarationInStatement
        immediateParentAllowsFunctionDeclarationInStatement = false

        switch token.type {
        case .openBrace:
            result = parseBlockStatement(&context, .normal, &facade)
            shouldSetEndOffset = false
        case .varKeyword:
            result = parseVariableDeclaration(&context, .varDeclaration, .notExported, &facade)
            shouldSetPauseLocation = true
        case .functionKeyword:
            result = parseFunctionDeclarationStatement(&context, parentAllowsFunctionDeclarationAsStatement, &facade)
        case .semicolon:
            let location = tokenLocation
            next([], &facade)
            result = context.createEmptyStatement(&facade, location)
        case .ifKeyword:
            result = parseIfStatement(&context, &facade)
        case .doKeyword:
            result = parseDoWhileStatement(&context, &facade)
        case .whileKeyword:
            result = parseWhileStatement(&context, &facade)
        case .forKeyword:
            result = parseForStatement(&context, &facade)
        case .continueKeyword:
            result = parseContinueStatement(&context, &facade)
            shouldSetPauseLocation = true
        case .breakKeyword:
            result = parseBreakStatement(&context, &facade)
            shouldSetPauseLocation = true
        case .returnKeyword:
            result = parseReturnStatement(&context, &facade)
            shouldSetPauseLocation = true
        case .withKeyword:
            result = parseWithStatement(&context, &facade)
        case .switchKeyword:
            result = parseSwitchStatement(&context, &facade)
        case .throwKeyword:
            result = parseThrowStatement(&context, &facade)
            shouldSetPauseLocation = true
        case .tryKeyword:
            result = parseTryStatement(&context, &facade)
        case .debuggerKeyword:
            result = parseDebuggerStatement(&context, &facade)
            shouldSetPauseLocation = true
        case .eof, .caseKeyword, .closeBrace, .defaultKeyword:
            // These tokens imply the end of a set of source elements
            return .null
        case .escapedKeyword, .letKeyword, .identifier, .awaitKeyword, .yieldKeyword:
            if token.type == .escapedKeyword && !matchAllowedEscapedContextualKeyword(&facade) {
                return failDueToUnexpectedToken()
            }
            let allowFunctionDeclarationAsStatement = false
            result = parseExpressionOrLabelStatement(&context, allowFunctionDeclarationAsStatement, &facade)
            shouldSetPauseLocation = !context.shouldSkipPauseLocation(&facade, result)
        default:
            if token.type == .string {
                directive = token.data.ident
                let location = token.location
                directiveLiteralLength = location.endOffset - location.startOffset
                nonTrivialExpressionCount = parserState.nonTrivialExpressionCount
            }
            let exprStatement = parseExpressionStatement(&context, &facade)
            if directive.index != 0 && nonTrivialExpressionCount != parserState.nonTrivialExpressionCount {
                directive = JSC.JSParseIdentifier()
            }
            result = exprStatement
            shouldSetPauseLocation = true
        }

        if !result.isNull {
            if shouldSetEndOffset {
                context.setEndOffset(&facade, result, Int32(bitPattern: lastTokenLocation.endOffset))
            }
            if shouldSetPauseLocation {
                recordPauseLocation(context.breakpointLocation(&facade, result), &facade)
            }
        }

        return result
    }
}
