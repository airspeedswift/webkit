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
import Synchronization

// The result of a parse: the arena and the root's scope node, which the parsed root's handle names. The C++
// ParsedRoot holds the handle and the values its readers read (ParsedRoot.h), made here when the parse ends, so that
// no read crosses into Swift; the bytecode generator reaches the arena through the handle.

/// A parse's tree. The arena is behind a lock that the generator holds for the length of one generate entry (it
/// writes three nodes), so that no two readers share it; the scope node never changes.
final class ParsedRootSwift: Sendable {
    private let guardedArena: Mutex<ASTArena>
    let scope: ScopeNode

    fileprivate init(arena: consuming sending ASTArena, scope: ScopeNode) {
        guardedArena = Mutex(arena)
        self.scope = scope
    }

    func withArena<Result>(_ body: (inout ASTArena) -> sending Result) -> sending Result {
        guardedArena.withLock { body(&$0) }
    }

    /// The function metadata of a program that is one expression statement whose expression is a function
    /// expression: the reads `ProgramNode::singleStatement()` serves BuiltinExecutables with.
    fileprivate static func singleFunctionExpression(
        _ arena: borrowing ASTArena,
        _ scope: ScopeNode
    ) -> FunctionMetadataHandle? {
        guard let statement = arena.singleStatement(of: scope),
            case .expression(let expression) = arena[statement].kind
        else {
            return nil
        }
        switch arena[expression].kind {
        case .funcExpr(let function), .methodDefinition(let function):
            return function.metadata
        default:
            return nil
        }
    }

    /// The function metadata of a program that is one function declaration: the reads
    /// `ProgramNode::singleStatement()` serves the Function constructor with (CodeCache.cpp).
    fileprivate static func singleFunctionDeclaration(
        _ arena: borrowing ASTArena,
        _ scope: ScopeNode
    ) -> FunctionMetadataHandle? {
        guard let statement = arena.singleStatement(of: scope),
            case .functionDeclaration(let function) = arena[statement].kind
        else {
            return nil
        }
        return function
    }
}

// MARK: The table of roots

/// The live roots, by `ParsedRootHandle` index (0 is no root).
private struct ParsedRootSlots: ~Copyable {
    var roots: [ParsedRootSwift?] = [nil]
    var freeIndices: [UInt32] = []
}

private let liveRoots = Mutex(ParsedRootSlots())

extension ParsedRootSwift {
    /// A parse adds its root: the handle goes to the C++ ParsedRoot, whose destructor makes the one release.
    fileprivate static func install(_ root: ParsedRootSwift) -> JSC.ParsedRootHandle {
        liveRoots.withLock { table in
            var handle = JSC.ParsedRootHandle()
            if let index = table.freeIndices.popLast() {
                handle.index = index
            } else {
                handle.index = UInt32(table.roots.count)
                table.roots.append(nil)
            }
            table.roots[Int(handle.index)] = root
            return handle
        }
    }

    /// The root a handle names, which stays live until the handle is released.
    static func root(for handle: JSC.ParsedRootHandle) -> ParsedRootSwift {
        let root = liveRoots.withLock { $0.roots[Int(handle.index)] }
        guard let root else {
            preconditionFailure("a parsed root is read after it is released")
        }
        return root
    }
}

/// The one release of a parsed root, called by `ParsedRoot`'s destructor (through the C++ `releaseParsedRoot`, which
/// calls this with the handle's index, so that the generated header, which every Swift-calling C++ file includes, names
/// no parser type): the arena is freed with its buffers, without a walk of the tree.
@_expose(Cxx)
func jscReleaseParsedRoot(_ index: UInt32) {
    precondition(index != 0)
    let root = liveRoots.withLock { table in
        let root = table.roots[Int(index)]
        table.roots[Int(index)] = nil
        table.freeIndices.append(index)
        return root
    }
    precondition(root != nil, "a parsed root is released once")
}

// MARK: Making the root

/// What the parse knows of the root when it ends.
struct ParsedRootDescription {
    var kind: JSC.JSParseRootKind
    var startLocation: JSC.JSTokenLocation
    var endLocation: JSC.JSTokenLocation
    var source: JSC.JSParseExtent
    var sourceElements: SourceElementsID?
    /// A function root's parameters (an index into the builder's parameter lists), and its name and mode.
    var parameters: Int?
    var calleeName: JSC.JSParseIdentifier
    var functionMode: JSC.FunctionMode
    var rootScope: JSC.JSParseScope
    var features: JSC.CodeFeatures
    var lexicallyScopedFeatures: JSC.LexicallyScopedFeatures
    var innerArrowFunctionFeatures: JSC.InnerArrowFunctionCodeFeatures
    var usedPrivateNameCount: UInt32
}

extension ASTBuilder {
    /// The end of a successful parse: moves the root scope's environments to the parsed root's storage, makes the
    /// root's scope node and takes the arena, which the builder gives up. What the C++ `ParsedRoot` is made from goes
    /// in `result`: the handle, the values its readers read and the function metadata of a program that is one
    /// function expression or declaration (BuiltinExecutables, the Function constructor).
    consuming func makeParsedRoot(
        _ facade: inout JSC.JSParseFacade,
        _ description: ParsedRootDescription,
        into result: inout JSC.JSParseResult
    ) {
        let rootScope = facade.adoptRootScope(description.rootScope)
        var builder = self
        let functionStack = builder.adoptRootFunctionStack(&facade, count: rootScope.functionCount)
        let kind: ScopeNode.Kind
        switch description.kind {
        case .Program:
            kind = .program
        case .Eval:
            kind = .eval
        case .ModuleProgram:
            kind = .moduleProgram(.init(moduleScopeData: ModuleScopeDataHandle(index: facade.addModuleScopeData())))
        case .Function:
            let parameters = builder.finishParameters(description.parameters) ?? ParameterRange()
            kind = .function(
                .init(identifier: description.calleeName, functionMode: description.functionMode, parameters: parameters)
            )
        @unknown default:
            preconditionFailure("not a root kind")
        }
        var scope = ScopeNode(
            start: description.startLocation,
            end: description.endLocation,
            source: description.source,
            statements: description.sourceElements,
            varDeclarations: VariableEnvironmentHandle(index: rootScope.varDeclarations),
            functionStack: functionStack,
            lexicalVariables: VariableEnvironmentHandle(index: rootScope.lexicalVariables),
            features: description.features,
            lexicallyScopedFeatures: description.lexicallyScopedFeatures,
            innerArrowFunctionCodeFeatures: description.innerArrowFunctionFeatures,
            kind: kind
        )
        scope.usedPrivateNameCount = description.usedPrivateNameCount
        scope.header.endOffset = Int32(bitPattern: description.endLocation.startOffset)
        scope.header.startOffset = Int32(bitPattern: description.endLocation.startOffset)

        result.rootInfo.features = scope.features
        result.rootInfo.lexicallyScopedFeatures = scope.lexicallyScopedFeatures
        result.rootInfo.hasCapturedVariables = facade.environmentHasCapturedVariables(rootScope.varDeclarations)
        result.rootInfo.usedPrivateNameCount = scope.usedPrivateNameCount
        let arena = builder.takeArena()
        if let function = ParsedRootSwift.singleFunctionExpression(arena, scope) {
            result.singleFunctionExpression = .init(function.index)
        }
        if let function = ParsedRootSwift.singleFunctionDeclaration(arena, scope) {
            result.singleFunctionDeclaration = .init(function.index)
        }
        let root = ParsedRootSwift(arena: arena, scope: scope)
        result.rootHandle = ParsedRootSwift.install(root)
    }

    /// The root scope's function declarations, as the facade's table has them: the parsed root's storage takes the
    /// first `count` entries it was given (`adoptRootScope` registers them).
    private mutating func adoptRootFunctionStack(
        _ facade: inout JSC.JSParseFacade,
        count: UInt32
    ) -> FunctionStackRange {
        var functions: [FunctionMetadataHandle] = []
        for index in 0..<count {
            functions.append(FunctionMetadataHandle(index: facade.adoptRootFunction(index)))
        }
        return arena.makeFunctionStack(functions)
    }
}

// MARK: The module root

/// A module declaration, as ModuleAnalyzer reads it (NodesAnalyzeModule.cpp): its names and attributes, in order.
enum ModuleDeclaration {
    case importDeclaration(
        type: ImportType,
        moduleName: JSC.JSParseIdentifier,
        specifiers: [(importedName: JSC.JSParseIdentifier, localName: JSC.JSParseIdentifier)],
        attributes: [(key: JSC.JSParseIdentifier, value: JSC.JSParseIdentifier)]
    )
    case exportAllDeclaration(
        moduleName: JSC.JSParseIdentifier,
        attributes: [(key: JSC.JSParseIdentifier, value: JSC.JSParseIdentifier)]
    )
    case exportDefaultDeclaration(localName: JSC.JSParseIdentifier)
    case exportLocalDeclaration
    case exportNamedDeclaration(
        specifiers: [(localName: JSC.JSParseIdentifier, exportedName: JSC.JSParseIdentifier)],
        moduleName: JSC.JSParseIdentifier?,
        attributes: [(key: JSC.JSParseIdentifier, value: JSC.JSParseIdentifier)]
    )
}

extension ParsedRootSwift {
    /// `ModuleProgramNode::analyzeModule`: calls `body` for each of the module's declarations, in order, until it
    /// returns false. The module's variable environments and `ModuleScopeData` are C++ state the analyzer reads
    /// through `scope.varDeclarations`, `scope.lexicalVariables` and `moduleScopeData`.
    func forEachModuleDeclaration(_ body: (ModuleDeclaration) -> Bool) -> Bool {
        let declarations = withArena { arena in
            var declarations: [ModuleDeclaration] = []
            _ = arena.analyzeModule(scope) { _, statement in
                declarations.append(Self.moduleDeclaration(statement.kind, arena))
                return true
            }
            return declarations
        }
        return declarations.allSatisfy(body)
    }

    /// The root's variable environments, which the module analyzer reads after the walk.
    var rootEnvironments: (varDeclarations: VariableEnvironmentHandle, lexicalVariables: VariableEnvironmentHandle) {
        (scope.varDeclarations, scope.lexicalVariables)
    }

    var moduleScopeData: ModuleScopeDataHandle? {
        guard case .moduleProgram(let module) = scope.kind else { return nil }
        return module.moduleScopeData
    }

    private static func moduleDeclaration(_ kind: StatementKind, _ arena: borrowing ASTArena) -> ModuleDeclaration {
        switch kind {
        case .importDeclaration(let declaration):
            return .importDeclaration(
                type: declaration.type,
                moduleName: moduleName(declaration.moduleName, arena),
                specifiers: importSpecifiers(declaration.specifiers, arena),
                attributes: attributes(declaration.attributes, arena)
            )
        case .exportAllDeclaration(let declaration):
            return .exportAllDeclaration(
                moduleName: moduleName(declaration.moduleName, arena),
                attributes: attributes(declaration.attributes, arena)
            )
        case .exportDefaultDeclaration(let declaration):
            return .exportDefaultDeclaration(localName: declaration.localName)
        case .exportLocalDeclaration:
            return .exportLocalDeclaration
        case .exportNamedDeclaration(let declaration):
            return .exportNamedDeclaration(
                specifiers: exportSpecifiers(declaration.specifiers, arena),
                moduleName: declaration.moduleName.map { moduleName($0, arena) },
                attributes: attributes(declaration.attributes, arena)
            )
        default:
            preconditionFailure("a module's top-level statements are module declarations")
        }
    }

    private static func items(_ list: ModuleItemList, _ arena: borrowing ASTArena) -> [ModuleItemNode.Kind] {
        var kinds: [ModuleItemNode.Kind] = []
        var next = list.head
        while let id = next {
            let item = arena[id]
            kinds.append(item.kind)
            next = item.next
        }
        return kinds
    }

    private static func moduleName(_ id: ModuleItemID, _ arena: borrowing ASTArena) -> JSC.JSParseIdentifier {
        guard case .moduleName(let name) = arena[id].kind else {
            preconditionFailure("not a module name")
        }
        return name
    }

    private static func importSpecifiers(
        _ list: ModuleItemList,
        _ arena: borrowing ASTArena
    ) -> [(importedName: JSC.JSParseIdentifier, localName: JSC.JSParseIdentifier)] {
        items(list, arena)
            .map { kind in
                guard case .importSpecifier(let imported, let local) = kind else {
                    preconditionFailure("not an import specifier")
                }
                return (imported, local)
            }
    }

    private static func exportSpecifiers(
        _ list: ModuleItemList,
        _ arena: borrowing ASTArena
    ) -> [(localName: JSC.JSParseIdentifier, exportedName: JSC.JSParseIdentifier)] {
        items(list, arena)
            .map { kind in
                guard case .exportSpecifier(let local, let exported) = kind else {
                    preconditionFailure("not an export specifier")
                }
                return (local, exported)
            }
    }

    private static func attributes(
        _ list: ModuleItemList,
        _ arena: borrowing ASTArena
    ) -> [(key: JSC.JSParseIdentifier, value: JSC.JSParseIdentifier)] {
        items(list, arena)
            .map { kind in
                guard case .importAttribute(let key, let value) = kind else {
                    preconditionFailure("not an import attribute")
                }
                return (key, value)
            }
    }
}

/// `ModuleAnalyzer::analyze`'s walk over a module's declarations (ModuleAnalyzer.cpp): reports each declaration's
/// import and export entries to the sink, in order, and then the root's environments. False when a declaration's import
/// attributes fail, with the sink holding the error.
@_expose(Cxx)
func jscAnalyzeModule(_ index: UInt32, _ sink: inout JSC.JSModuleAnalysisSink) -> Bool {
    let root = ParsedRootSwift.root(for: JSC.ParsedRootHandle(index: index))
    guard let moduleScopeData = root.moduleScopeData else {
        preconditionFailure("the module analyzer reads a module's parsed root")
    }
    let analyzed = root.forEachModuleDeclaration { declaration in
        switch declaration {
        case .importDeclaration(let type, let moduleName, let specifiers, let attributes):
            for attribute in attributes {
                sink.appendAttribute(attribute.key, attribute.value)
            }
            guard sink.importDeclaration(moduleName, type == .deferred) else {
                return false
            }
            for specifier in specifiers {
                sink.importSpecifier(specifier.importedName, specifier.localName)
            }
        case .exportAllDeclaration(let moduleName, let attributes):
            for attribute in attributes {
                sink.appendAttribute(attribute.key, attribute.value)
            }
            return sink.exportAllDeclaration(moduleName)
        case .exportDefaultDeclaration, .exportLocalDeclaration:
            break
        case .exportNamedDeclaration(let specifiers, let moduleName, let attributes):
            guard let moduleName else {
                return true
            }
            for attribute in attributes {
                sink.appendAttribute(attribute.key, attribute.value)
            }
            guard sink.exportNamedDeclaration(moduleName) else {
                return false
            }
            for specifier in specifiers {
                sink.exportSpecifier(specifier.localName, specifier.exportedName)
            }
        }
        return true
    }
    guard analyzed else {
        return false
    }
    let environments = root.rootEnvironments
    sink.setRootEnvironments(
        environments.varDeclarations.index,
        environments.lexicalVariables.index,
        moduleScopeData.index
    )
    return true
}
