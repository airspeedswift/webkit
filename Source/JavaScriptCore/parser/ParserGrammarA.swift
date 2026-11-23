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

// Parser.cpp lines 1-1480: the entry, the source elements, the statement list item, variable declarations and the
// destructuring patterns; with the unexpected-token message (Parser.cpp:5910) and the identifier predicates of
// Parser.h:1778-2020 that the grammar needs.

/// A message of several parts.
///
/// Out of line and of fixed arity, so that the parts' array is allocated here: a variadic array is allocated by the
/// caller, and the optimizer puts one that does not escape in the grammar function's frame, a stack object per failure
/// site in every recursive production.
@inline(never)
func message(_ a: ErrorMessagePart, _ b: ErrorMessagePart) -> ErrorMessage {
    ErrorMessage([a, b])
}

@inline(never)
func message(_ a: ErrorMessagePart, _ b: ErrorMessagePart, _ c: ErrorMessagePart) -> ErrorMessage {
    ErrorMessage([a, b, c])
}

@inline(never)
func message(
    _ a: ErrorMessagePart,
    _ b: ErrorMessagePart,
    _ c: ErrorMessagePart,
    _ d: ErrorMessagePart
) -> ErrorMessage {
    ErrorMessage([a, b, c, d])
}

@inline(never)
func message(
    _ a: ErrorMessagePart,
    _ b: ErrorMessagePart,
    _ c: ErrorMessagePart,
    _ d: ErrorMessagePart,
    _ e: ErrorMessagePart
) -> ErrorMessage {
    ErrorMessage([a, b, c, d, e])
}

extension ErrorMessage {
    /// Out of line, as `message`.
    @inline(never)
    static func text(_ string: Swift.String) -> ErrorMessage { ErrorMessage([.text(string)]) }
}

extension Parser {
    // MARK: Messages and predicates

    /// Parser::printUnexpectedTokenText: what logError(true) prints before the message.
    mutating func unexpectedTokenMessage() -> ErrorMessage {
        let text = ErrorMessagePart.source(start: Int(token.startPosition.offset), end: Int(token.endPosition.offset))
        switch token.type {
        case .eof:
            return "Unexpected end of script"
        case .unterminatedIdentifierEscapeError, .unterminatedIdentifierUnicodeEscapeError:
            return message(.text("Incomplete unicode escape in identifier: '"), text, .text("'"))
        case .unterminatedMultilineCommentError:
            return "Unterminated multiline comment"
        case .unterminatedNumericLiteralError:
            return message(.text("Unterminated numeric literal '"), text, .text("'"))
        case .unterminatedStringLiteralError:
            return message(.text("Unterminated string literal '"), text, .text("'"))
        case .invalidIdentifierEscapeError:
            return message(.text("Invalid escape in identifier: '"), text, .text("'"))
        case .escapedKeyword:
            return message(.text("Unexpected escaped characters in keyword token: '"), text, .text("'"))
        case .invalidIdentifierUnicodeEscapeError:
            return message(.text("Invalid unicode escape in identifier: '"), text, .text("'"))
        case .invalidNumericLiteralError:
            return message(.text("Invalid numeric literal: '"), text, .text("'"))
        case .unterminatedOctalNumberError:
            return message(.text("Invalid use of octal: '"), text, .text("'"))
        case .invalidStringLiteralError:
            return message(.text("Invalid string literal: '"), text, .text("'"))
        case .invalidUnicodeEncodingError:
            return message(.text("Invalid unicode encoding: '"), text, .text("'"))
        case .invalidIdentifierUnicodeError:
            return message(.text("Invalid unicode code point in identifier: '"), text, .text("'"))
        case .error:
            return message(.text("Unrecognized token '"), text, .text("'"))
        case .string:
            return message(.text("Unexpected string literal "), text)
        case .integer, .double:
            return message(.text("Unexpected number '"), text, .text("'"))
        case .reservedIfStrict:
            return message(.text("Unexpected use of reserved word '"), text, .text("' in strict mode"))
        case .reserved:
            return message(.text("Unexpected use of reserved word '"), text, .text("'"))
        case .invalidPrivateNameError:
            return message(.text("Invalid private name '"), text, .text("'"))
        case .privateName:
            return message(.text("Unexpected private name "), text)
        case .awaitKeyword, .identifier:
            return message(.text("Unexpected identifier '"), text, .text("'"))
        default:
            break
        }

        if token.type.rawValue & TokenType.keywordFlag != 0 {
            return message(.text("Unexpected keyword '"), text, .text("'"))
        }
        return message(.text("Unexpected token '"), text, .text("'"))
    }

    /// Parser.cpp's isContextualKeyword.
    func isContextualKeyword(_ token: Token) -> Bool {
        token.type.rawValue >= TokenType.firstContextualKeyword.rawValue && token.type.rawValue <= TokenType.lastContextualKeyword.rawValue
    }

    mutating func isAllowedIdentifierAwait(_ token: Token, _ facade: inout JSC.JSParseFacade) -> Bool {
        isPossiblyEscapedAwait(token, &facade) && canUseIdentifierAwait
    }

    /// matchSpecIdentifier(canUseYield, isAwait): where some of the information is already known.
    mutating func matchSpecIdentifier(_ canUseYield: Bool, _ isAwait: Bool, _ facade: inout JSC.JSParseFacade) -> Bool {
        isAwait || match(.identifier) || isAllowedIdentifierLet(token, &facade) || (canUseYield && isPossiblyEscapedYield(token, &facade))
    }

    mutating func matchIdentifierOrPossiblyEscapedContextualKeyword(_ facade: inout JSC.JSParseFacade) -> Bool {
        match(.identifier) || isPossiblyEscapedLet(token, &facade) || isPossiblyEscapedYield(token, &facade)
            || isPossiblyEscapedAwait(token, &facade)
    }

    mutating func matchAllowedEscapedContextualKeyword(_ facade: inout JSC.JSParseFacade) -> Bool {
        assert(token.type == .escapedKeyword)
        let ident = token.data.ident
        return (ident.matches(.letKeyword, &facade) && !strictMode) || (ident.matches(.awaitKeyword, &facade) && canUseIdentifierAwait)
            || (ident.matches(.yieldKeyword, &facade) && canUseIdentifierYield)
    }

    func isArgumentsIdentifier(_ facade: inout JSC.JSParseFacade) -> Bool {
        token.data.ident.matches(.arguments, &facade)
    }

    /// semanticFailureDueToKeywordCheckingToken: logs the failure and returns true when `token` cannot be used as a
    /// `kind`.
    mutating func failDueToKeyword(_ token: Token, _ kind: Swift.String, _ facade: inout JSC.JSParseFacade) -> Bool {
        let text = ErrorMessagePart.source(start: Int(token.startPosition.offset), end: Int(token.endPosition.offset))
        if strictMode && token.type == .reservedIfStrict {
            logSemanticError(message(.text("Cannot use the reserved word '"), text, .text("' as a \(kind) in strict mode")))
            return true
        }
        if token.type == .reserved || token.type == .reservedIfStrict {
            logSemanticError(message(.text("Cannot use the reserved word '"), text, .text("' as a \(kind)")))
            return true
        }
        if token.type.rawValue & TokenType.keywordFlag != 0 {
            if !isContextualKeyword(token) {
                logSemanticError(message(.text("Cannot use the keyword '"), text, .text("' as a \(kind)")))
                return true
            }
            if token.type == .letKeyword && strictMode {
                logSemanticError(.text("Cannot use 'let' as a \(kind) \(disallowedIdentifierLetReason())"))
                return true
            }
            if token.type == .awaitKeyword && !canUseIdentifierAwait {
                logSemanticError(.text("Cannot use 'await' as a \(kind) \(disallowedIdentifierAwaitReason())"))
                return true
            }
            if token.type == .yieldKeyword && !canUseIdentifierYield {
                logSemanticError(.text("Cannot use 'yield' as a \(kind) \(disallowedIdentifierYieldReason())"))
                return true
            }
        }
        return false
    }

    /// consumeOrFail and handleProductionOrFail: consumes `type`, or logs the message with the token and returns false.
    mutating func consumeOrFail(_ type: TokenType, _ message: ErrorMessage, _ facade: inout JSC.JSParseFacade) -> Bool {
        if consume(type, [], &facade) {
            return true
        }
        logTokenError(message)
        return false
    }

    /// handleProductionOrFail: "Expected '(' to start a while loop condition".
    mutating func handleProductionOrFail(
        _ type: TokenType,
        _ tokenString: Swift.String,
        _ operation: Swift.String,
        _ production: Swift.String,
        _ facade: inout JSC.JSParseFacade
    ) -> Bool {
        if consume(type, [], &facade) {
            return true
        }
        logProductionError(tokenString, operation, production)
        return false
    }

    // Out of line, so a production that is there builds no message (the interpolation allocates).
    @inline(never)
    private mutating func logProductionError(_ tokenString: Swift.String, _ operation: Swift.String, _ production: Swift.String) {
        logTokenError(ErrorMessage.text("Expected '\(tokenString)' to \(operation) a \(production)"))
    }

    /// handleProductionOrFail2: "Expected '(' to start an 'if' condition".
    mutating func handleProductionOrFail2(
        _ type: TokenType,
        _ tokenString: Swift.String,
        _ operation: Swift.String,
        _ production: Swift.String,
        _ facade: inout JSC.JSParseFacade
    ) -> Bool {
        if consume(type, [], &facade) {
            return true
        }
        logProductionError2(tokenString, operation, production)
        return false
    }

    // Out of line, so a production that is there builds no message (the interpolation allocates).
    @inline(never)
    private mutating func logProductionError2(_ tokenString: Swift.String, _ operation: Swift.String, _ production: Swift.String) {
        logTokenError(ErrorMessage.text("Expected '\(tokenString)' to \(operation) an \(production)"))
    }

    var currentImplementationVisibility: JSC.ImplementationVisibility { scopes[topScope].implementationVisibility }
    var currentLexicallyScopedFeatures: JSC.LexicallyScopedFeatures { scopes[topScope].lexicallyScopedFeatures }

    func destructuringKindFromDeclarationType(_ type: DeclarationType) -> DestructuringKind {
        switch type {
        case .varDeclaration:
            return .destructureToVariables
        case .letDeclaration:
            return .destructureToLet
        case .constDeclaration:
            return .destructureToConst
        case .usingDeclaration, .awaitUsingDeclaration:
            preconditionFailure("not reached")
        }
    }

    func declarationTypeToVariableKind(_ type: DeclarationType) -> Swift.String {
        switch type {
        case .varDeclaration:
            return "variable name"
        case .letDeclaration, .constDeclaration:
            return "lexical variable name"
        case .usingDeclaration, .awaitUsingDeclaration:
            return "using variable name"
        }
    }

    func assignmentContextFromDeclarationType(_ type: DeclarationType) -> JSC.AssignmentContext {
        switch type {
        case .constDeclaration:
            return .ConstDeclarationStatement
        case .usingDeclaration:
            return .UsingDeclarationStatement
        case .awaitUsingDeclaration:
            return .AwaitUsingDeclarationStatement
        default:
            return .DeclarationStatement
        }
    }

    func destructuringKindToVariableKindName(_ kind: DestructuringKind) -> Swift.String {
        switch kind {
        case .destructureToLet, .destructureToConst:
            return "lexical variable name"
        case .destructureToVariables:
            return "variable name"
        case .destructureToParameters:
            return "parameter name"
        case .destructureToCatchParameters:
            return "catch parameter name"
        case .destructureToExpressions:
            return "expression name"
        }
    }

    // MARK: Entry

    // Parser.cpp:215 with the builder the caller made (ASTBuilderAdapter, whose nodes are the facade's). The
    // caller has pushed the root scope, set its modes (the constructor's work) and lexed the first token, and has set
    // the lexer to reparse a function when the root is one; it makes the rest of the result (the token, the end
    // offset, the directives) as Parser::parse does.
    mutating func parseInner<B: TreeBuilder>(
        _ context: inout B,
        _ calleeName: JSC.JSParseIdentifier,
        _ parsingContext: ParsingContext,
        _ functionConstructorParametersEndPosition: Int? = nil,
        _ facade: inout JSC.JSParseFacade
    ) -> JSC.JSParseResult where B.Node == JSC.JSParseNode {
        let parseMode = self.parseMode
        let root = topScope
        scopes[root].setIsLexicalScope()

        let hasPrivateNames = scopes[root].isEvalContext && modes.hasParentScopePrivateNames
        if hasPrivateNames {
            scopes[root].setIsPrivateNameScope()
            facade.copyParentScopePrivateNames(scopes[root].storage)
        }

        let savedFunctionParsePhase = parserState.functionParsePhase
        parserState.functionParsePhase = .body
        defer { parserState.functionParsePhase = savedFunctionParsePhase }

        var parameters = B.Node.null
        var isArrowFunctionBodyExpression = parseMode == .AsyncArrowFunctionBodyMode && !match(.openBrace)
        if lexer.isReparsingFunction {
            var functionInfo = FunctionInfo<B>()
            if JSC.isGeneratorOrAsyncFunctionBodyParseMode(parseMode) {
                parameters = createGeneratorParameters(&context, &functionInfo.parameterCount, &facade)
            } else if parseMode == .ClassFieldInitializerMode {
                parameters = context.createFormalParameterList(&facade)
            } else {
                parameters = parseFunctionParameters(&context, &functionInfo, &facade)
            }

            if (parseMode == .ArrowFunctionMode || parseMode == .AsyncArrowFunctionMode) && !hasError {
                // FIXME:
                // Logically, this should be an assert, since we already successfully parsed the arrow
                // function when syntax checking. So logically, we should see the arrow token here.
                // But we're seeing crashes in the wild when making this an assert. Instead, we'll just
                // handle it as an error in release builds, and an assert on debug builds, with the hopes
                // of fixing it in the future.
                // https://bugs.webkit.org/show_bug.cgi?id=221633
                if !match(.arrowFunction) {
                    assertionFailure()
                    return failedParseInner("Parser error")
                }
                next([], &facade)
                isArrowFunctionBodyExpression = !match(.openBrace)
            }
        }

        if calleeName.index != 0 && functionMode == .FunctionExpression {
            _ = scopes[root].declareCallee(calleeName, &facade)
        }

        if lexer.isReparsingFunction {
            statementDepth &-= 1 // K10: one per token, below the source length
        }

        var sourceElements = B.Node.null
        // The only way we can error this early is if we reparse a function and we run out of stack space.
        if !hasError {
            if JSC.isAsyncFunctionWrapperParseMode(parseMode) {
                sourceElements = parseAsyncFunctionSourceElements(
                    &context,
                    calleeName,
                    isArrowFunctionBodyExpression,
                    .checkForStrictMode,
                    &facade
                )
            } else if isArrowFunctionBodyExpression {
                sourceElements = parseArrowFunctionSingleExpressionBodySourceElements(&context, &facade)
            } else if JSC.isModuleParseMode(parseMode) {
                sourceElements = parseModuleSourceElements(&context, &facade)
            } else if JSC.isGeneratorWrapperParseMode(parseMode) {
                sourceElements = parseGeneratorFunctionSourceElements(&context, calleeName, .checkForStrictMode, &facade)
            } else if JSC.isAsyncGeneratorWrapperParseMode(parseMode) {
                sourceElements = parseAsyncGeneratorFunctionSourceElements(
                    &context,
                    calleeName,
                    isArrowFunctionBodyExpression,
                    .checkForStrictMode,
                    &facade
                )
            } else if parsingContext == .functionConstructor {
                sourceElements = parseSingleFunction(&context, functionConstructorParametersEndPosition, &facade)
            } else if parseMode == .ClassFieldInitializerMode {
                sourceElements = parseClassFieldInitializerSourceElements(&context, &facade)
            } else {
                sourceElements = parseSourceElements(&context, .checkForStrictMode, &facade)
            }
        }

        let validEnding = consume(.eof, [], &facade)
        if sourceElements.isNull || !validEnding {
            return failedParseInner(nil)
        }

        if !lexer.isReparsingFunction && seenPrivateNameUse {
            let undeclared = facade.undeclaredPrivateName(scopes[root].storage)
            if undeclared.index != 0 {
                return failedParseInner(
                    message(.text("Cannot reference undeclared private names: \""), .identifier(undeclared), .text("\""))
                )
            }
        }

        var usedPrivateNameCount: UInt32 = 0
        if seenPrivateNameUse {
            usedPrivateNameCount = UInt32(facade.usedPrivateNameCount(scopes[root].storage))
        }

        // It's essential to finalize the hoisting before computing captured variables.
        scopes[root].finalizeSloppyModeFunctionHoisting(&facade)
        facade.markCapturedVariablesAsCaptured(scopes[root].storage, scopes[root].needsFullActivation || scopes[root].usesEval)
        scopes[root].finalizeLexicalEnvironment(&facade)

        if JSC.isGeneratorWrapperParseMode(parseMode) || JSC.isAsyncFunctionOrAsyncGeneratorWrapperParseMode(parseMode) {
            if scopes[root].usedVariablesContains(facade.wellKnownIdentifier(.arguments), &facade) {
                context.propagateArgumentsUse(&facade)
            }
        }

        var features = JSC.CodeFeatures(truncatingIfNeeded: context.features(&facade))
        if scopes[root].shadowsArguments {
            features |= JSC.ShadowsArgumentsFeature
        }
        if seenTaggedTemplateInNonReparsingFunctionMode {
            features |= JSC.NoEvalCacheFeature
        }
        if scopes[root].hasNonSimpleParameterList {
            features |= JSC.NonSimpleParameterListFeature
        }
        if scopes[root].usesImportMeta {
            features |= JSC.ImportMetaFeature
        }
        if seenArgumentsDotLength && scopes[root].hasDeclaredGlobalArguments(&facade) {
            features |= JSC.ArgumentsFeature
        }
        if scopes[root].asyncFunctionBodyDoesNotUseAwait {
            features |= JSC.AsyncFunctionWithoutAwaitFeature
        }
        if scopes[root].usesAwait {
            features |= JSC.AwaitFeature
        }

        var result = JSC.JSParseResult()
        result.succeeded = true
        result.sourceElements = sourceElements
        result.parameters = parameters
        result.rootScope = scopes[root].storage
        result.features = features
        result.innerArrowFunctionFeatures = scopes[root].innerArrowFunctionFeatures
        result.lexicallyScopedFeatures = scopes[root].lexicallyScopedFeatures
        result.usedPrivateNameCount = usedPrivateNameCount
        return result
    }

    // makeUnexpected(hasError() ? m_errorMessage : "Parser error"_s).
    private mutating func failedParseInner(_ defaultMessage: ErrorMessage?) -> JSC.JSParseResult {
        if !hasError {
            setErrorMessage(defaultMessage ?? "Parser error")
        }
        var result = JSC.JSParseResult()
        result.succeeded = false
        result.hasStackOverflow = hasStackOverflow
        return result
    }

    // MARK: Source elements

    /// Parser.cpp:367.
    mutating func isArrowFunctionParameters<B: TreeBuilder>(_ context: inout B, _ facade: inout JSC.JSParseFacade) -> Bool {
        if match(.openParen) {
            let saveArrowFunctionPoint = createSavePoint(&context, &facade)
            next([], &facade)
            var isArrowFunction = false
            if consume(.closeParen, [], &facade) {
                isArrowFunction = match(.arrowFunction)
            } else {
                var syntaxChecker = B.makeChecker()
                // We make fake scope, otherwise parseFormalParameters will add variable to current scope that lead to errors
                let fakeScope = pushScope(&facade)
                var popped = false
                defer {
                    if !popped {
                        _ = popScope(fakeScope, shouldTrackClosedVariables: false, takeContainers: false, &facade)
                    }
                }

                withScope(fakeScope) { $0.setSourceParseMode(.ArrowFunctionMode) }
                resetImplementationVisibilityIfNeeded()

                var parametersCount: UInt32 = 0
                let list = syntaxChecker.createFormalParameterList(&facade)
                isArrowFunction =
                    parseFormalParameters(&syntaxChecker, list, true, false, &parametersCount, &facade)
                    && consume(.closeParen, [], &facade) && match(.arrowFunction)
                if hasError {
                    return false
                }
                popped = true
                _ = popScope(fakeScope, shouldTrackClosedVariables: B.Checker.needsFreeVariableInfo, takeContainers: false, &facade)
            }
            restoreSavePoint(&context, saveArrowFunctionPoint, &facade)
            return isArrowFunction
        }

        if matchSpecIdentifier(&facade) {
            if isDisallowedIdentifierAwait(token, &facade) {
                logSemanticError(.text("Cannot use 'await' as a parameter name \(disallowedIdentifierAwaitReason())"))
                return false
            }
            let saveArrowFunctionPoint = createSavePoint(&context, &facade)
            next([], &facade)
            let isArrowFunction = match(.arrowFunction)
            restoreSavePoint(&context, saveArrowFunctionPoint, &facade)
            return isArrowFunction
        }

        return false
    }

    /// Parser.cpp:413.
    mutating func parseSourceElements<B: TreeBuilder>(
        _ context: inout B,
        _ mode: SourceElementsMode,
        _ facade: inout JSC.JSParseFacade
    ) -> B.SourceElements {
        let lengthOfUseStrictLiteral: UInt32 = 12 // "use strict".length
        var sourceElements = context.createSourceElements(&facade)
        var directive = JSC.JSParseIdentifier()
        var directiveLiteralLength: UInt32 = 0
        var savePoint: SavePoint?
        var shouldCheckForUseStrict = mode == .checkForStrictMode
        if shouldCheckForUseStrict {
            savePoint = createSavePoint(&context, &facade)
        }

        while true {
            let statement = parseStatementListItem(&context, &directive, &directiveLiteralLength, &facade)
            if statement.isNull {
                break
            }
            if shouldCheckForUseStrict {
                if directive.index != 0 {
                    // "use strict" must be the exact literal without escape sequences or line continuation.
                    if directiveLiteralLength == lengthOfUseStrictLiteral && directive.matches(.useStrictIdentifier, &facade) {
                        setStrictMode()
                        shouldCheckForUseStrict = false // We saw "use strict", there is no need to keep checking for it.
                        if !isValidStrictMode {
                            let lastFunctionName = parserState.lastFunctionName
                            if lastFunctionName.index != 0 {
                                if lastFunctionName.matches(.arguments, &facade) {
                                    return semanticFail("Cannot name a function 'arguments' in strict mode")
                                }
                                if lastFunctionName.matches(.eval, &facade) {
                                    return semanticFail("Cannot name a function 'eval' in strict mode")
                                }
                            }
                            if hasDeclaredVariable(facade.wellKnownIdentifier(.arguments), &facade) {
                                return semanticFail("Cannot declare a variable named 'arguments' in strict mode")
                            }
                            if hasDeclaredVariable(facade.wellKnownIdentifier(.eval), &facade) {
                                return semanticFail("Cannot declare a variable named 'eval' in strict mode")
                            }
                            if scopes[topScope].hasNonSimpleParameterList {
                                return semanticFail("'use strict' directive not allowed inside a function with a non-simple parameter list")
                            }
                            if !isValidStrictMode {
                                return semanticFail("Invalid parameters or function name in strict mode")
                            }
                        }
                        // Since strict mode is changed, restoring lexer state by calling next() may cause errors.
                        // swift-format-ignore: NeverForceUnwrap
                        restoreSavePoint(&context, savePoint!, &facade)
                        if hasError {
                            return .null
                        }
                        // Drop any directives parsed so far because they will be parsed again.
                        sourceElements = context.createSourceElements(&facade)
                        continue
                    }

                    // We saw a directive, but it wasn't "use strict". We reset our state to
                    // see if the next statement we parse is also a directive.
                    directive = JSC.JSParseIdentifier()
                } else {
                    // We saw a statement that wasn't in the form of a directive. The spec says that "use strict"
                    // is only allowed as the first statement, or after a sequence of directives before it, but
                    // not after non-directive statements.
                    shouldCheckForUseStrict = false
                }
            }
            context.appendStatement(&facade, sourceElements, statement)
        }

        if hasError {
            return .null
        }
        return sourceElements
    }

    /// Parser.cpp:467.
    mutating func parseModuleSourceElements<B: TreeBuilder>(_ context: inout B, _ facade: inout JSC.JSParseFacade) -> B.SourceElements {
        let sourceElements = context.createSourceElements(&facade)
        var syntaxChecker = B.makeChecker()

        loop: while true {
            var statement = B.Statement.null
            switch token.type {
            case .exportKeyword:
                statement = parseExportDeclaration(&context, &facade)
                if !statement.isNull {
                    recordPauseLocation(context.breakpointLocation(&facade, statement), &facade)
                }

            case .importKeyword:
                let savePoint = createSavePoint(&context, &facade)
                next([], &facade)
                let isImportDeclaration = !match(.openParen) && !match(.dot)
                restoreSavePoint(&context, savePoint, &facade)
                if isImportDeclaration {
                    statement = parseImportDeclaration(&context, &facade)
                    if !statement.isNull {
                        recordPauseLocation(context.breakpointLocation(&facade, statement), &facade)
                    }
                    break
                }

                // This is `import("...")` call or `import.meta` meta property case.
                fallthrough

            default:
                var directive = JSC.JSParseIdentifier()
                var directiveLiteralLength: UInt32 = 0
                if parseMode == .ModuleAnalyzeMode {
                    if parseStatementListItem(&syntaxChecker, &directive, &directiveLiteralLength, &facade).isNull {
                        break loop
                    }
                    continue loop
                }
                statement = parseStatementListItem(&context, &directive, &directiveLiteralLength, &facade)
            }

            if statement.isNull {
                break loop
            }
            context.appendStatement(&facade, sourceElements, statement)
        }

        if hasError {
            return .null
        }

        let unresolvedBinding = facade.markExportedBindingsAsExported(scopes[topScope].storage)
        if unresolvedBinding.index != 0 {
            return semanticFail(
                message(
                    .text("Exported binding '"),
                    .identifier(unresolvedBinding),
                    .text("' needs to refer to a top-level declared variable")
                )
            )
        }

        return sourceElements
    }

    /// Parser.cpp:537.
    mutating func parseGeneratorFunctionSourceElements<B: TreeBuilder>(
        _ context: inout B,
        _ name: JSC.JSParseIdentifier,
        _ mode: SourceElementsMode,
        _ facade: inout JSC.JSParseFacade
    ) -> B.SourceElements {
        let sourceElements = context.createSourceElements(&facade)

        let functionStart = tokenStart
        let startLocation = tokenLocation
        let start = tokenStartPosition
        let functionNameStart = token.startPosition.offset
        let parametersStart = functionNameStart

        var info = FunctionInfo<B>()
        info.name = facade.wellKnownIdentifier(.nullIdentifier)
        _ = createGeneratorParameters(&context, &info.parameterCount, &facade)
        info.startOffset = UInt32(bitPattern: parametersStart)

        do {
            let generatorBodyScope = pushScope(&facade)
            var popped = false
            defer {
                if !popped {
                    _ = popScope(generatorBodyScope, shouldTrackClosedVariables: false, takeContainers: false, &facade)
                }
            }

            withScope(generatorBodyScope) { $0.setSourceParseMode(.GeneratorBodyMode) }
            resetImplementationVisibilityIfNeeded()

            let superBinding = self.superBinding
            withScope(generatorBodyScope) {
                $0.constructorKind = .None
                $0.expectedSuperBinding = superBinding
            }

            var generatorFunctionContext = B.makeChecker()
            if parseSourceElements(&generatorFunctionContext, mode, &facade).isNull {
                return fail("Cannot parse the body of a generator")
            }
            popped = true
            _ = popScope(generatorBodyScope, shouldTrackClosedVariables: B.needsFreeVariableInfo, takeContainers: false, &facade)
        }
        info.body = context.createFunctionMetadata(
            &facade,
            startLocation,
            tokenLocation,
            functionStart,
            functionNameStart,
            parametersStart,
            currentImplementationVisibility,
            currentLexicallyScopedFeatures,
            .None,
            superBinding,
            info.parameterCount,
            .GeneratorBodyMode,
            false
        )

        // The body is parsed as its own source, so the current token is EOF; the closing brace is the
        // previous token.
        info.endOffset = lastTokenLocation.startOffset

        let functionExpr = context.createGeneratorFunctionBody(&facade, startLocation, info, name)
        let statement = context.createExprStatement(&facade, startLocation, functionExpr, start)
        context.appendStatement(&facade, sourceElements, statement)

        return sourceElements
    }

    /// getAsyncFunctionBodyParseMode.
    private static func asyncFunctionBodyParseMode(_ parseMode: JSC.SourceParseMode) -> JSC.SourceParseMode {
        if JSC.isAsyncGeneratorWrapperParseMode(parseMode) {
            return .AsyncGeneratorBodyMode
        }
        if parseMode == .AsyncArrowFunctionMode {
            return .AsyncArrowFunctionBodyMode
        }
        return .AsyncFunctionBodyMode
    }

    /// Parser.cpp:579.
    mutating func parseAsyncFunctionSourceElements<B: TreeBuilder>(
        _ context: inout B,
        _ calleeName: JSC.JSParseIdentifier,
        _ isArrowFunctionBodyExpression: Bool,
        _ mode: SourceElementsMode,
        _ facade: inout JSC.JSParseFacade
    ) -> B.SourceElements {
        assert(JSC.isAsyncFunctionOrAsyncGeneratorWrapperParseMode(parseMode))

        let functionStart = tokenStart
        let startLocation = tokenLocation
        let start = tokenStartPosition
        let functionNameStart = token.startPosition.offset
        let parametersStart = functionNameStart

        let bodyParseMode = Self.asyncFunctionBodyParseMode(parseMode)
        let savedParseMode = parseMode
        parseMode = bodyParseMode
        defer { parseMode = savedParseMode }

        var bodyUsesAwait = false
        let bodySavePoint = createSavePoint(&context, &facade)
        do {
            let asyncFunctionBodyScope = pushScope(&facade)
            var popped = false
            defer {
                if !popped {
                    _ = popScope(asyncFunctionBodyScope, shouldTrackClosedVariables: false, takeContainers: false, &facade)
                }
            }

            let currentParseMode = parseMode
            withScope(asyncFunctionBodyScope) { $0.setSourceParseMode(currentParseMode) }
            resetImplementationVisibilityIfNeeded()

            var syntaxChecker = B.makeChecker()
            if isArrowFunctionBodyExpression {
                if hasDebuggerParseData {
                    if parseArrowFunctionSingleExpressionBodySourceElements(&context, &facade).isNull {
                        return fail("Cannot parse the body of async arrow function")
                    }
                } else if parseArrowFunctionSingleExpressionBodySourceElements(&syntaxChecker, &facade).isNull {
                    return fail("Cannot parse the body of async arrow function")
                }
            } else {
                if hasDebuggerParseData {
                    if parseSourceElements(&context, mode, &facade).isNull {
                        return fail("Cannot parse the body of async function")
                    }
                } else if parseSourceElements(&syntaxChecker, mode, &facade).isNull {
                    return fail("Cannot parse the body of async function")
                }
            }
            bodyUsesAwait = scopes[scopeIndex(asyncFunctionBodyScope)].usesAwait

            // When body doesn't use await, we'll inline it directly in the wrapper.
            // In this case, there's no body function, so we don't need to track closed variables
            // (which would unnecessarily mark parameters as captured).
            popped = true
            _ = popScope(
                asyncFunctionBodyScope,
                shouldTrackClosedVariables: bodyUsesAwait ? B.needsFreeVariableInfo : false,
                takeContainers: false,
                &facade
            )
        }

        // If the body doesn't use await, we can inline it directly into the wrapper.
        // without creating a separate body function or generator infrastructure.
        // For example,
        //
        //     async function test(a, b) {
        //         return 42;
        //     }
        //
        if !bodyUsesAwait {
            // Re-parse with ASTBuilder to get the actual body AST.
            // Parse directly in the wrapper's scope (not a separate body scope) so that
            // lexical variables (let, const) are registered in the wrapper's scope.
            restoreSavePoint(&context, bodySavePoint, &facade)
            withScope(currentFunctionScope()) { $0.setAsyncFunctionBodyDoesNotUseAwait() }
            if isArrowFunctionBodyExpression {
                return parseArrowFunctionSingleExpressionBodySourceElements(&context, &facade)
            }
            return parseSourceElements(&context, mode, &facade)
        }

        // Full async function path (has await) - create body function with generator parameters.
        let sourceElements = context.createSourceElements(&facade)

        var info = FunctionInfo<B>()
        info.name = facade.wellKnownIdentifier(.nullIdentifier)
        _ = createGeneratorParameters(&context, &info.parameterCount, &facade)
        info.startOffset = UInt32(bitPattern: parametersStart)

        var implementationVisibility = currentImplementationVisibility
        if implementationVisibility == .Private {
            implementationVisibility = .Public
        }

        info.body = context.createFunctionMetadata(
            &facade,
            startLocation,
            tokenLocation,
            functionStart,
            functionNameStart,
            parametersStart,
            implementationVisibility,
            currentLexicallyScopedFeatures,
            .None,
            superBinding,
            info.parameterCount,
            parseMode,
            isArrowFunctionBodyExpression
        )

        // The body is parsed as its own source, so the current token is EOF; the closing brace is the
        // previous token.
        info.endOffset = isArrowFunctionBodyExpression ? tokenLocation.endOffset : lastTokenLocation.startOffset

        let functionExpr = context.createAsyncFunctionBody(&facade, startLocation, info, bodyParseMode, calleeName)
        let statement = context.createExprStatement(&facade, startLocation, functionExpr, start)
        context.appendStatement(&facade, sourceElements, statement)

        return sourceElements
    }

    /// Parser.cpp:665.
    mutating func parseAsyncGeneratorFunctionSourceElements<B: TreeBuilder>(
        _ context: inout B,
        _ calleeName: JSC.JSParseIdentifier,
        _ isArrowFunctionBodyExpression: Bool,
        _ mode: SourceElementsMode,
        _ facade: inout JSC.JSParseFacade
    ) -> B.SourceElements {
        assert(JSC.isAsyncGeneratorWrapperParseMode(parseMode))
        let sourceElements = context.createSourceElements(&facade)

        let functionStart = tokenStart
        let startLocation = tokenLocation
        let start = tokenStartPosition
        let functionNameStart = token.startPosition.offset
        let parametersStart = functionNameStart

        var info = FunctionInfo<B>()
        info.name = facade.wellKnownIdentifier(.nullIdentifier)
        _ = createGeneratorParameters(&context, &info.parameterCount, &facade)
        info.startOffset = UInt32(bitPattern: parametersStart)

        let bodyParseMode = JSC.SourceParseMode.AsyncGeneratorBodyMode
        let savedParseMode = parseMode
        parseMode = bodyParseMode
        defer { parseMode = savedParseMode }
        do {
            let asyncFunctionBodyScope = pushScope(&facade)
            var popped = false
            defer {
                if !popped {
                    _ = popScope(asyncFunctionBodyScope, shouldTrackClosedVariables: false, takeContainers: false, &facade)
                }
            }

            withScope(asyncFunctionBodyScope) { $0.setSourceParseMode(bodyParseMode) }
            resetImplementationVisibilityIfNeeded()

            var syntaxChecker = B.makeChecker()
            if isArrowFunctionBodyExpression {
                if hasDebuggerParseData {
                    if parseArrowFunctionSingleExpressionBodySourceElements(&context, &facade).isNull {
                        return fail("Cannot parse the body of async arrow function")
                    }
                } else if parseArrowFunctionSingleExpressionBodySourceElements(&syntaxChecker, &facade).isNull {
                    return fail("Cannot parse the body of async arrow function")
                }
            } else {
                if hasDebuggerParseData {
                    if parseSourceElements(&context, mode, &facade).isNull {
                        return fail("Cannot parse the body of async function")
                    }
                } else if parseSourceElements(&syntaxChecker, mode, &facade).isNull {
                    return fail("Cannot parse the body of async function")
                }
            }
            popped = true
            _ = popScope(asyncFunctionBodyScope, shouldTrackClosedVariables: B.needsFreeVariableInfo, takeContainers: false, &facade)
        }
        info.body = context.createFunctionMetadata(
            &facade,
            startLocation,
            tokenLocation,
            functionStart,
            functionNameStart,
            parametersStart,
            currentImplementationVisibility,
            currentLexicallyScopedFeatures,
            .None,
            superBinding,
            info.parameterCount,
            bodyParseMode,
            isArrowFunctionBodyExpression
        )

        // The body is parsed as its own source, so the current token is EOF; the closing brace is the
        // previous token.
        info.endOffset = isArrowFunctionBodyExpression ? tokenLocation.endOffset : lastTokenLocation.startOffset

        let functionExpr = context.createAsyncFunctionBody(&facade, startLocation, info, bodyParseMode, calleeName)
        let statement = context.createExprStatement(&facade, startLocation, functionExpr, start)
        context.appendStatement(&facade, sourceElements, statement)

        return sourceElements
    }

    /// Parser.cpp:717.
    mutating func parseSingleFunction<B: TreeBuilder>(
        _ context: inout B,
        _ functionConstructorParametersEndPosition: Int?,
        _ facade: inout JSC.JSParseFacade
    ) -> B.SourceElements {
        let sourceElements = context.createSourceElements(&facade)
        var statement = B.Statement.null
        parse: do {
            switch token.type {
            case .functionKeyword:
                statement = parseFunctionDeclaration(
                    &context,
                    .declaration,
                    .notExported,
                    .standard,
                    functionConstructorParametersEndPosition,
                    &facade
                )
            case .identifier where token.data.ident.matches(.async, &facade) && !token.data.escaped:
                let functionStart = tokenStart
                next([], &facade)
                if !(match(.functionKeyword) && !lexer.hasLineTerminatorBeforeToken) {
                    return fail("Cannot parse the async function")
                }
                statement = parseAsyncFunctionDeclaration(
                    &context,
                    functionStart,
                    .notExported,
                    .standard,
                    functionConstructorParametersEndPosition,
                    &facade
                )
            default:
                return failDueToUnexpectedToken()
            }
        }

        if !statement.isNull {
            context.setEndOffset(&facade, statement, Int32(bitPattern: lastTokenLocation.endOffset))
            context.appendStatement(&facade, sourceElements, statement)
        }

        if hasError {
            return .null
        }
        return sourceElements
    }

    // MARK: Statements

    /// Parser.cpp:749.
    mutating func parseStatementListItem<B: TreeBuilder>(
        _ context: inout B,
        _ directive: inout JSC.JSParseIdentifier,
        _ directiveLiteralLength: inout UInt32,
        _ facade: inout JSC.JSParseFacade
    ) -> B.Statement {
        // The grammar is documented here:
        // http://www.ecma-international.org/ecma-262/6.0/index.html#sec-statements
        let savedStatementDepth = statementDepth
        defer { statementDepth = savedStatementDepth }
        statementDepth &+= 1 // K10: one per token, below the source length
        guard canRecurse(&facade) else {
            return failForStackOverflow()
        }
        var result = B.Statement.null
        var shouldSetEndOffset = true
        var shouldSetPauseLocation = false

        switch token.type {
        case .constKeyword:
            result = parseVariableDeclaration(&context, .constDeclaration, .notExported, &facade)
            shouldSetPauseLocation = true
        case .letKeyword:
            var shouldParseVariableDeclaration = true
            if !strictMode {
                let savePoint = createSavePoint(&context, &facade)
                next([], &facade)
                // Intentionally use `matchIdentifierOrPossiblyEscapedContextualKeyword()` and not `matchSpecIdentifier()`.
                // We would like contextual keywords to fall under parseVariableDeclaration even when not used as identifiers.
                // For example, under a generator context, matchSpecIdentifier() for "yield" returns `false`.
                // But we would like to enter parseVariableDeclaration and raise an error under the context of parseVariableDeclaration
                // to raise consistent errors between "var", "const" and "let".
                if !matchIdentifierOrPossiblyEscapedContextualKeyword(&facade) && !match(.openBrace) && !match(.openBracket) {
                    shouldParseVariableDeclaration = false
                }
                restoreSavePoint(&context, savePoint, &facade)
            }
            if shouldParseVariableDeclaration {
                result = parseVariableDeclaration(&context, .letDeclaration, .notExported, &facade)
            } else {
                let allowFunctionDeclarationAsStatement = true
                result = parseExpressionOrLabelStatement(&context, allowFunctionDeclarationAsStatement, &facade)
            }
            shouldSetPauseLocation = !context.shouldSkipPauseLocation(&facade, result)
        case .classKeyword:
            result = parseClassDeclaration(&context, .notExported, .standard, &facade)
        case .functionKeyword:
            result = parseFunctionDeclaration(&context, .declaration, .notExported, .standard, nil, &facade)
        case .escapedKeyword, .identifier, .awaitKeyword, .yieldKeyword:
            if token.type == .escapedKeyword && !matchAllowedEscapedContextualKeyword(&facade) {
                return failDueToUnexpectedToken()
            }
            if token.type == .escapedKeyword || token.type == .identifier {
                if modes.useExplicitResourceManagement && token.data.ident.matches(.usingIdentifier, &facade) && !token.data.escaped {
                    let savePoint = createSavePoint(&context, &facade)
                    next([], &facade)
                    if !lexer.hasLineTerminatorBeforeToken && matchSpecIdentifier(&facade) {
                        restoreSavePoint(&context, savePoint, &facade)
                        let top = topScope
                        if scopes[top].isGlobalCode && !scopes[top].isModuleCode && statementDepth == 1 {
                            return semanticFail("'using' declaration is not allowed at the top level of a script or eval")
                        }
                        if scopes[top].isSwitchBlockScope {
                            return semanticFail("'using' declaration is not allowed directly in a switch case or default clause")
                        }
                        result = parseVariableDeclaration(&context, .usingDeclaration, .notExported, &facade)
                        shouldSetPauseLocation = true
                        break
                    }
                    restoreSavePoint(&context, savePoint, &facade)
                }
                if token.data.ident.matches(.async, &facade) && !token.data.escaped {
                    // Eagerly parse as AsyncFunctionDeclaration. This is the uncommon case,
                    // but could be mistakenly parsed as an AsyncFunctionExpression.
                    let savePoint = createSavePoint(&context, &facade)
                    let functionStart = tokenStart
                    next([], &facade)
                    if match(.functionKeyword) && !lexer.hasLineTerminatorBeforeToken {
                        result = parseAsyncFunctionDeclaration(&context, functionStart, .notExported, .standard, nil, &facade)
                        break
                    }
                    restoreSavePoint(&context, savePoint, &facade)
                }
            }
            if token.type != .yieldKeyword {
                if modes.useExplicitResourceManagement && match(.awaitKeyword) && !parserState.classFieldInitMasksAsync
                    && (scopes[scopeIndex(currentFunctionScope())].isAsyncFunctionBoundary || isModuleParseMode)
                {
                    let savePoint = createSavePoint(&context, &facade)
                    next([], &facade)
                    if !lexer.hasLineTerminatorBeforeToken && match(.identifier) && token.data.ident.matches(.usingIdentifier, &facade)
                        && !token.data.escaped
                    {
                        next([], &facade)
                        if !lexer.hasLineTerminatorBeforeToken && matchSpecIdentifier(&facade) {
                            restoreSavePoint(&context, savePoint, &facade)
                            let top = topScope
                            if scopes[top].isGlobalCode && !scopes[top].isModuleCode && statementDepth == 1 {
                                return semanticFail("'await using' declaration is not allowed at the top level of a script or eval")
                            }
                            if scopes[top].isSwitchBlockScope {
                                return semanticFail("'await using' declaration is not allowed directly in a switch case or default clause")
                            }
                            withScope(currentFunctionScope()) { $0.setUsesAwait() }
                            result = parseVariableDeclaration(&context, .awaitUsingDeclaration, .notExported, &facade)
                            shouldSetPauseLocation = true
                            break
                        }
                    }
                    restoreSavePoint(&context, savePoint, &facade)
                }
            }
            if scopes[topScope].isStaticBlock {
                if match(.yieldKeyword) {
                    return fail("Cannot use 'yield' within static block")
                }
                if match(.awaitKeyword) {
                    return fail("Cannot use 'await' within static block")
                }
            }
            // This is a convenient place to notice labeled statements
            // (even though we also parse them as normal statements)
            // because we allow the following type of code in sloppy mode:
            // ``` function foo() { label: function bar() { } } ```
            let allowFunctionDeclarationAsStatement = true
            result = parseExpressionOrLabelStatement(&context, allowFunctionDeclarationAsStatement, &facade)
            shouldSetPauseLocation = !context.shouldSkipPauseLocation(&facade, result)
        default:
            statementDepth &-= 1 // parseStatement() increments the depth (K10: nesting, below the source length).
            result = parseStatement(&context, &directive, &directiveLiteralLength, &facade)
            shouldSetEndOffset = false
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

    /// Parser.cpp:884.
    mutating func parseVariableDeclaration<B: TreeBuilder>(
        _ context: inout B,
        _ declarationType: DeclarationType,
        _ exportType: ExportType = .notExported,
        _ facade: inout JSC.JSParseFacade
    ) -> B.Statement {
        let location = tokenLocation
        var scratch = 0
        var scratch1 = B.DestructuringPattern.null
        var scratch2 = B.Expression.null
        var scratch3 = JSC.JSTextPosition()
        var scratch4 = JSC.JSTextPosition()
        var scratch5 = JSC.JSTextPosition()
        var scratchBool = false
        let variableDecls = parseVariableDeclarationList(
            &context,
            &scratch,
            &scratch1,
            &scratch2,
            &scratch3,
            &scratch4,
            &scratch5,
            .varDeclarationContext,
            declarationType,
            exportType,
            &scratchBool,
            false,
            &facade
        )
        if hasError {
            return .null
        }
        if !autoSemiColon(&facade) {
            return fail("Expected ';' after variable declaration")
        }

        return context.createDeclarationStatement(&facade, location, variableDecls)
    }

    /// Parser.cpp:903.
    mutating func parseDoWhileStatement<B: TreeBuilder>(_ context: inout B, _ facade: inout JSC.JSParseFacade) -> B.Statement {
        assert(match(.doKeyword))
        next([], &facade)
        var unused = JSC.JSParseIdentifier()
        var unusedLength: UInt32 = 0
        startLoop()
        let statement = parseStatement(&context, &unused, &unusedLength, &facade)
        endLoop()
        if statement.isNull {
            return fail("Expected a statement following 'do'")
        }
        let location = tokenLocation
        if !handleProductionOrFail(.whileKeyword, "while", "end", "do-while loop", &facade) {
            return .null
        }
        if !handleProductionOrFail(.openParen, "(", "start", "do-while loop condition", &facade) {
            return .null
        }
        if match(.closeParen) {
            return semanticFail("Must provide an expression as a do-while loop condition")
        }
        let expr = parseExpression(&context, &facade)
        if expr.isNull {
            return fail("Unable to parse do-while loop condition")
        }
        recordPauseLocation(context.breakpointLocation(&facade, expr), &facade)
        if !handleProductionOrFail(.closeParen, ")", "end", "do-while loop condition", &facade) {
            return .null
        }
        _ = consume(.semicolon, [], &facade) // Always performs automatic semicolon insertion.
        return context.createDoWhileStatement(&facade, location, statement, expr)
    }

    /// Parser.cpp:925.
    mutating func parseWhileStatement<B: TreeBuilder>(_ context: inout B, _ facade: inout JSC.JSParseFacade) -> B.Statement {
        assert(match(.whileKeyword))
        let location = tokenLocation
        next([], &facade)

        if !handleProductionOrFail(.openParen, "(", "start", "while loop condition", &facade) {
            return .null
        }
        if match(.closeParen) {
            return semanticFail("Must provide an expression as a while loop condition")
        }
        let expr = parseExpression(&context, &facade)
        if expr.isNull {
            return fail("Unable to parse while loop condition")
        }
        recordPauseLocation(context.breakpointLocation(&facade, expr), &facade)
        if !handleProductionOrFail(.closeParen, ")", "end", "while loop condition", &facade) {
            return .null
        }

        var unused = JSC.JSParseIdentifier()
        var unusedLength: UInt32 = 0
        startLoop()
        let statement = parseStatement(&context, &unused, &unusedLength, &facade)
        endLoop()
        if statement.isNull {
            return fail("Expected a statement as the body of a while loop")
        }
        return context.createWhileStatement(&facade, location, expr, statement)
    }

    /// Parser.cpp:947.
    mutating func parseVariableDeclarationList<B: TreeBuilder>(
        _ context: inout B,
        _ declarations: inout Int,
        _ lastPattern: inout B.DestructuringPattern,
        _ lastInitializer: inout B.Expression,
        _ identStart: inout JSC.JSTextPosition,
        _ initStart: inout JSC.JSTextPosition,
        _ initEnd: inout JSC.JSTextPosition,
        _ declarationListContext: VarDeclarationListContext,
        _ declarationType: DeclarationType,
        _ exportType: ExportType,
        _ forLoopConstDoesNotHaveInitializer: inout Bool,
        _ isLetKeywordConsumed: Bool,
        _ facade: inout JSC.JSParseFacade
    ) -> B.Expression {
        var isLetKeywordConsumed = isLetKeywordConsumed
        var head = B.Expression.null
        var headLocation = JSC.JSTokenLocation()
        var tail = B.Expression.null
        var lastIdent = JSC.JSParseIdentifier()
        var lastIdentToken = Token()
        let assignmentContext = assignmentContextFromDeclarationType(declarationType)
        let isUsingDeclaration = declarationType == .usingDeclaration || declarationType == .awaitUsingDeclaration
        repeat {
            lastPattern = .null
            lastIdent = JSC.JSParseIdentifier()
            var location = tokenLocation
            if isLetKeywordConsumed {
                location = lastTokenLocation
                isLetKeywordConsumed = false
            } else {
                next([], &facade)
            }
            if head.isNull && declarationType == .awaitUsingDeclaration {
                assert(match(.identifier) && token.data.ident.matches(.usingIdentifier, &facade))
                next([], &facade)
            }
            if !head.isNull {
                // Move the location of subsequent declarations after the comma.
                location = tokenLocation
            }
            var node = B.Expression.null
            declarations += 1
            var hasInitializer = false

            if match(.privateName) {
                return fail("Cannot use a private name to declare a variable")
            }
            if isUsingDeclaration {
                // 'using' declarations cannot have a destructuring pattern.
                if match(.openBrace) || match(.openBracket) {
                    return fail("'using' declarations cannot have a destructuring pattern")
                }
                if !matchSpecIdentifier(&facade) {
                    return fail("Expected an identifier name in 'using' declaration")
                }
            }
            if matchSpecIdentifier(&facade) {
                if scopes[topScope].isStaticBlock && isArgumentsIdentifier(&facade) {
                    return semanticFail("Cannot use 'arguments' as an identifier in static block")
                }
                if isPossiblyEscapedLet(token, &facade)
                    && (declarationType == .letDeclaration || declarationType == .constDeclaration || isUsingDeclaration)
                {
                    return fail("Cannot use 'let' as an identifier name for a LexicalDeclaration")
                }
                if isDisallowedIdentifierAwait(token, &facade) {
                    return semanticFail(
                        .text(
                            "Cannot use 'await' as a \(declarationTypeToVariableKind(declarationType)) \(disallowedIdentifierAwaitReason())"
                        )
                    )
                }
                let varStart = tokenStartPosition
                let varStartLocation = tokenLocation
                identStart = varStart
                let name = token.data.ident
                lastIdent = name
                lastIdentToken = token
                next([], &facade)
                hasInitializer = match(.equal)
                let declarationResult = declareVariable(name, declarationType, .notImported, &facade)
                if !declarationResult.isEmpty {
                    if declarationResult.contains(.invalidStrictMode) && strictMode {
                        return semanticFail(message(.text("Cannot declare a variable named "), .identifier(name), .text(" in strict mode")))
                    }
                    if declarationResult.contains(.invalidDuplicateDeclaration) {
                        if declarationType == .letDeclaration {
                            return semanticFail(message(.text("Cannot declare a let variable twice: '"), .identifier(name), .text("'")))
                        }
                        if declarationType == .constDeclaration {
                            return semanticFail(message(.text("Cannot declare a const variable twice: '"), .identifier(name), .text("'")))
                        }
                        if isUsingDeclaration {
                            return semanticFail(message(.text("Cannot declare a using variable twice: '"), .identifier(name), .text("'")))
                        }
                        assert(declarationType == .varDeclaration)
                        return semanticFail(
                            message(
                                .text("Cannot declare a var variable that shadows a let/const/class variable: '"),
                                .identifier(name),
                                .text("'")
                            )
                        )
                    }
                }
                if exportType == .exported {
                    if !exportName(name, &facade) {
                        return semanticFail(message(.text("Cannot export a duplicate name '"), .identifier(name), .text("'")))
                    }
                    facade.moduleExportBinding(name)
                }

                if hasInitializer {
                    let varDivot = textPosition(Int(tokenStartPosition.offset) + 1)
                    initStart = tokenStartPosition
                    next(B.dontBuildStrings, &facade) // consume '='
                    if hasError {
                        return .null
                    }
                    let initializer = parseAssignmentExpression(&context, &facade)
                    initEnd = lastTokenEndPosition
                    lastInitializer = initializer
                    if initializer.isNull {
                        return fail(
                            message(.text("Expected expression as the intializer for the variable '"), .identifier(name), .text("'"))
                        )
                    }

                    node = context.createAssignResolve(
                        &facade,
                        location,
                        name,
                        initializer,
                        varStart,
                        varDivot,
                        lastTokenEndPosition,
                        assignmentContext
                    )
                } else {
                    if isUsingDeclaration {
                        guard declarationListContext == .forLoopContext else {
                            return fail("'using' declaration requires an initializer")
                        }
                        forLoopConstDoesNotHaveInitializer = true
                    }
                    if declarationListContext == .forLoopContext && declarationType == .constDeclaration {
                        forLoopConstDoesNotHaveInitializer = true
                    }
                    if declarationListContext != .forLoopContext && declarationType == .constDeclaration {
                        return fail(message(.text("const declared variable '"), .identifier(name), .text("' must have an initializer")))
                    }
                    if declarationType == .varDeclaration {
                        node = context.createEmptyVarExpression(&facade, varStartLocation, name)
                    } else {
                        node = context.createEmptyLetExpression(&facade, varStartLocation, name)
                    }
                }
            } else {
                lastIdent = JSC.JSParseIdentifier()
                assert(!isUsingDeclaration) // Already handled above with failIfFalse(matchSpecIdentifier()).
                var pattern = B.DestructuringPattern.null
                do {
                    let savedAllowsIn = allowsIn
                    allowsIn = true
                    defer { allowsIn = savedAllowsIn }
                    var duplicateIdentifier = JSC.JSParseIdentifier()
                    var hasDestructuringPattern = false
                    pattern = parseDestructuringPattern(
                        &context,
                        destructuringKindFromDeclarationType(declarationType),
                        exportType,
                        &duplicateIdentifier,
                        &hasDestructuringPattern,
                        assignmentContext,
                        0,
                        &facade
                    )
                }
                if pattern.isNull {
                    return fail("Cannot parse this destructuring pattern")
                }
                hasInitializer = match(.equal)
                if !hasInitializer
                    && (declarationListContext == .varDeclarationContext
                        || (!match(.inKeyword) && !matchContextualKeyword(.of, &facade)))
                {
                    return fail("Expected an initializer in destructuring variable declaration")
                }
                lastPattern = pattern
                if hasInitializer {
                    next(B.dontBuildStrings, &facade) // consume '='
                    let rhs = parseAssignmentExpression(&context, &facade)
                    if hasError {
                        return .null
                    }
                    assert(!rhs.isNull)
                    node = context.createDestructuringAssignment(&facade, location, pattern, rhs)
                    lastInitializer = rhs
                }
            }

            if !node.isNull {
                if head.isNull {
                    head = node
                    headLocation = location
                } else {
                    if tail.isNull {
                        recordPauseLocation(context.breakpointLocation(&facade, head), &facade)
                        tail = context.createCommaExpr(&facade, headLocation, head)
                        head = tail
                    }
                    recordPauseLocation(context.breakpointLocation(&facade, node), &facade)
                    tail = context.appendToCommaExpr(&facade, location, tail, node)
                }
            }
        } while match(.comma)
        if lastIdent.index != 0 {
            lastPattern = context.createBindingLocation(
                &facade,
                lastIdentToken.location,
                lastIdent,
                lastIdentToken.startPosition,
                lastIdentToken.endPosition,
                assignmentContext
            )
        }

        return head
    }

    // MARK: Parameters and patterns

    /// Parser.cpp:1083.
    mutating func declareRestOrNormalParameter(
        _ name: JSC.JSParseIdentifier,
        _ duplicateIdentifier: inout JSC.JSParseIdentifier,
        _ facade: inout JSC.JSParseFacade
    ) -> Bool {
        let declarationResult = declareParameter(name, &facade)
        if declarationResult.contains(.invalidStrictMode) && strictMode {
            if name.isEvalOrArguments(&facade) {
                logSemanticError(message(.text("Cannot destructure to a parameter name '"), .identifier(name), .text("' in strict mode")))
                return false
            }
            let lastFunctionName = parserState.lastFunctionName
            if lastFunctionName.index != 0 && facade.sameIdentifier(name, lastFunctionName) {
                logSemanticError(
                    message(
                        .text("Cannot declare a parameter named '"),
                        .identifier(name),
                        .text("' as it shadows the name of a strict mode function")
                    )
                )
                return false
            }
            if failDueToKeyword(token, "parameter name", &facade) {
                return false
            }
            if !lexer.isReparsingFunction && hasDeclaredParameter(name, &facade) {
                logSemanticError(
                    message(
                        .text("Cannot declare a parameter named '"),
                        .identifier(name),
                        .text("' in strict mode as it has already been declared")
                    )
                )
                return false
            }
            logSemanticError(message(.text("Cannot declare a parameter named '"), .identifier(name), .text("' in strict mode")))
            return false
        }
        if declarationResult.contains(.invalidDuplicateDeclaration) {
            // It's not always an error to define a duplicate parameter.
            // It's only an error when there are default parameter values or destructuring parameters.
            // We note this value now so we can check it later.
            duplicateIdentifier = name
        }

        return true
    }

    /// Parser.cpp:1107.
    mutating func createBindingPattern<B: TreeBuilder>(
        _ context: inout B,
        _ kind: DestructuringKind,
        _ exportType: ExportType,
        _ name: JSC.JSParseIdentifier,
        _ token: Token,
        _ bindingContext: JSC.AssignmentContext,
        _ duplicateIdentifier: inout JSC.JSParseIdentifier,
        _ facade: inout JSC.JSParseFacade
    ) -> B.DestructuringPattern {
        assert(name.index != 0)

        switch kind {
        case .destructureToVariables:
            let declarationResult = declareVariable(name, .varDeclaration, .notImported, &facade)
            if declarationResult.contains(.invalidStrictMode) && strictMode {
                return semanticFail(message(.text("Cannot declare a variable named '"), .identifier(name), .text("' in strict mode")))
            }
            if declarationResult.contains(.invalidDuplicateDeclaration) {
                return semanticFail(
                    message(
                        .text("Cannot declare a var variable that shadows a let/const/class variable: '"),
                        .identifier(name),
                        .text("'")
                    )
                )
            }

        case .destructureToLet, .destructureToConst, .destructureToCatchParameters:
            let declarationResult = declareVariable(
                name,
                kind == .destructureToConst ? .constDeclaration : .letDeclaration,
                .notImported,
                &facade
            )
            if !declarationResult.isEmpty {
                if declarationResult.contains(.invalidStrictMode) && strictMode {
                    return semanticFail(
                        message(.text("Cannot destructure to a variable named '"), .identifier(name), .text("' in strict mode"))
                    )
                }
                if declarationResult.contains(.invalidDuplicateDeclaration) {
                    return fail(message(.text("Cannot declare a lexical variable twice: '"), .identifier(name), .text("'")))
                }
            }

        case .destructureToParameters:
            _ = declareRestOrNormalParameter(name, &duplicateIdentifier, &facade)
            if hasError {
                return .null
            }

        case .destructureToExpressions:
            break
        }

        if exportType == .exported {
            if !exportName(name, &facade) {
                return semanticFail(message(.text("Cannot export a duplicate name '"), .identifier(name), .text("'")))
            }
            facade.moduleExportBinding(name)
        }
        return context.createBindingLocation(&facade, token.location, name, token.startPosition, token.endPosition, bindingContext)
    }

    /// Parser.cpp:1151.
    @inline(never)
    mutating func createAssignmentElement<B: TreeBuilder>(
        _ context: inout B,
        _ assignmentTarget: inout B.Expression,
        _ startPosition: JSC.JSTextPosition,
        _ endPosition: JSC.JSTextPosition,
        _ facade: inout JSC.JSParseFacade
    ) -> B.DestructuringPattern {
        context.createAssignmentElement(&facade, assignmentTarget, startPosition, endPosition)
    }

    /// Parser.cpp:1157.
    mutating func parseArrowFunctionSingleExpressionBodySourceElements<B: TreeBuilder>(
        _ context: inout B,
        _ facade: inout JSC.JSParseFacade
    ) -> B.SourceElements {
        assert(!match(.openBrace))

        let location = tokenLocation
        let start = tokenStartPosition

        guard canRecurse(&facade) else {
            return failForStackOverflow()
        }
        let expr = parseAssignmentExpression(&context, &facade)
        if expr.isNull {
            return fail("Cannot parse the arrow function expression")
        }

        context.setEndOffset(&facade, expr, Int32(bitPattern: lastTokenLocation.endOffset))

        let end = tokenEndPosition

        let sourceElements = context.createSourceElements(&facade)
        let body = context.createReturnStatement(&facade, location, expr, start, end)
        context.setEndOffset(&facade, body, Int32(bitPattern: lastTokenLocation.endOffset))
        recordPauseLocation(context.breakpointLocation(&facade, body), &facade)
        context.appendStatement(&facade, sourceElements, body)

        return sourceElements
    }

    /// Parser.cpp:1182.
    mutating func tryParseDestructuringPatternExpression<B: TreeBuilder>(
        _ context: inout B,
        _ bindingContext: JSC.AssignmentContext,
        _ facade: inout JSC.JSParseFacade
    ) -> B.DestructuringPattern {
        var duplicateIdentifier = JSC.JSParseIdentifier()
        var hasDestructuringPattern = false
        return parseDestructuringPattern(
            &context,
            .destructureToExpressions,
            .notExported,
            &duplicateIdentifier,
            &hasDestructuringPattern,
            bindingContext,
            0,
            &facade
        )
    }

    /// Parser.cpp:1188.
    mutating func parseBindingOrAssignmentElement<B: TreeBuilder>(
        _ context: inout B,
        _ kind: DestructuringKind,
        _ exportType: ExportType,
        _ duplicateIdentifier: inout JSC.JSParseIdentifier,
        _ hasDestructuringPattern: inout Bool,
        _ bindingContext: JSC.AssignmentContext,
        _ depth: Int,
        _ facade: inout JSC.JSParseFacade
    ) -> B.DestructuringPattern {
        if kind == .destructureToExpressions {
            return parseAssignmentElement(
                &context,
                kind,
                exportType,
                &duplicateIdentifier,
                &hasDestructuringPattern,
                bindingContext,
                depth,
                &facade
            )
        }
        return parseDestructuringPattern(
            &context,
            kind,
            exportType,
            &duplicateIdentifier,
            &hasDestructuringPattern,
            bindingContext,
            depth,
            &facade
        )
    }

    /// Parser.cpp:1196.
    mutating func parseObjectRestAssignmentElement<B: TreeBuilder>(
        _ context: inout B,
        _ facade: inout JSC.JSParseFacade
    ) -> B.DestructuringPattern {
        let startPosition = tokenStartPosition
        var element = parseMemberExpression(&context, &facade)

        if element.isNull || !context.isAssignmentLocation(&facade, element) {
            return semanticFail("Invalid destructuring assignment target")
        }
        let lastIdentifier = parserState.lastIdentifier
        if strictMode && lastIdentifier.index != 0 && context.isResolve(&facade, element) {
            if lastIdentifier.isEvalOrArguments(&facade) {
                return fail(message(.text("Cannot modify '"), .identifier(lastIdentifier), .text("' in strict mode")))
            }
        }

        return createAssignmentElement(&context, &element, startPosition, lastTokenEndPosition, &facade)
    }

    /// Parser.cpp:1211.
    mutating func parseAssignmentElement<B: TreeBuilder>(
        _ context: inout B,
        _ kind: DestructuringKind,
        _ exportType: ExportType,
        _ duplicateIdentifier: inout JSC.JSParseIdentifier,
        _ hasDestructuringPattern: inout Bool,
        _ bindingContext: JSC.AssignmentContext,
        _ depth: Int,
        _ facade: inout JSC.JSParseFacade
    ) -> B.DestructuringPattern {
        var assignmentTarget = B.DestructuringPattern.null

        if match(.openBrace) || match(.openBracket) {
            let savePoint = createSavePoint(&context, &facade)
            assignmentTarget = parseDestructuringPattern(
                &context,
                kind,
                exportType,
                &duplicateIdentifier,
                &hasDestructuringPattern,
                bindingContext,
                depth,
                &facade
            )
            if !assignmentTarget.isNull && !match(.dot) && !match(.openBracket) && !match(.openParen) && !match(.backQuote) {
                return assignmentTarget
            }
            restoreSavePoint(&context, savePoint, &facade)
        }

        let startPosition = tokenStartPosition
        var element = parseMemberExpression(&context, &facade)

        if element.isNull || !context.isAssignmentLocation(&facade, element) {
            return semanticFail("Invalid destructuring assignment target")
        }

        let lastIdentifier = parserState.lastIdentifier
        if strictMode && lastIdentifier.index != 0 && context.isResolve(&facade, element) {
            if lastIdentifier.isEvalOrArguments(&facade) && strictMode {
                return semanticFail(message(.text("Cannot modify '"), .identifier(lastIdentifier), .text("' in strict mode")))
            }
        }

        return createAssignmentElement(&context, &element, startPosition, lastTokenEndPosition, &facade)
    }

    /// Parser.cpp:1256.
    mutating func parseObjectRestElement<B: TreeBuilder>(
        _ context: inout B,
        _ kind: DestructuringKind,
        _ exportType: ExportType,
        _ duplicateIdentifier: inout JSC.JSParseIdentifier,
        _ bindingContext: JSC.AssignmentContext,
        _ facade: inout JSC.JSParseFacade
    ) -> B.DestructuringPattern {
        assert(kind != .destructureToExpressions)
        guard canRecurse(&facade) else {
            return failForStackOverflow()
        }

        if !matchSpecIdentifier(&facade) {
            if failDueToKeyword(token, destructuringKindToVariableKindName(kind), &facade) {
                return .null
            }
            return fail("Expected a binding element")
        }
        if match(.letKeyword) && (kind == .destructureToLet || kind == .destructureToConst) {
            return fail("Cannot use 'let' as an identifier name for a LexicalDeclaration")
        }
        if isDisallowedIdentifierAwait(token, &facade) {
            return semanticFail(
                .text("Cannot use 'await' as a \(destructuringKindToVariableKindName(kind)) \(disallowedIdentifierAwaitReason())")
            )
        }
        let pattern = createBindingPattern(
            &context,
            kind,
            exportType,
            token.data.ident,
            token,
            bindingContext,
            &duplicateIdentifier,
            &facade
        )
        next([], &facade)
        return pattern
    }

    /// Parser.cpp:1274.
    mutating func parseObjectRestBindingOrAssignmentElement<B: TreeBuilder>(
        _ context: inout B,
        _ kind: DestructuringKind,
        _ exportType: ExportType,
        _ duplicateIdentifier: inout JSC.JSParseIdentifier,
        _ bindingContext: JSC.AssignmentContext,
        _ facade: inout JSC.JSParseFacade
    ) -> B.DestructuringPattern {
        if kind == .destructureToExpressions {
            return parseObjectRestAssignmentElement(&context, &facade)
        }
        return parseObjectRestElement(&context, kind, exportType, &duplicateIdentifier, bindingContext, &facade)
    }

    /// Parser.cpp:1282.
    mutating func parseDestructuringPattern<B: TreeBuilder>(
        _ context: inout B,
        _ kind: DestructuringKind,
        _ exportType: ExportType,
        _ duplicateIdentifier: inout JSC.JSParseIdentifier,
        _ hasDestructuringPattern: inout Bool,
        _ bindingContext: JSC.AssignmentContext,
        _ depth: Int,
        _ facade: inout JSC.JSParseFacade
    ) -> B.DestructuringPattern {
        guard canRecurse(&facade) else {
            return failForStackOverflow()
        }
        parserState.assignmentCount &+= 1 // K10: one per token, below the source length
        let savedNonLHSCount = parserState.nonLHSCount
        defer { parserState.nonLHSCount = savedNonLHSCount }
        var pattern = B.DestructuringPattern.null
        switch token.type {
        case .openBracket:
            let divotStart = tokenStartPosition
            let arrayPattern = context.createArrayPattern(&facade, token.location)
            next([], &facade)

            hasDestructuringPattern = true

            var restElementWasFound = false

            repeat {
                while match(.comma) {
                    context.appendArrayPatternSkipEntry(&facade, arrayPattern, token.location)
                    next([], &facade)
                }
                if hasError {
                    return .null
                }

                if match(.closeBracket) {
                    break
                }

                if match(.dotDotDot) {
                    let location = token.location
                    next([], &facade)
                    let innerPattern = parseBindingOrAssignmentElement(
                        &context,
                        kind,
                        exportType,
                        &duplicateIdentifier,
                        &hasDestructuringPattern,
                        bindingContext,
                        depth + 1,
                        &facade
                    )
                    if kind == .destructureToExpressions && innerPattern.isNull {
                        return .null
                    }
                    if innerPattern.isNull {
                        return fail("Cannot parse this destructuring pattern")
                    }
                    context.appendArrayPatternRestEntry(&facade, arrayPattern, location, innerPattern)
                    restElementWasFound = true
                    break
                }

                let location = token.location
                let innerPattern = parseBindingOrAssignmentElement(
                    &context,
                    kind,
                    exportType,
                    &duplicateIdentifier,
                    &hasDestructuringPattern,
                    bindingContext,
                    depth + 1,
                    &facade
                )
                if kind == .destructureToExpressions && innerPattern.isNull {
                    return .null
                }
                if innerPattern.isNull {
                    return fail("Cannot parse this destructuring pattern")
                }
                let defaultValue = parseDefaultValueForDestructuringPattern(&context, &facade)
                if hasError {
                    return .null
                }
                context.appendArrayPatternEntry(&facade, arrayPattern, location, innerPattern, defaultValue)
            } while consume(.comma, [], &facade)

            if !consumeOrFail(
                .closeBracket,
                restElementWasFound
                    ? "Expected a closing ']' following a rest element destructuring pattern"
                    : "Expected either a closing ']' or a ',' following an element destructuring pattern",
                &facade
            ) {
                return .null
            }
            context.finishArrayPattern(&facade, arrayPattern, divotStart, divotStart, lastTokenEndPosition)
            pattern = arrayPattern

        case .openBrace:
            let divotStart = tokenStartPosition
            let objectPattern = context.createObjectPattern(&facade, token.location)
            next([], &facade)

            hasDestructuringPattern = true

            var restElementWasFound = false

            repeat {
                var wasString = false

                if match(.closeBrace) {
                    break
                }

                if match(.dotDotDot) {
                    let location = token.location
                    next([], &facade)
                    let innerPattern = parseObjectRestBindingOrAssignmentElement(
                        &context,
                        kind,
                        exportType,
                        &duplicateIdentifier,
                        bindingContext,
                        &facade
                    )
                    if hasError {
                        return .null
                    }
                    if innerPattern.isNull {
                        return .null
                    }
                    context.appendObjectPatternRestEntry(&facade, objectPattern, location, innerPattern)
                    restElementWasFound = true
                    context.setContainsObjectRestElement(&facade, objectPattern, restElementWasFound)
                    break
                }

                var propertyName = JSC.JSParseIdentifier()
                var propertyExpression = B.Expression.null
                var innerPattern = B.DestructuringPattern.null
                let location = token.location
                let escapedKeyword = match(.escapedKeyword)
                if escapedKeyword || matchSpecIdentifier(&facade) {
                    let letMatched = match(.letKeyword)
                    propertyName = token.data.ident
                    let identifierToken = token
                    next([], &facade)
                    if consume(.colon, [], &facade) {
                        innerPattern = parseBindingOrAssignmentElement(
                            &context,
                            kind,
                            exportType,
                            &duplicateIdentifier,
                            &hasDestructuringPattern,
                            bindingContext,
                            depth + 1,
                            &facade
                        )
                    } else {
                        if letMatched && (kind == .destructureToLet || kind == .destructureToConst) {
                            return semanticFail("Cannot use the keyword 'let' as a lexical variable name")
                        }
                        if escapedKeyword {
                            return semanticFail(
                                message(
                                    .text("Cannot use abbreviated destructuring syntax for keyword '"),
                                    .identifier(propertyName),
                                    .text("'")
                                )
                            )
                        }
                        if isDisallowedIdentifierAwait(identifierToken, &facade) {
                            return semanticFail(
                                .text(
                                    "Cannot use 'await' as a \(destructuringKindToVariableKindName(kind)) \(disallowedIdentifierAwaitReason())"
                                )
                            )
                        }
                        if kind == .destructureToExpressions {
                            let isEvalOrArguments = propertyName.isEvalOrArguments(&facade)
                            if isEvalOrArguments && strictMode {
                                return semanticFail(message(.text("Cannot modify '"), .identifier(propertyName), .text("' in strict mode")))
                            }

                            if match(.equal) {
                                let isEval = propertyName.matches(.eval, &facade)
                                scopes[topScope].useVariable(propertyName, isEval: isEval, &facade)
                            }
                        }
                        innerPattern = createBindingPattern(
                            &context,
                            kind,
                            exportType,
                            propertyName,
                            identifierToken,
                            bindingContext,
                            &duplicateIdentifier,
                            &facade
                        )
                    }
                } else {
                    let tokenType = token.type
                    switch token.type {
                    case .double, .integer:
                        propertyName = facade.makeNumericIdentifier(token.data.doubleValue)
                    case .string:
                        propertyName = token.data.ident
                        wasString = true
                    case .bigInt:
                        propertyName = facade.makeBigIntDecimalIdentifier(token.data.bigIntString, token.data.radix)
                        if propertyName.index == 0 {
                            return fail("Cannot parse big int property name")
                        }
                    case .openBracket:
                        next([], &facade)
                        propertyExpression = parseAssignmentExpression(&context, &facade)
                        if propertyExpression.isNull {
                            return fail("Cannot parse computed property name")
                        }
                        if !match(.closeBracket) {
                            return fail("Expected ']' to end end a computed property name")
                        }
                    default:
                        if token.type != .reserved && token.type != .reservedIfStrict && token.type.rawValue & TokenType.keywordFlag == 0 {
                            if kind == .destructureToExpressions {
                                return .null
                            }
                            return fail("Expected a property name")
                        }
                        propertyName = token.data.ident
                    }
                    next([], &facade)
                    if !consume(.colon, [], &facade) {
                        if kind == .destructureToExpressions {
                            return .null
                        }
                        if tokenType == .reserved {
                            return semanticFail(
                                message(
                                    .text("Cannot use abbreviated destructuring syntax for reserved name '"),
                                    .identifier(propertyName),
                                    .text("'")
                                )
                            )
                        }
                        if tokenType == .reservedIfStrict {
                            return semanticFail(
                                message(
                                    .text("Cannot use abbreviated destructuring syntax for reserved name '"),
                                    .identifier(propertyName),
                                    .text("' in strict mode")
                                )
                            )
                        }
                        if tokenType.rawValue & TokenType.keywordFlag != 0 {
                            return semanticFail(
                                message(
                                    .text("Cannot use abbreviated destructuring syntax for keyword '"),
                                    .identifier(propertyName),
                                    .text("'")
                                )
                            )
                        }
                        return fail("Expected a ':' prior to a named destructuring property")
                    }
                    innerPattern = parseBindingOrAssignmentElement(
                        &context,
                        kind,
                        exportType,
                        &duplicateIdentifier,
                        &hasDestructuringPattern,
                        bindingContext,
                        depth + 1,
                        &facade
                    )
                }
                if kind == .destructureToExpressions && innerPattern.isNull {
                    return .null
                }
                if innerPattern.isNull {
                    return fail("Cannot parse this destructuring pattern")
                }
                let defaultValue = parseDefaultValueForDestructuringPattern(&context, &facade)
                if hasError {
                    return .null
                }
                if !propertyExpression.isNull {
                    context.appendObjectPatternEntry(&facade, objectPattern, location, propertyExpression, innerPattern, defaultValue)
                    context.setContainsComputedProperty(&facade, objectPattern, true)
                } else {
                    assert(propertyName.index != 0)
                    context.appendObjectPatternEntry(&facade, objectPattern, location, wasString, propertyName, innerPattern, defaultValue)
                }
            } while consume(.comma, [], &facade)

            if kind == .destructureToExpressions && !match(.closeBrace) {
                return .null
            }
            if !consumeOrFail(
                .closeBrace,
                restElementWasFound
                    ? "Expected a closing '}' following a rest element destructuring pattern"
                    : "Expected either a closing '}' or an ',' after a property destructuring pattern",
                &facade
            ) {
                return .null
            }
            context.finishObjectPattern(&facade, objectPattern, divotStart, divotStart, lastTokenEndPosition)
            pattern = objectPattern

        default:
            if !matchSpecIdentifier(&facade) {
                if kind == .destructureToExpressions {
                    return .null
                }
                if failDueToKeyword(token, destructuringKindToVariableKindName(kind), &facade) {
                    return .null
                }
                if kind != .destructureToParameters && match(.privateName) {
                    return fail(.text("Cannot use a private name as a \(destructuringKindToVariableKindName(kind))"))
                }
                return fail("Expected a parameter pattern or a ')' in parameter list")
            }
            if match(.letKeyword) && (kind == .destructureToLet || kind == .destructureToConst) {
                return fail("Cannot use 'let' as an identifier name for a LexicalDeclaration")
            }
            if isDisallowedIdentifierAwait(token, &facade) {
                return semanticFail(
                    .text("Cannot use 'await' as a \(destructuringKindToVariableKindName(kind)) \(disallowedIdentifierAwaitReason())")
                )
            }
            pattern = createBindingPattern(
                &context,
                kind,
                exportType,
                token.data.ident,
                token,
                bindingContext,
                &duplicateIdentifier,
                &facade
            )
            next([], &facade)
        }
        return pattern
    }

    /// Parser.cpp:1472.
    mutating func parseDefaultValueForDestructuringPattern<B: TreeBuilder>(
        _ context: inout B,
        _ facade: inout JSC.JSParseFacade
    ) -> B.Expression {
        if !match(.equal) {
            return .null
        }

        next(B.dontBuildStrings, &facade) // consume '='
        return parseAssignmentExpression(&context, &facade)
    }
}
