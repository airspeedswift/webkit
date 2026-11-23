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

// Parser.cpp lines 1909-2070: the switch, try and debugger statements.

extension Parser {
    // Parser.cpp:1909
    mutating func parseSwitchStatement<B: TreeBuilder>(_ context: inout B, _ facade: inout JSC.JSParseFacade) -> B.Statement {
        assert(match(.switchKeyword))
        let location = tokenLocation
        next([], &facade)
        if !handleProductionOrFail(.openParen, "(", "start", "subject of a 'switch'", &facade) {
            return .null
        }
        let expr = parseExpression(&context, &facade)
        if expr.isNull {
            return fail("Cannot parse switch subject expression")
        }
        recordPauseLocation(context.breakpointLocation(&facade, expr), &facade)

        if !handleProductionOrFail(.closeParen, ")", "end", "subject of a 'switch'", &facade) {
            return .null
        }
        if !handleProductionOrFail(.openBrace, "{", "start", "body of a 'switch'", &facade) {
            return .null
        }
        // AutoPopScope: the scope is popped on every way out that has not popped it.
        let lexicalScope = pushScope(&facade)
        var lexicalScopePopped = false
        defer {
            if !lexicalScopePopped {
                _ = popScope(lexicalScope, shouldTrackClosedVariables: false, takeContainers: false, &facade)
            }
        }
        withScope(lexicalScope) {
            $0.setIsLexicalScope()
            $0.preventVarDeclarations()
        }
        startSwitch()
        let firstClauses = parseSwitchClauses(&context, &facade)
        if propagate {
            return .null
        }

        let defaultClause = parseSwitchDefaultClause(&context, &facade)
        if propagate {
            return .null
        }

        let secondClauses = parseSwitchClauses(&context, &facade)
        if propagate {
            return .null
        }
        endSwitch()
        if !handleProductionOrFail(.closeBrace, "}", "end", "body of a 'switch'", &facade) {
            return .null
        }

        lexicalScopePopped = true
        let (lexicalEnvironment, functionDeclarations) = popScope(
            lexicalScope,
            shouldTrackClosedVariables: B.needsFreeVariableInfo,
            takeContainers: B.createsAST,
            &facade
        )
        return context.createSwitchStatement(
            &facade,
            location,
            expr,
            firstClauses,
            defaultClause,
            secondClauses,
            lexicalEnvironment,
            functionDeclarations
        )
    }

    // Parser.cpp:1941
    mutating func parseSwitchClauses<B: TreeBuilder>(_ context: inout B, _ facade: inout JSC.JSParseFacade) -> B.ClauseList {
        if !match(.caseKeyword) {
            return .null
        }
        var startOffset = Int32(bitPattern: tokenStart)
        next([], &facade)
        var condition = parseExpression(&context, &facade)
        if condition.isNull {
            return fail("Cannot parse switch clause")
        }
        if !consumeOrFail(.colon, "Expected a ':' after switch clause expression", &facade) {
            return .null
        }
        var statements = parseSourceElements(&context, .dontCheckForStrictMode, &facade)
        if statements.isNull {
            return fail("Cannot parse the body of a switch clause")
        }
        var clause = context.createClause(&facade, condition, statements)
        context.setStartOffset(&facade, clause, startOffset)
        let clauseList = context.createClauseList(&facade, clause)
        var tail = clauseList

        while match(.caseKeyword) {
            startOffset = Int32(bitPattern: tokenStart)
            next([], &facade)
            condition = parseExpression(&context, &facade)
            if condition.isNull {
                return fail("Cannot parse switch case expression")
            }
            if !consumeOrFail(.colon, "Expected a ':' after switch clause expression", &facade) {
                return .null
            }
            statements = parseSourceElements(&context, .dontCheckForStrictMode, &facade)
            if statements.isNull {
                return fail("Cannot parse the body of a switch clause")
            }
            clause = context.createClause(&facade, condition, statements)
            context.setStartOffset(&facade, clause, startOffset)
            tail = context.createClauseList(&facade, tail, clause)
        }
        return clauseList
    }

    // Parser.cpp:1973
    mutating func parseSwitchDefaultClause<B: TreeBuilder>(_ context: inout B, _ facade: inout JSC.JSParseFacade) -> B.Clause {
        if !match(.defaultKeyword) {
            return .null
        }
        let startOffset = Int32(bitPattern: tokenStart)
        next([], &facade)
        if !consumeOrFail(.colon, "Expected a ':' after switch default clause", &facade) {
            return .null
        }
        let statements = parseSourceElements(&context, .dontCheckForStrictMode, &facade)
        if statements.isNull {
            return fail("Cannot parse the body of a switch default clause")
        }
        let result = context.createClause(&facade, .null, statements)
        context.setStartOffset(&facade, result, startOffset)
        return result
    }

    // Parser.cpp:1988
    mutating func parseTryStatement<B: TreeBuilder>(_ context: inout B, _ facade: inout JSC.JSParseFacade) -> B.Statement {
        assert(match(.tryKeyword))
        let location = tokenLocation
        var tryBlock = B.Statement.null
        var catchPattern = B.DestructuringPattern.null
        var catchBlock = B.Statement.null
        var finallyBlock = B.Statement.null
        next([], &facade)
        if !match(.openBrace) {
            return fail("Expected a block statement as body of a try statement")
        }

        let returnStatementCountBeforeTryBlock = parserState.returnStatementCount
        tryBlock = parseBlockStatement(&context, .normal, &facade)
        if tryBlock.isNull {
            return fail("Cannot parse the body of try block")
        }
        let tryBlockContainsReturn = parserState.returnStatementCount != returnStatementCountBeforeTryBlock
        var catchEnvironment = JSC.JSParseEnvironment()
        if consume(.catchKeyword, [], &facade) {
            if match(.openBrace) {
                catchBlock = parseBlockStatement(&context, .normal, &facade)
                if catchBlock.isNull {
                    return fail("Unable to parse 'catch' block")
                }
            } else {
                if !handleProductionOrFail(.openParen, "(", "start", "'catch' target", &facade) {
                    return .null
                }
                // DepthManager statementDepth.
                let savedStatementDepth = statementDepth
                defer { statementDepth = savedStatementDepth }
                statementDepth &+= 1 // K10: one per token, below the source length
                // AutoPopScope: the scope is popped on every way out that has not popped it.
                let catchScope = pushScope(&facade)
                var catchScopePopped = false
                defer {
                    if !catchScopePopped {
                        _ = popScope(catchScope, shouldTrackClosedVariables: false, takeContainers: false, &facade)
                    }
                }
                withScope(catchScope) {
                    $0.setIsLexicalScope()
                    $0.preventVarDeclarations()
                }
                var ident: JSC.JSParseIdentifier? = nil
                if matchSpecIdentifier(&facade) {
                    if isDisallowedIdentifierAwait(token, &facade) {
                        return semanticFail(
                            message(
                                .text("Cannot use 'await' as a \(destructuringKindToVariableKindName(.destructureToCatchParameters)) "),
                                .text(disallowedIdentifierAwaitReason())
                            )
                        )
                    }
                    withScope(catchScope) { $0.setIsSimpleCatchParameterScope() }
                    let name = token.data.ident
                    ident = name
                    catchPattern = context.createBindingLocation(
                        &facade,
                        token.location,
                        name,
                        token.startPosition,
                        token.endPosition,
                        .DeclarationStatement
                    )
                    next([], &facade)
                    let declarationResult = withScope(catchScope) { $0.declareLexicalVariable(name, isConstant: false, &facade) }
                    if strictMode && declarationResult.contains(.invalidStrictMode) {
                        return semanticFail(
                            message(.text("Cannot declare a catch variable named '"), .identifier(name), .text("' in strict mode"))
                        )
                    }
                } else {
                    var duplicateIdentifier = JSC.JSParseIdentifier()
                    var hasDestructuringPattern = false
                    catchPattern = parseDestructuringPattern(
                        &context,
                        .destructureToCatchParameters,
                        .notExported,
                        &duplicateIdentifier,
                        &hasDestructuringPattern,
                        .DeclarationStatement,
                        0,
                        &facade
                    )
                    if catchPattern.isNull {
                        return fail("Cannot parse this destructuring pattern")
                    }
                }
                if !handleProductionOrFail(.closeParen, ")", "end", "'catch' target", &facade) {
                    return .null
                }
                if !match(.openBrace) {
                    return fail("Expected exception handler to be a block statement")
                }
                catchBlock = parseBlockStatement(&context, .catchBlock, &facade)
                if catchBlock.isNull {
                    return fail("Unable to parse 'catch' block")
                }
                // Handle `try { } catch (/* never used */ error) { }`
                if let name = ident {
                    let ci = scopeIndex(catchScope)
                    if !scopes[ci].usedVariablesContains(name, &facade) && !scopes[ci].usesEval
                        && !scopes[ci].hasVariableBeingHoisted(name, &facade)
                    {
                        catchPattern = .null
                    }
                }
                catchScopePopped = true
                var functionStack: JSC.JSParseFunctionStack
                (catchEnvironment, functionStack) = popScope(
                    catchScope,
                    shouldTrackClosedVariables: B.needsFreeVariableInfo,
                    takeContainers: B.createsAST,
                    &facade
                )
                _ = functionStack
            }
        }

        if consume(.finallyKeyword, [], &facade) {
            if !match(.openBrace) {
                return fail("Expected block statement for finally body")
            }
            finallyBlock = parseBlockStatement(&context, .normal, &facade)
            if finallyBlock.isNull {
                return fail("Cannot parse finally body")
            }
        }
        if catchBlock.isNull && finallyBlock.isNull {
            return fail("Try statements must have at least a catch or finally block")
        }

        if tryBlockContainsReturn && finallyBlock.isNull && scopes[scopeIndex(currentFunctionScope())].constructorKind == .Extends {
            // Empty `finally` statement is necessary to prevent BytecodeGenerator::emitReturn() from being
            // called inside the `try` block, which would otherwise result in errors thrown at steps 10-12
            // of https://tc39.es/ecma262/#sec-ecmascript-function-objects-construct-argumentslist-newtarget
            // being caught by the `catch` block.
            finallyBlock = context.createEmptyStatement(&facade, location)
        }

        return context.createTryStatement(&facade, location, tryBlock, catchPattern, catchBlock, finallyBlock, catchEnvironment)
    }

    // Parser.cpp:2060
    mutating func parseDebuggerStatement<B: TreeBuilder>(_ context: inout B, _ facade: inout JSC.JSParseFacade) -> B.Statement {
        assert(match(.debuggerKeyword))
        let location = tokenLocation
        next([], &facade)
        if !autoSemiColon(&facade) {
            return fail("Debugger keyword must be followed by a ';'")
        }
        return context.createDebugger(&facade, location)
    }
}
