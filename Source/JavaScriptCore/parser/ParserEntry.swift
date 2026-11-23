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

// The Swift parser's entry points, which the shell (Parser.h's parse, parseRootNode and
// parseFunctionForFunctionConstructor, through JSC::parseWithSwift in ParserSwiftFacade.cpp) calls for every parse, once
// per Parser<LexerType> construction of the C++: the root is always built with ASTBuilderAdapter, as Parser::parseInner
// builds it with ASTBuilder, and the grammar makes its own SyntaxChecker for the syntax-only passes (lazily parsed
// function bodies, arrow function lookahead), as the C++ templates do. The shell makes the ParsedNode, the ParserError
// and the provider's directives from the result.

// U1 (`input`): the characters belong to the `SourceProvider`'s `StringView` (JSC::parseWithSwift in
// ParserSwiftFacade.cpp takes its span), and the caller's `SourceCode` holds the provider for the whole call, so the
// buffer stays allocated, at its length. Nothing writes it while the span exists: the facade and everything it calls
// only read characters, and the provider's directives are set after this returns. The elements are integers (no invalid
// bit patterns). The span is converted once, at entry, and never escapes: `Lexer` and `Parser` are `~Escapable`.
//
// C7 (`facade`): the `JSParseState` behind the facade lives on the stack of JSC::parseWithSwift, which constructs it
// and passes it once, by reference. The C++ the Swift calls while it is live is the facade's: IdentifierArena, the VM's
// identifier table, SourceProviderCache, RegExpCache and Yarr (syntax check only), the module and debugger data, and
// ASTBuilder. None runs script, none has a callback into the parse, and none holds a pointer back to the state or
// reaches it other than through the facade. The facade type is non-copyable, `~Sendable` and has a user-provided
// destructor (the `static_assert`s in ParserSwiftFacade.h), and Swift cannot construct or relocate it.
//
// FIXME: Receive the characters as a Span once a std::span parameter can become one safely (rdar://186723514).
@_expose(Cxx)
func jscParse8(_ input: JSC.JSParseInput8, _ modes: JSC.JSParseModes, _ facade: inout JSC.JSParseFacade) -> JSC.JSParseResult {
    let characters = unsafe Span<UInt8>(_unsafeCxxSpan: input)
    return parseSource(characters, modes, &facade)
}

/// The same claims as `jscParse8`, for UTF-16 characters.
///
/// FIXME: Receive the characters as a Span once a std::span parameter can become one safely (rdar://186723514).
@_expose(Cxx)
func jscParse16(_ input: JSC.JSParseInput16, _ modes: JSC.JSParseModes, _ facade: inout JSC.JSParseFacade) -> JSC.JSParseResult {
    let characters = unsafe Span<UInt16>(_unsafeCxxSpan: input)
    return parseSource(characters, modes, &facade)
}

/// Parser<LexerType>'s constructor (Parser.cpp:130) and Parser::parse (Parser.h:2192) over the characters of the whole
/// provider; the lexer starts at `modes.startOffset`.
private func parseSource<Unit: LexerCharacter>(
    _ characters: Span<Unit>,
    _ modes: JSC.JSParseModes,
    _ facade: inout JSC.JSParseFacade
) -> JSC.JSParseResult {
    facade.clearErrorMessage()
    var parser = Parser(source: characters, modes: modes, &facade)
    parser.pushRootScope(&facade)

    // ParsedNode::scopeIsFunction: a FunctionNode reparses the body of a function the first pass checked.
    if modes.rootKind == .Function {
        parser.lexer.setIsReparsingFunction()
    }

    let startLocation = parser.tokenLocation
    let parsingContext: ParsingContext = modes.isFunctionConstructor ? .functionConstructor : .normal
    let parametersEndPosition: Int? =
        modes.isFunctionConstructor && modes.functionConstructorParametersEndPosition >= 0
        ? Int(modes.functionConstructorParametersEndPosition) : nil

    var context = ASTBuilderAdapter()
    var result = parser.parseInner(&context, modes.calleeName, parsingContext, parametersEndPosition, &facade)

    // The lexer's message wins over the parser's (Parser::parse's lexErrorMessage).
    let lexError = parser.lexer.sawError
    if lexError {
        parser.lexer.appendErrorMessage(&facade)
    } else if !result.succeeded {
        parser.flushErrorMessage(&facade)
    }
    parser.lexer.clear()

    result.lexerFailed = lexError
    result.hasStackOverflow = parser.hasStackOverflow
    result.startLocation = startLocation
    result.endOffset = UInt32(truncatingIfNeeded: parser.lexer.currentOffset)
    result.tokenType = parser.token.type.cxxValue
    result.tokenLocation = parser.tokenLocation
    result.tokenStartPosition = parser.tokenStartPosition
    result.tokenEndPosition = parser.tokenEndPosition
    result.sourceURLDirective = parser.lexer.sourceURLDirective
    result.sourceMappingURLDirective = parser.lexer.sourceMappingURLDirective
    return result
}

extension Parser {
    /// The rest of Parser<LexerType>'s constructor (Parser.cpp:146-169): the root scope with the parse's modes, and
    /// the first token.
    fileprivate mutating func pushRootScope(_ facade: inout JSC.JSParseFacade) {
        token.startPosition.offset = Int32(bitPattern: modes.startOffset)
        token.endPosition.offset = Int32(bitPattern: modes.startOffset)

        let root = pushScope(&facade)
        let modes = self.modes
        withScope(root) { scope in
            scope.lexicallyScopedFeatures = modes.lexicallyScopedFeatures
            scope.setSourceParseMode(modes.parseMode)
            scope.isEvalContext = modes.rootKind == .Eval
            if modes.rootKind == .Eval {
                scope.evalContextType = modes.evalContextType
            }
            if scope.isFunction {
                scope.constructorKind = modes.constructorKind
            } else {
                assert(modes.constructorKind == .None)
            }
            scope.derivedContextType = modes.derivedContextType
            if modes.derivedContextType != .None {
                scope.expectedSuperBinding = .Needed
            }
        }

        next([], &facade)
    }
}
