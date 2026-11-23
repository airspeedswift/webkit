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

// Parser.cpp lines 2247-2278: the function declaration statement.

extension Parser {
    // Parser.cpp:2247
    mutating func parseFunctionDeclarationStatement<B: TreeBuilder>(
        _ context: inout B,
        _ parentAllowsFunctionDeclarationAsStatement: Bool,
        _ facade: inout JSC.JSParseFacade
    ) -> B.Statement {
        if strictMode {
            return semanticFail("Function declarations are only allowed inside blocks or switch statements in strict mode")
        }
        if !parentAllowsFunctionDeclarationAsStatement {
            return fail("Function declarations are only allowed inside block statements or at the top level of a program")
        }

        // Any function declaration that isn't in a block is a syntax error unless it's in an if/else statement, which
        // is treated as if it were inside a block statement: if (cond) function foo() { } is if (cond) { function foo() { } }.
        // AutoPopScope: the scope is popped on every way out that has not popped it.
        let blockScope = pushScope(&facade)
        var blockScopePopped = false
        defer {
            if !blockScopePopped {
                _ = popScope(blockScope, shouldTrackClosedVariables: false, takeContainers: false, &facade)
            }
        }
        withScope(blockScope) {
            $0.setIsLexicalScope()
            $0.preventVarDeclarations()
        }
        let location = tokenLocation

        let function = parseFunctionDeclaration(&context, .statement, .notExported, .standard, nil, &facade)
        if propagate {
            return .null
        }
        if function.isNull {
            return fail("Expected valid function statement after 'function' keyword")
        }
        let sourceElements = context.createSourceElements(&facade)
        context.appendStatement(&facade, sourceElements, function)
        blockScopePopped = true
        let (lexicalEnvironment, functionDeclarations) = popScope(
            blockScope,
            shouldTrackClosedVariables: B.needsFreeVariableInfo,
            takeContainers: B.createsAST,
            &facade
        )
        return context.createBlockStatement(&facade, location, sourceElements, lexicalEnvironment, functionDeclarations)
    }
}
