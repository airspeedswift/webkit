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

// Parser.cpp lines 2278-3490: formal parameters, the function body, parseFunctionInfo, the function, async function and
// class declarations, parseClass and the class field initializer reparse; with the helpers of Parser.h and Parser.cpp
// these use (adjustSuperBindingForBaseConstructor, internalSaveParserState, lexCurrentTokenAgainUnderCurrentContext).

private typealias PropertyType = JSC.PropertyNode.`Type`
private typealias DefineFieldType = JSC.DefineFieldNode.`Type`

private func orType(_ a: PropertyType, _ b: PropertyType) -> PropertyType {
    PropertyType(rawValue: a.rawValue | b.rawValue)
}

/// Parser.cpp's stringArticleForFunctionMode.
private func stringArticleForFunctionMode(_ mode: JSC.SourceParseMode) -> Swift.String {
    switch mode {
    case .GetterMode, .SetterMode, .NormalFunctionMode, .MethodMode, .GeneratorBodyMode, .GeneratorWrapperFunctionMode,
        .GeneratorWrapperMethodMode:
        return "a "
    case .ArrowFunctionMode, .AsyncFunctionMode, .AsyncFunctionBodyMode, .AsyncMethodMode, .AsyncArrowFunctionBodyMode,
        .AsyncArrowFunctionMode, .AsyncGeneratorWrapperFunctionMode, .AsyncGeneratorBodyMode, .AsyncGeneratorWrapperMethodMode:
        return "an "
    case .ProgramMode, .ModuleAnalyzeMode, .ModuleEvaluateMode, .ClassFieldInitializerMode, .ClassStaticBlockMode:
        fatalError("RELEASE_ASSERT_NOT_REACHED")
    @unknown default:
        fatalError("RELEASE_ASSERT_NOT_REACHED")
    }
}

/// Parser.cpp's stringForFunctionMode.
private func stringForFunctionMode(_ mode: JSC.SourceParseMode) -> Swift.String {
    switch mode {
    case .GetterMode: return "getter"
    case .SetterMode: return "setter"
    case .NormalFunctionMode: return "function"
    case .MethodMode: return "method"
    case .GeneratorWrapperFunctionMode, .GeneratorBodyMode: return "generator function"
    case .GeneratorWrapperMethodMode: return "generator method"
    case .ArrowFunctionMode: return "arrow function"
    case .AsyncFunctionMode, .AsyncFunctionBodyMode: return "async function"
    case .AsyncMethodMode: return "async method"
    case .AsyncArrowFunctionBodyMode, .AsyncArrowFunctionMode: return "async arrow function"
    case .AsyncGeneratorWrapperFunctionMode, .AsyncGeneratorBodyMode: return "async generator function"
    case .AsyncGeneratorWrapperMethodMode: return "async generator method"
    case .ProgramMode, .ModuleAnalyzeMode, .ModuleEvaluateMode, .ClassFieldInitializerMode, .ClassStaticBlockMode:
        fatalError("RELEASE_ASSERT_NOT_REACHED")
    @unknown default:
        fatalError("RELEASE_ASSERT_NOT_REACHED")
    }
}

/// Parser.cpp's getAsyncFunctionBodyParseMode.
private func getAsyncFunctionBodyParseMode(_ mode: JSC.SourceParseMode) -> JSC.SourceParseMode {
    switch mode {
    case .AsyncGeneratorWrapperFunctionMode, .AsyncGeneratorWrapperMethodMode:
        return .AsyncGeneratorBodyMode
    case .AsyncArrowFunctionMode:
        return .AsyncArrowFunctionBodyMode
    default:
        return .AsyncFunctionBodyMode
    }
}

extension Parser {
    // MARK: Helpers

    /// A failure of a production that returns a Bool: failIfFalse and its relatives (handleErrorToken and the
    /// message), and `false`.
    private mutating func failed(_ message: ErrorMessage) -> Bool {
        logTokenError(message)
        return false
    }

    /// semanticFail's failure of a production that returns a Bool.
    private mutating func semanticFailed(_ message: ErrorMessage) -> Bool {
        logSemanticError(message)
        return false
    }

    /// "'name' is not a valid function name in strict mode": out of line, so a valid name builds no message.
    @inline(never)
    private mutating func failNotValidStrictFunctionName(_ name: JSC.JSParseIdentifier) -> Bool {
        semanticFailed(message(.text("'"), .identifier(name), .text("' is not a valid function name in strict mode")))
    }

    /// failDueToUnexpectedToken in a production that returns a Bool.
    private mutating func failedDueToUnexpectedToken() -> Bool {
        if !hasError {
            errorMessage = unexpectedTokenMessage()
        }
        return false
    }

    /// Parser.cpp's adjustSuperBindingForBaseConstructor.
    private func adjustSuperBindingForBaseConstructor(
        _ constructorKind: JSC.ConstructorKind,
        _ superBinding: JSC.SuperBinding,
        _ parseMode: JSC.SourceParseMode,
        _ needsSuperBinding: Bool,
        _ usesEval: Bool,
        _ innerArrowFunctionFeatures: JSC.InnerArrowFunctionCodeFeatures
    ) -> JSC.SuperBinding {
        if superBinding == .NotNeeded {
            return .NotNeeded
        }
        if constructorKind == .None {
            if parseMode == .AsyncGeneratorWrapperMethodMode || parseMode == .GeneratorWrapperMethodMode || parseMode == .AsyncMethodMode {
                return .Needed
            }
        }
        if constructorKind == .None || constructorKind == .Base {
            let isSuperUsedInInnerArrowFunction = innerArrowFunctionFeatures & JSC.SuperPropertyInnerArrowFunctionFeature != 0
            return (needsSuperBinding || isSuperUsedInInnerArrowFunction || usesEval) ? .Needed : .NotNeeded
        }
        return .Needed
    }

    /// Parser::internalSaveParserState: the parser state, with the builder's unary token stack depth.
    private mutating func saveParserStateForFunction<B: TreeBuilder>(_ context: inout B, _ facade: inout JSC.JSParseFacade) -> ParserState {
        var state = parserState
        state.unaryTokenStackDepth = context.unaryTokenStackDepth(&facade)
        return state
    }

    /// Parser::restoreParserState.
    private mutating func restoreParserStateForFunction<B: TreeBuilder>(
        _ context: inout B,
        _ state: ParserState,
        _ facade: inout JSC.JSParseFacade
    ) {
        parserState = state
        context.setUnaryTokenStackDepth(&facade, parserState.unaryTokenStackDepth)
    }

    /// Parser::lexCurrentTokenAgainUnderCurrentContext: a save point taken and restored, which lexes the token again.
    private mutating func lexCurrentTokenAgainUnderCurrentContext<B: TreeBuilder>(_ context: inout B, _ facade: inout JSC.JSParseFacade) {
        let savePoint = createSavePoint(&context, &facade)
        restoreSavePoint(&context, savePoint, &facade)
    }

    // MARK: Formal parameters

    /// Parser.cpp:2278.
    mutating func parseFormalParameters<B: TreeBuilder>(
        _ context: inout B,
        _ list: B.FormalParameterList,
        _ isArrowFunction: Bool,
        _ isMethod: Bool,
        _ parameterCount: inout UInt32,
        _ facade: inout JSC.JSParseFacade
    ) -> Bool {
        var hasDefaultParameterValues = false
        var hasDestructuringPattern = false
        var isRestParameter = false
        var duplicateParameter = JSC.JSParseIdentifier()
        var restParameterStart = 0

        repeat {
            var parameter = B.DestructuringPattern.null
            var defaultValue = B.Expression.null

            if match(.closeParen) {
                break
            }

            if consume(.dotDotDot, [], &facade) {
                if isDisallowedIdentifierAwait(token, &facade) {
                    return semanticFailed("Cannot use 'await' as a parameter name in an async function")
                }
                let destructuringPattern = parseDestructuringPattern(
                    &context,
                    .destructureToParameters,
                    .notExported,
                    &duplicateParameter,
                    &hasDestructuringPattern,
                    .DeclarationStatement,
                    0,
                    &facade
                )
                if hasError {
                    return false
                }
                parameter = context.createRestParameter(&facade, destructuringPattern, restParameterStart)
                if match(.comma) {
                    // Let's have a good error message for this common case.
                    return failed("Rest parameter should be the last parameter in a function declaration")
                }
                isRestParameter = true
            } else {
                parameter = parseDestructuringPattern(
                    &context,
                    .destructureToParameters,
                    .notExported,
                    &duplicateParameter,
                    &hasDestructuringPattern,
                    .DeclarationStatement,
                    0,
                    &facade
                )
            }
            if parameter.isNull {
                return failed("Cannot parse parameter pattern")
            }
            if !isRestParameter {
                defaultValue = parseDefaultValueForDestructuringPattern(&context, &facade)
                if !defaultValue.isNull {
                    hasDefaultParameterValues = true
                }
            }
            if hasError {
                return false
            }
            if duplicateParameter.index != 0 {
                let id = ErrorMessagePart.identifier(duplicateParameter)
                if hasDefaultParameterValues {
                    return semanticFailed(
                        message(.text("Duplicate parameter '"), id, .text("' not allowed in function with default parameter values"))
                    )
                }
                if hasDestructuringPattern {
                    return semanticFailed(
                        message(.text("Duplicate parameter '"), id, .text("' not allowed in function with destructuring parameters"))
                    )
                }
                if isRestParameter {
                    return semanticFailed(
                        message(.text("Duplicate parameter '"), id, .text("' not allowed in function with a rest parameter"))
                    )
                }
                if isArrowFunction {
                    return semanticFailed(message(.text("Duplicate parameter '"), id, .text("' not allowed in an arrow function")))
                }
                if isMethod {
                    return semanticFailed(message(.text("Duplicate parameter '"), id, .text("' not allowed in a method")))
                }
            }
            if isRestParameter || !defaultValue.isNull || hasDestructuringPattern {
                scopes[topScope].setHasNonSimpleParameterList()
            }
            context.appendParameter(&facade, list, parameter, defaultValue)
            if !isRestParameter {
                restParameterStart += 1
                if !hasDefaultParameterValues {
                    parameterCount += 1
                }
            }
        } while !isRestParameter && consume(.comma, [], &facade)

        return true
    }

    // MARK: Function body

    /// Parser.cpp:2360.
    mutating func parseFunctionBody<B: TreeBuilder, S: TreeBuilder>(
        _ context: inout B,
        _ syntaxChecker: inout S,
        _ startLocation: JSC.JSTokenLocation,
        _ functionStart: UInt32,
        _ functionNameStart: Int,
        _ parametersStart: Int,
        _ constructorKind: JSC.ConstructorKind,
        _ superBinding: JSC.SuperBinding,
        _ bodyType: FunctionBodyType,
        _ parameterCount: UInt32,
        _ facade: inout JSC.JSParseFacade
    ) -> B.FunctionBody {
        let savedParsingClassFieldInitializer = parserState.isParsingClassFieldInitializer
        parserState.isParsingClassFieldInitializer = bodyType != .standardFunctionBodyBlock && savedParsingClassFieldInitializer
        defer { parserState.isParsingClassFieldInitializer = savedParsingClassFieldInitializer }
        let savedClassFieldInitMasksAsync = parserState.classFieldInitMasksAsync
        parserState.classFieldInitMasksAsync = !JSC.isAsyncFunctionParseMode(parseMode) && savedClassFieldInitMasksAsync
        defer { parserState.classFieldInitMasksAsync = savedClassFieldInitMasksAsync }
        let savedAllowAwait = parserState.allowAwait
        parserState.allowAwait = true
        defer { parserState.allowAwait = savedAllowAwait }

        let isArrowFunctionBodyExpression = bodyType == .arrowFunctionBodyExpression
        if !isArrowFunctionBodyExpression {
            next([], &facade)
            if match(.closeBrace) {
                let functionSuperBinding = adjustSuperBindingForBaseConstructor(
                    constructorKind,
                    superBinding,
                    parseMode,
                    scopes[topScope].needsSuperBinding,
                    scopes[topScope].usesEval,
                    scopes[topScope].innerArrowFunctionFeatures
                )
                return context.createFunctionMetadata(
                    &facade,
                    startLocation,
                    tokenLocation,
                    functionStart,
                    Int32(truncatingIfNeeded: functionNameStart),
                    Int32(truncatingIfNeeded: parametersStart),
                    currentImplementationVisibility,
                    currentLexicallyScopedFeatures,
                    constructorKind,
                    functionSuperBinding,
                    parameterCount,
                    parseMode,
                    isArrowFunctionBodyExpression
                )
            }
        }

        let savedStatementDepth = statementDepth
        statementDepth = 0
        defer { statementDepth = savedStatementDepth }
        if bodyType == .arrowFunctionBodyExpression {
            if hasDebuggerParseData {
                if parseArrowFunctionSingleExpressionBodySourceElements(&context, &facade).isNull {
                    return fail("Cannot parse body of this arrow function")
                }
            } else if parseArrowFunctionSingleExpressionBodySourceElements(&syntaxChecker, &facade).isNull {
                return fail("Cannot parse body of this arrow function")
            }
        } else {
            let failure: ErrorMessage =
                bodyType == .standardFunctionBodyBlock ? "Cannot parse body of this function" : "Cannot parse body of this arrow function"
            if hasDebuggerParseData {
                if parseSourceElements(&context, .checkForStrictMode, &facade).isNull {
                    return fail(failure)
                }
            } else if parseSourceElements(&syntaxChecker, .checkForStrictMode, &facade).isNull {
                return fail(failure)
            }
        }
        let functionSuperBinding = adjustSuperBindingForBaseConstructor(
            constructorKind,
            superBinding,
            parseMode,
            scopes[topScope].needsSuperBinding,
            scopes[topScope].usesEval,
            scopes[topScope].innerArrowFunctionFeatures
        )
        var implementationVisibility = currentImplementationVisibility
        if JSC.isAsyncFunctionWrapperParseMode(parseMode) && scopes[topScope].usesAwait {
            if implementationVisibility.rawValue < JSC.ImplementationVisibility.Private.rawValue {
                implementationVisibility = .Private
            }
            scopes[topScope].setImplementationVisibility(implementationVisibility)
        }
        return context.createFunctionMetadata(
            &facade,
            startLocation,
            tokenLocation,
            functionStart,
            Int32(truncatingIfNeeded: functionNameStart),
            Int32(truncatingIfNeeded: parametersStart),
            implementationVisibility,
            currentLexicallyScopedFeatures,
            constructorKind,
            functionSuperBinding,
            parameterCount,
            parseMode,
            isArrowFunctionBodyExpression
        )
    }

    // MARK: Function parameters

    /// Parser.cpp:2474.
    mutating func parseFunctionParameters<B: TreeBuilder>(
        _ context: inout B,
        _ functionInfo: inout FunctionInfo<B>,
        _ facade: inout JSC.JSParseFacade
    ) -> B.FormalParameterList {
        let mode = parseMode
        precondition(mode != .ProgramMode && mode != .ModuleAnalyzeMode && mode != .ModuleEvaluateMode)
        let parameterList = context.createFormalParameterList(&facade)
        if mode == .ClassStaticBlockMode {
            return parameterList
        }
        let savedPhase = parserState.functionParsePhase
        parserState.functionParsePhase = .parameters
        defer { parserState.functionParsePhase = savedPhase }

        if mode == .ArrowFunctionMode || mode == .AsyncArrowFunctionMode {
            if !matchSpecIdentifier(&facade) && !match(.openParen) {
                if failDueToKeyword(token, "\(stringForFunctionMode(mode)) name", &facade) {
                    return .null
                }
                return fail("Expected an arrow function input parameter")
            }

            if consume(.openParen, [], &facade) {
                if match(.closeParen) {
                    functionInfo.parameterCount = 0
                } else {
                    if !parseFormalParameters(&context, parameterList, true, false, &functionInfo.parameterCount, &facade) {
                        return fail(message(.text("Cannot parse parameters for this "), .text(stringForFunctionMode(mode))))
                    }
                }
                if !consumeOrFail(.closeParen, "Expected a ')' or a ',' after a parameter declaration", &facade) {
                    return .null
                }
            } else {
                functionInfo.parameterCount = 1
                var duplicateParameter = JSC.JSParseIdentifier()
                var hasDestructuringPattern = false
                let parameter = parseDestructuringPattern(
                    &context,
                    .destructureToParameters,
                    .notExported,
                    &duplicateParameter,
                    &hasDestructuringPattern,
                    .DeclarationStatement,
                    0,
                    &facade
                )
                if parameter.isNull {
                    return fail("Cannot parse parameter pattern")
                }
                context.appendParameter(&facade, parameterList, parameter, .null)
            }
            return parameterList
        }

        if !consume(.openParen, [], &facade) {
            if failDueToKeyword(token, "\(stringForFunctionMode(mode)) name", &facade) {
                return .null
            }
            return fail(message(.text("Expected an opening '(' before a "), .text(stringForFunctionMode(mode)), .text("'s parameter list")))
        }

        if mode == .GetterMode {
            if !consumeOrFail(.closeParen, "getter functions must have no parameters", &facade) {
                return .null
            }
            functionInfo.parameterCount = 0
        } else if mode == .SetterMode {
            if match(.closeParen) {
                return fail("setter functions must have one parameter")
            }
            var duplicateParameter = JSC.JSParseIdentifier()
            var hasDestructuringPattern = false
            let parameter = parseDestructuringPattern(
                &context,
                .destructureToParameters,
                .notExported,
                &duplicateParameter,
                &hasDestructuringPattern,
                .DeclarationStatement,
                0,
                &facade
            )
            if parameter.isNull {
                return fail("setter functions must have one parameter")
            }
            let defaultValue = parseDefaultValueForDestructuringPattern(&context, &facade)
            if hasError {
                return .null
            }
            if !defaultValue.isNull || hasDestructuringPattern {
                if duplicateParameter.index != 0 {
                    return semanticFail(
                        message(
                            .text("Duplicate parameter '"),
                            .identifier(duplicateParameter),
                            .text("' not allowed in function with non-simple parameter list")
                        )
                    )
                }
                scopes[topScope].setHasNonSimpleParameterList()
            }
            context.appendParameter(&facade, parameterList, parameter, defaultValue)
            functionInfo.parameterCount = defaultValue.isNull ? 1 : 0
            if match(.comma) {
                return fail("setter functions must have one parameter")
            }
            if !consumeOrFail(.closeParen, "Expected a ')' after a parameter declaration", &facade) {
                return .null
            }
        } else {
            if match(.closeParen) {
                functionInfo.parameterCount = 0
            } else {
                if !parseFormalParameters(
                    &context,
                    parameterList,
                    false,
                    JSC.isMethodParseMode(mode),
                    &functionInfo.parameterCount,
                    &facade
                ) {
                    return fail(message(.text("Cannot parse parameters for this "), .text(stringForFunctionMode(mode))))
                }
            }
            if !consumeOrFail(.closeParen, "Expected a ')' or a ',' after a parameter declaration", &facade) {
                return .null
            }
        }

        return parameterList
    }
}

extension Parser {
    // MARK: Generator parameters

    /// Parser.cpp:2548.
    mutating func createGeneratorParameters<B: TreeBuilder>(
        _ context: inout B,
        _ parameterCount: inout UInt32,
        _ facade: inout JSC.JSParseFacade
    ) -> B.FormalParameterList {
        let parameters = context.createFormalParameterList(&facade)

        let location = tokenLocation
        let position = tokenStartPosition

        // @generator, @generatorState, @generatorValue, @generatorResumeMode and @generatorFrame.
        let names: [JSC.JSParseWellKnownName] = [
            .generatorPrivateName, .generatorStatePrivateName, .generatorValuePrivateName, .generatorResumeModePrivateName,
            .generatorFramePrivateName,
        ]
        for name in names {
            let ident = facade.wellKnownIdentifier(name)
            _ = declareParameter(ident, &facade)
            let binding = context.createBindingLocation(&facade, location, ident, position, position, .DeclarationStatement)
            context.appendParameter(&facade, parameters, binding, .null)
            parameterCount += 1
        }

        return parameters
    }

    // MARK: Function info

    // The tryLoadCachedFunction closure of parseFunctionInfo (Parser.cpp:2610): when the function cache knows the function,
    // the function is built from it, its scope is popped and the parser stands after the function. The caller has
    // popped nothing when this returns false.
    private mutating func tryLoadCachedFunction<B: TreeBuilder>(
        _ context: inout B,
        _ mode: JSC.SourceParseMode,
        _ functionScope: ScopeRef,
        _ functionStart: UInt32,
        _ functionNameStart: Int,
        _ parametersStart: Int,
        _ startLocation: JSC.JSTokenLocation,
        _ functionInfo: inout FunctionInfo<B>,
        _ facade: inout JSC.JSParseFacade
    ) -> Bool {
        if !modes.useSourceProviderCache {
            return false
        }
        if hasDebuggerParseData {
            return false
        }
        assert(parametersStart != -1)

        // If we know about this function already, we can use the cached info and skip the parser to the end of the function.
        guard B.canUseFunctionCache,
            let cachedInfo = findCachedFunctionInfo(functionScope, Int32(truncatingIfNeeded: parametersStart), &facade)
        else {
            return false
        }
        // If we're in a strict context, the cached function info must say it was strict too.
        assert(!strictMode || cachedInfo.lexicallyScopedFeatures & JSC.StrictModeLexicallyScopedFeature != 0)
        var endLocation = JSC.JSTokenLocation()

        let cachedConstructorKind = cachedInfo.constructorKind
        let cachedExpectedSuperBinding = cachedInfo.expectedSuperBinding

        endLocation.startOffset = cachedInfo.lastTokenStartOffset
        let functionBodyType: FunctionBodyType
        if mode == .ArrowFunctionMode || mode == .AsyncArrowFunctionMode {
            functionBodyType = cachedInfo.isBodyArrowExpression ? .arrowFunctionBodyExpression : .arrowFunctionBodyBlock
        } else {
            functionBodyType = .standardFunctionBodyBlock
        }

        let functionSuperBinding = adjustSuperBindingForBaseConstructor(
            cachedConstructorKind,
            cachedExpectedSuperBinding,
            mode,
            cachedInfo.needsSuperBinding,
            cachedInfo.usesEval,
            cachedInfo.innerArrowFunctionFeatures
        )

        functionInfo.body = context.createFunctionMetadata(
            &facade,
            startLocation,
            endLocation,
            functionStart,
            Int32(truncatingIfNeeded: functionNameStart),
            Int32(truncatingIfNeeded: parametersStart),
            cachedInfo.implementationVisibility,
            cachedInfo.lexicallyScopedFeatures,
            cachedConstructorKind,
            functionSuperBinding,
            cachedInfo.parameterCount,
            mode,
            functionBodyType == .arrowFunctionBodyExpression
        )
        functionInfo.endOffset = cachedInfo.endFunctionOffset
        functionInfo.parameterCount = cachedInfo.parameterCount

        withScope(functionScope) { $0.restoreFromSourceProviderCache(cachedInfo) }
        _ = popScope(functionScope, shouldTrackClosedVariables: B.needsFreeVariableInfo, takeContainers: false, &facade)

        // m_token = cachedInfo->endFunctionToken(): a token of the cached type between the cached offsets.
        token = Token()
        token.type = TokenType(rawValue: cachedInfo.tokenType.rawValue)
        token.startPosition.offset = Int32(bitPattern: cachedInfo.lastTokenStartOffset)
        token.endPosition.offset = Int32(bitPattern: cachedInfo.lastTokenEndOffset)

        lexer.setOffset(Int(token.endPosition.offset))

        switch functionBodyType {
        case .arrowFunctionBodyExpression:
            next([], &facade)
            context.setEndOffset(&facade, functionInfo.body, Int32(truncatingIfNeeded: lexer.currentOffset))
        case .arrowFunctionBodyBlock, .standardFunctionBodyBlock:
            context.setEndOffset(&facade, functionInfo.body, Int32(truncatingIfNeeded: lexer.currentOffset))
            next([], &facade)
        }
        return true
    }

    /// Parser.cpp:2577.
    mutating func parseFunctionInfo<B: TreeBuilder>(
        _ context: inout B,
        _ requirements: FunctionNameRequirements,
        _ nameIsInContainingScope: Bool,
        _ constructorKind: JSC.ConstructorKind,
        _ expectedSuperBinding: JSC.SuperBinding,
        _ functionStart: UInt32,
        _ functionInfo: inout FunctionInfo<B>,
        _ functionDefinitionType: FunctionDefinitionType,
        _ functionConstructorParametersEndPosition: Int? = nil,
        _ facade: inout JSC.JSParseFacade
    ) -> Bool {
        let mode = parseMode
        precondition(JSC.isFunctionParseMode(mode))

        let parentScope = current

        let functionNameIsAwait = isPossiblyEscapedAwait(token, &facade)
        let disallowedAwaitFunctionNameReason: Swift.String? =
            functionNameIsAwait && !canUseIdentifierAwait ? disallowedIdentifierAwaitReason() : nil

        // AutoPopScope: the scope is popped on every way out that has not popped it.
        let functionScope = pushScope(&facade)
        var functionScopePopped = false
        defer {
            if !functionScopePopped {
                _ = popScope(functionScope, shouldTrackClosedVariables: false, takeContainers: false, &facade)
            }
        }

        withScope(functionScope) {
            $0.setSourceParseMode(mode)
        }
        resetImplementationVisibilityIfNeeded()

        withScope(functionScope) {
            $0.expectedSuperBinding = expectedSuperBinding
            $0.constructorKind = constructorKind
        }

        let savedFunctionParsePhase = parserState.functionParsePhase
        parserState.functionParsePhase = .body
        defer { parserState.functionParsePhase = savedFunctionParsePhase }
        let functionNameStart = Int(token.startPosition.offset)
        let lastFunctionName = parserState.lastFunctionName
        parserState.lastFunctionName = JSC.JSParseIdentifier()
        var parametersStart = -1
        var startLocation = JSC.JSTokenLocation()
        let functionBodyType: FunctionBodyType

        var syntaxChecker = B.makeChecker()

        var oldState = ParserState()
        if mode == .ArrowFunctionMode || mode == .AsyncArrowFunctionMode {
            startLocation = tokenLocation

            parametersStart = Int(token.startPosition.offset)
            functionInfo.startOffset = UInt32(truncatingIfNeeded: parametersStart)

            if tryLoadCachedFunction(
                &context,
                mode,
                functionScope,
                functionStart,
                functionNameStart,
                parametersStart,
                startLocation,
                &functionInfo,
                &facade
            ) {
                functionScopePopped = true
                return true
            }

            parserState.lastFunctionName = lastFunctionName
            oldState = saveParserStateForFunction(&context, &facade)
            do {
                // Parse formal parameters with [+Yield] parameterization, in order to ban YieldExpressions
                // in ArrowFormalParameters, per ES6 #sec-arrow-function-definitions-static-semantics-early-errors.
                let parentIsGeneratorFunction = scopes[parentScope.index].isGeneratorFunction
                let savedIsGeneratorFunction = withScope(functionScope) { $0.exchangeIsGeneratorFunction(parentIsGeneratorFunction) }
                defer { withScope(functionScope) { _ = $0.exchangeIsGeneratorFunction(savedIsGeneratorFunction) } }
                let savedAllowAwait = parserState.allowAwait
                parserState.allowAwait = !scopes[parentScope.index].isAsyncFunction && !JSC.isAsyncFunctionParseMode(mode)
                defer { parserState.allowAwait = savedAllowAwait }
                var checkerInfo = FunctionInfo<B.Checker>()
                checkerInfo.parameterCount = functionInfo.parameterCount
                _ = parseFunctionParameters(&syntaxChecker, &checkerInfo, &facade)
                functionInfo.parameterCount = checkerInfo.parameterCount
                if hasError {
                    return false
                }
            }

            if !match(.arrowFunction) {
                return failed("Expected a '=>' after arrow function parameter declaration")
            }

            if lexer.hasLineTerminatorBeforeToken {
                return failedDueToUnexpectedToken()
            }

            assert(constructorKind == .None)

            // Check if arrow body start with {. If it true it mean that arrow function is Fat arrow function
            // and we need use common approach to parse function body
            next([], &facade)
            functionBodyType = match(.openBrace) ? .arrowFunctionBodyBlock : .arrowFunctionBodyExpression
        } else {
            // http://ecma-international.org/ecma-262/6.0/#sec-function-definitions
            // The name of FunctionExpression and AsyncFunctionExpression can accept "yield" even in the context of generator.
            var canUseYield = !strictMode
            if !(functionDefinitionType == .expression && (mode == .NormalFunctionMode || mode == .AsyncFunctionMode)) {
                canUseYield = canUseYield && !scopes[parentScope.index].isGeneratorFunction
            }

            if requirements != .unnamed {
                assert(
                    !(requirements == .none && functionInfo.name.index == 0),
                    "When specifying FunctionNameRequirements::None, we need to initialize functionInfo.name with the default value in the caller side."
                )
                if matchSpecIdentifier(canUseYield, functionNameIsAwait, &facade) {
                    functionInfo.name = token.data.ident
                    parserState.lastFunctionName = functionInfo.name
                    if let reason = disallowedAwaitFunctionNameReason {
                        if functionDefinitionType == .declaration || JSC.isAsyncFunctionOrAsyncGeneratorWrapperParseMode(mode) {
                            return semanticFailed(message(.text("Cannot declare function named 'await' "), .text(reason)))
                        }
                    } else if JSC.isAsyncFunctionOrAsyncGeneratorWrapperParseMode(mode) && match(.awaitKeyword)
                        && functionDefinitionType == .expression
                    {
                        return semanticFailed(
                            message(.text("Cannot declare "), .text(stringForFunctionMode(mode)), .text(" named 'await'"))
                        )
                    } else if JSC.isGeneratorOrAsyncGeneratorWrapperParseMode(mode) && match(.yieldKeyword)
                        && functionDefinitionType == .expression
                    {
                        return semanticFailed(
                            message(.text("Cannot declare "), .text(stringForFunctionMode(mode)), .text(" named 'yield'"))
                        )
                    }
                    next([], &facade)
                    if !nameIsInContainingScope {
                        let declarationResult = scopes[functionScope.index].declareCallee(functionInfo.name, &facade)
                        if declarationResult.contains(.invalidStrictMode) && strictMode {
                            return semanticFailed(
                                message(
                                    .text("'"),
                                    .identifier(functionInfo.name),
                                    .text("' is not a valid "),
                                    .text(stringForFunctionMode(mode)),
                                    .text(" name in strict mode")
                                )
                            )
                        }
                    }
                } else if requirements == .named {
                    if match(.openParen) {
                        if mode == .NormalFunctionMode {
                            return semanticFailed("Function statements must have a name")
                        }
                        if mode == .AsyncFunctionMode {
                            return semanticFailed("Async function statements must have a name")
                        }
                    }
                    if failDueToKeyword(token, "\(stringForFunctionMode(mode)) name", &facade) {
                        return false
                    }
                    return failedDueToUnexpectedToken()
                }
                assert(functionInfo.name.index != 0)
            }

            startLocation = tokenLocation

            parametersStart = Int(token.startPosition.offset)
            functionInfo.startOffset = UInt32(truncatingIfNeeded: parametersStart)

            if tryLoadCachedFunction(
                &context,
                mode,
                functionScope,
                functionStart,
                functionNameStart,
                parametersStart,
                startLocation,
                &functionInfo,
                &facade
            ) {
                functionScopePopped = true
                return true
            }

            parserState.lastFunctionName = lastFunctionName
            oldState = saveParserStateForFunction(&context, &facade)
            do {
                let savedAllowAwait = parserState.allowAwait
                parserState.allowAwait = !JSC.isAsyncFunctionParseMode(mode)
                defer { parserState.allowAwait = savedAllowAwait }
                var checkerInfo = FunctionInfo<B.Checker>()
                checkerInfo.parameterCount = functionInfo.parameterCount
                _ = parseFunctionParameters(&syntaxChecker, &checkerInfo, &facade)
                functionInfo.parameterCount = checkerInfo.parameterCount
                if hasError {
                    return false
                }
            }

            if !match(.openBrace) {
                return failed(
                    message(.text("Expected an opening '{' at the start of a "), .text(stringForFunctionMode(mode)), .text(" body"))
                )
            }

            // If the code is invoked from function constructor, we need to ensure that parameters are only composed by the string offered as parameters.
            if let endPosition = functionConstructorParametersEndPosition {
                if Int(lastTokenEndPosition.offset) != endPosition {
                    return semanticFailed("Parameters should match arguments offered as parameters in Function constructor")
                }
            }

            // BytecodeGenerator emits code to throw TypeError when a class constructor is "call"ed.
            // Set ConstructorKind to None for non-constructor methods of classes.

            functionBodyType = .standardFunctionBodyBlock
        }

        // Parameter expressions cannot see the body's declarations, which live in a separate environment
        // (https://tc39.es/ecma262/#sec-functiondeclarationinstantiation). The parameters and the body
        // share this Scope, so the parameter list's free variables must reach the parent before the
        // body's declarations hide them, as they would hide x in `function f(a = x) { var x; }`.
        // The facade collects them (the used variables that the scope has not declared as a parameter) and keeps them
        // with the scope for the cache item.
        let functionStorage = scopes[scopeIndex(functionScope)].storage
        facade.collectNonLocalCapturesFromParameterExpressions(functionStorage)
        if facade.hasNonLocalCapturesFromParameterExpressions(functionStorage) {
            collectFreeVariablesFromNestedScope(into: parentScope, from: functionScope, B.needsFreeVariableInfo, &facade)
        }

        var implementationVisibility = currentImplementationVisibility
        if JSC.isGeneratorOrAsyncFunctionWrapperParseMode(mode) {
            let generatorBodyScope = pushScope(&facade)
            var generatorBodyScopePopped = false
            defer {
                if !generatorBodyScopePopped {
                    _ = popScope(generatorBodyScope, shouldTrackClosedVariables: false, takeContainers: false, &facade)
                }
            }
            let innerParseMode =
                JSC.isAsyncFunctionOrAsyncGeneratorWrapperParseMode(mode) ? getAsyncFunctionBodyParseMode(mode) : .GeneratorBodyMode

            withScope(generatorBodyScope) {
                $0.setSourceParseMode(innerParseMode)
            }
            resetImplementationVisibilityIfNeeded()

            withScope(generatorBodyScope) {
                $0.constructorKind = .None
                $0.expectedSuperBinding = expectedSuperBinding
            }

            // Disallow 'use strict' directives in the implicit inner function if
            // needed.
            if scopes[functionScope.index].hasNonSimpleParameterList {
                withScope(generatorBodyScope) { $0.setHasNonSimpleParameterList() }
            }

            functionInfo.body = parseFunctionBody(
                &context,
                &syntaxChecker,
                startLocation,
                functionStart,
                functionNameStart,
                parametersStart,
                constructorKind,
                expectedSuperBinding,
                functionBodyType,
                functionInfo.parameterCount,
                &facade
            )

            // When a generator has a "use strict" directive, a generator function wrapping it should be strict mode.
            if scopes[generatorBodyScope.index].strictMode {
                withScope(functionScope) { $0.setStrictMode() }
            }

            implementationVisibility = scopes[generatorBodyScope.index].implementationVisibility
            _ = popScope(generatorBodyScope, shouldTrackClosedVariables: B.needsFreeVariableInfo, takeContainers: false, &facade)
            generatorBodyScopePopped = true
        } else {
            functionInfo.body = parseFunctionBody(
                &context,
                &syntaxChecker,
                startLocation,
                functionStart,
                functionNameStart,
                parametersStart,
                constructorKind,
                expectedSuperBinding,
                functionBodyType,
                functionInfo.parameterCount,
                &facade
            )
        }

        restoreParserStateForFunction(&context, oldState, &facade)
        if functionInfo.body.isNull {
            return failed(message(.text("Cannot parse the body of this "), .text(stringForFunctionMode(mode))))
        }
        context.setEndOffset(&facade, functionInfo.body, Int32(truncatingIfNeeded: lexer.currentOffset))
        if scopes[functionScope.index].strictMode && requirements != .unnamed {
            assert(functionInfo.name.index != 0)
            precondition(
                mode == .NormalFunctionMode || mode == .MethodMode || mode == .ArrowFunctionMode || mode == .GeneratorBodyMode
                    || mode == .GeneratorWrapperFunctionMode || mode == .ClassStaticBlockMode
                    || JSC.isAsyncFunctionOrAsyncGeneratorWrapperParseMode(mode)
            )
            if functionInfo.name.matches(.arguments, &facade) || functionInfo.name.matches(.eval, &facade)
                || functionInfo.name.isStrictModeReservedWord(&facade)
            {
                return failNotValidStrictFunctionName(functionInfo.name)
            }
        }

        var location = token.location
        functionInfo.endOffset = UInt32(bitPattern: token.startPosition.offset)

        if functionBodyType == .arrowFunctionBodyExpression {
            location = lastTokenLocation
            functionInfo.endOffset = location.endOffset
        } else {
            recordFunctionEntryLocation(textPosition(Int(startLocation.startOffset)), &facade)
            recordFunctionLeaveLocation(textPosition(Int(location.startOffset)), &facade)
        }

        // Cache the tokenizer state and the function scope the first time the function is parsed.
        // Any future reparsing can then skip the function.
        // For arrow function is 8 = x=>x + 4 symbols;
        // For ordinary function is 16  = function(){} + 4 symbols
        let minimumSourceLengthToCache = functionBodyType == .standardFunctionBodyBlock ? 16 : 8
        var recordCache = false
        let sourceLength = Int(functionInfo.endOffset) - Int(functionInfo.startOffset)
        var parameters = JSC.JSParseCachedFunction()
        var hasPrecomputedFreeVariables = false
        if B.canUseFunctionCache && hasFunctionCache && sourceLength > minimumSourceLengthToCache {
            parameters.endFunctionOffset = functionInfo.endOffset
            parameters.lastTokenStartOffset = location.startOffset
            parameters.lastTokenEndOffset = location.endOffset
            parameters.parameterCount = functionInfo.parameterCount
            parameters.constructorKind = constructorKind
            parameters.expectedSuperBinding = expectedSuperBinding
            parameters.implementationVisibility = implementationVisibility
            if functionBodyType == .arrowFunctionBodyExpression {
                parameters.isBodyArrowExpression = true
                parameters.tokenType = token.type.cxxValue
            }
            scopes[scopeIndex(functionScope)].fillParametersForSourceProviderCache(&parameters)
            hasPrecomputedFreeVariables = true
            facade.recordCachedFunction(scopes[scopeIndex(functionScope)].storage, parameters)
            recordCache = true
        }

        let functionScopeWasStrictMode = scopes[functionScope.index].strictMode

        _ = popScope(
            functionScope,
            shouldTrackClosedVariables: B.needsFreeVariableInfo,
            takeContainers: false,
            hasPrecomputedFreeVariables: hasPrecomputedFreeVariables,
            &facade
        )
        functionScopePopped = true

        if functionBodyType != .arrowFunctionBodyExpression {
            // The message is made only on failure: stringForFunctionMode has no name for a static block's mode.
            if !consume(.closeBrace, [], &facade) {
                logTokenError(message(.text("Expected a closing '}' after a "), .text(stringForFunctionMode(mode)), .text(" body")))
                return false
            }
        } else {
            // We need to lex the last token again because the last token is lexed under the different context because of the following possibilities.
            // 1. which may have different strict mode.
            // 2. which may not build strings for tokens.
            // But (1) is not possible because we do not recognize the string literal in ArrowFunctionBodyExpression as directive and this is correct in terms of the spec (`value => "use strict"`).
            // So we only check TreeBuilder's type here.
            assert(functionScopeWasStrictMode == strictMode)
            if B.createsAST {
                lexCurrentTokenAgainUnderCurrentContext(&context, &facade)
            }
        }

        if recordCache {
            facade.addRecordedCachedFunction(Int32(truncatingIfNeeded: functionInfo.startOffset))
        }

        return true
    }
}

extension Parser {
    // MARK: Function and class declarations

    /// Parser.cpp:2892.
    mutating func parseFunctionDeclaration<B: TreeBuilder>(
        _ context: inout B,
        _ declarationType: FunctionDeclarationType = .declaration,
        _ exportType: ExportType = .notExported,
        _ declarationDefaultContext: DeclarationDefaultContext = .standard,
        _ functionConstructorParametersEndPosition: Int? = nil,
        _ facade: inout JSC.JSParseFacade
    ) -> B.Statement {
        assert(match(.functionKeyword))
        let location = tokenLocation
        let functionStart = tokenStart
        next([], &facade)
        var newParseMode = JSC.SourceParseMode.NormalFunctionMode
        if match(.times) {
            if declarationType == .statement {
                return fail("Cannot use generator function declaration in single-statement context")
            }
            next([], &facade)
            newParseMode = .GeneratorWrapperFunctionMode
        }
        let savedParseMode = parseMode
        parseMode = newParseMode
        defer { parseMode = savedParseMode }

        var functionInfo = FunctionInfo<B>()
        var requirements = FunctionNameRequirements.named
        if declarationDefaultContext == .exportDefault {
            // Under the "export default" context, function declaration does not require the function name. In this case,
            // we use "*default*" as this function declaration's name.
            requirements = .none
            functionInfo.name = facade.wellKnownIdentifier(.starDefaultPrivateName)
        }

        if !parseFunctionInfo(
            &context,
            requirements,
            true,
            .None,
            .NotNeeded,
            functionStart,
            &functionInfo,
            .declaration,
            functionConstructorParametersEndPosition,
            &facade
        ) {
            return fail("Cannot parse this function")
        }
        assert(functionInfo.name.index != 0)

        let functionDeclaration = declareFunction(functionInfo.name, &facade)
        let declarationResult = functionDeclaration.result
        if declarationResult.contains(.invalidStrictMode) && strictMode {
            return semanticFail(
                message(.text("Cannot declare a function named '"), .identifier(functionInfo.name), .text("' in strict mode"))
            )
        }
        if declarationResult.contains(.invalidDuplicateDeclaration) {
            return semanticFail(
                message(
                    .text("Cannot declare a function that shadows a let/const/class/function variable '"),
                    .identifier(functionInfo.name),
                    .text("'")
                )
            )
        }
        if exportType == .exported {
            assert(declarationDefaultContext != .exportDefault, "Export default case will export the name and binding in the caller.")
            if !exportName(functionInfo.name, &facade) {
                return semanticFail(
                    message(.text("Cannot export a duplicate function name: '"), .identifier(functionInfo.name), .text("'"))
                )
            }
            facade.moduleExportBinding(functionInfo.name)
        }

        let result = context.createFuncDeclStatement(&facade, location, functionInfo)
        if B.createsAST {
            // getMetadata(functionInfo): the AST builder's body is the function metadata node.
            // swift-format-ignore: NeverForceUnwrap
            let metadata = functionInfo.body as! JSC.JSParseNode
            scopes[functionDeclaration.scope.index].appendFunction(metadata, &facade)
            let isSloppyModeHoistingCandidate = statementDepth != 1 && !strictMode && parseMode == .NormalFunctionMode
            if isSloppyModeHoistingCandidate {
                // Functions declared inside a function inside a nested block scope in sloppy mode are subject to this
                // rule defined inside Annex B.3.2 in the ECMA-262 spec: the function is created as a local block scoped
                // variable, and assigned to a "var" variable when the block is evaluated, only if declaring such a "var"
                // would not be a syntax error and there is no parameter with the same name.
                scopes[functionDeclaration.scope.index]
                    .addSloppyModeFunctionHoistingCandidate(
                        metadata,
                        needsDuplicateDeclarationCheck: false,
                        &facade
                    )
            }
        }
        return result
    }

    /// Parser.cpp:2967.
    ///
    /// Out of line: inlined, its locals sit in parseStatementListItem's frame on every statement.
    @inline(never)
    mutating func parseAsyncFunctionDeclaration<B: TreeBuilder>(
        _ context: inout B,
        _ functionStart: UInt32,
        _ exportType: ExportType = .notExported,
        _ declarationDefaultContext: DeclarationDefaultContext = .standard,
        _ functionConstructorParametersEndPosition: Int? = nil,
        _ facade: inout JSC.JSParseFacade
    ) -> B.Statement {
        assert(match(.functionKeyword))
        let location = tokenLocation
        next([], &facade)
        var functionInfo = FunctionInfo<B>()
        var newParseMode = JSC.SourceParseMode.AsyncFunctionMode
        if consume(.times, [], &facade) {
            newParseMode = .AsyncGeneratorWrapperFunctionMode
        }
        let savedParseMode = parseMode
        parseMode = newParseMode
        defer { parseMode = savedParseMode }

        var requirements = FunctionNameRequirements.named
        if declarationDefaultContext == .exportDefault {
            // Under the "export default" context, function declaration does not require the function name. In this case,
            // we use "*default*" as this function declaration's name.
            requirements = .none
            functionInfo.name = facade.wellKnownIdentifier(.starDefaultPrivateName)
        }

        if !parseFunctionInfo(
            &context,
            requirements,
            true,
            .None,
            .NotNeeded,
            functionStart,
            &functionInfo,
            .declaration,
            functionConstructorParametersEndPosition,
            &facade
        ) {
            return fail("Cannot parse this async function")
        }
        if functionInfo.name.index == 0 {
            return fail("Async function statements must have a name")
        }

        let functionDeclaration = declareFunction(functionInfo.name, &facade)
        let declarationResult = functionDeclaration.result
        if declarationResult.contains(.invalidStrictMode) && strictMode {
            return semanticFail(
                message(.text("Cannot declare an async function named '"), .identifier(functionInfo.name), .text("' in strict mode"))
            )
        }
        if declarationResult.contains(.invalidDuplicateDeclaration) {
            return semanticFail(
                message(
                    .text("Cannot declare an async function that shadows a let/const/class/function variable '"),
                    .identifier(functionInfo.name),
                    .text("'")
                )
            )
        }
        if exportType == .exported {
            if !exportName(functionInfo.name, &facade) {
                return semanticFail(
                    message(.text("Cannot export a duplicate function name: '"), .identifier(functionInfo.name), .text("'"))
                )
            }
            facade.moduleExportBinding(functionInfo.name)
        }

        let result = context.createFuncDeclStatement(&facade, location, functionInfo)
        if B.createsAST {
            // swift-format-ignore: NeverForceUnwrap
            scopes[functionDeclaration.scope.index].appendFunction(functionInfo.body as! JSC.JSParseNode, &facade)
        }
        return result
    }

    /// Parser.cpp:3023.
    mutating func parseClassDeclaration<B: TreeBuilder>(
        _ context: inout B,
        _ exportType: ExportType = .notExported,
        _ declarationDefaultContext: DeclarationDefaultContext = .standard,
        _ facade: inout JSC.JSParseFacade
    ) -> B.Statement {
        assert(match(.classKeyword))
        let location = tokenLocation
        let classStart = tokenStartPosition

        var info = ClassInfo<B>()
        var requirements = FunctionNameRequirements.named
        if declarationDefaultContext == .exportDefault {
            // Under the "export default" context, class declaration does not require the class name. In this case,
            // we use "*default*" as this class declaration's name.
            requirements = .none
            info.className = facade.wellKnownIdentifier(.starDefaultPrivateName)
        }

        let classExpr = parseClass(&context, requirements, &info, &facade)
        if classExpr.isNull {
            return fail("Failed to parse class")
        }
        assert(info.className.index != 0)

        let declarationResult = declareVariable(info.className, .letDeclaration, .notImported, &facade)
        if declarationResult.contains(.invalidDuplicateDeclaration) {
            return semanticFail(message(.text("Cannot declare a class twice: '"), .identifier(info.className), .text("'")))
        }
        if exportType == .exported {
            assert(declarationDefaultContext != .exportDefault, "Export default case will export the name and binding in the caller.")
            if !exportName(info.className, &facade) {
                return semanticFail(message(.text("Cannot export a duplicate class name: '"), .identifier(info.className), .text("'")))
            }
            facade.moduleExportBinding(info.className)
        }

        let classEnd = lastTokenEndPosition

        return context.createClassDeclStatement(&facade, location, classExpr, classStart, classEnd)
    }

    // MARK: Class

    /// Parser.cpp:3069.
    mutating func parseClass<B: TreeBuilder>(
        _ context: inout B,
        _ requirements: FunctionNameRequirements,
        _ info: inout ClassInfo<B>,
        _ facade: inout JSC.JSParseFacade
    ) -> B.ClassExpression {
        assert(match(.classKeyword))
        let start = tokenStartPosition
        let location = tokenLocation
        info.startOffset = location.startOffset

        // We have a subtle problem here. Class heritage evaluation should find class declaration's constructor name, but
        // should not find private name evaluation. We need to create two scopes here since private name lookup will
        // traverse scope at linking time in CodeBlock. This classHeadScope is similar to functionScope in
        // FunctionExpression with name.
        let classHeadScope = pushScope(&facade)
        var classHeadScopePopped = false
        defer {
            if !classHeadScopePopped {
                _ = popScope(classHeadScope, shouldTrackClosedVariables: false, takeContainers: false, &facade)
            }
        }
        withScope(classHeadScope) {
            $0.setIsLexicalScope()
            $0.preventVarDeclarations()
            $0.setStrictMode()
        }
        next([], &facade)
        if scopes[topScope].isStaticBlock && match(.awaitKeyword) {
            return semanticFail("Cannot use 'await' as a class name within static block")
        }

        assert(requirements != .unnamed, "Currently, there is no caller that uses FunctionNameRequirements::Unnamed for class syntax.")
        assert(
            !(requirements == .none && info.className.index == 0),
            "When specifying FunctionNameRequirements::None, we need to initialize info.className with the default value in the caller side."
        )
        if match(.identifier) || isAllowedIdentifierAwait(token, &facade) {
            info.className = token.data.ident
            next([], &facade)
            let className = info.className
            let declarationResult = withScope(classHeadScope) { $0.declareLexicalVariable(className, isConstant: true, &facade) }
            if declarationResult.contains(.invalidStrictMode) {
                return fail(message(.text("'"), .identifier(info.className), .text("' is not a valid class name")))
            }
        } else if requirements == .named {
            if match(.openBrace) {
                return semanticFail("Class statements must have a name")
            }
            if failDueToKeyword(token, "class name", &facade) {
                return .null
            }
            return failDueToUnexpectedToken()
        }
        assert(info.className.index != 0)

        var divot = start
        var parentClass = B.Expression.null
        if consume(.extendsKeyword, [], &facade) {
            divot = tokenStartPosition
            parentClass = parseMemberExpression(&context, &facade)
            if parentClass.isNull {
                return fail("Cannot parse the parent class name")
            }
        }
        let constructorKind: JSC.ConstructorKind = parentClass.isNull ? .Base : .Extends

        let classHeadEnd = lastTokenEndPosition
        if !consumeOrFail(.openBrace, "Expected opening '{' at the start of a class body", &facade) {
            return .null
        }

        let classScope = pushScope(&facade)
        var classScopePopped = false
        defer {
            if !classScopePopped {
                _ = popScope(classScope, shouldTrackClosedVariables: false, takeContainers: false, &facade)
            }
        }
        withScope(classScope) {
            $0.setIsLexicalScope()
            $0.preventVarDeclarations()
            $0.setStrictMode()
            $0.setIsClassScope()
        }

        var declaresPrivateMethod = false
        var declaresPrivateAccessor = false
        var declaresStaticPrivateMethod = false
        var declaresStaticPrivateAccessor = false

        var constructor = B.Expression.null
        var classElements = B.PropertyList.null
        var classElementsTail = B.PropertyList.null
        var nextInstanceComputedFieldID: UInt32 = 0
        var nextStaticComputedFieldID: UInt32 = 0
        while !match(.closeBrace) {
            if consume(.semicolon, [], &facade) {
                continue
            }

            let methodLocation = tokenLocation
            var functionStart = tokenStart

            // For backwards compatibility, "static" is a non-reserved keyword in non-strict mode.
            var tag = JSC.ClassElementTag.Instance
            var newParseMode = JSC.SourceParseMode.MethodMode
            var type = PropertyType(rawValue: JSC.PropertyNode.Constant.rawValue)
            if match(.reservedIfStrict) && token.data.ident.matches(.staticKeyword, &facade) {
                let savePoint = createSavePoint(&context, &facade)
                next([], &facade)
                if match(.openParen) || match(.semicolon) || match(.equal) {
                    // Reparse "static()" as a method or "static" as a class field.
                    restoreSavePoint(&context, savePoint, &facade)
                } else {
                    tag = .Static
                    functionStart = tokenStart
                    if match(.openBrace) {
                        newParseMode = .ClassStaticBlockMode
                    }
                }
            }

            // FIXME: Figure out a way to share more code with parseProperty.
            var ident = facade.wellKnownIdentifier(.nullIdentifier)
            var computedPropertyName = B.Expression.null
            var isGetter = false
            var isSetter = false
            if consume(.times, [], &facade) {
                newParseMode = .GeneratorWrapperMethodMode
            }

            parseMethod: while true {
                switch token.type {
                case .string:
                    ident = token.data.ident
                    next([], &facade)
                case .bigInt:
                    ident = facade.makeBigIntDecimalIdentifier(token.data.ident, token.data.radix)
                    if ident.index == 0 {
                        return fail("Cannot parse big int property name")
                    }
                    next([], &facade)
                case .escapedKeyword, .identifier, .awaitKeyword:
                    if token.type != .awaitKeyword, token.data.ident.matches(.async, &facade), !token.data.escaped {
                        if !JSC.isGeneratorMethodParseMode(newParseMode) && !JSC.isAsyncMethodParseMode(newParseMode) {
                            next([], &facade)
                            // We match SEMICOLON as a special case for a field called 'async' without initializer.
                            if match(.openParen) || match(.colon) || match(.semicolon) || match(.equal)
                                || lexer.hasLineTerminatorBeforeToken
                            {
                                ident = facade.wellKnownIdentifier(.async)
                                break
                            }
                            if consume(.times, [], &facade) {
                                newParseMode = .AsyncGeneratorWrapperMethodMode
                            } else {
                                newParseMode = .AsyncMethodMode
                            }
                            continue parseMethod
                        }
                    }
                    ident = token.data.ident
                    let escaped = token.data.escaped
                    next([], &facade)
                    if newParseMode == .MethodMode && !escaped
                        && (matchIdentifierOrKeyword() || match(.string) || match(.double) || match(.integer) || match(.bigInt)
                            || match(.openBracket) || match(.privateName))
                    {
                        isGetter = ident.matches(.get, &facade)
                        isSetter = ident.matches(.set, &facade)
                    }
                case .double, .integer:
                    ident = facade.makeNumericIdentifier(token.data.doubleValue)
                    next([], &facade)
                case .openBracket:
                    next([], &facade)
                    if scopes[topScope].isStaticBlock && match(.identifier) && isArgumentsIdentifier(&facade) {
                        return semanticFail("Cannot use 'arguments' as an identifier in static block")
                    }
                    computedPropertyName = parseAssignmentExpression(&context, &facade)
                    type = orType(type, JSC.PropertyNode.Computed)
                    if computedPropertyName.isNull {
                        return fail("Cannot parse computed property name")
                    }
                    if !handleProductionOrFail(.closeBracket, "]", "end", "computed property name", &facade) {
                        return .null
                    }
                case .privateName:
                    ident = token.data.ident
                    if isGetter || isSetter {
                        return fail("Cannot parse class method with private name")
                    }
                    next([], &facade)
                    if match(.openParen) {
                        if scopes[classScope.index].declarePrivateMethod(ident, tag, &facade).contains(.invalidDuplicateDeclaration) {
                            return semanticFail("Cannot declare private method twice")
                        }
                        if ident.matches(.constructorPrivateField, &facade) {
                            return semanticFail("Cannot declare a private method named '#constructor'")
                        }

                        if tag == .Static {
                            declaresStaticPrivateMethod = true
                        } else {
                            declaresPrivateMethod = true
                        }

                        type = orType(type, JSC.PropertyNode.PrivateMethod)
                        break
                    }

                    if match(.openParen) {
                        return fail("Cannot parse class method with private name")
                    }
                    if scopes[classScope.index].declarePrivateField(ident, &facade).contains(.invalidDuplicateDeclaration) {
                        return semanticFail("Cannot declare private field twice")
                    }
                    type = orType(type, JSC.PropertyNode.PrivateField)
                case .openBrace:
                    if newParseMode != .ClassStaticBlockMode {
                        return fail("Cannot parse static block without 'static'")
                    }
                    type = orType(type, JSC.PropertyNode.Block)
                default:
                    if token.type.rawValue & TokenType.keywordFlag != 0 {
                        // namedKeyword
                        ident = token.data.ident
                        next([], &facade)
                        break
                    }
                    return failDueToUnexpectedToken()
                }
                break
            }

            var property = B.Property.null
            if isGetter || isSetter {
                if match(.privateName) {
                    ident = token.data.ident

                    let declarationResult =
                        isSetter
                        ? scopes[classScope.index].declarePrivateSetter(ident, tag, &facade)
                        : scopes[classScope.index].declarePrivateGetter(ident, tag, &facade)
                    if declarationResult.contains(.invalidDuplicateDeclaration) {
                        return semanticFail("Declared private setter with an already used name")
                    }
                    if tag == .Static {
                        if declarationResult.contains(.invalidPrivateStaticNonStatic) {
                            return semanticFail(
                                message(
                                    .text("Cannot declare a private static "),
                                    .text(isSetter ? "setter" : "getter"),
                                    .text(" if there is a non-static private "),
                                    .text(isSetter ? "getter" : "setter"),
                                    .text(" with used name")
                                )
                            )
                        }
                        declaresStaticPrivateAccessor = true
                    } else {
                        if declarationResult.contains(.invalidPrivateStaticNonStatic) {
                            return semanticFail(
                                message(
                                    .text("Cannot declare a private non-static "),
                                    .text(isSetter ? "setter" : "getter"),
                                    .text(" if there is a static private "),
                                    .text(isSetter ? "getter" : "setter"),
                                    .text(" with used name")
                                )
                            )
                        }
                        declaresPrivateAccessor = true
                    }

                    if isSetter {
                        type = orType(type, JSC.PropertyNode.PrivateSetter)
                    } else {
                        type = orType(type, JSC.PropertyNode.PrivateGetter)
                    }
                } else {
                    type = PropertyType(rawValue: type.rawValue & ~JSC.PropertyNode.Constant.rawValue)
                    type = orType(type, isGetter ? JSC.PropertyNode.Getter : JSC.PropertyNode.Setter)
                }
                property = parseGetterSetter(&context, type, functionStart, .None, tag, &facade)
                if property.isNull {
                    return fail("Cannot parse this method")
                }
            } else if !match(.openParen) && newParseMode == .MethodMode {
                assert(!isGetter && !isSetter)
                // `ident` is never null here: it starts as the null identifier object, which is non-null.
                if ident.matches(.constructor, &facade) {
                    return semanticFail("Cannot declare class field named 'constructor'")
                }
                if ident.matches(.constructorPrivateField, &facade) {
                    return semanticFail("Cannot declare private class field named '#constructor'")
                }
                if tag == .Static {
                    if ident.matches(.prototype, &facade) {
                        return semanticFail("Cannot declare a static field named 'prototype'")
                    }
                }

                if !computedPropertyName.isNull {
                    if tag == .Instance {
                        ident = facade.makeComputedFieldPrivateIdentifier(false, nextInstanceComputedFieldID)
                        nextInstanceComputedFieldID += 1
                    } else {
                        ident = facade.makeComputedFieldPrivateIdentifier(true, nextStaticComputedFieldID)
                        nextStaticComputedFieldID &+= 1 // K10: one per token, below the source length
                    }
                    let fieldIdent = ident
                    let declarationResult = withScope(classScope) { $0.declareLexicalVariable(fieldIdent, isConstant: true, &facade) }
                    assert(declarationResult == .valid)
                    withScope(classScope) { $0.useVariable(fieldIdent, isEval: false, &facade) }
                    scopes[classScope.index].addClosedVariableCandidateUnconditionally(ident, &facade)
                }

                var initializer = B.Expression.null
                if consume(.equal, [], &facade) {
                    let usedVariablesSize = scopes[topScope].currentUsedVariablesSize(&facade)
                    scopes[topScope].pushUsedVariableSet(&facade)
                    let savedParsingClassFieldInitializer = parserState.isParsingClassFieldInitializer
                    parserState.isParsingClassFieldInitializer = true
                    defer { parserState.isParsingClassFieldInitializer = savedParsingClassFieldInitializer }
                    let savedMaskAsync = parserState.classFieldInitMasksAsync
                    parserState.classFieldInitMasksAsync = true
                    defer { parserState.classFieldInitMasksAsync = savedMaskAsync }
                    withScope(classScope) { $0.expectedSuperBinding = .Needed }
                    initializer = parseAssignmentExpression(&context, &facade)
                    withScope(classScope) { $0.expectedSuperBinding = .NotNeeded }
                    if initializer.isNull {
                        return fail("Cannot parse initializer for class field")
                    }
                    scopes[classScope.index].markLastUsedVariablesSetAsCaptured(usedVariablesSize, &facade)
                }
                if !autoSemiColon(&facade) {
                    return fail("Expected a ';' following a class field")
                }
                let inferName: JSC.InferName = initializer.isNull ? .Disallowed : .Allowed
                if !computedPropertyName.isNull {
                    property = context.createProperty(&facade, ident, computedPropertyName, initializer, type, .NotNeeded, tag)
                } else {
                    property = context.createProperty(&facade, ident, initializer, type, .NotNeeded, inferName, tag)
                }
            } else if newParseMode == .ClassStaticBlockMode {
                if !match(.openBrace) {
                    return fail("Expected block statement for class static block")
                }
                let usedVariablesSize = scopes[topScope].currentUsedVariablesSize(&facade)
                scopes[topScope].pushUsedVariableSet(&facade)
                let savedStatementDepth = statementDepth
                statementDepth = 0
                defer { statementDepth = savedStatementDepth }
                if parseBlockStatement(&context, .staticBlock, &facade).isNull {
                    return fail("Cannot parse class static block")
                }
                ident = facade.makeClassBuiltinPrivateName(0)
                property = context.createProperty(&facade, ident, type, .Needed, tag)
                scopes[classScope.index].markLastUsedVariablesSetAsCaptured(usedVariablesSize, &facade)
            } else {
                var methodInfo = FunctionInfo<B>()
                let isConstructor = tag == .Instance && ident.matches(.constructor, &facade)
                if isConstructor && newParseMode != .MethodMode {
                    return semanticFail(
                        message(
                            .text("Cannot declare "),
                            .text(stringArticleForFunctionMode(newParseMode)),
                            .text(stringForFunctionMode(newParseMode)),
                            .text(" named 'constructor'")
                        )
                    )
                }

                methodInfo.name = isConstructor ? info.className : ident
                let savedParseMode = parseMode
                parseMode = newParseMode
                defer { parseMode = savedParseMode }
                if !parseFunctionInfo(
                    &context,
                    .unnamed,
                    false,
                    isConstructor ? constructorKind : .None,
                    .Needed,
                    functionStart,
                    &methodInfo,
                    .method,
                    nil,
                    &facade
                ) {
                    return fail("Cannot parse this method")
                }

                let method = context.createMethodDefinition(&facade, methodLocation, methodInfo)
                if isConstructor {
                    if !constructor.isNull {
                        return semanticFail("Cannot declare multiple constructors in a single class")
                    }
                    constructor = method
                    continue
                }

                if tag == .Static && methodInfo.name.index != 0 && methodInfo.name.matches(.prototype, &facade) {
                    return semanticFail("Cannot declare a static method named 'prototype'")
                }

                if !computedPropertyName.isNull {
                    property = context.createProperty(&facade, computedPropertyName, method, type, .Needed, tag)
                } else {
                    property = context.createProperty(&facade, methodInfo.name, method, type, .Needed, .Allowed, tag)
                }
            }

            if !classElementsTail.isNull {
                classElementsTail = context.createPropertyList(&facade, methodLocation, property, classElementsTail)
            } else {
                classElementsTail = context.createPropertyList(&facade, methodLocation, property)
                classElements = classElementsTail
            }
        }

        info.endOffset = tokenLocation.endOffset - 1
        if !consumeOrFail(.closeBrace, "Expected a closing '}' after a class body", &facade) {
            return .null
        }

        if declaresPrivateMethod || declaresPrivateAccessor || declaresStaticPrivateMethod || declaresStaticPrivateAccessor {
            for which: UInt8 in 1...2 {
                // 1 is @privateBrand, 2 is @privateClassBrand.
                let brandIdentifier = facade.makeClassBuiltinPrivateName(which)
                let declarationResult = withScope(classScope) { $0.declareLexicalVariable(brandIdentifier, isConstant: true, &facade) }
                assert(declarationResult == .valid)
                withScope(classScope) { $0.useVariable(brandIdentifier, isEval: false, &facade) }
                scopes[classScope.index].addClosedVariableCandidateUnconditionally(brandIdentifier, &facade)
            }
        }

        if B.createsAST {
            if !classElements.isNull, let node = classElements as? JSC.JSParseNode {
                facade.setClassElementsHasPrivateAccessors(node, declaresPrivateAccessor || declaresStaticPrivateAccessor)
            }
        }

        let lexicalEnvironment = popScope(
            classScope,
            shouldTrackClosedVariables: B.needsFreeVariableInfo,
            takeContainers: B.createsAST,
            &facade
        )
        .lexicalVariables
        classScopePopped = true
        let classHeadEnvironment = popScope(
            classHeadScope,
            shouldTrackClosedVariables: B.needsFreeVariableInfo,
            takeContainers: B.createsAST,
            &facade
        )
        .lexicalVariables
        classHeadScopePopped = true
        return context.createClassExpr(
            &facade,
            location,
            info,
            classHeadEnvironment,
            lexicalEnvironment,
            constructor,
            parentClass,
            classElements,
            start,
            divot,
            classHeadEnd
        )
    }

    // MARK: Class field initializers

    // Parser.cpp:3401. The class element definitions are the facade's.
    mutating func parseClassFieldInitializerSourceElements<B: TreeBuilder>(
        _ context: inout B,
        _ facade: inout JSC.JSParseFacade
    ) -> B.SourceElements {
        let sourceElements = context.createSourceElements(&facade)
        scopes[topScope].setIsClassScope()

        // Clear errors from parsing anything before the initializer expressions.
        lexer.clearErrorCodeAndBuffers()

        let definitionCount = facade.classElementDefinitionCount()
        var index: UInt32 = 0
        while index < definitionCount {
            defer { index += 1 }
            let position = facade.classElementDefinitionPosition(index)
            let kind = facade.classElementDefinitionKind(index)
            let ident = facade.classElementDefinitionIdentifier(index)

            var statement = B.Statement.null
            if kind == 3 { // Kind::StaticInitializationBlock
                restoreLexerStateForClassFieldInitializer(position, &facade)
                let startLocation = tokenLocation
                let startPosition = tokenStartPosition
                let expressionStart = tokenStart

                assert(match(.reservedIfStrict) && token.data.ident.matches(.staticKeyword, &facade))
                next([], &facade)

                var functionInfo = FunctionInfo<B>()
                functionInfo.name = facade.wellKnownIdentifier(.nullIdentifier)
                let savedParseMode = parseMode
                parseMode = .ClassStaticBlockMode
                defer { parseMode = savedParseMode }
                if !parseFunctionInfo(
                    &context,
                    .none,
                    false,
                    .None,
                    .Needed,
                    expressionStart,
                    &functionInfo,
                    .expression,
                    nil,
                    &facade
                ) {
                    return fail("Cannot parse static block function")
                }
                var expression = context.createFunctionExpr(&facade, startLocation, functionInfo)

                expression = context.makeStaticBlockFunctionCallNode(
                    &facade,
                    startLocation,
                    expression,
                    lastTokenEndPosition,
                    startPosition,
                    lastTokenEndPosition
                )
                statement = context.createExprStatement(&facade, startLocation, expression, startPosition)
            } else {
                var location = JSC.JSTokenLocation()
                location.startOffset = UInt32(bitPattern: position)

                var initializer = B.Expression.null
                let initializerPosition = facade.classElementDefinitionInitializerPosition(index)
                if initializerPosition != -1 {
                    restoreLexerStateForClassFieldInitializer(initializerPosition, &facade)
                    // parseExpression() is more permissive way to parse AssignmentExpression than parseAssignmentExpression() that is used in parseClass().
                    // This is very intentional: we need to fail for `foo = 1, 2` but support reparsing `foo = (1, 2)`, which is tricky because open paren
                    // is skipped (meaning start offset points to `1`) by parsePrimaryExpression().
                    initializer = parseExpression(&context, &facade)
                    if initializer.isNull {
                        return fail("Cannot parse expression statement")
                    }
                }

                var type = DefineFieldType.Name
                if kind == 1 { // Kind::FieldWithComputedPropertyKey
                    type = .ComputedName
                } else if kind == 2 { // Kind::FieldWithPrivatePropertyKey
                    type = .PrivateName
                    scopes[topScope].useVariable(ident, isEval: false, &facade)
                }

                statement = context.createDefineField(&facade, location, ident, initializer, type)
            }

            context.appendStatement(&facade, sourceElements, statement)
        }

        assert(!hasError)
        // Trick parseInner() into believing we've parsed the entire SourceCode, in order to prevent it from producing an error.
        token.type = .eof
        return sourceElements
    }

    /// Parser::restoreLexerState with the LexerState that parseClassFieldInitializerSourceElements builds: the lexer at
    /// `offset`, no line terminator before the token, and an error token that ends at `offset` as the last token.
    private mutating func restoreLexerStateForClassFieldInitializer(_ offset: Int32, _ facade: inout JSC.JSParseFacade) {
        // setOffset clears lexer errors.
        lexer.setOffset(Int(offset))
        lexer.setHasLineTerminatorBeforeToken(false)
        lastTokenType = .error
        token.type = .error
        token.startPosition.offset = offset
        token.endPosition.offset = offset
        nextWithoutClearingLineTerminator([], &facade)
    }
}
