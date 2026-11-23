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

// Parser.cpp lines 1482-1776: the for statement.

extension Parser {
    /// popLexicalScopeIfNecessary of parseForStatement: pops the for loop's lexical scope when it has one.
    private mutating func popForLoopLexicalScope<B: TreeBuilder>(
        _ context: inout B,
        _ lexicalScope: inout ScopeRef?,
        _ facade: inout JSC.JSParseFacade
    ) -> JSC.JSParseEnvironment {
        guard let scope = lexicalScope else {
            return JSC.JSParseEnvironment()
        }
        lexicalScope = nil
        return popScope(scope, shouldTrackClosedVariables: B.needsFreeVariableInfo, takeContainers: B.createsAST, &facade).lexicalVariables
    }

    // Parser.cpp:1482
    mutating func parseForStatement<B: TreeBuilder>(_ context: inout B, _ facade: inout JSC.JSParseFacade) -> B.Statement {
        assert(match(.forKeyword))
        let location = tokenLocation
        var isAwaitFor = false
        next([], &facade)

        let savedStatementDepth = statementDepth
        defer { statementDepth = savedStatementDepth }
        statementDepth &+= 1 // K10: one per token, below the source length

        if match(.awaitKeyword) {
            if !(scopes[topScope].isAsyncFunction || isModuleParseMode) {
                return semanticFail("for-await-of can only be used in an async function or async generator")
            }
            isAwaitFor = true
            withScope(currentFunctionScope()) { $0.setUsesAwait() }
            next([], &facade)
        }

        if !handleProductionOrFail(.openParen, "(", "start", "for-loop header", &facade) {
            return .null
        }
        let nonLHSCount = parserState.nonLHSCount
        var declarations = 0
        let declLocation = tokenLocation
        var declsStart = tokenStartPosition
        var decls = B.Expression.null
        var pattern = B.DestructuringPattern.null
        let isVarDeclaration = match(.varKeyword)
        let isConstDeclaration = match(.constKeyword)
        var isAsyncOf = false
        if matchContextualKeyword(.async, &facade) {
            let savePoint = createSavePoint(&context, &facade)
            next([], &facade)
            isAsyncOf = matchContextualKeyword(.of, &facade)
            restoreSavePoint(&context, savePoint, &facade)
        }
        var isUsingDeclaration = false
        var isAwaitUsingDeclaration = false
        if modes.useExplicitResourceManagement && match(.identifier)
            && token.data.ident.matches(.usingIdentifier, &facade)
            && !token.data.escaped
        {
            let savePoint = createSavePoint(&context, &facade)
            next([], &facade)
            if !lexer.hasLineTerminatorBeforeToken && matchSpecIdentifier(&facade) {
                if matchContextualKeyword(.of, &facade) {
                    // "for (using of ..." - the spec has [lookahead != `using` `of`] on ForDeclaration,
                    // so this is only a using declaration if 'of' is a binding name with an initializer.
                    // "for (using of = init; ...)" -> using declaration, 'of' is binding name
                    // "for (using of expr)" -> for-of loop, 'using' is identifier, 'of' is keyword
                    // "for (using of of expr)" -> for-of loop, 'using' is identifier, first 'of' is keyword
                    next([], &facade) // consume 'of'
                    if match(.equal) {
                        isUsingDeclaration = true
                    }
                } else {
                    isUsingDeclaration = true
                }
            }
            restoreSavePoint(&context, savePoint, &facade)
        } else if modes.useExplicitResourceManagement && match(.awaitKeyword)
            && !parserState.classFieldInitMasksAsync
            && (scopes[scopeIndex(currentFunctionScope())].isAsyncFunctionBoundary || isModuleParseMode)
        {
            let savePoint = createSavePoint(&context, &facade)
            next([], &facade)
            if !lexer.hasLineTerminatorBeforeToken
                && match(.identifier)
                && token.data.ident.matches(.usingIdentifier, &facade)
                && !token.data.escaped
            {
                next([], &facade)
                // Note: unlike sync `using`, there is no [lookahead != `of`] constraint for `await using`,
                // so `for (await using of of expr)` binds `of` as an identifier.
                if !lexer.hasLineTerminatorBeforeToken && matchSpecIdentifier(&facade) {
                    isAwaitUsingDeclaration = true
                }
            }
            restoreSavePoint(&context, savePoint, &facade)
            if isAwaitUsingDeclaration {
                withScope(currentFunctionScope()) { $0.setUsesAwait() }
            }
        }
        var isLetDeclaration = match(.letKeyword)
        var isLetIdentifier = false
        if isLetDeclaration {
            let savePoint = createSavePoint(&context, &facade)
            next([], &facade)
            if !strictMode && !matchIdentifierOrPossiblyEscapedContextualKeyword(&facade) && !match(.openBrace) && !match(.openBracket) {
                restoreSavePoint(&context, savePoint, &facade)
                isLetDeclaration = false
                isLetIdentifier = true
            }
        }
        let isAnyUsingDeclaration = isUsingDeclaration || isAwaitUsingDeclaration
        let isLexicalDeclaration = isLetDeclaration || isConstDeclaration || isAnyUsingDeclaration
        var forLoopConstDoesNotHaveInitializer = false
        var forLoopInitializerContainsClosure = false

        // AutoCleanupLexicalScope.
        var lexicalScope: ScopeRef? = nil
        defer {
            if let scope = lexicalScope {
                _ = popScope(scope, shouldTrackClosedVariables: false, takeContainers: false, &facade)
            }
        }

        // The C++ gotos: standardForLoop and enumerationLoop.
        var gotoStandardForLoop = false
        var gotoEnumerationLoop = false

        if isVarDeclaration || isLexicalDeclaration {
            // for (var/let/const/using IDENT in/of expression) statement
            // for (var/let/const varDeclarationList; expressionOpt; expressionOpt)
            if isLexicalDeclaration {
                let newScope = pushScope(&facade)
                lexicalScope = newScope
                withScope(newScope) {
                    $0.setIsLexicalScope()
                    $0.preventVarDeclarations()
                }
            }

            var forInTarget = B.DestructuringPattern.null
            var forInInitializer = B.Expression.null
            allowsIn = false
            var initStart = JSC.JSTextPosition()
            var initEnd = JSC.JSTextPosition()
            let declarationType: DeclarationType
            if isVarDeclaration {
                declarationType = .varDeclaration
            } else if isLetDeclaration {
                declarationType = .letDeclaration
            } else if isConstDeclaration {
                declarationType = .constDeclaration
            } else if isUsingDeclaration {
                declarationType = .usingDeclaration
            } else if isAwaitUsingDeclaration {
                declarationType = .awaitUsingDeclaration
            } else {
                preconditionFailure("not reached")
            }
            let candidatesScope = current
            let candidateCountBeforeInitializer = facade.nameSetSize(scopes[topScope].storage, .ClosedVariableCandidates)
            decls = parseVariableDeclarationList(
                &context,
                &declarations,
                &forInTarget,
                &forInInitializer,
                &declsStart,
                &initStart,
                &initEnd,
                .forLoopContext,
                declarationType,
                .notExported,
                &forLoopConstDoesNotHaveInitializer,
                isLetDeclaration,
                &facade
            )
            forLoopInitializerContainsClosure =
                facade.nameSetSize(scopes[scopeIndex(candidatesScope)].storage, .ClosedVariableCandidates) > candidateCountBeforeInitializer
            allowsIn = true
            if decls.isNull && hasError {
                return .null
            }

            // Remainder of a standard for loop is handled identically
            guard match(.semicolon) else {
                if declarations != 1 {
                    return fail("can only declare a single variable in an enumeration")
                }

                // Handle for-in with var declaration
                let inLocation = tokenStartPosition
                var isOfEnumeration = false
                if !match(.inKeyword) {
                    if !matchContextualKeyword(.of, &facade) {
                        return fail("Expected either 'in' or 'of' in enumeration syntax")
                    }
                    isOfEnumeration = true
                    next([], &facade)
                } else {
                    if isAnyUsingDeclaration {
                        return fail("Cannot use 'using' declaration in for-in loop")
                    }
                    if isAwaitFor {
                        return fail("Expected 'of' in for-await syntax")
                    }
                    next([], &facade)
                }

                let hasAnyAssignments = !forInInitializer.isNull
                if hasAnyAssignments {
                    if isOfEnumeration {
                        return semanticFail("Cannot assign to the loop variable inside a for-of loop header")
                    }
                    if strictMode || (isLetDeclaration || isConstDeclaration) || !context.isBindingNode(&facade, forInTarget) {
                        return semanticFail("Cannot assign to the loop variable inside a for-in loop header")
                    }
                }

                // While for-in uses Expression, for-of / for-await-of use AssignmentExpression.
                // https://tc39.es/ecma262/#sec-for-in-and-for-of-statements
                let expr: B.Expression
                if isOfEnumeration {
                    expr = parseAssignmentExpression(&context, &facade)
                } else {
                    expr = parseExpression(&context, &facade)
                }
                if expr.isNull {
                    return fail("Expected expression to enumerate")
                }
                recordPauseLocation(context.breakpointLocation(&facade, expr), &facade)
                let exprEnd = lastTokenEndPosition

                if !handleProductionOrFail(.closeParen, ")", "end", isOfEnumeration ? "for-of header" : "for-in header", &facade) {
                    return .null
                }

                var unused = JSC.JSParseIdentifier()
                var unusedLength: UInt32 = 0
                startLoop()
                let statement = parseStatement(&context, &unused, &unusedLength, &facade)
                endLoop()
                if statement.isNull {
                    return fail(ErrorMessage.text("Expected statement as body of for-" + (isOfEnumeration ? "of" : "in") + " statement"))
                }
                let lexicalVariables = popForLoopLexicalScope(&context, &lexicalScope, &facade)
                if isOfEnumeration {
                    return context.createForOfLoopWithDestructuringPattern(
                        &facade,
                        isAwaitFor,
                        location,
                        forInTarget,
                        expr,
                        statement,
                        declLocation,
                        declsStart,
                        inLocation,
                        exprEnd,
                        lexicalVariables
                    )
                }
                assert(!isAwaitFor)
                if isVarDeclaration && !forInInitializer.isNull {
                    return context.createForInLoop(
                        &facade,
                        location,
                        decls,
                        expr,
                        statement,
                        declLocation,
                        declsStart,
                        inLocation,
                        exprEnd,
                        lexicalVariables
                    )
                }
                return context.createForInLoopWithDestructuringPattern(
                    &facade,
                    location,
                    forInTarget,
                    expr,
                    statement,
                    declLocation,
                    declsStart,
                    inLocation,
                    exprEnd,
                    lexicalVariables
                )
            }
            gotoStandardForLoop = true
        }

        if !gotoStandardForLoop {
            if !match(.semicolon) {
                if match(.openBrace) || match(.openBracket) {
                    let savePoint = createSavePoint(&context, &facade)
                    pattern = tryParseDestructuringPatternExpression(&context, .AssignmentExpression, &facade)
                    if !pattern.isNull && (match(.inKeyword) || matchContextualKeyword(.of, &facade)) {
                        gotoEnumerationLoop = true
                    } else {
                        pattern = .null
                        restoreSavePoint(&context, savePoint, &facade)
                    }
                }
                if !gotoEnumerationLoop {
                    allowsIn = false
                    if isAsyncOf && isAwaitFor {
                        next([], &facade)
                        decls = createResolveAndUseVariable(
                            &context,
                            facade.wellKnownIdentifier(.async),
                            false,
                            declsStart,
                            declLocation,
                            &facade
                        )
                    } else {
                        decls = parseExpression(&context, &facade)
                    }
                    allowsIn = true
                    if decls.isNull {
                        return fail("Cannot parse for loop declarations")
                    }
                    recordPauseLocation(context.breakpointLocation(&facade, decls), &facade)
                }
            }
        }

        if gotoStandardForLoop || (!gotoEnumerationLoop && match(.semicolon)) {
            if isAwaitFor {
                return fail("Unexpected a ';' in for-await-of header")
            }
            // Standard for loop
            if !decls.isNull {
                recordPauseLocation(context.breakpointLocation(&facade, decls), &facade)
            }
            next([], &facade)
            var condition = B.Expression.null
            if forLoopConstDoesNotHaveInitializer && isConstDeclaration {
                return fail("const variables in for loops must have initializers")
            }
            if forLoopConstDoesNotHaveInitializer && isAnyUsingDeclaration {
                return fail("'using' declaration requires an initializer")
            }

            if !match(.semicolon) {
                condition = parseExpression(&context, &facade)
                if condition.isNull {
                    return fail("Cannot parse for loop condition expression")
                }
                recordPauseLocation(context.breakpointLocation(&facade, condition), &facade)
            }
            if !consumeOrFail(.semicolon, "Expected a ';' after the for loop condition expression", &facade) {
                return .null
            }

            var increment = B.Expression.null
            if !match(.closeParen) {
                increment = parseExpression(&context, &facade)
                if increment.isNull {
                    return fail("Cannot parse for loop iteration expression")
                }
                recordPauseLocation(context.breakpointLocation(&facade, increment), &facade)
            }
            if !handleProductionOrFail(.closeParen, ")", "end", "for-loop header", &facade) {
                return .null
            }
            var unused = JSC.JSParseIdentifier()
            var unusedLength: UInt32 = 0
            startLoop()
            let statement = parseStatement(&context, &unused, &unusedLength, &facade)
            endLoop()
            if statement.isNull {
                return fail("Expected a statement as the body of a for loop")
            }
            let lexicalVariables = popForLoopLexicalScope(&context, &lexicalScope, &facade)
            return context.createForLoop(
                &facade,
                location,
                decls,
                condition,
                increment,
                statement,
                lexicalVariables,
                forLoopInitializerContainsClosure
            )
        }

        // For-in and For-of loop
        if nonLHSCount != parserState.nonLHSCount {
            return fail("Expected a reference on the left hand side of an enumeration statement")
        }
        var isOfEnumeration = false
        let inLocation = tokenStartPosition
        if !match(.inKeyword) {
            if !matchContextualKeyword(.of, &facade) {
                return fail("Expected either 'in' or 'of' in enumeration syntax")
            }
            if isLetIdentifier {
                return fail("The left hand side of a for-of statement cannot start with 'let'")
            }
            if isAsyncOf && !isAwaitFor {
                return fail("The left hand side of a for-of statement cannot be 'async'")
            }
            isOfEnumeration = true
            next([], &facade)
        } else {
            if isAwaitFor {
                return fail("Expected 'of' in for-await syntax")
            }
            next([], &facade)
        }

        // While for-in uses Expression, for-of / for-await-of use AssignmentExpression.
        // https://tc39.es/ecma262/#sec-for-in-and-for-of-statements
        let expr: B.Expression
        if isOfEnumeration {
            expr = parseAssignmentExpression(&context, &facade)
        } else {
            expr = parseExpression(&context, &facade)
        }
        if expr.isNull {
            return fail(ErrorMessage.text("Cannot parse subject for-" + (isOfEnumeration ? "of" : "in") + " statement"))
        }
        recordPauseLocation(context.breakpointLocation(&facade, expr), &facade)
        let exprEnd = lastTokenEndPosition

        if !handleProductionOrFail(.closeParen, ")", "end", isOfEnumeration ? "for-of header" : "for-in header", &facade) {
            return .null
        }
        var unused = JSC.JSParseIdentifier()
        var unusedLength: UInt32 = 0
        startLoop()
        let statement = parseStatement(&context, &unused, &unusedLength, &facade)
        endLoop()
        if statement.isNull {
            return fail(ErrorMessage.text("Expected a statement as the body of a for-" + (isOfEnumeration ? "of" : "in") + " loop"))
        }
        if !pattern.isNull {
            assert(decls.isNull)
            let lexicalVariables = popForLoopLexicalScope(&context, &lexicalScope, &facade)
            if isOfEnumeration {
                return context.createForOfLoopWithDestructuringPattern(
                    &facade,
                    isAwaitFor,
                    location,
                    pattern,
                    expr,
                    statement,
                    declLocation,
                    declsStart,
                    inLocation,
                    exprEnd,
                    lexicalVariables
                )
            }
            assert(!isAwaitFor)
            return context.createForInLoopWithDestructuringPattern(
                &facade,
                location,
                pattern,
                expr,
                statement,
                declLocation,
                declsStart,
                inLocation,
                exprEnd,
                lexicalVariables
            )
        }

        if !isSimpleAssignmentTarget(&context, decls, false, &facade) {
            return semanticFail("Left side of assignment is not a reference")
        }

        let lexicalVariables = popForLoopLexicalScope(&context, &lexicalScope, &facade)
        if isOfEnumeration {
            return context.createForOfLoop(
                &facade,
                isAwaitFor,
                location,
                decls,
                expr,
                statement,
                declLocation,
                declsStart,
                inLocation,
                exprEnd,
                lexicalVariables
            )
        }
        assert(!isAwaitFor)
        return context.createForInLoop(
            &facade,
            location,
            decls,
            expr,
            statement,
            declLocation,
            declsStart,
            inLocation,
            exprEnd,
            lexicalVariables
        )
    }
}
