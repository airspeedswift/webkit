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

// Parser.cpp lines 3491-3786: the expression-or-label statement, the expression statement, the if statement, and the
// module name, import clause item and import attributes that parseImportDeclaration uses.

/// Parser.cpp's LabelInfo.
private struct LabelInfo {
    var ident: JSC.JSParseIdentifier
    var start: JSC.JSTextPosition
    var end: JSC.JSTextPosition
}

extension Parser {
    /// Parser.cpp:3491.
    ///
    /// Out of line, as its callers' frames are on every recursion and its own is small.
    @inline(never)
    mutating func parseExpressionOrLabelStatement<B: TreeBuilder>(
        _ context: inout B,
        _ allowFunctionDeclarationAsStatement: Bool,
        _ facade: inout JSC.JSParseFacade
    ) -> B.Statement {
        // Expression and Label statements are ambiguous at LL(1), so we have a special case that looks for a colon as
        // the next character in the input.
        if !nextTokenIsColon() {
            return parseExpressionStatement(&context, &facade)
        }
        return parseLabelledStatement(&context, allowFunctionDeclarationAsStatement, &facade)
    }

    /// parseExpressionOrLabelStatement's labels, out of line: its locals and messages stay out of the frame of every
    /// expression statement on the recursion.
    @inline(never)
    mutating func parseLabelledStatement<B: TreeBuilder>(
        _ context: inout B,
        _ allowFunctionDeclarationAsStatement: Bool,
        _ facade: inout JSC.JSParseFacade
    ) -> B.Statement {
        var labels: [LabelInfo] = []
        var location = JSC.JSTokenLocation()
        var isFirstLabel = true
        repeat {
            if !isFirstLabel && !nextTokenIsColon() {
                // If we hit this path we're making a expression statement, which by definition can't make use of
                // continue/break so we can just ignore any labels we might have accumulated.
                return parseExpressionStatement(&context, &facade)
            }
            isFirstLabel = false

            if isPossiblyEscapedLet(token, &facade) && strictMode {
                return semanticFail(.text("Cannot use 'let' as a label \(disallowedIdentifierLetReason())"))
            }
            if isDisallowedIdentifierAwait(token, &facade) {
                return semanticFail(.text("Cannot use 'await' as a label \(disallowedIdentifierAwaitReason())"))
            }
            if isDisallowedIdentifierYield(token, &facade) {
                return semanticFail(.text("Cannot use 'yield' as a label \(disallowedIdentifierYieldReason())"))
            }

            let ident = token.data.ident
            let start = tokenStartPosition
            let end = tokenEndPosition
            location = tokenLocation
            next([], &facade)
            if !consumeOrFail(.colon, "Labels must be followed by a ':'", &facade) {
                return .null
            }

            // This is O(N^2) over the current list of consecutive labels, but I have never seen more than one label
            // in a row in the real world.
            for existing in labels where facade.sameIdentifier(ident, existing.ident) {
                return fail(message(.text("Attempted to redeclare the label '"), .identifier(ident), .text("'")))
            }
            if label(ident, &facade) != nil {
                return fail(message(.text("Cannot find scope for the label '"), .identifier(ident), .text("'")))
            }
            labels.append(LabelInfo(ident: ident, start: start, end: end))
        } while matchSpecIdentifier(&facade)
        var isLoop = false
        switch token.type {
        case .forKeyword, .whileKeyword, .doKeyword:
            isLoop = true
        default:
            break
        }
        var unused = JSC.JSParseIdentifier()
        var unusedLength: UInt32 = 0
        let labelScope = current
        for info in labels {
            pushLabel(info.ident, isLoop: isLoop)
        }
        var statement = B.Statement.null
        if allowFunctionDeclarationAsStatement && match(.functionKeyword) && !strictMode {
            statement = parseFunctionDeclaration(&context, .statement, .notExported, .standard, nil, &facade)
        } else {
            statement = parseStatement(&context, &unused, &unusedLength, &facade)
        }
        for _ in labels {
            popLabel(labelScope)
        }
        if statement.isNull {
            return fail("Cannot parse statement")
        }
        for i in 0..<labels.count {
            let info = labels[labels.count - i - 1]
            statement = context.createLabelStatement(&facade, location, info.ident, statement, info.start, info.end)
        }
        return statement
    }

    // Parser.cpp:3556
    mutating func parseExpressionStatement<B: TreeBuilder>(_ context: inout B, _ facade: inout JSC.JSParseFacade) -> B.Statement {
        switch token.type {
        // https://tc39.es/ecma262/#sec-expression-statement
        // Despite the spec's requirement to fail from FUNCTION token here, Annex B.3.1 permits a labelled
        // FunctionDeclaration in sloppy mode for web compatibility reasons. We implement this semantics in
        // parseExpressionOrLabelStatement().
        case .classKeyword:
            return fail("'class' declaration is not directly within a block statement")
        case .letKeyword:
            let savePoint = createSavePoint(&context, &facade)
            next([], &facade)
            if match(.openBracket) {
                return fail("Cannot use lexical declaration in single-statement context")
            }
            restoreSavePoint(&context, savePoint, &facade)
        case .identifier:
            if matchContextualKeyword(.async, &facade) {
                let savePoint = createSavePoint(&context, &facade)
                next([], &facade)
                if match(.functionKeyword) && !lexer.hasLineTerminatorBeforeToken {
                    return fail("Cannot use async function declaration in single-statement context")
                }
                restoreSavePoint(&context, savePoint, &facade)
            }
        default:
            break
        }

        let start = tokenStartPosition
        let location = tokenLocation
        let expression = parseExpression(&context, &facade)
        if expression.isNull {
            return fail("Cannot parse expression statement")
        }
        if !autoSemiColon(&facade) {
            return failDueToUnexpectedToken()
        }
        return context.createExprStatement(&facade, location, expression, start)
    }

    // Parser.cpp:3594
    mutating func parseIfStatement<B: TreeBuilder>(_ context: inout B, _ facade: inout JSC.JSParseFacade) -> B.Statement {
        assert(match(.ifKeyword))
        let ifLocation = tokenLocation
        next([], &facade)
        if !handleProductionOrFail2(.openParen, "(", "start", "'if' condition", &facade) {
            return .null
        }

        let condition = parseExpression(&context, &facade)
        if condition.isNull {
            return fail("Expected an expression as the condition for an if statement")
        }
        recordPauseLocation(context.breakpointLocation(&facade, condition), &facade)
        if !handleProductionOrFail2(.closeParen, ")", "end", "'if' condition", &facade) {
            return .null
        }

        var unused = JSC.JSParseIdentifier()
        var unusedLength: UInt32 = 0
        immediateParentAllowsFunctionDeclarationInStatement = true
        let trueBlock = parseStatement(&context, &unused, &unusedLength, &facade)
        if trueBlock.isNull {
            return fail("Expected a statement as the body of an if block")
        }

        if !match(.elseKeyword) {
            return context.createIfStatement(&facade, ifLocation, condition, trueBlock, .null)
        }

        var tempLocation = tokenLocation
        next([], &facade)
        if !match(.ifKeyword) {
            // A plain 'else': no chain, so no stacks (an Array allocates on its first append).
            let block = parseElseBlock(&context, &facade)
            if block.isNull {
                return .null
            }
            return context.createIfStatement(&facade, ifLocation, condition, trueBlock, block)
        }

        var exprStack: [(B.Expression, JSC.JSTokenLocation)] = []
        var statementStack: [B.Statement] = []
        var trailingElse = false
        while true {
            next([], &facade)

            if !handleProductionOrFail2(.openParen, "(", "start", "'if' condition", &facade) {
                return .null
            }

            let innerCondition = parseExpression(&context, &facade)
            if innerCondition.isNull {
                return fail("Expected an expression as the condition for an if statement")
            }
            recordPauseLocation(context.breakpointLocation(&facade, innerCondition), &facade)
            if !handleProductionOrFail2(.closeParen, ")", "end", "'if' condition", &facade) {
                return .null
            }
            var unused = JSC.JSParseIdentifier()
            var unusedLength: UInt32 = 0
            immediateParentAllowsFunctionDeclarationInStatement = true
            let innerTrueBlock = parseStatement(&context, &unused, &unusedLength, &facade)
            if innerTrueBlock.isNull {
                return fail("Expected a statement as the body of an if block")
            }
            exprStack.append((innerCondition, tempLocation))
            statementStack.append(innerTrueBlock)
            if !match(.elseKeyword) {
                break
            }
            tempLocation = tokenLocation
            next([], &facade)
            if !match(.ifKeyword) {
                let block = parseElseBlock(&context, &facade)
                if block.isNull {
                    return .null
                }
                statementStack.append(block)
                trailingElse = true
                break
            }
        }

        if !trailingElse {
            let (condition, location) = exprStack.removeLast()
            let trueBlock = statementStack.removeLast()
            let ifStatement = context.createIfStatement(&facade, location, condition, trueBlock, .null)
            context.setEndOffset(&facade, ifStatement, context.endOffset(&facade, trueBlock))
            statementStack.append(ifStatement)
        }

        while !exprStack.isEmpty {
            let (condition, location) = exprStack.removeLast()
            let falseBlock = statementStack.removeLast()
            let trueBlock = statementStack.removeLast()
            let ifStatement = context.createIfStatement(&facade, location, condition, trueBlock, falseBlock)
            context.setEndOffset(&facade, ifStatement, context.endOffset(&facade, falseBlock))
            statementStack.append(ifStatement)
        }

        return context.createIfStatement(&facade, ifLocation, condition, trueBlock, statementStack[statementStack.count - 1])
    }

    /// The statement after an 'else' that is not followed by 'if'.
    private mutating func parseElseBlock<B: TreeBuilder>(_ context: inout B, _ facade: inout JSC.JSParseFacade) -> B.Statement {
        var unused = JSC.JSParseIdentifier()
        var unusedLength: UInt32 = 0
        immediateParentAllowsFunctionDeclarationInStatement = true
        let block = parseStatement(&context, &unused, &unusedLength, &facade)
        if block.isNull {
            return fail("Expected a statement as the body of an else block")
        }
        return block
    }

    // Parser.cpp:3666
    mutating func parseModuleName<B: TreeBuilder>(_ context: inout B, _ facade: inout JSC.JSParseFacade) -> B.ModuleName {
        // ModuleName (ModuleSpecifier in the spec) represents the module name imported by the script.
        // http://www.ecma-international.org/ecma-262/6.0/#sec-imports
        // http://www.ecma-international.org/ecma-262/6.0/#sec-exports
        let specifierLocation = tokenLocation
        if !match(.string) {
            return fail("Imported modules names must be string literals")
        }
        let moduleName = token.data.ident
        next([], &facade)
        return context.createModuleName(&facade, specifierLocation, moduleName)
    }

    // Parser.cpp:3679
    mutating func parseImportClauseItem<B: TreeBuilder>(
        _ context: inout B,
        _ specifierType: ImportSpecifierType,
        _ facade: inout JSC.JSParseFacade
    ) -> B.ImportSpecifier {
        // Produced node is the item of the ImportClause.
        // That is the ImportSpecifier, ImportedDefaultBinding or NameSpaceImport.
        // http://www.ecma-international.org/ecma-262/6.0/#sec-imports
        let specifierLocation = tokenLocation
        var localNameToken = Token()
        var importedName = JSC.JSParseIdentifier()
        var localName = JSC.JSParseIdentifier()

        switch specifierType {
        case .namespaceImport:
            // NameSpaceImport :
            // * as ImportedBinding
            // e.g.
            //     * as namespace
            assert(match(.times))
            importedName = facade.wellKnownIdentifier(.starNamespacePrivateName)
            next([], &facade)

            if !matchContextualKeyword(.as, &facade) {
                return fail("Expected 'as' before imported binding name")
            }
            next([], &facade)

            if !matchSpecIdentifier(&facade) {
                return fail("Expected a variable name for the import declaration")
            }
            localNameToken = token
            localName = token.data.ident
            next([], &facade)

        case .namedImport:
            // ImportSpecifier :
            // ImportedBinding
            // IdentifierName as ImportedBinding
            // ModuleExportName as ImportedBinding
            // e.g.
            //     A
            //     A as B
            assert(matchIdentifierOrKeyword() || match(.string))
            let isModuleExportName = match(.string)
            localName = token.data.ident
            importedName = localName
            localNameToken = token
            if isModuleExportName && facade.identifierHasUnpairedSurrogate(localName) {
                return fail("Expected a well-formed-unicode string for the module export name")
            }
            next([], &facade)

            let useAs = matchContextualKeyword(.as, &facade)
            if isModuleExportName && !useAs {
                return fail("Expected 'as' after the module export name string")
            }
            if useAs {
                next([], &facade)
                if !matchSpecIdentifier(&facade) {
                    return fail("Expected a variable name for the import declaration")
                }
                localNameToken = token
                localName = token.data.ident
                next([], &facade)
            }

        case .defaultImport:
            // ImportedDefaultBinding :
            // ImportedBinding
            assert(matchSpecIdentifier(&facade))
            localNameToken = token
            localName = token.data.ident
            importedName = facade.wellKnownIdentifier(.defaultKeyword)
            next([], &facade)
        }

        if localNameToken.type == .awaitKeyword {
            return semanticFail("Cannot use 'await' as an imported binding name")
        }
        if localNameToken.type.rawValue & TokenType.keywordFlag != 0 {
            return semanticFail("Cannot use keyword as imported binding name")
        }
        let declarationResult = declareVariable(
            localName,
            .constDeclaration,
            specifierType == .namespaceImport ? .importedNamespace : .imported,
            &facade
        )
        if !declarationResult.isEmpty {
            if strictMode && declarationResult.contains(.invalidStrictMode) {
                return semanticFail(
                    message(.text("Cannot declare an imported binding named "), .identifier(localName), .text(" in strict mode"))
                )
            }
            if declarationResult.contains(.invalidDuplicateDeclaration) {
                return semanticFail(message(.text("Cannot declare an imported binding name twice: '"), .identifier(localName), .text("'")))
            }
        }

        return context.createImportSpecifier(&facade, specifierLocation, importedName, localName)
    }

    // Parser.cpp:3763
    mutating func parseImportAttributes<B: TreeBuilder>(_ context: inout B, _ facade: inout JSC.JSParseFacade) -> B.ImportAttributesList {
        var keys: [JSC.JSParseIdentifier] = []
        let attributesList = context.createImportAttributesList(&facade)
        if !consumeOrFail(.openBrace, "Expected opening '{' at the start of import attribute", &facade) {
            return .null
        }
        while !match(.closeBrace) {
            if !(matchIdentifierOrKeyword() || match(.string)) {
                return fail("Expected an attribute key")
            }
            let key = token.data.ident
            if keys.contains(where: { facade.sameIdentifier($0, key) }) {
                return fail(message(.text("A duplicate key for import attributes '"), .identifier(key), .text("'")))
            }
            keys.append(key)
            next([], &facade)
            if !consumeOrFail(.colon, "Expected ':' after attribute key", &facade) {
                return .null
            }
            if !match(.string) {
                return fail("Expected an attribute value")
            }
            let value = token.data.ident
            next([], &facade)
            context.appendImportAttribute(&facade, attributesList, key, value)
            if !consume(.comma, [], &facade) {
                break
            }
        }
        if !handleProductionOrFail2(.closeBrace, "}", "end", "import attribute", &facade) {
            return .null
        }
        return attributesList
    }
}
