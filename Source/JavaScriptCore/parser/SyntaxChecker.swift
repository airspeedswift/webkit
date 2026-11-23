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

// SyntaxChecker.h: the builder of the syntax-only passes. Its nodes are small integer tokens that carry only the kind
// the grammar asks about (is it a resolve, a call, a location ...); nothing is allocated and the facade is never
// touched except to compare names and to check a regular expression's syntax.
struct SyntaxChecker: TreeBuilder {
    // SyntaxChecker::Property: a property's type and whether it is `__proto__: value`. A zero type is null.
    struct Property: TreeHandle, BitwiseCopyable {
        var type: UInt16 = 0
        var isUnderscoreProtoSetter = false

        static var null: Property { Property() }
        var isNull: Bool { type == 0 }
    }

    typealias Node = Int32
    typealias BinaryOperand = Int32
    typealias Checker = SyntaxChecker

    static func makeChecker() -> SyntaxChecker { SyntaxChecker() }

    static let metaPropertyBit = Int32.min
    static let newTargetExpr = Int32.min | 0
    static let importMetaExpr = Int32.min | 1
    static let noneExpr: Int32 = 0
    static let resolveEvalExpr: Int32 = 1
    static let resolveExpr: Int32 = 2
    static let integerExpr: Int32 = 3
    static let doubleExpr: Int32 = 4
    static let stringExpr: Int32 = 5
    static let bigIntExpr: Int32 = 6
    static let thisExpr: Int32 = 7
    static let nullExpr: Int32 = 8
    static let boolExpr: Int32 = 9
    static let regExpExpr: Int32 = 10
    static let objectLiteralExpr: Int32 = 11
    static let functionExpr: Int32 = 12
    static let classExpr: Int32 = 13
    static let superExpr: Int32 = 14
    static let importExpr: Int32 = 15
    static let bracketExpr: Int32 = 16
    static let dotExpr: Int32 = 17
    static let callExpr: Int32 = 18
    static let newExpr: Int32 = 19
    static let preExpr: Int32 = 20
    static let postExpr: Int32 = 21
    static let unaryExpr: Int32 = 22
    static let binaryExpr: Int32 = 23
    static let optionalChain: Int32 = 24
    static let privateDotExpr: Int32 = 25
    static let conditionalExpr: Int32 = 26
    static let assignmentExpr: Int32 = 27
    static let typeofExpr: Int32 = 28
    static let deleteExpr: Int32 = 29
    static let arrayLiteralExpr: Int32 = 30
    static let bindingDestructuring: Int32 = 31
    static let restParameter: Int32 = 32
    static let arrayDestructuring: Int32 = 33
    static let objectDestructuring: Int32 = 34
    static let sourceElementsResult: Int32 = 35
    static let functionBodyResult: Int32 = 36
    static let spreadExpr: Int32 = 37
    static let objectSpreadExpr: Int32 = 38
    static let argumentsResult: Int32 = 39
    static let propertyListResult: Int32 = 40
    static let argumentsListResult: Int32 = 41
    static let elementsListResult: Int32 = 42
    static let statementResult: Int32 = 43
    static let formalParameterListResult: Int32 = 44
    static let clauseResult: Int32 = 45
    static let clauseListResult: Int32 = 46
    static let commaExpr: Int32 = 47
    static let destructuringAssignment: Int32 = 48
    static let templateStringResult: Int32 = 49
    static let templateStringListResult: Int32 = 50
    static let templateExpressionListResult: Int32 = 51
    static let templateExpr: Int32 = 52
    static let taggedTemplateExpr: Int32 = 53
    static let yieldExpr: Int32 = 54
    static let awaitExpr: Int32 = 55
    static let moduleNameResult: Int32 = 56
    static let privateIdentifier: Int32 = 57
    static let importSpecifierResult: Int32 = 58
    static let importSpecifierListResult: Int32 = 59
    static let importAttributesListResult: Int32 = 60
    static let exportSpecifierResult: Int32 = 61
    static let exportSpecifierListResult: Int32 = 62

    static var createsAST: Bool { false }
    static var needsFreeVariableInfo: Bool { false }
    static var canUseFunctionCache: Bool { true }
    static var dontBuildKeywords: LexerFlags { .dontBuildKeywords }
    static var dontBuildStrings: LexerFlags { .dontBuildStrings }

    var topBinaryExpr: Int32 = 0
    var topUnaryToken: Int32 = 0

    init() {}

    /// PropertyNode::isUnderscoreProtoSetter(vm, name, type, needsSuperBinding, isClassProperty).
    @inline(always)
    private func isUnderscoreProtoSetterName(
        _ facade: inout JSC.JSParseFacade,
        _ name: JSC.JSParseIdentifier,
        _ type: JSC.PropertyNode.`Type`,
        _ superBinding: JSC.SuperBinding,
        _ tag: JSC.ClassElementTag
    ) -> Bool {
        name.index != 0 && name.matches(.underscoreProto, &facade) && type.rawValue == JSC.PropertyNode.Constant.rawValue
            && superBinding != .Needed && tag == .No
    }

    @inline(always)
    mutating func enterBinaryExpression() -> Int32 {
        let saved = topBinaryExpr
        topBinaryExpr = 0
        return saved
    }
    @inline(always)
    mutating func leaveBinaryExpression(_ saved: Int32) { topBinaryExpr = saved }
    @inline(always)
    mutating func enterUnaryExpression() -> Int32 {
        let saved = topUnaryToken
        topUnaryToken = 0
        return saved
    }
    @inline(always)
    mutating func leaveUnaryExpression(_ saved: Int32) { topUnaryToken = saved }
    @inline(always)
    mutating func makeStaticBlockFunctionCallNode(
        _ facade: inout JSC.JSParseFacade,
        _ argument0: JSC.JSTokenLocation,
        _ function: Node,
        _ divot: JSC.JSTextPosition,
        _ divotStart: JSC.JSTextPosition,
        _ divotEnd: JSC.JSTextPosition
    ) -> Node { Self.callExpr }
    @inline(always)
    mutating func makeFunctionCallNode(
        _ facade: inout JSC.JSParseFacade,
        _ argument0: JSC.JSTokenLocation,
        _ function: Node,
        _ previousBaseWasSuper: Bool,
        _ args: Node,
        _ divotStart: JSC.JSTextPosition,
        _ divot: JSC.JSTextPosition,
        _ divotEnd: JSC.JSTextPosition,
        _ callOrApplyChildDepth: Int,
        _ isOptionalCall: Bool
    ) -> Node { Self.callExpr }
    @inline(always)
    mutating func createSourceElements(_ facade: inout JSC.JSParseFacade) -> Node { Self.sourceElementsResult }
    @inline(always)
    mutating func features(_ facade: inout JSC.JSParseFacade) -> Int32 { 0 }
    @inline(always)
    mutating func makePrefixNode(
        _ facade: inout JSC.JSParseFacade,
        _ argument0: JSC.JSTokenLocation,
        _ argument1: Node,
        _ argument2: JSC.Operator,
        _ start: JSC.JSTextPosition,
        _ divot: JSC.JSTextPosition,
        _ end: JSC.JSTextPosition
    ) -> Node { Self.preExpr }
    @inline(always)
    mutating func makePostfixNode(
        _ facade: inout JSC.JSParseFacade,
        _ argument0: JSC.JSTokenLocation,
        _ argument1: Node,
        _ argument2: JSC.Operator,
        _ start: JSC.JSTextPosition,
        _ divot: JSC.JSTextPosition,
        _ end: JSC.JSTextPosition
    ) -> Node { Self.postExpr }
    @inline(always)
    mutating func makeTypeOfNode(
        _ facade: inout JSC.JSParseFacade,
        _ argument0: JSC.JSTokenLocation,
        _ argument1: Node,
        _ start: JSC.JSTextPosition,
        _ divot: JSC.JSTextPosition,
        _ end: JSC.JSTextPosition
    ) -> Node { Self.typeofExpr }
    @inline(always)
    mutating func makeDeleteNode(
        _ facade: inout JSC.JSParseFacade,
        _ argument0: JSC.JSTokenLocation,
        _ argument1: Node,
        _ start: JSC.JSTextPosition,
        _ divot: JSC.JSTextPosition,
        _ end: JSC.JSTextPosition
    ) -> Node { Self.deleteExpr }
    @inline(always)
    mutating func makeNegateNode(_ facade: inout JSC.JSParseFacade, _ argument0: JSC.JSTokenLocation, _ argument1: Node) -> Node {
        Self.unaryExpr
    }
    @inline(always)
    mutating func makeBitwiseNotNode(_ facade: inout JSC.JSParseFacade, _ argument0: JSC.JSTokenLocation, _ argument1: Node) -> Node {
        Self.unaryExpr
    }
    @inline(always)
    mutating func createLogicalNot(_ facade: inout JSC.JSParseFacade, _ location: JSC.JSTokenLocation, _ expr: Node) -> Node {
        Self.unaryExpr
    }
    @inline(always)
    mutating func createUnaryPlus(_ facade: inout JSC.JSParseFacade, _ location: JSC.JSTokenLocation, _ expr: Node) -> Node {
        Self.unaryExpr
    }
    @inline(always)
    mutating func createVoid(_ facade: inout JSC.JSParseFacade, _ location: JSC.JSTokenLocation, _ expr: Node) -> Node { Self.unaryExpr }
    @inline(always)
    mutating func createThisExpr(_ facade: inout JSC.JSParseFacade, _ location: JSC.JSTokenLocation) -> Node { Self.thisExpr }
    @inline(always)
    mutating func createSuperExpr(_ facade: inout JSC.JSParseFacade, _ location: JSC.JSTokenLocation) -> Node { Self.superExpr }
    @inline(always)
    mutating func createImportExpr(
        _ facade: inout JSC.JSParseFacade,
        _ location: JSC.JSTokenLocation,
        _ expr: Node,
        _ option: Node,
        _ deferred: Bool,
        _ start: JSC.JSTextPosition,
        _ divot: JSC.JSTextPosition,
        _ end: JSC.JSTextPosition
    ) -> Node { Self.importExpr }
    @inline(always)
    mutating func createNewTargetExpr(_ facade: inout JSC.JSParseFacade, _ location: JSC.JSTokenLocation) -> Node { Self.newTargetExpr }
    @inline(always)
    mutating func createImportMetaExpr(_ facade: inout JSC.JSParseFacade, _ location: JSC.JSTokenLocation, _ expr: Node) -> Node {
        Self.importMetaExpr
    }
    @inline(always)
    mutating func setIsParenthesized(_ facade: inout JSC.JSParseFacade, _ expr: Node) {}
    @inline(always)
    mutating func isMetaProperty(_ facade: inout JSC.JSParseFacade, _ node: Node) -> Bool { node & Self.metaPropertyBit != 0 }
    @inline(always)
    mutating func isNewTarget(_ facade: inout JSC.JSParseFacade, _ node: Node) -> Bool { node == Self.newTargetExpr }
    @inline(always)
    mutating func isImportMeta(_ facade: inout JSC.JSParseFacade, _ node: Node) -> Bool { node == Self.importMetaExpr }
    @inline(always)
    mutating func createResolve(
        _ facade: inout JSC.JSParseFacade,
        _ location: JSC.JSTokenLocation,
        _ ident: JSC.JSParseIdentifier,
        _ start: JSC.JSTextPosition,
        _ end: JSC.JSTextPosition,
        _ needToCheckUsesArguments: Bool
    ) -> Node { Self.resolveExpr }
    @inline(always)
    mutating func createPrivateIdentifierNode(
        _ facade: inout JSC.JSParseFacade,
        _ location: JSC.JSTokenLocation,
        _ ident: JSC.JSParseIdentifier
    ) -> Node { Self.privateIdentifier }
    @inline(always)
    mutating func createObjectLiteral(_ facade: inout JSC.JSParseFacade, _ location: JSC.JSTokenLocation) -> Node { Self.objectLiteralExpr }
    @inline(always)
    mutating func createObjectLiteral(_ facade: inout JSC.JSParseFacade, _ location: JSC.JSTokenLocation, _ properties: Node) -> Node {
        Self.objectLiteralExpr
    }
    @inline(always)
    mutating func createArray(_ facade: inout JSC.JSParseFacade, _ location: JSC.JSTokenLocation, _ elisions: Int32) -> Node {
        Self.arrayLiteralExpr
    }
    @inline(always)
    mutating func createArray(_ facade: inout JSC.JSParseFacade, _ location: JSC.JSTokenLocation, _ elisions: Int32, _ elems: Node) -> Node
    { Self.arrayLiteralExpr }
    @inline(always)
    mutating func createDoubleExpr(_ facade: inout JSC.JSParseFacade, _ location: JSC.JSTokenLocation, _ d: Double) -> Node {
        Self.doubleExpr
    }
    @inline(always)
    mutating func createIntegerExpr(_ facade: inout JSC.JSParseFacade, _ location: JSC.JSTokenLocation, _ d: Double) -> Node {
        Self.integerExpr
    }
    @inline(always)
    mutating func createBigInt(
        _ facade: inout JSC.JSParseFacade,
        _ location: JSC.JSTokenLocation,
        _ bigInt: JSC.JSParseIdentifier,
        _ radix: UInt8
    ) -> Node { Self.bigIntExpr }
    @inline(always)
    mutating func createString(_ facade: inout JSC.JSParseFacade, _ location: JSC.JSTokenLocation, _ string: JSC.JSParseIdentifier) -> Node
    { Self.stringExpr }
    @inline(always)
    mutating func createBoolean(_ facade: inout JSC.JSParseFacade, _ location: JSC.JSTokenLocation, _ b: Bool) -> Node { Self.boolExpr }
    @inline(always)
    mutating func createNull(_ facade: inout JSC.JSParseFacade, _ location: JSC.JSTokenLocation) -> Node { Self.nullExpr }
    @inline(always)
    mutating func createBracketAccess(
        _ facade: inout JSC.JSParseFacade,
        _ location: JSC.JSTokenLocation,
        _ base: Node,
        _ property: Node,
        _ propertyHasAssignments: Bool,
        _ start: JSC.JSTextPosition,
        _ divot: JSC.JSTextPosition,
        _ end: JSC.JSTextPosition
    ) -> Node { Self.bracketExpr }
    @inline(always)
    mutating func createDotAccess(
        _ facade: inout JSC.JSParseFacade,
        _ location: JSC.JSTokenLocation,
        _ base: Node,
        _ property: JSC.JSParseIdentifier,
        _ type: JSC.DotType,
        _ start: JSC.JSTextPosition,
        _ divot: JSC.JSTextPosition,
        _ end: JSC.JSTextPosition
    ) -> Node { type == .PrivateMember ? Self.privateDotExpr : Self.dotExpr }
    @inline(always)
    mutating func createSpreadExpression(
        _ facade: inout JSC.JSParseFacade,
        _ location: JSC.JSTokenLocation,
        _ expression: Node,
        _ start: JSC.JSTextPosition,
        _ divot: JSC.JSTextPosition,
        _ end: JSC.JSTextPosition
    ) -> Node { Self.spreadExpr }
    @inline(always)
    mutating func createObjectSpreadExpression(
        _ facade: inout JSC.JSParseFacade,
        _ location: JSC.JSTokenLocation,
        _ expression: Node,
        _ start: JSC.JSTextPosition,
        _ divot: JSC.JSTextPosition,
        _ end: JSC.JSTextPosition
    ) -> Node { Self.objectSpreadExpr }
    @inline(always)
    mutating func createTemplateString(
        _ facade: inout JSC.JSParseFacade,
        _ location: JSC.JSTokenLocation,
        _ cooked: JSC.JSParseIdentifier,
        _ raw: JSC.JSParseIdentifier
    ) -> Node { Self.templateStringResult }
    @inline(always)
    mutating func createTemplateStringList(_ facade: inout JSC.JSParseFacade, _ templateString: Node) -> Node {
        Self.templateStringListResult
    }
    @inline(always)
    mutating func createTemplateStringList(_ facade: inout JSC.JSParseFacade, _ templateStringList: Node, _ templateString: Node) -> Node {
        Self.templateStringListResult
    }
    @inline(always)
    mutating func createTemplateExpressionList(_ facade: inout JSC.JSParseFacade, _ expression: Node) -> Node {
        Self.templateExpressionListResult
    }
    @inline(always)
    mutating func createTemplateExpressionList(
        _ facade: inout JSC.JSParseFacade,
        _ templateExpressionListNode: Node,
        _ expression: Node
    ) -> Node { Self.templateExpressionListResult }
    @inline(always)
    mutating func createTemplateLiteral(
        _ facade: inout JSC.JSParseFacade,
        _ location: JSC.JSTokenLocation,
        _ templateStringList: Node
    ) -> Node { Self.templateExpr }
    @inline(always)
    mutating func createTemplateLiteral(
        _ facade: inout JSC.JSParseFacade,
        _ location: JSC.JSTokenLocation,
        _ templateStringList: Node,
        _ templateExpressionList: Node
    ) -> Node { Self.templateExpr }
    @inline(always)
    mutating func createTaggedTemplate(
        _ facade: inout JSC.JSParseFacade,
        _ location: JSC.JSTokenLocation,
        _ base: Node,
        _ templateLiteral: Node,
        _ start: JSC.JSTextPosition,
        _ divot: JSC.JSTextPosition,
        _ end: JSC.JSTextPosition
    ) -> Node { Self.taggedTemplateExpr }
    @inline(always)
    mutating func createRegExp(
        _ facade: inout JSC.JSParseFacade,
        _ location: JSC.JSTokenLocation,
        _ pattern: JSC.JSParseIdentifier,
        _ flags: JSC.JSParseIdentifier,
        _ start: JSC.JSTextPosition,
        _ skipSyntaxCheck: Bool
    ) -> Node { !skipSyntaxCheck && facade.checkRegularExpressionSyntax(pattern, flags) != 0 ? 0 : Self.regExpExpr }
    @inline(always)
    mutating func createNewExpr(
        _ facade: inout JSC.JSParseFacade,
        _ location: JSC.JSTokenLocation,
        _ expr: Node,
        _ arguments: Node,
        _ start: JSC.JSTextPosition,
        _ divot: JSC.JSTextPosition,
        _ end: JSC.JSTextPosition
    ) -> Node { Self.newExpr }
    @inline(always)
    mutating func createNewExpr(
        _ facade: inout JSC.JSParseFacade,
        _ location: JSC.JSTokenLocation,
        _ expr: Node,
        _ start: JSC.JSTextPosition,
        _ divot: JSC.JSTextPosition,
        _ end: JSC.JSTextPosition
    ) -> Node { Self.newExpr }
    @inline(always)
    mutating func createOptionalChain(
        _ facade: inout JSC.JSParseFacade,
        _ location: JSC.JSTokenLocation,
        _ base: Node,
        _ expr: Node,
        _ isOutermost: Bool
    ) -> Node { Self.optionalChain }
    @inline(always)
    mutating func createConditionalExpr(
        _ facade: inout JSC.JSParseFacade,
        _ location: JSC.JSTokenLocation,
        _ condition: Node,
        _ lhs: Node,
        _ rhs: Node
    ) -> Node { Self.conditionalExpr }
    @inline(always)
    mutating func createAssignResolve(
        _ facade: inout JSC.JSParseFacade,
        _ location: JSC.JSTokenLocation,
        _ ident: JSC.JSParseIdentifier,
        _ rhs: Node,
        _ start: JSC.JSTextPosition,
        _ divot: JSC.JSTextPosition,
        _ end: JSC.JSTextPosition,
        _ assignmentContext: JSC.AssignmentContext
    ) -> Node { Self.assignmentExpr }
    @inline(always)
    mutating func createYield(_ facade: inout JSC.JSParseFacade, _ location: JSC.JSTokenLocation) -> Node { Self.yieldExpr }
    @inline(always)
    mutating func createYield(
        _ facade: inout JSC.JSParseFacade,
        _ location: JSC.JSTokenLocation,
        _ argument: Node,
        _ delegate: Bool,
        _ start: JSC.JSTextPosition,
        _ divot: JSC.JSTextPosition,
        _ end: JSC.JSTextPosition
    ) -> Node { Self.yieldExpr }
    @inline(always)
    mutating func createAwait(
        _ facade: inout JSC.JSParseFacade,
        _ location: JSC.JSTokenLocation,
        _ argument: Node,
        _ start: JSC.JSTextPosition,
        _ divot: JSC.JSTextPosition,
        _ end: JSC.JSTextPosition
    ) -> Node { Self.awaitExpr }
    @inline(always)
    mutating func createDefineField(
        _ facade: inout JSC.JSParseFacade,
        _ location: JSC.JSTokenLocation,
        _ ident: JSC.JSParseIdentifier,
        _ initializer: Node,
        _ type: JSC.DefineFieldNode.`Type`
    ) -> Node { 0 }
    @inline(always)
    mutating func createClassExpr(
        _ facade: inout JSC.JSParseFacade,
        _ location: JSC.JSTokenLocation,
        _ classInfo: ClassInfo<Self>,
        _ classHeadEnvironment: JSC.JSParseEnvironment,
        _ classEnvironment: JSC.JSParseEnvironment,
        _ constructor: Node,
        _ parentClass: Node,
        _ classElements: Node,
        _ start: JSC.JSTextPosition,
        _ divot: JSC.JSTextPosition,
        _ end: JSC.JSTextPosition
    ) -> Node { Self.classExpr }
    @inline(always)
    mutating func createFunctionExpr(
        _ facade: inout JSC.JSParseFacade,
        _ location: JSC.JSTokenLocation,
        _ functionInfo: FunctionInfo<Self>
    ) -> Node { Self.functionExpr }
    @inline(always)
    mutating func createGeneratorFunctionBody(
        _ facade: inout JSC.JSParseFacade,
        _ location: JSC.JSTokenLocation,
        _ functionInfo: FunctionInfo<Self>,
        _ name: JSC.JSParseIdentifier
    ) -> Node { Self.functionExpr }
    @inline(always)
    mutating func createAsyncFunctionBody(
        _ facade: inout JSC.JSParseFacade,
        _ location: JSC.JSTokenLocation,
        _ functionInfo: FunctionInfo<Self>,
        _ parseMode: JSC.SourceParseMode,
        _ name: JSC.JSParseIdentifier
    ) -> Node { Self.functionExpr }
    @inline(always)
    mutating func createMethodDefinition(
        _ facade: inout JSC.JSParseFacade,
        _ location: JSC.JSTokenLocation,
        _ functionInfo: FunctionInfo<Self>
    ) -> Node { Self.functionExpr }
    @inline(always)
    mutating func createFunctionMetadata(
        _ facade: inout JSC.JSParseFacade,
        _ startLocation: JSC.JSTokenLocation,
        _ endLocation: JSC.JSTokenLocation,
        _ functionStart: UInt32,
        _ functionNameStart: Int32,
        _ parametersStart: Int32,
        _ implementationVisibility: JSC.ImplementationVisibility,
        _ lexicallyScopedFeatures: JSC.LexicallyScopedFeatures,
        _ constructorKind: JSC.ConstructorKind,
        _ superBinding: JSC.SuperBinding,
        _ parameterCount: UInt32,
        _ mode: JSC.SourceParseMode,
        _ isArrowFunctionBodyExpression: Bool
    ) -> Node { Self.functionBodyResult }
    @inline(always)
    mutating func createArrowFunctionExpr(
        _ facade: inout JSC.JSParseFacade,
        _ location: JSC.JSTokenLocation,
        _ functionInfo: FunctionInfo<Self>
    ) -> Node { Self.functionExpr }
    @inline(always)
    mutating func createArguments(_ facade: inout JSC.JSParseFacade) -> Node { Self.argumentsResult }
    @inline(always)
    mutating func createArguments(_ facade: inout JSC.JSParseFacade, _ args: Node, _ hasAssignments: Bool) -> Node { Self.argumentsResult }
    @inline(always)
    mutating func createArgumentsList(_ facade: inout JSC.JSParseFacade, _ location: JSC.JSTokenLocation, _ arg: Node) -> Node {
        Self.argumentsListResult
    }
    @inline(always)
    mutating func createArgumentsList(_ facade: inout JSC.JSParseFacade, _ location: JSC.JSTokenLocation, _ args: Node, _ arg: Node) -> Node
    { Self.argumentsListResult }
    @inline(always)
    mutating func createGetterOrSetterProperty(
        _ facade: inout JSC.JSParseFacade,
        _ location: JSC.JSTokenLocation,
        _ type: JSC.PropertyNode.`Type`,
        _ name: JSC.JSParseIdentifier,
        _ functionInfo: FunctionInfo<Self>,
        _ tag: JSC.ClassElementTag
    ) -> Property { Property(type: type.rawValue) }
    @inline(always)
    mutating func createGetterOrSetterProperty(
        _ facade: inout JSC.JSParseFacade,
        _ location: JSC.JSTokenLocation,
        _ type: JSC.PropertyNode.`Type`,
        _ name: Node,
        _ functionInfo: FunctionInfo<Self>,
        _ tag: JSC.ClassElementTag
    ) -> Property { Property(type: type.rawValue) }
    @inline(always)
    mutating func createGetterOrSetterProperty(
        _ facade: inout JSC.JSParseFacade,
        _ location: JSC.JSTokenLocation,
        _ type: JSC.PropertyNode.`Type`,
        _ name: Double,
        _ functionInfo: FunctionInfo<Self>,
        _ tag: JSC.ClassElementTag
    ) -> Property { Property(type: type.rawValue) }
    @inline(always)
    mutating func createProperty(
        _ facade: inout JSC.JSParseFacade,
        _ propertyName: JSC.JSParseIdentifier,
        _ type: JSC.PropertyNode.`Type`,
        _ superBinding: JSC.SuperBinding,
        _ tag: JSC.ClassElementTag
    ) -> Property { Property(type: type.rawValue) }
    @inline(always)
    mutating func createProperty(
        _ facade: inout JSC.JSParseFacade,
        _ propertyName: JSC.JSParseIdentifier,
        _ node: Node,
        _ type: JSC.PropertyNode.`Type`,
        _ superBinding: JSC.SuperBinding,
        _ inferName: JSC.InferName,
        _ tag: JSC.ClassElementTag
    ) -> Property {
        Property(type: type.rawValue, isUnderscoreProtoSetter: isUnderscoreProtoSetterName(&facade, propertyName, type, superBinding, tag))
    }
    @inline(always)
    mutating func createProperty(
        _ facade: inout JSC.JSParseFacade,
        _ node: Node,
        _ type: JSC.PropertyNode.`Type`,
        _ superBinding: JSC.SuperBinding,
        _ tag: JSC.ClassElementTag
    ) -> Property { Property(type: type.rawValue) }
    @inline(always)
    mutating func createProperty(
        _ facade: inout JSC.JSParseFacade,
        _ propertyName: Double,
        _ node: Node,
        _ type: JSC.PropertyNode.`Type`,
        _ superBinding: JSC.SuperBinding,
        _ tag: JSC.ClassElementTag
    ) -> Property { Property(type: type.rawValue) }
    @inline(always)
    mutating func createProperty(
        _ facade: inout JSC.JSParseFacade,
        _ propertyName: Node,
        _ node: Node,
        _ type: JSC.PropertyNode.`Type`,
        _ superBinding: JSC.SuperBinding,
        _ tag: JSC.ClassElementTag
    ) -> Property { Property(type: type.rawValue) }
    @inline(always)
    mutating func createProperty(
        _ facade: inout JSC.JSParseFacade,
        _ identifier: JSC.JSParseIdentifier,
        _ propertyName: Node,
        _ node: Node,
        _ type: JSC.PropertyNode.`Type`,
        _ superBinding: JSC.SuperBinding,
        _ tag: JSC.ClassElementTag
    ) -> Property { Property(type: type.rawValue) }
    @inline(always)
    mutating func createPropertyList(_ facade: inout JSC.JSParseFacade, _ location: JSC.JSTokenLocation, _ property: Property) -> Node {
        Self.propertyListResult
    }
    @inline(always)
    mutating func createPropertyList(
        _ facade: inout JSC.JSParseFacade,
        _ location: JSC.JSTokenLocation,
        _ property: Property,
        _ tail: Node
    ) -> Node { Self.propertyListResult }
    @inline(always)
    mutating func createElementList(_ facade: inout JSC.JSParseFacade, _ elisions: Int32, _ expr: Node) -> Node { Self.elementsListResult }
    @inline(always)
    mutating func createElementList(_ facade: inout JSC.JSParseFacade, _ elems: Node, _ elisions: Int32, _ expr: Node) -> Node {
        Self.elementsListResult
    }
    @inline(always)
    mutating func createElementList(_ facade: inout JSC.JSParseFacade, _ elems: Node) -> Node { Self.elementsListResult }
    @inline(always)
    mutating func createFormalParameterList(_ facade: inout JSC.JSParseFacade) -> Node { Self.formalParameterListResult }
    @inline(always)
    mutating func appendParameter(_ facade: inout JSC.JSParseFacade, _ list: Node, _ pattern: Node, _ defaultValue: Node) {}
    @inline(always)
    mutating func createClause(_ facade: inout JSC.JSParseFacade, _ expr: Node, _ statements: Node) -> Node { Self.clauseResult }
    @inline(always)
    mutating func createClauseList(_ facade: inout JSC.JSParseFacade, _ clause: Node) -> Node { Self.clauseListResult }
    @inline(always)
    mutating func createClauseList(_ facade: inout JSC.JSParseFacade, _ tail: Node, _ clause: Node) -> Node { Self.clauseListResult }
    @inline(always)
    mutating func createFuncDeclStatement(
        _ facade: inout JSC.JSParseFacade,
        _ location: JSC.JSTokenLocation,
        _ functionInfo: FunctionInfo<Self>
    ) -> Node { Self.statementResult }
    @inline(always)
    mutating func createClassDeclStatement(
        _ facade: inout JSC.JSParseFacade,
        _ location: JSC.JSTokenLocation,
        _ classExpression: Node,
        _ classStart: JSC.JSTextPosition,
        _ classEnd: JSC.JSTextPosition
    ) -> Node { Self.statementResult }
    @inline(always)
    mutating func createBlockStatement(
        _ facade: inout JSC.JSParseFacade,
        _ location: JSC.JSTokenLocation,
        _ elements: Node,
        _ lexicalVariables: JSC.JSParseEnvironment,
        _ functionStack: JSC.JSParseFunctionStack
    ) -> Node { Self.statementResult }
    @inline(always)
    mutating func createExprStatement(
        _ facade: inout JSC.JSParseFacade,
        _ location: JSC.JSTokenLocation,
        _ expr: Node,
        _ start: JSC.JSTextPosition
    ) -> Node { Self.statementResult }
    @inline(always)
    mutating func createIfStatement(
        _ facade: inout JSC.JSParseFacade,
        _ location: JSC.JSTokenLocation,
        _ condition: Node,
        _ trueBlock: Node,
        _ falseBlock: Node
    ) -> Node { Self.statementResult }
    @inline(always)
    mutating func createForLoop(
        _ facade: inout JSC.JSParseFacade,
        _ location: JSC.JSTokenLocation,
        _ initializer: Node,
        _ condition: Node,
        _ iter: Node,
        _ statements: Node,
        _ lexicalVariables: JSC.JSParseEnvironment,
        _ initializerContainsClosure: Bool
    ) -> Node { Self.statementResult }
    @inline(always)
    mutating func createForInLoop(
        _ facade: inout JSC.JSParseFacade,
        _ location: JSC.JSTokenLocation,
        _ lhs: Node,
        _ iter: Node,
        _ statements: Node,
        _ argument4: JSC.JSTokenLocation,
        _ eStart: JSC.JSTextPosition,
        _ eDivot: JSC.JSTextPosition,
        _ eEnd: JSC.JSTextPosition,
        _ lexicalVariables: JSC.JSParseEnvironment
    ) -> Node { Self.statementResult }
    @inline(always)
    mutating func createForInLoopWithDestructuringPattern(
        _ facade: inout JSC.JSParseFacade,
        _ location: JSC.JSTokenLocation,
        _ pattern: Node,
        _ iter: Node,
        _ statements: Node,
        _ declLocation: JSC.JSTokenLocation,
        _ eStart: JSC.JSTextPosition,
        _ eDivot: JSC.JSTextPosition,
        _ eEnd: JSC.JSTextPosition,
        _ lexicalVariables: JSC.JSParseEnvironment
    ) -> Node { Self.statementResult }
    @inline(always)
    mutating func createForOfLoop(
        _ facade: inout JSC.JSParseFacade,
        _ isForAwait: Bool,
        _ location: JSC.JSTokenLocation,
        _ lhs: Node,
        _ iter: Node,
        _ statements: Node,
        _ argument5: JSC.JSTokenLocation,
        _ eStart: JSC.JSTextPosition,
        _ eDivot: JSC.JSTextPosition,
        _ eEnd: JSC.JSTextPosition,
        _ lexicalVariables: JSC.JSParseEnvironment
    ) -> Node { Self.statementResult }
    @inline(always)
    mutating func createForOfLoopWithDestructuringPattern(
        _ facade: inout JSC.JSParseFacade,
        _ isForAwait: Bool,
        _ location: JSC.JSTokenLocation,
        _ pattern: Node,
        _ iter: Node,
        _ statements: Node,
        _ declLocation: JSC.JSTokenLocation,
        _ eStart: JSC.JSTextPosition,
        _ eDivot: JSC.JSTextPosition,
        _ eEnd: JSC.JSTextPosition,
        _ lexicalVariables: JSC.JSParseEnvironment
    ) -> Node { Self.statementResult }
    @inline(always)
    mutating func isBindingNode(_ facade: inout JSC.JSParseFacade, _ pattern: Node) -> Bool { pattern == Self.bindingDestructuring }
    @inline(always)
    mutating func isLocation(_ facade: inout JSC.JSParseFacade, _ node: Node) -> Bool {
        node == Self.resolveExpr || node == Self.dotExpr || node == Self.privateDotExpr || node == Self.bracketExpr
    }
    @inline(always)
    mutating func isAssignmentLocation(_ facade: inout JSC.JSParseFacade, _ node: Node) -> Bool {
        isLocation(&facade, node) || node == Self.destructuringAssignment
    }
    @inline(always)
    mutating func isPrivateLocation(_ facade: inout JSC.JSParseFacade, _ node: Node) -> Bool { node == Self.privateDotExpr }
    @inline(always)
    mutating func isObjectOrArrayLiteral(_ facade: inout JSC.JSParseFacade, _ node: Node) -> Bool {
        node == Self.objectLiteralExpr || node == Self.arrayLiteralExpr
    }
    @inline(always)
    mutating func isFunctionCall(_ facade: inout JSC.JSParseFacade, _ node: Node) -> Bool { node == Self.callExpr }
    @inline(always)
    mutating func shouldSkipPauseLocation(_ facade: inout JSC.JSParseFacade, _ statement: Node) -> Bool { true }
    @inline(always)
    mutating func createEmptyStatement(_ facade: inout JSC.JSParseFacade, _ location: JSC.JSTokenLocation) -> Node { Self.statementResult }
    @inline(always)
    mutating func createDeclarationStatement(_ facade: inout JSC.JSParseFacade, _ location: JSC.JSTokenLocation, _ expr: Node) -> Node {
        Self.statementResult
    }
    @inline(always)
    mutating func createEmptyVarExpression(
        _ facade: inout JSC.JSParseFacade,
        _ location: JSC.JSTokenLocation,
        _ identifier: JSC.JSParseIdentifier
    ) -> Node { Self.assignmentExpr }
    @inline(always)
    mutating func createEmptyLetExpression(
        _ facade: inout JSC.JSParseFacade,
        _ location: JSC.JSTokenLocation,
        _ identifier: JSC.JSParseIdentifier
    ) -> Node { Self.assignmentExpr }
    @inline(always)
    mutating func createReturnStatement(
        _ facade: inout JSC.JSParseFacade,
        _ location: JSC.JSTokenLocation,
        _ expression: Node,
        _ start: JSC.JSTextPosition,
        _ end: JSC.JSTextPosition
    ) -> Node { Self.statementResult }
    @inline(always)
    mutating func createBreakStatement(
        _ facade: inout JSC.JSParseFacade,
        _ location: JSC.JSTokenLocation,
        _ ident: JSC.JSParseIdentifier,
        _ start: JSC.JSTextPosition,
        _ end: JSC.JSTextPosition
    ) -> Node { Self.statementResult }
    @inline(always)
    mutating func createContinueStatement(
        _ facade: inout JSC.JSParseFacade,
        _ location: JSC.JSTokenLocation,
        _ ident: JSC.JSParseIdentifier,
        _ start: JSC.JSTextPosition,
        _ end: JSC.JSTextPosition
    ) -> Node { Self.statementResult }
    @inline(always)
    mutating func createTryStatement(
        _ facade: inout JSC.JSParseFacade,
        _ location: JSC.JSTokenLocation,
        _ tryBlock: Node,
        _ catchPattern: Node,
        _ catchBlock: Node,
        _ finallyBlock: Node,
        _ catchEnvironment: JSC.JSParseEnvironment
    ) -> Node { Self.statementResult }
    @inline(always)
    mutating func createSwitchStatement(
        _ facade: inout JSC.JSParseFacade,
        _ location: JSC.JSTokenLocation,
        _ expr: Node,
        _ firstClauses: Node,
        _ defaultClause: Node,
        _ secondClauses: Node,
        _ lexicalVariables: JSC.JSParseEnvironment,
        _ functionStack: JSC.JSParseFunctionStack
    ) -> Node { Self.statementResult }
    @inline(always)
    mutating func createWhileStatement(
        _ facade: inout JSC.JSParseFacade,
        _ location: JSC.JSTokenLocation,
        _ expr: Node,
        _ statement: Node
    ) -> Node { Self.statementResult }
    @inline(always)
    mutating func createDoWhileStatement(
        _ facade: inout JSC.JSParseFacade,
        _ location: JSC.JSTokenLocation,
        _ statement: Node,
        _ expr: Node
    ) -> Node { Self.statementResult }
    @inline(always)
    mutating func createLabelStatement(
        _ facade: inout JSC.JSParseFacade,
        _ location: JSC.JSTokenLocation,
        _ ident: JSC.JSParseIdentifier,
        _ statement: Node,
        _ start: JSC.JSTextPosition,
        _ end: JSC.JSTextPosition
    ) -> Node { Self.statementResult }
    @inline(always)
    mutating func createWithStatement(
        _ facade: inout JSC.JSParseFacade,
        _ location: JSC.JSTokenLocation,
        _ expr: Node,
        _ statement: Node,
        _ start: UInt32,
        _ end: JSC.JSTextPosition
    ) -> Node { Self.statementResult }
    @inline(always)
    mutating func createThrowStatement(
        _ facade: inout JSC.JSParseFacade,
        _ location: JSC.JSTokenLocation,
        _ expr: Node,
        _ start: JSC.JSTextPosition,
        _ end: JSC.JSTextPosition
    ) -> Node { Self.statementResult }
    @inline(always)
    mutating func createDebugger(_ facade: inout JSC.JSParseFacade, _ location: JSC.JSTokenLocation) -> Node { Self.statementResult }
    @inline(always)
    mutating func createModuleName(
        _ facade: inout JSC.JSParseFacade,
        _ location: JSC.JSTokenLocation,
        _ moduleName: JSC.JSParseIdentifier
    ) -> Node { Self.moduleNameResult }
    @inline(always)
    mutating func createImportSpecifier(
        _ facade: inout JSC.JSParseFacade,
        _ location: JSC.JSTokenLocation,
        _ importedName: JSC.JSParseIdentifier,
        _ localName: JSC.JSParseIdentifier
    ) -> Node { Self.importSpecifierResult }
    @inline(always)
    mutating func createImportSpecifierList(_ facade: inout JSC.JSParseFacade) -> Node { Self.importSpecifierListResult }
    @inline(always)
    mutating func appendImportSpecifier(_ facade: inout JSC.JSParseFacade, _ specifierList: Node, _ specifier: Node) {}
    @inline(always)
    mutating func createImportAttributesList(_ facade: inout JSC.JSParseFacade) -> Node { Self.importAttributesListResult }
    @inline(always)
    mutating func appendImportAttribute(
        _ facade: inout JSC.JSParseFacade,
        _ attributesList: Node,
        _ key: JSC.JSParseIdentifier,
        _ value: JSC.JSParseIdentifier
    ) {}
    @inline(always)
    mutating func createImportDeclaration(
        _ facade: inout JSC.JSParseFacade,
        _ location: JSC.JSTokenLocation,
        _ type: JSC.ImportDeclarationNode.ImportType,
        _ importSpecifierList: Node,
        _ moduleName: Node,
        _ importAttributesList: Node
    ) -> Node { Self.statementResult }
    @inline(always)
    mutating func createExportAllDeclaration(
        _ facade: inout JSC.JSParseFacade,
        _ location: JSC.JSTokenLocation,
        _ moduleName: Node,
        _ importAttributesList: Node
    ) -> Node { Self.statementResult }
    @inline(always)
    mutating func createExportDefaultDeclaration(
        _ facade: inout JSC.JSParseFacade,
        _ location: JSC.JSTokenLocation,
        _ declaration: Node,
        _ localName: JSC.JSParseIdentifier
    ) -> Node { Self.statementResult }
    @inline(always)
    mutating func createExportLocalDeclaration(
        _ facade: inout JSC.JSParseFacade,
        _ location: JSC.JSTokenLocation,
        _ declaration: Node
    ) -> Node { Self.statementResult }
    @inline(always)
    mutating func createExportNamedDeclaration(
        _ facade: inout JSC.JSParseFacade,
        _ location: JSC.JSTokenLocation,
        _ exportSpecifierList: Node,
        _ moduleName: Node,
        _ importAttributesList: Node
    ) -> Node { Self.statementResult }
    @inline(always)
    mutating func createExportSpecifier(
        _ facade: inout JSC.JSParseFacade,
        _ location: JSC.JSTokenLocation,
        _ localName: JSC.JSParseIdentifier,
        _ exportedName: JSC.JSParseIdentifier
    ) -> Node { Self.exportSpecifierResult }
    @inline(always)
    mutating func createExportSpecifierList(_ facade: inout JSC.JSParseFacade) -> Node { Self.exportSpecifierListResult }
    @inline(always)
    mutating func appendExportSpecifier(_ facade: inout JSC.JSParseFacade, _ specifierList: Node, _ specifier: Node) {}
    @inline(always)
    mutating func appendStatement(_ facade: inout JSC.JSParseFacade, _ elements: Node, _ statement: Node) {}
    @inline(always)
    mutating func createCommaExpr(_ facade: inout JSC.JSParseFacade, _ location: JSC.JSTokenLocation, _ node: Node) -> Node {
        Self.commaExpr
    }
    @inline(always)
    mutating func appendToCommaExpr(_ facade: inout JSC.JSParseFacade, _ location: JSC.JSTokenLocation, _ tail: Node, _ next: Node) -> Node
    { Self.commaExpr }
    @inline(always)
    mutating func appendBinaryExpressionInfo(
        _ facade: inout JSC.JSParseFacade,
        _ operandStackDepth: inout Int32,
        _ current: Node,
        _ exprStart: JSC.JSTextPosition,
        _ lhs: JSC.JSTextPosition,
        _ rhs: JSC.JSTextPosition,
        _ hasAssignments: Bool
    ) {
        topBinaryExpr = topBinaryExpr == 0 ? current : Self.binaryExpr
        operandStackDepth += 1
    }
    @inline(always)
    mutating func operatorStackPop(_ facade: inout JSC.JSParseFacade, _ operatorStackDepth: inout Int32) { operatorStackDepth -= 1 }
    @inline(always)
    mutating func operatorStackShouldReduce(_ facade: inout JSC.JSParseFacade, _ precedence: Int32) -> Bool { true }
    @inline(always)
    mutating func getFromOperandStack(_ facade: inout JSC.JSParseFacade, _ i: Int32) -> BinaryOperand { topBinaryExpr }
    @inline(always)
    mutating func shrinkOperandStackBy(_ facade: inout JSC.JSParseFacade, _ operandStackDepth: inout Int32, _ amount: Int32) {
        operandStackDepth -= amount
    }
    @inline(always)
    mutating func appendBinaryOperation(
        _ facade: inout JSC.JSParseFacade,
        _ location: JSC.JSTokenLocation,
        _ operandStackDepth: inout Int32,
        _ argument2: inout Int32,
        _ lhs: BinaryOperand,
        _ rhs: BinaryOperand
    ) { operandStackDepth += 1 }
    @inline(always)
    mutating func operatorStackAppend(
        _ facade: inout JSC.JSParseFacade,
        _ operatorStackDepth: inout Int32,
        _ op: Int32,
        _ precedence: Int32
    ) { operatorStackDepth += 1 }
    @inline(always)
    mutating func popOperandStack(_ facade: inout JSC.JSParseFacade, _ argument0: inout Int32) -> Node {
        let result = topBinaryExpr
        topBinaryExpr = 0
        return result
    }
    @inline(always)
    mutating func appendUnaryToken(
        _ facade: inout JSC.JSParseFacade,
        _ tokenStackDepth: inout Int32,
        _ type: Int32,
        _ start: JSC.JSTextPosition
    ) {
        tokenStackDepth = 1
        topUnaryToken = type
    }
    @inline(always)
    mutating func unaryTokenStackLastType(_ facade: inout JSC.JSParseFacade, _ argument0: inout Int32) -> Int32 { topUnaryToken }
    @inline(always)
    mutating func unaryTokenStackLastStart(_ facade: inout JSC.JSParseFacade, _ argument0: inout Int32) -> JSC.JSTextPosition {
        JSC.JSTextPosition()
    }
    @inline(always)
    mutating func unaryTokenStackRemoveLast(_ facade: inout JSC.JSParseFacade, _ tokenStackDepth: inout Int32) { tokenStackDepth = 0 }
    @inline(always)
    mutating func unaryTokenStackDepth(_ facade: inout JSC.JSParseFacade) -> Int32 { 0 }
    @inline(always)
    mutating func setUnaryTokenStackDepth(_ facade: inout JSC.JSParseFacade, _ oldDepth: Int32) {}
    @inline(always)
    mutating func assignmentStackAppend(
        _ facade: inout JSC.JSParseFacade,
        _ assignmentStackDepth: inout Int32,
        _ node: Node,
        _ start: JSC.JSTextPosition,
        _ divot: JSC.JSTextPosition,
        _ assignmentCount: Int32,
        _ op: JSC.Operator
    ) { assignmentStackDepth = 1 }
    @inline(always)
    mutating func createAssignment(
        _ facade: inout JSC.JSParseFacade,
        _ location: JSC.JSTokenLocation,
        _ assignmentStackDepth: inout Int32,
        _ rhs: Node,
        _ initialAssignmentCount: Int32,
        _ currentAssignmentCount: Int32,
        _ lastTokenEnd: JSC.JSTextPosition
    ) -> Node {
        assignmentStackDepth = 0
        return Self.assignmentExpr
    }
    @inline(always)
    mutating func isUnderscoreProtoSetter(_ facade: inout JSC.JSParseFacade, _ property: Property) -> Bool {
        property.isUnderscoreProtoSetter
    }
    @inline(always)
    mutating func isResolve(_ facade: inout JSC.JSParseFacade, _ expr: Node) -> Bool {
        expr == Self.resolveExpr || expr == Self.resolveEvalExpr
    }
    @inline(always)
    mutating func createDestructuringAssignment(
        _ facade: inout JSC.JSParseFacade,
        _ location: JSC.JSTokenLocation,
        _ pattern: Node,
        _ initializer: Node
    ) -> Node { Self.destructuringAssignment }
    @inline(always)
    mutating func createArrayPattern(_ facade: inout JSC.JSParseFacade, _ argument0: JSC.JSTokenLocation) -> Node {
        Self.arrayDestructuring
    }
    @inline(always)
    mutating func appendArrayPatternSkipEntry(_ facade: inout JSC.JSParseFacade, _ node: Node, _ location: JSC.JSTokenLocation) {}
    @inline(always)
    mutating func appendArrayPatternEntry(
        _ facade: inout JSC.JSParseFacade,
        _ node: Node,
        _ location: JSC.JSTokenLocation,
        _ pattern: Node,
        _ defaultValue: Node
    ) {}
    @inline(always)
    mutating func appendArrayPatternRestEntry(
        _ facade: inout JSC.JSParseFacade,
        _ node: Node,
        _ location: JSC.JSTokenLocation,
        _ pattern: Node
    ) {}
    @inline(always)
    mutating func finishArrayPattern(
        _ facade: inout JSC.JSParseFacade,
        _ node: Node,
        _ divotStart: JSC.JSTextPosition,
        _ divot: JSC.JSTextPosition,
        _ divotEnd: JSC.JSTextPosition
    ) {}
    @inline(always)
    mutating func createObjectPattern(_ facade: inout JSC.JSParseFacade, _ argument0: JSC.JSTokenLocation) -> Node {
        Self.objectDestructuring
    }
    @inline(always)
    mutating func appendObjectPatternEntry(
        _ facade: inout JSC.JSParseFacade,
        _ node: Node,
        _ location: JSC.JSTokenLocation,
        _ wasString: Bool,
        _ identifier: JSC.JSParseIdentifier,
        _ pattern: Node,
        _ defaultValue: Node
    ) {}
    @inline(always)
    mutating func appendObjectPatternEntry(
        _ facade: inout JSC.JSParseFacade,
        _ node: Node,
        _ location: JSC.JSTokenLocation,
        _ propertyExpression: Node,
        _ pattern: Node,
        _ defaultValue: Node
    ) {}
    @inline(always)
    mutating func appendObjectPatternRestEntry(
        _ facade: inout JSC.JSParseFacade,
        _ node: Node,
        _ location: JSC.JSTokenLocation,
        _ pattern: Node
    ) {}
    @inline(always)
    mutating func setContainsObjectRestElement(_ facade: inout JSC.JSParseFacade, _ node: Node, _ containsRestElement: Bool) {}
    @inline(always)
    mutating func setContainsComputedProperty(_ facade: inout JSC.JSParseFacade, _ node: Node, _ containsComputedProperty: Bool) {}
    @inline(always)
    mutating func finishObjectPattern(
        _ facade: inout JSC.JSParseFacade,
        _ node: Node,
        _ divotStart: JSC.JSTextPosition,
        _ divot: JSC.JSTextPosition,
        _ divotEnd: JSC.JSTextPosition
    ) {}
    @inline(always)
    mutating func createBindingLocation(
        _ facade: inout JSC.JSParseFacade,
        _ argument0: JSC.JSTokenLocation,
        _ boundProperty: JSC.JSParseIdentifier,
        _ start: JSC.JSTextPosition,
        _ end: JSC.JSTextPosition,
        _ context: JSC.AssignmentContext
    ) -> Node { Self.bindingDestructuring }
    @inline(always)
    mutating func createRestParameter(_ facade: inout JSC.JSParseFacade, _ pattern: Node, _ numParametersToSkip: Int) -> Node {
        Self.restParameter
    }
    @inline(always)
    mutating func createAssignmentElement(
        _ facade: inout JSC.JSParseFacade,
        _ assignmentTarget: Node,
        _ start: JSC.JSTextPosition,
        _ end: JSC.JSTextPosition
    ) -> Node { Self.bindingDestructuring }
    @inline(always)
    mutating func setEndOffset(_ facade: inout JSC.JSParseFacade, _ node: Node, _ offset: Int32) {}
    @inline(always)
    mutating func endOffset(_ facade: inout JSC.JSParseFacade, _ node: Node) -> Int32 { 0 }
    @inline(always)
    mutating func setStartOffset(_ facade: inout JSC.JSParseFacade, _ node: Node, _ offset: Int32) {}
    @inline(always)
    mutating func setStartOffsetWithNode(_ facade: inout JSC.JSParseFacade, _ node: Node, _ offset: Int32) {}
    @inline(always)
    mutating func breakpointLocation(_ facade: inout JSC.JSParseFacade, _ node: Node) -> JSC.JSTextPosition { JSC.JSTextPosition() }
    @inline(always)
    mutating func propagateArgumentsUse(_ facade: inout JSC.JSParseFacade) {}
    @inline(always)
    mutating func hasArgumentsFeature(_ facade: inout JSC.JSParseFacade) -> Bool { true }
}
