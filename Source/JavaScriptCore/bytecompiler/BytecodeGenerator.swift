// Copyright (C) 2008-2024 Apple Inc. All rights reserved.
// Copyright (C) 2008 Cameron Zwarich <cwzwarich@uwaterloo.ca>
// Copyright (C) 2012 Igalia, S.L.
//
// Redistribution and use in source and binary forms, with or without
// modification, are permitted provided that the following conditions
// are met:
//
// 1.  Redistributions of source code must retain the above copyright
//     notice, this list of conditions and the following disclaimer.
// 2.  Redistributions in binary form must reproduce the above copyright
//     notice, this list of conditions and the following disclaimer in the
//     documentation and/or other materials provided with the distribution.
// 3.  Neither the name of Apple Inc. ("Apple") nor the names of
//     its contributors may be used to endorse or promote products derived
//     from this software without specific prior written permission.
//
// THIS SOFTWARE IS PROVIDED BY APPLE AND ITS CONTRIBUTORS "AS IS" AND ANY
// EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE IMPLIED
// WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR PURPOSE ARE
// DISCLAIMED. IN NO EVENT SHALL APPLE OR ITS CONTRIBUTORS BE LIABLE FOR ANY
// DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES
// (INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES;
// LOSS OF USE, DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND
// ON ANY THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT
// (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE OF
// THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.

internal import JSCSwiftBoundary

typealias GeneratorContext = JSC.BytecodeGeneratorContext

enum ExpectedFunction: UInt8 {
    case noExpectedFunction
    case expectObjectConstructor
    case expectArrayConstructor
}

enum EmitAwait {
    case no
    case yes
}

enum DebuggableCall {
    case no
    case yes
}

enum ThisResolutionType: UInt8 {
    case local
    case scoped
}

enum InvalidPrototypeMode: UInt8 {
    case `throw`
    case ignore
}

// A name the generator compares or hashes: the identifier's uniqued string, as `IdentifierRepHash` hashes it.
struct IdentifierKey: Hashable {
    let rawValue: UInt
}

struct CodeGenerationMode: OptionSet {
    let rawValue: UInt8

    static let typeProfiler = CodeGenerationMode(rawValue: 1 << 0)
    static let controlFlowProfiler = CodeGenerationMode(rawValue: 1 << 1)
    static let debugger = CodeGenerationMode(rawValue: 1 << 2)
}

// MARK: CallArguments

// CallFrame::headerSizeInRegisters; CallFrame.h's frame class does not import.
private let callFrameHeaderSizeInRegisters = JSC.CallFrameSlot.argumentCountIncludingThis.rawValue + 1

// The registers of a call frame being built: `this` first, then the arguments, in a fresh descending range. It holds
// a reference to each until `release(in:)`, where the C++'s destructor releases them.
struct CallArguments: ~Copyable {
    let argumentsNode: ArgumentsNode?
    fileprivate(set) var argv: [RegisterID] = []
    fileprivate(set) var allocatedRegisters: [RegisterID] = []

    var thisRegister: RegisterID { argv[0] }
    func argumentRegister(_ i: Int) -> RegisterID { argv[i + 1] }
    var stackOffset: UInt32 { UInt32(bitPattern: -argv[0].index + callFrameHeaderSizeInRegisters) }
    var argumentCountIncludingThis: UInt32 { UInt32(argv.count) }

    init(_ generator: inout BytecodeGenerator, _ argumentsNode: ArgumentsNode?, additionalArguments: UInt32 = 0) {
        self.argumentsNode = argumentsNode
        fatalError("D2")
    }

    consuming func release(in generator: inout BytecodeGenerator) {
        fatalError("D2")
    }
}

// MARK: Class element definitions

// UnlinkedFunctionExecutable::ClassElementDefinition, which does not import (the executable is a cell); the context's
// class-field-initializer member takes these and builds the C++ ones.
struct ClassElementDefinition {
    enum Kind: UInt8 {
        case fieldWithLiteralPropertyKey = 0
        case fieldWithComputedPropertyKey = 1
        case fieldWithPrivatePropertyKey = 2
        case staticInitializationBlock = 3
    }

    var ident: JSC.Identifier
    var position: JSC.JSTextPosition
    var initializerPosition: JSC.JSTextPosition?
    var kind: Kind
}

// MARK: Variable

struct Variable {
    enum Kind: UInt8 {
        case normalVariable
        case specialVariable
    }

    let ident: JSC.Identifier
    let offset: JSC.VarOffset
    let local: RegisterID?
    private var attributes: UInt32
    private let kind: Kind
    private let tableConstantIndex: Int32
    private let isLexicallyScoped: Bool

    init(_ ident: JSC.Identifier) {
        self.ident = ident
        offset = JSC.VarOffset()
        local = nil
        attributes = 0
        // This is somewhat meaningless here for this kind of Variable.
        kind = .normalVariable
        // This is meaningless here for this kind of Variable.
        tableConstantIndex = 0
        isLexicallyScoped = false
    }

    init(
        _ ident: JSC.Identifier,
        offset: JSC.VarOffset,
        local: RegisterID?,
        attributes: UInt32,
        kind: Kind,
        symbolTableConstantIndex: Int32,
        isLexicallyScoped: Bool
    ) {
        self.ident = ident
        self.offset = offset
        self.local = local
        self.attributes = attributes
        self.kind = kind
        tableConstantIndex = symbolTableConstantIndex
        self.isLexicallyScoped = isLexicallyScoped
    }

    // If it's unset, then it is a non-locally-scoped variable. If it is set, then it could be
    // a stack variable, a scoped variable in a local scope, or a variable captured in the
    // direct arguments object.
    var isResolved: Bool { offset.kind() != JSC.VarKind.Invalid }

    var symbolTableConstantIndex: Int32 {
        assert(isResolved && !isSpecial)
        return tableConstantIndex
    }

    var isLocal: Bool { offset.isStack() }
    var isReadOnly: Bool { attributes & JSC.PropertyAttribute.ReadOnly.rawValue != 0 }
    var isSpecial: Bool { kind != .normalVariable }
    var isConst: Bool { isReadOnly && isLexicallyScoped }

    mutating func setIsReadOnly() { attributes |= JSC.PropertyAttribute.ReadOnly.rawValue }
}

// MARK: Completion records

// https://tc39.github.io/ecma262/#sec-completion-record-specification-type
//
// For the Break and Continue cases, instead of using the Break and Continue enum values
// below, we use the unique jumpID of the break and continue statement as the encoding
// for the CompletionType value. emitFinallyCompletion() uses this jumpID value later
// to determine the appropriate jump target to jump to after executing the relevant finally
// blocks. The jumpID is computed as:
//     jumpID = bytecodeOffset (of the break/continue node) + CompletionType::NumberOfTypes.
// Hence, there won't be any collision between jumpIDs and CompletionType enums.
struct CompletionType: RawRepresentable, Equatable {
    let rawValue: Int32

    static let normal = CompletionType(rawValue: 0)
    static let `throw` = CompletionType(rawValue: 1)
    static let `return` = CompletionType(rawValue: 2)
    static let numberOfTypes = CompletionType(rawValue: 3)

    init(rawValue: Int32) { self.rawValue = rawValue }

    // bytecodeOffsetToJumpID
    init(jumpIDForBytecodeOffset offset: UInt32) {
        let jumpIDAsInt = Int32(offset) + Self.numberOfTypes.rawValue
        assert(jumpIDAsInt >= Self.numberOfTypes.rawValue)
        rawValue = jumpIDAsInt
    }
}

struct FinallyJump {
    let jumpID: CompletionType
    let targetLexicalScopeIndex: Int32
    // Holds a reference to the label, released with the finally context.
    let targetLabel: Label
}

// A finally context's place in `BytecodeGenerator.finallyContexts`; the C++ links contexts by pointer.
struct FinallyContextID: Equatable {
    let index: Int
}

struct FinallyContext {
    let outerContext: FinallyContextID?
    let finallyLabel: Label?
    private(set) var numberOfBreaksOrContinues: UInt32 = 0
    private(set) var handlesReturns = false
    private(set) var jumps: [FinallyJump] = []
    let completionTypeRegister: RegisterID?
    let completionValueRegister: RegisterID?

    // The completion record's registers are made and referenced by BytecodeGenerator.newFinallyContext(finallyLabel:in:).
    init(outerContext: FinallyContextID?, finallyLabel: Label, completionTypeRegister: RegisterID, completionValueRegister: RegisterID) {
        self.outerContext = outerContext
        self.finallyLabel = finallyLabel
        self.completionTypeRegister = completionTypeRegister
        self.completionValueRegister = completionValueRegister
    }

    mutating func incNumberOfBreaksOrContinues() {
        numberOfBreaksOrContinues += 1
    }

    mutating func setHandlesReturns() { handlesReturns = true }

    // The caller has taken a reference to `targetLabel` for the jump.
    mutating func registerJump(_ jumpID: CompletionType, lexicalScopeIndex: Int32, targetLabel: Label) {
        jumps.append(FinallyJump(jumpID: jumpID, targetLexicalScopeIndex: lexicalScopeIndex, targetLabel: targetLabel))
    }
}

enum ControlFlowScope {
    case label(lexicalScopeIndex: Int32)
    case finally(lexicalScopeIndex: Int32, FinallyContextID)

    var lexicalScopeIndex: Int32 {
        switch self {
        case .label(let index), .finally(let index, _): index
        }
    }

    var isLabelScope: Bool { if case .label = self { true } else { false } }
    var isFinallyScope: Bool { if case .finally = self { true } else { false } }
}

// MARK: ForInContext

struct ForInContext {
    struct GetInst {
        let instIndex: UInt32
        let propertyRegIndex: Int32
    }
    typealias PutInst = GetInst
    typealias InInst = GetInst
    struct HasOwnPropertyJumpInst {
        let branchInstIndex: UInt32
        let genericPathTarget: UInt32
    }

    // Each register is referenced from pushForInScope until popForInScope.
    let local: RegisterID
    let propertyName: RegisterID
    let propertyOffset: RegisterID
    let enumerator: RegisterID
    let mode: RegisterID
    let baseVariable: Variable?
    private(set) var isValid = true
    let bodyBytecodeStartOffset: UInt32
    private(set) var inInsts: [InInst] = []
    private(set) var getInsts: [GetInst] = []
    private(set) var putInsts: [PutInst] = []
    private(set) var hasOwnPropertyJumpInsts: [HasOwnPropertyJumpInst] = []

    init(
        local: RegisterID,
        propertyName: RegisterID,
        propertyOffset: RegisterID,
        enumerator: RegisterID,
        mode: RegisterID,
        baseVariable: Variable?,
        bodyBytecodeStartOffset: UInt32
    ) {
        self.local = local
        self.propertyName = propertyName
        self.propertyOffset = propertyOffset
        self.enumerator = enumerator
        self.mode = mode
        self.baseVariable = baseVariable
        self.bodyBytecodeStartOffset = bodyBytecodeStartOffset
    }

    mutating func invalidate() { isValid = false }

    mutating func addGetInst(_ instIndex: UInt32, propertyRegIndex: Int32) {
        getInsts.append(GetInst(instIndex: instIndex, propertyRegIndex: propertyRegIndex))
    }

    mutating func addPutInst(_ instIndex: UInt32, propertyRegIndex: Int32) {
        putInsts.append(PutInst(instIndex: instIndex, propertyRegIndex: propertyRegIndex))
    }

    mutating func addInInst(_ instIndex: UInt32, propertyRegIndex: Int32) {
        inInsts.append(InInst(instIndex: instIndex, propertyRegIndex: propertyRegIndex))
    }

    mutating func addHasOwnPropertyJump(_ branchInstIndex: UInt32, genericPathTarget: UInt32) {
        hasOwnPropertyJumpInsts.append(HasOwnPropertyJumpInst(branchInstIndex: branchInstIndex, genericPathTarget: genericPathTarget))
    }

    func finalize(_ generator: inout BytecodeGenerator, bodyBytecodeEndOffset: UInt32, in context: inout GeneratorContext) {
        fatalError("D3")
    }
}

// MARK: Try ranges and using scopes

// A try's place in `BytecodeGenerator.tryData`; the C++ points into a SegmentedVector.
struct TryDataID: Equatable {
    let index: Int
}

struct TryData {
    // Holds a reference to the handler's label.
    let target: Label
    let handlerType: JSC.HandlerType
}

struct TryContext {
    let start: Label
    let tryData: TryDataID
}

struct TryRange {
    let start: Label
    let end: Label
    let tryData: TryDataID
}

struct UsingSlot {
    var value: RegisterID?
    var method: RegisterID?
    var reached: RegisterID?
    var isAsync = false
}

struct UsingScope {
    var slots: [UsingSlot] = []
    var nextSlot: UInt32 = 0
    var hasAwaitUsing = false
}

struct SwitchInfo {
    let bytecodeOffset: UInt32
    let switchType: JSC.SwitchInfo.SwitchType
}

// The code block's traits the generator reads, fixed when the generate entry made the code block.
struct CodeBlockTraits {
    let isConstructor: Bool
    let isArrowFunction: Bool
    let isClassContext: Bool
    let privateBrandRequirement: JSC.PrivateBrandRequirement
    let constructorKind: JSC.ConstructorKind
    let superBinding: JSC.SuperBinding
    let scriptMode: JSC.JSParserScriptMode
    let needsClassFieldInitializer: JSC.NeedsClassFieldInitializer
    let parseMode: JSC.SourceParseMode
    let evalContextType: JSC.EvalContextType
    let isBuiltinFunction: Bool
    let isBuiltinDefaultClassConstructor: Bool
}

// MARK: BytecodeGenerator

struct BytecodeGenerator: ~Copyable {
    typealias Body = (inout BytecodeGenerator, inout GeneratorContext) -> Void

    enum ExistingVariableMode: UInt8 {
        case verifyExisting
        case ignoreExisting
    }

    enum PropertyDescriptorOption: UInt32 {
        case propertyConfigurable = 1
        case propertyWritable = 2
        case propertyEnumerable = 4
    }

    enum ScopeType: UInt8 {
        case catchScope
        case catchScopeWithSimpleParameter
        case letConstScope
        case functionNameScope
        case classScope
    }

    enum TDZCheckOptimization: UInt8 {
        case optimize
        case doNotOptimize
    }

    enum NestedScopeType: UInt8 {
        case isNested
        case isNotNested
    }

    enum TDZRequirement: UInt8 {
        case underTDZ
        case notUnderTDZ
    }

    enum ScopeRegisterType: UInt8 {
        case `var`
        case block
    }

    enum TDZNecessityLevel: UInt8 {
        case notNeeded
        case optimize
        case doNotOptimize
    }

    enum FunctionVariableType: UInt8 {
        case normalFunctionVariable
        case topLevelFunctionVariable
    }

    typealias TDZMap = [IdentifierKey: TDZNecessityLevel]

    struct TDZStackEntry {
        var map: TDZMap
        var link: JSC.JSGenTDZLink
    }

    struct PreservedTDZStack {
        fileprivate(set) var preservedTDZStack: [TDZStackEntry] = []
    }

    struct LexicalScopeStackEntry {
        var symbolTable: JSC.JSGenSymbolTable
        var scope: RegisterID?
        var isWithScope: Bool
        var symbolTableConstantIndex: Int32
    }

    struct FunctionToInitialize {
        let metadata: FunctionMetadataHandle
        let type: FunctionVariableType
    }

    struct AsyncFuncParametersTryCatchInfo {
        var catchStartLabel: Label?
        var thrownValue: RegisterID?
    }

    struct CatchEntry {
        let tryData: TryDataID
        let exceptionRegister: JSC.VirtualRegister
        let thrownValueRegister: JSC.VirtualRegister
        let completionTypeRegister: JSC.VirtualRegister
    }

    struct BigIntKey: Hashable {
        let identifier: IdentifierKey
        let radix: UInt8
        let sign: Bool
    }

    struct ConstantKey: Hashable {
        let encodedValue: UInt64
        let representation: JSC.SourceCodeRepresentation
    }

    static let currentLexicalScopeIndex: Int32 = -2
    static let outermostLexicalScopeIndex: Int32 = -1
    static let maxPrivateNameRegisters = 16

    // MARK: State

    // The instruction stream's labels and last instruction (m_labels, m_lastOpcodeID, m_lastInstruction); the stream
    // itself is the context's.
    var sink = GeneratorInstructionSink()
    // The callee locals, parameters and constant pool registers, and `this`, the callee and the ignored result.
    var registers = RegisterPool()
    var labelScopes = LabelScopeStack<IdentifierKey>()
    var staticPropertyAnalyzer = StaticPropertyAnalyzer()

    // The parse's nodes, moved in by the generate entry and handed back by `takeArena()`.
    var arena: ASTArena
    let scopeNode: ScopeNode
    let codeBlock: CodeBlockTraits
    let codeType: JSC.CodeType
    let codeGenerationMode: CodeGenerationMode
    let options: JSC.JSGenOptions

    var outOfMemoryDuringConstruction = false

    var lexicalScopeStack: [LexicalScopeStackEntry] = []

    var cachedParentTDZ = JSC.JSGenTDZLink()
    let generatorOrAsyncWrapperFunctionParameterNames: [JSC.Identifier]?
    var tdzStack: [TDZStackEntry] = []
    var privateNamesStack: [JSC.JSGenPrivateNames] = []
    var privateNameRegisters: [RegisterID] = []
    var loadedPrivateNames: [IdentifierKey] = []
    var varScopeLexicalScopeStackIndex: Int?

    // Some of these objects keep pointers to one another. They are arranged
    // to ensure a sane destruction order that avoids references to freed memory.
    var functions = Set<IdentifierKey>()
    let ignoredResultRegister: RegisterID
    // Returns the register storing "this"
    let thisRegister: RegisterID
    let calleeRegister: RegisterID
    var scopeRegister: RegisterID?
    // This may not be set. Only Eval and Module will configure this register.
    var topLevelScopeRegister: RegisterID?
    var argumentsRegister: RegisterID?
    var lexicalEnvironmentRegister: RegisterID?
    var generatorRegister: RegisterID?
    var emptyValueRegister: RegisterID?
    var newTargetRegister: RegisterID?
    var isDerivedConstuctor: RegisterID?
    var linkTimeConstantRegisters: [Int32: RegisterID] = [:]
    var arrowFunctionContextLexicalEnvironmentRegister: RegisterID?
    var promiseRegister: RegisterID?

    var currentFinallyContext: FinallyContextID?
    var finallyContexts: [FinallyContext] = []

    var finallyDepth: UInt32 = 0
    var localScopeDepthValue: UInt32 = 0
    private(set) var localScopeCount: UInt32 = 0

    // FIXME: Restore overflow checking with UnsafeVectorOverflow once SegmentVector supports it.
    // https://bugs.webkit.org/show_bug.cgi?id=165980
    var controlFlowScopeStack: [ControlFlowScope] = []
    var switchContextStack: [SwitchInfo] = []
    var forInContextStack: [ForInContext] = []
    var tryContextStack: [TryContext] = []
    var usingScopeStack: [UsingScope] = []
    var yieldPoints: UInt32 = 0
    var needsGeneratorification = false

    var generatorFrameSymbolTable = JSC.JSGenSymbolTable()
    var generatorFrameSymbolTableIndex: Int32 = 0

    var functionsToInitialize: [FunctionToInitialize] = []
    var needToInitializeArguments = false
    var restParameter: PatternID?

    var asyncFuncParametersTryCatchInfo: AsyncFuncParametersTryCatchInfo?

    var tryRanges: [TryRange] = []
    var tryData: [TryData] = []

    var optionalChainTargetStack: [Label] = []

    var nextConstantOffset: Int32 = 0

    // Constant pool
    var identifierMap: [IdentifierKey: UInt32] = [:]
    var jsValueMap: [ConstantKey: UInt32] = [:]
    var stringMap: [IdentifierKey: UInt32] = [:]
    var bigIntMap: [BigIntKey: UInt64] = [:]
    var templateDescriptorMap: [UInt64: JSC.JSGenTemplateObject] = [:]

    var defaultAllowCallIgnoreResultOptimization = false
    var usesExceptions = false
    var expressionTooDeep = false
    let isBuiltinFunction: Bool
    let isBuiltinDefaultClassConstructor: Bool
    var usesSloppyEval = false
    private(set) var allowTailCallOptimization = false
    var allowCallIgnoreResultOptimization = false
    var needsToUpdateArrowFunctionContext = false
    private(set) var needsArguments = false
    private(set) var ecmaMode: JSC.ECMAMode
    private(set) var derivedContextType = JSC.DerivedContextType.None

    var exceptionHandlersToEmit: [CatchEntry] = []

    var lastDebugHook = (position: JSC.JSTextPosition(), type: JSC.DidExecuteProgram)

    // The four constructors, one per root kind, are BytecodeGeneratorScopes.swift's.
    init(
        arena: consuming ASTArena,
        scopeNode: ScopeNode,
        codeBlock: CodeBlockTraits,
        codeType: JSC.CodeType,
        codeGenerationMode: CodeGenerationMode,
        generatorOrAsyncWrapperFunctionParameterNames: [JSC.Identifier]?,
        in context: inout GeneratorContext
    ) {
        self.arena = arena
        self.scopeNode = scopeNode
        self.codeBlock = codeBlock
        self.codeType = codeType
        self.codeGenerationMode = codeGenerationMode
        self.generatorOrAsyncWrapperFunctionParameterNames = generatorOrAsyncWrapperFunctionParameterNames
        options = context.options()
        ignoredResultRegister = RegisterID(.ignoredResult, JSC.VirtualRegister())
        thisRegister = RegisterID(.this, JSC.virtualRegisterForArgumentIncludingThis(0, 0))
        calleeRegister = RegisterID(.callee, JSC.VirtualRegister(JSC.CallFrameSlot.callee))
        isBuiltinFunction = codeBlock.isBuiltinFunction
        isBuiltinDefaultClassConstructor = codeBlock.isBuiltinDefaultClassConstructor
        ecmaMode = scopeNode.isStrictMode ? .strict() : .sloppy()
        fatalError("D1")
    }

    consuming func takeArena() -> ASTArena {
        arena
    }

    // MARK: Code block and scope node traits

    var isConstructor: Bool { codeBlock.isConstructor }
    var usesArrowFunction: Bool { scopeNode.usesArrowFunction }
    var usesEval: Bool { scopeNode.usesEval }
    var usesThis: Bool { scopeNode.usesThis }
    var isFunctionNode: Bool { if case .function = scopeNode.kind { true } else { false } }
    var hasShadowsArgumentsCodeFeature: Bool { scopeNode.hasShadowsArgumentsFeature }
    var isAsyncFunctionWithoutAwait: Bool { scopeNode.isAsyncFunctionWithoutAwait }
    var lexicallyScopedFeatures: JSC.LexicallyScopedFeatures { scopeNode.lexicallyScopedFeatures }
    var privateBrandRequirement: JSC.PrivateBrandRequirement { codeBlock.privateBrandRequirement }
    var constructorKind: JSC.ConstructorKind { codeBlock.constructorKind }
    var superBinding: JSC.SuperBinding { codeBlock.superBinding }
    var scriptMode: JSC.JSParserScriptMode { codeBlock.scriptMode }
    var needsClassFieldInitializer: JSC.NeedsClassFieldInitializer { codeBlock.needsClassFieldInitializer }
    var parseMode: JSC.SourceParseMode { codeBlock.parseMode }
    var isArrowFunction: Bool { codeBlock.isArrowFunction }

    var shouldBeConcernedWithCompletionValue: Bool { !defaultAllowCallIgnoreResultOptimization }

    var shouldEmitDebugHooks: Bool { codeGenerationMode.contains(.debugger) && !isBuiltinFunction }
    var shouldEmitTypeProfilerHooks: Bool { codeGenerationMode.contains(.typeProfiler) }
    var shouldEmitControlFlowProfilerHooks: Bool { codeGenerationMode.contains(.controlFlowProfiler) }

    var lastOpcodeID: OpcodeID { sink.lastOpcodeID }

    var isDerivedConstructorContext: Bool { derivedContextType == .DerivedConstructorContext }
    var isDerivedClassContext: Bool { derivedContextType == .DerivedMethodContext }

    var hasFinallyScopes: Bool { currentFinallyContext != nil }

    // MARK: Registers

    var newTarget: RegisterID {
        guard let newTargetRegister else { preconditionFailure("no new.target register") }
        return newTargetRegister
    }

    var generatorStateRegister: RegisterID { generatorArgument(.State) }
    var generatorValueRegister: RegisterID { generatorArgument(.Value) }
    var generatorResumeModeRegister: RegisterID { generatorArgument(.ResumeMode) }
    var generatorFrameRegister: RegisterID { generatorArgument(.Frame) }

    private func generatorArgument(_ argument: JSC.JSGenGeneratorArgument) -> RegisterID {
        let index = Int(argument.rawValue)
        return registers.argument(index, JSC.virtualRegisterForArgumentIncludingThis(Int32(index), 0))
    }

    // Functions for handling of dst register
    var ignoredResult: RegisterID { ignoredResultRegister }

    mutating func newRegister(in context: inout GeneratorContext) -> RegisterID {
        let result = registers.newLocal()
        var numCalleeLocals = max(Int(context.numCalleeLocals()), registers.localCount)
        let alignment = Int(JSC.stackAlignmentRegisters())
        numCalleeLocals = (numCalleeLocals + alignment - 1) / alignment * alignment
        context.setNumCalleeLocals(UInt32(numCalleeLocals))
        precondition(numCalleeLocals == Int(context.numCalleeLocals()))
        return result
    }

    // Returns the next available temporary register. Registers returned by
    // newTemporary require a modified form of reference counting: any
    // register with a refcount of 0 is considered "available", meaning that
    // the next instruction may overwrite it.
    mutating func newTemporary(in context: inout GeneratorContext) -> RegisterID {
        reclaimFreeRegisters()

        let result = newRegister(in: &context)
        registers.setTemporary(result)
        return result
    }

    mutating func newTemporaries(_ count: Int, in context: inout GeneratorContext, _ body: (RegisterID) -> Void) {
        reclaimFreeRegisters()
        for _ in 0..<count {
            let result = newRegister(in: &context)
            registers.setTemporary(result)
            body(result)
        }
    }

    // The same as newTemporary(), but this function returns "suggestion" if
    // "suggestion" is a temporary. This function is helpful in situations
    // where you've put "suggestion" in a RefPtr, but you'd like to allow
    // the next instruction to overwrite it anyway.
    mutating func newTemporary(or suggestion: RegisterID, in context: inout GeneratorContext) -> RegisterID {
        registers.isTemporary(suggestion) ? suggestion : newTemporary(in: &context)
    }

    // Adds an anonymous local var slot. To give this slot a name, add it to symbolTable().
    mutating func addVar(in context: inout GeneratorContext) -> RegisterID {
        let numVars = context.numVars()
        context.setNumVars(numVars + 1)
        let result = newRegister(in: &context)
        assert(result.virtualRegister.toLocal() == Int32(numVars))
        // We should never free this slot.
        registers.ref(result)
        return result
    }

    // This will be allocated in the temporary region of registers, but it will
    // not be marked as a temporary. This will ensure that finalDestination() does
    // not overwrite a block scope variable that it mistakes as a temporary. These
    // registers can be (and are) reclaimed when the lexical scope they belong to
    // is no longer on the symbol table stack.
    mutating func newBlockScopeVariable(in context: inout GeneratorContext) -> RegisterID {
        fatalError("D1")
    }

    // Returns a place to write intermediate values of an operation
    // which reuses dst if it is safe to do so.
    mutating func tempDestination(_ dst: RegisterID?, in context: inout GeneratorContext) -> RegisterID {
        if let dst, dst != ignoredResult, registers.isTemporary(dst) {
            return dst
        }
        return newTemporary(in: &context)
    }

    // Returns the place to write the final output of an operation.
    mutating func finalDestination(
        _ originalDst: RegisterID?,
        _ tempDst: RegisterID? = nil,
        in context: inout GeneratorContext
    ) -> RegisterID {
        if let originalDst, originalDst != ignoredResult {
            return originalDst
        }
        assert(tempDst != ignoredResult)
        if let tempDst, registers.isTemporary(tempDst) {
            return tempDst
        }
        return newTemporary(in: &context)
    }

    mutating func destinationForAssignResult(_ dst: RegisterID?, in context: inout GeneratorContext) -> RegisterID? {
        guard let dst, dst != ignoredResult else {
            return nil
        }
        return registers.isTemporary(dst) ? dst : newTemporary(in: &context)
    }

    // Moves src to dst if dst is not null and is different from src, otherwise just returns src.
    @discardableResult
    mutating func move(_ dst: RegisterID?, _ src: RegisterID, in context: inout GeneratorContext) -> RegisterID? {
        if dst == ignoredResult {
            return nil
        }
        guard let dst, dst != src else {
            return src
        }
        return emitMove(dst, src, in: &context)
    }

    // registerFor
    func register(for virtualRegister: JSC.VirtualRegister) -> RegisterID {
        if virtualRegister.isLocal() {
            return registers.local(Int(virtualRegister.toLocal()))
        }

        if virtualRegister.offset() == JSC.CallFrameSlot.callee.rawValue {
            return calleeRegister
        }

        assert(registers.argumentCount > 0)
        return registers.argument(Int(virtualRegister.toArgument()), virtualRegister)
    }

    // Hands an ignored-result destination on unchanged after the static property analyzer forgets it.
    mutating func kill(_ dst: RegisterID, in context: inout GeneratorContext) -> RegisterID {
        staticPropertyAnalyzer.kill(dst, sink: &sink, context: &context)
        return dst
    }

    private mutating func reclaimFreeRegisters() {
        registers.reclaimFreeRegisters()
    }

    // MARK: Labels

    mutating func newLabel() -> Label {
        // Allocate new label ID.
        sink.labels.newLabel()
    }

    mutating func newEmittedLabel(in context: inout GeneratorContext) -> Label {
        let label = newLabel()
        emitLabel(label, in: &context)
        return label
    }

    mutating func emitLabel(_ label: Label, in context: inout GeneratorContext) {
        invalidateLoadedPrivateNames()
        sink.place(label, context: &context)
    }

    mutating func newLabelScope(_ kind: LabelScope.Kind, name: IdentifierKey? = nil) -> LabelScope {
        labelScopes.newLabelScope(kind, name: name, scopeDepth: Int32(labelScopeDepth), labels: &sink.labels)
    }

    mutating func breakTarget(_ name: IdentifierKey?) -> LabelScope? {
        labelScopes.breakTarget(named: name, labels: &sink.labels)
    }

    mutating func continueTarget(_ name: IdentifierKey?) -> LabelScope? {
        labelScopes.continueTarget(named: name, labels: &sink.labels)
    }

    // MARK: The instruction stream

    var canDoPeepholeOptimization: Bool { sink.canDoPeepholeOptimization }

    mutating func disablePeepholeOptimization() { sink.disablePeepholeOptimization() }

    func instructionCount(in context: inout GeneratorContext) -> Int {
        sink.instructionPosition(in: &context)
    }

    mutating func addMetadata(for opcodeID: OpcodeID, in context: inout GeneratorContext) -> UInt32 {
        sink.addMetadata(for: opcodeID, in: &context)
    }

    mutating func nextValueProfileIndex(in context: inout GeneratorContext) -> UInt32 {
        context.addValueProfile()
    }

    mutating func setUsesCheckpoints(in context: inout GeneratorContext) {
        sink.setUsesCheckpoints(in: &context)
    }

    private mutating func rewind(in context: inout GeneratorContext) {
        sink.rewind(context: &context)
    }

    mutating func withWriter(_ writer: inout JSC.JSGenWriter, in context: inout GeneratorContext, _ body: Body) {
        fatalError("D3")
    }

    // MARK: Emitting nodes

    mutating func emitNode(_ dst: RegisterID?, _ node: StmtID, in context: inout GeneratorContext) {
        let savedTailCall = exchange(&allowTailCallOptimization, with: false)
        let savedIgnoreResult = exchange(&allowCallIgnoreResultOptimization, with: false)
        defer {
            allowTailCallOptimization = savedTailCall
            allowCallIgnoreResultOptimization = savedIgnoreResult
        }
        emitNodeInTailPosition(dst, node, in: &context)
    }

    mutating func emitNode(_ node: StmtID, in context: inout GeneratorContext) {
        emitNode(nil, node, in: &context)
    }

    mutating func emitNodeInIgnoreResultPosition(_ node: StmtID, in context: inout GeneratorContext) {
        let savedTailCall = exchange(&allowTailCallOptimization, with: false)
        // Revert it to default value.
        let savedIgnoreResult = exchange(&allowCallIgnoreResultOptimization, with: defaultAllowCallIgnoreResultOptimization)
        defer {
            allowTailCallOptimization = savedTailCall
            allowCallIgnoreResultOptimization = savedIgnoreResult
        }
        emitNodeInTailPosition(ignoredResult, node, in: &context)
    }

    mutating func emitNodeInTailPosition(_ dst: RegisterID?, _ node: StmtID, in context: inout GeneratorContext) {
        // Node::emitCode assumes that dst, if provided, is either a local or a referenced temporary.
        assert(dst.map { $0 == ignoredResult || !registers.isTemporary($0) || registers.refCount(of: $0) != 0 } ?? true)
        guard context.isSafeToRecurse() else {
            emitThrowExpressionTooDeepException(in: &context)
            return
        }
        if arena[node].header.needsDebugHook {
            emitDebugHook(node, in: &context)
        }
        emitBytecode(node, dst, in: &context)
    }

    mutating func emitNodeInTailPosition(_ node: StmtID, in context: inout GeneratorContext) {
        emitNodeInTailPosition(nil, node, in: &context)
    }

    @discardableResult
    mutating func emitNode(_ dst: RegisterID?, _ node: ExprID, in context: inout GeneratorContext) -> RegisterID? {
        let savedTailCall = exchange(&allowTailCallOptimization, with: false)
        let savedIgnoreResult = exchange(&allowCallIgnoreResultOptimization, with: false)
        defer {
            allowTailCallOptimization = savedTailCall
            allowCallIgnoreResultOptimization = savedIgnoreResult
        }
        return emitNodeInTailPosition(dst, node, in: &context)
    }

    @discardableResult
    mutating func emitNode(_ node: ExprID, in context: inout GeneratorContext) -> RegisterID? {
        emitNode(nil, node, in: &context)
    }

    mutating func emitNodeInTailPositionFromReturnNode(
        _ dst: RegisterID?,
        _ node: ExprID,
        in context: inout GeneratorContext
    ) -> RegisterID? {
        let savedIgnoreResult = exchange(&allowCallIgnoreResultOptimization, with: false)
        defer { allowCallIgnoreResultOptimization = savedIgnoreResult }
        return emitNodeInTailPosition(dst, node, in: &context)
    }

    mutating func emitNodeInTailPositionFromExprStatementNode(
        _ dst: RegisterID?,
        _ node: ExprID,
        in context: inout GeneratorContext
    ) -> RegisterID? {
        let savedTailCall = exchange(&allowTailCallOptimization, with: false)
        defer { allowTailCallOptimization = savedTailCall }
        return emitNodeInTailPosition(dst, node, in: &context)
    }

    @discardableResult
    mutating func emitNodeInIgnoreResultPosition(_ node: ExprID, in context: inout GeneratorContext) -> RegisterID? {
        let savedTailCall = exchange(&allowTailCallOptimization, with: false)
        // Revert it to default value.
        let savedIgnoreResult = exchange(&allowCallIgnoreResultOptimization, with: defaultAllowCallIgnoreResultOptimization)
        defer {
            allowTailCallOptimization = savedTailCall
            allowCallIgnoreResultOptimization = savedIgnoreResult
        }
        return emitNodeInTailPosition(ignoredResult, node, in: &context)
    }

    @discardableResult
    mutating func emitNodeInTailPosition(_ dst: RegisterID?, _ node: ExprID, in context: inout GeneratorContext) -> RegisterID? {
        // Node::emitCode assumes that dst, if provided, is either a local or a referenced temporary.
        assert(dst.map { $0 == ignoredResult || !registers.isTemporary($0) || registers.refCount(of: $0) != 0 } ?? true)
        guard context.isSafeToRecurse() else {
            return emitThrowExpressionTooDeepException(in: &context)
        }
        if arena[node].needsDebugHook {
            emitDebugHook(node, in: &context)
        }
        return emitBytecode(node, dst, in: &context)
    }

    @discardableResult
    mutating func emitNodeInTailPosition(_ node: ExprID, in context: inout GeneratorContext) -> RegisterID? {
        emitNodeInTailPosition(nil, node, in: &context)
    }

    mutating func emitDefineClassElements(
        _ node: ExprID,
        constructor: RegisterID,
        prototype: RegisterID,
        instanceElementDefinitions: inout [ClassElementDefinition],
        staticElementDefinitions: inout [ClassElementDefinition],
        in context: inout GeneratorContext
    ) -> RegisterID? {
        assert(registers.refCount(of: constructor) != 0 && registers.refCount(of: prototype) != 0)
        guard context.isSafeToRecurse() else {
            return emitThrowExpressionTooDeepException(in: &context)
        }
        if arena[node].needsDebugHook {
            emitDebugHook(node, in: &context)
        }
        return emitClassElementsBytecode(
            node,
            constructor: constructor,
            prototype: prototype,
            instanceElementDefinitions: &instanceElementDefinitions,
            staticElementDefinitions: &staticElementDefinitions,
            in: &context
        )
    }

    @discardableResult
    mutating func emitNodeForProperty(_ dst: RegisterID?, _ node: ExprID, in context: inout GeneratorContext) -> RegisterID? {
        if case .string(let value) = arena[node].kind, let index = Optional(fromCxx: context.parseIndex(identifier(value, in: &context))) {
            return emitLoad(dst, JSC.JSValue.encode(JSC.jsNumber(index)), in: &context)
        }
        return emitNode(dst, node, in: &context)
    }

    @discardableResult
    mutating func emitNodeForProperty(_ node: ExprID, in context: inout GeneratorContext) -> RegisterID? {
        emitNodeForProperty(nil, node, in: &context)
    }

    mutating func emitNodeInConditionContext(
        _ node: ExprID,
        trueTarget: Label,
        falseTarget: Label,
        fallThroughMode: JSC.FallThroughMode,
        in context: inout GeneratorContext
    ) {
        guard context.isSafeToRecurse() else {
            emitThrowExpressionTooDeepException(in: &context)
            return
        }
        emitBytecodeInConditionContext(
            node,
            trueTarget: trueTarget,
            falseTarget: falseTarget,
            fallThroughMode: fallThroughMode,
            in: &context
        )
    }

    mutating func emitExpressionInfo(
        divot: JSC.JSTextPosition,
        divotStart: JSC.JSTextPosition,
        divotEnd: JSC.JSTextPosition,
        in context: inout GeneratorContext
    ) {
        assert(divot.isValid && divotStart.isValid && divotEnd.isValid)
        assert(divot.offset >= divotStart.offset)
        assert(divotEnd.offset >= divot.offset)

        // Don't emit expression info if the data could cause us to crash later.
        // In this case we'll just use the wrong info for an error message, not crash.
        guard divot.isValid, divotStart.isValid, divotEnd.isValid else {
            return
        }

        if isBuiltinFunction {
            return
        }

        let sourceOffset = Int32(bitPattern: scopeNode.source.start)

        let divotOffset = UInt32(bitPattern: divot.offset &- sourceOffset)
        let startOffset = UInt32(bitPattern: divot.offset &- divotStart.offset)
        let endOffset = UInt32(bitPattern: divotEnd.offset &- divot.offset)

        let instructionOffset = UInt32(instructionCount(in: &context))
        context.addExpressionInfo(instructionOffset, divotOffset, startOffset, endOffset)
    }

    func leftHandSideNeedsCopy(rightHasAssignments: Bool, rightIsPure: Bool) -> Bool {
        (codeType != JSC.FunctionCode || rightHasAssignments) && !rightIsPure
    }

    func leftHandSideNeedsCopy(_ leftHandSide: ExprID, rightHasAssignments: Bool, rightIsPure: Bool) -> Bool {
        // Reading |this| checks that it is bound, and super() throws instead of rebinding it, so it cannot change afterwards.
        if arena[leftHandSide].isThisNode {
            return false
        }
        return leftHandSideNeedsCopy(rightHasAssignments: rightHasAssignments, rightIsPure: rightIsPure)
    }

    // The returned register holds a reference the caller releases, as the C++'s RefPtr does.
    mutating func emitNodeForLeftHandSide(
        _ node: ExprID,
        rightHasAssignments: Bool,
        rightIsPure: Bool,
        in context: inout GeneratorContext
    ) -> RegisterID? {
        if leftHandSideNeedsCopy(node, rightHasAssignments: rightHasAssignments, rightIsPure: rightIsPure) {
            let dst = newTemporary(in: &context)
            registers.ref(dst)
            emitNode(dst, node, in: &context)
            return dst
        }

        let result = emitNode(node, in: &context)
        if let result { registers.ref(result) }
        return result
    }

    // The returned register holds a reference the caller releases, as the C++'s RefPtr does.
    mutating func emitNodeForLeftHandSideForProperty(
        _ node: ExprID,
        rightHasAssignments: Bool,
        rightIsPure: Bool,
        in context: inout GeneratorContext
    ) -> RegisterID? {
        if leftHandSideNeedsCopy(node, rightHasAssignments: rightHasAssignments, rightIsPure: rightIsPure) {
            let dst = newTemporary(in: &context)
            registers.ref(dst)
            emitNodeForProperty(dst, node, in: &context)
            return dst
        }

        let result = emitNodeForProperty(node, in: &context)
        if let result { registers.ref(result) }
        return result
    }

    func shouldGetArgumentsDotLengthFast(_ node: ExprID) -> Bool {
        fatalError("D2")
    }

    // MARK: Equality, unary and binary ops

    mutating func emitEqualityOp(
        _ opcodeID: OpcodeID,
        dst: RegisterID,
        _ src1: RegisterID,
        _ src2: RegisterID,
        in context: inout GeneratorContext
    ) -> RegisterID {
        precondition(opcodeID == .eq || opcodeID == .stricteq)
        if !emitEqualityOpImpl(dst, src1, src2, in: &context) {
            if opcodeID == .eq {
                OpEq.emit(into: &sink, context: &context, dst: dst.virtualRegister, lhs: src1.virtualRegister, rhs: src2.virtualRegister)
            } else {
                OpStricteq.emit(
                    into: &sink,
                    context: &context,
                    dst: dst.virtualRegister,
                    lhs: src1.virtualRegister,
                    rhs: src2.virtualRegister
                )
            }
        }
        return dst
    }

    mutating func emitIsNull(_ dst: RegisterID, _ src: RegisterID, in context: inout GeneratorContext) -> RegisterID {
        let null = addConstantValue(JSC.JSValue.encode(JSC.jsNull()), in: &context)
        return emitEqualityOp(.stricteq, dst: dst, src, null, in: &context)
    }

    mutating func emitIsUndefined(_ dst: RegisterID, _ src: RegisterID, in context: inout GeneratorContext) -> RegisterID {
        let undefined = addConstantValue(JSC.JSValue.encode(JSC.jsUndefined()), in: &context)
        return emitEqualityOp(.stricteq, dst: dst, src, undefined, in: &context)
    }

    mutating func emitIsGenerator(_ dst: RegisterID, _ src: RegisterID, in context: inout GeneratorContext) -> RegisterID {
        emitIsCellWithType(dst, src, JSC.JSGeneratorType, in: &context)
    }

    mutating func emitIsIteratorHelper(_ dst: RegisterID, _ src: RegisterID, in context: inout GeneratorContext) -> RegisterID {
        emitIsCellWithType(dst, src, JSC.JSIteratorHelperType, in: &context)
    }

    mutating func emitIsJSArray(_ dst: RegisterID, _ src: RegisterID, in context: inout GeneratorContext) -> RegisterID {
        emitIsCellWithType(dst, src, JSC.ArrayType, in: &context)
    }

    mutating func emitIsPromise(_ dst: RegisterID, _ src: RegisterID, in context: inout GeneratorContext) -> RegisterID {
        emitIsCellWithType(dst, src, JSC.JSPromiseType, in: &context)
    }

    mutating func emitIsProxyObject(_ dst: RegisterID, _ src: RegisterID, in context: inout GeneratorContext) -> RegisterID {
        emitIsCellWithType(dst, src, JSC.ProxyObjectType, in: &context)
    }

    mutating func emitIsRegExpObject(_ dst: RegisterID, _ src: RegisterID, in context: inout GeneratorContext) -> RegisterID {
        emitIsCellWithType(dst, src, JSC.RegExpObjectType, in: &context)
    }

    mutating func emitIsMap(_ dst: RegisterID, _ src: RegisterID, in context: inout GeneratorContext) -> RegisterID {
        emitIsCellWithType(dst, src, JSC.JSMapType, in: &context)
    }

    mutating func emitIsSet(_ dst: RegisterID, _ src: RegisterID, in context: inout GeneratorContext) -> RegisterID {
        emitIsCellWithType(dst, src, JSC.JSSetType, in: &context)
    }

    mutating func emitIsArrayIterator(_ dst: RegisterID, _ src: RegisterID, in context: inout GeneratorContext) -> RegisterID {
        emitIsCellWithType(dst, src, JSC.JSArrayIteratorType, in: &context)
    }

    mutating func emitIsWrapForValidIterator(_ dst: RegisterID, _ src: RegisterID, in context: inout GeneratorContext) -> RegisterID {
        emitIsCellWithType(dst, src, JSC.JSWrapForValidIteratorType, in: &context)
    }

    mutating func emitIsRegExpStringIterator(_ dst: RegisterID, _ src: RegisterID, in context: inout GeneratorContext) -> RegisterID {
        emitIsCellWithType(dst, src, JSC.JSRegExpStringIteratorType, in: &context)
    }

    mutating func emitIsDerivedArray(_ dst: RegisterID, _ src: RegisterID, in context: inout GeneratorContext) -> RegisterID {
        emitIsCellWithType(dst, src, JSC.DerivedArrayType, in: &context)
    }

    mutating func emitIsDisposableStack(_ dst: RegisterID, _ src: RegisterID, in context: inout GeneratorContext) -> RegisterID {
        emitIsCellWithType(dst, src, JSC.DisposableStackType, in: &context)
    }

    mutating func emitIsAsyncDisposableStack(_ dst: RegisterID, _ src: RegisterID, in context: inout GeneratorContext) -> RegisterID {
        emitIsCellWithType(dst, src, JSC.AsyncDisposableStackType, in: &context)
    }

    @discardableResult
    mutating func emitLoad(_ dst: RegisterID?, _ type: CompletionType, in context: inout GeneratorContext) -> RegisterID? {
        emitLoad(dst, JSC.JSValue.encode(JSC.jsNumber(type.rawValue)), in: &context)
    }

    @discardableResult
    mutating func emitLoad(_ dst: RegisterID?, _ mode: JSC.JSGenGeneratorResumeMode, in context: inout GeneratorContext) -> RegisterID? {
        emitLoad(dst, JSC.JSValue.encode(JSC.jsNumber(Int32(mode.rawValue))), in: &context)
    }

    mutating func emitDirectSetPrototypeOf(
        _ mode: InvalidPrototypeMode,
        base: RegisterID,
        prototype: RegisterID,
        divot: JSC.JSTextPosition,
        divotStart: JSC.JSTextPosition,
        divotEnd: JSC.JSTextPosition,
        in context: inout GeneratorContext
    ) -> RegisterID {
        let setPrototypeDirect = moveLinkTimeConstant(nil, mode == .throw ? .setPrototypeDirectOrThrow : .setPrototypeDirect, in: &context)
        registers.ref(setPrototypeDirect)
        defer { registers.deref(setPrototypeDirect) }

        var args = CallArguments(&self, nil, additionalArguments: 1)
        move(args.thisRegister, base, in: &context)
        move(args.argumentRegister(0), prototype, in: &context)

        let dst = newTemporary(in: &context)
        emitCallIgnoreResult(
            dst,
            setPrototypeDirect,
            .noExpectedFunction,
            &args,
            divot: divot,
            divotStart: divotStart,
            divotEnd: divotEnd,
            .no,
            in: &context
        )
        args.release(in: &self)
        return base
    }

    // MARK: Lexical scopes

    var currentLexicalScopeIndex: Int32 {
        lexicalScopeStack.isEmpty ? Self.outermostLexicalScopeIndex : Int32(lexicalScopeStack.count - 1)
    }

    var currentUsingScope: UsingScope {
        get {
            guard let scope = usingScopeStack.last else { preconditionFailure("no using scope") }
            return scope
        }
        set {
            precondition(!usingScopeStack.isEmpty)
            usingScopeStack[usingScopeStack.count - 1] = newValue
        }
    }

    mutating func invalidateLoadedPrivateNames() { loadedPrivateNames.removeAll(keepingCapacity: true) }

    func findForInContext(_ property: RegisterID) -> Int? {
        fatalError("D3")
    }

    // MARK: Strict mode and the super sampler

    // StrictModeScope
    mutating func withStrictMode<Result>(_ body: (inout BytecodeGenerator) throws -> Result) rethrows -> Result {
        let savedMode = exchange(&ecmaMode, with: .strict())
        defer { ecmaMode = savedMode }
        return try body(&self)
    }

    // SuperSamplerBytecodeScope
    mutating func withSuperSampler(in context: inout GeneratorContext, _ body: Body) {
        emitSuperSamplerBegin(in: &context)
        body(&self, &context)
        emitSuperSamplerEnd(in: &context)
    }
}

// JSTextPosition's `explicit operator bool` and its defaulted `==` do not import; the position is its offset.
extension JSC.JSTextPosition {
    fileprivate var isValid: Bool { offset != JSC.JSTextPosition().offset }
}

// MARK: Node dispatch (code generation)

// Each node family's emitBytecode, the codegen slices' switch over the node kinds.
extension BytecodeGenerator {
    mutating func emitBytecode(_ node: StmtID, _ dst: RegisterID?, in context: inout GeneratorContext) {
        fatalError("F1")
    }

    mutating func emitBytecode(_ node: ExprID, _ dst: RegisterID?, in context: inout GeneratorContext) -> RegisterID? {
        fatalError("E2")
    }

    mutating func emitBytecodeInConditionContext(
        _ node: ExprID,
        trueTarget: Label,
        falseTarget: Label,
        fallThroughMode: JSC.FallThroughMode,
        in context: inout GeneratorContext
    ) {
        fatalError("E3")
    }

    mutating func emitClassElementsBytecode(
        _ node: ExprID,
        constructor: RegisterID,
        prototype: RegisterID,
        instanceElementDefinitions: inout [ClassElementDefinition],
        staticElementDefinitions: inout [ClassElementDefinition],
        in context: inout GeneratorContext
    ) -> RegisterID? {
        fatalError("F1")
    }
}

// MARK: Scopes, variables and TDZ (BytecodeGeneratorScopes.swift)

extension BytecodeGenerator {
    func identifier(_ name: JSC.JSParseIdentifier, in context: inout GeneratorContext) -> JSC.Identifier { fatalError("D1") }
    func key(of identifier: JSC.Identifier) -> IdentifierKey { fatalError("D1") }
    mutating func isArgumentNumber(_ identifier: JSC.Identifier, _ argumentNumber: Int32) -> Bool { fatalError("D1") }
    mutating func variable(
        _ property: JSC.Identifier,
        _ thisResolutionType: ThisResolutionType = .local,
        in context: inout GeneratorContext
    ) -> Variable { fatalError("D1") }
    // Creates the variable, or asserts that the already-created variable is sufficiently compatible.
    mutating func createVariable(
        _ property: JSC.Identifier,
        _ varKind: JSC.VarKind,
        _ symbolTable: JSC.JSGenSymbolTable,
        _ existingVariableMode: ExistingVariableMode = .verifyExisting,
        in context: inout GeneratorContext
    ) { fatalError("D1") }
    mutating func emitTDZCheck(_ target: RegisterID, in context: inout GeneratorContext) { fatalError("D1") }
    mutating func needsTDZCheck(_ variable: Variable) -> Bool { fatalError("D1") }
    mutating func emitTDZCheckIfNecessary(
        _ variable: Variable,
        _ target: RegisterID?,
        _ scope: RegisterID?,
        in context: inout GeneratorContext
    ) { fatalError("D1") }
    mutating func liftTDZCheckIfPossible(_ variable: Variable) { fatalError("D1") }
    mutating func hoistSloppyModeFunctionIfNecessary(_ metadata: FunctionMetadataHandle, in context: inout GeneratorContext) {
        fatalError("D1")
    }
    mutating func pushClassHeadLexicalScope(_ environment: VariableEnvironmentHandle, in context: inout GeneratorContext) {
        fatalError("D1")
    }
    mutating func popClassHeadLexicalScope(_ environment: VariableEnvironmentHandle, in context: inout GeneratorContext) {
        fatalError("D1")
    }
    mutating func tryResolveVariable(_ node: ExprID, in context: inout GeneratorContext) -> Variable? { fatalError("D1") }
    mutating func restoreScopeRegister(in context: inout GeneratorContext) { fatalError("D1") }
    mutating func restoreScopeRegister(_ lexicalScopeIndex: Int32, in context: inout GeneratorContext) { fatalError("D1") }
    func labelScopeDepthToLexicalScopeIndex(_ labelScopeDepth: Int32) -> Int32 { fatalError("D1") }
    mutating func emitPushCatchScope(_ environment: VariableEnvironmentHandle, _ scopeType: ScopeType, in context: inout GeneratorContext) {
        fatalError("D1")
    }
    mutating func emitPopCatchScope(_ environment: VariableEnvironmentHandle, in context: inout GeneratorContext) { fatalError("D1") }
    mutating func emitPushWithScope(_ objectScope: RegisterID, in context: inout GeneratorContext) -> RegisterID { fatalError("D1") }
    mutating func emitPopWithScope(in context: inout GeneratorContext) { fatalError("D1") }
    func isSuperUsedInInnerArrowFunction() -> Bool { fatalError("D1") }
    func isSuperCallUsedInInnerArrowFunction() -> Bool { fatalError("D1") }
    func isThisUsedInInnerArrowFunction() -> Bool { fatalError("D1") }
    mutating func pushLexicalScope(
        _ node: VariableEnvironmentNode,
        _ scopeType: ScopeType,
        _ tdzCheckOptimization: TDZCheckOptimization,
        _ nestedScopeType: NestedScopeType = .isNotNested,
        shouldInitializeBlockScopedFunctions: Bool = true,
        in context: inout GeneratorContext
    ) -> RegisterID? { fatalError("D1") }
    mutating func pushClassLexicalScope(_ node: VariableEnvironmentNode, in context: inout GeneratorContext) { fatalError("D1") }
    mutating func popLexicalScope(_ node: VariableEnvironmentNode, in context: inout GeneratorContext) { fatalError("D1") }
    mutating func prepareLexicalScopeForNextForLoopIteration(
        _ node: VariableEnvironmentNode,
        _ loopSymbolTable: RegisterID?,
        in context: inout GeneratorContext
    ) { fatalError("D1") }
    var labelScopeDepth: Int { labelScopes.count + Int(localScopeDepth) }
    var localScopeDepth: UInt32 { localScopeDepthValue }
    mutating func pushLocalControlFlowScope() { fatalError("D1") }
    mutating func popLocalControlFlowScope() { fatalError("D1") }
    mutating func preserveTDZStack(_ preserved: inout PreservedTDZStack) { fatalError("D1") }
    mutating func restoreTDZStack(_ preserved: PreservedTDZStack) { fatalError("D1") }
    func getPrivateTraits(_ name: JSC.Identifier, in context: inout GeneratorContext) -> JSC.PrivateNameEntry { fatalError("D1") }
    mutating func pushPrivateAccessNames(_ environment: JSC.JSGenPrivateNames, in context: inout GeneratorContext) { fatalError("D1") }
    mutating func popPrivateAccessNames() { fatalError("D1") }
    mutating func emitLoadPrivateName(_ variable: Variable, in context: inout GeneratorContext) -> RegisterID { fatalError("D1") }

    private mutating func pushLexicalScopeInternal(
        _ environment: VariableEnvironmentHandle,
        _ tdzCheckOptimization: TDZCheckOptimization,
        _ nestedScopeType: NestedScopeType,
        _ tdzRequirement: TDZRequirement,
        _ scopeType: ScopeType,
        _ scopeRegisterType: ScopeRegisterType,
        in context: inout GeneratorContext
    ) -> RegisterID? { fatalError("D1") }
    private mutating func initializeBlockScopedFunctions(
        _ environment: VariableEnvironmentHandle,
        _ functionStack: FunctionStackRange,
        _ constantSymbolTable: RegisterID?,
        in context: inout GeneratorContext
    ) { fatalError("D1") }
    private mutating func popLexicalScopeInternal(_ environment: VariableEnvironmentHandle, in context: inout GeneratorContext) {
        fatalError("D1")
    }
    private mutating func instantiateLexicalVariables(
        _ environment: VariableEnvironmentHandle,
        _ scopeType: ScopeType,
        _ symbolTable: JSC.JSGenSymbolTable,
        _ scopeRegisterType: ScopeRegisterType,
        in context: inout GeneratorContext,
        lookUpVarKind: (IdentifierKey) -> JSC.VarKind
    ) -> Bool { fatalError("D1") }
    private mutating func emitPrefillStackTDZVariables(
        _ environment: VariableEnvironmentHandle,
        _ symbolTable: JSC.JSGenSymbolTable,
        in context: inout GeneratorContext
    ) { fatalError("D1") }
    private mutating func emitGetParentScope(_ dst: RegisterID, _ scope: RegisterID, in context: inout GeneratorContext) -> RegisterID {
        fatalError("D1")
    }
    private mutating func emitPushFunctionNameScope(
        _ property: JSC.Identifier,
        _ value: RegisterID,
        isCaptured: Bool,
        in context: inout GeneratorContext
    ) { fatalError("D1") }
    private func isNewTargetUsedInInnerArrowFunction() -> Bool { fatalError("D1") }
    private func isArgumentsUsedInInnerArrowFunction() -> Bool { fatalError("D1") }
    private mutating func allocateCalleeSaveSpace(in context: inout GeneratorContext) { fatalError("D1") }
    private func variableForLocalEntry(
        _ property: JSC.Identifier,
        _ entry: JSC.SymbolTableEntry.Fast,
        symbolTableConstantIndex: Int32,
        isLexicallyScoped: Bool
    ) -> Variable { fatalError("D1") }
    private mutating func allocateScope(in context: inout GeneratorContext) { fatalError("D1") }
    // Initializes the stack form the parameter; does nothing for the symbol table.
    private mutating func initializeNextParameter(in context: inout GeneratorContext) -> RegisterID { fatalError("D1") }
    private func visibleNameForParameter(_ pattern: PatternID) -> IdentifierKey? { fatalError("D1") }
    private mutating func makeFunction(
        _ metadata: FunctionMetadataHandle,
        in context: inout GeneratorContext
    ) -> JSC.JSGenFunctionExecutable { fatalError("D1") }
    private mutating func getVariablesUnderTDZ(in context: inout GeneratorContext) -> JSC.JSGenTDZLink { fatalError("D1") }
    private func getParameterNames() -> [JSC.Identifier] { fatalError("D1") }
    private mutating func getAvailablePrivateAccessNames(in context: inout GeneratorContext) -> JSC.JSGenPrivateNames? { fatalError("D1") }
    private mutating func initializeParameters(_ parameters: ParameterRange, in context: inout GeneratorContext) { fatalError("D1") }
    private mutating func initializeVarLexicalEnvironment(
        _ symbolTableConstantIndex: Int32,
        _ functionSymbolTable: JSC.JSGenSymbolTable,
        hasCapturedVariables: Bool,
        in context: inout GeneratorContext
    ) { fatalError("D1") }
    private mutating func initializeDefaultParameterValuesAndSetupFunctionScopeStack(
        _ parameters: ParameterRange,
        isSimpleParameterList: Bool,
        _ functionNode: ScopeNode,
        _ functionSymbolTable: JSC.JSGenSymbolTable,
        symbolTableConstantIndex: Int32,
        captures: (IdentifierKey) -> Bool,
        shouldCreateArgumentsVariableInParameterScope: Bool,
        in context: inout GeneratorContext
    ) { fatalError("D1") }
    private mutating func initializeArrowFunctionContextScopeIfNeeded(
        _ functionSymbolTable: JSC.JSGenSymbolTable? = nil,
        canReuseLexicalEnvironment: Bool = false,
        in context: inout GeneratorContext
    ) { fatalError("D1") }
    private func needsDerivedConstructorInArrowFunctionLexicalEnvironment() -> Bool { fatalError("D1") }
    private mutating func pushTDZVariables(
        _ environment: VariableEnvironmentHandle,
        _ tdzCheckOptimization: TDZCheckOptimization,
        _ tdzRequirement: TDZRequirement,
        in context: inout GeneratorContext
    ) { fatalError("D1") }
}

// MARK: Values, operators, property access and calls (BytecodeGeneratorEmit.swift)

extension BytecodeGenerator {
    // Returns the register for the constant, in the order the C++ fills its constant pool.
    mutating func ensureThis(in context: inout GeneratorContext) -> RegisterID { fatalError("D2") }
    mutating func emitLoadArrowFunctionLexicalEnvironment(_ identifier: JSC.Identifier, in context: inout GeneratorContext) -> RegisterID {
        fatalError("D2")
    }
    mutating func emitLoadThisFromArrowFunctionLexicalEnvironment(in context: inout GeneratorContext) { fatalError("D2") }
    mutating func emitLoadNewTargetFromArrowFunctionLexicalEnvironment(in context: inout GeneratorContext) -> RegisterID {
        fatalError("D2")
    }
    mutating func addConstantIndex(in context: inout GeneratorContext) -> UInt32 { fatalError("D2") }
    @discardableResult
    mutating func emitLoad(_ dst: RegisterID?, _ value: Bool, in context: inout GeneratorContext) -> RegisterID? { fatalError("D2") }
    @discardableResult
    mutating func emitLoad(_ dst: RegisterID?, _ identifier: JSC.Identifier, in context: inout GeneratorContext) -> RegisterID? {
        fatalError("D2")
    }
    @discardableResult
    mutating func emitLoad(
        _ dst: RegisterID?,
        _ value: JSC.EncodedJSValue,
        _ representation: JSC.SourceCodeRepresentation = .Other,
        in context: inout GeneratorContext
    ) -> RegisterID? { fatalError("D2") }
    @discardableResult
    mutating func emitLoad(_ dst: RegisterID?, excludedList: [JSC.Identifier], in context: inout GeneratorContext) -> RegisterID? {
        fatalError("D2")
    }
    // The template emitUnaryOp<UnaryOp>: every unary op but op_negate, chosen by its opcode.
    mutating func emitUnaryOp(_ opcodeID: OpcodeID, dst: RegisterID, _ src: RegisterID, in context: inout GeneratorContext) -> RegisterID {
        fatalError("D2")
    }
    mutating func emitUnaryOp(
        _ opcodeID: OpcodeID,
        dst: RegisterID,
        _ src: RegisterID,
        _ type: JSC.ResultType,
        in context: inout GeneratorContext
    ) -> RegisterID { fatalError("D2") }
    // The template emitBinaryOp<BinaryOp> and the one taking an OpcodeID, which is the same choice made at run time.
    mutating func emitBinaryOp(
        _ opcodeID: OpcodeID,
        dst: RegisterID,
        _ src1: RegisterID,
        _ src2: RegisterID,
        _ types: JSC.OperandTypes = JSC.OperandTypes(),
        in context: inout GeneratorContext
    ) -> RegisterID { fatalError("D2") }
    mutating func emitEqualityOpImpl(_ dst: RegisterID, _ src1: RegisterID, _ src2: RegisterID, in context: inout GeneratorContext) -> Bool
    { fatalError("D2") }
    private mutating func tryEmitTypeofIsUndefinedForStringComparison(
        isNotTypeofUndefined: Bool,
        dst: RegisterID,
        _ src1: RegisterID,
        _ src2: RegisterID,
        in context: inout GeneratorContext
    ) -> Bool { fatalError("D2") }
    mutating func emitCreateThis(_ dst: RegisterID, in context: inout GeneratorContext) -> RegisterID { fatalError("D2") }
    mutating func emitCreatePromise(_ dst: RegisterID, newTarget: RegisterID, in context: inout GeneratorContext) -> RegisterID {
        fatalError("D2")
    }
    mutating func emitCreateGenerator(_ dst: RegisterID, newTarget: RegisterID, in context: inout GeneratorContext) -> RegisterID {
        fatalError("D2")
    }
    mutating func emitCreateAsyncGenerator(_ dst: RegisterID, newTarget: RegisterID, in context: inout GeneratorContext) -> RegisterID {
        fatalError("D2")
    }
    mutating func emitInstanceFieldInitializationIfNeeded(
        _ dst: RegisterID,
        constructor: RegisterID,
        divot: JSC.JSTextPosition,
        divotStart: JSC.JSTextPosition,
        divotEnd: JSC.JSTextPosition,
        in context: inout GeneratorContext
    ) -> RegisterID { fatalError("D2") }
    mutating func emitNewObject(_ dst: RegisterID, in context: inout GeneratorContext) -> RegisterID { fatalError("D2") }
    mutating func emitNewPromise(_ dst: RegisterID, in context: inout GeneratorContext) -> RegisterID { fatalError("D2") }
    mutating func emitNewGenerator(_ dst: RegisterID, in context: inout GeneratorContext) -> RegisterID { fatalError("D2") }
    mutating func emitNewAsyncFunctionGenerator(_ dst: RegisterID, in context: inout GeneratorContext) -> RegisterID { fatalError("D2") }
    // stops at first elision
    mutating func emitNewArray(
        _ dst: RegisterID,
        _ elements: ElementID?,
        length: UInt32,
        recommendedIndexingType: JSC.IndexingType,
        in context: inout GeneratorContext
    ) -> RegisterID { fatalError("D2") }
    mutating func emitNewArrayByReversingArguments(
        _ dst: RegisterID,
        _ arguments: inout CallArguments,
        in context: inout GeneratorContext
    ) -> RegisterID { fatalError("D2") }
    mutating func emitNewArrayBuffer(
        _ dst: RegisterID,
        constantArray: UInt32,
        recommendedIndexingType: JSC.IndexingType,
        in context: inout GeneratorContext
    ) -> RegisterID { fatalError("D2") }
    // FIXME: new_array_with_spread should use an array allocation profile and take a recommendedIndexingType
    mutating func emitNewArrayWithSpread(_ dst: RegisterID, _ elements: ElementID?, in context: inout GeneratorContext) -> RegisterID {
        fatalError("D2")
    }
    mutating func emitNewArrayWithSize(_ dst: RegisterID, length: RegisterID, in context: inout GeneratorContext) -> RegisterID {
        fatalError("D2")
    }
    mutating func emitNewArrayWithSpecies(
        _ dst: RegisterID,
        length: RegisterID,
        array: RegisterID,
        in context: inout GeneratorContext
    ) -> RegisterID { fatalError("D2") }
    mutating func emitNewFunction(_ dst: RegisterID, _ metadata: FunctionMetadataHandle, in context: inout GeneratorContext) -> RegisterID {
        fatalError("D2")
    }
    mutating func emitNewFunctionExpression(_ dst: RegisterID, _ node: ExprID, in context: inout GeneratorContext) -> RegisterID {
        fatalError("D2")
    }
    mutating func emitNewDefaultConstructor(
        _ dst: RegisterID,
        _ constructorKind: JSC.ConstructorKind,
        name: JSC.Identifier,
        ecmaName: JSC.Identifier,
        classSource: JSC.JSParseExtent,
        _ needsClassFieldInitializer: JSC.NeedsClassFieldInitializer,
        _ privateBrandRequirement: JSC.PrivateBrandRequirement,
        in context: inout GeneratorContext
    ) -> RegisterID { fatalError("D2") }
    mutating func emitNewClassFieldInitializerFunction(
        _ dst: RegisterID,
        _ classElementDefinitions: consuming [ClassElementDefinition],
        isDerived: Bool,
        in context: inout GeneratorContext
    ) -> RegisterID { fatalError("D2") }
    mutating func emitNewArrowFunctionExpression(_ dst: RegisterID, _ node: ExprID, in context: inout GeneratorContext) -> RegisterID {
        fatalError("D2")
    }
    mutating func emitNewMethodDefinition(_ dst: RegisterID, _ node: ExprID, in context: inout GeneratorContext) -> RegisterID {
        fatalError("D2")
    }
    mutating func emitNewRegExp(_ dst: RegisterID, regExpConstant: UInt32, in context: inout GeneratorContext) -> RegisterID {
        fatalError("D2")
    }
    mutating func shouldSetFunctionName(_ node: ExprID) -> Bool { fatalError("D2") }
    mutating func emitSetFunctionName(_ value: RegisterID, _ name: RegisterID, in context: inout GeneratorContext) { fatalError("D2") }
    mutating func emitSetFunctionName(_ value: RegisterID, _ name: JSC.Identifier, in context: inout GeneratorContext) { fatalError("D2") }
    @discardableResult
    mutating func moveLinkTimeConstant(_ dst: RegisterID?, _ type: JSC.LinkTimeConstant, in context: inout GeneratorContext) -> RegisterID {
        fatalError("D2")
    }
    @discardableResult
    mutating func moveEmptyValue(_ dst: RegisterID?, in context: inout GeneratorContext) -> RegisterID { fatalError("D2") }
    mutating func emitToNumber(_ dst: RegisterID, _ src: RegisterID, in context: inout GeneratorContext) -> RegisterID { fatalError("D2") }
    mutating func emitToNumeric(_ dst: RegisterID, _ src: RegisterID, in context: inout GeneratorContext) -> RegisterID { fatalError("D2") }
    mutating func emitToString(_ dst: RegisterID, _ src: RegisterID, in context: inout GeneratorContext) -> RegisterID { fatalError("D2") }
    mutating func emitToObject(
        _ dst: RegisterID,
        _ src: RegisterID,
        message: JSC.Identifier,
        in context: inout GeneratorContext
    ) -> RegisterID { fatalError("D2") }
    @discardableResult
    mutating func emitToThis(_ srcDst: RegisterID, in context: inout GeneratorContext) -> RegisterID { fatalError("D2") }
    mutating func emitToThis(in context: inout GeneratorContext) { emitToThis(thisRegister, in: &context) }
    mutating func emitInc(_ srcDst: RegisterID, in context: inout GeneratorContext) -> RegisterID { fatalError("D2") }
    mutating func emitDec(_ srcDst: RegisterID, in context: inout GeneratorContext) -> RegisterID { fatalError("D2") }
    mutating func emitInstanceof(
        _ dst: RegisterID,
        value: RegisterID,
        constructor: RegisterID,
        hasInstanceOrPrototype: RegisterID,
        in context: inout GeneratorContext
    ) -> RegisterID { fatalError("D2") }
    mutating func emitTypeOf(_ dst: RegisterID, _ src: RegisterID, in context: inout GeneratorContext) -> RegisterID { fatalError("D2") }
    mutating func emitInByVal(_ dst: RegisterID, property: RegisterID, base: RegisterID, in context: inout GeneratorContext) -> RegisterID {
        fatalError("D2")
    }
    mutating func emitInById(
        _ dst: RegisterID,
        base: RegisterID,
        property: JSC.Identifier,
        in context: inout GeneratorContext
    ) -> RegisterID { fatalError("D2") }
    mutating func emitGetLength(_ dst: RegisterID, base: RegisterID, in context: inout GeneratorContext) -> RegisterID { fatalError("D2") }
    mutating func emitGetById(
        _ dst: RegisterID,
        base: RegisterID,
        property: JSC.Identifier,
        in context: inout GeneratorContext
    ) -> RegisterID { fatalError("D2") }
    mutating func emitGetById(
        _ dst: RegisterID,
        base: RegisterID,
        thisValue: RegisterID,
        property: JSC.Identifier,
        in context: inout GeneratorContext
    ) -> RegisterID { fatalError("D2") }
    mutating func emitDirectGetById(
        _ dst: RegisterID,
        base: RegisterID,
        property: JSC.Identifier,
        in context: inout GeneratorContext
    ) -> RegisterID { fatalError("D2") }
    @discardableResult
    mutating func emitPutById(
        _ base: RegisterID,
        property: JSC.Identifier,
        value: RegisterID,
        in context: inout GeneratorContext
    ) -> RegisterID { fatalError("D2") }
    @discardableResult
    mutating func emitPutById(
        _ base: RegisterID,
        thisValue: RegisterID,
        property: JSC.Identifier,
        value: RegisterID,
        in context: inout GeneratorContext
    ) -> RegisterID { fatalError("D2") }
    @discardableResult
    mutating func emitDirectPutById(
        _ base: RegisterID,
        property: JSC.Identifier,
        value: RegisterID,
        in context: inout GeneratorContext
    ) -> RegisterID { fatalError("D2") }
    mutating func emitDeleteById(
        _ dst: RegisterID,
        base: RegisterID,
        property: JSC.Identifier,
        in context: inout GeneratorContext
    ) -> RegisterID { fatalError("D2") }
    mutating func emitGetByVal(_ dst: RegisterID, base: RegisterID, property: RegisterID, in context: inout GeneratorContext) -> RegisterID
    { fatalError("D2") }
    mutating func emitGetByVal(
        _ dst: RegisterID,
        base: RegisterID,
        thisValue: RegisterID,
        property: RegisterID,
        in context: inout GeneratorContext
    ) -> RegisterID { fatalError("D2") }
    mutating func emitGetPrototypeOf(_ dst: RegisterID, value: RegisterID, in context: inout GeneratorContext) -> RegisterID {
        fatalError("D2")
    }
    @discardableResult
    mutating func emitPutByVal(
        _ base: RegisterID,
        property: RegisterID,
        value: RegisterID,
        in context: inout GeneratorContext
    ) -> RegisterID { fatalError("D2") }
    @discardableResult
    mutating func emitPutByVal(
        _ base: RegisterID,
        thisValue: RegisterID,
        property: RegisterID,
        value: RegisterID,
        in context: inout GeneratorContext
    ) -> RegisterID { fatalError("D2") }
    @discardableResult
    mutating func emitPutByValWithECMAMode(
        _ base: RegisterID,
        thisValue: RegisterID,
        property: RegisterID,
        value: RegisterID,
        _ ecmaMode: JSC.ECMAMode,
        in context: inout GeneratorContext
    ) -> RegisterID { fatalError("D2") }
    @discardableResult
    mutating func emitEnumeratorPutByVal(
        _ forInContext: Int,
        base: RegisterID,
        property: RegisterID,
        value: RegisterID,
        in context: inout GeneratorContext
    ) -> RegisterID { fatalError("D2") }
    @discardableResult
    mutating func emitDirectPutByVal(
        _ base: RegisterID,
        property: RegisterID,
        value: RegisterID,
        in context: inout GeneratorContext
    ) -> RegisterID { fatalError("D2") }
    mutating func emitDeleteByVal(
        _ dst: RegisterID,
        base: RegisterID,
        property: RegisterID,
        in context: inout GeneratorContext
    ) -> RegisterID { fatalError("D2") }
    mutating func emitGetInternalField(_ dst: RegisterID, base: RegisterID, index: UInt32, in context: inout GeneratorContext) -> RegisterID
    { fatalError("D2") }
    @discardableResult
    mutating func emitPutInternalField(
        _ base: RegisterID,
        index: UInt32,
        value: RegisterID,
        in context: inout GeneratorContext
    ) -> RegisterID { fatalError("D2") }
    @discardableResult
    mutating func emitDefinePrivateField(
        _ base: RegisterID,
        property: RegisterID,
        value: RegisterID,
        in context: inout GeneratorContext
    ) -> RegisterID { fatalError("D2") }
    @discardableResult
    mutating func emitPrivateFieldPut(
        _ base: RegisterID,
        property: RegisterID,
        value: RegisterID,
        in context: inout GeneratorContext
    ) -> RegisterID { fatalError("D2") }
    mutating func emitGetPrivateName(
        _ dst: RegisterID,
        base: RegisterID,
        property: RegisterID,
        in context: inout GeneratorContext
    ) -> RegisterID { fatalError("D2") }
    mutating func emitHasPrivateName(
        _ dst: RegisterID,
        base: RegisterID,
        property: RegisterID,
        in context: inout GeneratorContext
    ) -> RegisterID { fatalError("D2") }
    mutating func emitHasStructureWithFlags(
        _ dst: RegisterID,
        _ src: RegisterID,
        flags: UInt32,
        in context: inout GeneratorContext
    ) -> RegisterID { fatalError("D2") }
    mutating func emitCreatePrivateBrand(
        divot: JSC.JSTextPosition,
        divotStart: JSC.JSTextPosition,
        divotEnd: JSC.JSTextPosition,
        in context: inout GeneratorContext
    ) { fatalError("D2") }
    mutating func emitInstallPrivateBrand(_ target: RegisterID, in context: inout GeneratorContext) { fatalError("D2") }
    mutating func emitInstallPrivateClassBrand(_ target: RegisterID, in context: inout GeneratorContext) { fatalError("D2") }
    mutating func emitGetPrivateBrand(
        _ dst: RegisterID,
        scope: RegisterID,
        isStatic: Bool,
        in context: inout GeneratorContext
    ) -> RegisterID { fatalError("D2") }
    mutating func emitHasPrivateBrand(
        _ dst: RegisterID,
        base: RegisterID,
        brand: RegisterID,
        isStatic: Bool,
        in context: inout GeneratorContext
    ) -> RegisterID { fatalError("D2") }
    mutating func emitCheckPrivateBrand(_ base: RegisterID, brand: RegisterID, isStatic: Bool, in context: inout GeneratorContext) {
        fatalError("D2")
    }
    mutating func emitSuperSamplerBegin(in context: inout GeneratorContext) { fatalError("D2") }
    mutating func emitSuperSamplerEnd(in context: inout GeneratorContext) { fatalError("D2") }
    mutating func emitIdWithProfile(_ src: RegisterID, profile: JSC.SpeculatedType, in context: inout GeneratorContext) -> RegisterID {
        fatalError("D2")
    }
    mutating func emitUnreachable(in context: inout GeneratorContext) { fatalError("D2") }
    mutating func emitPutGetterById(
        _ base: RegisterID,
        property: JSC.Identifier,
        propertyDescriptorOptions: UInt32,
        getter: RegisterID,
        in context: inout GeneratorContext
    ) { fatalError("D2") }
    mutating func emitPutSetterById(
        _ base: RegisterID,
        property: JSC.Identifier,
        propertyDescriptorOptions: UInt32,
        setter: RegisterID,
        in context: inout GeneratorContext
    ) { fatalError("D2") }
    mutating func emitPutGetterSetter(
        _ base: RegisterID,
        property: JSC.Identifier,
        attributes: UInt32,
        getter: RegisterID,
        setter: RegisterID,
        in context: inout GeneratorContext
    ) { fatalError("D2") }
    mutating func emitPutGetterByVal(
        _ base: RegisterID,
        property: RegisterID,
        propertyDescriptorOptions: UInt32,
        getter: RegisterID,
        in context: inout GeneratorContext
    ) { fatalError("D2") }
    mutating func emitPutSetterByVal(
        _ base: RegisterID,
        property: RegisterID,
        propertyDescriptorOptions: UInt32,
        setter: RegisterID,
        in context: inout GeneratorContext
    ) { fatalError("D2") }
    mutating func emitGetArgument(_ dst: RegisterID, index: Int32, in context: inout GeneratorContext) -> RegisterID { fatalError("D2") }
    // Initialize object with generator fields (@generatorThis, @generatorNext, @generatorState, @generatorFrame)
    mutating func emitPutGeneratorFields(nextFunction: RegisterID, in context: inout GeneratorContext) { fatalError("D2") }
    mutating func emitPutAsyncGeneratorFields(nextFunction: RegisterID, in context: inout GeneratorContext) { fatalError("D2") }
    func expectedFunctionForIdentifier(_ identifier: JSC.Identifier) -> ExpectedFunction { fatalError("D2") }
    // The public emitCall and the template emitCall<CallOp>: op_call, op_call_ignore_result or op_tail_call.
    mutating func emitCall(
        _ dst: RegisterID,
        _ function: RegisterID,
        _ expectedFunction: ExpectedFunction,
        _ arguments: inout CallArguments,
        divot: JSC.JSTextPosition,
        divotStart: JSC.JSTextPosition,
        divotEnd: JSC.JSTextPosition,
        _ debuggableCall: DebuggableCall,
        in context: inout GeneratorContext
    ) -> RegisterID { fatalError("D2") }
    private mutating func emitCall(
        _ opcodeID: OpcodeID,
        _ dst: RegisterID,
        _ function: RegisterID,
        _ expectedFunction: ExpectedFunction,
        _ arguments: inout CallArguments,
        divot: JSC.JSTextPosition,
        divotStart: JSC.JSTextPosition,
        divotEnd: JSC.JSTextPosition,
        _ debuggableCall: DebuggableCall,
        in context: inout GeneratorContext
    ) -> RegisterID { fatalError("D2") }
    mutating func emitCallInTailPosition(
        _ dst: RegisterID,
        _ function: RegisterID,
        _ expectedFunction: ExpectedFunction,
        _ arguments: inout CallArguments,
        divot: JSC.JSTextPosition,
        divotStart: JSC.JSTextPosition,
        divotEnd: JSC.JSTextPosition,
        _ debuggableCall: DebuggableCall,
        in context: inout GeneratorContext
    ) -> RegisterID { fatalError("D2") }
    mutating func emitCallDirectEval(
        _ dst: RegisterID,
        _ function: RegisterID,
        _ arguments: inout CallArguments,
        divot: JSC.JSTextPosition,
        divotStart: JSC.JSTextPosition,
        divotEnd: JSC.JSTextPosition,
        _ debuggableCall: DebuggableCall,
        in context: inout GeneratorContext
    ) -> RegisterID { fatalError("D2") }
    // The public emitCallVarargs and the template emitCallVarargs<CallOp>: op_call_varargs, op_tail_call_varargs or op_construct_varargs.
    mutating func emitCallVarargs(
        _ dst: RegisterID,
        _ function: RegisterID,
        thisRegister: RegisterID?,
        arguments: RegisterID,
        firstFreeRegister: RegisterID,
        firstVarArgOffset: Int32,
        divot: JSC.JSTextPosition,
        divotStart: JSC.JSTextPosition,
        divotEnd: JSC.JSTextPosition,
        _ debuggableCall: DebuggableCall,
        in context: inout GeneratorContext
    ) -> RegisterID { fatalError("D2") }
    private mutating func emitCallVarargs(
        _ opcodeID: OpcodeID,
        _ dst: RegisterID,
        _ function: RegisterID,
        thisRegister: RegisterID?,
        arguments: RegisterID,
        firstFreeRegister: RegisterID,
        firstVarArgOffset: Int32,
        divot: JSC.JSTextPosition,
        divotStart: JSC.JSTextPosition,
        divotEnd: JSC.JSTextPosition,
        _ debuggableCall: DebuggableCall,
        in context: inout GeneratorContext
    ) -> RegisterID { fatalError("D2") }
    mutating func emitCallVarargsWithSpread(
        _ dst: RegisterID,
        _ function: RegisterID,
        thisRegister: RegisterID?,
        _ elements: ElementID?,
        divot: JSC.JSTextPosition,
        divotStart: JSC.JSTextPosition,
        divotEnd: JSC.JSTextPosition,
        _ debuggableCall: DebuggableCall,
        in context: inout GeneratorContext
    ) -> RegisterID { fatalError("D2") }
    mutating func emitCallVarargsInTailPosition(
        _ dst: RegisterID,
        _ function: RegisterID,
        thisRegister: RegisterID?,
        arguments: RegisterID,
        firstFreeRegister: RegisterID,
        firstVarArgOffset: Int32,
        divot: JSC.JSTextPosition,
        divotStart: JSC.JSTextPosition,
        divotEnd: JSC.JSTextPosition,
        _ debuggableCall: DebuggableCall,
        in context: inout GeneratorContext
    ) -> RegisterID { fatalError("D2") }
    mutating func emitConstructVarargs(
        _ dst: RegisterID,
        _ function: RegisterID,
        thisRegister: RegisterID?,
        arguments: RegisterID,
        firstFreeRegister: RegisterID,
        firstVarArgOffset: Int32,
        divot: JSC.JSTextPosition,
        divotStart: JSC.JSTextPosition,
        divotEnd: JSC.JSTextPosition,
        _ debuggableCall: DebuggableCall,
        in context: inout GeneratorContext
    ) -> RegisterID { fatalError("D2") }
    private mutating func emitSuperConstructVarargs(
        _ dst: RegisterID,
        _ function: RegisterID,
        thisRegister: RegisterID?,
        arguments: RegisterID,
        firstFreeRegister: RegisterID,
        firstVarArgOffset: Int32,
        divot: JSC.JSTextPosition,
        divotStart: JSC.JSTextPosition,
        divotEnd: JSC.JSTextPosition,
        _ debuggableCall: DebuggableCall,
        in context: inout GeneratorContext
    ) -> RegisterID { fatalError("D2") }
    mutating func emitCallIgnoreResult(
        _ dst: RegisterID,
        _ function: RegisterID,
        _ expectedFunction: ExpectedFunction,
        _ arguments: inout CallArguments,
        divot: JSC.JSTextPosition,
        divotStart: JSC.JSTextPosition,
        divotEnd: JSC.JSTextPosition,
        _ debuggableCall: DebuggableCall,
        in context: inout GeneratorContext
    ) { fatalError("D2") }
    mutating func emitCallDefineProperty(
        _ newObject: RegisterID,
        propertyNameRegister: RegisterID,
        valueRegister: RegisterID?,
        getterRegister: RegisterID?,
        setterRegister: RegisterID?,
        options: UInt32,
        _ position: JSC.JSTextPosition,
        in context: inout GeneratorContext
    ) { fatalError("D2") }
    mutating func emitGetTemplateObject(_ dst: RegisterID, _ node: ExprID, in context: inout GeneratorContext) -> RegisterID {
        fatalError("D2")
    }
    mutating func emitGetGlobalPrivate(_ dst: RegisterID, property: JSC.Identifier, in context: inout GeneratorContext) -> RegisterID {
        fatalError("D2")
    }
    mutating func emitConstruct(
        _ dst: RegisterID,
        _ function: RegisterID,
        lazyThis: RegisterID?,
        _ expectedFunction: ExpectedFunction,
        _ arguments: inout CallArguments,
        divot: JSC.JSTextPosition,
        divotStart: JSC.JSTextPosition,
        divotEnd: JSC.JSTextPosition,
        in context: inout GeneratorContext
    ) -> RegisterID { fatalError("D2") }
    mutating func emitSuperConstruct(
        _ dst: RegisterID,
        _ function: RegisterID,
        lazyThis: RegisterID?,
        _ expectedFunction: ExpectedFunction,
        _ arguments: inout CallArguments,
        divot: JSC.JSTextPosition,
        divotStart: JSC.JSTextPosition,
        divotEnd: JSC.JSTextPosition,
        isDefaultDerivedConstructorCall: Bool,
        in context: inout GeneratorContext
    ) -> RegisterID { fatalError("D2") }
    // The template emitConstructImpl<ConstructOp>: op_construct or op_super_construct.
    private mutating func emitConstructImpl(
        _ opcodeID: OpcodeID,
        _ dst: RegisterID,
        _ function: RegisterID,
        lazyThis: RegisterID?,
        _ expectedFunction: ExpectedFunction,
        _ arguments: inout CallArguments,
        divot: JSC.JSTextPosition,
        divotStart: JSC.JSTextPosition,
        divotEnd: JSC.JSTextPosition,
        isDefaultDerivedConstructorCall: Bool,
        in context: inout GeneratorContext
    ) -> RegisterID { fatalError("D2") }
    // Helper for emitCall() and emitConstruct(). This works because the set of
    // expected functions have identical behavior for both call and construct
    // (i.e. "Object()" is identical to "new Object()").
    private mutating func emitExpectedFunctionSnippet(
        _ dst: RegisterID,
        _ function: RegisterID,
        _ expectedFunction: ExpectedFunction,
        _ arguments: inout CallArguments,
        done: Label,
        in context: inout GeneratorContext
    ) -> ExpectedFunction { fatalError("D2") }
    private func computeFeaturesForCallDirectEval() -> JSC.LexicallyScopedFeatures { fatalError("D2") }
    // Evaluates elements into a fresh descending range of registers, spreading where marked, and
    // returns the index of the bit vector that says which elements were spread.
    private mutating func emitSpreadElements(_ elements: ElementID?, argv: inout [RegisterID], in context: inout GeneratorContext) -> UInt32
    { fatalError("D2") }
    mutating func emitStrcat(_ dst: RegisterID, _ src: RegisterID, count: Int32, in context: inout GeneratorContext) -> RegisterID {
        fatalError("D2")
    }
    mutating func emitToPrimitive(_ dst: RegisterID, _ src: RegisterID, in context: inout GeneratorContext) { fatalError("D2") }
    mutating func emitToPropertyKey(_ dst: RegisterID, _ src: RegisterID, in context: inout GeneratorContext) -> RegisterID {
        fatalError("D2")
    }
    mutating func emitToPropertyKeyOrNumber(_ dst: RegisterID, _ src: RegisterID, in context: inout GeneratorContext) -> RegisterID {
        fatalError("D2")
    }
    func resolveType() -> JSC.ResolveType { fatalError("D2") }
    mutating func emitResolveConstantLocal(_ dst: RegisterID, _ variable: Variable, in context: inout GeneratorContext) -> RegisterID {
        fatalError("D2")
    }
    mutating func emitResolveScope(_ dst: RegisterID?, _ variable: Variable, in context: inout GeneratorContext) -> RegisterID? {
        fatalError("D2")
    }
    mutating func emitGetFromScope(
        _ dst: RegisterID,
        scope: RegisterID?,
        _ variable: Variable,
        _ resolveMode: JSC.ResolveMode,
        in context: inout GeneratorContext
    ) -> RegisterID { fatalError("D2") }
    @discardableResult
    mutating func emitPutToScope(
        _ scope: RegisterID?,
        _ variable: Variable,
        value: RegisterID,
        _ resolveMode: JSC.ResolveMode,
        _ initializationMode: JSC.InitializationMode,
        in context: inout GeneratorContext
    ) -> RegisterID { fatalError("D2") }
    @discardableResult
    mutating func emitPutToScopeDynamic(
        _ scope: RegisterID,
        _ identifier: JSC.Identifier,
        value: RegisterID,
        _ resolveMode: JSC.ResolveMode,
        _ initializationMode: JSC.InitializationMode,
        in context: inout GeneratorContext
    ) -> RegisterID { fatalError("D2") }
    mutating func emitResolveScopeForHoistingFuncDeclInEval(
        _ dst: RegisterID,
        _ property: JSC.Identifier,
        in context: inout GeneratorContext
    ) -> RegisterID { fatalError("D2") }
    @discardableResult
    mutating func initializeVariable(_ variable: Variable, value: RegisterID, in context: inout GeneratorContext) -> RegisterID {
        fatalError("D2")
    }
    mutating func emitIsCellWithType(
        _ dst: RegisterID,
        _ src: RegisterID,
        _ type: JSC.JSType,
        in context: inout GeneratorContext
    ) -> RegisterID { fatalError("D2") }
    mutating func emitIsObject(_ dst: RegisterID, _ src: RegisterID, in context: inout GeneratorContext) -> RegisterID { fatalError("D2") }
    mutating func emitIsCallable(_ dst: RegisterID, _ src: RegisterID, in context: inout GeneratorContext) -> RegisterID {
        fatalError("D2")
    }
    mutating func emitIsConstructor(_ dst: RegisterID, _ src: RegisterID, in context: inout GeneratorContext) -> RegisterID {
        fatalError("D2")
    }
    mutating func emitIsNumber(_ dst: RegisterID, _ src: RegisterID, in context: inout GeneratorContext) -> RegisterID { fatalError("D2") }
    mutating func emitIsUndefinedOrNull(_ dst: RegisterID, _ src: RegisterID, in context: inout GeneratorContext) -> RegisterID {
        fatalError("D2")
    }
    mutating func emitIsEmpty(_ dst: RegisterID, _ src: RegisterID, in context: inout GeneratorContext) -> RegisterID { fatalError("D2") }
    mutating func emitRequireObjectCoercible(_ value: RegisterID, error: StaticString, in context: inout GeneratorContext) {
        fatalError("D2")
    }
    mutating func emitRequireObjectCoercibleForDestructuring(
        _ value: RegisterID,
        propertyName: JSC.Identifier?,
        in context: inout GeneratorContext
    ) { fatalError("D2") }
    mutating func emitRestParameter(_ result: RegisterID, numParametersToSkip: UInt32, in context: inout GeneratorContext) -> RegisterID {
        fatalError("D2")
    }
    mutating func emitReadOnlyExceptionIfNeeded(_ variable: Variable, in context: inout GeneratorContext) -> Bool { fatalError("D2") }
    mutating func emitArgumentCount(_ dst: RegisterID, in context: inout GeneratorContext) -> RegisterID { fatalError("D2") }
    mutating func emitPutThisToArrowFunctionContextScope(in context: inout GeneratorContext) { fatalError("D2") }
    mutating func emitPutNewTargetToArrowFunctionContextScope(in context: inout GeneratorContext) { fatalError("D2") }
    mutating func emitPutDerivedConstructorToArrowFunctionContextScope(in context: inout GeneratorContext) { fatalError("D2") }
    mutating func emitLoadDerivedConstructorFromArrowFunctionLexicalEnvironment(in context: inout GeneratorContext) -> RegisterID {
        fatalError("D2")
    }
    mutating func emitLoadDerivedConstructor(in context: inout GeneratorContext) -> RegisterID { fatalError("D2") }
    // This doesn't emit expression info. If using this, make sure you shouldn't be emitting text offset.
    mutating func emitProfileType(_ registerToProfile: RegisterID, _ flag: JSC.ProfileTypeBytecodeFlag, in context: inout GeneratorContext)
    { fatalError("D2") }
    // These variables are associated with variables in a program. They could be Locals, ResolvedClosureVar, or ClosureVar.
    mutating func emitProfileType(
        _ registerToProfile: RegisterID,
        _ variable: Variable,
        startDivot: JSC.JSTextPosition,
        endDivot: JSC.JSTextPosition,
        in context: inout GeneratorContext
    ) { fatalError("D2") }
    mutating func emitProfileType(
        _ registerToProfile: RegisterID,
        _ flag: JSC.ProfileTypeBytecodeFlag,
        startDivot: JSC.JSTextPosition,
        endDivot: JSC.JSTextPosition,
        in context: inout GeneratorContext
    ) { fatalError("D2") }
    // These are not associated with variables and don't have a global id.
    mutating func emitProfileType(
        _ registerToProfile: RegisterID,
        startDivot: JSC.JSTextPosition,
        endDivot: JSC.JSTextPosition,
        in context: inout GeneratorContext
    ) { fatalError("D2") }
    mutating func emitProfileControlFlow(_ textOffset: Int32, in context: inout GeneratorContext) { fatalError("D2") }
    private mutating func emitTypeProfilerExpressionInfo(
        startDivot: JSC.JSTextPosition,
        endDivot: JSC.JSTextPosition,
        in context: inout GeneratorContext
    ) { fatalError("D2") }
    mutating func emitDebugHook(
        _ type: JSC.DebugHookType,
        _ position: JSC.JSTextPosition,
        data: RegisterID? = nil,
        in context: inout GeneratorContext
    ) { fatalError("D2") }
    mutating func emitDebugHook(_ node: StmtID, data: RegisterID? = nil, in context: inout GeneratorContext) { fatalError("D2") }
    mutating func emitDebugHook(_ node: ExprID, data: RegisterID? = nil, in context: inout GeneratorContext) { fatalError("D2") }
    mutating func emitWillLeaveCallFrameDebugHook(in context: inout GeneratorContext) { fatalError("D2") }
    mutating func emitMove(_ dst: RegisterID, _ src: RegisterID, in context: inout GeneratorContext) -> RegisterID { fatalError("D2") }
    private mutating func retrieveLastUnaryOp(in context: inout GeneratorContext) -> (dstIndex: Int32, srcIndex: Int32) { fatalError("D2") }
    private mutating func emitLogShadowChickenPrologueIfNecessary(in context: inout GeneratorContext) { fatalError("D2") }
    private mutating func emitLogShadowChickenTailIfNecessary(in context: inout GeneratorContext) { fatalError("D2") }
    private func hasConstant(_ identifier: JSC.Identifier) -> Bool { fatalError("D2") }
    private mutating func addConstant(_ identifier: JSC.Identifier, in context: inout GeneratorContext) -> UInt32 { fatalError("D2") }
    private mutating func addConstantValue(
        _ value: JSC.EncodedJSValue,
        _ representation: JSC.SourceCodeRepresentation = .Other,
        in context: inout GeneratorContext
    ) -> RegisterID { fatalError("D2") }
    private mutating func addConstantEmptyValue(in context: inout GeneratorContext) -> RegisterID { fatalError("D2") }
    mutating func addStringConstant(_ identifier: JSC.Identifier, in context: inout GeneratorContext) -> UInt32 { fatalError("D2") }
    mutating func addBigIntConstant(
        _ identifier: JSC.Identifier,
        radix: UInt8,
        sign: Bool,
        in context: inout GeneratorContext
    ) -> JSC.EncodedJSValue { fatalError("D2") }
    mutating func addTemplateObjectConstant(endOffset: Int32, in context: inout GeneratorContext) -> RegisterID { fatalError("D2") }
    @discardableResult
    mutating func emitThrowExpressionTooDeepException(in context: inout GeneratorContext) -> RegisterID? { fatalError("D2") }
}

// MARK: Control flow (BytecodeGeneratorControlFlow.swift)

extension BytecodeGenerator {
    mutating func newFinallyContext(finallyLabel: Label, in context: inout GeneratorContext) -> FinallyContextID { fatalError("D3") }
    mutating func releaseFinallyContext(_ finallyContext: FinallyContextID) { fatalError("D3") }
    mutating func emitAsyncIteratorOpen(
        _ iterator: RegisterID,
        next: RegisterID,
        symbolIterator: RegisterID,
        iterable: inout CallArguments,
        _ node: ThrowableExpressionData,
        in context: inout GeneratorContext
    ) { fatalError("D3") }
    mutating func emitGetGenericAsyncIterator(
        _ iterator: RegisterID,
        next: RegisterID,
        subject: RegisterID,
        _ node: ThrowableExpressionData,
        in context: inout GeneratorContext
    ) { fatalError("D3") }
    mutating func emitAsyncIteratorNext(
        _ dst: RegisterID,
        next: RegisterID,
        iterator: RegisterID,
        value: RegisterID,
        _ node: ThrowableExpressionData,
        in context: inout GeneratorContext
    ) -> RegisterID { fatalError("D3") }
    mutating func emitTryWithFinallyThatDoesNotShadowException(emitTry: Body, emitFinally: Body, in context: inout GeneratorContext) {
        fatalError("D3")
    }
    mutating func emitTryWithFinallyThatDoesNotShadowException(
        _ finallyContext: FinallyContextID,
        emitTry: Body,
        emitFinally: Body,
        in context: inout GeneratorContext
    ) { fatalError("D3") }
    // Explicit Resource Management: using declarations
    mutating func emitPrepareDisposable(
        _ value: RegisterID,
        divot: JSC.JSTextPosition,
        isAsync: Bool = false,
        in context: inout GeneratorContext
    ) { fatalError("D3") }
    mutating func emitUsingBodyScope(usingCount: UInt32, hasAwaitUsing: Bool, emitBody: Body, in context: inout GeneratorContext) {
        fatalError("D3")
    }
    mutating func emitBodyWithUsingIfNeeded(usingCount: UInt32, hasAwaitUsing: Bool, emitBody: Body, in context: inout GeneratorContext) {
        fatalError("D3")
    }
    mutating func emitEnumeration(
        _ enumerationNode: ThrowableExpressionData,
        subject: ExprID,
        forOf: StmtID? = nil,
        forLoopSymbolTable: RegisterID? = nil,
        in context: inout GeneratorContext,
        _ callBack: (inout BytecodeGenerator, inout GeneratorContext, RegisterID) -> Void
    ) { fatalError("D3") }
    @discardableResult
    mutating func emitReturn(_ src: RegisterID, in context: inout GeneratorContext) -> RegisterID { fatalError("D3") }
    mutating func emitLoopHint(in context: inout GeneratorContext) { fatalError("D3") }
    mutating func emitJump(_ target: Label, in context: inout GeneratorContext) { fatalError("D3") }
    mutating func emitJumpIfTrue(_ condition: RegisterID, _ target: Label, in context: inout GeneratorContext) { fatalError("D3") }
    mutating func emitJumpIfFalse(_ condition: RegisterID, _ target: Label, in context: inout GeneratorContext) { fatalError("D3") }
    mutating func emitJumpIfNotFunctionCall(_ condition: RegisterID, _ target: Label, in context: inout GeneratorContext) {
        fatalError("D3")
    }
    mutating func emitJumpIfNotFunctionApply(_ condition: RegisterID, _ target: Label, in context: inout GeneratorContext) {
        fatalError("D3")
    }
    mutating func emitJumpIfNotReflectConstruct(_ condition: RegisterID, _ target: Label, in context: inout GeneratorContext) {
        fatalError("D3")
    }
    mutating func emitJumpIfNotEvalFunction(_ condition: RegisterID, _ target: Label, in context: inout GeneratorContext) {
        fatalError("D3")
    }
    mutating func emitJumpIfEmptyPropertyNameEnumerator(_ condition: RegisterID, _ target: Label, in context: inout GeneratorContext) {
        fatalError("D3")
    }
    mutating func emitJumpIfSentinelString(_ condition: RegisterID, _ target: Label, in context: inout GeneratorContext) {
        fatalError("D3")
    }
    mutating func emitWideJumpIfNotFunctionHasOwnProperty(
        _ condition: RegisterID,
        _ target: Label,
        in context: inout GeneratorContext
    ) -> UInt32 { fatalError("D3") }
    mutating func recordHasOwnPropertyInForInLoop(_ forInContext: Int, branchOffset: UInt32, genericPath: Label) { fatalError("D3") }
    // The template fuseCompareAndJump<BinOp, JmpOp>: the compare op the last instruction is, and the jump to fuse it into.
    mutating func fuseCompareAndJump(
        _ binaryOp: OpcodeID,
        _ jumpOp: OpcodeID,
        _ condition: RegisterID,
        _ target: Label,
        swapOperands: Bool = false,
        in context: inout GeneratorContext
    ) -> Bool { fatalError("D3") }
    // The template fuseTestAndJmp<UnaryOp, JmpOp>.
    mutating func fuseTestAndJmp(
        _ unaryOp: OpcodeID,
        _ jumpOp: OpcodeID,
        _ condition: RegisterID,
        _ target: Label,
        in context: inout GeneratorContext
    ) -> Bool { fatalError("D3") }
    mutating func emitEnter(in context: inout GeneratorContext) { fatalError("D3") }
    mutating func emitCheckTraps(in context: inout GeneratorContext) { fatalError("D3") }
    mutating func emitGetPropertyEnumerator(_ dst: RegisterID, base: RegisterID, in context: inout GeneratorContext) -> RegisterID {
        fatalError("D3")
    }
    mutating func emitEnumeratorNext(
        propertyName: RegisterID,
        mode: RegisterID,
        index: RegisterID,
        base: RegisterID,
        enumerator: RegisterID,
        in context: inout GeneratorContext
    ) { fatalError("D3") }
    mutating func emitEnumeratorHasOwnProperty(
        _ dst: RegisterID,
        base: RegisterID,
        mode: RegisterID,
        propertyName: RegisterID,
        index: RegisterID,
        enumerator: RegisterID,
        in context: inout GeneratorContext
    ) -> RegisterID { fatalError("D3") }
    mutating func emitIteratorOpen(
        _ iterator: RegisterID,
        nextOrIndex: RegisterID,
        symbolIterator: RegisterID,
        iterable: inout CallArguments,
        _ node: ThrowableExpressionData,
        in context: inout GeneratorContext
    ) { fatalError("D3") }
    mutating func emitIteratorNext(
        done: RegisterID,
        value: RegisterID,
        iterable: RegisterID,
        nextOrIndex: RegisterID,
        iterator: inout CallArguments,
        _ node: ThrowableExpressionData,
        in context: inout GeneratorContext
    ) { fatalError("D3") }
    mutating func emitGetGenericIterator(
        _ argument: RegisterID,
        _ node: ThrowableExpressionData,
        in context: inout GeneratorContext
    ) -> RegisterID { fatalError("D3") }
    mutating func emitIteratorGenericNext(
        _ dst: RegisterID,
        nextMethod: RegisterID,
        iterator: RegisterID,
        _ node: ThrowableExpressionData,
        _ emitAwait: EmitAwait = .no,
        in context: inout GeneratorContext
    ) -> RegisterID { fatalError("D3") }
    mutating func emitIteratorGenericNextWithValue(
        _ dst: RegisterID,
        nextMethod: RegisterID,
        iterator: RegisterID,
        value: RegisterID,
        _ node: ThrowableExpressionData,
        in context: inout GeneratorContext
    ) -> RegisterID { fatalError("D3") }
    mutating func emitIteratorGenericClose(
        _ iterator: RegisterID,
        _ node: ThrowableExpressionData,
        _ emitAwait: EmitAwait = .no,
        in context: inout GeneratorContext
    ) { fatalError("D3") }
    mutating func emitIteratorClose(
        _ iterator: RegisterID,
        nextOrIndex: RegisterID,
        iterable: RegisterID,
        _ node: ThrowableExpressionData,
        in context: inout GeneratorContext
    ) { fatalError("D3") }
    private mutating func emitCallIterator(
        _ iterator: RegisterID,
        argument: RegisterID,
        _ node: ThrowableExpressionData,
        in context: inout GeneratorContext
    ) -> RegisterID { fatalError("D3") }
    // Start a try block. 'start' must have been emitted.
    mutating func pushTry(start: Label, handlerLabel: Label, _ handlerType: JSC.HandlerType) -> TryDataID { fatalError("D3") }
    // End a try block. 'end' must have been emitted.
    mutating func popTry(_ tryData: TryDataID, end: Label) { fatalError("D3") }
    mutating func emitOutOfLineCatchHandler(
        thrownValueRegister: RegisterID,
        completionTypeRegister: RegisterID?,
        _ tryData: TryDataID,
        in context: inout GeneratorContext
    ) { fatalError("D3") }
    mutating func emitOutOfLineFinallyHandler(
        exceptionRegister: RegisterID,
        completionTypeRegister: RegisterID,
        _ tryData: TryDataID,
        in context: inout GeneratorContext
    ) { fatalError("D3") }
    private mutating func emitOutOfLineExceptionHandler(
        exceptionRegister: RegisterID?,
        thrownValueRegister: RegisterID?,
        completionTypeRegister: RegisterID?,
        _ tryData: TryDataID,
        in context: inout GeneratorContext
    ) { fatalError("D3") }
    mutating func emitThrow(_ exception: RegisterID, in context: inout GeneratorContext) { fatalError("D3") }
    mutating func emitThrowStaticError(_ errorType: JSC.ErrorTypeWithExtension, _ message: RegisterID, in context: inout GeneratorContext) {
        fatalError("D3")
    }
    mutating func emitThrowStaticError(_ errorType: JSC.ErrorTypeWithExtension, message: JSC.Identifier, in context: inout GeneratorContext)
    { fatalError("D3") }
    mutating func emitThrowReferenceError(_ message: StaticString, in context: inout GeneratorContext) { fatalError("D3") }
    mutating func emitThrowTypeError(_ message: StaticString, in context: inout GeneratorContext) { fatalError("D3") }
    mutating func emitThrowTypeError(message: JSC.Identifier, in context: inout GeneratorContext) { fatalError("D3") }
    mutating func emitThrowRangeError(message: JSC.Identifier, in context: inout GeneratorContext) { fatalError("D3") }
    mutating func emitThrowOutOfMemoryError(in context: inout GeneratorContext) { fatalError("D3") }
    mutating func emitJumpViaFinallyIfNeeded(targetLabelScopeDepth: Int32, _ jumpTarget: Label, in context: inout GeneratorContext) -> Bool
    { fatalError("D3") }
    mutating func emitReturnViaFinallyIfNeeded(_ returnRegister: RegisterID, in context: inout GeneratorContext) -> Bool {
        fatalError("D3")
    }
    mutating func emitFinallyCompletion(
        _ finallyContext: FinallyContextID,
        normalCompletionLabel: Label,
        in context: inout GeneratorContext
    ) { fatalError("D3") }
    mutating func pushFinallyControlFlowScope(_ finallyContext: FinallyContextID) { fatalError("D3") }
    mutating func popFinallyControlFlowScope() { fatalError("D3") }
    mutating func pushOptionalChainTarget() { fatalError("D3") }
    mutating func pushOptionalChainTarget(_ target: Label) { fatalError("D3") }
    mutating func popOptionalChainTarget(in context: inout GeneratorContext) { fatalError("D3") }
    mutating func popOptionalChainTarget(_ dst: RegisterID, isDelete: Bool, in context: inout GeneratorContext) { fatalError("D3") }
    mutating func discardOptionalChainTarget() { fatalError("D3") }
    mutating func emitOptionalCheck(_ src: RegisterID, in context: inout GeneratorContext) { fatalError("D3") }
    mutating func pushForInScope(
        local: RegisterID,
        propertyName: RegisterID,
        propertyOffset: RegisterID,
        enumerator: RegisterID,
        mode: RegisterID,
        base: Variable?,
        in context: inout GeneratorContext
    ) { fatalError("D3") }
    mutating func popForInScope(local: RegisterID, in context: inout GeneratorContext) { fatalError("D3") }
    mutating func beginSwitch(_ scrutinee: RegisterID, _ switchType: JSC.SwitchInfo.SwitchType, in context: inout GeneratorContext) {
        fatalError("D3")
    }
    mutating func endSwitch(
        _ labels: [Label],
        _ nodes: [ExprID],
        defaultLabel: Label,
        min: Int32,
        range: Int32,
        in context: inout GeneratorContext
    ) { fatalError("D3") }
    mutating func emitYieldPoint(
        _ argument: RegisterID,
        _ reason: JSC.JSGenAsyncGeneratorSuspendReason,
        in context: inout GeneratorContext
    ) { fatalError("D3") }
    mutating func emitGeneratorStateLabel(in context: inout GeneratorContext) { fatalError("D3") }
    mutating func emitGeneratorStateChange(_ state: Int32, in context: inout GeneratorContext) { fatalError("D3") }
    mutating func emitYield(_ argument: RegisterID, in context: inout GeneratorContext) -> RegisterID { fatalError("D3") }
    mutating func emitAwait(
        _ dst: RegisterID,
        _ src: RegisterID,
        _ position: JSC.JSTextPosition,
        in context: inout GeneratorContext
    ) -> RegisterID { fatalError("D3") }
    mutating func emitDelegateYield(
        _ argument: RegisterID,
        _ node: ThrowableExpressionData,
        in context: inout GeneratorContext
    ) -> RegisterID { fatalError("D3") }
    // The template setTargetForJumpInstruction<JumpOp> is GeneratorInstructionSink's jump patching.
    private mutating func asyncFuncParametersTryCatchWrap(in context: inout GeneratorContext, _ emitBytecode: Body) { fatalError("D3") }
}

// MARK: Generation and finalization (BytecodeGeneratorEntry.swift)

extension BytecodeGenerator {
    // Generates the root's bytecode and finalizes the code block: the error, valid if generation failed, and the
    // instruction count.
    mutating func generate(in context: inout GeneratorContext) -> (error: JSC.ParserError, instructionCount: UInt32) { fatalError("E1") }
}
