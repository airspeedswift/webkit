// Copyright (C) 1999-2000 Harri Porten (porten@kde.org)
// Copyright (C) 2001 Peter Kelly (pmk@post.com)
// Copyright (C) 2003-2025 Apple Inc. All rights reserved.
// Copyright (C) 2007 Cameron Zwarich (cwzwarich@uwaterloo.ca)
// Copyright (C) 2007 Maks Orlovich
// Copyright (C) 2007 Eric Seidel <eric@webkit.org>
// Copyright (C) 2026 Apple Inc. All rights reserved.
//
// This library is free software; you can redistribute it and/or
// modify it under the terms of the GNU Library General Public
// License as published by the Free Software Foundation; either
// version 2 of the License, or (at your option) any later version.
//
// This library is distributed in the hope that it will be useful,
// but WITHOUT ANY WARRANTY; without even the implied warranty of
// MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the GNU
// Library General Public License for more details.
//
// You should have received a copy of the GNU Library General Public License
// along with this library; see the file COPYING.LIB.  If not, write to
// the Free Software Foundation, Inc., 51 Franklin Street, Fifth Floor,
// Boston, MA 02110-1301, USA.

internal import JSCSwiftBoundary

// The nodes of one parse. Every node is a value in its family's buffer and refers to other nodes by index, so a node
// cannot outlive the parse or be read as another family's node, and the tree is freed buffer by buffer, without a
// walk, however deep it is. A child that may be absent is an optional index.

/// A node index: the position of the node in its family's buffer.
protocol ASTNodeID: Hashable, Sendable {
    // A factory, not an init requirement, which an imported C++ type could meet with its zero-filling init().
    static func atIndex(_ index: UInt32) -> Self
    var index: UInt32 { get }
}

/// The index of a node of type `Node`: one type per family, so an index cannot be read from another family's buffer.
struct ASTNodeIndex<Node>: ASTNodeID {
    let index: UInt32
    static func atIndex(_ index: UInt32) -> Self { Self(index: index) }
}

/// A `StatementNode`.
typealias StmtID = ASTNodeIndex<StatementNode>

/// A `DestructuringPatternNode`.
typealias PatternID = ASTNodeIndex<DestructuringPatternNode>

/// A `SourceElements` list.
typealias SourceElementsID = ASTNodeIndex<SourceElements>

/// A `PropertyNode`: a property of an object literal or an element of a class.
typealias ClassElementID = ASTNodeIndex<PropertyNode>

/// A `ModuleNameNode`, `ImportSpecifierNode` or `ExportSpecifierNode`.
typealias ModuleItemID = ASTNodeIndex<ModuleItemNode>

/// An `ElementNode`: one element of an array literal and the elisions before it.
typealias ElementID = ASTNodeIndex<ElementNode>

/// A cell of a `TemplateStringListNode` or a `TemplateExpressionListNode`.
typealias ExpressionListID = ASTNodeIndex<ExpressionListNode>

/// A `ClassExprNode`, which a `classExpr` expression names rather than holds: it is the largest expression payload by
/// far and one of the rarest, so held inline it would set every expression's size.
typealias ClassExprID = ASTNodeIndex<ClassExprNode>

/// A `FunctionMetadataNode`, which stays in C++: its index in the parsed root's function metadata table
/// (`ParsedRootStorage::functionMetadata`).
struct FunctionMetadataHandle: Hashable, Sendable {
    let index: UInt32
}

/// A `VariableEnvironment` a node holds: its index in the parsed root's environment table
/// (`ParsedRootStorage::environment`).
struct VariableEnvironmentHandle: Hashable, Sendable {
    let index: UInt32
}

/// What every node holds: where it starts and ends in the source.
protocol ASTNode {
    var position: JSC.JSTextPosition { get set }
    var endOffset: Int32 { get set }
}

extension ASTNode {
    var startOffset: Int32 {
        get { position.offset }
        set { position.offset = newValue }
    }
}

extension JSC.JSTextPosition {
    init(_ location: JSC.JSTokenLocation) {
        self.init(Int32(bitPattern: location.startOffset))
    }
}

/// What a statement, a module item and a scope node hold: where it starts and ends in the source.
struct NodeHeader: ASTNode {
    var position: JSC.JSTextPosition
    var endOffset: Int32 = -1
    var needsDebugHook = false

    init(location: JSC.JSTokenLocation) {
        position = JSC.JSTextPosition(location)
    }

    mutating func setNeedsDebugHook() { needsDebugHook = true }
}

/// Where a node that can throw reports the exception: the divot and the range around it.
struct ThrowableExpressionData {
    private(set) var divot = JSC.JSTextPosition()
    private(set) var divotStart = JSC.JSTextPosition()
    private(set) var divotEnd = JSC.JSTextPosition()

    init() {}

    init(divot: JSC.JSTextPosition, divotStart: JSC.JSTextPosition, divotEnd: JSC.JSTextPosition) {
        self.divot = divot
        self.divotStart = divotStart
        self.divotEnd = divotEnd
        checkConsistency()
    }

    mutating func setExceptionSourceCode(
        divot: JSC.JSTextPosition,
        divotStart: JSC.JSTextPosition,
        divotEnd: JSC.JSTextPosition
    ) {
        self.divot = divot
        self.divotStart = divotStart
        self.divotEnd = divotEnd
        checkConsistency()
    }

    func checkConsistency() {
        assert(divot.offset >= divotStart.offset)
        assert(divotEnd.offset >= divot.offset)
    }
}

/// A node with a lexical scope: its lexically declared variables and the functions declared in it.
struct VariableEnvironmentNode {
    var lexicalVariables: VariableEnvironmentHandle
    var functionStack = FunctionStackRange()
}

enum AssignmentContext: UInt8 {
    case declarationStatement
    case constDeclarationStatement
    case usingDeclarationStatement
    case awaitUsingDeclarationStatement
    case assignmentExpression
}

/// The nodes of one family, in the order they were made.
///
/// A node holds no reference (`BitwiseCopyable`), so reading or making one copies its bytes, growing the buffer is a
/// move of its bytes, and freeing the buffer visits no node: a node kind that held an array or a class would make every
/// read of every family a call to the type's copy and destroy witnesses. The buffer has one owner (`UniqueArray`), so
/// an append is a capacity test and a store, with no shared-storage check and no object header to allocate.
///
/// How much room the family reserves is a constant of its `Rule`, and the source length it is worked out from is the
/// arena's, passed to `append`, so the buffer is its nodes' storage and count alone, and an arena moved by value moves
/// nothing else.
struct ASTNodeBuffer<ID: ASTNodeID, Node: BitwiseCopyable, Rule: ASTNodeReservationRule>: ~Copyable {
    private var nodes = UniqueArray<Node>()

    init() {}

    var count: Int { nodes.count }

    /// The bytes the buffer holds room for, which a reused arena keeps.
    // The size of storage already allocated, so it cannot overflow.
    var reservedBytes: Int { nodes.capacity &* MemoryLayout<Node>.stride }

    /// Empties the buffer for another parse, keeping its room: the nodes hold no reference, so nothing is visited.
    mutating func removeAll() {
        nodes.removeAll()
    }

    /// Inlined into the creator that makes the node, so the node is written into its slot rather than built on the
    /// stack and copied by a call; only growing is a call.
    ///
    /// The node is stored through the buffer's output span, which traps rather than grows when full, because
    /// `UniqueArray.append` inlines its own reallocation (an allocation, a move and a free): that path never runs
    /// after `grow(sourceLength:)`, yet it made every creator save and restore all the callee-saved registers.
    ///
    /// `sourceLength` is the arena's (`ASTArena.sourceLength`), read only when the buffer is full.
    @inline(always)
    mutating func append(_ node: Node, sourceLength: Int) -> ID {
        let id = ID.atIndex(UInt32(nodes.count))
        if nodes.freeCapacity == 0 {
            grow(sourceLength: sourceLength)
        }
        nodes.edit { $0.append(node) }
        return id
    }

    /// The first node reserves the family's first reservation for the source; a buffer that fills it grows to the whole
    /// estimate where its family says so and that is more than twice its room, and otherwise doubles, so a large parse
    /// copies its nodes a few times, not once per half again.
    ///
    /// A family whose estimate is zero starts with room for one node, as `UniqueArray.append` would give it.
    @inline(never)
    private mutating func grow(sourceLength: Int) {
        let reservation = Rule.reservation
        let initialCapacity = reservation.initialCapacity(sourceLength: sourceLength)
        let target =
            nodes.capacity < initialCapacity ? initialCapacity : reservation.estimatedCapacity(sourceLength: sourceLength)
        nodes.reserveCapacity(max(target, 2 * nodes.capacity, 1))
    }

    subscript(id: ID) -> Node {
        @inline(always)
        get { nodes[Int(id.index)] }
    }

    @inline(always)
    mutating func modify<Result, Failure: Error>(
        _ id: ID,
        _ body: (inout Node) throws(Failure) -> Result
    ) throws(Failure) -> Result {
        try body(&nodes[Int(id.index)])
    }
}

extension ASTNodeBuffer: Sendable where Node: Sendable {}

/// How many nodes of one family a parse of a source reserves room for: one per `charactersPerNode` characters, at least
/// `minimum`.
struct ASTNodeReservation {
    var charactersPerNode: Int
    var minimum: Int
    /// The most the first node reserves room for, so a family the parse makes many of does not grow by doubling from
    /// one node, and a family the parse never makes allocates nothing.
    var maximumInitialCapacity: Int
    /// Whether a buffer that fills its first reservation grows to the whole estimate when that is more than twice its
    /// room, rather than doubling.
    ///
    /// A parse whose first reservation was capped below its estimate then copies its nodes once more, not once per
    /// doubling.
    var growsToEstimate: Bool

    /// A family of nodes that most sources make few of: none for a source too short to hold one by its estimate, and a
    /// first reservation that stops at the estimate for `ASTArena.maximumEstimatedSourceLength` characters, past which
    /// it grows once to the whole estimate, or doubles where `growsToEstimate` is false.
    static func capped(charactersPerNode: Int, growsToEstimate: Bool = true) -> ASTNodeReservation {
        ASTNodeReservation(
            charactersPerNode: charactersPerNode,
            minimum: 0,
            maximumInitialCapacity: ASTArena.maximumEstimatedSourceLength / charactersPerNode,
            growsToEstimate: growsToEstimate
        )
    }

    /// A family that every source makes: at least `minimum` nodes, with no cap.
    static func uncapped(charactersPerNode: Int, minimum: Int) -> ASTNodeReservation {
        ASTNodeReservation(
            charactersPerNode: charactersPerNode,
            minimum: minimum,
            maximumInitialCapacity: .max,
            growsToEstimate: false
        )
    }

    enum Statements: ASTNodeReservationRule {
        static var reservation: ASTNodeReservation { .uncapped(charactersPerNode: 24, minimum: 8) }
    }

    enum Patterns: ASTNodeReservationRule {
        static var reservation: ASTNodeReservation { .uncapped(charactersPerNode: 64, minimum: 4) }
    }

    enum SourceElements: ASTNodeReservationRule {
        static var reservation: ASTNodeReservation { .uncapped(charactersPerNode: 40, minimum: 4) }
    }

    enum ClassElements: ASTNodeReservationRule {
        static var reservation: ASTNodeReservation { .uncapped(charactersPerNode: 128, minimum: 4) }
    }

    enum ModuleItems: ASTNodeReservationRule {
        static var reservation: ASTNodeReservation { .uncapped(charactersPerNode: 128, minimum: 4) }
    }

    enum Elements: ASTNodeReservationRule {
        static var reservation: ASTNodeReservation { .uncapped(charactersPerNode: 64, minimum: 4) }
    }

    enum ExpressionLists: ASTNodeReservationRule {
        static var reservation: ASTNodeReservation { .uncapped(charactersPerNode: 32, minimum: 4) }
    }

    enum ClassExpressions: ASTNodeReservationRule {
        static var reservation: ASTNodeReservation { .capped(charactersPerNode: 2048) }
    }

    func estimate(sourceLength: Int) -> Int { max(sourceLength / charactersPerNode, minimum) }

    func initialCapacity(sourceLength: Int) -> Int {
        min(estimate(sourceLength: sourceLength), maximumInitialCapacity)
    }

    func estimatedCapacity(sourceLength: Int) -> Int {
        growsToEstimate ? estimate(sourceLength: sourceLength) : 0
    }
}

/// A family's reservation, a constant of a caseless type (`ASTNodeReservation.Statements`, ...) that its buffer is
/// generic over, so no buffer stores it.
protocol ASTNodeReservationRule {
    static var reservation: ASTNodeReservation { get }
}

// MARK: Expression slabs

// Each kind of expression is stored in the slab of its payload's type: a slot of the node's header and its payload, so
// that a node takes the room its kind needs rather than the largest kind's. Kinds whose payloads have one type share a
// slab, and the handle's kind tells them apart.

/// What every expression's node holds beside its payload: where it starts and ends, its result type and its flags.
struct ExprHeader: ASTNode, BitwiseCopyable {
    var position: JSC.JSTextPosition
    var endOffset: Int32 = -1
    let resultDescriptor: JSC.ResultType
    var flags: ExprFlags = []
}

extension ExprHeader {
    /// The header of a node made at `location`, of result type `resultType`.
    init(_ location: JSC.JSTokenLocation, resultType: JSC.ResultType = .unknownType()) {
        self.init(position: JSC.JSTextPosition(location), resultDescriptor: resultType)
    }

    var isOptionalChainBase: Bool { flags.contains(.optionalChainBase) }
    // Parentheses are otherwise transparent here, but `(x) = f` must not name f "x" the way
    // `x = f` does: the spec's IsIdentifierRef is false for a parenthesized operand.
    var isParenthesized: Bool { flags.contains(.parenthesized) }
}

/// An expression's node in its slab: its header and its payload.
struct ExprSlot<Payload: BitwiseCopyable>: BitwiseCopyable {
    var header: ExprHeader
    var payload: Payload
}

extension ExprSlot: Sendable where Payload: Sendable {}

/// The payload of the kinds that hold none (`null`, `this`, `super`, `newTarget`).
struct EmptyExprPayload: BitwiseCopyable {}

/// The payload of `callFunctionCallDot` and `applyFunctionCallDot`.
struct CallApplyDotNode: BitwiseCopyable {
    let call: FunctionCallDotNode
    let distanceToInnermostCallOrApply: UInt16
}

/// An expression whose index in its slab is past the arena's `primaryLimit`, which an overflow handle names by its
/// ordinal in the arena's overflow table.
struct ExprOverflowEntry {
    let kind: ExprKind
    let slotIndex: UInt32
}

/// The expression slabs' reservations, one per density: one node per `charactersPerNode` characters, none for a source
/// too short to hold one, a first reservation that stops at the estimate for
/// `ASTArena.maximumInitialExpressionSourceLength` characters (the source length the one expression buffer's first
/// reservation covered), and past it one growth to the estimate.
enum ExprSlabRule {
    static func reservation(charactersPerNode: Int) -> ASTNodeReservation {
        ASTNodeReservation(
            charactersPerNode: charactersPerNode,
            minimum: 0,
            maximumInitialCapacity: ASTArena.maximumInitialExpressionSourceLength / charactersPerNode,
            growsToEstimate: true
        )
    }

    enum Per10: ASTNodeReservationRule {
        static var reservation: ASTNodeReservation { ExprSlabRule.reservation(charactersPerNode: 10) }
    }

    enum Per20: ASTNodeReservationRule {
        static var reservation: ASTNodeReservation { ExprSlabRule.reservation(charactersPerNode: 20) }
    }

    enum Per30: ASTNodeReservationRule {
        static var reservation: ASTNodeReservation { ExprSlabRule.reservation(charactersPerNode: 30) }
    }

    enum Per40: ASTNodeReservationRule {
        static var reservation: ASTNodeReservation { ExprSlabRule.reservation(charactersPerNode: 40) }
    }

    enum Per50: ASTNodeReservationRule {
        static var reservation: ASTNodeReservation { ExprSlabRule.reservation(charactersPerNode: 50) }
    }

    enum Per100: ASTNodeReservationRule {
        static var reservation: ASTNodeReservation { ExprSlabRule.reservation(charactersPerNode: 100) }
    }

    enum Per200: ASTNodeReservationRule {
        static var reservation: ASTNodeReservation { ExprSlabRule.reservation(charactersPerNode: 200) }
    }

    enum Per1024: ASTNodeReservationRule {
        static var reservation: ASTNodeReservation { ExprSlabRule.reservation(charactersPerNode: 1024) }
    }
}

/// Every node of one parse.
///
/// The parse makes it, the bytecode generator reads it, and it is freed when the parsed root
/// is released.
struct ASTArena: ~Copyable {
    private(set) var emptyPayloads = ASTNodeBuffer<
        ASTNodeIndex<ExprSlot<EmptyExprPayload>>, ExprSlot<EmptyExprPayload>, ExprSlabRule.Per1024
    >()
    private(set) var booleans = ASTNodeBuffer<ASTNodeIndex<ExprSlot<Bool>>, ExprSlot<Bool>, ExprSlabRule.Per1024>()
    private(set) var numbers = ASTNodeBuffer<ASTNodeIndex<ExprSlot<NumberNode>>, ExprSlot<NumberNode>, ExprSlabRule.Per50>()
    private(set) var identifiers = ASTNodeBuffer<
        ASTNodeIndex<ExprSlot<JSC.JSParseIdentifier>>, ExprSlot<JSC.JSParseIdentifier>, ExprSlabRule.Per40
    >()
    private(set) var bigInts = ASTNodeBuffer<ASTNodeIndex<ExprSlot<BigIntNode>>, ExprSlot<BigIntNode>, ExprSlabRule.Per1024>()
    private(set) var templateStrings = ASTNodeBuffer<
        ASTNodeIndex<ExprSlot<TemplateStringNode>>, ExprSlot<TemplateStringNode>, ExprSlabRule.Per1024
    >()
    private(set) var templateLiterals = ASTNodeBuffer<
        ASTNodeIndex<ExprSlot<TemplateLiteralNode>>, ExprSlot<TemplateLiteralNode>, ExprSlabRule.Per1024
    >()
    private(set) var taggedTemplates = ASTNodeBuffer<
        ASTNodeIndex<ExprSlot<TaggedTemplateNode>>, ExprSlot<TaggedTemplateNode>, ExprSlabRule.Per1024
    >()
    private(set) var regExps = ASTNodeBuffer<ASTNodeIndex<ExprSlot<RegExpNode>>, ExprSlot<RegExpNode>, ExprSlabRule.Per1024>()
    private(set) var imports = ASTNodeBuffer<ASTNodeIndex<ExprSlot<ImportNode>>, ExprSlot<ImportNode>, ExprSlabRule.Per1024>()
    private(set) var optionalExpressions = ASTNodeBuffer<ASTNodeIndex<ExprSlot<ExprID?>>, ExprSlot<ExprID?>, ExprSlabRule.Per200>()
    private(set) var resolves = ASTNodeBuffer<ASTNodeIndex<ExprSlot<ResolveNode>>, ExprSlot<ResolveNode>, ExprSlabRule.Per10>()
    private(set) var arrays = ASTNodeBuffer<ASTNodeIndex<ExprSlot<ArrayNode>>, ExprSlot<ArrayNode>, ExprSlabRule.Per1024>()
    private(set) var propertyLists = ASTNodeBuffer<
        ASTNodeIndex<ExprSlot<PropertyListNode>>, ExprSlot<PropertyListNode>, ExprSlabRule.Per100
    >()
    private(set) var bracketAccessors = ASTNodeBuffer<
        ASTNodeIndex<ExprSlot<BracketAccessorNode>>, ExprSlot<BracketAccessorNode>, ExprSlabRule.Per1024
    >()
    private(set) var dotAccessors = ASTNodeBuffer<ASTNodeIndex<ExprSlot<DotAccessorNode>>, ExprSlot<DotAccessorNode>, ExprSlabRule.Per20>()
    private(set) var spreads = ASTNodeBuffer<
        ASTNodeIndex<ExprSlot<SpreadExpressionNode>>, ExprSlot<SpreadExpressionNode>, ExprSlabRule.Per1024
    >()
    private(set) var argumentLists = ASTNodeBuffer<
        ASTNodeIndex<ExprSlot<ArgumentListNode>>, ExprSlot<ArgumentListNode>, ExprSlabRule.Per30
    >()
    private(set) var news = ASTNodeBuffer<ASTNodeIndex<ExprSlot<NewExprNode>>, ExprSlot<NewExprNode>, ExprSlabRule.Per1024>()
    private(set) var evalFunctionCalls = ASTNodeBuffer<
        ASTNodeIndex<ExprSlot<EvalFunctionCallNode>>, ExprSlot<EvalFunctionCallNode>, ExprSlabRule.Per1024
    >()
    private(set) var functionCallValues = ASTNodeBuffer<
        ASTNodeIndex<ExprSlot<FunctionCallValueNode>>, ExprSlot<FunctionCallValueNode>, ExprSlabRule.Per100
    >()
    private(set) var staticBlockFunctionCalls = ASTNodeBuffer<
        ASTNodeIndex<ExprSlot<StaticBlockFunctionCallNode>>, ExprSlot<StaticBlockFunctionCallNode>, ExprSlabRule.Per1024
    >()
    private(set) var functionCallResolves = ASTNodeBuffer<
        ASTNodeIndex<ExprSlot<FunctionCallResolveNode>>, ExprSlot<FunctionCallResolveNode>, ExprSlabRule.Per100
    >()
    private(set) var functionCallBrackets = ASTNodeBuffer<
        ASTNodeIndex<ExprSlot<FunctionCallBracketNode>>, ExprSlot<FunctionCallBracketNode>, ExprSlabRule.Per1024
    >()
    private(set) var functionCallDots = ASTNodeBuffer<
        ASTNodeIndex<ExprSlot<FunctionCallDotNode>>, ExprSlot<FunctionCallDotNode>, ExprSlabRule.Per50
    >()
    private(set) var callApplyDots = ASTNodeBuffer<
        ASTNodeIndex<ExprSlot<CallApplyDotNode>>, ExprSlot<CallApplyDotNode>, ExprSlabRule.Per1024
    >()
    private(set) var bytecodeIntrinsics = ASTNodeBuffer<
        ASTNodeIndex<ExprSlot<BytecodeIntrinsicNode>>, ExprSlot<BytecodeIntrinsicNode>, ExprSlabRule.Per1024
    >()
    private(set) var deleteResolves = ASTNodeBuffer<
        ASTNodeIndex<ExprSlot<DeleteResolveNode>>, ExprSlot<DeleteResolveNode>, ExprSlabRule.Per1024
    >()
    private(set) var deleteBrackets = ASTNodeBuffer<
        ASTNodeIndex<ExprSlot<DeleteBracketNode>>, ExprSlot<DeleteBracketNode>, ExprSlabRule.Per1024
    >()
    private(set) var deleteDots = ASTNodeBuffer<ASTNodeIndex<ExprSlot<DeleteDotNode>>, ExprSlot<DeleteDotNode>, ExprSlabRule.Per1024>()
    private(set) var operands = ASTNodeBuffer<ASTNodeIndex<ExprSlot<ExprID>>, ExprSlot<ExprID>, ExprSlabRule.Per1024>()
    private(set) var typeOfResolves = ASTNodeBuffer<
        ASTNodeIndex<ExprSlot<TypeOfResolveNode>>, ExprSlot<TypeOfResolveNode>, ExprSlabRule.Per1024
    >()
    private(set) var prefixes = ASTNodeBuffer<ASTNodeIndex<ExprSlot<PrefixNode>>, ExprSlot<PrefixNode>, ExprSlabRule.Per1024>()
    private(set) var unaryOps = ASTNodeBuffer<ASTNodeIndex<ExprSlot<UnaryOpNode>>, ExprSlot<UnaryOpNode>, ExprSlabRule.Per200>()
    private(set) var binaryOps = ASTNodeBuffer<ASTNodeIndex<ExprSlot<BinaryOpNode>>, ExprSlot<BinaryOpNode>, ExprSlabRule.Per100>()
    private(set) var throwableBinaryOps = ASTNodeBuffer<
        ASTNodeIndex<ExprSlot<ThrowableBinaryOpNode>>, ExprSlot<ThrowableBinaryOpNode>, ExprSlabRule.Per1024
    >()
    private(set) var logicalOps = ASTNodeBuffer<ASTNodeIndex<ExprSlot<LogicalOpNode>>, ExprSlot<LogicalOpNode>, ExprSlabRule.Per100>()
    private(set) var coalesces = ASTNodeBuffer<ASTNodeIndex<ExprSlot<CoalesceNode>>, ExprSlot<CoalesceNode>, ExprSlabRule.Per1024>()
    private(set) var optionalChains = ASTNodeBuffer<
        ASTNodeIndex<ExprSlot<OptionalChainNode>>, ExprSlot<OptionalChainNode>, ExprSlabRule.Per1024
    >()
    private(set) var conditionals = ASTNodeBuffer<ASTNodeIndex<ExprSlot<ConditionalNode>>, ExprSlot<ConditionalNode>, ExprSlabRule.Per100>()
    private(set) var readModifyResolves = ASTNodeBuffer<
        ASTNodeIndex<ExprSlot<ReadModifyResolveNode>>, ExprSlot<ReadModifyResolveNode>, ExprSlabRule.Per1024
    >()
    private(set) var assignResolves = ASTNodeBuffer<
        ASTNodeIndex<ExprSlot<AssignResolveNode>>, ExprSlot<AssignResolveNode>, ExprSlabRule.Per100
    >()
    private(set) var readModifyBrackets = ASTNodeBuffer<
        ASTNodeIndex<ExprSlot<ReadModifyBracketNode>>, ExprSlot<ReadModifyBracketNode>, ExprSlabRule.Per1024
    >()
    private(set) var assignBrackets = ASTNodeBuffer<
        ASTNodeIndex<ExprSlot<AssignBracketNode>>, ExprSlot<AssignBracketNode>, ExprSlabRule.Per1024
    >()
    private(set) var assignDots = ASTNodeBuffer<ASTNodeIndex<ExprSlot<AssignDotNode>>, ExprSlot<AssignDotNode>, ExprSlabRule.Per1024>()
    private(set) var readModifyDots = ASTNodeBuffer<
        ASTNodeIndex<ExprSlot<ReadModifyDotNode>>, ExprSlot<ReadModifyDotNode>, ExprSlabRule.Per1024
    >()
    private(set) var assignErrors = ASTNodeBuffer<
        ASTNodeIndex<ExprSlot<AssignErrorNode>>, ExprSlot<AssignErrorNode>, ExprSlabRule.Per1024
    >()
    private(set) var commas = ASTNodeBuffer<ASTNodeIndex<ExprSlot<CommaNode>>, ExprSlot<CommaNode>, ExprSlabRule.Per100>()
    private(set) var functionExpressions = ASTNodeBuffer<
        ASTNodeIndex<ExprSlot<BaseFuncExprNode>>, ExprSlot<BaseFuncExprNode>, ExprSlabRule.Per200
    >()
    private(set) var yields = ASTNodeBuffer<ASTNodeIndex<ExprSlot<YieldExprNode>>, ExprSlot<YieldExprNode>, ExprSlabRule.Per1024>()
    private(set) var awaits = ASTNodeBuffer<ASTNodeIndex<ExprSlot<AwaitExprNode>>, ExprSlot<AwaitExprNode>, ExprSlabRule.Per1024>()
    private(set) var classExpressionHandles = ASTNodeBuffer<
        ASTNodeIndex<ExprSlot<ClassExprID>>, ExprSlot<ClassExprID>, ExprSlabRule.Per1024
    >()
    private(set) var destructuringAssignments = ASTNodeBuffer<
        ASTNodeIndex<ExprSlot<DestructuringAssignmentNode>>, ExprSlot<DestructuringAssignmentNode>, ExprSlabRule.Per1024
    >()
    /// The slabs the parse made a node in, a bit each (in the order of the slabs above), so that emptying the arena
    /// visits only those.
    private(set) var usedSlabs: UInt64 = 0
    /// The slabs that hold room, a bit each as in `usedSlabs`: those an earlier parse of the arena made a node in, which
    /// emptying keeps, so that `reservedBytes` visits only those and the ones in use.
    private var reservedSlabs: UInt64 = 0
    /// The kind and slot of each expression an overflow handle names, by the handle's ordinal.
    private(set) var overflow = UniqueArray<ExprOverflowEntry>()
    /// How many nodes of a slab get a primary handle; those past it get an overflow handle. `ExprID.indexMask` but for
    /// the arena's self-test, so the index `0xFF_FFFF` is never a primary handle's.
    let primaryLimit: Int
    private(set) var statements = ASTNodeBuffer<StmtID, StatementNode, ASTNodeReservation.Statements>()
    private(set) var patterns = ASTNodeBuffer<PatternID, DestructuringPatternNode, ASTNodeReservation.Patterns>()
    private(set) var sourceElements =
        ASTNodeBuffer<SourceElementsID, SourceElements, ASTNodeReservation.SourceElements>()
    private(set) var classElements = ASTNodeBuffer<ClassElementID, PropertyNode, ASTNodeReservation.ClassElements>()
    private(set) var moduleItems = ASTNodeBuffer<ModuleItemID, ModuleItemNode, ASTNodeReservation.ModuleItems>()
    private(set) var elements = ASTNodeBuffer<ElementID, ElementNode, ASTNodeReservation.Elements>()
    private(set) var expressionLists =
        ASTNodeBuffer<ExpressionListID, ExpressionListNode, ASTNodeReservation.ExpressionLists>()
    private(set) var classExpressions =
        ASTNodeBuffer<ClassExprID, ClassExprNode, ASTNodeReservation.ClassExpressions>()
    /// The lists statement nodes hold that are not nodes themselves: case clauses, parameters, specifier lists.
    var statementLists = StatementListBuffers()
    /// The length of the source the nodes are made for, from which a buffer works out its family's reservation when it
    /// grows: one store per parse, for every family.
    private(set) var sourceLength: Int
    /// Whether any expression in this parse was marked `.optionalChainBase`.
    var hasOptionalChainBase = false

    /// An arena for a parse of `sourceLength` characters, each family reserving room for the nodes such a source
    /// usually makes (one expression per three characters, one statement per 24, ...) when its first node is made,
    /// and at least a few, so a parse whose source is like most rarely grows a family: one per five held too few for
    /// dense code (template-heavy source grew its expressions twice, copying them each time).
    ///
    /// The room is address space: a large allocation's pages are touched only as nodes are written into them.
    ///
    /// `primaryLimit` is lower than `ExprID.indexMask` only for the self-test (`overflowRoundTripHolds`).
    init(sourceLength: Int = 0, primaryLimit: Int = Int(ExprID.indexMask)) {
        precondition(primaryLimit > 0 && primaryLimit <= Int(ExprID.indexMask))
        self.sourceLength = sourceLength
        self.primaryLimit = primaryLimit
    }

    /// Empties a released parse's arena for a parse of `sourceLength` characters, keeping the room its buffers hold
    /// (`ParsedRootSwift.reserveArena`): a family whose room the estimate exceeds grows to the estimate at its next node.
    ///
    /// The expressions' first reservation stops at `maximumInitialExpressionCapacity`, above which the estimate only
    /// overstates: a program of a few megabytes makes far fewer expressions than one per three characters. A parse that
    /// fills the capped reservation grows once to the whole estimate.
    ///
    /// The lists that most sources make few of (class expressions, case clauses, parameters, pattern entries) reserve
    /// nothing for a source too short to hold one by their estimate, and their first reservation stops at the estimate
    /// for `maximumEstimatedSourceLength` characters, past which they too grow once to the whole estimate, except the
    /// parameters, which double from there.
    ///
    /// Each family's reservation (`ASTNodeReservationRule`, a constant of its buffer's type) is worked out when its
    /// buffer grows, so emptying the arena empties the buffers, stores the length once, and works out none of them.
    ///
    /// Only the expression slabs the parse made a node in are emptied (`usedSlabs`), one set bit at a time: the others
    /// are empty already.
    mutating func removeAll(sourceLength: Int) {
        var used = usedSlabs
        while used != 0 {
            emptySlab(used.trailingZeroBitCount)
            used &= used &- 1
        }
        overflow.removeAll()
        reservedSlabs |= usedSlabs
        usedSlabs = 0
        hasOptionalChainBase = false
        statements.removeAll()
        patterns.removeAll()
        sourceElements.removeAll()
        classElements.removeAll()
        moduleItems.removeAll()
        elements.removeAll()
        expressionLists.removeAll()
        classExpressions.removeAll()
        statementLists.removeAll()
        self.sourceLength = sourceLength
    }

    /// Empties the expression slab of `usedSlabs` bit `bit`. `removeAll(sourceLength:)` is its one caller, which
    /// visits only the set bits, so it is inlined there.
    @inline(__always)
    private mutating func emptySlab(_ bit: Int) {
        switch bit {
        case 0: emptyPayloads.removeAll()
        case 1: booleans.removeAll()
        case 2: numbers.removeAll()
        case 3: identifiers.removeAll()
        case 4: bigInts.removeAll()
        case 5: templateStrings.removeAll()
        case 6: templateLiterals.removeAll()
        case 7: taggedTemplates.removeAll()
        case 8: regExps.removeAll()
        case 9: imports.removeAll()
        case 10: optionalExpressions.removeAll()
        case 11: resolves.removeAll()
        case 12: arrays.removeAll()
        case 13: propertyLists.removeAll()
        case 14: bracketAccessors.removeAll()
        case 15: dotAccessors.removeAll()
        case 16: spreads.removeAll()
        case 17: argumentLists.removeAll()
        case 18: news.removeAll()
        case 19: evalFunctionCalls.removeAll()
        case 20: functionCallValues.removeAll()
        case 21: staticBlockFunctionCalls.removeAll()
        case 22: functionCallResolves.removeAll()
        case 23: functionCallBrackets.removeAll()
        case 24: functionCallDots.removeAll()
        case 25: callApplyDots.removeAll()
        case 26: bytecodeIntrinsics.removeAll()
        case 27: deleteResolves.removeAll()
        case 28: deleteBrackets.removeAll()
        case 29: deleteDots.removeAll()
        case 30: operands.removeAll()
        case 31: typeOfResolves.removeAll()
        case 32: prefixes.removeAll()
        case 33: unaryOps.removeAll()
        case 34: binaryOps.removeAll()
        case 35: throwableBinaryOps.removeAll()
        case 36: logicalOps.removeAll()
        case 37: coalesces.removeAll()
        case 38: optionalChains.removeAll()
        case 39: conditionals.removeAll()
        case 40: readModifyResolves.removeAll()
        case 41: assignResolves.removeAll()
        case 42: readModifyBrackets.removeAll()
        case 43: assignBrackets.removeAll()
        case 44: assignDots.removeAll()
        case 45: readModifyDots.removeAll()
        case 46: assignErrors.removeAll()
        case 47: commas.removeAll()
        case 48: functionExpressions.removeAll()
        case 49: yields.removeAll()
        case 50: awaits.removeAll()
        case 51: classExpressionHandles.removeAll()
        case 52: destructuringAssignments.removeAll()
        default: preconditionFailure("not an expression slab")
        }
    }

    /// The bytes the expression slab of `usedSlabs` bit `bit` holds room for. `reservedBytes` is its one caller, which
    /// visits only the slabs that hold room, so it is inlined there.
    @inline(__always)
    private func slabReservedBytes(_ bit: Int) -> Int {
        switch bit {
        case 0: emptyPayloads.reservedBytes
        case 1: booleans.reservedBytes
        case 2: numbers.reservedBytes
        case 3: identifiers.reservedBytes
        case 4: bigInts.reservedBytes
        case 5: templateStrings.reservedBytes
        case 6: templateLiterals.reservedBytes
        case 7: taggedTemplates.reservedBytes
        case 8: regExps.reservedBytes
        case 9: imports.reservedBytes
        case 10: optionalExpressions.reservedBytes
        case 11: resolves.reservedBytes
        case 12: arrays.reservedBytes
        case 13: propertyLists.reservedBytes
        case 14: bracketAccessors.reservedBytes
        case 15: dotAccessors.reservedBytes
        case 16: spreads.reservedBytes
        case 17: argumentLists.reservedBytes
        case 18: news.reservedBytes
        case 19: evalFunctionCalls.reservedBytes
        case 20: functionCallValues.reservedBytes
        case 21: staticBlockFunctionCalls.reservedBytes
        case 22: functionCallResolves.reservedBytes
        case 23: functionCallBrackets.reservedBytes
        case 24: functionCallDots.reservedBytes
        case 25: callApplyDots.reservedBytes
        case 26: bytecodeIntrinsics.reservedBytes
        case 27: deleteResolves.reservedBytes
        case 28: deleteBrackets.reservedBytes
        case 29: deleteDots.reservedBytes
        case 30: operands.reservedBytes
        case 31: typeOfResolves.reservedBytes
        case 32: prefixes.reservedBytes
        case 33: unaryOps.reservedBytes
        case 34: binaryOps.reservedBytes
        case 35: throwableBinaryOps.reservedBytes
        case 36: logicalOps.reservedBytes
        case 37: coalesces.reservedBytes
        case 38: optionalChains.reservedBytes
        case 39: conditionals.reservedBytes
        case 40: readModifyResolves.reservedBytes
        case 41: assignResolves.reservedBytes
        case 42: readModifyBrackets.reservedBytes
        case 43: assignBrackets.reservedBytes
        case 44: assignDots.reservedBytes
        case 45: readModifyDots.reservedBytes
        case 46: assignErrors.reservedBytes
        case 47: commas.reservedBytes
        case 48: functionExpressions.reservedBytes
        case 49: yields.reservedBytes
        case 50: awaits.reservedBytes
        case 51: classExpressionHandles.reservedBytes
        case 52: destructuringAssignments.reservedBytes
        default: preconditionFailure("not an expression slab")
        }
    }

    /// The source length whose estimates the capped first reservations of the lists hold.
    ///
    /// It is 3 x 32,768, the expression cap it was once derived from, and is not tied to
    /// `maximumInitialExpressionCapacity`: that cap's 786,432 characters would let the lists reserve eight times more.
    static let maximumEstimatedSourceLength = 98_304

    /// The most expressions the first one reserves room for: 262,144 of 56 bytes, 14 MiB of address space, whose pages
    /// are touched only as nodes are written.
    ///
    /// It caps only sources of more than 786,432 characters, so the 1 MiB top-level sources of the parse benchmarks,
    /// which make at most about 140,000 expressions, never grow, as a reservation capped below their count would
    /// (copying the nodes at each doubling, every parse, since an arena that large is not kept). It holds the largest
    /// program the code-load benchmarks parse (24,106 expressions in 2.1 MB of minified source) without growing, where
    /// the uncapped estimate reserved 706,464.
    static let maximumInitialExpressionCapacity = 256 * 1024

    /// The source length whose estimate an expression slab's first reservation stops at: the length at which one
    /// expression per three characters reaches `maximumInitialExpressionCapacity`, the cap of the one buffer the slabs
    /// replace, so that a 1 MiB source still grows no slab.
    static let maximumInitialExpressionSourceLength = 3 * maximumInitialExpressionCapacity

    /// The bytes the arena's buffers hold room for: a sum of allocated sizes, which cannot overflow.
    var reservedBytes: Int {
        var bytes = 0
        var reserved = reservedSlabs | usedSlabs
        while reserved != 0 {
            bytes &+= slabReservedBytes(reserved.trailingZeroBitCount)
            reserved &= reserved &- 1
        }
        return bytes
            &+ overflow.capacity &* MemoryLayout<ExprOverflowEntry>.stride &+ statements.reservedBytes &+ patterns.reservedBytes
            &+ sourceElements.reservedBytes
            &+ classElements.reservedBytes &+ moduleItems.reservedBytes &+ elements.reservedBytes
            &+ expressionLists.reservedBytes &+ classExpressions.reservedBytes &+ statementLists.reservedBytes
    }

    // MARK: Expressions

    /// An expression's kind: its handle's, or for an overflow handle its entry's in the overflow table.
    func kind(of id: ExprID) -> ExprKind {
        id.isPrimary ? id.primaryKind : Self.overflowKind(overflow, id)
    }

    /// The index of an expression's slot in its kind's slab.
    func slotIndex(of id: ExprID) -> UInt32 {
        id.isPrimary ? id.index : Self.overflowSlotIndex(overflow, id)
    }

    // The overflow reads take the table, not the arena: a call that took the arena would make every inlined read of
    // an expression copy the whole arena to pass it, before testing whether the handle is primary.
    @inline(never)
    private static func overflowKind(_ overflow: borrowing UniqueArray<ExprOverflowEntry>, _ id: ExprID) -> ExprKind {
        overflow[id.overflowOrdinal].kind
    }

    @inline(never)
    private static func overflowSlotIndex(_ overflow: borrowing UniqueArray<ExprOverflowEntry>, _ id: ExprID) -> UInt32 {
        overflow[id.overflowOrdinal].slotIndex
    }

    /// The handle of the node just stored in a slot of a kind's slab.
    ///
    /// A slot past `primaryLimit` gets an overflow handle.
    private mutating func handle(_ kind: ExprKind, slot: UInt32) -> ExprID {
        guard Int(slot) < primaryLimit else { return makeOverflowHandle(kind, slot: slot) }
        return ExprID(kind: kind, index: slot)
    }

    @inline(never)
    private mutating func makeOverflowHandle(_ kind: ExprKind, slot: UInt32) -> ExprID {
        let ordinal = overflow.count
        precondition(ordinal < ExprID.overflowCapacity, "a parse makes fewer than 55 x 2^24 overflow expressions")
        overflow.append(ExprOverflowEntry(kind: kind, slotIndex: slot))
        return ExprID(overflowOrdinal: ordinal)
    }

    /// Fast check for `.optionalChainBase` that skips the 53-slab `header(of:in:)` switch when the parse has no optional chains.
    @inline(always)
    static func isOptionalChainBase(of id: ExprID, in arenaRef: Ref<ASTArena>) -> Bool {
        arenaRef.value.hasOptionalChainBase && header(of: id, in: arenaRef).isOptionalChainBase
    }

    /// Fast `resultDescriptor` query that avoids the 53-slab `header(of:in:)` switch for the 60+ expression kinds
    /// whose result type is always `.unknownType()` or fixed by `ExprKind`.
    @inline(always)
    static func resultDescriptor(of id: ExprID, in arenaRef: Ref<ASTArena>) -> JSC.ResultType {
        switch arenaRef.value.kind(of: id) {
        case .null: .nullType()
        case .boolean: .booleanType()
        case .string, .typeOfResolve, .typeOfValue: .stringType()
        case .bigInt: .bigIntType()
        case .number: arenaRef.value.number(id).header.resultDescriptor
        case .unaryOp: arenaRef.value.unaryOp(id).header.resultDescriptor
        case .binaryOp: arenaRef.value.binaryOp(id).header.resultDescriptor
        case .instanceOf, .in: arenaRef.value.throwableBinaryOp(id).header.resultDescriptor
        case .logicalOp: arenaRef.value.logicalOp(id).header.resultDescriptor
        case .coalesce: arenaRef.value.coalesce(id).header.resultDescriptor
        default: .unknownType()
        }
    }

    /// An expression's header: where it starts and ends, its result type and its flags.
    ///
    /// It takes a reference to the arena, not the arena: an out-of-line call that took the arena would copy it whole
    /// at every call site to pass it.
    static func header(of id: ExprID, in arenaRef: Ref<ASTArena>) -> ExprHeader {
        arenaRef.value.header(of: id)
    }

    /// Only `header(of:in:)` calls it, so that it is inlined there and the arena is read where it is.
    @inline(__always)
    private func header(of id: ExprID) -> ExprHeader {
        switch kind(of: id) {
        case .null, .this, .super, .newTarget: emptyPayload(id).header
        case .boolean: boolean(id).header
        case .number: number(id).header
        case .string, .privateIdentifier, .emptyVar, .emptyLet: identifier(id).header
        case .bigInt: bigInt(id).header
        case .templateString: templateString(id).header
        case .templateLiteral: templateLiteral(id).header
        case .taggedTemplate: taggedTemplate(id).header
        case .regExp: regExp(id).header
        case .import: importCall(id).header
        case .importMeta, .objectLiteral: optionalExpression(id).header
        case .resolve: resolve(id).header
        case .array: array(id).header
        case .propertyList: propertyList(id).header
        case .bracketAccessor: bracketAccessor(id).header
        case .dotAccessor: dotAccessor(id).header
        case .spread, .objectSpread: spread(id).header
        case .argumentList: argumentList(id).header
        case .new: newExpression(id).header
        case .evalFunctionCall: evalFunctionCall(id).header
        case .functionCallValue: functionCallValue(id).header
        case .staticBlockFunctionCall: staticBlockFunctionCall(id).header
        case .functionCallResolve: functionCallResolve(id).header
        case .functionCallBracket: functionCallBracket(id).header
        case .functionCallDot, .hasOwnPropertyFunctionCallDot, .reflectConstructFunctionCallDot: functionCallDot(id).header
        case .callFunctionCallDot, .applyFunctionCallDot: callApplyDot(id).header
        case .bytecodeIntrinsic: bytecodeIntrinsic(id).header
        case .deleteResolve: deleteResolve(id).header
        case .deleteBracket: deleteBracket(id).header
        case .deleteDot: deleteDot(id).header
        case .deleteValue, .void, .typeOfValue: operand(id).header
        case .typeOfResolve: typeOfResolve(id).header
        case .prefix, .postfix: prefix(id).header
        case .unaryOp: unaryOp(id).header
        case .binaryOp: binaryOp(id).header
        case .instanceOf, .in: throwableBinaryOp(id).header
        case .logicalOp: logicalOp(id).header
        case .coalesce: coalesce(id).header
        case .optionalChain: optionalChain(id).header
        case .conditional: conditional(id).header
        case .readModifyResolve, .shortCircuitReadModifyResolve: readModifyResolve(id).header
        case .assignResolve: assignResolve(id).header
        case .readModifyBracket, .shortCircuitReadModifyBracket: readModifyBracket(id).header
        case .assignBracket: assignBracket(id).header
        case .assignDot: assignDot(id).header
        case .readModifyDot, .shortCircuitReadModifyDot: readModifyDot(id).header
        case .assignError: assignError(id).header
        case .comma: comma(id).header
        case .funcExpr, .arrowFuncExpr, .methodDefinition: functionExpression(id).header
        case .yield: yieldExpression(id).header
        case .await: awaitExpression(id).header
        case .classExpr: classExpression(id).header
        case .destructuringAssignment: destructuringAssignment(id).header
        }
    }

    /// Runs `body` on an expression's header in its slot, and returns what it returns, so a caller that changes the
    /// header and reads it back dispatches on the kind once.
    @discardableResult
    mutating func modifyHeader<Result>(of id: ExprID, _ body: (inout ExprHeader) -> Result) -> Result {
        let index = slotIndex(of: id)
        switch kind(of: id) {
        case .null, .this, .super, .newTarget: return emptyPayloads.modify(ASTNodeIndex(index: index)) { body(&$0.header) }
        case .boolean: return booleans.modify(ASTNodeIndex(index: index)) { body(&$0.header) }
        case .number: return numbers.modify(ASTNodeIndex(index: index)) { body(&$0.header) }
        case .string, .privateIdentifier, .emptyVar, .emptyLet: return identifiers.modify(ASTNodeIndex(index: index)) { body(&$0.header) }
        case .bigInt: return bigInts.modify(ASTNodeIndex(index: index)) { body(&$0.header) }
        case .templateString: return templateStrings.modify(ASTNodeIndex(index: index)) { body(&$0.header) }
        case .templateLiteral: return templateLiterals.modify(ASTNodeIndex(index: index)) { body(&$0.header) }
        case .taggedTemplate: return taggedTemplates.modify(ASTNodeIndex(index: index)) { body(&$0.header) }
        case .regExp: return regExps.modify(ASTNodeIndex(index: index)) { body(&$0.header) }
        case .import: return imports.modify(ASTNodeIndex(index: index)) { body(&$0.header) }
        case .importMeta, .objectLiteral: return optionalExpressions.modify(ASTNodeIndex(index: index)) { body(&$0.header) }
        case .resolve: return resolves.modify(ASTNodeIndex(index: index)) { body(&$0.header) }
        case .array: return arrays.modify(ASTNodeIndex(index: index)) { body(&$0.header) }
        case .propertyList: return propertyLists.modify(ASTNodeIndex(index: index)) { body(&$0.header) }
        case .bracketAccessor: return bracketAccessors.modify(ASTNodeIndex(index: index)) { body(&$0.header) }
        case .dotAccessor: return dotAccessors.modify(ASTNodeIndex(index: index)) { body(&$0.header) }
        case .spread, .objectSpread: return spreads.modify(ASTNodeIndex(index: index)) { body(&$0.header) }
        case .argumentList: return argumentLists.modify(ASTNodeIndex(index: index)) { body(&$0.header) }
        case .new: return news.modify(ASTNodeIndex(index: index)) { body(&$0.header) }
        case .evalFunctionCall: return evalFunctionCalls.modify(ASTNodeIndex(index: index)) { body(&$0.header) }
        case .functionCallValue: return functionCallValues.modify(ASTNodeIndex(index: index)) { body(&$0.header) }
        case .staticBlockFunctionCall: return staticBlockFunctionCalls.modify(ASTNodeIndex(index: index)) { body(&$0.header) }
        case .functionCallResolve: return functionCallResolves.modify(ASTNodeIndex(index: index)) { body(&$0.header) }
        case .functionCallBracket: return functionCallBrackets.modify(ASTNodeIndex(index: index)) { body(&$0.header) }
        case .functionCallDot, .hasOwnPropertyFunctionCallDot, .reflectConstructFunctionCallDot:
            return functionCallDots.modify(ASTNodeIndex(index: index)) { body(&$0.header) }
        case .callFunctionCallDot, .applyFunctionCallDot: return callApplyDots.modify(ASTNodeIndex(index: index)) { body(&$0.header) }
        case .bytecodeIntrinsic: return bytecodeIntrinsics.modify(ASTNodeIndex(index: index)) { body(&$0.header) }
        case .deleteResolve: return deleteResolves.modify(ASTNodeIndex(index: index)) { body(&$0.header) }
        case .deleteBracket: return deleteBrackets.modify(ASTNodeIndex(index: index)) { body(&$0.header) }
        case .deleteDot: return deleteDots.modify(ASTNodeIndex(index: index)) { body(&$0.header) }
        case .deleteValue, .void, .typeOfValue: return operands.modify(ASTNodeIndex(index: index)) { body(&$0.header) }
        case .typeOfResolve: return typeOfResolves.modify(ASTNodeIndex(index: index)) { body(&$0.header) }
        case .prefix, .postfix: return prefixes.modify(ASTNodeIndex(index: index)) { body(&$0.header) }
        case .unaryOp: return unaryOps.modify(ASTNodeIndex(index: index)) { body(&$0.header) }
        case .binaryOp: return binaryOps.modify(ASTNodeIndex(index: index)) { body(&$0.header) }
        case .instanceOf, .in: return throwableBinaryOps.modify(ASTNodeIndex(index: index)) { body(&$0.header) }
        case .logicalOp: return logicalOps.modify(ASTNodeIndex(index: index)) { body(&$0.header) }
        case .coalesce: return coalesces.modify(ASTNodeIndex(index: index)) { body(&$0.header) }
        case .optionalChain: return optionalChains.modify(ASTNodeIndex(index: index)) { body(&$0.header) }
        case .conditional: return conditionals.modify(ASTNodeIndex(index: index)) { body(&$0.header) }
        case .readModifyResolve, .shortCircuitReadModifyResolve:
            return readModifyResolves.modify(ASTNodeIndex(index: index)) { body(&$0.header) }
        case .assignResolve: return assignResolves.modify(ASTNodeIndex(index: index)) { body(&$0.header) }
        case .readModifyBracket, .shortCircuitReadModifyBracket:
            return readModifyBrackets.modify(ASTNodeIndex(index: index)) { body(&$0.header) }
        case .assignBracket: return assignBrackets.modify(ASTNodeIndex(index: index)) { body(&$0.header) }
        case .assignDot: return assignDots.modify(ASTNodeIndex(index: index)) { body(&$0.header) }
        case .readModifyDot, .shortCircuitReadModifyDot: return readModifyDots.modify(ASTNodeIndex(index: index)) { body(&$0.header) }
        case .assignError: return assignErrors.modify(ASTNodeIndex(index: index)) { body(&$0.header) }
        case .comma: return commas.modify(ASTNodeIndex(index: index)) { body(&$0.header) }
        case .funcExpr, .arrowFuncExpr, .methodDefinition:
            return functionExpressions.modify(ASTNodeIndex(index: index)) { body(&$0.header) }
        case .yield: return yields.modify(ASTNodeIndex(index: index)) { body(&$0.header) }
        case .await: return awaits.modify(ASTNodeIndex(index: index)) { body(&$0.header) }
        case .classExpr: return classExpressionHandles.modify(ASTNodeIndex(index: index)) { body(&$0.header) }
        case .destructuringAssignment: return destructuringAssignments.modify(ASTNodeIndex(index: index)) { body(&$0.header) }
        }
    }

    // The slot of an expression of the slab's kinds; a handle of another kind is a logic error, which a Debug assert
    // catches. The read is a bounds-checked read of the slab whatever the handle.

    func emptyPayload(_ id: ExprID) -> ExprSlot<EmptyExprPayload> {
        assert(kind(of: id) == .null || kind(of: id) == .this || kind(of: id) == .super || kind(of: id) == .newTarget)
        return emptyPayloads[ASTNodeIndex(index: slotIndex(of: id))]
    }
    func boolean(_ id: ExprID) -> ExprSlot<Bool> {
        assert(kind(of: id) == .boolean)
        return booleans[ASTNodeIndex(index: slotIndex(of: id))]
    }
    func number(_ id: ExprID) -> ExprSlot<NumberNode> {
        assert(kind(of: id) == .number)
        return numbers[ASTNodeIndex(index: slotIndex(of: id))]
    }
    func identifier(_ id: ExprID) -> ExprSlot<JSC.JSParseIdentifier> {
        assert(kind(of: id) == .string || kind(of: id) == .privateIdentifier || kind(of: id) == .emptyVar || kind(of: id) == .emptyLet)
        return identifiers[ASTNodeIndex(index: slotIndex(of: id))]
    }
    func bigInt(_ id: ExprID) -> ExprSlot<BigIntNode> {
        assert(kind(of: id) == .bigInt)
        return bigInts[ASTNodeIndex(index: slotIndex(of: id))]
    }
    func templateString(_ id: ExprID) -> ExprSlot<TemplateStringNode> {
        assert(kind(of: id) == .templateString)
        return templateStrings[ASTNodeIndex(index: slotIndex(of: id))]
    }
    func templateLiteral(_ id: ExprID) -> ExprSlot<TemplateLiteralNode> {
        assert(kind(of: id) == .templateLiteral)
        return templateLiterals[ASTNodeIndex(index: slotIndex(of: id))]
    }
    func taggedTemplate(_ id: ExprID) -> ExprSlot<TaggedTemplateNode> {
        assert(kind(of: id) == .taggedTemplate)
        return taggedTemplates[ASTNodeIndex(index: slotIndex(of: id))]
    }
    func regExp(_ id: ExprID) -> ExprSlot<RegExpNode> {
        assert(kind(of: id) == .regExp)
        return regExps[ASTNodeIndex(index: slotIndex(of: id))]
    }
    func importCall(_ id: ExprID) -> ExprSlot<ImportNode> {
        assert(kind(of: id) == .import)
        return imports[ASTNodeIndex(index: slotIndex(of: id))]
    }
    func optionalExpression(_ id: ExprID) -> ExprSlot<ExprID?> {
        assert(kind(of: id) == .importMeta || kind(of: id) == .objectLiteral)
        return optionalExpressions[ASTNodeIndex(index: slotIndex(of: id))]
    }
    func resolve(_ id: ExprID) -> ExprSlot<ResolveNode> {
        assert(kind(of: id) == .resolve)
        return resolves[ASTNodeIndex(index: slotIndex(of: id))]
    }
    func array(_ id: ExprID) -> ExprSlot<ArrayNode> {
        assert(kind(of: id) == .array)
        return arrays[ASTNodeIndex(index: slotIndex(of: id))]
    }
    func propertyList(_ id: ExprID) -> ExprSlot<PropertyListNode> {
        assert(kind(of: id) == .propertyList)
        return propertyLists[ASTNodeIndex(index: slotIndex(of: id))]
    }
    func bracketAccessor(_ id: ExprID) -> ExprSlot<BracketAccessorNode> {
        assert(kind(of: id) == .bracketAccessor)
        return bracketAccessors[ASTNodeIndex(index: slotIndex(of: id))]
    }
    func dotAccessor(_ id: ExprID) -> ExprSlot<DotAccessorNode> {
        assert(kind(of: id) == .dotAccessor)
        return dotAccessors[ASTNodeIndex(index: slotIndex(of: id))]
    }
    func spread(_ id: ExprID) -> ExprSlot<SpreadExpressionNode> {
        assert(kind(of: id) == .spread || kind(of: id) == .objectSpread)
        return spreads[ASTNodeIndex(index: slotIndex(of: id))]
    }
    func argumentList(_ id: ExprID) -> ExprSlot<ArgumentListNode> {
        assert(kind(of: id) == .argumentList)
        return argumentLists[ASTNodeIndex(index: slotIndex(of: id))]
    }
    func newExpression(_ id: ExprID) -> ExprSlot<NewExprNode> {
        assert(kind(of: id) == .new)
        return news[ASTNodeIndex(index: slotIndex(of: id))]
    }
    func evalFunctionCall(_ id: ExprID) -> ExprSlot<EvalFunctionCallNode> {
        assert(kind(of: id) == .evalFunctionCall)
        return evalFunctionCalls[ASTNodeIndex(index: slotIndex(of: id))]
    }
    func functionCallValue(_ id: ExprID) -> ExprSlot<FunctionCallValueNode> {
        assert(kind(of: id) == .functionCallValue)
        return functionCallValues[ASTNodeIndex(index: slotIndex(of: id))]
    }
    func staticBlockFunctionCall(_ id: ExprID) -> ExprSlot<StaticBlockFunctionCallNode> {
        assert(kind(of: id) == .staticBlockFunctionCall)
        return staticBlockFunctionCalls[ASTNodeIndex(index: slotIndex(of: id))]
    }
    func functionCallResolve(_ id: ExprID) -> ExprSlot<FunctionCallResolveNode> {
        assert(kind(of: id) == .functionCallResolve)
        return functionCallResolves[ASTNodeIndex(index: slotIndex(of: id))]
    }
    func functionCallBracket(_ id: ExprID) -> ExprSlot<FunctionCallBracketNode> {
        assert(kind(of: id) == .functionCallBracket)
        return functionCallBrackets[ASTNodeIndex(index: slotIndex(of: id))]
    }
    func functionCallDot(_ id: ExprID) -> ExprSlot<FunctionCallDotNode> {
        assert(
            kind(of: id) == .functionCallDot || kind(of: id) == .hasOwnPropertyFunctionCallDot
                || kind(of: id) == .reflectConstructFunctionCallDot
        )
        return functionCallDots[ASTNodeIndex(index: slotIndex(of: id))]
    }
    func callApplyDot(_ id: ExprID) -> ExprSlot<CallApplyDotNode> {
        assert(kind(of: id) == .callFunctionCallDot || kind(of: id) == .applyFunctionCallDot)
        return callApplyDots[ASTNodeIndex(index: slotIndex(of: id))]
    }
    func bytecodeIntrinsic(_ id: ExprID) -> ExprSlot<BytecodeIntrinsicNode> {
        assert(kind(of: id) == .bytecodeIntrinsic)
        return bytecodeIntrinsics[ASTNodeIndex(index: slotIndex(of: id))]
    }
    func deleteResolve(_ id: ExprID) -> ExprSlot<DeleteResolveNode> {
        assert(kind(of: id) == .deleteResolve)
        return deleteResolves[ASTNodeIndex(index: slotIndex(of: id))]
    }
    func deleteBracket(_ id: ExprID) -> ExprSlot<DeleteBracketNode> {
        assert(kind(of: id) == .deleteBracket)
        return deleteBrackets[ASTNodeIndex(index: slotIndex(of: id))]
    }
    func deleteDot(_ id: ExprID) -> ExprSlot<DeleteDotNode> {
        assert(kind(of: id) == .deleteDot)
        return deleteDots[ASTNodeIndex(index: slotIndex(of: id))]
    }
    func operand(_ id: ExprID) -> ExprSlot<ExprID> {
        assert(kind(of: id) == .deleteValue || kind(of: id) == .void || kind(of: id) == .typeOfValue)
        return operands[ASTNodeIndex(index: slotIndex(of: id))]
    }
    func typeOfResolve(_ id: ExprID) -> ExprSlot<TypeOfResolveNode> {
        assert(kind(of: id) == .typeOfResolve)
        return typeOfResolves[ASTNodeIndex(index: slotIndex(of: id))]
    }
    func prefix(_ id: ExprID) -> ExprSlot<PrefixNode> {
        assert(kind(of: id) == .prefix || kind(of: id) == .postfix)
        return prefixes[ASTNodeIndex(index: slotIndex(of: id))]
    }
    func unaryOp(_ id: ExprID) -> ExprSlot<UnaryOpNode> {
        assert(kind(of: id) == .unaryOp)
        return unaryOps[ASTNodeIndex(index: slotIndex(of: id))]
    }
    func binaryOp(_ id: ExprID) -> ExprSlot<BinaryOpNode> {
        assert(kind(of: id) == .binaryOp)
        return binaryOps[ASTNodeIndex(index: slotIndex(of: id))]
    }
    func throwableBinaryOp(_ id: ExprID) -> ExprSlot<ThrowableBinaryOpNode> {
        assert(kind(of: id) == .instanceOf || kind(of: id) == .in)
        return throwableBinaryOps[ASTNodeIndex(index: slotIndex(of: id))]
    }
    func logicalOp(_ id: ExprID) -> ExprSlot<LogicalOpNode> {
        assert(kind(of: id) == .logicalOp)
        return logicalOps[ASTNodeIndex(index: slotIndex(of: id))]
    }
    func coalesce(_ id: ExprID) -> ExprSlot<CoalesceNode> {
        assert(kind(of: id) == .coalesce)
        return coalesces[ASTNodeIndex(index: slotIndex(of: id))]
    }
    func optionalChain(_ id: ExprID) -> ExprSlot<OptionalChainNode> {
        assert(kind(of: id) == .optionalChain)
        return optionalChains[ASTNodeIndex(index: slotIndex(of: id))]
    }
    func conditional(_ id: ExprID) -> ExprSlot<ConditionalNode> {
        assert(kind(of: id) == .conditional)
        return conditionals[ASTNodeIndex(index: slotIndex(of: id))]
    }
    func readModifyResolve(_ id: ExprID) -> ExprSlot<ReadModifyResolveNode> {
        assert(kind(of: id) == .readModifyResolve || kind(of: id) == .shortCircuitReadModifyResolve)
        return readModifyResolves[ASTNodeIndex(index: slotIndex(of: id))]
    }
    func assignResolve(_ id: ExprID) -> ExprSlot<AssignResolveNode> {
        assert(kind(of: id) == .assignResolve)
        return assignResolves[ASTNodeIndex(index: slotIndex(of: id))]
    }
    func readModifyBracket(_ id: ExprID) -> ExprSlot<ReadModifyBracketNode> {
        assert(kind(of: id) == .readModifyBracket || kind(of: id) == .shortCircuitReadModifyBracket)
        return readModifyBrackets[ASTNodeIndex(index: slotIndex(of: id))]
    }
    func assignBracket(_ id: ExprID) -> ExprSlot<AssignBracketNode> {
        assert(kind(of: id) == .assignBracket)
        return assignBrackets[ASTNodeIndex(index: slotIndex(of: id))]
    }
    func assignDot(_ id: ExprID) -> ExprSlot<AssignDotNode> {
        assert(kind(of: id) == .assignDot)
        return assignDots[ASTNodeIndex(index: slotIndex(of: id))]
    }
    func readModifyDot(_ id: ExprID) -> ExprSlot<ReadModifyDotNode> {
        assert(kind(of: id) == .readModifyDot || kind(of: id) == .shortCircuitReadModifyDot)
        return readModifyDots[ASTNodeIndex(index: slotIndex(of: id))]
    }
    func assignError(_ id: ExprID) -> ExprSlot<AssignErrorNode> {
        assert(kind(of: id) == .assignError)
        return assignErrors[ASTNodeIndex(index: slotIndex(of: id))]
    }
    func comma(_ id: ExprID) -> ExprSlot<CommaNode> {
        assert(kind(of: id) == .comma)
        return commas[ASTNodeIndex(index: slotIndex(of: id))]
    }
    func functionExpression(_ id: ExprID) -> ExprSlot<BaseFuncExprNode> {
        assert(kind(of: id) == .funcExpr || kind(of: id) == .arrowFuncExpr || kind(of: id) == .methodDefinition)
        return functionExpressions[ASTNodeIndex(index: slotIndex(of: id))]
    }
    func yieldExpression(_ id: ExprID) -> ExprSlot<YieldExprNode> {
        assert(kind(of: id) == .yield)
        return yields[ASTNodeIndex(index: slotIndex(of: id))]
    }
    func awaitExpression(_ id: ExprID) -> ExprSlot<AwaitExprNode> {
        assert(kind(of: id) == .await)
        return awaits[ASTNodeIndex(index: slotIndex(of: id))]
    }
    func classExpression(_ id: ExprID) -> ExprSlot<ClassExprID> {
        assert(kind(of: id) == .classExpr)
        return classExpressionHandles[ASTNodeIndex(index: slotIndex(of: id))]
    }
    func destructuringAssignment(_ id: ExprID) -> ExprSlot<DestructuringAssignmentNode> {
        assert(kind(of: id) == .destructuringAssignment)
        return destructuringAssignments[ASTNodeIndex(index: slotIndex(of: id))]
    }

    // The changes the builder makes to a node it has stored, none of which makes it another kind (TX-DESIGN §2.2).

    mutating func modifyPropertyList(_ id: ExprID, _ body: (inout ExprSlot<PropertyListNode>) -> Void) {
        assert(kind(of: id) == .propertyList)
        propertyLists.modify(ASTNodeIndex(index: slotIndex(of: id))) { body(&$0) }
    }
    mutating func modifyArgumentList(_ id: ExprID, _ body: (inout ExprSlot<ArgumentListNode>) -> Void) {
        assert(kind(of: id) == .argumentList)
        argumentLists.modify(ASTNodeIndex(index: slotIndex(of: id))) { body(&$0) }
    }
    mutating func modifyOptionalChain(_ id: ExprID, _ body: (inout ExprSlot<OptionalChainNode>) -> Void) {
        assert(kind(of: id) == .optionalChain)
        optionalChains.modify(ASTNodeIndex(index: slotIndex(of: id))) { body(&$0) }
    }
    mutating func modifyComma(_ id: ExprID, _ body: (inout ExprSlot<CommaNode>) -> Void) {
        assert(kind(of: id) == .comma)
        commas.modify(ASTNodeIndex(index: slotIndex(of: id))) { body(&$0) }
    }

    // One overload per slab, so the node is stored in its slab without a key path or a switch.

    mutating func make(_ kind: ExprKind, _ header: ExprHeader, _ payload: EmptyExprPayload) -> ExprID {
        assert(kind == .null || kind == .this || kind == .super || kind == .newTarget)
        usedSlabs |= 1 << 0
        return handle(kind, slot: emptyPayloads.append(ExprSlot(header: header, payload: payload), sourceLength: sourceLength).index)
    }
    mutating func make(_ kind: ExprKind, _ header: ExprHeader, _ payload: Bool) -> ExprID {
        assert(kind == .boolean)
        usedSlabs |= 1 << 1
        return handle(kind, slot: booleans.append(ExprSlot(header: header, payload: payload), sourceLength: sourceLength).index)
    }
    mutating func make(_ kind: ExprKind, _ header: ExprHeader, _ payload: NumberNode) -> ExprID {
        assert(kind == .number)
        usedSlabs |= 1 << 2
        return handle(kind, slot: numbers.append(ExprSlot(header: header, payload: payload), sourceLength: sourceLength).index)
    }
    mutating func make(_ kind: ExprKind, _ header: ExprHeader, _ payload: JSC.JSParseIdentifier) -> ExprID {
        assert(kind == .string || kind == .privateIdentifier || kind == .emptyVar || kind == .emptyLet)
        usedSlabs |= 1 << 3
        return handle(kind, slot: identifiers.append(ExprSlot(header: header, payload: payload), sourceLength: sourceLength).index)
    }
    mutating func make(_ kind: ExprKind, _ header: ExprHeader, _ payload: BigIntNode) -> ExprID {
        assert(kind == .bigInt)
        usedSlabs |= 1 << 4
        return handle(kind, slot: bigInts.append(ExprSlot(header: header, payload: payload), sourceLength: sourceLength).index)
    }
    mutating func make(_ kind: ExprKind, _ header: ExprHeader, _ payload: TemplateStringNode) -> ExprID {
        assert(kind == .templateString)
        usedSlabs |= 1 << 5
        return handle(kind, slot: templateStrings.append(ExprSlot(header: header, payload: payload), sourceLength: sourceLength).index)
    }
    mutating func make(_ kind: ExprKind, _ header: ExprHeader, _ payload: TemplateLiteralNode) -> ExprID {
        assert(kind == .templateLiteral)
        usedSlabs |= 1 << 6
        return handle(kind, slot: templateLiterals.append(ExprSlot(header: header, payload: payload), sourceLength: sourceLength).index)
    }
    mutating func make(_ kind: ExprKind, _ header: ExprHeader, _ payload: TaggedTemplateNode) -> ExprID {
        assert(kind == .taggedTemplate)
        usedSlabs |= 1 << 7
        return handle(kind, slot: taggedTemplates.append(ExprSlot(header: header, payload: payload), sourceLength: sourceLength).index)
    }
    mutating func make(_ kind: ExprKind, _ header: ExprHeader, _ payload: RegExpNode) -> ExprID {
        assert(kind == .regExp)
        usedSlabs |= 1 << 8
        return handle(kind, slot: regExps.append(ExprSlot(header: header, payload: payload), sourceLength: sourceLength).index)
    }
    mutating func make(_ kind: ExprKind, _ header: ExprHeader, _ payload: ImportNode) -> ExprID {
        assert(kind == .import)
        usedSlabs |= 1 << 9
        return handle(kind, slot: imports.append(ExprSlot(header: header, payload: payload), sourceLength: sourceLength).index)
    }
    mutating func make(_ kind: ExprKind, _ header: ExprHeader, _ payload: ExprID?) -> ExprID {
        assert(kind == .importMeta || kind == .objectLiteral)
        usedSlabs |= 1 << 10
        return handle(kind, slot: optionalExpressions.append(ExprSlot(header: header, payload: payload), sourceLength: sourceLength).index)
    }
    mutating func make(_ kind: ExprKind, _ header: ExprHeader, _ payload: ResolveNode) -> ExprID {
        assert(kind == .resolve)
        usedSlabs |= 1 << 11
        return handle(kind, slot: resolves.append(ExprSlot(header: header, payload: payload), sourceLength: sourceLength).index)
    }
    mutating func make(_ kind: ExprKind, _ header: ExprHeader, _ payload: ArrayNode) -> ExprID {
        assert(kind == .array)
        usedSlabs |= 1 << 12
        return handle(kind, slot: arrays.append(ExprSlot(header: header, payload: payload), sourceLength: sourceLength).index)
    }
    mutating func make(_ kind: ExprKind, _ header: ExprHeader, _ payload: PropertyListNode) -> ExprID {
        assert(kind == .propertyList)
        usedSlabs |= 1 << 13
        return handle(kind, slot: propertyLists.append(ExprSlot(header: header, payload: payload), sourceLength: sourceLength).index)
    }
    mutating func make(_ kind: ExprKind, _ header: ExprHeader, _ payload: BracketAccessorNode) -> ExprID {
        assert(kind == .bracketAccessor)
        usedSlabs |= 1 << 14
        return handle(kind, slot: bracketAccessors.append(ExprSlot(header: header, payload: payload), sourceLength: sourceLength).index)
    }
    mutating func make(_ kind: ExprKind, _ header: ExprHeader, _ payload: DotAccessorNode) -> ExprID {
        assert(kind == .dotAccessor)
        usedSlabs |= 1 << 15
        return handle(kind, slot: dotAccessors.append(ExprSlot(header: header, payload: payload), sourceLength: sourceLength).index)
    }
    mutating func make(_ kind: ExprKind, _ header: ExprHeader, _ payload: SpreadExpressionNode) -> ExprID {
        assert(kind == .spread || kind == .objectSpread)
        usedSlabs |= 1 << 16
        return handle(kind, slot: spreads.append(ExprSlot(header: header, payload: payload), sourceLength: sourceLength).index)
    }
    mutating func make(_ kind: ExprKind, _ header: ExprHeader, _ payload: ArgumentListNode) -> ExprID {
        assert(kind == .argumentList)
        usedSlabs |= 1 << 17
        return handle(kind, slot: argumentLists.append(ExprSlot(header: header, payload: payload), sourceLength: sourceLength).index)
    }
    mutating func make(_ kind: ExprKind, _ header: ExprHeader, _ payload: NewExprNode) -> ExprID {
        assert(kind == .new)
        usedSlabs |= 1 << 18
        return handle(kind, slot: news.append(ExprSlot(header: header, payload: payload), sourceLength: sourceLength).index)
    }
    mutating func make(_ kind: ExprKind, _ header: ExprHeader, _ payload: EvalFunctionCallNode) -> ExprID {
        assert(kind == .evalFunctionCall)
        usedSlabs |= 1 << 19
        return handle(kind, slot: evalFunctionCalls.append(ExprSlot(header: header, payload: payload), sourceLength: sourceLength).index)
    }
    mutating func make(_ kind: ExprKind, _ header: ExprHeader, _ payload: FunctionCallValueNode) -> ExprID {
        assert(kind == .functionCallValue)
        usedSlabs |= 1 << 20
        return handle(kind, slot: functionCallValues.append(ExprSlot(header: header, payload: payload), sourceLength: sourceLength).index)
    }
    mutating func make(_ kind: ExprKind, _ header: ExprHeader, _ payload: StaticBlockFunctionCallNode) -> ExprID {
        assert(kind == .staticBlockFunctionCall)
        usedSlabs |= 1 << 21
        return handle(
            kind,
            slot: staticBlockFunctionCalls.append(ExprSlot(header: header, payload: payload), sourceLength: sourceLength).index
        )
    }
    mutating func make(_ kind: ExprKind, _ header: ExprHeader, _ payload: FunctionCallResolveNode) -> ExprID {
        assert(kind == .functionCallResolve)
        usedSlabs |= 1 << 22
        return handle(kind, slot: functionCallResolves.append(ExprSlot(header: header, payload: payload), sourceLength: sourceLength).index)
    }
    mutating func make(_ kind: ExprKind, _ header: ExprHeader, _ payload: FunctionCallBracketNode) -> ExprID {
        assert(kind == .functionCallBracket)
        usedSlabs |= 1 << 23
        return handle(kind, slot: functionCallBrackets.append(ExprSlot(header: header, payload: payload), sourceLength: sourceLength).index)
    }
    mutating func make(_ kind: ExprKind, _ header: ExprHeader, _ payload: FunctionCallDotNode) -> ExprID {
        assert(kind == .functionCallDot || kind == .hasOwnPropertyFunctionCallDot || kind == .reflectConstructFunctionCallDot)
        usedSlabs |= 1 << 24
        return handle(kind, slot: functionCallDots.append(ExprSlot(header: header, payload: payload), sourceLength: sourceLength).index)
    }
    mutating func make(_ kind: ExprKind, _ header: ExprHeader, _ payload: CallApplyDotNode) -> ExprID {
        assert(kind == .callFunctionCallDot || kind == .applyFunctionCallDot)
        usedSlabs |= 1 << 25
        return handle(kind, slot: callApplyDots.append(ExprSlot(header: header, payload: payload), sourceLength: sourceLength).index)
    }
    mutating func make(_ kind: ExprKind, _ header: ExprHeader, _ payload: BytecodeIntrinsicNode) -> ExprID {
        assert(kind == .bytecodeIntrinsic)
        usedSlabs |= 1 << 26
        return handle(kind, slot: bytecodeIntrinsics.append(ExprSlot(header: header, payload: payload), sourceLength: sourceLength).index)
    }
    mutating func make(_ kind: ExprKind, _ header: ExprHeader, _ payload: DeleteResolveNode) -> ExprID {
        assert(kind == .deleteResolve)
        usedSlabs |= 1 << 27
        return handle(kind, slot: deleteResolves.append(ExprSlot(header: header, payload: payload), sourceLength: sourceLength).index)
    }
    mutating func make(_ kind: ExprKind, _ header: ExprHeader, _ payload: DeleteBracketNode) -> ExprID {
        assert(kind == .deleteBracket)
        usedSlabs |= 1 << 28
        return handle(kind, slot: deleteBrackets.append(ExprSlot(header: header, payload: payload), sourceLength: sourceLength).index)
    }
    mutating func make(_ kind: ExprKind, _ header: ExprHeader, _ payload: DeleteDotNode) -> ExprID {
        assert(kind == .deleteDot)
        usedSlabs |= 1 << 29
        return handle(kind, slot: deleteDots.append(ExprSlot(header: header, payload: payload), sourceLength: sourceLength).index)
    }
    mutating func make(_ kind: ExprKind, _ header: ExprHeader, _ payload: ExprID) -> ExprID {
        assert(kind == .deleteValue || kind == .void || kind == .typeOfValue)
        usedSlabs |= 1 << 30
        return handle(kind, slot: operands.append(ExprSlot(header: header, payload: payload), sourceLength: sourceLength).index)
    }
    mutating func make(_ kind: ExprKind, _ header: ExprHeader, _ payload: TypeOfResolveNode) -> ExprID {
        assert(kind == .typeOfResolve)
        usedSlabs |= 1 << 31
        return handle(kind, slot: typeOfResolves.append(ExprSlot(header: header, payload: payload), sourceLength: sourceLength).index)
    }
    mutating func make(_ kind: ExprKind, _ header: ExprHeader, _ payload: PrefixNode) -> ExprID {
        assert(kind == .prefix || kind == .postfix)
        usedSlabs |= 1 << 32
        return handle(kind, slot: prefixes.append(ExprSlot(header: header, payload: payload), sourceLength: sourceLength).index)
    }
    mutating func make(_ kind: ExprKind, _ header: ExprHeader, _ payload: UnaryOpNode) -> ExprID {
        assert(kind == .unaryOp)
        usedSlabs |= 1 << 33
        return handle(kind, slot: unaryOps.append(ExprSlot(header: header, payload: payload), sourceLength: sourceLength).index)
    }
    mutating func make(_ kind: ExprKind, _ header: ExprHeader, _ payload: BinaryOpNode) -> ExprID {
        assert(kind == .binaryOp)
        usedSlabs |= 1 << 34
        return handle(kind, slot: binaryOps.append(ExprSlot(header: header, payload: payload), sourceLength: sourceLength).index)
    }
    mutating func make(_ kind: ExprKind, _ header: ExprHeader, _ payload: ThrowableBinaryOpNode) -> ExprID {
        assert(kind == .instanceOf || kind == .in)
        usedSlabs |= 1 << 35
        return handle(kind, slot: throwableBinaryOps.append(ExprSlot(header: header, payload: payload), sourceLength: sourceLength).index)
    }
    mutating func make(_ kind: ExprKind, _ header: ExprHeader, _ payload: LogicalOpNode) -> ExprID {
        assert(kind == .logicalOp)
        usedSlabs |= 1 << 36
        return handle(kind, slot: logicalOps.append(ExprSlot(header: header, payload: payload), sourceLength: sourceLength).index)
    }
    mutating func make(_ kind: ExprKind, _ header: ExprHeader, _ payload: CoalesceNode) -> ExprID {
        assert(kind == .coalesce)
        usedSlabs |= 1 << 37
        return handle(kind, slot: coalesces.append(ExprSlot(header: header, payload: payload), sourceLength: sourceLength).index)
    }
    mutating func make(_ kind: ExprKind, _ header: ExprHeader, _ payload: OptionalChainNode) -> ExprID {
        assert(kind == .optionalChain)
        usedSlabs |= 1 << 38
        return handle(kind, slot: optionalChains.append(ExprSlot(header: header, payload: payload), sourceLength: sourceLength).index)
    }
    mutating func make(_ kind: ExprKind, _ header: ExprHeader, _ payload: ConditionalNode) -> ExprID {
        assert(kind == .conditional)
        usedSlabs |= 1 << 39
        return handle(kind, slot: conditionals.append(ExprSlot(header: header, payload: payload), sourceLength: sourceLength).index)
    }
    mutating func make(_ kind: ExprKind, _ header: ExprHeader, _ payload: ReadModifyResolveNode) -> ExprID {
        assert(kind == .readModifyResolve || kind == .shortCircuitReadModifyResolve)
        usedSlabs |= 1 << 40
        return handle(kind, slot: readModifyResolves.append(ExprSlot(header: header, payload: payload), sourceLength: sourceLength).index)
    }
    mutating func make(_ kind: ExprKind, _ header: ExprHeader, _ payload: AssignResolveNode) -> ExprID {
        assert(kind == .assignResolve)
        usedSlabs |= 1 << 41
        return handle(kind, slot: assignResolves.append(ExprSlot(header: header, payload: payload), sourceLength: sourceLength).index)
    }
    mutating func make(_ kind: ExprKind, _ header: ExprHeader, _ payload: ReadModifyBracketNode) -> ExprID {
        assert(kind == .readModifyBracket || kind == .shortCircuitReadModifyBracket)
        usedSlabs |= 1 << 42
        return handle(kind, slot: readModifyBrackets.append(ExprSlot(header: header, payload: payload), sourceLength: sourceLength).index)
    }
    mutating func make(_ kind: ExprKind, _ header: ExprHeader, _ payload: AssignBracketNode) -> ExprID {
        assert(kind == .assignBracket)
        usedSlabs |= 1 << 43
        return handle(kind, slot: assignBrackets.append(ExprSlot(header: header, payload: payload), sourceLength: sourceLength).index)
    }
    mutating func make(_ kind: ExprKind, _ header: ExprHeader, _ payload: AssignDotNode) -> ExprID {
        assert(kind == .assignDot)
        usedSlabs |= 1 << 44
        return handle(kind, slot: assignDots.append(ExprSlot(header: header, payload: payload), sourceLength: sourceLength).index)
    }
    mutating func make(_ kind: ExprKind, _ header: ExprHeader, _ payload: ReadModifyDotNode) -> ExprID {
        assert(kind == .readModifyDot || kind == .shortCircuitReadModifyDot)
        usedSlabs |= 1 << 45
        return handle(kind, slot: readModifyDots.append(ExprSlot(header: header, payload: payload), sourceLength: sourceLength).index)
    }
    mutating func make(_ kind: ExprKind, _ header: ExprHeader, _ payload: AssignErrorNode) -> ExprID {
        assert(kind == .assignError)
        usedSlabs |= 1 << 46
        return handle(kind, slot: assignErrors.append(ExprSlot(header: header, payload: payload), sourceLength: sourceLength).index)
    }
    mutating func make(_ kind: ExprKind, _ header: ExprHeader, _ payload: CommaNode) -> ExprID {
        assert(kind == .comma)
        usedSlabs |= 1 << 47
        return handle(kind, slot: commas.append(ExprSlot(header: header, payload: payload), sourceLength: sourceLength).index)
    }
    mutating func make(_ kind: ExprKind, _ header: ExprHeader, _ payload: BaseFuncExprNode) -> ExprID {
        assert(kind == .funcExpr || kind == .arrowFuncExpr || kind == .methodDefinition)
        usedSlabs |= 1 << 48
        return handle(kind, slot: functionExpressions.append(ExprSlot(header: header, payload: payload), sourceLength: sourceLength).index)
    }
    mutating func make(_ kind: ExprKind, _ header: ExprHeader, _ payload: YieldExprNode) -> ExprID {
        assert(kind == .yield)
        usedSlabs |= 1 << 49
        return handle(kind, slot: yields.append(ExprSlot(header: header, payload: payload), sourceLength: sourceLength).index)
    }
    mutating func make(_ kind: ExprKind, _ header: ExprHeader, _ payload: AwaitExprNode) -> ExprID {
        assert(kind == .await)
        usedSlabs |= 1 << 50
        return handle(kind, slot: awaits.append(ExprSlot(header: header, payload: payload), sourceLength: sourceLength).index)
    }
    mutating func make(_ kind: ExprKind, _ header: ExprHeader, _ payload: ClassExprID) -> ExprID {
        assert(kind == .classExpr)
        usedSlabs |= 1 << 51
        return handle(
            kind,
            slot: classExpressionHandles.append(ExprSlot(header: header, payload: payload), sourceLength: sourceLength).index
        )
    }
    mutating func make(_ kind: ExprKind, _ header: ExprHeader, _ payload: DestructuringAssignmentNode) -> ExprID {
        assert(kind == .destructuringAssignment)
        usedSlabs |= 1 << 52
        return handle(
            kind,
            slot: destructuringAssignments.append(ExprSlot(header: header, payload: payload), sourceLength: sourceLength).index
        )
    }

    // MARK: Self-test

    /// Whether overflow handles name their nodes as primary handles do, worked out once, for the Debug assert where a
    /// parse takes its arena (`ASTBuilder.init(reservingFor:parser:)`): no source reaches the primary limit, so the
    /// check makes an arena whose limit is 2.
    static let overflowRoundTripHolds = ASTArena.checkOverflowHandles()

    private static func checkOverflowHandles() -> Bool {
        var arena = ASTArena(primaryLimit: 2)
        var holds = ExprID.primaryCodes == UInt32(ExprKind.allCases.count)
        // Five strings, five booleans and three `this`, in three slabs: the last three strings and booleans and the last
        // `this` get overflow handles.
        var handles = UniqueArray<ExprID>()
        for i in 0..<13 {
            let header = ExprHeader(position: JSC.JSTextPosition(Int32(i)), resultDescriptor: .unknownType())
            if i < 5 {
                var name = JSC.JSParseIdentifier()
                name.index = UInt32(100 + i)
                handles.append(arena.make(.string, header, name))
            } else if i < 10 {
                handles.append(arena.make(.boolean, header, i % 2 == 0))
            } else {
                handles.append(arena.make(.this, header, EmptyExprPayload()))
            }
        }
        holds = holds && arena.overflow.count == 7 && arena.usedSlabs.nonzeroBitCount == 3
        for i in 0..<13 {
            let id = handles[i]
            let slot = i < 5 ? i : i < 10 ? i - 5 : i - 10
            holds = holds && id.isPrimary == (slot < 2) && arena.slotIndex(of: id) == UInt32(slot)
            holds = holds && header(of: id, in: Ref(arena)).position.offset == Int32(i)
            for j in 0..<i {
                holds = holds && handles[j] != id
            }
            if i < 5 {
                holds = holds && arena.kind(of: id) == .string && arena.identifier(id).payload.index == UInt32(100 + i)
            } else if i < 10 {
                holds = holds && arena.kind(of: id) == .boolean && arena.boolean(id).payload == (i % 2 == 0)
            } else {
                holds = holds && arena.kind(of: id) == .this
            }
        }
        // An overflow handle keeps its node with the debug hook set, and changes reach only its node.
        let hooked = handles[4].settingNeedsDebugHook()
        holds = holds && hooked.needsDebugHook && !hooked.isPrimary && arena.kind(of: hooked) == .string
        var renamed = JSC.JSParseIdentifier()
        renamed.index = 7
        arena.modifyHeader(of: hooked) { $0.endOffset = 77 }
        arena.identifiers.modify(ASTNodeIndex(index: arena.slotIndex(of: hooked))) { $0.payload = renamed }
        arena.modifyHeader(of: handles[9]) { $0.flags.insert(.parenthesized) }
        holds = holds && header(of: handles[4], in: Ref(arena)).endOffset == 77 && arena.identifier(handles[4]).payload.index == 7
        holds = holds && header(of: handles[3], in: Ref(arena)).endOffset == -1 && arena.identifier(handles[3]).payload.index == 103
        holds = holds && header(of: handles[9], in: Ref(arena)).isParenthesized
            && !header(of: handles[8], in: Ref(arena)).isParenthesized
        arena.removeAll(sourceLength: 0)
        return holds && arena.overflow.count == 0 && arena.usedSlabs == 0 && arena.identifiers.count == 0
            && arena.booleans.count == 0 && arena.emptyPayloads.count == 0
    }

    // MARK: Statements

    @inline(always)
    mutating func make(_ node: StatementNode) -> StmtID { statements.append(node, sourceLength: sourceLength) }
    subscript(id: StmtID) -> StatementNode {
        @inline(always)
        get { statements[id] }
    }
    @inline(always)
    mutating func modify<Result, Failure: Error>(
        _ id: StmtID,
        _ body: (inout StatementNode) throws(Failure) -> Result
    ) throws(Failure) -> Result {
        try statements.modify(id, body)
    }

    // MARK: Patterns

    @inline(always)
    mutating func make(_ node: DestructuringPatternNode) -> PatternID { patterns.append(node, sourceLength: sourceLength) }
    subscript(id: PatternID) -> DestructuringPatternNode {
        @inline(always)
        get { patterns[id] }
    }
    @inline(always)
    mutating func modify<Result, Failure: Error>(
        _ id: PatternID,
        _ body: (inout DestructuringPatternNode) throws(Failure) -> Result
    ) throws(Failure) -> Result {
        try patterns.modify(id, body)
    }

    // MARK: Source elements

    @inline(always)
    mutating func make(_ node: SourceElements) -> SourceElementsID {
        sourceElements.append(node, sourceLength: sourceLength)
    }
    subscript(id: SourceElementsID) -> SourceElements {
        @inline(always)
        get { sourceElements[id] }
    }
    @inline(always)
    mutating func modify<Result, Failure: Error>(
        _ id: SourceElementsID,
        _ body: (inout SourceElements) throws(Failure) -> Result
    ) throws(Failure) -> Result {
        try sourceElements.modify(id, body)
    }

    // MARK: Properties and class elements

    @inline(always)
    mutating func make(_ node: PropertyNode) -> ClassElementID { classElements.append(node, sourceLength: sourceLength) }
    subscript(id: ClassElementID) -> PropertyNode {
        @inline(always)
        get { classElements[id] }
    }
    @inline(always)
    mutating func modify<Result, Failure: Error>(
        _ id: ClassElementID,
        _ body: (inout PropertyNode) throws(Failure) -> Result
    ) throws(Failure) -> Result {
        try classElements.modify(id, body)
    }

    // MARK: Module items

    @inline(always)
    mutating func make(_ node: ModuleItemNode) -> ModuleItemID { moduleItems.append(node, sourceLength: sourceLength) }
    subscript(id: ModuleItemID) -> ModuleItemNode {
        @inline(always)
        get { moduleItems[id] }
    }
    @inline(always)
    mutating func modify<Result, Failure: Error>(
        _ id: ModuleItemID,
        _ body: (inout ModuleItemNode) throws(Failure) -> Result
    ) throws(Failure) -> Result {
        try moduleItems.modify(id, body)
    }

    // MARK: Array elements

    @inline(always)
    mutating func make(_ node: ElementNode) -> ElementID { elements.append(node, sourceLength: sourceLength) }
    subscript(id: ElementID) -> ElementNode {
        @inline(always)
        get { elements[id] }
    }
    @inline(always)
    mutating func modify<Result, Failure: Error>(
        _ id: ElementID,
        _ body: (inout ElementNode) throws(Failure) -> Result
    ) throws(Failure) -> Result {
        try elements.modify(id, body)
    }

    // MARK: Template lists

    @inline(always)
    mutating func make(_ node: ExpressionListNode) -> ExpressionListID {
        expressionLists.append(node, sourceLength: sourceLength)
    }
    subscript(id: ExpressionListID) -> ExpressionListNode {
        @inline(always)
        get { expressionLists[id] }
    }
    @inline(always)
    mutating func modify<Result, Failure: Error>(
        _ id: ExpressionListID,
        _ body: (inout ExpressionListNode) throws(Failure) -> Result
    ) throws(Failure) -> Result {
        try expressionLists.modify(id, body)
    }

    // MARK: Class expressions

    @inline(always)
    mutating func make(_ node: ClassExprNode) -> ClassExprID { classExpressions.append(node, sourceLength: sourceLength) }
    subscript(id: ClassExprID) -> ClassExprNode {
        @inline(always)
        get { classExpressions[id] }
    }
    @inline(always)
    mutating func modify<Result, Failure: Error>(
        _ id: ClassExprID,
        _ body: (inout ClassExprNode) throws(Failure) -> Result
    ) throws(Failure) -> Result {
        try classExpressions.modify(id, body)
    }
}
