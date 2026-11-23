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

// A scope of the parser's stack: its place there and the generation of the Scope pushed there, which makes a
// reference to a popped scope trap. The facade handle of its storage is read from the live Scope, never kept here.
struct ScopeRef: BitwiseCopyable {
    let index: Int
    let generation: UInt32
}

enum FunctionParsePhase {
    case parameters
    case body
}

/// Parser.h's ParserState.
///
/// The counters and `Parser.statementDepth` grow at most once per token or nesting level, so they
/// stay below the source length, at most `Int32.max`: their updates are `&+` and `&-`, as C++'s `int`
/// arithmetic has no check.
struct ParserState {
    var assignmentCount: Int32 = 0
    var nonLHSCount: Int32 = 0
    var nonTrivialExpressionCount: Int32 = 0
    var returnStatementCount: Int32 = 0
    var unaryTokenStackDepth: Int32 = 0
    var functionParsePhase = FunctionParsePhase.body
    var lastIdentifier = JSC.JSParseIdentifier()
    var lastFunctionName = JSC.JSParseIdentifier()
    var lastPrivateName = JSC.JSParseIdentifier()
    var allowAwait = true
    var isParsingClassFieldInitializer = false
    var classFieldInitMasksAsync = false
}

/// One piece of an error message: Parser::logError's arguments, kept as values so that a save point can hold the
/// message and the facade's StringBuilder receives it once, when the parse fails.
enum ErrorMessagePart {
    case text(Swift.String)
    case identifier(JSC.JSParseIdentifier)
    case number(Int64)
    /// The characters of the provider from `start` to `end`.
    case source(start: Int, end: Int)
    /// The message of a regular expression syntax error: Yarr::ErrorCode's raw value.
    case regularExpressionError(UInt8)
}

struct ErrorMessage: ExpressibleByStringLiteral {
    /// A literal message is a pointer and a length, so that the grammar's failure paths build no array; the parts are
    /// made when the message is recorded.
    enum Storage {
        case literal(StaticString)
        case parts([ErrorMessagePart])
    }

    var storage: Storage

    init(stringLiteral value: StaticString) {
        storage = .literal(value)
    }

    init(_ parts: [ErrorMessagePart]) {
        storage = .parts(parts)
    }

    var parts: [ErrorMessagePart] {
        switch storage {
        case .literal(let text): return [.text(text.description)]
        case .parts(let parts): return parts
        }
    }

    var isEmpty: Bool {
        switch storage {
        case .literal(let text): return text.utf8CodeUnitCount == 0
        case .parts(let parts): return parts.isEmpty
        }
    }
}

// The parser: Parser.h's Parser less the grammar, which the grammar files add as generic members over a
// TreeBuilder. The facade is passed to every member that reaches the C++, as it is to the lexer's.
//
// A member the grammar calls is `mutating` (or `@inline(always)`) even when it only reads: the struct is too big to
// pass in registers, and an out-of-line non-mutating call copies all of it into the caller's frame first, a stack
// slot per call site in every recursive grammar function. `mutating` passes its address instead.
struct Parser<Unit: LexerCharacter>: ~Copyable, ~Escapable {
    var lexer: Lexer<Unit>
    var token = Token()
    var lastTokenLocation = JSC.JSTokenLocation()
    var lastTokenType = TokenType.error
    var scopes = UniqueArray<Scope>()
    /// `scopes.count - 1`, kept by pushScope and popScope so that a scope access does not recompute it (-1 while empty).
    var topScope = -1
    /// The generation of the last Scope pushed: each Scope gets the next, so a ScopeRef to a popped one never matches.
    var scopeGeneration: UInt32 = 0
    /// The start positions of the `new` tokens of the member expressions being parsed, innermost last.
    var newTokenStartPositions: [JSC.JSTextPosition] = []
    /// The labels of every scope on `scopes`, outermost first; a scope's are those from its `labelsBase`.
    var labelStack: [ScopeLabelInfo] = []
    /// m_errorMessage; nil until a production fails.
    var errorMessage: ErrorMessage?
    let hasDebuggerParseData: Bool
    let hasFunctionCache: Bool
    let hasModuleScopeData: Bool
    var statementDepth: Int32 = 0
    let functionMode: JSC.FunctionMode
    var immediateParentAllowsFunctionDeclarationInStatement = false
    let parsingBuiltin: Bool
    let isEvalContext: Bool
    var parserState = ParserState()
    var allowsIn = true
    var implementationVisibility: JSC.ImplementationVisibility
    var parseMode: JSC.SourceParseMode
    var constructorKindForTopLevelFunctionExpressions: JSC.ConstructorKind
    let isInsideOrdinaryFunction: Bool
    var seenTaggedTemplateInNonReparsingFunctionMode = false
    var seenPrivateNameUse = false
    var seenArgumentsDotLength = false
    /// m_callOrApplyDepthScope's chain, innermost last.
    var callOrApplyDepthScopes = UniqueArray<CallOrApplyDepthScope>()
    let scriptMode: JSC.JSParserScriptMode
    let superBinding: JSC.SuperBinding
    var hasStackOverflow = false
    let modes: JSC.JSParseModes

    @_lifetime(copy source)
    init(source: Span<Unit>, modes: JSC.JSParseModes, _ facade: inout JSC.JSParseFacade) {
        lexer = Lexer(source: source, modes: modes)
        self.modes = modes
        hasDebuggerParseData = facade.hasDebuggerParseData()
        hasFunctionCache = facade.hasFunctionCache()
        hasModuleScopeData = facade.hasModuleScopeData()
        functionMode = modes.functionMode
        parsingBuiltin = modes.builtinMode == .Builtin
        isEvalContext = modes.rootKind == .Eval
        implementationVisibility = modes.implementationVisibility
        parseMode = modes.parseMode
        constructorKindForTopLevelFunctionExpressions = modes.constructorKindForTopLevelFunctionExpressions
        isInsideOrdinaryFunction = modes.isInsideOrdinaryFunction
        scriptMode = modes.scriptMode
        superBinding = modes.superBinding
    }

    // MARK: Tokens

    @inline(always)
    mutating func next(_ flags: LexerFlags = [], _ facade: inout JSC.JSParseFacade) {
        lastTokenLocation = token.location
        lastTokenType = token.type
        let type = lexer.lex(&token, flags, strictMode, &facade)
        token.type = type
    }

    @inline(always)
    mutating func nextWithoutClearingLineTerminator(_ flags: LexerFlags = [], _ facade: inout JSC.JSParseFacade) {
        lastTokenLocation = token.location
        lastTokenType = token.type
        let type = lexer.lexWithoutClearingLineTerminator(&token, flags, strictMode, &facade)
        token.type = type
    }

    @inline(always)
    mutating func nextExpectIdentifier(_ flags: LexerFlags = [], _ facade: inout JSC.JSParseFacade) {
        next(flags.union(.ignoreReservedWords), &facade)
    }

    @inline(always)
    func nextTokenIsColon() -> Bool {
        lexer.nextTokenIsColon()
    }

    @inline(always)
    mutating func consume(_ expected: TokenType, _ flags: LexerFlags = [], _ facade: inout JSC.JSParseFacade) -> Bool {
        let result = token.type == expected
        if result {
            next(flags, &facade)
        }
        return result
    }

    @inline(always)
    func match(_ expected: TokenType) -> Bool {
        token.type == expected
    }

    @inline(always)
    mutating func matchAndUpdate(_ expected: TokenType, _ token: Token) -> Bool {
        if match(expected) {
            self.token = token
            return true
        }
        return false
    }

    @inline(always)
    func matchContextualKeyword(_ name: JSC.JSParseWellKnownName, _ facade: inout JSC.JSParseFacade) -> Bool {
        token.type == .identifier && token.data.ident.matches(name, &facade) && !token.data.escaped
    }

    @inline(always)
    func matchIdentifierOrKeyword() -> Bool {
        token.type == .identifier || token.type.rawValue & TokenType.keywordFlag != 0
    }

    var tokenStart: UInt32 { UInt32(bitPattern: token.startPosition.offset) }
    var tokenStartPosition: JSC.JSTextPosition { token.startPosition }
    var tokenEndPosition: JSC.JSTextPosition { token.endPosition }
    var tokenLocation: JSC.JSTokenLocation { token.location }
    /// JSTextPosition(m_lastTokenLocation.endOffset): the offset alone.
    var lastTokenEndPosition: JSC.JSTextPosition { textPosition(Int(lastTokenLocation.endOffset)) }

    /// autoSemiColon: a semicolon, or the end of a statement that automatic semicolon insertion allows.
    @inline(always)
    mutating func autoSemiColon(_ facade: inout JSC.JSParseFacade) -> Bool {
        if token.type == .semicolon {
            next([], &facade)
            return true
        }
        return allowAutomaticSemicolon
    }

    var allowAutomaticSemicolon: Bool {
        match(.closeBrace) || match(.eof) || lexer.hasLineTerminatorBeforeToken
    }

    var matchSemicolon: Bool { match(.semicolon) }

    // MARK: Identifiers

    func isLETMaskedAsIDENT(_ facade: inout JSC.JSParseFacade) -> Bool {
        match(.identifier) && token.data.ident.matches(.letKeyword, &facade)
    }

    func isYIELDMaskedAsIDENT(_ inGenerator: Bool, _ facade: inout JSC.JSParseFacade) -> Bool {
        match(.identifier) && token.data.ident.matches(.yieldKeyword, &facade) && !inGenerator
    }

    func isPossiblyEscapedLet(_ token: Token, _ facade: inout JSC.JSParseFacade) -> Bool {
        token.type == .letKeyword || (token.type == .escapedKeyword && token.data.ident.matches(.letKeyword, &facade))
    }

    func isPossiblyEscapedAwait(_ token: Token, _ facade: inout JSC.JSParseFacade) -> Bool {
        token.type == .awaitKeyword || (token.type == .escapedKeyword && token.data.ident.matches(.awaitKeyword, &facade))
    }

    // isDisallowedIdentifierLet, isDisallowedIdentifierAwait, isDisallowedIdentifierYield.
    mutating func isDisallowedIdentifierLet(_ token: Token, _ facade: inout JSC.JSParseFacade) -> Bool {
        isPossiblyEscapedLet(token, &facade) && strictMode
    }

    mutating func isDisallowedIdentifierAwait(_ token: Token, _ facade: inout JSC.JSParseFacade) -> Bool {
        isPossiblyEscapedAwait(token, &facade) && !canUseIdentifierAwait
    }

    mutating func isDisallowedIdentifierYield(_ token: Token, _ facade: inout JSC.JSParseFacade) -> Bool {
        token.type == .yieldKeyword && (strictMode || currentIsGeneratorFunction)
    }

    var canUseIdentifierAwait: Bool {
        parserState.allowAwait && !currentIsAsyncFunction && !currentIsStaticBlock && scriptMode != .Module
    }

    var isModuleParseMode: Bool { parseMode == .ModuleAnalyzeMode || parseMode == .ModuleEvaluateMode }

    // MARK: Errors

    var hasError: Bool { errorMessage != nil }

    /// Parser::logError: records the message of the first failure; a later one does not replace it.
    @inline(never)
    mutating func logError(_ message: ErrorMessage) {
        if hasError {
            return
        }
        errorMessage = message
    }

    /// updateErrorMessage and setErrorMessage: replace the message.
    @inline(never)
    mutating func setErrorMessage(_ message: ErrorMessage) {
        errorMessage = message
    }

    /// logError(false, args...): the message and a full stop.
    @inline(never)
    mutating func logSemanticError(_ message: ErrorMessage) {
        if hasError {
            return
        }
        var parts = message.parts
        parts.append(.text("."))
        errorMessage = ErrorMessage(parts)
    }

    /// handleErrorToken and logError(true, args...): the unexpected token, a full stop and the message; a token that
    /// is the end of the script or an error reports itself alone.
    @inline(never)
    mutating func logTokenError(_ message: ErrorMessage) {
        if hasError {
            return
        }
        var parts = unexpectedTokenMessage().parts
        if token.type != .eof && !token.type.canBeError {
            parts.append(.text(". "))
            parts.append(contentsOf: message.parts)
            parts.append(.text("."))
        }
        errorMessage = ErrorMessage(parts)
    }

    /// failWithMessage, failIfFalse, failIfTrue, consumeOrFail and matchOrFail return this from the production: the
    /// error is logged with the token and the production's null is returned, as the macros `return 0`.
    @inline(never)
    mutating func fail<Result: TreeHandle>(_ message: ErrorMessage) -> Result {
        logTokenError(message)
        return .null
    }

    /// failDueToUnexpectedToken: logError(true).
    @inline(never)
    mutating func failDueToUnexpectedToken<Result: TreeHandle>() -> Result {
        if !hasError {
            errorMessage = unexpectedTokenMessage()
        }
        return .null
    }

    /// semanticFail, semanticFailIfTrue, semanticFailIfFalse and the IfStrict variants: the message without the token.
    @inline(never)
    mutating func semanticFail<Result: TreeHandle>(_ message: ErrorMessage) -> Result {
        logSemanticError(message)
        return .null
    }

    /// propagateError: a production that returned null returns null.
    @inline(always)
    var propagate: Bool { hasError }

    /// The stack depth check of failIfStackOverflow (Parser.h's canRecurse).
    @inline(always)
    mutating func canRecurse(_ facade: inout JSC.JSParseFacade) -> Bool {
        facade.isSafeToRecurse()
    }

    /// failWithStackOverflow.
    @inline(never)
    mutating func failForStackOverflow<Result: TreeHandle>() -> Result {
        hasStackOverflow = true
        logSemanticError("Stack exhausted")
        return .null
    }

    /// Appends the message to the facade's StringBuilder; the empty message is "Unparseable script", as
    /// setErrorMessage makes it.
    func flushErrorMessage(_ facade: inout JSC.JSParseFacade) {
        guard let message = errorMessage, !message.isEmpty else {
            appendErrorText("Unparseable script", &facade)
            return
        }
        for part in message.parts {
            switch part {
            case .text(let text):
                appendErrorText(text, &facade)
            case .identifier(let identifier):
                facade.appendErrorIdentifier(identifier)
            case .number(let number):
                facade.appendErrorNumber(number)
            case .source(let start, let end):
                Unit.appendPrintedErrorCharacters(charactersBeforeFirstNUL(lexer.tokenCharacters(start, end)), &facade)
            case .regularExpressionError(let code):
                facade.appendRegularExpressionErrorMessage(code)
            }
        }
    }

    private func appendErrorText(_ text: Swift.String, _ facade: inout JSC.JSParseFacade) {
        facade.appendErrorCharacters8(text.utf8.span)
    }

    /// The characters before the first NUL, or all of them: Parser::logError prints a token through a C string
    /// (printInternal of a StringView), which ends at the first NUL.
    @_lifetime(copy characters)
    private func charactersBeforeFirstNUL(_ characters: Span<Unit>) -> Span<Unit> {
        var count = 0
        while count < characters.count && characters[count] != 0 {
            count += 1
        }
        return characters.extracting(first: count)
    }

    // MARK: Scopes

    var currentScopeRef: ScopeRef? {
        topScope < 0 ? nil : scopeRef(at: topScope)
    }

    // The index in `scopes` of the scope `scope` refers to; traps when it has been popped. Callers read fields in
    // place with `scopes[index]`, so no `Scope` is copied.
    @inline(always)
    func scopeIndex(_ scope: ScopeRef) -> Int {
        precondition(isLive(scope))
        return scope.index
    }

    /// Whether `scope` is still on the stack.
    ///
    /// One unsigned range test covers the index's sign and bound, so the
    /// subscript's own bounds check folds into it and a handle check is one trap site rather than two.
    @inline(always)
    func isLive(_ scope: ScopeRef) -> Bool {
        UInt(bitPattern: scope.index) < UInt(bitPattern: scopes.count) && scopes[scope.index].generation == scope.generation
    }

    // `topScope` is always `scopes.count - 1` (pushScope sets it after the append, popScope sets it after removeLast),
    // so the flags of the current scope read the last element: the emptiness test is the only check, where
    // `topScope >= 0 && scopes[topScope]` left a bounds trap at every inlined use.
    var currentIsGeneratorFunction: Bool {
        let n = scopes.count
        return n > 0 && scopes[n - 1].isGeneratorFunction
    }
    var currentIsAsyncFunction: Bool {
        let n = scopes.count
        return n > 0 && scopes[n - 1].isAsyncFunction
    }
    var currentIsStaticBlock: Bool {
        let n = scopes.count
        return n > 0 && scopes[n - 1].isStaticBlock
    }

    /// Mutates the scope `scope` refers to; traps when it has been popped.
    @inline(always)
    mutating func withScope<R>(_ scope: ScopeRef, _ body: (inout Scope) -> R) -> R {
        precondition(isLive(scope))
        return body(&scopes[scope.index])
    }

    /// The current scope; the stack is not empty once the parse has pushed its root scope.
    var current: ScopeRef {
        scopeRef(at: topScope)
    }

    func containingScope(_ scope: ScopeRef) -> ScopeRef? {
        scope.index == 0 ? nil : scopeRef(at: scope.index - 1)
    }

    func scopeRef(at index: Int) -> ScopeRef {
        ScopeRef(index: index, generation: scopes[index].generation)
    }

    var strictMode: Bool {
        let n = scopes.count
        return n > 0 && scopes[n - 1].strictMode
    }
    var isValidStrictMode: Bool {
        let index = topScope
        if !scopes[index].isValidStrictMode {
            return false
        }

        // In the case of Generator or Async function bodies, also check the wrapper function, whose name or
        // arguments may be invalid.
        if (scopes[index].isGeneratorFunctionBoundary || scopes[index].isAsyncFunctionBoundary) && index > 0 {
            return scopes[index - 1].isValidStrictMode
        }
        return true
    }

    mutating func declareParameter(_ ident: JSC.JSParseIdentifier, _ facade: inout JSC.JSParseFacade) -> DeclarationResult {
        scopes[topScope].declareParameter(ident, &facade)
    }

    /// Scope::hasContainingScope.
    private func hasContainingScope(_ index: Int) -> Bool {
        index > 0 && !scopes[index].isFunctionBoundary
    }

    func currentVariableScope() -> ScopeRef {
        var index = topScope
        while !scopes[index].allowsVarDeclarations {
            index -= 1
        }
        return scopeRef(at: index)
    }

    func currentLexicalDeclarationScope() -> ScopeRef {
        var index = topScope
        while !scopes[index].allowsLexicalDeclarations {
            index -= 1
        }
        return scopeRef(at: index)
    }

    mutating func currentFunctionScope() -> ScopeRef {
        var index = topScope
        // The unsigned test is the subscript's bounds check, hoisted so the loop has none of its own (`topScope` is
        // always in range: it is `scopes.count - 1`).
        while index > 0 && UInt(bitPattern: index) < UInt(bitPattern: scopes.count) && !scopes[index].isFunctionBoundary {
            index -= 1
        }
        // When reaching the top level scope (it can be non function scope), we return it.
        return scopeRef(at: index)
    }

    mutating func findPrivateNameScope() -> ScopeRef? {
        var index = topScope
        while index > 0 && !scopes[index].isPrivateNameScope {
            index -= 1
        }
        return scopes[index].isPrivateNameScope ? scopeRef(at: index) : nil
    }

    mutating func closestParentOrdinaryFunctionNonLexicalScope() -> ScopeRef {
        var index = topScope
        while index > 0 {
            if scopes[index].isFunctionBoundary && !scopes[index].isGeneratorFunctionBoundary
                && !scopes[index].isAsyncFunctionBoundary && !scopes[index].isArrowFunctionBoundary
            {
                break
            }
            index -= 1
        }
        // When reaching the top level scope (it can be non ordinary function scope), we return it.
        return scopeRef(at: index)
    }

    // Walk to the closest scope that has its own `arguments` binding (or the top-level
    // scope). Arrow functions and lexical scopes are transparent for `arguments`.
    func closestScopeOwningArguments() -> ScopeRef {
        var index = topScope
        while index > 0 {
            if scopes[index].isFunctionBoundary && !scopes[index].isArrowFunctionBoundary {
                break
            }
            index -= 1
        }
        return scopeRef(at: index)
    }

    func closestClassScopeOrTopLevelScope() -> ScopeRef {
        var index = topScope
        while index > 0 && !scopes[index].isClassScope {
            index -= 1
        }
        return scopeRef(at: index)
    }

    mutating func pushScope(_ facade: inout JSC.JSParseFacade) -> ScopeRef {
        var implementationVisibility = self.implementationVisibility
        var lexicallyScopedFeatures = JSC.LexicallyScopedFeatures(0)
        var isFunction = false
        var isGeneratorFunction = false
        var isArrowFunction = false
        var isAsyncFunction = false
        var isStaticBlock = false
        if topScope >= 0 {
            let p = topScope
            implementationVisibility = scopes[p].implementationVisibility
            lexicallyScopedFeatures = scopes[p].lexicallyScopedFeatures
            isFunction = scopes[p].isFunction
            isGeneratorFunction = scopes[p].isGeneratorFunction
            isArrowFunction = scopes[p].isArrowFunction
            isAsyncFunction = scopes[p].isAsyncFunction
            isStaticBlock = scopes[p].isStaticBlock
        }
        let storage = facade.pushScope()
        scopeGeneration += 1
        scopes.append(
            Scope(
                storage: storage,
                generation: scopeGeneration,
                implementationVisibility: implementationVisibility,
                lexicallyScopedFeatures: lexicallyScopedFeatures,
                isFunction: isFunction,
                isGeneratorFunction: isGeneratorFunction,
                isArrowFunction: isArrowFunction,
                isAsyncFunction: isAsyncFunction,
                isStaticBlock: isStaticBlock,
                labelsBase: labelStack.count
            )
        )
        topScope = scopes.count - 1
        return ScopeRef(index: topScope, generation: scopeGeneration)
    }

    mutating func resetImplementationVisibilityIfNeeded() {
        // Find the closest function boundary that is not the current scope (if the current scope
        // is also a function boundary). If the implementation visibility of that scope is not
        // recursive, reset the implementation visibility of the current scope.

        let last = topScope
        if !scopes[last].isFunctionBoundary {
            return
        }

        var index = last - 1
        while index >= 0 {
            if scopes[index].isFunctionBoundary {
                if scopes[index].implementationVisibility != .PrivateRecursive {
                    scopes[last].resetImplementationVisibility()
                }
                break
            }
            index -= 1
        }
    }

    // popScopeInternal. The lexical environment and the function declarations are taken into handles for a node
    // when `takeContainers`, which the grammar passes as `Builder.createsAST`; otherwise they go with the storage, as
    // SyntaxChecker drops them. `hasPrecomputedFreeVariables` says that the facade's recorded cache item holds the
    // free variables.
    mutating func popScope(
        _ scope: ScopeRef,
        shouldTrackClosedVariables: Bool,
        takeContainers: Bool,
        hasPrecomputedFreeVariables: Bool = false,
        _ facade: inout JSC.JSParseFacade
    ) -> (lexicalVariables: JSC.JSParseEnvironment, functionDeclarations: JSC.JSParseFunctionStack) {
        precondition(scope.index == topScope && isLive(scope))
        assert(scopes.count > 1)
        let last = scope.index
        let parent = last - 1

        scopes[last].finalizeLexicalEnvironment(&facade)

        collectFreeVariables(into: parent, from: last, shouldTrackClosedVariables, hasPrecomputedFreeVariables, &facade)

        if scopes[last].hasSloppyModeFunctionHoistingCandidates(&facade) {
            facade.bubbleSloppyModeFunctionHoistingCandidates(
                scopes[last].storage,
                scopes[parent].storage,
                scopes[last].isSimpleCatchParameterScope
            )
        }

        if scopes[last].isArrowFunction {
            scopes[last].setInnerArrowFunctionUsesEvalAndUseArgumentsIfNeeded(&facade)
        }

        if !(scopes[last].isFunctionBoundary && !scopes[last].isArrowFunctionBoundary) {
            scopes[parent].mergeInnerArrowFunctionFeatures(scopes[last].innerArrowFunctionFeatures)
        }

        if !scopes[last].isFunctionBoundary && scopes[last].needsFullActivation {
            scopes[parent].setNeedsFullActivation()
        }
        var result = (lexicalVariables: JSC.JSParseEnvironment(), functionDeclarations: JSC.JSParseFunctionStack())
        if takeContainers {
            result = (facade.takeEnvironment(scopes[last].storage, .Lexical), facade.takeFunctionDeclarations(scopes[last].storage))
        }
        facade.popScope(scopes[last].storage)
        // Only when the scope pushed labels: removeSubrange on the shared empty array takes the non-unique path, which
        // makes a new buffer on every pop.
        if labelStack.count > scopes[topScope].labelsBase {
            labelStack.removeSubrange(scopes[topScope].labelsBase...)
        }
        _ = scopes.removeLast()
        topScope = last - 1
        return result
    }

    /// Scope::collectFreeVariablesFrom, the flags half: the facade moves the variables.
    private mutating func collectFreeVariables(
        into parent: Int,
        from nested: Int,
        _ shouldTrackClosedVariables: Bool,
        _ hasPrecomputedFreeVariables: Bool,
        _ facade: inout JSC.JSParseFacade
    ) {
        let nestedUsesEval = scopes[nested].usesEval
        let nestedUsesImportMeta = scopes[nested].usesImportMeta
        scopes[parent].propagateFlags(usesEval: nestedUsesEval, usesImportMeta: nestedUsesImportMeta)
        // Only filter out the arguments when the scope that we are collecting from is a function with arguments of its
        // own: not an arrow function, nor a generator or async function body, whose arguments are the wrapper's.
        let nestedIsFunctionBoundary = scopes[nested].isFunctionBoundary
        let filterArguments = nestedIsFunctionBoundary && scopes[nested].hasArguments && !scopes[nested].isArrowFunctionBoundary
        facade.collectFreeVariables(
            scopes[parent].storage,
            scopes[nested].storage,
            shouldTrackClosedVariables,
            filterArguments,
            nestedIsFunctionBoundary,
            scopes[nested].isLexicalScope
        )
        // The facade takes the precomputed free variables from the cache item recordCachedFunction made.
        assert(!hasPrecomputedFreeVariables || facade.hasRecordedCacheParameters(scopes[nested].storage))
    }

    // MARK: Declarations

    @inline(never)
    mutating func declareHoistedVariable(_ ident: JSC.JSParseIdentifier, _ facade: inout JSC.JSParseFacade) -> DeclarationResult {
        var index = topScope
        while true {
            // Annex B.3.5 exempts `try {} catch (e) { var e; }` from being a syntax error.
            if scopes[index].hasLexicallyDeclaredVariable(ident, &facade) && !scopes[index].isSimpleCatchParameterScope {
                return .invalidDuplicateDeclaration
            }

            if scopes[index].allowsVarDeclarations {
                return scopes[index].declareVariable(ident, &facade)
            }
            scopes[index].addVariableBeingHoisted(ident, &facade)
            index -= 1
            assert(index >= 0)
        }
    }

    mutating func declareVariable(
        _ ident: JSC.JSParseIdentifier,
        _ type: DeclarationType = .varDeclaration,
        _ importType: DeclarationImportType = .notImported,
        _ facade: inout JSC.JSParseFacade
    ) -> DeclarationResult {
        if type == .varDeclaration {
            return declareHoistedVariable(ident, &facade)
        }

        assert(type == .letDeclaration || type == .constDeclaration || type == .usingDeclaration || type == .awaitUsingDeclaration)
        // Lexical variables declared at a top level scope that shadow arguments or vars are not allowed.
        if !lexer.isReparsingFunction && statementDepth == 1
            && (hasDeclaredParameter(ident, &facade) || hasDeclaredVariable(ident, &facade))
        {
            return .invalidDuplicateDeclaration
        }

        let scope = currentLexicalDeclarationScope()
        if scopes[scope.index].isCatchBlockScope && scopes[scope.index - 1].hasLexicallyDeclaredVariable(ident, &facade) {
            return .invalidDuplicateDeclaration
        }

        return withScope(scope) {
            $0.declareLexicalVariable(
                ident,
                isConstant: type == .constDeclaration,
                importType: importType,
                isUsing: type == .usingDeclaration || type == .awaitUsingDeclaration,
                isAwaitUsing: type == .awaitUsingDeclaration,
                &facade
            )
        }
    }

    mutating func declareFunction(
        _ ident: JSC.JSParseIdentifier,
        _ facade: inout JSC.JSParseFacade
    ) -> (result: DeclarationResult, scope: ScopeRef) {
        if statementDepth == 1 && !scopes[topScope].isModuleCode {
            // Functions declared at the top-most scope (both in sloppy and strict mode) are declared as vars
            // for backwards compatibility, allowing us to declare functions with the same name more than once, except
            // Module code. Please see https://webkit.org/b/263269 for detailed explanation and ECMA-262 references.
            let scope = currentVariableScope()
            return (withScope(scope) { $0.declareFunctionAsVar(ident, &facade) }, scope)
        }

        let lexicalVariableScope = currentLexicalDeclarationScope()
        if scopes[lexicalVariableScope.index].isCatchBlockScope
            && scopes[lexicalVariableScope.index - 1].hasLexicallyDeclaredVariable(ident, &facade)
        {
            return (.invalidDuplicateDeclaration, lexicalVariableScope)
        }

        let isFunctionDeclaration = parseMode == .NormalFunctionMode
        let result = withScope(lexicalVariableScope) {
            $0.declareFunctionAsLet(ident, isFunctionDeclaration: isFunctionDeclaration, &facade)
        }
        return (result, lexicalVariableScope)
    }

    @inline(never)
    mutating func hasDeclaredVariable(_ ident: JSC.JSParseIdentifier, _ facade: inout JSC.JSParseFacade) -> Bool {
        scopes[currentVariableScope().index].hasDeclaredVariable(ident, &facade)
    }

    @inline(never)
    mutating func hasDeclaredParameter(_ ident: JSC.JSParseIdentifier, _ facade: inout JSC.JSParseFacade) -> Bool {
        // FIXME: hasDeclaredParameter() is not valid during reparsing of generator or async function bodies, because their formal
        // parameters are declared in a scope unavailable during reparsing. Note that it is redundant to call this function during
        // reparsing anyways, as the function is already guaranteed to have valid syntax.
        var index = topScope
        while !scopes[index].allowsVarDeclarations {
            index -= 1
        }
        if scopes[index].isGeneratorFunctionBoundary || scopes[index].isAsyncFunctionBoundary {
            // The formal parameters which need to be verified for Generators and Async Function bodies occur
            // in the outer wrapper function, so pick the outer scope here.
            index -= 1
            assert(index >= 0)
        }
        return scopes[index].hasDeclaredParameter(ident, &facade)
    }

    mutating func exportName(_ ident: JSC.JSParseIdentifier, _ facade: inout JSC.JSParseFacade) -> Bool {
        assert(scopes.count == 1)
        assert(hasModuleScopeData)
        return facade.moduleExportName(ident)
    }

    func findCachedFunctionInfo(
        _ scope: ScopeRef,
        _ openBracePosition: Int32,
        _ facade: inout JSC.JSParseFacade
    ) -> JSC.JSParseCachedFunction? {
        guard hasFunctionCache else {
            return nil
        }
        let info = facade.findCachedFunction(scopes[scopeIndex(scope)].storage, openBracePosition)
        return info.found ? info : nil
    }

    // MARK: Loops and labels

    mutating func startLoop() { scopes[topScope].startLoop() }
    mutating func endLoop() { scopes[topScope].endLoop() }
    mutating func startSwitch() { scopes[topScope].startSwitch() }
    mutating func endSwitch() { scopes[topScope].endSwitch() }
    mutating func setStrictMode() { scopes[topScope].setStrictMode() }
    var breakIsValid: Bool {
        mutating get {
            var index = topScope
            while !scopes[index].breakIsValid {
                if !hasContainingScope(index) || scopes[index].isStaticBlockBoundary {
                    return false
                }
                index -= 1
            }
            return true
        }
    }
    var continueIsValid: Bool {
        mutating get {
            var index = topScope
            while !scopes[index].continueIsValid {
                if !hasContainingScope(index) || scopes[index].isStaticBlockBoundary {
                    return false
                }
                index -= 1
            }
            return true
        }
    }

    mutating func pushLabel(_ label: JSC.JSParseIdentifier, isLoop: Bool) {
        labelStack.append(ScopeLabelInfo(label: label, isLoop: isLoop))
    }

    mutating func popLabel(_ scope: ScopeRef) {
        precondition(isLive(scope))
        assert(labelStack.count > scopes[scope.index].labelsBase)
        labelStack.removeLast()
    }

    mutating func label(_ label: JSC.JSParseIdentifier, _ facade: inout JSC.JSParseFacade) -> ScopeLabelInfo? {
        var index = topScope
        while hasContainingScope(index) {
            index -= 1
        }
        // The labels of the scopes from the current one to the enclosing function boundary, innermost first.
        var i = labelStack.count
        let base = scopes[index].labelsBase
        while i > base {
            i -= 1
            if facade.sameIdentifier(labelStack[i].label, label) {
                return labelStack[i]
            }
        }
        return nil
    }
}

/// Parser.h's CallOrApplyDepthScope, without the pointers: the parser's stack of them.
struct CallOrApplyDepthScope {
    var depth: UInt16
    var depthOfInnermostChild: UInt16

    var distanceToInnermostChild: UInt16 {
        assert(depthOfInnermostChild >= depth)
        return depthOfInnermostChild - depth
    }
}

// MARK: Save points and identifier predicates (appended by slice D)

extension Parser {
    /// Parser::createSavePoint: the parser state (with the builder's unary token stack depth) and the lexer's.
    mutating func createSavePoint<B: TreeBuilder>(_ context: inout B, _ facade: inout JSC.JSParseFacade) -> SavePoint {
        assert(!hasError)
        var state = parserState
        state.unaryTokenStackDepth = context.unaryTokenStackDepth(&facade)
        return SavePoint(
            parserState: state,
            lexerState: LexerState(
                startOffset: token.startPosition.offset,
                lastTokenLocation: lastTokenLocation,
                hasLineTerminatorBeforeToken: lexer.hasLineTerminatorBeforeToken,
                lastTokenType: lastTokenType
            )
        )
    }

    /// Parser::restoreSavePoint: restoreLexerState (which lexes the token again), restoreParserState, and the error
    /// message cleared.
    mutating func restoreSavePoint<B: TreeBuilder>(_ context: inout B, _ savePoint: SavePoint, _ facade: inout JSC.JSParseFacade) {
        lexer.restore(
            Lexer<Unit>
                .SavePoint(
                    offset: Int(savePoint.lexerState.startOffset),
                    hasLineTerminatorBeforeToken: savePoint.lexerState.hasLineTerminatorBeforeToken
                )
        )
        lastTokenType = savePoint.lexerState.lastTokenType
        token.type = savePoint.lexerState.lastTokenType
        token.startPosition.offset = Int32(bitPattern: savePoint.lexerState.lastTokenLocation.startOffset)
        token.endPosition.offset = Int32(bitPattern: savePoint.lexerState.lastTokenLocation.endOffset)
        nextWithoutClearingLineTerminator([], &facade)
        parserState = savePoint.parserState
        context.setUnaryTokenStackDepth(&facade, parserState.unaryTokenStackDepth)
        errorMessage = nil
    }

    /// Inlined: a call takes `self` by value, a copy of the whole parser into the caller's frame on every call site.
    @inline(always)
    func isAllowedIdentifierLet(_ token: Token, _ facade: inout JSC.JSParseFacade) -> Bool {
        isPossiblyEscapedLet(token, &facade) && !strictMode
    }

    func isPossiblyEscapedYield(_ token: Token, _ facade: inout JSC.JSParseFacade) -> Bool {
        token.type == .yieldKeyword || (token.type == .escapedKeyword && token.data.ident.matches(.yieldKeyword, &facade))
    }

    var canUseIdentifierYield: Bool {
        !strictMode && !currentIsGeneratorFunction
    }

    /// Inlined: a call takes `self` by value, a copy of the whole parser into the caller's frame on every call site.
    @inline(always)
    func isAllowedIdentifierYield(_ token: Token, _ facade: inout JSC.JSParseFacade) -> Bool {
        isPossiblyEscapedYield(token, &facade) && canUseIdentifierYield
    }

    /// Inlined, as isAllowedIdentifierLet.
    @inline(always)
    func matchSpecIdentifier(_ facade: inout JSC.JSParseFacade) -> Bool {
        match(.identifier) || isAllowedIdentifierLet(token, &facade) || isAllowedIdentifierYield(token, &facade)
            || isPossiblyEscapedAwait(token, &facade)
    }

    mutating func disallowedIdentifierLetReason() -> Swift.String {
        assert(strictMode)
        return "in strict mode"
    }

    mutating func disallowedIdentifierAwaitReason() -> Swift.String {
        if !parserState.allowAwait || currentIsAsyncFunction {
            return "in an async function"
        }
        if currentIsStaticBlock {
            return "in a static block"
        }
        if scriptMode == .Module {
            return "in a module"
        }
        fatalError("not reached")
    }

    mutating func disallowedIdentifierYieldReason() -> Swift.String {
        if strictMode {
            return "in strict mode"
        }
        if currentIsGeneratorFunction {
            return "in a generator function"
        }
        fatalError("not reached")
    }
}

// MARK: Free variables of a nested scope (appended by slice C)

extension Parser {
    /// Scope::collectFreeVariablesFrom(nestedScope, shouldTrackClosedVariables) between two scopes of the stack: parseFunctionInfo
    /// moves the free variables of the parameter expressions to the parent before the body's declarations hide them.
    mutating func collectFreeVariablesFromNestedScope(
        into parent: ScopeRef,
        from nested: ScopeRef,
        _ shouldTrackClosedVariables: Bool,
        _ facade: inout JSC.JSParseFacade
    ) {
        precondition(isLive(parent))
        precondition(isLive(nested))
        collectFreeVariables(into: parent.index, from: nested.index, shouldTrackClosedVariables, false, &facade)
    }
}
