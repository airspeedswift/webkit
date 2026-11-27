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

// MARK: Finally contexts

extension BytecodeGenerator {
    // emitLoad with no destination, which is the constant's register.
    private mutating func constantRegister(_ type: CompletionType, in context: inout GeneratorContext) -> RegisterID {
        guard let register = emitLoad(nil, type, in: &context) else { preconditionFailure("a constant has a register") }
        return register
    }

    private mutating func constantRegister(_ mode: JSC.JSGenGeneratorResumeMode, in context: inout GeneratorContext) -> RegisterID {
        guard let register = emitLoad(nil, mode, in: &context) else { preconditionFailure("a constant has a register") }
        return register
    }

    private mutating func constantRegister(_ value: JSC.EncodedJSValue, in context: inout GeneratorContext) -> RegisterID {
        guard let register = emitLoad(nil, value, in: &context) else { preconditionFailure("a constant has a register") }
        return register
    }

    private mutating func constantRegister(_ identifier: JSC.Identifier, in context: inout GeneratorContext) -> RegisterID {
        guard let register = emitLoad(nil, identifier, in: &context) else { preconditionFailure("a constant has a register") }
        return register
    }

    // The FinallyContext constructor: the context is the generator's until releaseFinallyContext(_:).
    mutating func newFinallyContext(finallyLabel: Label, in context: inout GeneratorContext) -> FinallyContextID {
        let completionTypeRegister = newTemporary(in: &context)
        registers.ref(completionTypeRegister)
        let completionValueRegister = newTemporary(in: &context)
        registers.ref(completionValueRegister)
        let finallyContext = FinallyContext(
            outerContext: currentFinallyContext,
            finallyLabel: finallyLabel,
            completionTypeRegister: completionTypeRegister,
            completionValueRegister: completionValueRegister
        )
        emitLoad(completionTypeRegister, .normal, in: &context)
        moveEmptyValue(completionValueRegister, in: &context)
        finallyContexts.append(finallyContext)
        return FinallyContextID(index: finallyContexts.count - 1)
    }

    // The FinallyContext destructor: its completion record's registers, then its jumps' labels.
    mutating func releaseFinallyContext(_ finallyContext: FinallyContextID) {
        precondition(finallyContext.index == finallyContexts.count - 1)
        let released = finallyContexts.removeLast()
        registers.deref(released.completionValueRegister)
        registers.deref(released.completionTypeRegister)
        for jump in released.jumps {
            sink.labels.deref(jump.targetLabel)
        }
    }

    mutating func pushFinallyControlFlowScope(_ finallyContext: FinallyContextID) {
        controlFlowScopeStack.append(.finally(lexicalScopeIndex: currentLexicalScopeIndex, finallyContext))

        finallyDepth += 1
        currentFinallyContext = finallyContext
    }

    mutating func popFinallyControlFlowScope() {
        assert(controlFlowScopeStack.last?.isFinallyScope == true)
        assert(finallyDepth > 0)
        guard let current = currentFinallyContext else { preconditionFailure("no finally context") }
        currentFinallyContext = finallyContexts[current.index].outerContext
        finallyDepth -= 1
        controlFlowScopeStack.removeLast()
    }

    mutating func emitJumpViaFinallyIfNeeded(targetLabelScopeDepth: Int32, _ jumpTarget: Label, in context: inout GeneratorContext) -> Bool
    {
        assert(Int32(labelScopeDepth) - targetLabelScopeDepth >= 0)
        var numberOfScopesToCheckForFinally = labelScopeDepth - Int(targetLabelScopeDepth)
        assert(numberOfScopesToCheckForFinally <= controlFlowScopeStack.count)
        if numberOfScopesToCheckForFinally == 0 {
            return false
        }

        var innermostFinallyContext: FinallyContextID?
        var outermostFinallyContext: FinallyContextID?
        var scopeIndex = controlFlowScopeStack.count - 1
        while numberOfScopesToCheckForFinally > 0 {
            numberOfScopesToCheckForFinally -= 1
            let scope = controlFlowScopeStack[scopeIndex]
            scopeIndex -= 1
            if case .finally(_, let finallyContext) = scope {
                if innermostFinallyContext == nil {
                    innermostFinallyContext = finallyContext
                }
                outermostFinallyContext = finallyContext
                finallyContexts[finallyContext.index].incNumberOfBreaksOrContinues()
            }
        }
        // No finallys to thread through.
        guard let outermostFinallyContext, let innermostFinallyContext else {
            return false
        }

        let jumpID = CompletionType(jumpIDForBytecodeOffset: UInt32(instructionCount(in: &context)))
        let lexicalScopeIndex = labelScopeDepthToLexicalScopeIndex(targetLabelScopeDepth)
        sink.labels.ref(jumpTarget)
        finallyContexts[outermostFinallyContext.index].registerJump(jumpID, lexicalScopeIndex: lexicalScopeIndex, targetLabel: jumpTarget)

        let innermost = finallyContexts[innermostFinallyContext.index]
        emitLoad(innermost.completionTypeRegister, jumpID, in: &context)
        emitJump(innermost.finallyLabel, in: &context)
        // We'll be jumping to a finally block.
        return true
    }

    mutating func emitReturnViaFinallyIfNeeded(_ returnRegister: RegisterID, in context: inout GeneratorContext) -> Bool {
        var innermostFinallyContext: FinallyContextID?
        for scope in controlFlowScopeStack.reversed() {
            if case .finally(_, let finallyContext) = scope {
                if innermostFinallyContext == nil {
                    innermostFinallyContext = finallyContext
                }
                finallyContexts[finallyContext.index].setHandlesReturns()
            }
        }
        // No finallys to thread through.
        guard let innermostFinallyContext else {
            return false
        }

        let innermost = finallyContexts[innermostFinallyContext.index]
        emitLoad(innermost.completionTypeRegister, .return, in: &context)
        move(innermost.completionValueRegister, returnRegister, in: &context)
        emitJump(innermost.finallyLabel, in: &context)
        // We'll be jumping to a finally block.
        return true
    }

    private mutating func emitJumpIfCompletionType(
        _ finallyContext: FinallyContext,
        is type: CompletionType,
        _ target: Label,
        jumpIfEqual: Bool,
        in context: inout GeneratorContext
    ) {
        let isType = emitEqualityOp(
            .stricteq,
            dst: newTemporary(in: &context),
            finallyContext.completionTypeRegister,
            constantRegister(type, in: &context),
            in: &context
        )
        if jumpIfEqual {
            emitJumpIfTrue(isType, target, in: &context)
        } else {
            emitJumpIfFalse(isType, target, in: &context)
        }
    }

    mutating func emitFinallyCompletion(
        _ finallyContextID: FinallyContextID,
        normalCompletionLabel: Label,
        in context: inout GeneratorContext
    ) {
        let finallyContext = finallyContexts[finallyContextID.index]
        let completionTypeRegister = finallyContext.completionTypeRegister
        let completionValueRegister = finallyContext.completionValueRegister
        if finallyContext.numberOfBreaksOrContinues > 0 || finallyContext.handlesReturns {
            emitJumpIfCompletionType(finallyContext, is: .normal, normalCompletionLabel, jumpIfEqual: true, in: &context)

            let outerContext = finallyContext.outerContext.map { finallyContexts[$0.index] }
            let numberOfJumps = finallyContext.jumps.count
            assert(outerContext != nil || numberOfJumps == Int(finallyContext.numberOfBreaksOrContinues))

            // Handle Break or Continue completions that jumps into this FinallyContext.
            for jump in finallyContext.jumps {
                let nextLabel = newLabel()
                defer { sink.labels.deref(nextLabel) }
                emitJumpIfCompletionType(finallyContext, is: jump.jumpID, nextLabel, jumpIfEqual: false, in: &context)

                // This case is for Break / Continue completions from an inner finally context
                // with a jump target that is not beyond the next outer finally context:
                //
                //     try {
                //         for (... stuff ...) {
                //             try {
                //                 continue; // Sets completionType to jumpID of top of the for loop.
                //             } finally {
                //             } // Jump to top of the for loop on completion.
                //         }
                //     } finally {
                //     }
                //
                // Since the jumpID is targetting a label that is inside the outer finally context,
                // we can jump to it directly on completion of this finally context: there is no intermediate
                // finally blocks to run. After the Break / Continue, we will contnue execution as normal.
                // So, we'll set the completionType to Normal (on behalf of the target) before we jump.
                // We can also set the completion value to undefined, but it will never be used for normal
                // completion anyway. So, we'll skip setting it.
                restoreScopeRegister(jump.targetLexicalScopeIndex, in: &context)
                emitLoad(completionTypeRegister, .normal, in: &context)
                emitJump(jump.targetLabel, in: &context)

                emitLabel(nextLabel, in: &context)
            }

            // Handle completions that take us out of this FinallyContext.
            if let outerContext {
                if finallyContext.handlesReturns {
                    let isNotReturnLabel = newLabel()
                    defer { sink.labels.deref(isNotReturnLabel) }
                    emitJumpIfCompletionType(finallyContext, is: .return, isNotReturnLabel, jumpIfEqual: false, in: &context)

                    // This case is for Return completion from an inner finally context:
                    //
                    //     try {
                    //         try {
                    //             return result; // Sets completionType to Return, and completionValue to result.
                    //         } finally {
                    //         } // Jump to outer finally on completion.
                    //     } finally {
                    //     }
                    //
                    // Since we know there's at least one outer finally context (beyond the current context),
                    // we cannot actually return from here. Instead, we pass the completionType and completionValue
                    // on to the next outer finally, and let it decide what to do next on its completion. The
                    // outer finally may or may not actual return depending on whether it encounters an abrupt
                    // completion in its body that overrrides this Return completion.
                    move(outerContext.completionTypeRegister, completionTypeRegister, in: &context)
                    move(outerContext.completionValueRegister, completionValueRegister, in: &context)
                    emitJump(outerContext.finallyLabel, in: &context)

                    emitLabel(isNotReturnLabel, in: &context)
                }

                let hasBreaksOrContinuesThatEscapeCurrentFinally = Int(finallyContext.numberOfBreaksOrContinues) > numberOfJumps
                if hasBreaksOrContinuesThatEscapeCurrentFinally {
                    let isThrowOrNormalLabel = newLabel()
                    defer { sink.labels.deref(isThrowOrNormalLabel) }
                    let isThrowOrNormal = emitBinaryOp(
                        .beloweq,
                        dst: newTemporary(in: &context),
                        completionTypeRegister,
                        constantRegister(.throw, in: &context),
                        in: &context
                    )
                    emitJumpIfTrue(isThrowOrNormal, isThrowOrNormalLabel, in: &context)

                    // A completionType above Throw means we have a Break or Continue encoded as a jumpID.
                    // We already ruled out Return above.
                    // This case is for Break / Continue completions in an inner finally context:
                    //
                    // 10: label:
                    // 11: try {
                    // 12:     try {
                    // 13:         for (... stuff ...)
                    // 14:             break label; // Sets completionType to jumpID of label.
                    // 15:     } finally {
                    // 16:     } // Jumps to outer finally on completion.
                    // 17:  } finally {
                    // 18:  }
                    //
                    // The break (line 14) says to continue execution at the label at line 10. Before we can
                    // goto line 10, the inner context's finally (line 15) needs to be run, followed by the
                    // outer context's finally (line 17). 'outerContext' being non-null above tells us that
                    // there is at least one outer finally context that we need to run after we complete the
                    // current finally. Note that unless the body of the outer finally abruptly completes in a
                    // different way, that outer finally also needs to complete with a Break / Continue to
                    // the same target label. Hence, we need to pass the jumpID in this finally's completionTypeRegister
                    // to the outer finally. The completion value for Break and Continue according to the spec
                    // is undefined, but it won't ever be used. So, we'll skip setting it.
                    //
                    // Note that all we're doing here is passing the Break / Continue completion to the next
                    // outer finally context. We don't worry about finally contexts beyond that. It is the
                    // responsibility of the next outer finally to determine what to do next at its completion,
                    // and pass on to the next outer context if present and needed.
                    move(outerContext.completionTypeRegister, completionTypeRegister, in: &context)
                    emitJump(outerContext.finallyLabel, in: &context)

                    emitLabel(isThrowOrNormalLabel, in: &context)
                }
            } else {
                // We are the outermost finally.
                if finallyContext.handlesReturns {
                    let notReturnLabel = newLabel()
                    defer { sink.labels.deref(notReturnLabel) }
                    emitJumpIfCompletionType(finallyContext, is: .return, notReturnLabel, jumpIfEqual: false, in: &context)

                    // This case is for Return completion from the outermost finally context:
                    //
                    //     try {
                    //         return result; // Sets completionType to Return, and completionValue to result.
                    //     } finally {
                    //     } // Executes the return of the completionValue.
                    //
                    // Since we know there's no outer finally context (beyond the current context) to run,
                    // we can actually execute a return for this Return completion. The value to return
                    // is whatever is in the completionValueRegister.
                    emitWillLeaveCallFrameDebugHook(in: &context)
                    emitReturn(completionValueRegister, in: &context)

                    emitLabel(notReturnLabel, in: &context)
                }
            }
        }

        // By now, we've rule out all Break / Continue / Return completions above. The only remaining
        // possibilities are Normal or Throw.
        emitJumpIfCompletionType(finallyContext, is: .throw, normalCompletionLabel, jumpIfEqual: false, in: &context)

        // We get here because we entered this finally context with Throw completionType (i.e. we have
        // an exception that we need to rethrow), and we didn't encounter a different abrupt completion
        // that overrides that incoming completionType. All we have to do here is re-throw the exception
        // captured in the completionValue.
        //
        // Note that unlike for Break / Continue / Return, we don't need to worry about outer finally
        // contexts. This is because any outer finally context (if present) will have its own exception
        // handler, which will take care of receiving the Throw completion, and re-capturing the exception
        // in its completionValue.
        emitThrow(completionValueRegister, in: &context)
    }
}

// MARK: Try ranges and exception handlers

extension BytecodeGenerator {
    // Start a try block. 'start' must have been emitted.
    mutating func pushTry(start: Label, handlerLabel: Label, _ handlerType: JSC.HandlerType) -> TryDataID {
        sink.labels.ref(handlerLabel)
        tryData.append(TryData(target: handlerLabel, handlerType: handlerType))
        let result = TryDataID(index: tryData.count - 1)

        sink.labels.ref(start)
        tryContextStack.append(TryContext(start: start, tryData: result))

        return result
    }

    // End a try block. 'end' must have been emitted.
    mutating func popTry(_ tryData: TryDataID, end: Label) {
        usesExceptions = true

        guard let tryContext = tryContextStack.popLast() else { preconditionFailure("no try context") }
        assert(tryContext.tryData == tryData)

        // The range takes over the context's reference to its start.
        sink.labels.ref(end)
        tryRanges.append(TryRange(start: tryContext.start, end: end, tryData: tryContext.tryData))
    }

    mutating func emitOutOfLineCatchHandler(
        thrownValueRegister: RegisterID,
        completionTypeRegister: RegisterID?,
        _ tryData: TryDataID,
        in context: inout GeneratorContext
    ) {
        let unused = newTemporary(in: &context)
        emitOutOfLineExceptionHandler(
            exceptionRegister: unused,
            thrownValueRegister: thrownValueRegister,
            completionTypeRegister: completionTypeRegister,
            tryData
        )
    }

    mutating func emitOutOfLineFinallyHandler(
        exceptionRegister: RegisterID,
        completionTypeRegister: RegisterID,
        _ tryData: TryDataID,
        in context: inout GeneratorContext
    ) {
        let unused = newTemporary(in: &context)
        emitOutOfLineExceptionHandler(
            exceptionRegister: exceptionRegister,
            thrownValueRegister: unused,
            completionTypeRegister: completionTypeRegister,
            tryData
        )
    }

    private mutating func emitOutOfLineExceptionHandler(
        exceptionRegister: RegisterID,
        thrownValueRegister: RegisterID,
        completionTypeRegister: RegisterID?,
        _ tryData: TryDataID
    ) {
        exceptionHandlersToEmit.append(
            CatchEntry(
                tryData: tryData,
                exceptionRegister: exceptionRegister.virtualRegister,
                thrownValueRegister: thrownValueRegister.virtualRegister,
                completionTypeRegister: completionTypeRegister?.virtualRegister ?? JSC.VirtualRegister()
            )
        )
    }

    mutating func asyncFuncParametersTryCatchWrap(in context: inout GeneratorContext, _ emitBytecode: Body) {
        var tryData: TryDataID?
        if let info = asyncFuncParametersTryCatchInfo {
            guard let catchStartLabel = info.catchStartLabel, info.thrownValue != nil else {
                preconditionFailure("no catch for the parameters")
            }
            let tryStartLabel = newEmittedLabel(in: &context)
            defer { sink.labels.deref(tryStartLabel) }
            tryData = pushTry(start: tryStartLabel, handlerLabel: catchStartLabel, .SynthesizedCatch)
        }

        emitBytecode(&self, &context)

        if let info = asyncFuncParametersTryCatchInfo, let tryData, let thrownValue = info.thrownValue {
            let tryEndLabel = newEmittedLabel(in: &context)
            defer { sink.labels.deref(tryEndLabel) }
            popTry(tryData, end: tryEndLabel)

            emitOutOfLineCatchHandler(thrownValueRegister: thrownValue, completionTypeRegister: nil, tryData, in: &context)
        }
    }

    mutating func emitThrow(_ exception: RegisterID, in context: inout GeneratorContext) {
        usesExceptions = true
        OpThrow.emit(into: &sink, context: &context, value: exception.virtualRegister)
    }

    mutating func emitThrowStaticError(_ errorType: JSC.ErrorTypeWithExtension, _ raw: RegisterID, in context: inout GeneratorContext) {
        let message = newTemporary(in: &context)
        registers.ref(message)
        defer { registers.deref(message) }
        emitToString(message, raw, in: &context)
        OpThrowStaticError.emit(into: &sink, context: &context, message: message.virtualRegister, errorType: errorType)
    }

    mutating func emitThrowStaticError(_ errorType: JSC.ErrorTypeWithExtension, message: JSC.Identifier, in context: inout GeneratorContext)
    {
        let message = constantRegister(message, in: &context)
        OpThrowStaticError.emit(into: &sink, context: &context, message: message.virtualRegister, errorType: errorType)
    }

    mutating func emitThrowReferenceError(_ message: StaticString, in context: inout GeneratorContext) {
        emitThrowStaticError(.ReferenceError, message: context.identifierFromASCII(std.string(message.description)), in: &context)
    }

    mutating func emitThrowTypeError(_ message: StaticString, in context: inout GeneratorContext) {
        emitThrowStaticError(.TypeError, message: context.identifierFromASCII(std.string(message.description)), in: &context)
    }

    mutating func emitThrowTypeError(message: JSC.Identifier, in context: inout GeneratorContext) {
        emitThrowStaticError(.TypeError, message: message, in: &context)
    }

    mutating func emitThrowRangeError(message: JSC.Identifier, in context: inout GeneratorContext) {
        emitThrowStaticError(.RangeError, message: message, in: &context)
    }

    mutating func emitThrowOutOfMemoryError(in context: inout GeneratorContext) {
        emitThrowStaticError(.OutOfMemoryError, message: context.commonIdentifier(.EmptyIdentifier), in: &context)
    }
}

// MARK: Jumps

extension BytecodeGenerator {
    mutating func emitEnter(in context: inout GeneratorContext) {
        OpEnter.emit(into: &sink, context: &context)

        if options.optimizeRecursiveTailCalls {
            // We must add the end of op_enter as a potential jump target, because the bytecode parser may decide to split its basic block
            // to have somewhere to jump to if there is a recursive tail-call that points to this function.
            // This disables peephole optimizations when an instruction is a jump target
            disablePeepholeOptimization()
        }
    }

    mutating func emitLoopHint(in context: inout GeneratorContext) {
        OpLoopHint.emit(into: &sink, context: &context)
        emitCheckTraps(in: &context)
    }

    mutating func emitJump(_ target: Label, in context: inout GeneratorContext) {
        OpJmp.emit(into: &sink, context: &context, targetLabel: sink.labels.bind(target))
    }

    mutating func emitCheckTraps(in context: inout GeneratorContext) {
        OpCheckTraps.emit(into: &sink, context: &context)
    }

    // Whether `condition` is the result of the last instruction, a temporary nothing else holds, so that the last
    // instruction can be rewound and fused into a jump.
    private mutating func canFuseLastInstruction(writing dst: Int32, into condition: RegisterID) -> Bool {
        condition.index == dst && registers.isTemporary(condition) && registers.refCount(of: condition) == 0
    }

    private mutating func lastCompareOperands(
        _ binaryOp: OpcodeID,
        in context: inout GeneratorContext
    ) -> (
        dst: Int32, lhs: JSC.VirtualRegister, rhs: JSC.VirtualRegister
    ) {
        let offset = sink.lastInstruction.offset
        switch binaryOp {
        case .less:
            let op = OpLess.decode(at: offset, of: &sink, context: &context)
            return (op.dst.offset(), op.lhs, op.rhs)
        case .lesseq:
            let op = OpLesseq.decode(at: offset, of: &sink, context: &context)
            return (op.dst.offset(), op.lhs, op.rhs)
        case .greater:
            let op = OpGreater.decode(at: offset, of: &sink, context: &context)
            return (op.dst.offset(), op.lhs, op.rhs)
        case .greatereq:
            let op = OpGreatereq.decode(at: offset, of: &sink, context: &context)
            return (op.dst.offset(), op.lhs, op.rhs)
        case .eq:
            let op = OpEq.decode(at: offset, of: &sink, context: &context)
            return (op.dst.offset(), op.lhs, op.rhs)
        case .stricteq:
            let op = OpStricteq.decode(at: offset, of: &sink, context: &context)
            return (op.dst.offset(), op.lhs, op.rhs)
        case .neq:
            let op = OpNeq.decode(at: offset, of: &sink, context: &context)
            return (op.dst.offset(), op.lhs, op.rhs)
        case .nstricteq:
            let op = OpNstricteq.decode(at: offset, of: &sink, context: &context)
            return (op.dst.offset(), op.lhs, op.rhs)
        case .below:
            let op = OpBelow.decode(at: offset, of: &sink, context: &context)
            return (op.dst.offset(), op.lhs, op.rhs)
        case .beloweq:
            let op = OpBeloweq.decode(at: offset, of: &sink, context: &context)
            return (op.dst.offset(), op.lhs, op.rhs)
        default: preconditionFailure("not a compare op")
        }
    }

    private mutating func lastTestOperands(
        _ unaryOp: OpcodeID,
        in context: inout GeneratorContext
    ) -> (dst: Int32, operand: JSC.VirtualRegister) {
        let offset = sink.lastInstruction.offset
        switch unaryOp {
        case .not:
            let op = OpNot.decode(at: offset, of: &sink, context: &context)
            return (op.dst.offset(), op.operand)
        case .eqNull:
            let op = OpEqNull.decode(at: offset, of: &sink, context: &context)
            return (op.dst.offset(), op.operand)
        case .neqNull:
            let op = OpNeqNull.decode(at: offset, of: &sink, context: &context)
            return (op.dst.offset(), op.operand)
        case .isUndefinedOrNull:
            let op = OpIsUndefinedOrNull.decode(at: offset, of: &sink, context: &context)
            return (op.dst.offset(), op.operand)
        default: preconditionFailure("not a test op")
        }
    }

    // The template fuseCompareAndJump<BinOp, JmpOp>: the compare op the last instruction is, and the jump to fuse it into.
    mutating func fuseCompareAndJump(
        _ binaryOp: OpcodeID,
        _ jumpOp: OpcodeID,
        _ condition: RegisterID,
        _ target: Label,
        swapOperands: Bool = false,
        in context: inout GeneratorContext
    ) -> Bool {
        assert(canDoPeepholeOptimization)
        var binop = lastCompareOperands(binaryOp, in: &context)
        guard canFuseLastInstruction(writing: binop.dst, into: condition) else {
            return false
        }
        rewind(in: &context)

        if swapOperands {
            swap(&binop.lhs, &binop.rhs)
        }

        let targetLabel = sink.labels.bind(target)
        let (lhs, rhs) = (binop.lhs, binop.rhs)
        switch jumpOp {
        case .jless: OpJless.emit(into: &sink, context: &context, lhs: lhs, rhs: rhs, targetLabel: targetLabel)
        case .jlesseq: OpJlesseq.emit(into: &sink, context: &context, lhs: lhs, rhs: rhs, targetLabel: targetLabel)
        case .jgreater: OpJgreater.emit(into: &sink, context: &context, lhs: lhs, rhs: rhs, targetLabel: targetLabel)
        case .jgreatereq: OpJgreatereq.emit(into: &sink, context: &context, lhs: lhs, rhs: rhs, targetLabel: targetLabel)
        case .jnless: OpJnless.emit(into: &sink, context: &context, lhs: lhs, rhs: rhs, targetLabel: targetLabel)
        case .jnlesseq: OpJnlesseq.emit(into: &sink, context: &context, lhs: lhs, rhs: rhs, targetLabel: targetLabel)
        case .jngreater: OpJngreater.emit(into: &sink, context: &context, lhs: lhs, rhs: rhs, targetLabel: targetLabel)
        case .jngreatereq: OpJngreatereq.emit(into: &sink, context: &context, lhs: lhs, rhs: rhs, targetLabel: targetLabel)
        case .jeq: OpJeq.emit(into: &sink, context: &context, lhs: lhs, rhs: rhs, targetLabel: targetLabel)
        case .jneq: OpJneq.emit(into: &sink, context: &context, lhs: lhs, rhs: rhs, targetLabel: targetLabel)
        case .jstricteq: OpJstricteq.emit(into: &sink, context: &context, lhs: lhs, rhs: rhs, targetLabel: targetLabel)
        case .jnstricteq: OpJnstricteq.emit(into: &sink, context: &context, lhs: lhs, rhs: rhs, targetLabel: targetLabel)
        case .jbelow: OpJbelow.emit(into: &sink, context: &context, lhs: lhs, rhs: rhs, targetLabel: targetLabel)
        case .jbeloweq: OpJbeloweq.emit(into: &sink, context: &context, lhs: lhs, rhs: rhs, targetLabel: targetLabel)
        default: preconditionFailure("not a compare jump")
        }
        return true
    }

    // The template fuseTestAndJmp<UnaryOp, JmpOp>.
    mutating func fuseTestAndJmp(
        _ unaryOp: OpcodeID,
        _ jumpOp: OpcodeID,
        _ condition: RegisterID,
        _ target: Label,
        in context: inout GeneratorContext
    ) -> Bool {
        assert(canDoPeepholeOptimization)
        let unop = lastTestOperands(unaryOp, in: &context)
        guard canFuseLastInstruction(writing: unop.dst, into: condition) else {
            return false
        }
        rewind(in: &context)

        let targetLabel = sink.labels.bind(target)
        switch jumpOp {
        case .jtrue: OpJtrue.emit(into: &sink, context: &context, condition: unop.operand, targetLabel: targetLabel)
        case .jeqNull: OpJeqNull.emit(into: &sink, context: &context, value: unop.operand, targetLabel: targetLabel)
        case .jneqNull: OpJneqNull.emit(into: &sink, context: &context, value: unop.operand, targetLabel: targetLabel)
        case .jundefinedOrNull: OpJundefinedOrNull.emit(into: &sink, context: &context, value: unop.operand, targetLabel: targetLabel)
        case .jnundefinedOrNull: OpJnundefinedOrNull.emit(into: &sink, context: &context, value: unop.operand, targetLabel: targetLabel)
        default: preconditionFailure("not a test jump")
        }
        return true
    }

    mutating func emitJumpIfTrue(_ condition: RegisterID, _ target: Label, in context: inout GeneratorContext) {
        if canDoPeepholeOptimization {
            let fused =
                switch lastOpcodeID {
                case .less: fuseCompareAndJump(.less, .jless, condition, target, in: &context)
                case .lesseq: fuseCompareAndJump(.lesseq, .jlesseq, condition, target, in: &context)
                case .greater: fuseCompareAndJump(.greater, .jgreater, condition, target, in: &context)
                case .greatereq: fuseCompareAndJump(.greatereq, .jgreatereq, condition, target, in: &context)
                case .eq: fuseCompareAndJump(.eq, .jeq, condition, target, in: &context)
                case .stricteq: fuseCompareAndJump(.stricteq, .jstricteq, condition, target, in: &context)
                case .neq: fuseCompareAndJump(.neq, .jneq, condition, target, in: &context)
                case .nstricteq: fuseCompareAndJump(.nstricteq, .jnstricteq, condition, target, in: &context)
                case .below: fuseCompareAndJump(.below, .jbelow, condition, target, in: &context)
                case .beloweq: fuseCompareAndJump(.beloweq, .jbeloweq, condition, target, in: &context)
                case .eqNull: fuseTestAndJmp(.eqNull, .jeqNull, condition, target, in: &context)
                case .neqNull: fuseTestAndJmp(.neqNull, .jneqNull, condition, target, in: &context)
                case .isUndefinedOrNull: fuseTestAndJmp(.isUndefinedOrNull, .jundefinedOrNull, condition, target, in: &context)
                default: false
                }
            if fused {
                return
            }
        }

        OpJtrue.emit(into: &sink, context: &context, condition: condition.virtualRegister, targetLabel: sink.labels.bind(target))
    }

    mutating func emitJumpIfFalse(_ condition: RegisterID, _ target: Label, in context: inout GeneratorContext) {
        if canDoPeepholeOptimization {
            let fused =
                switch lastOpcodeID {
                case .less: fuseCompareAndJump(.less, .jnless, condition, target, in: &context)
                case .lesseq: fuseCompareAndJump(.lesseq, .jnlesseq, condition, target, in: &context)
                case .greater: fuseCompareAndJump(.greater, .jngreater, condition, target, in: &context)
                case .greatereq: fuseCompareAndJump(.greatereq, .jngreatereq, condition, target, in: &context)
                case .eq: fuseCompareAndJump(.eq, .jneq, condition, target, in: &context)
                case .stricteq: fuseCompareAndJump(.stricteq, .jnstricteq, condition, target, in: &context)
                case .neq: fuseCompareAndJump(.neq, .jeq, condition, target, in: &context)
                case .nstricteq: fuseCompareAndJump(.nstricteq, .jstricteq, condition, target, in: &context)
                case .below: fuseCompareAndJump(.below, .jbeloweq, condition, target, swapOperands: true, in: &context)
                case .beloweq: fuseCompareAndJump(.beloweq, .jbelow, condition, target, swapOperands: true, in: &context)
                case .not: fuseTestAndJmp(.not, .jtrue, condition, target, in: &context)
                case .eqNull: fuseTestAndJmp(.eqNull, .jneqNull, condition, target, in: &context)
                case .neqNull: fuseTestAndJmp(.neqNull, .jeqNull, condition, target, in: &context)
                case .isUndefinedOrNull: fuseTestAndJmp(.isUndefinedOrNull, .jnundefinedOrNull, condition, target, in: &context)
                default: false
                }
            if fused {
                return
            }
        }

        OpJfalse.emit(into: &sink, context: &context, condition: condition.virtualRegister, targetLabel: sink.labels.bind(target))
    }

    private mutating func emitJumpIfNotLinkTimeConstant(
        _ condition: RegisterID,
        _ constant: JSC.LinkTimeConstant,
        _ target: Label,
        in context: inout GeneratorContext
    ) {
        let specialPointer = moveLinkTimeConstant(nil, constant, in: &context)
        OpJneqPtr.emit(
            into: &sink,
            context: &context,
            value: condition.virtualRegister,
            specialPointer: specialPointer.virtualRegister,
            targetLabel: sink.labels.bind(target)
        )
    }

    private mutating func emitJumpIfLinkTimeConstant(
        _ condition: RegisterID,
        _ constant: JSC.LinkTimeConstant,
        _ target: Label,
        in context: inout GeneratorContext
    ) {
        let specialPointer = moveLinkTimeConstant(nil, constant, in: &context)
        OpJeqPtr.emit(
            into: &sink,
            context: &context,
            value: condition.virtualRegister,
            specialPointer: specialPointer.virtualRegister,
            targetLabel: sink.labels.bind(target)
        )
    }

    mutating func emitJumpIfNotFunctionCall(_ condition: RegisterID, _ target: Label, in context: inout GeneratorContext) {
        emitJumpIfNotLinkTimeConstant(condition, .callFunction, target, in: &context)
    }

    mutating func emitJumpIfNotFunctionApply(_ condition: RegisterID, _ target: Label, in context: inout GeneratorContext) {
        emitJumpIfNotLinkTimeConstant(condition, .applyFunction, target, in: &context)
    }

    mutating func emitJumpIfNotReflectConstruct(_ condition: RegisterID, _ target: Label, in context: inout GeneratorContext) {
        emitJumpIfNotLinkTimeConstant(condition, .reflectConstructFunction, target, in: &context)
    }

    mutating func emitJumpIfNotEvalFunction(_ condition: RegisterID, _ target: Label, in context: inout GeneratorContext) {
        emitJumpIfNotLinkTimeConstant(condition, .evalFunction, target, in: &context)
    }

    mutating func emitJumpIfEmptyPropertyNameEnumerator(_ condition: RegisterID, _ target: Label, in context: inout GeneratorContext) {
        emitJumpIfLinkTimeConstant(condition, .emptyPropertyNameEnumerator, target, in: &context)
    }

    mutating func emitJumpIfSentinelString(_ condition: RegisterID, _ target: Label, in context: inout GeneratorContext) {
        emitJumpIfLinkTimeConstant(condition, .sentinelString, target, in: &context)
    }

    mutating func emitWideJumpIfNotFunctionHasOwnProperty(
        _ condition: RegisterID,
        _ target: Label,
        in context: inout GeneratorContext
    ) -> UInt32 {
        let specialPointer = moveLinkTimeConstant(nil, .hasOwnPropertyFunction, in: &context)
        OpJneqPtr.emit(
            into: &sink,
            context: &context,
            value: condition.virtualRegister,
            specialPointer: specialPointer.virtualRegister,
            targetLabel: sink.labels.bind(target),
            size: .wide32
        )
        return UInt32(sink.lastInstruction.offset)
    }

    mutating func recordHasOwnPropertyInForInLoop(_ forInContext: Int, branchOffset: UInt32, genericPath: Label) {
        precondition(sink.labels.isBound(genericPath))
        precondition(!sink.labels.isForward(genericPath))
        let genericPathTarget = sink.labels.location(of: genericPath)
        forInContextStack[forInContext].addHasOwnPropertyJump(branchOffset, genericPathTarget: genericPathTarget)
    }

    @discardableResult
    mutating func emitReturn(_ src: RegisterID, in context: inout GeneratorContext) -> RegisterID {
        // Normal functions and naked constructors do not handle `return` specially.
        if isConstructor && constructorKind != .Naked {
            let isDerived = constructorKind == .Extends
            let srcIsThis = src.index == thisRegister.index

            if !srcIsThis {
                let isObjectLabel = newLabel()
                defer { sink.labels.deref(isObjectLabel) }
                emitJumpIfTrue(emitIsObject(newTemporary(in: &context), src, in: &context), isObjectLabel, in: &context)

                if isDerived {
                    let isUndefinedLabel = newLabel()
                    defer { sink.labels.deref(isUndefinedLabel) }
                    emitJumpIfTrue(emitIsUndefined(newTemporary(in: &context), src, in: &context), isUndefinedLabel, in: &context)
                    emitThrowNonObjectReturnFromDerivedConstructor(in: &context)
                    emitLabel(isUndefinedLabel, in: &context)
                }

                OpRet.emit(into: &sink, context: &context, value: ensureThis(in: &context).virtualRegister)
                emitLabel(isObjectLabel, in: &context)
            }
        }

        OpRet.emit(into: &sink, context: &context, value: src.virtualRegister)
        return src
    }

    private mutating func emitThrowNonObjectReturnFromDerivedConstructor(in context: inout GeneratorContext) {
        guard case .function(let function) = scopeNode.kind else { preconditionFailure("a derived constructor is a function") }
        let className = identifier(function.identifier, in: &context)
        if let message = Optional(fromCxx: context.derivedConstructorReturnTypeErrorMessage(className)) {
            emitThrowTypeError(message: message, in: &context)
        } else {
            emitThrowTypeError("Cannot return a non-object type in the constructor of a derived class.", in: &context)
        }
    }
}

// MARK: Optional chains

extension BytecodeGenerator {
    mutating func pushOptionalChainTarget() {
        optionalChainTargetStack.append(newLabel())
    }

    mutating func pushOptionalChainTarget(_ target: Label) {
        sink.labels.ref(target)
        optionalChainTargetStack.append(target)
    }

    mutating func popOptionalChainTarget(in context: inout GeneratorContext) {
        guard let target = optionalChainTargetStack.popLast() else { preconditionFailure("no optional chain target") }
        defer { sink.labels.deref(target) }
        emitLabel(target, in: &context)
    }

    mutating func popOptionalChainTarget(_ dst: RegisterID, isDelete: Bool, in context: inout GeneratorContext) {
        let endLabel = newLabel()
        defer { sink.labels.deref(endLabel) }
        emitJump(endLabel, in: &context)
        popOptionalChainTarget(in: &context)
        if isDelete {
            emitLoad(dst, true, in: &context)
        } else {
            emitLoad(dst, GeneratorContext.encodedUndefined(), in: &context)
        }
        emitLabel(endLabel, in: &context)
    }

    mutating func discardOptionalChainTarget() {
        guard let target = optionalChainTargetStack.popLast() else { preconditionFailure("no optional chain target") }
        sink.labels.deref(target)
    }

    mutating func emitOptionalCheck(_ src: RegisterID, in context: inout GeneratorContext) {
        guard let target = optionalChainTargetStack.last else { preconditionFailure("no optional chain target") }
        emitJumpIfTrue(emitIsUndefinedOrNull(newTemporary(in: &context), src, in: &context), target, in: &context)
    }
}

// MARK: Switches

extension BytecodeGenerator {
    mutating func beginSwitch(_ scrutinee: RegisterID, _ switchType: JSC.SwitchInfo.SwitchType, in context: inout GeneratorContext) {
        switch switchType {
        case .Immediate, .ImmediateList:
            let tableIndex = context.addSwitchJumpTable()
            OpSwitchImm.emit(into: &sink, context: &context, tableIndex: tableIndex, scrutinee: scrutinee.virtualRegister)
        case .Character, .CharacterList:
            let tableIndex = context.addSwitchJumpTable()
            OpSwitchChar.emit(into: &sink, context: &context, tableIndex: tableIndex, scrutinee: scrutinee.virtualRegister)
        case .String:
            let tableIndex = context.addStringSwitchJumpTable()
            OpSwitchString.emit(into: &sink, context: &context, tableIndex: tableIndex, scrutinee: scrutinee.virtualRegister)
        default:
            preconditionFailure("a switch has a type")
        }

        switchContextStack.append(SwitchInfo(bytecodeOffset: UInt32(sink.lastInstruction.offset), switchType: switchType))
    }

    // The jump offset of a clause label, relative to the switch instruction.
    private mutating func switchOffset(of label: Label, _ switchInfo: SwitchInfo) -> Int32 {
        // We're emitting this after the clause labels should have been fixed, so
        // the labels should not be "forward" references
        assert(!sink.labels.isForward(label))
        guard case .offset(let offset) = sink.labels.bind(label, from: switchInfo.bytecodeOffset) else {
            preconditionFailure("a switch offset is relative")
        }
        return offset
    }

    // The clause's key: a number for an immediate switch, the clause's one character for a character switch.
    private mutating func switchKey(_ node: ExprID, _ switchType: JSC.SwitchInfo.SwitchType, in context: inout GeneratorContext) -> Int32 {
        switch arena[node].kind {
        case .number(let number):
            assert(switchType == .Immediate || switchType == .ImmediateList)
            return Int32(number.value)
        case .string(let string):
            assert(switchType == .Character || switchType == .CharacterList)
            return Int32(context.singleCharacter(identifier(string, in: &context)))
        default:
            preconditionFailure("a switch clause is a number or a string")
        }
    }

    mutating func endSwitch(
        _ labels: [Label],
        _ nodes: [ExprID],
        defaultLabel: Label,
        min: Int32,
        max: Int32,
        in context: inout GeneratorContext
    ) {
        guard let switchInfo = switchContextStack.popLast() else { preconditionFailure("no switch") }
        let offset = Int(switchInfo.bytecodeOffset)

        switch switchInfo.switchType {
        case .Immediate, .Character:
            let tableIndex =
                switchInfo.switchType == .Immediate
                ? OpSwitchImm.decode(at: offset, of: &sink, context: &context).tableIndex
                : OpSwitchChar.decode(at: offset, of: &sink, context: &context).tableIndex
            context.initSimpleJumpTable(tableIndex, min, UInt32(bitPattern: max &- min &+ 1), false)
            for (label, node) in zip(labels, nodes) {
                let extracted = switchKey(node, switchInfo.switchType, in: &context)
                assert(extracted >= min && extracted <= max)
                context.simpleJumpTableAdd(tableIndex, extracted &- min, switchOffset(of: label, switchInfo))
            }
            assert(!sink.labels.isForward(defaultLabel))
            context.setSimpleJumpTableDefault(tableIndex, switchOffset(of: defaultLabel, switchInfo))
        case .ImmediateList, .CharacterList:
            let tableIndex =
                switchInfo.switchType == .ImmediateList
                ? OpSwitchImm.decode(at: offset, of: &sink, context: &context).tableIndex
                : OpSwitchChar.decode(at: offset, of: &sink, context: &context).tableIndex
            var branchOffsets: [Int32] = []
            branchOffsets.reserveCapacity(labels.count * 2)
            var alreadyHandled = Set<Int32>()
            for (label, node) in zip(labels, nodes) {
                let key = switchKey(node, switchInfo.switchType, in: &context)
                // There is a chance that we may list up duplicate keys. In this case, the first one wins.
                guard alreadyHandled.insert(key).inserted else {
                    continue
                }
                branchOffsets.append(key)
                branchOffsets.append(switchOffset(of: label, switchInfo))
            }
            context.initSimpleJumpTable(tableIndex, .max, UInt32(branchOffsets.count), true)
            for (index, branchOffset) in branchOffsets.enumerated() {
                context.setSimpleJumpTableOffset(tableIndex, UInt32(index), branchOffset)
            }
            assert(!sink.labels.isForward(defaultLabel))
            context.setSimpleJumpTableDefault(tableIndex, switchOffset(of: defaultLabel, switchInfo))
        case .String:
            let tableIndex = OpSwitchString.decode(at: offset, of: &sink, context: &context).tableIndex
            for (label, node) in zip(labels, nodes) {
                guard case .string(let clause) = arena[node].kind else { preconditionFailure("a string switch clause is a string") }
                _ = context.addStringJumpTableEntry(tableIndex, identifier(clause, in: &context), switchOffset(of: label, switchInfo))
            }
            assert(!sink.labels.isForward(defaultLabel))
            context.finishStringJumpTable(tableIndex, switchOffset(of: defaultLabel, switchInfo))
        default:
            preconditionFailure("a switch has a type")
        }
    }
}

// MARK: For-in

extension BytecodeGenerator {
    mutating func emitGetPropertyEnumerator(_ dst: RegisterID, base: RegisterID, in context: inout GeneratorContext) -> RegisterID {
        OpGetPropertyEnumerator.emit(into: &sink, context: &context, dst: dst.virtualRegister, base: base.virtualRegister)
        return dst
    }

    mutating func emitEnumeratorNext(
        propertyName: RegisterID,
        mode: RegisterID,
        index: RegisterID,
        base: RegisterID,
        enumerator: RegisterID,
        in context: inout GeneratorContext
    ) {
        OpEnumeratorNext.emit(
            into: &sink,
            context: &context,
            propertyName: propertyName.virtualRegister,
            mode: mode.virtualRegister,
            index: index.virtualRegister,
            base: base.virtualRegister,
            enumerator: enumerator.virtualRegister
        )
    }

    mutating func emitEnumeratorHasOwnProperty(
        _ dst: RegisterID,
        base: RegisterID,
        mode: RegisterID,
        propertyName: RegisterID,
        index: RegisterID,
        enumerator: RegisterID,
        in context: inout GeneratorContext
    ) -> RegisterID {
        OpEnumeratorHasOwnProperty.emit(
            into: &sink,
            context: &context,
            dst: dst.virtualRegister,
            base: base.virtualRegister,
            mode: mode.virtualRegister,
            propertyName: propertyName.virtualRegister,
            index: index.virtualRegister,
            enumerator: enumerator.virtualRegister
        )
        return dst
    }

    // The C++ skips a missing local register; every Swift caller has one.
    mutating func pushForInScope(
        local: RegisterID,
        propertyName: RegisterID,
        propertyOffset: RegisterID,
        enumerator: RegisterID,
        mode: RegisterID,
        base: Variable?,
        in context: inout GeneratorContext
    ) {
        let bodyBytecodeStartOffset = UInt32(instructionCount(in: &context))
        for register in [local, propertyName, propertyOffset, enumerator, mode] {
            registers.ref(register)
        }
        forInContextStack.append(
            ForInContext(
                local: local,
                propertyName: propertyName,
                propertyOffset: propertyOffset,
                enumerator: enumerator,
                mode: mode,
                baseVariable: base,
                bodyBytecodeStartOffset: bodyBytecodeStartOffset
            )
        )
        disablePeepholeOptimization()
    }

    mutating func popForInScope(local: RegisterID, in context: inout GeneratorContext) {
        let bodyBytecodeEndOffset = UInt32(instructionCount(in: &context))
        guard let forInContext = forInContextStack.popLast() else { preconditionFailure("no for-in context") }
        forInContext.finalize(&self, bodyBytecodeEndOffset: bodyBytecodeEndOffset, in: &context)
        for register in [
            forInContext.mode, forInContext.enumerator, forInContext.propertyOffset, forInContext.propertyName, forInContext.local,
        ] {
            registers.deref(register)
        }
    }

    func findForInContext(_ property: RegisterID) -> Int? {
        forInContextStack.lastIndex { $0.local == property }
    }
}

// MARK: Iterators

extension BytecodeGenerator {
    // Reserve space for call frame.
    private mutating func reserveCallFrame(in context: inout GeneratorContext) -> [RegisterID] {
        (0..<callFrameHeaderSizeInRegisters)
            .map { _ in
                let register = newTemporary(in: &context)
                registers.ref(register)
                return register
            }
    }

    private mutating func releaseCallFrame(_ callFrame: [RegisterID]) {
        for register in callFrame {
            registers.deref(register)
        }
    }

    mutating func emitIteratorOpen(
        _ iterator: RegisterID,
        nextOrIndex: RegisterID,
        symbolIterator: RegisterID,
        iterable: inout CallArguments,
        _ node: ThrowableExpressionData,
        in context: inout GeneratorContext
    ) {
        let callFrame = reserveCallFrame(in: &context)
        defer { releaseCallFrame(callFrame) }

        if shouldEmitDebugHooks {
            emitDebugHook(.WillExecuteExpression, node.divotStart, in: &context)
        }

        emitExpressionInfo(divot: node.divot, divotStart: node.divotStart, divotEnd: node.divotEnd, in: &context)
        OpIteratorOpen.emit(
            into: &sink,
            context: &context,
            iterator: iterator.virtualRegister,
            next: nextOrIndex.virtualRegister,
            symbolIterator: symbolIterator.virtualRegister,
            iterable: iterable.thisRegister.virtualRegister,
            stackOffset: iterable.stackOffset,
            iterableValueProfile: nextValueProfileIndex(in: &context),
            iteratorValueProfile: nextValueProfileIndex(in: &context),
            nextValueProfile: nextValueProfileIndex(in: &context)
        )
    }

    mutating func emitIteratorNext(
        done: RegisterID,
        value: RegisterID,
        iterable: RegisterID,
        nextOrIndex: RegisterID,
        iterator: inout CallArguments,
        _ node: ThrowableExpressionData,
        in context: inout GeneratorContext
    ) {
        let callFrame = reserveCallFrame(in: &context)
        defer { releaseCallFrame(callFrame) }

        if shouldEmitDebugHooks {
            emitDebugHook(.WillExecuteExpression, node.divotStart, in: &context)
        }

        emitExpressionInfo(divot: node.divot, divotStart: node.divotStart, divotEnd: node.divotEnd, in: &context)
        assert(registers.isTemporary(iterable) && registers.isTemporary(nextOrIndex))
        OpIteratorNext.emit(
            into: &sink,
            context: &context,
            done: done.virtualRegister,
            value: value.virtualRegister,
            iterable: iterable.virtualRegister,
            next: nextOrIndex.virtualRegister,
            iterator: iterator.thisRegister.virtualRegister,
            stackOffset: iterator.stackOffset,
            nextResultValueProfile: nextValueProfileIndex(in: &context),
            doneValueProfile: nextValueProfileIndex(in: &context),
            valueValueProfile: nextValueProfileIndex(in: &context)
        )
    }

    private mutating func emitCallIterator(
        _ iterator: RegisterID,
        argument: RegisterID,
        _ node: ThrowableExpressionData,
        in context: inout GeneratorContext
    ) -> RegisterID {
        var arguments = CallArguments(&self, nil)
        move(arguments.thisRegister, argument, in: &context)
        emitCall(
            iterator,
            iterator,
            .noExpectedFunction,
            &arguments,
            divot: node.divot,
            divotStart: node.divotStart,
            divotEnd: node.divotEnd,
            .no,
            in: &context
        )
        arguments.release(in: &self)
        return iterator
    }

    mutating func emitGetGenericIterator(
        _ argument: RegisterID,
        _ node: ThrowableExpressionData,
        in context: inout GeneratorContext
    ) -> RegisterID {
        emitExpressionInfo(divot: node.divot, divotStart: node.divotStart, divotEnd: node.divotEnd, in: &context)
        let iterator = emitGetById(
            newTemporary(in: &context),
            base: argument,
            property: context.commonIdentifier(.IteratorSymbol),
            in: &context
        )
        registers.ref(iterator)
        defer { registers.deref(iterator) }
        _ = emitCallIterator(iterator, argument: argument, node, in: &context)
        return iterator
    }

    mutating func emitIteratorGenericNext(
        _ dst: RegisterID,
        nextMethod: RegisterID,
        iterator: RegisterID,
        _ node: ThrowableExpressionData,
        _ emitAwait: EmitAwait = .no,
        in context: inout GeneratorContext
    ) -> RegisterID {
        var nextArguments = CallArguments(&self, nil)
        move(nextArguments.thisRegister, iterator, in: &context)
        emitCall(
            dst,
            nextMethod,
            .noExpectedFunction,
            &nextArguments,
            divot: node.divot,
            divotStart: node.divotStart,
            divotEnd: node.divotEnd,
            .no,
            in: &context
        )
        if emitAwait == .yes {
            _ = self.emitAwait(dst, dst, node.divot, in: &context)
        }
        nextArguments.release(in: &self)

        let typeIsObject = newLabel()
        defer { sink.labels.deref(typeIsObject) }
        emitJumpIfTrue(emitIsObject(newTemporary(in: &context), dst, in: &context), typeIsObject, in: &context)
        emitThrowTypeError("Iterator result interface is not an object.", in: &context)
        emitLabel(typeIsObject, in: &context)
        return dst
    }

    mutating func emitIteratorGenericNextWithValue(
        _ dst: RegisterID,
        nextMethod: RegisterID,
        iterator: RegisterID,
        value: RegisterID,
        _ node: ThrowableExpressionData,
        in context: inout GeneratorContext
    ) -> RegisterID {
        var nextArguments = CallArguments(&self, nil, additionalArguments: 1)
        move(nextArguments.thisRegister, iterator, in: &context)
        move(nextArguments.argumentRegister(0), value, in: &context)
        emitCall(
            dst,
            nextMethod,
            .noExpectedFunction,
            &nextArguments,
            divot: node.divot,
            divotStart: node.divotStart,
            divotEnd: node.divotEnd,
            .no,
            in: &context
        )
        nextArguments.release(in: &self)
        return dst
    }

    mutating func emitIteratorGenericClose(
        _ iterator: RegisterID,
        _ node: ThrowableExpressionData,
        _ emitAwait: EmitAwait = .no,
        in context: inout GeneratorContext
    ) {
        let done = newLabel()
        defer { sink.labels.deref(done) }
        let returnMethod = emitGetById(
            newTemporary(in: &context),
            base: iterator,
            property: context.commonIdentifier(.ReturnKeyword),
            in: &context
        )
        registers.ref(returnMethod)
        defer { registers.deref(returnMethod) }
        emitJumpIfTrue(emitIsUndefinedOrNull(newTemporary(in: &context), returnMethod, in: &context), done, in: &context)

        let value = newTemporary(in: &context)
        registers.ref(value)
        defer { registers.deref(value) }
        var returnArguments = CallArguments(&self, nil)
        defer { returnArguments.release(in: &self) }
        move(returnArguments.thisRegister, iterator, in: &context)
        emitCall(
            value,
            returnMethod,
            .noExpectedFunction,
            &returnArguments,
            divot: node.divot,
            divotStart: node.divotStart,
            divotEnd: node.divotEnd,
            .no,
            in: &context
        )

        if emitAwait == .yes {
            _ = self.emitAwait(value, value, node.divot, in: &context)
        }

        emitJumpIfTrue(emitIsObject(newTemporary(in: &context), value, in: &context), done, in: &context)
        emitThrowTypeError("Iterator result interface is not an object.", in: &context)
        emitLabel(done, in: &context)
    }

    mutating func emitIteratorClose(
        _ iterator: RegisterID,
        nextOrIndex: RegisterID,
        iterable: RegisterID,
        _ node: ThrowableExpressionData,
        in context: inout GeneratorContext
    ) {
        let done = newLabel()
        defer { sink.labels.deref(done) }
        OpIteratorCloseCheck.emit(
            into: &sink,
            context: &context,
            iterator: iterator.virtualRegister,
            next: nextOrIndex.virtualRegister,
            iterable: iterable.virtualRegister,
            targetLabel: sink.labels.bind(done)
        )
        emitIteratorGenericClose(iterator, node, in: &context)
        emitLabel(done, in: &context)
    }

    mutating func emitAsyncIteratorOpen(
        _ iterator: RegisterID,
        next: RegisterID,
        symbolIterator: RegisterID,
        iterable: inout CallArguments,
        _ node: ThrowableExpressionData,
        in context: inout GeneratorContext
    ) {
        // Reserve space for call frame. Mirrors emitIteratorOpen.
        let callFrame = reserveCallFrame(in: &context)
        defer { releaseCallFrame(callFrame) }

        if shouldEmitDebugHooks {
            emitDebugHook(.WillExecuteExpression, node.divotStart, in: &context)
        }

        emitExpressionInfo(divot: node.divot, divotStart: node.divotStart, divotEnd: node.divotEnd, in: &context)
        OpAsyncIteratorOpen.emit(
            into: &sink,
            context: &context,
            iterator: iterator.virtualRegister,
            next: next.virtualRegister,
            symbolIterator: symbolIterator.virtualRegister,
            iterable: iterable.thisRegister.virtualRegister,
            stackOffset: iterable.stackOffset,
            iterableValueProfile: nextValueProfileIndex(in: &context),
            iteratorValueProfile: nextValueProfileIndex(in: &context),
            nextValueProfile: nextValueProfileIndex(in: &context)
        )
    }

    mutating func emitGetGenericAsyncIterator(
        _ iterator: RegisterID,
        next: RegisterID,
        subject: RegisterID,
        _ node: ThrowableExpressionData,
        in context: inout GeneratorContext
    ) {
        emitExpressionInfo(divot: node.divot, divotStart: node.divotStart, divotEnd: node.divotEnd, in: &context)
        let symbolAsyncIterator = emitGetById(
            newTemporary(in: &context),
            base: subject,
            property: context.commonIdentifier(.AsyncIteratorSymbol),
            in: &context
        )
        registers.ref(symbolAsyncIterator)
        defer { registers.deref(symbolAsyncIterator) }
        var arguments = CallArguments(&self, nil)
        defer { arguments.release(in: &self) }
        move(arguments.thisRegister, subject, in: &context)
        emitAsyncIteratorOpen(iterator, next: next, symbolIterator: symbolAsyncIterator, iterable: &arguments, node, in: &context)
    }

    mutating func emitAsyncIteratorNext(
        _ dst: RegisterID,
        next: RegisterID,
        iterator: RegisterID,
        value: RegisterID?,
        _ node: ThrowableExpressionData,
        in context: inout GeneratorContext
    ) -> RegisterID {
        // dst is allowed to alias value (emitDelegateYield's async path reuses one temporary for both):
        // value is read into the call's argument register below before dst is written by OpAsyncIteratorNext::emit.
        let nextArguments = CallArguments(&self, nil, additionalArguments: value == nil ? 0 : 1)
        defer { nextArguments.release(in: &self) }
        move(nextArguments.thisRegister, iterator, in: &context)
        if let value {
            move(nextArguments.argumentRegister(0), value, in: &context)
        }

        // Reserve space for call frame. Mirrors emitIteratorNext / emitAsyncIteratorOpen; the generic
        // branch of op_async_iterator_next makes a real next.call(iterator), so numCalleeLocals must
        // cover the callee frame header sitting below argv.
        let callFrame = reserveCallFrame(in: &context)
        defer { releaseCallFrame(callFrame) }

        emitExpressionInfo(divot: node.divot, divotStart: node.divotStart, divotEnd: node.divotEnd, in: &context)
        guard let generator = generatorRegister else { preconditionFailure("an async iteration is in a generator") }
        OpAsyncIteratorNext.emit(
            into: &sink,
            context: &context,
            dst: kill(dst, in: &context).virtualRegister,
            next: next.virtualRegister,
            iterator: nextArguments.thisRegister.virtualRegister,
            driver: generator.virtualRegister,
            hasValue: value != nil,
            stackOffset: nextArguments.stackOffset,
            valueProfile: nextValueProfileIndex(in: &context)
        )
        return dst
    }
}

// MARK: Generators and async functions

extension BytecodeGenerator {
    // JSAsyncGenerator::reasonShift; BytecodeGeneratorContext.cpp checks the value.
    private static let reasonShift: Int32 = 2

    mutating func emitYieldPoint(_ argument: RegisterID, _ reason: JSC.JSGenAsyncGeneratorSuspendReason, in context: inout GeneratorContext)
    {
        let mergePoint = newLabel()
        defer { sink.labels.deref(mergePoint) }
        let yieldPointIndex = yieldPoints
        yieldPoints += 1
        var state = Int32(yieldPointIndex) + 1
        if parseMode == .AsyncGeneratorBodyMode {
            state = (state << Self.reasonShift) | Int32(reason.rawValue)
        }
        emitGeneratorStateChange(state, in: &context)

        // Split the try range here.
        let savePoint = newEmittedLabel(in: &context)
        defer { sink.labels.deref(savePoint) }
        for index in tryContextStack.indices.reversed() {
            let tryContext = tryContextStack[index]
            // The range takes over the context's reference to its start.
            sink.labels.ref(savePoint)
            tryRanges.append(TryRange(start: tryContext.start, end: savePoint, tryData: tryContext.tryData))
            // Try range will be restared at the merge point.
            sink.labels.ref(mergePoint)
            tryContextStack[index] = TryContext(start: mergePoint, tryData: tryContext.tryData)
        }

        let savedTryContextStack = exchange(&tryContextStack, with: [])
        OpYield.emit(into: &sink, context: &context, yieldPoint: yieldPointIndex, argument: argument.virtualRegister)

        // Restore the try contexts, which start offset is updated to the merge point.
        tryContextStack = savedTryContextStack
        emitLabel(mergePoint, in: &context)

        // The body is resumed with an undefined |this| because super() may not have run when the generator was created.
        if parseMode == .AsyncArrowFunctionBodyMode && isDerivedConstructorContext && (scopeNode.usesThis || scopeNode.usesSuperProperty) {
            emitLoadThisFromArrowFunctionLexicalEnvironment(in: &context)
        }
    }

    mutating func emitGeneratorStateChange(_ state: Int32, in context: inout GeneratorContext) {
        // FIXME: It seems like this will create a lot of constants if there are many yield points. Maybe we should op_inc the old state. https://bugs.webkit.org/show_bug.cgi?id=222254
        let completedState = constantRegister(GeneratorContext.encodedNumber(state), in: &context)
        guard let generator = generatorRegister else { preconditionFailure("a yield point is in a generator") }
        let field: JSC.JSGenInternalField = JSC.isModuleParseMode(parseMode) ? .ModuleRecordState : .GeneratorState
        emitPutInternalField(generator, index: context.internalFieldIndex(field), value: completedState, in: &context)
    }

    private mutating func emitJumpIfResumeMode(_ mode: JSC.JSGenGeneratorResumeMode, _ target: Label, in context: inout GeneratorContext) {
        let isMode = emitEqualityOp(
            .stricteq,
            dst: newTemporary(in: &context),
            generatorResumeModeRegister,
            constantRegister(mode, in: &context),
            in: &context
        )
        emitJumpIfTrue(isMode, target, in: &context)
    }

    mutating func emitYield(_ argument: RegisterID, in context: inout GeneratorContext) -> RegisterID {
        // For async generators the operand is Awaited by the driver (reason Yield), not here, so there is no
        // extra yield point. `yield*` instead suspends with YieldNoAwait (see emitDelegateYield) so the driver
        // skips that await.
        emitYieldPoint(argument, .Yield, in: &context)

        let normalLabel = newLabel()
        defer { sink.labels.deref(normalLabel) }
        emitJumpIfResumeMode(.NormalMode, normalLabel, in: &context)

        let throwLabel = newLabel()
        defer { sink.labels.deref(throwLabel) }
        emitJumpIfResumeMode(.ThrowMode, throwLabel, in: &context)

        // Return.
        let returnRegister = generatorValueRegister
        registers.ref(returnRegister)
        let hasFinally = emitReturnViaFinallyIfNeeded(returnRegister, in: &context)
        if !hasFinally {
            emitReturn(returnRegister, in: &context)
        }
        registers.deref(returnRegister)

        // Throw.
        emitLabel(throwLabel, in: &context)
        emitThrow(generatorValueRegister, in: &context)

        // Normal.
        emitLabel(normalLabel, in: &context)
        return generatorValueRegister
    }

    mutating func emitAwait(
        _ dst: RegisterID,
        _ src: RegisterID,
        _ position: JSC.JSTextPosition,
        in context: inout GeneratorContext
    ) -> RegisterID {
        emitDebugHook(.WillAwait, position, data: generatorRegister, in: &context)
        emitYieldPoint(src, .Await, in: &context)

        let normalLabel = newLabel()
        defer { sink.labels.deref(normalLabel) }
        emitJumpIfResumeMode(.NormalMode, normalLabel, in: &context)
        emitThrow(generatorValueRegister, in: &context)

        emitLabel(normalLabel, in: &context)
        guard let result = move(dst, generatorValueRegister, in: &context) else { preconditionFailure("a move has a destination") }
        emitDebugHook(.DidAwait, position, data: generatorRegister, in: &context)
        return result
    }
}
