# Copyright (C) 2026 Apple Inc. All rights reserved.
#
# Redistribution and use in source and binary forms, with or without
# modification, are permitted provided that the following conditions
# are met:
# 1. Redistributions of source code must retain the above copyright
#    notice, this list of conditions and the following disclaimer.
# 2. Redistributions in binary form must reproduce the above copyright
#    notice, this list of conditions and the following disclaimer in the
#    documentation and/or other materials provided with the distribution.
#
# THIS SOFTWARE IS PROVIDED BY APPLE INC. AND ITS CONTRIBUTORS ``AS IS''
# AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO,
# THE IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR
# PURPOSE ARE DISCLAIMED. IN NO EVENT SHALL APPLE INC. OR ITS CONTRIBUTORS
# BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR
# CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF
# SUBSTITUTE GOODS OR SERVICES; LOSS OF USE, DATA, OR PROFITS; OR BUSINESS
# INTERRUPTION) HOWEVER CAUSED AND ON ANY THEORY OF LIABILITY, WHETHER IN
# CONTRACT, STRICT LIABILITY, OR TORT (INCLUDING NEGLIGENCE OR OTHERWISE)
# ARISING IN ANY WAY OUT OF THE USE OF THIS SOFTWARE, EVEN IF ADVISED OF
# THE POSSIBILITY OF SUCH DAMAGE.

require "ast"
require "set"

# WK_SWIFT_LLINT_COMPILE_OUT: compile out the bodies of opcode handlers that run as
# Swift handlers instead. Used only when asm.rb is given --swift-llint-compile-out=<file>; without it nothing
# here runs and the generated code is the normal one.
#
# <file> lists handler labels, one per line, without the leading underscore (llint_op_add,
# llint_op_add_wide16, ...); '#' starts a comment. A listed label is no longer an entry point: it stays (its opcode
# map entry is no longer filled from it, see below, and installSwiftLLIntHandlers puts the Swift handler there) but
# is followed by one trap instruction, so a hand-back that
# should no longer exist traps instead of running stale asm. Then, in the region a listed handler owns (from its
# label to the next handler label, i.e. including the glue labels after its body such as _js_trampoline_<op> and
# _<op>_return_location), every instruction and local label that nothing else reaches is removed. "Reaches" is
# computed over the whole sequence: the roots are every Label that is not listed and every node outside the owned
# regions; control falls through to the next node unless the instruction is terminal (jmp, ret: offlineasm's own
# definition; break, a trap), and every local label an instruction names is reached (conservatively, whatever the
# instruction does with it). So a call opcode keeps exactly its call instruction and return location and what they
# use, its slow path (reached only from the removed body) goes, and nothing outside the owned regions changes.
# Falling through from kept code into a listed label is an error.
#
# An entry naming an IPInt slot (ipint_<op>: the label _ipint_<op> of InPlaceInterpreter64.asm) is compiled out the
# same way, its region ending at the next _ipint_ label, except that the slot branches to the Swift handler
# _swift_ipint_<op> instead of trapping (IPInt dispatches by address, base + opcode * alignIPInt, so the slot must
# stay); and _swift_ipint_dispatch_base is exported at _ipint_unreachable for the Swift handlers' dispatch.
#
# This runs after the offsets are resolved (buildOffsetsMap walks the whole AST and the offsets extractor was
# built from the whole source), so removing code here cannot shift any offset.

SWIFT_LLINT_COMPILE_OUT_TRAP = "brk #0x5c1d"

# A line "<label> =swift" compiles the label out like the others, but leaves it as a branch to its Swift entry,
# _swift_llint_entry_<label>, instead of a trap: for a label that asm still kept names directly (the throw
# trampoline, which vmEntry's llint_call_javascript and llint_default_call_trampoline jumped to; no line uses it since
# vmEntry and llint_entry went to Swift and C++).
$swiftLLIntRedirects = Set.new
# A line "<label> =drop" compiles the label out and does not emit it at all: for a global C symbol that Swift now
# defines under the same name (vmEntry, which C++ calls directly), where a trap or a branch would be a
# duplicate symbol. Nothing kept may name it.
$swiftLLIntDrops = Set.new
# A line "<label> =export" does not compile anything out: it exports the asm label as _swift_<label> (global,
# private extern, .alt_entry) so the Swift handlers can branch to an asm glue label that is otherwise local to the
# asm (_ipint_operation_call_exception, the IPInt's C-call exception tail). The label may be a local one
# (.ipint_call_common, which the call opcodes jump to), named without the macro-scope prefix offlineasm gives
# it (_wasmScope__ipint_call_common here; jsc_llint_wasmScope__ipint_call_common_LowLevelInterpreter_asm_3008 in the
# output);
# it must then name exactly one local label, and it is a reachability root, since only Swift branches to it.
$swiftLLIntExports = Set.new
# A line "<label> =region" compiles out an out-of-line block that a listed handler alone branches to: the local label
# (named like an =export one, without the macro-scope prefix) owns the code from it to the next top-level local label
# or global label, the labels of the macro expansions inside it included, and whatever in that region nothing kept
# reaches is removed, as in a handler's region (so a region that runs on too far still keeps everything kept code
# reaches). A macro expansion's label is <macro>__<label>, with the expansion's number somewhere unless it is the
# macro's first expansion: loadStoreMakePointerSlow__done, 940_loadStoreMakePointerSlow__done,
# loadStoreMakePointerSlow__decodeLEBVarUInt32__decodeMultiByteLEBVarUInt32__941_decodeMultiByteLEBVarUInt__loop.
# A region ends at a local label with no "__" once swiftLLIntLocalLabelBase has taken off its first "<word>__", which
# is the top-level label's form only inside a macro scope (_wasmScope__ipint_i32_load_mem_slow_path): outside any scope
# that strips a macro label's own "<macro>__" (_mac__x becomes x) and ends the region early, which only keeps dead
# code. The =region labels are the IPInt memory instructions' out-of-line slow paths (.ipint_i32_load_mem_slow_path,
# .simd_v128_load_slow_path, ...), which only their slots branch to, all inside wasmScope.
$swiftLLIntRegions = Set.new
# A line "<label> =resume <symbol>" compiles the label out like the others, but leaves it as a branch to <symbol>
# (a Swift function), and kept code may fall through into it: for a return location right after a call that stays
# asm (_wasm_ipint_call_return_location, after mINT's `call ws0`), where the callee returns to the label and the
# branch takes the results, still live in their registers, into Swift.
$swiftLLIntResumes = {}
# The line "llint_entry =drop" removes the function that fills the opcode maps (InitBytecodes.asm, one
# pcrtoaddr / move / storep per entry) from the asm: the entries it still stores (the labels that are not listed: the
# Wasm glue that stays asm and the trap stubs of the wide glue labels) become a data table instead,
# _swift_llint_opcode_map_table in __DATA,__const: { .quad label, .long opcode index, .long map (0 narrow, 1 wide16,
# 2 wide32) } per entry, ended by a zero entry, from which LLIntData.cpp (swiftLLIntFillOpcodeMaps,
# LLIntSwiftCompileOut.h) fills the maps. The label is its alt-entry symbol (OFFLINE_ASM_LOCAL_LABEL's global alias).
SWIFT_LLINT_OPCODE_MAP_TABLE = "_swift_llint_opcode_map_table"

def swiftLLIntLocalLabelBase(name)
    name.sub(/\A[._]/, "").sub(/\A\w+?__/, "")
end

def swiftLLIntCompileOutList(path)
    names = []
    File.open(path, "r") {
        | file |
        file.each_line {
            | line |
            line = line.sub(/#.*/, "").strip
            next if line.empty?
            if line =~ /\A(\S+)\s+=swift\z/
                line = $1
                $swiftLLIntRedirects << line
            elsif line =~ /\A(\S+)\s+=drop\z/
                line = $1
                $swiftLLIntDrops << line
            elsif line =~ /\A(\S+)\s+=export\z/
                $swiftLLIntExports << $1
                next
            elsif line =~ /\A(\S+)\s+=region\z/
                $swiftLLIntRegions << $1
                next
            elsif line =~ /\A(\S+)\s+=resume\s+(\S+)\z/
                line = $1
                $swiftLLIntResumes[line] = $2
            end
            names << line
        }
    }
    names
end

def swiftLLIntTerminal?(node)
    # jmp and ret are offlineasm's terminal instructions (instructions.rb); break is a trap (brk / int3); and the
    # crash() macro's `call _llint_crash`, which does not return (so the noWide stubs before the program prologue,
    # `_llint_op_enter_wide16: crash()`, do not fall into it).
    return false unless node.is_a? Instruction
    return true if node.opcode == "jmp" or node.opcode == "ret" or node.opcode == "break"
    node.opcode == "call" and node.operands.size == 1 and node.operands[0].is_a? LabelReference and node.operands[0].label.name == "_llint_crash"
end

def swiftLLIntAnnotation?(node)
    node.is_a? Instruction and (node.opcode == "localAnnotation" or node.opcode == "globalAnnotation")
end

def swiftLLIntCompileOut(ast, path)
    names = swiftLLIntCompileOutList(path)
    wanted = Set.new(names)
    raise "#{path}: duplicate entries" unless wanted.size == names.size
    list = ast.list
    list.each { | node | raise "swiftLLIntCompileOut: nested sequence" if node.is_a? Sequence }
    position = {}
    list.each_with_index {
        | node, i |
        next unless node.is_a? LocalLabel
        raise "swiftLLIntCompileOut: local label #{node.labelString} defined twice" if position[node.labelString]
        position[node.labelString] = i
    }
    listed = lambda { | node | node.is_a? Label and wanted.include? node.name[1..-1] }

    # The nodes a listed handler owns: from its label to the next label of a handler (a name starting with
    # _llint_), so including the glue labels after its body (_js_trampoline_<op>, _<op>_return_location) and
    # whatever code follows them. Code that only the removed body reached (the asm call opcodes' slow paths,
    # placed after their return location) goes too; nothing outside these regions is touched.
    owned = Array.new(list.size, false)
    owner = nil
    localOwner = nil
    regionLabels = {}
    list.each_with_index {
        | node, i |
        if node.is_a? Label
            localOwner = nil
            if listed.call(node)
                owner = node
            elsif node.name.start_with?("_llint_") or node.name.start_with?("_ipint_")
                owner = nil
            end
        elsif node.is_a? LocalLabel
            base = swiftLLIntLocalLabelBase(node.name)
            if $swiftLLIntRegions.include? base
                raise "#{path}: =region #{base} names more than one local label" if regionLabels[base]
                regionLabels[base] = i
                localOwner = node
            elsif not base.include? "__"
                # A top-level local label, if it sat in a macro scope (see $swiftLLIntRegions above).
                localOwner = nil
            end
        end
        owned[i] = !owner.nil? || !localOwner.nil?
    }
    unmatched = $swiftLLIntRegions.reject { | n | regionLabels[n] }
    raise "#{path}: =region names no local label: #{unmatched.sort.join(', ')}" unless unmatched.empty?

    # Reachability. Roots: every Label that is not listed, and every node outside the owned regions (kept as is,
    # so whatever it names must stay), except those that emit no code (a Skip, an annotation): they name nothing, and
    # control reaches what follows one only by falling through the code before it, which the walk from that code
    # follows. As a root, the Skip that an `if` leaves between a noWide stub's break and an =region label right after
    # it (ipint_entry's .ipint_entry_end_local) would otherwise "fall" into the region and keep it.
    reached = Array.new(list.size, false)
    work = []
    list.each_with_index { | node, i | work << i if (node.is_a? Label and not listed.call(node)) or (not owned[i] and not (node.is_a? Skip or swiftLLIntAnnotation?(node))) }
    localExports = {}
    list.each_with_index {
        | node, i |
        next unless node.is_a? LocalLabel and $swiftLLIntExports.include? swiftLLIntLocalLabelBase(node.name)
        base = swiftLLIntLocalLabelBase(node.name)
        raise "#{path}: =export #{base} names more than one local label" if localExports[base]
        localExports[base] = i
        work << i
    }
    until work.empty?
        i = work.pop
        fell = false
        while i < list.size and not reached[i]
            node = list[i]
            if listed.call(node)
                break if $swiftLLIntResumes.include? node.name[1..-1]
                raise "#{path}: kept code falls through into #{node.name} after: #{list[[i-4,0].max...i].map{|n| n.respond_to?(:dump) ? n.dump : n.class.to_s}.join(" / ")}" if fell
                break
            end
            reached[i] = true
            if node.is_a? Instruction
                node.operands.each {
                    | operand |
                    next unless operand.is_a? LocalLabelReference
                    target = position[operand.label.labelString]
                    raise "swiftLLIntCompileOut: #{operand.label.labelString} not in the sequence" unless target
                    work << target
                }
                break if swiftLLIntTerminal?(node)
            end
            # a Skip (an empty if) and an annotation (a comment in the output) emit no code
            # a label emits no code either (an IPInt slot's _<op>_validate label sits on its _<op> label)
            # (and a nop: the padding nop after llintPCRangeStart's break precedes vmEntryToJavaScript)
            fell = true unless node.is_a? Skip or swiftLLIntAnnotation?(node) or node.is_a? Label or (node.is_a? Instruction and node.opcode == "nop")
            i += 1
        end
    end

    # llint_entry fills the opcode maps with every handler label (InitBytecodes.asm: setEntryAddress ->
    # setEntryAddressCommon on ARM64: pcrtoaddr label, t3 / move index, t4 / storep t3, [map, t4, 8]). A listed
    # label's entry is overwritten by installSwiftLLIntHandlers, so its three instructions go too and the map entry
    # stays zero until the install (LLIntSwiftCompileOut.h checks that every zero or trapped entry got its Swift
    # handler).
    entryStore = Array.new(list.size, false)
    entries = 0
    # With llint_entry =drop, the stores of the labels that are not listed go into the data table (see
    # SWIFT_LLINT_OPCODE_MAP_TABLE); only the ones inside llint_entry, from its label to the next handler label.
    mapTable = $swiftLLIntDrops.include?("llint_entry")
    mapTableEntries = []
    entryStart = list.index { | node | node.is_a? Label and node.name == "_llint_entry" }
    raise "#{path}: llint_entry =drop, but there is no _llint_entry" if mapTable and not entryStart
    entryEnd = entryStart && ((entryStart + 1...list.size).find { | j | list[j].is_a? Label and (list[j].name.start_with?("_llint_") or list[j].name.start_with?("_ipint_")) } || list.size)
    list.each_with_index {
        | node, i |
        next unless node.is_a? Instruction and node.opcode == "pcrtoaddr"
        target = node.operands[0]
        next unless target.is_a? LabelReference
        mv = list[i + 1]
        st = list[i + 2]
        next unless mv.is_a? Instruction and mv.opcode == "move" and st.is_a? Instruction and st.opcode == "storep"
        if wanted.include? target.label.name[1..-1]
            entryStore[i] = entryStore[i + 1] = entryStore[i + 2] = true
            entries += 1
        elsif mapTable and entryStart < i and i < entryEnd
            index = mv.operands[0]
            address = st.operands[1]
            raise "#{path}: llint_entry store of #{target.label.name}: unexpected operands" unless index.is_a? Immediate and address.is_a? BaseIndex and address.base.is_a? RegisterID
            map = { "t0" => 0, "t1" => 1, "t2" => 2 }[address.base.name] # a0, a1, a2 on ARM64 (LowLevelInterpreter.asm)
            raise "#{path}: llint_entry store of #{target.label.name} into #{address.base.name}" unless map
            mapTableEntries << [target.label.name, index.value, map]
        end
    }
    raise "#{path}: llint_entry =drop, but no map store is left for the table" if mapTable and mapTableEntries.empty?

    found = Set.new
    newList = []
    removed = 0
    kept = 0
    list.each_with_index {
        | node, i |
        if entryStore[i]
            removed += 1
            next
        end
        if node.is_a? Label
            if $swiftLLIntDrops.include? node.name[1..-1]
                raise "#{node.name} defined twice" if found.include? node.name[1..-1]
                found << node.name[1..-1]
                next
            end
            newList << node
            # The aliases first: they name the label's own address, ahead of a compiled-out slot's branch (with the
            # branch first, _swift_ipint_dispatch_base sat 4 bytes past slot 0 once ipint_unreachable was in Swift).
            if $swiftLLIntExports.include? node.name[1..-1]
                sym = "_swift#{node.name}"
                newList << Instruction.new(node.codeOrigin, "emit", [StringLiteral.new(node.codeOrigin, "\".globl #{sym}\"")])
                newList << Instruction.new(node.codeOrigin, "emit", [StringLiteral.new(node.codeOrigin, "\".private_extern #{sym}\"")])
                newList << Instruction.new(node.codeOrigin, "emit", [StringLiteral.new(node.codeOrigin, "\".alt_entry #{sym}\"")])
                newList << Instruction.new(node.codeOrigin, "emit", [StringLiteral.new(node.codeOrigin, "\"#{sym}:\"")])
            end
            if node.name == "_ipint_unreachable" and names.any? { | n | n.start_with?("ipint_") }
                # The Swift IPInt handlers dispatch to the asm slots of the opcodes they do not handle: export the
                # base of the main opcode table (ipint_dispatch_base = _ipint_unreachable).
                newList << Instruction.new(node.codeOrigin, "emit", [StringLiteral.new(node.codeOrigin, "\".globl _swift_ipint_dispatch_base\"")])
                newList << Instruction.new(node.codeOrigin, "emit", [StringLiteral.new(node.codeOrigin, "\".private_extern _swift_ipint_dispatch_base\"")])
                # .alt_entry, as the glue labels have (LowLevelInterpreter.cpp OFFLINE_ASM_ALT_ENTRY_DIRECTIVE): without
                # it the symbol starts a new atom, which ld64 may move, and the asm falls through between atoms.
                newList << Instruction.new(node.codeOrigin, "emit", [StringLiteral.new(node.codeOrigin, "\".alt_entry _swift_ipint_dispatch_base\"")])
                newList << Instruction.new(node.codeOrigin, "emit", [StringLiteral.new(node.codeOrigin, "\"_swift_ipint_dispatch_base:\"")])
            end
            if listed.call(node)
                raise "#{node.name} defined twice" if found.include? node.name[1..-1]
                found << node.name[1..-1]
                if node.name.start_with?("_ipint_")
                    # An IPInt dispatch slot (dispatch jumps to base + opcode * alignIPInt, there is no map to
                    # overwrite): the slot keeps its place and branches to the Swift handler instead.
                    newList << Instruction.new(node.codeOrigin, "emit", [StringLiteral.new(node.codeOrigin, "\"b _swift#{node.name}\"")])
                elsif $swiftLLIntResumes.include? node.name[1..-1]
                    newList << Instruction.new(node.codeOrigin, "emit", [StringLiteral.new(node.codeOrigin, "\"b _#{$swiftLLIntResumes[node.name[1..-1]]}\"")])
                elsif $swiftLLIntRedirects.include? node.name[1..-1]
                    newList << Instruction.new(node.codeOrigin, "emit", [StringLiteral.new(node.codeOrigin, "\"b _swift_llint_entry#{node.name}\"")])
                else
                    newList << Instruction.new(node.codeOrigin, "emit", [StringLiteral.new(node.codeOrigin, "\"#{SWIFT_LLINT_COMPILE_OUT_TRAP}\"")])
                end
            end
            next
        end
        if node.is_a? LocalLabel and localExports[swiftLLIntLocalLabelBase(node.name)] == i
            sym = "_swift_#{swiftLLIntLocalLabelBase(node.name)}"
            newList << node
            newList << Instruction.new(node.codeOrigin, "emit", [StringLiteral.new(node.codeOrigin, "\".globl #{sym}\"")])
            newList << Instruction.new(node.codeOrigin, "emit", [StringLiteral.new(node.codeOrigin, "\".private_extern #{sym}\"")])
            newList << Instruction.new(node.codeOrigin, "emit", [StringLiteral.new(node.codeOrigin, "\".alt_entry #{sym}\"")])
            newList << Instruction.new(node.codeOrigin, "emit", [StringLiteral.new(node.codeOrigin, "\"#{sym}:\"")])
            next
        end
        if owned[i] and not reached[i]
            removed += 1 if node.is_a? Instruction
            next
        end
        kept += 1 if owned[i] and node.is_a? Instruction
        newList << node
    }
    if mapTable
        # The table, in a data section, then back to the asm's text section (OFFLINE_ASM_TEXT_SECTION on Darwin) for
        # OFFLINE_ASM_END's trailing trap.
        origin = list[entryStart].codeOrigin
        lines = [".section __DATA,__const", ".p2align 3", ".globl #{SWIFT_LLINT_OPCODE_MAP_TABLE}",
                 ".private_extern #{SWIFT_LLINT_OPCODE_MAP_TABLE}", "#{SWIFT_LLINT_OPCODE_MAP_TABLE}:"]
        mapTableEntries.each { | label, index, map | lines += [".quad #{label}", ".long #{index}", ".long #{map}"] }
        lines += [".quad 0", ".long 0", ".long 0", ".section __TEXT,__jsc_int,regular,pure_instructions"]
        lines.each { | line | newList << Instruction.new(origin, "emit", [StringLiteral.new(origin, "\"#{line}\"")]) }
        $stderr.puts "offlineasm: llint_entry dropped: #{mapTableEntries.size} opcode map entries in #{SWIFT_LLINT_OPCODE_MAP_TABLE}"
    end
    exportedGlobals = Set.new(list.select { | node | node.is_a? Label }.map { | node | node.name[1..-1] })
    unexported = $swiftLLIntExports.reject { | n | exportedGlobals.include? n or localExports[n] }
    raise "#{path}: =export names no label: #{unexported.sort.join(', ')}" unless unexported.empty?
    missing = wanted - found
    raise "#{path}: no such label: #{missing.to_a.sort.join(', ')}" unless missing.empty?
    $stderr.puts "offlineasm: compiled out #{found.size} handler bodies listed in #{path}: #{removed} instructions removed (#{entries} llint_entry map stores among them), #{kept} kept in their regions (reached from the labels after them), before lowering"
    Sequence.new(ast.codeOrigin, newList)
end
