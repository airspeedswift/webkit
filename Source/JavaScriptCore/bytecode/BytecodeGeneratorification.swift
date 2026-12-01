// Copyright (C) 2016 Yusuke Suzuki <utatane.tea@gmail.com>
// Copyright (C) 2016-2026 Apple Inc. All rights reserved.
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

// performGeneratorification: the generator function's body becomes a state machine. The liveness at each yield stays
// C++ (GA1, GeneratorLivenessAnalysis), read back by value.
extension BytecodeGenerator {
    private struct YieldData {
        var point = 0
        var argument = JSC.VirtualRegister()
        var liveness: [UInt32] = []
    }

    private struct Storage {
        var identifierIndex: UInt32
        var scopeOffset: UInt32
    }

    mutating func performGeneratorification(in context: inout GeneratorContext) {
        // The constructor's scan, over the stream as the generator left it.
        var enterPoint = 0
        var yields: [YieldData] = []
        var frameData: (point: Int, operands: OpCreateGeneratorFrameEnvironment.Operands)?
        var offset = 0
        let end = sink.instructionPosition(in: &context)
        while offset < end {
            let size = OpcodeSize(ofInstructionStartingWith: sink.instructionByte(at: offset, in: &context))
            switch OpcodeID(rawValue: sink.instructionByte(at: offset + size.firstOperandOffset - 1, in: &context)) {
            case .enter:
                enterPoint = offset
            case .yield:
                let bytecode = OpYield.decode(at: offset, of: &sink, context: &context)
                let index = Int(bytecode.yieldPoint)
                while index >= yields.count {
                    yields.append(YieldData())
                }
                yields[index].point = offset
                yields[index].argument = bytecode.argument
            case .createGeneratorFrameEnvironment:
                frameData = (offset, OpCreateGeneratorFrameEnvironment.decode(at: offset, of: &sink, context: &context))
            default:
                break
            }
            offset += Int(context.instructionLength(UInt32(offset)))
        }

        // We calculate the liveness at each merge point. This gives us the information which registers should be saved and resumed conservatively.
        for (index, data) in yields.enumerated() {
            JSC.bytecodeGeneratorSetYieldPoint(&context, UInt32(index), UInt32(data.point))
        }
        context.computeGeneratorLiveness(UInt32(yields.count))
        for index in yields.indices {
            let count = context.liveLocalCount(UInt32(index))
            yields[index].liveness = (0..<count).map { context.liveLocalAt(UInt32(index), $0) }
        }

        var storages: [Storage?] = []
        func storageForGeneratorLocal(_ index: UInt32, _ context: inout GeneratorContext) -> Storage {
            // We assign a symbol to a register. There is one-on-one corresponding between a register and a symbol.
            // By doing so, we allocate the specific storage to save the given register.
            // This allow us not to save all the live registers even if the registers are not overwritten from the previous resuming time.
            // It means that, the register can be retrieved even if the immediate previous op_save does not save it.
            if storages.count <= Int(index) {
                storages.append(contentsOf: repeatElement(nil, count: Int(index) + 1 - storages.count))
            }
            if let storage = storages[Int(index)] {
                return storage
            }
            let identifier = context.identifierFromIndex(index)
            let identifierIndex = context.addIdentifier(context.identifierKey(identifier))
            let scopeOffset = context.takeNextScopeOffset(generatorFrameSymbolTable)
            context.symbolTableAdd(generatorFrameSymbolTable, identifier, JSC.SymbolTableEntry(JSC.VarOffset(scopeOffset), 0))
            let storage = Storage(identifierIndex: identifierIndex, scopeOffset: scopeOffset.offset())
            storages[Int(index)] = storage
            return storage
        }

        var rewriter = BytecodeRewriter()
        let getPutInfo = JSC.GetPutInfo(JSC.DoNotThrowIfNotFound, JSC.ResolvedClosureVar, .NotInitialization, ecmaMode)

        // Setup the global switch for the generator.
        let nextToEnterPoint = enterPoint + Int(context.instructionLength(UInt32(enterPoint)))
        let switchTableIndex = context.addSwitchJumpTable()
        let state = generatorArgument(.State).virtualRegister
        context.initSimpleJumpTable(switchTableIndex, 0, UInt32(yields.count + 1), false)
        rewriter.insertFragmentBefore(nextToEnterPoint, in: &context) { fragment, context in
            OpSwitchImm.emit(into: &fragment, context: &context, tableIndex: switchTableIndex, scrutinee: state)
        }

        let scope = generatorArgument(.Frame).virtualRegister
        for data in yields {
            // Emit save sequence.
            rewriter.insertFragmentBefore(data.point, in: &context) { fragment, context in
                for index in data.liveness {
                    let storage = storageForGeneratorLocal(index, &context)
                    OpPutToScope.emit(
                        into: &fragment,
                        context: &context,
                        scope: scope,
                        var: storage.identifierIndex,
                        value: JSC.virtualRegisterForLocal(Int32(index)),
                        getPutInfo: getPutInfo,
                        symbolTableOrScopeDepth: .symbolTable(JSC.VirtualRegister(generatorFrameSymbolTableIndex)),
                        offset: storage.scopeOffset
                    )
                }
                // Insert op_ret just after save sequence.
                OpRet.emit(into: &fragment, context: &context, value: data.argument)
            }

            // Emit resume sequence.
            var valueProfiles: [UInt32] = []
            for _ in data.liveness {
                valueProfiles.append(nextValueProfileIndex(in: &context))
            }
            rewriter.replaceBytecodeWithFragment(data.point, in: &context) { fragment, context in
                for (position, index) in data.liveness.enumerated() {
                    let storage = storageForGeneratorLocal(index, &context)
                    OpGetFromScope.emit(
                        into: &fragment,
                        context: &context,
                        dst: JSC.virtualRegisterForLocal(Int32(index)),
                        scope: scope,
                        var: storage.identifierIndex,
                        getPutInfo: getPutInfo,
                        localScopeDepth: 0,
                        offset: storage.scopeOffset,
                        valueProfile: valueProfiles[position]
                    )
                }
            }
        }

        if let frameData {
            let isEmpty = context.symbolTableScopeSize(generatorFrameSymbolTable) == 0
            rewriter.replaceBytecodeWithFragment(frameData.point, in: &context) { fragment, context in
                let operands = frameData.operands
                if isEmpty {
                    // This will cause us to put jsUndefined() into the generator frame's scope value.
                    OpMov.emit(into: &fragment, context: &context, dst: operands.dst, src: operands.initialValue)
                } else {
                    OpCreateLexicalEnvironment.emit(
                        into: &fragment,
                        context: &context,
                        dst: operands.dst,
                        scope: operands.scope,
                        symbolTable: operands.symbolTable,
                        initialValue: operands.initialValue
                    )
                }
            }
        }

        // The switch's table: original offsets (jumpTable.add), then adjustJumpTargetsInFragment's relative targets.
        let targets = [nextToEnterPoint] + yields.map(\.point)
        rewriter.execute(in: &context) { rewriter, context in
            let point = BytecodeRewriter.InsertionPoint(bytecodeOffset: Int32(nextToEnterPoint), position: .before)
            for insertion in rewriter.insertionsIncludingBranch(at: point) {
                let switchOffset = rewriter.finalOffset(ofInsertion: insertion)
                for (key, target) in targets.enumerated() {
                    context.setSimpleJumpTableOffset(
                        switchTableIndex,
                        UInt32(key),
                        rewriter.adjustAbsoluteOffset(Int32(target)) - switchOffset
                    )
                }
                context.setSimpleJumpTableDefault(
                    switchTableIndex,
                    rewriter.adjustAbsoluteOffset(Int32(nextToEnterPoint)) - switchOffset
                )
            }
        }
    }
}
