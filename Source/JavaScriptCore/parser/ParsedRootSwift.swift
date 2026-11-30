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

/// A parse's tree, as the table of roots holds it: its arena and its root's scope node, in a cell of the table at its
/// handle's index.
///
/// A reader (the generate entry, the module analyzer) reads the tree in its cell under the cell's lock, so the table's
/// lock is held only to find the cell, never while a reader runs, and no two readers share the arena.
enum ParsedRootSwift {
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
/// A slot keeps its cell when its root is released, and the cell keeps the root's arena, emptied in place, when it is
/// one of the few free cells that keep one (`ParsedRootSlots.freeCellsKeepingArenas`). The next parse to reserve the
/// slot takes that arena and gives it back to the same cell with its root (`install`): a run of small parses
/// allocates no cell and no arena buffer, and moves an arena only into its builder and back.
private final class ParsedRootCell: Sendable {
    let state = Mutex(ParsedRootCellState())
}

/// A cell's root, and the scratch the generators of its roots use in place (`withRootAndGeneratorScratch`).
///
/// A live cell holds an arena and a scope node; a free cell no scope node, and an emptied arena or none; a reserved
/// cell neither, its arena being in the builder of the parse that reserved it.
private struct ParsedRootCellState: ~Copyable, Sendable {
    var arena: ASTArena? = nil
    var scope: ScopeNode? = nil
    var generatorScratch = GeneratorScratch()

    /// The body of `withRootAndGeneratorScratch`, run under the cell's lock.
    mutating func lend<Result>(
        _ body: (inout ASTArena, ScopeNode, inout GeneratorScratch) -> Result
    ) -> sending Result {
        guard let scope, arena != nil else {
            preconditionFailure("a parsed root is read after it is released")
        }
        // Unwrapped in place, so that the arena is read where it lies rather than moved out of the cell and back.
        // swift-format-ignore: NeverForceUnwrap
        let result = body(&arena!, scope, &generatorScratch)
        if generatorScratch.retainedBytes <= ParsedRootSwift.maximumSpareGeneratorScratchBytes {
            generatorScratch.removeAll()
        } else {
            generatorScratch = GeneratorScratch()
        }
        return result
    }

    /// The arena a free cell keeps, or a new one, for the parse that reserved its slot.
    ///
    /// This is the first of the two moves of a parse's arena; `install` makes the second, back into the cell.
    mutating func takeArena() -> ASTArena {
        precondition(scope == nil, "a free slot's cell holds no root")
        switch arena.take() {
        case .some(let kept):
            return kept
        case .none:
            return ASTArena()
        }
    }

    /// Empties the cell of its root, keeping the arena emptied in place when `keepingArena` and it is no larger than
    /// a cell keeps, and freeing it otherwise.
    mutating func release(keepingArena: Bool) {
        precondition(scope != nil, "a parsed root is released once")
        scope = nil
        // Emptied through an inout unwrap, in the cell, not read out of it.
        // swift-format-ignore: NeverForceUnwrap
        if !keepingArena || !Self.emptyForReuse(&arena!) {
            arena = nil
        }
    }

    /// Empties a released arena for the next parse and returns true, or returns false when it is larger than a cell
    /// keeps.
    private static func emptyForReuse(_ arena: inout ASTArena) -> Bool {
        guard arena.reservedBytes <= ParsedRootSwift.maximumSpareArenaBytes else {
            return false
        }
        arena.removeAll(sourceLength: 0)
        return true
    }
}

/// The live roots, by `ParsedRootHandle` index (0 is no root).
///
/// A slot has no cell at index 0 and a cell at every other index. A slot's generation counts its releases, so that a
/// handle names one parse's root only; a slot whose generation would wrap is retired, not reused.
private struct ParsedRootSlots: ~Copyable {
    var roots: [ParsedRootCell?] = []
    var generations: [UInt32] = []
    var freeIndices: [UInt32] = []
    /// Whether a free slot's cell was given its released root's arena to keep, by index.
    var keepsArena: [Bool] = []
    /// How many free cells keep an arena: at most `maximumSpareArenaCount`, so that what stays allocated between
    /// parses does not grow with the number of cells.
    var freeCellsKeepingArenas = 0
    /// A finished parse's builder scratch, emptied, for the next parse.
    var spareScratch: ASTBuilder.Scratch? = nil
    /// A finished parse's parser stacks and lexer buffers, emptied, for the next parse.
    var spareParserBuffers: ParserBuffers? = nil

    /// Room for the roots a process usually holds at once, so that the first parses do not grow the table one by one.
    init() {
        roots.reserveCapacity(64)
        freeIndices.reserveCapacity(64)
        generations.reserveCapacity(64)
        keepsArena.reserveCapacity(64)
        roots.append(nil)
        generations.append(0)
        keepsArena.append(false)
    }

    /// A slot for a parse: a free one, or a new one with a new cell (the one place a cell is allocated).
    mutating func reserveSlot() -> (index: UInt32, cell: ParsedRootCell) {
        let index: UInt32
        if let free = freeIndices.popLast() {
            index = free
            if keepsArena[Int(index)] {
                keepsArena[Int(index)] = false
                freeCellsKeepingArenas -= 1
            }
        } else {
            index = UInt32(roots.count)
            roots.append(ParsedRootCell())
            generations.append(1)
            keepsArena.append(false)
        }
        guard let cell = roots[Int(index)] else {
            preconditionFailure("a slot keeps its cell")
        }
        return (index, cell)
    }

    /// Whether the cell of a slot being freed is to keep its arena, counted at once, under the lock that decides it,
    /// so that releases on two threads do not both take the last place.
    mutating func claimArenaKeeping() -> Bool {
        guard freeCellsKeepingArenas < ParsedRootSwift.maximumSpareArenaCount else {
            return false
        }
        freeCellsKeepingArenas += 1
        return true
    }

    /// Gives a slot back to the free list, marked as keeping the arena `claimArenaKeeping` counted for it.
    mutating func freeSlot(_ index: UInt32, keepingArena: Bool) {
        precondition(generations[Int(index)] != 0, "a retired slot is not reused")
        freeIndices.append(index)
        keepsArena[Int(index)] = keepingArena
    }
}

private let liveRoots = Mutex(ParsedRootSlots())

extension ParsedRootSwift {
    /// A parse adds its root, into the cell of the slot `reserveParse` reserved for it: the handle goes to the C++
    /// ParsedRoot, whose destructor makes the one release.
    ///
    /// The builder's scratch goes to the table's spares under the table's lock; the root goes into its cell after the
    /// lock is given up: no reader holds the handle before this returns it.
    fileprivate static func install(
        _ arena: consuming ASTArena,
        _ scope: ScopeNode,
        slot: UInt32,
        sparing scratch: consuming ASTBuilder.Scratch,
        _ parserBuffers: consuming ParserBuffers
    ) -> JSC.ParsedRootHandle {
        var spare = Self.spare(scratch)
        var spareParser = Self.spare(parserBuffers)
        let (handle, cell) = liveRoots.withLock { table in
            if table.spareScratch == nil {
                swap(&table.spareScratch, &spare)
            }
            if table.spareParserBuffers == nil {
                swap(&table.spareParserBuffers, &spareParser)
            }
            let handle = JSC.ParsedRootHandle(index: slot, generation: table.generations[Int(slot)])
            return (handle, table.roots[Int(slot)])
        }
        guard let cell else {
            preconditionFailure("a slot keeps its cell")
        }
        var pending = Optional(arena)
        cell.state.withLock { state in
            precondition(state.scope == nil && state.arena == nil, "a reserved slot's cell is empty")
            state.arena = pending.take()
            state.scope = scope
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

    /// Lends the arena and the scope node of the root a handle names to `body`, in its cell and under the cell's lock
    /// for the length of the call: the table's lock is not held while `body` runs, and one reader at a time reads a
    /// root.
    static func withRoot<Result>(
        _ handle: JSC.ParsedRootHandle,
        _ body: (inout ASTArena, ScopeNode) -> Result
    ) -> Result {
        let rootCell = cell(handle)
        return rootCell.state.withLock { state in
            guard let scope = state.scope, state.arena != nil else {
                preconditionFailure("a parsed root is read after it is released")
            }
            // Unwrapped in place, so that the arena is read where it lies rather than moved out of the cell and back.
            // swift-format-ignore: NeverForceUnwrap
            return body(&state.arena!, scope)
        }
    }

    /// The one release of the root a handle names (`jscReleaseParsedRoot`, ParserEntry.swift).
    ///
    /// The cell keeps the arena, emptied in place, when fewer than `maximumSpareArenaCount` free cells keep one, and
    /// frees it otherwise; the slot is free for the next parse only once its cell is emptied, under the cell's lock. A
    /// slot whose generation wrapped is retired, its cell emptied of its arena too.
    static func release(_ handle: JSC.ParsedRootHandle) {
        precondition(handle.index != 0)
        let (cell, retired, keepingArena) = liveRoots.withLock { table in
            let index = Int(handle.index)
            precondition(table.generations[index] == handle.generation, "a parsed root is released once")
            table.generations[index] &+= 1
            let retired = table.generations[index] == 0
            return (table.roots[index], retired, !retired && table.claimArenaKeeping())
        }
        guard let cell else {
            preconditionFailure("a parsed root is released once")
        }
        cell.state.withLock { state in
            state.release(keepingArena: keepingArena)
        }
        if !retired {
            liveRoots.withLock { table in
                table.freeSlot(handle.index, keepingArena: keepingArena)
            }
        }
    }

    // MARK: Spare arenas

    // The C++ ParserArena allocates one pool per parse and frees it with the tree; a Swift arena allocates a buffer per
    // node family it uses, so a run of small parses (a function compiled at its first call, a failing eval) would pay
    // a dozen allocations and frees each. A few free cells keep their released roots' arenas, emptied, for the next
    // parses to reserve their slots.

    /// How many free cells keep an arena, and the largest arena or builder scratch kept: what stays allocated between
    /// parses is at most three times this size, and `jscReleaseSpareParseArenas` frees it.
    static let maximumSpareArenaCount = 2
    static let maximumSpareArenaBytes = 1 << 20

    /// The buffers for a parse of `sourceLength` characters: a slot for its root, the arena its cell keeps, emptied
    /// (or a new one), and the kept builder scratch and parser buffers, taken under the table's lock.
    static func reserveParse(sourceLength: Int) -> ParseBuffers {
        var scratch: ASTBuilder.Scratch? = nil
        var parserBuffers: ParserBuffers? = nil
        let (slot, cell) = liveRoots.withLock { table in
            swap(&table.spareScratch, &scratch)
            swap(&table.spareParserBuffers, &parserBuffers)
            return table.reserveSlot()
        }
        var buffers = ParseBuffers(
            arena: cell.state.withLock { $0.takeArena() },
            scratch: scratch.take() ?? ASTBuilder.Scratch(),
            parser: parserBuffers.take() ?? ParserBuffers(),
            slot: slot
        )
        buffers.arena.removeAll(sourceLength: sourceLength)
        return buffers
    }

    /// A failed parse's end: its arena goes back to the cell of the slot it reserved, emptied (or is freed, as
    /// `release` does), and the slot to the free list; its builder scratch and parser buffers go to the table's spares.
    static func recycle(
        _ arena: consuming ASTArena,
        _ scratch: consuming ASTBuilder.Scratch,
        _ parserBuffers: consuming ParserBuffers,
        slot: UInt32
    ) {
        let fits = arena.reservedBytes <= maximumSpareArenaBytes
        var spare = Self.spare(scratch)
        var spareParser = Self.spare(parserBuffers)
        let (cell, keepingArena) = liveRoots.withLock { table in
            if table.spareScratch == nil {
                swap(&table.spareScratch, &spare)
            }
            if table.spareParserBuffers == nil {
                swap(&table.spareParserBuffers, &spareParser)
            }
            return (table.roots[Int(slot)], fits && table.claimArenaKeeping())
        }
        guard let cell else {
            preconditionFailure("a slot keeps its cell")
        }
        if keepingArena {
            var pending = Optional(arena)
            cell.state.withLock { state in
                precondition(state.scope == nil && state.arena == nil, "a reserved slot's cell is empty")
                state.arena = pending.take()
                // swift-format-ignore: NeverForceUnwrap
                state.arena!.removeAll(sourceLength: 0)
            }
        }
        liveRoots.withLock { table in
            table.freeSlot(slot, keepingArena: keepingArena)
        }
    }

    /// A parser's buffers emptied for the table, or nil (freed here) when they are larger than the table keeps.
    private static func spare(_ buffers: consuming ParserBuffers) -> ParserBuffers? {
        guard buffers.reservedBytes <= maximumSpareArenaBytes else {
            return nil
        }
        buffers.removeAll()
        return buffers
    }

    /// A builder scratch emptied for the table, or nil (freed here) when it is larger than the table keeps.
    private static func spare(_ scratch: consuming ASTBuilder.Scratch) -> ASTBuilder.Scratch? {
        guard scratch.reservedBytes <= maximumSpareArenaBytes else {
            return nil
        }
        scratch.removeAll()
        return scratch
    }

    /// Frees the arenas free cells keep, the kept scratch and every cell's generator scratch
    /// (`jscReleaseSpareParseArenas`, ParserEntry.swift).
    ///
    /// A cell's lock is taken after the table's is given up: a generator holds its cell's lock and takes no other.
    static func releaseSpareArenas() {
        var scratch: ASTBuilder.Scratch? = nil
        var parserBuffers: ParserBuffers? = nil
        let cells = liveRoots.withLock { table in
            swap(&table.spareScratch, &scratch)
            swap(&table.spareParserBuffers, &parserBuffers)
            // The free cells stay counted as keeping arenas until the next parses reserve them, so that releases
            // meanwhile keep no new ones.
            return table.roots
        }
        // Freed here, after the table's lock is given up.
        scratch = nil
        parserBuffers = nil
        for cell in cells {
            cell?.state
                .withLock { state in
                    // A free cell's arena; a live cell's is its root's, and a reserved cell's is in its builder.
                    if state.scope == nil {
                        state.arena = nil
                    }
                    state.generatorScratch = GeneratorScratch()
                }
        }
    }

    // MARK: The generator scratch

    // A generator's tables of plain values (GeneratorScratch) are allocated per table it touches; a root's cell keeps
    // the last generator's, emptied, for the next generator of a root in that cell, as a free cell keeps an arena for
    // the next parse. It is lent to the generator in place with the root, under the cell's lock, so it is never moved.

    /// The largest scratch a cell keeps: a generator of a larger function frees its own.
    static let maximumSpareGeneratorScratchBytes = 1 << 18

    /// Lends the arena and scope node of the root a handle names and its cell's generator scratch to `body`, as
    /// `withRoot` lends the root; the scratch is emptied after `body`, or freed when it is larger than a cell keeps.
    static func withRootAndGeneratorScratch<Result>(
        _ handle: JSC.ParsedRootHandle,
        _ body: (inout ASTArena, ScopeNode, inout GeneratorScratch) -> Result
    ) -> Result {
        let rootCell = cell(handle)
        return rootCell.state.withLock { state in
            state.lend(body)
        }
    }
}

// MARK: Making the root

/// What a parse's builder starts from (`ParsedRootSwift.reserveParse`) and gives up at its end.
struct ParseBuffers: ~Copyable {
    var arena: ASTArena
    var scratch: ASTBuilder.Scratch
    var parser = ParserBuffers()
    /// The slot reserved for the parse's root, whose cell the arena came from.
    let slot: UInt32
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
        sparing parserBuffers: consuming ParserBuffers,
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
        result.rootHandle = ParsedRootSwift.install(
            arena,
            scope,
            slot: buffers.slot,
            sparing: buffers.scratch,
            parserBuffers
        )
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
    static func analyzeModule(
        _ arena: borrowing ASTArena,
        _ scope: ScopeNode,
        _ sink: inout JSC.JSModuleAnalysisSink
    ) -> Bool {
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
