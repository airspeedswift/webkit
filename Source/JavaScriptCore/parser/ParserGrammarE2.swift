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

// Parser.cpp lines 4612-4930: parseProperty, the property methods, getters and setters, and the pause-location
// recorders.

private typealias PropertyType = JSC.PropertyNode.`Type`

private enum P {
    static var constant: PropertyType { JSC.PropertyNode.Constant }
    static var shorthand: PropertyType { JSC.PropertyNode.Shorthand }
    static var computed: PropertyType { JSC.PropertyNode.Computed }
    static var getter: PropertyType { JSC.PropertyNode.Getter }
    static var setter: PropertyType { JSC.PropertyNode.Setter }
    static var privateSetter: PropertyType { JSC.PropertyNode.PrivateSetter }
    static var privateGetter: PropertyType { JSC.PropertyNode.PrivateGetter }
    static var spread: PropertyType { JSC.PropertyNode.Spread }
}

private func orType(_ a: PropertyType, _ b: PropertyType) -> PropertyType {
    PropertyType(rawValue: a.rawValue | b.rawValue)
}

private func hasType(_ a: PropertyType, _ b: PropertyType) -> Bool {
    a.rawValue & b.rawValue != 0
}

extension Parser {
    // Parser.cpp:4612
    mutating func parseProperty<B: TreeBuilder>(_ context: inout B, _ facade: inout JSC.JSParseFacade) -> B.Property {
        var parseModeForProperty = JSC.SourceParseMode.MethodMode
        var wasIdent = false
        var timesPosition: UInt32? = nil
        var asyncPosition: UInt32? = nil

        if match(.times) {
            timesPosition = tokenStart
            next([], &facade)
            parseModeForProperty = .GeneratorWrapperMethodMode
        }

        // parseProperty: (the C++ label) the loop restarts after `async` and `async *`.
        parseLoop: while true {
            var named = false
            switch token.type {
            case .escapedKeyword, .identifier:
                if token.data.ident.matches(.async, &facade) && !token.data.escaped {
                    asyncPosition = tokenStart
                    if parseModeForProperty == .MethodMode {
                        let savePoint = createSavePoint(&context, &facade)
                        next([], &facade)

                        if match(.colon) || match(.openParen) || match(.comma) || match(.closeBrace) {
                            restoreSavePoint(&context, savePoint, &facade)
                            wasIdent = true
                            named = true
                            break
                        }

                        if lexer.hasLineTerminatorBeforeToken {
                            return fail("Expected a property name following keyword 'async'")
                        }
                        if consume(.times, [], &facade) {
                            parseModeForProperty = .AsyncGeneratorWrapperMethodMode
                        } else {
                            parseModeForProperty = .AsyncMethodMode
                        }
                        continue parseLoop
                    }
                }
                wasIdent = true
                named = true
            case .yieldKeyword, .awaitKeyword:
                wasIdent = true
                named = true
            case .string:
                named = true
            case .double, .integer, .bigInt, .openBracket, .dotDotDot:
                break
            default:
                if token.type.rawValue & TokenType.keywordFlag == 0 {
                    return fail("Expected a property name")
                }
                wasIdent = true // Treat keyword token as an identifier
                named = true
            }

            if named {
                let ident = token.data.ident
                let wasUnescapedIdent = wasIdent && !token.data.escaped
                let getterOrSetterStartOffset = tokenStart
                let functionStart = timesPosition ?? asyncPosition ?? tokenStart
                let identToken = token

                if wasUnescapedIdent && !JSC.isGeneratorMethodParseMode(parseModeForProperty)
                    && (ident.matches(.get, &facade) || ident.matches(.set, &facade))
                {
                    next(.ignoreReservedWords, &facade)
                } else {
                    next(B.dontBuildKeywords.union(.ignoreReservedWords), &facade)
                }

                if !JSC.isGeneratorMethodParseMode(parseModeForProperty) && !JSC.isAsyncMethodParseMode(parseModeForProperty)
                    && match(.colon)
                {
                    next([], &facade)
                    let node = parseAssignmentExpression(&context, &facade)
                    if node.isNull {
                        return fail("Cannot parse expression for property declaration")
                    }
                    context.setEndOffset(&facade, node, Int32(truncatingIfNeeded: lexer.currentOffset))
                    let inferName: JSC.InferName = ident.index != 0 && ident.matches(.underscoreProto, &facade) ? .Disallowed : .Allowed
                    return context.createProperty(&facade, ident, node, P.constant, .NotNeeded, inferName, .No)
                }

                if match(.openParen) {
                    let savedParseMode = parseMode
                    parseMode = parseModeForProperty
                    defer { parseMode = savedParseMode }
                    let method = parsePropertyMethod(&context, ident, functionStart, &facade)
                    if hasError {
                        return .null
                    }
                    return context.createProperty(&facade, ident, method, P.constant, .Needed, .Allowed, .No)
                }
                if parseModeForProperty != .MethodMode {
                    return fail("Expected a parenthesis for argument list")
                }

                if !wasIdent {
                    return fail("Expected an identifier as property name")
                }

                if match(.comma) || match(.closeBrace) {
                    if failDueToKeyword(identToken, "shorthand property name", &facade) {
                        return .null
                    }
                    let start = tokenStartPosition
                    let location = tokenLocation
                    scopes[topScope].useVariable(ident, isEval: ident.matches(.eval, &facade), &facade)
                    let node = context.createResolve(&facade, location, ident, start, lastTokenEndPosition, true)
                    return context.createProperty(
                        &facade,
                        ident,
                        node,
                        orType(P.constant, P.shorthand),
                        .NotNeeded,
                        .Allowed,
                        .No
                    )
                }

                var type: PropertyType? = nil
                if wasUnescapedIdent {
                    if ident.matches(.get, &facade) {
                        type = P.getter
                    } else if ident.matches(.set, &facade) {
                        type = P.setter
                    }
                }
                guard let accessorType = type else {
                    return fail(message(.text("Expected a ':' following the property name '"), .identifier(ident), .text("'")))
                }
                return parseGetterSetter(&context, accessorType, getterOrSetterStartOffset, .None, .No, &facade)
            }

            switch token.type {
            case .double, .integer:
                let functionStart = timesPosition ?? asyncPosition ?? tokenStart
                let ident = facade.makeNumericIdentifier(token.data.doubleValue)
                next([], &facade)

                if match(.openParen) {
                    let savedParseMode = parseMode
                    parseMode = parseModeForProperty
                    defer { parseMode = savedParseMode }
                    let method = parsePropertyMethod(&context, ident, functionStart, &facade)
                    if hasError {
                        return .null
                    }
                    return context.createProperty(&facade, ident, method, P.constant, .Needed, .Allowed, .No)
                }
                if parseModeForProperty != .MethodMode {
                    return fail("Expected a parenthesis for argument list")
                }

                if !consumeOrFail(.colon, "Expected ':' after property name", &facade) {
                    return .null
                }
                let node = parseAssignmentExpression(&context, &facade)
                if node.isNull {
                    return fail("Cannot parse expression for property declaration")
                }
                context.setEndOffset(&facade, node, Int32(truncatingIfNeeded: lexer.currentOffset))
                return context.createProperty(&facade, ident, node, P.constant, .NotNeeded, .Allowed, .No)
            case .bigInt:
                let ident = facade.makeBigIntDecimalIdentifier(token.data.bigIntString, token.data.radix)
                if ident.index == 0 {
                    return fail("Cannot parse big int property name")
                }
                let functionStart = timesPosition ?? asyncPosition ?? tokenStart
                next([], &facade)

                if match(.openParen) {
                    let savedParseMode = parseMode
                    parseMode = parseModeForProperty
                    defer { parseMode = savedParseMode }
                    let method = parsePropertyMethod(&context, ident, functionStart, &facade)
                    if hasError {
                        return .null
                    }
                    return context.createProperty(&facade, ident, method, P.constant, .Needed, .Allowed, .No)
                }
                if parseModeForProperty != .MethodMode {
                    return fail("Expected a parenthesis for argument list")
                }

                if !consumeOrFail(.colon, "Expected ':' after property name", &facade) {
                    return .null
                }
                let node = parseAssignmentExpression(&context, &facade)
                if node.isNull {
                    return fail("Cannot parse expression for property declaration")
                }
                context.setEndOffset(&facade, node, Int32(truncatingIfNeeded: lexer.currentOffset))
                return context.createProperty(&facade, ident, node, P.constant, .NotNeeded, .Allowed, .No)
            case .openBracket:
                let functionStart = timesPosition ?? asyncPosition ?? tokenStart
                next([], &facade)
                let propertyName = parseAssignmentExpression(&context, &facade)
                if propertyName.isNull {
                    return fail("Cannot parse computed property name")
                }
                if !handleProductionOrFail(.closeBracket, "]", "end", "computed property name", &facade) {
                    return .null
                }

                if match(.openParen) {
                    let savedParseMode = parseMode
                    parseMode = parseModeForProperty
                    defer { parseMode = savedParseMode }
                    let method = parsePropertyMethod(&context, facade.wellKnownIdentifier(.nullIdentifier), functionStart, &facade)
                    if hasError {
                        return .null
                    }
                    return context.createProperty(
                        &facade,
                        propertyName,
                        method,
                        orType(P.constant, P.computed),
                        .Needed,
                        .No
                    )
                }
                if parseModeForProperty != .MethodMode {
                    return fail("Expected a parenthesis for argument list")
                }

                if !consumeOrFail(.colon, "Expected ':' after property name", &facade) {
                    return .null
                }
                let node = parseAssignmentExpression(&context, &facade)
                if node.isNull {
                    return fail("Cannot parse expression for property declaration")
                }
                context.setEndOffset(&facade, node, Int32(truncatingIfNeeded: lexer.currentOffset))
                return context.createProperty(
                    &facade,
                    propertyName,
                    node,
                    orType(P.constant, P.computed),
                    .NotNeeded,
                    .No
                )
            default: // .dotDotDot
                let spreadLocation = token.location
                let start = token.startPosition
                let divot = token.endPosition
                next([], &facade)
                let elem = parseAssignmentExpression(&context, &facade)
                if elem.isNull {
                    return fail("Cannot parse subject of a spread operation")
                }
                let node = context.createObjectSpreadExpression(&facade, spreadLocation, elem, start, divot, lastTokenEndPosition)
                return context.createProperty(&facade, node, P.spread, .NotNeeded, .No)
            }
        }
    }

    // Parser.cpp:4784
    mutating func parsePropertyMethod<B: TreeBuilder>(
        _ context: inout B,
        _ methodName: JSC.JSParseIdentifier,
        _ functionStart: UInt32,
        _ facade: inout JSC.JSParseFacade
    ) -> B.Expression {
        assert(JSC.isMethodParseMode(parseMode)) // Parser.cpp's ASSERT: a debug-only check, as in the C++.
        let methodLocation = tokenLocation
        var methodInfo = FunctionInfo<B>()
        methodInfo.name = methodName
        if !parseFunctionInfo(&context, .unnamed, false, .None, .Needed, functionStart, &methodInfo, .method, nil, &facade) {
            return fail("Cannot parse this method")
        }
        return context.createMethodDefinition(&facade, methodLocation, methodInfo)
    }

    // Parser.cpp:4795
    mutating func parseGetterSetter<B: TreeBuilder>(
        _ context: inout B,
        _ type: JSC.PropertyNode.`Type`,
        _ getterOrSetterStartOffset: UInt32,
        _ constructorKind: JSC.ConstructorKind,
        _ tag: JSC.ClassElementTag,
        _ facade: inout JSC.JSParseFacade
    ) -> B.Property {
        var stringPropertyName = JSC.JSParseIdentifier()
        var numericPropertyName = 0.0
        var computedPropertyName = B.Expression.null

        let location = tokenLocation

        let matchesPrivateName = match(.privateName)
        if matchSpecIdentifier(&facade) || match(.string) || matchesPrivateName || token.type.rawValue & TokenType.keywordFlag != 0 {
            stringPropertyName = token.data.ident
            if tag == .Static && stringPropertyName.matches(.prototype, &facade) {
                return semanticFail("Cannot declare a static method named 'prototype'")
            }
            if tag == .Instance && stringPropertyName.matches(.constructor, &facade) {
                return semanticFail("Cannot declare a getter or setter named 'constructor'")
            }
            if stringPropertyName.matches(.constructorPrivateField, &facade) {
                return semanticFail("Cannot declare a private accessor named '#constructor'")
            }

            if match(.privateName) {
                if tag == .No {
                    return semanticFail("Cannot declare a private setter or getter outside a class")
                }
            }
            next([], &facade)
        } else if match(.double) || match(.integer) {
            numericPropertyName = token.data.doubleValue
            next([], &facade)
        } else if match(.bigInt) {
            stringPropertyName = facade.makeBigIntDecimalIdentifier(token.data.bigIntString, token.data.radix)
            if stringPropertyName.index == 0 {
                return fail("Cannot parse big int property name")
            }
            next([], &facade)
        } else if consume(.openBracket, [], &facade) {
            computedPropertyName = parseAssignmentExpression(&context, &facade)
            if computedPropertyName.isNull {
                return fail("Cannot parse computed property name")
            }
            if !handleProductionOrFail(.closeBracket, "]", "end", "computed property name", &facade) {
                return .null
            }
        } else {
            return failDueToUnexpectedToken()
        }

        var info = FunctionInfo<B>()
        let accessorMode: JSC.SourceParseMode?
        let kind: Swift.String
        if hasType(type, P.getter) {
            accessorMode = .GetterMode
            kind = "getter"
        } else if hasType(type, P.setter) {
            accessorMode = .SetterMode
            kind = "setter"
        } else if hasType(type, P.privateSetter) {
            accessorMode = .SetterMode
            kind = "private setter"
        } else if hasType(type, P.privateGetter) {
            accessorMode = .GetterMode
            kind = "private getter"
        } else {
            accessorMode = nil
            kind = ""
        }
        if let accessorMode {
            if !match(.openParen) {
                return fail(ErrorMessage.text("Expected a parameter list for \(kind) definition"))
            }
            let savedParseMode = parseMode
            parseMode = accessorMode
            defer { parseMode = savedParseMode }
            if !parseFunctionInfo(
                &context,
                .unnamed,
                false,
                constructorKind,
                .Needed,
                getterOrSetterStartOffset,
                &info,
                .method,
                nil,
                &facade
            ) {
                return fail(ErrorMessage.text("Cannot parse \(kind) definition"))
            }
        }

        if stringPropertyName.index != 0 {
            return context.createGetterOrSetterProperty(&facade, location, type, stringPropertyName, info, tag)
        }

        if !computedPropertyName.isNull {
            return context.createGetterOrSetterProperty(&facade, location, orType(type, P.computed), computedPropertyName, info, tag)
        }

        return context.createGetterOrSetterProperty(&facade, location, type, numericPropertyName, info, tag)
    }

    // Parser.cpp:4859
    mutating func recordPauseLocation(_ position: JSC.JSTextPosition, _ facade: inout JSC.JSParseFacade) {
        if !hasDebuggerParseData {
            return
        }
        if position.offset < 0 {
            return
        }
        facade.appendDebuggerPause(position)
    }

    // Parser.cpp:4871
    mutating func recordFunctionEntryLocation(_ position: JSC.JSTextPosition, _ facade: inout JSC.JSParseFacade) {
        if !hasDebuggerParseData {
            return
        }
        facade.appendDebuggerEntry(position)
    }

    // Parser.cpp:4880
    mutating func recordFunctionLeaveLocation(_ position: JSC.JSTextPosition, _ facade: inout JSC.JSParseFacade) {
        if !hasDebuggerParseData {
            return
        }
        facade.appendDebuggerLeave(position)
    }
}
