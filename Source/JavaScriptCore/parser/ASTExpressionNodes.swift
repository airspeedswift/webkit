//  Copyright (C) 1999-2000 Harri Porten (porten@kde.org)
//  Copyright (C) 2001 Peter Kelly (pmk@post.com)
//  Copyright (C) 2003-2025 Apple Inc. All rights reserved.
//  Copyright (C) 2007 Cameron Zwarich (cwzwarich@uwaterloo.ca)
//  Copyright (C) 2007 Maks Orlovich
//  Copyright (C) 2007 Eric Seidel <eric@webkit.org>
//
//  This library is free software; you can redistribute it and/or
//  modify it under the terms of the GNU Library General Public
//  License as published by the Free Software Foundation; either
//  version 2 of the License, or (at your option) any later version.
//
//  This library is distributed in the hope that it will be useful,
//  but WITHOUT ANY WARRANTY; without even the implied warranty of
//  MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the GNU
//  Library General Public License for more details.
//
//  You should have received a copy of the GNU Library General Public License
//  along with this library; see the file COPYING.LIB.  If not, write to
//  the Free Software Foundation, Inc., 51 Franklin Street, Fifth Floor,
//  Boston, MA 02110-1301, USA.
//
//  Copyright (C) 2009-2023 Apple Inc. All rights reserved.
//
//  This library is free software; you can redistribute it and/or
//  modify it under the terms of the GNU Library General Public
//  License as published by the Free Software Foundation; either
//  version 2 of the License, or (at your option) any later version.
//
//  This library is distributed in the hope that it will be useful,
//  but WITHOUT ANY WARRANTY; without even the implied warranty of
//  MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the GNU
//  Library General Public License for more details.
//
//  You should have received a copy of the GNU Library General Public License
//  along with this library; see the file COPYING.LIB.  If not, write to
//  the Free Software Foundation, Inc., 51 Franklin Street, Fifth Floor,
//  Boston, MA 02110-1301, USA.
//
//  Copyright (C) 1999-2002 Harri Porten (porten@kde.org)
//  Copyright (C) 2001 Peter Kelly (pmk@post.com)
//  Copyright (C) 2003-2009, 2013, 2016 Apple Inc. All rights reserved.
//  Copyright (C) 2007 Cameron Zwarich (cwzwarich@uwaterloo.ca)
//  Copyright (C) 2007 Maks Orlovich
//  Copyright (C) 2007 Eric Seidel <eric@webkit.org>
//
//  This library is free software; you can redistribute it and/or
//  modify it under the terms of the GNU Library General Public
//  License as published by the Free Software Foundation; either
//  version 2 of the License, or (at your option) any later version.
//
//  This library is distributed in the hope that it will be useful,
//  but WITHOUT ANY WARRANTY; without even the implied warranty of
//  MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the GNU
//  Library General Public License for more details.
//
//  You should have received a copy of the GNU Library General Public License
//  along with this library; see the file COPYING.LIB.  If not, write to
//  the Free Software Foundation, Inc., 51 Franklin Street, Fifth Floor,
//  Boston, MA 02110-1301, USA.
//
// Copyright (C) 2026 Apple Inc. All rights reserved.

internal import JSCSwiftBoundary

enum Operator: UInt8 {
    case equal
    case plusEq
    case minusEq
    case multEq
    case divEq
    case plusPlus
    case minusMinus
    case bitAndEq
    case bitXOrEq
    case bitOrEq
    case modEq
    case powEq
    case coalesceEq
    case orEq
    case andEq
    case lShift
    case rShift
    case urShift
}

enum LogicalOperator: UInt8 {
    case and
    case or
}

enum DotType: UInt8 {
    case name
    case privateMember
}

enum ClassElementTag: UInt8 {
    case no
    case instance
    case `static`
}

/// The range of the parsed source that `SourceCode::subExpression` makes a `SourceCode` of.
struct SourceRange: Hashable {
    var startOffset: UInt32
    var endOffset: UInt32
}

// MARK: ExprID

/// An expression: its kind and whether it needs a debug hook, in the handle, and the index of its node.
///
/// The bits are `code:7 (31...25) | needsDebugHook:1 (24) | index:24 (23...0)`. A code below `primaryCodes` is the
/// node's `ExprKind`, so a reader of the handle knows the kind and the debug hook without a load. Every copy of a
/// node's handle carries the same bits, since the debug hook is set before any parent stores the handle
/// (`ASTBuilder.breakpointLocation`), so equality and hashing over `raw` are the node's.
struct ExprID: Hashable, Sendable {
    let raw: UInt32

    static let indexBits: UInt32 = 24
    static let indexMask: UInt32 = 0xFF_FFFF
    static let debugHookBit: UInt32 = 1 << 24
    /// The codes that name a kind: `ExprKind.allCases.count`.
    static let primaryCodes: UInt32 = 73
    /// The handles past them, 55 pages of 2^24 each, name the arena's overflow table.
    static let overflowCapacity = (128 - Int(primaryCodes)) << indexBits

    var code: UInt32 { raw >> 25 }
    var isPrimary: Bool { raw < Self.primaryCodes << 25 }
    var index: UInt32 { raw & Self.indexMask }
    var needsDebugHook: Bool { raw & Self.debugHookBit != 0 }
    /// An overflow handle's entry in the arena's overflow table.
    var overflowOrdinal: Int {
        assert(!isPrimary)
        return Int(code - Self.primaryCodes) << Self.indexBits | Int(index)
    }

    func settingNeedsDebugHook() -> ExprID { ExprID(raw: raw | Self.debugHookBit) }

    /// The kind of a primary handle (`ASTArena.kind(of:)` reads an overflow handle's).
    var primaryKind: ExprKind {
        assert(isPrimary)
        // A code below `primaryCodes` names a kind, so the optimizer folds the check once `isPrimary` is known.
        guard let kind = ExprKind(rawValue: UInt8(truncatingIfNeeded: code)) else {
            preconditionFailure("a primary handle's code names a kind")
        }
        return kind
    }

    /// `index` is below `indexMask`, which `ASTArena.make` checks.
    init(kind: ExprKind, index: UInt32) {
        assert(index < Self.indexMask)
        raw = UInt32(kind.rawValue) << 25 | index
    }

    /// The handle of the overflow table's entry `ordinal`, which `ASTArena.makeOverflowHandle` checks is in it.
    init(overflowOrdinal ordinal: Int) {
        assert(ordinal >= 0 && ordinal < Self.overflowCapacity)
        raw = (Self.primaryCodes + UInt32(ordinal >> Self.indexBits)) << 25 | UInt32(ordinal) & Self.indexMask
    }

    private init(raw: UInt32) { self.raw = raw }
}

/// An expression's kind, which its handle holds; the payload is in the slab of the kind (`ASTArena`).
enum ExprKind: UInt8, CaseIterable {
    case null
    case boolean
    case number
    case string
    case bigInt
    case templateString
    case templateLiteral
    case taggedTemplate
    case regExp
    case this
    case `super`
    case `import`
    case newTarget
    case importMeta
    case resolve
    case privateIdentifier
    case array
    case propertyList
    case objectLiteral
    case bracketAccessor
    case dotAccessor
    case spread
    case objectSpread
    case argumentList
    case new
    case evalFunctionCall
    case functionCallValue
    case staticBlockFunctionCall
    case functionCallResolve
    case functionCallBracket
    case functionCallDot
    case callFunctionCallDot
    case applyFunctionCallDot
    case hasOwnPropertyFunctionCallDot
    case reflectConstructFunctionCallDot
    case bytecodeIntrinsic
    case deleteResolve
    case deleteBracket
    case deleteDot
    case deleteValue
    case void
    case typeOfResolve
    case typeOfValue
    case prefix
    case postfix
    case unaryOp
    case binaryOp
    case instanceOf
    case `in`
    case logicalOp
    case coalesce
    case optionalChain
    case conditional
    case readModifyResolve
    case shortCircuitReadModifyResolve
    case assignResolve
    case readModifyBracket
    case shortCircuitReadModifyBracket
    case assignBracket
    case assignDot
    case readModifyDot
    case shortCircuitReadModifyDot
    case assignError
    case comma
    case emptyVar
    case emptyLet
    case funcExpr
    case arrowFuncExpr
    case methodDefinition
    case yield
    case await
    case classExpr
    case destructuringAssignment
}

/// What an expression's node records beside its kind: whether it is an optional chain's base, whether it is
/// parenthesized, and whether it was given a debug hook, which its handle holds (`ExprID.needsDebugHook`) and which
/// the node records only for a Debug check that the two agree.
struct ExprFlags: OptionSet {
    let rawValue: UInt8

    static let optionalChainBase = ExprFlags(rawValue: 1 << 0)
    static let parenthesized = ExprFlags(rawValue: 1 << 1)
    static let debugHook = ExprFlags(rawValue: 1 << 2)
}

// MARK: Queries

// The queries that the kind answers, read from the handle with no load (`ASTArena.kind(of:)`).
extension ExprKind {
    var isNumber: Bool { self == .number }
    var isString: Bool { self == .string }
    var isObjectLiteral: Bool { self == .objectLiteral }
    var isArrayLiteral: Bool { self == .array }
    var isNull: Bool { self == .null }
    var isBoolean: Bool { self == .boolean }

    var isConstant: Bool {
        switch self {
        case .null, .boolean, .number, .string, .bigInt: true
        default: false
        }
    }

    var isLocation: Bool {
        switch self {
        case .resolve, .bracketAccessor, .dotAccessor: true
        default: false
        }
    }

    var isAssignmentLocation: Bool { self == .destructuringAssignment || isLocation }
    var isResolveNode: Bool { self == .resolve }
    var isAssignResolveNode: Bool { self == .assignResolve }
    var isBracketAccessorNode: Bool { self == .bracketAccessor }
    var isDotAccessorNode: Bool { self == .dotAccessor }
    var isFuncExprNode: Bool { self == .funcExpr || self == .methodDefinition }
    var isThisNode: Bool { self == .this }
    var isSpreadExpression: Bool { self == .spread }
    var isSuperNode: Bool { self == .super }
    var isMetaProperty: Bool { self == .newTarget || self == .importMeta }
    var isNewTarget: Bool { self == .newTarget }
    var isImportMeta: Bool { self == .importMeta }

    var isBinaryOpNode: Bool {
        switch self {
        case .binaryOp, .instanceOf, .in: true
        default: false
        }
    }

    var isDeleteNode: Bool {
        switch self {
        case .deleteResolve, .deleteBracket, .deleteDot, .deleteValue: true
        default: false
        }
    }

    /// The kinds of a function call, but for `bytecodeIntrinsic`, which is one when its payload says so
    /// (`ASTArena.isFunctionCall`).
    var isCallKind: Bool {
        switch self {
        case .evalFunctionCall, .functionCallValue, .staticBlockFunctionCall, .functionCallResolve, .functionCallBracket,
            .functionCallDot, .callFunctionCallDot, .applyFunctionCallDot, .hasOwnPropertyFunctionCallDot,
            .reflectConstructFunctionCallDot:
            true
        default: false
        }
    }
}

// The queries that read a payload as well as the kind.
extension ASTArena {
    func isPrivateLocation(_ id: ExprID) -> Bool {
        kind(of: id) == .dotAccessor && dotAccessor(id).payload.isPrivateMember
    }

    func isFunctionCall(_ id: ExprID) -> Bool {
        let exprKind = kind(of: id)
        return exprKind.isCallKind || (exprKind == .bytecodeIntrinsic && bytecodeIntrinsic(id).payload.type == .function)
    }

    func isOptionalCall(_ id: ExprID) -> Bool {
        switch kind(of: id) {
        case .functionCallValue: functionCallValue(id).payload.isOptionalCall
        case .functionCallResolve: functionCallResolve(id).payload.isOptionalCall
        case .functionCallBracket: functionCallBracket(id).payload.isOptionalCall
        case .functionCallDot, .hasOwnPropertyFunctionCallDot, .reflectConstructFunctionCallDot:
            functionCallDot(id).payload.isOptionalCall
        case .callFunctionCallDot, .applyFunctionCallDot: callApplyDot(id).payload.call.isOptionalCall
        default: false
        }
    }

    /// `ResolveNode::isArguments`: the node reads the identifier `arguments`, whose key `argumentsKey` is.
    func isArguments(_ id: ExprID, argumentsKey: UInt, identifierKey: (JSC.JSParseIdentifier) -> UInt) -> Bool {
        kind(of: id) == .resolve && identifierKey(resolve(id).payload.identifier) == argumentsKey
    }
}

// The payload of a node of one kind, or nil where the node is of another: what `if case .kind(let payload)` read.
extension ASTArena {
    func asArgumentList(_ id: ExprID) -> ArgumentListNode? {
        kind(of: id) == .argumentList ? argumentList(id).payload : nil
    }

    func asArray(_ id: ExprID) -> ArrayNode? {
        kind(of: id) == .array ? array(id).payload : nil
    }

    func asBinaryOp(_ id: ExprID) -> BinaryOpNode? {
        kind(of: id) == .binaryOp ? binaryOp(id).payload : nil
    }

    func asBracketAccessor(_ id: ExprID) -> BracketAccessorNode? {
        kind(of: id) == .bracketAccessor ? bracketAccessor(id).payload : nil
    }

    func asBytecodeIntrinsic(_ id: ExprID) -> BytecodeIntrinsicNode? {
        kind(of: id) == .bytecodeIntrinsic ? bytecodeIntrinsic(id).payload : nil
    }

    func asClassExpr(_ id: ExprID) -> ClassExprID? {
        kind(of: id) == .classExpr ? classExpression(id).payload : nil
    }

    func asComma(_ id: ExprID) -> CommaNode? {
        kind(of: id) == .comma ? comma(id).payload : nil
    }

    func asDotAccessor(_ id: ExprID) -> DotAccessorNode? {
        kind(of: id) == .dotAccessor ? dotAccessor(id).payload : nil
    }

    func asFuncExpr(_ id: ExprID) -> BaseFuncExprNode? {
        kind(of: id) == .funcExpr ? functionExpression(id).payload : nil
    }

    func asNumber(_ id: ExprID) -> NumberNode? {
        kind(of: id) == .number ? number(id).payload : nil
    }

    func asObjectSpread(_ id: ExprID) -> SpreadExpressionNode? {
        kind(of: id) == .objectSpread ? spread(id).payload : nil
    }

    func asOptionalChain(_ id: ExprID) -> OptionalChainNode? {
        kind(of: id) == .optionalChain ? optionalChain(id).payload : nil
    }

    func asPrivateIdentifier(_ id: ExprID) -> JSC.JSParseIdentifier? {
        kind(of: id) == .privateIdentifier ? identifier(id).payload : nil
    }

    func asPropertyList(_ id: ExprID) -> PropertyListNode? {
        kind(of: id) == .propertyList ? propertyList(id).payload : nil
    }

    func asResolve(_ id: ExprID) -> ResolveNode? {
        kind(of: id) == .resolve ? resolve(id).payload : nil
    }

    func asSpread(_ id: ExprID) -> SpreadExpressionNode? {
        kind(of: id) == .spread ? spread(id).payload : nil
    }

    func asString(_ id: ExprID) -> JSC.JSParseIdentifier? {
        kind(of: id) == .string ? identifier(id).payload : nil
    }

    func asTaggedTemplate(_ id: ExprID) -> TaggedTemplateNode? {
        kind(of: id) == .taggedTemplate ? taggedTemplate(id).payload : nil
    }

    func asTemplateLiteral(_ id: ExprID) -> TemplateLiteralNode? {
        kind(of: id) == .templateLiteral ? templateLiteral(id).payload : nil
    }

    func asTemplateString(_ id: ExprID) -> TemplateStringNode? {
        kind(of: id) == .templateString ? templateString(id).payload : nil
    }
}

// MARK: Constants

struct NumberNode {
    let value: Double
    let isIntegerNode: Bool

    // An integer node represent a number represented as an integer (e.g. 42 instead of 42., 42.0, 42e0)
    static func integer(_ value: Double) -> NumberNode { NumberNode(value: value, isIntegerNode: true) }
    static func double(_ value: Double) -> NumberNode { NumberNode(value: value, isIntegerNode: false) }

    /// The result type, which says whether `JSValue(value)` is an int32.
    var resultType: JSC.ResultType {
        Self.isStrictInt32(value) ? .numberTypeIsInt32() : .numberType()
    }

    private static func isStrictInt32(_ value: Double) -> Bool {
        guard let asInt32 = Int32(exactly: value) else {
            return false
        }
        return Double(asInt32).bitPattern == value.bitPattern
    }
}

struct BigIntNode {
    let value: JSC.JSParseIdentifier
    let radix: UInt8
    let sign: Bool

    init(value: JSC.JSParseIdentifier, radix: UInt8, sign: Bool = false) {
        self.value = value
        self.radix = radix
        self.sign = sign
    }

    var identifier: JSC.JSParseIdentifier { value }
}

// MARK: Exception positions

struct ThrowableSubExpressionData {
    private(set) var base = ThrowableExpressionData()
    private var subexpressionDivotOffset: UInt16 = 0
    private var subexpressionEndOffset: UInt16 = 0

    init() {}

    init(divot: JSC.JSTextPosition, divotStart: JSC.JSTextPosition, divotEnd: JSC.JSTextPosition) {
        base = ThrowableExpressionData(divot: divot, divotStart: divotStart, divotEnd: divotEnd)
    }

    var divot: JSC.JSTextPosition { base.divot }
    var divotStart: JSC.JSTextPosition { base.divotStart }
    var divotEnd: JSC.JSTextPosition { base.divotEnd }

    mutating func setExceptionSourceCode(
        divot: JSC.JSTextPosition,
        divotStart: JSC.JSTextPosition,
        divotEnd: JSC.JSTextPosition
    ) {
        base.setExceptionSourceCode(divot: divot, divotStart: divotStart, divotEnd: divotEnd)
    }

    mutating func setSubexpressionInfo(_ subexpressionDivot: JSC.JSTextPosition, _ subexpressionOffset: Int32) {
        assert(subexpressionDivot.offset <= divot.offset)
        // Overflow means we can't do this safely, so just point at the primary divot.
        let divotOffset = divot.offset - subexpressionDivot.offset
        let endOffset = divotEnd.offset - subexpressionOffset
        guard divotOffset & ~0xFFFF == 0, endOffset & ~0xFFFF == 0 else {
            return
        }
        subexpressionDivotOffset = UInt16(divotOffset)
        subexpressionEndOffset = UInt16(endOffset)
    }

    var subexpressionDivot: JSC.JSTextPosition { JSC.JSTextPosition(divot.offset - Int32(subexpressionDivotOffset)) }
    var subexpressionStart: JSC.JSTextPosition { divotStart }
    var subexpressionEnd: JSC.JSTextPosition { JSC.JSTextPosition(divotEnd.offset - Int32(subexpressionEndOffset)) }
}

struct ThrowablePrefixedSubExpressionData {
    private(set) var base = ThrowableExpressionData()
    private var subexpressionDivotOffset: UInt16 = 0
    private var subexpressionStartOffset: UInt16 = 0

    init() {}

    init(divot: JSC.JSTextPosition, divotStart: JSC.JSTextPosition, divotEnd: JSC.JSTextPosition) {
        base = ThrowableExpressionData(divot: divot, divotStart: divotStart, divotEnd: divotEnd)
    }

    var divot: JSC.JSTextPosition { base.divot }
    var divotStart: JSC.JSTextPosition { base.divotStart }
    var divotEnd: JSC.JSTextPosition { base.divotEnd }

    mutating func setExceptionSourceCode(
        divot: JSC.JSTextPosition,
        divotStart: JSC.JSTextPosition,
        divotEnd: JSC.JSTextPosition
    ) {
        base.setExceptionSourceCode(divot: divot, divotStart: divotStart, divotEnd: divotEnd)
    }

    mutating func setSubexpressionInfo(_ subexpressionDivot: JSC.JSTextPosition, _ subexpressionOffset: Int32) {
        assert(subexpressionDivot.offset >= divot.offset)
        // Overflow means we can't do this safely, so just point at the primary divot.
        let divotOffset = subexpressionDivot.offset - divot.offset
        let startOffset = subexpressionOffset - divotStart.offset
        guard divotOffset & ~0xFFFF == 0, startOffset & ~0xFFFF == 0 else {
            return
        }
        subexpressionDivotOffset = UInt16(divotOffset)
        subexpressionStartOffset = UInt16(startOffset)
    }

    var subexpressionDivot: JSC.JSTextPosition { JSC.JSTextPosition(divot.offset + Int32(subexpressionDivotOffset)) }
    var subexpressionStart: JSC.JSTextPosition {
        JSC.JSTextPosition(divotStart.offset + Int32(subexpressionStartOffset))
    }
    var subexpressionEnd: JSC.JSTextPosition { divotEnd }
}

// MARK: Templates and literals

/// A cell of a template literal's list of strings (`TemplateStringListNode`, whose values are `templateString` nodes) or
/// of its list of substitutions (`TemplateExpressionListNode`).
struct ExpressionListNode {
    let value: ExprID
    fileprivate(set) var next: ExpressionListID?
}

struct TemplateStringNode {
    let cooked: JSC.JSParseIdentifier?
    let raw: JSC.JSParseIdentifier?
}

struct TemplateLiteralNode {
    let templateStrings: ExpressionListID
    var templateExpressions: ExpressionListID? = nil
}

struct TaggedTemplateNode {
    var exceptionData = ThrowableExpressionData()
    let tag: ExprID
    let templateLiteral: ExprID
}

struct RegExpNode {
    var exceptionData = ThrowableExpressionData()
    let pattern: JSC.JSParseIdentifier
    let flags: JSC.JSParseIdentifier
}

struct ImportNode {
    var exceptionData = ThrowableExpressionData()
    let expr: ExprID
    let option: ExprID?
    let deferred: Bool
}

struct ResolveNode {
    let identifier: JSC.JSParseIdentifier
    let start: JSC.JSTextPosition
}

struct ElementNode {
    let elision: Int32
    let value: ExprID
    fileprivate(set) var next: ElementID?
}

struct ArrayNode {
    let elements: ElementID?
    let elision: Int32

    init(elision: Int32 = 0, elements: ElementID? = nil) {
        self.elements = elements
        self.elision = elision
    }
}

// MARK: Properties

struct PropertyNode {
    struct PropertyType: OptionSet {
        let rawValue: UInt16

        static let constant = PropertyType(rawValue: 1)
        static let getter = PropertyType(rawValue: 2)
        static let setter = PropertyType(rawValue: 4)
        static let computed = PropertyType(rawValue: 8)
        static let shorthand = PropertyType(rawValue: 16)
        static let spread = PropertyType(rawValue: 32)
        static let privateField = PropertyType(rawValue: 64)
        static let privateMethod = PropertyType(rawValue: 128)
        static let privateSetter = PropertyType(rawValue: 256)
        static let privateGetter = PropertyType(rawValue: 512)
        static let block = PropertyType(rawValue: 1024)
    }

    let name: JSC.JSParseIdentifier?
    let expressionName: ExprID?
    let assign: ExprID?
    let type: PropertyType
    let needsSuperBinding: Bool
    let classElementTag: ClassElementTag

    init(
        name: JSC.JSParseIdentifier? = nil,
        expressionName: ExprID? = nil,
        assign: ExprID? = nil,
        type: PropertyType,
        superBinding: JSC.SuperBinding,
        classElementTag: ClassElementTag
    ) {
        assert(name.map { !$0.isNull } ?? true)
        self.name = name
        self.expressionName = expressionName
        self.assign = assign
        self.type = type
        needsSuperBinding = superBinding == .Needed
        self.classElementTag = classElementTag
    }

    var isClassProperty: Bool { classElementTag != .no }
    var isStaticClassProperty: Bool { classElementTag == .static }
    var isInstanceClassProperty: Bool { classElementTag == .instance }
    var isClassField: Bool { isClassProperty && !needsSuperBinding }
    var isInstanceClassField: Bool { isInstanceClassProperty && !needsSuperBinding }
    var isStaticClassField: Bool { isStaticClassProperty && !needsSuperBinding }
    var isStaticClassBlock: Bool { type.contains(.block) }
    var isStaticClassElement: Bool { isStaticClassBlock || isStaticClassField }
    var isPrivate: Bool { !type.isDisjoint(with: [.privateField, .privateMethod, .privateGetter, .privateSetter]) }
    var hasComputedName: Bool { expressionName != nil }
    var isComputedClassField: Bool { isClassField && hasComputedName }

    func isUnderscoreProtoSetter(underscoreProtoKey: UInt, identifierKey: (JSC.JSParseIdentifier) -> UInt) -> Bool {
        Self.isUnderscoreProtoSetter(
            name: name,
            type: type,
            needsSuperBinding: needsSuperBinding,
            isClassProperty: isClassProperty,
            underscoreProtoKey: underscoreProtoKey,
            identifierKey: identifierKey
        )
    }

    static func isUnderscoreProtoSetter(
        name: JSC.JSParseIdentifier?,
        type: PropertyType,
        needsSuperBinding: Bool,
        isClassProperty: Bool,
        underscoreProtoKey: UInt,
        identifierKey: (JSC.JSParseIdentifier) -> UInt
    ) -> Bool {
        guard let name else {
            return false
        }
        return identifierKey(name) == underscoreProtoKey && type == .constant && !needsSuperBinding && !isClassProperty
    }
}

struct PropertyListNode {
    let node: ClassElementID
    fileprivate(set) var next: ExprID?
    private(set) var hasPrivateAccessors = false

    init(node: ClassElementID) {
        self.node = node
    }

    mutating func setHasPrivateAccessors(_ hasPrivateAccessors: Bool) { self.hasPrivateAccessors = hasPrivateAccessors }
}

// MARK: Accessors

/// `BaseDotNode`: a property access by name, `base.identifier` or `base.#identifier`.
protocol BaseDotNode {
    var base: ExprID { get }
    var identifier: JSC.JSParseIdentifier { get }
    var type: DotType { get }
}

extension BaseDotNode {
    var isPrivateMember: Bool { type == .privateMember }
}

struct BracketAccessorNode {
    var exceptionData = ThrowableExpressionData()
    let base: ExprID
    let `subscript`: ExprID
    let subscriptHasAssignments: Bool
}

struct DotAccessorNode: BaseDotNode {
    var exceptionData = ThrowableExpressionData()
    let base: ExprID
    let identifier: JSC.JSParseIdentifier
    let type: DotType
}

struct SpreadExpressionNode {
    var exceptionData = ThrowableExpressionData()
    let expression: ExprID
}

// MARK: Calls

struct ArgumentListNode {
    let expr: ExprID
    fileprivate(set) var next: ExprID?
}

/// A call's arguments: the head of its `argumentList` nodes.
struct ArgumentsNode {
    var listNode: ExprID?
    var hasAssignments = false
}

struct NewExprNode {
    var exceptionData = ThrowableExpressionData()
    let expr: ExprID
    var args: ArgumentsNode?
}

struct EvalFunctionCallNode {
    var exceptionData: ThrowableExpressionData
    var args: ArgumentsNode
}

struct FunctionCallValueNode {
    var exceptionData: ThrowableExpressionData
    let expr: ExprID
    var args: ArgumentsNode
    let isOptionalCall: Bool
}

struct StaticBlockFunctionCallNode {
    var exceptionData: ThrowableExpressionData
    let expr: ExprID
}

struct FunctionCallResolveNode {
    var exceptionData: ThrowableExpressionData
    let identifier: JSC.JSParseIdentifier
    var args: ArgumentsNode
    let isOptionalCall: Bool
}

struct FunctionCallBracketNode {
    var exceptionData: ThrowableSubExpressionData
    let base: ExprID
    let `subscript`: ExprID
    var args: ArgumentsNode
    let subscriptHasAssignments: Bool
    let isOptionalCall: Bool
}

/// A call of `base.identifier(args)`; `callFunctionCallDot`, `applyFunctionCallDot`, `hasOwnPropertyFunctionCallDot`
/// and `reflectConstructFunctionCallDot` are this node too.
struct FunctionCallDotNode: BaseDotNode {
    var exceptionData: ThrowableSubExpressionData
    let base: ExprID
    let identifier: JSC.JSParseIdentifier
    let type: DotType
    var args: ArgumentsNode
    let isOptionalCall: Bool
}

struct BytecodeIntrinsicNode {
    enum IntrinsicType: UInt8 {
        case constant
        case function
    }

    var exceptionData: ThrowableExpressionData
    let entry: JSC.BytecodeIntrinsicEntry
    let identifier: JSC.JSParseIdentifier
    var args: ArgumentsNode?
    let type: IntrinsicType
}

// MARK: Unary operators

struct DeleteResolveNode {
    var exceptionData: ThrowableExpressionData
    let identifier: JSC.JSParseIdentifier
}

struct DeleteBracketNode {
    var exceptionData: ThrowableExpressionData
    let base: ExprID
    let `subscript`: ExprID
}

struct DeleteDotNode {
    var exceptionData: ThrowableExpressionData
    let base: ExprID
    let identifier: JSC.JSParseIdentifier
}

struct TypeOfResolveNode {
    var exceptionData: ThrowableExpressionData
    let identifier: JSC.JSParseIdentifier
}

/// `++x`, `--x`, and as the `postfix` kind, `x++` and `x--`.
struct PrefixNode {
    var exceptionData: ThrowablePrefixedSubExpressionData
    let expr: ExprID
    let `operator`: Operator
}

struct UnaryOpNode {
    enum Operation: UInt8 {
        case plus
        case negate
        case bitwiseNot
        case logicalNot
    }

    let expr: ExprID
    let operation: Operation

    var opcodeID: OpcodeID {
        switch operation {
        case .plus: .toNumber
        case .negate: .negate
        case .bitwiseNot: .bitnot
        case .logicalNot: .not
        }
    }

    func resultType(operand: JSC.ResultType) -> JSC.ResultType {
        switch operation {
        // UnaryPlus is guaranteed to always return a number, never a BigInt.
        // See https://tc39.es/ecma262/#sec-unary-plus-operator-runtime-semantics-evaluation
        case .plus: .numberType()
        case .negate: .forUnaryArith(operand)
        case .bitwiseNot: .forBitOp()
        case .logicalNot: .booleanType()
        }
    }
}

// MARK: Binary operators

struct BinaryOpNode {
    enum Operation: UInt8 {
        case pow
        case mult
        case div
        case mod
        case add
        case sub
        case leftShift
        case rightShift
        case unsignedRightShift
        case less
        case greater
        case lessEq
        case greaterEq
        case instanceOf
        case `in`
        case equal
        case notEqual
        case strictEqual
        case notStrictEqual
        case bitAnd
        case bitOr
        case bitXOr

        var opcodeID: OpcodeID {
            switch self {
            case .pow: .pow
            case .mult: .mul
            case .div: .div
            case .mod: .mod
            case .add: .add
            case .sub: .sub
            case .leftShift: .lshift
            case .rightShift: .rshift
            case .unsignedRightShift: .urshift
            case .less: .less
            case .greater: .greater
            case .lessEq: .lesseq
            case .greaterEq: .greatereq
            case .instanceOf: .instanceof
            case .in: .inByVal
            case .equal: .eq
            case .notEqual: .neq
            case .strictEqual: .stricteq
            case .notStrictEqual: .nstricteq
            case .bitAnd: .bitand
            case .bitOr: .bitor
            case .bitXOr: .bitxor
            }
        }

        func resultType(lhs: JSC.ResultType, rhs: JSC.ResultType) -> JSC.ResultType {
            switch self {
            case .pow, .mult, .div, .mod, .sub: .forNonAddArith(lhs, rhs)
            case .add: .forAdd(lhs, rhs)
            case .leftShift, .rightShift, .bitAnd, .bitOr, .bitXOr: .forBitOp()
            case .unsignedRightShift: .numberType()
            case .less, .greater, .lessEq, .greaterEq, .instanceOf, .equal, .notEqual, .strictEqual, .notStrictEqual:
                .booleanType()
            case .in: .unknownType()
            }
        }
    }

    let rightHasAssignments: Bool
    let operation: Operation
    let lhs: ExprID
    let rhs: ExprID

    init(operation: Operation, lhs: ExprID, rhs: ExprID, rightHasAssignments: Bool) {
        self.rightHasAssignments = rightHasAssignments
        self.operation = operation
        self.lhs = lhs
        self.rhs = rhs
    }

    var opcodeID: OpcodeID { operation.opcodeID }
}

/// `instanceof` and `in`, which can throw.
struct ThrowableBinaryOpNode {
    var exceptionData = ThrowableExpressionData()
    var binary: BinaryOpNode
}

struct LogicalOpNode {
    let `operator`: LogicalOperator
    let expr1: ExprID
    let expr2: ExprID
}

struct CoalesceNode {
    let expr1: ExprID
    let expr2: ExprID
    let hasAbsorbedOptionalChain: Bool
}

struct OptionalChainNode {
    var expr: ExprID
    let isOutermost: Bool

    mutating func setExpr(_ expr: ExprID) { self.expr = expr }
}

struct ConditionalNode {
    let logical: ExprID
    let expr1: ExprID
    let expr2: ExprID
}

// MARK: Assignments

/// `x op= right`, and as the `shortCircuitReadModifyResolve` kind, `x &&= right`, `x ||= right` and `x ??= right`.
struct ReadModifyResolveNode {
    var exceptionData: ThrowableExpressionData
    let identifier: JSC.JSParseIdentifier
    let right: ExprID
    let `operator`: Operator
    let rightHasAssignments: Bool
}

struct AssignResolveNode {
    var exceptionData = ThrowableExpressionData()
    let identifier: JSC.JSParseIdentifier
    let right: ExprID
    let assignmentContext: AssignmentContext
}

/// `base[subscript] op= right`, and as the `shortCircuitReadModifyBracket` kind, its logical assignments.
struct ReadModifyBracketNode {
    var exceptionData: ThrowableSubExpressionData
    let base: ExprID
    let `subscript`: ExprID
    let right: ExprID
    let `operator`: Operator
    let subscriptHasAssignments: Bool
    let rightHasAssignments: Bool
}

struct AssignBracketNode {
    var exceptionData: ThrowableExpressionData
    let base: ExprID
    let `subscript`: ExprID
    let right: ExprID
    let subscriptHasAssignments: Bool
    let rightHasAssignments: Bool
}

struct AssignDotNode: BaseDotNode {
    var exceptionData: ThrowableExpressionData
    let base: ExprID
    let identifier: JSC.JSParseIdentifier
    let type: DotType
    let right: ExprID
    let rightHasAssignments: Bool
}

/// `base.identifier op= right`, and as the `shortCircuitReadModifyDot` kind, its logical assignments.
struct ReadModifyDotNode: BaseDotNode {
    var exceptionData: ThrowableSubExpressionData
    let base: ExprID
    let identifier: JSC.JSParseIdentifier
    let type: DotType
    let right: ExprID
    let `operator`: Operator
    let rightHasAssignments: Bool
}

struct AssignErrorNode {
    var exceptionData: ThrowableExpressionData
    let left: ExprID
}

struct CommaNode {
    let expr: ExprID
    var next: ExprID?

    init(expr: ExprID) {
        self.expr = expr
    }

    mutating func setNext(_ next: ExprID) { self.next = next }
}

// MARK: Functions and classes

/// A function expression, an arrow function or a method definition: the function's metadata, which the parse finishes
/// with `FunctionMetadataNode::finishParsing` when it makes the node.
struct BaseFuncExprNode {
    let metadata: FunctionMetadataHandle
}

struct YieldExprNode {
    var exceptionData = ThrowableExpressionData()
    let argument: ExprID?
    let delegate: Bool
}

struct AwaitExprNode {
    var exceptionData = ThrowableExpressionData()
    let argument: ExprID
}

struct ClassExprNode {
    var exceptionData = ThrowableExpressionData()
    var environment: VariableEnvironmentNode
    let classHeadEnvironment: VariableEnvironmentHandle
    let classSource: SourceRange
    let name: JSC.JSParseIdentifier
    private(set) var ecmaName: JSC.JSParseIdentifier
    let constructorExpression: ExprID?
    let classHeritage: ExprID?
    let classElements: ExprID?
    let needsLexicalScope: Bool

    mutating func setEcmaName(_ name: JSC.JSParseIdentifier) { ecmaName = self.name.isNull ? name : self.name }
}

struct DestructuringAssignmentNode {
    let bindings: PatternID
    let initializer: ExprID?
}

// MARK: Making nodes

extension ASTArena {
    /// A number literal; `isInteger` makes an `IntegerNode`, for a literal written as an integer.
    mutating func makeNumber(_ location: JSC.JSTokenLocation, _ value: Double, isInteger: Bool) -> ExprID {
        let node = isInteger ? NumberNode.integer(value) : NumberNode.double(value)
        return make(.number, ExprHeader(location, resultType: node.resultType), node)
    }

    mutating func makeNull(_ location: JSC.JSTokenLocation) -> ExprID {
        make(.null, ExprHeader(location, resultType: .nullType()), EmptyExprPayload())
    }

    mutating func makeBoolean(_ location: JSC.JSTokenLocation, _ value: Bool) -> ExprID {
        make(.boolean, ExprHeader(location, resultType: .booleanType()), value)
    }

    mutating func makeString(_ location: JSC.JSTokenLocation, _ value: JSC.JSParseIdentifier) -> ExprID {
        make(.string, ExprHeader(location, resultType: .stringType()), value)
    }

    mutating func makeBigInt(_ location: JSC.JSTokenLocation, _ node: BigIntNode) -> ExprID {
        make(.bigInt, ExprHeader(location, resultType: .bigIntType()), node)
    }

    mutating func makeTypeOfResolve(_ location: JSC.JSTokenLocation, _ node: TypeOfResolveNode) -> ExprID {
        make(.typeOfResolve, ExprHeader(location, resultType: .stringType()), node)
    }

    mutating func makeTypeOfValue(_ location: JSC.JSTokenLocation, _ expr: ExprID) -> ExprID {
        make(.typeOfValue, ExprHeader(location, resultType: .stringType()), expr)
    }

    mutating func makeUnaryOp(_ location: JSC.JSTokenLocation, _ operation: UnaryOpNode.Operation, _ expr: ExprID) -> ExprID {
        makeUnaryOp(location, operation, expr, Self.header(of: expr, in: Ref(self)).resultDescriptor)
    }

    /// A unary operator whose operand's result type the caller has.
    mutating func makeUnaryOp(
        _ location: JSC.JSTokenLocation,
        _ operation: UnaryOpNode.Operation,
        _ expr: ExprID,
        _ operandType: JSC.ResultType
    ) -> ExprID {
        let node = UnaryOpNode(expr: expr, operation: operation)
        return make(.unaryOp, ExprHeader(location, resultType: node.resultType(operand: operandType)), node)
    }

    /// A binary operator; `instanceof` and `in` are made as the `instanceOf` and `in` kinds, with `exceptionData`.
    ///
    /// The operands' result types come from the parser's operand stack, so making it reads neither operand.
    mutating func makeBinaryOp(
        _ location: JSC.JSTokenLocation,
        _ operation: BinaryOpNode.Operation,
        _ lhs: ExprID,
        _ rhs: ExprID,
        _ operandTypes: (JSC.ResultType, JSC.ResultType),
        rightHasAssignments: Bool,
        exceptionData: ThrowableExpressionData = ThrowableExpressionData()
    ) -> ExprID {
        let binary = BinaryOpNode(operation: operation, lhs: lhs, rhs: rhs, rightHasAssignments: rightHasAssignments)
        let resultType = operation.resultType(lhs: operandTypes.0, rhs: operandTypes.1)
        let nodeHeader = ExprHeader(location, resultType: resultType)
        switch operation {
        case .instanceOf: return make(.instanceOf, nodeHeader, ThrowableBinaryOpNode(exceptionData: exceptionData, binary: binary))
        case .in: return make(.in, nodeHeader, ThrowableBinaryOpNode(exceptionData: exceptionData, binary: binary))
        default: return make(.binaryOp, nodeHeader, binary)
        }
    }

    mutating func makeLogicalOp(
        _ location: JSC.JSTokenLocation,
        _ expr1: ExprID,
        _ expr2: ExprID,
        _ operandTypes: (JSC.ResultType, JSC.ResultType),
        _ logicalOperator: LogicalOperator
    ) -> ExprID {
        let resultType = JSC.ResultType.forLogicalOp(operandTypes.0, operandTypes.1)
        let node = LogicalOpNode(operator: logicalOperator, expr1: expr1, expr2: expr2)
        return make(.logicalOp, ExprHeader(location, resultType: resultType), node)
    }

    mutating func makeCoalesce(
        _ location: JSC.JSTokenLocation,
        _ expr1: ExprID,
        _ expr2: ExprID,
        _ operandTypes: (JSC.ResultType, JSC.ResultType),
        hasAbsorbedOptionalChain: Bool
    ) -> ExprID {
        let resultType = JSC.ResultType.forCoalesce(operandTypes.0, operandTypes.1)
        let node = CoalesceNode(expr1: expr1, expr2: expr2, hasAbsorbedOptionalChain: hasAbsorbedOptionalChain)
        return make(.coalesce, ExprHeader(location, resultType: resultType), node)
    }

    /// An element of an array literal, appended to the list ending with `previous`.
    mutating func makeElement(elision: Int32, value: ExprID, after previous: ElementID? = nil) -> ElementID {
        let element = make(ElementNode(elision: elision, value: value))
        if let previous {
            modify(previous) { $0.next = element }
        }
        return element
    }

    /// A cell of a template literal's list of strings or of substitutions, appended to the list ending with `previous`.
    mutating func makeExpressionList(_ value: ExprID, after previous: ExpressionListID? = nil) -> ExpressionListID {
        let cell = make(ExpressionListNode(value: value))
        if let previous {
            modify(previous) { $0.next = cell }
        }
        return cell
    }

    /// An argument, appended to the argument list ending with `previous`.
    mutating func makeArgumentList(_ location: JSC.JSTokenLocation, _ expr: ExprID, after previous: ExprID? = nil) -> ExprID {
        let argument = make(.argumentList, ExprHeader(location), ArgumentListNode(expr: expr))
        if let previous {
            modifyArgumentList(previous) { $0.payload.next = argument }
        }
        return argument
    }

    /// A property of an object literal or an element of a class, appended to the property list ending with `previous`.
    mutating func makePropertyList(
        _ location: JSC.JSTokenLocation,
        _ property: ClassElementID,
        after previous: ExprID? = nil
    ) -> ExprID {
        let list = make(.propertyList, ExprHeader(location), PropertyListNode(node: property))
        if let previous {
            modifyPropertyList(previous) { $0.payload.next = list }
        }
        return list
    }

    mutating func makeClassExpr(
        _ location: JSC.JSTokenLocation,
        name: JSC.JSParseIdentifier,
        classSource: SourceRange,
        classHeadEnvironment: VariableEnvironmentHandle,
        classEnvironment: VariableEnvironmentHandle,
        constructorExpression: ExprID?,
        classHeritage: ExprID?,
        classElements: ExprID?
    ) -> ExprID {
        let node = ClassExprNode(
            environment: VariableEnvironmentNode(lexicalVariables: classEnvironment),
            classHeadEnvironment: classHeadEnvironment,
            classSource: classSource,
            name: name,
            ecmaName: name,
            constructorExpression: constructorExpression,
            classHeritage: classHeritage,
            classElements: classElements,
            needsLexicalScope: shouldCreateLexicalScopeForClass(classElements)
        )
        let classNode = make(node)
        return make(.classExpr, ExprHeader(location), classNode)
    }
}

// MARK: Lists

extension ASTArena {
    /// Calls `body` with each property of the property list starting at `head`, until it returns true.
    private func containsProperty(from head: ExprID?, where body: (PropertyNode) -> Bool) -> Bool {
        var current = head
        while let id = current {
            let list = propertyList(id).payload
            if body(self[list.node]) {
                return true
            }
            current = list.next
        }
        return false
    }

    func hasStaticallyNamedProperty(
        _ list: ExprID,
        _ propertyNameKey: UInt,
        identifierKey: (JSC.JSParseIdentifier) -> UInt
    ) -> Bool {
        containsProperty(from: list) { property in
            guard property.isStaticClassProperty, let name = property.name else {
                return false
            }
            return identifierKey(name) == propertyNameKey
        }
    }

    // FIXME: calculate this feature once when parsing the property list.
    // https://bugs.webkit.org/show_bug.cgi?id=206174
    func shouldCreateLexicalScopeForClass(_ list: ExprID?) -> Bool {
        containsProperty(from: list) { $0.isComputedClassField || $0.isPrivate }
    }

    // FIXME: calculate this feature once when parsing the property list.
    // https://bugs.webkit.org/show_bug.cgi?id=206174
    func hasInstanceFields(_ list: ExprID) -> Bool {
        containsProperty(from: list) { $0.isInstanceClassField }
    }

    func hasStaticProperty(
        _ classNode: ClassExprNode,
        _ propertyNameKey: UInt,
        identifierKey: (JSC.JSParseIdentifier) -> UInt
    ) -> Bool {
        guard let classElements = classNode.classElements else {
            return false
        }
        return hasStaticallyNamedProperty(classElements, propertyNameKey, identifierKey: identifierKey)
    }

    func hasInstanceFields(_ classNode: ClassExprNode) -> Bool {
        guard let classElements = classNode.classElements else {
            return false
        }
        return hasInstanceFields(classElements)
    }

    // True if any array slot is a hole, either between elements or trailing. Spread-based
    // emission (op_new_array_with_spread, op_call_varargs_with_spread) cannot express holes.
    func hasElision(_ array: ArrayNode) -> Bool {
        if array.elision != 0 {
            return true
        }
        var current = array.elements
        while let id = current {
            let element = self[id]
            if element.elision != 0 {
                return true
            }
            current = element.next
        }
        return false
    }

    /// `ExpressionNode::isSimpleArray`: an array literal with no hole and no spread.
    func isSimpleArray(_ id: ExprID) -> Bool {
        guard let array = asArray(id), array.elision == 0 else {
            return false
        }
        var current = array.elements
        while let elementID = current {
            let element = self[elementID]
            if element.elision != 0 || kind(of: element.value).isSpreadExpression {
                return false
            }
            current = element.next
        }
        return true
    }

    /// `BaseDotNode::isArgumentsLengthAccess`: `arguments.length`.
    ///
    /// False where `isArgumentsLengthAccess` is false whatever the keys: the node reads no property by name.
    @inline(always)
    func mayBeArgumentsLengthAccess(_ id: ExprID) -> Bool {
        switch kind(of: id) {
        case .dotAccessor, .functionCallDot, .callFunctionCallDot, .applyFunctionCallDot,
            .hasOwnPropertyFunctionCallDot, .reflectConstructFunctionCallDot, .assignDot, .readModifyDot, .shortCircuitReadModifyDot:
            true
        default:
            false
        }
    }

    func isArgumentsLengthAccess(
        _ id: ExprID,
        argumentsKey: UInt,
        lengthKey: UInt,
        identifierKey: (JSC.JSParseIdentifier) -> UInt
    ) -> Bool {
        guard let names = argumentsLengthAccessNames(id) else {
            return false
        }
        return identifierKey(names.base) == argumentsKey && identifierKey(names.property) == lengthKey
    }

    /// The names `isArgumentsLengthAccess` compares: the identifier the base resolves and the property's, or nil
    /// where the node is not a dot access on a resolved name.
    func argumentsLengthAccessNames(_ id: ExprID) -> (base: JSC.JSParseIdentifier, property: JSC.JSParseIdentifier)? {
        let base: ExprID
        let identifier: JSC.JSParseIdentifier
        switch kind(of: id) {
        case .dotAccessor:
            let node = dotAccessor(id).payload
            (base, identifier) = (node.base, node.identifier)
        case .functionCallDot, .hasOwnPropertyFunctionCallDot, .reflectConstructFunctionCallDot:
            let node = functionCallDot(id).payload
            (base, identifier) = (node.base, node.identifier)
        case .callFunctionCallDot, .applyFunctionCallDot:
            let node = callApplyDot(id).payload.call
            (base, identifier) = (node.base, node.identifier)
        case .assignDot:
            let node = assignDot(id).payload
            (base, identifier) = (node.base, node.identifier)
        case .readModifyDot, .shortCircuitReadModifyDot:
            let node = readModifyDot(id).payload
            (base, identifier) = (node.base, node.identifier)
        default: return nil
        }
        guard let resolve = asResolve(base) else {
            return nil
        }
        return (resolve.identifier, identifier)
    }
}
