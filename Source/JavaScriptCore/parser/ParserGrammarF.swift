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

// Parser.cpp lines 4889-5910: the object, array and function literals, the primary and member expressions, the call
// arguments, the arrow function expression and the unary expressions.

/// Parser.cpp's operatorString.
private func operatorString(_ prefix: Bool, _ type: TokenType) -> Swift.String {
    switch type {
    case .minusMinus, .autoMinusMinus:
        return prefix ? "prefix-decrement" : "decrement"
    case .plusPlus, .autoPlusPlus:
        return prefix ? "prefix-increment" : "increment"
    case .exclamation:
        return "logical-not"
    case .tilde:
        return "bitwise-not"
    case .typeofKeyword:
        return "typeof"
    case .voidKeyword:
        return "void"
    case .deleteKeyword:
        return "delete"
    default:
        preconditionFailure("not reached")
    }
}

private func advance(_ position: JSC.JSTextPosition, _ adjustment: Int32) -> JSC.JSTextPosition {
    var result = position
    result.offset += adjustment
    return result
}

extension Parser {
    // MARK: Parser.h's CallOrApplyDepthScope

    /// CallOrApplyDepthScope's constructor: the new scope is one deeper than its parent.
    private mutating func pushCallOrApplyDepthScope() {
        let depth: UInt16 = callOrApplyDepthScopes.isEmpty ? 0 : callOrApplyDepthScopes[callOrApplyDepthScopes.count - 1].depth + 1
        callOrApplyDepthScopes.append(CallOrApplyDepthScope(depth: depth, depthOfInnermostChild: depth))
    }

    /// CallOrApplyDepthScope's destructor: the parent learns how deep its innermost child went.
    private mutating func popCallOrApplyDepthScope() {
        let child = callOrApplyDepthScopes.removeLast()
        if !callOrApplyDepthScopes.isEmpty {
            let parent = callOrApplyDepthScopes.count - 1
            callOrApplyDepthScopes[parent].depthOfInnermostChild = max(
                child.depthOfInnermostChild,
                callOrApplyDepthScopes[parent].depthOfInnermostChild
            )
        }
    }

    // MARK: Object and array literals

    // Parser.cpp:4889
    mutating func parseObjectLiteral<B: TreeBuilder>(_ context: inout B, _ facade: inout JSC.JSParseFacade) -> B.Expression {
        let location = tokenLocation
        if !consume(.openBrace, [], &facade) {
            return fail("Expected opening '{' at the start of an object literal")
        }

        let savedNonLHSCount = parserState.nonLHSCount
        defer { parserState.nonLHSCount = savedNonLHSCount }
        if consume(.closeBrace, [], &facade) {
            return context.createObjectLiteral(&facade, location)
        }

        var property = parseProperty(&context, &facade)
        if property.isNull {
            return fail("Cannot parse object literal property")
        }

        var seenProtoSetter = context.isUnderscoreProtoSetter(&facade, property)

        let propertyList = context.createPropertyList(&facade, location, property)
        var tail = propertyList
        while consume(.comma, [], &facade) {
            if match(.closeBrace) {
                break
            }
            let propertyLocation = tokenLocation
            property = parseProperty(&context, &facade)
            if property.isNull {
                return fail("Cannot parse object literal property")
            }
            if context.isUnderscoreProtoSetter(&facade, property) {
                // https://tc39.es/ecma262/#sec-__proto__-property-names-in-object-initializers
                if seenProtoSetter {
                    return semanticFail("Attempted to redefine __proto__ property")
                }
                seenProtoSetter = true
            }
            tail = context.createPropertyList(&facade, propertyLocation, property, tail)
        }

        if !consume(.closeBrace, [], &facade) {
            return fail("Expected '}' to end an object literal")
        }

        return context.createObjectLiteral(&facade, location, propertyList)
    }

    // Parser.cpp:4925
    mutating func parseArrayElement<B: TreeBuilder>(_ context: inout B, _ facade: inout JSC.JSParseFacade) -> B.Expression {
        // Large data tables are mostly literals separated by commas, and a literal directly followed by ',' or ']'
        // is already a complete AssignmentExpression.
        if lexer.nextCharacterIsCommaOrCloseBracket {
            let location = tokenLocation
            switch token.type {
            case .integer:
                let d = token.data.doubleValue
                next([], &facade)
                return context.createIntegerExpr(&facade, location, d)
            case .double:
                let d = token.data.doubleValue
                next([], &facade)
                return context.createDoubleExpr(&facade, location, d)
            case .string:
                let ident = token.data.ident
                next([], &facade)
                return context.createString(&facade, location, ident)
            case .nullKeyword:
                next([], &facade)
                return context.createNull(&facade, location)
            case .trueKeyword:
                next([], &facade)
                return context.createBoolean(&facade, location, true)
            case .falseKeyword:
                next([], &facade)
                return context.createBoolean(&facade, location, false)
            default:
                break
            }
        }
        return parseAssignmentExpression(&context, &facade)
    }

    // Parser.cpp:4964
    mutating func parseSimpleArrayElementsAfterComma<B: TreeBuilder>(
        _ context: inout B,
        _ tail: inout B.ElementList,
        _ facade: inout JSC.JSParseFacade
    ) {
        // Leaves the parser in exactly the state that lexing each element and its trailing ',' as tokens would.
        assert(match(.comma))
        var location = JSC.JSTokenLocation()
        var type = TokenType.error
        while true {
            var value = 0.0
            let start = lexer.currentOffset
            let elementType = lexer.scanSimpleArrayElementFollowedByComma(&value, &facade)
            if elementType == .error {
                break
            }
            type = elementType
            location.startOffset = UInt32(truncatingIfNeeded: start)
            location.endOffset = UInt32(truncatingIfNeeded: lexer.currentOffset - 1)
            let element: B.Expression
            switch type {
            case .integer:
                element = context.createIntegerExpr(&facade, location, value)
            case .double:
                element = context.createDoubleExpr(&facade, location, value)
            default:
                assert(type == .nullKeyword)
                element = context.createNull(&facade, location)
            }
            tail = context.createElementList(&facade, tail, 0, element)
        }
        if type == .error {
            return
        }
        lastTokenLocation = location
        lastTokenType = type
        token.startPosition = textPosition(Int(location.endOffset))
        token.endPosition = textPosition(Int(location.endOffset) + 1)
    }

    // Parser.cpp:5003
    mutating func parseArrayLiteral<B: TreeBuilder>(_ context: inout B, _ facade: inout JSC.JSParseFacade) -> B.Expression {
        let location = tokenLocation
        if !consume(.openBracket, B.dontBuildStrings, &facade) {
            return fail("Expected an opening '[' at the beginning of an array literal")
        }

        let savedNonLHSCount = parserState.nonLHSCount
        defer { parserState.nonLHSCount = savedNonLHSCount }

        var elisions: Int32 = 0
        while match(.comma) {
            next(B.dontBuildStrings, &facade)
            elisions += 1
        }
        if consume(.closeBracket, [], &facade) {
            return context.createArray(&facade, location, elisions)
        }

        var elem: B.Expression
        if match(.dotDotDot) {
            let spreadLocation = token.location
            let start = token.startPosition
            let divot = token.endPosition
            next([], &facade)
            let spreadExpr = parseAssignmentExpression(&context, &facade)
            if spreadExpr.isNull {
                return fail("Cannot parse subject of a spread operation")
            }
            elem = context.createSpreadExpression(&facade, spreadLocation, spreadExpr, start, divot, lastTokenEndPosition)
        } else {
            elem = parseArrayElement(&context, &facade)
        }
        if elem.isNull {
            return fail("Cannot parse array literal element")
        }
        let elementList = context.createElementList(&facade, elisions, elem)
        var tail = elementList
        elisions = 0
        while match(.comma) {
            parseSimpleArrayElementsAfterComma(&context, &tail, &facade)
            next(B.dontBuildStrings, &facade)
            elisions = 0

            while consume(.comma, [], &facade) {
                elisions += 1
            }

            if consume(.closeBracket, [], &facade) {
                return context.createArray(&facade, location, elisions, elementList)
            }

            if match(.dotDotDot) {
                let spreadLocation = token.location
                let start = token.startPosition
                let divot = token.endPosition
                next([], &facade)
                let spreadSubject = parseAssignmentExpression(&context, &facade)
                if spreadSubject.isNull {
                    return fail("Cannot parse subject of a spread operation")
                }
                let spread = context.createSpreadExpression(&facade, spreadLocation, spreadSubject, start, divot, lastTokenEndPosition)
                tail = context.createElementList(&facade, tail, elisions, spread)
                continue
            }
            elem = parseArrayElement(&context, &facade)
            if elem.isNull {
                return fail("Cannot parse array literal element")
            }
            tail = context.createElementList(&facade, tail, elisions, elem)
        }

        if !consume(.closeBracket, [], &facade) {
            if !match(.dotDotDot) {
                return fail("Expected either a closing ']' or a ',' following an array element")
            }
            return semanticFail("The '...' operator should come before a target expression")
        }

        return context.createArray(&facade, location, elementList)
    }

    // MARK: Class, function and async function expressions

    // Parser.cpp:5069
    mutating func parseClassExpression<B: TreeBuilder>(_ context: inout B, _ facade: inout JSC.JSParseFacade) -> B.ClassExpression {
        assert(match(.classKeyword))
        let savedNonLHSCount = parserState.nonLHSCount
        defer { parserState.nonLHSCount = savedNonLHSCount }
        var info = ClassInfo<B>()
        info.className = facade.wellKnownIdentifier(.nullIdentifier)
        return parseClass(&context, .none, &info, &facade)
    }

    // Parser.cpp:5079
    mutating func parseFunctionExpression<B: TreeBuilder>(_ context: inout B, _ facade: inout JSC.JSParseFacade) -> B.Expression {
        assert(match(.functionKeyword))
        let savedNonLHSCount = parserState.nonLHSCount
        defer { parserState.nonLHSCount = savedNonLHSCount }
        let location = tokenLocation
        let functionStart = tokenStart
        next([], &facade)
        var functionInfo = FunctionInfo<B>()
        functionInfo.name = facade.wellKnownIdentifier(.nullIdentifier)
        var newParseMode = JSC.SourceParseMode.NormalFunctionMode
        if consume(.times, [], &facade) {
            newParseMode = .GeneratorWrapperFunctionMode
        }
        let savedParseMode = parseMode
        parseMode = newParseMode
        defer { parseMode = savedParseMode }

        let constructorKind =
            scopes[topScope].isGlobalCode ? constructorKindForTopLevelFunctionExpressions : JSC.ConstructorKind.None
        let expectedSuperBinding = constructorKind == .Extends ? JSC.SuperBinding.Needed : JSC.SuperBinding.NotNeeded

        if !parseFunctionInfo(
            &context,
            .none,
            false,
            constructorKind,
            expectedSuperBinding,
            functionStart,
            &functionInfo,
            .expression,
            nil,
            &facade
        ) {
            return fail("Cannot parse function expression")
        }
        return context.createFunctionExpr(&facade, location, functionInfo)
    }

    // Parser.cpp:5101
    mutating func parseAsyncFunctionExpression<B: TreeBuilder>(
        _ context: inout B,
        _ location: JSC.JSTokenLocation,
        _ facade: inout JSC.JSParseFacade
    ) -> B.Expression {
        assert(match(.functionKeyword))
        next([], &facade)
        var newParseMode = JSC.SourceParseMode.AsyncFunctionMode

        if consume(.times, [], &facade) {
            newParseMode = .AsyncGeneratorWrapperFunctionMode
        }
        let savedParseMode = parseMode
        parseMode = newParseMode
        defer { parseMode = savedParseMode }

        var functionInfo = FunctionInfo<B>()
        functionInfo.name = facade.wellKnownIdentifier(.nullIdentifier)
        if !parseFunctionInfo(&context, .none, false, .None, .NotNeeded, location.startOffset, &functionInfo, .expression, nil, &facade) {
            return fail(
                newParseMode == .AsyncFunctionMode
                    ? "Cannot parse async function expression" : "Cannot parse async generator function expression"
            )
        }
        return context.createFunctionExpr(&facade, location, functionInfo)
    }

    // MARK: Template literals

    // Parser.cpp:5118
    mutating func parseTemplateString<B: TreeBuilder>(
        _ context: inout B,
        _ isTemplateHead: Bool,
        _ rawStringsBuildMode: RawStringsBuildMode,
        _ elementIsTail: inout Bool,
        _ facade: inout JSC.JSParseFacade
    ) -> B.TemplateString {
        if isTemplateHead {
            assert(match(.backQuote))
        } else if !match(.closeBrace) {
            return fail("Expected a closing '}' following an expression in template literal")
        }

        // Re-scan the token to recognize it as Template Element.
        token.type = lexer.scanTemplateString(&token, rawStringsBuildMode, &facade)
        if !match(.template) {
            return fail("Expected an template element")
        }
        let cooked = token.data.cooked
        let raw = token.data.raw
        elementIsTail = token.data.isTail
        let location = tokenLocation
        next([], &facade)
        return context.createTemplateString(&facade, location, cooked, raw)
    }

    // Parser.cpp:5137
    mutating func parseTemplateLiteral<B: TreeBuilder>(
        _ context: inout B,
        _ rawStringsBuildMode: RawStringsBuildMode,
        _ facade: inout JSC.JSParseFacade
    ) -> B.TemplateLiteral {
        assert(match(.backQuote))
        let savedNonLHSCount = parserState.nonLHSCount
        defer { parserState.nonLHSCount = savedNonLHSCount }
        let location = tokenLocation
        var elementIsTail = false

        let headTemplateString = parseTemplateString(&context, true, rawStringsBuildMode, &elementIsTail, &facade)
        if headTemplateString.isNull {
            return fail("Cannot parse head template element")
        }

        let templateStringList = context.createTemplateStringList(&facade, headTemplateString)
        var templateStringTail = templateStringList

        if elementIsTail {
            return context.createTemplateLiteral(&facade, location, templateStringList)
        }

        if match(.closeBrace) {
            return fail("Template literal expression cannot be empty")
        }
        let expression = parseExpression(&context, &facade)
        if expression.isNull {
            return fail("Cannot parse expression in template literal")
        }

        let templateExpressionList = context.createTemplateExpressionList(&facade, expression)
        var templateExpressionTail = templateExpressionList

        let templateString = parseTemplateString(&context, false, rawStringsBuildMode, &elementIsTail, &facade)
        if templateString.isNull {
            return fail("Cannot parse template element")
        }
        templateStringTail = context.createTemplateStringList(&facade, templateStringTail, templateString)

        while !elementIsTail {
            if match(.closeBrace) {
                return fail("Template literal expression cannot be empty")
            }
            let expression = parseExpression(&context, &facade)
            if expression.isNull {
                return fail("Cannot parse expression in template literal")
            }

            templateExpressionTail = context.createTemplateExpressionList(&facade, templateExpressionTail, expression)

            let templateString = parseTemplateString(&context, false, rawStringsBuildMode, &elementIsTail, &facade)
            if templateString.isNull {
                return fail("Cannot parse template element")
            }
            templateStringTail = context.createTemplateStringList(&facade, templateStringTail, templateString)
        }

        return context.createTemplateLiteral(&facade, location, templateStringList, templateExpressionList)
    }

    // MARK: Primary expression

    // Parser.cpp:5180
    mutating func createResolveAndUseVariable<B: TreeBuilder>(
        _ context: inout B,
        _ ident: JSC.JSParseIdentifier,
        _ isEval: Bool,
        _ start: JSC.JSTextPosition,
        _ location: JSC.JSTokenLocation,
        _ facade: inout JSC.JSParseFacade
    ) -> B.Expression {
        scopes[topScope].useVariable(ident, isEval: isEval, &facade)
        parserState.lastIdentifier = ident
        return context.createResolve(&facade, location, ident, start, lastTokenEndPosition, true)
    }

    // Parser.cpp:5188
    mutating func tryParseArgumentsDotLengthForFastPath<B: TreeBuilder>(
        _ context: inout B,
        _ facade: inout JSC.JSParseFacade
    ) -> B.Expression {
        // There is a fast path for getting `arguments.length` by reading `argumentCountIncludingThis`
        // directly from CallFrame. In that case, no need to materialize `arguments` object. The fast
        // path for `arguments.length` is applied by excluding 'arguments.length` pattern for
        // ArgumentsFeature except for two cases:
        // 1. 'arguments.length` modifications.
        // 2. Function level global variable declaration with identifier `arguments`.
        if context.hasArgumentsFeature(&facade) || !match(.identifier) || !isArgumentsIdentifier(&facade) {
            return .null
        }

        // If semantic checks fail here, then let `parsePrimaryExpression` handle the error thrown.
        // Note that these checks must align to the checks in `parsePrimaryExpression` under
        // the clause with token type IDENT.
        if scopes[topScope].isStaticBlock || parserState.isParsingClassFieldInitializer
            || scopes[closestScopeOwningArguments().index].evalContextType == .InstanceFieldEvalContext
        {
            return .null
        }

        let argumentsSavePoint = createSavePoint(&context, &facade)
        let primaryStart = tokenStartPosition
        let primaryLocation = tokenLocation
        next([], &facade)
        if match(.dot) {
            let argumentsDotSavePoint = createSavePoint(&context, &facade)
            next([], &facade)
            if match(.identifier) && token.data.ident.matches(.length, &facade) {
                seenArgumentsDotLength = true

                let argumentsIdentifier = facade.wellKnownIdentifier(.arguments)
                scopes[topScope].useVariable(argumentsIdentifier, isEval: false, &facade)
                parserState.lastIdentifier = argumentsIdentifier

                let argumentsDotExpression = context.createResolve(
                    &facade,
                    primaryLocation,
                    argumentsIdentifier,
                    primaryStart,
                    lastTokenEndPosition,
                    false
                )
                restoreSavePoint(&context, argumentsDotSavePoint, &facade)
                return argumentsDotExpression
            }
        }
        restoreSavePoint(&context, argumentsSavePoint, &facade)
        return .null
    }

    /// The `identifierExpression` label of parsePrimaryExpression.
    private mutating func parseIdentifierExpression<B: TreeBuilder>(_ context: inout B, _ facade: inout JSC.JSParseFacade) -> B.Expression {
        let start = tokenStartPosition
        let ident = token.data.ident
        if ident.matches(.arguments, &facade) {
            if scopes[closestScopeOwningArguments().index].evalContextType == .InstanceFieldEvalContext {
                return fail("arguments is not valid in this context")
            }
        }
        let location = tokenLocation
        next([], &facade)

        // Avoid using variable if it is an arrow function parameter
        if match(.arrowFunction) {
            return .null
        }

        return createResolveAndUseVariable(&context, ident, ident.matches(.eval, &facade), start, location, &facade)
    }

    // Parser.cpp:5233
    mutating func parsePrimaryExpression<B: TreeBuilder>(_ context: inout B, _ facade: inout JSC.JSParseFacade) -> B.Expression {
        guard canRecurse(&facade) else {
            return failForStackOverflow()
        }
        switch token.type {
        case .functionKeyword:
            return parseFunctionExpression(&context, &facade)
        case .classKeyword:
            return parseClassExpression(&context, &facade)
        case .openBrace:
            return parseObjectLiteral(&context, &facade)
        case .openBracket:
            return parseArrayLiteral(&context, &facade)
        case .openParen:
            next([], &facade)
            let savedNonLHSCount = parserState.nonLHSCount
            defer { parserState.nonLHSCount = savedNonLHSCount }
            let result = parseExpression(&context, &facade)
            if !consume(.closeParen, [], &facade) {
                return fail("Expected ')' to end a compound expression")
            }
            if !result.isNull {
                context.setIsParenthesized(&facade, result)
            }
            return result
        case .thisKeyword:
            let location = tokenLocation
            next([], &facade)
            if scopes[topScope].isArrowFunction {
                scopes[topScope].setInnerArrowFunctionUsesThis()
            }
            return context.createThisExpr(&facade, location)
        case .awaitKeyword:
            if scopes[topScope].isStaticBlock {
                return semanticFail("The 'await' keyword is disallowed in the IdentifierReference position within static block")
            }
            if parserState.functionParsePhase == .parameters {
                if !parserState.allowAwait {
                    return semanticFail("Cannot use 'await' within a parameter default expression")
                }
            } else if !parserState.classFieldInitMasksAsync
                && (scopes[currentFunctionScope().index].isAsyncFunctionBoundary || isModuleParseMode)
            {
                return parseAwaitExpression(&context, &facade)
            }

            if scriptMode == .Module {
                return semanticFail("Cannot use 'await' as an identifier in a module")
            }
            return parseIdentifierExpression(&context, &facade)
        case .identifier:
            if scopes[topScope].isStaticBlock && isArgumentsIdentifier(&facade) {
                return semanticFail("Cannot use 'arguments' as an identifier in static block")
            }
            if token.data.ident.matches(.async, &facade) && !token.data.escaped {
                let functionStart = tokenStartPosition
                let ident = token.data.ident
                let location = tokenLocation
                next([], &facade)
                if match(.functionKeyword) && !lexer.hasLineTerminatorBeforeToken {
                    return parseAsyncFunctionExpression(&context, location, &facade)
                }

                // Avoid using variable if it is an arrow function parameter
                if match(.arrowFunction) {
                    return .null
                }

                return createResolveAndUseVariable(&context, ident, false, functionStart, location, &facade)
            }
            if parserState.isParsingClassFieldInitializer {
                if isArgumentsIdentifier(&facade) {
                    return fail("Cannot reference 'arguments' in class field initializer")
                }
            }
            return parseIdentifierExpression(&context, &facade)
        case .bigInt:
            let ident = token.data.bigIntString
            let radix = token.data.radix
            let location = tokenLocation
            next([], &facade)
            return context.createBigInt(&facade, location, ident, radix)
        case .string:
            let ident = token.data.ident
            let location = tokenLocation
            next([], &facade)
            return context.createString(&facade, location, ident)
        case .double:
            let d = token.data.doubleValue
            let location = tokenLocation
            next([], &facade)
            return context.createDoubleExpr(&facade, location, d)
        case .integer:
            let d = token.data.doubleValue
            let location = tokenLocation
            next([], &facade)
            return context.createIntegerExpr(&facade, location, d)
        case .nullKeyword:
            let location = tokenLocation
            next([], &facade)
            return context.createNull(&facade, location)
        case .trueKeyword:
            let location = tokenLocation
            next([], &facade)
            return context.createBoolean(&facade, location, true)
        case .falseKeyword:
            let location = tokenLocation
            next([], &facade)
            return context.createBoolean(&facade, location, false)
        case .divEqual, .divide:
            // regexp
            if match(.divEqual) {
                token.type = lexer.scanRegExp(&token, 0x3D, &facade)
            } else {
                token.type = lexer.scanRegExp(&token, 0, &facade)
            }
            if !match(.regExp) {
                return fail("Invalid regular expression")
            }

            let pattern = token.data.pattern
            let flags = token.data.flags
            let start = tokenStartPosition
            let location = tokenLocation
            next([], &facade)
            var skipSyntaxCheck = lexer.isReparsingFunction
            if !skipSyntaxCheck {
                // RegExpCache only holds patterns that compiled successfully.
                skipSyntaxCheck = facade.isRegularExpressionCached(pattern, flags)
            }
            let re = context.createRegExp(&facade, location, pattern, flags, start, skipSyntaxCheck)
            if re.isNull {
                let errorCode = facade.checkRegularExpressionSyntax(pattern, flags)
                setErrorMessage(ErrorMessage([.regularExpressionError(errorCode)]))
                return .null
            }
            return re
        case .backQuote:
            return parseTemplateLiteral(&context, .dontBuildRawStrings, &facade)
        case .yieldKeyword:
            if canUseIdentifierYield {
                return parseIdentifierExpression(&context, &facade)
            }
            return failDueToUnexpectedToken()
        case .letKeyword:
            if !strictMode {
                return parseIdentifierExpression(&context, &facade)
            }
            return failDueToUnexpectedToken()
        case .escapedKeyword:
            if matchAllowedEscapedContextualKeyword(&facade) {
                return parseIdentifierExpression(&context, &facade)
            }
            return failDueToUnexpectedToken()
        default:
            return failDueToUnexpectedToken()
        }
    }

    // MARK: Arguments

    // Parser.cpp:5390
    mutating func parseArguments<B: TreeBuilder>(_ context: inout B, _ facade: inout JSC.JSParseFacade) -> B.Arguments {
        if !consume(.openParen, B.dontBuildStrings, &facade) {
            return fail("Expected opening '(' at start of argument list")
        }
        let location = tokenLocation
        if match(.closeParen) {
            next([], &facade)
            return context.createArguments(&facade)
        }
        let argumentsStart = token.startPosition
        let argumentsDivot = token.endPosition

        let initialAssignments = parserState.assignmentCount
        var argType = ArgumentType.normal
        let firstArg = parseArgument(&context, &argType, &facade)
        if firstArg.isNull {
            return fail("Cannot parse function argument")
        }
        if match(.dotDotDot) {
            return semanticFail("The '...' operator should come before the target expression")
        }

        var hasSpread = false
        if argType == .spread {
            hasSpread = true
        }
        let argList = context.createArgumentsList(&facade, location, firstArg)
        var tail = argList

        while match(.comma) {
            let argumentLocation = tokenLocation
            next(B.dontBuildStrings, &facade)

            if match(.closeParen) {
                break
            }

            let arg = parseArgument(&context, &argType, &facade)
            if hasError {
                return .null
            }
            if match(.dotDotDot) {
                return semanticFail("The '...' operator should come before the target expression")
            }

            if argType == .spread {
                hasSpread = true
            }

            tail = context.createArgumentsList(&facade, argumentLocation, tail, arg)
        }

        if !consume(.closeParen, [], &facade) {
            return fail("Expected ')' to end an argument list")
        }
        if hasSpread {
            let elementList = context.createElementList(&facade, argList)
            let array = context.createArray(&facade, location, elementList)
            let spreadArray = context.createSpreadExpression(
                &facade,
                location,
                array,
                argumentsStart,
                argumentsDivot,
                lastTokenEndPosition
            )
            let spreadList = context.createArgumentsList(&facade, location, spreadArray)
            return context.createArguments(&facade, spreadList, initialAssignments != parserState.assignmentCount)
        }

        return context.createArguments(&facade, argList, initialAssignments != parserState.assignmentCount)
    }

    // Parser.cpp:5440
    mutating func parseArgument<B: TreeBuilder>(
        _ context: inout B,
        _ type: inout ArgumentType,
        _ facade: inout JSC.JSParseFacade
    ) -> B.Expression {
        if match(.dotDotDot) {
            let spreadLocation = tokenLocation
            let start = token.startPosition
            let divot = token.endPosition
            next([], &facade)
            let spreadExpr = parseAssignmentExpression(&context, &facade)
            if hasError {
                return .null
            }
            let end = lastTokenEndPosition
            type = .spread
            return context.createSpreadExpression(&facade, spreadLocation, spreadExpr, start, divot, end)
        }

        type = .normal
        return parseAssignmentExpression(&context, &facade)
    }

    // MARK: Member expression

    // Parser.cpp:5474
    mutating func parseMemberExpression<B: TreeBuilder>(_ context: inout B, _ facade: inout JSC.JSParseFacade) -> B.Expression {
        var base = B.Expression.null
        let expressionStart = tokenStartPosition
        let location = tokenLocation

        // The positions of the `new` tokens are not needed if the builder is SyntaxChecker, which ignores them.
        // They go on the parser's own stack, from `newBase`, so that no array is created and released per call.
        let newBase = newTokenStartPositions.count
        defer {
            if B.createsAST && newTokenStartPositions.count > newBase {
                newTokenStartPositions.removeSubrange(newBase...)
            }
        }
        var newCount = 0
        while match(.newKeyword) {
            if B.createsAST {
                newTokenStartPositions.append(tokenStartPosition)
            }
            newCount += 1
            next([], &facade)
        }

        var baseIsSuper = match(.superKeyword)
        var previousBaseWasSuper = false
        let baseIsImport = match(.importKeyword)
        var baseIsAsyncKeyword = false

        if newCount > 0 && consume(.dot, [], &facade) {
            guard matchContextualKeyword(.target, &facade) else {
                if match(.identifier) {
                    return fail("\"new.\" can only be followed with target")
                }
                return failDueToUnexpectedToken()
            }
            let closestOrdinaryFunctionScope = closestParentOrdinaryFunctionNonLexicalScope()
            let isClassFieldInitializer = parserState.isParsingClassFieldInitializer
            let ordinaryEvalContextType = scopes[closestOrdinaryFunctionScope.index].evalContextType
            let isFunctionEvalContextType =
                isInsideOrdinaryFunction
                && (ordinaryEvalContextType == .FunctionEvalContext || ordinaryEvalContextType == .InstanceFieldEvalContext)
            if !(scopes[topScope].isFunction || scopes[topScope].isStaticBlock || isFunctionEvalContextType
                || isClassFieldInitializer)
            {
                return semanticFail("new.target is only valid inside functions or static blocks")
            }
            if scopes[topScope].isArrowFunction {
                if !(!scopes[closestOrdinaryFunctionScope.index].isGlobalCode || isFunctionEvalContextType || isClassFieldInitializer) {
                    return semanticFail("new.target is not valid inside arrow functions in global code")
                }
                scopes[topScope].setInnerArrowFunctionUsesNewTarget()
            }
            base = context.createNewTargetExpr(&facade, location)
            newCount -= 1
            next([], &facade)
        } else if baseIsSuper {
            let closestOrdinaryFunctionScope = closestParentOrdinaryFunctionNonLexicalScope()
            let classScope = closestClassScopeOrTopLevelScope()
            // Check if classScope is deeper than closestOrdinaryFunctionScope (i.e., we're in a class field initializer).
            var isClassFieldInitializer = false
            var containing = classScope.index
            while containing > 0 {
                containing -= 1
                if containing == closestOrdinaryFunctionScope.index {
                    isClassFieldInitializer = true
                    break
                }
            }
            if !(scopes[topScope].isFunction || isClassFieldInitializer
                || (scopes[closestOrdinaryFunctionScope.index].isEvalContext
                    && scopes[closestOrdinaryFunctionScope.index].expectedSuperBinding == .Needed))
            {
                return semanticFail("super is not valid in this context")
            }
            base = context.createSuperExpr(&facade, location)
            next([], &facade)
            if match(.openParen) && scopes[topScope].evalContextType == .InstanceFieldEvalContext {
                return fail("super call is not valid in this context")
            }
            let functionScope = currentFunctionScope()
            scopes[functionScope.index].setNeedsSuperBinding()
            // It unnecessary to check of using super during reparsing one more time. Also it can lead to syntax error
            // in case of arrow function because during reparsing we don't know whether we currently parse the arrow function
            // inside of the constructor or method.
            if !lexer.isReparsingFunction {
                let functionSuperBinding =
                    !scopes[functionScope.index].isArrowFunction && !scopes[closestOrdinaryFunctionScope.index].isEvalContext
                    ? scopes[functionScope.index].expectedSuperBinding
                    : scopes[closestOrdinaryFunctionScope.index].expectedSuperBinding
                if functionSuperBinding == .NotNeeded && !isClassFieldInitializer {
                    return semanticFail("super is not valid in this context")
                }
            }
        } else if baseIsImport {
            next([], &facade)
            var expressionEnd = lastTokenEndPosition
            var isImportMeta = false
            var deferred = false
            if consume(.dot, [], &facade) {
                if matchContextualKeyword(.meta, &facade) {
                    if scriptMode != .Module {
                        return semanticFail("import.meta is only valid inside modules")
                    }
                    let metaResolve = createResolveAndUseVariable(
                        &context,
                        facade.wellKnownIdentifier(.metaPrivateName),
                        false,
                        expressionStart,
                        location,
                        &facade
                    )
                    base = context.createImportMetaExpr(&facade, location, metaResolve)
                    scopes[topScope].setUsesImportMeta()
                    isImportMeta = true
                    next([], &facade)
                } else if modes.useImportDefer && matchContextualKeyword(.deferKeyword, &facade) {
                    // ImportCall : import . defer ImportCallArguments
                    // https://tc39.es/proposal-defer-import-eval/#sec-import-call-runtime-semantics-evaluation
                    deferred = true
                    next([], &facade)
                    expressionEnd = lastTokenEndPosition
                } else {
                    if match(.identifier) {
                        return fail(
                            modes.useImportDefer
                                ? "\"import.\" can only be followed with meta or defer" : "\"import.\" can only be followed with meta"
                        )
                    }
                    return failDueToUnexpectedToken()
                }
            }
            if !isImportMeta {
                if newCount != 0 {
                    return semanticFail("Cannot use new with import")
                }
                if !consume(.openParen, [], &facade) {
                    return fail("import call expects one or two arguments")
                }
                let savedNonLHSCount = parserState.nonLHSCount
                defer { parserState.nonLHSCount = savedNonLHSCount }
                let expr = parseAssignmentExpression(&context, &facade)
                if expr.isNull {
                    return fail("Cannot parse expression")
                }
                var optionExpression = B.Expression.null
                if consume(.comma, [], &facade) {
                    if !match(.closeParen) {
                        optionExpression = parseAssignmentExpression(&context, &facade)
                        if optionExpression.isNull {
                            return fail("Cannot parse expression")
                        }
                        _ = consume(.comma, [], &facade)
                    }
                }
                if !consume(.closeParen, [], &facade) {
                    return fail("import call expects one or two arguments")
                }
                base = context.createImportExpr(
                    &facade,
                    location,
                    expr,
                    optionExpression,
                    deferred,
                    expressionStart,
                    expressionEnd,
                    lastTokenEndPosition
                )
            }
        } else {
            let isAsync = matchContextualKeyword(.async, &facade)

            let argumentsDotLengthExpression = tryParseArgumentsDotLengthForFastPath(&context, &facade)
            if !argumentsDotLengthExpression.isNull {
                base = argumentsDotLengthExpression
            } else {
                base = parsePrimaryExpression(&context, &facade)
            }
            if base.isNull {
                return fail("Cannot parse base expression")
            }
            if isAsync && context.isResolve(&facade, base) && !lexer.hasLineTerminatorBeforeToken {
                baseIsAsyncKeyword = true
                if matchSpecIdentifier(&facade) {
                    return failDueToUnexpectedToken()
                }
            }
        }

        if base.isNull {
            return fail("Cannot parse base expression")
        }

        repeat {
            var optionalChainBase = B.Expression.null
            var optionalChainLocation = JSC.JSTokenLocation()
            var isOptionalCall = false
            var type = token.type

            if match(.questionDot) {
                if newCount != 0 {
                    return semanticFail("Cannot call constructor in an optional chain")
                }
                if baseIsSuper {
                    return semanticFail("Cannot use super as the base of an optional chain")
                }
                optionalChainBase = base
                optionalChainLocation = tokenLocation

                let savePoint = createSavePoint(&context, &facade)
                next([], &facade)
                if match(.openBracket) || match(.openParen) || match(.backQuote) {
                    type = token.type
                } else {
                    type = .dot
                    restoreSavePoint(&context, savePoint, &facade)
                }
            }

            chain: while true {
                switch type {
                case .openBracket:
                    parserState.nonTrivialExpressionCount &+= 1 // K10: one per token, below the source length
                    let expressionDivot = tokenStartPosition
                    next([], &facade)
                    let savedNonLHSCount = parserState.nonLHSCount
                    defer { parserState.nonLHSCount = savedNonLHSCount }
                    let initialAssignments = parserState.assignmentCount
                    let property = parseExpression(&context, &facade)
                    if property.isNull {
                        return fail("Cannot parse subscript expression")
                    }
                    base = context.createBracketAccess(
                        &facade,
                        location,
                        base,
                        property,
                        initialAssignments != parserState.assignmentCount,
                        expressionStart,
                        expressionDivot,
                        tokenEndPosition
                    )

                    if baseIsSuper && scopes[topScope].isArrowFunction {
                        scopes[currentFunctionScope().index].setInnerArrowFunctionUsesSuperProperty()
                    }

                    if !consume(.closeBracket, [], &facade) {
                        return fail("Expected ']' to end a subscript expression")
                    }
                case .openParen:
                    if baseIsSuper {
                        if parserState.isParsingClassFieldInitializer {
                            return fail("super call is not valid in class field initializer context")
                        }
                    }
                    parserState.nonTrivialExpressionCount &+= 1 // K10: one per token, below the source length
                    let savedNonLHSCount = parserState.nonLHSCount
                    defer { parserState.nonLHSCount = savedNonLHSCount }
                    if newCount != 0 {
                        newCount -= 1
                        if baseIsSuper {
                            return semanticFail("Cannot use new with super call")
                        }
                        let expressionEnd = lastTokenEndPosition
                        let arguments = parseArguments(&context, &facade)
                        if arguments.isNull {
                            return fail("Cannot parse call arguments")
                        }
                        base = context.createNewExpr(
                            &facade,
                            location,
                            base,
                            arguments,
                            expressionStart,
                            expressionEnd,
                            lastTokenEndPosition
                        )
                    } else {
                        let usedVariablesSize = scopes[topScope].currentUsedVariablesSize(&facade)
                        let expressionEnd = lastTokenEndPosition
                        // recordCallOrApplyDepth: only the AST builder tracks the depth.
                        var hasCallOrApplyDepthScope = false
                        if B.createsAST, let node = base as? JSC.JSParseNode, facade.isCallOrApplyDotAccessor(node) {
                            pushCallOrApplyDepthScope()
                            hasCallOrApplyDepthScope = true
                        }
                        defer {
                            if hasCallOrApplyDepthScope {
                                popCallOrApplyDepthScope()
                            }
                        }

                        let arguments = parseArguments(&context, &facade)

                        if baseIsAsyncKeyword && (arguments.isNull || match(.arrowFunction)) {
                            scopes[topScope].revertToPreviousUsedVariables(usedVariablesSize, &facade)
                            return failDueToUnexpectedToken()
                        }

                        if arguments.isNull {
                            return fail("Cannot parse call arguments")
                        }
                        if baseIsSuper {
                            let functionScope = currentFunctionScope()
                            scopes[functionScope.index].setHasDirectSuper()
                            // It unnecessary to check of using super during reparsing one more time. Also it can lead to syntax error
                            // in case of arrow function because during reparsing we don't know whether we currently parse the arrow function
                            // inside of the constructor or method.
                            if !lexer.isReparsingFunction {
                                let closestOrdinaryFunctionScope = closestParentOrdinaryFunctionNonLexicalScope()
                                let ordinary = closestOrdinaryFunctionScope.index
                                if !(scopes[ordinary].constructorKind == .Extends
                                    || (scopes[ordinary].isEvalContext
                                        && scopes[ordinary].derivedContextType == .DerivedConstructorContext))
                                {
                                    return semanticFail("super is not valid in this context")
                                }
                            }
                            if scopes[topScope].isArrowFunction {
                                scopes[functionScope.index].setInnerArrowFunctionUsesSuperCall()
                            }
                        }

                        isOptionalCall = optionalChainLocation.endOffset == UInt32(truncatingIfNeeded: expressionEnd.offset)
                        let distanceToInnermostChild =
                            hasCallOrApplyDepthScope
                            ? Int(callOrApplyDepthScopes[callOrApplyDepthScopes.count - 1].distanceToInnermostChild) : 0
                        base = context.makeFunctionCallNode(
                            &facade,
                            location,
                            base,
                            previousBaseWasSuper,
                            arguments,
                            expressionStart,
                            expressionEnd,
                            lastTokenEndPosition,
                            distanceToInnermostChild,
                            isOptionalCall
                        )
                    }
                case .dot:
                    parserState.nonTrivialExpressionCount &+= 1 // K10: one per token, below the source length
                    let expressionDivot = tokenStartPosition
                    next(B.dontBuildKeywords.union(.ignoreReservedWords), &facade)
                    let ident = token.data.ident
                    var dotType = JSC.DotType.Name
                    if match(.privateName) {
                        if baseIsSuper {
                            return fail("Cannot access private names from super")
                        }
                        if scopes[topScope].evalContextType == .InstanceFieldEvalContext {
                            if !scopes[topScope].hasPrivateName(ident, &facade) {
                                return semanticFail(
                                    message(.text("Cannot reference undeclared private field '"), .identifier(ident), .text("'"))
                                )
                            }
                        }
                        scopes[topScope].usePrivateName(ident, &facade)
                        seenPrivateNameUse = true
                        parserState.lastPrivateName = ident
                        dotType = .PrivateMember
                        token.type = .identifier
                    }
                    if !match(.identifier) {
                        return fail(message(.text("Expected a property name after "), .text(optionalChainBase.isNull ? "'.'" : "'?.'")))
                    }
                    base = context.createDotAccess(
                        &facade,
                        location,
                        base,
                        ident,
                        dotType,
                        expressionStart,
                        expressionDivot,
                        tokenEndPosition
                    )
                    if baseIsSuper && scopes[topScope].isArrowFunction {
                        scopes[currentFunctionScope().index].setInnerArrowFunctionUsesSuperProperty()
                    }
                    next([], &facade)
                case .backQuote:
                    if !optionalChainBase.isNull {
                        return semanticFail("Cannot use tagged templates in an optional chain")
                    }
                    if baseIsSuper {
                        return semanticFail("Cannot use super as tag for tagged templates")
                    }
                    let expressionDivot = tokenStartPosition
                    let savedNonLHSCount = parserState.nonLHSCount
                    defer { parserState.nonLHSCount = savedNonLHSCount }
                    let templateLiteral = parseTemplateLiteral(&context, .buildRawStrings, &facade)
                    if templateLiteral.isNull {
                        return fail("Cannot parse template literal")
                    }
                    base = context.createTaggedTemplate(
                        &facade,
                        location,
                        base,
                        templateLiteral,
                        expressionStart,
                        expressionDivot,
                        lastTokenEndPosition
                    )
                    seenTaggedTemplateInNonReparsingFunctionMode = true
                default:
                    break chain
                }
                previousBaseWasSuper = baseIsSuper
                baseIsSuper = false
                type = token.type
            }
            if !optionalChainBase.isNull {
                base = context.createOptionalChain(
                    &facade,
                    location,
                    isOptionalCall ? B.Expression.null : optionalChainBase,
                    base,
                    !match(.questionDot)
                )
            }
        } while match(.questionDot)

        if baseIsSuper {
            return semanticFail(newCount != 0 ? "Cannot use new with super call" : "super is not valid in this context")
        }
        while newCount > 0 {
            newCount -= 1
            base = context.createNewExpr(
                &facade,
                location,
                base,
                expressionStart,
                B.createsAST ? newTokenStartPositions[newBase + newCount] : JSC.JSTextPosition(),
                lastTokenEndPosition
            )
        }
        return base
    }

    // MARK: Arrow function

    // Parser.cpp:5744
    mutating func parseArrowFunctionExpression<B: TreeBuilder>(
        _ context: inout B,
        _ isAsync: Bool,
        _ location: JSC.JSTokenLocation,
        _ facade: inout JSC.JSParseFacade
    ) -> B.Expression {
        var info = FunctionInfo<B>()
        info.name = facade.wellKnownIdentifier(.nullIdentifier)

        let savedParseMode = parseMode
        parseMode = isAsync ? .AsyncArrowFunctionMode : .ArrowFunctionMode
        defer { parseMode = savedParseMode }
        if !parseFunctionInfo(&context, .unnamed, true, .None, .NotNeeded, location.startOffset, &info, .expression, nil, &facade) {
            return fail("Cannot parse arrow function expression")
        }

        return context.createArrowFunctionExpr(&facade, location, info)
    }

    // MARK: Unary expression

    // Parser.cpp:5786
    @inline(never)
    private mutating func failOperatorRequiresReference<Result: TreeHandle>(_ op: TokenType, isPrefix: Bool) -> Result {
        semanticFail(message(.text("The "), .text(operatorString(isPrefix, op)), .text(" operator requires a reference expression")))
    }

    @inline(never)
    private mutating func failSubexpressionOfOperator<Result: TreeHandle>(_ op: TokenType) -> Result {
        fail(message(.text("Cannot parse subexpression of "), .text(operatorString(true, op)), .text("operator")))
    }

    @inline(never)
    private mutating func failMetaPropertyOperand<B: TreeBuilder>(
        _ context: inout B,
        _ expr: B.Expression,
        _ suffix: Swift.String,
        _ facade: inout JSC.JSParseFacade
    ) -> B.Expression {
        semanticFail(message(.text(Swift.String(describing: metaPropertyName(&context, expr, &facade))), .text(suffix)))
    }

    @inline(never)
    private mutating func failPrefixNotReference<Result: TreeHandle>(_ op: TokenType) -> Result {
        semanticFail(
            message(
                .text("Prefix "),
                .text(op == .plusPlus || op == .autoPlusPlus ? "++" : "--"),
                .text(" operator applied to value that is not a reference")
            )
        )
    }

    @inline(never)
    private mutating func failCannotModifyInStrictMode<Result: TreeHandle>() -> Result {
        semanticFail(message(.text("Cannot modify '"), .identifier(parserState.lastIdentifier), .text("' in strict mode")))
    }

    @inline(never)
    private mutating func failCannotBeModifiedInStrictMode<Result: TreeHandle>() -> Result {
        semanticFail(message(.text("'"), .identifier(parserState.lastIdentifier), .text("' cannot be modified in strict mode")))
    }

    /// parseUnaryExpression for parseAwaitExpression's operand.
    ///
    /// Out of line, so the one inlined copy is parseBinaryExpression's.
    @inline(never)
    mutating func parseUnaryExpressionOutOfLine<B: TreeBuilder>(_ context: inout B, _ facade: inout JSC.JSParseFacade) -> B.Expression {
        parseUnaryExpression(&context, &facade)
    }

    /// Inlined into parseBinaryExpression, as the C++ inlines it: two frames per nesting level instead of three.
    @inline(always)
    mutating func parseUnaryExpression<B: TreeBuilder>(_ context: inout B, _ facade: inout JSC.JSParseFacade) -> B.Expression {
        let savedUnaryToken = context.enterUnaryExpression()
        defer { context.leaveUnaryExpression(savedUnaryToken) }
        // AllowInOverride
        let savedAllowsIn = allowsIn
        allowsIn = true
        defer { allowsIn = savedAllowsIn }
        var tokenStackDepth: Int32 = 0
        var hasPrefixUpdateOp = false
        var lastOperator = TokenType(rawValue: 0)

        if match(.awaitKeyword) && !parserState.classFieldInitMasksAsync
            && (scopes[currentFunctionScope().index].isAsyncFunctionBoundary || isModuleParseMode)
        {
            if scopes[topScope].isStaticBlock {
                return semanticFail("Cannot use 'await' within static block")
            }
            return parseAwaitExpression(&context, &facade)
        }

        let location = tokenLocation

        while token.type.isUnaryOp {
            if hasPrefixUpdateOp {
                return failOperatorRequiresReference(lastOperator, isPrefix: true)
            }
            if token.type.isUpdateOp {
                hasPrefixUpdateOp = true
            }
            lastOperator = token.type
            parserState.nonLHSCount &+= 1 // K10: one per token, below the source length
            context.appendUnaryToken(&facade, &tokenStackDepth, Int32(bitPattern: token.type.rawValue), tokenStartPosition)
            next([], &facade)
            parserState.nonTrivialExpressionCount &+= 1 // K10: one per token, below the source length
        }
        var subExprStart = tokenStartPosition
        var expr = parseMemberExpression(&context, &facade)
        if expr.isNull {
            // failIfTrue's propagateError returns before the message (and operatorString) is evaluated.
            if hasError {
                return .null
            }
            if let lastOperator {
                return failSubexpressionOfOperator(lastOperator)
            }
            return fail("Cannot parse member expression")
        }
        if let lastOperator, lastOperator.isUpdateOp {
            if context.isMetaProperty(&facade, expr) {
                return failMetaPropertyOperand(&context, expr, " can't come after a prefix operator", &facade)
            }
            if !isSimpleAssignmentTarget(&context, expr, false, &facade) {
                return failPrefixNotReference(lastOperator)
            }
        }
        var isEvalOrArguments = false
        if strictMode {
            if context.isResolve(&facade, expr) {
                isEvalOrArguments = parserState.lastIdentifier.isEvalOrArguments(&facade)
            }
        }
        if isEvalOrArguments && hasPrefixUpdateOp && strictMode {
            return failCannotModifyInStrictMode()
        }
        switch token.type {
        case .plusPlus:
            if context.isMetaProperty(&facade, expr) {
                return failMetaPropertyOperand(&context, expr, " can't come before a postfix operator", &facade)
            }
            if !isSimpleAssignmentTarget(&context, expr, false, &facade) {
                return semanticFail("Postfix ++ operator applied to value that is not a reference")
            }
            parserState.nonTrivialExpressionCount &+= 1 // K10: one per token, below the source length
            parserState.nonLHSCount &+= 1 // K10: one per token, below the source length
            expr = context.makePostfixNode(&facade, location, expr, .PlusPlus, subExprStart, lastTokenEndPosition, tokenEndPosition)
            parserState.assignmentCount &+= 1 // K10: one per token, below the source length
            if isEvalOrArguments && strictMode {
                return failCannotModifyInStrictMode()
            }
            if hasPrefixUpdateOp {
                return failOperatorRequiresReference(lastOperator, isPrefix: false)
            }
            next([], &facade)
        case .minusMinus:
            if context.isMetaProperty(&facade, expr) {
                return failMetaPropertyOperand(&context, expr, " can't come before a postfix operator", &facade)
            }
            if !isSimpleAssignmentTarget(&context, expr, false, &facade) {
                return semanticFail("Postfix -- operator applied to value that is not a reference")
            }
            parserState.nonTrivialExpressionCount &+= 1 // K10: one per token, below the source length
            parserState.nonLHSCount &+= 1 // K10: one per token, below the source length
            expr = context.makePostfixNode(&facade, location, expr, .MinusMinus, subExprStart, lastTokenEndPosition, tokenEndPosition)
            parserState.assignmentCount &+= 1 // K10: one per token, below the source length
            if isEvalOrArguments && strictMode {
                return failCannotBeModifiedInStrictMode()
            }
            if hasPrefixUpdateOp {
                return failOperatorRequiresReference(lastOperator, isPrefix: false)
            }
            next([], &facade)
        default:
            break
        }

        let end = lastTokenEndPosition
        while tokenStackDepth != 0 {
            subExprStart = context.unaryTokenStackLastStart(&facade, &tokenStackDepth)
            let tokenType = TokenType(rawValue: UInt32(bitPattern: context.unaryTokenStackLastType(&facade, &tokenStackDepth)))
            switch tokenType {
            case .exclamation:
                expr = context.createLogicalNot(&facade, location, expr)
            case .tilde:
                expr = context.makeBitwiseNotNode(&facade, location, expr)
            case .minus:
                expr = context.makeNegateNode(&facade, location, expr)
            case .plus:
                expr = context.createUnaryPlus(&facade, location, expr)
            case .plusPlus, .autoPlusPlus:
                expr = context.makePrefixNode(&facade, location, expr, .PlusPlus, subExprStart, advance(subExprStart, 2), end)
                parserState.assignmentCount &+= 1 // K10: one per token, below the source length
            case .minusMinus, .autoMinusMinus:
                expr = context.makePrefixNode(&facade, location, expr, .MinusMinus, subExprStart, advance(subExprStart, 2), end)
                parserState.assignmentCount &+= 1 // K10: one per token, below the source length
            case .typeofKeyword:
                expr = context.makeTypeOfNode(&facade, location, expr, subExprStart, subExprStart, end)
            case .voidKeyword:
                expr = context.createVoid(&facade, location, expr)
            case .deleteKeyword:
                if strictMode && context.isResolve(&facade, expr) {
                    return semanticFail(
                        message(
                            .text("Cannot delete unqualified property '"),
                            .identifier(parserState.lastIdentifier),
                            .text("' in strict mode")
                        )
                    )
                }
                if context.isPrivateLocation(&facade, expr) {
                    return semanticFail(message(.text("Cannot delete private field "), .identifier(parserState.lastPrivateName)))
                }
                expr = context.makeDeleteNode(&facade, location, expr, subExprStart, end, end)
            default:
                // If we get here something has gone horribly horribly wrong
                preconditionFailure("not reached")
            }
            context.unaryTokenStackRemoveLast(&facade, &tokenStackDepth)
        }
        return expr
    }

    /// Parser.cpp:5910: what logError(true) prints before the message, which slice A's unexpectedTokenMessage builds.
    mutating func printUnexpectedTokenText(_ facade: inout JSC.JSParseFacade) -> ErrorMessage {
        unexpectedTokenMessage()
    }
}
