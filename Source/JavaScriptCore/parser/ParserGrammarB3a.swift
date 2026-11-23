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

// Parser.cpp lines 2070-2128: the block statement.

extension Parser {
    // Parser.cpp:2070
    mutating func parseBlockStatement<B: TreeBuilder>(
        _ context: inout B,
        _ type: BlockType = .normal,
        _ facade: inout JSC.JSParseFacade
    ) -> B.Statement {
        assert(match(.openBrace))

        // We should treat the first block statement of the function (the body of the function) as the lexical
        // scope of the function itself, and not the lexical scope of a 'block' statement within the function.
        let shouldPushLexicalScope = statementDepth > 0 || type == .staticBlock
        var lexicalScope = ScopeRef?.none
        var lexicalScopePopped = false
        // AutoCleanupLexicalScope: the scope is popped on every way out that has not popped it.
        defer {
            if let lexicalScope, !lexicalScopePopped {
                _ = popScope(lexicalScope, shouldTrackClosedVariables: false, takeContainers: false, &facade)
            }
        }
        if shouldPushLexicalScope {
            let newScope = pushScope(&facade)
            lexicalScope = newScope
            withScope(newScope) { $0.setIsLexicalScope() }
            switch type {
            case .catchBlock, .normal:
                withScope(newScope) {
                    if type == .catchBlock {
                        $0.setIsCatchBlockScope()
                    }
                    $0.preventVarDeclarations()
                }
            case .staticBlock:
                withScope(newScope) {
                    $0.setSourceParseMode(.ClassStaticBlockMode)
                    $0.expectedSuperBinding = .Needed
                }
            }
        }
        let location = tokenLocation
        let startOffset = token.startPosition.offset
        var lexicalEnvironment = JSC.JSParseEnvironment()
        var functionStack = JSC.JSParseFunctionStack()
        next([], &facade)
        if match(.closeBrace) {
            let endOffset = token.startPosition.offset
            next([], &facade)
            if let scopeToPop = lexicalScope {
                lexicalScopePopped = true
                (lexicalEnvironment, functionStack) = popScope(
                    scopeToPop,
                    shouldTrackClosedVariables: B.needsFreeVariableInfo,
                    takeContainers: B.createsAST,
                    &facade
                )
            }
            let result = context.createBlockStatement(&facade, location, .null, lexicalEnvironment, functionStack)
            context.setStartOffsetWithNode(&facade, result, startOffset)
            context.setEndOffset(&facade, result, endOffset)
            return result
        }
        let subtree = parseSourceElements(&context, .dontCheckForStrictMode, &facade)
        if subtree.isNull {
            return fail("Cannot parse the body of the block statement")
        }
        if !match(.closeBrace) {
            return fail("Expected a closing '}' at the end of a block statement")
        }
        let endOffset = token.startPosition.offset
        next([], &facade)
        if let scopeToPop = lexicalScope {
            lexicalScopePopped = true
            (lexicalEnvironment, functionStack) = popScope(
                scopeToPop,
                shouldTrackClosedVariables: B.needsFreeVariableInfo,
                takeContainers: B.createsAST,
                &facade
            )
        }
        let result = context.createBlockStatement(&facade, location, subtree, lexicalEnvironment, functionStack)
        context.setStartOffsetWithNode(&facade, result, startOffset)
        context.setEndOffset(&facade, result, endOffset)
        return result
    }
}
