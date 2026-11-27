// @cxx-header Source/JavaScriptCore/bytecompiler/BytecodeGenerator.cpp

internal import JSCSwiftBoundary

// VariableEnvironmentEntry's traits, as the context's environment snapshot reads them (VariableEnvironment.h).
struct VariableEnvironmentEntryBits: OptionSet {
    let rawValue: UInt16

    static let isCaptured = Self(rawValue: 1 << 0)
    static let isConst = Self(rawValue: 1 << 1)
    static let isVar = Self(rawValue: 1 << 2)
    static let isLet = Self(rawValue: 1 << 3)
    static let isExported = Self(rawValue: 1 << 4)
    static let isImported = Self(rawValue: 1 << 5)
    static let isImportedNamespace = Self(rawValue: 1 << 6)
    static let isFunction = Self(rawValue: 1 << 7)
    static let isParameter = Self(rawValue: 1 << 8)
    static let isSloppyModeHoistedFunction = Self(rawValue: 1 << 9)

    var isImportedButNotNamespace: Bool { contains(.isImported) && !contains(.isImportedNamespace) }
}

// MARK: Scopes, variables and TDZ (BytecodeGenerator.cpp)

extension BytecodeGenerator {
    // An identifier of the parse, as the code block's: the parsed root keeps the parse's identifier table.
    func identifier(_ name: JSC.JSParseIdentifier, in context: inout GeneratorContext) -> JSC.Identifier {
        context.parseIdentifier(name)
    }

    func key(of identifier: JSC.Identifier) -> IdentifierKey {
        IdentifierKey(rawValue: GeneratorContext.identifierKey(identifier))
    }

    // The well-known names the scope code compares against (propertyNames() and its builtinNames()).
    func name(_ name: JSC.JSGenName, in context: inout GeneratorContext) -> JSC.Identifier {
        context.wellKnownName(name)
    }

    mutating func isArgumentNumber(_ identifier: JSC.Identifier, _ argumentNumber: Int32, in context: inout GeneratorContext) -> Bool {
        guard let registerID = variable(identifier, in: &context).local else { return false }
        return registerID.virtualRegister.offset() == JSC.CallFrame.argumentOffset(argumentNumber)
    }

    mutating func variable(
        _ property: JSC.Identifier,
        _ thisResolutionType: ThisResolutionType = .local,
        in context: inout GeneratorContext
    ) -> Variable {
        let propertyKey = key(of: property)
        if propertyKey == key(of: name(.ThisPrivateName, in: &context)) && thisResolutionType == .local {
            return Variable(
                property, offset: JSC.VarOffset(thisRegister.virtualRegister), local: thisRegister,
                attributes: JSC.PropertyAttribute.ReadOnly.rawValue, kind: .specialVariable, symbolTableConstantIndex: 0,
                isLexicallyScoped: false)
        }

        // @cxx-find We can optimize lookups if the lexical variable
        for stackEntry in lexicalScopeStack.reversed() {
            if stackEntry.isWithScope {
                return Variable(property)
            }
            let symbolTable = stackEntry.symbolTable
            let symbolTableEntry = context.symbolTableGet(symbolTable, property)
            if symbolTableEntry.isNull() {
                continue
            }
            var resultIsCallee = false
            let scopeType = context.symbolTableScopeType(symbolTable)
            if scopeType == .FunctionNameScope {
                if usesSloppyEval {
                    // @cxx-find We don't know if an eval has introduced
                    return Variable(property)
                }
                resultIsCallee = true
            }
            var result = variableForLocalEntry(
                property, symbolTableEntry, symbolTableConstantIndex: stackEntry.symbolTableConstantIndex,
                isLexicallyScoped: scopeType == .LexicalScope)
            if resultIsCallee {
                result.setIsReadOnly()
            }
            return result
        }

        return Variable(property)
    }

    // Creates the variable, or asserts that the already-created variable is sufficiently compatible.
    mutating func createVariable(
        _ property: JSC.Identifier,
        _ varKind: JSC.VarKind,
        _ symbolTable: JSC.JSGenSymbolTable,
        _ existingVariableMode: ExistingVariableMode = .verifyExisting,
        in context: inout GeneratorContext
    ) {
        assert(key(of: property) != key(of: name(.ThisPrivateName, in: &context)))
        let entry = context.symbolTableGet(symbolTable, property)

        if !entry.isNull() {
            if existingVariableMode == .ignoreExisting {
                return
            }

            // @cxx-find Do some checks to ensure that the variable we're being asked
            let offset = entry.varOffset()

            // We can't change our minds about whether it's captured.
            precondition(offset.kind() == varKind, "Trying to add a variable as another kind than it was already added as")
            return
        }

        let varOffset: JSC.VarOffset
        if varKind == .Scope {
            varOffset = JSC.VarOffset(context.takeNextScopeOffset(symbolTable))
        } else {
            assert(varKind == .Stack)
            varOffset = JSC.VarOffset(JSC.virtualRegisterForLocal(Int32(registers.localCount)))
        }
        context.symbolTableAdd(symbolTable, property, JSC.SymbolTableEntry(varOffset, 0))

        if varKind == .Stack {
            let local = addVar(in: &context)
            precondition(local.virtualRegister.offset() == varOffset.stackOffset().offset())
        }
    }

    mutating func emitTDZCheck(_ target: RegisterID, in context: inout GeneratorContext) {
        OpCheckTdz.emit(into: &sink, context: &context, targetVirtualRegister: target.virtualRegister)
    }

    mutating func needsTDZCheck(_ variable: Variable, in context: inout GeneratorContext) -> Bool {
        let identifierKey = key(of: variable.ident)
        for entry in tdzStack.reversed() {
            guard let found = entry.map[identifierKey] else { continue }
            return found.level != .notNeeded
        }

        return context.tdzLinkChainContains(cachedParentTDZ, variable.ident)
    }

    mutating func emitTDZCheckIfNecessary(
        _ variable: Variable,
        _ target: RegisterID?,
        _ scope: RegisterID?,
        in context: inout GeneratorContext
    ) {
        if needsTDZCheck(variable, in: &context) {
            if let target {
                emitTDZCheck(target, in: &context)
            } else {
                precondition(!variable.isLocal && scope != nil)
                let result = emitGetFromScope(newTemporary(in: &context), scope: scope, variable, .DoNotThrowIfNotFound, in: &context)
                registers.ref(result)
                defer { registers.deref(result) }
                emitTDZCheck(result, in: &context)
            }
        }
    }

    mutating func liftTDZCheckIfPossible(_ variable: Variable) {
        let identifierKey = key(of: variable.ident)
        for index in tdzStack.indices.reversed() {
            guard let found = tdzStack[index].map[identifierKey] else { continue }
            if found.level == .optimize {
                tdzStack[index].map[identifierKey]?.level = .notNeeded
            }
            break
        }
    }

    mutating func hoistSloppyModeFunctionIfNecessary(_ metadata: FunctionMetadataHandle, in context: inout GeneratorContext) {
        guard context.functionMetadataTraits(metadata.index).isSloppyModeHoistedFunction else { return }
        let functionName = context.functionMetadataName(metadata.index)
        let functionNameKey = key(of: functionName)
        if let names = generatorOrAsyncWrapperFunctionParameterNames, names.contains(where: { key(of: $0) == functionNameKey }) {
            return
        }
        let currentFunctionVariable = variable(functionName, in: &context)
        let currentValue: RegisterID
        if let local = currentFunctionVariable.local {
            currentValue = local
        } else {
            let scope = emitResolveScope(nil, currentFunctionVariable, in: &context)
            if let scope { registers.ref(scope) }
            defer { if let scope { registers.deref(scope) } }
            currentValue = emitGetFromScope(
                newTemporary(in: &context), scope: scope, currentFunctionVariable, .DoNotThrowIfNotFound, in: &context)
        }
        registers.ref(currentValue)
        defer { registers.deref(currentValue) }

        switch codeType {
        case JSC.FunctionCode:
            guard let varScopeIndex = varScopeLexicalScopeStackIndex else { preconditionFailure("no var scope") }
            assert(varScopeIndex < lexicalScopeStack.count)
            var varScope = lexicalScopeStack[varScopeIndex]
            assert(context.symbolTableScopeType(varScope.symbolTable) == .VarScope)
            var entry = context.symbolTableGet(varScope.symbolTable, functionName)
            if functionNameKey == key(of: name(.Arguments, in: &context)) && entry.isNull() {
                // @cxx-find "arguments" might be put in the parameter scope
                precondition(varScopeIndex > 0)
                varScope = lexicalScopeStack[varScopeIndex - 1]
                entry = context.symbolTableGet(varScope.symbolTable, functionName)
            }
            precondition(!entry.isNull())
            let isLexicallyScoped = false
            emitPutToScope(
                varScope.scope,
                variableForLocalEntry(
                    functionName, entry, symbolTableConstantIndex: varScope.symbolTableConstantIndex, isLexicallyScoped: isLexicallyScoped),
                value: currentValue, .DoNotThrowIfNotFound, .NotInitialization, in: &context)
        case JSC.GlobalCode, JSC.EvalCode:
            let scopeId = emitResolveScopeForHoistingFuncDeclInEval(newTemporary(in: &context), functionName, in: &context)
            registers.ref(scopeId)
            defer { registers.deref(scopeId) }
            let isNotVarScopeLabel = newLabel()
            defer { sink.labels.deref(isNotVarScopeLabel) }
            emitJumpIfTrue(emitIsUndefined(newTemporary(in: &context), scopeId, in: &context), isNotVarScopeLabel, in: &context)
            // Put to outer scope
            emitPutToScopeDynamic(scopeId, functionName, value: currentValue, .DoNotThrowIfNotFound, .NotInitialization, in: &context)
            emitLabel(isNotVarScopeLabel, in: &context)
        default:
            preconditionFailure("module code hoists no sloppy-mode function")
        }
    }

    mutating func pushClassHeadLexicalScope(_ environment: VariableEnvironmentHandle, in context: inout GeneratorContext) {
        _ = pushLexicalScopeInternal(environment, .optimize, .isNested, .underTDZ, .letConstScope, .block, in: &context)
    }

    mutating func popClassHeadLexicalScope(_ environment: VariableEnvironmentHandle, in context: inout GeneratorContext) {
        popLexicalScopeInternal(environment, in: &context)
    }

    mutating func restoreScopeRegister(in context: inout GeneratorContext) {
        restoreScopeRegister(currentLexicalScopeIndex, in: &context)
    }

    mutating func restoreScopeRegister(_ lexicalScopeIndex: Int32, in context: inout GeneratorContext) {
        if lexicalScopeIndex == Self.currentLexicalScopeIndex {
            // No change needed.
            return
        }

        if lexicalScopeIndex != Self.outermostLexicalScopeIndex {
            assert(lexicalScopeIndex < Int32(lexicalScopeStack.count))
            let endIndex = Int(lexicalScopeIndex) + 1
            for index in (0..<endIndex).reversed() {
                if let scope = lexicalScopeStack[index].scope {
                    move(scopeRegister, scope, in: &context)
                    return
                }
            }
        }
        // @cxx-find Note that if we don't find a local scope in the current function/program,
        if let topLevelScopeRegister {
            move(scopeRegister, topLevelScopeRegister, in: &context)
        } else {
            OpGetScope.emit(into: &sink, context: &context, dst: requiredScopeRegister.virtualRegister)
        }
    }

    func labelScopeDepthToLexicalScopeIndex(_ targetLabelScopeDepth: Int32) -> Int32 {
        assert(Int32(labelScopeDepth) - targetLabelScopeDepth >= 0)
        let scopeDelta = Int(Int32(labelScopeDepth) - targetLabelScopeDepth)
        assert(scopeDelta <= controlFlowScopeStack.count)
        if scopeDelta == 0 {
            return Self.currentLexicalScopeIndex
        }

        return controlFlowScopeStack[Int(targetLabelScopeDepth)].lexicalScopeIndex
    }

    mutating func emitPushCatchScope(_ environment: VariableEnvironmentHandle, _ scopeType: ScopeType, in context: inout GeneratorContext) {
        _ = pushLexicalScopeInternal(environment, .optimize, .isNotNested, .underTDZ, scopeType, .block, in: &context)
    }

    mutating func emitPopCatchScope(_ environment: VariableEnvironmentHandle, in context: inout GeneratorContext) {
        popLexicalScopeInternal(environment, in: &context)
    }

    mutating func emitPushWithScope(_ objectScope: RegisterID, in context: inout GeneratorContext) -> RegisterID {
        pushLocalControlFlowScope()
        let newScope = newBlockScopeVariable(in: &context)
        registers.ref(newScope)

        OpPushWithScope.emit(
            into: &sink, context: &context, dst: newScope.virtualRegister, currentScope: requiredScopeRegister.virtualRegister,
            newScope: objectScope.virtualRegister)
        move(scopeRegister, newScope, in: &context)

        lexicalScopeStack.append(
            LexicalScopeStackEntry(symbolTable: JSC.JSGenSymbolTable(), scope: newScope, isWithScope: true, symbolTableConstantIndex: 0))
        return newScope
    }

    mutating func emitPopWithScope(in context: inout GeneratorContext) {
        _ = emitGetParentScope(requiredScopeRegister, requiredScopeRegister, in: &context)
        popLocalControlFlowScope()
        let stackEntry = lexicalScopeStack.removeLast()
        guard let scope = stackEntry.scope else { preconditionFailure("a with scope has a register") }
        registers.deref(scope)
        precondition(stackEntry.isWithScope)
    }

    func isSuperUsedInInnerArrowFunction() -> Bool {
        scopeNode.doAnyInnerArrowFunctionsUseSuperCall || scopeNode.doAnyInnerArrowFunctionsUseSuperProperty
            || scopeNode.doAnyInnerArrowFunctionsUseEval || usesEval
    }

    func isSuperCallUsedInInnerArrowFunction() -> Bool {
        scopeNode.doAnyInnerArrowFunctionsUseSuperCall || scopeNode.doAnyInnerArrowFunctionsUseEval || usesEval
    }

    func isThisUsedInInnerArrowFunction() -> Bool {
        scopeNode.doAnyInnerArrowFunctionsUseThis || scopeNode.doAnyInnerArrowFunctionsUseSuperProperty
            || scopeNode.doAnyInnerArrowFunctionsUseSuperCall || scopeNode.doAnyInnerArrowFunctionsUseEval || usesEval
    }

    // The C++ returns the constant symbol table register through an out parameter; it is the result here.
    @discardableResult
    mutating func pushLexicalScope(
        _ node: VariableEnvironmentNode,
        _ scopeType: ScopeType,
        _ tdzCheckOptimization: TDZCheckOptimization,
        _ nestedScopeType: NestedScopeType = .isNotNested,
        shouldInitializeBlockScopedFunctions: Bool = true,
        in context: inout GeneratorContext
    ) -> RegisterID? {
        let environment = node.lexicalVariables
        let constantSymbolTable = pushLexicalScopeInternal(
            environment, tdzCheckOptimization, nestedScopeType, .underTDZ, scopeType, .block, in: &context)

        if shouldInitializeBlockScopedFunctions {
            initializeBlockScopedFunctions(environment, node.functionStack, constantSymbolTable, in: &context)
        }

        return constantSymbolTable
    }

    mutating func popLexicalScope(_ node: VariableEnvironmentNode, in context: inout GeneratorContext) {
        popLexicalScopeInternal(node.lexicalVariables, in: &context)
    }

    mutating func prepareLexicalScopeForNextForLoopIteration(
        _ node: VariableEnvironmentNode,
        _ loopSymbolTable: RegisterID?,
        in context: inout GeneratorContext
    ) {
        let environment = node.lexicalVariables
        if context.environmentSize(environment.index) == 0 {
            return
        }
        if shouldEmitDebugHooks {
            context.environmentMarkAllVariablesAsCaptured(environment.index)
        }
        if !context.environmentHasCapturedVariables(environment.index) {
            return
        }

        guard let loopSymbolTable else { preconditionFailure("a captured loop scope has a symbol table") }

        // @cxx-find This function needs to do setup for a for loop's activation if any of

        let stackEntry = lexicalScopeStack[lexicalScopeStack.count - 1]
        let symbolTable = stackEntry.symbolTable
        guard let loopScope = stackEntry.scope else { preconditionFailure("a captured loop scope has a register") }
        let loopSymbolTableIndex = loopSymbolTable.virtualRegister.offset()

        // The symbol table's entries in its own (WTF hash) order, as the C++ iterates it.
        var names: [JSC.Identifier] = []
        let count = context.symbolTableSnapshot(symbolTable)
        for index in 0..<count {
            names.append(context.snapshotName(index))
        }
        var activationValuesToCopyOver: [(transitionValue: RegisterID, identifier: JSC.Identifier)] = []
        for identifier in names {
            let entry = context.symbolTableGet(symbolTable, identifier)
            if !entry.varOffset().isScope() {
                continue
            }
            let transitionValue = newBlockScopeVariable(in: &context)
            registers.ref(transitionValue)
            _ = emitGetFromScope(
                transitionValue, scope: loopScope,
                variableForLocalEntry(identifier, entry, symbolTableConstantIndex: loopSymbolTableIndex, isLexicallyScoped: true),
                .DoNotThrowIfNotFound, in: &context)
            activationValuesToCopyOver.append((transitionValue, identifier))
        }

        // @cxx-find We need this dynamic behavior of the executing code to ensure
        _ = emitGetParentScope(requiredScopeRegister, loopScope, in: &context)
        OpCreateLexicalEnvironment.emit(
            into: &sink, context: &context, dst: loopScope.virtualRegister, scope: requiredScopeRegister.virtualRegister,
            symbolTable: loopSymbolTable.virtualRegister, initialValue: addConstantEmptyValue(in: &context).virtualRegister)
        move(scopeRegister, loopScope, in: &context)

        for (transitionValue, identifier) in activationValuesToCopyOver {
            let entry = context.symbolTableGet(symbolTable, identifier)
            precondition(!entry.isNull())
            emitPutToScope(
                loopScope,
                variableForLocalEntry(identifier, entry, symbolTableConstantIndex: loopSymbolTableIndex, isLexicallyScoped: true),
                value: transitionValue, .DoNotThrowIfNotFound, .NotInitialization, in: &context)
            registers.deref(transitionValue)
        }
    }

    mutating func pushLocalControlFlowScope() {
        controlFlowScopeStack.append(.label(lexicalScopeIndex: currentLexicalScopeIndex))
        localScopeDepthValue += 1
        localScopeCount += 1
    }

    mutating func popLocalControlFlowScope() {
        assert(!controlFlowScopeStack.isEmpty)
        assert(!controlFlowScopeStack[controlFlowScopeStack.count - 1].isFinallyScope)
        controlFlowScopeStack.removeLast()
        localScopeDepthValue -= 1
    }

    mutating func preserveTDZStack(_ preserved: inout PreservedTDZStack) {
        preserved.preservedTDZStack = tdzStack
    }

    mutating func restoreTDZStack(_ preserved: PreservedTDZStack) {
        tdzStack = preserved.preservedTDZStack
    }

    // This should be called only with PrivateNames available.
    func getPrivateTraits(_ name: JSC.Identifier, in context: inout GeneratorContext) -> JSC.PrivateNameEntry {
        for names in privateNamesStack.reversed() {
            if let entry = context.privateNamesFind(names, name) {
                return entry
            }
        }
        preconditionFailure("a private name outside its class")
    }

    mutating func pushPrivateAccessNames(_ environment: JSC.JSGenPrivateNames, in context: inout GeneratorContext) {
        if environment.index == 0 || context.privateNamesSnapshot(environment) == 0 {
            return
        }

        privateNamesStack.append(environment)
        invalidateLoadedPrivateNames()
    }

    mutating func popPrivateAccessNames() {
        assert(!privateNamesStack.isEmpty)
        privateNamesStack.removeLast()
        invalidateLoadedPrivateNames()
    }

    mutating func emitLoadPrivateName(_ variable: Variable, in context: inout GeneratorContext) -> RegisterID {
        let identifierKey = key(of: variable.ident)
        if let index = loadedPrivateNames.firstIndex(of: identifierKey) {
            return privateNameRegisters[index]
        }

        guard let scope = emitResolveScope(nil, variable, in: &context) else {
            // Private names are always captured.
            preconditionFailure("a private name resolves to a scope")
        }
        registers.ref(scope)
        defer { registers.deref(scope) }
        if loadedPrivateNames.count == privateNameRegisters.count {
            return emitGetFromScope(newTemporary(in: &context), scope: scope, variable, .DoNotThrowIfNotFound, in: &context)
        }

        loadedPrivateNames.append(identifierKey)
        return emitGetFromScope(
            privateNameRegisters[loadedPrivateNames.count - 1], scope: scope, variable, .DoNotThrowIfNotFound, in: &context)
    }

    // The C++ returns the constant symbol table register through an out parameter; it is the result here.
    @discardableResult
    mutating func pushLexicalScopeInternal(
        _ environment: VariableEnvironmentHandle,
        _ tdzCheckOptimization: TDZCheckOptimization,
        _ nestedScopeType: NestedScopeType,
        _ tdzRequirement: TDZRequirement,
        _ scopeType: ScopeType,
        _ scopeRegisterType: ScopeRegisterType,
        in context: inout GeneratorContext
    ) -> RegisterID? {
        if context.environmentSize(environment.index) == 0 {
            return nil
        }

        if shouldEmitDebugHooks {
            context.environmentMarkAllVariablesAsCaptured(environment.index)
        }

        let symbolTableScopeType: JSC.SymbolTable.ScopeType
        switch scopeType {
        case .catchScope:
            symbolTableScopeType = .CatchScope
        case .catchScopeWithSimpleParameter:
            symbolTableScopeType = .CatchScopeWithSimpleParameter
        case .letConstScope, .classScope:
            symbolTableScopeType = .LexicalScope
        case .functionNameScope:
            symbolTableScopeType = .FunctionNameScope
        }
        let symbolTable = context.createSymbolTable(symbolTableScopeType)

        if nestedScopeType == .isNested {
            context.markIsNestedLexicalScope(symbolTable)
        }

        let hasCapturedVariables = instantiateLexicalVariables(
            environment, scopeType, symbolTable, scopeRegisterType, in: &context,
            lookUpVarKind: { _, bits in bits.contains(.isCaptured) ? .Scope : .Stack })

        var newScope: RegisterID?
        var constantSymbolTable: RegisterID?
        var symbolTableConstantIndex: Int32 = 0
        if shouldEmitTypeProfilerHooks {
            let constant = addSymbolTableConstantValue(symbolTable, in: &context)
            constantSymbolTable = constant
            symbolTableConstantIndex = constant.virtualRegister.offset()
        }
        var constantSymbolTableResult: RegisterID?
        if hasCapturedVariables {
            let scope: RegisterID
            if scopeRegisterType == .block {
                scope = newBlockScopeVariable(in: &context)
                registers.ref(scope)
            } else {
                scope = addVar(in: &context)
            }
            newScope = scope
            if constantSymbolTable == nil {
                assert(!shouldEmitTypeProfilerHooks)
                let constant = addSymbolTableConstantValue(context.cloneScopePart(symbolTable), in: &context)
                constantSymbolTable = constant
                symbolTableConstantIndex = constant.virtualRegister.offset()
            }
            constantSymbolTableResult = constantSymbolTable

            let initialValue =
                tdzRequirement == .underTDZ
                ? addConstantEmptyValue(in: &context) : addConstantValue(GeneratorContext.encodedUndefined(), in: &context)
            OpCreateLexicalEnvironment.emit(
                into: &sink, context: &context, dst: scope.virtualRegister, scope: requiredScopeRegister.virtualRegister,
                symbolTable: JSC.VirtualRegister(symbolTableConstantIndex), initialValue: initialValue.virtualRegister)

            move(scopeRegister, scope, in: &context)

            pushLocalControlFlowScope()
        }

        let isWithScope = false
        lexicalScopeStack.append(
            LexicalScopeStackEntry(
                symbolTable: symbolTable, scope: newScope, isWithScope: isWithScope, symbolTableConstantIndex: symbolTableConstantIndex))
        pushTDZVariables(environment, tdzCheckOptimization, tdzRequirement, in: &context)

        if tdzRequirement == .underTDZ {
            emitPrefillStackTDZVariables(environment, symbolTable, in: &context)
        }
        return constantSymbolTableResult
    }

    private mutating func initializeBlockScopedFunctions(
        _ environment: VariableEnvironmentHandle,
        _ functionStack: [FunctionMetadataHandle],
        _ constantSymbolTable: RegisterID?,
        in context: inout GeneratorContext
    ) {
        // @cxx-find We must transform block scoped function declarations in strict mode like so:

        if context.environmentSize(environment.index) == 0 {
            precondition(functionStack.isEmpty)
            return
        }

        if functionStack.isEmpty {
            return
        }

        let stackEntry = lexicalScopeStack[lexicalScopeStack.count - 1]
        let symbolTable = stackEntry.symbolTable
        let scope = stackEntry.scope
        let temp = newTemporary(in: &context)
        registers.ref(temp)
        defer { registers.deref(temp) }
        let symbolTableIndex = constantSymbolTable?.virtualRegister.offset() ?? 0
        for function in functionStack {
            let name = context.functionMetadataName(function.index)
            guard let bits = context.environmentFind(environment.index, name) else { preconditionFailure("a block function is declared") }
            precondition(VariableEnvironmentEntryBits(rawValue: bits).contains(.isFunction))
            // We purposefully don't hold the symbol table lock around this loop because emitNewFunctionExpressionCommon may GC.
            let entry = context.symbolTableGet(symbolTable, name)
            precondition(!entry.isNull())
            _ = emitNewFunction(temp, function, in: &context)
            let isLexicallyScoped = true
            emitPutToScope(
                scope,
                variableForLocalEntry(name, entry, symbolTableConstantIndex: symbolTableIndex, isLexicallyScoped: isLexicallyScoped),
                value: temp, .DoNotThrowIfNotFound, .Initialization, in: &context)
        }
    }

    private mutating func popLexicalScopeInternal(_ environment: VariableEnvironmentHandle, in context: inout GeneratorContext) {
        // @cxx-find NOTE: This function only makes sense for scopes that aren't ScopeRegisterType::Var
        if context.environmentSize(environment.index) == 0 {
            return
        }

        if shouldEmitDebugHooks {
            context.environmentMarkAllVariablesAsCaptured(environment.index)
        }

        let stackEntry = lexicalScopeStack.removeLast()
        let symbolTable = stackEntry.symbolTable
        var hasCapturedVariables = false
        for (identifier, bits) in environmentEntries(environment, in: &context) {
            if bits.contains(.isCaptured) {
                hasCapturedVariables = true
                continue
            }
            let symbolTableEntry = context.symbolTableGet(symbolTable, identifier)
            assert(!symbolTableEntry.isNull())
            let offset = symbolTableEntry.varOffset()
            assert(offset.isStack())
            registers.deref(register(for: offset.stackOffset()))
        }

        if hasCapturedVariables {
            guard let scope = stackEntry.scope else { preconditionFailure("a captured scope has a register") }
            _ = emitGetParentScope(requiredScopeRegister, scope, in: &context)
            popLocalControlFlowScope()
            registers.deref(scope)
        }

        tdzStack.removeLast()
    }

    // The environment's entries in its own (WTF hash) order, as the C++ iterates it (PREREG R10-6).
    private func environmentEntries(
        _ environment: VariableEnvironmentHandle,
        in context: inout GeneratorContext
    ) -> [(identifier: JSC.Identifier, bits: VariableEnvironmentEntryBits)] {
        let count = context.environmentSnapshot(environment.index)
        var entries: [(identifier: JSC.Identifier, bits: VariableEnvironmentEntryBits)] = []
        entries.reserveCapacity(Int(count))
        for index in 0..<count {
            entries.append((context.snapshotName(index), VariableEnvironmentEntryBits(rawValue: context.snapshotBits(index))))
        }
        return entries
    }

    private mutating func instantiateLexicalVariables(
        _ environment: VariableEnvironmentHandle,
        _ scopeType: ScopeType,
        _ symbolTable: JSC.JSGenSymbolTable,
        _ scopeRegisterType: ScopeRegisterType,
        in context: inout GeneratorContext,
        lookUpVarKind: (JSC.Identifier, VariableEnvironmentEntryBits) -> JSC.VarKind
    ) -> Bool {
        var hasCapturedVariables = false
        let hasPrivateNames = context.environmentPrivateNamesSize(environment.index) != 0
        let privateClassBrandKey = key(of: name(.PrivateClassBrandPrivateName, in: &context))
        let privateBrandKey = key(of: name(.PrivateBrandPrivateName, in: &context))
        // @cxx-find We need to ensure that @privateClassBrand and @privateBrand offsets are 0 and 1 respectively.
        if scopeType == .classScope {
            if hasPrivateNames {
                hasCapturedVariables = true
                let privateClassBrandOffset = JSC.VarOffset(context.takeNextScopeOffset(symbolTable))
                context.symbolTableAdd(
                    symbolTable, name(.PrivateClassBrandPrivateName, in: &context),
                    JSC.SymbolTableEntry(privateClassBrandOffset, JSC.PropertyAttribute.ReadOnly.rawValue))

                let privateBrandOffset = JSC.VarOffset(context.takeNextScopeOffset(symbolTable))
                context.symbolTableAdd(
                    symbolTable, name(.PrivateBrandPrivateName, in: &context),
                    JSC.SymbolTableEntry(privateBrandOffset, JSC.PropertyAttribute.ReadOnly.rawValue))
            }
        }

        for (identifier, bits) in environmentEntries(environment, in: &context) {
            assert(bits.contains(.isLet) || bits.contains(.isConst) || bits.contains(.isFunction))
            assert(!bits.contains(.isVar))

            let identifierKey = key(of: identifier)
            if scopeType == .classScope {
                if hasPrivateNames {
                    if identifierKey == privateClassBrandKey || identifierKey == privateBrandKey {
                        assert(bits.contains(.isConst))
                        continue
                    }
                } else {
                    assert(identifierKey != privateClassBrandKey && identifierKey != privateBrandKey)
                }
            }

            assert(context.symbolTableGet(symbolTable, identifier).isNull())

            // @cxx-find Imported bindings which are not the namespace bindings are not allocated
            if bits.isImportedButNotNamespace {
                continue
            }

            let varKind = lookUpVarKind(identifier, bits)
            let varOffset: JSC.VarOffset
            if varKind == .Scope {
                varOffset = JSC.VarOffset(context.takeNextScopeOffset(symbolTable))
                hasCapturedVariables = true
            } else {
                assert(varKind == .Stack)
                let local: RegisterID
                if scopeRegisterType == .block {
                    local = newBlockScopeVariable(in: &context)
                    registers.ref(local)
                } else {
                    local = addVar(in: &context)
                }
                varOffset = JSC.VarOffset(local.virtualRegister)
            }

            let attributes = bits.contains(.isConst) ? JSC.PropertyAttribute.ReadOnly.rawValue : JSC.PropertyAttribute.None.rawValue
            context.symbolTableAdd(symbolTable, identifier, JSC.SymbolTableEntry(varOffset, attributes))

            // FIXME: only do this if there is an eval() within a nested scope --- otherwise it isn't needed.
            // https://bugs.webkit.org/show_bug.cgi?id=206663

            guard let privateName = context.environmentPrivateNameFind(environment.index, identifier) else { continue }
            context.symbolTableAddPrivateName(symbolTable, identifier, privateName)
        }
        return hasCapturedVariables
    }

    private mutating func emitPrefillStackTDZVariables(
        _ environment: VariableEnvironmentHandle,
        _ symbolTable: JSC.JSGenSymbolTable,
        in context: inout GeneratorContext
    ) {
        // Prefill stack variables with the TDZ empty value.
        // Scope variables will be initialized to the TDZ empty value when JSLexicalEnvironment is allocated.
        for (identifier, bits) in environmentEntries(environment, in: &context) {
            // @cxx-find Imported bindings which are not the namespace bindings are not allocated
            if bits.isImportedButNotNamespace {
                continue
            }

            if bits.contains(.isFunction) {
                continue
            }

            let symbolTableEntry = context.symbolTableGet(symbolTable, identifier)
            assert(!symbolTableEntry.isNull())
            let offset = symbolTableEntry.varOffset()
            if offset.isScope() {
                continue
            }

            assert(offset.isStack())
            _ = moveEmptyValue(register(for: offset.stackOffset()), in: &context)
        }
    }

    private mutating func emitGetParentScope(_ dst: RegisterID, _ scope: RegisterID, in context: inout GeneratorContext) -> RegisterID {
        OpGetParentScope.emit(into: &sink, context: &context, dst: dst.virtualRegister, scope: scope.virtualRegister)
        return dst
    }

    private mutating func emitPushFunctionNameScope(
        _ property: JSC.Identifier,
        _ value: RegisterID,
        isCaptured: Bool,
        in context: inout GeneratorContext
    ) {
        // @cxx-find There is some nuance here:
        let nameScopeEnvironment = context.createEnvironment()
        var bits: VariableEnvironmentEntryBits = []
        if isCaptured {
            bits.insert(.isCaptured)
        }
        // The function name scope name acts like a const variable.
        bits.insert(.isConst)
        context.environmentAdd(nameScopeEnvironment, property, bits.rawValue)
        let numVars = context.numVars()
        pushLexicalScopeInternal(
            VariableEnvironmentHandle(index: nameScopeEnvironment), .optimize, .isNotNested, .notUnderTDZ, .functionNameScope, .var,
            in: &context)
        // Should have only created one new "var" for the function name scope.
        assert(context.numVars() == numVars + 1)
        let shouldTreatAsLexicalVariable = ecmaMode.isStrict()
        let last = lexicalScopeStack[lexicalScopeStack.count - 1]
        let functionVar = variableForLocalEntry(
            property, context.symbolTableGet(last.symbolTable, property), symbolTableConstantIndex: last.symbolTableConstantIndex,
            isLexicallyScoped: shouldTreatAsLexicalVariable)
        emitPutToScope(last.scope, functionVar, value: value, .ThrowIfNotFound, .NotInitialization, in: &context)
    }

    private func isNewTargetUsedInInnerArrowFunction() -> Bool {
        scopeNode.doAnyInnerArrowFunctionsUseNewTarget || scopeNode.doAnyInnerArrowFunctionsUseSuperCall
            || scopeNode.doAnyInnerArrowFunctionsUseEval || usesEval
    }

    private func isArgumentsUsedInInnerArrowFunction() -> Bool {
        scopeNode.doAnyInnerArrowFunctionsUseArguments || scopeNode.doAnyInnerArrowFunctionsUseEval
    }

    private mutating func allocateCalleeSaveSpace(in context: inout GeneratorContext) {
        for _ in 0..<GeneratorContext.llintBaselineCalleeSaveSpaceAsVirtualRegisters() {
            _ = addVar(in: &context)
        }
    }

    private func variableForLocalEntry(
        _ property: JSC.Identifier,
        _ entry: JSC.SymbolTableEntry.Fast,
        symbolTableConstantIndex: Int32,
        isLexicallyScoped: Bool
    ) -> Variable {
        let offset = entry.varOffset()

        let local: RegisterID? = offset.isStack() ? register(for: offset.stackOffset()) : nil

        return Variable(
            property, offset: offset, local: local, attributes: entry.getAttributes(), kind: .normalVariable,
            symbolTableConstantIndex: symbolTableConstantIndex, isLexicallyScoped: isLexicallyScoped)
    }

    private mutating func allocateScope(in context: inout GeneratorContext) {
        let scope = addVar(in: &context)
        scopeRegister = scope
        registers.ref(scope)
        context.setScopeRegister(scope.virtualRegister)
    }

    // This will be allocated in the temporary region of registers, but it will
    // not be marked as a temporary. This will ensure that finalDestination() does
    // not overwrite a block scope variable that it mistakes as a temporary. These
    // registers can be (and are) reclaimed when the lexical scope they belong to
    // is no longer on the symbol table stack.
    mutating func newBlockScopeVariable(in context: inout GeneratorContext) -> RegisterID {
        reclaimFreeRegisters()

        return newRegister(in: &context)
    }

    // The symbol table as a constant (addConstantValue of a cell): a new constant register each time, as a new cell is
    // never already in the constant map.
    private mutating func addSymbolTableConstantValue(_ table: JSC.JSGenSymbolTable, in context: inout GeneratorContext) -> RegisterID {
        let index = Int(nextConstantOffset)
        _ = addConstantIndex(in: &context)
        _ = context.addSymbolTableConstant(table)
        return registers.constant(index, JSC.VirtualRegister(FirstConstantRegisterIndex + Int32(index)))
    }

    private var requiredScopeRegister: RegisterID {
        guard let scopeRegister else { preconditionFailure("no scope register") }
        return scopeRegister
    }

    private mutating func getVariablesUnderTDZ(in context: inout GeneratorContext) -> JSC.JSGenTDZLink {
        var parent = cachedParentTDZ
        if tdzStack.isEmpty {
            return parent
        }

        if tdzStack[tdzStack.count - 1].link.index != 0 {
            return tdzStack[tdzStack.count - 1].link
        }

        for index in tdzStack.indices {
            if tdzStack[index].link.index == 0 {
                // A set: the order its names are added in does not reach the output.
                for entry in tdzStack[index].map.values where entry.level != .notNeeded {
                    context.identifierListAppend(entry.identifier)
                }
                tdzStack[index].link = context.takeIdentifierListAsTDZLink(parent)
            }
            parent = tdzStack[index].link
        }

        return parent
    }

    // A private name environment is a map: the order its names are added in does not reach the output (PREREG R10-6).
    private mutating func getAvailablePrivateAccessNames(in context: inout GeneratorContext) -> JSC.JSGenPrivateNames? {
        let result = context.createPrivateNames(JSC.JSGenPrivateNames())
        var excludedNames = Set<IdentifierKey>()
        var size = 0
        for names in privateNamesStack.reversed() {
            var identifiers: [JSC.Identifier] = []
            let count = context.privateNamesSnapshot(names)
            for index in 0..<count {
                identifiers.append(context.snapshotName(index))
            }
            for identifier in identifiers where excludedNames.insert(key(of: identifier)).inserted {
                guard let entry = context.privateNamesFind(names, identifier) else { preconditionFailure("a snapshot name is present") }
                context.privateNamesAdd(result, identifier, entry)
                size += 1
            }
        }
        if size == 0 {
            return nil
        }
        return result
    }

    private mutating func initializeVarLexicalEnvironment(
        _ symbolTableConstantIndex: Int32,
        _ functionSymbolTable: JSC.JSGenSymbolTable,
        hasCapturedVariables: Bool,
        in context: inout GeneratorContext
    ) {
        if hasCapturedVariables {
            guard let lexicalEnvironmentRegister else { preconditionFailure("no lexical environment register") }
            OpCreateLexicalEnvironment.emit(
                into: &sink, context: &context, dst: lexicalEnvironmentRegister.virtualRegister,
                scope: requiredScopeRegister.virtualRegister, symbolTable: JSC.VirtualRegister(symbolTableConstantIndex),
                initialValue: addConstantValue(GeneratorContext.encodedUndefined(), in: &context).virtualRegister)

            move(scopeRegister, lexicalEnvironmentRegister, in: &context)

            pushLocalControlFlowScope()
        }
        let isWithScope = false
        lexicalScopeStack.append(
            LexicalScopeStackEntry(
                symbolTable: functionSymbolTable, scope: lexicalEnvironmentRegister, isWithScope: isWithScope,
                symbolTableConstantIndex: symbolTableConstantIndex))
        varScopeLexicalScopeStackIndex = lexicalScopeStack.count - 1
    }

    private mutating func initializeArrowFunctionContextScopeIfNeeded(
        _ functionSymbolTable: JSC.JSGenSymbolTable? = nil,
        canReuseLexicalEnvironment: Bool = false,
        in context: inout GeneratorContext
    ) {
        assert(arrowFunctionContextLexicalEnvironmentRegister == nil)

        if canReuseLexicalEnvironment, let lexicalEnvironmentRegister {
            precondition(!codeBlock.isArrowFunction)
            guard let functionSymbolTable else { preconditionFailure("a reused environment has a symbol table") }

            arrowFunctionContextLexicalEnvironmentRegister = lexicalEnvironmentRegister

            if isThisUsedInInnerArrowFunction() {
                let offset = context.takeNextScopeOffset(functionSymbolTable)
                context.symbolTableAdd(
                    functionSymbolTable, name(.ThisPrivateName, in: &context), JSC.SymbolTableEntry(JSC.VarOffset(offset), 0))
            }

            if codeType == JSC.FunctionCode && isNewTargetUsedInInnerArrowFunction() {
                let offset = context.takeNextScopeOffset(functionSymbolTable)
                context.symbolTableAdd(
                    functionSymbolTable, name(.NewTargetLocalPrivateName, in: &context), JSC.SymbolTableEntry(JSC.VarOffset(offset), 0))
            }

            if needsDerivedConstructorInArrowFunctionLexicalEnvironment() {
                let offset = context.takeNextScopeOffset(functionSymbolTable)
                context.symbolTableAdd(
                    functionSymbolTable, name(.DerivedConstructorPrivateName, in: &context),
                    JSC.SymbolTableEntry(JSC.VarOffset(offset), 0))
            }

            return
        }

        let environment = context.createEnvironment()
        let capturedLet: VariableEnvironmentEntryBits = [.isCaptured, .isLet]

        if isThisUsedInInnerArrowFunction() {
            context.environmentAdd(environment, name(.ThisPrivateName, in: &context), capturedLet.rawValue)
        }

        if codeType == JSC.FunctionCode && isNewTargetUsedInInnerArrowFunction() {
            context.environmentAdd(environment, name(.NewTargetLocalPrivateName, in: &context), capturedLet.rawValue)
        }

        if needsDerivedConstructorInArrowFunctionLexicalEnvironment() {
            context.environmentAdd(environment, name(.DerivedConstructorPrivateName, in: &context), capturedLet.rawValue)
        }

        if context.environmentSize(environment) > 0 {
            let size = lexicalScopeStack.count
            pushLexicalScopeInternal(
                VariableEnvironmentHandle(index: environment), .optimize, .isNotNested, .underTDZ, .letConstScope, .block, in: &context)

            assert(lexicalScopeStack.count == size + 1)

            arrowFunctionContextLexicalEnvironmentRegister = lexicalScopeStack[lexicalScopeStack.count - 1].scope
        }
    }

    private func needsDerivedConstructorInArrowFunctionLexicalEnvironment() -> Bool {
        assert(codeBlock.isClassContext || !(isConstructor && constructorKind == .Extends))
        return codeBlock.isClassContext && isSuperUsedInInnerArrowFunction()
    }

    private mutating func pushTDZVariables(
        _ environment: VariableEnvironmentHandle,
        _ tdzCheckOptimization: TDZCheckOptimization,
        _ tdzRequirement: TDZRequirement,
        in context: inout GeneratorContext
    ) {
        if context.environmentSize(environment.index) == 0 {
            return
        }

        let level: TDZNecessityLevel
        if tdzRequirement == .underTDZ {
            level = tdzCheckOptimization == .optimize ? .optimize : .doNotOptimize
        } else {
            level = .notNeeded
        }

        var map = TDZMap()
        for (identifier, bits) in environmentEntries(environment, in: &context) {
            map[key(of: identifier)] = TDZMapEntry(identifier: identifier, level: bits.contains(.isFunction) ? .notNeeded : level)
        }

        tdzStack.append(TDZStackEntry(map: map, link: JSC.JSGenTDZLink()))
    }
}
