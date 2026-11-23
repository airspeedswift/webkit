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

// Parser.cpp lines 3786-3926: the import declaration and the export specifier.

extension Parser {
    // Parser.cpp:3786
    mutating func parseImportDeclaration<B: TreeBuilder>(_ context: inout B, _ facade: inout JSC.JSParseFacade) -> B.Statement {
        // http://www.ecma-international.org/ecma-262/6.0/#sec-imports
        let savedStatementDepth = statementDepth
        defer { statementDepth = savedStatementDepth }
        statementDepth &+= 1 // K10: one per token, below the source length
        assert(match(.importKeyword))
        let importLocation = tokenLocation
        next([], &facade)

        let specifierList = context.createImportSpecifierList(&facade)
        var type = JSC.ImportDeclarationNode.ImportType.Normal

        if match(.string) {
            // import ModuleSpecifier ;
            // import ModuleSpecifier WithClause ;
            let moduleName = parseModuleName(&context, &facade)
            if moduleName.isNull {
                return fail("Cannot parse the module name")
            }

            var attributesList = B.ImportAttributesList.null
            if match(.withKeyword) {
                next([], &facade)
                attributesList = parseImportAttributes(&context, &facade)
                if attributesList.isNull {
                    return fail("Unable to parse import attributes")
                }
            }

            if !autoSemiColon(&facade) {
                return fail("Expected a ';' following a targeted import declaration")
            }
            return context.createImportDeclaration(&facade, importLocation, type, specifierList, moduleName, attributesList)
        }

        var isFinishedParsingImport = false
        var hasImportDefer = false
        if modes.useImportDefer && matchContextualKeyword(.deferKeyword, &facade) {
            let deferSavePoint = createSavePoint(&context, &facade)
            next([], &facade)
            if match(.times) {
                // import defer NameSpaceImport FromClause ;
                type = .Deferred
                hasImportDefer = true
            } else {
                // import defer FromClause ;
                restoreSavePoint(&context, deferSavePoint, &facade)
            }
        }

        if matchSpecIdentifier(&facade) && !hasImportDefer {
            // ImportedDefaultBinding :
            // ImportedBinding
            let specifier = parseImportClauseItem(&context, .defaultImport, &facade)
            if specifier.isNull {
                return fail("Cannot parse the default import")
            }
            context.appendImportSpecifier(&facade, specifierList, specifier)
            if match(.comma) {
                next([], &facade)
            } else {
                isFinishedParsingImport = true
            }
        }

        if !isFinishedParsingImport {
            if match(.times) {
                // import NameSpaceImport FromClause ;
                let specifier = parseImportClauseItem(&context, .namespaceImport, &facade)
                if specifier.isNull {
                    return fail("Cannot parse the namespace import")
                }
                context.appendImportSpecifier(&facade, specifierList, specifier)
            } else {
                if !consumeOrFail(.openBrace, "Expected namespace import or import list", &facade) {
                    return .null
                }
                // NamedImports :
                // { }
                // { ImportsList }
                // { ImportsList , }
                while !match(.closeBrace) {
                    if !(matchIdentifierOrKeyword() || match(.string)) {
                        return fail("Expected an imported name or a module export name string for the import declaration")
                    }
                    let specifier = parseImportClauseItem(&context, .namedImport, &facade)
                    if specifier.isNull {
                        return fail("Cannot parse the named import")
                    }
                    context.appendImportSpecifier(&facade, specifierList, specifier)
                    if !consume(.comma, [], &facade) {
                        break
                    }
                }
                if !handleProductionOrFail2(.closeBrace, "}", "end", "import list", &facade) {
                    return .null
                }
            }
        }

        // FromClause :
        // from ModuleSpecifier

        if !matchContextualKeyword(.from, &facade) {
            return fail("Expected 'from' before imported module name")
        }
        next([], &facade)

        let moduleName = parseModuleName(&context, &facade)
        if moduleName.isNull {
            return fail("Cannot parse the module name")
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
            return fail("Expected a ';' following a targeted import declaration")
        }

        return context.createImportDeclaration(&facade, importLocation, type, specifierList, moduleName, attributesList)
    }

    // Parser.cpp:3888
    mutating func parseExportSpecifier<B: TreeBuilder>(
        _ context: inout B,
        _ maybeExportedLocalNames: inout [(JSC.JSParseIdentifier, JSC.JSParseIdentifier)],
        _ hasKeywordForLocalBindings: inout Bool,
        _ hasReferencedModuleExportNames: inout Bool,
        _ facade: inout JSC.JSParseFacade
    ) -> B.ExportSpecifier {
        // ExportSpecifier :
        // IdentifierName
        // IdentifierName as IdentifierName
        // IdentifierName as ModuleExportName
        // ModuleExportName
        // ModuleExportName as IdentifierName
        // ModuleExportName as ModuleExportName
        // http://www.ecma-international.org/ecma-262/6.0/#sec-exports
        assert(matchIdentifierOrKeyword() || match(.string))
        let specifierLocation = tokenLocation
        let localName = token.data.ident
        var exportedName = localName
        if match(.string) {
            hasReferencedModuleExportNames = true
            if facade.identifierHasUnpairedSurrogate(exportedName) {
                return fail("Expected a well-formed-unicode string for the module export name")
            }
        } else if token.type.rawValue & TokenType.keywordFlag != 0 {
            hasKeywordForLocalBindings = true
        }
        next([], &facade)

        if matchContextualKeyword(.as, &facade) {
            next([], &facade)
            if !(matchIdentifierOrKeyword() || match(.string)) {
                return fail("Expected an exported name or a module export name string for the export declaration")
            }
            exportedName = token.data.ident
            if match(.string) && facade.identifierHasUnpairedSurrogate(exportedName) {
                return fail("Expected a well-formed-unicode string for the module export name")
            }
            next([], &facade)
        }

        if !exportName(exportedName, &facade) {
            return semanticFail(message(.text("Cannot export a duplicate name '"), .identifier(exportedName), .text("'")))
        }
        maybeExportedLocalNames.append((localName, exportedName))
        return context.createExportSpecifier(&facade, specifierLocation, localName, exportedName)
    }
}
