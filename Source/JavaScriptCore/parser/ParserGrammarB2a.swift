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

// Parser.cpp lines 1776-1909: the break, continue, return, throw and with statements.

extension Parser {
    // Parser.cpp:1776
    mutating func parseBreakStatement<B: TreeBuilder>(_ context: inout B, _ facade: inout JSC.JSParseFacade) -> B.Statement {
        assert(match(.breakKeyword))
        let location = tokenLocation
        let start = tokenStartPosition
        var end = tokenEndPosition
        next([], &facade)

        var isBreakValid: Bool? = nil
        if scopes[topScope].isStaticBlock {
            isBreakValid = breakIsValid
            if !scopes[topScope].breakIsValid && isBreakValid == false {
                return semanticFail("'break' cannot cross static block boundary")
            }
        }

        if autoSemiColon(&facade) {
            if !(isBreakValid ?? breakIsValid) {
                return semanticFail("'break' is only valid inside a switch or loop statement")
            }
            return context.createBreakStatement(&facade, location, facade.wellKnownIdentifier(.nullIdentifier), start, end)
        }
        if !matchSpecIdentifier(&facade) {
            return fail("Expected an identifier as the target for a break statement")
        }
        let ident = token.data.ident
        if label(ident, &facade) == nil {
            return semanticFail(message(.text("Cannot use the undeclared label '"), .identifier(ident), .text("'")))
        }
        end = tokenEndPosition
        next([], &facade)
        if !autoSemiColon(&facade) {
            return fail("Expected a ';' following a targeted break statement")
        }
        return context.createBreakStatement(&facade, location, ident, start, end)
    }

    // Parser.cpp:1804
    mutating func parseContinueStatement<B: TreeBuilder>(_ context: inout B, _ facade: inout JSC.JSParseFacade) -> B.Statement {
        assert(match(.continueKeyword))
        let location = tokenLocation
        let start = tokenStartPosition
        var end = tokenEndPosition
        next([], &facade)

        var isContinueValid: Bool? = nil
        if scopes[topScope].isStaticBlock {
            isContinueValid = continueIsValid
            if !scopes[topScope].continueIsValid && isContinueValid == false {
                return semanticFail("'continue' cannot cross static block boundary")
            }
        }

        if autoSemiColon(&facade) {
            if !(isContinueValid ?? continueIsValid) {
                return semanticFail("'continue' is only valid inside a loop statement")
            }
            return context.createContinueStatement(&facade, location, facade.wellKnownIdentifier(.nullIdentifier), start, end)
        }
        if !matchSpecIdentifier(&facade) {
            return fail("Expected an identifier as the target for a continue statement")
        }
        let ident = token.data.ident
        guard let targetLabel = label(ident, &facade) else {
            return semanticFail(message(.text("Cannot use the undeclared label '"), .identifier(ident), .text("'")))
        }
        if !targetLabel.isLoop {
            return semanticFail(
                message(.text("Cannot continue to the label '"), .identifier(ident), .text("' as it is not targeting a loop"))
            )
        }
        end = tokenEndPosition
        next([], &facade)
        if !autoSemiColon(&facade) {
            return fail("Expected a ';' following a targeted continue statement")
        }
        return context.createContinueStatement(&facade, location, ident, start, end)
    }

    // Parser.cpp:1834
    mutating func parseReturnStatement<B: TreeBuilder>(_ context: inout B, _ facade: inout JSC.JSParseFacade) -> B.Statement {
        assert(match(.returnKeyword))
        parserState.returnStatementCount &+= 1 // K10: one per token, below the source length
        let location = tokenLocation
        if !(scopes[topScope].isFunction && !scopes[topScope].isStaticBlock) {
            return semanticFail("Return statements are only valid inside functions")
        }
        let start = tokenStartPosition
        var end = tokenEndPosition
        next([], &facade)
        // We do the auto semicolon check before attempting to parse expression
        // as we need to ensure the a line break after the return correctly terminates
        // the statement
        if match(.semicolon) {
            end = tokenEndPosition
        }

        if autoSemiColon(&facade) {
            return context.createReturnStatement(&facade, location, .null, start, end)
        }
        let expr = parseExpression(&context, &facade)
        if expr.isNull {
            return fail("Cannot parse the return expression")
        }
        end = lastTokenEndPosition
        if match(.semicolon) {
            end = tokenEndPosition
        }
        if !autoSemiColon(&facade) {
            return fail("Expected a ';' following a return statement")
        }
        return context.createReturnStatement(&facade, location, expr, start, end)
    }

    // Parser.cpp:1861
    mutating func parseThrowStatement<B: TreeBuilder>(_ context: inout B, _ facade: inout JSC.JSParseFacade) -> B.Statement {
        assert(match(.throwKeyword))
        let location = tokenLocation
        let start = tokenStartPosition
        next([], &facade)
        if match(.semicolon) {
            return fail("Expected expression after 'throw'")
        }
        if autoSemiColon(&facade) {
            return semanticFail("Cannot have a newline after 'throw'")
        }

        let expr = parseExpression(&context, &facade)
        if expr.isNull {
            return fail("Cannot parse expression for throw statement")
        }
        let end = lastTokenEndPosition
        if !autoSemiColon(&facade) {
            return fail("Expected a ';' after a throw statement")
        }

        return context.createThrowStatement(&facade, location, expr, start, end)
    }

    // Parser.cpp:1879
    mutating func parseWithStatement<B: TreeBuilder>(_ context: inout B, _ facade: inout JSC.JSParseFacade) -> B.Statement {
        assert(match(.withKeyword))
        let location = tokenLocation
        if strictMode {
            return semanticFail("'with' statements are not valid in strict mode")
        }
        scopes[topScope].setNeedsFullActivation()
        next([], &facade)

        if !handleProductionOrFail(.openParen, "(", "start", "subject of a 'with' statement", &facade) {
            return .null
        }
        let start = tokenStart
        let expr = parseExpression(&context, &facade)
        if expr.isNull {
            return fail("Cannot parse 'with' subject expression")
        }
        recordPauseLocation(context.breakpointLocation(&facade, expr), &facade)
        let end = lastTokenEndPosition
        if !handleProductionOrFail(.closeParen, ")", "start", "subject of a 'with' statement", &facade) {
            return .null
        }

        // AutoPopScope: the scope is popped on every way out that has not popped it.
        let withScope = pushScope(&facade)
        var withScopePopped = false
        defer {
            if !withScopePopped {
                _ = popScope(withScope, shouldTrackClosedVariables: false, takeContainers: false, &facade)
            }
        }
        self.withScope(withScope) {
            $0.setTaintedByWithScope()
            $0.preventAllVariableDeclarations()
        }

        var unused = JSC.JSParseIdentifier()
        var unusedLength: UInt32 = 0
        let statement = parseStatement(&context, &unused, &unusedLength, &facade)
        if statement.isNull {
            return fail("A 'with' statement must have a body")
        }

        let result = context.createWithStatement(&facade, location, expr, statement, start, end)
        withScopePopped = true
        _ = popScope(withScope, shouldTrackClosedVariables: B.needsFreeVariableInfo, takeContainers: false, &facade)
        return result
    }
}
