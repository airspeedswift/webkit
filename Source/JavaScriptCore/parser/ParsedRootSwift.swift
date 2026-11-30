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

/// A parse's tree: its arena and its root's scope node.
///
/// It lives in a cell of the table of roots, at its handle's index, and a reader (the generate entry, the module
/// analyzer) reads it in its cell under the cell's lock, so the table's lock is held only to find the cell, never
/// while a reader runs, and no two readers share the arena.
struct ParsedRootSwift: ~Copyable, Sendable {
    var arena: ASTArena
    let scope: ScopeNode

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

/// A live root's place: the table's slot holds the cell, and a reader reads the root where it lies, under the cell's
/// own lock, so that a read moves neither the arena nor the scope node out of the table and back.
///
/// A slot keeps its cell, empty, when its root is released, and the next root to take the slot goes into that cell:
/// a run of small parses (a failing eval, a function compiled at its first call) allocates no cell.
private final class ParsedRootCell: Sendable {
    let root = Mutex<ParsedRootSwift?>(nil)
}

/// The live roots, by `ParsedRootHandle` index (0 is no root).
///
/// A slot has no cell at index 0 and an empty cell at a free index. A slot's generation counts its releases, so that a
/// handle names one parse's root only; a slot whose generation would wrap is retired, not reused.
private struct ParsedRootSlots: ~Copyable {
    var roots: [ParsedRootCell?] = []
    var generations: [UInt32] = []
    var freeIndices: [UInt32] = []
    /// Released parses' arenas, emptied, that the next parses take instead of allocating their buffers.
    var spareArenas = UniqueArray<ASTArena>()
    /// The last generator's tables, emptied, that the next generator swaps with its own empty ones instead of
    /// allocating them, and whether a generator holds them (the slot then holds that generator's empty tables).
    var spareGeneratorScratch = GeneratorScratch()
    var spareGeneratorScratchTaken = false
    /// A finished parse's builder scratch, emptied, for the next parse.
    var spareScratch: ASTBuilder.Scratch? = nil

    /// Room for the roots a process usually holds at once, so that the first parses do not grow the table one by one.
    init() {
        roots.reserveCapacity(64)
        freeIndices.reserveCapacity(64)
        generations.reserveCapacity(64)
        roots.append(nil)
        generations.append(0)
        spareArenas.reserveCapacity(ParsedRootSwift.maximumSpareArenaCount)
    }
}

private let liveRoots = Mutex(ParsedRootSlots())

extension ParsedRootSwift {
    /// A parse adds its root: the handle goes to the C++ ParsedRoot, whose destructor makes the one release.
    ///
    /// The builder's scratch goes to the table's spares under the same lock. The root goes into its slot's cell after
    /// the lock is given up: no reader holds the handle before this returns it.
    fileprivate static func install(
        _ root: consuming ParsedRootSwift,
        sparing scratch: consuming ASTBuilder.Scratch
    ) -> JSC.ParsedRootHandle {
        var spare = Self.spare(scratch)
        let (handle, cell) = liveRoots.withLock { table in
            if table.spareScratch == nil {
                swap(&table.spareScratch, &spare)
            }
            var handle = JSC.ParsedRootHandle()
            if let index = table.freeIndices.popLast() {
                handle.index = index
            } else {
                // The table grows: the one place a cell is allocated.
                handle.index = UInt32(table.roots.count)
                table.roots.append(ParsedRootCell())
                table.generations.append(1)
            }
            handle.generation = table.generations[Int(handle.index)]
            guard let cell = table.roots[Int(handle.index)] else {
                preconditionFailure("a free slot keeps its cell")
            }
            return (handle, cell)
        }
        var pending = Optional(root)
        cell.root.withLock { slot in
            precondition(slot == nil, "a free slot's cell is empty")
            swap(&slot, &pending)
        }
        return handle
    }

    /// The cell of the root a handle names; the root stays live until the handle is released.
    private static func cell(_ handle: JSC.ParsedRootHandle) -> ParsedRootCell {
        let cell = liveRoots.withLock { table in
            let generation = table.generations[Int(handle.index)]
            precondition(generation == handle.generation, "a parsed root is read after it is released")
            return table.roots[Int(handle.index)]
        }
        guard let cell else {
            preconditionFailure("a parsed root is read after it is released")
        }
        return cell
    }

    /// Lends the root a handle names to `body`, in its cell and under the cell's lock for the length of the call: the
    /// table's lock is not held while `body` runs, and one reader at a time reads a root.
    static func withRoot<Result>(
        _ handle: JSC.ParsedRootHandle,
        _ body: (inout ParsedRootSwift) -> Result
    ) -> Result {
        let rootCell = cell(handle)
        return rootCell.root.withLock { root in
            precondition(root != nil, "a parsed root is read after it is released")
            // Unwrapped in place, so that the root is read where it lies rather than moved out of the cell and back.
            // swift-format-ignore: NeverForceUnwrap
            return body(&root!)
        }
    }

    /// The one release of the root a handle names (`jscReleaseParsedRoot`, ParserEntry.swift).
    ///
    /// The slot keeps its cell, emptied; the slot is free for the next root only once the cell is empty, under the
    /// lock that keeps the arena. The arena is freed after the table's lock is given up.
    static func release(_ handle: JSC.ParsedRootHandle) {
        precondition(handle.index != 0)
        let cell = liveRoots.withLock { table in
            let index = Int(handle.index)
            precondition(table.generations[index] == handle.generation, "a parsed root is released once")
            table.generations[index] &+= 1
            return table.roots[index]
        }
        guard let root = cell?.root.withLock({ $0.take() }) else {
            preconditionFailure("a parsed root is released once")
        }
        recycle(root.arena, freeing: handle.index)
    }

    // MARK: Spare arenas

    // The C++ ParserArena allocates one pool per parse and frees it with the tree; a Swift arena allocates a buffer per
    // node family it uses, so a run of small parses (a function compiled at its first call, a failing eval) would pay
    // a dozen allocations and frees each. The table keeps a few released arenas, emptied, for the next parses.

    /// How many released arenas the table keeps, and the largest arena or builder scratch it keeps: what stays
    /// allocated between parses is at most three times this size, and `jscReleaseSpareParseArenas` frees it.
    static let maximumSpareArenaCount = 2
    static let maximumSpareArenaBytes = 1 << 20

    /// The buffers for a parse of `sourceLength` characters: a released arena, emptied, when the table holds one,
    /// and the kept builder scratch, both taken under one lock.
    static func reserveParse(sourceLength: Int) -> ParseBuffers {
        var arena: ASTArena? = nil
        var scratch: ASTBuilder.Scratch? = nil
        liveRoots.withLock { table in
            if !table.spareArenas.isEmpty {
                arena = table.spareArenas.removeLast()
            }
            swap(&table.spareScratch, &scratch)
        }
        let reservedArena: ASTArena
        if var spare = arena.take() {
            spare.removeAll(sourceLength: sourceLength)
            reservedArena = spare
        } else {
            reservedArena = ASTArena(sourceLength: sourceLength)
        }
        guard let reservedScratch = scratch.take() else {
            return ParseBuffers(arena: reservedArena, scratch: ASTBuilder.Scratch())
        }
        return ParseBuffers(arena: reservedArena, scratch: reservedScratch)
    }

    /// Keeps a released parse's arena for a later parse, or frees it, after the table's lock is given up, when the
    /// table holds enough or the arena is larger than it keeps; and gives the released root's slot back to the free
    /// list under the same lock, unless its generation wrapped.
    private static func recycle(_ arena: consuming ASTArena, freeing index: UInt32) {
        var slot: ASTArena? = nil
        if arena.reservedBytes <= maximumSpareArenaBytes {
            slot = Optional(arena)
        }
        liveRoots.withLock { table in
            if table.generations[Int(index)] != 0 {
                table.freeIndices.append(index)
            }
            if table.spareArenas.count < maximumSpareArenaCount, let arena = slot.take() {
                table.spareArenas.append(arena)
            }
        }
    }

    /// A failed parse's `recycle`: its builder scratch is kept too, under the same lock.
    static func recycle(_ arena: consuming ASTArena, _ scratch: consuming ASTBuilder.Scratch) {
        var slot: ASTArena? = nil
        if arena.reservedBytes <= maximumSpareArenaBytes {
            slot = Optional(arena)
        }
        var spare = Self.spare(scratch)
        liveRoots.withLock { table in
            if table.spareArenas.count < maximumSpareArenaCount, let arena = slot.take() {
                table.spareArenas.append(arena)
            }
            if table.spareScratch == nil {
                swap(&table.spareScratch, &spare)
            }
        }
    }

    /// A builder scratch emptied for the table, or nil (freed here) when it is larger than the table keeps.
    private static func spare(_ scratch: consuming ASTBuilder.Scratch) -> ASTBuilder.Scratch? {
        guard scratch.reservedBytes <= maximumSpareArenaBytes else {
            return nil
        }
        scratch.removeAll()
        return scratch
    }

    /// Frees the kept arenas, builder scratch and generator scratch (`jscReleaseSpareParseArenas`, ParserEntry.swift).
    static func releaseSpareArenas() {
        var spares = UniqueArray<ASTArena>()
        var scratch: ASTBuilder.Scratch? = nil
        var generatorScratch = GeneratorScratch()
        liveRoots.withLock { table in
            swap(&table.spareArenas, &spares)
            swap(&table.spareScratch, &scratch)
            if !table.spareGeneratorScratchTaken {
                swap(&table.spareGeneratorScratch, &generatorScratch)
            }
        }
        // Freed here, after the table's lock is given up.
        spares.removeAll()
        scratch = nil
        generatorScratch = GeneratorScratch()
    }

    // MARK: Spare generator scratch

    // A generator's tables of plain values (GeneratorScratch) are allocated per table it touches; the table keeps one
    // generator's, emptied, for the next generator, as it keeps arenas for the next parses. A generator swaps its
    // own empty scratch (no allocation) with the kept one in place, and back at its end. Generators that run at once
    // (on other threads, for other VMs) take it in turn; one that finds it taken grows its own.

    /// The largest scratch the table keeps: a generator of a larger function frees its own.
    static let maximumSpareGeneratorScratchBytes = 1 << 18

    /// Swaps a generator's empty `scratch` with the kept one, unless another generator holds it.
    static func takeGeneratorScratch(into scratch: inout GeneratorScratch) {
        liveRoots.withLock { table in
            if !table.spareGeneratorScratchTaken {
                swap(&table.spareGeneratorScratch, &scratch)
                table.spareGeneratorScratchTaken = true
            }
        }
    }

    /// Keeps a generator's `scratch`, emptied, for the next generator.
    ///
    /// It is swapped with the empty one the slot holds while a generator has the kept one, and `scratch` is then
    /// that empty one. It stays (and its owner frees it) when
    /// the slot holds a scratch already or the scratch is larger than the table keeps.
    static func recycleGeneratorScratch(_ scratch: inout GeneratorScratch) {
        let keep = scratch.retainedBytes <= maximumSpareGeneratorScratchBytes
        if keep {
            scratch.removeAll()
        }
        liveRoots.withLock { table in
            if table.spareGeneratorScratchTaken {
                if keep {
                    swap(&table.spareGeneratorScratch, &scratch)
                }
                table.spareGeneratorScratchTaken = false
            }
        }
    }
}

// MARK: Making the root

/// What a parse's builder starts from (`ParsedRootSwift.reserveParse`) and gives up at its end.
struct ParseBuffers: ~Copyable {
    var arena: ASTArena
    var scratch: ASTBuilder.Scratch
}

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
    /// root's scope node and takes the arena, which the builder gives up.
    ///
    /// What the C++ `ParsedRoot` is made from goes in `result`: the handle, the values its readers read and the
    /// function metadata of a program that is one function expression or declaration (BuiltinExecutables, the Function
    /// constructor).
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
        let buffers = builder.takeBuffers()
        let arena = buffers.arena
        if let function = ParsedRootSwift.singleFunctionExpression(arena, scope) {
            result.singleFunctionExpression = .init(function.index)
        }
        if let function = ParsedRootSwift.singleFunctionDeclaration(arena, scope) {
            result.singleFunctionDeclaration = .init(function.index)
        }
        let root = ParsedRootSwift(arena: arena, scope: scope)
        result.rootHandle = ParsedRootSwift.install(root, sparing: buffers.scratch)
    }

    /// The root scope's function declarations, as the facade's table has them: the parsed root's storage takes the
    /// first `count` entries it was given (`adoptRootScope` registers them).
    private mutating func adoptRootFunctionStack(
        _ facade: inout JSC.JSParseFacade,
        count: UInt32
    ) -> FunctionStackRange {
        arena.makeFunctionStack(count: count) {
            FunctionMetadataHandle(index: facade.adoptRootFunction($0))
        }
    }
}

// MARK: The module root

extension ParsedRootSwift {
    /// The walk of `ModuleProgramNode::analyzeModule` and `ModuleAnalyzer::analyze` (ModuleAnalyzer.cpp): reports
    /// each of the module's declarations to the sink, in order, straight from the arena's lists, then the root's
    /// environments.
    ///
    /// False when a declaration's import attributes fail, with the sink holding the error. The module's variable
    /// environments and `ModuleScopeData` are C++ state the sink reads through the indices it is given.
    func analyzeModule(_ sink: inout JSC.JSModuleAnalysisSink) -> Bool {
        guard case .moduleProgram(let module) = scope.kind else {
            preconditionFailure("the module analyzer reads a module's parsed root")
        }
        let analyzed = arena.analyzeModule(scope) { _, statement in
            Self.analyze(statement.kind, arena, &sink)
        }
        guard analyzed else {
            return false
        }
        sink.setRootEnvironments(scope.varDeclarations.index, scope.lexicalVariables.index, module.moduleScopeData.index)
        return true
    }

    // @cxx-comment: ImportDeclarationNode::analyzeModule and its siblings.
    private static func analyze(
        _ kind: StatementKind,
        _ arena: borrowing ASTArena,
        _ sink: inout JSC.JSModuleAnalysisSink
    ) -> Bool {
        switch kind {
        case .importDeclaration(let declaration):
            appendAttributes(declaration.attributes, arena, &sink)
            guard sink.importDeclaration(moduleName(declaration.moduleName, arena), declaration.type == .deferred) else {
                return false
            }
            forEachItem(declaration.specifiers, arena) { kind in
                guard case .importSpecifier(let imported, let local) = kind else {
                    preconditionFailure("not an import specifier")
                }
                sink.importSpecifier(imported, local)
            }
        case .exportAllDeclaration(let declaration):
            appendAttributes(declaration.attributes, arena, &sink)
            return sink.exportAllDeclaration(moduleName(declaration.moduleName, arena))
        case .exportDefaultDeclaration, .exportLocalDeclaration:
            break
        case .exportNamedDeclaration(let declaration):
            guard let moduleName = declaration.moduleName.map({ moduleName($0, arena) }) else {
                return true
            }
            appendAttributes(declaration.attributes, arena, &sink)
            guard sink.exportNamedDeclaration(moduleName) else {
                return false
            }
            forEachItem(declaration.specifiers, arena) { kind in
                guard case .exportSpecifier(let local, let exported) = kind else {
                    preconditionFailure("not an export specifier")
                }
                sink.exportSpecifier(local, exported)
            }
        default:
            preconditionFailure("a module's top-level statements are module declarations")
        }
        return true
    }

    private static func forEachItem(
        _ list: ModuleItemList,
        _ arena: borrowing ASTArena,
        _ body: (ModuleItemNode.Kind) -> Void
    ) {
        var next = list.head
        while let id = next {
            let item = arena[id]
            body(item.kind)
            next = item.next
        }
    }

    private static func moduleName(_ id: ModuleItemID, _ arena: borrowing ASTArena) -> JSC.JSParseIdentifier {
        guard case .moduleName(let name) = arena[id].kind else {
            preconditionFailure("not a module name")
        }
        return name
    }

    private static func appendAttributes(
        _ list: ModuleItemList,
        _ arena: borrowing ASTArena,
        _ sink: inout JSC.JSModuleAnalysisSink
    ) {
        forEachItem(list, arena) { kind in
            guard case .importAttribute(let key, let value) = kind else {
                preconditionFailure("not an import attribute")
            }
            sink.appendAttribute(key, value)
        }
    }
}
