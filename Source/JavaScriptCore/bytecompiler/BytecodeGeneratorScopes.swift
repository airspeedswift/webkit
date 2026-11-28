// Copyright (C) 2008-2023, 2026 Apple Inc. All rights reserved.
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
    static let isSloppyModeHoistedFunction = Self(rawValue: 1 << 9)

    var isImportedButNotNamespace: Bool { contains(.isImported) && !contains(.isImportedNamespace) }
}

extension JSC.BytecodeGeneratorContext {
    // The traits of entry `index` of the last environment snapshot (environmentSnapshot).
    fileprivate mutating func snapshotEnvironmentEntryBits(_ index: UInt32) -> VariableEnvironmentEntryBits {
        VariableEnvironmentEntryBits(rawValue: snapshotBits(index))
    }
}

// MARK: Identifier keys

// The names whose keys the generator compares against on hot paths (a dot access tests for `length`, every variable
// lookup for `thisPrivateName`).
enum WellKnownKey: Int {
    case arguments, length, name, underscoreProto, object, objectPrivateName, array, arrayPrivateName, assertPrivateName
    case thisPrivateName, privateClassBrandPrivateName, privateBrandPrivateName

    func identifier(in context: inout GeneratorContext) -> JSC.Identifier {
        switch self {
        case .arguments: context.commonIdentifier(.Arguments)
        case .length: context.commonIdentifier(.Length)
        case .name: context.commonIdentifier(.Name)
        case .underscoreProto: context.commonIdentifier(.UnderscoreProto)
        case .object: context.commonIdentifier(.Object)
        case .objectPrivateName: context.commonIdentifier(.ObjectPrivateName)
        case .array: context.commonIdentifier(.Array)
        case .arrayPrivateName: context.commonIdentifier(.ArrayPrivateName)
        case .assertPrivateName: context.commonIdentifier(.AssertPrivateName)
        case .thisPrivateName: context.wellKnownName(.ThisPrivateName)
        case .privateClassBrandPrivateName: context.wellKnownName(.PrivateClassBrandPrivateName)
        case .privateBrandPrivateName: context.wellKnownName(.PrivateBrandPrivateName)
        }
    }
}

// The identifier keys the generator has already asked the context for, so a later use is a read here rather than a
// crossing and a hash lookup there. It holds numbers only, never a string or its address: a key is the context's
// number for one string, and the context's map keeps that string referenced (so no other string can take its address
// and be given its number) for as long as the context lives. The generator lives inside the context (the generate
// entry builds the context, then the generator, and drops the generator before it returns), and the cache is in the
// generator's scratch, which is emptied when the generator gives it back (GeneratorScratch), so no number here
// outlives the map that gave it. A parse identifier's handle names one entry of the parsed root's
// identifier table, which the root keeps unchanged for the context's lifetime, so a handle's key does not change.
// 0 means not asked yet: no well-known name is null, and a null parse identifier (key 0) is asked again each time.
struct IdentifierKeyCache {
    private var wellKnown = InlineArray<12, UInt32>(repeating: 0)
    private var parse: [UInt32] = []

    // Every key forgotten, for the next generator's context, which numbers the strings anew; the storage stays.
    mutating func removeAll() {
        wellKnown = InlineArray(repeating: 0)
        parse.removeAll(keepingCapacity: true)
    }

    var retainedBytes: Int { parse.capacity * MemoryLayout<UInt32>.stride }

    mutating func key(_ name: WellKnownKey, in context: inout GeneratorContext) -> IdentifierKey {
        var key = wellKnown[name.rawValue]
        if key == 0 {
            key = context.identifierKey(name.identifier(in: &context))
            wellKnown[name.rawValue] = key
        }
        return IdentifierKey(rawValue: UInt(key))
    }

    mutating func key(of name: JSC.JSParseIdentifier, in context: inout GeneratorContext) -> IdentifierKey {
        let index = Int(name.index)
        if index < parse.count {
            let key = parse[index]
            if key != 0 {
                return IdentifierKey(rawValue: UInt(key))
            }
        } else {
            parse.append(contentsOf: repeatElement(0, count: index + 1 - parse.count))
        }
        let key = context.parseIdentifierKey(name)
        parse[index] = key
        return IdentifierKey(rawValue: UInt(key))
    }
}

// MARK: Scopes, variables and TDZ (BytecodeGenerator.cpp)

extension BytecodeGenerator {
    // An identifier of the parse, as the code block's: the parsed root keeps the parse's identifier table.
    func identifier(_ name: JSC.JSParseIdentifier, in context: inout GeneratorContext) -> JSC.Identifier {
        context.parseIdentifier(name)
    }

    func key(of identifier: JSC.Identifier, in context: inout GeneratorContext) -> IdentifierKey {
        IdentifierKey(rawValue: UInt(context.identifierKey(identifier)))
    }

    // The key of a well-known name, asked of the context once per generator.
    mutating func key(_ name: WellKnownKey, in context: inout GeneratorContext) -> IdentifierKey {
        scratch.identifierKeys.key(name, in: &context)
    }

    // The key of a parse identifier, asked of the context once per identifier handle.
    mutating func key(of name: JSC.JSParseIdentifier, in context: inout GeneratorContext) -> IdentifierKey {
        scratch.identifierKeys.key(of: name, in: &context)
    }

    // The well-known names the scope code compares against (propertyNames() and its builtinNames()).
    func name(_ name: JSC.JSGenName, in context: inout GeneratorContext) -> JSC.Identifier {
        context.wellKnownName(name)
    }

    mutating func variable(
        _ property: JSC.Identifier,
        _ thisResolutionType: ThisResolutionType = .local,
        in context: inout GeneratorContext
    ) -> Variable {
        variable(property, key: key(of: property, in: &context), thisResolutionType, in: &context)
    }

    // A parse identifier's variable, its key read from the generator's cache rather than asked of the context.
    mutating func variable(
        _ name: JSC.JSParseIdentifier,
        _ thisResolutionType: ThisResolutionType = .local,
        in context: inout GeneratorContext
    ) -> Variable {
        let propertyKey = key(of: name, in: &context)
        return variable(identifier(name, in: &context), key: propertyKey, thisResolutionType, in: &context)
    }

    private mutating func variable(
        _ property: JSC.Identifier,
        key propertyKey: IdentifierKey,
        _ thisResolutionType: ThisResolutionType,
        in context: inout GeneratorContext
    ) -> Variable {
        if propertyKey == key(.thisPrivateName, in: &context) && thisResolutionType == .local {
            return Variable(
                property,
                key: propertyKey,
                offset: JSC.VarOffset(thisRegister.virtualRegister),
                local: thisRegister,
                attributes: JSC.PropertyAttribute.ReadOnly.rawValue,
                kind: .specialVariable,
                symbolTableConstantIndex: 0,
                isLexicallyScoped: false
            )
        }

        // We can optimize lookups if the lexical variable is found before a "with" or "catch"
        // scope because we're guaranteed static resolution. If we have to pass through
        // a "with" or "catch" scope we loose this guarantee.
        // We can't optimize cases like this:
        // {
        //     let x = ...;
        //     with (o) {
        //         doSomethingWith(x);
        //     }
        // }
        // Because we can't gaurantee static resolution on x.
        // But, in this case, we are guaranteed static resolution:
        // {
        //     let x = ...;
        //     with (o) {
        //         let x = ...;
        //         doSomethingWith(x);
        //     }
        // }
        for stackEntry in lexicalScopeStack.reversed() {
            if stackEntry.isWithScope {
                return Variable(property, key: propertyKey)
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
                    // We don't know if an eval has introduced a "var" named the same thing as the function name scope variable name.
                    // We resort to dynamic lookup to answer this question.
                    return Variable(property, key: propertyKey)
                }
                resultIsCallee = true
            }
            var result = variableForLocalEntry(
                property,
                key: propertyKey,
                symbolTableEntry,
                symbolTableConstantIndex: stackEntry.symbolTableConstantIndex,
                isLexicallyScoped: scopeType == .LexicalScope
            )
            if resultIsCallee {
                result.setIsReadOnly()
            }
            return result
        }

        return Variable(property, key: propertyKey)
    }

    // Creates the variable, or asserts that the already-created variable is sufficiently compatible.
    mutating func createVariable(
        _ property: JSC.Identifier,
        _ varKind: JSC.VarKind,
        _ symbolTable: JSC.JSGenSymbolTable,
        _ existingVariableMode: ExistingVariableMode = .verifyExisting,
        in context: inout GeneratorContext
    ) {
        assert(key(of: property, in: &context) != key(.thisPrivateName, in: &context))
        let entry = context.symbolTableGet(symbolTable, property)

        if !entry.isNull() {
            if existingVariableMode == .ignoreExisting {
                return
            }

            // Do some checks to ensure that the variable we're being asked to create is sufficiently
            // compatible with the one we have already created.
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
            varOffset = JSC.VarOffset(JSC.virtualRegisterForLocal(Int32(scratch.registers.localCount)))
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
        let identifierKey = variable.key
        for index in tdzStack.indices.reversed() {
            guard let level = tdzStack[index].map.level(of: identifierKey) else { continue }
            return level != .notNeeded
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
                let result = emitGetFromScope(newTemporary(in: &context), scope: scope, variable, JSC.DoNotThrowIfNotFound, in: &context)
                scratch.registers.retainUse(result)
                defer { scratch.registers.releaseUse(result) }
                emitTDZCheck(result, in: &context)
            }
        }
    }

    mutating func liftTDZCheckIfPossible(_ variable: Variable, in context: inout GeneratorContext) {
        let identifierKey = variable.key
        for index in tdzStack.indices.reversed() {
            guard let position = tdzStack[index].map.position(of: identifierKey) else { continue }
            if tdzStack[index].map.entries[position].value.level == .optimize {
                tdzStack[index].map.setLevel(.notNeeded, at: position)
            }
            break
        }
    }

    mutating func hoistSloppyModeFunctionIfNecessary(_ metadata: FunctionMetadataHandle, in context: inout GeneratorContext) {
        guard context.functionMetadataTraits(metadata.index).isSloppyModeHoistedFunction else { return }
        let functionName = context.functionMetadataName(metadata.index)
        let functionNameKey = key(of: functionName, in: &context)
        if let names = generatorOrAsyncWrapperFunctionParameterNames,
            names.contains(where: { key(of: $0, in: &context) == functionNameKey })
        {
            return
        }
        let currentFunctionVariable = variable(functionName, in: &context)
        let currentValue: RegisterID
        if let local = currentFunctionVariable.local {
            currentValue = local
        } else {
            let scope = emitResolveScope(nil, currentFunctionVariable, in: &context)
            if let scope { scratch.registers.retainUse(scope) }
            defer { if let scope { scratch.registers.releaseUse(scope) } }
            currentValue = emitGetFromScope(
                newTemporary(in: &context),
                scope: scope,
                currentFunctionVariable,
                JSC.DoNotThrowIfNotFound,
                in: &context
            )
        }
        scratch.registers.retainUse(currentValue)
        defer { scratch.registers.releaseUse(currentValue) }

        switch codeType {
        case JSC.FunctionCode:
            guard let varScopeIndex = varScopeLexicalScopeStackIndex else { preconditionFailure("no var scope") }
            assert(varScopeIndex < lexicalScopeStack.count)
            var varScope = lexicalScopeStack[varScopeIndex]
            assert(context.symbolTableScopeType(varScope.symbolTable) == .VarScope)
            var entry = context.symbolTableGet(varScope.symbolTable, functionName)
            if functionNameKey == key(.arguments, in: &context) && entry.isNull() {
                // "arguments" might be put in the parameter scope when we have a non-simple
                // parameter list since "arguments" is visible to expressions inside the
                // parameter evaluation list.
                // e.g:
                // function foo(x = arguments) { { function arguments() { } } }
                precondition(varScopeIndex > 0)
                varScope = lexicalScopeStack[varScopeIndex - 1]
                entry = context.symbolTableGet(varScope.symbolTable, functionName)
            }
            precondition(!entry.isNull())
            let isLexicallyScoped = false
            emitPutToScope(
                varScope.scope,
                variableForLocalEntry(
                    functionName,
                    key: key(of: functionName, in: &context),
                    entry,
                    symbolTableConstantIndex: varScope.symbolTableConstantIndex,
                    isLexicallyScoped: isLexicallyScoped
                ),
                value: currentValue,
                JSC.DoNotThrowIfNotFound,
                .NotInitialization,
                in: &context
            )
        case JSC.GlobalCode, JSC.EvalCode:
            let scopeId = emitResolveScopeForHoistingFuncDeclInEval(newTemporary(in: &context), functionName, in: &context)
            scratch.registers.retainUse(scopeId)
            defer { scratch.registers.releaseUse(scopeId) }
            let isNotVarScopeLabel = newLabel()
            defer { sink.labels.releaseUse(isNotVarScopeLabel) }
            emitJumpIfTrue(emitIsUndefined(newTemporary(in: &context), scopeId, in: &context), isNotVarScopeLabel, in: &context)
            // Put to outer scope
            emitPutToScopeDynamic(scopeId, functionName, value: currentValue, JSC.DoNotThrowIfNotFound, .NotInitialization, in: &context)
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
        // Note that if we don't find a local scope in the current function/program,
        // we must grab the outer-most scope of this bytecode generation.
        if let topLevelScopeRegister {
            move(scopeRegister, topLevelScopeRegister, in: &context)
        } else {
            OpGetScope.emit(into: &sink, context: &context, dst: requiredScopeRegister.virtualRegister)
        }
    }

    func labelScopeDepthToLexicalScopeIndex(_ targetLabelScopeDepth: Int32) -> Int32 {
        assert(Int32(labelScopeDepth) - targetLabelScopeDepth >= 0)
        let scopeDelta = Int(Int32(labelScopeDepth) - targetLabelScopeDepth)
        assert(scopeDelta <= scratch.controlFlowScopeStack.count)
        if scopeDelta == 0 {
            return Self.currentLexicalScopeIndex
        }

        return scratch.controlFlowScopeStack[Int(targetLabelScopeDepth)].lexicalScopeIndex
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
        scratch.registers.retainUse(newScope)

        OpPushWithScope.emit(
            into: &sink,
            context: &context,
            dst: newScope.virtualRegister,
            currentScope: requiredScopeRegister.virtualRegister,
            newScope: objectScope.virtualRegister
        )
        move(scopeRegister, newScope, in: &context)

        lexicalScopeStack.append(
            LexicalScopeStackEntry(symbolTable: JSC.JSGenSymbolTable(), scope: newScope, isWithScope: true, symbolTableConstantIndex: 0)
        )
        return newScope
    }

    mutating func emitPopWithScope(in context: inout GeneratorContext) {
        _ = emitGetParentScope(requiredScopeRegister, requiredScopeRegister, in: &context)
        popLocalControlFlowScope()
        let stackEntry = lexicalScopeStack.removeLast()
        guard let scope = stackEntry.scope else { preconditionFailure("a with scope has a register") }
        scratch.registers.releaseUse(scope)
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
            environment,
            tdzCheckOptimization,
            nestedScopeType,
            .underTDZ,
            scopeType,
            .block,
            in: &context
        )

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

        // This function needs to do setup for a for loop's activation if any of
        // the for loop's lexically declared variables are captured (that is, variables
        // declared in the loop header, not the loop body). This function needs to
        // make a copy of the current activation and copy the values from the previous
        // activation into the new activation because each iteration of a for loop
        // gets a new activation.

        let stackEntry = lexicalScopeStack[lexicalScopeStack.count - 1]
        let symbolTable = stackEntry.symbolTable
        guard let loopScope = stackEntry.scope else { preconditionFailure("a captured loop scope has a register") }
        let loopSymbolTableIndex = loopSymbolTable.virtualRegister.offset()

        // The symbol table's entries in its own (WTF hash) order, which the bytecode follows.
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
            scratch.registers.retainUse(transitionValue)
            _ = emitGetFromScope(
                transitionValue,
                scope: loopScope,
                variableForLocalEntry(
                    identifier,
                    key: key(of: identifier, in: &context),
                    entry,
                    symbolTableConstantIndex: loopSymbolTableIndex,
                    isLexicallyScoped: true
                ),
                JSC.DoNotThrowIfNotFound,
                in: &context
            )
            activationValuesToCopyOver.append((transitionValue, identifier))
        }

        // We need this dynamic behavior of the executing code to ensure
        // each loop iteration has a new activation object. (It's pretty ugly).
        // Also, this new activation needs to be assigned to the same register
        // as the previous scope because the loop body is compiled under
        // the assumption that the scope's register index is constant even
        // though the value in that register will change on each loop iteration.
        _ = emitGetParentScope(requiredScopeRegister, loopScope, in: &context)
        OpCreateLexicalEnvironment.emit(
            into: &sink,
            context: &context,
            dst: loopScope.virtualRegister,
            scope: requiredScopeRegister.virtualRegister,
            symbolTable: loopSymbolTable.virtualRegister,
            initialValue: addConstantEmptyValue(in: &context).virtualRegister
        )
        move(scopeRegister, loopScope, in: &context)

        for (transitionValue, identifier) in activationValuesToCopyOver {
            let entry = context.symbolTableGet(symbolTable, identifier)
            precondition(!entry.isNull())
            emitPutToScope(
                loopScope,
                variableForLocalEntry(
                    identifier,
                    key: key(of: identifier, in: &context),
                    entry,
                    symbolTableConstantIndex: loopSymbolTableIndex,
                    isLexicallyScoped: true
                ),
                value: transitionValue,
                JSC.DoNotThrowIfNotFound,
                .NotInitialization,
                in: &context
            )
            scratch.registers.releaseUse(transitionValue)
        }
    }

    mutating func pushLocalControlFlowScope() {
        scratch.controlFlowScopeStack.append(.label(lexicalScopeIndex: currentLexicalScopeIndex))
        localScopeDepthValue += 1
        localScopeCount += 1
    }

    mutating func popLocalControlFlowScope() {
        assert(!scratch.controlFlowScopeStack.isEmpty)
        assert(!scratch.controlFlowScopeStack[scratch.controlFlowScopeStack.count - 1].isFinallyScope)
        scratch.controlFlowScopeStack.removeLast()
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
            if let entry = Optional(fromCxx: context.privateNamesFind(names, name)) {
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
        let identifierKey = variable.key
        if let index = scratch.loadedPrivateNames.firstIndex(of: identifierKey) {
            return scratch.privateNameRegisters[index]
        }

        guard let scope = emitResolveScope(nil, variable, in: &context) else {
            // Private names are always captured.
            preconditionFailure("a private name resolves to a scope")
        }
        scratch.registers.retainUse(scope)
        defer { scratch.registers.releaseUse(scope) }
        if scratch.loadedPrivateNames.count == scratch.privateNameRegisters.count {
            return emitGetFromScope(newTemporary(in: &context), scope: scope, variable, JSC.DoNotThrowIfNotFound, in: &context)
        }

        scratch.loadedPrivateNames.append(identifierKey)
        return emitGetFromScope(
            scratch.privateNameRegisters[scratch.loadedPrivateNames.count - 1],
            scope: scope,
            variable,
            JSC.DoNotThrowIfNotFound,
            in: &context
        )
    }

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

        let symbolTableScopeType: JSC.JSGenScopeType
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

        // One snapshot of the environment for the three walks below: none of them changes the environment.
        let entries = environmentEntries(environment, in: &context)
        let hasCapturedVariables = instantiateLexicalVariables(
            environment,
            entries,
            scopeType,
            symbolTable,
            scopeRegisterType,
            in: &context,
            lookUpVarKind: { _, bits, _ in bits.contains(.isCaptured) ? .Scope : .Stack }
        )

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
                scratch.registers.retainUse(scope)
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
                into: &sink,
                context: &context,
                dst: scope.virtualRegister,
                scope: requiredScopeRegister.virtualRegister,
                symbolTable: JSC.VirtualRegister(symbolTableConstantIndex),
                initialValue: initialValue.virtualRegister
            )

            move(scopeRegister, scope, in: &context)

            pushLocalControlFlowScope()
        }

        let isWithScope = false
        lexicalScopeStack.append(
            LexicalScopeStackEntry(
                symbolTable: symbolTable,
                scope: newScope,
                isWithScope: isWithScope,
                symbolTableConstantIndex: symbolTableConstantIndex
            )
        )
        pushTDZVariables(entries, tdzCheckOptimization, tdzRequirement, in: &context)

        if tdzRequirement == .underTDZ {
            emitPrefillStackTDZVariables(entries, symbolTable, in: &context)
        }
        return constantSymbolTableResult
    }

    private mutating func initializeBlockScopedFunctions(
        _ environment: VariableEnvironmentHandle,
        _ functionStack: FunctionStackRange,
        _ constantSymbolTable: RegisterID?,
        in context: inout GeneratorContext
    ) {
        // We must transform block scoped function declarations in strict mode like so:
        //
        // function foo() {
        //     if (c) {
        //           function foo() { ... }
        //           if (bar) { ... }
        //           else { ... }
        //           function baz() { ... }
        //     }
        // }
        //
        // to:
        //
        // function foo() {
        //     if (c) {
        //         let foo = function foo() { ... }
        //         let baz = function baz() { ... }
        //         if (bar) { ... }
        //         else { ... }
        //     }
        // }
        //
        // But without the TDZ checks.

        if context.environmentSize(environment.index) == 0 {
            precondition(functionStack.count == 0)
            return
        }

        if functionStack.count == 0 {
            return
        }

        let stackEntry = lexicalScopeStack[lexicalScopeStack.count - 1]
        let symbolTable = stackEntry.symbolTable
        let scope = stackEntry.scope
        let temp = newTemporary(in: &context)
        scratch.registers.retainUse(temp)
        defer { scratch.registers.releaseUse(temp) }
        let symbolTableIndex = constantSymbolTable?.virtualRegister.offset() ?? 0
        for function in arena.functionStack(functionStack) {
            let name = context.functionMetadataName(function.index)
            guard let bits = Optional(fromCxx: context.environmentFind(environment.index, name)) else {
                preconditionFailure("a block function is declared")
            }
            precondition(VariableEnvironmentEntryBits(rawValue: bits).contains(.isFunction))
            // We purposefully don't hold the symbol table lock around this loop because
            // emitNewFunctionExpressionCommon may GC.
            let entry = context.symbolTableGet(symbolTable, name)
            precondition(!entry.isNull())
            emitNewFunctionExpressionCommon(temp, function, in: &context)
            let isLexicallyScoped = true
            emitPutToScope(
                scope,
                variableForLocalEntry(
                    name,
                    key: key(of: name, in: &context),
                    entry,
                    symbolTableConstantIndex: symbolTableIndex,
                    isLexicallyScoped: isLexicallyScoped
                ),
                value: temp,
                JSC.DoNotThrowIfNotFound,
                .Initialization,
                in: &context
            )
        }
    }

    private mutating func popLexicalScopeInternal(_ environment: VariableEnvironmentHandle, in context: inout GeneratorContext) {
        // NOTE: This function only makes sense for scopes that aren't ScopeRegisterType::Var (only function name scope right now is ScopeRegisterType::Var).
        // This doesn't make sense for ScopeRegisterType::Var because we deref RegisterIDs here.
        if context.environmentSize(environment.index) == 0 {
            return
        }

        if shouldEmitDebugHooks {
            context.environmentMarkAllVariablesAsCaptured(environment.index)
        }

        let stackEntry = lexicalScopeStack.removeLast()
        let symbolTable = stackEntry.symbolTable
        var hasCapturedVariables = false
        for index in snapshotEnvironment(environment, in: &context) {
            if context.snapshotEnvironmentEntryBits(index).contains(.isCaptured) {
                hasCapturedVariables = true
                continue
            }
            let identifier = context.snapshotName(index)
            let symbolTableEntry = context.symbolTableGet(symbolTable, identifier)
            assert(!symbolTableEntry.isNull())
            let offset = symbolTableEntry.varOffset()
            assert(offset.isStack())
            scratch.registers.releaseUse(register(for: offset.stackOffset()))
        }

        if hasCapturedVariables {
            guard let scope = stackEntry.scope else { preconditionFailure("a captured scope has a register") }
            _ = emitGetParentScope(requiredScopeRegister, scope, in: &context)
            popLocalControlFlowScope()
            scratch.registers.releaseUse(scope)
        }

        tdzStack.removeLast()
    }

    // Snapshots the environment for a walk by index, which reads context.snapshotName(i) and
    // context.snapshotEnvironmentEntryBits(i), so that the walk copies only the names it uses and builds no array. The
    // walk's body must take no other snapshot (an environment, a symbol table, private names or the private accessor
    // order), which would replace this one. The order is the environment's own (WTF hash) order, as environmentEntries'.
    private func snapshotEnvironment(
        _ environment: VariableEnvironmentHandle,
        in context: inout GeneratorContext
    ) -> Range<UInt32> {
        0..<context.environmentSnapshot(environment.index)
    }

    // The environment's entries in its own (WTF hash) order; the order does not reach the output.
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
        _ entries: [(identifier: JSC.Identifier, bits: VariableEnvironmentEntryBits)],
        _ scopeType: ScopeType,
        _ symbolTable: JSC.JSGenSymbolTable,
        _ scopeRegisterType: ScopeRegisterType,
        in context: inout GeneratorContext,
        lookUpVarKind: (JSC.Identifier, VariableEnvironmentEntryBits, inout GeneratorContext) -> JSC.VarKind
    ) -> Bool {
        var hasCapturedVariables = false
        // Only a class scope reads these.
        let isClassScope = scopeType == .classScope
        let hasPrivateNames = isClassScope && context.environmentPrivateNamesSize(environment.index) != 0
        let privateClassBrandKey =
            isClassScope ? key(.privateClassBrandPrivateName, in: &context) : IdentifierKey(rawValue: 0)
        let privateBrandKey =
            isClassScope ? key(.privateBrandPrivateName, in: &context) : IdentifierKey(rawValue: 0)
        // We need to ensure that @privateClassBrand and @privateBrand offsets are 0 and 1 respectively.
        // To ensure that, we first define them, and later, we filter them out from lexicalVariables.
        if scopeType == .classScope {
            if hasPrivateNames {
                hasCapturedVariables = true
                let privateClassBrandOffset = JSC.VarOffset(context.takeNextScopeOffset(symbolTable))
                context.symbolTableAdd(
                    symbolTable,
                    name(.PrivateClassBrandPrivateName, in: &context),
                    JSC.SymbolTableEntry(privateClassBrandOffset, JSC.PropertyAttribute.ReadOnly.rawValue)
                )

                let privateBrandOffset = JSC.VarOffset(context.takeNextScopeOffset(symbolTable))
                context.symbolTableAdd(
                    symbolTable,
                    name(.PrivateBrandPrivateName, in: &context),
                    JSC.SymbolTableEntry(privateBrandOffset, JSC.PropertyAttribute.ReadOnly.rawValue)
                )
            }
        }

        for (identifier, bits) in entries {
            assert(bits.contains(.isLet) || bits.contains(.isConst) || bits.contains(.isFunction))
            assert(!bits.contains(.isVar))

            let identifierKey = key(of: identifier, in: &context)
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

            // Imported bindings which are not the namespace bindings are not allocated
            // in the module environment as usual variables' way.
            // And since these types of the variables only seen in the module environment,
            // other lexical environment need not to take care this.
            if bits.isImportedButNotNamespace {
                continue
            }

            let varKind = lookUpVarKind(identifier, bits, &context)
            let varOffset: JSC.VarOffset
            if varKind == .Scope {
                varOffset = JSC.VarOffset(context.takeNextScopeOffset(symbolTable))
                hasCapturedVariables = true
            } else {
                assert(varKind == .Stack)
                let local: RegisterID
                if scopeRegisterType == .block {
                    local = newBlockScopeVariable(in: &context)
                    scratch.registers.retainUse(local)
                } else {
                    local = addVar(in: &context)
                }
                varOffset = JSC.VarOffset(local.virtualRegister)
            }

            let attributes = bits.contains(.isConst) ? JSC.PropertyAttribute.ReadOnly.rawValue : JSC.PropertyAttribute.None.rawValue
            context.symbolTableAdd(symbolTable, identifier, JSC.SymbolTableEntry(varOffset, attributes))

            // FIXME: only do this if there is an eval() within a nested scope --- otherwise it isn't needed.
            // https://bugs.webkit.org/show_bug.cgi?id=206663

            guard let privateName = Optional(fromCxx: context.environmentPrivateNameFind(environment.index, identifier)) else { continue }
            context.symbolTableAddPrivateName(symbolTable, identifier, privateName)
        }
        return hasCapturedVariables
    }

    private mutating func emitPrefillStackTDZVariables(
        _ entries: [(identifier: JSC.Identifier, bits: VariableEnvironmentEntryBits)],
        _ symbolTable: JSC.JSGenSymbolTable,
        in context: inout GeneratorContext
    ) {
        // Prefill stack variables with the TDZ empty value.
        // Scope variables will be initialized to the TDZ empty value when JSLexicalEnvironment is allocated.
        for (identifier, bits) in entries {
            // Imported bindings which are not the namespace bindings are not allocated
            // in the module environment as usual variables' way.
            // And since these types of the variables only seen in the module environment,
            // other lexical environment need not to take care this.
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
        // There is some nuance here:
        // If we're in strict mode code, the function name scope variable acts exactly like a "const" variable.
        // If we're not in strict mode code, we want to allow bogus assignments to the name scoped variable.
        // This means any assignment to the variable won't throw, but it won't actually assign a new value to it.
        // To accomplish this, we don't report that this scope is a lexical scope. This will prevent
        // any throws when trying to assign to the variable (while still ensuring it keeps its original
        // value). There is some ugliness and exploitation of a leaky abstraction here, but it's better than
        // having a completely new op code and a class to handle name scopes which are so close in functionality
        // to lexical environments.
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
            VariableEnvironmentHandle(index: nameScopeEnvironment),
            .optimize,
            .isNotNested,
            .notUnderTDZ,
            .functionNameScope,
            .var,
            in: &context
        )
        // Should have only created one new "var" for the function name scope.
        assert(context.numVars() == numVars + 1)
        let shouldTreatAsLexicalVariable = ecmaMode.isStrict()
        let last = lexicalScopeStack[lexicalScopeStack.count - 1]
        let functionVar = variableForLocalEntry(
            property,
            key: key(of: property, in: &context),
            context.symbolTableGet(last.symbolTable, property),
            symbolTableConstantIndex: last.symbolTableConstantIndex,
            isLexicallyScoped: shouldTreatAsLexicalVariable
        )
        emitPutToScope(last.scope, functionVar, value: value, JSC.ThrowIfNotFound, .NotInitialization, in: &context)
    }

    func isNewTargetUsedInInnerArrowFunction() -> Bool {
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
        key: IdentifierKey,
        _ entry: JSC.SymbolTableEntry.Fast,
        symbolTableConstantIndex: Int32,
        isLexicallyScoped: Bool
    ) -> Variable {
        let offset = entry.varOffset()

        let local: RegisterID? = offset.isStack() ? register(for: offset.stackOffset()) : nil

        return Variable(
            property,
            key: key,
            offset: offset,
            local: local,
            attributes: entry.getAttributes(),
            kind: .normalVariable,
            symbolTableConstantIndex: symbolTableConstantIndex,
            isLexicallyScoped: isLexicallyScoped
        )
    }

    private mutating func allocateScope(in context: inout GeneratorContext) {
        let scope = addVar(in: &context)
        scopeRegister = scope
        scratch.registers.retainUse(scope)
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
        return scratch.registers.constant(index, JSC.VirtualRegister(FirstConstantRegisterIndex + Int32(index)))
    }

    private var requiredScopeRegister: RegisterID {
        guard let scopeRegister else { preconditionFailure("no scope register") }
        return scopeRegister
    }

    mutating func getVariablesUnderTDZ(in context: inout GeneratorContext) -> JSC.JSGenTDZLink {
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
                for position in tdzStack[index].map.entries.indices
                where tdzStack[index].map.entries[position].value.level != .notNeeded {
                    context.identifierListAppend(tdzStack[index].map.entries[position].value.identifier)
                }
                tdzStack[index].link = context.takeIdentifierListAsTDZLink(parent)
            }
            parent = tdzStack[index].link
        }

        return parent
    }

    // A private name environment is a map: the order its names are added in does not reach the output.
    mutating func getAvailablePrivateAccessNames(in context: inout GeneratorContext) -> JSC.JSGenPrivateNames? {
        let result = context.createPrivateNames(JSC.JSGenPrivateNames())
        var excludedNames = Set<IdentifierKey>()
        var size = 0
        for names in privateNamesStack.reversed() {
            var identifiers: [JSC.Identifier] = []
            let count = context.privateNamesSnapshot(names)
            for index in 0..<count {
                identifiers.append(context.snapshotName(index))
            }
            for identifier in identifiers where excludedNames.insert(key(of: identifier, in: &context)).inserted {
                guard let entry = Optional(fromCxx: context.privateNamesFind(names, identifier)) else {
                    preconditionFailure("a snapshot name is present")
                }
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
                into: &sink,
                context: &context,
                dst: lexicalEnvironmentRegister.virtualRegister,
                scope: requiredScopeRegister.virtualRegister,
                symbolTable: JSC.VirtualRegister(symbolTableConstantIndex),
                initialValue: addConstantValue(GeneratorContext.encodedUndefined(), in: &context).virtualRegister
            )

            move(scopeRegister, lexicalEnvironmentRegister, in: &context)

            pushLocalControlFlowScope()
        }
        let isWithScope = false
        lexicalScopeStack.append(
            LexicalScopeStackEntry(
                symbolTable: functionSymbolTable,
                scope: lexicalEnvironmentRegister,
                isWithScope: isWithScope,
                symbolTableConstantIndex: symbolTableConstantIndex
            )
        )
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
                    functionSymbolTable,
                    name(.ThisPrivateName, in: &context),
                    JSC.SymbolTableEntry(JSC.VarOffset(offset), 0)
                )
            }

            if codeType == JSC.FunctionCode && isNewTargetUsedInInnerArrowFunction() {
                let offset = context.takeNextScopeOffset(functionSymbolTable)
                context.symbolTableAdd(
                    functionSymbolTable,
                    name(.NewTargetLocalPrivateName, in: &context),
                    JSC.SymbolTableEntry(JSC.VarOffset(offset), 0)
                )
            }

            if needsDerivedConstructorInArrowFunctionLexicalEnvironment() {
                let offset = context.takeNextScopeOffset(functionSymbolTable)
                context.symbolTableAdd(
                    functionSymbolTable,
                    name(.DerivedConstructorPrivateName, in: &context),
                    JSC.SymbolTableEntry(JSC.VarOffset(offset), 0)
                )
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
                VariableEnvironmentHandle(index: environment),
                .optimize,
                .isNotNested,
                .underTDZ,
                .letConstScope,
                .block,
                in: &context
            )

            assert(lexicalScopeStack.count == size + 1)

            arrowFunctionContextLexicalEnvironmentRegister = lexicalScopeStack[lexicalScopeStack.count - 1].scope
        }
    }

    func needsDerivedConstructorInArrowFunctionLexicalEnvironment() -> Bool {
        assert(codeBlock.isClassContext || !(isConstructor && constructorKind == .Extends))
        return codeBlock.isClassContext && isSuperUsedInInnerArrowFunction()
    }

    private mutating func pushTDZVariables(
        _ entries: [(identifier: JSC.Identifier, bits: VariableEnvironmentEntryBits)],
        _ tdzCheckOptimization: TDZCheckOptimization,
        _ tdzRequirement: TDZRequirement,
        in context: inout GeneratorContext
    ) {
        if entries.isEmpty {
            return
        }

        let level: TDZNecessityLevel
        if tdzRequirement == .underTDZ {
            level = tdzCheckOptimization == .optimize ? .optimize : .doNotOptimize
        } else {
            level = .notNeeded
        }

        var map = TDZMap()
        map.reserveCapacity(entries.count)
        for (identifier, bits) in entries {
            map[key(of: identifier, in: &context)] = TDZMapEntry(
                identifier: identifier,
                level: bits.contains(.isFunction) ? .notNeeded : level
            )
        }

        tdzStack.append(TDZStackEntry(map: map, link: JSC.JSGenTDZLink()))
    }
}

// MARK: Constructors and parameters (BytecodeGenerator.cpp)

extension BytecodeGenerator {
    mutating func initializeProgram(in context: inout GeneratorContext) {
        allocateCalleeSaveSpace(in: &context)

        context.setNumParameters(1) // Allocate space for "this"

        emitEnter(in: &context)

        allocateScope(in: &context)

        for function in arena.functionStack(scopeNode.functionStack) {
            functionsToInitialize.append(FunctionToInitialize(metadata: function, type: .topLevelFunctionVariable))
        }

        if options.validateBytecode {
            for index in snapshotEnvironment(scopeNode.varDeclarations, in: &context) {
                precondition(context.snapshotEnvironmentEntryBits(index).contains(.isVar))
            }
        }
        context.setVariableDeclarations(scopeNode.varDeclarations.index)
        context.setLexicalDeclarations(scopeNode.lexicalVariables.index)
        // Even though this program may have lexical variables that go under TDZ, when linking the get_from_scope/put_to_scope
        // operations we emit we will have ResolveTypes that implictly do TDZ checks. Therefore, we don't need
        // additional TDZ checks on top of those. This is why we can omit pushing programNode->lexicalVariables()
        // to the TDZ stack.

        if needsToUpdateArrowFunctionContext {
            initializeArrowFunctionContextScopeIfNeeded(in: &context)
            emitPutThisToArrowFunctionContextScope(in: &context)
        }
    }

    mutating func initializeFunction(_ functionNode: ScopeNode.FunctionData, in context: inout GeneratorContext) {
        allocateCalleeSaveSpace(in: &context)

        let ecmaMode = self.ecmaMode
        pushPrivateAccessNames(context.parentPrivateNames(), in: &context)

        let functionSymbolTable = context.createSymbolTable(.VarScope)
        context.setUsesSloppyEval(functionSymbolTable, usesSloppyEval)
        var symbolTableConstantIndex: Int32 = 0

        cachedParentTDZ = context.parentTDZLink()

        let parameters = functionNode.parameters
        // http://www.ecma-international.org/ecma-262/6.0/index.html#sec-functiondeclarationinstantiation
        // This implements IsSimpleParameterList in the Ecma 2015 spec.
        // If IsSimpleParameterList is false, we will create a strict-mode like arguments object.
        // IsSimpleParameterList is false if the argument list contains any default parameter values,
        // a rest parameter, or any destructuring patterns.
        // If we do have default parameters, destructuring parameters, or a rest parameter, our parameters will be allocated in a different scope.
        let isSimpleParameterList = parameters.isSimpleParameterList

        let parseMode = codeBlock.parseMode

        let containsArrowOrEvalButNotInArrowBlock =
            ((scopeNode.usesArrowFunction && scopeNode.doAnyInnerArrowFunctionsUseAnyFeature) || usesEval)
            && !codeBlock.isArrowFunction
        let hasCapturedVariables = context.environmentHasCapturedVariables(scopeNode.varDeclarations.index)
        var shouldCaptureSomeOfTheThings =
            shouldEmitDebugHooks || scopeNode.needsActivation(hasCapturedVariables: hasCapturedVariables)
            || containsArrowOrEvalButNotInArrowBlock

        var shouldCaptureAllOfTheThings = shouldEmitDebugHooks || usesEval
        needsArguments = {
            if parseMode != .ClassFieldInitializerMode {
                if !codeBlock.isArrowFunction {
                    if scopeNode.usesArrowFunction && isArgumentsUsedInInnerArrowFunction() {
                        return true
                    }
                    if scopeNode.usesArguments {
                        return true
                    }
                    if shouldEmitDebugHooks {
                        return true
                    }
                }
                if usesEval {
                    return true
                }
            }
            return false
        }()

        let isInlinedAsyncFunction = JSC.isAsyncFunctionWrapperParseMode(parseMode) && scopeNode.isAsyncFunctionWithoutAwait
        if JSC.isGeneratorOrAsyncFunctionBodyParseMode(parseMode) {
            needsGeneratorification = true
            // Generator and AsyncFunction never provides "arguments". "arguments" reference will be resolved in an upper generator function scope.
            needsArguments = false
        } else if JSC.isGeneratorOrAsyncFunctionWrapperParseMode(parseMode) {
            // Generator does not provide "arguments". Instead, wrapping GeneratorFunction provides "arguments".
            // This is because arguments of a generator should be evaluated before starting it.
            // To workaround it, we evaluate these arguments as arguments of a wrapping generator function, and reference it from a generator.
            //
            //    function *gen(a, b = hello())
            //    {
            //        return {
            //            @generatorNext: function (@generator, @generatorState, @generatorValue, @generatorResumeMode, @generatorFrame)
            //            {
            //                arguments;  // This `arguments` should reference to the gen's arguments.
            //                ...
            //            }
            //        }
            //    }
            //
            // For async functions without await, the body is inlined directly - no body function exists.
            // So we don't need to capture parameters for the body function to access them.
            if !isInlinedAsyncFunction {
                if needsArguments {
                    shouldCaptureSomeOfTheThings = true
                }
                if parameters.count != 0 {
                    shouldCaptureSomeOfTheThings = true
                    shouldCaptureAllOfTheThings = true
                }
            }
        }

        if shouldCaptureAllOfTheThings {
            context.environmentMarkAllVariablesAsCaptured(scopeNode.varDeclarations.index)
        }

        let captureSome = shouldCaptureSomeOfTheThings
        let needsArguments = self.needsArguments
        let argumentsKey = key(.arguments, in: &context)
        // An async function with no await is inlined. Any other generator or async wrapper
        // has a separate body that resolves this frame's arguments.
        let separateBodyResolvesArguments = JSC.isGeneratorOrAsyncFunctionWrapperParseMode(parseMode) && !isInlinedAsyncFunction
        let argumentsAlwaysCaptured =
            separateBodyResolvesArguments || scopeNode.features & JSC.WithFeature != 0
            || (scopeNode.usesArrowFunction && isArgumentsUsedInInnerArrowFunction())
        let varDeclarations = scopeNode.varDeclarations.index
        let captures: (JSC.Identifier, inout GeneratorContext) -> Bool = { identifier, context in
            if !captureSome {
                return false
            }
            if needsArguments && IdentifierKey(rawValue: UInt(context.identifierKey(identifier))) == argumentsKey {
                return argumentsAlwaysCaptured || context.environmentCaptures(varDeclarations, identifier)
            }
            return context.environmentCaptures(varDeclarations, identifier)
        }
        func varKind(_ identifier: JSC.Identifier, _ context: inout GeneratorContext) -> JSC.VarKind {
            captures(identifier, &context) ? .Scope : .Stack
        }

        initializeParameters(parameters, in: &context)
        assert(!(isSimpleParameterList && restParameter != nil))

        emitEnter(in: &context)

        if JSC.isGeneratorOrAsyncFunctionBodyParseMode(parseMode) {
            generatorRegister = generatorArgumentRegister
        }

        allocateScope(in: &context)

        switch constructorKind {
        case .None:
            break
        case .Naked:
            if !isConstructor {
                emitConstructorCallError(functionNode, isClassConstructor: false, in: &context)
                return
            }
        case .Base, .Extends:
            if !isConstructor {
                emitConstructorCallError(functionNode, isClassConstructor: true, in: &context)
                return
            }
        @unknown default:
            preconditionFailure("unknown constructor kind")
        }

        let functionName = identifier(functionNode.identifier, in: &context)
        if JSC.functionNameIsInScope(functionName, functionNode.functionMode) {
            assert(parseMode != .GeneratorBodyMode)
            assert(!JSC.isAsyncFunctionBodyParseMode(parseMode))
            let isDynamicScope = JSC.functionNameScopeIsDynamic(usesEval, ecmaMode.isStrict())
            let isFunctionNameCaptured = captures(functionName, &context)
            let markAsCaptured = isDynamicScope || isFunctionNameCaptured
            emitPushFunctionNameScope(functionName, calleeRegister, isCaptured: markAsCaptured, in: &context)
        }

        if shouldCaptureSomeOfTheThings {
            lexicalEnvironmentRegister = addVar(in: &context)
        }

        if JSC.isGeneratorOrAsyncFunctionBodyParseMode(parseMode) || shouldCaptureSomeOfTheThings || shouldEmitTypeProfilerHooks {
            symbolTableConstantIndex = addSymbolTableConstantValue(functionSymbolTable, in: &context).index
        }

        // We can allocate the "var" environment if we don't have default parameter expressions. If we have
        // default parameter expressions, we have to hold off on allocating the "var" environment because
        // the parent scope of the "var" environment is the parameter environment.
        if isSimpleParameterList {
            initializeVarLexicalEnvironment(
                symbolTableConstantIndex,
                functionSymbolTable,
                hasCapturedVariables: shouldCaptureSomeOfTheThings,
                in: &context
            )
        }

        // Need to know what our functions are called. Parameters have some goofy behaviors when it
        // comes to functions of the same name.
        for function in arena.functionStack(scopeNode.functionStack) {
            scratch.functions.insert(key(of: context.functionMetadataName(function.index), in: &context))
        }

        if needsArguments {
            // Create the arguments object now. We may put the arguments object into the activation if
            // it is captured. Either way, we create two arguments object variables: one is our
            // private variable that is immutable, and another that is the user-visible variable. The
            // immutable one is only used here, or during formal parameter resolutions if we opt for
            // DirectArguments.
            let arguments = addVar(in: &context)
            argumentsRegister = arguments
            scratch.registers.retainUse(arguments)
        }

        if needsArguments && !ecmaMode.isStrict() && isSimpleParameterList {
            // If we captured any formal parameter by name, then we use ScopedArguments. Otherwise we
            // use DirectArguments. With ScopedArguments, we lift all of our arguments into the
            // activation.
            var capturesAnyParameterByName = false
            // Read again: shouldCaptureAllOfTheThings has marked every variable captured since the first read.
            if context.environmentHasCapturedVariables(scopeNode.varDeclarations.index) {
                for index in 0..<Int(parameters.count) {
                    let pattern = arena.parameter(at: index, of: parameters).pattern
                    if captures(boundIdentifier(of: pattern, in: &context), &context) {
                        capturesAnyParameterByName = true
                        break
                    }
                }
            }

            if capturesAnyParameterByName {
                guard let lexicalEnvironmentRegister, let argumentsRegister else {
                    preconditionFailure("scoped arguments need the lexical environment and arguments registers")
                }
                let success = context.trySetArgumentsLength(functionSymbolTable, parameters.count)
                if !success {
                    outOfMemoryDuringConstruction = true
                    return
                }

                // For each parameter, we have two possibilities:
                // Either it's a binding node with no function overlap, in which case it gets a name
                // in the symbol table - or it just gets space reserved in the symbol table. Either
                // way we lift the value into the scope.
                for index in 0..<parameters.count {
                    let offset = context.takeNextScopeOffset(functionSymbolTable)
                    let success = context.trySetArgumentOffset(functionSymbolTable, index, offset)
                    if !success {
                        outOfMemoryDuringConstruction = true
                        return
                    }

                    var varOrAnonymous = UInt32.max

                    let pattern = arena.parameter(at: Int(index), of: parameters).pattern
                    if let name = visibleNameForParameter(pattern, in: &context) {
                        context.symbolTableSet(functionSymbolTable, name, JSC.SymbolTableEntry(JSC.VarOffset(offset), 0))
                        varOrAnonymous = addConstant(name, in: &context)
                    }

                    OpPutToScope.emit(
                        into: &sink,
                        context: &context,
                        scope: lexicalEnvironmentRegister.virtualRegister,
                        var: varOrAnonymous,
                        value: JSC.virtualRegisterForArgumentIncludingThis(Int32(1 + index), 0),
                        getPutInfo: JSC.GetPutInfo(
                            JSC.ThrowIfNotFound,
                            JSC.ResolvedClosureVar,
                            .ScopedArgumentInitialization,
                            ecmaMode
                        ),
                        symbolTableOrScopeDepth: .symbolTable(JSC.VirtualRegister(symbolTableConstantIndex)),
                        offset: offset.offset()
                    )
                }

                // This creates a scoped arguments object and copies the overflow arguments into the
                // scope. It's the equivalent of calling ScopedArguments::createByCopying().
                OpCreateScopedArguments.emit(
                    into: &sink,
                    context: &context,
                    dst: argumentsRegister.virtualRegister,
                    scope: lexicalEnvironmentRegister.virtualRegister
                )
            } else {
                // We're going to put all parameters into the DirectArguments object. First ensure
                // that the symbol table knows that this is happening.
                for index in 0..<parameters.count {
                    let pattern = arena.parameter(at: Int(index), of: parameters).pattern
                    if let name = visibleNameForParameter(pattern, in: &context) {
                        context.symbolTableSet(
                            functionSymbolTable,
                            name,
                            JSC.SymbolTableEntry(JSC.VarOffset(JSC.DirectArgumentsOffset(index)), 0)
                        )
                    }
                }

                guard let argumentsRegister else { preconditionFailure("no arguments register") }
                OpCreateDirectArguments.emit(into: &sink, context: &context, dst: argumentsRegister.virtualRegister)
            }
        } else if isSimpleParameterList {
            // Create the formal parameters the normal way. Any of them could be captured, or not. If
            // captured, lift them into the scope. We cannot do this if we have default parameter expressions
            // because when default parameter expressions exist, they belong in their own lexical environment
            // separate from the "var" lexical environment.
            for index in 0..<parameters.count {
                let pattern = arena.parameter(at: Int(index), of: parameters).pattern
                guard let name = visibleNameForParameter(pattern, in: &context) else { continue }

                if !captures(name, &context) {
                    // This is the easy case - just tell the symbol table about the argument. It will
                    // be accessed directly.
                    context.symbolTableSet(
                        functionSymbolTable,
                        name,
                        JSC.SymbolTableEntry(JSC.VarOffset(JSC.virtualRegisterForArgumentIncludingThis(Int32(1 + index), 0)), 0)
                    )
                    continue
                }

                let offset = context.takeNextScopeOffset(functionSymbolTable)
                context.symbolTableSet(functionSymbolTable, name, JSC.SymbolTableEntry(JSC.VarOffset(offset), 0))

                guard let lexicalEnvironmentRegister else { preconditionFailure("no lexical environment register") }
                let constant = addConstant(name, in: &context)
                OpPutToScope.emit(
                    into: &sink,
                    context: &context,
                    scope: lexicalEnvironmentRegister.virtualRegister,
                    var: constant,
                    value: JSC.virtualRegisterForArgumentIncludingThis(Int32(1 + index), 0),
                    getPutInfo: JSC.GetPutInfo(JSC.ThrowIfNotFound, JSC.ResolvedClosureVar, .NotInitialization, ecmaMode),
                    symbolTableOrScopeDepth: .symbolTable(JSC.VirtualRegister(symbolTableConstantIndex)),
                    offset: offset.offset()
                )
            }
        }

        if needsArguments && (ecmaMode.isStrict() || !isSimpleParameterList) {
            // Allocate a cloned arguments object.
            guard let argumentsRegister else { preconditionFailure("no arguments register") }
            OpCreateClonedArguments.emit(into: &sink, context: &context, dst: argumentsRegister.virtualRegister)
        }

        // There are some variables that need to be preinitialized to something other than Undefined:
        //
        // - "arguments": unless it's used as a function or parameter, this should refer to the
        //   arguments object.
        //
        // - functions: these always override everything else.
        //
        // The most logical way to do all of this is to initialize none of the variables until now,
        // and then initialize them in BytecodeGenerator::generate() in such an order that the rules
        // for how these things override each other end up holding. We would initialize "arguments" first,
        // then all arguments, then the functions.
        //
        // But some arguments are already initialized by default, since if they aren't captured and we
        // don't have "arguments" then we just point the symbol table at the stack slot of those
        // arguments. We end up initializing the rest of the arguments that have an uncomplicated
        // binding (i.e. don't involve destructuring) above when figuring out how to lay them out,
        // because that's just the simplest thing. This means that when we initialize them, we have to
        // watch out for the things that override arguments (namely, functions).

        // This is our final act of weirdness. "arguments" is overridden by everything except the
        // callee. We add it to the symbol table if it's not already there and it's not an argument.
        var shouldCreateArgumentsVariableInParameterScope = false
        if needsArguments {
            // If "arguments" is overridden by a function or destructuring parameter name, then it's
            // OK for us to call createVariable() because it won't change anything. It's also OK for
            // us to them tell BytecodeGenerator::generate() to write to it because it will do so
            // before it initializes functions and destructuring parameters. But if "arguments" is
            // overridden by a "simple" function parameter, then we have to bail: createVariable()
            // would assert and BytecodeGenerator::generate() would write the "arguments" after the
            // argument value had already been properly initialized.

            var haveParameterNamedArguments = false
            for index in 0..<Int(parameters.count) {
                let pattern = arena.parameter(at: index, of: parameters).pattern
                if let name = visibleNameForParameter(pattern, in: &context), key(of: name, in: &context) == argumentsKey {
                    haveParameterNamedArguments = true
                    break
                }
            }

            let shouldCreateArgumentsVariable =
                !haveParameterNamedArguments
                && ![.ArrowFunctionMode, .AsyncArrowFunctionMode, .ClassFieldInitializerMode].contains(codeBlock.parseMode)
            shouldCreateArgumentsVariableInParameterScope = shouldCreateArgumentsVariable && !isSimpleParameterList
            // Do not create arguments variable in case of Arrow function. Value will be loaded from parent scope
            if shouldCreateArgumentsVariable && !shouldCreateArgumentsVariableInParameterScope {
                let arguments = name(.Arguments, in: &context)
                createVariable(arguments, varKind(arguments, &context), functionSymbolTable, in: &context)

                needToInitializeArguments = true
            }
        }

        for function in arena.functionStack(scopeNode.functionStack) {
            let ident = context.functionMetadataName(function.index)
            createVariable(ident, varKind(ident, &context), functionSymbolTable, in: &context)
            functionsToInitialize.append(FunctionToInitialize(metadata: function, type: .normalFunctionVariable))
        }
        for index in snapshotEnvironment(scopeNode.varDeclarations, in: &context) {
            let bits = context.snapshotEnvironmentEntryBits(index)
            assert(!bits.contains(.isLet) && !bits.contains(.isConst))
            if !bits.contains(.isVar) { // This is either a parameter or callee.
                continue
            }
            let identifier = context.snapshotName(index)
            if shouldCreateArgumentsVariableInParameterScope && key(of: identifier, in: &context) == argumentsKey {
                continue
            }
            if let names = generatorOrAsyncWrapperFunctionParameterNames,
                names.contains(where: { key(of: $0, in: &context) == key(of: identifier, in: &context) })
            {
                continue
            }
            createVariable(identifier, varKind(identifier, &context), functionSymbolTable, .ignoreExisting, in: &context)
        }

        if scopeNode.needsNewTargetRegisterForThisScope || isNewTargetUsedInInnerArrowFunction() || usesEval {
            newTargetRegister = addVar(in: &context)
        }

        func shouldEmitToThis() -> Bool {
            if scopeNode.usesThis || usesEval || scopeNode.doAnyInnerArrowFunctionsUseThis
                || scopeNode.doAnyInnerArrowFunctionsUseEval
            {
                return true
            }
            if (scopeNode.usesSuperProperty || scopeNode.doAnyInnerArrowFunctionsUseSuperProperty) && !ecmaMode.isStrict() {
                // We must emit to_this when we're not in strict mode because we
                // will convert |this| to an object, and that object may be passed
                // to a strict function as |this|. This is observable because that
                // strict function's to_this will just return the object.
                //
                // We don't need to emit this for strict-mode code because
                // strict-mode code may call another strict function, which will
                // to_this if it directly uses this; this is OK, because we defer
                // to_this until |this| is used directly. Strict-mode code might
                // also call a sloppy mode function, and that will to_this, which
                // will defer the conversion, again, until necessary.
                return true
            }
            return false
        }

        switch parseMode {
        case .GeneratorWrapperFunctionMode, .GeneratorWrapperMethodMode, .AsyncGeneratorWrapperMethodMode,
            .AsyncGeneratorWrapperFunctionMode:
            generatorRegister = addVar(in: &context)

            // FIXME: Emit to_this only when Generator uses it.
            // https://bugs.webkit.org/show_bug.cgi?id=151586
            emitToThis(thisRegister, in: &context)

        case .AsyncArrowFunctionMode, .AsyncMethodMode, .AsyncFunctionMode:
            assert(!isConstructor)
            assert(constructorKind == .None)

            let isAsyncFunctionWithoutAwait = scopeNode.isAsyncFunctionWithoutAwait
            // Check if this async function body doesn't use await.
            // If so, we can skip generator creation entirely.
            if !isAsyncFunctionWithoutAwait {
                generatorRegister = addVar(in: &context)
                promiseRegister = addVar(in: &context)
            }

            var willEmitToThis = false
            if parseMode != .AsyncArrowFunctionMode {
                // FIXME: Emit to_this only when AsyncFunctionBody uses it.
                // https://bugs.webkit.org/show_bug.cgi?id=151586
                if isAsyncFunctionWithoutAwait {
                    willEmitToThis = shouldEmitToThis()
                } else {
                    willEmitToThis = true
                }
            }
            if willEmitToThis {
                emitToThis(thisRegister, in: &context)
            }

            if !isAsyncFunctionWithoutAwait, let generatorRegister, let promiseRegister {
                _ = emitNewPromise(promiseRegister, in: &context)
                _ = emitNewAsyncFunctionGenerator(generatorRegister, in: &context)
                _ = emitPutInternalField(
                    generatorRegister,
                    index: context.internalFieldIndex(.AsyncFunctionGeneratorContext),
                    value: promiseRegister,
                    in: &context
                )
            }

        case .AsyncGeneratorBodyMode, .AsyncFunctionBodyMode, .AsyncArrowFunctionBodyMode, .GeneratorBodyMode:
            // |this| is already filled correctly before here.
            if let newTargetRegister {
                emitLoad(newTargetRegister, GeneratorContext.encodedUndefined(), in: &context)
            }

        case .ArrowFunctionMode:
            break

        default:
            if isConstructor {
                if let newTargetRegister {
                    move(newTargetRegister, thisRegister, in: &context)
                }
                switch constructorKind {
                case .Naked:
                    // Naked constructor not create |this| automatically.
                    break
                case .None, .Base:
                    _ = emitCreateThis(thisRegister, in: &context)
                    if privateBrandRequirement == .Needed {
                        emitInstallPrivateBrand(thisRegister, in: &context)
                    }

                    let position = scopeNode.header.position
                    _ = emitInstanceFieldInitializationIfNeeded(
                        thisRegister,
                        constructor: calleeRegister,
                        divot: position,
                        divotStart: position,
                        divotEnd: position,
                        in: &context
                    )
                case .Extends:
                    _ = moveEmptyValue(thisRegister, in: &context)
                @unknown default:
                    preconditionFailure("unknown constructor kind")
                }
            } else {
                switch constructorKind {
                case .None:
                    if shouldEmitToThis() {
                        emitToThis(thisRegister, in: &context)
                    }
                default:
                    preconditionFailure("a non-constructor has no constructor kind")
                }
            }
        }

        // We need load |super| & |this| for arrow function before initializeDefaultParameterValuesAndSetupFunctionScopeStack
        // if we have default parameter expression. Because |super| & |this| values can be used there
        let isArrowFunctionMode = parseMode == .ArrowFunctionMode || parseMode == .AsyncArrowFunctionMode
        if (isArrowFunctionMode && !isSimpleParameterList) || parseMode == .AsyncArrowFunctionBodyMode {
            if scopeNode.usesThis || scopeNode.usesSuperProperty {
                emitLoadThisFromArrowFunctionLexicalEnvironment(in: &context)
            }

            if scopeNode.needsNewTargetRegisterForThisScope {
                _ = emitLoadNewTargetFromArrowFunctionLexicalEnvironment(in: &context)
            }
        }

        if needsToUpdateArrowFunctionContext && !codeBlock.isArrowFunction {
            let canReuseLexicalEnvironment = isSimpleParameterList
            initializeArrowFunctionContextScopeIfNeeded(
                functionSymbolTable,
                canReuseLexicalEnvironment: canReuseLexicalEnvironment,
                in: &context
            )
            emitPutThisToArrowFunctionContextScope(in: &context)
            emitPutNewTargetToArrowFunctionContextScope(in: &context)
            emitPutDerivedConstructorToArrowFunctionContextScope(in: &context)
        }

        if JSC.isAsyncFunctionWrapperParseMode(parseMode) && !isSimpleParameterList {
            let catchStartLabel = newLabel()
            // Held for the generator's lifetime, so no later temporary reuses it.
            let thrownValue = newTemporary(in: &context)
            scratch.registers.retainUse(thrownValue)
            asyncFuncParametersTryCatchInfo = AsyncFuncParametersTryCatchInfo(
                catchStartLabel: catchStartLabel,
                thrownValue: thrownValue
            )
        }

        let tableIndex = symbolTableConstantIndex
        let createArgumentsInParameterScope = shouldCreateArgumentsVariableInParameterScope
        asyncFuncParametersTryCatchWrap(in: &context) { generator, context in
            // All "addVar()"s needs to happen before "initializeDefaultParameterValuesAndSetupFunctionScopeStack()" is called
            // because a function's default parameter ExpressionNodes will use temporary registers.
            generator.initializeDefaultParameterValuesAndSetupFunctionScopeStack(
                parameters,
                isSimpleParameterList: isSimpleParameterList,
                functionSymbolTable,
                symbolTableConstantIndex: tableIndex,
                captures: captures,
                shouldCreateArgumentsVariableInParameterScope: createArgumentsInParameterScope,
                in: &context
            )
        }

        // If we don't have  default parameter expression, then loading |this| inside an arrow function must be done
        // after initializeDefaultParameterValuesAndSetupFunctionScopeStack() because that function sets up the
        // SymbolTable stack and emitLoadThisFromArrowFunctionLexicalEnvironment() consults the SymbolTable stack
        if isArrowFunctionMode && isSimpleParameterList {
            if scopeNode.usesThis || scopeNode.usesSuperProperty {
                emitLoadThisFromArrowFunctionLexicalEnvironment(in: &context)
            }

            if scopeNode.needsNewTargetRegisterForThisScope {
                _ = emitLoadNewTargetFromArrowFunctionLexicalEnvironment(in: &context)
            }
        }

        if let generatorRegister {
            if JSC.isGeneratorWrapperParseMode(parseMode) {
                _ = emitCreateGenerator(generatorRegister, newTarget: calleeRegister, in: &context)
            } else if JSC.isAsyncGeneratorWrapperParseMode(parseMode) {
                _ = emitCreateAsyncGenerator(generatorRegister, newTarget: calleeRegister, in: &context)
            }
        }

        // Set up the lexical environment scope as the generator frame. We store the saved and resumed generator registers into this scope with the symbol keys.
        // Since they are symbol keyed, these variables cannot be reached from the usual code.
        if JSC.isGeneratorOrAsyncFunctionBodyParseMode(parseMode) {
            generatorFrameSymbolTable = functionSymbolTable
            context.setGeneratorFrameSymbolTable(functionSymbolTable)
            generatorFrameSymbolTableIndex = symbolTableConstantIndex
            if let lexicalEnvironmentRegister {
                move(generatorFrameRegister, lexicalEnvironmentRegister, in: &context)
            } else {
                // It would be possible that generator does not need to suspend and resume any registers.
                // In this case, we would like to avoid creating a lexical environment as much as possible.
                // op_create_generator_frame_environment is a marker, which is similar to op_yield.
                // Generatorification inserts lexical environment creation if necessary. Otherwise, we convert it to op_mov frame, `undefined`.
                let initialValue = addConstantValue(GeneratorContext.encodedUndefined(), in: &context)
                OpCreateGeneratorFrameEnvironment.emit(
                    into: &sink,
                    context: &context,
                    dst: generatorFrameRegister.virtualRegister,
                    scope: requiredScopeRegister.virtualRegister,
                    symbolTable: JSC.VirtualRegister(symbolTableConstantIndex),
                    initialValue: initialValue.virtualRegister
                )
            }
            guard let generatorRegister else { preconditionFailure("no generator register") }
            _ = emitPutInternalField(
                generatorRegister,
                index: context.internalFieldIndex(.GeneratorFrame),
                value: generatorFrameRegister,
                in: &context
            )
        }

        let privateNameRegisterCount = min(Int(scopeNode.usedPrivateNameCount), Self.maxPrivateNameRegisters)
        for _ in 0..<privateNameRegisterCount {
            // Held for the whole code block: unreferenced, the
            // register is reclaimed and a temporary (a field's value) overwrites the loaded private name.
            let privateNameRegister = newBlockScopeVariable(in: &context)
            scratch.registers.retainUse(privateNameRegister)
            scratch.privateNameRegisters.append(privateNameRegister)
        }

        let shouldInitializeBlockScopedFunctions = false // We generate top-level function declarations in ::generate().
        pushLexicalScope(
            VariableEnvironmentNode(lexicalVariables: scopeNode.lexicalVariables),
            .letConstScope,
            .optimize,
            .isNotNested,
            shouldInitializeBlockScopedFunctions: shouldInitializeBlockScopedFunctions,
            in: &context
        )
    }

    // A class constructor called without `new` throws; the message names the constructor when it has a name.
    private mutating func emitConstructorCallError(
        _ functionNode: ScopeNode.FunctionData,
        isClassConstructor: Bool,
        in context: inout GeneratorContext
    ) {
        var message = JSC.Identifier()
        if context.constructorCallErrorMessage(identifier(functionNode.identifier, in: &context), isClassConstructor, &message) {
            emitThrowTypeError(message: message, in: &context)
        } else if isClassConstructor {
            emitThrowTypeError(.classConstructorWithoutNew, in: &context)
        } else {
            emitThrowTypeError(.constructorWithoutNew, in: &context)
        }
    }

    mutating func initializeEval(in context: inout GeneratorContext) {
        allocateCalleeSaveSpace(in: &context)

        context.setNumParameters(1)

        pushPrivateAccessNames(context.parentPrivateNames(), in: &context)

        cachedParentTDZ = context.parentTDZLink()

        emitEnter(in: &context)
        allocateScope(in: &context)
        let topLevelScope = addVar(in: &context)
        topLevelScopeRegister = topLevelScope
        scratch.registers.retainUse(topLevelScope)
        move(topLevelScope, requiredScopeRegister, in: &context)

        for function in arena.functionStack(scopeNode.functionStack) {
            let executable = makeFunction(function, in: &context)
            _ = context.addFunctionDecl(executable)
            functionsToInitialize.append(FunctionToInitialize(metadata: function, type: .topLevelFunctionVariable))
        }

        let varDeclarations = environmentEntries(scopeNode.varDeclarations, in: &context)
        for (identifier, bits) in varDeclarations {
            assert(bits.contains(.isVar))
            if !bits.contains(.isSloppyModeHoistedFunction) && !bits.contains(.isFunction) {
                context.identifierListAppend(identifier)
            }
        }
        context.takeIdentifierListAsEvalVariables()
        for (identifier, bits) in varDeclarations where bits.contains(.isVar) && bits.contains(.isSloppyModeHoistedFunction) {
            context.identifierListAppend(identifier)
        }
        context.takeIdentifierListAsEvalHoistingCandidates()

        if scopeNode.needsNewTargetRegisterForThisScope {
            newTargetRegister = addVar(in: &context)
        }

        if codeBlock.isArrowFunctionContext && (scopeNode.usesThis || scopeNode.usesSuperProperty) {
            emitLoadThisFromArrowFunctionLexicalEnvironment(in: &context)
        }

        if scopeNode.needsNewTargetRegisterForThisScope {
            _ = emitLoadNewTargetFromArrowFunctionLexicalEnvironment(in: &context)
        }

        if needsToUpdateArrowFunctionContext && !codeBlock.isArrowFunctionContext && !isDerivedConstructorContext {
            initializeArrowFunctionContextScopeIfNeeded(in: &context)
            emitPutThisToArrowFunctionContextScope(in: &context)
        }

        let shouldInitializeBlockScopedFunctions = false // We generate top-level function declarations in ::generate().
        pushLexicalScope(
            VariableEnvironmentNode(lexicalVariables: scopeNode.lexicalVariables),
            .letConstScope,
            .optimize,
            .isNotNested,
            shouldInitializeBlockScopedFunctions: shouldInitializeBlockScopedFunctions,
            in: &context
        )
    }

    mutating func initializeModuleProgram(in context: inout GeneratorContext) {
        allocateCalleeSaveSpace(in: &context)

        context.setVariableDeclarations(scopeNode.varDeclarations.index)

        let moduleEnvironmentSymbolTable = context.createSymbolTable(.LexicalScope)
        context.setUsesSloppyEval(moduleEnvironmentSymbolTable, usesSloppyEval)

        let shouldCaptureAllOfTheThings = shouldEmitDebugHooks || usesEval
        if shouldCaptureAllOfTheThings {
            context.environmentMarkAllVariablesAsCaptured(scopeNode.varDeclarations.index)
        }

        // Read once: instantiateLexicalVariables holds the context while it asks. VariableEnvironment::captures answers
        // true for every name once everything is captured (debug hooks or eval), the lexical names included.
        let everythingCaptured = context.environmentIsEverythingCaptured(scopeNode.varDeclarations.index)
        var capturedVariables = Set<IdentifierKey>()
        for index in snapshotEnvironment(scopeNode.varDeclarations, in: &context)
        where context.snapshotEnvironmentEntryBits(index).contains(.isCaptured) {
            capturedVariables.insert(key(of: context.snapshotName(index), in: &context))
        }
        let lookUpVarKind: (JSC.Identifier, VariableEnvironmentEntryBits, inout GeneratorContext) -> JSC.VarKind = {
            identifier,
            bits,
            context in
            // Allocate the exported variables in the module environment.
            if bits.contains(.isExported) {
                return .Scope
            }

            // Allocate the namespace variables in the module environment to instantiate
            // it from the outside of the module code.
            if bits.contains(.isImportedNamespace) {
                return .Scope
            }

            if bits.contains(.isCaptured) {
                return .Scope
            }
            if everythingCaptured {
                return .Scope
            }
            return capturedVariables.contains(IdentifierKey(rawValue: UInt(context.identifierKey(identifier)))) ? .Scope : .Stack
        }

        if scopeNode.usesAwait {
            needsGeneratorification = true
            _ = initializeNextParameter(in: &context) // |this|
            for _ in 0..<JSC.JSGenGeneratorArgument.Frame.rawValue {
                _ = initializeNextParameter(in: &context)
            }
            generatorRegister = generatorArgumentRegister
        }

        emitEnter(in: &context)
        allocateScope(in: &context)
        let topLevelScope = addVar(in: &context)
        topLevelScopeRegister = topLevelScope
        scratch.registers.retainUse(topLevelScope)
        move(topLevelScope, requiredScopeRegister, in: &context)

        // Allocate space for "this" + async module arguments.
        context.setNumParameters(UInt32(JSC.JSGenGeneratorArgument.Frame.rawValue) + 1)

        // Now declare all variables.

        createVariable(name(.StarNamespacePrivateName, in: &context), .Scope, moduleEnvironmentSymbolTable, .verifyExisting, in: &context)
        if scopeNode.features & JSC.ImportMetaFeature != 0 {
            createVariable(name(.MetaPrivateName, in: &context), .Scope, moduleEnvironmentSymbolTable, .verifyExisting, in: &context)
        }

        for index in snapshotEnvironment(scopeNode.varDeclarations, in: &context) {
            let bits = context.snapshotEnvironmentEntryBits(index)
            assert(!bits.contains(.isLet) && !bits.contains(.isConst))
            if !bits.contains(.isVar) { // This is either a parameter or callee.
                continue
            }
            // Imported bindings are not allocated in the module environment as usual variables' way.
            // These references remain the "Dynamic" in the unlinked code block. Later, when linking
            // the code block, we resolve the reference to the "ModuleVar".
            if bits.isImportedButNotNamespace {
                continue
            }
            let identifier = context.snapshotName(index)
            let varKind = lookUpVarKind(identifier, bits, &context)
            createVariable(
                identifier,
                varKind,
                moduleEnvironmentSymbolTable,
                .ignoreExisting,
                in: &context
            )
        }

        let lexicalVariables = scopeNode.lexicalVariables
        _ = instantiateLexicalVariables(
            lexicalVariables,
            environmentEntries(lexicalVariables, in: &context),
            .letConstScope,
            moduleEnvironmentSymbolTable,
            .block,
            in: &context,
            lookUpVarKind: lookUpVarKind
        )

        // We keep the symbol table in the constant pool.
        let constantSymbolTable: RegisterID
        if shouldEmitTypeProfilerHooks || scopeNode.usesAwait {
            constantSymbolTable = addSymbolTableConstantValue(moduleEnvironmentSymbolTable, in: &context)
        } else {
            constantSymbolTable = addSymbolTableConstantValue(context.cloneScopePart(moduleEnvironmentSymbolTable), in: &context)
        }

        if scopeNode.usesAwait {
            generatorFrameSymbolTable = moduleEnvironmentSymbolTable
            context.setGeneratorFrameSymbolTable(moduleEnvironmentSymbolTable)
            generatorFrameSymbolTableIndex = constantSymbolTable.index
            guard let generatorRegister else { preconditionFailure("no generator register") }
            _ = emitPutInternalField(
                generatorRegister,
                index: context.internalFieldIndex(.ModuleRecordFrame),
                value: generatorFrameRegister,
                in: &context
            )
        }

        pushTDZVariables(environmentEntries(lexicalVariables, in: &context), .optimize, .underTDZ, in: &context)
        let isWithScope = false

        lexicalScopeStack.append(
            LexicalScopeStackEntry(
                symbolTable: moduleEnvironmentSymbolTable,
                scope: topLevelScope,
                isWithScope: isWithScope,
                symbolTableConstantIndex: constantSymbolTable.index
            )
        )
        emitPrefillStackTDZVariables(environmentEntries(lexicalVariables, in: &context), moduleEnvironmentSymbolTable, in: &context)

        // makeFunction assumes that there's correct TDZ stack entries.
        // So it should be called after putting our lexical environment to the TDZ stack correctly.

        for function in arena.functionStack(scopeNode.functionStack) {
            let functionName = context.functionMetadataName(function.index)
            guard let found = Optional(fromCxx: context.environmentFind(lexicalVariables.index, functionName)) else {
                preconditionFailure("a module's function is lexically declared")
            }
            let bits = VariableEnvironmentEntryBits(rawValue: found)
            precondition(!bits.contains(.isImported))

            let varKind = lookUpVarKind(functionName, bits, &context)
            if varKind == .Scope {
                // http://www.ecma-international.org/ecma-262/6.0/#sec-moduledeclarationinstantiation
                // Section 15.2.1.16.4, step 16-a-iv-1.
                // All heap allocated function declarations should be instantiated when the module environment
                // is created. They include the exported function declarations and not-exported-but-heap-allocated
                // function declarations. This is required because exported function should be instantiated before
                // executing the any module in the dependency graph. This enables the modules to link the imported
                // bindings before executing the any module code.
                //
                // And since function declarations are instantiated before executing the module body code, the spec
                // allows the functions inside the module to be executed before its module body is executed under
                // the circular dependencies. The following is the example.
                //
                // Module A (executed first):
                //    import { b } from "B";
                //    // Here, the module "B" is not executed yet, but the function declaration is already instantiated.
                //    // So we can call the function exported from "B".
                //    b();
                //
                //    export function a() {
                //    }
                //
                // Module B (executed second):
                //    import { a } from "A";
                //
                //    export function b() {
                //        c();
                //    }
                //
                //    // c is not exported, but since it is referenced from the b, we should instantiate it before
                //    // executing the "B" module code.
                //    function c() {
                //        a();
                //    }
                //
                // Module Entrypoint (executed last):
                //    import "B";
                //    import "A";
                let executable = makeFunction(function, in: &context)
                _ = context.addFunctionDecl(executable)
            } else {
                // Stack allocated functions can be allocated when executing the module's body.
                functionsToInitialize.append(FunctionToInitialize(metadata: function, type: .normalFunctionVariable))
            }
        }

        // Remember the constant register offset to the top-most symbol table. This symbol table will be
        // cloned in the code block linking. After that, to create the module environment, we retrieve
        // the cloned symbol table from the linked code block by using this offset.
        context.setModuleEnvironmentSymbolTableConstantRegisterOffset(constantSymbolTable.index)
    }
}

extension BytecodeGenerator {
    mutating func initializeDefaultParameterValuesAndSetupFunctionScopeStack(
        _ parameters: ParameterRange,
        isSimpleParameterList: Bool,
        _ functionSymbolTable: JSC.JSGenSymbolTable,
        symbolTableConstantIndex: Int32,
        captures: (JSC.Identifier, inout GeneratorContext) -> Bool,
        shouldCreateArgumentsVariableInParameterScope: Bool,
        in context: inout GeneratorContext
    ) {
        var valuesToMoveIntoVars: [(identifier: JSC.Identifier, value: RegisterID)] = []
        assert(!(isSimpleParameterList && shouldCreateArgumentsVariableInParameterScope))
        if !isSimpleParameterList {
            // Refer to the ES6 spec section 9.2.12: http://www.ecma-international.org/ecma-262/6.0/index.html#sec-functiondeclarationinstantiation
            // This implements step 21.
            let environment = context.createEnvironment()
            var allParameterNames: [JSC.Identifier] = []
            for index in 0..<Int(parameters.count) {
                collectBoundIdentifiers(arena.parameter(at: index, of: parameters).pattern, into: &allParameterNames, in: &context)
            }
            if shouldCreateArgumentsVariableInParameterScope {
                allParameterNames.append(name(.Arguments, in: &context))
            }
            var parameterSet = Set<IdentifierKey>()
            for ident in allParameterNames {
                parameterSet.insert(key(of: ident, in: &context))
                // When we have default parameter expressions, parameters act like "let" variables.
                var bits: VariableEnvironmentEntryBits = .isLet
                if captures(ident, &context) {
                    bits.insert(.isCaptured)
                }
                context.environmentAdd(environment, ident, bits.rawValue)
            }
            // This implements step 25 of section 9.2.12.
            pushLexicalScopeInternal(
                VariableEnvironmentHandle(index: environment),
                .optimize,
                .isNotNested,
                .underTDZ,
                .letConstScope,
                .block,
                in: &context
            )

            if shouldCreateArgumentsVariableInParameterScope {
                guard let argumentsRegister else { preconditionFailure("no arguments register") }
                let argumentsVariable = variable(name(.Arguments, in: &context), in: &context)
                initializeVariable(argumentsVariable, value: argumentsRegister, in: &context)
                liftTDZCheckIfPossible(argumentsVariable, in: &context)
            }

            let temp = newTemporary(in: &context)
            scratch.registers.retainUse(temp)
            for index in 0..<Int(parameters.count) {
                let parameter = arena.parameter(at: index, of: parameters)
                if arena[parameter.pattern].isRestParameter {
                    continue
                }
                if index + 1 < scratch.registers.argumentCount {
                    move(
                        temp,
                        scratch.registers.argument(index + 1, JSC.virtualRegisterForArgumentIncludingThis(Int32(index + 1), 0)),
                        in: &context
                    )
                } else {
                    _ = emitGetArgument(temp, index: Int32(index), in: &context)
                }
                if let defaultValue = parameter.defaultValue {
                    let skipDefaultParameterBecauseNotUndefined = newLabel()
                    emitJumpIfFalse(
                        emitIsUndefined(newTemporary(in: &context), temp, in: &context),
                        skipDefaultParameterBecauseNotUndefined,
                        in: &context
                    )
                    _ = emitNode(temp, defaultValue, in: &context)
                    emitLabel(skipDefaultParameterBecauseNotUndefined, in: &context)
                }

                bindValue(parameter.pattern, temp, in: &context)
            }

            if let restParameter {
                emitRestParameter(restParameter, in: &context)
            }

            // Final act of weirdness for default parameters. If a "var" also
            // has the same name as a parameter, it should start out as the
            // value of that parameter. Note, though, that they will be distinct
            // bindings.
            // This is step 28 of section 9.2.12.
            for index in snapshotEnvironment(scopeNode.varDeclarations, in: &context) {
                if !context.snapshotEnvironmentEntryBits(index).contains(.isVar) { // This is either a parameter or callee.
                    continue
                }

                let identifier = context.snapshotName(index)
                if parameterSet.contains(key(of: identifier, in: &context)) {
                    let variable = variable(identifier, in: &context)
                    let scope = emitResolveScope(nil, variable, in: &context)
                    let value = emitGetFromScope(newTemporary(in: &context), scope: scope, variable, JSC.DoNotThrowIfNotFound, in: &context)
                    scratch.registers.retainUse(value)
                    valuesToMoveIntoVars.append((identifier, value))
                }
            }

            // Functions with default parameter expressions must have a separate environment
            // record for parameters and "var"s. The "var" environment record must have the
            // parameter environment record as its parent.
            // See step 28 of section 9.2.12.
            let hasCapturedVariables = lexicalEnvironmentRegister != nil
            initializeVarLexicalEnvironment(
                symbolTableConstantIndex,
                functionSymbolTable,
                hasCapturedVariables: hasCapturedVariables,
                in: &context
            )
            scratch.registers.releaseUse(temp)
        }

        // This completes step 28 of section 9.2.12.
        for (identifier, value) in valuesToMoveIntoVars {
            assert(!isSimpleParameterList)
            let variable = variable(identifier, in: &context)
            let scope = emitResolveScope(nil, variable, in: &context)
            emitPutToScope(scope, variable, value: value, JSC.DoNotThrowIfNotFound, .NotInitialization, in: &context)
        }
        for (_, value) in valuesToMoveIntoVars {
            scratch.registers.releaseUse(value)
        }
    }

    // The parameter registers follow the code block's parameter count, which only these set until the constructor
    // sets the module's.
    mutating func initializeNextParameter(in context: inout GeneratorContext) -> RegisterID {
        let virtualRegister = JSC.virtualRegisterForArgumentIncludingThis(Int32(scratch.registers.argumentCount), 0)
        let parameter = scratch.registers.newArgument(virtualRegister)
        context.setNumParameters(UInt32(scratch.registers.argumentCount))
        return parameter
    }

    mutating func initializeParameters(_ parameters: ParameterRange, in context: inout GeneratorContext) {
        // Make sure the code block knows about all of our parameters, and make sure that parameters
        // needing destructuring are noted.
        let this = initializeNextParameter(in: &context) // this
        assert(this.virtualRegister.offset() == thisRegister.virtualRegister.offset())

        var nonSimpleArguments = false
        for index in 0..<Int(parameters.count) {
            let parameter = arena.parameter(at: index, of: parameters)
            if arena[parameter.pattern].isRestParameter {
                precondition(restParameter == nil)
                restParameter = parameter.pattern
                nonSimpleArguments = true
                continue
            }
            if parameter.defaultValue != nil {
                nonSimpleArguments = true
                continue
            }
            if !nonSimpleArguments {
                _ = initializeNextParameter(in: &context)
            }
        }
    }

    // The name a simple parameter binds, unless a function declaration of the same name overrides it.
    func visibleNameForParameter(_ pattern: PatternID, in context: inout GeneratorContext) -> JSC.Identifier? {
        guard case .binding(let binding) = arena[pattern].kind else { return nil }
        let ident = identifier(binding.boundProperty, in: &context)
        if scratch.functions.contains(key(of: ident, in: &context)) {
            return nil
        }
        return ident
    }

    private func boundIdentifier(of pattern: PatternID, in context: inout GeneratorContext) -> JSC.Identifier {
        guard case .binding(let binding) = arena[pattern].kind else { preconditionFailure("a simple parameter is a binding") }
        return identifier(binding.boundProperty, in: &context)
    }

    private var generatorArgumentRegister: RegisterID {
        let index = Int(JSC.JSGenGeneratorArgument.Generator.rawValue)
        return scratch.registers.argument(index, JSC.virtualRegisterForArgumentIncludingThis(Int32(index), 0))
    }

    func getParameterNames(in context: inout GeneratorContext) -> [JSC.Identifier] {
        guard case .function(let function) = scopeNode.kind else { preconditionFailure("not a function") }
        var parameterNames: [JSC.Identifier] = []
        for index in 0..<Int(function.parameters.count) {
            collectBoundIdentifiers(arena.parameter(at: index, of: function.parameters).pattern, into: &parameterNames, in: &context)
        }
        return parameterNames
    }

    mutating func makeFunction(_ metadata: FunctionMetadataHandle, in context: inout GeneratorContext) -> JSC.JSGenFunctionExecutable {
        let traits = context.functionMetadataTraits(metadata.index)
        var newDerivedContextType = JSC.DerivedContextType.None
        var newEvalContextType = JSC.EvalContextType.FunctionEvalContext

        var needsClassFieldInitializer: JSC.NeedsClassFieldInitializer = traits.isConstructorAndNeedsClassFieldInitializer ? .Yes : .No
        var privateBrandRequirement = traits.privateBrandRequirement
        if [.ArrowFunctionMode, .AsyncArrowFunctionMode, .AsyncArrowFunctionBodyMode].contains(traits.parseMode) {
            if constructorKind == .Extends || isDerivedConstructorContext {
                newDerivedContextType = .DerivedConstructorContext
                needsClassFieldInitializer = codeBlock.needsClassFieldInitializer
                privateBrandRequirement = codeBlock.privateBrandRequirement
            } else if codeBlock.isClassContext || isDerivedClassContext {
                newDerivedContextType = .DerivedMethodContext
            }
            newEvalContextType = codeBlock.evalContextType
        }

        let variablesUnderTDZ = getVariablesUnderTDZ(in: &context)
        let parentPrivateNameEnvironment = getAvailablePrivateAccessNames(in: &context)

        // FIXME: These flags, ParserModes and propagation to XXXCodeBlocks should be reorganized.
        // https://bugs.webkit.org/show_bug.cgi?id=151547
        let parseMode = traits.parseMode
        var constructAbility = JSC.constructAbilityForParseMode(parseMode)
        if parseMode == .MethodMode && traits.constructorKind != .None {
            constructAbility = .CanConstruct
        }

        var hasParameterNames = false
        if JSC.isGeneratorOrAsyncFunctionWrapperParseMode(codeBlock.parseMode) && JSC.isGeneratorOrAsyncFunctionBodyParseMode(parseMode) {
            for name in getParameterNames(in: &context) {
                context.identifierListAppend(name)
            }
            hasParameterNames = true
        }

        return context.createFunctionExecutable(
            metadata.index,
            isBuiltinFunction ? JSC.UnlinkedBuiltinFunction : JSC.UnlinkedNormalFunction,
            constructAbility,
            scriptMode,
            variablesUnderTDZ,
            hasParameterNames,
            parentPrivateNameEnvironment ?? JSC.JSGenPrivateNames(),
            newDerivedContextType,
            newEvalContextType,
            needsClassFieldInitializer,
            privateBrandRequirement,
            false
        )
    }

    mutating func tryResolveVariable(_ expression: ExprID, in context: inout GeneratorContext) -> Variable? {
        switch arena[expression].kind {
        case .resolve(let resolve):
            return variable(resolve.identifier, in: &context)
        case .assignResolve(let assign):
            return variable(assign.identifier, in: &context)
        case .this:
            // After generator.ensureThis (which must be invoked in |base|'s materialization), we can ensure that |this| is in local this-register.
            return variable(name(.ThisPrivateName, in: &context), .local, in: &context)
        case .comma(var node):
            while let next = node.next, case .comma(let nextNode) = arena[next].kind {
                node = nextNode
            }
            return tryResolveVariable(node.expr, in: &context)
        default:
            return nil
        }
    }
}
