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

// Parser.cpp lines 3926-4179: the export declaration.

extension Parser {
    // Parser.cpp:3926
    mutating func parseExportDeclaration<B: TreeBuilder>(_ context: inout B, _ facade: inout JSC.JSParseFacade) -> B.Statement {
        // http://www.ecma-international.org/ecma-262/6.0/#sec-exports
        let savedStatementDepth = statementDepth
        defer { statementDepth = savedStatementDepth }
        statementDepth &+= 1 // K10: one per token, below the source length
        assert(match(.exportKeyword))
        let exportLocation = tokenLocation
        next([], &facade)

        switch token.type {
        case .times:
            // export * FromClause ;
            // export * as IdentifierName FromClause ;
            // export * as ModuleExportName FromClause ;
            next([], &facade)

            var exportedName: JSC.JSParseIdentifier?
            var specifierLocation = JSC.JSTokenLocation()
            if matchContextualKeyword(.as, &facade) {
                next([], &facade)
                specifierLocation = tokenLocation
                if !(matchIdentifierOrKeyword() || match(.string)) {
                    return fail("Expected an exported name or a module export name string for the export declaration")
                }
                let name = token.data.ident
                exportedName = name
                if match(.string) && facade.identifierHasUnpairedSurrogate(name) {
                    return fail("Expected a well-formed-unicode string for the module export name")
                }
                next([], &facade)
            }

            if !matchContextualKeyword(.from, &facade) {
                return fail("Expected 'from' before exported module name")
            }
            next([], &facade)
            let moduleName = parseModuleName(&context, &facade)
            if moduleName.isNull {
                return fail("Cannot parse the 'from' clause")
            }

            // WithClause ;
            var attributesList = B.ImportAttributesList.null
            if match(.withKeyword) {
                next([], &facade)
                attributesList = parseImportAttributes(&context, &facade)
                if attributesList.isNull {
                    return fail("Unable to parse import attributes")
                }
            }

            if !autoSemiColon(&facade) {
                return fail("Expected a ';' following a targeted export declaration")
            }

            if let exportedName {
                if !exportName(exportedName, &facade) {
                    return semanticFail(message(.text("Cannot export a duplicate name '"), .identifier(exportedName), .text("'")))
                }
                let specifierList = context.createExportSpecifierList(&facade)
                let localName = facade.wellKnownIdentifier(.starNamespacePrivateName)
                let specifier = context.createExportSpecifier(&facade, specifierLocation, localName, exportedName)
                context.appendExportSpecifier(&facade, specifierList, specifier)
                return context.createExportNamedDeclaration(&facade, exportLocation, specifierList, moduleName, attributesList)
            }

            return context.createExportAllDeclaration(&facade, exportLocation, moduleName, attributesList)

        case .defaultKeyword:
            // export default HoistableDeclaration[~Yield, ~Await, +Default]
            // export default ClassDeclaration[~Yield, ~Await, +Default]
            // export default [lookahead not-in { function, async [no LineTerminator here] function, class }]
            //     AssignmentExpression[+In, ~Yield, ~Await]
            next([], &facade)

            var result = B.Statement.null
            var isFunctionOrClassDeclaration = false
            var localName: JSC.JSParseIdentifier?

            let startsWithFunction = match(.functionKeyword)
            if startsWithFunction || match(.classKeyword) {
                let savePoint = createSavePoint(&context, &facade)
                isFunctionOrClassDeclaration = true
                next([], &facade)

                // ES6 Generators
                if startsWithFunction && match(.times) {
                    next([], &facade)
                }
                if match(.identifier) {
                    localName = token.data.ident
                }
                restoreSavePoint(&context, savePoint, &facade)
            } else if matchContextualKeyword(.async, &facade) {
                // export default async function xxx() { }
                // export default async function * yyy() { }
                let savePoint = createSavePoint(&context, &facade)
                next([], &facade)
                if match(.functionKeyword) && !lexer.hasLineTerminatorBeforeToken {
                    next([], &facade)
                    // Async Generators
                    _ = consume(.times, [], &facade)
                    if match(.identifier) {
                        localName = token.data.ident
                    }
                    isFunctionOrClassDeclaration = true
                }
                restoreSavePoint(&context, savePoint, &facade)
            }

            let defaultLocalName = localName ?? facade.wellKnownIdentifier(.starDefaultPrivateName)

            if isFunctionOrClassDeclaration {
                if startsWithFunction {
                    assert(match(.functionKeyword))
                    result = parseFunctionDeclaration(&context, .declaration, .notExported, .exportDefault, nil, &facade)
                } else if match(.classKeyword) {
                    result = parseClassDeclaration(&context, .notExported, .exportDefault, &facade)
                } else {
                    assert(matchContextualKeyword(.async, &facade))
                    let functionStart = tokenStart
                    next([], &facade)
                    result = parseAsyncFunctionDeclaration(&context, functionStart, .notExported, .exportDefault, nil, &facade)
                }
            } else {
                // export default expr;
                //
                // It should be treated as the same to the following.
                //
                // const *default* = expr;
                // export { *default* as default }
                //
                // In the above example, *default* is the invisible variable to the users.
                // We use the private symbol to represent the name of this variable.
                let location = tokenLocation
                let start = tokenStartPosition
                let expression = parseAssignmentExpression(&context, &facade)
                if expression.isNull {
                    return fail("Cannot parse expression")
                }

                let starDefault = facade.wellKnownIdentifier(.starDefaultPrivateName)
                let declarationResult = declareVariable(starDefault, .constDeclaration, .notImported, &facade)
                if declarationResult.contains(.invalidDuplicateDeclaration) {
                    return semanticFail("Only one 'default' export is allowed")
                }

                let assignment = context.createAssignResolve(
                    &facade,
                    location,
                    starDefault,
                    expression,
                    start,
                    start,
                    tokenEndPosition,
                    .ConstDeclarationStatement
                )
                result = context.createExprStatement(&facade, location, assignment, start)
                if !autoSemiColon(&facade) {
                    return fail("Expected a ';' following a targeted export declaration")
                }
            }
            if result.isNull {
                return fail("Cannot parse the declaration")
            }

            let defaultKeyword = facade.wellKnownIdentifier(.defaultKeyword)
            if !exportName(defaultKeyword, &facade) {
                return semanticFail("Only one 'default' export is allowed")
            }
            facade.moduleExportBindingAs(defaultLocalName, defaultKeyword)
            return context.createExportDefaultDeclaration(&facade, exportLocation, result, defaultLocalName)

        case .openBrace:
            // export ExportClause FromClause ;
            // export ExportClause ;
            //
            // ExportClause :
            // { }
            // { ExportsList }
            // { ExportsList , }
            //
            // ExportsList :
            // ExportSpecifier
            // ExportsList , ExportSpecifier
            next([], &facade)

            let specifierList = context.createExportSpecifierList(&facade)
            var maybeExportedLocalNames: [(JSC.JSParseIdentifier, JSC.JSParseIdentifier)] = []

            var hasKeywordForLocalBindings = false
            var hasReferencedModuleExportNames = false
            while !match(.closeBrace) {
                if !(matchIdentifierOrKeyword() || match(.string)) {
                    return fail("Expected a variable name or a module export name string for the export declaration")
                }
                let specifier = parseExportSpecifier(
                    &context,
                    &maybeExportedLocalNames,
                    &hasKeywordForLocalBindings,
                    &hasReferencedModuleExportNames,
                    &facade
                )
                if specifier.isNull {
                    return fail("Cannot parse the named export")
                }
                context.appendExportSpecifier(&facade, specifierList, specifier)
                if !consume(.comma, [], &facade) {
                    break
                }
            }
            if !consumeOrFail(.closeBrace, "Expected '}' to end an export list", &facade) {
                return .null
            }

            var moduleName = B.ModuleName.null
            var attributesList = B.ImportAttributesList.null
            if matchContextualKeyword(.from, &facade) {
                next([], &facade)
                moduleName = parseModuleName(&context, &facade)
                if moduleName.isNull {
                    return fail("Cannot parse the 'from' clause")
                }

                // WithClause ;
                if match(.withKeyword) {
                    next([], &facade)
                    attributesList = parseImportAttributes(&context, &facade)
                    if attributesList.isNull {
                        return fail("Unable to parse import attributes")
                    }
                }
            } else if hasReferencedModuleExportNames {
                return semanticFail("Cannot use module export names if they reference variable names in the current module")
            }
            if !autoSemiColon(&facade) {
                return fail("Expected a ';' following a targeted export declaration")
            }

            if moduleName.isNull {
                if hasKeywordForLocalBindings {
                    return semanticFail("Cannot use keyword as exported variable name")
                }
                // Since this export declaration does not have module specifier part, it exports the local bindings.
                // While the export declaration with module specifier does not have any effect on the current module's
                // scope, the export named declaration without module specifier references the local binding names.
                // For example,
                //   export { A, B, C as D } from "mod"
                // does not have effect on the current module's scope. But,
                //   export { A, B, C as D }
                // will reference the current module's bindings.
                for (localName, exportedName) in maybeExportedLocalNames {
                    facade.moduleExportBindingAs(localName, exportedName)
                }
            }

            return context.createExportNamedDeclaration(&facade, exportLocation, specifierList, moduleName, attributesList)

        default:
            // export VariableStatement
            // export Declaration
            var result = B.Statement.null
            switch token.type {
            case .varKeyword:
                result = parseVariableDeclaration(&context, .varDeclaration, .exported, &facade)
            case .constKeyword:
                result = parseVariableDeclaration(&context, .constDeclaration, .exported, &facade)
            case .letKeyword:
                result = parseVariableDeclaration(&context, .letDeclaration, .exported, &facade)
            case .functionKeyword:
                result = parseFunctionDeclaration(&context, .declaration, .exported, .standard, nil, &facade)
            case .classKeyword:
                result = parseClassDeclaration(&context, .exported, .standard, &facade)
            case .identifier where token.data.ident.matches(.async, &facade) && !token.data.escaped:
                let functionStart = tokenStart
                next([], &facade)
                if !(match(.functionKeyword) && !lexer.hasLineTerminatorBeforeToken) {
                    return semanticFail("Expected 'function' keyword following 'async' keyword with no preceding line terminator")
                }
                result = parseAsyncFunctionDeclaration(&context, functionStart, .exported, .standard, nil, &facade)
            default:
                return fail("Expected either a declaration or a variable statement")
            }

            if result.isNull {
                return fail("Cannot parse the declaration")
            }
            return context.createExportLocalDeclaration(&facade, exportLocation, result)
        }
    }
}
