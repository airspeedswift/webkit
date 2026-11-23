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

enum SourceElementsMode {
    case checkForStrictMode
    case dontCheckForStrictMode
}

enum FunctionBodyType {
    case arrowFunctionBodyExpression
    case arrowFunctionBodyBlock
    case standardFunctionBodyBlock
}

enum FunctionNameRequirements {
    case none
    case named
    case unnamed
}

enum DestructuringKind {
    case destructureToVariables
    case destructureToLet
    case destructureToConst
    case destructureToCatchParameters
    case destructureToParameters
    case destructureToExpressions
}

enum DeclarationType {
    case varDeclaration
    case letDeclaration
    case constDeclaration
    case usingDeclaration
    case awaitUsingDeclaration
}

enum DeclarationImportType {
    case imported
    case importedNamespace
    case notImported
}

enum DeclarationDefaultContext {
    case standard
    case exportDefault
}

enum ArgumentType {
    case normal
    case spread
}

struct DeclarationResult: OptionSet {
    let rawValue: UInt8

    static let valid: DeclarationResult = []
    static let invalidStrictMode = DeclarationResult(rawValue: 1 << 0)
    static let invalidDuplicateDeclaration = DeclarationResult(rawValue: 1 << 1)
    static let invalidPrivateStaticNonStatic = DeclarationResult(rawValue: 1 << 2)
}

/// VariableEnvironmentEntry's traits, as the facade's environment members take and report them.
struct VariableTraits: OptionSet {
    let rawValue: UInt16

    init(rawValue: UInt16) {
        self.rawValue = rawValue
    }

    init(_ trait: JSC.JSParseVariableTrait) {
        rawValue = trait.rawValue
    }

    static let captured = VariableTraits(.Captured)
    static let const = VariableTraits(.Const)
    static let `var` = VariableTraits(.Var)
    static let `let` = VariableTraits(.Let)
    static let exported = VariableTraits(.Exported)
    static let imported = VariableTraits(.Imported)
    static let importedNamespace = VariableTraits(.ImportedNamespace)
    static let function = VariableTraits(.Function)
    static let parameter = VariableTraits(.Parameter)
    static let sloppyModeHoistedFunction = VariableTraits(.SloppyModeHoistedFunction)
    static let functionDeclaration = VariableTraits(.FunctionDeclaration)
    static let using = VariableTraits(.Using)
}

extension JSC.JSParseIdentifier {
    /// Whether this is the VM's name `name` (Parser.h's comparisons with vm.propertyNames).
    @inline(always)
    func matches(_ name: JSC.JSParseWellKnownName, _ facade: inout JSC.JSParseFacade) -> Bool {
        facade.isWellKnownIdentifier(self, name)
    }

    @inline(always)
    func isEvalOrArguments(_ facade: inout JSC.JSParseFacade) -> Bool {
        matches(.eval, &facade) || matches(.arguments, &facade)
    }

    func isStrictModeReservedWord(_ facade: inout JSC.JSParseFacade) -> Bool {
        matches(.implementsKeyword, &facade) || matches(.interfaceKeyword, &facade) || matches(.letKeyword, &facade)
            || matches(.packageKeyword, &facade) || matches(.privateKeyword, &facade) || matches(.protectedKeyword, &facade)
            || matches(.publicKeyword, &facade) || matches(.staticKeyword, &facade) || matches(.yieldKeyword, &facade)
    }
}

struct ScopeLabelInfo {
    var label: JSC.JSParseIdentifier
    var isLoop: Bool
}

// One scope of the parse: Parser.h's Scope. Its flags and counters are here; its C++ containers (the variable
// environments, the name sets, the used variables, the function declarations) are in the facade's storage for
// `storage`, the scope's depth. It is not copyable: a Scope exists only on the parser's stack, from its push to its
// pop, so a storage handle read from one names a live scope.
struct Scope: ~Copyable {
    let storage: JSC.JSParseScope
    /// The parser's count of pushes when this was pushed; a ScopeRef must carry the same.
    let generation: UInt32
    private(set) var implementationVisibility: JSC.ImplementationVisibility
    var lexicallyScopedFeatures: JSC.LexicallyScopedFeatures
    private(set) var shadowsArguments = false
    private(set) var usesEval = false
    private(set) var usesImportMeta = false
    private(set) var needsFullActivation = false
    private(set) var hasDirectSuper = false
    private(set) var needsSuperBinding = false
    private(set) var allowsVarDeclarations = true
    private(set) var allowsLexicalDeclarations = true
    private(set) var isFunction: Bool
    fileprivate(set) var isGeneratorFunction: Bool
    private(set) var isGeneratorFunctionBoundary = false
    private(set) var isArrowFunction: Bool
    private(set) var isArrowFunctionBoundary = false
    private(set) var isAsyncFunction: Bool
    private(set) var isAsyncFunctionBoundary = false
    private(set) var isLexicalScope = false
    private(set) var isGlobalCode = false
    private(set) var isModuleCode = false
    private(set) var isSimpleCatchParameterScope = false
    private(set) var isCatchBlockScope = false
    private(set) var isStaticBlock: Bool
    private(set) var isStaticBlockBoundary = false
    private(set) var isFunctionBoundary = false
    private(set) var isValidStrictMode = true
    private(set) var hasArguments = false
    var isEvalContext = false
    private(set) var hasNonSimpleParameterList = false
    private(set) var isClassScope = false
    private(set) var asyncFunctionBodyDoesNotUseAwait = false
    private(set) var usesAwait = false
    private var loopDepth = 0
    var expectedSuperBinding = JSC.SuperBinding.NotNeeded
    var constructorKind = JSC.ConstructorKind.None
    private(set) var innerArrowFunctionFeatures = JSC.InnerArrowFunctionCodeFeatures(0)
    /// Where this scope's labels start in the parser's label stack.
    let labelsBase: Int
    private var switchDepth = 0
    var evalContextType = JSC.EvalContextType.None
    var derivedContextType = JSC.DerivedContextType.None

    init(
        storage: JSC.JSParseScope,
        generation: UInt32,
        implementationVisibility: JSC.ImplementationVisibility,
        lexicallyScopedFeatures: JSC.LexicallyScopedFeatures,
        isFunction: Bool,
        isGeneratorFunction: Bool,
        isArrowFunction: Bool,
        isAsyncFunction: Bool,
        isStaticBlock: Bool,
        labelsBase: Int
    ) {
        self.labelsBase = labelsBase
        self.storage = storage
        self.generation = generation
        self.implementationVisibility = implementationVisibility
        self.lexicallyScopedFeatures = lexicallyScopedFeatures
        self.isFunction = isFunction
        self.isGeneratorFunction = isGeneratorFunction
        self.isArrowFunction = isArrowFunction
        self.isAsyncFunction = isAsyncFunction
        self.isStaticBlock = isStaticBlock
    }

    mutating func resetImplementationVisibility() {
        implementationVisibility = .Public
    }

    mutating func setImplementationVisibility(_ implementationVisibility: JSC.ImplementationVisibility) {
        self.implementationVisibility = implementationVisibility
    }

    // MARK: Loops, switches and labels

    // The depths count the switch and loop statements open in this scope, at most one per source character, so they
    // stay far inside `Int`; each end pairs with a start, so they never go below zero.
    mutating func startSwitch() { switchDepth &+= 1 }
    mutating func endSwitch() { switchDepth &-= 1 }
    var isSwitchBlockScope: Bool { switchDepth != 0 }
    mutating func startLoop() { loopDepth &+= 1 }
    mutating func endLoop() {
        assert(loopDepth != 0)
        loopDepth &-= 1
    }
    var inLoop: Bool { loopDepth != 0 }
    var breakIsValid: Bool { loopDepth != 0 || switchDepth != 0 }
    var continueIsValid: Bool { loopDepth != 0 }

    // MARK: Kinds of scope

    mutating func setSourceParseMode(_ mode: JSC.SourceParseMode) {
        switch mode {
        case .AsyncGeneratorBodyMode:
            setIsAsyncGeneratorFunctionBody()
        case .AsyncArrowFunctionBodyMode:
            setIsAsyncArrowFunctionBody()
        case .AsyncFunctionBodyMode:
            setIsAsyncFunctionBody()
        case .GeneratorBodyMode:
            setIsGeneratorFunctionBody()
        case .GeneratorWrapperFunctionMode, .GeneratorWrapperMethodMode:
            setIsGeneratorFunction()
        case .AsyncGeneratorWrapperMethodMode, .AsyncGeneratorWrapperFunctionMode:
            setIsAsyncGeneratorFunction()
        case .NormalFunctionMode, .GetterMode, .SetterMode, .MethodMode, .ClassFieldInitializerMode:
            setIsFunction()
        case .ClassStaticBlockMode:
            setIsFunction()
            setIsStaticBlock()
        case .ArrowFunctionMode:
            setIsArrowFunction()
        case .AsyncFunctionMode, .AsyncMethodMode:
            setIsAsyncFunction()
        case .AsyncArrowFunctionMode:
            setIsAsyncArrowFunction()
        case .ProgramMode:
            setIsGlobalCode()
        case .ModuleAnalyzeMode, .ModuleEvaluateMode:
            setIsModuleCode()
        @unknown default:
            preconditionFailure()
        }
    }

    var isPrivateNameScope: Bool { isClassScope }

    mutating func setIsSimpleCatchParameterScope() { isSimpleCatchParameterScope = true }
    mutating func setIsCatchBlockScope() { isCatchBlockScope = true }

    mutating func setIsStaticBlock() {
        isStaticBlock = true
        isStaticBlockBoundary = true
    }

    mutating func setIsLexicalScope() {
        isLexicalScope = true
        allowsLexicalDeclarations = true
    }

    mutating func setIsPrivateNameScope() {
        // FIXME: Currently, isPrivateNameScope is an alias for isClassScope --- This is potentially misleading,
        // particularly when parsing direct eval code which occurs within a class.
        setIsClassScope()
    }

    mutating func setIsClassScope() { isClassScope = true }

    private mutating func setIsFunction() {
        isFunction = true
        isFunctionBoundary = true
        hasArguments = true
        setIsLexicalScope()
        isGeneratorFunction = false
        isGeneratorFunctionBoundary = false
        isArrowFunctionBoundary = false
        isArrowFunction = false
        isAsyncFunction = false
        isAsyncFunctionBoundary = false
        isStaticBlock = false
        isStaticBlockBoundary = false
    }

    private mutating func setIsGeneratorFunction() {
        setIsFunction()
        isGeneratorFunction = true
    }

    private mutating func setIsGeneratorFunctionBody() {
        setIsFunction()
        hasArguments = false
        isGeneratorFunction = true
        isGeneratorFunctionBoundary = true
    }

    private mutating func setIsArrowFunction() {
        setIsFunction()
        isArrowFunctionBoundary = true
        isArrowFunction = true
    }

    private mutating func setIsAsyncArrowFunction() {
        setIsArrowFunction()
        isAsyncFunction = true
    }

    private mutating func setIsAsyncFunction() {
        setIsFunction()
        isAsyncFunction = true
    }

    private mutating func setIsAsyncGeneratorFunction() {
        setIsFunction()
        isAsyncFunction = true
        isGeneratorFunction = true
    }

    private mutating func setIsAsyncGeneratorFunctionBody() {
        setIsFunction()
        hasArguments = false
        isGeneratorFunction = true
        isGeneratorFunctionBoundary = true
        isAsyncFunction = true
        isAsyncFunctionBoundary = true
    }

    private mutating func setIsAsyncFunctionBody() {
        setIsFunction()
        hasArguments = false
        isAsyncFunction = true
        isAsyncFunctionBoundary = true
    }

    private mutating func setIsAsyncArrowFunctionBody() {
        setIsArrowFunction()
        hasArguments = false
        isAsyncFunction = true
        isAsyncFunctionBoundary = true
    }

    private mutating func setIsGlobalCode() { isGlobalCode = true }

    private mutating func setIsModuleCode() {
        setIsGlobalCode()
        isModuleCode = true
    }

    // MARK: Flags

    mutating func setUsesImportMeta() { usesImportMeta = true }
    mutating func setNeedsFullActivation() { needsFullActivation = true }
    mutating func setAsyncFunctionBodyDoesNotUseAwait() { asyncFunctionBodyDoesNotUseAwait = true }
    mutating func setUsesAwait() { usesAwait = true }
    mutating func setHasDirectSuper() { hasDirectSuper = true }
    mutating func setNeedsSuperBinding() { needsSuperBinding = true }

    mutating func setInnerArrowFunctionUsesSuperCall() { innerArrowFunctionFeatures |= JSC.SuperCallInnerArrowFunctionFeature }
    mutating func setInnerArrowFunctionUsesSuperProperty() {
        innerArrowFunctionFeatures |= JSC.SuperPropertyInnerArrowFunctionFeature
    }
    mutating func setInnerArrowFunctionUsesEval() { innerArrowFunctionFeatures |= JSC.EvalInnerArrowFunctionFeature }
    mutating func setInnerArrowFunctionUsesThis() { innerArrowFunctionFeatures |= JSC.ThisInnerArrowFunctionFeature }
    mutating func setInnerArrowFunctionUsesNewTarget() { innerArrowFunctionFeatures |= JSC.NewTargetInnerArrowFunctionFeature }
    mutating func setInnerArrowFunctionUsesArguments() { innerArrowFunctionFeatures |= JSC.ArgumentsInnerArrowFunctionFeature }

    mutating func setInnerArrowFunctionUsesEvalAndUseArgumentsIfNeeded(_ facade: inout JSC.JSParseFacade) {
        assert(isArrowFunction)
        if usesEval {
            setInnerArrowFunctionUsesEval()
        }
        if usedVariablesContains(facade.wellKnownIdentifier(.arguments), &facade) {
            setInnerArrowFunctionUsesArguments()
        }
    }

    mutating func mergeInnerArrowFunctionFeatures(_ features: JSC.InnerArrowFunctionCodeFeatures) {
        innerArrowFunctionFeatures |= features
    }

    mutating func propagateFlags(usesEval nestedUsesEval: Bool, usesImportMeta nestedUsesImportMeta: Bool) {
        if nestedUsesEval {
            usesEval = true
        }
        if nestedUsesImportMeta {
            usesImportMeta = true
        }
    }

    mutating func setStrictMode() { lexicallyScopedFeatures |= JSC.StrictModeLexicallyScopedFeature }
    mutating func setTaintedByWithScope() { lexicallyScopedFeatures |= JSC.TaintedByWithScopeLexicallyScopedFeature }
    var strictMode: Bool { lexicallyScopedFeatures & JSC.StrictModeLexicallyScopedFeature != 0 }

    mutating func setHasNonSimpleParameterList() {
        isValidStrictMode = false
        hasNonSimpleParameterList = true
    }

    mutating func preventAllVariableDeclarations() {
        allowsVarDeclarations = false
        allowsLexicalDeclarations = false
    }

    mutating func preventVarDeclarations() { allowsVarDeclarations = false }

    // MARK: Declarations

    func finalizeLexicalEnvironment(_ facade: inout JSC.JSParseFacade) {
        if usesEval || needsFullActivation {
            facade.environmentMarkAllAsCaptured(storage, .Lexical)
        } else {
            facade.computeLexicallyCapturedVariablesAndPurgeCandidates(storage)
        }
    }

    func declareCallee(_ ident: JSC.JSParseIdentifier, _ facade: inout JSC.JSParseFacade) -> DeclarationResult {
        _ = facade.environmentAdd(storage, .Declared, ident, 0)
        // We want to track if callee is captured, but we don't want to act like it's a 'var'
        // because that would cause the BytecodeGenerator to emit bad code.
        facade.environmentClearIsVar(storage, .Declared, ident)

        var result = DeclarationResult.valid
        if ident.isEvalOrArguments(&facade) {
            result.insert(.invalidStrictMode)
        }
        return result
    }

    mutating func declareVariable(_ ident: JSC.JSParseIdentifier, _ facade: inout JSC.JSParseFacade) -> DeclarationResult {
        assert(allowsVarDeclarations)
        var result = DeclarationResult.valid
        let isValidStrictMode = !ident.isEvalOrArguments(&facade)
        self.isValidStrictMode = self.isValidStrictMode && isValidStrictMode
        _ = facade.environmentAdd(storage, .Declared, ident, VariableTraits.var.rawValue)
        if !isValidStrictMode {
            result.insert(.invalidStrictMode)
        }
        return result
    }

    mutating func declareFunctionAsVar(_ ident: JSC.JSParseIdentifier, _ facade: inout JSC.JSParseFacade) -> DeclarationResult {
        assert(allowsVarDeclarations)
        var result = DeclarationResult.valid
        let isValidStrictMode = !ident.isEvalOrArguments(&facade)
        if !isValidStrictMode {
            result.insert(.invalidStrictMode)
        }
        self.isValidStrictMode = self.isValidStrictMode && isValidStrictMode

        _ = facade.environmentAdd(storage, .Declared, ident, VariableTraits([.var, .function]).rawValue)

        if facade.environmentContains(storage, .Lexical, ident) {
            result.insert(.invalidDuplicateDeclaration)
        }
        return result
    }

    mutating func declareFunctionAsLet(
        _ ident: JSC.JSParseIdentifier,
        isFunctionDeclaration: Bool,
        _ facade: inout JSC.JSParseFacade
    ) -> DeclarationResult {
        assert(allowsLexicalDeclarations)
        var result = DeclarationResult.valid
        let isValidStrictMode = !ident.isEvalOrArguments(&facade)
        if !isValidStrictMode {
            result.insert(.invalidStrictMode)
        }
        self.isValidStrictMode = self.isValidStrictMode && isValidStrictMode

        if let existing = environmentEntry(.Lexical, ident, &facade) {
            if strictMode || !existing.contains(.functionDeclaration) || !isFunctionDeclaration {
                result.insert(.invalidDuplicateDeclaration)
            }
        }
        if facade.environmentContains(storage, .Declared, ident) || facade.nameSetContains(storage, .VariablesBeingHoisted, ident) {
            result.insert(.invalidDuplicateDeclaration)
        }

        var traits: VariableTraits = [.let, .function]
        if isFunctionDeclaration {
            traits.insert(.functionDeclaration)
        }
        _ = facade.environmentAdd(storage, .Lexical, ident, traits.rawValue)

        return result
    }

    func addVariableBeingHoisted(_ ident: JSC.JSParseIdentifier, _ facade: inout JSC.JSParseFacade) {
        assert(!allowsVarDeclarations)
        _ = facade.nameSetAdd(storage, .VariablesBeingHoisted, ident)
    }

    func addSloppyModeFunctionHoistingCandidate(
        _ metadata: JSC.JSParseNode,
        needsDuplicateDeclarationCheck: Bool,
        _ facade: inout JSC.JSParseFacade
    ) {
        assert(!metadata.isNull)
        assert(!strictMode)
        facade.addSloppyModeFunctionHoistingCandidate(storage, metadata, needsDuplicateDeclarationCheck)
    }

    func appendFunction(_ metadata: JSC.JSParseNode, _ facade: inout JSC.JSParseFacade) {
        assert(!metadata.isNull)
        facade.appendFunction(storage, metadata)
    }

    mutating func declareLexicalVariable(
        _ ident: JSC.JSParseIdentifier,
        isConstant: Bool,
        importType: DeclarationImportType = .notImported,
        isUsing: Bool = false,
        isAwaitUsing: Bool = false,
        _ facade: inout JSC.JSParseFacade
    ) -> DeclarationResult {
        assert(allowsLexicalDeclarations)
        var result = DeclarationResult.valid
        let isValidStrictMode = !ident.isEvalOrArguments(&facade)
        self.isValidStrictMode = self.isValidStrictMode && isValidStrictMode
        var traits: VariableTraits = isConstant ? .const : .let
        if isUsing {
            traits.insert(.using)
        }
        switch importType {
        case .imported:
            traits.insert(.imported)
        case .importedNamespace:
            traits.formUnion([.imported, .importedNamespace])
        case .notImported:
            break
        }
        let isNewEntry = facade.environmentAdd(storage, .Lexical, ident, traits.rawValue)
        if isAwaitUsing {
            facade.setHasAwaitUsingDeclaration(storage)
        }

        if !isNewEntry || facade.nameSetContains(storage, .VariablesBeingHoisted, ident) {
            result.insert(.invalidDuplicateDeclaration)
        }
        if !isValidStrictMode {
            result.insert(.invalidStrictMode)
        }

        return result
    }

    func hasDeclaredGlobalArguments(_ facade: inout JSC.JSParseFacade) -> Bool {
        let ident = facade.wellKnownIdentifier(.arguments)
        return hasLexicallyDeclaredVariable(ident, &facade) || hasDeclaredVariable(ident, &facade) || shadowsArguments
    }

    /// The entry for `ident` in one of the scope's environments, or nil when there is none.
    @inline(always)
    func environmentEntry(
        _ kind: JSC.JSParseEnvironmentKind,
        _ ident: JSC.JSParseIdentifier,
        _ facade: inout JSC.JSParseFacade
    ) -> VariableTraits? {
        let traits = facade.environmentTraits(storage, kind, ident)
        guard traits & (1 << 16) != 0 else {
            return nil
        }
        return VariableTraits(rawValue: UInt16(truncatingIfNeeded: traits))
    }

    func hasDeclaredVariable(_ ident: JSC.JSParseIdentifier, _ facade: inout JSC.JSParseFacade) -> Bool {
        // The callee isn't a "var".
        environmentEntry(.Declared, ident, &facade)?.contains(.var) ?? false
    }

    func hasLexicallyDeclaredVariable(_ ident: JSC.JSParseIdentifier, _ facade: inout JSC.JSParseFacade) -> Bool {
        facade.environmentContains(storage, .Lexical, ident)
    }

    func hasVariableBeingHoisted(_ ident: JSC.JSParseIdentifier, _ facade: inout JSC.JSParseFacade) -> Bool {
        facade.nameSetContains(storage, .VariablesBeingHoisted, ident)
    }

    func hasPrivateName(_ ident: JSC.JSParseIdentifier, _ facade: inout JSC.JSParseFacade) -> Bool {
        facade.hasPrivateName(storage, ident)
    }

    func declarePrivateMethod(
        _ ident: JSC.JSParseIdentifier,
        _ tag: JSC.ClassElementTag,
        _ facade: inout JSC.JSParseFacade
    ) -> DeclarationResult {
        assert(allowsLexicalDeclarations)
        return facade.declarePrivateMethod(storage, ident, tag == .Static) ? .valid : .invalidDuplicateDeclaration
    }

    enum PrivateAccessorType {
        case setter
        case getter
    }

    func declarePrivateAccessor(
        _ ident: JSC.JSParseIdentifier,
        _ tag: JSC.ClassElementTag,
        _ accessorType: PrivateAccessorType,
        _ facade: inout JSC.JSParseFacade
    ) -> DeclarationResult {
        // VariableEnvironment::PrivateDeclarationResult: Success, DuplicatedName, InvalidStaticNonStatic.
        let duplicatedName: UInt8 = 1
        let invalidStaticNonStatic: UInt8 = 2
        var result = DeclarationResult.valid
        let addResult = facade.declarePrivateAccessor(storage, ident, accessorType == .setter, tag == .Static)
        if addResult == duplicatedName {
            result.insert(.invalidDuplicateDeclaration)
        }
        if addResult == invalidStaticNonStatic {
            result.insert(.invalidPrivateStaticNonStatic)
        }
        return result
    }

    func declarePrivateSetter(
        _ ident: JSC.JSParseIdentifier,
        _ tag: JSC.ClassElementTag,
        _ facade: inout JSC.JSParseFacade
    ) -> DeclarationResult {
        assert(allowsLexicalDeclarations)
        return declarePrivateAccessor(ident, tag, .setter, &facade)
    }

    func declarePrivateGetter(
        _ ident: JSC.JSParseIdentifier,
        _ tag: JSC.ClassElementTag,
        _ facade: inout JSC.JSParseFacade
    ) -> DeclarationResult {
        assert(allowsLexicalDeclarations)
        return declarePrivateAccessor(ident, tag, .getter, &facade)
    }

    func declarePrivateField(_ ident: JSC.JSParseIdentifier, _ facade: inout JSC.JSParseFacade) -> DeclarationResult {
        assert(allowsLexicalDeclarations)
        return facade.declarePrivateField(storage, ident) ? .valid : .invalidDuplicateDeclaration
    }

    func hasDeclaredParameter(_ ident: JSC.JSParseIdentifier, _ facade: inout JSC.JSParseFacade) -> Bool {
        facade.nameSetContains(storage, .DeclaredParameters, ident) || hasDeclaredVariable(ident, &facade)
    }

    mutating func declareParameter(_ ident: JSC.JSParseIdentifier, _ facade: inout JSC.JSParseFacade) -> DeclarationResult {
        assert(allowsVarDeclarations)
        var result = DeclarationResult.valid
        let isArgumentsIdent = ident.matches(.arguments, &facade)
        let isDuplicateParameter = environmentEntry(.Declared, ident, &facade)?.contains(.parameter) ?? false
        let isValidStrictMode =
            !isDuplicateParameter && !ident.matches(.eval, &facade) && !isArgumentsIdent && !ident.isStrictModeReservedWord(&facade)
        _ = facade.environmentAdd(storage, .Declared, ident, VariableTraits.parameter.rawValue)
        facade.environmentClearIsVar(storage, .Declared, ident)
        self.isValidStrictMode = self.isValidStrictMode && isValidStrictMode
        _ = facade.nameSetAdd(storage, .DeclaredParameters, ident)
        if !isValidStrictMode {
            result.insert(.invalidStrictMode)
        }
        if isArgumentsIdent {
            shadowsArguments = true
        }
        if isDuplicateParameter {
            result.insert(.invalidDuplicateDeclaration)
        }

        return result
    }

    // MARK: Used variables

    func usedVariablesContains(_ ident: JSC.JSParseIdentifier, _ facade: inout JSC.JSParseFacade) -> Bool {
        facade.usedVariablesContains(storage, ident)
    }

    @inline(always)
    mutating func useVariable(_ ident: JSC.JSParseIdentifier, isEval: Bool, _ facade: inout JSC.JSParseFacade) {
        usesEval = usesEval || isEval
        facade.useVariable(storage, ident)
    }

    func usePrivateName(_ ident: JSC.JSParseIdentifier, _ facade: inout JSC.JSParseFacade) {
        facade.useVariable(storage, ident)
    }

    func pushUsedVariableSet(_ facade: inout JSC.JSParseFacade) {
        facade.pushUsedVariableSet(storage)
    }

    func currentUsedVariablesSize(_ facade: inout JSC.JSParseFacade) -> UInt32 {
        facade.usedVariableSetCount(storage)
    }

    func revertToPreviousUsedVariables(_ size: UInt32, _ facade: inout JSC.JSParseFacade) {
        facade.revertToPreviousUsedVariables(storage, size)
    }

    func mergeIntoPreviousUsedVariables(_ size: UInt32, _ facade: inout JSC.JSParseFacade) {
        assert(size != 0)
        facade.mergeIntoPreviousUsedVariables(storage, size)
    }

    func addClosedVariableCandidateUnconditionally(_ ident: JSC.JSParseIdentifier, _ facade: inout JSC.JSParseFacade) {
        _ = facade.nameSetAdd(storage, .ClosedVariableCandidates, ident)
    }

    func markLastUsedVariablesSetAsCaptured(_ from: UInt32, _ facade: inout JSC.JSParseFacade) {
        facade.markLastUsedVariablesSetAsCaptured(storage, from)
    }

    // MARK: Sloppy mode function hoisting

    func hasSloppyModeFunctionHoistingCandidates(_ facade: inout JSC.JSParseFacade) -> Bool {
        facade.hasSloppyModeFunctionHoistingCandidates(storage)
    }

    func finalizeSloppyModeFunctionHoisting(_ facade: inout JSC.JSParseFacade) {
        assert(allowsVarDeclarations)
        assert(!isSimpleCatchParameterScope)
        facade.finalizeSloppyModeFunctionHoisting(storage)
    }

    // MARK: The SourceProviderCache

    /// The scalar fields of the item recorded for this function's body (fillParametersForSourceProviderCache); the
    /// facade takes the free variables and the captures from the parameter expressions from the storage.
    func fillParametersForSourceProviderCache(_ parameters: inout JSC.JSParseCachedFunction) {
        assert(isFunction)
        parameters.usesEval = usesEval
        parameters.usesImportMeta = usesImportMeta
        parameters.lexicallyScopedFeatures = lexicallyScopedFeatures
        parameters.needsFullActivation = needsFullActivation
        parameters.innerArrowFunctionFeatures = innerArrowFunctionFeatures
        parameters.needsSuperBinding = needsSuperBinding
    }

    /// restoreFromSourceProviderCache less the used variables, which the facade's findCachedFunction restored.
    mutating func restoreFromSourceProviderCache(_ info: JSC.JSParseCachedFunction) {
        assert(isFunction)
        usesEval = info.usesEval
        usesImportMeta = info.usesImportMeta
        lexicallyScopedFeatures = info.lexicallyScopedFeatures
        innerArrowFunctionFeatures = info.innerArrowFunctionFeatures
        implementationVisibility = info.implementationVisibility
        needsFullActivation = info.needsFullActivation
        needsSuperBinding = info.needsSuperBinding
    }
}

/// Scope::MaybeParseAsGeneratorFunctionForScope: the grammar sets `isGeneratorFunction` for the length of a
/// production and restores it after.
extension Scope {
    mutating func exchangeIsGeneratorFunction(_ shouldParseAsGeneratorFunction: Bool) -> Bool {
        exchange(&isGeneratorFunction, with: shouldParseAsGeneratorFunction)
    }
}
