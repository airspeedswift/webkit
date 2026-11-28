//  Copyright (C) 1999-2002 Harri Porten (porten@kde.org)
//  Copyright (C) 2001 Peter Kelly (pmk@post.com)
//  Copyright (C) 2003-2022 Apple Inc. All rights reserved.
//  Copyright (C) 2007 Cameron Zwarich (cwzwarich@uwaterloo.ca)
//  Copyright (C) 2007 Maks Orlovich
//  Copyright (C) 2007 Eric Seidel <eric@webkit.org>
// Copyright (C) 2012 Igalia, S.L.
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

// NodesCodegen.cpp's destructuring: DestructuringAssignmentNode, the array and object patterns, BindingNode,
// AssignmentElementNode and RestParameterNode. The patterns' virtual members are switches over the pattern kind.

extension BytecodeGenerator {
    fileprivate func requireOperand(_ register: RegisterID?) -> RegisterID {
        guard let register else {
            preconditionFailure("the C++ dereferences a null RegisterID here")
        }
        return register
    }

    // An AssignmentElementNode's base and property name, emitted before the value is read.
    fileprivate struct BaseAndPropertyName {
        var base: RegisterID
        var propertyName: RegisterID?
    }

    // DestructuringAssignmentNode::emitBytecode
    mutating func emitDestructuringAssignmentBytecode(
        _ node: ExprID,
        _ dst: RegisterID?,
        in context: inout GeneratorContext
    ) -> RegisterID? {
        guard case .destructuringAssignment(let assignment) = arena[node].kind else {
            preconditionFailure("not a destructuring assignment")
        }
        let initializer = tempDestination(dst, in: &context)
        scratch.registers.retainUse(initializer)
        defer { scratch.registers.releaseUse(initializer) }
        guard let initializerNode = assignment.initializer else {
            preconditionFailure("the C++ dereferences a null initializer here")
        }
        emitNode(initializer, initializerNode, in: &context)
        bindValue(assignment.bindings, initializer, in: &context)
        return move(dst, initializer, in: &context)
    }

    // assignDefaultValueIfUndefined
    fileprivate mutating func assignDefaultValueIfUndefined(
        _ maybeUndefined: RegisterID,
        _ defaultValue: ExprID,
        in context: inout GeneratorContext
    ) {
        let isNotUndefined = newLabel()
        defer { sink.labels.releaseUse(isNotUndefined) }
        emitJumpIfFalse(emitIsUndefined(newTemporary(in: &context), maybeUndefined, in: &context), isNotUndefined, in: &context)
        emitNode(maybeUndefined, defaultValue, in: &context)
        emitLabel(isNotUndefined, in: &context)
    }

    // DestructuringPatternNode::bindValue
    mutating func bindValue(_ pattern: PatternID, _ value: RegisterID, in context: inout GeneratorContext) {
        switch arena[pattern].kind {
        case .array(let array):
            bindArrayPattern(array, value, in: &context)
        case .object(let object):
            bindObjectPattern(object, value, in: &context)
        case .binding(let binding):
            bindBinding(binding, value, in: &context)
        case .assignmentElement(let element):
            bindAssignmentElement(element, value, in: &context)
        case .rest:
            preconditionFailure("RestParameterNode::bindValue is unreachable")
        }
    }

    // DestructuringPatternNode::collectBoundIdentifiers
    func collectBoundIdentifiers(
        _ pattern: PatternID,
        into identifiers: inout [JSC.Identifier],
        in context: inout GeneratorContext
    ) {
        switch arena[pattern].kind {
        case .array(let array):
            var element = array.first
            while let current = element {
                let entry = arena.statementLists.arrayPatternElements[current]
                if let target = entry.pattern {
                    collectBoundIdentifiers(target, into: &identifiers, in: &context)
                }
                element = entry.next
            }
        case .object(let object):
            var element = object.first
            while let current = element {
                let entry = arena.statementLists.objectPatternElements[current]
                collectBoundIdentifiers(entry.pattern, into: &identifiers, in: &context)
                element = entry.next
            }
        case .binding(let binding):
            identifiers.append(identifier(binding.boundProperty, in: &context))
        case .rest(let rest):
            collectBoundIdentifiers(rest.pattern, into: &identifiers, in: &context)
        case .assignmentElement:
            break
        }
    }

    // DestructuringPatternNode::bindValueCanThrow
    private mutating func bindValueCanThrow(_ pattern: PatternID, in context: inout GeneratorContext) -> Bool {
        switch arena[pattern].kind {
        case .binding(let binding):
            let variable = variable(identifier(binding.boundProperty, in: &context), in: &context)
            if variable.offset.isStack() || variable.offset.isScope() {
                if binding.bindingContext != .constDeclarationStatement && variable.isReadOnly {
                    return true
                }
                if binding.bindingContext == .assignmentExpression && needsTDZCheck(variable, in: &context) {
                    return true
                }
                return false
            }

            return true
        case .assignmentElement(let element):
            if let resolve = resolveTarget(element) {
                let variable = variable(identifier(resolve.identifier, in: &context), in: &context)
                if variable.offset.isStack() || variable.offset.isScope() {
                    return variable.isReadOnly || needsTDZCheck(variable, in: &context)
                }
            }

            return true
        default:
            return true
        }
    }

    // DestructuringPatternNode::writableDirectBindingIfPossible
    private mutating func writableDirectBindingIfPossible(
        _ pattern: PatternID,
        in context: inout GeneratorContext
    )
        -> RegisterID?
    {
        switch arena[pattern].kind {
        case .binding(let binding):
            let variable = variable(identifier(binding.boundProperty, in: &context), in: &context)
            let isReadOnly = variable.isReadOnly && binding.bindingContext != .constDeclarationStatement
            if let local = variable.local {
                if binding.bindingContext == .assignmentExpression {
                    if needsTDZCheck(variable, in: &context) {
                        return nil
                    }
                }
                if isReadOnly {
                    return nil
                }
                return local
            }
            return nil
        case .assignmentElement(let element):
            guard let resolve = resolveTarget(element) else {
                return nil
            }
            let variable = variable(identifier(resolve.identifier, in: &context), in: &context)
            let isReadOnly = variable.isReadOnly
            if let local = variable.local {
                if needsTDZCheck(variable, in: &context) {
                    return nil
                }
                if isReadOnly {
                    return nil
                }
                return local
            }
            return nil
        default:
            return nil
        }
    }

    // DestructuringPatternNode::finishDirectBindingAssignment
    private mutating func finishDirectBindingAssignment(_ pattern: PatternID, in context: inout GeneratorContext) {
        switch arena[pattern].kind {
        case .binding(let binding):
            assert(writableDirectBindingIfPossible(pattern, in: &context) != nil)
            let variable = variable(identifier(binding.boundProperty, in: &context), in: &context)
            emitProfileType(
                variable.local,
                variable,
                startDivot: binding.divotStart,
                endDivot: binding.divotEnd,
                in: &context
            )
            if binding.bindingContext == .declarationStatement || binding.bindingContext == .constDeclarationStatement {
                liftTDZCheckIfPossible(variable, in: &context)
            }
        case .assignmentElement(let element):
            assert(writableDirectBindingIfPossible(pattern, in: &context) != nil)
            guard let resolve = resolveTarget(element) else {
                preconditionFailure("a direct binding is a resolve node")
            }
            let variable = variable(identifier(resolve.identifier, in: &context), in: &context)
            emitProfileType(variable.local, startDivot: element.divotStart, endDivot: element.divotEnd, in: &context)
        default:
            break
        }
    }

    private func resolveTarget(_ element: AssignmentElementPattern) -> ResolveNode? {
        if case .resolve(let resolve) = arena[element.assignmentTarget].kind { return resolve }
        return nil
    }

    private func assignmentElement(_ pattern: PatternID?) -> AssignmentElementPattern? {
        guard let pattern, case .assignmentElement(let element) = arena[pattern].kind else { return nil }
        return element
    }

    // ArrayPatternNode::bindValue
    private mutating func bindArrayPattern(_ array: ArrayPattern, _ rhs: RegisterID, in context: inout GeneratorContext) {
        guard context.isSafeToRecurse() else {
            emitThrowExpressionTooDeepException(in: &context)
            return
        }

        let iterable = requireOperand(move(tempDestination(rhs, in: &context), rhs, in: &context))
        scratch.registers.retainUse(iterable)
        defer { scratch.registers.releaseUse(iterable) }
        let iterator = newTemporary(in: &context)
        scratch.registers.retainUse(iterator)
        defer { scratch.registers.releaseUse(iterator) }
        let nextOrIndex = newTemporary(in: &context)
        scratch.registers.retainUse(nextOrIndex)
        defer { scratch.registers.releaseUse(nextOrIndex) }
        let data = array.exceptionData
        do {
            emitExpressionInfo(divot: data.divot, divotStart: data.divotStart, divotEnd: data.divotEnd, in: &context)
            let iteratorSymbol = emitGetById(
                newTemporary(in: &context),
                base: iterable,
                property: context.commonIdentifier(.IteratorSymbol),
                in: &context
            )
            scratch.registers.retainUse(iteratorSymbol)
            defer { scratch.registers.releaseUse(iteratorSymbol) }
            var args = CallArguments(&self, nil, additionalArguments: 0, in: &context)
            move(args.thisRegister, iterable, in: &context)
            emitIteratorOpen(
                iterator,
                nextOrIndex: nextOrIndex,
                symbolIterator: iteratorSymbol,
                iterable: &args,
                data,
                in: &context
            )
            args.release(in: &self)
        }

        // The elements are walked in the arena's list, as the C++ walks its vector.
        guard let first = array.first else {
            emitIteratorClose(iterator, nextOrIndex: nextOrIndex, iterable: iterable, data, in: &context)
            return
        }

        var bindValueOrDefaultValueCanThrow = false
        var cursor: ArrayPatternElementID? = first
        while let current = cursor {
            let target = arena.statementLists.arrayPatternElements[current]
            cursor = target.next
            if let pattern = target.pattern, bindValueCanThrow(pattern, in: &context) {
                bindValueOrDefaultValueCanThrow = true
                break
            }

            if let defaultValue = target.defaultValue {
                if arena[defaultValue].isConstant {
                    continue
                }
                if case .resolve(let resolve) = arena[defaultValue].kind, !getFromScopeCanThrow(resolve, in: &context) {
                    continue
                }
                bindValueOrDefaultValueCanThrow = true
                break
            }
        }

        let done = newTemporary(in: &context)
        scratch.registers.retainUse(done)
        defer { scratch.registers.releaseUse(done) }

        let state = ArrayBindingState(
            iterable: iterable,
            iterator: iterator,
            nextOrIndex: nextOrIndex,
            done: done,
            data: data,
            bindValueOrDefaultValueCanThrow: bindValueOrDefaultValueCanThrow
        )

        if bindValueOrDefaultValueCanThrow {
            _ = emitLoad(done, false, in: &context)
            emitTryWithFinallyThatDoesNotShadowException(
                emitTry: { generator, context in generator.emitArrayPatternTargets(first, state, in: &context) },
                emitFinally: { generator, context in generator.emitArrayPatternIteratorClose(state, in: &context) },
                in: &context
            )
        } else {
            emitArrayPatternTargets(first, state, in: &context)
            emitArrayPatternIteratorClose(state, in: &context)
        }
    }

    fileprivate struct ArrayBindingState {
        let iterable: RegisterID
        let iterator: RegisterID
        let nextOrIndex: RegisterID
        let done: RegisterID
        let data: ThrowableExpressionData
        let bindValueOrDefaultValueCanThrow: Bool
    }

    // The emitIteratorClose lambda of ArrayPatternNode::bindValue.
    private mutating func emitArrayPatternIteratorClose(_ state: ArrayBindingState, in context: inout GeneratorContext) {
        let iteratorClosed = newLabel()
        defer { sink.labels.releaseUse(iteratorClosed) }
        emitJumpIfTrue(state.done, iteratorClosed, in: &context)
        emitIteratorClose(state.iterator, nextOrIndex: state.nextOrIndex, iterable: state.iterable, state.data, in: &context)
        emitLabel(iteratorClosed, in: &context)
    }

    private mutating func emitArrayPatternNext(
        _ value: RegisterID,
        _ state: ArrayBindingState,
        in context: inout GeneratorContext
    ) -> CallArguments {
        var nextArgs = CallArguments(&self, nil, additionalArguments: 0, in: &context)
        move(nextArgs.thisRegister, state.iterator, in: &context)
        if state.bindValueOrDefaultValueCanThrow {
            // This implements steps 3-5 of https://tc39.es/ecma262/#sec-iteratornext and similar steps in its callers.
            // On the fast path, only IteratorNext & friends can throw, resulting in iteratorRecord.[[Done]] being set
            // to `true` and skipping IteratorClose. As an optimization, we are avoiding emitLoad() here because exception
            // handlers are not emitted on the fast path and `done` won't be checked in case of an abrupt completion.
            _ = emitLoad(state.done, true, in: &context)
        }
        emitIteratorNext(
            done: state.done,
            value: value,
            iterable: state.iterable,
            nextOrIndex: state.nextOrIndex,
            iterator: &nextArgs,
            state.data,
            in: &context
        )
        return nextArgs
    }

    // The emitBindValue lambda of ArrayPatternNode::bindValue.
    private mutating func emitArrayPatternTargets(
        _ first: ArrayPatternElementID,
        _ state: ArrayBindingState,
        in context: inout GeneratorContext
    ) {
        var cursor: ArrayPatternElementID? = first
        var nextIndex = 0
        while let current = cursor {
            let target = arena.statementLists.arrayPatternElements[current]
            cursor = target.next
            let i = nextIndex
            nextIndex += 1
            var targetBaseAndPropertyName: BaseAndPropertyName? = nil
            if let element = assignmentElement(target.pattern) {
                targetBaseAndPropertyName = emitNodesForDestructuring(element, in: &context)
            }
            defer { releaseBaseAndPropertyName(targetBaseAndPropertyName) }

            switch target.bindingType {
            case .elision, .element:
                let iterationSkipped = newLabel()
                defer { sink.labels.releaseUse(iterationSkipped) }
                if i != 0 {
                    emitJumpIfTrue(state.done, iterationSkipped, in: &context)
                }

                let value = newTemporary(in: &context)
                scratch.registers.retainUse(value)
                defer { scratch.registers.releaseUse(value) }
                do {
                    let valueIsSet = newLabel()
                    defer { sink.labels.releaseUse(valueIsSet) }
                    var nextArgs = emitArrayPatternNext(value, state, in: &context)
                    emitJumpIfFalse(state.done, valueIsSet, in: &context)
                    emitLabel(iterationSkipped, in: &context)
                    _ = emitLoad(value, GeneratorContext.encodedUndefined(), in: &context)
                    emitLabel(valueIsSet, in: &context)
                    nextArgs.release(in: &self)
                }

                if target.bindingType == .element {
                    if let defaultValue = target.defaultValue {
                        assignDefaultValueIfUndefined(value, defaultValue, in: &context)
                    }

                    if let targetBaseAndPropertyName, let element = assignmentElement(target.pattern) {
                        bindValueWithEmittedNodes(element, targetBaseAndPropertyName, value, in: &context)
                    } else if let pattern = target.pattern {
                        bindValue(pattern, value, in: &context)
                    }
                }

            case .restElement:
                let array = emitNewArray(
                    newTemporary(in: &context),
                    nil,
                    length: 0,
                    recommendedIndexingType: JSC.ArrayWithUndecided,
                    in: &context
                )
                scratch.registers.retainUse(array)
                defer { scratch.registers.releaseUse(array) }

                let iterationDone = newLabel()
                defer { sink.labels.releaseUse(iterationDone) }
                if i != 0 {
                    emitJumpIfTrue(state.done, iterationDone, in: &context)
                }

                let index = newTemporary(in: &context)
                scratch.registers.retainUse(index)
                defer { scratch.registers.releaseUse(index) }
                _ = emitLoad(index, GeneratorContext.encodedNumber(Int32(0)), in: &context)
                let loopStart = newLabel()
                defer { sink.labels.releaseUse(loopStart) }
                emitLabel(loopStart, in: &context)
                emitLoopHint(in: &context)

                let value = newTemporary(in: &context)
                scratch.registers.retainUse(value)
                defer { scratch.registers.releaseUse(value) }
                do {
                    var nextArgs = emitArrayPatternNext(value, state, in: &context)
                    emitJumpIfTrue(state.done, iterationDone, in: &context)
                    nextArgs.release(in: &self)
                }

                _ = emitDirectPutByVal(array, property: index, value: value, in: &context)
                _ = emitInc(index, in: &context)
                emitJump(loopStart, in: &context)

                emitLabel(iterationDone, in: &context)
                if let targetBaseAndPropertyName, let element = assignmentElement(target.pattern) {
                    bindValueWithEmittedNodes(element, targetBaseAndPropertyName, array, in: &context)
                } else if let pattern = target.pattern {
                    bindValue(pattern, array, in: &context)
                }
            }
        }
    }

    // ObjectPatternNode::bindValue
    private mutating func bindObjectPattern(_ object: ObjectPattern, _ rhs: RegisterID, in context: inout GeneratorContext) {
        guard context.isSafeToRecurse() else {
            emitThrowExpressionTooDeepException(in: &context)
            return
        }

        // The properties are walked in the arena's list, as the C++ walks its vector.
        var firstPropertyName: JSC.Identifier? = nil
        if let first = object.first {
            let firstTarget = arena.statementLists.objectPatternElements[first]
            if firstTarget.propertyExpression == nil && !firstTarget.propertyName.isNull {
                let name = identifier(firstTarget.propertyName, in: &context)
                if !name.isPrivateName() {
                    firstPropertyName = name
                }
            }
        }
        emitRequireObjectCoercibleForDestructuring(rhs, propertyName: firstPropertyName, in: &context)

        var preservedTDZStack = PreservedTDZStack()
        preserveTDZStack(&preservedTDZStack)

        do {
            var restElementBase: RegisterID? = nil
            var restElementPropertyName: RegisterID? = nil
            var newObject: RegisterID? = nil
            defer {
                if let restElementBase { scratch.registers.releaseUse(restElementBase) }
                if let restElementPropertyName { scratch.registers.releaseUse(restElementPropertyName) }
                if let newObject { scratch.registers.releaseUse(newObject) }
            }
            var excludedList: [JSC.Identifier] = []
            var args: CallArguments? = nil
            // The registers of args, which the computed keys are written into.
            var restArgumentRegisters: [RegisterID] = []
            var numberOfComputedProperties: UInt32 = 0
            var indexInArguments = 2
            if object.containsRestElement {
                if object.containsComputedProperty {
                    var cursor = object.first
                    while let current = cursor {
                        let target = arena.statementLists.objectPatternElements[current]
                        cursor = target.next
                        if target.bindingType == .element && target.propertyExpression != nil {
                            numberOfComputedProperties += 1
                        }
                    }
                }
                restElementBase = newTemporary(in: &context)
                scratch.registers.retainUse(requireOperand(restElementBase))
                restElementPropertyName = newTemporary(in: &context)
                scratch.registers.retainUse(requireOperand(restElementPropertyName))
                newObject = newTemporary(in: &context)
                scratch.registers.retainUse(requireOperand(newObject))
                let restArguments = CallArguments(
                    &self,
                    nil,
                    additionalArguments: UInt32(indexInArguments) + numberOfComputedProperties,
                    in: &context
                )
                restArgumentRegisters = restArguments.argv
                args = consume restArguments
            }

            var cursor = object.first
            while let current = cursor {
                let target = arena.statementLists.objectPatternElements[current]
                cursor = target.next
                if target.bindingType == .element {
                    // If the destructuring becomes get_by_id and mov, then we should store results directly to the local's binding.
                    // From
                    //     get_by_id          dst:loc10, base:loc9, property:0
                    //     mov                dst:loc6, src:loc10
                    // To
                    //     get_by_id          dst:loc6, base:loc9, property:0
                    func directBindingIfPossible(
                        _ generator: inout BytecodeGenerator,
                        _ context: inout GeneratorContext
                    )
                        -> RegisterID?
                    {
                        // The following pattern is possible. In that case, after setting |data| local variable, we need to store property name into the set.
                        // So, old property name |data| result must be kept before setting it into |data|.
                        //     ({ [data]: data, ...obj } = object);
                        if object.containsRestElement && object.containsComputedProperty && target.propertyExpression != nil {
                            return nil
                        }
                        // default value can include a reference to local variable. So filling value to a local variable can differ result.
                        // We give up fast path if default value includes non constant.
                        // For example,
                        //     ({ data = data } = object);
                        if let defaultValue = target.defaultValue, !generator.arena[defaultValue].isConstant {
                            return nil
                        }
                        return generator.writableDirectBindingIfPossible(target.pattern, in: &context)
                    }

                    let directBinding = directBindingIfPossible(&self, &context)
                    let temp = directBinding ?? newTemporary(in: &context)
                    scratch.registers.retainUse(temp)
                    defer { scratch.registers.releaseUse(temp) }

                    var targetBaseAndPropertyName: BaseAndPropertyName? = nil
                    defer { releaseBaseAndPropertyName(targetBaseAndPropertyName) }
                    if let propertyExpression = target.propertyExpression {
                        var propertyName: RegisterID? = nil
                        defer { if let propertyName { scratch.registers.releaseUse(propertyName) } }
                        if object.containsRestElement {
                            propertyName = emitNodeForProperty(
                                restArgumentRegisters[indexInArguments + 1],
                                propertyExpression,
                                in: &context
                            )
                        } else {
                            propertyName = emitNodeForProperty(propertyExpression, in: &context)
                        }
                        if let propertyName { scratch.registers.retainUse(propertyName) }
                        if !arena[propertyExpression].isNumber && !arena[propertyExpression].isString {
                            // ToPropertyKey(Number | String) does not have side-effect.
                            // And for Number case, passing it to GetByVal is better for performance.
                            let keyDestination =
                                object.containsRestElement
                                ? restArgumentRegisters[indexInArguments + 1] : newTemporary(in: &context)
                            let key = emitToPropertyKeyOrNumber(keyDestination, requireOperand(propertyName), in: &context)
                            scratch.registers.retainUse(key)
                            if let old = propertyName { scratch.registers.releaseUse(old) }
                            propertyName = key
                        }
                        if object.containsRestElement {
                            indexInArguments += 1
                        }
                        if let element = assignmentElement(target.pattern) {
                            targetBaseAndPropertyName = emitNodesForDestructuring(element, in: &context)
                        }
                        _ = emitGetByVal(temp, base: rhs, property: requireOperand(propertyName), in: &context)
                    } else {
                        if let element = assignmentElement(target.pattern) {
                            targetBaseAndPropertyName = emitNodesForDestructuring(element, in: &context)
                        }
                        let propertyName = identifier(target.propertyName, in: &context)
                        if let optionalIndex = Optional(fromCxx: context.parseIndex(propertyName)) {
                            let propertyIndex = requireOperand(
                                emitLoad(nil, GeneratorContext.encodedNumber(optionalIndex), in: &context)
                            )
                            scratch.registers.retainUse(propertyIndex)
                            defer { scratch.registers.releaseUse(propertyIndex) }
                            _ = emitGetByVal(temp, base: rhs, property: propertyIndex, in: &context)
                        } else {
                            _ = emitGetById(temp, base: rhs, property: propertyName, in: &context)
                        }
                        if object.containsRestElement {
                            excludedList.append(propertyName)
                        }
                    }

                    if let defaultValue = target.defaultValue {
                        assignDefaultValueIfUndefined(temp, defaultValue, in: &context)
                    }

                    if directBinding != nil {
                        assert(targetBaseAndPropertyName == nil)
                        assert(directBindingIfPossible(&self, &context) != nil)
                        finishDirectBindingAssignment(target.pattern, in: &context)
                    } else if let targetBaseAndPropertyName, let element = assignmentElement(target.pattern) {
                        bindValueWithEmittedNodes(element, targetBaseAndPropertyName, temp, in: &context)
                    } else {
                        bindValue(target.pattern, temp, in: &context)
                    }
                } else {
                    assert(target.bindingType == .restElement)
                    assert(target.next == nil)
                    let newObjectRegister = requireOperand(newObject)

                    var targetBaseAndPropertyName: BaseAndPropertyName? = nil
                    defer { releaseBaseAndPropertyName(targetBaseAndPropertyName) }
                    if let element = assignmentElement(target.pattern) {
                        targetBaseAndPropertyName = emitNodesForDestructuring(
                            element,
                            base: restElementBase,
                            propertyName: restElementPropertyName,
                            in: &context
                        )
                    }

                    _ = emitNewObject(newObjectRegister, in: &context)

                    // load and call @copyDataProperties
                    let copyDataProperties = moveLinkTimeConstant(nil, .copyDataProperties, in: &context)
                    scratch.registers.retainUse(copyDataProperties)
                    defer { scratch.registers.releaseUse(copyDataProperties) }

                    // This must be non-tail-call because @copyDataProperties accesses caller-frame.
                    guard var callArguments = args.take() else {
                        preconditionFailure("a rest element allocates the call's arguments")
                    }
                    move(callArguments.thisRegister, newObjectRegister, in: &context)
                    move(callArguments.argumentRegister(0), rhs, in: &context)
                    _ = emitLoad(callArguments.argumentRegister(1), excludedList: excludedList, in: &context)
                    excludedList.removeAll()
                    emitCallIgnoreResult(
                        newTemporary(in: &context),
                        copyDataProperties,
                        .noExpectedFunction,
                        &callArguments,
                        divot: object.exceptionData.divot,
                        divotStart: object.exceptionData.divotStart,
                        divotEnd: object.exceptionData.divotEnd,
                        .no,
                        in: &context
                    )
                    args = consume callArguments

                    if let targetBaseAndPropertyName, let element = assignmentElement(target.pattern) {
                        bindValueWithEmittedNodes(element, targetBaseAndPropertyName, newObjectRegister, in: &context)
                    } else {
                        bindValue(target.pattern, newObjectRegister, in: &context)
                    }
                }
            }
            if var restArguments = args.take() {
                restArguments.release(in: &self)
            }
        }

        restoreTDZStack(preservedTDZStack)
    }

    // BindingNode::bindValue
    private mutating func bindBinding(_ binding: BindingPattern, _ value: RegisterID, in context: inout GeneratorContext) {
        let variable = variable(identifier(binding.boundProperty, in: &context), in: &context)
        let bindingContext = binding.bindingContext
        let isReadOnly =
            variable.isReadOnly && bindingContext != .constDeclarationStatement && !bindingContext.isUsingOrAwaitUsing
        if let local = variable.local {
            if bindingContext == .assignmentExpression {
                emitTDZCheckIfNecessary(variable, local, nil, in: &context)
            }
            if isReadOnly {
                _ = emitReadOnlyExceptionIfNeeded(variable, in: &context)
                return
            }
            move(local, value, in: &context)
            emitProfileType(local, variable, startDivot: binding.divotStart, endDivot: binding.divotEnd, in: &context)
            if bindingContext.isUsingOrAwaitUsing {
                emitPrepareDisposable(
                    local,
                    divot: binding.divotStart,
                    isAsync: bindingContext == .awaitUsingDeclarationStatement,
                    in: &context
                )
            }
            if bindingContext != .assignmentExpression {
                liftTDZCheckIfPossible(variable, in: &context)
            }
            return
        }
        if ecmaMode.isStrict() {
            emitExpressionInfo(divot: binding.divotEnd, divotStart: binding.divotStart, divotEnd: binding.divotEnd, in: &context)
        }
        let scope = emitResolveScope(nil, variable, in: &context)
        if let scope { scratch.registers.retainUse(scope) }
        defer { if let scope { scratch.registers.releaseUse(scope) } }
        emitExpressionInfo(divot: binding.divotEnd, divotStart: binding.divotStart, divotEnd: binding.divotEnd, in: &context)
        if bindingContext == .assignmentExpression {
            emitTDZCheckIfNecessary(variable, nil, scope, in: &context)
        }
        if isReadOnly {
            _ = emitReadOnlyExceptionIfNeeded(variable, in: &context)
            return
        }
        _ = emitPutToScope(
            scope,
            variable,
            value: value,
            ecmaMode.isStrict() ? JSC.ThrowIfNotFound : JSC.DoNotThrowIfNotFound,
            initializationMode(for: bindingContext),
            in: &context
        )
        emitProfileType(value, variable, startDivot: binding.divotStart, endDivot: binding.divotEnd, in: &context)
        if bindingContext.isUsingOrAwaitUsing {
            emitPrepareDisposable(
                value,
                divot: binding.divotStart,
                isAsync: bindingContext == .awaitUsingDeclarationStatement,
                in: &context
            )
        }
        if bindingContext != .assignmentExpression {
            liftTDZCheckIfPossible(variable, in: &context)
        }
    }

    // AssignmentElementNode::emitNodesForDestructuring. The pair holds a reference on each register it returns.
    private mutating func emitNodesForDestructuring(
        _ element: AssignmentElementPattern,
        base suggestedBase: RegisterID? = nil,
        propertyName suggestedPropertyName: RegisterID? = nil,
        in context: inout GeneratorContext
    ) -> BaseAndPropertyName? {
        switch arena[element.assignmentTarget].kind {
        case .dotAccessor(let node):
            let base = suggestedBase ?? newTemporary(in: &context)
            scratch.registers.retainUse(base)
            emitNode(base, node.base, in: &context)
            emitExpressionInfo(divot: element.divotEnd, divotStart: element.divotStart, divotEnd: element.divotEnd, in: &context)

            return BaseAndPropertyName(base: base, propertyName: nil)

        case .bracketAccessor(let node):
            let base = suggestedBase ?? newTemporary(in: &context)
            scratch.registers.retainUse(base)
            let propertyName = suggestedPropertyName ?? newTemporary(in: &context)
            scratch.registers.retainUse(propertyName)

            emitNode(base, node.base, in: &context)
            emitNodeForProperty(propertyName, node.subscript, in: &context)
            emitExpressionInfo(divot: element.divotEnd, divotStart: element.divotStart, divotEnd: element.divotEnd, in: &context)

            return BaseAndPropertyName(base: base, propertyName: propertyName)

        default:
            return nil
        }
    }

    private mutating func releaseBaseAndPropertyName(_ pair: BaseAndPropertyName?) {
        guard let pair else { return }
        scratch.registers.releaseUse(pair.base)
        if let propertyName = pair.propertyName { scratch.registers.releaseUse(propertyName) }
    }

    // AssignmentElementNode::bindValueWithEmittedNodes
    private mutating func bindValueWithEmittedNodes(
        _ element: AssignmentElementPattern,
        _ pair: BaseAndPropertyName,
        _ value: RegisterID,
        in context: inout GeneratorContext
    ) {
        switch arena[element.assignmentTarget].kind {
        case .dotAccessor(let node):
            _ = emitPutProperty(node, at: arena[element.assignmentTarget].position, base: pair.base, value: value, in: &context)
            emitProfileType(value, startDivot: element.divotStart, endDivot: element.divotEnd, in: &context)
        case .bracketAccessor(let node):
            if arena[node.base].isSuperNode {
                let thisValue = ensureThis(in: &context)
                scratch.registers.retainUse(thisValue)
                defer { scratch.registers.releaseUse(thisValue) }
                _ = emitPutByVal(
                    pair.base,
                    thisValue: thisValue,
                    property: requireOperand(pair.propertyName),
                    value: value,
                    in: &context
                )
            } else {
                _ = emitPutByVal(pair.base, property: requireOperand(pair.propertyName), value: value, in: &context)
            }
            emitProfileType(value, startDivot: element.divotStart, endDivot: element.divotEnd, in: &context)
        default:
            break
        }
    }

    // AssignmentElementNode::bindValue
    private mutating func bindAssignmentElement(
        _ element: AssignmentElementPattern,
        _ value: RegisterID,
        in context: inout GeneratorContext
    ) {
        switch arena[element.assignmentTarget].kind {
        case .resolve(let lhs):
            let variable = variable(identifier(lhs.identifier, in: &context), in: &context)
            let isReadOnly = variable.isReadOnly
            if let local = variable.local {
                emitTDZCheckIfNecessary(variable, local, nil, in: &context)

                if isReadOnly {
                    _ = emitReadOnlyExceptionIfNeeded(variable, in: &context)
                } else {
                    move(local, value, in: &context)
                    emitProfileType(local, startDivot: element.divotStart, endDivot: element.divotEnd, in: &context)
                }
                return
            }
            if ecmaMode.isStrict() {
                emitExpressionInfo(
                    divot: element.divotEnd,
                    divotStart: element.divotStart,
                    divotEnd: element.divotEnd,
                    in: &context
                )
            }
            let scope = emitResolveScope(nil, variable, in: &context)
            if let scope { scratch.registers.retainUse(scope) }
            defer { if let scope { scratch.registers.releaseUse(scope) } }
            emitTDZCheckIfNecessary(variable, nil, scope, in: &context)
            if isReadOnly {
                let threwException = emitReadOnlyExceptionIfNeeded(variable, in: &context)
                if threwException {
                    return
                }
            }
            emitExpressionInfo(divot: element.divotEnd, divotStart: element.divotStart, divotEnd: element.divotEnd, in: &context)
            if !isReadOnly {
                _ = emitPutToScope(
                    scope,
                    variable,
                    value: value,
                    ecmaMode.isStrict() ? JSC.ThrowIfNotFound : JSC.DoNotThrowIfNotFound,
                    .NotInitialization,
                    in: &context
                )
                emitProfileType(value, variable, startDivot: element.divotStart, endDivot: element.divotEnd, in: &context)
            }
        case .dotAccessor(let lhs):
            let base = requireOperand(
                emitNodeForLeftHandSide(lhs.base, rightHasAssignments: true, rightIsPure: false, in: &context)
            )
            defer { scratch.registers.releaseUse(base) }
            emitExpressionInfo(divot: element.divotEnd, divotStart: element.divotStart, divotEnd: element.divotEnd, in: &context)
            _ = emitPutProperty(lhs, at: arena[element.assignmentTarget].position, base: base, value: value, in: &context)
            emitProfileType(value, startDivot: element.divotStart, endDivot: element.divotEnd, in: &context)
        case .bracketAccessor(let lhs):
            let base = requireOperand(
                emitNodeForLeftHandSide(lhs.base, rightHasAssignments: true, rightIsPure: false, in: &context)
            )
            defer { scratch.registers.releaseUse(base) }
            let property = requireOperand(
                emitNodeForLeftHandSideForProperty(lhs.subscript, rightHasAssignments: true, rightIsPure: false, in: &context)
            )
            defer { scratch.registers.releaseUse(property) }
            emitExpressionInfo(divot: element.divotEnd, divotStart: element.divotStart, divotEnd: element.divotEnd, in: &context)
            if arena[lhs.base].isSuperNode {
                let thisValue = ensureThis(in: &context)
                scratch.registers.retainUse(thisValue)
                defer { scratch.registers.releaseUse(thisValue) }
                _ = emitPutByVal(base, thisValue: thisValue, property: property, value: value, in: &context)
            } else {
                _ = emitPutByVal(base, property: property, value: value, in: &context)
            }
            emitProfileType(value, startDivot: element.divotStart, endDivot: element.divotEnd, in: &context)
        default:
            break
        }
    }

    // RestParameterNode::emit
    mutating func emitRestParameter(_ pattern: PatternID, in context: inout GeneratorContext) {
        guard case .rest(let rest) = arena[pattern].kind else {
            preconditionFailure("not a rest parameter")
        }
        if let directBinding = writableDirectBindingIfPossible(rest.pattern, in: &context) {
            _ = emitRestParameter(directBinding, numParametersToSkip: rest.numParametersToSkip, in: &context)
            finishDirectBindingAssignment(rest.pattern, in: &context)
            return
        }
        let temp = newTemporary(in: &context)
        scratch.registers.retainUse(temp)
        defer { scratch.registers.releaseUse(temp) }
        _ = emitRestParameter(temp, numParametersToSkip: rest.numParametersToSkip, in: &context)
        bindValue(rest.pattern, temp, in: &context)
    }
}
